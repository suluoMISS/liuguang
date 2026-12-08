// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const c = @import("wayland");
const L = @import("linux.zig");

const Surface = ?*c.struct_wl_surface;
const Layer = ?*c.struct_zwlr_layer_surface_v1;
const Listener = c.struct_zwlr_layer_surface_v1_listener;

const Dismiss = struct {
    win: *L.Window,
    surface: Surface = null,
    viewport: ?*c.struct_wp_viewport = null,
    layer: Layer = null,
};

pub const State = struct {
    parent: Surface = null,
    child: ?*c.struct_wl_subsurface = null,
    viewport: ?*c.struct_wp_viewport = null,
    layer: Layer = null,
    buffer: ?*c.struct_wl_buffer = null,
    dismiss: [8]Dismiss = undefined,
    count: usize = 0,
    hover_dismiss: bool = false,
    boxes: [8][4]i32 = @splat(@splat(0)),
};

pub const Place = struct { output: ?usize = null, left: i32 = 0 };

const popup_listener = L.listener(
    c.struct_zwlr_layer_surface_v1_listener,
    .{ .configure = &popupConfigure, .closed = &popupClosed },
);
const dismiss_listener = L.listener(Listener, .{ .configure = &dismissConfigure });
const Role = struct { name: [*:0]const u8, listener: *const Listener, cover: bool };
const output_listener = L.listener(c.struct_zxdg_output_v1_listener, .{
    .logical_position = &outputPosition,
    .logical_size = &outputSize,
});

fn pixel(win: *L.Window) ?*c.struct_wl_buffer {
    const rc = linux.memfd_create("zui-pixel", linux.MFD.CLOEXEC);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    if (linux.errno(linux.ftruncate(fd, 4)) != .SUCCESS) return null;
    const pool = c.wl_shm_create_pool(win.shm, fd, 4) orelse return null;
    defer c.wl_shm_pool_destroy(pool);
    return c.wl_shm_pool_create_buffer(pool, 0, 1, 1, 4, 0);
}

fn roleName(
    buf: *[128]u8,
    base: []const u8,
    suffix: []const u8,
    fallback: [*:0]const u8,
) [*:0]const u8 {
    const name = std.fmt.bufPrintSentinel(buf, "{s}{s}", .{ base, suffix }, 0) catch
        return fallback;
    return name.ptr;
}

pub fn create(win: *L.Window, at: [2]i32, namespace: []const u8) error{Unavailable}!void {
    const p = &win.popup;
    if (win.layer_shell == null or win.layer_version < 4) return error.Unavailable;
    if (win.subcompositor == null or win.viewporter == null) return error.Unavailable;
    if (win.shm == null) return error.Unavailable;
    const base = if (namespace.len > 0) namespace else "zui-panel";
    var dismiss_buf: [128]u8 = undefined;
    var popup_buf: [128]u8 = undefined;
    const dismiss_name = roleName(&dismiss_buf, base, "-dismiss", "zui-panel-dismiss");
    const popup_name = roleName(&popup_buf, base, "-popup", "zui-panel-popup");
    const dismiss_role: Role = .{
        .name = dismiss_name,
        .listener = &dismiss_listener,
        .cover = true,
    };
    const popup_role: Role = .{
        .name = popup_name,
        .listener = &popup_listener,
        .cover = false,
    };
    var views: [8]?*c.struct_zxdg_output_v1 = @splat(null);
    defer for (views) |v| if (v) |view| c.zxdg_output_v1_destroy(view);
    if (win.output_manager) |manager| if (at[0] != 0 or at[1] != 0) {
        for (win.outputs[0..win.output_n], 0..) |o, i| {
            views[i] = c.zxdg_output_manager_v1_get_xdg_output(manager, o.proxy);
            _ = c.zxdg_output_v1_add_listener(views[i], &output_listener, &p.boxes[i]);
        }
        if (c.wl_display_roundtrip(win.display) < 0) return error.Unavailable;
    };
    const spot = place(p.boxes[0..win.output_n], at, win.width);
    p.buffer = pixel(win) orelse return error.Unavailable;
    for (0..win.output_n) |index| {
        if (p.count == p.dismiss.len) break;
        const d = &p.dismiss[p.count];
        p.count += 1;
        d.* = .{ .win = win };
        d.surface = c.wl_compositor_create_surface(win.compositor);
        d.viewport = c.wp_viewporter_get_viewport(win.viewporter, d.surface);
        d.layer = getLayer(win, d.surface, index, dismiss_role, d);
        c.wl_surface_commit(d.surface);
    }
    p.parent = c.wl_compositor_create_surface(win.compositor);
    p.child = c.wl_subcompositor_get_subsurface(win.subcompositor, win.wl_surface, p.parent);
    c.wl_subsurface_set_desync(p.child);
    if (c.wl_compositor_create_region(win.compositor)) |region| {
        c.wl_surface_set_input_region(win.wl_surface, region);
        c.wl_region_destroy(region);
    }
    p.viewport = c.wp_viewporter_get_viewport(win.viewporter, p.parent);
    p.layer = getLayer(win, p.parent, spot.output, popup_role, win) orelse
        return error.Unavailable;
    c.zwlr_layer_surface_v1_set_margin(p.layer, 48, 8, 0, spot.left);
}

fn getLayer(win: *L.Window, base: Surface, index: ?usize, role: Role, data: ?*anyopaque) Layer {
    const output = if (index) |i| win.outputs[i].proxy else null;
    const l = c.zwlr_layer_shell_v1_get_layer_surface(win.layer_shell, base, output, 3, role.name);
    if (l == null) return null;
    const cover = role.cover;
    _ = c.zwlr_layer_surface_v1_add_listener(l, role.listener, data);
    c.zwlr_layer_surface_v1_set_anchor(l, if (cover) 15 else if (output == null) 1 | 8 else 1 | 4);
    c.zwlr_layer_surface_v1_set_size(l, if (cover) 0 else win.width, if (cover) 0 else win.height);
    c.zwlr_layer_surface_v1_set_exclusive_zone(l, if (cover) -1 else 0);
    c.zwlr_layer_surface_v1_set_keyboard_interactivity(l, if (cover) 0 else 2);
    return l;
}

pub fn place(boxes: []const [4]i32, at: [2]i32, width: u32) Place {
    const w: i32 = @intCast(width);
    for (boxes, 0..) |b, index| {
        if (at[0] < b[0] or at[1] < b[1] or at[0] >= b[0] + b[2] or at[1] >= b[1] + b[3]) continue;
        const left = at[0] - b[0] - @divTrunc(w, 2);
        return .{ .output = index, .left = std.math.clamp(left, 8, @max(8, b[2] - w - 8)) };
    }
    return .{};
}

pub fn sync(win: *L.Window) void {
    const p = &win.popup;
    c.wp_viewport_set_destination(p.viewport, @intCast(win.width), @intCast(win.height));
    c.wl_surface_attach(p.parent, p.buffer, 0, 0);
    c.wl_surface_damage(p.parent, 0, 0, @intCast(win.width), @intCast(win.height));
    c.wl_surface_commit(p.parent);
}

pub fn owns(win: *L.Window, surface: ?*anyopaque) bool {
    for (win.popup.dismiss[0..win.popup.count]) |d| {
        if (@as(?*anyopaque, d.surface) == surface) return true;
    }
    return false;
}

fn popupConfigure(
    data: ?*anyopaque,
    layer: ?*c.struct_zwlr_layer_surface_v1,
    serial: u32,
    width: u32,
    height: u32,
) callconv(.c) void {
    const win = L.self(data);
    c.zwlr_layer_surface_v1_ack_configure(layer, serial);
    if (width > 0 and height > 0) {
        win.width = width;
        win.height = height;
    }
    win.configured = true;
    sync(win);
}

fn popupClosed(data: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
    L.self(data).emit(.close);
}

fn outputPosition(data: ?*anyopaque, _: ?*anyopaque, x: i32, y: i32) callconv(.c) void {
    const box: *[4]i32 = @ptrCast(@alignCast(data.?));
    box[0] = x;
    box[1] = y;
}

fn outputSize(data: ?*anyopaque, _: ?*anyopaque, width: i32, height: i32) callconv(.c) void {
    const box: *[4]i32 = @ptrCast(@alignCast(data.?));
    box[2] = width;
    box[3] = height;
}

fn dismissConfigure(
    data: ?*anyopaque,
    layer: ?*c.struct_zwlr_layer_surface_v1,
    serial: u32,
    width: u32,
    height: u32,
) callconv(.c) void {
    const d: *Dismiss = @ptrCast(@alignCast(data.?));
    c.zwlr_layer_surface_v1_ack_configure(layer, serial);
    c.wp_viewport_set_destination(d.viewport, @intCast(@max(width, 1)), @intCast(@max(height, 1)));
    c.wl_surface_attach(d.surface, d.win.popup.buffer, 0, 0);
    c.wl_surface_damage(d.surface, 0, 0, @intCast(width), @intCast(height));
    c.wl_surface_commit(d.surface);
}

pub fn deinit(win: *L.Window) void {
    const p = &win.popup;
    for (p.dismiss[0..p.count]) |d| {
        if (d.layer) |v| c.zwlr_layer_surface_v1_destroy(v);
        if (d.viewport) |v| c.wp_viewport_destroy(v);
        if (d.surface) |v| c.wl_surface_destroy(v);
    }
    if (p.child) |v| c.wl_subsurface_destroy(v);
    if (p.layer) |v| c.zwlr_layer_surface_v1_destroy(v);
    if (p.viewport) |v| c.wp_viewport_destroy(v);
    if (p.parent) |v| c.wl_surface_destroy(v);
    if (p.buffer) |v| c.wl_buffer_destroy(v);
    p.* = .{};
}

test "the popup opens under the click, fully on the output of the click" {
    const boxes = [_][4]i32{ .{ 0, 0, 1920, 1080 }, .{ 1920, 0, 1600, 900 } };
    const expect = std.testing.expectEqual;
    try expect(Place{ .output = 0, .left = 1458 }, place(&boxes, .{ 1638, 739 }, 360));
    try expect(Place{ .output = 1, .left = 1232 }, place(&boxes, .{ 3439, 737 }, 360));
    try expect(Place{ .output = 1, .left = 8 }, place(&boxes, .{ 1930, 10 }, 360));
    try expect(Place{}, place(&boxes, .{ 5000, 10 }, 360));
    try expect(Place{}, place(&.{}, .{ 1638, 739 }, 360));
}
