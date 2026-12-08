// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT

const std = @import("std");
const tables = @import("tables.zig");
const bounds = @import("bounds.zig");
const grapheme = @import("grapheme.zig");
const debug = @import("debug.zig");
const word = @import("word.zig");
const width = @import("width.zig");
const search = @import("search.zig");

pub const Graphemes = grapheme.Graphemes;
pub const graphemes = grapheme.graphemes;
pub const DebugForm = debug.DebugForm;
pub const writeDebug = debug.writeDebug;
pub const writeDebugScalar = debug.writeDebugScalar;
pub const line = @import("line.zig");
pub const bidi = @import("bidi.zig");
pub const WordBounds = word.WordBounds;
pub const wordBounds = word.wordBounds;
pub const scalarWidth = width.scalarWidth;
pub const displayWidth = width.displayWidth;
pub const nextScalar = width.nextScalar;
pub const contains = bounds.contains;
pub const lower = search.lower;
pub const Words = search.Words;
pub const allWords = search.allWords;

pub const unicode_version: std.SemanticVersion = .{ .major = 17, .minor = 0, .patch = 0 };

pub fn isWhitespace(scalar: u21) bool {
    return std.mem.findScalar(u21, &tables.white_space, scalar) != null;
}

pub fn isAlphanumeric(scalar: u21) bool {
    return bounds.contains(&tables.alphanumeric, scalar);
}

pub const Lowercase = struct {
    buffer: [3]u21,
    len: u2,

    pub fn slice(self: *const Lowercase) []const u21 {
        return self.buffer[0..self.len];
    }
};

pub fn lowercase(scalar: u21) Lowercase {
    for (tables.lowercase_multi) |entry| {
        if (entry[0] == scalar) return entry[1];
    }
    const single = if (std.sort.binarySearch([2]u21, &tables.lowercase, scalar, byScalar)) |i|
        tables.lowercase[i][1]
    else
        scalar;
    return .{ .buffer = .{ single, 0, 0 }, .len = 1 };
}

fn byScalar(scalar: u21, entry: [2]u21) std.math.Order {
    return std.math.order(scalar, entry[0]);
}

const capital_sigma = 0x03A3;
const small_sigma = 0x03C3;
const small_final_sigma = 0x03C2;

pub fn writeLowercase(
    w: *std.Io.Writer,
    text: []const u8,
) (std.Io.Writer.Error || error{InvalidUtf8})!void {
    var scalars = (try std.unicode.Utf8View.init(text)).iterator();
    var cased_before = false;
    while (scalars.nextCodepoint()) |scalar| {
        if (scalar == capital_sigma) {
            const final = cased_before and !casedNext(scalars);
            try w.printUnicodeCodepoint(if (final) small_final_sigma else small_sigma);
        } else {
            for (lowercase(scalar).slice()) |mapped| try w.printUnicodeCodepoint(mapped);
        }
        if (!bounds.contains(&tables.case_ignorable, scalar)) {
            cased_before = bounds.contains(&tables.cased, scalar);
        }
    }
}

fn casedNext(rest: std.unicode.Utf8Iterator) bool {
    var scalars = rest;
    while (scalars.nextCodepoint()) |scalar| {
        if (!bounds.contains(&tables.case_ignorable, scalar)) {
            return bounds.contains(&tables.cased, scalar);
        }
    }
    return false;
}

const white_space_utf8 = blk: {
    var encodings: [tables.white_space.len][]const u8 = undefined;
    for (&encodings, tables.white_space) |*encoding, scalar| {
        var buffer: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(scalar, &buffer) catch |err|
            @compileError(@errorName(err));
        const bytes = buffer[0..len].*;
        encoding.* = &bytes;
    }
    break :blk encodings;
};

pub fn trimStart(text: []const u8) []const u8 {
    var rest = text;
    next: while (true) {
        for (white_space_utf8) |encoding| {
            if (std.mem.startsWith(u8, rest, encoding)) {
                rest = rest[encoding.len..];
                continue :next;
            }
        }
        return rest;
    }
}

pub fn trimEnd(text: []const u8) []const u8 {
    var rest = text;
    next: while (true) {
        for (white_space_utf8) |encoding| {
            if (std.mem.endsWith(u8, rest, encoding)) {
                rest = rest[0 .. rest.len - encoding.len];
                continue :next;
            }
        }
        return rest;
    }
}

pub fn trim(text: []const u8) []const u8 {
    return trimEnd(trimStart(text));
}

const testing = std.testing;

test {
    _ = bounds;
    _ = grapheme;
    _ = debug;
    _ = word;
    _ = width;
    _ = search;
}

test isWhitespace {
    for (tables.white_space) |scalar| try testing.expect(isWhitespace(scalar));
    for ([_]u21{ 0x180E, 0x200B, 0xFEFF, 'a', 0xD800, 0x1FFFFF }) |scalar| {
        try testing.expect(!isWhitespace(scalar));
    }
}

test isAlphanumeric {
    for ([_]u21{ 'a', 'Z', '7', 0x216B, 0x4E00, 0xAC00 }) |scalar| {
        try testing.expect(isAlphanumeric(scalar));
    }
    for ([_]u21{ '_', ' ', 0x0307, 0xFEFF, 0xD800, 0x110000, 0x1FFFFF }) |scalar| {
        try testing.expect(!isAlphanumeric(scalar));
    }
}

test lowercase {
    const cases = [_]struct { u21, []const u21 }{
        .{ 0x0041, &.{0x0061} },
        .{ 0x0130, &.{ 0x0069, 0x0307 } },
        .{ 0x03A3, &.{0x03C3} },
        .{ 0x1E9E, &.{0x00DF} },
        .{ 0x2126, &.{0x03C9} },
        .{ 0x212A, &.{0x006B} },
        .{ 0x01C4, &.{0x01C6} },
        .{ 0x01C5, &.{0x01C6} },
        .{ 0x1C89, &.{0x1C8A} },
        .{ 0x10400, &.{0x10428} },
        .{ 0x0307, &.{0x0307} },
        .{ 0xD800, &.{0xD800} },
        .{ 0x1FFFFF, &.{0x1FFFFF} },
    };
    for (cases) |case| {
        const result = lowercase(case[0]);
        try testing.expectEqualSlices(u21, case[1], result.slice());
    }
}

fn expectLowercase(expected: []const u8, text: []const u8) !void {
    var buffer: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try writeLowercase(&w, text);
    try testing.expectEqualStrings(expected, w.buffered());
}

test writeLowercase {
    try expectLowercase("\u{3BF}\u{3B4}\u{3BF}\u{3C2}", "\u{39F}\u{394}\u{39F}\u{3A3}");
    try expectLowercase("\u{3C3}", "\u{3A3}");
    try expectLowercase("\u{3C3}\u{3B1}\u{3C2}", "\u{3A3}\u{391}\u{3A3}");
    try expectLowercase("ma\u{3C3}\u{3C2}", "MA\u{3A3}\u{3A3}");
    try expectLowercase("a\u{3C2}.", "A\u{3A3}.");
    try expectLowercase("a\u{3C3}'b", "A\u{3A3}'B");
    try expectLowercase("a\u{3C2}1", "A\u{3A3}1");
    try expectLowercase("1\u{3C3}", "1\u{3A3}");
    try expectLowercase("a\u{301}\u{3C2}", "A\u{301}\u{3A3}");
    try expectLowercase("i\u{307}\u{3C2}", "\u{130}\u{3A3}");
    try expectLowercase("abc xyz", "ABC xyz");
    try expectLowercase("", "");
    try expectLowercase("\u{3C3}\u{345}", "\u{3A3}\u{345}");
    try expectLowercase("a\u{3C2}\u{345}", "A\u{3A3}\u{345}");
}

test "writeLowercase refuses bytes that are not UTF-8 text and writes no byte" {
    var buffer: [16]u8 = undefined;
    const bad = [_][]const u8{
        "A\x80",
        "\xED\xA0\x80",
        "\xC0\x80",
        "\xF4\x90\x80\x80",
        "\xCE\xA3\xE2\x82",
    };
    for (bad) |text| {
        var w: std.Io.Writer = .fixed(&buffer);
        try testing.expectError(error.InvalidUtf8, writeLowercase(&w, text));
        try testing.expectEqual(0, w.end);
    }
}

test "writeLowercase returns the error of the writer" {
    var buffer: [3]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try testing.expectError(error.WriteFailed, writeLowercase(&w, "ABCD"));
}

test trim {
    const cases = [_][4][]const u8{
        .{ "\u{3000} a b\t\u{85}", "a b\t\u{85}", "\u{3000} a b", "a b" },
        .{ "  x ", "x ", "  x", "x" },
        .{ "\u{FEFF} x", "\u{FEFF} x", "\u{FEFF} x", "\u{FEFF} x" },
        .{ "", "", "", "" },
        .{ " \t\r\n", "", "", "" },
        .{ " \x80 ", "\x80 ", " \x80", "\x80" },
        .{ "\xC0\xA0x\xE2\x80", "\xC0\xA0x\xE2\x80", "\xC0\xA0x\xE2\x80", "\xC0\xA0x\xE2\x80" },
        .{ "\xE2\x80\x80\xFF\xE2\x80\x80", "\xFF\xE2\x80\x80", "\xE2\x80\x80\xFF", "\xFF" },
    };
    for (cases) |case| {
        try testing.expectEqualStrings(case[1], trimStart(case[0]));
        try testing.expectEqualStrings(case[2], trimEnd(case[0]));
        try testing.expectEqualStrings(case[3], trim(case[0]));
    }
    const text = "  shared ";
    try testing.expectEqual(text.ptr + 2, trim(text).ptr);
}

test "trim removes each White_Space encoding" {
    for (white_space_utf8) |encoding| {
        var buffer: [9]u8 = undefined;
        const text = try std.mem.print(&buffer, "{s}a{s}", .{ encoding, encoding });
        try testing.expectEqualStrings("a", trim(text));
    }
}

test "unicode lowercase, whitespace, and grapheme services" {
    try testing.expect(isWhitespace(0x3000) and !isAlphanumeric(0x3000));
    var clusters = try graphemes(trim("\u{3000}e\u{301}\u{1F44D}\u{1F3FD} "));
    try testing.expectEqualStrings("e\u{301}", clusters.next().?);
    try testing.expectEqualStrings("\u{1F44D}\u{1F3FD}", clusters.next().?);
    try testing.expectEqual(null, clusters.next());
}

test "check counts of SPEC.md section 9" {
    var counts: struct {
        white_space: usize = 0,
        alphanumeric: usize = 0,
        lowered: usize = 0,
        multi: usize = 0,
    } = .{};
    var ranges: usize = 0;
    var previous_alphanumeric = false;
    var scalar: u21 = 0;
    while (scalar <= 0x10FFFF) : (scalar += 1) {
        if (scalar >= 0xD800 and scalar <= 0xDFFF) continue;
        const alphanumeric = isAlphanumeric(scalar);
        if (alphanumeric and !previous_alphanumeric) ranges += 1;
        previous_alphanumeric = alphanumeric;
        counts.alphanumeric += @intFromBool(alphanumeric);
        counts.white_space += @intFromBool(isWhitespace(scalar));
        const folded = lowercase(scalar);
        counts.lowered += @intFromBool(folded.len > 1 or folded.buffer[0] != scalar);
        counts.multi += @intFromBool(folded.len > 1);
    }
    try testing.expectEqual(25, counts.white_space);
    try testing.expectEqual(149_106, counts.alphanumeric);
    try testing.expectEqual(844, ranges);
    try testing.expectEqual(1_488, counts.lowered);
    try testing.expectEqual(1, counts.multi);
}

test "check counts of SPEC.md section 9 for 5.8 and 5.9" {
    var counts: struct {
        printable: usize = 0,
        extend: usize = 0,
        both: usize = 0,
        cased: usize = 0,
        ignorable: usize = 0,
        cased_ignorable: usize = 0,
    } = .{};
    var scalar: u21 = 0;
    while (scalar <= 0x10FFFF) : (scalar += 1) {
        if (scalar >= 0xD800 and scalar <= 0xDFFF) continue;
        const printable = bounds.contains(&tables.printable, scalar);
        const extend = bounds.contains(&tables.debug_extend, scalar);
        const is_cased = bounds.contains(&tables.cased, scalar);
        const ignorable = bounds.contains(&tables.case_ignorable, scalar);
        counts.printable += @intFromBool(printable);
        counts.extend += @intFromBool(extend);
        counts.both += @intFromBool(printable and extend);
        counts.cased += @intFromBool(is_cased);
        counts.ignorable += @intFromBool(ignorable);
        counts.cased_ignorable += @intFromBool(is_cased and ignorable);
    }
    try testing.expectEqual(159_346, counts.printable);
    try testing.expectEqual(2_230, counts.extend);
    try testing.expectEqual(1_870, counts.both);
    try testing.expectEqual(4_632, counts.cased);
    try testing.expectEqual(2_794, counts.ignorable);
    try testing.expectEqual(268, counts.cased_ignorable);
}
