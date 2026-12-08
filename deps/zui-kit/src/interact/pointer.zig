// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Allocator = std.mem.Allocator;
const types = @import("../types.zig");
const window = @import("../window/window.zig");
const root = @import("interact.zig");
const ted = @import("edit.zig");
const kbd = @import("keys.zig");
const controls = @import("../layout/controls.zig");
const units = @import("../units.zig");
const dmg = @import("damage.zig");

const Interact = root.Interact;
const Hit = root.Hit;

pub const Head = struct { slot: u32, edge: bool };
pub const Drag = struct {
    source: ?root.Ref = null,
    drop: ?root.Ref = null,
    start: [2]f32 = .{ 0, 0 },
    active: bool = false,
    after: bool = false,
    axis: ?u1 = null,
    grab: f32 = 0,
    local: bool = false,
    head: ?Head = null,
    width: f32 = 0,
    to: u32 = 0,
};
const edge_zone = [2]f32{ -1, 8 };
const move_slop: f32 = 4;
const widths = [2]f32{ 44, 640 };
const pressable = [_]types.Event{ .press, .context, .activate };

fn ancestor(i: *const Interact, from: Hit, comptime test_fn: fn (*const root.Node) bool) ?Hit {
    var h = from;
    while (true) {
        if (test_fn(&i.scenes[h.s].list[h.n])) return h;
        const parent = i.scenes[h.s].list[h.n].parent;
        if (parent == types.none) return null;
        h.n = parent;
    }
}

fn isRange(n: *const root.Node) bool {
    return n.widget == .range and n.enabled;
}

fn isRegion(n: *const root.Node) bool {
    return n.widget == .drag_region;
}

fn isSource(n: *const root.Node) bool {
    return if (n.style.drag_drop) |d| d.source else false;
}

fn isFiles(n: *const root.Node) bool {
    return n.style.files_drop;
}

fn focusable(n: *const root.Node) bool {
    return n.enabled and switch (n.widget) {
        .button, .choice, .menu, .item, .text_input, .text_area => true,
        .toggle, .range, .file_picker => true,
        else => false,
    };
}

pub const focusableNode = focusable;

fn far(a: [2]f32, b: [2]f32, d: f32) bool {
    return @abs(a[0] - b[0]) > d or @abs(a[1] - b[1]) > d;
}

fn rangeAt(i: *Interact, arena: Allocator, h: Hit) void {
    const sc = i.scenes[h.s];
    const w = sc.list[h.n].widget.range;
    const tr = controls.track(&sc.list[h.n], &sc.boxes[h.n]);
    const ratio: f64 = std.math.clamp((i.point[0] - tr.x) / @max(tr.w, 1), 0, 1);
    var v = w.min + ratio * (w.max - w.min);
    if (w.step > 0) {
        v = std.math.clamp(w.min + @round((v - w.min) / w.step) * w.step, w.min, w.max);
    }
    if (v == w.value) return;
    var buf: [32]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "{d}", .{v}) catch return;
    @constCast(&sc.list[h.n].widget.range).value = v;
    if (sc.handler) |handler| {
        _ = handler.set_live(handler.context, .{ .range = .{ .node = &sc.list[h.n], .value = v } });
    }
    i.touchRef(i.press);
    i.send(arena, h.s, h.n, .edit, .{ .text = text });
}

fn barAt(i: *Interact, h: Hit) void {
    const sc = i.scenes[h.s];
    const box = &sc.boxes[h.n];
    const a: usize = i.drag.axis orelse return;
    const size = (controls.barSpan(&sc.list[h.n], box, a) orelse return)[0];
    const len = if (a == 1) box.rect.h else box.rect.w;
    const start = if (a == 1) box.rect.y else box.rect.x;
    var to = box.scroll;
    const frac = std.math.clamp((i.point[a] - start - i.drag.grab) / @max(len - size, 1), 0, 1);
    to[a] = frac * (box.content[a] - len);
    i.layout.scrollTo(sc.id, sc.list[h.n].id, to, units.clock(.MONOTONIC));
    i.follow();
}

fn grabBar(i: *Interact, from: Hit) bool {
    var b = from;
    while (true) {
        const sc = i.scenes[b.s];
        const n = &sc.list[b.n];
        const box = &sc.boxes[b.n];
        const g = [2]f32{ box.rect.x + box.rect.w - 12, box.rect.y + box.rect.h - 12 };
        if (controls.locateRect(n, box)) |t| if (root.inside(t, i.point)) {
            i.used = true;
            i.layout.locate(sc.id, n.id);
            i.follow();
            return true;
        };
        for (0..2) |a| if (controls.barThumb(n, box, a)) |t| if (i.point[1 - a] >= g[1 - a]) {
            const lo = if (a == 1) t.y else t.x;
            const size = if (a == 1) t.h else t.w;
            const in_thumb = i.point[a] >= lo and i.point[a] <= lo + size;
            i.drag.grab = if (in_thumb) i.point[a] - lo else size / 2;
            i.drag.axis = @intCast(a);
            i.used = true;
            i.assign(&i.press, sc.id, n.id);
            barAt(i, b);
            return true;
        };
        b.n = if (n.parent == types.none) return false else n.parent;
    }
}

pub fn openPopup(i: *const Interact) ?Hit {
    var s = i.scenes.len;
    while (s > 0) {
        s -= 1;
        for (i.scenes[s].list, 0..) |*node, n| switch (node.widget) {
            .popup => |w| if (w.open) return .{ .s = s, .n = @intCast(n) },
            else => {},
        };
    }
    return null;
}

pub fn within(popup: Hit, end: u32, h: ?Hit) bool {
    const v = h orelse return false;
    return v.s == popup.s and v.n >= popup.n and v.n < end;
}

pub fn press(i: *Interact, arena: Allocator, p: window.Pointer) void {
    i.point = .{ p.x, p.y };
    if (openPopup(i)) |o| if (!within(o, i.scenes[o.s].list[o.n].end, i.hit(i.point))) {
        _ = kbd.press(i, arena, o);
        if (p.button != 3) return;
    };
    var h = i.hit(i.point) orelse {
        if (p.button == 1) i.focus(0, null);
        return;
    };
    if (p.button == 3) {
        const opener = i.target(h, &.{.context}) orelse return;
        const scene = i.scenes[opener.s];
        const key = std.hash.Wyhash.hash(0, scene.list[opener.n].id);
        i.layout.pointed = .{ .scene = scene.id, .key = key, .at = i.point };
        i.assign(&i.released, scene.id, scene.list[opener.n].id);
        i.touchRef(i.released);
        i.send(arena, opener.s, opener.n, .context, .{});
        return;
    }
    if (p.button != 1) return;
    i.down = true;
    i.used = false;
    i.drag.head = null;
    const now = @import("loop").monotonicNs() / std.time.ns_per_ms;
    const dbl = i.clicked_ms != 0 and now - i.clicked_ms < 400 and !far(i.point, i.clicked_at, 6);
    i.clicked_ms = if (dbl) 0 else now;
    i.clicked_at = i.point;
    if (grabBar(i, h)) return;
    if (heading(i, h, i.point)) |found| {
        const scene = i.scenes[h.s];
        i.used = true;
        if (dbl and found.head.edge) {
            const said = std.fmt.allocPrint(arena, "reset {d}", .{found.head.slot}) catch return;
            return i.send(arena, h.s, h.n, .drag, .{ .text = said });
        }
        i.drag.head = found.head;
        i.drag.start = i.point;
        i.drag.width = scene.boxes[found.cell].rect.w;
        i.assign(&i.press, scene.id, scene.list[h.n].id);
        return;
    }
    if (ancestor(i, h, isRegion)) |r| {
        const target = i.scenes[r.s].list[r.n].widget.drag_region.target;
        switch (target) {
            .window => if (dbl) i.win.toggleMaximize() else i.win.startMove(),
            .minimize => i.win.minimize(),
            .maximize => i.win.toggleMaximize(),
            .close, .main => {
                i.close_asked = true;
                i.main_asked = target == .main;
            },
            .local => {
                i.drag.start = i.point;
                i.assign(&i.press, i.scenes[r.s].id, i.scenes[r.s].list[r.n].id);
                i.send(arena, r.s, r.n, .drag, .{ .text = "start 0" });
                i.drag.local = true;
            },
        }
        i.used = true;
        return;
    }
    const bare = i.target(h, &pressable) == null and ancestor(i, h, focusable) == null;
    if (i.point[1] < i.title_h and bare) {
        i.used = true;
        return if (dbl) i.win.toggleMaximize() else i.win.startMove();
    }
    if (i.keyed) i.touchRef(i.focus_ref);
    i.keyed = false;
    const prior = i.scenes[h.s];
    const id = arena.dupe(u8, prior.list[h.n].id) catch return;
    if (ancestor(i, h, focusable)) |n| i.focus(prior.id, prior.list[n.n].id) else i.focus(0, null);
    h = i.find(prior.id, id) orelse return;
    const sc = i.scenes[h.s];
    if (ancestor(i, h, ted.editable) != null) {
        i.used = true;
        ted.pressAt(i, dbl, p.modifiers.shift);
        return;
    }
    if (ancestor(i, h, isRange)) |r| {
        i.used = true;
        i.assign(&i.press, sc.id, sc.list[r.n].id);
        return rangeAt(i, arena, r);
    }
    const t = i.target(h, &pressable);
    i.assign(&i.press, sc.id, if (t) |v| sc.list[v.n].id else null);
    i.touchRef(i.press);
    if (dbl) if (i.target(h, &.{.activate})) |a| {
        i.used = true;
        i.send(arena, a.s, a.n, .activate, .{});
        return;
    };
    if (ancestor(i, h, isSource)) |s| i.assign(&i.drag.source, sc.id, sc.list[s.n].id);
    i.drag.start = i.point;
}

fn heading(i: *const Interact, h: Hit, p: [2]f32) ?struct { head: Head, cell: u32 } {
    const sc = i.scenes[h.s];
    const list = &sc.list[h.n];
    if (list.widget != .window_list or list.widget.window_list.columns.len == 0) return null;
    const box = sc.boxes[h.n];
    const q = i.rest(sc, box.frame, p, units.clock(.MONOTONIC));
    const top_pad = @import("../layout/layout.zig").padEdges(list.style)[0];
    if (q[1] >= box.rect.y + top_pad + dmg.band - box.scroll[1]) return null;
    var found: [dmg.most]u32 = undefined;
    for (found[0..dmg.cells(sc, h.n, &found)], 0..) |cell, k| {
        const r = sc.boxes[cell].rect;
        const right = r.x + r.w;
        const edge = q[0] >= right + edge_zone[0] and q[0] < right + edge_zone[1];
        if (!edge and (q[0] < r.x or q[0] >= right)) continue;
        return .{ .head = .{ .slot = @intCast(k), .edge = edge }, .cell = cell };
    }
    return null;
}

fn columnMove(i: *Interact) void {
    const head = i.drag.head orelse return;
    const pressed = i.press orelse return;
    const h = i.find(pressed.scene, pressed.id) orelse return;
    const sc = i.scenes[h.s];
    const handler = sc.handler orelse return;
    var found: [dmg.most]u32 = undefined;
    const cells = found[0..dmg.cells(sc, h.n, &found)];
    if (head.slot >= cells.len) return;
    const dx = i.point[0] - i.drag.start[0];
    if (head.edge) {
        const cols = sc.list[h.n].widget.window_list.columns;
        const col_min = if (head.slot < cols.len) cols[head.slot].min_width else widths[0];
        const lower = @max(widths[0], col_min);
        const width = std.math.clamp(@round(i.drag.width + dx), lower, widths[1]);
        const update: root.LiveUpdate = .{ .column = .{
            .cell = &sc.list[cells[head.slot]],
            .slot = head.slot,
            .width = width,
        } };
        if (handler.set_live(handler.context, update)) i.redraw();
        return;
    }
    if (!i.drag.active and @abs(dx) < move_slop) return;
    i.drag.active = true;
    const q = i.rest(sc, sc.boxes[h.n].frame, i.point, units.clock(.MONOTONIC));
    var into: u32 = 0;
    for (cells) |cell| {
        const r = sc.boxes[cell].rect;
        if (r.x + r.w / 2 < q[0]) into += 1;
    }
    i.drag.to = into;
    i.touchRef(pressed);
}

fn finishDrag(i: *Interact, arena: Allocator) void {
    const src = i.drag.source orelse return;
    const dst = i.drag.drop orelse return;
    const id = arena.dupe(u8, dst.id) catch return;
    const after = i.drag.after;
    const h = i.find(src.scene, src.id) orelse return;
    i.touchRef(i.drag.drop);
    i.send(arena, h.s, h.n, .drop, .{ .drop = .{ .target = id, .after = after } });
}

test "a press closes a popup only when it hits outside the popup nodes" {
    const popup: Hit = .{ .s = 1, .n = 4 };
    try std.testing.expect(within(popup, 9, .{ .s = 1, .n = 4 }));
    try std.testing.expect(within(popup, 9, .{ .s = 1, .n = 8 }));
    try std.testing.expect(!within(popup, 9, .{ .s = 1, .n = 9 }));
    try std.testing.expect(!within(popup, 9, .{ .s = 1, .n = 3 }));
    try std.testing.expect(!within(popup, 9, .{ .s = 0, .n = 5 }));
    try std.testing.expect(!within(popup, 9, null));
}

pub fn release(i: *Interact, arena: Allocator, p: window.Pointer) void {
    if (p.button != 1) return;
    i.point = .{ p.x, p.y };
    i.down = false;
    ted.release(i);
    const was_drag = i.drag.active;
    i.drag.axis = null;
    if (i.drag.local) if (i.findRef(i.press)) |h| {
        const shift = i.point[0] - i.drag.start[0];
        const ended = std.fmt.allocPrint(arena, "end {d}", .{shift}) catch "end 0";
        i.send(arena, h.s, h.n, .drag, .{ .text = ended });
    };
    i.drag.local = false;
    const pressed = i.press;
    i.press = null;
    defer if (pressed) |r| i.gpa.free(r.id);
    i.touchRef(pressed);
    if (was_drag) {
        i.drag.active = false;
        finishDrag(i, arena);
    } else if (!i.used) if (pressed) |r| if (i.hit(i.point)) |h| if (i.target(h, &.{.press})) |t| {
        const list = i.scenes[t.s].list;
        if (Interact.is(r, i.scenes[t.s].id, list[t.n].id)) {
            var up = list[t.n].parent;
            while (up != types.none and list[up].widget != .popup) up = list[up].parent;
            const opener = if (up == types.none) types.none else list[up].parent;
            var holder = opener;
            while (holder != types.none and list[holder].widget != .popup) {
                holder = list[holder].parent;
            }
            const pointed = i.layout.pointed;
            const opened = if (opener == types.none)
                0
            else
                std.hash.Wyhash.hash(0, list[opener].id);
            if (pointed.scene == r.scene and pointed.key == opened) holder = types.none;
            const held = if (holder == types.none)
                null
            else
                arena.dupe(u8, list[holder].id) catch null;
            _ = kbd.press(i, arena, t);
            if (held) |k| if (i.find(r.scene, k)) |b| i.send(arena, b.s, b.n, .press, .{});
        }
    };
    i.assign(&i.drag.source, 0, null);
    i.assign(&i.drag.drop, 0, null);
    const owner = pressed orelse return;
    const sc = for (i.scenes) |each| {
        if (each.id == owner.scene) break each;
    } else return;
    const handler = sc.handler orelse return;
    const live = handler.finish_live(handler.context);
    const at = i.find(owner.scene, owner.id) orelse {
        if (live != null) handler.clear_live(handler.context);
        return i.redraw();
    };
    var buf: [64]u8 = undefined;
    const head = i.drag.head orelse {
        const w = live orelse return;
        const text = std.fmt.bufPrint(&buf, "{d}", .{w}) catch return;
        if (isRange(&sc.list[at.n])) return i.send(arena, at.s, at.n, .edit, .{ .text = text });
        handler.clear_live(handler.context);
        return i.redraw();
    };
    const from = head.slot;
    const to = i.drag.to;
    const width = live orelse if (head.edge) return else 0;
    const said = if (head.edge)
        std.fmt.bufPrint(&buf, "width {d} {d}", .{ from, width })
    else if (!was_drag)
        std.fmt.allocPrint(arena, "sort {d}", .{from})
    else if (to != from and to != from + 1)
        std.fmt.allocPrint(arena, "move {d} {d}", .{ from, if (to > from) to - 1 else to })
    else
        return;
    i.send(arena, at.s, at.n, .drag, .{ .text = said catch return });
}

fn dragMove(i: *Interact, arena: Allocator) void {
    const src = i.drag.source orelse return;
    const sh = i.find(src.scene, src.id) orelse return;
    if (!i.drag.active and !far(i.point, i.drag.start, 5)) return;
    const group = i.scenes[sh.s].list[sh.n].style.drag_drop.?.group;
    var found = i.hit(i.point);
    while (found) |h| {
        const node = &i.scenes[h.s].list[h.n];
        if (node.style.drag_drop) |d| {
            if (d.target != null and std.mem.eql(u8, d.group, group)) break;
        }
        found = if (node.parent == types.none) null else .{ .s = h.s, .n = node.parent };
    }
    i.touchRef(i.drag.drop);
    if (found) |h| {
        const sc = i.scenes[h.s];
        const r = sc.boxes[h.n].rect;
        i.drag.after = switch (sc.list[h.n].style.drag_drop.?.target.?) {
            .vertical => i.point[1] > r.y + r.h / 2,
            .horizontal => i.point[0] > r.x + r.w / 2,
            .end => true,
        };
        i.assign(&i.drag.drop, sc.id, sc.list[h.n].id);
        i.redraw();
    } else i.assign(&i.drag.drop, 0, null);
    if (i.drag.active) return;
    i.drag.active = true;
    i.send(arena, sh.s, sh.n, .drag, .{});
}

pub fn motion(i: *Interact, arena: Allocator, p: window.Pointer) void {
    i.point = .{ p.x, p.y };
    if (!i.down) {
        i.tip = .{};
        const h = i.hit(i.point) orelse {
            i.drag.head = null;
            return i.setHover(null);
        };
        const t = i.target(h, &pressable);
        const sc = i.scenes[h.s];
        const enters = if (t) |v| !Interact.is(i.hover, sc.id, sc.list[v.n].id) else false;
        i.setHover(t orelse i.target(h, &.{.drag}) orelse ancestor(i, h, focusable));
        const found = heading(i, h, i.point);
        const head = if (found) |f| f.head else null;
        if (!std.meta.eql(head, i.drag.head)) i.touchRef(i.hover);
        i.drag.head = head;
        var at: u32 = if (found) |f| (if (f.head.edge) f.cell else h.n) else h.n;
        while (at != types.none) {
            const n = &sc.list[at];
            if (found == null and n.widget == .window_list) {
                i.tip = .{};
                break;
            }
            if (n.tip.len != 0 and i.tip.id == 0) {
                i.tip = .{ .id = std.hash.Wyhash.hash(0, n.tip), .text = n.tip };
            }
            at = if (found == null) n.parent else types.none;
        }
        if (enters and sc.handler != null) i.send(arena, h.s, t.?.n, .hover, .{});
        return;
    }
    if (i.drag.head != null) return columnMove(i);
    if (i.drag.axis != null) {
        if (i.findRef(i.press)) |h| barAt(i, h);
        return;
    }
    if (i.drag.local) {
        const h = i.findRef(i.press) orelse return;
        const shift = i.point[0] - i.drag.start[0];
        const moved = std.fmt.allocPrint(arena, "move {d}", .{shift}) catch return;
        return i.send(arena, h.s, h.n, .drag, .{ .text = moved });
    }
    if (ted.drag(i)) return;
    if (i.findRef(i.press)) |h| if (isRange(&i.scenes[h.s].list[h.n])) return rangeAt(i, arena, h);
    dragMove(i, arena);
}

pub fn scroll(i: *Interact, s: window.Scroll) bool {
    const p = [2]f32{ s.x, s.y };
    const h = i.hit(p) orelse return false;
    var delta = [2]f32{ s.dx, s.dy };
    var lines = s.lines;
    if (s.modifiers.shift and delta[0] == 0) delta, lines = .{ .{ s.dy, 0 }, .{ s.lines[1], 0 } };
    return scrollFrom(i, h, delta, if (s.wheel) lines else null);
}

pub fn scrollFrom(i: *Interact, from: Hit, delta: [2]f32, step: ?[2]f32) bool {
    var h = from;
    while (true) {
        const sc = i.scenes[h.s];
        const node = &sc.list[h.n];
        const scrolls = node.style.scroll_x or node.style.scroll_y;
        if (scrolls and i.layout.scrollBy(sc.id, node.id, delta, step, units.clock(.MONOTONIC))) {
            i.follow();
            i.setHover(null);
            return true;
        }
        if (node.parent == types.none or node.widget == .popup) return false;
        h.n = node.parent;
    }
}

pub fn files(i: *Interact, arena: Allocator, paths: []const []const u8) void {
    const h = i.hit(i.point) orelse return;
    const t = ancestor(i, h, isFiles) orelse return;
    i.send(arena, t.s, t.n, .drop, .{ .paths = paths });
}

const fixtures = @import("../fixtures.zig");

const Stub = struct {
    const Act = enum { toggle, set, call };
    const Rule = struct { id: []const u8, event: types.Event, act: Act };
    const Live = struct { key: u64, value: f64, held: bool = true };
    rules: []const Rule,
    stale: bool = false,
    live: ?Live = null,
    flag: bool = false,
    text: [32]u8 = undefined,
    len: usize = 0,

    fn of(raw: *anyopaque) *Stub {
        return @ptrCast(@alignCast(raw));
    }

    fn rule(stub: *const Stub, node: *const root.Node, ev: types.Event) ?Act {
        for (stub.rules) |r| {
            if (r.event == ev and std.mem.eql(u8, r.id, node.id)) return r.act;
        }
        return null;
    }

    fn dirty(raw: *anyopaque) bool {
        return of(raw).stale;
    }

    fn mark(raw: *anyopaque) void {
        of(raw).stale = true;
    }

    fn handles(raw: *anyopaque, node: *const root.Node, ev: types.Event) bool {
        return of(raw).rule(node, ev) != null;
    }

    fn event(
        raw: *anyopaque,
        _: Allocator,
        node: *const root.Node,
        ev: types.Event,
        _: root.Input,
    ) root.Error!root.Outcome {
        const stub = of(raw);
        switch (stub.rule(node, ev) orelse return .{}) {
            .toggle => stub.flag = !stub.flag,
            .set => stub.flag = true,
            .call => return .{ .handled = true, .pending = true },
        }
        return .{ .handled = true, .changed = true };
    }

    fn setLive(raw: *anyopaque, live: root.LiveUpdate) bool {
        const stub = of(raw);
        switch (live) {
            .range => |u| {
                stub.live = .{ .key = std.hash.Wyhash.hash(0, u.node.id), .value = u.value };
                return false;
            },
            .column => |u| {
                stub.live = .{ .key = @intFromPtr(u.cell), .value = u.width };
                stub.stale = true;
                return true;
            },
        }
    }

    fn finishLive(raw: *anyopaque) ?f64 {
        if (of(raw).live) |*w| if (w.held) {
            w.held = false;
            return w.value;
        };
        return null;
    }

    fn clearLive(raw: *anyopaque) void {
        of(raw).live = null;
    }

    fn handler(stub: *Stub) root.Handler {
        return .{
            .context = stub,
            .is_dirty = dirty,
            .mark_dirty = mark,
            .handles = handles,
            .event = event,
            .set_live = setLive,
            .finish_live = finishLive,
            .clear_live = clearLive,
        };
    }

    fn heard(raw: *anyopaque, _: u32, _: *const root.Node, out: root.Outcome) void {
        const stub = of(raw);
        const said = out.input.text orelse return;
        @memcpy(stub.text[0..said.len], said);
        stub.len = said.len;
    }

    fn quiet(_: *anyopaque, _: window.Key) bool {
        return false;
    }

    fn sink(stub: *Stub) root.Sink {
        return .{ .context = stub, .outcome = heard, .key = quiet, .picture = kbd.Probe.picture };
    }

    fn last(stub: *const Stub) []const u8 {
        return stub.text[0..stub.len];
    }
};

test "a pointer which moved more than the slop on one axis is far" {
    try std.testing.expect(!far(.{ 0, 0 }, .{ 6, 6 }, 6));
    try std.testing.expect(far(.{ 0, 0 }, .{ 6.5, 0 }, 6));
    try std.testing.expect(far(.{ 0, 0 }, .{ 0, -7 }, 6));
}

test "focus goes to enabled controls and not to text or containers" {
    const on = fixtures.button("a");
    var off = on;
    off.enabled = false;
    try std.testing.expect(focusable(&on));
    try std.testing.expect(!focusable(&off));
    try std.testing.expect(!focusable(&fixtures.node("b", .{ .text = "" }, &fixtures.plain)));
    try std.testing.expect(!focusable(&fixtures.node("c", .container, &fixtures.plain)));
}

test "a node is a range, a region, a source or a files target by its widget and style" {
    const slider = fixtures.node("a", fixtures.slider(), &fixtures.plain);
    var locked = slider;
    locked.enabled = false;
    try std.testing.expect(isRange(&slider));
    try std.testing.expect(!isRange(&locked));
    const region: types.Widget = .{ .drag_region = .{ .label = "", .target = .window } };
    const edge = fixtures.node("b", region, &fixtures.plain);
    try std.testing.expect(isRegion(&edge));
    try std.testing.expect(!isRegion(&slider));
    const drag_drop: types.DragDrop = .{ .group = "g", .source = true, .target = null };
    const style: types.Style = .{ .drag_drop = drag_drop, .files_drop = true };
    const dragging = fixtures.node("c", .container, &style);
    try std.testing.expect(isSource(&dragging));
    try std.testing.expect(isFiles(&dragging));
    try std.testing.expect(!isSource(&slider));
    try std.testing.expect(!isFiles(&slider));
}

test "an edge hovers at its middle and presses on its line, the strip only at its top" {
    const Layout = @import("../layout/layout.zig").Layout;
    const label = "";
    const region: types.Widget = .{ .drag_region = .{ .label = label, .target = .local } };
    var list = [_]root.Node{
        fixtures.node("divider", .container, &fixtures.plain),
        fixtures.node("divider/drag", region, &fixtures.plain),
        fixtures.button("strip"),
        fixtures.node("page", .container, &fixtures.plain),
    };
    list[0].end, list[1].parent = .{ 2, 0 };
    const edge = fixtures.box(45, 4, 9, 92, 2);
    const grip = fixtures.box(45, 4, 9, 92, 2002);
    const strip = fixtures.box(0, 0, 50, 8, 2002);
    const page_box = fixtures.box(50, 0, 50, 100, 0);
    var boxes = [_]root.Box{ edge, grip, strip, page_box };
    for (boxes[0..3]) |*b| b.clip = .{ .x = 0, .y = 0, .w = 50, .h = 100 };
    const upper: root.Scene = .{ .id = 1, .list = list[0..3], .boxes = boxes[0..3] };
    const lower: root.Scene = .{ .id = 2, .list = list[3..], .boxes = boxes[3..] };
    const scenes = [_]root.Scene{ upper, lower };
    var events: @import("loop").Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    var probe: kbd.Probe = .{};
    const sink: root.Sink = .{
        .context = &probe,
        .outcome = kbd.Probe.outcome,
        .key = kbd.Probe.taken,
        .picture = kbd.Probe.picture,
    };
    var i: Interact = .{
        .gpa = std.testing.allocator,
        .win = &win,
        .painter = undefined,
        .texts = undefined,
        .layout = &l,
        .sink = sink,
        .scenes = &scenes,
    };
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer {
        state.deinit();
        i.assign(&i.hover, 0, null);
        l.gpa.free(l.hover.id);
        l.gpa.free(l.host.id);
    }
    const arena = state.allocator();
    motion(&i, arena, .{ .x = 49.5, .y = 50 });
    try std.testing.expectEqualStrings("divider/drag", i.hover.?.id);
    try std.testing.expectEqualStrings("divider/drag", l.hover.id);
    try std.testing.expect(win.frame_wanted and i.stale);
    try std.testing.expectEqual(@as(u32, 2), i.hit(.{ 47, 5 }).?.n);
    press(&i, arena, .{ .x = boxes[1].rect.x + 4, .y = 90, .button = 1 });
    try std.testing.expect(i.drag.local);
    try std.testing.expectEqualStrings("divider/drag", i.press.?.id);
    motion(&i, arena, .{ .x = 127, .y = 50, .button = 1 });
    release(&i, arena, .{ .x = 127, .y = 50, .button = 1 });
    try std.testing.expect(!i.drag.local and i.press == null);
    for ([_]window.Event{ .leave, .{ .press = .{ .x = 300, .y = 50, .button = 1 } } }) |e| {
        press(&i, arena, .{ .x = boxes[1].rect.x + 4, .y = 90, .button = 1 });
        i.event(arena, e);
        try std.testing.expect(!i.down and !i.drag.local and i.press == null);
    }
}

test "a header cell takes a press on its body or its right edge, a drag gives move, width, sort" {
    const gpa = std.testing.allocator;
    var state = std.heap.ArenaAllocator.init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    const rules = [_]Stub.Rule{.{ .id = "list", .event = .drag, .act = .call }};
    var v: Stub = .{ .rules = &rules };
    const columns = [_]types.WindowColumn{
        .{ .label = "Title", .sort = 1, .min_width = 90 },
        .{ .label = "Album", .sort = 1, .min_width = 60 },
    };
    var window_list = @import("../layout/list.zig").flat(1, 0);
    window_list.columns = &columns;
    const blank: types.Widget = .{ .text = "" };
    var list = [_]root.Node{
        fixtures.node("list", .{ .window_list = window_list }, &fixtures.plain),
        fixtures.node("line@a", .container, &fixtures.plain),
        fixtures.node("t-cell-0@a", blank, &fixtures.plain),
        fixtures.node("t-cell-1@a", blank, &fixtures.plain),
    };
    const parents = [_]u32{ types.none, 0, 1, 1 };
    const ends = [_]u32{ 4, 4, 3, 4 };
    const tipped = [_][]const u8{ "head", "", "edge", "" };
    for (&list, parents, ends, tipped) |*n, up, end, tip| {
        n.tip = tip;
        n.parent = up;
        n.end = end;
    }
    var boxes = [_]root.Box{
        fixtures.box(0, 0, 300, 200, 0),
        fixtures.box(0, 33, 300, 40, 0),
        fixtures.box(20, 40, 100, 20, 0),
        fixtures.box(132, 40, 80, 20, 0),
    };
    for (&boxes) |*b| b.clip = .{ .x = 0, .y = 0, .w = 300, .h = 200 };
    const scene: root.Scene = .{ .id = 1, .handler = v.handler(), .list = &list, .boxes = &boxes };
    const scenes = [_]root.Scene{scene};
    var events: @import("loop").Loop = try .init(gpa, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    const Layout = @import("../layout/layout.zig").Layout;
    var l: Layout = .{ .gpa = gpa, .texts = undefined };
    defer {
        l.gpa.free(l.hover.id);
        l.gpa.free(l.host.id);
    }
    const i = try Interact.open(gpa, &win, undefined, undefined, &l, v.sink());
    defer i.close();
    i.scenes = &scenes;
    const at: Hit = .{ .s = 0, .n = 0 };
    const cases = [_]struct { x: f32, head: ?Head }{
        .{ .x = 60, .head = .{ .slot = 0, .edge = false } },
        .{ .x = 121, .head = .{ .slot = 0, .edge = true } },
        .{ .x = 140, .head = .{ .slot = 1, .edge = false } },
        .{ .x = 130, .head = null },
    };
    for (cases) |case| {
        const found = heading(i, at, .{ case.x, 10 });
        try std.testing.expectEqual(case.head, if (found) |f| f.head else null);
    }
    try std.testing.expect(heading(i, at, .{ 60, 34 }) == null);
    press(i, arena, .{ .x = 60, .y = 10, .button = 1 });
    release(i, arena, .{ .x = 60, .y = 10, .button = 1 });
    try std.testing.expectEqualStrings("sort 0", v.last());
    v.stale = false;
    press(i, arena, .{ .x = 121, .y = 10, .button = 1 });
    motion(i, arena, .{ .x = 151, .y = 10, .button = 1 });
    try std.testing.expect(v.stale and v.live.?.held);
    try std.testing.expectEqual(@as(f64, 130), v.live.?.value);
    try std.testing.expectEqual(@as(u64, @intFromPtr(&list[2])), v.live.?.key);
    release(i, arena, .{ .x = 151, .y = 10, .button = 1 });
    try std.testing.expectEqualStrings("width 0 130", v.last());
    try std.testing.expect(!v.live.?.held);
    v.len = 0;
    press(i, arena, .{ .x = 213, .y = 10, .button = 1 });
    release(i, arena, .{ .x = 213, .y = 10, .button = 1 });
    try std.testing.expectEqualStrings("", v.last());
    try std.testing.expectEqual(@as(u64, @intFromPtr(&list[2])), v.live.?.key);
    press(i, arena, .{ .x = 60, .y = 10, .button = 1 });
    motion(i, arena, .{ .x = 220, .y = 10, .button = 1 });
    try std.testing.expect(i.drag.active and i.drag.to == 2);
    release(i, arena, .{ .x = 220, .y = 10, .button = 1 });
    try std.testing.expectEqualStrings("move 0 1", v.last());
    try std.testing.expect(i.press == null and !i.drag.active);
    try std.testing.expectEqual(@as(f64, 130), v.live.?.value);
    press(i, arena, .{ .x = 121, .y = 10, .button = 1 });
    motion(i, arena, .{ .x = 141, .y = 10, .button = 1 });
    i.event(arena, .leave);
    try std.testing.expectEqualStrings("width 0 120", v.last());
    try std.testing.expect(i.drag.head == null and !v.live.?.held);
    i.clicked_ms = 0;
    press(i, arena, .{ .x = 121, .y = 10, .button = 1 });
    motion(i, arena, .{ .x = 81, .y = 10, .button = 1 });
    try std.testing.expectEqual(@as(f64, 90), v.live.?.value);
    release(i, arena, .{ .x = 81, .y = 10, .button = 1 });
    try std.testing.expectEqualStrings("width 0 90", v.last());
    i.clicked_ms = 0;
    press(i, arena, .{ .x = 121, .y = 10, .button = 1 });
    release(i, arena, .{ .x = 121, .y = 10, .button = 1 });
    try std.testing.expectEqualStrings("width 0 90", v.last());
    press(i, arena, .{ .x = 122, .y = 10, .button = 1 });
    try std.testing.expectEqualStrings("reset 0", v.last());
    try std.testing.expect(!v.live.?.held and i.drag.head == null);
    release(i, arena, .{ .x = 122, .y = 10, .button = 1 });
    try std.testing.expectEqualStrings("reset 0", v.last());
    const tips = [_]struct { x: f32, y: f32, key: []const u8 }{
        .{ .x = 60, .y = 10, .key = "head" },
        .{ .x = 121, .y = 10, .key = "edge" },
        .{ .x = 60, .y = 45, .key = "" },
    };
    for (tips) |tip| {
        motion(i, arena, .{ .x = tip.x, .y = tip.y });
        try std.testing.expectEqualStrings(tip.key, i.tip.text);
    }
    motion(i, arena, .{ .x = 60, .y = 10 });
    i.setScenes(i.scenes);
    try std.testing.expectEqualStrings("head", i.tip.text);
    i.setScenes(&.{});
    try std.testing.expectEqualStrings("", i.tip.text);
}

test "a range drag sends each step and the final value; a gone or disabled knob drops it" {
    const gpa = std.testing.allocator;
    var state = std.heap.ArenaAllocator.init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    const rules = [_]Stub.Rule{.{ .id = "level", .event = .edit, .act = .call }};
    var v: Stub = .{ .rules = &rules };
    const knob: types.Widget = .{ .range = .{
        .label = "",
        .value = 0.5,
        .max = 1,
        .step = 0.02,
        .interactive = true,
    } };
    var list = [_]root.Node{fixtures.node("level", knob, &fixtures.plain)};
    var boxes = [_]root.Box{fixtures.box(0, 0, 100, 30, 0)};
    const scene: root.Scene = .{ .id = 1, .handler = v.handler(), .list = &list, .boxes = &boxes };
    const scenes = [_]root.Scene{scene};
    var events: @import("loop").Loop = try .init(gpa, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    const Layout = @import("../layout/layout.zig").Layout;
    var l: Layout = .{ .gpa = gpa, .texts = undefined };
    defer {
        l.gpa.free(l.hover.id);
        l.gpa.free(l.host.id);
    }
    var probe: kbd.Probe = .{};
    const sink: root.Sink = .{
        .context = &probe,
        .outcome = kbd.Probe.outcome,
        .key = kbd.Probe.taken,
        .picture = kbd.Probe.picture,
    };
    const i = try Interact.open(gpa, &win, undefined, undefined, &l, sink);
    defer i.close();
    i.scenes = &scenes;
    press(i, arena, .{ .x = 50, .y = 15, .button = 1 });
    i.stale = false;
    i.arrival = false;
    probe.sent = "";
    motion(i, arena, .{ .x = 90, .y = 15, .button = 1 });
    const shown = list[0].widget.range.value;
    try std.testing.expect(shown > 0.5);
    try std.testing.expect(!v.stale and !i.stale and i.arrival);
    try std.testing.expectEqual(shown, v.live.?.value);
    try std.testing.expectEqualStrings("level", probe.sent);
    probe.sent = "";
    motion(i, arena, .{ .x = 90, .y = 15, .button = 1 });
    try std.testing.expectEqualStrings("", probe.sent);
    try std.testing.expect(v.live.?.held);
    release(i, arena, .{ .x = 90, .y = 15, .button = 1 });
    try std.testing.expectEqualStrings("level", probe.sent);
    try std.testing.expect(!v.live.?.held and v.live.?.value == shown);
    const gone = try arena.dupe(root.Node, &list);
    const lost: root.Scene = .{ .id = 1, .handler = v.handler(), .list = gone, .boxes = &boxes };
    const swapped = [_]root.Scene{lost};
    for ([_][]const u8{ "level-gone", "level" }) |id| {
        i.scenes = &scenes;
        press(i, arena, .{ .x = 50, .y = 15, .button = 1 });
        motion(i, arena, .{ .x = 30, .y = 15, .button = 1 });
        try std.testing.expect(v.live.?.held);
        gone[0].id = id;
        gone[0].enabled = !std.mem.eql(u8, id, "level");
        i.scenes = &swapped;
        release(i, arena, .{ .x = 30, .y = 15, .button = 1 });
        try std.testing.expect(v.live == null);
    }
}

test "a wheel that scrolls the page closes the menu that a secondary press opened at the pointer" {
    const Layout = @import("../layout/layout.zig").Layout;
    const scrolling: types.Style = .{ .scroll_y = true };
    var list = [_]root.Node{
        fixtures.node("list", .container, &scrolling),
        fixtures.button("row"),
        fixtures.node("row-menu", fixtures.popup(true), &fixtures.plain),
        fixtures.button("row-menu/play"),
    };
    list[0].end = list.len;
    for (list[1..], 0..) |*kid, up| {
        kid.parent = @intCast(up);
        kid.end = list.len;
    }
    const boxes = [_]root.Box{
        fixtures.box(0, 0, 100, 100, 0),
        fixtures.box(0, 0, 100, 20, 0),
        fixtures.box(50, 40, 40, 30, 100000),
        fixtures.box(50, 40, 40, 30, 100000),
    };
    const scenes = [_]root.Scene{.{ .id = 1, .list = &list, .boxes = &boxes }};
    var events: @import("loop").Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer {
        var it = l.scenes.valueIterator();
        while (it.next()) |sc| sc.map.deinit(l.gpa);
        l.scenes.deinit(l.gpa);
    }
    try l.scenes.put(l.gpa, 1, .{});
    const map = &l.scenes.getPtr(1).?.map;
    const key = std.hash.Wyhash.hash(0, "list");
    try map.put(l.gpa, key, .{ .limit = .{ 0, 200 }, .view = .{ 100, 100 } });
    var probe: kbd.Probe = .{};
    const sink: root.Sink = .{
        .context = &probe,
        .outcome = kbd.Probe.outcome,
        .key = kbd.Probe.taken,
        .picture = kbd.Probe.picture,
    };
    var i: Interact = .{
        .gpa = std.testing.allocator,
        .win = &win,
        .painter = undefined,
        .texts = undefined,
        .layout = &l,
        .sink = sink,
        .scenes = &scenes,
    };
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    defer i.assign(&i.released, 0, null);
    const over_page: window.Scroll = .{
        .x = 5,
        .y = 60,
        .dx = 0,
        .dy = 9,
        .lines = .{ 0, 0 },
        .wheel = false,
        .modifiers = .{},
    };
    const over_menu: window.Scroll = .{
        .x = 60,
        .y = 50,
        .dx = 0,
        .dy = 9,
        .lines = .{ 0, 0 },
        .wheel = false,
        .modifiers = .{},
    };
    i.event(arena, .{ .scroll = over_page });
    try std.testing.expectEqual(9, map.get(key).?.scroll[1]);
    try std.testing.expectEqualStrings("", probe.sent);
    l.pointed = .{ .scene = 1, .key = std.hash.Wyhash.hash(0, "row"), .at = .{ 50, 40 } };
    i.event(arena, .{ .scroll = over_menu });
    try std.testing.expectEqual(9, map.get(key).?.scroll[1]);
    try std.testing.expectEqualStrings("", probe.sent);
    i.event(arena, .{ .scroll = over_page });
    try std.testing.expectEqual(18, map.get(key).?.scroll[1]);
    try std.testing.expectEqualStrings("row-menu", probe.sent);
}

test "a row popup after the closed pointer menu of its row stays open on a focus loss" {
    const Layout = @import("../layout/layout.zig").Layout;
    const frame: types.Style = .{ .width = 300, .height = 100 };
    const sized: types.Style = .{ .width = 1, .height = 1 };
    var list = [_]root.Node{
        fixtures.node("row", .container, &frame),
        fixtures.node("row-menu", fixtures.popup(false), &sized),
        fixtures.node("row-export-menu", fixtures.popup(true), &sized),
    };
    list[0].end = list.len;
    for (list[1..], 2..) |*kid, end| {
        kid.parent = 0;
        kid.end = @intCast(end);
    }
    var events: @import("loop").Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer {
        l.forget(1);
        l.scenes.deinit(l.gpa);
        l.motions.deinit(l.gpa);
    }
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const task: @import("../layout/layout.zig").Arrange = .{
        .scene = 1,
        .list = &list,
        .area = .{ .x = 0, .y = 0, .w = 400, .h = 500 },
        .now_ns = 0,
    };
    const below = l.arrange(arena, task)[2].rect;
    const row = std.hash.Wyhash.hash(0, "row");
    l.pointed = .{ .scene = 1, .key = row, .at = .{ 50, 40 }, .shown = true };
    const boxes = l.arrange(arena, task);
    try std.testing.expectEqual(0, l.pointed.key);
    try fixtures.expectRect(below, boxes[2].rect);
    const scenes = [_]root.Scene{.{ .id = 1, .list = &list, .boxes = boxes }};
    var probe: kbd.Probe = .{};
    const sink: root.Sink = .{
        .context = &probe,
        .outcome = kbd.Probe.outcome,
        .key = kbd.Probe.taken,
        .picture = kbd.Probe.picture,
    };
    var i: Interact = .{
        .gpa = std.testing.allocator,
        .win = &win,
        .painter = undefined,
        .texts = undefined,
        .layout = &l,
        .sink = sink,
        .scenes = &scenes,
    };
    i.event(arena, .{ .focus = false });
    try std.testing.expectEqualStrings("", probe.sent);
    l.pointed = .{ .scene = 1, .key = row, .at = .{ 50, 40 } };
    i.event(arena, .{ .focus = false });
    try std.testing.expectEqualStrings("row-export-menu", probe.sent);
}

test "a press in a submenu also presses the menu of its row, a press in a row menu does not" {
    const art: types.Widget = .{
        .image = .{ .url = "", .alt = "", .flip_y = false, .opacity = 1 },
    };
    var list = [_]root.Node{
        fixtures.node("hud", fixtures.popup(true), &fixtures.plain),
        fixtures.node("row", art, &fixtures.plain),
        fixtures.node("row-menu", fixtures.popup(true), &fixtures.plain),
        fixtures.node("add/row", .container, &fixtures.plain),
        fixtures.node("add", art, &fixtures.plain),
        fixtures.node("add-menu", fixtures.popup(true), &fixtures.plain),
        fixtures.node("add-menu/list", art, &fixtures.plain),
        fixtures.node("row-menu/play", art, &fixtures.plain),
    };
    const parents = [_]u32{ types.none, 0, 1, 2, 3, 3, 5, 2 };
    const ends = [_]u32{ 8, 8, 8, 7, 5, 7, 7, 8 };
    for (&list, parents, ends) |*node, up, end| {
        node.parent = up;
        node.end = end;
    }
    const menu_layer = 100000;
    const boxes = [_]root.Box{
        fixtures.box(0, 0, 100, 100, 0),
        fixtures.box(0, 0, 100, 20, 0),
        fixtures.box(10, 30, 40, 40, menu_layer),
        fixtures.box(10, 30, 40, 10, menu_layer),
        fixtures.box(10, 30, 40, 10, menu_layer),
        fixtures.box(55, 30, 40, 40, 2 * menu_layer),
        fixtures.box(55, 30, 40, 10, 2 * menu_layer),
        fixtures.box(10, 50, 40, 10, menu_layer),
    };
    const scenes = [_]root.Scene{.{ .id = 1, .list = &list, .boxes = &boxes }};
    var events: @import("loop").Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    const Layout = @import("../layout/layout.zig").Layout;
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    l.pointed = .{ .scene = 1, .key = std.hash.Wyhash.hash(0, "row"), .at = .{ 10, 30 } };
    var probe: kbd.Probe = .{};
    const sink: root.Sink = .{
        .context = &probe,
        .outcome = kbd.Probe.outcome,
        .key = kbd.Probe.taken,
        .picture = kbd.Probe.picture,
    };
    var i: Interact = .{
        .gpa = std.testing.allocator,
        .win = &win,
        .painter = undefined,
        .texts = undefined,
        .layout = &l,
        .sink = sink,
        .scenes = &scenes,
    };
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    defer i.assign(&i.released, 0, null);
    const cases = [_]struct { [2]f32, []const u8 }{
        .{ .{ 60, 35 }, "row-menu" },
        .{ .{ 20, 55 }, "row-menu/play" },
    };
    for (cases) |case| {
        const at: window.Pointer = .{ .x = case[0][0], .y = case[0][1], .button = 1 };
        press(&i, arena, at);
        release(&i, arena, at);
        try std.testing.expectEqualStrings(case[1], probe.sent);
    }
}

test "no pointer handler reads an old scene after a send that clears the scenes" {
    const P = kbd.Probe;
    const Clear = struct {
        i: *Interact,
        sent: [3][]const u8 = .{ "", "", "" },
        count: u32 = 0,

        fn outcome(context: *anyopaque, _: u32, n: *const root.Node, _: root.Outcome) void {
            const clear: *@This() = @ptrCast(@alignCast(context));
            clear.sent[clear.count] = n.id;
            clear.count += 1;
            clear.i.scenes = clear.i.scenes[0..0];
        }
    };
    const art: types.Widget = .{
        .image = .{ .url = "", .alt = "", .flip_y = false, .opacity = 1 },
    };
    const dragged: types.DragDrop = .{ .group = "g", .source = true, .target = null };
    const source: types.Style = .{ .drag_drop = dragged };
    var list = [_]root.Node{
        fixtures.node("menu", fixtures.popup(true), &fixtures.plain),
        fixtures.node("add/row", .container, &fixtures.plain),
        fixtures.node("add", art, &fixtures.plain),
        fixtures.node("add-menu", fixtures.popup(true), &fixtures.plain),
        fixtures.node("add-menu/list", art, &fixtures.plain),
        fixtures.node("go", art, &fixtures.plain),
        fixtures.node("drag", .container, &source),
    };
    const none = types.none;
    const parents = [_]u32{ none, 0, 1, 1, 3, none, none };
    const ends = [_]u32{ 5, 5, 3, 5, 5, 1, 2 };
    for (&list, parents, ends) |*node, up, end| {
        node.parent = up;
        node.end = end;
    }
    const menu_layer = 100000;
    const boxes = [_]root.Box{
        fixtures.box(10, 30, 40, 40, menu_layer),
        fixtures.box(10, 30, 40, 10, menu_layer),
        fixtures.box(10, 30, 40, 10, menu_layer),
        fixtures.box(55, 30, 40, 40, 2 * menu_layer),
        fixtures.box(55, 30, 40, 10, 2 * menu_layer),
        fixtures.box(0, 0, 100, 20, 0),
        fixtures.box(0, 50, 100, 20, 0),
    };
    const scenes = [_]root.Scene{
        .{ .id = 1, .list = list[0..5], .boxes = boxes[0..5] },
        .{ .id = 2, .list = list[5..], .boxes = boxes[5..] },
    };
    const gpa = std.testing.allocator;
    var events: @import("loop").Loop = try .init(gpa, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    const Layout = @import("../layout/layout.zig").Layout;
    var l: Layout = .{ .gpa = gpa, .texts = undefined };
    const i = try Interact.open(gpa, &win, undefined, undefined, &l, undefined);
    defer i.close();
    var clear: Clear = .{ .i = i };
    i.sink = .{ .context = &clear, .outcome = Clear.outcome, .key = P.taken, .picture = P.picture };
    var state = std.heap.ArenaAllocator.init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    const item: window.Pointer = .{ .x = 60, .y = 35, .button = 1 };
    i.scenes = &scenes;
    press(i, arena, item);
    release(i, arena, item);
    try std.testing.expect(clear.count == 1 and i.press == null);
    i.scenes = &scenes;
    press(i, arena, .{ .x = 5, .y = 5, .button = 3 });
    try std.testing.expectEqual(2, clear.count);
    try std.testing.expect(Interact.is(i.released, 1, "menu"));
    i.scenes = scenes[1..];
    press(i, arena, .{ .x = 5, .y = 55, .button = 1 });
    motion(i, arena, .{ .x = 50, .y = 90, .button = 1 });
    const sent = [_][]const u8{ "add-menu/list", "menu", "drag" };
    for (sent, clear.sent) |want, got| try std.testing.expectEqualStrings(want, got);
}

test "a pointer runs hover actions on entry only; a press on an activate row marks it pressed" {
    const gpa = std.testing.allocator;
    const rules = [_]Stub.Rule{
        .{ .id = "add", .event = .press, .act = .toggle },
        .{ .id = "add", .event = .hover, .act = .set },
        .{ .id = "next", .event = .press, .act = .toggle },
        .{ .id = "row", .event = .activate, .act = .toggle },
    };
    var v: Stub = .{ .rules = &rules };
    var state = std.heap.ArenaAllocator.init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    const pointer: types.Widget = .{ .gesture = .{ .pointer = true } };
    var list = [_]root.Node{
        fixtures.node("menu", .container, &fixtures.plain),
        fixtures.button("next"),
        fixtures.button("add"),
        fixtures.node("row", pointer, &fixtures.plain),
    };
    const parents = [_]u32{ types.none, 0, 0, 0 };
    const ends = [_]u32{ 4, 2, 3, 4 };
    for (&list, parents, ends) |*n, up, end| {
        n.parent = up;
        n.end = end;
    }
    const boxes = [_]root.Box{
        fixtures.box(0, 0, 100, 100, 0),
        fixtures.box(0, 0, 100, 20, 0),
        fixtures.box(0, 30, 100, 20, 0),
        fixtures.box(0, 60, 100, 20, 0),
    };
    const scene: root.Scene = .{ .id = 1, .handler = v.handler(), .list = &list, .boxes = &boxes };
    const scenes = [_]root.Scene{scene};
    var events: @import("loop").Loop = try .init(gpa, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    var l: @import("../layout/layout.zig").Layout = .{ .gpa = gpa, .texts = undefined };
    defer {
        l.gpa.free(l.hover.id);
        l.gpa.free(l.host.id);
    }
    var probe: kbd.Probe = .{};
    const sink: root.Sink = .{
        .context = &probe,
        .outcome = kbd.Probe.outcome,
        .key = kbd.Probe.taken,
        .picture = kbd.Probe.picture,
    };
    const i = try Interact.open(gpa, &win, undefined, undefined, &l, sink);
    defer i.close();
    i.scenes = &scenes;
    try std.testing.expect(!v.flag);
    motion(i, arena, .{ .x = 50, .y = 35 });
    try std.testing.expect(v.flag);
    press(i, arena, .{ .x = 50, .y = 35, .button = 1 });
    release(i, arena, .{ .x = 50, .y = 35, .button = 1 });
    try std.testing.expect(!v.flag);
    motion(i, arena, .{ .x = 60, .y = 40 });
    try std.testing.expect(!v.flag);
    motion(i, arena, .{ .x = 50, .y = 5 });
    try std.testing.expect(!v.flag);
    try std.testing.expectEqualStrings("add", probe.sent);
    motion(i, arena, .{ .x = 50, .y = 35 });
    try std.testing.expect(v.flag);
    i.stale = false;
    _ = i.takeArrival();
    press(i, arena, .{ .x = 50, .y = 65, .button = 1 });
    try std.testing.expectEqualStrings("row", i.press.?.id);
    try std.testing.expect(i.takeArrival() and !i.stale);
    release(i, arena, .{ .x = 50, .y = 65, .button = 1 });
    try std.testing.expect(i.press == null and v.flag);
}

test "a press that sends an intent stays pressed and asks a frame before any answer" {
    const gpa = std.testing.allocator;
    const rules = [_]Stub.Rule{.{ .id = "go", .event = .press, .act = .call }};
    var v: Stub = .{ .rules = &rules };
    var state = std.heap.ArenaAllocator.init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    var list = [_]root.Node{fixtures.button("go")};
    const boxes = [_]root.Box{fixtures.box(0, 0, 100, 20, 0)};
    const scene: root.Scene = .{ .id = 1, .handler = v.handler(), .list = &list, .boxes = &boxes };
    const scenes = [_]root.Scene{scene};
    var events: @import("loop").Loop = try .init(gpa, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    var l: @import("../layout/layout.zig").Layout = .{ .gpa = gpa, .texts = undefined };
    defer {
        l.gpa.free(l.hover.id);
        l.gpa.free(l.host.id);
    }
    var probe: kbd.Probe = .{};
    const sink: root.Sink = .{
        .context = &probe,
        .outcome = kbd.Probe.outcome,
        .key = kbd.Probe.taken,
        .picture = kbd.Probe.picture,
    };
    const i = try Interact.open(gpa, &win, undefined, undefined, &l, sink);
    defer i.close();
    i.scenes = &scenes;
    press(i, arena, .{ .x = 50, .y = 10, .button = 1 });
    release(i, arena, .{ .x = 50, .y = 10, .button = 1 });
    try std.testing.expectEqualStrings("go", probe.sent);
    try std.testing.expect(i.waiting and Interact.is(i.released, 1, "go"));
    try std.testing.expect(i.takeArrival() and win.frame_wanted);
    try std.testing.expect(i.stateOf(1, "go").pressed);
    i.event(arena, .{ .press = .{ .x = 50, .y = 10, .button = 1 } });
    try std.testing.expect(!i.waiting);
}

test "a grid scroll that moves the rows under a hovered tile leaves no tile hovered" {
    const Layout = @import("../layout/layout.zig").Layout;
    const scrolling: types.Style = .{ .scroll_y = true };
    var list = [_]root.Node{
        fixtures.node("people-tiles", .container, &scrolling),
        fixtures.button("tiles-card@a"),
        fixtures.button("tiles-card@b"),
    };
    const ends = [_]u32{ 3, 2, 3 };
    const ups = [_]u32{ types.none, 0, 0 };
    for (&list, ends, ups) |*n, end, up| {
        n.end = end;
        n.parent = up;
    }
    const boxes = [_]root.Box{
        fixtures.box(0, 0, 100, 100, 0),
        fixtures.box(0, 0, 100, 40, 0),
        fixtures.box(0, 50, 100, 40, 0),
    };
    const scenes = [_]root.Scene{.{ .id = 1, .list = &list, .boxes = &boxes }};
    var events: @import("loop").Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    var l: Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer {
        var it = l.scenes.valueIterator();
        while (it.next()) |sc| sc.map.deinit(l.gpa);
        l.scenes.deinit(l.gpa);
        l.gpa.free(l.hover.id);
        l.gpa.free(l.host.id);
    }
    try l.scenes.put(l.gpa, 1, .{});
    const map = &l.scenes.getPtr(1).?.map;
    const key = std.hash.Wyhash.hash(0, "people-tiles");
    try map.put(l.gpa, key, .{ .limit = .{ 0, 200 }, .view = .{ 100, 100 } });
    var probe: kbd.Probe = .{};
    const sink: root.Sink = .{
        .context = &probe,
        .outcome = kbd.Probe.outcome,
        .key = kbd.Probe.taken,
        .picture = kbd.Probe.picture,
    };
    var i: Interact = .{
        .gpa = std.testing.allocator,
        .win = &win,
        .painter = undefined,
        .texts = undefined,
        .layout = &l,
        .sink = sink,
        .scenes = &scenes,
    };
    defer i.assign(&i.hover, 0, null);
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    motion(&i, state.allocator(), .{ .x = 50, .y = 20 });
    try std.testing.expectEqualStrings("tiles-card@a", l.hover.id);
    const wheel: window.Scroll = .{
        .x = 50,
        .y = 20,
        .dx = 0,
        .dy = 50,
        .lines = .{ 0, 0 },
        .wheel = false,
        .modifiers = .{},
    };
    try std.testing.expect(scroll(&i, wheel));
    try std.testing.expectEqual(50, map.get(key).?.scroll[1]);
    try std.testing.expect(i.hover == null);
    try std.testing.expectEqualStrings("", l.hover.id);
}
