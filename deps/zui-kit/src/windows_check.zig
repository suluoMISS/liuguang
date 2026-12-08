// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const loop = @import("loop");
const backdrop = @import("backdrop");
const types = @import("types.zig");
const icons = @import("icons.zig");
const window = @import("window/window.zig");
const tray = @import("window/tray.zig");
const dialog = @import("window/dialog.zig");
const paint = @import("paint/paint.zig");
const text = @import("text/text.zig");
const interact = @import("interact/interact.zig");
const edgePart = @import("window/windows.zig").edgePart;
const Box = @import("window/windows.zig").Box;

extern "user32" fn GetWindowRect(?*anyopaque, *Box) callconv(.winapi) i32;
extern "user32" fn SystemParametersInfoW(u32, u32, ?*anyopaque, u32) callconv(.winapi) i32;

fn checkDesktopLayer(
    gpa: std.mem.Allocator,
    events: loop.EventLoop,
    win: *window.Window,
) void {
    const BackdropProbe = struct {
        fn resized(_: ?*anyopaque, _: backdrop.Size) void {}
        fn changed(_: ?*anyopaque) void {}
    };
    const ev: backdrop.Events = .{
        .context = null,
        .resized = BackdropProbe.resized,
        .replaced = BackdropProbe.changed,
        .lost = BackdropProbe.changed,
    };
    if (backdrop.Surface.open(gpa, ev)) |surface| surface.close() else |_| {}

    var dummy: u8 = 0;

    const DialogProbe = struct {
        fn done(_: *anyopaque, _: []const []const u8) void {}
    };
    var dlg = dialog.Dialog.init(gpa, events);
    defer dlg.deinit();
    dlg.open(win, .{ .mode = .file, .title = "Open" }, .{
        .context = &dummy,
        .done = DialogProbe.done,
    });
}

test "windows toolkit layer compiles" {
    std.testing.refAllDecls(window.Window);
    std.testing.refAllDecls(paint.Painter);
    std.testing.refAllDecls(text.Text);
    std.testing.refAllDecls(interact.Interact);
    std.testing.refAllDecls(backdrop.Surface);
    std.testing.refAllDecls(backdrop.Events);
    std.testing.refAllDecls(backdrop.Size);
    std.testing.refAllDecls(tray);
    std.testing.refAllDecls(tray.Tray);
    _ = @import("window/tray_windows.zig");
    std.testing.refAllDecls(dialog);
    std.testing.refAllDecls(dialog.Dialog);
    _ = &checkDesktopLayer;
}

test "a frameless border maps to the resize hit codes" {
    const area: Box = .{ .left = 100, .top = 50, .right = 900, .bottom = 650 };
    try std.testing.expectEqual(@as(isize, 13), edgePart(area, 101, 51, 8));
    try std.testing.expectEqual(@as(isize, 14), edgePart(area, 899, 51, 8));
    try std.testing.expectEqual(@as(isize, 12), edgePart(area, 500, 57, 8));
    try std.testing.expectEqual(@as(isize, 10), edgePart(area, 107, 300, 8));
    try std.testing.expectEqual(@as(isize, 11), edgePart(area, 892, 300, 8));
    try std.testing.expectEqual(@as(isize, 15), edgePart(area, 500, 642, 8));
    try std.testing.expectEqual(@as(isize, 16), edgePart(area, 100, 649, 8));
    try std.testing.expectEqual(@as(isize, 17), edgePart(area, 899, 649, 8));
    try std.testing.expectEqual(@as(isize, 1), edgePart(area, 500, 300, 8));
    try std.testing.expectEqual(@as(isize, 1), edgePart(area, 108, 58, 8));
}

test "a panel window opens at its point, inside the work area" {
    const gpa = std.testing.allocator;
    var events: loop.Loop = try .init(gpa, .{});
    defer events.deinit();
    const Quiet = struct {
        fn event(_: *anyopaque, _: window.Event) void {}
    };
    var context: u8 = 0;
    const sink: window.Sink = .{ .context = &context, .event = Quiet.event };
    var work: Box = .{};
    try std.testing.expect(SystemParametersInfoW(0x30, 0, &work, 0) != 0);
    const centre_x = @divTrunc(work.left + work.right, 2);
    const centre_y = @divTrunc(work.top + work.bottom, 2);
    const fits = [2]i32{ centre_x, work.bottom - 10 };
    const middle = [2]i32{ centre_x, centre_y };
    const far = [2]i32{ 100_000, 100_000 };
    const corner = [2]i32{ work.left + 10, work.top + 10 };
    for ([_][2]i32{ far, corner, fits, middle }) |at| {
        const options: window.Options = .{
            .title = "zui-kit",
            .app_id = "",
            .width = 360,
            .height = 396,
            .panel = true,
            .at = at,
        };
        const win = try window.Window.open(gpa, loop.EventLoop.from(&events), options, sink);
        defer win.close();
        var area: Box = .{};
        try std.testing.expect(GetWindowRect(win.hwnd, &area) != 0);
        const width = area.right - area.left;
        const height = area.bottom - area.top;
        std.debug.print("panel at {any}: {any}\n", .{ at, area });
        try std.testing.expect(area.left >= work.left and area.right <= work.right);
        try std.testing.expect(area.top >= work.top and area.bottom <= work.bottom);
        if (at[0] == far[0]) {
            try std.testing.expectEqual(work.right, area.right);
            try std.testing.expectEqual(work.bottom, area.bottom);
        } else if (at[0] == corner[0]) {
            try std.testing.expectEqual(work.left, area.left);
            try std.testing.expectEqual(work.top, area.top);
        } else if (at[1] == fits[1]) {
            try std.testing.expect(fits[1] - height >= work.top);
            try std.testing.expectEqual(centre_x - @divTrunc(width, 2), area.left);
            try std.testing.expectEqual(fits[1], area.bottom);
        } else {
            try std.testing.expectEqual(centre_x - @divTrunc(width, 2), area.left);
            try std.testing.expectEqual(@max(work.top, centre_y - height), area.top);
        }
    }
}

test "a logical size maps to device pixels" {
    const size: window.Size = .{ .width = 1280, .height = 801, .scale = 1.5 };
    const want: window.Size = .{ .width = 1920, .height = 1202, .scale = 1.5 };
    try std.testing.expectEqual(want, size.pixels());
}

const Smoke = struct {
    events: loop.Loop,
    win: *window.Window = undefined,
    painter: ?*paint.Painter = null,
    texts: ?*text.Text = null,
    frames: u32 = 0,
    cover: [64 * 64 * 4]u8 = undefined,
    shot: ?[]u8 = null,
    shape: [2]u32 = .{ 0, 0 },

    fn event(context: *anyopaque, value: window.Event) void {
        const s: *Smoke = @ptrCast(@alignCast(context));
        switch (value) {
            .resize => |size| if (s.painter) |p| {
                p.resize(size);
                s.win.requestFrame(0);
            },
            .frame => s.draw(),
            .close => s.events.stop(),
            else => {},
        }
    }

    fn draw(s: *Smoke) void {
        const p = s.painter orelse return;
        const t = s.texts orelse return;
        if (!p.begin(&.{})) return;
        s.frames += 1;
        const size = s.win.size();
        const w: f32 = @floatFromInt(size.width);
        const h: f32 = @floatFromInt(size.height);
        const accent: paint.Color = .{ 0.35, 0.55, 1, 1 };
        p.fill(.{ .w = w, .h = h }, @splat(0), .{ 0.07, 0.07, 0.09, 1 });
        p.fill(.{ .w = 220, .h = h }, @splat(0), .{ 0.11, 0.11, 0.14, 1 });
        const stops = [_]types.ColorStop{
            .{ .color = .{ 0.2, 0.3, 0.8, 1 }, .position = 0 },
            .{ .color = .{ 0.7, 0.2, 0.5, 1 }, .position = 100 },
        };
        const header: paint.Rect = .{ .x = 236, .y = 16, .w = w - 252, .h = 120 };
        p.gradient(header, @splat(12), .{ .linear = .{ .angle_degrees = 90, .stops = &stops } });
        const title = "zui-kit on Windows · Vulkan · FreeType";
        const cjk = "中文 日本語 한국어 — CJK fallback";
        const heading: paint.Rect = .{ .x = 256, .y = 30, .w = w - 300, .h = 40 };
        t.draw(title, heading, &.{ .size = 26, .weight = 700 });
        t.draw(cjk, .{ .x = 256, .y = 76, .w = w - 300, .h = 30 }, &.{ .size = 18 });
        const items = [_]icons.Icon{ .folder, .search, .settings, .info };
        for ([_][]const u8{ "Files", "Search", "Settings", "Info" }, items, 0..) |label, ic, i| {
            const y = 24 + @as(f32, @floatFromInt(i)) * 44;
            const row: paint.Rect = .{ .x = 12, .y = y, .w = 196, .h = 36 };
            if (i == 1) p.fill(row, @splat(8), .{ 1, 1, 1, 0.08 });
            const sym = icons.symbol(ic, 1, i == 2);
            p.symbol(sym, .{ .x = 24, .y = y + 6, .w = 24, .h = 24 }, accent);
            t.draw(label, .{ .x = 60, .y = y, .w = 140, .h = 36 }, &.{ .size = 15 });
        }
        const cover: paint.Source = .{
            .pixels = .{ .rgba = &s.cover, .width = 64, .height = 64, .row = 256 },
        };
        p.pictureLoad("cover", cover) catch {};
        for (0..8) |i| {
            const x = 236 + @as(f32, @floatFromInt(i % 4)) * 180;
            const y = 156 + @as(f32, @floatFromInt(i / 4)) * 220;
            const card: paint.Rect = .{ .x = x, .y = y, .w = 160, .h = 160 };
            const drop: types.Shadow = .{
                .color = .{ 0, 0, 0, 0.6 },
                .offset = .{ 0, 6 },
                .blur = 18,
                .spread = 0,
            };
            p.shadow(card, @splat(10), drop);
            _ = p.picture("cover", card, .cover, @splat(10), 1, false);
            p.outline(card, @splat(10), .{ 1, 1, 1, 0.2 }, 1);
            const caption = "Album title that is long enough to trim";
            t.draw(caption, .{ .x = x, .y = y + 166, .w = 160, .h = 20 }, &.{ .size = 13 });
        }
        p.save();
        p.clip(.{ .x = 236, .y = 600, .w = 400, .h = 120 }, 12);
        p.layerBegin(.{ .x = 236, .y = 600, .w = 400, .h = 120 }, 12, .{ 1, 1 });
        p.opacity(0.7);
        p.transform(.{ 236, 600 }, .{ 1, 1 });
        p.fill(.{ .w = 400, .h = 120 }, @splat(0), .{ 0.2, 0.6, 0.4, 1 });
        const points = [_][2]f32{
            .{ 0.05, 0.8 },
            .{ 0.2, 0.25 },
            .{ 0.4, 0.65 },
            .{ 0.6, 0.15 },
            .{ 0.95, 0.75 },
        };
        p.polyline(&points, .{ .w = 400, .h = 120 }, .{ 1, 1, 1, 1 }, 3);
        p.layerEnd(.{ 0, 0, 0, 0 }, 0, 16);
        p.restore();
        const caret = t.caret("Tracks 曲目", .{ 300, 30 }, &.{ .size = 15 }, 6);
        t.draw("Tracks 曲目", .{ .x = 660, .y = 600, .w = 300, .h = 30 }, &.{ .size = 15 });
        const mark: paint.Rect = .{ .x = 660 + caret.x, .y = 600 + caret.y, .w = 2, .h = caret.h };
        p.fill(mark, @splat(0), accent);
        _ = p.present(&.{});
        while (p.canvas.tapped() catch null) |tap| {
            if (s.shot != null) continue;
            s.shape = .{ tap.rects[0].w, tap.rects[0].h };
            s.shot = std.testing.allocator.dupe(u8, tap.pixels) catch null;
        }
        if (s.shot == null) s.win.requestFrame(0);
    }

    fn pixel(s: *const Smoke, x: u32, y: u32) [4]u8 {
        const at = (y * s.shape[0] + x) * 4;
        return s.shot.?[at..][0..4].*;
    }

    fn stop(s: *Smoke) void {
        s.events.stop();
    }
};

test "the windows renderer draws a frame" {
    const gpa = std.testing.allocator;
    var s: Smoke = .{ .events = try .init(gpa, .{}) };
    defer s.events.deinit();
    for (0..64) |y| for (0..64) |x| {
        const at = (y * 64 + x) * 4;
        s.cover[at..][0..4].* = .{ @intCast(x * 4), @intCast(y * 4), 160, 255 };
    };
    const options: window.Options = .{
        .title = "zui-kit",
        .app_id = "",
        .width = 1180,
        .height = 760,
    };
    const sink: window.Sink = .{ .context = &s, .event = Smoke.event };
    s.win = try window.Window.open(gpa, loop.EventLoop.from(&s.events), options, sink);
    defer s.win.close();
    s.painter = try paint.Painter.open(gpa, false, s.win);
    defer s.painter.?.close();
    s.texts = try text.Text.open(gpa, s.painter.?);
    defer s.texts.?.close();
    _ = try s.painter.?.canvas.tapped();
    defer if (s.shot) |shot| gpa.free(shot);
    const timer = try s.events.addTimer(.init(&s, Smoke.stop));
    s.events.arm(timer, 8000);
    s.win.requestFrame(0);
    try s.events.run();
    try std.testing.expect(s.frames > 0);
    const shot = s.shot orelse return error.NoFrameRead;
    const w = s.shape[0];
    const h = s.shape[1];
    try std.testing.expectEqual(w * h * 4, shot.len);
    const side = s.pixel(w / 20, h / 2);
    const ground = s.pixel(w * 19 / 20, h / 2);
    try std.testing.expectEqual(255, side[3]);
    try std.testing.expect(!std.mem.eql(u8, &side, &ground));
    var ppm: std.ArrayList(u8) = .empty;
    defer ppm.deinit(gpa);
    try ppm.print(gpa, "P6\n{d} {d}\n255\n", .{ w, h });
    for (0..w * h) |i| {
        const bgra = shot[i * 4 ..][0..4];
        try ppm.appendSlice(gpa, &.{ bgra[2], bgra[1], bgra[0] });
    }
    const io = std.testing.io;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = "zui-frame-windows.ppm", .data = ppm.items });
}
