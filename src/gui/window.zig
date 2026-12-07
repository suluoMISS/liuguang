// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const zui = @import("zui");
const core = @import("core");
const text_mod = @import("text.zig");
const ui_mod = @import("ui.zig");
const virtual = @import("virtual.zig");
extern "c" fn malloc_trim(pad: usize) c_int;
pub const Event = union(enum) {
    hover: u32,
    press: struct { id: u32, button: u32, x: f32, y: f32 },
    release: struct { id: u32, button: u32, x: f32, y: f32 },
    motion: struct { x: f32, y: f32 },
    scroll: struct { dy: f32, lines: f32, wheel: bool, x: f32, y: f32 },
    key: struct { sym: u32, ctrl: bool, text: []const u8 },
    ime_commit: []const u8,
    ime_preedit: []const u8,
    resized: struct { w: u32, h: u32 },
};
const AxisAccum = struct {
    dy: f32 = 0,
    discrete: f32 = 0,
    wide: f32 = 0,
    has_wide: bool = false,
    source: u32 = 99,
    pending: bool = false,
};
pub const Window = struct {
    gpa: std.mem.Allocator,
    display: *c.wl_display,
    registry: *c.wl_registry,
    compositor: ?*c.wl_compositor = null,
    wm_base: ?*c.xdg_wm_base = null,
    deco_mgr: ?*c.zxdg_decoration_manager_v1 = null,
    viewporter: ?*c.wp_viewporter = null,
    frac_mgr: ?*c.wp_fractional_scale_manager_v1 = null,
    bg_effect_mgr: ?*c.ext_background_effect_manager_v1 = null,
    cursor_mgr: ?*c.wp_cursor_shape_manager_v1 = null,
    ti_mgr: ?*c.zwp_text_input_manager_v3 = null,
    text_input: ?*c.zwp_text_input_v3 = null,
    ime_buf: [128]u8 = @splat(0),
    ime_len: usize = 0,
    preedit_buf: [128]u8 = @splat(0),
    preedit_len: usize = 0,
    preedit_seen: bool = false,
    ime_rect_x: i32 = 0,
    ime_rect_y: i32 = 0,
    ime_rect_w: i32 = 0,
    ime_rect_h: i32 = 0,
    ime_active: bool = false,
    seat: ?*c.wl_seat = null,
    seat_version: u32 = 0,
    pointer: ?*c.wl_pointer = null,
    keyboard: ?*c.wl_keyboard = null,
    cursor_dev: ?*c.wp_cursor_shape_device_v1 = null,
    xkb_ctx: ?*c.xkb_context = null,
    xkb_keymap: ?*c.xkb_keymap = null,
    xkb_state: ?*c.xkb_state = null,
    surface: ?*c.wl_surface = null,
    xdg_surface: ?*c.xdg_surface = null,
    toplevel: ?*c.xdg_toplevel = null,
    deco: ?*c.zxdg_toplevel_decoration_v1 = null,
    viewport: ?*c.wp_viewport = null,
    frac_scale: ?*c.wp_fractional_scale_v1 = null,
    bg_effect: ?*c.ext_background_effect_surface_v1 = null,
    frame_cb: ?*c.wl_callback = null,
    atlas: ?*zui.Atlas = null,
    canvas: ?*zui.Canvas = null,
    text: text_mod.TextEngine,
    hits: std.ArrayList(ui_mod.Hit) = .empty,
    width: u32,
    height: u32,
    pending_w: u32 = 0,
    pending_h: u32 = 0,
    scale: f32 = 1.0,
    configured: bool = false,
    open: bool = true,
    maximized: bool = false,
    dirty: bool = true,
    gpu_dirty: bool = false,
    more: bool = false,
    dragging: bool = false,
    frosted: bool = false,
    frosted_applied: ?bool = null,
    hover_id: u32 = 0,
    pointer_x: f32 = 0,
    pointer_y: f32 = 0,
    last_serial: u32 = 0,
    ctrl_down: bool = false,
    axis: AxisAccum = .{},
    scroll_drifts: [virtual.SLOT_COUNT]f32 = @splat(0.0),
    pending_events: std.ArrayList(Event) = .empty,
    text_buf: [64]u8 = undefined,
    pub fn create(gpa: std.mem.Allocator, width: u32, height: u32, frosted: bool) !*Window {
        const dpy = c.wl_display_connect(null) orelse blk: {
            var sbuf: [64]u8 = undefined;
            if (core.proc.discoverWaylandSocketBuf(&sbuf)) |sock| {
                break :blk c.wl_display_connect(sock.ptr);
            }
            break :blk null;
        } orelse return error.WaylandConnect;
        errdefer c.wl_display_disconnect(dpy);
        const reg = c.wl_display_get_registry(dpy) orelse return error.WaylandRegistry;
        const w = try gpa.create(Window);
        errdefer gpa.destroy(w);
        w.* = .{
            .gpa = gpa,
            .display = dpy,
            .registry = reg,
            .text = try text_mod.TextEngine.init(gpa),
            .width = width,
            .height = height,
            .frosted = frosted,
        };
        w.xkb_ctx = c.xkb_context_new(c.XKB_CONTEXT_NO_FLAGS);
        _ = c.wl_registry_add_listener(reg, &reg_listener, w);
        _ = c.wl_display_roundtrip(dpy);
        _ = c.wl_display_roundtrip(dpy);
        const comp = w.compositor orelse return error.NoCompositor;
        const wm = w.wm_base orelse return error.NoXdgWmBase;
        const surf = c.wl_compositor_create_surface(comp) orelse return error.NoSurface;
        w.surface = surf;
        if (w.viewporter) |vp| w.viewport = c.wp_viewporter_get_viewport(vp, surf);
        if (w.frac_mgr) |fm| {
            w.frac_scale = c.wp_fractional_scale_manager_v1_get_fractional_scale(fm, surf);
            if (w.frac_scale) |fs| _ = c.wp_fractional_scale_v1_add_listener(fs, &frac_listener, w);
        }
        if (w.bg_effect_mgr) |bm| {
            w.bg_effect = c.ext_background_effect_manager_v1_get_background_effect(bm, surf);
        }
        const xs = c.xdg_wm_base_get_xdg_surface(wm, surf) orelse return error.NoXdgSurface;
        w.xdg_surface = xs;
        _ = c.xdg_surface_add_listener(xs, &xdg_surf_listener, w);
        const tl = c.xdg_surface_get_toplevel(xs) orelse return error.NoToplevel;
        w.toplevel = tl;
        _ = c.xdg_toplevel_add_listener(tl, &toplevel_listener, w);
        c.xdg_toplevel_set_app_id(tl, "io.github.suluoMISS.Liuguang");
        c.xdg_toplevel_set_title(tl, "Liuguang");
        c.xdg_toplevel_set_min_size(tl, 720, 480);
        if (w.deco_mgr) |dm| {
            w.deco = c.zxdg_decoration_manager_v1_get_toplevel_decoration(dm, tl);
            if (w.deco) |d| c.zxdg_toplevel_decoration_v1_set_mode(d, c.ZXDG_TOPLEVEL_DECORATION_V1_MODE_CLIENT_SIDE);
        }
        w.applyBackdropState();
        c.wl_surface_commit(surf);
        _ = c.wl_display_roundtrip(dpy);
        return w;
    }
    pub fn deinit(self: *Window) void {
        if (self.frame_cb) |cb| c.wl_callback_destroy(cb);
        if (self.canvas) |cv| cv.close();
        if (self.atlas) |at| at.close();
        self.text.deinit();
        self.hits.deinit(self.gpa);
        self.pending_events.deinit(self.gpa);
        if (self.bg_effect) |p| c.ext_background_effect_surface_v1_destroy(p);
        if (self.deco) |p| c.zxdg_toplevel_decoration_v1_destroy(p);
        if (self.toplevel) |p| c.xdg_toplevel_destroy(p);
        if (self.xdg_surface) |p| c.xdg_surface_destroy(p);
        if (self.frac_scale) |p| c.wp_fractional_scale_v1_destroy(p);
        if (self.viewport) |p| c.wp_viewport_destroy(p);
        if (self.surface) |p| c.wl_surface_destroy(p);
        if (self.cursor_dev) |p| c.wp_cursor_shape_device_v1_destroy(p);
        if (self.text_input) |p| c.zwp_text_input_v3_destroy(p);
        if (self.ti_mgr) |p| c.zwp_text_input_manager_v3_destroy(p);
        if (self.pointer) |p| c.wl_pointer_destroy(p);
        if (self.keyboard) |p| c.wl_keyboard_destroy(p);
        if (self.seat) |p| c.wl_seat_destroy(p);
        if (self.xkb_state) |p| c.xkb_state_unref(p);
        if (self.xkb_keymap) |p| c.xkb_keymap_unref(p);
        if (self.xkb_ctx) |p| c.xkb_context_unref(p);
        if (self.cursor_mgr) |p| c.wp_cursor_shape_manager_v1_destroy(p);
        if (self.bg_effect_mgr) |p| c.ext_background_effect_manager_v1_destroy(p);
        if (self.frac_mgr) |p| c.wp_fractional_scale_manager_v1_destroy(p);
        if (self.viewporter) |p| c.wp_viewporter_destroy(p);
        if (self.deco_mgr) |p| c.zxdg_decoration_manager_v1_destroy(p);
        if (self.wm_base) |p| c.xdg_wm_base_destroy(p);
        if (self.compositor) |p| c.wl_compositor_destroy(p);
        c.wl_registry_destroy(self.registry);
        c.wl_display_disconnect(self.display);
        self.gpa.destroy(self);
    }
    pub fn fd(self: *const Window) i32 {
        return c.wl_display_get_fd(self.display);
    }
    pub fn flush(self: *Window) void {
        _ = c.wl_display_flush(self.display);
    }
    pub fn prepareRead(self: *Window) bool {
        while (c.wl_display_prepare_read(self.display) != 0) {
            if (c.wl_display_dispatch_pending(self.display) < 0) return false;
        }
        _ = c.wl_display_flush(self.display);
        return true;
    }
    pub fn readAndDispatch(self: *Window) bool {
        if (c.wl_display_read_events(self.display) < 0) return false;
        return c.wl_display_dispatch_pending(self.display) >= 0;
    }
    pub fn cancelRead(self: *Window) void {
        c.wl_display_cancel_read(self.display);
    }
    pub fn setFrostedGlass(self: *Window, on: bool) void {
        if (self.frosted == on and self.frosted_applied != null) return;
        self.frosted = on;
        self.applyBackdropState();
        self.dirty = true;
    }
    /// Updates Wayland opaque region + ext-background-effect-v1 blur region in 1 frame.
    /// Crucial Hyprland rule: when ext_background_effect_surface_v1 exists, blur is active
    /// iff blur_region is non-empty!
    pub fn applyBackdropState(self: *Window) void {
        const comp = self.compositor orelse return;
        const surf = self.surface orelse return;
        self.frosted_applied = self.frosted;
        if (self.frosted) {
            c.wl_surface_set_opaque_region(surf, null);
            if (self.bg_effect) |eff| {
                if (c.wl_compositor_create_region(comp)) |reg| {
                    c.wl_region_add(reg, 0, 0, @intCast(self.width), @intCast(self.height));
                    c.ext_background_effect_surface_v1_set_blur_region(eff, reg);
                    c.wl_region_destroy(reg);
                }
            }
        } else {
            if (c.wl_compositor_create_region(comp)) |reg| {
                c.wl_region_add(reg, 0, 0, @intCast(self.width), @intCast(self.height));
                c.wl_surface_set_opaque_region(surf, reg);
                c.wl_region_destroy(reg);
            }
            if (self.bg_effect) |eff| {
                c.ext_background_effect_surface_v1_set_blur_region(eff, null);
            }
        }
    }
    pub fn ensureCanvas(self: *Window) ?*zui.Canvas {
        if (!self.configured or self.surface == null) return null;
        if (self.canvas) |cv| return cv;
        const phys_w: u32 = @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(self.width)) * self.scale))));
        const phys_h: u32 = @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(self.height)) * self.scale))));
        const at = self.atlas orelse (zui.Atlas.open(self.gpa, self.display) catch return null);
        self.atlas = at;
        const cv = zui.Canvas.openShared(
            self.gpa,
            at,
            .{ .display = self.display, .window = self.surface.? },
            .{ .width = phys_w, .height = phys_h, .scale = self.scale },
            .{ .present = .mailbox, .images = 2, .spare = false },
        ) catch return null;
        self.canvas = cv;
        self.text.setScale(at, self.scale);
        if (self.viewport) |vp| c.wp_viewport_set_destination(vp, @intCast(self.width), @intCast(self.height));
        return cv;
    }
    pub fn presentFrame(self: *Window, now_ns: u64, bg: zui.Color) bool {
        const cv = self.ensureCanvas() orelse return false;
        // Register wl_surface_frame BEFORE cv.frame() commits the swapchain buffer (matches Ryn linux.zig)
        // so every committed frame is VSync-paced without extra empty commits or FIFO acquire stalls.
        const armed_cb = self.frame_cb == null and self.surface != null;
        if (armed_cb) {
            self.frame_cb = c.wl_surface_frame(self.surface.?);
            if (self.frame_cb) |cb| _ = c.wl_callback_add_listener(cb, &frame_cb_listener, self);
        }
        const shown = cv.frame(now_ns, bg);
        self.more = shown.more;
        if (shown.drawn or !cv.target.changed()) {
            self.dirty = false;
            self.gpu_dirty = false;
        }
        if (!shown.drawn and armed_cb and self.frame_cb != null) {
            c.wl_callback_destroy(self.frame_cb.?);
            self.frame_cb = null;
        }
        self.flush();
        return shown.drawn;
    }
    /// Runs off the scroll hot path (called from an idle timer ~800ms after activity stops).
    pub fn idleTrim(self: *Window) void {
        if (self.canvas) |cv| {
            cv.pictureTrim(16 << 20);
            cv.trim();
        }
        self.text.trimIdle();
        _ = malloc_trim(0);
    }
    pub fn startMove(self: *Window) void {
        if (self.toplevel != null and self.seat != null) {
            c.xdg_toplevel_move(self.toplevel.?, self.seat.?, self.last_serial);
        }
    }
    pub fn setImeActive(self: *Window, active: bool) void {
        if (self.ime_active == active) return;
        self.ime_active = active;
        if (!active) {
            self.preedit_len = 0;
            self.preedit_seen = false;
            self.ime_rect_w = 0;
            self.ime_rect_h = 0;
        }
        const ti = self.text_input orelse return;
        if (active) {
            c.zwp_text_input_v3_enable(ti);
            c.zwp_text_input_v3_set_content_type(ti, c.ZWP_TEXT_INPUT_V3_CONTENT_HINT_NONE, c.ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_NORMAL);
        } else {
            c.zwp_text_input_v3_disable(ti);
        }
        c.zwp_text_input_v3_commit(ti);
    }
    pub fn setImeCursorRect(self: *Window, x: i32, y: i32, w: i32, h: i32) void {
        if (!self.ime_active) return;
        if (self.ime_rect_x == x and self.ime_rect_y == y and self.ime_rect_w == w and self.ime_rect_h == h) return;
        self.ime_rect_x = x;
        self.ime_rect_y = y;
        self.ime_rect_w = w;
        self.ime_rect_h = h;
        const ti = self.text_input orelse return;
        c.zwp_text_input_v3_set_cursor_rectangle(ti, x, y, w, h);
        c.zwp_text_input_v3_commit(ti);
    }
    pub fn setTitle(self: *Window, title: [:0]const u8) void {
        if (self.toplevel) |tl| c.xdg_toplevel_set_title(tl, title.ptr);
    }
    pub fn setMaximized(self: *Window, want: bool) void {
        if (self.toplevel) |tl| {
            if (want) c.xdg_toplevel_set_maximized(tl) else c.xdg_toplevel_unset_maximized(tl);
        }
    }
    pub fn toggleMaximize(self: *Window) void {
        self.setMaximized(!self.maximized);
    }
    pub fn minimize(self: *Window) void {
        if (self.toplevel) |tl| c.xdg_toplevel_set_minimized(tl);
    }
    pub fn hitTest(self: *const Window, x: f32, y: f32) u32 {
        var i = self.hits.items.len;
        while (i > 0) {
            i -= 1;
            const h = &self.hits.items[i];
            if (h.clip) |cl| {
                if (x < cl.x or x > cl.x + cl.w or y < cl.y or y > cl.y + cl.h) continue;
            }
            const dy = if (h.scroll_slot != .none) self.scroll_drifts[h.scroll_slot.idx()] else 0.0;
            const r = h.rect;
            if (x >= r.x and x <= r.x + r.w and y >= r.y + dy and y <= r.y + dy + r.h) {
                return h.id;
            }
        }
        return 0;
    }
    pub fn refreshHover(self: *Window) bool {
        const hid = self.hitTest(self.pointer_x, self.pointer_y);
        if (hid == self.hover_id) return false;
        self.hover_id = hid;
        return true;
    }
    fn applyResize(self: *Window) void {
        const phys_w: u32 = @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(self.width)) * self.scale))));
        const phys_h: u32 = @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(self.height)) * self.scale))));
        if (self.viewport) |vp| c.wp_viewport_set_destination(vp, @intCast(self.width), @intCast(self.height));
        if (self.canvas) |cv| {
            cv.resize(.{ .width = phys_w, .height = phys_h, .scale = self.scale });
            if (self.atlas) |at| self.text.setScale(at, self.scale);
            cv.damage(.{ .x = 0, .y = 0, .w = @floatFromInt(self.width), .h = @floatFromInt(self.height) });
        }
        self.applyBackdropState();
        self.dirty = true;
    }
};
fn onFrameDone(data: ?*anyopaque, cb: ?*c.wl_callback, _: u32) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    if (cb) |p| c.wl_callback_destroy(p);
    w.frame_cb = null;
}
const frame_cb_listener: c.wl_callback_listener = .{ .done = onFrameDone };
fn onWmPing(_: ?*anyopaque, wm: ?*c.xdg_wm_base, serial: u32) callconv(.c) void {
    c.xdg_wm_base_pong(wm, serial);
}
const wm_listener: c.xdg_wm_base_listener = .{ .ping = onWmPing };
fn onXdgConfigure(data: ?*anyopaque, xs: ?*c.xdg_surface, serial: u32) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    c.xdg_surface_ack_configure(xs, serial);
    var changed = !w.configured;
    w.configured = true;
    if (w.pending_w > 0 and w.pending_h > 0 and (w.pending_w != w.width or w.pending_h != w.height)) {
        w.width = w.pending_w;
        w.height = w.pending_h;
        changed = true;
        w.pending_events.append(w.gpa, .{ .resized = .{ .w = w.width, .h = w.height } }) catch {};
    }
    if (changed) w.applyResize();
}
const xdg_surf_listener: c.xdg_surface_listener = .{ .configure = onXdgConfigure };
fn onTlConfigure(data: ?*anyopaque, _: ?*c.xdg_toplevel, width: i32, height: i32, states: ?*c.wl_array) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    if (width > 0) w.pending_w = @intCast(width);
    if (height > 0) w.pending_h = @intCast(height);
    w.maximized = false;
    if (states) |arr| {
        const ptr: [*]const u32 = @ptrCast(@alignCast(arr.data));
        const n = arr.size / @sizeOf(u32);
        for (ptr[0..n]) |st| {
            if (st == c.XDG_TOPLEVEL_STATE_MAXIMIZED) w.maximized = true;
        }
    }
}
fn onTlClose(data: ?*anyopaque, _: ?*c.xdg_toplevel) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    w.open = false;
}
fn onTlBounds(_: ?*anyopaque, _: ?*c.xdg_toplevel, _: i32, _: i32) callconv(.c) void {}
fn onTlCaps(_: ?*anyopaque, _: ?*c.xdg_toplevel, _: ?*c.wl_array) callconv(.c) void {}
const toplevel_listener: c.xdg_toplevel_listener = .{ .configure = onTlConfigure, .close = onTlClose, .configure_bounds = onTlBounds, .wm_capabilities = onTlCaps };
fn onFracScale(data: ?*anyopaque, _: ?*c.wp_fractional_scale_v1, scale_120: u32) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    if (scale_120 == 0) return;
    const ns = @as(f32, @floatFromInt(scale_120)) / 120.0;
    if (@abs(ns - w.scale) > 0.01) {
        w.scale = ns;
        w.applyResize();
    }
}
const frac_listener: c.wp_fractional_scale_v1_listener = .{ .preferred_scale = onFracScale };
fn onPtrEnter(data: ?*anyopaque, _: ?*c.wl_pointer, serial: u32, _: ?*c.wl_surface, sx: c.wl_fixed_t, sy: c.wl_fixed_t) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    w.last_serial = serial;
    w.pointer_x = @floatCast(c.wl_fixed_to_double(sx));
    w.pointer_y = @floatCast(c.wl_fixed_to_double(sy));
    if (w.cursor_dev) |cd| c.wp_cursor_shape_device_v1_set_shape(cd, serial, c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
    const hid = w.hitTest(w.pointer_x, w.pointer_y);
    if (hid != w.hover_id) {
        w.hover_id = hid;
        w.dirty = true;
        w.pending_events.append(w.gpa, .{ .hover = hid }) catch {};
    }
}
fn onPtrLeave(data: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: ?*c.wl_surface) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    if (w.hover_id != 0) {
        w.hover_id = 0;
        w.dirty = true;
        w.pending_events.append(w.gpa, .{ .hover = 0 }) catch {};
    }
}
fn onPtrMotion(data: ?*anyopaque, _: ?*c.wl_pointer, _: u32, sx: c.wl_fixed_t, sy: c.wl_fixed_t) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    w.pointer_x = @floatCast(c.wl_fixed_to_double(sx));
    w.pointer_y = @floatCast(c.wl_fixed_to_double(sy));
    if (w.dragging) {
        w.pending_events.append(w.gpa, .{ .motion = .{ .x = w.pointer_x, .y = w.pointer_y } }) catch {};
        return;
    }
    const hid = w.hitTest(w.pointer_x, w.pointer_y);
    if (hid != w.hover_id) {
        w.hover_id = hid;
        w.dirty = true;
        w.pending_events.append(w.gpa, .{ .hover = hid }) catch {};
    }
}
fn onPtrButton(data: ?*anyopaque, _: ?*c.wl_pointer, serial: u32, _: u32, button: u32, state: u32) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    w.last_serial = serial;
    const id = w.hitTest(w.pointer_x, w.pointer_y);
    if (state == c.WL_POINTER_BUTTON_STATE_PRESSED) {
        w.pending_events.append(w.gpa, .{ .press = .{ .id = id, .button = button, .x = w.pointer_x, .y = w.pointer_y } }) catch {};
    } else {
        w.pending_events.append(w.gpa, .{ .release = .{ .id = id, .button = button, .x = w.pointer_x, .y = w.pointer_y } }) catch {};
    }
}
fn onPtrAxis(data: ?*anyopaque, _: ?*c.wl_pointer, _: u32, axis: u32, value: c.wl_fixed_t) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    if (axis != c.WL_POINTER_AXIS_VERTICAL_SCROLL or value == 0) return;
    w.axis.dy += @floatCast(c.wl_fixed_to_double(value));
    w.axis.pending = true;
    if (w.seat_version < 5) onPtrFrame(data, null);
}
fn onPtrAxisSource(data: ?*anyopaque, _: ?*c.wl_pointer, source: u32) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    w.axis.source = source;
}
fn onPtrAxisDiscrete(data: ?*anyopaque, _: ?*c.wl_pointer, axis: u32, value: i32) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    if (axis != c.WL_POINTER_AXIS_VERTICAL_SCROLL) return;
    w.axis.discrete += @floatFromInt(value);
    w.axis.pending = true;
}
fn onPtrAxisValue120(data: ?*anyopaque, _: ?*c.wl_pointer, axis: u32, value: i32) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    if (axis != c.WL_POINTER_AXIS_VERTICAL_SCROLL) return;
    w.axis.wide += @as(f32, @floatFromInt(value)) / 120.0;
    w.axis.has_wide = true;
    w.axis.pending = true;
}
fn onPtrFrame(data: ?*anyopaque, _: ?*c.wl_pointer) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    if (!w.axis.pending) return;
    const a = w.axis;
    w.axis = .{};
    const lines = if (a.has_wide) a.wide else a.discrete;
    const wheel = a.source == 0 or a.source == 3 or a.has_wide or a.discrete != 0.0;
    w.pending_events.append(w.gpa, .{ .scroll = .{
        .dy = a.dy,
        .lines = lines,
        .wheel = wheel,
        .x = w.pointer_x,
        .y = w.pointer_y,
    } }) catch {};
}
fn onPtrU32U32(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: u32) callconv(.c) void {}
const pointer_listener: c.wl_pointer_listener = .{
    .enter = onPtrEnter,
    .leave = onPtrLeave,
    .motion = onPtrMotion,
    .button = onPtrButton,
    .axis = onPtrAxis,
    .frame = onPtrFrame,
    .axis_source = onPtrAxisSource,
    .axis_stop = onPtrU32U32,
    .axis_discrete = onPtrAxisDiscrete,
    .axis_value120 = onPtrAxisValue120,
    .axis_relative_direction = onPtrU32U32,
};
fn onKbKeymap(data: ?*anyopaque, _: ?*c.wl_keyboard, format: u32, fd_in: i32, size: u32) callconv(.c) void {
    defer _ = linux.close(fd_in);
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    if (format != c.WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1 or size == 0) return;
    const m = linux.mmap(null, size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd_in, 0);
    if (linux.errno(m) != .SUCCESS) return;
    defer _ = linux.munmap(@ptrFromInt(m), size);
    const km = c.xkb_keymap_new_from_string(w.xkb_ctx, @ptrFromInt(m), c.XKB_KEYMAP_FORMAT_TEXT_V1, c.XKB_KEYMAP_COMPILE_NO_FLAGS) orelse return;
    if (w.xkb_state) |s| c.xkb_state_unref(s);
    if (w.xkb_keymap) |k| c.xkb_keymap_unref(k);
    w.xkb_keymap = km;
    w.xkb_state = c.xkb_state_new(km);
}
fn onKbEnter(_: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, _: ?*c.wl_surface, _: ?*c.wl_array) callconv(.c) void {}
fn onKbLeave(_: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, _: ?*c.wl_surface) callconv(.c) void {}
fn onKbKey(data: ?*anyopaque, _: ?*c.wl_keyboard, serial: u32, _: u32, key: u32, state: u32) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    w.last_serial = serial;
    if (state != c.WL_KEYBOARD_KEY_STATE_PRESSED) return;
    const st = w.xkb_state orelse return;
    const sym = c.xkb_state_key_get_one_sym(st, key + 8);
    const n = c.xkb_state_key_get_utf8(st, key + 8, &w.text_buf[0], w.text_buf.len);
    const txt = if (n > 0) w.text_buf[0..@intCast(n)] else "";
    w.pending_events.append(w.gpa, .{ .key = .{ .sym = sym, .ctrl = w.ctrl_down, .text = txt } }) catch {};
    w.dirty = true;
}
fn onKbMods(data: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, dep: u32, lat: u32, loc: u32, grp: u32) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    const st = w.xkb_state orelse return;
    _ = c.xkb_state_update_mask(st, dep, lat, loc, 0, 0, grp);
    w.ctrl_down = c.xkb_state_mod_name_is_active(st, "Control", c.XKB_STATE_MODS_EFFECTIVE) > 0;
}
fn onKbRepeat(_: ?*anyopaque, _: ?*c.wl_keyboard, _: i32, _: i32) callconv(.c) void {}
const kb_listener: c.wl_keyboard_listener = .{ .keymap = onKbKeymap, .enter = onKbEnter, .leave = onKbLeave, .key = onKbKey, .modifiers = onKbMods, .repeat_info = onKbRepeat };
fn onTiEnter(_: ?*anyopaque, _: ?*c.zwp_text_input_v3, _: ?*c.wl_surface) callconv(.c) void {}
fn onTiLeave(data: ?*anyopaque, _: ?*c.zwp_text_input_v3, _: ?*c.wl_surface) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    if (w.preedit_len > 0) {
        w.preedit_len = 0;
        w.preedit_seen = false;
        w.pending_events.append(w.gpa, .{ .ime_preedit = "" }) catch {};
        w.dirty = true;
    }
}
fn onTiPreedit(data: ?*anyopaque, _: ?*c.zwp_text_input_v3, txt_c: [*c]const u8, _: i32, _: i32) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    w.preedit_len = if (txt_c != null) core.pathguard.copyToBuf(&w.preedit_buf, std.mem.span(txt_c)) else 0;
    w.preedit_seen = true;
}
fn onTiDel(_: ?*anyopaque, _: ?*c.zwp_text_input_v3, _: u32, _: u32) callconv(.c) void {}
fn onTiCommit(data: ?*anyopaque, _: ?*c.zwp_text_input_v3, txt_c: [*c]const u8) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    if (txt_c == null) return;
    w.ime_len = core.pathguard.copyToBuf(&w.ime_buf, std.mem.span(txt_c));
}
fn onTiDone(data: ?*anyopaque, _: ?*c.zwp_text_input_v3, _: u32) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    if (w.ime_len > 0) {
        w.pending_events.append(w.gpa, .{ .ime_commit = w.ime_buf[0..w.ime_len] }) catch {};
        w.ime_len = 0;
        w.dirty = true;
    }
    if (w.preedit_seen) {
        w.preedit_seen = false;
        w.pending_events.append(w.gpa, .{ .ime_preedit = w.preedit_buf[0..w.preedit_len] }) catch {};
        w.dirty = true;
    } else if (w.preedit_len > 0) {
        w.preedit_len = 0;
        w.pending_events.append(w.gpa, .{ .ime_preedit = "" }) catch {};
        w.dirty = true;
    }
}
const ti_listener: c.zwp_text_input_v3_listener = .{
    .enter = onTiEnter,
    .leave = onTiLeave,
    .preedit_string = onTiPreedit,
    .commit_string = onTiCommit,
    .delete_surrounding_text = onTiDel,
    .done = onTiDone,
};
fn onSeatCaps(data: ?*anyopaque, seat: ?*c.wl_seat, caps: u32) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    if ((caps & c.WL_SEAT_CAPABILITY_POINTER) != 0 and w.pointer == null) {
        w.pointer = c.wl_seat_get_pointer(seat);
        if (w.pointer) |p| {
            _ = c.wl_pointer_add_listener(p, &pointer_listener, w);
            if (w.cursor_mgr) |cm| w.cursor_dev = c.wp_cursor_shape_manager_v1_get_pointer(cm, p);
        }
    }
    if ((caps & c.WL_SEAT_CAPABILITY_KEYBOARD) != 0 and w.keyboard == null) {
        w.keyboard = c.wl_seat_get_keyboard(seat);
        if (w.keyboard) |k| _ = c.wl_keyboard_add_listener(k, &kb_listener, w);
    }
    if (w.text_input == null and w.ti_mgr != null and seat != null) {
        w.text_input = c.zwp_text_input_manager_v3_get_text_input(w.ti_mgr.?, seat.?);
        if (w.text_input) |ti| _ = c.zwp_text_input_v3_add_listener(ti, &ti_listener, w);
    }
}
fn onSeatName(_: ?*anyopaque, _: ?*c.wl_seat, _: [*c]const u8) callconv(.c) void {}
const seat_listener: c.wl_seat_listener = .{ .capabilities = onSeatCaps, .name = onSeatName };
fn onRegGlobal(data: ?*anyopaque, reg: ?*c.wl_registry, name: u32, iface_c: [*c]const u8, ver: u32) callconv(.c) void {
    const w: *Window = @ptrCast(@alignCast(data orelse return));
    const iface = std.mem.span(iface_c);
    if (std.mem.eql(u8, iface, "wl_compositor")) w.compositor = @ptrCast(c.wl_registry_bind(reg, name, &c.wl_compositor_interface, @min(ver, 5))) else if (std.mem.eql(u8, iface, "xdg_wm_base")) {
        w.wm_base = @ptrCast(c.wl_registry_bind(reg, name, &c.xdg_wm_base_interface, @min(ver, 6)));
        if (w.wm_base) |wm| _ = c.xdg_wm_base_add_listener(wm, &wm_listener, w);
    } else if (std.mem.eql(u8, iface, "zxdg_decoration_manager_v1")) w.deco_mgr = @ptrCast(c.wl_registry_bind(reg, name, &c.zxdg_decoration_manager_v1_interface, 1)) else if (std.mem.eql(u8, iface, "wp_viewporter")) w.viewporter = @ptrCast(c.wl_registry_bind(reg, name, &c.wp_viewporter_interface, 1)) else if (std.mem.eql(u8, iface, "wp_fractional_scale_manager_v1")) w.frac_mgr = @ptrCast(c.wl_registry_bind(reg, name, &c.wp_fractional_scale_manager_v1_interface, 1)) else if (std.mem.eql(u8, iface, "ext_background_effect_manager_v1")) w.bg_effect_mgr = @ptrCast(c.wl_registry_bind(reg, name, &c.ext_background_effect_manager_v1_interface, 1)) else if (std.mem.eql(u8, iface, "wp_cursor_shape_manager_v1")) w.cursor_mgr = @ptrCast(c.wl_registry_bind(reg, name, &c.wp_cursor_shape_manager_v1_interface, 1)) else if (std.mem.eql(u8, iface, "zwp_text_input_manager_v3")) w.ti_mgr = @ptrCast(c.wl_registry_bind(reg, name, &c.zwp_text_input_manager_v3_interface, 1)) else if (std.mem.eql(u8, iface, "wl_seat")) {
        w.seat_version = @min(ver, 8);
        w.seat = @ptrCast(c.wl_registry_bind(reg, name, &c.wl_seat_interface, w.seat_version));
        if (w.seat) |s| _ = c.wl_seat_add_listener(s, &seat_listener, w);
    }
}
fn onRegRemove(_: ?*anyopaque, _: ?*c.wl_registry, _: u32) callconv(.c) void {}
const reg_listener: c.wl_registry_listener = .{ .global = onRegGlobal, .global_remove = onRegRemove };
