// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const c = std.c;

pub const fd_t = c.fd_t;
pub const pollfd = c.pollfd;
pub const POLL = c.POLL;
pub const F = c.F;
pub const timespec = c.timespec;

fn result(rc: anytype) usize {
    if (rc != -1) return @intCast(rc);
    const code: isize = @backingInt(c.errno(rc));
    return @bitCast(-code);
}

pub fn errno(rc: usize) c.E {
    const signed: isize = @bitCast(rc);
    if (signed >= 0 or signed < -4095) return .SUCCESS;
    return @fromBackingInt(@intCast(@as(u16, @intCast(-signed))));
}

pub fn write(fd: fd_t, buffer: [*]const u8, length: usize) usize {
    return result(c.write(fd, buffer, length));
}

pub fn read(fd: fd_t, buffer: [*]u8, length: usize) usize {
    return result(c.read(fd, buffer, length));
}

pub fn close(fd: fd_t) usize {
    return result(c.close(fd));
}

pub fn fcntl(fd: fd_t, command: c_int, argument: usize) usize {
    return result(c.fcntl(fd, command, argument));
}

pub fn socketPair() error{SocketPairFailed}![2]fd_t {
    var fds: [2]fd_t = undefined;
    if (c.socketpair(c.AF.UNIX, c.SOCK.STREAM, 0, &fds) != 0) return error.SocketPairFailed;
    errdefer for (fds) |fd| {
        _ = c.close(fd);
    };
    const nonblocking: c_int = @bitCast(c.O{ .NONBLOCK = true });
    const enabled: c_int = 1;
    for (fds) |fd| {
        if (c.fcntl(fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC)) == -1) return error.SocketPairFailed;
        const quiet = c.setsockopt(fd, c.SOL.SOCKET, c.SO.NOSIGPIPE, &enabled, @sizeOf(c_int));
        if (quiet != 0) return error.SocketPairFailed;
        if (c.fcntl(fd, c.F.SETFL, nonblocking) == -1) return error.SocketPairFailed;
    }
    return fds;
}

pub fn clock_gettime(clock: c.clockid_t, time: *timespec) usize {
    return result(c.clock_gettime(clock, time));
}

const zero: timespec = .{ .sec = 0, .nsec = 0 };
const nothing: [0]c.Kevent = .{};

fn event(ident: usize, filter: i16, flags: u16, fflags: u32) c.Kevent {
    return .{
        .ident = ident,
        .filter = filter,
        .flags = flags,
        .fflags = fflags,
        .data = 0,
        .udata = 0,
    };
}

fn user(flags: u16, fflags: u32) c.Kevent {
    return event(0, c.EVFILT.USER, flags, fflags);
}

pub fn userQueue() ?fd_t {
    const queue = c.kqueue();
    if (queue < 0) return null;
    const add = [_]c.Kevent{user(c.EV.ADD | c.EV.CLEAR, 0)};
    if (c.kevent(queue, &add, 1, @constCast(&nothing), 0, null) == 0) return queue;
    _ = c.close(queue);
    return null;
}

pub fn trigger(queue: fd_t) void {
    const fire = [_]c.Kevent{user(0, c.NOTE.TRIGGER)};
    _ = c.kevent(queue, &fire, 1, @constCast(&nothing), 0, null);
}

pub fn consume(queue: fd_t) bool {
    var out: [1]c.Kevent = undefined;
    return c.kevent(queue, &nothing, 0, &out, 1, &zero) > 0;
}

const Ref = ?*anyopaque;
const Wake = *const fn (Ref, c_ulong, Ref) callconv(.c) void;
const framework = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation";

const Foundation = struct {
    CFFileDescriptorCreate: *const fn (Ref, c_int, u8, Wake, ?*const anyopaque) callconv(.c) Ref,
    CFFileDescriptorEnableCallBacks: *const fn (*anyopaque, c_ulong) callconv(.c) void,
    CFFileDescriptorCreateRunLoopSource: *const fn (Ref, *anyopaque, isize) callconv(.c) Ref,
    CFRunLoopGetCurrent: *const fn () callconv(.c) *anyopaque,
    CFRunLoopAddSource: *const fn (*anyopaque, *anyopaque, *anyopaque) callconv(.c) void,
    CFRunLoopRunInMode: *const fn (*anyopaque, f64, u8) callconv(.c) i32,
    kCFRunLoopDefaultMode: *const *anyopaque,
    CFRunLoopGetMain: *const fn () callconv(.c) *anyopaque,
    CFRunLoopRun: *const fn () callconv(.c) void,
    CFRunLoopStop: *const fn (*anyopaque) callconv(.c) void,
    CFRunLoopWakeUp: *const fn (*anyopaque) callconv(.c) void,
    CFRunLoopSourceCreate: *const fn (Ref, isize, *const SourceContext) callconv(.c) Ref,
    CFRunLoopSourceSignal: *const fn (*anyopaque) callconv(.c) void,
    CFRunLoopSourceInvalidate: *const fn (*anyopaque) callconv(.c) void,
    CFRelease: *const fn (*anyopaque) callconv(.c) void,
};

const SourceContext = extern struct {
    version: isize = 0,
    info: ?*anyopaque,
    retain: ?*const anyopaque = null,
    release: ?*const anyopaque = null,
    copy_description: ?*const anyopaque = null,
    equal: ?*const anyopaque = null,
    hash: ?*const anyopaque = null,
    schedule: ?*const anyopaque = null,
    cancel: ?*const anyopaque = null,
    perform: *const fn (?*anyopaque) callconv(.c) void,
};

const Queue = struct { fd: fd_t, file: *anyopaque, cf: Foundation };
threadlocal var shared: ?Queue = null;

fn ignore(_: Ref, _: c_ulong, _: Ref) callconv(.c) void {}

fn bind() ?Foundation {
    var library = std.DynLib.open(framework) catch return null;
    var cf: Foundation = undefined;
    const info = @typeInfo(Foundation).@"struct";
    inline for (info.field_names, info.field_types) |name, T| {
        @field(cf, name) = library.lookup(T, name) orelse return null;
    }
    return cf;
}

pub const MainLoop = struct {
    cf: Foundation,
    main: *anyopaque,
    source: *anyopaque,

    pub fn open(main_loop: *MainLoop) bool {
        main_loop.cf = bind() orelse return false;
        const cf = &main_loop.cf;
        main_loop.main = cf.CFRunLoopGetMain();
        const context: SourceContext = .{ .info = main_loop, .perform = stopMain };
        main_loop.source = cf.CFRunLoopSourceCreate(null, 0, &context) orelse return false;
        cf.CFRunLoopAddSource(main_loop.main, main_loop.source, cf.kCFRunLoopDefaultMode.*);
        return true;
    }

    pub fn wait(main_loop: *const MainLoop) void {
        main_loop.cf.CFRunLoopRun();
    }

    pub fn wake(main_loop: *const MainLoop) void {
        main_loop.cf.CFRunLoopSourceSignal(main_loop.source);
        main_loop.cf.CFRunLoopWakeUp(main_loop.main);
    }

    pub fn close(main_loop: *const MainLoop) void {
        main_loop.cf.CFRunLoopSourceInvalidate(main_loop.source);
        main_loop.cf.CFRelease(main_loop.source);
    }

    fn stopMain(info: ?*anyopaque) callconv(.c) void {
        const main_loop: *const MainLoop = @ptrCast(@alignCast(info.?));
        main_loop.cf.CFRunLoopStop(main_loop.main);
    }
};

fn openQueue() ?Queue {
    const cf = bind() orelse return null;
    const fd = c.kqueue();
    if (fd < 0) return null;
    const file = cf.CFFileDescriptorCreate(null, fd, 1, ignore, null) orelse {
        _ = c.close(fd);
        return null;
    };
    const source = cf.CFFileDescriptorCreateRunLoopSource(null, file, 0) orelse return null;
    cf.CFRunLoopAddSource(cf.CFRunLoopGetCurrent(), source, cf.kCFRunLoopDefaultMode.*);
    return .{ .fd = fd, .file = file, .cf = cf };
}

fn arm(fd: fd_t, entries: []pollfd) void {
    var changes: [64]c.Kevent = undefined;
    var receipts: [64]c.Kevent = undefined;
    var count: usize = 0;
    for (entries) |entry| {
        if (entry.fd < 0) continue;
        for ([_][2]i16{ .{ POLL.IN, c.EVFILT.READ }, .{ POLL.OUT, c.EVFILT.WRITE } }) |pair| {
            if (entry.events & pair[0] == 0) continue;
            const flags = c.EV.ADD | c.EV.ONESHOT | c.EV.RECEIPT;
            changes[count] = event(@intCast(entry.fd), pair[1], flags, 0);
            count += 1;
            if (count < changes.len) continue;
            _ = c.kevent(fd, &changes, @intCast(count), &receipts, @intCast(count), &zero);
            count = 0;
        }
    }
    _ = c.kevent(fd, &changes, @intCast(count), &receipts, @intCast(count), &zero);
}

pub fn poll(entries: [*]pollfd, count: usize, timeout_ms: i32) usize {
    const now = result(c.poll(entries, @intCast(count), 0));
    if (now != 0 or timeout_ms == 0) return now;
    const no_memory: isize = -@as(isize, @backingInt(c.E.NOMEM));
    if (shared == null) shared = openQueue() orelse return @bitCast(no_memory);
    const q = &shared.?;
    arm(q.fd, entries[0..count]);
    q.cf.CFFileDescriptorEnableCallBacks(q.file, 1);
    const seconds: f64 = if (timeout_ms < 0) 1e9 else @as(f64, @floatFromInt(timeout_ms)) / 1000;
    _ = q.cf.CFRunLoopRunInMode(q.cf.kCFRunLoopDefaultMode.*, seconds, 1);
    var fired: [64]c.Kevent = undefined;
    while (c.kevent(q.fd, &nothing, 0, &fired, fired.len, &zero) == fired.len) {}
    return result(c.poll(entries, @intCast(count), 0));
}
