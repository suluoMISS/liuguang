// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const loop = @import("loop");
const types = @import("types.zig");
const units = @import("units.zig");
const layout = @import("layout/layout.zig");
const window = @import("window/window.zig");

pub const plain: types.Style = .{};

pub fn input(value: []const u8) types.Widget {
    return .{ .text_input = .{
        .label = "",
        .value = value,
        .secret = false,
        .edit_on_change = false,
        .submit = null,
        .suggestions = null,
    } };
}

pub fn popup(open: bool) types.Widget {
    return .{ .popup = .{ .label = "", .open = open, .keyboard = null } };
}

pub fn slider() types.Widget {
    return .{ .range = .{
        .label = "",
        .value = 0,
        .min = 0,
        .max = 1,
        .step = 0.1,
        .interactive = true,
    } };
}

pub fn node(id: []const u8, widget: types.Widget, style: *const types.Style) types.Node {
    return .{
        .id = id,
        .parent = types.none,
        .end = 1,
        .widget = widget,
        .style = style,
        .order = 0,
    };
}

pub fn button(id: []const u8) types.Node {
    return node(id, .{ .button = "" }, &plain);
}

pub fn box(x: f32, y: f32, w: f32, h: f32, layer: i32) layout.Box {
    const clip: units.Rect = .{ .x = 0, .y = 0, .w = 100, .h = 100 };
    return .{
        .rect = .{ .x = x, .y = y, .w = w, .h = h },
        .clip = clip,
        .layer = layer,
        .shown = true,
    };
}

pub fn expectRect(expected: units.Rect, actual: units.Rect) !void {
    inline for (.{ "x", "y", "w", "h" }) |name| {
        try std.testing.expectApproxEqAbs(@field(expected, name), @field(actual, name), 0.001);
    }
}

pub fn idleWindow(win: *window.Window, events: anytype) !void {
    const L = @typeInfo(@TypeOf(events)).pointer.child;
    win.events = loop.EventLoop.from(events);
    win.frame_wanted = false;
    win.draw_now = false;
    const timer = try win.events.addTimer(loop.Callback.init(events, L.stop));
    if (@import("builtin").os.tag == .windows) {
        win.watcher = .{};
        win.tick = timer;
        win.text_input = null;
    } else if (@import("builtin").os.tag == .macos) {
        win.timer = timer;
        win.text_input = null;
    } else {
        win.mapped = true;
        win.hidden = false;
        win.panel_mode = false;
        win.wl_surface = null;
        win.xdg_surface = null;
        win.toplevel = null;
        win.decoration = null;
        win.watcher = .{};
        win.timer = timer;
        win.frame_callback = @ptrFromInt(64);
        win.frame_pending = false;
        win.ime = .{};
    }
}
