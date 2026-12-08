// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const c = @import("text_c");
const unicode = @import("unicode");
const Style = @import("text.zig").Style;
const Fonts = @import("fonts.zig").Fonts;

const Allocator = std.mem.Allocator;

pub const Glyph = struct { id: u32, x: f32, y: f32, advance: f32 };
pub const Run = struct { face: u16, level: u8, ascent: f32, descent: f32 };
pub const Cluster = struct {
    start: u32,
    end: u32,
    advance: f32,
    glyph: u32,
    count: u32,
    run: u32,
    space: bool,
    forced: bool = false,
    opening: bool = false,
};

pub const Paragraph = struct {
    glyphs: []Glyph,
    clusters: []Cluster,
    runs: []Run,
    ascent: f32,
    descent: f32,
    ellipsis_face: u16,
    ellipsis: Glyph,
    rtl: bool,
};

pub fn packTag(tag: [4]u8) u32 {
    return (@as(u32, tag[0]) << 24) |
        (@as(u32, tag[1]) << 16) |
        (@as(u32, tag[2]) << 8) |
        @as(u32, tag[3]);
}

const Shaper = struct {
    fonts: *Fonts,
    buffer: *c.hb_buffer_t,
    arena: Allocator,
    text: []const u8,
    style: *const Style,
    glyphs: std.ArrayList(Glyph) = .empty,
    clusters: std.ArrayList(Cluster) = .empty,
    runs: std.ArrayList(Run) = .empty,

    fn run(s: *Shaper, face_index: usize, level: u8, start: usize, end: usize) !void {
        const face = &s.fonts.faces.items[face_index];
        const scale: c_int = @intFromFloat(@round(s.style.size * 64));
        c.hb_font_set_scale(face.hb, scale, scale);
        var extents: c.hb_font_extents_t = undefined;
        _ = c.hb_font_get_h_extents(face.hb, &extents);
        const run_index: u32 = @intCast(s.runs.items.len);
        try s.runs.append(s.arena, .{
            .face = @intCast(face_index),
            .level = level,
            .ascent = @as(f32, @floatFromInt(extents.ascender)) / 64,
            .descent = -@as(f32, @floatFromInt(extents.descender)) / 64,
        });
        c.hb_buffer_clear_contents(s.buffer);
        c.hb_buffer_add_utf8(
            s.buffer,
            s.text.ptr,
            @intCast(s.text.len),
            @intCast(start),
            @intCast(end - start),
        );
        c.hb_buffer_guess_segment_properties(s.buffer);
        const dir: c.hb_direction_t = if (level & 1 == 1)
            c.HB_DIRECTION_RTL
        else
            c.HB_DIRECTION_LTR;
        c.hb_buffer_set_direction(s.buffer, dir);
        if (s.style.language.len > 0) {
            const lang = c.hb_language_from_string(
                s.style.language.ptr,
                @intCast(s.style.language.len),
            );
            c.hb_buffer_set_language(s.buffer, lang);
        }
        var features: [18]c.hb_feature_t = undefined;
        var feature_count: c_uint = 0;
        if (s.style.writing_mode != .horizontal) {
            for ([_][]const u8{ "vert", "vrt2" }) |tag| {
                const ok = c.hb_feature_from_string(tag.ptr, 4, &features[feature_count]);
                if (ok != 0) feature_count += 1;
            }
        }
        const user_count = @min(s.style.features.len, 16);
        for (s.style.features[0..user_count]) |feat| {
            features[feature_count] = .{
                .tag = packTag(feat.tag),
                .value = feat.value,
                .start = 0,
                .end = c.HB_FEATURE_GLOBAL_END,
            };
            feature_count += 1;
        }
        _ = c.hb_shape_full(face.hb, s.buffer, &features, feature_count, null);
        var count: c_uint = 0;
        const infos = c.hb_buffer_get_glyph_infos(s.buffer, &count);
        const positions = c.hb_buffer_get_glyph_positions(s.buffer, &count);
        const first_cluster = s.clusters.items.len;
        try s.glyphs.ensureUnusedCapacity(s.arena, count);
        try s.clusters.ensureUnusedCapacity(s.arena, count);
        var i: usize = 0;
        while (i < count) {
            var j = i;
            var advance: f32 = 0;
            const base = s.glyphs.items.len;
            while (j < count and infos[j].cluster == infos[i].cluster) : (j += 1) {
                const a = @as(f32, @floatFromInt(positions[j].x_advance)) / 64;
                advance += a;
                try s.glyphs.append(s.arena, .{
                    .id = infos[j].codepoint,
                    .x = @as(f32, @floatFromInt(positions[j].x_offset)) / 64,
                    .y = @as(f32, @floatFromInt(positions[j].y_offset)) / 64,
                    .advance = a,
                });
            }
            s.glyphs.items[s.glyphs.items.len - 1].advance += s.style.letter_spacing;
            const start_at = infos[i].cluster;
            const b0 = s.text[start_at];
            const space = if (b0 < 0x80)
                b0 == ' ' or (b0 >= 0x09 and b0 <= 0x0d)
            else
                unicode.isWhitespace(scalarAt(s.text, start_at));
            const newline = b0 == '\n' or b0 == '\r';
            try s.clusters.append(s.arena, .{
                .start = start_at,
                .end = 0,
                .advance = if (newline) 0 else advance + s.style.letter_spacing,
                .glyph = @intCast(base),
                .count = @intCast(j - i),
                .run = run_index,
                .space = space,
            });
            i = j;
        }
        const added = s.clusters.items[first_cluster..];
        if (level & 1 == 1) std.mem.reverse(Cluster, added);
        for (added, 0..) |*cluster, k| {
            cluster.end = @intCast(if (k + 1 < added.len) added[k + 1].start else end);
        }
    }
};

fn scalarAt(text: []const u8, at: usize) u21 {
    const n = std.unicode.utf8ByteSequenceLength(text[at]) catch 1;
    return std.unicode.utf8Decode(text[at..@min(at + n, text.len)]) catch 0xfffd;
}

fn inherits(s: u21) bool {
    return s == 0x200d or s == 0xfe0f or s == 0xfe0e or
        (s >= 0x300 and s < 0x370) or unicode.isWhitespace(s);
}

fn ellipsisGlyph(
    fonts: *Fonts,
    buf: *c.hb_buffer_t,
    arena: Allocator,
    style: *const Style,
    dots: usize,
    scale: c_int,
    vertical: bool,
) !Glyph {
    const same = !vertical and style.features.len == 0 and fonts.ellipsis_face == dots and
        fonts.ellipsis_scale == scale and fonts.ellipsis_spacing == style.letter_spacing;
    if (same) return .{
        .id = fonts.ellipsis_id,
        .x = 0,
        .y = 0,
        .advance = fonts.ellipsis_advance,
    };
    var e: Shaper = .{
        .fonts = fonts,
        .buffer = buf,
        .arena = arena,
        .text = "\xe2\x80\xa6",
        .style = style,
    };
    try e.run(dots, 0, 0, 3);
    const ok = e.glyphs.items.len > 0 and e.clusters.items.len > 0;
    const g: Glyph = .{
        .id = if (ok) e.glyphs.items[0].id else 0,
        .x = 0,
        .y = 0,
        .advance = if (ok) e.clusters.items[0].advance else 0,
    };
    if (!vertical and style.features.len == 0) {
        fonts.ellipsis_face = @intCast(dots);
        fonts.ellipsis_scale = scale;
        fonts.ellipsis_spacing = style.letter_spacing;
        fonts.ellipsis_id = g.id;
        fonts.ellipsis_advance = g.advance;
    }
    return g;
}

pub fn shape(
    fonts: *Fonts,
    buf: *c.hb_buffer_t,
    arena: Allocator,
    text: []const u8,
    style: *const Style,
) !?Paragraph {
    const chain = fonts.chainStyled(
        style.families,
        style.weight,
        style.italic,
        style.language,
    ) orelse return null;
    const primary = fonts.covering(chain, ' ', false) orelse return null;
    const vertical = style.writing_mode != .horizontal;
    const direction: ?bool = if (style.direction) |d| switch (d) {
        .auto => null,
        .left_to_right => false,
        .right_to_left => true,
    } else null;
    const ascii = for (text) |b| {
        if (b >= 0x80) break false;
    } else true;
    var rtl = false;
    var s: Shaper = .{
        .fonts = fonts,
        .buffer = buf,
        .arena = arena,
        .text = text,
        .style = style,
    };
    if (ascii and direction != true and !vertical and fonts.asciiFace(chain) != null) {
        if (text.len > 0) try s.run(primary, 0, 0, text.len);
    } else {
        const levels = try arena.alloc(u8, text.len);
        if (vertical or (ascii and direction != true)) {
            @memset(levels, 0);
        } else rtl = unicode.bidi.levels(text, direction, levels);
        var it = std.unicode.Utf8Iterator{ .bytes = text, .i = 0 };
        var start: usize = 0;
        var face: usize = primary;
        var level: u8 = if (text.len > 0) levels[0] else 0;
        while (true) {
            const at = it.i;
            const scalar = it.nextCodepoint() orelse break;
            const emoji = scalar >= 0x1f300 and scalar < 0x1fb00;
            const cov = fonts.covering(chain, scalar, emoji) orelse primary;
            const wanted = if (at > start and inherits(scalar)) face else cov;
            if (at > start and (wanted != face or levels[at] != level)) {
                try s.run(face, level, start, at);
                start = at;
            }
            face = wanted;
            level = levels[at];
        }
        if (text.len > start) try s.run(face, level, start, text.len);
    }
    const scale: c_int = @intFromFloat(@round(style.size * 64));
    var ascent: f32 = 0;
    var descent: f32 = 0;
    if (s.runs.items.len > 0 and s.runs.items[0].face == primary) {
        ascent = s.runs.items[0].ascent;
        descent = s.runs.items[0].descent;
    } else {
        var extents: c.hb_font_extents_t = undefined;
        c.hb_font_set_scale(fonts.faces.items[primary].hb, scale, scale);
        _ = c.hb_font_get_h_extents(fonts.faces.items[primary].hb, &extents);
        ascent = @as(f32, @floatFromInt(extents.ascender)) / 64;
        descent = -@as(f32, @floatFromInt(extents.descender)) / 64;
    }
    const dots = fonts.covering(chain, 0x2026, false) orelse primary;
    const ellipsis = try ellipsisGlyph(fonts, buf, arena, style, dots, scale, vertical);
    const clusters = s.clusters.items;
    if (style.wrap or !ascii or std.mem.indexOfAny(u8, text, "\r\n") != null) {
        var from: usize = 0;
        var j: usize = 0;
        while (from < text.len) {
            const piece = unicode.line.next(text, from);
            if (piece.end < text.len) {
                while (j < clusters.len and clusters[j].start < piece.end) j += 1;
                if (j < clusters.len and clusters[j].start == piece.end) {
                    clusters[j].opening = true;
                    clusters[j].forced = piece.forced;
                }
            }
            from = piece.end;
        }
    }
    return .{
        .glyphs = s.glyphs.items,
        .clusters = clusters,
        .runs = s.runs.items,
        .ascent = ascent,
        .descent = descent,
        .ellipsis_face = @intCast(dots),
        .ellipsis = ellipsis,
        .rtl = rtl,
    };
}

test "packTag matches HarfBuzz tag packing for tnum and liga" {
    try std.testing.expectEqual(c.hb_tag_from_string("tnum", 4), packTag("tnum".*));
    try std.testing.expectEqual(c.hb_tag_from_string("zero", 4), packTag("zero".*));
    try std.testing.expectEqual(c.hb_tag_from_string("liga", 4), packTag("liga".*));
}
