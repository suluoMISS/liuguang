// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT

const std = @import("std");
const tables = @import("tables.zig");
const Word = @import("class.zig").Word;
const grapheme = @import("grapheme.zig");
const bounds = @import("bounds.zig");
const isAlphanumeric = @import("unicode.zig").isAlphanumeric;

fn wordOf(scalar: u21) Word {
    const run = std.sort.partitionPoint(u21, &tables.word_starts, scalar, bounds.boundAtOrBefore);
    return tables.word_values[run - 1];
}

fn isIgnorable(word: Word) bool {
    return word == .extend or word == .format or word == .zwj;
}

const State = enum {
    space,
    letter,
    hebrew,
    numeric,
    katakana,
    extend_num_let,
    ri_half,
    ri_full,
    quote,
    need_letter,
    need_hebrew,
    need_numeric,
    zwj,
    emoji,
    tail,

    fn first(word: Word) ?State {
        return switch (word) {
            .aletter => .letter, .hebrew_letter => .hebrew, .numeric => .numeric,
            .katakana => .katakana, .extend_num_let => .extend_num_let,
            .regional_indicator => .ri_half, .zwj => .zwj, .wseg_space => .space,
            else => null,
        };
    }

    fn then(state: State, word: Word, skipped: bool) ?State {
        return switch (state) {
            .space => if (word == .wseg_space and !skipped) .space else null,
            .zwj, .emoji, .ri_full, .tail => null,
            .letter, .hebrew => switch (word) {
                .aletter => .letter, .hebrew_letter => .hebrew, .numeric => .numeric,
                .extend_num_let => .extend_num_let,
                .double_quote => if (state == .hebrew) .need_hebrew else null,
                .single_quote => if (state == .hebrew) .quote else .need_letter,
                .mid_letter, .mid_num_let => .need_letter,
                else => null,
            },
            .numeric => switch (word) {
                .numeric => .numeric, .aletter => .letter, .hebrew_letter => .hebrew,
                .extend_num_let => .extend_num_let,
                .mid_num, .mid_num_let, .single_quote => .need_numeric,
                else => null,
            },
            .katakana => switch (word) {
                .katakana => .katakana, .extend_num_let => .extend_num_let, else => null,
            },
            .extend_num_let => switch (word) {
                .extend_num_let => .extend_num_let, .aletter => .letter,
                .hebrew_letter => .hebrew, .numeric => .numeric, .katakana => .katakana,
                else => null,
            },
            .ri_half => if (word == .regional_indicator) .ri_full else null,
            .quote, .need_letter => switch (word) {
                .aletter => .letter, .hebrew_letter => .hebrew, else => null,
            },
            .need_hebrew => if (word == .hebrew_letter) .hebrew else null,
            .need_numeric => if (word == .numeric) .numeric else null,
        };
    }

    fn needs(state: State) bool {
        return state == .need_letter or state == .need_hebrew or state == .need_numeric;
    }
};

pub const WordBounds = struct {
    it: std.unicode.Utf8Iterator,

    pub fn next(self: *WordBounds) ?[]const u8 {
        const start = self.it.i;
        const first = self.it.nextCodepoint() orelse return null;
        const first_word = wordOf(first);
        var state = State.first(first_word) orelse switch (first_word) {
            .cr => {
                if (std.mem.startsWith(u8, self.it.bytes[self.it.i..], "\n")) self.it.i += 1;
                return self.it.bytes[start..self.it.i];
            },
            .lf, .newline => return self.it.bytes[start..self.it.i],
            else => if (self.peekIgnorable())
                State.tail
            else
                return self.it.bytes[start..self.it.i],
        };
        var prev_zwj = first_word == .zwj;
        var skipped = false;
        var mark: usize = start;
        var before = self.it.i;
        while (self.it.nextCodepoint()) |scalar| : (before = self.it.i) {
            const word = wordOf(scalar);
            const after_zwj = prev_zwj;
            prev_zwj = word == .zwj;
            if (isIgnorable(word)) {
                skipped = true;
                continue;
            }
            if (after_zwj and grapheme.classOf(scalar) == .pictographic) {
                state = .emoji;
                continue;
            }
            const next_state = state.then(word, skipped) orelse {
                self.it.i = if (state.needs()) mark else before;
                return self.it.bytes[start..self.it.i];
            };
            if (next_state.needs()) mark = before;
            state = next_state;
        }
        if (state.needs()) self.it.i = mark;
        return self.it.bytes[start..self.it.i];
    }

    pub fn nextWord(self: *WordBounds) ?[]const u8 {
        while (self.next()) |segment| {
            var it: std.unicode.Utf8Iterator = .{ .bytes = segment, .i = 0 };
            while (it.nextCodepoint()) |scalar| {
                if (isAlphanumeric(scalar)) return segment;
            }
        }
        return null;
    }

    fn peekIgnorable(self: *WordBounds) bool {
        var it = self.it;
        const scalar = it.nextCodepoint() orelse return false;
        return isIgnorable(wordOf(scalar));
    }
};

pub fn wordBounds(text: []const u8) error{InvalidUtf8}!WordBounds {
    return .{ .it = (try grapheme.graphemes(text)).it };
}

const testing = std.testing;

fn expectEnds(text: []const u8, ends: []const usize) !void {
    var it = try wordBounds(text);
    for (ends) |end| {
        const segment = it.next() orelse return error.TestExpectedSegment;
        try testing.expectEqual(end, segment.ptr - text.ptr + segment.len);
    }
    try testing.expectEqual(null, it.next());
}

fn expectWords(text: []const u8, words: []const []const u8) !void {
    var it = try wordBounds(text);
    for (words) |word| {
        try testing.expectEqualStrings(word, it.nextWord() orelse return error.TestExpectedWord);
    }
    try testing.expectEqual(null, it.nextWord());
}

test "WordBounds.next: examples of SPEC.md 5.10" {
    try expectEnds("", &.{});
    try expectEnds("Hello, world!", &.{ 5, 6, 7, 12, 13 });
    try expectEnds("don't stop", &.{ 5, 6, 10 });
    try expectEnds("3.14 1,000", &.{ 4, 5, 10 });
    try expectEnds("e.g.", &.{ 3, 4 });
    try expectEnds("a\r\nb", &.{ 1, 3, 4 });
    try expectEnds("a\"b", &.{ 1, 2, 3 });
    try expectEnds("a\u{200D}\u{2139}b", &.{ 7, 8 });
    try expectEnds("a.\u{200D}\u{1F600}", &.{9});
    try expectEnds(" \u{301} ", &.{ 3, 4 });
}

test "WordBounds.nextWord: examples of SPEC.md 5.10" {
    try expectWords("Hello, world!", &.{ "Hello", "world" });
    try expectWords("3.14 1,000", &.{ "3.14", "1,000" });
    try expectWords("  \t", &.{});
}

test "wordBounds: invalid UTF-8" {
    try testing.expectError(error.InvalidUtf8, wordBounds("a\xFFb"));
}
