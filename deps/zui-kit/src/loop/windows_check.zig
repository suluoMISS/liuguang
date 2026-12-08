// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const loop = @import("loop");
const testing = std.testing;

const H = ?*anyopaque;
const Proc = *const fn (H, u32, usize, isize) callconv(.winapi) isize;
const Class = extern struct {
    size: u32 = @sizeOf(Class),
    style: u32 = 0,
    proc: Proc,
    class_extra: i32 = 0,
    window_extra: i32 = 0,
    instance: H,
    icon: H = null,
    cursor: H = null,
    background: H = null,
    menu: ?[*:0]const u16 = null,
    name: [*:0]const u16,
    small_icon: H = null,
};

extern "kernel32" fn GetModuleHandleW(?[*:0]const u16) callconv(.winapi) H;
extern "user32" fn RegisterClassExW(*const Class) callconv(.winapi) u16;
extern "user32" fn CreateWindowExW(
    u32,
    [*:0]const u16,
    [*:0]const u16,
    u32,
    i32,
    i32,
    i32,
    i32,
    H,
    H,
    H,
    H,
) callconv(.winapi) H;
extern "user32" fn DestroyWindow(H) callconv(.winapi) i32;
extern "user32" fn DefWindowProcW(H, u32, usize, isize) callconv(.winapi) isize;
extern "user32" fn PostMessageW(H, u32, usize, isize) callconv(.winapi) i32;

const probe_message: u32 = 0x8001;
var delivered: [2]u32 = @splat(0);

fn countMessage(window: H, id: u32, word: usize, long: isize) callconv(.winapi) isize {
    if (id != probe_message) return DefWindowProcW(window, id, word, long);
    delivered[word] += 1;
    return 0;
}

fn probeWindow(name: [*:0]const u16) !*anyopaque {
    const message_only: H = @ptrFromInt(@as(usize, @bitCast(@as(isize, -3))));
    const instance = GetModuleHandleW(null);
    return CreateWindowExW(0, name, name, 0, 0, 0, 0, 0, message_only, null, instance, null) orelse
        error.WindowUnavailable;
}

const Probe = struct {
    count: u32 = 0,
    last: loop.Readiness = .{},

    fn hit(probe: *Probe, readiness: loop.Readiness) void {
        probe.count += 1;
        probe.last = readiness;
    }
};

const Wakes = struct {
    count: u32 = 0,

    fn add(wakes: *Wakes) void {
        wakes.count += 1;
    }
};

fn turnUntil(events: *loop.Loop, count: *const u32) !void {
    const start = loop.monotonicNs();
    while (count.* == 0) {
        if (loop.monotonicNs() - start > 5 * std.time.ns_per_s) return error.Timeout;
        try events.turn(1000);
    }
}

test "the loop compiles for Windows" {
    testing.refAllDecls(loop);
    testing.refAllDecls(loop.Loop);
    testing.refAllDecls(loop.Waker);
    testing.refAllDecls(loop.ManualClock);
}

test "the wait takes the wake handle and 62 sources; source 63 gives SourcesFull" {
    for ([_]?u32{ null, 100 }) |max_sources| {
        var events: loop.Loop = try .init(testing.allocator, .{ .max_sources = max_sources });
        defer events.deinit();
        var pairs: [32][2]*anyopaque = undefined;
        var made: usize = 0;
        defer for (pairs[0..made]) |pair| for (pair) |handle| loop.closeFd(handle);
        while (made < pairs.len) : (made += 1) pairs[made] = try loop.socketPair();
        const handles: *const [64]*anyopaque = @ptrCast(&pairs);
        var probes: [62]Probe = @splat(.{});
        for (handles[0..62], &probes) |handle, *probe| {
            _ = try events.watch(handle, .read, .init(probe, Probe.hit));
        }
        const extra = events.watch(handles[62], .read, .init(&probes[0], Probe.hit));
        try testing.expectError(error.SourcesFull, extra);
        try loop.writeByte(handles[61]);
        try turnUntil(&events, &probes[61].count);
        try testing.expect(probes[61].last.readable);
        for (probes[0..61]) |probe| try testing.expectEqual(0, probe.count);
    }
}

test "an event, a process handle and a window message wake the same wait" {
    var events: loop.Loop = try .init(testing.allocator, .{});
    defer events.deinit();
    const pair = try loop.socketPair();
    defer for (pair) |handle| loop.closeFd(handle);
    var event: Probe = .{};
    _ = try events.watch(pair[0], .read, .init(&event, Probe.hit));
    var child = try std.process.spawn(testing.io, .{
        .argv = &.{ "cmd.exe", "/c", "exit 7" },
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
        .create_no_window = true,
    });
    var exited: Probe = .{};
    const process = try events.watch(child.id.?, .read, .init(&exited, Probe.hit));
    try turnUntil(&events, &exited.count);
    events.unwatch(process);
    try testing.expectEqual(std.process.Child.Term{ .exited = 7 }, try child.wait(testing.io));
    try testing.expect(exited.last.readable);
    const name = std.unicode.utf8ToUtf16LeStringLiteral("LoopProbe");
    const instance = GetModuleHandleW(null);
    const class: Class = .{ .proc = countMessage, .instance = instance, .name = name };
    try testing.expect(RegisterClassExW(&class) != 0);
    const windows = [2]*anyopaque{ try probeWindow(name), try probeWindow(name) };
    defer for (windows) |window| {
        _ = DestroyWindow(window);
    };
    for (windows, 0..) |window, index| {
        try testing.expect(PostMessageW(window, probe_message, index, 0) != 0);
    }
    try turnUntil(&events, &delivered[1]);
    try testing.expectEqual([2]u32{ 1, 1 }, delivered);
    try testing.expectEqual(0, event.count);
    try loop.writeByte(pair[0]);
    try turnUntil(&events, &event.count);
    try testing.expect(event.last.readable);
}

test "an auto-reset wake event wakes the wait" {
    var wakes: Wakes = .{};
    var events: loop.Loop = try .init(testing.allocator, .{ .on_wake = .init(&wakes, Wakes.add) });
    defer events.deinit();
    events.waker().wake();
    try turnUntil(&events, &wakes.count);
    try testing.expectEqual(1, wakes.count);
}
