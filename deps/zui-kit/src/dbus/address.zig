// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Allocator = std.mem.Allocator;
const Environ = std.process.Environ;
const sys = @import("sys.zig");
const Failure = @import("value.zig").Failure;
const Place = sys.Place;

pub const no_session_bus = "There is no session bus";

fn variable(env: *const Environ.Map, name: []const u8) ?[]const u8 {
    const v = env.get(name) orelse return null;
    if (v.len == 0 or !std.unicode.utf8ValidateSlice(v)) return null;
    return v;
}

pub fn session(
    gpa: Allocator,
    env: *const Environ.Map,
    failure: *Failure,
) (Allocator.Error || error{Failure})![]u8 {
    if (variable(env, "DBUS_SESSION_BUS_ADDRESS")) |address| return gpa.dupe(u8, address);
    if (env.get("XDG_RUNTIME_DIR")) |dir| if (std.unicode.utf8ValidateSlice(dir)) {
        const separator = if (dir.len == 0 or dir[dir.len - 1] == '/') "" else "/";
        const path = try std.mem.concatWithSentinel(gpa, u8, &.{ dir, separator, "bus" }, 0);
        defer gpa.free(path);
        if (sys.exists(path)) return escapedPath(gpa, path);
    };
    failure.* = .failed(no_session_bus);
    return error.Failure;
}

pub fn escapedPath(gpa: Allocator, path: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "unix:path=");
    for (path) |c| try out.appendSlice(gpa, switch (c) {
        '%' => "%25",
        ',' => "%2c",
        ';' => "%3b",
        else => &.{c},
    });
    return out.toOwnedSlice(gpa);
}

pub fn parse(arena: Allocator, address: []const u8) Allocator.Error![]Place {
    var places: std.ArrayList(Place) = .empty;
    var entries = std.mem.splitScalar(u8, address, ';');
    while (entries.next()) |entry_text| {
        if (!std.mem.startsWith(u8, entry_text, "unix:")) continue;
        var pairs = std.mem.splitScalar(u8, entry_text["unix:".len..], ',');
        while (pairs.next()) |pair| {
            const eq = std.mem.findScalar(u8, pair, '=') orelse continue;
            const key = pair[0..eq];
            const raw = pair[eq + 1 ..];
            if (std.mem.eql(u8, key, "path")) {
                try places.append(arena, .{ .path = try unescape(arena, raw) });
                break;
            }
            if (std.mem.eql(u8, key, "abstract")) {
                try places.append(arena, .{ .abstract = try unescape(arena, raw) });
                break;
            }
        }
    }
    return places.toOwnedSlice(arena);
}

pub fn unescape(arena: Allocator, text: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = try .initCapacity(arena, text.len);
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '%' and i + 2 < text.len) {
            if (escapedByte(text[i + 1], text[i + 2])) |byte| {
                out.appendAssumeCapacity(byte);
                i += 3;
                continue;
            }
        }
        out.appendAssumeCapacity(text[i]);
        i += 1;
    }
    return out.items;
}

fn escapedByte(first: u8, second: u8) ?u8 {
    const low = std.fmt.charToDigit(second, 16) catch return null;
    if (first == '+') return low;
    const high = std.fmt.charToDigit(first, 16) catch return null;
    return high * 16 + low;
}

pub fn authLine(buffer: *[64]u8, uid: u32) []const u8 {
    var decimal: [10]u8 = undefined;
    const digits = std.mem.print(&decimal, "{d}", .{uid}) catch unreachable;
    var w: std.Io.Writer = .fixed(buffer);
    w.writeAll("\x00AUTH EXTERNAL ") catch unreachable;
    for (digits) |d| w.print("{x:0>2}", .{d}) catch unreachable;
    w.writeAll("\r\n") catch unreachable;
    return w.buffered();
}

pub const begin_line = "BEGIN\r\n";

const testing = std.testing;

test "parse address texts" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const places = try parse(
        arena,
        "tcp:host=x;unix:guid=1,path=/a%2cb%2C%zz%+5,abstract=x;unix:abstract=q%;unix:tmpdir=/t;",
    );
    try testing.expectEqual(2, places.len);
    try testing.expectEqualStrings("/a,b,%zz\x05", places[0].path);
    try testing.expectEqualStrings("q%", places[1].abstract);
    try testing.expectEqual(0, (try parse(arena, "")).len);
}

test "auth line" {
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("\x00AUTH EXTERNAL 31303030\r\n", authLine(&buffer, 1000));
    try testing.expectEqualStrings(
        "\x00AUTH EXTERNAL 34323934393637323935\r\n",
        authLine(&buffer, std.math.maxInt(u32)),
    );
}

test "session addresses" {
    const gpa = testing.allocator;
    var env: Environ.Map = .init(gpa);
    defer env.deinit();
    var failure: Failure = undefined;
    try testing.expectError(error.Failure, session(gpa, &env, &failure));
    try testing.expectEqualStrings(no_session_bus, failure.text);

    try env.put("XDG_RUNTIME_DIR", "/");
    try testing.expectError(error.Failure, session(gpa, &env, &failure));
    try env.put("XDG_RUNTIME_DIR", "/sys");
    const from_dir = try session(gpa, &env, &failure);
    defer gpa.free(from_dir);
    try testing.expectEqualStrings("unix:path=/sys/bus", from_dir);

    try env.put("DBUS_SESSION_BUS_ADDRESS", "unix:abstract=a");
    const direct = try session(gpa, &env, &failure);
    defer gpa.free(direct);
    try testing.expectEqualStrings("unix:abstract=a", direct);

    const escaped = try escapedPath(gpa, "/a%b,c;d");
    defer gpa.free(escaped);
    try testing.expectEqualStrings("unix:path=/a%25b%2cc%3bd", escaped);
}
