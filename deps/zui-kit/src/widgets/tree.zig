// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const TreeNode = struct {
    id: u64,
    depth: u16 = 0,
    label: []const u8 = "",
    has_children: bool = false,
    expanded: bool = false,
};

pub const VisibleRow = struct {
    node_index: usize,
    id: u64,
    depth: u16,
    has_children: bool,
    expanded: bool,
};

pub const NavKey = enum(u8) {
    up,
    down,
    left,
    right,
    home,
    end,
};

pub const TreeController = struct {
    visible: std.ArrayList(VisibleRow) = .empty,
    selected_id: ?u64 = null,

    pub fn deinit(tc: *TreeController, gpa: Allocator) void {
        tc.visible.deinit(gpa);
        tc.* = .{};
    }

    pub fn rebuild(
        tc: *TreeController,
        gpa: Allocator,
        nodes: []const TreeNode,
    ) Allocator.Error!void {
        tc.visible.clearRetainingCapacity();
        var hidden_depth: ?u16 = null;
        for (nodes, 0..) |node, idx| {
            if (hidden_depth) |hd| {
                if (node.depth > hd) continue;
                hidden_depth = null;
            }
            try tc.visible.append(gpa, .{
                .node_index = idx,
                .id = node.id,
                .depth = node.depth,
                .has_children = node.has_children,
                .expanded = node.expanded,
            });
            if (node.has_children and !node.expanded) {
                hidden_depth = node.depth;
            }
        }
        if (tc.selected_id) |sid| {
            if (tc.visibleIndex(sid) == null) {
                tc.selected_id = if (tc.visible.items.len > 0) tc.visible.items[0].id else null;
            }
        } else if (tc.visible.items.len > 0) {
            tc.selected_id = tc.visible.items[0].id;
        }
    }

    pub fn visibleIndex(tc: *const TreeController, id: u64) ?usize {
        for (tc.visible.items, 0..) |row, idx| {
            if (row.id == id) return idx;
        }
        return null;
    }

    pub fn findNode(nodes: []const TreeNode, id: u64) ?usize {
        for (nodes, 0..) |n, idx| {
            if (n.id == id) return idx;
        }
        return null;
    }

    pub fn toggle(
        tc: *TreeController,
        gpa: Allocator,
        nodes: []TreeNode,
        id: u64,
    ) Allocator.Error!bool {
        const idx = findNode(nodes, id) orelse return false;
        if (!nodes[idx].has_children) return false;
        nodes[idx].expanded = !nodes[idx].expanded;
        try tc.rebuild(gpa, nodes);
        return true;
    }

    pub fn setExpanded(
        tc: *TreeController,
        gpa: Allocator,
        nodes: []TreeNode,
        id: u64,
        open: bool,
    ) Allocator.Error!bool {
        const idx = findNode(nodes, id) orelse return false;
        if (!nodes[idx].has_children or nodes[idx].expanded == open) return false;
        nodes[idx].expanded = open;
        try tc.rebuild(gpa, nodes);
        return true;
    }

    pub fn expandAll(
        tc: *TreeController,
        gpa: Allocator,
        nodes: []TreeNode,
    ) Allocator.Error!void {
        for (nodes) |*n| {
            if (n.has_children) n.expanded = true;
        }
        try tc.rebuild(gpa, nodes);
    }

    pub fn collapseAll(
        tc: *TreeController,
        gpa: Allocator,
        nodes: []TreeNode,
    ) Allocator.Error!void {
        for (nodes) |*n| {
            if (n.has_children) n.expanded = false;
        }
        try tc.rebuild(gpa, nodes);
    }

    pub fn handleKey(
        tc: *TreeController,
        gpa: Allocator,
        nodes: []TreeNode,
        key: NavKey,
    ) Allocator.Error!bool {
        if (tc.visible.items.len == 0) return false;
        const cur_idx = if (tc.selected_id) |sid| tc.visibleIndex(sid) orelse 0 else 0;
        const cur = tc.visible.items[cur_idx];
        switch (key) {
            .up => {
                if (cur_idx == 0) return false;
                tc.selected_id = tc.visible.items[cur_idx - 1].id;
                return true;
            },
            .down => {
                if (cur_idx + 1 >= tc.visible.items.len) return false;
                tc.selected_id = tc.visible.items[cur_idx + 1].id;
                return true;
            },
            .home => {
                tc.selected_id = tc.visible.items[0].id;
                return true;
            },
            .end => {
                tc.selected_id = tc.visible.items[tc.visible.items.len - 1].id;
                return true;
            },
            .left => {
                if (cur.has_children and cur.expanded) {
                    return tc.setExpanded(gpa, nodes, cur.id, false);
                }
                var i = cur_idx;
                while (i > 0) {
                    i -= 1;
                    if (tc.visible.items[i].depth < cur.depth) {
                        tc.selected_id = tc.visible.items[i].id;
                        return true;
                    }
                }
                return false;
            },
            .right => {
                if (cur.has_children and !cur.expanded) {
                    return tc.setExpanded(gpa, nodes, cur.id, true);
                }
                if (cur_idx + 1 < tc.visible.items.len and
                    tc.visible.items[cur_idx + 1].depth > cur.depth)
                {
                    tc.selected_id = tc.visible.items[cur_idx + 1].id;
                    return true;
                }
                return false;
            },
        }
    }

    pub fn handleKeySym(
        tc: *TreeController,
        gpa: Allocator,
        nodes: []TreeNode,
        sym: u32,
    ) Allocator.Error!bool {
        const key: NavKey = switch (sym) {
            0xff52 => .up,
            0xff54 => .down,
            0xff51 => .left,
            0xff53 => .right,
            0xff50 => .home,
            0xff57 => .end,
            else => return false,
        };
        return tc.handleKey(gpa, nodes, key);
    }

    pub fn windowRange(
        tc: *const TreeController,
        scroll_y: f32,
        viewport_h: f32,
        row_height: f32,
        overscan: usize,
    ) [2]usize {
        const total = tc.visible.items.len;
        if (total == 0 or row_height <= 0 or viewport_h <= 0) return .{ 0, 0 };
        const top = @max(0.0, scroll_y);
        const raw_first: usize = @intFromFloat(@floor(top / row_height));
        const raw_last: usize = @intFromFloat(@ceil((top + viewport_h) / row_height));
        const first = if (raw_first > overscan) raw_first - overscan else 0;
        const last = @min(total, raw_last + overscan);
        return .{ @min(first, total), last };
    }

    pub fn visibleWindow(
        tc: *const TreeController,
        scroll_y: f32,
        viewport_h: f32,
        row_height: f32,
        overscan: usize,
    ) []const VisibleRow {
        const r = tc.windowRange(scroll_y, viewport_h, row_height, overscan);
        return tc.visible.items[r[0]..r[1]];
    }
};

test "TreeController projects visible rows, toggles, navigates via keys, and slices O(1)" {
    var nodes = [_]TreeNode{
        .{ .id = 1, .depth = 0, .label = "src", .has_children = true, .expanded = true },
        .{ .id = 2, .depth = 1, .label = "widgets", .has_children = true, .expanded = false },
        .{ .id = 3, .depth = 2, .label = "tree.zig", .has_children = false },
        .{ .id = 4, .depth = 1, .label = "root.zig", .has_children = false },
        .{ .id = 5, .depth = 0, .label = "build.zig", .has_children = false },
    };
    const gpa = std.testing.allocator;
    var tc: TreeController = .{};
    defer tc.deinit(gpa);
    try tc.rebuild(gpa, &nodes);
    try std.testing.expectEqual(@as(usize, 4), tc.visible.items.len);
    try std.testing.expectEqual(@as(?u64, 1), tc.selected_id);

    try std.testing.expect(try tc.handleKey(gpa, &nodes, .down));
    try std.testing.expectEqual(@as(?u64, 2), tc.selected_id);
    try std.testing.expect(try tc.handleKey(gpa, &nodes, .right));
    try std.testing.expectEqual(@as(usize, 5), tc.visible.items.len);
    try std.testing.expect(try tc.handleKey(gpa, &nodes, .right));
    try std.testing.expectEqual(@as(?u64, 3), tc.selected_id);
    try std.testing.expect(try tc.handleKey(gpa, &nodes, .left));
    try std.testing.expectEqual(@as(?u64, 2), tc.selected_id);
    try std.testing.expect(try tc.handleKey(gpa, &nodes, .left));
    try std.testing.expectEqual(@as(usize, 4), tc.visible.items.len);

    try tc.expandAll(gpa, &nodes);
    try std.testing.expectEqual(@as(usize, 5), tc.visible.items.len);
    const slice = tc.visibleWindow(24, 48, 24, 0);
    try std.testing.expectEqual(@as(usize, 2), slice.len);
    try std.testing.expectEqual(@as(u64, 2), slice[0].id);

    try tc.collapseAll(gpa, &nodes);
    try std.testing.expectEqual(@as(usize, 2), tc.visible.items.len);
    try std.testing.expect(try tc.toggle(gpa, &nodes, 1));
    try std.testing.expectEqual(@as(usize, 4), tc.visible.items.len);
}
