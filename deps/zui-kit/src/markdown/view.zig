// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const types = @import("../types.zig");
const tokens = @import("../tokens.zig");
const rich = @import("../text/rich.zig");
const parser = @import("parser.zig");

const Allocator = std.mem.Allocator;

pub const Theme = struct {
    text: types.Color,
    muted: types.Color,
    heading: types.Color,
    link: types.Color,
    code_fg: types.Color,
    code_bg: types.Color,
    code_block_bg: types.Color,
    code_block_border: types.Color,
    quote_bar: types.Color,
    quote_bg: types.Color,
    rule: types.Color,
    table_header_bg: types.Color,
    table_stripe_bg: types.Color,
    table_border: types.Color,
    alert_note: types.Color,
    alert_tip: types.Color,
    alert_important: types.Color,
    alert_warning: types.Color,
    alert_caution: types.Color,
    mono_families: []const []const u8 = tokens.font.mono,
    code_capsule_radius: f32 = 4,
    code_capsule_pad: [2]f32 = .{ 4, 1 },

    pub const dark: Theme = .{
        .text = .{ 0.92, 0.93, 0.95, 1 },
        .muted = .{ 0.62, 0.65, 0.72, 1 },
        .heading = .{ 0.98, 0.98, 1.0, 1 },
        .link = .{ 0.40, 0.68, 1.0, 1 },
        .code_fg = .{ 0.95, 0.78, 0.56, 1 },
        .code_bg = .{ 1, 1, 1, 0.09 },
        .code_block_bg = .{ 0.09, 0.10, 0.12, 1 },
        .code_block_border = .{ 1, 1, 1, 0.12 },
        .quote_bar = .{ 0.45, 0.50, 0.60, 1 },
        .quote_bg = .{ 1, 1, 1, 0.04 },
        .rule = .{ 1, 1, 1, 0.14 },
        .table_header_bg = .{ 1, 1, 1, 0.07 },
        .table_stripe_bg = .{ 1, 1, 1, 0.03 },
        .table_border = .{ 1, 1, 1, 0.12 },
        .alert_note = .{ 0.34, 0.65, 1.0, 1 },
        .alert_tip = .{ 0.25, 0.78, 0.48, 1 },
        .alert_important = .{ 0.68, 0.48, 1.0, 1 },
        .alert_warning = .{ 0.95, 0.72, 0.22, 1 },
        .alert_caution = .{ 0.96, 0.36, 0.36, 1 },
    };

    pub const light: Theme = .{
        .text = .{ 0.11, 0.12, 0.15, 1 },
        .muted = .{ 0.40, 0.43, 0.49, 1 },
        .heading = .{ 0.05, 0.06, 0.08, 1 },
        .link = .{ 0.05, 0.40, 0.85, 1 },
        .code_fg = .{ 0.72, 0.18, 0.28, 1 },
        .code_bg = .{ 0, 0, 0, 0.06 },
        .code_block_bg = .{ 0.95, 0.96, 0.97, 1 },
        .code_block_border = .{ 0, 0, 0, 0.10 },
        .quote_bar = .{ 0.55, 0.60, 0.68, 1 },
        .quote_bg = .{ 0, 0, 0, 0.03 },
        .rule = .{ 0, 0, 0, 0.14 },
        .table_header_bg = .{ 0, 0, 0, 0.05 },
        .table_stripe_bg = .{ 0, 0, 0, 0.02 },
        .table_border = .{ 0, 0, 0, 0.12 },
        .alert_note = .{ 0.05, 0.42, 0.86, 1 },
        .alert_tip = .{ 0.10, 0.54, 0.26, 1 },
        .alert_important = .{ 0.48, 0.24, 0.82, 1 },
        .alert_warning = .{ 0.68, 0.46, 0.02, 1 },
        .alert_caution = .{ 0.80, 0.14, 0.18, 1 },
    };

    pub fn alertColor(self: Theme, kind: parser.AlertKind) types.Color {
        return switch (kind) {
            .note => self.alert_note,
            .tip => self.alert_tip,
            .important => self.alert_important,
            .warning => self.alert_warning,
            .caution => self.alert_caution,
        };
    }
};

pub const LinkTarget = struct {
    id: u32,
    url: []const u8,
};

pub const CodeBlockView = struct {
    language: []const u8,
    code: []const u8,
    closed: bool,
    background: types.Color,
    border: types.Color,
    foreground: types.Color,
    families: []const []const u8,
};

pub const TableCellView = struct {
    spans: []const rich.Span,
};

pub const TableView = struct {
    alignments: []const parser.Align,
    header: []const TableCellView,
    rows: []const []const TableCellView,
};

pub const ListItemView = struct {
    marker: []const u8,
    checked: ?bool,
    blocks: []const ViewBlock,
};

pub const ViewBlock = union(enum) {
    heading: struct {
        level: u8,
        scale: f32,
        spans: []const rich.Span,
    },
    paragraph: []const rich.Span,
    code_block: CodeBlockView,
    blockquote: struct {
        alert: ?parser.AlertKind,
        accent: types.Color,
        background: types.Color,
        blocks: []const ViewBlock,
    },
    list: struct {
        ordered: bool,
        start: u32,
        items: []const ListItemView,
    },
    table: TableView,
    rule,
};

pub const DocumentView = struct {
    blocks: []const ViewBlock = &.{},
    links: []const LinkTarget = &.{},
};

const InlineCtx = struct {
    color: ?types.Color = null,
    weight: u16 = 400,
    italic: bool = false,
    strike: bool = false,
    underline: bool = false,
    scale: f32 = 1,
    link_id: ?u32 = null,
};

pub fn headingScale(level: u8) f32 {
    return switch (level) {
        1 => 1.65,
        2 => 1.40,
        3 => 1.20,
        4 => 1.08,
        5 => 1.00,
        else => 0.92,
    };
}

fn emitInlines(
    arena: Allocator,
    inlines: []const parser.Inline,
    theme: Theme,
    ctx: InlineCtx,
    out: *std.ArrayList(rich.Span),
    links: *std.ArrayList(LinkTarget),
) Allocator.Error!void {
    for (inlines) |item| switch (item) {
        .text => |s| if (s.len > 0) try out.append(arena, .{
            .text = s,
            .color = ctx.color,
            .weight = ctx.weight,
            .italic = ctx.italic,
            .font_size_scale = ctx.scale,
            .underline = ctx.underline,
            .strikethrough = ctx.strike,
            .link_id = ctx.link_id,
        }),
        .strong => |kids| {
            var next = ctx;
            next.weight = 700;
            try emitInlines(arena, kids, theme, next, out, links);
        },
        .emphasis => |kids| {
            var next = ctx;
            next.italic = true;
            try emitInlines(arena, kids, theme, next, out, links);
        },
        .strike => |kids| {
            var next = ctx;
            next.strike = true;
            try emitInlines(arena, kids, theme, next, out, links);
        },
        .code => |code| try out.append(arena, .{
            .text = code,
            .color = theme.code_fg,
            .background = theme.code_bg,
            .capsule_radius = theme.code_capsule_radius,
            .capsule_pad = theme.code_capsule_pad,
            .weight = ctx.weight,
            .italic = false,
            .font_size_scale = ctx.scale * 0.92,
            .font_families = theme.mono_families,
            .underline = ctx.underline,
            .strikethrough = ctx.strike,
            .link_id = ctx.link_id,
        }),
        .link => |lk| {
            const id: u32 = @intCast(links.items.len + 1);
            try links.append(arena, .{ .id = id, .url = lk.url });
            var next = ctx;
            next.color = theme.link;
            next.underline = true;
            next.link_id = id;
            try emitInlines(arena, lk.label, theme, next, out, links);
        },
        .image => |img| {
            const alt = if (img.alt.len > 0) img.alt else img.url;
            if (alt.len > 0) try out.append(arena, .{
                .text = alt,
                .color = theme.muted,
                .italic = true,
                .font_size_scale = ctx.scale,
            });
        },
        .soft_break => try out.append(arena, .{
            .text = " ",
            .color = ctx.color,
            .weight = ctx.weight,
            .italic = ctx.italic,
            .font_size_scale = ctx.scale,
            .underline = ctx.underline,
            .strikethrough = ctx.strike,
            .link_id = ctx.link_id,
        }),
        .hard_break => try out.append(arena, .{
            .text = "\n",
            .font_size_scale = ctx.scale,
        }),
    };
}

pub fn inlinesToSpans(
    arena: Allocator,
    inlines: []const parser.Inline,
    theme: Theme,
    links: *std.ArrayList(LinkTarget),
    base_scale: f32,
) Allocator.Error![]const rich.Span {
    var out: std.ArrayList(rich.Span) = .empty;
    const ctx: InlineCtx = .{ .color = theme.text, .scale = base_scale };
    try emitInlines(arena, inlines, theme, ctx, &out, links);
    return out.toOwnedSlice(arena);
}

fn formatMarker(
    arena: Allocator,
    ordered: bool,
    index: u32,
    checked: ?bool,
) Allocator.Error![]const u8 {
    if (checked) |done| return if (done) "[x]" else "[ ]";
    if (!ordered) return "\xe2\x80\xa2";
    var buf: [16]u8 = undefined;
    const formatted = std.fmt.bufPrint(&buf, "{d}.", .{index}) catch "1.";
    return arena.dupe(u8, formatted);
}

fn convertBlocks(
    arena: Allocator,
    blocks: []const parser.Block,
    theme: Theme,
    links: *std.ArrayList(LinkTarget),
) Allocator.Error![]const ViewBlock {
    var out: std.ArrayList(ViewBlock) = .empty;
    for (blocks) |block| switch (block) {
        .heading => |h| {
            const scale = headingScale(h.level);
            var spans: std.ArrayList(rich.Span) = .empty;
            const ctx: InlineCtx = .{
                .color = theme.heading,
                .weight = 700,
                .scale = scale,
            };
            try emitInlines(arena, h.inlines, theme, ctx, &spans, links);
            try out.append(arena, .{ .heading = .{
                .level = h.level,
                .scale = scale,
                .spans = try spans.toOwnedSlice(arena),
            } });
        },
        .paragraph => |inlines| {
            const spans = try inlinesToSpans(arena, inlines, theme, links, 1.0);
            try out.append(arena, .{ .paragraph = spans });
        },
        .code_block => |cb| {
            try out.append(arena, .{ .code_block = .{
                .language = cb.language,
                .code = cb.code,
                .closed = cb.closed,
                .background = theme.code_block_bg,
                .border = theme.code_block_border,
                .foreground = theme.text,
                .families = theme.mono_families,
            } });
        },
        .blockquote => |bq| {
            const accent = if (bq.alert) |kind| theme.alertColor(kind) else theme.quote_bar;
            const children = try convertBlocks(arena, bq.blocks, theme, links);
            try out.append(arena, .{ .blockquote = .{
                .alert = bq.alert,
                .accent = accent,
                .background = theme.quote_bg,
                .blocks = children,
            } });
        },
        .list => |ls| {
            const items = try arena.alloc(ListItemView, ls.items.len);
            for (ls.items, 0..) |item, idx| {
                const num = ls.start + @as(u32, @intCast(idx));
                items[idx] = .{
                    .marker = try formatMarker(arena, ls.ordered, num, item.checked),
                    .checked = item.checked,
                    .blocks = try convertBlocks(arena, item.blocks, theme, links),
                };
            }
            try out.append(arena, .{ .list = .{
                .ordered = ls.ordered,
                .start = ls.start,
                .items = items,
            } });
        },
        .table => |tbl| {
            const header = try arena.alloc(TableCellView, tbl.header.len);
            for (tbl.header, 0..) |cell, col| {
                var spans: std.ArrayList(rich.Span) = .empty;
                const ctx: InlineCtx = .{ .color = theme.heading, .weight = 700, .scale = 1.0 };
                try emitInlines(arena, cell, theme, ctx, &spans, links);
                header[col] = .{ .spans = try spans.toOwnedSlice(arena) };
            }
            const rows = try arena.alloc([]const TableCellView, tbl.rows.len);
            for (tbl.rows, 0..) |row, r| {
                const cells = try arena.alloc(TableCellView, row.len);
                for (row, 0..) |cell, col| {
                    cells[col] = .{ .spans = try inlinesToSpans(arena, cell, theme, links, 1.0) };
                }
                rows[r] = cells;
            }
            try out.append(arena, .{ .table = .{
                .alignments = tbl.alignments,
                .header = header,
                .rows = rows,
            } });
        },
        .rule => try out.append(arena, .rule),
    };
    return out.toOwnedSlice(arena);
}

pub fn buildView(
    arena: Allocator,
    doc: parser.Document,
    theme: Theme,
) Allocator.Error!DocumentView {
    var links: std.ArrayList(LinkTarget) = .empty;
    const blocks = try convertBlocks(arena, doc.blocks, theme, &links);
    return .{
        .blocks = blocks,
        .links = try links.toOwnedSlice(arena),
    };
}

test "markdown view builds capsules, styled spans, tables, code blocks, and alert themes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\## Overview
        \\
        \\Use `zig` with **bold**, *italic*, ~~old~~, and [link](https://ziglang.org).
        \\
        \\> [!TIP]
        \\> Helpful advice.
        \\
        \\```zig
        \\const n = 1;
        \\```
        \\
        \\| Col | Val |
        \\| --- | ---: |
        \\| `x` | 42 |
        \\
    ;
    const doc = try parser.parse(a, src);
    const dv = try buildView(a, doc, Theme.dark);
    try std.testing.expectEqual(@as(usize, 5), dv.blocks.len);
    try std.testing.expectEqual(@as(usize, 1), dv.links.len);
    try std.testing.expectEqualStrings("https://ziglang.org", dv.links[0].url);

    const h = dv.blocks[0].heading;
    try std.testing.expectEqual(@as(u8, 2), h.level);
    try std.testing.expectApproxEqAbs(@as(f32, 1.40), h.scale, 0.001);
    try std.testing.expectEqual(@as(u16, 700), h.spans[0].weight);

    const para = dv.blocks[1].paragraph;
    var has_code = false;
    var has_bold = false;
    var has_italic = false;
    var has_strike = false;
    var has_link = false;
    for (para) |sp| {
        if (sp.background != null) has_code = true;
        if (sp.weight >= 700) has_bold = true;
        if (sp.italic) has_italic = true;
        if (sp.strikethrough) has_strike = true;
        if (sp.link_id != null) {
            has_link = true;
            try std.testing.expectEqual(@as(?u32, 1), sp.link_id);
            try std.testing.expect(sp.underline);
        }
    }
    try std.testing.expect(has_code and has_bold and has_italic and has_strike and has_link);

    const bq = dv.blocks[2].blockquote;
    try std.testing.expectEqual(@as(?parser.AlertKind, .tip), bq.alert);
    try std.testing.expectEqual(Theme.dark.alert_tip, bq.accent);

    const cb = dv.blocks[3].code_block;
    try std.testing.expectEqualStrings("zig", cb.language);
    try std.testing.expect(cb.closed);

    const tbl = dv.blocks[4].table;
    try std.testing.expectEqual(@as(usize, 2), tbl.header.len);
    try std.testing.expectEqual(@as(usize, 1), tbl.rows.len);
    try std.testing.expect(tbl.rows[0][0].spans[0].background != null);

    const light_dv = try buildView(a, doc, Theme.light);
    try std.testing.expectEqual(Theme.light.alert_tip, light_dv.blocks[2].blockquote.accent);
}
