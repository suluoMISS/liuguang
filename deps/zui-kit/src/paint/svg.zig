// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Image = struct {
    width: u32,
    height: u32,
    rgba: []u8,
};

pub const Error = error{
    InvalidSvg,
} || Allocator.Error;

pub const FillRule = enum { nonzero, evenodd };

pub const Color = [4]u8;

pub const Subpath = struct {
    points: []const [2]f32,
    closed: bool,
};

pub const Shape = struct {
    subpaths: []const Subpath,
    fill: ?Color = .{ 0, 0, 0, 255 },
    stroke: ?Color = null,
    stroke_width: f32 = 1,
    opacity: f32 = 1,
    fill_opacity: f32 = 1,
    stroke_opacity: f32 = 1,
    fill_rule: FillRule = .nonzero,
};

pub const SvgDoc = struct {
    view_box: [4]f32 = .{ 0, 0, 24, 24 },
    width: f32 = 24,
    height: f32 = 24,
    shapes: []const Shape = &.{},
};

const PaintState = struct {
    fill: ?Color = .{ 0, 0, 0, 255 },
    stroke: ?Color = null,
    stroke_width: f32 = 1,
    opacity: f32 = 1,
    fill_opacity: f32 = 1,
    stroke_opacity: f32 = 1,
    fill_rule: FillRule = .nonzero,
};

const Attr = struct {
    name: []const u8,
    value: []const u8,
};

fn trimWs(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

fn parseFloatPrefix(s: []const u8) ?f32 {
    const t = trimWs(s);
    if (t.len == 0) return null;
    var end: usize = 0;
    if (t[end] == '+' or t[end] == '-') end += 1;
    var has_digit = false;
    while (end < t.len and std.ascii.isDigit(t[end])) : (end += 1) has_digit = true;
    if (end < t.len and t[end] == '.') {
        end += 1;
        while (end < t.len and std.ascii.isDigit(t[end])) : (end += 1) has_digit = true;
    }
    if (!has_digit) return null;
    if (end < t.len and (t[end] == 'e' or t[end] == 'E')) {
        var exp = end + 1;
        if (exp < t.len and (t[exp] == '+' or t[exp] == '-')) exp += 1;
        const start_d = exp;
        while (exp < t.len and std.ascii.isDigit(t[exp])) : (exp += 1) {}
        if (exp > start_d) end = exp;
    }
    return std.fmt.parseFloat(f32, t[0..end]) catch null;
}

fn hexNibble(ch: u8) ?u8 {
    return switch (ch) {
        '0'...'9' => ch - '0',
        'a'...'f' => ch - 'a' + 10,
        'A'...'F' => ch - 'A' + 10,
        else => null,
    };
}

fn hexByte(a: u8, b: u8) ?u8 {
    const hi = hexNibble(a) orelse return null;
    const lo = hexNibble(b) orelse return null;
    return (hi << 4) | lo;
}

fn parseColorChannel(raw: []const u8) ?u8 {
    const s = trimWs(raw);
    if (s.len == 0) return null;
    if (s[s.len - 1] == '%') {
        const pct = parseFloatPrefix(s[0 .. s.len - 1]) orelse return null;
        return @intFromFloat(std.math.clamp(pct * 2.55 + 0.5, 0, 255));
    }
    const v = parseFloatPrefix(s) orelse return null;
    return @intFromFloat(std.math.clamp(v + 0.5, 0, 255));
}

fn parseColor(raw: []const u8) ?(?Color) {
    const s = trimWs(raw);
    if (s.len == 0) return null;
    if (std.ascii.eqlIgnoreCase(s, "none")) return @as(?Color, null);
    if (std.ascii.eqlIgnoreCase(s, "transparent")) return Color{ 0, 0, 0, 0 };
    if (std.ascii.eqlIgnoreCase(s, "currentColor")) return Color{ 0, 0, 0, 255 };
    if (s[0] == '#') {
        const hex = s[1..];
        if (hex.len == 3 or hex.len == 4) {
            const r = hexNibble(hex[0]) orelse return null;
            const g = hexNibble(hex[1]) orelse return null;
            const b = hexNibble(hex[2]) orelse return null;
            const a: u8 = if (hex.len == 4) (hexNibble(hex[3]) orelse return null) else 0xf;
            return Color{ r * 17, g * 17, b * 17, a * 17 };
        }
        if (hex.len == 6 or hex.len == 8) {
            const r = hexByte(hex[0], hex[1]) orelse return null;
            const g = hexByte(hex[2], hex[3]) orelse return null;
            const b = hexByte(hex[4], hex[5]) orelse return null;
            const a: u8 = if (hex.len == 8) (hexByte(hex[6], hex[7]) orelse return null) else 255;
            return Color{ r, g, b, a };
        }
        return null;
    }
    if (s.len > 4 and (std.ascii.startsWithIgnoreCase(s, "rgb(") or
        std.ascii.startsWithIgnoreCase(s, "rgba(")))
    {
        const open = std.mem.indexOfScalar(u8, s, '(') orelse return null;
        const close = std.mem.lastIndexOfScalar(u8, s, ')') orelse return null;
        if (close <= open) return null;
        var parts = std.mem.tokenizeAny(u8, s[open + 1 .. close], ", /");
        const r = parseColorChannel(parts.next() orelse return null) orelse return null;
        const g = parseColorChannel(parts.next() orelse return null) orelse return null;
        const b = parseColorChannel(parts.next() orelse return null) orelse return null;
        var a: u8 = 255;
        if (parts.next()) |alpha_str| {
            const af = parseFloatPrefix(alpha_str) orelse 1;
            const norm = if (std.mem.endsWith(u8, trimWs(alpha_str), "%")) af / 100 else af;
            a = @intFromFloat(std.math.clamp(norm * 255 + 0.5, 0, 255));
        }
        return Color{ r, g, b, a };
    }
    const Named = struct { []const u8, Color };
    const table = [_]Named{
        .{ "black", .{ 0, 0, 0, 255 } },
        .{ "white", .{ 255, 255, 255, 255 } },
        .{ "red", .{ 255, 0, 0, 255 } },
        .{ "green", .{ 0, 128, 0, 255 } },
        .{ "lime", .{ 0, 255, 0, 255 } },
        .{ "blue", .{ 0, 0, 255, 255 } },
        .{ "yellow", .{ 255, 255, 0, 255 } },
        .{ "cyan", .{ 0, 255, 255, 255 } },
        .{ "aqua", .{ 0, 255, 255, 255 } },
        .{ "magenta", .{ 255, 0, 255, 255 } },
        .{ "fuchsia", .{ 255, 0, 255, 255 } },
        .{ "gray", .{ 128, 128, 128, 255 } },
        .{ "grey", .{ 128, 128, 128, 255 } },
        .{ "silver", .{ 192, 192, 192, 255 } },
        .{ "orange", .{ 255, 165, 0, 255 } },
        .{ "purple", .{ 128, 0, 128, 255 } },
        .{ "pink", .{ 255, 192, 203, 255 } },
        .{ "navy", .{ 0, 0, 128, 255 } },
        .{ "teal", .{ 0, 128, 128, 255 } },
        .{ "maroon", .{ 128, 0, 0, 255 } },
        .{ "olive", .{ 128, 128, 0, 255 } },
    };
    for (table) |entry| {
        if (std.ascii.eqlIgnoreCase(s, entry[0])) return entry[1];
    }
    return null;
}

fn applyStyleProp(st: *PaintState, name: []const u8, val: []const u8) void {
    if (std.mem.eql(u8, name, "fill")) {
        if (parseColor(val)) |c| st.fill = c;
    } else if (std.mem.eql(u8, name, "stroke")) {
        if (parseColor(val)) |c| st.stroke = c;
    } else if (std.mem.eql(u8, name, "stroke-width")) {
        if (parseFloatPrefix(val)) |w| st.stroke_width = @max(0, w);
    } else if (std.mem.eql(u8, name, "opacity")) {
        if (parseFloatPrefix(val)) |o| st.opacity *= std.math.clamp(o, 0, 1);
    } else if (std.mem.eql(u8, name, "fill-opacity")) {
        if (parseFloatPrefix(val)) |o| st.fill_opacity *= std.math.clamp(o, 0, 1);
    } else if (std.mem.eql(u8, name, "stroke-opacity")) {
        if (parseFloatPrefix(val)) |o| st.stroke_opacity *= std.math.clamp(o, 0, 1);
    } else if (std.mem.eql(u8, name, "fill-rule")) {
        const t = trimWs(val);
        if (std.ascii.eqlIgnoreCase(t, "evenodd")) {
            st.fill_rule = .evenodd;
        } else if (std.ascii.eqlIgnoreCase(t, "nonzero")) {
            st.fill_rule = .nonzero;
        }
    }
}

fn applyStyleAttr(st: *PaintState, attrs: []const Attr) void {
    for (attrs) |a| {
        if (std.mem.eql(u8, a.name, "style")) {
            var decls = std.mem.tokenizeScalar(u8, a.value, ';');
            while (decls.next()) |decl| {
                const colon = std.mem.indexOfScalar(u8, decl, ':') orelse continue;
                applyStyleProp(st, trimWs(decl[0..colon]), trimWs(decl[colon + 1 ..]));
            }
        } else {
            applyStyleProp(st, a.name, a.value);
        }
    }
}

fn findAttr(attrs: []const Attr, name: []const u8) ?[]const u8 {
    for (attrs) |a| if (std.mem.eql(u8, a.name, name)) return a.value;
    return null;
}

const NumReader = struct {
    src: []const u8,
    pos: usize = 0,

    fn skipSep(r: *NumReader) void {
        while (r.pos < r.src.len) {
            const ch = r.src[r.pos];
            if (ch == ' ' or ch == '\t' or ch == '\r' or ch == '\n' or ch == ',') {
                r.pos += 1;
            } else break;
        }
    }

    fn peek(r: *NumReader) ?u8 {
        r.skipSep();
        return if (r.pos < r.src.len) r.src[r.pos] else null;
    }

    fn nextFlag(r: *NumReader) ?bool {
        r.skipSep();
        if (r.pos >= r.src.len) return null;
        const ch = r.src[r.pos];
        if (ch == '0' or ch == '1') {
            r.pos += 1;
            return ch == '1';
        }
        return null;
    }

    fn nextFloat(r: *NumReader) ?f32 {
        r.skipSep();
        if (r.pos >= r.src.len) return null;
        const start = r.pos;
        var i = start;
        if (r.src[i] == '+' or r.src[i] == '-') i += 1;
        var has_digit = false;
        while (i < r.src.len and std.ascii.isDigit(r.src[i])) : (i += 1) has_digit = true;
        if (i < r.src.len and r.src[i] == '.') {
            i += 1;
            while (i < r.src.len and std.ascii.isDigit(r.src[i])) : (i += 1) has_digit = true;
        }
        if (!has_digit) return null;
        if (i < r.src.len and (r.src[i] == 'e' or r.src[i] == 'E')) {
            var exp = i + 1;
            if (exp < r.src.len and (r.src[exp] == '+' or r.src[exp] == '-')) exp += 1;
            const d0 = exp;
            while (exp < r.src.len and std.ascii.isDigit(r.src[exp])) : (exp += 1) {}
            if (exp > d0) i = exp;
        }
        const val = std.fmt.parseFloat(f32, r.src[start..i]) catch return null;
        r.pos = i;
        return val;
    }
};

fn flattenCubic(
    arena: Allocator,
    pts: *std.ArrayList([2]f32),
    p0: [2]f32,
    p1: [2]f32,
    p2: [2]f32,
    p3: [2]f32,
) Allocator.Error!void {
    const steps: usize = 16;
    for (1..steps + 1) |i| {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
        const u = 1 - t;
        const b0 = u * u * u;
        const b1 = 3 * u * u * t;
        const b2 = 3 * u * t * t;
        const b3 = t * t * t;
        try pts.append(arena, .{
            b0 * p0[0] + b1 * p1[0] + b2 * p2[0] + b3 * p3[0],
            b0 * p0[1] + b1 * p1[1] + b2 * p2[1] + b3 * p3[1],
        });
    }
}

fn flattenQuad(
    arena: Allocator,
    pts: *std.ArrayList([2]f32),
    p0: [2]f32,
    p1: [2]f32,
    p2: [2]f32,
) Allocator.Error!void {
    const steps: usize = 12;
    for (1..steps + 1) |i| {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
        const u = 1 - t;
        try pts.append(arena, .{
            u * u * p0[0] + 2 * u * t * p1[0] + t * t * p2[0],
            u * u * p0[1] + 2 * u * t * p1[1] + t * t * p2[1],
        });
    }
}

fn vecAngle(ux: f64, uy: f64, vx: f64, vy: f64) f64 {
    const dot = ux * vx + uy * vy;
    const len = @sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy));
    if (!(len > 0)) return 0;
    const c = std.math.clamp(dot / len, -1.0, 1.0);
    const ang = std.math.acos(c);
    return if (ux * vy - uy * vx < 0) -ang else ang;
}

fn flattenArc(
    arena: Allocator,
    pts: *std.ArrayList([2]f32),
    from: [2]f32,
    rx_in: f32,
    ry_in: f32,
    rot_deg: f32,
    large_arc: bool,
    sweep: bool,
    to: [2]f32,
) Allocator.Error!void {
    if (from[0] == to[0] and from[1] == to[1]) return;
    var rx: f64 = @abs(@as(f64, rx_in));
    var ry: f64 = @abs(@as(f64, ry_in));
    if (rx < 1e-6 or ry < 1e-6) {
        try pts.append(arena, to);
        return;
    }
    const phi = @as(f64, rot_deg) * (std.math.pi / 180.0);
    const cos_p = @cos(phi);
    const sin_p = @sin(phi);
    const dx2 = (@as(f64, from[0]) - @as(f64, to[0])) * 0.5;
    const dy2 = (@as(f64, from[1]) - @as(f64, to[1])) * 0.5;
    const x1p = cos_p * dx2 + sin_p * dy2;
    const y1p = -sin_p * dx2 + cos_p * dy2;
    const lam = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry);
    if (lam > 1.0) {
        const s = @sqrt(lam);
        rx *= s;
        ry *= s;
    }
    const rx2 = rx * rx;
    const ry2 = ry * ry;
    const x1p2 = x1p * x1p;
    const y1p2 = y1p * y1p;
    const denom = rx2 * y1p2 + ry2 * x1p2;
    const num = @max(0.0, rx2 * ry2 - denom);
    const factor = if (denom > 1e-12) @sqrt(num / denom) else 0.0;
    const sign: f64 = if (large_arc == sweep) -1.0 else 1.0;
    const cxp = sign * factor * (rx * y1p / ry);
    const cyp = sign * factor * (-ry * x1p / rx);
    const cx = cos_p * cxp - sin_p * cyp + (@as(f64, from[0]) + @as(f64, to[0])) * 0.5;
    const cy = sin_p * cxp + cos_p * cyp + (@as(f64, from[1]) + @as(f64, to[1])) * 0.5;
    const ux = (x1p - cxp) / rx;
    const uy = (y1p - cyp) / ry;
    const vx = (-x1p - cxp) / rx;
    const vy = (-y1p - cyp) / ry;
    const theta1 = vecAngle(1.0, 0.0, ux, uy);
    var dtheta = vecAngle(ux, uy, vx, vy);
    if (!sweep and dtheta > 0) dtheta -= 2.0 * std.math.pi;
    if (sweep and dtheta < 0) dtheta += 2.0 * std.math.pi;
    const raw_segs: usize = @intFromFloat(@ceil(@abs(dtheta) / (std.math.pi / 12.0)));
    const segs: usize = @max(4, raw_segs);
    for (1..segs + 1) |i| {
        const t = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(segs));
        const ang = theta1 + dtheta * t;
        const ca = @cos(ang);
        const sa = @sin(ang);
        const px = cx + cos_p * rx * ca - sin_p * ry * sa;
        const py = cy + sin_p * rx * ca + cos_p * ry * sa;
        try pts.append(arena, .{ @floatCast(px), @floatCast(py) });
    }
}

fn parsePathData(arena: Allocator, d: []const u8) Allocator.Error![]const Subpath {
    var subs: std.ArrayList(Subpath) = .empty;
    var pts: std.ArrayList([2]f32) = .empty;
    var r: NumReader = .{ .src = d };
    var cmd: u8 = 0;
    var prev_cmd: u8 = 0;
    var cur: [2]f32 = .{ 0, 0 };
    var start: [2]f32 = .{ 0, 0 };
    var last_ctrl: [2]f32 = .{ 0, 0 };

    while (r.peek()) |ch| {
        if (std.ascii.isAlphabetic(ch)) {
            cmd = ch;
            r.pos += 1;
        } else if (cmd == 0) {
            break;
        }
        switch (cmd) {
            'M', 'm' => {
                if (pts.items.len > 0) {
                    try subs.append(arena, .{
                        .points = try pts.toOwnedSlice(arena),
                        .closed = false,
                    });
                }
                const x = r.nextFloat() orelse break;
                const y = r.nextFloat() orelse break;
                cur = if (cmd == 'm') .{ cur[0] + x, cur[1] + y } else .{ x, y };
                start = cur;
                try pts.append(arena, cur);
                prev_cmd = cmd;
                cmd = if (cmd == 'm') 'l' else 'L';
            },
            'L', 'l' => {
                const x = r.nextFloat() orelse break;
                const y = r.nextFloat() orelse break;
                cur = if (cmd == 'l') .{ cur[0] + x, cur[1] + y } else .{ x, y };
                if (pts.items.len == 0) try pts.append(arena, start);
                try pts.append(arena, cur);
                prev_cmd = cmd;
            },
            'H', 'h' => {
                const x = r.nextFloat() orelse break;
                cur[0] = if (cmd == 'h') cur[0] + x else x;
                if (pts.items.len == 0) try pts.append(arena, start);
                try pts.append(arena, cur);
                prev_cmd = cmd;
            },
            'V', 'v' => {
                const y = r.nextFloat() orelse break;
                cur[1] = if (cmd == 'v') cur[1] + y else y;
                if (pts.items.len == 0) try pts.append(arena, start);
                try pts.append(arena, cur);
                prev_cmd = cmd;
            },
            'C', 'c' => {
                const x1 = r.nextFloat() orelse break;
                const y1 = r.nextFloat() orelse break;
                const x2 = r.nextFloat() orelse break;
                const y2 = r.nextFloat() orelse break;
                const x = r.nextFloat() orelse break;
                const y = r.nextFloat() orelse break;
                const p1: [2]f32 = if (cmd == 'c') .{ cur[0] + x1, cur[1] + y1 } else .{ x1, y1 };
                const p2: [2]f32 = if (cmd == 'c') .{ cur[0] + x2, cur[1] + y2 } else .{ x2, y2 };
                const p3: [2]f32 = if (cmd == 'c') .{ cur[0] + x, cur[1] + y } else .{ x, y };
                if (pts.items.len == 0) try pts.append(arena, cur);
                try flattenCubic(arena, &pts, cur, p1, p2, p3);
                last_ctrl = p2;
                cur = p3;
                prev_cmd = cmd;
            },
            'S', 's' => {
                const x2 = r.nextFloat() orelse break;
                const y2 = r.nextFloat() orelse break;
                const x = r.nextFloat() orelse break;
                const y = r.nextFloat() orelse break;
                const reflect = prev_cmd == 'C' or prev_cmd == 'c' or
                    prev_cmd == 'S' or prev_cmd == 's';
                const p1: [2]f32 = if (reflect)
                    .{ 2 * cur[0] - last_ctrl[0], 2 * cur[1] - last_ctrl[1] }
                else
                    cur;
                const p2: [2]f32 = if (cmd == 's') .{ cur[0] + x2, cur[1] + y2 } else .{ x2, y2 };
                const p3: [2]f32 = if (cmd == 's') .{ cur[0] + x, cur[1] + y } else .{ x, y };
                if (pts.items.len == 0) try pts.append(arena, cur);
                try flattenCubic(arena, &pts, cur, p1, p2, p3);
                last_ctrl = p2;
                cur = p3;
                prev_cmd = cmd;
            },
            'Q', 'q' => {
                const x1 = r.nextFloat() orelse break;
                const y1 = r.nextFloat() orelse break;
                const x = r.nextFloat() orelse break;
                const y = r.nextFloat() orelse break;
                const p1: [2]f32 = if (cmd == 'q') .{ cur[0] + x1, cur[1] + y1 } else .{ x1, y1 };
                const p2: [2]f32 = if (cmd == 'q') .{ cur[0] + x, cur[1] + y } else .{ x, y };
                if (pts.items.len == 0) try pts.append(arena, cur);
                try flattenQuad(arena, &pts, cur, p1, p2);
                last_ctrl = p1;
                cur = p2;
                prev_cmd = cmd;
            },
            'T', 't' => {
                const x = r.nextFloat() orelse break;
                const y = r.nextFloat() orelse break;
                const reflect = prev_cmd == 'Q' or prev_cmd == 'q' or
                    prev_cmd == 'T' or prev_cmd == 't';
                const p1: [2]f32 = if (reflect)
                    .{ 2 * cur[0] - last_ctrl[0], 2 * cur[1] - last_ctrl[1] }
                else
                    cur;
                const p2: [2]f32 = if (cmd == 't') .{ cur[0] + x, cur[1] + y } else .{ x, y };
                if (pts.items.len == 0) try pts.append(arena, cur);
                try flattenQuad(arena, &pts, cur, p1, p2);
                last_ctrl = p1;
                cur = p2;
                prev_cmd = cmd;
            },
            'A', 'a' => {
                const rx = r.nextFloat() orelse break;
                const ry = r.nextFloat() orelse break;
                const rot = r.nextFloat() orelse break;
                const large = r.nextFlag() orelse break;
                const sweep = r.nextFlag() orelse break;
                const x = r.nextFloat() orelse break;
                const y = r.nextFloat() orelse break;
                const to: [2]f32 = if (cmd == 'a') .{ cur[0] + x, cur[1] + y } else .{ x, y };
                if (pts.items.len == 0) try pts.append(arena, cur);
                try flattenArc(arena, &pts, cur, rx, ry, rot, large, sweep, to);
                cur = to;
                prev_cmd = cmd;
            },
            'Z', 'z' => {
                if (pts.items.len > 0) {
                    try subs.append(arena, .{
                        .points = try pts.toOwnedSlice(arena),
                        .closed = true,
                    });
                }
                cur = start;
                prev_cmd = cmd;
                cmd = 0;
            },
            else => break,
        }
    }
    if (pts.items.len > 0) {
        try subs.append(arena, .{
            .points = try pts.toOwnedSlice(arena),
            .closed = false,
        });
    }
    return subs.toOwnedSlice(arena);
}

fn ellipseSubpath(arena: Allocator, cx: f32, cy: f32, rx: f32, ry: f32) Allocator.Error!Subpath {
    const segs: usize = 36;
    const pts = try arena.alloc([2]f32, segs);
    for (0..segs) |i| {
        const step = 2.0 * std.math.pi / @as(f32, @floatFromInt(segs));
        const ang = @as(f32, @floatFromInt(i)) * step;
        pts[i] = .{ cx + rx * @cos(ang), cy + ry * @sin(ang) };
    }
    return .{ .points = pts, .closed = true };
}

fn rectSubpath(
    arena: Allocator,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    rx_in: f32,
    ry_in: f32,
) Allocator.Error!Subpath {
    const rx = @min(@max(0, rx_in), w * 0.5);
    const ry = @min(@max(0, ry_in), h * 0.5);
    if (rx <= 0.001 or ry <= 0.001) {
        const pts = try arena.alloc([2]f32, 4);
        pts[0] = .{ x, y };
        pts[1] = .{ x + w, y };
        pts[2] = .{ x + w, y + h };
        pts[3] = .{ x, y + h };
        return .{ .points = pts, .closed = true };
    }
    var pts: std.ArrayList([2]f32) = .empty;
    const corner_steps: usize = 6;
    const centers = [4][2]f32{
        .{ x + w - rx, y + ry },
        .{ x + w - rx, y + h - ry },
        .{ x + rx, y + h - ry },
        .{ x + rx, y + ry },
    };
    const starts = [4]f32{ -std.math.pi * 0.5, 0, std.math.pi * 0.5, std.math.pi };
    for (0..4) |c| {
        for (0..corner_steps + 1) |k| {
            const frac = @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(corner_steps));
            const ang = starts[c] + frac * (std.math.pi * 0.5);
            try pts.append(arena, .{
                centers[c][0] + rx * @cos(ang),
                centers[c][1] + ry * @sin(ang),
            });
        }
    }
    return .{ .points = try pts.toOwnedSlice(arena), .closed = true };
}

fn parsePointsAttr(arena: Allocator, val: []const u8, closed: bool) Allocator.Error!Subpath {
    var pts: std.ArrayList([2]f32) = .empty;
    var r: NumReader = .{ .src = val };
    while (r.nextFloat()) |x| {
        const y = r.nextFloat() orelse break;
        try pts.append(arena, .{ x, y });
    }
    return .{ .points = try pts.toOwnedSlice(arena), .closed = closed };
}

fn parseAttrs(arena: Allocator, body: []const u8) Allocator.Error![]const Attr {
    var out: std.ArrayList(Attr) = .empty;
    var i: usize = 0;
    while (i < body.len) {
        while (i < body.len and (body[i] == ' ' or body[i] == '\t' or
            body[i] == '\r' or body[i] == '\n' or body[i] == '/')) : (i += 1)
        {}
        if (i >= body.len) break;
        const name_start = i;
        while (i < body.len and body[i] != '=' and body[i] != ' ' and
            body[i] != '\t' and body[i] != '\r' and body[i] != '\n' and body[i] != '/') : (i += 1)
        {}
        const name = body[name_start..i];
        while (i < body.len and (body[i] == ' ' or body[i] == '\t' or
            body[i] == '\r' or body[i] == '\n')) : (i += 1)
        {}
        if (i >= body.len or body[i] != '=') continue;
        i += 1;
        while (i < body.len and (body[i] == ' ' or body[i] == '\t' or
            body[i] == '\r' or body[i] == '\n')) : (i += 1)
        {}
        if (i >= body.len) break;
        const quote = body[i];
        if (quote != '"' and quote != '\'') continue;
        i += 1;
        const val_start = i;
        while (i < body.len and body[i] != quote) : (i += 1) {}
        const val = body[val_start..i];
        if (i < body.len) i += 1;
        try out.append(arena, .{ .name = name, .value = val });
    }
    return out.toOwnedSlice(arena);
}

pub fn parseSvg(arena: Allocator, bytes: []const u8) Error!SvgDoc {
    var doc: SvgDoc = .{};
    var saw_svg = false;
    var has_vb = false;
    var has_w = false;
    var has_h = false;
    var shapes: std.ArrayList(Shape) = .empty;
    var stack: [32]PaintState = undefined;
    stack[0] = .{};
    var depth: usize = 1;

    var i: usize = 0;
    while (i < bytes.len) {
        const lt = std.mem.indexOfScalarPos(u8, bytes, i, '<') orelse break;
        i = lt + 1;
        if (i >= bytes.len) break;
        if (bytes[i] == '!') {
            if (std.mem.startsWith(u8, bytes[i..], "!--")) {
                const end = std.mem.indexOfPos(u8, bytes, i + 3, "-->") orelse break;
                i = end + 3;
                continue;
            }
            const end = std.mem.indexOfScalarPos(u8, bytes, i, '>') orelse break;
            i = end + 1;
            continue;
        }
        if (bytes[i] == '?') {
            const end = std.mem.indexOfPos(u8, bytes, i + 1, "?>") orelse break;
            i = end + 2;
            continue;
        }
        const gt = std.mem.indexOfScalarPos(u8, bytes, i, '>') orelse break;
        const raw_tag = trimWs(bytes[i..gt]);
        i = gt + 1;
        if (raw_tag.len == 0) continue;
        if (raw_tag[0] == '/') {
            const close_name = trimWs(raw_tag[1..]);
            if ((std.mem.eql(u8, close_name, "g") or std.mem.eql(u8, close_name, "svg")) and
                depth > 1)
            {
                depth -= 1;
            }
            continue;
        }
        const self_close = raw_tag[raw_tag.len - 1] == '/';
        const tag_body = if (self_close) raw_tag[0 .. raw_tag.len - 1] else raw_tag;
        var name_end: usize = 0;
        while (name_end < tag_body.len and tag_body[name_end] != ' ' and
            tag_body[name_end] != '\t' and tag_body[name_end] != '\r' and
            tag_body[name_end] != '\n') : (name_end += 1)
        {}
        const tag = tag_body[0..name_end];
        const attrs = try parseAttrs(arena, tag_body[name_end..]);
        var st = stack[depth - 1];
        applyStyleAttr(&st, attrs);

        if (std.mem.eql(u8, tag, "svg")) {
            saw_svg = true;
            if (findAttr(attrs, "viewBox")) |vb| {
                var r: NumReader = .{ .src = vb };
                if (r.nextFloat()) |vx| if (r.nextFloat()) |vy| if (r.nextFloat()) |vw| {
                    if (r.nextFloat()) |vh| if (vw > 0 and vh > 0) {
                        doc.view_box = .{ vx, vy, vw, vh };
                        has_vb = true;
                    };
                };
            }
            if (findAttr(attrs, "width")) |ws| if (parseFloatPrefix(ws)) |w| if (w > 0) {
                doc.width = w;
                has_w = true;
            };
            if (findAttr(attrs, "height")) |hs| if (parseFloatPrefix(hs)) |h| if (h > 0) {
                doc.height = h;
                has_h = true;
            };
            if (!self_close and depth < stack.len) {
                stack[depth] = st;
                depth += 1;
            }
        } else if (std.mem.eql(u8, tag, "g")) {
            if (!self_close and depth < stack.len) {
                stack[depth] = st;
                depth += 1;
            }
        } else if (std.mem.eql(u8, tag, "path")) {
            if (findAttr(attrs, "d")) |d| {
                const subs = try parsePathData(arena, d);
                if (subs.len > 0) try shapes.append(arena, shapeFrom(subs, st));
            }
        } else if (std.mem.eql(u8, tag, "rect")) {
            const x = if (findAttr(attrs, "x")) |v| parseFloatPrefix(v) orelse 0 else 0;
            const y = if (findAttr(attrs, "y")) |v| parseFloatPrefix(v) orelse 0 else 0;
            const w = if (findAttr(attrs, "width")) |v| parseFloatPrefix(v) orelse 0 else 0;
            const h = if (findAttr(attrs, "height")) |v| parseFloatPrefix(v) orelse 0 else 0;
            const rx_opt = if (findAttr(attrs, "rx")) |v| parseFloatPrefix(v) else null;
            const ry_opt = if (findAttr(attrs, "ry")) |v| parseFloatPrefix(v) else null;
            const rx = rx_opt orelse (ry_opt orelse 0);
            const ry = ry_opt orelse (rx_opt orelse 0);
            if (w > 0 and h > 0) {
                const sub = try arena.alloc(Subpath, 1);
                sub[0] = try rectSubpath(arena, x, y, w, h, rx, ry);
                try shapes.append(arena, shapeFrom(sub, st));
            }
        } else if (std.mem.eql(u8, tag, "circle")) {
            const cx = if (findAttr(attrs, "cx")) |v| parseFloatPrefix(v) orelse 0 else 0;
            const cy = if (findAttr(attrs, "cy")) |v| parseFloatPrefix(v) orelse 0 else 0;
            const rad = if (findAttr(attrs, "r")) |v| parseFloatPrefix(v) orelse 0 else 0;
            if (rad > 0) {
                const sub = try arena.alloc(Subpath, 1);
                sub[0] = try ellipseSubpath(arena, cx, cy, rad, rad);
                try shapes.append(arena, shapeFrom(sub, st));
            }
        } else if (std.mem.eql(u8, tag, "ellipse")) {
            const cx = if (findAttr(attrs, "cx")) |v| parseFloatPrefix(v) orelse 0 else 0;
            const cy = if (findAttr(attrs, "cy")) |v| parseFloatPrefix(v) orelse 0 else 0;
            const rx = if (findAttr(attrs, "rx")) |v| parseFloatPrefix(v) orelse 0 else 0;
            const ry = if (findAttr(attrs, "ry")) |v| parseFloatPrefix(v) orelse 0 else 0;
            if (rx > 0 and ry > 0) {
                const sub = try arena.alloc(Subpath, 1);
                sub[0] = try ellipseSubpath(arena, cx, cy, rx, ry);
                try shapes.append(arena, shapeFrom(sub, st));
            }
        } else if (std.mem.eql(u8, tag, "line")) {
            const x1 = if (findAttr(attrs, "x1")) |v| parseFloatPrefix(v) orelse 0 else 0;
            const y1 = if (findAttr(attrs, "y1")) |v| parseFloatPrefix(v) orelse 0 else 0;
            const x2 = if (findAttr(attrs, "x2")) |v| parseFloatPrefix(v) orelse 0 else 0;
            const y2 = if (findAttr(attrs, "y2")) |v| parseFloatPrefix(v) orelse 0 else 0;
            const pts = try arena.alloc([2]f32, 2);
            pts[0] = .{ x1, y1 };
            pts[1] = .{ x2, y2 };
            const sub = try arena.alloc(Subpath, 1);
            sub[0] = .{ .points = pts, .closed = false };
            var line_st = st;
            line_st.fill = null;
            try shapes.append(arena, shapeFrom(sub, line_st));
        } else if (std.mem.eql(u8, tag, "polyline") or std.mem.eql(u8, tag, "polygon")) {
            if (findAttr(attrs, "points")) |p_str| {
                const closed = std.mem.eql(u8, tag, "polygon");
                const sp = try parsePointsAttr(arena, p_str, closed);
                if (sp.points.len >= 2) {
                    const sub = try arena.alloc(Subpath, 1);
                    sub[0] = sp;
                    try shapes.append(arena, shapeFrom(sub, st));
                }
            }
        }
    }
    if (!saw_svg) return error.InvalidSvg;
    if (has_vb and !has_w) doc.width = doc.view_box[2];
    if (has_vb and !has_h) doc.height = doc.view_box[3];
    if (!has_vb and (has_w or has_h)) {
        doc.view_box = .{ 0, 0, doc.width, doc.height };
    }
    doc.shapes = try shapes.toOwnedSlice(arena);
    return doc;
}

fn shapeFrom(subs: []const Subpath, st: PaintState) Shape {
    return .{
        .subpaths = subs,
        .fill = st.fill,
        .stroke = st.stroke,
        .stroke_width = st.stroke_width,
        .opacity = st.opacity,
        .fill_opacity = st.fill_opacity,
        .stroke_opacity = st.stroke_opacity,
        .fill_rule = st.fill_rule,
    };
}

const Edge = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    dir: i8,
};

const Crossing = struct {
    x: f32,
    dir: i8,

    fn lessThan(_: void, a: Crossing, b: Crossing) bool {
        return a.x < b.x;
    }
};

fn blendPixel(dst: *[4]u8, col: Color, cov: f32) void {
    const sa = (@as(f32, @floatFromInt(col[3])) / 255.0) * std.math.clamp(cov, 0, 1);
    if (sa <= 0.0005) return;
    const da = @as(f32, @floatFromInt(dst[3])) / 255.0;
    const out_a = sa + da * (1.0 - sa);
    if (out_a <= 0.0005) return;
    const inv = 1.0 - sa;
    inline for (0..3) |ch| {
        const sc = @as(f32, @floatFromInt(col[ch])) / 255.0;
        const dc = @as(f32, @floatFromInt(dst[ch])) / 255.0;
        const out_c = (sc * sa + dc * da * inv) / out_a;
        dst[ch] = @intFromFloat(std.math.clamp(out_c * 255.0 + 0.5, 0, 255));
    }
    dst[3] = @intFromFloat(std.math.clamp(out_a * 255.0 + 0.5, 0, 255));
}

fn scaleAlpha(col: Color, alpha_mul: f32) Color {
    const a = @as(f32, @floatFromInt(col[3])) * std.math.clamp(alpha_mul, 0, 1);
    return .{ col[0], col[1], col[2], @intFromFloat(std.math.clamp(a + 0.5, 0, 255)) };
}

fn segDistSq(px: f32, py: f32, ax: f32, ay: f32, bx: f32, by: f32) f32 {
    const dx = bx - ax;
    const dy = by - ay;
    const len_sq = dx * dx + dy * dy;
    const t: f32 = if (len_sq > 0)
        std.math.clamp(((px - ax) * dx + (py - ay) * dy) / len_sq, 0, 1)
    else
        0;
    const ex = px - (ax + dx * t);
    const ey = py - (ay + dy * t);
    return ex * ex + ey * ey;
}

pub fn rasterizeSvg(gpa: Allocator, doc: SvgDoc, req_w: u32, req_h: u32) Allocator.Error!Image {
    const raw_w: u32 = if (req_w > 0)
        req_w
    else
        @max(1, @as(u32, @intFromFloat(@ceil(@max(1, doc.width)))));
    const raw_h: u32 = if (req_h > 0)
        req_h
    else
        @max(1, @as(u32, @intFromFloat(@ceil(@max(1, doc.height)))));
    const w: u32 = @min(raw_w, 4096);
    const h: u32 = @min(raw_h, 4096);
    const rgba = try gpa.alloc(u8, @as(usize, w) * h * 4);
    errdefer gpa.free(rgba);
    @memset(rgba, 0);

    const vb_w = if (doc.view_box[2] > 0) doc.view_box[2] else 24;
    const vb_h = if (doc.view_box[3] > 0) doc.view_box[3] else 24;
    const scale = @min(@as(f32, @floatFromInt(w)) / vb_w, @as(f32, @floatFromInt(h)) / vb_h);
    const ox = (@as(f32, @floatFromInt(w)) - vb_w * scale) * 0.5 - doc.view_box[0] * scale;
    const oy = (@as(f32, @floatFromInt(h)) - vb_h * scale) * 0.5 - doc.view_box[1] * scale;

    var edges: std.ArrayList(Edge) = .empty;
    defer edges.deinit(gpa);
    var crossings: std.ArrayList(Crossing) = .empty;
    defer crossings.deinit(gpa);
    const row_cov = try gpa.alloc(f32, w);
    defer gpa.free(row_cov);
    var stroke_cov: []u8 = &.{};
    defer if (stroke_cov.len > 0) gpa.free(stroke_cov);

    for (doc.shapes) |shape| {
        if (shape.opacity <= 0.001) continue;
        if (shape.fill) |fill_c| {
            const col = scaleAlpha(fill_c, shape.opacity * shape.fill_opacity);
            if (col[3] > 0) {
                edges.clearRetainingCapacity();
                for (shape.subpaths) |sp| {
                    if (sp.points.len < 2) continue;
                    const n = sp.points.len;
                    for (0..n) |k| {
                        const next_k = if (k + 1 < n) k + 1 else 0;
                        if (next_k == 0 and !sp.closed and n < 3) continue;
                        const ax = sp.points[k][0] * scale + ox;
                        const ay = sp.points[k][1] * scale + oy;
                        const bx = sp.points[next_k][0] * scale + ox;
                        const by = sp.points[next_k][1] * scale + oy;
                        if (@abs(by - ay) < 1e-6) continue;
                        if (ay < by) {
                            try edges.append(gpa, .{
                                .x0 = ax,
                                .y0 = ay,
                                .x1 = bx,
                                .y1 = by,
                                .dir = 1,
                            });
                        } else {
                            try edges.append(gpa, .{
                                .x0 = bx,
                                .y0 = by,
                                .x1 = ax,
                                .y1 = ay,
                                .dir = -1,
                            });
                        }
                    }
                }
                if (edges.items.len > 0) {
                    var min_y: f32 = @floatFromInt(h);
                    var max_y: f32 = 0;
                    for (edges.items) |e| {
                        min_y = @min(min_y, e.y0);
                        max_y = @max(max_y, e.y1);
                    }
                    const y_start: usize = @intFromFloat(@max(0, @floor(min_y)));
                    const y_end: usize = @min(
                        @as(usize, h),
                        @as(usize, @intFromFloat(@max(0, @ceil(max_y)))),
                    );
                    for (y_start..y_end) |py| {
                        @memset(row_cov, 0);
                        const fy: f32 = @floatFromInt(py);
                        for ([_]f32{ 0.125, 0.375, 0.625, 0.875 }) |sub_y| {
                            const sy = fy + sub_y;
                            crossings.clearRetainingCapacity();
                            for (edges.items) |e| {
                                if (sy >= e.y0 and sy < e.y1) {
                                    const t = (sy - e.y0) / (e.y1 - e.y0);
                                    try crossings.append(gpa, .{
                                        .x = e.x0 + (e.x1 - e.x0) * t,
                                        .dir = e.dir,
                                    });
                                }
                            }
                            if (crossings.items.len < 2) continue;
                            std.mem.sort(Crossing, crossings.items, {}, Crossing.lessThan);
                            var winding: i32 = 0;
                            for (0..crossings.items.len - 1) |ci| {
                                winding += crossings.items[ci].dir;
                                const inside = if (shape.fill_rule == .evenodd)
                                    (@mod(winding, 2) != 0)
                                else
                                    (winding != 0);
                                if (!inside) continue;
                                const x0 = @max(0, crossings.items[ci].x);
                                const max_w: f32 = @floatFromInt(w);
                                const x1 = @min(max_w, crossings.items[ci + 1].x);
                                if (x1 <= x0) continue;
                                const px0: usize = @intFromFloat(@floor(x0));
                                const px1: usize = @min(
                                    @as(usize, w),
                                    @as(usize, @intFromFloat(@ceil(x1))),
                                );
                                for (px0..px1) |px| {
                                    const fx: f32 = @floatFromInt(px);
                                    const lo = @max(x0, fx);
                                    const hi = @min(x1, fx + 1);
                                    if (hi > lo) row_cov[px] += (hi - lo) * 0.25;
                                }
                            }
                        }
                        for (0..w) |px| {
                            if (row_cov[px] > 0) {
                                const off = (py * w + px) * 4;
                                blendPixel(rgba[off..][0..4], col, row_cov[px]);
                            }
                        }
                    }
                }
            }
        }
        if (shape.stroke) |stroke_c| {
            const sw = shape.stroke_width * scale;
            const col = scaleAlpha(stroke_c, shape.opacity * shape.stroke_opacity);
            if (sw > 0 and col[3] > 0) {
                if (stroke_cov.len == 0) {
                    stroke_cov = try gpa.alloc(u8, @as(usize, w) * h);
                }
                @memset(stroke_cov, 0);
                const half = sw * 0.5;
                const half_sq = half * half;
                const pad = half + 1.0;
                for (shape.subpaths) |sp| {
                    if (sp.points.len < 2) continue;
                    const count = if (sp.closed) sp.points.len else sp.points.len - 1;
                    for (0..count) |k| {
                        const next_k = (k + 1) % sp.points.len;
                        const ax = sp.points[k][0] * scale + ox;
                        const ay = sp.points[k][1] * scale + oy;
                        const bx = sp.points[next_k][0] * scale + ox;
                        const by = sp.points[next_k][1] * scale + oy;
                        const x0: usize = @intFromFloat(@max(0, @floor(@min(ax, bx) - pad)));
                        const y0: usize = @intFromFloat(@max(0, @floor(@min(ay, by) - pad)));
                        const x1: usize = @min(
                            @as(usize, w),
                            @as(usize, @intFromFloat(@max(0, @ceil(@max(ax, bx) + pad)))),
                        );
                        const y1: usize = @min(
                            @as(usize, h),
                            @as(usize, @intFromFloat(@max(0, @ceil(@max(ay, by) + pad)))),
                        );
                        for (y0..y1) |py| {
                            const fy: f32 = @floatFromInt(py);
                            for (x0..x1) |px| {
                                const fx: f32 = @floatFromInt(px);
                                var hits: u8 = 0;
                                for (0..4) |sy| {
                                    const syp = fy + (@as(f32, @floatFromInt(sy)) + 0.5) * 0.25;
                                    for (0..4) |sx| {
                                        const sxp = fx + (@as(f32, @floatFromInt(sx)) + 0.5) * 0.25;
                                        if (segDistSq(sxp, syp, ax, ay, bx, by) <= half_sq) {
                                            hits += 1;
                                        }
                                    }
                                }
                                const idx = py * w + px;
                                if (hits > stroke_cov[idx]) stroke_cov[idx] = hits;
                            }
                        }
                    }
                }
                for (0..h) |py| {
                    for (0..w) |px| {
                        const hits = stroke_cov[py * w + px];
                        if (hits > 0) {
                            const off = (py * w + px) * 4;
                            const cov = @as(f32, @floatFromInt(hits)) / 16.0;
                            blendPixel(rgba[off..][0..4], col, cov);
                        }
                    }
                }
            }
        }
    }
    return .{ .width = w, .height = h, .rgba = rgba };
}
