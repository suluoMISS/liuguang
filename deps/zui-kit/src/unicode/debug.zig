// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT

const std = @import("std");
const Writer = std.Io.Writer;
const tables = @import("tables.zig");
const bounds = @import("bounds.zig");

pub const DebugForm = enum {
    string,
    escape,
};

const Flags = struct {
    extend: bool,
    single: bool,
    double: bool,
};

pub fn writeDebug(
    w: *Writer,
    text: []const u8,
    form: DebugForm,
) (Writer.Error || error{InvalidUtf8})!void {
    var scalars = (try std.unicode.Utf8View.init(text)).iterator();
    switch (form) {
        .string => {
            try w.writeByte('"');
            while (scalars.nextCodepoint()) |scalar| {
                try writeEscaped(w, scalar, .{ .extend = true, .single = false, .double = true });
            }
            try w.writeByte('"');
        },
        .escape => {
            var flags: Flags = .{ .extend = true, .single = true, .double = true };
            while (scalars.nextCodepoint()) |scalar| {
                try writeEscaped(w, scalar, flags);
                flags.extend = false;
            }
        },
    }
}

pub fn writeDebugScalar(w: *Writer, scalar: u21) Writer.Error!void {
    try w.writeByte('\'');
    try writeEscaped(w, scalar, .{ .extend = true, .single = true, .double = false });
    try w.writeByte('\'');
}

fn writeEscaped(w: *Writer, scalar: u21, flags: Flags) Writer.Error!void {
    switch (scalar) {
        0 => return w.writeAll("\\0"),
        '\t' => return w.writeAll("\\t"),
        '\r' => return w.writeAll("\\r"),
        '\n' => return w.writeAll("\\n"),
        '\\' => return w.writeAll("\\\\"),
        '"' => if (flags.double) return w.writeAll("\\\""),
        '\'' => if (flags.single) return w.writeAll("\\'"),
        else => {},
    }
    if (flags.extend and bounds.contains(&tables.debug_extend, scalar)) return writeHex(w, scalar);
    if (!bounds.contains(&tables.printable, scalar)) return writeHex(w, scalar);
    try w.printUnicodeCodepoint(scalar);
}

fn writeHex(w: *Writer, scalar: u21) Writer.Error!void {
    try w.print("\\u{{{x}}}", .{scalar});
}

const testing = std.testing;

fn expectDebug(expected: []const u8, text: []const u8, form: DebugForm) !void {
    var buffer: [64]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    try writeDebug(&w, text, form);
    try testing.expectEqualStrings(expected, w.buffered());
}

fn expectDebugScalar(expected: []const u8, scalar: u21) !void {
    var buffer: [16]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    try writeDebugScalar(&w, scalar);
    try testing.expectEqualStrings(expected, w.buffered());
}

test writeDebug {
    try expectDebug("\"a\\\"b'c\"", "a\"b'c", .string);
    try expectDebug("a\\\"b\\'c", "a\"b'c", .escape);
    try expectDebug("\"\\u{301}x\\u{301}\"", "\u{301}x\u{301}", .string);
    try expectDebug("\\u{301}x\u{301}", "\u{301}x\u{301}", .escape);
    try expectDebug("\"\\t\\0\\u{1b}\"", "\t\x00\x1b", .string);
    try expectDebug("\"\\u{a0}\\u{ad}\\u{3000}\"", "\u{a0}\u{ad}\u{3000}", .string);
    try expectDebug("\"\\u{fe0f}\"", "\u{fe0f}", .string);
    try expectDebug("\"\u{ff9e}\"", "\u{ff9e}", .string);
    try expectDebug("\"日本\"", "日本", .string);
    try expectDebug("\"\"", "", .string);
    try expectDebug("", "", .escape);
    try expectDebug("\"\\r\\n\\\\ \\u{10ffff}\\u{e0001}\"", "\r\n\\ \u{10ffff}\u{e0001}", .string);
}

test "writeDebug refuses bytes that are not UTF-8 text and writes no byte" {
    var buffer: [16]u8 = undefined;
    const bad = [_][]const u8{
        "a\x80",
        "\xED\xA0\x80",
        "\xC0\x80",
        "\xF4\x90\x80\x80",
        "x\xE2\x82",
    };
    for (bad) |text| {
        for ([_]DebugForm{ .string, .escape }) |form| {
            var w: Writer = .fixed(&buffer);
            try testing.expectError(error.InvalidUtf8, writeDebug(&w, text, form));
            try testing.expectEqual(0, w.end);
        }
    }
}

test "writeDebug returns the error of the writer" {
    var buffer: [3]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    try testing.expectError(error.WriteFailed, writeDebug(&w, "abcd", .string));
}

test writeDebugScalar {
    try expectDebugScalar("'\\''", '\'');
    try expectDebugScalar("'\"'", '"');
    try expectDebugScalar("'\\u{301}'", 0x0301);
    try expectDebugScalar("'a'", 'a');
    try expectDebugScalar("'\\0'", 0);
    try expectDebugScalar("'\\u{7f}'", 0x7F);
    try expectDebugScalar("'\u{ff9f}'", 0xFF9F);
    try expectDebugScalar("'\\u{d800}'", 0xD800);
    try expectDebugScalar("'\\u{1fffff}'", 0x1FFFFF);
}
