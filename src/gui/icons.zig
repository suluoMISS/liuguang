// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const c = @import("c");

pub const Icon = enum(u64) {
    grid = 101,
    list = 102,
    display = 103,
    settings = 104,
    info = 105,
    refresh = 106,
    pause = 107,
    play = 108,
    next = 109,
    sort = 110,
    filter = 111,
    zoom_in = 112,
    search = 113,
    sidebar_right = 114,
    folder = 115,
    trash = 116,
    chevron_down = 117,
    chevron_right = 118,
    pencil = 119,
    close = 120,
    minimize = 121,
    maximize = 122,
};

fn fbox(scene: *zui.Scene, x: f32, y: f32, w: f32, h: f32, r: f32, fl: zui.Fill) void {
    scene.item(0, .{ .box = .{ .rect = .{ .x = x, .y = y, .w = w, .h = h }, .radii = @splat(r), .fill = fl } });
}
fn ebox(scene: *zui.Scene, x: f32, y: f32, w: f32, h: f32, r: f32, col: zui.Color, sw: f32) void {
    scene.item(0, .{ .box = .{ .rect = .{ .x = x, .y = y, .w = w, .h = h }, .radii = @splat(r), .fill = .{ .color = .{ 0, 0, 0, 0 } }, .edge = .{ .color = col, .width = sw } } });
}

/// Draws crisp stroke/fill vector icons using zui FreeType paths (eliminating all 6 GTK image-missing bugs!).
pub fn drawIcon(scene: *zui.Scene, icon: Icon, rect: zui.Rect, color: zui.Color) void {
    const x, const y, const w, const h = .{ rect.x, rect.y, rect.w, rect.h };
    const st: zui.Stroke = .{ .width = 1.6, .color = color, .join = .round, .cap = .round };
    const fl: zui.Fill = .{ .color = color };
    switch (icon) {
        .grid => {
            const g: f32 = 2.5;
            const bw, const bh = .{ (w - g) * 0.5, (h - g) * 0.5 };
            fbox(scene, x, y, bw, bh, 1.5, fl);
            fbox(scene, x + bw + g, y, bw, bh, 1.5, fl);
            fbox(scene, x, y + bh + g, bw, bh, 1.5, fl);
            fbox(scene, x + bw + g, y + bh + g, bw, bh, 1.5, fl);
        },
        .list => {
            if (w >= 48.0) {
                const bw, const bh, const gap = .{ w * 0.16, h * 0.15, w * 0.10 };
                const step = (h - 2.0 * h * 0.16 - bh) / 2.0;
                for (0..3) |i| {
                    const ry = y + h * 0.16 + @as(f32, @floatFromInt(i)) * step;
                    ebox(scene, x, ry, bw, bh, bw * 0.25, color, @max(2.5, w * 0.045));
                    fbox(scene, x + bw + gap, ry + bh * 0.15, w - bw - gap, bh * 0.70, bh * 0.35, fl);
                }
            } else {
                const bw, const bh, const gap = .{ @max(2.4, w * 0.18), @max(2.0, h * 0.16), @max(2.0, w * 0.14) };
                for (0..3) |i| {
                    const ry = y + 2.0 + @as(f32, @floatFromInt(i)) * ((h - 4.0 - bh) / 2.0);
                    fbox(scene, x, ry, bw, bh, bh * 0.45, fl);
                    fbox(scene, x + bw + gap, ry, w - bw - gap, bh, bh * 0.45, fl);
                }
            }
        },
        .display => {
            ebox(scene, x, y + 1, w, h - 5, 2, color, 1.5);
            fbox(scene, x + w * 0.42, y + h - 4, w * 0.16, 2.5, 0, fl);
            fbox(scene, x + w * 0.25, y + h - 2, w * 0.50, 1.6, 0.8, fl);
        },
        .settings => {
            const cx, const cy = .{ x + w * 0.5, y + h * 0.5 };
            const cmds = [_]zui.Command{ .{ .arc = .{ .center = .{ cx, cy }, .radius = @min(w, h) * 0.31, .from = 0, .to = std.math.tau, .clockwise = true } }, .close };
            scene.item(0, .{ .path = .{ .commands = &cmds, .stroke = .{ .width = 2.0, .color = color } } });
            const r_tooth = @min(w, h) * 0.44;
            for ([_]f32{ 0, 0.7854, 1.5708, 2.3562, 3.1416, 3.9270, 4.7124, 5.4978 }) |ang| {
                fbox(scene, cx + @cos(ang) * r_tooth - 1.2, cy + @sin(ang) * r_tooth - 1.2, 2.4, 2.4, 0.8, fl);
            }
        },
        .info => {
            const cx, const cy = .{ x + w * 0.5, y + h * 0.5 };
            const cmds = [_]zui.Command{ .{ .arc = .{ .center = .{ cx, cy }, .radius = @min(w, h) * 0.44, .from = 0, .to = std.math.tau, .clockwise = true } }, .close };
            scene.item(0, .{ .path = .{ .commands = &cmds, .stroke = st } });
            fbox(scene, cx - 1.0, cy - 4.0, 2.0, 2.0, 1, fl);
            fbox(scene, cx - 1.0, cy - 0.5, 2.0, 5.0, 1, fl);
        },
        .refresh => {
            const cx, const cy, const r = .{ x + w * 0.5, y + h * 0.5, @min(w, h) * 0.37 };
            const ex, const ey = .{ cx + @cos(@as(f32, 5.55)) * r, cy + @sin(@as(f32, 5.55)) * r };
            const cmds = [_]zui.Command{ .{ .arc = .{ .center = .{ cx, cy }, .radius = r, .from = 0.65, .to = 5.55, .clockwise = true } }, .{ .move = .{ ex, ey - 3.6 } }, .{ .line = .{ ex, ey } }, .{ .line = .{ ex - 3.6, ey } } };
            scene.item(0, .{ .path = .{ .commands = &cmds, .stroke = st } });
        },
        .pause => {
            fbox(scene, x + 2.0, y + 1.0, 3.2, h - 2.0, 1, fl);
            fbox(scene, x + w - 5.2, y + 1.0, 3.2, h - 2.0, 1, fl);
        },
        .play => {
            const cmds = [_]zui.Command{ .{ .move = .{ x + 2.5, y + 1.5 } }, .{ .line = .{ x + w - 1.5, y + h * 0.5 } }, .{ .line = .{ x + 2.5, y + h - 1.5 } }, .close };
            scene.item(0, .{ .path = .{ .commands = &cmds, .fill = fl } });
        },
        .next => {
            const cmds = [_]zui.Command{ .{ .move = .{ x + 1.5, y + 2.0 } }, .{ .line = .{ x + w * 0.62, y + h * 0.5 } }, .{ .line = .{ x + 1.5, y + h - 2.0 } }, .close };
            scene.item(0, .{ .path = .{ .commands = &cmds, .fill = fl } });
            fbox(scene, x + w - 3.5, y + 2.0, 2.4, h - 4.0, 1, fl);
        },
        .sort => {
            fbox(scene, x + 1, y + 2.5, w - 2, 1.8, 0.9, fl);
            fbox(scene, x + 1, y + h * 0.5 - 0.9, (w - 2) * 0.7, 1.8, 0.9, fl);
            fbox(scene, x + 1, y + h - 4.3, (w - 2) * 0.42, 1.8, 0.9, fl);
        },
        .filter => {
            const cmds = [_]zui.Command{ .{ .move = .{ x + 1, y + 2 } }, .{ .line = .{ x + w - 1, y + 2 } }, .{ .line = .{ x + w * 0.62, y + h * 0.54 } }, .{ .line = .{ x + w * 0.62, y + h - 2 } }, .{ .line = .{ x + w * 0.38, y + h - 3.5 } }, .{ .line = .{ x + w * 0.38, y + h * 0.54 } }, .close };
            scene.item(0, .{ .path = .{ .commands = &cmds, .stroke = .{ .width = 1.4, .color = color, .join = .round } } });
        },
        .zoom_in => {
            ebox(scene, x, y, w, h, 3, color, 1.4);
            fbox(scene, x + 4, y + h * 0.5 - 0.8, w - 8, 1.6, 0, fl);
            fbox(scene, x + w * 0.5 - 0.8, y + 4, 1.6, h - 8, 0, fl);
        },
        .search => {
            const cx, const cy = .{ x + w * 0.42, y + h * 0.42 };
            const cmds = [_]zui.Command{ .{ .arc = .{ .center = .{ cx, cy }, .radius = @min(w, h) * 0.32, .from = 0, .to = std.math.tau, .clockwise = true } }, .{ .move = .{ cx + w * 0.23, cy + h * 0.23 } }, .{ .line = .{ x + w - 1.2, y + h - 1.2 } } };
            scene.item(0, .{ .path = .{ .commands = &cmds, .stroke = st } });
        },
        .sidebar_right => {
            ebox(scene, x + 1, y + 1.5, w - 2, h - 3, 2.5, color, 1.5);
            fbox(scene, x + w - 6.0, y + 2, 1.5, h - 4, 0, fl);
        },
        .folder => {
            const cmds = [_]zui.Command{ .{ .move = .{ x + 1, y + 3 } }, .{ .line = .{ x + w * 0.42, y + 3 } }, .{ .line = .{ x + w * 0.52, y + 5 } }, .{ .line = .{ x + w - 1, y + 5 } }, .{ .line = .{ x + w - 1, y + h - 2 } }, .{ .line = .{ x + 1, y + h - 2 } }, .close };
            scene.item(0, .{ .path = .{ .commands = &cmds, .stroke = st } });
        },
        .trash => {
            fbox(scene, x + 2, y + 3, w - 4, 1.6, 0, fl);
            ebox(scene, x + 3.5, y + 5, w - 7, h - 6.5, 1.5, color, 1.4);
        },
        .chevron_down => {
            const cmds = [_]zui.Command{ .{ .move = .{ x + 2, y + h * 0.35 } }, .{ .line = .{ x + w * 0.5, y + h * 0.68 } }, .{ .line = .{ x + w - 2, y + h * 0.35 } } };
            scene.item(0, .{ .path = .{ .commands = &cmds, .stroke = st } });
        },
        .chevron_right => {
            const cmds = [_]zui.Command{ .{ .move = .{ x + w * 0.35, y + 2 } }, .{ .line = .{ x + w * 0.68, y + h * 0.5 } }, .{ .line = .{ x + w * 0.35, y + h - 2 } } };
            scene.item(0, .{ .path = .{ .commands = &cmds, .stroke = st } });
        },
        .pencil => {
            const cmds = [_]zui.Command{ .{ .move = .{ x + 2, y + h - 2 } }, .{ .line = .{ x + 3.5, y + h - 6 } }, .{ .line = .{ x + w - 4, y + 2 } }, .{ .line = .{ x + w - 2, y + 4 } }, .{ .line = .{ x + 6, y + h - 3.5 } }, .close };
            scene.item(0, .{ .path = .{ .commands = &cmds, .stroke = .{ .width = 1.3, .color = color, .join = .round } } });
        },
        .close => {
            const cmds = [_]zui.Command{ .{ .move = .{ x + 2.5, y + 2.5 } }, .{ .line = .{ x + w - 2.5, y + h - 2.5 } }, .{ .move = .{ x + w - 2.5, y + 2.5 } }, .{ .line = .{ x + 2.5, y + h - 2.5 } } };
            scene.item(0, .{ .path = .{ .commands = &cmds, .stroke = .{ .width = 1.5, .color = color, .cap = .round } } });
        },
        .minimize => fbox(scene, x + 2.5, y + h * 0.5 - 0.75, w - 5, 1.5, 0, fl),
        .maximize => ebox(scene, x + 2.5, y + 2.5, w - 5, h - 5, 1.2, color, 1.4),
    }
}

pub const DecodedPng = struct {
    width: u32,
    height: u32,
    rgba: []u8, // premultiplied RGBA8 ready for zui.Canvas.picture!
};

/// Fast libpng16 memory decode directly to premultiplied RGBA8 (required by zui SPEC §4).
pub fn decodePngPremul(gpa: std.mem.Allocator, png_bytes: []const u8) !DecodedPng {
    var img: c.png_image = std.mem.zeroes(c.png_image);
    img.version = c.PNG_IMAGE_VERSION;
    if (c.png_image_begin_read_from_memory(&img, png_bytes.ptr, png_bytes.len) == 0) {
        return error.PngHeader;
    }
    defer c.png_image_free(&img);
    img.format = c.PNG_FORMAT_RGBA;
    const w: u32 = img.width;
    const h: u32 = img.height;
    if (w == 0 or h == 0 or w > 4096 or h > 4096) return error.PngDim;
    const stride = w * 4;
    const buf = try gpa.alloc(u8, @as(usize, stride) * h);
    errdefer gpa.free(buf);
    if (c.png_image_finish_read(&img, null, buf.ptr, @intCast(stride), null) == 0) {
        return error.PngRead;
    }
    // Premultiply RGB by alpha in-place for zui
    var i: usize = 0;
    while (i + 3 < buf.len) : (i += 4) {
        const a: u16 = buf[i + 3];
        if (a < 255) {
            buf[i] = @intCast((@as(u16, buf[i]) * a + 127) / 255);
            buf[i + 1] = @intCast((@as(u16, buf[i + 1]) * a + 127) / 255);
            buf[i + 2] = @intCast((@as(u16, buf[i + 2]) * a + 127) / 255);
        }
    }
    return .{ .width = w, .height = h, .rgba = buf };
}
