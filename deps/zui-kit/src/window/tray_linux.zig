// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const loop_zig = @import("loop");
const dbus = @import("dbus");
const environ = @import("environ");
const tray_zig = @import("tray.zig");
const sni = @import("tray_sni.zig");

const Allocator = std.mem.Allocator;
const Loop = loop_zig.Loop;
const Options = tray_zig.Options;

pub const start_limit_ms = 2000;
pub const register_limit_ms = 1500;

const Bus = union(enum) {
    address: []const u8,
    failure: dbus.Failure,
};

fn sessionBus(gpa: Allocator) Allocator.Error!Bus {
    var map = try environ.read(gpa);
    defer map.deinit();
    var failure: dbus.Failure = undefined;
    const address = dbus.sessionAddress(gpa, &map, &failure) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Failure => return .{ .failure = failure },
    };
    return .{ .address = address };
}

pub const Tray = struct {
    gpa: Allocator,
    loop: *Loop,
    bus: Bus,
    options: Options,
    host: ?*Host = null,
    starting: ?*Host = null,
    item_error: ?[]u8 = null,
    start_timer: loop_zig.Timer,
    register_timer: loop_zig.Timer,
    choose_timer: loop_zig.Timer,

    pub fn open(
        tray: *Tray,
        gpa: Allocator,
        loop: *Loop,
        options: Options,
    ) tray_zig.OpenError!void {
        return tray.start(gpa, loop, try sessionBus(gpa), options);
    }

    fn start(
        tray: *Tray,
        gpa: Allocator,
        loop: *Loop,
        bus: Bus,
        options: Options,
    ) tray_zig.OpenError!void {
        errdefer if (bus == .address) gpa.free(bus.address);
        tray.* = .{
            .gpa = gpa,
            .loop = loop,
            .bus = bus,
            .options = options,
            .start_timer = try loop.addTimer(.init(tray, startTimedOut)),
            .register_timer = undefined,
            .choose_timer = undefined,
        };
        errdefer loop.removeTimer(tray.start_timer);
        tray.register_timer = try loop.addTimer(.init(tray, registerTimedOut));
        errdefer loop.removeTimer(tray.register_timer);
        tray.choose_timer = try loop.addTimer(.init(tray, chooseLater));
        errdefer loop.removeTimer(tray.choose_timer);
        try tray.choose();
    }

    pub fn close(tray: *Tray) void {
        if (tray.starting) |host| host.destroy();
        if (tray.host) |host| host.destroy();
        tray.loop.removeTimer(tray.start_timer);
        tray.loop.removeTimer(tray.register_timer);
        tray.loop.removeTimer(tray.choose_timer);
        if (tray.item_error) |text| tray.gpa.free(text);
        if (tray.bus == .address) tray.gpa.free(tray.bus.address);
    }

    pub fn status(tray: *const Tray) tray_zig.Status {
        const host = tray.host orelse return .{ .failure = tray.item_error };
        return .{
            .connected = true,
            .shown = host.registered,
            .failure = tray.item_error,
            .endpoint = tray.options.bus_name,
        };
    }

    pub fn update(tray: *Tray, tip: tray_zig.Tip) Allocator.Error!void {
        tray.options.tip = tip;
        if (tray.host) |host| try host.update();
    }

    fn choose(tray: *Tray) Allocator.Error!void {
        if (tray.host) |host| if (host.closed) {
            tray.host = null;
            host.destroy();
        };
        if (tray.host != null or tray.starting != null) return;
        const address = switch (tray.bus) {
            .address => |address| address,
            .failure => |failure| return tray.setError("SNI tray: {f}", .{failure}),
        };
        const host = try tray.gpa.create(Host);
        host.* = .{ .tray = tray, .connection = undefined };
        host.connection = dbus.open(tray.loop, tray.gpa, address, .{
            .on_open = .init(host, Host.opened),
            .on_lost = .init(host, Host.lost),
        }) catch |err| {
            tray.gpa.destroy(host);
            return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.SourcesFull, error.TimersFull => tray.setError(
                    "SNI tray: {s}",
                    .{@errorName(err)},
                ),
            };
        };
        tray.starting = host;
        tray.loop.arm(tray.start_timer, start_limit_ms);
    }

    fn startFailed(tray: *Tray, host: *Host, failure: dbus.Failure) void {
        tray.loop.disarm(tray.start_timer);
        tray.starting = null;
        tray.setError("SNI tray: {f}", .{failure}) catch tray.emit(.out_of_memory);
        host.destroy();
    }

    fn startTimedOut(tray: *Tray) void {
        const host = tray.starting orelse return;
        tray.starting = null;
        host.destroy();
        tray.setError("SNI tray: D-Bus connection timed out", .{}) catch tray.emit(.out_of_memory);
    }

    fn registerTimedOut(tray: *Tray) void {
        const host = tray.host orelse return;
        host.registerTimedOut();
    }

    fn chooseLater(tray: *Tray) void {
        tray.choose() catch tray.emit(.out_of_memory);
    }

    fn emit(tray: *Tray, event: tray_zig.Event) void {
        tray.options.sink.event(tray.options.sink.context, event);
    }

    fn setError(tray: *Tray, comptime format: []const u8, args: anytype) Allocator.Error!void {
        const text = try std.fmt.allocPrint(tray.gpa, format, args);
        if (tray.item_error) |old| tray.gpa.free(old);
        tray.item_error = text;
    }
};

const Host = struct {
    tray: *Tray,
    connection: *dbus.Connection,
    item: ?dbus.Served = null,
    menu: ?dbus.Served = null,
    registered: bool = false,
    closed: bool = false,
    revision: u32 = 1,
    token: ?[]u8 = null,
    registering: ?dbus.Pending = null,
    report: bool = false,
    again: bool = false,

    fn destroy(host: *Host) void {
        const tray = host.tray;
        if (host.registering != null) tray.loop.disarm(tray.register_timer);
        host.connection.close();
        if (host.token) |token| tray.gpa.free(token);
        tray.gpa.destroy(host);
    }

    fn opened(host: *Host, outcome: dbus.Outcome(void)) void {
        const tray = host.tray;
        switch (outcome) {
            .failure => |failure| return tray.startFailed(host, failure),
            .ok => {},
        }
        const c = host.connection;
        host.item = c.serve(sni.item_path, .init(host, itemCall)) catch
            return host.startOutOfMemory();
        host.menu = c.serve(sni.menu_path, .init(host, menuCall)) catch
            return host.startOutOfMemory();
        var failure: dbus.Failure = undefined;
        const name = tray.options.bus_name;
        _ = c.requestName(name, .init(host, named), &failure) catch |err| switch (err) {
            error.OutOfMemory => return host.startOutOfMemory(),
            error.Failure => return tray.startFailed(host, failure),
        };
    }

    fn named(host: *Host, outcome: dbus.Outcome(void)) void {
        switch (outcome) {
            .failure => |failure| return host.tray.startFailed(host, failure),
            .ok => {},
        }
        _ = host.connection.subscribe(
            dbus.bus_name,
            dbus.bus_path,
            dbus.bus_name,
            "NameOwnerChanged",
            .init(host, ownerChanged),
            .init(host, subscribed),
        ) catch return host.startOutOfMemory();
    }

    fn subscribed(host: *Host, outcome: dbus.Outcome(void)) void {
        const tray = host.tray;
        switch (outcome) {
            .failure => |failure| return tray.startFailed(host, failure),
            .ok => {},
        }
        tray.loop.disarm(tray.start_timer);
        tray.starting = null;
        if (host.closed) return host.destroy();
        tray.host = host;
        host.register(true);
    }

    fn startOutOfMemory(host: *Host) void {
        const tray = host.tray;
        tray.loop.disarm(tray.start_timer);
        tray.starting = null;
        host.destroy();
        tray.emit(.out_of_memory);
    }

    fn lost(host: *Host) void {
        const tray = host.tray;
        if (tray.starting == host) return tray.startFailed(host, dbus.disconnected);
        host.closed = true;
        tray.loop.arm(tray.choose_timer, 0);
    }

    fn ownerChanged(host: *Host, message: dbus.Message) void {
        if (host.tray.host != host) return;
        const body = message.body;
        if (body.len != 3 or body[0] != .string or body[1] != .string or body[2] != .string) return;
        if (!std.mem.eql(u8, body[0].string, sni.watcher) or body[2].string.len == 0) return;
        if (host.registering != null) {
            host.again = true;
            return;
        }
        host.register(false);
    }

    fn register(host: *Host, report: bool) void {
        const tray = host.tray;
        var failure: dbus.Failure = undefined;
        host.report = report;
        host.registering = host.connection.call(
            sni.watcher,
            sni.watcher_path,
            sni.watcher,
            "RegisterStatusNotifierItem",
            &.{.{ .string = tray.options.bus_name }},
            .init(host, registerReplied),
            &failure,
        ) catch |err| switch (err) {
            error.OutOfMemory => return tray.emit(.out_of_memory),
            error.Failure => return host.registerEnded(.{ .failure = failure }),
        };
        tray.loop.arm(tray.register_timer, register_limit_ms);
    }

    fn registerReplied(host: *Host, outcome: dbus.Outcome([]const dbus.Value)) void {
        host.tray.loop.disarm(host.tray.register_timer);
        host.registering = null;
        host.registerEnded(switch (outcome) {
            .ok => .{ .ok = {} },
            .failure => |failure| .{ .failure = failure },
        });
    }

    fn registerTimedOut(host: *Host) void {
        const tray = host.tray;
        const pending = host.registering orelse return;
        host.connection.cancel(pending);
        host.registering = null;
        host.registered = false;
        if (host.report) tray.setError("SNI tray: SNI watcher timed out", .{}) catch
            return tray.emit(.out_of_memory);
        host.registerAgain();
    }

    fn registerEnded(host: *Host, outcome: dbus.Outcome(void)) void {
        const tray = host.tray;
        switch (outcome) {
            .ok => host.registered = true,
            .failure => |failure| {
                host.registered = false;
                host.closed = std.mem.eql(u8, failure.name, dbus.disconnected.name);
                if (host.report) tray.setError("SNI tray: {f}", .{failure}) catch
                    return tray.emit(.out_of_memory);
            },
        }
        host.registerAgain();
    }

    fn registerAgain(host: *Host) void {
        if (!host.again) return;
        host.again = false;
        host.register(false);
    }

    fn update(host: *Host) Allocator.Error!void {
        const tray = host.tray;
        host.revision +%= 1;
        var failure: dbus.Failure = undefined;
        host.emitChanges(&failure) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Failure => try tray.setError("{f}", .{failure}),
        };
    }

    fn emitChanges(host: *Host, failure: *dbus.Failure) dbus.Connection.Error!void {
        const c = host.connection;
        const menu = sni.menu_interface;
        const updated = sni.layoutUpdated(host.revision);
        try c.emit("", sni.menu_path, menu, "LayoutUpdated", &updated, failure);
        var arena: std.heap.ArenaAllocator = .init(host.tray.gpa);
        defer arena.deinit();
        const changed = try sni.changedProperties(arena.allocator(), host.tray.options.tip);
        try c.propertiesChanged(sni.item_path, sni.item_interface, &changed, &.{}, failure);
        try c.emit("", sni.item_path, sni.item_interface, "NewIcon", &.{}, failure);
        try c.emit("", sni.item_path, sni.item_interface, "NewToolTip", &.{}, failure);
    }

    fn itemCall(host: *Host, call: *dbus.Call) void {
        host.answer(.item, call);
    }

    fn menuCall(host: *Host, call: *dbus.Call) void {
        host.answer(.menu, call);
    }

    fn answer(host: *Host, kind: sni.Kind, call: *dbus.Call) void {
        const tray = host.tray;
        const result = sni.answer(call, kind, &tray.options, host.revision) catch {
            call.reply(.{ .failure = .failed("Out of memory") });
            return tray.emit(.out_of_memory);
        };
        switch (result.effect) {
            .none => call.reply(result.reply),
            .event => |which| {
                call.reply(result.reply);
                tray.emit(which);
            },
            .activate => |at| {
                call.reply(result.reply);
                const text = host.token;
                host.token = null;
                defer if (text) |owned| tray.gpa.free(owned);
                const token = text orelse return tray.emit(.{ .popup = at });
                tray.emit(.{ .activate = .{ .at = at, .token = token } });
            },
            .token => |text| {
                const copy = tray.gpa.dupe(u8, text) catch {
                    call.reply(.{ .failure = .failed("Out of memory") });
                    return tray.emit(.out_of_memory);
                };
                if (host.token) |old| tray.gpa.free(old);
                host.token = copy;
                call.reply(result.reply);
            },
        }
    }
};

const testing = std.testing;
const fixture = @import("tray_test.zig");
const internal = dbus.internal;
const encode = internal.encode;
const ScriptBus = internal.ScriptBus;

const unique = ":1.42";
const peer = ":1.7";
const bus_name = "org.zui.KitCheck";

const Script = struct {
    arena: Allocator,
    events: std.ArrayList(ScriptBus.Event) = .empty,

    fn recv(s: *Script, header: encode.Header, body: []const dbus.Value) !void {
        try s.events.append(s.arena, .{ .recv = try encode.frame(s.arena, header, body) });
    }

    fn send(s: *Script, header: encode.Header, body: []const dbus.Value) !void {
        try s.events.append(s.arena, .{ .send = try encode.frame(s.arena, header, body) });
    }

    fn busCall(s: *Script, serial: u32, member: []const u8, body: []const dbus.Value) !void {
        try s.recv(.{
            .kind = .call,
            .serial = serial,
            .destination = dbus.bus_name,
            .path = dbus.bus_path,
            .interface = dbus.bus_name,
            .member = member,
        }, body);
    }

    fn busReturn(s: *Script, reply_serial: u32, body: []const dbus.Value) !void {
        try s.send(.{
            .kind = .@"return",
            .serial = 1000 + reply_serial,
            .reply_serial = reply_serial,
            .destination = unique,
            .sender = dbus.bus_name,
        }, body);
    }

    fn start(s: *Script) !void {
        var line: [64]u8 = undefined;
        const auth = internal.address.authLine(&line, std.os.linux.geteuid());
        try s.events.append(s.arena, .{ .recv = try s.arena.dupe(u8, auth) });
        try s.events.append(s.arena, .{ .send = "OK 0123456789abcdef0123456789abcdef\r\n" });
        try s.events.append(s.arena, .{ .recv = internal.address.begin_line });
        try s.busCall(1, "Hello", &.{});
        try s.busReturn(1, &.{.{ .string = unique }});
        try s.busCall(2, "RequestName", &.{ .{ .string = bus_name }, .{ .uint32 = 4 } });
        try s.busReturn(2, &.{.{ .uint32 = 1 }});
        const rule = "type='signal',sender='org.freedesktop.DBus'," ++
            "interface='org.freedesktop.DBus',member='NameOwnerChanged'," ++
            "path='/org/freedesktop/DBus'";
        try s.busCall(3, "AddMatch", &.{.{ .string = rule }});
        try s.busReturn(3, &.{});
    }

    fn register(s: *Script, serial: u32) !void {
        try s.recv(.{
            .kind = .call,
            .serial = serial,
            .destination = sni.watcher,
            .path = sni.watcher_path,
            .interface = sni.watcher,
            .member = "RegisterStatusNotifierItem",
        }, &.{.{ .string = bus_name }});
    }

    fn itemCall(s: *Script, serial: u32, member: []const u8, body: []const dbus.Value) !void {
        try s.send(.{
            .kind = .call,
            .serial = serial,
            .destination = unique,
            .sender = peer,
            .path = sni.item_path,
            .interface = sni.item_interface,
            .member = member,
        }, body);
    }

    fn returned(s: *Script, serial: u32, reply_serial: u32) !void {
        try s.recv(.{
            .kind = .@"return",
            .serial = serial,
            .reply_serial = reply_serial,
            .destination = peer,
        }, &.{});
    }

    fn signal(
        s: *Script,
        serial: u32,
        path: []const u8,
        interface: []const u8,
        member: []const u8,
        body: []const dbus.Value,
    ) !void {
        try s.recv(.{
            .kind = .signal,
            .serial = serial,
            .path = path,
            .interface = interface,
            .member = member,
        }, body);
    }
};

const Recorder = struct {
    arena: Allocator,
    tray: *Tray = undefined,
    changed: tray_zig.Tip,
    events: std.ArrayList(tray_zig.Event) = .empty,
    status: ?tray_zig.Status = null,

    fn sink(recorder: *Recorder) tray_zig.Sink {
        return .{ .context = recorder, .event = event };
    }

    fn event(context: *anyopaque, which: tray_zig.Event) void {
        const recorder: *Recorder = @ptrCast(@alignCast(context));
        recorder.record(which) catch @panic("out of memory");
    }

    fn record(recorder: *Recorder, which: tray_zig.Event) Allocator.Error!void {
        const arena = recorder.arena;
        try recorder.events.append(arena, switch (which) {
            .activate => |click| .{ .activate = .{
                .at = click.at,
                .token = try arena.dupe(u8, click.token),
            } },
            else => which,
        });
        if (which != .pick) return;
        var values = recorder.tray.status();
        if (values.failure) |text| values.failure = try arena.dupe(u8, text);
        if (values.endpoint) |text| values.endpoint = try arena.dupe(u8, text);
        recorder.status = values;
        try recorder.tray.update(recorder.changed);
    }
};

const DropWatch = struct {
    loop: *Loop,
    tray: *Tray,
    recorder: *const Recorder,
    timer: loop_zig.Timer = undefined,

    fn check(watch: *DropWatch) void {
        if (watch.recorder.status != null and watch.tray.host == null) return watch.loop.stop();
        watch.loop.arm(watch.timer, 5);
    }
};

fn expectScript(bus: *ScriptBus) !void {
    if (bus.finish()) |mismatch| {
        const shape = "script event {d}: {s}\n{any}\n";
        std.debug.print(shape, .{ mismatch.index, mismatch.reason, mismatch.got });
        return error.TestUnexpectedResult;
    }
}

test "no session bus: the item error names the bus failure" {
    var loop: Loop = try .init(testing.allocator, .{});
    defer loop.deinit();
    var model: fixture.Model = .{};
    var tray: Tray = undefined;
    const no_bus: Bus = .{ .failure = .failed(dbus.no_session_bus) };
    try tray.start(testing.allocator, &loop, no_bus, model.options(.{}));
    defer tray.close();
    const values = tray.status();
    try testing.expect(!values.connected);
    try testing.expectEqual(@as(?[]const u8, null), values.endpoint);
    const text = "SNI tray: org.freedesktop.DBus.Error.Failed: " ++ dbus.no_session_bus;
    try testing.expectEqualStrings(text, values.failure.?);
}

test "the SNI host starts, registers, answers calls, updates and closes" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const tip: tray_zig.Tip = .{ .title = "Zui", .detail = "No session selected" };
    const changed: tray_zig.Tip = .{ .title = "Track", .detail = tip.detail };

    var s: Script = .{ .arena = arena };
    try s.start();
    try s.register(4);
    try s.busReturn(4, &.{});
    try s.itemCall(20, "ProvideXdgActivationToken", &.{.{ .string = "tok-1" }});
    try s.returned(5, 20);
    try s.itemCall(21, "Activate", &.{ .{ .int32 = 0 }, .{ .int32 = 0 } });
    try s.returned(6, 21);
    try s.itemCall(22, "Scroll", &.{ .{ .int32 = 1 }, .{ .string = "vertical" } });
    try s.returned(7, 22);
    const clicked = [_]dbus.Value{
        .{ .int32 = fixture.open_id },
        .{ .string = "clicked" },
        .{ .variant = &.{ .string = "" } },
        .{ .uint32 = 0 },
    };
    try s.send(.{
        .kind = .call,
        .serial = 23,
        .destination = unique,
        .sender = peer,
        .path = sni.menu_path,
        .interface = sni.menu_interface,
        .member = "Event",
    }, &clicked);
    try s.returned(8, 23);
    const menu = sni.menu_interface;
    try s.signal(9, sni.menu_path, menu, "LayoutUpdated", &sni.layoutUpdated(2));
    const properties = try sni.changedProperties(arena, changed);
    try s.signal(10, sni.item_path, dbus.properties_interface, "PropertiesChanged", &.{
        .{ .string = sni.item_interface },
        .{ .dict = &properties },
        try dbus.strings(arena, &.{}),
    });
    try s.signal(11, sni.item_path, sni.item_interface, "NewIcon", &.{});
    try s.signal(12, sni.item_path, sni.item_interface, "NewToolTip", &.{});
    try s.send(.{
        .kind = .signal,
        .serial = 30,
        .sender = dbus.bus_name,
        .path = dbus.bus_path,
        .interface = dbus.bus_name,
        .member = "NameOwnerChanged",
    }, &.{ .{ .string = sni.watcher }, .{ .string = "" }, .{ .string = ":1.9" } });
    try s.register(13);
    try s.busReturn(13, &.{});
    try s.events.append(arena, .close);

    const bus = try ScriptBus.start(testing.allocator, s.events.items);
    defer bus.deinit();

    var loop: Loop = try .init(testing.allocator, .{});
    defer loop.deinit();
    var tray: Tray = undefined;
    var recorder: Recorder = .{ .arena = arena, .tray = &tray, .changed = changed };
    var model: fixture.Model = .{};
    var options = model.options(tip);
    options.bus_name = bus_name;
    options.sink = recorder.sink();
    const address = try testing.allocator.dupe(u8, bus.address());
    try tray.start(testing.allocator, &loop, .{ .address = address }, options);
    defer tray.close();
    var watch: DropWatch = .{ .loop = &loop, .tray = &tray, .recorder = &recorder };
    watch.timer = try loop.addTimer(.init(&watch, DropWatch.check));
    defer loop.removeTimer(watch.timer);
    loop.arm(watch.timer, 5);
    try loop.run();
    try expectScript(bus);

    const seen = recorder.events.items;
    try testing.expectEqual(@as(usize, 3), seen.len);
    try testing.expectEqual([2]i32{ 0, 0 }, seen[0].activate.at);
    try testing.expectEqualStrings("tok-1", seen[0].activate.token);
    try testing.expectEqual(@as(i32, 1), seen[1].scroll);
    try testing.expectEqual(fixture.open_id, seen[2].pick);
    const values = recorder.status.?;
    try testing.expect(values.connected and values.shown);
    try testing.expectEqualStrings(bus_name, values.endpoint.?);
    try testing.expectEqual(@as(?[]const u8, null), values.failure);
    try testing.expect(tray.starting != null);
    try testing.expect(!tray.status().connected);
}
