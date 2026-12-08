// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
pub const Rect = @import("zui").Rect;
pub const Color = [4]f32;
pub const Hashed = struct {
    pub fn hash(_: Hashed, k: u64) u64 {
        return k;
    }
    pub fn eql(_: Hashed, a: u64, b: u64) bool {
        return a == b;
    }
};
pub const FramePacer = struct {
    gap_ns: u64 = 0,
    at_ns: u64 = 0,

    pub fn setRate(p: *FramePacer, fps: ?u32) void {
        p.gap_ns = if (fps) |r| if (r > 0) std.time.ns_per_s / r else 0 else 0;
    }

    pub fn due(p: *FramePacer, now_ns: u64, input_ns: u64) ?u64 {
        const urgent = input_ns > p.at_ns;
        const elapsed = now_ns -% p.at_ns;
        const gap_left_ns = p.gap_ns -| elapsed;
        const late_ns = elapsed -| p.gap_ns;
        if (!urgent and gap_left_ns > 0) return gap_left_ns;
        p.at_ns = @max(now_ns -| @min(late_ns, p.gap_ns), input_ns);
        return null;
    }
};
const k32 = struct {
    extern "kernel32" fn GetCurrentThread() callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetThreadTimes(?*anyopaque, *u64, *u64, *u64, *u64) callconv(.winapi) i32;
};
pub fn clock(comptime id: enum { MONOTONIC, THREAD_CPUTIME_ID }) u64 {
    if (@import("builtin").os.tag == .windows) {
        if (id == .MONOTONIC) return @import("loop").monotonicNs();
        var times: [4]u64 = @splat(0);
        _ = k32.GetThreadTimes(k32.GetCurrentThread(), &times[0], &times[1], &times[2], &times[3]);
        return (times[2] + times[3]) * 100;
    }
    var stamp: std.c.timespec = undefined;
    _ = std.c.clock_gettime(@field(std.c.clockid_t, @tagName(id)), &stamp);
    return @as(u64, @intCast(stamp.sec)) * 1_000_000_000 + @as(u64, @intCast(stamp.nsec));
}

test "FramePacer paces frames, locks phase on late ticks, and yields to urgent input" {
    const ms = std.time.ns_per_ms;
    var p: FramePacer = .{};
    try std.testing.expectEqual(@as(?u64, null), p.due(100, 0));
    try std.testing.expectEqual(@as(u64, 100), p.at_ns);
    p.setRate(60);
    try std.testing.expectEqual(@as(u64, std.time.ns_per_s / 60), p.gap_ns);
    p.setRate(0);
    try std.testing.expectEqual(@as(u64, 0), p.gap_ns);
    p.setRate(null);
    try std.testing.expectEqual(@as(u64, 0), p.gap_ns);
    const gap: u64 = 4 * ms;
    p = .{ .gap_ns = gap, .at_ns = 10 * ms };
    try std.testing.expectEqual(@as(?u64, 3 * ms), p.due(11 * ms, 0));
    try std.testing.expectEqual(@as(u64, 10 * ms), p.at_ns);
    try std.testing.expectEqual(@as(?u64, null), p.due(11 * ms, 11 * ms));
    try std.testing.expectEqual(@as(u64, 11 * ms), p.at_ns);
    try std.testing.expectEqual(@as(?u64, null), p.due(16 * ms, 0));
    try std.testing.expectEqual(@as(u64, 15 * ms), p.at_ns);
    const idle_ns: u64 = 50 * ms;
    try std.testing.expectEqual(@as(?u64, null), p.due(idle_ns, 0));
    try std.testing.expectEqual(idle_ns - gap, p.at_ns);
}
