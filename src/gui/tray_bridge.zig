// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const zui_kit = @import("zui_kit");
const core = @import("core");
const loop = core.loop;

pub const TrayAction = enum {
    toggle_pause,
    next_wallpaper,
    prev_wallpaper,
    rescan,
    open_settings,
    show_window,
    quit,
};

var g_icon_mu: std.Io.Mutex = .init;
var g_icon_io: ?std.Io = null;
var g_icon_rgba: ?[]u8 = null;
var g_icon_w: u32 = 0;
var g_icon_h: u32 = 0;

pub fn setAppIconPremul(gpa: std.mem.Allocator, io: std.Io, premul_rgba: []const u8, w: u32, h: u32) void {
    const need: usize = @as(usize, w) * @as(usize, h) * 4;
    if (w == 0 or h == 0 or premul_rgba.len < need) return;
    const straight = gpa.alloc(u8, need) catch return;
    var i: usize = 0;
    while (i + 3 < need) : (i += 4) {
        const a: u32 = premul_rgba[i + 3];
        if (a == 0) {
            straight[i] = 0;
            straight[i + 1] = 0;
            straight[i + 2] = 0;
            straight[i + 3] = 0;
        } else if (a == 255) {
            straight[i] = premul_rgba[i];
            straight[i + 1] = premul_rgba[i + 1];
            straight[i + 2] = premul_rgba[i + 2];
            straight[i + 3] = 255;
        } else {
            straight[i] = @intCast(@min(@as(u32, 255), (@as(u32, premul_rgba[i]) * 255 + a / 2) / a));
            straight[i + 1] = @intCast(@min(@as(u32, 255), (@as(u32, premul_rgba[i + 1]) * 255 + a / 2) / a));
            straight[i + 2] = @intCast(@min(@as(u32, 255), (@as(u32, premul_rgba[i + 2]) * 255 + a / 2) / a));
            straight[i + 3] = @intCast(a);
        }
    }
    g_icon_mu.lockUncancelable(io);
    defer g_icon_mu.unlock(io);
    if (g_icon_rgba) |old| gpa.free(old);
    g_icon_io = io;
    g_icon_rgba = straight;
    g_icon_w = w;
    g_icon_h = h;
}

pub fn clearAppIcon(gpa: std.mem.Allocator, io: std.Io) void {
    g_icon_mu.lockUncancelable(io);
    defer g_icon_mu.unlock(io);
    if (g_icon_rgba) |old| gpa.free(old);
    g_icon_rgba = null;
    g_icon_w = 0;
    g_icon_h = 0;
    g_icon_io = null;
}

fn renderTrayIcon(width: u32, height: u32, pixels: []u8) void {
    if (width == 0 or height == 0 or pixels.len < @as(usize, width) * @as(usize, height) * 4) return;
    if (g_icon_io) |io| {
        g_icon_mu.lockUncancelable(io);
        defer g_icon_mu.unlock(io);
        if (g_icon_rgba) |src| {
            scaleBilinearRgba(src, g_icon_w, g_icon_h, width, height, pixels);
            return;
        }
    }
    renderFallbackSakuraIcon(width, height, pixels);
}

fn scaleBilinearRgba(src: []const u8, sw: u32, sh: u32, dw: u32, dh: u32, dst: []u8) void {
    if (sw == 0 or sh == 0 or dw == 0 or dh == 0) return;
    for (0..dh) |dy| {
        const sy_f = (@as(f32, @floatFromInt(dy)) + 0.5) * @as(f32, @floatFromInt(sh)) / @as(f32, @floatFromInt(dh)) - 0.5;
        const y0_f = @floor(@max(0.0, sy_f));
        const y0: u32 = @min(sh - 1, @as(u32, @intFromFloat(y0_f)));
        const y1: u32 = @min(sh - 1, y0 + 1);
        const ty = std.math.clamp(sy_f - y0_f, 0.0, 1.0);
        for (0..dw) |dx| {
            const sx_f = (@as(f32, @floatFromInt(dx)) + 0.5) * @as(f32, @floatFromInt(sw)) / @as(f32, @floatFromInt(dw)) - 0.5;
            const x0_f = @floor(@max(0.0, sx_f));
            const x0: u32 = @min(sw - 1, @as(u32, @intFromFloat(x0_f)));
            const x1: u32 = @min(sw - 1, x0 + 1);
            const tx = std.math.clamp(sx_f - x0_f, 0.0, 1.0);

            const p00 = (@as(usize, y0) * sw + x0) * 4;
            const p10 = (@as(usize, y0) * sw + x1) * 4;
            const p01 = (@as(usize, y1) * sw + x0) * 4;
            const p11 = (@as(usize, y1) * sw + x1) * 4;
            const out_i = (dy * dw + dx) * 4;

            const w00 = (1.0 - tx) * (1.0 - ty);
            const w10 = tx * (1.0 - ty);
            const w01 = (1.0 - tx) * ty;
            const w11 = tx * ty;
            for (0..4) |c| {
                const v = @as(f32, @floatFromInt(src[p00 + c])) * w00 +
                    @as(f32, @floatFromInt(src[p10 + c])) * w10 +
                    @as(f32, @floatFromInt(src[p01 + c])) * w01 +
                    @as(f32, @floatFromInt(src[p11 + c])) * w11;
                dst[out_i + c] = @intFromFloat(std.math.clamp(@round(v), 0.0, 255.0));
            }
        }
    }
}

fn renderFallbackSakuraIcon(width: u32, height: u32, pixels: []u8) void {
    const fw: f32 = @floatFromInt(width);
    const fh: f32 = @floatFromInt(height);
    for (0..height) |py| {
        const ny = (@as(f32, @floatFromInt(py)) + 0.5) / fh;
        for (0..width) |px| {
            const nx = (@as(f32, @floatFromInt(px)) + 0.5) / fw;
            const idx = (py * width + px) * 4;
            // Rounded square SDF in normalized [0, 1] space
            const cx = @abs(nx - 0.5) - 0.24;
            const cy = @abs(ny - 0.5) - 0.24;
            const sd = @sqrt(@max(cx, 0.0) * @max(cx, 0.0) + @max(cy, 0.0) * @max(cy, 0.0)) + @min(@max(cx, cy), 0.0) - 0.22;
            if (sd > 0.02) {
                pixels[idx] = 0;
                pixels[idx + 1] = 0;
                pixels[idx + 2] = 0;
                pixels[idx + 3] = 0;
                continue;
            }
            const t = std.math.clamp((nx + ny) * 0.5, 0.0, 1.0);
            var r: f32 = 28.0 + t * 190.0;
            var g: f32 = 27.0 + t * 68.0;
            var b: f32 = 84.0 + t * 88.0;
            // Play triangle cutout in center
            if (nx >= 0.36 and nx <= 0.72) {
                const tri_frac = (nx - 0.36) / 0.36;
                const half_h = 0.22 * (1.0 - tri_frac);
                if (@abs(ny - 0.5) <= half_h) {
                    r = 252.0;
                    g = 236.0;
                    b = 248.0;
                }
            }
            const edge_alpha = std.math.clamp((0.02 - sd) / 0.04, 0.0, 1.0);
            pixels[idx] = @intFromFloat(std.math.clamp(r, 0.0, 255.0));
            pixels[idx + 1] = @intFromFloat(std.math.clamp(g, 0.0, 255.0));
            pixels[idx + 2] = @intFromFloat(std.math.clamp(b, 0.0, 255.0));
            pixels[idx + 3] = @intFromFloat(std.math.clamp(edge_alpha * 255.0, 0.0, 255.0));
        }
    }
}

pub const TrayBridge = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    wake_fd: i32,
    mu: std.Io.Mutex = .init,
    actions: [16]TrayAction = undefined,
    action_count: usize = 0,
    stop_req: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    paused: bool = false,
    lang: core.locale.Lang = .en,
    dirty_tip: bool = false,
    tip_title_buf: [64]u8 = @splat(0),
    tip_title_len: usize = 0,
    tip_detail_buf: [128]u8 = @splat(0),
    tip_detail_len: usize = 0,
    bus_name_buf: [96]u8 = @splat(0),
    bus_name_len: usize = 0,
    kit_waker: ?*zui_kit.loop.Waker = null,
    thread: ?std.Thread = null,

    pub fn spawn(gpa: std.mem.Allocator, io: std.Io, lang: core.locale.Lang) !*TrayBridge {
        const tb = try gpa.create(TrayBridge);
        errdefer gpa.destroy(tb);
        const efd = try loop.eventCreate();
        errdefer _ = linux.close(efd);
        tb.* = .{
            .gpa = gpa,
            .io = io,
            .wake_fd = efd,
            .lang = lang,
        };
        const bname = std.fmt.bufPrint(&tb.bus_name_buf, "io.github.suluoMISS.Liuguang.Tray.p{d}", .{linux.getpid()}) catch "io.github.suluoMISS.Liuguang.Tray";
        tb.bus_name_len = bname.len;
        const init_title = if (lang == .zh) "流光 Liuguang" else "Liuguang";
        tb.tip_title_len = core.pathguard.copyToBuf(&tb.tip_title_buf, init_title);
        const init_detail = if (lang == .zh) "动态壁纸控制面板" else "Live Wallpaper Control Panel";
        tb.tip_detail_len = core.pathguard.copyToBuf(&tb.tip_detail_buf, init_detail);
        tb.thread = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, runThread, .{tb});
        return tb;
    }

    pub fn deinit(self: *TrayBridge) void {
        self.stop_req.store(true, .release);
        self.mu.lockUncancelable(self.io);
        if (self.kit_waker) |w| w.wake();
        self.mu.unlock(self.io);
        if (self.thread) |t| t.join();
        clearAppIcon(self.gpa, self.io);
        _ = linux.close(self.wake_fd);
        self.gpa.destroy(self);
    }

    pub fn updateStatus(self: *TrayBridge, paused: bool, lang: core.locale.Lang, current_media: ?[]const u8, fps: f64) void {
        self.mu.lockUncancelable(self.io);
        defer self.mu.unlock(self.io);
        var changed = self.paused != paused or self.lang != lang;
        self.paused = paused;
        self.lang = lang;

        var title_tmp: [64]u8 = @splat(0);
        const title_s = if (lang == .zh) "流光 Liuguang" else "Liuguang";
        const tlen = core.pathguard.copyToBuf(&title_tmp, title_s);

        var detail_tmp: [128]u8 = @splat(0);
        const detail_s = if (paused)
            (if (lang == .zh) "已暂停" else "Paused")
        else if (current_media) |m| blk: {
            const base = std.fs.path.basename(m);
            if (fps > 0.5) {
                break :blk std.fmt.bufPrint(&detail_tmp, "{s} ({d:.0} fps)", .{ base, fps }) catch base;
            }
            break :blk base;
        } else (if (lang == .zh) "正在等待媒体" else "Idle");
        const dlen = core.pathguard.copyToBuf(&detail_tmp, detail_s);

        if (tlen != self.tip_title_len or !std.mem.eql(u8, self.tip_title_buf[0..self.tip_title_len], title_tmp[0..tlen])) {
            self.tip_title_len = core.pathguard.copyToBuf(&self.tip_title_buf, title_tmp[0..tlen]);
            changed = true;
        }
        if (dlen != self.tip_detail_len or !std.mem.eql(u8, self.tip_detail_buf[0..self.tip_detail_len], detail_tmp[0..dlen])) {
            self.tip_detail_len = core.pathguard.copyToBuf(&self.tip_detail_buf, detail_tmp[0..dlen]);
            changed = true;
        }
        if (changed) {
            self.dirty_tip = true;
            if (self.kit_waker) |w| w.wake();
        }
    }

    pub fn drainActions(self: *TrayBridge, out: *[16]TrayAction) usize {
        _ = loop.eventDrain(self.wake_fd);
        self.mu.lockUncancelable(self.io);
        defer self.mu.unlock(self.io);
        const n = @min(self.action_count, out.len);
        for (0..n) |i| {
            out[i] = self.actions[i];
        }
        self.action_count = 0;
        return n;
    }

    fn pushAction(self: *TrayBridge, act: TrayAction) void {
        self.mu.lockUncancelable(self.io);
        if (self.action_count < self.actions.len) {
            self.actions[self.action_count] = act;
            self.action_count += 1;
        }
        self.mu.unlock(self.io);
        loop.eventSignal(self.wake_fd);
    }

    const ThreadCtx = struct {
        bridge: *TrayBridge,
        kit_loop: *zui_kit.loop.Loop,
        tray: *zui_kit.tray.Tray,
        opened: bool = false,
        live_title: [64]u8 = @splat(0),
        live_title_len: usize = 0,
        live_detail: [128]u8 = @splat(0),
        live_detail_len: usize = 0,
    };

    fn onWake(ctx: *ThreadCtx) void {
        if (ctx.bridge.stop_req.load(.acquire)) {
            ctx.kit_loop.stop();
            return;
        }
        var should_update = false;
        ctx.bridge.mu.lockUncancelable(ctx.bridge.io);
        if (ctx.bridge.dirty_tip) {
            ctx.bridge.dirty_tip = false;
            ctx.live_title_len = core.pathguard.copyToBuf(&ctx.live_title, ctx.bridge.tip_title_buf[0..ctx.bridge.tip_title_len]);
            ctx.live_detail_len = core.pathguard.copyToBuf(&ctx.live_detail, ctx.bridge.tip_detail_buf[0..ctx.bridge.tip_detail_len]);
            should_update = true;
        }
        ctx.bridge.mu.unlock(ctx.bridge.io);
        if (should_update and ctx.opened) {
            ctx.tray.update(.{
                .title = ctx.live_title[0..ctx.live_title_len],
                .detail = ctx.live_detail[0..ctx.live_detail_len],
            }) catch {};
        }
    }

    fn onTrayEvent(raw: *anyopaque, ev: zui_kit.tray.Event) void {
        const self: *TrayBridge = @ptrCast(@alignCast(raw));
        switch (ev) {
            .pick => |id| switch (id) {
                1 => self.pushAction(.toggle_pause),
                2 => self.pushAction(.next_wallpaper),
                3 => self.pushAction(.rescan),
                4 => self.pushAction(.open_settings),
                5 => self.pushAction(.quit),
                else => {},
            },
            .middle => self.pushAction(.toggle_pause),
            .scroll => |delta| {
                if (delta > 0) self.pushAction(.next_wallpaper) else if (delta < 0) self.pushAction(.prev_wallpaper);
            },
            .activate => self.pushAction(.show_window),
            .popup => self.pushAction(.show_window),
            .out_of_memory => {},
        }
    }

    fn buildMenuChildren(
        gpa: std.mem.Allocator,
        parent_id: i32,
        paused: bool,
        lang: core.locale.Lang,
    ) std.mem.Allocator.Error![]const zui_kit.tray.MenuItem {
        if (parent_id != 0) return &.{};
        const items = try gpa.alloc(zui_kit.tray.MenuItem, 5);
        items[0] = .{
            .id = 1,
            .label = if (paused)
                core.locale.pick(lang, "继续播放", "Resume")
            else
                core.locale.pick(lang, "暂停播放", "Pause"),
        };
        items[1] = .{ .id = 2, .label = core.locale.pick(lang, "下一张壁纸", "Next Wallpaper") };
        items[2] = .{ .id = 3, .label = core.locale.pick(lang, "重新扫描媒体库", "Rescan Library") };
        items[3] = .{ .id = 4, .label = core.locale.pick(lang, "打开设置", "Open Settings") };
        items[4] = .{ .id = 5, .label = core.locale.pick(lang, "退出控制面板", "Quit Control Panel") };
        return items;
    }

    fn onMenuChildren(raw: *anyopaque, arena: std.mem.Allocator, parent_id: i32) std.mem.Allocator.Error![]const zui_kit.tray.MenuItem {
        const self: *TrayBridge = @ptrCast(@alignCast(raw));
        self.mu.lockUncancelable(self.io);
        const paused = self.paused;
        const lang = self.lang;
        self.mu.unlock(self.io);
        return buildMenuChildren(arena, parent_id, paused, lang);
    }

    fn runThread(self: *TrayBridge) void {
        if (self.stop_req.load(.acquire)) return;
        var ctx: ThreadCtx = .{
            .bridge = self,
            .kit_loop = undefined,
            .tray = undefined,
        };
        var kit_loop = zui_kit.loop.Loop.init(self.gpa, .{
            .on_wake = zui_kit.loop.Callback.init(&ctx, onWake),
        }) catch return;
        defer kit_loop.deinit();

        ctx.kit_loop = &kit_loop;
        self.mu.lockUncancelable(self.io);
        if (self.stop_req.load(.acquire)) {
            self.mu.unlock(self.io);
            return;
        }
        const waker = kit_loop.waker();
        waker.retain();
        self.kit_waker = waker;
        ctx.live_title_len = core.pathguard.copyToBuf(&ctx.live_title, self.tip_title_buf[0..self.tip_title_len]);
        ctx.live_detail_len = core.pathguard.copyToBuf(&ctx.live_detail, self.tip_detail_buf[0..self.tip_detail_len]);
        self.mu.unlock(self.io);

        defer {
            self.mu.lockUncancelable(self.io);
            self.kit_waker = null;
            self.mu.unlock(self.io);
            waker.release();
        }

        var tray: zui_kit.tray.Tray = undefined;
        ctx.tray = &tray;
        tray.open(self.gpa, &kit_loop, .{
            .title = "Liuguang",
            .id = "liuguang",
            .bus_name = self.bus_name_buf[0..self.bus_name_len],
            .tip = .{
                .title = ctx.live_title[0..ctx.live_title_len],
                .detail = ctx.live_detail[0..ctx.live_detail_len],
            },
            .sink = .{ .context = self, .event = onTrayEvent },
            .source = .{ .context = self, .children = onMenuChildren },
            .render_icon = renderTrayIcon,
        }) catch return;
        ctx.opened = true;
        defer tray.close();

        kit_loop.run() catch {};
    }
};

test "tray fallback and bilinear icon rendering produce valid RGBA" {
    var out22: [22 * 22 * 4]u8 = @splat(0);
    renderFallbackSakuraIcon(22, 22, &out22);
    try std.testing.expectEqual(@as(u8, 0), out22[3]);
    const center = (11 * 22 + 11) * 4;
    try std.testing.expect(out22[center + 3] > 200);

    // Test bilinear downscale from synthetic 4x4 straight RGBA to 2x2
    var src4: [4 * 4 * 4]u8 = @splat(0);
    for (0..16) |p| {
        src4[p * 4] = 200;
        src4[p * 4 + 1] = 100;
        src4[p * 4 + 2] = 250;
        src4[p * 4 + 3] = 255;
    }
    var dst2: [2 * 2 * 4]u8 = @splat(0);
    scaleBilinearRgba(&src4, 4, 4, 2, 2, &dst2);
    try std.testing.expectEqual(@as(u8, 200), dst2[0]);
    try std.testing.expectEqual(@as(u8, 100), dst2[1]);
    try std.testing.expectEqual(@as(u8, 250), dst2[2]);
    try std.testing.expectEqual(@as(u8, 255), dst2[3]);
}

test "tray menuChildren builds localized actions cleanly" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const zh = try TrayBridge.buildMenuChildren(arena.allocator(), 0, false, .zh);
    try std.testing.expectEqual(@as(usize, 5), zh.len);
    try std.testing.expectEqualStrings("暂停播放", zh[0].label);
    try std.testing.expectEqualStrings("下一张壁纸", zh[1].label);
    const en = try TrayBridge.buildMenuChildren(arena.allocator(), 0, true, .en);
    try std.testing.expectEqualStrings("Resume", en[0].label);
    const sub = try TrayBridge.buildMenuChildren(arena.allocator(), 1, false, .zh);
    try std.testing.expectEqual(@as(usize, 0), sub.len);
}
