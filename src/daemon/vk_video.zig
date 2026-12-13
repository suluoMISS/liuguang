// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
//! Pure-Zig Vulkan Video H.264 decoder + shared NVIDIA/AMD/Intel SPIR-V Compute NV12->XRGB8888
//! DMA-BUF export pool (with automatic staging-copy fallback, dmabuf-feedback modifier matching,
//! cross-GPU LINEAR fallback, lazy 2->3 slot wl_buffer.release sync, and FFmpeg AVVkFrame bridge).
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const mp4 = @import("mp4.zig");
const h264 = @import("h264.zig");
const cfg = @import("core").config;
const nv12_spv_raw = @embedFile("nv12_bgra.spv");
const nv12_spv_words: [nv12_spv_raw.len / 4]u32 = blk: {
    @setEvalBranchQuota(100_000);
    var words: [nv12_spv_raw.len / 4]u32 = undefined;
    for (0..words.len) |i| {
        words[i] = std.mem.readInt(u32, nv12_spv_raw[i * 4 ..][0..4], .little);
    }
    break :blk words;
};
pub const DRM_FORMAT_XRGB8888: u32 = 0x3432_5258;
pub const DRM_FORMAT_ARGB8888: u32 = 0x3432_5241;
pub const DRM_FORMAT_NV12: u32 = 0x3231_564e;
pub const DRM_FORMAT_MOD_INVALID: u64 = 0x00ff_ffff_ffff_ffff;
pub const EXPORT_SLOTS: usize = 3;
const INIT_EXPORT_SLOTS: usize = 2;
extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn opendir(name: [*:0]const u8) ?*anyopaque;
extern "c" fn readdir(dirp: *anyopaque) ?*Dirent;
extern "c" fn closedir(dirp: *anyopaque) c_int;
const Dirent = extern struct { d_ino: u64, d_off: i64, d_reclen: u16, d_type: u8, d_name: [256]u8 };

pub const DmabufHints = struct {
    main_dev: u64 = 0,
    xrgb_mods: []const u64 = &.{},
    nv12_mods: []const u64 = &.{},
    has_feedback: bool = false,

    pub fn supportsFmtMod(self: DmabufHints, fourcc: u32, mod: u64) bool {
        if (mod == DRM_FORMAT_MOD_INVALID) return false;
        if (!self.has_feedback) return true;
        if (fourcc == DRM_FORMAT_XRGB8888 or fourcc == DRM_FORMAT_ARGB8888) {
            for (self.xrgb_mods) |m| if (m == mod) return true;
            return false;
        }
        if (fourcc == DRM_FORMAT_NV12) {
            for (self.nv12_mods) |m| if (m == mod) return true;
            return false;
        }
        return false;
    }
};
pub fn linuxMakedev(maj: i64, min: i64) u64 {
    if (maj < 0 or min < 0) return 0;
    const M: u64 = @intCast(maj);
    const m: u64 = @intCast(min);
    return (m & 0xff) | ((M & 0xfff) << 8) | ((m & ~@as(u64, 0xff)) << 12) | ((M & ~@as(u64, 0xfff)) << 32);
}
pub fn readDrmVendorId(node_or_path: []const u8) u32 {
    const node = std.fs.path.basename(node_or_path);
    if (node.len == 0) return 0;
    var vp: [128]u8 = undefined;
    var vb: [16]u8 = @splat(0);
    const p = std.fmt.bufPrintSentinel(&vp, "/sys/class/drm/{s}/device/vendor", .{node}, 0) catch return 0;
    const rc = linux.open(p.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return 0;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const nr = linux.read(fd, &vb, vb.len);
    if (linux.errno(nr) != .SUCCESS) return 0;
    const vs = std.mem.trim(u8, vb[0..nr], " \t\r\n");
    return std.fmt.parseInt(u32, vs, 0) catch 0;
}
pub fn drmNodeMatchesMainDev(node_z: [*:0]const u8, main_dev: u64) bool {
    if (main_dev == 0) return true;
    var st: linux.Statx = undefined;
    if (linux.errno(linux.statx(linux.AT.FDCWD, node_z, 0, .{ .INO = true }, &st)) != .SUCCESS) return false;
    if (linuxMakedev(@intCast(st.rdev_major), @intCast(st.rdev_minor)) == main_dev) return true;
    const base = std.fs.path.basename(std.mem.span(node_z));
    if (base.len == 0) return false;
    var dev_path_buf: [128]u8 = undefined;
    const dev_path = std.fmt.bufPrintSentinel(&dev_path_buf, "/sys/class/drm/{s}/device", .{base}, 0) catch return false;
    var dev_st: linux.Statx = undefined;
    if (linux.errno(linux.statx(linux.AT.FDCWD, dev_path.ptr, 0, .{ .INO = true }, &dev_st)) != .SUCCESS) return false;
    var i: u32 = 0;
    while (i < 8) : (i += 1) {
        var card_buf: [32]u8 = undefined;
        const card_p = std.fmt.bufPrintSentinel(&card_buf, "/dev/dri/card{d}", .{i}, 0) catch continue;
        var cst: linux.Statx = undefined;
        if (linux.errno(linux.statx(linux.AT.FDCWD, card_p.ptr, 0, .{ .INO = true }, &cst)) != .SUCCESS) continue;
        if (linuxMakedev(@intCast(cst.rdev_major), @intCast(cst.rdev_minor)) != main_dev) continue;
        var cdev_buf: [64]u8 = undefined;
        const cdev_p = std.fmt.bufPrintSentinel(&cdev_buf, "/sys/class/drm/card{d}/device", .{i}, 0) catch return false;
        var cdev_st: linux.Statx = undefined;
        if (linux.errno(linux.statx(linux.AT.FDCWD, cdev_p.ptr, 0, .{ .INO = true }, &cdev_st)) != .SUCCESS) return false;
        return cdev_st.ino == dev_st.ino and cdev_st.dev_major == dev_st.dev_major and cdev_st.dev_minor == dev_st.dev_minor;
    }
    return false;
}
pub fn readSysfsVendor(path_z: [*:0]const u8) u32 {
    const rc = linux.open(path_z, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return 0;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var vb: [16]u8 = @splat(0);
    const nr = linux.read(fd, &vb, vb.len);
    if (linux.errno(nr) != .SUCCESS or nr == 0) return 0;
    const vs = std.mem.trim(u8, vb[0..nr], " \t\r\n");
    return std.fmt.parseInt(u32, vs, 0) catch 0;
}

fn readSmallSysfsFile(path_z: [*:0]const u8, out: []u8) ?[]const u8 {
    const rc = linux.open(path_z, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const nr = linux.read(fd, out.ptr, out.len);
    if (linux.errno(nr) != .SUCCESS or nr == 0) return null;
    return std.mem.trim(u8, out[0..nr], " \t\r\n");
}

pub fn readConnectedDisplayVendorId() u32 {
    const dp = opendir("/sys/class/drm") orelse return 0;
    defer _ = closedir(dp);
    while (readdir(dp)) |ent| {
        const nm = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
        if (!std.mem.startsWith(u8, nm, "card")) continue;
        const dash = std.mem.indexOfScalar(u8, nm, '-') orelse continue;
        if (dash <= 4) continue;
        var sp: [160]u8 = undefined;
        const st_z = std.fmt.bufPrintSentinel(&sp, "/sys/class/drm/{s}/status", .{nm}, 0) catch continue;
        var sb: [32]u8 = undefined;
        const status = readSmallSysfsFile(st_z.ptr, &sb) orelse continue;
        if (!std.mem.eql(u8, status, "connected")) continue;
        const card = nm[0..dash];
        const v = readDrmVendorId(card);
        if (v != 0) return v;
    }
    return 0;
}

pub fn drmNodeMatchesConnectedCard(node_z: [*:0]const u8) bool {
    const base = std.fs.path.basename(std.mem.span(node_z));
    if (base.len == 0) return false;
    var dev_path_buf: [128]u8 = undefined;
    const dev_path = std.fmt.bufPrintSentinel(&dev_path_buf, "/sys/class/drm/{s}/device", .{base}, 0) catch return false;
    var dev_st: linux.Statx = undefined;
    if (linux.errno(linux.statx(linux.AT.FDCWD, dev_path.ptr, 0, .{ .INO = true }, &dev_st)) != .SUCCESS) return false;
    const dp = opendir("/sys/class/drm") orelse return false;
    defer _ = closedir(dp);
    while (readdir(dp)) |ent| {
        const nm = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
        if (!std.mem.startsWith(u8, nm, "card")) continue;
        const dash = std.mem.indexOfScalar(u8, nm, '-') orelse continue;
        if (dash <= 4) continue;
        var sp: [160]u8 = undefined;
        const st_z = std.fmt.bufPrintSentinel(&sp, "/sys/class/drm/{s}/status", .{nm}, 0) catch continue;
        var sb: [32]u8 = undefined;
        const status = readSmallSysfsFile(st_z.ptr, &sb) orelse continue;
        if (!std.mem.eql(u8, status, "connected")) continue;
        var cdev_buf: [96]u8 = undefined;
        const cdev_p = std.fmt.bufPrintSentinel(&cdev_buf, "/sys/class/drm/{s}/device", .{nm[0..dash]}, 0) catch continue;
        var cdev_st: linux.Statx = undefined;
        if (linux.errno(linux.statx(linux.AT.FDCWD, cdev_p.ptr, 0, .{ .INO = true }, &cdev_st)) != .SUCCESS) continue;
        if (cdev_st.ino == dev_st.ino and cdev_st.dev_major == dev_st.dev_major and cdev_st.dev_minor == dev_st.dev_minor) return true;
    }
    return false;
}

/// Resolves the target GPU PCI vendor ID purely via sysfs (zero dlopen, zero DRM ioctl).
pub fn resolveTargetVendorId(explicit_node: []const u8, main_dev: u64, fallback_vendor: u32) u32 {
    if (explicit_node.len > 0) {
        const v = readDrmVendorId(explicit_node);
        if (v != 0) return v;
    }
    if (main_dev != 0) {
        const maj = ((main_dev >> 8) & 0xfff) | ((main_dev >> 32) & ~@as(u64, 0xfff));
        const min = (main_dev & 0xff) | ((main_dev >> 12) & ~@as(u64, 0xff));
        var vp: [96]u8 = undefined;
        if (std.fmt.bufPrintSentinel(&vp, "/sys/dev/char/{d}:{d}/device/vendor", .{ maj, min }, 0)) |p| {
            const v = readSysfsVendor(p.ptr);
            if (v != 0) return v;
        } else |_| {}
    }
    const conn_v = readConnectedDisplayVendorId();
    if (conn_v != 0) return conn_v;
    return fallback_vendor;
}

fn icdMatchesVendor(name: []const u8, vendor_id: u32) bool {
    return switch (vendor_id) {
        0x1002 => std.mem.indexOf(u8, name, "radeon") != null or std.mem.indexOf(u8, name, "amd") != null,
        0x10de => std.mem.indexOf(u8, name, "nvidia") != null or std.mem.indexOf(u8, name, "nouveau") != null or std.mem.indexOf(u8, name, "nvk") != null,
        0x8086 => std.mem.indexOf(u8, name, "intel") != null,
        0x1af4 => std.mem.indexOf(u8, name, "virtio") != null,
        else => false,
    };
}

/// Single-threaded startup helper: blocks software/LLVM Vulkan ICDs and narrows VK_DRIVER_FILES to active hardware GPU(s).
pub fn initVulkanLoaderEnv(render_node: []const u8) void {
    _ = setenv("VK_LOADER_DRIVERS_DISABLE", "*lvp*,*lavapipe*,*swiftshader*,*gfxstream*", 0);
    filterVulkanIcd(render_node);
}

/// Filters Vulkan ICDs to present hardware GPU vendors (AMD/NVIDIA/Intel), blocking lavapipe/swiftshader so libLLVM is never mapped.
pub fn filterVulkanIcd(render_node: []const u8) void {
    if (getenv("VK_DRIVER_FILES") != null or getenv("VK_ICD_FILENAMES") != null or getenv("VK_LOADER_DRIVERS_SELECT") != null) return;
    var has_amd = false;
    var has_nv = false;
    var has_intel = false;
    var has_virtio = false;
    const recordId = struct {
        fn f(vid: u32, amd: *bool, nv: *bool, intel: *bool, virtio: *bool) void {
            switch (vid) {
                0x1002 => amd.* = true,
                0x10de => nv.* = true,
                0x8086 => intel.* = true,
                0x1af4 => virtio.* = true,
                else => {},
            }
        }
    }.f;
    const target_vid = resolveTargetVendorId(render_node, 0, 0);
    if (target_vid != 0) {
        recordId(target_vid, &has_amd, &has_nv, &has_intel, &has_virtio);
    } else if (opendir("/sys/class/drm")) |dp| {
        defer _ = closedir(dp);
        while (readdir(dp)) |ent| {
            const nm = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
            if (std.mem.startsWith(u8, nm, "renderD")) recordId(readDrmVendorId(nm), &has_amd, &has_nv, &has_intel, &has_virtio);
        }
    }
    const any_v = has_amd or has_nv or has_intel or has_virtio;
    const dirs = [_][*:0]const u8{
        "/run/opengl-driver/share/vulkan/icd.d",
        "/etc/vulkan/icd.d",
        "/usr/local/share/vulkan/icd.d",
        "/usr/share/vulkan/icd.d",
    };
    var out: [1024]u8 = @splat(0);
    var out_len: usize = 0;
    var seen_names: [32][96]u8 = undefined;
    var seen_lens: [32]usize = @splat(0);
    var seen_cnt: usize = 0;
    var pass: u8 = 0;
    while (pass < 2 and out_len == 0) : (pass += 1) {
        const filter_vendor = (pass == 0 and any_v);
        seen_cnt = 0;
        for (dirs) |dir_z| {
            const dp = opendir(dir_z) orelse continue;
            defer _ = closedir(dp);
            const dir_s = std.mem.span(dir_z);
            while (readdir(dp)) |ent| {
                const name = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
                if (!std.mem.endsWith(u8, name, ".json") or std.mem.indexOf(u8, name, "i686") != null) continue;
                if (std.mem.indexOf(u8, name, "lvp") != null or std.mem.indexOf(u8, name, "lavapipe") != null or std.mem.indexOf(u8, name, "swiftshader") != null or std.mem.indexOf(u8, name, "gfxstream") != null) continue;
                if (filter_vendor) {
                    const m = (has_amd and icdMatchesVendor(name, 0x1002)) or
                        (has_nv and icdMatchesVendor(name, 0x10de)) or
                        (has_intel and icdMatchesVendor(name, 0x8086)) or
                        (has_virtio and icdMatchesVendor(name, 0x1af4));
                    if (!m) continue;
                }
                var dup = false;
                for (0..seen_cnt) |si| {
                    if (std.mem.eql(u8, seen_names[si][0..seen_lens[si]], name)) {
                        dup = true;
                        break;
                    }
                }
                if (dup) continue;
                if (seen_cnt < seen_names.len and name.len <= seen_names[0].len) {
                    seen_lens[seen_cnt] = @import("core").pathguard.copyToBuf(&seen_names[seen_cnt], name);
                    seen_cnt += 1;
                }
                const sep: []const u8 = if (out_len > 0) ":" else "";
                const wrote = std.fmt.bufPrint(out[out_len .. out.len - 1], "{s}{s}/{s}", .{ sep, dir_s, name }) catch break;
                out_len += wrote.len;
            }
        }
    }
    if (out_len > 0) {
        out[out_len] = 0;
        _ = setenv("VK_DRIVER_FILES", @ptrCast(&out[0]), 0);
    }
}

pub const PushParams = extern struct {
    vis_w: u32,
    vis_h: u32,
    inv_cw: f32,
    inv_ch: f32,
    y_bias: f32,
    y_scale: f32,
    uv_scale: f32,
    r_v: f32,
    g_u: f32,
    g_v: f32,
    b_u: f32,
    tint_r: f32 = 1.0,
    tint_g: f32 = 1.0,
    tint_b: f32 = 1.0,
    intensity: f32 = 0.0,
    contrast: f32 = 1.0,
    desat: f32 = 0.0,
    diffusion: f32 = 0.0,
    vignette: f32 = 0.0,
    fiber_amp: f32 = 0.0,
    mottle_amp: f32 = 0.0,
    grain_amp: f32 = 0.0,
    lift: f32 = 0.0,
    seed: u32 = 0,
    fiber_aniso: f32 = 1.0,
    brightness: f32 = 1.0,
};
pub fn applyPaperFilter(p: *PushParams, fp: cfg.PaperParams, seed: u32) void {
    p.tint_r = fp.tint_r;
    p.tint_g = fp.tint_g;
    p.tint_b = fp.tint_b;
    p.intensity = fp.intensity;
    p.contrast = fp.contrast;
    p.desat = fp.desat;
    p.diffusion = fp.diffusion;
    p.vignette = fp.vignette;
    p.fiber_amp = fp.fiber_amp;
    p.mottle_amp = fp.mottle_amp;
    p.grain_amp = fp.grain_amp;
    p.lift = fp.lift;
    p.seed = seed;
    p.fiber_aniso = fp.fiber_aniso;
}
pub fn makePushParams(vis_w: u32, vis_h: u32, coded_w: u32, coded_h: u32, full: bool, mc: u16, fp: cfg.PaperParams, seed: u32, brightness: f32) PushParams {
    const is_sd = vis_w < 1280 and vis_h < 720;
    const eff_mc: u16 = if (mc == 2) (if (is_sd) 6 else 1) else mc;
    const coeffs: [4]f32 = if (eff_mc == 5 or eff_mc == 6) .{ 1.4020, 0.344136, 0.714136, 1.7720 } else if (eff_mc == 9 or eff_mc == 10) .{ 1.4746, 0.164553, 0.571353, 1.8814 } else .{ 1.5748, 0.187324, 0.468124, 1.8556 };
    return .{
        .vis_w = vis_w,
        .vis_h = vis_h,
        .inv_cw = 1.0 / @as(f32, @floatFromInt(@max(1, coded_w))),
        .inv_ch = 1.0 / @as(f32, @floatFromInt(@max(1, coded_h))),
        .y_bias = if (full) 0.0 else 16.0 / 255.0,
        .y_scale = if (full) 1.0 else 255.0 / 219.0,
        .uv_scale = if (full) 1.0 else 255.0 / 224.0,
        .r_v = coeffs[0],
        .g_u = coeffs[1],
        .g_v = coeffs[2],
        .b_u = coeffs[3],
        .tint_r = fp.tint_r,
        .tint_g = fp.tint_g,
        .tint_b = fp.tint_b,
        .intensity = fp.intensity,
        .contrast = fp.contrast,
        .desat = fp.desat,
        .diffusion = fp.diffusion,
        .vignette = fp.vignette,
        .fiber_amp = fp.fiber_amp,
        .mottle_amp = fp.mottle_amp,
        .grain_amp = fp.grain_amp,
        .lift = fp.lift,
        .seed = seed,
        .fiber_aniso = fp.fiber_aniso,
        .brightness = std.math.clamp(brightness, @as(f32, @floatCast(cfg.MIN_BRIGHTNESS)), @as(f32, @floatCast(cfg.MAX_BRIGHTNESS))),
    };
}
pub const ExportSlotInfo = struct {
    slot: u8,
    fd: i32,
    width: u32,
    height: u32,
    offset: u32,
    stride: u32,
    modifier: u64,
    fourcc: u32 = DRM_FORMAT_XRGB8888,
};
const ExportSlot = struct {
    img: c.VkImage = null,
    mem: c.VkDeviceMemory = null,
    view: c.VkImageView = null,
    fd: i32 = -1,
    offset: u32 = 0,
    stride: u32 = 0,
    modifier: u64 = 0,
    init_layout: bool = false,
};
const ReorderItem = struct { valid: bool = false, dst_layer: u8 = 0, gop: u32 = 0, poc: i32 = 0, pts_ns: u64 = 0 };
const VkFns = struct {
    getInstProc: c.PFN_vkGetInstanceProcAddr = null,
    createInstance: c.PFN_vkCreateInstance = null,
    destroyInstance: c.PFN_vkDestroyInstance = null,
    enumPhysDevs: c.PFN_vkEnumeratePhysicalDevices = null,
    getPhysProps: c.PFN_vkGetPhysicalDeviceProperties = null,
    getPhysProps2: c.PFN_vkGetPhysicalDeviceProperties2 = null,
    getPhysFeats2: c.PFN_vkGetPhysicalDeviceFeatures2 = null,
    getPhysMemProps: c.PFN_vkGetPhysicalDeviceMemoryProperties = null,
    getPhysQueueProps: c.PFN_vkGetPhysicalDeviceQueueFamilyProperties = null,
    getPhysQueueProps2: c.PFN_vkGetPhysicalDeviceQueueFamilyProperties2 = null,
    getPhysFmtProps2: c.PFN_vkGetPhysicalDeviceFormatProperties2 = null,
    getPhysExts: c.PFN_vkEnumerateDeviceExtensionProperties = null,
    getPhysVidCaps: c.PFN_vkGetPhysicalDeviceVideoCapabilitiesKHR = null,
    createDevice: c.PFN_vkCreateDevice = null,
    getDevProc: c.PFN_vkGetDeviceProcAddr = null,
    destroyDevice: c.PFN_vkDestroyDevice = null,
    devWaitIdle: c.PFN_vkDeviceWaitIdle = null,
    getDevQueue: c.PFN_vkGetDeviceQueue = null,
    createCmdPool: c.PFN_vkCreateCommandPool = null,
    destroyCmdPool: c.PFN_vkDestroyCommandPool = null,
    allocCmdBufs: c.PFN_vkAllocateCommandBuffers = null,
    resetCmdBuf: c.PFN_vkResetCommandBuffer = null,
    beginCmdBuf: c.PFN_vkBeginCommandBuffer = null,
    endCmdBuf: c.PFN_vkEndCommandBuffer = null,
    queueSubmit: c.PFN_vkQueueSubmit = null,
    queueSubmit2: c.PFN_vkQueueSubmit2 = null,
    createFence: c.PFN_vkCreateFence = null,
    destroyFence: c.PFN_vkDestroyFence = null,
    waitFences: c.PFN_vkWaitForFences = null,
    resetFences: c.PFN_vkResetFences = null,
    createImage: c.PFN_vkCreateImage = null,
    destroyImage: c.PFN_vkDestroyImage = null,
    getImgMemReq: c.PFN_vkGetImageMemoryRequirements = null,
    bindImgMem: c.PFN_vkBindImageMemory = null,
    getImgSubresLayout: c.PFN_vkGetImageSubresourceLayout = null,
    createImgView: c.PFN_vkCreateImageView = null,
    destroyImgView: c.PFN_vkDestroyImageView = null,
    createBuffer: c.PFN_vkCreateBuffer = null,
    destroyBuffer: c.PFN_vkDestroyBuffer = null,
    getBufMemReq: c.PFN_vkGetBufferMemoryRequirements = null,
    bindBufMem: c.PFN_vkBindBufferMemory = null,
    allocMem: c.PFN_vkAllocateMemory = null,
    freeMem: c.PFN_vkFreeMemory = null,
    mapMem: c.PFN_vkMapMemory = null,
    unmapMem: c.PFN_vkUnmapMemory = null,
    createSampler: c.PFN_vkCreateSampler = null,
    destroySampler: c.PFN_vkDestroySampler = null,
    createDescLayout: c.PFN_vkCreateDescriptorSetLayout = null,
    destroyDescLayout: c.PFN_vkDestroyDescriptorSetLayout = null,
    createDescPool: c.PFN_vkCreateDescriptorPool = null,
    destroyDescPool: c.PFN_vkDestroyDescriptorPool = null,
    allocDescSets: c.PFN_vkAllocateDescriptorSets = null,
    updateDescSets: c.PFN_vkUpdateDescriptorSets = null,
    createPipeLayout: c.PFN_vkCreatePipelineLayout = null,
    destroyPipeLayout: c.PFN_vkDestroyPipelineLayout = null,
    createShaderMod: c.PFN_vkCreateShaderModule = null,
    destroyShaderMod: c.PFN_vkDestroyShaderModule = null,
    createCompPipes: c.PFN_vkCreateComputePipelines = null,
    destroyPipe: c.PFN_vkDestroyPipeline = null,
    cmdPipelineBarrier: c.PFN_vkCmdPipelineBarrier = null,
    cmdBindPipe: c.PFN_vkCmdBindPipeline = null,
    cmdBindDescSets: c.PFN_vkCmdBindDescriptorSets = null,
    cmdPushConst: c.PFN_vkCmdPushConstants = null,
    cmdDispatch: c.PFN_vkCmdDispatch = null,
    cmdCopyImg: c.PFN_vkCmdCopyImage = null,
    cmdCopyImgToBuf: c.PFN_vkCmdCopyImageToBuffer = null,
    getMemFd: c.PFN_vkGetMemoryFdKHR = null,
    getImgDrmMod: c.PFN_vkGetImageDrmFormatModifierPropertiesEXT = null,
    createVidSess: c.PFN_vkCreateVideoSessionKHR = null,
    destroyVidSess: c.PFN_vkDestroyVideoSessionKHR = null,
    getVidSessMemReq: c.PFN_vkGetVideoSessionMemoryRequirementsKHR = null,
    bindVidSessMem: c.PFN_vkBindVideoSessionMemoryKHR = null,
    createVidParams: c.PFN_vkCreateVideoSessionParametersKHR = null,
    destroyVidParams: c.PFN_vkDestroyVideoSessionParametersKHR = null,
    cmdBeginVid: c.PFN_vkCmdBeginVideoCodingKHR = null,
    cmdEndVid: c.PFN_vkCmdEndVideoCodingKHR = null,
    cmdCtrlVid: c.PFN_vkCmdControlVideoCodingKHR = null,
    cmdDecVid: c.PFN_vkCmdDecodeVideoKHR = null,
};
fn loadInst(f: *const VkFns, inst: c.VkInstance, comptime T: type, name: [*:0]const u8) !T {
    return @ptrCast(f.getInstProc.?(inst, name) orelse return error.MissingVkSym);
}
fn loadDev(f: *const VkFns, dev: c.VkDevice, comptime T: type, name: [*:0]const u8) !T {
    return @ptrCast(f.getDevProc.?(dev, name) orelse return error.MissingVkSym);
}

pub const VkVideoContext = struct {
    lib: ?std.DynLib = null,
    fn_: VkFns = .{},
    inst: c.VkInstance = null,
    pd: c.VkPhysicalDevice = null,
    dev: c.VkDevice = null,
    mem_props: c.VkPhysicalDeviceMemoryProperties = std.mem.zeroes(c.VkPhysicalDeviceMemoryProperties),
    gfx_qf: u32 = 0,
    dec_qf: u32 = 0,
    gfx_q_flags: u32 = 0,
    dec_q_flags: u32 = 0,
    dec_video_caps: u32 = 0,
    gfx_q: c.VkQueue = null,
    dec_q: c.VkQueue = null,
    gfx_pool: c.VkCommandPool = null,
    dec_pool: c.VkCommandPool = null,
    gfx_cmd: c.VkCommandBuffer = null,
    dec_cmd: c.VkCommandBuffer = null,
    gfx_fence: c.VkFence = null,
    dec_fence: c.VkFence = null,
    sampler: c.VkSampler = null,
    desc_layout: c.VkDescriptorSetLayout = null,
    pipe_layout: c.VkPipelineLayout = null,
    comp_pipe: c.VkPipeline = null,
    drm_primary_dev: u64 = 0,
    drm_render_dev: u64 = 0,
    vendor_id: u32 = 0,
    enabled_exts: [18][*:0]const u8 = undefined,
    enabled_ext_cnt: u32 = 0,
    available: bool = false,
    probed: bool = false,
    h264_ok: bool = false,
    has_h265: bool = false,
    has_av1: bool = false,
    has_vp9: bool = false,
    has_sync2: bool = false,
    coincide: bool = false,
    distinct: bool = false,
    max_dpb_slots: u32 = 17,
    bs_off_align: u64 = 256,
    bs_sz_align: u64 = 256,
    render_node: [64]u8 = @splat(0),
    render_node_len: usize = 0,
    q_lock: std.atomic.Value(u32) = .init(0),

    pub fn init(device_hint: []const u8) VkVideoContext {
        var s: VkVideoContext = .{};
        if (device_hint.len > 0 and !std.ascii.eqlIgnoreCase(device_hint, "auto") and !std.ascii.eqlIgnoreCase(device_hint, "on") and !std.ascii.eqlIgnoreCase(device_hint, "off") and !std.ascii.eqlIgnoreCase(device_hint, "disabled")) {
            s.render_node_len = @import("core").pathguard.copyToBuf(&s.render_node, device_hint);
        }
        return s;
    }
    pub fn lockQueue(self: *VkVideoContext) void {
        while (self.q_lock.cmpxchgWeak(0, 1, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    }
    pub fn unlockQueue(self: *VkVideoContext) void {
        self.q_lock.store(0, .release);
    }
    pub fn isSameGpu(self: *const VkVideoContext, dev: u64) bool {
        if (dev == 0) return true;
        if (self.drm_primary_dev == 0 and self.drm_render_dev == 0) return true;
        return dev == self.drm_primary_dev or dev == self.drm_render_dev;
    }
    pub fn ensureReady(self: *VkVideoContext) bool {
        return self.ensureReadyHints(.{});
    }
    pub fn ensureReadyHints(self: *VkVideoContext, hints: DmabufHints) bool {
        if (self.available) return true;
        if (self.probed) return false;
        self.probed = true;
        self.initDevice(hints) catch {
            self.unload();
            return false;
        };
        return self.available;
    }
    fn initDevice(self: *VkVideoContext, hints: DmabufHints) !void {
        self.lib = std.DynLib.open("libvulkan.so.1") catch return error.NoVulkan;
        self.fn_.getInstProc = self.lib.?.lookup(c.PFN_vkGetInstanceProcAddr, "vkGetInstanceProcAddr") orelse return error.MissingVkSym;
        self.fn_.createInstance = try loadInst(&self.fn_, null, c.PFN_vkCreateInstance, "vkCreateInstance");
        const ai: c.VkApplicationInfo = .{ .sType = c.VK_STRUCTURE_TYPE_APPLICATION_INFO, .pApplicationName = "liuguang", .apiVersion = c.VK_API_VERSION_1_3 };
        const ici: c.VkInstanceCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &ai };
        if (self.fn_.createInstance.?(&ici, null, &self.inst) != c.VK_SUCCESS) return error.VkInstanceFail;
        self.fn_.destroyInstance = try loadInst(&self.fn_, self.inst, c.PFN_vkDestroyInstance, "vkDestroyInstance");
        self.fn_.enumPhysDevs = try loadInst(&self.fn_, self.inst, c.PFN_vkEnumeratePhysicalDevices, "vkEnumeratePhysicalDevices");
        self.fn_.getPhysProps = try loadInst(&self.fn_, self.inst, c.PFN_vkGetPhysicalDeviceProperties, "vkGetPhysicalDeviceProperties");
        self.fn_.getPhysProps2 = loadInst(&self.fn_, self.inst, c.PFN_vkGetPhysicalDeviceProperties2, "vkGetPhysicalDeviceProperties2") catch null;
        self.fn_.getPhysFeats2 = loadInst(&self.fn_, self.inst, c.PFN_vkGetPhysicalDeviceFeatures2, "vkGetPhysicalDeviceFeatures2") catch null;
        self.fn_.getPhysMemProps = try loadInst(&self.fn_, self.inst, c.PFN_vkGetPhysicalDeviceMemoryProperties, "vkGetPhysicalDeviceMemoryProperties");
        self.fn_.getPhysQueueProps = try loadInst(&self.fn_, self.inst, c.PFN_vkGetPhysicalDeviceQueueFamilyProperties, "vkGetPhysicalDeviceQueueFamilyProperties");
        self.fn_.getPhysQueueProps2 = loadInst(&self.fn_, self.inst, c.PFN_vkGetPhysicalDeviceQueueFamilyProperties2, "vkGetPhysicalDeviceQueueFamilyProperties2") catch null;
        self.fn_.getPhysFmtProps2 = try loadInst(&self.fn_, self.inst, c.PFN_vkGetPhysicalDeviceFormatProperties2, "vkGetPhysicalDeviceFormatProperties2");
        self.fn_.getPhysExts = try loadInst(&self.fn_, self.inst, c.PFN_vkEnumerateDeviceExtensionProperties, "vkEnumerateDeviceExtensionProperties");
        self.fn_.getPhysVidCaps = try loadInst(&self.fn_, self.inst, c.PFN_vkGetPhysicalDeviceVideoCapabilitiesKHR, "vkGetPhysicalDeviceVideoCapabilitiesKHR");
        self.fn_.createDevice = try loadInst(&self.fn_, self.inst, c.PFN_vkCreateDevice, "vkCreateDevice");
        self.fn_.getDevProc = try loadInst(&self.fn_, self.inst, c.PFN_vkGetDeviceProcAddr, "vkGetDeviceProcAddr");
        var pds: [8]c.VkPhysicalDevice = undefined;
        var pn: u32 = pds.len;
        if (self.fn_.enumPhysDevs.?(self.inst, &pn, &pds) != c.VK_SUCCESS or pn == 0) return error.NoGpu;
        const req_exts = [_][*:0]const u8{
            "VK_KHR_video_queue",        "VK_KHR_video_decode_queue",      "VK_KHR_video_decode_h264",
            "VK_KHR_external_memory_fd", "VK_EXT_external_memory_dma_buf", "VK_EXT_image_drm_format_modifier",
        };
        var chosen: ?c.VkPhysicalDevice = null;
        var chosen_gfx: u32 = 0;
        var chosen_dec: u32 = 0;
        var chosen_gf: u32 = 0;
        var chosen_df: u32 = 0;
        var chosen_vc: u32 = 0;
        var chosen_p: u64 = 0;
        var chosen_r: u64 = 0;
        var chosen_vid: u32 = 0;
        for (pds[0..pn]) |pd| {
            var qn: u32 = 16;
            var qps: [16]c.VkQueueFamilyProperties2 = undefined;
            var qvp: [16]c.VkQueueFamilyVideoPropertiesKHR = undefined;
            for (0..16) |k| {
                qvp[k] = .{ .sType = c.VK_STRUCTURE_TYPE_QUEUE_FAMILY_VIDEO_PROPERTIES_KHR };
                qps[k] = .{ .sType = c.VK_STRUCTURE_TYPE_QUEUE_FAMILY_PROPERTIES_2, .pNext = &qvp[k] };
            }
            if (self.fn_.getPhysQueueProps2) |f2| f2(pd, &qn, &qps) else {
                var raw: [16]c.VkQueueFamilyProperties = undefined;
                self.fn_.getPhysQueueProps.?(pd, &qn, &raw);
                for (0..qn) |k| qps[k].queueFamilyProperties = raw[k];
            }
            var gq: ?u32 = null;
            var dq: ?u32 = null;
            var gf: u32 = 0;
            var df: u32 = 0;
            var vc: u32 = 0;
            for (qps[0..qn], 0..) |qp2, qi| {
                const fl = qp2.queueFamilyProperties.queueFlags;
                if (gq == null and (fl & c.VK_QUEUE_COMPUTE_BIT) != 0) {
                    gq = @intCast(qi);
                    gf = fl;
                }
                if (dq == null and (fl & c.VK_QUEUE_VIDEO_DECODE_BIT_KHR) != 0) {
                    dq = @intCast(qi);
                    df = fl;
                    vc = qvp[qi].videoCodecOperations;
                }
            }
            if (gq == null or dq == null or !self.hasExts(pd, &req_exts)) continue;
            var pdev: u64 = 0;
            var rdev: u64 = 0;
            var vid: u32 = 0;
            if (self.fn_.getPhysProps2) |gp2| {
                var drmp: c.VkPhysicalDeviceDrmPropertiesEXT = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRM_PROPERTIES_EXT };
                var pp2: c.VkPhysicalDeviceProperties2 = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = if (self.hasExt(pd, "VK_EXT_physical_device_drm")) &drmp else null };
                gp2(pd, &pp2);
                vid = pp2.properties.vendorID;
                if (drmp.hasPrimary != 0) pdev = linuxMakedev(drmp.primaryMajor, drmp.primaryMinor);
                if (drmp.hasRender != 0) rdev = linuxMakedev(drmp.renderMajor, drmp.renderMinor);
            }
            const exact = hints.main_dev != 0 and (pdev == hints.main_dev or rdev == hints.main_dev);
            if (chosen == null or exact) {
                chosen = pd;
                chosen_gfx = gq.?;
                chosen_dec = dq.?;
                chosen_gf = gf;
                chosen_df = df;
                chosen_vc = vc;
                chosen_p = pdev;
                chosen_r = rdev;
                chosen_vid = vid;
                if (exact) break;
            }
        }
        self.pd = chosen orelse return error.NoVideoGpu;
        self.gfx_qf = chosen_gfx;
        self.dec_qf = chosen_dec;
        self.gfx_q_flags = chosen_gf;
        self.dec_q_flags = chosen_df;
        self.dec_video_caps = if (chosen_vc != 0) chosen_vc else c.VK_VIDEO_CODEC_OPERATION_DECODE_H264_BIT_KHR;
        self.drm_primary_dev = chosen_p;
        self.drm_render_dev = chosen_r;
        self.vendor_id = chosen_vid;
        self.fn_.getPhysMemProps.?(self.pd, &self.mem_props);
        var h264p: c.VkVideoDecodeH264ProfileInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_DECODE_H264_PROFILE_INFO_KHR, .stdProfileIdc = c.STD_VIDEO_H264_PROFILE_IDC_MAIN, .pictureLayout = c.VK_VIDEO_DECODE_H264_PICTURE_LAYOUT_PROGRESSIVE_KHR };
        const prof: c.VkVideoProfileInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_PROFILE_INFO_KHR, .pNext = &h264p, .videoCodecOperation = c.VK_VIDEO_CODEC_OPERATION_DECODE_H264_BIT_KHR, .chromaSubsampling = c.VK_VIDEO_CHROMA_SUBSAMPLING_420_BIT_KHR, .lumaBitDepth = c.VK_VIDEO_COMPONENT_BIT_DEPTH_8_BIT_KHR, .chromaBitDepth = c.VK_VIDEO_COMPONENT_BIT_DEPTH_8_BIT_KHR };
        var h264c: c.VkVideoDecodeH264CapabilitiesKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_DECODE_H264_CAPABILITIES_KHR };
        var decc: c.VkVideoDecodeCapabilitiesKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_DECODE_CAPABILITIES_KHR, .pNext = &h264c };
        var caps: c.VkVideoCapabilitiesKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_CAPABILITIES_KHR, .pNext = &decc };
        if (self.fn_.getPhysVidCaps.?(self.pd, &prof, &caps) != c.VK_SUCCESS) return error.NoH264Decode;
        self.h264_ok = true;
        self.coincide = (decc.flags & c.VK_VIDEO_DECODE_CAPABILITY_DPB_AND_OUTPUT_COINCIDE_BIT_KHR) != 0;
        self.distinct = (decc.flags & c.VK_VIDEO_DECODE_CAPABILITY_DPB_AND_OUTPUT_DISTINCT_BIT_KHR) != 0;
        self.max_dpb_slots = @min(@max(caps.maxDpbSlots, 2), 17);
        if (!self.coincide and !self.distinct) return error.NoH264Decode;
        self.bs_off_align = @max(caps.minBitstreamBufferOffsetAlignment, 1);
        self.bs_sz_align = @max(caps.minBitstreamBufferSizeAlignment, 1);
        self.enabled_ext_cnt = 0;
        for (req_exts) |e| {
            self.enabled_exts[self.enabled_ext_cnt] = e;
            self.enabled_ext_cnt += 1;
        }
        const opt_exts = [_][*:0]const u8{
            "VK_KHR_video_decode_h265",   "VK_KHR_video_decode_av1",         "VK_KHR_video_decode_vp9",
            "VK_KHR_video_maintenance1",  "VK_KHR_video_maintenance2",       "VK_KHR_synchronization2",
            "VK_KHR_timeline_semaphore",  "VK_KHR_sampler_ycbcr_conversion", "VK_KHR_external_semaphore_fd",
            "VK_EXT_physical_device_drm", "VK_KHR_push_descriptor",
        };
        for (opt_exts) |oe| if (self.hasExt(self.pd, oe) and self.enabled_ext_cnt < self.enabled_exts.len) {
            self.enabled_exts[self.enabled_ext_cnt] = oe;
            self.enabled_ext_cnt += 1;
            const s = std.mem.span(oe);
            if (std.mem.eql(u8, s, "VK_KHR_video_decode_h265")) self.has_h265 = true else if (std.mem.eql(u8, s, "VK_KHR_video_decode_av1")) self.has_av1 = true else if (std.mem.eql(u8, s, "VK_KHR_video_decode_vp9")) self.has_vp9 = true;
        };
        var f13: c.VkPhysicalDeviceVulkan13Features = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES };
        var f12: c.VkPhysicalDeviceVulkan12Features = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, .pNext = &f13 };
        var f2: c.VkPhysicalDeviceFeatures2 = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &f12 };
        var en13: c.VkPhysicalDeviceVulkan13Features = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES };
        var en12: c.VkPhysicalDeviceVulkan12Features = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, .pNext = &en13 };
        var dev_pnext: ?*const anyopaque = null;
        if (self.fn_.getPhysFeats2) |gf2| {
            gf2(self.pd, &f2);
            if (f12.timelineSemaphore != 0) en12.timelineSemaphore = c.VK_TRUE;
            if (f13.synchronization2 != 0) {
                en13.synchronization2 = c.VK_TRUE;
                self.has_sync2 = true;
            }
            if (en12.timelineSemaphore != 0 or en13.synchronization2 != 0) dev_pnext = &en12;
        }
        var prio: f32 = 1.0;
        var qcis: [2]c.VkDeviceQueueCreateInfo = .{
            .{ .sType = c.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueFamilyIndex = self.gfx_qf, .queueCount = 1, .pQueuePriorities = &prio },
            .{ .sType = c.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueFamilyIndex = self.dec_qf, .queueCount = 1, .pQueuePriorities = &prio },
        };
        const dci: c.VkDeviceCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
            .pNext = dev_pnext,
            .queueCreateInfoCount = if (self.gfx_qf == self.dec_qf) 1 else 2,
            .pQueueCreateInfos = &qcis,
            .enabledExtensionCount = self.enabled_ext_cnt,
            .ppEnabledExtensionNames = &self.enabled_exts,
        };
        if (self.fn_.createDevice.?(self.pd, &dci, null, &self.dev) != c.VK_SUCCESS) return error.VkDeviceFail;
        try self.loadDevFns();
        self.fn_.getDevQueue.?(self.dev, self.gfx_qf, 0, &self.gfx_q);
        self.fn_.getDevQueue.?(self.dev, self.dec_qf, 0, &self.dec_q);
        const gpi: c.VkCommandPoolCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, .flags = c.VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT, .queueFamilyIndex = self.gfx_qf };
        const dpi: c.VkCommandPoolCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, .flags = c.VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT, .queueFamilyIndex = self.dec_qf };
        if (self.fn_.createCmdPool.?(self.dev, &gpi, null, &self.gfx_pool) != c.VK_SUCCESS) return error.VkPoolFail;
        if (self.fn_.createCmdPool.?(self.dev, &dpi, null, &self.dec_pool) != c.VK_SUCCESS) return error.VkPoolFail;
        const gai: c.VkCommandBufferAllocateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = self.gfx_pool, .level = c.VK_COMMAND_BUFFER_LEVEL_PRIMARY, .commandBufferCount = 1 };
        const dai: c.VkCommandBufferAllocateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = self.dec_pool, .level = c.VK_COMMAND_BUFFER_LEVEL_PRIMARY, .commandBufferCount = 1 };
        if (self.fn_.allocCmdBufs.?(self.dev, &gai, &self.gfx_cmd) != c.VK_SUCCESS) return error.VkCmdFail;
        if (self.fn_.allocCmdBufs.?(self.dev, &dai, &self.dec_cmd) != c.VK_SUCCESS) return error.VkCmdFail;
        const fci: c.VkFenceCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
        if (self.fn_.createFence.?(self.dev, &fci, null, &self.gfx_fence) != c.VK_SUCCESS) return error.VkFenceFail;
        if (self.fn_.createFence.?(self.dev, &fci, null, &self.dec_fence) != c.VK_SUCCESS) return error.VkFenceFail;
        try self.initComputePipeline();
        self.available = true;
    }
    fn hasExt(self: *const VkVideoContext, pd: c.VkPhysicalDevice, name: [*:0]const u8) bool {
        return self.hasExts(pd, &[_][*:0]const u8{name});
    }
    fn hasExts(self: *const VkVideoContext, pd: c.VkPhysicalDevice, req: []const [*:0]const u8) bool {
        var n: u32 = 0;
        if (self.fn_.getPhysExts.?(pd, null, &n, null) != c.VK_SUCCESS or n == 0) return false;
        var buf: [512]c.VkExtensionProperties = undefined;
        var cap: u32 = @min(n, buf.len);
        if (self.fn_.getPhysExts.?(pd, null, &cap, &buf) != c.VK_SUCCESS) return false;
        for (req) |r| {
            const rs = std.mem.span(r);
            var ok = false;
            for (buf[0..cap]) |ep| if (std.mem.eql(u8, rs, std.mem.sliceTo(&ep.extensionName, 0))) {
                ok = true;
                break;
            };
            if (!ok) return false;
        }
        return true;
    }
    fn loadDevFns(self: *VkVideoContext) !void {
        const d = self.dev;
        const f = &self.fn_;
        f.destroyDevice = try loadDev(f, d, c.PFN_vkDestroyDevice, "vkDestroyDevice");
        f.devWaitIdle = try loadDev(f, d, c.PFN_vkDeviceWaitIdle, "vkDeviceWaitIdle");
        f.getDevQueue = try loadDev(f, d, c.PFN_vkGetDeviceQueue, "vkGetDeviceQueue");
        f.createCmdPool = try loadDev(f, d, c.PFN_vkCreateCommandPool, "vkCreateCommandPool");
        f.destroyCmdPool = try loadDev(f, d, c.PFN_vkDestroyCommandPool, "vkDestroyCommandPool");
        f.allocCmdBufs = try loadDev(f, d, c.PFN_vkAllocateCommandBuffers, "vkAllocateCommandBuffers");
        f.resetCmdBuf = try loadDev(f, d, c.PFN_vkResetCommandBuffer, "vkResetCommandBuffer");
        f.beginCmdBuf = try loadDev(f, d, c.PFN_vkBeginCommandBuffer, "vkBeginCommandBuffer");
        f.endCmdBuf = try loadDev(f, d, c.PFN_vkEndCommandBuffer, "vkEndCommandBuffer");
        f.queueSubmit = try loadDev(f, d, c.PFN_vkQueueSubmit, "vkQueueSubmit");
        f.queueSubmit2 = loadDev(f, d, c.PFN_vkQueueSubmit2, "vkQueueSubmit2") catch (loadDev(f, d, c.PFN_vkQueueSubmit2, "vkQueueSubmit2KHR") catch null);
        f.createFence = try loadDev(f, d, c.PFN_vkCreateFence, "vkCreateFence");
        f.destroyFence = try loadDev(f, d, c.PFN_vkDestroyFence, "vkDestroyFence");
        f.waitFences = try loadDev(f, d, c.PFN_vkWaitForFences, "vkWaitForFences");
        f.resetFences = try loadDev(f, d, c.PFN_vkResetFences, "vkResetFences");
        f.createImage = try loadDev(f, d, c.PFN_vkCreateImage, "vkCreateImage");
        f.destroyImage = try loadDev(f, d, c.PFN_vkDestroyImage, "vkDestroyImage");
        f.getImgMemReq = try loadDev(f, d, c.PFN_vkGetImageMemoryRequirements, "vkGetImageMemoryRequirements");
        f.bindImgMem = try loadDev(f, d, c.PFN_vkBindImageMemory, "vkBindImageMemory");
        f.getImgSubresLayout = try loadDev(f, d, c.PFN_vkGetImageSubresourceLayout, "vkGetImageSubresourceLayout");
        f.createImgView = try loadDev(f, d, c.PFN_vkCreateImageView, "vkCreateImageView");
        f.destroyImgView = try loadDev(f, d, c.PFN_vkDestroyImageView, "vkDestroyImageView");
        f.createBuffer = try loadDev(f, d, c.PFN_vkCreateBuffer, "vkCreateBuffer");
        f.destroyBuffer = try loadDev(f, d, c.PFN_vkDestroyBuffer, "vkDestroyBuffer");
        f.getBufMemReq = try loadDev(f, d, c.PFN_vkGetBufferMemoryRequirements, "vkGetBufferMemoryRequirements");
        f.bindBufMem = try loadDev(f, d, c.PFN_vkBindBufferMemory, "vkBindBufferMemory");
        f.allocMem = try loadDev(f, d, c.PFN_vkAllocateMemory, "vkAllocateMemory");
        f.freeMem = try loadDev(f, d, c.PFN_vkFreeMemory, "vkFreeMemory");
        f.mapMem = try loadDev(f, d, c.PFN_vkMapMemory, "vkMapMemory");
        f.unmapMem = try loadDev(f, d, c.PFN_vkUnmapMemory, "vkUnmapMemory");
        f.createSampler = try loadDev(f, d, c.PFN_vkCreateSampler, "vkCreateSampler");
        f.destroySampler = try loadDev(f, d, c.PFN_vkDestroySampler, "vkDestroySampler");
        f.createDescLayout = try loadDev(f, d, c.PFN_vkCreateDescriptorSetLayout, "vkCreateDescriptorSetLayout");
        f.destroyDescLayout = try loadDev(f, d, c.PFN_vkDestroyDescriptorSetLayout, "vkDestroyDescriptorSetLayout");
        f.createDescPool = try loadDev(f, d, c.PFN_vkCreateDescriptorPool, "vkCreateDescriptorPool");
        f.destroyDescPool = try loadDev(f, d, c.PFN_vkDestroyDescriptorPool, "vkDestroyDescriptorPool");
        f.allocDescSets = try loadDev(f, d, c.PFN_vkAllocateDescriptorSets, "vkAllocateDescriptorSets");
        f.updateDescSets = try loadDev(f, d, c.PFN_vkUpdateDescriptorSets, "vkUpdateDescriptorSets");
        f.createPipeLayout = try loadDev(f, d, c.PFN_vkCreatePipelineLayout, "vkCreatePipelineLayout");
        f.destroyPipeLayout = try loadDev(f, d, c.PFN_vkDestroyPipelineLayout, "vkDestroyPipelineLayout");
        f.createShaderMod = try loadDev(f, d, c.PFN_vkCreateShaderModule, "vkCreateShaderModule");
        f.destroyShaderMod = try loadDev(f, d, c.PFN_vkDestroyShaderModule, "vkDestroyShaderModule");
        f.createCompPipes = try loadDev(f, d, c.PFN_vkCreateComputePipelines, "vkCreateComputePipelines");
        f.destroyPipe = try loadDev(f, d, c.PFN_vkDestroyPipeline, "vkDestroyPipeline");
        f.cmdPipelineBarrier = try loadDev(f, d, c.PFN_vkCmdPipelineBarrier, "vkCmdPipelineBarrier");
        f.cmdBindPipe = try loadDev(f, d, c.PFN_vkCmdBindPipeline, "vkCmdBindPipeline");
        f.cmdBindDescSets = try loadDev(f, d, c.PFN_vkCmdBindDescriptorSets, "vkCmdBindDescriptorSets");
        f.cmdPushConst = try loadDev(f, d, c.PFN_vkCmdPushConstants, "vkCmdPushConstants");
        f.cmdDispatch = try loadDev(f, d, c.PFN_vkCmdDispatch, "vkCmdDispatch");
        f.cmdCopyImg = try loadDev(f, d, c.PFN_vkCmdCopyImage, "vkCmdCopyImage");
        f.cmdCopyImgToBuf = try loadDev(f, d, c.PFN_vkCmdCopyImageToBuffer, "vkCmdCopyImageToBuffer");
        f.getMemFd = try loadDev(f, d, c.PFN_vkGetMemoryFdKHR, "vkGetMemoryFdKHR");
        f.getImgDrmMod = try loadDev(f, d, c.PFN_vkGetImageDrmFormatModifierPropertiesEXT, "vkGetImageDrmFormatModifierPropertiesEXT");
        f.createVidSess = try loadDev(f, d, c.PFN_vkCreateVideoSessionKHR, "vkCreateVideoSessionKHR");
        f.destroyVidSess = try loadDev(f, d, c.PFN_vkDestroyVideoSessionKHR, "vkDestroyVideoSessionKHR");
        f.getVidSessMemReq = try loadDev(f, d, c.PFN_vkGetVideoSessionMemoryRequirementsKHR, "vkGetVideoSessionMemoryRequirementsKHR");
        f.bindVidSessMem = try loadDev(f, d, c.PFN_vkBindVideoSessionMemoryKHR, "vkBindVideoSessionMemoryKHR");
        f.createVidParams = try loadDev(f, d, c.PFN_vkCreateVideoSessionParametersKHR, "vkCreateVideoSessionParametersKHR");
        f.destroyVidParams = try loadDev(f, d, c.PFN_vkDestroyVideoSessionParametersKHR, "vkDestroyVideoSessionParametersKHR");
        f.cmdBeginVid = try loadDev(f, d, c.PFN_vkCmdBeginVideoCodingKHR, "vkCmdBeginVideoCodingKHR");
        f.cmdEndVid = try loadDev(f, d, c.PFN_vkCmdEndVideoCodingKHR, "vkCmdEndVideoCodingKHR");
        f.cmdCtrlVid = try loadDev(f, d, c.PFN_vkCmdControlVideoCodingKHR, "vkCmdControlVideoCodingKHR");
        f.cmdDecVid = try loadDev(f, d, c.PFN_vkCmdDecodeVideoKHR, "vkCmdDecodeVideoKHR");
    }
    fn initComputePipeline(self: *VkVideoContext) !void {
        const sci: c.VkSamplerCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO, .magFilter = c.VK_FILTER_LINEAR, .minFilter = c.VK_FILTER_LINEAR, .addressModeU = c.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE, .addressModeV = c.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE, .addressModeW = c.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE };
        if (self.fn_.createSampler.?(self.dev, &sci, null, &self.sampler) != c.VK_SUCCESS) return error.VkSamplerFail;
        const bindings = [_]c.VkDescriptorSetLayoutBinding{
            .{ .binding = 0, .descriptorType = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, .descriptorCount = 1, .stageFlags = c.VK_SHADER_STAGE_COMPUTE_BIT },
            .{ .binding = 1, .descriptorType = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, .descriptorCount = 1, .stageFlags = c.VK_SHADER_STAGE_COMPUTE_BIT },
            .{ .binding = 2, .descriptorType = c.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, .descriptorCount = 1, .stageFlags = c.VK_SHADER_STAGE_COMPUTE_BIT },
        };
        const dlci: c.VkDescriptorSetLayoutCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO, .bindingCount = bindings.len, .pBindings = &bindings };
        if (self.fn_.createDescLayout.?(self.dev, &dlci, null, &self.desc_layout) != c.VK_SUCCESS) return error.VkDescLayoutFail;
        const pcr: c.VkPushConstantRange = .{ .stageFlags = c.VK_SHADER_STAGE_COMPUTE_BIT, .offset = 0, .size = @sizeOf(PushParams) };
        const plci: c.VkPipelineLayoutCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO, .setLayoutCount = 1, .pSetLayouts = &self.desc_layout, .pushConstantRangeCount = 1, .pPushConstantRanges = &pcr };
        if (self.fn_.createPipeLayout.?(self.dev, &plci, null, &self.pipe_layout) != c.VK_SUCCESS) return error.VkPipeLayoutFail;
        const smci: c.VkShaderModuleCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, .codeSize = nv12_spv_words.len * 4, .pCode = &nv12_spv_words[0] };
        var sm: c.VkShaderModule = null;
        if (self.fn_.createShaderMod.?(self.dev, &smci, null, &sm) != c.VK_SUCCESS) return error.VkShaderFail;
        defer self.fn_.destroyShaderMod.?(self.dev, sm, null);
        const cpci: c.VkComputePipelineCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO, .stage = .{ .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = c.VK_SHADER_STAGE_COMPUTE_BIT, .module = sm, .pName = "main" }, .layout = self.pipe_layout };
        if (self.fn_.createCompPipes.?(self.dev, null, 1, &cpci, null, &self.comp_pipe) != c.VK_SUCCESS) return error.VkPipeFail;
    }
    pub fn findMemType(self: *const VkVideoContext, bits: u32, req: u32) !u32 {
        for (0..self.mem_props.memoryTypeCount) |i| if ((bits & (@as(u32, 1) << @intCast(i))) != 0 and (self.mem_props.memoryTypes[i].propertyFlags & req) == req) return @intCast(i);
        return error.NoMemType;
    }
    pub fn unload(self: *VkVideoContext) void {
        if (self.dev != null) {
            if (self.fn_.devWaitIdle) |f| _ = f(self.dev);
            if (self.comp_pipe != null) {
                self.fn_.destroyPipe.?(self.dev, self.comp_pipe, null);
                self.comp_pipe = null;
            }
            if (self.pipe_layout != null) {
                self.fn_.destroyPipeLayout.?(self.dev, self.pipe_layout, null);
                self.pipe_layout = null;
            }
            if (self.desc_layout != null) {
                self.fn_.destroyDescLayout.?(self.dev, self.desc_layout, null);
                self.desc_layout = null;
            }
            if (self.sampler != null) {
                self.fn_.destroySampler.?(self.dev, self.sampler, null);
                self.sampler = null;
            }
            if (self.gfx_fence != null) {
                self.fn_.destroyFence.?(self.dev, self.gfx_fence, null);
                self.gfx_fence = null;
            }
            if (self.dec_fence != null) {
                self.fn_.destroyFence.?(self.dev, self.dec_fence, null);
                self.dec_fence = null;
            }
            if (self.gfx_pool != null) {
                self.fn_.destroyCmdPool.?(self.dev, self.gfx_pool, null);
                self.gfx_pool = null;
            }
            if (self.dec_pool != null) {
                self.fn_.destroyCmdPool.?(self.dev, self.dec_pool, null);
                self.dec_pool = null;
            }
            self.fn_.destroyDevice.?(self.dev, null);
            self.dev = null;
        }
        if (self.inst != null) {
            self.fn_.destroyInstance.?(self.inst, null);
            self.inst = null;
        }
        self.available = false;
        self.probed = false;
    }
    pub fn deinit(self: *VkVideoContext) void {
        self.unload();
        // Keep libvulkan.so.1 mapped until process _exit to avoid SIGSEGV in detached driver threads / TLS destructors.
        self.lib = null;
    }
};

/// Shared DMA-BUF export pool with NVIDIA staging-copy fallback, dmabuf-feedback modifier negotiation,
/// cross-GPU LINEAR fallback, lazy 2->3 slot wl_buffer.release sync, and persistent readback staging.
pub const VkExportPool = struct {
    vk: *VkVideoContext,
    visible_w: u32,
    visible_h: u32,
    mods: [16]u64 = @splat(0),
    mod_cnt: u32 = 0,
    use_staging: bool = false,
    staging_img: c.VkImage = null,
    staging_mem: c.VkDeviceMemory = null,
    staging_view: c.VkImageView = null,
    staging_init: bool = false,
    exports: [EXPORT_SLOTS]ExportSlot = @splat(.{}),
    active_slots: u8 = 0,
    next_slot: u8 = 0,
    last_slot: u8 = 0,
    has_exported: bool = false,
    desc_pool: c.VkDescriptorPool = null,
    desc_set: c.VkDescriptorSet = null,
    rb_buf: c.VkBuffer = null,
    rb_mem: c.VkDeviceMemory = null,
    rb_ptr: ?[*]u8 = null,
    rb_cap: usize = 0,

    fn isAmdDcc(mod: u64) bool {
        return ((mod >> 56) == 0x02) and ((mod & (@as(u64, 1) << 13)) != 0);
    }
    fn modAllowed(mod: u64, hints: DmabufHints) bool {
        if (isAmdDcc(mod)) return false; // skip AMD DCC
        if (hints.xrgb_mods.len == 0) return true;
        for (hints.xrgb_mods) |hm| if (hm == mod) return true;
        return false;
    }
    pub fn init(vk: *VkVideoContext, vis_w: u32, vis_h: u32, hints: DmabufHints) !VkExportPool {
        var self: VkExportPool = .{ .vk = vk, .visible_w = vis_w, .visible_h = vis_h };
        errdefer self.deinit();
        const f = &vk.fn_;
        const d = vk.dev;
        const psizes = [_]c.VkDescriptorPoolSize{
            .{ .type = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, .descriptorCount = 2 },
            .{ .type = c.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, .descriptorCount = 1 },
        };
        const dpci: c.VkDescriptorPoolCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO, .maxSets = 1, .poolSizeCount = psizes.len, .pPoolSizes = &psizes };
        if (f.createDescPool.?(d, &dpci, null, &self.desc_pool) != c.VK_SUCCESS) return error.VkDescPoolFail;
        const dsai: c.VkDescriptorSetAllocateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO, .descriptorPool = self.desc_pool, .descriptorSetCount = 1, .pSetLayouts = &vk.desc_layout };
        if (f.allocDescSets.?(d, &dsai, &self.desc_set) != c.VK_SUCCESS) return error.VkDescAllocFail;

        const cross_gpu = hints.main_dev != 0 and !vk.isSameGpu(hints.main_dev);
        var ml: c.VkDrmFormatModifierPropertiesListEXT = .{ .sType = c.VK_STRUCTURE_TYPE_DRM_FORMAT_MODIFIER_PROPERTIES_LIST_EXT };
        var fp2: c.VkFormatProperties2 = .{ .sType = c.VK_STRUCTURE_TYPE_FORMAT_PROPERTIES_2, .pNext = &ml };
        f.getPhysFmtProps2.?(vk.pd, c.VK_FORMAT_B8G8R8A8_UNORM, &fp2);
        var mprops: [32]c.VkDrmFormatModifierPropertiesEXT = undefined;
        ml.drmFormatModifierCount = mprops.len;
        ml.pDrmFormatModifierProperties = &mprops;
        f.getPhysFmtProps2.?(vk.pd, c.VK_FORMAT_B8G8R8A8_UNORM, &fp2);
        const mp_slice = mprops[0..@min(ml.drmFormatModifierCount, mprops.len)];

        if (cross_gpu) {
            self.mods[0] = 0;
            self.mod_cnt = 1;
            var lin_storage = false;
            for (mp_slice) |mp| if (mp.drmFormatModifier == 0 and (mp.drmFormatModifierTilingFeatures & c.VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT) != 0) {
                lin_storage = true;
            };
            self.use_staging = !lin_storage;
        } else {
            // Pass 1: zero-copy compute storage modifiers intersecting compositor dmabuf feedback
            for (mp_slice) |mp| if (mp.drmFormatModifierPlaneCount == 1 and (mp.drmFormatModifierTilingFeatures & c.VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT) != 0 and modAllowed(mp.drmFormatModifier, hints)) {
                if (self.mod_cnt < self.mods.len) {
                    self.mods[self.mod_cnt] = mp.drmFormatModifier;
                    self.mod_cnt += 1;
                }
            };
            // Pass 2 (NVIDIA block-linear & drivers without STORAGE_IMAGE on DRM modifiers): TRANSFER_DST + internal staging copy
            if (self.mod_cnt == 0) {
                self.use_staging = true;
                for (mp_slice) |mp| if (mp.drmFormatModifierPlaneCount == 1 and (mp.drmFormatModifierTilingFeatures & c.VK_FORMAT_FEATURE_TRANSFER_DST_BIT) != 0 and modAllowed(mp.drmFormatModifier, hints)) {
                    if (self.mod_cnt < self.mods.len) {
                        self.mods[self.mod_cnt] = mp.drmFormatModifier;
                        self.mod_cnt += 1;
                    }
                };
            }
            if (self.mod_cnt == 0) {
                self.use_staging = true;
                for (mp_slice) |mp| if (mp.drmFormatModifierPlaneCount == 1 and !isAmdDcc(mp.drmFormatModifier) and (mp.drmFormatModifierTilingFeatures & c.VK_FORMAT_FEATURE_TRANSFER_DST_BIT) != 0) {
                    if (self.mod_cnt < self.mods.len) {
                        self.mods[self.mod_cnt] = mp.drmFormatModifier;
                        self.mod_cnt += 1;
                    }
                };
            }
            if (self.mod_cnt == 0) {
                self.mods[0] = 0;
                self.mod_cnt = 1;
                self.use_staging = true;
            }
        }
        // Try slot 0; if direct STORAGE export fails on a picky driver, transparently fall back to staging-copy mode!
        if (!self.use_staging) {
            self.createExportSlot(0) catch {
                self.destroyExportSlot(0);
                self.use_staging = true;
                try self.createStagingImage();
                try self.createExportSlot(0);
            };
        } else {
            try self.createStagingImage();
            try self.createExportSlot(0);
        }
        self.active_slots = 1;
        for (1..INIT_EXPORT_SLOTS) |s| {
            try self.createExportSlot(@intCast(s));
            self.active_slots = @intCast(s + 1);
        }
        return self;
    }
    fn createStagingImage(self: *VkExportPool) !void {
        if (self.staging_img != null) return;
        const f = &self.vk.fn_;
        const d = self.vk.dev;
        const ici: c.VkImageCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .imageType = c.VK_IMAGE_TYPE_2D,
            .format = c.VK_FORMAT_B8G8R8A8_UNORM,
            .extent = .{ .width = self.visible_w, .height = self.visible_h, .depth = 1 },
            .mipLevels = 1,
            .arrayLayers = 1,
            .samples = c.VK_SAMPLE_COUNT_1_BIT,
            .tiling = c.VK_IMAGE_TILING_OPTIMAL,
            .usage = c.VK_IMAGE_USAGE_STORAGE_BIT | c.VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
            .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
            .initialLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
        };
        if (f.createImage.?(d, &ici, null, &self.staging_img) != c.VK_SUCCESS) return error.VkStagingImgFail;
        var mr: c.VkMemoryRequirements = undefined;
        f.getImgMemReq.?(d, self.staging_img, &mr);
        const mai: c.VkMemoryAllocateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = mr.size, .memoryTypeIndex = try self.vk.findMemType(mr.memoryTypeBits, c.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT) };
        if (f.allocMem.?(d, &mai, null, &self.staging_mem) != c.VK_SUCCESS) return error.VkAllocFail;
        if (f.bindImgMem.?(d, self.staging_img, self.staging_mem, 0) != c.VK_SUCCESS) return error.VkBindFail;
        const iv: c.VkImageViewCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .image = self.staging_img, .viewType = c.VK_IMAGE_VIEW_TYPE_2D, .format = c.VK_FORMAT_B8G8R8A8_UNORM, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 } };
        if (f.createImgView.?(d, &iv, null, &self.staging_view) != c.VK_SUCCESS) return error.VkViewFail;
    }
    fn createExportSlot(self: *VkExportPool, s: u8) !void {
        const f = &self.vk.fn_;
        const d = self.vk.dev;
        var mod_list: c.VkImageDrmFormatModifierListCreateInfoEXT = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_LIST_CREATE_INFO_EXT, .drmFormatModifierCount = self.mod_cnt, .pDrmFormatModifiers = &self.mods };
        var ext_img: c.VkExternalMemoryImageCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO, .pNext = &mod_list, .handleTypes = c.VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT };
        const usage: u32 = if (self.use_staging) (c.VK_IMAGE_USAGE_TRANSFER_DST_BIT | c.VK_IMAGE_USAGE_TRANSFER_SRC_BIT) else (c.VK_IMAGE_USAGE_STORAGE_BIT | c.VK_IMAGE_USAGE_TRANSFER_SRC_BIT);
        const ici: c.VkImageCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .pNext = &ext_img,
            .imageType = c.VK_IMAGE_TYPE_2D,
            .format = c.VK_FORMAT_B8G8R8A8_UNORM,
            .extent = .{ .width = self.visible_w, .height = self.visible_h, .depth = 1 },
            .mipLevels = 1,
            .arrayLayers = 1,
            .samples = c.VK_SAMPLE_COUNT_1_BIT,
            .tiling = c.VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            .usage = usage,
            .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
            .initialLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
        };
        if (f.createImage.?(d, &ici, null, &self.exports[s].img) != c.VK_SUCCESS) return error.VkExportImgFail;
        var mr: c.VkMemoryRequirements = undefined;
        f.getImgMemReq.?(d, self.exports[s].img, &mr);
        var ded: c.VkMemoryDedicatedAllocateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO, .image = self.exports[s].img };
        var exp_ai: c.VkExportMemoryAllocateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO, .pNext = &ded, .handleTypes = c.VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT };
        const mai: c.VkMemoryAllocateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .pNext = &exp_ai, .allocationSize = mr.size, .memoryTypeIndex = try self.vk.findMemType(mr.memoryTypeBits, c.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT) };
        if (f.allocMem.?(d, &mai, null, &self.exports[s].mem) != c.VK_SUCCESS) return error.VkAllocFail;
        if (f.bindImgMem.?(d, self.exports[s].img, self.exports[s].mem, 0) != c.VK_SUCCESS) return error.VkBindFail;
        var mp_out: c.VkImageDrmFormatModifierPropertiesEXT = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_PROPERTIES_EXT };
        if (f.getImgDrmMod.?(d, self.exports[s].img, &mp_out) != c.VK_SUCCESS) return error.VkModFail;
        var lay: c.VkSubresourceLayout = undefined;
        const sub: c.VkImageSubresource = .{ .aspectMask = c.VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT, .mipLevel = 0, .arrayLayer = 0 };
        f.getImgSubresLayout.?(d, self.exports[s].img, &sub, &lay);
        const gfi: c.VkMemoryGetFdInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_MEMORY_GET_FD_INFO_KHR, .memory = self.exports[s].mem, .handleType = c.VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT };
        var fd_out: c_int = -1;
        if (f.getMemFd.?(d, &gfi, &fd_out) != c.VK_SUCCESS or fd_out < 0) return error.VkExportFdFail;
        self.exports[s].fd = fd_out;
        self.exports[s].modifier = mp_out.drmFormatModifier;
        self.exports[s].offset = @intCast(lay.offset);
        self.exports[s].stride = @intCast(lay.rowPitch);
        if (!self.use_staging) {
            const ev: c.VkImageViewCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .image = self.exports[s].img, .viewType = c.VK_IMAGE_VIEW_TYPE_2D, .format = c.VK_FORMAT_B8G8R8A8_UNORM, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 } };
            if (f.createImgView.?(d, &ev, null, &self.exports[s].view) != c.VK_SUCCESS) return error.VkViewFail;
        }
    }
    fn destroyExportSlot(self: *VkExportPool, s: usize) void {
        const f = &self.vk.fn_;
        const d = self.vk.dev;
        const e = &self.exports[s];
        if (e.fd >= 0) {
            _ = linux.close(e.fd);
            e.fd = -1;
        }
        if (d != null) {
            if (e.view != null) {
                f.destroyImgView.?(d, e.view, null);
                e.view = null;
            }
            if (e.img != null) {
                f.destroyImage.?(d, e.img, null);
                e.img = null;
            }
            if (e.mem != null) {
                f.freeMem.?(d, e.mem, null);
                e.mem = null;
            }
        }
        e.init_layout = false;
    }
    pub fn pickSlot(self: *VkExportPool, busy_mask: u8) u8 {
        for (0..self.active_slots) |off| {
            const s: u8 = @intCast((@as(usize, self.next_slot) + off) % self.active_slots);
            if ((busy_mask & (@as(u8, 1) << @intCast(s))) == 0) {
                self.next_slot = (s + 1) % self.active_slots;
                return s;
            }
        }
        if (self.active_slots < EXPORT_SLOTS) {
            const ns = self.active_slots;
            if (self.createExportSlot(ns)) |_| {
                self.active_slots += 1;
                self.next_slot = (ns + 1) % self.active_slots;
                return ns;
            } else |_| {
                self.destroyExportSlot(ns);
            }
        }
        const s = self.next_slot % self.active_slots;
        self.next_slot = (s + 1) % self.active_slots;
        return s;
    }
    pub fn exportInfo(self: *const VkExportPool, slot: u8) ExportSlotInfo {
        const e = self.exports[slot];
        return .{ .slot = slot, .fd = e.fd, .width = self.visible_w, .height = self.visible_h, .offset = e.offset, .stride = e.stride, .modifier = e.modifier };
    }
    pub fn convertNv12Views(
        self: *VkExportPool,
        y_view: c.VkImageView,
        uv_view: c.VkImageView,
        src_img0: c.VkImage,
        src_img1: c.VkImage,
        src_layer: u32,
        src_lay0: c.VkImageLayout,
        src_lay1: c.VkImageLayout,
        restore_src_layout: ?c.VkImageLayout,
        push: *const PushParams,
        busy_mask: u8,
        wait_sem: c.VkSemaphore,
        wait_val: u64,
    ) !ExportSlotInfo {
        const slot = self.pickSlot(busy_mask);
        const f = &self.vk.fn_;
        const d = self.vk.dev;
        const cmd = self.vk.gfx_cmd;
        const iy: c.VkDescriptorImageInfo = .{ .sampler = self.vk.sampler, .imageView = y_view, .imageLayout = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL };
        const iuv: c.VkDescriptorImageInfo = .{ .sampler = self.vk.sampler, .imageView = uv_view, .imageLayout = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL };
        const idst: c.VkDescriptorImageInfo = .{ .imageView = if (self.use_staging) self.staging_view else self.exports[slot].view, .imageLayout = c.VK_IMAGE_LAYOUT_GENERAL };
        const ws = [_]c.VkWriteDescriptorSet{
            .{ .sType = c.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = self.desc_set, .dstBinding = 0, .descriptorCount = 1, .descriptorType = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, .pImageInfo = &iy },
            .{ .sType = c.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = self.desc_set, .dstBinding = 1, .descriptorCount = 1, .descriptorType = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, .pImageInfo = &iuv },
            .{ .sType = c.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = self.desc_set, .dstBinding = 2, .descriptorCount = 1, .descriptorType = c.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, .pImageInfo = &idst },
        };
        f.updateDescSets.?(d, ws.len, &ws, 0, null);
        _ = f.resetCmdBuf.?(cmd, 0);
        const bi: c.VkCommandBufferBeginInfo = .{ .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, .flags = c.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT };
        if (f.beginCmdBuf.?(cmd, &bi) != c.VK_SUCCESS) return error.VkCmdFail;
        var pre: [3]c.VkImageMemoryBarrier = undefined;
        var pre_n: u32 = 0;
        if (src_img0 != null and src_lay0 != c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL) {
            pre[pre_n] = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .dstAccessMask = c.VK_ACCESS_SHADER_READ_BIT, .oldLayout = src_lay0, .newLayout = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .image = src_img0, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .baseArrayLayer = src_layer, .layerCount = 1 } };
            pre_n += 1;
        }
        if (src_img1 != null and src_img1 != src_img0 and src_lay1 != c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL) {
            pre[pre_n] = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .dstAccessMask = c.VK_ACCESS_SHADER_READ_BIT, .oldLayout = src_lay1, .newLayout = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .image = src_img1, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .baseArrayLayer = src_layer, .layerCount = 1 } };
            pre_n += 1;
        }
        if (self.use_staging) {
            pre[pre_n] = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .dstAccessMask = c.VK_ACCESS_SHADER_WRITE_BIT, .oldLayout = if (self.staging_init) c.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL else c.VK_IMAGE_LAYOUT_UNDEFINED, .newLayout = c.VK_IMAGE_LAYOUT_GENERAL, .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .image = self.staging_img, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 } };
            self.staging_init = true;
            pre_n += 1;
        } else {
            pre[pre_n] = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .dstAccessMask = c.VK_ACCESS_SHADER_WRITE_BIT, .oldLayout = if (self.exports[slot].init_layout) c.VK_IMAGE_LAYOUT_GENERAL else c.VK_IMAGE_LAYOUT_UNDEFINED, .newLayout = c.VK_IMAGE_LAYOUT_GENERAL, .srcQueueFamilyIndex = if (self.exports[slot].init_layout) c.VK_QUEUE_FAMILY_EXTERNAL else c.VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = if (self.exports[slot].init_layout) self.vk.gfx_qf else c.VK_QUEUE_FAMILY_IGNORED, .image = self.exports[slot].img, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 } };
            self.exports[slot].init_layout = true;
            pre_n += 1;
        }
        f.cmdPipelineBarrier.?(cmd, c.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, c.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, 0, 0, null, 0, null, pre_n, &pre);
        f.cmdBindPipe.?(cmd, c.VK_PIPELINE_BIND_POINT_COMPUTE, self.vk.comp_pipe);
        f.cmdBindDescSets.?(cmd, c.VK_PIPELINE_BIND_POINT_COMPUTE, self.vk.pipe_layout, 0, 1, &self.desc_set, 0, null);
        f.cmdPushConst.?(cmd, self.vk.pipe_layout, c.VK_SHADER_STAGE_COMPUTE_BIT, 0, @sizeOf(PushParams), push);
        f.cmdDispatch.?(cmd, (self.visible_w + 15) / 16, (self.visible_h + 15) / 16, 1);
        if (self.use_staging) {
            const to_copy = [_]c.VkImageMemoryBarrier{
                .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .srcAccessMask = c.VK_ACCESS_SHADER_WRITE_BIT, .dstAccessMask = c.VK_ACCESS_TRANSFER_READ_BIT, .oldLayout = c.VK_IMAGE_LAYOUT_GENERAL, .newLayout = c.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .image = self.staging_img, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 } },
                .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .dstAccessMask = c.VK_ACCESS_TRANSFER_WRITE_BIT, .oldLayout = if (self.exports[slot].init_layout) c.VK_IMAGE_LAYOUT_GENERAL else c.VK_IMAGE_LAYOUT_UNDEFINED, .newLayout = c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, .srcQueueFamilyIndex = if (self.exports[slot].init_layout) c.VK_QUEUE_FAMILY_EXTERNAL else c.VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = if (self.exports[slot].init_layout) self.vk.gfx_qf else c.VK_QUEUE_FAMILY_IGNORED, .image = self.exports[slot].img, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 } },
            };
            self.exports[slot].init_layout = true;
            f.cmdPipelineBarrier.?(cmd, c.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, c.VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, null, 0, null, to_copy.len, &to_copy);
            const copy_reg: c.VkImageCopy = .{
                .srcSubresource = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .layerCount = 1 },
                .dstSubresource = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .layerCount = 1 },
                .extent = .{ .width = self.visible_w, .height = self.visible_h, .depth = 1 },
            };
            f.cmdCopyImg.?(cmd, self.staging_img, c.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, self.exports[slot].img, c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &copy_reg);
            const post_copy: c.VkImageMemoryBarrier = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .srcAccessMask = c.VK_ACCESS_TRANSFER_WRITE_BIT, .dstAccessMask = c.VK_ACCESS_MEMORY_READ_BIT, .oldLayout = c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, .newLayout = c.VK_IMAGE_LAYOUT_GENERAL, .srcQueueFamilyIndex = self.vk.gfx_qf, .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_EXTERNAL, .image = self.exports[slot].img, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 } };
            f.cmdPipelineBarrier.?(cmd, c.VK_PIPELINE_STAGE_TRANSFER_BIT, c.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, 0, 0, null, 0, null, 1, &post_copy);
        } else {
            const post: c.VkImageMemoryBarrier = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .srcAccessMask = c.VK_ACCESS_SHADER_WRITE_BIT, .dstAccessMask = c.VK_ACCESS_MEMORY_READ_BIT, .oldLayout = c.VK_IMAGE_LAYOUT_GENERAL, .newLayout = c.VK_IMAGE_LAYOUT_GENERAL, .srcQueueFamilyIndex = self.vk.gfx_qf, .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_EXTERNAL, .image = self.exports[slot].img, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 } };
            f.cmdPipelineBarrier.?(cmd, c.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, c.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, 0, 0, null, 0, null, 1, &post);
        }
        if (restore_src_layout) |rl| if (src_img0 != null) {
            const restore_b: c.VkImageMemoryBarrier = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .srcAccessMask = c.VK_ACCESS_SHADER_READ_BIT, .dstAccessMask = 0, .oldLayout = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, .newLayout = rl, .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .image = src_img0, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .baseArrayLayer = src_layer, .layerCount = 1 } };
            f.cmdPipelineBarrier.?(cmd, c.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, c.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, 0, 0, null, 0, null, 1, &restore_b);
        };
        if (f.endCmdBuf.?(cmd) != c.VK_SUCCESS) return error.VkCmdFail;
        self.vk.lockQueue();
        defer self.vk.unlockQueue();
        _ = f.resetFences.?(d, 1, &self.vk.gfx_fence);
        if (wait_sem != null and f.queueSubmit2 != null and self.vk.has_sync2) {
            const winfo: c.VkSemaphoreSubmitInfo = .{ .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO, .semaphore = wait_sem, .value = wait_val, .stageMask = c.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT };
            const sinfo: c.VkSemaphoreSubmitInfo = .{ .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO, .semaphore = wait_sem, .value = wait_val + 1, .stageMask = c.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT };
            const cinfo: c.VkCommandBufferSubmitInfo = .{ .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO, .commandBuffer = cmd };
            const si2: c.VkSubmitInfo2 = .{ .sType = c.VK_STRUCTURE_TYPE_SUBMIT_INFO_2, .waitSemaphoreInfoCount = 1, .pWaitSemaphoreInfos = &winfo, .commandBufferInfoCount = 1, .pCommandBufferInfos = &cinfo, .signalSemaphoreInfoCount = 1, .pSignalSemaphoreInfos = &sinfo };
            if (f.queueSubmit2.?(self.vk.gfx_q, 1, &si2, self.vk.gfx_fence) != c.VK_SUCCESS) return error.VkSubmitFail;
        } else {
            const si: c.VkSubmitInfo = .{ .sType = c.VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &cmd };
            if (f.queueSubmit.?(self.vk.gfx_q, 1, &si, self.vk.gfx_fence) != c.VK_SUCCESS) return error.VkSubmitFail;
        }
        if (f.waitFences.?(d, 1, &self.vk.gfx_fence, c.VK_TRUE, 2_000_000_000) != c.VK_SUCCESS) return error.VkTimeout;
        self.last_slot = slot;
        self.has_exported = true;
        return self.exportInfo(slot);
    }
    /// Zero-copy GPU conversion of an FFmpeg shared-device AVVkFrame (NV12) directly into a Wayland DMA-BUF export slot.
    pub fn convertAvVkFrame(self: *VkExportPool, vkf: *c.AVVkFrame, push: *const PushParams, busy_mask: u8) !ExportSlotInfo {
        const f = &self.vk.fn_;
        const d = self.vk.dev;
        if (vkf.img[0] == null) return error.BadVkFrame;
        const multi_img = vkf.img[1] != null;
        var su: c.VkImageViewUsageCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_USAGE_CREATE_INFO, .usage = c.VK_IMAGE_USAGE_SAMPLED_BIT };
        const yci: c.VkImageViewCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .pNext = &su, .image = vkf.img[0], .viewType = c.VK_IMAGE_VIEW_TYPE_2D, .format = c.VK_FORMAT_R8_UNORM, .subresourceRange = .{ .aspectMask = if (multi_img) c.VK_IMAGE_ASPECT_COLOR_BIT else c.VK_IMAGE_ASPECT_PLANE_0_BIT, .levelCount = 1, .layerCount = 1 } };
        const uvci: c.VkImageViewCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .pNext = &su, .image = if (multi_img) vkf.img[1] else vkf.img[0], .viewType = c.VK_IMAGE_VIEW_TYPE_2D, .format = c.VK_FORMAT_R8G8_UNORM, .subresourceRange = .{ .aspectMask = if (multi_img) c.VK_IMAGE_ASPECT_COLOR_BIT else c.VK_IMAGE_ASPECT_PLANE_1_BIT, .levelCount = 1, .layerCount = 1 } };
        var yv: c.VkImageView = null;
        var uvv: c.VkImageView = null;
        if (f.createImgView.?(d, &yci, null, &yv) != c.VK_SUCCESS) return error.VkViewFail;
        defer f.destroyImgView.?(d, yv, null);
        if (f.createImgView.?(d, &uvci, null, &uvv) != c.VK_SUCCESS) return error.VkViewFail;
        defer f.destroyImgView.?(d, uvv, null);
        const info = try self.convertNv12Views(yv, uvv, vkf.img[0], vkf.img[1], 0, vkf.layout[0], vkf.layout[1], null, push, busy_mask, vkf.sem[0], vkf.sem_value[0]);
        if (vkf.sem[0] != null and f.queueSubmit2 != null and self.vk.has_sync2) vkf.sem_value[0] += 1;
        const sampled_access: @TypeOf(vkf.access[0]) = if (@bitSizeOf(@TypeOf(vkf.access[0])) >= 64)
            c.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT
        else
            c.VK_ACCESS_SHADER_READ_BIT;
        vkf.layout[0] = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
        vkf.access[0] = sampled_access;
        if (multi_img) {
            vkf.layout[1] = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
            vkf.access[1] = sampled_access;
        }
        return info;
    }
    /// Copies the last exported GPU image to the host-visible readback buffer and returns a zero-copy borrowed slice.
    pub fn readbackLastFrame(self: *VkExportPool) ?[]const u8 {
        if (!self.has_exported or self.visible_w == 0 or self.visible_h == 0) return null;
        const row_b: usize = @as(usize, self.visible_w) * 4;
        const need: usize = row_b * self.visible_h;
        const f = &self.vk.fn_;
        const d = self.vk.dev;
        if (self.rb_buf == null or self.rb_cap < need) {
            if (self.rb_ptr != null) {
                f.unmapMem.?(d, self.rb_mem);
                self.rb_ptr = null;
            }
            if (self.rb_buf != null) {
                f.destroyBuffer.?(d, self.rb_buf, null);
                self.rb_buf = null;
            }
            if (self.rb_mem != null) {
                f.freeMem.?(d, self.rb_mem, null);
                self.rb_mem = null;
            }
            const bci: c.VkBufferCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = need, .usage = c.VK_BUFFER_USAGE_TRANSFER_DST_BIT, .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE };
            if (f.createBuffer.?(d, &bci, null, &self.rb_buf) != c.VK_SUCCESS) return null;
            var mr: c.VkMemoryRequirements = undefined;
            f.getBufMemReq.?(d, self.rb_buf, &mr);
            const mt = self.vk.findMemType(mr.memoryTypeBits, c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | c.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT | c.VK_MEMORY_PROPERTY_HOST_CACHED_BIT) catch
                (self.vk.findMemType(mr.memoryTypeBits, c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | c.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT) catch return null);
            const mai: c.VkMemoryAllocateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = mr.size, .memoryTypeIndex = mt };
            if (f.allocMem.?(d, &mai, null, &self.rb_mem) != c.VK_SUCCESS) return null;
            if (f.bindBufMem.?(d, self.rb_buf, self.rb_mem, 0) != c.VK_SUCCESS) return null;
            var mapped: ?*anyopaque = null;
            if (f.mapMem.?(d, self.rb_mem, 0, need, 0, &mapped) != c.VK_SUCCESS or mapped == null) return null;
            self.rb_ptr = @ptrCast(mapped.?);
            self.rb_cap = need;
        }
        const cmd = self.vk.gfx_cmd;
        _ = f.resetCmdBuf.?(cmd, 0);
        const bi: c.VkCommandBufferBeginInfo = .{ .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, .flags = c.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT };
        if (f.beginCmdBuf.?(cmd, &bi) != c.VK_SUCCESS) return null;
        const reg: c.VkBufferImageCopy = .{ .imageSubresource = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .layerCount = 1 }, .imageExtent = .{ .width = self.visible_w, .height = self.visible_h, .depth = 1 } };
        const use_local_staging = self.use_staging and self.staging_img != null and self.staging_init;
        if (use_local_staging) {
            f.cmdCopyImgToBuf.?(cmd, self.staging_img, c.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, self.rb_buf, 1, &reg);
        } else {
            const exp_img = self.exports[self.last_slot].img;
            const acq: c.VkImageMemoryBarrier = .{
                .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
                .srcAccessMask = 0,
                .dstAccessMask = c.VK_ACCESS_TRANSFER_READ_BIT,
                .oldLayout = c.VK_IMAGE_LAYOUT_GENERAL,
                .newLayout = c.VK_IMAGE_LAYOUT_GENERAL,
                .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_EXTERNAL,
                .dstQueueFamilyIndex = self.vk.gfx_qf,
                .image = exp_img,
                .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 },
            };
            f.cmdPipelineBarrier.?(cmd, c.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, c.VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, null, 0, null, 1, &acq);
            f.cmdCopyImgToBuf.?(cmd, exp_img, c.VK_IMAGE_LAYOUT_GENERAL, self.rb_buf, 1, &reg);
            const rel: c.VkImageMemoryBarrier = .{
                .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
                .srcAccessMask = c.VK_ACCESS_TRANSFER_READ_BIT,
                .dstAccessMask = 0,
                .oldLayout = c.VK_IMAGE_LAYOUT_GENERAL,
                .newLayout = c.VK_IMAGE_LAYOUT_GENERAL,
                .srcQueueFamilyIndex = self.vk.gfx_qf,
                .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_EXTERNAL,
                .image = exp_img,
                .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 },
            };
            f.cmdPipelineBarrier.?(cmd, c.VK_PIPELINE_STAGE_TRANSFER_BIT, c.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, 0, 0, null, 0, null, 1, &rel);
        }
        const host_b: c.VkBufferMemoryBarrier = .{
            .sType = c.VK_STRUCTURE_TYPE_BUFFER_MEMORY_BARRIER,
            .srcAccessMask = c.VK_ACCESS_TRANSFER_WRITE_BIT,
            .dstAccessMask = c.VK_ACCESS_HOST_READ_BIT,
            .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
            .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
            .buffer = self.rb_buf,
            .offset = 0,
            .size = need,
        };
        f.cmdPipelineBarrier.?(cmd, c.VK_PIPELINE_STAGE_TRANSFER_BIT, c.VK_PIPELINE_STAGE_HOST_BIT, 0, 0, null, 1, &host_b, 0, null);
        if (f.endCmdBuf.?(cmd) != c.VK_SUCCESS) return null;
        self.vk.lockQueue();
        defer self.vk.unlockQueue();
        _ = f.resetFences.?(d, 1, &self.vk.gfx_fence);
        const si: c.VkSubmitInfo = .{ .sType = c.VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &cmd };
        if (f.queueSubmit.?(self.vk.gfx_q, 1, &si, self.vk.gfx_fence) != c.VK_SUCCESS) return null;
        if (f.waitFences.?(d, 1, &self.vk.gfx_fence, c.VK_TRUE, 2_000_000_000) != c.VK_SUCCESS) return null;
        return self.rb_ptr.?[0..need];
    }
    pub fn deinit(self: *VkExportPool) void {
        const f = &self.vk.fn_;
        const d = self.vk.dev;
        if (d != null) {
            if (f.devWaitIdle) |wi| _ = wi(d);
            if (self.rb_ptr != null) {
                f.unmapMem.?(d, self.rb_mem);
                self.rb_ptr = null;
            }
            if (self.rb_buf != null) {
                f.destroyBuffer.?(d, self.rb_buf, null);
                self.rb_buf = null;
            }
            if (self.rb_mem != null) {
                f.freeMem.?(d, self.rb_mem, null);
                self.rb_mem = null;
            }
            if (self.desc_pool != null) {
                f.destroyDescPool.?(d, self.desc_pool, null);
                self.desc_pool = null;
            }
            if (self.staging_view != null) {
                f.destroyImgView.?(d, self.staging_view, null);
                self.staging_view = null;
            }
            if (self.staging_img != null) {
                f.destroyImage.?(d, self.staging_img, null);
                self.staging_img = null;
            }
            if (self.staging_mem != null) {
                f.freeMem.?(d, self.staging_mem, null);
                self.staging_mem = null;
            }
        }
        for (0..EXPORT_SLOTS) |s| self.destroyExportSlot(s);
    }
};

pub const VkH264Decoder = struct {
    gpa: std.mem.Allocator,
    vk: *VkVideoContext,
    trk: mp4.Mp4Track,
    sps: h264.ParsedSps,
    pps: h264.ParsedPps,
    dpb: h264.DpbState,
    sess: c.VkVideoSessionKHR = null,
    sess_mems: [8]c.VkDeviceMemory = @splat(null),
    sess_mem_cnt: u32 = 0,
    params: c.VkVideoSessionParametersKHR = null,
    dpb_img: c.VkImage = null,
    dpb_mem: c.VkDeviceMemory = null,
    dpb_views: [17]c.VkImageView = @splat(null),
    dpb_y_views: [17]c.VkImageView = @splat(null),
    dpb_uv_views: [17]c.VkImageView = @splat(null),
    dst_img: c.VkImage = null,
    dst_mem: c.VkDeviceMemory = null,
    dst_layers: u8 = 1,
    dst_vid_views: [4]c.VkImageView = @splat(null),
    dst_y_views: [4]c.VkImageView = @splat(null),
    dst_uv_views: [4]c.VkImageView = @splat(null),
    use_coincide: bool = false,
    pool: VkExportPool = undefined,
    has_pool: bool = false,
    bs_buf: c.VkBuffer = null,
    bs_mem: c.VkDeviceMemory = null,
    bs_cap: usize = 0,
    bs_ptr: ?[*]u8 = null,
    sample_idx: usize = 0,
    gop_id: u32 = 0,
    need_reset: bool = true,
    slot_init: [17]bool = @splat(false),
    slot_layout: [17]c.VkImageLayout = @splat(c.VK_IMAGE_LAYOUT_UNDEFINED),
    dst_layout: [4]c.VkImageLayout = @splat(c.VK_IMAGE_LAYOUT_UNDEFINED),
    reorder: [4]ReorderItem = @splat(.{}),
    visible_w: u32 = 0,
    visible_h: u32 = 0,
    coded_w: u32 = 0,
    coded_h: u32 = 0,
    frame_interval_ns: u64 = 16_666_666,
    loop_on_eof: bool = true,
    push: PushParams = undefined,
    fp: cfg.PaperParams = .{},
    fp_seed: u32 = 0,
    brightness: f32 = 1.0,

    pub fn open(gpa: std.mem.Allocator, path: []const u8, vk: *VkVideoContext, fps_limit: u32) !*VkH264Decoder {
        return openWithHints(gpa, path, vk, fps_limit, .{});
    }
    pub fn openWithHints(gpa: std.mem.Allocator, path: []const u8, vk: *VkVideoContext, fps_limit: u32, hints: DmabufHints) !*VkH264Decoder {
        if (!vk.ensureReadyHints(hints) or !vk.h264_ok) return error.VkVideoUnavailable;
        var trk = try mp4.openMp4(gpa, path, true);
        errdefer trk.deinit(gpa);
        if (!std.mem.eql(u8, &trk.codec, "avc1") and !std.mem.eql(u8, &trk.codec, "avc3")) return error.NotH264;
        if (trk.sps_cnt == 0 or trk.pps_cnt == 0) return error.MissingAvcc;
        const sps = try h264.parseSps(trk.spsSlice(0));
        if (sps.std_sps.bit_depth_luma_minus8 != 0 or sps.std_sps.chroma_format_idc != c.STD_VIDEO_H264_CHROMA_FORMAT_IDC_420 or sps.std_sps.flags.frame_mbs_only_flag == 0) return error.UnsupportedH264;
        if (sps.transfer == 16 or sps.transfer == 18 or trk.color.transfer == 16 or trk.color.transfer == 18) return error.HdrNeedsTonemap;
        const pps = try h264.parsePps(trk.ppsSlice(0), @intCast(sps.std_sps.chroma_format_idc));
        const self = try gpa.create(VkH264Decoder);
        errdefer gpa.destroy(self);
        const reorder = if (!trk.has_b_frames) @as(u8, 0) else @max(@as(u8, 1), trk.maxReorderDepth());
        const dst_layers: u8 = @intCast(std.math.clamp(@as(u32, reorder) + 1, 1, 4));
        const vw = if (sps.vis_w > 0) sps.vis_w else trk.width;
        const vh = if (sps.vis_h > 0) sps.vis_h else trk.height;
        var fps: f64 = @as(f64, @floatFromInt(trk.fpsMillihz())) / 1000.0;
        if (fps < 1.0 or fps > 240.0) fps = 30.0;
        if (fps_limit > 0) fps = @min(fps, @as(f64, @floatFromInt(fps_limit)));
        const full = sps.full_range or trk.color.full_range;
        const mc: u16 = if (sps.has_vui and sps.vui.flags.color_description_present_flag != 0) sps.matrix_coeffs else trk.color.matrix;
        const use_coincide = vk.coincide;
        var dpb = h264.DpbState.init(sps.std_sps.max_num_ref_frames);
        if (use_coincide) {
            dpb.max_slots = @intCast(@min(vk.max_dpb_slots, @max(@as(u32, dpb.max_refs) + 1, @as(u32, dpb.max_refs) + dst_layers + 1)));
        }
        self.* = .{
            .gpa = gpa,
            .vk = vk,
            .trk = trk,
            .sps = sps,
            .pps = pps,
            .dpb = dpb,
            .dst_layers = dst_layers,
            .use_coincide = use_coincide,
            .visible_w = vw,
            .visible_h = vh,
            .coded_w = sps.coded_w,
            .coded_h = sps.coded_h,
            .frame_interval_ns = @max(@as(u64, @intFromFloat(@as(f64, std.time.ns_per_s) / fps)), 4 * std.time.ns_per_ms),
            .push = makePushParams(vw, vh, sps.coded_w, sps.coded_h, full, mc, .{}, 0, 1.0),
        };
        errdefer self.destroyResources();
        try self.initSession(hints);
        return self;
    }
    fn initSession(self: *VkH264Decoder, hints: DmabufHints) !void {
        const f = &self.vk.fn_;
        const d = self.vk.dev;
        var h264p: c.VkVideoDecodeH264ProfileInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_DECODE_H264_PROFILE_INFO_KHR, .stdProfileIdc = self.sps.std_sps.profile_idc, .pictureLayout = c.VK_VIDEO_DECODE_H264_PICTURE_LAYOUT_PROGRESSIVE_KHR };
        var prof: c.VkVideoProfileInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_PROFILE_INFO_KHR, .pNext = &h264p, .videoCodecOperation = c.VK_VIDEO_CODEC_OPERATION_DECODE_H264_BIT_KHR, .chromaSubsampling = c.VK_VIDEO_CHROMA_SUBSAMPLING_420_BIT_KHR, .lumaBitDepth = c.VK_VIDEO_COMPONENT_BIT_DEPTH_8_BIT_KHR, .chromaBitDepth = c.VK_VIDEO_COMPONENT_BIT_DEPTH_8_BIT_KHR };
        var stdh: c.VkExtensionProperties = std.mem.zeroes(c.VkExtensionProperties);
        _ = std.fmt.bufPrintSentinel(&stdh.extensionName, "{s}", .{"VK_STD_vulkan_video_codec_h264_decode"}, 0) catch unreachable;
        stdh.specVersion = c.VK_STD_VULKAN_VIDEO_CODEC_H264_DECODE_SPEC_VERSION;
        const vsci: c.VkVideoSessionCreateInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_SESSION_CREATE_INFO_KHR, .queueFamilyIndex = self.vk.dec_qf, .pVideoProfile = &prof, .pictureFormat = c.VK_FORMAT_G8_B8R8_2PLANE_420_UNORM, .maxCodedExtent = .{ .width = self.coded_w, .height = self.coded_h }, .referencePictureFormat = c.VK_FORMAT_G8_B8R8_2PLANE_420_UNORM, .maxDpbSlots = self.dpb.max_slots, .maxActiveReferencePictures = self.dpb.max_refs, .pStdHeaderVersion = &stdh };
        if (f.createVidSess.?(d, &vsci, null, &self.sess) != c.VK_SUCCESS) return error.VkSessFail;
        var mcnt: u32 = self.sess_mems.len;
        var mrs: [8]c.VkVideoSessionMemoryRequirementsKHR = undefined;
        for (&mrs) |*m| m.* = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_SESSION_MEMORY_REQUIREMENTS_KHR };
        if (f.getVidSessMemReq.?(d, self.sess, &mcnt, &mrs) != c.VK_SUCCESS) return error.VkSessMemFail;
        var binds: [8]c.VkBindVideoSessionMemoryInfoKHR = undefined;
        for (0..mcnt) |i| {
            const mt = self.vk.findMemType(mrs[i].memoryRequirements.memoryTypeBits, c.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT) catch try self.vk.findMemType(mrs[i].memoryRequirements.memoryTypeBits, 0);
            const mai: c.VkMemoryAllocateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = mrs[i].memoryRequirements.size, .memoryTypeIndex = mt };
            if (f.allocMem.?(d, &mai, null, &self.sess_mems[i]) != c.VK_SUCCESS) return error.VkAllocFail;
            self.sess_mem_cnt = @intCast(i + 1);
            binds[i] = .{ .sType = c.VK_STRUCTURE_TYPE_BIND_VIDEO_SESSION_MEMORY_INFO_KHR, .memoryBindIndex = mrs[i].memoryBindIndex, .memory = self.sess_mems[i], .memoryOffset = 0, .memorySize = mrs[i].memoryRequirements.size };
        }
        if (f.bindVidSessMem.?(d, self.sess, mcnt, &binds) != c.VK_SUCCESS) return error.VkBindSessFail;
        var std_sps = self.sps.std_sps;
        if (self.sps.has_scaling) std_sps.pScalingLists = &self.sps.scaling;
        if (self.sps.has_vui) std_sps.pSequenceParameterSetVui = &self.sps.vui;
        if (std_sps.num_ref_frames_in_pic_order_cnt_cycle > 0) std_sps.pOffsetForRefFrame = &self.sps.offsets;
        var std_pps = self.pps.std_pps;
        if (self.pps.has_scaling) std_pps.pScalingLists = &self.pps.scaling;
        var h264_add: c.VkVideoDecodeH264SessionParametersAddInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_DECODE_H264_SESSION_PARAMETERS_ADD_INFO_KHR, .stdSPSCount = 1, .pStdSPSs = @ptrCast(&std_sps), .stdPPSCount = 1, .pStdPPSs = @ptrCast(&std_pps) };
        var h264_ci: c.VkVideoDecodeH264SessionParametersCreateInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_DECODE_H264_SESSION_PARAMETERS_CREATE_INFO_KHR, .maxStdSPSCount = 1, .maxStdPPSCount = 1, .pParametersAddInfo = &h264_add };
        const pci: c.VkVideoSessionParametersCreateInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_SESSION_PARAMETERS_CREATE_INFO_KHR, .pNext = &h264_ci, .videoSession = self.sess };
        if (f.createVidParams.?(d, &pci, null, &self.params) != c.VK_SUCCESS) return error.VkParamsFail;
        var plist: c.VkVideoProfileListInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_PROFILE_LIST_INFO_KHR, .profileCount = 1, .pProfiles = &prof };
        const qfs = [_]u32{ self.vk.gfx_qf, self.vk.dec_qf };
        const conc = self.vk.gfx_qf != self.vk.dec_qf;
        const dpbi: c.VkImageCreateInfo = if (self.use_coincide) .{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .pNext = &plist,
            .flags = c.VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT | c.VK_IMAGE_CREATE_EXTENDED_USAGE_BIT,
            .imageType = c.VK_IMAGE_TYPE_2D,
            .format = c.VK_FORMAT_G8_B8R8_2PLANE_420_UNORM,
            .extent = .{ .width = self.coded_w, .height = self.coded_h, .depth = 1 },
            .mipLevels = 1,
            .arrayLayers = self.dpb.max_slots,
            .samples = c.VK_SAMPLE_COUNT_1_BIT,
            .tiling = c.VK_IMAGE_TILING_OPTIMAL,
            .usage = c.VK_IMAGE_USAGE_VIDEO_DECODE_DPB_BIT_KHR | c.VK_IMAGE_USAGE_VIDEO_DECODE_DST_BIT_KHR | c.VK_IMAGE_USAGE_SAMPLED_BIT,
            .sharingMode = if (conc) c.VK_SHARING_MODE_CONCURRENT else c.VK_SHARING_MODE_EXCLUSIVE,
            .queueFamilyIndexCount = if (conc) 2 else 0,
            .pQueueFamilyIndices = if (conc) &qfs else null,
            .initialLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
        } else .{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .pNext = &plist,
            .imageType = c.VK_IMAGE_TYPE_2D,
            .format = c.VK_FORMAT_G8_B8R8_2PLANE_420_UNORM,
            .extent = .{ .width = self.coded_w, .height = self.coded_h, .depth = 1 },
            .mipLevels = 1,
            .arrayLayers = self.dpb.max_slots,
            .samples = c.VK_SAMPLE_COUNT_1_BIT,
            .tiling = c.VK_IMAGE_TILING_OPTIMAL,
            .usage = c.VK_IMAGE_USAGE_VIDEO_DECODE_DPB_BIT_KHR,
            .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
            .initialLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
        };
        if (f.createImage.?(d, &dpbi, null, &self.dpb_img) != c.VK_SUCCESS) return error.VkImgFail;
        var mr: c.VkMemoryRequirements = undefined;
        f.getImgMemReq.?(d, self.dpb_img, &mr);
        const dpb_ai: c.VkMemoryAllocateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = mr.size, .memoryTypeIndex = try self.vk.findMemType(mr.memoryTypeBits, c.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT) };
        if (f.allocMem.?(d, &dpb_ai, null, &self.dpb_mem) != c.VK_SUCCESS) return error.VkAllocFail;
        if (f.bindImgMem.?(d, self.dpb_img, self.dpb_mem, 0) != c.VK_SUCCESS) return error.VkBindFail;
        var vid_u: c.VkImageViewUsageCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_USAGE_CREATE_INFO, .usage = c.VK_IMAGE_USAGE_VIDEO_DECODE_DPB_BIT_KHR | c.VK_IMAGE_USAGE_VIDEO_DECODE_DST_BIT_KHR };
        var sampled_u: c.VkImageViewUsageCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_USAGE_CREATE_INFO, .usage = c.VK_IMAGE_USAGE_SAMPLED_BIT };
        for (0..self.dpb.max_slots) |i| {
            const vi: c.VkImageViewCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .pNext = if (self.use_coincide) &vid_u else null, .image = self.dpb_img, .viewType = c.VK_IMAGE_VIEW_TYPE_2D, .format = c.VK_FORMAT_G8_B8R8_2PLANE_420_UNORM, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .baseArrayLayer = @intCast(i), .layerCount = 1 } };
            if (f.createImgView.?(d, &vi, null, &self.dpb_views[i]) != c.VK_SUCCESS) return error.VkViewFail;
            if (self.use_coincide) {
                const yv: c.VkImageViewCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .pNext = &sampled_u, .image = self.dpb_img, .viewType = c.VK_IMAGE_VIEW_TYPE_2D, .format = c.VK_FORMAT_R8_UNORM, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_PLANE_0_BIT, .levelCount = 1, .baseArrayLayer = @intCast(i), .layerCount = 1 } };
                const uv: c.VkImageViewCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .pNext = &sampled_u, .image = self.dpb_img, .viewType = c.VK_IMAGE_VIEW_TYPE_2D, .format = c.VK_FORMAT_R8G8_UNORM, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_PLANE_1_BIT, .levelCount = 1, .baseArrayLayer = @intCast(i), .layerCount = 1 } };
                if (f.createImgView.?(d, &yv, null, &self.dpb_y_views[i]) != c.VK_SUCCESS) return error.VkViewFail;
                if (f.createImgView.?(d, &uv, null, &self.dpb_uv_views[i]) != c.VK_SUCCESS) return error.VkViewFail;
            }
        }
        if (!self.use_coincide) {
            const dsti: c.VkImageCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, .pNext = &plist, .flags = c.VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT | c.VK_IMAGE_CREATE_EXTENDED_USAGE_BIT, .imageType = c.VK_IMAGE_TYPE_2D, .format = c.VK_FORMAT_G8_B8R8_2PLANE_420_UNORM, .extent = .{ .width = self.coded_w, .height = self.coded_h, .depth = 1 }, .mipLevels = 1, .arrayLayers = self.dst_layers, .samples = c.VK_SAMPLE_COUNT_1_BIT, .tiling = c.VK_IMAGE_TILING_OPTIMAL, .usage = c.VK_IMAGE_USAGE_VIDEO_DECODE_DST_BIT_KHR | c.VK_IMAGE_USAGE_SAMPLED_BIT, .sharingMode = if (conc) c.VK_SHARING_MODE_CONCURRENT else c.VK_SHARING_MODE_EXCLUSIVE, .queueFamilyIndexCount = if (conc) 2 else 0, .pQueueFamilyIndices = if (conc) &qfs else null, .initialLayout = c.VK_IMAGE_LAYOUT_UNDEFINED };
            if (f.createImage.?(d, &dsti, null, &self.dst_img) != c.VK_SUCCESS) return error.VkImgFail;
            f.getImgMemReq.?(d, self.dst_img, &mr);
            const dst_ai: c.VkMemoryAllocateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = mr.size, .memoryTypeIndex = try self.vk.findMemType(mr.memoryTypeBits, c.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT) };
            if (f.allocMem.?(d, &dst_ai, null, &self.dst_mem) != c.VK_SUCCESS) return error.VkAllocFail;
            if (f.bindImgMem.?(d, self.dst_img, self.dst_mem, 0) != c.VK_SUCCESS) return error.VkBindFail;
            for (0..self.dst_layers) |i| {
                const vv: c.VkImageViewCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .image = self.dst_img, .viewType = c.VK_IMAGE_VIEW_TYPE_2D, .format = c.VK_FORMAT_G8_B8R8_2PLANE_420_UNORM, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .baseArrayLayer = @intCast(i), .layerCount = 1 } };
                const yv: c.VkImageViewCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .pNext = &sampled_u, .image = self.dst_img, .viewType = c.VK_IMAGE_VIEW_TYPE_2D, .format = c.VK_FORMAT_R8_UNORM, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_PLANE_0_BIT, .levelCount = 1, .baseArrayLayer = @intCast(i), .layerCount = 1 } };
                const uv: c.VkImageViewCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .pNext = &sampled_u, .image = self.dst_img, .viewType = c.VK_IMAGE_VIEW_TYPE_2D, .format = c.VK_FORMAT_R8G8_UNORM, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_PLANE_1_BIT, .levelCount = 1, .baseArrayLayer = @intCast(i), .layerCount = 1 } };
                if (f.createImgView.?(d, &vv, null, &self.dst_vid_views[i]) != c.VK_SUCCESS) return error.VkViewFail;
                if (f.createImgView.?(d, &yv, null, &self.dst_y_views[i]) != c.VK_SUCCESS) return error.VkViewFail;
                if (f.createImgView.?(d, &uv, null, &self.dst_uv_views[i]) != c.VK_SUCCESS) return error.VkViewFail;
            }
        }
        self.pool = try VkExportPool.init(self.vk, self.visible_w, self.visible_h, hints);
        self.has_pool = true;
        try self.ensureBitstreamBuf(512 * 1024);
    }
    fn ensureBitstreamBuf(self: *VkH264Decoder, need: usize) !void {
        const aligned = ((need + self.vk.bs_sz_align - 1) / self.vk.bs_sz_align) * self.vk.bs_sz_align;
        if (self.bs_buf != null and self.bs_cap >= aligned) return;
        const f = &self.vk.fn_;
        const d = self.vk.dev;
        if (self.bs_ptr != null) {
            f.unmapMem.?(d, self.bs_mem);
            self.bs_ptr = null;
        }
        if (self.bs_buf != null) {
            f.destroyBuffer.?(d, self.bs_buf, null);
            self.bs_buf = null;
        }
        if (self.bs_mem != null) {
            f.freeMem.?(d, self.bs_mem, null);
            self.bs_mem = null;
        }
        var h264p: c.VkVideoDecodeH264ProfileInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_DECODE_H264_PROFILE_INFO_KHR, .stdProfileIdc = self.sps.std_sps.profile_idc, .pictureLayout = c.VK_VIDEO_DECODE_H264_PICTURE_LAYOUT_PROGRESSIVE_KHR };
        var prof: c.VkVideoProfileInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_PROFILE_INFO_KHR, .pNext = &h264p, .videoCodecOperation = c.VK_VIDEO_CODEC_OPERATION_DECODE_H264_BIT_KHR, .chromaSubsampling = c.VK_VIDEO_CHROMA_SUBSAMPLING_420_BIT_KHR, .lumaBitDepth = c.VK_VIDEO_COMPONENT_BIT_DEPTH_8_BIT_KHR, .chromaBitDepth = c.VK_VIDEO_COMPONENT_BIT_DEPTH_8_BIT_KHR };
        var plist: c.VkVideoProfileListInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_PROFILE_LIST_INFO_KHR, .profileCount = 1, .pProfiles = &prof };
        const bci: c.VkBufferCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .pNext = &plist, .size = aligned, .usage = c.VK_BUFFER_USAGE_VIDEO_DECODE_SRC_BIT_KHR, .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE };
        if (f.createBuffer.?(d, &bci, null, &self.bs_buf) != c.VK_SUCCESS) return error.VkBufFail;
        var mr: c.VkMemoryRequirements = undefined;
        f.getBufMemReq.?(d, self.bs_buf, &mr);
        const mt = try self.vk.findMemType(mr.memoryTypeBits, c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | c.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
        const mai: c.VkMemoryAllocateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = mr.size, .memoryTypeIndex = mt };
        if (f.allocMem.?(d, &mai, null, &self.bs_mem) != c.VK_SUCCESS) return error.VkAllocFail;
        if (f.bindBufMem.?(d, self.bs_buf, self.bs_mem, 0) != c.VK_SUCCESS) return error.VkBindFail;
        var mapped: ?*anyopaque = null;
        if (f.mapMem.?(d, self.bs_mem, 0, aligned, 0, &mapped) != c.VK_SUCCESS or mapped == null) return error.VkMapFail;
        self.bs_ptr = @ptrCast(mapped.?);
        self.bs_cap = aligned;
    }
    pub fn exportInfo(self: *const VkH264Decoder, slot: u8) ExportSlotInfo {
        return self.pool.exportInfo(slot);
    }
    fn allocCoincideSlot(self: *VkH264Decoder, sh: *const h264.SliceHdr) u8 {
        if (sh.clear_dpb) self.dpb.slots = @splat(.{});
        var pinned_mask: u32 = 0;
        for (self.reorder[0..self.dst_layers]) |r| {
            if (r.valid and r.dst_layer < 17) pinned_mask |= @as(u32, 1) << @intCast(r.dst_layer);
        }
        var free_unpinned: ?u8 = null;
        var oldest_unpinned: ?u8 = null;
        var oldest_unpinned_ord: u64 = std.math.maxInt(u64);
        var oldest_any: u8 = 0;
        var oldest_any_ord: u64 = std.math.maxInt(u64);
        for (0..self.dpb.max_slots) |i| {
            const pinned = (pinned_mask & (@as(u32, 1) << @intCast(i))) != 0;
            if (!self.dpb.slots[i].active) {
                if (!pinned and free_unpinned == null) free_unpinned = @intCast(i);
            } else {
                const ord = self.dpb.slots[i].order;
                if (!pinned and ord < oldest_unpinned_ord) {
                    oldest_unpinned_ord = ord;
                    oldest_unpinned = @intCast(i);
                }
                if (ord < oldest_any_ord) {
                    oldest_any_ord = ord;
                    oldest_any = @intCast(i);
                }
            }
        }
        if (free_unpinned) |fi| return fi;
        if (oldest_unpinned) |oi| {
            self.dpb.slots[oi].active = false;
            return oi;
        }
        self.dpb.slots[oldest_any].active = false;
        return oldest_any;
    }
    fn allocDstLayer(self: *const VkH264Decoder) ?u8 {
        for (0..self.dst_layers) |l| {
            var used = false;
            for (self.reorder[0..self.dst_layers]) |r| if (r.valid and r.dst_layer == l) {
                used = true;
                break;
            };
            if (!used) return @intCast(l);
        }
        return null;
    }
    fn reorderCount(self: *const VkH264Decoder) u8 {
        var cnt: u8 = 0;
        for (self.reorder[0..self.dst_layers]) |r| if (r.valid) {
            cnt += 1;
        };
        return cnt;
    }
    fn popMinReorder(self: *VkH264Decoder) ?ReorderItem {
        var best: ?usize = null;
        for (self.reorder[0..self.dst_layers], 0..) |r, i| {
            if (!r.valid) continue;
            if (best == null) best = i else {
                const b = self.reorder[best.?];
                if (r.gop < b.gop or (r.gop == b.gop and r.poc < b.poc)) best = i;
            }
        }
        if (best) |bi| {
            const item = self.reorder[bi];
            self.reorder[bi].valid = false;
            return item;
        }
        return null;
    }
    fn decodeNextPacket(self: *VkH264Decoder) !bool {
        while (self.sample_idx < self.trk.samples.items.len) {
            const idx = self.sample_idx;
            self.sample_idx += 1;
            const s = self.trk.samples.items[idx];
            const sample_end = s.offset + s.size;
            const nls = self.trk.nal_len_size;
            var slice_offs: [32]u32 = undefined;
            var slice_cnt: u32 = 0;
            var first_sh: ?h264.SliceHdr = null;
            var need: usize = 0;
            var fpos: u64 = s.offset;
            var hdr: [5]u8 = undefined;
            while (fpos + nls < sample_end) {
                if (!self.trk.preadSlice(hdr[0 .. nls + 1], fpos)) break;
                var nl: usize = 0;
                for (0..nls) |k| nl = (nl << 8) | hdr[k];
                fpos += nls;
                if (nl == 0 or fpos + nl > sample_end) break;
                const nt = hdr[nls] & 0x1f;
                if (nt == 1 or nt == 5) need += 3 + nl;
                fpos += nl;
            }
            if (need == 0) continue;
            try self.ensureBitstreamBuf(need + self.vk.bs_sz_align);
            const dst = self.bs_ptr.?;
            var woff: usize = 0;
            fpos = s.offset;
            while (fpos + nls < sample_end) {
                if (!self.trk.preadSlice(hdr[0 .. nls + 1], fpos)) break;
                var nl: usize = 0;
                for (0..nls) |k| nl = (nl << 8) | hdr[k];
                fpos += nls;
                if (nl == 0 or fpos + nl > sample_end) break;
                const nt = hdr[nls] & 0x1f;
                if (nt == 1 or nt == 5) {
                    if (slice_cnt < slice_offs.len) {
                        slice_offs[slice_cnt] = @intCast(woff);
                        slice_cnt += 1;
                    }
                    dst[woff] = 0;
                    dst[woff + 1] = 0;
                    dst[woff + 2] = 1;
                    if (!self.trk.preadSlice(dst[woff + 3 .. woff + 3 + nl], fpos)) return error.ShortRead;
                    if (first_sh == null) first_sh = try h264.parseSliceHeader(dst[woff + 3 .. woff + 3 + nl], &self.sps, &self.pps);
                    woff += 3 + nl;
                }
                fpos += nl;
            }
            const sh = first_sh orelse continue;
            const aligned_sz = ((woff + self.vk.bs_sz_align - 1) / self.vk.bs_sz_align) * self.vk.bs_sz_align;
            if (aligned_sz > woff) @memset(dst[woff..aligned_sz], 0);
            if (sh.is_idr) self.gop_id += 1;
            const poc = self.dpb.computePoc(&self.sps, &sh);
            const setup_slot: u8 = if (self.use_coincide) self.allocCoincideSlot(&sh) else self.dpb.allocRefSlot(&sh);
            const dst_layer: u8 = if (self.use_coincide) setup_slot else (self.allocDstLayer() orelse return error.ReorderFull);
            try self.submitDecode(&sh, poc, dst_layer, setup_slot, aligned_sz, slice_offs[0..slice_cnt]);
            const pts_ns: u64 = if (s.pts > 0 and self.trk.timescale > 0) @intCast(@divTrunc(@as(i128, s.pts) * std.time.ns_per_s, self.trk.timescale)) else 0;
            for (self.reorder[0..self.dst_layers]) |*r| if (!r.valid) {
                r.* = .{ .valid = true, .dst_layer = dst_layer, .gop = self.gop_id, .poc = poc, .pts_ns = pts_ns };
                break;
            };
            return true;
        }
        return false;
    }
    fn submitDecode(self: *VkH264Decoder, sh: *const h264.SliceHdr, poc: i32, dst_layer: u8, setup_slot: u8, bs_len: usize, slice_offs: []const u32) !void {
        const f = &self.vk.fn_;
        const d = self.vk.dev;
        const cmd = self.vk.dec_cmd;
        _ = f.resetCmdBuf.?(cmd, 0);
        const bi: c.VkCommandBufferBeginInfo = .{ .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, .flags = c.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT };
        if (f.beginCmdBuf.?(cmd, &bi) != c.VK_SUCCESS) return error.VkCmdFail;
        if (self.need_reset) {
            self.slot_init = @splat(false);
        }
        const is_ref = sh.nal_ref_idc != 0;
        var bars: [19]c.VkImageMemoryBarrier = undefined;
        var bar_cnt: u32 = 0;
        if (self.use_coincide) {
            for (0..self.dpb.max_slots) |i| {
                const want = i == setup_slot or self.dpb.slots[i].active;
                if (want and self.slot_layout[i] != c.VK_IMAGE_LAYOUT_VIDEO_DECODE_DPB_KHR) {
                    bars[bar_cnt] = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .oldLayout = self.slot_layout[i], .newLayout = c.VK_IMAGE_LAYOUT_VIDEO_DECODE_DPB_KHR, .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .image = self.dpb_img, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .baseArrayLayer = @intCast(i), .layerCount = 1 } };
                    self.slot_layout[i] = c.VK_IMAGE_LAYOUT_VIDEO_DECODE_DPB_KHR;
                    bar_cnt += 1;
                }
            }
        } else {
            for (0..self.dpb.max_slots) |i| {
                if (i == setup_slot or self.dpb.slots[i].active) {
                    if (self.slot_layout[i] != c.VK_IMAGE_LAYOUT_VIDEO_DECODE_DPB_KHR) {
                        bars[bar_cnt] = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .oldLayout = self.slot_layout[i], .newLayout = c.VK_IMAGE_LAYOUT_VIDEO_DECODE_DPB_KHR, .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .image = self.dpb_img, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .baseArrayLayer = @intCast(i), .layerCount = 1 } };
                        self.slot_layout[i] = c.VK_IMAGE_LAYOUT_VIDEO_DECODE_DPB_KHR;
                        bar_cnt += 1;
                    }
                }
            }
            if (self.dst_layout[dst_layer] != c.VK_IMAGE_LAYOUT_VIDEO_DECODE_DST_KHR) {
                bars[bar_cnt] = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .oldLayout = self.dst_layout[dst_layer], .newLayout = c.VK_IMAGE_LAYOUT_VIDEO_DECODE_DST_KHR, .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .image = self.dst_img, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .baseArrayLayer = dst_layer, .layerCount = 1 } };
                self.dst_layout[dst_layer] = c.VK_IMAGE_LAYOUT_VIDEO_DECODE_DST_KHR;
                bar_cnt += 1;
            }
        }
        if (bar_cnt > 0) {
            f.cmdPipelineBarrier.?(cmd, c.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, c.VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 0, null, 0, null, bar_cnt, &bars);
        }
        var dpb_res: [17]c.VkVideoPictureResourceInfoKHR = undefined;
        for (0..self.dpb.max_slots) |i| dpb_res[i] = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_PICTURE_RESOURCE_INFO_KHR, .codedOffset = .{ .x = 0, .y = 0 }, .codedExtent = .{ .width = self.coded_w, .height = self.coded_h }, .baseArrayLayer = 0, .imageViewBinding = self.dpb_views[i] };
        var ref_infos: [17]h264.StdDecRefInfo = undefined;
        var dpb_infos: [17]c.VkVideoDecodeH264DpbSlotInfoKHR = undefined;
        var dec_refs: [17]c.VkVideoReferenceSlotInfoKHR = undefined;
        var beg_refs: [18]c.VkVideoReferenceSlotInfoKHR = undefined;
        var ref_cnt: u32 = 0;
        var beg_cnt: u32 = 0;
        var setup_in_beg = false;
        for (0..self.dpb.max_slots) |i| {
            if (!self.dpb.slots[i].active) continue;
            const sl = self.dpb.slots[i];
            ref_infos[ref_cnt] = .{ .flags = .{ .used_for_long_term_reference = if (sl.long_term) 1 else 0 }, .FrameNum = sl.frame_num, .PicOrderCnt = .{ sl.poc, sl.poc } };
            dpb_infos[ref_cnt] = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_DECODE_H264_DPB_SLOT_INFO_KHR, .pStdReferenceInfo = @ptrCast(&ref_infos[ref_cnt]) };
            dec_refs[ref_cnt] = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_REFERENCE_SLOT_INFO_KHR, .pNext = &dpb_infos[ref_cnt], .slotIndex = @intCast(i), .pPictureResource = &dpb_res[i] };
            beg_refs[beg_cnt] = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_REFERENCE_SLOT_INFO_KHR, .slotIndex = @intCast(i), .pPictureResource = &dpb_res[i] };
            if (i == setup_slot) setup_in_beg = true;
            ref_cnt += 1;
            beg_cnt += 1;
        }
        var setup_std: h264.StdDecRefInfo = .{ .flags = .{ .used_for_long_term_reference = if (sh.long_term_ref) 1 else 0 }, .FrameNum = sh.frame_num, .PicOrderCnt = .{ poc, poc } };
        var setup_dpb_info: c.VkVideoDecodeH264DpbSlotInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_DECODE_H264_DPB_SLOT_INFO_KHR, .pStdReferenceInfo = @ptrCast(&setup_std) };
        var setup_ref: c.VkVideoReferenceSlotInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_REFERENCE_SLOT_INFO_KHR, .pNext = &setup_dpb_info, .slotIndex = @intCast(setup_slot), .pPictureResource = &dpb_res[setup_slot] };
        if (!setup_in_beg) {
            beg_refs[beg_cnt] = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_REFERENCE_SLOT_INFO_KHR, .slotIndex = if (self.slot_init[setup_slot]) @as(i32, setup_slot) else -1, .pPictureResource = &dpb_res[setup_slot] };
            beg_cnt += 1;
        }
        const beg_info: c.VkVideoBeginCodingInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_BEGIN_CODING_INFO_KHR, .videoSession = self.sess, .videoSessionParameters = self.params, .referenceSlotCount = beg_cnt, .pReferenceSlots = if (beg_cnt > 0) &beg_refs else null };
        f.cmdBeginVid.?(cmd, &beg_info);
        if (self.need_reset) {
            const ctrl: c.VkVideoCodingControlInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_CODING_CONTROL_INFO_KHR, .flags = c.VK_VIDEO_CODING_CONTROL_RESET_BIT_KHR };
            f.cmdCtrlVid.?(cmd, &ctrl);
            self.need_reset = false;
        }
        var pic_std: h264.StdDecPicInfo = .{ .flags = .{ .is_intra = if (sh.slice_type == 2) 1 else 0, .IdrPicFlag = if (sh.is_idr) 1 else 0, .is_reference = if (is_ref) 1 else 0 }, .seq_parameter_set_id = self.sps.std_sps.seq_parameter_set_id, .pic_parameter_set_id = sh.pps_id, .frame_num = sh.frame_num, .idr_pic_id = sh.idr_pic_id, .PicOrderCnt = .{ poc, poc } };
        var h264_pic: c.VkVideoDecodeH264PictureInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_DECODE_H264_PICTURE_INFO_KHR, .pStdPictureInfo = @ptrCast(&pic_std), .sliceCount = @intCast(slice_offs.len), .pSliceOffsets = slice_offs.ptr };
        const dst_res: c.VkVideoPictureResourceInfoKHR = if (self.use_coincide) dpb_res[setup_slot] else .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_PICTURE_RESOURCE_INFO_KHR, .codedOffset = .{ .x = 0, .y = 0 }, .codedExtent = .{ .width = self.coded_w, .height = self.coded_h }, .baseArrayLayer = 0, .imageViewBinding = self.dst_vid_views[dst_layer] };
        const dec_info: c.VkVideoDecodeInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_DECODE_INFO_KHR, .pNext = &h264_pic, .srcBuffer = self.bs_buf, .srcBufferOffset = 0, .srcBufferRange = bs_len, .dstPictureResource = dst_res, .pSetupReferenceSlot = &setup_ref, .referenceSlotCount = ref_cnt, .pReferenceSlots = if (ref_cnt > 0) &dec_refs else null };
        f.cmdDecVid.?(cmd, &dec_info);
        const end_info: c.VkVideoEndCodingInfoKHR = .{ .sType = c.VK_STRUCTURE_TYPE_VIDEO_END_CODING_INFO_KHR };
        f.cmdEndVid.?(cmd, &end_info);
        if (!self.use_coincide) {
            const post_dst: c.VkImageMemoryBarrier = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .oldLayout = c.VK_IMAGE_LAYOUT_VIDEO_DECODE_DST_KHR, .newLayout = c.VK_IMAGE_LAYOUT_GENERAL, .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .image = self.dst_img, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .baseArrayLayer = dst_layer, .layerCount = 1 } };
            f.cmdPipelineBarrier.?(cmd, c.VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, c.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, 0, 0, null, 0, null, 1, &post_dst);
            self.dst_layout[dst_layer] = c.VK_IMAGE_LAYOUT_GENERAL;
        }
        if (f.endCmdBuf.?(cmd) != c.VK_SUCCESS) return error.VkCmdFail;
        self.vk.lockQueue();
        defer self.vk.unlockQueue();
        _ = f.resetFences.?(d, 1, &self.vk.dec_fence);
        const si: c.VkSubmitInfo = .{ .sType = c.VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &cmd };
        if (f.queueSubmit.?(self.vk.dec_q, 1, &si, self.vk.dec_fence) != c.VK_SUCCESS) return error.VkSubmitFail;
        if (f.waitFences.?(d, 1, &self.vk.dec_fence, c.VK_TRUE, 2_000_000_000) != c.VK_SUCCESS) return error.VkTimeout;
        self.slot_init[setup_slot] = true;
        if (is_ref) self.dpb.commitRefSlot(setup_slot, sh, poc);
    }
    fn transitionDecSlotToGeneral(self: *VkH264Decoder, slot: u8) !void {
        if (self.slot_layout[slot] == c.VK_IMAGE_LAYOUT_GENERAL) return;
        const f = &self.vk.fn_;
        const d = self.vk.dev;
        const cmd = self.vk.dec_cmd;
        _ = f.resetCmdBuf.?(cmd, 0);
        const bi: c.VkCommandBufferBeginInfo = .{ .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, .flags = c.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT };
        if (f.beginCmdBuf.?(cmd, &bi) != c.VK_SUCCESS) return error.VkCmdFail;
        const b: c.VkImageMemoryBarrier = .{ .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .oldLayout = self.slot_layout[slot], .newLayout = c.VK_IMAGE_LAYOUT_GENERAL, .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED, .image = self.dpb_img, .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .baseArrayLayer = slot, .layerCount = 1 } };
        f.cmdPipelineBarrier.?(cmd, c.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, c.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, 0, 0, null, 0, null, 1, &b);
        if (f.endCmdBuf.?(cmd) != c.VK_SUCCESS) return error.VkCmdFail;
        self.vk.lockQueue();
        defer self.vk.unlockQueue();
        _ = f.resetFences.?(d, 1, &self.vk.dec_fence);
        const si: c.VkSubmitInfo = .{ .sType = c.VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &cmd };
        if (f.queueSubmit.?(self.vk.dec_q, 1, &si, self.vk.dec_fence) != c.VK_SUCCESS) return error.VkSubmitFail;
        if (f.waitFences.?(d, 1, &self.vk.dec_fence, c.VK_TRUE, 2_000_000_000) != c.VK_SUCCESS) return error.VkTimeout;
        self.slot_layout[slot] = c.VK_IMAGE_LAYOUT_GENERAL;
    }
    pub const FrameOut = struct { slot: u8, pts_ns: u64 };
    pub fn nextFrame(self: *VkH264Decoder) !FrameOut {
        return self.nextFrameBusy(0);
    }
    pub fn nextFrameBusy(self: *VkH264Decoder, busy_mask: u8) !FrameOut {
        var guard: u32 = 0;
        while (guard < 8) : (guard += 1) {
            while (self.reorderCount() < self.dst_layers) if (!try self.decodeNextPacket()) break;
            if (self.popMinReorder()) |item| {
                applyPaperFilter(&self.push, self.fp, self.fp_seed);
                self.push.brightness = std.math.clamp(self.brightness, @as(f32, @floatCast(cfg.MIN_BRIGHTNESS)), @as(f32, @floatCast(cfg.MAX_BRIGHTNESS)));
                self.fp_seed += 1;
                const info = if (self.use_coincide) blk: {
                    try self.transitionDecSlotToGeneral(item.dst_layer);
                    break :blk try self.pool.convertNv12Views(
                        self.dpb_y_views[item.dst_layer],
                        self.dpb_uv_views[item.dst_layer],
                        self.dpb_img,
                        null,
                        item.dst_layer,
                        c.VK_IMAGE_LAYOUT_GENERAL,
                        c.VK_IMAGE_LAYOUT_UNDEFINED,
                        c.VK_IMAGE_LAYOUT_GENERAL,
                        &self.push,
                        busy_mask,
                        null,
                        0,
                    );
                } else try self.pool.convertNv12Views(
                    self.dst_y_views[item.dst_layer],
                    self.dst_uv_views[item.dst_layer],
                    self.dst_img,
                    null,
                    item.dst_layer,
                    c.VK_IMAGE_LAYOUT_GENERAL,
                    c.VK_IMAGE_LAYOUT_UNDEFINED,
                    c.VK_IMAGE_LAYOUT_GENERAL,
                    &self.push,
                    busy_mask,
                    null,
                    0,
                );
                return .{ .slot = info.slot, .pts_ns = item.pts_ns };
            }
            if (!self.loop_on_eof) return error.EndOfStream;
            self.sample_idx = 0;
            self.dpb.reset();
            self.need_reset = true;
        }
        return error.EndOfStream;
    }
    pub fn readbackLastFrame(self: *VkH264Decoder) ?[]const u8 {
        return self.pool.readbackLastFrame();
    }
    fn destroyResources(self: *VkH264Decoder) void {
        const f = &self.vk.fn_;
        const d = self.vk.dev;
        if (self.has_pool) {
            self.pool.deinit();
            self.has_pool = false;
        }
        if (d != null) {
            if (f.devWaitIdle) |wi| _ = wi(d);
            if (self.bs_ptr != null) {
                f.unmapMem.?(d, self.bs_mem);
                self.bs_ptr = null;
            }
            if (self.bs_buf != null) f.destroyBuffer.?(d, self.bs_buf, null);
            if (self.bs_mem != null) f.freeMem.?(d, self.bs_mem, null);
            for (0..self.dst_layers) |i| {
                if (self.dst_vid_views[i] != null) f.destroyImgView.?(d, self.dst_vid_views[i], null);
                if (self.dst_y_views[i] != null) f.destroyImgView.?(d, self.dst_y_views[i], null);
                if (self.dst_uv_views[i] != null) f.destroyImgView.?(d, self.dst_uv_views[i], null);
            }
            if (self.dst_img != null) f.destroyImage.?(d, self.dst_img, null);
            if (self.dst_mem != null) f.freeMem.?(d, self.dst_mem, null);
            for (0..self.dpb.max_slots) |i| {
                if (self.dpb_views[i] != null) f.destroyImgView.?(d, self.dpb_views[i], null);
                if (self.dpb_y_views[i] != null) f.destroyImgView.?(d, self.dpb_y_views[i], null);
                if (self.dpb_uv_views[i] != null) f.destroyImgView.?(d, self.dpb_uv_views[i], null);
            }
            if (self.dpb_img != null) f.destroyImage.?(d, self.dpb_img, null);
            if (self.dpb_mem != null) f.freeMem.?(d, self.dpb_mem, null);
            if (self.params != null) f.destroyVidParams.?(d, self.params, null);
            if (self.sess != null) f.destroyVidSess.?(d, self.sess, null);
            for (0..self.sess_mem_cnt) |i| if (self.sess_mems[i] != null) f.freeMem.?(d, self.sess_mems[i], null);
        }
        self.trk.deinit(self.gpa);
    }
    pub fn deinit(self: *VkH264Decoder) void {
        const gpa = self.gpa;
        self.destroyResources();
        gpa.destroy(self);
    }
};
test "vk_video decodes real wallpapers cleanly including staging-copy & lazy 3-slot growth" {
    const env_helper = struct {
        extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
    };
    const raw_path = env_helper.getenv("LIUGUANG_TEST_H264_MP4") orelse return;
    const test_path = std.mem.span(raw_path);
    if (test_path.len == 0) return;
    var vk = VkVideoContext.init("auto");
    defer vk.deinit();
    if (!vk.ensureReady() or !vk.h264_ok) return;
    const files = [_][]const u8{test_path};
    for (files) |path| {
        const dec = VkH264Decoder.open(std.testing.allocator, path, &vk, 60) catch continue;
        defer dec.deinit();
        const need: usize = @as(usize, dec.visible_w) * dec.visible_h * 4;
        const prev_px = try std.testing.allocator.alloc(u8, need);
        defer std.testing.allocator.free(prev_px);
        var prev_pts: u64 = 0;
        for (0..8) |fi| {
            // On frame 2 simulate slots 0 & 1 busy to exercise lazy 3rd slot allocation!
            const f = try dec.nextFrameBusy(if (fi == 2) 0b011 else 0);
            if (fi == 2) try std.testing.expectEqual(@as(u8, 2), f.slot);
            if (fi > 0) try std.testing.expect(f.pts_ns >= prev_pts);
            prev_pts = f.pts_ns;
            const px = dec.readbackLastFrame() orelse return error.ReadbackFailed;
            var min_ch: [3]u8 = .{ 255, 255, 255 };
            var max_ch: [3]u8 = .{ 0, 0, 0 };
            {
                var sy: usize = 0;
                while (sy < dec.visible_h) : (sy += 16) {
                    var sx: usize = 0;
                    while (sx < dec.visible_w) : (sx += 16) {
                        const o = (sy * dec.visible_w + sx) * 4;
                        inline for (0..3) |ch| {
                            min_ch[ch] = @min(min_ch[ch], px[o + ch]);
                            max_ch[ch] = @max(max_ch[ch], px[o + ch]);
                        }
                    }
                }
            }
            const spread = @max(@as(u16, max_ch[0]) - min_ch[0], @max(@as(u16, max_ch[1]) - min_ch[1], @as(u16, max_ch[2]) - min_ch[2]));
            try std.testing.expect(spread > 20);
            try std.testing.expect(@max(max_ch[0], max_ch[2]) > 30);
            if (fi > 0) {
                var diff: u64 = 0;
                var cnt: u64 = 0;
                var y: usize = 0;
                while (y < dec.visible_h) : (y += 16) {
                    var x: usize = 0;
                    while (x < dec.visible_w) : (x += 16) {
                        const o = (y * dec.visible_w + x) * 4;
                        inline for (0..3) |ch| diff += @abs(@as(i32, px[o + ch]) - @as(i32, prev_px[o + ch]));
                        cnt += 3;
                    }
                }
                try std.testing.expect(diff / cnt < 20);
            }
            @memcpy(prev_px, px);
        }
    }
}

test "PushParams carries brightness at 104-byte push-constant layout" {
    try std.testing.expectEqual(@as(usize, 104), @sizeOf(PushParams));
    const p = makePushParams(1920, 1080, 1920, 1088, false, 1, .{}, 7, 1.35);
    try std.testing.expectApproxEqAbs(@as(f32, 1.35), p.brightness, 1e-5);
    const p_clamped = makePushParams(1920, 1080, 1920, 1088, false, 1, .{}, 0, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, @floatCast(cfg.MIN_BRIGHTNESS)), p_clamped.brightness, 1e-5);
}
