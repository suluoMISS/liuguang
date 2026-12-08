// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT

const std = @import("std");

pub const Phase = enum { start, move, end, cancel };
pub const Action = enum { wait, save, flip };

pub const Drag = struct {
    start_width: f32 = 0,
    moved: bool = false,
};

pub const PanelSpec = struct {
    least: f32,
    most: f32,
    close_below: f32,
    open_past: f32,
    still_px: f32 = 3,
};

pub const PanelOutcome = struct {
    action: Action,
    width: f32,
};

pub const RailSpec = struct {
    least: f32,
    most: f32,
    collapse_below: f32,
    compact_width: f32,
    default_width: f32,
    still_px: f32 = 3,
};

pub const RailOutcome = struct {
    commit: bool,
    compact: ?bool = null,
    width: ?f32 = null,
};

pub fn panel(
    drag: *Drag,
    current: f32,
    open: bool,
    phase: Phase,
    dx: f32,
    spec: PanelSpec,
) PanelOutcome {
    if (phase == .start) {
        drag.* = .{ .start_width = current, .moved = false };
        return .{ .action = .wait, .width = current };
    }
    if (drag.start_width == 0) return .{ .action = .wait, .width = current };
    const moved = drag.moved or @abs(dx) > spec.still_px;
    const ended = phase == .end;
    drag.moved = moved and phase == .move;
    if (phase == .cancel) return .{ .action = .save, .width = drag.start_width };
    if (!moved) return .{ .action = if (ended) .flip else .wait, .width = current };
    if (!open and dx >= spec.open_past) return .{ .action = .wait, .width = current };
    const next = drag.start_width - dx;
    if (!open or (ended and next < spec.close_below)) {
        const restore = drag.start_width;
        drag.start_width = 0;
        return .{ .action = .flip, .width = restore };
    }
    const clamped = @round(std.math.clamp(next, spec.least, spec.most));
    return .{ .action = if (ended) .save else .wait, .width = clamped };
}

pub fn rail(
    drag: *Drag,
    current: ?f32,
    compact: bool,
    phase: Phase,
    dx: f32,
    spec: RailSpec,
) RailOutcome {
    if (phase == .start) {
        const wide = current orelse spec.default_width;
        drag.* = .{ .start_width = if (compact) spec.compact_width else wide, .moved = false };
        return .{ .commit = false };
    }
    drag.moved = drag.moved or @abs(dx) > spec.still_px;
    if (drag.moved) {
        const raw = drag.start_width + dx;
        const clamped = std.math.clamp(raw, spec.least, spec.most);
        const next_compact = raw < spec.collapse_below;
        return .{
            .commit = phase != .move,
            .compact = next_compact,
            .width = if (next_compact) null else @round(clamped),
        };
    }
    if (phase == .end) return .{ .commit = true, .compact = !compact };
    return .{ .commit = phase != .move };
}

test "panel splitter handles click toggle, open threshold, clamping, collapse, and cancel" {
    const spec: PanelSpec = .{ .least = 260, .most = 440, .close_below = 220, .open_past = -60 };
    var drag: Drag = undefined;
    var width: f32 = 320;
    const steps = [_]struct { bool, Phase, f32, Action, f32 }{
        .{ false, .start, 0, .wait, 320 },
        .{ false, .end, 2, .flip, 320 },
        .{ false, .start, 0, .wait, 320 },
        .{ false, .end, -40, .wait, 320 },
        .{ false, .start, 0, .wait, 320 },
        .{ false, .end, -80, .flip, 320 },
        .{ true, .start, 0, .wait, 320 },
        .{ true, .move, -40, .wait, 360 },
        .{ true, .end, -400, .save, 440 },
        .{ true, .start, 0, .wait, 440 },
        .{ true, .move, 300, .wait, 260 },
        .{ true, .end, 300, .flip, 440 },
        .{ true, .start, 0, .wait, 440 },
        .{ true, .move, 40, .wait, 400 },
        .{ true, .cancel, 40, .save, 440 },
        .{ false, .start, 0, .wait, 440 },
        .{ false, .move, -70, .flip, 440 },
        .{ true, .move, -100, .wait, 440 },
        .{ true, .end, -100, .wait, 440 },
    };
    for (steps) |step| {
        const open, const phase, const dx, const want_act, const want_w = step;
        const out = panel(&drag, width, open, phase, dx, spec);
        width = out.width;
        try std.testing.expectEqual(want_act, out.action);
        try std.testing.expectEqual(want_w, width);
    }
}

test "rail splitter toggles on click and collapses or clamps on drag" {
    const spec: RailSpec = .{
        .least = 200,
        .most = 320,
        .collapse_below = 140,
        .compact_width = 64,
        .default_width = 232,
    };
    var drag: Drag = undefined;
    try std.testing.expect(!rail(&drag, 144, false, .start, 0, spec).commit);
    const click = rail(&drag, 144, false, .end, 1, spec);
    try std.testing.expect(click.commit and click.compact.? == true and click.width == null);
    _ = rail(&drag, 144, true, .start, 0, spec);
    const expand = rail(&drag, 144, true, .end, 0, spec);
    try std.testing.expect(expand.commit and expand.compact.? == false);
    _ = rail(&drag, 144, false, .start, 0, spec);
    const grown = rail(&drag, 144, false, .end, 80, spec);
    try std.testing.expect(grown.commit and grown.compact.? == false);
    try std.testing.expectEqual(@as(?f32, 224), grown.width);
    _ = rail(&drag, 224, false, .start, 0, spec);
    const collapsed = rail(&drag, 224, false, .end, -120, spec);
    try std.testing.expect(collapsed.commit and collapsed.compact.? == true);
    try std.testing.expectEqual(@as(?f32, null), collapsed.width);
}
