// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");

pub const Sample = struct { value: f64, velocity: f64 = 0, done: bool = false };

const Curve = zui.Curve;

pub fn sample(curve: Curve, span: f64, elapsed: f64, from: f64, to: f64, velocity: f64) Sample {
    if (from == to and velocity == 0) return .{ .value = to, .done = true };
    if (elapsed < 0) return .{ .value = from, .velocity = velocity };
    switch (curve) {
        .spring => |sp| {
            const seconds = elapsed / 1000;
            const mass: f64 = sp.mass;
            const omega = @sqrt(sp.stiffness / mass);
            const decay = sp.damping / (2 * mass);
            const gap = from - to;
            const disc = omega * omega - decay * decay;
            var offset: f64 = 0;
            var speed: f64 = 0;
            if (@abs(disc) <= 0.000001 * omega * omega) {
                const b = velocity + omega * gap;
                const att = @exp(-omega * seconds);
                offset = att * (gap + b * seconds);
                speed = att * (velocity - omega * b * seconds);
            } else if (disc > 0) {
                const freq = @sqrt(disc);
                const b = (velocity + decay * gap) / freq;
                const sn = @sin(freq * seconds);
                const cs = @cos(freq * seconds);
                const att = @exp(-decay * seconds);
                offset = att * (gap * cs + b * sn);
                speed = att * ((-decay * gap + freq * b) * cs + (-decay * b - freq * gap) * sn);
            } else {
                const spread = @sqrt(-disc);
                const slow = -decay + spread;
                const fast = -decay - spread;
                const a = (velocity - fast * gap) / (slow - fast);
                const b = gap - a;
                offset = a * @exp(slow * seconds) + b * @exp(fast * seconds);
                speed = a * slow * @exp(slow * seconds) + b * fast * @exp(fast * seconds);
            }
            const rest: [2]f64 = if (@abs(to - from) <= 5) .{ 0.005, 0.01 } else .{ 0.5, 2 };
            const done = @abs(offset) <= rest[0] and @abs(speed) <= rest[1];
            if (done or !std.math.isFinite(offset) or !std.math.isFinite(speed)) {
                return .{ .value = to, .done = true };
            }
            return .{ .value = to + offset, .velocity = speed };
        },
        .decay => |d| {
            const ended = elapsed >= @max(0, span) or d.time_constant_ms <= 0;
            if (ended) return .{ .value = to, .done = true };
            const constant: f64 = d.time_constant_ms;
            const att = @exp(-elapsed / constant);
            const speed = (to - from) * att * 1000 / constant;
            return .{ .value = to + (from - to) * att, .velocity = speed };
        },
        .cubic => |control| {
            if (elapsed >= @max(0, span)) return .{ .value = to, .done = true };
            const c: [4]f64 = .{ control[0], control[1], control[2], control[3] };
            const x = std.math.clamp(elapsed / span, 0, 1);
            const before = @max(0, x - 0.0001);
            const after = @min(1, x + 0.0001);
            const slope = (bezier(c, after) - bezier(c, before)) / (after - before);
            const delta = to - from;
            const speed = delta * slope * 1000 / span;
            return .{ .value = from + delta * bezier(c, x), .velocity = speed };
        },
    }
}

fn bezier(c: [4]f64, x: f64) f64 {
    var lower: f64 = 0;
    var upper: f64 = 1;
    var t = std.math.clamp(x, 0, 1);
    for (0..12) |_| {
        const i = 1 - t;
        const sx = 3 * i * i * t * c[0] + 3 * i * t * t * c[2] + t * t * t;
        const slope = 3 * i * i * c[0] + 6 * i * t * (c[2] - c[0]) + 3 * t * t * (1 - c[2]);
        if (@abs(sx - x) <= 0.000001) break;
        if (sx < x) lower = t else upper = t;
        const next = if (@abs(slope) > 0.000001) t - (sx - x) / slope else lower;
        t = if (next > lower and next < upper) next else (lower + upper) * 0.5;
    }
    const i = 1 - t;
    return 3 * i * i * t * c[1] + 3 * i * t * t * c[3] + t * t * t;
}

pub const Track = struct {
    curve: Curve = .{ .cubic = .{ 0, 0, 1, 1 } },
    start_ns: u64 = 0,
    duration_ms: f32 = 0,
    from: [2]f32,
    velocity: [2]f32 = .{ 0, 0 },
    to: [2]f32,
    repeat: u16 = 1,
    alternate: bool = false,

    pub const State = struct { value: [2]f32, velocity: [2]f32, done: bool };

    pub fn rest(property: zui.Property) Track {
        const value: [2]f32 = if (property == .translation) .{ 0, 0 } else .{ 1, 1 };
        return .{ .from = value, .to = value };
    }

    pub fn at(t: Track, now_ns: u64) State {
        const gap: i64 = @bitCast(now_ns -% t.start_ns);
        var elapsed = @as(f64, @floatFromInt(gap)) / 1e6;
        var from = t.from;
        var to = t.to;
        var velocity = t.velocity;
        var looping = false;
        const span: f64 = t.duration_ms;
        if (t.repeat != 1 and span > 0 and elapsed > 0) {
            const cycle = @floor(elapsed / span);
            const last: f64 = @floatFromInt(t.repeat);
            looping = t.repeat == 0 or cycle < last;
            const turn = if (looping) cycle else last - 1;
            elapsed = if (looping) elapsed - cycle * span else span;
            if (t.alternate and @mod(turn, 2) == 1) std.mem.swap([2]f32, &from, &to);
            if (turn > 0) velocity = .{ 0, 0 };
        }
        var state: State = .{ .value = undefined, .velocity = undefined, .done = !looping };
        for (0..2) |axis| {
            const s = sample(t.curve, span, elapsed, from[axis], to[axis], velocity[axis]);
            state.value[axis] = @floatCast(s.value);
            state.velocity[axis] = @floatCast(s.velocity);
            state.done = state.done and s.done;
        }
        return state;
    }

    pub fn go(t: *Track, now_ns: u64, m: zui.Motion) void {
        const s = t.at(now_ns);
        t.* = .{
            .curve = m.curve,
            .start_ns = now_ns + @as(u64, @intFromFloat(@max(0, m.delay_ms) * 1e6)),
            .duration_ms = m.duration_ms,
            .from = m.from orelse s.value,
            .velocity = s.velocity,
            .to = m.to,
            .repeat = m.repeat,
            .alternate = m.alternate,
        };
    }

    pub fn settle(t: *Track) void {
        if (t.alternate and t.repeat % 2 == 0) t.to = t.from;
        t.from = t.to;
        t.velocity = .{ 0, 0 };
        t.repeat = 1;
    }

    pub fn rested(t: Track) bool {
        return t.velocity[0] == 0 and t.velocity[1] == 0 and std.meta.eql(t.from, t.to);
    }

    pub fn still(t: Track, property: zui.Property) bool {
        return t.rested() and std.meta.eql(t.to, rest(property).to);
    }
};

const even: Curve = .{ .cubic = .{ 0, 0, 1, 1 } };
const glide: Curve = .{ .decay = .{ .time_constant_ms = 70 } };

test "a straight cubic sample reaches half the way at half the time" {
    const half = sample(even, 100, 50, 0, 10, 0);
    try std.testing.expectApproxEqAbs(@as(f64, 5), half.value, 0.001);
    try std.testing.expect(!half.done);
    try std.testing.expectEqual(@as(f64, 0), sample(even, 100, -1, 0, 10, 0).value);
    const end = sample(even, 100, 100, 0, 10, 0);
    try std.testing.expectEqual(@as(f64, 10), end.value);
    try std.testing.expect(end.done);
}

test "a sample with the same start and end is done unless it has a velocity" {
    const rest = sample(glide, 700, 10, 4, 4, 0);
    try std.testing.expect(rest.done);
    try std.testing.expectEqual(@as(f64, 4), rest.value);
    try std.testing.expect(!sample(glide, 700, 10, 4, 4, 5).done);
}

test "a decay sample falls by its time constant and ends at its duration" {
    const decay: Curve = .{ .decay = .{ .time_constant_ms = 100 } };
    const kept = std.math.exp(@as(f64, -1));
    try std.testing.expectEqual(@as(f64, 0), sample(decay, 1000, 0, 0, 10, 0).value);
    const middle = sample(decay, 1000, 100, 0, 10, 0);
    try std.testing.expectApproxEqAbs(10 - 10 * kept, middle.value, 0.0001);
    const end = sample(decay, 1000, 1000, 0, 10, 0);
    try std.testing.expect(end.done);
    try std.testing.expectEqual(@as(f64, 10), end.value);
}

test "a critically damped spring starts at its origin and settles on its target" {
    const spring: Curve = .{ .spring = .{ .stiffness = 100, .damping = 20, .mass = 1 } };
    const start = sample(spring, 0, 0, 0, 10, 0);
    try std.testing.expectApproxEqAbs(@as(f64, 0), start.value, 0.0001);
    try std.testing.expect(!start.done);
    const middle = sample(spring, 0, 100, 0, 10, 0);
    try std.testing.expect(middle.value > 0 and middle.value < 10);
    try std.testing.expect(!middle.done);
    const end = sample(spring, 0, 5000, 0, 10, 0);
    try std.testing.expect(end.done);
    try std.testing.expectEqual(@as(f64, 10), end.value);
}

test "a new motion in flight keeps the value and the velocity" {
    const spring: Curve = .{ .spring = .{ .stiffness = 170, .damping = 12, .mass = 1 } };
    var t = Track.rest(.translation);
    t.go(0, .{ .property = .translation, .to = .{ 100, 40 }, .duration_ms = 0, .curve = spring });
    const now = 80 * std.time.ns_per_ms;
    const before = t.at(now);
    t.go(now, .{ .property = .translation, .to = .{ -50, 0 }, .duration_ms = 0, .curve = spring });
    const after = t.at(now);
    for (0..2) |axis| {
        try std.testing.expectApproxEqAbs(before.value[axis], after.value[axis], 0.001);
        try std.testing.expectApproxEqAbs(before.velocity[axis], after.velocity[axis], 0.01);
    }
    try std.testing.expect(!after.done);
}

test "an alternate track goes back on odd cycles and ends where its count says" {
    const ms = std.time.ns_per_ms;
    var t = Track.rest(.scale);
    const level: zui.Motion = .{
        .property = .scale,
        .to = .{ 1, 0.3 },
        .from = .{ 1, 1 },
        .duration_ms = 100,
        .curve = even,
        .repeat = 2,
        .alternate = true,
    };
    t.go(0, level);
    try std.testing.expectApproxEqAbs(@as(f32, 0.65), t.at(50 * ms).value[1], 0.001);
    try std.testing.expect(!t.at(50 * ms).done);
    try std.testing.expectApproxEqAbs(@as(f32, 0.65), t.at(150 * ms).value[1], 0.001);
    try std.testing.expect(!t.at(150 * ms).done);
    const end = t.at(250 * ms);
    try std.testing.expect(end.done);
    try std.testing.expectApproxEqAbs(@as(f32, 1), end.value[1], 0.001);
    t.settle();
    try std.testing.expect(t.still(.scale));
}

test "a track that repeats for ever is never done" {
    const ms = std.time.ns_per_ms;
    var t = Track.rest(.scale);
    const level: zui.Motion = .{
        .property = .scale,
        .to = .{ 1, 0.3 },
        .duration_ms = 100,
        .curve = even,
        .repeat = 0,
        .alternate = true,
    };
    t.go(0, level);
    try std.testing.expect(!t.at(10_000 * ms).done);
    try std.testing.expectApproxEqAbs(@as(f32, 1), t.at(10_000 * ms).value[1], 0.001);
}
