// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const objc = @import("objc");

const Id = objc.Id;
const Sel = objc.Sel;
const send = objc.send;
const classOf = objc.classOf;

pub const Event = enum { resized, lost };
pub const Sink = struct { context: ?*anyopaque, event: *const fn (?*anyopaque, Event) void };

const Graphics = struct {
    CGWindowLevelForKey: *const fn (i32) callconv(.c) i32,
};

const graphics = "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics";
const screen_notice = "NSApplicationDidChangeScreenParametersNotification";
const desktop_key: i32 = 2;
const all_spaces: usize = 1 << 0;
const stationary: usize = 1 << 4;
const ignores_cycle: usize = 1 << 6;
const borderless: usize = 0;
const buffered: usize = 2;
const accessory: isize = 1;
const yes: u8 = 1;
const no: u8 = 0;

var offset: ?usize = null;

pub const Surface = struct {
    gpa: std.mem.Allocator,
    window: Id,
    sink: Sink,
    level: i32,
    width: u32 = 0,
    height: u32 = 0,
    scale: f32 = 0,

    pub fn open(gpa: std.mem.Allocator, sink: Sink) !*Surface {
        const rt = try objc.load();
        const pool = rt.objc_autoreleasePoolPush();
        defer rt.objc_autoreleasePoolPop(pool);
        var library = std.DynLib.open(graphics) catch return error.Unavailable;
        const cg = objc.bind(Graphics, &library) orelse return error.Unavailable;
        offset = offset orelse try objc.subclass("NSWindow", "ZuiBackdrop", .{
            .{ "windowDidResize:", &changed, "v@:@" },
            .{ "windowDidChangeBackingProperties:", &changed, "v@:@" },
            .{ "screensChanged:", &screensChanged, "v@:@" },
        });
        const application = classOf("NSApplication");
        const app = send(Id, application, "sharedApplication", .{}) orelse return error.Unavailable;
        _ = send(u8, app, "setActivationPolicy:", .{accessory});
        const screen = firstScreen() orelse return error.NoScreen;
        const made = send(Id, classOf("ZuiBackdrop"), "alloc", .{});
        const init = "initWithContentRect:styleMask:backing:defer:";
        const frame = objc.rect(screen, "frame");
        const window = send(Id, made, init, .{ frame, borderless, buffered, no });
        if (window == null) return error.Unavailable;
        const surface = gpa.create(Surface) catch |err| {
            send(void, window, "release", .{});
            return err;
        };
        const level = cg.CGWindowLevelForKey(desktop_key);
        surface.* = .{ .gpa = gpa, .window = window, .sink = sink, .level = level };
        objc.slot(Surface, window, offset.?).* = surface;
        send(void, window, "setReleasedWhenClosed:", .{no});
        send(void, window, "setLevel:", .{@as(isize, level)});
        send(void, window, "setCollectionBehavior:", .{all_spaces | stationary | ignores_cycle});
        send(void, window, "setIgnoresMouseEvents:", .{yes});
        send(void, window, "setCanHide:", .{no});
        send(void, window, "setHasShadow:", .{no});
        send(void, window, "setOpaque:", .{no});
        const clear = send(Id, classOf("NSColor"), "clearColor", .{});
        send(void, window, "setBackgroundColor:", .{clear});
        send(void, window, "setDelegate:", .{window});
        const center = send(Id, classOf("NSNotificationCenter"), "defaultCenter", .{});
        const name = objc.string(screen_notice);
        defer send(void, name, "release", .{});
        const observe = "addObserver:selector:name:object:";
        send(void, center, observe, .{ window, rt.sel_registerName("screensChanged:"), name, app });
        _ = surface.measure();
        send(void, window, "orderFrontRegardless", .{});
        return surface;
    }

    pub fn host(surface: *Surface, view: Id) void {
        send(void, surface.window, "setContentView:", .{view});
    }

    pub fn close(surface: *Surface) void {
        const center = send(Id, classOf("NSNotificationCenter"), "defaultCenter", .{});
        send(void, center, "removeObserver:", .{surface.window});
        objc.slot(Surface, surface.window, offset.?).* = null;
        send(void, surface.window, "setDelegate:", .{objc.nothing});
        send(void, surface.window, "close", .{});
        send(void, surface.window, "release", .{});
        surface.gpa.destroy(surface);
    }

    fn measure(surface: *Surface) bool {
        const size = objc.rect(surface.window, "frame").size;
        const points: @Vector(2, f64) = .{ size.x, size.y };
        const least: @Vector(2, f64) = @splat(1);
        const whole: @Vector(2, u32) = @intFromFloat(@max(least, @round(points)));
        const factor: f32 = @floatCast(send(f64, surface.window, "backingScaleFactor", .{}));
        const before: @Vector(2, u32) = .{ surface.width, surface.height };
        const moved = @reduce(.Or, before != whole) or factor != surface.scale;
        surface.width = whole[0];
        surface.height = whole[1];
        surface.scale = factor;
        return moved;
    }
};

fn firstScreen() Id {
    return send(Id, send(Id, classOf("NSScreen"), "screens", .{}), "firstObject", .{});
}

fn changed(self: Id, _: Sel, _: Id) callconv(.c) void {
    const surface = objc.slot(Surface, self, offset.?).* orelse return;
    if (surface.measure()) surface.sink.event(surface.sink.context, .resized);
}

fn screensChanged(self: Id, _: Sel, _: Id) callconv(.c) void {
    const surface = objc.slot(Surface, self, offset.?).* orelse return;
    const screen = firstScreen() orelse return surface.sink.event(surface.sink.context, .lost);
    send(void, self, "setFrame:display:", .{ objc.rect(screen, "frame"), yes });
}
