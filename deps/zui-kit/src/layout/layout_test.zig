// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const types = @import("../types.zig");
const fixtures = @import("../fixtures.zig");
const list = @import("list.zig");
const layout = @import("layout.zig");
const Allocator = std.mem.Allocator;
const Rect = types.Rect;
const Node = types.Node;
const Layout = layout.Layout;
const Box = layout.Box;
const Frame = layout.Frame;
const Arrange = layout.Arrange;
const Entry = layout.Entry;
const Ctx = layout.Ctx;
const hash = layout.hash;
const current = layout.current;
const absolute = layout.absolute;
const shiftLine = layout.shiftLine;
const skipped = layout.skipped;
const orderBefore = layout.orderBefore;
const tagOf = layout.tagOf;

test "an empty text in a grid tile keeps its line and one outside a grid is skipped" {
    const base = fixtures.node("", .{ .text = "" }, &fixtures.plain);
    const grid = fixtures.node("g", .{ .window_list = list.flat(9, 0) }, &fixtures.plain);
    var all = [_]Node{ grid, fixtures.node("t", .container, &fixtures.plain), base };
    all[1].parent = 0;
    all[2].parent = 1;
    try std.testing.expect(skipped(&all, 2));
    all[0].widget.window_list.per_row = 1;
    try std.testing.expect(!skipped(&all, 2));
}

test "an empty growing text in a row keeps its column" {
    const row: types.Style = .{ .row = true };
    const grown: types.Style = .{ .grow = 1 };
    const base = fixtures.node("", .{ .text = "" }, &fixtures.plain);
    var all = [_]Node{ base, base, base, base };
    for (all[1..]) |*one| one.parent = 0;
    all[0].style = &row;
    all[1].style = &grown;
    all[2].style = &grown;
    all[3].label = "x";
    try std.testing.expect(!skipped(&all, 1));
    all[2].parent = 1;
    try std.testing.expect(skipped(&all, 2));
    try std.testing.expect(!skipped(&all, 3));
}

test "a three-section bar keeps its centered track and edge bounds at 2560 and 1280 px" {
    const W = struct { bar: f32, lead: f32, label: f32, mid: f32, center: f32, tail: f32 };
    const track_limit = 520;
    const parents = [_]u32{ 0, 0, 2, 3, 2, 2, 0, 7, 8, 8, 10, 10, 10, 7, 14, 14, 14, 17, 17 };
    for ([_]W{
        .{ .bar = 2560, .lead = 674, .label = 120, .mid = 1778, .center = 1028, .tail = 742 },
        .{ .bar = 1280, .lead = 297, .label = 900, .mid = 875, .center = 502, .tail = 365 },
    }) |w| {
        const bar_s: types.Style = .{
            .row = true,
            .wrap = true,
            .gap = 16,
            .padding = .{ 16, 8 },
            .height = 64,
            .width = w.bar,
        };
        const track_s: types.Style = .{
            .row = true,
            .center = true,
            .full_width = true,
            .gap = 8,
            .height = 14,
            .max_width = track_limit,
        };
        const styles = [_]types.Style{
            bar_s,
            .{ .width = 44, .height = 44 },
            .{ .row = true, .center = true, .gap = 8, .height = 64, .width = w.lead },
            .{ .clip = true },
            .{ .height = 16, .width = w.label },
            .{ .width = 38, .height = 39 },
            .{ .grow = 1 },
            .{ .row = true, .center = true, .wrap = true, .gap = 8, .width = w.mid },
            .{ .center = true, .gap = 4, .width = w.center },
            .{ .row = true, .center = true, .full_width = true, .gap = 14, .height = 32 },
            track_s,
            .{ .width = 34, .height = 16 },
            .{ .grow = 1, .height = 16 },
            .{ .width = 34, .height = 16 },
            .{ .row = true, .center = true, .gap = 4, .height = 64, .width = w.tail },
            .{ .grow = 1 },
            .{ .width = 30, .height = 30 },
            .{ .row = true, .center = true, .gap = 4, .height = 30 },
            .{ .width = 30, .height = 30 },
            .{ .width = 84, .height = 30 },
        };
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
        defer dropScenes(&l);
        var all: [styles.len]Node = undefined;
        for (&all, &styles, 0..) |*one, *look, at| {
            one.* = fixtures.node("", .container, look);
            one.end = @intCast(at + 1);
        }
        for (all[1..], parents) |*one, parent| one.parent = parent;
        var back = all.len - 1;
        while (back > 0) : (back -= 1) {
            const above = &all[all[back].parent];
            above.end = @max(above.end, all[back].end);
        }
        const boxes = l.arrange(arena.allocator(), .{
            .scene = 1,
            .list = &all,
            .area = .{ .x = 0, .y = 0, .w = w.bar, .h = 64 },
            .now_ns = 0,
        });
        const lead = boxes[2].rect;
        const label = boxes[3].rect;
        const action = boxes[5].rect;
        const rail = boxes[10].rect;
        const prefix = boxes[11].rect;
        const slider = boxes[12].rect;
        const last = boxes[19].rect;
        const centred: Rect = .{ .x = rail.x + 42, .y = rail.y, .w = rail.w - 84, .h = 16 };
        try std.testing.expect(slider.w <= track_limit);
        try fixtures.expectRect(centred, slider);
        try std.testing.expect(slider.x - (prefix.x + prefix.w) <= 12);
        try std.testing.expect(action.x - (label.x + label.w) <= 16);
        try std.testing.expect(action.x + action.w <= lead.x + lead.w + 0.001);
        try std.testing.expectApproxEqAbs(w.bar - 16, last.x + last.w, 0.001);
    }
}

test "a thumb takes the box of the active node of its parent" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    const slide: types.Paint = .{ .thumb = true };
    const styles = [_]types.Style{
        .{ .row = true, .padding = .{ 3, 3 }, .width = 200, .height = 34 },
        .{ .paint = &slide },
        .{ .row = true },
        .{ .width = 40, .height = 28 },
        .{ .width = 60, .height = 28 },
    };
    var all: [styles.len]Node = undefined;
    const up = [_]u32{ types.none, 0, 0, 2, 2 };
    const ends = [_]u32{ 5, 2, 5, 4, 5 };
    for (&all, &styles, up, ends) |*one, *look, p, e| {
        one.* = fixtures.node("", .container, look);
        one.parent = p;
        one.end = e;
    }
    all[4].active = true;
    const boxes = l.arrange(arena.allocator(), .{
        .scene = 1,
        .list = &all,
        .area = .{ .x = 0, .y = 0, .w = 200, .h = 34 },
        .now_ns = 0,
    });
    try fixtures.expectRect(boxes[4].rect, boxes[1].rect);
    try std.testing.expectApproxEqAbs(@as(f32, 43), boxes[1].rect.x, 0.001);
    try std.testing.expect(absolute(&styles[1]));
}

test "a hovered list does not light the reveal nodes of its rows" {
    const window: types.WindowList = .{
        .generation = 1,
        .total = 2,
        .ranges = &.{},
        .estimate = 40,
        .rows = 0,
        .per_row = 1,
        .anchor = null,
    };
    var all: [5]Node = undefined;
    const ends = [_]u32{ 5, 3, 3, 5, 5 };
    const ups = [_]u32{ types.none, 0, 1, 0, 3 };
    for (&all, ends, ups, 0..) |*n, end, up, at| {
        const w: types.Widget = if (at == 0) .{ .window_list = window } else .container;
        n.* = fixtures.node("x", w, &fixtures.plain);
        n.end, n.parent = .{ end, up };
    }
    var c: Ctx = undefined;
    c.all = &all;
    c.hover = 0;
    try std.testing.expect(!c.hovered(2, true) and !c.hovered(4, true));
    c.hover = 1;
    try std.testing.expect(c.hovered(2, true) and !c.hovered(4, true));
    c.hover = 3;
    try std.testing.expect(c.hovered(4, true) and !c.hovered(2, true));
}

test "a hovered popup does not light the reveal plates of its rows and a hovered row press does" {
    var all = [_]Node{
        fixtures.node("menu", fixtures.popup(true), &fixtures.plain),
        fixtures.node("menu/row", .container, &fixtures.plain),
        fixtures.node("menu/row/hover", .container, &fixtures.plain),
        fixtures.button("menu/row/press"),
    };
    adopt(&all);
    all[1].end = 4;
    for (all[2..]) |*part| part.parent = 1;
    var c: Ctx = undefined;
    c.all = &all;
    c.hover = 0;
    try std.testing.expect(!c.hovered(2, true));
    c.hover = 3;
    try std.testing.expect(c.hovered(2, true));
}

test "the intersection of two rects is their common part and never negative" {
    const a: Rect = .{ .x = 0, .y = 0, .w = 10, .h = 10 };
    const cases = [_][2]Rect{
        .{ .{ .x = 5, .y = 5, .w = 10, .h = 10 }, .{ .x = 5, .y = 5, .w = 5, .h = 5 } },
        .{ .{ .x = 2, .y = 3, .w = 4, .h = 5 }, .{ .x = 2, .y = 3, .w = 4, .h = 5 } },
        .{ .{ .x = 20, .y = 20, .w = 5, .h = 5 }, .{ .x = 20, .y = 20, .w = 0, .h = 0 } },
    };
    for (cases) |case| try fixtures.expectRect(case[1], a.overlap(case[0]));
}

test "a line shift moves only the listed frames" {
    var frames = [_]Rect{ .{ .x = 1 }, .{ .x = 2 }, .{ .x = 3 } };
    shiftLine(&frames, &[_]u32{ 0, 2 }, 5);
    try std.testing.expectEqual(@as(f32, 6), frames[0].x);
    try std.testing.expectEqual(@as(f32, 2), frames[1].x);
    try std.testing.expectEqual(@as(f32, 8), frames[2].x);
}

test "children sort by their order and a popup node is skipped" {
    const popup = fixtures.popup(false);
    var all = [_]Node{
        fixtures.node("a", .container, &fixtures.plain),
        fixtures.node("b", .container, &fixtures.plain),
        fixtures.node("c", popup, &fixtures.plain),
    };
    all[0].order = 3;
    all[1].order = 1;
    all[2].order = 2;
    var kids = [_]u32{ 0, 1, 2 };
    std.sort.insertion(u32, &kids, @as([]const Node, &all), orderBefore);
    try std.testing.expectEqualSlices(u32, &[_]u32{ 1, 2, 0 }, &kids);
    try std.testing.expect(!skipped(&all, 0));
    try std.testing.expect(skipped(&all, 2));
}

test "a child without an order keeps its place and its ordered siblings sort around it" {
    var all = [_]Node{
        fixtures.node("lead", .container, &fixtures.plain),
        fixtures.node("late", .container, &fixtures.plain),
        fixtures.node("early", .container, &fixtures.plain),
        fixtures.node("tail", .container, &fixtures.plain),
    };
    for (&all, [_]i64{ -1, 2, 1, -1 }) |*node, order| node.order = order;
    var kids = [_]u32{ 0, 1, 2, 3 };
    std.sort.insertion(u32, &kids, @as([]const Node, &all), orderBefore);
    try std.testing.expectEqualSlices(u32, &[_]u32{ 0, 2, 1, 3 }, &kids);
}

test "a plain style is not absolute and a position or an inset makes it absolute" {
    const placed: types.Style = .{ .position = .{ 1, 2 } };
    const inset: types.Style = .{ .inset = .{ 0, null, null, null } };
    try std.testing.expect(!absolute(&fixtures.plain));
    try std.testing.expect(absolute(&placed));
    try std.testing.expect(absolute(&inset));
}

test "a wheel notch scrolls an eighth of the view and notches glide on from the current speed" {
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    try l.scenes.put(l.gpa, 1, .{});
    const list_key = hash(0, "list");
    try l.scenes.getPtr(1).?.map.put(l.gpa, list_key, .{
        .view = .{ 0, 800 },
        .limit = .{ 0, 10000 },
    });
    const e = l.find(1, "list").?;
    const ms = std.time.ns_per_ms;
    try std.testing.expect(l.scrollBy(1, "list", .{ 0, 15 }, .{ 0, 1 }, 0));
    try std.testing.expectEqual(100, e.glide[1].to);
    try std.testing.expect(l.stale);
    const early = e.glide[1].get(40).value;
    try std.testing.expectApproxEqAbs(100 * (1 - @exp(-1.0)), early, 0.01);
    const before = e.glide[1].get(35).velocity;
    try std.testing.expect(l.scrollBy(1, "list", .{ 0, 15 }, .{ 0, 1 }, 35 * ms));
    try std.testing.expectEqual(200, e.glide[1].to);
    try std.testing.expect(e.glide[1].get(35).velocity > 2 * before);
    current(e, 385);
    try std.testing.expect(e.glide[1].get(735).done);
    try std.testing.expectEqual(200, e.scroll[1]);
    try std.testing.expect(l.scrollBy(1, "list", .{ 0, 15 }, null, 800 * ms));
    try std.testing.expectEqual(215, e.scroll[1]);
}

test "a scroll inside the built reach slides the content on the GPU without a rebuild" {
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    try l.scenes.put(l.gpa, 1, .{});
    const built: Entry = .{
        .view = .{ 0, 800 },
        .limit = .{ 0, 10000 },
        .base = .{ 0, 1000 },
        .scroll = .{ 0, 1000 },
        .reach = .{ .{ 0, 0 }, .{ 200, 1800 } },
        .pace = .{ 0, 0.1 },
        .tags = .{ 7, 8 },
    };
    try l.scenes.getPtr(1).?.map.put(l.gpa, hash(0, "list"), built);
    try std.testing.expect(l.scrollBy(1, "list", .{ 0, 300 }, null, 0));
    try std.testing.expect(!l.stale);
    try std.testing.expectEqual(@as(usize, 2), l.motions.items.len);
    try std.testing.expectEqual([2]f32{ 0, -300 }, l.motions.items[0].to);
    try std.testing.expectEqual([2]f32{ 0, 30 }, l.motions.items[1].to);
    const frame: Frame = .{ .tag = 7, .parent = types.none, .node = 0, .scroll = true };
    const owner = fixtures.node("list", .container, &fixtures.plain);
    try std.testing.expectEqual([2]f32{ 0, -300 }, l.drift(1, frame, &owner, 0));
    try std.testing.expect(l.scrollBy(1, "list", .{ 0, 900 }, null, 0));
    try std.testing.expect(l.stale);
}

fn dropScenes(l: *Layout) void {
    var it = l.scenes.valueIterator();
    while (it.next()) |sc| l.release(sc);
    l.scenes.deinit(l.gpa);
    l.motions.deinit(l.gpa);
}

fn arranged(l: *Layout, arena: Allocator, all: []const Node) []const Box {
    return l.arrange(arena, .{
        .scene = 1,
        .list = all,
        .area = .{ .x = 0, .y = 0, .w = 400, .h = 500 },
        .now_ns = 0,
    });
}

fn adopt(all: []Node) void {
    all[0].end = @intCast(all.len);
    for (all[1..], 1..) |*kid, n| {
        kid.parent = 0;
        kid.end = @intCast(n + 1);
    }
}

test "a column places its fixed children one under the other with the gap and the padding" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    const column: types.Style = .{ .width = 200, .height = 300, .gap = 10, .padding = .{ 5, 5 } };
    const wide: types.Style = .{ .width = 100, .height = 40 };
    const mid: types.Style = .{ .width = 60, .height = 30 };
    const slim: types.Style = .{ .width = 80, .height = 20 };
    var all = [_]Node{
        fixtures.node("root", .container, &column), fixtures.node("a", .container, &wide),
        fixtures.node("b", .container, &mid),       fixtures.node("c", .container, &slim),
    };
    adopt(&all);
    const boxes = arranged(&l, arena.allocator(), &all);
    try fixtures.expectRect(.{ .x = 0, .y = 0, .w = 200, .h = 300 }, boxes[0].rect);
    try fixtures.expectRect(.{ .x = 5, .y = 5, .w = 100, .h = 40 }, boxes[1].rect);
    try fixtures.expectRect(.{ .x = 5, .y = 55, .w = 60, .h = 30 }, boxes[2].rect);
    try fixtures.expectRect(.{ .x = 5, .y = 95, .w = 80, .h = 20 }, boxes[3].rect);
    try std.testing.expectEqual([2]f32{ 110, 120 }, boxes[0].content);
    try std.testing.expect(boxes[1].shown and boxes[2].shown and boxes[3].shown);
}

test "a box with a focus width takes it while a node inside it has the focus" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    defer l.gpa.free(l.focus.id);
    const frame: types.Style = .{ .width = 400, .height = 100 };
    const box: types.Style = .{ .width = 300, .focus_width = 340, .height = 32 };
    const field: types.Style = .{ .width = 100, .height = 20 };
    var all = [_]Node{
        fixtures.node("root", .container, &frame),  fixtures.node("search", .container, &box),
        fixtures.node("query", .container, &field),
    };
    adopt(&all);
    all[1].end = 3;
    all[2].parent = 1;
    try std.testing.expectEqual(300, arranged(&l, arena.allocator(), &all)[1].rect.w);
    l.mark(&l.focus, 1, "query");
    try std.testing.expectEqual(1, l.focus.scene);
    try std.testing.expectEqualStrings("query", l.focus.id);
    const held = l.focus.id.ptr;
    l.mark(&l.focus, 1, "query");
    try std.testing.expectEqual(held, l.focus.id.ptr);
    try std.testing.expectEqual(340, arranged(&l, arena.allocator(), &all)[1].rect.w);
    l.mark(&l.focus, 1, null);
    try std.testing.expectEqualStrings("", l.focus.id);
    try std.testing.expectEqualStrings("", l.hover.id);
    try std.testing.expectEqual(300, arranged(&l, arena.allocator(), &all)[1].rect.w);
}

test "an absolute child takes its position and leaves the flow alone" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    const frame: types.Style = .{ .width = 200, .height = 100 };
    const flowing: types.Style = .{ .width = 50, .height = 20 };
    const pinned: types.Style = .{ .position = .{ 7, 9 }, .width = 10, .height = 10 };
    const away: types.Style = .{ .position = .{ 450, 9 }, .width = 10, .height = 10 };
    var all = [_]Node{
        fixtures.node("root", .container, &frame), fixtures.node("a", .container, &flowing),
        fixtures.node("b", .container, &pinned),   fixtures.node("c", .container, &away),
    };
    adopt(&all);
    const boxes = arranged(&l, arena.allocator(), &all);
    try fixtures.expectRect(.{ .x = 0, .y = 0, .w = 50, .h = 20 }, boxes[1].rect);
    try fixtures.expectRect(.{ .x = 7, .y = 9, .w = 10, .h = 10 }, boxes[2].rect);
    try std.testing.expect(boxes[2].shown);
    try std.testing.expect(!boxes[3].shown);
}

test "a root with a position, as the option menu under its opener, is placed at that position" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    const menu: types.Style = .{ .position = .{ 220, 54 }, .width = 180, .height = 60 };
    var all = [_]Node{fixtures.node("overlay", .container, &menu)};
    adopt(&all);
    const boxes = arranged(&l, arena.allocator(), &all);
    try fixtures.expectRect(.{ .x = 220, .y = 54, .w = 180, .h = 60 }, boxes[0].rect);
    try std.testing.expect(boxes[0].shown);
}

test "a sticky band is placed clear until its mark scrolls out and stays above tooltip text" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    const tipped: types.Paint = .{ .tooltip = true };
    const over: types.Paint = .{ .z_index = 5 };
    const stick: types.Sticky = .{ .top = 0, .reveal_after = "mark" };
    const frame: types.Style = .{ .width = 200, .height = 100, .scroll_y = true };
    const mark: types.Style = .{ .inset = .{ 0, 0, null, null }, .height = 4 };
    const band: types.Style = .{ .width = 200, .height = 20, .sticky = stick, .paint = &over };
    const tall: types.Style = .{ .width = 200, .height = 400, .paint = &tipped };
    var all = [_]Node{
        fixtures.node("root", .container, &frame), fixtures.node("mark", .container, &mark),
        fixtures.node("band", .container, &band),  fixtures.node("tall", .container, &tall),
    };
    adopt(&all);
    const resting = arranged(&l, arena.allocator(), &all);
    try std.testing.expect(resting[2].shown and resting[2].unstuck);
    l.scrollTo(1, "root", .{ 0, 50 }, 0);
    const stuck = arranged(&l, arena.allocator(), &all);
    try std.testing.expect(stuck[2].shown and !stuck[2].unstuck);
    try fixtures.expectRect(.{ .x = 0, .y = 0, .w = 200, .h = 20 }, stuck[2].rect);
    try std.testing.expect(stuck[2].layer > stuck[3].layer);
}

test "an absolute node inside the column header band scrolls away with the list" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    const frame: types.Style = .{ .width = 200, .height = 100 };
    const pane: types.Style = .{ .width = 200, .height = 100, .scroll_y = true };
    const row: types.Style = .{ .width = 200, .height = 40 };
    const menu: types.Style = .{ .inset = .{ null, 2.5, 8, null }, .width = 28, .height = 28 };
    const columns = [_]types.WindowColumn{.{ .label = "Title", .sort = 1 }};
    var table = list.flat(10, 0);
    table.estimate = 40;
    table.columns = &columns;
    var all: [13]Node = undefined;
    all[0] = fixtures.node("root", .container, &frame);
    all[0].end = all.len;
    all[1] = fixtures.node("list", .{ .window_list = table }, &pane);
    all[1].parent = 0;
    all[1].end = 12;
    for (all[2..12], 0..) |*n, at| {
        n.* = fixtures.node("r", .container, &row);
        n.parent = 1;
        n.end = @intCast(at + 3);
        n.row = at;
    }
    all[12] = fixtures.node("menu", .container, &menu);
    all[12].parent = 0;
    all[12].end = all.len;
    const resting = arranged(&l, arena.allocator(), &all);
    try fixtures.expectRect(.{ .x = 164, .y = 2.5, .w = 28, .h = 28 }, resting[12].rect);
    l.scrollTo(1, "list", .{ 0, 20 }, 0);
    const scrolled = arranged(&l, arena.allocator(), &all);
    try fixtures.expectRect(.{ .x = 164, .y = -17.5, .w = 28, .h = 28 }, scrolled[12].rect);
}

test "a popup that a secondary press on its parent opened sits at the pointer until it closes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    const frame: types.Style = .{ .width = 300, .height = 100 };
    const sized: types.Style = .{ .width = 1, .height = 1 };
    var all = [_]Node{
        fixtures.node("row", .container, &frame),
        fixtures.node("row-menu", fixtures.popup(true), &sized),
    };
    adopt(&all);
    const anchored = arranged(&l, arena.allocator(), &all)[1].rect;
    try fixtures.expectRect(.{ .x = 8, .y = 8, .w = 232, .h = 12 }, anchored);
    l.pointed = .{ .scene = 1, .key = hash(0, "row"), .at = .{ 50, 40 } };
    const pointed = arranged(&l, arena.allocator(), &all)[1].rect;
    try fixtures.expectRect(.{ .x = 50, .y = 40, .w = 232, .h = 12 }, pointed);
    l.pointed.at = .{ 380, 495 };
    const corner = arranged(&l, arena.allocator(), &all)[1].rect;
    try fixtures.expectRect(.{ .x = 160, .y = 483, .w = 232, .h = 12 }, corner);
    all[1].widget = fixtures.popup(false);
    _ = arranged(&l, arena.allocator(), &all);
    try std.testing.expectEqual(0, l.pointed.key);
    all[1].widget = fixtures.popup(true);
    const reopened = arranged(&l, arena.allocator(), &all)[1].rect;
    try fixtures.expectRect(anchored, reopened);
}

test "a popup in a popup row opens beside the row while the pointer is on it and flips left" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    defer l.gpa.free(l.hover.id);
    const frame: types.Style = .{ .width = 400, .height = 500 };
    const menu: types.Style = .{ .inset = .{ 0, 0, null, null }, .width = 100 };
    const line: types.Style = .{ .full_width = true, .height = 34 };
    const sub: types.Style = .{ .inset = .{ 0, 0, null, null }, .width = 200 };
    const open = fixtures.popup(true);
    var all = [_]Node{
        fixtures.node("root", .container, &frame), fixtures.node("menu", open, &menu),
        fixtures.node("row", .container, &line),   fixtures.node("pick", .container, &line),
        fixtures.node("sub", open, &sub),
    };
    const ends = [_]u32{ 5, 5, 5, 4, 5 };
    const ups = [_]u32{ types.none, 0, 1, 2, 2 };
    for (&all, ends, ups) |*n, end, up| {
        n.end = end;
        n.parent = up;
    }
    try std.testing.expect(!arranged(&l, arena.allocator(), &all)[4].shown);
    l.mark(&l.hover, 1, "row");
    const right = arranged(&l, arena.allocator(), &all)[4];
    try fixtures.expectRect(.{ .x = 104, .y = 8, .w = 200, .h = 12 }, right.rect);
    l.mark(&l.hover, 1, null);
    try std.testing.expect(arranged(&l, arena.allocator(), &all)[4].shown);
    l.mark(&l.hover, 1, "pick");
    l.pointed = .{ .scene = 1, .key = hash(0, "root"), .at = .{ 300, 40 } };
    const left = arranged(&l, arena.allocator(), &all)[4].rect;
    try fixtures.expectRect(.{ .x = 96, .y = 40, .w = 200, .h = 12 }, left);
}

test "follow list shows locate state when target is out of view and scrolls to it" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    const follow: types.ScrollFollow = .{
        .identity = "f",
        .target = "t",
        .enabled = false,
        .@"resume" = 0,
        .@"align" = 0.5,
        .reach = false,
    };
    const pane: types.Style = .{
        .width = 200,
        .height = 100,
        .scroll_y = true,
        .scroll_follow = follow,
    };
    const row: types.Style = .{ .width = 100, .height = 40 };
    var all: [10]Node = undefined;
    all[0] = fixtures.node("root", .container, &pane);
    for (all[1..], 1..) |*n, at| n.* = fixtures.node(if (at == 8) "t" else "r", .container, &row);
    adopt(&all);
    try std.testing.expect(arranged(&l, arena.allocator(), &all)[0].away);
    l.locate(1, "root");
    try std.testing.expect(!arranged(&l, arena.allocator(), &all)[0].away);
    try std.testing.expectEqual(250, l.find(1, "root").?.glide[1].to);
    l.scrollTo(1, "root", .{ 0, 250 }, 0);
    try std.testing.expect(!arranged(&l, arena.allocator(), &all)[0].away);
    l.stale = false;
    try std.testing.expect(l.scrollBy(1, "root", .{ 0, 0 }, .{ 0, -8 }, 0));
    try std.testing.expect(l.stale);
    try std.testing.expect(arranged(&l, arena.allocator(), &all)[0].away);
    var wl = list.flat(10, 0);
    wl.estimate = 40;
    wl.anchor = .{ .request = 0, .index = 8, .key = null, .offset = 0 };
    const culled: types.ScrollFollow = .{
        .identity = "c",
        .target = null,
        .enabled = false,
        .@"resume" = 0,
        .@"align" = 0.5,
        .reach = false,
    };
    const wrap: types.Style = .{
        .width = 200,
        .height = 100,
        .scroll_y = true,
        .scroll_follow = culled,
    };
    const wide: types.Style = .{ .full_width = true };
    var nested = [_]Node{
        fixtures.node("wrap", .container, &wrap),
        fixtures.node("list", .{ .window_list = wl }, &wide),
    };
    adopt(&nested);
    try std.testing.expect(arranged(&l, arena.allocator(), &nested)[0].away);
    l.locate(1, "wrap");
    try std.testing.expect(!arranged(&l, arena.allocator(), &nested)[0].away);
    try std.testing.expectEqual(290, l.find(1, "wrap").?.glide[1].to);
    l.scrollTo(1, "wrap", .{ 0, 0 }, 0);
    try std.testing.expect(arranged(&l, arena.allocator(), &nested)[0].away);
    nested[1].widget.window_list.anchor = null;
    try std.testing.expect(arranged(&l, arena.allocator(), &nested)[0].away);
}

test "a hovered page or tile lights only the play button of the tile under the pointer" {
    var all: [6]Node = undefined;
    const ends = [_]u32{ 6, 6, 4, 4, 6, 6 };
    const ups = [_]u32{ types.none, 0, 1, 2, 1, 4 };
    for (&all, ends, ups, 0..) |*n, end, up, at| {
        const grid: types.Widget = .{ .window_list = list.flat(2, 0) };
        n.* = fixtures.node("x", if (at == 1) grid else .container, &fixtures.plain);
        n.end = end;
        n.parent = up;
    }
    var c: Ctx = undefined;
    c.all = &all;
    c.hover = 0;
    try std.testing.expect(!c.hovered(3, true));
    try std.testing.expect(!c.hovered(5, true));
    c.hover = 2;
    try std.testing.expect(c.hovered(3, true));
    try std.testing.expect(!c.hovered(5, true));
    c.hover = types.none;
    try std.testing.expect(!c.hovered(3, true));
    try std.testing.expect(!c.hovered(5, true));
    c.hover = 4;
    try std.testing.expect(!c.hovered(3, true));
    try std.testing.expect(c.hovered(5, true));
}

test "a reveal node placed but not drawn sends its rest look again when it is drawn" {
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    const reveal: types.Motion = .{ .hover = .{ .ancestor = true, .opacity = .{ 0, 1 } } };
    const gap: types.Style = .{ .width = 400, .height = 300 };
    const shade: types.Style = .{ .width = 400, .height = 40, .motion = &reveal };
    var all = [_]Node{
        fixtures.node("list", .container, &fixtures.plain),
        fixtures.node("gap", .container, &gap),
        fixtures.node("row@a/hover", .container, &shade),
    };
    adopt(&all);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const tag = tagOf(1, "row@a/hover", 0);
    for ([_]f32{ 100, 500 }, [_]bool{ false, true }) |tall, drawn| {
        l.motions.clearRetainingCapacity();
        const area: Rect = .{ .x = 0, .y = 0, .w = 400, .h = tall };
        const task: Arrange = .{ .scene = 1, .list = &all, .area = area, .now_ns = 0 };
        const boxes = l.arrange(arena.allocator(), task);
        try std.testing.expectEqual(drawn, boxes[2].shown);
        const sent: ?[2]f32 = for (l.motions.items) |m| {
            if (m.tag == tag and m.property == .opacity) break m.to;
        } else null;
        try std.testing.expectEqual(@as(?[2]f32, .{ 0, 0 }), sent);
    }
}

test {
    _ = @import("grid.zig");
}

test "padding_edges overrides symmetric padding with top, right, bottom, left offsets" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    const frame: types.Style = .{
        .width = 200,
        .height = 120,
        .padding = .{ 5, 5 },
        .padding_edges = .{ 10, 20, 30, 40 },
    };
    const child: types.Style = .{ .full_width = true, .height = 25 };
    var all = [_]Node{
        fixtures.node("root", .container, &frame),
        fixtures.node("a", .container, &child),
    };
    adopt(&all);
    const boxes = arranged(&l, arena.allocator(), &all);
    try fixtures.expectRect(.{ .x = 40, .y = 10, .w = 140, .h = 25 }, boxes[1].rect);
    try std.testing.expectEqual([2]f32{ 200, 65 }, boxes[0].content);
    try std.testing.expectEqual([4]f32{ 10, 20, 30, 40 }, layout.padEdges(&frame));
    const sym: types.Style = .{ .padding = .{ 8, 4 } };
    try std.testing.expectEqual([4]f32{ 4, 8, 4, 8 }, layout.padEdges(&sym));
}

test "min_width is enforced in measurement and flex row grow distribution" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    const row_s: types.Style = .{ .row = true, .width = 200, .height = 40 };
    const a_s: types.Style = .{ .grow = 1, .min_width = 140, .height = 20 };
    const b_s: types.Style = .{ .grow = 1, .height = 20 };
    var all = [_]Node{
        fixtures.node("row", .container, &row_s),
        fixtures.node("a", .container, &a_s),
        fixtures.node("b", .container, &b_s),
    };
    adopt(&all);
    const boxes = arranged(&l, arena.allocator(), &all);
    try fixtures.expectRect(.{ .x = 0, .y = 0, .w = 140, .h = 20 }, boxes[1].rect);
    try fixtures.expectRect(.{ .x = 140, .y = 0, .w = 60, .h = 20 }, boxes[2].rect);

    const floor_s: types.Style = .{ .width = 50, .min_width = 90, .height = 20 };
    var single = [_]Node{fixtures.node("only", .container, &floor_s)};
    adopt(&single);
    const floor_w = arranged(&l, arena.allocator(), &single)[0].rect.w;
    try std.testing.expectApproxEqAbs(@as(f32, 90), floor_w, 0.001);
}

test "shrink zero preserves width and positive shrink scales overflow proportionally" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    const row_s: types.Style = .{ .row = true, .width = 300, .height = 40 };
    const rigid: types.Style = .{ .width = 200, .height = 20, .shrink = 0 };
    const flex: types.Style = .{ .width = 200, .height = 20, .shrink = 1 };
    var all = [_]Node{
        fixtures.node("row", .container, &row_s),
        fixtures.node("a", .container, &rigid),
        fixtures.node("b", .container, &flex),
    };
    adopt(&all);
    const boxes = arranged(&l, arena.allocator(), &all);
    try fixtures.expectRect(.{ .x = 0, .y = 0, .w = 200, .h = 20 }, boxes[1].rect);
    try fixtures.expectRect(.{ .x = 200, .y = 0, .w = 100, .h = 20 }, boxes[2].rect);

    const row2: types.Style = .{ .row = true, .width = 200, .height = 40 };
    const s1: types.Style = .{ .width = 200, .height = 20, .shrink = 1 };
    const s3: types.Style = .{ .width = 200, .height = 20, .shrink = 3 };
    var prop = [_]Node{
        fixtures.node("row2", .container, &row2),
        fixtures.node("c", .container, &s1),
        fixtures.node("d", .container, &s3),
    };
    adopt(&prop);
    const prop_boxes = arranged(&l, arena.allocator(), &prop);
    try fixtures.expectRect(.{ .x = 0, .y = 0, .w = 150, .h = 20 }, prop_boxes[1].rect);
    try fixtures.expectRect(.{ .x = 150, .y = 0, .w = 50, .h = 20 }, prop_boxes[2].rect);
}

test "grid style lays out flow children with tracks, spans, and gaps" {
    if (!@import("../features.zig").active.widgets_extra) return;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer dropScenes(&l);
    const cols = [_]types.GridTrack{ .{ .fixed = 80 }, .{ .fr = 1 }, .{ .fr = 2 } };
    const spec: types.GridSpec = .{
        .columns = &cols,
        .col_gap = 10,
        .row_gap = 10,
        .auto_row = 30,
    };
    const root_s: types.Style = .{
        .width = 400,
        .padding_edges = .{ 10, 0, 10, 0 },
        .grid = &spec,
    };
    const cell: types.Style = .{ .height = 20 };
    const wide: types.Style = .{ .height = 20, .grid_col_span = 2 };
    var all = [_]Node{
        fixtures.node("grid", .container, &root_s),
        fixtures.node("c0", .container, &cell),
        fixtures.node("c1", .container, &cell),
        fixtures.node("c2", .container, &cell),
        fixtures.node("c3", .container, &wide),
        fixtures.node("c4", .container, &cell),
    };
    adopt(&all);
    const boxes = arranged(&l, arena.allocator(), &all);
    try std.testing.expectApproxEqAbs(@as(f32, 90), boxes[0].rect.h, 0.001);
    try fixtures.expectRect(.{ .x = 0, .y = 10, .w = 80, .h = 30 }, boxes[1].rect);
    try fixtures.expectRect(.{ .x = 90, .y = 10, .w = 100, .h = 30 }, boxes[2].rect);
    try fixtures.expectRect(.{ .x = 200, .y = 10, .w = 200, .h = 30 }, boxes[3].rect);
    try fixtures.expectRect(.{ .x = 0, .y = 50, .w = 190, .h = 30 }, boxes[4].rect);
    try fixtures.expectRect(.{ .x = 200, .y = 50, .w = 200, .h = 30 }, boxes[5].rect);
}
