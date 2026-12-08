// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const units = @import("../units.zig");

pub const CursorShape = enum(u8) {
    default,
    pointer,
    text,
    grab,
    grabbing,
    ew_resize,
    ns_resize,
    nwse_resize,
    nesw_resize,
    not_allowed,
};
pub const Appearance = @import("appearance.zig").Appearance;
pub const ClipboardImage = struct {
    png: []const u8 = &.{},
    rgba: []const u8 = &.{},
    width: u32 = 0,
    height: u32 = 0,
};
pub const TrafficLights = struct {
    full_size_content_view: bool = false,
    position: ?[2]f32 = null,
};

pub const Options = struct {
    title: []const u8,
    app_id: []const u8,
    width: u32,
    height: u32,
    resizable: bool = true,
    decorations: bool = false,
    fullscreen: bool = false,
    panel: bool = false,
    panel_namespace: []const u8 = "zui-panel",
    at: [2]i32 = @splat(0),
    close_on_blur: bool = false,
    min_width: u32 = 0,
    min_height: u32 = 0,
    traffic_lights: TrafficLights = .{},
};
pub const Size = struct {
    width: u32,
    height: u32,
    scale: f32,
    pub fn pixels(s: Size) Size {
        return .{
            .width = @intFromFloat(@round(@as(f32, @floatFromInt(s.width)) * s.scale)),
            .height = @intFromFloat(@round(@as(f32, @floatFromInt(s.height)) * s.scale)),
            .scale = s.scale,
        };
    }
};
pub const Surface = struct { connection: *anyopaque, window: *anyopaque };
pub const Presentation = struct { resizable: bool, decorations: bool, fullscreen: bool };
pub const Modifiers = packed struct(u8) {
    shift: bool = false, ctrl: bool = false, alt: bool = false, super: bool = false, _: u4 = 0 };
pub const Pointer = struct { x: f32, y: f32, button: u32 = 0, modifiers: Modifiers = .{} };
pub const Scroll = struct {
    x: f32,
    y: f32,
    dx: f32,
    dy: f32,
    lines: [2]f32,
    wheel: bool,
    modifiers: Modifiers,
};
pub const Key = struct {
    sym: u32,
    code: u32,
    text: []const u8,
    down: bool,
    repeated: bool,
    modifiers: Modifiers,
};
pub const Preedit = struct { text: []const u8, cursor: u32, anchor: u32 };
pub const TextInput = struct { text: []const u8, cursor: u32, anchor: u32, caret: units.Rect };
pub const Event = union(enum) {
    frame: u64,
    resize: Size,
    disconnected,
    close,
    focus: bool,
    motion: Pointer,
    press: Pointer,
    release: Pointer,
    leave,
    scroll: Scroll,
    key: Key,
    text: []const u8,
    preedit: Preedit,
    delete_text: [2]u32,
    paste: []const u8,
    files: []const []const u8,
    token: []const u8,
    appearance: Appearance,
    paste_image: ClipboardImage,
};
pub const Sink = struct { context: *anyopaque, event: *const fn (*anyopaque, Event) void };
pub const Error = error{Unavailable} || std.mem.Allocator.Error;

pub const Window = switch (builtin.os.tag) {
    .windows => @import("windows.zig").Window,
    .macos => @import("macos.zig").Window,
    else => @import("linux.zig").Window,
};
