// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

pub const Rect = struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,

    pub fn overlap(a: Rect, b: Rect) Rect {
        const x = @max(a.x, b.x);
        const y = @max(a.y, b.y);
        const w = @max(0, @min(a.x + a.w, b.x + b.w) - x);
        return .{ .x = x, .y = y, .w = w, .h = @max(0, @min(a.y + a.h, b.y + b.h) - y) };
    }
};
pub const Color = [4]f32;
pub const Tag = u32;
pub const Size = struct { width: u32, height: u32, scale: f32 };
pub const Surface = struct { display: *anyopaque, window: *anyopaque };

pub const Stop = struct { color: Color, position: f32 };
pub const Gradient = union(enum) {
    linear: struct { angle_degrees: f32, stops: []const Stop },
    radial: struct { center: [2]f32, radius: [2]f32, stops: []const Stop },
};
pub const Fill = union(enum) { color: Color, gradient: Gradient };
pub const Edge = struct { color: Color, width: f32 };
pub const Shadow = struct { color: Color, offset: [2]f32, blur: f32, spread: f32 };
pub const Fit = enum(u8) { fill, cover, contain };

pub const Command = union(enum) {
    move: [2]f32,
    line: [2]f32,
    cubic: [3][2]f32,
    arc: struct { center: [2]f32, radius: f32, from: f32, to: f32, clockwise: bool },
    close,
};
pub const Rule = enum(u8) { nonzero, even_odd };
pub const Join = enum(u8) { miter, round, bevel };
pub const Cap = enum(u8) { butt, round, square };
pub const Stroke = struct {
    width: f32,
    color: Color,
    join: Join = .miter,
    cap: Cap = .butt,
};
pub const Path = struct {
    id: u64 = 0,
    commands: []const Command,
    rule: Rule = .nonzero,
    fill: ?Fill = null,
    stroke: ?Stroke = null,
};
pub const Quad = struct { dest: Rect, source: Rect };

pub const Ease = struct { duration_ms: f32, curve: Curve };
pub const Item = union(enum) {
    box: struct {
        rect: Rect,
        radii: [4]f32 = @splat(0),
        fill: Fill,
        edge: ?Edge = null,
        ease: ?Ease = null,
    },
    shadow: struct { rect: Rect, radii: [4]f32 = @splat(0), shadow: Shadow, ease: ?Ease = null },
    picture: struct {
        key: []const u8,
        rect: Rect,
        fit: Fit = .fill,
        radii: [4]f32 = @splat(0),
        alpha: f32 = 1,
        flip_y: bool = false,
    },
    glyphs: struct { page: u32, quads: []const Quad, color: Color },
    path: Path,
};
pub const Clip = struct { rect: Rect, radius: f32 = 0 };
pub const Group = struct {
    transform: [6]f32 = .{ 1, 0, 0, 1, 0, 0 }, clip: ?Clip = null, alpha: f32 = 1,
    tone: [2]f32 = .{ 1, 1 }, fade: ?[4]f32 = null, exit: ?Motion = null,
    blur: f32 = 0, backdrop_blur: f32 = 0,
    glass: ?*const Glass = null,
    progressive_blur: ?*const ProgressiveBlur = null,
    theme_wave: ?*const ThemeWave = null,
};

pub const Property = enum(u8) { translation, scale, opacity, tone };
pub const Curve = union(enum) {
    cubic: [4]f32, spring: struct { stiffness: f32, damping: f32, mass: f32 },
    decay: struct { time_constant_ms: f32 },
};
pub const Motion = struct {
    property: Property, to: [2]f32, duration_ms: f32, delay_ms: f32 = 0, curve: Curve,
    from: ?[2]f32 = null, repeat: u16 = 1, alternate: bool = false,
};

pub const Present = enum(u8) { fifo, mailbox };
pub const Options = struct { present: Present = .fifo, images: u32 = 0, spare: bool = false };
pub const Format = enum(u8) { rgba8, bc7 };
pub const Pixels = struct {
    format: Format, width: u32, height: u32, levels: u8 = 1, bytes: []const u8, mips: bool = true,
};
pub const glyph_side: u32 = 1024;
pub const Box = extern struct { x: i32, y: i32, w: u32, h: u32 };
pub const Frame = struct {
    drawn: bool, more: bool, instances: u32, draws: u32, rects: []const Box = &.{},
    clear: bool = false, buffer: ?u8 = null, fence: i32 = -1,
};
pub const Buffer = struct {
    fd: i32, width: u32, height: u32, stride: u32, offset: u32, modifier: u64, format: u32,
};
pub const Memory = struct {
    swapchain: u64 = 0, images: u32 = 0, canvas: u64 = 0, pictures: u64 = 0, glyphs: u64 = 0,
    paths: u64 = 0, chunks: u32 = 0, layers: u64 = 0, records: u64 = 0, staging: u64 = 0,
    taps: u64 = 0,
};
pub const Tap = struct { ns: u64, rects: []const Box, pixels: []const u8 };
pub const Error = error{Unavailable} || std.mem.Allocator.Error;

pub const features = @import("features.zig");
pub const Features = features.Features;
pub const glass_mod = @import("glass.zig");
pub const Glass = glass_mod.Glass;
pub const GlassStyle = glass_mod.GlassStyle;
pub const GlassPane = glass_mod.GlassPane;
pub const ProgressiveBlur = glass_mod.ProgressiveBlur;
pub const ThemeWave = glass_mod.ThemeWave;
pub const surface = @import("surface.zig");
pub const SurfaceOptions = surface.SurfaceOptions;
pub const ExternalFormat = surface.ExternalFormat;
pub const ExternalHandle = surface.ExternalHandle;
pub const ExternalTexture = surface.ExternalTexture;
pub const Scene = @import("scene.zig").Scene;
pub const Sample = @import("motion.zig").Sample;
pub const sample = @import("motion.zig").sample;
pub const Canvas = @import("canvas.zig").Canvas;
pub const Atlas = @import("atlas.zig").Atlas;

test {
    _ = @import("motion.zig");
    _ = @import("path.zig");
    _ = @import("glass.zig");
    _ = @import("surface.zig");
    _ = @import("gpu/import.zig");
    _ = @import("scene.zig");
    _ = @import("canvas.zig");
    _ = @import("canvas_test.zig");
    _ = @import("atlas.zig");
}
