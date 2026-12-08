// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Allocator = std.mem.Allocator;
const value_zig = @import("value.zig");
const names = @import("names.zig");
const Value = value_zig.Value;

pub const max_array = 64 * 1024 * 1024;
pub const max_frame = 128 * 1024 * 1024;

pub const Error = Allocator.Error || error{ ArrayTooLong, MessageTooLong };

pub const Kind = enum(u8) {
    call = 1,
    @"return" = 2,
    @"error" = 3,
    signal = 4,
    _,
};

pub const no_reply_expected: u8 = 0x01;

pub const Header = struct {
    kind: Kind,
    flags: u8 = 0,
    serial: u32,
    path: []const u8 = "",
    interface: []const u8 = "",
    member: []const u8 = "",
    error_name: []const u8 = "",
    reply_serial: u32 = 0,
    destination: []const u8 = "",
    sender: []const u8 = "",
};

const Encoder = struct {
    gpa: Allocator,
    out: *std.ArrayList(u8),
    base: usize,

    fn pad(e: Encoder, alignment: usize) Allocator.Error!void {
        const len = e.out.items.len - e.base;
        try e.out.appendNTimes(e.gpa, 0, std.mem.alignForward(usize, len, alignment) - len);
    }

    fn int(e: Encoder, comptime T: type, number: T) Allocator.Error!void {
        try e.pad(@sizeOf(T));
        var bytes: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &bytes, number, .little);
        try e.out.appendSlice(e.gpa, &bytes);
    }

    fn string(e: Encoder, bytes: []const u8) Allocator.Error!void {
        try e.int(u32, lengthField(bytes.len));
        try e.out.appendSlice(e.gpa, bytes);
        try e.out.append(e.gpa, 0);
    }

    fn signature(e: Encoder, bytes: []const u8) Allocator.Error!void {
        try e.out.append(e.gpa, @intCast(bytes.len));
        try e.out.appendSlice(e.gpa, bytes);
        try e.out.append(e.gpa, 0);
    }

    fn signatureOf(e: Encoder, v: Value) Allocator.Error!void {
        var buffer: [names.max_signature]u8 = undefined;
        try e.signature(value_zig.signatureInto(&buffer, v).?);
    }

    fn arrayStart(e: Encoder, element_alignment: usize) Allocator.Error!struct { usize, usize } {
        try e.int(u32, 0);
        const length_at = e.out.items.len - 4;
        try e.pad(element_alignment);
        return .{ length_at, e.out.items.len };
    }

    fn arrayEnd(e: Encoder, head: struct { usize, usize }) error{ArrayTooLong}!void {
        const len = e.out.items.len - head[1];
        if (len > max_array) return error.ArrayTooLong;
        std.mem.writeInt(u32, e.out.items[head[0]..][0..4], @intCast(len), .little);
    }

    fn value(e: Encoder, v: Value) Error!void {
        switch (v) {
            .boolean => |b| try e.int(u32, @intFromBool(b)),
            .byte => |b| try e.out.append(e.gpa, b),
            .int32 => |n| try e.int(i32, n),
            .uint32 => |n| try e.int(u32, n),
            .int64 => |n| try e.int(i64, n),
            .uint64 => |n| try e.int(u64, n),
            .float64 => |f| try e.int(u64, @bitCast(f)),
            .string, .path => |s| try e.string(s),
            .signature => |g| try e.signature(g),
            .bytes => |bytes| {
                const head = try e.arrayStart(1);
                try e.out.appendSlice(e.gpa, bytes);
                try e.arrayEnd(head);
            },
            .array => |array| {
                const head = try e.arrayStart(names.alignment(array.element[0]));
                for (array.items) |item| try e.value(item);
                try e.arrayEnd(head);
            },
            .dict => |entries| {
                const head = try e.arrayStart(8);
                for (entries) |entry| {
                    try e.pad(8);
                    try e.string(entry.key);
                    try e.signatureOf(entry.value);
                    try e.value(entry.value);
                }
                try e.arrayEnd(head);
            },
            .structure => |fields| {
                try e.pad(8);
                for (fields) |f| try e.value(f);
            },
            .variant => |inner| {
                try e.signatureOf(inner.*);
                try e.value(inner.*);
            },
        }
    }

    fn field(e: Encoder, code: u8, type_byte: u8, text: []const u8) Allocator.Error!void {
        if (text.len == 0) return;
        try e.pad(8);
        try e.out.appendSlice(e.gpa, &.{ code, 1, type_byte, 0 });
        if (type_byte == 'g') try e.signature(text) else try e.string(text);
    }
};

fn lengthField(len: usize) u32 {
    return std.math.cast(u32, len) orelse std.math.maxInt(u32);
}

pub fn bodySignature(buffer: *[names.max_signature]u8, body: []const Value) ?[]const u8 {
    var w: std.Io.Writer = .fixed(buffer);
    for (body) |v| v.writeSignature(&w) catch return null;
    return w.buffered();
}

pub fn frame(gpa: Allocator, header: Header, body: []const Value) Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try appendFrame(gpa, &out, header, body);
    return out.toOwnedSlice(gpa);
}

pub fn appendFrame(
    gpa: Allocator,
    out: *std.ArrayList(u8),
    header: Header,
    body: []const Value,
) Error!void {
    const base = out.items.len;
    errdefer out.shrinkRetainingCapacity(base);
    const e: Encoder = .{ .gpa = gpa, .out = out, .base = base };

    try out.appendSlice(gpa, &.{ 'l', @backingInt(header.kind), header.flags, 1 });
    try e.int(u32, 0);
    try e.int(u32, header.serial);
    try e.int(u32, 0);

    try e.field(1, 'o', header.path);
    try e.field(2, 's', header.interface);
    if (header.kind != .@"error") try e.field(3, 's', header.member);
    if (header.kind == .@"error") try e.field(4, 's', header.error_name);
    if (header.reply_serial != 0) {
        try e.pad(8);
        try out.appendSlice(gpa, &.{ 5, 1, 'u', 0 });
        try e.int(u32, header.reply_serial);
    }
    try e.field(6, 's', header.destination);
    try e.field(7, 's', header.sender);
    var sig_buffer: [names.max_signature]u8 = undefined;
    try e.field(8, 'g', bodySignature(&sig_buffer, body).?);

    const fields_len = out.items.len - base - 16;
    try e.pad(8);
    const body_start = out.items.len;
    for (body) |v| try e.value(v);
    if (fields_len > max_array) return error.ArrayTooLong;
    if (out.items.len - base > max_frame) return error.MessageTooLong;

    const head = out.items[base..][0..16];
    std.mem.writeInt(u32, head[4..8], @intCast(out.items.len - body_start), .little);
    std.mem.writeInt(u32, head[12..16], @intCast(fields_len), .little);
}

const testing = std.testing;

fn hex(comptime text: []const u8) [text.len / 2]u8 {
    var bytes: [text.len / 2]u8 = undefined;
    _ = std.fmt.hexToBytes(&bytes, text) catch unreachable;
    return bytes;
}

test "Hello frame matches the spec example" {
    const bytes = try frame(testing.allocator, .{
        .kind = .call,
        .serial = 1,
        .path = "/org/freedesktop/DBus",
        .interface = "org.freedesktop.DBus",
        .member = "Hello",
        .destination = "org.freedesktop.DBus",
    }, &.{});
    defer testing.allocator.free(bytes);
    try testing.expectEqual(128, bytes.len);
    try testing.expectEqualSlices(u8, &hex("6c01000100000000010000006d000000"), bytes[0..16]);
    try testing.expectEqualSlices(u8, &hex("01016f0015000000"), bytes[16..24]);
    try testing.expectEqualStrings("Hello", bytes[88..93]);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, bytes[125..128]);
}

test "body values and lengths" {
    const gpa = testing.allocator;
    const entries = [_]Value.Entry{.{ .key = "k", .value = .{ .uint32 = 7 } }};
    const body = [_]Value{
        .{ .byte = 1 },
        .{ .dict = &entries },
        .{ .array = .{ .element = "x", .items = &.{} } },
    };
    const bytes = try frame(
        gpa,
        .{ .kind = .signal, .serial = 2, .path = "/", .interface = "a.b", .member = "c" },
        &body,
    );
    defer gpa.free(bytes);
    const body_len = std.mem.readInt(u32, bytes[4..8], .little);
    const fields_len = std.mem.readInt(u32, bytes[12..16], .little);
    const start = std.mem.alignForward(usize, 16 + fields_len, 8);
    try testing.expectEqual(bytes.len, start + body_len);
    try testing.expectEqual(32, body_len);
    const expected = hex("01000000" ++ "10000000" ++ "01000000" ++ "6b00" ++ "017500" ++
        "000000" ++ "07000000" ++ "00000000" ++ "00000000");
    try testing.expectEqualSlices(u8, &expected, bytes[start..]);
}

test "array too long" {
    const gpa = testing.allocator;
    const big = try gpa.alloc(u8, max_array + 1);
    defer gpa.free(big);
    @memset(big, 0);
    try testing.expectError(
        error.ArrayTooLong,
        frame(gpa, .{ .kind = .signal, .serial = 1 }, &.{.{ .bytes = big }}),
    );
}

test "field array too long" {
    const gpa = testing.allocator;
    const path = try gpa.alloc(u8, max_array + 1);
    defer gpa.free(path);
    @memset(path, 'a');
    const header: Header = .{ .kind = .call, .serial = 1, .path = path, .member = "M" };
    try testing.expectError(error.ArrayTooLong, frame(gpa, header, &.{}));
    const big = try gpa.alloc(u8, max_array);
    defer gpa.free(big);
    @memset(big, 0);
    try testing.expectError(error.ArrayTooLong, frame(gpa, header, &.{.{ .bytes = big }}));
}

test "text length field" {
    try testing.expectEqual(5, lengthField(5));
    try testing.expectEqual(std.math.maxInt(u32), lengthField(std.math.maxInt(u32)));
    try testing.expectEqual(std.math.maxInt(u32), lengthField(5 * 1024 * 1024 * 1024));
}
