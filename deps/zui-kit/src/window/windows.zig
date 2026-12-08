// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const loop = @import("loop");
const api = @import("window.zig");
const appearance_mod = @import("appearance.zig");
const win = @import("win");

const Allocator = std.mem.Allocator;
const H = *anyopaque;

const Point = extern struct { x: i32 = 0, y: i32 = 0 };
pub const Box = extern struct { left: i32 = 0, top: i32 = 0, right: i32 = 0, bottom: i32 = 0 };
const Margins = extern struct { left: i32 = 0, right: i32 = 0, top: i32 = 0, bottom: i32 = 0 };
const Proc = *const fn (H, u32, usize, isize) callconv(.winapi) isize;
const Class = extern struct {
    size: u32 = @sizeOf(Class),
    style: u32 = 0,
    proc: Proc,
    class_extra: i32 = 0,
    window_extra: i32 = 0,
    instance: ?H,
    icon: ?H = null,
    cursor: ?H,
    background: ?H = null,
    menu: ?[*:0]const u16 = null,
    name: [*:0]const u16,
    small_icon: ?H = null,
};
const Monitor = extern struct {
    size: u32 = @sizeOf(Monitor),
    area: Box = .{},
    work: Box = .{},
    flags: u32 = 0,
};
const Track = extern struct { size: u32 = @sizeOf(Track), flags: u32, hwnd: H, hover: u32 = 0 };
const Composition = extern struct { style: u32, pos: Point, area: Box = .{} };
const Candidate = extern struct { index: u32 = 0, style: u32, pos: Point, area: Box = .{} };
const MinMaxInfo = extern struct {
    reserved: Point = .{},
    max_size: Point = .{},
    max_position: Point = .{},
    min_track_size: Point = .{},
    max_track_size: Point = .{},
};
const BitmapInfoHeader = extern struct {
    size: u32 = @sizeOf(BitmapInfoHeader),
    width: i32 = 0,
    height: i32 = 0,
    planes: u16 = 1,
    bit_count: u16 = 32,
    compression: u32 = 0,
    size_image: u32 = 0,
    x_pels_per_meter: i32 = 0,
    y_pels_per_meter: i32 = 0,
    clr_used: u32 = 0,
    clr_important: u32 = 0,
};
const k32 = struct {
    extern "kernel32" fn GetModuleHandleW(?[*:0]const u16) callconv(.winapi) ?H;
    extern "kernel32" fn CloseHandle(H) callconv(.winapi) i32;
    extern "kernel32" fn CreateWaitableTimerExW(?H, ?[*:0]const u16, u32, u32) callconv(.winapi) ?H;
    extern "kernel32" fn SetWaitableTimer(H, *const i64, i32, ?H, ?H, i32) callconv(.winapi) i32;
    extern "kernel32" fn QueryPerformanceCounter(*i64) callconv(.winapi) i32;
    extern "kernel32" fn QueryPerformanceFrequency(*i64) callconv(.winapi) i32;
    extern "kernel32" fn GlobalAlloc(u32, usize) callconv(.winapi) ?H;
    extern "kernel32" fn GlobalLock(H) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GlobalUnlock(H) callconv(.winapi) i32;
    extern "kernel32" fn GlobalFree(H) callconv(.winapi) ?H;
    extern "kernel32" fn GlobalSize(H) callconv(.winapi) usize;
};
const u32x = struct {
    extern "user32" fn RegisterClassExW(*const Class) callconv(.winapi) u16;
    extern "user32" fn CreateWindowExW(
        u32,
        [*:0]const u16,
        [*:0]const u16,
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
    extern "user32" fn ShowWindow(H, i32) callconv(.winapi) i32;
    extern "user32" fn GetWindowLongPtrW(H, i32) callconv(.winapi) isize;
    extern "user32" fn SetWindowLongPtrW(H, i32, isize) callconv(.winapi) isize;
    extern "user32" fn GetClientRect(H, *Box) callconv(.winapi) i32;
    extern "user32" fn GetWindowRect(H, *Box) callconv(.winapi) i32;
    extern "user32" fn SetWindowPos(H, ?H, i32, i32, i32, i32, u32) callconv(.winapi) i32;
    extern "user32" fn AdjustWindowRectExForDpi(*Box, u32, i32, u32, u32) callconv(.winapi) i32;
    extern "user32" fn GetDpiForWindow(H) callconv(.winapi) u32;
    extern "user32" fn GetSystemMetricsForDpi(i32, u32) callconv(.winapi) i32;
    extern "user32" fn SetProcessDpiAwarenessContext(?H) callconv(.winapi) i32;
    extern "user32" fn LoadCursorW(?H, usize) callconv(.winapi) ?H;
    extern "user32" fn SetCursor(?H) callconv(.winapi) ?H;
    extern "user32" fn ScreenToClient(H, *Point) callconv(.winapi) i32;
    extern "user32" fn RegisterClipboardFormatW([*:0]const u16) callconv(.winapi) u32;
    extern "user32" fn SetCapture(H) callconv(.winapi) ?H;
    extern "user32" fn ReleaseCapture() callconv(.winapi) i32;
    extern "user32" fn TrackMouseEvent(*Track) callconv(.winapi) i32;
    extern "user32" fn GetKeyState(i32) callconv(.winapi) i16;
    extern "user32" fn MapVirtualKeyW(u32, u32) callconv(.winapi) u32;
    extern "user32" fn GetKeyboardState(*[256]u8) callconv(.winapi) i32;
    extern "user32" fn ToUnicode(u32, u32, *const [256]u8, [*]u16, i32, u32) callconv(.winapi) i32;
    extern "user32" fn SetForegroundWindow(H) callconv(.winapi) i32;
    extern "user32" fn IsZoomed(H) callconv(.winapi) i32;
    extern "user32" fn SendMessageW(H, u32, usize, isize) callconv(.winapi) isize;
    extern "user32" fn MonitorFromWindow(H, u32) callconv(.winapi) ?H;
    extern "user32" fn MonitorFromPoint(Point, u32) callconv(.winapi) ?H;
    extern "user32" fn GetMonitorInfoW(?H, *Monitor) callconv(.winapi) i32;
    extern "user32" fn OpenClipboard(?H) callconv(.winapi) i32;
    extern "user32" fn EmptyClipboard() callconv(.winapi) i32;
    extern "user32" fn CloseClipboard() callconv(.winapi) i32;
    extern "user32" fn SetClipboardData(u32, H) callconv(.winapi) ?H;
    extern "user32" fn GetClipboardData(u32) callconv(.winapi) ?H;
    extern "user32" fn IsClipboardFormatAvailable(u32) callconv(.winapi) i32;
    extern "shell32" fn DragAcceptFiles(H, i32) callconv(.winapi) void;
    extern "shell32" fn DragQueryFileW(H, u32, ?[*]u16, u32) callconv(.winapi) u32;
    extern "shell32" fn DragFinish(H) callconv(.winapi) void;
    extern "imm32" fn ImmGetContext(H) callconv(.winapi) ?H;
    extern "imm32" fn ImmReleaseContext(H, H) callconv(.winapi) i32;
    extern "imm32" fn ImmSetCompositionWindow(H, *const Composition) callconv(.winapi) i32;
    extern "imm32" fn ImmSetCandidateWindow(H, *const Candidate) callconv(.winapi) i32;
    extern "imm32" fn ImmAssociateContextEx(H, ?H, u32) callconv(.winapi) i32;
};

const dwm = struct {
    extern "dwmapi" fn DwmSetWindowAttribute(H, u32, *const anyopaque, u32) callconv(.winapi) i32;
    extern "dwmapi" fn DwmExtendFrameIntoClientArea(H, *const Margins) callconv(.winapi) i32;
};

const wm_size = 0x0005;
const wm_setfocus = 0x0007;
const wm_killfocus = 0x0008;
const wm_close = 0x0010;
const wm_erasebkgnd = 0x0014;
const wm_settingchange = 0x001a;
const wm_setcursor = 0x0020;
const wm_getminmaxinfo = 0x0024;
const wm_nccalcsize = 0x0083;
const wm_nchittest = 0x0084;
const wm_nclbuttondown = 0x00a1;
const wm_nclbuttonup = 0x00a2;
const wm_keydown = 0x0100;
const wm_keyup = 0x0101;
const wm_char = 0x0102;
const wm_syskeydown = 0x0104;
const wm_syskeyup = 0x0105;
const wm_mousemove = 0x0200;
const wm_lbuttondown = 0x0201;
const wm_lbuttonup = 0x0202;
const wm_rbuttondown = 0x0204;
const wm_rbuttonup = 0x0205;
const wm_mbuttondown = 0x0207;
const wm_mbuttonup = 0x0208;
const wm_mousewheel = 0x020a;
const wm_mousehwheel = 0x020e;
const wm_dropfiles = 0x0233;
const wm_mouseleave = 0x02a3;
const wm_dpichanged = 0x02e0;

const ws_popup: u32 = 0x80000000;
const ws_visible: u32 = 0x10000000;
const ws_caption: u32 = 0x00c00000;
const ws_sysmenu: u32 = 0x00080000;
const ws_thickframe: u32 = 0x00040000;
const ws_minimizebox: u32 = 0x00020000;
const ws_maximizebox: u32 = 0x00010000;
const swp_nosize: u32 = 0x0001;
const swp_nomove: u32 = 0x0002;
const swp_nozorder: u32 = 0x0004;
const swp_noactivate: u32 = 0x0010;
const swp_framechanged: u32 = 0x0020;
const dwmwa_backdrop: u32 = 38;
const dwmsbt_auto: u32 = 0;
const dwmsbt_acrylic: u32 = 3;
const gwlp_userdata = -21;
const gwl_style = -16;
const wheel_step = 15.0;

const class_name = std.unicode.utf8ToUtf16LeStringLiteral("ZuiWindow");
const png_format_name = std.unicode.utf8ToUtf16LeStringLiteral("PNG");
const cf_dib: u32 = 8;
var class_ready = false;

const Due = packed struct { resize: bool = false, paste: bool = false };

pub const Window = struct {
    gpa: Allocator,
    events: loop.EventLoop,
    sink: api.Sink,
    instance: ?H = null,
    hwnd: H = undefined,
    created: bool = false,
    timer: ?H = null,
    watcher: loop.Watcher = .{},
    tick: ?loop.Timer = null,
    soon: ?loop.Timer = null,
    due: Due = .{},
    frame_wanted: bool = false,
    draw_now: bool = false,
    shown: bool = false,
    minimized: bool = false,
    panel: bool,
    close_on_blur: bool,
    resizable: bool,
    decorations: bool,
    fullscreen: bool = false,
    place: Box = .{},
    base: [2]u32,
    dpi: u32 = 96,
    pixels: [2]u32 = .{ 1, 1 },
    logical: [2]u32 = .{ 1, 1 },
    x: f32 = 0,
    y: f32 = 0,
    focused_once: bool = false,
    tracking: bool = false,
    surrogate: u32 = 0,
    text_input: ?[2]Point = null,
    associated: bool = false,
    blur_asked: ?bool = null,
    blur_offered: bool = false,
    min_width: u32 = 0,
    min_height: u32 = 0,
    cursor_shape: api.CursorShape = .default,
    cursor_handle: ?H = null,
    maximize_rect: ?[4]f32 = null,
    maximize_modal_disabled: bool = false,
    current_appearance: api.Appearance = .{},

    pub fn open(
        gpa: Allocator,
        events: loop.EventLoop,
        options: api.Options,
        sink: api.Sink,
    ) api.Error!*Window {
        if (options.width < 1 or options.height < 1 or
            options.width > 4096 or options.height > 4096) return error.Unavailable;
        const w = try gpa.create(Window);
        w.* = .{
            .gpa = gpa,
            .events = events,
            .sink = sink,
            .panel = options.panel,
            .close_on_blur = options.close_on_blur,
            .resizable = options.resizable,
            .decorations = options.decorations,
            .base = .{ options.width, options.height },
            .min_width = options.min_width,
            .min_height = options.min_height,
        };
        w.build(options) catch {
            w.teardown();
            gpa.destroy(w);
            return error.Unavailable;
        };
        return w;
    }

    fn build(w: *Window, options: api.Options) !void {
        w.instance = k32.GetModuleHandleW(null);
        if (!class_ready) {
            const ctx: usize = @bitCast(@as(isize, -4));
            _ = u32x.SetProcessDpiAwarenessContext(@ptrFromInt(ctx));
            const class: Class = .{
                .proc = proc,
                .instance = w.instance,
                .cursor = u32x.LoadCursorW(null, 32512),
                .name = class_name,
            };
            if (u32x.RegisterClassExW(&class) == 0) return error.Unavailable;
            class_ready = true;
        }
        const title = try std.unicode.utf8ToUtf16LeAllocZ(w.gpa, options.title);
        defer w.gpa.free(title);
        const placed: i32 = @bitCast(ws_popup);
        w.hwnd = u32x.CreateWindowExW(
            w.extendedStyle(),
            class_name,
            title,
            w.style(),
            placed,
            placed,
            @intCast(options.width),
            @intCast(options.height),
            null,
            null,
            w.instance,
            null,
        ) orelse return error.Unavailable;
        w.created = true;
        _ = u32x.SetWindowLongPtrW(w.hwnd, gwlp_userdata, @bitCast(@intFromPtr(w)));
        w.dpi = u32x.GetDpiForWindow(w.hwnd);
        if (w.dpi == 0) w.dpi = 96;
        w.placeClient(options.width, options.height);
        w.readClient();
        if (options.panel) w.placeNear(options.at);
        w.current_appearance = appearance_mod.detect();
        u32x.DragAcceptFiles(w.hwnd, 1);
        const access = 0x1f0003;
        w.timer = k32.CreateWaitableTimerExW(null, null, 2, access) orelse
            k32.CreateWaitableTimerExW(null, null, 0, access);
        if (w.timer) |timer| {
            const ready: loop.SourceCallback = .init(w, frameSource);
            w.events.watch(&w.watcher, timer, .none, ready) catch return error.Unavailable;
        }
        w.tick = w.events.addTimer(.init(w, frameReady)) catch return error.Unavailable;
        w.soon = w.events.addTimer(.init(w, deferred)) catch return error.Unavailable;
        w.defer_(.{ .resize = true });
        if (options.fullscreen) w.setPresentation(.{
            .resizable = options.resizable,
            .decorations = options.decorations,
            .fullscreen = true,
        });
    }

    fn teardown(w: *Window) void {
        w.events.unwatch(&w.watcher);
        if (w.tick) |t| w.events.removeTimer(t);
        if (w.soon) |t| w.events.removeTimer(t);
        if (w.timer) |timer| _ = k32.CloseHandle(timer);
        if (w.created) {
            _ = u32x.SetWindowLongPtrW(w.hwnd, gwlp_userdata, 0);
            _ = u32x.DestroyWindow(w.hwnd);
        }
    }

    pub fn close(w: *Window) void {
        w.teardown();
        w.gpa.destroy(w);
    }

    pub fn size(w: *const Window) api.Size {
        return .{ .width = w.logical[0], .height = w.logical[1], .scale = w.scale() };
    }

    pub fn surface(w: *Window) api.Surface {
        return .{ .connection = w.instance.?, .window = w.hwnd };
    }

    pub fn requestFrame(w: *Window, delay_ms: u64) void {
        if (w.frame_wanted and (delay_ms > 0 or !w.draw_now)) return;
        w.frame_wanted = true;
        const at_vblank = !w.draw_now and delay_ms == 0 and w.watcher.source != null;
        if (at_vblank and w.vblank()) return w.events.setInterest(&w.watcher, .read);
        w.events.arm(w.tick.?, delay_ms);
    }

    pub fn presented(_: *Window, _: bool) void {}

    fn vblank(w: *Window) bool {
        var timing = std.mem.zeroes(win.DWM_TIMING_INFO);
        timing.cbSize = @sizeOf(win.DWM_TIMING_INFO);
        if (win.DwmGetCompositionTimingInfo(null, &timing) < 0) return false;
        const period: i64 = @intCast(timing.qpcRefreshPeriod);
        var now: i64 = 0;
        var frequency: i64 = 0;
        _ = k32.QueryPerformanceCounter(&now);
        _ = k32.QueryPerformanceFrequency(&frequency);
        if (period <= 0 or frequency <= 0) return false;
        var next: i64 = @intCast(timing.qpcVBlank);
        if (now >= next) next += (@divFloor(now - next, period) + 1) * period;
        const due = -@as(i64, @max(1, @divFloor((next - now) * 10_000_000, frequency)));
        return k32.SetWaitableTimer(w.timer.?, &due, 0, null, null, 0) != 0;
    }

    pub fn setPresentation(w: *Window, presentation: api.Presentation) void {
        if (w.panel) return;
        const enter = presentation.fullscreen and !w.fullscreen;
        const leave = !presentation.fullscreen and w.fullscreen;
        if (enter) _ = u32x.GetWindowRect(w.hwnd, &w.place);
        w.resizable = presentation.resizable;
        w.decorations = presentation.decorations;
        w.fullscreen = presentation.fullscreen;
        _ = u32x.SetWindowLongPtrW(w.hwnd, gwl_style, w.style() | if (w.shown) ws_visible else 0);
        if (enter or leave) {
            var area = w.place;
            if (enter) {
                var monitor: Monitor = .{};
                _ = u32x.GetMonitorInfoW(u32x.MonitorFromWindow(w.hwnd, 2), &monitor);
                area = monitor.area;
            }
            const flags = swp_nozorder | swp_framechanged;
            _ = u32x.SetWindowPos(
                w.hwnd,
                null,
                area.left,
                area.top,
                area.right - area.left,
                area.bottom - area.top,
                flags,
            );
        } else {
            const flags = swp_nomove | swp_nosize | swp_nozorder |
                swp_noactivate | swp_framechanged;
            _ = u32x.SetWindowPos(w.hwnd, null, 0, 0, 0, 0, flags);
            w.placeClient(w.base[0], w.base[1]);
        }
        w.readClient();
        w.emit(.{ .resize = w.size() });
    }

    pub fn blurBehind(w: *Window, on: bool) bool {
        if (w.blur_asked == on) return w.blur_offered;
        w.blur_asked = on;
        w.blur_offered = false;
        const edge: i32 = if (on) -1 else 0;
        const frame: Margins = .{ .left = edge, .right = edge, .top = edge, .bottom = edge };
        const kind = if (on) dwmsbt_acrylic else dwmsbt_auto;
        if (dwm.DwmExtendFrameIntoClientArea(w.hwnd, &frame) < 0) return false;
        const chosen = dwm.DwmSetWindowAttribute(w.hwnd, dwmwa_backdrop, &kind, @sizeOf(u32)) >= 0;
        if (!chosen) _ = dwm.DwmExtendFrameIntoClientArea(w.hwnd, &Margins{});
        w.blur_offered = chosen;
        return chosen;
    }

    pub fn resize(w: *Window, width: u32, height: u32) void {
        w.base = .{ width, height };
        if (w.fullscreen or (width == w.logical[0] and height == w.logical[1])) return;
        w.placeClient(width, height);
        w.readClient();
        w.emit(.{ .resize = w.size() });
    }

    pub fn minimize(w: *Window) void {
        if (!w.panel) _ = u32x.ShowWindow(w.hwnd, 6);
    }

    pub fn hide(w: *Window) void {
        if (!w.panel) _ = u32x.ShowWindow(w.hwnd, 0);
    }

    pub fn show(w: *Window) void {
        if (w.panel) return;
        _ = u32x.ShowWindow(w.hwnd, 5);
        _ = u32x.SetForegroundWindow(w.hwnd);
    }

    pub fn toggleMaximize(w: *Window) void {
        if (!w.panel) _ = u32x.ShowWindow(w.hwnd, if (u32x.IsZoomed(w.hwnd) != 0) 9 else 3);
    }

    pub fn startMove(w: *Window) void {
        w.nonClient(2);
    }

    pub fn activate(w: *Window, token: ?[]const u8) void {
        _ = token;
        if (!w.shown) return;
        if (w.minimized) _ = u32x.ShowWindow(w.hwnd, 9);
        _ = u32x.SetForegroundWindow(w.hwnd);
    }

    pub fn requestPaste(w: *Window) void {
        w.defer_(.{ .paste = true });
    }

    pub fn setClipboard(w: *Window, text: []const u8) void {
        const wide = std.unicode.utf8ToUtf16LeAlloc(w.gpa, text) catch return;
        defer w.gpa.free(wide);
        const memory = k32.GlobalAlloc(2, (wide.len + 1) * 2) orelse return;
        const target: [*]u16 = @ptrCast(@alignCast(k32.GlobalLock(memory) orelse {
            _ = k32.GlobalFree(memory);
            return;
        }));
        @memcpy(target[0..wide.len], wide);
        target[wide.len] = 0;
        _ = k32.GlobalUnlock(memory);
        if (u32x.OpenClipboard(w.hwnd) == 0) {
            _ = k32.GlobalFree(memory);
            return;
        }
        _ = u32x.EmptyClipboard();
        if (u32x.SetClipboardData(13, memory) == null) _ = k32.GlobalFree(memory);
        _ = u32x.CloseClipboard();
    }

    pub fn setTextInput(w: *Window, state: ?api.TextInput) void {
        const box = if (state) |s| s.caret else null;
        if ((box != null) != w.associated) {
            _ = u32x.ImmAssociateContextEx(w.hwnd, null, if (box != null) 0x10 else 0);
            w.associated = box != null;
            w.text_input = null;
        }
        const caret = box orelse return;
        const factor = w.scale();
        const left: i32 = @intFromFloat(caret.x * factor);
        const top: Point = .{ .x = left, .y = @intFromFloat(caret.y * factor) };
        const lower = caret.y + @max(caret.h, 1);
        const bottom: Point = .{ .x = left, .y = @intFromFloat(lower * factor) };
        if (std.meta.eql(w.text_input, .{ top, bottom })) return;
        const context = u32x.ImmGetContext(w.hwnd) orelse return;
        defer _ = u32x.ImmReleaseContext(w.hwnd, context);
        _ = u32x.ImmSetCompositionWindow(context, &.{ .style = 2, .pos = top });
        _ = u32x.ImmSetCandidateWindow(context, &.{ .style = 0x40, .pos = bottom });
        w.text_input = .{ top, bottom };
    }

    pub fn setCursor(w: *Window, shape: api.CursorShape) void {
        w.cursor_shape = shape;
        w.cursor_handle = u32x.LoadCursorW(null, cursorId(shape));
        _ = u32x.SetCursor(w.cursor_handle);
    }

    pub fn setMinSize(w: *Window, width: u32, height: u32) void {
        w.min_width = width;
        w.min_height = height;
    }

    pub fn setMaximizeRect(w: *Window, rect: ?[4]f32, modal_disabled: bool) void {
        w.maximize_rect = rect;
        w.maximize_modal_disabled = modal_disabled;
    }

    pub fn appearance(w: *const Window) api.Appearance {
        return w.current_appearance;
    }

    pub fn readClipboardImage(w: *Window, arena: Allocator) ?api.ClipboardImage {
        const png_fmt = u32x.RegisterClipboardFormatW(png_format_name);
        const has_png = png_fmt != 0 and u32x.IsClipboardFormatAvailable(png_fmt) != 0;
        const has_dib = u32x.IsClipboardFormatAvailable(cf_dib) != 0;
        if (!has_png and !has_dib) return null;
        if (u32x.OpenClipboard(w.hwnd) == 0) return null;
        defer _ = u32x.CloseClipboard();
        if (has_png) {
            if (u32x.GetClipboardData(png_fmt)) |mem| {
                const sz = k32.GlobalSize(mem);
                if (sz > 0) {
                    if (k32.GlobalLock(mem)) |ptr| {
                        defer _ = k32.GlobalUnlock(mem);
                        const raw: [*]const u8 = @ptrCast(ptr);
                        const copy = arena.dupe(u8, raw[0..sz]) catch return null;
                        return .{ .png = copy };
                    }
                }
            }
        }
        if (!has_dib) return null;
        const mem = u32x.GetClipboardData(cf_dib) orelse return null;
        const sz = k32.GlobalSize(mem);
        if (sz < @sizeOf(BitmapInfoHeader)) return null;
        const ptr = k32.GlobalLock(mem) orelse return null;
        defer _ = k32.GlobalUnlock(mem);
        const raw: [*]const u8 = @ptrCast(ptr);
        return decodeDib(arena, raw[0..sz]);
    }

    pub fn writeClipboardImage(w: *Window, img: api.ClipboardImage) bool {
        const has_rgba = img.width > 0 and img.height > 0 and
            img.rgba.len >= @as(usize, img.width) * @as(usize, img.height) * 4;
        if (img.png.len == 0 and !has_rgba) return false;
        if (u32x.OpenClipboard(w.hwnd) == 0) return false;
        defer _ = u32x.CloseClipboard();
        _ = u32x.EmptyClipboard();
        var wrote = false;
        if (img.png.len > 0) {
            const png_fmt = u32x.RegisterClipboardFormatW(png_format_name);
            if (png_fmt != 0) {
                if (k32.GlobalAlloc(2, img.png.len)) |mem| {
                    if (k32.GlobalLock(mem)) |ptr| {
                        const dst: [*]u8 = @ptrCast(ptr);
                        @memcpy(dst[0..img.png.len], img.png);
                        _ = k32.GlobalUnlock(mem);
                        if (u32x.SetClipboardData(png_fmt, mem) != null) {
                            wrote = true;
                        } else _ = k32.GlobalFree(mem);
                    } else _ = k32.GlobalFree(mem);
                }
            }
        }
        if (has_rgba) {
            if (buildDib(img.rgba, img.width, img.height)) |mem| {
                if (u32x.SetClipboardData(cf_dib, mem) != null) {
                    wrote = true;
                } else _ = k32.GlobalFree(mem);
            }
        }
        return wrote;
    }

    fn scale(w: *const Window) f32 {
        return @as(f32, @floatFromInt(w.dpi)) / 96.0;
    }

    fn emit(w: *Window, event: api.Event) void {
        w.sink.event(w.sink.context, event);
    }

    fn style(w: *const Window) u32 {
        if (w.panel or w.fullscreen) return ws_popup;
        var s: u32 = if (w.decorations)
            ws_caption | ws_sysmenu | ws_minimizebox
        else
            ws_popup | ws_sysmenu | ws_minimizebox;
        if (w.resizable) s |= ws_thickframe | ws_maximizebox;
        return s;
    }

    fn extendedStyle(w: *const Window) u32 {
        return if (w.panel) 0x88 else 0x40000;
    }

    fn placeClient(w: *Window, width: u32, height: u32) void {
        const factor = w.scale();
        var area: Box = .{
            .right = @intFromFloat(@ceil(@as(f32, @floatFromInt(width)) * factor)),
            .bottom = @intFromFloat(@ceil(@as(f32, @floatFromInt(height)) * factor)),
        };
        if (w.decorations and !w.panel and !w.fullscreen) {
            _ = u32x.AdjustWindowRectExForDpi(&area, w.style(), 0, w.extendedStyle(), w.dpi);
        }
        const flags = swp_nomove | swp_nozorder | swp_noactivate;
        _ = u32x.SetWindowPos(
            w.hwnd,
            null,
            0,
            0,
            area.right - area.left,
            area.bottom - area.top,
            flags,
        );
    }

    fn placeNear(w: *Window, at: [2]i32) void {
        var monitor: Monitor = .{};
        const nearest = u32x.MonitorFromPoint(.{ .x = at[0], .y = at[1] }, 2);
        if (u32x.GetMonitorInfoW(nearest, &monitor) == 0) return;
        var area: Box = .{};
        if (u32x.GetWindowRect(w.hwnd, &area) == 0) return;
        const width = area.right - area.left;
        const height = area.bottom - area.top;
        const work = monitor.work;
        const x = @max(work.left, @min(at[0] - @divTrunc(width, 2), work.right - width));
        const y = @max(work.top, @min(at[1] - height, work.bottom - height));
        const keep = swp_nosize | swp_nozorder | swp_noactivate;
        _ = u32x.SetWindowPos(w.hwnd, null, x, y, 0, 0, keep);
    }

    fn readClient(w: *Window) void {
        var area: Box = .{};
        if (u32x.GetClientRect(w.hwnd, &area) == 0 or area.right < 1 or area.bottom < 1) return;
        w.pixels = .{ @intCast(area.right), @intCast(area.bottom) };
        const factor = w.scale();
        for (&w.logical, w.pixels) |*out, px| {
            const v: u32 = @intFromFloat(@round(@as(f32, @floatFromInt(px)) / factor));
            out.* = @max(1, v);
        }
    }

    fn nonClient(w: *Window, part: usize) void {
        if (w.panel or w.fullscreen) return;
        _ = u32x.ReleaseCapture();
        _ = u32x.SendMessageW(w.hwnd, wm_nclbuttondown, part, 0);
        w.emit(.leave);
    }

    fn defer_(w: *Window, due: Due) void {
        w.due = @bitCast(@as(u2, @bitCast(w.due)) | @as(u2, @bitCast(due)));
        w.events.arm(w.soon.?, 0);
    }

    fn deferred(w: *Window) void {
        const due = w.due;
        w.due = .{};
        if (due.resize) w.emit(.{ .resize = w.size() });
        if (due.paste) {
            const text = w.clipboardText();
            defer if (text) |t| w.gpa.free(t);
            w.emit(.{ .paste = text orelse "" });
        }
    }

    fn clipboardText(w: *Window) ?[]u8 {
        if (u32x.IsClipboardFormatAvailable(13) == 0 or
            u32x.OpenClipboard(w.hwnd) == 0) return null;
        defer _ = u32x.CloseClipboard();
        const memory = u32x.GetClipboardData(13) orelse return null;
        const locked = k32.GlobalLock(memory) orelse return null;
        const wide: [*:0]const u16 = @ptrCast(@alignCast(locked));
        defer _ = k32.GlobalUnlock(memory);
        return std.unicode.utf16LeToUtf8Alloc(w.gpa, std.mem.span(wide)) catch null;
    }

    fn frameSource(w: *Window, readiness: loop.Readiness) void {
        _ = readiness;
        w.frameReady();
    }

    fn frameReady(w: *Window) void {
        w.frame_wanted = false;
        w.draw_now = false;
        w.events.setInterest(&w.watcher, .none);
        if (w.tick) |t| w.events.disarm(t);
        if (!w.shown) {
            _ = u32x.ShowWindow(w.hwnd, if (w.panel) 4 else 5);
            w.shown = true;
        }
        w.emit(.{ .frame = w.events.now() });
    }

    fn modifiers(w: *const Window) api.Modifiers {
        _ = w;
        return .{
            .shift = u32x.GetKeyState(0x10) < 0,
            .ctrl = u32x.GetKeyState(0x11) < 0,
            .alt = u32x.GetKeyState(0x12) < 0,
            .super = u32x.GetKeyState(0x5b) < 0 or u32x.GetKeyState(0x5c) < 0,
        };
    }

    fn pointer(w: *Window, lparam: isize, which: u32) api.Pointer {
        const factor = w.scale();
        w.x = @as(f32, @floatFromInt(@as(i16, @truncate(lparam)))) / factor;
        w.y = @as(f32, @floatFromInt(@as(i16, @truncate(lparam >> 16)))) / factor;
        return .{ .x = w.x, .y = w.y, .button = which, .modifiers = w.modifiers() };
    }

    fn click(w: *Window, id: u32, lparam: isize) void {
        const down = id == wm_lbuttondown or id == wm_rbuttondown or id == wm_mbuttondown;
        const which: u32 = switch (id) {
            wm_lbuttondown, wm_lbuttonup => 1,
            wm_mbuttondown, wm_mbuttonup => 2,
            else => 3,
        };
        const event = w.pointer(lparam, which);
        if (down) {
            _ = u32x.SetCapture(w.hwnd);
            w.emit(.{ .press = event });
        } else {
            _ = u32x.ReleaseCapture();
            w.emit(.{ .release = event });
        }
    }

    fn wheel(w: *Window, id: u32, wparam: usize) void {
        const delta: i16 = @bitCast(@as(u16, @truncate(wparam >> 16)));
        const steps = @as(f32, @floatFromInt(delta)) / 120.0;
        const horizontal = id == wm_mousehwheel;
        w.emit(.{ .scroll = .{
            .x = w.x,
            .y = w.y,
            .dx = if (horizontal) steps * wheel_step else 0,
            .dy = if (horizontal) 0 else -steps * wheel_step,
            .lines = if (horizontal) .{ steps, 0 } else .{ 0, -steps },
            .wheel = true,
            .modifiers = w.modifiers(),
        } });
    }

    fn key(w: *Window, down: bool, virtual: u32, lparam: isize) void {
        const scan: u32 = @intCast((lparam >> 16) & 0xff);
        const extended = (lparam >> 24) & 1 == 1;
        const mods = w.modifiers();
        w.emit(.{ .key = .{
            .sym = keySymbol(virtual, scan, extended, mods.shift, mods.ctrl or mods.alt),
            .code = keyCode(scan, extended),
            .text = "",
            .down = down,
            .repeated = down and (lparam >> 30) & 1 == 1,
            .modifiers = mods,
        } });
    }

    fn character(w: *Window, unit: u32) void {
        var point = unit;
        if (unit >= 0xd800 and unit < 0xdc00) {
            w.surrogate = unit;
            return;
        }
        if (unit >= 0xdc00 and unit < 0xe000) {
            if (w.surrogate == 0) return;
            point = 0x10000 + ((w.surrogate - 0xd800) << 10) + (unit - 0xdc00);
        }
        w.surrogate = 0;
        if (point < 32 or point == 127) return;
        var buffer: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(@intCast(point), &buffer) catch return;
        w.emit(.{ .text = buffer[0..length] });
    }

    fn dropped(w: *Window, handle: H) void {
        defer u32x.DragFinish(handle);
        const count = u32x.DragQueryFileW(handle, 0xffffffff, null, 0);
        if (count == 0) return;
        const names = w.gpa.alloc([]const u8, count) catch return;
        var filled: usize = 0;
        defer {
            for (names[0..filled]) |name| w.gpa.free(name);
            w.gpa.free(names);
        }
        var wide: [32768]u16 = undefined;
        for (0..count) |index| {
            const length = u32x.DragQueryFileW(handle, @intCast(index), &wide, wide.len);
            if (length == 0) continue;
            names[filled] = std.unicode.utf16LeToUtf8Alloc(w.gpa, wide[0..length]) catch continue;
            filled += 1;
        }
        if (filled > 0) w.emit(.{ .files = names[0..filled] });
    }

    fn dispatch(w: *Window, hwnd: H, id: u32, wparam: usize, lparam: isize) ?isize {
        switch (id) {
            wm_close => w.emit(.close),
            wm_erasebkgnd => return 1,
            wm_settingchange => {
                const next = appearance_mod.detect();
                if (!std.meta.eql(next, w.current_appearance)) {
                    w.current_appearance = next;
                    w.emit(.{ .appearance = next });
                }
                return null;
            },
            wm_setcursor => {
                const hit: u16 = @truncate(@as(usize, @bitCast(lparam)));
                if (hit != 1) return null;
                const h = w.cursor_handle orelse u32x.LoadCursorW(null, cursorId(w.cursor_shape));
                _ = u32x.SetCursor(h);
                return 1;
            },
            wm_getminmaxinfo => {
                if (w.min_width == 0 and w.min_height == 0) return null;
                const info: *MinMaxInfo = @ptrFromInt(@as(usize, @bitCast(lparam)));
                const factor = w.scale();
                var area: Box = .{
                    .right = @intFromFloat(@ceil(@as(f32, @floatFromInt(w.min_width)) * factor)),
                    .bottom = @intFromFloat(@ceil(@as(f32, @floatFromInt(w.min_height)) * factor)),
                };
                if (w.decorations and !w.panel and !w.fullscreen) {
                    const st = w.style();
                    const ex = w.extendedStyle();
                    _ = u32x.AdjustWindowRectExForDpi(&area, st, 0, ex, w.dpi);
                }
                if (w.min_width > 0) info.min_track_size.x = area.right - area.left;
                if (w.min_height > 0) info.min_track_size.y = area.bottom - area.top;
            },
            wm_size => {
                w.minimized = wparam == 1;
                if (!w.minimized) {
                    w.readClient();
                    w.emit(.{ .resize = w.size() });
                }
            },
            wm_dpichanged => {
                const dpi: u16 = @truncate(wparam >> 16);
                w.dpi = if (dpi == 0) 96 else dpi;
                const area: *const Box = @ptrFromInt(@as(usize, @bitCast(lparam)));
                const flags = swp_nozorder | swp_noactivate;
                _ = u32x.SetWindowPos(
                    hwnd,
                    null,
                    area.left,
                    area.top,
                    area.right - area.left,
                    area.bottom - area.top,
                    flags,
                );
                w.readClient();
                w.emit(.{ .resize = w.size() });
            },
            wm_nccalcsize => {
                if (wparam == 0 or w.decorations or w.panel or w.fullscreen) return null;
                if (u32x.IsZoomed(hwnd) != 0) {
                    const pad = u32x.GetSystemMetricsForDpi(92, w.dpi);
                    const edge_x = u32x.GetSystemMetricsForDpi(32, w.dpi) + pad;
                    const edge_y = u32x.GetSystemMetricsForDpi(33, w.dpi) + pad;
                    const area: *Box = @ptrFromInt(@as(usize, @bitCast(lparam)));
                    area.left += edge_x;
                    area.right -= edge_x;
                    area.top += edge_y;
                    area.bottom -= edge_y;
                }
            },
            wm_nchittest => {
                if (w.decorations or w.panel) return null;
                const mx: i16 = @truncate(lparam);
                const my: i16 = @truncate(lparam >> 16);
                if (!w.fullscreen and w.maximize_rect != null and !w.maximize_modal_disabled) {
                    var pt: Point = .{ .x = mx, .y = my };
                    if (u32x.ScreenToClient(hwnd, &pt) != 0) {
                        const factor = w.scale();
                        const lx = @as(f32, @floatFromInt(pt.x)) / factor;
                        const ly = @as(f32, @floatFromInt(pt.y)) / factor;
                        if (hitMaximize(w.maximize_rect, w.maximize_modal_disabled, lx, ly)) {
                            return 9;
                        }
                    }
                }
                if (!w.resizable or w.fullscreen or u32x.IsZoomed(hwnd) != 0) return 1;
                var area: Box = .{};
                _ = u32x.GetWindowRect(hwnd, &area);
                const border = u32x.GetSystemMetricsForDpi(32, w.dpi) +
                    u32x.GetSystemMetricsForDpi(92, w.dpi);
                return edgePart(area, mx, my, border);
            },
            wm_nclbuttondown => if (wparam == 9) return 0 else return null,
            wm_nclbuttonup => {
                if (wparam != 9) return null;
                w.toggleMaximize();
            },
            wm_setfocus => {
                w.focused_once = true;
                w.emit(.{ .focus = true });
            },
            wm_killfocus => {
                w.surrogate = 0;
                w.emit(.{ .focus = false });
                w.emit(.leave);
                if ((w.close_on_blur or w.panel) and w.focused_once and w.shown) w.emit(.close);
            },
            wm_dropfiles => w.dropped(@ptrFromInt(wparam)),
            wm_mousemove => {
                if (!w.tracking) {
                    var request: Track = .{ .flags = 2, .hwnd = hwnd };
                    w.tracking = u32x.TrackMouseEvent(&request) != 0;
                }
                w.emit(.{ .motion = w.pointer(lparam, 0) });
            },
            wm_mouseleave => {
                w.tracking = false;
                w.emit(.leave);
            },
            wm_lbuttondown,
            wm_rbuttondown,
            wm_mbuttondown,
            wm_lbuttonup,
            wm_rbuttonup,
            wm_mbuttonup,
            => w.click(id, lparam),
            wm_mousewheel, wm_mousehwheel => w.wheel(id, wparam),
            wm_keydown, wm_syskeydown, wm_keyup, wm_syskeyup => {
                w.key(id == wm_keydown or id == wm_syskeydown, @intCast(wparam), lparam);
                const system = id == wm_syskeydown or id == wm_syskeyup;
                return if (!system or wparam == 0x12 or wparam == 0x79) 0 else null;
            },
            wm_char => w.character(@intCast(wparam)),
            else => return null,
        }
        return 0;
    }

    fn proc(hwnd: H, id: u32, wparam: usize, lparam: isize) callconv(.winapi) isize {
        const stored: usize = @bitCast(u32x.GetWindowLongPtrW(hwnd, gwlp_userdata));
        if (stored != 0) {
            const w: *Window = @ptrFromInt(stored);
            if (w.dispatch(hwnd, id, wparam, lparam)) |result| return result;
        }
        return u32x.DefWindowProcW(hwnd, id, wparam, lparam);
    }
};

pub fn edgePart(area: Box, x: i32, y: i32, border: i32) isize {
    const top = y < area.top + border;
    const bottom = y >= area.bottom - border;
    const side: isize = if (x < area.left + border) 0 else if (x >= area.right - border) 1 else 2;
    if (top) return if (side == 2) 12 else 13 + side;
    if (bottom) return if (side == 2) 15 else 16 + side;
    return if (side == 2) 1 else 10 + side;
}

pub fn hitMaximize(rect: ?[4]f32, modal_disabled: bool, x: f32, y: f32) bool {
    if (modal_disabled) return false;
    const r = rect orelse return false;
    return r[2] > 0 and r[3] > 0 and
        x >= r[0] and y >= r[1] and x < r[0] + r[2] and y < r[1] + r[3];
}

fn cursorId(shape: api.CursorShape) usize {
    return switch (shape) {
        .default => 32512,
        .pointer, .grab => 32649,
        .text => 32513,
        .grabbing => 32646,
        .ew_resize => 32644,
        .ns_resize => 32645,
        .nwse_resize => 32642,
        .nesw_resize => 32643,
        .not_allowed => 32648,
    };
}

fn decodeDib(arena: Allocator, bytes: []const u8) ?api.ClipboardImage {
    if (bytes.len < @sizeOf(BitmapInfoHeader)) return null;
    const hdr = std.mem.bytesToValue(BitmapInfoHeader, bytes[0..@sizeOf(BitmapInfoHeader)]);
    if (hdr.size < @sizeOf(BitmapInfoHeader) or hdr.width <= 0 or hdr.height == 0) return null;
    if (hdr.bit_count != 24 and hdr.bit_count != 32) return null;
    if (hdr.compression != 0 and hdr.compression != 3) return null;
    const top_down = hdr.height < 0;
    const width: u32 = @intCast(hdr.width);
    const height: u32 = @abs(hdr.height);
    if (width > 16384 or height > 16384) return null;
    var offset: usize = hdr.size;
    if (hdr.compression == 3 and hdr.size == 40) offset += 12;
    const bpp: usize = hdr.bit_count / 8;
    const stride: usize = (@as(usize, width) * bpp + 3) & ~@as(usize, 3);
    const needed = offset + stride * @as(usize, height);
    if (needed > bytes.len) return null;
    const rgba = arena.alloc(u8, @as(usize, width) * @as(usize, height) * 4) catch return null;
    for (0..height) |row| {
        const src_row = if (top_down) row else (height - 1 - row);
        const src_base = offset + src_row * stride;
        const dst_base = row * @as(usize, width) * 4;
        for (0..width) |col| {
            const s = src_base + col * bpp;
            const d = dst_base + col * 4;
            const a: u8 = if (bpp == 4) bytes[s + 3] else 255;
            rgba[d..][0..4].* = .{ bytes[s + 2], bytes[s + 1], bytes[s], a };
        }
    }
    return .{ .rgba = rgba, .width = width, .height = height };
}

fn buildDib(rgba: []const u8, width: u32, height: u32) ?H {
    const px_count = @as(usize, width) * @as(usize, height);
    const pixel_bytes = px_count * 4;
    const total = @sizeOf(BitmapInfoHeader) + pixel_bytes;
    const mem = k32.GlobalAlloc(2, total) orelse return null;
    const ptr = k32.GlobalLock(mem) orelse {
        _ = k32.GlobalFree(mem);
        return null;
    };
    const dst: [*]u8 = @ptrCast(ptr);
    const hdr: BitmapInfoHeader = .{
        .width = @intCast(width),
        .height = -@as(i32, @intCast(height)),
        .bit_count = 32,
        .size_image = @intCast(pixel_bytes),
    };
    @memcpy(dst[0..@sizeOf(BitmapInfoHeader)], std.mem.asBytes(&hdr));
    const pixels = dst[@sizeOf(BitmapInfoHeader)..total];
    for (0..px_count) |i| {
        const at = i * 4;
        pixels[at..][0..4].* = .{ rgba[at + 2], rgba[at + 1], rgba[at], rgba[at + 3] };
    }
    _ = k32.GlobalUnlock(mem);
    return mem;
}

fn keyCode(scan: u32, extended: bool) u32 {
    if (!extended) return scan;
    return switch (scan) {
        0x1c => 96,
        0x1d => 97,
        0x35 => 98,
        0x37 => 99,
        0x38 => 100,
        0x47...0x49 => scan + 55,
        0x4b => 105,
        0x4d => 106,
        0x4f...0x53 => scan + 28,
        0x5b...0x5d => scan + 34,
        else => scan,
    };
}

fn keySymbol(virtual: u32, scan: u32, extended: bool, shift: bool, command: bool) u32 {
    const named: u32 = switch (virtual) {
        0x08 => 0xff08,
        0x09 => if (shift) 0xfe20 else 0xff09,
        0x0d => if (extended) 0xff8d else 0xff0d,
        0x13 => 0xff13,
        0x14 => 0xffe5,
        0x1b => 0xff1b,
        0x20 => 0x20,
        0x21 => 0xff55,
        0x22 => 0xff56,
        0x23 => 0xff57,
        0x24 => 0xff50,
        0x25 => 0xff51,
        0x26 => 0xff52,
        0x27 => 0xff53,
        0x28 => 0xff54,
        0x2c => 0xff61,
        0x2d => 0xff63,
        0x2e => 0xffff,
        0x5b => 0xffeb,
        0x5c => 0xffec,
        0x5d => 0xff67,
        0x6a => 0xffaa,
        0x6b => 0xffab,
        0x6d => 0xffad,
        0x6e => 0xffae,
        0x6f => 0xffaf,
        0x90 => 0xff7f,
        0x91 => 0xff14,
        0x10, 0xa0 => 0xffe1,
        0xa1 => 0xffe2,
        0x11, 0xa2 => if (extended) 0xffe4 else 0xffe3,
        0xa3 => 0xffe4,
        0x12, 0xa4 => if (extended) 0xffea else 0xffe9,
        0xa5 => 0xffea,
        0xad => 0x1008ff12,
        0xae => 0x1008ff11,
        0xaf => 0x1008ff13,
        0xb0 => 0x1008ff17,
        0xb1 => 0x1008ff16,
        0xb2 => 0x1008ff15,
        0xb3 => 0x1008ff14,
        else => 0,
    };
    if (named != 0) return named;
    if (virtual >= 0x70 and virtual <= 0x87) return 0xffbe + (virtual - 0x70);
    if (virtual >= 0x60 and virtual <= 0x69) return 0xffb0 + (virtual - 0x60);
    var point: u32 = 0;
    if (!command) {
        var state: [256]u8 = undefined;
        var units: [4]u16 = undefined;
        if (u32x.GetKeyboardState(&state) != 0 and
            u32x.ToUnicode(virtual, scan, &state, &units, 4, 4) == 1) point = units[0];
    }
    if (point < 32 or point == 127) {
        point = u32x.MapVirtualKeyW(virtual, 2) & 0x7fff;
        if (point >= 0x41 and point <= 0x5a and !shift) point += 32;
    }
    if (point < 32 or point == 127) return 0;
    return if (point < 0x100) point else 0x01000000 | point;
}
