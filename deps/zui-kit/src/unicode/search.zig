// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT

const std = @import("std");
const unicode = @import("unicode.zig");

const Allocator = std.mem.Allocator;

pub fn lower(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    var out: std.Io.Writer.Allocating = try .initCapacity(arena, text.len);
    unicode.writeLowercase(&out.writer, text) catch |err| switch (err) {
        error.WriteFailed => return error.OutOfMemory,
        error.InvalidUtf8 => return text,
    };
    return out.written();
}

pub const Words = struct {
    rest: []const u8,

    pub fn next(words: *Words) ?[]const u8 {
        words.rest = unicode.trimStart(words.rest);
        if (words.rest.len == 0) return null;
        var index: usize = 0;
        while (index < words.rest.len) {
            const size = std.unicode.utf8ByteSequenceLength(words.rest[index]) catch 1;
            const end = @min(index + size, words.rest.len);
            const scalar = std.unicode.utf8Decode(words.rest[index..end]) catch 0xFFFD;
            if (unicode.isWhitespace(scalar)) break;
            index = end;
        }
        defer words.rest = words.rest[index..];
        return words.rest[0..index];
    }
};

pub fn allWords(query: []const u8, text: []const u8) bool {
    var words: Words = .{ .rest = query };
    while (words.next()) |word| {
        if (std.mem.indexOf(u8, text, word) == null) return false;
    }
    return true;
}

test "lowercase and words" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectEqualStrings("äbc straße", try lower(arena, "ÄBC Straße"));
    try std.testing.expectEqualStrings("A\x80", try lower(arena, "A\x80"));
    try std.testing.expect(allWords("", "anything"));
    try std.testing.expect(allWords("  lib  pla ", "library playlists"));
    try std.testing.expect(allWords("\u{3000}lib\u{3000}pla", "library playlists"));
    try std.testing.expect(!allWords("lib x", "library"));
}
