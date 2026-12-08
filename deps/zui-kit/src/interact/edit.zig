// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const unicode = @import("unicode");
const types = @import("../types.zig");
const units = @import("../units.zig");
const window = @import("../window/window.zig");
const controls = @import("../layout/controls.zig");
pub const history = @import("history.zig");
pub const History = history.History;
const root = @import("interact.zig");

const Interact = root.Interact;
const Hit = root.Hit;
const Node = root.Node;

pub const is_macos_host: bool = builtin.os.tag == .macos;

pub const Edit = struct {
    buf: std.ArrayList(u8) = .empty,
    seen: std.ArrayList(u8) = .empty,
    pre: std.ArrayList(u8) = .empty,
    history: History = .{},
    caret: u32 = 0,
    anchor: u32 = 0,
    scroll_y: f32 = 0,
    clock_ns: ?u64 = null,
    selecting: bool = false,
    local: bool = false,
    echo: [16]u8 = undefined,
    echo_len: u8 = 0,
    ctl: controls.Edit = undefined,

    pub fn deinit(e: *Edit, gpa: Allocator) void {
        e.buf.deinit(gpa);
        e.seen.deinit(gpa);
        e.pre.deinit(gpa);
        e.history.deinit(gpa);
    }
};

fn nowNs(e: *const Edit) u64 {
    return e.clock_ns orelse units.clock(.MONOTONIC);
}

pub fn primaryMod(m: window.Modifiers, is_macos: bool) bool {
    return if (is_macos) m.super and !m.ctrl and !m.alt else m.ctrl and !m.alt and !m.super;
}

pub fn wordMod(m: window.Modifiers, is_macos: bool) bool {
    return if (is_macos) m.alt and !m.super and !m.ctrl else m.ctrl and !m.alt and !m.super;
}

pub fn shouldSubmit(mode: types.SubmitMode, m: window.Modifiers, is_macos: bool) bool {
    return switch (mode) {
        .newline_only => false,
        .enter_submits => !m.shift,
        .mod_enter_submits => primaryMod(m, is_macos),
    };
}

pub fn editable(n: *const Node) bool {
    return n.enabled and (n.widget == .text_input or n.widget == .text_area);
}

fn value(n: *const Node) []const u8 {
    return switch (n.widget) {
        .text_input => |w| w.value,
        .text_area => |w| w.value,
        else => "",
    };
}

pub fn view(i: *Interact) *const controls.Edit {
    i.ed.ctl = .{
        .text = i.ed.buf.items,
        .caret = i.ed.caret,
        .anchor = i.ed.anchor,
        .preedit = i.ed.pre.items,
        .scroll_y = i.ed.scroll_y,
    };
    return &i.ed.ctl;
}

pub fn current(i: *const Interact) ?Hit {
    const h = i.findRef(i.focus_ref) orelse return null;
    return if (editable(&i.scenes[h.s].list[h.n])) h else null;
}

fn load(i: *Interact, n: *const Node) void {
    const v = value(n);
    i.ed.buf.clearRetainingCapacity();
    i.ed.buf.appendSlice(i.gpa, v) catch {};
    i.ed.seen.clearRetainingCapacity();
    i.ed.seen.appendSlice(i.gpa, v) catch {};
    i.ed.pre.clearRetainingCapacity();
    i.ed.caret = @intCast(i.ed.buf.items.len);
    i.ed.anchor = i.ed.caret;
    i.ed.scroll_y = 0;
    i.ed.local = false;
    i.ed.selecting = false;
    i.ed.history.clear(i.gpa);
    i.ed.history.push(i.gpa, i.ed.buf.items, i.ed.caret, i.ed.anchor, nowNs(&i.ed)) catch {};
}

fn geometry(
    i: *Interact,
    h: Hit,
) struct { style: @import("../text/text.zig").Style, rect: root.Rect } {
    const sc = i.scenes[h.s];
    return .{
        .style = controls.textStyle(&sc.list[h.n]),
        .rect = controls.textRect(&sc.list[h.n], &sc.boxes[h.n]),
    };
}

fn syncInput(i: *Interact) void {
    const h = current(i) orelse return i.win.setTextInput(null);
    const ed = &i.ed;
    const text = ed.buf.items;
    const multi = i.scenes[h.s].list[h.n].widget == .text_area;
    var g = geometry(i, h);
    const size: [2]f32 = if (multi) .{ g.rect.w, 0 } else .{ g.rect.w, g.rect.h };
    const c = i.texts.caret(text, size, &g.style, ed.caret);
    if (multi) {
        const ch = @max(i.texts.measure(text, g.rect.w, &g.style)[1], c.y + c.h);
        ed.scroll_y = controls.caretScrollY(ed.scroll_y, c.y, c.h, g.rect.h, ch);
    } else ed.scroll_y = 0;
    const zoom: @Vector(4, f32) = @splat(i.painter.zoom);
    const box = zoom * @Vector(4, f32){ g.rect.x + c.x, g.rect.y + c.y - ed.scroll_y, c.w, c.h };
    const caret: root.Rect = .{ .x = box[0], .y = box[1], .w = box[2], .h = box[3] };
    i.win.setTextInput(.{ .text = text, .cursor = ed.caret, .anchor = ed.anchor, .caret = caret });
}

pub fn enter(i: *Interact) void {
    if (current(i)) |h| load(i, &i.scenes[h.s].list[h.n]);
    syncInput(i);
}

fn flush(i: *Interact, h: Hit) void {
    var arena = std.heap.ArenaAllocator.init(i.gpa);
    defer arena.deinit();
    const text = arena.allocator().dupe(u8, i.ed.buf.items) catch return;
    i.ed.local = false;
    i.send(arena.allocator(), h.s, h.n, .edit, .{ .text = text });
}

pub fn leave(i: *Interact) void {
    if (current(i)) |h| if (i.ed.local) flush(i, h);
    i.ed.history.clear(i.gpa);
    i.ed.scroll_y = 0;
    i.win.setTextInput(null);
}

pub fn refresh(i: *Interact) void {
    const h = current(i) orelse return;
    const v = value(&i.scenes[h.s].list[h.n]);
    if (!std.mem.eql(u8, v, i.ed.seen.items)) {
        i.ed.seen.clearRetainingCapacity();
        i.ed.seen.appendSlice(i.gpa, v) catch {};
        if (!i.ed.local and !std.mem.eql(u8, v, i.ed.buf.items)) {
            i.ed.buf.clearRetainingCapacity();
            i.ed.buf.appendSlice(i.gpa, v) catch {};
            const len: u32 = @intCast(i.ed.buf.items.len);
            i.ed.caret = @min(i.ed.caret, len);
            i.ed.anchor = @min(i.ed.anchor, len);
            i.ed.history.clear(i.gpa);
            i.ed.history.push(
                i.gpa,
                i.ed.buf.items,
                i.ed.caret,
                i.ed.anchor,
                nowNs(&i.ed),
            ) catch {};
        }
    }
    syncInput(i);
}

pub fn windowFocus(i: *Interact, on: bool) void {
    if (on) syncInput(i) else i.win.setTextInput(null);
}

fn finishChange(i: *Interact, record: bool) void {
    const h = current(i) orelse return;
    const node = &i.scenes[h.s].list[h.n];
    if (record) {
        i.ed.history.push(i.gpa, i.ed.buf.items, i.ed.caret, i.ed.anchor, nowNs(&i.ed)) catch {};
    }
    i.ed.pre.clearRetainingCapacity();
    i.redraw();
    const live = switch (node.widget) {
        .text_input => |w| w.edit_on_change,
        else => true,
    };
    syncInput(i);
    if (live) flush(i, h) else i.ed.local = true;
}

fn changed(i: *Interact) void {
    finishChange(i, true);
}

fn applySnapshot(i: *Interact, snap: history.Snapshot) void {
    i.ed.buf.clearRetainingCapacity();
    i.ed.buf.appendSlice(i.gpa, snap.text) catch return;
    i.ed.caret = snap.caret;
    i.ed.anchor = snap.anchor;
}

fn bounds(e: *const Edit) [2]u32 {
    return .{ @min(e.caret, e.anchor), @max(e.caret, e.anchor) };
}

fn put(i: *Interact, lo: u32, hi: u32, s: []const u8) void {
    i.ed.buf.replaceRange(i.gpa, lo, hi - lo, s) catch return;
    i.ed.caret = lo + @as(u32, @intCast(s.len));
    i.ed.anchor = i.ed.caret;
}

fn insert(i: *Interact, h: Hit, s: []const u8) void {
    var b = bounds(&i.ed);
    if (i.scenes[h.s].list[h.n].widget == .text_area or
        std.mem.indexOfAny(u8, s, "\r\n") == null)
    {
        return put(i, b[0], b[1], s);
    }
    var it = std.mem.tokenizeAny(u8, s, "\r\n");
    while (it.next()) |part| {
        put(i, b[0], b[1], part);
        b = .{ i.ed.caret, i.ed.caret };
    }
}

pub fn typed(i: *Interact, s: []const u8) void {
    const h = current(i) orelse return;
    if (i.ed.echo_len > 0) {
        const same = std.mem.eql(u8, s, i.ed.echo[0..i.ed.echo_len]);
        i.ed.echo_len = 0;
        if (same) return;
    }
    insert(i, h, s);
    changed(i);
}

pub fn preedit(i: *Interact, p: window.Preedit) void {
    if (current(i) == null) return;
    i.ed.pre.clearRetainingCapacity();
    i.ed.pre.appendSlice(i.gpa, p.text) catch {};
    i.redraw();
}

pub fn deleteAround(i: *Interact, d: [2]u32) void {
    if (current(i) == null) return;
    const len: u32 = @intCast(i.ed.buf.items.len);
    put(i, i.ed.caret -| d[0], @min(len, i.ed.caret +| d[1]), "");
    changed(i);
}

fn scan(it: anytype, len: u32, off: u32, fwd: bool, word: bool) u32 {
    var pos: u32 = 0;
    var best: u32 = 0;
    while (it.next()) |seg| {
        const end = pos + @as(u32, @intCast(seg.len));
        const skip = word and std.mem.trim(u8, seg, " \t\r\n").len == 0;
        if (fwd) {
            if (end > off and !skip) return end;
        } else if (pos < off and !skip) best = pos;
        pos = end;
    }
    return if (fwd) len else best;
}

fn step(buf: []const u8, off: u32, fwd: bool, word: bool) u32 {
    const len: u32 = @intCast(buf.len);
    if (word) {
        var it = unicode.wordBounds(buf) catch return if (fwd) @min(off + 1, len) else off -| 1;
        return scan(&it, len, off, fwd, true);
    }
    var it = unicode.graphemes(buf) catch return if (fwd) @min(off + 1, len) else off -| 1;
    return scan(&it, len, off, fwd, false);
}

fn lineEdge(buf: []const u8, off: u32, fwd: bool) u32 {
    if (fwd) return @intCast(std.mem.indexOfScalarPos(u8, buf, off, '\n') orelse buf.len);
    return @intCast(if (std.mem.lastIndexOfScalar(u8, buf[0..off], '\n')) |n| n + 1 else 0);
}

fn moveTo(i: *Interact, pos: u32, extend: bool) void {
    i.ed.caret = pos;
    if (!extend) i.ed.anchor = pos;
}

fn offsetAt(i: *Interact, h: Hit, p: [2]f32) u32 {
    const multi = i.scenes[h.s].list[h.n].widget == .text_area;
    var g = geometry(i, h);
    const size: [2]f32 = if (multi) .{ g.rect.w, 0 } else .{ g.rect.w, g.rect.h };
    const dy = if (multi) p[1] - g.rect.y + i.ed.scroll_y else p[1] - g.rect.y;
    return i.texts.hit(i.ed.buf.items, size, &g.style, .{ p[0] - g.rect.x, dy });
}

fn vertical(i: *Interact, h: Hit, down: bool) u32 {
    var g = geometry(i, h);
    const size: [2]f32 = .{ g.rect.w, 0 };
    const c = i.texts.caret(i.ed.buf.items, size, &g.style, i.ed.caret);
    const dy = if (down) c.h else -c.h;
    return i.texts.hit(i.ed.buf.items, size, &g.style, .{ c.x, c.y + c.h / 2 + dy });
}

pub fn pressAt(i: *Interact, dbl: bool, extend: bool) void {
    const cur = current(i) orelse return;
    const off = offsetAt(i, cur, i.point);
    i.ed.selecting = true;
    if (dbl) {
        const buf = i.ed.buf.items;
        const lo = step(buf, @min(off + 1, @as(u32, @intCast(buf.len))), false, true);
        i.ed.anchor = lo;
        i.ed.caret = step(buf, lo, true, true);
    } else moveTo(i, off, extend);
    i.redraw();
    syncInput(i);
}

pub fn drag(i: *Interact) bool {
    if (!i.ed.selecting) return false;
    const h = current(i) orelse return false;
    i.ed.caret = offsetAt(i, h, i.point);
    i.redraw();
    syncInput(i);
    return true;
}

pub fn release(i: *Interact) void {
    i.ed.selecting = false;
}

pub fn key(i: *Interact, arena: Allocator, k: window.Key) bool {
    return keyFor(i, arena, k, is_macos_host);
}

pub fn keyFor(i: *Interact, arena: Allocator, k: window.Key, is_macos: bool) bool {
    const h = current(i) orelse return false;
    const node = &i.scenes[h.s].list[h.n];
    const multi = node.widget == .text_area;
    const m = k.modifiers;
    const buf = i.ed.buf.items;
    const len: u32 = @intCast(buf.len);
    const prim = primaryMod(m, is_macos);
    const by_word = wordMod(m, is_macos);
    var edit_done = false;
    switch (k.sym) {
        0xff51, 0xff53 => {
            if (!is_macos and m.super) return false;
            const fwd = k.sym == 0xff53;
            if (is_macos and prim) {
                moveTo(i, lineEdge(buf, i.ed.caret, fwd), m.shift);
            } else {
                const b = bounds(&i.ed);
                const edge = if (fwd) b[1] else b[0];
                const collapse = !m.shift and b[0] != b[1] and !by_word;
                moveTo(i, if (collapse) edge else step(buf, i.ed.caret, fwd, by_word), m.shift);
            }
        },
        0xff50, 0xff57 => {
            const fwd = k.sym == 0xff57;
            const end = if (fwd) len else 0;
            moveTo(i, if (prim) end else lineEdge(buf, i.ed.caret, fwd), m.shift);
        },
        0xff52, 0xff54 => {
            if (!multi) return false;
            const down = k.sym == 0xff54;
            if (is_macos and prim) {
                moveTo(i, if (down) len else 0, m.shift);
            } else moveTo(i, vertical(i, h, down), m.shift);
        },
        0xff08, 0xffff => {
            if (!is_macos and m.super) return false;
            var b = bounds(&i.ed);
            const back = k.sym == 0xff08;
            const side: usize = if (back) 0 else 1;
            if (b[0] == b[1]) {
                if (is_macos and prim and back) {
                    b[0] = lineEdge(buf, b[0], false);
                } else b[side] = step(buf, b[side], !back, by_word);
            }
            put(i, b[0], b[1], "");
            edit_done = true;
        },
        0xff0d, 0xff8d => {
            if (multi) {
                if (shouldSubmit(node.widget.text_area.submit_mode, m, is_macos)) {
                    if (i.ed.local) flush(i, h);
                    const again = i.findRef(i.focus_ref) orelse return true;
                    i.send(arena, again.s, again.n, .activate, .{});
                    return true;
                }
                insert(i, h, "\n");
                edit_done = true;
            } else {
                if (i.ed.local) flush(i, h);
                const again = i.findRef(i.focus_ref) orelse return true;
                const submit = i.scenes[again.s].list[again.n].widget.text_input.submit;
                if (submit != null) i.send(arena, again.s, again.n, .activate, .{});
                return true;
            }
        },
        else => {
            const lower: u32 = if (k.sym < 0x80) std.ascii.toLower(@intCast(k.sym)) else k.sym;
            if (prim) {
                switch (lower) {
                    'a' => {
                        if (m.shift) return false;
                        i.ed.anchor = 0;
                        i.ed.caret = len;
                    },
                    'c', 'x' => {
                        if (m.shift) return false;
                        const b = bounds(&i.ed);
                        if (b[0] != b[1]) i.win.setClipboard(buf[b[0]..b[1]]);
                        if (lower == 'x' and b[0] != b[1]) {
                            put(i, b[0], b[1], "");
                            edit_done = true;
                        }
                    },
                    'v' => {
                        if (m.shift) return false;
                        i.win.requestPaste();
                    },
                    'z' => {
                        const snap = if (m.shift) i.ed.history.redo() else i.ed.history.undo();
                        if (snap) |s| {
                            applySnapshot(i, s);
                            finishChange(i, false);
                        }
                        return true;
                    },
                    'y' => {
                        if (is_macos or m.shift) return false;
                        if (i.ed.history.redo()) |s| {
                            applySnapshot(i, s);
                            finishChange(i, false);
                        }
                        return true;
                    },
                    else => return false,
                }
            } else if (m.ctrl or m.alt or m.super or
                k.text.len == 0 or std.ascii.isControl(k.text[0]))
            {
                return false;
            } else {
                insert(i, h, k.text);
                const n: u8 = @intCast(@min(k.text.len, i.ed.echo.len));
                @memcpy(i.ed.echo[0..n], k.text[0..n]);
                i.ed.echo_len = if (k.text.len <= i.ed.echo.len) n else 0;
                edit_done = true;
            }
        },
    }
    if (edit_done) changed(i) else {
        i.redraw();
        syncInput(i);
    }
    return true;
}

const fixtures = @import("../fixtures.zig");

fn field(on: bool, widget: types.Widget) Node {
    var n = fixtures.node("f", widget, &fixtures.plain);
    n.enabled = on;
    return n;
}

test "only an enabled text input or text area is editable and gives its value" {
    const area: types.Widget = .{ .text_area = .{ .label = "", .value = "lines", .rows = 2 } };
    try std.testing.expect(editable(&field(true, fixtures.input("abc"))));
    try std.testing.expect(editable(&field(true, area)));
    try std.testing.expect(!editable(&field(false, fixtures.input("abc"))));
    try std.testing.expect(!editable(&field(true, .{ .button = "" })));
    try std.testing.expectEqualStrings("abc", value(&field(true, fixtures.input("abc"))));
    try std.testing.expectEqualStrings("lines", value(&field(true, area)));
    try std.testing.expectEqualStrings("", value(&field(true, .container)));
}

test "the selection bounds are ordered whichever side the caret is" {
    const forward: Edit = .{ .caret = 7, .anchor = 2 };
    const backward: Edit = .{ .caret = 2, .anchor = 7 };
    try std.testing.expectEqual([2]u32{ 2, 7 }, bounds(&forward));
    try std.testing.expectEqual([2]u32{ 2, 7 }, bounds(&backward));
}

test "a caret step moves over a whole grapheme" {
    try std.testing.expectEqual(@as(u32, 2), step("abc", 1, true, false));
    try std.testing.expectEqual(@as(u32, 0), step("abc", 1, false, false));
    try std.testing.expectEqual(@as(u32, 3), step("abc", 3, true, false));
    try std.testing.expectEqual(@as(u32, 0), step("abc", 0, false, false));
    try std.testing.expectEqual(@as(u32, 2), step("abc", 3, false, false));
    const accent = "e\u{301}x";
    try std.testing.expectEqual(@as(u32, 3), step(accent, 0, true, false));
    try std.testing.expectEqual(@as(u32, 3), step(accent, 4, false, false));
    try std.testing.expectEqual(@as(u32, 0), step(accent, 3, false, false));
    try std.testing.expectEqual(@as(u32, 6), step("\u{4f60}\u{597d}", 3, true, false));
}

test "a word step skips the blanks and lands on the word edges" {
    const line = "hello world";
    try std.testing.expectEqual(@as(u32, 5), step(line, 0, true, true));
    try std.testing.expectEqual(@as(u32, 5), step(line, 3, true, true));
    try std.testing.expectEqual(@as(u32, 11), step(line, 5, true, true));
    try std.testing.expectEqual(@as(u32, 6), step(line, 11, false, true));
    try std.testing.expectEqual(@as(u32, 0), step(line, 6, false, true));
}

test "a caret step over bytes which are not text moves one byte" {
    try std.testing.expectEqual(@as(u32, 2), step("a\xffb", 1, true, false));
    try std.testing.expectEqual(@as(u32, 0), step("a\xffb", 1, false, false));
    try std.testing.expectEqual(@as(u32, 3), step("a\xffb", 3, true, true));
}

test "the line edges are found on the line of the caret" {
    const text = "ab\ncd\nef";
    try std.testing.expectEqual(@as(u32, 5), lineEdge(text, 4, true));
    try std.testing.expectEqual(@as(u32, 3), lineEdge(text, 4, false));
    try std.testing.expectEqual(@as(u32, 8), lineEdge(text, 7, true));
    try std.testing.expectEqual(@as(u32, 0), lineEdge(text, 1, false));
}

test "the window gets the caret zoomed as the drawing" {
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
        .zoom = 2,
        .trace = false,
    };
    const unsized: types.Style = .{ .font_size = 0 };
    const list = [_]Node{fixtures.node("name", fixtures.input("ab"), &unsized)};
    const boxes = [_]root.Box{fixtures.box(10, 20, 80, 30, 0)};
    const scenes = [_]root.Scene{.{ .id = 1, .handler = null, .list = &list, .boxes = &boxes }};
    var name = "name".*;
    var i: Interact = .{
        .gpa = gpa,
        .win = &win,
        .painter = &painter,
        .texts = undefined,
        .layout = undefined,
        .sink = undefined,
        .scenes = &scenes,
        .focus_ref = .{ .scene = 1, .id = &name },
    };
    defer i.ed.deinit(gpa);
    enter(&i);
    const r = controls.textRect(&list[0], &boxes[0]);
    try fixtures.expectRect(.{ .x = 2 * r.x, .y = 2 * r.y, .w = 2, .h = 0 }, win.ime.caret);
    try std.testing.expectEqual(@as(u32, 2), win.ime.cursor);
}

test {
    _ = history;
}

const TestSink = struct {
    activated: u32 = 0,
    edits: u32 = 0,

    fn outcome(raw: *anyopaque, _: u32, _: *const Node, out: root.Outcome) void {
        const s: *@This() = @ptrCast(@alignCast(raw));
        if (out.event == .activate) s.activated += 1;
        if (out.event == .edit) s.edits += 1;
    }

    fn keyFn(_: *anyopaque, _: window.Key) bool {
        return false;
    }

    fn picture(_: *anyopaque, _: u32, _: []const u8) bool {
        return true;
    }
};

fn pressKey(sym: u32, text: []const u8, mods: window.Modifiers) window.Key {
    return .{
        .sym = sym,
        .code = 0,
        .text = text,
        .down = true,
        .repeated = false,
        .modifiers = mods,
    };
}

test "edit integrates coalescing undo/redo and resets history on focus switch" {
    if (!@hasField(window.Window, "ime")) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const ms = std.time.ns_per_ms;
    var events: @import("loop").Loop = try .init(gpa, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    win.gpa = gpa;
    if (@hasField(window.Window, "clip")) win.clip = .{};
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
    const list = [_]Node{
        fixtures.node("a", fixtures.input(""), &unsized),
        fixtures.node("b", fixtures.input("seed"), &unsized),
    };
    const boxes = [_]root.Box{
        fixtures.box(0, 0, 100, 30, 0),
        fixtures.box(0, 40, 100, 30, 0),
    };
    const scenes = [_]root.Scene{.{ .id = 1, .handler = null, .list = &list, .boxes = &boxes }};
    var sink_state: TestSink = .{};
    var i: Interact = .{
        .gpa = gpa,
        .win = &win,
        .painter = &painter,
        .texts = undefined,
        .layout = undefined,
        .sink = .{
            .context = &sink_state,
            .outcome = TestSink.outcome,
            .key = TestSink.keyFn,
            .picture = TestSink.picture,
        },
        .scenes = &scenes,
    };
    defer {
        i.assign(&i.focus_ref, 0, null);
        i.ed.deinit(gpa);
    }
    i.ed.clock_ns = 0;
    i.focus(1, "a");
    for ("hi", 0..) |ch, idx| {
        i.ed.clock_ns = (idx + 1) * 100 * ms;
        const s = [_]u8{ch};
        try std.testing.expect(keyFor(&i, gpa, pressKey(ch, &s, .{}), false));
    }
    i.ed.clock_ns = 300 * ms;
    try std.testing.expect(keyFor(&i, gpa, pressKey(' ', " ", .{}), false));
    for ("go", 0..) |ch, idx| {
        i.ed.clock_ns = (4 + idx) * 100 * ms;
        const s = [_]u8{ch};
        try std.testing.expect(keyFor(&i, gpa, pressKey(ch, &s, .{}), false));
    }
    try std.testing.expectEqualStrings("hi go", i.ed.buf.items);
    try std.testing.expect(keyFor(&i, gpa, pressKey('z', "", .{ .ctrl = true }), false));
    try std.testing.expectEqualStrings("hi ", i.ed.buf.items);
    try std.testing.expect(keyFor(&i, gpa, pressKey('z', "", .{ .ctrl = true }), false));
    try std.testing.expectEqualStrings("hi", i.ed.buf.items);
    try std.testing.expect(keyFor(&i, gpa, pressKey('y', "", .{ .ctrl = true }), false));
    try std.testing.expectEqualStrings("hi ", i.ed.buf.items);
    try std.testing.expect(
        keyFor(&i, gpa, pressKey('Z', "", .{ .ctrl = true, .shift = true }), false),
    );
    try std.testing.expectEqualStrings("hi go", i.ed.buf.items);

    i.focus(1, "b");
    try std.testing.expect(!i.ed.history.canUndo());
    try std.testing.expectEqualStrings("seed", i.ed.buf.items);
}

test "edit supports macOS Cmd and Option bindings while Linux uses Ctrl and ignores Super" {
    if (!@hasField(window.Window, "ime")) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const s_ns = std.time.ns_per_s;
    var events: @import("loop").Loop = try .init(gpa, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    win.gpa = gpa;
    if (@hasField(window.Window, "clip")) win.clip = .{};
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
    const area: types.Widget = .{ .text_area = .{ .value = "one two\nthree four" } };
    const list = [_]Node{fixtures.node("ta", area, &unsized)};
    const boxes = [_]root.Box{fixtures.box(0, 0, 200, 80, 0)};
    const scenes = [_]root.Scene{.{ .id = 1, .handler = null, .list = &list, .boxes = &boxes }};
    var sink_state: TestSink = .{};
    var i: Interact = .{
        .gpa = gpa,
        .win = &win,
        .painter = &painter,
        .texts = undefined,
        .layout = undefined,
        .sink = .{
            .context = &sink_state,
            .outcome = TestSink.outcome,
            .key = TestSink.keyFn,
            .picture = TestSink.picture,
        },
        .scenes = &scenes,
    };
    defer {
        i.assign(&i.focus_ref, 0, null);
        i.ed.deinit(gpa);
    }
    i.ed.clock_ns = 0;
    i.focus(1, "ta");

    try std.testing.expect(!keyFor(&i, gpa, pressKey('a', "", .{ .super = true }), false));
    try std.testing.expect(!keyFor(&i, gpa, pressKey(0xff51, "", .{ .super = true }), false));

    try std.testing.expect(keyFor(&i, gpa, pressKey('a', "", .{ .super = true }), true));
    try std.testing.expectEqual(@as(u32, 0), i.ed.anchor);
    try std.testing.expectEqual(@as(u32, 18), i.ed.caret);

    try std.testing.expect(keyFor(&i, gpa, pressKey(0xff53, "", .{ .super = true }), true));
    try std.testing.expectEqual(@as(u32, 18), i.ed.caret);
    try std.testing.expect(keyFor(&i, gpa, pressKey(0xff51, "", .{ .super = true }), true));
    try std.testing.expectEqual(@as(u32, 8), i.ed.caret);

    try std.testing.expect(keyFor(&i, gpa, pressKey(0xff53, "", .{ .alt = true }), true));
    try std.testing.expectEqual(@as(u32, 13), i.ed.caret);
    i.ed.clock_ns = 1 * s_ns;
    try std.testing.expect(keyFor(&i, gpa, pressKey(0xff08, "", .{ .alt = true }), true));
    try std.testing.expectEqualStrings("one two\n four", i.ed.buf.items);

    try std.testing.expect(keyFor(&i, gpa, pressKey('z', "", .{ .super = true }), true));
    try std.testing.expectEqualStrings("one two\nthree four", i.ed.buf.items);
    try std.testing.expect(
        keyFor(&i, gpa, pressKey('Z', "", .{ .super = true, .shift = true }), true),
    );
    try std.testing.expectEqualStrings("one two\n four", i.ed.buf.items);
    try std.testing.expect(!keyFor(&i, gpa, pressKey('y', "", .{ .super = true }), true));

    try std.testing.expect(keyFor(&i, gpa, pressKey(0xff53, "", .{ .super = true }), true));
    i.ed.clock_ns = 2 * s_ns;
    try std.testing.expect(keyFor(&i, gpa, pressKey(0xff08, "", .{ .super = true }), true));
    try std.testing.expectEqualStrings("one two\n", i.ed.buf.items);
}

test "text_area honors all three SubmitMode policies" {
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
    const ta: types.Widget = .{ .text_area = .{ .value = "hi", .submit_mode = .newline_only } };
    var list = [_]Node{fixtures.node("ta", ta, &unsized)};
    const boxes = [_]root.Box{fixtures.box(0, 0, 200, 80, 0)};
    const scenes = [_]root.Scene{.{ .id = 1, .handler = null, .list = &list, .boxes = &boxes }};
    var sink_state: TestSink = .{};
    var i: Interact = .{
        .gpa = gpa,
        .win = &win,
        .painter = &painter,
        .texts = undefined,
        .layout = undefined,
        .sink = .{
            .context = &sink_state,
            .outcome = TestSink.outcome,
            .key = TestSink.keyFn,
            .picture = TestSink.picture,
        },
        .scenes = &scenes,
    };
    defer {
        i.assign(&i.focus_ref, 0, null);
        i.ed.deinit(gpa);
    }

    i.focus(1, "ta");
    try std.testing.expect(keyFor(&i, gpa, pressKey(0xff0d, "", .{}), false));
    try std.testing.expectEqual(@as(u32, 0), sink_state.activated);
    try std.testing.expectEqualStrings("hi\n", i.ed.buf.items);

    list[0].widget.text_area.submit_mode = .enter_submits;
    try std.testing.expect(keyFor(&i, gpa, pressKey(0xff0d, "", .{ .shift = true }), false));
    try std.testing.expectEqual(@as(u32, 0), sink_state.activated);
    try std.testing.expectEqualStrings("hi\n\n", i.ed.buf.items);
    try std.testing.expect(keyFor(&i, gpa, pressKey(0xff0d, "", .{}), false));
    try std.testing.expectEqual(@as(u32, 1), sink_state.activated);

    list[0].widget.text_area.submit_mode = .mod_enter_submits;
    try std.testing.expect(keyFor(&i, gpa, pressKey(0xff0d, "", .{}), false));
    try std.testing.expectEqual(@as(u32, 1), sink_state.activated);
    try std.testing.expectEqualStrings("hi\n\n\n", i.ed.buf.items);
    try std.testing.expect(keyFor(&i, gpa, pressKey(0xff0d, "", .{ .ctrl = true }), false));
    try std.testing.expectEqual(@as(u32, 2), sink_state.activated);
    try std.testing.expect(keyFor(&i, gpa, pressKey(0xff0d, "", .{ .super = true }), true));
    try std.testing.expectEqual(@as(u32, 3), sink_state.activated);
}
