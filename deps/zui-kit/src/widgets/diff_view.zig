// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const types = @import("../types.zig");
const units = @import("../units.zig");
const tokens = @import("../tokens.zig");
const Painter = @import("../paint/painter.zig").Painter;
const text_mod = @import("../text/text.zig");

const Allocator = std.mem.Allocator;
const Rect = units.Rect;
const Color = units.Color;
const Text = text_mod.Text;

pub const LineKind = enum(u8) {
    context,
    added,
    removed,
};

pub const DiffLine = struct {
    kind: LineKind,
    old_line: ?u32 = null,
    new_line: ?u32 = null,
    text: []const u8,
};

pub const Hunk = struct {
    old_start: u32,
    old_count: u32,
    new_start: u32,
    new_count: u32,
    lines: []const DiffLine,
};

pub const DiffResult = struct {
    hunks: []const Hunk = &.{},
    all_lines: []const DiffLine = &.{},
    added_count: u32 = 0,
    removed_count: u32 = 0,
};

pub const WordSpan = struct {
    start: u32,
    end: u32,
    changed: bool,
};

pub const WordDiffResult = struct {
    old_spans: []const WordSpan = &.{},
    new_spans: []const WordSpan = &.{},
};

pub const SplitSide = struct {
    line_num: ?u32 = null,
    text: []const u8 = "",
    kind: LineKind = .context,
    word_spans: []const WordSpan = &.{},
};

pub const SplitRow = struct {
    left: ?SplitSide = null,
    right: ?SplitSide = null,
};

pub const Mode = enum(u8) {
    unified,
    split,
};

const EditOp = enum(u8) {
    equal,
    delete,
    insert,
};

pub fn computeDiff(
    arena: Allocator,
    old_text: []const u8,
    new_text: []const u8,
) Allocator.Error!DiffResult {
    return computeDiffContext(arena, old_text, new_text, 3);
}

pub fn computeDiffContext(
    arena: Allocator,
    old_text: []const u8,
    new_text: []const u8,
    context_lines: usize,
) Allocator.Error!DiffResult {
    const old_lines = try splitLines(arena, old_text);
    const new_lines = try splitLines(arena, new_text);
    const ops = try myersDiff(arena, old_lines, new_lines);
    var all: std.ArrayList(DiffLine) = .empty;
    var old_i: usize = 0;
    var new_i: usize = 0;
    var added: u32 = 0;
    var removed: u32 = 0;
    for (ops) |op| {
        switch (op) {
            .equal => {
                try all.append(arena, .{
                    .kind = .context,
                    .old_line = @intCast(old_i + 1),
                    .new_line = @intCast(new_i + 1),
                    .text = old_lines[old_i],
                });
                old_i += 1;
                new_i += 1;
            },
            .delete => {
                try all.append(arena, .{
                    .kind = .removed,
                    .old_line = @intCast(old_i + 1),
                    .new_line = null,
                    .text = old_lines[old_i],
                });
                old_i += 1;
                removed += 1;
            },
            .insert => {
                try all.append(arena, .{
                    .kind = .added,
                    .old_line = null,
                    .new_line = @intCast(new_i + 1),
                    .text = new_lines[new_i],
                });
                new_i += 1;
                added += 1;
            },
        }
    }
    const hunks = try buildHunks(arena, all.items, context_lines);
    return .{
        .hunks = hunks,
        .all_lines = all.items,
        .added_count = added,
        .removed_count = removed,
    };
}

fn splitLines(arena: Allocator, text: []const u8) Allocator.Error![]const []const u8 {
    if (text.len == 0) return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    var start: usize = 0;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] == '\n') {
            const end = if (i > start and text[i - 1] == '\r') i - 1 else i;
            try out.append(arena, text[start..end]);
            start = i + 1;
        }
    }
    if (start < text.len) {
        const end = if (text[text.len - 1] == '\r') text.len - 1 else text.len;
        try out.append(arena, text[start..end]);
    }
    return out.items;
}

fn myersDiff(
    arena: Allocator,
    a: []const []const u8,
    b: []const []const u8,
) Allocator.Error![]const EditOp {
    var prefix: usize = 0;
    while (prefix < a.len and prefix < b.len and std.mem.eql(u8, a[prefix], b[prefix])) {
        prefix += 1;
    }
    var a_end = a.len;
    var b_end = b.len;
    while (a_end > prefix and b_end > prefix and
        std.mem.eql(u8, a[a_end - 1], b[b_end - 1]))
    {
        a_end -= 1;
        b_end -= 1;
    }
    const mid_a = a[prefix..a_end];
    const mid_b = b[prefix..b_end];
    const mid_ops = try myersCore(arena, mid_a, mid_b);
    const suffix = a.len - a_end;
    const total = prefix + mid_ops.len + suffix;
    const res = try arena.alloc(EditOp, total);
    @memset(res[0..prefix], .equal);
    for (mid_ops, 0..) |op, idx| res[prefix + idx] = op;
    @memset(res[prefix + mid_ops.len ..], .equal);
    return res;
}

fn myersCore(
    arena: Allocator,
    a: []const []const u8,
    b: []const []const u8,
) Allocator.Error![]const EditOp {
    const n = a.len;
    const m = b.len;
    if (n == 0 and m == 0) return &.{};
    if (n == 0) {
        const res = try arena.alloc(EditOp, m);
        @memset(res, .insert);
        return res;
    }
    if (m == 0) {
        const res = try arena.alloc(EditOp, n);
        @memset(res, .delete);
        return res;
    }
    const max_d = n + m;
    if (max_d > 2048) {
        const res = try arena.alloc(EditOp, max_d);
        @memset(res[0..n], .delete);
        @memset(res[n..], .insert);
        return res;
    }
    const width = 2 * max_d + 1;
    const offset: isize = @intCast(max_d);
    const v = try arena.alloc(isize, width);
    @memset(v, 0);
    var trace: std.ArrayList([]isize) = .empty;
    var found_d: usize = max_d;
    outer: for (0..max_d + 1) |d| {
        const snap = try arena.alloc(isize, width);
        for (v, 0..) |val, idx| snap[idx] = val;
        try trace.append(arena, snap);
        const di: isize = @intCast(d);
        var k: isize = -di;
        while (k <= di) : (k += 2) {
            const idx: usize = @intCast(k + offset);
            var x: isize = if (k == -di or (k != di and v[idx - 1] < v[idx + 1]))
                v[idx + 1]
            else
                v[idx - 1] + 1;
            var y: isize = x - k;
            while (x < @as(isize, @intCast(n)) and y < @as(isize, @intCast(m)) and
                std.mem.eql(u8, a[@intCast(x)], b[@intCast(y)]))
            {
                x += 1;
                y += 1;
            }
            v[idx] = x;
            if (x >= @as(isize, @intCast(n)) and y >= @as(isize, @intCast(m))) {
                found_d = d;
                break :outer;
            }
        }
    }
    var rev: std.ArrayList(EditOp) = .empty;
    var x: isize = @intCast(n);
    var y: isize = @intCast(m);
    var d = found_d;
    while (d > 0) : (d -= 1) {
        const prev_v = trace.items[d];
        const k = x - y;
        const di: isize = @intCast(d);
        const idx: usize = @intCast(k + offset);
        const prev_k = if (k == -di or (k != di and prev_v[idx - 1] < prev_v[idx + 1]))
            k + 1
        else
            k - 1;
        const prev_x = prev_v[@intCast(prev_k + offset)];
        const prev_y = prev_x - prev_k;
        while (x > prev_x and y > prev_y) {
            try rev.append(arena, .equal);
            x -= 1;
            y -= 1;
        }
        if (x == prev_x) {
            try rev.append(arena, .insert);
            y -= 1;
        } else {
            try rev.append(arena, .delete);
            x -= 1;
        }
    }
    while (x > 0 and y > 0) {
        try rev.append(arena, .equal);
        x -= 1;
        y -= 1;
    }
    std.mem.reverse(EditOp, rev.items);
    return rev.items;
}

fn buildHunks(
    arena: Allocator,
    all: []const DiffLine,
    ctx: usize,
) Allocator.Error![]const Hunk {
    var hunks: std.ArrayList(Hunk) = .empty;
    var i: usize = 0;
    while (i < all.len) {
        while (i < all.len and all[i].kind == .context) : (i += 1) {}
        if (i >= all.len) break;
        const start = if (i > ctx) i - ctx else 0;
        var end = i;
        var quiet: usize = 0;
        while (end < all.len) {
            const is_ctx = all[end].kind == .context;
            end += 1;
            if (is_ctx) {
                quiet += 1;
                if (quiet > ctx * 2) break;
            } else {
                quiet = 0;
            }
        }
        const slice_end = if (quiet > ctx) end - (quiet - ctx) else end;
        const slice = all[start..@min(slice_end, all.len)];
        var old_start: u32 = 1;
        var new_start: u32 = 1;
        var old_count: u32 = 0;
        var new_count: u32 = 0;
        var saw_old = false;
        var saw_new = false;
        for (slice) |ln| {
            if (ln.old_line) |ol| {
                if (!saw_old) {
                    old_start = ol;
                    saw_old = true;
                }
                old_count += 1;
            }
            if (ln.new_line) |nl| {
                if (!saw_new) {
                    new_start = nl;
                    saw_new = true;
                }
                new_count += 1;
            }
        }
        try hunks.append(arena, .{
            .old_start = old_start,
            .old_count = old_count,
            .new_start = new_start,
            .new_count = new_count,
            .lines = slice,
        });
        i = @max(slice_end, i + 1);
    }
    return hunks.items;
}

const WordPiece = struct {
    start: u32,
    end: u32,
    text: []const u8,
};

fn tokenizeWords(arena: Allocator, line: []const u8) Allocator.Error![]const WordPiece {
    var out: std.ArrayList(WordPiece) = .empty;
    var i: usize = 0;
    while (i < line.len) {
        const start = i;
        const ch = line[i];
        if (std.ascii.isAlphanumeric(ch) or ch == '_') {
            while (i < line.len and (std.ascii.isAlphanumeric(line[i]) or line[i] == '_')) {
                i += 1;
            }
        } else if (std.ascii.isWhitespace(ch)) {
            while (i < line.len and std.ascii.isWhitespace(line[i])) : (i += 1) {}
        } else {
            i += 1;
        }
        try out.append(arena, .{
            .start = @intCast(start),
            .end = @intCast(i),
            .text = line[start..i],
        });
    }
    return out.items;
}

pub fn wordDiff(
    arena: Allocator,
    old_line: []const u8,
    new_line: []const u8,
) Allocator.Error!WordDiffResult {
    const old_w = try tokenizeWords(arena, old_line);
    const new_w = try tokenizeWords(arena, new_line);
    const old_s = try arena.alloc([]const u8, old_w.len);
    for (old_w, 0..) |p, idx| old_s[idx] = p.text;
    const new_s = try arena.alloc([]const u8, new_w.len);
    for (new_w, 0..) |p, idx| new_s[idx] = p.text;
    const ops = try myersDiff(arena, old_s, new_s);
    var old_spans: std.ArrayList(WordSpan) = .empty;
    var new_spans: std.ArrayList(WordSpan) = .empty;
    var oi: usize = 0;
    var ni: usize = 0;
    for (ops) |op| {
        switch (op) {
            .equal => {
                try pushWordSpan(&old_spans, arena, old_w[oi].start, old_w[oi].end, false);
                try pushWordSpan(&new_spans, arena, new_w[ni].start, new_w[ni].end, false);
                oi += 1;
                ni += 1;
            },
            .delete => {
                try pushWordSpan(&old_spans, arena, old_w[oi].start, old_w[oi].end, true);
                oi += 1;
            },
            .insert => {
                try pushWordSpan(&new_spans, arena, new_w[ni].start, new_w[ni].end, true);
                ni += 1;
            },
        }
    }
    return .{ .old_spans = old_spans.items, .new_spans = new_spans.items };
}

fn pushWordSpan(
    list: *std.ArrayList(WordSpan),
    arena: Allocator,
    start: u32,
    end: u32,
    changed: bool,
) Allocator.Error!void {
    if (end <= start) return;
    if (list.items.len > 0) {
        const last = &list.items[list.items.len - 1];
        if (last.changed == changed and last.end == start) {
            last.end = end;
            return;
        }
    }
    try list.append(arena, .{ .start = start, .end = end, .changed = changed });
}

pub fn buildSplitRows(
    arena: Allocator,
    lines: []const DiffLine,
) Allocator.Error![]const SplitRow {
    var rows: std.ArrayList(SplitRow) = .empty;
    var i: usize = 0;
    while (i < lines.len) {
        if (lines[i].kind == .context) {
            const ln = lines[i];
            try rows.append(arena, .{
                .left = .{ .line_num = ln.old_line, .text = ln.text, .kind = .context },
                .right = .{ .line_num = ln.new_line, .text = ln.text, .kind = .context },
            });
            i += 1;
            continue;
        }
        const rem_start = i;
        while (i < lines.len and lines[i].kind == .removed) : (i += 1) {}
        const rem_end = i;
        const add_start = i;
        while (i < lines.len and lines[i].kind == .added) : (i += 1) {}
        const add_end = i;
        const rem_n = rem_end - rem_start;
        const add_n = add_end - add_start;
        const pair_n = @max(rem_n, add_n);
        for (0..pair_n) |k| {
            const left_ln: ?DiffLine = if (k < rem_n) lines[rem_start + k] else null;
            const right_ln: ?DiffLine = if (k < add_n) lines[add_start + k] else null;
            var wd: WordDiffResult = .{};
            if (left_ln != null and right_ln != null) {
                wd = try wordDiff(arena, left_ln.?.text, right_ln.?.text);
            }
            try rows.append(arena, .{
                .left = if (left_ln) |l| .{
                    .line_num = l.old_line,
                    .text = l.text,
                    .kind = .removed,
                    .word_spans = wd.old_spans,
                } else null,
                .right = if (right_ln) |r| .{
                    .line_num = r.new_line,
                    .text = r.text,
                    .kind = .added,
                    .word_spans = wd.new_spans,
                } else null,
            });
        }
    }
    return rows.items;
}

pub const DiffView = struct {
    mode: Mode = .split,
    diff: DiffResult = .{},
    split_rows: []const SplitRow = &.{},
    scroll_y: f32 = 0,
    font_size: f32 = 13,
    line_height: f32 = 20,
    char_width: f32 = 7.8,
    gutter_width: f32 = 44,
    background: Color = tokens.dark_theme.background,
    divider: Color = tokens.dark_theme.border,
    text_color: Color = tokens.dark_theme.text,
    gutter_fg: Color = tokens.dark_theme.dim,
    added_bg: Color = .{ 0.16, 0.56, 0.30, 0.18 },
    added_capsule: Color = .{ 0.22, 0.72, 0.40, 0.36 },
    removed_bg: Color = .{ 0.78, 0.20, 0.24, 0.18 },
    removed_capsule: Color = .{ 0.88, 0.28, 0.32, 0.38 },
    empty_bg: Color = .{ 1, 1, 1, 0.025 },

    pub fn prepare(
        dv: *DiffView,
        arena: Allocator,
        old_text: []const u8,
        new_text: []const u8,
    ) Allocator.Error!void {
        dv.diff = try computeDiff(arena, old_text, new_text);
        dv.split_rows = try buildSplitRows(arena, dv.diff.all_lines);
    }

    pub fn rowCount(dv: *const DiffView) usize {
        return switch (dv.mode) {
            .unified => dv.diff.all_lines.len,
            .split => dv.split_rows.len,
        };
    }

    pub fn customWidget(dv: *const DiffView) types.CustomWidget {
        return .{ .context = dv, .measure = measure, .draw = draw };
    }

    fn measure(raw: ?*const anyopaque, avail: [2]f32) [2]f32 {
        const dv: *const DiffView = @ptrCast(@alignCast(raw orelse return .{ 0, 0 }));
        const total_h = @as(f32, @floatFromInt(dv.rowCount())) * dv.line_height;
        const h = if (avail[1] > 0) @min(avail[1], total_h) else total_h;
        return .{ avail[0], @max(dv.line_height, h) };
    }

    fn draw(
        raw: ?*const anyopaque,
        p: *Painter,
        t: *Text,
        rect: Rect,
        _: types.State,
    ) void {
        const dv: *const DiffView = @ptrCast(@alignCast(raw orelse return));
        if (rect.w <= 0 or rect.h <= 0) return;
        p.group(0, rect, 0, .{ 1, 0, 0, 1, 0, 0 }, null);
        defer p.restore();
        const sq: @Vector(4, f32) = @splat(0);
        p.fill(rect, sq, dv.background);
        const rows = dv.rowCount();
        if (rows == 0 or dv.line_height <= 0) return;
        const top = @max(0.0, dv.scroll_y);
        const raw_first: usize = @intFromFloat(@floor(top / dv.line_height));
        const raw_last: usize = @intFromFloat(@ceil((top + rect.h) / dv.line_height));
        const first: usize = @min(rows, raw_first);
        const last: usize = @min(rows, raw_last + 1);
        switch (dv.mode) {
            .unified => drawUnified(dv, p, t, rect, first, last),
            .split => drawSplit(dv, p, t, rect, first, last),
        }
    }
};

fn drawUnified(
    dv: *const DiffView,
    p: *Painter,
    t: *Text,
    rect: Rect,
    first: usize,
    last: usize,
) void {
    const sq: @Vector(4, f32) = @splat(0);
    var num_buf: [16]u8 = undefined;
    const gw = dv.gutter_width;
    for (first..last) |idx| {
        const ln = dv.diff.all_lines[idx];
        const y = rect.y + @as(f32, @floatFromInt(idx)) * dv.line_height - dv.scroll_y;
        const row: Rect = .{ .x = rect.x, .y = y, .w = rect.w, .h = dv.line_height };
        if (ln.kind == .added) p.fill(row, sq, dv.added_bg);
        if (ln.kind == .removed) p.fill(row, sq, dv.removed_bg);
        const gs: text_mod.Style = .{
            .size = dv.font_size - 1,
            .color = dv.gutter_fg,
            .alignment = .end,
            .families = tokens.font.mono,
        };
        if (ln.old_line) |ol| {
            const s = std.fmt.bufPrint(&num_buf, "{d}", .{ol}) catch "";
            t.draw(s, .{ .x = rect.x + 2, .y = y, .w = gw - 6, .h = dv.line_height }, &gs);
        }
        if (ln.new_line) |nl| {
            const s = std.fmt.bufPrint(&num_buf, "{d}", .{nl}) catch "";
            t.draw(s, .{ .x = rect.x + gw + 2, .y = y, .w = gw - 6, .h = dv.line_height }, &gs);
        }
        const prefix: []const u8 = switch (ln.kind) {
            .context => " ",
            .added => "+",
            .removed => "-",
        };
        const ts: text_mod.Style = .{
            .size = dv.font_size,
            .color = dv.text_color,
            .families = tokens.font.mono,
        };
        const tx = rect.x + gw * 2 + 8;
        t.draw(prefix, .{ .x = tx, .y = y, .w = dv.char_width + 2, .h = dv.line_height }, &ts);
        t.draw(ln.text, .{
            .x = tx + dv.char_width * 1.5,
            .y = y,
            .w = @max(0, rect.x + rect.w - tx - dv.char_width * 1.5),
            .h = dv.line_height,
        }, &ts);
    }
}

fn drawSplit(
    dv: *const DiffView,
    p: *Painter,
    t: *Text,
    rect: Rect,
    first: usize,
    last: usize,
) void {
    const half = rect.w * 0.5;
    p.fill(.{ .x = rect.x + half, .y = rect.y, .w = 1, .h = rect.h }, @splat(0), dv.divider);
    for (first..last) |idx| {
        const row = dv.split_rows[idx];
        const y = rect.y + @as(f32, @floatFromInt(idx)) * dv.line_height - dv.scroll_y;
        const left_r: Rect = .{ .x = rect.x, .y = y, .w = half, .h = dv.line_height };
        const right_r: Rect = .{
            .x = rect.x + half + 1,
            .y = y,
            .w = half - 1,
            .h = dv.line_height,
        };
        drawSplitCell(dv, p, t, left_r, row.left);
        drawSplitCell(dv, p, t, right_r, row.right);
    }
}

fn drawSplitCell(
    dv: *const DiffView,
    p: *Painter,
    t: *Text,
    cell: Rect,
    side_opt: ?SplitSide,
) void {
    const sq: @Vector(4, f32) = @splat(0);
    const side = side_opt orelse {
        p.fill(cell, sq, dv.empty_bg);
        return;
    };
    if (side.kind == .added) p.fill(cell, sq, dv.added_bg);
    if (side.kind == .removed) p.fill(cell, sq, dv.removed_bg);
    var num_buf: [16]u8 = undefined;
    if (side.line_num) |num| {
        const gs: text_mod.Style = .{
            .size = dv.font_size - 1,
            .color = dv.gutter_fg,
            .alignment = .end,
            .families = tokens.font.mono,
        };
        const label = std.fmt.bufPrint(&num_buf, "{d}", .{num}) catch "";
        const gr: Rect = .{ .x = cell.x + 2, .y = cell.y, .w = dv.gutter_width - 8, .h = cell.h };
        t.draw(label, gr, &gs);
    }
    const tx = cell.x + dv.gutter_width + 6;
    const cap_color = if (side.kind == .added) dv.added_capsule else dv.removed_capsule;
    for (side.word_spans) |ws| {
        if (!ws.changed or ws.end <= ws.start) continue;
        const x = tx + @as(f32, @floatFromInt(ws.start)) * dv.char_width;
        const w = @as(f32, @floatFromInt(ws.end - ws.start)) * dv.char_width;
        const cap = Rect.overlap(cell, .{ .x = x, .y = cell.y + 2, .w = w, .h = cell.h - 4 });
        p.fill(cap, @splat(3), cap_color);
    }
    const ts: text_mod.Style = .{
        .size = dv.font_size,
        .color = dv.text_color,
        .families = tokens.font.mono,
    };
    t.draw(side.text, .{
        .x = tx,
        .y = cell.y,
        .w = @max(0, cell.x + cell.w - tx),
        .h = cell.h,
    }, &ts);
}

test "computeDiff produces accurate Myers edits, counts, and hunks" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const old_s = "a\nb\nc\nd\ne";
    const new_s = "a\nb\nX\nd\ne\nf";
    const res = try computeDiff(arena.allocator(), old_s, new_s);
    try std.testing.expectEqual(@as(u32, 2), res.added_count);
    try std.testing.expectEqual(@as(u32, 1), res.removed_count);
    try std.testing.expectEqual(@as(usize, 1), res.hunks.len);
    const same = try computeDiff(arena.allocator(), old_s, old_s);
    try std.testing.expectEqual(@as(usize, 0), same.hunks.len);
    try std.testing.expectEqual(@as(u32, 0), same.added_count);
}

test "wordDiff highlights changed words with rounded capsule byte ranges" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const wd = try wordDiff(arena.allocator(), "const count = 10;", "const total = 10;");
    var old_changed: usize = 0;
    var new_changed: usize = 0;
    for (wd.old_spans) |s| if (s.changed) {
        old_changed += 1;
        try std.testing.expectEqualStrings("count", "const count = 10;"[s.start..s.end]);
    };
    for (wd.new_spans) |s| if (s.changed) {
        new_changed += 1;
        try std.testing.expectEqualStrings("total", "const total = 10;"[s.start..s.end]);
    };
    try std.testing.expectEqual(@as(usize, 1), old_changed);
    try std.testing.expectEqual(@as(usize, 1), new_changed);
}

test "buildSplitRows pairs removed and added runs with inline word diffs" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var dv: DiffView = .{};
    try dv.prepare(arena.allocator(), "keep\nold val\nend", "keep\nnew val\nextra\nend");
    try std.testing.expectEqual(@as(usize, 4), dv.split_rows.len);
    try std.testing.expect(dv.split_rows[0].left != null and dv.split_rows[0].right != null);
    try std.testing.expectEqual(LineKind.removed, dv.split_rows[1].left.?.kind);
    try std.testing.expectEqual(LineKind.added, dv.split_rows[1].right.?.kind);
    try std.testing.expect(dv.split_rows[1].left.?.word_spans.len > 0);
    try std.testing.expect(dv.split_rows[2].left == null);
    try std.testing.expectEqual(LineKind.added, dv.split_rows[2].right.?.kind);
}
