// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT

const std = @import("std");
const tables = @import("tables.zig");
const Class = @import("class.zig").Class;
const bounds = @import("bounds.zig");

pub fn classOf(scalar: u21) Class {
    const run = std.sort.partitionPoint(u21, &tables.class_starts, scalar, bounds.boundAtOrBefore);
    return tables.class_values[run - 1];
}

pub const Graphemes = struct {
    it: std.unicode.Utf8Iterator,

    pub fn next(self: *Graphemes) ?[]const u8 {
        const start = self.it.i;
        var state: State = .init(classOf(self.it.nextCodepoint() orelse return null));
        var end = self.it.i;
        while (self.it.nextCodepoint()) |scalar| : (end = self.it.i) {
            const class = classOf(scalar);
            if (!state.joins(class)) break;
            state = state.then(class);
        }
        self.it.i = end;
        return self.it.bytes[start..end];
    }
};

pub fn graphemes(text: []const u8) error{InvalidUtf8}!Graphemes {
    if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidUtf8;
    return .{ .it = .{ .bytes = text, .i = 0 } };
}

const State = struct {
    prev: Class,
    ri_odd: bool = false,
    emoji: enum { none, pictographic, zwj } = .none,
    conjunct: enum { none, consonant, linked } = .none,

    fn init(class: Class) State {
        return (State{ .prev = class }).then(class);
    }

    fn then(self: State, class: Class) State {
        return .{
            .prev = class,
            .ri_odd = class == .regional_indicator and !self.ri_odd,
            .emoji = switch (class) {
                .pictographic => .pictographic,
                .extend, .extend_incb, .linker => if (self.emoji == .pictographic)
                    .pictographic
                else
                    .none,
                .zwj => if (self.emoji == .pictographic) .zwj else .none,
                else => .none,
            },
            .conjunct = switch (class) {
                .consonant => .consonant,
                .linker => if (self.conjunct == .none) .none else .linked,
                .extend_incb, .zwj => self.conjunct,
                else => .none,
            },
        };
    }

    fn joins(self: State, class: Class) bool {
        switch (self.prev) {
            .cr => return class == .lf, // GB3, GB4
            .control, .lf => return false, // GB4
            else => {},
        }
        return switch (class) {
            .control, .cr, .lf => false, // GB5
            .extend, .extend_incb, .linker, .zwj, .spacing_mark => true, // GB9, GB9a
            else => self.prev == .prepend or switch (class) { // GB9b
                .l, .lv, .lvt => self.prev == .l, // GB6
                .v => switch (self.prev) { // GB6, GB7
                    .l, .lv, .v => true,
                    else => false,
                },
                .t => switch (self.prev) { // GB7, GB8
                    .lv, .v, .lvt, .t => true,
                    else => false,
                },
                .consonant => self.conjunct == .linked, // GB9c
                .pictographic => self.emoji == .zwj, // GB11
                .regional_indicator => self.ri_odd, // GB12, GB13
                else => false, // GB999
            },
        };
    }
};

const testing = std.testing;

fn expectEnds(scalars: []const u21, expected: []const usize) !void {
    var text: [64]u8 = undefined;
    var len: usize = 0;
    for (scalars) |scalar| len += try std.unicode.utf8Encode(scalar, text[len..]);
    var clusters = try graphemes(text[0..len]);
    var end: usize = 0;
    for (expected) |expected_end| {
        const cluster = clusters.next() orelse return error.TestExpectedCluster;
        try testing.expectEqual(text[end..].ptr, cluster.ptr);
        end += cluster.len;
        try testing.expectEqual(expected_end, end);
    }
    try testing.expectEqual(null, clusters.next());
    try testing.expectEqual(null, clusters.next());
}

test "graphemes: examples of SPEC.md 5.6" {
    try expectEnds(&.{}, &.{});
    try expectEnds(
        &.{ 0x0065, 0x0301, 0x1F469, 0x200D, 0x1F680, 0x0020, 0x0061 },
        &.{ 3, 14, 15, 16 },
    );
    try expectEnds(&.{ 0x0061, 0x000D, 0x000A, 0x0062 }, &.{ 1, 3, 4 });
    try expectEnds(&.{ 0x000D, 0x000D, 0x000A, 0x000A }, &.{ 1, 3, 4 });
    try expectEnds(&.{ 0x1F1EF, 0x1F1F5, 0x1F1FA, 0x1F1F8, 0x1F1E9 }, &.{ 8, 16, 20 });
    try expectEnds(&.{ 0x1100, 0x1161, 0x11A8, 0xAC00 }, &.{ 9, 12 });
    try expectEnds(&.{ 0x0915, 0x094D, 0x0937, 0x093F }, &.{12});
    try expectEnds(&.{ 0x0915, 0x094D, 0x200D, 0x0937 }, &.{12});
    try expectEnds(&.{ 0x0600, 0x0061 }, &.{3});
    try expectEnds(&.{ 0x0061, 0x0903 }, &.{4});
    try expectEnds(&.{ 0x1F44D, 0x1F3FD }, &.{8});
    try expectEnds(&.{ 0x0061, 0x200D, 0x1F680 }, &.{ 4, 8 });
    try expectEnds(&.{ 0x0009, 0x0301 }, &.{ 1, 3 });
    try expectEnds(&.{ 0x1F468, 0x200D, 0x1F469, 0x200D, 0x1F467 }, &.{18});
    try expectEnds(&.{ 0x65E5, 0x672C, 0x8A9E }, &.{ 3, 6, 9 });
    try expectEnds(&.{ 0x1F3F3, 0xFE0F, 0x200D, 0x1F308 }, &.{14});
}

test "graphemes: bytes that are not UTF-8 text" {
    const inputs = [_][]const u8{
        "\xC0\x80",
        "\xED\xA0\x80",
        "\xF4\x90\x80\x80",
        "\x80",
        "\xE2\x82",
        "\xFF",
        "a\x80b",
        "\xF0\x9F\x98",
    };
    for (inputs) |input| try testing.expectError(error.InvalidUtf8, graphemes(input));
}

test "classOf: class counts of SPEC.md section 9" {
    var counts: std.EnumArray(Class, usize) = .initFill(0);
    var scalar: u21 = 0;
    while (scalar <= 0x10FFFF) : (scalar += 1) {
        if (scalar < 0xD800 or scalar > 0xDFFF) counts.getPtr(classOf(scalar)).* += 1;
    }
    const expected: std.EnumArray(Class, usize) = .init(.{
        .other = 1_090_204,
        .control = 3_893,
        .cr = 1,
        .lf = 1,
        .prepend = 27,
        .spacing_mark = 381,
        .l = 125,
        .v = 100,
        .t = 137,
        .lv = 399,
        .lvt = 10_773,
        .regional_indicator = 26,
        .extend = 1,
        .extend_incb = 2_216,
        .linker = 20,
        .zwj = 1,
        .consonant = 911,
        .pictographic = 2_848,
    });
    try testing.expectEqual(expected.values, counts.values);
    const representatives = [_]struct { u21, Class }{
        .{ 0x0000, .control }, .{ 0x000A, .lf },           .{ 0x000D, .cr },
        .{ 0x0020, .other },   .{ 0x00A9, .pictographic }, .{ 0x0300, .extend_incb },
        .{ 0x0600, .prepend }, .{ 0x0903, .spacing_mark }, .{ 0x0915, .consonant },
        .{ 0x094D, .linker },  .{ 0x1100, .l },            .{ 0x1160, .v },
        .{ 0x11A8, .t },       .{ 0x200C, .extend },       .{ 0x200D, .zwj },
        .{ 0xAC00, .lv },      .{ 0xAC01, .lvt },          .{ 0x1F1E6, .regional_indicator },
    };
    for (representatives) |entry| try testing.expectEqual(entry[1], classOf(entry[0]));
}
