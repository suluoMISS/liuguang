// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const types = @import("../types.zig");
const tokens = @import("../tokens.zig");
const paint = @import("../paint/paint.zig");
const zui = @import("zui");
const Rect = @import("../units.zig").Rect;
const Motion = types.Motion;
const Style = types.Style;
const Timeline = types.TransformTimeline;

pub const Sample = zui.Sample;

pub const linear: types.Transition = .{
    .cubic = .{ .duration_ms = 0, .control = .{ 0, 0, 1, 1 } },
};

pub fn ease(duration: f64, control: [4]f64) types.Transition {
    return .{ .cubic = .{ .duration_ms = duration, .control = control } };
}

pub const glide: types.Transition =
    .{ .decay = .{ .time_constant_ms = 40, .duration_ms = 400 } };

pub fn sample(t: types.Transition, elapsed: f64, from: f64, to: f64, velocity: f64) Sample {
    return zui.sample(paint.curveOf(t), paint.spanOf(t), elapsed, from, to, velocity);
}

pub const Track = struct {
    transition: types.Transition = linear,
    at: f64 = 0,
    from: f64 = 0,
    to: f64 = 0,
    velocity: f64 = 0,
    active: bool = false,

    pub fn get(t: *Track, now: f64) Sample {
        if (!t.active) return .{ .value = t.to, .done = true };
        const s = sample(t.transition, now - t.at, t.from, t.to, t.velocity);
        if (s.done) t.active = false;
        return s;
    }

    pub fn go(t: *Track, now: f64, transition: types.Transition, to: f64, on: bool) void {
        const s = t.get(now);
        t.* = .{
            .transition = transition,
            .at = now,
            .from = s.value,
            .to = to,
            .velocity = s.velocity,
            .active = on,
        };
    }
};

pub const Pose = struct {
    rect: Rect,
    translation: [2]f32,
    scale: [2]f32,
    opacity: f32,
    tone: [2]f32,
    z: i32,
    active: u8,
    fresh: u8,
};

const by_place: u8 = 1;
const by_size: u8 = 2;
const by_presence: u8 = 4;
const by_line: u8 = 8;
const by_hover: u8 = 16;
pub const far_ms: f64 = 1e15;
const css_ease = tokens.motion.css;
pub const Moment = struct { now: f64, reduced: bool = false, hovered: bool = false };

pub const Sink = struct {
    gpa: std.mem.Allocator,
    list: *std.ArrayList(paint.Motion),
    tags: [2]u32 = .{ 0, 0 },
    at_ns: u64,
};

const Look = struct {
    move: [2]f32 = .{ 0, 0 },
    scale: [2]f32 = .{ 1, 1 },
    opacity: f32 = 1,
    tone: [2]f32 = .{ 1, 1 },
};

pub fn lookOf(p: Pose, goal: Pose) Look {
    const x = p.rect.x + p.translation[0] - goal.rect.x - goal.translation[0];
    const y = p.rect.y + p.translation[1] - goal.rect.y - goal.translation[1];
    return .{ .move = .{ x, y }, .scale = p.scale, .opacity = p.opacity, .tone = p.tone };
}

pub const State = struct {
    ready: bool = false,
    exiting: bool = false,
    hovered: bool = false,
    cpu: bool = false,
    sent: Look = .{},
    layout: [4]Track = @splat(.{}),
    presence: [4]Track = @splat(.{}),
    opacity: Track = .{},
    hover: Track = .{},
    line_key: f64 = std.math.nan(f64),
    line_at: f64 = 0,
    looped: bool = false,

    pub fn step(s: *State, m: *const Motion, style: *const Style, target: Rect, when: Moment) Pose {
        const now = when.now;
        const reduced = when.reduced;
        const hovered = when.hovered;
        var fresh: u8 = 0;
        const goal = [4]f64{ target.x, target.y, target.w, target.h };
        for (&s.layout, goal, 0..) |*t, g, k| {
            if (!s.ready) {
                t.* = .{ .to = g };
            } else if (t.to != g) {
                t.go(now, m.layout orelse linear, g, m.layout != null and !reduced);
                fresh |= if (k < 2) by_place else by_size;
            }
        }
        if (!s.ready or m.exiting != s.exiting) {
            fresh |= by_presence;
            const entry = if (m.exiting) m.exit else m.enter;
            const rest = [4]f64{ 0, 0, 1, 1 };
            var from = rest;
            var to = rest;
            var lo: f64 = 1;
            var hi: f64 = 1;
            if (entry) |e| {
                const away = [4]f64{ e.translation[0], e.translation[1], e.scale[0], e.scale[1] };
                if (m.exiting) {
                    to = away;
                    hi = e.opacity;
                } else {
                    from = away;
                    lo = e.opacity;
                }
            }
            if (s.ready) {
                for (&s.presence, &from) |*t, *f| f.* = t.get(now).value;
                lo = s.opacity.get(now).value;
            }
            const on = entry != null and !reduced;
            const tr = if (entry) |e| e.transition else linear;
            const delay = if (entry) |e| e.delay_ms else 0;
            const start = now + delay;
            for (&s.presence, from, to) |*t, f, g| {
                t.* = .{ .transition = tr, .at = start, .from = f, .to = g, .active = on };
            }
            const control: [4]f64 = switch (tr) {
                .cubic => |cu| cu.control,
                else => css_ease,
            };
            const span = if (entry) |e| e.opacity_duration_ms else 0;
            const fading = ease(span, control);
            s.opacity = .{ .transition = fading, .at = start, .from = lo, .to = hi, .active = on };
        }
        s.ready = true;
        s.exiting = m.exiting;
        var active: u8 = 0;
        var cur: [4]f64 = undefined;
        var pres: [4]f64 = undefined;
        for (&s.layout, &cur, 0..) |*t, *v, k| {
            const q = t.get(now);
            v.* = q.value;
            if (!q.done) active |= if (k < 2) by_place else by_size;
        }
        for (&s.presence, &pres) |*t, *v| {
            const q = t.get(now);
            v.* = q.value;
            if (!q.done) active |= by_presence;
        }
        const oq = s.opacity.get(now);
        if (!oq.done) active |= by_presence;
        var move = style.translation orelse [2]f32{ 0, 0 };
        var scale = style.scale orelse [2]f32{ 1, 1 };
        if (m.timeline) |tl| {
            if (tl.start_ms != s.line_key) {
                s.line_key = tl.start_ms;
                s.line_at = now;
                fresh |= by_line;
            }
            var gone = now - s.line_at - tl.delay_ms;
            const span = paint.spanOf(tl.transition);
            const looping = tl.repeat != 1 and tl.scale and span > 0;
            const back = tl.alternate and tl.repeat % 2 == 0;
            const rest = if (looping and back and tl.repeat != 0) tl.from else tl.to;
            var flip = false;
            var going = false;
            var over = false;
            if (looping and gone > span) {
                const cycle = @floor(gone / span);
                const last: f64 = @floatFromInt(tl.repeat);
                going = tl.repeat == 0 or cycle < last;
                over = !going;
                if (going) {
                    gone -= cycle * span;
                    flip = tl.alternate and @mod(cycle, 2) == 1;
                }
            }
            const out = if (tl.scale) &scale else &move;
            for (0..2) |a| {
                const from = if (flip) tl.to[a] else tl.from[a];
                const to = if (flip) tl.from[a] else tl.to[a];
                const q = sample(tl.transition, gone, from, to, 0);
                const seen: f32 = if (over) rest[a] else @floatCast(q.value);
                out[a] = if (reduced) rest[a] else seen;
                if (!reduced and (going or (!q.done and !over))) active |= by_line;
            }
        }
        const want = hovered and m.hover != null;
        if (want != s.hovered) {
            fresh |= by_hover;
            s.hovered = want;
            const given = if (m.hover) |h| h.ease orelse ease(h.duration_ms, css_ease) else linear;
            s.hover.go(now, if (reduced) linear else given, if (want) 1 else 0, true);
            if (want) s.hover.from = @max(s.hover.from, 0.5);
        }
        const hq = s.hover.get(now);
        if (!hq.done) active |= by_hover;
        const hv: f32 = @floatCast(hq.value);
        var opacity: f32 = @floatCast(oq.value);
        var z = if (style.paint) |p| p.z_index else 0;
        var tone = [2]f32{ 1, 1 };
        if (m.hover) |h| {
            for (0..2) |a| {
                const rest: f32 = if (h.translation) |t| t[a] else 0;
                move[a] += @as(f32, @floatCast(pres[a])) + rest * (1 - hv);
                const size: f32 = @floatCast(@max(1, cur[a + 2]));
                const grown: f32 = @floatCast(pres[a + 2]);
                scale[a] *= grown * (1 + h.grow[a] / size * hv);
            }
            if (h.opacity) |o| opacity *= o[0] + (o[1] - o[0]) * hv;
            for (&tone, [2]f32{ h.saturation, h.brightness }) |*v, lit| v.* = 1 + (lit - 1) * hv;
            if (s.hovered) z = h.z_index;
        } else for (0..2) |a| {
            move[a] += @floatCast(pres[a]);
            scale[a] *= @floatCast(pres[a + 2]);
        }
        const wide: f32 = @floatCast(@max(0, cur[2]));
        const tall: f32 = @floatCast(@max(0, cur[3]));
        const left: f32 = @floatCast(cur[0]);
        const top: f32 = @floatCast(cur[1]);
        const rect: Rect = .{ .x = left, .y = top, .w = wide, .h = tall };
        return .{
            .rect = rect,
            .translation = move,
            .scale = scale,
            .opacity = std.math.clamp(opacity, 0, 1),
            .tone = tone,
            .z = z,
            .active = active,
            .fresh = fresh,
        };
    }

    pub fn view(
        s: *const State,
        m: *const Motion,
        style: *const Style,
        now: f64,
        reduced: bool,
    ) Pose {
        var copy: State = .{
            .ready = s.ready,
            .exiting = s.exiting,
            .hovered = s.hovered,
            .cpu = s.cpu,
            .sent = s.sent,
            .layout = s.layout,
            .presence = s.presence,
            .opacity = s.opacity,
            .hover = s.hover,
            .line_key = s.line_key,
            .line_at = s.line_at,
            .looped = s.looped,
        };
        const target: Rect = .{
            .x = @floatCast(s.layout[0].to),
            .y = @floatCast(s.layout[1].to),
            .w = @floatCast(s.layout[2].to),
            .h = @floatCast(s.layout[3].to),
        };
        const when: Moment = .{ .now = now, .reduced = reduced, .hovered = s.hovered };
        return copy.step(m, style, target, when);
    }

    pub fn send(s: *State, m: *const Motion, pose: [2]Pose, sink: Sink) bool {
        const now = @as(f64, @floatFromInt(sink.at_ns)) / 1e6;
        const at = lookOf(pose[0], pose[1]);
        const end = lookOf(pose[1], pose[1]);
        const active = pose[0].active;
        const one = @popCount(active) == 1 and active != by_size;
        const kept = std.meta.eql(end, s.sent);
        if (!s.cpu and active == 0) {
            if (!kept or s.looped) s.put(sink, .{ end, end }, .{ .{}, .{} }, now, null);
            s.looped = false;
            return s.cpu;
        }
        if (!s.cpu and one and pose[0].fresh == 0 and kept and !s.looped) return false;
        if (m.timeline) |tl| if (tl.repeat != 1 and tl.scale and active == by_line) {
            var a = end;
            var b = end;
            a.scale = tl.from;
            b.scale = tl.to;
            const loop: Track = .{ .transition = tl.transition, .at = s.line_at + tl.delay_ms };
            s.put(sink, .{ a, b }, .{ loop, loop }, now, tl);
            s.looped = true;
            return false;
        };
        const line: Track = .{
            .transition = if (m.timeline) |tl| tl.transition else linear,
            .at = s.line_at,
        };
        const tracks: [2]Track = switch (active) {
            by_place => .{ s.layout[0], s.layout[0] },
            by_presence => .{ s.presence[0], s.opacity },
            by_line => .{ line, line },
            else => .{ s.hover, s.hover },
        };
        const smooth = active == by_place or active == by_hover or tracks[0].transition == .cubic;
        if (!s.cpu and one and pose[0].fresh == active and smooth) {
            s.put(sink, .{ at, end }, tracks, now, null);
            return s.cpu;
        }
        s.cpu = active != 0;
        s.put(sink, .{ at, at }, .{ .{}, .{} }, now, null);
        return s.cpu;
    }

    fn put(s: *State, sink: Sink, ends: [2]Look, tracks: [2]Track, now: f64, tl: ?Timeline) void {
        const at = ends[0];
        const to = ends[1];
        const fade = [2][2]f32{ @splat(at.opacity), @splat(to.opacity) };
        const tone = [2][2]f32{ at.tone, to.tone };
        const pairs = [4][2][2]f32{ .{ at.move, to.move }, .{ at.scale, to.scale }, fade, tone };
        const curves = [4]Track{ tracks[0], tracks[0], tracks[1], tracks[0] };
        const properties = [4]paint.Property{ .translation, .scale, .opacity, .tone };
        const plain: Look = .{};
        const tones = [3][2]f32{ at.tone, to.tone, s.sent.tone };
        const count: usize = if (std.meta.eql(tones, @splat(plain.tone))) 3 else 4;
        for (pairs[0..count], properties[0..count], curves[0..count]) |pair, property, track| {
            const wait = track.at - now;
            const loop = if (property == .scale) tl else null;
            const early: u64 = if (loop != null and wait < 0) @intFromFloat(-wait * 1e6) else 0;
            const made: paint.Motion = .{
                .tag = sink.tags[@intFromBool(property == .scale)],
                .property = property,
                .from = pair[0],
                .to = pair[1],
                .delay_ms = @floatCast(@max(0, wait)),
                .transition = track.transition,
                .repeat = if (loop) |l| l.repeat else 1,
                .alternate = if (loop) |l| l.alternate else false,
                .at_ns = sink.at_ns -| early,
            };
            sink.list.append(sink.gpa, made) catch {
                s.cpu = true;
                return;
            };
        }
        s.sent = to;
    }
};

const still: types.Motion = .{};
const calm: types.Style = .{};
const frame: Rect = .{ .x = 0, .y = 0, .w = 100, .h = 50 };
const even = ease(100, .{ 0, 0, 1, 1 });

fn sinkOf(list: *std.ArrayList(paint.Motion), ms: u64) Sink {
    const at = ms * std.time.ns_per_ms;
    return .{ .gpa = std.testing.allocator, .list = list, .tags = .{ 1, 2 }, .at_ns = at };
}

test "the first step of a node sends no motion" {
    var list: std.ArrayList(paint.Motion) = .empty;
    defer list.deinit(std.testing.allocator);
    var s: State = .{};
    const pose = s.step(&still, &calm, frame, .{ .now = 0 });
    const goal = s.view(&still, &calm, far_ms, false);
    try std.testing.expect(!s.send(&still, .{ pose, goal }, sinkOf(&list, 0)));
    try std.testing.expectEqual(@as(usize, 0), list.items.len);
}

test "a layout move sends one slide to the new place and the offset follows it" {
    var list: std.ArrayList(paint.Motion) = .empty;
    defer list.deinit(std.testing.allocator);
    var moving = still;
    moving.layout = even;
    var s: State = .{};
    _ = s.step(&moving, &calm, frame, .{ .now = 0 });
    const moved: Rect = .{ .x = 40, .y = 0, .w = 100, .h = 50 };
    const pose = s.step(&moving, &calm, moved, .{ .now = 10 });
    const goal = s.view(&moving, &calm, far_ms, false);
    try std.testing.expect(!s.send(&moving, .{ pose, goal }, sinkOf(&list, 10)));
    try std.testing.expectEqual(@as(usize, 3), list.items.len);
    try std.testing.expectEqual(paint.Property.translation, list.items[0].property);
    try std.testing.expectEqual([2]f32{ -40, 0 }, list.items[0].from.?);
    try std.testing.expectEqual([2]f32{ 0, 0 }, list.items[0].to);
    try std.testing.expectEqual(@as(u32, 2), list.items[1].tag);
    const half = lookOf(s.view(&moving, &calm, 60, false), goal);
    try std.testing.expectApproxEqAbs(@as(f32, -20), half.move[0], 0.01);
}

test "a size change and two motions at the same time are set by the processor each frame" {
    var list: std.ArrayList(paint.Motion) = .empty;
    defer list.deinit(std.testing.allocator);
    var moving = still;
    moving.layout = even;
    var s: State = .{};
    _ = s.step(&moving, &calm, frame, .{ .now = 0 });
    const wide: Rect = .{ .x = 0, .y = 0, .w = 200, .h = 50 };
    const pose = s.step(&moving, &calm, wide, .{ .now = 10 });
    const goal = s.view(&moving, &calm, far_ms, false);
    try std.testing.expect(s.send(&moving, .{ pose, goal }, sinkOf(&list, 10)));
    try std.testing.expectEqual(@as(f32, 100), pose.rect.w);
    try std.testing.expectEqual(@as(f64, 0), list.items[0].transition.cubic.duration_ms);
    const end = s.step(&moving, &calm, wide, .{ .now = 200 });
    try std.testing.expect(!s.send(&moving, .{ end, goal }, sinkOf(&list, 200)));
    try std.testing.expect(!s.cpu);
}

test "a straight cubic sample reaches half the way at half the time" {
    const half = sample(even, 50, 0, 10, 0);
    try std.testing.expectApproxEqAbs(@as(f64, 5), half.value, 0.001);
    try std.testing.expect(!half.done);
    try std.testing.expectEqual(@as(f64, 0), sample(even, -1, 0, 10, 0).value);
    const end = sample(even, 100, 0, 10, 0);
    try std.testing.expectEqual(@as(f64, 10), end.value);
    try std.testing.expect(end.done);
}

test "a sample with the same start and end is done unless it has a velocity" {
    const rest = sample(glide, 10, 4, 4, 0);
    try std.testing.expect(rest.done);
    try std.testing.expectEqual(@as(f64, 4), rest.value);
    try std.testing.expect(!sample(glide, 10, 4, 4, 5).done);
}

test "a decay sample falls by its time constant and ends at its duration" {
    const decay: types.Transition = .{ .decay = .{ .time_constant_ms = 100, .duration_ms = 1000 } };
    const kept = std.math.exp(@as(f64, -1));
    try std.testing.expectEqual(@as(f64, 0), sample(decay, 0, 0, 10, 0).value);
    try std.testing.expectApproxEqAbs(10 - 10 * kept, sample(decay, 100, 0, 10, 0).value, 0.0001);
    const end = sample(decay, 1000, 0, 10, 0);
    try std.testing.expect(end.done);
    try std.testing.expectEqual(@as(f64, 10), end.value);
}

test "a critically damped spring starts at its origin and settles on its target" {
    const spring: types.Transition = .{ .spring = .{ .stiffness = 100, .damping = 20, .mass = 1 } };
    const start = sample(spring, 0, 0, 10, 0);
    try std.testing.expectApproxEqAbs(@as(f64, 0), start.value, 0.0001);
    try std.testing.expect(!start.done);
    const middle = sample(spring, 100, 0, 10, 0);
    try std.testing.expect(middle.value > 0 and middle.value < 10);
    try std.testing.expect(!middle.done);
    const end = sample(spring, 5000, 0, 10, 0);
    try std.testing.expect(end.done);
    try std.testing.expectEqual(@as(f64, 10), end.value);
}

test "a track moves to a new goal and then rests" {
    var t: Track = .{};
    try std.testing.expectEqual(@as(f64, 0), t.get(0).value);
    t.go(0, even, 10, true);
    try std.testing.expectApproxEqAbs(@as(f64, 5), t.get(50).value, 0.001);
    try std.testing.expect(t.active);
    try std.testing.expect(t.get(100).done);
    try std.testing.expect(!t.active);
    try std.testing.expectEqual(@as(f64, 10), t.get(500).value);
}

test "a track without motion jumps to its goal" {
    var t: Track = .{};
    t.go(0, even, 7, false);
    const s = t.get(0);
    try std.testing.expectEqual(@as(f64, 7), s.value);
    try std.testing.expect(s.done);
}

test "a track which gets a new goal in flight starts from its current value" {
    var t: Track = .{};
    t.go(0, even, 10, true);
    t.go(50, even, 0, true);
    try std.testing.expectApproxEqAbs(@as(f64, 5), t.get(50).value, 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 3.75), t.get(75).value, 0.01);
}

test "the first step of a node puts it at its target and rests" {
    var s: State = .{};
    const pose = s.step(&still, &calm, frame, .{ .now = 0 });
    try std.testing.expectEqual(frame, pose.rect);
    try std.testing.expectEqual([2]f32{ 0, 0 }, pose.translation);
    try std.testing.expectEqual([2]f32{ 1, 1 }, pose.scale);
    try std.testing.expectEqual(@as(f32, 1), pose.opacity);
    try std.testing.expectEqual(@as(i32, 0), pose.z);
    try std.testing.expectEqual(@as(u8, 0), pose.active);
}

test "a layout motion glides a node to its new place" {
    var moving = still;
    moving.layout = even;
    var s: State = .{};
    _ = s.step(&moving, &calm, frame, .{ .now = 0 });
    const moved: Rect = .{ .x = 40, .y = 0, .w = 100, .h = 50 };
    const first = s.step(&moving, &calm, moved, .{ .now = 10 });
    try std.testing.expectEqual(@as(f32, 0), first.rect.x);
    try std.testing.expect(first.active != 0);
    const half = s.step(&moving, &calm, moved, .{ .now = 60 });
    try std.testing.expectApproxEqAbs(@as(f32, 20), half.rect.x, 0.01);
    const end = s.step(&moving, &calm, moved, .{ .now = 200 });
    try std.testing.expectEqual(@as(f32, 40), end.rect.x);
    try std.testing.expectEqual(@as(u8, 0), end.active);
}

test "reduced motion moves a node to its new place at once" {
    var moving = still;
    moving.layout = even;
    var s: State = .{};
    _ = s.step(&moving, &calm, frame, .{ .now = 0, .reduced = true });
    const moved: Rect = .{ .x = 40, .y = 0, .w = 100, .h = 50 };
    const pose = s.step(&moving, &calm, moved, .{ .now = 10, .reduced = true });
    try std.testing.expectEqual(@as(f32, 40), pose.rect.x);
    try std.testing.expectEqual(@as(u8, 0), pose.active);
}

test "an entrance moves a node in and fades it up" {
    var entering = still;
    entering.enter = .{
        .start_ms = null,
        .delay_ms = 0,
        .translation = .{ 20, 0 },
        .scale = .{ 1, 1 },
        .opacity = 0,
        .transition = even,
        .opacity_duration_ms = 100,
    };
    var s: State = .{};
    const first = s.step(&entering, &calm, frame, .{ .now = 0 });
    try std.testing.expectEqual(@as(f32, 20), first.translation[0]);
    try std.testing.expectEqual(@as(f32, 0), first.opacity);
    try std.testing.expect(first.active != 0);
    const half = s.step(&entering, &calm, frame, .{ .now = 50 });
    try std.testing.expectApproxEqAbs(@as(f32, 10), half.translation[0], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), half.opacity, 0.01);
    const end = s.step(&entering, &calm, frame, .{ .now = 100 });
    try std.testing.expectEqual(@as(f32, 0), end.translation[0]);
    try std.testing.expectEqual(@as(f32, 1), end.opacity);
    try std.testing.expectEqual(@as(u8, 0), end.active);
}

test "a hover grows and tones a node on its ease and lifts its z order" {
    var hovering = still;
    hovering.hover = .{
        .grow = .{ 10, 10 },
        .duration_ms = 0,
        .saturation = 1,
        .brightness = 1.2,
        .z_index = 5,
        .ancestor = false,
        .opacity = null,
        .translation = null,
        .ease = even,
    };
    var s: State = .{};
    const rest = s.step(&hovering, &calm, frame, .{ .now = 0 });
    try std.testing.expectEqual(@as(i32, 0), rest.z);
    try std.testing.expectEqual([2]f32{ 1, 1 }, rest.scale);
    try std.testing.expectEqual([2]f32{ 1, 1 }, rest.tone);
    const start = s.step(&hovering, &calm, frame, .{ .now = 10, .hovered = true });
    try std.testing.expectEqual(@as(i32, 5), start.z);
    try std.testing.expect(start.active != 0);
    var list: std.ArrayList(paint.Motion) = .empty;
    defer list.deinit(std.testing.allocator);
    const goal = s.view(&hovering, &calm, far_ms, false);
    _ = s.send(&hovering, .{ start, goal }, sinkOf(&list, 10));
    try std.testing.expectEqual(paint.Property.tone, list.items[3].property);
    try std.testing.expectApproxEqAbs(@as(f32, 1.2), list.items[3].to[1], 0.001);
    const half = s.step(&hovering, &calm, frame, .{ .now = 60, .hovered = true });
    try std.testing.expectApproxEqAbs(@as(f32, 1.15), half.tone[1], 0.001);
    const full = s.step(&hovering, &calm, frame, .{ .now = 110, .hovered = true });
    try std.testing.expectApproxEqAbs(@as(f32, 1.1), full.scale[0], 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.2), full.scale[1], 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.2), full.tone[1], 0.001);
    try std.testing.expectEqual(@as(u8, 0), full.active);
}

const straight: [4]f64 = .{ 0, 0, 1, 1 };
const swing: types.Transition = .{ .cubic = .{ .duration_ms = 100, .control = straight } };
const level: Timeline = .{
    .start_ms = 0,
    .from = .{ 1, 0 },
    .to = .{ 1, 1 },
    .transition = swing,
    .delay_ms = -30,
    .repeat = 0,
    .alternate = true,
    .scale = true,
};

test "a repeating scale timeline runs back every second cycle and rests full when reduced" {
    var s: State = .{};
    var looping = still;
    looping.timeline = level;
    _ = s.step(&looping, &calm, frame, .{ .now = 0 });
    const back = s.step(&looping, &calm, frame, .{ .now = 120 });
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), back.scale[1], 0.05);
    try std.testing.expect(back.active & by_line != 0);
    const rested = s.step(&looping, &calm, frame, .{ .now = 120, .reduced = true });
    try std.testing.expectEqual(@as(f32, 1), rested.scale[1]);
}

test "a repeating scale timeline goes to the GPU once per send with its phase" {
    var list: std.ArrayList(paint.Motion) = .empty;
    defer list.deinit(std.testing.allocator);
    var s: State = .{};
    var looping = still;
    looping.timeline = level;
    const pose = s.step(&looping, &calm, frame, .{ .now = 1000 });
    const goal = s.view(&looping, &calm, 1000, false);
    const sink: Sink = .{ .gpa = std.testing.allocator, .list = &list, .at_ns = 1_000_000_000 };
    try std.testing.expect(!s.send(&looping, .{ pose, goal }, sink));
    const scaled = for (list.items) |made| {
        if (made.property == .scale) break made;
    } else return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u16, 0), scaled.repeat);
    try std.testing.expect(scaled.alternate);
    try std.testing.expectEqual(@as(u64, 970_000_000), scaled.at_ns);
    const plain = for (list.items) |made| {
        if (made.property == .translation) break made;
    } else return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u16, 1), plain.repeat);
}

test "a sent loop that stops under reduced motion is put at rest once" {
    var list: std.ArrayList(paint.Motion) = .empty;
    defer list.deinit(std.testing.allocator);
    var s: State = .{};
    var looping = still;
    looping.timeline = level;
    const pose = s.step(&looping, &calm, frame, .{ .now = 1000 });
    const goal = s.view(&looping, &calm, 1000, false);
    try std.testing.expect(!s.send(&looping, .{ pose, goal }, sinkOf(&list, 1000)));
    try std.testing.expect(s.looped);
    list.clearRetainingCapacity();
    const rested = s.step(&looping, &calm, frame, .{ .now = 1100, .reduced = true });
    const rest_goal = s.view(&looping, &calm, 1100, true);
    try std.testing.expectEqual(@as(u8, 0), rested.active);
    try std.testing.expect(!s.send(&looping, .{ rested, rest_goal }, sinkOf(&list, 1100)));
    try std.testing.expect(!s.looped);
    try std.testing.expectEqual(@as(usize, 3), list.items.len);
    for (list.items) |made| {
        try std.testing.expectEqual(@as(u16, 1), made.repeat);
        try std.testing.expectEqual(made.to, made.from.?);
    }
    try std.testing.expectEqual([2]f32{ 1, 1 }, list.items[1].to);
}

test "a loop sent while its node is hidden is sent again when the node is shown" {
    var list: std.ArrayList(paint.Motion) = .empty;
    defer list.deinit(std.testing.allocator);
    var s: State = .{};
    var looping = still;
    looping.timeline = level;
    const pose = s.step(&looping, &calm, frame, .{ .now = 1000 });
    const goal = s.view(&looping, &calm, 1000, false);
    try std.testing.expect(!s.send(&looping, .{ pose, goal }, sinkOf(&list, 1000)));
    list.clearRetainingCapacity();
    const again = s.step(&looping, &calm, frame, .{ .now = 1016 });
    const later = s.view(&looping, &calm, 1016, false);
    try std.testing.expect(!s.send(&looping, .{ again, later }, sinkOf(&list, 1016)));
    const scaled = for (list.items) |made| {
        if (made.property == .scale) break made;
    } else return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u16, 0), scaled.repeat);
    try std.testing.expectEqual(@as(u64, 970_000_000), scaled.at_ns);
}
