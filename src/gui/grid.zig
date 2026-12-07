// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");

pub const DEFAULT_ASPECT: f32 = 16.0 / 9.0;
pub const MIN_ASPECT: f32 = 0.4;
pub const MAX_ASPECT: f32 = 4.0;

pub const PlacedTile = struct {
    index: usize,
    col: i32,
    row: i32,
    col_span: i32,
    row_span: i32,
    x: f32,
    y: f32,
    width: f32,
    height: f32,
};

pub const EditorialLayout = struct {
    cols: i32 = 6,
    cell_w: i32 = 120,
    cell_h: i32 = 120,
    total_height: f32 = 0,
    tiles: std.ArrayList(PlacedTile) = .empty,
    /// Monotonic prefix maximum of (tile.y + tile.height) for O(log N) virtual slicing.
    prefix_max_bottom: std.ArrayList(f32) = .empty,

    pub fn deinit(self: *EditorialLayout, gpa: std.mem.Allocator) void {
        self.tiles.deinit(gpa);
        self.prefix_max_bottom.deinit(gpa);
    }

    /// O(log N) binary search returning `[first, end)` slice covering all tiles overlapping `[from_y, to_y]`.
    pub fn visibleRange(self: *const EditorialLayout, from_y: f32, to_y: f32) [2]usize {
        const items = self.tiles.items;
        const max_b = self.prefix_max_bottom.items;
        if (items.len == 0 or max_b.len != items.len or to_y < 0.0) return .{ 0, 0 };
        // First index with prefix_max_bottom[i] >= from_y
        var lo: usize = 0;
        var hi: usize = items.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (max_b[mid] < from_y) lo = mid + 1 else hi = mid;
        }
        const first = lo;
        // First index with tiles[i].y > to_y
        lo = first;
        hi = items.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (items[mid].y <= to_y) lo = mid + 1 else hi = mid;
        }
        return .{ first, lo };
    }
};

const Slot = [4]i32;
const Chapter = struct { rows: i32, slots: []const Slot };

const ch_a = [_]Slot{ .{ 0, 0, 3, 2 }, .{ 3, 0, 1, 1 }, .{ 4, 0, 2, 1 }, .{ 3, 1, 2, 2 }, .{ 5, 1, 1, 2 }, .{ 0, 2, 3, 1 } };
const ch_b = [_]Slot{ .{ 0, 0, 2, 1 }, .{ 2, 0, 4, 2 }, .{ 0, 1, 2, 1 }, .{ 0, 2, 2, 1 }, .{ 2, 2, 2, 1 }, .{ 4, 2, 2, 1 } };
const ch_c = [_]Slot{ .{ 0, 0, 2, 2 }, .{ 2, 0, 2, 1 }, .{ 4, 0, 2, 1 }, .{ 2, 1, 1, 1 }, .{ 3, 1, 3, 2 }, .{ 0, 2, 3, 1 } };
const ch_d = [_]Slot{ .{ 0, 0, 1, 2 }, .{ 1, 0, 1, 2 }, .{ 2, 0, 1, 1 }, .{ 3, 0, 1, 1 }, .{ 4, 0, 2, 1 }, .{ 2, 1, 2, 2 }, .{ 4, 1, 2, 2 }, .{ 0, 2, 2, 1 } };
const ch_e = [_]Slot{ .{ 0, 0, 4, 2 }, .{ 4, 0, 2, 1 }, .{ 4, 1, 1, 1 }, .{ 5, 1, 1, 1 } };
const tail_5 = [_]Slot{ .{ 0, 0, 3, 2 }, .{ 3, 0, 2, 1 }, .{ 5, 0, 1, 1 }, .{ 3, 1, 1, 1 }, .{ 4, 1, 2, 1 } };
const tail_3 = [_]Slot{ .{ 0, 0, 2, 1 }, .{ 2, 0, 2, 1 }, .{ 4, 0, 2, 1 } };
const tail_2 = [_]Slot{ .{ 0, 0, 3, 2 }, .{ 3, 0, 3, 2 } };
const tail_1 = [_]Slot{.{ 0, 0, 6, 2 }};

const ch_4a = [_]Slot{ .{ 0, 0, 2, 2 }, .{ 2, 0, 2, 1 }, .{ 2, 1, 1, 1 }, .{ 3, 1, 1, 1 }, .{ 0, 2, 4, 1 } };
const ch_4b = [_]Slot{ .{ 0, 0, 2, 1 }, .{ 2, 0, 2, 2 }, .{ 0, 1, 1, 1 }, .{ 1, 1, 1, 1 }, .{ 0, 2, 2, 1 }, .{ 2, 2, 2, 1 } };
const ch_4c = [_]Slot{ .{ 0, 0, 1, 2 }, .{ 1, 0, 3, 1 }, .{ 1, 1, 3, 1 } };
const tail_4_4 = [_]Slot{ .{ 0, 0, 2, 2 }, .{ 2, 0, 2, 1 }, .{ 2, 1, 1, 1 }, .{ 3, 1, 1, 1 } };
const tail_4_3 = [_]Slot{ .{ 0, 0, 2, 2 }, .{ 2, 0, 2, 1 }, .{ 2, 1, 2, 1 } };
const tail_4_2 = [_]Slot{ .{ 0, 0, 2, 1 }, .{ 2, 0, 2, 1 } };
const tail_4_1 = [_]Slot{.{ 0, 0, 4, 2 }};

pub fn clampAspect(a: f32) f32 {
    if (!std.math.isFinite(a) or a <= 0.0) return DEFAULT_ASPECT;
    return std.math.clamp(a, MIN_ASPECT, MAX_ASPECT);
}

fn pick6(rem: usize, portraits: usize, step: usize) Chapter {
    return switch (rem) {
        1 => .{ .rows = 2, .slots = &tail_1 },
        2 => .{ .rows = 2, .slots = &tail_2 },
        3 => .{ .rows = 1, .slots = &tail_3 },
        4 => .{ .rows = 2, .slots = &ch_e },
        5 => .{ .rows = 2, .slots = &tail_5 },
        6 => switch (step % 3) {
            0 => .{ .rows = 3, .slots = &ch_a },
            1 => .{ .rows = 3, .slots = &ch_c },
            else => .{ .rows = 3, .slots = &ch_b },
        },
        7 => .{ .rows = 3, .slots = &ch_a },
        else => if (portraits >= 2 and step % 3 == 1)
            .{ .rows = 3, .slots = &ch_d }
        else switch (step % 4) {
            0 => .{ .rows = 3, .slots = &ch_a },
            1 => .{ .rows = 3, .slots = &ch_d },
            2 => .{ .rows = 3, .slots = &ch_c },
            else => .{ .rows = 3, .slots = &ch_b },
        },
    };
}

fn pick4(rem: usize, portraits: usize, step: usize) Chapter {
    return switch (rem) {
        1 => .{ .rows = 2, .slots = &tail_4_1 },
        2 => .{ .rows = 1, .slots = &tail_4_2 },
        3 => .{ .rows = 2, .slots = &tail_4_3 },
        4 => .{ .rows = 2, .slots = &tail_4_4 },
        5 => .{ .rows = 3, .slots = &ch_4a },
        else => if (portraits >= 1 and step % 3 == 2)
            .{ .rows = 2, .slots = &ch_4c }
        else if (step % 2 == 0)
            .{ .rows = 3, .slots = &ch_4a }
        else
            .{ .rows = 3, .slots = &ch_4b },
    };
}

/// Exact 1:1 port of grid.rs::plan_editorial (zero-hole Mondrian tile wall).
pub fn planEditorial(gpa: std.mem.Allocator, aspects: []const f32, avail_w: i32, card_size: i32, gap: i32) !EditorialLayout {
    const width = @max(avail_w, 1);
    const g = @max(gap, 0);
    const cols: i32 = if (width < 620 or card_size >= 300) 4 else 6;
    const cell_w: i32 = @max(@divTrunc(width - g * (cols - 1), cols), 64);
    const ratio: f32 = if (cols == 6) blk: {
        const t = (@as(f32, @floatFromInt(std.math.clamp(card_size, 160, 280))) - 160.0) / 120.0;
        break :blk 0.82 + t * 0.30;
    } else blk: {
        const t = (@as(f32, @floatFromInt(std.math.clamp(card_size, 160, 360))) - 160.0) / 200.0;
        break :blk 0.78 + t * 0.30;
    };
    const cell_h: i32 = @max(@as(i32, @intFromFloat(@round(@as(f32, @floatFromInt(cell_w)) * ratio))), 64);

    var layout: EditorialLayout = .{ .cols = cols, .cell_w = cell_w, .cell_h = cell_h, .total_height = 0 };
    if (aspects.len == 0) return layout;

    var cursor: usize = 0;
    var row_offset: i32 = 0;
    var step: usize = 0;

    while (cursor < aspects.len) {
        const rem = aspects.len - cursor;
        const win_end = @min(cursor + 8, aspects.len);
        var portraits: usize = 0;
        for (aspects[cursor..win_end]) |a| {
            if (clampAspect(a) < 0.85) portraits += 1;
        }
        const ch = if (cols == 6) pick6(rem, portraits, step) else pick4(rem, portraits, step);
        const count = @min(ch.slots.len, rem);

        var order: [8]usize = undefined;
        for (0..count) |i| order[i] = i;
        // Sort slots by aspect extremity (descending |ln(w/h)|)
        var i: usize = 0;
        while (i < count) : (i += 1) {
            var j = i + 1;
            while (j < count) : (j += 1) {
                const sa = ch.slots[order[i]];
                const sb = ch.slots[order[j]];
                const ra = @abs(@log(@as(f32, @floatFromInt(sa[2] * cell_w)) / @as(f32, @floatFromInt(@max(sa[3] * cell_h, 1)))));
                const rb = @abs(@log(@as(f32, @floatFromInt(sb[2] * cell_w)) / @as(f32, @floatFromInt(@max(sb[3] * cell_h, 1)))));
                if (rb > ra) std.mem.swap(usize, &order[i], &order[j]);
            }
        }

        var used: [8]bool = @splat(false);
        var assigned: [8]usize = @splat(0);
        for (order[0..count]) |sidx| {
            const sl = ch.slots[sidx];
            const sr = @as(f32, @floatFromInt(sl[2] * cell_w)) / @as(f32, @floatFromInt(@max(sl[3] * cell_h, 1)));
            var best_local: usize = 0;
            var best_cost: f32 = std.math.inf(f32);
            for (0..count) |li| {
                if (used[li]) continue;
                const ia = clampAspect(aspects[cursor + li]);
                const cost = @abs(@log(ia / sr));
                if (cost < best_cost) {
                    best_cost = cost;
                    best_local = li;
                }
            }
            used[best_local] = true;
            assigned[sidx] = cursor + best_local;
        }

        for (ch.slots[0..count], 0..) |sl, sidx| {
            const c0 = sl[0];
            const r0 = row_offset + sl[1];
            const cw = sl[2];
            const rh = sl[3];
            const tw = cw * cell_w + (cw - 1) * g;
            const th = rh * cell_h + (rh - 1) * g;
            const px: f32 = @floatFromInt(c0 * (cell_w + g));
            const py: f32 = @floatFromInt(r0 * (cell_h + g));
            try layout.tiles.append(gpa, .{
                .index = assigned[sidx],
                .col = c0,
                .row = r0,
                .col_span = cw,
                .row_span = rh,
                .x = px,
                .y = py,
                .width = @floatFromInt(tw),
                .height = @floatFromInt(th),
            });
        }
        cursor += count;
        row_offset += ch.rows;
        step += 1;
    }
    layout.total_height = @floatFromInt(@max(0, row_offset * cell_h + (row_offset - 1) * g));
    std.mem.sort(PlacedTile, layout.tiles.items, {}, struct {
        fn lt(_: void, a: PlacedTile, b: PlacedTile) bool {
            return if (a.y != b.y) a.y < b.y else a.x < b.x;
        }
    }.lt);
    try layout.prefix_max_bottom.ensureTotalCapacity(gpa, layout.tiles.items.len);
    var running_max: f32 = 0.0;
    for (layout.tiles.items) |t| {
        running_max = @max(running_max, t.y + t.height);
        layout.prefix_max_bottom.appendAssumeCapacity(running_max);
    }
    return layout;
}

test "editorial grid 13 items zero overlap" {
    const gpa = std.testing.allocator;
    const aspects = [_]f32{ 1.77, 1.77, 1.0, 1.5, 0.7, 1.77, 1.77, 0.8, 1.77, 1.77, 1.0, 1.77, 1.77 };
    var lay = try planEditorial(gpa, &aspects, 873, 240, 3);
    defer lay.deinit(gpa);
    try std.testing.expectEqual(@as(i32, 6), lay.cols);
    try std.testing.expectEqual(@as(i32, 143), lay.cell_w);
    try std.testing.expectEqual(@as(i32, 146), lay.cell_h);
    try std.testing.expectEqual(@as(usize, 13), lay.tiles.items.len);
}

test "editorial visibleRange matches brute-force overlap across 300 tiles" {
    const gpa = std.testing.allocator;
    var aspects: [300]f32 = undefined;
    for (&aspects, 0..) |*a, i| a.* = switch (i % 4) {
        0 => 16.0 / 9.0,
        1 => 0.7,
        2 => 1.0,
        else => 2.1,
    };
    var lay = try planEditorial(gpa, &aspects, 1080, 220, 3);
    defer lay.deinit(gpa);
    for ([_][2]f32{ .{ 0, 600 }, .{ 1200, 2100 }, .{ 4500, 5600 }, .{ lay.total_height - 400, lay.total_height + 200 } }) |win| {
        const range = lay.visibleRange(win[0], win[1]);
        var got: usize = 0;
        for (lay.tiles.items[range[0]..range[1]]) |t| {
            if (t.y + t.height >= win[0] and t.y <= win[1]) got += 1;
        }
        var expected: usize = 0;
        for (lay.tiles.items) |t| {
            if (t.y + t.height >= win[0] and t.y <= win[1]) expected += 1;
        }
        try std.testing.expectEqual(expected, got);
        try std.testing.expect(range[1] - range[0] < 64);
    }
}
