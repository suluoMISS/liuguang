// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const unicode = @import("unicode");
const Style = @import("text.zig").Style;
const Rect = @import("../units.zig").Rect;
const shape = @import("shape.zig");

const Allocator = std.mem.Allocator;

pub const PGlyph = struct { face: u16, id: u32, x: f32, y: f32 };
pub const PCluster = struct { start: u32, end: u32, x: f32, width: f32, rtl: bool };
pub const PLine = struct {
    start: u32,
    end: u32,
    x: f32,
    top: f32,
    width: f32,
    height: f32,
    cluster: u32,
    clusters: u32,
};

pub const Layout = struct {
    glyphs: []PGlyph = &.{},
    clusters: []PCluster = &.{},
    lines: []PLine = &.{},
    width: f32 = 0,
    height: f32 = 0,
    used: bool = true,
    slots: []@import("atlas.zig").Slot = &.{},
    stamp: u64 = 0,

    pub fn destroy(l: *Layout, gpa: Allocator) void {
        gpa.free(l.glyphs);
        gpa.free(l.clusters);
        gpa.free(l.lines);
        gpa.free(l.slots);
        gpa.destroy(l);
    }
};

const Range = struct {
    first: usize,
    last: usize,
    omitted: bool = false,
    advance: f32 = 0,
    ascent: f32 = 0,
    descent: f32 = 0,
};
const Piece = struct { run: usize, first: usize, last: usize, level: u8, ellipsis: bool = false };

fn lineHeight(style: *const Style, r: Range) f32 {
    return if (style.line_height > 0) style.line_height else r.ascent + r.descent;
}

pub fn build(
    gpa: Allocator,
    scratch: Allocator,
    p: *const shape.Paragraph,
    text: []const u8,
    style: *const Style,
    limit: f32,
    block: f32,
) !*Layout {
    const cl = p.clusters;
    const wrap = style.wrap and limit > 0;
    const room = limit + 0.0625;
    var ranges: std.ArrayList(Range) = .empty;
    var start: usize = 0;
    var index: usize = 0;
    var used: f32 = 0;
    var candidate: ?usize = null;
    while (index < cl.len) {
        const cluster = cl[index];
        if (index > start and cluster.forced) {
            try ranges.append(scratch, .{ .first = start, .last = index });
            start = index;
            used = 0;
            candidate = null;
        }
        if (wrap and index > start) {
            if (cluster.opening) candidate = index;
            if (!cluster.space and used + cluster.advance > room) {
                const cut = if (candidate != null and candidate.? > start) candidate.? else index;
                try ranges.append(scratch, .{ .first = start, .last = cut });
                start = cut;
                index = cut;
                used = 0;
                candidate = null;
                continue;
            }
        }
        used += cluster.advance;
        index += 1;
    }
    try ranges.append(scratch, .{ .first = start, .last = cl.len });
    for (ranges.items) |*r| {
        r.ascent = p.ascent;
        r.descent = p.descent;
        for (cl[r.first..r.last]) |cluster| {
            r.ascent = @max(r.ascent, p.runs[cluster.run].ascent);
            r.descent = @max(r.descent, p.runs[cluster.run].descent);
        }
    }
    var shown = ranges.items.len;
    if (wrap) {
        var bottom: f32 = 0;
        for (ranges.items, 0..) |r, line| {
            const h = lineHeight(style, r);
            const over_lines = style.lines > 0 and line >= style.lines;
            const over_block = block > 0 and bottom + h > block;
            if (line > 0 and (over_lines or over_block)) {
                shown = line;
                break;
            }
            bottom += h;
        }
    }
    if (shown < ranges.items.len) ranges.items[shown - 1].omitted = true;
    const rs = ranges.items[0..shown];
    for (rs, 0..) |*r, line| {
        const next_soft = line + 1 < ranges.items.len and
            ranges.items[line + 1].first < cl.len and
            !cl[ranges.items[line + 1].first].forced;
        if (next_soft or r.omitted) {
            while (r.last > r.first and cl[r.last - 1].space) : (r.last -= 1) {}
        }
        for (cl[r.first..r.last]) |cluster| r.advance += cluster.advance;
        if (r.advance > room) r.omitted = true;
        if (r.omitted) {
            while (r.last > r.first and
                (r.advance + p.ellipsis.advance > room or cl[r.last - 1].space))
            {
                r.last -= 1;
                r.advance -= cl[r.last].advance;
            }
            r.advance += p.ellipsis.advance;
        }
    }
    var longest: f32 = 0;
    var thickness: f32 = 0;
    for (rs) |r| {
        longest = @max(longest, r.advance);
        thickness += lineHeight(style, r);
    }
    const vertical = style.writing_mode != .horizontal;
    const layout = try gpa.create(Layout);
    layout.* = .{};
    errdefer layout.destroy(gpa);
    layout.width = if (vertical) thickness else longest;
    layout.height = if (vertical) longest else thickness;
    var glyphs = try std.ArrayList(PGlyph).initCapacity(gpa, p.glyphs.len + shown);
    errdefer glyphs.deinit(gpa);
    var clusters = try std.ArrayList(PCluster).initCapacity(gpa, cl.len);
    errdefer clusters.deinit(gpa);
    var lines = try std.ArrayList(PLine).initCapacity(gpa, shown);
    errdefer lines.deinit(gpa);
    var pieces: std.ArrayList(Piece) = .empty;
    const base: u8 = @intFromBool(p.rtl);
    var before: f32 = 0;
    for (rs) |r| {
        const natural = r.ascent + r.descent;
        const height = lineHeight(style, r);
        const text_start: u32 = if (r.first < cl.len) cl[r.first].start else @intCast(text.len);
        const text_end: u32 = if (r.last > r.first) cl[r.last - 1].end else text_start;
        const first_cluster = clusters.items.len;
        if (vertical) {
            const center = if (style.writing_mode == .vertical_lr)
                before + height / 2
            else
                thickness - before - height / 2;
            var pen: f32 = 0;
            for (cl[r.first..r.last]) |cluster| {
                var along = pen;
                if (!cluster.space) for (p.glyphs[cluster.glyph..][0..cluster.count]) |g| {
                    glyphs.appendAssumeCapacity(.{
                        .face = p.runs[cluster.run].face,
                        .id = g.id,
                        .x = center + g.x,
                        .y = along - g.y,
                    });
                    along += g.advance;
                };
                clusters.appendAssumeCapacity(.{
                    .start = cluster.start,
                    .end = cluster.end,
                    .x = pen,
                    .width = cluster.advance,
                    .rtl = false,
                });
                pen += cluster.advance;
            }
            if (r.omitted) glyphs.appendAssumeCapacity(.{
                .face = p.ellipsis_face,
                .id = p.ellipsis.id,
                .x = center - p.ellipsis.advance / 2,
                .y = pen + r.ascent,
            });
            lines.appendAssumeCapacity(.{
                .start = text_start,
                .end = text_end,
                .x = center - height / 2,
                .top = 0,
                .width = height,
                .height = r.advance,
                .cluster = @intCast(first_cluster),
                .clusters = @intCast(clusters.items.len - first_cluster),
            });
            before += height;
            continue;
        }
        pieces.clearRetainingCapacity();
        for (r.first..r.last) |position| {
            const run = cl[position].run;
            if (pieces.items.len > 0 and pieces.items[pieces.items.len - 1].run == run) {
                pieces.items[pieces.items.len - 1].last = position + 1;
                continue;
            }
            try pieces.append(scratch, .{
                .run = run,
                .first = position,
                .last = position + 1,
                .level = p.runs[run].level,
            });
        }
        if (r.omitted) try pieces.append(scratch, .{
            .run = 0,
            .first = 0,
            .last = 0,
            .level = base,
            .ellipsis = true,
        });
        var level: u8 = 2;
        while (level >= 1) : (level -= 1) {
            var from: usize = 0;
            while (from < pieces.items.len) {
                if (pieces.items[from].level < level) {
                    from += 1;
                    continue;
                }
                var to = from;
                while (to + 1 < pieces.items.len and pieces.items[to + 1].level >= level) to += 1;
                std.mem.reverse(Piece, pieces.items[from .. to + 1]);
                from = to + 1;
            }
        }
        const factor: f32 = switch (style.alignment) {
            .start => 0,
            .center => 0.5,
            .end => 1,
        };
        const x: f32 = if (limit > 0 and std.math.isFinite(limit))
            @max(0, limit - r.advance) * factor
        else
            0;
        const baseline = before + (height - natural) / 2 + r.ascent;
        var pen = x;
        for (pieces.items) |piece| {
            if (piece.ellipsis) {
                glyphs.appendAssumeCapacity(.{
                    .face = p.ellipsis_face,
                    .id = p.ellipsis.id,
                    .x = pen,
                    .y = baseline,
                });
                pen += p.ellipsis.advance;
                continue;
            }
            const rtl = piece.level & 1 == 1;
            for (0..piece.last - piece.first) |step| {
                const cluster = cl[if (rtl) piece.last - 1 - step else piece.first + step];
                var along = pen;
                if (!cluster.space) for (p.glyphs[cluster.glyph..][0..cluster.count]) |g| {
                    glyphs.appendAssumeCapacity(.{
                        .face = p.runs[piece.run].face,
                        .id = g.id,
                        .x = along + g.x,
                        .y = baseline - g.y,
                    });
                    along += g.advance;
                };
                clusters.appendAssumeCapacity(.{
                    .start = cluster.start,
                    .end = cluster.end,
                    .x = pen,
                    .width = cluster.advance,
                    .rtl = rtl,
                });
                pen += cluster.advance;
            }
        }
        lines.appendAssumeCapacity(.{
            .start = text_start,
            .end = text_end,
            .x = x,
            .top = before,
            .width = r.advance,
            .height = height,
            .cluster = @intCast(first_cluster),
            .clusters = @intCast(clusters.items.len - first_cluster),
        });
        before += height;
    }
    layout.glyphs = try glyphs.toOwnedSlice(gpa);
    layout.clusters = try clusters.toOwnedSlice(gpa);
    layout.lines = try lines.toOwnedSlice(gpa);
    return layout;
}

pub fn blockTop(height: f32, block: f32, vertical: @FieldType(Style, "vertical")) f32 {
    return switch (vertical) {
        .top => 0,
        .middle => (height - block) / 2,
        .bottom => height - block,
    };
}

fn edge(cluster: PCluster, part: f32) f32 {
    return cluster.x + cluster.width * if (cluster.rtl) 1 - part else part;
}

fn fraction(cluster: PCluster, offset: usize) f32 {
    const num = @as(f32, @floatFromInt(offset - cluster.start));
    const den = @as(f32, @floatFromInt(@max(1, cluster.end - cluster.start)));
    return num / den;
}

pub fn hit(l: *const Layout, text: []const u8, top: f32, point: [2]f32) u32 {
    if (l.lines.len == 0) return 0;
    var line = l.lines[0];
    for (l.lines) |candidate| if (candidate.top <= point[1] - top) {
        line = candidate;
    };
    var best: usize = line.start;
    var distance: f32 = std.math.inf(f32);
    for (l.clusters[line.cluster..][0..line.clusters]) |cluster| {
        var at: usize = cluster.start;
        var graphemes = unicode.graphemes(text[cluster.start..cluster.end]) catch continue;
        while (true) {
            const away = @abs(point[0] - edge(cluster, fraction(cluster, at)));
            if (away < distance) {
                distance = away;
                best = at;
            }
            at += (graphemes.next() orelse break).len;
        }
    }
    return @intCast(best);
}

pub fn caret(l: *const Layout, top: f32, height: f32, offset: usize) Rect {
    if (l.lines.len == 0) return .{ .y = top, .w = 1, .h = height };
    var line = l.lines[0];
    for (l.lines) |candidate| if (candidate.start <= offset) {
        line = candidate;
    };
    var x = line.x;
    var after: i64 = -1;
    for (l.clusters[line.cluster..][0..line.clusters]) |cluster| {
        if (offset >= cluster.start and offset < cluster.end) {
            x = edge(cluster, fraction(cluster, offset));
            break;
        }
        if (cluster.end <= offset and cluster.end > after) {
            after = cluster.end;
            x = if (cluster.rtl) cluster.x else cluster.x + cluster.width;
        }
    }
    return .{ .x = x, .y = line.top + top, .w = 1, .h = line.height };
}

pub fn selection(
    l: *const Layout,
    arena: Allocator,
    top: f32,
    first: usize,
    last: usize,
) []const Rect {
    const low = @min(first, last);
    const high = @max(first, last);
    var out: std.ArrayList(Rect) = .empty;
    if (low == high) return &.{};
    for (l.lines) |line| {
        var open = false;
        var left: f32 = 0;
        var right: f32 = 0;
        for (l.clusters[line.cluster..][0..line.clusters]) |cluster| {
            const a = @max(low, cluster.start);
            const b = @min(high, cluster.end);
            if (a >= b) {
                if (open) {
                    const r: Rect = .{
                        .x = left,
                        .y = line.top + top,
                        .w = right - left,
                        .h = line.height,
                    };
                    out.append(arena, r) catch {};
                }
                open = false;
                continue;
            }
            var near = fraction(cluster, a);
            var far = fraction(cluster, b);
            if (cluster.rtl) {
                const t = near;
                near = 1 - far;
                far = 1 - t;
            }
            if (!open) {
                left = cluster.x + cluster.width * near;
                open = true;
            }
            right = cluster.x + cluster.width * far;
        }
        if (open) {
            const r: Rect = .{
                .x = left,
                .y = line.top + top,
                .w = right - left,
                .h = line.height,
            };
            out.append(arena, r) catch {};
        }
    }
    return out.items;
}
