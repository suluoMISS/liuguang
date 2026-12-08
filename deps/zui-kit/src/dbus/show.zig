// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Writer = std.Io.Writer;
const Value = @import("value.zig").Value;

pub const long_bytes = 4096;

pub fn list(w: *Writer, values: []const Value) Writer.Error!void {
    for (values, 0..) |v, i| {
        if (i > 0) try w.writeByte(',');
        try one(w, v);
    }
}

pub fn quoted(w: *Writer, bytes: []const u8) Writer.Error!void {
    try w.writeByte('"');
    for (bytes) |b| {
        if (b == '"' or b == '\\' or b < 0x20 or b >= 0x7f) {
            try w.print("\\{x:0>2}", .{b});
        } else {
            try w.writeByte(b);
        }
    }
    try w.writeByte('"');
}

fn uniform(bytes: []const u8) bool {
    for (bytes) |b| if (b != bytes[0]) return false;
    return true;
}

pub fn one(w: *Writer, v: Value) Writer.Error!void {
    switch (v) {
        .boolean => |b| try w.print("b{d}", .{@intFromBool(b)}),
        .byte => |n| try w.print("y{d}", .{n}),
        .int32 => |n| try w.print("i{d}", .{n}),
        .uint32 => |n| try w.print("u{d}", .{n}),
        .int64 => |n| try w.print("x{d}", .{n}),
        .uint64 => |n| try w.print("t{d}", .{n}),
        .float64 => |f| try w.print("d{x:0>16}", .{@as(u64, @bitCast(f))}),
        .string => |s| {
            try w.writeByte('s');
            try quoted(w, s);
        },
        .path => |s| {
            try w.writeByte('o');
            try quoted(w, s);
        },
        .signature => |s| {
            try w.writeByte('g');
            try quoted(w, s);
        },
        .bytes => |bytes| if (bytes.len > long_bytes and uniform(bytes)) {
            try w.print("ay*{d}:{d}", .{ bytes.len, bytes[0] });
        } else {
            try w.print("ay[{x}]", .{bytes});
        },
        .array => |array| {
            try w.writeByte('a');
            try quoted(w, array.element);
            try w.writeByte('[');
            try list(w, array.items);
            try w.writeByte(']');
        },
        .dict => |entries| {
            try w.writeAll("D[");
            for (entries, 0..) |e, i| {
                if (i > 0) try w.writeByte(',');
                try quoted(w, e.key);
                try w.writeByte('=');
                try one(w, e.value);
            }
            try w.writeByte(']');
        },
        .structure => |fields| {
            try w.writeByte('(');
            try list(w, fields);
            try w.writeByte(')');
        },
        .variant => |inner| {
            try w.writeAll("v(");
            try one(w, inner.*);
            try w.writeByte(')');
        },
    }
}

test "text form" {
    var buffer: [256]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    const inner: Value = .{ .int32 = -1 };
    const entries = [_]Value.Entry{.{ .key = "k", .value = .{ .variant = &inner } }};
    const names = [_]Value{.{ .string = "a" }};
    try list(&w, &.{
        .{ .string = "h\"i\\\x00é" },
        .{ .bytes = &.{ 1, 255 } },
        .{ .dict = &entries },
        .{ .float64 = 1.0 },
        .{ .array = .{ .element = "s", .items = &names } },
    });
    try std.testing.expectEqualStrings(
        "s\"h\\22i\\5c\\00\\c3\\a9\",ay[01ff],D[\"k\"=v(i-1)],d3ff0000000000000,a\"s\"[s\"a\"]",
        w.buffered(),
    );
}
