// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const loop = @import("loop");
const tray_zig = @import("tray.zig");

const Allocator = std.mem.Allocator;
const H = ?*anyopaque;
const Pixels = ?[*]u8;
const Proc = *const fn (H, u32, usize, isize) callconv(.winapi) isize;
const wide = std.unicode.utf8ToUtf16LeStringLiteral;

const class_name = wide("ZuiTray");
const callback_message: u32 = 0x8001;
const nin_select = 0x0400;
const nin_keyselect = 0x0401;
const wm_contextmenu = 0x007b;
const wm_mbuttonup = 0x0208;
const wm_null: u32 = 0;
const nim_add: u32 = 0;
const nim_modify: u32 = 1;
const nim_delete: u32 = 2;
const nim_setversion: u32 = 4;
const nif_all: u32 = 0x01 | 0x02 | 0x04 | 0x80;
const mf_grayed: u32 = 0x0001;
const mf_popup: u32 = 0x0010;
const tpm_choose: u32 = 0x0100 | 0x0080 | 0x0002;
const ws_popup: u32 = 0x80000000;
const gwlp_userdata = -21;
const small_icon_metric = 49;
const no_window = "Notify icon: the tray window is not available";
const not_added = "Notify icon: the shell did not add the icon";
const per_monitor_aware: H = @ptrFromInt(@as(usize, @bitCast(@as(isize, -4))));
var class_ready = false;

const Class = extern struct {
    size: u32 = @sizeOf(Class),
    style: u32 = 0,
    proc: Proc,
    class_extra: i32 = 0,
    window_extra: i32 = 0,
    instance: H,
    icon: H = null,
    cursor: H = null,
    background: H = null,
    menu: ?[*:0]const u16 = null,
    name: [*:0]const u16,
    small_icon: H = null,
};

const NotifyIcon = extern struct {
    size: u32 = @sizeOf(NotifyIcon),
    window: H,
    id: u32 = 1,
    flags: u32 = nif_all,
    message: u32 = callback_message,
    icon: H,
    tip: [128]u16 = @splat(0),
    state: u32 = 0,
    state_mask: u32 = 0,
    info: [256]u16 = @splat(0),
    version: u32 = 4,
    info_title: [64]u16 = @splat(0),
    info_flags: u32 = 0,
    guid: [4]u32 = @splat(0),
    balloon_icon: H = null,
};

const DibHeader = extern struct {
    size: u32 = @sizeOf(DibHeader),
    width: i32,
    height: i32,
    planes: u16 = 1,
    bits: u16 = 32,
    compression: u32 = 0,
    image_size: u32 = 0,
    x_density: i32 = 0,
    y_density: i32 = 0,
    colors: u32 = 0,
    important: u32 = 0,
};

const IconInfo = extern struct { icon: i32 = 1, x: u32 = 0, y: u32 = 0, mask: H, color: H };

extern "kernel32" fn GetModuleHandleW(?[*:0]const u16) callconv(.winapi) H;
extern "user32" fn RegisterClassExW(*const Class) callconv(.winapi) u16;
extern "user32" fn SetProcessDpiAwarenessContext(H) callconv(.winapi) i32;
extern "user32" fn CreateWindowExW(
    u32,
    [*:0]const u16,
    [*:0]const u16,
    u32,
    i32,
    i32,
    i32,
    i32,
    H,
    H,
    H,
    H,
) callconv(.winapi) H;
extern "user32" fn DestroyWindow(H) callconv(.winapi) i32;
extern "user32" fn DefWindowProcW(H, u32, usize, isize) callconv(.winapi) isize;
extern "user32" fn SetWindowLongPtrW(H, i32, isize) callconv(.winapi) isize;
extern "user32" fn GetWindowLongPtrW(H, i32) callconv(.winapi) isize;
extern "user32" fn RegisterWindowMessageW([*:0]const u16) callconv(.winapi) u32;
extern "user32" fn CreatePopupMenu() callconv(.winapi) H;
extern "user32" fn AppendMenuW(H, u32, usize, [*:0]const u16) callconv(.winapi) i32;
extern "user32" fn DestroyMenu(H) callconv(.winapi) i32;
extern "user32" fn TrackPopupMenuEx(H, u32, i32, i32, H, ?*anyopaque) callconv(.winapi) i32;
extern "user32" fn SetForegroundWindow(H) callconv(.winapi) i32;
extern "user32" fn PostMessageW(H, u32, usize, isize) callconv(.winapi) i32;
extern "user32" fn GetSystemMetrics(i32) callconv(.winapi) i32;
extern "user32" fn CreateIconIndirect(*const IconInfo) callconv(.winapi) H;
extern "user32" fn DestroyIcon(H) callconv(.winapi) i32;
extern "gdi32" fn CreateDIBSection(H, *const DibHeader, u32, *Pixels, H, u32) callconv(.winapi) H;
extern "gdi32" fn CreateBitmap(i32, i32, u32, u32, ?*const anyopaque) callconv(.winapi) H;
extern "gdi32" fn DeleteObject(H) callconv(.winapi) i32;
extern "shell32" fn Shell_NotifyIconW(u32, *const NotifyIcon) callconv(.winapi) i32;

pub const Tray = struct {
    gpa: Allocator,
    options: tray_zig.Options,
    window: H = null,
    icon: H = null,
    taskbar_created: u32 = 0,
    shown: bool = false,
    item_error: ?[]const u8 = null,

    pub fn open(
        tray: *Tray,
        gpa: Allocator,
        _: *loop.Loop,
        options: tray_zig.Options,
    ) tray_zig.OpenError!void {
        tray.* = .{ .gpa = gpa, .options = options };
        tray.window = createWindow() orelse {
            tray.item_error = no_window;
            return;
        };
        _ = SetWindowLongPtrW(tray.window, gwlp_userdata, @bitCast(@intFromPtr(tray)));
        tray.taskbar_created = RegisterWindowMessageW(wide("TaskbarCreated"));
        tray.icon = drawIcon(options.render_icon);
        tray.add();
    }

    pub fn close(tray: *Tray) void {
        if (tray.shown) {
            const data = tray.notifyData();
            _ = Shell_NotifyIconW(nim_delete, &data);
        }
        if (tray.window != null) {
            _ = SetWindowLongPtrW(tray.window, gwlp_userdata, 0);
            _ = DestroyWindow(tray.window);
        }
        if (tray.icon != null) {
            _ = DestroyIcon(tray.icon);
        }
    }

    pub fn status(tray: *const Tray) tray_zig.Status {
        return .{
            .connected = tray.window != null,
            .shown = tray.shown,
            .failure = tray.item_error,
        };
    }

    pub fn update(tray: *Tray, tip: tray_zig.Tip) Allocator.Error!void {
        tray.options.tip = tip;
        if (!tray.shown) return;
        const data = tray.notifyData();
        _ = Shell_NotifyIconW(nim_modify, &data);
    }

    fn add(tray: *Tray) void {
        const data = tray.notifyData();
        const added = Shell_NotifyIconW(nim_add, &data) != 0;
        tray.shown = added or Shell_NotifyIconW(nim_modify, &data) != 0;
        if (!tray.shown) {
            tray.item_error = not_added;
            return;
        }
        _ = Shell_NotifyIconW(nim_setversion, &data);
    }

    fn notifyData(tray: *const Tray) NotifyIcon {
        var data: NotifyIcon = .{ .window = tray.window, .icon = tray.icon };
        const tip = tray.options.tip;
        fillTip(&data.tip, &.{ tip.title, "\n", tip.detail });
        return data;
    }

    fn notified(tray: *Tray, word: usize, long: isize) void {
        const x: i16 = @bitCast(@as(u16, @truncate(word)));
        const y: i16 = @bitCast(@as(u16, @truncate(word >> 16)));
        const at: [2]i32 = .{ x, y };
        const kind: u16 = @truncate(@as(usize, @bitCast(long)));
        switch (kind) {
            nin_select, nin_keyselect => tray.emit(.{ .popup = at }),
            wm_contextmenu => tray.showMenu(at),
            wm_mbuttonup => tray.emit(.middle),
            else => {},
        }
    }

    fn showMenu(tray: *Tray, at: [2]i32) void {
        const menu = CreatePopupMenu() orelse return;
        defer _ = DestroyMenu(menu);
        var arena: std.heap.ArenaAllocator = .init(tray.gpa);
        defer arena.deinit();
        tray.fillMenu(arena.allocator(), menu, 0) catch return tray.emit(.out_of_memory);
        _ = SetForegroundWindow(tray.window);
        const chosen = TrackPopupMenuEx(menu, tpm_choose, at[0], at[1], tray.window, null);
        _ = PostMessageW(tray.window, wm_null, 0, 0);
        tray.choose(chosen);
    }

    fn fillMenu(tray: *Tray, arena: Allocator, menu: *anyopaque, parent: i32) Allocator.Error!void {
        const source = tray.options.source;
        for (try source.children(source.context, arena, parent)) |entry| {
            const converted = std.unicode.utf8ToUtf16LeAllocZ(arena, entry.label);
            const label = converted catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidUtf8 => continue,
            };
            const grayed: u32 = if (entry.enabled) 0 else mf_grayed;
            if (!entry.submenu) {
                _ = AppendMenuW(menu, grayed, @intCast(entry.id), label);
                continue;
            }
            const submenu = CreatePopupMenu() orelse continue;
            errdefer _ = DestroyMenu(submenu);
            try tray.fillMenu(arena, submenu, entry.id);
            const added = AppendMenuW(menu, mf_popup | grayed, @intFromPtr(submenu), label);
            if (added == 0) {
                _ = DestroyMenu(submenu);
            }
        }
    }

    fn choose(tray: *Tray, id: i32) void {
        if (id != 0) tray.emit(.{ .pick = id });
    }

    fn emit(tray: *Tray, event: tray_zig.Event) void {
        tray.options.sink.event(tray.options.sink.context, event);
    }
};

fn proc(window: H, id: u32, word: usize, long: isize) callconv(.winapi) isize {
    const stored: usize = @bitCast(GetWindowLongPtrW(window, gwlp_userdata));
    if (stored == 0) return DefWindowProcW(window, id, word, long);
    const tray: *Tray = @ptrFromInt(stored);
    if (id == callback_message) {
        tray.notified(word, long);
    } else if (id != 0 and id == tray.taskbar_created) {
        tray.add();
    } else return DefWindowProcW(window, id, word, long);
    return 0;
}

fn createWindow() H {
    const instance = GetModuleHandleW(null);
    if (!class_ready) {
        _ = SetProcessDpiAwarenessContext(per_monitor_aware);
        const class: Class = .{ .proc = proc, .instance = instance, .name = class_name };
        if (RegisterClassExW(&class) == 0) return null;
        class_ready = true;
    }
    const name = class_name;
    return CreateWindowExW(0, name, name, ws_popup, 0, 0, 0, 0, null, null, instance, null);
}

fn drawIcon(render: tray_zig.IconRender) H {
    const side = GetSystemMetrics(small_icon_metric);
    if (side <= 0) return null;
    const header: DibHeader = .{ .width = side, .height = -side };
    var bits: Pixels = null;
    const color = CreateDIBSection(null, &header, 0, &bits, null, 0) orelse return null;
    defer _ = DeleteObject(color);
    const mask = CreateBitmap(side, side, 1, 1, null) orelse return null;
    defer _ = DeleteObject(mask);
    const length: u32 = @intCast(side);
    const pixels = (bits orelse return null)[0 .. length * length * 4];
    render(length, length, pixels);
    for (0..length * length) |at| std.mem.swap(u8, &pixels[at * 4], &pixels[at * 4 + 2]);
    return CreateIconIndirect(&.{ .mask = mask, .color = color });
}

fn fillTip(tip: *[128]u16, parts: []const []const u8) void {
    var at: usize = 0;
    fill: for (parts) |part| {
        var points = (std.unicode.Utf8View.init(part) catch continue).iterator();
        while (points.nextCodepoint()) |point| {
            const pair = point > 0xffff;
            const units: usize = if (pair) 2 else 1;
            if (at + units >= tip.len) break :fill;
            if (pair) {
                const rest = point - 0x10000;
                tip[at] = @intCast(0xd800 + (rest >> 10));
                tip[at + 1] = @intCast(0xdc00 + (rest & 0x3ff));
            } else {
                tip[at] = @intCast(point);
            }
            at += units;
        }
    }
    tip[at] = 0;
}

const testing = std.testing;
const fixture = @import("tray_test.zig");

extern "user32" fn SendMessageW(H, u32, usize, isize) callconv(.winapi) isize;
extern "user32" fn GetMenuItemCount(H) callconv(.winapi) i32;
extern "user32" fn GetMenuItemID(H, i32) callconv(.winapi) u32;
extern "user32" fn GetSubMenu(H, i32) callconv(.winapi) H;
extern "user32" fn GetMenuState(H, u32, u32) callconv(.winapi) u32;
extern "user32" fn GetMenuStringW(H, u32, [*]u16, i32, u32) callconv(.winapi) i32;

const by_position: u32 = 0x0400;
const start_tip: tray_zig.Tip = .{ .title = "Zui", .detail = "No session selected" };

test "the notify icon data has the Windows size" {
    try testing.expectEqual(976, @sizeOf(NotifyIcon));
    try testing.expectEqual(40, @sizeOf(DibHeader));
}

test "the notify icon window turns callback messages into tray events" {
    var events: loop.Loop = try .init(testing.allocator, .{});
    defer events.deinit();
    var model: fixture.Model = .{ .grouped = true };
    var tray: Tray = undefined;
    try tray.open(testing.allocator, &events, model.options(start_tip));
    defer tray.close();
    const values = tray.status();
    std.debug.print("notify icon shown: {}\n", .{values.shown});
    try testing.expect(values.connected);
    try testing.expectEqual(values.shown, values.failure == null);
    const anchor: usize = 40 | (@as(usize, 0xffec) << 16);
    _ = SendMessageW(tray.window, callback_message, anchor, nin_select);
    _ = SendMessageW(tray.window, callback_message, 0, wm_mbuttonup);
    _ = SendMessageW(tray.window, callback_message, 0, 0x0200);
    try testing.expectEqual(2, model.count);
    try testing.expectEqual([2]i32{ 40, -20 }, model.events[0].popup);
    try testing.expect(model.events[1] == .middle);
    _ = SendMessageW(tray.window, tray.taskbar_created, 0, 0);
    try testing.expectEqual(values.shown, tray.status().shown);
    const data = tray.notifyData();
    _ = Shell_NotifyIconW(nim_delete, &data);
    _ = SendMessageW(tray.window, tray.taskbar_created, 0, 0);
    try testing.expectEqual(values.shown, tray.status().shown);
    try tray.update(.{ .title = "Track", .detail = start_tip.detail });
    try testing.expectEqualStrings("Track", tray.options.tip.title);
    const changed = tray.notifyData();
    try testing.expectEqualSlices(u16, wide("Track\nNo"), changed.tip[0..8]);
}

test "the menu follows the menu source and a chosen id gives a pick event" {
    var events: loop.Loop = try .init(testing.allocator, .{});
    defer events.deinit();
    var model: fixture.Model = .{ .grouped = true };
    var tray: Tray = undefined;
    try tray.open(testing.allocator, &events, model.options(start_tip));
    defer tray.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const menu = CreatePopupMenu() orelse return error.TestUnexpectedResult;
    defer _ = DestroyMenu(menu);
    try tray.fillMenu(arena.allocator(), menu, 0);
    try testing.expectEqual(4, GetMenuItemCount(menu));
    for ([_]u32{ 3, 200, 0xffffffff, 4 }, 0..) |id, at| {
        try testing.expectEqual(id, GetMenuItemID(menu, @intCast(at)));
    }
    var label: [32]u16 = undefined;
    const length = GetMenuStringW(menu, 0, &label, label.len, by_position);
    try testing.expectEqualSlices(u16, wide("Open"), label[0..@intCast(length)]);
    const group = GetSubMenu(menu, 2);
    try testing.expectEqual(1, GetMenuItemCount(group));
    try testing.expectEqual(201, GetMenuItemID(group, 0));
    try testing.expect(GetMenuState(group, 0, by_position) & mf_grayed != 0);
    tray.choose(0);
    tray.choose(200);
    try testing.expectEqual(1, model.count);
    try testing.expectEqual(@as(i32, 200), model.events[0].pick);
}

test "the tip holds the title and the detail and ends before 128 units" {
    var tip: [128]u16 = undefined;
    fillTip(&tip, &.{ "Zui", "\n", "\u{1F3B5}" });
    try testing.expectEqualSlices(u16, &.{ 'Z', 'u', 'i', '\n', 0xd83c, 0xdfb5, 0 }, tip[0..7]);
    var text: [200]u8 = undefined;
    @memset(&text, 'a');
    fillTip(&tip, &.{&text});
    try testing.expectEqual('a', tip[126]);
    try testing.expectEqual(0, tip[127]);
}
