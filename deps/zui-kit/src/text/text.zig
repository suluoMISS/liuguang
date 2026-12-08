// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const types = @import("../types.zig");
const units = @import("../units.zig");
const paint = @import("../paint/paint.zig");

pub const Rect = units.Rect;
pub const Color = units.Color;
pub const Error = paint.Error;

pub const Style = struct {
    size: f32 = 13,
    weight: u16 = 400,
    italic: bool = false,
    color: Color = @splat(1),
    alpha: f32 = 1,
    alignment: types.TextAlign = .start,
    vertical: enum { top, middle, bottom } = .middle,
    wrap: bool = false,
    lines: u16 = 1,
    line_height: f32 = 0,
    letter_spacing: f32 = 0,
    families: []const []const u8 = &.{},
    features: []const types.FontFeature = &.{},
    language: []const u8 = "",
    direction: ?types.TextDirection = null,
    writing_mode: types.WritingMode = .horizontal,
};

pub const Text = @import("layout.zig").Text;
pub const rich = @import("rich.zig");
pub const Span = rich.Span;
pub const app_fonts = !@import("fonts.zig").windows and @import("builtin").os.tag != .macos;
pub const addFonts = if (app_fonts) @import("fontconfig.zig").add else struct {
    fn noop(_: []const u8) void {}
}.noop;
