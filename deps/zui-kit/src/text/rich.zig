// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const unicode = @import("unicode");
const types = @import("../types.zig");
const paint_mod = @import("../paint/paint.zig");
const text = @import("text.zig");

const Allocator = std.mem.Allocator;
const inf = std.math.inf(f32);

pub const Span = struct {
    text: []const u8,
    color: ?types.Color = null,
    background: ?types.Color = null,
    capsule_radius: f32 = 4,
    capsule_pad: [2]f32 = .{ 4, 1 },
    weight: u16 = 400,
    italic: bool = false,
    font_size_scale: f32 = 1,
    font_families: []const []const u8 = &.{},
    features: []const types.FontFeature = &.{},
    underline: bool = false,
    strikethrough: bool = false,
    link_id: ?u32 = null,
};

pub const Fragment = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    span_index: usize,
    byte_start: usize,
    byte_end: usize,
    text: []const u8,
    link_id: ?u32 = null,
    baseline: f32,
    line_index: usize = 0,
    pad_x: f32 = 0,
    pad_y: f32 = 0,
};

pub const LineInfo = struct {
    y: f32,
    width: f32,
    height: f32,
    baseline: f32,
    first_frag: usize,
    frag_count: usize,
};

pub const Layout = struct {
    spans: []const Span = &.{},
    fragments: []const Fragment = &.{},
    lines: []const LineInfo = &.{},
    width: f32 = 0,
    height: f32 = 0,
    total_bytes: usize = 0,

    pub fn hitLink(self: *const Layout, x: f32, y: f32) ?u32 {
        for (self.fragments) |f| {
            const link = f.link_id orelse continue;
            if (x >= f.x and x <= f.x + f.w and y >= f.y and y <= f.y + f.h) return link;
        }
        return null;
    }

    pub fn byteOffsetAt(self: *const Layout, x: f32, y: f32) usize {
        if (self.lines.len == 0 or self.fragments.len == 0) return 0;
        var chosen: usize = self.lines.len - 1;
        if (y < self.lines[0].y) {
            chosen = 0;
        } else {
            for (self.lines, 0..) |line, idx| {
                if (y <= line.y + line.height) {
                    chosen = idx;
                    break;
                }
            }
        }
        const line = self.lines[chosen];
        if (line.frag_count == 0) {
            var k = chosen;
            while (k > 0) {
                k -= 1;
                const prev = self.lines[k];
                if (prev.frag_count > 0) {
                    return self.fragments[prev.first_frag + prev.frag_count - 1].byte_end;
                }
            }
            return 0;
        }
        const frags = self.fragments[line.first_frag .. line.first_frag + line.frag_count];
        if (x <= frags[0].x) return frags[0].byte_start;
        const last = frags[frags.len - 1];
        if (x >= last.x + last.w) return last.byte_end;
        for (frags) |f| {
            if (x <= f.x + f.w) return fragOffsetAt(f, x);
        }
        return last.byte_end;
    }

    pub fn rectsForRange(
        self: *const Layout,
        arena: Allocator,
        start: usize,
        end: usize,
    ) Allocator.Error![]const types.Rect {
        const lo = @min(start, end);
        const hi = @max(start, end);
        if (lo == hi or self.fragments.len == 0) return &.{};
        var out: std.ArrayList(types.Rect) = .empty;
        for (self.lines) |line| {
            if (line.frag_count == 0) continue;
            const frags = self.fragments[line.first_frag .. line.first_frag + line.frag_count];
            var open = false;
            var rx0: f32 = 0;
            var rx1: f32 = 0;
            for (frags) |f| {
                const a = @max(lo, f.byte_start);
                const b = @min(hi, f.byte_end);
                if (a >= b) {
                    if (open) {
                        try out.append(arena, .{
                            .x = rx0,
                            .y = line.y,
                            .w = rx1 - rx0,
                            .h = line.height,
                        });
                        open = false;
                    }
                    continue;
                }
                const fx0 = fragXForOffset(f, a);
                const fx1 = fragXForOffset(f, b);
                if (!open) {
                    rx0 = fx0;
                    rx1 = fx1;
                    open = true;
                } else if (fx0 <= rx1 + 0.5) {
                    rx1 = @max(rx1, fx1);
                } else {
                    try out.append(arena, .{
                        .x = rx0,
                        .y = line.y,
                        .w = rx1 - rx0,
                        .h = line.height,
                    });
                    rx0 = fx0;
                    rx1 = fx1;
                }
            }
            if (open) {
                try out.append(arena, .{
                    .x = rx0,
                    .y = line.y,
                    .w = rx1 - rx0,
                    .h = line.height,
                });
            }
        }
        return out.toOwnedSlice(arena);
    }

    pub fn paint(
        self: *const Layout,
        painter: *paint_mod.Painter,
        text_eng: *text.Text,
        origin: [2]f32,
        base_color: types.Color,
        base_style: text.Style,
    ) void {
        for (self.fragments) |f| {
            const span = self.spans[f.span_index];
            const color = span.color orelse base_color;
            if (span.background) |bg| {
                const cap_rect: types.Rect = .{
                    .x = origin[0] + f.x,
                    .y = origin[1] + f.y,
                    .w = f.w,
                    .h = f.h,
                };
                painter.fill(cap_rect, @splat(span.capsule_radius), bg);
            }
            var st = spanStyle(base_style, span);
            st.color = color;
            st.vertical = .middle;
            const inner_w = @max(0, f.w - 2 * f.pad_x);
            const inner_h = @max(0, f.h - 2 * f.pad_y);
            const text_rect: types.Rect = .{
                .x = origin[0] + f.x + f.pad_x,
                .y = origin[1] + f.y + f.pad_y,
                .w = inner_w,
                .h = inner_h,
            };
            if (f.text.len > 0 and inner_w > 0 and inner_h > 0) {
                text_eng.draw(f.text, text_rect, &st);
            }
            const line_thick = @max(1.0, st.size * 0.075);
            if (span.underline and inner_w > 0) {
                const uy = origin[1] + f.baseline + @max(1.0, st.size * 0.12);
                painter.fill(.{
                    .x = text_rect.x,
                    .y = uy,
                    .w = inner_w,
                    .h = line_thick,
                }, @splat(0), color);
            }
            if (span.strikethrough and inner_w > 0) {
                const sy = origin[1] + f.baseline - st.size * 0.32;
                painter.fill(.{
                    .x = text_rect.x,
                    .y = sy,
                    .w = inner_w,
                    .h = line_thick,
                }, @splat(0), color);
            }
        }
    }
};

fn spanStyle(base: text.Style, span: Span) text.Style {
    var st = base;
    st.size = @max(1.0, base.size * span.font_size_scale);
    st.weight = span.weight;
    st.italic = span.italic;
    if (span.font_families.len > 0) st.families = span.font_families;
    if (span.features.len > 0) st.features = span.features;
    st.wrap = false;
    st.lines = 1;
    st.alignment = .start;
    return st;
}

const Metrics = struct {
    w: f32,
    h: f32,
    ascent: f32,
    descent: f32,
};

fn measurePiece(text_eng: ?*text.Text, slice: []const u8, st: *const text.Style) Metrics {
    const fallback_h = if (st.line_height > 0) st.line_height else st.size * 1.35;
    if (slice.len == 0) {
        return .{
            .w = 0,
            .h = fallback_h,
            .ascent = fallback_h * 0.78,
            .descent = fallback_h * 0.22,
        };
    }
    if (text_eng) |eng| {
        const dim = eng.measure(slice, inf, st);
        const h = if (dim[1] > 0) dim[1] else fallback_h;
        return .{ .w = dim[0], .h = h, .ascent = h * 0.78, .descent = h * 0.22 };
    }
    const cols = unicode.displayWidth(slice);
    const w = @as(f32, @floatFromInt(cols)) * st.size * 0.6 +
        @as(f32, @floatFromInt(@max(cols, 1) - 1)) * st.letter_spacing;
    return .{
        .w = @max(0, w),
        .h = fallback_h,
        .ascent = fallback_h * 0.78,
        .descent = fallback_h * 0.22,
    };
}

fn fragWeight(slice: []const u8) f32 {
    const cols = unicode.displayWidth(slice);
    return @floatFromInt(cols);
}

fn fragOffsetAt(f: Fragment, x: f32) usize {
    const inner_x = f.x + f.pad_x;
    const inner_w = @max(0.001, f.w - 2 * f.pad_x);
    if (x <= inner_x) return f.byte_start;
    if (x >= inner_x + inner_w) return f.byte_end;
    const total = fragWeight(f.text);
    if (!(total > 0)) return f.byte_start;
    var best_off = f.byte_start;
    var best_dist = @abs(x - inner_x);
    var accum: f32 = 0;
    var local: usize = 0;
    var it = unicode.graphemes(f.text) catch {
        const frac = std.math.clamp((x - inner_x) / inner_w, 0, 1);
        const rel: usize = @intFromFloat(@round(frac * @as(f32, @floatFromInt(f.text.len))));
        return f.byte_start + @min(rel, f.text.len);
    };
    while (it.next()) |g| {
        accum += fragWeight(g);
        local += g.len;
        const gx = inner_x + inner_w * (accum / total);
        const dist = @abs(x - gx);
        if (dist < best_dist) {
            best_dist = dist;
            best_off = f.byte_start + local;
        }
    }
    return best_off;
}

fn fragXForOffset(f: Fragment, offset: usize) f32 {
    if (offset <= f.byte_start) return f.x;
    if (offset >= f.byte_end) return f.x + f.w;
    const rel = offset - f.byte_start;
    const inner_x = f.x + f.pad_x;
    const inner_w = @max(0, f.w - 2 * f.pad_x);
    const total = fragWeight(f.text);
    if (!(total > 0)) return inner_x;
    const prefix = fragWeight(f.text[0..@min(rel, f.text.len)]);
    return inner_x + inner_w * (prefix / total);
}

const Pending = struct {
    frag: Fragment,
    ascent: f32,
    descent: f32,
    local_start: usize,
    local_end: usize,
};

const Builder = struct {
    arena: Allocator,
    text_eng: ?*text.Text,
    base_style: text.Style,
    max_width: f32,
    wrap: bool,
    base_h: f32,
    base_asc: f32,
    base_desc: f32,
    frags: std.ArrayList(Fragment) = .empty,
    lines: std.ArrayList(LineInfo) = .empty,
    cur: std.ArrayList(Pending) = .empty,
    pen_x: f32 = 0,
    line_y: f32 = 0,
    max_line_w: f32 = 0,

    fn commitLine(b: *Builder, force_empty: bool) Allocator.Error!void {
        if (b.cur.items.len == 0 and !force_empty) return;
        const line_idx = b.lines.items.len;
        const first_frag = b.frags.items.len;
        var max_above = b.base_asc;
        var max_below = b.base_desc;
        var line_w: f32 = 0;
        for (b.cur.items) |p| {
            max_above = @max(max_above, p.ascent + p.frag.pad_y);
            max_below = @max(max_below, p.descent + p.frag.pad_y);
            line_w = @max(line_w, p.frag.x + p.frag.w);
        }
        const line_h = @max(b.base_h, max_above + max_below);
        const baseline = b.line_y + max_above;
        for (b.cur.items) |p| {
            var out = p.frag;
            out.line_index = line_idx;
            out.baseline = baseline;
            out.y = baseline - p.ascent - out.pad_y;
            try b.frags.append(b.arena, out);
        }
        try b.lines.append(b.arena, .{
            .y = b.line_y,
            .width = line_w,
            .height = line_h,
            .baseline = baseline,
            .first_frag = first_frag,
            .frag_count = b.cur.items.len,
        });
        b.max_line_w = @max(b.max_line_w, line_w);
        b.line_y += line_h;
        b.pen_x = 0;
        b.cur.clearRetainingCapacity();
    }

    fn placeUnit(
        b: *Builder,
        span: Span,
        span_idx: usize,
        st: *const text.Style,
        span_global_base: usize,
        local_start: usize,
        local_end: usize,
        pad_x: f32,
        pad_y: f32,
        soft_wrapped: *bool,
    ) Allocator.Error!void {
        if (local_start >= local_end) return;
        const piece = span.text[local_start..local_end];
        if (soft_wrapped.* and b.pen_x == 0 and isAsciiSpaces(piece)) return;
        soft_wrapped.* = false;

        if (b.cur.items.len > 0) {
            const prev = &b.cur.items[b.cur.items.len - 1];
            if (prev.frag.span_index == span_idx and prev.local_end == local_start) {
                const merged = span.text[prev.local_start..local_end];
                const m = measurePiece(b.text_eng, merged, st);
                const merged_w = m.w + 2 * pad_x;
                if (!b.wrap or prev.frag.x + merged_w <= b.max_width + 0.0625) {
                    prev.frag.text = merged;
                    prev.frag.byte_end = span_global_base + local_end;
                    prev.frag.w = merged_w;
                    prev.frag.h = m.h + 2 * pad_y;
                    prev.ascent = m.ascent;
                    prev.descent = m.descent;
                    prev.local_end = local_end;
                    b.pen_x = prev.frag.x + prev.frag.w;
                    return;
                }
            }
        }

        const m = measurePiece(b.text_eng, piece, st);
        const total_w = m.w + 2 * pad_x;
        if (b.wrap and b.pen_x > 0 and b.pen_x + total_w > b.max_width + 0.0625) {
            try b.commitLine(false);
            soft_wrapped.* = true;
            if (isAsciiSpaces(piece)) return;
            soft_wrapped.* = false;
        }
        if (b.wrap and total_w > b.max_width + 0.0625) {
            try b.placeByGraphemes(
                span,
                span_idx,
                st,
                span_global_base,
                local_start,
                local_end,
                pad_x,
                pad_y,
            );
            return;
        }
        try b.cur.append(b.arena, .{
            .frag = .{
                .x = b.pen_x,
                .y = 0,
                .w = total_w,
                .h = m.h + 2 * pad_y,
                .span_index = span_idx,
                .byte_start = span_global_base + local_start,
                .byte_end = span_global_base + local_end,
                .text = piece,
                .link_id = span.link_id,
                .baseline = 0,
                .pad_x = pad_x,
                .pad_y = pad_y,
            },
            .ascent = m.ascent,
            .descent = m.descent,
            .local_start = local_start,
            .local_end = local_end,
        });
        b.pen_x += total_w;
    }

    fn placeByGraphemes(
        b: *Builder,
        span: Span,
        span_idx: usize,
        st: *const text.Style,
        span_global_base: usize,
        local_start: usize,
        local_end: usize,
        pad_x: f32,
        pad_y: f32,
    ) Allocator.Error!void {
        var pos = local_start;
        while (pos < local_end) {
            if (b.pen_x > 0) try b.commitLine(false);
            var end = pos;
            var it = unicode.graphemes(span.text[pos..local_end]) catch {
                end = @min(pos + 1, local_end);
                const m = measurePiece(b.text_eng, span.text[pos..end], st);
                try b.cur.append(b.arena, .{
                    .frag = .{
                        .x = b.pen_x,
                        .y = 0,
                        .w = m.w + 2 * pad_x,
                        .h = m.h + 2 * pad_y,
                        .span_index = span_idx,
                        .byte_start = span_global_base + pos,
                        .byte_end = span_global_base + end,
                        .text = span.text[pos..end],
                        .link_id = span.link_id,
                        .baseline = 0,
                        .pad_x = pad_x,
                        .pad_y = pad_y,
                    },
                    .ascent = m.ascent,
                    .descent = m.descent,
                    .local_start = pos,
                    .local_end = end,
                });
                b.pen_x += m.w + 2 * pad_x;
                pos = end;
                continue;
            };
            var best_m = measurePiece(b.text_eng, "", st);
            while (it.next()) |g| {
                const cand_end = end + g.len;
                const cand_m = measurePiece(b.text_eng, span.text[pos..cand_end], st);
                const cand_w = cand_m.w + 2 * pad_x;
                if (end > pos and cand_w > b.max_width + 0.0625) break;
                end = cand_end;
                best_m = cand_m;
            }
            if (end == pos) end = @min(pos + 1, local_end);
            const slice = span.text[pos..end];
            const w = best_m.w + 2 * pad_x;
            try b.cur.append(b.arena, .{
                .frag = .{
                    .x = b.pen_x,
                    .y = 0,
                    .w = w,
                    .h = best_m.h + 2 * pad_y,
                    .span_index = span_idx,
                    .byte_start = span_global_base + pos,
                    .byte_end = span_global_base + end,
                    .text = slice,
                    .link_id = span.link_id,
                    .baseline = 0,
                    .pad_x = pad_x,
                    .pad_y = pad_y,
                },
                .ascent = best_m.ascent,
                .descent = best_m.descent,
                .local_start = pos,
                .local_end = end,
            });
            b.pen_x += w;
            pos = end;
            if (pos < local_end) try b.commitLine(false);
        }
    }
};

fn isAsciiSpaces(bytes: []const u8) bool {
    if (bytes.len == 0) return false;
    for (bytes) |ch| if (ch != ' ' and ch != '\t') return false;
    return true;
}

pub fn layoutSpans(
    arena: Allocator,
    text_eng: ?*text.Text,
    spans: []const Span,
    base_style: text.Style,
    max_width: f32,
) Allocator.Error!Layout {
    if (spans.len == 0) return .{ .spans = spans };
    const base_m = measurePiece(text_eng, "", &base_style);
    var b: Builder = .{
        .arena = arena,
        .text_eng = text_eng,
        .base_style = base_style,
        .max_width = max_width,
        .wrap = max_width > 0 and std.math.isFinite(max_width),
        .base_h = base_m.h,
        .base_asc = base_m.ascent,
        .base_desc = base_m.descent,
    };
    var global_off: usize = 0;
    var soft_wrapped = false;
    for (spans, 0..) |span, span_idx| {
        const span_base = global_off;
        global_off += span.text.len;
        if (span.text.len == 0) continue;
        const st = spanStyle(base_style, span);
        const pad_x: f32 = if (span.background != null) span.capsule_pad[0] else 0;
        const pad_y: f32 = if (span.background != null) span.capsule_pad[1] else 0;
        var pos: usize = 0;
        while (pos < span.text.len) {
            if (span.text[pos] == '\n') {
                try b.commitLine(true);
                soft_wrapped = false;
                pos += 1;
                continue;
            }
            if (span.text[pos] == '\r') {
                try b.commitLine(true);
                soft_wrapped = false;
                pos += if (pos + 1 < span.text.len and span.text[pos + 1] == '\n') 2 else 1;
                continue;
            }
            const piece = unicode.line.next(span.text, pos);
            var end = piece.end;
            var forced = piece.forced;
            var visible_end = end;
            while (visible_end > pos and
                (span.text[visible_end - 1] == '\n' or span.text[visible_end - 1] == '\r'))
            {
                visible_end -= 1;
                forced = true;
            }
            if (visible_end > pos) {
                try b.placeUnit(
                    span,
                    span_idx,
                    &st,
                    span_base,
                    pos,
                    visible_end,
                    pad_x,
                    pad_y,
                    &soft_wrapped,
                );
            }
            if (forced) {
                try b.commitLine(true);
                soft_wrapped = false;
            }
            if (end <= pos) end = pos + 1;
            pos = end;
        }
    }
    if (b.cur.items.len > 0 or b.lines.items.len == 0) {
        try b.commitLine(b.lines.items.len == 0);
    }
    return .{
        .spans = spans,
        .fragments = try b.frags.toOwnedSlice(arena),
        .lines = try b.lines.toOwnedSlice(arena),
        .width = b.max_line_w,
        .height = b.line_y,
        .total_bytes = global_off,
    };
}

test "multi-span wrapping, capsule bounds, link hit-testing, and range rects" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const spans = [_]Span{
        .{ .text = "Hello " },
        .{
            .text = "code_pill",
            .background = .{ 0.2, 0.2, 0.25, 1 },
            .capsule_radius = 4,
            .capsule_pad = .{ 5, 2 },
        },
        .{ .text = " click " },
        .{ .text = "docs", .underline = true, .link_id = 42 },
        .{ .text = " and more words here" },
    };
    const style: text.Style = .{ .size = 10 };
    const lay = try layoutSpans(a, null, &spans, style, 120);
    try std.testing.expect(lay.lines.len >= 2);
    try std.testing.expect(lay.width <= 120.1);
    try std.testing.expect(lay.height > 20);

    var pill_frag: ?Fragment = null;
    var link_frag: ?Fragment = null;
    for (lay.fragments) |f| {
        if (f.span_index == 1) pill_frag = f;
        if (f.span_index == 3) link_frag = f;
    }
    const pf = pill_frag orelse return error.TestUnexpectedResult;
    const expected_text_w = @as(f32, @floatFromInt("code_pill".len)) * 10 * 0.6;
    try std.testing.expectApproxEqAbs(expected_text_w + 10, pf.w, 0.1);
    try std.testing.expectApproxEqAbs(10 * 1.35 + 4, pf.h, 0.1);

    const lf = link_frag orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(?u32, 42), lay.hitLink(lf.x + lf.w * 0.5, lf.y + lf.h * 0.5));
    try std.testing.expectEqual(@as(?u32, null), lay.hitLink(pf.x + 2, pf.y + 2));
    try std.testing.expectEqual(@as(?u32, null), lay.hitLink(-5, -5));

    const off_start = lay.byteOffsetAt(0, 1);
    try std.testing.expectEqual(@as(usize, 0), off_start);
    const off_link = lay.byteOffsetAt(lf.x + lf.w * 0.5, lf.y + lf.h * 0.5);
    try std.testing.expect(off_link >= lf.byte_start and off_link <= lf.byte_end);

    const rects = try lay.rectsForRange(a, 0, lay.total_bytes);
    try std.testing.expectEqual(lay.lines.len, rects.len);
    for (rects) |r| try std.testing.expect(r.w > 0 and r.h > 0);
    const empty_rects = try lay.rectsForRange(a, 5, 5);
    try std.testing.expectEqual(@as(usize, 0), empty_rects.len);
}

test "rich layout wraps oversized words on grapheme boundaries and respects explicit newlines" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const spans = [_]Span{
        .{ .text = "abcdefghij\nxy" },
    };
    const lay = try layoutSpans(a, null, &spans, .{ .size = 10 }, 24);
    try std.testing.expect(lay.lines.len >= 4);
    for (lay.fragments) |f| try std.testing.expect(f.w <= 24.1);
    const last = lay.fragments[lay.fragments.len - 1];
    try std.testing.expectEqualStrings("xy", last.text);
}
