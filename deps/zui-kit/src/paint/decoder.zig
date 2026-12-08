// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const loop = @import("loop");
const pictures = @import("pictures");

pub const enabled = builtin.os.tag != .windows;
pub const formats = pictures.formats;

pub fn detectFormat(bytes: []const u8) formats.Format {
    return formats.detectFormat(bytes);
}

pub const Ask = struct {
    to: loop.WakerRef,
    url: []u8,
    path: []u8,
    image: ?pictures.Image = null,
    full_res: bool = false,
};

pub const Queue = struct {
    gpa: std.mem.Allocator,
    limit: usize = 256,
    ready: usize = 4,
    data: ?loop.WakerRef = null,
    lock: std.atomic.Mutex = .unlocked,
    items: std.ArrayList(Ask) = .empty,
    done: std.ArrayList(Ask) = .empty,

    pub fn push(q: *Queue, to: loop.WakerRef, url: []const u8, skip: usize) !?Ask {
        return q.pushFullRes(to, url, skip, false);
    }

    pub fn pushFullRes(
        q: *Queue,
        to: loop.WakerRef,
        url: []const u8,
        skip: usize,
        full_res: bool,
    ) !?Ask {
        while (!q.lock.tryLock()) std.atomic.spinLoopHint();
        defer q.lock.unlock();
        for (q.items.items) |k| if (k.to.same(to) and std.mem.eql(u8, k.url, url)) return null;
        const own_url = try q.gpa.dupe(u8, url);
        errdefer q.gpa.free(own_url);
        try q.items.append(q.gpa, .{
            .to = to,
            .url = own_url,
            .path = own_url[skip..],
            .full_res = full_res,
        });
        to.retain();
        if (q.data) |waker| if (q.done.items.len < q.ready) waker.wake();
        if (q.items.items.len <= q.limit) return null;
        for (q.items.items, 0..) |kept, at| {
            if (kept.to.same(to)) return q.items.orderedRemove(at);
        }
        unreachable;
    }

    pub fn take(q: *Queue, list: *std.ArrayList(Ask), to: ?loop.WakerRef) ?Ask {
        while (!q.lock.tryLock()) std.atomic.spinLoopHint();
        defer q.lock.unlock();
        for (list.items, 0..) |a, at| {
            if (to == null or a.to.same(to.?)) return list.orderedRemove(at);
        }
        return null;
    }

    pub fn serve(q: *Queue, _: loop.Readiness) void {
        _ = q.data.?.drain();
        var got = q.take(&q.items, null) orelse return;
        got.image = if (got.full_res)
            pictures.fromFileFullRes(q.gpa, got.path)
        else
            pictures.fromFile(q.gpa, got.path);
        while (!q.lock.tryLock()) std.atomic.spinLoopHint();
        defer q.lock.unlock();
        if (q.items.items.len != 0 and q.done.items.len < q.ready) q.data.?.wake();
        if (got.to.alone()) return q.free(got);
        q.done.append(q.gpa, got) catch return q.free(got);
        got.to.wake();
    }

    pub fn free(q: *Queue, ask: Ask) void {
        q.gpa.free(ask.url);
        if (ask.image) |image| image.release();
        ask.to.release();
    }
};

test "the queue is bounded and gives the oldest ask back" {
    const me_raw = try loop.Waker.create(std.testing.allocator);
    defer me_raw.release();
    const me = loop.WakerRef.from(me_raw);
    var q: Queue = .{ .gpa = std.testing.allocator, .limit = 3 };
    defer {
        for ([_]*std.ArrayList(Ask){ &q.items, &q.done }) |list| {
            while (q.take(list, null)) |ask| q.free(ask);
            list.deinit(q.gpa);
        }
    }
    for ([_][]const u8{ "/a", "/b", "/c" }) |url| {
        try std.testing.expect(try q.push(me, url, 0) == null);
    }
    const gone = (try q.push(me, "/d", 0)).?;
    defer q.free(gone);
    try std.testing.expectEqualStrings("/a", gone.url);
    try std.testing.expectEqual(@as(usize, 3), q.items.items.len);
}

test "the queue gives the asks in screen order and keeps one ask for a url" {
    const me_raw = try loop.Waker.create(std.testing.allocator);
    defer me_raw.release();
    const me = loop.WakerRef.from(me_raw);
    var q: Queue = .{ .gpa = std.testing.allocator, .limit = 8 };
    defer {
        for ([_]*std.ArrayList(Ask){ &q.items, &q.done }) |list| {
            while (q.take(list, null)) |ask| q.free(ask);
            list.deinit(q.gpa);
        }
    }
    const urls = [_][]const u8{ "/a", "/b", "/a", "/c" };
    for (urls) |url| try std.testing.expect(try q.push(me, url, 0) == null);
    try std.testing.expectEqual(@as(usize, 3), q.items.items.len);
    for ([_][]const u8{ "/a", "/b", "/c" }) |url| {
        const ask = q.take(&q.items, null).?;
        defer q.free(ask);
        try std.testing.expectEqualStrings(url, ask.url);
    }
    try std.testing.expect(q.take(&q.items, null) == null);
}

test "a click is answered in the same render turn while the cover decode waits on the data loop" {
    const gpa = std.testing.allocator;
    const Probe = struct {
        clicks: u32 = 0,
        wakes: u32 = 0,
        fn click(p: *@This()) void {
            p.clicks += 1;
        }
        fn wake(p: *@This()) void {
            p.wakes += 1;
        }
    };
    var probe: Probe = .{};
    var render: loop.Loop = try .init(gpa, .{ .on_wake = .init(&probe, Probe.wake) });
    defer render.deinit();
    var data: loop.Loop = try .init(gpa, .{});
    defer data.deinit();
    const data_waker = try loop.Waker.create(gpa);
    defer data_waker.release();
    var q: Queue = .{ .gpa = gpa, .data = loop.WakerRef.from(data_waker) };
    defer {
        for ([_]*std.ArrayList(Ask){ &q.items, &q.done }) |list| {
            while (q.take(list, null)) |ask| q.free(ask);
            list.deinit(q.gpa);
        }
    }
    _ = try data.watch(data_waker.fd, .read, .init(&q, Queue.serve));
    const to = loop.WakerRef.from(render.waker());
    for ([_][]const u8{ "/covers/a", "/covers/b" }) |url| {
        try std.testing.expect(try q.push(to, url, 0) == null);
    }
    render.arm(try render.addTimer(.init(&probe, Probe.click)), 0);
    try render.turn(0);
    try std.testing.expectEqual(@as(u32, 1), probe.clicks);
    try std.testing.expectEqual(@as(u32, 0), probe.wakes);
    try std.testing.expect(q.take(&q.done, to) == null);
    try data.turn(0);
    try std.testing.expectEqual(@as(usize, 1), q.items.items.len);
    try render.turn(0);
    try std.testing.expectEqual(@as(u32, 1), probe.wakes);
    const got = q.take(&q.done, to).?;
    defer q.free(got);
    try std.testing.expectEqualStrings("/covers/a", got.url);
    try std.testing.expect(got.image == null);
}

test "the queue keeps the picture asks of 160 visible cards at 4K" {
    const me_raw = try loop.Waker.create(std.testing.allocator);
    defer me_raw.release();
    const me = loop.WakerRef.from(me_raw);
    var q: Queue = .{ .gpa = std.testing.allocator };
    defer {
        while (q.take(&q.items, null)) |ask| q.free(ask);
        q.items.deinit(q.gpa);
    }
    var name: [8]u8 = undefined;
    for (0..160) |at| {
        const url = try std.fmt.bufPrint(&name, "/{d}", .{at});
        try std.testing.expect(try q.push(me, url, 0) == null);
    }
    try std.testing.expectEqual(@as(usize, 160), q.items.items.len);
    const first = q.take(&q.items, null).?;
    defer q.free(first);
    try std.testing.expectEqualStrings("/0", first.url);
}

test "decoded pictures that wait for the render turn stop at the ready limit" {
    const gpa = std.testing.allocator;
    const me_raw = try loop.Waker.create(gpa);
    defer me_raw.release();
    const me = loop.WakerRef.from(me_raw);
    var data: loop.Loop = try .init(gpa, .{});
    defer data.deinit();
    const data_waker = try loop.Waker.create(gpa);
    defer data_waker.release();
    var q: Queue = .{ .gpa = gpa, .data = loop.WakerRef.from(data_waker) };
    defer {
        for ([_]*std.ArrayList(Ask){ &q.items, &q.done }) |list| {
            while (q.take(list, null)) |ask| q.free(ask);
            list.deinit(q.gpa);
        }
    }
    _ = try data.watch(data_waker.fd, .read, .init(&q, Queue.serve));
    for ([_][]const u8{ "/a", "/b", "/c", "/d", "/e", "/f" }) |url| {
        try std.testing.expect(try q.push(me, url, 0) == null);
    }
    for (0..8) |_| try data.turn(0);
    try std.testing.expectEqual(@as(usize, 5), q.done.items.len);
    try std.testing.expectEqual(@as(usize, 6) - q.ready - 1, q.items.items.len);
    q.free(q.take(&q.done, me).?);
    q.data.?.wake();
    for (0..8) |_| try data.turn(0);
    try std.testing.expectEqual(q.ready + 1, q.done.items.len);
    try std.testing.expectEqual(@as(usize, 6) - q.ready - 2, q.items.items.len);
}

test {
    _ = @import("painter.zig");
}
