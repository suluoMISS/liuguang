// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const unicode = @import("unicode.zig");

const Class = enum(u8) { l, r, al, en, an, nsm, n };

fn classOf(s: u21) Class {
    return switch (s) {
        '0'...'9', 0x6f0...0x6f9 => .en,
        0x660...0x669 => .an,
        0x300...0x36f,
        0x483...0x489,
        0x591...0x5bd,
        0x64b...0x65f,
        0x670,
        0x6d6...0x6ed,
        0xfe00...0xfe0f,
        0x20d0...0x20ff,
        => .nsm,
        0x590, 0x5be...0x5ff, 0xfb1d...0xfb4f => .r,
        0x600...0x64a, 0x66a...0x66f, 0x671...0x6d5, 0x6ee...0x6ef, 0x6fa...0x8ff => .al,
        0xfb50...0xfdff, 0xfe70...0xfeff, 0x10800...0x10fff, 0x1e800...0x1efff => .al,
        else => if (unicode.isAlphanumeric(s)) .l else .n,
    };
}

pub fn levels(text: []const u8, rtl: ?bool, out: []u8) bool {
    var it = std.unicode.Utf8Iterator{ .bytes = text, .i = 0 };
    var first_strong: ?bool = null;
    while (true) {
        const at = it.i;
        const class = classOf(it.nextCodepoint() orelse break);
        out[at] = @intFromEnum(class);
        if (first_strong == null) first_strong = switch (class) {
            .l => false,
            .r, .al => true,
            else => null,
        };
    }
    const base = rtl orelse first_strong orelse false;
    const sos: Class = if (base) .r else .l;
    var strong = sos;
    var last = sos;
    it.i = 0;
    while (true) {
        const at = it.i;
        _ = it.nextCodepoint() orelse break;
        var c: Class = @enumFromInt(out[at]);
        switch (c) {
            .l, .r => strong = c,
            .al => {
                strong = .al;
                c = .r;
            },
            .en => c = if (strong == .al) .an else if (strong == .l) .l else .en,
            .nsm => c = last,
            else => {},
        }
        last = c;
        out[at] = @intFromEnum(c);
    }
    it.i = 0;
    var neutral_from: ?usize = null;
    var left = sos;
    while (true) {
        const at = it.i;
        const s = it.nextCodepoint();
        const c: Class = if (s == null) sos else @enumFromInt(out[at]);
        if (s != null and c == .n) {
            if (neutral_from == null) neutral_from = at;
            continue;
        }
        const right: Class = if (c == .en or c == .an) .r else c;
        if (neutral_from) |from| {
            const side: Class = if (left == right) left else if (base) .r else .l;
            @memset(out[from..at], @intFromEnum(side));
            neutral_from = null;
        }
        left = right;
        if (s == null) break;
    }
    const bl: u8 = @intFromBool(base);
    it.i = 0;
    while (true) {
        const at = it.i;
        _ = it.nextCodepoint() orelse break;
        const c: Class = @enumFromInt(out[at]);
        const level: u8 = if (base) (if (c == .r) bl else bl + 1) else switch (c) {
            .r => bl + 1,
            .en, .an => bl + 2,
            else => bl,
        };
        @memset(out[at..it.i], level);
    }
    return base;
}

test levels {
    var out: [16]u8 = undefined;
    try std.testing.expect(!levels("abc", null, out[0..3]));
    try std.testing.expectEqual(@as(u8, 0), out[1]);
}
