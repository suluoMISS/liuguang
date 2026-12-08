// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const units = @import("../units.zig");
const tokens = @import("../tokens.zig");

const Color = units.Color;

pub const Tone = enum(u8) {
    neutral,
    accent,
    destructive,
};

pub const Result = enum(u8) {
    pending,
    confirmed,
    cancelled,
};

pub const FocusTarget = enum(u8) {
    cancel,
    confirm,
};

pub const Descriptor = struct {
    title: []const u8,
    body: []const u8 = "",
    confirm_label: []const u8 = "Confirm",
    cancel_label: []const u8 = "Cancel",
    tone: Tone = .neutral,
    dismissible: bool = true,
};

pub const ConfirmDialog = struct {
    is_open: bool = false,
    spec: Descriptor = .{ .title = "" },
    focus: FocusTarget = .confirm,
    result: Result = .pending,

    pub fn open(d: *ConfirmDialog, spec: Descriptor) void {
        d.is_open = true;
        d.spec = spec;
        d.focus = if (spec.tone == .destructive) .cancel else .confirm;
        d.result = .pending;
    }

    pub fn close(d: *ConfirmDialog, res: Result) void {
        d.is_open = false;
        d.result = res;
    }

    pub fn confirm(d: *ConfirmDialog) Result {
        d.close(.confirmed);
        return .confirmed;
    }

    pub fn cancel(d: *ConfirmDialog) Result {
        d.close(.cancelled);
        return .cancelled;
    }

    pub fn handleKey(d: *ConfirmDialog, sym: u32, _: bool) Result {
        if (!d.is_open) return d.result;
        return switch (sym) {
            0xff1b => if (d.spec.dismissible) d.cancel() else .pending,
            0xff09, 0xfe20, 0xff51, 0xff53 => blk: {
                d.focus = if (d.focus == .confirm) .cancel else .confirm;
                break :blk .pending;
            },
            0xff0d, 0xff8d, ' ' => switch (d.focus) {
                .confirm => d.confirm(),
                .cancel => d.cancel(),
            },
            else => .pending,
        };
    }

    pub fn handleBackdropPress(d: *ConfirmDialog) Result {
        if (!d.is_open) return d.result;
        return if (d.spec.dismissible) d.cancel() else .pending;
    }

    pub fn accentColor(tone: Tone, theme: tokens.Theme) Color {
        return switch (tone) {
            .neutral => theme.text,
            .accent => theme.accent,
            .destructive => .{ 0.92, 0.30, 0.34, 1 },
        };
    }
};

test "ConfirmDialog traps focus with Tab, defaults destructive to cancel, and handles Escape" {
    var d: ConfirmDialog = .{};
    d.open(.{
        .title = "Delete workspace?",
        .body = "This cannot be undone.",
        .confirm_label = "Delete",
        .tone = .destructive,
    });
    try std.testing.expect(d.is_open);
    try std.testing.expectEqual(FocusTarget.cancel, d.focus);
    try std.testing.expectEqual(Result.pending, d.handleKey(0xff09, false));
    try std.testing.expectEqual(FocusTarget.confirm, d.focus);
    try std.testing.expectEqual(Result.confirmed, d.handleKey(0xff0d, false));
    try std.testing.expect(!d.is_open);

    d.open(.{ .title = "Save", .tone = .accent, .dismissible = false });
    try std.testing.expectEqual(FocusTarget.confirm, d.focus);
    try std.testing.expectEqual(Result.pending, d.handleKey(0xff1b, false));
    try std.testing.expect(d.is_open);

    d.open(.{ .title = "Close?", .dismissible = true });
    try std.testing.expectEqual(Result.cancelled, d.handleKey(0xff1b, false));
    try std.testing.expect(!d.is_open);
}
