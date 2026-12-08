// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const backdrop = @import("backdrop");
const testing = std.testing;

const H = *anyopaque;
const Text = [*:0]const u16;
const Procedure = *const fn (H, u32, usize, isize) callconv(.winapi) isize;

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
extern "user32" fn SetWindowPos(H, ?H, i32, i32, i32, i32, u32) callconv(.winapi) i32;
extern "user32" fn GetParent(H) callconv(.winapi) ?H;
extern "user32" fn GetWindow(H, u32) callconv(.winapi) ?H;
extern "user32" fn GetWindowLongPtrW(H, i32) callconv(.winapi) isize;
extern "user32" fn GetClientRect(H, *Box) callconv(.winapi) i32;
extern "user32" fn IsWindow(?H) callconv(.winapi) i32;
extern "user32" fn FindWindowExW(?H, ?H, Text, ?Text) callconv(.winapi) ?H;
extern "user32" fn PostMessageW(H, u32, usize, isize) callconv(.winapi) i32;
extern "user32" fn RegisterWindowMessageW(Text) callconv(.winapi) u32;
extern "user32" fn PeekMessageW(*Message, ?H, u32, u32, u32) callconv(.winapi) i32;
extern "user32" fn DispatchMessageW(*const Message) callconv(.winapi) isize;

const ws_popup: u32 = 0x80000000;
const ws_child: u32 = 0x40000000;
const ws_ex_layered: isize = 0x00080000;
const gwl_exstyle = -20;
const gw_hwndnext = 2;
const pm_remove = 1;
const swp_keep: u32 = 0x0001 | 0x0002 | 0x0010;
const swp_resize: u32 = 0x0002 | 0x0004 | 0x0010;
const spawn_worker = 0x052c;
const late_worker = 0x8000;
const everyone: H = @ptrFromInt(0xffff);
const worker_name = std.unicode.utf8ToUtf16LeStringLiteral("WorkerW");
const restart_name = std.unicode.utf8ToUtf16LeStringLiteral("TaskbarCreated");

var spawn = false;

fn fake(hwnd: H, message: u32, wparam: usize, lparam: isize) callconv(.winapi) isize {
    const missing = FindWindowExW(hwnd, null, worker_name, null) == null;
    if (message == spawn_worker and spawn and missing) {
        _ = PostMessageW(hwnd, late_worker, 0, 0);
    }
    if (message == late_worker and missing) {
        const area = client(hwnd);
        _ = make("WorkerW", hwnd, area[0], area[1]) catch null;
    }
    return DefWindowProcW(hwnd, message, wparam, lparam);
}

fn make(comptime name: []const u8, parent: ?H, width: i32, height: i32) !H {
    const class_name = std.unicode.utf8ToUtf16LeStringLiteral(name);
    const instance = GetModuleHandleW(null);
    const class: Class = .{ .procedure = fake, .instance = instance, .name = class_name };
    _ = RegisterClassExW(&class);
    const style = if (parent == null) ws_popup else ws_child;
    const made = CreateWindowExW(
        0,
        class_name,
        null,
        style,
        0,
        0,
        width,
        height,
        parent,
        null,
        instance,
        null,
    );
    return made orelse error.TestWindow;
}

fn pump() void {
    var message: Message = undefined;
    while (PeekMessageW(&message, null, 0, 0, pm_remove) != 0) {
        _ = DispatchMessageW(&message);
    }
}

fn restart() void {
    _ = PostMessageW(everyone, RegisterWindowMessageW(restart_name), 0, 0);
    pump();
}

fn client(hwnd: H) [2]i32 {
    var area: Box = .{};
    _ = GetClientRect(hwnd, &area);
    return .{ area.right, area.bottom };
}

const Probe = struct {
    resized: u32 = 0,
    replaced: u32 = 0,
    lost: u32 = 0,
    size: backdrop.Size = .{},

    fn events(probe: *Probe) backdrop.Events {
        return .{ .context = probe, .resized = grown, .replaced = swapped, .lost = gone };
    }

    fn of(context: ?*anyopaque) *Probe {
        return @ptrCast(@alignCast(context));
    }

    fn grown(context: ?*anyopaque, next: backdrop.Size) void {
        const probe = of(context);
        probe.resized += 1;
        probe.size = next;
    }

    fn swapped(context: ?*anyopaque) void {
        of(context).replaced += 1;
    }

    fn gone(context: ?*anyopaque) void {
        of(context).lost += 1;
    }
};

test "Windows: no Progman window gives NoShell" {
    var probe: Probe = .{};
    const opened = backdrop.Surface.open(testing.allocator, probe.events());
    try testing.expectError(error.NoShell, opened);
    try testing.expectEqual(@as(u32, 0), probe.lost);
}

test "Windows: Progman without a wallpaper WorkerW gives NoDesktopLayer" {
    var probe: Probe = .{};
    const shell = try make("Progman", null, 1280, 720);
    defer _ = DestroyWindow(shell);
    const opened = backdrop.Surface.open(testing.allocator, probe.events());
    try testing.expectError(error.NoDesktopLayer, opened);
    _ = try make("SHELLDLL_DefView", shell, 1280, 720);
    const icons_only = backdrop.Surface.open(testing.allocator, probe.events());
    try testing.expectError(error.NoDesktopLayer, icons_only);
}

test "Windows: raised layout puts the layer under the icons and over the WorkerW" {
    var probe: Probe = .{};
    const shell = try make("Progman", null, 1280, 720);
    defer _ = DestroyWindow(shell);
    const icons = try make("SHELLDLL_DefView", shell, 1280, 720);
    const worker = try make("WorkerW", shell, 1280, 720);
    const surface = try backdrop.Surface.open(testing.allocator, probe.events());
    defer surface.close();
    try testing.expectEqual(@as(?H, shell), GetParent(surface.hwnd));
    try testing.expectEqual(@as(?H, surface.hwnd), GetWindow(icons, gw_hwndnext));
    try testing.expectEqual(@as(?H, worker), GetWindow(surface.hwnd, gw_hwndnext));
    const extended = GetWindowLongPtrW(surface.hwnd, gwl_exstyle);
    try testing.expect(extended & ws_ex_layered != 0);
    try testing.expectEqual([2]i32{ 1280, 720 }, client(surface.hwnd));
    try testing.expectEqual(@as(u32, 1280), surface.size.width);
    try testing.expectEqual(@as(u32, 720), surface.size.height);
    try testing.expect(surface.size.scale >= 1);
    try testing.expectEqual(@as(u32, 0), probe.resized);
}

test "Windows: classic layout puts the layer in the WorkerW after the icon host" {
    var probe: Probe = .{};
    const shell = try make("Progman", null, 1920, 1080);
    defer _ = DestroyWindow(shell);
    const wallpaper = try make("WorkerW", null, 1920, 1080);
    defer _ = DestroyWindow(wallpaper);
    const host = try make("WorkerW", null, 1920, 1080);
    defer _ = DestroyWindow(host);
    _ = try make("SHELLDLL_DefView", host, 1920, 1080);
    try testing.expect(SetWindowPos(wallpaper, host, 0, 0, 0, 0, swp_keep) != 0);
    const decoy = try make("WorkerW", null, 640, 480);
    defer _ = DestroyWindow(decoy);
    const surface = try backdrop.Surface.open(testing.allocator, probe.events());
    defer surface.close();
    try testing.expectEqual(@as(?H, wallpaper), GetParent(surface.hwnd));
    try testing.expectEqual([2]i32{ 1920, 1080 }, client(surface.hwnd));
    try testing.expectEqual(@as(u32, 1920), surface.size.width);
    try testing.expectEqual(@as(u32, 1080), surface.size.height);
}

test "Windows: a WorkerW that Explorer makes after the message is found in the wait" {
    var probe: Probe = .{};
    spawn = true;
    defer spawn = false;
    const shell = try make("Progman", null, 1280, 720);
    defer _ = DestroyWindow(shell);
    const icons = try make("SHELLDLL_DefView", shell, 1280, 720);
    try testing.expectEqual(@as(?H, null), FindWindowExW(shell, null, worker_name, null));
    const surface = try backdrop.Surface.open(testing.allocator, probe.events());
    defer surface.close();
    const worker = FindWindowExW(shell, null, worker_name, null);
    try testing.expect(worker != null);
    try testing.expectEqual(@as(?H, shell), GetParent(surface.hwnd));
    try testing.expectEqual(@as(?H, surface.hwnd), GetWindow(icons, gw_hwndnext));
    try testing.expectEqual(worker, GetWindow(surface.hwnd, gw_hwndnext));
}

test "Windows: a parent size change refits the layer and reports the size once" {
    var probe: Probe = .{};
    const shell = try make("Progman", null, 1280, 720);
    defer _ = DestroyWindow(shell);
    _ = try make("SHELLDLL_DefView", shell, 1280, 720);
    _ = try make("WorkerW", shell, 1280, 720);
    const surface = try backdrop.Surface.open(testing.allocator, probe.events());
    defer surface.close();
    try testing.expect(SetWindowPos(shell, null, 0, 0, 2560, 1440, swp_resize) != 0);
    pump();
    try testing.expectEqual(@as(u32, 1), probe.resized);
    try testing.expectEqual(@as(u32, 2560), probe.size.width);
    try testing.expectEqual(@as(u32, 1440), probe.size.height);
    try testing.expectEqual([2]i32{ 2560, 1440 }, client(surface.hwnd));
    try testing.expect(SetWindowPos(shell, null, 0, 0, 2560, 1440, swp_resize) != 0);
    pump();
    try testing.expectEqual(@as(u32, 1), probe.resized);
    try testing.expectEqual(@as(u32, 0), probe.replaced);
}

test "Windows: close removes the layer and reports nothing" {
    var probe: Probe = .{};
    const shell = try make("Progman", null, 1280, 720);
    defer _ = DestroyWindow(shell);
    _ = try make("SHELLDLL_DefView", shell, 1280, 720);
    _ = try make("WorkerW", shell, 1280, 720);
    const surface = try backdrop.Surface.open(testing.allocator, probe.events());
    const layer = surface.hwnd;
    surface.close();
    pump();
    try testing.expectEqual(@as(i32, 0), IsWindow(layer));
    try testing.expectEqual(@as(u32, 0), probe.replaced);
    try testing.expectEqual(@as(u32, 0), probe.lost);
}

test "Windows: an Explorer restart attaches the layer again, lost only when that fails" {
    var probe: Probe = .{};
    spawn = true;
    defer spawn = false;
    const first = try make("Progman", null, 1280, 720);
    _ = try make("SHELLDLL_DefView", first, 1280, 720);
    const surface = try backdrop.Surface.open(testing.allocator, probe.events());
    defer surface.close();
    try testing.expect(DestroyWindow(surface.hwnd) != 0);
    pump();
    try testing.expectEqual(@as(u32, 1), probe.replaced);
    try testing.expectEqual(@as(?H, first), GetParent(surface.hwnd));
    restart();
    try testing.expectEqual(@as(u32, 1), probe.replaced);
    try testing.expect(DestroyWindow(first) != 0);
    pump();
    try testing.expectEqual(@as(u32, 1), probe.replaced);
    try testing.expectEqual(@as(u32, 0), probe.lost);
    const second = try make("Progman", null, 1600, 900);
    const icons = try make("SHELLDLL_DefView", second, 1600, 900);
    restart();
    try testing.expectEqual(@as(u32, 2), probe.replaced);
    try testing.expectEqual(@as(?H, second), GetParent(surface.hwnd));
    try testing.expectEqual(@as(?H, surface.hwnd), GetWindow(icons, gw_hwndnext));
    try testing.expectEqual([2]i32{ 1600, 900 }, client(surface.hwnd));
    try testing.expectEqual(@as(u32, 1600), surface.size.width);
    try testing.expectEqual(@as(u32, 900), surface.size.height);
    try testing.expect(DestroyWindow(second) != 0);
    pump();
    spawn = false;
    const third = try make("Progman", null, 1280, 720);
    defer _ = DestroyWindow(third);
    restart();
    try testing.expectEqual(@as(u32, 1), probe.lost);
    try testing.expectEqual(@as(u32, 2), probe.replaced);
    try testing.expectEqual(@as(u32, 0), probe.resized);
}
