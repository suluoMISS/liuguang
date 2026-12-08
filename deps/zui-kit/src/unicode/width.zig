// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

pub const Step = struct { cp: u21, len: usize };

pub fn nextScalar(bytes: []const u8) Step {
    if (bytes.len == 0) return .{ .cp = 0, .len = 0 };
    if (bytes[0] < 0x80) return .{ .cp = bytes[0], .len = 1 };
    const n = std.unicode.utf8ByteSequenceLength(bytes[0]) catch return .{ .cp = 0xfffd, .len = 1 };
    if (bytes.len < n) return .{ .cp = 0xfffd, .len = 1 };
    const cp = std.unicode.utf8Decode(bytes[0..n]) catch return .{ .cp = 0xfffd, .len = 1 };
    return .{ .cp = cp, .len = n };
}

pub fn scalarWidth(r: u21) u16 {
    return switch (r) {
        0,
        0x0300...0x036f,
        0x1ab0...0x1aff,
        0x1dc0...0x1dff,
        0x200b...0x200f,
        0x20d0...0x20ff,
        0xfe00...0xfe0f,
        0xfe20...0xfe2f,
        0xe0100...0xe01ef,
        => 0,
        0x1100...0x115f,
        0x2e80...0xa4cf,
        0xac00...0xd7a3,
        0xf900...0xfaff,
        0xfe30...0xfe6f,
        0xff00...0xff60,
        0xffe0...0xffe6,
        0x1f300...0x1faff,
        0x20000...0x3fffd,
        => 2,
        else => 1,
    };
}

pub fn displayWidth(bytes: []const u8) u16 {
    var total: u16 = 0;
    var i: usize = 0;
    while (i < bytes.len) {
        const step = nextScalar(bytes[i..]);
        i += step.len;
        if (step.cp >= 32 and step.cp != 127) total +|= scalarWidth(step.cp);
    }
    return total;
}

const testing = std.testing;

test "scalarWidth classifies zero, narrow, and wide scalars" {
    try testing.expectEqual(@as(u16, 0), scalarWidth(0));
    try testing.expectEqual(@as(u16, 0), scalarWidth(0x0301));
    try testing.expectEqual(@as(u16, 0), scalarWidth(0x1ab0));
    try testing.expectEqual(@as(u16, 0), scalarWidth(0x1dc0));
    try testing.expectEqual(@as(u16, 0), scalarWidth(0x200b));
    try testing.expectEqual(@as(u16, 0), scalarWidth(0x20d0));
    try testing.expectEqual(@as(u16, 0), scalarWidth(0xfe0f));
    try testing.expectEqual(@as(u16, 0), scalarWidth(0xfe20));
    try testing.expectEqual(@as(u16, 0), scalarWidth(0xe0100));
    try testing.expectEqual(@as(u16, 1), scalarWidth('A'));
    try testing.expectEqual(@as(u16, 1), scalarWidth(0x00e9));
    try testing.expectEqual(@as(u16, 1), scalarWidth(0xfffd));
    try testing.expectEqual(@as(u16, 2), scalarWidth(0x1100));
    try testing.expectEqual(@as(u16, 2), scalarWidth(0x4e2d));
    try testing.expectEqual(@as(u16, 2), scalarWidth(0xac00));
    try testing.expectEqual(@as(u16, 2), scalarWidth(0xff21));
    try testing.expectEqual(@as(u16, 2), scalarWidth(0x1f3b5));
    try testing.expectEqual(@as(u16, 2), scalarWidth(0x20000));
}

test "displayWidth handles ASCII, CJK, Hangul, emoji, combining, control, and invalid UTF-8" {
    try testing.expectEqual(@as(u16, 0), displayWidth(""));
    try testing.expectEqual(@as(u16, 5), displayWidth("hello"));
    try testing.expectEqual(@as(u16, 4), displayWidth("中文"));
    try testing.expectEqual(@as(u16, 4), displayWidth("한글"));
    try testing.expectEqual(@as(u16, 2), displayWidth("\u{1f3b5}"));
    try testing.expectEqual(@as(u16, 1), displayWidth("e\u{0301}"));
    try testing.expectEqual(@as(u16, 2), displayWidth("a\u{200b}b"));
    try testing.expectEqual(@as(u16, 2), displayWidth("\x00\t\n\x1fab\x7f"));
    try testing.expectEqual(@as(u16, 3), displayWidth("a\x80b"));
    try testing.expectEqual(@as(u16, 2), displayWidth("\xc0\x80"));
    try testing.expectEqual(@as(u16, 3), displayWidth("\xe4\xb8x"));
}
