// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const types = @import("../types.zig");
const tokens = @import("../tokens.zig");
const units = @import("../units.zig");
const features = @import("../features.zig");
const glass_mod = @import("../glass/glass.zig");
const icons = @import("../icons.zig");
const text_mod = @import("../text/text.zig");
const window = @import("../window/window.zig");
const paint = @import("paint.zig");
const pictures = @import("pictures");

const Allocator = std.mem.Allocator;
const Rect = units.Rect;
const Color = units.Color;
const Transition = types.Transition;
const Command = zui.Command;
pub const Radii = @Vector(4, f32);
const square: Radii = @splat(0);
const identity = [6]f32{ 1, 0, 0, 1, 0, 0 };
const kappa = 0.5522847498;
const depth_limit = 64;
const layer_limit = 8;
const icon_ops = 256;

const Push = struct { tag: zui.Tag = 0, group: zui.Group };
const Op = union(enum) { item: struct { tag: zui.Tag, value: zui.Item }, push: Push, pop };
const Level = struct {
    pending: zui.Group = .{},
    dirty: bool = false,
    pushed: u32 = 0,
    scale: @Vector(2, f32) = .{ 1, 1 },
    offset: @Vector(2, f32) = .{ 0, 0 },
    view: [4]f32 = .{ -1e9, -1e9, 1e9, 1e9 },
};
const Waiting = struct { key: []u8, sent: bool = false };

pub const Painter = struct {
    gpa: Allocator,
    canvas: *zui.Canvas,
    scene: *zui.Scene,
    arena: std.heap.ArenaAllocator,
    theme: tokens.Theme = tokens.dark_theme,
    tag: zui.Tag = 0,
    count: zui.Tag = 0,
    ease: ?zui.Ease = null,
    still: bool = false,
    access: glass_mod.Access = .{},
    look: tokens.Look = tokens.look.dark,
    scale: f32 = 1,
    zoom: f32 = 1,
    area: Rect = .{},
    shown: zui.Frame = .{ .drawn = false, .more = false, .instances = 0, .draws = 0 },
    levels: [depth_limit]Level = @splat(.{}),
    lost: u32 = 0,
    dirty: bool = false,
    backdrop: f32 = 1,
    blur_scale: f32 = 1,
    trace: bool,
    top: usize = 0,
    layers: [layer_limit]std.ArrayList(Op) = @splat(.empty),
    bounds: [layer_limit]Rect = @splat(.{}),
    rounds: [layer_limit]f32 = @splat(0),
    tones: [layer_limit][2]f32 = @splat(.{ 1, 1 }),
    depth: usize = 0,
    waiting: std.ArrayList(Waiting) = .empty,

    pub fn open(gpa: Allocator, trace: bool, win: *window.Window) paint.Error!*Painter {
        const surface = win.surface();
        const target: zui.Surface = .{ .display = surface.connection, .window = surface.window };
        const size = win.size();
        const canvas = try zui.Canvas.open(gpa, target, extent(size, 1));
        errdefer canvas.close();
        const p = try gpa.create(Painter);
        const sc = canvas.scene(0);
        const arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        p.* = .{ .gpa = gpa, .trace = trace, .canvas = canvas, .scene = sc, .arena = arena };
        p.resize(size);
        return p;
    }

    pub fn close(p: *Painter) void {
        for (p.waiting.items) |entry| p.gpa.free(entry.key);
        p.waiting.deinit(p.gpa);
        p.arena.deinit();
        p.canvas.close();
        p.gpa.destroy(p);
    }

    pub fn resize(p: *Painter, size: window.Size) void {
        p.scale = size.scale * p.zoom;
        p.canvas.resize(extent(size, p.zoom));
        const whole: @Vector(2, f32) = .{ @floatFromInt(size.width), @floatFromInt(size.height) };
        const room = whole / @as(@Vector(2, f32), @splat(p.zoom));
        p.area = .{ .w = room[0], .h = room[1] };
        p.canvas.damage(p.area);
    }

    pub fn begin(p: *Painter, damage: []const Rect) bool {
        _ = p.arena.reset(.{ .retain_with_limit = 256 * 1024 });
        p.top = 0;
        p.depth = 0;
        p.levels[0] = .{};
        p.lost = 0;
        p.dirty = false;
        for (damage) |rect| {
            p.dirty = p.dirty or (rect.w > 0 and rect.h > 0);
            p.canvas.damage(rect);
        }
        p.scene.begin();
        return true;
    }

    pub fn present(p: *Painter, motions: []const paint.Motion) bool {
        while (p.top > 0) p.restore();
        p.release();
        p.scene.end();
        var whole = !p.scene.failed;
        for (motions) |m| p.animate(m) catch {
            whole = false;
        };
        p.flip();
        return whole;
    }

    pub fn show(p: *Painter) void {
        p.dirty = false;
        p.flip();
    }

    fn flip(p: *Painter) void {
        var ground = p.theme.background;
        ground[3] *= p.backdrop;
        p.shown = p.canvas.frame(units.clock(.MONOTONIC), ground);
        if (p.trace and p.shown.drawn) p.tracePresent();
    }

    pub fn setAccess(p: *Painter, access: glass_mod.Access) void {
        p.access = access;
    }

    pub fn moving(p: *const Painter) bool {
        return p.shown.more;
    }

    pub fn animate(p: *Painter, m: paint.Motion) Allocator.Error!void {
        const value: zui.Motion = .{
            .property = switch (m.property) {
                inline else => |name| @field(zui.Property, @tagName(name)),
            },
            .to = m.to,
            .from = m.from,
            .delay_ms = m.delay_ms,
            .duration_ms = @floatCast(paint.spanOf(m.transition)),
            .curve = paint.curveOf(m.transition),
            .repeat = m.repeat,
            .alternate = m.alternate,
        };
        return p.scene.animate(m.tag, value, m.at_ns);
    }

    pub fn group(
        p: *Painter,
        tag: u32,
        clip_rect: ?Rect,
        clip_round: f32,
        pivot: [6]f32,
        exit: ?Transition,
    ) void {
        p.settle();
        p.save();
        const level = &p.levels[p.top];
        if (clip_rect) |rect| {
            p.put(.{ .push = .{ .group = .{ .clip = .{ .rect = rect, .radius = clip_round } } } });
        }
        const moved = pivot[4] != 0 or pivot[5] != 0;
        const quiet = p.still or p.access.reduce_motion;
        const fade: ?zui.Motion = if (quiet) null else if (exit) |given| .{
            .property = .opacity,
            .to = .{ 0, 0 },
            .duration_ms = @floatCast(paint.spanOf(given)),
            .curve = paint.curveOf(given),
        } else null;
        p.put(.{ .push = .{ .tag = tag, .group = .{ .transform = pivot, .exit = fade } } });
        const back: [6]f32 = .{ 1, 0, 0, 1, -pivot[4], -pivot[5] };
        if (moved) p.put(.{ .push = .{ .group = .{ .transform = back } } });
        level.pushed += 1 + @as(u32, @intFromBool(clip_rect != null)) + @intFromBool(moved);
    }

    pub fn gpuTime(p: *Painter) u64 {
        return p.canvas.gpuTime();
    }

    pub fn drawn(p: *const Painter) bool {
        return p.shown.drawn or !(p.dirty or p.shown.more);
    }

    pub fn counts(p: *const Painter) [2]u32 {
        return .{ p.shown.instances, p.shown.draws };
    }

    pub fn pending(p: *const Painter) bool {
        for (p.waiting.items) |entry| if (!entry.sent) return true;
        return false;
    }

    pub fn lateKeys(p: *Painter, out: [][]const u8) usize {
        var at = p.waiting.items.len;
        while (at > 0) {
            at -= 1;
            if (!p.waiting.items[at].sent) continue;
            p.gpa.free(p.waiting.items[at].key);
            _ = p.waiting.swapRemove(at);
        }
        var count: usize = 0;
        for (p.waiting.items) |*entry| {
            if (count == out.len) break;
            entry.sent = true;
            out[count] = entry.key;
            count += 1;
        }
        return count;
    }

    fn fail(p: *Painter) void {
        p.scene.failed = true;
    }

    fn put(p: *Painter, op: Op) void {
        const arena = p.arena.allocator();
        if (p.depth > 0) return p.layers[p.depth - 1].append(arena, op) catch p.fail();
        switch (op) {
            .item => |one| p.scene.item(one.tag, one.value),
            .push => |value| p.scene.push(value.tag, value.group),
            .pop => p.scene.pop(),
        }
    }

    fn settle(p: *Painter) void {
        for (p.levels[0 .. p.top + 1]) |*level| {
            if (!level.dirty) continue;
            p.put(.{ .push = .{ .group = level.pending } });
            level.pushed += 1;
            level.pending = .{};
            level.dirty = false;
        }
    }

    fn emit(p: *Painter, value: zui.Item) void {
        p.settle();
        const tag = if (p.ease == null) 0 else p.tag +% p.count;
        p.count +%= 1;
        p.put(.{ .item = .{ .tag = tag, .value = value } });
    }

    pub fn eased(p: *Painter, tag: zui.Tag, transition: ?types.Transition) void {
        const given = transition orelse {
            p.ease = null;
            return;
        };
        p.tag = tag;
        p.count = 0;
        const dur: f32 = @floatCast(paint.spanOf(given));
        const quiet = p.still or p.access.reduce_motion;
        p.ease = if (quiet) null else .{ .duration_ms = dur, .curve = paint.curveOf(given) };
    }

    fn release(p: *Painter) void {
        const level = &p.levels[p.top];
        level.pending = .{};
        level.dirty = false;
        while (level.pushed > 0) : (level.pushed -= 1) p.put(.pop);
    }

    pub fn save(p: *Painter) void {
        if (p.top + 1 >= p.levels.len) return;
        const from = p.levels[p.top];
        p.top += 1;
        p.levels[p.top] = .{ .scale = from.scale, .offset = from.offset, .view = from.view };
    }

    pub fn restore(p: *Painter) void {
        if (p.top == 0) return;
        p.release();
        p.top -= 1;
    }

    pub fn transform(p: *Painter, offset: [2]f32, scale: [2]f32) void {
        if (offset[0] == 0 and offset[1] == 0 and scale[0] == 1 and scale[1] == 1) return;
        const level = &p.levels[p.top];
        if (level.pending.clip != null or !std.mem.eql(f32, &level.pending.transform, &identity)) {
            p.settle();
        }
        level.pending.transform = .{ scale[0], 0, 0, scale[1], offset[0], offset[1] };
        level.dirty = true;
        if (!p.trace) return;
        level.offset += level.scale * @as(@Vector(2, f32), offset);
        level.scale *= @as(@Vector(2, f32), scale);
    }

    pub fn clip(p: *Painter, rect: Rect, radius: f32) void {
        const level = &p.levels[p.top];
        if (level.pending.clip != null) p.settle();
        level.pending.clip = .{ .rect = rect, .radius = radius };
        level.dirty = true;
        if (p.trace) level.view = seen(level.*, rect);
    }

    pub fn opacity(p: *Painter, alpha: f32) void {
        if (alpha >= 1) return;
        const level = &p.levels[p.top];
        level.pending.alpha *= std.math.clamp(alpha, 0, 1);
        level.dirty = true;
    }

    pub fn layerBegin(p: *Painter, rect: Rect, radius: f32, tone: [2]f32) void {
        if (p.depth == layer_limit) {
            p.lost += 1;
            return;
        }
        p.settle();
        p.save();
        p.bounds[p.depth] = rect;
        p.rounds[p.depth] = radius;
        p.tones[p.depth] = tone;
        p.layers[p.depth] = .empty;
        p.depth += 1;
    }

    pub fn layerEnd(p: *Painter, fade: [4]f32, blur: f32, backdrop_blur: f32) void {
        if (p.lost > 0) {
            p.lost -= 1;
            return;
        }
        if (p.depth == 0) return;
        p.restore();
        p.depth -= 1;
        const recorded = p.layers[p.depth].items;
        const edge: zui.Clip = .{ .rect = p.bounds[p.depth], .radius = p.rounds[p.depth] };
        const tone = p.tones[p.depth];
        const has_fade = @reduce(.Max, @as(@Vector(4, f32), fade)) > 0;
        const layered = blur > 0 or has_fade or backdrop_blur > 0;
        const layer: zui.Group = .{
            .clip = edge,
            .fade = if (has_fade) fade else null,
            .blur = blur,
            .backdrop_blur = backdrop_blur,
            .tone = tone,
        };
        const toned: zui.Group = .{ .tone = tone };
        p.put(.{ .push = .{ .group = if (layered) layer else toned } });
        for (recorded) |op| p.put(op);
        p.put(.pop);
    }

    fn box(p: *Painter, rect: Rect, radii: Radii, f: zui.Fill, edge: ?zui.Edge) void {
        const r = @max(radii, square);
        p.emit(.{ .box = .{ .rect = rect, .radii = r, .fill = f, .edge = edge, .ease = p.ease } });
    }

    pub fn fill(p: *Painter, rect: Rect, radii: Radii, color: Color) void {
        if (rect.w <= 0 or rect.h <= 0) return;
        p.box(rect, radii, .{ .color = color }, null);
    }

    pub fn outline(p: *Painter, rect: Rect, radii: Radii, color: Color, width: f32) void {
        if (width <= 0 or rect.w <= width or rect.h <= width) return;
        p.box(rect, radii, .{ .color = .{ 0, 0, 0, 0 } }, .{ .color = color, .width = width });
    }

    pub fn gradient(p: *Painter, rect: Rect, radii: Radii, value: types.Gradient) void {
        const list = switch (value) {
            inline else => |shape| shape.stops,
        };
        if (rect.w <= 0 or rect.h <= 0 or list.len == 0) return;
        const out = p.arena.allocator().alloc(zui.Stop, list.len) catch return p.fail();
        for (out, list) |*o, s| o.* = .{ .color = s.color, .position = s.position * 0.01 };
        const hundredth: @Vector(2, f32) = @splat(0.01);
        const shade: zui.Gradient = switch (value) {
            .linear => |line| .{ .linear = .{ .angle_degrees = line.angle_degrees, .stops = out } },
            .radial => |disc| .{ .radial = .{
                .center = @as(@Vector(2, f32), disc.center) * hundredth,
                .radius = @as(@Vector(2, f32), disc.radius) * hundredth,
                .stops = out,
            } },
        };
        p.box(rect, radii, .{ .gradient = shade }, null);
    }

    pub fn shadow(p: *Painter, rect: Rect, radii: Radii, given: types.Shadow) void {
        var layers: [2]?types.Shadow = .{ null, given };
        inline for (@typeInfo(tokens.Shadows).@"struct".field_names) |name| {
            const dark: ?types.Shadow = @field(tokens.shadow.dark, name);
            if (dark != null and std.meta.eql(dark.?, given)) {
                layers[1] = @as(?types.Shadow, @field(p.look.shadows, name)) orelse return;
                if (@hasField(tokens.Layers, name)) layers[0] = @field(p.look.under, name);
            }
        }
        const r = @max(radii, square);
        for (layers) |layer| if (layer) |v| {
            const s: zui.Shadow = .{
                .color = v.color,
                .offset = v.offset,
                .blur = v.blur,
                .spread = v.spread,
            };
            p.emit(.{ .shadow = .{ .rect = rect, .radii = r, .shadow = s, .ease = p.ease } });
        };
    }

    pub fn polyline(
        p: *Painter,
        points: []const [2]f32,
        rect: Rect,
        color: Color,
        width: f32,
    ) void {
        if (points.len < 2 or width <= 0) return;
        const out = p.arena.allocator().alloc(Command, points.len) catch return p.fail();
        for (out, points, 0..) |*step, point, at| {
            const to = [2]f32{ rect.x + point[0] * rect.w, rect.y + point[1] * rect.h };
            step.* = if (at == 0) .{ .move = to } else .{ .line = to };
        }
        const line: zui.Path = .{ .commands = out, .stroke = .{ .width = width, .color = color } };
        p.emit(.{ .path = line });
    }

    pub fn symbol(p: *Painter, value: types.Symbol, rect: Rect, color: Color) void {
        const size = @min(rect.w, rect.h) * value.scale;
        if (size <= 0 or value.ops.len == 0 or value.grid <= 0) return;
        const unit = size / value.grid;
        const left = rect.x + (rect.w - size) / 2;
        const upper = rect.y + (rect.h - size) / 2;
        p.settle();
        p.put(.{ .push = .{ .group = .{ .transform = .{ unit, 0, 0, unit, left, upper } } } });
        var list: std.ArrayList(Command) = .empty;
        const kind = value.id * 2 + @intFromBool(value.filled);
        var id: u64 = if (value.id != 0) kind * icon_ops + 1 else 0;
        var broken: u64 = 0;
        var width = value.stroke;
        for (value.ops) |entry| {
            const op, const n = entry;
            switch (op) {
                'w' => width = n[0],
                'f', 'p', 's', 'b' => {
                    if (broken == 0 or broken != id) {
                        p.flush(list.items, op, value.filled, color, id, width);
                    }
                    list = .empty;
                    if (id != 0) id += 1;
                    width = value.stroke;
                },
                else => command(p.arena.allocator(), &list, op, n) catch {
                    broken = if (id != 0) id else 1;
                    p.fail();
                },
            }
        }
        if (broken == 0 or broken != id) p.flush(list.items, 'p', value.filled, color, id, width);
        p.put(.pop);
    }

    fn flush(p: *Painter, cs: []const Command, op: u8, on: bool, col: Color, id: u64, w: f32) void {
        const stroked = op != 'f';
        const painted = op == 'f' or op == 'b' or (op == 'p' and on);
        if (cs.len == 0 or !(stroked or painted)) return;
        const line: zui.Stroke = .{ .width = w, .color = col, .join = .round, .cap = .round };
        const fill_c: ?zui.Fill = if (painted) .{ .color = col } else null;
        const st: ?zui.Stroke = if (stroked) line else null;
        p.emit(.{ .path = .{ .id = id, .commands = cs, .fill = fill_c, .stroke = st } });
    }

    pub fn glass(
        p: *Painter,
        rect: Rect,
        opt: *const glass_mod.Options,
        state: glass_mod.Interaction,
    ) void {
        if (comptime !features.active.glass) return;
        if (rect.w <= 0 or rect.h <= 0) return;
        const target = glass_mod.interactiveRect(rect, opt.*, state, p.access);
        const radii = glass_mod.interactiveRadii(opt.*, state, p.access);
        if (p.access.reduce_transparency) {
            const solid = glass_mod.fallbackSurface(p.access, p.theme.card, opt.tint);
            p.fill(target, radii, solid);
            return;
        }
        var resolved = glass_mod.toZuiGlass(opt.*, .{ target.w, target.h }, p.access, state);
        resolved.blur *= p.blur_scale;
        const arena = p.arena.allocator();
        if (resolved.panes.len > 0 and p.depth > 0) {
            resolved.panes = arena.dupe(zui.GlassPane, resolved.panes) catch return p.fail();
        }
        const ptr = arena.create(zui.Glass) catch return p.fail();
        ptr.* = resolved;
        p.settle();
        const clip_r = maxRadius(radii);
        p.put(.{ .push = .{ .group = .{
            .clip = .{ .rect = target, .radius = clip_r },
            .glass = ptr,
        } } });
        p.put(.pop);
    }

    pub fn progressiveBlur(
        p: *Painter,
        rect: Rect,
        opt: *const glass_mod.ProgressiveOptions,
    ) void {
        if (comptime !features.active.glass) return;
        if (rect.w <= 0 or rect.h <= 0) return;
        const radii: Radii = opt.corners orelse @splat(opt.radius);
        if (p.access.reduce_transparency) {
            if (opt.tint[3] > 0) {
                const solid = glass_mod.fallbackSurface(p.access, p.theme.card, opt.tint);
                p.fill(rect, radii, solid);
            }
            return;
        }
        var pb = glass_mod.toZuiProgressive(opt.*);
        pb.blur *= p.blur_scale;
        const ptr = p.arena.allocator().create(zui.ProgressiveBlur) catch return p.fail();
        ptr.* = pb;
        p.settle();
        p.put(.{ .push = .{ .group = .{
            .clip = .{ .rect = rect, .radius = maxRadius(radii) },
            .progressive_blur = ptr,
        } } });
        p.put(.pop);
    }

    pub fn themeWave(p: *Painter, rect: Rect, wave: *const zui.ThemeWave) void {
        if (comptime !features.active.glass) return;
        if (rect.w <= 0 or rect.h <= 0) return;
        const ptr = p.arena.allocator().create(zui.ThemeWave) catch return p.fail();
        ptr.* = wave.*;
        p.settle();
        p.put(.{ .push = .{ .group = .{
            .clip = .{ .rect = rect, .radius = maxRadius(wave.radii) },
            .theme_wave = ptr,
        } } });
        p.put(.pop);
    }

    pub fn layeredSymbol(p: *Painter, value: *const icons.LayeredSymbol, rect: Rect) void {
        if (rect.w <= 0 or rect.h <= 0 or value.layers.len == 0 or value.grid <= 0) return;
        const base_side = @min(rect.w, rect.h) * value.scale;
        if (base_side <= 0) return;
        const arena = p.arena.allocator();
        for (value.layers) |layer| {
            const alpha = layer.color[3] * std.math.clamp(layer.opacity, 0, 1);
            if (!(alpha > 0)) continue;
            const col: Color = .{ layer.color[0], layer.color[1], layer.color[2], alpha };
            const size = base_side * layer.scale;
            if (size <= 0) continue;
            const unit = size / value.grid;
            const left = rect.x + (rect.w - size) / 2 + layer.offset[0] * unit;
            const upper = rect.y + (rect.h - size) / 2 + layer.offset[1] * unit;
            if (layer.symbol) |raw_sym| {
                var sym = raw_sym;
                sym.scale = 1;
                if (layer.stroke_width > 0) sym.stroke = layer.stroke_width;
                if (layer.filled) sym.filled = true;
                p.symbol(sym, .{ .x = left, .y = upper, .w = size, .h = size }, col);
            }
            if (layer.commands.len > 0) {
                p.settle();
                p.put(.{ .push = .{ .group = .{
                    .transform = .{ unit, 0, 0, unit, left, upper },
                } } });
                const cmds = arena.dupe(Command, layer.commands) catch {
                    p.put(.pop);
                    p.fail();
                    return;
                };
                const fill_c: ?zui.Fill = if (layer.filled) .{ .color = col } else null;
                const stroke_c: ?zui.Stroke = if (layer.stroke_width > 0) .{
                    .width = layer.stroke_width,
                    .color = col,
                    .join = .round,
                    .cap = .round,
                } else null;
                if (fill_c != null or stroke_c != null) {
                    p.emit(.{ .path = .{
                        .commands = cmds,
                        .fill = fill_c,
                        .stroke = stroke_c,
                    } });
                }
                p.put(.pop);
            }
        }
    }

    pub fn paintEffects(
        p: *Painter,
        pt: *const types.Paint,
        rect: Rect,
        state: glass_mod.Interaction,
    ) void {
        if (comptime features.active.glass) {
            if (pt.glass) |gl| p.glass(rect, gl, state);
            if (pt.progressive_blur) |pb| p.progressiveBlur(rect, pb);
            if (pt.theme_wave) |tw| p.themeWave(rect, tw);
        }
        if (pt.layered_symbol) |ls| p.layeredSymbol(ls, rect);
    }

    pub fn textStyleForPaint(base: text_mod.Style, pt: ?*const types.Paint) text_mod.Style {
        var out = base;
        if (pt) |spec| {
            if (spec.font_weight) |w| out.weight = w;
            if (spec.font_families.len > 0) out.families = spec.font_families;
            if (spec.line_height) |lh| out.line_height = lh;
            if (spec.letter_spacing) |ls| out.letter_spacing = ls;
            out.alignment = spec.text_align;
            out.italic = spec.italic;
            out.features = spec.font_features;
        }
        return out;
    }

    pub fn measureText(
        _: *const Painter,
        texts: *text_mod.Text,
        bytes: []const u8,
        width: f32,
        base: text_mod.Style,
        pt: ?*const types.Paint,
    ) [2]f32 {
        const st = textStyleForPaint(base, pt);
        return texts.measure(bytes, width, &st);
    }

    pub fn drawText(
        _: *const Painter,
        texts: *text_mod.Text,
        bytes: []const u8,
        rect: Rect,
        base: text_mod.Style,
        pt: ?*const types.Paint,
    ) void {
        const st = textStyleForPaint(base, pt);
        texts.draw(bytes, rect, &st);
    }

    pub fn pictureLoad(p: *Painter, key: []const u8, source: paint.Source) Allocator.Error!void {
        const image = switch (source) {
            .file => |path| pictures.fromFile(p.gpa, path),
            .bytes => |bytes| pictures.fromBytes(bytes),
            .pixels => |raw| pictures.fromPixels(raw.rgba, raw.width, raw.height, raw.row),
        } orelse return;
        return p.pictureAdopt(key, image);
    }

    pub fn pictureLoadFullRes(
        p: *Painter,
        key: []const u8,
        source: paint.Source,
        opts: zui.SurfaceOptions,
    ) Allocator.Error!void {
        const image = switch (source) {
            .file => |path| pictures.fromFileFullRes(p.gpa, path),
            .bytes => |bytes| pictures.fromBytesFullRes(bytes),
            .pixels => |raw| pictures.fromPixelsFullRes(raw.rgba, raw.width, raw.height, raw.row),
        } orelse return;
        return p.pictureAdoptFullRes(key, image, opts);
    }

    pub fn pictureLoadForPaint(
        p: *Painter,
        key: []const u8,
        source: paint.Source,
        pt: ?*const types.Paint,
    ) Allocator.Error!void {
        if (pt) |spec| {
            if (spec.full_res_image) return p.pictureLoadFullRes(key, source, .{});
        }
        return p.pictureLoad(key, source);
    }

    pub fn pictureAdopt(p: *Painter, key: []const u8, image: pictures.Image) Allocator.Error!void {
        defer image.release();
        return p.canvas.atlas.picture(key, .{
            .format = .rgba8,
            .width = image.width,
            .height = image.height,
            .bytes = image.data,
        });
    }

    pub fn pictureAdoptFullRes(
        p: *Painter,
        key: []const u8,
        image: pictures.Image,
        opts: zui.SurfaceOptions,
    ) Allocator.Error!void {
        if (comptime !features.active.surfaces) return p.pictureAdopt(key, image);
        defer image.release();
        return p.canvas.pictureFullRes(key, .{
            .format = .rgba8,
            .width = image.width,
            .height = image.height,
            .bytes = image.data,
        }, opts);
    }

    pub fn pictureSize(p: *const Painter, key: []const u8) ?[2]u32 {
        return p.canvas.atlas.pictureSize(key);
    }

    pub fn picture(
        p: *Painter,
        key: []const u8,
        dest: Rect,
        fit: paint.Fit,
        radii: Radii,
        alpha: f32,
        flip_y: bool,
    ) bool {
        if (dest.w <= 0 or dest.h <= 0) return p.canvas.atlas.pictureSize(key) != null;
        const ready = p.canvas.pictureUse(key) != null;
        if (!ready and p.canvas.atlas.pictureSize(key) != null) p.late(key);
        if (p.trace) p.tracePicture(key, dest, ready);
        const arena = p.arena.allocator();
        var owned = key;
        if (p.depth > 0) owned = arena.dupe(u8, key) catch {
            p.fail();
            return ready;
        };
        p.emit(.{ .picture = .{
            .key = owned,
            .rect = dest,
            .fit = switch (fit) {
                inline else => |tag| @field(zui.Fit, @tagName(tag)),
            },
            .radii = @max(radii, square),
            .alpha = alpha,
            .flip_y = flip_y,
        } });
        return ready;
    }

    fn late(p: *Painter, key: []const u8) void {
        for (p.waiting.items) |*entry| if (std.mem.eql(u8, entry.key, key)) {
            entry.sent = false;
            return;
        };
        const owned = p.gpa.dupe(u8, key) catch return p.fail();
        p.waiting.append(p.gpa, .{ .key = owned }) catch {
            p.gpa.free(owned);
            p.fail();
        };
    }

    fn tracePicture(p: *const Painter, key: []const u8, dest: Rect, ready: bool) void {
        const level = p.levels[p.top];
        const shown = seen(level, dest);
        if (shown[2] <= shown[0] or shown[3] <= shown[1]) return;
        const unit = p.scale;
        const full = level.scale[0] * dest.w * level.scale[1] * dest.h * unit * unit;
        const size = .{ (shown[2] - shown[0]) * unit, (shown[3] - shown[1]) * unit, full };
        const origin = .{ shown[0] * unit, shown[1] * unit };
        const values = .{ std.hash.Wyhash.hash(0, key), @intFromBool(ready) } ++ origin;
        const format = "picture\t{x}\t{d}\t{d:.0},{d:.0},{d:.0},{d:.0}\t{d:.0}\n";
        std.debug.print(format, values ++ size);
    }

    fn tracePresent(p: *const Painter) void {
        std.debug.print("present\t{d}", .{units.clock(.MONOTONIC)});
        for (p.shown.rects) |rect| {
            std.debug.print("\t{d},{d},{d},{d}", .{ rect.x, rect.y, rect.w, rect.h });
        }
        std.debug.print("\n", .{});
    }

    pub fn pictureTrim(p: *Painter, limit_bytes: u64) void {
        p.canvas.pictureTrim(limit_bytes);
    }

    pub fn maskCreate(p: *Painter, width: u32, height: u32, colored: bool) ?u32 {
        std.debug.assert(width == zui.glyph_side and height == zui.glyph_side);
        return p.canvas.atlas.glyphPage(colored);
    }

    pub fn maskUpdate(
        p: *Painter,
        mask: u32,
        x: u32,
        y: u32,
        width: u32,
        height: u32,
        pixels: []const u8,
        row: u32,
    ) void {
        p.canvas.atlas.glyphUpdate(mask, x, y, width, height, pixels, row);
    }

    pub fn maskDelete(p: *Painter, mask: u32) void {
        p.canvas.atlas.glyphDrop(mask);
    }

    pub fn masks(p: *Painter, mask: u32, quads: []const paint.Quad, color: Color) void {
        const out = p.arena.allocator().dupe(zui.Quad, quads) catch return p.fail();
        p.emit(.{ .glyphs = .{ .page = mask, .quads = out, .color = color } });
    }
};

fn maxRadius(radii: [4]f32) f32 {
    return @max(@max(radii[0], radii[1]), @max(radii[2], radii[3]));
}

fn seen(level: Level, rect: Rect) [4]f32 {
    const s = level.scale;
    const o = level.offset;
    const l = o[0] + s[0] * rect.x;
    const u = o[1] + s[1] * rect.y;
    const box: @Vector(4, f32) = .{ l, u, l + s[0] * rect.w, u + s[1] * rect.h };
    const v: @Vector(4, f32) = level.view;
    const lo = @max(box, v);
    const hi = @min(box, v);
    return .{ lo[0], lo[1], hi[2], hi[3] };
}

fn extent(size: window.Size, zoom: f32) zui.Size {
    const pixels = size.pixels();
    return .{ .width = pixels.width, .height = pixels.height, .scale = pixels.scale * zoom };
}

fn command(gpa: Allocator, list: *std.ArrayList(Command), op: u8, n: [6]f32) !void {
    const at = [2]f32{ n[0], n[1] };
    switch (op) {
        'm' => try list.append(gpa, .{ .move = at }),
        'l' => try list.append(gpa, .{ .line = at }),
        'c' => try list.append(gpa, .{ .cubic = .{ at, .{ n[2], n[3] }, .{ n[4], n[5] } } }),
        'a' => try list.append(gpa, .{ .arc = .{
            .center = at,
            .radius = n[2],
            .from = n[3],
            .to = n[4],
            .clockwise = n[5] == 1,
        } }),
        'o' => try ellipse(gpa, list, at, .{ n[2], n[2] }),
        'e' => try ellipse(gpa, list, at, .{ n[2], n[3] }),
        'r' => try rounded(gpa, list, n),
        'z' => try list.append(gpa, .close),
        else => {},
    }
}

fn ellipse(gpa: Allocator, list: *std.ArrayList(Command), c: [2]f32, r: [2]f32) !void {
    const kx = r[0] * kappa;
    const ky = r[1] * kappa;
    const left = c[0] - r[0];
    const right = c[0] + r[0];
    const upper = c[1] - r[1];
    const lower = c[1] + r[1];
    try list.appendSlice(gpa, &.{
        .{ .move = .{ left, c[1] } },
        .{ .cubic = .{ .{ left, c[1] + ky }, .{ c[0] - kx, lower }, .{ c[0], lower } } },
        .{ .cubic = .{ .{ c[0] + kx, lower }, .{ right, c[1] + ky }, .{ right, c[1] } } },
        .{ .cubic = .{ .{ right, c[1] - ky }, .{ c[0] + kx, upper }, .{ c[0], upper } } },
        .{ .cubic = .{ .{ c[0] - kx, upper }, .{ left, c[1] - ky }, .{ left, c[1] } } },
        .close,
    });
}

fn rounded(gpa: Allocator, list: *std.ArrayList(Command), n: [6]f32) !void {
    const x, const y, const w, const h = .{ n[0], n[1], n[2], n[3] };
    const r = @min(n[4], w / 2, h / 2);
    const k = r * (1 - kappa);
    try list.appendSlice(gpa, &.{
        .{ .move = .{ x, y + r } },
        .{ .line = .{ x, y + h - r } },
        .{ .cubic = .{ .{ x, y + h - k }, .{ x + k, y + h }, .{ x + r, y + h } } },
        .{ .line = .{ x + w - r, y + h } },
        .{ .cubic = .{ .{ x + w - k, y + h }, .{ x + w, y + h - k }, .{ x + w, y + h - r } } },
        .{ .line = .{ x + w, y + r } },
        .{ .cubic = .{ .{ x + w, y + k }, .{ x + w - k, y }, .{ x + w - r, y } } },
        .{ .line = .{ x + r, y } },
        .{ .cubic = .{ .{ x + k, y }, .{ x, y + k }, .{ x, y + r } } },
        .close,
    });
}

test "painter glass respects reduce_transparency, progressiveBlur, themeWave, and layeredSymbol" {
    var painter: Painter = .{
        .gpa = std.testing.allocator,
        .canvas = undefined,
        .scene = undefined,
        .arena = .init(std.testing.allocator),
        .scale = 1,
        .trace = false,
        .depth = 1,
    };
    defer painter.arena.deinit();

    const rect: Rect = .{ .x = 10, .y = 20, .w = 200, .h = 80 };
    const gl_opt: glass_mod.Options = .{ .radius = 14, .tint = .{ 0.1, 0.2, 0.3, 0.4 } };
    const pb_opt: glass_mod.ProgressiveOptions = .{ .blur = 12, .radius = 8 };
    const tw_opt: zui.ThemeWave = .{ .center = .{ 100, 40 }, .radius = 60 };
    const cmds = [_]Command{ .{ .move = .{ 2, 2 } }, .{ .line = .{ 14, 14 } } };
    const layers = [_]icons.SymbolLayer{
        .{
            .symbol = icons.symbol(.check, 1, false),
            .color = .{ 0.2, 0.8, 0.4, 1 },
            .opacity = 0.8,
            .scale = 1,
        },
        .{
            .commands = &cmds,
            .color = .{ 1, 0.5, 0, 1 },
            .opacity = 0.5,
            .offset = .{ 1, -1 },
            .filled = false,
            .stroke_width = 2,
        },
    };
    const lsym: icons.LayeredSymbol = .{ .layers = &layers };
    const pt: types.Paint = .{
        .glass = &gl_opt,
        .progressive_blur = &pb_opt,
        .theme_wave = &tw_opt,
        .layered_symbol = &lsym,
        .italic = true,
        .font_features = &.{types.FontFeature.tnum},
    };

    painter.paintEffects(&pt, rect, .{});
    var saw_glass = false;
    var saw_pb = false;
    var saw_wave = false;
    var path_count: usize = 0;
    for (painter.layers[0].items) |op| switch (op) {
        .push => |v| {
            if (v.group.glass != null) saw_glass = true;
            if (v.group.progressive_blur != null) saw_pb = true;
            if (v.group.theme_wave != null) saw_wave = true;
        },
        .item => |one| if (one.value == .path) {
            path_count += 1;
        },
        .pop => {},
    };
    if (comptime features.active.glass) {
        try std.testing.expect(saw_glass and saw_pb and saw_wave);
    }
    try std.testing.expectEqual(@as(usize, 2), path_count);

    painter.layers[0].clearRetainingCapacity();
    painter.setAccess(.{ .reduce_transparency = true, .dark = true });
    painter.glass(rect, &gl_opt, .{});
    if (comptime features.active.glass) {
        var saw_box = false;
        var saw_glass_rt = false;
        for (painter.layers[0].items) |op| switch (op) {
            .push => |v| if (v.group.glass != null) {
                saw_glass_rt = true;
            },
            .item => |one| if (one.value == .box) {
                saw_box = true;
                try std.testing.expectEqual(@as(f32, 1), one.value.box.fill.color[3]);
            },
            .pop => {},
        };
        try std.testing.expect(saw_box and !saw_glass_rt);
    }

    const ts = Painter.textStyleForPaint(.{}, &pt);
    try std.testing.expect(ts.italic);
    try std.testing.expectEqual(@as(usize, 1), ts.features.len);
    try std.testing.expectEqualSlices(u8, "tnum", &ts.features[0].tag);
}
