// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
//! Lazy VA-API fallback runtime (only loaded when Vulkan Video is unavailable/unsupported).
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const media = @import("media.zig");
const vk_video = @import("vk_video.zig");
extern "c" fn malloc_trim(pad: usize) c_int;
extern "c" fn mallopt(param: c_int, value: c_int) c_int;
pub fn tuneAllocator() void {
    _ = mallopt(-3, 65536);
    _ = mallopt(-1, 32768);
    _ = mallopt(-8, 2);
}
pub fn trimMemory() void {
    _ = malloc_trim(0);
}
pub const VA_STATUS_SUCCESS: c_int = 0;
pub const VA_SURFACE_ATTRIB_MEM_TYPE_DRM_PRIME_2: c_uint = 0x4000_0000;
pub const VA_EXPORT_SURFACE_READ_ONLY: c_uint = 1;
pub const VA_EXPORT_SURFACE_SEPARATE_LAYERS: c_uint = 4;
pub const VA_EXPORT_SURFACE_COMPOSED_LAYERS: c_uint = 8;
const VA_RT_FORMAT_RGB32: c_uint = 0x0002_0000;
const VA_FOURCC_BGRX: c_long = 0x5852_4742;
const VPP_SLOTS: usize = 2;
const VaRect = extern struct { x: i16 = 0, y: i16 = 0, width: u16 = 0, height: u16 = 0 };
const VaSurfaceAttrib = extern struct { type: c_int = 1, flags: u32 = 2, value_type: c_int = 1, _pad: u32 = 0, value_i: c_long = VA_FOURCC_BGRX };
const VaColorProperties = extern struct {
    chroma_sample_location: u8 = 0,
    color_range: u8 = 0,
    colour_primaries: u8 = 0,
    transfer_characteristics: u8 = 0,
    matrix_coefficients: u8 = 0,
    reserved: [3]u8 = @splat(0),
};
const VaProcPipelineParam = extern struct {
    surface: c_uint = 0,
    _pad0: u32 = 0,
    surface_region: ?*const VaRect = null,
    surface_color_standard: c_int = 2,
    _pad1: u32 = 0,
    output_region: ?*const VaRect = null,
    output_background_color: u32 = 0xff00_0000,
    output_color_standard: c_int = 8,
    pipeline_flags: u32 = 0,
    filter_flags: u32 = 0,
    filters: ?[*]c_uint = null,
    num_filters: u32 = 0,
    _pad2: u32 = 0,
    forward_references: ?[*]c_uint = null,
    num_forward_references: u32 = 0,
    _pad3: u32 = 0,
    backward_references: ?[*]c_uint = null,
    num_backward_references: u32 = 0,
    rotation_state: u32 = 0,
    blend_state: ?*const anyopaque = null,
    mirror_state: u32 = 0,
    _pad4: u32 = 0,
    additional_outputs: ?[*]c_uint = null,
    num_additional_outputs: u32 = 0,
    input_surface_flag: u32 = 0,
    output_surface_flag: u32 = 0,
    input_color_properties: VaColorProperties = .{},
    output_color_properties: VaColorProperties = .{},
    processing_mode: c_int = 0,
    output_hdr_metadata: ?*const anyopaque = null,
    va_reserved: [16]u32 = @splat(0),
};
comptime {
    if (@sizeOf(*anyopaque) == 8) {
        if (@sizeOf(VaSurfaceAttrib) != 24 or
            @sizeOf(VaProcPipelineParam) != 224 or
            @offsetOf(VaProcPipelineParam, "input_color_properties") != 132 or
            @offsetOf(VaProcPipelineParam, "output_color_properties") != 140)
        {
            @compileError("libva LP64 ABI mismatch");
        }
    }
}
pub const VaProfile = enum(c_int) { h264_main = 6, h264_high = 7, h264_constrained_baseline = 13, vp9_0 = 19, vp9_2 = 21, hevc_main = 17, hevc_main10 = 18, av1_0 = 32 };
pub const RgbPolicy = enum {
    auto,
    always,
    never,
    pub fn parse(raw: []const u8) RgbPolicy {
        if (std.ascii.eqlIgnoreCase(raw, "always")) return .always;
        if (std.ascii.eqlIgnoreCase(raw, "never")) return .never;
        return .auto;
    }
};
pub const VaExportResult = struct {
    desc: VaDrmPrimeDescriptor,
    is_rgb: bool,
    promoted_fallback: bool,
};
pub fn shouldPromoteNv12ToRgb(policy: RgbPolicy, nv12_mod: u64, nv12_supported: bool) bool {
    if (!nv12_supported) return true;
    return switch (policy) {
        .always => true,
        .never => false,
        .auto => nv12_mod != 0,
    };
}
pub const VaDrmObject = extern struct { fd: c_int = -1, size: u32 = 0, drm_format_modifier: u64 = 0 };
pub const VaDrmLayer = extern struct { drm_format: u32 = 0, num_planes: u32 = 0, object_index: [4]u32 = @splat(0), offset: [4]u32 = @splat(0), pitch: [4]u32 = @splat(0) };
pub const VaDrmPrimeDescriptor = extern struct {
    fourcc: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    num_objects: u32 = 0,
    objects: [4]VaDrmObject = @splat(.{}),
    num_layers: u32 = 0,
    layers: [4]VaDrmLayer = @splat(.{}),
    pub fn closeFds(self: *VaDrmPrimeDescriptor) void {
        for (0..@min(self.num_objects, 4)) |i| if (self.objects[i].fd >= 0) {
            _ = linux.close(self.objects[i].fd);
            self.objects[i].fd = -1;
        };
    }
};
pub const VaCaps = struct { available: bool = false, h264: bool = false, hevc: bool = false, hevc10: bool = false, vp9: bool = false, vp9_10: bool = false, av1: bool = false };
const FnMaxProfiles = *const fn (?*anyopaque) callconv(.c) c_int;
const FnQueryProfiles = *const fn (?*anyopaque, [*]c_int, *c_int) callconv(.c) c_int;
const FnSyncSurface = *const fn (?*anyopaque, c_uint) callconv(.c) c_int;
const FnExportHandle = *const fn (?*anyopaque, c_uint, c_uint, c_uint, *anyopaque) callconv(.c) c_int;
const FnCreateConfig = *const fn (?*anyopaque, c_int, c_int, ?*anyopaque, c_int, *c_uint) callconv(.c) c_int;
const FnDestroyId = *const fn (?*anyopaque, c_uint) callconv(.c) c_int;
const FnCreateContext = *const fn (?*anyopaque, c_uint, c_int, c_int, c_int, ?[*]c_uint, c_int, *c_uint) callconv(.c) c_int;
const FnCreateSurfaces = *const fn (?*anyopaque, c_uint, c_uint, c_uint, [*]c_uint, c_uint, ?[*]VaSurfaceAttrib, c_uint) callconv(.c) c_int;
const FnDestroySurfaces = *const fn (?*anyopaque, [*]c_uint, c_int) callconv(.c) c_int;
const FnCreateBuffer = *const fn (?*anyopaque, c_uint, c_int, c_uint, c_uint, ?*anyopaque, *c_uint) callconv(.c) c_int;
const FnBeginPicture = *const fn (?*anyopaque, c_uint, c_uint) callconv(.c) c_int;
const FnRenderPicture = *const fn (?*anyopaque, c_uint, [*]c_uint, c_int) callconv(.c) c_int;
const FnEndPicture = *const fn (?*anyopaque, c_uint) callconv(.c) c_int;
pub const VaRuntime = struct {
    lib_va: ?std.DynLib = null,
    fn_max_profiles: ?FnMaxProfiles = null,
    fn_query_profiles: ?FnQueryProfiles = null,
    fn_sync: ?FnSyncSurface = null,
    fn_export: ?FnExportHandle = null,
    fn_create_cfg: ?FnCreateConfig = null,
    fn_destroy_cfg: ?FnDestroyId = null,
    fn_create_ctx: ?FnCreateContext = null,
    fn_destroy_ctx: ?FnDestroyId = null,
    fn_create_surfs: ?FnCreateSurfaces = null,
    fn_destroy_surfs: ?FnDestroySurfaces = null,
    fn_create_buf: ?FnCreateBuffer = null,
    fn_destroy_buf: ?FnDestroyId = null,
    fn_begin_pic: ?FnBeginPicture = null,
    fn_render_pic: ?FnRenderPicture = null,
    fn_end_pic: ?FnEndPicture = null,
    hw_dev_ctx: ?*c.AVBufferRef = null,
    caps: VaCaps = .{},
    render_node: [64]u8 = @splat(0),
    render_node_len: usize = 0,
    disabled: bool = false,
    explicit_node: bool = false,
    vendor_id: u32 = 0,
    probed_main_dev: u64 = 0,
    warned_nv12_mod: bool = false,
    initialized: bool = false,
    vpp_dpy: ?*anyopaque = null,
    vpp_cfg: c_uint = 0,
    vpp_ctx: c_uint = 0,
    vpp_surfs: [VPP_SLOTS]c_uint = @splat(0),
    vpp_w: u32 = 0,
    vpp_h: u32 = 0,
    vpp_idx: u8 = 0,
    vpp_ready: bool = false,
    vpp_failed: bool = false,
    pub fn init(device_hint: []const u8) VaRuntime {
        var self: VaRuntime = .{};
        if (std.ascii.eqlIgnoreCase(device_hint, "off") or std.ascii.eqlIgnoreCase(device_hint, "disabled")) {
            self.disabled = true;
            return self;
        }
        const is_explicit = device_hint.len > 0 and !std.ascii.eqlIgnoreCase(device_hint, "auto") and !std.ascii.eqlIgnoreCase(device_hint, "on") and !std.ascii.eqlIgnoreCase(device_hint, "force");
        if (selectRenderNode(&self.render_node, device_hint)) |node| {
            self.render_node_len = node.len;
            self.explicit_node = is_explicit;
            self.vendor_id = vk_video.readDrmVendorId(node);
        } else if (is_explicit) {
            self.explicit_node = true;
        }
        return self;
    }
    fn tryOpenNode(self: *VaRuntime, ff: *media.FfmpegDyn, node_z: [:0]const u8) bool {
        var dev_ctx: ?*c.AVBufferRef = null;
        if (ff.hwdevice_ctx_create(&dev_ctx, c.AV_HWDEVICE_TYPE_VAAPI, node_z.ptr, null, 0) < 0 or dev_ctx == null) return false;
        self.caps = .{};
        const hw_dev: *c.AVHWDeviceContext = @ptrCast(@alignCast(dev_ctx.?.*.data));
        const va_dpy_ptr: *?*anyopaque = @ptrCast(@alignCast(hw_dev.hwctx));
        if (va_dpy_ptr.*) |dpy| self.probeProfiles(dpy);
        if (!self.caps.available) {
            ff.buffer_unref(&dev_ctx);
            return false;
        }
        self.hw_dev_ctx = dev_ctx;
        if (!std.mem.eql(u8, self.nodeSlice(), node_z)) {
            if (std.fmt.bufPrintSentinel(&self.render_node, "{s}", .{node_z}, 0)) |p| {
                self.render_node_len = p.len;
            } else |_| {}
        }
        self.vendor_id = vk_video.readDrmVendorId(node_z);
        return true;
    }
    pub fn ensureReady(self: *VaRuntime) bool {
        return self.ensureReadyForDevice(0);
    }
    pub fn ensureReadyForDevice(self: *VaRuntime, main_dev: u64) bool {
        if (self.disabled) return false;
        if (self.initialized) {
            if (self.caps.available) return true;
            if (main_dev == 0 or main_dev == self.probed_main_dev) return false;
        }
        self.initialized = true;
        self.probed_main_dev = main_dev;
        const ff = media.ensureFfmpeg() orelse return false;
        if (self.lib_va == null) {
            self.lib_va = std.DynLib.open("libva.so.2") catch return false;
            self.fn_max_profiles = self.lib_va.?.lookup(FnMaxProfiles, "vaMaxNumProfiles") orelse return false;
            self.fn_query_profiles = self.lib_va.?.lookup(FnQueryProfiles, "vaQueryConfigProfiles") orelse return false;
            self.fn_sync = self.lib_va.?.lookup(FnSyncSurface, "vaSyncSurface") orelse return false;
            self.fn_export = self.lib_va.?.lookup(FnExportHandle, "vaExportSurfaceHandle") orelse return false;
            self.fn_create_cfg = self.lib_va.?.lookup(FnCreateConfig, "vaCreateConfig");
            self.fn_destroy_cfg = self.lib_va.?.lookup(FnDestroyId, "vaDestroyConfig");
            self.fn_create_ctx = self.lib_va.?.lookup(FnCreateContext, "vaCreateContext");
            self.fn_destroy_ctx = self.lib_va.?.lookup(FnDestroyId, "vaDestroyContext");
            self.fn_create_surfs = self.lib_va.?.lookup(FnCreateSurfaces, "vaCreateSurfaces");
            self.fn_destroy_surfs = self.lib_va.?.lookup(FnDestroySurfaces, "vaDestroySurfaces");
            self.fn_create_buf = self.lib_va.?.lookup(FnCreateBuffer, "vaCreateBuffer");
            self.fn_destroy_buf = self.lib_va.?.lookup(FnDestroyId, "vaDestroyBuffer");
            self.fn_begin_pic = self.lib_va.?.lookup(FnBeginPicture, "vaBeginPicture");
            self.fn_render_pic = self.lib_va.?.lookup(FnRenderPicture, "vaRenderPicture");
            self.fn_end_pic = self.lib_va.?.lookup(FnEndPicture, "vaEndPicture");
        }
        if (self.fn_max_profiles == null or self.fn_query_profiles == null or self.fn_sync == null or self.fn_export == null) return false;
        if (self.explicit_node) {
            if (self.render_node_len == 0) return false;
            var nbuf: [64]u8 = undefined;
            const p = std.fmt.bufPrintSentinel(&nbuf, "{s}", .{self.nodeSlice()}, 0) catch return false;
            return self.tryOpenNode(ff, p);
        }
        var pass: u8 = 0;
        while (pass < 2) : (pass += 1) {
            var n: u32 = 128;
            while (n < 136) : (n += 1) {
                var nbuf: [64]u8 = undefined;
                const p = std.fmt.bufPrintSentinel(&nbuf, "/dev/dri/renderD{d}", .{n}, 0) catch continue;
                const matches = main_dev != 0 and vk_video.drmNodeMatchesMainDev(p.ptr, main_dev);
                if (pass == 0 and !matches) continue;
                if (pass == 1 and matches) continue;
                const rc = linux.open(p.ptr, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
                if (linux.errno(rc) != .SUCCESS) continue;
                _ = linux.close(@intCast(rc));
                if (self.tryOpenNode(ff, p)) return true;
            }
        }
        return false;
    }
    fn destroyVpp(self: *VaRuntime) void {
        if (self.vpp_dpy) |dpy| if (self.vpp_ready) {
            if (self.fn_destroy_ctx) |f| _ = f(dpy, self.vpp_ctx);
            if (self.fn_destroy_surfs) |f| _ = f(dpy, &self.vpp_surfs, VPP_SLOTS);
            if (self.fn_destroy_cfg) |f| _ = f(dpy, self.vpp_cfg);
        };
        self.vpp_dpy = null;
        self.vpp_cfg = 0;
        self.vpp_ctx = 0;
        self.vpp_surfs = @splat(0);
        self.vpp_ready = false;
        self.vpp_failed = false;
        self.vpp_w = 0;
        self.vpp_h = 0;
    }
    fn markVppFailed(self: *VaRuntime, dpy: *anyopaque, w: u32, h: u32) void {
        self.destroyVpp();
        self.vpp_dpy = dpy;
        self.vpp_w = w;
        self.vpp_h = h;
        self.vpp_failed = true;
    }
    fn ensureVpp(self: *VaRuntime, dpy: *anyopaque, w: u32, h: u32) bool {
        if (self.vpp_ready and self.vpp_dpy == dpy and self.vpp_w == w and self.vpp_h == h) return true;
        if (self.vpp_failed and self.vpp_dpy == dpy and self.vpp_w == w and self.vpp_h == h) return false;
        self.destroyVpp();
        self.vpp_dpy = dpy;
        self.vpp_w = w;
        self.vpp_h = h;
        const f_cfg = self.fn_create_cfg orelse {
            self.vpp_failed = true;
            return false;
        };
        const f_srf = self.fn_create_surfs orelse {
            self.vpp_failed = true;
            return false;
        };
        const f_ctx = self.fn_create_ctx orelse {
            self.vpp_failed = true;
            return false;
        };
        if (self.fn_create_buf == null or self.fn_begin_pic == null or self.fn_render_pic == null or self.fn_end_pic == null) {
            self.vpp_failed = true;
            return false;
        }
        var cfg_id: c_uint = 0;
        if (f_cfg(dpy, -1, 10, null, 0, &cfg_id) != VA_STATUS_SUCCESS) {
            self.vpp_failed = true;
            return false;
        }
        var attr: VaSurfaceAttrib = .{};
        var surfs: [VPP_SLOTS]c_uint = @splat(0);
        if (f_srf(dpy, VA_RT_FORMAT_RGB32, w, h, &surfs, VPP_SLOTS, @ptrCast(&attr), 1) != VA_STATUS_SUCCESS) {
            if (self.fn_destroy_cfg) |f| _ = f(dpy, cfg_id);
            self.vpp_failed = true;
            return false;
        }
        var ctx_id: c_uint = 0;
        if (f_ctx(dpy, cfg_id, @intCast(w), @intCast(h), 1, &surfs, VPP_SLOTS, &ctx_id) != VA_STATUS_SUCCESS) {
            if (self.fn_destroy_surfs) |f| _ = f(dpy, &surfs, VPP_SLOTS);
            if (self.fn_destroy_cfg) |f| _ = f(dpy, cfg_id);
            self.vpp_failed = true;
            return false;
        }
        self.vpp_cfg = cfg_id;
        self.vpp_ctx = ctx_id;
        self.vpp_surfs = surfs;
        self.vpp_idx = 0;
        self.vpp_ready = true;
        return true;
    }
    pub fn unload(self: *VaRuntime) void {
        self.destroyVpp();
        if (self.hw_dev_ctx != null) {
            if (media.ffmpegLoaded()) |ff| ff.buffer_unref(&self.hw_dev_ctx);
            self.hw_dev_ctx = null;
        }
        self.initialized = false;
        self.probed_main_dev = 0;
        self.warned_nv12_mod = false;
        self.caps = .{};
        trimMemory();
    }
    pub fn deinit(self: *VaRuntime) void {
        self.unload();
        // Keep libva.so.2 / nvidia_drv_video.so mapped until process _exit to avoid SIGSEGV in detached CUDA threads.
        self.lib_va = null;
    }
    fn probeProfiles(self: *VaRuntime, dpy: *anyopaque) void {
        if (self.fn_max_profiles.?(dpy) <= 0) return;
        var buf: [128]c_int = undefined;
        var count: c_int = 0;
        if (self.fn_query_profiles.?(dpy, &buf, &count) != VA_STATUS_SUCCESS) return;
        self.caps.available = true;
        for (buf[0..@intCast(@min(count, @as(c_int, buf.len)))]) |p| {
            if (p == @backingInt(VaProfile.h264_main) or p == @backingInt(VaProfile.h264_high) or p == @backingInt(VaProfile.h264_constrained_baseline)) self.caps.h264 = true;
            if (p == @backingInt(VaProfile.hevc_main)) self.caps.hevc = true;
            if (p == @backingInt(VaProfile.hevc_main10)) self.caps.hevc10 = true;
            if (p == @backingInt(VaProfile.vp9_0)) self.caps.vp9 = true;
            if (p == @backingInt(VaProfile.vp9_2)) self.caps.vp9_10 = true;
            if (p == @backingInt(VaProfile.av1_0)) self.caps.av1 = true;
        }
    }
    pub fn supportsCodec(self: *VaRuntime, codec_id: c.enum_AVCodecID, pix_fmt: c_int) bool {
        return self.supportsCodecForDevice(codec_id, pix_fmt, 0);
    }
    pub fn supportsCodecForDevice(self: *VaRuntime, codec_id: c.enum_AVCodecID, pix_fmt: c_int, main_dev: u64) bool {
        if (!self.ensureReadyForDevice(main_dev)) return false;
        const is_10bit = pix_fmt == c.AV_PIX_FMT_YUV420P10LE or pix_fmt == c.AV_PIX_FMT_P010LE;
        return switch (codec_id) {
            c.AV_CODEC_ID_H264 => self.caps.h264 and !is_10bit,
            c.AV_CODEC_ID_HEVC => if (is_10bit) self.caps.hevc10 else self.caps.hevc,
            c.AV_CODEC_ID_VP9 => if (is_10bit) self.caps.vp9_10 else self.caps.vp9,
            c.AV_CODEC_ID_AV1 => self.caps.av1,
            else => false,
        };
    }
    fn descModsSupported(desc: *const VaDrmPrimeDescriptor, drm_fmt: u32, hints: vk_video.DmabufHints) bool {
        if (!hints.has_feedback) return true;
        if (desc.num_objects == 0) return false;
        for (0..@min(desc.num_objects, 4)) |i| {
            if (!hints.supportsFmtMod(drm_fmt, desc.objects[i].drm_format_modifier)) return false;
        }
        return true;
    }
    fn exportVppRgb(
        self: *VaRuntime,
        dpy: *anyopaque,
        surf_id: c_uint,
        frame: *const c.AVFrame,
        frames_ctx: *const c.AVHWFramesContext,
        hints: vk_video.DmabufHints,
    ) !VaDrmPrimeDescriptor {
        const fn_sync = self.fn_sync orelse return error.VaUnavailable;
        const fn_export = self.fn_export orelse return error.VaUnavailable;
        const fw: u32 = if (frame.width > 0) @intCast(frame.width) else @intCast(frames_ctx.width);
        const fh: u32 = if (frame.height > 0) @intCast(frame.height) else @intCast(frames_ctx.height);
        if (!self.ensureVpp(dpy, fw, fh)) return error.VppUnavailable;
        const dst = self.vpp_surfs[self.vpp_idx];
        self.vpp_idx = (self.vpp_idx + 1) % @as(u8, VPP_SLOTS);
        const rect: VaRect = .{ .width = @intCast(fw), .height = @intCast(fh) };
        const cs: c_int = if (frame.colorspace == c.AVCOL_SPC_BT2020_NCL or frame.colorspace == c.AVCOL_SPC_BT2020_CL) 12 else if (frame.colorspace == c.AVCOL_SPC_BT470BG or frame.colorspace == c.AVCOL_SPC_SMPTE170M) 1 else 2;
        var param: VaProcPipelineParam = .{
            .surface = surf_id,
            .surface_region = &rect,
            .surface_color_standard = cs,
            .output_region = &rect,
            .output_color_standard = 8,
            .input_color_properties = .{ .color_range = if (frame.color_range == c.AVCOL_RANGE_JPEG) 2 else 1 },
            .output_color_properties = .{ .color_range = 2 },
        };
        var buf_id: c_uint = 0;
        if (self.fn_begin_pic.?(dpy, self.vpp_ctx, dst) != VA_STATUS_SUCCESS) {
            self.markVppFailed(dpy, fw, fh);
            return error.VppFailed;
        }
        if (self.fn_create_buf.?(dpy, self.vpp_ctx, 41, @sizeOf(VaProcPipelineParam), 1, &param, &buf_id) != VA_STATUS_SUCCESS) {
            _ = self.fn_end_pic.?(dpy, self.vpp_ctx);
            self.markVppFailed(dpy, fw, fh);
            return error.VppFailed;
        }
        const r1 = self.fn_render_pic.?(dpy, self.vpp_ctx, @ptrCast(&buf_id), 1);
        const r2 = self.fn_end_pic.?(dpy, self.vpp_ctx);
        if (self.fn_destroy_buf) |fb| _ = fb(dpy, buf_id);
        if (r1 != VA_STATUS_SUCCESS or r2 != VA_STATUS_SUCCESS or fn_sync(dpy, dst) != VA_STATUS_SUCCESS) {
            self.markVppFailed(dpy, fw, fh);
            return error.VppFailed;
        }
        var rdesc: VaDrmPrimeDescriptor = .{};
        if (fn_export(dpy, dst, VA_SURFACE_ATTRIB_MEM_TYPE_DRM_PRIME_2, VA_EXPORT_SURFACE_READ_ONLY | VA_EXPORT_SURFACE_COMPOSED_LAYERS, &rdesc) != VA_STATUS_SUCCESS) {
            rdesc.closeFds();
            self.markVppFailed(dpy, fw, fh);
            return error.VaExportFailed;
        }
        rdesc.fourcc = if (rdesc.num_layers > 0 and rdesc.layers[0].drm_format != 0) rdesc.layers[0].drm_format else vk_video.DRM_FORMAT_XRGB8888;
        if (!descModsSupported(&rdesc, rdesc.fourcc, hints)) {
            rdesc.closeFds();
            self.markVppFailed(dpy, fw, fh);
            return error.ModifierUnsupported;
        }
        return rdesc;
    }
    pub fn exportFrame(
        self: *VaRuntime,
        frame: *const c.AVFrame,
        rgb_policy: RgbPolicy,
        force_rgb: bool,
        hints: vk_video.DmabufHints,
    ) !VaExportResult {
        const fn_sync = self.fn_sync orelse return error.VaUnavailable;
        const fn_export = self.fn_export orelse return error.VaUnavailable;
        if (frame.format != c.AV_PIX_FMT_VAAPI) return error.NotVaapiFrame;
        const hw_frames_ref = frame.hw_frames_ctx orelse return error.NoHwContext;
        const frames_ctx: *c.AVHWFramesContext = @ptrCast(@alignCast(hw_frames_ref.*.data));
        const dev_ctx = frames_ctx.device_ctx orelse return error.NoHwContext;
        const va_dpy_ptr: *?*anyopaque = @ptrCast(@alignCast(dev_ctx.*.hwctx));
        const dpy = va_dpy_ptr.* orelse return error.NoVaDisplay;
        const surf_id: c_uint = @intCast(@intFromPtr(frame.data[3]));
        if (fn_sync(dpy, surf_id) != VA_STATUS_SUCCESS) return error.VaSyncFailed;
        if (force_rgb or rgb_policy == .always) {
            const rdesc = try self.exportVppRgb(dpy, surf_id, frame, frames_ctx, hints);
            return .{ .desc = rdesc, .is_rgb = true, .promoted_fallback = false };
        }
        var desc: VaDrmPrimeDescriptor = .{};
        if (fn_export(dpy, surf_id, VA_SURFACE_ATTRIB_MEM_TYPE_DRM_PRIME_2, VA_EXPORT_SURFACE_READ_ONLY | VA_EXPORT_SURFACE_SEPARATE_LAYERS, &desc) != VA_STATUS_SUCCESS) {
            desc.closeFds();
            return error.VaExportFailed;
        }
        const nv12_fmt = if (desc.num_layers == 1 and desc.layers[0].drm_format != 0)
            desc.layers[0].drm_format
        else if (desc.fourcc != 0)
            desc.fourcc
        else
            vk_video.DRM_FORMAT_NV12;
        const nv12_ok = descModsSupported(&desc, nv12_fmt, hints);
        const mod0: u64 = if (desc.num_objects > 0) desc.objects[0].drm_format_modifier else 0;
        if (shouldPromoteNv12ToRgb(rgb_policy, mod0, nv12_ok)) {
            if (!self.warned_nv12_mod) {
                self.warned_nv12_mod = true;
                const why: []const u8 = if (!nv12_ok) "unadvertised by compositor" else "tiled NV12 auto-rgb";
                var wbuf: [192]u8 = undefined;
                if (std.fmt.bufPrint(&wbuf, "liuguang: WARN: VA-API NV12 mod=0x{x} ({s}); promoting to VPP dmabuf-xrgb\n", .{ mod0, why })) |msg| {
                    _ = linux.write(2, msg.ptr, msg.len);
                } else |_| {}
            }
            if (self.exportVppRgb(dpy, surf_id, frame, frames_ctx, hints)) |rdesc| {
                desc.closeFds();
                return .{ .desc = rdesc, .is_rgb = true, .promoted_fallback = true };
            } else |_| {
                if (nv12_ok) return .{ .desc = desc, .is_rgb = false, .promoted_fallback = false };
                desc.closeFds();
                return error.ModifierUnsupported;
            }
        }
        return .{ .desc = desc, .is_rgb = false, .promoted_fallback = false };
    }
    pub fn nodeSlice(self: *const VaRuntime) []const u8 {
        return self.render_node[0..self.render_node_len];
    }
};
fn selectRenderNode(buf: *[64]u8, hint: []const u8) ?[:0]const u8 {
    if (std.ascii.eqlIgnoreCase(hint, "off") or std.ascii.eqlIgnoreCase(hint, "disabled")) return null;
    if (hint.len > 0 and !std.ascii.eqlIgnoreCase(hint, "auto") and !std.ascii.eqlIgnoreCase(hint, "on") and !std.ascii.eqlIgnoreCase(hint, "force")) {
        return std.fmt.bufPrintSentinel(buf, "{s}", .{hint}, 0) catch null;
    }
    var pass: u8 = 0;
    while (pass < 2) : (pass += 1) {
        var n: u32 = 128;
        while (n < 136) : (n += 1) {
            const p = std.fmt.bufPrintSentinel(buf, "/dev/dri/renderD{d}", .{n}, 0) catch continue;
            if (pass == 0 and !vk_video.drmNodeMatchesConnectedCard(p.ptr)) continue;
            const rc = linux.open(p.ptr, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
            if (linux.errno(rc) == .SUCCESS) {
                _ = linux.close(@intCast(rc));
                return p;
            }
        }
    }
    return null;
}
test "vaapi caps defaults" {
    const caps: VaCaps = .{};
    try std.testing.expect(!caps.available);
    try std.testing.expect(!caps.av1);
}
test "vaapi rgb policy and NV12 modifier promotion" {
    try std.testing.expectEqual(RgbPolicy.always, RgbPolicy.parse("ALWAYS"));
    try std.testing.expectEqual(RgbPolicy.never, RgbPolicy.parse("never"));
    try std.testing.expectEqual(RgbPolicy.auto, RgbPolicy.parse("auto"));
    try std.testing.expectEqual(RgbPolicy.auto, RgbPolicy.parse(""));

    const y_tiled: u64 = 0x0100_0000_0000_0002;
    try std.testing.expect(shouldPromoteNv12ToRgb(.auto, y_tiled, true));
    try std.testing.expect(!shouldPromoteNv12ToRgb(.auto, 0, true));
    try std.testing.expect(shouldPromoteNv12ToRgb(.auto, 0, false));
    try std.testing.expect(shouldPromoteNv12ToRgb(.never, y_tiled, false));
    try std.testing.expect(!shouldPromoteNv12ToRgb(.never, y_tiled, true));
    try std.testing.expect(shouldPromoteNv12ToRgb(.always, 0, true));
}
test "DmabufHints supportsFmtMod validates per-fourcc modifiers" {
    const empty: vk_video.DmabufHints = .{};
    try std.testing.expect(empty.supportsFmtMod(vk_video.DRM_FORMAT_NV12, 0));
    try std.testing.expect(empty.supportsFmtMod(vk_video.DRM_FORMAT_XRGB8888, 0x0100_0000_0000_0002));
    try std.testing.expect(!empty.supportsFmtMod(vk_video.DRM_FORMAT_NV12, vk_video.DRM_FORMAT_MOD_INVALID));

    const xrgb = [_]u64{ 0, 0x0100_0000_0000_0002 };
    const nv12 = [_]u64{0};
    const fb: vk_video.DmabufHints = .{
        .xrgb_mods = &xrgb,
        .nv12_mods = &nv12,
        .has_feedback = true,
    };
    try std.testing.expect(fb.supportsFmtMod(vk_video.DRM_FORMAT_XRGB8888, 0x0100_0000_0000_0002));
    try std.testing.expect(fb.supportsFmtMod(vk_video.DRM_FORMAT_ARGB8888, 0));
    try std.testing.expect(fb.supportsFmtMod(vk_video.DRM_FORMAT_NV12, 0));
    try std.testing.expect(!fb.supportsFmtMod(vk_video.DRM_FORMAT_NV12, 0x0100_0000_0000_0002));
    try std.testing.expect(!fb.supportsFmtMod(vk_video.DRM_FORMAT_NV12, vk_video.DRM_FORMAT_MOD_INVALID));
    try std.testing.expect(!fb.supportsFmtMod(0x1234_5678, 0));
}
