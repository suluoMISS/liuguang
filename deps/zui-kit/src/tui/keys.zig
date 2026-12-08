// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const unicode = @import("unicode");

pub const k_enter: u32 = 13;
pub const k_esc: u32 = 27;
pub const k_tab: u32 = 9;
pub const k_back: u32 = 127;
pub const k_up: u32 = 0x200001;
pub const k_down: u32 = 0x200002;
pub const k_right: u32 = 0x200003;
pub const k_left: u32 = 0x200004;
pub const k_pgup: u32 = 0x200005;
pub const k_pgdn: u32 = 0x200006;
pub const k_home: u32 = 0x200007;
pub const k_end: u32 = 0x200008;
pub const k_btab: u32 = 0x200009;
pub const k_delete: u32 = 0x20000a;

pub fn nextKey(bytes: []const u8, at: *usize) u32 {
    if (at.* >= bytes.len) return 0;
    const b = bytes[at.*];
    at.* += 1;
    if (b == 27) {
        if (at.* >= bytes.len) return k_esc;
        if (bytes[at.*] == '_') {
            while (at.* + 1 < bytes.len) : (at.* += 1) {
                if (bytes[at.*] == 27 and bytes[at.* + 1] == '\\') {
                    at.* += 2;
                    return 0;
                }
            }
            at.* = bytes.len;
            return 0;
        }
        if (bytes[at.*] != '[' and bytes[at.*] != 'O') return k_esc;
        at.* += 1;
        if (at.* < bytes.len and bytes[at.*] == '?') {
            while (at.* < bytes.len) : (at.* += 1) {
                if (bytes[at.*] >= 0x40 and bytes[at.*] <= 0x7e) {
                    at.* += 1;
                    break;
                }
            }
            return 0;
        }
        var num: u32 = 0;
        while (at.* < bytes.len and bytes[at.*] >= '0' and bytes[at.*] <= '9') : (at.* += 1) {
            num = num * 10 + (bytes[at.*] - '0');
        }
        while (at.* < bytes.len and bytes[at.*] == ';') {
            at.* += 1;
            while (at.* < bytes.len and bytes[at.*] >= '0' and bytes[at.*] <= '9') at.* += 1;
        }
        if (at.* >= bytes.len) return 0;
        const fin = bytes[at.*];
        at.* += 1;
        return switch (fin) {
            'A' => k_up,
            'B' => k_down,
            'C' => k_right,
            'D' => k_left,
            'H' => k_home,
            'F' => k_end,
            'Z' => k_btab,
            '~' => switch (num) {
                1, 7 => k_home,
                3 => k_delete,
                4, 8 => k_end,
                5 => k_pgup,
                6 => k_pgdn,
                else => 0,
            },
            else => 0,
        };
    }
    if (b == 10 or b == 13) return k_enter;
    if (b < 0x80) return b;
    const step = unicode.nextScalar(bytes[at.* - 1 ..]);
    at.* = (at.* - 1) + step.len;
    return step.cp;
}

pub fn tokenKey(tok: []const u8) u32 {
    const map = .{
        .{ "space", @as(u32, 32) }, .{ "enter", k_enter }, .{ "tab", k_tab },
        .{ "btab", k_btab },        .{ "esc", k_esc },     .{ "up", k_up },
        .{ "down", k_down },        .{ "left", k_left },   .{ "right", k_right },
        .{ "pgup", k_pgup },        .{ "pgdn", k_pgdn },   .{ "home", k_home },
        .{ "end", k_end },          .{ "bs", k_back },     .{ "del", k_delete },
    };
    inline for (map) |pair| if (std.mem.eql(u8, tok, pair[0])) return pair[1];
    var at: usize = 0;
    const k = nextKey(tok, &at);
    return if (at == tok.len) k else 0;
}

const testing = std.testing;

test "key parser handles CSI, UTF-8, APC replies, and bare escape" {
    const seq = "\x1b[B\x1b[5~\x1b_Gi=31;OK\x1b\\中\x1b";
    var at: usize = 0;
    try testing.expectEqual(k_down, nextKey(seq, &at));
    try testing.expectEqual(k_pgup, nextKey(seq, &at));
    try testing.expectEqual(@as(u32, 0), nextKey(seq, &at));
    try testing.expectEqual(@as(u32, 0x4e2d), nextKey(seq, &at));
    try testing.expectEqual(k_esc, nextKey(seq, &at));
}
