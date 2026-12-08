// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const cldr = @import("cldr.zig");
const tag_zig = @import("tag.zig");
const Tag = tag_zig.Tag;
const TextDirection = tag_zig.TextDirection;
const und = "und";

pub const Context = struct {
    ui_locale: []const u8,
    fallback_locales: []const []const u8,
    content_languages: []const []const u8,
    sort_locale: []const u8,
    text_direction: TextDirection,
    numbering_system: ?[]const u8,
    generation: u64,

    pub fn init(arena: Allocator, ui_locale: []const u8, generation: u64) Allocator.Error!Context {
        return .{
            .ui_locale = ui_locale,
            .fallback_locales = &.{},
            .content_languages = try arena.dupe([]const u8, &.{ui_locale}),
            .sort_locale = ui_locale,
            .text_direction = .auto,
            .numbering_system = null,
            .generation = generation,
        };
    }

    pub fn withFallbackLocales(
        context: Context,
        arena: Allocator,
        locales: []const []const u8,
    ) Allocator.Error!Context {
        var list: List = try .init(arena, locales.len);
        for (locales) |locale| {
            if (!std.mem.eql(u8, locale, context.ui_locale)) list.addUnique(locale);
        }
        var result = context;
        result.fallback_locales = list.items();
        return result;
    }

    pub fn withContentLanguages(
        context: Context,
        arena: Allocator,
        languages: []const []const u8,
    ) Allocator.Error!Context {
        var list: List = try .init(arena, @max(languages.len, 1));
        for (languages) |language| list.addUnique(language);
        if (list.len == 0) list.addUnique(und);
        var result = context;
        result.content_languages = list.items();
        return result;
    }

    pub fn catalogFallbacks(
        context: Context,
        arena: Allocator,
        source: []const u8,
    ) Allocator.Error![]const []const u8 {
        var list: List = try .init(arena, 1 + 4 * (context.fallback_locales.len + 3));
        const ui = Tag.of(context.ui_locale);
        list.addUnique(ui.text);
        if (ui.script == null and !ui.isPseudoExpanded() and !ui.isPseudoRtl()) {
            if (cldr.likelyScript(ui.language, ui.region)) |script| {
                const rest = ui.text[ui.language.len..];
                const inferred =
                    try std.mem.concat(arena, u8, &.{ ui.language, "-", script, rest });
                list.addAll(Tag.of(inferred));
            }
        }
        list.addAll(ui);
        for (context.fallback_locales) |locale| list.addAll(Tag.of(locale));
        list.addAll(Tag.of(source));
        return list.items();
    }

    pub fn resolvedDirection(context: Context, language: ?[]const u8) TextDirection {
        return context.text_direction.resolve(language orelse context.ui_locale);
    }

    pub fn systemCandidates(
        arena: Allocator,
        environ: *const std.process.Environ.Map,
    ) Allocator.Error![]const []const u8 {
        const language = utf8Value(environ, "LANGUAGE");
        var list: List = try .init(
            arena,
            3 + if (language) |value| std.mem.countScalar(u8, value, ':') + 1 else 0,
        );
        for ([_][]const u8{ "LC_ALL", "LC_MESSAGES", "LANG" }) |key| {
            if (utf8Value(environ, key)) |value| try addSystemCandidate(arena, &list, value);
        }
        if (language) |value| {
            var pieces = std.mem.splitScalar(u8, value, ':');
            while (pieces.next()) |piece| try addSystemCandidate(arena, &list, piece);
        }
        if (list.len == 0) list.addUnique(und);
        return list.items();
    }
};

const List = struct {
    buffer: [][]const u8,
    len: usize = 0,

    fn init(arena: Allocator, capacity: usize) Allocator.Error!List {
        return .{ .buffer = try arena.alloc([]const u8, capacity) };
    }

    fn items(list: List) []const []const u8 {
        return list.buffer[0..list.len];
    }

    fn addUnique(list: *List, text: []const u8) void {
        for (list.items()) |item| if (std.mem.eql(u8, item, text)) return;
        list.buffer[list.len] = text;
        list.len += 1;
    }

    fn addAll(list: *List, tag: Tag) void {
        const fallbacks = tag.intrinsicFallbacks();
        for (fallbacks.slice()) |text| list.addUnique(text);
    }
};

fn utf8Value(environ: *const std.process.Environ.Map, key: []const u8) ?[]const u8 {
    const value = environ.get(key) orelse return null;
    return if (std.unicode.utf8ValidateSlice(value)) value else null;
}

fn addSystemCandidate(arena: Allocator, list: *List, raw: []const u8) Allocator.Error!void {
    var codepoints = std.unicode.Utf8View.initUnchecked(raw).iterator();
    var start: ?usize = null;
    var end: usize = 0;
    while (true) {
        const at = codepoints.i;
        const codepoint = codepoints.nextCodepoint() orelse break;
        switch (codepoint) {
            0x09...0x0D,
            0x20,
            0x85,
            0xA0,
            0x1680,
            0x2000...0x200A,
            0x2028,
            0x2029,
            0x202F,
            0x205F,
            0x3000,
            => continue,
            else => {},
        }
        if (start == null) start = at;
        end = codepoints.i;
    }
    const text = raw[(start orelse return)..end];
    const base = text[0 .. std.mem.findAny(u8, text, ".@") orelse text.len];
    if (std.ascii.eqlIgnoreCase(base, "C") or std.ascii.eqlIgnoreCase(base, "POSIX"))
        return list.addUnique(und);
    if (std.mem.findScalar(u8, base, '_') == null) return list.addUnique(base);
    const candidate = try arena.dupe(u8, base);
    std.mem.replaceScalar(u8, candidate, '_', '-');
    list.addUnique(candidate);
}

fn expectTexts(expected: []const []const u8, actual: []const []const u8) !void {
    try testing.expectEqual(expected.len, actual.len);
    for (expected, actual) |want, got| try testing.expectEqualStrings(want, got);
}

test "catalogFallbacks: SPEC.md 10.4 examples" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cases = [_]struct { []const u8, []const []const u8 }{
        .{ "zh-TW", &.{ "zh-TW", "zh-Hant-TW", "zh-Hant", "zh", "en-US", "en" } },
        .{ "zh", &.{ "zh", "zh-Hans", "en-US", "en" } },
        .{ "de-DE", &.{ "de-DE", "de", "en-US", "en" } },
        .{ "en-XA", &.{ "en-XA", "en", "en-US" } },
        .{ "sr-ME", &.{ "sr-ME", "sr-Latn-ME", "sr-Latn", "sr", "en-US", "en" } },
    };
    for (cases) |case| {
        const context: Context = try .init(arena, case[0], 0);
        try expectTexts(case[1], try context.catalogFallbacks(arena, "en-US"));
    }
}

test "catalogFallbacks: fallback locales come before the source locale" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const base: Context = try .init(arena, "fr-CA", 7);
    const context = try base.withFallbackLocales(arena, &.{ "zh-Hant-HK", "fr-CA", "fr" });
    try expectTexts(&.{ "zh-Hant-HK", "fr" }, context.fallback_locales);
    try expectTexts(
        &.{ "fr-CA", "fr", "zh-Hant-HK", "zh-Hant", "zh", "en-US", "en" },
        try context.catalogFallbacks(arena, "en-US"),
    );
}

test "Context.init, content languages and resolved direction" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const context: Context = try .init(arena, "he-IL", 3);
    try testing.expectEqualStrings("he-IL", context.sort_locale);
    try expectTexts(&.{"he-IL"}, context.content_languages);
    try testing.expectEqual(3, context.generation);
    try testing.expectEqual(.right_to_left, context.resolvedDirection(null));
    try testing.expectEqual(.left_to_right, context.resolvedDirection("en"));

    try expectTexts(&.{"und"}, (try context.withContentLanguages(arena, &.{})).content_languages);
    try expectTexts(
        &.{ "en", "de" },
        (try context.withContentLanguages(arena, &.{ "en", "de", "en" })).content_languages,
    );

    var fixed = context;
    fixed.text_direction = .left_to_right;
    try testing.expectEqual(.left_to_right, fixed.resolvedDirection(null));
}

test "Context: no leak on allocation failure" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(gpa: Allocator) !void {
            var arena_state: std.heap.ArenaAllocator = .init(gpa);
            defer arena_state.deinit();
            const arena = arena_state.allocator();
            const context =
                try (try Context.init(arena, "zh-TW", 1)).withFallbackLocales(arena, &.{"ja"});
            _ = try context.catalogFallbacks(arena, "en-US");
        }
    }.run, .{});
}

fn expectSystem(expected: []const []const u8, variables: []const [2][]const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var environ: std.process.Environ.Map = .init(arena);
    for (variables) |variable| try environ.put(variable[0], variable[1]);
    try expectTexts(expected, try Context.systemCandidates(arena, &environ));
}

test "systemCandidates: SPEC.md 10.6 examples" {
    try expectSystem(&.{"en-US"}, &.{.{ "LANG", "en_US.UTF-8" }});
    try expectSystem(&.{ "und", "de-DE" }, &.{ .{ "LC_ALL", "C" }, .{ "LANG", "de_DE.UTF-8" } });
    try expectSystem(
        &.{ "sr-RS", "en" },
        &.{ .{ "LANG", "sr_RS@latin" }, .{ "LANGUAGE", "sr_RS:en" } },
    );
    try expectSystem(
        &.{ "fr-FR", "de" },
        &.{ .{ "LANG", " fr_FR " }, .{ "LANGUAGE", ":fr_FR::de" } },
    );
    try expectSystem(&.{"und"}, &.{.{ "LC_MESSAGES", "posix.UTF-8" }});
    try expectSystem(&.{""}, &.{.{ "LANG", ".UTF-8" }});
    try expectSystem(&.{"und"}, &.{});
    try expectSystem(&.{"und"}, &.{ .{ "LANG", "" }, .{ "LANGUAGE", "\u{3000}:\t" } });
    try expectSystem(&.{"und"}, &.{.{ "LANG", "\xffen" }});
    try expectSystem(
        &.{ "ja-JP", "en-US:x" },
        &.{ .{ "LC_ALL", "\u{a0}ja_JP\u{2028}" }, .{ "LANG", "en_US:x" } },
    );
}
