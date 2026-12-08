// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");

pub const max_panes: usize = 8;

pub const GlassStyle = enum(u8) { regular, clear };

pub const GlassPane = struct {
    rect: zui.Rect,
    radii: [4]f32 = @splat(0),
};

pub const Glass = struct {
    blur: f32 = 10,
    bezel: f32 = 36,
    refraction: f32 = 1.6,
    low: f32 = 0.541,
    high: f32 = 1.0,
    curve: f32 = 1.2,
    saturation: f32 = 1.0,
    rim: f32 = 0.35,
    rim_width: f32 = 1.0,
    light_angle: f32 = std.math.pi * 0.5,
    tint: zui.Color = .{ 0, 0, 0, 0 },
    radii: [4]f32 = @splat(0),
    merge: f32 = 0,
    panes: []const GlassPane = &.{},
};

pub const ProgressiveBlur = struct {
    blur: f32 = 16,
    start: [2]f32 = .{ 0, 0 },
    end: [2]f32 = .{ 0, 1 },
    radii: [4]f32 = @splat(0),
    tint: zui.Color = .{ 0, 0, 0, 0 },
};

pub const ThemeWave = struct {
    center: [2]f32 = .{ 0, 0 },
    radius: f32 = 0,
    feather: f32 = 48,
    invert: bool = false,
    radii: [4]f32 = @splat(0),
};

pub const Effect = union(enum) {
    glass: Glass,
    progressive_blur: ProgressiveBlur,
    theme_wave: ThemeWave,

    pub fn blurReach(e: Effect) f32 {
        return switch (e) {
            .glass => |g| @max(0, g.blur),
            .progressive_blur => |p| @max(0, p.blur),
            .theme_wave => 0,
        };
    }

    pub fn padPixels(e: Effect, scale: f32) i32 {
        return switch (e) {
            .glass => |g| blk: {
                const reach = @max(g.blur, g.bezel * g.refraction * 0.5);
                break :blk @intFromFloat(@ceil(reach * scale));
            },
            .progressive_blur => |p| @intFromFloat(@ceil(@max(0, p.blur) * scale)),
            .theme_wave => 0,
        };
    }
};

pub const Mode = enum(u32) {
    glass = 0,
    progressive_blur = 1,
    theme_wave = 2,
};

pub const GpuParams = extern struct {
    layer_box: [4]f32,
    edge_box: [4]f32,
    tex_limit: [4]f32,
    tint: [4]f32,
    optics_a: [4]f32,
    optics_b: [4]f32,
    optics_c: [4]f32,
    meta: [4]u32,
    pane_rects: [max_panes][4]f32,
    pane_radii: [max_panes][4]f32,
};

pub const Push = extern struct {
    destination: [4]f32,
    param_index: u32,
    pad0: u32 = 0,
    pad1: u32 = 0,
    pad2: u32 = 0,
};

pub fn packGlass(
    g: Glass,
    layer_box: [4]f32,
    edge_box: [4]f32,
    sharp_limit: [2]f32,
    blur_limit: [2]f32,
    alpha: f32,
    scale: f32,
) GpuParams {
    var out: GpuParams = std.mem.zeroes(GpuParams);
    out.layer_box = layer_box;
    out.edge_box = edge_box;
    out.tex_limit = .{ sharp_limit[0], sharp_limit[1], blur_limit[0], blur_limit[1] };
    out.tint = g.tint;
    out.optics_a = .{
        @max(1.0, g.bezel),
        g.refraction * @max(1.0, g.bezel),
        g.low,
        g.high,
    };
    out.optics_b = .{
        @max(0.01, g.curve),
        @max(0.0, g.saturation),
        @max(0.0, g.rim),
        @max(0.1, g.rim_width),
    };
    out.optics_c = .{
        @cos(g.light_angle),
        @sin(g.light_angle),
        @max(0.0, g.merge),
        std.math.clamp(alpha, 0, 1),
    };
    if (g.panes.len == 0) {
        out.meta = .{ @intFromEnum(Mode.glass), 1, @bitCast(scale), 0 };
        out.pane_rects[0] = edge_box;
        out.pane_radii[0] = g.radii;
    } else {
        const count: usize = @min(g.panes.len, max_panes);
        out.meta = .{ @intFromEnum(Mode.glass), @intCast(count), @bitCast(scale), 0 };
        for (g.panes[0..count], 0..) |pane, i| {
            out.pane_rects[i] = .{ pane.rect.x, pane.rect.y, pane.rect.w, pane.rect.h };
            out.pane_radii[i] = pane.radii;
        }
    }
    return out;
}

pub fn packProgressive(
    p: ProgressiveBlur,
    layer_box: [4]f32,
    edge_box: [4]f32,
    sharp_limit: [2]f32,
    blur_limit: [2]f32,
    alpha: f32,
    scale: f32,
) GpuParams {
    var out: GpuParams = std.mem.zeroes(GpuParams);
    out.layer_box = layer_box;
    out.edge_box = edge_box;
    out.tex_limit = .{ sharp_limit[0], sharp_limit[1], blur_limit[0], blur_limit[1] };
    out.tint = p.tint;
    out.optics_a = .{ p.start[0], p.start[1], p.end[0], p.end[1] };
    out.optics_c = .{ 0, 0, 0, std.math.clamp(alpha, 0, 1) };
    out.meta = .{ @intFromEnum(Mode.progressive_blur), 1, @bitCast(scale), 0 };
    out.pane_radii[0] = p.radii;
    return out;
}

pub fn packWave(
    w: ThemeWave,
    layer_box: [4]f32,
    edge_box: [4]f32,
    sharp_limit: [2]f32,
    blur_limit: [2]f32,
    alpha: f32,
    scale: f32,
) GpuParams {
    var out: GpuParams = std.mem.zeroes(GpuParams);
    out.layer_box = layer_box;
    out.edge_box = edge_box;
    out.tex_limit = .{ sharp_limit[0], sharp_limit[1], blur_limit[0], blur_limit[1] };
    out.optics_a = .{
        w.center[0],
        w.center[1],
        @max(0.0, w.radius),
        @max(0.5, w.feather),
    };
    out.optics_c = .{ if (w.invert) 1.0 else 0.0, 0, 0, std.math.clamp(alpha, 0, 1) };
    out.meta = .{ @intFromEnum(Mode.theme_wave), 1, @bitCast(scale), 0 };
    out.pane_radii[0] = w.radii;
    return out;
}

test "glass gpu params layout matches std430 alignment and packs panes" {
    try std.testing.expectEqual(@as(usize, 384), @sizeOf(GpuParams));
    try std.testing.expectEqual(@as(usize, 32), @sizeOf(Push));
    const panes = [_]GlassPane{
        .{ .rect = .{ .x = 10, .y = 20, .w = 80, .h = 40 }, .radii = @splat(16) },
        .{ .rect = .{ .x = 96, .y = 20, .w = 80, .h = 40 }, .radii = @splat(16) },
    };
    const packed_g = packGlass(
        .{ .merge = 24, .panes = &panes },
        .{ 0, 0, 200, 100 },
        .{ 10, 20, 166, 40 },
        .{ 1, 1 },
        .{ 1, 1 },
        1,
        2,
    );
    try std.testing.expectEqual(@as(u32, 0), packed_g.meta[0]);
    try std.testing.expectEqual(@as(u32, 2), packed_g.meta[1]);
    try std.testing.expectEqual(@as(f32, 24), packed_g.optics_c[2]);
}
