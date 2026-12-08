// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

pub const tokens = @import("tokens.zig");
pub const format = @import("format.zig");
pub const splitter = @import("splitter.zig");
pub const table = @import("table.zig");
pub const crossfade = @import("crossfade.zig");

pub const State = packed struct(u8) {
    hovered: bool = false,
    pressed: bool = false,
    focused: bool = false,
    ring: bool = false,
    _: u4 = 0,
};

pub const Event = enum(u16) {
    press,
    edit,
    context,
    activate,
    drop,
    drag,
    hover,
};

pub const Input = struct {
    text: ?[]const u8 = null,
    paths: []const []const u8 = &.{},
    rows: ?[2]u64 = null,
    drop: ?struct { target: []const u8, after: bool } = null,
};

pub const ImageFit = enum(u16) { fill, cover, contain };
pub const TextAlign = enum(u16) { start, center, end };
pub const TextDirection = enum(u16) { auto, left_to_right, right_to_left };
pub const WritingMode = enum(u16) { horizontal, vertical_rl, vertical_lr };
pub const DropAxis = enum(u16) { horizontal, vertical, end };
pub const DragTarget = enum(u16) { window, local, minimize, maximize, close, main };
pub const FilePickerMode = enum(u16) { file, files, directory, save };
pub const LocalSuggestionSource = enum(u16) { font_families };

pub const ColorStop = struct { color: [4]f32, position: f32 };
pub const Gradient = union(enum(u16)) {
    linear: struct { angle_degrees: f32, stops: []const ColorStop },
    radial: struct { center: [2]f32, radius: [2]f32, stops: []const ColorStop },
};

pub const Shadow = struct {
    color: [4]f32,
    offset: [2]f32,
    blur: f32,
    spread: f32,
};

pub const Transition = union(enum(u16)) {
    cubic: struct { duration_ms: f64, control: [4]f64 },
    spring: struct { stiffness: f64, damping: f64, mass: f64 },
    decay: struct { time_constant_ms: f64, duration_ms: f64 },
};

pub const Entrance = struct {
    start_ms: ?f64 = null,
    delay_ms: f64 = 0,
    translation: [2]f32 = .{ 0, 0 },
    scale: [2]f32 = .{ 1, 1 },
    opacity: f32 = 0,
    transition: Transition,
    opacity_duration_ms: f64 = 0,
};

pub const Hover = struct {
    grow: [2]f32 = .{ 0, 0 },
    duration_ms: f64 = 0,
    saturation: f32 = 1,
    brightness: f32 = 1,
    z_index: i32 = 0,
    ancestor: bool = false,
    opacity: ?[2]f32 = null,
    translation: ?[2]f32 = null,
    ease: ?Transition = null,
};

pub const TransformTimeline = struct {
    start_ms: f64,
    from: [2]f32,
    to: [2]f32,
    transition: Transition,
    delay_ms: f64 = 0,
    repeat: u16 = 1,
    alternate: bool = false,
    scale: bool = false,
};

pub const Motion = struct {
    space: [2]f64 = .{ 0, 0 },
    layout: ?Transition = null,
    enter: ?Entrance = null,
    exit: ?Entrance = null,
    exiting: bool = false,
    hover: ?Hover = null,
    timeline: ?TransformTimeline = null,
};

pub const RangePaint = struct {
    track_height: f32,
    thumb_size: f32,
    background: [4]f32 = @splat(0),
    thumb: [4]f32 = @splat(0),
    active_thumb_size: f32,
};

pub const DragDrop = struct {
    group: []const u8,
    source: bool = false,
    target: ?DropAxis = null,
};

pub const ScrollFollow = struct {
    identity: []const u8,
    target: ?[]const u8 = null,
    enabled: bool = false,
    @"resume": u64 = 0,
    @"align": f32 = 0.5,
    reach: bool = false,
};

pub const Sticky = struct {
    top: f32,
    reveal_after: ?[]const u8 = null,
};

pub const ChoiceOption = struct {
    id: []const u8,
    label: []const u8,
    enabled: bool = true,
};

pub const FilePickerFilter = struct {
    label: []const u8,
    patterns: []const []const u8,
};

pub const FilePickerSave = struct {
    suggested_filename: []const u8 = "",
    filters: []const FilePickerFilter = &.{},
};

pub const FilePickerSelection = union(enum(u16)) {
    paths: void,
    edit_and_press: struct { edit: []const u8, press: []const u8 },
};

pub const PopupKeyboard = struct {
    query: []const u8,
    items: []const []const u8,
};

pub const Suggestions = struct {
    values: []const []const u8,
    source: ?LocalSuggestionSource = null,
};

pub const WindowAnchor = struct {
    request: u64,
    index: u64,
    key: ?[]const u8 = null,
    offset: f32 = 0,
};

pub const WindowRange = struct { start: u64, len: u32 };

pub const WindowColumn = struct {
    label: []const u8,
    sort: u32 = 0,
    min_width: f32 = 44,
};

pub const WindowList = struct {
    generation: u64 = 0,
    total: u64 = 0,
    ranges: []const WindowRange = &.{},
    estimate: f32 = 32,
    rows: u32 = 0,
    per_row: u32 = 0,
    anchor: ?WindowAnchor = null,
    columns: []const WindowColumn = &.{},
    variable_height: bool = false,
};

pub const Modifier = enum { control, alt, shift, super };

pub const ShortcutAction = struct {
    kind: enum { press, edit },
    value: ?[]const u8 = null,
};

pub const Shortcut = struct {
    key: []const u8,
    modifiers: []const Modifier = &.{},
    node: []const u8,
    action: ShortcutAction,
};

pub const named_keys: std.StaticStringMap(u32) = .initComptime(.{
    .{ "Space", ' ' },
    .{ "Enter", 0xff0d },
    .{ "Escape", 0xff1b },
    .{ "ArrowUp", 0xff52 },
    .{ "ArrowDown", 0xff54 },
    .{ "ArrowLeft", 0xff51 },
    .{ "ArrowRight", 0xff53 },
    .{ "Home", 0xff50 },
    .{ "End", 0xff57 },
    .{ "PageUp", 0xff55 },
    .{ "PageDown", 0xff56 },
    .{ "Delete", 0xffff },
    .{ "Backspace", 0xff08 },
});

test "rgba unpacks RGBA words and named_keys maps Space" {
    const c = tokens.rgba(0xff0080ff);
    try std.testing.expectEqual(@as(f32, 1), c[0]);
    try std.testing.expectEqual(@as(f32, 0), c[1]);
    try std.testing.expectApproxEqAbs(@as(f32, 128.0 / 255.0), c[2], 0.001);
    try std.testing.expectEqual(@as(f32, 1), c[3]);
    try std.testing.expectEqual(@as(?u32, ' '), named_keys.get("Space"));
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(tokens);
    std.testing.refAllDecls(format);
    std.testing.refAllDecls(splitter);
    std.testing.refAllDecls(table);
    std.testing.refAllDecls(crossfade);
}
