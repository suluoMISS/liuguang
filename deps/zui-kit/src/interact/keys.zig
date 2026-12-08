// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Allocator = std.mem.Allocator;
const types = @import("../types.zig");
const Shortcut = types.Shortcut;
const named_keys = types.named_keys;
const window = @import("../window/window.zig");
const root = @import("interact.zig");
const ptr = @import("pointer.zig");
const ted = @import("edit.zig");

const Interact = root.Interact;
const Hit = root.Hit;

const up = 0xff52;
const down = 0xff54;
const tab = 0xff09;
const back_tab = 0xfe20;
const enter = 0xff0d;
const keypad_enter = 0xff8d;
pub const escape = named_keys.get("Escape").?;
const function_base = 0xffbd;
const page_steps = [_]struct { []const u8, f32 }{
    .{ "PageUp", -8 },
    .{ "PageDown", 8 },
    .{ "Home", -1e6 },
    .{ "End", 1e6 },
};

pub fn press(i: *Interact, arena: Allocator, h: Hit) bool {
    const t = i.target(h, &.{.press}) orelse return false;
    i.assign(&i.released, i.scenes[t.s].id, i.scenes[t.s].list[t.n].id);
    i.send(arena, t.s, t.n, .press, .{});
    return true;
}

fn popupKey(i: *Interact, arena: Allocator, k: window.Key) bool {
    switch (k.sym) {
        up, down, tab, back_tab, enter, keypad_enter, escape => {},
        else => return false,
    }
    if (k.modifiers.ctrl or k.modifiers.alt) return false;
    const p = ptr.openPopup(i) orelse return false;
    const sc = i.scenes[p.s];
    if (k.sym == escape) {
        const field = ted.current(i) orelse return press(i, arena, p);
        if (!ptr.within(p, sc.list[p.n].end, field)) _ = i.sink.key(i.sink.context, k);
        return press(i, arena, ptr.openPopup(i) orelse return true);
    }
    const kb = sc.list[p.n].widget.popup.keyboard orelse return false;
    const count = kb.items.len + 1;
    const cur = i.focused();
    var pos: ?usize = null;
    if (cur) |id| {
        if (std.mem.eql(u8, id, kb.query)) pos = 0;
        for (kb.items, 1..) |item, n| if (std.mem.eql(u8, id, item)) {
            pos = n;
        };
    }
    if (k.sym == enter or k.sym == keypad_enter) {
        if (kb.items.len == 0) return false;
        const item = kb.items[if ((pos orelse 0) > 0) pos.? - 1 else 0];
        const h = i.find(sc.id, item) orelse return false;
        return press(i, arena, h);
    }
    const back = k.sym == up or k.sym == back_tab or (k.sym == tab and k.modifiers.shift);
    const next = if (pos) |c|
        (if (back) c + count - 1 else c + 1) % count
    else if (back)
        count - 1
    else
        0;
    const name = if (next == 0) kb.query else kb.items[next - 1];
    if (i.find(sc.id, name) == null) return false;
    i.keyed = true;
    i.focus(sc.id, name);
    return true;
}

fn hasFocusable(sc: root.Scene) bool {
    for (sc.list, sc.boxes) |*node, *box| if (box.shown and ptr.focusableNode(node)) return true;
    return false;
}

pub fn cycle(i: *Interact, back: bool) bool {
    var s: usize = i.scenes.len;
    if (i.focus_ref) |r| {
        if (i.find(r.scene, r.id)) |h| s = h.s;
    } else while (s > 0) {
        s -= 1;
        if (hasFocusable(i.scenes[s])) break;
    }
    if (s >= i.scenes.len) return false;
    const sc = i.scenes[s];
    var first: ?u32 = null;
    var last: ?u32 = null;
    var before: ?u32 = null;
    var after: ?u32 = null;
    var seen_cur = false;
    for (sc.list, sc.boxes, 0..) |*node, *box, n| {
        if (!box.shown or !ptr.focusableNode(node)) continue;
        const at: u32 = @intCast(n);
        if (first == null) first = at;
        last = at;
        if (Interact.is(i.focus_ref, sc.id, node.id)) {
            seen_cur = true;
        } else if (!seen_cur) before = at else if (after == null) after = at;
    }
    const pick = if (!seen_cur)
        (if (back) last else first)
    else if (back)
        (before orelse last)
    else
        (after orelse first);
    const n = pick orelse return false;
    i.keyed = true;
    i.focus(sc.id, sc.list[n].id);
    return true;
}

pub fn key(i: *Interact, arena: Allocator, k: window.Key) void {
    if (!k.down) return;
    if (popupKey(i, arena, k)) return;
    if (ted.key(i, arena, k)) return;
    const handled = switch (k.sym) {
        tab, back_tab => cycle(i, k.sym == back_tab or k.modifiers.shift),
        enter, keypad_enter => if (i.findRef(i.focus_ref)) |h| press(i, arena, h) else false,
        else => false,
    };
    if (handled or i.sink.key(i.sink.context, k)) return;
    pageKey(i, k.sym);
}

fn pageKey(i: *Interact, sym: u32) void {
    for (page_steps) |item| if (sym == named_keys.get(item[0]).?) {
        const from = i.findRef(i.focus_ref) orelse i.hit(i.point) orelse return;
        _ = ptr.scrollFrom(i, from, .{ 0, 0 }, .{ 0, item[1] });
        return;
    };
}

pub fn shortcut(i: *Interact, arena: Allocator, scene: u32, bind: Shortcut, k: window.Key) bool {
    var want: window.Modifiers = .{};
    for (bind.modifiers) |modifier| switch (modifier) {
        .control => want.ctrl = true,
        .alt => want.alt = true,
        .shift => want.shift = true,
        .super => want.super = true,
    };
    const sym: u32 = named_keys.get(bind.key) orelse switch (bind.key.len) {
        1 => std.ascii.toLower(bind.key[0]),
        else => function_base + (std.fmt.parseInt(u32, bind.key[1..], 10) catch return false),
    };
    const pressed: u32 = switch (k.sym) {
        0...0x7f => std.ascii.toLower(@intCast(k.sym)),
        keypad_enter => enter,
        else => k.sym,
    };
    if (pressed != sym or want != k.modifiers) return false;
    const typing = ted.current(i);
    const split = std.mem.indexOfScalar(u8, bind.node, '@') orelse bind.node.len;
    const top = i.find(scene, bind.node[0..split]) orelse return false;
    const sc = i.scenes[top.s];
    const end = if (split == bind.node.len) top.n + 1 else sc.list[top.n].end;
    const h: Hit = for (top.n..end) |n| {
        const node = &sc.list[n];
        const named = std.mem.endsWith(u8, node.id, bind.node[split..]);
        if (named and sc.boxes[n].shown and node.enabled) break .{ .s = top.s, .n = @intCast(n) };
    } else return false;
    const field = ted.editable(&sc.list[h.n]);
    const own = if (typing) |t| t.s == h.s and t.n == h.n else false;
    const elsewhere = typing != null and !own;
    const unfocused_edit = field and typing == null and bind.action.kind == .edit;
    if (!want.ctrl and (elsewhere or unfocused_edit)) return false;
    if (!own and ptr.openPopup(i) != null) return false;
    if (bind.action.kind == .press) {
        if (!field) return press(i, arena, h);
        i.keyed = true;
        i.focus(sc.id, sc.list[h.n].id);
        return true;
    }
    const text = bind.action.value orelse return false;
    if (own) i.focus(sc.id, null);
    i.send(arena, h.s, h.n, .edit, .{ .text = text });
    return true;
}

const fixtures = @import("../fixtures.zig");

pub const Probe = struct {
    seen: u32 = 0,
    last: u32 = 0,
    sent: []const u8 = "",

    pub fn taken(context: *anyopaque, k: window.Key) bool {
        const probe: *Probe = @ptrCast(@alignCast(context));
        probe.seen += 1;
        probe.last = k.sym;
        return true;
    }

    pub fn outcome(context: *anyopaque, _: u32, n: *const root.Node, _: root.Outcome) void {
        const probe: *Probe = @ptrCast(@alignCast(context));
        probe.sent = n.id;
    }

    pub fn picture(_: *anyopaque, _: u32, _: []const u8) bool {
        return true;
    }
};

fn arm(i: *Interact, probe: *Probe) void {
    i.* = .{
        .gpa = std.testing.allocator,
        .win = undefined,
        .painter = undefined,
        .texts = undefined,
        .layout = undefined,
        .sink = .{
            .context = probe,
            .outcome = Probe.outcome,
            .key = Probe.taken,
            .picture = Probe.picture,
        },
    };
}

fn stroke(sym: u32, pressed: bool) window.Key {
    return .{
        .sym = sym,
        .code = 0,
        .text = "",
        .down = pressed,
        .repeated = false,
        .modifiers = .{},
    };
}

test "a key release is ignored" {
    var probe: Probe = .{};
    var i: Interact = undefined;
    arm(&i, &probe);
    key(&i, std.testing.allocator, stroke('a', false));
    try std.testing.expectEqual(@as(u32, 0), probe.seen);
}

test "keys which no popup, field or focus takes go to the sink" {
    var probe: Probe = .{};
    var i: Interact = undefined;
    arm(&i, &probe);
    const syms = [_]u32{ 'a', tab, back_tab, enter, keypad_enter, ' ', escape, up, down };
    for (syms) |sym| key(&i, std.testing.allocator, stroke(sym, true));
    try std.testing.expectEqual(@as(u32, syms.len), probe.seen);
    try std.testing.expectEqual(@as(u32, down), probe.last);
}

test "a press, a release or a key down stamps its arrival and draws at once, other input waits" {
    var events: @import("loop").Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    var probe: Probe = .{};
    var i: Interact = undefined;
    arm(&i, &probe);
    i.win = &win;
    const side: window.Pointer = .{ .x = 4, .y = 4, .button = 3 };
    const primary: window.Pointer = .{ .x = 4, .y = 4, .button = 1 };
    const Case = struct { e: window.Event, urgent: bool };
    const wheel: window.Scroll = .{
        .x = 4,
        .y = 4,
        .dx = 0,
        .dy = 1,
        .lines = .{ 0, 1 },
        .wheel = true,
        .modifiers = .{},
    };
    const cases = [_]Case{
        .{ .e = .{ .motion = side }, .urgent = false },
        .{ .e = .{ .press = side }, .urgent = true },
        .{ .e = .{ .release = side }, .urgent = true },
        .{ .e = .{ .key = stroke('a', false) }, .urgent = false },
        .{ .e = .{ .press = primary }, .urgent = true },
        .{ .e = .{ .release = primary }, .urgent = true },
        .{ .e = .{ .key = stroke('a', true) }, .urgent = true },
        .{ .e = .{ .scroll = wheel }, .urgent = true },
    };
    for (cases) |case| {
        i.input_ns = 0;
        win.draw_now = false;
        i.event(std.testing.allocator, case.e);
        try std.testing.expectEqual(case.urgent, i.input_ns != 0);
        try std.testing.expectEqual(case.urgent, win.draw_now);
    }
}

test "a scene has a focusable node only when that node is shown" {
    const list = [_]root.Node{
        fixtures.node("root", .container, &fixtures.plain),
        fixtures.button("go"),
    };
    var boxes = [_]root.Box{ fixtures.box(0, 0, 10, 10, 0), fixtures.box(0, 0, 10, 10, 0) };
    const scene: root.Scene = .{ .id = 1, .handler = null, .list = &list, .boxes = &boxes };
    try std.testing.expect(hasFocusable(scene));
    boxes[1].shown = false;
    try std.testing.expect(!hasFocusable(scene));
}

test "Tab and Enter reach both split halves" {
    const list = [_]root.Node{
        fixtures.node("play-action", .container, &fixtures.plain),
        fixtures.button("play"),
        fixtures.button("play-more"),
    };
    const boxes = [_]root.Box{
        fixtures.box(0, 0, 130, 32, 0),
        fixtures.box(0, 0, 100, 32, 0),
        fixtures.box(100, 0, 30, 32, 0),
    };
    const scenes = [_]root.Scene{.{ .id = 1, .handler = null, .list = &list, .boxes = &boxes }};
    var events: @import("loop").Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    const gpa = std.testing.allocator;
    var probe: Probe = .{};
    var i: Interact = undefined;
    arm(&i, &probe);
    i.win = &win;
    i.scenes = &scenes;
    defer {
        i.assign(&i.focus_ref, 0, null);
        i.assign(&i.released, 0, null);
    }
    for ([_][]const u8{ "play", "play-more", "play" }) |want| {
        key(&i, gpa, stroke(tab, true));
        try std.testing.expectEqualStrings(want, i.focused().?);
    }
    key(&i, gpa, stroke(back_tab, true));
    key(&i, gpa, stroke(enter, true));
    try std.testing.expectEqualStrings("play-more", probe.sent);
    try std.testing.expect(Interact.is(i.released, 1, "play-more"));
}

test "a shortcut presses its button or the row with its key and edits its field" {
    var list = [_]root.Node{
        fixtures.button("menu"),
        fixtures.node("bar", .container, &fixtures.plain),
        fixtures.button("first@next"),
        fixtures.button("last@next"),
        fixtures.node("query", fixtures.input(""), &fixtures.plain),
    };
    list[1].end = 4;
    list[2].enabled = false;
    const boxes = [_]root.Box{
        fixtures.box(0, 0, 9, 9, 0),
        fixtures.box(9, 0, 27, 9, 0),
        fixtures.box(9, 0, 9, 9, 0),
        fixtures.box(18, 0, 9, 9, 0),
        fixtures.box(27, 0, 9, 9, 0),
    };
    const scenes = [_]root.Scene{.{ .id = 1, .handler = null, .list = &list, .boxes = &boxes }};
    var events: @import("loop").Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    var probe: Probe = .{};
    var i: Interact = undefined;
    arm(&i, &probe);
    i.win = &win;
    i.scenes = &scenes;
    defer i.assign(&i.released, 0, null);
    var bind: Shortcut = .{
        .key = "K",
        .modifiers = &.{.control},
        .node = "menu",
        .action = .{ .kind = .press },
    };
    var ctrl_k = stroke('k', true);
    ctrl_k.modifiers.ctrl = true;
    const gpa = std.testing.allocator;
    const cases = [_][2][]const u8{
        .{ "menu", "menu" },
        .{ "bar@next", "last@next" },
        .{ "query", "query" },
    };
    for (cases) |case| {
        probe.sent = "";
        bind.node = case[0];
        if (std.mem.eql(u8, case[0], "query")) bind.action = .{ .kind = .edit, .value = "abc" };
        try std.testing.expect(shortcut(&i, gpa, 1, bind, ctrl_k));
        try std.testing.expectEqualStrings(case[1], probe.sent);
    }
    bind.node = "bar@stop";
    bind.action = .{ .kind = .press };
    try std.testing.expect(!shortcut(&i, gpa, 1, bind, ctrl_k));
}

test "Escape empties and leaves the search box and closes the palette; other fields keep text" {
    if (!@hasField(window.Window, "ime")) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    var events: @import("loop").Loop = try .init(gpa, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    win.gpa = gpa;
    defer win.ime.text.deinit(gpa);
    var painter: @import("../paint/paint.zig").Painter = .{
        .gpa = gpa,
        .canvas = undefined,
        .scene = undefined,
        .arena = .init(gpa),
        .scale = 1,
        .zoom = 1,
        .trace = false,
    };
    const unsized: types.Style = .{ .font_size = 0 };
    var live = fixtures.input("ab");
    live.text_input.edit_on_change = true;
    var list = [_]root.Node{
        fixtures.node("shell.search/query", live, &unsized),
        fixtures.node("timer/seconds", live, &unsized),
        fixtures.node("palette", fixtures.popup(false), &unsized),
        fixtures.node("palette/query", live, &unsized),
    };
    list[2].end = list.len;
    list[2].widget.popup.keyboard = .{ .query = "palette/query", .items = &.{} };
    const boxes = [_]root.Box{
        fixtures.box(10, 20, 300, 32, 0), fixtures.box(10, 60, 300, 32, 0),
        fixtures.box(10, 60, 300, 90, 1), fixtures.box(10, 60, 300, 32, 1),
    };
    const scenes = [_]root.Scene{.{ .id = 1, .handler = null, .list = &list, .boxes = &boxes }};
    var probe: Probe = .{};
    var i: Interact = undefined;
    arm(&i, &probe);
    i.win = &win;
    i.painter = &painter;
    i.scenes = &scenes;
    defer {
        i.assign(&i.focus_ref, 0, null);
        i.assign(&i.released, 0, null);
        i.ed.deinit(gpa);
    }
    var ctrl_k = stroke('k', true);
    ctrl_k.modifiers.ctrl = true;
    const search: Shortcut = .{
        .key = "K",
        .modifiers = &.{.control},
        .node = "shell.search/query",
        .action = .{ .kind = .press },
    };
    const clear: Shortcut = .{
        .key = "Escape",
        .node = "shell.search/query",
        .action = .{ .kind = .edit, .value = "" },
    };
    const esc = stroke(escape, true);
    try std.testing.expect(!shortcut(&i, gpa, 1, clear, esc));
    i.focus(1, "timer/seconds");
    key(&i, gpa, esc);
    try std.testing.expectEqualStrings("ab", i.ed.buf.items);
    try std.testing.expectEqualStrings("timer/seconds", i.focused().?);
    try std.testing.expectEqual(@as(u32, 1), probe.seen);
    try std.testing.expect(!shortcut(&i, gpa, 1, clear, esc));
    try std.testing.expectEqualStrings("", probe.sent);
    try std.testing.expect(shortcut(&i, gpa, 1, search, ctrl_k));
    try std.testing.expectEqualStrings("shell.search/query", i.focused().?);
    try std.testing.expect(shortcut(&i, gpa, 1, clear, esc));
    try std.testing.expect(i.focused() == null);
    try std.testing.expectEqualStrings("shell.search/query", probe.sent);
    try std.testing.expect(shortcut(&i, gpa, 1, search, ctrl_k));
    ted.typed(&i, "a");
    list[2].widget.popup.open = true;
    i.setScenes(&scenes);
    try std.testing.expectEqualStrings("shell.search/query", i.focused().?);
    key(&i, gpa, esc);
    try std.testing.expectEqual(@as(u32, 2), probe.seen);
    try std.testing.expectEqual(@as(u32, escape), probe.last);
    try std.testing.expectEqualStrings("palette", probe.sent);
}

test "Escape stops when the field key unloads the scenes of the open popup" {
    if (!@hasField(window.Window, "ime")) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    var events: @import("loop").Loop = try .init(gpa, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    win.gpa = gpa;
    defer win.ime.text.deinit(gpa);
    var painter: @import("../paint/paint.zig").Painter = .{
        .gpa = gpa,
        .canvas = undefined,
        .scene = undefined,
        .arena = .init(gpa),
        .scale = 1,
        .zoom = 1,
        .trace = false,
    };
    const unsized: types.Style = .{ .font_size = 0 };
    var list = [_]root.Node{
        fixtures.node("timer/seconds", fixtures.input("ab"), &unsized),
        fixtures.node("palette", fixtures.popup(true), &unsized),
        fixtures.node("palette/query", fixtures.input(""), &unsized),
    };
    list[1].end = list.len;
    list[2].parent = 1;
    const boxes = [_]root.Box{
        fixtures.box(10, 20, 300, 32, 0), fixtures.box(10, 60, 300, 90, 1),
        fixtures.box(10, 60, 300, 32, 1),
    };
    const scenes = [_]root.Scene{.{ .id = 1, .handler = null, .list = &list, .boxes = &boxes }};
    const Unload = struct {
        fn key(context: *anyopaque, _: window.Key) bool {
            const i: *Interact = @ptrCast(@alignCast(context));
            i.setScenes(&.{});
            return true;
        }
    };
    var probe: Probe = .{};
    var i: Interact = undefined;
    arm(&i, &probe);
    i.win = &win;
    i.painter = &painter;
    i.sink.context = &i;
    i.sink.key = Unload.key;
    i.scenes = &scenes;
    defer {
        i.assign(&i.focus_ref, 0, null);
        i.assign(&i.released, 0, null);
        i.ed.deinit(gpa);
    }
    i.focus(1, "timer/seconds");
    try std.testing.expect(popupKey(&i, gpa, stroke(escape, true)));
    try std.testing.expectEqual(0, i.scenes.len);
    try std.testing.expectEqualStrings("", probe.sent);
}

test "a shortcut needs its keys, a shown control and no popup; a field keeps the plain keys" {
    var list = [_]root.Node{
        fixtures.button("play"),
        fixtures.node("query", fixtures.input(""), &fixtures.plain),
        fixtures.node("menu", fixtures.popup(false), &fixtures.plain),
    };
    var boxes = [_]root.Box{
        fixtures.box(0, 0, 9, 9, 0),
        fixtures.box(9, 0, 9, 9, 0),
        fixtures.box(18, 0, 9, 9, 0),
    };
    const scenes = [_]root.Scene{.{ .id = 1, .handler = null, .list = &list, .boxes = &boxes }};
    var events: @import("loop").Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    const gpa = std.testing.allocator;
    var probe: Probe = .{};
    var i: Interact = undefined;
    arm(&i, &probe);
    i.win = &win;
    i.scenes = &scenes;
    defer {
        i.assign(&i.focus_ref, 0, null);
        i.assign(&i.released, 0, null);
    }
    var bind: Shortcut = .{
        .key = "Space",
        .node = "play",
        .action = .{ .kind = .press },
    };
    const space = stroke(' ', true);
    var ctrl_space = space;
    ctrl_space.modifiers.ctrl = true;
    try std.testing.expect(!shortcut(&i, gpa, 1, bind, ctrl_space));
    try std.testing.expect(!shortcut(&i, gpa, 2, bind, space));
    try std.testing.expect(!shortcut(&i, gpa, 1, bind, stroke('s', true)));
    boxes[0].shown = false;
    try std.testing.expect(!shortcut(&i, gpa, 1, bind, space));
    boxes[0].shown = true;
    try std.testing.expect(shortcut(&i, gpa, 1, bind, space));
    list[2].widget = fixtures.popup(true);
    try std.testing.expect(!shortcut(&i, gpa, 1, bind, space));
    list[2].widget = fixtures.popup(false);
    i.assign(&i.focus_ref, 1, "play");
    probe.sent = "";
    key(&i, gpa, space);
    try std.testing.expectEqualStrings("", probe.sent);
    try std.testing.expectEqual(@as(u32, ' '), probe.last);
    bind.key = "Enter";
    try std.testing.expect(shortcut(&i, gpa, 1, bind, stroke(keypad_enter, true)));
    bind.key = "F5";
    const f5 = stroke(0xffc2, true);
    try std.testing.expect(shortcut(&i, gpa, 1, bind, f5));
    i.assign(&i.focus_ref, 1, "query");
    try std.testing.expect(!shortcut(&i, gpa, 1, bind, f5));
    bind.modifiers = &.{.control};
    var ctrl_f5 = f5;
    ctrl_f5.modifiers.ctrl = true;
    probe.sent = "";
    try std.testing.expect(shortcut(&i, gpa, 1, bind, ctrl_f5));
    try std.testing.expectEqualStrings("play", probe.sent);
    bind.key = ",";
    var ctrl_comma = stroke(',', true);
    ctrl_comma.modifiers.ctrl = true;
    try std.testing.expect(!shortcut(&i, gpa, 1, bind, ctrl_f5));
    try std.testing.expect(shortcut(&i, gpa, 1, bind, ctrl_comma));
}

test "an open keyboard popup takes the focus for its query" {
    var list = [_]root.Node{
        fixtures.node("palette", fixtures.popup(true), &fixtures.plain),
        fixtures.button("query"),
        fixtures.button("go"),
    };
    list[0].end = 2;
    list[0].widget.popup.keyboard = .{ .query = "query", .items = &.{} };
    const boxes = [_]root.Box{
        fixtures.box(0, 0, 9, 9, 0),
        fixtures.box(0, 0, 9, 9, 0),
        fixtures.box(9, 0, 9, 9, 0),
    };
    const scenes = [_]root.Scene{.{ .id = 1, .handler = null, .list = &list, .boxes = &boxes }};
    var events: @import("loop").Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    var probe: Probe = .{};
    var i: Interact = undefined;
    arm(&i, &probe);
    i.win = &win;
    defer i.assign(&i.focus_ref, 0, null);
    i.assign(&i.focus_ref, 1, "go");
    i.setScenes(&scenes);
    try std.testing.expectEqualStrings("query", i.focused().?);
    list[0].widget.popup.open = false;
    i.assign(&i.focus_ref, 1, "go");
    i.setScenes(&scenes);
    try std.testing.expectEqualStrings("go", i.focused().?);
}
