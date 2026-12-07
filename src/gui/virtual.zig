// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
// Ryn-inspired virtualized list/grid range slicing, GPU-driven exponential glide
// scrolling (zui.Scene.animate), and draggable overlay scrollbar geometry.
const std = @import("std");
const zui = @import("zui");

pub const ScrollSlot = enum(u8) {
    none = 0,
    lib = 1,
    details = 2,
    settings = 3,
    displays = 4,
    playlists_list = 5,
    playlist_entries = 6,
    about = 7,

    pub fn idx(self: ScrollSlot) usize {
        return @backingInt(self);
    }

    pub fn contentTag(self: ScrollSlot) zui.Tag {
        const i: zui.Tag = @backingInt(self);
        return if (i == 0) 0 else 100 + i;
    }

    pub fn barTag(self: ScrollSlot) zui.Tag {
        const i: zui.Tag = @backingInt(self);
        return if (i == 0) 0 else 200 + i;
    }

    pub fn scrollbarHitId(self: ScrollSlot) u32 {
        return ID_SCROLLBAR_BASE + @as(u32, @backingInt(self));
    }

    pub fn fromScrollbarHitId(id: u32) ?ScrollSlot {
        if (id <= ID_SCROLLBAR_BASE or id >= ID_SCROLLBAR_BASE + SLOT_COUNT) return null;
        return @fromBackingInt(@intCast(@as(u8, @intCast(id - ID_SCROLLBAR_BASE))));
    }
};

pub const SLOT_COUNT: usize = std.enums.values(ScrollSlot).len;
pub const ID_SCROLLBAR_BASE: u32 = 1700;

/// Exact smooth decay curve used by Ryn (`presenter/layout/motion.zig`).
pub const GLIDE_CURVE: zui.Curve = .{ .decay = .{ .time_constant_ms = 40.0 } };
pub const GLIDE_DURATION_MS: f32 = 400.0;
pub const LINEAR_CURVE: zui.Curve = .{ .cubic = .{ 0.0, 0.0, 1.0, 1.0 } };

pub const Range = struct {
    first: usize = 0,
    end: usize = 0,
};

/// O(1) virtual slice calculation for fixed-pitch single-column lists and multi-column grids.
/// Matches Ryn `presenter/layout/list.zig::visible`.
pub fn uniformRange(total: usize, pitch: f32, cols: usize, from_y: f32, to_y: f32) Range {
    if (total == 0 or pitch <= 0.0 or cols == 0 or to_y <= 0.0) return .{ .first = 0, .end = 0 };
    const lo = @max(0.0, from_y);
    const hi = @max(lo, to_y);
    const first_row: usize = @intFromFloat(@floor(lo / pitch));
    const end_row: usize = @intFromFloat(@ceil(hi / pitch));
    const first = @min(first_row *| cols, total);
    const end = @min(end_row *| cols, total);
    return .{ .first = first, .end = @max(first, end) };
}

pub const BarMetrics = struct {
    thumb_h: f32,
    pace: f32,
    track_y: f32,
    track_h: f32,
    max_scroll: f32,

    pub fn thumbRect(self: BarMetrics, vp: zui.Rect, scroll_y: f32) zui.Rect {
        const clamped = std.math.clamp(scroll_y, 0.0, self.max_scroll);
        return .{
            .x = vp.x + vp.w - 7.0,
            .y = self.track_y + self.pace * clamped,
            .w = 4.0,
            .h = self.thumb_h,
        };
    }

    pub fn grabRect(vp: zui.Rect) zui.Rect {
        return .{ .x = vp.x + vp.w - 13.0, .y = vp.y, .w = 13.0, .h = vp.h };
    }
};

/// Computes overlay scrollbar geometry (matches Ryn `presenter/layout/controls.zig::barSpan`).
pub fn barMetrics(vp: zui.Rect, content_h: f32) ?BarMetrics {
    if (content_h <= vp.h + 1.0 or vp.h < 36.0) return null;
    const track_y = vp.y + 6.0;
    const track_h = vp.h - 12.0;
    if (track_h < 24.0) return null;
    const max_scroll = content_h - vp.h;
    const thumb_h = std.math.clamp(track_h * (vp.h / content_h), 28.0, track_h);
    const travel = @max(0.0, track_h - thumb_h);
    const pace = if (max_scroll > 0.0) travel / max_scroll else 0.0;
    return .{
        .thumb_h = thumb_h,
        .pace = pace,
        .track_y = track_y,
        .track_h = track_h,
        .max_scroll = max_scroll,
    };
}

pub const ScrollResult = enum { none, gpu_only, rebuild };

pub const WindowSpec = struct {
    base: f32,
    vis_from: f32,
    vis_to: f32,
    overscan: f32,
};

pub const ScrollState = struct {
    offset: f32 = 0,
    target: f32 = 0,
    glide_from: f32 = 0,
    glide_start_ns: u64 = 0,
    glide_active: bool = false,
    viewport: zui.Rect = .{},
    content_h: f32 = 0,
    max_scroll: f32 = 0,
    built_base: f32 = 0,
    built_min: f32 = 0,
    built_max: f32 = 0,
    built_valid: bool = false,
    overscan_px: f32 = 0,
    bar_pace: f32 = 0,
    bar_thumb_h: f32 = 0,
    bar_track_y: f32 = 0,

    pub fn currentAt(self: *const ScrollState, now_ns: u64) f32 {
        if (!self.glide_active) return std.math.clamp(self.offset, 0.0, self.max_scroll);
        const elapsed_ns = now_ns -| self.glide_start_ns;
        const elapsed_ms = @as(f64, @floatFromInt(elapsed_ns)) / 1e6;
        const s = zui.sample(GLIDE_CURVE, GLIDE_DURATION_MS, elapsed_ms, self.glide_from, self.target, 0.0);
        const val: f32 = if (s.done or @abs(s.value - self.target) < 0.25) self.target else @floatCast(s.value);
        return std.math.clamp(val, 0.0, self.max_scroll);
    }

    pub fn settleAt(self: *ScrollState, now_ns: u64) f32 {
        if (!self.glide_active) {
            self.offset = std.math.clamp(self.offset, 0.0, self.max_scroll);
            self.target = self.offset;
            return self.offset;
        }
        const elapsed_ns = now_ns -| self.glide_start_ns;
        const elapsed_ms = @as(f64, @floatFromInt(elapsed_ns)) / 1e6;
        const s = zui.sample(GLIDE_CURVE, GLIDE_DURATION_MS, elapsed_ms, self.glide_from, self.target, 0.0);
        if (s.done or @abs(s.value - self.target) < 0.25) {
            self.glide_active = false;
            self.offset = std.math.clamp(self.target, 0.0, self.max_scroll);
            self.target = self.offset;
            return self.offset;
        }
        self.offset = std.math.clamp(@as(f32, @floatCast(s.value)), 0.0, self.max_scroll);
        return self.offset;
    }

    /// Exact GPU translation Y offset currently applied to the content group.
    pub fn driftAt(self: *const ScrollState, now_ns: u64) f32 {
        if (!self.built_valid) return 0.0;
        return self.built_base - self.currentAt(now_ns);
    }

    pub fn setImmediate(self: *ScrollState, y: f32) void {
        const clamped = if (self.max_scroll > 0.0) std.math.clamp(y, 0.0, self.max_scroll) else @max(0.0, y);
        self.offset = clamped;
        self.target = clamped;
        self.glide_from = clamped;
        self.glide_active = false;
        self.built_valid = false;
    }

    pub fn invalidate(self: *ScrollState) void {
        self.built_valid = false;
    }

    pub fn containsPoint(self: *const ScrollState, x: f32, y: f32) bool {
        return self.viewport.w > 0 and self.viewport.h > 0 and
            x >= self.viewport.x and x <= self.viewport.x + self.viewport.w and
            y >= self.viewport.y and y <= self.viewport.y + self.viewport.h;
    }

    /// Applies wheel or touchpad scroll delta. Returns `.gpu_only` when the scroll stays
    /// inside the pre-built overscan window (0 CPU scene rebuild!), or `.rebuild` when
    /// the virtual window needs recentering.
    pub fn scrollBy(self: *ScrollState, delta_px: f32, lines: f32, wheel: bool, now_ns: u64) ScrollResult {
        if (self.max_scroll <= 0.5) return .none;
        const step: f32 = if (wheel and lines != 0.0)
            lines * std.math.clamp(self.viewport.h / 7.0, 76.0, 148.0)
        else
            delta_px;
        if (@abs(step) < 0.01) return .none;
        const before = self.settleAt(now_ns);
        const cur_goal = if (self.glide_active) self.target else before;
        const next_goal = std.math.clamp(cur_goal + step, 0.0, self.max_scroll);
        if (@abs(next_goal - cur_goal) < 0.05) return .none;
        if (wheel) {
            self.glide_from = before;
            self.target = next_goal;
            self.glide_start_ns = now_ns;
            self.glide_active = true;
            self.offset = before;
        } else {
            self.offset = next_goal;
            self.target = next_goal;
            self.glide_from = next_goal;
            self.glide_active = false;
        }
        const in_reach = self.built_valid and
            before >= self.built_min and before <= self.built_max and
            next_goal >= self.built_min and next_goal <= self.built_max;
        return if (in_reach) .gpu_only else .rebuild;
    }

    /// Computes initial grab offset when clicking inside the scrollbar track.
    pub fn beginScrollbarDrag(self: *ScrollState, pointer_y: f32, now_ns: u64) struct { grab: f32, res: ScrollResult } {
        const cur = self.settleAt(now_ns);
        const bm = barMetrics(self.viewport, self.content_h) orelse return .{ .grab = 0, .res = .none };
        const thumb = bm.thumbRect(self.viewport, cur);
        if (pointer_y >= thumb.y and pointer_y <= thumb.y + thumb.h) {
            return .{ .grab = pointer_y - thumb.y, .res = .none };
        }
        const grab = thumb.h * 0.5;
        return .{ .grab = grab, .res = self.dragScrollbarTo(pointer_y, grab, now_ns) };
    }

    pub fn dragScrollbarTo(self: *ScrollState, pointer_y: f32, grab_offset: f32, now_ns: u64) ScrollResult {
        const bm = barMetrics(self.viewport, self.content_h) orelse return .none;
        const before = self.settleAt(now_ns);
        const travel = @max(1.0, bm.track_h - bm.thumb_h);
        const frac = std.math.clamp((pointer_y - bm.track_y - grab_offset) / travel, 0.0, 1.0);
        const next_y = frac * bm.max_scroll;
        if (@abs(next_y - before) < 0.25) return .none;
        self.offset = next_y;
        self.target = next_y;
        self.glide_from = next_y;
        self.glide_active = false;
        const in_reach = self.built_valid and
            before >= self.built_min and before <= self.built_max and
            next_y >= self.built_min and next_y <= self.built_max;
        return if (in_reach) .gpu_only else .rebuild;
    }

    /// Prepares the overscanned virtual window for a CPU scene build.
    pub fn prepareBuild(self: *ScrollState, vp: zui.Rect, content_h: f32, now_ns: u64) WindowSpec {
        self.viewport = vp;
        self.content_h = content_h;
        self.max_scroll = @max(0.0, content_h - vp.h);
        self.offset = std.math.clamp(self.offset, 0.0, self.max_scroll);
        self.target = std.math.clamp(self.target, 0.0, self.max_scroll);
        self.glide_from = std.math.clamp(self.glide_from, 0.0, self.max_scroll);
        const cur = self.settleAt(now_ns);
        if (self.glide_active) {
            self.glide_from = cur;
            self.glide_start_ns = now_ns;
        }
        const base = if (self.glide_active) self.target else cur;
        const overscan = @max(240.0, @min(vp.h * 0.85, 720.0));
        const lo = @min(cur, base);
        const hi = @max(cur, base);
        self.built_base = base;
        self.overscan_px = overscan;
        self.built_min = @max(0.0, lo - overscan * 0.70);
        self.built_max = @min(self.max_scroll, hi + overscan * 0.70);
        self.built_valid = true;
        if (barMetrics(vp, content_h)) |bm| {
            self.bar_pace = bm.pace;
            self.bar_thumb_h = bm.thumb_h;
            self.bar_track_y = bm.track_y;
        } else {
            self.bar_pace = 0.0;
            self.bar_thumb_h = 0.0;
            self.bar_track_y = vp.y + 6.0;
        }
        return .{
            .base = base,
            .vis_from = @max(0.0, lo - overscan),
            .vis_to = @min(content_h, hi + vp.h + overscan),
            .overscan = overscan,
        };
    }

    /// Uploads GPU translation motion for both content and scrollbar thumb without rebuilding the scene.
    pub fn applyMotion(self: *const ScrollState, slot: ScrollSlot, scene: *zui.Scene, now_ns: u64) void {
        if (!self.built_valid or slot == .none) return;
        const cur = self.currentAt(now_ns);
        const from_dy = self.built_base - cur;
        const to_dy = self.built_base - self.target;
        const curve = if (self.glide_active) GLIDE_CURVE else LINEAR_CURVE;
        const dur: f32 = if (self.glide_active) GLIDE_DURATION_MS else 0.0;
        scene.animate(slot.contentTag(), .{
            .property = .translation,
            .from = .{ 0.0, from_dy },
            .to = .{ 0.0, to_dy },
            .duration_ms = dur,
            .curve = curve,
        }, now_ns) catch {};
        if (self.bar_pace > 0.0) {
            scene.animate(slot.barTag(), .{
                .property = .translation,
                .from = .{ 0.0, -from_dy * self.bar_pace },
                .to = .{ 0.0, -to_dy * self.bar_pace },
                .duration_ms = dur,
                .curve = curve,
            }, now_ns) catch {};
        }
    }

    /// Returns true once scroll settles far enough from `built_base` that thumbnails / hover should sync.
    pub fn needsSettleSync(self: *const ScrollState, now_ns: u64) bool {
        if (!self.built_valid or self.glide_active) return false;
        return @abs(self.currentAt(now_ns) - self.built_base) > 96.0;
    }
};

test "uniformRange returns constant visible count regardless of total items" {
    const r1 = uniformRange(1_000, 78.0, 1, 5_000.0, 5_800.0);
    const r2 = uniformRange(100_000, 78.0, 1, 5_000.0, 5_800.0);
    try std.testing.expectEqual(r1.first, r2.first);
    try std.testing.expectEqual(r1.end, r2.end);
    try std.testing.expect(r1.end - r1.first <= 12);

    const g = uniformRange(50, 408.0, 3, 400.0, 1_200.0);
    try std.testing.expectEqual(@as(usize, 0), g.first);
    try std.testing.expectEqual(@as(usize, 9), g.end);
}

test "ScrollState uses zero-rebuild GPU path inside overscan and rebuilds beyond reach" {
    var st: ScrollState = .{};
    const vp: zui.Rect = .{ .x = 0, .y = 100, .w = 800, .h = 600 };
    const spec = st.prepareBuild(vp, 5_000.0, 0);
    try std.testing.expectEqual(@as(f32, 0.0), spec.base);
    try std.testing.expect(st.built_max >= 300.0);

    // One wheel click stays inside overscan -> GPU-only fast path (0 scene rebuild)
    const r1 = st.scrollBy(0.0, 1.0, true, 1_000_000);
    try std.testing.expectEqual(ScrollResult.gpu_only, r1);
    try std.testing.expect(st.glide_active);
    try std.testing.expect(st.target > 70.0 and st.target < 150.0);

    // Mid-glide sample moves smoothly between 0 and target
    const mid = st.currentAt(41_000_000);
    try std.testing.expect(mid > st.target * 0.5 and mid < st.target * 0.75);

    // Large wheel burst past overscan -> requests virtual window rebuild
    const r2 = st.scrollBy(0.0, 8.0, true, 50_000_000);
    try std.testing.expectEqual(ScrollResult.rebuild, r2);

    // Seamless rebuild centers built_base at target while preserving visual drift
    const cur_before = st.currentAt(50_000_000);
    const spec2 = st.prepareBuild(vp, 5_000.0, 50_000_000);
    try std.testing.expectApproxEqAbs(st.target, spec2.base, 0.01);
    const visual_y = spec2.base - st.driftAt(50_000_000);
    try std.testing.expectApproxEqAbs(cur_before, visual_y, 0.5);
}

test "barMetrics and dragScrollbarTo map track coordinates accurately" {
    var st: ScrollState = .{};
    const vp: zui.Rect = .{ .x = 200, .y = 50, .w = 600, .h = 500 };
    _ = st.prepareBuild(vp, 2_500.0, 0);
    const bm = barMetrics(vp, 2_500.0).?;
    try std.testing.expect(bm.thumb_h >= 28.0);
    const res = st.dragScrollbarTo(bm.track_y + bm.track_h, bm.thumb_h, 10_000_000);
    try std.testing.expectEqual(ScrollResult.rebuild, res);
    try std.testing.expectApproxEqAbs(@as(f32, 2_000.0), st.offset, 1.0);
}
