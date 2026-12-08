// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const window = @import("../window/window.zig");

const Allocator = std.mem.Allocator;

pub const CommandItem = struct {
    id: []const u8,
    title: []const u8,
    subtitle: []const u8 = "",
    shortcut: []const u8 = "",
    group: []const u8 = "",
    disabled: bool = false,
};

pub const HighlightRange = struct {
    start: u32,
    end: u32,
};

pub const FuzzyResult = struct {
    matched: bool = false,
    score: i32 = 0,
    range_count: usize = 0,
};

fn isWordStart(prev: u8, ch: u8, pos: usize) bool {
    if (pos == 0) return true;
    if (!std.ascii.isAlphanumeric(prev)) return true;
    return std.ascii.isLower(prev) and std.ascii.isUpper(ch);
}

fn fuzzyFrom(
    query: []const u8,
    text: []const u8,
    start: usize,
    out_ranges: ?[]HighlightRange,
) FuzzyResult {
    var score: i32 = -@divTrunc(@as(i32, @intCast(text.len)), 4);
    var qi: usize = 0;
    var last: isize = -2;
    var first: isize = -1;
    var prev: u8 = 0;
    var r_count: usize = 0;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const ch = text[i];
        if (i < start) {
            prev = ch;
            continue;
        }
        if (std.ascii.toLower(ch) == std.ascii.toLower(query[qi])) {
            const pos: isize = @intCast(i);
            if (first < 0) first = pos;
            score += 10 - @min(@as(i32, 10), @as(i32, @intCast(i)));
            if (isWordStart(prev, ch, i)) score += 24;
            if (pos == last + 1) score += 14;
            if (out_ranges) |buf| {
                if (r_count > 0 and buf[r_count - 1].end == @as(u32, @intCast(i))) {
                    buf[r_count - 1].end = @intCast(i + 1);
                } else if (r_count < buf.len) {
                    buf[r_count] = .{ .start = @intCast(i), .end = @intCast(i + 1) };
                    r_count += 1;
                }
            }
            last = pos;
            qi += 1;
            if (qi == query.len) {
                if (first == 0 and last == @as(isize, @intCast(query.len - 1))) {
                    score += 2000;
                    if (text.len == query.len) score += 2000;
                }
                return .{ .matched = true, .score = score, .range_count = r_count };
            }
        }
        prev = ch;
    }
    return .{};
}

pub fn fuzzyScore(
    query: []const u8,
    text: []const u8,
    out_ranges: ?[]HighlightRange,
) FuzzyResult {
    if (query.len == 0) return .{ .matched = true, .score = 0, .range_count = 0 };
    if (text.len < query.len) return .{};
    var best_start: ?usize = null;
    var best_score: i32 = std.math.minInt(i32);
    var prev: u8 = 0;
    for (text, 0..) |ch, pos| {
        if (std.ascii.toLower(ch) == std.ascii.toLower(query[0]) and isWordStart(prev, ch, pos)) {
            const res = fuzzyFrom(query, text, pos, null);
            if (res.matched and (best_start == null or res.score > best_score)) {
                best_start = pos;
                best_score = res.score;
            }
        }
        prev = ch;
    }
    if (best_start) |s| return fuzzyFrom(query, text, s, out_ranges);
    return fuzzyFrom(query, text, 0, out_ranges);
}

pub const PaletteMatch = struct {
    item_index: usize,
    score: i32,
    ranges: [16]HighlightRange = @splat(.{ .start = 0, .end = 0 }),
    range_len: u8 = 0,

    pub fn highlightSlice(m: *const PaletteMatch) []const HighlightRange {
        return m.ranges[0..m.range_len];
    }
};

pub const PaletteOutcome = union(enum) {
    none,
    moved,
    closed,
    chosen: CommandItem,
};

pub const PaletteState = struct {
    is_open: bool = false,
    query: []const u8 = "",
    matches: std.ArrayList(PaletteMatch) = .empty,
    selected: usize = 0,

    pub fn deinit(ps: *PaletteState, gpa: Allocator) void {
        ps.matches.deinit(gpa);
        ps.* = .{};
    }

    pub fn open(
        ps: *PaletteState,
        gpa: Allocator,
        items: []const CommandItem,
    ) Allocator.Error!void {
        ps.is_open = true;
        try ps.filter(gpa, items, "");
    }

    pub fn close(ps: *PaletteState) void {
        ps.is_open = false;
        ps.query = "";
    }

    pub fn filter(
        ps: *PaletteState,
        gpa: Allocator,
        items: []const CommandItem,
        query: []const u8,
    ) Allocator.Error!void {
        ps.query = query;
        ps.matches.clearRetainingCapacity();
        const trimmed = std.mem.trim(u8, query, " \t\r\n");
        for (items, 0..) |item, idx| {
            if (trimmed.len == 0) {
                try ps.matches.append(gpa, .{ .item_index = idx, .score = 0 });
                continue;
            }
            var m: PaletteMatch = .{ .item_index = idx, .score = 0 };
            const title_res = fuzzyScore(trimmed, item.title, &m.ranges);
            const sub_res = fuzzyScore(trimmed, item.subtitle, null);
            const grp_res = fuzzyScore(trimmed, item.group, null);
            if (!title_res.matched and !sub_res.matched and !grp_res.matched) continue;
            var best: i32 = std.math.minInt(i32);
            if (title_res.matched) {
                best = title_res.score + 500;
                m.range_len = @intCast(title_res.range_count);
            }
            if (sub_res.matched) best = @max(best, sub_res.score);
            if (grp_res.matched) best = @max(best, grp_res.score - 50);
            m.score = best;
            try ps.matches.append(gpa, m);
        }
        std.mem.sort(PaletteMatch, ps.matches.items, {}, compareMatch);
        ps.selected = 0;
        for (ps.matches.items, 0..) |m, pos| {
            if (!items[m.item_index].disabled) {
                ps.selected = pos;
                break;
            }
        }
    }

    pub fn handleKey(
        ps: *PaletteState,
        items: []const CommandItem,
        sym: u32,
    ) PaletteOutcome {
        if (!ps.is_open) return .none;
        switch (sym) {
            0xff1b => {
                ps.close();
                return .closed;
            },
            0xff52 => return ps.step(items, -1),
            0xff54 => return ps.step(items, 1),
            0xff55 => return ps.step(items, -8),
            0xff56 => return ps.step(items, 8),
            0xff0d, 0xff8d => {
                if (ps.selected >= ps.matches.items.len) return .none;
                const item = items[ps.matches.items[ps.selected].item_index];
                if (item.disabled) return .none;
                ps.close();
                return .{ .chosen = item };
            },
            else => return .none,
        }
    }

    fn step(ps: *PaletteState, items: []const CommandItem, delta: isize) PaletteOutcome {
        if (ps.matches.items.len == 0) return .none;
        const dir: isize = if (delta < 0) -1 else 1;
        var rem: usize = @intCast(if (delta < 0) -delta else delta);
        var cur: isize = @intCast(ps.selected);
        var moved = false;
        while (rem > 0) : (rem -= 1) {
            var next = cur + dir;
            const len_i: isize = @intCast(ps.matches.items.len);
            while (next >= 0 and next < len_i) : (next += dir) {
                const idx = ps.matches.items[@intCast(next)].item_index;
                if (!items[idx].disabled) {
                    cur = next;
                    moved = true;
                    break;
                }
            }
        }
        ps.selected = @intCast(cur);
        return if (moved) .moved else .none;
    }

    pub fn visibleWindow(
        ps: *const PaletteState,
        scroll_y: f32,
        viewport_h: f32,
        row_height: f32,
    ) []const PaletteMatch {
        const total = ps.matches.items.len;
        if (total == 0 or row_height <= 0 or viewport_h <= 0) return &.{};
        const top = @max(0.0, scroll_y);
        const first: usize = @min(total, @as(usize, @intFromFloat(@floor(top / row_height))));
        const raw_last: usize = @intFromFloat(@ceil((top + viewport_h) / row_height));
        const last: usize = @min(total, raw_last);
        return ps.matches.items[first..last];
    }
};

fn compareMatch(_: void, a: PaletteMatch, b: PaletteMatch) bool {
    if (a.score != b.score) return a.score > b.score;
    return a.item_index < b.item_index;
}

pub const Chord = struct {
    sym: u32 = 0,
    modifiers: window.Modifiers = .{},

    pub fn isEmpty(c: Chord) bool {
        return c.sym == 0;
    }

    pub fn eql(a: Chord, b: Chord) bool {
        return a.sym == b.sym and @as(u8, @bitCast(a.modifiers)) == @as(u8, @bitCast(b.modifiers));
    }
};

pub const RecordEvent = enum(u8) {
    ignored,
    started,
    recorded,
    cancelled,
    cleared,
    rejected,
};

pub const ShortcutRecorder = struct {
    recording: bool = false,
    chord: Chord = .{},
    held: window.Modifiers = .{},
    macos_style: bool = false,

    pub fn start(sr: *ShortcutRecorder) RecordEvent {
        sr.recording = true;
        sr.held = .{};
        return .started;
    }

    pub fn handleKey(
        sr: *ShortcutRecorder,
        sym: u32,
        mods: window.Modifiers,
        down: bool,
    ) RecordEvent {
        sr.held = mods;
        if (!sr.recording or !down) return .ignored;
        if (isModifierSym(sym)) return .ignored;
        const no_mods = !mods.shift and !mods.ctrl and !mods.alt and !mods.super;
        if (sym == 0xff1b and no_mods) {
            sr.recording = false;
            return .cancelled;
        }
        if ((sym == 0xff08 or sym == 0xffff) and no_mods) {
            sr.chord = .{};
            sr.recording = false;
            return .cleared;
        }
        const is_fn = sym >= 0xffbe and sym <= 0xffc9;
        const has_primary = mods.ctrl or mods.alt or mods.super;
        if (!is_fn and !has_primary) return .rejected;
        sr.chord = .{ .sym = sym, .modifiers = mods };
        sr.recording = false;
        return .recorded;
    }

    pub fn format(sr: *const ShortcutRecorder, buf: []u8) []const u8 {
        return formatChord(sr.chord, sr.macos_style, buf);
    }
};

fn isModifierSym(sym: u32) bool {
    return sym >= 0xffe1 and sym <= 0xffee;
}

pub fn formatChord(chord: Chord, macos_style: bool, buf: []u8) []const u8 {
    if (chord.sym == 0) return "";
    var w: std.Io.Writer = .fixed(buf);
    var has_prev = false;
    const mods = chord.modifiers;
    if (mods.super) {
        w.writeAll(if (macos_style) "Cmd" else "Super") catch return w.buffered();
        has_prev = true;
    }
    if (mods.ctrl) {
        if (has_prev) w.writeAll("+") catch return w.buffered();
        w.writeAll("Ctrl") catch return w.buffered();
        has_prev = true;
    }
    if (mods.alt) {
        if (has_prev) w.writeAll("+") catch return w.buffered();
        w.writeAll(if (macos_style) "Opt" else "Alt") catch return w.buffered();
        has_prev = true;
    }
    if (mods.shift) {
        if (has_prev) w.writeAll("+") catch return w.buffered();
        w.writeAll("Shift") catch return w.buffered();
        has_prev = true;
    }
    if (has_prev) w.writeAll("+") catch return w.buffered();
    writeKeyName(&w, chord.sym);
    return w.buffered();
}

fn writeKeyName(w: *std.Io.Writer, sym: u32) void {
    if (sym >= 'a' and sym <= 'z') {
        w.writeByte(@as(u8, @intCast(sym - 'a' + 'A'))) catch {};
        return;
    }
    if (sym >= '!' and sym <= '~') {
        w.writeByte(@as(u8, @intCast(sym))) catch {};
        return;
    }
    if (sym >= 0xffbe and sym <= 0xffc9) {
        w.print("F{d}", .{sym - 0xffbe + 1}) catch {};
        return;
    }
    const label: []const u8 = switch (sym) {
        ' ' => "Space",
        0xff0d, 0xff8d => "Enter",
        0xff09 => "Tab",
        0xff1b => "Esc",
        0xff08 => "Backspace",
        0xffff => "Delete",
        0xff51 => "Left",
        0xff52 => "Up",
        0xff53 => "Right",
        0xff54 => "Down",
        0xff50 => "Home",
        0xff57 => "End",
        0xff55 => "PageUp",
        0xff56 => "PageDown",
        else => "Key",
    };
    w.writeAll(label) catch {};
}

test "fuzzyScore ranks word-boundary and prefix matches and captures highlight ranges" {
    var ranges: [8]HighlightRange = undefined;
    const prefix = fuzzyScore("save", "Save File", &ranges);
    const mid = fuzzyScore("save", "AutoSave Now", null);
    const miss = fuzzyScore("xyz", "Save File", null);
    try std.testing.expect(prefix.matched and mid.matched and !miss.matched);
    try std.testing.expect(prefix.score > mid.score);
    try std.testing.expectEqual(@as(usize, 1), prefix.range_count);
    try std.testing.expectEqual(@as(u32, 0), ranges[0].start);
    try std.testing.expectEqual(@as(u32, 4), ranges[0].end);
}

test "PaletteState filters, sorts, skips disabled items, and handles Enter/Escape" {
    const items = [_]CommandItem{
        .{ .id = "open", .title = "Open File", .shortcut = "Ctrl+O" },
        .{ .id = "toggle", .title = "Toggle Sidebar", .disabled = true },
        .{ .id = "save", .title = "Save All", .subtitle = "Write dirty buffers" },
    };
    const gpa = std.testing.allocator;
    var ps: PaletteState = .{};
    defer ps.deinit(gpa);
    try ps.open(gpa, &items);
    try std.testing.expectEqual(@as(usize, 3), ps.matches.items.len);
    try std.testing.expect(ps.handleKey(&items, 0xff54) == .moved);
    try std.testing.expectEqual(@as(usize, 2), ps.selected);

    try ps.filter(gpa, &items, "sa");
    try std.testing.expectEqual(@as(usize, 2), ps.matches.items.len);
    try std.testing.expectEqual(@as(usize, 2), ps.matches.items[0].item_index);
    try ps.filter(gpa, &items, "sav");
    try std.testing.expectEqual(@as(usize, 1), ps.matches.items.len);
    const chosen = ps.handleKey(&items, 0xff0d);
    try std.testing.expectEqualStrings("save", chosen.chosen.id);
    try std.testing.expect(!ps.is_open);
}

test "ShortcutRecorder validates modifiers, cancels on Escape, clears on Backspace, and formats" {
    var sr: ShortcutRecorder = .{ .macos_style = true };
    _ = sr.start();
    try std.testing.expectEqual(RecordEvent.rejected, sr.handleKey('p', .{ .shift = true }, true));
    try std.testing.expect(sr.recording);
    try std.testing.expectEqual(
        RecordEvent.recorded,
        sr.handleKey('p', .{ .super = true, .shift = true }, true),
    );
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("Cmd+Shift+P", sr.format(&buf));

    _ = sr.start();
    try std.testing.expectEqual(RecordEvent.cancelled, sr.handleKey(0xff1b, .{}, true));
    try std.testing.expectEqualStrings("Cmd+Shift+P", sr.format(&buf));

    _ = sr.start();
    try std.testing.expectEqual(RecordEvent.cleared, sr.handleKey(0xff08, .{}, true));
    try std.testing.expect(sr.chord.isEmpty());

    const ctrl_k = formatChord(.{ .sym = 'k', .modifiers = .{ .ctrl = true } }, false, &buf);
    try std.testing.expectEqualStrings("Ctrl+K", ctrl_k);
}
