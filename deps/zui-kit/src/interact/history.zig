// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const unicode = @import("unicode");

const Allocator = std.mem.Allocator;

pub const default_max: usize = 128;
pub const default_coalesce_ns: u64 = 600 * std.time.ns_per_ms;

pub const Snapshot = struct {
    text: []const u8,
    caret: u32,
    anchor: u32,
};

const EditKind = enum(u8) { none, insert, delete, other };

const Entry = struct {
    text: []u8,
    caret: u32,
    anchor: u32,
};

const EditInfo = struct {
    kind: EditKind = .other,
    ws: bool = false,
    nl: bool = false,
};

fn isNewline(slice: []const u8) bool {
    return slice.len == 1 and (slice[0] == '\n' or slice[0] == '\r');
}

fn isWhitespace(slice: []const u8) bool {
    if (slice.len == 1) {
        return slice[0] == ' ' or slice[0] == '\t' or slice[0] == '\n' or slice[0] == '\r';
    }
    const cp = std.unicode.utf8Decode(slice) catch return false;
    return unicode.isWhitespace(cp);
}

fn classifyEdit(prev: Entry, text: []const u8, caret: u32, anchor: u32) EditInfo {
    if (caret != anchor or prev.caret != prev.anchor) return .{ .kind = .other };
    if (caret > prev.caret and caret <= text.len and prev.caret <= prev.text.len) {
        const ins_len = caret - prev.caret;
        if (text.len == prev.text.len + ins_len and
            std.mem.eql(u8, prev.text[0..prev.caret], text[0..prev.caret]) and
            std.mem.eql(u8, prev.text[prev.caret..], text[caret..]))
        {
            const ins = text[prev.caret..caret];
            if ((std.unicode.utf8CountCodepoints(ins) catch 0) == 1) {
                return .{ .kind = .insert, .ws = isWhitespace(ins), .nl = isNewline(ins) };
            }
        }
    }
    if (caret < prev.caret and prev.caret <= prev.text.len and caret <= text.len) {
        const del_len = prev.caret - caret;
        if (prev.text.len == text.len + del_len and
            std.mem.eql(u8, prev.text[0..caret], text[0..caret]) and
            std.mem.eql(u8, prev.text[prev.caret..], text[caret..]))
        {
            const del = prev.text[caret..prev.caret];
            if ((std.unicode.utf8CountCodepoints(del) catch 0) == 1) {
                return .{ .kind = .delete, .ws = isWhitespace(del), .nl = isNewline(del) };
            }
        }
    }
    if (caret == prev.caret and text.len < prev.text.len and caret <= text.len) {
        const del_len = prev.text.len - text.len;
        if (caret + del_len <= prev.text.len and
            std.mem.eql(u8, prev.text[0..caret], text[0..caret]) and
            std.mem.eql(u8, prev.text[caret + del_len ..], text[caret..]))
        {
            const del = prev.text[caret .. caret + del_len];
            if ((std.unicode.utf8CountCodepoints(del) catch 0) == 1) {
                return .{ .kind = .delete, .ws = isWhitespace(del), .nl = isNewline(del) };
            }
        }
    }
    return .{ .kind = .other };
}

pub const History = struct {
    entries: std.ArrayList(Entry) = .empty,
    cursor: usize = 0,
    max_entries: usize = default_max,
    coalesce_ns: u64 = default_coalesce_ns,
    last_kind: EditKind = .none,
    last_ns: u64 = 0,
    last_ws: bool = false,
    last_nl: bool = false,

    pub fn deinit(h: *History, gpa: Allocator) void {
        h.clear(gpa);
        h.entries.deinit(gpa);
    }

    pub fn clear(h: *History, gpa: Allocator) void {
        for (h.entries.items) |e| gpa.free(e.text);
        h.entries.clearRetainingCapacity();
        h.cursor = 0;
        h.last_kind = .none;
        h.last_ns = 0;
        h.last_ws = false;
        h.last_nl = false;
    }

    pub fn canUndo(h: *const History) bool {
        return h.entries.items.len > 0 and h.cursor > 0;
    }

    pub fn canRedo(h: *const History) bool {
        return h.entries.items.len > 0 and h.cursor + 1 < h.entries.items.len;
    }

    pub fn current(h: *const History) ?Snapshot {
        if (h.entries.items.len == 0) return null;
        const e = h.entries.items[h.cursor];
        return .{ .text = e.text, .caret = e.caret, .anchor = e.anchor };
    }

    pub fn push(
        h: *History,
        gpa: Allocator,
        text: []const u8,
        caret: u32,
        anchor: u32,
        now_ns: u64,
    ) Allocator.Error!void {
        if (h.entries.items.len == 0) {
            const copy = try gpa.dupe(u8, text);
            errdefer gpa.free(copy);
            try h.entries.append(gpa, .{ .text = copy, .caret = caret, .anchor = anchor });
            h.cursor = 0;
            h.last_kind = .none;
            h.last_ns = now_ns;
            h.last_ws = false;
            h.last_nl = false;
            return;
        }
        const prev = h.entries.items[h.cursor];
        if (std.mem.eql(u8, prev.text, text)) return;
        const info = classifyEdit(prev, text, caret, anchor);
        const at_tip = h.cursor > 0 and h.cursor + 1 == h.entries.items.len;
        const in_window = now_ns >= h.last_ns and (now_ns - h.last_ns) <= h.coalesce_ns;
        const same_run = info.kind != .other and info.kind == h.last_kind;
        const no_boundary = !info.nl and !h.last_nl and info.ws == h.last_ws;
        if (at_tip and in_window and same_run and no_boundary) {
            const copy = try gpa.dupe(u8, text);
            gpa.free(h.entries.items[h.cursor].text);
            h.entries.items[h.cursor] = .{ .text = copy, .caret = caret, .anchor = anchor };
            h.last_ns = now_ns;
            return;
        }
        while (h.entries.items.len > h.cursor + 1) {
            const popped = h.entries.pop().?;
            gpa.free(popped.text);
        }
        const cap = @max(@as(usize, 1), h.max_entries);
        const copy = try gpa.dupe(u8, text);
        errdefer gpa.free(copy);
        while (h.entries.items.len >= cap) {
            const dropped = h.entries.orderedRemove(0);
            gpa.free(dropped.text);
            h.cursor -|= 1;
        }
        try h.entries.append(gpa, .{ .text = copy, .caret = caret, .anchor = anchor });
        h.cursor = h.entries.items.len - 1;
        h.last_kind = info.kind;
        h.last_ns = now_ns;
        h.last_ws = info.ws;
        h.last_nl = info.nl;
    }

    pub fn undo(h: *History) ?Snapshot {
        if (!h.canUndo()) return null;
        h.cursor -= 1;
        h.last_kind = .none;
        const e = h.entries.items[h.cursor];
        return .{ .text = e.text, .caret = e.caret, .anchor = e.anchor };
    }

    pub fn redo(h: *History) ?Snapshot {
        if (!h.canRedo()) return null;
        h.cursor += 1;
        h.last_kind = .none;
        const e = h.entries.items[h.cursor];
        return .{ .text = e.text, .caret = e.caret, .anchor = e.anchor };
    }
};

test "history coalesces sequential inserts within 600ms and splits on whitespace or newline" {
    const gpa = std.testing.allocator;
    const ms = std.time.ns_per_ms;
    var h: History = .{};
    defer h.deinit(gpa);
    try std.testing.expect(!h.canUndo() and !h.canRedo());
    try h.push(gpa, "", 0, 0, 0);
    try h.push(gpa, "h", 1, 1, 100 * ms);
    try h.push(gpa, "hi", 2, 2, 250 * ms);
    try h.push(gpa, "hi ", 3, 3, 350 * ms);
    try h.push(gpa, "hi a", 4, 4, 450 * ms);
    try h.push(gpa, "hi ab", 5, 5, 550 * ms);
    try h.push(gpa, "hi ab\n", 6, 6, 650 * ms);
    try h.push(gpa, "hi ab\nx", 7, 7, 750 * ms);
    try std.testing.expectEqualStrings("hi ab\n", h.undo().?.text);
    try std.testing.expectEqualStrings("hi ab", h.undo().?.text);
    try std.testing.expectEqualStrings("hi ", h.undo().?.text);
    try std.testing.expectEqualStrings("hi", h.undo().?.text);
    try std.testing.expectEqualStrings("", h.undo().?.text);
    try std.testing.expect(!h.canUndo());
    try std.testing.expect(h.canRedo());
    try std.testing.expectEqualStrings("hi", h.redo().?.text);
    try std.testing.expectEqualStrings("hi ", h.redo().?.text);
}

test "history splits inserts after coalesce timeout and coalesces sequential deletes" {
    const gpa = std.testing.allocator;
    const ms = std.time.ns_per_ms;
    var h: History = .{};
    defer h.deinit(gpa);
    try h.push(gpa, "", 0, 0, 0);
    try h.push(gpa, "a", 1, 1, 100 * ms);
    try h.push(gpa, "ab", 2, 2, 200 * ms);
    try h.push(gpa, "abc", 3, 3, 900 * ms);
    try h.push(gpa, "abcd", 4, 4, 1000 * ms);
    try h.push(gpa, "abc", 3, 3, 1100 * ms);
    try h.push(gpa, "ab", 2, 2, 1200 * ms);
    try std.testing.expectEqualStrings("abcd", h.undo().?.text);
    try std.testing.expectEqualStrings("ab", h.undo().?.text);
    try std.testing.expectEqualStrings("", h.undo().?.text);
}

test "history drops redo branch on new edit and enforces bounded capacity" {
    const gpa = std.testing.allocator;
    const s = std.time.ns_per_s;
    var h: History = .{ .max_entries = 3 };
    defer h.deinit(gpa);
    try h.push(gpa, "0", 1, 1, 0);
    try h.push(gpa, "01", 2, 2, 1 * s);
    try h.push(gpa, "012", 3, 3, 2 * s);
    try h.push(gpa, "0123", 4, 4, 3 * s);
    try std.testing.expectEqual(@as(usize, 3), h.entries.items.len);
    const prev = h.undo().?;
    try std.testing.expectEqualStrings("012", prev.text);
    try std.testing.expectEqual(@as(u32, 3), prev.caret);
    try h.push(gpa, "012x", 4, 4, 4 * s);
    try std.testing.expect(!h.canRedo());
    try std.testing.expectEqualStrings("012", h.undo().?.text);
    try std.testing.expectEqualStrings("01", h.undo().?.text);
    try std.testing.expect(h.undo() == null);
    h.clear(gpa);
    try std.testing.expect(!h.canUndo() and !h.canRedo());
}
