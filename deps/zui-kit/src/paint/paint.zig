// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const types = @import("../types.zig");
const units = @import("../units.zig");
const zui = @import("zui");

pub const Rect = units.Rect;
pub const Color = units.Color;
pub const Fit = types.ImageFit;
pub const Quad = zui.Quad;
pub const Source = union(enum) {
    file: []const u8,
    bytes: []const u8,
    pixels: struct { rgba: []const u8, width: u32, height: u32, row: u32 },
};
pub const Property = enum(u8) { translation, scale, opacity, tone };
pub const Motion = struct {
    tag: u32,
    property: Property,
    to: [2]f32,
    from: ?[2]f32 = null,
    delay_ms: f32 = 0,
    transition: types.Transition,
    at_ns: u64,
    repeat: u16 = 1,
    alternate: bool = false,
};
pub const picture_budget: u64 = 1 << 30;

pub fn curveOf(t: types.Transition) zui.Curve {
    return switch (t) {
        .cubic => |c| .{ .cubic = .{
            @floatCast(c.control[0]),
            @floatCast(c.control[1]),
            @floatCast(c.control[2]),
            @floatCast(c.control[3]),
        } },
        .spring => |s| .{ .spring = .{
            .stiffness = @floatCast(s.stiffness),
            .damping = @floatCast(s.damping),
            .mass = @floatCast(s.mass),
        } },
        .decay => |d| .{ .decay = .{ .time_constant_ms = @floatCast(d.time_constant_ms) } },
    };
}

pub fn spanOf(t: types.Transition) f64 {
    return switch (t) {
        .cubic => |c| c.duration_ms,
        .spring => 0,
        .decay => |d| d.duration_ms,
    };
}
pub const Error = error{Unavailable} || std.mem.Allocator.Error;

pub const Painter = @import("painter.zig").Painter;
pub const decoder = @import("decoder.zig");
pub const formats = @import("pictures").formats;
