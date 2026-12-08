// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const loop = @import("loop");
const objc = @import("objc");
const backdrop = @import("backdrop");
const window = @import("window/window.zig");
const tray = @import("window/tray.zig");
const dialog = @import("window/dialog.zig");
const paint = @import("paint/paint.zig");
const text = @import("text/text.zig");

const ground: paint.Color = .{ 0, 0.3, 0.9, 1 };
const lines = [_][]const u8{
    "zui-kit on macOS · Vulkan · FreeType",
    "中文 日本語 한국어 - CJK fallback",
};
const areas = [_]paint.Rect{
    .{ .x = 24, .y = 60, .w = 592, .h = 40 },
    .{ .x = 24, .y = 130, .w = 592, .h = 30 },
};
const sizes = [_]f32{ 26, 18 };

const Smoke = struct {
    events: loop.Loop = undefined,
    win: *window.Window = undefined,
    frames: u32 = 0,
    resizes: u32 = 0,
    wakes: u32 = 0,
    painter: *paint.Painter = undefined,
    texts: *text.Text = undefined,
    shot: ?[]u8 = null,
    width: u32 = 0,

    fn event(context: *anyopaque, value: window.Event) void {
        const s: *Smoke = @ptrCast(@alignCast(context));
        switch (value) {
            .frame => {
                s.frames += 1;
                s.draw();
                if (s.frames == 60) s.events.stop() else s.win.requestFrame(16);
            },
            .resize => |size| {
                s.resizes += 1;
                s.painter.resize(size);
            },
            .close => s.events.stop(),
            else => {},
        }
    }

    fn draw(s: *Smoke) void {
        const p = s.painter;
        if (p.canvas.tapped() catch null) |tap| {
            if (s.shot) |old| std.heap.page_allocator.free(old);
            s.shot = std.heap.page_allocator.dupe(u8, tap.pixels) catch null;
            s.width = tap.rects[0].w;
        }
        if (!p.begin(&.{})) return;
        p.fill(.{ .w = 640, .h = 400 }, @splat(0), ground);
        p.layerBegin(.{ .x = 16, .y = 48, .w = 608, .h = 130 }, 14, .{ 1, 1 });
        for (lines, areas, sizes) |line, area, size| {
            s.texts.draw(line, area, &.{ .size = size, .weight = 700 });
        }
        p.layerEnd(.{ 0, 0, 0, 0 }, 0, 16);
        _ = p.present(&.{});
    }

    fn woken(s: *Smoke) void {
        s.wakes += 1;
    }
};

fn ink(shot: []const u8, width: u32, area: paint.Rect) usize {
    const scale = @as(f32, @floatFromInt(width)) / 640;
    const left: usize = @intFromFloat(area.x * scale);
    const top: usize = @intFromFloat(area.y * scale);
    const right: usize = @intFromFloat((area.x + area.w) * scale);
    const bottom: usize = @intFromFloat((area.y + area.h) * scale);
    var count: usize = 0;
    for (top..bottom) |y| {
        for (left..right) |x| {
            const at = (y * width + x) * 4 + 2;
            if (at >= shot.len) continue;
            if (@abs(@as(i16, shot[at]) - @as(i16, shot[2])) > 64) count += 1;
        }
    }
    return count;
}

fn checkDesktopLayer(
    gpa: std.mem.Allocator,
    events: loop.EventLoop,
    win: *window.Window,
) void {
    const BackdropProbe = struct {
        fn event(_: ?*anyopaque, _: backdrop.Event) void {}
    };
    const bsink: backdrop.Sink = .{ .context = null, .event = BackdropProbe.event };
    if (backdrop.Surface.open(gpa, bsink)) |surface| {
        surface.host(objc.nothing);
        surface.close();
    } else |_| {}

    var dummy: u8 = 0;
    _ = tray.clickOf(2, 0, 0);
    inline for (.{ "open", "close", "update", "status" }) |name| _ = &@field(tray.Tray, name);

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

pub fn main(init: std.process.Init) u8 {
    _ = &checkDesktopLayer;
    var s: Smoke = .{};
    s.events = loop.Loop.init(init.gpa, .{ .on_wake = .init(&s, Smoke.woken) }) catch return 2;
    defer s.events.deinit();
    const options: window.Options = .{
        .title = "zui-kit macOS check",
        .app_id = "org.zui.KitCheck",
        .width = 640,
        .height = 400,
    };
    const sink: window.Sink = .{ .context = &s, .event = Smoke.event };
    s.win = window.Window.open(init.gpa, loop.EventLoop.from(&s.events), options, sink) catch
        return 3;
    defer s.win.close();
    _ = s.win.blurBehind(true);
    const size = s.win.size();
    s.painter = paint.Painter.open(init.gpa, false, s.win) catch return 5;
    defer s.painter.close();
    s.texts = text.Text.open(init.gpa, s.painter) catch return 8;
    defer s.texts.close();
    _ = s.painter.canvas.tapped() catch return 6;
    defer if (s.shot) |shot| std.heap.page_allocator.free(shot);
    const waker = s.events.waker();
    waker.wake();
    s.win.requestFrame(0);
    s.events.run() catch return 4;
    const format = "frames={d} resizes={d} wakes={d} size={d}x{d} scale={d}\n";
    std.debug.print(format, .{ s.frames, s.resizes, s.wakes, size.width, size.height, size.scale });
    const shot = s.shot orelse return 7;
    const pixel = shot[0..4];
    std.debug.print("pixel={any} bytes={d} width={d}\n", .{ pixel, shot.len, s.width });
    const blue = pixel[0] > 150 and pixel[2] < 100;
    const latin = ink(shot, s.width, areas[0]);
    const cjk = ink(shot, s.width, areas[1]);
    std.debug.print("ink latin={d} cjk={d}\n", .{ latin, cjk });
    const arena = init.arena.allocator();
    var ppm: std.ArrayList(u8) = .empty;
    ppm.print(arena, "P6\n{d} {d}\n255\n", .{ s.width, shot.len / 4 / s.width }) catch return 9;
    for (0..shot.len / 4) |i| {
        const bgra = shot[i * 4 ..][0..4];
        ppm.appendSlice(arena, &.{ bgra[2], bgra[1], bgra[0] }) catch return 9;
    }
    const path = "zui-frame-macos.ppm";
    const file: std.Io.Dir.WriteFileOptions = .{ .sub_path = path, .data = ppm.items };
    std.Io.Dir.cwd().writeFile(init.io, file) catch return 9;
    const drawn = latin > 0 and cjk > 0;
    const sized = size.width == 640;
    const ran = s.frames == 60 and s.wakes == 1 and s.resizes > 0;
    return if (ran and sized and blue and drawn) 0 else 1;
}

test {
    _ = @import("window/tray_macos_check.zig");
}
