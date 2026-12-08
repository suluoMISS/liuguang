// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const c = @import("text_c");
const paint = @import("../paint/paint.zig");
const Fonts = @import("fonts.zig").Fonts;
const Face = @import("fonts.zig").Face;
const Layout = @import("lines.zig").Layout;
const Color = @import("../units.zig").Color;

const Allocator = std.mem.Allocator;

const side = 1024;
const max_pages = 8;

pub const Slot = struct {
    page: i16 = -1,
    x: u16 = 0,
    y: u16 = 0,
    w: u16 = 0,
    h: u16 = 0,
    left: i16 = 0,
    top: i16 = 0,
};
const Shelf = struct { y: u16, height: u16, x: u16 };
const Page = struct {
    mask: u32,
    color: bool,
    shelves: std.ArrayList(Shelf) = .empty,
    bottom: u16 = 0,
    used: bool = true,
    live: bool = true,
};
const Item = struct { page: i16, quad: paint.Quad };

pub const Atlas = struct {
    gpa: Allocator,
    painter: *paint.Painter,
    fonts: *Fonts,
    pages: std.ArrayList(Page) = .empty,
    slots: std.HashMapUnmanaged(u64, Slot, @import("../units.zig").Hashed, 80) = .empty,
    near: [1024]struct { u64, Slot } = @splat(.{ 0, .{} }),
    pixels: std.ArrayList(u8) = .empty,
    queue: std.ArrayList(Item) = .empty,
    quads: std.ArrayList(paint.Quad) = .empty,
    stamp: u64 = 1,
    torn: bool = false,

    pub fn deinit(a: *Atlas) void {
        for (a.pages.items) |*page| {
            if (page.live) a.painter.maskDelete(page.mask);
            page.shelves.deinit(a.gpa);
        }
        a.pages.deinit(a.gpa);
        a.slots.deinit(a.gpa);
        a.pixels.deinit(a.gpa);
        a.queue.deinit(a.gpa);
        a.quads.deinit(a.gpa);
    }

    pub fn trim(a: *Atlas) void {
        for (a.pages.items, 0..) |*page, index| if (page.live) a.drop(index);
    }

    fn invalidate(a: *Atlas, index: usize) void {
        a.stamp += 1;
        var it = a.slots.valueIterator();
        while (it.next()) |s| s.page = if (s.page == index) -1 else s.page;
        for (&a.near) |*s| s[0] = if (s[1].page == index) 0 else s[0];
    }

    fn drop(a: *Atlas, index: usize) void {
        const page = &a.pages.items[index];
        a.painter.maskDelete(page.mask);
        page.live = false;
        page.shelves.clearRetainingCapacity();
        a.invalidate(index);
    }

    fn make(a: *Atlas, color: bool) ?usize {
        const mask = a.painter.maskCreate(side, side, color) orelse return null;
        for (a.pages.items, 0..) |*page, index| if (!page.live) {
            page.* = .{ .mask = mask, .color = color, .shelves = page.shelves };
            return index;
        };
        a.pages.append(a.gpa, .{ .mask = mask, .color = color }) catch return null;
        return a.pages.items.len - 1;
    }

    fn place(a: *Atlas, w: u16, h: u16, color: bool) ?struct { usize, u16, u16 } {
        if (w + 1 > side or h + 1 > side) return null;
        const class: u16 = (h + 4) & ~@as(u16, 3);
        var kind: usize = 0;
        var oldest: ?usize = null;
        for (a.pages.items, 0..) |*page, index| {
            if (!page.live or page.color != color) continue;
            kind += 1;
            if (!page.used and oldest == null) oldest = index;
            for (page.shelves.items) |*shelf| {
                if (shelf.height == class and shelf.x + w + 1 <= side) {
                    const x = shelf.x;
                    shelf.x += w + 1;
                    return .{ index, x, shelf.y };
                }
            }
            if (page.bottom + class <= side) {
                const y = page.bottom;
                const shelf: Shelf = .{ .y = y, .height = class, .x = w + 1 };
                page.shelves.append(a.gpa, shelf) catch return null;
                page.bottom += class;
                return .{ index, 0, y };
            }
        }
        var index: usize = undefined;
        if (kind < max_pages) {
            index = a.make(color) orelse return null;
        } else {
            index = oldest orelse for (a.pages.items, 0..) |page, i| {
                if (page.live and page.color == color) break i;
            } else return null;
            a.drop(index);
            index = a.make(color) orelse return null;
        }
        const page = &a.pages.items[index];
        page.shelves.append(a.gpa, .{ .y = 0, .height = class, .x = w + 1 }) catch return null;
        page.bottom = class;
        return .{ index, 0, 0 };
    }

    fn rasterize(a: *Atlas, face: *Face, id: u32, size: u32) Slot {
        const ft = face.ft;
        var reduce: f32 = 1;
        if (face.scalable) {
            if (face.size != size) {
                _ = c.FT_Set_Char_Size(ft, 0, @intCast(size), 72, 72);
                face.size = size;
            }
        } else {
            const count: usize = @intCast(ft.*.num_fixed_sizes);
            if (count < 1) return .{ .page = -2 };
            if (face.size != size or face.strike < 0) {
                var best: usize = 0;
                for (1..count) |strike| {
                    const held = ft.*.available_sizes[best].y_ppem;
                    const other = ft.*.available_sizes[strike].y_ppem;
                    const closer = (held < size and other > held) or
                        (other >= size and other < held);
                    if (closer) best = strike;
                }
                if (c.FT_Select_Size(ft, @intCast(best)) != 0) return .{ .page = -2 };
                face.strike = @intCast(best);
                face.size = size;
            }
            const ppem = ft.*.available_sizes[@intCast(face.strike)].y_ppem;
            reduce = @as(f32, @floatFromInt(size)) / @as(f32, @floatFromInt(ppem));
        }
        const flags: i32 = if (face.color)
            0x110000
        else if (face.scalable)
            (if (face.han) 0x1000A else 0x10008)
        else
            0;
        if (c.FT_Load_Glyph(ft, id, flags) != 0) return .{ .page = -2 };
        if (c.FT_Render_Glyph(ft.*.glyph, 0) != 0) return .{ .page = -2 };
        const glyph = ft.*.glyph;
        const bitmap = glyph.*.bitmap;
        if (bitmap.width == 0 or bitmap.rows == 0 or bitmap.pitch <= 0) return .{ .page = -2 };
        const color = bitmap.pixel_mode == 7;
        var width: u16 = @intCast(bitmap.width);
        var height: u16 = @intCast(bitmap.rows);
        var left: i32 = glyph.*.bitmap_left;
        var top: i32 = glyph.*.bitmap_top;
        var row: usize = @intCast(bitmap.pitch);
        var pixels: [*]const u8 = bitmap.buffer;
        if (color) {
            const fw = @as(f32, @floatFromInt(bitmap.width)) * reduce + 0.5;
            const fh = @as(f32, @floatFromInt(bitmap.rows)) * reduce + 0.5;
            const sw: usize = @max(1, @as(usize, @intFromFloat(fw)));
            const sh: usize = @max(1, @as(usize, @intFromFloat(fh)));
            width = @intCast(sw);
            height = @intCast(sh);
            left = @intFromFloat(@round(@as(f32, @floatFromInt(left)) * reduce));
            top = @intFromFloat(@round(@as(f32, @floatFromInt(top)) * reduce));
            a.pixels.resize(a.gpa, sw * sh * 4) catch return .{ .page = -2 };
            for (0..sh) |y| {
                const y0 = y * bitmap.rows / sh;
                const y1 = @max(y0 + 1, (y + 1) * bitmap.rows / sh);
                for (0..sw) |x| {
                    const x0 = x * bitmap.width / sw;
                    const x1 = @max(x0 + 1, (x + 1) * bitmap.width / sw);
                    var sum = [4]u32{ 0, 0, 0, 0 };
                    for (y0..y1) |sy| for (x0..x1) |sx| for (0..4) |ch| {
                        sum[ch] += bitmap.buffer[sy * row + sx * 4 + ch];
                    };
                    const n: u32 = @intCast((y1 - y0) * (x1 - x0));
                    const out = a.pixels.items[(y * sw + x) * 4 ..][0..4];
                    out.* = .{
                        @intCast(sum[2] / n),
                        @intCast(sum[1] / n),
                        @intCast(sum[0] / n),
                        @intCast(sum[3] / n),
                    };
                }
            }
            pixels = a.pixels.items.ptr;
            row = sw * 4;
        } else if (bitmap.pixel_mode == 1) {
            a.pixels.resize(a.gpa, @as(usize, width) * height) catch return .{ .page = -2 };
            for (0..height) |y| for (0..width) |x| {
                const bit = bitmap.buffer[y * row + (x >> 3)] & (@as(u8, 0x80) >> @intCast(x & 7));
                a.pixels.items[y * width + x] = if (bit != 0) 255 else 0;
            };
            pixels = a.pixels.items.ptr;
            row = width;
        } else if (bitmap.pixel_mode != 2) return .{ .page = -2 };
        const index, const x, const y = a.place(width, height, color) orelse return .{ .page = -2 };
        const len = row * (height - 1) + @as(usize, width) * (if (color) @as(usize, 4) else 1);
        a.painter.maskUpdate(
            a.pages.items[index].mask,
            x,
            y,
            width,
            height,
            pixels[0..len],
            @intCast(row),
        );
        return .{
            .page = @intCast(index),
            .x = x,
            .y = y,
            .w = width,
            .h = height,
            .left = @intCast(left),
            .top = @intCast(top),
        };
    }

    pub fn draw(a: *Atlas, l: *Layout, origin: [2]f32, size: f32, color: Color) void {
        const scale = a.painter.scale;
        const size26: u32 = @intFromFloat(size * scale * 64 + 0.5);
        const glyphs = l.glyphs;
        const stamp = a.stamp ^ (@as(u64, size26) << 40);
        if (l.stamp != stamp or l.slots.len != glyphs.len) {
            if (l.slots.len != glyphs.len) l.slots = a.gpa.alloc(Slot, glyphs.len) catch return;
            for (glyphs, l.slots) |g, *held| {
                const spread = ((@as(u64, g.face) << 48) | (@as(u64, g.id) << 16) | (size26 &
                    0xffff)) *% 0x9E3779B97F4A7C15;
                const key = spread ^ (spread >> 32);
                const spot = &a.near[@intCast(key >> 54)];
                held.* = if (spot[0] == key) spot[1] else blk: {
                    const entry = a.slots.getOrPut(a.gpa, key) catch break :blk .{ .page = -2 };
                    if (!entry.found_existing) entry.value_ptr.* = .{};
                    const made = if (entry.value_ptr.page != -1) entry.value_ptr.* else made: {
                        break :made a.rasterize(&a.fonts.faces.items[g.face], g.id, size26);
                    };
                    a.slots.getPtr(key).?.* = made;
                    spot.* = .{ key, made };
                    break :blk made;
                };
            }
            a.torn = a.torn or a.stamp ^ (@as(u64, size26) << 40) != stamp;
            l.stamp = if (a.stamp ^ (@as(u64, size26) << 40) == stamp) stamp else 0;
        }
        a.queue.clearRetainingCapacity();
        a.queue.ensureTotalCapacity(a.gpa, glyphs.len) catch return;
        var home: i16 = -1;
        var mixed = false;
        for (glyphs, l.slots) |g, slot| {
            if (slot.page < 0) continue;
            const gx = @round((origin[0] + g.x) * scale);
            const gy = @round((origin[1] + g.y) * scale);
            const quad: paint.Quad = .{
                .dest = .{
                    .x = (gx + @as(f32, @floatFromInt(slot.left))) / scale,
                    .y = (gy - @as(f32, @floatFromInt(slot.top))) / scale,
                    .w = @as(f32, @floatFromInt(slot.w)) / scale,
                    .h = @as(f32, @floatFromInt(slot.h)) / scale,
                },
                .source = .{
                    .x = @floatFromInt(slot.x),
                    .y = @floatFromInt(slot.y),
                    .w = @floatFromInt(slot.w),
                    .h = @floatFromInt(slot.h),
                },
            };
            mixed = mixed or (home != -1 and home != slot.page);
            home = slot.page;
            a.queue.appendAssumeCapacity(.{ .page = slot.page, .quad = quad });
        }
        if (home < 0) return;
        a.quads.ensureTotalCapacity(a.gpa, a.queue.items.len) catch return;
        for (a.pages.items, 0..) |*page, index| {
            if (!page.live or (!mixed and index != home)) continue;
            a.quads.clearRetainingCapacity();
            for (a.queue.items) |item| {
                if (item.page == index) a.quads.appendAssumeCapacity(item.quad);
            }
            if (a.quads.items.len == 0) continue;
            page.used = true;
            a.painter.masks(page.mask, a.quads.items, color);
        }
    }
};
