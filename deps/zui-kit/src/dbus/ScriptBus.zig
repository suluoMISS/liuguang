// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const ScriptBus = @This();

const std = @import("std");
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

pub const Event = union(enum) {
    recv: []const u8,
    send: []const u8,
    close,
    eof,
};

pub const Mismatch = struct {
    index: usize,
    reason: []const u8,
    got: []const u8 = "",
};

const wait_ms = 5000;

gpa: Allocator,
events: []const Event,
listen_fd: linux.fd_t,
address_buffer: [64]u8 = undefined,
address_len: usize = 0,
thread: std.Thread = undefined,
mismatch: ?Mismatch = null,
got: std.ArrayList(u8) = .empty,

var counter: std.atomic.Value(u32) = .init(0);

pub fn start(gpa: Allocator, events: []const Event) !*ScriptBus {
    const bus = try gpa.create(ScriptBus);
    errdefer gpa.destroy(bus);
    const fd = try check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0));
    const listen_fd: linux.fd_t = @intCast(fd);
    errdefer _ = linux.close(listen_fd);

    var name_buffer: [48]u8 = undefined;
    const name = try std.fmt.bufPrint(
        &name_buffer,
        "zui-dbus-test-{d}-{d}",
        .{ linux.getpid(), counter.fetchAdd(1, .monotonic) },
    );
    var sockaddr: linux.sockaddr.un = .{ .path = @splat(0) };
    @memcpy(sockaddr.path[1..][0..name.len], name);
    const len: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + 1 + name.len);
    _ = try check(linux.bind(listen_fd, @ptrCast(&sockaddr), len));
    _ = try check(linux.listen(listen_fd, 1));

    bus.* = .{ .gpa = gpa, .events = events, .listen_fd = listen_fd };
    bus.address_len = (try std.fmt.bufPrint(&bus.address_buffer, "unix:abstract={s}", .{name})).len;
    bus.thread = try std.Thread.spawn(.{}, run, .{bus});
    return bus;
}

pub fn address(bus: *const ScriptBus) []const u8 {
    return bus.address_buffer[0..bus.address_len];
}

pub fn finish(bus: *ScriptBus) ?Mismatch {
    bus.thread.join();
    return bus.mismatch;
}

pub fn deinit(bus: *ScriptBus) void {
    _ = linux.close(bus.listen_fd);
    bus.got.deinit(bus.gpa);
    bus.gpa.destroy(bus);
}

fn check(rc: usize) error{SystemCall}!usize {
    return switch (linux.errno(rc)) {
        .SUCCESS => rc,
        else => error.SystemCall,
    };
}

fn fail(bus: *ScriptBus, index: usize, reason: []const u8) void {
    bus.mismatch = .{ .index = index, .reason = reason, .got = bus.got.items };
}

fn waitReadable(fd: linux.fd_t) bool {
    var poll_fd = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    while (true) {
        const rc = linux.poll(&poll_fd, 1, wait_ms);
        switch (linux.errno(rc)) {
            .SUCCESS => return rc == 1,
            .INTR => continue,
            else => return false,
        }
    }
}

fn run(bus: *ScriptBus) void {
    if (!waitReadable(bus.listen_fd)) return bus.fail(0, "no client connected");
    const accepted = check(linux.accept4(bus.listen_fd, null, null, linux.SOCK.CLOEXEC)) catch
        return bus.fail(0, "accept failed");
    var peer: ?linux.fd_t = @intCast(accepted);
    defer if (peer) |fd| {
        _ = linux.close(fd);
    };

    for (bus.events, 0..) |event, index| switch (event) {
        .recv => |expected| {
            bus.got.clearRetainingCapacity();
            bus.got.ensureTotalCapacity(
                bus.gpa,
                expected.len,
            ) catch return bus.fail(index, "out of memory");
            while (bus.got.items.len < expected.len) {
                const fd = peer orelse return bus.fail(index, "recv after close");
                if (!waitReadable(
                    fd,
                )) return bus.fail(index, "the client sent too few bytes in time");
                const rest = bus.got.unusedCapacitySlice()[0 .. expected.len - bus.got.items.len];
                const rc = linux.read(fd, rest.ptr, rest.len);
                switch (linux.errno(rc)) {
                    .SUCCESS => if (rc == 0) return bus.fail(index, "the client closed the socket"),
                    .INTR => continue,
                    else => return bus.fail(index, "read failed"),
                }
                bus.got.items.len += rc;
            }
            if (!std.mem.eql(
                u8,
                bus.got.items,
                expected,
            )) return bus.fail(index, "the client bytes differ");
        },
        .send => |bytes| {
            const fd = peer orelse return bus.fail(index, "send after close");
            var sent: usize = 0;
            while (sent < bytes.len) {
                const rc = linux.sendto(
                    fd,
                    bytes[sent..].ptr,
                    bytes.len - sent,
                    linux.MSG.NOSIGNAL,
                    null,
                    0,
                );
                switch (linux.errno(rc)) {
                    .SUCCESS => sent += rc,
                    .INTR => continue,
                    else => return bus.fail(index, "write failed"),
                }
            }
        },
        .close => if (peer) |fd| {
            _ = linux.close(fd);
            peer = null;
        },
        .eof => {
            const fd = peer orelse return bus.fail(index, "eof after close");
            while (true) {
                if (!waitReadable(
                    fd,
                )) return bus.fail(index, "the client did not close the socket in time");
                var byte: [1]u8 = undefined;
                const rc = linux.read(fd, &byte, 1);
                switch (linux.errno(rc)) {
                    .SUCCESS => if (rc == 0) break else return bus.fail(
                        index,
                        "the client sent more bytes before the end",
                    ),
                    .INTR => continue,
                    else => return bus.fail(index, "read failed"),
                }
            }
        },
    };
}
