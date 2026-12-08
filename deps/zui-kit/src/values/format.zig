// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT

const std = @import("std");

const Allocator = std.mem.Allocator;

pub const ByteStyle = enum { compact, detailed };

pub fn duration(arena: Allocator, ms: u64) Allocator.Error![]const u8 {
    const seconds = ms / std.time.ms_per_s;
    const hours = seconds / std.time.s_per_hour;
    const minutes = seconds / 60;
    const long = "{d}:{d:0>2}:{d:0>2}";
    if (hours != 0) return arena.print(long, .{ hours, minutes % 60, seconds % 60 });
    return arena.print("{d}:{d:0>2}", .{ minutes, seconds % 60 });
}

pub fn middleEllipsis(
    arena: Allocator,
    text: []const u8,
    max_len: usize,
    head_len: usize,
    tail_len: usize,
) Allocator.Error![]const u8 {
    if (text.len <= max_len) return text;
    var left = @min(head_len, text.len);
    if (left < text.len) while (left > 0 and text[left] & 0xC0 == 0x80) {
        left -= 1;
    };
    var right = text.len - @min(tail_len, text.len);
    while (right < text.len and text[right] & 0xC0 == 0x80) right += 1;
    if (left >= right) return text;
    return arena.print("{s}…{s}", .{ text[0..left], text[right..] });
}

pub fn bytes(arena: Allocator, count: u64, style: ByteStyle) Allocator.Error![]const u8 {
    const val: f64 = @floatFromInt(count);
    switch (style) {
        .compact => {
            const units = [_]struct { f64, f64, []const u8 }{
                .{ 1 << 40, 1 << 40, "{d:.2} TB" },
                .{ 1 << 30, 1 << 30, "{d:.1} GB" },
                .{ 100 << 20, 1 << 20, "{d:.0} MB" },
                .{ 1 << 20, 1 << 20, "{d:.1} MB" },
                .{ 1024, 1024, "{d:.0} KB" },
            };
            inline for (units) |u| if (val >= u[0]) return arena.print(u[2], .{val / u[1]});
            return arena.print("{d} B", .{count});
        },
        .detailed => {
            if (count >= 1 << 30) return arena.print("{d:.2} GB", .{val / @as(f64, 1 << 30)});
            if (count >= 1 << 20) return arena.print("{d:.1} MB", .{val / @as(f64, 1 << 20)});
            if (count >= 1024) return arena.print("{d} KB", .{count / 1024});
            return arena.print("{d} B", .{count});
        },
    }
}

test "duration formats minutes and hours with zero padding" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try testing.expectEqualStrings("0:00", try duration(a, 0));
    try testing.expectEqualStrings("0:05", try duration(a, 5_900));
    try testing.expectEqualStrings("3:45", try duration(a, 225_000));
    try testing.expectEqualStrings("1:02:03", try duration(a, 3_723_000));
}

test "middleEllipsis borrows short text and respects UTF-8 boundaries" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const short = "/music/short.flac";
    const kept = try middleEllipsis(a, short, 72, 32, 36);
    try testing.expectEqual(short.ptr, kept.ptr);
    const ascii = "/a/very/long/path/that/exceeds/the/maximum/length/limit/track.flac";
    try testing.expectEqualStrings(
        "/a/very/lo…track.flac",
        try middleEllipsis(a, ascii, 30, 10, 10),
    );
    const utf8 = "音楽音楽音楽音楽音楽音楽";
    const cut = try middleEllipsis(a, utf8, 12, 4, 4);
    try testing.expect(std.unicode.utf8ValidateSlice(cut));
    try testing.expectEqualStrings("音…楽", cut);
}

test "bytes supports compact and detailed rounding styles" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try testing.expectEqualStrings("0 B", try bytes(a, 0, .compact));
    try testing.expectEqualStrings("512 B", try bytes(a, 512, .compact));
    try testing.expectEqualStrings("1 KB", try bytes(a, 1024, .compact));
    try testing.expectEqualStrings("2 KB", try bytes(a, 1536, .compact));
    try testing.expectEqualStrings("1.5 MB", try bytes(a, 1536 * 1024, .compact));
    try testing.expectEqualStrings("250 MB", try bytes(a, 250 * 1024 * 1024, .compact));
    try testing.expectEqualStrings("2.5 GB", try bytes(a, 2560 * 1024 * 1024, .compact));
    try testing.expectEqualStrings("2.00 TB", try bytes(a, 2 * (@as(u64, 1) << 40), .compact));
    try testing.expectEqualStrings("0 B", try bytes(a, 0, .detailed));
    try testing.expectEqualStrings("1 KB", try bytes(a, 1536, .detailed));
    try testing.expectEqualStrings("1.5 MB", try bytes(a, 1536 * 1024, .detailed));
    try testing.expectEqualStrings("250.0 MB", try bytes(a, 250 * 1024 * 1024, .detailed));
    try testing.expectEqualStrings("2.00 GB", try bytes(a, 2 * 1024 * 1024 * 1024, .detailed));
}
