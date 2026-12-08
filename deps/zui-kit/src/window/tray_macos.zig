// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const loop = @import("loop");
const objc = @import("objc");
const tray = @import("tray.zig");

const Allocator = std.mem.Allocator;
const Id = objc.Id;
const Sel = objc.Sel;
const send = objc.send;
const classOf = objc.classOf;
const MenuItem = tray.MenuItem;

const variable_length: f64 = -1;
const no_appkit = "macOS status item: AppKit or a window server session is not available";
const no_bar = "macOS status item: the status bar is not available";
const target_class = "ZuiStatusTarget";
const mark_points = 18;
const mark_pixels = 2 * mark_points;
const planes = "initWithBitmapDataPlanes:pixelsWide:pixelsHigh:bitsPerSample:";
const layout = "samplesPerPixel:hasAlpha:isPlanar:colorSpaceName:bytesPerRow:bitsPerPixel:";

var target_offset: ?usize = null;

pub const Tray = struct {
    gpa: Allocator,
    events: *loop.Loop,
    options: tray.Options,
    runtime: ?*const objc.Runtime = null,
    app: ?*objc.App = null,
    target: Id = null,
    item: Id = null,
    menu: Id = null,
    item_error: ?[]const u8 = null,

    pub fn open(
        item: *Tray,
        gpa: Allocator,
        events: *loop.Loop,
        options: tray.Options,
    ) tray.OpenError!void {
        item.* = .{ .gpa = gpa, .events = events, .options = options };
        item.show() catch {
            item.item_error = no_appkit;
            return;
        };
        errdefer item.close();
        try item.build();
    }

    pub fn close(item: *Tray) void {
        const rt = item.runtime orelse return;
        const mark = rt.objc_autoreleasePoolPush();
        defer rt.objc_autoreleasePoolPop(mark);
        const bar = send(Id, classOf("NSStatusBar"), "systemStatusBar", .{});
        if (item.item != null) send(void, bar, "removeStatusItem:", .{item.item});
        release(item.item);
        release(item.menu);
        objc.slot(Tray, item.target, target_offset.?).* = null;
        release(item.target);
        if (item.app) |app| objc.leave(app, item.events, false);
        item.runtime = null;
    }

    pub fn status(item: *const Tray) tray.Status {
        const shown = item.item != null;
        return .{ .connected = shown, .shown = shown, .failure = item.item_error };
    }

    pub fn update(item: *Tray, tip: tray.Tip) Allocator.Error!void {
        item.options.tip = tip;
        try item.build();
    }

    fn show(item: *Tray) error{Unavailable}!void {
        const rt = try objc.load();
        const mark = rt.objc_autoreleasePoolPush();
        defer rt.objc_autoreleasePoolPop(mark);
        const methods = .{ .{ "pick:", &pick, "v@:@" }, .{ "click:", &click, "v@:@" } };
        const offset = target_offset orelse try objc.subclass("NSObject", target_class, methods);
        target_offset = offset;
        const made = send(Id, classOf(target_class), "alloc", .{});
        item.target = send(Id, made, "init", .{}) orelse return error.Unavailable;
        objc.slot(Tray, item.target, offset).* = item;
        item.runtime = rt;
        item.app = try objc.join(item.events, false);
        const bar = send(Id, classOf("NSStatusBar"), "systemStatusBar", .{});
        const created = send(Id, bar, "statusItemWithLength:", .{variable_length});
        item.item = send(Id, created, "retain", .{});
        if (item.item == null) item.item_error = no_bar;
        const image = markImage(item.options.render_icon);
        defer release(image);
        const button = send(Id, item.item, "button", .{});
        send(void, button, "setImage:", .{image});
        send(void, button, "setTarget:", .{item.target});
        send(void, button, "setAction:", .{rt.sel_registerName("click:")});
        _ = send(isize, button, "sendActionOn:", .{tray.click_mask});
    }

    fn build(item: *Tray) Allocator.Error!void {
        const rt = item.runtime orelse return;
        const mark = rt.objc_autoreleasePoolPush();
        defer rt.objc_autoreleasePoolPop(mark);
        var arena: std.heap.ArenaAllocator = .init(item.gpa);
        defer arena.deinit();
        const menu = try item.makeMenu(arena.allocator(), 0, "");
        release(item.menu);
        item.menu = menu;
    }

    fn makeMenu(item: *Tray, arena: Allocator, parent: i32, label: []const u8) Allocator.Error!Id {
        const title = objc.string(label);
        defer release(title);
        const made = send(Id, classOf("NSMenu"), "alloc", .{});
        const menu = send(Id, made, "initWithTitle:", .{title});
        errdefer release(menu);
        send(void, menu, "setAutoenablesItems:", .{@as(u8, 0)});
        const source = item.options.source;
        for (try source.children(source.context, arena, parent)) |shown| {
            const row = try item.makeItem(arena, shown);
            send(void, menu, "addItem:", .{row});
            release(row);
        }
        return menu;
    }

    fn makeItem(item: *Tray, arena: Allocator, shown: MenuItem) Allocator.Error!Id {
        const title = objc.string(shown.label);
        defer release(title);
        const key = objc.string("");
        defer release(key);
        const action: Sel = if (shown.submenu) null else item.runtime.?.sel_registerName("pick:");
        const made = send(Id, classOf("NSMenuItem"), "alloc", .{});
        const init_item = "initWithTitle:action:keyEquivalent:";
        const row = send(Id, made, init_item, .{ title, action, key });
        errdefer release(row);
        send(void, row, "setTag:", .{@as(isize, shown.id)});
        send(void, row, "setEnabled:", .{@as(u8, @intFromBool(shown.enabled))});
        if (!shown.submenu) {
            send(void, row, "setTarget:", .{item.target});
            return row;
        }
        const submenu = try item.makeMenu(arena, shown.id, shown.label);
        send(void, row, "setSubmenu:", .{submenu});
        release(submenu);
        return row;
    }

    fn showMenu(item: *Tray, button: Id) void {
        send(void, item.item, "setMenu:", .{item.menu});
        send(void, button, "performClick:", .{objc.nothing});
        send(void, item.item, "setMenu:", .{objc.nothing});
    }

    fn emit(item: *Tray, event: tray.Event) void {
        item.options.sink.event(item.options.sink.context, event);
    }
};

fn release(object: Id) void {
    send(void, object, "release", .{});
}

fn pick(self: Id, _: Sel, sender: Id) callconv(.c) void {
    const item = objc.slot(Tray, self, target_offset.?).* orelse return;
    const id = std.math.cast(i32, send(isize, sender, "tag", .{})) orelse return;
    item.emit(.{ .pick = id });
}

fn click(self: Id, _: Sel, button: Id) callconv(.c) void {
    const item = objc.slot(Tray, self, target_offset.?).* orelse return;
    const event = send(Id, item.app.?.app, "currentEvent", .{});
    const kind = send(usize, event, "type", .{});
    const flags = send(usize, event, "modifierFlags", .{});
    switch (tray.clickOf(kind, flags, send(isize, event, "buttonNumber", .{}))) {
        .popup => {
            const frame = objc.rect(send(Id, button, "window", .{}), "frame");
            const middle = frame.origin.x + frame.size.x / 2;
            const at: [2]i32 = .{ @intFromFloat(middle), @intFromFloat(frame.origin.y) };
            item.emit(.{ .popup = at });
        },
        .menu => item.showMenu(button),
        .middle => item.emit(.middle),
        .none => {},
    }
}

fn markImage(render: tray.IconRender) Id {
    const space = objc.string("NSDeviceRGBColorSpace");
    defer release(space);
    const side: isize = mark_pixels;
    const yes: u8 = 1;
    const no: u8 = 0;
    const shape = .{ objc.nothing, side, side, @as(isize, 8), @as(isize, 4), yes, no, space };
    const made = send(Id, classOf("NSBitmapImageRep"), "alloc", .{});
    const rep = send(Id, made, planes ++ layout, shape ++ .{ side * 4, @as(isize, 32) });
    defer release(rep);
    const data = send(?[*]u8, rep, "bitmapData", .{}) orelse return objc.nothing;
    render(mark_pixels, mark_pixels, data[0 .. mark_pixels * mark_pixels * 4]);
    const size: objc.Point = .{ .x = mark_points, .y = mark_points };
    const image = send(Id, send(Id, classOf("NSImage"), "alloc", .{}), "initWithSize:", .{size});
    send(void, image, "addRepresentation:", .{rep});
    send(void, image, "setTemplate:", .{yes});
    return image;
}
