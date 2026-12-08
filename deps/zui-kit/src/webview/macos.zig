// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const objc = @import("objc");

const Id = objc.Id;
const send = objc.send;
const classOf = objc.classOf;
const nothing = objc.nothing;

const webkit = "/System/Library/Frameworks/WebKit.framework/WebKit";
const titled_window: usize = 1 | 2 | 4 | 8;
const fullscreen_primary: usize = 1 << 7;
const observe_new: usize = 1;
const screen_rate = "_setPreferPageRenderingUpdatesNear60FPSEnabled:";

pub fn load() error{Unavailable}!*const objc.Runtime {
    const rt = try objc.load();
    _ = std.DynLib.open(webkit) catch return error.Unavailable;
    return rt;
}

pub fn delegate(name: [*:0]const u8, comptime methods: anytype) Id {
    _ = objc.subclass("NSObject", name, methods) catch return null;
    return send(Id, send(Id, classOf(name), "alloc", .{}), "init", .{});
}

pub fn openWindow(content: objc.Rect, handler: Id) Id {
    const made = send(Id, classOf("NSWindow"), "alloc", .{});
    const init = "initWithContentRect:styleMask:backing:defer:";
    const buffered: usize = 2;
    const opened = send(Id, made, init, .{ content, titled_window, buffered, @as(u8, 0) });
    send(void, opened, "setCollectionBehavior:", .{fullscreen_primary});
    send(void, opened, "center", .{});
    send(void, opened, "setDelegate:", .{handler});
    return opened;
}

pub fn openWebView(rt: *const objc.Runtime, content: objc.Rect, handler: Id) Id {
    const blank = send(Id, classOf("WKWebViewConfiguration"), "alloc", .{});
    const configuration = send(Id, blank, "init", .{});
    const preferences = send(Id, configuration, "preferences", .{});
    const known = send(u8, preferences, "respondsToSelector:", .{rt.sel_registerName(screen_rate)});
    if (known != 0) send(void, preferences, screen_rate, .{@as(u8, 0)});
    const made = send(Id, classOf("WKWebView"), "alloc", .{});
    const view = send(Id, made, "initWithFrame:configuration:", .{ content, configuration });
    send(void, view, "setNavigationDelegate:", .{handler});
    send(void, view, "setUIDelegate:", .{handler});
    const observe = "addObserver:forKeyPath:options:context:";
    send(void, view, observe, .{ handler, objc.string("title"), observe_new, nothing });
    return view;
}

pub fn attachSubview(parent_view: Id, web_view: Id, frame: objc.Rect) void {
    if (parent_view == null or web_view == null) return;
    send(void, web_view, "setFrame:", .{frame});
    send(void, web_view, "setAutoresizingMask:", .{@as(usize, 0)});
    if (send(Id, web_view, "superview", .{}) != parent_view) {
        send(void, web_view, "removeFromSuperview", .{});
        send(void, parent_view, "addSubview:", .{web_view});
    }
}

pub fn setFrame(web_view: Id, frame: objc.Rect) void {
    if (web_view == null) return;
    send(void, web_view, "setFrame:", .{frame});
}
