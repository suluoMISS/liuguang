// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const units = @import("../units.zig");
const tokens = @import("../tokens.zig");
const window = @import("../window/window.zig");
const Painter = @import("../paint/painter.zig").Painter;

const Allocator = std.mem.Allocator;
const Rect = units.Rect;
const Color = units.Color;

fn snapClamp(val: f64, lo: f64, hi: f64, step: f64) f64 {
    const clamped = std.math.clamp(val, lo, hi);
    if (!(step > 0)) return clamped;
    const steps = @round((clamped - lo) / step);
    return std.math.clamp(lo + steps * step, lo, hi);
}

pub const ScrubArea = struct {
    value: f64 = 0,
    min: f64 = 0,
    max: f64 = 100,
    step: f64 = 1,
    px_per_step: f32 = 2,
    dragging: bool = false,
    start_x: f32 = 0,
    last_x: f32 = 0,
    start_value: f64 = 0,
    accum: f64 = 0,

    pub fn begin(s: *ScrubArea, x: f32) void {
        s.dragging = true;
        s.start_x = x;
        s.last_x = x;
        s.start_value = s.value;
        s.accum = 0;
    }

    pub fn drag(s: *ScrubArea, x: f32, fine: bool, coarse: bool) f64 {
        if (!s.dragging) return s.value;
        const dx = @as(f64, x - s.last_x);
        s.last_x = x;
        const mult: f64 = if (fine) 0.1 else if (coarse) 10.0 else 1.0;
        const pps = @max(@as(f64, 0.5), @as(f64, s.px_per_step));
        const unit_step = if (s.step > 0) s.step else 1.0;
        s.accum += (dx / pps) * mult;
        const delta = s.accum * unit_step;
        if (s.step > 0) {
            const eff = unit_step * (if (fine) @as(f64, 0.1) else 1.0);
            const steps = @trunc(delta / eff);
            if (steps != 0) {
                s.accum -= (steps * eff) / unit_step;
                s.value = snapClamp(s.value + steps * eff, s.min, s.max, eff);
            }
        } else {
            s.accum = 0;
            s.value = std.math.clamp(s.value + delta, s.min, s.max);
        }
        return s.value;
    }

    pub fn dragWithMods(s: *ScrubArea, x: f32, mods: window.Modifiers) f64 {
        return s.drag(x, mods.shift, mods.alt or mods.ctrl);
    }

    pub fn end(s: *ScrubArea) f64 {
        s.dragging = false;
        s.accum = 0;
        return s.value;
    }

    pub fn cancel(s: *ScrubArea) f64 {
        s.dragging = false;
        s.accum = 0;
        s.value = s.start_value;
        return s.value;
    }
};

pub const Stepper = struct {
    value: f64 = 0,
    min: f64 = 0,
    max: f64 = 100,
    step: f64 = 1,
    page_mult: f64 = 10,
    hold_ms: u32 = 0,
    next_ms: u32 = 400,
    repeat_count: u32 = 0,

    pub fn increment(st: *Stepper) f64 {
        return st.stepBy(1, false);
    }

    pub fn decrement(st: *Stepper) f64 {
        return st.stepBy(-1, false);
    }

    pub fn stepBy(st: *Stepper, dir: i32, page: bool) f64 {
        const mult: f64 = if (page) st.page_mult else 1.0;
        const delta = @as(f64, @floatFromInt(dir)) * st.step * mult;
        st.value = snapClamp(st.value + delta, st.min, st.max, st.step);
        return st.value;
    }

    pub fn tickRepeat(st: *Stepper, dt_ms: u32, dir: i32) bool {
        if (dir == 0 or dt_ms == 0) return false;
        st.hold_ms +|= dt_ms;
        if (st.hold_ms < st.next_ms) return false;
        st.repeat_count +|= 1;
        const accel: i32 = if (st.repeat_count >= 16)
            5
        else if (st.repeat_count >= 8)
            2
        else
            1;
        _ = st.stepBy(dir * accel, false);
        const interval: u32 = if (st.repeat_count >= 12)
            30
        else if (st.repeat_count >= 5)
            60
        else
            120;
        st.next_ms = st.hold_ms + interval;
        return true;
    }

    pub fn resetRepeat(st: *Stepper) void {
        st.hold_ms = 0;
        st.next_ms = 400;
        st.repeat_count = 0;
    }

    pub fn handleKey(st: *Stepper, sym: u32) bool {
        return switch (sym) {
            0xff52 => blk: {
                _ = st.increment();
                break :blk true;
            },
            0xff54 => blk: {
                _ = st.decrement();
                break :blk true;
            },
            0xff55 => blk: {
                _ = st.stepBy(1, true);
                break :blk true;
            },
            0xff56 => blk: {
                _ = st.stepBy(-1, true);
                break :blk true;
            },
            0xff50 => blk: {
                st.value = st.min;
                break :blk true;
            },
            0xff57 => blk: {
                st.value = st.max;
                break :blk true;
            },
            else => false,
        };
    }
};

pub const RangeSlider = struct {
    pub const Thumb = enum(u8) { none, low, high };

    min: f64 = 0,
    max: f64 = 100,
    step: f64 = 0,
    low: f64 = 20,
    high: f64 = 80,
    active: Thumb = .none,

    pub fn fractions(rs: RangeSlider) [2]f32 {
        const span = rs.max - rs.min;
        if (!(span > 0)) return .{ 0, 1 };
        const lo = std.math.clamp((rs.low - rs.min) / span, 0.0, 1.0);
        const hi = std.math.clamp((rs.high - rs.min) / span, 0.0, 1.0);
        return .{ @floatCast(lo), @floatCast(hi) };
    }

    pub fn hitTest(rs: RangeSlider, track: Rect, x: f32, thumb_radius: f32) Thumb {
        if (track.w <= 0) return .none;
        const frac = rs.fractions();
        const lx = track.x + frac[0] * track.w;
        const hx = track.x + frac[1] * track.w;
        const dl = @abs(x - lx);
        const dh = @abs(x - hx);
        if (dl == dh) return if (x > hx) .high else .low;
        if (dl <= thumb_radius and dl < dh) return .low;
        if (dh <= thumb_radius) return .high;
        return if (dl < dh) .low else .high;
    }

    pub fn beginDrag(rs: *RangeSlider, track: Rect, x: f32, thumb_radius: f32) Thumb {
        rs.active = rs.hitTest(track, x, thumb_radius);
        rs.dragTo(track, x);
        return rs.active;
    }

    pub fn dragTo(rs: *RangeSlider, track: Rect, x: f32) void {
        if (rs.active == .none or track.w <= 0) return;
        const t = std.math.clamp(@as(f64, (x - track.x) / track.w), 0.0, 1.0);
        const raw = rs.min + t * (rs.max - rs.min);
        const snapped = snapClamp(raw, rs.min, rs.max, rs.step);
        switch (rs.active) {
            .low => rs.low = @min(snapped, rs.high),
            .high => rs.high = @max(snapped, rs.low),
            .none => {},
        }
    }

    pub fn endDrag(rs: *RangeSlider) void {
        rs.active = .none;
    }

    pub fn paint(rs: RangeSlider, p: *Painter, rect: Rect, theme: tokens.Theme) void {
        if (rect.w <= 0 or rect.h <= 0) return;
        const track_h: f32 = 4;
        const cy = rect.y + rect.h * 0.5;
        const track: Rect = .{ .x = rect.x, .y = cy - track_h * 0.5, .w = rect.w, .h = track_h };
        p.fill(track, @splat(2), theme.rail);
        const f = rs.fractions();
        const x0 = rect.x + f[0] * rect.w;
        const x1 = rect.x + f[1] * rect.w;
        const fill_r: Rect = .{ .x = x0, .y = track.y, .w = @max(0, x1 - x0), .h = track_h };
        p.fill(fill_r, @splat(2), theme.accent);
        const r: f32 = 7;
        const rad: @Vector(4, f32) = @splat(r);
        p.fill(.{ .x = x0 - r, .y = cy - r, .w = r * 2, .h = r * 2 }, rad, theme.knob);
        p.fill(.{ .x = x1 - r, .y = cy - r, .w = r * 2, .h = r * 2 }, rad, theme.knob);
    }
};

pub const TokenField = struct {
    tokens: std.ArrayList([]const u8) = .empty,
    draft: []const u8 = "",
    allow_duplicates: bool = false,
    max_tokens: usize = 0,

    pub fn deinit(tf: *TokenField, gpa: Allocator) void {
        tf.tokens.deinit(gpa);
        tf.* = .{};
    }

    pub fn contains(tf: *const TokenField, value: []const u8) bool {
        for (tf.tokens.items) |item| {
            if (std.mem.eql(u8, item, value)) return true;
        }
        return false;
    }

    pub fn addToken(tf: *TokenField, gpa: Allocator, raw: []const u8) Allocator.Error!bool {
        const clean = std.mem.trim(u8, raw, " \t\r\n");
        if (clean.len == 0) return false;
        if (tf.max_tokens > 0 and tf.tokens.items.len >= tf.max_tokens) return false;
        if (!tf.allow_duplicates and tf.contains(clean)) return false;
        try tf.tokens.append(gpa, clean);
        return true;
    }

    pub fn commitDraft(tf: *TokenField, gpa: Allocator) Allocator.Error!bool {
        const ok = try tf.addToken(gpa, tf.draft);
        if (ok) tf.draft = "";
        return ok;
    }

    pub fn removeAt(tf: *TokenField, index: usize) bool {
        if (index >= tf.tokens.items.len) return false;
        _ = tf.tokens.orderedRemove(index);
        return true;
    }

    pub fn handleBackspace(tf: *TokenField) bool {
        if (tf.draft.len > 0) {
            var end = tf.draft.len - 1;
            while (end > 0 and (tf.draft[end] & 0xC0) == 0x80) : (end -= 1) {}
            tf.draft = tf.draft[0..end];
            return true;
        }
        if (tf.tokens.items.len == 0) return false;
        _ = tf.tokens.pop();
        return true;
    }
};

pub const Spinner = struct {
    pub const SpokeFrame = struct {
        angle_rad: f32,
        alpha: f32,
    };

    spokes: u8 = 8,
    period_ms: f32 = 800,
    reduce_motion: bool = false,

    pub fn angle(sp: Spinner, elapsed_ms: f32) f32 {
        if (sp.reduce_motion or !(sp.period_ms > 0)) return 0;
        const turns = @mod(elapsed_ms, sp.period_ms) / sp.period_ms;
        return turns * std.math.tau;
    }

    pub fn frame(sp: Spinner, elapsed_ms: f32, out: []SpokeFrame) []SpokeFrame {
        const n = @min(@as(usize, @max(@as(u8, 1), sp.spokes)), out.len);
        const phase: f32 = if (sp.reduce_motion or !(sp.period_ms > 0))
            0
        else
            @mod(elapsed_ms, sp.period_ms) / sp.period_ms * @as(f32, @floatFromInt(n));
        for (0..n) |i| {
            const fi: f32 = @floatFromInt(i);
            const fn_val: f32 = @floatFromInt(n);
            const ang = (fi / fn_val) * std.math.tau;
            const alpha: f32 = if (sp.reduce_motion)
                0.55
            else blk: {
                const dist = @mod(phase - fi + fn_val, fn_val) / fn_val;
                break :blk 0.2 + 0.8 * (1.0 - dist);
            };
            out[i] = .{ .angle_rad = ang, .alpha = alpha };
        }
        return out[0..n];
    }

    pub fn paint(sp: Spinner, p: *Painter, rect: Rect, elapsed_ms: f32, color: Color) void {
        const side = @min(rect.w, rect.h);
        if (side <= 0) return;
        var buf: [16]SpokeFrame = undefined;
        const items = sp.frame(elapsed_ms, &buf);
        const cx = rect.x + rect.w * 0.5;
        const cy = rect.y + rect.h * 0.5;
        const r_in = side * 0.24;
        const r_out = side * 0.46;
        const stroke_w = @max(1.5, side * 0.1);
        for (items) |s| {
            const c = @cos(s.angle_rad);
            const sn = @sin(s.angle_rad);
            var col = color;
            col[3] *= s.alpha;
            const x0 = cx + c * r_in;
            const y0 = cy + sn * r_in;
            const x1 = cx + c * r_out;
            const y1 = cy + sn * r_out;
            const min_x = @min(x0, x1);
            const min_y = @min(y0, y1);
            const bw = @max(1.0, @abs(x1 - x0));
            const bh = @max(1.0, @abs(y1 - y0));
            const box: Rect = .{ .x = min_x, .y = min_y, .w = bw, .h = bh };
            const p0 = [2]f32{ (x0 - min_x) / bw, (y0 - min_y) / bh };
            const p1 = [2]f32{ (x1 - min_x) / bw, (y1 - min_y) / bh };
            const seg = [2][2]f32{ p0, p1 };
            p.polyline(&seg, box, col, stroke_w);
        }
    }
};

pub const Progress = struct {
    pub const Sweep = struct {
        start: f32,
        end: f32,
    };

    value: ?f32 = null,
    period_ms: f32 = 1400,
    reduce_motion: bool = false,

    pub fn span(pr: Progress, elapsed_ms: f32) Sweep {
        if (pr.value) |v| {
            return .{ .start = 0, .end = std.math.clamp(v, 0.0, 1.0) };
        }
        if (pr.reduce_motion or !(pr.period_ms > 0)) {
            return .{ .start = 0.25, .end = 0.75 };
        }
        const t = @mod(elapsed_ms, pr.period_ms) / pr.period_ms;
        const width: f32 = 0.32;
        const pos = t * (1.0 + width) - width;
        return .{
            .start = std.math.clamp(pos, 0.0, 1.0),
            .end = std.math.clamp(pos + width, 0.0, 1.0),
        };
    }

    pub fn paint(
        pr: Progress,
        p: *Painter,
        rect: Rect,
        elapsed_ms: f32,
        track: Color,
        fill_col: Color,
    ) void {
        if (rect.w <= 0 or rect.h <= 0) return;
        const rad: @Vector(4, f32) = @splat(rect.h * 0.5);
        p.fill(rect, rad, track);
        const s = pr.span(elapsed_ms);
        const x = rect.x + s.start * rect.w;
        const w = (s.end - s.start) * rect.w;
        if (w > 0) p.fill(.{ .x = x, .y = rect.y, .w = w, .h = rect.h }, rad, fill_col);
    }
};

pub const Meter = struct {
    pub const Zone = enum(u8) { optimum, suboptimal, critical };

    value: f64 = 0,
    min: f64 = 0,
    max: f64 = 1,
    low: ?f64 = null,
    high: ?f64 = null,
    optimum: ?f64 = null,

    pub fn fraction(m: Meter) f32 {
        const span = m.max - m.min;
        if (!(span > 0)) return 0;
        return @floatCast(std.math.clamp((m.value - m.min) / span, 0.0, 1.0));
    }

    pub fn zone(m: Meter) Zone {
        const v = std.math.clamp(m.value, m.min, m.max);
        const lo = m.low orelse m.min;
        const hi = m.high orelse m.max;
        const opt = m.optimum orelse ((m.min + m.max) * 0.5);
        const in_lo = v < lo;
        const in_hi = v > hi;
        const opt_lo = opt < lo;
        const opt_hi = opt > hi;
        if (opt_lo) {
            if (in_lo) return .optimum;
            return if (in_hi) .critical else .suboptimal;
        }
        if (opt_hi) {
            if (in_hi) return .optimum;
            return if (in_lo) .critical else .suboptimal;
        }
        return if (in_lo or in_hi) .suboptimal else .optimum;
    }

    pub fn paint(m: Meter, p: *Painter, rect: Rect, theme: tokens.Theme) void {
        if (rect.w <= 0 or rect.h <= 0) return;
        const rad: @Vector(4, f32) = @splat(rect.h * 0.5);
        p.fill(rect, rad, theme.rail);
        const col: Color = switch (m.zone()) {
            .optimum => .{ 0.34, 0.80, 0.50, 1 },
            .suboptimal => .{ 0.94, 0.72, 0.24, 1 },
            .critical => .{ 0.92, 0.32, 0.36, 1 },
        };
        const w = rect.w * m.fraction();
        if (w > 0) p.fill(.{ .x = rect.x, .y = rect.y, .w = w, .h = rect.h }, rad, col);
    }
};

pub const Badge = struct {
    count: u32 = 0,
    max: u32 = 99,
    show_zero: bool = false,

    pub fn visible(b: Badge) bool {
        return b.count > 0 or b.show_zero;
    }

    pub fn format(b: Badge, buf: []u8) []const u8 {
        if (!b.visible()) return "";
        if (b.count > b.max) {
            return std.fmt.bufPrint(buf, "{d}+", .{b.max}) catch "";
        }
        return std.fmt.bufPrint(buf, "{d}", .{b.count}) catch "";
    }
};

test "ScrubArea supports fine, normal, coarse dragging, clamping, and cancel" {
    var s: ScrubArea = .{ .value = 50, .min = 0, .max = 100, .step = 1, .px_per_step = 2 };
    s.begin(100);
    try std.testing.expectApproxEqAbs(@as(f64, 55), s.drag(110, false, false), 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 55.5), s.drag(120, true, false), 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 100), s.drag(130, false, true), 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 50), s.cancel(), 0.001);
}

test "Stepper handles keyboard navigation and accelerating repeat" {
    var st: Stepper = .{ .value = 10, .min = 0, .max = 100, .step = 2, .page_mult = 5 };
    try std.testing.expect(st.handleKey(0xff52));
    try std.testing.expectEqual(@as(f64, 12), st.value);
    try std.testing.expect(st.handleKey(0xff55));
    try std.testing.expectEqual(@as(f64, 22), st.value);
    try std.testing.expect(st.handleKey(0xff54));
    try std.testing.expectEqual(@as(f64, 20), st.value);
    try std.testing.expect(!st.tickRepeat(200, 1));
    try std.testing.expect(st.tickRepeat(200, 1));
    try std.testing.expectEqual(@as(f64, 22), st.value);
}

test "RangeSlider clamps low <= high and quantizes to step" {
    var rs: RangeSlider = .{ .min = 0, .max = 100, .step = 5, .low = 20, .high = 60 };
    const track: Rect = .{ .x = 0, .y = 0, .w = 200, .h = 20 };
    try std.testing.expectEqual(RangeSlider.Thumb.low, rs.beginDrag(track, 40, 10));
    rs.dragTo(track, 160);
    try std.testing.expectEqual(@as(f64, 60), rs.low);
    rs.endDrag();
    try std.testing.expectEqual(RangeSlider.Thumb.high, rs.beginDrag(track, 130, 10));
    rs.dragTo(track, 174);
    try std.testing.expectEqual(@as(f64, 85), rs.high);
}

test "TokenField deduplicates, commits draft, and removes on backspace" {
    var tf: TokenField = .{};
    defer tf.deinit(std.testing.allocator);
    try std.testing.expect(try tf.addToken(std.testing.allocator, " zig "));
    try std.testing.expect(!try tf.addToken(std.testing.allocator, "zig"));
    tf.draft = "ui";
    try std.testing.expect(try tf.commitDraft(std.testing.allocator));
    try std.testing.expectEqual(@as(usize, 2), tf.tokens.items.len);
    try std.testing.expect(tf.handleBackspace());
    try std.testing.expectEqual(@as(usize, 1), tf.tokens.items.len);
}

test "Spinner, Progress, Meter, and Badge compute expected status values" {
    var spokes: [8]Spinner.SpokeFrame = undefined;
    const sp: Spinner = .{ .spokes = 8, .reduce_motion = true };
    const fr = sp.frame(300, &spokes);
    try std.testing.expectEqual(@as(usize, 8), fr.len);
    try std.testing.expectApproxEqAbs(@as(f32, 0.55), fr[0].alpha, 0.001);

    const pr_det: Progress = .{ .value = 0.4 };
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), pr_det.span(100).end, 0.001);
    const pr_ind: Progress = .{ .value = null };
    const sw = pr_ind.span(700);
    try std.testing.expect(sw.end > sw.start);

    const m: Meter = .{ .value = 0.9, .min = 0, .max = 1, .low = 0.3, .high = 0.8, .optimum = 0.1 };
    try std.testing.expectEqual(Meter.Zone.critical, m.zone());

    var buf: [16]u8 = undefined;
    const b: Badge = .{ .count = 142, .max = 99 };
    try std.testing.expectEqualStrings("99+", b.format(&buf));
    const z: Badge = .{ .count = 0, .max = 99 };
    try std.testing.expect(!z.visible());
}
