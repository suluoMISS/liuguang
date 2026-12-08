// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const types = @import("../types.zig");
const units = @import("../units.zig");
const tokens = @import("../tokens.zig");
const Painter = @import("../paint/painter.zig").Painter;
const text_mod = @import("../text/text.zig");
const syntax = @import("syntax.zig");

const Allocator = std.mem.Allocator;
const Rect = units.Rect;
const Color = units.Color;
const Text = text_mod.Text;

pub const LineSpan = struct {
    start: u32,
    end: u32,
};

pub const VisibleRange = struct {
    first: usize,
    last: usize,
};

pub const LineIndex = struct {
    lines: []const LineSpan = &.{},

    pub fn build(arena: Allocator, source: []const u8) Allocator.Error!LineIndex {
        var list: std.ArrayList(LineSpan) = .empty;
        var start: usize = 0;
        var i: usize = 0;
        while (i < source.len) : (i += 1) {
            if (source[i] == '\n') {
                const end = if (i > start and source[i - 1] == '\r') i - 1 else i;
                try list.append(arena, .{
                    .start = @intCast(start),
                    .end = @intCast(end),
                });
                start = i + 1;
            }
        }
        const tail_end = if (source.len > start and source[source.len - 1] == '\r')
            source.len - 1
        else
            source.len;
        try list.append(arena, .{
            .start = @intCast(start),
            .end = @intCast(tail_end),
        });
        return .{ .lines = list.items };
    }

    pub fn lineCount(idx: LineIndex) usize {
        return idx.lines.len;
    }

    pub fn lineText(idx: LineIndex, source: []const u8, line: usize) []const u8 {
        if (line >= idx.lines.len) return "";
        const span = idx.lines[line];
        if (span.start > source.len or span.end > source.len or span.end < span.start) return "";
        return source[span.start..span.end];
    }

    pub fn lineAtOffset(idx: LineIndex, offset: usize) usize {
        if (idx.lines.len == 0) return 0;
        var lo: usize = 0;
        var hi: usize = idx.lines.len;
        while (lo + 1 < hi) {
            const mid = lo + (hi - lo) / 2;
            if (idx.lines[mid].start <= offset) lo = mid else hi = mid;
        }
        return lo;
    }

    pub fn offsetToLineCol(idx: LineIndex, offset: usize) [2]u32 {
        const line = idx.lineAtOffset(offset);
        const start = if (line < idx.lines.len) idx.lines[line].start else 0;
        const col = if (offset >= start) offset - start else 0;
        return .{ @intCast(line), @intCast(col) };
    }

    pub fn visibleWindow(
        idx: LineIndex,
        scroll_y: f32,
        viewport_h: f32,
        line_height: f32,
        overscan: usize,
    ) VisibleRange {
        if (idx.lines.len == 0 or line_height <= 0 or viewport_h <= 0) {
            return .{ .first = 0, .last = 0 };
        }
        const top = @max(0.0, scroll_y);
        const raw_first: usize = @intFromFloat(@floor(top / line_height));
        const raw_last: usize = @intFromFloat(@ceil((top + viewport_h) / line_height));
        const first = if (raw_first > overscan) raw_first - overscan else 0;
        const last = @min(idx.lines.len, raw_last + overscan);
        return .{ .first = @min(first, idx.lines.len), .last = last };
    }
};

pub const Severity = enum(u8) {
    info,
    hint,
    warning,
    err,

    pub fn color(s: Severity) Color {
        return switch (s) {
            .err => .{ 0.95, 0.34, 0.38, 1 },
            .warning => .{ 0.94, 0.72, 0.24, 1 },
            .info => .{ 0.38, 0.68, 0.98, 1 },
            .hint => .{ 0.56, 0.62, 0.68, 0.9 },
        };
    }
};

pub const Diagnostic = struct {
    line: u32,
    col_start: u32,
    col_end: u32,
    severity: Severity = .err,
    message: []const u8 = "",
};

pub const Selection = struct {
    start_line: u32 = 0,
    start_col: u32 = 0,
    end_line: u32 = 0,
    end_col: u32 = 0,

    pub fn isEmpty(s: Selection) bool {
        return s.start_line == s.end_line and s.start_col == s.end_col;
    }

    pub fn normalized(s: Selection) Selection {
        if (s.start_line < s.end_line or
            (s.start_line == s.end_line and s.start_col <= s.end_col))
        {
            return s;
        }
        return .{
            .start_line = s.end_line,
            .start_col = s.end_col,
            .end_line = s.start_line,
            .end_col = s.start_col,
        };
    }
};

pub const FindBar = struct {
    pub const Match = struct {
        start: u32,
        end: u32,
        line: u32,
        col: u32,
    };

    open: bool = false,
    query: []const u8 = "",
    case_sensitive: bool = false,
    matches: []const Match = &.{},
    active_index: usize = 0,

    pub fn update(
        fb: *FindBar,
        arena: Allocator,
        source: []const u8,
    ) Allocator.Error!void {
        if (fb.query.len == 0 or source.len < fb.query.len) {
            fb.matches = &.{};
            fb.active_index = 0;
            return;
        }
        var list: std.ArrayList(Match) = .empty;
        var line: u32 = 0;
        var line_start: usize = 0;
        var i: usize = 0;
        while (i + fb.query.len <= source.len) {
            const matched = if (fb.case_sensitive)
                std.mem.eql(u8, source[i .. i + fb.query.len], fb.query)
            else
                std.ascii.eqlIgnoreCase(source[i .. i + fb.query.len], fb.query);
            if (matched) {
                try list.append(arena, .{
                    .start = @intCast(i),
                    .end = @intCast(i + fb.query.len),
                    .line = line,
                    .col = @intCast(i - line_start),
                });
                var step = i;
                const next_i = i + fb.query.len;
                while (step < next_i) : (step += 1) {
                    if (source[step] == '\n') {
                        line += 1;
                        line_start = step + 1;
                    }
                }
                i = next_i;
            } else {
                if (source[i] == '\n') {
                    line += 1;
                    line_start = i + 1;
                }
                i += 1;
            }
        }
        fb.matches = list.items;
        if (fb.matches.len == 0) {
            fb.active_index = 0;
        } else if (fb.active_index >= fb.matches.len) {
            fb.active_index = 0;
        }
    }

    pub fn next(fb: *FindBar) ?Match {
        if (fb.matches.len == 0) return null;
        fb.active_index = (fb.active_index + 1) % fb.matches.len;
        return fb.matches[fb.active_index];
    }

    pub fn prev(fb: *FindBar) ?Match {
        if (fb.matches.len == 0) return null;
        fb.active_index = (fb.active_index + fb.matches.len - 1) % fb.matches.len;
        return fb.matches[fb.active_index];
    }

    pub fn active(fb: *const FindBar) ?Match {
        if (fb.matches.len == 0 or fb.active_index >= fb.matches.len) return null;
        return fb.matches[fb.active_index];
    }
};

pub const CodeView = struct {
    source: []const u8 = "",
    language: syntax.Language = .plain,
    index: LineIndex = .{},
    tokens: []const syntax.Token = &.{},
    palette: syntax.Palette = syntax.Palette.dark,
    scroll_y: f32 = 0,
    scroll_x: f32 = 0,
    font_size: f32 = 13,
    line_height: f32 = 20,
    char_width: f32 = 7.8,
    show_gutter: bool = true,
    gutter_padding: f32 = 12,
    overscan: usize = 2,
    active_line: ?u32 = null,
    selection: ?Selection = null,
    diagnostics: []const Diagnostic = &.{},
    find: FindBar = .{},
    background: Color = tokens.dark_theme.background,
    gutter_bg: Color = tokens.dark_theme.card,
    gutter_border: Color = tokens.dark_theme.border,
    gutter_fg: Color = tokens.dark_theme.dim,
    gutter_active_fg: Color = tokens.dark_theme.text,
    active_line_bg: Color = .{ 1, 1, 1, 0.05 },
    selection_bg: Color = tokens.dark_theme.accent_subtle,
    find_match_bg: Color = .{ 0.95, 0.78, 0.25, 0.28 },
    find_active_bg: Color = .{ 0.95, 0.62, 0.18, 0.52 },

    pub fn prepare(cv: *CodeView, arena: Allocator) Allocator.Error!void {
        cv.index = try LineIndex.build(arena, cv.source);
        cv.tokens = try syntax.tokenize(arena, cv.language, cv.source);
        if (cv.find.open) try cv.find.update(arena, cv.source);
    }

    pub fn visibleRange(cv: *const CodeView, viewport_h: f32) VisibleRange {
        return cv.index.visibleWindow(cv.scroll_y, viewport_h, cv.line_height, cv.overscan);
    }

    pub fn gutterWidth(cv: *const CodeView) f32 {
        if (!cv.show_gutter) return 0;
        var count = @max(@as(usize, 1), cv.index.lineCount());
        var digits: f32 = 1;
        while (count >= 10) : (count /= 10) digits += 1;
        const min_digits = @max(@as(f32, 3), digits);
        return min_digits * cv.char_width + cv.gutter_padding * 2;
    }

    pub fn contentHeight(cv: *const CodeView) f32 {
        return @as(f32, @floatFromInt(cv.index.lineCount())) * cv.line_height;
    }

    pub fn customWidget(cv: *const CodeView) types.CustomWidget {
        return .{
            .context = cv,
            .measure = measure,
            .draw = draw,
        };
    }

    fn measure(raw: ?*const anyopaque, avail: [2]f32) [2]f32 {
        const cv: *const CodeView = @ptrCast(@alignCast(raw orelse return .{ 0, 0 }));
        const h = if (avail[1] > 0) @min(avail[1], cv.contentHeight()) else cv.contentHeight();
        return .{ avail[0], @max(cv.line_height, h) };
    }

    fn draw(
        raw: ?*const anyopaque,
        p: *Painter,
        t: *Text,
        rect: Rect,
        _: types.State,
    ) void {
        const cv: *const CodeView = @ptrCast(@alignCast(raw orelse return));
        if (rect.w <= 0 or rect.h <= 0) return;
        p.group(0, rect, 0, .{ 1, 0, 0, 1, 0, 0 }, null);
        defer p.restore();
        const sq: @Vector(4, f32) = @splat(0);
        p.fill(rect, sq, cv.background);
        const gw = cv.gutterWidth();
        if (gw > 0) {
            p.fill(.{ .x = rect.x, .y = rect.y, .w = gw, .h = rect.h }, sq, cv.gutter_bg);
            const sep: Rect = .{ .x = rect.x + gw - 1, .y = rect.y, .w = 1, .h = rect.h };
            p.fill(sep, sq, cv.gutter_border);
        }
        const code_x = rect.x + gw + 8 - cv.scroll_x;
        const code_clip: Rect = .{
            .x = rect.x + gw,
            .y = rect.y,
            .w = @max(0, rect.w - gw),
            .h = rect.h,
        };
        const vis = cv.visibleRange(rect.h);
        const sel = if (cv.selection) |s| if (!s.isEmpty()) s.normalized() else null else null;
        var num_buf: [24]u8 = undefined;
        var line = vis.first;
        while (line < vis.last) : (line += 1) {
            const y = rect.y + @as(f32, @floatFromInt(line)) * cv.line_height - cv.scroll_y;
            const span = cv.index.lines[line];
            const is_active = if (cv.active_line) |a| a == line else false;
            if (is_active) {
                const row: Rect = .{ .x = rect.x, .y = y, .w = rect.w, .h = cv.line_height };
                p.fill(row, sq, cv.active_line_bg);
            }
            if (gw > 0) {
                const label = std.fmt.bufPrint(&num_buf, "{d}", .{line + 1}) catch "";
                const g_rect: Rect = .{
                    .x = rect.x + 4,
                    .y = y,
                    .w = @max(0, gw - cv.gutter_padding),
                    .h = cv.line_height,
                };
                const g_style: text_mod.Style = .{
                    .size = cv.font_size - 1,
                    .color = if (is_active) cv.gutter_active_fg else cv.gutter_fg,
                    .alignment = .end,
                    .families = tokens.font.mono,
                };
                t.draw(label, g_rect, &g_style);
            }
            if (sel) |s| {
                if (line >= s.start_line and line <= s.end_line) {
                    const line_len: u32 = span.end - span.start;
                    const c0: u32 = if (line == s.start_line) s.start_col else 0;
                    const c1: u32 = if (line == s.end_line) s.end_col else line_len + 1;
                    if (c1 > c0) {
                        const sx = code_x + @as(f32, @floatFromInt(c0)) * cv.char_width;
                        const sw = @as(f32, @floatFromInt(c1 - c0)) * cv.char_width;
                        const sr = Rect.overlap(code_clip, .{
                            .x = sx,
                            .y = y,
                            .w = sw,
                            .h = cv.line_height,
                        });
                        p.fill(sr, @splat(2), cv.selection_bg);
                    }
                }
            }
            drawFindMatches(cv, p, code_clip, code_x, y, line);
            drawLineTokens(cv, t, code_clip, code_x, y, span);
            drawDiagnostics(cv, p, code_clip, code_x, y, line);
        }
        if (cv.find.open) drawFindOverlay(cv, p, t, rect);
    }
};

fn firstTokenForOffset(toks: []const syntax.Token, offset: u32) usize {
    var lo: usize = 0;
    var hi: usize = toks.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (toks[mid].end <= offset) lo = mid + 1 else hi = mid;
    }
    return lo;
}

fn drawLineTokens(
    cv: *const CodeView,
    t: *Text,
    clip: Rect,
    code_x: f32,
    y: f32,
    span: LineSpan,
) void {
    if (span.end <= span.start) return;
    if (cv.tokens.len == 0) {
        const slice = cv.source[span.start..span.end];
        const ts: text_mod.Style = .{
            .size = cv.font_size,
            .color = cv.palette.plain,
            .families = tokens.font.mono,
        };
        t.draw(slice, .{ .x = code_x, .y = y, .w = clip.w, .h = cv.line_height }, &ts);
        return;
    }
    var idx = firstTokenForOffset(cv.tokens, span.start);
    while (idx < cv.tokens.len) : (idx += 1) {
        const tok = cv.tokens[idx];
        if (tok.start >= span.end) break;
        const s = @max(tok.start, span.start);
        const e = @min(tok.end, span.end);
        if (e <= s or e > cv.source.len) continue;
        const col_offset = s - span.start;
        const x = code_x + @as(f32, @floatFromInt(col_offset)) * cv.char_width;
        const w = @as(f32, @floatFromInt(e - s)) * cv.char_width + 4;
        if (x + w < clip.x or x > clip.x + clip.w) continue;
        const ts: text_mod.Style = .{
            .size = cv.font_size,
            .color = cv.palette.color(tok.kind),
            .families = tokens.font.mono,
        };
        t.draw(cv.source[s..e], .{ .x = x, .y = y, .w = w, .h = cv.line_height }, &ts);
    }
}

fn drawFindMatches(
    cv: *const CodeView,
    p: *Painter,
    clip: Rect,
    code_x: f32,
    y: f32,
    line: usize,
) void {
    if (!cv.find.open) return;
    for (cv.find.matches, 0..) |m, idx| {
        if (m.line != line) continue;
        const len = m.end - m.start;
        const x = code_x + @as(f32, @floatFromInt(m.col)) * cv.char_width;
        const w = @as(f32, @floatFromInt(len)) * cv.char_width;
        const r = Rect.overlap(clip, .{ .x = x, .y = y + 1, .w = w, .h = cv.line_height - 2 });
        const bg = if (idx == cv.find.active_index) cv.find_active_bg else cv.find_match_bg;
        p.fill(r, @splat(2), bg);
    }
}

fn drawDiagnostics(
    cv: *const CodeView,
    p: *Painter,
    clip: Rect,
    code_x: f32,
    y: f32,
    line: usize,
) void {
    for (cv.diagnostics) |diag| {
        if (diag.line != line) continue;
        const cols = @max(@as(u32, 1), diag.col_end -| diag.col_start);
        const x = code_x + @as(f32, @floatFromInt(diag.col_start)) * cv.char_width;
        const w = @as(f32, @floatFromInt(cols)) * cv.char_width;
        const under = Rect.overlap(clip, .{ .x = x, .y = y + cv.line_height - 4, .w = w, .h = 3 });
        if (under.w <= 0) continue;
        var wave: [32][2]f32 = undefined;
        const est: usize = @intFromFloat(under.w / 4);
        const segs: usize = @min(wave.len, @max(@as(usize, 2), est));
        for (0..segs) |k| {
            const fx = @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(segs - 1));
            const fy: f32 = if (k % 2 == 0) 0.1 else 0.9;
            wave[k] = .{ fx, fy };
        }
        p.polyline(wave[0..segs], under, diag.severity.color(), 1.25);
    }
}

fn drawFindOverlay(cv: *const CodeView, p: *Painter, t: *Text, rect: Rect) void {
    const bar_w = @min(@as(f32, 240), @max(0, rect.w - 16));
    if (bar_w < 80) return;
    const bar: Rect = .{ .x = rect.x + rect.w - bar_w - 8, .y = rect.y + 8, .w = bar_w, .h = 28 };
    const rad: @Vector(4, f32) = @splat(tokens.radius.md);
    p.fill(bar, rad, tokens.dark_theme.popover);
    p.outline(bar, rad, tokens.dark_theme.border_strong, 1);
    var buf: [32]u8 = undefined;
    const active_num: usize = if (cv.find.matches.len == 0) 0 else cv.find.active_index + 1;
    const count_txt = std.fmt.bufPrint(
        &buf,
        "{d}/{d}",
        .{ active_num, cv.find.matches.len },
    ) catch "";
    const q_style: text_mod.Style = .{
        .size = 12,
        .color = tokens.dark_theme.text,
        .families = tokens.font.mono,
    };
    t.draw(cv.find.query, .{ .x = bar.x + 8, .y = bar.y, .w = bar_w - 64, .h = bar.h }, &q_style);
    const c_style: text_mod.Style = .{
        .size = 11,
        .color = tokens.dark_theme.muted,
        .alignment = .end,
        .families = tokens.font.mono,
    };
    t.draw(count_txt, .{ .x = bar.x + bar_w - 56, .y = bar.y, .w = 48, .h = bar.h }, &c_style);
}

test "LineIndex splits lines, resolves offsets, and computes visible window" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const src = "first\r\nsecond\nthird\nfourth";
    const idx = try LineIndex.build(arena.allocator(), src);
    try std.testing.expectEqual(@as(usize, 4), idx.lineCount());
    try std.testing.expectEqualStrings("first", idx.lineText(src, 0));
    try std.testing.expectEqualStrings("second", idx.lineText(src, 1));
    try std.testing.expectEqualStrings("fourth", idx.lineText(src, 3));
    try std.testing.expectEqual([2]u32{ 1, 2 }, idx.offsetToLineCol(9));
    const vis = idx.visibleWindow(20, 40, 20, 1);
    try std.testing.expectEqual(@as(usize, 0), vis.first);
    try std.testing.expectEqual(@as(usize, 4), vis.last);
}

test "FindBar finds case-insensitive and case-sensitive matches and wraps navigation" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const src = "Alpha beta\nalpha GAMMA\nALPHA";
    var fb: FindBar = .{ .open = true, .query = "alpha", .case_sensitive = false };
    try fb.update(arena.allocator(), src);
    try std.testing.expectEqual(@as(usize, 3), fb.matches.len);
    try std.testing.expectEqual(@as(u32, 0), fb.active().?.line);
    try std.testing.expectEqual(@as(u32, 1), fb.next().?.line);
    try std.testing.expectEqual(@as(u32, 2), fb.next().?.line);
    try std.testing.expectEqual(@as(u32, 0), fb.next().?.line);
    try std.testing.expectEqual(@as(u32, 2), fb.prev().?.line);

    fb.case_sensitive = true;
    try fb.update(arena.allocator(), src);
    try std.testing.expectEqual(@as(usize, 1), fb.matches.len);
    try std.testing.expectEqual(@as(u32, 1), fb.matches[0].line);
}

test "CodeView prepares line index, syntax tokens, selection normalization, and measure" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var cv: CodeView = .{
        .source = "const a = 1;\nconst b = 2;\n",
        .language = .zig,
        .find = .{ .open = true, .query = "const" },
    };
    try cv.prepare(arena.allocator());
    try std.testing.expectEqual(@as(usize, 3), cv.index.lineCount());
    try std.testing.expect(cv.tokens.len > 4);
    try std.testing.expectEqual(@as(usize, 2), cv.find.matches.len);
    const sel: Selection = .{ .start_line = 2, .start_col = 5, .end_line = 1, .end_col = 2 };
    const norm = sel.normalized();
    try std.testing.expectEqual(@as(u32, 1), norm.start_line);
    try std.testing.expectEqual(@as(u32, 2), norm.end_line);
    const cw = cv.customWidget();
    const measured = cw.measure.?(cw.context, .{ 400, 200 });
    try std.testing.expectEqual(@as(f32, 400), measured[0]);
    try std.testing.expectEqual(@as(f32, 60), measured[1]);
}
