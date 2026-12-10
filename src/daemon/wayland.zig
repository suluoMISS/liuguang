// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const core = @import("core");
const cfg = core.config;
const vaapi = @import("vaapi.zig");
const vk_video = @import("vk_video.zig");
const media = @import("media.zig");
const policy = @import("policy.zig");
pub const OutputTransform = cfg.OutputTransform;
const BufferRelease = struct {
    gpa: std.mem.Allocator,
    host: *WaylandHost,
    buf: ?*c.wl_buffer = null,
    av_frame: ?*c.AVFrame = null,
    shm_pool: ?*c.wl_shm_pool = null,
    shm_fd: i32 = -1,
    active: bool = true,
    prev: ?*BufferRelease = null,
    next: ?*BufferRelease = null,
};
const AppliedGeom = struct {
    sub_s: *c.wl_surface,
    wl_tr: i32,
    dst_x: i32,
    dst_y: i32,
    dst_w: i32,
    dst_h: i32,
    src_x: c.wl_fixed_t,
    src_y: c.wl_fixed_t,
    src_w: c.wl_fixed_t,
    src_h: c.wl_fixed_t,
    alpha_u32: u32,
};
pub const WlOutput = struct {
    wl_global_name: u32 = 0,
    wl_output: *c.wl_output,
    name: [64]u8 = @splat(0),
    name_len: usize = 0,
    phys_w: i32 = 1920,
    phys_h: i32 = 1080,
    refresh_mhz: i32 = 60000,
    logical_w: i32 = 1920,
    logical_h: i32 = 1080,
    scale_120: u32 = 120,
    configured: bool = false,
    external: bool = false,
    dpms_on: bool = true,
    parent_surface: ?*c.wl_surface = null,
    parent_viewport: ?*c.wp_viewport = null,
    layer_surface: ?*c.zwlr_layer_surface_v1 = null,
    frac_scale: ?*c.wp_fractional_scale_v1 = null,
    output_power: ?*c.zwlr_output_power_v1 = null,
    sub_surface: ?*c.wl_surface = null,
    sub_obj: ?*c.wl_subsurface = null,
    sub_viewport: ?*c.wp_viewport = null,
    sub_alpha: ?*c.wp_alpha_modifier_surface_v1 = null,
    prev_surface: ?*c.wl_surface = null,
    prev_obj: ?*c.wl_subsurface = null,
    prev_viewport: ?*c.wp_viewport = null,
    prev_alpha: ?*c.wp_alpha_modifier_surface_v1 = null,
    input_surface: ?*c.wl_surface = null,
    input_layer_surface: ?*c.zwlr_layer_surface_v1 = null,
    input_buffer: ?*c.wl_buffer = null,
    input_pool: ?*c.wl_shm_pool = null,
    input_fd: i32 = -1,
    input_buf_w: u32 = 0,
    input_buf_h: u32 = 0,
    parent: *WaylandHost = undefined,
    src_w: u32 = 0,
    src_h: u32 = 0,
    buf_w: u32 = 0,
    buf_h: u32 = 0,
    transform: OutputTransform = .{},
    transition_alpha: f64 = 1.0,
    transition_effect: []const u8 = "fade",
    transition_dir: []const u8 = "left",
    has_prev: bool = false,
    vk_bufs: [vk_video.EXPORT_SLOTS]?*c.wl_buffer = @splat(null),
    vk_fds: [vk_video.EXPORT_SLOTS]i32 = @splat(-1),
    vk_busy: [vk_video.EXPORT_SLOTS]bool = @splat(false),
    vk_w: u32 = 0,
    vk_h: u32 = 0,
    parent_committed_w: i32 = 0,
    parent_committed_h: i32 = 0,
    applied_geom: ?AppliedGeom = null,
    frame_cb: ?*c.wl_callback = null,
    frame_armed_ns: u64 = 0,
    pub fn isFrameThrottled(self: *WlOutput, now_ns: u64) bool {
        if (self.frame_cb == null) return false;
        if (now_ns -| self.frame_armed_ns >= 250 * std.time.ns_per_ms) {
            c.wl_callback_destroy(self.frame_cb.?);
            self.frame_cb = null;
            return false;
        }
        return true;
    }
    pub fn armFrameCallback(self: *WlOutput, now_ns: u64) void {
        if (self.frame_cb != null) return;
        const sub_s = self.sub_surface orelse return;
        self.frame_cb = c.wl_surface_frame(sub_s);
        if (self.frame_cb) |cb| {
            _ = c.wl_callback_add_listener(cb, &out_frame_listener, self);
            self.frame_armed_ns = now_ns;
        }
    }
    pub fn busyMask(self: *const WlOutput) u8 {
        var m: u8 = 0;
        for (0..vk_video.EXPORT_SLOTS) |i| if (self.vk_busy[i]) {
            m |= @as(u8, 1) << @intCast(i);
        };
        return m;
    }
    pub fn nameSlice(self: *const WlOutput) []const u8 {
        return self.name[0..self.name_len];
    }
    pub fn modeString(self: *const WlOutput, buf: []u8) []const u8 {
        const hz: f64 = @as(f64, @floatFromInt(self.refresh_mhz)) / 1000.0;
        return std.fmt.bufPrint(buf, "{d}x{d}@{d:.3}", .{ self.phys_w, self.phys_h, hz }) catch "preferred";
    }
};
pub const PointerCallback = *const fn (ctx: ?*anyopaque, out: *WlOutput, kind: u8, x: f64, y: f64, button: u32, time_ms: u32, dx: f64, dy: f64) callconv(.c) void;

pub const WaylandHost = struct {
    gpa: std.mem.Allocator,
    display: *c.wl_display,
    registry: *c.wl_registry,
    compositor: ?*c.wl_compositor = null,
    subcompositor: ?*c.wl_subcompositor = null,
    shm: ?*c.wl_shm = null,
    layer_shell: ?*c.zwlr_layer_shell_v1 = null,
    layer_shell_ver: u32 = 0,
    layer: u32 = c.ZWLR_LAYER_SHELL_V1_LAYER_BOTTOM,
    namespace_buf: [64]u8 = @splat(0),
    namespace_len: usize = 0,
    dmabuf: ?*c.zwp_linux_dmabuf_v1 = null,
    viewporter: ?*c.wp_viewporter = null,
    fractional_mgr: ?*c.wp_fractional_scale_manager_v1 = null,
    single_pixel_mgr: ?*c.wp_single_pixel_buffer_manager_v1 = null,
    alpha_mgr: ?*c.wp_alpha_modifier_v1 = null,
    toplevel_mgr: ?*c.zwlr_foreign_toplevel_manager_v1 = null,
    power_mgr: ?*c.zwlr_output_power_manager_v1 = null,
    black_buf: ?*c.wl_buffer = null,
    black_pool: ?*c.wl_shm_pool = null,
    black_fd: i32 = -1,
    outputs: std.ArrayList(*WlOutput) = .empty,
    toplevels: std.ArrayList(*ToplevelTrack) = .empty,
    fullscreen_count: u32 = 0,
    maximized_count: u32 = 0,
    any_dpms_off: bool = false,
    outputs_dirty: bool = false,
    vsync_enabled: bool = true,
    active_releases: ?*BufferRelease = null,
    dmabuf_releases_pending: u32 = 0,
    dmabuf_fb: ?*c.zwp_linux_dmabuf_feedback_v1 = null,
    dmabuf_fb_pending_reset: bool = false,
    dmabuf_main_dev: u64 = 0,
    dmabuf_tranche_dev: u64 = 0,
    dmabuf_tbl_ptr: ?[*]align(4096) const u8 = null,
    dmabuf_tbl_sz: usize = 0,
    dmabuf_xrgb_mods: [64]u64 = @splat(0),
    dmabuf_xrgb_cnt: usize = 0,
    dmabuf_nv12_mods: [64]u64 = @splat(0),
    dmabuf_nv12_cnt: usize = 0,
    dmabuf_warned_reject: bool = false,
    seat: ?*c.wl_seat = null,
    seat_global_name: u32 = 0,
    seat_version: u32 = 0,
    pointer: ?*c.wl_pointer = null,
    ptr_surface: ?*c.wl_surface = null,
    ptr_x: f64 = 0,
    ptr_y: f64 = 0,
    pointer_cb: ?PointerCallback = null,
    pointer_ctx: ?*anyopaque = null,
    pub fn dmabufHints(self: *const WaylandHost) vk_video.DmabufHints {
        return .{
            .main_dev = self.dmabuf_main_dev,
            .xrgb_mods = self.dmabuf_xrgb_mods[0..self.dmabuf_xrgb_cnt],
            .nv12_mods = self.dmabuf_nv12_mods[0..self.dmabuf_nv12_cnt],
            .has_feedback = (self.dmabuf_xrgb_cnt > 0 or self.dmabuf_nv12_cnt > 0),
        };
    }
    pub fn supportsDmabufDesc(self: *const WaylandHost, desc: *const vaapi.VaDrmPrimeDescriptor) bool {
        const drm_fmt = if (desc.num_layers == 1 and desc.layers[0].drm_format != 0) desc.layers[0].drm_format else desc.fourcc;
        const hints = self.dmabufHints();
        if (!hints.has_feedback) return true;
        const nlayers = @min(desc.num_layers, 4);
        if (nlayers == 0) return false;
        var checked: u32 = 0;
        for (0..nlayers) |li| {
            const layer = desc.layers[li];
            const nplanes = @min(layer.num_planes, 4);
            for (0..nplanes) |pi| {
                const oi = layer.object_index[pi];
                if (oi >= desc.num_objects or oi >= 4) return false;
                if (!hints.supportsFmtMod(drm_fmt, desc.objects[oi].drm_format_modifier)) return false;
                checked += 1;
            }
        }
        return checked > 0;
    }
    fn connectDisplay() ?*c.wl_display {
        if (c.wl_display_connect(null)) |d| return d;
        var sbuf: [64]u8 = undefined;
        if (core.proc.discoverWaylandSocketBuf(&sbuf)) |sock| {
            return c.wl_display_connect(sock.ptr);
        }
        return null;
    }
    pub fn parseLayer(name: []const u8) u32 {
        return if (std.ascii.eqlIgnoreCase(name, "background")) c.ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND else c.ZWLR_LAYER_SHELL_V1_LAYER_BOTTOM;
    }
    fn namespaceZ(self: *const WaylandHost) [*:0]const u8 {
        return if (self.namespace_len > 0) @ptrCast(self.namespace_buf[0..self.namespace_len :0].ptr) else "liuguang";
    }
    pub fn init(gpa: std.mem.Allocator) !*WaylandHost {
        return initWith(gpa, "bottom", "liuguang");
    }
    pub fn initWith(gpa: std.mem.Allocator, layer_name: []const u8, namespace: []const u8) !*WaylandHost {
        const dpy = connectDisplay() orelse return error.WaylandConnect;
        errdefer c.wl_display_disconnect(dpy);
        const reg = c.wl_display_get_registry(dpy) orelse return error.WaylandRegistry;
        const self = try gpa.create(WaylandHost);
        self.* = .{ .gpa = gpa, .display = dpy, .registry = reg, .layer = parseLayer(layer_name) };
        self.namespace_len = core.pathguard.copyToBuf(&self.namespace_buf, namespace);
        _ = c.wl_registry_add_listener(reg, &registry_listener, self);
        _ = c.wl_display_roundtrip(dpy);
        _ = c.wl_display_roundtrip(dpy);
        self.initBlackBuffer();
        for (self.outputs.items) |out| self.setupOutputSurface(out);
        _ = c.wl_display_roundtrip(dpy);
        _ = c.wl_display_roundtrip(dpy);
        return self;
    }
    pub fn setLayer(self: *WaylandHost, layer_name: []const u8) void {
        const next = parseLayer(layer_name);
        if (next == self.layer) return;
        self.layer = next;
        for (self.outputs.items) |out| {
            const ps = out.parent_surface orelse continue;
            if (self.layer_shell_ver >= 2 and out.layer_surface != null) {
                c.zwlr_layer_surface_v1_set_layer(out.layer_surface.?, next);
                c.wl_surface_commit(ps);
                if (out.input_layer_surface) |ils| {
                    c.zwlr_layer_surface_v1_set_layer(ils, next);
                    if (out.input_surface) |isurf| c.wl_surface_commit(isurf);
                }
            } else if (self.layer_shell) |ls| {
                if (out.layer_surface) |old| c.zwlr_layer_surface_v1_destroy(old);
                out.layer_surface = null;
                self.destroyInputSurface(out);
                self.attachLayerSurface(out, ls, ps);
                c.wl_surface_attach(ps, null, 0, 0);
                c.wl_surface_commit(ps);
                self.attachInputSurface(out);
            }
            if (next == c.ZWLR_LAYER_SHELL_V1_LAYER_TOP or next == c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY) self.destroyInputSurface(out);
        }
        self.flush();
    }
    fn destroyOutput(self: *WaylandHost, out: *WlOutput) void {
        self.destroyInputSurface(out);
        if (out.frame_cb) |cb| {
            c.wl_callback_destroy(cb);
            out.frame_cb = null;
        }
        for (self.toplevels.items) |tr| tr.removeOutput(out.wl_output);
        self.clearPersistentBuffers(out);
        if (out.prev_alpha) |p| c.wp_alpha_modifier_surface_v1_destroy(p);
        if (out.prev_viewport) |p| c.wp_viewport_destroy(p);
        if (out.prev_obj) |p| c.wl_subsurface_destroy(p);
        if (out.prev_surface) |p| c.wl_surface_destroy(p);
        if (out.sub_alpha) |p| c.wp_alpha_modifier_surface_v1_destroy(p);
        if (out.sub_viewport) |p| c.wp_viewport_destroy(p);
        if (out.sub_obj) |p| c.wl_subsurface_destroy(p);
        if (out.sub_surface) |p| c.wl_surface_destroy(p);
        if (out.output_power) |p| c.zwlr_output_power_v1_destroy(p);
        if (out.frac_scale) |p| c.wp_fractional_scale_v1_destroy(p);
        if (out.layer_surface) |p| c.zwlr_layer_surface_v1_destroy(p);
        if (out.parent_viewport) |p| c.wp_viewport_destroy(p);
        if (out.parent_surface) |p| c.wl_surface_destroy(p);
        c.wl_output_destroy(out.wl_output);
        self.gpa.destroy(out);
    }
    fn linkRelease(self: *WaylandHost, rel: *BufferRelease) void {
        rel.prev = null;
        rel.next = self.active_releases;
        if (self.active_releases) |head| head.prev = rel;
        self.active_releases = rel;
    }
    fn unlinkRelease(self: *WaylandHost, rel: *BufferRelease) void {
        if (rel.prev) |p| p.next = rel.next else if (self.active_releases == rel) self.active_releases = rel.next;
        if (rel.next) |n| n.prev = rel.prev;
        rel.prev = null;
        rel.next = null;
    }
    pub fn deinit(self: *WaylandHost) void {
        while (self.active_releases) |rel| {
            self.unlinkRelease(rel);
            if (rel.buf) |b| c.wl_buffer_destroy(b);
            if (rel.av_frame) |f| {
                self.dmabuf_releases_pending -|= 1;
                media.freeAvFrame(f);
            }
            if (rel.shm_pool) |p| c.wl_shm_pool_destroy(p);
            if (rel.shm_fd >= 0) _ = linux.close(rel.shm_fd);
            rel.gpa.destroy(rel);
        }
        for (self.outputs.items) |out| self.destroyOutput(out);
        self.outputs.deinit(self.gpa);
        self.outputs = .empty;
        for (self.toplevels.items) |tr| {
            if (tr.handle) |h| c.zwlr_foreign_toplevel_handle_v1_destroy(h);
            self.gpa.destroy(tr);
        }
        self.toplevels.deinit(self.gpa);
        self.toplevels = .empty;
        if (self.black_buf) |b| c.wl_buffer_destroy(b);
        if (self.black_pool) |p| c.wl_shm_pool_destroy(p);
        if (self.black_fd >= 0) _ = linux.close(self.black_fd);
        if (self.power_mgr) |p| c.zwlr_output_power_manager_v1_destroy(p);
        if (self.toplevel_mgr) |p| c.zwlr_foreign_toplevel_manager_v1_destroy(p);
        if (self.alpha_mgr) |p| c.wp_alpha_modifier_v1_destroy(p);
        if (self.single_pixel_mgr) |p| c.wp_single_pixel_buffer_manager_v1_destroy(p);
        if (self.fractional_mgr) |p| c.wp_fractional_scale_manager_v1_destroy(p);
        if (self.viewporter) |p| c.wp_viewporter_destroy(p);
        if (self.dmabuf_tbl_ptr) |p| {
            _ = linux.munmap(p, self.dmabuf_tbl_sz);
            self.dmabuf_tbl_ptr = null;
            self.dmabuf_tbl_sz = 0;
        }
        if (self.dmabuf_fb) |fb| {
            c.zwp_linux_dmabuf_feedback_v1_destroy(fb);
            self.dmabuf_fb = null;
        }
        if (self.dmabuf) |p| c.zwp_linux_dmabuf_v1_destroy(p);
        if (self.layer_shell) |p| c.zwlr_layer_shell_v1_destroy(p);
        if (self.shm) |p| c.wl_shm_destroy(p);
        if (self.subcompositor) |p| c.wl_subcompositor_destroy(p);
        if (self.compositor) |p| c.wl_compositor_destroy(p);
        c.wl_registry_destroy(self.registry);
        c.wl_display_disconnect(self.display);
        self.gpa.destroy(self);
    }
    pub fn setInputInteractive(self: *WaylandHost, out: *WlOutput, on: bool) void {
        const comp = self.compositor orelse return;
        if (on) self.attachInputSurface(out);
        const reg = c.wl_compositor_create_region(comp) orelse return;
        defer c.wl_region_destroy(reg);
        if (on) _ = c.wl_region_add(reg, 0, 0, out.logical_w, out.logical_h);
        if (out.parent_surface) |surf| c.wl_surface_set_input_region(surf, reg);
        if (out.sub_surface) |sub| {
            c.wl_surface_set_input_region(sub, reg);
            c.wl_surface_commit(sub);
        }
        if (out.prev_surface) |prev| {
            c.wl_surface_set_input_region(prev, reg);
            c.wl_surface_commit(prev);
        }
        // Transparent input surface above the display tree: on niri the
        // display surface sits in the backdrop (place-within-backdrop),
        // where niri ignores input by design; this surface uses a
        // different namespace, stays out of the backdrop, and receives
        // the pointer instead.
        if (out.input_surface) |isurf| {
            c.wl_surface_set_input_region(isurf, reg);
            c.wl_surface_commit(isurf);
        }
    }

    pub fn ptrFire(self: *WaylandHost, kind: u8, x: f64, y: f64, button: u32, time_ms: u32, dx: f64, dy: f64) void {
        const cb = self.pointer_cb orelse return;
        const out = self.outputForSurface(self.ptr_surface) orelse return;
        cb(self.pointer_ctx, out, kind, x, y, button, time_ms, dx, dy);
    }

    pub fn outputForSurface(self: *WaylandHost, surf: ?*c.wl_surface) ?*WlOutput {
        const s = surf orelse return null;
        for (self.outputs.items) |o| if (o.parent_surface == s or o.sub_surface == s or o.prev_surface == s or o.input_surface == s) return o;
        return null;
    }

    pub fn fd(self: *const WaylandHost) i32 {
        return c.wl_display_get_fd(self.display);
    }
    pub fn dispatchPending(self: *WaylandHost) bool {
        if (c.wl_display_prepare_read(self.display) == 0) {
            if (c.wl_display_read_events(self.display) < 0) return false;
        }
        return c.wl_display_dispatch_pending(self.display) >= 0;
    }
    pub fn flush(self: *WaylandHost) void {
        _ = c.wl_display_flush(self.display);
    }
    pub fn sync(self: *WaylandHost) void {
        _ = c.wl_display_roundtrip(self.display);
    }
    fn initBlackBuffer(self: *WaylandHost) void {
        if (self.single_pixel_mgr) |spm| {
            self.black_buf = c.wp_single_pixel_buffer_manager_v1_create_u32_rgba_buffer(spm, 0, 0, 0, 0xffff_ffff);
            return;
        }
        const shm = self.shm orelse return;
        const m = media.createMemfd(4) catch return;
        @memset(m.mem, 0);
        m.mem[3] = 0xff;
        _ = linux.munmap(m.mem.ptr, m.mem.len);
        const pool = c.wl_shm_create_pool(shm, m.fd, 4) orelse {
            _ = linux.close(m.fd);
            return;
        };
        self.black_fd = m.fd;
        self.black_pool = pool;
        self.black_buf = c.wl_shm_pool_create_buffer(pool, 0, 1, 1, 4, c.WL_SHM_FORMAT_XRGB8888);
    }
    fn inputLayerAllowed(self: *WaylandHost) bool {
        return self.layer == c.ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND or self.layer == c.ZWLR_LAYER_SHELL_V1_LAYER_BOTTOM;
    }
    fn attachInputSurface(self: *WaylandHost, out: *WlOutput) void {
        if (!self.inputLayerAllowed()) return;
        if (out.input_surface != null) return;
        const comp = self.compositor orelse return;
        const ls = self.layer_shell orelse return;
        const surf = c.wl_compositor_create_surface(comp) orelse return;
        const lsurf = c.zwlr_layer_shell_v1_get_layer_surface(ls, surf, out.wl_output, self.layer, "liuguang-input") orelse {
            c.wl_surface_destroy(surf);
            return;
        };
        out.input_surface = surf;
        out.input_layer_surface = lsurf;
        c.zwlr_layer_surface_v1_set_anchor(
            lsurf,
            c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM |
                c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT,
        );
        c.zwlr_layer_surface_v1_set_exclusive_zone(lsurf, -1);
        c.zwlr_layer_surface_v1_set_keyboard_interactivity(lsurf, c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE);
        _ = c.zwlr_layer_surface_v1_add_listener(lsurf, &layer_listener, out);
        c.wl_surface_commit(surf);
    }
    fn destroyInputSurface(self: *WaylandHost, out: *WlOutput) void {
        _ = self;
        if (out.input_layer_surface) |pp| c.zwlr_layer_surface_v1_destroy(pp);
        out.input_layer_surface = null;
        if (out.input_buffer) |pp| c.wl_buffer_destroy(pp);
        out.input_buffer = null;
        if (out.input_pool) |pp| c.wl_shm_pool_destroy(pp);
        out.input_pool = null;
        if (out.input_fd >= 0) _ = linux.close(out.input_fd);
        out.input_fd = -1;
        out.input_buf_w = 0;
        out.input_buf_h = 0;
        if (out.input_surface) |pp| c.wl_surface_destroy(pp);
        out.input_surface = null;
    }
    fn ensureInputBuffer(self: *WaylandHost, out: *WlOutput, w_in: u32, h_in: u32) void {
        var w = w_in;
        var h = h_in;
        if (w == 0) w = @intCast(@max(out.logical_w, 1));
        if (h == 0) h = @intCast(@max(out.logical_h, 1));
        if (out.input_buffer != null and out.input_buf_w == w and out.input_buf_h == h) return;
        if (out.input_buffer) |pp| c.wl_buffer_destroy(pp);
        out.input_buffer = null;
        if (out.input_pool) |pp| c.wl_shm_pool_destroy(pp);
        out.input_pool = null;
        if (out.input_fd >= 0) _ = linux.close(out.input_fd);
        out.input_fd = -1;
        const shm = self.shm orelse return;
        const size: usize = @as(usize, w) * h * 4;
        const m = media.createMemfd(size) catch return;
        // fresh memfd is zero-filled: ARGB8888 all-zero = fully transparent
        _ = linux.munmap(m.mem.ptr, m.mem.len);
        const pool = c.wl_shm_create_pool(shm, m.fd, @intCast(size)) orelse {
            _ = linux.close(m.fd);
            return;
        };
        out.input_fd = m.fd;
        out.input_pool = pool;
        out.input_buffer = c.wl_shm_pool_create_buffer(pool, 0, @intCast(w), @intCast(h), @intCast(w * 4), c.WL_SHM_FORMAT_ARGB8888);
        out.input_buf_w = w;
        out.input_buf_h = h;
    }
    fn attachLayerSurface(self: *WaylandHost, out: *WlOutput, ls: *c.zwlr_layer_shell_v1, surf: *c.wl_surface) void {
        const lsurf = c.zwlr_layer_shell_v1_get_layer_surface(ls, surf, out.wl_output, self.layer, self.namespaceZ()) orelse return;
        out.layer_surface = lsurf;
        out.configured = false;
        c.zwlr_layer_surface_v1_set_anchor(
            lsurf,
            c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM |
                c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT,
        );
        c.zwlr_layer_surface_v1_set_exclusive_zone(lsurf, -1);
        c.zwlr_layer_surface_v1_set_keyboard_interactivity(lsurf, c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE);
        _ = c.zwlr_layer_surface_v1_add_listener(lsurf, &layer_listener, out);
    }
    fn setupOutputSurface(self: *WaylandHost, out: *WlOutput) void {
        const comp = self.compositor orelse return;
        const ls = self.layer_shell orelse return;
        const surf = c.wl_compositor_create_surface(comp) orelse return;
        out.parent_surface = surf;
        if (c.wl_compositor_create_region(comp)) |reg| {
            c.wl_surface_set_input_region(surf, reg);
            c.wl_region_destroy(reg);
        }
        if (self.viewporter) |vp| {
            out.parent_viewport = c.wp_viewporter_get_viewport(vp, surf);
        }
        if (self.fractional_mgr) |fm| {
            out.frac_scale = c.wp_fractional_scale_manager_v1_get_fractional_scale(fm, surf);
            if (out.frac_scale) |fs| _ = c.wp_fractional_scale_v1_add_listener(fs, &frac_listener, out);
        }
        if (self.power_mgr) |pm| {
            out.output_power = c.zwlr_output_power_manager_v1_get_output_power(pm, out.wl_output);
            if (out.output_power) |op| _ = c.zwlr_output_power_v1_add_listener(op, &power_listener, out);
        }
        self.attachLayerSurface(out, ls, surf);
        if (self.subcompositor) |subc| {
            if (c.wl_compositor_create_surface(comp)) |prev_s| {
                out.prev_surface = prev_s;
                if (c.wl_compositor_create_region(comp)) |reg| {
                    c.wl_surface_set_input_region(prev_s, reg);
                    c.wl_region_destroy(reg);
                }
                if (c.wl_subcompositor_get_subsurface(subc, prev_s, surf)) |po| {
                    out.prev_obj = po;
                    c.wl_subsurface_set_desync(po);
                }
                if (self.viewporter) |vp| out.prev_viewport = c.wp_viewporter_get_viewport(vp, prev_s);
                if (self.alpha_mgr) |am| out.prev_alpha = c.wp_alpha_modifier_v1_get_surface(am, prev_s);
            }
            if (c.wl_compositor_create_surface(comp)) |sub_s| {
                out.sub_surface = sub_s;
                if (c.wl_compositor_create_region(comp)) |reg| {
                    c.wl_surface_set_input_region(sub_s, reg);
                    c.wl_region_destroy(reg);
                }
                if (c.wl_subcompositor_get_subsurface(subc, sub_s, surf)) |so| {
                    out.sub_obj = so;
                    c.wl_subsurface_set_desync(so);
                    if (out.prev_surface) |ps| c.wl_subsurface_place_above(so, ps);
                }
                if (self.viewporter) |vp| out.sub_viewport = c.wp_viewporter_get_viewport(vp, sub_s);
                if (self.alpha_mgr) |am| out.sub_alpha = c.wp_alpha_modifier_v1_get_surface(am, sub_s);
            }
        }
        c.wl_surface_commit(surf);
        self.attachInputSurface(out);
    }
    /// Hands the output to an external sidecar client (ThreeRT): destroys our
    /// layer surface so the sidecar is the only presenter. Restoring reattaches
    /// a fresh layer surface (same pattern as setLayer's recreate path).
    pub fn setExternal(self: *WaylandHost, out: *WlOutput, on: bool) void {
        if (on == out.external) return;
        out.external = on;
        if (on) {
            self.clearPersistentBuffers(out);
            self.endTransition(out);
            if (out.layer_surface) |ls| {
                c.zwlr_layer_surface_v1_destroy(ls);
                out.layer_surface = null;
            }
            self.destroyInputSurface(out);
            if (out.parent_surface) |ps| c.wl_surface_commit(ps);
        } else {
            if (out.layer_surface == null) {
                if (self.layer_shell) |ls| if (out.parent_surface) |ps| {
                    self.attachLayerSurface(out, ls, ps);
                    c.wl_surface_attach(ps, null, 0, 0);
                };
            }
            if (out.parent_surface) |ps| c.wl_surface_commit(ps);
            self.attachInputSurface(out);
        }
        self.flush();
    }
    pub fn beginTransition(self: *WaylandHost, out: *WlOutput, effect: []const u8, dir: []const u8) void {
        _ = self;
        out.transition_effect = effect;
        out.transition_dir = dir;
        if (out.prev_surface != null and out.sub_surface != null and out.src_w > 0) {
            std.mem.swap(?*c.wl_surface, &out.sub_surface, &out.prev_surface);
            std.mem.swap(?*c.wl_subsurface, &out.sub_obj, &out.prev_obj);
            std.mem.swap(?*c.wp_viewport, &out.sub_viewport, &out.prev_viewport);
            std.mem.swap(?*c.wp_alpha_modifier_surface_v1, &out.sub_alpha, &out.prev_alpha);
            if (out.sub_obj != null and out.prev_surface != null) {
                c.wl_subsurface_place_above(out.sub_obj.?, out.prev_surface.?);
                if (out.configured) if (out.parent_surface) |ps| if (out.parent_committed_w > 0) {
                    c.wl_surface_commit(ps);
                };
            }
            out.applied_geom = null;
            out.has_prev = true;
        }
    }
    pub fn endTransition(self: *WaylandHost, out: *WlOutput) void {
        _ = self;
        out.transition_alpha = 1.0;
        if (out.has_prev) {
            out.has_prev = false;
            if (out.prev_surface) |ps| {
                c.wl_surface_attach(ps, null, 0, 0);
                c.wl_surface_commit(ps);
            }
        }
    }
    pub fn applyGeometry(self: *WaylandHost, out: *WlOutput) void {
        if (!out.configured or out.logical_w <= 0 or out.logical_h <= 0) return;
        if (out.parent_committed_w != out.logical_w or out.parent_committed_h != out.logical_h) {
            if (out.parent_surface) |ps| {
                if (self.black_buf) |bb| {
                    c.wl_surface_attach(ps, bb, 0, 0);
                    if (out.parent_viewport) |pv| {
                        c.wp_viewport_set_destination(pv, out.logical_w, out.logical_h);
                    }
                    c.wl_surface_damage_buffer(ps, 0, 0, 1, 1);
                    c.wl_surface_commit(ps);
                    out.parent_committed_w = out.logical_w;
                    out.parent_committed_h = out.logical_h;
                }
            }
        }
        const sub_s = out.sub_surface orelse return;
        if (out.src_w == 0 or out.src_h == 0) return;
        const wl_tr: i32 = switch (out.transform.rotation) {
            .r0 => c.WL_OUTPUT_TRANSFORM_NORMAL,
            .r90 => c.WL_OUTPUT_TRANSFORM_270,
            .r180 => c.WL_OUTPUT_TRANSFORM_180,
            .r270 => c.WL_OUTPUT_TRANSFORM_90,
        };
        const rotated = out.transform.rotation == .r90 or out.transform.rotation == .r270;
        const bw = @max(out.src_w, out.buf_w);
        const bh = @max(out.src_h, out.buf_h);
        const pad_x: f64 = @floatFromInt(bw - out.src_w);
        const pad_y: f64 = @floatFromInt(bh - out.src_h);
        const base_x: f64 = switch (out.transform.rotation) {
            .r0, .r270 => 0.0,
            .r90 => pad_y,
            .r180 => pad_x,
        };
        const base_y: f64 = switch (out.transform.rotation) {
            .r0, .r90 => 0.0,
            .r180 => pad_y,
            .r270 => pad_x,
        };
        const eff_sw: f64 = @floatFromInt(if (rotated) out.src_h else out.src_w);
        const eff_sh: f64 = @floatFromInt(if (rotated) out.src_w else out.src_h);
        const lw: f64 = @floatFromInt(out.logical_w);
        const lh: f64 = @floatFromInt(out.logical_h);
        const zoom = std.math.clamp(out.transform.zoom, 0.05, 10.0);
        var src_x: f64 = 0.0;
        var src_y: f64 = 0.0;
        var src_w: f64 = eff_sw;
        var src_h: f64 = eff_sh;
        var dst_xf: f64 = 0.0;
        var dst_yf: f64 = 0.0;
        var dst_wf: f64 = lw;
        var dst_hf: f64 = lh;
        switch (out.transform.fit) {
            .cover => {
                const scale = @max(lw / eff_sw, lh / eff_sh) * zoom;
                src_w = @min(eff_sw, lw / scale);
                src_h = @min(eff_sh, lh / scale);
                src_x = std.math.clamp((eff_sw - src_w) * 0.5 - out.transform.offset_x / scale, 0.0, eff_sw - src_w);
                src_y = std.math.clamp((eff_sh - src_h) * 0.5 - out.transform.offset_y / scale, 0.0, eff_sh - src_h);
            },
            .contain => {
                const scale = @min(lw / eff_sw, lh / eff_sh) * zoom;
                dst_wf = eff_sw * scale;
                dst_hf = eff_sh * scale;
                dst_xf = (lw - dst_wf) * 0.5 + out.transform.offset_x;
                dst_yf = (lh - dst_hf) * 0.5 + out.transform.offset_y;
            },
            .stretch => {
                src_w = @min(eff_sw, eff_sw / zoom);
                src_h = @min(eff_sh, eff_sh / zoom);
                src_x = std.math.clamp((eff_sw - src_w) * 0.5 - out.transform.offset_x * (eff_sw / lw), 0.0, eff_sw - src_w);
                src_y = std.math.clamp((eff_sh - src_h) * 0.5 - out.transform.offset_y * (eff_sh / lh), 0.0, eff_sh - src_h);
            },
            .center => {
                dst_wf = eff_sw * zoom;
                dst_hf = eff_sh * zoom;
                dst_xf = (lw - dst_wf) * 0.5 + out.transform.offset_x;
                dst_yf = (lh - dst_hf) * 0.5 + out.transform.offset_y;
            },
        }
        const t = std.math.clamp(out.transition_alpha, 0.0, 1.0);
        var fade_mult: f64 = 1.0;
        if (t < 1.0) {
            if (std.mem.eql(u8, out.transition_effect, "slide")) {
                if (std.mem.eql(u8, out.transition_dir, "right")) dst_xf -= (1.0 - t) * lw else if (std.mem.eql(u8, out.transition_dir, "up")) dst_yf += (1.0 - t) * lh else if (std.mem.eql(u8, out.transition_dir, "down")) dst_yf -= (1.0 - t) * lh else dst_xf += (1.0 - t) * lw;
            } else if (std.mem.eql(u8, out.transition_effect, "wipe")) {
                const keep = @max(0.01, t);
                if (std.mem.eql(u8, out.transition_dir, "up") or std.mem.eql(u8, out.transition_dir, "down")) {
                    src_h *= keep;
                    dst_hf *= keep;
                } else {
                    src_w *= keep;
                    dst_wf *= keep;
                }
            } else if (std.mem.eql(u8, out.transition_effect, "circle")) {
                // Zero-copy center-iris expansion: grows symmetrically from center over prev_surface.
                const keep = @max(0.02, t);
                const cx_s = src_x + src_w * 0.5;
                const cy_s = src_y + src_h * 0.5;
                const cx_d = dst_xf + dst_wf * 0.5;
                const cy_d = dst_yf + dst_hf * 0.5;
                src_w *= keep;
                src_h *= keep;
                src_x = cx_s - src_w * 0.5;
                src_y = cy_s - src_h * 0.5;
                dst_wf *= keep;
                dst_hf *= keep;
                dst_xf = cx_d - dst_wf * 0.5;
                dst_yf = cy_d - dst_hf * 0.5;
                fade_mult = std.math.clamp(t * 1.35, 0.0, 1.0);
            } else {
                fade_mult = t;
            }
        }
        if (dst_wf > 0 and dst_hf > 0) {
            const sx_per_px = src_w / dst_wf;
            const sy_per_px = src_h / dst_hf;
            if (dst_xf < 0) {
                const clip = -dst_xf;
                src_x += clip * sx_per_px;
                src_w -= clip * sx_per_px;
                dst_wf -= clip;
                dst_xf = 0;
            }
            if (dst_yf < 0) {
                const clip = -dst_yf;
                src_y += clip * sy_per_px;
                src_h -= clip * sy_per_px;
                dst_hf -= clip;
                dst_yf = 0;
            }
            if (dst_xf + dst_wf > lw) {
                const clip = (dst_xf + dst_wf) - lw;
                src_w -= clip * sx_per_px;
                dst_wf -= clip;
            }
            if (dst_yf + dst_hf > lh) {
                const clip = (dst_yf + dst_hf) - lh;
                src_h -= clip * sy_per_px;
                dst_hf -= clip;
            }
        }
        const dst_x: i32 = @intFromFloat(@round(std.math.clamp(dst_xf, 0.0, lw - 1.0)));
        const dst_y: i32 = @intFromFloat(@round(std.math.clamp(dst_yf, 0.0, lh - 1.0)));
        const dst_w: i32 = @max(1, @as(i32, @intFromFloat(@round(@max(1.0, dst_wf)))));
        const dst_h: i32 = @max(1, @as(i32, @intFromFloat(@round(@max(1.0, dst_hf)))));
        const src_x_fix = c.wl_fixed_from_double(base_x + std.math.clamp(src_x, 0.0, eff_sw - 1.0));
        const src_y_fix = c.wl_fixed_from_double(base_y + std.math.clamp(src_y, 0.0, eff_sh - 1.0));
        const src_w_fix = c.wl_fixed_from_double(std.math.clamp(src_w, 1.0, eff_sw));
        const src_h_fix = c.wl_fixed_from_double(std.math.clamp(src_h, 1.0, eff_sh));
        const mult = std.math.clamp(out.transform.brightness * fade_mult, 0.0, 1.0);
        const alpha_u32: u32 = @intFromFloat(@round(mult * @as(f64, 0xffff_ffff)));
        const geom: AppliedGeom = .{
            .sub_s = sub_s,
            .wl_tr = wl_tr,
            .dst_x = dst_x,
            .dst_y = dst_y,
            .dst_w = dst_w,
            .dst_h = dst_h,
            .src_x = src_x_fix,
            .src_y = src_y_fix,
            .src_w = src_w_fix,
            .src_h = src_h_fix,
            .alpha_u32 = alpha_u32,
        };
        const pos_changed = if (out.applied_geom) |prev| (prev.dst_x != dst_x or prev.dst_y != dst_y) else true;
        const dirty_geom = if (out.applied_geom) |prev| !std.meta.eql(prev, geom) else true;
        if (dirty_geom) {
            c.wl_surface_set_buffer_transform(sub_s, wl_tr);
            if (out.sub_obj) |so| c.wl_subsurface_set_position(so, dst_x, dst_y);
            if (out.sub_viewport) |vp| {
                c.wp_viewport_set_source(vp, src_x_fix, src_y_fix, src_w_fix, src_h_fix);
                c.wp_viewport_set_destination(vp, dst_w, dst_h);
            }
            if (out.sub_alpha) |am| {
                c.wp_alpha_modifier_surface_v1_set_multiplier(am, alpha_u32);
            }
            out.applied_geom = geom;
        }
        c.wl_surface_commit(sub_s);
        if (pos_changed) if (out.parent_surface) |ps| {
            c.wl_surface_commit(ps);
        };
    }
    pub fn clearPersistentBuffers(self: *WaylandHost, out: *WlOutput) void {
        _ = self;
        for (&out.vk_bufs, &out.vk_fds, &out.vk_busy) |*bp, *fp, *bs| {
            if (bp.*) |b| {
                c.wl_buffer_destroy(b);
                bp.* = null;
            }
            fp.* = -1;
            bs.* = false;
        }
        out.vk_w = 0;
        out.vk_h = 0;
    }
    pub fn presentBlack(self: *WaylandHost, out: *WlOutput) void {
        if (out.external) return;
        const sub_s = out.sub_surface orelse return;
        const bb = self.black_buf orelse return;
        out.src_w = 1;
        out.src_h = 1;
        out.buf_w = 1;
        out.buf_h = 1;
        c.wl_surface_attach(sub_s, bb, 0, 0);
        c.wl_surface_damage_buffer(sub_s, 0, 0, 1, 1);
        self.applyGeometry(out);
        self.flush();
    }
    pub fn presentExportSlot(self: *WaylandHost, out: *WlOutput, info: vk_video.ExportSlotInfo) bool {
        if (out.external) return false;
        const dmabuf = self.dmabuf orelse return false;
        const sub_s = out.sub_surface orelse return false;
        if (info.slot >= vk_video.EXPORT_SLOTS) return false;
        if (out.vk_w != info.width or out.vk_h != info.height) self.clearPersistentBuffers(out);
        if (out.vk_bufs[info.slot] == null or out.vk_fds[info.slot] != info.fd) {
            if (out.vk_bufs[info.slot]) |old| c.wl_buffer_destroy(old);
            out.vk_bufs[info.slot] = null;
            const params = c.zwp_linux_dmabuf_v1_create_params(dmabuf) orelse return false;
            defer c.zwp_linux_buffer_params_v1_destroy(params);
            c.zwp_linux_buffer_params_v1_add(
                params,
                info.fd,
                0,
                info.offset,
                info.stride,
                @truncate(info.modifier >> 32),
                @truncate(info.modifier & 0xffff_ffff),
            );
            const buf = c.zwp_linux_buffer_params_v1_create_immed(
                params,
                @intCast(info.width),
                @intCast(info.height),
                info.fourcc,
                0,
            ) orelse return false;
            _ = c.wl_buffer_add_listener(buf, &vk_buf_listener, &out.vk_busy[info.slot]);
            out.vk_bufs[info.slot] = buf;
            out.vk_fds[info.slot] = info.fd;
            out.vk_busy[info.slot] = false;
            out.vk_w = info.width;
            out.vk_h = info.height;
        }
        out.src_w = info.width;
        out.src_h = info.height;
        out.buf_w = info.width;
        out.buf_h = info.height;
        out.vk_busy[info.slot] = true;
        if (self.vsync_enabled) out.armFrameCallback(core.loop.monoNs());
        c.wl_surface_attach(sub_s, out.vk_bufs[info.slot].?, 0, 0);
        c.wl_surface_damage_buffer(sub_s, 0, 0, @intCast(info.width), @intCast(info.height));
        self.applyGeometry(out);
        self.flush();
        return true;
    }
    pub fn presentShm(self: *WaylandHost, out: *WlOutput, img: media.ShmImage) bool {
        if (out.external) return false;
        const shm = self.shm orelse return false;
        const sub_s = out.sub_surface orelse return false;
        const pool = c.wl_shm_create_pool(shm, img.fd, @intCast(img.size)) orelse return false;
        const buf = c.wl_shm_pool_create_buffer(
            pool,
            0,
            @intCast(img.width),
            @intCast(img.height),
            @intCast(img.stride),
            c.WL_SHM_FORMAT_XRGB8888,
        ) orelse {
            c.wl_shm_pool_destroy(pool);
            return false;
        };
        const rel = self.gpa.create(BufferRelease) catch {
            c.wl_buffer_destroy(buf);
            c.wl_shm_pool_destroy(pool);
            return false;
        };
        rel.* = .{ .gpa = self.gpa, .host = self, .buf = buf, .shm_pool = pool, .shm_fd = img.fd };
        self.linkRelease(rel);
        _ = c.wl_buffer_add_listener(buf, &buffer_listener, rel);
        out.src_w = img.width;
        out.src_h = img.height;
        out.buf_w = img.width;
        out.buf_h = img.height;
        if (self.vsync_enabled) out.armFrameCallback(core.loop.monoNs());
        c.wl_surface_attach(sub_s, buf, 0, 0);
        c.wl_surface_damage_buffer(sub_s, 0, 0, @intCast(img.width), @intCast(img.height));
        self.applyGeometry(out);
        self.flush();
        return true;
    }
    pub fn presentDmaBuf(
        self: *WaylandHost,
        out: *WlOutput,
        desc_in: vaapi.VaDrmPrimeDescriptor,
        av_frame: *c.AVFrame,
        visible_w: u32,
        visible_h: u32,
    ) bool {
        if (out.external) return false;
        var desc = desc_in;
        defer desc.closeFds();
        const dmabuf = self.dmabuf orelse {
            return false;
        };
        const sub_s = out.sub_surface orelse {
            return false;
        };
        if (self.dmabuf_releases_pending >= 6) {
            return false;
        }
        if (!self.supportsDmabufDesc(&desc)) {
            if (!self.dmabuf_warned_reject) {
                self.dmabuf_warned_reject = true;
                const drm_fmt = if (desc.num_layers == 1 and desc.layers[0].drm_format != 0) desc.layers[0].drm_format else desc.fourcc;
                const mod0: u64 = if (desc.num_objects > 0) desc.objects[0].drm_format_modifier else 0;
                var wbuf: [192]u8 = undefined;
                if (std.fmt.bufPrint(&wbuf, "liuguang: WARN: compositor dmabuf feedback excludes fourcc=0x{x} mod=0x{x}; rejecting direct dmabuf\n", .{ drm_fmt, mod0 })) |msg| {
                    _ = linux.write(2, msg.ptr, msg.len);
                } else |_| {}
            }
            return false;
        }
        const params = c.zwp_linux_dmabuf_v1_create_params(dmabuf) orelse return false;
        defer c.zwp_linux_buffer_params_v1_destroy(params);
        var plane_idx: u32 = 0;
        const nlayers = @min(desc.num_layers, 4);
        for (0..nlayers) |li| {
            const layer = desc.layers[li];
            const nplanes = @min(layer.num_planes, 4);
            for (0..nplanes) |pi| {
                const oi = layer.object_index[pi];
                if (oi >= desc.num_objects or oi >= 4) continue;
                const obj = desc.objects[oi];
                const mod = obj.drm_format_modifier;
                c.zwp_linux_buffer_params_v1_add(
                    params,
                    obj.fd,
                    plane_idx,
                    layer.offset[pi],
                    layer.pitch[pi],
                    @truncate(mod >> 32),
                    @truncate(mod & 0xffff_ffff),
                );
                plane_idx += 1;
            }
        }
        const drm_fmt = if (desc.num_layers == 1 and desc.layers[0].drm_format != 0) desc.layers[0].drm_format else desc.fourcc;
        const buf = c.zwp_linux_buffer_params_v1_create_immed(
            params,
            @intCast(desc.width),
            @intCast(desc.height),
            drm_fmt,
            0,
        ) orelse {
            return false;
        };
        const rel = self.gpa.create(BufferRelease) catch {
            c.wl_buffer_destroy(buf);
            return false;
        };
        rel.* = .{ .gpa = self.gpa, .host = self, .buf = buf, .av_frame = av_frame };
        self.linkRelease(rel);
        _ = c.wl_buffer_add_listener(buf, &buffer_listener, rel);
        self.dmabuf_releases_pending += 1;
        out.src_w = visible_w;
        out.src_h = visible_h;
        out.buf_w = desc.width;
        out.buf_h = desc.height;
        if (self.vsync_enabled) out.armFrameCallback(core.loop.monoNs());
        c.wl_surface_attach(sub_s, buf, 0, 0);
        c.wl_surface_damage_buffer(sub_s, 0, 0, @intCast(visible_w), @intCast(visible_h));
        self.applyGeometry(out);
        self.flush();
        return true;
    }
    pub fn outputPolicyState(self: *const WaylandHost, wo: *const WlOutput) policy.WlOutState {
        var fs = false;
        var mx = false;
        for (self.toplevels.items) |tr| {
            if (!tr.fullscreen and !tr.maximized) continue;
            if (tr.appliesTo(wo.wl_output)) {
                if (tr.fullscreen) fs = true;
                if (tr.maximized) mx = true;
            }
        }
        return .{ .fullscreen = fs, .maximized = mx, .dpms_off = if (wo.output_power != null) !wo.dpms_on else null };
    }
    pub fn firstFullscreenInfo(self: *const WaylandHost) ?struct { app_id: []const u8, title: []const u8 } {
        for (self.toplevels.items) |tr| {
            if (tr.fullscreen) return .{
                .app_id = tr.app_id[0..tr.app_id_len],
                .title = tr.title[0..tr.title_len],
            };
        }
        return null;
    }
    pub fn findOutput(self: *WaylandHost, name: ?[]const u8) ?*WlOutput {
        if (self.outputs.items.len == 0) return null;
        const want = name orelse return self.outputs.items[0];
        for (self.outputs.items) |o| {
            if (std.mem.eql(u8, o.nameSlice(), want)) return o;
        }
        return null;
    }
};
fn onBufferRelease(data: ?*anyopaque, buf: ?*c.wl_buffer) callconv(.c) void {
    const rel: *BufferRelease = @ptrCast(@alignCast(data orelse return));
    rel.host.unlinkRelease(rel);
    if (buf) |b| c.wl_buffer_destroy(b) else if (rel.buf) |b| c.wl_buffer_destroy(b);
    if (rel.av_frame) |f| {
        rel.host.dmabuf_releases_pending -|= 1;
        media.freeAvFrame(f);
    }
    if (rel.shm_pool) |p| c.wl_shm_pool_destroy(p);
    if (rel.shm_fd >= 0) _ = linux.close(rel.shm_fd);
    rel.gpa.destroy(rel);
}

const buffer_listener: c.wl_buffer_listener = .{ .release = onBufferRelease };
fn onOutFrameDone(data: ?*anyopaque, cb: ?*c.wl_callback, _: u32) callconv(.c) void {
    const out: *WlOutput = @ptrCast(@alignCast(data orelse return));
    if (cb) |p| c.wl_callback_destroy(p);
    if (out.frame_cb == cb) out.frame_cb = null;
}
const out_frame_listener: c.wl_callback_listener = .{ .done = onOutFrameDone };
fn onVkBufRelease(data: ?*anyopaque, _: ?*c.wl_buffer) callconv(.c) void {
    const busy: *bool = @ptrCast(@alignCast(data orelse return));
    busy.* = false;
}
const vk_buf_listener: c.wl_buffer_listener = .{ .release = onVkBufRelease };
fn appendModUnique(buf: []u64, cnt: *usize, mod: u64) void {
    if (cnt.* >= buf.len) return;
    for (buf[0..cnt.*]) |m| if (m == mod) return;
    buf[cnt.*] = mod;
    cnt.* += 1;
}
fn addDmabufMod(self: *WaylandHost, fourcc: u32, mod: u64) void {
    if (mod == vk_video.DRM_FORMAT_MOD_INVALID) return;
    if (fourcc == vk_video.DRM_FORMAT_XRGB8888 or fourcc == vk_video.DRM_FORMAT_ARGB8888) {
        appendModUnique(&self.dmabuf_xrgb_mods, &self.dmabuf_xrgb_cnt, mod);
    } else if (fourcc == vk_video.DRM_FORMAT_NV12) {
        appendModUnique(&self.dmabuf_nv12_mods, &self.dmabuf_nv12_cnt, mod);
    }
}
fn onDbFmt(_: ?*anyopaque, _: ?*c.zwp_linux_dmabuf_v1, _: u32) callconv(.c) void {}
fn onDbMod(data: ?*anyopaque, _: ?*c.zwp_linux_dmabuf_v1, fmt: u32, hi: u32, lo: u32) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    addDmabufMod(self, fmt, (@as(u64, hi) << 32) | lo);
}
const dmabuf_v3_listener: c.zwp_linux_dmabuf_v1_listener = .{ .format = onDbFmt, .modifier = onDbMod };
fn onDbFbDone(data: ?*anyopaque, _: ?*c.zwp_linux_dmabuf_feedback_v1) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    // Keep dmabuf_fb and dmabuf_tbl_ptr alive so future compositor tranche/GPU hotplug updates are received.
    self.dmabuf_fb_pending_reset = true;
}
fn onDbFbTable(data: ?*anyopaque, _: ?*c.zwp_linux_dmabuf_feedback_v1, fd: i32, size: u32) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    defer if (fd >= 0) {
        _ = linux.close(fd);
    };
    if (self.dmabuf_tbl_ptr) |p| {
        _ = linux.munmap(p, self.dmabuf_tbl_sz);
        self.dmabuf_tbl_ptr = null;
        self.dmabuf_tbl_sz = 0;
    }
    if (fd < 0 or size < 16) return;
    const rc = linux.mmap(null, size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0);
    if (linux.errno(rc) == .SUCCESS) {
        self.dmabuf_tbl_ptr = @ptrFromInt(rc);
        self.dmabuf_tbl_sz = size;
    }
}
fn onDbFbMainDev(data: ?*anyopaque, _: ?*c.zwp_linux_dmabuf_feedback_v1, arr: ?*c.wl_array) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    if (arr) |a| if (a.size >= 8 and a.data != null) {
        self.dmabuf_main_dev = std.mem.readInt(u64, @as([*]const u8, @ptrCast(a.data))[0..8], .little);
    };
}
fn onDbFbTrDone(data: ?*anyopaque, _: ?*c.zwp_linux_dmabuf_feedback_v1) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    self.dmabuf_tranche_dev = 0;
}
fn onDbFbTrDev(data: ?*anyopaque, _: ?*c.zwp_linux_dmabuf_feedback_v1, arr: ?*c.wl_array) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    if (arr) |a| if (a.size >= 8 and a.data != null) {
        self.dmabuf_tranche_dev = std.mem.readInt(u64, @as([*]const u8, @ptrCast(a.data))[0..8], .little);
    };
}
fn onDbFbTrFlags(_: ?*anyopaque, _: ?*c.zwp_linux_dmabuf_feedback_v1, _: u32) callconv(.c) void {}
fn onDbFbTrFmts(data: ?*anyopaque, _: ?*c.zwp_linux_dmabuf_feedback_v1, arr: ?*c.wl_array) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    if (self.dmabuf_fb_pending_reset) {
        self.dmabuf_xrgb_cnt = 0;
        self.dmabuf_nv12_cnt = 0;
        self.dmabuf_fb_pending_reset = false;
    }
    if (self.dmabuf_main_dev != 0 and self.dmabuf_tranche_dev != 0 and self.dmabuf_tranche_dev != self.dmabuf_main_dev) return;
    const tbl = self.dmabuf_tbl_ptr orelse return;
    const a = arr orelse return;
    if (a.data == null or a.size < 2) return;
    const idxs: [*]const u16 = @ptrCast(@alignCast(a.data));
    for (idxs[0 .. a.size / 2]) |idx| {
        const off = @as(usize, idx) * 16;
        if (off + 16 > self.dmabuf_tbl_sz) continue;
        const fmt = std.mem.readInt(u32, tbl[off .. off + 4][0..4], .little);
        const mod = std.mem.readInt(u64, tbl[off + 8 .. off + 16][0..8], .little);
        addDmabufMod(self, fmt, mod);
    }
}
const dmabuf_fb_listener: c.zwp_linux_dmabuf_feedback_v1_listener = .{
    .done = onDbFbDone,
    .format_table = onDbFbTable,
    .main_device = onDbFbMainDev,
    .tranche_done = onDbFbTrDone,
    .tranche_target_device = onDbFbTrDev,
    .tranche_formats = onDbFbTrFmts,
    .tranche_flags = onDbFbTrFlags,
};
fn onOutputGeom(_: ?*anyopaque, _: ?*c.wl_output, _: i32, _: i32, _: i32, _: i32, _: i32, _: [*c]const u8, _: [*c]const u8, _: i32) callconv(.c) void {}
fn onOutputMode(data: ?*anyopaque, _: ?*c.wl_output, flags: u32, w: i32, h: i32, refresh: i32) callconv(.c) void {
    const out: *WlOutput = @ptrCast(@alignCast(data orelse return));
    if ((flags & c.WL_OUTPUT_MODE_CURRENT) != 0) {
        out.phys_w = w;
        out.phys_h = h;
        out.refresh_mhz = refresh;
    }
}
fn onOutputDone(_: ?*anyopaque, _: ?*c.wl_output) callconv(.c) void {}
fn onOutputScale(data: ?*anyopaque, _: ?*c.wl_output, factor: i32) callconv(.c) void {
    const out: *WlOutput = @ptrCast(@alignCast(data orelse return));
    if (out.scale_120 == 120 and factor > 0) out.scale_120 = @intCast(factor * 120);
}
fn onOutputName(data: ?*anyopaque, _: ?*c.wl_output, name_c: [*c]const u8) callconv(.c) void {
    const out: *WlOutput = @ptrCast(@alignCast(data orelse return));
    if (name_c == null) return;
    const s = std.mem.span(name_c);
    out.name_len = @import("core").pathguard.copyToBuf(&out.name, s);
}
fn onOutputDesc(_: ?*anyopaque, _: ?*c.wl_output, _: [*c]const u8) callconv(.c) void {}
const output_listener: c.wl_output_listener = .{ .geometry = onOutputGeom, .mode = onOutputMode, .done = onOutputDone, .scale = onOutputScale, .name = onOutputName, .description = onOutputDesc };
fn onLayerConfigure(data: ?*anyopaque, lsurf: ?*c.zwlr_layer_surface_v1, serial: u32, w: u32, h: u32) callconv(.c) void {
    const out: *WlOutput = @ptrCast(@alignCast(data orelse return));
    c.zwlr_layer_surface_v1_ack_configure(lsurf, serial);
    if (lsurf == out.input_layer_surface) {
        out.parent.ensureInputBuffer(out, w, h);
        if (out.input_buffer) |b| if (out.input_surface) |isurf| {
            c.wl_surface_attach(isurf, b, 0, 0);
            c.wl_surface_commit(isurf);
        };
        return;
    }
    if (w > 0) out.logical_w = @intCast(w);
    if (h > 0) out.logical_h = @intCast(h);
    out.configured = true;
    out.applied_geom = null;
    out.parent_committed_w = 0;
    out.parent_committed_h = 0;
    out.parent.applyGeometry(out);
}
fn onLayerClosed(_: ?*anyopaque, _: ?*c.zwlr_layer_surface_v1) callconv(.c) void {}
const layer_listener: c.zwlr_layer_surface_v1_listener = .{ .configure = onLayerConfigure, .closed = onLayerClosed };
fn onFracScale(data: ?*anyopaque, _: ?*c.wp_fractional_scale_v1, scale: u32) callconv(.c) void {
    const out: *WlOutput = @ptrCast(@alignCast(data orelse return));
    if (scale > 0) out.scale_120 = scale;
}
const frac_listener: c.wp_fractional_scale_v1_listener = .{ .preferred_scale = onFracScale };
fn onPowerMode(data: ?*anyopaque, _: ?*c.zwlr_output_power_v1, mode: u32) callconv(.c) void {
    const out: *WlOutput = @ptrCast(@alignCast(data orelse return));
    out.dpms_on = mode == c.ZWLR_OUTPUT_POWER_V1_MODE_ON;
    var any_off = false;
    for (out.parent.outputs.items) |o| {
        if (!o.dpms_on) any_off = true;
    }
    out.parent.any_dpms_off = any_off;
}
fn onPowerFailed(_: ?*anyopaque, _: ?*c.zwlr_output_power_v1) callconv(.c) void {}
const power_listener: c.zwlr_output_power_v1_listener = .{ .mode = onPowerMode, .failed = onPowerFailed };
fn onRegistryGlobal(data: ?*anyopaque, reg: ?*c.wl_registry, name: u32, iface_c: [*c]const u8, ver: u32) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    const iface = std.mem.span(iface_c);
    if (std.mem.eql(u8, iface, "wl_compositor")) {
        self.compositor = @ptrCast(c.wl_registry_bind(reg, name, &c.wl_compositor_interface, @min(ver, 5)));
    } else if (std.mem.eql(u8, iface, "wl_subcompositor")) {
        self.subcompositor = @ptrCast(c.wl_registry_bind(reg, name, &c.wl_subcompositor_interface, 1));
    } else if (std.mem.eql(u8, iface, "wl_shm")) {
        self.shm = @ptrCast(c.wl_registry_bind(reg, name, &c.wl_shm_interface, 1));
    } else if (std.mem.eql(u8, iface, "zwlr_layer_shell_v1")) {
        self.layer_shell_ver = @min(ver, 4);
        self.layer_shell = @ptrCast(c.wl_registry_bind(reg, name, &c.zwlr_layer_shell_v1_interface, self.layer_shell_ver));
    } else if (std.mem.eql(u8, iface, "zwp_linux_dmabuf_v1")) {
        const bv = @min(ver, 4);
        self.dmabuf = @ptrCast(c.wl_registry_bind(reg, name, &c.zwp_linux_dmabuf_v1_interface, bv));
        if (self.dmabuf) |db| {
            if (bv >= 4) {
                self.dmabuf_fb = c.zwp_linux_dmabuf_v1_get_default_feedback(db);
                if (self.dmabuf_fb) |fb| _ = c.zwp_linux_dmabuf_feedback_v1_add_listener(fb, &dmabuf_fb_listener, self);
            } else if (bv >= 3) _ = c.zwp_linux_dmabuf_v1_add_listener(db, &dmabuf_v3_listener, self);
        }
    } else if (std.mem.eql(u8, iface, "wp_viewporter")) {
        self.viewporter = @ptrCast(c.wl_registry_bind(reg, name, &c.wp_viewporter_interface, 1));
    } else if (std.mem.eql(u8, iface, "wp_fractional_scale_manager_v1")) {
        self.fractional_mgr = @ptrCast(c.wl_registry_bind(reg, name, &c.wp_fractional_scale_manager_v1_interface, 1));
    } else if (std.mem.eql(u8, iface, "wp_single_pixel_buffer_manager_v1")) {
        self.single_pixel_mgr = @ptrCast(c.wl_registry_bind(reg, name, &c.wp_single_pixel_buffer_manager_v1_interface, 1));
    } else if (std.mem.eql(u8, iface, "wp_alpha_modifier_v1")) {
        self.alpha_mgr = @ptrCast(c.wl_registry_bind(reg, name, &c.wp_alpha_modifier_v1_interface, 1));
    } else if (std.mem.eql(u8, iface, "zwlr_foreign_toplevel_manager_v1")) {
        self.toplevel_mgr = @ptrCast(c.wl_registry_bind(reg, name, &c.zwlr_foreign_toplevel_manager_v1_interface, @min(ver, 3)));
        if (self.toplevel_mgr) |tm| _ = c.zwlr_foreign_toplevel_manager_v1_add_listener(tm, &toplevel_mgr_listener, self);
    } else if (std.mem.eql(u8, iface, "zwlr_output_power_manager_v1")) {
        self.power_mgr = @ptrCast(c.wl_registry_bind(reg, name, &c.zwlr_output_power_manager_v1_interface, 1));
    } else if (std.mem.eql(u8, iface, "wl_seat")) {
        const bv = @min(ver, 9);
        self.seat = @ptrCast(c.wl_registry_bind(reg, name, &c.wl_seat_interface, bv));
        self.seat_global_name = name;
        self.seat_version = bv;
        if (self.seat) |st| _ = c.wl_seat_add_listener(st, &seat_listener, self);
    } else if (std.mem.eql(u8, iface, "wl_output")) {
        const wlo: *c.wl_output = @ptrCast(c.wl_registry_bind(reg, name, &c.wl_output_interface, @min(ver, 4)) orelse return);
        const out = self.gpa.create(WlOutput) catch return;
        out.* = .{ .wl_global_name = name, .wl_output = wlo, .parent = self };
        _ = c.wl_output_add_listener(wlo, &output_listener, out);
        self.outputs.append(self.gpa, out) catch {
            self.gpa.destroy(out);
            return;
        };
        if (self.black_buf != null) {
            self.setupOutputSurface(out);
            self.outputs_dirty = true;
        }
    }
}

fn onRegistryRemove(data: ?*anyopaque, _: ?*c.wl_registry, name: u32) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    if (name == self.seat_global_name and self.seat != null) {
        if (self.pointer) |p| {
            if (self.seat_version >= 3) c.wl_pointer_release(p);
            self.pointer = null;
            self.ptr_surface = null;
        }
        if (self.seat_version >= 2) c.wl_seat_release(self.seat.?);
        self.seat = null;
        self.seat_global_name = 0;
    }
    for (self.outputs.items, 0..) |out, idx| {
        if (out.wl_global_name != name) continue;
        self.destroyOutput(self.outputs.orderedRemove(idx));
        self.outputs_dirty = true;
        break;
    }
}

const ToplevelTrack = struct {
    host: *WaylandHost,
    handle: ?*c.zwlr_foreign_toplevel_handle_v1 = null,
    fullscreen: bool = false,
    maximized: bool = false,
    outputs: [8]?*c.wl_output = @splat(null),
    out_cnt: u8 = 0,
    app_id: [64]u8 = @splat(0),
    app_id_len: usize = 0,
    title: [64]u8 = @splat(0),
    title_len: usize = 0,

    fn addOutput(self: *ToplevelTrack, out: *c.wl_output) void {
        for (self.outputs[0..self.out_cnt]) |ex| if (ex == out) return;
        if (self.out_cnt < self.outputs.len) {
            self.outputs[self.out_cnt] = out;
            self.out_cnt += 1;
        }
    }
    fn removeOutput(self: *ToplevelTrack, out: *c.wl_output) void {
        var i: usize = 0;
        while (i < self.out_cnt) : (i += 1) {
            if (self.outputs[i] == out) {
                self.out_cnt -= 1;
                self.outputs[i] = self.outputs[self.out_cnt];
                self.outputs[self.out_cnt] = null;
                return;
            }
        }
    }
    fn appliesTo(self: *const ToplevelTrack, out: *c.wl_output) bool {
        if (self.out_cnt == 0) return true;
        for (self.outputs[0..self.out_cnt]) |ex| if (ex == out) return true;
        return false;
    }
};
fn onTlTitle(data: ?*anyopaque, _: ?*c.zwlr_foreign_toplevel_handle_v1, s: [*c]const u8) callconv(.c) void {
    const tr: *ToplevelTrack = @ptrCast(@alignCast(data orelse return));
    tr.title_len = if (s != null) core.pathguard.copyToBuf(&tr.title, std.mem.span(s)) else 0;
}
fn onTlAppId(data: ?*anyopaque, _: ?*c.zwlr_foreign_toplevel_handle_v1, s: [*c]const u8) callconv(.c) void {
    const tr: *ToplevelTrack = @ptrCast(@alignCast(data orelse return));
    tr.app_id_len = if (s != null) core.pathguard.copyToBuf(&tr.app_id, std.mem.span(s)) else 0;
}
fn onTlOutEnter(data: ?*anyopaque, _: ?*c.zwlr_foreign_toplevel_handle_v1, out: ?*c.wl_output) callconv(.c) void {
    const tr: *ToplevelTrack = @ptrCast(@alignCast(data orelse return));
    if (out) |o| tr.addOutput(o);
}
fn onTlOutLeave(data: ?*anyopaque, _: ?*c.zwlr_foreign_toplevel_handle_v1, out: ?*c.wl_output) callconv(.c) void {
    const tr: *ToplevelTrack = @ptrCast(@alignCast(data orelse return));
    if (out) |o| tr.removeOutput(o);
}
fn onTlParent(_: ?*anyopaque, _: ?*c.zwlr_foreign_toplevel_handle_v1, _: ?*c.zwlr_foreign_toplevel_handle_v1) callconv(.c) void {}
fn onTlDone(_: ?*anyopaque, _: ?*c.zwlr_foreign_toplevel_handle_v1) callconv(.c) void {}
fn onTlState(data: ?*anyopaque, _: ?*c.zwlr_foreign_toplevel_handle_v1, arr: ?*c.wl_array) callconv(.c) void {
    const tr: *ToplevelTrack = @ptrCast(@alignCast(data orelse return));
    var fs = false;
    var mx = false;
    var mn = false;
    if (arr) |a| {
        const ptr: [*]const u32 = @ptrCast(@alignCast(a.data));
        for (ptr[0 .. a.size / @sizeOf(u32)]) |st| {
            if (st == c.ZWLR_FOREIGN_TOPLEVEL_HANDLE_V1_STATE_FULLSCREEN) fs = true;
            if (st == c.ZWLR_FOREIGN_TOPLEVEL_HANDLE_V1_STATE_MAXIMIZED) mx = true;
            if (st == c.ZWLR_FOREIGN_TOPLEVEL_HANDLE_V1_STATE_MINIMIZED) mn = true;
        }
    }
    if (mn) {
        fs = false;
        mx = false;
    }
    if (fs != tr.fullscreen) {
        if (fs) tr.host.fullscreen_count += 1 else if (tr.host.fullscreen_count > 0) tr.host.fullscreen_count -= 1;
        tr.fullscreen = fs;
    }
    if (mx != tr.maximized) {
        if (mx) tr.host.maximized_count += 1 else if (tr.host.maximized_count > 0) tr.host.maximized_count -= 1;
        tr.maximized = mx;
    }
}
fn onTlClosed(data: ?*anyopaque, h: ?*c.zwlr_foreign_toplevel_handle_v1) callconv(.c) void {
    const tr: *ToplevelTrack = @ptrCast(@alignCast(data orelse return));
    if (tr.fullscreen and tr.host.fullscreen_count > 0) tr.host.fullscreen_count -= 1;
    if (tr.maximized and tr.host.maximized_count > 0) tr.host.maximized_count -= 1;
    for (tr.host.toplevels.items, 0..) |it, idx| {
        if (it == tr) {
            _ = tr.host.toplevels.swapRemove(idx);
            break;
        }
    }
    if (h) |p| c.zwlr_foreign_toplevel_handle_v1_destroy(p);
    tr.host.gpa.destroy(tr);
}
const toplevel_handle_listener: c.zwlr_foreign_toplevel_handle_v1_listener = .{ .title = onTlTitle, .app_id = onTlAppId, .output_enter = onTlOutEnter, .output_leave = onTlOutLeave, .state = onTlState, .done = onTlDone, .closed = onTlClosed, .parent = onTlParent };
fn onTlNew(data: ?*anyopaque, _: ?*c.zwlr_foreign_toplevel_manager_v1, h: ?*c.zwlr_foreign_toplevel_handle_v1) callconv(.c) void {
    const host: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    const tr = host.gpa.create(ToplevelTrack) catch return;
    tr.* = .{ .host = host, .handle = h };
    host.toplevels.append(host.gpa, tr) catch {
        host.gpa.destroy(tr);
        return;
    };
    if (h) |p| _ = c.zwlr_foreign_toplevel_handle_v1_add_listener(p, &toplevel_handle_listener, tr);
}
fn onTlFinished(_: ?*anyopaque, _: ?*c.zwlr_foreign_toplevel_manager_v1) callconv(.c) void {}
const toplevel_mgr_listener: c.zwlr_foreign_toplevel_manager_v1_listener = .{ .toplevel = onTlNew, .finished = onTlFinished };
pub const CapsReport = struct { layer_shell: bool = false, viewporter: bool = false, dmabuf: bool = false, interfaces: u32 = 0 };
pub fn probeCaps() !CapsReport {
    const dpy = WaylandHost.connectDisplay() orelse return error.WaylandConnect;
    defer c.wl_display_disconnect(dpy);
    const reg = c.wl_display_get_registry(dpy) orelse return error.WaylandRegistry;
    defer c.wl_registry_destroy(reg);
    var rep: CapsReport = .{};
    const l: c.wl_registry_listener = .{
        .global = struct {
            fn f(d: ?*anyopaque, _: ?*c.wl_registry, _: u32, ic: [*c]const u8, _: u32) callconv(.c) void {
                const r: *CapsReport = @ptrCast(@alignCast(d orelse return));
                r.interfaces += 1;
                const s = std.mem.span(ic);
                if (std.mem.eql(u8, s, "zwlr_layer_shell_v1")) r.layer_shell = true else if (std.mem.eql(u8, s, "wp_viewporter")) r.viewporter = true else if (std.mem.eql(u8, s, "zwp_linux_dmabuf_v1")) r.dmabuf = true;
            }
        }.f,
        .global_remove = struct {
            fn f(_: ?*anyopaque, _: ?*c.wl_registry, _: u32) callconv(.c) void {}
        }.f,
    };
    _ = c.wl_registry_add_listener(reg, &l, &rep);
    _ = c.wl_display_roundtrip(dpy);
    return rep;
}

fn onSeatCaps(data: ?*anyopaque, seat: ?*c.wl_seat, caps: u32) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    const has_ptr = (caps & 1) != 0; // WL_SEAT_CAPABILITY_POINTER
    if (has_ptr and self.pointer == null) {
        if (c.wl_seat_get_pointer(seat.?)) |p| {
            self.pointer = p;
            _ = c.wl_pointer_add_listener(p, &pointer_listener, self);
        }
    } else if (!has_ptr and self.pointer != null) {
        if (self.seat_version >= 3) c.wl_pointer_release(self.pointer.?);
        self.pointer = null;
        self.ptr_surface = null;
    }
}
fn onSeatName(_: ?*anyopaque, _: ?*c.wl_seat, _: [*c]const u8) callconv(.c) void {}
const seat_listener: c.wl_seat_listener = .{ .capabilities = onSeatCaps, .name = onSeatName };

fn fixedToF64(v: i32) f64 {
    return @as(f64, @floatFromInt(v)) / 256.0;
}
fn onPtrEnter(data: ?*anyopaque, _: ?*c.wl_pointer, _: u32, surface: ?*c.wl_surface, sx_i: i32, sy_i: i32) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    const sx = fixedToF64(sx_i);
    const sy = fixedToF64(sy_i);
    self.ptr_surface = surface;
    self.ptr_x = sx;
    self.ptr_y = sy;
    self.ptrFire(0, sx, sy, 0, 0, 0, 0);
}
fn onPtrLeave(data: ?*anyopaque, _: ?*c.wl_pointer, _: u32, surface: ?*c.wl_surface) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    if (surface == self.ptr_surface) {
        self.ptrFire(1, self.ptr_x, self.ptr_y, 0, 0, 0, 0);
        self.ptr_surface = null;
    }
}
fn onPtrMotion(data: ?*anyopaque, _: ?*c.wl_pointer, time: u32, sx_i: i32, sy_i: i32) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    if (self.ptr_surface == null) return;
    const sx = fixedToF64(sx_i);
    const sy = fixedToF64(sy_i);
    const dx = sx - self.ptr_x;
    const dy = sy - self.ptr_y;
    self.ptr_x = sx;
    self.ptr_y = sy;
    self.ptrFire(2, sx, sy, 0, time, dx, dy);
}
fn onPtrButton(data: ?*anyopaque, _: ?*c.wl_pointer, _: u32, time: u32, button: u32, state: u32) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    if (self.ptr_surface == null) return;
    // wl BTN_LEFT(272)->WPE 1, BTN_RIGHT(273)->3, BTN_MIDDLE(274)->2
    const wb: u32 = switch (button) {
        272 => 1,
        273 => 3,
        274 => 2,
        else => 1,
    };
    self.ptrFire(if (state == 1) @as(u8, 3) else 4, self.ptr_x, self.ptr_y, wb, time, 0, 0); // PRESSED=1
}
fn onPtrAxis(data: ?*anyopaque, _: ?*c.wl_pointer, time: u32, axis: u32, value_i: i32) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    if (self.ptr_surface == null or self.seat_version >= 8) return; // >=8 uses axis_value120
    const value = fixedToF64(value_i);
    if (axis == 0) self.ptrFire(5, self.ptr_x, self.ptr_y, 0, time, 0, value) else self.ptrFire(5, self.ptr_x, self.ptr_y, 0, time, value, 0);
}
fn onPtrAxis120(data: ?*anyopaque, _: ?*c.wl_pointer, axis: u32, value120: i32) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    if (self.ptr_surface == null) return;
    const d: f64 = @floatFromInt(value120);
    const dv = d / 120.0;
    if (axis == 0) self.ptrFire(5, self.ptr_x, self.ptr_y, 0, 0, 0, dv) else self.ptrFire(5, self.ptr_x, self.ptr_y, 0, 0, dv, 0);
}
fn onPtrFrame(_: ?*anyopaque, _: ?*c.wl_pointer) callconv(.c) void {}
fn onPtrAxisSrcFn(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32) callconv(.c) void {}
fn onPtrAxisStopFn(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: u32) callconv(.c) void {}
fn onPtrAxisDiscreteFn(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: i32) callconv(.c) void {}
fn onPtrAxisRelDirFn(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: u32) callconv(.c) void {}
fn onPtrWarp(data: ?*anyopaque, _: ?*c.wl_pointer, sx_i: i32, sy_i: i32) callconv(.c) void {
    const self: *WaylandHost = @ptrCast(@alignCast(data orelse return));
    if (self.ptr_surface == null) return;
    const sx = fixedToF64(sx_i);
    const sy = fixedToF64(sy_i);
    const dx = sx - self.ptr_x;
    const dy = sy - self.ptr_y;
    self.ptr_x = sx;
    self.ptr_y = sy;
    self.ptrFire(2, sx, sy, 0, 0, dx, dy);
}
const pointer_listener: c.wl_pointer_listener = .{
    .enter = onPtrEnter,
    .leave = onPtrLeave,
    .motion = onPtrMotion,
    .button = onPtrButton,
    .axis = onPtrAxis,
    .frame = onPtrFrame,
    .axis_source = onPtrAxisSrcFn,
    .axis_stop = onPtrAxisStopFn,
    .axis_discrete = onPtrAxisDiscreteFn,
    .axis_value120 = onPtrAxis120,
    .axis_relative_direction = onPtrAxisRelDirFn,
    .warp = onPtrWarp,
};

const registry_listener: c.wl_registry_listener = .{
    .global = onRegistryGlobal,
    .global_remove = onRegistryRemove,
};
