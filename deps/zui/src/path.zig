// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const Allocator = std.mem.Allocator;

const Library = opaque {};
const Stroker = opaque {};
const Vector = extern struct { x: c_long, y: c_long };
const Knot = *const Vector;
const Box = extern struct {
    x_min: c_long = 0,
    y_min: c_long = 0,
    x_max: c_long = 0,
    y_max: c_long = 0,
};
const Outline = extern struct {
    n_contours: c_ushort,
    n_points: c_ushort,
    points: [*]Vector,
    tags: [*]u8,
    contours: [*]c_ushort,
    flags: c_int,
};
const Bitmap = extern struct {
    rows: c_uint,
    width: c_uint,
    pitch: c_int,
    buffer: [*]u8,
    num_grays: c_ushort = 256,
    pixel_mode: u8 = 2,
    palette_mode: u8 = 0,
    palette: ?*anyopaque = null,
};
const Params = extern struct {
    target: *const Bitmap,
    source: ?*const anyopaque = null,
    flags: c_int = 1,
    gray_spans: ?*const anyopaque = null,
    black_spans: ?*const anyopaque = null,
    bit_test: ?*const anyopaque = null,
    bit_set: ?*const anyopaque = null,
    user: ?*anyopaque = null,
    clip_box: Box = .{},
};

extern fn FT_Init_FreeType(library: *?*Library) c_int;
extern fn FT_Done_FreeType(library: *Library) c_int;
extern fn FT_Outline_Get_CBox(outline: *const Outline, box: *Box) void;
extern fn FT_Outline_Translate(outline: *const Outline, x: c_long, y: c_long) void;
extern fn FT_Outline_Render(library: *Library, outline: *Outline, params: *const Params) c_int;
extern fn FT_Stroker_New(library: *Library, stroker: *?*Stroker) c_int;
extern fn FT_Stroker_Set(s: *Stroker, radius: c_long, cap: c_int, join: c_int, miter: c_long) void;
extern fn FT_Stroker_BeginSubPath(stroker: *Stroker, to: *const Vector, open: u8) c_int;
extern fn FT_Stroker_LineTo(stroker: *Stroker, to: *const Vector) c_int;
extern fn FT_Stroker_CubicTo(s: *Stroker, a: Knot, b: Knot, to: Knot) c_int;
extern fn FT_Stroker_EndSubPath(stroker: *Stroker) c_int;
extern fn FT_Stroker_GetCounts(stroker: *Stroker, points: *c_uint, contours: *c_uint) c_int;
extern fn FT_Stroker_Export(stroker: *Stroker, outline: *Outline) void;
extern fn FT_Stroker_Done(stroker: *Stroker) void;

const even_odd_fill = 2;
const far: f32 = 1 << 20;
const joins = [_]c_int{ 2, 0, 1 };
const on: u8 = 1;
const cubic: u8 = 2;

pub const Part = enum { fill, stroke };
pub const Mask = struct { origin: [2]f32, width: u32, height: u32, pixels: []u8 };

pub const Raster = struct {
    library: *Library,

    pub fn open() error{Unavailable}!Raster {
        var library: ?*Library = null;
        if (FT_Init_FreeType(&library) != 0) return error.Unavailable;
        return .{ .library = library.? };
    }

    pub fn close(r: Raster) void {
        _ = FT_Done_FreeType(r.library);
    }

    pub fn render(r: Raster, gpa: Allocator, path: zui.Path, scale: [2]f32, part: Part) !?Mask {
        var shape = try trace(gpa, path.commands, scale);
        defer shape.deinit(gpa);
        if (part == .fill) {
            var outline = shape.outline();
            if (path.rule == .even_odd) outline.flags = even_odd_fill;
            return r.draw(gpa, &outline);
        }
        const stroke = path.stroke.?;
        const unit = (scale[0] + scale[1]) / 2;
        const reach = stroke.width * unit * 32;
        if (!(reach >= 0 and reach <= far * 64)) return error.Unavailable;
        var made: ?*Stroker = null;
        if (FT_Stroker_New(r.library, &made) != 0) return error.Unavailable;
        const s = made.?;
        defer FT_Stroker_Done(s);
        const radius: c_long = @intFromFloat(reach);
        const cap = @backingInt(stroke.cap);
        FT_Stroker_Set(s, radius, cap, joins[@backingInt(stroke.join)], 4 << 16);
        var begin: usize = 0;
        for (shape.ends.items, shape.closed.items) |end, closed| {
            const points = shape.points.items[begin .. @as(usize, end) + 1];
            const tags = shape.tags.items[begin .. @as(usize, end) + 1];
            begin = @as(usize, end) + 1;
            const loose = @intFromBool(!closed);
            if (FT_Stroker_BeginSubPath(s, &points[0], loose) != 0) return error.Unavailable;
            var at: usize = 1;
            while (at < points.len) : (at += if (tags[at] == on) 1 else 3) {
                const failed = if (tags[at] == on)
                    FT_Stroker_LineTo(s, &points[at])
                else
                    FT_Stroker_CubicTo(s, &points[at], &points[at + 1], &points[at + 2]);
                if (failed != 0) return error.Unavailable;
            }
            if (FT_Stroker_EndSubPath(s) != 0) return error.Unavailable;
        }
        var point_count: c_uint = 0;
        var contour_count: c_uint = 0;
        if (FT_Stroker_GetCounts(s, &point_count, &contour_count) != 0) return null;
        if (point_count > std.math.maxInt(c_ushort)) return error.Unavailable;
        var border: Shape = .{};
        defer border.deinit(gpa);
        try border.points.resize(gpa, point_count);
        try border.tags.resize(gpa, point_count);
        try border.ends.resize(gpa, contour_count);
        var outline = border.outline();
        outline.n_points = 0;
        outline.n_contours = 0;
        FT_Stroker_Export(s, &outline);
        return r.draw(gpa, &outline);
    }

    fn draw(r: Raster, gpa: Allocator, outline: *Outline) !?Mask {
        if (outline.n_points == 0) return null;
        var box: Box = .{};
        FT_Outline_Get_CBox(outline, &box);
        const left = box.x_min & ~@as(c_long, 63);
        const bottom = box.y_min & ~@as(c_long, 63);
        const width: u32 = @intCast((((box.x_max + 63) & ~@as(c_long, 63)) - left) >> 6);
        const height: u32 = @intCast((((box.y_max + 63) & ~@as(c_long, 63)) - bottom) >> 6);
        const side = zui.glyph_side;
        if (width == 0 or height == 0 or width >= side or height >= side) return null;
        FT_Outline_Translate(outline, -left, -bottom);
        const pixels = try gpa.alloc(u8, @as(usize, width) * height);
        errdefer gpa.free(pixels);
        @memset(pixels, 0);
        const target: Bitmap = .{
            .rows = height,
            .width = width,
            .pitch = @intCast(width),
            .buffer = pixels.ptr,
        };
        const params: Params = .{ .target = &target };
        if (FT_Outline_Render(r.library, outline, &params) != 0) return error.Unavailable;
        const top = -(bottom >> 6) - @as(c_long, @intCast(height));
        const origin = [2]f32{ @floatFromInt(left >> 6), @floatFromInt(top) };
        return .{ .origin = origin, .width = width, .height = height, .pixels = pixels };
    }
};

fn fixed(point: [2]f32) Vector {
    const x: c_long = @intFromFloat(@round(point[0] * 64));
    return .{ .x = x, .y = @intFromFloat(@round(-point[1] * 64)) };
}

const Shape = struct {
    points: std.ArrayList(Vector) = .empty,
    tags: std.ArrayList(u8) = .empty,
    ends: std.ArrayList(c_ushort) = .empty,
    closed: std.ArrayList(bool) = .empty,

    fn deinit(s: *Shape, gpa: Allocator) void {
        s.points.deinit(gpa);
        s.tags.deinit(gpa);
        s.ends.deinit(gpa);
        s.closed.deinit(gpa);
    }

    fn outline(s: *Shape) Outline {
        return .{
            .n_contours = @intCast(s.ends.items.len),
            .n_points = @intCast(s.points.items.len),
            .points = s.points.items.ptr,
            .tags = s.tags.items.ptr,
            .contours = s.ends.items.ptr,
            .flags = 0,
        };
    }

    fn start(s: *const Shape) usize {
        const ends = s.ends.items;
        return if (ends.len == 0) 0 else @as(usize, ends[ends.len - 1]) + 1;
    }

    fn finish(s: *Shape, gpa: Allocator, closed: bool) !void {
        const begin = s.start();
        const count = s.points.items.len;
        if (count < begin + 2) {
            s.points.shrinkRetainingCapacity(begin);
            s.tags.shrinkRetainingCapacity(begin);
            return;
        }
        if (count > std.math.maxInt(c_ushort)) return error.Unavailable;
        try s.ends.append(gpa, @intCast(count - 1));
        try s.closed.append(gpa, closed);
    }

    fn add(s: *Shape, gpa: Allocator, point: [2]f32, tag: u8) !void {
        if (!(@abs(point[0]) <= far and @abs(point[1]) <= far)) return error.Unavailable;
        try s.points.append(gpa, fixed(point));
        try s.tags.append(gpa, tag);
    }

    fn open(s: *Shape, gpa: Allocator, pen: [2]f32) !void {
        if (s.points.items.len == s.start()) try s.add(gpa, pen, on);
    }

    fn line(s: *Shape, gpa: Allocator, pen: *[2]f32, point: [2]f32) !void {
        try s.open(gpa, pen.*);
        pen.* = point;
        if (std.meta.eql(s.points.getLast(), fixed(point))) return;
        try s.add(gpa, point, on);
    }

    fn curve(s: *Shape, gpa: Allocator, pen: *[2]f32, knots: [3][2]f32) !void {
        try s.open(gpa, pen.*);
        try s.add(gpa, knots[0], cubic);
        try s.add(gpa, knots[1], cubic);
        try s.add(gpa, knots[2], on);
        pen.* = knots[2];
    }
};

fn trace(gpa: Allocator, commands: []const zui.Command, scale: [2]f32) !Shape {
    var shape: Shape = .{};
    errdefer shape.deinit(gpa);
    var pen: [2]f32 = .{ 0, 0 };
    var first = pen;
    for (commands) |command| switch (command) {
        .move => |p| {
            try shape.finish(gpa, false);
            pen = times(p, scale);
            first = pen;
        },
        .line => |p| try shape.line(gpa, &pen, times(p, scale)),
        .cubic => |c| try shape.curve(gpa, &pen, .{
            times(c[0], scale),
            times(c[1], scale),
            times(c[2], scale),
        }),
        .arc => |a| {
            const turn = 2 * std.math.pi;
            const span = if (a.clockwise) a.to - a.from else a.from - a.to;
            const size = if (span >= turn) turn else @mod(span, turn);
            const sweep = if (a.clockwise) size else -size;
            const begin = times(polar(a.center, a.radius, a.from), scale);
            if (shape.points.items.len == shape.start()) {
                pen = begin;
                first = begin;
            }
            try shape.line(gpa, &pen, begin);
            const parts = @ceil(@abs(sweep) / (std.math.pi / 2.0));
            const step = if (parts > 0) sweep / parts else 0;
            const k = a.radius * 4.0 / 3.0 * @tan(step / 4);
            var part: f32 = 0;
            while (part < parts) : (part += 1) {
                const from = a.from + step * part;
                const to = from + step;
                const head = polar(a.center, a.radius, from);
                const tail = polar(a.center, a.radius, to);
                try shape.curve(gpa, &pen, .{
                    times(.{ head[0] - k * @sin(from), head[1] + k * @cos(from) }, scale),
                    times(.{ tail[0] + k * @sin(to), tail[1] - k * @cos(to) }, scale),
                    times(tail, scale),
                });
            }
        },
        .close => {
            try shape.finish(gpa, true);
            pen = first;
        },
    };
    try shape.finish(gpa, false);
    return shape;
}

fn polar(center: [2]f32, radius: f32, angle: f32) [2]f32 {
    return .{ center[0] + radius * @cos(angle), center[1] + radius * @sin(angle) };
}

fn times(p: [2]f32, scale: [2]f32) [2]f32 {
    return .{ p[0] * scale[0], p[1] * scale[1] };
}

fn rendered(commands: []const zui.Command, rule: zui.Rule) !Mask {
    const raster = try Raster.open();
    defer raster.close();
    const path: zui.Path = .{ .commands = commands, .rule = rule };
    return (try raster.render(std.testing.allocator, path, .{ 1, 1 }, .fill)).?;
}

fn covered(commands: []const zui.Command, rule: zui.Rule, points: []const [2]f32) ![4]u8 {
    const mask = try rendered(commands, rule);
    defer std.testing.allocator.free(mask.pixels);
    var out: [4]u8 = @splat(0);
    for (points, 0..) |point, at| {
        const x: usize = @intFromFloat(point[0] - mask.origin[0]);
        const y: usize = @intFromFloat(point[1] - mask.origin[1]);
        out[at] = mask.pixels[y * mask.width + x];
    }
    return out;
}

fn square(left: f32, right: f32, turn: bool) [5]zui.Command {
    const a: zui.Command = .{ .line = .{ right, left } };
    const b: zui.Command = .{ .line = .{ left, right } };
    return .{
        .{ .move = .{ left, left } },
        if (turn) b else a,
        .{ .line = .{ right, right } },
        if (turn) a else b,
        .close,
    };
}

test "a concave path leaves its notch empty" {
    const shape = [_]zui.Command{
        .{ .move = .{ 0, 0 } },   .{ .line = .{ 40, 0 } },  .{ .line = .{ 40, 10 } },
        .{ .line = .{ 10, 10 } }, .{ .line = .{ 10, 40 } }, .{ .line = .{ 0, 40 } },
        .close,
    };
    const probes = [_][2]f32{ .{ 25.5, 25.5 }, .{ 5.5, 25.5 }, .{ 25.5, 5.5 } };
    const got = try covered(&shape, .nonzero, &probes);
    try std.testing.expectEqualSlices(u8, &.{ 0, 255, 255 }, got[0..3]);
}

test "a reversed hole stays empty and the fill rules differ on a hole of the same direction" {
    const probes = [_][2]f32{ .{ 20.5, 20.5 }, .{ 5.5, 5.5 } };
    const reversed = square(0, 40, false) ++ square(10, 30, true);
    const same = square(0, 40, false) ++ square(10, 30, false);
    const cases = .{
        .{ &reversed, .nonzero, 0 },
        .{ &same, .nonzero, 255 },
        .{ &same, .even_odd, 0 },
    };
    inline for (cases) |case| {
        const got = try covered(case[0], case[1], &probes);
        try std.testing.expectEqualSlices(u8, &.{ case[2], 255 }, got[0..2]);
    }
}

test "a circle made of one arc is full at its center and empty at its corners" {
    const circle = [_]zui.Command{
        .{ .arc = .{ .center = .{ 25, 25 }, .radius = 20, .from = 0, .to = 7, .clockwise = true } },
        .close,
    };
    const probes = [_][2]f32{ .{ 25.5, 25.5 }, .{ 8.5, 8.5 }, .{ 42.5, 42.5 } };
    const got = try covered(&circle, .nonzero, &probes);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0 }, got[0..3]);
}
