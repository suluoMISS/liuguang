// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const ascii = std.ascii;
const testing = std.testing;
const cldr = @import("cldr.zig");

pub const pseudo_expanded = "en-XA";
pub const pseudo_rtl = "ar-XB";

pub const TextDirection = enum {
    auto,
    left_to_right,
    right_to_left,

    pub fn resolve(direction: TextDirection, language: ?[]const u8) TextDirection {
        return switch (direction) {
            .auto => if (language) |text| Tag.of(text).defaultDirection() else .left_to_right,
            .left_to_right, .right_to_left => direction,
        };
    }
};

pub const Tag = struct {
    text: []const u8,
    language: []const u8,
    script: ?[]const u8 = null,
    region: ?[]const u8 = null,

    pub fn of(text: []const u8) Tag {
        var pieces = std.mem.splitScalar(u8, text, '-');
        var tag: Tag = .{ .text = text, .language = pieces.first() };
        var next = pieces.next();
        if (next != null and isCanonicalScript(next.?)) {
            tag.script = next;
            next = pieces.next();
        }
        if (next != null and isCanonicalRegion(next.?)) tag.region = next;
        return tag;
    }

    pub fn isPseudoExpanded(tag: Tag) bool {
        return ascii.eqlIgnoreCase(tag.text, pseudo_expanded);
    }

    pub fn isPseudoRtl(tag: Tag) bool {
        return ascii.eqlIgnoreCase(tag.text, pseudo_rtl);
    }

    pub fn defaultDirection(tag: Tag) TextDirection {
        const rtl = if (tag.script) |script|
            cldr.isRtlScript(script)
        else
            cldr.isRtlLanguage(tag.language) and
                if (cldr.likelyScript(tag.language, tag.region)) |script|
                    cldr.isRtlScript(script)
                else
                    true;
        return if (rtl) .right_to_left else .left_to_right;
    }

    pub fn contentDirection(tag: Tag) TextDirection {
        if (tag.script) |script| {
            for ([_][]const u8{ "Zyyy", "Zinh", "Zzzz" }) |neutral| {
                if (std.mem.eql(u8, script, neutral)) return .auto;
            }
        } else if (std.mem.eql(u8, tag.language, "und")) return .auto;
        return tag.defaultDirection();
    }

    pub fn intrinsicFallbacks(tag: Tag) Fallbacks {
        var list: Fallbacks = .{};
        list.add(tag.text);
        if (tag.script) |script| {
            if (tag.region) |region| list.add(prefixThrough(tag.text, region));
            list.add(prefixThrough(tag.text, script));
        }
        list.add(tag.language);
        return list;
    }
};

pub const Fallbacks = struct {
    buffer: [4][]const u8 = undefined,
    len: usize = 0,

    pub fn slice(list: *const Fallbacks) []const []const u8 {
        return list.buffer[0..list.len];
    }

    fn add(list: *Fallbacks, text: []const u8) void {
        for (list.slice()) |item| if (std.mem.eql(u8, item, text)) return;
        list.buffer[list.len] = text;
        list.len += 1;
    }
};

fn prefixThrough(text: []const u8, part: []const u8) []const u8 {
    const end = @intFromPtr(part.ptr) - @intFromPtr(text.ptr) + part.len;
    return text[0..end];
}

fn isCanonicalScript(piece: []const u8) bool {
    return piece.len == 4 and ascii.isUpper(piece[0]) and cldr.all(piece, ascii.isAlphabetic);
}

fn isCanonicalRegion(piece: []const u8) bool {
    return switch (piece.len) {
        2 => ascii.isUpper(piece[0]) and ascii.isUpper(piece[1]),
        3 => ascii.isDigit(piece[0]) and ascii.isDigit(piece[1]) and ascii.isDigit(piece[2]),
        else => false,
    };
}

fn expectParts(
    text: []const u8,
    language: []const u8,
    script: ?[]const u8,
    region: ?[]const u8,
) !void {
    const tag = Tag.of(text);
    try testing.expectEqualStrings(language, tag.language);
    try testing.expectEqualDeep(script, tag.script);
    try testing.expectEqualDeep(region, tag.region);
}

test "Tag.of: SPEC.md 8.2 examples" {
    try expectParts("und", "und", null, null);
    try expectParts("en-US", "en", null, "US");
    try expectParts("zh-Hant-TW", "zh", "Hant", "TW");
    try expectParts("es-419", "es", null, "419");
    try expectParts("sl-IT-1994-rozaj", "sl", null, "IT");
    try expectParts("de-1996", "de", null, null);
    try expectParts("en-Abcd", "en", "Abcd", null);
    try expectParts("en-Latn-abcd", "en", "Latn", null);
}

test "pseudo locales" {
    try testing.expect(Tag.of("en-XA").isPseudoExpanded());
    try testing.expect(!Tag.of("en-XA").isPseudoRtl());
    try testing.expect(Tag.of("ar-XB").isPseudoRtl());
    try testing.expect(!Tag.of("en-US").isPseudoExpanded());
}

test "directions: SPEC.md 9.2 examples" {
    const cases = [_]struct { []const u8, TextDirection, TextDirection }{
        .{ "ar", .right_to_left, .right_to_left },
        .{ "pa", .left_to_right, .left_to_right },
        .{ "pa-PK", .right_to_left, .right_to_left },
        .{ "az-Arab", .right_to_left, .right_to_left },
        .{ "en-Hebr", .right_to_left, .right_to_left },
        .{ "und", .left_to_right, .auto },
        .{ "und-Arab", .right_to_left, .right_to_left },
        .{ "ar-Zyyy", .left_to_right, .auto },
        .{ "ar-XB", .right_to_left, .right_to_left },
    };
    for (cases) |case| {
        const tag = Tag.of(case[0]);
        try testing.expectEqual(case[1], tag.defaultDirection());
        try testing.expectEqual(case[2], tag.contentDirection());
    }
}

test "TextDirection.resolve" {
    try testing.expectEqual(.left_to_right, TextDirection.auto.resolve(null));
    try testing.expectEqual(.right_to_left, TextDirection.auto.resolve("he"));
    try testing.expectEqual(.left_to_right, TextDirection.left_to_right.resolve("he"));
    try testing.expectEqual(.right_to_left, TextDirection.right_to_left.resolve("en"));
}

fn expectFallbacks(text: []const u8, expected: []const []const u8) !void {
    const list = Tag.of(text).intrinsicFallbacks();
    try testing.expectEqual(expected.len, list.len);
    for (expected, list.slice()) |want, got| try testing.expectEqualStrings(want, got);
}

test "intrinsicFallbacks: SPEC.md 10.2 examples" {
    try expectFallbacks("en-US", &.{ "en-US", "en" });
    try expectFallbacks(
        "zh-Hant-TW-abcde",
        &.{ "zh-Hant-TW-abcde", "zh-Hant-TW", "zh-Hant", "zh" },
    );
    try expectFallbacks("zh-Hant-TW", &.{ "zh-Hant-TW", "zh-Hant", "zh" });
    try expectFallbacks("und", &.{"und"});
    try expectFallbacks("de-1996", &.{ "de-1996", "de" });
}
