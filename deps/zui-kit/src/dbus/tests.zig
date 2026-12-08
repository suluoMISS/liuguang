// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const Loop = @import("loop").Loop;
const value_zig = @import("value.zig");
const encode = @import("encode.zig");
const address = @import("address.zig");
const show = @import("show.zig");
const sys = @import("sys.zig");
const ScriptBus = @import("ScriptBus.zig");
const Connection = @import("Connection.zig");
const Value = value_zig.Value;
const Failure = value_zig.Failure;
const Message = value_zig.Message;
const Outcome = value_zig.Outcome;
const Event = ScriptBus.Event;

const app = "org.example.App";
const app_path = "/org/example/App";
const iface = "org.example.Iface";
const unique = ":1.42";
const peer = ":1.7";

const Script = struct {
    arena: Allocator,
    events: std.ArrayList(Event) = .empty,

    fn recv(s: *Script, bytes: []const u8) !void {
        try s.events.append(s.arena, .{ .recv = bytes });
    }

    fn send(s: *Script, bytes: []const u8) !void {
        try s.events.append(s.arena, .{ .send = bytes });
    }

    fn frame(s: *Script, header: encode.Header, body: []const Value) ![]u8 {
        return encode.frame(s.arena, header, body);
    }

    fn auth(s: *Script) !void {
        var line: [64]u8 = undefined;
        try s.recv(try s.arena.dupe(u8, address.authLine(&line, sys.effectiveUid())));
        try s.send("OK 0123456789abcdef0123456789abcdef\r\n");
        try s.recv(address.begin_line);
        try s.recvCall(
            1,
            Connection.bus_name,
            Connection.bus_path,
            Connection.bus_name,
            "Hello",
            &.{},
        );
    }

    fn open(s: *Script) !void {
        try s.auth();
        try s.sendReturn(1, &.{.{ .string = unique }});
    }

    fn recvCall(
        s: *Script,
        serial: u32,
        dest: []const u8,
        path: []const u8,
        interface: []const u8,
        member: []const u8,
        body: []const Value,
    ) !void {
        try s.recv(
            try s.frame(
                .{
                    .kind = .call,
                    .serial = serial,
                    .destination = dest,
                    .path = path,
                    .interface = interface,
                    .member = member,
                },
                body,
            ),
        );
    }

    fn sendReturn(s: *Script, reply_serial: u32, body: []const Value) !void {
        try s.send(
            try s.frame(
                .{
                    .kind = .@"return",
                    .serial = 1000 + reply_serial,
                    .reply_serial = reply_serial,
                    .destination = unique,
                    .sender = Connection.bus_name,
                },
                body,
            ),
        );
    }

    fn sendError(s: *Script, reply_serial: u32, name: []const u8, body: []const Value) !void {
        try s.send(
            try s.frame(
                .{
                    .kind = .@"error",
                    .serial = 1000 + reply_serial,
                    .reply_serial = reply_serial,
                    .error_name = name,
                    .destination = unique,
                    .sender = Connection.bus_name,
                },
                body,
            ),
        );
    }

    fn sendCall(
        s: *Script,
        serial: u32,
        path: []const u8,
        interface: []const u8,
        member: []const u8,
        body: []const Value,
    ) !void {
        try s.send(
            try s.frame(
                .{
                    .kind = .call,
                    .serial = serial,
                    .destination = unique,
                    .sender = peer,
                    .path = path,
                    .interface = interface,
                    .member = member,
                },
                body,
            ),
        );
    }
};

const Driver = struct {
    loop: *Loop,
    arena: Allocator,
    c: *Connection = undefined,
    lines: std.ArrayList([]const u8) = .empty,
    step: u32 = 0,
    held: std.ArrayList([]const u8) = .empty,

    fn handlers(d: *Driver) Connection.Handlers {
        return .{ .on_open = .init(d, onOpen), .on_lost = .init(d, onLost) };
    }

    fn line(d: *Driver, comptime format: []const u8, args: anytype) void {
        d.lines.append(
            d.arena,
            std.fmt.allocPrint(d.arena, format, args) catch @panic("out of memory"),
        ) catch @panic("out of memory");
    }

    fn values(d: *Driver, body: []const Value) []const u8 {
        var aw: std.Io.Writer.Allocating = .init(d.arena);
        show.list(&aw.writer, body) catch @panic("out of memory");
        return aw.written();
    }

    fn onOpen(d: *Driver, outcome: Outcome(void)) void {
        switch (outcome) {
            .ok => d.line("open {s}", .{d.c.uniqueName()}),
            .failure => |f| {
                d.line("open {f}", .{f});
                return d.loop.stop();
            },
        }
        d.next();
    }

    fn onLost(d: *Driver) void {
        d.line("lost", .{});
        d.loop.stop();
    }

    fn onBody(d: *Driver, outcome: Outcome([]const Value)) void {
        switch (outcome) {
            .ok => |body| d.line("ok {s}", .{d.values(body)}),
            .failure => |f| d.line("failure {f}", .{f}),
        }
        for (d.held.items) |held| d.line("{s}", .{held});
        d.held.clearRetainingCapacity();
        d.next();
    }

    fn onValue(d: *Driver, outcome: Outcome(Value)) void {
        switch (outcome) {
            .ok => |v| d.line("ok {s}", .{d.values(&.{v})}),
            .failure => |f| d.line("failure {f}", .{f}),
        }
        d.next();
    }

    fn onVoid(d: *Driver, outcome: Outcome(void)) void {
        switch (outcome) {
            .ok => d.line("ok", .{}),
            .failure => |f| d.line("failure {f}", .{f}),
        }
        d.next();
    }

    fn onSignal(d: *Driver, message: Message) void {
        const text = std.fmt.allocPrint(
            d.arena,
            "signal {s} {s} {s} {s} {s}",
            .{
                message.sender,
                message.path,
                message.interface,
                message.member,
                d.values(message.body),
            },
        ) catch @panic("out of memory");
        d.held.append(d.arena, text) catch @panic("out of memory");
    }

    fn onCall(d: *Driver, call: *Connection.Call) void {
        const m = call.message();
        const text = std.fmt.allocPrint(
            d.arena,
            "call {s} {s} {s} {s}",
            .{ m.sender, m.path, m.interface, m.member },
        ) catch @panic("out of memory");
        d.held.append(d.arena, text) catch @panic("out of memory");
        call.reply(.{ .ok = &.{.{ .string = "reply" }} });
    }

    fn check(d: *Driver, result: anytype) void {
        var failure: Failure = undefined;
        _ = result(d, &failure) catch |err| switch (err) {
            error.OutOfMemory => @panic("out of memory"),
            error.Failure => {
                d.line("send {f}", .{failure});
                d.next();
            },
        };
    }

    fn next(d: *Driver) void {
        d.step += 1;
        var failure: Failure = undefined;
        const result = switch (d.step) {
            1 => d.c.call(
                app,
                app_path,
                iface,
                "Echo",
                &.{.{ .string = "hi" }},
                .init(d, onBody),
                &failure,
            ),
            2 => d.c.call(app, app_path, iface, "Fail", &.{}, .init(d, onBody), &failure),
            3 => d.c.property(app, app_path, iface, "Volume", .init(d, onValue), &failure),
            4 => d.c.requestName("org.example.Name", .init(d, onVoid), &failure),
            5 => d.c.call("bad..name", app_path, iface, "X", &.{}, .init(d, onBody), &failure),
            6 => {
                _ = d.c.subscribe(
                    peer,
                    null,
                    iface,
                    "Changed",
                    .init(d, onSignal),
                    .init(d, onVoid),
                ) catch @panic("out of memory");
                return;
            },
            7 => blk: {
                _ = d.c.serve(app_path, .init(d, onCall)) catch @panic("out of memory");
                break :blk d.c.call(
                    app,
                    app_path,
                    iface,
                    "Trigger",
                    &.{},
                    .init(d, onBody),
                    &failure,
                );
            },
            8 => d.c.call(app, app_path, iface, "Last", &.{}, .init(d, onBody), &failure),
            else => return,
        };
        _ = result catch |err| switch (err) {
            error.OutOfMemory => @panic("out of memory"),
            error.Failure => {
                d.line("send {f}", .{failure});
                return d.next();
            },
        };
    }
};

fn expectLines(expected: []const []const u8, got: []const []const u8) !void {
    for (expected, 0..) |e, i| {
        if (i >= got.len) {
            std.debug.print("missing line {d}: {s}\n", .{ i, e });
            return error.TestExpectedEqual;
        }
        try testing.expectEqualStrings(e, got[i]);
    }
    try testing.expectEqual(expected.len, got.len);
}

fn runScript(
    arena: Allocator,
    events: []const Event,
    bus_address: ?[]const u8,
    driver: *Driver,
) !?ScriptBus.Mismatch {
    const bus = try ScriptBus.start(testing.allocator, events);
    defer bus.deinit();
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 4, .max_timers = 4 });
    defer loop.deinit();
    driver.* = .{ .loop = &loop, .arena = arena };
    driver.c = try Connection.open(
        &loop,
        testing.allocator,
        bus_address orelse bus.address(),
        driver.handlers(),
    );
    try loop.run();
    driver.c.close();
    const mismatch = bus.finish();
    if (mismatch) |m| std.debug.print("bus event {d}: {s}\n", .{ m.index, m.reason });
    return mismatch;
}

test "open, calls, signals, served calls and loss" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var s: Script = .{ .arena = arena };
    try s.open();
    try s.recvCall(2, app, app_path, iface, "Echo", &.{.{ .string = "hi" }});
    try s.sendReturn(2, &.{ .{ .string = "hi" }, .{ .uint32 = 7 } });
    try s.recvCall(3, app, app_path, iface, "Fail", &.{});
    try s.sendError(3, "org.example.Error.Bad", &.{.{ .string = "bad" }});
    try s.recvCall(
        4,
        app,
        app_path,
        "org.freedesktop.DBus.Properties",
        "Get",
        &.{ .{ .string = iface }, .{ .string = "Volume" } },
    );
    const seven: Value = .{ .uint32 = 7 };
    const inner: Value = .{ .variant = &seven };
    try s.sendReturn(4, &.{.{ .variant = &inner }});
    try s.recvCall(
        5,
        Connection.bus_name,
        Connection.bus_path,
        Connection.bus_name,
        "RequestName",
        &.{ .{ .string = "org.example.Name" }, .{ .uint32 = 4 } },
    );
    try s.sendReturn(5, &.{.{ .uint32 = 3 }});
    try s.recvCall(
        6,
        Connection.bus_name,
        Connection.bus_path,
        Connection.bus_name,
        "AddMatch",
        &.{
            .{
                .string = "type='signal',sender=':1.7',interface='org.example.Iface'," ++
                    "member='Changed'",
            },
        },
    );
    try s.sendReturn(6, &.{});
    try s.recvCall(7, app, app_path, iface, "Trigger", &.{});
    try s.send(
        try s.frame(
            .{
                .kind = .signal,
                .serial = 50,
                .sender = peer,
                .path = "/a",
                .interface = iface,
                .member = "Changed",
            },
            &.{.{ .string = "sig" }},
        ),
    );
    try s.sendCall(100, app_path, iface, "Get", &.{});
    try s.sendCall(101, "/none", iface, "Get", &.{});
    try s.sendCall(102, "/x", "org.freedesktop.DBus.Peer", "Ping", &.{});
    try s.sendReturn(7, &.{});
    try s.recv(
        try s.frame(
            .{ .kind = .@"return", .serial = 8, .reply_serial = 100, .destination = peer },
            &.{.{ .string = "reply" }},
        ),
    );
    try s.recv(
        try s.frame(
            .{
                .kind = .@"error",
                .serial = 9,
                .reply_serial = 101,
                .destination = peer,
                .error_name = "org.freedesktop.DBus.Error.UnknownObject",
            },
            &.{.{ .string = "No object /none" }},
        ),
    );
    try s.recv(
        try s.frame(
            .{ .kind = .@"return", .serial = 10, .reply_serial = 102, .destination = peer },
            &.{},
        ),
    );
    try s.recvCall(11, app, app_path, iface, "Last", &.{});
    try s.events.append(arena, .close);

    var driver: Driver = undefined;
    try testing.expectEqual(null, try runScript(arena, s.events.items, null, &driver));
    try expectLines(&.{
        "open :1.42",
        "ok s\"hi\",u7",
        "failure org.example.Error.Bad: bad",
        "ok u7",
        "failure org.freedesktop.DBus.Error.Failed: " ++
            "Another connection owns the name org.example.Name",
        "send org.freedesktop.DBus.Error.InvalidArgs: " ++
            "A name or a value of the message is not valid D-Bus data",
        "ok",
        "ok ",
        "signal :1.7 /a org.example.Iface Changed s\"sig\"",
        "call :1.7 /org/example/App org.example.Iface Get",
        "failure org.freedesktop.DBus.Error.Disconnected: The D-Bus connection is closed",
        "lost",
    }, driver.lines.items);
}

test "open failures" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var line: [64]u8 = undefined;
    const auth_line = address.authLine(&line, sys.effectiveUid());

    const Case = struct {
        events: []const Event,
        address: ?[]const u8 = null,
        expected: []const u8,
    };
    var hello_error: Script = .{ .arena = arena };
    try hello_error.auth();
    try hello_error.sendError(
        1,
        "org.freedesktop.DBus.Error.AccessDenied",
        &.{.{ .string = "no" }},
    );
    var no_name: Script = .{ .arena = arena };
    try no_name.auth();
    try no_name.sendReturn(1, &.{});
    var closed: Script = .{ .arena = arena };
    try closed.auth();
    try closed.events.append(arena, .close);
    const long_answer = try arena.alloc(u8, 5000);
    @memset(long_answer, 'x');

    const cases = [_]Case{
        .{
            .events = &.{ .{ .recv = auth_line }, .{ .send = "REJECTED EXTERNAL\r\n" } },
            .expected = "open org.freedesktop.DBus.Error.Failed: " ++
                "The bus refused the authentication",
        },
        .{
            .events = &.{ .{ .recv = auth_line }, .{ .send = long_answer } },
            .expected = "open org.freedesktop.DBus.Error.Failed: " ++
                "The bus authentication answer is too long",
        },
        .{
            .events = &.{ .{ .recv = auth_line }, .close },
            .expected = "open org.freedesktop.DBus.Error.Failed: " ++
                "The bus authentication failed: EndOfStream",
        },
        .{
            .events = hello_error.events.items,
            .expected = "open org.freedesktop.DBus.Error.AccessDenied: no",
        },
        .{
            .events = no_name.events.items,
            .expected = "open org.freedesktop.DBus.Error.Failed: The bus gave no unique name",
        },
        .{
            .events = closed.events.items,
            .expected = "open org.freedesktop.DBus.Error.Disconnected: " ++
                "The D-Bus connection is closed",
        },
    };
    for (cases) |case| {
        var driver: Driver = undefined;
        try testing.expectEqual(null, try runScript(arena, case.events, case.address, &driver));
        try expectLines(&.{case.expected}, driver.lines.items);
    }
}

test "open failures without a bus" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cases = [_][2][]const u8{
        .{
            "tcp:host=localhost,port=1",
            "open org.freedesktop.DBus.Error.Failed: The bus address has no unix transport",
        },
        .{
            "unix:abstract=zui-dbus-test-nobody-listens",
            "open org.freedesktop.DBus.Error.Failed: " ++
                "The bus does not accept the connection: ConnectionRefused",
        },
        .{
            "unix:path=/nonexistent/zui;unix:abstract=zui-dbus-test-nobody-listens",
            "open org.freedesktop.DBus.Error.Failed: " ++
                "The bus does not accept the connection: ConnectionRefused",
        },
    };
    for (cases) |case| {
        var loop: Loop = try .init(testing.allocator, .{ .max_sources = 4, .max_timers = 4 });
        defer loop.deinit();
        var driver: Driver = .{ .loop = &loop, .arena = arena };
        driver.c = try Connection.open(&loop, testing.allocator, case[0], driver.handlers());
        try loop.run();
        driver.c.close();
        try expectLines(&.{case[1]}, driver.lines.items);
    }
}

const EmitThenClose = struct {
    loop: *Loop,
    c: *Connection = undefined,
    result: []const u8 = "none",

    fn handlers(d: *EmitThenClose) Connection.Handlers {
        return .{ .on_open = .init(d, onOpen), .on_lost = .init(d, onLost) };
    }

    fn onOpen(d: *EmitThenClose, outcome: Outcome(void)) void {
        d.loop.stop();
        if (outcome == .failure) {
            d.result = "open failed";
            return;
        }
        var failure: Failure = undefined;
        d.c.emit(
            "",
            app_path,
            iface,
            "Changed",
            &.{.{ .string = "bye" }},
            &failure,
        ) catch |err| switch (err) {
            error.OutOfMemory => @panic("out of memory"),
            error.Failure => {
                d.result = "emit failed";
                return;
            },
        };
        d.c.close();
        d.result = "closed";
    }

    fn onLost(d: *EmitThenClose) void {
        d.result = "lost";
        d.loop.stop();
    }
};

fn emitThenClose(ok_answer: []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var s: Script = .{ .arena = arena };
    var line: [64]u8 = undefined;
    try s.recv(address.authLine(&line, sys.effectiveUid()));
    try s.send(ok_answer);
    try s.recv(address.begin_line);
    try s.recvCall(1, Connection.bus_name, Connection.bus_path, Connection.bus_name, "Hello", &.{});
    try s.sendReturn(1, &.{.{ .string = unique }});
    try s.recv(
        try s.frame(
            .{
                .kind = .signal,
                .serial = 2,
                .path = app_path,
                .interface = iface,
                .member = "Changed",
            },
            &.{.{ .string = "bye" }},
        ),
    );

    const bus = try ScriptBus.start(testing.allocator, s.events.items);
    defer bus.deinit();
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 4, .max_timers = 4 });
    defer loop.deinit();
    var driver: EmitThenClose = .{ .loop = &loop };
    driver.c = try Connection.open(&loop, testing.allocator, bus.address(), driver.handlers());
    try loop.run();
    const closed = std.mem.eql(u8, driver.result, "closed");
    if (!closed) driver.c.close();
    const mismatch = bus.finish();
    if (mismatch) |m| std.debug.print("bus event {d}: {s}\n", .{ m.index, m.reason });
    try testing.expectEqualStrings("closed", driver.result);
    try testing.expectEqual(null, mismatch);
}

test "close writes the queued frames" {
    try emitThenClose("OK 0123456789abcdef0123456789abcdef\r\n");
}

test "the authentication answer ends with CR LF" {
    try emitThenClose("OK 0123456789abcdef0123456789abcdef\nX\r\n");
}

const User = struct {
    loop: *Loop,
    arena: Allocator,
    kind: enum { time_limit, start_limit, emit_first, reopen },
    c: *Connection = undefined,
    closed: bool = false,
    timer: @import("loop").Timer = undefined,
    pending: Connection.Pending = undefined,
    second: []const u8 = "",
    opens: u32 = 0,
    lines: std.ArrayList([]const u8) = .empty,

    fn handlers(u: *User) Connection.Handlers {
        return .{ .on_open = .init(u, onOpen), .on_lost = .init(u, onLost) };
    }

    fn line(u: *User, comptime format: []const u8, args: anytype) void {
        u.lines.append(
            u.arena,
            std.fmt.allocPrint(u.arena, format, args) catch @panic("out of memory"),
        ) catch @panic("out of memory");
    }

    fn sent(u: *User, result: Connection.Error!void, failure: *const Failure) void {
        result catch |err| switch (err) {
            error.OutOfMemory => @panic("out of memory"),
            error.Failure => return u.line("failure {f}", .{failure.*}),
        };
        u.line("ok", .{});
    }

    fn start(u: *User) void {
        u.timer = u.loop.addTimer(.init(u, onTimer)) catch @panic("timers full");
        if (u.kind == .start_limit) u.loop.arm(u.timer, 20);
    }

    fn onOpen(u: *User, outcome: Outcome(void)) void {
        switch (outcome) {
            .ok => u.line("open {s}", .{u.c.uniqueName()}),
            .failure => |f| {
                u.line("open {f}", .{f});
                return u.loop.stop();
            },
        }
        u.opens += 1;
        var failure: Failure = undefined;
        switch (u.kind) {
            .time_limit => {
                u.pending = u.c.call(
                    app,
                    app_path,
                    iface,
                    "Slow",
                    &.{},
                    .init(u, onBody),
                    &failure,
                ) catch @panic("send failed");
                u.loop.arm(u.timer, 20);
            },
            .emit_first => _ = u.c.serve(app_path, .init(u, onCall)) catch @panic("out of memory"),
            .reopen => if (u.opens == 2) u.last(),
            .start_limit => unreachable,
        }
    }

    fn onTimer(u: *User) void {
        switch (u.kind) {
            .time_limit => {
                u.c.cancel(u.pending);
                u.c.cancel(u.pending);
                u.c.cancel(.{ .id = 999 });
                u.line("timeout", .{});
                u.last();
            },
            .start_limit => {
                u.c.close();
                u.closed = true;
                u.line("timeout", .{});
                u.loop.stop();
            },
            else => unreachable,
        }
    }

    fn onLost(u: *User) void {
        u.line("lost", .{});
        if (u.kind != .reopen or u.opens != 1) return u.loop.stop();
        u.c.close();
        u.c = Connection.open(
            u.loop,
            testing.allocator,
            u.second,
            u.handlers(),
        ) catch @panic("open failed");
    }

    fn onCall(u: *User, call: *Connection.Call) void {
        const m = call.message();
        u.line("call {s} {s}", .{ m.path, m.member });
        var failure: Failure = undefined;
        u.sent(
            call.emit(
                app_path,
                "org.mpris.MediaPlayer2.Player",
                "Seeked",
                &.{.{ .int64 = 5_000_000 }},
                &failure,
            ),
            &failure,
        );
        call.reply(.{ .ok = &.{} });
        u.last();
    }

    fn onBody(u: *User, outcome: Outcome([]const Value)) void {
        switch (outcome) {
            .ok => |body| {
                var aw: std.Io.Writer.Allocating = .init(u.arena);
                show.list(&aw.writer, body) catch @panic("out of memory");
                u.line("ok {s}", .{aw.written()});
            },
            .failure => |f| u.line("failure {f}", .{f}),
        }
        u.loop.stop();
    }

    fn last(u: *User) void {
        var failure: Failure = undefined;
        _ = u.c.call(
            app,
            app_path,
            iface,
            "Last",
            &.{},
            .init(u, onBody),
            &failure,
        ) catch @panic("send failed");
    }
};

fn runUser(
    arena: Allocator,
    kind: @FieldType(User, "kind"),
    events: []const Event,
    second: []const Event,
) ![]const []const u8 {
    const bus = try ScriptBus.start(testing.allocator, events);
    defer bus.deinit();
    const bus2: ?*ScriptBus = if (kind == .reopen) try ScriptBus.start(
        testing.allocator,
        second,
    ) else null;
    defer if (bus2) |b| b.deinit();
    var loop: Loop = try .init(testing.allocator, .{ .max_sources = 4, .max_timers = 4 });
    defer loop.deinit();
    var user: User = .{ .loop = &loop, .arena = arena, .kind = kind };
    if (bus2) |b| user.second = b.address();
    user.start();
    user.c = try Connection.open(&loop, testing.allocator, bus.address(), user.handlers());
    try loop.run();
    if (!user.closed) user.c.close();
    loop.removeTimer(user.timer);
    for ([_]?*ScriptBus{ bus, bus2 }, 0..) |b, i| if (b) |live| if (live.finish()) |m| {
        std.debug.print("bus {d} event {d}: {s}\n", .{ i, m.index, m.reason });
        return error.TestUnexpectedResult;
    };
    return user.lines.items;
}

test "a call time limit: cancel, then the late reply has no effect" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var s: Script = .{ .arena = arena };
    try s.open();
    try s.recvCall(2, app, app_path, iface, "Slow", &.{});
    try s.recvCall(3, app, app_path, iface, "Last", &.{});
    try s.sendReturn(2, &.{.{ .string = "late" }});
    try s.sendReturn(3, &.{});
    const lines = try runUser(arena, .time_limit, s.events.items, &.{});
    try expectLines(&.{ "open :1.42", "timeout", "ok " }, lines);
}

test "a start time limit: close before on_open calls no callback" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var s: Script = .{ .arena = arena };
    var line: [64]u8 = undefined;
    try s.recv(try arena.dupe(u8, address.authLine(&line, sys.effectiveUid())));
    try s.events.append(arena, .eof);
    const lines = try runUser(arena, .start_limit, s.events.items, &.{});
    try expectLines(&.{"timeout"}, lines);
}

test "Call.emit before the reply: the signal goes first" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var s: Script = .{ .arena = arena };
    try s.open();
    try s.sendCall(50, app_path, "org.mpris.MediaPlayer2.Player", "SetPosition", &.{});
    try s.recv(
        try s.frame(
            .{
                .kind = .signal,
                .serial = 2,
                .path = app_path,
                .interface = "org.mpris.MediaPlayer2.Player",
                .member = "Seeked",
            },
            &.{.{ .int64 = 5_000_000 }},
        ),
    );
    try s.recv(
        try s.frame(
            .{ .kind = .@"return", .serial = 3, .reply_serial = 50, .destination = peer },
            &.{},
        ),
    );
    try s.recvCall(4, app, app_path, iface, "Last", &.{});
    try s.sendReturn(4, &.{});
    const lines = try runUser(arena, .emit_first, s.events.items, &.{});
    try expectLines(&.{ "open :1.42", "call /org/example/App SetPosition", "ok", "ok " }, lines);
}

test "reopen after the loss: close, then open" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var first: Script = .{ .arena = arena };
    try first.open();
    try first.events.append(arena, .close);
    var second: Script = .{ .arena = arena };
    try second.open();
    try second.recvCall(2, app, app_path, iface, "Last", &.{});
    try second.sendReturn(2, &.{});
    const lines = try runUser(arena, .reopen, first.events.items, second.events.items);
    try expectLines(&.{ "open :1.42", "lost", "open :1.42", "ok " }, lines);
}
