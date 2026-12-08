// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

pub const Piece = struct { end: usize, forced: bool };

const Class = enum { bk, cr, lf, sp, zw, wj, gl, cl, op, qu, id, nu, al, hy, cm };

fn classOf(s: u21) Class {
    return switch (s) {
        '\n' => .lf,
        '\r' => .cr,
        0x0b, 0x0c, 0x85, 0x2028, 0x2029 => .bk,
        ' ', '\t' => .sp,
        0x200b => .zw,
        0x2060, 0xfeff => .wj,
        0xa0, 0x2007, 0x202f, 0x2011 => .gl,
        ',', '.', ';', ':', '!', '?', ')', ']', '}',
        0x3001, 0x3002, 0xff0c, 0xff0e, 0xff1a, 0xff1b, 0xff01, 0xff1f, 0xff09,
        0xff3d, 0xff5d, 0x300d, 0x300f, 0x3011, 0x3015, 0x3009, 0x300b, 0x30fb, 0x30fc,
        => .cl,
        '(', '[', '{', 0xff08, 0xff3b, 0xff5b, 0x300c, 0x300e, 0x3010, 0x3014,
        0x3008, 0x300a,
        => .op,
        '"', '\'', 0x2018, 0x2019, 0x201c, 0x201d => .qu,
        '-', 0x2010, 0x2013 => .hy,
        '0'...'9', 0x660...0x669, 0x6f0...0x6f9 => .nu,
        0x300...0x36f, 0x200d, 0xfe00...0xfe0f, 0x20d0...0x20ff, 0x3099, 0x309a,
        0x64b...0x65f,
        => .cm,
        else => switch (s) { 0x2e80...0x9fff, 0xac00...0xd7af, 0xf900...0xfaff, 0xff00...0xffef,
            0x1f000...0x1faff, 0x20000...0x3ffff => .id, else => .al },
    };
}

fn allowed(prev: Class, prev_scalar: u21, cur: Class) bool {
    return switch (cur) {
        .bk, .cr, .lf, .sp, .zw, .wj, .gl, .cm, .qu, .cl => false,
        else => switch (prev) {
            .zw, .sp, .id => true,
            .wj, .gl, .op, .qu => false,
            .hy => cur != .nu,
            .cl => prev_scalar >= 0x3000,
            else => cur == .id,
        },
    };
}

pub fn next(text: []const u8, from: usize) Piece {
    var it = std.unicode.Utf8Iterator{ .bytes = text, .i = from };
    var prev_scalar = it.nextCodepoint() orelse return .{ .end = text.len, .forced = false };
    var prev = classOf(prev_scalar);
    while (true) {
        const at = it.i;
        const s = it.nextCodepoint() orelse return .{ .end = text.len, .forced = false };
        const cur = classOf(s);
        const forced = prev == .bk or prev == .lf or (prev == .cr and cur != .lf);
        if (forced or allowed(prev, prev_scalar, cur)) return .{ .end = at, .forced = forced };
        prev = cur;
        prev_scalar = s;
    }
}

test next {
    const p = next("ab cd\nef", 0);
    try std.testing.expectEqual(@as(usize, 3), p.end);
    try std.testing.expect(next("ab cd\nef", 3).forced);
    try std.testing.expectEqual(@as(usize, 6), next("ab cd\nef", 3).end);
}

test "break positions in CJK, mixed and long Latin text" {
    const cases = [_]struct { text: []const u8, ends: []const usize }{
        .{ .text = "日本語のテキスト、です。", .ends = &.{ 3, 6, 9, 12, 15, 18, 21, 27, 30, 36 } },
        .{ .text = "Hello 世界 world", .ends = &.{ 6, 9, 13, 18 } },
        .{ .text = "abcdefghijklmnopqrstuvwxyz", .ends = &.{26} },
    };
    for (cases) |case| {
        var from: usize = 0;
        for (case.ends) |end| {
            const piece = next(case.text, from);
            try std.testing.expectEqual(end, piece.end);
            try std.testing.expect(!piece.forced);
            from = piece.end;
        }
        try std.testing.expectEqual(case.text.len, from);
    }
}
