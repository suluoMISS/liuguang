// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const hash = std.hash.Wyhash.hash;
const Allocator = std.mem.Allocator;
const types = @import("../types.zig");
const units = @import("../units.zig");
const window = @import("../window/window.zig");
const Painter = @import("../paint/paint.zig").Painter;
const Text = @import("../text/text.zig").Text;
const layout = @import("../layout/layout.zig");
const controls = @import("../layout/controls.zig");
const dmg = @import("damage.zig");
const ptr = @import("pointer.zig");
const kbd = @import("keys.zig");
const ted = @import("edit.zig");
pub const history = @import("history.zig");
pub const History = history.History;
pub const selection = @import("selection.zig");
pub const Selection = selection.Selection;

pub const Rect = units.Rect;
pub const Node = types.Node;
pub const Box = layout.Box;
pub const Input = types.Input;
pub const Error = Allocator.Error;

pub const LiveUpdate = union(enum) {
    range: struct { node: *const Node, value: f64 },
    column: struct { cell: *const Node, slot: u32, width: f64 },
};

pub const Outcome = struct {
    changed: bool = false,
    pending: bool = false,
    handled: bool = false,
    event: types.Event = .press,
    input: Input = .{},
    payload: ?*anyopaque = null,
};

pub const Handler = struct {
    context: *anyopaque,
    is_dirty: *const fn (*anyopaque) bool,
    mark_dirty: *const fn (*anyopaque) void,
    handles: *const fn (*anyopaque, *const Node, types.Event) bool,
    event: *const fn (*anyopaque, Allocator, *const Node, types.Event, Input) Error!Outcome,
    set_live: *const fn (*anyopaque, LiveUpdate) bool,
    finish_live: *const fn (*anyopaque) ?f64,
    clear_live: *const fn (*anyopaque) void,
};

pub const Scene = struct {
    id: u32,
    handler: ?Handler = null,
    list: []const Node,
    boxes: []const Box,
    frames: []const layout.Frame = &.{},
    host: ?struct { scene: u32, id: []const u8 } = null,
    shape: Shape = .{},
};
pub const Rim = enum { none, start, end };
pub const Shape = struct { round: f32 = 0, lifted: bool = false, rim: Rim = .none };
const Rows = struct { rows: layout.Rows, got: [2]u64, seen: u32, laid: layout.Rows };
pub const Sink = struct {
    context: *anyopaque,
    outcome: *const fn (*anyopaque, scene: u32, node: *const Node, outcome: Outcome) void,
    key: *const fn (*anyopaque, key: window.Key) bool,
    picture: *const fn (*anyopaque, scene: u32, url: []const u8) bool,
};

pub const Ref = struct { scene: u32, id: []u8 };
pub const Hit = struct { s: usize, n: u32 };

pub fn inside(r: Rect, p: [2]f32) bool {
    return p[0] >= r.x and p[1] >= r.y and p[0] < r.x + r.w and p[1] < r.y + r.h;
}

pub const Interact = struct {
    gpa: Allocator,
    win: *window.Window,
    painter: *Painter,
    texts: *Text,
    layout: *layout.Layout,
    sink: Sink,
    scenes: []const Scene = &.{},
    rows: std.HashMapUnmanaged(u64, Rows, units.Hashed, 80) = .empty,
    stamp: u32 = 0,
    stale: bool = false,
    dirty: [2]Rect = @splat(.{}),
    asked: std.StringHashMapUnmanaged(bool) = .empty,
    arrival: bool = false,
    input_ns: u64 = 0,
    point: [2]f32 = .{ 0, 0 },
    hover: ?Ref = null,
    tip: struct { id: u64 = 0, text: []const u8 = "" } = .{},
    press: ?Ref = null,
    released: ?Ref = null,
    waiting: bool = false,
    focus_ref: ?Ref = null,
    lens: ?Ref = null,
    keyed: bool = false,
    down: bool = false,
    used: bool = false,
    close_asked: bool = false,
    main_asked: bool = false,
    clicked_ms: u64 = 0,
    clicked_at: [2]f32 = .{ 0, 0 },
    title_h: f32 = 0,
    drag: ptr.Drag = .{},
    ed: ted.Edit = .{},
    sel: selection.Selection = .{},

    pub fn open(
        gpa: Allocator,
        win: *window.Window,
        painter: *Painter,
        texts: *Text,
        lay: *layout.Layout,
        sink: Sink,
    ) Error!*Interact {
        const i = try gpa.create(Interact);
        i.* = .{
            .gpa = gpa,
            .win = win,
            .painter = painter,
            .texts = texts,
            .layout = lay,
            .sink = sink,
        };
        return i;
    }

    pub fn close(i: *Interact) void {
        const rs = .{ &i.hover, &i.press, &i.released, &i.focus_ref, &i.lens };
        inline for (rs ++ .{ &i.drag.source, &i.drag.drop }) |r| i.assign(r, 0, null);
        i.ed.deinit(i.gpa);
        i.sel.deinit(i.gpa);
        i.rows.deinit(i.gpa);
        var it = i.asked.keyIterator();
        while (it.next()) |k| i.gpa.free(k.*);
        i.asked.deinit(i.gpa);
        i.gpa.destroy(i);
    }

    pub fn forget(i: *Interact, url: []const u8) void {
        if (i.asked.fetchRemove(url)) |kv| i.gpa.free(kv.key);
    }

    pub fn retry(i: *Interact) void {
        dmg.again(i);
        while (true) {
            var it = i.asked.iterator();
            const key = while (it.next()) |e| {
                if (e.value_ptr.*) break e.key_ptr.*;
            } else return;
            _ = i.asked.remove(key);
            i.gpa.free(key);
        }
    }

    pub fn setScenes(i: *Interact, scenes: []const Scene) void {
        i.scenes = scenes;
        if (i.tip.id != 0) i.tip.text = found: {
            for (scenes) |sc| for (sc.list) |n| {
                if (n.tip.len != 0 and hash(0, n.tip) == i.tip.id) break :found n.tip;
            };
            break :found "";
        };
        if (scenes.len == 0) return;
        i.stamp +%= 1;
        ted.refresh(i);
        if (ptr.openPopup(i)) |o| if (i.scenes[o.s].list[o.n].widget.popup.keyboard) |kb| {
            const sc = i.scenes[o.s];
            const at = i.findRef(i.focus_ref);
            const typing = ted.current(i) != null;
            if (!typing and !ptr.within(o, sc.list[o.n].end, at)) i.focus(sc.id, kb.query);
        };
        while (i.pendingRows()) |r| {
            var arena = std.heap.ArenaAllocator.init(i.gpa);
            defer arena.deinit();
            i.send(arena.allocator(), r.s, r.n, .edit, .{ .rows = r.rows });
        }
        const before = i.rows.count();
        var it = i.rows.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.seen != i.stamp) i.rows.removeByPtr(entry.key_ptr);
        }
        if (i.rows.count() != before) i.rows.rehash(units.Hashed{});
    }

    fn pendingRows(i: *Interact) ?struct { s: usize, n: u32, rows: [2]u64 } {
        for (i.scenes, 0..) |sc, s| {
            const handler = sc.handler orelse continue;
            for (sc.list, 0..) |*node, n| {
                if (node.widget != .window_list) continue;
                const rows = i.layout.rows(sc.id, node.id) orelse continue;
                if (rows.end <= rows.first) continue;
                const wl = node.widget.window_list;
                const slot = i.rows.getOrPut(i.gpa, hash(sc.id, node.id)) catch continue;
                const have = wl.ranges;
                const got: [2]u64 = if (have.len > 0)
                    .{ have[0].start, have[0].len }
                else
                    .{ 0, 0 };
                const lo = rows.first -| 16;
                const hi = @min(wl.total, rows.end +| 16);
                const built = if (node.end > n + 1) sc.list[node.end - 1].row + 1 else 0;
                const head = if (built != 0) sc.list[n + 1].row else 0;
                const covered = built != 0 and head <= rows.first and rows.end <= built;
                const old = slot.value_ptr;
                if (slot.found_existing) {
                    const same = old.rows.first == rows.first and old.rows.end == rows.end;
                    if (covered and !std.meta.eql(old.laid, rows)) {
                        handler.mark_dirty(handler.context);
                        i.redraw();
                    }
                    old.seen = i.stamp;
                    old.laid = rows;
                    if (covered or (same and std.meta.eql(old.got, got))) continue;
                }
                old.* = .{ .rows = rows, .got = got, .seen = i.stamp, .laid = rows };
                if (covered) continue;
                return .{ .s = s, .n = @intCast(n), .rows = .{ lo, hi } };
            }
        }
        return null;
    }

    pub fn event(i: *Interact, arena: Allocator, e: window.Event) void {
        const urgent = switch (e) {
            .press, .release, .scroll => true,
            .motion => i.down,
            .key => |k| k.down,
            else => false,
        };
        if (urgent) i.input_ns = units.clock(.MONOTONIC);
        if (urgent) i.win.draw_now = true;
        if (urgent and (e == .press or e == .key)) i.waiting = false;
        if (i.down and (e == .leave or (e == .press and e.press.button == 1))) {
            i.used = true;
            ptr.release(i, arena, .{ .x = i.point[0], .y = i.point[1], .button = 1 });
        }
        var lost = false;
        switch (e) {
            .motion => |p| ptr.motion(i, arena, p),
            .press => |p| ptr.press(i, arena, p),
            .release => |p| ptr.release(i, arena, p),
            .leave => {
                if (!i.down) i.drag.head = null;
                i.tip = .{};
                i.setHover(null);
            },
            .scroll => |s| lost = ptr.scroll(i, s),
            .files => |paths| ptr.files(i, arena, paths),
            .key => |k| kbd.key(i, arena, k),
            .focus => |on| {
                ted.windowFocus(i, on);
                lost = !on;
            },
            .text, .paste => |s| ted.typed(i, s),
            .preedit => |p| ted.preedit(i, p),
            .delete_text => |d| ted.deleteAround(i, d),
            .resize => lost = true,
            .frame, .close, .disconnected, .token, .appearance, .paste_image => {},
        }
        if (!lost) return;
        const menu = ptr.openPopup(i) orelse return;
        const sc = i.scenes[menu.s];
        if (sc.handler) |h| if (h.is_dirty(h.context)) return;
        const opener = sc.list[menu.n].parent;
        if (opener == types.none) return;
        const pointed = i.layout.pointed;
        if (pointed.scene != sc.id or pointed.key != hash(0, sc.list[opener].id)) return;
        if (i.target(menu, &.{.press})) |t| i.send(arena, t.s, t.n, .press, .{});
    }

    pub const arrived = dmg.arrive;
    pub const shortcut = kbd.shortcut;
    pub const cycle = kbd.cycle;

    pub fn takeArrival(i: *Interact) bool {
        defer i.arrival = false;
        return i.arrival;
    }

    pub fn redraw(i: *Interact) void {
        i.stale = true;
        i.win.requestFrame(0);
    }

    pub fn follow(i: *Interact) void {
        if (i.layout.stale) return i.redraw();
        for (i.layout.motions.items) |m| i.painter.animate(m) catch return i.redraw();
        i.layout.motions.clearRetainingCapacity();
        i.win.requestFrame(0);
    }

    pub const paint = dmg.paintAll;

    pub fn show(i: *Interact) bool {
        i.painter.show();
        return i.painter.drawn();
    }

    pub fn focus(i: *Interact, scene: u32, id: ?[]const u8) void {
        const same = if (i.focus_ref) |r|
            id != null and r.scene == scene and std.mem.eql(u8, r.id, id.?)
        else
            id == null;
        if (same) return;
        var next: ?Ref = null;
        i.assign(&next, scene, id);
        ted.leave(i);
        var grows = false;
        for ([2]?Ref{ i.focus_ref, next }) |ref| {
            const h = i.findRef(ref) orelse continue;
            const list = i.scenes[h.s].list;
            var up = h.n;
            while (up != types.none and !grows) : (up = list[up].parent) {
                grows = list[up].style.focus_width != null;
            }
        }
        if (grows) i.redraw() else i.touchRef(i.focus_ref orelse next);
        if (i.focus_ref) |r| i.gpa.free(r.id);
        i.focus_ref = next;
        ted.enter(i);
    }

    pub fn focused(i: *const Interact) ?[]const u8 {
        return if (i.focus_ref) |r| r.id else null;
    }

    pub fn assign(i: *Interact, slot: *?Ref, scene: u32, id: ?[]const u8) void {
        if (slot.*) |r| i.gpa.free(r.id);
        slot.* = null;
        if (id) |v| {
            const copy = i.gpa.dupe(u8, v) catch return;
            slot.* = .{ .scene = scene, .id = copy };
        }
    }

    pub fn is(ref: ?Ref, scene: u32, id: []const u8) bool {
        const r = ref orelse return false;
        return r.scene == scene and std.mem.eql(u8, r.id, id);
    }

    pub fn find(i: *const Interact, scene: u32, id: []const u8) ?Hit {
        for (i.scenes, 0..) |sc, s| {
            if (sc.id != scene) continue;
            for (sc.list, 0..) |*node, n| {
                if (std.mem.eql(u8, node.id, id)) return .{ .s = s, .n = @intCast(n) };
            }
        }
        return null;
    }

    pub fn findRef(i: *const Interact, ref: ?Ref) ?Hit {
        const r = ref orelse return null;
        return i.find(r.scene, r.id);
    }

    pub fn touchRef(i: *Interact, ref: ?Ref) void {
        if (ref == null) return;
        i.arrival = true;
        i.win.requestFrame(0);
    }

    pub fn stateOf(i: *const Interact, scene: u32, id: []const u8) controls.State {
        const hovered = is(i.hover, scene, id);
        const held = i.down and i.drag.axis == null and i.drag.head == null and !i.drag.local;
        const pressed = (held and is(i.press, scene, id)) or is(i.released, scene, id);
        const foc = is(i.focus_ref, scene, id);
        return .{ .hovered = hovered, .pressed = pressed, .focused = foc, .ring = i.keyed and foc };
    }

    pub fn editOf(i: *Interact, scene: u32, node: *const Node) ?*const controls.Edit {
        if (!is(i.focus_ref, scene, node.id) or !ted.editable(node)) return null;
        return ted.view(i);
    }

    pub fn rest(i: *const Interact, sc: Scene, frame: u32, p: [2]f32, now: u64) [2]f32 {
        var q = p;
        var at = frame;
        while (at != types.none) : (at = sc.frames[at].parent) {
            const f = sc.frames[at];
            const d = i.layout.drift(sc.id, f, &sc.list[f.node], now);
            q = .{ q[0] - d[0], q[1] - d[1] };
        }
        return q;
    }

    pub fn hit(i: *const Interact, p: [2]f32) ?Hit {
        const now = units.clock(.MONOTONIC);
        var best: ?Hit = null;
        var top: i32 = 0;
        for (i.scenes, 0..) |sc, s| for (sc.boxes, sc.list, 0..) |b, *node, n| {
            if (!b.shown) continue;
            const q = i.rest(sc, b.frame, p, now);
            const slid = b.frame != types.none and sc.frames[b.frame].scroll;
            const seen = if (slid) i.rest(sc, sc.frames[b.frame].parent, p, now) else q;
            if (!inside(b.clip, seen) or !inside(b.rect, q)) continue;
            const passive = sc.handler != null and node.widget == .container and
                !node.interactive and node.style.background[3] == 0 and
                !node.style.scroll_x and !node.style.scroll_y;
            if (passive) continue;
            if (best != null and b.layer < top) continue;
            best, top = .{ .{ .s = s, .n = @intCast(n) }, b.layer };
        };
        return best;
    }

    pub fn interactive(i: *const Interact, h: Hit, ev: types.Event) bool {
        const sc = i.scenes[h.s];
        const node = &sc.list[h.n];
        if (!node.enabled) return false;
        if (sc.handler) |handler| return handler.handles(handler.context, node, ev);
        return node.widget != .container and node.widget != .text;
    }

    pub fn target(i: *const Interact, from: Hit, events: []const types.Event) ?Hit {
        for (events) |ev| {
            var h = from;
            while (true) {
                if (i.interactive(h, ev)) return h;
                const parent = i.scenes[h.s].list[h.n].parent;
                if (parent == types.none) break;
                h.n = parent;
            }
        }
        return null;
    }

    pub fn send(
        i: *Interact,
        arena: Allocator,
        s: usize,
        n: u32,
        ev: types.Event,
        input: Input,
    ) void {
        const sc = i.scenes[s];
        const node = &sc.list[n];
        var out: Outcome = .{ .event = ev, .input = input };
        if (sc.handler) |handler| {
            out = handler.event(handler.context, arena, node, ev, input) catch return;
            out.event = ev;
            out.input = input;
        }
        if (ev == .press) i.waiting = out.pending;
        const opens = ev == .press and (node.widget == .choice or node.widget == .menu);
        const quiet = !out.handled and !out.changed and !out.pending;
        if (sc.handler != null and !opens and quiet) return;
        if (sc.handler == null or out.changed) i.redraw() else i.touchRef(i.released);
        i.sink.outcome(i.sink.context, sc.id, node, out);
    }

    pub fn setHover(i: *Interact, h: ?Hit) void {
        const old = i.hover;
        const scene: u32 = if (h) |v| i.scenes[v.s].id else 0;
        const id: ?[]const u8 = if (h) |v| i.scenes[v.s].list[v.n].id else null;
        const same = if (id) |v| is(old, scene, v) else old == null;
        if (same) return;
        const host = if (h) |v| i.scenes[v.s].host else null;
        i.layout.mark(&i.layout.host, if (host) |x| x.scene else 0, if (host) |x| x.id else null);
        i.redraw();
        if (old) |r| i.layout.mark(&i.layout.hover, r.scene, null);
        i.assign(&i.hover, scene, id);
        if (id != null) i.layout.mark(&i.layout.hover, scene, id);
    }
};
const fixtures = @import("../fixtures.zig");

test "a point on the top left edge is inside and a point on the bottom right edge is outside" {
    const r: Rect = .{ .x = 10, .y = 10, .w = 10, .h = 10 };
    try std.testing.expect(inside(r, .{ 10, 10 }));
    try std.testing.expect(inside(r, .{ 19.5, 19.5 }));
    try std.testing.expect(!inside(r, .{ 20, 15 }));
    try std.testing.expect(!inside(r, .{ 15, 9 }));
}

test "hit gives the node of the highest layer under the point; on one layer the later node wins" {
    const list = [_]Node{
        fixtures.node("root", .container, &fixtures.plain),
        fixtures.button("a"),
        fixtures.button("b"),
        fixtures.button("low"),
        fixtures.button("hidden"),
        fixtures.node("label", .{ .text = "Play" }, &fixtures.plain),
        fixtures.button("play"),
    };
    var boxes = [_]Box{
        fixtures.box(0, 0, 100, 100, 0),
        fixtures.box(10, 10, 40, 40, 0),
        fixtures.box(30, 30, 40, 40, 0),
        fixtures.box(30, 30, 40, 40, -1),
        fixtures.box(80, 80, 10, 10, 0),
        fixtures.box(10, 76, 20, 8, 0),
        fixtures.box(4, 72, 40, 16, 0),
    };
    boxes[4].shown = false;
    const scenes = [_]Scene{.{ .id = 1, .list = &list, .boxes = &boxes }};
    var i: Interact = undefined;
    i.scenes = &scenes;
    try std.testing.expectEqual(@as(u32, 0), i.hit(.{ 5, 5 }).?.n);
    try std.testing.expectEqual(@as(u32, 1), i.hit(.{ 15, 15 }).?.n);
    try std.testing.expectEqual(@as(u32, 2), i.hit(.{ 40, 40 }).?.n);
    try std.testing.expectEqual(@as(u32, 0), i.hit(.{ 85, 85 }).?.n);
    try std.testing.expectEqual(@as(u32, 6), i.hit(.{ 20, 80 }).?.n);
    try std.testing.expect(i.hit(.{ 150, 50 }) == null);
}

test "a target climbs from a passive node to its enabled control" {
    var list = [_]Node{
        fixtures.node("root", .container, &fixtures.plain),
        fixtures.node("label", .{ .text = "t" }, &fixtures.plain),
        fixtures.button("go"),
        fixtures.button("off"),
    };
    for (list[1..]) |*child| child.parent = 0;
    list[3].enabled = false;
    const scenes = [_]Scene{.{ .id = 1, .list = &list, .boxes = &.{} }};
    var i: Interact = undefined;
    i.scenes = &scenes;
    try std.testing.expectEqual(@as(u32, 2), i.target(.{ .s = 0, .n = 2 }, &.{.press}).?.n);
    try std.testing.expect(i.target(.{ .s = 0, .n = 1 }, &.{.press}) == null);
    try std.testing.expect(i.target(.{ .s = 0, .n = 3 }, &.{.press}) == null);
}

test "find, focused and the state of a node follow the references" {
    const list = [_]Node{ fixtures.button("root"), fixtures.button("go") };
    const scenes = [_]Scene{.{ .id = 7, .list = &list, .boxes = &.{} }};
    var i: Interact = undefined;
    i.scenes = &scenes;
    try std.testing.expectEqual(@as(u32, 1), i.find(7, "go").?.n);
    try std.testing.expect(i.find(8, "go") == null);
    try std.testing.expect(i.find(7, "gone") == null);
    var name = "go".*;
    const ref: Ref = .{ .scene = 7, .id = &name };
    i.hover = ref;
    i.released = null;
    i.focus_ref = ref;
    i.press = null;
    i.down = true;
    i.keyed = false;
    const state = i.stateOf(7, "go");
    try std.testing.expect(state.hovered and state.focused and !state.pressed);
    try std.testing.expect(!i.stateOf(7, "root").hovered);
    try std.testing.expectEqualStrings("go", i.focused().?);
    i.press = ref;
    i.drag = .{};
    try std.testing.expect(i.stateOf(7, "go").pressed);
    const head: ptr.Head = .{ .slot = 0, .edge = false };
    for ([_]ptr.Drag{ .{ .axis = 0 }, .{ .head = head }, .{ .local = true } }) |grab| {
        i.drag = grab;
        try std.testing.expect(!i.stateOf(7, "go").pressed);
    }
    i.down = false;
    try std.testing.expect(!i.stateOf(7, "go").pressed);
    try std.testing.expect(!Interact.is(null, 7, "go"));
    try std.testing.expect(!Interact.is(ref, 8, "go"));
}

test "a pointer focus draws no focus ring and a key focus does" {
    var id = "item-action".*;
    var i: Interact = undefined;
    i.hover, i.press, i.down, i.keyed = .{ null, null, false, false };
    i.released = null;
    i.focus_ref = .{ .scene = 1, .id = &id };
    try std.testing.expect(i.stateOf(1, "item-action").focused);
    try std.testing.expect(!i.stateOf(1, "item-action").ring);
    i.keyed = true;
    try std.testing.expect(i.stateOf(1, "item-action").ring);
}

test "a picture arrival or a changed control state asks for one paint without a layout pass" {
    var name = "go".*;
    var events: @import("loop").Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    var i: Interact = undefined;
    i.win = &win;
    i.stale = false;
    i.arrival = false;
    i.touchRef(null);
    try std.testing.expect(!i.takeArrival() and !win.frame_wanted);
    i.touchRef(.{ .scene = 7, .id = &name });
    try std.testing.expect(!i.stale and win.frame_wanted);
    try std.testing.expect(i.takeArrival());
    try std.testing.expect(!i.takeArrival());
}

test "a popup that takes the focus inside a focus width box asks for a layout pass" {
    const frame: types.Style = .{ .width = 300, .focus_width = 340, .height = 100 };
    const sized: types.Style = .{ .width = 10, .height = 10 };
    var list = [_]Node{
        fixtures.node("frame", .container, &frame),
        fixtures.node("go", .container, &sized),
        fixtures.node("palette", fixtures.popup(true), &sized),
        fixtures.node("query", .container, &sized),
    };
    list[0].end = list.len;
    for (list[1..], 2..) |*kid, end| {
        kid.parent = 0;
        kid.end = @intCast(end);
    }
    list[2].end = list.len;
    list[3].parent = 2;
    list[2].widget.popup.keyboard = .{ .query = "query", .items = &.{} };
    var events: @import("loop").Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    var l: layout.Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer {
        l.forget(1);
        l.scenes.deinit(l.gpa);
        l.motions.deinit(l.gpa);
        l.gpa.free(l.focus.id);
    }
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const task: layout.Arrange = .{
        .scene = 1,
        .list = &list,
        .area = .{ .x = 0, .y = 0, .w = 400, .h = 500 },
        .now_ns = 0,
    };
    const boxes = l.arrange(state.allocator(), task);
    const scenes = [_]Scene{.{ .id = 1, .list = &list, .boxes = boxes }};
    var i: Interact = .{
        .gpa = std.testing.allocator,
        .win = &win,
        .painter = undefined,
        .texts = undefined,
        .layout = &l,
        .sink = undefined,
    };
    defer i.assign(&i.focus_ref, 0, null);
    i.assign(&i.focus_ref, 1, "go");
    i.setScenes(&scenes);
    try std.testing.expectEqualStrings("query", i.focused().?);
    try std.testing.expect(i.stale and win.frame_wanted);
    l.mark(&l.focus, 1, i.focused());
    _ = l.arrange(state.allocator(), task);
    try std.testing.expectEqual(3, l.scenes.getPtr(1).?.focus);
}

test "a point over a sliding list is tested at the place where the row is drawn" {
    const owner = fixtures.node("list", .container, &fixtures.plain);
    const list = [_]Node{ owner, fixtures.button("row") };
    var boxes = [_]Box{ fixtures.box(0, 0, 100, 100, 0), fixtures.box(0, 0, 100, 20, 0) };
    boxes[1].frame = 0;
    const frames = [_]layout.Frame{.{ .tag = 9, .parent = types.none, .node = 0, .scroll = true }};
    var l: layout.Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer {
        var it = l.scenes.valueIterator();
        while (it.next()) |sc| sc.map.deinit(l.gpa);
        l.scenes.deinit(l.gpa);
    }
    try l.scenes.put(l.gpa, 1, .{});
    const map = &l.scenes.getPtr(1).?.map;
    try map.put(l.gpa, hash(0, "list"), .{ .base = .{ 0, 300 }, .scroll = .{ 0, 260 } });
    const scenes = [_]Scene{.{
        .id = 1,
        .list = &list,
        .boxes = &boxes,
        .frames = &frames,
    }};
    const i: Interact = .{
        .gpa = std.testing.allocator,
        .win = undefined,
        .painter = undefined,
        .texts = undefined,
        .layout = &l,
        .sink = undefined,
        .scenes = &scenes,
    };
    try std.testing.expectEqual(@as(u32, 1), i.hit(.{ 50, 50 }).?.n);
    try std.testing.expectEqual(@as(u32, 0), i.hit(.{ 50, 10 }).?.n);
}

test "a point over a list that slid back on the GPU hits the row drawn there" {
    const frame: types.Style = .{ .width = 100, .height = 100, .scroll_y = true };
    const row: types.Style = .{ .width = 100, .height = 20, .background = .{ 0, 0, 0, 1 } };
    const ids = [_][]const u8{ "r0", "r1", "r2", "r3", "r4", "r5", "r6", "r7", "r8", "r9" };
    var list: [ids.len + 1]Node = undefined;
    list[0] = fixtures.node("list", .container, &frame);
    list[0].end = list.len;
    for (list[1..], ids, 2..) |*kid, id, end| {
        kid.* = fixtures.node(id, .container, &row);
        kid.parent = 0;
        kid.end = @intCast(end);
    }
    var l: layout.Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer {
        l.forget(1);
        l.scenes.deinit(l.gpa);
        l.motions.deinit(l.gpa);
    }
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const task: layout.Arrange = .{
        .scene = 1,
        .list = &list,
        .area = .{ .x = 0, .y = 0, .w = 100, .h = 100 },
        .now_ns = 0,
    };
    _ = l.arrange(a, task);
    try std.testing.expect(l.scrollBy(1, "list", .{ 0, 100 }, null, 0));
    var scenes = [_]Scene{.{ .id = 1, .list = &list, .boxes = l.arrange(a, task) }};
    scenes[0].frames = l.frames(1);
    l.stale = false;
    try std.testing.expect(l.scrollBy(1, "list", .{ 0, -100 }, null, 0));
    try std.testing.expect(!l.stale);
    const i: Interact = .{
        .gpa = std.testing.allocator,
        .win = undefined,
        .painter = undefined,
        .texts = undefined,
        .layout = &l,
        .sink = undefined,
        .scenes = &scenes,
    };
    for (0..2) |pass| {
        if (pass == 1) scenes[0].boxes = l.arrange(a, task);
        if (pass == 1) scenes[0].frames = l.frames(1);
        const b = scenes[0].boxes[1];
        try std.testing.expectEqual(0, b.rect.y - i.rest(scenes[0], b.frame, .{ 0, 0 }, 0)[1]);
        try std.testing.expectEqual(@as(u32, 1), i.hit(.{ 50, 10 }).?.n);
    }
}

test "a covered list whose layout rows moved asks one more frame so the new rows compose" {
    const Mock = struct {
        dirty: bool = false,
        fn isDirty(ctx: *anyopaque) bool {
            const m: *@This() = @ptrCast(@alignCast(ctx));
            return m.dirty;
        }
        fn markDirty(ctx: *anyopaque) void {
            const m: *@This() = @ptrCast(@alignCast(ctx));
            m.dirty = true;
        }
        fn handles(_: *anyopaque, _: *const Node, _: types.Event) bool {
            return true;
        }
        fn event(
            _: *anyopaque,
            _: Allocator,
            _: *const Node,
            _: types.Event,
            _: Input,
        ) Error!Outcome {
            return .{};
        }
        fn setLive(_: *anyopaque, _: LiveUpdate) bool {
            return false;
        }
        fn finishLive(_: *anyopaque) ?f64 {
            return null;
        }
        fn clearLive(_: *anyopaque) void {}
    };
    var mock: Mock = .{};
    const handler: Handler = .{
        .context = &mock,
        .is_dirty = Mock.isDirty,
        .mark_dirty = Mock.markDirty,
        .handles = Mock.handles,
        .event = Mock.event,
        .set_live = Mock.setLive,
        .finish_live = Mock.finishLive,
        .clear_live = Mock.clearLive,
    };
    const loaded = [_]types.WindowRange{.{ .start = 0, .len = 60 }};
    const listed: types.Widget = .{ .window_list = .{
        .generation = 1,
        .total = 165,
        .ranges = &loaded,
        .estimate = 21,
        .rows = 0,
        .anchor = null,
    } };
    var list = [_]Node{
        fixtures.node("list", listed, &fixtures.plain),
        fixtures.node("first", .container, &fixtures.plain),
        fixtures.node("last", .container, &fixtures.plain),
    };
    list[0].end = list.len;
    for (list[1..], 2..) |*kid, end| {
        kid.parent = 0;
        kid.end = @intCast(end);
    }
    list[2].row = 16;
    const boxes: [list.len]Box = @splat(fixtures.box(0, 0, 200, 400, 0));
    var events: @import("loop").Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    var l: layout.Layout = .{ .gpa = std.testing.allocator, .texts = undefined };
    defer {
        var it = l.scenes.valueIterator();
        while (it.next()) |sc| sc.map.deinit(l.gpa);
        l.scenes.deinit(l.gpa);
    }
    try l.scenes.put(l.gpa, 1, .{});
    const map = &l.scenes.getPtr(1).?.map;
    try map.put(l.gpa, hash(0, "list"), .{ .rows = .{ .first = 0, .end = 13 } });
    const scenes = [_]Scene{.{ .id = 1, .handler = handler, .list = &list, .boxes = &boxes }};
    var i: Interact = .{
        .gpa = std.testing.allocator,
        .win = &win,
        .painter = undefined,
        .texts = undefined,
        .layout = &l,
        .sink = undefined,
    };
    defer i.rows.deinit(i.gpa);
    i.setScenes(&scenes);
    try std.testing.expect(!i.stale);
    mock.dirty = false;
    map.getPtr(hash(0, "list")).?.rows = .{ .first = 0, .end = 17 };
    i.setScenes(&scenes);
    try std.testing.expect(i.stale and mock.dirty);
    i.stale = false;
    i.setScenes(&scenes);
    try std.testing.expect(!i.stale);
}

test {
    _ = selection;
    _ = history;
}
