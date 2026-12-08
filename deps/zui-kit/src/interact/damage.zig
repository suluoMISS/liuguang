// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const types = @import("../types.zig");
const tokens = @import("../tokens.zig");
const icons = @import("../icons.zig");
const units = @import("../units.zig");
const controls = @import("../layout/controls.zig");
const layout = @import("../layout/layout.zig");
const root = @import("interact.zig");
const ptr = @import("pointer.zig");

const Rect = units.Rect;
const Shadow = types.Shadow;
const Node = types.Node;
const none = types.none;

const Open = struct {
    frame: u32 = none,
    end: u32 = 0,
    fade: [4]f32 = @splat(0),
    blur: f32 = 0,
    backdrop_blur: f32 = 0,
    clipped: bool = false,
};
const Stack = struct { items: [24]Open = undefined, len: usize = 0 };

fn fadeLengths(p: *const types.Paint, r: Rect) [4]f32 {
    var out: [4]f32 = undefined;
    for (&out, 0..) |*v, n| {
        const span = if (n % 2 == 0) r.h else r.w;
        v.* = p.edge_fade[n] + p.edge_fade_percent[n] * span / 100;
    }
    return out;
}

fn urlOf(node: *const Node) ?[]const u8 {
    return switch (node.widget) {
        .image => |w| w.url,
        else => if (node.style.paint) |p| p.image else null,
    };
}

pub fn again(i: *root.Interact) void {
    for (i.scenes) |sc| for (sc.list) |*node| {
        const url = urlOf(node) orelse continue;
        if (i.asked.get(url) orelse false) i.arrival = true;
    };
}

pub fn arrive(i: *root.Interact, urls: []const []const u8) void {
    for (urls) |wanted| i.forget(wanted);
    for (i.scenes) |sc| for (sc.list) |*node| {
        const url = urlOf(node) orelse continue;
        for (urls) |wanted| i.arrival = i.arrival or std.mem.eql(u8, url, wanted);
    };
}

fn missing(i: *root.Interact, scene: u32, node: *const Node) void {
    const url = urlOf(node) orelse return;
    if (url.len == 0) return;
    if (i.painter.pictureSize(url) != null) return i.forget(url);
    if (i.asked.contains(url)) return;
    const copy = i.gpa.dupe(u8, url) catch return;
    i.asked.put(i.gpa, copy, !i.sink.picture(i.sink.context, scene, url)) catch i.gpa.free(copy);
}

fn above(frames: []const layout.Frame, from: u32, frame: u32) bool {
    var at = from;
    while (at != none) : (at = frames[at].parent) if (at == frame) return true;
    return false;
}

fn reach(i: *root.Interact, sc: root.Scene, stack: *Stack, n: usize, frame: u32) void {
    while (stack.len > 0) {
        const last = stack.items[stack.len - 1];
        if (last.frame == none) {
            if (n < last.end) break;
            i.painter.layerEnd(last.fade, last.blur, last.backdrop_blur);
            if (last.clipped) i.painter.restore();
        } else {
            if (above(sc.frames, frame, last.frame)) break;
            i.painter.restore();
        }
        stack.len -= 1;
    }
    var inner: u32 = none;
    for (stack.items[0..stack.len]) |e| inner = if (e.frame != none) e.frame else inner;
    var path: [24]u32 = undefined;
    var count: usize = 0;
    var at = frame;
    while (at != none and at != inner and count < path.len) : (at = sc.frames[at].parent) {
        path[count] = at;
        count += 1;
    }
    while (count > 0 and stack.len < stack.items.len) {
        count -= 1;
        const f = sc.frames[path[count]];
        i.painter.group(f.tag, f.clip, f.round, f.pivot, f.exit);
        stack.items[stack.len] = .{ .frame = path[count] };
        stack.len += 1;
    }
}

fn scrolls(node: *const Node) bool {
    return node.style.scroll_x or node.style.scroll_y or node.widget == .popup;
}

fn onScene(ref: ?root.Ref, id: u32) bool {
    return if (ref) |r| r.scene == id else false;
}

fn nodeState(
    i: *const root.Interact,
    sc: root.Scene,
    n: usize,
    has_hover: bool,
    press: ?root.Hit,
) controls.State {
    const node = &sc.list[n];
    var state = i.stateOf(sc.id, node.id);
    const inked = has_hover and if (node.style.paint) |pt| pt.hover_ink != null else false;
    const rev = press != null and if (node.style.motion) |m| m.hover != null else false;
    const plate = rev and node.widget == .container and node.style.background[3] > 0;
    var up = node.parent;
    const kin = up != none and sc.list[up].widget != .window_list and sc.list[up].widget != .popup;
    const near: root.Hit = .{ .s = if (press) |h| h.s else 0, .n = up };
    state.pressed = state.pressed or (plate and kin and ptr.within(near, sc.list[up].end, press));
    while ((inked or plate) and up != none) : (up = sc.list[up].parent) {
        const owner = &sc.list[up];
        const owner_state = i.stateOf(sc.id, owner.id);
        state.hovered = state.hovered or (inked and owner_state.hovered);
        state.pressed = state.pressed or (plate and owner_state.pressed);
        if (owner.widget != .container and owner.widget != .text) break;
    }
    return state;
}

fn drawBar(i: *root.Interact, sc: root.Scene, stack: *Stack, n: usize) void {
    const node = &sc.list[n];
    const box = &sc.boxes[n];
    reach(i, sc, stack, n, box.frame);
    i.painter.save();
    if (box.local.w < layout.unbounded.w) i.painter.clip(box.local, 0);
    controls.bars(i.painter, i.texts, node, box, i.layout.barTag(sc.id, node.id));
    i.painter.restore();
}

fn frameEdge(
    i: *root.Interact,
    sc: root.Scene,
    rim: Rect,
    round: @Vector(4, f32),
    first: bool,
    panel: bool,
) void {
    const look = i.painter.look;
    const border = i.painter.theme.border;
    const top: Rect = .{ .x = rim.x, .y = rim.y, .w = rim.w, .h = 1 };
    if (first) if (look.shadows.edge) |edge| i.painter.fill(top, @splat(0), edge.color);
    const seam_x = if (sc.shape.rim == .start) rim.x + rim.w - 1 else rim.x;
    const seam: Rect = .{ .x = seam_x, .y = rim.y, .w = 1, .h = rim.h };
    if (first and look.seam and sc.shape.rim != .none) i.painter.fill(seam, @splat(0), border);
    if (panel) i.painter.restore();
    if (first and panel) i.painter.outline(rim, round, border, 1);
}

fn walk(i: *root.Interact, sc: root.Scene, lo: i32, hi: i32) void {
    var layer: i32 = std.math.maxInt(i32);
    for (sc.boxes) |b| if (b.shown and !b.hidden and b.layer >= lo and b.layer < hi) {
        if (b.layer < layer) layer = b.layer;
    };
    if (layer == std.math.maxInt(i32)) return;
    const framed = sc.boxes.len != 0 and (sc.shape.round > 0 or sc.shape.rim != .none);
    const panel = framed and sc.shape.round > 0 and lo < 100000;
    const rim = if (framed) sc.boxes[0].rect else Rect{};
    const round: @Vector(4, f32) = @splat(sc.shape.round);
    const first = framed and lo == std.math.minInt(i32);
    if (first and sc.shape.lifted) i.painter.shadow(rim, round, i.painter.look.shadows.float);
    if (panel) {
        i.painter.save();
        i.painter.clip(rim, sc.shape.round);
    }
    defer if (framed) frameEdge(i, sc, rim, round, first, panel);
    const arranged = i.layout.scenes.getPtr(sc.id);
    const hover_at = if (arranged) |p| p.hover else none;
    const focus_at = if (arranged) |p| p.focus else none;
    const held = i.down and i.drag.axis == null and i.drag.head == null and !i.drag.local;
    const has_hover = onScene(i.hover, sc.id);
    const has_focus = onScene(i.focus_ref, sc.id);
    const ref = if (held and onScene(i.press, sc.id)) i.press else i.released;
    const pressed = if (onScene(ref, sc.id)) i.findRef(ref) else null;
    const any_state = has_hover or pressed != null or has_focus;
    while (true) {
        var next: ?i32 = null;
        var header: ?usize = null;
        var stack: Stack = .{};
        for (sc.list, sc.boxes, 0..) |*node, *box, n| {
            if (header) |at| if (n >= sc.list[at].end) {
                heads(i, sc, &stack, n, at);
                header = null;
            };
            if (!box.shown or box.hidden) continue;
            if (box.layer != layer) {
                const later = box.layer > layer and box.layer < hi;
                const sooner = if (next) |soonest| box.layer < soonest else true;
                if (later and sooner) next = box.layer;
                continue;
            }
            reach(i, sc, &stack, n, box.frame);
            missing(i, sc.id, node);
            const fade: [4]f32 = if (node.style.paint) |p| fadeLengths(p, box.rect) else @splat(0);
            const widest = @reduce(.Max, @as(@Vector(4, f32), fade));
            const blur = if (node.style.paint) |p| p.blur * i.painter.blur_scale else 0;
            const backdrop = if (node.style.paint) |p|
                p.backdrop_blur * i.painter.blur_scale
            else
                0;
            const toned = if (node.style.paint) |p| p.tone else null;
            const clipped = box.local.w < layout.unbounded.w;
            const need_layer = @max(@max(widest, blur), backdrop) > 0 or toned != null;
            const faded = stack.len < stack.items.len and need_layer;
            if (faded) {
                if (clipped) {
                    i.painter.save();
                    i.painter.clip(box.local, box.round);
                }
                const rad: f32 = if (backdrop > 0) node.style.radius else 0;
                i.painter.layerBegin(box.rect, rad, toned orelse .{ 1, 1 });
                stack.items[stack.len] = .{
                    .end = node.end,
                    .fade = fade,
                    .blur = blur,
                    .backdrop_blur = backdrop,
                    .clipped = clipped,
                };
                stack.len += 1;
            }
            var state: controls.State = if (any_state)
                nodeState(i, sc, n, has_hover, pressed)
            else
                .{};
            const grows = node.style.focus_width != null;
            state.hovered = state.hovered or (grows and hover_at > n and hover_at < node.end);
            state.focused = state.focused or (grows and focus_at > n and focus_at < node.end);
            const grown = box.own != box.frame;
            i.painter.save();
            if (box.local.w < layout.unbounded.w) i.painter.clip(box.local, box.round);
            if (grown) {
                const own = sc.frames[box.own];
                i.painter.group(own.tag, null, 0, own.pivot, null);
            }
            const edit = if (has_focus) i.editOf(sc.id, node) else null;
            controls.draw(i.painter, i.texts, sc.id, node, box, state, edit);
            if (grown) i.painter.restore();
            i.painter.restore();
            if (node.widget == .window_list and node.widget.window_list.columns.len > 0) header = n;
        }
        if (header) |at| heads(i, sc, &stack, sc.list.len, at);
        for (sc.list, sc.boxes, 0..) |*node, *box, n| {
            if (box.shown and !box.hidden and box.layer == layer and scrolls(node)) {
                drawBar(i, sc, &stack, n);
            }
        }
        reach(i, sc, &stack, sc.list.len, none);
        if (lo == std.math.minInt(i32) and layer == 0 and sc.list.len != 0 and
            sc.list[0].widget == .window_surface and sc.list[0].style.background[3] == 0)
        {
            var veil = i.painter.theme.veil;
            if (veil[3] > 0 and veil[3] < 1) {
                veil[3] *= i.painter.backdrop;
                i.painter.fill(sc.boxes[0].rect, @splat(0), veil);
            }
        }
        layer = next orelse break;
    }
}

pub const band = layout.head_band;
pub const most = 32;
const mark_down = [_][2]f32{ .{ 0.25, 0.375 }, .{ 0.5, 0.625 }, .{ 0.75, 0.375 } };
const mark_up = [_][2]f32{ .{ 0.25, 0.625 }, .{ 0.5, 0.375 }, .{ 0.75, 0.625 } };

pub fn cells(sc: root.Scene, at: usize, out: *[most]u32) usize {
    const list = &sc.list[at];
    const wanted = @min(list.widget.window_list.columns.len, most);
    var count: usize = 0;
    for (sc.list[at + 1 .. list.end], sc.boxes[at + 1 .. list.end], at + 1..) |*cell, *cb, n| {
        if (count == wanted) break;
        const mark = std.mem.indexOf(u8, cell.id, "cell-") orelse continue;
        const digits = mark + 5;
        var end = digits;
        while (end < cell.id.len and std.ascii.isDigit(cell.id[end])) end += 1;
        if (end == digits or end == cell.id.len or cell.id[end] != '@' or !cb.shown) continue;
        out[count] = @intCast(n);
        count += 1;
    }
    return count;
}

fn heads(i: *root.Interact, sc: root.Scene, stack: *Stack, n: usize, at: usize) void {
    const list = &sc.list[at];
    const box = &sc.boxes[at];
    reach(i, sc, stack, n, box.frame);
    const columns = list.widget.window_list.columns;
    const theme = &i.painter.theme;
    var ts = controls.textStyle(list);
    ts.size = 11.5;
    ts.alignment = .start;
    i.painter.save();
    defer i.painter.restore();
    i.painter.clip(box.rect, 0);
    const top = box.rect.y + layout.padEdges(list.style)[0] - box.scroll[1];
    const owner = if (i.down) i.press else i.hover;
    const head = if (root.Interact.is(owner, sc.id, list.id)) i.drag.head else null;
    const dropping = i.down and i.drag.active and head != null and !head.?.edge;
    var found: [most]u32 = undefined;
    const count = cells(sc, at, &found);
    var glow: Shadow = .{ .color = theme.accent_line, .offset = @splat(0), .blur = 8, .spread = 0 };
    const radii: @Vector(4, f32) = @splat(0.5);
    const tint = tokens.motion.tint;
    const base = layout.tagOf(sc.id, list.id, 0);
    var end: f32 = 0;
    for (found[0..count], columns[0..count], 0..) |cell, column, k| {
        const r = sc.boxes[cell].rect;
        end = r.x + r.w;
        const here = if (head) |h| h.slot == k else false;
        const lit = here or column.sort >= 2;
        ts.color = if (lit) theme.text_secondary else theme.muted;
        if (dropping and here) ts.color[3] *= 0.4;
        const name = column.label;
        const sorted = column.sort >= 2;
        const room = if (sorted) @max(r.w - 16, 0) else r.w;
        i.texts.draw(name, .{ .x = r.x, .y = top, .w = room, .h = band }, &ts);
        if (sorted) {
            const left = r.x + @min(i.texts.measure(name, room, &ts)[0], room) + 4;
            const mark: Rect = .{ .x = left, .y = top + (band - 12) / 2, .w = 12, .h = 12 };
            const points: []const [2]f32 = if (column.sort == 2) &mark_up else &mark_down;
            i.painter.polyline(points, mark, ts.color, 1.2);
        }
        const rule: Rect = .{ .x = end + 3, .y = top + 6, .w = 1, .h = band - 12 };
        const edged = here and head.?.edge;
        var col = if (edged) theme.accent else theme.border;
        col[3] *= if (edged) 1 else if (head != null) 0.45 else 0;
        const tag = base +% @as(u32, @intCast(k)) *% 2;
        if (edged) {
            i.painter.eased(tag +% 1, tint);
            i.painter.shadow(rule, radii, glow);
        }
        i.painter.eased(tag, tint);
        i.painter.fill(rule, radii, col);
        i.painter.eased(0, null);
    }
    if (!dropping or count == 0) return;
    const x = -7 + if (i.drag.to < count) sc.boxes[found[i.drag.to]].rect.x else end;
    const drop: Rect = .{ .x = x, .y = top + 4, .w = 2, .h = band - 8 };
    const round: @Vector(4, f32) = @splat(1);
    glow.blur = 10;
    i.painter.shadow(drop, round, glow);
    i.painter.fill(drop, round, theme.accent);
}

fn dragLine(i: *root.Interact) void {
    if (!i.drag.active) return;
    const h = i.findRef(i.drag.drop) orelse return;
    const sc = i.scenes[h.s];
    const b = sc.boxes[h.n].rect;
    const vertical = sc.list[h.n].style.drag_drop.?.target.? == .vertical;
    const line: Rect = if (vertical)
        .{ .x = b.x, .y = if (i.drag.after) b.y + b.h - 1 else b.y - 1, .w = b.w, .h = 2 }
    else
        .{ .x = if (i.drag.after) b.x + b.w - 1 else b.x - 1, .y = b.y, .w = 2, .h = b.h };
    i.painter.save();
    i.painter.clip(sc.boxes[h.n].clip, 0);
    i.painter.fill(line, @splat(0), sc.list[h.n].style.foreground);
    i.painter.restore();
}

pub fn paintAll(i: *root.Interact) bool {
    const dirty = i.dirty;
    i.dirty = @splat(.{});
    const a: usize = @intFromBool(!(dirty[0].w > 0) and dirty[1].w > 0);
    const b: usize = a + @intFromBool(dirty[0].w > 0) + @intFromBool(dirty[1].w > 0);
    if (!i.painter.begin(dirty[a..b])) return false;
    const tiers = [_][2]i32{
        .{ std.math.minInt(i32), 1000 },
        .{ 1000, 100000 },
        .{ 100000, std.math.maxInt(i32) },
    };
    for (tiers) |tier| for (i.scenes) |sc| walk(i, sc, tier[0], tier[1]);
    dragLine(i);
    if (i.painter.present(i.layout.motions.items)) {
        i.layout.motions.clearRetainingCapacity();
    } else i.arrival = true;
    if (!i.waiting) i.touchRef(i.released);
    if (i.painter.drawn() and !i.waiting) i.assign(&i.released, 0, null);
    return i.painter.drawn();
}

const fixtures = @import("../fixtures.zig");

test "absent picture asked once until new content; failed decode not retried" {
    const Count = struct {
        asked: u32 = 0,
        found: bool = false,
        fn outcome(_: *anyopaque, _: u32, _: *const Node, _: root.Outcome) void {}
        fn key(_: *anyopaque, _: @import("../window/window.zig").Key) bool {
            return false;
        }
        fn picture(context: *anyopaque, _: u32, _: []const u8) bool {
            const count: *@This() = @ptrCast(@alignCast(context));
            count.asked += 1;
            return count.found;
        }
    };
    const Painter = @import("../paint/paint.zig").Painter;
    var canvas: @typeInfo(@FieldType(Painter, "canvas")).pointer.child = undefined;
    var atlas: @typeInfo(@FieldType(@TypeOf(canvas), "atlas")).pointer.child = undefined;
    atlas.textures.pictures = .empty;
    canvas.atlas = &atlas;
    var painter: Painter = undefined;
    painter.canvas = &canvas;
    var count: Count = .{};
    var i: root.Interact = undefined;
    i.gpa = std.testing.allocator;
    i.asked = .empty;
    i.scenes = &.{};
    defer {
        i.retry();
        var it = i.asked.keyIterator();
        while (it.next()) |k| i.gpa.free(k.*);
        i.asked.deinit(i.gpa);
    }
    i.painter = &painter;
    i.sink = .{
        .context = &count,
        .outcome = Count.outcome,
        .key = Count.key,
        .picture = Count.picture,
    };
    const widget: types.Widget = .{ .image = .{
        .url = "/images/absent.512",
        .alt = "",
        .flip_y = false,
        .opacity = 1,
    } };
    const node = fixtures.node("art", widget, &fixtures.plain);
    missing(&i, 1, &node);
    missing(&i, 1, &node);
    try std.testing.expectEqual(@as(u32, 1), count.asked);
    i.retry();
    missing(&i, 1, &node);
    try std.testing.expectEqual(@as(u32, 2), count.asked);
    count.found = true;
    const broken: types.Widget = .{ .image = .{
        .url = "/images/broken.512",
        .alt = "",
        .flip_y = false,
        .opacity = 1,
    } };
    const other = fixtures.node("bad", broken, &fixtures.plain);
    missing(&i, 1, &other);
    i.retry();
    missing(&i, 1, &other);
    try std.testing.expectEqual(@as(u32, 3), count.asked);
}

test "an arrived picture asks for a new paint only when a node shows its url" {
    const img_a: types.Widget = .{ .image = .{
        .url = "/images/a.256",
        .alt = "",
        .flip_y = false,
        .opacity = 1,
    } };
    const img_b: types.Widget = .{ .image = .{
        .url = "/images/b.256",
        .alt = "",
        .flip_y = false,
        .opacity = 1,
    } };
    const list = [_]Node{
        fixtures.node("a", img_a, &fixtures.plain),
        fixtures.node("b", img_b, &fixtures.plain),
    };
    var boxes = [_]layout.Box{ fixtures.box(0, 0, 10, 10, 0), fixtures.box(40, 0, 10, 10, 0) };
    var i: root.Interact = undefined;
    i.gpa = std.testing.allocator;
    i.asked = .empty;
    i.arrival = false;
    i.scenes = &.{.{ .id = 1, .handler = null, .list = &list, .boxes = &boxes }};
    arrive(&i, &.{"/images/none"});
    try std.testing.expect(!i.arrival);
    arrive(&i, &.{"/images/a.256"});
    try std.testing.expect(i.arrival);
}

test "a retry asks for a new paint for the urls which were asked while their file was absent" {
    const gone: types.Widget = .{ .image = .{
        .url = "/images/gone.256",
        .alt = "",
        .flip_y = false,
        .opacity = 1,
    } };
    const bad: types.Widget = .{ .image = .{
        .url = "/images/bad.256",
        .alt = "",
        .flip_y = false,
        .opacity = 1,
    } };
    const list = [_]Node{
        fixtures.node("a", gone, &fixtures.plain),
        fixtures.node("b", bad, &fixtures.plain),
    };
    var boxes = [_]layout.Box{ fixtures.box(0, 0, 10, 10, 0), fixtures.box(40, 0, 10, 10, 0) };
    var i: root.Interact = undefined;
    i.gpa = std.testing.allocator;
    i.arrival = false;
    i.asked = .empty;
    defer {
        var it = i.asked.keyIterator();
        while (it.next()) |k| i.gpa.free(k.*);
        i.asked.deinit(i.gpa);
    }
    i.scenes = &.{.{ .id = 1, .handler = null, .list = &list, .boxes = &boxes }};
    try i.asked.put(i.gpa, try i.gpa.dupe(u8, "/images/bad.256"), false);
    i.retry();
    try std.testing.expect(!i.arrival);
    try i.asked.put(i.gpa, try i.gpa.dupe(u8, "/images/gone.256"), true);
    i.retry();
    try std.testing.expect(i.arrival);
    try std.testing.expect(i.asked.get("/images/gone.256") == null);
    try std.testing.expect(i.asked.get("/images/bad.256") != null);
}

test "a frame chain opens from the root and closes when a node leaves it" {
    const frames = [_]layout.Frame{
        .{ .tag = 1, .parent = none, .node = 0 },
        .{ .tag = 2, .parent = 0, .node = 1 },
        .{ .tag = 3, .parent = none, .node = 2 },
    };
    try std.testing.expect(above(&frames, 1, 0));
    try std.testing.expect(above(&frames, 1, 1));
    try std.testing.expect(!above(&frames, 2, 0));
    try std.testing.expect(!above(&frames, none, 0));
}

test "an edge fade in percent is that share of the box height, not a multiple of it" {
    const paint: types.Paint = .{ .edge_fade_percent = .{ 18, 0, 18, 0 } };
    const got = fadeLengths(&paint, .{ .x = 0, .y = 0, .w = 300, .h = 500 });
    try std.testing.expectEqual([4]f32{ 90, 0, 90, 0 }, got);
}

test "walk: hover ink unless selected, hide_lift draws no lift, a press lifts its hover plate" {
    const plus = icons.symbol(.plus, 1, false);
    const marked: units.Color = .{ 0.2, 0.4, 0.6, 1 };
    const inked: types.Paint = .{ .symbol = plus, .hover_ink = marked };
    const dim = tokens.opacity.disabled;
    const faded: types.Paint = .{ .symbol = plus, .disabled_alpha = dim };
    const icon_style: types.Style = .{ .paint = &inked };
    const dim_style: types.Style = .{ .paint = &faded };
    var list = [_]Node{
        fixtures.node("row", .{ .surface = "" }, &fixtures.plain),
        fixtures.node("option", .{ .surface = "" }, &fixtures.plain),
        fixtures.node("label", .{ .text = "" }, &icon_style),
        fixtures.node("off", .{ .text = "" }, &dim_style),
        fixtures.button("go"),
    };
    list[1].parent = 0;
    list[2].parent = 1;
    list[3].enabled = false;
    var boxes: [list.len]layout.Box = @splat(fixtures.box(0, 0, 40, 40, 0));
    var painter: @import("../paint/paint.zig").Painter = .{
        .gpa = std.testing.allocator,
        .canvas = undefined,
        .scene = undefined,
        .arena = .init(std.testing.allocator),
        .scale = 1,
        .trace = false,
        .depth = 1,
    };
    defer painter.arena.deinit();
    var option = "option".*;
    var row = "row".*;
    var l: layout.Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    var i: root.Interact = .{
        .gpa = std.testing.allocator,
        .win = undefined,
        .painter = &painter,
        .texts = undefined,
        .layout = &l,
        .sink = undefined,
    };
    const sc: root.Scene = .{ .id = 1, .handler = null, .list = &list, .boxes = &boxes };
    i.scenes = &.{sc};
    for ([_]struct { hovered: []u8, picked: bool, lights: bool }{
        .{ .hovered = &option, .picked = false, .lights = true },
        .{ .hovered = &row, .picked = false, .lights = false },
        .{ .hovered = &option, .picked = true, .lights = false },
    }) |case| {
        i.hover = .{ .scene = 1, .id = case.hovered };
        list[2].selected = case.picked;
        painter.layers[0].clearRetainingCapacity();
        walk(&i, sc, 0, 1);
        var ink: ?units.Color = null;
        var alpha: f32 = 1;
        for (painter.layers[0].items) |op| switch (op) {
            .item => |one| switch (one.value) {
                .path => |shape| if (shape.stroke) |line| {
                    if (ink == null) ink = line.color;
                },
                else => {},
            },
            .push => |value| alpha = @min(alpha, value.group.alpha),
            .pop => {},
        };
        try std.testing.expectEqual(case.lights, std.meta.eql(marked, ink.?));
        try std.testing.expectEqual(dim, alpha);
    }
    var go = "go".*;
    const held: root.Ref = .{ .scene = 1, .id = &go };
    i.hover = held;
    i.press = held;
    i.focus_ref = held;
    i.down = true;
    i.keyed = true;
    const flat: types.Paint = .{ .hide_lift = true };
    const flat_style: types.Style = .{ .paint = &flat };
    const styles = [_]*const types.Style{ &fixtures.plain, &flat_style };
    for (styles, [_]usize{ 1, 0 }) |look, lifts| {
        list[4].style = look;
        painter.layers[0].clearRetainingCapacity();
        walk(&i, sc, 0, 1);
        var fills: usize = 0;
        var rings: usize = 0;
        for (painter.layers[0].items) |op| if (op == .item and op.item.value == .box) {
            if (op.item.value.box.edge == null) fills += 1 else rings += 1;
        };
        try std.testing.expectEqual(lifts, fills);
        try std.testing.expectEqual(1, rings);
    }
    i.press = .{ .scene = 1, .id = &row };
    const pointer: types.Widget = .{
        .gesture = .{ .pointer = true, .wheel = false, .keyboard = false },
    };
    const shown: types.Motion = .{ .hover = .{ .ancestor = true, .opacity = .{ 0, 1 } } };
    const plate: types.Style = .{ .motion = &shown, .background = .{ 0.3, 0.3, 0.3, 1 } };
    const lift: units.Color = .{ 1, 1, 1, 0.12 };
    list[1].widget = .container;
    boxes[1] = fixtures.box(2, 4, 30, 20, 0);
    for ([_]struct { row: types.Widget, plate: *const types.Style, under: usize }{
        .{ .row = list[0].widget, .plate = &fixtures.plain, .under = 0 },
        .{ .row = pointer, .plate = &fixtures.plain, .under = 0 },
        .{ .row = pointer, .plate = &plate, .under = 1 },
    }) |press| {
        list[0].widget = press.row;
        list[1].style = press.plate;
        painter.layers[0].clearRetainingCapacity();
        walk(&i, sc, 0, 1);
        const ops = painter.layers[0].items;
        var lifted: ?usize = null;
        for (ops, 0..) |op, at| if (op == .item) switch (op.item.value) {
            .box => |drawn| if (drawn.edge == null and drawn.fill == .color) {
                if (std.meta.eql(lift, drawn.fill.color)) lifted = at;
            },
            .path => break,
            else => {},
        };
        const found = lifted orelse return error.TestExpectedLift;
        try fixtures.expectRect(boxes[press.under].rect, ops[found].item.value.box.rect);
        if (press.under == 0) continue;
        try std.testing.expectEqual(plate.background, ops[found - 1].item.value.box.fill.color);
    }
    i.press = held;
    list[0].widget = .{ .surface = "" };
    list[4].parent = 0;
    for ([_]u32{ 4, list.len }, [_]usize{ 0, 1 }) |end, lifts| {
        list[0].end = end;
        painter.layers[0].clearRetainingCapacity();
        walk(&i, sc, 0, 1);
        var lifted: usize = 0;
        for (painter.layers[0].items) |op| if (op == .item and op.item.value == .box) {
            const drawn = op.item.value.box;
            const lit = drawn.fill == .color and std.meta.eql(lift, drawn.fill.color);
            lifted += @intFromBool(lit and drawn.edge == null);
        };
        try std.testing.expectEqual(lifts, lifted);
    }
}

test "a sent press is painted pressed once more, also past a stray release; a cancel is not" {
    const window = @import("../window/window.zig");
    const pointer = @import("pointer.zig");
    const P = @import("keys.zig").Probe;
    const gpa = std.testing.allocator;
    const tinted: types.Paint = .{ .ease = tokens.motion.tint };
    const look: types.Style = .{ .foreground = .{ 1, 1, 1, 1 }, .paint = &tinted };
    const list = [_]Node{fixtures.node("go", .{ .button = "" }, &look)};
    const boxes = [_]layout.Box{fixtures.box(10, 10, 40, 20, 0)};
    const scenes = [_]root.Scene{.{ .id = 1, .handler = null, .list = &list, .boxes = &boxes }};
    var events: @import("loop").Loop = try .init(gpa, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    var painter: @import("../paint/paint.zig").Painter = .{
        .gpa = std.testing.allocator,
        .canvas = undefined,
        .scene = undefined,
        .arena = .init(std.testing.allocator),
        .scale = 1,
        .trace = false,
        .depth = 1,
    };
    defer painter.arena.deinit();
    var l: layout.Layout = .{ .gpa = gpa, .texts = undefined };
    var said: P = .{};
    const i = try root.Interact.open(gpa, &win, &painter, undefined, &l, undefined);
    i.sink = .{ .context = &said, .outcome = P.outcome, .key = P.taken, .picture = P.picture };
    defer i.close();
    i.scenes = &scenes;
    var state = std.heap.ArenaAllocator.init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    const at: window.Pointer = .{ .x = 20, .y = 20, .button = 1 };
    const inside: window.Pointer = .{ .x = 40, .y = 20, .button = 1 };
    const away: window.Pointer = .{ .x = 90, .y = 90, .button = 1 };
    const shown = &painter.layers[0];
    pointer.press(i, arena, at);
    try std.testing.expect(win.frame_wanted);
    walk(i, scenes[0], 0, 1);
    const held = try arena.dupe(std.meta.Elem(@TypeOf(shown.items)), shown.items);
    for (held) |op| if (op == .item and op.item.value == .box) {
        try std.testing.expectEqual(0, op.item.value.box.ease.?.duration_ms);
    };
    shown.clearRetainingCapacity();
    pointer.release(i, arena, away);
    try std.testing.expectEqualStrings("", said.sent);
    walk(i, scenes[0], 0, 1);
    for (shown.items) |op| if (op == .item and op.item.value == .box) {
        try std.testing.expectEqual(150, op.item.value.box.ease.?.duration_ms);
    };
    for ([_]window.Pointer{ inside, away }) |end| {
        shown.clearRetainingCapacity();
        pointer.press(i, arena, end);
        pointer.release(i, arena, end);
        try std.testing.expectEqualStrings("go", said.sent);
        walk(i, scenes[0], 0, 1);
        try std.testing.expectEqualDeep(held, shown.items);
    }
}

test "the exit of a frame reaches the group that the painter pushes, and a still painter drops it" {
    var painter: @import("../paint/paint.zig").Painter = .{
        .gpa = std.testing.allocator,
        .canvas = undefined,
        .scene = undefined,
        .arena = .init(std.testing.allocator),
        .scale = 1,
        .trace = false,
        .depth = 1,
    };
    defer painter.arena.deinit();
    const frames = [_]layout.Frame{
        .{ .tag = 1, .parent = none, .node = 0, .exit = tokens.motion.pop },
        .{ .tag = 2, .parent = 0, .node = 0, .pivot = .{ 1, 0, 0, 1, 4, 4 } },
    };
    const list = [_]Node{fixtures.node("menu", fixtures.popup(true), &fixtures.plain)};
    const sc = root.Scene{
        .id = 1,
        .handler = null,
        .list = &list,
        .boxes = &.{},
        .frames = &frames,
    };
    var i: root.Interact = .{
        .gpa = std.testing.allocator,
        .win = undefined,
        .painter = &painter,
        .texts = undefined,
        .layout = undefined,
        .sink = undefined,
    };
    var stack: Stack = .{};
    reach(&i, sc, &stack, 0, 1);
    const ops = painter.layers[0].items;
    try std.testing.expect(ops.len == 3 and ops[0].push.tag == 1);
    const fade = ops[0].push.group.exit orelse return error.TestUnexpectedResult;
    try std.testing.expect(fade.property == .opacity and ops[1].push.group.exit == null);
    painter.still = true;
    painter.layers[0].clearRetainingCapacity();
    var fresh: Stack = .{};
    reach(&i, sc, &fresh, 0, 1);
    try std.testing.expect(painter.layers[0].items[0].push.group.exit == null);
}

test "a turned group maps a point a quarter turn clockwise about its pivot and moves back after" {
    var painter: @import("../paint/paint.zig").Painter = .{
        .gpa = std.testing.allocator,
        .canvas = undefined,
        .scene = undefined,
        .arena = .init(std.testing.allocator),
        .scale = 1,
        .trace = false,
        .depth = 1,
    };
    defer painter.arena.deinit();
    painter.group(1, null, 0, .{ 0, 1, -1, 0, 10, 20 }, null);
    const ops = painter.layers[0].items;
    try std.testing.expectEqual(2, ops.len);
    const m = ops[0].push.group.transform;
    const back = ops[1].push.group.transform;
    try std.testing.expectEqualSlices(f32, &.{ 1, 0, 0, 1, -10, -20 }, &back);
    const local = [2]f32{ 11 + back[4], 20 + back[5] };
    try std.testing.expectApproxEqAbs(@as(f32, 10), m[0] * local[0] + m[2] * local[1] + m[4], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 21), m[1] * local[0] + m[3] * local[1] + m[5], 1e-5);
}

test "a turned child of a rounded clipping card is cut by the card shape outside its turn" {
    const card_style: types.Style = .{ .clip = true, .radius = 12 };
    const art_style: types.Style = .{ .background = .{ 0.2, 0.2, 0.2, 1 } };
    var list = [_]Node{
        fixtures.node("card", .container, &card_style),
        fixtures.node("art", .container, &art_style),
    };
    list[0].end = 2;
    list[1].parent = 0;
    const card: Rect = .{ .x = 0, .y = 0, .w = 100, .h = 100 };
    const boxes = [_]layout.Box{
        fixtures.box(0, 0, 100, 100, 0),
        .{
            .rect = .{ .x = 70, .y = 70, .w = 50, .h = 50 },
            .clip = card,
            .local = card,
            .round = 12,
            .own = 0,
            .shown = true,
        },
    };
    const frames = [_]layout.Frame{
        .{ .tag = 3, .parent = none, .node = 1, .pivot = .{ 0, 1, -1, 0, 95, 95 } },
    };
    var painter: @import("../paint/paint.zig").Painter = .{
        .gpa = std.testing.allocator,
        .canvas = undefined,
        .scene = undefined,
        .arena = .init(std.testing.allocator),
        .scale = 1,
        .trace = false,
        .depth = 1,
    };
    defer painter.arena.deinit();
    var l: layout.Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    var i: root.Interact = .{
        .gpa = std.testing.allocator,
        .win = undefined,
        .painter = &painter,
        .texts = undefined,
        .layout = &l,
        .sink = undefined,
    };
    walk(
        &i,
        .{ .id = 1, .handler = null, .list = &list, .boxes = &boxes, .frames = &frames },
        0,
        1,
    );
    const ops = painter.layers[0].items;
    const turned = for (ops, 0..) |op, k| {
        if (op == .push and op.push.group.transform[1] != 0) break k;
    } else return error.TestUnexpectedResult;
    try std.testing.expect(turned > 0 and ops[turned - 1] == .push);
    const cut = ops[turned - 1].push.group.clip orelse return error.TestUnexpectedResult;
    try std.testing.expect(std.meta.eql(card, cut.rect) and cut.radius == 12);
    for (ops[turned..]) |op| if (op == .push) try std.testing.expect(op.push.group.clip == null);
}

test "blurred or backdrop_blur uses a layer; tone-only uses a plain group" {
    const tone: [2]f32 = .{ 1.5, 0.55 };
    const soft: types.Paint = .{ .blur = 80, .tone = tone };
    const cover_style: types.Style = .{ .background = .{ 0.2, 0.2, 0.2, 1 }, .paint = &soft };
    const glass_paint: types.Paint = .{ .backdrop_blur = 20 };
    const glass_style: types.Style = .{ .radius = 12, .paint = &glass_paint };
    const tint: types.Paint = .{ .tone = tone };
    const tint_style: types.Style = .{ .background = .{ 0.2, 0.2, 0.2, 1 }, .paint = &tint };
    const list = [_]Node{
        fixtures.node("soft", .container, &cover_style),
        fixtures.node("glass", .container, &glass_style),
        fixtures.node("tint", .container, &tint_style),
    };
    const boxes = [_]layout.Box{
        fixtures.box(0, 0, 40, 40, 0),
        fixtures.box(50, 0, 40, 40, 0),
        fixtures.box(0, 50, 40, 40, 0),
    };
    var painter: @import("../paint/paint.zig").Painter = .{
        .gpa = std.testing.allocator,
        .canvas = undefined,
        .scene = undefined,
        .arena = .init(std.testing.allocator),
        .scale = 1,
        .trace = false,
        .depth = 1,
    };
    painter.blur_scale = tokens.glass.strong;
    defer painter.arena.deinit();
    var l: layout.Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    var i: root.Interact = .{
        .gpa = std.testing.allocator,
        .win = undefined,
        .painter = &painter,
        .texts = undefined,
        .layout = &l,
        .sink = undefined,
    };
    walk(&i, .{ .id = 1, .handler = null, .list = &list, .boxes = &boxes }, 0, 1);
    const ops = painter.layers[0].items;
    try std.testing.expect(ops.len > 2 and ops[ops.len - 1] == .pop);
    const layer = ops[0].push.group;
    try std.testing.expectEqual(soft.blur * tokens.glass.strong, layer.blur);
    try std.testing.expectEqual(tone, layer.tone);
    try std.testing.expect(std.meta.eql(boxes[0].rect, layer.clip.?.rect));
    var saw_backdrop = false;
    var last = layer;
    for (ops) |op| if (op == .push) {
        if (op.push.group.backdrop_blur > 0) {
            saw_backdrop = true;
            try std.testing.expectEqual(20 * tokens.glass.strong, op.push.group.backdrop_blur);
            try std.testing.expectEqual(@as(f32, 12), op.push.group.clip.?.radius);
        }
        last = op.push.group;
    };
    try std.testing.expect(saw_backdrop);
    try std.testing.expect(last.clip == null and last.fade == null and last.blur == 0);
    try std.testing.expectEqual(tone, last.tone);
}

test "column resize dividers hide at rest, dim on header hover, and glow accent on edge hover" {
    const Head = @import("pointer.zig").Head;
    var wl = @import("../layout/list.zig").flat(1, 0);
    const cols = [_]types.WindowColumn{.{ .label = "", .sort = 0 }};
    wl.columns = &cols;
    var list = [_]Node{
        fixtures.node("tbl", .{ .window_list = wl }, &fixtures.plain),
        fixtures.node("c-cell-0@1", .{ .text = "" }, &fixtures.plain),
    };
    list[0].end = 2;
    list[1].parent = 0;
    list[1].end = 2;
    const boxes = [_]layout.Box{ fixtures.box(0, 0, 200, 100, 0), fixtures.box(10, 40, 80, 20, 0) };
    var theme: tokens.Theme = .{};
    theme.border = .{ 0.2, 0.2, 0.2, 1 };
    theme.accent = .{ 0.8, 0.6, 0.2, 1 };
    var painter: @import("../paint/paint.zig").Painter = .{
        .gpa = std.testing.allocator,
        .canvas = undefined,
        .scene = undefined,
        .arena = .init(std.testing.allocator),
        .theme = theme,
        .scale = 1,
        .trace = false,
        .depth = 1,
    };
    defer painter.arena.deinit();
    var i: root.Interact = .{
        .gpa = std.testing.allocator,
        .win = undefined,
        .painter = &painter,
        .texts = undefined,
        .layout = undefined,
        .sink = undefined,
    };
    var tbl = "tbl".*;
    const sc: root.Scene = .{ .id = 1, .handler = null, .list = &list, .boxes = &boxes };
    const hover: Head = .{ .slot = 0, .edge = false };
    const edge: Head = .{ .slot = 0, .edge = true };
    for ([_]struct { head: ?Head, color: units.Color, glow: bool }{
        .{ .head = null, .color = .{ 0.2, 0.2, 0.2, 0 }, .glow = false },
        .{ .head = hover, .color = .{ 0.2, 0.2, 0.2, 0.45 }, .glow = false },
        .{ .head = edge, .color = .{ 0.8, 0.6, 0.2, 1 }, .glow = true },
    }) |c| {
        painter.layers[0].clearRetainingCapacity();
        i.hover = if (c.head != null) .{ .scene = 1, .id = &tbl } else null;
        i.drag.head = c.head;
        var stack: Stack = .{};
        heads(&i, sc, &stack, 0, 0);
        var box_col: ?units.Color = null;
        var glow = false;
        for (painter.layers[0].items) |op| if (op == .item) switch (op.item.value) {
            .box => |b| box_col = b.fill.color,
            .shadow => glow = true,
            else => {},
        };
        try std.testing.expectEqual(c.color, box_col.?);
        try std.testing.expectEqual(c.glow, glow);
    }
}

test "a glass window_surface paints a translucent veil over the backdrop, opaque themes do not" {
    const ws: types.Widget = .{ .window_surface = .{
        .show_host_controls = true,
        .close = false,
    } };
    const list = [_]Node{fixtures.node("shell.body", ws, &fixtures.plain)};
    const boxes = [_]layout.Box{fixtures.box(0, 0, 1280, 720, 0)};
    var theme: tokens.Theme = .{};
    theme.veil = .{ 0.04, 0.05, 0.07, 0.55 };
    var painter: @import("../paint/paint.zig").Painter = .{
        .gpa = std.testing.allocator,
        .canvas = undefined,
        .scene = undefined,
        .arena = .init(std.testing.allocator),
        .theme = theme,
        .scale = 1,
        .trace = false,
        .depth = 1,
    };
    defer painter.arena.deinit();
    var l: layout.Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    var i: root.Interact = .{
        .gpa = std.testing.allocator,
        .win = undefined,
        .painter = &painter,
        .texts = undefined,
        .layout = &l,
        .sink = undefined,
    };
    const sc: root.Scene = .{ .id = 1, .handler = null, .list = &list, .boxes = &boxes };
    walk(&i, sc, std.math.minInt(i32), 1000);
    var filled: ?units.Color = null;
    for (painter.layers[0].items) |op| if (op == .item and op.item.value == .box) {
        filled = op.item.value.box.fill.color;
    };
    try std.testing.expectEqual(theme.veil, filled.?);
    painter.layers[0].clearRetainingCapacity();
    painter.theme.veil = .{ 0, 0, 0, 1 };
    walk(&i, sc, std.math.minInt(i32), 1000);
    var opaque_fill = false;
    for (painter.layers[0].items) |op| if (op == .item and op.item.value == .box) {
        opaque_fill = true;
    };
    try std.testing.expect(!opaque_fill);
}

test "a translated clipped container shifts its inset child once, never twice" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var l: layout.Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer {
        var it = l.scenes.valueIterator();
        while (it.next()) |sc| {
            sc.map.deinit(std.testing.allocator);
            sc.frames.deinit(std.testing.allocator);
        }
        l.scenes.deinit(std.testing.allocator);
        l.motions.deinit(std.testing.allocator);
    }
    const card_style: types.Style = .{
        .width = 200,
        .height = 120,
        .clip = true,
        .translation = .{ 0, -3 },
    };
    const edge_style: types.Style = .{ .inset = .{ 0, 0, 0, 0 } };
    const list = [_]Node{
        .{ .id = "root", .parent = none, .end = 3, .widget = .container, .style = &fixtures.plain },
        .{ .id = "card", .parent = 0, .end = 3, .widget = .container, .style = &card_style },
        .{ .id = "edge", .parent = 1, .end = 3, .widget = .container, .style = &edge_style },
    };
    const boxes = l.arrange(arena.allocator(), .{
        .scene = 9,
        .list = &list,
        .area = .{ .x = 0, .y = 10, .w = 400, .h = 300 },
        .now_ns = 1,
    });
    try std.testing.expectEqual(@as(f32, 7), boxes[1].rect.y);
    try std.testing.expectEqual(@as(f32, 7), boxes[2].rect.y);
    try std.testing.expectEqual(boxes[1].rect, boxes[2].rect);
    const bp: types.Paint = .{ .blur = 24 };
    const bstyle: types.Style = .{ .paint = &bp };
    var blist = [_]Node{.{
        .id = "bg",
        .parent = none,
        .end = 1,
        .widget = .container,
        .style = &bstyle,
    }};
    var bbox = [_]layout.Box{fixtures.box(0, 0, 200, 120, 0)};
    bbox[0].local = .{ .x = 0, .y = 0, .w = 200, .h = 120 };
    bbox[0].round = 14;
    var pt: @import("../paint/paint.zig").Painter = .{
        .gpa = std.testing.allocator,
        .canvas = undefined,
        .scene = undefined,
        .arena = .init(std.testing.allocator),
        .scale = 1,
        .trace = false,
        .depth = 1,
    };
    defer pt.arena.deinit();
    var ix: root.Interact = .{
        .gpa = std.testing.allocator,
        .win = undefined,
        .painter = &pt,
        .texts = undefined,
        .layout = &l,
        .sink = undefined,
    };
    const bsc: root.Scene = .{ .id = 2, .handler = null, .list = &blist, .boxes = &bbox };
    walk(&ix, bsc, std.math.minInt(i32), 1000);
    var round_seen: ?usize = null;
    var blur_seen: ?usize = null;
    for (pt.layers[0].items, 0..) |op, idx| if (op == .push) {
        if (op.push.group.clip) |cl| if (cl.radius == 14 and round_seen == null) {
            round_seen = idx;
        };
        if (op.push.group.blur > 0 and blur_seen == null) {
            blur_seen = idx;
            try std.testing.expect(op.push.group.fade == null);
        }
    };
    try std.testing.expect(round_seen != null and blur_seen != null);
    try std.testing.expect(round_seen.? < blur_seen.?);

    const tint_p: types.Paint = .{ .ease = tokens.motion.tint };
    const thumb_p: types.Paint = .{ .thumb = true, .ease = tokens.motion.slide };
    const btn_s: types.Style = .{ .border = 1, .paint = &tint_p };
    const thm_s: types.Style = .{ .paint = &thumb_p };
    const btn = fixtures.node("opt", .{ .button = "" }, &btn_s);
    const thm = fixtures.node("thumb", .container, &thm_s);
    pt.layers[0].clearRetainingCapacity();
    controls.draw(&pt, undefined, 2, &btn, &fixtures.box(10, 40, 80, 32, 0), .{}, null);
    const btn_tag_a = pt.layers[0].items[0].item.tag;
    pt.layers[0].clearRetainingCapacity();
    controls.draw(&pt, undefined, 2, &btn, &fixtures.box(10, 90, 80, 32, 0), .{}, null);
    const btn_tag_b = pt.layers[0].items[0].item.tag;
    try std.testing.expect(btn_tag_a != btn_tag_b);

    pt.layers[0].clearRetainingCapacity();
    controls.draw(&pt, undefined, 2, &thm, &fixtures.box(10, 40, 60, 28, 0), .{}, null);
    const thm_tag_a = pt.layers[0].items[0].item.tag;
    pt.layers[0].clearRetainingCapacity();
    controls.draw(&pt, undefined, 2, &thm, &fixtures.box(90, 40, 80, 28, 0), .{}, null);
    const thm_tag_same_y = pt.layers[0].items[0].item.tag;
    pt.layers[0].clearRetainingCapacity();
    controls.draw(&pt, undefined, 2, &thm, &fixtures.box(90, 140, 80, 28, 0), .{}, null);
    const thm_tag_diff_y = pt.layers[0].items[0].item.tag;
    try std.testing.expectEqual(thm_tag_a, thm_tag_same_y);
    try std.testing.expect(thm_tag_a != thm_tag_diff_y);

    pt.layers[0].clearRetainingCapacity();
    pt.group(1, .{ .x = 0, .y = 0, .w = 200, .h = 120 }, 14, .{ 1, 0, 0, 1, 0, 0 }, null);
    try std.testing.expectEqual(@as(f32, 14), pt.layers[0].items[0].push.group.clip.?.radius);
    pt.restore();
}

test "a rounded bar cuts its own nodes at its rim, but not its open popup above the bar" {
    const filled: types.Style = .{ .background = .{ 0.1, 0.1, 0.1, 1 } };
    var list = [_]Node{
        fixtures.node("bar", .container, &filled),
        fixtures.node("pop", fixtures.popup(true), &fixtures.plain),
    };
    list[0].end = 2;
    list[1].parent = 0;
    list[1].end = 2;
    const boxes = [_]layout.Box{
        fixtures.box(0, 600, 1000, 100, 0),
        fixtures.box(436, 462, 300, 132, 100000),
    };
    var painter: @import("../paint/paint.zig").Painter = .{
        .gpa = std.testing.allocator,
        .canvas = undefined,
        .scene = undefined,
        .arena = .init(std.testing.allocator),
        .scale = 1,
        .trace = false,
        .depth = 1,
    };
    defer painter.arena.deinit();
    var l: layout.Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    var i: root.Interact = .{
        .gpa = std.testing.allocator,
        .win = undefined,
        .painter = &painter,
        .texts = undefined,
        .layout = &l,
        .sink = undefined,
    };
    const shape: root.Shape = .{ .round = 12 };
    const sc: root.Scene = .{
        .id = 1,
        .handler = null,
        .list = &list,
        .boxes = &boxes,
        .shape = shape,
    };
    const Tier = struct { lo: i32, hi: i32, cut: bool };
    for ([_]Tier{
        .{ .lo = std.math.minInt(i32), .hi = 1000, .cut = true },
        .{ .lo = 100000, .hi = std.math.maxInt(i32), .cut = false },
    }) |tier| {
        painter.layers[0].clearRetainingCapacity();
        walk(&i, sc, tier.lo, tier.hi);
        var cut = false;
        var drawn = false;
        for (painter.layers[0].items) |op| switch (op) {
            .push => |p| if (p.group.clip) |cl| {
                cut = cut or cl.radius == 12;
            },
            .item => drawn = true,
            else => {},
        };
        try std.testing.expect(drawn);
        try std.testing.expectEqual(tier.cut, cut);
    }
}
