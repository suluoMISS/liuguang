// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Tone = enum(u8) {
    neutral,
    info,
    success,
    warning,
    err,
};

pub const Toast = struct {
    id: u64 = 0,
    title: []const u8,
    detail: []const u8 = "",
    tone: Tone = .neutral,
    duration_ms: u32 = 4000,
    action_label: ?[]const u8 = null,
};

pub const Entry = struct {
    toast: Toast,
    remaining_ms: u32,
    hovered: bool = false,
    persistent: bool = false,
};

pub const ToastStack = struct {
    entries: std.ArrayList(Entry) = .empty,
    next_id: u64 = 1,
    max_visible: usize = 3,

    pub fn deinit(ts: *ToastStack, gpa: Allocator) void {
        ts.entries.deinit(gpa);
        ts.* = .{};
    }

    pub fn push(ts: *ToastStack, gpa: Allocator, input: Toast) Allocator.Error!u64 {
        var toast = input;
        if (toast.id == 0) {
            toast.id = ts.next_id;
            ts.next_id +%= 1;
            if (ts.next_id == 0) ts.next_id = 1;
        } else {
            for (ts.entries.items) |*entry| {
                if (entry.toast.id == toast.id) {
                    entry.toast = toast;
                    entry.remaining_ms = toast.duration_ms;
                    entry.persistent = toast.duration_ms == 0;
                    return toast.id;
                }
            }
        }
        try ts.entries.append(gpa, .{
            .toast = toast,
            .remaining_ms = toast.duration_ms,
            .hovered = false,
            .persistent = toast.duration_ms == 0,
        });
        return toast.id;
    }

    pub fn dismiss(ts: *ToastStack, id: u64) bool {
        for (ts.entries.items, 0..) |entry, idx| {
            if (entry.toast.id == id) {
                _ = ts.entries.orderedRemove(idx);
                return true;
            }
        }
        return false;
    }

    pub fn dismissAll(ts: *ToastStack) void {
        ts.entries.clearRetainingCapacity();
    }

    pub fn setHovered(ts: *ToastStack, id: u64, hovered: bool) bool {
        for (ts.entries.items) |*entry| {
            if (entry.toast.id == id) {
                entry.hovered = hovered;
                return true;
            }
        }
        return false;
    }

    pub fn setAllHovered(ts: *ToastStack, hovered: bool) void {
        for (ts.entries.items) |*entry| entry.hovered = hovered;
    }

    pub fn tick(ts: *ToastStack, dt_ms: u32) usize {
        if (dt_ms == 0) return 0;
        var expired: usize = 0;
        var i: usize = 0;
        while (i < ts.entries.items.len) {
            const entry = &ts.entries.items[i];
            if (entry.persistent or entry.hovered) {
                i += 1;
                continue;
            }
            if (dt_ms >= entry.remaining_ms) {
                _ = ts.entries.orderedRemove(i);
                expired += 1;
            } else {
                entry.remaining_ms -= dt_ms;
                i += 1;
            }
        }
        return expired;
    }

    pub fn visible(ts: *const ToastStack) []const Entry {
        const n = ts.entries.items.len;
        if (ts.max_visible == 0 or n <= ts.max_visible) return ts.entries.items;
        return ts.entries.items[n - ts.max_visible ..];
    }

    pub fn count(ts: *const ToastStack) usize {
        return ts.entries.items.len;
    }
};

test "ToastStack caps visible stack, pauses countdown on hover, and expires on tick" {
    const gpa = std.testing.allocator;
    var ts: ToastStack = .{ .max_visible = 2 };
    defer ts.deinit(gpa);

    const id1 = try ts.push(gpa, .{ .title = "Saved", .duration_ms = 1000 });
    const id2 = try ts.push(gpa, .{ .title = "Uploaded", .duration_ms = 2000 });
    const id3 = try ts.push(gpa, .{ .title = "Pinned", .duration_ms = 0, .action_label = "Undo" });
    try std.testing.expectEqual(@as(usize, 3), ts.count());
    try std.testing.expectEqual(@as(usize, 2), ts.visible().len);
    try std.testing.expectEqual(id2, ts.visible()[0].toast.id);
    try std.testing.expectEqual(id3, ts.visible()[1].toast.id);

    try std.testing.expect(ts.setHovered(id1, true));
    try std.testing.expectEqual(@as(usize, 0), ts.tick(1500));
    try std.testing.expectEqual(@as(usize, 3), ts.count());
    try std.testing.expect(ts.setHovered(id1, false));
    try std.testing.expectEqual(@as(usize, 2), ts.tick(1000));
    try std.testing.expectEqual(@as(usize, 1), ts.count());
    try std.testing.expect(ts.dismiss(id3));
    try std.testing.expectEqual(@as(usize, 0), ts.count());
}
