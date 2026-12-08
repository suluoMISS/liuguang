// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const units = @import("../units.zig");

const Rect = units.Rect;

pub const Placement = enum(u8) {
    bottom_start,
    bottom_end,
    top_start,
    top_end,
    right_start,
    left_start,

    pub fn opposite(pl: Placement) Placement {
        return switch (pl) {
            .bottom_start => .top_start,
            .bottom_end => .top_end,
            .top_start => .bottom_start,
            .top_end => .bottom_end,
            .right_start => .left_start,
            .left_start => .right_start,
        };
    }
};

pub const Placed = struct {
    rect: Rect,
    placement: Placement,
    flipped: bool,
};

fn rawRect(anchor: Rect, size: [2]f32, pl: Placement, gap: f32) Rect {
    const w = @max(0.0, size[0]);
    const h = @max(0.0, size[1]);
    return switch (pl) {
        .bottom_start => .{ .x = anchor.x, .y = anchor.y + anchor.h + gap, .w = w, .h = h },
        .bottom_end => .{
            .x = anchor.x + anchor.w - w,
            .y = anchor.y + anchor.h + gap,
            .w = w,
            .h = h,
        },
        .top_start => .{ .x = anchor.x, .y = anchor.y - h - gap, .w = w, .h = h },
        .top_end => .{ .x = anchor.x + anchor.w - w, .y = anchor.y - h - gap, .w = w, .h = h },
        .right_start => .{ .x = anchor.x + anchor.w + gap, .y = anchor.y, .w = w, .h = h },
        .left_start => .{ .x = anchor.x - w - gap, .y = anchor.y, .w = w, .h = h },
    };
}

fn primaryOverflow(r: Rect, vp: Rect, pl: Placement, margin: f32) f32 {
    return switch (pl) {
        .bottom_start, .bottom_end => @max(0.0, (r.y + r.h) - (vp.y + vp.h - margin)),
        .top_start, .top_end => @max(0.0, (vp.y + margin) - r.y),
        .right_start => @max(0.0, (r.x + r.w) - (vp.x + vp.w - margin)),
        .left_start => @max(0.0, (vp.x + margin) - r.x),
    };
}

pub fn placePopover(
    anchor: Rect,
    size: [2]f32,
    viewport: Rect,
    preferred: Placement,
    margin: f32,
) Placed {
    const m = @max(0.0, margin);
    var pl = preferred;
    var cand = rawRect(anchor, size, pl, m);
    var flipped = false;
    const over = primaryOverflow(cand, viewport, pl, m);
    if (over > 0) {
        const opp = pl.opposite();
        const alt = rawRect(anchor, size, opp, m);
        if (primaryOverflow(alt, viewport, opp, m) < over) {
            pl = opp;
            cand = alt;
            flipped = true;
        }
    }
    const max_x = @max(viewport.x + m, viewport.x + viewport.w - cand.w - m);
    const max_y = @max(viewport.y + m, viewport.y + viewport.h - cand.h - m);
    cand.x = std.math.clamp(cand.x, viewport.x + m, max_x);
    cand.y = std.math.clamp(cand.y, viewport.y + m, max_y);
    return .{ .rect = cand, .placement = pl, .flipped = flipped };
}

pub const MenuItem = struct {
    id: []const u8,
    label: []const u8,
    shortcut: []const u8 = "",
    disabled: bool = false,
    separator: bool = false,
    submenu: []const MenuItem = &.{},
};

pub const MenuAction = union(enum) {
    none,
    moved,
    opened_submenu: usize,
    closed_submenu,
    activated: []const u8,
    closed,
};

pub const ContextMenu = struct {
    pub const max_depth = 6;

    const Level = struct {
        items: []const MenuItem = &.{},
        selected: ?usize = null,
    };

    stack: [max_depth]Level = @splat(.{}),
    depth: usize = 0,
    is_open: bool = false,
    placed: Placed = .{ .rect = .{}, .placement = .bottom_start, .flipped = false },

    pub fn open(
        cm: *ContextMenu,
        items: []const MenuItem,
        anchor: Rect,
        size: [2]f32,
        viewport: Rect,
        margin: f32,
    ) void {
        cm.is_open = true;
        cm.depth = 1;
        cm.stack[0] = .{ .items = items, .selected = firstSelectable(items) };
        cm.placed = placePopover(anchor, size, viewport, .bottom_start, margin);
    }

    pub fn close(cm: *ContextMenu) void {
        cm.is_open = false;
        cm.depth = 0;
    }

    pub fn activeItems(cm: *const ContextMenu) []const MenuItem {
        if (!cm.is_open or cm.depth == 0) return &.{};
        return cm.stack[cm.depth - 1].items;
    }

    pub fn activeSelection(cm: *const ContextMenu) ?usize {
        if (!cm.is_open or cm.depth == 0) return null;
        return cm.stack[cm.depth - 1].selected;
    }

    pub fn handleKey(cm: *ContextMenu, sym: u32) MenuAction {
        if (!cm.is_open or cm.depth == 0) return .none;
        const level = &cm.stack[cm.depth - 1];
        switch (sym) {
            0xff1b => {
                cm.close();
                return .closed;
            },
            0xff54 => {
                level.selected = stepSelectable(level.items, level.selected, 1);
                return .moved;
            },
            0xff52 => {
                level.selected = stepSelectable(level.items, level.selected, -1);
                return .moved;
            },
            0xff53 => {
                const idx = level.selected orelse return .none;
                if (idx >= level.items.len) return .none;
                const sub = level.items[idx].submenu;
                if (sub.len == 0 or cm.depth >= max_depth) return .none;
                cm.stack[cm.depth] = .{ .items = sub, .selected = firstSelectable(sub) };
                cm.depth += 1;
                return .{ .opened_submenu = idx };
            },
            0xff51 => {
                if (cm.depth <= 1) return .none;
                cm.depth -= 1;
                return .closed_submenu;
            },
            0xff0d, 0xff8d, ' ' => {
                const idx = level.selected orelse return .none;
                if (idx >= level.items.len) return .none;
                const item = level.items[idx];
                if (item.disabled or item.separator) return .none;
                if (item.submenu.len > 0 and cm.depth < max_depth) {
                    cm.stack[cm.depth] = .{
                        .items = item.submenu,
                        .selected = firstSelectable(item.submenu),
                    };
                    cm.depth += 1;
                    return .{ .opened_submenu = idx };
                }
                cm.close();
                return .{ .activated = item.id };
            },
            else => return .none,
        }
    }
};

fn isSelectable(item: MenuItem) bool {
    return !item.disabled and !item.separator;
}

fn firstSelectable(items: []const MenuItem) ?usize {
    for (items, 0..) |item, i| if (isSelectable(item)) return i;
    return null;
}

fn stepSelectable(items: []const MenuItem, current: ?usize, dir: i32) ?usize {
    if (items.len == 0) return null;
    const n: isize = @intCast(items.len);
    const start: isize = if (current) |c| @intCast(c) else if (dir > 0) -1 else 0;
    var step: usize = 0;
    while (step < items.len) : (step += 1) {
        const delta: isize = @as(isize, @intCast(step + 1)) * @as(isize, dir);
        const idx: usize = @intCast(@mod(start + delta, n));
        if (isSelectable(items[idx])) return idx;
    }
    return current;
}

test "placePopover flips when overflowing viewport and shifts cleanly inside bounds" {
    const vp: Rect = .{ .x = 0, .y = 0, .w = 800, .h = 600 };
    const bottom_anchor: Rect = .{ .x = 720, .y = 540, .w = 60, .h = 28 };
    const res = placePopover(bottom_anchor, .{ 200, 120 }, vp, .bottom_start, 8);
    try std.testing.expect(res.flipped);
    try std.testing.expectEqual(Placement.top_start, res.placement);
    try std.testing.expect(res.rect.y + res.rect.h <= bottom_anchor.y);
    try std.testing.expect(res.rect.x + res.rect.w <= vp.w - 8);

    const right_anchor: Rect = .{ .x = 700, .y = 100, .w = 40, .h = 30 };
    const side = placePopover(right_anchor, .{ 180, 100 }, vp, .right_start, 8);
    try std.testing.expect(side.flipped);
    try std.testing.expectEqual(Placement.left_start, side.placement);
}

test "ContextMenu skips disabled/separators and navigates submenus with arrow keys" {
    const sub = [_]MenuItem{
        .{ .id = "png", .label = "PNG" },
        .{ .id = "svg", .label = "SVG" },
    };
    const root = [_]MenuItem{
        .{ .id = "copy", .label = "Copy" },
        .{ .id = "sep", .label = "", .separator = true },
        .{ .id = "cut", .label = "Cut", .disabled = true },
        .{ .id = "export", .label = "Export", .submenu = &sub },
    };
    var cm: ContextMenu = .{};
    const vp: Rect = .{ .w = 800, .h = 600 };
    cm.open(&root, .{ .x = 20, .y = 20, .w = 40, .h = 20 }, .{ 180, 120 }, vp, 6);
    try std.testing.expectEqual(@as(?usize, 0), cm.activeSelection());
    try std.testing.expect(cm.handleKey(0xff54) == .moved);
    try std.testing.expectEqual(@as(?usize, 3), cm.activeSelection());
    const opened = cm.handleKey(0xff53);
    try std.testing.expectEqual(@as(usize, 3), opened.opened_submenu);
    try std.testing.expectEqual(@as(usize, 2), cm.depth);
    try std.testing.expect(cm.handleKey(0xff54) == .moved);
    const act = cm.handleKey(0xff0d);
    try std.testing.expectEqualStrings("svg", act.activated);
    try std.testing.expect(!cm.is_open);
}
