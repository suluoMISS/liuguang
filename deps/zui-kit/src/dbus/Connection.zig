// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const Connection = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const loop_zig = @import("loop");
const Loop = loop_zig.Loop;
const value_zig = @import("value.zig");
const encode = @import("encode.zig");
const outgoing = @import("outgoing.zig");
const decode = @import("decode.zig");
const address = @import("address.zig");
const sys = @import("sys.zig");
const Value = value_zig.Value;
const Failure = value_zig.Failure;
const Message = value_zig.Message;
const Outcome = value_zig.Outcome;
const Callback = value_zig.Callback;

pub const Error = Allocator.Error || error{Failure};
pub const OpenError = Allocator.Error || error{ SourcesFull, TimersFull };

pub const Handlers = struct {
    on_open: Callback(Outcome(void)),
    on_lost: Callback(void),
};

pub const Pending = struct { id: u64 };
pub const Subscription = struct { id: u64 };
pub const Served = struct { id: u64 };

pub const disconnected: Failure = .{
    .name = Failure.prefix ++ "Disconnected",
    .text = "The D-Bus connection is closed",
};
const invalid_argument: Failure = .invalidArgs(
    "An argument has a type which this client does not read",
);

pub const bus_name = "org.freedesktop.DBus";
pub const bus_path = "/org/freedesktop/DBus";
const properties_interface = "org.freedesktop.DBus.Properties";
const peer_interface = "org.freedesktop.DBus.Peer";

const connect_ms = 5000;
const hello_ms = 5000;
const max_auth_line = 4097;
const read_chunk = 64 * 1024;
const keep_out_capacity = 1024 * 1024;

const State = enum { connecting, auth, hello, open, failed, lost, closed };

const Reply = union(enum) {
    body: Callback(Outcome([]const Value)),
    property: Callback(Outcome(Value)),
    owner: Callback(Outcome([]const u8)),
    request_name: struct { done: Callback(Outcome(void)), refusal: []u8 },
    hello,
    add_match: u64,
};

const PendingCall = struct { id: u64, serial: u32, reply: Reply };

const Filter = struct {
    id: u64,
    rule: []u8,
    sender: []u8,
    path: ?[]u8,
    interface: []u8,
    member: []u8,
    on_signal: Callback(Message),
    on_added: Callback(Outcome(void)),

    fn init(
        gpa: Allocator,
        id: u64,
        sender: []const u8,
        path: ?[]const u8,
        interface: []const u8,
        member: []const u8,
    ) Allocator.Error!Filter {
        const rule = if (path) |p|
            try std.fmt.allocPrint(
                gpa,
                "type='signal',sender='{s}',interface='{s}',member='{s}',path='{s}'",
                .{ sender, interface, member, p },
            )
        else
            try std.fmt.allocPrint(
                gpa,
                "type='signal',sender='{s}',interface='{s}',member='{s}'",
                .{ sender, interface, member },
            );
        errdefer gpa.free(rule);
        const owned_sender = try gpa.dupe(u8, sender);
        errdefer gpa.free(owned_sender);
        const owned_path = if (path) |p| try gpa.dupe(u8, p) else null;
        errdefer if (owned_path) |p| gpa.free(p);
        const owned_interface = try gpa.dupe(u8, interface);
        errdefer gpa.free(owned_interface);
        return .{
            .id = id,
            .rule = rule,
            .sender = owned_sender,
            .path = owned_path,
            .interface = owned_interface,
            .member = try gpa.dupe(u8, member),
            .on_signal = undefined,
            .on_added = undefined,
        };
    }

    fn deinit(filter: Filter, gpa: Allocator) void {
        gpa.free(filter.rule);
        gpa.free(filter.sender);
        if (filter.path) |p| gpa.free(p);
        gpa.free(filter.interface);
        gpa.free(filter.member);
    }

    fn matches(filter: Filter, message: Message) bool {
        if (!std.mem.eql(u8, filter.interface, message.interface)) return false;
        if (!std.mem.eql(u8, filter.member, message.member)) return false;
        if (filter.path) |p| if (!std.mem.eql(u8, p, message.path)) return false;
        if (std.mem.startsWith(
            u8,
            filter.sender,
            ":",
        ) and !std.mem.eql(u8, filter.sender, message.sender)) return false;
        return true;
    }
};

const Route = struct { id: u64, path: []u8, on_call: Callback(*Call) };

const Deferred = struct { id: u64, on_added: Callback(Outcome(void)), failure: Failure };

const Target = struct { sender: []const u8, serial: u32, silent: bool };

gpa: Allocator,
loop: *Loop,
handlers: Handlers,
state: State = .connecting,
fd: ?sys.Fd = null,
source: ?loop_zig.Source = null,
timer: loop_zig.Timer,
deadline_ns: ?u64 = null,
early: ?Failure = null,
places_arena: std.heap.ArenaAllocator,
places: []const sys.Place = &.{},
next_place: usize = 0,
auth_line: [64]u8 = undefined,
auth_line_len: usize = 0,
auth_sent: usize = 0,
auth_answer: [4]u8 = undefined,
auth_answer_len: usize = 0,
open_text: [96]u8 = undefined,
out: std.ArrayList(u8) = .empty,
out_start: usize = 0,
writing: bool = false,
in: std.ArrayList(u8) = .empty,
scratch: std.heap.ArenaAllocator,
serial: u32 = 0,
next_id: u64 = 1,
pendings: std.ArrayList(PendingCall) = .empty,
filters: std.ArrayList(Filter) = .empty,
routes: std.ArrayList(Route) = .empty,
deferred: std.ArrayList(Deferred) = .empty,
calls: std.ArrayList(*Call) = .empty,
unique_name: []u8 = &.{},
busy: u32 = 0,

pub fn open(
    loop: *Loop,
    gpa: Allocator,
    bus_address: []const u8,
    handlers: Handlers,
) OpenError!*Connection {
    const c = try gpa.create(Connection);
    errdefer gpa.destroy(c);
    c.* = .{
        .gpa = gpa,
        .loop = loop,
        .handlers = handlers,
        .timer = undefined,
        .places_arena = .init(gpa),
        .scratch = .init(gpa),
    };
    errdefer c.places_arena.deinit();
    c.timer = try loop.addTimer(.init(c, timerFired));
    errdefer loop.removeTimer(c.timer);
    c.places = try address.parse(c.places_arena.allocator(), bus_address);
    if (c.places.len == 0) {
        c.failLater(.failed("The bus address has no unix transport"));
        return c;
    }
    try c.connectNext(.SUCCESS);
    if (c.early == null) c.setDeadline(connect_ms);
    return c;
}

pub fn close(c: *Connection) void {
    assert(c.state != .closed);
    c.releaseSocket();
    c.loop.removeTimer(c.timer);
    c.state = .closed;
    if (c.busy == 0) c.destroy();
}

pub fn uniqueName(c: *const Connection) []const u8 {
    return c.unique_name;
}

pub fn call(
    c: *Connection,
    destination: []const u8,
    path: []const u8,
    interface: []const u8,
    member: []const u8,
    body: []const Value,
    on_reply: Callback(Outcome([]const Value)),
    failure: *Failure,
) Error!Pending {
    return c.startCall(.{
        .kind = .call,
        .serial = 0,
        .destination = destination,
        .path = path,
        .interface = interface,
        .member = member,
    }, body, .{ .body = on_reply }, failure);
}

pub fn cancel(c: *Connection, pending: Pending) void {
    for (c.pendings.items, 0..) |p, i| {
        if (p.id != pending.id) continue;
        const removed = c.pendings.orderedRemove(i);
        if (removed.reply == .request_name) c.gpa.free(removed.reply.request_name.refusal);
        return;
    }
}

pub fn property(
    c: *Connection,
    destination: []const u8,
    path: []const u8,
    interface: []const u8,
    name: []const u8,
    on_value: Callback(Outcome(Value)),
    failure: *Failure,
) Error!Pending {
    return c.startCall(.{
        .kind = .call,
        .serial = 0,
        .destination = destination,
        .path = path,
        .interface = properties_interface,
        .member = "Get",
    }, &.{ .{ .string = interface }, .{ .string = name } }, .{ .property = on_value }, failure);
}

pub fn owner(
    c: *Connection,
    name: []const u8,
    on_owner: Callback(Outcome([]const u8)),
    failure: *Failure,
) Error!Pending {
    return c.startCall(
        busCall("GetNameOwner"),
        &.{.{ .string = name }},
        .{ .owner = on_owner },
        failure,
    );
}

pub fn requestName(
    c: *Connection,
    name: []const u8,
    on_done: Callback(Outcome(void)),
    failure: *Failure,
) Error!Pending {
    const refusal = try std.mem.concat(c.gpa, u8, &.{ "Another connection owns the name ", name });
    errdefer c.gpa.free(refusal);
    return c.startCall(
        busCall("RequestName"),
        &.{ .{ .string = name }, .{ .uint32 = 4 } },
        .{ .request_name = .{ .done = on_done, .refusal = refusal } },
        failure,
    );
}

pub fn emit(
    c: *Connection,
    destination: []const u8,
    path: []const u8,
    interface: []const u8,
    member: []const u8,
    body: []const Value,
    failure: *Failure,
) Error!void {
    try c.send(.{
        .kind = .signal,
        .serial = 0,
        .destination = destination,
        .path = path,
        .interface = interface,
        .member = member,
    }, body, failure);
}

pub fn propertiesChanged(
    c: *Connection,
    path: []const u8,
    interface: []const u8,
    changed: []const Value.Entry,
    invalidated: []const []const u8,
    failure: *Failure,
) Error!void {
    const list = try value_zig.strings(c.gpa, invalidated);
    defer c.gpa.free(list.array.items);
    try c.emit(
        "",
        path,
        properties_interface,
        "PropertiesChanged",
        &.{ .{ .string = interface }, .{ .dict = changed }, list },
        failure,
    );
}

pub fn subscribe(
    c: *Connection,
    sender: []const u8,
    path: ?[]const u8,
    interface: []const u8,
    member: []const u8,
    on_signal: Callback(Message),
    on_added: Callback(Outcome(void)),
) Allocator.Error!Subscription {
    const id = c.newId();
    var filter: Filter = try .init(c.gpa, id, sender, path, interface, member);
    filter.on_signal = on_signal;
    filter.on_added = on_added;
    {
        errdefer filter.deinit(c.gpa);
        try c.filters.append(c.gpa, filter);
    }
    var failure: Failure = undefined;
    _ = c.startCall(
        busCall("AddMatch"),
        &.{.{ .string = filter.rule }},
        .{ .add_match = id },
        &failure,
    ) catch |err| {
        _ = c.filters.pop();
        filter.deinit(c.gpa);
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Failure => try c.deferAdded(
                .{ .id = id, .on_added = on_added, .failure = failure },
            ),
        }
    };
    return .{ .id = id };
}

pub fn serve(c: *Connection, path: []const u8, on_call: Callback(*Call)) Allocator.Error!Served {
    const owned = try c.gpa.dupe(u8, path);
    errdefer c.gpa.free(owned);
    try c.routes.ensureUnusedCapacity(c.gpa, 1);
    if (c.routeOf(path)) |index| c.gpa.free(c.routes.orderedRemove(index).path);
    const id = c.newId();
    c.routes.appendAssumeCapacity(.{ .id = id, .path = owned, .on_call = on_call });
    return .{ .id = id };
}

pub const Call = struct {
    connection: *Connection,
    arena: std.heap.ArenaAllocator,
    incoming: Message = undefined,
    target: Target = undefined,

    pub fn message(call_state: *const Call) Message {
        return call_state.incoming;
    }

    pub fn reply(call_state: *Call, result: Outcome([]const Value)) void {
        const c = call_state.connection;
        c.replyTo(call_state.target, result);
        for (c.calls.items, 0..) |item, i| if (item == call_state) {
            _ = c.calls.swapRemove(i);
            break;
        };
        call_state.destroy();
    }

    pub fn emit(
        call_state: *Call,
        path: []const u8,
        interface: []const u8,
        member: []const u8,
        body: []const Value,
        failure: *Failure,
    ) Error!void {
        return call_state.connection.emit("", path, interface, member, body, failure);
    }

    fn destroy(call_state: *Call) void {
        const gpa = call_state.connection.gpa;
        call_state.arena.deinit();
        gpa.destroy(call_state);
    }
};

fn connectNext(c: *Connection, before: sys.Errno) error{ SourcesFull, OutOfMemory }!void {
    var last = before;
    while (c.next_place < c.places.len) {
        const place = c.places[c.next_place];
        c.next_place += 1;
        const fd = switch (sys.openSocket()) {
            .ok => |fd| fd,
            .fail => |e| {
                last = e;
                continue;
            },
        };
        switch (sys.connect(fd, place)) {
            .SUCCESS => {
                try c.adopt(fd, .read_write);
                c.startAuth();
                return;
            },
            .INPROGRESS => return c.adopt(fd, .write),
            else => |e| {
                loop_zig.closeFd(fd);
                last = e;
            },
        }
    }
    c.failLater(.failed(c.openText("The bus does not accept the connection: ", last)));
}

fn adopt(
    c: *Connection,
    fd: sys.Fd,
    interest: loop_zig.Interest,
) error{ SourcesFull, OutOfMemory }!void {
    errdefer loop_zig.closeFd(fd);
    c.source = c.loop.watch(fd, interest, .init(c, ready)) catch |err| switch (err) {
        error.SourcesFull => return error.SourcesFull,
        error.OutOfMemory => return error.OutOfMemory,
        error.AlreadyWatched, error.InvalidDescriptor => unreachable,
    };
    c.fd = fd;
    c.writing = interest != .read;
}

fn openText(c: *Connection, prefix: []const u8, errno: sys.Errno) []const u8 {
    return std.fmt.bufPrint(
        &c.open_text,
        "{s}{s}",
        .{ prefix, sys.errorName(errno) },
    ) catch unreachable;
}

fn failLater(c: *Connection, failure: Failure) void {
    c.early = failure;
    c.loop.arm(c.timer, 0);
}

fn setDeadline(c: *Connection, ms: u64) void {
    c.deadline_ns = loop_zig.monotonicNs() + ms * std.time.ns_per_ms;
    if (c.deferred.items.len == 0) c.loop.arm(c.timer, ms);
}

fn connected(c: *Connection) void {
    const result = sys.socketError(c.fd.?);
    if (result == .SUCCESS) return c.startAuth();
    c.releaseSocket();
    c.connectNext(result) catch |err| {
        c.stop(
            .failed(
                std.fmt.bufPrint(
                    &c.open_text,
                    "The bus does not accept the connection: {s}",
                    .{@errorName(err)},
                ) catch unreachable,
            ),
        );
    };
}

fn startAuth(c: *Connection) void {
    c.state = .auth;
    const line = address.authLine(&c.auth_line, sys.effectiveUid());
    c.auth_line_len = line.len;
    c.auth_sent = 0;
    c.auth_answer_len = 0;
    c.loop.setInterest(c.source.?, .read_write);
    c.writing = true;
}

fn authFailed(c: *Connection, reason: []const u8) void {
    c.stop(
        .failed(
            std.fmt.bufPrint(
                &c.open_text,
                "The bus authentication failed: {s}",
                .{reason},
            ) catch unreachable,
        ),
    );
}

fn authenticate(c: *Connection, readiness: loop_zig.Readiness) void {
    const fd = c.fd.?;
    if (readiness.writable and c.auth_sent < c.auth_line_len) {
        switch (sys.send(fd, c.auth_line[c.auth_sent..c.auth_line_len])) {
            .ok => |n| c.auth_sent += n,
            .fail => |e| if (e != .AGAIN) return c.authFailed(sys.errorName(e)),
        }
        if (c.auth_sent == c.auth_line_len) {
            c.loop.setInterest(c.source.?, .read);
            c.writing = false;
        }
    }
    if (!(readiness.readable or readiness.hangup or readiness.failure)) return;
    while (true) {
        if (c.auth_answer_len == max_auth_line) return c.stop(
            .failed("The bus authentication answer is too long"),
        );
        var byte: [1]u8 = undefined;
        switch (sys.read(fd, &byte)) {
            .ok => |n| if (n == 0) return c.authFailed("EndOfStream"),
            .fail => |e| if (e == .AGAIN) return else return c.authFailed(sys.errorName(e)),
        }
        if (c.auth_answer_len < 3) c.auth_answer[c.auth_answer_len] = byte[0];
        const ended = c.auth_answer_len > 0 and c.auth_answer[3] == '\r' and byte[0] == '\n';
        c.auth_answer[3] = byte[0];
        c.auth_answer_len += 1;
        if (ended) break;
    }
    if (c.auth_answer_len < 3 or !std.mem.eql(u8, c.auth_answer[0..3], "OK ")) {
        return c.stop(.failed("The bus refused the authentication"));
    }
    c.sendHello() catch return c.stop(disconnected);
}

fn sendHello(c: *Connection) Allocator.Error!void {
    try c.pendings.ensureUnusedCapacity(c.gpa, 1);
    try c.out.appendSlice(c.gpa, address.begin_line);
    encode.appendFrame(c.gpa, &c.out, .{
        .kind = .call,
        .serial = c.nextSerial(),
        .path = bus_path,
        .interface = bus_name,
        .member = "Hello",
        .destination = bus_name,
    }, &.{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ArrayTooLong, error.MessageTooLong => unreachable,
    };
    c.pendings.appendAssumeCapacity(.{ .id = 0, .serial = c.serial, .reply = .hello });
    c.state = .hello;
    c.wantWrite();
    c.setDeadline(hello_ms);
}

fn finishHello(c: *Connection, outcome: Outcome([]const Value)) void {
    const body = switch (outcome) {
        .failure => |failure| return c.stop(failure),
        .ok => |body| body,
    };
    const name = (if (body.len > 0) value_zig.text(body[0]) else null) orelse
        return c.stop(.failed("The bus gave no unique name"));
    c.unique_name = c.gpa.dupe(u8, name) catch return c.stop(disconnected);
    c.state = .open;
    c.deadline_ns = null;
    if (c.deferred.items.len == 0) c.loop.disarm(c.timer);
    c.handlers.on_open.call(.{ .ok = {} });
}

fn ready(c: *Connection, readiness: loop_zig.Readiness) void {
    c.busy += 1;
    defer c.leave();
    switch (c.state) {
        .connecting => c.connected(),
        .auth => c.authenticate(readiness),
        .hello, .open => {
            if (readiness.writable) c.flush();
            if (!c.canSend()) return;
            if (readiness.readable or readiness.hangup or readiness.failure) c.receive();
        },
        .failed, .lost, .closed => unreachable,
    }
}

fn timerFired(c: *Connection) void {
    c.busy += 1;
    defer c.leave();
    if (c.early) |failure| return c.stop(failure);
    while (c.deferred.items.len > 0) {
        const d = c.deferred.orderedRemove(0);
        d.on_added.call(.{ .failure = d.failure });
        if (c.state == .closed) return;
    }
    const deadline = c.deadline_ns orelse return;
    const now = loop_zig.monotonicNs();
    if (now >= deadline) {
        const late: []const u8 = if (c.state == .hello)
            "The bus did not answer Hello in time"
        else
            "The bus did not answer in time";
        return c.stop(.failed(late));
    }
    c.loop.arm(c.timer, loop_zig.ceilMs(deadline - now));
}

fn leave(c: *Connection) void {
    c.busy -= 1;
    if (c.busy == 0 and c.state == .closed) c.destroy();
}

fn destroy(c: *Connection) void {
    const gpa = c.gpa;
    for (c.pendings.items) |p| if (p.reply == .request_name) gpa.free(p.reply.request_name.refusal);
    c.pendings.deinit(gpa);
    for (c.filters.items) |f| f.deinit(gpa);
    c.filters.deinit(gpa);
    for (c.routes.items) |r| gpa.free(r.path);
    c.routes.deinit(gpa);
    c.deferred.deinit(gpa);
    for (c.calls.items) |item| item.destroy();
    c.calls.deinit(gpa);
    gpa.free(c.unique_name);
    c.in.deinit(gpa);
    c.out.deinit(gpa);
    c.scratch.deinit();
    c.places_arena.deinit();
    gpa.destroy(c);
}

fn releaseSocket(c: *Connection) void {
    if (c.source) |source| c.loop.unwatch(source);
    c.source = null;
    if (c.fd) |fd| {
        writeRest(fd, c.out.items[c.out_start..]);
        loop_zig.closeFd(fd);
    }
    c.fd = null;
    c.out.clearRetainingCapacity();
    c.out_start = 0;
    c.writing = false;
}

fn writeRest(fd: sys.Fd, rest: []const u8) void {
    var sent: usize = 0;
    while (sent < rest.len) switch (sys.send(fd, rest[sent..])) {
        .ok => |n| sent += n,
        .fail => return,
    };
}

fn lose(c: *Connection) void {
    c.stop(disconnected);
}

fn stop(c: *Connection, reason: Failure) void {
    const was_open = c.state == .open;
    c.releaseSocket();
    c.loop.disarm(c.timer);
    c.deadline_ns = null;
    c.early = null;
    c.state = if (was_open) .lost else .failed;
    if (!was_open) {
        for (c.pendings.items, 0..) |p, i| if (p.reply == .hello) {
            _ = c.pendings.orderedRemove(i);
            break;
        };
        c.handlers.on_open.call(.{ .failure = reason });
        if (c.state == .closed) return;
    }
    while (c.pendings.items.len > 0) {
        c.finish(c.pendings.orderedRemove(0), .{ .failure = disconnected });
        if (c.state == .closed) return;
    }
    while (c.deferred.items.len > 0) {
        const d = c.deferred.orderedRemove(0);
        d.on_added.call(.{ .failure = d.failure });
        if (c.state == .closed) return;
    }
    for (c.filters.items) |f| f.deinit(c.gpa);
    c.filters.clearRetainingCapacity();
    for (c.routes.items) |r| c.gpa.free(r.path);
    c.routes.clearRetainingCapacity();
    if (was_open) c.handlers.on_lost.call({});
}

fn canSend(c: *const Connection) bool {
    return c.state == .hello or c.state == .open;
}

fn newId(c: *Connection) u64 {
    defer c.next_id += 1;
    return c.next_id;
}

fn nextSerial(c: *Connection) u32 {
    c.serial +%= 1;
    if (c.serial == 0) c.serial = 1;
    return c.serial;
}

fn busCall(member: []const u8) encode.Header {
    return .{
        .kind = .call,
        .serial = 0,
        .destination = bus_name,
        .path = bus_path,
        .interface = bus_name,
        .member = member,
    };
}

fn fail(failure: *Failure, value: Failure) error{Failure} {
    failure.* = value;
    return error.Failure;
}

fn send(c: *Connection, header: encode.Header, body: []const Value, failure: *Failure) Error!void {
    if (outgoing.check(header, body)) |f| return fail(failure, f);
    var head = header;
    head.serial = c.nextSerial();
    const before = c.out.items.len;
    if (try outgoing.append(c.gpa, &c.out, head, body)) |f| return fail(failure, f);
    if (!c.canSend()) {
        c.out.shrinkRetainingCapacity(before);
        return fail(failure, disconnected);
    }
    c.wantWrite();
}

fn startCall(
    c: *Connection,
    header: encode.Header,
    body: []const Value,
    reply: Reply,
    failure: *Failure,
) Error!Pending {
    try c.pendings.ensureUnusedCapacity(c.gpa, 1);
    try c.send(header, body, failure);
    const id = c.newId();
    c.pendings.appendAssumeCapacity(.{ .id = id, .serial = c.serial, .reply = reply });
    return .{ .id = id };
}

fn removeMatch(c: *Connection, rule: []const u8) void {
    var header = busCall("RemoveMatch");
    header.flags = encode.no_reply_expected;
    var failure: Failure = undefined;
    c.send(header, &.{.{ .string = rule }}, &failure) catch |err| switch (err) {
        error.OutOfMemory, error.Failure => {},
    };
}

fn deferAdded(c: *Connection, deferred: Deferred) Allocator.Error!void {
    try c.deferred.append(c.gpa, deferred);
    c.loop.arm(c.timer, 0);
}

fn wantWrite(c: *Connection) void {
    if (c.writing) return;
    c.loop.setInterest(c.source.?, .read_write);
    c.writing = true;
}

fn flush(c: *Connection) void {
    while (c.out_start < c.out.items.len) {
        switch (sys.send(c.fd.?, c.out.items[c.out_start..])) {
            .ok => |n| c.out_start += n,
            .fail => |e| if (e == .AGAIN) return else return c.lose(),
        }
    }
    if (c.out.capacity > keep_out_capacity) c.out.clearAndFree(
        c.gpa,
    ) else c.out.clearRetainingCapacity();
    c.out_start = 0;
    c.loop.setInterest(c.source.?, .read);
    c.writing = false;
}

fn replyTo(c: *Connection, target: Target, result: Outcome([]const Value)) void {
    if (target.silent) return;
    var failure: Failure = undefined;
    c.sendReply(target, result, &failure) catch |err| switch (err) {
        error.OutOfMemory => {},
        error.Failure => {
            var second: Failure = undefined;
            c.sendReply(target, .{ .failure = failure }, &second) catch |again| switch (again) {
                error.OutOfMemory, error.Failure => {},
            };
        },
    };
}

fn sendReply(
    c: *Connection,
    target: Target,
    result: Outcome([]const Value),
    failure: *Failure,
) Error!void {
    switch (result) {
        .ok => |body| try c.send(.{
            .kind = .@"return",
            .serial = 0,
            .reply_serial = target.serial,
            .destination = target.sender,
        }, body, failure),
        .failure => |f| try c.send(.{
            .kind = .@"error",
            .serial = 0,
            .error_name = f.name,
            .reply_serial = target.serial,
            .destination = target.sender,
        }, &.{.{ .string = f.text }}, failure),
    }
}

fn receive(c: *Connection) void {
    c.in.ensureUnusedCapacity(c.gpa, read_chunk) catch return c.lose();
    const n = switch (sys.read(c.fd.?, c.in.unusedCapacitySlice())) {
        .ok => |n| n,
        .fail => |e| if (e == .AGAIN) return else return c.lose(),
    };
    if (n == 0) return c.lose();
    c.in.items.len += n;

    var used: usize = 0;
    while (c.canSend()) {
        const rest = c.in.items[used..];
        if (rest.len < 16) break;
        const len = decode.frameLength(rest[0..16]) orelse return c.lose();
        if (rest.len < len) break;
        used += len;
        c.route(rest[0..len]);
        _ = c.scratch.reset(.retain_capacity);
    }
    if (!c.canSend()) return;
    const remaining = c.in.items.len - used;
    std.mem.copyForwards(u8, c.in.items[0..remaining], c.in.items[used..]);
    c.in.items.len = remaining;
}

fn route(c: *Connection, frame: []const u8) void {
    if (frame[1] == @backingInt(encode.Kind.call)) return c.routeCall(frame);
    const arena = c.scratch.allocator();
    const head = decode.header(arena, frame) catch |err| switch (err) {
        error.OutOfMemory => return c.lose(),
        else => return,
    };
    switch (head.kind) {
        .@"return", .@"error" => c.routeReply(arena, frame, head),
        .signal => c.routeSignal(arena, frame, head),
        else => {},
    }
}

fn unreadable(err: decode.Malformed) Failure {
    return switch (err) {
        inline else => |e| .failed(
            "The reply has a type which this client does not read: " ++
                "Malformed D-Bus message: " ++ comptime decode.detail(e),
        ),
    };
}

fn replyOutcome(
    arena: Allocator,
    frame: []const u8,
    head: decode.Header,
) Allocator.Error!Outcome([]const Value) {
    const is_return = head.kind == .@"return";
    const body = decode.body(arena, frame, head) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => |e| if (is_return) return .{ .failure = unreadable(e) } else &.{},
    };
    if (is_return) return .{ .ok = body };
    const text = if (body.len > 0) value_zig.text(body[0]) orelse "" else "";
    return .{ .failure = .{ .name = head.error_name.?, .text = text } };
}

fn routeReply(c: *Connection, arena: Allocator, frame: []const u8, head: decode.Header) void {
    const serial = head.reply_serial.?;
    const index = for (c.pendings.items, 0..) |p, i| {
        if (p.serial == serial) break i;
    } else return;
    const outcome = replyOutcome(arena, frame, head) catch return c.lose();
    c.finish(c.pendings.orderedRemove(index), outcome);
}

fn firstText(body: []const Value) ?[]const u8 {
    return if (body.len > 0) value_zig.text(body[0]) else null;
}

fn isOwner(v: Value) bool {
    return switch (value_zig.plain(v)) {
        .uint32 => |n| n == 1 or n == 4,
        else => false,
    };
}

fn finish(c: *Connection, pending: PendingCall, outcome: Outcome([]const Value)) void {
    switch (pending.reply) {
        .body => |callback| callback.call(outcome),
        .property => |callback| callback.call(switch (outcome) {
            .failure => |f| .{ .failure = f },
            .ok => |body| if (body.len == 0)
                .{ .failure = .failed("The property has no value") }
            else
                .{ .ok = value_zig.plain(body[0]) },
        }),
        .owner => |callback| callback.call(switch (outcome) {
            .failure => |f| .{ .failure = f },
            .ok => |body| if (firstText(
                body,
            )) |name| .{ .ok = name } else .{ .failure = .failed("The bus gave no owner") },
        }),
        .request_name => |r| {
            defer c.gpa.free(r.refusal);
            r.done.call(switch (outcome) {
                .failure => |f| .{ .failure = f },
                .ok => |body| if (body.len > 0 and isOwner(
                    body[0],
                )) .{ .ok = {} } else .{ .failure = .failed(r.refusal) },
            });
        },
        .hello => c.finishHello(outcome),
        .add_match => |id| c.finishAddMatch(id, outcome),
    }
}

fn finishAddMatch(c: *Connection, id: u64, outcome: Outcome([]const Value)) void {
    const index = c.filterIndex(id).?;
    switch (outcome) {
        .ok => c.filters.items[index].on_added.call(.{ .ok = {} }),
        .failure => |failure| {
            const filter = c.filters.orderedRemove(index);
            defer filter.deinit(c.gpa);
            c.removeMatch(filter.rule);
            filter.on_added.call(.{ .failure = failure });
        },
    }
}

fn filterIndex(c: *const Connection, id: u64) ?usize {
    for (c.filters.items, 0..) |f, i| if (f.id == id) return i;
    return null;
}

fn routeOf(c: *const Connection, path: []const u8) ?usize {
    for (c.routes.items, 0..) |r, i| if (std.mem.eql(u8, r.path, path)) return i;
    return null;
}

fn routeSignal(c: *Connection, arena: Allocator, frame: []const u8, head: decode.Header) void {
    var message: Message = .{
        .sender = head.sender orelse "",
        .path = head.path.?,
        .interface = head.interface.?,
        .member = head.member.?,
        .body = &.{},
    };
    var ids: std.ArrayList(u64) = .empty;
    for (c.filters.items) |f| if (f.matches(message)) ids.append(arena, f.id) catch return c.lose();
    if (ids.items.len == 0) return;
    message.body = decode.body(arena, frame, head) catch |err| switch (err) {
        error.OutOfMemory => return c.lose(),
        else => return,
    };
    for (ids.items) |id| {
        const index = c.filterIndex(id) orelse continue;
        c.filters.items[index].on_signal.call(message);
        if (!c.canSend()) return;
    }
}

fn routeCall(c: *Connection, frame: []const u8) void {
    const call_state = c.gpa.create(Call) catch return c.lose();
    call_state.* = .{ .connection = c, .arena = .init(c.gpa) };
    var kept = false;
    defer if (!kept) call_state.destroy();
    const arena = call_state.arena.allocator();

    const copy = arena.dupe(u8, frame) catch return c.lose();
    const head = decode.header(arena, copy) catch |err| switch (err) {
        error.OutOfMemory => return c.lose(),
        else => return,
    };
    const target: Target = .{
        .sender = head.sender orelse "",
        .serial = head.serial,
        .silent = head.silent(),
    };
    call_state.target = target;
    const body = decode.body(arena, copy, head) catch |err| switch (err) {
        error.OutOfMemory => return c.lose(),
        else => return c.replyTo(target, .{ .failure = invalid_argument }),
    };
    const message: Message = .{
        .sender = target.sender,
        .path = head.path.?,
        .interface = head.interface orelse "",
        .member = head.member.?,
        .body = body,
    };
    call_state.incoming = message;

    if (c.routeOf(message.path)) |index| {
        c.calls.append(c.gpa, call_state) catch return c.lose();
        kept = true;
        c.routes.items[index].on_call.call(call_state);
        return;
    }
    if (std.mem.eql(
        u8,
        message.interface,
        peer_interface,
    ) and std.mem.eql(u8, message.member, "Ping")) {
        return c.replyTo(target, .{ .ok = &.{} });
    }
    const text = std.mem.concat(arena, u8, &.{ "No object ", message.path }) catch return c.lose();
    c.replyTo(target, .{ .failure = .{ .name = Failure.prefix ++ "UnknownObject", .text = text } });
}
