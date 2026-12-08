// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const hash = std.hash.Wyhash.hash;
const units = @import("../units.zig");
const c = @import("text_c");
const paint = @import("../paint/paint.zig");
const features = @import("../features.zig");
const text = @import("text.zig");
const stacks = @import("../tokens.zig").font;
const Fonts = @import("fonts.zig").Fonts;
const Atlas = @import("atlas.zig").Atlas;
const Layout = lines.Layout;
const lines = @import("lines.zig");
const shape = @import("shape.zig");

const Allocator = std.mem.Allocator;
const Style = text.Style;
const Rect = text.Rect;

pub const Text = struct {
    gpa: Allocator,
    fonts: Fonts,
    atlas: Atlas,
    layouts: std.HashMapUnmanaged(u64, *lines.Layout, @import("../units.zig").Hashed, 80) = .empty,
    scratch: std.heap.ArenaAllocator,
    buffer: *c.hb_buffer_t,
    painter: *paint.Painter,

    pub fn open(gpa: Allocator, painter: *paint.Painter) text.Error!*Text {
        const t = try gpa.create(Text);
        errdefer gpa.destroy(t);
        t.* = .{
            .gpa = gpa,
            .fonts = try Fonts.init(gpa),
            .atlas = .{ .gpa = gpa, .painter = painter, .fonts = &t.fonts },
            .scratch = .init(std.heap.page_allocator),
            .buffer = c.hb_buffer_create() orelse return error.Unavailable,
            .painter = painter,
        };
        return t;
    }

    pub fn close(t: *Text) void {
        t.clear();
        t.layouts.deinit(t.gpa);
        t.atlas.deinit();
        t.fonts.deinit();
        t.scratch.deinit();
        c.hb_buffer_destroy(t.buffer);
        t.gpa.destroy(t);
    }

    fn clear(t: *Text) void {
        var it = t.layouts.valueIterator();
        while (it.next()) |l| l.*.destroy(t.gpa);
        t.layouts.clearRetainingCapacity();
    }

    pub fn setFonts(t: *Text, family: []const u8) !bool {
        const f = &t.fonts;
        if (std.mem.eql(u8, family, f.family)) return false;
        var skin: std.heap.ArenaAllocator = .init(t.gpa);
        errdefer skin.deinit();
        const a = skin.allocator();
        const own = try a.dupe(u8, family);
        const head: stacks.Families =
            if (own.len == 0) &.{} else try a.dupe([]const u8, &.{own});
        const ui = try std.mem.concat(a, []const u8, &.{ head, stacks.ui });
        const jp = try std.mem.concat(a, []const u8, &.{ head, stacks.jp });
        f.skin.deinit();
        f.skin = skin;
        f.family = own;
        f.ui = ui;
        f.jp = jp;
        f.dropChains();
        t.clear();
        return true;
    }

    pub fn trimLayouts(t: *Text, most: usize) void {
        for (t.atlas.pages.items) |*page| page.used = false;
        t.atlas.torn = false;
        if (t.layouts.count() <= most) return;
        const before = t.layouts.count();
        var it = t.layouts.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.*.used) {
                entry.value_ptr.*.used = false;
            } else {
                entry.value_ptr.*.destroy(t.gpa);
                t.layouts.removeByPtr(entry.key_ptr);
            }
        }
        if (t.layouts.count() != before) t.layouts.rehash(units.Hashed{});
    }

    pub fn trim(t: *Text, hidden: bool) void {
        if (hidden) {
            t.clear();
            t.atlas.trim();
        } else t.trimLayouts(0);
        t.atlas.pixels.clearAndFree(t.gpa);
        t.fonts.release();
        _ = t.scratch.reset(.free_all);
    }

    pub fn registerFontBytes(t: *Text, bytes: []const u8) !void {
        try t.fonts.registerFontBytes(bytes);
        t.clear();
    }

    pub fn registerFontFile(t: *Text, path: []const u8) !void {
        try t.fonts.registerFontFile(path);
        t.clear();
    }

    pub fn styleKey(bytes: []const u8, style: *const Style) u64 {
        var base = hash(0, bytes);
        const sizes = [_]f32{ style.size, style.line_height, style.letter_spacing };
        base = hash(base, std.mem.asBytes(&sizes));
        const direction: u16 = if (style.direction) |d| @backingInt(d) + 1 else 0;
        const settings = [_]u16{
            style.weight,
            @intFromBool(style.italic),
            @backingInt(style.alignment),
            @intFromBool(style.wrap),
            style.lines,
            @backingInt(style.writing_mode),
            direction,
        };
        base = hash(base, std.mem.asBytes(&settings));
        for (style.families) |name| base = hash(base, name);
        for (style.features) |feat| {
            const pair = [_]u32{ shape.packTag(feat.tag), feat.value };
            base = hash(base, std.mem.asBytes(&pair));
        }
        return hash(base, style.language);
    }

    fn layout(t: *Text, bytes: []const u8, limit: f32, block: f32, style: *const Style) ?*Layout {
        if (!(style.size > 0)) return null;
        const base = styleKey(bytes, style);
        const loose = (base ^ @as(u32, @bitCast(std.math.inf(f32)))) *% 0x9E3779B97F4A7C15;
        const near = if (style.alignment == .start) t.layouts.get(loose) else null;
        const roomy = block == 0;
        if (near) |held| if (held.width <= limit + 0.0625 and (roomy or held.height <= block)) {
            held.used = true;
            return held;
        };
        const free = (base ^ @as(u32, @bitCast(limit))) *% 0x9E3779B97F4A7C15;
        const key = (free ^ @as(u32, @bitCast(block))) *% 0xC2B2AE3D27D4EB4F;
        for ([_]u64{ free, key }) |at| if (t.layouts.get(at)) |held| {
            if (at != key and !roomy and held.height > block) continue;
            held.used = true;
            return held;
        };
        if (!std.unicode.utf8ValidateSlice(bytes)) return null;
        _ = t.scratch.reset(.{ .retain_with_limit = 64 * 1024 });
        const arena = t.scratch.allocator();
        const shaped = shape.shape(&t.fonts, t.buffer, arena, bytes, style) catch return null;
        const paragraph = shaped orelse return null;
        const building = lines.build(t.gpa, arena, &paragraph, bytes, style, limit, block);
        const built = building catch return null;
        t.layouts.put(t.gpa, if (block == 0 or built.height <= block) free else key, built) catch {
            built.destroy(t.gpa);
            return null;
        };
        return built;
    }

    fn area(t: *Text, bytes: []const u8, width: f32, height: f32, style: *const Style) ?*Layout {
        const flip = style.writing_mode != .horizontal;
        return t.layout(bytes, if (flip) height else width, if (flip) width else height, style);
    }

    fn top(l: *const lines.Layout, height: f32, style: *const Style) f32 {
        return if (style.writing_mode == .horizontal)
            lines.blockTop(height, l.height, style.vertical)
        else
            0;
    }

    pub fn measure(t: *Text, bytes: []const u8, width: f32, style: *const Style) [2]f32 {
        const l = t.layout(bytes, width, 0, style) orelse return .{ 0, 0 };
        return .{ l.width, l.height };
    }

    pub fn draw(t: *Text, bytes: []const u8, rect: Rect, style: *const Style) void {
        const alpha = style.color[3] * style.alpha;
        if (bytes.len == 0 or !(rect.w > 0) or !(rect.h > 0) or !(alpha > 0)) return;
        const direct = style.alignment == .start and !style.wrap;
        const free = if (!direct and style.writing_mode == .horizontal)
            t.layout(bytes, std.math.inf(f32), 0, style)
        else
            null;
        const fits = if (free) |f| f.width <= rect.w + 0.0625 and f.height <= rect.h else false;
        const l = if (fits) free.? else t.area(bytes, rect.w, rect.h, style) orelse return;
        const shift: f32 = if (fits) (rect.w - l.width) * @as(f32, switch (style.alignment) {
            .start => 0,
            .center => 0.5,
            .end => 1,
        }) else 0;
        var color = style.color;
        color[3] = alpha;
        t.atlas.draw(l, .{ rect.x + shift, rect.y + top(l, rect.h, style) }, style.size, color);
    }

    pub fn hit(t: *Text, bytes: []const u8, size: [2]f32, style: *const Style, point: [2]f32) u32 {
        const l = t.area(bytes, size[0], size[1], style) orelse return 0;
        return lines.hit(l, bytes, top(l, size[1], style), point);
    }

    pub fn caret(t: *Text, bytes: []const u8, size: [2]f32, style: *const Style, offset: u32) Rect {
        const l = t.area(bytes, size[0], size[1], style) orelse return .{ .w = 1, .h = style.size };
        return lines.caret(l, top(l, size[1], style), style.size, offset);
    }

    pub fn selection(
        t: *Text,
        arena: Allocator,
        bytes: []const u8,
        size: [2]f32,
        style: *const Style,
        first: u32,
        last: u32,
    ) []const Rect {
        const l = t.area(bytes, size[0], size[1], style) orelse return &.{};
        return lines.selection(l, arena, top(l, size[1], style), first, last);
    }
};

test "a rest trim of a shown window gives the mapped font pages back" {
    const gpa = std.testing.allocator;
    const t = try Text.open(gpa, undefined);
    defer t.close();
    const pages = std.heap.page_allocator;
    const data = try pages.alloc(u8, std.heap.pageSize());
    defer pages.free(data);
    @memset(data, 7);
    try t.fonts.faces.append(gpa, .{
        .ft = null,
        .hb = undefined,
        .data = data,
        .path = undefined,
        .index = 0,
        .color = false,
        .scalable = true,
        .han = true,
    });
    defer _ = t.fonts.faces.pop();
    t.trim(false);
    try std.testing.expectEqual(@as(u8, 0), data[0]);
}

test "a rest trim drops the layouts that no frame used since the previous rest" {
    const gpa = std.testing.allocator;
    const t = try Text.open(gpa, undefined);
    defer t.close();
    for ([_]bool{ true, false }, 0..) |used, key| {
        const held = try gpa.create(Layout);
        held.* = .{ .used = used };
        try t.layouts.put(gpa, key, held);
    }
    t.trim(false);
    try std.testing.expectEqual(@as(u32, 1), t.layouts.count());
    try std.testing.expect(!t.layouts.get(0).?.used);
    t.trim(false);
    try std.testing.expectEqual(@as(u32, 0), t.layouts.count());
}

test "layout cache key distinguishes OpenType features and italic" {
    const types = @import("../types.zig");
    const plain: Style = .{};
    const tnum_feats = [_]types.FontFeature{types.FontFeature.tnum};
    const tabular: Style = .{ .features = &tnum_feats };
    const italic_style: Style = .{ .italic = true };
    const k_plain = Text.styleKey("0123456789", &plain);
    const k_tnum = Text.styleKey("0123456789", &tabular);
    const k_italic = Text.styleKey("0123456789", &italic_style);
    try std.testing.expect(k_plain != k_tnum);
    try std.testing.expect(k_plain != k_italic);
    try std.testing.expect(k_tnum != k_italic);
}

test {
    _ = shape;
    _ = @import("fonts.zig");
    if (comptime features.active.rich_text) _ = @import("rich.zig");
}
