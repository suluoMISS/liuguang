// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
//! Pure-Zig Linux DRM/KMS direct scanout backend (zero libdrm.so runtime dependency).
//! Enforces strict tear-free invariants: 3-slot explicit ownership scanout pool with
//! 1-full-frame lagged reclaim (FREE->WRITING->READY->SCANNING->RETIRED->FREE) and
//! vblank-locked blocking Atomic KMS commits (never ASYNC, never per-frame SETCRTC).
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const core = @import("core");
const cfg = core.config;
const vk_video = @import("vk_video.zig");
extern "c" fn opendir(name: [*:0]const u8) ?*anyopaque;
extern "c" fn readdir(dirp: *anyopaque) ?*Dirent;
extern "c" fn closedir(dirp: *anyopaque) c_int;
const Dirent = extern struct { d_ino: u64, d_off: i64, d_reclen: u16, d_type: u8, d_name: [256]u8 };
pub const SCANOUT_SLOTS: usize = 3;
pub const OutputTransform = cfg.OutputTransform;
pub const ModeSpec = union(enum) {
    preferred,
    manual: struct { width: u32, height: u32, refresh_mhz: ?u32 },
    pub fn parse(s: []const u8) ModeSpec {
        const t = std.mem.trim(u8, s, " \t\r\n");
        if (t.len == 0 or std.ascii.eqlIgnoreCase(t, "preferred")) return .preferred;
        const x = std.mem.indexOfAny(u8, t, "xX") orelse return .preferred;
        const w = std.fmt.parseInt(u32, t[0..x], 10) catch return .preferred;
        const rest = t[x + 1 ..];
        const at = std.mem.indexOfScalar(u8, rest, '@');
        const h = std.fmt.parseInt(u32, if (at) |a| rest[0..a] else rest, 10) catch return .preferred;
        if (w == 0 or h == 0) return .preferred;
        var mhz: ?u32 = null;
        if (at) |a| if (std.fmt.parseFloat(f64, rest[a + 1 ..])) |hz| {
            if (hz > 0.0 and hz <= 1000.0) mhz = @intFromFloat(@round(hz * 1000.0));
        } else |_| {};
        return .{ .manual = .{ .width = w, .height = h, .refresh_mhz = mhz } };
    }
};
pub const CommitStats = struct {
    commit_ok: u64 = 0,
    retried_after_busy: u64 = 0,
    legacy_fallback: u64 = 0,
    failed: u64 = 0,
    exhausted_drops: u64 = 0,
    pub fn successTotal(self: CommitStats) u64 {
        return self.commit_ok + self.legacy_fallback;
    }
    pub fn attempts(self: CommitStats) u64 {
        return self.commit_ok + self.legacy_fallback + self.failed;
    }
};
pub const MasterState = enum { unknown, yes, no };
pub const MasterStatus = struct {
    state: MasterState = .unknown,
    acquire_buf: [128]u8 = @splat(0),
    acquire_len: usize = 0,
    holders: [4][64]u8 = @splat(@splat(0)),
    holder_lens: [4]usize = @splat(0),
    holder_cnt: usize = 0,
    remedy_buf: [160]u8 = @splat(0),
    remedy_len: usize = 0,
    heal_attempts: u64 = 0,
    heal_failures: u64 = 0,
    last_heal_ns: u64 = 0,
    pub fn acquireSlice(self: *const MasterStatus) []const u8 {
        return self.acquire_buf[0..self.acquire_len];
    }
    pub fn remedySlice(self: *const MasterStatus) []const u8 {
        return self.remedy_buf[0..self.remedy_len];
    }
    pub fn holderSlice(self: *const MasterStatus, i: usize) []const u8 {
        return self.holders[i][0..self.holder_lens[i]];
    }
    pub fn setAcquire(self: *MasterStatus, s: []const u8) void {
        self.acquire_len = core.pathguard.copyToBuf(&self.acquire_buf, s);
    }
    pub fn setRemedy(self: *MasterStatus, s: []const u8) void {
        self.remedy_len = core.pathguard.copyToBuf(&self.remedy_buf, s);
    }
    pub fn refreshRemedy(self: *MasterStatus) void {
        if (self.state == .yes) {
            self.remedy_len = 0;
            return;
        }
        if (self.holder_cnt > 0) {
            const s = std.fmt.bufPrint(&self.remedy_buf, "请先停止占用设备的进程（如 {s}），或切回本 VT 自动自愈", .{self.holderSlice(0)}) catch "";
            self.remedy_len = s.len;
        } else self.setRemedy("请检查是否存在其它合成器或通过 /sys/kernel/debug/dri/*/clients 排查占用者");
    }
};
pub const SlotState = enum { free, writing, ready, scanning, retired };
pub const ScanoutSlot = struct {
    state: SlotState = .free,
    width: u32 = 0,
    height: u32 = 0,
    fourcc: u32 = 0,
    handle: u32 = 0,
    pitch: u32 = 0,
    size: u64 = 0,
    fb_id: u32 = 0,
    is_prime: bool = false,
    mapped: ?[*]align(4096) u8 = null,
    pub fn slice(self: *const ScanoutSlot) ?[]u8 {
        const p = self.mapped orelse return null;
        return p[0..@intCast(self.size)];
    }
};
pub const ScanoutPool = struct {
    slots: [SCANOUT_SLOTS]ScanoutSlot = @splat(.{}),
    cursor: usize = 0,
    pub fn acquireFree(self: *ScanoutPool) ?usize {
        for (0..SCANOUT_SLOTS) |off| {
            const idx = (self.cursor + off) % SCANOUT_SLOTS;
            if (self.slots[idx].state == .free) {
                self.slots[idx].state = .writing;
                self.cursor = (idx + 1) % SCANOUT_SLOTS;
                return idx;
            }
        }
        return null;
    }
    /// Marks ready slot scanning and lags old-buffer reclamation by one full vblank cycle.
    pub fn onCommitSuccess(self: *ScanoutPool, ready_idx: usize) void {
        for (&self.slots) |*s| if (s.state == .retired) {
            s.state = .free;
        };
        for (&self.slots) |*s| if (s.state == .scanning) {
            s.state = .retired;
        };
        self.slots[ready_idx].state = .scanning;
    }
    pub fn onCommitFailure(self: *ScanoutPool, idx: usize) void {
        if (self.slots[idx].state == .ready or self.slots[idx].state == .writing) self.slots[idx].state = .free;
    }
    pub fn destroySlot(fd: i32, s: *ScanoutSlot) void {
        if (s.mapped) |p| {
            _ = linux.munmap(p, @intCast(s.size));
            s.mapped = null;
        }
        if (s.fb_id != 0 and fd >= 0) {
            var fb = s.fb_id;
            _ = drmIoctl(fd, c.DRM_IOCTL_MODE_RMFB, &fb);
            s.fb_id = 0;
        }
        if (s.handle != 0 and fd >= 0) {
            if (s.is_prime) {
                var gc: c.drm_gem_close = .{ .handle = s.handle, .pad = 0 };
                _ = drmIoctl(fd, c.DRM_IOCTL_GEM_CLOSE, &gc);
            } else {
                var d: c.drm_mode_destroy_dumb = .{ .handle = s.handle };
                _ = drmIoctl(fd, c.DRM_IOCTL_MODE_DESTROY_DUMB, &d);
            }
            s.handle = 0;
        }
        s.* = .{};
    }
    pub fn destroyAll(self: *ScanoutPool, fd: i32) void {
        for (&self.slots) |*s| destroySlot(fd, s);
        self.cursor = 0;
    }
};
pub const PlaneRects = struct { src_x: u32, src_y: u32, src_w: u32, src_h: u32, dst_x: i32, dst_y: i32, dst_w: u32, dst_h: u32 };
pub fn computePlaneRects(frame_w: u32, frame_h: u32, mode_w: u32, mode_h: u32, tr: OutputTransform) PlaneRects {
    const fw: f64 = @floatFromInt(@max(1, frame_w));
    const fh: f64 = @floatFromInt(@max(1, frame_h));
    const mw: f64 = @floatFromInt(@max(1, mode_w));
    const mh: f64 = @floatFromInt(@max(1, mode_h));
    const zoom = std.math.clamp(tr.zoom, 0.1, 10.0);
    var dst_w: f64 = mw;
    var dst_h: f64 = mh;
    switch (tr.fit) {
        .cover => {
            const s = @max(mw / fw, mh / fh) * zoom;
            dst_w = fw * s;
            dst_h = fh * s;
        },
        .contain => {
            const s = @min(mw / fw, mh / fh) * zoom;
            dst_w = fw * s;
            dst_h = fh * s;
        },
        .stretch => {
            dst_w = mw * zoom;
            dst_h = mh * zoom;
        },
        .center => {
            dst_w = fw * zoom;
            dst_h = fh * zoom;
        },
    }
    var dst_x = (mw - dst_w) * 0.5 + tr.offset_x;
    var dst_y = (mh - dst_h) * 0.5 + tr.offset_y;
    var src_x: f64 = 0;
    var src_y: f64 = 0;
    var src_w: f64 = fw;
    var src_h: f64 = fh;
    if (dst_w > 0 and dst_h > 0) {
        const sxp = src_w / dst_w;
        const syp = src_h / dst_h;
        if (dst_x < 0) {
            const cl = -dst_x;
            src_x += cl * sxp;
            src_w -= cl * sxp;
            dst_w -= cl;
            dst_x = 0;
        }
        if (dst_y < 0) {
            const cl = -dst_y;
            src_y += cl * syp;
            src_h -= cl * syp;
            dst_h -= cl;
            dst_y = 0;
        }
        if (dst_x + dst_w > mw) {
            const cl = (dst_x + dst_w) - mw;
            src_w -= cl * sxp;
            dst_w -= cl;
        }
        if (dst_y + dst_h > mh) {
            const cl = (dst_y + dst_h) - mh;
            src_h -= cl * syp;
            dst_h -= cl;
        }
    }
    const sx = std.math.clamp(src_x, 0.0, fw - 1.0);
    const sy = std.math.clamp(src_y, 0.0, fh - 1.0);
    const sw = std.math.clamp(src_w, 1.0, fw - sx);
    const sh = std.math.clamp(src_h, 1.0, fh - sy);
    const dx: i32 = @intFromFloat(@round(std.math.clamp(dst_x, 0.0, mw - 1.0)));
    const dy: i32 = @intFromFloat(@round(std.math.clamp(dst_y, 0.0, mh - 1.0)));
    const dw: u32 = @intFromFloat(@round(std.math.clamp(dst_w, 1.0, mw - @as(f64, @floatFromInt(dx)))));
    const dh: u32 = @intFromFloat(@round(std.math.clamp(dst_h, 1.0, mh - @as(f64, @floatFromInt(dy)))));
    return .{
        .src_x = @intFromFloat(@round(sx * 65536.0)),
        .src_y = @intFromFloat(@round(sy * 65536.0)),
        .src_w = @max(@as(u32, 65536), @as(u32, @intFromFloat(@round(sw * 65536.0)))),
        .src_h = @max(@as(u32, 65536), @as(u32, @intFromFloat(@round(sh * 65536.0)))),
        .dst_x = dx,
        .dst_y = dy,
        .dst_w = @max(1, dw),
        .dst_h = @max(1, dh),
    };
}
pub const FormatModifier = struct { fourcc: u32, modifier: u64 };
/// Parses DRM kernel `IN_FORMATS` property blob v1 into (fourcc, modifier) pairs.
pub fn parseInFormatsBlob(gpa: std.mem.Allocator, blob: []const u8) ![]FormatModifier {
    if (blob.len < @sizeOf(c.drm_format_modifier_blob)) return error.InvalidBlob;
    const hdr = std.mem.bytesToValue(c.drm_format_modifier_blob, blob[0..@sizeOf(c.drm_format_modifier_blob)]);
    if (hdr.version != 1) return error.UnsupportedVersion;
    const f_off: usize = hdr.formats_offset;
    const f_cnt: usize = hdr.count_formats;
    const m_off: usize = hdr.modifiers_offset;
    const m_cnt: usize = hdr.count_modifiers;
    if (f_off + f_cnt * 4 > blob.len or m_off + m_cnt * @sizeOf(c.drm_format_modifier) > blob.len) return error.InvalidBlob;
    var out: std.ArrayList(FormatModifier) = .empty;
    errdefer out.deinit(gpa);
    for (0..m_cnt) |mi| {
        const mo = m_off + mi * @sizeOf(c.drm_format_modifier);
        const mod = std.mem.bytesToValue(c.drm_format_modifier, blob[mo .. mo + @sizeOf(c.drm_format_modifier)]);
        var bit: usize = 0;
        while (bit < 64) : (bit += 1) {
            if ((mod.formats & (@as(u64, 1) << @intCast(bit))) == 0) continue;
            const fi: usize = mod.offset + bit;
            if (fi >= f_cnt) continue;
            const fourcc = std.mem.readInt(u32, blob[f_off + fi * 4 ..][0..4], .little);
            try out.append(gpa, .{ .fourcc = fourcc, .modifier = mod.modifier });
        }
    }
    return out.toOwnedSlice(gpa);
}
const PropIds = struct {
    conn_crtc: u32 = 0,
    crtc_mode: u32 = 0,
    crtc_active: u32 = 0,
    pl_fb: u32 = 0,
    pl_crtc: u32 = 0,
    pl_sx: u32 = 0,
    pl_sy: u32 = 0,
    pl_sw: u32 = 0,
    pl_sh: u32 = 0,
    pl_cx: u32 = 0,
    pl_cy: u32 = 0,
    pl_cw: u32 = 0,
    pl_ch: u32 = 0,
    pl_rotation: u32 = 0,
    pl_alpha: u32 = 0,
    pl_in_formats: u32 = 0,
    rot_mask: u64 = 0,
    pub fn ready(self: PropIds) bool {
        return self.conn_crtc != 0 and self.crtc_mode != 0 and self.crtc_active != 0 and
            self.pl_fb != 0 and self.pl_crtc != 0 and self.pl_sw != 0 and self.pl_sh != 0 and self.pl_cw != 0 and self.pl_ch != 0;
    }
};
pub const DrmOutput = struct {
    name: [32]u8 = @splat(0),
    name_len: usize = 0,
    conn_id: u32 = 0,
    connected: bool = false,
    modes: std.ArrayList(c.drm_mode_modeinfo) = .empty,
    active_mode: ?c.drm_mode_modeinfo = null,
    crtc_id: u32 = 0,
    plane_id: u32 = 0,
    mode_blob_id: u32 = 0,
    committed_w: u32 = 0,
    committed_h: u32 = 0,
    props: PropIds = .{},
    xrgb_mods: [32]u64 = @splat(0),
    xrgb_cnt: usize = 0,
    nv12_mods: [32]u64 = @splat(0),
    nv12_cnt: usize = 0,
    pool: ScanoutPool = .{},
    transform: OutputTransform = .{},
    pub fn nameSlice(self: *const DrmOutput) []const u8 {
        return self.name[0..self.name_len];
    }
    pub fn modeWidth(self: *const DrmOutput) u32 {
        return if (self.active_mode) |m| m.hdisplay else if (self.modes.items.len > 0) self.modes.items[0].hdisplay else 0;
    }
    pub fn modeHeight(self: *const DrmOutput) u32 {
        return if (self.active_mode) |m| m.vdisplay else if (self.modes.items.len > 0) self.modes.items[0].vdisplay else 0;
    }
    pub fn modeString(self: *const DrmOutput, buf: []u8) []const u8 {
        const m = self.active_mode orelse (if (self.modes.items.len > 0) self.modes.items[0] else return "preferred");
        const mhz = modeRefreshMhz(&m);
        return std.fmt.bufPrint(buf, "{d}x{d}@{d}.{d:0>3}", .{ m.hdisplay, m.vdisplay, mhz / 1000, mhz % 1000 }) catch "preferred";
    }
};
pub fn modeRefreshMhz(m: *const c.drm_mode_modeinfo) u32 {
    if (m.htotal > 0 and m.vtotal > 0 and m.clock > 0) {
        var num: u64 = @as(u64, m.clock) * 1_000_000;
        var den: u64 = @as(u64, m.htotal) * @as(u64, m.vtotal);
        if ((m.flags & c.DRM_MODE_FLAG_INTERLACE) != 0) num *= 2;
        if ((m.flags & c.DRM_MODE_FLAG_DBLSCAN) != 0) den *= 2;
        if (m.vscan > 1) den *= m.vscan;
        return @intCast(@min(1_000_000, (num + den / 2) / den));
    }
    return @as(u32, if (m.vrefresh > 0) m.vrefresh else 60) * 1000;
}
pub fn pickMode(modes: []const c.drm_mode_modeinfo, spec: ModeSpec) ?c.drm_mode_modeinfo {
    if (modes.len == 0) return null;
    switch (spec) {
        .preferred => {
            for (modes) |m| if ((m.type & c.DRM_MODE_TYPE_PREFERRED) != 0) return m;
            return modes[0];
        },
        .manual => |req| {
            var best: ?c.drm_mode_modeinfo = null;
            var best_diff: u64 = std.math.maxInt(u64);
            for (modes) |m| {
                if (m.hdisplay != req.width or m.vdisplay != req.height) continue;
                if (req.refresh_mhz) |want| {
                    const got = modeRefreshMhz(&m);
                    const diff: u64 = if (got >= want) got - want else want - got;
                    if (diff < best_diff) {
                        best_diff = diff;
                        best = m;
                    }
                } else return m;
            }
            return best;
        },
    }
}
pub const DrmHost = struct {
    gpa: std.mem.Allocator,
    fd: i32 = -1,
    path_buf: [64]u8 = @splat(0),
    path_len: usize = 0,
    mode_spec: ModeSpec = .preferred,
    outputs: std.ArrayList(*DrmOutput) = .empty,
    commit_stats: CommitStats = .{},
    master: MasterStatus = .{},
    pub fn pathSlice(self: *const DrmHost) []const u8 {
        return self.path_buf[0..self.path_len];
    }
    pub fn open(gpa: std.mem.Allocator, device_spec: []const u8, mode_str: []const u8) !*DrmHost {
        const spec = ModeSpec.parse(mode_str);
        if (!std.ascii.eqlIgnoreCase(device_spec, "auto") and device_spec.len > 0) return openExact(gpa, device_spec, spec);
        const cards = discoverCards();
        var fallback: ?*DrmHost = null;
        for (0..cards.cnt) |ci| {
            const card = cards.slice(ci);
            const h = openExact(gpa, card, spec) catch continue;
            var has_conn = false;
            for (h.outputs.items) |o| if (o.connected and o.modes.items.len > 0) {
                has_conn = true;
                break;
            };
            if (has_conn) {
                if (fallback) |fb| fb.deinit();
                return h;
            }
            if (fallback == null) fallback = h else h.deinit();
        }
        return fallback orelse error.DrmDeviceUnavailable;
    }
    fn openExact(gpa: std.mem.Allocator, path: []const u8, spec: ModeSpec) !*DrmHost {
        var zbuf: [4096]u8 = undefined;
        const z = try core.pathguard.toZ(&zbuf, path);
        const rc = linux.open(z.ptr, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
        if (linux.errno(rc) != .SUCCESS) return error.DrmOpenFailed;
        const fd: i32 = @intCast(rc);
        errdefer _ = linux.close(fd);
        var ver: c.drm_version = std.mem.zeroes(c.drm_version);
        if (drmIoctl(fd, c.DRM_IOCTL_VERSION, &ver) != .SUCCESS) return error.NotDrmDevice;
        var cap_u: c.drm_set_client_cap = .{ .capability = c.DRM_CLIENT_CAP_UNIVERSAL_PLANES, .value = 1 };
        if (drmIoctl(fd, c.DRM_IOCTL_SET_CLIENT_CAP, &cap_u) != .SUCCESS) return error.NoUniversalPlanes;
        var cap_a: c.drm_set_client_cap = .{ .capability = c.DRM_CLIENT_CAP_ATOMIC, .value = 1 };
        if (drmIoctl(fd, c.DRM_IOCTL_SET_CLIENT_CAP, &cap_a) != .SUCCESS) return error.NoAtomicKms;
        var res0: c.drm_mode_card_res = std.mem.zeroes(c.drm_mode_card_res);
        if (drmIoctl(fd, c.DRM_IOCTL_MODE_GETRESOURCES, &res0) != .SUCCESS or res0.count_connectors == 0 or res0.count_crtcs == 0)
            return error.NoKmsResources;
        const self = try gpa.create(DrmHost);
        errdefer gpa.destroy(self);
        self.* = .{ .gpa = gpa, .fd = fd, .mode_spec = spec };
        self.path_len = core.pathguard.copyToBuf(&self.path_buf, path);
        errdefer self.deinit();
        try self.enumerateOutputs();
        self.acquireInitialMaster();
        return self;
    }
    fn enumerateOutputs(self: *DrmHost) !void {
        var res: c.drm_mode_card_res = std.mem.zeroes(c.drm_mode_card_res);
        if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETRESOURCES, &res) != .SUCCESS) return error.NoKmsResources;
        const n_conn: usize = res.count_connectors;
        const n_crtc: usize = res.count_crtcs;
        const conns = try self.gpa.alloc(u32, @max(1, n_conn));
        defer self.gpa.free(conns);
        const crtcs = try self.gpa.alloc(u32, @max(1, n_crtc));
        defer self.gpa.free(crtcs);
        const encs = try self.gpa.alloc(u32, @max(1, res.count_encoders));
        defer self.gpa.free(encs);
        const fbs = try self.gpa.alloc(u32, @max(1, res.count_fbs));
        defer self.gpa.free(fbs);
        res.connector_id_ptr = @intFromPtr(conns.ptr);
        res.crtc_id_ptr = @intFromPtr(crtcs.ptr);
        res.encoder_id_ptr = @intFromPtr(encs.ptr);
        res.fb_id_ptr = @intFromPtr(fbs.ptr);
        if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETRESOURCES, &res) != .SUCCESS) return error.NoKmsResources;
        for (conns[0..@min(n_conn, res.count_connectors)]) |cid| {
            var gc: c.drm_mode_get_connector = std.mem.zeroes(c.drm_mode_get_connector);
            gc.connector_id = cid;
            if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETCONNECTOR, &gc) != .SUCCESS) continue;
            const out = try self.gpa.create(DrmOutput);
            errdefer self.gpa.destroy(out);
            out.* = .{ .conn_id = cid, .connected = gc.connection == 1 };
            const ns = std.fmt.bufPrint(&out.name, "{s}-{d}", .{ connectorTypeName(gc.connector_type), gc.connector_type_id }) catch "Unknown-0";
            out.name_len = ns.len;
            if (gc.count_modes > 0) {
                try out.modes.resize(self.gpa, gc.count_modes);
                const props = try self.gpa.alloc(u32, @max(1, gc.count_props));
                defer self.gpa.free(props);
                const pvals = try self.gpa.alloc(u64, @max(1, gc.count_props));
                defer self.gpa.free(pvals);
                const cencs = try self.gpa.alloc(u32, @max(1, gc.count_encoders));
                defer self.gpa.free(cencs);
                gc.modes_ptr = @intFromPtr(out.modes.items.ptr);
                gc.props_ptr = @intFromPtr(props.ptr);
                gc.prop_values_ptr = @intFromPtr(pvals.ptr);
                gc.encoders_ptr = @intFromPtr(cencs.ptr);
                if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETCONNECTOR, &gc) == .SUCCESS) {
                    out.modes.shrinkRetainingCapacity(@min(out.modes.items.len, gc.count_modes));
                    out.active_mode = pickMode(out.modes.items, self.mode_spec);
                    if (out.connected) self.bindCrtcAndPlane(out, crtcs[0..@min(n_crtc, res.count_crtcs)], cencs[0..@min(cencs.len, gc.count_encoders)], gc.encoder_id);
                } else out.modes.clearRetainingCapacity();
            }
            try self.outputs.append(self.gpa, out);
        }
    }
    fn bindCrtcAndPlane(self: *DrmHost, out: *DrmOutput, crtcs: []const u32, enc_ids: []const u32, cur_enc_id: u32) void {
        var cur_crtc: u32 = 0;
        var mask: u32 = 0;
        if (cur_enc_id != 0) {
            var ge: c.drm_mode_get_encoder = std.mem.zeroes(c.drm_mode_get_encoder);
            ge.encoder_id = cur_enc_id;
            if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETENCODER, &ge) == .SUCCESS) {
                cur_crtc = ge.crtc_id;
                mask = ge.possible_crtcs;
            }
        }
        if (mask == 0) for (enc_ids) |eid| {
            var ge: c.drm_mode_get_encoder = std.mem.zeroes(c.drm_mode_get_encoder);
            ge.encoder_id = eid;
            if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETENCODER, &ge) == .SUCCESS) mask |= ge.possible_crtcs;
        };
        var picked_idx: ?usize = null;
        var idle_idx: ?usize = null;
        var first_idx: ?usize = null;
        for (crtcs, 0..) |cr, ci| {
            if (ci >= 32 or (mask & (@as(u32, 1) << @intCast(ci))) == 0) continue;
            var used_by_other = false;
            for (self.outputs.items) |other| if (other != out and other.crtc_id == cr) {
                used_by_other = true;
                break;
            };
            if (used_by_other) continue;
            if (first_idx == null) first_idx = ci;
            if (cr == cur_crtc) {
                picked_idx = ci;
                break;
            }
            var gc: c.drm_mode_crtc = std.mem.zeroes(c.drm_mode_crtc);
            gc.crtc_id = cr;
            if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETCRTC, &gc) == .SUCCESS and gc.fb_id == 0 and idle_idx == null) idle_idx = ci;
        }
        const crtc_i = picked_idx orelse idle_idx orelse first_idx orelse return;
        out.crtc_id = crtcs[crtc_i];
        const crtc_bit: u32 = @as(u32, 1) << @intCast(crtc_i);
        var pres: c.drm_mode_get_plane_res = std.mem.zeroes(c.drm_mode_get_plane_res);
        if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETPLANERESOURCES, &pres) != .SUCCESS or pres.count_planes == 0) return;
        const pids = self.gpa.alloc(u32, pres.count_planes) catch return;
        defer self.gpa.free(pids);
        pres.plane_id_ptr = @intFromPtr(pids.ptr);
        if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETPLANERESOURCES, &pres) != .SUCCESS) return;
        var best_plane: u32 = 0;
        var best_rank: u8 = 99;
        for (pids[0..@min(pids.len, pres.count_planes)]) |pid| {
            var gp: c.drm_mode_get_plane = std.mem.zeroes(c.drm_mode_get_plane);
            gp.plane_id = pid;
            if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETPLANE, &gp) != .SUCCESS or (gp.possible_crtcs & crtc_bit) == 0 or gp.count_format_types == 0) continue;
            const fmts = self.gpa.alloc(u32, gp.count_format_types) catch continue;
            defer self.gpa.free(fmts);
            gp.format_type_ptr = @intFromPtr(fmts.ptr);
            if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETPLANE, &gp) != .SUCCESS) continue;
            var has_xr24 = false;
            for (fmts[0..@min(fmts.len, gp.count_format_types)]) |f| if (f == c.DRM_FORMAT_XRGB8888) {
                has_xr24 = true;
                break;
            };
            if (!has_xr24) continue;
            const ptype = self.readObjPropVal(pid, c.DRM_MODE_OBJECT_PLANE, "type") orelse 0;
            const rank: u8 = if (ptype == 1) 0 else if (ptype == 0) 1 else 99; // 1=Primary, 0=Overlay, 2=Cursor
            if (rank < best_rank) {
                best_rank = rank;
                best_plane = pid;
                if (rank == 0) break;
            }
        }
        out.plane_id = best_plane;
        if (out.plane_id != 0) self.populateProps(out);
    }
    fn populateProps(self: *DrmHost, out: *DrmOutput) void {
        out.props.conn_crtc = self.findObjPropId(out.conn_id, c.DRM_MODE_OBJECT_CONNECTOR, "CRTC_ID") orelse 0;
        out.props.crtc_mode = self.findObjPropId(out.crtc_id, c.DRM_MODE_OBJECT_CRTC, "MODE_ID") orelse 0;
        out.props.crtc_active = self.findObjPropId(out.crtc_id, c.DRM_MODE_OBJECT_CRTC, "ACTIVE") orelse 0;
        out.props.pl_fb = self.findObjPropId(out.plane_id, c.DRM_MODE_OBJECT_PLANE, "FB_ID") orelse 0;
        out.props.pl_crtc = self.findObjPropId(out.plane_id, c.DRM_MODE_OBJECT_PLANE, "CRTC_ID") orelse 0;
        out.props.pl_sx = self.findObjPropId(out.plane_id, c.DRM_MODE_OBJECT_PLANE, "SRC_X") orelse 0;
        out.props.pl_sy = self.findObjPropId(out.plane_id, c.DRM_MODE_OBJECT_PLANE, "SRC_Y") orelse 0;
        out.props.pl_sw = self.findObjPropId(out.plane_id, c.DRM_MODE_OBJECT_PLANE, "SRC_W") orelse 0;
        out.props.pl_sh = self.findObjPropId(out.plane_id, c.DRM_MODE_OBJECT_PLANE, "SRC_H") orelse 0;
        out.props.pl_cx = self.findObjPropId(out.plane_id, c.DRM_MODE_OBJECT_PLANE, "CRTC_X") orelse 0;
        out.props.pl_cy = self.findObjPropId(out.plane_id, c.DRM_MODE_OBJECT_PLANE, "CRTC_Y") orelse 0;
        out.props.pl_cw = self.findObjPropId(out.plane_id, c.DRM_MODE_OBJECT_PLANE, "CRTC_W") orelse 0;
        out.props.pl_ch = self.findObjPropId(out.plane_id, c.DRM_MODE_OBJECT_PLANE, "CRTC_H") orelse 0;
        out.props.pl_rotation = self.findObjPropId(out.plane_id, c.DRM_MODE_OBJECT_PLANE, "rotation") orelse 0;
        out.props.pl_alpha = self.findObjPropId(out.plane_id, c.DRM_MODE_OBJECT_PLANE, "alpha") orelse 0;
        out.props.pl_in_formats = self.findObjPropId(out.plane_id, c.DRM_MODE_OBJECT_PLANE, "IN_FORMATS") orelse 0;
        if (out.props.pl_rotation != 0) {
            out.props.rot_mask = self.readPropBitmask(out.props.pl_rotation);
        }
        if (out.props.pl_in_formats != 0) {
            self.loadInFormats(out);
        }
    }
    fn readPropBitmask(self: *DrmHost, prop_id: u32) u64 {
        var p: c.drm_mode_get_property = std.mem.zeroes(c.drm_mode_get_property);
        p.prop_id = prop_id;
        if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETPROPERTY, &p) != .SUCCESS or p.count_enum_blobs == 0) return 0;
        const enums = self.gpa.alloc(c.drm_mode_property_enum, p.count_enum_blobs) catch return 0;
        defer self.gpa.free(enums);
        p.enum_blob_ptr = @intFromPtr(enums.ptr);
        if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETPROPERTY, &p) != .SUCCESS) return 0;
        var mask: u64 = 0;
        for (enums[0..@min(enums.len, p.count_enum_blobs)]) |ev| {
            if (ev.value < 64) mask |= @as(u64, 1) << @intCast(ev.value);
        }
        return mask;
    }
    fn loadInFormats(self: *DrmHost, out: *DrmOutput) void {
        const blob_id = self.readObjPropVal(out.plane_id, c.DRM_MODE_OBJECT_PLANE, "IN_FORMATS") orelse return;
        if (blob_id == 0) return;
        var gb: c.drm_mode_get_blob = std.mem.zeroes(c.drm_mode_get_blob);
        gb.blob_id = @intCast(blob_id);
        if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETPROPBLOB, &gb) != .SUCCESS or gb.length == 0 or gb.length > 262_144) return;
        const data = self.gpa.alloc(u8, gb.length) catch return;
        defer self.gpa.free(data);
        gb.data = @intFromPtr(data.ptr);
        if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETPROPBLOB, &gb) != .SUCCESS) return;
        const pairs = parseInFormatsBlob(self.gpa, data) catch return;
        defer self.gpa.free(pairs);
        out.xrgb_cnt = 0;
        out.nv12_cnt = 0;
        for (pairs) |fm| {
            if (fm.modifier == vk_video.DRM_FORMAT_MOD_INVALID) continue;
            if (fm.fourcc == vk_video.DRM_FORMAT_XRGB8888 or fm.fourcc == vk_video.DRM_FORMAT_ARGB8888) {
                if (out.xrgb_cnt < out.xrgb_mods.len) {
                    var seen = false;
                    for (out.xrgb_mods[0..out.xrgb_cnt]) |m| if (m == fm.modifier) {
                        seen = true;
                        break;
                    };
                    if (!seen) {
                        out.xrgb_mods[out.xrgb_cnt] = fm.modifier;
                        out.xrgb_cnt += 1;
                    }
                }
            } else if (fm.fourcc == vk_video.DRM_FORMAT_NV12) {
                if (out.nv12_cnt < out.nv12_mods.len) {
                    var seen = false;
                    for (out.nv12_mods[0..out.nv12_cnt]) |m| if (m == fm.modifier) {
                        seen = true;
                        break;
                    };
                    if (!seen) {
                        out.nv12_mods[out.nv12_cnt] = fm.modifier;
                        out.nv12_cnt += 1;
                    }
                }
            }
        }
    }
    pub fn dmabufHints(self: *const DrmHost) vk_video.DmabufHints {
        var main_dev: u64 = 0;
        if (self.path_len > 0) {
            var pbuf: [80]u8 = undefined;
            if (std.fmt.bufPrintSentinel(&pbuf, "{s}", .{self.pathSlice()}, 0)) |pz| {
                var st: linux.Statx = undefined;
                if (linux.errno(linux.statx(linux.AT.FDCWD, pz.ptr, 0, .{ .INO = true }, &st)) == .SUCCESS) {
                    main_dev = vk_video.linuxMakedev(@intCast(st.rdev_major), @intCast(st.rdev_minor));
                }
            } else |_| {}
        }
        for (self.outputs.items) |o| {
            if (o.connected and (o.xrgb_cnt > 0 or o.nv12_cnt > 0)) {
                return .{
                    .main_dev = main_dev,
                    .xrgb_mods = o.xrgb_mods[0..o.xrgb_cnt],
                    .nv12_mods = o.nv12_mods[0..o.nv12_cnt],
                    .has_feedback = true,
                };
            }
        }
        return .{ .main_dev = main_dev };
    }
    fn findObjPropId(self: *DrmHost, obj_id: u32, obj_type: u32, want: []const u8) ?u32 {
        var gp: c.drm_mode_obj_get_properties = .{ .props_ptr = 0, .prop_values_ptr = 0, .count_props = 0, .obj_id = obj_id, .obj_type = obj_type };
        if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_OBJ_GETPROPERTIES, &gp) != .SUCCESS or gp.count_props == 0) return null;
        const ids = self.gpa.alloc(u32, gp.count_props) catch return null;
        defer self.gpa.free(ids);
        const vals = self.gpa.alloc(u64, gp.count_props) catch return null;
        defer self.gpa.free(vals);
        gp.props_ptr = @intFromPtr(ids.ptr);
        gp.prop_values_ptr = @intFromPtr(vals.ptr);
        if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_OBJ_GETPROPERTIES, &gp) != .SUCCESS) return null;
        for (ids[0..@min(ids.len, gp.count_props)]) |pid| {
            var p: c.drm_mode_get_property = std.mem.zeroes(c.drm_mode_get_property);
            p.prop_id = pid;
            if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETPROPERTY, &p) == .SUCCESS) {
                const nm = std.mem.sliceTo(&p.name, 0);
                if (std.mem.eql(u8, nm, want)) return pid;
            }
        }
        return null;
    }
    fn readObjPropVal(self: *DrmHost, obj_id: u32, obj_type: u32, want: []const u8) ?u64 {
        var gp: c.drm_mode_obj_get_properties = .{ .props_ptr = 0, .prop_values_ptr = 0, .count_props = 0, .obj_id = obj_id, .obj_type = obj_type };
        if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_OBJ_GETPROPERTIES, &gp) != .SUCCESS or gp.count_props == 0) return null;
        const ids = self.gpa.alloc(u32, gp.count_props) catch return null;
        defer self.gpa.free(ids);
        const vals = self.gpa.alloc(u64, gp.count_props) catch return null;
        defer self.gpa.free(vals);
        gp.props_ptr = @intFromPtr(ids.ptr);
        gp.prop_values_ptr = @intFromPtr(vals.ptr);
        if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_OBJ_GETPROPERTIES, &gp) != .SUCCESS) return null;
        for (ids[0..@min(ids.len, gp.count_props)], 0..) |pid, i| {
            var p: c.drm_mode_get_property = std.mem.zeroes(c.drm_mode_get_property);
            p.prop_id = pid;
            if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_GETPROPERTY, &p) == .SUCCESS and std.mem.eql(u8, std.mem.sliceTo(&p.name, 0), want))
                return vals[i];
        }
        return null;
    }
    fn acquireInitialMaster(self: *DrmHost) void {
        const e = drmIoctlNoArg(self.fd, c.DRM_IOCTL_SET_MASTER);
        if (e == .SUCCESS or e == .INVAL) {
            self.master.state = .yes;
            self.master.setAcquire("drmSetMaster 成功（显式取得；本进程可提交显示状态）");
        } else {
            self.master.state = .unknown;
            self.master.setAcquire(if (e == .ACCES) "drmSetMaster 返回 EACCES（待首帧提交确认）" else "drmSetMaster 未确认（待首帧提交确认）");
        }
        scanDeviceHolders(self.pathSlice(), &self.master);
        self.master.refreshRemedy();
    }
    /// Rate-limited (2s) self-heal for VT switch back or compositor exit.
    pub fn pollMasterRecovery(self: *DrmHost, now_ns: u64) bool {
        if (self.master.state == .yes) return false;
        if (self.master.last_heal_ns > 0 and now_ns -| self.master.last_heal_ns < 2 * std.time.ns_per_s) return false;
        self.master.last_heal_ns = now_ns;
        self.master.heal_attempts += 1;
        var zbuf: [4096]u8 = undefined;
        const z = core.pathguard.toZ(&zbuf, self.pathSlice()) catch {
            self.master.heal_failures += 1;
            return false;
        };
        const rc = linux.open(z.ptr, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
        if (linux.errno(rc) != .SUCCESS) {
            self.master.heal_failures += 1;
            return false;
        }
        const nfd: i32 = @intCast(rc);
        var cap_u: c.drm_set_client_cap = .{ .capability = c.DRM_CLIENT_CAP_UNIVERSAL_PLANES, .value = 1 };
        var cap_a: c.drm_set_client_cap = .{ .capability = c.DRM_CLIENT_CAP_ATOMIC, .value = 1 };
        if (drmIoctl(nfd, c.DRM_IOCTL_SET_CLIENT_CAP, &cap_u) != .SUCCESS or drmIoctl(nfd, c.DRM_IOCTL_SET_CLIENT_CAP, &cap_a) != .SUCCESS) {
            _ = linux.close(nfd);
            self.master.heal_failures += 1;
            return false;
        }
        const me = drmIoctlNoArg(nfd, c.DRM_IOCTL_SET_MASTER);
        const got = (me == .SUCCESS or me == .INVAL);
        scanDeviceHolders(self.pathSlice(), &self.master);
        if (!got) {
            _ = linux.close(nfd);
            self.master.state = if (me == .ACCES) .no else .unknown;
            self.master.setAcquire(if (me == .ACCES) "自愈重试：drmSetMaster 仍返回 EACCES" else "自愈重试：master 尚未确认");
            self.master.refreshRemedy();
            self.master.heal_failures += 1;
            return false;
        }
        for (self.outputs.items) |o| {
            o.pool.destroyAll(self.fd);
            if (o.mode_blob_id != 0) {
                var db: c.drm_mode_destroy_blob = .{ .blob_id = o.mode_blob_id };
                _ = drmIoctl(self.fd, c.DRM_IOCTL_MODE_DESTROYPROPBLOB, &db);
                o.mode_blob_id = 0;
            }
            o.committed_w = 0;
            o.committed_h = 0;
        }
        if (self.fd >= 0) _ = linux.close(self.fd);
        self.fd = nfd;
        self.master.state = .yes;
        self.master.setAcquire("DRM master 自愈成功（已重建句柄与扫描资源）");
        self.master.refreshRemedy();
        for (self.outputs.items) |o| if (o.connected and o.plane_id != 0) self.populateProps(o);
        return true;
    }
    fn ensureSlot(self: *DrmHost, s: *ScanoutSlot, w: u32, h: u32, fourcc: u32) !void {
        if (s.handle != 0 and s.fb_id != 0 and s.mapped != null and s.width == w and s.height == h and s.fourcc == fourcc) return;
        const st = s.state;
        ScanoutPool.destroySlot(self.fd, s);
        s.state = st;
        var cr: c.drm_mode_create_dumb = .{ .height = h, .width = w, .bpp = 32, .flags = 0, .handle = 0, .pitch = 0, .size = 0 };
        if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_CREATE_DUMB, &cr) != .SUCCESS) return error.DrmDumbCreateFail;
        s.handle = cr.handle;
        s.pitch = cr.pitch;
        s.size = cr.size;
        s.width = w;
        s.height = h;
        s.fourcc = fourcc;
        errdefer {
            ScanoutPool.destroySlot(self.fd, s);
            s.state = st;
        }
        var fb2: c.drm_mode_fb_cmd2 = std.mem.zeroes(c.drm_mode_fb_cmd2);
        fb2.width = w;
        fb2.height = h;
        fb2.pixel_format = fourcc;
        fb2.handles[0] = cr.handle;
        fb2.pitches[0] = cr.pitch;
        if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_ADDFB2, &fb2) != .SUCCESS) {
            var fb1: c.drm_mode_fb_cmd = .{ .fb_id = 0, .width = w, .height = h, .pitch = cr.pitch, .bpp = 32, .depth = 24, .handle = cr.handle };
            if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_ADDFB, &fb1) != .SUCCESS) return error.DrmAddFbFail;
            s.fb_id = fb1.fb_id;
        } else s.fb_id = fb2.fb_id;
        var mp: c.drm_mode_map_dumb = .{ .handle = cr.handle, .pad = 0, .offset = 0 };
        if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_MAP_DUMB, &mp) != .SUCCESS) return error.DrmMapDumbFail;
        const mrc = linux.mmap(null, @intCast(cr.size), .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, self.fd, @intCast(mp.offset));
        if (linux.errno(mrc) != .SUCCESS) return error.DrmMmapFail;
        s.mapped = @ptrFromInt(mrc);
    }
    /// Acquires a guaranteed FREE linear XRGB8888 scanout slot ready for pixel fill.
    pub fn beginXrgbFrame(self: *DrmHost, out: *DrmOutput, w: u32, h: u32) !struct { idx: usize, slot: *ScanoutSlot } {
        if (!out.connected or out.crtc_id == 0 or out.plane_id == 0 or out.active_mode == null) return error.OutputNotReady;
        const idx = out.pool.acquireFree() orelse {
            self.commit_stats.exhausted_drops += 1;
            return error.ScanoutPoolExhausted;
        };
        self.ensureSlot(&out.pool.slots[idx], w, h, c.DRM_FORMAT_XRGB8888) catch |err| {
            out.pool.onCommitFailure(idx);
            return err;
        };
        return .{ .idx = idx, .slot = &out.pool.slots[idx] };
    }
    /// Zero-copy DMA-BUF -> KMS scanout via PRIME_FD_TO_HANDLE + ADDFB2 + vblank-locked atomic flip.
    pub fn presentDmabuf(self: *DrmHost, out: *DrmOutput, dmabuf_fd: i32, w: u32, h: u32, stride: u32, fourcc: u32, modifier: u64) !void {
        if (!out.connected or out.crtc_id == 0 or out.plane_id == 0 or out.active_mode == null) return error.OutputNotReady;
        const idx = out.pool.acquireFree() orelse {
            self.commit_stats.exhausted_drops += 1;
            return error.ScanoutPoolExhausted;
        };
        const slot = &out.pool.slots[idx];
        ScanoutPool.destroySlot(self.fd, slot);
        slot.state = .writing;
        errdefer {
            ScanoutPool.destroySlot(self.fd, slot);
            slot.state = .free;
        }
        var ph: c.drm_prime_handle = .{ .handle = 0, .flags = 0, .fd = dmabuf_fd };
        if (drmIoctl(self.fd, c.DRM_IOCTL_PRIME_FD_TO_HANDLE, &ph) != .SUCCESS or ph.handle == 0) return error.PrimeImportFail;
        slot.is_prime = true;
        slot.handle = ph.handle;
        slot.width = w;
        slot.height = h;
        slot.pitch = stride;
        slot.fourcc = fourcc;
        var fb2: c.drm_mode_fb_cmd2 = std.mem.zeroes(c.drm_mode_fb_cmd2);
        fb2.width = w;
        fb2.height = h;
        fb2.pixel_format = fourcc;
        fb2.handles[0] = ph.handle;
        fb2.pitches[0] = stride;
        if (modifier != 0 and modifier != 0x00ff_ffff_ffff_ffff) {
            fb2.flags = c.DRM_MODE_FB_MODIFIERS;
            fb2.modifier[0] = modifier;
        }
        if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_ADDFB2, &fb2) != .SUCCESS) return error.DrmAddFbFail;
        slot.fb_id = fb2.fb_id;
        try self.commitFrame(out, idx);
    }
    /// Reads XRGB8888 pixels directly from a memfd into a FREE dumb-buffer slot via pread and executes a vblank-locked flip.
    pub fn presentShmFd(self: *DrmHost, out: *DrmOutput, shm_fd: i32, w: u32, h: u32, src_stride: u32) !void {
        const acq = try self.beginXrgbFrame(out, w, h);
        const dst = acq.slot.slice() orelse {
            out.pool.onCommitFailure(acq.idx);
            return error.NotMapped;
        };
        const row_b: usize = @as(usize, w) * 4;
        const preadRange = struct {
            fn f(fd: i32, target: []u8, off: u64) bool {
                var got: usize = 0;
                while (got < target.len) {
                    const n = linux.pread(fd, target[got..].ptr, target.len - got, @intCast(off + got));
                    const e = linux.errno(n);
                    if (e == .INTR) continue;
                    if (e != .SUCCESS or n == 0) return false;
                    got += n;
                }
                return true;
            }
        }.f;
        if (src_stride == acq.slot.pitch and dst.len >= row_b * h) {
            if (!preadRange(shm_fd, dst[0 .. row_b * h], 0)) {
                out.pool.onCommitFailure(acq.idx);
                return error.ShortRead;
            }
        } else {
            for (0..h) |y| {
                const so: u64 = @as(u64, y) * src_stride;
                const do: usize = y * acq.slot.pitch;
                if (do + row_b <= dst.len and !preadRange(shm_fd, dst[do .. do + row_b], so)) {
                    out.pool.onCommitFailure(acq.idx);
                    return error.ShortRead;
                }
            }
        }
        try self.commitFrame(out, acq.idx);
    }
    pub fn presentBlack(self: *DrmHost, out: *DrmOutput) void {
        const acq = self.beginXrgbFrame(out, 64, 64) catch return;
        if (acq.slot.slice()) |dst| @memset(dst, 0);
        self.commitFrame(out, acq.idx) catch {};
    }
    /// Vblank-locked Atomic KMS commit (never ASYNC, 1-frame lagged slot retirement).
    pub fn commitFrame(self: *DrmHost, out: *DrmOutput, slot_idx: usize) !void {
        const slot = &out.pool.slots[slot_idx];
        slot.state = .ready;
        const mode = out.active_mode orelse {
            out.pool.onCommitFailure(slot_idx);
            return error.NoMode;
        };
        const mw: u32 = mode.hdisplay;
        const mh: u32 = mode.vdisplay;
        const mode_changed = (out.committed_w != mw or out.committed_h != mh or out.mode_blob_id == 0);
        if (mode_changed) {
            if (out.mode_blob_id != 0) {
                var db: c.drm_mode_destroy_blob = .{ .blob_id = out.mode_blob_id };
                _ = drmIoctl(self.fd, c.DRM_IOCTL_MODE_DESTROYPROPBLOB, &db);
                out.mode_blob_id = 0;
            }
            var cb: c.drm_mode_create_blob = .{ .data = @intFromPtr(&mode), .length = @sizeOf(c.drm_mode_modeinfo), .blob_id = 0 };
            if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_CREATEPROPBLOB, &cb) != .SUCCESS) {
                out.pool.onCommitFailure(slot_idx);
                self.commit_stats.failed += 1;
                return error.DrmModeBlobFail;
            }
            out.mode_blob_id = cb.blob_id;
        }
        const rot_bit: u64 = switch (out.transform.rotation) {
            .r0 => 1 << 0,
            .r90 => 1 << 1,
            .r180 => 1 << 2,
            .r270 => 1 << 3,
        };
        const use_rot = out.props.pl_rotation != 0 and (out.props.rot_mask & rot_bit) != 0;
        const rot_swap = use_rot and (out.transform.rotation == .r90 or out.transform.rotation == .r270);
        const eff_w = if (rot_swap) slot.height else slot.width;
        const eff_h = if (rot_swap) slot.width else slot.height;
        const pr = computePlaneRects(eff_w, eff_h, mw, mh, out.transform);
        var objs = [_]u32{ out.conn_id, out.crtc_id, out.plane_id };
        var pl_cnt: u32 = 10;
        var pids: [15]u32 = @splat(0);
        var pvals: [15]u64 = @splat(0);
        const base_pids = [_]u32{
            out.props.conn_crtc, out.props.crtc_mode, out.props.crtc_active,
            out.props.pl_fb,     out.props.pl_crtc,   out.props.pl_sx,
            out.props.pl_sy,     out.props.pl_sw,     out.props.pl_sh,
            out.props.pl_cx,     out.props.pl_cy,     out.props.pl_cw,
            out.props.pl_ch,
        };
        const base_pvals = [_]u64{
            out.crtc_id,                  out.mode_blob_id,             1,
            slot.fb_id,                   out.crtc_id,                  pr.src_x,
            pr.src_y,                     pr.src_w,                     pr.src_h,
            @bitCast(@as(i64, pr.dst_x)), @bitCast(@as(i64, pr.dst_y)), pr.dst_w,
            pr.dst_h,
        };
        for (base_pids, base_pvals, 0..) |pid, pv, bi| {
            pids[bi] = pid;
            pvals[bi] = pv;
        }
        var p_idx: usize = base_pids.len;
        if (use_rot) {
            pids[p_idx] = out.props.pl_rotation;
            pvals[p_idx] = rot_bit;
            p_idx += 1;
            pl_cnt += 1;
        }
        if (out.props.pl_alpha != 0) {
            const b_clamped = std.math.clamp(out.transform.brightness, 0.1, 1.0);
            pids[p_idx] = out.props.pl_alpha;
            pvals[p_idx] = @intFromFloat(@round(b_clamped * 65535.0));
            p_idx += 1;
            pl_cnt += 1;
        }
        var cnts = [_]u32{ 1, 2, pl_cnt };
        var req: c.drm_mode_atomic = .{
            .flags = if (mode_changed) c.DRM_MODE_ATOMIC_ALLOW_MODESET else 0,
            .count_objs = objs.len,
            .objs_ptr = @intFromPtr(&objs),
            .count_props_ptr = @intFromPtr(&cnts),
            .props_ptr = @intFromPtr(&pids),
            .prop_values_ptr = @intFromPtr(&pvals),
            .reserved = 0,
            .user_data = 0,
        };
        var e = if (out.props.ready()) drmIoctl(self.fd, c.DRM_IOCTL_MODE_ATOMIC, &req) else linux.E.INVAL;
        if (e == .BUSY) {
            self.commit_stats.retried_after_busy += 1;
            const ts: linux.timespec = .{ .sec = 0, .nsec = 2_000_000 };
            _ = linux.nanosleep(&ts, null);
            e = drmIoctl(self.fd, c.DRM_IOCTL_MODE_ATOMIC, &req);
        }
        if (e == .SUCCESS) {
            self.master.state = .yes;
            self.master.refreshRemedy();
            out.committed_w = mw;
            out.committed_h = mh;
            out.pool.onCommitSuccess(slot_idx);
            self.commit_stats.commit_ok += 1;
            return;
        }
        if (e == .ACCES) {
            out.pool.onCommitFailure(slot_idx);
            self.commit_stats.failed += 1;
            self.master.state = .no;
            self.master.setAcquire("原子提交返回 EACCES（未持有 DRM master）");
            scanDeviceHolders(self.pathSlice(), &self.master);
            self.master.refreshRemedy();
            return error.MasterUnavailable;
        }
        // Tear-free legacy fallback: vblank-locked PAGE_FLIP + FLIP_COMPLETE wait on frame updates; SETCRTC only on modeset.
        var leg_ok = false;
        if (!mode_changed) {
            var pf: c.drm_mode_crtc_page_flip = .{ .crtc_id = out.crtc_id, .fb_id = slot.fb_id, .flags = c.DRM_MODE_PAGE_FLIP_EVENT, .reserved = 0, .user_data = slot_idx };
            if (drmIoctl(self.fd, c.DRM_IOCTL_MODE_PAGE_FLIP, &pf) == .SUCCESS) {
                waitFlipComplete(self.fd);
                leg_ok = true;
            }
        }
        if (!leg_ok) {
            var cid = out.conn_id;
            var sc: c.drm_mode_crtc = std.mem.zeroes(c.drm_mode_crtc);
            sc.set_connectors_ptr = @intFromPtr(&cid);
            sc.count_connectors = 1;
            sc.crtc_id = out.crtc_id;
            sc.fb_id = slot.fb_id;
            sc.mode_valid = 1;
            sc.mode = mode;
            const se = drmIoctl(self.fd, c.DRM_IOCTL_MODE_SETCRTC, &sc);
            if (se == .SUCCESS) leg_ok = true else if (se == .ACCES) {
                out.pool.onCommitFailure(slot_idx);
                self.commit_stats.failed += 1;
                self.master.state = .no;
                scanDeviceHolders(self.pathSlice(), &self.master);
                self.master.refreshRemedy();
                return error.MasterUnavailable;
            }
        }
        if (leg_ok) {
            self.master.state = .yes;
            self.master.refreshRemedy();
            out.committed_w = mw;
            out.committed_h = mh;
            out.pool.onCommitSuccess(slot_idx);
            self.commit_stats.legacy_fallback += 1;
            return;
        }
        out.pool.onCommitFailure(slot_idx);
        self.commit_stats.failed += 1;
        return error.DrmCommitFailed;
    }
    pub fn findOutput(self: *DrmHost, name: ?[]const u8) ?*DrmOutput {
        if (name) |want| {
            for (self.outputs.items) |o| if (std.mem.eql(u8, o.nameSlice(), want)) return o;
            return null;
        }
        for (self.outputs.items) |o| if (o.connected and o.modes.items.len > 0) return o;
        return if (self.outputs.items.len > 0) self.outputs.items[0] else null;
    }
    pub fn deinit(self: *DrmHost) void {
        for (self.outputs.items) |o| {
            if (self.fd >= 0 and o.crtc_id != 0 and o.committed_w > 0) {
                var sc: c.drm_mode_crtc = std.mem.zeroes(c.drm_mode_crtc);
                sc.crtc_id = o.crtc_id;
                _ = drmIoctl(self.fd, c.DRM_IOCTL_MODE_SETCRTC, &sc);
            }
            o.pool.destroyAll(self.fd);
            if (self.fd >= 0 and o.mode_blob_id != 0) {
                var db: c.drm_mode_destroy_blob = .{ .blob_id = o.mode_blob_id };
                _ = drmIoctl(self.fd, c.DRM_IOCTL_MODE_DESTROYPROPBLOB, &db);
            }
            o.modes.deinit(self.gpa);
            self.gpa.destroy(o);
        }
        self.outputs.deinit(self.gpa);
        if (self.fd >= 0) {
            _ = linux.close(self.fd);
            self.fd = -1;
        }
        self.gpa.destroy(self);
    }
};
fn waitFlipComplete(fd: i32) void {
    var pfd = [1]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    if (linux.errno(linux.poll(&pfd, 1, 100)) != .SUCCESS) return;
    var buf: [256]u8 = undefined;
    _ = linux.read(fd, &buf, buf.len);
}
fn drmIoctl(fd: i32, req: c_ulong, arg: anytype) linux.E {
    while (true) {
        const e = linux.errno(linux.ioctl(fd, @intCast(req), @intFromPtr(arg)));
        if (e != .INTR) return e;
    }
}
fn drmIoctlNoArg(fd: i32, req: c_ulong) linux.E {
    while (true) {
        const e = linux.errno(linux.ioctl(fd, @intCast(req), 0));
        if (e != .INTR) return e;
    }
}
pub const CardList = struct {
    paths: [16][32]u8 = @splat(@splat(0)),
    lens: [16]usize = @splat(0),
    cnt: usize = 0,
    pub fn slice(self: *const CardList, i: usize) []const u8 {
        return self.paths[i][0..self.lens[i]];
    }
};
pub fn discoverCards() CardList {
    var out: CardList = .{};
    const dp = opendir("/dev/dri") orelse return out;
    defer _ = closedir(dp);
    while (readdir(dp)) |ent| {
        if (out.cnt >= out.paths.len) break;
        const nm = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
        if (!std.mem.startsWith(u8, nm, "card") or nm.len <= 4) continue;
        var ok = true;
        for (nm[4..]) |ch| if (ch < '0' or ch > '9') {
            ok = false;
            break;
        };
        if (ok) {
            const s = std.fmt.bufPrint(&out.paths[out.cnt], "/dev/dri/{s}", .{nm}) catch continue;
            out.lens[out.cnt] = s.len;
            out.cnt += 1;
        }
    }
    var i: usize = 1;
    while (i < out.cnt) : (i += 1) {
        var j = i;
        while (j > 0 and std.mem.lessThan(u8, out.slice(j), out.slice(j - 1))) : (j -= 1) {
            std.mem.swap([32]u8, &out.paths[j], &out.paths[j - 1]);
            std.mem.swap(usize, &out.lens[j], &out.lens[j - 1]);
        }
    }
    return out;
}
fn scanDeviceHolders(dev_path: []const u8, st: *MasterStatus) void {
    st.holder_cnt = 0;
    if (dev_path.len == 0) return;
    const self_pid = linux.getpid();
    const dp = opendir("/proc") orelse return;
    defer _ = closedir(dp);
    var fdir_buf: [64]u8 = undefined;
    var fpath_buf: [96]u8 = undefined;
    var link_buf: [128]u8 = undefined;
    var cbuf: [64]u8 = undefined;
    while (readdir(dp)) |ent| {
        if (st.holder_cnt >= st.holders.len) break;
        const pstr = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
        if (pstr.len == 0 or pstr[0] < '0' or pstr[0] > '9') continue;
        const pid = std.fmt.parseInt(i32, pstr, 10) catch continue;
        if (pid == self_pid) continue;
        const fd_dir = std.fmt.bufPrintSentinel(&fdir_buf, "/proc/{d}/fd", .{pid}, 0) catch continue;
        const fdp = opendir(fd_dir.ptr) orelse continue;
        defer _ = closedir(fdp);
        var hit = false;
        while (readdir(fdp)) |fent| {
            const fnm = std.mem.span(@as([*:0]const u8, @ptrCast(&fent.d_name[0])));
            if (fnm.len == 0 or fnm[0] == '.') continue;
            const fp = std.fmt.bufPrintSentinel(&fpath_buf, "/proc/{d}/fd/{s}", .{ pid, fnm }, 0) catch continue;
            const rn = linux.readlink(fp.ptr, &link_buf, link_buf.len);
            if (linux.errno(rn) == .SUCCESS and std.mem.eql(u8, link_buf[0..rn], dev_path)) {
                hit = true;
                break;
            }
        }
        if (!hit) continue;
        const cp = std.fmt.bufPrintSentinel(&fpath_buf, "/proc/{d}/comm", .{pid}, 0) catch continue;
        var comm: []const u8 = "unknown";
        const cf = linux.open(cp.ptr, .{ .CLOEXEC = true }, 0);
        if (linux.errno(cf) == .SUCCESS) {
            defer _ = linux.close(@intCast(cf));
            const cn = linux.read(@intCast(cf), &cbuf, cbuf.len);
            if (linux.errno(cn) == .SUCCESS and cn > 0) comm = std.mem.trim(u8, cbuf[0..cn], " \t\r\n");
        }
        const fmt = std.fmt.bufPrint(&st.holders[st.holder_cnt], "PID {d} ({s})", .{ pid, comm }) catch continue;
        st.holder_lens[st.holder_cnt] = fmt.len;
        st.holder_cnt += 1;
    }
}
fn connectorTypeName(t: u32) []const u8 {
    return switch (t) {
        c.DRM_MODE_CONNECTOR_VGA => "VGA",
        c.DRM_MODE_CONNECTOR_DVII => "DVI-I",
        c.DRM_MODE_CONNECTOR_DVID => "DVI-D",
        c.DRM_MODE_CONNECTOR_DVIA => "DVI-A",
        c.DRM_MODE_CONNECTOR_Composite => "Composite",
        c.DRM_MODE_CONNECTOR_SVIDEO => "SVIDEO",
        c.DRM_MODE_CONNECTOR_LVDS => "LVDS",
        c.DRM_MODE_CONNECTOR_Component => "Component",
        c.DRM_MODE_CONNECTOR_9PinDIN => "DIN",
        c.DRM_MODE_CONNECTOR_DisplayPort => "DP",
        c.DRM_MODE_CONNECTOR_HDMIA => "HDMI-A",
        c.DRM_MODE_CONNECTOR_HDMIB => "HDMI-B",
        c.DRM_MODE_CONNECTOR_TV => "TV",
        c.DRM_MODE_CONNECTOR_eDP => "eDP",
        c.DRM_MODE_CONNECTOR_VIRTUAL => "Virtual",
        c.DRM_MODE_CONNECTOR_DSI => "DSI",
        c.DRM_MODE_CONNECTOR_DPI => "DPI",
        c.DRM_MODE_CONNECTOR_WRITEBACK => "Writeback",
        c.DRM_MODE_CONNECTOR_SPI => "SPI",
        c.DRM_MODE_CONNECTOR_USB => "USB",
        else => "Unknown",
    };
}
test "drm scanout pool 3-slot 1-frame lagged reclaim never overwrites scanning buffer" {
    var pool: ScanoutPool = .{};
    const s0 = pool.acquireFree().?;
    try std.testing.expectEqual(@as(usize, 0), s0);
    pool.slots[s0].state = .ready;
    pool.onCommitSuccess(s0);
    try std.testing.expectEqual(SlotState.scanning, pool.slots[0].state);
    const s1 = pool.acquireFree().?;
    try std.testing.expectEqual(@as(usize, 1), s1);
    pool.slots[s1].state = .ready;
    pool.onCommitSuccess(s1);
    try std.testing.expectEqual(SlotState.retired, pool.slots[0].state);
    try std.testing.expectEqual(SlotState.scanning, pool.slots[1].state);
    const s2 = pool.acquireFree().?;
    try std.testing.expectEqual(@as(usize, 2), s2);
    // While s2 is writing, 0 is retired and 1 is scanning -> pool must refuse 4th concurrent acquire!
    try std.testing.expect(pool.acquireFree() == null);
    pool.slots[s2].state = .ready;
    pool.onCommitSuccess(s2);
    // Only AFTER s2 commits does s0 finally become free (2 full vblanks past scanout)!
    try std.testing.expectEqual(SlotState.free, pool.slots[0].state);
    try std.testing.expectEqual(SlotState.retired, pool.slots[1].state);
    try std.testing.expectEqual(SlotState.scanning, pool.slots[2].state);
}
test "drm mode spec, plane rects, and IN_FORMATS v1 parser" {
    const ms = ModeSpec.parse("3840x2160@159.975");
    try std.testing.expectEqual(@as(u32, 3840), ms.manual.width);
    try std.testing.expectEqual(@as(u32, 159975), ms.manual.refresh_mhz.?);
    const pr = computePlaneRects(1920, 1080, 3840, 2160, .{ .fit = .cover, .zoom = 1.0 });
    try std.testing.expectEqual(@as(u32, 1920 * 65536), pr.src_w);
    try std.testing.expectEqual(@as(u32, 3840), pr.dst_w);
    var blob: [24 + 8 + 24]u8 = @splat(0);
    const hdr: c.drm_format_modifier_blob = .{ .version = 1, .flags = 0, .count_formats = 2, .formats_offset = 24, .count_modifiers = 1, .modifiers_offset = 32 };
    @memcpy(blob[0..24], std.mem.asBytes(&hdr));
    std.mem.writeInt(u32, blob[24..28], c.DRM_FORMAT_XRGB8888, .little);
    std.mem.writeInt(u32, blob[28..32], c.DRM_FORMAT_NV12, .little);
    const mod: c.drm_format_modifier = .{ .formats = 0b11, .offset = 0, .pad = 0, .modifier = 0 };
    @memcpy(blob[32..56], std.mem.asBytes(&mod));
    const pairs = try parseInFormatsBlob(std.testing.allocator, &blob);
    defer std.testing.allocator.free(pairs);
    try std.testing.expectEqual(@as(usize, 2), pairs.len);
    try std.testing.expectEqual(@as(u32, c.DRM_FORMAT_XRGB8888), pairs[0].fourcc);
    try std.testing.expectEqual(@as(u32, c.DRM_FORMAT_NV12), pairs[1].fourcc);
}
