// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");

pub const Id = ?*anyopaque;
pub const Sel = ?*anyopaque;
pub const Point = extern struct { x: f64 = 0, y: f64 = 0 };
pub const Rect = extern struct { origin: Point = .{}, size: Point = .{} };
pub const nothing: Id = null;
const stret = builtin.cpu.arch == .x86_64;
const Message = *const fn () callconv(.c) void;

pub const Runtime = struct {
    objc_getClass: *const fn ([*:0]const u8) callconv(.c) Id,
    sel_registerName: *const fn ([*:0]const u8) callconv(.c) Sel,
    objc_msgSend: Message,
    objc_msgSend_stret: if (stret) Message else void,
    objc_allocateClassPair: *const fn (Id, [*:0]const u8, usize) callconv(.c) Id,
    objc_registerClassPair: *const fn (Id) callconv(.c) void,
    class_addMethod: *const fn (Id, Sel, *const anyopaque, [*:0]const u8) callconv(.c) u8,
    class_addIvar: *const fn (Id, [*:0]const u8, usize, u8, [*:0]const u8) callconv(.c) u8,
    class_getInstanceVariable: *const fn (Id, [*:0]const u8) callconv(.c) ?*anyopaque,
    ivar_getOffset: *const fn (?*anyopaque) callconv(.c) isize,
    objc_autoreleasePoolPush: *const fn () callconv(.c) ?*anyopaque,
    objc_autoreleasePoolPop: *const fn (?*anyopaque) callconv(.c) void,
};

const graphics = "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics";
const foundation = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation";

const libraries = [_][:0]const u8{
    "/usr/lib/libobjc.A.dylib",
    "/System/Library/Frameworks/AppKit.framework/AppKit",
    "/System/Library/Frameworks/QuartzCore.framework/QuartzCore",
};

var runtime: ?Runtime = null;

pub fn bind(comptime T: type, library: *std.DynLib) ?T {
    var table: T = undefined;
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types) |name, F| {
        if (F == void) continue;
        @field(table, name) = library.lookup(F, name) orelse return null;
    }
    return table;
}

pub fn load() error{Unavailable}!*const Runtime {
    if (runtime) |*rt| return rt;
    var library = std.DynLib.open(libraries[0]) catch return error.Unavailable;
    for (libraries[1..]) |path| _ = std.DynLib.open(path) catch return error.Unavailable;
    runtime = bind(Runtime, &library) orelse return error.Unavailable;
    return &runtime.?;
}

pub fn subclass(
    base: [*:0]const u8,
    name: [*:0]const u8,
    methods: anytype,
) error{Unavailable}!usize {
    const rt = try load();
    const parent = rt.objc_getClass(base) orelse return error.Unavailable;
    const class = rt.objc_allocateClassPair(parent, name, 0) orelse return error.Unavailable;
    const alignment = std.math.log2(@alignOf(usize));
    _ = rt.class_addIvar(class, "owner", @sizeOf(usize), alignment, "^v");
    inline for (methods) |entry| {
        _ = rt.class_addMethod(class, rt.sel_registerName(entry[0]), @ptrCast(entry[1]), entry[2]);
    }
    rt.objc_registerClassPair(class);
    return @intCast(rt.ivar_getOffset(rt.class_getInstanceVariable(class, "owner")));
}

pub fn slot(comptime T: type, object: Id, offset: usize) *?*T {
    return @ptrFromInt(@intFromPtr(object.?) + offset);
}

pub fn classOf(name: [*:0]const u8) Id {
    return runtime.?.objc_getClass(name);
}

pub fn send(comptime R: type, target: Id, name: [*:0]const u8, args: anytype) R {
    const rt = &runtime.?;
    const params = [_]type{ Id, Sel } ++ @typeInfo(@TypeOf(args)).@"struct".field_types;
    const F = @Fn(params, &@splat(.{}), R, .{ .@"callconv" = .c });
    const call: *const F = @ptrCast(rt.objc_msgSend);
    return @call(.auto, call, .{ target, rt.sel_registerName(name) } ++ args);
}

pub fn rect(target: Id, name: [*:0]const u8) Rect {
    if (!stret) return send(Rect, target, name, .{});
    const rt = &runtime.?;
    var out: Rect = undefined;
    const call: *const fn (*Rect, Id, Sel) callconv(.c) void = @ptrCast(rt.objc_msgSend_stret);
    call(&out, target, rt.sel_registerName(name));
    return out;
}

pub fn string(text: []const u8) Id {
    const made = send(Id, classOf("NSString"), "alloc", .{});
    return send(Id, made, "initWithBytes:length:encoding:", .{ text.ptr, text.len, @as(usize, 4) });
}

pub fn utf8(object: Id) []const u8 {
    const text = send(?[*:0]const u8, object, "UTF8String", .{}) orelse return "";
    return std.mem.span(text);
}

pub const App = struct {
    app: Id,
    mode: Id,
    past: Id,
    windows: usize = 0,
    others: usize = 0,
    route: ?*const fn (event: Id, kind: usize) bool = null,

    fn settle(app: *App) void {
        const policy: isize = if (app.windows > 0) 0 else 1;
        _ = send(u8, app.app, "setActivationPolicy:", .{policy});
    }

    fn pump(app: *App) void {
        const rt = &runtime.?;
        const pool = rt.objc_autoreleasePoolPush();
        defer rt.objc_autoreleasePoolPop(pool);
        const any: usize = std.math.maxInt(usize);
        const next = "nextEventMatchingMask:untilDate:inMode:dequeue:";
        while (send(Id, app.app, next, .{ any, app.past, app.mode, @as(u8, 1) })) |event| {
            const kind = send(usize, event, "type", .{});
            const taken = if (app.route) |route| route(event, kind) else false;
            if (!taken) send(void, app.app, "sendEvent:", .{event});
        }
        if (app.route) |route| _ = route(nothing, 0);
    }
};

var shared_app: ?App = null;

pub fn session() bool {
    var quartz = std.DynLib.open(graphics) catch return false;
    var core = std.DynLib.open(foundation) catch return false;
    const Copy = *const fn () callconv(.c) ?*anyopaque;
    const copy = quartz.lookup(Copy, "CGSessionCopyCurrentDictionary") orelse return false;
    const Release = *const fn (*anyopaque) callconv(.c) void;
    const free = core.lookup(Release, "CFRelease") orelse return false;
    free(copy() orelse return false);
    return true;
}

pub fn application() error{Unavailable}!*App {
    if (shared_app) |*app| return app;
    if (!session()) return error.Unavailable;
    _ = try load();
    const made = send(Id, classOf("NSApplication"), "sharedApplication", .{});
    const app = made orelse return error.Unavailable;
    send(void, app, "finishLaunching", .{});
    const past = send(Id, send(Id, classOf("NSDate"), "distantPast", .{}), "retain", .{});
    shared_app = .{ .app = app, .mode = string("kCFRunLoopDefaultMode"), .past = past };
    return &shared_app.?;
}

pub fn join(events: anytype, window: bool) error{Unavailable}!*App {
    const app = try application();
    if (window) app.windows += 1 else app.others += 1;
    app.settle();
    const T = @TypeOf(events);
    if (@typeInfo(T) == .@"struct" and @hasDecl(T, "setOnMessage")) {
        events.setOnMessage(.init(app, App.pump));
    } else {
        events.on_message = .init(app, App.pump);
    }
    return app;
}

pub fn leave(app: *App, events: anytype, window: bool) void {
    if (window) app.windows -= 1 else app.others -= 1;
    app.settle();
    if (app.windows + app.others == 0) {
        const T = @TypeOf(events);
        if (@typeInfo(T) == .@"struct" and @hasDecl(T, "setOnMessage")) {
            events.setOnMessage(null);
        } else {
            events.on_message = null;
        }
    }
}

pub const Block = extern struct {
    isa: *const anyopaque,
    flags: c_int,
    reserved: c_int = 0,
    invoke: *const anyopaque,
    descriptor: *const BlockDescriptor,
};

const BlockDescriptor = extern struct {
    reserved: c_ulong = 0,
    size: c_ulong = @sizeOf(Block),
    signature: [*:0]const u8,
    layout: ?[*:0]const u8 = null,
};

extern "c" const _NSConcreteGlobalBlock: [32]?*anyopaque;
extern "c" const _NSConcreteStackBlock: [32]?*anyopaque;
extern "c" fn _Block_object_assign(to: *anyopaque, object: *const anyopaque, flags: c_int) void;
extern "c" fn _Block_object_dispose(object: *const anyopaque, flags: c_int) void;
const global_with_signature: c_int = (1 << 28) | (1 << 30);
const helpers_with_signature: c_int = (1 << 25) | (1 << 30);
const field_is_object: c_int = 3;

pub fn block(comptime invoke: anytype, comptime signature: [:0]const u8) Id {
    const Literal = struct {
        const descriptor: BlockDescriptor = .{ .signature = signature };
        const value: Block = .{
            .isa = &_NSConcreteGlobalBlock,
            .flags = global_with_signature,
            .invoke = @ptrCast(invoke),
            .descriptor = &descriptor,
        };
    };
    return @constCast(&Literal.value);
}

pub const Holding = extern struct {
    isa: *const anyopaque,
    flags: c_int,
    reserved: c_int = 0,
    invoke: *const anyopaque,
    descriptor: *const HoldingDescriptor,
    object: Id,
};

const HoldingDescriptor = extern struct {
    reserved: c_ulong = 0,
    size: c_ulong = @sizeOf(Holding),
    copy: *const fn (*Holding, *const Holding) callconv(.c) void,
    dispose: *const fn (*Holding) callconv(.c) void,
    signature: [*:0]const u8,
    layout: ?[*:0]const u8 = null,
};

fn copyHeld(destination: *Holding, source: *const Holding) callconv(.c) void {
    _Block_object_assign(@ptrCast(&destination.object), source.object.?, field_is_object);
}

fn disposeHeld(literal: *Holding) callconv(.c) void {
    _Block_object_dispose(literal.object.?, field_is_object);
}

pub fn holding(comptime invoke: anytype, comptime signature: [:0]const u8, object: Id) Holding {
    const Static = struct {
        const descriptor: HoldingDescriptor = .{
            .copy = &copyHeld,
            .dispose = &disposeHeld,
            .signature = signature,
        };
    };
    return .{
        .isa = &_NSConcreteStackBlock,
        .flags = helpers_with_signature,
        .invoke = @ptrCast(invoke),
        .descriptor = &Static.descriptor,
        .object = object,
    };
}

const Work = *const fn (?*anyopaque) callconv(.c) void;

extern "c" var _dispatch_main_q: u8;
extern "c" fn dispatch_async_f(queue: *anyopaque, context: ?*anyopaque, work: Work) void;
extern "c" fn dispatch_sync_f(queue: *anyopaque, context: ?*anyopaque, work: Work) void;
extern "c" fn pthread_main_np() c_int;

pub fn onMain(context: ?*anyopaque, comptime work: fn (?*anyopaque) void, wait: bool) void {
    const run = struct {
        fn call(given: ?*anyopaque) callconv(.c) void {
            const rt = load() catch return;
            const pool = rt.objc_autoreleasePoolPush();
            defer rt.objc_autoreleasePoolPop(pool);
            work(given);
        }
    }.call;
    if (pthread_main_np() != 0) return run(context);
    const queue: *anyopaque = &_dispatch_main_q;
    if (wait) dispatch_sync_f(queue, context, run) else dispatch_async_f(queue, context, run);
}
