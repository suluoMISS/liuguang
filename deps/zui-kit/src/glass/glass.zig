// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const units = @import("../units.zig");

pub const Style = enum(u8) { regular, clear };

pub const Access = struct {
    dark: bool = false,
    reduce_transparency: bool = false,
    high_contrast: bool = false,
    reduce_motion: bool = false,
};

pub const Interaction = struct {
    hover: f32 = 0,
    press: f32 = 0,
};

pub const Options = struct {
    style: Style = .regular,
    clarity: f32 = 0,
    tint: units.Color = .{ 0, 0, 0, 0 },
    interactive: bool = false,
    radius: f32 = 16,
    corners: ?[4]f32 = null,
    light_angle: f32 = std.math.pi * 0.5,
    merge: f32 = 0,
    panes: []const zui.GlassPane = &.{},
};

pub const ProgressiveOptions = struct {
    blur: f32 = 16,
    start: [2]f32 = .{ 0, 0 },
    end: [2]f32 = .{ 0, 1 },
    radius: f32 = 0,
    corners: ?[4]f32 = null,
    tint: units.Color = .{ 0, 0, 0, 0 },
};

pub const ScrollEdgeStyle = enum(u8) { soft, hard };

pub const ScrollEdge = struct {
    style: ScrollEdgeStyle = .soft,
    background: units.Color = .{ 1, 1, 1, 1 },
    dark: bool = false,

    pub fn gradientAlpha(self: ScrollEdge) f32 {
        return if (self.style == .soft) 0.85 else 0.8245;
    }

    pub fn blurRadius(self: ScrollEdge) f32 {
        return if (self.style == .hard) 6.4 else 0;
    }

    pub fn hairlineColor(self: ScrollEdge) units.Color {
        return if (self.dark) .{ 1, 1, 1, 0.07 } else .{ 0, 0, 0, 0.10 };
    }

    pub fn toProgressive(self: ScrollEdge, top_edge: bool) ProgressiveOptions {
        const tint: units.Color = .{
            self.background[0],
            self.background[1],
            self.background[2],
            self.gradientAlpha(),
        };
        return .{
            .blur = self.blurRadius(),
            .start = if (top_edge) .{ 0, 1 } else .{ 0, 0 },
            .end = if (top_edge) .{ 0, 0 } else .{ 0, 1 },
            .tint = tint,
        };
    }
};

pub const Group = struct {
    merge: f32 = 24,
    options: Options = .{},
    panes: [zui.glass_mod.max_panes]zui.GlassPane = undefined,
    count: usize = 0,

    pub fn add(g: *Group, rect: units.Rect, radii: [4]f32) bool {
        if (g.count >= g.panes.len) return false;
        g.panes[g.count] = .{
            .rect = .{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h },
            .radii = radii,
        };
        g.count += 1;
        return true;
    }

    pub fn resolve(g: *const Group, size: [2]f32, access: Access, state: Interaction) zui.Glass {
        var opt = g.options;
        opt.merge = g.merge;
        opt.panes = g.panes[0..g.count];
        return toZuiGlass(opt, size, access, state);
    }
};

const Curve3 = [3]f32;
const pane_blur: Curve3 = .{ 10, 5, 2 };
const pane_light_low: Curve3 = .{ 0.541, 0.35, 0.2 };
const pane_dark_low: Curve3 = .{ 0.15, 0.15, 0.1 };
const pane_dark_high: Curve3 = .{ 0.51, 0.6, 0.85 };
const pane_rim: Curve3 = .{ 0.35, 0.5, 0.5 };
const pane_bezel: Curve3 = .{ 36, 48, 48 };

fn lerp(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

fn sample3(c: Curve3, t: f32) f32 {
    const x = std.math.clamp(t, 0, 1);
    if (x <= 0.5) return lerp(c[0], c[1], x * 2);
    return lerp(c[1], c[2], (x - 0.5) * 2);
}

fn smoothstep(edge0: f32, edge1: f32, x: f32) f32 {
    const t = std.math.clamp((x - edge0) / (edge1 - edge0), 0, 1);
    return t * t * (3 - 2 * t);
}

pub fn clarityFactor(clarity: f32, size: [2]f32) f32 {
    const min_dim = @min(size[0], size[1]);
    return std.math.clamp(clarity, 0, 1) * smoothstep(100, 200, min_dim);
}

pub fn interactiveRect(
    rect: units.Rect,
    opt: Options,
    state: Interaction,
    access: Access,
) units.Rect {
    if (!opt.interactive or access.reduce_motion) return rect;
    const p = std.math.clamp(state.press, 0, 1);
    const dx = 1.1 * p;
    const dy = 0.45 * p;
    return .{
        .x = rect.x - dx,
        .y = rect.y - dy,
        .w = rect.w + 2 * dx,
        .h = rect.h + 2 * dy,
    };
}

pub fn interactiveRadii(opt: Options, state: Interaction, access: Access) [4]f32 {
    var r = opt.corners orelse [4]f32{ opt.radius, opt.radius, opt.radius, opt.radius };
    if (opt.interactive and !access.reduce_motion) {
        const grow = 0.45 * std.math.clamp(state.press, 0, 1);
        for (&r) |*v| v.* += grow;
    }
    return r;
}

pub fn toZuiGlass(
    opt: Options,
    size: [2]f32,
    access: Access,
    state: Interaction,
) zui.Glass {
    const radii = interactiveRadii(opt, state, access);
    const hover = if (opt.interactive) std.math.clamp(state.hover, 0, 1) else 0;
    var out: zui.Glass = .{
        .tint = opt.tint,
        .radii = radii,
        .light_angle = opt.light_angle,
        .merge = opt.merge,
        .panes = opt.panes,
    };
    if (opt.style == .clear) {
        out.blur = 1;
        out.low = 0.125;
        out.high = 1.082;
        out.curve = 1;
        out.saturation = 1;
        out.rim = 0.5;
        out.bezel = 48;
    } else {
        const c = clarityFactor(opt.clarity, size);
        out.blur = sample3(pane_blur, c);
        out.bezel = sample3(pane_bezel, c);
        out.rim = sample3(pane_rim, c);
        if (access.dark) {
            out.low = sample3(pane_dark_low, c);
            out.high = sample3(pane_dark_high, c);
            out.curve = 2;
            out.saturation = 2.2;
        } else {
            out.low = sample3(pane_light_low, c);
            out.high = 1;
            out.curve = 1.2;
            out.saturation = 1;
        }
    }
    out.rim += 0.18 * hover;
    out.low = std.math.clamp(out.low + 0.02 * hover, 0, 1);
    out.high = std.math.clamp(out.high + 0.02 * hover, 0, 1.5);
    if (access.high_contrast) {
        out.rim += 0.15;
        out.rim_width = @max(out.rim_width, 1.5);
    }
    return out;
}

pub fn toZuiProgressive(opt: ProgressiveOptions) zui.ProgressiveBlur {
    return .{
        .blur = @max(0, opt.blur),
        .start = opt.start,
        .end = opt.end,
        .radii = opt.corners orelse [4]f32{ opt.radius, opt.radius, opt.radius, opt.radius },
        .tint = opt.tint,
    };
}

pub fn fallbackSurface(access: Access, surface: units.Color, tint: units.Color) units.Color {
    if (!access.reduce_transparency) return tint;
    const a = std.math.clamp(tint[3], 0, 1);
    return .{
        lerp(surface[0], tint[0], a),
        lerp(surface[1], tint[1], a),
        lerp(surface[2], tint[2], a),
        1,
    };
}

pub fn dyadicBlurSchedule(most: f32, least: f32, out: []f32) []f32 {
    if (out.len == 0 or most <= 0) return out[0..0];
    const floor_val = @max(2.0, least);
    var hi = most;
    var count: usize = 0;
    while (count < out.len and hi > floor_val * 1.05) {
        const lo = @max(floor_val, hi * 0.5);
        out[count] = @sqrt(@max(0.0, hi * hi - lo * lo));
        count += 1;
        hi = lo;
    }
    if (count < out.len) {
        out[count] = hi;
        count += 1;
    }
    return out[0..count];
}

test "liquid glass resolves light dark clear interactive and accessibility parameters" {
    const light = toZuiGlass(.{}, .{ 240, 240 }, .{}, .{});
    try std.testing.expectApproxEqAbs(@as(f32, 10), light.blur, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.541), light.low, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 36), light.bezel, 0.001);

    const clear = toZuiGlass(.{ .style = .clear }, .{ 240, 240 }, .{}, .{});
    try std.testing.expectApproxEqAbs(@as(f32, 1), clear.blur, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.082), clear.high, 0.001);

    const hc = toZuiGlass(
        .{ .interactive = true },
        .{ 240, 240 },
        .{ .dark = true, .high_contrast = true },
        .{ .hover = 1, .press = 1 },
    );
    try std.testing.expect(hc.rim > 0.65);
    try std.testing.expect(hc.rim_width >= 1.5);
    try std.testing.expectApproxEqAbs(@as(f32, 2.2), hc.saturation, 0.001);

    const expanded = interactiveRect(
        .{ .x = 10, .y = 20, .w = 100, .h = 40 },
        .{ .interactive = true },
        .{ .press = 1 },
        .{},
    );
    try std.testing.expectApproxEqAbs(@as(f32, 102.2), expanded.w, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 40.9), expanded.h, 0.001);

    var grp: Group = .{};
    try std.testing.expect(grp.add(.{ .x = 0, .y = 0, .w = 60, .h = 40 }, @splat(12)));
    try std.testing.expect(grp.add(.{ .x = 68, .y = 0, .w = 60, .h = 40 }, @splat(12)));
    const resolved = grp.resolve(.{ 128, 40 }, .{}, .{});
    try std.testing.expectEqual(@as(usize, 2), resolved.panes.len);
    try std.testing.expectEqual(@as(f32, 24), resolved.merge);

    var steps: [8]f32 = undefined;
    const sched = dyadicBlurSchedule(16, 2, &steps);
    try std.testing.expect(sched.len >= 3);
    const fb = fallbackSurface(
        .{ .reduce_transparency = true },
        .{ 1, 1, 1, 1 },
        .{ 0, 0, 0, 0.5 },
    );
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), fb[0], 0.001);
    try std.testing.expectEqual(@as(f32, 1), fb[3]);
}
