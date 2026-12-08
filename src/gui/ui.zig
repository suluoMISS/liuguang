// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const zui_kit = @import("zui_kit");
const core = @import("core");
const theme = @import("theme.zig");
const text_mod = @import("text.zig");
const icons = @import("icons.zig");
const virtual = @import("virtual.zig");

pub const Hit = struct {
    id: u32,
    kind: []const u8,
    label: []const u8,
    rect: zui.Rect,
    clip: ?zui.Rect = null,
    scroll_slot: virtual.ScrollSlot = .none,
};

pub const Ui = struct {
    gpa: std.mem.Allocator,
    atlas: *zui.Atlas,
    canvas: *zui.Canvas,
    scene: *zui.Scene,
    text: *text_mod.TextEngine,
    pal: *const theme.Palette,
    hits: *std.ArrayList(Hit),
    hover_id: u32 = 0,
    width: f32 = 1440,
    height: f32 = 920,
    offset_y: f32 = 0,
    clip_stack: [8]zui.Rect = undefined,
    clip_depth: usize = 0,
    active_scroll_slot: virtual.ScrollSlot = .none,
    cull_active: bool = false,
    cull_min_y: f32 = -1e9,
    cull_max_y: f32 = 1e9,
    deferred_picture: bool = false,
    liquid_glass: bool = true,
    glass_pool: [24]zui.Glass = undefined,
    glass_used: usize = 0,
    glass_pane_pool: [4][zui.glass_mod.max_panes]zui.GlassPane = undefined,
    glass_pane_groups_used: usize = 0,
    blur_pool: [8]zui.ProgressiveBlur = undefined,
    blur_used: usize = 0,

    pub fn begin(self: *Ui) void {
        self.hits.clearRetainingCapacity();
        self.clip_depth = 0;
        self.offset_y = 0;
        self.active_scroll_slot = .none;
        self.cull_active = false;
        self.deferred_picture = false;
        self.glass_used = 0;
        self.glass_pane_groups_used = 0;
        self.blur_used = 0;
        self.scene.begin();
    }

    pub fn end(self: *Ui) void {
        self.scene.end();
    }

    /// Two-group GPU scroll rule (zui + Ryn): fixed outer clip group, tagged inner transform group.
    /// Items inside `[viewport.y + spec.vis_from, viewport.y + spec.vis_to]` are emitted once and
    /// shifted purely on the GPU via `ScrollState.applyMotion`.
    pub fn pushScroll(self: *Ui, slot: virtual.ScrollSlot, viewport: zui.Rect, radius: f32, spec: virtual.WindowSpec) void {
        self.scene.push(0, .{ .clip = .{ .rect = viewport, .radius = radius } });
        self.scene.push(slot.contentTag(), .{ .transform = .{ 1, 0, 0, 1, 0, -spec.base } });
        if (self.clip_depth < self.clip_stack.len) {
            const eff = if (self.clip_depth > 0) self.clip_stack[self.clip_depth - 1].overlap(viewport) else viewport;
            self.clip_stack[self.clip_depth] = eff;
            self.clip_depth += 1;
        }
        self.offset_y -= spec.base;
        self.active_scroll_slot = slot;
        self.cull_active = true;
        self.cull_min_y = viewport.y + spec.vis_from;
        self.cull_max_y = viewport.y + spec.vis_to;
    }

    pub fn popScroll(self: *Ui, base_scroll: f32) void {
        self.scene.pop();
        self.scene.pop();
        if (self.clip_depth > 0) self.clip_depth -= 1;
        self.offset_y += base_scroll;
        self.active_scroll_slot = .none;
        self.cull_active = false;
    }

    pub inline fn isVisibleY(self: *const Ui, y: f32, h: f32) bool {
        return !self.cull_active or (y + h >= self.cull_min_y and y <= self.cull_max_y);
    }

    /// Draws a sleek overlay scrollbar thumb inside its own tagged GPU motion group so it
    /// tracks smooth GPU scrolling in lockstep, and registers a draggable hit strip on the right edge.
    pub fn drawScrollbar(self: *Ui, slot: virtual.ScrollSlot, sc: *const virtual.ScrollState, active: bool) void {
        const bm = virtual.barMetrics(sc.viewport, sc.content_h) orelse return;
        const hit_id = slot.scrollbarHitId();
        const hov = active or self.isHovered(hit_id);
        const thumb = bm.thumbRect(sc.viewport, sc.built_base);
        self.scene.push(0, .{ .clip = .{ .rect = sc.viewport, .radius = 0 } });
        self.scene.push(slot.barTag(), .{ .transform = .{ 1, 0, 0, 1, 0, 0 } });
        const tw: f32 = if (hov) 6.0 else 4.0;
        const tx = sc.viewport.x + sc.viewport.w - tw - 3.0;
        self.scene.item(0, .{ .box = .{
            .rect = .{ .x = tx, .y = thumb.y, .w = tw, .h = thumb.h },
            .radii = @splat(tw * 0.5),
            .fill = .{ .color = if (hov) self.pal.accent(0.68) else theme.rgba(0xffffff, 0.24) },
            .edge = null,
        } });
        self.scene.pop();
        self.scene.pop();
        self.registerHit(hit_id, "scrollbar", "scrollbar", virtual.BarMetrics.grabRect(sc.viewport));
    }

    pub fn pushClip(self: *Ui, rect: zui.Rect, radius: f32) void {
        self.scene.push(0, .{ .clip = .{ .rect = rect, .radius = radius } });
        if (self.clip_depth < self.clip_stack.len) {
            const eff = if (self.clip_depth > 0) self.clip_stack[self.clip_depth - 1].overlap(rect) else rect;
            self.clip_stack[self.clip_depth] = eff;
            self.clip_depth += 1;
        }
    }

    pub fn popClip(self: *Ui) void {
        self.scene.pop();
        if (self.clip_depth > 0) self.clip_depth -= 1;
    }

    pub fn registerHit(self: *Ui, id: u32, kind: []const u8, name: []const u8, rect: zui.Rect) void {
        if (id == 0) return;
        if (!self.isVisibleY(rect.y, rect.h)) return;
        const win_rect: zui.Rect = .{ .x = rect.x, .y = rect.y + self.offset_y, .w = rect.w, .h = rect.h };
        if (self.active_scroll_slot != .none) {
            const clip = if (self.clip_depth > 0) self.clip_stack[self.clip_depth - 1] else null;
            self.hits.append(self.gpa, .{
                .id = id,
                .kind = kind,
                .label = name,
                .rect = win_rect,
                .clip = clip,
                .scroll_slot = self.active_scroll_slot,
            }) catch {};
            return;
        }
        const eff = if (self.clip_depth > 0) self.clip_stack[self.clip_depth - 1].overlap(win_rect) else win_rect;
        if (eff.w <= 0 or eff.h <= 0) return;
        self.hits.append(self.gpa, .{ .id = id, .kind = kind, .label = name, .rect = eff }) catch {};
    }

    pub fn isHovered(self: *const Ui, id: u32) bool {
        return id != 0 and self.hover_id == id;
    }

    pub fn box(self: *Ui, rect: zui.Rect, r: f32, fill: zui.Fill, edge: ?zui.Edge) void {
        if (!self.isVisibleY(rect.y, rect.h)) return;
        self.scene.item(0, .{ .box = .{ .rect = rect, .radii = @splat(r), .fill = fill, .edge = edge } });
    }

    /// Emits a Vulkan Liquid Glass backdrop refraction/blur group using zui-kit's glass optics.
    /// Emits a zui-kit Liquid Glass material panel (with opaque fallback when disabled), plus optional hairline edge.
    pub fn liquidGlass(self: *Ui, rect: zui.Rect, radius: f32, tint: zui.Color, clarity: f32, hover: f32, edge: ?zui.Color) void {
        if (rect.w <= 0 or rect.h <= 0) return;
        if (!self.isVisibleY(rect.y, rect.h)) return;
        if (!self.liquid_glass or self.glass_used >= self.glass_pool.len) {
            const fb = zui_kit.glass.fallbackSurface(.{ .dark = true }, tint, self.pal.accent(0.18));
            if (edge) |ec| {
                self.rectBorder(rect, radius, fb, ec, 1.0);
            } else {
                self.rectFill(rect, radius, fb);
            }
            return;
        }
        const idx = self.glass_used;
        self.glass_used += 1;
        self.glass_pool[idx] = zui_kit.glass.toZuiGlass(
            .{
                .style = .regular,
                .clarity = clarity,
                .tint = tint,
                .radius = radius,
                .interactive = hover > 0,
            },
            .{ rect.w, rect.h },
            .{ .dark = true },
            .{ .hover = hover },
        );
        self.scene.push(0, .{ .clip = .{ .rect = rect, .radius = radius }, .glass = &self.glass_pool[idx] });
        self.scene.pop();
        if (edge) |ec| {
            self.rectBorder(rect, radius, .{ 0, 0, 0, 0 }, ec, 1.0);
        }
    }

    /// Emits a merged multi-pane zui-kit Liquid Glass group across sibling pills/controls (or per-pane fallbacks when disabled).
    pub fn liquidGlassGroup(self: *Ui, panes: []const zui.GlassPane, tint: zui.Color, clarity: f32, merge: f32, hover: f32) void {
        if (panes.len == 0) return;
        if (!self.liquid_glass or panes.len > zui.glass_mod.max_panes or
            self.glass_used >= self.glass_pool.len or self.glass_pane_groups_used >= self.glass_pane_pool.len)
        {
            const fb = zui_kit.glass.fallbackSurface(.{ .dark = true }, tint, self.pal.accent(0.16));
            for (panes) |p| {
                self.rectBorder(p.rect, p.radii[0], fb, theme.rgba(0xffffff, 0.14), 1.0);
            }
            return;
        }
        var min_x: f32 = panes[0].rect.x;
        var min_y: f32 = panes[0].rect.y;
        var max_x: f32 = panes[0].rect.x + panes[0].rect.w;
        var max_y: f32 = panes[0].rect.y + panes[0].rect.h;
        for (panes[1..]) |p| {
            min_x = @min(min_x, p.rect.x);
            min_y = @min(min_y, p.rect.y);
            max_x = @max(max_x, p.rect.x + p.rect.w);
            max_y = @max(max_y, p.rect.y + p.rect.h);
        }
        const bounds: zui.Rect = .{ .x = min_x, .y = min_y, .w = @max(1.0, max_x - min_x), .h = @max(1.0, max_y - min_y) };
        if (!self.isVisibleY(bounds.y, bounds.h)) return;

        const gidx = self.glass_pane_groups_used;
        self.glass_pane_groups_used += 1;
        var grp: zui_kit.glass.Group = .{
            .merge = merge,
            .options = .{ .style = .regular, .clarity = clarity, .tint = tint, .interactive = hover > 0 },
        };
        for (panes, 0..) |p, pi| {
            self.glass_pane_pool[gidx][pi] = .{ .rect = p.rect, .radii = p.radii };
            _ = grp.add(p.rect, p.radii);
        }
        const idx = self.glass_used;
        self.glass_used += 1;
        self.glass_pool[idx] = grp.resolve(.{ bounds.w, bounds.h }, .{ .dark = true }, .{ .hover = hover });
        self.glass_pool[idx].panes = self.glass_pane_pool[gidx][0..panes.len];
        self.scene.push(0, .{ .clip = .{ .rect = bounds, .radius = 0 }, .glass = &self.glass_pool[idx] });
        self.scene.pop();
    }

    /// Emits a directional progressive blur + edge fade band (e.g. under a toolbar when scrolled).
    pub fn scrollEdgeBlur(self: *Ui, rect: zui.Rect, top_edge: bool, bg: zui.Color) void {
        if (!self.liquid_glass) return;
        if (rect.w <= 0 or rect.h <= 0) return;
        if (self.blur_used >= self.blur_pool.len) return;
        const idx = self.blur_used;
        self.blur_used += 1;
        const edge: zui_kit.glass.ScrollEdge = .{ .style = .hard, .background = bg, .dark = true };
        self.blur_pool[idx] = zui_kit.glass.toZuiProgressive(edge.toProgressive(top_edge));
        self.scene.push(0, .{ .clip = .{ .rect = rect, .radius = 0 }, .progressive_blur = &self.blur_pool[idx] });
        self.scene.pop();
    }

    pub fn rectFill(self: *Ui, rect: zui.Rect, r: f32, color: zui.Color) void {
        self.box(rect, r, .{ .color = color }, null);
    }

    pub fn rectBorder(self: *Ui, rect: zui.Rect, r: f32, color: zui.Color, border: zui.Color, bw: f32) void {
        self.box(rect, r, .{ .color = color }, .{ .color = border, .width = bw });
    }

    pub fn divider(self: *Ui, x: f32, y: f32, w: f32, h: f32, color: zui.Color) void {
        self.rectFill(.{ .x = x, .y = y, .w = w, .h = h }, 0, color);
    }

    pub fn label(
        self: *Ui,
        rect: zui.Rect,
        str: []const u8,
        size: f32,
        weight: text_mod.Weight,
        alignment: text_mod.Align,
        color: zui.Color,
    ) void {
        if (!self.isVisibleY(rect.y, rect.h)) return;
        self.text.draw(self.atlas, self.scene, rect, str, size, weight, alignment, color);
    }

    pub fn icon(self: *Ui, ic: icons.Icon, rect: zui.Rect, color: zui.Color) void {
        if (!self.isVisibleY(rect.y, rect.h)) return;
        icons.drawIcon(self.scene, ic, rect, color);
    }

    pub fn hasPicture(self: *const Ui, key: []const u8) bool {
        return self.atlas.pictureSize(key) != null;
    }

    pub fn picture(self: *Ui, key: []const u8, rect: zui.Rect, fit: zui.Fit, r: f32) bool {
        if (!self.isVisibleY(rect.y, rect.h)) return false;
        if (self.canvas.pictureUse(key) == null) {
            if (self.atlas.pictureSize(key) != null) self.deferred_picture = true;
            return false;
        }
        self.scene.item(0, .{ .picture = .{ .key = key, .rect = rect, .fit = fit, .radii = @splat(r) } });
        return true;
    }

    pub fn primaryButton(self: *Ui, id: u32, rect: zui.Rect, text_str: []const u8, r: f32) void {
        if (!self.isVisibleY(rect.y, rect.h)) return;
        const hov = self.isHovered(id);
        self.scene.item(0, .{ .shadow = .{
            .rect = rect,
            .radii = @splat(r),
            .shadow = .{ .color = self.pal.accentBg(if (hov) 0.44 else 0.30), .offset = .{ 0, 4 }, .blur = 14, .spread = 0 },
        } });
        const stops = [_]zui.Stop{
            .{ .color = self.pal.primaryTop(), .position = 0.0 },
            .{ .color = self.pal.primaryBot(), .position = 1.0 },
        };
        self.box(rect, r, .{ .gradient = .{ .linear = .{ .angle_degrees = 180, .stops = &stops } } }, .{
            .color = theme.rgba(0xffffff, if (hov) 0.28 else 0.18),
            .width = 1.0,
        });
        self.label(rect, text_str, 13.0, .bold, .center, theme.rgba(0xffffff, 1.0));
        self.registerHit(id, "primary_button", text_str, rect);
    }

    pub fn button(self: *Ui, id: u32, rect: zui.Rect, text_str: []const u8, r: f32, disabled: bool) void {
        if (!self.isVisibleY(rect.y, rect.h)) return;
        const hov = !disabled and self.isHovered(id);
        const fill = if (disabled) theme.rgba(0x161923, 0.55) else self.pal.btnFill(hov);
        const fg = if (disabled) theme.rgba(0x8891a8, 0.45) else theme.Palette.textPrimary();
        self.rectBorder(rect, r, fill, theme.Palette.btnBorder(), 1.0);
        self.label(rect, text_str, 13.0, .medium, .center, fg);
        if (!disabled) self.registerHit(id, "button", text_str, rect);
    }

    pub fn toggleSwitch(self: *Ui, id: u32, x: f32, y: f32, on: bool, name: []const u8) void {
        const rect: zui.Rect = .{ .x = x, .y = y, .w = 46, .h = 26 };
        if (!self.isVisibleY(rect.y, rect.h)) return;
        const bg = if (on) self.pal.switchOn() else theme.rgba(0xffffff, 0.15);
        self.rectFill(rect, 13.0, bg);
        const kx = if (on) x + 23.0 else x + 3.0;
        self.rectFill(.{ .x = kx, .y = y + 3.0, .w = 20.0, .h = 20.0 }, 10.0, theme.rgba(0xffffff, 1.0));
        self.registerHit(id, "switch", name, rect);
    }

    pub fn slider(self: *Ui, id: u32, rect: zui.Rect, t_raw: f32, name: []const u8) void {
        if (!self.isVisibleY(rect.y, rect.h)) return;
        const t = std.math.clamp(t_raw, 0.0, 1.0);
        const cy = rect.y + rect.h * 0.5;
        const track: zui.Rect = .{ .x = rect.x, .y = cy - 2.0, .w = rect.w, .h = 4.0 };
        self.rectFill(track, 2.0, theme.rgba(0xffffff, 0.12));
        const fill_w = @max(4.0, rect.w * t);
        self.rectFill(.{ .x = rect.x, .y = cy - 2.0, .w = fill_w, .h = 4.0 }, 2.0, self.pal.sliderFill());
        const kx = rect.x + (rect.w - 20.0) * t;
        self.rectFill(.{ .x = kx, .y = cy - 10.0, .w = 20.0, .h = 20.0 }, 10.0, theme.rgba(0xf4f6fb, 1.0));
        self.registerHit(id, "slider", name, rect);
    }

    pub fn dumpLayoutJson(self: *const Ui, path: []const u8) !void {
        var buf: std.Io.Writer.Allocating = .init(self.gpa);
        defer buf.deinit();
        const w = &buf.writer;
        try w.print("{{\"width\":{d:.0},\"height\":{d:.0},\"controls\":[\n", .{ self.width, self.height });
        var emitted: usize = 0;
        for (self.hits.items) |h| {
            const r = if (h.clip) |cl| cl.overlap(h.rect) else h.rect;
            if (r.w <= 0 or r.h <= 0) continue;
            if (emitted > 0) try w.writeAll(",\n");
            try w.print("  {{\"id\":{d},\"kind\":", .{h.id});
            try core.config.writeJsonStr(w, h.kind);
            try w.writeAll(",\"label\":");
            try core.config.writeJsonStr(w, h.label);
            try w.print(",\"x\":{d:.1},\"y\":{d:.1},\"w\":{d:.1},\"h\":{d:.1}}}", .{ r.x, r.y, r.w, r.h });
            emitted += 1;
        }
        try w.writeAll("\n]}\n");
        try core.pathguard.writeFileAtomic(self.gpa, path, buf.written());
    }
};
