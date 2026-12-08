// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

pub const c = @import("webkit");
pub const background = @import("background.zig");

pub const Classes = struct { timer: [*:0]const u8, screen: [*:0]const u8 };

pub fn allowScreenRate(web_view: *c.WebKitWebView) void {
    const settings = c.webkit_web_view_get_settings(web_view);
    const features = c.webkit_settings_get_all_features() orelse return;
    defer c.webkit_feature_list_unref(features);
    var index: usize = 0;
    while (index < c.webkit_feature_list_get_length(features)) : (index += 1) {
        const feature = c.webkit_feature_list_get(features, index);
        const id = std.mem.span(c.webkit_feature_get_identifier(feature));
        if (std.mem.eql(u8, id, "PreferPageRenderingUpdatesNear60FPS")) {
            c.webkit_settings_set_feature_enabled(settings, feature, 0);
            return;
        }
    }
    _ = c.fprintf(c.stderr, "feature PreferPageRenderingUpdatesNear60FPS not found\n");
}

const TimerObserver = extern struct {
    parent: c.WPEScreenSyncObserver,
    lock: c.pthread_mutex_t,
    wake: c.pthread_cond_t,
    thread: c.pthread_t,
    period_ns: u64,
    active: bool,
    quit: bool,
    started: bool,
};

const SyncObserver = *const fn (?*c.WPEScreen) callconv(.c) ?*c.WPEScreenSyncObserver;

const timer_key = "zui-timer-sync-observer";
const default_refresh_mhz = 60_000;
var timer_class: [*:0]const u8 = "ZuiTimerSyncObserver";
var timer_type: c.GType = 0;
var timer_parent_class: ?*c.GObjectClass = null;
var platform_sync_observer: ?SyncObserver = null;

pub fn nowNs() u64 {
    var ts: c.struct_timespec = undefined;
    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &ts);
    return @as(u64, @intCast(ts.tv_sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.tv_nsec));
}

fn timerOf(observer: anytype) *TimerObserver {
    return @ptrCast(@alignCast(observer));
}

fn timerMain(arg: ?*anyopaque) callconv(.c) ?*anyopaque {
    const self = timerOf(arg.?);
    const class: *c.WPEScreenSyncObserverClass =
        @ptrCast(@alignCast(@as(*c.GTypeInstance, @ptrCast(self)).g_class));
    var next: u64 = 0;
    _ = c.pthread_mutex_lock(&self.lock);
    while (true) {
        while (!self.active and !self.quit) {
            _ = c.pthread_cond_wait(&self.wake, &self.lock);
            next = 0;
        }
        if (self.quit) break;
        const period = self.period_ns;
        _ = c.pthread_mutex_unlock(&self.lock);
        const now = nowNs();
        if (next == 0 or next + period < now) next = now;
        next += period;
        const deadline = c.struct_timespec{
            .tv_sec = @intCast(next / std.time.ns_per_s),
            .tv_nsec = @intCast(next % std.time.ns_per_s),
        };
        _ = c.clock_nanosleep(c.CLOCK_MONOTONIC, c.TIMER_ABSTIME, &deadline, null);
        _ = c.pthread_mutex_lock(&self.lock);
        if (!self.active or self.quit) continue;
        _ = c.pthread_mutex_unlock(&self.lock);
        class.sync.?(&self.parent);
        _ = c.pthread_mutex_lock(&self.lock);
    }
    _ = c.pthread_mutex_unlock(&self.lock);
    return null;
}

fn timerStart(observer: ?*c.WPEScreenSyncObserver) callconv(.c) void {
    const self = timerOf(observer.?);
    _ = c.pthread_mutex_lock(&self.lock);
    defer _ = c.pthread_mutex_unlock(&self.lock);
    self.active = true;
    if (!self.started) {
        self.started = c.pthread_create(&self.thread, null, timerMain, self) == 0;
        if (!self.started) _ = c.fprintf(c.stderr, "screen sync thread could not start\n");
    }
    _ = c.pthread_cond_signal(&self.wake);
}

fn timerStop(observer: ?*c.WPEScreenSyncObserver) callconv(.c) void {
    const self = timerOf(observer.?);
    _ = c.pthread_mutex_lock(&self.lock);
    self.active = false;
    _ = c.pthread_mutex_unlock(&self.lock);
}

fn timerFinalize(object: ?*c.GObject) callconv(.c) void {
    const self = timerOf(object.?);
    _ = c.pthread_mutex_lock(&self.lock);
    self.quit = true;
    _ = c.pthread_cond_signal(&self.wake);
    _ = c.pthread_mutex_unlock(&self.lock);
    if (self.started) _ = c.pthread_join(self.thread, null);
    _ = c.pthread_cond_destroy(&self.wake);
    _ = c.pthread_mutex_destroy(&self.lock);
    timer_parent_class.?.finalize.?(object);
}

fn timerClassInit(class: c.gpointer, _: c.gpointer) callconv(.c) void {
    timer_parent_class = @ptrCast(@alignCast(c.g_type_class_peek_parent(class)));
    const object_class: *c.GObjectClass = @ptrCast(@alignCast(class));
    object_class.finalize = timerFinalize;
    const observer_class: *c.WPEScreenSyncObserverClass = @ptrCast(@alignCast(class));
    observer_class.start = timerStart;
    observer_class.stop = timerStop;
}

fn timerInit(instance: [*c]c.GTypeInstance, _: c.gpointer) callconv(.c) void {
    const self = timerOf(instance);
    _ = c.pthread_mutex_init(&self.lock, null);
    _ = c.pthread_cond_init(&self.wake, null);
}

fn timerSetRate(self: *TimerObserver, screen: ?*c.WPEScreen) void {
    const millihertz = c.wpe_screen_get_refresh_rate(screen);
    const period: u64 = if (millihertz > 0)
        @intCast(@divTrunc(1_000_000_000_000, @as(i64, millihertz)))
    else
        std.time.ns_per_s / 60;
    _ = c.pthread_mutex_lock(&self.lock);
    self.period_ns = period;
    _ = c.pthread_mutex_unlock(&self.lock);
}

fn screenRateChanged(
    screen: ?*c.WPEScreen,
    _: ?*c.GParamSpec,
    observer: c.gpointer,
) callconv(.c) void {
    timerSetRate(timerOf(observer.?), screen);
}

fn knownRate(screen: ?*c.WPEScreen) void {
    const unknown = c.wpe_screen_get_refresh_rate(screen) < 1000;
    if (unknown) c.wpe_screen_set_refresh_rate(screen, default_refresh_mhz);
}

pub fn timerSyncObserver(screen: ?*c.WPEScreen) callconv(.c) ?*c.WPEScreenSyncObserver {
    knownRate(screen);
    if (c.g_object_get_data(@ptrCast(screen), timer_key)) |existing| {
        return @ptrCast(@alignCast(c.g_object_ref(existing)));
    }
    if (timer_type == 0) {
        timer_type = c.g_type_register_static_simple(
            c.wpe_screen_sync_observer_get_type(),
            timer_class,
            @intCast(@sizeOf(c.WPEScreenSyncObserverClass)),
            timerClassInit,
            @intCast(@sizeOf(TimerObserver)),
            timerInit,
            0,
        );
    }
    const self = timerOf(c.g_object_new(timer_type, null));
    timerSetRate(self, screen);
    _ = c.g_signal_connect_object(
        screen,
        "notify::refresh-rate",
        @ptrCast(&screenRateChanged),
        self,
        0,
    );
    c.g_object_set_data_full(@ptrCast(screen), timer_key, self, c.g_object_unref);
    return @ptrCast(@alignCast(c.g_object_ref(self)));
}

fn pacedSyncObserver(screen: ?*c.WPEScreen) callconv(.c) ?*c.WPEScreenSyncObserver {
    knownRate(screen);
    if (platform_sync_observer) |platform| {
        if (platform(screen)) |observer| return @ptrCast(@alignCast(c.g_object_ref(observer)));
    }
    return timerSyncObserver(screen);
}

pub fn paceScreens(screen_type: c.GType, timer_name: [*:0]const u8) void {
    timer_class = timer_name;
    const class: *c.WPEScreenClass = @ptrCast(@alignCast(c.g_type_class_ref(screen_type)));
    if (class.get_sync_observer == pacedSyncObserver) return;
    platform_sync_observer = class.get_sync_observer;
    class.get_sync_observer = pacedSyncObserver;
}

pub const RenderBuffer = *const fn (
    ?*c.WPEView,
    ?*c.WPEBuffer,
    [*c]const c.WPERectangle,
    c.guint,
    [*c][*c]c.GError,
) callconv(.c) c.gboolean;

var headless_screen: ?*c.WPEScreen = null;

fn headlessClassInit(class: c.gpointer, _: c.gpointer) callconv(.c) void {
    const screen_class: *c.WPEScreenClass = @ptrCast(@alignCast(class));
    screen_class.get_sync_observer = timerSyncObserver;
}

fn headlessCount(_: ?*c.WPEDisplay) callconv(.c) c.guint {
    return 1;
}

fn headlessDisplayScreen(_: ?*c.WPEDisplay, index: c.guint) callconv(.c) ?*c.WPEScreen {
    return if (index == 0) headless_screen else null;
}

fn headlessToplevelScreen(_: ?*c.WPEToplevel) callconv(.c) ?*c.WPEScreen {
    return headless_screen;
}

pub fn headlessScreen(
    classes: Classes,
    width: c_int,
    height: c_int,
    scale: f64,
    refresh_mhz: c_int,
    render: RenderBuffer,
) ?*c.WPEScreen {
    timer_class = classes.timer;
    const screen_type = c.g_type_register_static_simple(
        c.wpe_screen_get_type(),
        classes.screen,
        @sizeOf(c.WPEScreenClass),
        headlessClassInit,
        @sizeOf(c.WPEScreen),
        null,
        0,
    );
    const screen: ?*c.WPEScreen = @ptrCast(@alignCast(
        c.g_object_new(screen_type, "id", @as(c.guint, 1), @as(?*anyopaque, null)),
    ));
    c.wpe_screen_set_size(screen, width, height);
    c.wpe_screen_set_scale(screen, scale);
    c.wpe_screen_set_refresh_rate(screen, refresh_mhz);
    headless_screen = screen;
    const display_class: *c.WPEDisplayClass =
        @ptrCast(@alignCast(c.g_type_class_ref(c.wpe_display_headless_get_type())));
    display_class.get_n_screens = headlessCount;
    display_class.get_screen = headlessDisplayScreen;
    const toplevel_class: *c.WPEToplevelClass =
        @ptrCast(@alignCast(c.g_type_class_ref(c.wpe_toplevel_headless_get_type())));
    toplevel_class.get_screen = headlessToplevelScreen;
    const view_class: *c.WPEViewClass =
        @ptrCast(@alignCast(c.g_type_class_ref(c.wpe_view_headless_get_type())));
    view_class.render_buffer = render;
    return screen;
}

test "a headless screen takes its size and rate and keeps one timer sync observer" {
    const Probe = struct {
        fn refuse(
            _: ?*c.WPEView,
            _: ?*c.WPEBuffer,
            _: [*c]const c.WPERectangle,
            _: c.guint,
            _: [*c][*c]c.GError,
        ) callconv(.c) c.gboolean {
            return 0;
        }
    };
    const classes: Classes = .{ .timer = "ZuiTestTimerObserver", .screen = "ZuiTestScreen" };
    const screen = headlessScreen(classes, 640, 400, 2, 500, Probe.refuse).?;
    defer c.g_object_unref(screen);
    try std.testing.expectEqual(640, c.wpe_screen_get_width(screen));
    try std.testing.expectEqual(400, c.wpe_screen_get_height(screen));
    try std.testing.expectEqual(2, c.wpe_screen_get_scale(screen));
    const first = timerSyncObserver(screen).?;
    defer c.g_object_unref(first);
    try std.testing.expectEqual(default_refresh_mhz, c.wpe_screen_get_refresh_rate(screen));
    const second = timerSyncObserver(screen).?;
    defer c.g_object_unref(second);
    try std.testing.expect(first == second);
    try std.testing.expectEqual(std.time.ns_per_s / 60, timerOf(first).period_ns);
    std.testing.refAllDecls(background);
}
