// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const loop = @import("loop");
const objc = @import("objc");
const api = @import("window.zig");
const appearance_mod = @import("appearance.zig");
const ime = @import("macos_ime.zig");

const Id = objc.Id;
const Sel = objc.Sel;
const Point = objc.Point;
const Rect = objc.Rect;
const nothing = objc.nothing;
const send = objc.send;
const classOf = objc.classOf;
const string = objc.string;
const utf8 = objc.utf8;

const Shared = struct {
    rt: *const objc.Runtime,
    app: *objc.App,
    offset: usize,
    view_offset: usize,
    down: Id = null,
};

var shared: ?Shared = null;

fn load() error{Unavailable}!*Shared {
    if (shared) |*s| return s;
    const rt = try objc.load();
    const offset = try objc.subclass("NSWindow", "ZuiWindow", .{
        .{ "canBecomeKeyWindow", &yes, "c@:" },
        .{ "canBecomeMainWindow", &yes, "c@:" },
        .{ "windowShouldClose:", &shouldClose, "c@:@" },
        .{ "windowDidResize:", &resized, "v@:@" },
        .{ "windowDidChangeBackingProperties:", &resized, "v@:@" },
        .{ "windowDidBecomeKey:", &becameKey, "v@:@" },
        .{ "windowDidResignKey:", &resignedKey, "v@:@" },
    });
    const view_offset = try objc.subclass("NSView", "ZuiRenderView", ime.methods);
    ime.attachProtocols("ZuiRenderView");
    const app = try objc.application();
    app.route = route;
    shared = .{ .rt = rt, .app = app, .offset = offset, .view_offset = view_offset };
    return &shared.?;
}

fn owner(object: Id) ?*Window {
    const s = &(shared orelse return null);
    if (send(u8, object, "isKindOfClass:", .{classOf("ZuiWindow")}) == 0) return null;
    return objc.slot(Window, object, s.offset).*;
}

pub fn viewOwner(object: Id) ?*Window {
    const s = &(shared orelse return null);
    if (object == null) return null;
    if (send(u8, object, "isKindOfClass:", .{classOf("ZuiRenderView")}) == 0) return null;
    return objc.slot(Window, object, s.view_offset).*;
}

fn yes(_: Id, _: Sel) callconv(.c) u8 {
    return 1;
}

fn shouldClose(self: Id, _: Sel, _: Id) callconv(.c) u8 {
    if (owner(self)) |w| w.emit(.close);
    return 0;
}

fn resized(self: Id, _: Sel, _: Id) callconv(.c) void {
    const w = owner(self) orelse return;
    w.readSize();
    w.positionTrafficLights();
    w.emit(.{ .resize = w.size() });
}

fn becameKey(self: Id, _: Sel, _: Id) callconv(.c) void {
    if (owner(self)) |w| w.emit(.{ .focus = true });
}

fn resignedKey(self: Id, _: Sel, _: Id) callconv(.c) void {
    const w = owner(self) orelse return;
    w.emit(.{ .focus = false });
    if (w.close_on_blur) w.emit(.close);
}

fn route(event: Id, kind: usize) bool {
    const s = &(shared orelse return false);
    if (event == null) {
        s.down = null;
        return false;
    }
    const w = owner(send(Id, event, "window", .{})) orelse return false;
    w.dispatch(event, kind);
    return kind == 10 or kind == 11;
}

fn style(options: anytype, full_size: bool) usize {
    if (options.panel) return 0;
    const sizing: usize = if (options.resizable) 8 else 0;
    const frame: usize = if (options.decorations or full_size) 7 else 4;
    const full: usize = if (full_size) (@as(usize, 1) << 15) else 0;
    return sizing | frame | full;
}

pub const Window = struct {
    gpa: std.mem.Allocator,
    events: loop.EventLoop,
    sink: api.Sink,
    shared: *Shared,
    window: Id,
    render_view: Id = null,
    effect: Id = null,
    layer: Id,
    timer: ?loop.Timer = null,
    panel: bool,
    close_on_blur: bool,
    fullscreen: bool = false,
    blur_asked: bool = false,
    blur_offered: bool = false,
    frame_wanted: bool = false,
    draw_now: bool = false,
    shown: bool = false,
    logical: [2]u32 = .{ 1, 1 },
    factor: f32 = 1,
    x: f32 = 0,
    y: f32 = 0,
    text_input: ?api.TextInput = null,
    traffic_lights: api.TrafficLights = .{},
    min_size: [2]u32 = .{ 0, 0 },
    cursor_shape: api.CursorShape = .default,
    current_appearance: api.Appearance = .{},
    ime: ime.State = .{},

    pub fn open(
        gpa: std.mem.Allocator,
        events: loop.EventLoop,
        options: api.Options,
        sink: api.Sink,
    ) api.Error!*Window {
        const s = try load();
        const pool = s.rt.objc_autoreleasePoolPush();
        defer s.rt.objc_autoreleasePoolPop(pool);
        const w = try gpa.create(Window);
        errdefer gpa.destroy(w);
        const at: Point = .{ .x = @floatFromInt(options.at[0]), .y = @floatFromInt(options.at[1]) };
        const content: Rect = .{ .origin = at, .size = .{
            .x = @floatFromInt(@max(options.width, 1)),
            .y = @floatFromInt(@max(options.height, 1)),
        } };
        const made = send(Id, classOf("ZuiWindow"), "alloc", .{});
        const init = "initWithContentRect:styleMask:backing:defer:";
        const buffered: usize = 2;
        const full_size = !options.panel and options.traffic_lights.full_size_content_view;
        const mask = style(options, full_size);
        const window = send(Id, made, init, .{ content, mask, buffered, @as(u8, 0) });
        if (window == null) return error.Unavailable;
        w.* = .{
            .gpa = gpa,
            .events = events,
            .sink = sink,
            .shared = s,
            .window = window,
            .layer = send(Id, classOf("CAMetalLayer"), "layer", .{}),
            .panel = options.panel,
            .close_on_blur = options.close_on_blur,
            .traffic_lights = options.traffic_lights,
            .min_size = .{ options.min_width, options.min_height },
        };
        objc.slot(Window, window, s.offset).* = w;
        errdefer w.release();
        if (w.layer == null) return error.Unavailable;
        w.timer = events.addTimer(.init(w, frameReady)) catch return error.Unavailable;
        send(void, window, "setReleasedWhenClosed:", .{@as(u8, 0)});
        send(void, window, "setDelegate:", .{window});
        send(void, window, "setAcceptsMouseMovedEvents:", .{@as(u8, 1)});
        const title = string(options.title);
        defer send(void, title, "release", .{});
        send(void, window, "setTitle:", .{title});
        if (options.panel) send(void, window, "setLevel:", .{@as(isize, 3)});
        if (full_size) {
            send(void, window, "setTitlebarAppearsTransparent:", .{@as(u8, 1)});
            send(void, window, "setTitleVisibility:", .{@as(isize, 1)});
        }
        send(void, window, "setOpaque:", .{@as(u8, 0)});
        const clear = send(Id, classOf("NSColor"), "clearColor", .{});
        send(void, window, "setBackgroundColor:", .{clear});
        send(void, w.layer, "setOpaque:", .{@as(u8, 0)});
        const root = send(Id, window, "contentView", .{});
        const bounds = objc.rect(root, "bounds");
        const rv_alloc = send(Id, classOf("ZuiRenderView"), "alloc", .{});
        const rv = send(Id, rv_alloc, "initWithFrame:", .{bounds});
        if (rv == null) return error.Unavailable;
        w.render_view = rv;
        objc.slot(Window, rv, s.view_offset).* = w;
        send(void, rv, "setAutoresizingMask:", .{@as(usize, 18)});
        send(void, rv, "setWantsLayer:", .{@as(u8, 1)});
        send(void, rv, "setLayer:", .{w.layer});
        ime.registerDragTypes(rv);
        send(void, root, "addSubview:", .{rv});
        _ = send(u8, window, "makeFirstResponder:", .{rv});
        const area = send(Id, classOf("NSTrackingArea"), "alloc", .{});
        const track = "initWithRect:options:owner:userInfo:";
        const tracking = send(Id, area, track, .{ Rect{}, @as(usize, 0x285), rv, nothing });
        send(void, rv, "addTrackingArea:", .{tracking});
        send(void, tracking, "release", .{});
        if (options.min_width > 0 or options.min_height > 0) {
            w.setMinSize(options.min_width, options.min_height);
        }
        w.current_appearance = appearance_mod.detect();
        w.positionTrafficLights();
        w.fullscreen = options.fullscreen;
        w.readSize();
        if (options.panel) w.placeNear(at);
        _ = objc.join(events, !options.panel) catch return error.Unavailable;
        w.requestFrame(0);
        return w;
    }

    fn release(w: *Window) void {
        if (w.timer) |t| w.events.removeTimer(t);
        if (w.effect) |e| {
            send(void, e, "removeFromSuperview", .{});
            send(void, e, "release", .{});
            w.effect = null;
        }
        w.ime.deinit(w.gpa);
        if (w.render_view) |rv| {
            objc.slot(Window, rv, w.shared.view_offset).* = null;
            send(void, rv, "removeFromSuperview", .{});
            send(void, rv, "release", .{});
            w.render_view = null;
        }
        objc.slot(Window, w.window, w.shared.offset).* = null;
        send(void, w.window, "setDelegate:", .{nothing});
        send(void, w.window, "close", .{});
        send(void, w.window, "release", .{});
    }

    fn placeNear(w: *Window, at: Point) void {
        const fallback = send(Id, classOf("NSScreen"), "mainScreen", .{});
        const area = objc.rect(send(Id, w.window, "screen", .{}) orelse fallback, "visibleFrame");
        const extent = objc.rect(w.window, "frame").size;
        const right = area.origin.x + area.size.x - extent.x;
        const top = area.origin.y + area.size.y;
        const corner: Point = .{
            .x = @max(area.origin.x, @min(at.x - extent.x / 2, right)),
            .y = @max(area.origin.y + extent.y, @min(at.y, top)),
        };
        send(void, w.window, "setFrameTopLeftPoint:", .{corner});
    }

    pub fn close(w: *Window) void {
        w.release();
        objc.leave(w.shared.app, w.events, !w.panel);
        w.gpa.destroy(w);
    }

    pub fn size(w: *const Window) api.Size {
        return .{ .width = w.logical[0], .height = w.logical[1], .scale = w.factor };
    }

    pub fn surface(w: *Window) api.Surface {
        return .{ .connection = w.window.?, .window = w.layer.? };
    }

    pub fn requestFrame(w: *Window, delay_ms: u64) void {
        if (w.frame_wanted and delay_ms > 0 and !w.draw_now) return;
        w.frame_wanted = true;
        w.events.arm(w.timer.?, if (w.draw_now) 0 else delay_ms);
    }

    pub fn presented(_: *Window, _: bool) void {}

    pub fn setPresentation(w: *Window, presentation: api.Presentation) void {
        if (w.panel) return;
        const full_size = w.traffic_lights.full_size_content_view;
        send(void, w.window, "setStyleMask:", .{style(.{
            .panel = false,
            .resizable = presentation.resizable,
            .decorations = presentation.decorations,
        }, full_size)});
        const toggle = presentation.fullscreen != w.fullscreen and w.shown;
        if (toggle) send(void, w.window, "toggleFullScreen:", .{nothing});
        w.fullscreen = presentation.fullscreen;
        w.readSize();
        w.positionTrafficLights();
        w.emit(.{ .resize = w.size() });
    }

    pub fn blurBehind(w: *Window, on: bool) bool {
        if (w.blur_asked == on) return w.blur_offered;
        w.blur_asked = on;
        w.blur_offered = false;
        if (!on) {
            if (w.effect) |e| send(void, e, "setHidden:", .{@as(u8, 1)});
            return false;
        }
        const root = send(Id, w.window, "contentView", .{});
        if (w.effect == null) {
            const cls = classOf("NSVisualEffectView") orelse return false;
            const bounds = objc.rect(root, "bounds");
            const made = send(Id, send(Id, cls, "alloc", .{}), "initWithFrame:", .{bounds});
            if (made == null) return false;
            send(void, made, "setAutoresizingMask:", .{@as(usize, 18)});
            send(void, made, "setBlendingMode:", .{@as(isize, 0)});
            send(void, made, "setMaterial:", .{@as(isize, 21)});
            send(void, made, "setState:", .{@as(isize, 1)});
            const add = "addSubview:positioned:relativeTo:";
            send(void, root, add, .{ made, @as(isize, -1), w.render_view });
            w.effect = made;
        }
        send(void, w.effect, "setHidden:", .{@as(u8, 0)});
        w.blur_offered = true;
        return true;
    }

    pub fn resize(w: *Window, width: u32, height: u32) void {
        const wanted: Point = .{ .x = @floatFromInt(width), .y = @floatFromInt(height) };
        send(void, w.window, "setContentSize:", .{wanted});
    }

    pub fn minimize(w: *Window) void {
        if (!w.panel) send(void, w.window, "miniaturize:", .{nothing});
    }

    pub fn hide(w: *Window) void {
        send(void, w.window, "orderOut:", .{nothing});
    }

    pub fn show(w: *Window) void {
        send(void, w.window, "makeKeyAndOrderFront:", .{nothing});
    }

    pub fn toggleMaximize(w: *Window) void {
        if (!w.panel) send(void, w.window, "zoom:", .{nothing});
    }

    pub fn startMove(w: *Window) void {
        const down = w.shared.down orelse return;
        send(void, w.window, "performWindowDragWithEvent:", .{down});
    }

    pub fn activate(w: *Window, _: ?[]const u8) void {
        send(void, w.shared.app.app, "activateIgnoringOtherApps:", .{@as(u8, 1)});
        w.show();
    }

    pub fn requestPaste(w: *Window) void {
        const pool = w.shared.rt.objc_autoreleasePoolPush();
        defer w.shared.rt.objc_autoreleasePoolPop(pool);
        const board = send(Id, classOf("NSPasteboard"), "generalPasteboard", .{});
        const kind = string("public.utf8-plain-text");
        defer send(void, kind, "release", .{});
        w.emit(.{ .paste = utf8(send(Id, board, "stringForType:", .{kind})) });
    }

    pub fn setClipboard(w: *Window, text: []const u8) void {
        const pool = w.shared.rt.objc_autoreleasePoolPush();
        defer w.shared.rt.objc_autoreleasePoolPop(pool);
        const board = send(Id, classOf("NSPasteboard"), "generalPasteboard", .{});
        const kind = string("public.utf8-plain-text");
        defer send(void, kind, "release", .{});
        const value = string(text);
        defer send(void, value, "release", .{});
        _ = send(isize, board, "clearContents", .{});
        _ = send(u8, board, "setString:forType:", .{ value, kind });
    }

    pub fn setTextInput(w: *Window, state: ?api.TextInput) void {
        if (state == null and w.text_input != null) ime.discard(w);
        w.text_input = state;
        if (state != null) {
            if (w.render_view) |rv| _ = send(u8, w.window, "makeFirstResponder:", .{rv});
        }
    }

    pub fn setCursor(w: *Window, shape: api.CursorShape) void {
        w.cursor_shape = shape;
        w.applyCursor();
    }

    pub fn applyCursor(w: *Window) void {
        const cls = classOf("NSCursor") orelse return;
        const sel: [*:0]const u8 = switch (w.cursor_shape) {
            .default => "arrowCursor",
            .pointer => "pointingHandCursor",
            .text => "IBeamCursor",
            .grab => "openHandCursor",
            .grabbing => "closedHandCursor",
            .ew_resize => "resizeLeftRightCursor",
            .ns_resize => "resizeUpDownCursor",
            .nwse_resize, .nesw_resize => "arrowCursor",
            .not_allowed => "operationNotAllowedCursor",
        };
        const cur = send(Id, cls, sel, .{}) orelse return;
        send(void, cur, "set", .{});
    }

    pub fn setMinSize(w: *Window, width: u32, height: u32) void {
        w.min_size = .{ width, height };
        const min_pt: Point = .{ .x = @floatFromInt(width), .y = @floatFromInt(height) };
        send(void, w.window, "setContentMinSize:", .{min_pt});
    }

    pub fn setMaximizeRect(_: *Window, _: ?[4]f32, _: bool) void {}

    pub fn appearance(w: *const Window) api.Appearance {
        return w.current_appearance;
    }

    pub fn refreshAppearance(w: *Window) void {
        const next = appearance_mod.detect();
        if (!std.meta.eql(next, w.current_appearance)) {
            w.current_appearance = next;
            w.emit(.{ .appearance = next });
        }
    }

    pub fn readClipboardImage(w: *Window, arena: std.mem.Allocator) ?api.ClipboardImage {
        const pool = w.shared.rt.objc_autoreleasePoolPush();
        defer w.shared.rt.objc_autoreleasePoolPop(pool);
        const board = send(Id, classOf("NSPasteboard"), "generalPasteboard", .{}) orelse
            return null;
        const kind = string("public.png");
        defer send(void, kind, "release", .{});
        const data = send(Id, board, "dataForType:", .{kind}) orelse return null;
        const len = send(usize, data, "length", .{});
        if (len == 0) return null;
        const bytes = send(?[*]const u8, data, "bytes", .{}) orelse return null;
        const copy = arena.dupe(u8, bytes[0..len]) catch return null;
        return .{ .png = copy };
    }

    pub fn writeClipboardImage(w: *Window, img: api.ClipboardImage) bool {
        if (img.png.len == 0) return false;
        const pool = w.shared.rt.objc_autoreleasePoolPush();
        defer w.shared.rt.objc_autoreleasePoolPop(pool);
        const board = send(Id, classOf("NSPasteboard"), "generalPasteboard", .{}) orelse
            return false;
        const kind = string("public.png");
        defer send(void, kind, "release", .{});
        const data_cls = classOf("NSData") orelse return false;
        const sel = "dataWithBytes:length:";
        const data = send(Id, data_cls, sel, .{ img.png.ptr, img.png.len }) orelse return false;
        _ = send(isize, board, "clearContents", .{});
        return send(u8, board, "setData:forType:", .{ data, kind }) != 0;
    }

    pub fn emit(w: *Window, event: api.Event) void {
        w.sink.event(w.sink.context, event);
    }

    fn positionTrafficLights(w: *Window) void {
        if (w.panel) return;
        const pos = w.traffic_lights.position orelse return;
        var spacing: f64 = 20.0;
        const b0 = send(Id, w.window, "standardWindowButton:", .{@as(usize, 0)});
        const b1 = send(Id, w.window, "standardWindowButton:", .{@as(usize, 1)});
        if (b0 != null and b1 != null) {
            const dx = objc.rect(b1, "frame").origin.x - objc.rect(b0, "frame").origin.x;
            if (dx > 0) spacing = dx;
        }
        for (0..3) |idx| {
            const btn = send(Id, w.window, "standardWindowButton:", .{@as(usize, idx)}) orelse
                continue;
            const sup = send(Id, btn, "superview", .{}) orelse continue;
            const sup_frame = objc.rect(sup, "frame");
            const btn_frame = objc.rect(btn, "frame");
            const x = @as(f64, pos[0]) + @as(f64, @floatFromInt(idx)) * spacing;
            const y = sup_frame.size.y - @as(f64, pos[1]) - btn_frame.size.y;
            send(void, btn, "setFrameOrigin:", .{Point{ .x = x, .y = y }});
        }
    }

    fn readSize(w: *Window) void {
        const frame = objc.rect(send(Id, w.window, "contentView", .{}), "frame");
        const points: @Vector(2, f64) = .{ frame.size.x, frame.size.y };
        const least: @Vector(2, f64) = @splat(1);
        const whole: @Vector(2, u32) = @intFromFloat(@max(least, @round(points)));
        w.logical = whole;
        const factor = send(f64, w.window, "backingScaleFactor", .{});
        w.factor = @floatCast(factor);
        send(void, w.layer, "setContentsScale:", .{factor});
        const pixels: Point = .{ .x = frame.size.x * factor, .y = frame.size.y * factor };
        send(void, w.layer, "setDrawableSize:", .{pixels});
    }

    fn frameReady(w: *Window) void {
        w.frame_wanted = false;
        w.draw_now = false;
        if (!w.shown) {
            w.shown = true;
            w.show();
            if (w.fullscreen) send(void, w.window, "toggleFullScreen:", .{nothing});
            w.emit(.{ .resize = w.size() });
        }
        w.emit(.{ .frame = w.events.now() });
    }

    fn modifiers(event: Id) api.Modifiers {
        const flags = send(usize, event, "modifierFlags", .{});
        return .{
            .shift = flags & (1 << 17) != 0,
            .ctrl = flags & (1 << 18) != 0,
            .alt = flags & (1 << 19) != 0,
            .super = flags & (1 << 20) != 0,
        };
    }

    fn pointer(w: *Window, event: Id, button: u32) api.Pointer {
        const at = send(Point, event, "locationInWindow", .{});
        w.x = @floatCast(at.x);
        w.y = @as(f32, @floatFromInt(w.logical[1])) - @as(f32, @floatCast(at.y));
        return .{ .x = w.x, .y = w.y, .button = button, .modifiers = modifiers(event) };
    }

    fn dispatch(w: *Window, event: Id, kind: usize) void {
        switch (kind) {
            1, 3, 25 => {
                w.shared.down = event;
                w.emit(.{ .press = w.pointer(event, buttonOf(event)) });
            },
            2, 4, 26 => w.emit(.{ .release = w.pointer(event, buttonOf(event)) }),
            5, 6, 7, 27 => w.emit(.{ .motion = w.pointer(event, 0) }),
            9 => w.emit(.leave),
            10, 11 => w.key(event, kind == 10),
            22 => w.scroll(event),
            else => {},
        }
    }

    fn buttonOf(event: Id) u32 {
        return switch (send(isize, event, "buttonNumber", .{})) {
            0 => 1,
            1 => 3,
            else => 2,
        };
    }

    fn scroll(w: *Window, event: Id) void {
        const base = w.pointer(event, 0);
        const precise = send(u8, event, "hasPreciseScrollingDeltas", .{}) != 0;
        const dx: f32 = @floatCast(send(f64, event, "scrollingDeltaX", .{}));
        const dy: f32 = @floatCast(send(f64, event, "scrollingDeltaY", .{}));
        const step: f32 = if (precise) 1 else wheel_step;
        w.emit(.{ .scroll = .{
            .x = base.x,
            .y = base.y,
            .dx = -dx * step,
            .dy = -dy * step,
            .lines = if (precise) .{ 0, 0 } else .{ -dx, -dy },
            .wheel = !precise,
            .modifiers = base.modifiers,
        } });
    }

    fn key(w: *Window, event: Id, down: bool) void {
        const mods = modifiers(event);
        const code: u16 = send(u16, event, "keyCode", .{});
        const bare = utf8(send(Id, event, "charactersIgnoringModifiers", .{}));
        w.emit(.{ .key = .{
            .sym = keySymbol(code, bare),
            .code = code,
            .text = "",
            .down = down,
            .repeated = down and send(u8, event, "isARepeat", .{}) != 0,
            .modifiers = mods,
        } });
        if (!down or mods.ctrl or mods.super) return;
        if (w.text_input != null) {
            if (w.render_view) |rv| send(void, rv, "keyDown:", .{event});
            return;
        }
        const text = utf8(send(Id, event, "characters", .{}));
        const point = firstPoint(text) orelse return;
        if (point < 32 or point == 127 or (point >= 0xf700 and point <= 0xf8ff)) return;
        w.emit(.{ .text = text });
    }
};

const wheel_step: f32 = 15.0;

fn keySymbol(code: u16, bare: []const u8) u32 {
    const named: u32 = switch (code) {
        36 => 0xff0d,
        48 => 0xff09,
        49 => 0x20,
        51 => 0xff08,
        53 => 0xff1b,
        76 => 0xff8d,
        115 => 0xff50,
        116 => 0xff55,
        117 => 0xffff,
        119 => 0xff57,
        121 => 0xff56,
        123 => 0xff51,
        124 => 0xff53,
        125 => 0xff54,
        126 => 0xff52,
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111 => 0xffbe + functionIndex(code),
        else => 0,
    };
    if (named != 0) return named;
    const point: u32 = firstPoint(bare) orelse return 0;
    const lower = if (point >= 'A' and point <= 'Z') point + 32 else point;
    return if (lower < 0x100) lower else 0x01000000 | lower;
}

pub fn firstPoint(text: []const u8) ?u21 {
    if (text.len == 0) return null;
    const length = std.unicode.utf8ByteSequenceLength(text[0]) catch return null;
    if (length > text.len) return null;
    return std.unicode.utf8Decode(text[0..length]) catch null;
}

fn functionIndex(code: u16) u32 {
    const order = [_]u16{ 122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111 };
    return @intCast(std.mem.indexOfScalar(u16, &order, code).?);
}
