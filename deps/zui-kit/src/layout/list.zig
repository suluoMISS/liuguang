// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const types = @import("../types.zig");

pub const Geometry = struct {
    cols: u64 = 1,
    pitch: f32 = 0,
    total: u64 = 0,
    extent: f32 = 0,
    cell: f32 = 0,
};

pub const HeightCache = struct {
    count: usize = 0,
    default_pitch: f32 = 0,
    gap: f32 = 0,
    heights: []f32 = &.{},
    bit: []f64 = &.{},

    pub fn deinit(self: *HeightCache, gpa: std.mem.Allocator) void {
        if (self.heights.len != 0) gpa.free(self.heights);
        if (self.bit.len != 0) gpa.free(self.bit);
        self.* = .{};
    }

    pub fn reset(
        self: *HeightCache,
        gpa: std.mem.Allocator,
        total: u64,
        pitch: f32,
        gap: f32,
    ) void {
        const n: usize = @intCast(@min(total, 1_000_000));
        if (n == self.count and pitch == self.default_pitch and gap == self.gap) return;
        if (n > self.heights.len) {
            const nh = gpa.alloc(f32, n) catch return;
            const nb = gpa.alloc(f64, n + 1) catch {
                gpa.free(nh);
                return;
            };
            if (self.heights.len != 0) gpa.free(self.heights);
            if (self.bit.len != 0) gpa.free(self.bit);
            self.heights = nh;
            self.bit = nb;
        }
        self.count = n;
        self.default_pitch = pitch;
        self.gap = gap;
        @memset(self.heights[0..n], 0);
        @memset(self.bit[0 .. n + 1], 0);
    }

    pub fn setHeight(self: *HeightCache, index: u64, h: f32) void {
        if (index >= self.count) return;
        const i: usize = @intCast(index);
        const wanted = @max(0, h) + self.gap;
        const prev: f64 = if (self.heights[i] > 0) self.heights[i] else self.default_pitch;
        if (@abs(wanted - prev) < 0.01) return;
        self.heights[i] = wanted;
        const delta: f64 = @as(f64, wanted) - prev;
        var k: usize = i + 1;
        while (k <= self.count) : (k += k & (~k +% 1)) self.bit[k] += delta;
    }

    pub fn prefix(self: *const HeightCache, index: u64) f32 {
        const n: usize = @intCast(@min(index, self.count));
        var sum: f64 = @as(f64, @floatFromInt(n)) * self.default_pitch;
        var k: usize = n;
        while (k > 0) : (k -= k & (~k +% 1)) sum += self.bit[k];
        return @floatCast(@max(0, sum));
    }

    pub fn totalExtent(self: *const HeightCache) f32 {
        if (self.count == 0) return 0;
        return @max(0, self.prefix(self.count) - self.gap);
    }

    pub fn indexAt(self: *const HeightCache, offset: f32) u64 {
        if (self.count == 0 or offset <= 0) return 0;
        var lo: usize = 0;
        var hi: usize = self.count;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (self.prefix(mid + 1) <= offset) lo = mid + 1 else hi = mid;
        }
        return lo;
    }

    pub fn visible(self: *const HeightCache, from: f32, to: f32) [2]u64 {
        if (self.count == 0 or to <= 0) return .{ 0, 0 };
        const first = self.indexAt(from);
        const last = @min(self.indexAt(to) + 1, self.count);
        return .{ @min(first, self.count), @max(first, last) };
    }
};

pub const Fit = struct {
    gap: [2]f32,
    main: f32 = 0,
    cross: f32 = 0,
    room: f32,
    wrap: bool = false,
    grow: bool = false,
};

pub fn geometry(wl: *const types.WindowList, fit: Fit) Geometry {
    var cols: u64 = 1;
    var cell = fit.cross;
    if (fit.wrap and fit.cross > 0) {
        const room = fit.room + fit.gap[0];
        const fits: u64 = @intFromFloat(@max(0, @floor(room / (fit.cross + fit.gap[0]))));
        cols = if (wl.per_row > 0) wl.per_row else @max(1, fits);
        const spaces: f32 = @floatFromInt(cols - 1);
        const share = (fit.room - fit.gap[0] * spaces) / @as(f32, @floatFromInt(cols));
        if (fit.grow or wl.per_row > 0) cell = share;
    }
    const total = if (wl.rows > 0) @min(wl.total, @as(u64, wl.rows) * cols) else wl.total;
    const pitch = (if (fit.main > 0) fit.main else wl.estimate) + fit.gap[1];
    const lines: f32 = @floatFromInt((total + cols - 1) / cols);
    const extent = if (lines == 0) 0 else lines * pitch - fit.gap[1];
    return .{ .cols = cols, .pitch = pitch, .total = total, .extent = extent, .cell = cell };
}

pub fn start(g: Geometry, index: u64) f32 {
    return @as(f32, @floatFromInt(index / g.cols)) * g.pitch;
}

pub fn visible(g: Geometry, from: f32, to: f32) [2]u64 {
    if (g.pitch <= 0) return .{ 0, 0 };
    const first: u64 = @intFromFloat(@floor(@max(0, from) / g.pitch));
    const last: u64 = @intFromFloat(@ceil(@max(0, to) / g.pitch));
    return .{ @min(first * g.cols, g.total), @min(last * g.cols, g.total) };
}

test "the first layout of a grid gives per_row columns that fill the width" {
    const widths = [_]f32{ 1900, 1200 };
    const counts = [_]u32{ 8, 5, 12 };
    for (widths) |room| for (counts) |count| for ([_]f32{ 1, 150, 96 }) |stale| {
        const wl: types.WindowList = .{
            .generation = 1,
            .total = 100,
            .ranges = &.{},
            .estimate = 240,
            .rows = 0,
            .per_row = count,
            .anchor = null,
        };
        const g = geometry(&wl, .{
            .gap = @splat(24),
            .main = 240,
            .cross = stale,
            .room = room,
            .wrap = true,
        });
        try std.testing.expectEqual(@as(u64, count), g.cols);
        try std.testing.expectApproxEqAbs(
            room,
            g.cell * @as(f32, @floatFromInt(count)) + 24 * @as(f32, @floatFromInt(count - 1)),
            0.01,
        );
    };
}

test "a resize keeps the anchor item visible and no part edge starts a row" {
    for ([_]u32{ 8, 12 }) |count| {
        const wl: types.WindowList = .{
            .generation = 1,
            .total = 5000,
            .ranges = &.{},
            .estimate = 240,
            .rows = 0,
            .per_row = count,
            .anchor = null,
        };
        const g = geometry(&wl, .{
            .gap = @splat(24),
            .main = 240,
            .cross = 1,
            .room = 1200,
            .wrap = true,
        });
        const top = start(g, 950);
        const seen = visible(g, top, top + 700);
        try std.testing.expect(seen[0] <= 950 and 950 < seen[1]);
        try std.testing.expectEqual(@as(u64, 0), seen[0] % count);
        try std.testing.expectEqual(@as(u64, 0), seen[1] % count);
        try std.testing.expectEqual(start(g, 96 - 96 % count), start(g, 99));
        try std.testing.expectEqual(start(g, 100 - 100 % count), start(g, 100));
    }
}

pub fn flat(total: u64, rows: u32) types.WindowList {
    return .{
        .generation = 1,
        .total = total,
        .ranges = &.{},
        .estimate = 20,
        .rows = rows,
        .per_row = 0,
        .anchor = null,
    };
}

test "a single column takes its pitch from the row height and caps the rows" {
    const wl = flat(100, 10);
    const g = geometry(&wl, .{ .gap = @splat(4), .main = 30, .room = 500 });
    try std.testing.expectEqual(@as(u64, 1), g.cols);
    try std.testing.expectEqual(@as(u64, 10), g.total);
    try std.testing.expectEqual(@as(f32, 34), g.pitch);
    try std.testing.expectEqual(@as(f32, 336), g.extent);
    try std.testing.expectEqual(@as(f32, 102), start(g, 3));
}

test "a row without a height uses the estimate and an empty list has no extent" {
    const g = geometry(&flat(100, 0), .{ .gap = @splat(4), .room = 500 });
    try std.testing.expectEqual(@as(f32, 24), g.pitch);
    try std.testing.expectEqual(@as(f32, 2396), g.extent);
    const empty = geometry(&flat(0, 0), .{ .gap = @splat(4), .main = 30, .room = 500 });
    try std.testing.expectEqual(@as(f32, 0), empty.extent);
}

test "a wrapping grid counts columns with the column gap, steps rows by the row gap, grows cells" {
    const wl = flat(100, 0);
    const fixed = geometry(&wl, .{ .gap = .{ 10, 20 }, .cross = 100, .room = 350, .wrap = true });
    try std.testing.expectEqual(@as(u64, 3), fixed.cols);
    try std.testing.expectEqual(@as(f32, 100), fixed.cell);
    try std.testing.expectEqual(@as(f32, 40), fixed.pitch);
    try std.testing.expectEqual(@as(f32, 1340), fixed.extent);
    try std.testing.expectEqual(@as(f32, 80), start(fixed, 7));
    const grown = geometry(&wl, .{
        .gap = @splat(10),
        .cross = 100,
        .room = 350,
        .wrap = true,
        .grow = true,
    });
    try std.testing.expectEqual(@as(u64, 3), grown.cols);
    try std.testing.expectEqual(@as(f32, 110), grown.cell);
}

test "the visible range follows the offsets and stays inside the list" {
    const g = geometry(&flat(100, 10), .{ .gap = @splat(4), .main = 30, .room = 500 });
    try std.testing.expectEqual([2]u64{ 0, 3 }, visible(g, 0, 100));
    try std.testing.expectEqual([2]u64{ 1, 3 }, visible(g, 35, 70));
    try std.testing.expectEqual([2]u64{ 0, 1 }, visible(g, -50, 10));
    try std.testing.expectEqual([2]u64{ 0, 10 }, visible(g, 0, 100000));
    try std.testing.expectEqual([2]u64{ 0, 0 }, visible(.{}, 0, 100));
}

test "the rows built for a window list follow the view and not the length of the list" {
    const layout = @import("layout.zig");
    const fixtures = @import("../fixtures.zig");
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const wrap: types.Style = .{ .width = 200, .height = 400, .scroll_y = true };
    var built: [2]u64 = undefined;
    for ([_]u64{ 1_000, 100_000 }, &built) |total, *count| {
        const l = try layout.Layout.open(std.testing.allocator, undefined);
        defer l.close();
        var all = [_]types.Node{
            fixtures.node("wrap", .container, &wrap),
            fixtures.node("list", .{ .window_list = flat(total, 0) }, &.{ .full_width = true }),
        };
        all[0].end = 2;
        all[1].parent = 0;
        all[1].end = 2;
        const task: layout.Arrange = .{
            .scene = 1,
            .list = &all,
            .area = .{ .x = 0, .y = 0, .w = 400, .h = 500 },
            .now_ns = 0,
        };
        _ = l.arrange(arena.allocator(), task);
        l.scrollTo(1, "wrap", .{ 0, 10_000 }, 0);
        _ = l.arrange(arena.allocator(), task);
        const rows = l.rows(1, "list").?;
        try std.testing.expect(rows.first > 0 and rows.end > rows.first);
        count.* = rows.end - rows.first;
    }
    try std.testing.expectEqual(built[0], built[1]);
    try std.testing.expect(built[1] <= 3 * 400 / 20 + 4);
}

test "HeightCache tracks variable heights, prefix sums, and visible windows in O(log n)" {
    var hc: HeightCache = .{};
    defer hc.deinit(std.testing.allocator);
    hc.reset(std.testing.allocator, 1000, 44, 4);
    try std.testing.expectApproxEqAbs(@as(f32, 0), hc.prefix(0), 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 440), hc.prefix(10), 0.01);
    hc.setHeight(2, 120);
    hc.setHeight(5, 200);
    try std.testing.expectApproxEqAbs(@as(f32, 88), hc.prefix(2), 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 88 + 124), hc.prefix(3), 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 88 + 124 + 88 + 204), hc.prefix(6), 0.01);
    try std.testing.expectEqual(@as(u64, 2), hc.indexAt(150));
    try std.testing.expectEqual(@as(u64, 5), hc.indexAt(400));
    const vis = hc.visible(100, 450);
    try std.testing.expectEqual([2]u64{ 2, 6 }, vis);
    try std.testing.expectApproxEqAbs(@as(f32, 1000 * 44 + 80 + 160 - 4), hc.totalExtent(), 0.1);
}
