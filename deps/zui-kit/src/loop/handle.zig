// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const loop = @import("root.zig");

pub const Fd = loop.Fd;
pub const Interest = loop.Interest;
pub const Readiness = loop.Readiness;
pub const Source = loop.Source;
pub const Timer = loop.Timer;
pub const Callback = loop.Callback;
pub const SourceCallback = loop.SourceCallback;
pub const WatchError = loop.WatchError;
pub const AddTimerError = loop.AddTimerError;

pub const Watcher = struct {
    source: ?Source = null,
    callback: SourceCallback = undefined,
};

fn fnParam(comptime F: type, comptime idx: usize) type {
    const info = @typeInfo(F).@"fn";
    return if (@hasField(@TypeOf(info), "param_types"))
        info.param_types[idx].?
    else
        info.params[idx].type.?;
}

pub const EventLoop = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        watch: *const fn (*anyopaque, *Watcher, Fd, Interest) WatchError!void,
        set_interest: *const fn (*anyopaque, Source, Interest) void,
        unwatch: *const fn (*anyopaque, Source) void,
        add_timer: *const fn (*anyopaque, Callback) AddTimerError!Timer,
        arm: *const fn (*anyopaque, Timer, u64) void,
        disarm: *const fn (*anyopaque, Timer) void,
        remove_timer: *const fn (*anyopaque, Timer) void,
        now: *const fn (*anyopaque) u64,
        set_on_message: *const fn (*anyopaque, ?Callback) void,
    };

    pub fn from(target: anytype) EventLoop {
        const Ptr = @TypeOf(target);
        const L = @typeInfo(Ptr).pointer.child;
        const Impl = struct {
            const ExtInterest = fnParam(@TypeOf(L.watch), 2);
            const ExtSrcCb = fnParam(@TypeOf(L.watch), 3);
            const ExtCb = fnParam(@TypeOf(L.addTimer), 1);
            const ExtSource = fnParam(@TypeOf(L.unwatch), 1);
            const ExtTimer = fnParam(@TypeOf(L.removeTimer), 1);
            const ExtReady = fnParam(
                @typeInfo(@FieldType(ExtSrcCb, "function")).pointer.child,
                1,
            );

            fn toExtInterest(interest: Interest) ExtInterest {
                return switch (interest) {
                    .none => .none,
                    .read => .read,
                    .write => .write,
                    .read_write => .read_write,
                };
            }

            fn onReady(raw: *anyopaque, r: ExtReady) void {
                const w: *Watcher = @ptrCast(@alignCast(raw));
                w.callback.function(w.callback.context, .{
                    .readable = r.readable,
                    .writable = r.writable,
                    .hangup = r.hangup,
                    .failure = r.failure,
                });
            }

            fn watchImpl(
                raw: *anyopaque,
                slot: *Watcher,
                fd: Fd,
                interest: Interest,
            ) WatchError!void {
                const self: *L = @ptrCast(@alignCast(raw));
                const cb: ExtSrcCb = .{ .context = slot, .function = onReady };
                const src = self.watch(fd, toExtInterest(interest), cb) catch |err| switch (err) {
                    error.SourcesFull => return error.SourcesFull,
                    error.AlreadyWatched => return error.AlreadyWatched,
                    error.InvalidDescriptor => return error.InvalidDescriptor,
                    error.OutOfMemory => return error.OutOfMemory,
                };
                slot.source = .{ .index = src.index, .generation = src.generation };
            }

            fn setInterestImpl(raw: *anyopaque, source: Source, interest: Interest) void {
                const self: *L = @ptrCast(@alignCast(raw));
                const ext: ExtSource = .{ .index = source.index, .generation = source.generation };
                self.setInterest(ext, toExtInterest(interest));
            }

            fn unwatchImpl(raw: *anyopaque, source: Source) void {
                const self: *L = @ptrCast(@alignCast(raw));
                const ext: ExtSource = .{ .index = source.index, .generation = source.generation };
                self.unwatch(ext);
            }

            fn addTimerImpl(raw: *anyopaque, cb: Callback) AddTimerError!Timer {
                const self: *L = @ptrCast(@alignCast(raw));
                const ext: ExtCb = .{ .context = cb.context, .function = cb.function };
                const t = self.addTimer(ext) catch |err| switch (err) {
                    error.TimersFull => return error.TimersFull,
                    error.OutOfMemory => return error.OutOfMemory,
                };
                return .{ .index = t.index, .generation = t.generation };
            }

            fn armImpl(raw: *anyopaque, timer: Timer, delay_ms: u64) void {
                const self: *L = @ptrCast(@alignCast(raw));
                const ext: ExtTimer = .{ .index = timer.index, .generation = timer.generation };
                self.arm(ext, delay_ms);
            }

            fn disarmImpl(raw: *anyopaque, timer: Timer) void {
                const self: *L = @ptrCast(@alignCast(raw));
                const ext: ExtTimer = .{ .index = timer.index, .generation = timer.generation };
                self.disarm(ext);
            }

            fn removeTimerImpl(raw: *anyopaque, timer: Timer) void {
                const self: *L = @ptrCast(@alignCast(raw));
                const ext: ExtTimer = .{ .index = timer.index, .generation = timer.generation };
                self.removeTimer(ext);
            }

            fn nowImpl(raw: *anyopaque) u64 {
                const self: *L = @ptrCast(@alignCast(raw));
                return self.now();
            }

            fn setOnMessageImpl(raw: *anyopaque, cb: ?Callback) void {
                const self: *L = @ptrCast(@alignCast(raw));
                if (@hasField(L, "on_message")) {
                    self.on_message = if (cb) |c|
                        .{ .context = c.context, .function = c.function }
                    else
                        null;
                }
            }

            const table: VTable = .{
                .watch = watchImpl,
                .set_interest = setInterestImpl,
                .unwatch = unwatchImpl,
                .add_timer = addTimerImpl,
                .arm = armImpl,
                .disarm = disarmImpl,
                .remove_timer = removeTimerImpl,
                .now = nowImpl,
                .set_on_message = setOnMessageImpl,
            };
        };
        return .{ .ptr = target, .vtable = &Impl.table };
    }

    pub fn watch(
        el: EventLoop,
        slot: *Watcher,
        fd: Fd,
        interest: Interest,
        cb: SourceCallback,
    ) WatchError!void {
        slot.callback = cb;
        return el.vtable.watch(el.ptr, slot, fd, interest);
    }

    pub fn setInterest(el: EventLoop, slot: *const Watcher, interest: Interest) void {
        if (slot.source) |src| el.vtable.set_interest(el.ptr, src, interest);
    }

    pub fn unwatch(el: EventLoop, slot: *Watcher) void {
        if (slot.source) |src| {
            el.vtable.unwatch(el.ptr, src);
            slot.source = null;
        }
    }

    pub fn addTimer(el: EventLoop, cb: Callback) AddTimerError!Timer {
        return el.vtable.add_timer(el.ptr, cb);
    }

    pub fn arm(el: EventLoop, timer: Timer, delay_ms: u64) void {
        el.vtable.arm(el.ptr, timer, delay_ms);
    }

    pub fn disarm(el: EventLoop, timer: Timer) void {
        el.vtable.disarm(el.ptr, timer);
    }

    pub fn removeTimer(el: EventLoop, timer: Timer) void {
        el.vtable.remove_timer(el.ptr, timer);
    }

    pub fn now(el: EventLoop) u64 {
        return el.vtable.now(el.ptr);
    }

    pub fn setOnMessage(el: EventLoop, cb: ?Callback) void {
        el.vtable.set_on_message(el.ptr, cb);
    }
};

pub const WakerRef = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        retain: *const fn (*anyopaque) void,
        release: *const fn (*anyopaque) void,
        wake: *const fn (*anyopaque) void,
        drain: *const fn (*anyopaque) bool,
        alone: *const fn (*anyopaque) bool,
    };

    pub fn from(target: anytype) WakerRef {
        const Ptr = @TypeOf(target);
        const W = @typeInfo(Ptr).pointer.child;
        const Impl = struct {
            fn retainImpl(raw: *anyopaque) void {
                const self: *W = @ptrCast(@alignCast(raw));
                self.retain();
            }
            fn releaseImpl(raw: *anyopaque) void {
                const self: *W = @ptrCast(@alignCast(raw));
                self.release();
            }
            fn wakeImpl(raw: *anyopaque) void {
                const self: *W = @ptrCast(@alignCast(raw));
                self.wake();
            }
            fn drainImpl(raw: *anyopaque) bool {
                const self: *W = @ptrCast(@alignCast(raw));
                return self.drain();
            }
            fn aloneImpl(raw: *anyopaque) bool {
                const self: *W = @ptrCast(@alignCast(raw));
                return self.references.load(.acquire) == 1;
            }
            const table: VTable = .{
                .retain = retainImpl,
                .release = releaseImpl,
                .wake = wakeImpl,
                .drain = drainImpl,
                .alone = aloneImpl,
            };
        };
        return .{ .ptr = target, .vtable = &Impl.table };
    }

    pub fn retain(w: WakerRef) void {
        w.vtable.retain(w.ptr);
    }

    pub fn release(w: WakerRef) void {
        w.vtable.release(w.ptr);
    }

    pub fn wake(w: WakerRef) void {
        w.vtable.wake(w.ptr);
    }

    pub fn drain(w: WakerRef) bool {
        return w.vtable.drain(w.ptr);
    }

    pub fn alone(w: WakerRef) bool {
        return w.vtable.alone(w.ptr);
    }

    pub fn same(a: WakerRef, b: WakerRef) bool {
        return a.ptr == b.ptr;
    }
};

test "EventLoop.from forwards timer and clock operations through vtable" {
    const State = struct {
        fired: u32 = 0,
        fn hit(s: *@This()) void {
            s.fired += 1;
        }
    };
    var clock: loop.ManualClock = .{};
    var raw: loop.Loop = try .init(std.testing.allocator, .{ .clock = .{ .manual = &clock } });
    defer raw.deinit();
    const el = EventLoop.from(&raw);
    var state: State = .{};
    const t = try el.addTimer(.init(&state, State.hit));
    el.arm(t, 10);
    clock.advance(10 * std.time.ns_per_ms);
    try raw.turn(0);
    try std.testing.expectEqual(@as(u32, 1), state.fired);
    try std.testing.expectEqual(raw.now(), el.now());
    el.removeTimer(t);
}
