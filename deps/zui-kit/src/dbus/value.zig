// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

pub const Value = union(enum) {
    boolean: bool,
    byte: u8,
    int32: i32,
    uint32: u32,
    int64: i64,
    uint64: u64,
    float64: f64,
    string: []const u8,
    path: []const u8,
    signature: []const u8,
    bytes: []const u8,
    array: Array,
    dict: []const Entry,
    structure: []const Value,
    variant: *const Value,

    pub const Array = struct {
        element: []const u8,
        items: []const Value,
    };

    pub const Entry = struct {
        key: []const u8,
        value: Value,
    };

    pub fn writeSignature(value: Value, w: *Writer) Writer.Error!void {
        switch (value) {
            .boolean => try w.writeByte('b'),
            .byte => try w.writeByte('y'),
            .int32 => try w.writeByte('i'),
            .uint32 => try w.writeByte('u'),
            .int64 => try w.writeByte('x'),
            .uint64 => try w.writeByte('t'),
            .float64 => try w.writeByte('d'),
            .string => try w.writeByte('s'),
            .path => try w.writeByte('o'),
            .signature => try w.writeByte('g'),
            .bytes => try w.writeAll("ay"),
            .array => |array| {
                try w.writeByte('a');
                try w.writeAll(array.element);
            },
            .dict => try w.writeAll("a{sv}"),
            .structure => |fields| {
                try w.writeByte('(');
                for (fields) |field| try field.writeSignature(w);
                try w.writeByte(')');
            },
            .variant => try w.writeByte('v'),
        }
    }
};

pub const Message = struct {
    sender: []const u8,
    path: []const u8,
    interface: []const u8,
    member: []const u8,
    body: []const Value,
};

pub const Failure = struct {
    name: []const u8,
    text: []const u8,

    pub const prefix = "org.freedesktop.DBus.Error.";

    pub fn failed(reason: []const u8) Failure {
        return .{ .name = prefix ++ "Failed", .text = reason };
    }

    pub fn notSupported(reason: []const u8) Failure {
        return .{ .name = prefix ++ "NotSupported", .text = reason };
    }

    pub fn invalidArgs(reason: []const u8) Failure {
        return .{ .name = prefix ++ "InvalidArgs", .text = reason };
    }

    pub fn format(failure: Failure, w: *Writer) Writer.Error!void {
        try w.print("{s}: {s}", .{ failure.name, failure.text });
    }
};

pub fn Outcome(comptime T: type) type {
    return union(enum) { ok: T, failure: Failure };
}

pub fn Callback(comptime Arg: type) type {
    return struct {
        const Self = @This();

        context: *anyopaque,
        function: *const fn (context: *anyopaque, arg: Arg) void,

        fn Function(comptime Context: type) type {
            return if (Arg == void) fn (Context) void else fn (Context, Arg) void;
        }

        pub fn init(context: anytype, comptime function: Function(@TypeOf(context))) Self {
            return .{ .context = @ptrCast(context), .function = struct {
                fn call(raw: *anyopaque, arg: Arg) void {
                    const typed: @TypeOf(context) = @ptrCast(@alignCast(raw));
                    if (Arg == void) function(typed) else function(typed, arg);
                }
            }.call };
        }

        pub fn call(callback: Self, arg: Arg) void {
            callback.function(callback.context, arg);
        }
    };
}

pub fn plain(value: Value) Value {
    var current = value;
    while (current == .variant) current = current.variant.*;
    return current;
}

pub fn text(value: Value) ?[]const u8 {
    return switch (plain(value)) {
        .string, .path => |t| t,
        else => null,
    };
}

pub fn items(value: Value) ?[]const Value {
    return switch (plain(value)) {
        .array => |array| array.items,
        .structure => |fields| fields,
        else => null,
    };
}

pub fn entry(value: Value, key: []const u8) ?Value {
    return switch (plain(value)) {
        .dict => |entries| for (entries) |e| {
            if (std.mem.eql(u8, e.key, key)) break e.value;
        } else null,
        else => null,
    };
}

pub fn strings(gpa: Allocator, list: []const []const u8) Allocator.Error!Value {
    const values = try gpa.alloc(Value, list.len);
    for (values, list) |*v, s| v.* = .{ .string = s };
    return .{ .array = .{ .element = "s", .items = values } };
}

pub fn signatureOf(gpa: Allocator, value: Value) Allocator.Error![]u8 {
    var aw: Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    value.writeSignature(&aw.writer) catch return error.OutOfMemory;
    return aw.toOwnedSlice();
}

pub fn signatureInto(buffer: []u8, value: Value) ?[]const u8 {
    var w: Writer = .fixed(buffer);
    value.writeSignature(&w) catch return null;
    return w.buffered();
}

const testing = std.testing;

test "plain, text, items and entry" {
    const inner: Value = .{ .string = "abc" };
    const once: Value = .{ .variant = &inner };
    const twice: Value = .{ .variant = &once };
    try testing.expectEqualStrings("abc", text(twice).?);
    try testing.expectEqual(null, text(.{ .signature = "s" }));
    try testing.expectEqualStrings("/a", text(.{ .path = "/a" }).?);

    const fields = [_]Value{ .{ .uint32 = 1 }, .{ .byte = 2 } };
    try testing.expectEqual(2, items(.{ .structure = &fields }).?.len);
    try testing.expectEqual(null, items(.{ .uint32 = 1 }));

    const entries = [_]Value.Entry{
        .{ .key = "a", .value = .{ .uint32 = 1 } },
        .{ .key = "a", .value = .{ .uint32 = 2 } },
    };
    try testing.expectEqual(1, entry(.{ .dict = &entries }, "a").?.uint32);
    try testing.expectEqual(null, entry(.{ .dict = &entries }, "b"));
}

test "signatures" {
    const gpa = testing.allocator;
    const list = try strings(gpa, &.{ "x", "y" });
    defer gpa.free(list.array.items);
    const leaf: Value = .{ .int64 = 1 };
    const fields = [_]Value{ list, .{ .dict = &.{} }, .{ .variant = &leaf }, .{ .bytes = "" } };
    const sig = try signatureOf(gpa, .{ .structure = &fields });
    defer gpa.free(sig);
    try testing.expectEqualStrings("(asa{sv}vay)", sig);
    var small: [2]u8 = undefined;
    try testing.expectEqual(null, signatureInto(&small, .{ .structure = &fields }));
}

test "failure display form" {
    var buf: [64]u8 = undefined;
    const shown = try std.mem.print(&buf, "{f}", .{Failure.failed("x")});
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.Failed: x", shown);
}
