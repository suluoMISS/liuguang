// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const types = @import("../types.zig");
const units = @import("../units.zig");
const tokens = @import("../tokens.zig");
const Painter = @import("../paint/painter.zig").Painter;
const text_mod = @import("../text/text.zig");

const Allocator = std.mem.Allocator;
const Rect = units.Rect;
const Color = units.Color;
const Text = text_mod.Text;

pub const Point = struct {
    x: f64,
    y: f64,
};

pub const StackSegment = struct {
    lo: f64,
    hi: f64,
};

pub const StackMode = enum(u8) {
    standard,
    normalized,
    center,
};

pub const ChartKind = enum(u8) {
    line,
    area,
    bar,
    sparkline,
    donut,
};

pub const Series = struct {
    label: []const u8 = "",
    points: []const Point = &.{},
    color: ?Color = null,
    stroke_width: f32 = 2.0,
};

pub const default_colors = [_]Color{
    .{ 0.35, 0.62, 0.98, 1 },
    .{ 0.34, 0.80, 0.54, 1 },
    .{ 0.95, 0.68, 0.28, 1 },
    .{ 0.82, 0.46, 0.94, 1 },
    .{ 0.94, 0.42, 0.48, 1 },
    .{ 0.36, 0.78, 0.86, 1 },
};

const e10: f64 = @sqrt(50.0);
const e5: f64 = @sqrt(10.0);
const e2: f64 = @sqrt(2.0);

fn tickSpec(lo: f64, hi: f64, count: f64) [3]f64 {
    const step = (hi - lo) / @max(0.0, count);
    const power = @floor(@log10(step));
    const e = step / std.math.pow(f64, 10.0, power);
    const factor: f64 = if (e >= e10) 10.0 else if (e >= e5) 5.0 else if (e >= e2) 2.0 else 1.0;
    var lo_i: f64 = 0;
    var hi_i: f64 = 0;
    var inc: f64 = 0;
    if (power < 0) {
        inc = std.math.pow(f64, 10.0, -power) / factor;
        lo_i = @round(lo * inc);
        hi_i = @round(hi * inc);
        if (lo_i / inc < lo) lo_i += 1;
        if (hi_i / inc > hi) hi_i -= 1;
        inc = -inc;
    } else {
        inc = std.math.pow(f64, 10.0, power) * factor;
        lo_i = @round(lo / inc);
        hi_i = @round(hi / inc);
        if (lo_i * inc < lo) lo_i += 1;
        if (hi_i * inc > hi) hi_i -= 1;
    }
    if (hi_i < lo_i and 0.5 <= count and count < 2.0) {
        return tickSpec(lo, hi, count * 2.0);
    }
    return .{ lo_i, hi_i, inc };
}

fn isFinite(v: f64) bool {
    return !std.math.isNan(v) and !std.math.isInf(v);
}

pub const LinearScale = struct {
    domain: [2]f64 = .{ 0, 1 },
    range: [2]f32 = .{ 0, 1 },
    clamp: bool = false,

    pub fn map(s: LinearScale, v: f64) f32 {
        const span = s.domain[1] - s.domain[0];
        if (span == 0) return (s.range[0] + s.range[1]) * 0.5;
        var t = (v - s.domain[0]) / span;
        if (s.clamp) t = std.math.clamp(t, 0.0, 1.0);
        const r0: f64 = s.range[0];
        const r1: f64 = s.range[1];
        return @floatCast(r0 + t * (r1 - r0));
    }

    pub fn invert(s: LinearScale, pos: f32) f64 {
        const rspan = @as(f64, s.range[1]) - @as(f64, s.range[0]);
        if (rspan == 0) return (s.domain[0] + s.domain[1]) * 0.5;
        var t = (@as(f64, pos) - @as(f64, s.range[0])) / rspan;
        if (s.clamp) t = std.math.clamp(t, 0.0, 1.0);
        return s.domain[0] + t * (s.domain[1] - s.domain[0]);
    }

    pub fn nice(s: LinearScale, count: usize) LinearScale {
        if (count == 0 or !isFinite(s.domain[0]) or !isFinite(s.domain[1])) return s;
        var lo = s.domain[0];
        var hi = s.domain[1];
        if (lo == hi) return s;
        const rev = hi < lo;
        if (rev) {
            const tmp = lo;
            lo = hi;
            hi = tmp;
        }
        var prev: f64 = 0;
        var iter: usize = 0;
        while (iter < 10) : (iter += 1) {
            const spec = tickSpec(lo, hi, @floatFromInt(count));
            const step = spec[2];
            if (step == prev or !isFinite(step) or step == 0) break;
            if (step > 0) {
                lo = @floor(lo / step) * step;
                hi = @ceil(hi / step) * step;
            } else {
                lo = @ceil(lo * step) / step;
                hi = @floor(hi * step) / step;
            }
            prev = step;
        }
        var out = s;
        out.domain = if (rev) .{ hi, lo } else .{ lo, hi };
        return out;
    }

    pub fn niceTicks(
        s: LinearScale,
        arena: Allocator,
        count: usize,
    ) Allocator.Error![]const f64 {
        if (count == 0 or !isFinite(s.domain[0]) or !isFinite(s.domain[1])) return &.{};
        if (s.domain[0] == s.domain[1]) {
            const single = try arena.alloc(f64, 1);
            single[0] = s.domain[0];
            return single;
        }
        const rev = s.domain[1] < s.domain[0];
        const lo = if (rev) s.domain[1] else s.domain[0];
        const hi = if (rev) s.domain[0] else s.domain[1];
        const spec = tickSpec(lo, hi, @floatFromInt(count));
        const lo_i = spec[0];
        const hi_i = spec[1];
        const inc = spec[2];
        if (!(hi_i >= lo_i) or !isFinite(inc) or inc == 0) return &.{};
        const n: usize = @intFromFloat(hi_i - lo_i + 1);
        const out = try arena.alloc(f64, n);
        for (0..n) |i| {
            const k: f64 = @floatFromInt(if (rev) n - 1 - i else i);
            out[i] = if (inc < 0) (lo_i + k) / -inc else (lo_i + k) * inc;
            if (out[i] == 0) out[i] = 0;
        }
        return out;
    }
};

pub const LogScale = struct {
    domain: [2]f64 = .{ 1, 100 },
    range: [2]f32 = .{ 0, 1 },
    base: f64 = 10,
    clamp: bool = false,

    pub fn valid(s: LogScale) bool {
        const b = if (s.base == 0) 10.0 else s.base;
        return isFinite(s.domain[0]) and isFinite(s.domain[1]) and isFinite(b) and b > 1.0 and
            ((s.domain[0] > 0 and s.domain[1] > 0) or (s.domain[0] < 0 and s.domain[1] < 0));
    }

    pub fn map(s: LogScale, raw: f64) f32 {
        if (!s.valid() or std.math.isNan(raw)) return std.math.nan(f32);
        var v = raw;
        if (s.clamp) {
            const lo = @min(s.domain[0], s.domain[1]);
            const hi = @max(s.domain[0], s.domain[1]);
            v = std.math.clamp(v, lo, hi);
        }
        if ((s.domain[0] > 0 and v <= 0) or (s.domain[0] < 0 and v >= 0)) {
            return std.math.nan(f32);
        }
        if (s.domain[0] == s.domain[1]) return (s.range[0] + s.range[1]) * 0.5;
        const num = @log(@abs(v)) - @log(@abs(s.domain[0]));
        const den = @log(@abs(s.domain[1])) - @log(@abs(s.domain[0]));
        const t = num / den;
        const r0: f64 = s.range[0];
        const r1: f64 = s.range[1];
        return @floatCast(r0 + t * (r1 - r0));
    }

    pub fn invert(s: LogScale, pos: f32) f64 {
        if (!s.valid() or std.math.isNan(pos)) return std.math.nan(f64);
        const rspan = @as(f64, s.range[1]) - @as(f64, s.range[0]);
        if (rspan == 0 or s.domain[0] == s.domain[1]) return s.domain[0];
        var t = (@as(f64, pos) - @as(f64, s.range[0])) / rspan;
        if (s.clamp) t = std.math.clamp(t, 0.0, 1.0);
        const l0 = @log(@abs(s.domain[0]));
        const l1 = @log(@abs(s.domain[1]));
        const mag = @exp(l0 + t * (l1 - l0));
        return if (s.domain[0] < 0) -mag else mag;
    }

    pub fn nice(s: LogScale) LogScale {
        if (!s.valid()) return s;
        const b = if (s.base == 0) 10.0 else s.base;
        const lb = @log(b);
        const lo = @min(@abs(s.domain[0]), @abs(s.domain[1]));
        const hi = @max(@abs(s.domain[0]), @abs(s.domain[1]));
        const nlo = std.math.pow(f64, b, @floor(@log(lo) / lb));
        const nhi = std.math.pow(f64, b, @ceil(@log(hi) / lb));
        const sign: f64 = if (s.domain[0] < 0) -1.0 else 1.0;
        var out = s;
        out.domain = if (@abs(s.domain[0]) <= @abs(s.domain[1]))
            .{ sign * nlo, sign * nhi }
        else
            .{ sign * nhi, sign * nlo };
        return out;
    }

    pub fn niceTicks(
        s: LogScale,
        arena: Allocator,
        count: usize,
    ) Allocator.Error![]const f64 {
        if (!s.valid() or count == 0) return &.{};
        const b = if (s.base == 0) 10.0 else s.base;
        const lb = @log(b);
        const lo = @min(@abs(s.domain[0]), @abs(s.domain[1]));
        const hi = @max(@abs(s.domain[0]), @abs(s.domain[1]));
        const sign: f64 = if (s.domain[0] < 0) -1.0 else 1.0;
        const e_lo: i32 = @intFromFloat(@floor(@log(lo) / lb));
        const e_hi: i32 = @intFromFloat(@ceil(@log(hi) / lb));
        var list: std.ArrayList(f64) = .empty;
        var exp = e_lo;
        while (exp <= e_hi) : (exp += 1) {
            const p = std.math.pow(f64, b, @floatFromInt(exp));
            if (p >= lo * (1.0 - 1e-9) and p <= hi * (1.0 + 1e-9)) {
                try list.append(arena, sign * p);
            }
        }
        if (list.items.len == 0) {
            try list.append(arena, s.domain[0]);
            if (s.domain[1] != s.domain[0]) try list.append(arena, s.domain[1]);
        }
        if (s.domain[1] < s.domain[0]) std.mem.reverse(f64, list.items);
        return list.items;
    }
};

pub const TimeScale = struct {
    domain_ms: [2]i64 = .{ 0, 60_000 },
    range: [2]f32 = .{ 0, 1 },
    clamp: bool = false,

    pub fn map(s: TimeScale, ts_ms: i64) f32 {
        const span = @as(f64, @floatFromInt(s.domain_ms[1] - s.domain_ms[0]));
        if (span == 0) return (s.range[0] + s.range[1]) * 0.5;
        var t = @as(f64, @floatFromInt(ts_ms - s.domain_ms[0])) / span;
        if (s.clamp) t = std.math.clamp(t, 0.0, 1.0);
        const r0: f64 = s.range[0];
        const r1: f64 = s.range[1];
        return @floatCast(r0 + t * (r1 - r0));
    }

    pub fn invert(s: TimeScale, pos: f32) i64 {
        const rspan = @as(f64, s.range[1]) - @as(f64, s.range[0]);
        if (rspan == 0) return s.domain_ms[0];
        var t = (@as(f64, pos) - @as(f64, s.range[0])) / rspan;
        if (s.clamp) t = std.math.clamp(t, 0.0, 1.0);
        const span = @as(f64, @floatFromInt(s.domain_ms[1] - s.domain_ms[0]));
        return s.domain_ms[0] + @as(i64, @intFromFloat(@round(t * span)));
    }

    pub fn stepMs(s: TimeScale, count: usize) i64 {
        const span = @abs(s.domain_ms[1] - s.domain_ms[0]);
        if (span == 0 or count == 0) return 1000;
        const target: u64 = @max(1, span / @as(u64, @intCast(count)));
        const steps = [_]i64{
            100,        500,         1_000,       5_000,
            15_000,     30_000,      60_000,      300_000,
            900_000,    1_800_000,   3_600_000,   10_800_000,
            21_600_000, 43_200_000,  86_400_000,  604_800_000,
            2_592_000_000, 31_536_000_000,
        };
        for (steps) |cand| {
            if (@as(u64, @intCast(cand)) >= target) return cand;
        }
        return steps[steps.len - 1];
    }

    pub fn niceTicks(
        s: TimeScale,
        arena: Allocator,
        count: usize,
    ) Allocator.Error![]const i64 {
        if (count == 0) return &.{};
        if (s.domain_ms[0] == s.domain_ms[1]) {
            const one = try arena.alloc(i64, 1);
            one[0] = s.domain_ms[0];
            return one;
        }
        const rev = s.domain_ms[1] < s.domain_ms[0];
        const lo = if (rev) s.domain_ms[1] else s.domain_ms[0];
        const hi = if (rev) s.domain_ms[0] else s.domain_ms[1];
        const step = s.stepMs(count);
        const rem = @mod(lo, step);
        var cur = if (rem == 0) lo else lo + (step - rem);
        var list: std.ArrayList(i64) = .empty;
        while (cur <= hi and list.items.len < 256) : (cur += step) {
            try list.append(arena, cur);
        }
        if (rev) std.mem.reverse(i64, list.items);
        return list.items;
    }

    pub fn formatTick(ts_ms: i64, step_ms: i64, buf: []u8) []const u8 {
        const secs: u64 = @intCast(@max(@as(i64, 0), @divFloor(ts_ms, 1000)));
        const es = std.time.epoch.EpochSeconds{ .secs = secs };
        const day_sec = es.getDaySeconds();
        const epoch_day = es.getEpochDay();
        const yd = epoch_day.calculateYearDay();
        const md = yd.calculateMonthDay();
        if (step_ms >= 86_400_000) {
            return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}", .{
                yd.year,
                md.month.numeric(),
                md.day_index + 1,
            }) catch "";
        }
        if (step_ms >= 60_000) {
            return std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2}", .{
                day_sec.getHoursIntoDay(),
                day_sec.getMinutesIntoHour(),
            }) catch "";
        }
        return std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2}:{d:0>2}", .{
            day_sec.getHoursIntoDay(),
            day_sec.getMinutesIntoHour(),
            day_sec.getSecondsIntoMinute(),
        }) catch "";
    }
};

pub fn lttb(
    arena: Allocator,
    points: []const Point,
    threshold: usize,
) Allocator.Error![]const Point {
    if (threshold == 0 or points.len == 0) return &.{};
    if (points.len <= threshold) return points;
    if (threshold == 1) return points[0..1];
    const out = try arena.alloc(Point, threshold);
    out[0] = points[0];
    if (threshold == 2) {
        out[1] = points[points.len - 1];
        return out;
    }
    const every = @as(f64, @floatFromInt(points.len - 2)) /
        @as(f64, @floatFromInt(threshold - 2));
    var a_idx: usize = 0;
    for (0..threshold - 2) |i| {
        const next_start: usize = @intFromFloat(@floor(@as(f64, @floatFromInt(i + 1)) * every) + 1);
        const next_f = @as(f64, @floatFromInt(i + 2)) * every;
        const raw_next_end: usize = @intFromFloat(@floor(next_f) + 1);
        const next_end = @min(points.len, raw_next_end);
        var avg_x: f64 = 0;
        var avg_y: f64 = 0;
        const next_len = if (next_end > next_start) next_end - next_start else 0;
        if (next_len > 0) {
            for (points[next_start..next_end]) |pt| {
                avg_x += pt.x;
                avg_y += pt.y;
            }
            const inv = 1.0 / @as(f64, @floatFromInt(next_len));
            avg_x *= inv;
            avg_y *= inv;
        } else {
            avg_x = points[points.len - 1].x;
            avg_y = points[points.len - 1].y;
        }
        const cur_start: usize = @intFromFloat(@floor(@as(f64, @floatFromInt(i)) * every) + 1);
        const cur_end = @min(points.len - 1, next_start);
        const ax = points[a_idx].x;
        const ay = points[a_idx].y;
        var best_idx = cur_start;
        var max_area: f64 = -1.0;
        var j = cur_start;
        while (j < cur_end) : (j += 1) {
            const area = @abs((ax - avg_x) * (points[j].y - ay) -
                (ax - points[j].x) * (avg_y - ay)) * 0.5;
            if (area > max_area) {
                max_area = area;
                best_idx = j;
            }
        }
        out[i + 1] = points[best_idx];
        a_idx = best_idx;
    }
    out[threshold - 1] = points[points.len - 1];
    return out;
}

pub fn stackSeries(
    arena: Allocator,
    series: []const []const f64,
) Allocator.Error![]const []const StackSegment {
    return stackSeriesMode(arena, series, .standard);
}

pub fn stackSeriesMode(
    arena: Allocator,
    series: []const []const f64,
    mode: StackMode,
) Allocator.Error![]const []const StackSegment {
    var max_n: usize = 0;
    for (series) |s| max_n = @max(max_n, s.len);
    const out = try arena.alloc([]StackSegment, series.len);
    for (0..series.len) |s| {
        out[s] = try arena.alloc(StackSegment, max_n);
    }
    for (0..max_n) |i| {
        var up: f64 = 0;
        var down: f64 = 0;
        var total: f64 = 0;
        for (0..series.len) |s| {
            const raw: f64 = if (i < series[s].len) series[s][i] else 0;
            const v: f64 = if (isFinite(raw)) raw else 0;
            total += @abs(v);
            if (mode == .center) {
                out[s][i] = .{ .lo = up, .hi = up + v };
                up += v;
            } else if (v < 0) {
                out[s][i] = .{ .lo = down + v, .hi = down };
                down += v;
            } else {
                out[s][i] = .{ .lo = up, .hi = up + v };
                up += v;
            }
        }
        const shift: f64 = if (mode == .center) -up * 0.5 else 0;
        const scale: f64 = if (mode == .normalized and total > 0) 1.0 / total else 1.0;
        for (0..series.len) |s| {
            out[s][i] = .{
                .lo = (out[s][i].lo + shift) * scale,
                .hi = (out[s][i].hi + shift) * scale,
            };
        }
    }
    const result = try arena.alloc([]const StackSegment, series.len);
    for (0..series.len) |s| result[s] = out[s];
    return result;
}

pub fn nearestPoint(points: []const Point, x_domain: f64) ?usize {
    if (points.len == 0 or std.math.isNan(x_domain)) return null;
    var best: ?usize = null;
    var best_dist: f64 = std.math.inf(f64);
    for (points, 0..) |pt, idx| {
        if (!isFinite(pt.x) or !isFinite(pt.y)) continue;
        const d = @abs(pt.x - x_domain);
        if (d < best_dist) {
            best_dist = d;
            best = idx;
        }
    }
    return best;
}

pub const ChartSpec = struct {
    kind: ChartKind = .line,
    series: []const Series = &.{},
    colors: []const Color = &default_colors,
    padding: [4]f32 = .{ 14, 14, 24, 42 },
    show_grid: bool = true,
    stacked: bool = false,
    donut_ratio: f32 = 0.58,
    grid_ticks: usize = 5,
    downsample_max: usize = 0,
    background: Color = .{ 0, 0, 0, 0 },
    grid_color: Color = .{ 1, 1, 1, 0.08 },
    axis_color: Color = .{ 1, 1, 1, 0.22 },
    label_color: Color = tokens.dark_theme.muted,

    pub fn colorAt(spec: *const ChartSpec, idx: usize) Color {
        if (idx < spec.series.len) {
            if (spec.series[idx].color) |c| return c;
        }
        if (spec.colors.len > 0) return spec.colors[idx % spec.colors.len];
        return default_colors[idx % default_colors.len];
    }

    pub fn plotRect(spec: *const ChartSpec, bounds: Rect) Rect {
        const pad = if (spec.kind == .sparkline) [4]f32{ 3, 3, 3, 3 } else spec.padding;
        return .{
            .x = bounds.x + pad[3],
            .y = bounds.y + pad[0],
            .w = @max(0.0, bounds.w - pad[1] - pad[3]),
            .h = @max(0.0, bounds.h - pad[0] - pad[2]),
        };
    }

    pub fn customWidget(spec: *const ChartSpec) types.CustomWidget {
        return .{ .context = spec, .measure = measure, .draw = draw };
    }

    fn measure(raw: ?*const anyopaque, avail: [2]f32) [2]f32 {
        const spec: *const ChartSpec = @ptrCast(@alignCast(raw orelse return .{ 0, 0 }));
        const min_h: f32 = if (spec.kind == .sparkline) 32 else 160;
        const w = if (avail[0] > 0) avail[0] else 240;
        const h = if (avail[1] > 0) avail[1] else min_h;
        return .{ w, h };
    }

    fn draw(
        raw: ?*const anyopaque,
        p: *Painter,
        t: *Text,
        rect: Rect,
        _: types.State,
    ) void {
        const spec: *const ChartSpec = @ptrCast(@alignCast(raw orelse return));
        if (rect.w <= 0 or rect.h <= 0) return;
        p.group(0, rect, 0, .{ 1, 0, 0, 1, 0, 0 }, null);
        defer p.restore();
        if (spec.background[3] > 0) p.fill(rect, @splat(0), spec.background);
        if (spec.series.len == 0) return;
        if (spec.kind == .donut) {
            drawDonut(spec, p, rect);
            return;
        }
        const plot = spec.plotRect(rect);
        if (plot.w <= 1 or plot.h <= 1) return;
        const bounds = computeBounds(spec);
        const x_scale: LinearScale = .{
            .domain = .{ bounds[0], bounds[1] },
            .range = .{ 0, 1 },
        };
        var y_scale: LinearScale = .{
            .domain = .{ bounds[2], bounds[3] },
            .range = .{ 1, 0 },
        };
        if (spec.kind != .sparkline) y_scale = y_scale.nice(spec.grid_ticks);
        if (spec.kind != .sparkline and spec.show_grid) {
            drawGridAndAxes(spec, p, t, plot, y_scale);
        }
        switch (spec.kind) {
            .bar => drawBars(spec, p, plot, y_scale),
            .area => drawAreaSeries(spec, p, plot, x_scale, y_scale),
            .line, .sparkline => drawLineSeries(spec, p, plot, x_scale, y_scale),
            .donut => {},
        }
    }
};

fn computeBounds(spec: *const ChartSpec) [4]f64 {
    var x_lo = std.math.inf(f64);
    var x_hi = -std.math.inf(f64);
    var y_lo = std.math.inf(f64);
    var y_hi = -std.math.inf(f64);
    for (spec.series) |s| {
        for (s.points) |pt| {
            if (!isFinite(pt.x) or !isFinite(pt.y)) continue;
            x_lo = @min(x_lo, pt.x);
            x_hi = @max(x_hi, pt.x);
            y_lo = @min(y_lo, pt.y);
            y_hi = @max(y_hi, pt.y);
        }
    }
    if (x_lo > x_hi) {
        x_lo = 0;
        x_hi = 1;
    }
    if (y_lo > y_hi) {
        y_lo = 0;
        y_hi = 1;
    }
    if (spec.kind == .bar or spec.kind == .area) {
        y_lo = @min(0.0, y_lo);
        y_hi = @max(0.0, y_hi);
    }
    if (spec.stacked and spec.series.len > 1) {
        var max_n: usize = 0;
        for (spec.series) |s| max_n = @max(max_n, s.points.len);
        for (0..max_n) |i| {
            var pos_sum: f64 = 0;
            var neg_sum: f64 = 0;
            for (spec.series) |s| {
                if (i >= s.points.len or !isFinite(s.points[i].y)) continue;
                if (s.points[i].y >= 0) pos_sum += s.points[i].y else neg_sum += s.points[i].y;
            }
            y_hi = @max(y_hi, pos_sum);
            y_lo = @min(y_lo, neg_sum);
        }
    }
    return .{ x_lo, x_hi, y_lo, y_hi };
}

fn drawGridAndAxes(
    spec: *const ChartSpec,
    p: *Painter,
    t: *Text,
    plot: Rect,
    y_scale: LinearScale,
) void {
    const sq: @Vector(4, f32) = @splat(0);
    const arena = p.arena.allocator();
    const y_ticks = y_scale.niceTicks(arena, spec.grid_ticks) catch return;
    var buf: [24]u8 = undefined;
    const ls: text_mod.Style = .{
        .size = 10,
        .color = spec.label_color,
        .alignment = .end,
        .families = tokens.font.mono,
    };
    for (y_ticks) |tv| {
        const fy = y_scale.map(tv);
        const y = plot.y + fy * plot.h;
        p.fill(.{ .x = plot.x, .y = y, .w = plot.w, .h = 1 }, sq, spec.grid_color);
        const txt = std.fmt.bufPrint(&buf, "{d:.1}", .{tv}) catch "";
        const lr: Rect = .{ .x = plot.x - 40, .y = y - 7, .w = 34, .h = 14 };
        t.draw(txt, lr, &ls);
    }
    p.fill(.{ .x = plot.x, .y = plot.y, .w = 1, .h = plot.h }, sq, spec.axis_color);
    p.fill(.{ .x = plot.x, .y = plot.y + plot.h, .w = plot.w, .h = 1 }, sq, spec.axis_color);
}

fn drawBars(spec: *const ChartSpec, p: *Painter, plot: Rect, y_scale: LinearScale) void {
    var max_n: usize = 0;
    for (spec.series) |s| max_n = @max(max_n, s.points.len);
    if (max_n == 0) return;
    const band_w = plot.w / @as(f32, @floatFromInt(max_n));
    const inner_pad = band_w * 0.18;
    const group_w = @max(1.0, band_w - inner_pad);
    const zero_y = plot.y + y_scale.map(0) * plot.h;
    if (spec.stacked) {
        const arena = p.arena.allocator();
        const cols = arena.alloc([]const f64, spec.series.len) catch return;
        for (spec.series, 0..) |s, si| {
            const vals = arena.alloc(f64, s.points.len) catch return;
            for (s.points, 0..) |pt, pi| vals[pi] = pt.y;
            cols[si] = vals;
        }
        const stacked = stackSeries(arena, cols) catch return;
        for (stacked, 0..) |segs, si| {
            const col = spec.colorAt(si);
            for (segs, 0..) |seg, i| {
                const y0 = plot.y + y_scale.map(seg.lo) * plot.h;
                const y1 = plot.y + y_scale.map(seg.hi) * plot.h;
                const top = @min(y0, y1);
                const h = @abs(y1 - y0);
                const x = plot.x + @as(f32, @floatFromInt(i)) * band_w + inner_pad * 0.5;
                p.fill(.{ .x = x, .y = top, .w = group_w, .h = h }, .{ 2, 2, 0, 0 }, col);
            }
        }
        return;
    }
    const s_count: f32 = @floatFromInt(spec.series.len);
    const bar_w = @max(1.0, group_w / s_count);
    for (spec.series, 0..) |s, si| {
        const col = spec.colorAt(si);
        const s_off = @as(f32, @floatFromInt(si)) * bar_w;
        for (s.points, 0..) |pt, i| {
            if (!isFinite(pt.y)) continue;
            const py = plot.y + y_scale.map(pt.y) * plot.h;
            const top = @min(zero_y, py);
            const h = @abs(py - zero_y);
            const x = plot.x + @as(f32, @floatFromInt(i)) * band_w + inner_pad * 0.5 + s_off;
            p.fill(.{ .x = x, .y = top, .w = @max(1.0, bar_w - 1), .h = h }, .{ 2, 2, 0, 0 }, col);
        }
    }
}

fn drawLineSeries(
    spec: *const ChartSpec,
    p: *Painter,
    plot: Rect,
    x_scale: LinearScale,
    y_scale: LinearScale,
) void {
    const arena = p.arena.allocator();
    for (spec.series, 0..) |s, si| {
        const pts = if (spec.downsample_max > 2 and s.points.len > spec.downsample_max)
            lttb(arena, s.points, spec.downsample_max) catch s.points
        else
            s.points;
        if (pts.len < 2) continue;
        const norm = arena.alloc([2]f32, pts.len) catch return;
        var count: usize = 0;
        for (pts) |pt| {
            if (!isFinite(pt.x) or !isFinite(pt.y)) continue;
            norm[count] = .{ x_scale.map(pt.x), y_scale.map(pt.y) };
            count += 1;
        }
        if (count >= 2) {
            p.polyline(norm[0..count], plot, spec.colorAt(si), s.stroke_width);
        }
    }
}

fn drawAreaSeries(
    spec: *const ChartSpec,
    p: *Painter,
    plot: Rect,
    x_scale: LinearScale,
    y_scale: LinearScale,
) void {
    const arena = p.arena.allocator();
    const base_y = plot.y + std.math.clamp(y_scale.map(0), 0.0, 1.0) * plot.h;
    for (spec.series, 0..) |s, si| {
        const pts = if (spec.downsample_max > 2 and s.points.len > spec.downsample_max)
            lttb(arena, s.points, spec.downsample_max) catch s.points
        else
            s.points;
        if (pts.len < 2) continue;
        const norm = arena.alloc([2]f32, pts.len) catch return;
        var cmds: std.ArrayList(zui.Command) = .empty;
        var count: usize = 0;
        var last_x: f32 = plot.x;
        for (pts) |pt| {
            if (!isFinite(pt.x) or !isFinite(pt.y)) continue;
            const nx = x_scale.map(pt.x);
            const ny = y_scale.map(pt.y);
            norm[count] = .{ nx, ny };
            const px = plot.x + nx * plot.w;
            const py = plot.y + ny * plot.h;
            if (count == 0) {
                cmds.append(arena, .{ .move = .{ px, base_y } }) catch return;
                cmds.append(arena, .{ .line = .{ px, py } }) catch return;
            } else {
                cmds.append(arena, .{ .line = .{ px, py } }) catch return;
            }
            last_x = px;
            count += 1;
        }
        if (count < 2) continue;
        cmds.append(arena, .{ .line = .{ last_x, base_y } }) catch return;
        cmds.append(arena, .close) catch return;
        const col = spec.colorAt(si);
        var fill_col = col;
        fill_col[3] *= 0.24;
        if (p.depth == 0) {
            p.scene.item(0, .{ .path = .{
                .commands = cmds.items,
                .fill = .{ .color = fill_col },
            } });
        }
        p.polyline(norm[0..count], plot, col, s.stroke_width);
    }
}

fn drawDonut(spec: *const ChartSpec, p: *Painter, rect: Rect) void {
    if (p.depth > 0) return;
    const arena = p.arena.allocator();
    const pts = spec.series[0].points;
    if (pts.len == 0) return;
    var total: f64 = 0;
    for (pts) |pt| if (isFinite(pt.y) and pt.y > 0) {
        total += pt.y;
    };
    if (!(total > 0)) return;
    const cx = rect.x + rect.w * 0.5;
    const cy = rect.y + rect.h * 0.5;
    const r_out = @min(rect.w, rect.h) * 0.44;
    const r_in = r_out * std.math.clamp(spec.donut_ratio, 0.0, 0.9);
    var angle: f32 = -std.math.pi * 0.5;
    for (pts, 0..) |pt, idx| {
        if (!isFinite(pt.y) or !(pt.y > 0)) continue;
        const sweep: f32 = @floatCast((pt.y / total) * std.math.tau);
        const end = angle + sweep;
        const ox0 = cx + @cos(angle) * r_out;
        const oy0 = cy + @sin(angle) * r_out;
        const ix1 = cx + @cos(end) * r_in;
        const iy1 = cy + @sin(end) * r_in;
        const cmds = arena.alloc(zui.Command, 5) catch return;
        cmds[0] = .{ .move = .{ ox0, oy0 } };
        cmds[1] = .{ .arc = .{
            .center = .{ cx, cy },
            .radius = r_out,
            .from = angle,
            .to = end,
            .clockwise = false,
        } };
        cmds[2] = .{ .line = .{ ix1, iy1 } };
        cmds[3] = .{ .arc = .{
            .center = .{ cx, cy },
            .radius = r_in,
            .from = end,
            .to = angle,
            .clockwise = true,
        } };
        cmds[4] = .close;
        const col = if (spec.colors.len > 0)
            spec.colors[idx % spec.colors.len]
        else
            default_colors[idx % default_colors.len];
        p.scene.item(0, .{ .path = .{ .commands = cmds, .fill = .{ .color = col } } });
        angle = end;
    }
}

test "LinearScale maps, inverts, extends nice bounds, and generates nice ticks" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const s: LinearScale = .{ .domain = .{ 0, 87 }, .range = .{ 0, 100 } };
    try std.testing.expectApproxEqAbs(@as(f32, 50.0), s.map(43.5), 0.01);
    try std.testing.expectApproxEqAbs(@as(f64, 43.5), s.invert(50.0), 0.01);
    const nice = s.nice(5);
    try std.testing.expectEqual(@as(f64, 0), nice.domain[0]);
    try std.testing.expectEqual(@as(f64, 100), nice.domain[1]);
    const ticks = try nice.niceTicks(arena.allocator(), 5);
    try std.testing.expect(ticks.len >= 5);
    try std.testing.expectEqual(@as(f64, 0), ticks[0]);
    try std.testing.expectEqual(@as(f64, 100), ticks[ticks.len - 1]);
}

test "LogScale and TimeScale map, invert, and produce ticks" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const ls: LogScale = .{ .domain = .{ 1, 1000 }, .range = .{ 0, 300 } };
    try std.testing.expectApproxEqAbs(@as(f32, 100.0), ls.map(10), 0.01);
    try std.testing.expectApproxEqAbs(@as(f64, 100.0), ls.invert(200.0), 0.1);
    const lticks = try ls.niceTicks(arena.allocator(), 4);
    try std.testing.expectEqual(@as(usize, 4), lticks.len);

    const ts: TimeScale = .{ .domain_ms = .{ 0, 3_600_000 }, .range = .{ 0, 100 } };
    try std.testing.expectApproxEqAbs(@as(f32, 50.0), ts.map(1_800_000), 0.01);
    try std.testing.expectEqual(@as(i64, 1_800_000), ts.invert(50.0));
    const tticks = try ts.niceTicks(arena.allocator(), 4);
    try std.testing.expect(tticks.len >= 3);
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("00:30", TimeScale.formatTick(1_800_000, 900_000, &buf));
}

test "lttb preserves endpoints and visual spike extrema" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var pts: [100]Point = undefined;
    for (0..100) |i| {
        pts[i] = .{ .x = @floatFromInt(i), .y = if (i == 50) 100.0 else 1.0 };
    }
    const reduced = try lttb(arena.allocator(), &pts, 12);
    try std.testing.expectEqual(@as(usize, 12), reduced.len);
    try std.testing.expectEqual(@as(f64, 0), reduced[0].x);
    try std.testing.expectEqual(@as(f64, 99), reduced[reduced.len - 1].x);
    var kept_spike = false;
    for (reduced) |pt| if (pt.y == 100.0) {
        kept_spike = true;
    };
    try std.testing.expect(kept_spike);
}

test "stackSeries stacks values and nearestPoint finds closest x" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const s0 = [_]f64{ 10, 20, -5 };
    const s1 = [_]f64{ 15, 30, 10 };
    const stacked = try stackSeries(arena.allocator(), &.{ &s0, &s1 });
    try std.testing.expectEqual(@as(f64, 0), stacked[0][0].lo);
    try std.testing.expectEqual(@as(f64, 10), stacked[0][0].hi);
    try std.testing.expectEqual(@as(f64, 10), stacked[1][0].lo);
    try std.testing.expectEqual(@as(f64, 25), stacked[1][0].hi);
    try std.testing.expectEqual(@as(f64, -5), stacked[0][2].lo);

    const norm = try stackSeriesMode(arena.allocator(), &.{ &s0, &s1 }, .normalized);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), norm[1][1].hi, 0.001);

    const pts = [_]Point{ .{ .x = 0, .y = 1 }, .{ .x = 5, .y = 3 }, .{ .x = 12, .y = 2 } };
    try std.testing.expectEqual(@as(?usize, 1), nearestPoint(&pts, 4.2));
    try std.testing.expectEqual(@as(?usize, 2), nearestPoint(&pts, 10.0));

    const spec: ChartSpec = .{
        .kind = .line,
        .series = &.{.{ .label = "CPU", .points = &pts }},
    };
    const cw = spec.customWidget();
    const m = cw.measure.?(cw.context, .{ 320, 180 });
    try std.testing.expectEqual(@as(f32, 320), m[0]);
    try std.testing.expectEqual(@as(f32, 180), m[1]);
}
