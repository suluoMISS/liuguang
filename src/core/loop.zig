// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;

pub const Loop = struct {
    fd: i32,

    pub fn init() !Loop {
        const rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return error.EpollInit;
        return .{ .fd = @intCast(rc) };
    }

    pub fn deinit(self: *Loop) void {
        _ = linux.close(self.fd);
        self.fd = -1;
    }

    pub fn add(self: *Loop, fd: i32, events: u32, tag: u64) !void {
        var ev: linux.epoll_event = .{ .events = events, .data = .{ .u64 = tag } };
        if (linux.errno(linux.epoll_ctl(self.fd, linux.EPOLL.CTL_ADD, fd, &ev)) != .SUCCESS) {
            return error.EpollAdd;
        }
    }

    pub fn modify(self: *Loop, fd: i32, events: u32, tag: u64) !void {
        var ev: linux.epoll_event = .{ .events = events, .data = .{ .u64 = tag } };
        if (linux.errno(linux.epoll_ctl(self.fd, linux.EPOLL.CTL_MOD, fd, &ev)) != .SUCCESS) {
            return error.EpollMod;
        }
    }

    pub fn remove(self: *Loop, fd: i32) void {
        _ = linux.epoll_ctl(self.fd, linux.EPOLL.CTL_DEL, fd, null);
    }

    pub fn wait(self: *Loop, events: []linux.epoll_event, timeout_ms: i32) []linux.epoll_event {
        const rc = linux.epoll_wait(self.fd, events.ptr, @intCast(events.len), timeout_ms);
        if (linux.errno(rc) != .SUCCESS) return events[0..0];
        return events[0..@intCast(rc)];
    }
};

pub fn timerCreate() !i32 {
    const rc = linux.timerfd_create(.MONOTONIC, .{ .CLOEXEC = true, .NONBLOCK = true });
    if (linux.errno(rc) != .SUCCESS) return error.TimerCreate;
    return @intCast(rc);
}

pub fn timerArmOnceNs(fd: i32, ns: u64) void {
    const clamped = @max(ns, 1);
    const spec: linux.itimerspec = .{
        .it_interval = .{ .sec = 0, .nsec = 0 },
        .it_value = .{
            .sec = @intCast(clamped / std.time.ns_per_s),
            .nsec = @intCast(clamped % std.time.ns_per_s),
        },
    };
    _ = linux.timerfd_settime(fd, .{}, &spec, null);
}

pub fn timerArmOnceMs(fd: i32, ms: u64) void {
    timerArmOnceNs(fd, ms * std.time.ns_per_ms);
}

pub fn timerDisarm(fd: i32) void {
    const spec: linux.itimerspec = .{
        .it_interval = .{ .sec = 0, .nsec = 0 },
        .it_value = .{ .sec = 0, .nsec = 0 },
    };
    _ = linux.timerfd_settime(fd, .{}, &spec, null);
}

pub fn timerDrain(fd: i32) u64 {
    var count: u64 = 0;
    const rc = linux.read(fd, std.mem.asBytes(&count), @sizeOf(u64));
    if (linux.errno(rc) != .SUCCESS) return 0;
    return count;
}

pub fn eventCreate() !i32 {
    const rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
    if (linux.errno(rc) != .SUCCESS) return error.EventFdCreate;
    return @intCast(rc);
}

pub fn eventSignal(fd: i32) void {
    const one: u64 = 1;
    _ = linux.write(fd, std.mem.asBytes(&one), @sizeOf(u64));
}

pub fn eventDrain(fd: i32) u64 {
    var count: u64 = 0;
    const rc = linux.read(fd, std.mem.asBytes(&count), @sizeOf(u64));
    if (linux.errno(rc) != .SUCCESS) return 0;
    return count;
}

pub fn signalCreate() !i32 {
    var mask: linux.sigset_t = linux.sigemptyset();
    linux.sigaddset(&mask, linux.SIG.TERM);
    linux.sigaddset(&mask, linux.SIG.INT);
    linux.sigaddset(&mask, linux.SIG.HUP);
    linux.sigaddset(&mask, linux.SIG.PIPE);
    _ = linux.sigprocmask(linux.SIG.BLOCK, &mask, null);
    const rc = linux.signalfd(-1, &mask, linux.SFD.CLOEXEC | linux.SFD.NONBLOCK);
    if (linux.errno(rc) != .SUCCESS) return error.SignalFdCreate;
    return @intCast(rc);
}

pub fn signalDrain(fd: i32) ?u32 {
    var info: linux.signalfd_siginfo = undefined;
    const rc = linux.read(fd, std.mem.asBytes(&info), @sizeOf(linux.signalfd_siginfo));
    if (linux.errno(rc) != .SUCCESS or rc < @sizeOf(linux.signalfd_siginfo)) return null;
    return info.signo;
}

pub fn monoNs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

pub fn unixSec() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.REALTIME, &ts);
    return ts.sec;
}

pub fn unixMs() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.REALTIME, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
}

test "epoll timer and eventfd" {
    var lp = try Loop.init();
    defer lp.deinit();
    const efd = try eventCreate();
    defer _ = linux.close(efd);
    try lp.add(efd, linux.EPOLL.IN, 42);
    eventSignal(efd);
    var evs: [4]linux.epoll_event = undefined;
    const ready = lp.wait(&evs, 100);
    try std.testing.expectEqual(@as(usize, 1), ready.len);
    try std.testing.expectEqual(@as(u64, 42), ready[0].data.u64);
    try std.testing.expect(eventDrain(efd) >= 1);
}
