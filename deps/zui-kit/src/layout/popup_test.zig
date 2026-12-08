// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const types = @import("../types.zig");
const units = @import("../units.zig");
const layout = @import("layout.zig");
const fixtures = @import("../fixtures.zig");

test "a popup pinned to the right of a bar button opens above it, ends at its right edge, fits" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const l = try layout.Layout.open(std.testing.allocator, undefined);
    defer l.close();
    l.screen = .{ .w = 1000, .h = 700 };
    const bar: types.Style = .{ .row = true, .width = 1000, .height = 100 };
    const space: types.Style = .{ .width = 700, .height = 36 };
    const tool: types.Style = .{ .width = 36, .height = 36 };
    const pinned: types.Style = .{ .inset = .{ null, 0, 0, 0 } };
    const body: types.Style = .{ .width = 288, .height = 120 };
    var all = [_]types.Node{
        fixtures.node("bar", .container, &bar),
        fixtures.node("space", .container, &space),
        fixtures.node("at", .container, &tool),
        fixtures.node("pop", fixtures.popup(true), &pinned),
        fixtures.node("body", .container, &body),
        fixtures.node("tail", .container, &tool),
    };
    const ends = [_]u32{ 6, 2, 5, 5, 5, 6 };
    const ups = [_]u32{ types.none, 0, 0, 2, 3, 0 };
    for (&all, ends, ups) |*n, end, up| {
        n.end = end;
        n.parent = up;
    }
    const area: units.Rect = .{ .x = 0, .y = 600, .w = 1000, .h = 100 };
    const task: layout.Arrange = .{ .scene = 1, .list = &all, .area = area, .now_ns = 0 };
    const boxes = l.arrange(arena.allocator(), task);
    try fixtures.expectRect(.{ .x = 700, .y = 600, .w = 36, .h = 36 }, boxes[2].rect);
    try fixtures.expectRect(.{ .x = 436, .y = 462, .w = 300, .h = 132 }, boxes[3].rect);
    try std.testing.expect(boxes[3].shown and boxes[3].layer >= 100000);
    try fixtures.expectRect(l.screen, boxes[3].clip);
}

test "a turned box gets its own frame that turns it clockwise about its centre" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const l = try layout.Layout.open(std.testing.allocator, undefined);
    defer l.close();
    const frame: types.Style = .{ .width = 200, .height = 100 };
    const art: types.Style = .{
        .width = 84,
        .height = 84,
        .inset = .{ null, null, -10, -18 },
        .rotation = 90,
    };
    const flat: types.Style = .{ .width = 84, .height = 84 };
    var all = [_]types.Node{
        fixtures.node("root", .container, &frame),
        fixtures.node("a", .container, &art),
        fixtures.node("b", .container, &flat),
    };
    all[0].end = 3;
    all[1].parent = 0;
    all[1].end = 2;
    all[2].parent = 0;
    all[2].end = 3;
    const area: units.Rect = .{ .x = 0, .y = 0, .w = 400, .h = 500 };
    const boxes = l.arrange(arena.allocator(), .{
        .scene = 1,
        .list = &all,
        .area = area,
        .now_ns = 0,
    });
    try fixtures.expectRect(.{ .x = 126, .y = 34, .w = 84, .h = 84 }, boxes[1].rect);
    try std.testing.expect(boxes[1].own != boxes[1].frame);
    const want = [6]f32{ 0, 1, -1, 0, 168, 76 };
    const got = l.frames(1)[boxes[1].own].pivot;
    for (want, got) |w, g| try std.testing.expectApproxEqAbs(w, g, 0.0001);
    try std.testing.expectEqual(boxes[2].frame, boxes[2].own);
}

test "a custom widget participates in layout measurement and variable-height window list" {
    const Custom = struct {
        fn measure(ctx: ?*const anyopaque, avail: [2]f32) [2]f32 {
            const h: *const f32 = @ptrCast(@alignCast(ctx.?));
            return .{ avail[0], h.* };
        }
        fn draw(
            _: ?*const anyopaque,
            _: *@import("../paint/paint.zig").Painter,
            _: *@import("../text/text.zig").Text,
            _: units.Rect,
            _: types.State,
        ) void {}
    };
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const l = try layout.Layout.open(std.testing.allocator, undefined);
    defer l.close();
    const h0: f32 = 40;
    const h1: f32 = 120;
    const h2: f32 = 60;
    var wl = @import("list.zig").flat(3, 0);
    wl.variable_height = true;
    wl.estimate = 30;
    const wrap: types.Style = .{ .width = 300, .height = 400, .scroll_y = true, .gap = 10 };
    const w0: types.Widget = .{
        .custom = .{ .context = &h0, .measure = Custom.measure, .draw = Custom.draw },
    };
    const w1: types.Widget = .{
        .custom = .{ .context = &h1, .measure = Custom.measure, .draw = Custom.draw },
    };
    const w2: types.Widget = .{
        .custom = .{ .context = &h2, .measure = Custom.measure, .draw = Custom.draw },
    };
    var all = [_]types.Node{
        fixtures.node("list", .{ .window_list = wl }, &wrap),
        fixtures.node("r0", w0, &fixtures.plain),
        fixtures.node("r1", w1, &fixtures.plain),
        fixtures.node("r2", w2, &fixtures.plain),
    };
    all[0].end = 4;
    for (all[1..], 0..) |*n, idx| {
        n.parent = 0;
        n.end = @intCast(idx + 2);
        n.row = idx;
    }
    const boxes = l.arrange(arena.allocator(), .{
        .scene = 1,
        .list = &all,
        .area = .{ .x = 0, .y = 0, .w = 300, .h = 400 },
        .now_ns = 0,
    });
    try fixtures.expectRect(.{ .x = 0, .y = 0, .w = 300, .h = 40 }, boxes[1].rect);
    try fixtures.expectRect(.{ .x = 0, .y = 50, .w = 300, .h = 120 }, boxes[2].rect);
    try fixtures.expectRect(.{ .x = 0, .y = 180, .w = 300, .h = 60 }, boxes[3].rect);
    try std.testing.expectApproxEqAbs(@as(f32, 240), boxes[0].content[1], 0.01);
}

fn adopt(all: []types.Node) void {
    all[0].end = @intCast(all.len);
    for (all[1..], 1..) |*n, idx| {
        n.parent = 0;
        n.end = @intCast(idx + 1);
    }
}

test "a centered column puts its child in the middle of both axes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const l = try layout.Layout.open(std.testing.allocator, undefined);
    defer l.close();
    const frame: types.Style = .{ .width = 200, .height = 100, .center = true };
    const inner: types.Style = .{ .width = 50, .height = 20 };
    var all = [_]types.Node{
        fixtures.node("root", .container, &frame),
        fixtures.node("a", .container, &inner),
    };
    adopt(&all);
    const boxes = l.arrange(arena.allocator(), .{
        .scene = 1,
        .list = &all,
        .area = .{ .x = 0, .y = 0, .w = 400, .h = 500 },
        .now_ns = 0,
    });
    try fixtures.expectRect(.{ .x = 75, .y = 40, .w = 50, .h = 20 }, boxes[1].rect);
}

test "a popup with a width takes its place in a centered row and opens there" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const l = try layout.Layout.open(std.testing.allocator, undefined);
    defer l.close();
    const frame: types.Style = .{ .row = true, .center = true, .width = 300, .height = 100 };
    const popup = fixtures.popup(true);
    const sized: types.Style = .{ .width = 100, .height = 0 };
    const space: types.Style = .{ .width = 60, .height = 20 };
    var all = [_]types.Node{
        fixtures.node("root", .container, &frame),
        fixtures.node("p", popup, &sized),
        fixtures.node("s", .container, &space),
    };
    adopt(&all);
    const boxes = l.arrange(arena.allocator(), .{
        .scene = 1,
        .list = &all,
        .area = .{ .x = 0, .y = 0, .w = 400, .h = 500 },
        .now_ns = 0,
    });
    try fixtures.expectRect(.{ .x = 70, .y = 50, .w = 232, .h = 12 }, boxes[1].rect);
}

test "a panel of a narrow button near the right edge ends at the right edge of the button" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const l = try layout.Layout.open(std.testing.allocator, undefined);
    defer l.close();
    const bar: types.Style = .{ .row = true, .width = 400, .height = 500 };
    const space: types.Style = .{ .width = 330, .height = 30 };
    const tool: types.Style = .{ .width = 30, .height = 30 };
    const pane: types.Style = .{ .inset = .{ 0, 30, null, null }, .width = 232, .height = 0 };
    var all = [_]types.Node{
        fixtures.node("root", .container, &bar),
        fixtures.node("space", .container, &space),
        fixtures.node("tool", .container, &tool),
        fixtures.node("pop", fixtures.popup(true), &pane),
    };
    const ends = [_]u32{ 4, 2, 4, 4 };
    const ups = [_]u32{ types.none, 0, 0, 2 };
    for (&all, ends, ups) |*n, end, up| {
        n.end = end;
        n.parent = up;
    }
    const boxes = l.arrange(arena.allocator(), .{
        .scene = 1,
        .list = &all,
        .area = .{ .x = 0, .y = 0, .w = 400, .h = 500 },
        .now_ns = 0,
    });
    try fixtures.expectRect(.{ .x = 128, .y = 30, .w = 232, .h = 12 }, boxes[3].rect);
    try std.testing.expectEqual(boxes[2].rect.x + boxes[2].rect.w, boxes[3].rect.x + 232);
}
