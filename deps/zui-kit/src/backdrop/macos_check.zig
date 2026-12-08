// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const backdrop = @import("backdrop");
const objc = @import("objc");

const Id = objc.Id;
const send = objc.send;
const classOf = objc.classOf;

const Graphics = struct {
    CGWindowLevelForKey: *const fn (i32) callconv(.c) i32,
    CGWindowListCopyWindowInfo: *const fn (u32, u32) callconv(.c) Id,
};

const graphics = "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics";
const screen_notice = "NSApplicationDidChangeScreenParametersNotification";
const desktop_key: i32 = 2;
const including_window: u32 = 1 << 3;
const wallpaper_behavior: usize = 1 | (1 << 4) | (1 << 6);

const Report = struct {
    level: isize,
    layer: f64,
    behavior: usize,
    ignores: u8,
    resized: u32,
    lost: u32,
    screen: objc.Point,
    listed: objc.Point,
    view: objc.Point,
    width: u32,
    height: u32,
    scale: f32,
};

const Probe = struct {
    resized: u32 = 0,
    lost: u32 = 0,

    fn event(context: ?*anyopaque, value: backdrop.Event) void {
        const probe: *Probe = @ptrCast(@alignCast(context));
        switch (value) {
            .resized => probe.resized += 1,
            .lost => probe.lost += 1,
        }
    }
};

fn pump(app: Id, seconds: f64) void {
    const until = send(Id, classOf("NSDate"), "dateWithTimeIntervalSinceNow:", .{seconds});
    const mode = objc.string("kCFRunLoopDefaultMode");
    defer send(void, mode, "release", .{});
    const next = "nextEventMatchingMask:untilDate:inMode:dequeue:";
    const any: usize = std.math.maxInt(usize);
    while (send(Id, app, next, .{ any, until, mode, @as(u8, 1) })) |event| {
        send(void, app, "sendEvent:", .{event});
    }
}

fn entry(info: Id, key: []const u8) Id {
    const name = objc.string(key);
    defer send(void, name, "release", .{});
    return send(Id, info, "objectForKey:", .{name});
}

fn number(info: Id, key: []const u8) f64 {
    return send(f64, entry(info, key), "doubleValue", .{});
}

fn announceScreens(app: Id) void {
    const center = send(Id, classOf("NSNotificationCenter"), "defaultCenter", .{});
    const notice = objc.string(screen_notice);
    defer send(void, notice, "release", .{});
    send(void, center, "postNotificationName:object:", .{ notice, app });
}

pub fn main() u8 {
    var library = std.DynLib.open(graphics) catch return 2;
    const cg = objc.bind(Graphics, &library) orelse return 2;
    const desktop = cg.CGWindowLevelForKey(desktop_key);
    std.debug.print("desktop level={d}\n", .{desktop});
    var probe: Probe = .{};
    const sink: backdrop.Sink = .{ .context = &probe, .event = Probe.event };
    const surface = backdrop.Surface.open(std.heap.c_allocator, sink) catch |err| {
        std.debug.print("open={s}\n", .{@errorName(err)});
        return if (err == error.NoScreen) 3 else 4;
    };
    defer surface.close();
    const view = send(Id, send(Id, classOf("NSView"), "alloc", .{}), "init", .{});
    defer send(void, view, "release", .{});
    surface.host(view);
    const app = send(Id, classOf("NSApplication"), "sharedApplication", .{});
    send(void, app, "finishLaunching", .{});
    pump(app, 0.5);
    const small: objc.Rect = .{ .size = .{ .x = 200, .y = 100 } };
    send(void, surface.window, "setFrame:display:", .{ small, @as(u8, 1) });
    announceScreens(app);
    pump(app, 0.5);
    const screens = send(Id, classOf("NSScreen"), "screens", .{});
    const window_number: u32 = @intCast(send(isize, surface.window, "windowNumber", .{}));
    const list = cg.CGWindowListCopyWindowInfo(including_window, window_number);
    defer send(void, list, "release", .{});
    const info = send(Id, list, "firstObject", .{});
    const bounds = entry(info, "kCGWindowBounds");
    const report: Report = .{
        .level = send(isize, surface.window, "level", .{}),
        .layer = number(info, "kCGWindowLayer"),
        .behavior = send(usize, surface.window, "collectionBehavior", .{}),
        .ignores = send(u8, surface.window, "ignoresMouseEvents", .{}),
        .resized = probe.resized,
        .lost = probe.lost,
        .screen = objc.rect(send(Id, screens, "firstObject", .{}), "frame").size,
        .listed = .{ .x = number(bounds, "Width"), .y = number(bounds, "Height") },
        .view = objc.rect(view, "frame").size,
        .width = surface.width,
        .height = surface.height,
        .scale = surface.scale,
    };
    std.debug.print("{any}\n", .{report});
    const checks = [_]bool{
        surface.level == desktop,
        report.level == desktop,
        report.layer == @as(f64, @floatFromInt(desktop)),
        report.behavior == wallpaper_behavior,
        report.ignores == 1,
        report.resized == 2 and report.lost == 0,
        std.meta.eql(report.listed, report.screen),
        @as(f64, @floatFromInt(report.width)) == @round(report.screen.x),
        @as(f64, @floatFromInt(report.height)) == @round(report.screen.y),
        std.meta.eql(report.view, report.screen),
    };
    std.debug.print("checks={any}\n", .{checks});
    return if (std.mem.allEqual(bool, &checks, true)) 0 else 1;
}
