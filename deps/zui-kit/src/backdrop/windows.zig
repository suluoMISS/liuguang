// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

const Allocator = std.mem.Allocator;
const H = *anyopaque;
const Text = [*:0]const u16;
const Procedure = *const fn (H, u32, usize, isize) callconv(.winapi) isize;
const Handles = ?[*]const H;
const Watch = *const fn (?H, u32, ?H, i32, i32, u32, u32) callconv(.winapi) void;

const Box = extern struct { left: i32 = 0, top: i32 = 0, right: i32 = 0, bottom: i32 = 0 };
const Class = extern struct {
    size: u32 = @sizeOf(Class),
    style: u32 = 0,
    procedure: Procedure,
    class_extra: i32 = 0,
    window_extra: i32 = 0,
    instance: ?H,
    icon: ?H = null,
    cursor: ?H = null,
    background: ?H = null,
    menu: ?Text = null,
    name: Text,
    small_icon: ?H = null,
};
const Message = extern struct {
    window: ?H,
    id: u32,
    word: usize,
    long: isize,
    time: u32,
    point: [2]i32,
    private: u32,
};

extern "kernel32" fn GetModuleHandleW(?Text) callconv(.winapi) ?H;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
extern "user32" fn RegisterClassExW(*const Class) callconv(.winapi) u16;
extern "user32" fn CreateWindowExW(
    u32,
    Text,
    ?Text,
    u32,
    i32,
    i32,
    i32,
    i32,
    ?H,
    ?H,
    ?H,
    ?H,
) callconv(.winapi) ?H;
extern "user32" fn DestroyWindow(H) callconv(.winapi) i32;
extern "user32" fn DefWindowProcW(H, u32, usize, isize) callconv(.winapi) isize;
extern "user32" fn GetWindowLongPtrW(H, i32) callconv(.winapi) isize;
extern "user32" fn SetWindowLongPtrW(H, i32, isize) callconv(.winapi) isize;
extern "user32" fn FindWindowW(Text, ?Text) callconv(.winapi) ?H;
extern "user32" fn FindWindowExW(?H, ?H, Text, ?Text) callconv(.winapi) ?H;
extern "user32" fn SendMessageTimeoutW(
    H,
    u32,
    usize,
    isize,
    u32,
    u32,
    ?*usize,
) callconv(.winapi) isize;
extern "user32" fn PostMessageW(H, u32, usize, isize) callconv(.winapi) i32;
extern "user32" fn PostQuitMessage(i32) callconv(.winapi) void;
extern "user32" fn RegisterWindowMessageW(Text) callconv(.winapi) u32;
extern "user32" fn PeekMessageW(*Message, ?H, u32, u32, u32) callconv(.winapi) i32;
extern "user32" fn DispatchMessageW(*const Message) callconv(.winapi) isize;
extern "user32" fn MsgWaitForMultipleObjectsEx(u32, Handles, u32, u32, u32) callconv(.winapi) u32;
extern "user32" fn GetClientRect(H, *Box) callconv(.winapi) i32;
extern "user32" fn SetWindowPos(H, ?H, i32, i32, i32, i32, u32) callconv(.winapi) i32;
extern "user32" fn GetDpiForWindow(H) callconv(.winapi) u32;
extern "user32" fn SetLayeredWindowAttributes(H, u32, u8, u32) callconv(.winapi) i32;
extern "user32" fn GetWindowThreadProcessId(H, ?*u32) callconv(.winapi) u32;
extern "user32" fn SetWinEventHook(u32, u32, ?H, Watch, u32, u32, u32) callconv(.winapi) ?H;
extern "user32" fn UnhookWinEvent(H) callconv(.winapi) i32;

const class_name = std.unicode.utf8ToUtf16LeStringLiteral("ZuiBackdrop");
const shell_name = std.unicode.utf8ToUtf16LeStringLiteral("Progman");
const worker_name = std.unicode.utf8ToUtf16LeStringLiteral("WorkerW");
const icons_name = std.unicode.utf8ToUtf16LeStringLiteral("SHELLDLL_DefView");
const restart_name = std.unicode.utf8ToUtf16LeStringLiteral("TaskbarCreated");

const spawn_worker = 0x052c;
const spawn_kind = 0xd;
const spawn_flag = 1;
const spawn_ms = 1000;
const settle_ms = 3000;
const wm_destroy = 0x0002;
const wm_quit = 0x0012;
const wm_displaychange = 0x007e;
const wm_dpichanged = 0x02e0;
const wm_dpichanged_afterparent = 0x02e3;
const wm_retry = 0x8000;
const ws_popup: u32 = 0x80000000;
const ws_child: u32 = 0x40000000;
const ws_ex_layered: u32 = 0x00080000;
const lwa_alpha: u32 = 0x2;
const opaque_alpha = 255;
const swp_nozorder: u32 = 0x0004;
const swp_noactivate: u32 = 0x0010;
const swp_showwindow: u32 = 0x0040;
const gwlp_userdata = -21;
const object_create: u32 = 0x8000;
const location_change: u32 = 0x800b;
const whole_window = 0;
const pm_remove = 1;
const qs_allinput = 0x04ff;
const mwmo_inputavailable = 0x0004;
const base_dpi = 96;

pub const Size = struct { width: u32 = 0, height: u32 = 0, scale: f32 = 0 };

pub const Events = struct {
    context: ?*anyopaque,
    resized: *const fn (?*anyopaque, Size) void,
    replaced: *const fn (?*anyopaque) void,
    lost: *const fn (?*anyopaque) void,
};

pub const Error = error{ NoShell, NoDesktopLayer, Unavailable, OutOfMemory };

const Place = struct { parent: H, below: ?H };

pub const Surface = struct {
    allocator: Allocator,
    instance: ?H,
    watch: H,
    restart: u32,
    events: Events,
    hwnd: H = undefined,
    parent: H = undefined,
    below: ?H = null,
    hook: ?H = null,
    size: Size = .{},
    alive: bool = false,
    attaching: bool = false,

    pub fn open(allocator: Allocator, events: Events) Error!*Surface {
        const surface = try allocator.create(Surface);
        errdefer allocator.destroy(surface);
        const instance = GetModuleHandleW(null);
        const class: Class = .{ .procedure = procedure, .instance = instance, .name = class_name };
        _ = RegisterClassExW(&class);
        const made = CreateWindowExW(
            0,
            class_name,
            null,
            ws_popup,
            0,
            0,
            0,
            0,
            null,
            null,
            instance,
            null,
        );
        const watch = made orelse return error.Unavailable;
        errdefer _ = DestroyWindow(watch);
        surface.* = .{
            .allocator = allocator,
            .instance = instance,
            .watch = watch,
            .restart = RegisterWindowMessageW(restart_name),
            .events = events,
        };
        _ = SetWindowLongPtrW(watch, gwlp_userdata, @bitCast(@intFromPtr(surface)));
        try surface.attach();
        return surface;
    }

    pub fn close(surface: *Surface) void {
        if (surface.hook) |hook| {
            _ = UnhookWinEvent(hook);
        }
        _ = SetWindowLongPtrW(surface.watch, gwlp_userdata, 0);
        _ = DestroyWindow(surface.watch);
        if (surface.alive) {
            _ = SetWindowLongPtrW(surface.hwnd, gwlp_userdata, 0);
            _ = DestroyWindow(surface.hwnd);
        }
        surface.allocator.destroy(surface);
    }

    fn attach(surface: *Surface) Error!void {
        surface.attaching = true;
        defer surface.attaching = false;
        const shell = FindWindowW(shell_name, null) orelse return error.NoShell;
        var process: u32 = 0;
        _ = GetWindowThreadProcessId(shell, &process);
        const watched = SetWinEventHook(object_create, location_change, null, moved, process, 0, 0);
        const hook = watched orelse return error.Unavailable;
        errdefer _ = UnhookWinEvent(hook);
        const place = try settle(shell);
        const made = CreateWindowExW(
            ws_ex_layered,
            class_name,
            null,
            ws_child,
            0,
            0,
            0,
            0,
            place.parent,
            null,
            surface.instance,
            null,
        );
        const hwnd = made orelse return error.Unavailable;
        errdefer _ = DestroyWindow(hwnd);
        const shown = SetLayeredWindowAttributes(hwnd, 0, opaque_alpha, lwa_alpha);
        if (shown == 0) return error.Unavailable;
        if (surface.hook) |old| {
            _ = UnhookWinEvent(old);
        }
        surface.hook = hook;
        surface.hwnd = hwnd;
        surface.parent = place.parent;
        surface.below = place.below;
        _ = SetWindowLongPtrW(hwnd, gwlp_userdata, @bitCast(@intFromPtr(surface)));
        surface.fit();
        surface.alive = true;
    }

    fn restore(surface: *Surface) void {
        if (surface.alive or surface.attaching) return;
        surface.attach() catch |err| switch (err) {
            error.NoShell => return,
            else => return surface.events.lost(surface.events.context),
        };
        surface.events.replaced(surface.events.context);
    }

    fn heard(surface: *Surface, hwnd: H, message: u32) void {
        const scaled = message == wm_dpichanged or message == wm_dpichanged_afterparent;
        if (message == wm_destroy and surface.alive and hwnd == surface.hwnd) {
            surface.alive = false;
            _ = PostMessageW(surface.watch, wm_retry, 0, 0);
        } else if (message == wm_retry or message == surface.restart) {
            surface.restore();
        } else if ((scaled or message == wm_displaychange) and surface.alive) {
            surface.fit();
        }
    }

    fn fit(surface: *Surface) void {
        var area: Box = .{};
        _ = GetClientRect(surface.parent, &area);
        const order = if (surface.below == null) swp_nozorder else 0;
        const flags = order | swp_noactivate | swp_showwindow;
        _ = SetWindowPos(surface.hwnd, surface.below, 0, 0, area.right, area.bottom, flags);
        const dpi: f32 = @floatFromInt(GetDpiForWindow(surface.hwnd));
        const width: u32 = @intCast(area.right);
        const height: u32 = @intCast(area.bottom);
        const next: Size = .{ .width = width, .height = height, .scale = dpi / base_dpi };
        if (std.meta.eql(next, surface.size)) return;
        surface.size = next;
        if (surface.alive) surface.events.resized(surface.events.context, next);
    }
};

fn settle(shell: H) Error!Place {
    _ = SendMessageTimeoutW(shell, spawn_worker, spawn_kind, spawn_flag, 0, spawn_ms, null);
    const deadline = GetTickCount64() + settle_ms;
    var now = GetTickCount64();
    while (find(shell) == null and now < deadline) : (now = GetTickCount64()) {
        const left: u32 = @intCast(deadline - now);
        _ = MsgWaitForMultipleObjectsEx(0, null, left, qs_allinput, mwmo_inputavailable);
        var message: Message = undefined;
        while (PeekMessageW(&message, null, 0, 0, pm_remove) != 0) {
            if (message.id == wm_quit) {
                PostQuitMessage(@intCast(message.word));
                return error.Unavailable;
            }
            _ = DispatchMessageW(&message);
        }
    }
    return find(shell) orelse error.NoDesktopLayer;
}

fn find(shell: H) ?Place {
    if (FindWindowExW(shell, null, icons_name, null)) |view| {
        _ = FindWindowExW(shell, null, worker_name, null) orelse return null;
        return .{ .parent = shell, .below = view };
    }
    var host = FindWindowExW(null, null, worker_name, null);
    while (host) |candidate| {
        const wallpaper = FindWindowExW(null, candidate, worker_name, null);
        if (FindWindowExW(candidate, null, icons_name, null) != null) {
            return .{ .parent = wallpaper orelse return null, .below = null };
        }
        host = wallpaper;
    }
    return null;
}

fn owner(hwnd: H) ?*Surface {
    const value: usize = @bitCast(GetWindowLongPtrW(hwnd, gwlp_userdata));
    return if (value == 0) null else @ptrFromInt(value);
}

fn procedure(hwnd: H, message: u32, wparam: usize, lparam: isize) callconv(.winapi) isize {
    if (owner(hwnd)) |surface| surface.heard(hwnd, message);
    return DefWindowProcW(hwnd, message, wparam, lparam);
}

fn moved(_: ?H, event: u32, window: ?H, part: i32, _: i32, _: u32, _: u32) callconv(.winapi) void {
    if (event != location_change or part != whole_window) return;
    const layer = FindWindowExW(window orelse return, null, class_name, null) orelse return;
    if (owner(layer)) |surface| surface.fit();
}
