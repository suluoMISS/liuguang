// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const loop = @import("loop");
const c = @import("wayland");
const L = @import("linux.zig");

pub const State = struct {
    context: ?*c.struct_xkb_context = null,
    keymap: ?*c.struct_xkb_keymap = null,
    state: ?*c.struct_xkb_state = null,
    table: ?*c.struct_xkb_compose_table = null,
    compose: ?*c.struct_xkb_compose_state = null,
    timer: ?loop.Timer = null,
    repeat_key: u32 = 0,
    repeating: bool = false,
    rate: i32 = 25,
    delay: i32 = 600,
};

pub const listener = L.listener(c.struct_wl_keyboard_listener, .{
    .keymap = &onKeymap,
    .enter = &onEnter,
    .leave = &onLeave,
    .key = &onKey,
    .modifiers = &onModifiers,
    .repeat_info = &onRepeat,
});

fn localeName() [*:0]const u8 {
    for ([_][*:0]const u8{ "LC_ALL", "LC_CTYPE", "LANG" }) |name| {
        if (std.c.getenv(name)) |value| if (value[0] != 0) return value;
    }
    return "C.UTF-8";
}

fn onKeymap(data: ?*anyopaque, _: ?*anyopaque, format: u32, fd: i32, size: u32) callconv(.c) void {
    const win = L.self(data);
    defer _ = linux.close(fd);
    if (format != 1 or size == 0 or size > 8 << 20) return;
    const text = win.gpa.alloc(u8, size) catch return;
    defer win.gpa.free(text);
    if (linux.pread(fd, text.ptr, size, 0) != size or text[size - 1] != 0) return;
    const k = &win.kb;
    if (k.context == null) k.context = c.xkb_context_new(0);
    const context = k.context orelse return;
    const keymap = c.xkb_keymap_new_from_string(context, text.ptr, 1, 0) orelse return;
    const state = c.xkb_state_new(keymap) orelse return c.xkb_keymap_unref(keymap);
    if (k.state) |old| c.xkb_state_unref(old);
    if (k.keymap) |old| c.xkb_keymap_unref(old);
    k.keymap = keymap;
    k.state = state;
    if (k.table == null) {
        k.table = c.xkb_compose_table_new_from_locale(context, localeName(), 0);
        if (k.table) |table| k.compose = c.xkb_compose_state_new(table, 0);
    }
    if (k.compose) |compose| c.xkb_compose_state_reset(compose);
    if (k.timer == null) k.timer = win.events.addTimer(loop.Callback.init(win, tick)) catch null;
}

fn onEnter(
    data: ?*anyopaque,
    _: ?*anyopaque,
    serial: u32,
    _: ?*anyopaque,
    _: ?*anyopaque,
) callconv(.c) void {
    const win = L.self(data);
    win.serial = serial;
    win.focused = true;
    win.emit(.{ .focus = true });
}

fn onLeave(data: ?*anyopaque, _: ?*anyopaque, _: u32, _: ?*anyopaque) callconv(.c) void {
    lost(L.self(data));
}

pub fn lost(win: *L.Window) void {
    if (!win.focused) return;
    win.focused = false;
    win.mods = .{};
    win.kb.repeating = false;
    if (win.kb.compose) |compose| c.xkb_compose_state_reset(compose);
    win.emit(.{ .focus = false });
    win.emit(.leave);
    if ((win.close_on_blur or win.panel_mode) and win.focus_settled) win.emit(.close);
    win.focus_settled = false;
}

fn textOf(k: *State, state: *c.struct_xkb_state, sym: u32, key: u32, buffer: []u8) []const u8 {
    var composed = false;
    if (k.compose) |compose| {
        _ = c.xkb_compose_state_feed(compose, sym);
        switch (c.xkb_compose_state_get_status(compose)) {
            1 => return "",
            2 => composed = true,
            3 => {
                c.xkb_compose_state_reset(compose);
                return "";
            },
            else => {},
        }
    }
    const need = if (composed)
        c.xkb_compose_state_get_utf8(k.compose, null, 0)
    else
        c.xkb_state_key_get_utf8(state, key + 8, null, 0);
    if (need < 1 or need >= buffer.len) return "";
    const n: usize = @intCast(need);
    if (composed) {
        _ = c.xkb_compose_state_get_utf8(k.compose, buffer.ptr, buffer.len);
        c.xkb_compose_state_reset(k.compose);
    } else _ = c.xkb_state_key_get_utf8(state, key + 8, buffer.ptr, buffer.len);
    return if (buffer[0] < 32 or buffer[0] == 127) "" else buffer[0..n];
}

fn press(win: *L.Window, key: u32, repeated: bool) void {
    const k = &win.kb;
    const state = k.state orelse return;
    const sym = c.xkb_state_key_get_one_sym(state, key + 8);
    var buffer: [64]u8 = undefined;
    const m = win.mods;
    const text = if (m.ctrl or m.alt or m.super or win.ime.preedit_on)
        ""
    else
        textOf(k, state, sym, key, &buffer);
    win.emit(.{ .key = .{
        .sym = sym,
        .code = key,
        .text = text,
        .down = true,
        .repeated = repeated,
        .modifiers = m,
    } });
}

fn onKey(
    data: ?*anyopaque,
    _: ?*anyopaque,
    serial: u32,
    _: u32,
    key: u32,
    state: u32,
) callconv(.c) void {
    const win = L.self(data);
    const k = &win.kb;
    win.serial = serial;
    const xkb = k.state orelse return;
    if (state == 0) {
        if (k.repeating and key == k.repeat_key) k.repeating = false;
        const sym = c.xkb_state_key_get_one_sym(xkb, key + 8);
        win.emit(.{ .key = .{
            .sym = sym,
            .code = key,
            .text = "",
            .down = false,
            .repeated = false,
            .modifiers = win.mods,
        } });
        return;
    }
    press(win, key, false);
    if (k.rate > 0 and c.xkb_keymap_key_repeats(k.keymap, key + 8) != 0) {
        k.repeat_key = key;
        k.repeating = true;
        if (k.timer) |t| win.events.arm(t, @intCast(k.delay));
    }
}

fn onModifiers(
    data: ?*anyopaque,
    _: ?*anyopaque,
    serial: u32,
    depressed: u32,
    latched: u32,
    locked: u32,
    group: u32,
) callconv(.c) void {
    const win = L.self(data);
    win.serial = serial;
    const state = win.kb.state orelse return;
    _ = c.xkb_state_update_mask(state, depressed, latched, locked, 0, 0, group);
    win.mods = .{
        .shift = c.xkb_state_mod_name_is_active(state, "Shift", 8) > 0,
        .ctrl = c.xkb_state_mod_name_is_active(state, "Control", 8) > 0,
        .alt = c.xkb_state_mod_name_is_active(state, "Mod1", 8) > 0,
        .super = c.xkb_state_mod_name_is_active(state, "Mod4", 8) > 0,
    };
}

fn onRepeat(data: ?*anyopaque, _: ?*anyopaque, rate: i32, delay: i32) callconv(.c) void {
    const k = &L.self(data).kb;
    k.rate = @max(rate, 0);
    k.delay = @max(delay, 0);
    if (k.rate == 0) k.repeating = false;
}

fn tick(win: *L.Window) void {
    const k = &win.kb;
    if (!k.repeating or !win.focused or k.rate < 1) return;
    press(win, k.repeat_key, true);
    if (k.timer) |t| win.events.arm(t, @intCast(@max(1, @divTrunc(1000, k.rate))));
}

pub fn deinit(win: *L.Window) void {
    const k = &win.kb;
    if (k.timer) |t| win.events.removeTimer(t);
    if (k.compose) |v| c.xkb_compose_state_unref(v);
    if (k.table) |v| c.xkb_compose_table_unref(v);
    if (k.state) |v| c.xkb_state_unref(v);
    if (k.keymap) |v| c.xkb_keymap_unref(v);
    if (k.context) |v| c.xkb_context_unref(v);
    k.* = .{};
}
