// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const c = @import("wayland");
const L = @import("linux.zig");
const w = @import("window.zig");
const units = @import("../units.zig");

const span = 4000;

pub const State = struct {
    manager: ?*c.struct_zwp_text_input_manager_v3 = null,
    proxy: ?*c.struct_zwp_text_input_v3 = null,
    entered: bool = false,
    active: bool = false,
    want: bool = false,
    text: std.ArrayList(u8) = .empty,
    cursor: u32 = 0,
    anchor: u32 = 0,
    caret: units.Rect = .{},
    pre: std.ArrayList(u8) = .empty,
    pre_cursor: i32 = -1,
    pre_anchor: i32 = -1,
    commit: std.ArrayList(u8) = .empty,
    has_commit: bool = false,
    before: u32 = 0,
    after: u32 = 0,
    preedit_on: bool = false,
    serial: u32 = 0,
    can_update: bool = true,
    needs_update: bool = false,
    from_ime: bool = false,
};

const text_listener = L.listener(c.struct_zwp_text_input_v3_listener, .{
    .enter = &onEnter,
    .leave = &onLeave,
    .preedit_string = &onPreedit,
    .commit_string = &onCommit,
    .delete_surrounding_text = &onDelete,
    .done = &onDone,
});

pub fn bind(win: *L.Window) void {
    const ime = &win.ime;
    if (ime.proxy != null or ime.manager == null or win.seat == null) return;
    ime.proxy = c.zwp_text_input_manager_v3_get_text_input(ime.manager, win.seat);
    _ = c.zwp_text_input_v3_add_listener(ime.proxy, &text_listener, win);
}

pub fn set(win: *L.Window, state: ?w.TextInput) void {
    const ime = &win.ime;
    if (ime.want == (state != null)) {
        if (state) |s| {
            const same = std.mem.eql(u8, ime.text.items, s.text) and
                ime.cursor == s.cursor and
                ime.anchor == s.anchor and
                std.meta.eql(ime.caret, s.caret);
            if (same) return;
        } else return;
    }
    ime.want = state != null;
    if (state) |s| {
        ime.text.clearRetainingCapacity();
        ime.text.appendSlice(win.gpa, s.text) catch {};
        ime.cursor = s.cursor;
        ime.anchor = s.anchor;
        ime.caret = s.caret;
    }
    ime.needs_update = true;
    sync(win);
}

fn boundary(text: []const u8, offset: usize) usize {
    var v = @min(offset, text.len);
    while (v > 0 and v < text.len and text[v] & 0xc0 == 0x80) v -= 1;
    return v;
}

fn sync(win: *L.Window) void {
    const ime = &win.ime;
    const proxy = ime.proxy orelse return;
    if (!ime.entered) return;
    if (!ime.want) {
        if (ime.active) {
            c.zwp_text_input_v3_disable(proxy);
            c.zwp_text_input_v3_commit(proxy);
            ime.serial +%= 1;
            ime.active = false;
            clearPending(ime);
            clearPreedit(win);
            win.flush();
        }
        ime.needs_update = false;
        return;
    }
    if (ime.active and (!ime.needs_update or !ime.can_update)) return;
    if (!ime.active) {
        c.zwp_text_input_v3_enable(proxy);
        ime.active = true;
        ime.can_update = true;
        clearPending(ime);
    }
    const text = ime.text.items;
    const low = boundary(text, @min(ime.cursor, ime.anchor));
    const high = boundary(text, @max(ime.cursor, ime.anchor));
    var start: usize = 0;
    var end = text.len;
    if (text.len > span) {
        start = boundary(text, low -| (span -| (high - low)) / 2);
        end = boundary(text, @min(text.len, start + span));
    }
    if (end >= start and end - start <= span and low >= start and high <= end) {
        if (win.gpa.dupeSentinel(u8, text[start..end], 0)) |z| {
            defer win.gpa.free(z);
            const cur: i32 = @intCast(boundary(text, ime.cursor) - start);
            const anc: i32 = @intCast(boundary(text, ime.anchor) - start);
            c.zwp_text_input_v3_set_surrounding_text(proxy, z.ptr, cur, anc);
        } else |_| {}
    }
    c.zwp_text_input_v3_set_text_change_cause(proxy, if (ime.from_ime) 0 else 1);
    c.zwp_text_input_v3_set_content_type(proxy, 0, 0);
    const r = ime.caret;
    c.zwp_text_input_v3_set_cursor_rectangle(
        proxy,
        @intFromFloat(r.x),
        @intFromFloat(r.y),
        @max(1, @as(i32, @intFromFloat(r.w))),
        @max(1, @as(i32, @intFromFloat(r.h))),
    );
    c.zwp_text_input_v3_commit(proxy);
    ime.serial +%= 1;
    ime.needs_update = false;
    ime.from_ime = false;
    win.flush();
}

fn clearPending(ime: *State) void {
    ime.pre.clearRetainingCapacity();
    ime.commit.clearRetainingCapacity();
    ime.pre_cursor = -1;
    ime.pre_anchor = -1;
    ime.has_commit = false;
    ime.before = 0;
    ime.after = 0;
}

fn clearPreedit(win: *L.Window) void {
    if (!win.ime.preedit_on) return;
    win.ime.preedit_on = false;
    win.emit(.{ .preedit = .{ .text = "", .cursor = 0, .anchor = 0 } });
}

fn onEnter(data: ?*anyopaque, _: ?*anyopaque, surface: ?*anyopaque) callconv(.c) void {
    const win = L.self(data);
    if (surface != @as(?*anyopaque, win.focusSurface())) return;
    const ime = &win.ime;
    ime.entered = true;
    ime.active = false;
    ime.can_update = true;
    ime.needs_update = true;
    clearPending(ime);
    sync(win);
}

fn onLeave(data: ?*anyopaque, _: ?*anyopaque, surface: ?*anyopaque) callconv(.c) void {
    const win = L.self(data);
    if (surface != @as(?*anyopaque, win.focusSurface())) return;
    const ime = &win.ime;
    ime.entered = false;
    ime.active = false;
    ime.can_update = true;
    ime.needs_update = true;
    clearPending(ime);
    clearPreedit(win);
}

fn onPreedit(
    data: ?*anyopaque,
    _: ?*anyopaque,
    text: [*c]const u8,
    cursor: i32,
    anchor: i32,
) callconv(.c) void {
    const ime = &L.self(data).ime;
    ime.pre.clearRetainingCapacity();
    if (text != null) ime.pre.appendSlice(L.self(data).gpa, std.mem.span(text)) catch {};
    ime.pre_cursor = cursor;
    ime.pre_anchor = anchor;
}

fn onCommit(data: ?*anyopaque, _: ?*anyopaque, text: [*c]const u8) callconv(.c) void {
    const win = L.self(data);
    win.ime.commit.clearRetainingCapacity();
    if (text != null) win.ime.commit.appendSlice(win.gpa, std.mem.span(text)) catch {};
    win.ime.has_commit = text != null;
}

fn onDelete(data: ?*anyopaque, _: ?*anyopaque, before: u32, after: u32) callconv(.c) void {
    const ime = &L.self(data).ime;
    ime.before = @min(before, span);
    ime.after = @min(after, span);
}

fn onDone(data: ?*anyopaque, _: ?*anyopaque, serial: u32) callconv(.c) void {
    const win = L.self(data);
    const ime = &win.ime;
    ime.can_update = serial == ime.serial;
    defer clearPending(ime);
    if (!ime.active or !ime.want) return;
    clearPreedit(win);
    if (ime.before > 0 or ime.after > 0) win.emit(.{ .delete_text = .{ ime.before, ime.after } });
    if (ime.has_commit) win.emit(.{ .text = ime.commit.items });
    const text = ime.pre.items;
    const cursor: u32 = if (ime.pre_cursor < 0)
        @intCast(text.len)
    else
        @intCast(boundary(text, @intCast(ime.pre_cursor)));
    const anchor: u32 = if (ime.pre_anchor < 0)
        cursor
    else
        @intCast(boundary(text, @intCast(ime.pre_anchor)));
    ime.preedit_on = text.len > 0;
    if (ime.preedit_on) {
        win.emit(.{ .preedit = .{ .text = text, .cursor = cursor, .anchor = anchor } });
    }
    if (ime.has_commit or ime.before > 0 or ime.after > 0) {
        ime.from_ime = true;
        ime.needs_update = true;
    }
}

pub fn deinit(win: *L.Window) void {
    const ime = &win.ime;
    if (ime.proxy) |p| c.zwp_text_input_v3_destroy(p);
    if (ime.manager) |m| c.zwp_text_input_manager_v3_destroy(m);
    ime.text.deinit(win.gpa);
    ime.pre.deinit(win.gpa);
    ime.commit.deinit(win.gpa);
    ime.* = .{};
}
