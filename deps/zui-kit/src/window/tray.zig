// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");

const Allocator = std.mem.Allocator;

pub const MenuItem = struct {
    id: i32,
    label: []const u8,
    enabled: bool = true,
    submenu: bool = false,
};

pub const IconRender = *const fn (width: u32, height: u32, pixels: []u8) void;

pub const MenuSource = struct {
    context: *anyopaque,
    children: *const fn (*anyopaque, Allocator, i32) Allocator.Error![]const MenuItem,
};

pub const Activation = struct { at: [2]i32, token: []const u8 };

pub const Event = union(enum) {
    popup: [2]i32,
    middle,
    pick: i32,
    scroll: i32,
    activate: Activation,
    out_of_memory,
};

pub const Sink = struct {
    context: *anyopaque,
    event: *const fn (*anyopaque, Event) void,
};

pub const Tip = struct { title: []const u8 = "", detail: []const u8 = "" };

pub const Options = struct {
    title: []const u8,
    id: []const u8,
    bus_name: []const u8,
    tip: Tip = .{},
    sink: Sink,
    source: MenuSource,
    render_icon: IconRender,
};

pub const Status = struct {
    connected: bool = false,
    shown: bool = false,
    failure: ?[]const u8 = null,
    endpoint: ?[]const u8 = null,
};

pub const OpenError = Allocator.Error || error{TimersFull};

pub const Click = enum { popup, menu, middle, none };

const left_up = 2;
const right_up = 4;
const other_up = 26;
const middle_button = 2;
const control_key: usize = 1 << 18;
pub const click_mask: u64 = (1 << left_up) | (1 << right_up) | (1 << other_up);

pub fn clickOf(kind: usize, flags: usize, button: isize) Click {
    if (kind == right_up or flags & control_key != 0) return .menu;
    if (kind != other_up) return .popup;
    return if (button == middle_button) .middle else .none;
}

const native = switch (builtin.os.tag) {
    .macos => @import("tray_macos.zig"),
    .windows => @import("tray_windows.zig"),
    else => @import("tray_linux.zig"),
};

pub const Tray = native.Tray;

test "clickOf classifies left, control, right, and middle clicks" {
    const testing = std.testing;
    try testing.expectEqual(Click.popup, clickOf(left_up, 0, 0));
    try testing.expectEqual(Click.menu, clickOf(left_up, control_key, 0));
    try testing.expectEqual(Click.menu, clickOf(right_up, 0, 1));
    try testing.expectEqual(Click.middle, clickOf(other_up, 0, middle_button));
    try testing.expectEqual(Click.none, clickOf(other_up, 0, 3));
    try testing.expectEqual(Click.popup, clickOf(0, 0, 0));
}

test {
    _ = native;
    if (builtin.os.tag == .linux) _ = @import("tray_sni.zig");
}
