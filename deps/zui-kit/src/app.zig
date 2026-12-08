// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const loop = @import("loop");
const types = @import("types.zig");
const tokens = @import("tokens.zig");
const units = @import("units.zig");
const features = @import("features.zig");
const window = @import("window/window.zig");
const dialog_module = @import("window/dialog.zig");
const paint = @import("paint/paint.zig");
const text_module = @import("text/text.zig");
const fonts = @import("text/fonts.zig");
const layout_module = @import("layout/layout.zig");
const interact_module = @import("interact/interact.zig");
const overlays = @import("overlays.zig");

const Allocator = std.mem.Allocator;
const log = std.log.scoped(.app);

pub const arena_keep: std.heap.ArenaAllocator.ResetMode = .{ .retain_with_limit = 16 * 1024 };
pub const frame_keep: std.heap.ArenaAllocator.ResetMode = .{ .retain_with_limit = 256 * 1024 };

pub const Error = loop.AddTimerError || loop.WatchError || loop.InitError || window.Error;

pub const CloseReason = enum { requested, failed };

pub const Style = struct {
    theme: tokens.Theme = tokens.dark_theme,
    look: tokens.Look = tokens.look.dark,
};

pub const MotionSetting = struct {
    reduced: bool = false,
    frame_rate: ?u32 = null,
};

pub const BackdropSetting = struct {
    translucent: bool = false,
    alpha: f32 = 1,
};

pub const Display = struct {
    motion: ?MotionSetting = null,
    font_family: ?[]const u8 = null,
    zoom: ?f32 = null,
    blur_scale: ?f32 = null,
    backdrop: ?BackdropSetting = null,
};

pub const Options = struct {
    window: window.Options,
    decoder: ?*paint.decoder.Queue = null,
    trace: bool = false,
    zoom: f32 = 1,
    fit_content: bool = false,
};

pub const DialogTarget = struct {
    scene: u32,
    node: []u8,
};

pub const Host = struct {
    context: *anyopaque,
    compose: *const fn (
        *anyopaque,
        Allocator,
        units.Rect,
        u64,
        *std.ArrayList(interact_module.Scene),
    ) Allocator.Error!void,
    style: *const fn (*anyopaque) ?Style,
    close: *const fn (*anyopaque, CloseReason) void,
    ready: ?*const fn (*anyopaque) void = null,
    resized: ?*const fn (*anyopaque, window.Size) void = null,
    outcome: ?*const fn (
        *anyopaque,
        u32,
        *const types.Node,
        interact_module.Outcome,
    ) void = null,
    edit: ?*const fn (*anyopaque, u32, []const u8, types.Input) void = null,
    key: ?*const fn (*anyopaque, Allocator, window.Key) bool = null,
    timed: ?*const fn (*anyopaque, i64) ?i64 = null,
    first_drawn: ?*const fn (*anyopaque) void = null,
    rest: ?*const fn (*anyopaque) void = null,
};

pub fn wallMs() i64 {
    if (builtin.os.tag == .windows) {
        const epoch = std.time.epoch.windows * (std.time.ns_per_s / 100);
        const ticks = std.os.windows.ntdll.RtlGetSystemTimePrecise() + epoch;
        return @intCast((@as(u64, @intCast(ticks)) * 100) / std.time.ns_per_ms);
    }
    var stamp: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.REALTIME, &stamp);
    return @as(i64, @intCast(stamp.sec)) * std.time.ms_per_s +
        @divTrunc(@as(i64, @intCast(stamp.nsec)), std.time.ns_per_ms);
}

pub const Driver = struct {
    gpa: Allocator,
    events: loop.EventLoop,
    host: Host,
    window: *window.Window = undefined,
    painter: *paint.Painter = undefined,
    text: *text_module.Text = undefined,
    layout: *layout_module.Layout = undefined,
    interact: *interact_module.Interact = undefined,
    pacer: units.FramePacer = .{},
    wake: *loop.Waker = undefined,
    wake_watcher: loop.Watcher = .{},
    decoder: ?*paint.decoder.Queue = null,
    decode_late: bool = false,
    frame_arena: std.heap.ArenaAllocator,
    event_arena: std.heap.ArenaAllocator,
    overlay_arena: std.heap.ArenaAllocator,
    tips: overlays.Tips = .{},
    overlay: ?overlays.Overlay = null,
    tip_tracker: overlays.TipTracker = .{},
    dialog: ?dialog_module.Dialog = null,
    dialog_target: ?DialogTarget = null,
    change_timer: loop.Timer = undefined,
    rest_timer: loop.Timer = undefined,
    ready: bool = false,
    hidden: bool = false,
    stale: bool = true,
    drawn: bool = false,
    reported: bool = false,
    trace: bool = false,
    closing: bool = false,
    blur_offered: bool = false,
    zoom: f32 = 1,
    fit_content: bool = false,

    pub fn open(
        d: *Driver,
        gpa: Allocator,
        events: loop.EventLoop,
        options: Options,
        host: Host,
    ) Error!void {
        const back = if (builtin.is_test) gpa else std.heap.page_allocator;
        d.* = .{
            .gpa = gpa,
            .events = events,
            .host = host,
            .decoder = options.decoder,
            .trace = options.trace,
            .zoom = options.zoom,
            .fit_content = options.fit_content,
            .frame_arena = .init(back),
            .event_arena = .init(back),
            .overlay_arena = .init(back),
            .dialog = dialog_module.Dialog.init(gpa, events),
        };
        errdefer {
            if (d.dialog) |*dlg| dlg.deinit();
            d.frame_arena.deinit();
            d.event_arena.deinit();
            d.overlay_arena.deinit();
        }
        d.change_timer = try events.addTimer(.init(d, timed));
        errdefer events.removeTimer(d.change_timer);
        d.rest_timer = try events.addTimer(.init(d, rest));
        errdefer events.removeTimer(d.rest_timer);
        d.wake = try loop.Waker.create(gpa);
        errdefer d.wake.release();
        try events.watch(&d.wake_watcher, d.wake.fd, .read, .init(d, decodeStep));
        errdefer events.unwatch(&d.wake_watcher);
        const sink: window.Sink = .{ .context = d, .event = onEventCb };
        d.window = try window.Window.open(gpa, events, options.window, sink);
    }

    pub fn close(d: *Driver) void {
        d.closing = true;
        if (d.ready) {
            d.interact.close();
            d.layout.close();
            d.text.close();
            d.painter.close();
            d.ready = false;
        }
        if (d.dialog) |*dlg| dlg.deinit();
        if (d.dialog_target) |target| {
            d.gpa.free(target.node);
            d.dialog_target = null;
        }
        d.window.close();
        d.events.removeTimer(d.change_timer);
        d.events.removeTimer(d.rest_timer);
        d.events.unwatch(&d.wake_watcher);
        const wref = loop.WakerRef.from(d.wake);
        d.wake.release();
        if (d.decoder) |q| {
            inline for (.{ &q.items, &q.done }) |list| {
                while (q.take(list, wref)) |ask| q.free(ask);
            }
        }
        d.frame_arena.deinit();
        d.event_arena.deinit();
        d.overlay_arena.deinit();
    }

    pub fn requestFrame(d: *Driver) void {
        if (d.ready and !d.hidden) {
            d.stale = true;
            d.window.requestFrame(0);
        }
    }

    pub fn closeOverlay(d: *Driver) void {
        if (d.overlay == null) return;
        d.overlay = null;
        d.stale = true;
        d.requestFrame();
    }

    pub fn hideWindow(d: *Driver) bool {
        if (d.ready) d.interact.close_asked = false;
        if (d.hidden) return false;
        d.hidden = true;
        d.drawn = false;
        d.reported = false;
        if (d.ready) d.interact.texts.trim(true);
        d.window.hide();
        return true;
    }

    pub fn showWindow(d: *Driver) void {
        if (!d.hidden) return;
        d.hidden = false;
        d.drawn = false;
        d.reported = false;
        d.stale = true;
        if (d.ready) {
            d.painter.canvas.target.stale = true;
            d.painter.canvas.target.whole = true;
        }
        d.window.show();
    }

    pub fn fitWindow(
        d: *Driver,
        list: []const types.Node,
        boxes: []const layout_module.Box,
    ) void {
        if (list.len == 0 or boxes.len < list.len) return;
        var fit: @Vector(2, f32) = .{ 0, 0 };
        for (boxes[1..], list[1..]) |b, n| if (n.parent == 0) {
            fit = .{ @max(fit[0], b.rect.x + b.rect.w), @max(fit[1], b.rect.y + b.rect.h) };
        };
        const padded = fit + @as(@Vector(2, f32), list[0].style.padding);
        const edge = @ceil(padded * @as(@Vector(2, f32), @splat(d.painter.zoom)));
        d.window.resize(@intFromFloat(edge[0]), @intFromFloat(edge[1]));
    }

    pub fn applyDisplay(d: *Driver, display: Display) bool {
        if (display.blur_scale) |sheen| if (sheen != d.painter.blur_scale) {
            d.painter.blur_scale = sheen;
            d.requestFrame();
        };
        if (display.motion) |pace| {
            if (pace.reduced != d.layout.reduced) d.requestFrame();
            d.layout.reduced = pace.reduced;
            d.painter.still = pace.reduced;
            d.pacer.setRate(pace.frame_rate);
        }
        var fonts_changed = false;
        if (display.font_family) |family| {
            fonts_changed = d.text.setFonts(family) catch |err| kept: {
                log.warn("fonts update deferred: {s}", .{@errorName(err)});
                break :kept false;
            };
        }
        if (display.zoom) |zoom| {
            d.zoom = zoom;
            if (d.ready and zoom != d.painter.zoom) {
                d.painter.zoom = zoom;
                d.onEvent(.{ .resize = d.window.size() });
            }
        }
        if (display.backdrop) |shown| {
            const asked = shown.translucent and shown.alpha < 1 and d.painter.shown.clear;
            d.blur_offered = d.window.blurBehind(asked);
            const alpha: f32 = if (asked) shown.alpha else 1;
            if (alpha != d.painter.backdrop) {
                d.painter.backdrop = alpha;
                d.requestFrame();
            }
        }
        return fonts_changed;
    }

    pub fn purgeDecode(d: *Driver) void {
        if (!d.ready) return;
        const q = d.decoder orelse return;
        const wref = loop.WakerRef.from(d.wake);
        while (q.take(&q.items, wref)) |ask| {
            d.interact.forget(ask.url);
            q.free(ask);
        }
    }

    pub fn openOptions(
        d: *Driver,
        scene: u32,
        list: []const types.Node,
        boxes: []const layout_module.Box,
        node: *const types.Node,
        opts: []const types.ChoiceOption,
        selected: ?[]const u8,
    ) void {
        const now = units.clock(.MONOTONIC);
        const r = overlays.anchorRect(d.layout, scene, list, boxes, node, now) orelse return;
        const a = d.overlay_arena.allocator();
        const theme = d.hostTheme() orelse tokens.dark_theme;
        const scr = d.layout.screen;
        const made = overlays.options(a, &theme, node, scene, r, scr, opts, selected);
        d.overlay = made catch null;
        d.stale = true;
        d.requestFrame();
    }

    pub fn choose(
        d: *Driver,
        scene: u32,
        node: *const types.Node,
        mode: types.FilePickerMode,
        save: ?types.FilePickerSave,
    ) void {
        const copy = d.gpa.dupe(u8, node.id) catch return;
        if (d.dialog_target) |old| d.gpa.free(old.node);
        d.dialog_target = .{ .scene = scene, .node = copy };
        if (d.dialog == null) d.dialog = dialog_module.Dialog.init(d.gpa, d.events);
        d.dialog.?.open(
            d.window,
            .{ .mode = mode, .save = save },
            .{ .context = d, .done = onChosen },
        );
    }

    pub fn rest(d: *Driver) void {
        _ = d.event_arena.reset(arena_keep);
        _ = d.painter.arena.reset(arena_keep);
        d.painter.pictureTrim(paint.picture_budget);
        d.interact.texts.trim(d.hidden);
        if (d.host.rest) |f| f(d.host.context);
    }

    pub fn timed(d: *Driver) void {
        const now = wallMs() + 1;
        var next: ?i64 = if (d.host.timed) |f| f(d.host.context, now) else null;
        const due = d.tip_tracker.due_ms != 0 and now >= d.tip_tracker.due_ms;
        const theme = if (due) d.hostTheme() else null;
        const changed = if (due) d.tip_tracker.poll(
            &d.tips,
            &d.overlay,
            d.interact,
            d.event_arena.allocator(),
            if (theme) |*th| th else null,
            now,
        ) else false;
        const tip_due = d.tip_tracker.due_ms;
        if (tip_due != 0) next = @min(next orelse tip_due, tip_due);
        if (next) |at| d.events.arm(d.change_timer, @intCast(@max(1, at - now)));
        if (changed) {
            d.stale = true;
            d.requestFrame();
        }
    }

    pub fn onEvent(d: *Driver, event: window.Event) void {
        switch (event) {
            .frame => |ns| d.frame(ns),
            .resize => |size| {
                if (!d.ready) d.openModules() catch return d.host.close(d.host.context, .failed);
                d.painter.resize(size);
                d.interact.event(d.event_arena.allocator(), event);
                if (d.host.resized) |f| f(d.host.context, size);
                d.window.draw_now = true;
                d.requestFrame();
            },
            .close => d.host.close(d.host.context, .requested),
            .disconnected => d.host.close(d.host.context, .failed),
            .token => |token| d.window.activate(if (token.len == 0) null else token),
            .appearance => |a| if (d.ready) {
                if (comptime features.active.glass) {
                    d.painter.setAccess(.{
                        .dark = a.dark,
                        .reduce_motion = a.reduce_motion,
                        .reduce_transparency = a.reduce_transparency,
                        .high_contrast = a.high_contrast,
                    });
                }
                d.stale = true;
                d.requestFrame();
            },
            else => if (d.ready) {
                _ = d.event_arena.reset(arena_keep);
                const scaled = overlays.scaleEvent(event, d.painter.zoom);
                if (overlays.outsidePress(d.overlay, d.interact, scaled)) {
                    d.window.draw_now = true;
                    return d.closeOverlay();
                }
                const arena = d.event_arena.allocator();
                d.interact.event(arena, scaled);
                if (d.interact.close_asked) return d.host.close(d.host.context, .requested);
                const prev_due = d.tip_tracker.due_ms;
                if (d.tip_tracker.noteInput(&d.overlay, d.interact, scaled, wallMs())) {
                    d.stale = true;
                    d.requestFrame();
                }
                if (d.tip_tracker.due_ms != prev_due) d.timed();
                const theme = d.hostTheme();
                if (overlays.stepLens(
                    &d.tips,
                    &d.overlay,
                    &d.tip_tracker,
                    d.interact,
                    arena,
                    if (theme) |*th| th else null,
                    scaled,
                    wallMs(),
                )) {
                    d.stale = true;
                    d.requestFrame();
                    d.timed();
                }
            },
        }
    }

    pub fn frame(d: *Driver, ns: u64) void {
        if (d.hidden or !d.ready) return d.window.presented(false);
        const style = d.host.style(d.host.context) orelse return d.window.presented(false);
        if (d.pacer.due(ns, d.interact.input_ns)) |wait_ns| {
            d.window.presented(false);
            return d.window.requestFrame(loop.ceilMs(wait_ns));
        }
        const begun = units.clock(.THREAD_CPUTIME_ID);
        const whole = d.stale or d.interact.stale;
        d.painter.shown.drawn = false;
        if (!d.interact.takeArrival() and !whole) return d.settle(d.interact.show(), begun, ns);
        d.interact.texts.trimLayouts(384);
        if (!whole) return d.settle(d.interact.paint(), begun, ns);
        d.stale = false;
        d.interact.stale = false;
        d.layout.stale = false;
        d.layout.due = false;
        d.layout.busy = false;
        _ = d.frame_arena.reset(frame_keep);
        d.interact.setScenes(&.{});
        if (d.overlay == null) _ = d.overlay_arena.reset(arena_keep);
        const arena = d.frame_arena.allocator();
        const area = d.painter.area;
        const f = d.interact.focus_ref;
        d.layout.mark(&d.layout.focus, if (f) |r| r.scene else 0, if (f) |r| r.id else null);
        d.layout.screen = area;
        d.layout.grid = style.look.grid;
        var scenes: std.ArrayList(interact_module.Scene) = .empty;
        d.host.compose(d.host.context, arena, area, ns, &scenes) catch {
            return d.window.presented(false);
        };
        if (d.interact.close_asked) return d.host.close(d.host.context, .requested);
        if (d.overlay) |*o| {
            o.boxes = d.layout.arrange(arena, .{
                .scene = o.scene,
                .list = o.list,
                .area = area,
                .now_ns = ns,
            });
            scenes.append(arena, .{
                .id = o.scene,
                .handler = null,
                .list = o.list,
                .boxes = o.boxes,
                .frames = d.layout.frames(o.scene),
            }) catch return d.window.presented(false);
        }
        d.interact.setScenes(scenes.items);
        if (d.fit_content and scenes.items.len != 0) {
            const root = scenes.items[0];
            if (root.id != overlays.scene_id) d.fitWindow(root.list, root.boxes);
        }
        d.painter.theme = style.theme;
        d.painter.look = style.look;
        const drawn = d.interact.paint();
        d.settle(drawn, begun, ns);
        d.timed();
        if (drawn and !d.reported) {
            d.drawn = true;
            d.reported = true;
            if (d.host.first_drawn) |cb| cb(d.host.context);
        }
    }

    fn hostTheme(d: *Driver) ?tokens.Theme {
        return if (d.host.style(d.host.context)) |st| st.theme else null;
    }

    fn retry(d: *Driver) bool {
        if (!d.painter.pending()) return false;
        if (!paint.decoder.enabled) return true;
        var keys: [8][]const u8 = undefined;
        d.interact.arrived(keys[0..d.painter.lateKeys(&keys)]);
        return true;
    }

    fn settle(d: *Driver, drawn: bool, begun: u64, ns: u64) void {
        d.window.presented(d.painter.shown.drawn);
        if (d.trace and drawn) {
            const cpu = units.clock(.THREAD_CPUTIME_ID) - begun;
            const gpu = d.painter.gpuTime();
            const counts = d.painter.counts();
            const now = units.clock(.MONOTONIC);
            const row = "frame\t{d}\t{d}\t{d}\t{d}\t{d}\t{d}\t{d}\n";
            std.debug.print(row, .{ cpu, gpu, ns, now, counts[0], counts[1], d.interact.input_ns });
        }
        d.painter.pictureTrim(paint.picture_budget);
        const late = d.decode_late;
        if (d.decoder) |q| {
            if (late and d.painter.canvas.atlas.textures.uploads.items.len < q.ready) d.wake.wake();
        }
        if (d.interact.texts.atlas.torn) d.interact.arrival = true;
        if (d.layout.due and !d.painter.moving()) d.stale = true;
        if (d.layout.busy) d.stale = true;
        const again = d.stale or d.interact.arrival or d.painter.moving();
        if (d.painter.shown.drawn or late) d.events.arm(d.rest_timer, 500);
        if (again or d.retry()) {
            d.window.requestFrame(0);
        } else if (!drawn) d.window.requestFrame(1);
    }

    fn openModules(d: *Driver) paint.Error!void {
        d.painter = try paint.Painter.open(d.gpa, d.trace, d.window);
        errdefer d.painter.close();
        d.painter.zoom = d.zoom;
        d.text = try text_module.Text.open(d.gpa, d.painter);
        errdefer d.text.close();
        d.layout = try layout_module.Layout.open(d.gpa, d.text);
        errdefer d.layout.close();
        const sink: interact_module.Sink = .{
            .context = d,
            .outcome = onOutcome,
            .key = onKey,
            .picture = onPicture,
        };
        const Interact = interact_module.Interact;
        d.interact = try Interact.open(d.gpa, d.window, d.painter, d.text, d.layout, sink);
        d.ready = true;
        d.interact.input_ns = units.clock(.MONOTONIC);
        for ([_][]const u8{ "en-US", "ja", "zh-CN" }) |loc| {
            for ([_]u16{ 400, 500, 600, 700 }) |w| _ = d.text.fonts.chain(&.{}, w, loc);
        }
        for ([_]u16{ 400, 500, 600 }) |w| _ = d.text.fonts.chain(tokens.font.mono, w, "en-US");
        d.rest();
        if (d.host.ready) |f| f(d.host.context);
    }

    fn onEventCb(context: *anyopaque, event: window.Event) void {
        const d: *Driver = @ptrCast(@alignCast(context));
        d.onEvent(event);
    }

    fn onOutcome(
        context: *anyopaque,
        scene: u32,
        node: *const types.Node,
        got: interact_module.Outcome,
    ) void {
        const d: *Driver = @ptrCast(@alignCast(context));
        if (scene == overlays.scene_id) {
            const o = d.overlay orelse return;
            defer d.closeOverlay();
            if (d.host.edit) |f| {
                f(d.host.context, o.anchor_scene, o.anchor_id, .{ .text = node.id });
            }
            return;
        }
        if (d.overlay != null) d.closeOverlay();
        switch (node.widget) {
            inline .choice, .menu => |c| for (d.interact.scenes) |sc| if (sc.id == scene) {
                d.openOptions(scene, sc.list, sc.boxes, node, c.options, c.selected);
                break;
            },
            .file_picker => |c| d.choose(scene, node, c.mode, c.save),
            else => {},
        }
        if (d.host.outcome) |f| f(d.host.context, scene, node, got);
    }

    fn onChosen(context: *anyopaque, paths: []const []const u8) void {
        const d: *Driver = @ptrCast(@alignCast(context));
        const target = d.dialog_target orelse return;
        d.dialog_target = null;
        defer d.gpa.free(target.node);
        if (d.closing) return;
        if (d.host.edit) |f| f(d.host.context, target.scene, target.node, .{ .paths = paths });
    }

    fn onKey(context: *anyopaque, k: window.Key) bool {
        const d: *Driver = @ptrCast(@alignCast(context));
        if (!k.down) return false;
        switch (overlays.handleKey(&d.overlay, d.interact, k)) {
            .close => {
                d.closeOverlay();
                return true;
            },
            .consumed => {
                d.requestFrame();
                return true;
            },
            .pick => |picked| {
                onOutcome(d, overlays.scene_id, picked, .{});
                return true;
            },
            .ignored => if (d.overlay) |o| if (!o.tip) return false,
        }
        if (d.host.key) |f| return f(d.host.context, d.event_arena.allocator(), k);
        return false;
    }

    fn decodeStep(d: *Driver, _: loop.Readiness) void {
        _ = d.wake.drain();
        if (d.closing or !d.ready or d.hidden) return;
        const q = d.decoder orelse return;
        var urls: [8][]const u8 = undefined;
        var count: usize = 0;
        const wref = loop.WakerRef.from(d.wake);
        while (count < urls.len) : (count += 1) {
            d.decode_late = d.painter.canvas.atlas.textures.uploads.items.len >= q.ready;
            if (d.decode_late) break;
            const ask = q.take(&q.done, wref) orelse break;
            ask.to.release();
            urls[count] = ask.url;
            if (ask.image) |image| d.painter.pictureAdopt(ask.url, image) catch {};
        }
        if (count == urls.len) d.wake.wake();
        if (count == 0) return;
        if (q.data) |data| data.wake();
        d.interact.arrived(urls[0..count]);
        for (urls[0..count]) |url| q.gpa.free(url);
        d.window.requestFrame(0);
    }

    fn onPicture(context: *anyopaque, _: u32, url: []const u8) bool {
        const d: *Driver = @ptrCast(@alignCast(context));
        const path = if (std.mem.startsWith(u8, url, "file://")) url[7..] else blk: {
            if (!std.fs.path.isAbsolute(url)) return true;
            break :blk url;
        };
        if (!paint.decoder.enabled or d.decoder == null) {
            d.painter.pictureLoad(url, .{ .file = path }) catch return false;
        }
        if (d.painter.pictureSize(url) != null) return true;
        const ok = if (builtin.os.tag == .linux) blk: {
            var z: [std.fs.max_path_bytes]u8 = undefined;
            const rc = std.os.linux.access(fonts.zero(&z, path), 0);
            break :blk path.len < z.len and std.os.linux.errno(rc) == .SUCCESS;
        } else !std.meta.isError(
            std.Io.Dir.cwd().access(std.Io.Threaded.global_single_threaded.io(), path, .{}),
        );
        if (!ok or !paint.decoder.enabled) return ok;
        const q = d.decoder orelse return ok;
        const wref = loop.WakerRef.from(d.wake);
        if (q.push(wref, url, url.len - path.len) catch null) |gone| {
            d.interact.forget(gone.url);
            q.free(gone);
        }
        return true;
    }
};

const fixtures = @import("fixtures.zig");

const StubHost = struct {
    styled: bool = true,
    next_ms: ?i64 = null,
    timed_hits: u32 = 0,
    closed: ?CloseReason = null,

    fn host(h: *StubHost) Host {
        return .{
            .context = h,
            .compose = compose,
            .style = style,
            .close = close,
            .timed = timed,
        };
    }

    fn compose(
        _: *anyopaque,
        _: Allocator,
        _: units.Rect,
        _: u64,
        _: *std.ArrayList(interact_module.Scene),
    ) Allocator.Error!void {}

    fn style(raw: *anyopaque) ?Style {
        const h: *StubHost = @ptrCast(@alignCast(raw));
        return if (h.styled) .{} else null;
    }

    fn close(raw: *anyopaque, reason: CloseReason) void {
        const h: *StubHost = @ptrCast(@alignCast(raw));
        h.closed = reason;
    }

    fn timed(raw: *anyopaque, now: i64) ?i64 {
        const h: *StubHost = @ptrCast(@alignCast(raw));
        if (h.next_ms) |at| if (at <= now) {
            h.timed_hits += 1;
            return null;
        };
        return h.next_ms;
    }
};

test "a press draws at once inside the frame gap, then frames wait; a press closes an overlay" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var clock: loop.ManualClock = .{};
    var events: loop.Loop = try .init(std.testing.allocator, .{ .clock = .{ .manual = &clock } });
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    const Canvas = @typeInfo(@FieldType(paint.Painter, "canvas")).pointer.child;
    const Target = @typeInfo(@FieldType(Canvas, "target")).pointer.child;
    var target: Target = .{ .device = undefined, .width = 1, .height = 1, .whole = false };
    var atlas: @typeInfo(@FieldType(Canvas, "atlas")).pointer.child = .{
        .gpa = a,
        .device = undefined,
        .textures = .{ .gpa = a, .raster = undefined },
    };
    var canvas: Canvas = .{
        .gpa = a,
        .target = &target,
        .pipelines = undefined,
        .size = undefined,
        .atlas = &atlas,
        .epoch_ns = units.clock(.MONOTONIC),
    };
    for (&canvas.scenes, 0..) |*scene, index| scene.* = .init(a, &atlas.textures, @intCast(index));
    for (&canvas.stores) |*store| store.buffer.handle = @ptrFromInt(std.heap.page_size_min);
    var painter: paint.Painter = .{
        .gpa = a,
        .canvas = &canvas,
        .scene = undefined,
        .arena = .init(a),
        .scale = 1,
        .trace = false,
    };
    var texts: text_module.Text = .{
        .gpa = a,
        .fonts = undefined,
        .atlas = .{ .gpa = a, .painter = &painter, .fonts = undefined },
        .scratch = .init(a),
        .buffer = undefined,
        .painter = &painter,
    };
    var lay: layout_module.Layout = .{ .gpa = a, .texts = undefined };
    var touch: interact_module.Interact = .{
        .gpa = a,
        .win = &win,
        .painter = &painter,
        .texts = &texts,
        .layout = &lay,
        .sink = undefined,
        .scenes = &.{},
    };
    var stub: StubHost = .{};
    var d: Driver = .{
        .gpa = a,
        .events = loop.EventLoop.from(&events),
        .host = stub.host(),
        .window = &win,
        .painter = &painter,
        .layout = &lay,
        .interact = &touch,
        .frame_arena = .init(a),
        .event_arena = .init(a),
        .overlay_arena = .init(a),
        .ready = true,
        .stale = false,
    };
    d.pacer.gap_ns = std.time.ns_per_s;
    d.pacer.at_ns = units.clock(.MONOTONIC);
    d.rest_timer = try d.events.addTimer(.init(&events, loop.Loop.stop));
    d.onEvent(.{ .press = .{ .x = 4, .y = 4, .button = 1 } });
    d.onEvent(.{ .release = .{ .x = 4, .y = 4, .button = 1 } });
    try std.testing.expect(!d.stale and win.draw_now);
    const inside_gap_ns = d.pacer.at_ns;
    try std.testing.expect(touch.input_ns > inside_gap_ns);
    touch.arrival = false;
    touch.stale = false;
    win.frame_wanted = false;
    d.frame(inside_gap_ns);
    try std.testing.expect(!win.frame_wanted);
    try std.testing.expectEqual(@max(inside_gap_ns, touch.input_ns), d.pacer.at_ns);
    d.frame(d.pacer.at_ns + std.time.ns_per_ms);
    try std.testing.expect(win.frame_wanted);
    try std.testing.expectEqual(touch.input_ns, d.pacer.at_ns);
    clock.advance(loop.ceilMs(d.pacer.gap_ns - std.time.ns_per_ms) * std.time.ns_per_ms - 1);
    try std.testing.expect(events.waitMs() == -1);
    clock.advance(1);
    try std.testing.expect(events.waitMs() == 0);
    var anchor = "menu".*;
    d.overlay = .{ .list = &.{}, .anchor_scene = 1, .anchor_id = &anchor };
    d.onEvent(.{ .press = .{ .x = 4, .y = 4, .button = 1 } });
    try std.testing.expect(d.overlay == null and win.frame_wanted and win.draw_now);
    const menu_ns = d.pacer.at_ns;
    d.stale = false;
    d.frame(menu_ns + 1);
    try std.testing.expect(d.pacer.at_ns > menu_ns);
    d.pacer.gap_ns = 4 * std.time.ns_per_ms;
    const slot_ns = d.pacer.at_ns + d.pacer.gap_ns;
    touch.arrival = false;
    d.frame(slot_ns + 1_600_000);
    try std.testing.expectEqual(slot_ns, d.pacer.at_ns);
    d.frame(slot_ns + 2_000_000);
    try std.testing.expectEqual(slot_ns, d.pacer.at_ns);
    touch.arrival = false;
    d.frame(slot_ns + 4_170_000);
    try std.testing.expectEqual(slot_ns + d.pacer.gap_ns, d.pacer.at_ns);
    const idle_ns = d.pacer.at_ns + std.time.ns_per_min;
    touch.arrival = false;
    d.frame(idle_ns);
    try std.testing.expectEqual(idle_ns - d.pacer.gap_ns, d.pacer.at_ns);
}

test "a frame that stops before it sets scenes keeps no scene in the arena it reset" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var events: loop.Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    var painter: paint.Painter = .{
        .gpa = a,
        .canvas = undefined,
        .scene = undefined,
        .arena = .init(a),
        .scale = 1,
        .trace = false,
    };
    var texts: text_module.Text = .{
        .gpa = a,
        .fonts = undefined,
        .atlas = .{ .gpa = a, .painter = &painter, .fonts = undefined },
        .scratch = .init(a),
        .buffer = undefined,
        .painter = &painter,
    };
    var lay: layout_module.Layout = .{ .gpa = a, .texts = undefined };
    const list = [_]types.Node{fixtures.button("b")};
    const boxes = [_]interact_module.Box{fixtures.box(0, 0, 40, 20, 0)};
    var touch: interact_module.Interact = .{
        .gpa = a,
        .win = &win,
        .painter = &painter,
        .texts = &texts,
        .layout = &lay,
        .sink = undefined,
        .scenes = &.{.{ .id = 1, .handler = null, .list = &list, .boxes = &boxes }},
    };
    var stub: StubHost = .{};
    var d: Driver = .{
        .gpa = a,
        .events = loop.EventLoop.from(&events),
        .host = stub.host(),
        .window = &win,
        .painter = &painter,
        .layout = &lay,
        .interact = &touch,
        .frame_arena = .init(std.testing.failing_allocator),
        .event_arena = .init(a),
        .overlay_arena = .init(a),
        .ready = true,
        .stale = true,
    };
    var anchor = "menu".*;
    d.overlay = .{ .list = &.{}, .anchor_scene = 1, .anchor_id = &anchor };
    touch.tip = .{ .id = 7, .text = "old" };
    d.frame(d.pacer.at_ns + d.pacer.gap_ns);
    try std.testing.expect(!d.stale and d.overlay != null);
    try std.testing.expectEqual(@as(usize, 0), touch.scenes.len);
    try std.testing.expectEqual(@as(usize, 0), touch.tip.text.len);
}

test "an option press opens a menu at least 168 px wide and asks for a whole frame" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var events: loop.Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    var lay: layout_module.Layout = .{ .gpa = a, .texts = undefined };
    var stub: StubHost = .{};
    var d: Driver = .{
        .gpa = a,
        .events = loop.EventLoop.from(&events),
        .host = stub.host(),
        .window = &win,
        .layout = &lay,
        .frame_arena = .init(a),
        .event_arena = .init(a),
        .overlay_arena = .init(a),
        .ready = true,
        .stale = false,
    };
    const list = [_]types.Node{fixtures.button("sort-choice")};
    const boxes = [_]layout_module.Box{fixtures.box(0, 0, 40, 20, 0)};
    const options = [_]types.ChoiceOption{.{ .id = "name", .label = "Name", .enabled = true }};
    d.openOptions(1, &list, &boxes, &list[0], &options, null);
    const shown = d.overlay orelse return error.TestUnexpectedResult;
    try std.testing.expect(!shown.tip and d.stale and win.frame_wanted);
    try std.testing.expect(shown.list[0].style.width.? >= 200);
}

test "a tooltip shows its text after the pointer rests and hides when the pointer leaves" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var events: loop.Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    var painter: paint.Painter = .{
        .gpa = a,
        .canvas = undefined,
        .scene = undefined,
        .arena = .init(a),
        .scale = 1,
        .trace = false,
    };
    var lay: layout_module.Layout = .{ .gpa = a, .texts = undefined };
    var list = [_]types.Node{fixtures.button("b")};
    list[0].tip = "Drag to resize";
    const boxes = [_]interact_module.Box{fixtures.box(0, 0, 40, 20, 0)};
    var touch: interact_module.Interact = .{
        .gpa = a,
        .win = &win,
        .painter = &painter,
        .texts = undefined,
        .layout = &lay,
        .sink = undefined,
        .scenes = &.{.{ .id = 1, .handler = null, .list = &list, .boxes = &boxes }},
    };
    var stub: StubHost = .{};
    var d: Driver = .{
        .gpa = a,
        .events = loop.EventLoop.from(&events),
        .host = stub.host(),
        .window = &win,
        .painter = &painter,
        .layout = &lay,
        .interact = &touch,
        .frame_arena = .init(a),
        .event_arena = .init(a),
        .overlay_arena = .init(a),
        .ready = true,
    };
    d.change_timer = try d.events.addTimer(.init(&d, Driver.timed));
    defer d.events.removeTimer(d.change_timer);
    d.onEvent(.{ .motion = .{ .x = 10, .y = 10 } });
    try std.testing.expect(d.overlay == null and d.tip_tracker.due_ms > wallMs());
    d.timed();
    try std.testing.expect(d.overlay == null);
    d.tip_tracker.due_ms = wallMs();
    d.timed();
    const shown = d.overlay orelse return error.TestUnexpectedResult;
    try std.testing.expect(shown.tip);
    try std.testing.expectEqualStrings("Drag to resize", shown.list[1].label);
    d.onEvent(.{ .motion = .{ .x = 12, .y = 11 } });
    try std.testing.expect(d.overlay != null);
    d.onEvent(.leave);
    try std.testing.expect(
        d.overlay == null and d.tip_tracker.due_ms == 0 and d.tip_tracker.id == 0,
    );
}

test "timed merges host wake with tooltip timer and purgeDecode drops queued asks" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var events: loop.Loop = try .init(gpa, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    const wake = try loop.Waker.create(gpa);
    defer wake.release();
    var q: paint.decoder.Queue = .{ .gpa = gpa };
    defer {
        for ([_]*std.ArrayList(paint.decoder.Ask){ &q.items, &q.done }) |list| {
            while (q.take(list, null)) |ask| q.free(ask);
            list.deinit(gpa);
        }
    }
    var touch: interact_module.Interact = .{
        .gpa = gpa,
        .win = &win,
        .painter = undefined,
        .texts = undefined,
        .layout = undefined,
        .sink = undefined,
    };
    defer {
        var it = touch.asked.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        touch.asked.deinit(gpa);
    }
    var stub: StubHost = .{};
    var d: Driver = .{
        .gpa = gpa,
        .events = loop.EventLoop.from(&events),
        .host = stub.host(),
        .window = &win,
        .interact = &touch,
        .wake = wake,
        .decoder = &q,
        .frame_arena = .init(a),
        .event_arena = .init(a),
        .overlay_arena = .init(a),
        .ready = true,
    };
    d.change_timer = try d.events.addTimer(.init(&d, Driver.timed));
    defer d.events.removeTimer(d.change_timer);
    const delay = d.tip_tracker.delay_ms;
    stub.next_ms = wallMs() + 5_000;
    d.tip_tracker.due_ms = wallMs() + delay;
    d.timed();
    try std.testing.expect(events.waitMs() <= delay);
    d.tip_tracker.due_ms = 0;
    d.timed();
    try std.testing.expectEqual(@as(u32, 0), stub.timed_hits);
    try std.testing.expect(events.waitMs() > delay);
    stub.next_ms = wallMs();
    d.timed();
    try std.testing.expectEqual(@as(u32, 1), stub.timed_hits);
    const wref = loop.WakerRef.from(wake);
    try std.testing.expect(try q.push(wref, "/images/one.png", 0) == null);
    try touch.asked.put(gpa, try gpa.dupe(u8, "/images/one.png"), false);
    d.purgeDecode();
    try std.testing.expectEqual(@as(usize, 0), q.items.items.len);
    try std.testing.expect(!touch.asked.contains("/images/one.png"));
}

test "hideWindow, showWindow, and applyDisplay update visibility, pacing, and backdrop" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var events: loop.Loop = try .init(std.testing.allocator, .{});
    defer events.deinit();
    var win: window.Window = undefined;
    try fixtures.idleWindow(&win, &events);
    if (@hasField(window.Window, "effects")) win.effects = @ptrFromInt(64);
    var painter: paint.Painter = .{
        .gpa = a,
        .canvas = undefined,
        .scene = undefined,
        .arena = .init(a),
        .scale = 1,
        .trace = false,
    };
    var lay: layout_module.Layout = .{ .gpa = a, .texts = undefined };
    var stub: StubHost = .{};
    var d: Driver = .{
        .gpa = a,
        .events = loop.EventLoop.from(&events),
        .host = stub.host(),
        .window = &win,
        .painter = &painter,
        .layout = &lay,
        .frame_arena = .init(a),
        .event_arena = .init(a),
        .overlay_arena = .init(a),
    };
    painter.shown.clear = true;
    if (@hasField(window.Window, "blur_offered")) win.blur_offered = true;
    if (@hasField(window.Window, "blur_asked")) win.blur_asked = true;
    if (@hasField(window.Window, "effect")) win.effect = @ptrFromInt(64);
    _ = d.applyDisplay(.{
        .motion = .{ .reduced = true, .frame_rate = 60 },
        .blur_scale = 1.5,
        .backdrop = .{ .translucent = true, .alpha = 0.75 },
    });
    try std.testing.expect(lay.reduced and painter.still);
    try std.testing.expectEqual(@as(u64, std.time.ns_per_s / 60), d.pacer.gap_ns);
    try std.testing.expectEqual(@as(f32, 1.5), painter.blur_scale);
    try std.testing.expectEqual(@as(f32, 0.75), painter.backdrop);
    if (@hasField(window.Window, "hidden")) {
        d.drawn = true;
        d.reported = true;
        try std.testing.expect(d.hideWindow());
        try std.testing.expect(!d.hideWindow());
        try std.testing.expect(d.hidden and win.hidden and !d.drawn and !d.reported);
        d.showWindow();
        try std.testing.expect(!d.hidden and !win.hidden and d.stale);
    }
}
