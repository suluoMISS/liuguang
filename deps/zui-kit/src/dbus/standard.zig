// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Allocator = std.mem.Allocator;
const value_zig = @import("value.zig");
const Value = value_zig.Value;
const Failure = value_zig.Failure;
const Message = value_zig.Message;

pub const Property = Value.Entry;

pub const introspectable = "org.freedesktop.DBus.Introspectable";
pub const properties = "org.freedesktop.DBus.Properties";

pub const Standard = union(enum) {
    introspect,
    get: struct { interface: []const u8, name: []const u8 },
    get_all: struct { interface: []const u8 },
    set: struct { interface: []const u8, name: []const u8, value: Value },
    other,
};

fn argument(message: Message, index: usize) ?[]const u8 {
    if (index >= message.body.len) return null;
    return value_zig.text(message.body[index]);
}

pub fn classify(message: Message, failure: *Failure) error{Failure}!Standard {
    const text_necessary: Failure = .invalidArgs("Text is necessary");
    if (std.mem.eql(u8, message.interface, introspectable)) {
        if (std.mem.eql(u8, message.member, "Introspect")) return .introspect;
        return .other;
    }
    if (!std.mem.eql(u8, message.interface, properties)) return .other;

    const member = std.meta.stringToEnum(
        enum { Get, GetAll, Set },
        message.member,
    ) orelse return .other;
    if (member == .Set and message.body.len < 3) {
        failure.* = .invalidArgs("A value is necessary");
        return error.Failure;
    }
    const interface = argument(message, 0) orelse {
        failure.* = text_necessary;
        return error.Failure;
    };
    if (member == .GetAll) return .{ .get_all = .{ .interface = interface } };
    const name = argument(message, 1) orelse {
        failure.* = text_necessary;
        return error.Failure;
    };
    return switch (member) {
        .Get => .{ .get = .{ .interface = interface, .name = name } },
        .Set => .{
            .set = .{
                .interface = interface,
                .name = name,
                .value = value_zig.plain(message.body[2]),
            },
        },
        .GetAll => unreachable,
    };
}

pub fn introspectReply(arena: Allocator, xml: []const u8) Allocator.Error![1]Value {
    return .{.{ .string = try std.mem.concat(arena, u8, &.{ "<node>", xml, "</node>" }) }};
}

fn unknownInterface(arena: Allocator, interface: []const u8) Allocator.Error!Failure {
    return .{
        .name = Failure.prefix ++ "UnknownInterface",
        .text = try std.mem.concat(arena, u8, &.{ "No interface ", interface }),
    };
}

pub const Reply = value_zig.Outcome([1]Value);

pub fn getReply(
    arena: Allocator,
    interface: []const u8,
    name: []const u8,
    list: ?[]const Property,
) Allocator.Error!Reply {
    const pairs = list orelse return .{ .failure = try unknownInterface(arena, interface) };
    for (pairs) |*pair| {
        if (std.mem.eql(u8, pair.key, name)) return .{ .ok = .{.{ .variant = &pair.value }} };
    }
    return .{ .failure = .{
        .name = Failure.prefix ++ "UnknownProperty",
        .text = try std.mem.concat(arena, u8, &.{ "No property ", name }),
    } };
}

pub fn getAllReply(
    arena: Allocator,
    interface: []const u8,
    list: ?[]const Property,
) Allocator.Error!Reply {
    const pairs = list orelse return .{ .failure = try unknownInterface(arena, interface) };
    return .{ .ok = .{.{ .dict = pairs }} };
}

pub fn readOnly(arena: Allocator, name: []const u8) Allocator.Error!Failure {
    return .{
        .name = Failure.prefix ++ "PropertyReadOnly",
        .text = try std.mem.concat(arena, u8, &.{ name, " is read-only" }),
    };
}

pub fn unknownMethod(arena: Allocator, message: Message) Allocator.Error!Failure {
    return .{
        .name = Failure.prefix ++ "UnknownMethod",
        .text = try std.mem.concat(
            arena,
            u8,
            &.{ "No method ", message.interface, ".", message.member },
        ),
    };
}

const testing = std.testing;

fn messageOf(interface: []const u8, member: []const u8, body: []const Value) Message {
    return .{
        .sender = ":1.1",
        .path = "/",
        .interface = interface,
        .member = member,
        .body = body,
    };
}

test "classify" {
    var failure: Failure = undefined;
    try testing.expectEqual(
        .introspect,
        try classify(messageOf(introspectable, "Introspect", &.{}), &failure),
    );
    try testing.expectEqual(
        .other,
        try classify(messageOf(introspectable, "Other", &.{}), &failure),
    );
    try testing.expectEqual(.other, try classify(messageOf("", "Get", &.{}), &failure));

    const inner: Value = .{ .string = "a.b" };
    const get = try classify(
        messageOf(properties, "Get", &.{ .{ .variant = &inner }, .{ .path = "/n" } }),
        &failure,
    );
    try testing.expectEqualStrings("a.b", get.get.interface);
    try testing.expectEqualStrings("/n", get.get.name);

    try testing.expectError(
        error.Failure,
        classify(messageOf(properties, "Get", &.{.{ .string = "a" }}), &failure),
    );
    try testing.expectEqualStrings("Text is necessary", failure.text);
    try testing.expectError(
        error.Failure,
        classify(messageOf(properties, "GetAll", &.{.{ .signature = "s" }}), &failure),
    );
    try testing.expectError(
        error.Failure,
        classify(messageOf(properties, "Set", &.{ .{ .uint32 = 1 }, .{ .uint32 = 1 } }), &failure),
    );
    try testing.expectEqualStrings("A value is necessary", failure.text);
    try testing.expectError(
        error.Failure,
        classify(
            messageOf(
                properties,
                "Set",
                &.{ .{ .uint32 = 1 }, .{ .string = "n" }, .{ .byte = 1 } },
            ),
            &failure,
        ),
    );
    try testing.expectEqualStrings("Text is necessary", failure.text);

    const value: Value = .{ .byte = 9 };
    const set = try classify(
        messageOf(
            properties,
            "Set",
            &.{ .{ .string = "i" }, .{ .string = "n" }, .{ .variant = &value } },
        ),
        &failure,
    );
    try testing.expectEqual(9, set.set.value.byte);
}

test "replies" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const list = [_]Property{
        .{ .key = "A", .value = .{ .uint32 = 1 } },
        .{ .key = "A", .value = .{ .uint32 = 2 } },
    };

    try testing.expectEqualStrings(
        "<node><x/></node>",
        (try introspectReply(arena, "<x/>"))[0].string,
    );
    try testing.expectEqual(1, (try getReply(arena, "i", "A", &list)).ok[0].variant.uint32);
    const missing = (try getReply(arena, "i", "B", &list)).failure;
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.UnknownProperty", missing.name);
    try testing.expectEqualStrings("No property B", missing.text);
    try testing.expectEqualStrings(
        "No interface i",
        (try getReply(arena, "i", "A", null)).failure.text,
    );
    try testing.expectEqual(2, (try getAllReply(arena, "i", &list)).ok[0].dict.len);
    try testing.expectEqualStrings(
        "No interface j",
        (try getAllReply(arena, "j", null)).failure.text,
    );
    try testing.expectEqualStrings("A is read-only", (try readOnly(arena, "A")).text);
    try testing.expectEqualStrings(
        "No method a.b.C",
        (try unknownMethod(arena, messageOf("a.b", "C", &.{}))).text,
    );
}
