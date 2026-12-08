// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const types = @import("../types.zig");
const units = @import("../units.zig");
const tokens = @import("../tokens.zig");
const Painter = @import("../paint/painter.zig").Painter;
const text_mod = @import("../text/text.zig");

const Allocator = std.mem.Allocator;
const Rect = units.Rect;
const Color = units.Color;
const Text = text_mod.Text;

pub const ColorSpec = union(enum) {
    default_fg,
    default_bg,
    ansi16: u4,
    ansi256: u8,
    rgb: [3]u8,
};

pub const Attrs = packed struct(u8) {
    bold: bool = false,
    dim: bool = false,
    italic: bool = false,
    underline: bool = false,
    inverse: bool = false,
    strike: bool = false,
    wide: bool = false,
    wide_tail: bool = false,
};

pub const Cell = struct {
    cp: u21 = ' ',
    fg: ColorSpec = .default_fg,
    bg: ColorSpec = .default_bg,
    attrs: Attrs = .{},
};

pub const CursorShape = enum(u8) {
    block,
    beam,
    underline,
};

pub const Cursor = struct {
    col: u16 = 0,
    row: u16 = 0,
    shape: CursorShape = .block,
    visible: bool = true,
};

pub const CellPos = struct {
    col: u16 = 0,
    row: u16 = 0,
};

pub const CellRange = struct {
    start: CellPos,
    end: CellPos,

    pub fn normalized(r: CellRange) CellRange {
        if (r.start.row < r.end.row or
            (r.start.row == r.end.row and r.start.col <= r.end.col))
        {
            return r;
        }
        return .{ .start = r.end, .end = r.start };
    }

    pub fn contains(r: CellRange, col: u16, row: u16) bool {
        const n = r.normalized();
        if (row < n.start.row or row > n.end.row) return false;
        if (row == n.start.row and col < n.start.col) return false;
        if (row == n.end.row and col > n.end.col) return false;
        return true;
    }
};

pub const GridSnapshot = struct {
    cols: u16 = 80,
    rows: u16 = 24,
    cells: []const Cell = &.{},
    cursor: Cursor = .{},
    preedit: []const u8 = "",
    selection: ?CellRange = null,

    pub fn cellAt(g: GridSnapshot, col: u16, row: u16) ?Cell {
        if (col >= g.cols or row >= g.rows) return null;
        const idx = @as(usize, row) * @as(usize, g.cols) + @as(usize, col);
        if (idx >= g.cells.len) return null;
        return g.cells[idx];
    }
};

pub const Palette = struct {
    fg: Color,
    bg: Color,
    cursor: Color,
    selection: Color,
    ansi: [16]Color,

    pub const dark: Palette = .{
        .fg = .{ 0.90, 0.92, 0.96, 1 },
        .bg = .{ 0.07, 0.08, 0.10, 1 },
        .cursor = .{ 0.42, 0.72, 0.98, 0.88 },
        .selection = .{ 0.35, 0.62, 0.98, 0.28 },
        .ansi = default_ansi16,
    };

    pub const light: Palette = .{
        .fg = .{ 0.12, 0.14, 0.18, 1 },
        .bg = .{ 0.97, 0.97, 0.98, 1 },
        .cursor = .{ 0.14, 0.44, 0.88, 0.85 },
        .selection = .{ 0.14, 0.44, 0.88, 0.22 },
        .ansi = default_ansi16,
    };
};

const default_ansi16 = [16]Color{
    rgbColor(0x1e, 0x20, 0x28),
    rgbColor(0xe0, 0x55, 0x61),
    rgbColor(0x5a, 0xc8, 0x78),
    rgbColor(0xe5, 0xc0, 0x7b),
    rgbColor(0x52, 0x94, 0xe2),
    rgbColor(0xc6, 0x78, 0xdd),
    rgbColor(0x56, 0xb6, 0xc2),
    rgbColor(0xc8, 0xce, 0xd8),
    rgbColor(0x5c, 0x63, 0x70),
    rgbColor(0xf2, 0x72, 0x7d),
    rgbColor(0x78, 0xde, 0x94),
    rgbColor(0xf4, 0xd4, 0x92),
    rgbColor(0x74, 0xb0, 0xf6),
    rgbColor(0xd8, 0x96, 0xeb),
    rgbColor(0x72, 0xd0, 0xdc),
    rgbColor(0xf2, 0xf4, 0xf8),
};

const cube_levels = [6]u8{ 0, 95, 135, 175, 215, 255 };

fn rgbColor(r: u8, g: u8, b: u8) Color {
    return .{
        @as(f32, @floatFromInt(r)) / 255.0,
        @as(f32, @floatFromInt(g)) / 255.0,
        @as(f32, @floatFromInt(b)) / 255.0,
        1.0,
    };
}

pub fn resolveColor(spec: ColorSpec, palette: Palette) Color {
    return switch (spec) {
        .default_fg => palette.fg,
        .default_bg => palette.bg,
        .ansi16 => |i| palette.ansi[i],
        .ansi256 => |idx| blk: {
            if (idx < 16) break :blk palette.ansi[idx];
            if (idx < 232) {
                const c = idx - 16;
                const r = cube_levels[c / 36];
                const g = cube_levels[(c / 6) % 6];
                const b = cube_levels[c % 6];
                break :blk rgbColor(r, g, b);
            }
            const gray: u8 = 8 + (idx - 232) * 10;
            break :blk rgbColor(gray, gray, gray);
        },
        .rgb => |v| rgbColor(v[0], v[1], v[2]),
    };
}

pub const SplitAxis = enum(u8) {
    horizontal,
    vertical,
};

pub const SplitPane = struct {
    pub const Node = union(enum) {
        leaf: u32,
        branch: struct {
            axis: SplitAxis,
            ratio: f32 = 0.5,
            first: u32,
            second: u32,
        },
    };

    pub const PaneRect = struct {
        id: u32,
        rect: Rect,
    };

    pub fn layout(
        arena: Allocator,
        nodes: []const Node,
        root: u32,
        bounds: Rect,
        gap: f32,
    ) Allocator.Error![]const PaneRect {
        var out: std.ArrayList(PaneRect) = .empty;
        try layoutNode(arena, &out, nodes, root, bounds, gap, 0);
        return out.items;
    }

    fn layoutNode(
        arena: Allocator,
        out: *std.ArrayList(PaneRect),
        nodes: []const Node,
        idx: u32,
        bounds: Rect,
        gap: f32,
        depth: u8,
    ) Allocator.Error!void {
        if (idx >= nodes.len or depth > 32) return;
        switch (nodes[idx]) {
            .leaf => |id| try out.append(arena, .{ .id = id, .rect = bounds }),
            .branch => |b| {
                const r = std.math.clamp(b.ratio, 0.05, 0.95);
                const g = @max(0.0, gap);
                if (b.axis == .horizontal) {
                    const avail = @max(0.0, bounds.w - g);
                    const w1 = avail * r;
                    const w2 = avail - w1;
                    const r1: Rect = .{ .x = bounds.x, .y = bounds.y, .w = w1, .h = bounds.h };
                    const r2: Rect = .{
                        .x = bounds.x + w1 + g,
                        .y = bounds.y,
                        .w = w2,
                        .h = bounds.h,
                    };
                    try layoutNode(arena, out, nodes, b.first, r1, gap, depth + 1);
                    try layoutNode(arena, out, nodes, b.second, r2, gap, depth + 1);
                } else {
                    const avail = @max(0.0, bounds.h - g);
                    const h1 = avail * r;
                    const h2 = avail - h1;
                    const r1: Rect = .{ .x = bounds.x, .y = bounds.y, .w = bounds.w, .h = h1 };
                    const r2: Rect = .{
                        .x = bounds.x,
                        .y = bounds.y + h1 + g,
                        .w = bounds.w,
                        .h = h2,
                    };
                    try layoutNode(arena, out, nodes, b.first, r1, gap, depth + 1);
                    try layoutNode(arena, out, nodes, b.second, r2, gap, depth + 1);
                }
            },
        }
    }
};

pub fn isProceduralBox(cp: u21) bool {
    return cp >= 0x2500 and cp <= 0x259F;
}

const Arms = struct {
    l: u2 = 0,
    r: u2 = 0,
    u: u2 = 0,
    d: u2 = 0,
};

fn boxArms(cp: u21) ?Arms {
    return switch (cp) {
        0x2500, 0x2504, 0x2508, 0x254C => .{ .l = 1, .r = 1 },
        0x2501, 0x2505, 0x2509, 0x254D => .{ .l = 2, .r = 2 },
        0x2502, 0x2506, 0x250A, 0x254E => .{ .u = 1, .d = 1 },
        0x2503, 0x2507, 0x250B, 0x254F => .{ .u = 2, .d = 2 },
        0x250C, 0x256D => .{ .r = 1, .d = 1 },
        0x250D => .{ .r = 2, .d = 1 },
        0x250E => .{ .r = 1, .d = 2 },
        0x250F => .{ .r = 2, .d = 2 },
        0x2510, 0x256E => .{ .l = 1, .d = 1 },
        0x2511 => .{ .l = 2, .d = 1 },
        0x2512 => .{ .l = 1, .d = 2 },
        0x2513 => .{ .l = 2, .d = 2 },
        0x2514, 0x2570 => .{ .r = 1, .u = 1 },
        0x2515 => .{ .r = 2, .u = 1 },
        0x2516 => .{ .r = 1, .u = 2 },
        0x2517 => .{ .r = 2, .u = 2 },
        0x2518, 0x256F => .{ .l = 1, .u = 1 },
        0x2519 => .{ .l = 2, .u = 1 },
        0x251A => .{ .l = 1, .u = 2 },
        0x251B => .{ .l = 2, .u = 2 },
        0x251C => .{ .r = 1, .u = 1, .d = 1 },
        0x251D => .{ .r = 2, .u = 1, .d = 1 },
        0x251E => .{ .r = 1, .u = 2, .d = 1 },
        0x251F => .{ .r = 1, .u = 1, .d = 2 },
        0x2520 => .{ .r = 1, .u = 2, .d = 2 },
        0x2523 => .{ .r = 2, .u = 2, .d = 2 },
        0x2524 => .{ .l = 1, .u = 1, .d = 1 },
        0x2525 => .{ .l = 2, .u = 1, .d = 1 },
        0x2528 => .{ .l = 1, .u = 2, .d = 2 },
        0x252B => .{ .l = 2, .u = 2, .d = 2 },
        0x252C => .{ .l = 1, .r = 1, .d = 1 },
        0x252F => .{ .l = 2, .r = 2, .d = 1 },
        0x2530 => .{ .l = 1, .r = 1, .d = 2 },
        0x2533 => .{ .l = 2, .r = 2, .d = 2 },
        0x2534 => .{ .l = 1, .r = 1, .u = 1 },
        0x2537 => .{ .l = 2, .r = 2, .u = 1 },
        0x2538 => .{ .l = 1, .r = 1, .u = 2 },
        0x253B => .{ .l = 2, .r = 2, .u = 2 },
        0x253C => .{ .l = 1, .r = 1, .u = 1, .d = 1 },
        0x253F => .{ .l = 2, .r = 2, .u = 1, .d = 1 },
        0x2542 => .{ .l = 1, .r = 1, .u = 2, .d = 2 },
        0x254B => .{ .l = 2, .r = 2, .u = 2, .d = 2 },
        0x2550 => .{ .l = 3, .r = 3 },
        0x2551 => .{ .u = 3, .d = 3 },
        0x2552 => .{ .r = 3, .d = 1 },
        0x2553 => .{ .r = 1, .d = 3 },
        0x2554 => .{ .r = 3, .d = 3 },
        0x2555 => .{ .l = 3, .d = 1 },
        0x2556 => .{ .l = 1, .d = 3 },
        0x2557 => .{ .l = 3, .d = 3 },
        0x2558 => .{ .r = 3, .u = 1 },
        0x2559 => .{ .r = 1, .u = 3 },
        0x255A => .{ .r = 3, .u = 3 },
        0x255B => .{ .l = 3, .u = 1 },
        0x255C => .{ .l = 1, .u = 3 },
        0x255D => .{ .l = 3, .u = 3 },
        0x255E => .{ .r = 3, .u = 1, .d = 1 },
        0x255F => .{ .r = 1, .u = 3, .d = 3 },
        0x2560 => .{ .r = 3, .u = 3, .d = 3 },
        0x2561 => .{ .l = 3, .u = 1, .d = 1 },
        0x2562 => .{ .l = 1, .u = 3, .d = 3 },
        0x2563 => .{ .l = 3, .u = 3, .d = 3 },
        0x2564 => .{ .l = 3, .r = 3, .d = 1 },
        0x2565 => .{ .l = 1, .r = 1, .d = 3 },
        0x2566 => .{ .l = 3, .r = 3, .d = 3 },
        0x2567 => .{ .l = 3, .r = 3, .u = 1 },
        0x2568 => .{ .l = 1, .r = 1, .u = 3 },
        0x2569 => .{ .l = 3, .r = 3, .u = 3 },
        0x256A => .{ .l = 3, .r = 3, .u = 1, .d = 1 },
        0x256B => .{ .l = 1, .r = 1, .u = 3, .d = 3 },
        0x256C => .{ .l = 3, .r = 3, .u = 3, .d = 3 },
        0x2574 => .{ .l = 1 },
        0x2575 => .{ .u = 1 },
        0x2576 => .{ .r = 1 },
        0x2577 => .{ .d = 1 },
        0x2578 => .{ .l = 2 },
        0x2579 => .{ .u = 2 },
        0x257A => .{ .r = 2 },
        0x257B => .{ .d = 2 },
        0x257C => .{ .l = 1, .r = 2 },
        0x257D => .{ .u = 1, .d = 2 },
        0x257E => .{ .l = 2, .r = 1 },
        0x257F => .{ .u = 2, .d = 1 },
        else => null,
    };
}

pub fn paintBoxDrawing(p: *Painter, cp: u21, cell: Rect, color: Color) bool {
    if (!isProceduralBox(cp)) return false;
    const sq: @Vector(4, f32) = @splat(0);
    if (cp >= 0x2580) {
        return paintBlockElement(p, cp, cell, color);
    }
    if (cp == 0x2571 or cp == 0x2573) {
        const up_diag = [_][2]f32{ .{ 0, 1 }, .{ 1, 0 } };
        p.polyline(&up_diag, cell, color, 1.2);
    }
    if (cp == 0x2572 or cp == 0x2573) {
        const dn_diag = [_][2]f32{ .{ 0, 0 }, .{ 1, 1 } };
        p.polyline(&dn_diag, cell, color, 1.2);
    }
    if (cp >= 0x2571 and cp <= 0x2573) return true;
    const arms = boxArms(cp) orelse return false;
    const thin: f32 = @max(1.0, @round(cell.w * 0.12));
    const thick: f32 = thin * 2.0;
    const cx = cell.x + @round(cell.w * 0.5);
    const cy = cell.y + @round(cell.h * 0.5);
    paintHorizArm(p, sq, cell.x, cx + thin * 0.5, cy, arms.l, thin, thick, color);
    paintHorizArm(p, sq, cx - thin * 0.5, cell.x + cell.w, cy, arms.r, thin, thick, color);
    paintVertArm(p, sq, cell.y, cy + thin * 0.5, cx, arms.u, thin, thick, color);
    paintVertArm(p, sq, cy - thin * 0.5, cell.y + cell.h, cx, arms.d, thin, thick, color);
    return true;
}

fn paintHorizArm(
    p: *Painter,
    sq: @Vector(4, f32),
    x0: f32,
    x1: f32,
    cy: f32,
    weight: u2,
    thin: f32,
    thick: f32,
    color: Color,
) void {
    const w = x1 - x0;
    if (weight == 0 or w <= 0) return;
    if (weight == 3) {
        p.fill(.{ .x = x0, .y = cy - thin * 1.5, .w = w, .h = thin }, sq, color);
        p.fill(.{ .x = x0, .y = cy + thin * 0.5, .w = w, .h = thin }, sq, color);
        return;
    }
    const h = if (weight == 2) thick else thin;
    p.fill(.{ .x = x0, .y = cy - h * 0.5, .w = w, .h = h }, sq, color);
}

fn paintVertArm(
    p: *Painter,
    sq: @Vector(4, f32),
    y0: f32,
    y1: f32,
    cx: f32,
    weight: u2,
    thin: f32,
    thick: f32,
    color: Color,
) void {
    const h = y1 - y0;
    if (weight == 0 or h <= 0) return;
    if (weight == 3) {
        p.fill(.{ .x = cx - thin * 1.5, .y = y0, .w = thin, .h = h }, sq, color);
        p.fill(.{ .x = cx + thin * 0.5, .y = y0, .w = thin, .h = h }, sq, color);
        return;
    }
    const w = if (weight == 2) thick else thin;
    p.fill(.{ .x = cx - w * 0.5, .y = y0, .w = w, .h = h }, sq, color);
}

fn paintBlockElement(p: *Painter, cp: u21, cell: Rect, color: Color) bool {
    const sq: @Vector(4, f32) = @splat(0);
    switch (cp) {
        0x2580 => p.fill(.{ .x = cell.x, .y = cell.y, .w = cell.w, .h = cell.h * 0.5 }, sq, color),
        0x2581...0x2588 => {
            const frac = @as(f32, @floatFromInt(cp - 0x2580)) / 8.0;
            const h = cell.h * frac;
            p.fill(.{ .x = cell.x, .y = cell.y + cell.h - h, .w = cell.w, .h = h }, sq, color);
        },
        0x2589...0x258F => {
            const frac = @as(f32, @floatFromInt(0x2590 - cp)) / 8.0;
            p.fill(.{ .x = cell.x, .y = cell.y, .w = cell.w * frac, .h = cell.h }, sq, color);
        },
        0x2590 => p.fill(.{
            .x = cell.x + cell.w * 0.5,
            .y = cell.y,
            .w = cell.w * 0.5,
            .h = cell.h,
        }, sq, color),
        0x2591, 0x2592, 0x2593 => {
            var shade = color;
            shade[3] *= @as(f32, @floatFromInt(cp - 0x2590)) * 0.25;
            p.fill(cell, sq, shade);
        },
        0x2594 => p.fill(.{
            .x = cell.x,
            .y = cell.y,
            .w = cell.w,
            .h = cell.h / 8.0,
        }, sq, color),
        0x2595 => {
            const w = cell.w / 8.0;
            p.fill(.{ .x = cell.x + cell.w - w, .y = cell.y, .w = w, .h = cell.h }, sq, color);
        },
        0x2596...0x259F => {
            const masks = [10]u4{
                0b0100, 0b1000, 0b0001, 0b1101, 0b1001,
                0b0111, 0b1011, 0b0010, 0b0110, 0b1110,
            };
            const m = masks[cp - 0x2596];
            const hw = cell.w * 0.5;
            const hh = cell.h * 0.5;
            if (m & 0b0001 != 0) {
                p.fill(.{ .x = cell.x, .y = cell.y, .w = hw, .h = hh }, sq, color);
            }
            if (m & 0b0010 != 0) {
                p.fill(.{ .x = cell.x + hw, .y = cell.y, .w = hw, .h = hh }, sq, color);
            }
            if (m & 0b0100 != 0) {
                p.fill(.{ .x = cell.x, .y = cell.y + hh, .w = hw, .h = hh }, sq, color);
            }
            if (m & 0b1000 != 0) {
                p.fill(.{ .x = cell.x + hw, .y = cell.y + hh, .w = hw, .h = hh }, sq, color);
            }
        },
        else => return false,
    }
    return true;
}

pub const TerminalView = struct {
    snapshot: GridSnapshot = .{},
    palette: Palette = Palette.dark,
    cell_w: f32 = 8.4,
    cell_h: f32 = 18.0,
    font_size: f32 = 13.0,
    padding: [2]f32 = .{ 8, 6 },

    pub fn imeRect(tv: *const TerminalView, bounds: Rect) Rect {
        const col = @min(tv.snapshot.cursor.col, tv.snapshot.cols -| 1);
        const row = @min(tv.snapshot.cursor.row, tv.snapshot.rows -| 1);
        const x = bounds.x + tv.padding[0] + @as(f32, @floatFromInt(col)) * tv.cell_w;
        const y = bounds.y + tv.padding[1] + @as(f32, @floatFromInt(row)) * tv.cell_h;
        const chars = @max(@as(usize, 1), tv.snapshot.preedit.len);
        return .{
            .x = x,
            .y = y,
            .w = @as(f32, @floatFromInt(chars)) * tv.cell_w,
            .h = tv.cell_h,
        };
    }

    pub fn cellAtPoint(tv: *const TerminalView, bounds: Rect, pt: [2]f32) CellPos {
        if (tv.cell_w <= 0 or tv.cell_h <= 0 or tv.snapshot.cols == 0 or tv.snapshot.rows == 0) {
            return .{};
        }
        const rx = @max(0.0, pt[0] - bounds.x - tv.padding[0]);
        const ry = @max(0.0, pt[1] - bounds.y - tv.padding[1]);
        const max_col: f32 = @floatFromInt(tv.snapshot.cols - 1);
        const max_row: f32 = @floatFromInt(tv.snapshot.rows - 1);
        const col: u16 = @intFromFloat(@min(max_col, @floor(rx / tv.cell_w)));
        const row: u16 = @intFromFloat(@min(max_row, @floor(ry / tv.cell_h)));
        return .{ .col = col, .row = row };
    }

    pub fn customWidget(tv: *const TerminalView) types.CustomWidget {
        return .{ .context = tv, .measure = measure, .draw = draw };
    }

    fn measure(raw: ?*const anyopaque, _: [2]f32) [2]f32 {
        const tv: *const TerminalView = @ptrCast(@alignCast(raw orelse return .{ 0, 0 }));
        const w = @as(f32, @floatFromInt(tv.snapshot.cols)) * tv.cell_w + tv.padding[0] * 2;
        const h = @as(f32, @floatFromInt(tv.snapshot.rows)) * tv.cell_h + tv.padding[1] * 2;
        return .{ w, h };
    }

    fn draw(
        raw: ?*const anyopaque,
        p: *Painter,
        t: *Text,
        rect: Rect,
        _: types.State,
    ) void {
        const tv: *const TerminalView = @ptrCast(@alignCast(raw orelse return));
        if (rect.w <= 0 or rect.h <= 0) return;
        p.group(0, rect, 0, .{ 1, 0, 0, 1, 0, 0 }, null);
        defer p.restore();
        const sq: @Vector(4, f32) = @splat(0);
        p.fill(rect, sq, tv.palette.bg);
        const snap = tv.snapshot;
        var utf8_buf: [4]u8 = undefined;
        var row: u16 = 0;
        while (row < snap.rows) : (row += 1) {
            const cy = rect.y + tv.padding[1] + @as(f32, @floatFromInt(row)) * tv.cell_h;
            if (cy > rect.y + rect.h) break;
            var col: u16 = 0;
            while (col < snap.cols) : (col += 1) {
                const cell = snap.cellAt(col, row) orelse continue;
                if (cell.attrs.wide_tail) continue;
                const cx = rect.x + tv.padding[0] + @as(f32, @floatFromInt(col)) * tv.cell_w;
                const cw = if (cell.attrs.wide) tv.cell_w * 2 else tv.cell_w;
                const cell_r: Rect = .{ .x = cx, .y = cy, .w = cw, .h = tv.cell_h };
                var fg = resolveColor(cell.fg, tv.palette);
                var bg = resolveColor(cell.bg, tv.palette);
                if (cell.attrs.inverse) {
                    const tmp = fg;
                    fg = bg;
                    bg = tmp;
                }
                if (cell.attrs.dim) fg[3] *= 0.6;
                if (cell.attrs.inverse or cell.bg != .default_bg) {
                    p.fill(cell_r, sq, bg);
                }
                if (snap.selection) |sel| {
                    if (sel.contains(col, row)) p.fill(cell_r, sq, tv.palette.selection);
                }
                if (cell.cp != ' ' and cell.cp != 0) {
                    if (!paintBoxDrawing(p, cell.cp, cell_r, fg)) {
                        const n = std.unicode.utf8Encode(cell.cp, &utf8_buf) catch 0;
                        if (n > 0) {
                            const ts: text_mod.Style = .{
                                .size = tv.font_size,
                                .weight = if (cell.attrs.bold) 700 else 400,
                                .color = fg,
                                .families = tokens.font.mono,
                            };
                            t.draw(utf8_buf[0..n], cell_r, &ts);
                        }
                    }
                }
                if (cell.attrs.underline) {
                    p.fill(.{ .x = cx, .y = cy + tv.cell_h - 2, .w = cw, .h = 1 }, sq, fg);
                }
                if (cell.attrs.strike) {
                    p.fill(.{ .x = cx, .y = cy + tv.cell_h * 0.5, .w = cw, .h = 1 }, sq, fg);
                }
            }
        }
        if (snap.cursor.visible) {
            const ccol: f32 = @floatFromInt(snap.cursor.col);
            const crow: f32 = @floatFromInt(snap.cursor.row);
            const cur_x = rect.x + tv.padding[0] + ccol * tv.cell_w;
            const cur_y = rect.y + tv.padding[1] + crow * tv.cell_h;
            const cur_r: Rect = switch (snap.cursor.shape) {
                .block => .{ .x = cur_x, .y = cur_y, .w = tv.cell_w, .h = tv.cell_h },
                .beam => .{ .x = cur_x, .y = cur_y, .w = 2, .h = tv.cell_h },
                .underline => .{ .x = cur_x, .y = cur_y + tv.cell_h - 2, .w = tv.cell_w, .h = 2 },
            };
            p.fill(cur_r, sq, tv.palette.cursor);
        }
        if (snap.preedit.len > 0) {
            const ime = tv.imeRect(rect);
            p.fill(ime, @splat(2), tokens.dark_theme.popover);
            const ul: Rect = .{ .x = ime.x, .y = ime.y + ime.h - 2, .w = ime.w, .h = 2 };
            p.fill(ul, sq, tv.palette.cursor);
            const ps: text_mod.Style = .{
                .size = tv.font_size,
                .color = tv.palette.fg,
                .families = tokens.font.mono,
            };
            t.draw(snap.preedit, ime, &ps);
        }
    }
};

test "Attrs is 1 byte and resolveColor decodes ANSI 16, 256 cube, grayscale, and RGB" {
    try std.testing.expectEqual(@as(usize, 1), @sizeOf(Attrs));
    const pal = Palette.dark;
    try std.testing.expectEqual(pal.fg, resolveColor(.default_fg, pal));
    try std.testing.expectEqual(pal.bg, resolveColor(.default_bg, pal));
    try std.testing.expectEqual(pal.ansi[1], resolveColor(.{ .ansi16 = 1 }, pal));
    const red_cube = resolveColor(.{ .ansi256 = 196 }, pal);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), red_cube[0], 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), red_cube[1], 0.001);
    const gray = resolveColor(.{ .ansi256 = 232 }, pal);
    try std.testing.expectApproxEqAbs(@as(f32, 8.0 / 255.0), gray[0], 0.001);
    const custom = resolveColor(.{ .rgb = .{ 0, 128, 255 } }, pal);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), custom[2], 0.001);
}

test "CellRange, SplitPane layout, procedural box check, and imeRect work accurately" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const sel: CellRange = .{ .start = .{ .col = 5, .row = 2 }, .end = .{ .col = 2, .row = 1 } };
    try std.testing.expect(sel.contains(3, 1));
    try std.testing.expect(sel.contains(4, 2));
    try std.testing.expect(!sel.contains(1, 1));

    const nodes = [_]SplitPane.Node{
        .{ .branch = .{ .axis = .horizontal, .ratio = 0.5, .first = 1, .second = 2 } },
        .{ .leaf = 10 },
        .{ .branch = .{ .axis = .vertical, .ratio = 0.25, .first = 3, .second = 4 } },
        .{ .leaf = 20 },
        .{ .leaf = 30 },
    };
    const rects = try SplitPane.layout(arena.allocator(), &nodes, 0, .{ .w = 404, .h = 204 }, 4);
    try std.testing.expectEqual(@as(usize, 3), rects.len);
    try std.testing.expectEqual(@as(u32, 10), rects[0].id);
    try std.testing.expectApproxEqAbs(@as(f32, 200), rects[0].rect.w, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 50), rects[1].rect.h, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 150), rects[2].rect.h, 0.01);

    try std.testing.expect(isProceduralBox(0x2500));
    try std.testing.expect(isProceduralBox(0x2588));
    try std.testing.expect(!isProceduralBox('A'));
    try std.testing.expect(boxArms(0x253C) != null);

    const tv: TerminalView = .{
        .snapshot = .{
            .cols = 40,
            .rows = 12,
            .cursor = .{ .col = 3, .row = 2 },
            .preedit = "ab",
        },
        .cell_w = 10,
        .cell_h = 20,
        .padding = .{ 4, 4 },
    };
    const ime = tv.imeRect(.{ .x = 10, .y = 20, .w = 500, .h = 300 });
    try std.testing.expectApproxEqAbs(@as(f32, 44), ime.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 64), ime.y, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 20), ime.w, 0.01);
}
