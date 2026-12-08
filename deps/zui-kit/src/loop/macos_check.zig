// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const loop = @import("loop");
const testing = std.testing;
const c = std.c;

const Probe = struct {
    count: u32 = 0,
    last: loop.Readiness = .{},

    fn hit(probe: *Probe, readiness: loop.Readiness) void {
        probe.count += 1;
        probe.last = readiness;
    }
};

test "the loop compiles for macOS" {
    testing.refAllDecls(loop);
    testing.refAllDecls(loop.Loop);
    testing.refAllDecls(loop.Waker);
    testing.refAllDecls(loop.ManualClock);
}

test "socketPair gives two close-on-exec non-blocking stream sockets" {
    const pair = try loop.socketPair();
    defer for (pair) |end| loop.closeFd(end);
    const nonblocking: c_int = @bitCast(c.O{ .NONBLOCK = true });
    for (pair) |fd| {
        try testing.expectEqual(c.FD_CLOEXEC, c.fcntl(fd, c.F.GETFD) & c.FD_CLOEXEC);
        try testing.expectEqual(nonblocking, c.fcntl(fd, c.F.GETFL) & nonblocking);
        var kind: c_int = 0;
        var size: c.socklen_t = @sizeOf(c_int);
        try testing.expectEqual(0, c.getsockopt(fd, c.SOL.SOCKET, c.SO.TYPE, &kind, &size));
        try testing.expectEqual(c.SOCK.STREAM, kind);
    }
}

test "socketPair ends pass bytes both ways, give AGAIN when empty and end of file after close" {
    const pair = try loop.socketPair();
    defer loop.closeFd(pair[0]);
    var buffer: [1]u8 = undefined;
    for ([_][2]c.fd_t{ pair, .{ pair[1], pair[0] } }) |ends| {
        try loop.writeByte(ends[0]);
        try testing.expectEqual(1, c.read(ends[1], &buffer, 1));
        try testing.expectEqual(1, buffer[0]);
        const empty = c.read(ends[1], &buffer, 1);
        try testing.expectEqual(-1, empty);
        try testing.expectEqual(c.E.AGAIN, c.errno(empty));
    }
    loop.closeFd(pair[1]);
    try testing.expectEqual(0, c.read(pair[0], &buffer, 1));
}

test "a socketPair end wakes the loop as readable after the peer writes" {
    var events: loop.Loop = try .init(testing.allocator, .{ .max_sources = 1, .max_timers = 0 });
    defer events.deinit();
    const pair = try loop.socketPair();
    defer for (pair) |end| loop.closeFd(end);
    var probe: Probe = .{};
    _ = try events.watch(pair[0], .read, .init(&probe, Probe.hit));
    try loop.writeByte(pair[1]);
    try events.turn(1000);
    try testing.expectEqual(1, probe.count);
    try testing.expect(probe.last.readable);
}

extern "c" var _dispatch_main_q: u8;
extern "c" fn dispatch_async_f(
    queue: *anyopaque,
    context: ?*anyopaque,
    work: *const fn (?*anyopaque) callconv(.c) void,
) void;
extern "c" fn pthread_main_np() c_int;

const MainQueue = struct {
    ran: std.Io.Event = .unset,
    on_main: bool = false,

    fn mark(context: ?*anyopaque) callconv(.c) void {
        const queue: *MainQueue = @ptrCast(@alignCast(context.?));
        queue.on_main = pthread_main_np() != 0;
        queue.ran.set(testing.io);
    }

    fn body(queue: *MainQueue) u8 {
        dispatch_async_f(&_dispatch_main_q, queue, mark);
        const two_seconds: std.Io.Timeout = .{ .duration = .{
            .raw = .fromSeconds(2),
            .clock = .awake,
        } };
        queue.ran.waitTimeout(testing.io, two_seconds) catch return 2;
        return if (queue.on_main) 0 else 3;
    }
};

test "the lent main thread runs the main queue while the body runs on another thread" {
    var queue: MainQueue = .{};
    try testing.expectEqual(0, loop.lendMain(testing.io, MainQueue.body, .{&queue}));
}

fn onMain(flag: *bool) void {
    flag.* = pthread_main_np() != 0;
}

fn handOver(flag: *bool) u8 {
    return if (loop.runOnMain(.init(flag, onMain))) 0 else 4;
}

test "runOnMain stops the main run loop and runs the job on the main thread" {
    var flag = false;
    try testing.expectEqual(0, loop.lendMain(testing.io, handOver, .{&flag}));
    try testing.expect(flag);
}
