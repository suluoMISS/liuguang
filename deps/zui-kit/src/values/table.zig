// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT

const std = @import("std");

const Allocator = std.mem.Allocator;

pub const desc = "_desc";

pub const State = struct {
    shown: ?u32 = null,
    sort: []const u8 = "",
    widths: []const f64 = &.{},
    order: []const u32 = &.{},
};

pub const Spec = struct {
    heads: []const []const u8,
    default_shown: u32,
    default_widths: []const f64,
    sortable: []const u8 = "",
    asc_only: []const []const u8 = &.{},
    min_widths: []const f64 = &.{},
    min_width: f64 = 44,
    max_width: f64 = 640,
};

pub const Outcome = enum { sort, layout, defaults };

pub fn arranged(arena: Allocator, spec: Spec, state: State) Allocator.Error![]u32 {
    const shown = state.shown orelse spec.default_shown;
    var order: std.ArrayList(u32) = try .initCapacity(arena, spec.heads.len);
    for (state.order) |each| if (each < spec.heads.len and
        (shown >> @as(u5, @intCast(each))) & 1 == 1 and
        std.mem.indexOfScalar(u32, order.items, each) == null)
        order.appendAssumeCapacity(each);
    for (0..spec.heads.len) |each| if ((shown >> @as(u5, @intCast(each))) & 1 == 1 and
        std.mem.indexOfScalar(u32, order.items, @intCast(each)) == null)
        order.appendAssumeCapacity(@intCast(each));
    return order.items;
}

pub fn isShown(spec: Spec, state: State, index: usize) bool {
    return ((state.shown orelse spec.default_shown) >> @as(u5, @intCast(index))) & 1 == 1;
}

pub fn widthOf(spec: Spec, state: State, index: usize) f64 {
    const widths = if (index < state.widths.len) state.widths else spec.default_widths;
    return widths[index];
}

pub fn minWidth(spec: Spec, index: usize) f64 {
    return if (index < spec.min_widths.len) spec.min_widths[index] else spec.min_width;
}

pub fn isSortable(spec: Spec, head: []const u8) bool {
    var tokens = std.mem.tokenizeScalar(u8, spec.sortable, ' ');
    while (tokens.next()) |name| if (std.mem.eql(u8, name, head)) return true;
    return false;
}

pub fn sortRank(spec: Spec, state: State, index: usize) i64 {
    const head = spec.heads[index];
    if (!isSortable(spec, head)) return 0;
    const sorted = if (state.sort.len == 0 and spec.sortable.len != 0)
        spec.heads[0]
    else
        state.sort;
    const cut = std.mem.cutSuffix(u8, sorted, desc);
    const by = cut orelse sorted;
    if (!std.mem.eql(u8, by, head)) return 1;
    return if (cut != null) 3 else 2;
}

pub fn apply(
    arena: Allocator,
    spec: Spec,
    state: *State,
    command: []const u8,
    named: []const u8,
) Allocator.Error!?Outcome {
    var words = std.mem.tokenizeScalar(u8, command, ' ');
    const verb = words.next() orelse return null;
    const slot = std.fmt.parseInt(usize, words.next() orelse "", 10) catch null;
    const amount = std.fmt.parseFloat(f64, words.rest()) catch 0;
    const order = try arranged(arena, spec, state.*);
    if (slot) |spot| if (spot >= order.len) return null;
    const picked: ?usize = if (slot) |spot| order[spot] else null;
    const index: usize = picked orelse for (spec.heads, 0..) |each, spot| {
        if (std.mem.eql(u8, each, named)) break spot;
    } else return null;
    const bit: u5 = @intCast(index);
    const reset = std.mem.eql(u8, verb, "reset");
    if (std.mem.eql(u8, verb, "toggle")) {
        state.shown = (state.shown orelse spec.default_shown) ^ (@as(u32, 1) << bit);
    } else if (std.mem.eql(u8, verb, "sort")) {
        const head = spec.heads[index];
        if (!isSortable(spec, head)) return null;
        const current = if (state.sort.len == 0) spec.heads[0] else state.sort;
        const asc_only = for (spec.asc_only) |one| {
            if (std.mem.eql(u8, one, head)) break true;
        } else false;
        const again = std.mem.eql(u8, current, head) and !asc_only;
        state.sort = if (again) try arena.print("{s}{s}", .{ head, desc }) else head;
        return .sort;
    } else if (std.mem.eql(u8, verb, "width") or reset) {
        const next = try arena.dupe(f64, spec.default_widths);
        const kept = @min(next.len, state.widths.len);
        @memcpy(next[0..kept], state.widths[0..kept]);
        const fitted = std.math.clamp(amount, minWidth(spec, index), spec.max_width);
        next[index] = if (reset) spec.default_widths[index] else fitted;
        state.widths = next;
    } else if (std.mem.eql(u8, verb, "move")) {
        const from = slot orelse return null;
        const bounded = if (std.math.isFinite(amount)) @max(amount, 0) else 0;
        const to = @min(std.math.lossyCast(usize, bounded), order.len - 1);
        if (to < from) std.mem.copyBackwards(u32, order[to + 1 .. from + 1], order[to..from]);
        if (to > from) std.mem.copyForwards(u32, order[from..to], order[from + 1 .. to + 1]);
        order[to] = @intCast(index);
        state.order = order;
    } else if (std.mem.eql(u8, verb, "defaults")) {
        state.* = .{ .sort = state.sort };
        return .defaults;
    } else return null;
    return .layout;
}

test "table column model arranges, sorts, resizes, reorders, toggles, and resets" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const spec: Spec = .{
        .heads = &.{ "title", "artist", "duration", "source" },
        .default_shown = 0b1111,
        .default_widths = &.{ 0, 160, 72, 64 },
        .sortable = "title artist source",
        .asc_only = &.{"source"},
        .min_widths = &.{ 140, 80, 52, 56 },
    };
    var state: State = .{};
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3 }, try arranged(a, spec, state));
    try testing.expectEqual(@as(i64, 2), sortRank(spec, state, 0));
    try testing.expectEqual(@as(i64, 1), sortRank(spec, state, 1));
    try testing.expectEqual(@as(i64, 0), sortRank(spec, state, 2));

    try testing.expectEqual(@as(?Outcome, .sort), try apply(a, spec, &state, "sort", "title"));
    try testing.expectEqualStrings("title_desc", state.sort);
    try testing.expectEqual(@as(i64, 3), sortRank(spec, state, 0));
    try testing.expectEqual(@as(?Outcome, .sort), try apply(a, spec, &state, "sort", "source"));
    try testing.expectEqualStrings("source", state.sort);
    try testing.expectEqual(@as(?Outcome, .sort), try apply(a, spec, &state, "sort", "source"));
    try testing.expectEqualStrings("source", state.sort);
    try testing.expectEqual(@as(?Outcome, null), try apply(a, spec, &state, "sort", "duration"));

    try testing.expectEqual(@as(?Outcome, .layout), try apply(a, spec, &state, "width 1 20", ""));
    try testing.expectEqual(@as(f64, 80), widthOf(spec, state, 1));
    try testing.expectEqual(@as(?Outcome, .layout), try apply(a, spec, &state, "reset 1", ""));
    try testing.expectEqual(@as(f64, 160), widthOf(spec, state, 1));

    try testing.expectEqual(@as(?Outcome, .layout), try apply(a, spec, &state, "move 2 0", ""));
    try testing.expectEqualSlices(u32, &.{ 2, 0, 1, 3 }, try arranged(a, spec, state));
    try testing.expectEqual(@as(?Outcome, .layout), try apply(a, spec, &state, "toggle", "artist"));
    try testing.expect(!isShown(spec, state, 1));
    try testing.expectEqualSlices(u32, &.{ 2, 0, 3 }, try arranged(a, spec, state));

    const reset = try apply(a, spec, &state, "defaults", "title");
    try testing.expectEqual(@as(?Outcome, .defaults), reset);
    try testing.expectEqual(@as(?u32, null), state.shown);
    try testing.expectEqual(@as(usize, 0), state.widths.len + state.order.len);
    try testing.expectEqualStrings("source", state.sort);
}
