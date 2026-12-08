// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const loop = @import("loop");
const c = @import("wayland");
const Registry = ?*c.struct_wl_registry;
const Interface = [*c]const c.struct_wl_interface;
const Name = [*:0]const u8;
const w = @import("window.zig");
const appearance_mod = @import("appearance.zig");
const keyboard = @import("keyboard.zig");
const clipboard = @import("clipboard.zig");
const input_method = @import("input_method.zig");
const panel = @import("panel.zig");

fn ignore() callconv(.c) void {}

pub fn listener(comptime T: type, comptime handlers: anytype) T {
    var l: T = undefined;
    inline for (@typeInfo(T).@"struct".field_names) |name| {
        const handler = if (@hasField(@TypeOf(handlers), name))
            @field(handlers, name)
        else
            &ignore;
        @field(l, name) = @ptrCast(handler);
    }
    return l;
}

pub fn self(data: ?*anyopaque) *Window {
    return @ptrCast(@alignCast(data.?));
}

fn bind(target: anytype, registry: Registry, name: u32, iface: Interface, version: u32) void {
    target.* = @ptrCast(c.wl_registry_bind(registry, name, iface, version));
}

fn same(a: ?*anyopaque, b: ?*anyopaque) bool {
    return a == b;
}

const Output = struct { proxy: ?*c.struct_wl_output = null, scale: i32 = 1, entered: bool = false };

const Axis = struct {
    delta: [2]f32 = .{ 0, 0 },
    discrete: [2]f32 = .{ 0, 0 },
    wide: [2]f32 = .{ 0, 0 },
    has_wide: [2]bool = .{ false, false },
    source: u32 = 99,
    pending: bool = false,
};

pub const Window = struct {
    gpa: std.mem.Allocator,
    events: loop.EventLoop,
    sink: w.Sink,
    display: *c.struct_wl_display,
    live: bool = false,
    dead: bool = false,
    inside: bool = false,
    watcher: loop.Watcher = .{},
    timer: ?loop.Timer = null,
    app_id: []u8 = &.{},
    title: []u8 = &.{},
    hidden: bool = false,
    registry: ?*c.struct_wl_registry = null,
    compositor: ?*c.struct_wl_compositor = null,
    shm: ?*c.struct_wl_shm = null,
    subcompositor: ?*c.struct_wl_subcompositor = null,
    viewporter: ?*c.struct_wp_viewporter = null,
    scale_manager: ?*c.struct_wp_fractional_scale_manager_v1 = null,
    activation: ?*c.struct_xdg_activation_v1 = null,
    deco_manager: ?*c.struct_zxdg_decoration_manager_v1 = null,
    output_manager: ?*c.struct_zxdg_output_manager_v1 = null,
    cursor_manager: ?*c.struct_wp_cursor_shape_manager_v1 = null,
    cursor_device: ?*c.struct_wp_cursor_shape_device_v1 = null,
    cursor_shape: w.CursorShape = .default,
    pointer_serial: u32 = 0,
    layer_shell: ?*c.struct_zwlr_layer_shell_v1 = null,
    effects: ?*c.struct_ext_background_effect_manager_v1 = null,
    effect: ?*c.struct_ext_background_effect_surface_v1 = null,
    blur_offered: bool = false,
    base: ?*c.struct_xdg_wm_base = null,
    seat: ?*c.struct_wl_seat = null,
    layer_version: u32 = 0,
    seat_version: u32 = 0,
    wl_surface: ?*c.struct_wl_surface = null,
    xdg_surface: ?*c.struct_xdg_surface = null,
    toplevel: ?*c.struct_xdg_toplevel = null,
    viewport: ?*c.struct_wp_viewport = null,
    fractional: ?*c.struct_wp_fractional_scale_v1 = null,
    decoration: ?*c.struct_zxdg_toplevel_decoration_v1 = null,
    pointer: ?*c.struct_wl_pointer = null,
    keys: ?*c.struct_wl_keyboard = null,
    outputs: [8]Output = @splat(.{}),
    output_n: usize = 0,
    panel_mode: bool = false,
    close_on_blur: bool = false,
    resizable: bool = true,
    decorations: bool = false,
    presentation_set: bool = false,
    fullscreen_requested: bool = false,
    fullscreen_observed: bool = false,
    maximized_observed: bool = false,
    width: u32 = 0,
    height: u32 = 0,
    min_width: u32 = 0,
    min_height: u32 = 0,
    windowed_width: u32 = 0,
    windowed_height: u32 = 0,
    numerator: u32 = 0,
    configured: bool = false,
    mapped: bool = false,
    frame_wanted: bool = false,
    draw_now: bool = false,
    sent_valid: bool = false,
    sent: w.Size = .{ .width = 0, .height = 0, .scale = 1 },
    frame_callback: ?*c.struct_wl_callback = null,
    frame_pending: bool = false,
    serial: u32 = 0,
    focused: bool = false,
    focus_settled: bool = false,
    x: f32 = 0,
    y: f32 = 0,
    mods: w.Modifiers = .{},
    axis: Axis = .{},
    token: ?*c.struct_xdg_activation_token_v1 = null,
    env_token_used: bool = false,
    kb: keyboard.State = .{},
    clip: clipboard.State = .{},
    ime: input_method.State = .{},
    popup: panel.State = .{},

    pub fn open(
        gpa: std.mem.Allocator,
        events: loop.EventLoop,
        options: w.Options,
        sink: w.Sink,
    ) w.Error!*Window {
        const display = c.wl_display_connect(null) orelse return error.Unavailable;
        const win = gpa.create(Window) catch |err| {
            c.wl_display_disconnect(display);
            return err;
        };
        win.* = .{
            .gpa = gpa,
            .events = events,
            .sink = sink,
            .display = display,
            .panel_mode = options.panel,
            .close_on_blur = options.close_on_blur,
            .resizable = options.resizable,
            .width = options.width,
            .height = options.height,
            .min_width = options.min_width,
            .min_height = options.min_height,
            .windowed_width = options.width,
            .windowed_height = options.height,
        };
        errdefer win.close();
        win.app_id = try gpa.dupe(u8, options.app_id);
        win.title = try gpa.dupe(u8, options.title);
        win.registry = c.wl_display_get_registry(display);
        _ = c.wl_registry_add_listener(win.registry, &registry_listener, win);
        if (c.wl_display_roundtrip(display) < 0 or win.compositor == null or win.base == null) {
            return error.Unavailable;
        }
        win.wl_surface = c.wl_compositor_create_surface(win.compositor);
        _ = c.wl_surface_add_listener(win.wl_surface, &surface_listener, win);
        if (options.panel) {
            panel.create(win, options.at, options.panel_namespace) catch return error.Unavailable;
        } else win.attachToplevel(options.title, options.app_id, .{
            .resizable = options.resizable,
            .decorations = options.decorations,
            .fullscreen = options.fullscreen,
        });
        clipboard.bind(win);
        input_method.bind(win);
        if (win.scale_manager != null and win.viewporter != null) {
            win.fractional = c.wp_fractional_scale_manager_v1_get_fractional_scale(
                win.scale_manager,
                win.wl_surface,
            );
            _ = c.wp_fractional_scale_v1_add_listener(win.fractional, &fractional_listener, win);
            win.viewport = c.wp_viewporter_get_viewport(win.viewporter, win.wl_surface);
        }
        c.wl_surface_commit(win.focusSurface());
        if (c.wl_display_roundtrip(display) < 0) return error.Unavailable;
        win.timer = events.addTimer(.init(win, deliver)) catch return error.Unavailable;
        const fd = c.wl_display_get_fd(display);
        const cb = loop.SourceCallback.init(win, ready);
        events.watch(&win.watcher, fd, .read, cb) catch return error.Unavailable;
        win.live = true;
        win.kick();
        return win;
    }

    pub fn close(win: *Window) void {
        win.live = false;
        win.events.unwatch(&win.watcher);
        if (win.inside) return;
        if (win.timer) |t| win.events.removeTimer(t);
        keyboard.deinit(win);
        clipboard.deinit(win);
        input_method.deinit(win);
        panel.deinit(win);
        if (win.token) |t| c.xdg_activation_token_v1_destroy(t);
        if (win.cursor_device) |d| c.wp_cursor_shape_device_v1_destroy(d);
        if (win.cursor_manager) |m| c.wp_cursor_shape_manager_v1_destroy(m);
        if (win.effect) |e| c.ext_background_effect_surface_v1_destroy(e);
        if (win.decoration) |d| c.zxdg_toplevel_decoration_v1_destroy(d);
        if (win.viewport) |v| c.wp_viewport_destroy(v);
        if (win.fractional) |f| c.wp_fractional_scale_v1_destroy(f);
        if (win.toplevel) |t| c.xdg_toplevel_destroy(t);
        if (win.xdg_surface) |x| c.xdg_surface_destroy(x);
        if (win.frame_callback) |f| c.wl_callback_destroy(f);
        if (win.wl_surface) |s| c.wl_surface_destroy(s);
        _ = c.wl_display_flush(win.display);
        c.wl_display_disconnect(win.display);
        win.gpa.free(win.app_id);
        win.gpa.free(win.title);
        win.gpa.destroy(win);
    }

    fn attachToplevel(win: *Window, title: []const u8, app_id: []const u8, p: w.Presentation) void {
        win.xdg_surface = c.xdg_wm_base_get_xdg_surface(win.base, win.wl_surface);
        _ = c.xdg_surface_add_listener(win.xdg_surface, &xdg_surface_listener, win);
        win.toplevel = c.xdg_surface_get_toplevel(win.xdg_surface);
        _ = c.xdg_toplevel_add_listener(win.toplevel, &toplevel_listener, win);
        win.setIdentity(title, app_id);
        win.setPresentation(p);
    }

    pub fn hide(win: *Window) void {
        if (win.hidden or win.panel_mode) return;
        win.hidden = true;
        win.configured = false;
        win.mapped = false;
        win.sent_valid = false;
        win.frame_wanted = false;
        win.draw_now = false;
        win.frame_pending = false;
        win.presentation_set = false;
        if (win.wl_surface) |s| {
            if (win.decoration) |d| c.zxdg_toplevel_decoration_v1_destroy(d);
            if (win.toplevel) |t| c.xdg_toplevel_destroy(t);
            if (win.xdg_surface) |x| c.xdg_surface_destroy(x);
            if (win.frame_callback) |f| c.wl_callback_destroy(f);
            c.wl_surface_attach(s, null, 0, 0);
            c.wl_surface_commit(s);
            win.flush();
        }
        win.decoration = null;
        win.toplevel = null;
        win.xdg_surface = null;
        win.frame_callback = null;
    }

    pub fn show(win: *Window) void {
        if (!win.hidden or win.panel_mode) return;
        win.hidden = false;
        win.draw_now = true;
        if (win.wl_surface == null) return;
        win.attachToplevel(win.title, win.app_id, .{
            .resizable = win.resizable,
            .decorations = win.decorations,
            .fullscreen = win.fullscreen_requested,
        });
    }

    pub fn size(win: *const Window) w.Size {
        return .{ .width = win.width, .height = win.height, .scale = win.scale() };
    }

    pub fn surface(win: *Window) w.Surface {
        return .{ .connection = @ptrCast(win.display), .window = @ptrCast(win.wl_surface.?) };
    }

    pub fn requestFrame(win: *Window, delay_ms: u64) void {
        if (win.hidden or (win.frame_wanted and delay_ms > 0)) return;
        win.frame_wanted = true;
        win.draw_now = win.draw_now or !win.mapped or win.frame_callback == null;
        if (win.draw_now) if (win.timer) |t| win.events.arm(t, delay_ms);
    }

    pub fn presented(win: *Window, committed: bool) void {
        if (win.frame_pending) {
            win.frame_pending = false;
            if (!committed) {
                if (win.frame_callback) |cb| c.wl_callback_destroy(cb);
                win.frame_callback = null;
            }
        }
        if (win.wl_surface == null) return;
        if (committed) win.flush();
        if (c.wl_display_prepare_read(win.display) == 0) {
            c.wl_display_cancel_read(win.display);
        } else win.kick();
    }

    fn emitFrame(win: *Window) void {
        if (win.frame_callback == null) if (win.wl_surface) |s| {
            win.frame_callback = c.wl_surface_frame(s);
            _ = c.wl_callback_add_listener(win.frame_callback, &frame_listener, win);
            win.frame_pending = true;
        };
        win.emit(.{ .frame = win.events.now() });
    }

    pub fn blurBehind(win: *Window, on: bool) bool {
        const manager = win.effects orelse return false;
        const wanted = on and win.blur_offered;
        if (wanted == (win.effect != null)) return win.blur_offered;
        const target = win.wl_surface;
        if (win.effect) |effect| c.ext_background_effect_surface_v1_destroy(effect);
        win.effect = null;
        if (wanted) {
            const whole = c.wl_compositor_create_region(win.compositor);
            defer c.wl_region_destroy(whole);
            const edge = std.math.maxInt(i32);
            c.wl_region_add(whole, 0, 0, edge, edge);
            win.effect = c.ext_background_effect_manager_v1_get_background_effect(manager, target);
            c.ext_background_effect_surface_v1_set_blur_region(win.effect, whole);
        }
        c.wl_surface_commit(target);
        win.flush();
        return win.blur_offered;
    }

    pub fn setIdentity(win: *Window, title: []const u8, app_id: []const u8) void {
        const tl = win.toplevel orelse return;
        const t = win.gpa.dupeSentinel(u8, title, 0) catch return;
        defer win.gpa.free(t);
        const a = win.gpa.dupeSentinel(u8, app_id, 0) catch return;
        defer win.gpa.free(a);
        c.xdg_toplevel_set_title(tl, t.ptr);
        c.xdg_toplevel_set_app_id(tl, a.ptr);
        for ([_]*[]u8{ &win.title, &win.app_id }, [_][]const u8{ title, app_id }) |dst, src| {
            if (dst.*.ptr == src.ptr) continue;
            const copy = win.gpa.dupe(u8, src) catch return;
            win.gpa.free(dst.*);
            dst.* = copy;
        }
        win.flush();
    }

    pub fn setPresentation(win: *Window, p: w.Presentation) void {
        const tl = win.toplevel orelse return;
        if (win.deco_manager) |m| {
            if (win.decoration == null) {
                win.decoration = c.zxdg_decoration_manager_v1_get_toplevel_decoration(m, tl);
            }
            if (!win.presentation_set or p.decorations != win.decorations) {
                c.zxdg_toplevel_decoration_v1_set_mode(win.decoration, if (p.decorations) 2 else 1);
            }
        }
        if (!win.presentation_set or win.resizable != p.resizable or
            win.fullscreen_requested != p.fullscreen)
        {
            c.xdg_toplevel_set_max_size(tl, 0, 0);
            c.xdg_toplevel_set_min_size(tl, @intCast(win.min_width), @intCast(win.min_height));
            if (!p.resizable and !p.fullscreen) {
                c.xdg_toplevel_set_min_size(tl, @intCast(win.width), @intCast(win.height));
                c.xdg_toplevel_set_max_size(tl, @intCast(win.width), @intCast(win.height));
            }
        }
        if (!win.presentation_set or win.fullscreen_requested != p.fullscreen) {
            if (win.presentation_set) {
                if (p.fullscreen) {
                    win.windowed_width = win.width;
                    win.windowed_height = win.height;
                } else {
                    win.width = win.windowed_width;
                    win.height = win.windowed_height;
                }
            }
            if (p.fullscreen)
                c.xdg_toplevel_set_fullscreen(tl, null)
            else
                c.xdg_toplevel_unset_fullscreen(tl);
        }
        win.resizable = p.resizable;
        win.decorations = p.decorations;
        win.fullscreen_requested = p.fullscreen;
        win.presentation_set = true;
        c.wl_surface_commit(win.wl_surface);
        win.flush();
    }

    pub fn resize(win: *Window, width: u32, height: u32) void {
        if (width < 1 or height < 1) return;
        win.windowed_width = width;
        win.windowed_height = height;
        if (win.fullscreen_requested or (width == win.width and height == win.height)) return;
        if (win.panel_mode) {
            if (win.popup.layer) |layer| c.zwlr_layer_surface_v1_set_size(layer, width, height);
        } else if (!win.resizable) if (win.toplevel) |tl| {
            c.xdg_toplevel_set_min_size(tl, @intCast(width), @intCast(height));
            c.xdg_toplevel_set_max_size(tl, @intCast(width), @intCast(height));
        };
        win.width = width;
        win.height = height;
        win.settle();
        win.flush();
    }

    pub fn minimize(win: *Window) void {
        const tl = win.toplevel orelse return;
        c.xdg_toplevel_set_minimized(tl);
        win.flush();
    }

    pub fn toggleMaximize(win: *Window) void {
        const tl = win.toplevel orelse return;
        if (win.maximized_observed)
            c.xdg_toplevel_unset_maximized(tl)
        else
            c.xdg_toplevel_set_maximized(tl);
        win.flush();
    }

    pub fn startMove(win: *Window) void {
        if (win.toplevel == null or win.serial == 0) return;
        c.xdg_toplevel_move(win.toplevel, win.seat, win.serial);
        win.flush();
    }

    pub fn activate(win: *Window, token: ?[]const u8) void {
        const a = win.activation orelse return;
        if (token) |t| {
            const z = win.gpa.dupeSentinel(u8, t, 0) catch return;
            defer win.gpa.free(z);
            c.xdg_activation_v1_activate(a, z.ptr, win.focusSurface());
        } else if (!win.env_token_used and std.c.getenv("XDG_ACTIVATION_TOKEN") != null) {
            win.env_token_used = true;
            const env = std.c.getenv("XDG_ACTIVATION_TOKEN").?;
            c.xdg_activation_v1_activate(a, env, win.focusSurface());
        } else win.askToken();
        win.flush();
    }

    pub fn setClipboard(win: *Window, text: []const u8) void {
        clipboard.set(win, text);
    }

    pub fn requestPaste(win: *Window) void {
        clipboard.paste(win);
    }

    pub fn setTextInput(win: *Window, state: ?w.TextInput) void {
        input_method.set(win, state);
    }

    pub fn setCursor(win: *Window, shape: w.CursorShape) void {
        win.cursor_shape = shape;
        win.applyCursor();
    }

    pub fn setMinSize(win: *Window, width: u32, height: u32) void {
        win.min_width = width;
        win.min_height = height;
        if (win.panel_mode or !win.resizable or win.fullscreen_requested) return;
        const tl = win.toplevel orelse return;
        c.xdg_toplevel_set_min_size(tl, @intCast(width), @intCast(height));
        c.wl_surface_commit(win.wl_surface);
        win.flush();
    }

    pub fn setMaximizeRect(_: *Window, _: ?[4]f32, _: bool) void {}

    pub fn appearance(_: *const Window) w.Appearance {
        return appearance_mod.detect();
    }

    pub fn readClipboardImage(win: *Window, arena: std.mem.Allocator) ?w.ClipboardImage {
        return clipboard.readImage(win, arena);
    }

    pub fn writeClipboardImage(win: *Window, img: w.ClipboardImage) bool {
        return clipboard.writeImage(win, img);
    }

    fn ensureCursorDevice(win: *Window) void {
        if (win.cursor_device != null) return;
        const mgr = win.cursor_manager orelse return;
        const ptr = win.pointer orelse return;
        win.cursor_device = c.wp_cursor_shape_manager_v1_get_pointer(mgr, ptr);
    }

    fn applyCursor(win: *Window) void {
        win.ensureCursorDevice();
        const dev = win.cursor_device orelse return;
        if (win.pointer_serial == 0) return;
        const shape = waylandShape(win.cursor_shape);
        c.wp_cursor_shape_device_v1_set_shape(dev, win.pointer_serial, shape);
        win.flush();
    }

    pub fn emit(win: *Window, event: w.Event) void {
        if (win.live) win.sink.event(win.sink.context, event);
    }

    pub fn flush(win: *Window) void {
        const rc = c.wl_display_flush(win.display);
        const blocked = rc < 0 and std.c._errno().* == @backingInt(std.c.E.AGAIN);
        win.events.setInterest(&win.watcher, if (blocked) .read_write else .read);
    }

    pub fn kick(win: *Window) void {
        if (win.timer) |t| win.events.arm(t, 0);
    }

    pub fn scale(win: *const Window) f32 {
        if (win.numerator > 0) return @as(f32, @floatFromInt(win.numerator)) / 120.0;
        var s: i32 = 1;
        for (win.outputs[0..win.output_n]) |o| s = if (o.entered) @max(s, o.scale) else s;
        return @floatFromInt(s);
    }

    pub fn focusSurface(win: *const Window) ?*c.struct_wl_surface {
        return if (win.panel_mode) win.popup.parent else win.wl_surface;
    }

    fn askToken(win: *Window) void {
        const a = win.activation orelse return win.emit(.{ .token = "" });
        if (win.seat == null or win.serial == 0 or win.token != null) {
            return win.emit(.{ .token = "" });
        }
        const t = c.xdg_activation_v1_get_activation_token(a);
        win.token = t;
        _ = c.xdg_activation_token_v1_add_listener(t, &token_listener, win);
        c.xdg_activation_token_v1_set_serial(t, win.serial, win.seat);
        if (win.gpa.dupeSentinel(u8, win.app_id, 0)) |z| {
            defer win.gpa.free(z);
            c.xdg_activation_token_v1_set_app_id(t, z.ptr);
        } else |_| {}
        c.xdg_activation_token_v1_set_surface(t, win.focusSurface());
        c.xdg_activation_token_v1_commit(t);
        win.flush();
    }

    pub fn settle(win: *Window) void {
        if (!win.configured) return;
        const s = win.size();
        if (win.sent_valid and s.width == win.sent.width and
            s.height == win.sent.height and s.scale == win.sent.scale) return;
        win.sent = s;
        win.sent_valid = true;
        if (win.viewport) |v| {
            c.wl_surface_set_buffer_scale(win.wl_surface, 1);
            c.wp_viewport_set_destination(v, @intCast(s.width), @intCast(s.height));
        } else c.wl_surface_set_buffer_scale(win.wl_surface, @intFromFloat(s.scale));
        if (win.xdg_surface) |x| {
            c.xdg_surface_set_window_geometry(x, 0, 0, @intCast(s.width), @intCast(s.height));
        }
        if (win.panel_mode) panel.sync(win);
        win.emit(.{ .resize = s });
    }
};

fn deliver(win: *Window) void {
    win.inside = true;
    defer {
        win.inside = false;
        if (!win.live) win.close();
    }
    if (win.dead or win.hidden) return;
    if (win.wl_surface != null) {
        if (c.wl_display_dispatch_pending(win.display) < 0) return lost(win);
        if (win.dead or win.hidden or !win.live) return;
    }
    win.settle();
    if (win.frame_wanted and win.draw_now and win.sent_valid) {
        win.frame_wanted = false;
        win.draw_now = false;
        win.emitFrame();
    }
}

fn ready(win: *Window, r: loop.Readiness) void {
    if (win.dead) return;
    defer deliver(win);
    win.inside = true;
    if (r.hangup or r.failure) return lost(win);
    if (r.writable) win.flush();
    if (r.readable) {
        const d = win.display;
        while (c.wl_display_prepare_read(d) != 0) _ = c.wl_display_dispatch_pending(d);
        if (c.wl_display_read_events(d) < 0) return lost(win);
        if (c.wl_display_dispatch_pending(d) < 0) return lost(win);
        win.settle();
        win.flush();
    }
}

fn lost(win: *Window) void {
    win.dead = true;
    win.events.unwatch(&win.watcher);
    win.emit(.disconnected);
}

fn equal(name: []const u8, text: []const u8) bool {
    return std.mem.eql(u8, name, text);
}

const plain = .{
    .{ "wl_compositor", "compositor", 4 },
    .{ "wl_shm", "shm", 1 },
    .{ "wl_subcompositor", "subcompositor", 1 },
    .{ "wp_viewporter", "viewporter", 1 },
    .{ "wp_fractional_scale_manager_v1", "scale_manager", 1 },
    .{ "xdg_activation_v1", "activation", 1 },
    .{ "zxdg_decoration_manager_v1", "deco_manager", 1 },
    .{ "zxdg_output_manager_v1", "output_manager", 3 },
    .{ "wp_cursor_shape_manager_v1", "cursor_manager", 1 },
};

fn global(win: *Window, registry: Registry, id: u32, iface: Name, version: u32) callconv(.c) void {
    const n = std.mem.span(iface);
    inline for (plain) |g| {
        const interface = &@field(c, g[0] ++ "_interface");
        if (equal(n, g[0])) bind(&@field(win, g[1]), registry, id, interface, @min(version, g[2]));
    }
    if (equal(n, "xdg_wm_base")) {
        bind(&win.base, registry, id, &c.xdg_wm_base_interface, @min(version, 2));
        _ = c.xdg_wm_base_add_listener(win.base, &base_listener, win);
    } else if (equal(n, "zwlr_layer_shell_v1")) {
        win.layer_version = @min(version, 4);
        bind(&win.layer_shell, registry, id, &c.zwlr_layer_shell_v1_interface, win.layer_version);
    } else if (equal(n, "wl_seat") and win.seat == null) {
        win.seat_version = @min(version, 8);
        bind(&win.seat, registry, id, &c.wl_seat_interface, win.seat_version);
        _ = c.wl_seat_add_listener(win.seat, &seat_listener, win);
    } else if (equal(n, "wl_data_device_manager")) {
        bind(&win.clip.manager, registry, id, &c.wl_data_device_manager_interface, 1);
    } else if (equal(n, "zwp_text_input_manager_v3")) {
        bind(&win.ime.manager, registry, id, &c.zwp_text_input_manager_v3_interface, 1);
    } else if (equal(n, "ext_background_effect_manager_v1")) {
        bind(&win.effects, registry, id, &c.ext_background_effect_manager_v1_interface, 1);
        _ = c.ext_background_effect_manager_v1_add_listener(win.effects, &effects_listener, win);
    } else if (equal(n, "wl_output") and win.output_n < win.outputs.len) {
        const o = &win.outputs[win.output_n];
        win.output_n += 1;
        bind(&o.proxy, registry, id, &c.wl_output_interface, @min(version, 2));
        _ = c.wl_output_add_listener(o.proxy, &output_listener, o);
    }
}

const registry_listener = listener(c.struct_wl_registry_listener, .{ .global = &global });

fn ping(_: ?*anyopaque, base: ?*c.struct_xdg_wm_base, serial: u32) callconv(.c) void {
    c.xdg_wm_base_pong(base, serial);
}

const base_listener = listener(c.struct_xdg_wm_base_listener, .{ .ping = &ping });

fn effectsOffered(data: ?*anyopaque, _: ?*anyopaque, flags: u32) callconv(.c) void {
    self(data).blur_offered = flags & blur_capability != 0;
}

const blur_capability = 1;
const effects_listener = listener(c.struct_ext_background_effect_manager_v1_listener, .{
    .capabilities = &effectsOffered,
});

fn xdgConfigure(data: ?*anyopaque, surface: ?*c.struct_xdg_surface, serial: u32) callconv(.c) void {
    const win = self(data);
    c.xdg_surface_ack_configure(surface, serial);
    win.configured = true;
}

const xdg_surface_listener = listener(
    c.struct_xdg_surface_listener,
    .{ .configure = &xdgConfigure },
);

fn toplevelConfigure(
    data: ?*anyopaque,
    _: ?*anyopaque,
    width: i32,
    height: i32,
    states: [*c]c.struct_wl_array,
) callconv(.c) void {
    const win = self(data);
    win.fullscreen_observed = false;
    win.maximized_observed = false;
    var placed = false;
    if (states != null and states.*.data != null) {
        const values: [*]const u32 = @ptrCast(@alignCast(states.*.data));
        for (values[0 .. states.*.size / 4]) |state| {
            if (state == 2) win.fullscreen_observed = true;
            if (state == 1) win.maximized_observed = true;
            if (state == 1 or state == 2 or (state >= 5 and state <= 8)) placed = true;
        }
    }
    if (win.resizable or win.windowed_width < 1 or win.windowed_height < 1) {
        if (width > 0) win.width = @intCast(width);
        if (height > 0) win.height = @intCast(height);
    } else {
        win.width = win.windowed_width;
        win.height = win.windowed_height;
    }
    if (!placed and !win.fullscreen_requested) {
        win.windowed_width = win.width;
        win.windowed_height = win.height;
    }
}

fn toplevelClose(data: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
    self(data).emit(.close);
}

const toplevel_listener = listener(
    c.struct_xdg_toplevel_listener,
    .{ .configure = &toplevelConfigure, .close = &toplevelClose },
);

fn preferredScale(data: ?*anyopaque, _: ?*anyopaque, value: u32) callconv(.c) void {
    const win = self(data);
    if (value == 0 or value > 960) return;
    win.numerator = value;
    win.kick();
}

const fractional_listener = listener(
    c.struct_wp_fractional_scale_v1_listener,
    .{ .preferred_scale = &preferredScale },
);

fn frameDone(data: ?*anyopaque, callback: ?*c.struct_wl_callback, _: u32) callconv(.c) void {
    const win = self(data);
    c.wl_callback_destroy(callback);
    win.frame_callback = null;
    win.draw_now = false;
    win.mapped = true;
    if (win.focused) win.focus_settled = true;
    if (win.frame_wanted) {
        win.frame_wanted = false;
        win.emitFrame();
    }
}

const frame_listener = listener(c.struct_wl_callback_listener, .{ .done = &frameDone });

fn surfaceEnter(data: ?*anyopaque, _: ?*anyopaque, output: ?*anyopaque) callconv(.c) void {
    const win = self(data);
    for (win.outputs[0..win.output_n]) |*o| {
        if (same(o.proxy, output)) o.entered = true;
    }
    win.kick();
}

fn surfaceLeave(data: ?*anyopaque, _: ?*anyopaque, output: ?*anyopaque) callconv(.c) void {
    const win = self(data);
    for (win.outputs[0..win.output_n]) |*o| {
        if (same(o.proxy, output)) o.entered = false;
    }
    win.kick();
}

const surface_listener = listener(
    c.struct_wl_surface_listener,
    .{ .enter = &surfaceEnter, .leave = &surfaceLeave },
);

fn outputScale(data: ?*anyopaque, _: ?*anyopaque, value: i32) callconv(.c) void {
    const o: *Output = @ptrCast(@alignCast(data.?));
    if (value > 0 and value <= 8) o.scale = value;
}

const output_listener = listener(c.struct_wl_output_listener, .{ .scale = &outputScale });

fn tokenDone(
    data: ?*anyopaque,
    token: ?*c.struct_xdg_activation_token_v1,
    value: [*c]const u8,
) callconv(.c) void {
    const win = self(data);
    c.xdg_activation_token_v1_destroy(token);
    win.token = null;
    c.xdg_activation_v1_activate(win.activation, value, win.focusSurface());
    win.flush();
}

const token_listener = listener(c.struct_xdg_activation_token_v1_listener, .{ .done = &tokenDone });

fn seatCaps(data: ?*anyopaque, seat: ?*c.struct_wl_seat, caps: u32) callconv(.c) void {
    const win = self(data);
    if (caps & 1 != 0 and win.pointer == null) {
        win.pointer = c.wl_seat_get_pointer(seat);
        _ = c.wl_pointer_add_listener(win.pointer, &pointer_listener, win);
        win.ensureCursorDevice();
    } else if (caps & 1 == 0) {
        if (win.cursor_device) |d| c.wp_cursor_shape_device_v1_destroy(d);
        win.cursor_device = null;
        if (win.pointer) |p| c.wl_pointer_destroy(p);
        win.pointer = null;
    }
    if (caps & 2 != 0 and win.keys == null) {
        win.keys = c.wl_seat_get_keyboard(seat);
        _ = c.wl_keyboard_add_listener(win.keys, &keyboard.listener, win);
    } else if (caps & 2 == 0) {
        if (win.keys) |k| c.wl_keyboard_destroy(k);
        win.keys = null;
        keyboard.lost(win);
    }
}

const seat_listener = listener(c.struct_wl_seat_listener, .{ .capabilities = &seatCaps });

fn pointerAt(win: *Window, button: u32) w.Pointer {
    return .{ .x = win.x, .y = win.y, .button = button, .modifiers = win.mods };
}

fn fixed(value: i32) f32 {
    return @as(f32, @floatFromInt(value)) / 256.0;
}

fn pointerEnter(
    data: ?*anyopaque,
    _: ?*anyopaque,
    serial: u32,
    surface: ?*anyopaque,
    x: i32,
    y: i32,
) callconv(.c) void {
    const win = self(data);
    win.popup.hover_dismiss = panel.owns(win, surface);
    if (win.popup.hover_dismiss) return;
    win.serial = serial;
    win.pointer_serial = serial;
    win.x = fixed(x);
    win.y = fixed(y);
    win.applyCursor();
    win.emit(.{ .motion = pointerAt(win, 0) });
}

fn pointerLeave(data: ?*anyopaque, _: ?*anyopaque, _: u32, _: ?*anyopaque) callconv(.c) void {
    const win = self(data);
    win.pointer_serial = 0;
    if (win.popup.hover_dismiss) win.popup.hover_dismiss = false else win.emit(.leave);
}

fn pointerMotion(data: ?*anyopaque, _: ?*anyopaque, _: u32, x: i32, y: i32) callconv(.c) void {
    const win = self(data);
    if (win.popup.hover_dismiss) return;
    win.x = fixed(x);
    win.y = fixed(y);
    win.emit(.{ .motion = pointerAt(win, 0) });
}

fn pointerButton(
    data: ?*anyopaque,
    _: ?*anyopaque,
    serial: u32,
    _: u32,
    button: u32,
    state: u32,
) callconv(.c) void {
    const win = self(data);
    if (win.popup.hover_dismiss) {
        if (state == 1) win.emit(.close);
        return;
    }
    win.serial = serial;
    win.focus_settled = win.focus_settled or win.focused;
    const number: u32 = switch (button) {
        0x110 => 1,
        0x112 => 2,
        0x111 => 3,
        else => return,
    };
    const pt = pointerAt(win, number);
    win.emit(if (state == 1) .{ .press = pt } else .{ .release = pt });
}

fn axisIndex(axis: u32) usize {
    return if (axis == 0) 1 else 0;
}

fn pointerAxis(data: ?*anyopaque, _: ?*anyopaque, _: u32, axis: u32, value: i32) callconv(.c) void {
    const win = self(data);
    if (axis > 1 or value == 0) return;
    win.axis.delta[axisIndex(axis)] += fixed(value);
    win.axis.pending = true;
    if (win.seat_version < 5) pointerFrame(data, null);
}

fn pointerSource(data: ?*anyopaque, _: ?*anyopaque, source: u32) callconv(.c) void {
    self(data).axis.source = source;
}

fn pointerDiscrete(data: ?*anyopaque, _: ?*anyopaque, axis: u32, value: i32) callconv(.c) void {
    const win = self(data);
    if (axis > 1) return;
    win.axis.discrete[axisIndex(axis)] += @floatFromInt(value);
    win.axis.pending = true;
}

fn pointerWide(data: ?*anyopaque, _: ?*anyopaque, axis: u32, value: i32) callconv(.c) void {
    const win = self(data);
    if (axis > 1) return;
    const i = axisIndex(axis);
    win.axis.wide[i] += @as(f32, @floatFromInt(value)) / 120.0;
    win.axis.has_wide[i] = true;
    win.axis.pending = true;
}

fn pointerFrame(data: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
    const win = self(data);
    const a = win.axis;
    win.axis = .{};
    if (!a.pending) return;
    var lines: [2]f32 = undefined;
    var wheel = a.source == 0 or a.source == 3;
    for (0..2) |i| {
        lines[i] = if (a.has_wide[i]) a.wide[i] else a.discrete[i];
        if (a.has_wide[i] or a.discrete[i] != 0) wheel = true;
    }
    win.emit(.{ .scroll = .{
        .x = win.x,
        .y = win.y,
        .dx = a.delta[0],
        .dy = a.delta[1],
        .lines = lines,
        .wheel = wheel,
        .modifiers = win.mods,
    } });
}

const pointer_listener = listener(c.struct_wl_pointer_listener, .{
    .enter = &pointerEnter,
    .leave = &pointerLeave,
    .motion = &pointerMotion,
    .button = &pointerButton,
    .axis = &pointerAxis,
    .frame = &pointerFrame,
    .axis_source = &pointerSource,
    .axis_discrete = &pointerDiscrete,
    .axis_value120 = &pointerWide,
});

fn waylandShape(shape: w.CursorShape) u32 {
    return switch (shape) {
        .default => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT,
        .pointer => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_POINTER,
        .text => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_TEXT,
        .grab => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_GRAB,
        .grabbing => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_GRABBING,
        .ew_resize => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_EW_RESIZE,
        .ns_resize => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NS_RESIZE,
        .nwse_resize => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NWSE_RESIZE,
        .nesw_resize => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NESW_RESIZE,
        .not_allowed => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NOT_ALLOWED,
    };
}

test {
    _ = appearance_mod;
}

test "a close inside a window callback stops the watch at once and keeps the window to the end" {
    const linux = std.os.linux;
    var events = try loop.Loop.init(std.testing.allocator, .{});
    defer events.deinit();
    const fd: linux.fd_t = @intCast(linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK));
    defer _ = linux.close(fd);
    var win: Window = undefined;
    win.events = loop.EventLoop.from(&events);
    win.live = true;
    win.inside = true;
    win.watcher = .{};
    try win.events.watch(&win.watcher, fd, .read, .init(&win, ready));
    win.close();
    win.close();
    try std.testing.expect(!win.live and win.watcher.source == null);
    _ = try events.watch(fd, .read, .init(&win, ready));
}

test "a lost display connection reports a disconnect, not a close request" {
    const linux = std.os.linux;
    var events = try loop.Loop.init(std.testing.allocator, .{});
    defer events.deinit();
    const fd: linux.fd_t = @intCast(linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK));
    defer _ = linux.close(fd);
    const Seen = struct {
        tag: ?std.meta.Tag(w.Event) = null,

        fn event(context: *anyopaque, value: w.Event) void {
            const seen: *@This() = @ptrCast(@alignCast(context));
            seen.tag = std.meta.activeTag(value);
        }
    };
    var seen: Seen = .{};
    var win: Window = undefined;
    win.events = loop.EventLoop.from(&events);
    win.live = true;
    win.sink = .{ .context = &seen, .event = Seen.event };
    win.watcher = .{};
    try win.events.watch(&win.watcher, fd, .read, .init(&win, ready));
    lost(&win);
    try std.testing.expect(win.dead and win.watcher.source == null);
    try std.testing.expectEqual(std.meta.Tag(w.Event).disconnected, seen.tag.?);
}

test "a draw-now request draws at once, also in the input turn; a plain request waits" {
    var events = try loop.Loop.init(std.testing.allocator, .{});
    defer events.deinit();
    const Frames = struct {
        count: u32 = 0,
        fn event(context: *anyopaque, e: w.Event) void {
            const frames: *@This() = @ptrCast(@alignCast(context));
            if (e == .frame) frames.count += 1;
        }
    };
    var seen: Frames = .{};
    var win: Window = undefined;
    try @import("../fixtures.zig").idleWindow(&win, &events);
    win.sink = .{ .context = &seen, .event = Frames.event };
    win.live = true;
    win.configured = false;
    win.sent_valid = true;
    win.requestFrame(0);
    deliver(&win);
    try std.testing.expectEqual(@as(u32, 0), seen.count);
    win.draw_now = true;
    win.requestFrame(0);
    deliver(&win);
    try std.testing.expectEqual(@as(u32, 1), seen.count);
    win.dead = false;
    win.frame_wanted = true;
    win.draw_now = true;
    ready(&win, .{});
    try std.testing.expectEqual(@as(u32, 2), seen.count);
}

test "a delayed request with no frame callback arms the timer once and asks for no callback" {
    var clock: loop.ManualClock = .{};
    var events = try loop.Loop.init(std.testing.allocator, .{ .clock = .{ .manual = &clock } });
    defer events.deinit();
    var win: Window = undefined;
    try @import("../fixtures.zig").idleWindow(&win, &events);
    win.frame_callback = null;
    win.draw_now = false;
    win.requestFrame(5);
    try std.testing.expect(win.frame_callback == null);
    clock.advance(5 * std.time.ns_per_ms - 1);
    try std.testing.expect(events.waitMs() == -1);
    win.requestFrame(7);
    clock.advance(1);
    try std.testing.expect(events.waitMs() == 0);
}
