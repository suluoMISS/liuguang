// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const com = @import("com");
const c = @import("webview2");

pub const Error = error{Unavailable};
pub const Fault = enum { unavailable, load_failed, process_ended };
pub const Problem = struct { what: []const u8, code: i32, fault: ?Fault = null };
pub const Event = union(enum) { problem: Problem, loaded, closed };
pub const Sink = *const fn (Event) void;
pub const ContextSink = struct {
    context: *anyopaque,
    event: *const fn (*anyopaque, Event) void,
};
pub const Rect = struct { left: i32 = 0, top: i32 = 0, right: i32 = 0, bottom: i32 = 0 };

const Environment = c.ICoreWebView2Environment;
const Controller = c.ICoreWebView2Controller;
const Completed = c.ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler;
const Wide = [*:0]const u16;
const Create = fn (?Wide, ?Wide, ?*anyopaque, *Completed) callconv(.winapi) i32;

const loader = std.unicode.utf8ToUtf16LeStringLiteral("WebView2Loader.dll");
const create_name = "CreateCoreWebView2EnvironmentWithOptions";
const application_directory = 0x200;
const apartment_threaded = 2;

extern "kernel32" fn LoadLibraryExW([*:0]const u16, ?*anyopaque, u32) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(*anyopaque, [*:0]const u8) callconv(.winapi) ?*const anyopaque;
extern "kernel32" fn GetLastError() callconv(.winapi) u32;
extern "ole32" fn CoInitializeEx(?*anyopaque, u32) callconv(.winapi) i32;
extern "ole32" fn CoTaskMemFree(?*anyopaque) callconv(.winapi) void;
extern "user32" fn SetWindowTextW(*anyopaque, [*:0]const u16) callconv(.winapi) i32;

fn Callback(comptime Interface: type, comptime iid: []const u8, comptime invoke: anytype) type {
    return extern struct {
        const Self = @This();
        const Table = @typeInfo(@FieldType(Interface, "lpVtbl")).pointer.child;
        const unknown_iid = com.guid("00000000-0000-0000-c000-000000000046");
        const own_iid = com.guid(iid);
        const no_interface: i32 = @bitCast(@as(u32, 0x80004002));
        const table: Table = .{
            .QueryInterface = @ptrCast(&answer),
            .AddRef = @ptrCast(&hold),
            .Release = @ptrCast(&hold),
            .Invoke = @ptrCast(&invoke),
        };

        object: Interface = .{ .lpVtbl = &table },
        owner: ?*anyopaque = null,

        fn bind(cb: *Self, inst: *Instance) void {
            cb.object.lpVtbl = &table;
            cb.owner = inst;
        }

        fn from(raw: *anyopaque) ?*Instance {
            const cb: *Self = @ptrCast(@alignCast(raw));
            const ptr = cb.owner orelse return null;
            return @ptrCast(@alignCast(ptr));
        }

        fn answer(
            self: *anyopaque,
            wanted: *const [16]u8,
            out: *?*anyopaque,
        ) callconv(.winapi) i32 {
            const known = std.mem.eql(u8, wanted, std.mem.asBytes(&unknown_iid)) or
                std.mem.eql(u8, wanted, std.mem.asBytes(&own_iid));
            out.* = if (known) self else null;
            return if (known) 0 else no_interface;
        }

        fn hold(_: *anyopaque) callconv(.winapi) u32 {
            return 1;
        }
    };
}

const EnvHandler = Callback(
    Completed,
    "4e8a3389-c9d8-4bd2-b6b5-124fee6cc14d",
    environmentDone,
);
const CtrlHandler = Callback(
    c.ICoreWebView2CreateCoreWebView2ControllerCompletedHandler,
    "6c4819f3-c9b7-4260-8127-c9f5bde7f68c",
    controllerDone,
);
const NavHandler = Callback(
    c.ICoreWebView2NavigationCompletedEventHandler,
    "d33a35bf-1c49-4f98-93ab-006e0533fe1c",
    navigationDone,
);
const TitleHandler = Callback(
    c.ICoreWebView2DocumentTitleChangedEventHandler,
    "f5f2b923-953e-4042-9f95-f3a118e1afd4",
    titleChanged,
);
const FailHandler = Callback(
    c.ICoreWebView2ProcessFailedEventHandler,
    "79e0aea4-990b-42d9-aa1d-0fcc2e5bc7f1",
    processFailed,
);
const CloseHandler = Callback(
    c.ICoreWebView2WindowCloseRequestedEventHandler,
    "5c19e9e0-092f-486b-affa-ca8231913039",
    closeRequested,
);

pub const Instance = struct {
    parent: ?*anyopaque = null,
    address: ?Wide = null,
    report: ?Sink = null,
    context_sink: ?ContextSink = null,
    environment: ?*Environment = null,
    controller: ?*Controller = null,
    asking: bool = false,
    stale: bool = false,
    view: ?*c.ICoreWebView2 = null,
    bounds: c.RECT = std.mem.zeroes(c.RECT),
    loaded: bool = false,
    env_cb: EnvHandler = .{},
    ctrl_cb: CtrlHandler = .{},
    nav_cb: NavHandler = .{},
    title_cb: TitleHandler = .{},
    fail_cb: FailHandler = .{},
    close_cb: CloseHandler = .{},

    pub fn start(
        inst: *Instance,
        window: *anyopaque,
        url: Wide,
        data: ?Wide,
        sink: Sink,
    ) Error!void {
        inst.report = sink;
        inst.context_sink = null;
        return inst.begin(window, url, data);
    }

    pub fn startWithContext(
        inst: *Instance,
        window: *anyopaque,
        url: Wide,
        data: ?Wide,
        sink: ContextSink,
    ) Error!void {
        inst.report = null;
        inst.context_sink = sink;
        return inst.begin(window, url, data);
    }

    pub fn setBounds(inst: *Instance, rect: anytype) void {
        inst.bounds = toWinRect(rect);
        const held = inst.controller orelse return;
        _ = com.call(held, "put_Bounds", .{inst.bounds});
    }

    pub fn resize(inst: *Instance, width: u32, height: u32) void {
        inst.setBounds(c.RECT{
            .left = 0,
            .top = 0,
            .right = @intCast(width),
            .bottom = @intCast(height),
        });
    }

    pub fn focus(inst: *Instance) void {
        const held = inst.controller orelse return;
        _ = com.call(held, "MoveFocus", .{c.COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC});
    }

    pub fn reparent(inst: *Instance, window: *anyopaque) void {
        inst.parent = window;
        inst.drop();
        _ = inst.ask(inst.environment orelse return);
    }

    pub fn stop(inst: *Instance) void {
        inst.drop();
        com.release(inst.environment);
        inst.environment = null;
        inst.env_cb.owner = null;
        inst.ctrl_cb.owner = null;
        inst.nav_cb.owner = null;
        inst.title_cb.owner = null;
        inst.fail_cb.owner = null;
        inst.close_cb.owner = null;
    }

    fn begin(inst: *Instance, window: *anyopaque, url: Wide, data: ?Wide) Error!void {
        inst.parent = window;
        inst.address = url;
        inst.loaded = false;
        inst.asking = false;
        inst.stale = false;
        inst.env_cb.bind(inst);
        inst.ctrl_cb.bind(inst);
        inst.nav_cb.bind(inst);
        inst.title_cb.bind(inst);
        inst.fail_cb.bind(inst);
        inst.close_cb.bind(inst);
        const joined = CoInitializeEx(null, apartment_threaded);
        if (!com.ok(joined)) return inst.refuse("COM did not start", joined);
        const library = LoadLibraryExW(loader, null, application_directory) orelse
            return inst.refuse("WebView2Loader.dll did not load", @bitCast(GetLastError()));
        const entry = GetProcAddress(library, create_name) orelse return inst.refuse(
            "WebView2Loader.dll has no environment entry",
            @bitCast(GetLastError()),
        );
        const create: *const Create = @ptrCast(@alignCast(entry));
        const made = create(null, data, null, &inst.env_cb.object);
        if (!com.ok(made)) return inst.refuse("WebView2 runtime is not available", made);
    }

    fn emit(inst: *Instance, event: Event) void {
        if (inst.context_sink) |sink| return sink.event(sink.context, event);
        if (inst.report) |sink| sink(event);
    }

    fn refuse(inst: *Instance, comptime what: []const u8, code: i32) Error {
        inst.emit(.{ .problem = .{ .what = what, .code = code } });
        return error.Unavailable;
    }

    fn end(inst: *Instance, comptime what: []const u8, code: i32, fault: Fault) i32 {
        inst.emit(.{ .problem = .{ .what = what, .code = code, .fault = fault } });
        return 0;
    }

    fn drop(inst: *Instance) void {
        com.release(inst.view);
        inst.view = null;
        if (inst.controller) |held| _ = com.call(held, "Close", .{});
        com.release(inst.controller);
        inst.controller = null;
    }

    fn ask(inst: *Instance, ready: *Environment) i32 {
        if (inst.asking) {
            inst.stale = true;
            return 0;
        }
        const hwnd = inst.parent orelse return 0;
        inst.asking = true;
        const handler = &inst.ctrl_cb.object;
        const asked = com.call(ready, "CreateCoreWebView2Controller", .{ hwnd, handler });
        if (!com.ok(asked)) return inst.end("WebView2 controller failed", asked, .unavailable);
        return 0;
    }
};

pub var default_instance: Instance = .{};

pub fn start(window: *anyopaque, url: Wide, data: ?Wide, sink: Sink) Error!void {
    return default_instance.start(window, url, data, sink);
}

pub fn resize(width: u32, height: u32) void {
    default_instance.resize(width, height);
}

pub fn focus() void {
    default_instance.focus();
}

pub fn reparent(window: *anyopaque) void {
    default_instance.reparent(window);
}

pub fn stop() void {
    default_instance.stop();
}

fn toCoord(v: anytype) c_long {
    return switch (@typeInfo(@TypeOf(v))) {
        .float, .comptime_float => @intFromFloat(@round(v)),
        else => @intCast(v),
    };
}

fn toSpan(a: anytype, b: anytype) c_long {
    const A = @TypeOf(a);
    const B = @TypeOf(b);
    if (A == B and (@typeInfo(A) == .float or @typeInfo(A) == .comptime_float)) {
        return @intFromFloat(@round(a + b));
    }
    return toCoord(a) + toCoord(b);
}

fn toWinRect(rect: anytype) c.RECT {
    const T = @TypeOf(rect);
    if (T == c.RECT) return rect;
    return switch (@typeInfo(T)) {
        .array => .{
            .left = toCoord(rect[0]),
            .top = toCoord(rect[1]),
            .right = toSpan(rect[0], rect[2]),
            .bottom = toSpan(rect[1], rect[3]),
        },
        .@"struct" => if (@hasField(T, "left")) .{
            .left = toCoord(rect.left),
            .top = toCoord(rect.top),
            .right = toCoord(rect.right),
            .bottom = toCoord(rect.bottom),
        } else if (@hasField(T, "w")) .{
            .left = toCoord(rect.x),
            .top = toCoord(rect.y),
            .right = toSpan(rect.x, rect.w),
            .bottom = toSpan(rect.y, rect.h),
        } else .{
            .left = toCoord(rect.x),
            .top = toCoord(rect.y),
            .right = toSpan(rect.x, rect.width),
            .bottom = toSpan(rect.y, rect.height),
        },
        else => @compileError("unsupported rect type"),
    };
}

fn accepted(result: i32, made: anytype) @TypeOf(made) {
    return if (com.ok(result)) made else null;
}

fn environmentDone(self: *anyopaque, result: i32, made: ?*Environment) callconv(.winapi) i32 {
    const inst = EnvHandler.from(self) orelse return 0;
    const failure = "WebView2 environment failed";
    const ready = accepted(result, made) orelse return inst.end(failure, result, .unavailable);
    _ = com.call(ready, "AddRef", .{});
    inst.environment = ready;
    return inst.ask(ready);
}

fn controllerDone(self: *anyopaque, result: i32, made: ?*Controller) callconv(.winapi) i32 {
    const inst = CtrlHandler.from(self) orelse return 0;
    inst.asking = false;
    if (inst.stale) {
        inst.stale = false;
        if (made) |old| _ = com.call(old, "Close", .{});
        return if (inst.environment) |env| inst.ask(env) else 0;
    }
    const failure = "WebView2 controller failed";
    const held = accepted(result, made) orelse return inst.end(failure, result, .unavailable);
    _ = com.call(held, "AddRef", .{});
    inst.controller = held;
    var page: ?*c.ICoreWebView2 = null;
    const got = com.call(held, "get_CoreWebView2", .{&page});
    const web = page orelse return inst.end("WebView2 page failed", got, .unavailable);
    inst.view = web;
    _ = com.call(held, "put_Bounds", .{inst.bounds});
    var token: c.EventRegistrationToken = undefined;
    const hooks = .{
        .{ "add_NavigationCompleted", &inst.nav_cb.object },
        .{ "add_DocumentTitleChanged", &inst.title_cb.object },
        .{ "add_ProcessFailed", &inst.fail_cb.object },
        .{ "add_WindowCloseRequested", &inst.close_cb.object },
    };
    inline for (hooks) |hook| {
        const added = com.call(web, hook[0], .{ hook[1], &token });
        if (!com.ok(added)) return inst.end("WebView2 events failed", added, .unavailable);
    }
    const url = inst.address orelse return 0;
    const going = com.call(web, "Navigate", .{url});
    if (!com.ok(going)) return inst.end("navigation failed", going, .load_failed);
    return 0;
}

fn navigationDone(
    self: *anyopaque,
    _: *c.ICoreWebView2,
    args: *c.ICoreWebView2NavigationCompletedEventArgs,
) callconv(.winapi) i32 {
    const inst = NavHandler.from(self) orelse return 0;
    var success: c.BOOL = 0;
    _ = com.call(args, "get_IsSuccess", .{&success});
    if (success == 0) {
        var status: c.COREWEBVIEW2_WEB_ERROR_STATUS = 0;
        _ = com.call(args, "get_WebErrorStatus", .{&status});
        return inst.end("load failed with web error status", @intCast(status), .load_failed);
    }
    if (inst.loaded) return 0;
    inst.loaded = true;
    inst.emit(.loaded);
    return 0;
}

fn titleChanged(self: *anyopaque, sender: *c.ICoreWebView2, _: ?*anyopaque) callconv(.winapi) i32 {
    const inst = TitleHandler.from(self) orelse return 0;
    var title: ?[*:0]u16 = null;
    _ = com.call(sender, "get_DocumentTitle", .{&title});
    const text = title orelse return 0;
    if (inst.parent) |hwnd| _ = SetWindowTextW(hwnd, text);
    CoTaskMemFree(@ptrCast(text));
    return 0;
}

fn processFailed(
    self: *anyopaque,
    _: *c.ICoreWebView2,
    args: *c.ICoreWebView2ProcessFailedEventArgs,
) callconv(.winapi) i32 {
    const inst = FailHandler.from(self) orelse return 0;
    var kind: c.COREWEBVIEW2_PROCESS_FAILED_KIND = 0;
    _ = com.call(args, "get_ProcessFailedKind", .{&kind});
    if (kind > c.COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED) return 0;
    return inst.end("web process ended, kind", @intCast(kind), .process_ended);
}

fn closeRequested(self: *anyopaque, _: *c.ICoreWebView2, _: ?*anyopaque) callconv(.winapi) i32 {
    const inst = CloseHandler.from(self) orelse return 0;
    inst.emit(.closed);
    return 0;
}
