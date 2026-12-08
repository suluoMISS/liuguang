// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT

const std = @import("std");
const builtin = @import("builtin");
const vtable = @import("handle.zig");
pub const Watcher = vtable.Watcher;
pub const EventLoop = vtable.EventLoop;
pub const WakerRef = vtable.WakerRef;
const mac = builtin.os.tag == .macos;
const linux = if (mac) @import("darwin.zig") else std.os.linux;
const win = builtin.os.tag == .windows;
pub const Fd = if (win) *anyopaque else linux.fd_t;
const no_fd = if (win) @as(?*anyopaque, null) else @as(linux.fd_t, -1);
const Entry = if (win) struct { fd: ?*anyopaque, events: i16, revents: i16 } else linux.pollfd;
const POLL = if (win) struct {
    const IN: i16 = 1;
    const OUT: i16 = 4;
    const ERR: i16 = 8;
    const HUP: i16 = 0x10;
    const NVAL: i16 = 0x20;
} else linux.POLL;
const k32 = struct {
    extern "kernel32" fn CreateEventW(
        ?*anyopaque,
        i32,
        i32,
        ?*anyopaque,
    ) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn SetEvent(*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn CloseHandle(*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn DuplicateHandle(Fd, Fd, Fd, *?Fd, u32, i32, u32) callconv(.winapi) i32;
    extern "kernel32" fn WaitForSingleObject(*anyopaque, u32) callconv(.winapi) u32;
    extern "kernel32" fn QueryPerformanceCounter(*i64) callconv(.winapi) i32;
    extern "kernel32" fn QueryPerformanceFrequency(*i64) callconv(.winapi) i32;
    extern "user32" fn MsgWaitForMultipleObjectsEx(
        u32,
        ?[*]const *anyopaque,
        u32,
        u32,
        u32,
    ) callconv(.winapi) u32;
    extern "user32" fn PeekMessageW(*Message, ?*anyopaque, u32, u32, u32) callconv(.winapi) i32;
    extern "user32" fn TranslateMessage(*const Message) callconv(.winapi) i32;
    extern "user32" fn DispatchMessageW(*const Message) callconv(.winapi) isize;
};
const Message = extern struct {
    window: ?*anyopaque,
    id: u32,
    word: usize,
    long: isize,
    time: u32,
    point: [2]i32,
    private: u32,
};
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

const ns_per_ms = std.time.ns_per_ms;
const wait_handles = 63;
const source_cap: u32 = if (win) wait_handles - 1 else std.math.maxInt(u32);

pub const Interest = enum { none, read, write, read_write };

pub const Readiness = packed struct(u4) {
    readable: bool = false,
    writable: bool = false,
    hangup: bool = false,
    failure: bool = false,
};

pub const Source = struct { index: u32, generation: u32 };

pub const Timer = struct { index: u32, generation: u32 };

pub const Callback = struct {
    context: *anyopaque,
    function: *const fn (context: *anyopaque) void,

    pub fn init(context: anytype, comptime function: fn (@TypeOf(context)) void) Callback {
        return .{ .context = context, .function = struct {
            fn call(raw: *anyopaque) void {
                function(@ptrCast(@alignCast(raw)));
            }
        }.call };
    }

    fn call(callback: Callback) void {
        callback.function(callback.context);
    }
};

pub const SourceCallback = struct {
    context: *anyopaque,
    function: *const fn (context: *anyopaque, readiness: Readiness) void,

    pub fn init(
        context: anytype,
        comptime function: fn (@TypeOf(context), Readiness) void,
    ) SourceCallback {
        return .{ .context = context, .function = struct {
            fn call(raw: *anyopaque, readiness: Readiness) void {
                function(@ptrCast(@alignCast(raw)), readiness);
            }
        }.call };
    }
};

pub const Options = struct {
    max_sources: ?u32 = null,
    max_timers: ?u32 = null,
    on_wake: ?Callback = null,
    clock: Clock = .monotonic,
};

pub const Clock = union(enum) {
    monotonic,
    manual: *ManualClock,
};

pub const ManualClock = struct {
    ns: std.atomic.Value(u64) = .init(0),

    pub fn advance(clock: *ManualClock, delta_ns: u64) void {
        var current = clock.ns.load(.monotonic);
        while (clock.ns.cmpxchgWeak(
            current,
            current +| delta_ns,
            .release,
            .monotonic,
        )) |seen| current = seen;
    }

    pub fn read(clock: *const ManualClock) u64 {
        return clock.ns.load(.acquire);
    }
};

pub const InitError = Allocator.Error || error{SystemResources};
pub const WatchError = error{ SourcesFull, AlreadyWatched, InvalidDescriptor } || Allocator.Error;
pub const AddTimerError = error{TimersFull} || Allocator.Error;
pub const RunError = error{WaitFailed};

const first_capacity = 16;

pub const Waker = struct {
    fd: Fd,
    references: std.atomic.Value(u32),
    gpa: Allocator,

    pub fn create(gpa: Allocator) InitError!*Waker {
        const waker = try gpa.create(Waker);
        errdefer gpa.destroy(waker);
        const event = if (win) k32.CreateEventW(null, 0, 0, null) else null;
        const fd: Fd = if (win) event orelse return error.SystemResources else blk: {
            if (mac) break :blk linux.userQueue() orelse return error.SystemResources;
            const rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
            if (linux.errno(rc) != .SUCCESS) return error.SystemResources;
            break :blk @intCast(rc);
        };
        waker.* = .{ .fd = fd, .references = .init(1), .gpa = gpa };
        return waker;
    }

    pub fn wake(waker: *Waker) void {
        if (win) {
            _ = k32.SetEvent(waker.fd);
            return;
        }
        if (mac) return linux.trigger(waker.fd);
        const one: u64 = 1;
        switch (linux.errno(linux.write(waker.fd, std.mem.asBytes(&one), @sizeOf(u64)))) {
            .SUCCESS, .AGAIN => {},
            else => unreachable,
        }
    }

    pub fn retain(waker: *Waker) void {
        _ = waker.references.fetchAdd(1, .monotonic);
    }

    pub fn release(waker: *Waker) void {
        if (waker.references.fetchSub(1, .acq_rel) != 1) return;
        closeFd(waker.fd);
        waker.gpa.destroy(waker);
    }

    pub fn drain(waker: *Waker) bool {
        if (win) return true;
        if (mac) return linux.consume(waker.fd);
        var counter: u64 = undefined;
        return switch (linux.errno(linux.read(waker.fd, std.mem.asBytes(&counter), @sizeOf(u64)))) {
            .SUCCESS => true,
            .AGAIN => false,
            else => unreachable,
        };
    }
};

const Watch = struct {
    fd: Fd,
    interest: Interest,
    callback: SourceCallback,
};

const SourceSlot = struct {
    generation: u32 = 0,
    watch: ?Watch = null,
};

const Due = struct {
    ns: u64,
    order: u64,

    fn before(a: Due, b: Due) bool {
        return a.ns < b.ns or (a.ns == b.ns and a.order < b.order);
    }
};

const TimerState = struct {
    callback: Callback,
    due: ?Due = null,
};

const TimerSlot = struct {
    generation: u32 = 0,
    timer: ?TimerState = null,
};

const Phase = enum { ready, running, finished };

pub const Loop = struct {
    gpa: Allocator,
    shared_waker: *Waker,
    on_wake: ?Callback,
    sources: []SourceSlot,
    timers: []TimerSlot,
    poll_fds: []Entry,
    on_message: ?Callback = null,
    source_limit: u32,
    timer_limit: u32,
    clock: Clock,
    poll_len: usize = 1,
    now_ns: u64,
    arm_count: u64 = 0,
    phase: Phase = .ready,
    stop_requested: bool = false,

    pub fn init(gpa: Allocator, options: Options) InitError!Loop {
        const source_limit = @min(options.max_sources orelse std.math.maxInt(u32), source_cap);
        const source_count = @min(options.max_sources orelse first_capacity, source_limit);
        const sources = try gpa.alloc(SourceSlot, source_count);
        errdefer gpa.free(sources);
        @memset(sources, .{});
        const timers = try gpa.alloc(TimerSlot, options.max_timers orelse first_capacity);
        errdefer gpa.free(timers);
        @memset(timers, .{});
        const poll_fds = try gpa.alloc(Entry, @as(usize, source_count) + 1);
        errdefer gpa.free(poll_fds);
        @memset(poll_fds, idle_entry);
        const shared = try Waker.create(gpa);
        poll_fds[0] = .{ .fd = shared.fd, .events = POLL.IN, .revents = 0 };
        return .{
            .gpa = gpa,
            .shared_waker = shared,
            .on_wake = options.on_wake,
            .sources = sources,
            .timers = timers,
            .poll_fds = poll_fds,
            .source_limit = source_limit,
            .timer_limit = options.max_timers orelse std.math.maxInt(u32),
            .clock = options.clock,
            .now_ns = readClock(options.clock),
        };
    }

    pub fn deinit(loop: *Loop) void {
        assert(loop.phase != .running);
        loop.shared_waker.release();
        loop.gpa.free(loop.poll_fds);
        loop.gpa.free(loop.timers);
        loop.gpa.free(loop.sources);
        loop.* = undefined;
    }

    pub fn watch(
        loop: *Loop,
        fd: Fd,
        interest: Interest,
        callback: SourceCallback,
    ) WatchError!Source {
        for (loop.sources) |slot| {
            const other = slot.watch orelse continue;
            if (other.fd == fd) return error.AlreadyWatched;
        }
        const index = for (loop.sources, 0..) |slot, i| {
            if (slot.watch == null) break i;
        } else try loop.growSources();
        if (!validFd(fd)) return error.InvalidDescriptor;
        const slot = &loop.sources[index];
        slot.watch = .{ .fd = fd, .interest = interest, .callback = callback };
        loop.poll_fds[index + 1] = pollEntry(fd, interest);
        loop.poll_len = @max(loop.poll_len, index + 2);
        return .{ .index = @intCast(index), .generation = slot.generation };
    }

    pub fn setInterest(loop: *Loop, source: Source, interest: Interest) void {
        const current = loop.watchOf(source);
        current.interest = interest;
        const entry = &loop.poll_fds[source.index + 1];
        entry.* = .{
            .fd = pollEntry(current.fd, interest).fd,
            .events = pollEvents(interest),
            .revents = entry.revents,
        };
    }

    pub fn unwatch(loop: *Loop, source: Source) void {
        _ = loop.watchOf(source);
        const slot = &loop.sources[source.index];
        slot.watch = null;
        slot.generation +%= 1;
        loop.poll_fds[source.index + 1] = idle_entry;
        while (loop.poll_len > 1 and loop.sources[loop.poll_len - 2].watch == null) {
            loop.poll_len -= 1;
        }
    }

    pub fn addTimer(loop: *Loop, callback: Callback) AddTimerError!Timer {
        const index = for (loop.timers, 0..) |slot, i| {
            if (slot.timer == null) break i;
        } else try loop.growTimers();
        const slot = &loop.timers[index];
        slot.timer = .{ .callback = callback };
        return .{ .index = @intCast(index), .generation = slot.generation };
    }

    pub fn arm(loop: *Loop, timer: Timer, delay_ms: u64) void {
        const state = loop.timerOf(timer);
        const ns = readClock(loop.clock) +| delay_ms *| ns_per_ms;
        const due = if (delay_ms == 0) ns else ceilMs(ns) *| ns_per_ms;
        state.due = .{ .ns = due, .order = loop.arm_count };
        loop.arm_count += 1;
    }

    pub fn disarm(loop: *Loop, timer: Timer) void {
        loop.timerOf(timer).due = null;
    }

    pub fn removeTimer(loop: *Loop, timer: Timer) void {
        _ = loop.timerOf(timer);
        const slot = &loop.timers[timer.index];
        slot.timer = null;
        slot.generation +%= 1;
    }

    pub fn now(loop: *const Loop) u64 {
        return loop.now_ns;
    }

    pub fn waker(loop: *const Loop) *Waker {
        return loop.shared_waker;
    }

    pub fn stop(loop: *Loop) void {
        loop.stop_requested = true;
    }

    pub fn run(loop: *Loop) RunError!void {
        assert(loop.phase == .ready);
        loop.phase = .running;
        defer loop.phase = .finished;
        while (true) {
            try loop.turn(loop.waitMs());
            if (loop.stop_requested) return;
        }
    }

    pub fn turn(loop: *Loop, timeout_ms: i32) RunError!void {
        if (win) try loop.waitHandles(timeout_ms) else while (true) {
            const rc = linux.poll(loop.poll_fds.ptr, loop.poll_len, timeout_ms);
            switch (linux.errno(rc)) {
                .SUCCESS => break,
                .INTR => continue,
                else => return error.WaitFailed,
            }
        }
        loop.now_ns = readClock(loop.clock);
        if (win) dispatchMessages();
        if (loop.on_message) |pump| pump.call();
        const armed_before = loop.arm_count;
        const wake_events = loop.poll_fds[0].revents;
        if (wake_events & POLL.NVAL != 0) return error.WaitFailed;
        if (wake_events != 0 and loop.shared_waker.drain()) {
            if (loop.on_wake) |on_wake| on_wake.call();
        }
        loop.fireSources();
        loop.fireTimers(armed_before);
    }

    fn waitHandles(loop: *Loop, timeout_ms: i32) RunError!void {
        var handles: [wait_handles]*anyopaque = undefined;
        var count: u32 = 0;
        for (loop.poll_fds[0..loop.poll_len]) |entry| {
            handles[count] = entry.fd orelse continue;
            count += 1;
        }
        const limit: u32 = if (timeout_ms < 0) 0xffffffff else @intCast(timeout_ms);
        const woke = k32.MsgWaitForMultipleObjectsEx(count, &handles, limit, 0x4ff, 4);
        if (woke == 0xffffffff) return error.WaitFailed;
        for (loop.poll_fds[0..loop.poll_len]) |*entry| {
            const handle = entry.fd orelse continue;
            const returned = woke < count and handles[woke] == handle;
            if (returned or k32.WaitForSingleObject(handle, 0) == 0) entry.revents = entry.events;
        }
    }

    pub fn waitMs(loop: *Loop) i32 {
        if (loop.stop_requested) return 0;
        const next = loop.nextTimer(std.math.maxInt(u64)) orelse return -1;
        const left = next.due.?.ns -| readClock(loop.clock);
        if (loop.clock == .manual) return if (left == 0) 0 else -1;
        return @intCast(@min(ceilMs(left), std.math.maxInt(i32)));
    }

    fn fireSources(loop: *Loop) void {
        var index: usize = 0;
        while (index < loop.sources.len) : (index += 1) {
            const entry = &loop.poll_fds[index + 1];
            const revents = entry.revents;
            entry.revents = 0;
            const current = loop.sources[index].watch orelse continue;
            const readiness = readinessOf(revents, current.interest);
            if (readiness == Readiness{}) continue;
            current.callback.function(current.callback.context, readiness);
        }
    }

    fn growSources(loop: *Loop) WatchError!usize {
        const old_len = loop.sources.len;
        if (old_len >= loop.source_limit) return error.SourcesFull;
        const new_len: usize = @min(@max(old_len * 2, first_capacity), loop.source_limit);
        const sources = try loop.gpa.alloc(SourceSlot, new_len);
        errdefer loop.gpa.free(sources);
        const poll_fds = try loop.gpa.alloc(Entry, new_len + 1);
        @memcpy(sources[0..old_len], loop.sources);
        @memset(sources[old_len..], .{});
        @memcpy(poll_fds[0 .. old_len + 1], loop.poll_fds);
        @memset(poll_fds[old_len + 1 ..], idle_entry);
        loop.gpa.free(loop.sources);
        loop.gpa.free(loop.poll_fds);
        loop.sources = sources;
        loop.poll_fds = poll_fds;
        return old_len;
    }

    fn growTimers(loop: *Loop) AddTimerError!usize {
        const old_len = loop.timers.len;
        if (old_len >= loop.timer_limit) return error.TimersFull;
        const new_len: usize = @min(@max(old_len * 2, first_capacity), loop.timer_limit);
        const timers = try loop.gpa.alloc(TimerSlot, new_len);
        @memcpy(timers[0..old_len], loop.timers);
        @memset(timers[old_len..], .{});
        loop.gpa.free(loop.timers);
        loop.timers = timers;
        return old_len;
    }

    fn fireTimers(loop: *Loop, armed_before: u64) void {
        while (loop.nextTimer(armed_before)) |next| {
            if (next.due.?.ns > loop.now_ns) return;
            next.due = null;
            next.callback.call();
        }
    }

    fn nextTimer(loop: *Loop, armed_before: u64) ?*TimerState {
        var best: ?*TimerState = null;
        for (loop.timers) |*slot| {
            if (slot.timer) |*state| {
                const due = state.due orelse continue;
                if (due.order >= armed_before) continue;
                if (best == null or due.before(best.?.due.?)) best = state;
            }
        }
        return best;
    }

    fn watchOf(loop: *Loop, source: Source) *Watch {
        const slot = &loop.sources[source.index];
        assert(slot.generation == source.generation);
        return &slot.watch.?;
    }

    fn timerOf(loop: *Loop, timer: Timer) *TimerState {
        const slot = &loop.timers[timer.index];
        assert(slot.generation == timer.generation);
        return &slot.timer.?;
    }
};

fn dispatchMessages() void {
    var message: Message = undefined;
    while (k32.PeekMessageW(&message, null, 0, 0, 1) != 0) {
        _ = k32.TranslateMessage(&message);
        _ = k32.DispatchMessageW(&message);
    }
}

const idle_entry: Entry = .{ .fd = no_fd, .events = 0, .revents = 0 };

fn validFd(fd: Fd) bool {
    if (win) return true;
    return linux.errno(linux.fcntl(fd, linux.F.GETFD, 0)) == .SUCCESS;
}

fn pollEntry(fd: Fd, interest: Interest) Entry {
    return .{
        .fd = if (interest == .none) no_fd else fd,
        .events = pollEvents(interest),
        .revents = 0,
    };
}

fn pollEvents(interest: Interest) i16 {
    return switch (interest) {
        .none => 0,
        .read => POLL.IN,
        .write => POLL.OUT,
        .read_write => POLL.IN | POLL.OUT,
    };
}

fn readinessOf(revents: i16, interest: Interest) Readiness {
    if (interest == .none) return .{};
    const events = revents & (pollEvents(interest) | POLL.HUP | POLL.ERR | POLL.NVAL);
    return .{
        .readable = events & POLL.IN != 0,
        .writable = events & POLL.OUT != 0,
        .hangup = events & POLL.HUP != 0,
        .failure = events & (POLL.ERR | POLL.NVAL) != 0,
    };
}

pub fn ceilMs(ns: u64) u64 {
    return if (ns == 0) 0 else (ns - 1) / ns_per_ms + 1;
}

fn readClock(clock: Clock) u64 {
    return switch (clock) {
        .monotonic => monotonicNs(),
        .manual => |manual| manual.read(),
    };
}

pub fn monotonicNs() u64 {
    if (win) {
        var count: i64 = 0;
        var frequency: i64 = 1;
        _ = k32.QueryPerformanceCounter(&count);
        _ = k32.QueryPerformanceFrequency(&frequency);
        const numer = @as(u128, @intCast(count)) * std.time.ns_per_s;
        return @intCast(numer / @as(u128, @intCast(frequency)));
    }
    var ts: linux.timespec = undefined;
    switch (linux.errno(linux.clock_gettime(.MONOTONIC, &ts))) {
        .SUCCESS => {},
        else => unreachable,
    }
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

const MainThread = struct {
    io: std.Io,
    event: std.Io.Event = .unset,
    job: ?Callback = null,
    run_loop: if (mac) ?linux.MainLoop else void = if (mac) null else {},

    fn wake(main: *MainThread) void {
        if (mac) if (main.run_loop) |*run_loop| return run_loop.wake();
        main.event.set(main.io);
    }

    fn wait(main: *MainThread) void {
        if (mac) if (main.run_loop) |*run_loop| return run_loop.wait();
        main.event.waitUncancelable(main.io);
    }
};

var main_thread: ?*MainThread = null;

pub fn lendMain(io: std.Io, comptime body: anytype, args: std.meta.ArgsTuple(@TypeOf(body))) u8 {
    var lent: MainThread = .{ .io = io };
    if (mac) {
        lent.run_loop = @as(linux.MainLoop, undefined);
        if (!lent.run_loop.?.open()) lent.run_loop = null;
    }
    defer if (mac) if (lent.run_loop) |*run_loop| run_loop.close();
    main_thread = &lent;
    defer main_thread = null;
    var status: u8 = 1;
    const Body = struct {
        fn run(main: *MainThread, given: @TypeOf(args), out: *u8) void {
            out.* = @call(.auto, body, given);
            main.wake();
        }
    };
    const thread = std.Thread.spawn(.{}, Body.run, .{ &lent, args, &status }) catch
        return @call(.auto, body, args);
    lent.wait();
    if (lent.job) |job| job.call();
    thread.join();
    return status;
}

pub fn runOnMain(job: Callback) bool {
    const main = main_thread orelse return false;
    main.job = job;
    main.wake();
    return true;
}

pub fn closeFd(fd: Fd) void {
    if (win) {
        _ = k32.CloseHandle(fd);
        return;
    }
    switch (linux.errno(linux.close(fd))) {
        .SUCCESS, .INTR => {},
        else => unreachable,
    }
}

pub fn duplicate(fd: Fd) ?Fd {
    if (win) {
        var copy: ?Fd = null;
        const self: Fd = @ptrFromInt(std.math.maxInt(usize));
        return if (k32.DuplicateHandle(self, fd, self, &copy, 0, 0, 2) != 0) copy else null;
    }
    const rc = linux.fcntl(fd, linux.F.DUPFD_CLOEXEC, 0);
    return if (linux.errno(rc) == .SUCCESS) @intCast(rc) else null;
}

const testing = std.testing;

pub fn socketPair() error{SocketPairFailed}![2]Fd {
    if (win) {
        const first = k32.CreateEventW(null, 1, 0, null) orelse return error.SocketPairFailed;
        errdefer closeFd(first);
        return .{ first, k32.CreateEventW(null, 1, 0, null) orelse return error.SocketPairFailed };
    }
    if (mac) return linux.socketPair();
    var fds: [2]linux.fd_t = undefined;
    const kind = linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK;
    while (true) switch (linux.errno(linux.socketpair(linux.AF.UNIX, kind, 0, &fds))) {
        .SUCCESS => return fds,
        .INTR => {},
        else => return error.SocketPairFailed,
    };
}

pub fn writeByte(fd: Fd) error{WriteFailed}!void {
    if (win) {
        if (k32.SetEvent(fd) == 0) return error.WriteFailed;
        return;
    }
    const one = [_]u8{1};
    const flags = if (mac) 0 else linux.MSG.NOSIGNAL;
    const sent = if (mac) linux.write(fd, &one, 1) else linux.sendto(fd, &one, 1, flags, null, 0);
    if (linux.errno(sent) != .SUCCESS) return error.WriteFailed;
}

const Tally = struct {
    loop: *Loop,
    stops: bool = true,
    count: u32 = 0,
    fired_ns: u64 = 0,

    fn fire(tally: *Tally) void {
        tally.count += 1;
        tally.fired_ns = monotonicNs();
        if (tally.stops) tally.loop.stop();
    }
};

const Probe = struct {
    loop: ?*Loop = null,
    count: u32 = 0,
    last: Readiness = .{},

    fn hit(probe: *Probe, readiness: Readiness) void {
        probe.count += 1;
        probe.last = readiness;
        if (probe.loop) |loop| loop.stop();
    }
};

fn setDue(loop: *Loop, timer: Timer, ns: u64) void {
    loop.timerOf(timer).due.?.ns = ns;
}

test "a 0 ms delay waits 0 ms; a later deadline is a whole millisecond and never fires early" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 0, .max_timers = 1 });
    defer loop.deinit();
    var tally: Tally = .{ .loop = &loop };
    const timer = try loop.addTimer(.init(&tally, Tally.fire));
    loop.arm(timer, 0);
    try testing.expectEqual(0, loop.waitMs());
    const start = monotonicNs();
    loop.arm(timer, 20);
    const due = loop.timerOf(timer).due.?.ns;
    try testing.expectEqual(0, due % ns_per_ms);
    try testing.expect(due >= start + 20 * ns_per_ms);
    try loop.run();
    try testing.expectEqual(1, tally.count);
    try testing.expect(tally.fired_ns >= due);
    try testing.expect(loop.now() >= due);
}

test "a delay near the maximum saturates and gives no wait limit overflow" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 0, .max_timers = 1 });
    defer loop.deinit();
    var tally: Tally = .{ .loop = &loop };
    const timer = try loop.addTimer(.init(&tally, Tally.fire));
    loop.arm(timer, std.math.maxInt(u64));
    try testing.expectEqual(std.math.maxInt(i32), loop.waitMs());
}

const Order = struct {
    loop: *Loop,
    ids: [3]u8 = undefined,
    len: usize = 0,
};

const Mark = struct {
    order: *Order,
    id: u8,

    fn fire(mark: *Mark) void {
        const order = mark.order;
        order.ids[order.len] = mark.id;
        order.len += 1;
        if (order.len == order.ids.len) order.loop.stop();
    }
};

test "timers with equal deadlines fire in arm order" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 0, .max_timers = 3 });
    defer loop.deinit();
    var order: Order = .{ .loop = &loop };
    var marks: [3]Mark = undefined;
    var timers: [3]Timer = undefined;
    for (&marks, &timers, 0..) |*mark, *timer, id| {
        mark.* = .{ .order = &order, .id = @intCast(id) };
        timer.* = try loop.addTimer(.init(mark, Mark.fire));
    }
    loop.arm(timers[2], 1);
    loop.arm(timers[0], 1);
    loop.arm(timers[1], 1);
    const due = loop.timerOf(timers[1]).due.?.ns;
    for (timers) |timer| setDue(&loop, timer, due);
    try loop.run();
    try testing.expectEqualSlices(u8, &.{ 2, 0, 1 }, &order.ids);
}

test "stop inside a timer callback ends run after the due timers of the turn" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 0, .max_timers = 3 });
    defer loop.deinit();
    var first: Tally = .{ .loop = &loop };
    var second: Tally = .{ .loop = &loop, .stops = false };
    var later: Tally = .{ .loop = &loop, .stops = false };
    const t_first = try loop.addTimer(.init(&first, Tally.fire));
    const t_second = try loop.addTimer(.init(&second, Tally.fire));
    const t_later = try loop.addTimer(.init(&later, Tally.fire));
    loop.arm(t_first, 5);
    loop.arm(t_second, 5);
    loop.arm(t_later, 1000);
    setDue(&loop, t_second, loop.timerOf(t_first).due.?.ns);
    try loop.run();
    try testing.expectEqual(1, first.count);
    try testing.expectEqual(1, second.count);
    try testing.expectEqual(0, later.count);
}

test "disarm and removeTimer prevent the call" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 0, .max_timers = 3 });
    defer loop.deinit();
    var disarmed: Tally = .{ .loop = &loop };
    var removed: Tally = .{ .loop = &loop };
    var stopper: Tally = .{ .loop = &loop };
    const t_disarmed = try loop.addTimer(.init(&disarmed, Tally.fire));
    const t_removed = try loop.addTimer(.init(&removed, Tally.fire));
    const t_stop = try loop.addTimer(.init(&stopper, Tally.fire));
    loop.arm(t_disarmed, 1);
    loop.arm(t_removed, 1);
    loop.arm(t_stop, 10);
    loop.disarm(t_disarmed);
    loop.removeTimer(t_removed);
    try loop.run();
    try testing.expectEqual(0, disarmed.count);
    try testing.expectEqual(0, removed.count);
    try testing.expectEqual(1, stopper.count);
    const again = try loop.addTimer(.init(&removed, Tally.fire));
    try testing.expectEqual(t_removed.index, again.index);
    try testing.expect(again.generation != t_removed.generation);
}

test "interest none gives no call after the peer closes" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 1, .max_timers = 1 });
    defer loop.deinit();
    const fds = try socketPair();
    defer closeFd(fds[0]);
    var probe: Probe = .{};
    _ = try loop.watch(fds[0], .none, .init(&probe, Probe.hit));
    closeFd(fds[1]);
    var stopper: Tally = .{ .loop = &loop };
    loop.arm(try loop.addTimer(.init(&stopper, Tally.fire)), 30);
    try loop.run();
    try testing.expectEqual(0, probe.count);
}

test "a byte to a closed peer fails and raises no SIGPIPE" {
    if (win) return error.SkipZigTest;
    const default: std.posix.Sigaction = .{
        .handler = .{ .handler = std.posix.SIG.DFL },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    var old: std.posix.Sigaction = undefined;
    std.posix.sigaction(.PIPE, &default, &old);
    defer std.posix.sigaction(.PIPE, &old, null);
    const fds = try socketPair();
    closeFd(fds[0]);
    defer closeFd(fds[1]);
    try testing.expectError(error.WriteFailed, writeByte(fds[1]));
}

test "read interest reports readable and hangup; setInterest none masks the result" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 1, .max_timers = 0 });
    defer loop.deinit();
    const fds = try socketPair();
    defer closeFd(fds[0]);
    var probe: Probe = .{ .loop = &loop };
    const source = try loop.watch(fds[0], .read, .init(&probe, Probe.hit));
    try writeByte(fds[1]);
    closeFd(fds[1]);
    try loop.run();
    try testing.expectEqual(1, probe.count);
    try testing.expect(probe.last.readable);
    try testing.expect(probe.last.hangup);
    try testing.expect(!probe.last.writable);
    loop.setInterest(source, .none);
    try testing.expectEqual(Readiness{}, readinessOf(linux.POLL.IN | linux.POLL.HUP, .none));
    try testing.expectEqual(-1, loop.poll_fds[source.index + 1].fd);
}

test "write interest reports writable" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 1, .max_timers = 0 });
    defer loop.deinit();
    const fds = try socketPair();
    defer closeFd(fds[0]);
    defer closeFd(fds[1]);
    var probe: Probe = .{ .loop = &loop };
    _ = try loop.watch(fds[0], .write, .init(&probe, Probe.hit));
    try loop.run();
    try testing.expectEqual(Readiness{ .writable = true }, probe.last);
}

const Rewire = struct {
    loop: *Loop,
    b: Source,
    c: Source,
    d_fd: linux.fd_t,
    d_probe: *Probe,
    d: ?WatchError!Source = null,

    fn hit(rewire: *Rewire, readiness: Readiness) void {
        _ = readiness;
        rewire.loop.unwatch(rewire.b);
        rewire.loop.unwatch(rewire.c);
        rewire.d = rewire.loop.watch(rewire.d_fd, .read, .init(rewire.d_probe, Probe.hit));
        rewire.loop.stop();
    }
};

test "a result of an unwatched source never reaches a later source in its slot" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 3, .max_timers = 0 });
    defer loop.deinit();
    var pairs: [4][2]linux.fd_t = undefined;
    var open: usize = 0;
    defer for (pairs[0..open]) |pair| {
        closeFd(pair[0]);
        closeFd(pair[1]);
    };
    for (&pairs) |*pair| {
        pair.* = try socketPair();
        open += 1;
    }
    for (pairs[0..3]) |pair| try writeByte(pair[1]);
    var b_probe: Probe = .{};
    var c_probe: Probe = .{};
    var d_probe: Probe = .{};
    var rewire: Rewire = undefined;
    const a = try loop.watch(pairs[0][0], .read, .init(&rewire, Rewire.hit));
    rewire = .{
        .loop = &loop,
        .b = try loop.watch(pairs[1][0], .read, .init(&b_probe, Probe.hit)),
        .c = try loop.watch(pairs[2][0], .read, .init(&c_probe, Probe.hit)),
        .d_fd = pairs[3][0],
        .d_probe = &d_probe,
    };
    try testing.expectEqual(0, a.index);
    try loop.run();
    const d = try rewire.d.?;
    try testing.expectEqual(rewire.b.index, d.index);
    try testing.expectEqual(0, b_probe.count);
    try testing.expectEqual(0, c_probe.count);
    try testing.expectEqual(0, d_probe.count);
}

fn wakeMany(waker: *Waker) void {
    for (0..250) |_| waker.wake();
}

test "1000 wakes from 4 threads before a turn give one on_wake" {
    var wakes: u32 = 0;
    const Count = struct {
        fn add(count: *u32) void {
            count.* += 1;
        }
    };
    var loop: Loop = try .init(testing.allocator, .{
        .max_sources = 0,
        .max_timers = 1,
        .on_wake = .init(&wakes, Count.add),
    });
    defer loop.deinit();
    var threads: [4]std.Thread = undefined;
    var spawned: usize = 0;
    defer for (threads[0..spawned]) |thread| thread.join();
    for (&threads) |*thread| {
        thread.* = try std.Thread.spawn(.{}, wakeMany, .{loop.waker()});
        spawned += 1;
    }
    for (threads) |thread| thread.join();
    spawned = 0;
    var stopper: Tally = .{ .loop = &loop };
    loop.arm(try loop.addTimer(.init(&stopper, Tally.fire)), 20);
    try loop.run();
    try testing.expectEqual(1, wakes);
}

test "a wake after deinit and before the last release is safe" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 0, .max_timers = 0 });
    const waker = loop.waker();
    waker.retain();
    loop.deinit();
    waker.wake();
    waker.release();
}

var interrupts: std.atomic.Value(u32) = .init(0);

fn countInterrupt(_: std.posix.SIG) callconv(.c) void {
    _ = interrupts.fetchAdd(1, .monotonic);
}

const SignalTarget = if (mac) std.c.pthread_t else linux.pid_t;

fn interruptAfter(target: SignalTarget) !void {
    try testing.io.sleep(.fromMilliseconds(20), .awake);
    if (mac) {
        if (std.c.pthread_kill(target, .USR1) != 0) return error.SignalFailed;
    } else if (linux.errno(linux.tgkill(linux.getpid(), target, .USR1)) != .SUCCESS) {
        return error.SignalFailed;
    }
}

test "a signal during the wait does not end run" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 0, .max_timers = 1 });
    defer loop.deinit();
    var stopper: Tally = .{ .loop = &loop };
    loop.arm(try loop.addTimer(.init(&stopper, Tally.fire)), 100);
    const action: std.posix.Sigaction = .{
        .handler = .{ .handler = &countInterrupt },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    var previous: std.posix.Sigaction = undefined;
    std.posix.sigaction(.USR1, &action, &previous);
    defer std.posix.sigaction(.USR1, &previous, null);
    interrupts.store(0, .monotonic);
    {
        const target: SignalTarget = if (mac) std.c.pthread_self() else linux.gettid();
        const thread = try std.Thread.spawn(.{}, interruptAfter, .{target});
        defer thread.join();
        try loop.run();
    }
    try testing.expectEqual(1, interrupts.load(.monotonic));
    try testing.expectEqual(1, stopper.count);
}

test "watch errors" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 1, .max_timers = 0 });
    defer loop.deinit();
    var probe: Probe = .{};
    const bad = loop.watch(std.math.maxInt(i32), .read, .init(&probe, Probe.hit));
    try testing.expectError(error.InvalidDescriptor, bad);
    const fds = try socketPair();
    defer closeFd(fds[0]);
    defer closeFd(fds[1]);
    const source = try loop.watch(fds[0], .read, .init(&probe, Probe.hit));
    const dup = loop.watch(fds[0], .write, .init(&probe, Probe.hit));
    try testing.expectError(error.AlreadyWatched, dup);
    try testing.expectError(error.SourcesFull, loop.watch(fds[1], .read, .init(&probe, Probe.hit)));
    loop.unwatch(source);
    const again = try loop.watch(fds[1], .read, .init(&probe, Probe.hit));
    try testing.expectEqual(source.index, again.index);
    try testing.expect(again.generation != source.generation);
}

test "addTimer reports TimersFull" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 0, .max_timers = 1 });
    defer loop.deinit();
    var tally: Tally = .{ .loop = &loop };
    _ = try loop.addTimer(.init(&tally, Tally.fire));
    try testing.expectError(error.TimersFull, loop.addTimer(.init(&tally, Tally.fire)));
}

fn initDeinit(gpa: Allocator) !void {
    var loop: Loop = try .init(gpa, .{ .max_sources = 2, .max_timers = 2 });
    loop.deinit();
}

test "init frees all memory on each allocation failure" {
    try testing.checkAllAllocationFailures(testing.allocator, initDeinit, .{});
}

test ceilMs {
    try testing.expectEqual(0, ceilMs(0));
    try testing.expectEqual(1, ceilMs(1));
    try testing.expectEqual(1, ceilMs(ns_per_ms));
    try testing.expectEqual(2, ceilMs(ns_per_ms + 1));
}

test "stop before run gives one turn without a wait" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 0, .max_timers = 1 });
    defer loop.deinit();
    var guard: Tally = .{ .loop = &loop, .stops = false };
    loop.arm(try loop.addTimer(.init(&guard, Tally.fire)), 1000);
    loop.stop();
    try loop.run();
    try testing.expectEqual(0, guard.count);
}

const Rearm = struct {
    loop: *Loop,
    timer: Timer = undefined,
    count: u32 = 0,

    fn fire(rearm: *Rearm) void {
        rearm.count += 1;
        if (rearm.count == 3) return rearm.loop.stop();
        rearm.loop.arm(rearm.timer, 0);
        setDue(rearm.loop, rearm.timer, rearm.loop.now());
    }
};

test "a timer armed in a callback fires in a later turn, also when it is due" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 1, .max_timers = 1 });
    defer loop.deinit();
    const fds = try socketPair();
    defer closeFd(fds[0]);
    defer closeFd(fds[1]);
    var turns: Probe = .{};
    _ = try loop.watch(fds[0], .write, .init(&turns, Probe.hit));
    var rearm: Rearm = .{ .loop = &loop };
    rearm.timer = try loop.addTimer(.init(&rearm, Rearm.fire));
    loop.arm(rearm.timer, 0);
    setDue(&loop, rearm.timer, 0);
    try loop.run();
    try testing.expectEqual(3, rearm.count);
    try testing.expectEqual(3, turns.count);
}

test "poll gets only the wake entry and the entries up to the last watched source" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 64, .max_timers = 1 });
    defer loop.deinit();
    const fds = try socketPair();
    defer closeFd(fds[0]);
    defer closeFd(fds[1]);
    var probe: Probe = .{};
    const first = try loop.watch(fds[0], .read, .init(&probe, Probe.hit));
    const second = try loop.watch(fds[1], .read, .init(&probe, Probe.hit));
    try testing.expectEqual(3, loop.poll_len);
    loop.unwatch(first);
    try testing.expectEqual(3, loop.poll_len);
    loop.unwatch(second);
    try testing.expectEqual(1, loop.poll_len);
    var stopper: Tally = .{ .loop = &loop };
    loop.arm(try loop.addTimer(.init(&stopper, Tally.fire)), 1);
    const old = try std.posix.getrlimit(.NOFILE);
    try std.posix.setrlimit(.NOFILE, .{ .cur = 16, .max = old.max });
    const result = loop.run();
    try std.posix.setrlimit(.NOFILE, old);
    try result;
    try testing.expectEqual(1, stopper.count);
}

fn reopenWake(fd: Fd) !void {
    const spare = try Waker.create(testing.allocator);
    defer spare.gpa.destroy(spare);
    if (spare.fd == fd) return;
    defer closeFd(spare.fd);
    if (mac) {
        if (std.c.dup2(spare.fd, fd) == -1) return error.DupFailed;
    } else {
        const flags: u32 = @bitCast(linux.O{ .CLOEXEC = true });
        if (linux.errno(linux.dup3(spare.fd, fd, flags)) != .SUCCESS) return error.DupFailed;
    }
}

test "a closed wake descriptor ends run with WaitFailed before any callback" {
    var wakes: u32 = 0;
    const Count = struct {
        fn add(count: *u32) void {
            count.* += 1;
        }
    };
    var loop: Loop = try .init(testing.allocator, .{
        .max_sources = 0,
        .max_timers = 1,
        .on_wake = .init(&wakes, Count.add),
    });
    defer loop.deinit();
    var tally: Tally = .{ .loop = &loop };
    const timer = try loop.addTimer(.init(&tally, Tally.fire));
    loop.arm(timer, 0);
    setDue(&loop, timer, 0);
    const fd = loop.waker().fd;
    closeFd(fd);
    const result = loop.run();
    try reopenWake(fd);
    try testing.expectError(error.WaitFailed, result);
    try testing.expectEqual(0, wakes);
    try testing.expectEqual(0, tally.count);
}


test "no limit: 40 sources grow the pool, handles stay valid, all get readiness" {
    var loop: Loop = try .init(testing.allocator, .{});
    defer loop.deinit();
    var pairs: [40][2]linux.fd_t = undefined;
    var handles: [40]Source = undefined;
    var probe: Probe = .{};
    for (&pairs, &handles) |*pair, *handle| {
        pair.* = try socketPair();
        try writeByte(pair[1]);
        handle.* = try loop.watch(pair[0], .read, .init(&probe, Probe.hit));
    }
    defer for (pairs) |pair| {
        closeFd(pair[0]);
        closeFd(pair[1]);
    };
    try testing.expectEqual(64, loop.sources.len);
    loop.unwatch(handles[3]);
    loop.setInterest(handles[0], .none);
    loop.stop();
    try loop.run();
    try testing.expectEqual(38, probe.count);
}

const Grower = struct {
    loop: *Loop,
    extra: linux.fd_t,
    probe: *Probe,
    calls: u32 = 0,

    fn hit(grower: *Grower, _: Readiness) void {
        grower.calls += 1;
        const cb = SourceCallback.init(grower.probe, Probe.hit);
        _ = grower.loop.watch(grower.extra, .read, cb) catch unreachable;
    }
};

test "a watch inside a callback grows the pool; the new source waits for the next turn" {
    var loop: Loop = try .init(testing.allocator, .{ .max_timers = 0 });
    defer loop.deinit();
    var pairs: [17][2]linux.fd_t = undefined;
    for (&pairs) |*pair| {
        pair.* = try socketPair();
        try writeByte(pair[1]);
    }
    defer for (pairs) |pair| {
        closeFd(pair[0]);
        closeFd(pair[1]);
    };
    var probe: Probe = .{};
    var grower: Grower = .{ .loop = &loop, .extra = pairs[16][0], .probe = &probe };
    _ = try loop.watch(pairs[0][0], .read, .init(&grower, Grower.hit));
    for (pairs[1..16]) |pair| _ = try loop.watch(pair[0], .read, .init(&probe, Probe.hit));
    try testing.expectEqual(16, loop.sources.len);
    loop.stop();
    try loop.run();
    try testing.expectEqual(32, loop.sources.len);
    try testing.expectEqual(1, grower.calls);
    try testing.expectEqual(15, probe.count);
}

test "OutOfMemory at growth keeps the pools and every source and timer" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 4 });
    var loop: Loop = try .init(failing.allocator(), .{});
    defer loop.deinit();
    var pairs: [17][2]linux.fd_t = undefined;
    for (&pairs) |*pair| {
        pair.* = try socketPair();
        try writeByte(pair[1]);
    }
    defer for (pairs) |pair| {
        closeFd(pair[0]);
        closeFd(pair[1]);
    };
    var probe: Probe = .{};
    for (pairs[0..16]) |pair| _ = try loop.watch(pair[0], .read, .init(&probe, Probe.hit));
    const cb = SourceCallback.init(&probe, Probe.hit);
    try testing.expectError(error.OutOfMemory, loop.watch(pairs[16][0], .read, cb));
    try testing.expectError(error.OutOfMemory, loop.watch(std.math.maxInt(i32), .read, cb));
    var tally: Tally = .{ .loop = &loop, .stops = false };
    var timers: [16]Timer = undefined;
    for (&timers) |*timer| timer.* = try loop.addTimer(.init(&tally, Tally.fire));
    try testing.expectError(error.OutOfMemory, loop.addTimer(.init(&tally, Tally.fire)));
    try testing.expectEqual(16, loop.sources.len);
    try testing.expectEqual(16, loop.timers.len);
    for (timers) |timer| {
        loop.arm(timer, 0);
        setDue(&loop, timer, 0);
    }
    loop.stop();
    try loop.run();
    try testing.expectEqual(16, probe.count);
    try testing.expectEqual(16, tally.count);
}

test "a set limit keeps the full pool from init and never grows" {
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 2, .max_timers = 20 });
    defer loop.deinit();
    try testing.expectEqual(2, loop.sources.len);
    try testing.expectEqual(20, loop.timers.len);
    var tally: Tally = .{ .loop = &loop };
    for (0..20) |_| _ = try loop.addTimer(.init(&tally, Tally.fire));
    try testing.expectError(error.TimersFull, loop.addTimer(.init(&tally, Tally.fire)));
}

test ManualClock {
    var clock: ManualClock = .{};
    try testing.expectEqual(0, clock.read());
    clock.advance(5);
    clock.advance(std.math.maxInt(u64));
    try testing.expectEqual(std.math.maxInt(u64), clock.read());
}

const Script = struct {
    loop: *Loop,
    clock: *ManualClock,
    self: Timer = undefined,
    steps: []const u64,
    step: usize = 0,
    fired: std.ArrayList(u64) = .empty,
    turns: [8][]const u8 = undefined,
    text: [8][64]u8 = undefined,

    fn label(script: *Script, value: u64) void {
        script.fired.appendAssumeCapacity(value);
    }

    fn run(script: *Script) void {
        if (script.step > 0) {
            var writer: std.Io.Writer = .fixed(&script.text[script.step - 1]);
            for (script.fired.items, 0..) |value, i| {
                if (i > 0) writer.writeByte(',') catch unreachable;
                writer.print("{d}", .{value}) catch unreachable;
            }
            if (script.fired.items.len == 0) writer.writeByte('-') catch unreachable;
            script.turns[script.step - 1] = writer.buffered();
            script.fired.clearRetainingCapacity();
        }
        if (script.step == script.steps.len) return script.loop.stop();
        script.clock.advance(script.steps[script.step]);
        script.step += 1;
        script.loop.arm(script.self, 0);
    }
};

const Labelled = struct {
    script: *Script,
    value: u64,

    fn fire(labelled: *Labelled) void {
        labelled.script.label(labelled.value);
    }
};

test "manual clock: due timers fire in deadline order only after advance" {
    var clock: ManualClock = .{};
    var loop: Loop = try .init(testing.allocator, .{ .clock = .{ .manual = &clock } });
    defer loop.deinit();
    const s = std.time.ns_per_s;
    var script: Script = .{ .loop = &loop, .clock = &clock, .steps = &.{ 10 * s, 15 * s, 5 * s } };
    var buffer: [8]u64 = undefined;
    script.fired = .initBuffer(&buffer);
    var labelled: [5]Labelled = undefined;
    for (&labelled, [_]u64{ 30, 5, 25, 8, 20 }) |*item, seconds| {
        item.* = .{ .script = &script, .value = seconds };
        loop.arm(try loop.addTimer(.init(item, Labelled.fire)), seconds * 1000);
    }
    script.self = try loop.addTimer(.init(&script, Script.run));
    loop.arm(script.self, 0);
    try loop.run();
    try testing.expectEqualStrings("5,8", script.turns[0]);
    try testing.expectEqualStrings("20,25", script.turns[1]);
    try testing.expectEqualStrings("30", script.turns[2]);
    try testing.expectEqual(30_000 * ns_per_ms, loop.now());
}

fn advanceAndWake(clock: *ManualClock, waker: *Waker, delta_ns: u64) void {
    testing.io.sleep(.fromMilliseconds(20), .awake) catch {};
    clock.advance(delta_ns);
    waker.wake();
}

test "manual clock: an advance and a wake from another thread fire the due timer" {
    var clock: ManualClock = .{};
    var loop: Loop = try .init(testing.allocator, .{ .clock = .{ .manual = &clock } });
    defer loop.deinit();
    var tally: Tally = .{ .loop = &loop };
    loop.arm(try loop.addTimer(.init(&tally, Tally.fire)), 5000);
    const args = .{ &clock, loop.waker(), 5000 * ns_per_ms };
    const thread = try std.Thread.spawn(.{}, advanceAndWake, args);
    try loop.run();
    thread.join();
    try testing.expectEqual(1, tally.count);
    try testing.expectEqual(5000 * ns_per_ms, loop.now());
}

test {
    _ = vtable;
}
