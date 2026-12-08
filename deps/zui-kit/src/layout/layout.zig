// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
pub const hash = std.hash.Wyhash.hash;
const types = @import("../types.zig");
const features = @import("../features.zig");
const tokens = @import("../tokens.zig");
const units = @import("../units.zig");
const text = @import("../text/text.zig");
const controls = @import("controls.zig");
pub const grid = @import("grid.zig");
const list = @import("list.zig");
const motion = @import("motion.zig");
const paint = @import("../paint/paint.zig");

const Allocator = std.mem.Allocator;
const Rect = units.Rect;
const Node = types.Node;
const inf = std.math.inf(f32);

pub const Error = Allocator.Error;
pub const Rows = struct { first: u64, end: u64 };
pub const Box = struct {
    rect: Rect = .{},
    clip: Rect = .{},
    content: [2]f32 = .{ 0, 0 },
    scroll: [2]f32 = .{ 0, 0 },
    layer: i32 = 0,
    shown: bool = false,
    hidden: bool = false,
    away: bool = false,
    local: Rect = unbounded,
    round: f32 = 0,
    frame: u32 = types.none,
    own: u32 = types.none,
    unstuck: bool = false,
};
pub const Frame = struct {
    tag: u32,
    parent: u32,
    node: u32,
    clip: ?Rect = null,
    round: f32 = 0,
    pivot: [6]f32 = .{ 1, 0, 0, 1, 0, 0 },
    scroll: bool = false,
    motion: bool = false,
    exit: ?types.Transition = null,
};
pub const Arrange = struct {
    scene: u32,
    list: []const Node,
    area: Rect,
    now_ns: u64,
    placing: bool = true,
};
pub const Pointed = struct {
    scene: u32 = 0,
    key: u64 = 0,
    at: [2]f32 = .{ 0, 0 },
    shown: bool = false,
};
pub const unbounded: Rect = .{ .x = -1e9, .y = -1e9, .w = 2e9, .h = 2e9 };
pub const head_band: f32 = 33;

const plain: types.Paint = .{};
const popup_pad: f32 = 6;
const popup_gap: f32 = 6;
const submenu_gap: f32 = 2;
const popup_motion: types.Motion = .{ .enter = .{
    .scale = .{ 0.96, 0.96 },
    .transition = tokens.motion.pop,
    .opacity_duration_ms = tokens.motion.pop.cubic.duration_ms,
} };
const above_page: i32 = 2000;

pub const Entry = struct {
    seen: u32 = 0,
    scroll: [2]f32 = .{ 0, 0 },
    limit: [2]f32 = .{ 0, 0 },
    view: [2]f32 = .{ 0, 0 },
    glide: [2]motion.Track = .{ .{}, .{} },
    paused: bool = false,
    away: bool = false,
    locate: bool = false,
    follow: u64 = 0,
    resumed: u64 = 0,
    anchor: u64 = 0,
    generation: u64 = std.math.maxInt(u64),
    rows: ?Rows = null,
    base: [2]f32 = .{ 0, 0 },
    reach: [2][2]f32 = .{ .{ 0, 0 }, .{ 0, 0 } },
    pace: [2]f32 = .{ 0, 0 },
    tags: [2]u32 = .{ 0, 0 },
    drift: bool = false,
    motion: motion.State = .{},
    pitch: f32 = 0,
    room: f32 = 0,
    cols: u64 = 0,
    step: f32 = 0,
    axis: u1 = 1,
    target: ?[2]f32 = null,
    heights: list.HeightCache = .{},
};

const Scene = struct {
    map: std.HashMapUnmanaged(u64, Entry, units.Hashed, 80) = .empty,
    frames: std.ArrayList(Frame) = .empty,
    tick: u32 = 0,
    hover: u32 = types.none,
    focus: u32 = types.none,
};

const Flow = struct {
    frames: []Rect = &.{},
    extent: f32 = 0,
    right: f32 = 0,
    geo: list.Geometry = .{},
};
const Memo = struct {
    n: u8 = 0,
    keys: [4][2]f32 = undefined,
    sizes: [4][2]f32 = undefined,
    label: ?[2]f32 = null,
};
const FlowMemo = struct { n: u8 = 0, keys: [4][2]f32 = undefined, flows: [4]Flow = undefined };
const Pass = struct {
    shift: [2]f32 = .{ 0, 0 },
    space: [2]f32 = .{ 0, 0 },
    clip: Rect,
    local: Rect,
    round: f32 = 0,
    cull: Rect,
    layer: i32 = 0,
    frame: u32 = types.none,
    hidden: bool = false,
    unstuck: bool = false,
};

fn bounded(r: Rect) ?Rect {
    return if (r.w >= unbounded.w) null else r;
}

pub fn tagOf(scene: u32, id: []const u8, kind: u64) u32 {
    const value: u32 = @truncate(hash((@as(u64, scene) << 2) | kind, id));
    return @max(value, 1);
}

fn reach(r: Rect, e: *const Entry) Rect {
    if (r.w <= 0 or r.h <= 0) return r;
    const lo = [2]f32{ e.reach[0][0] - e.base[0], e.reach[1][0] - e.base[1] };
    const hi = [2]f32{ e.reach[0][1] - e.base[0], e.reach[1][1] - e.base[1] };
    const size = [2]f32{ r.w + hi[0] - lo[0], r.h + hi[1] - lo[1] };
    return .{ .x = r.x + lo[0], .y = r.y + lo[1], .w = size[0], .h = size[1] };
}

pub fn current(e: *Entry, now: f64) void {
    for (0..2) |ax| if (e.glide[ax].active) {
        const at = e.glide[ax].get(now).value;
        if (@abs(at - e.glide[ax].to) < 0.25) e.glide[ax].active = false;
        e.scroll[ax] = @floatCast(if (e.glide[ax].active) at else e.glide[ax].to);
    };
}

pub fn padEdges(s: *const types.Style) [4]f32 {
    return s.padding_edges orelse .{ s.padding[1], s.padding[0], s.padding[1], s.padding[0] };
}

pub fn absolute(s: *const types.Style) bool {
    const thumb = if (s.paint) |pt| pt.thumb else false;
    return s.position != null or s.inset != null or thumb;
}

pub fn shiftLine(frames: []Rect, spots: []const u32, by: f32) void {
    for (spots) |at| frames[at].x += by;
}

fn inGrid(all: []const Node, k: u32) bool {
    var p = all[k].parent;
    while (p != types.none) : (p = all[p].parent) {
        if (all[p].widget == .window_list) return all[p].widget.window_list.per_row > 0;
    }
    return false;
}

pub fn skipped(all: []const Node, k: u32) bool {
    const n = &all[k];
    const column = n.style.grow > 0 and n.parent != types.none and all[n.parent].style.row;
    const bare = n.widget == .text and n.label.len == 0 and n.style.min_height == 0;
    const popup = n.widget == .popup and (absolute(n.style) or n.style.width == null);
    return (bare and !column and !inGrid(all, k)) or popup;
}

pub fn orderBefore(all: []const Node, a: u32, b: u32) bool {
    return all[a].order >= 0 and all[a].order < all[b].order;
}

pub const Ctx = struct {
    l: *Layout,
    arena: Allocator,
    all: []const Node,
    boxes: []Box,
    sc: *Scene,
    area: Rect,
    now: f64,
    at_ns: u64,
    scene: u32,
    start: []u32,
    flat: []u32,
    dmemo: []Memo,
    fmemo: []FlowMemo,
    free: []u2,
    hover: u32,
    spare: Entry = .{},

    fn kids(c: *Ctx, i: u32) []const u32 {
        return c.flat[c.start[i]..c.start[i + 1]];
    }

    fn entry(c: *Ctx, i: u32) *Entry {
        const got = c.sc.map.getOrPut(c.l.gpa, hash(0, c.all[i].id)) catch return &c.spare;
        if (!got.found_existing) got.value_ptr.* = .{};
        got.value_ptr.seen = c.sc.tick;
        return got.value_ptr;
    }

    fn enter(c: *Ctx, f: Frame) u32 {
        c.sc.frames.append(c.l.gpa, f) catch return f.parent;
        return @intCast(c.sc.frames.items.len - 1);
    }

    fn sinkOf(c: *Ctx, n: *const Node) motion.Sink {
        const tags = [2]u32{ tagOf(c.scene, n.id, 0), tagOf(c.scene, n.id, 3) };
        return .{ .gpa = c.l.gpa, .list = &c.l.motions, .tags = tags, .at_ns = c.at_ns };
    }

    fn scrolled(c: *Ctx, i: u32, parent: u32, local: Rect, round: f32) u32 {
        const e = c.entry(i);
        for (0..2) |a| e.pace[a] = if (controls.barSpan(&c.all[i], &c.boxes[i], a)) |v| v[1] else 0;
        if (e.drift or !std.meta.eql(e.base, e.scroll)) {
            const glide = e.glide[0].active or e.glide[1].active;
            c.l.slide(e, e.scroll, e.base, glide, c.at_ns);
        }
        e.drift = false;
        return c.enter(.{
            .tag = e.tags[0],
            .parent = parent,
            .node = i,
            .clip = bounded(local),
            .round = round,
            .scroll = true,
        });
    }

    pub fn hovered(c: *Ctx, i: u32, ancestor: bool) bool {
        const h = c.hover;
        if (h == types.none or h == i) return h == i;
        const holder = switch (c.all[h].widget) {
            .window_list, .popup => true,
            else => false,
        };
        if (!ancestor or holder) return false;
        const up = c.all[i].parent;
        if (up != types.none and up != h and h > up and h < c.all[up].end) {
            return c.all[up].widget != .window_list and c.all[up].widget != .popup;
        }
        var at = up;
        while (at != types.none) : (at = c.all[at].parent) {
            if (at == h) return true;
            switch (c.all[at].widget) {
                .window_list, .popup => return false,
                else => {},
            }
        }
        return false;
    }

    fn dims(c: *Ctx, i: u32, aw: f32, ah: f32) [2]f32 {
        const m = &c.dmemo[i];
        const bh = if (c.free[i] != 0) 0 else ah;
        for (m.keys[0..@min(m.n, 4)], 0..) |k, j| if (k[0] == aw and k[1] == bh) return m.sizes[j];
        const r = c.measure(i, aw, ah);
        m.keys[m.n % 4] = .{ aw, bh };
        m.sizes[m.n % 4] = r;
        m.n +%= 1;
        return r;
    }

    fn want(c: *Ctx, i: u32) f32 {
        var w = c.dims(i, 0, 0)[0];
        if (c.all[i].style.width != null) return w;
        for (c.kids(i)) |kid| {
            if (c.all[kid].widget == .popup) continue;
            const left = if (c.all[kid].style.inset) |at| at[0] orelse 0 else 0;
            w = @max(w, c.want(kid) + left);
        }
        return w;
    }

    fn measure(c: *Ctx, i: u32, aw: f32, ah: f32) [2]f32 {
        const n = &c.all[i];
        const s = n.style;
        if (n.widget == .popup) return .{ s.width orelse 0, s.height orelse 0 };
        const pad = padEdges(s);
        const px = pad[1] + pad[3];
        const py = pad[0] + pad[2];
        const within = c.sc.focus >= i and c.sc.focus < n.end;
        const sw = if (within) s.focus_width orelse s.width else s.width;
        const stretch = s.full_width or s.width_percent != null;
        const fixed_w = sw != null or stretch;
        const sh = s.height orelse ((ah * (s.height_percent orelse 100)) / 100);
        if (fixed_w and (s.height != null or s.height_percent != null)) {
            var w = @max(0, sw orelse ((aw * (s.width_percent orelse 100)) / 100));
            w = @max(s.min_width, @min(w, s.max_width orelse w));
            return .{ w, @max(s.min_height, @min(sh, s.max_height orelse sh)) };
        }
        const ts = controls.textStyle(n);
        const vertical = s.writing_mode != .horizontal;
        const parent_row = n.parent != types.none and c.all[n.parent].style.row;
        const bound = s.width != null or stretch or (s.grow > 0 and parent_row);
        const sized = n.widget == .text and s.clip and !ts.wrap and !vertical and bound;
        const blank = n.widget == .text and n.label.len == 0 and inGrid(c.all, i);
        const str = if (blank) " " else n.label;
        const hidden = n.widget != .text and (n.style.paint orelse &plain).hide_label;
        const draw = str.len > 0 and !sized and !hidden;
        const zero: [2]f32 = .{ 0, 0 };
        const tm = if (draw) c.dmemo[i].label orelse c.l.texts.measure(str, inf, &ts) else zero;
        c.dmemo[i].label = tm;
        const button = n.widget == .button;
        const row = s.row or vertical;
        const lead = if ((s.paint orelse &plain).symbol != null) tokens.size.lead_room else 0;
        const chrome: ?f32 = switch (n.widget) {
            .text => 0,
            .button, .file_picker => tokens.size.button_chrome + if (draw) lead else 0,
            .choice => tokens.size.button_chrome + lead,
            .toggle => tokens.size.toggle_chrome,
            else => null,
        };
        var w = if (chrome) |extra| tm[0] + px + extra else aw;
        if (s.full_width) w = aw;
        if (s.width_percent) |p| w = aw * p / 100;
        if (sw) |v| w = v;
        const k = c.kids(i);
        const is_grid = comptime features.active.widgets_extra;
        if ((n.widget == .container or (n.widget == .surface and k.len > 0)) and !fixed_w) {
            if (is_grid and s.grid != null) {
                const fl = c.flow(i, @max(0, aw - px), @max(0, sh - py));
                w = @min(aw, fl.right + px);
            } else {
                var natural: f32 = 0;
                var count: f32 = 0;
                const cap = s.clip and s.grow == 0 and parent_row;
                for (k) |kid| {
                    if (absolute(c.all[kid].style) or skipped(c.all, kid)) continue;
                    const d = c.dims(kid, aw, ah);
                    const kn = &c.all[kid];
                    const fit = if (cap and kn.widget == .text)
                        c.l.texts.measure(kn.label, inf, &controls.textStyle(kn))[0]
                    else
                        inf;
                    natural = if (row)
                        natural + @min(d[0], fit)
                    else
                        @max(natural, @min(d[0], fit));
                    count += 1;
                }
                if (row and count > 1) natural += (count - 1) * s.gap;
                w = @min(aw, natural + px);
            }
        }
        w = @max(s.min_width, @min(w, s.max_width orelse w));
        const line = ts.size * tokens.font.line_height;
        var h = @max(tm[1] + py, line + py);
        if (button or n.widget == .text_input or n.widget == .range) h = @max(36, h);
        if (n.widget == .range and !(s.paint orelse &plain).hide_label) h += line;
        if (n.widget == .text_area) h = @max(h, controls.textAreaHeight(c.l.texts, n, w));
        if (n.widget == .image) h = w;
        if (n.widget == .custom) if (n.widget.custom.measure) |f| {
            const m = f(n.widget.custom.context, .{ w, sh });
            if (sw == null and !s.full_width and s.width_percent == null) w = m[0];
            h = m[1];
        };
        if (n.widget == .window_list) {
            const fl = c.flow(i, @max(0, w - px), ah);
            h = if (s.scroll_y) ah else fl.extent + py;
        }
        if (n.widget == .text and vertical) {
            h = sh;
            const m = c.l.texts.measure(n.label, @max(1, h - py), &ts);
            w = s.width orelse (m[0] + px);
            h = @max(h, m[1] + py);
        } else if (n.widget == .text and s.text_wrap) {
            h = c.l.texts.measure(n.label, @max(1, w - px), &ts)[1] + py;
        }
        const flowy = switch (n.widget) {
            .container, .window_surface, .surface, .gesture => true,
            else => false,
        };
        const fit_w = vertical and !s.scroll_x and s.width == null and s.width_percent == null;
        if (flowy and ((s.height == null and s.height_percent == null) or fit_w)) {
            const fl = c.flow(i, @max(0, w - px), @max(0, sh - py));
            h = fl.extent + py;
            if (fit_w) {
                w = px;
                for (fl.frames) |f| w = @max(w, f.x + f.w + pad[1]);
            }
        }
        if (s.height_percent) |p| h = ah * p / 100;
        if (s.height) |v| h = v;
        w = @max(s.min_width, @min(w, s.max_width orelse w));
        h = @max(s.min_height, @min(h, s.max_height orelse h));
        return .{ @max(0, w), @max(0, h) };
    }

    fn flow(c: *Ctx, i: u32, cw: f32, ch: f32) Flow {
        const m = &c.fmemo[i];
        const bh = if (c.free[i] == 2) 0 else ch;
        for (m.keys[0..@min(m.n, 4)], 0..) |k, j| if (k[0] == cw and k[1] == bh) return m.flows[j];
        const f = if (c.all[i].widget == .window_list)
            c.listFlow(i, cw, ch)
        else if (comptime features.active.widgets_extra)
            if (c.all[i].style.grid) |spec| c.gridFlow(i, spec, cw, ch) else c.stack(i, cw, ch)
        else
            c.stack(i, cw, ch);
        m.keys[m.n % 4] = .{ cw, bh };
        m.flows[m.n % 4] = f;
        m.n +%= 1;
        return f;
    }

    fn placeAbsolute(c: *Ctx, k: []const u32, frames: []Rect, cw: f32, ch: f32) void {
        for (k, 0..) |kid, at| {
            const ks = c.all[kid].style;
            if (!absolute(ks)) continue;
            var f = frames[at];
            if (ks.inset) |e| {
                if (e[0]) |v| f.x = v;
                if (e[1]) |v| f.y = v;
                if (e[2]) |v| {
                    const free_width = ks.width == null and ks.width_percent == null;
                    if (e[0] == null) f.x = cw - v - f.w;
                    if (e[0] != null and free_width) f.w = @max(0, cw - f.x - v);
                }
                if (e[3]) |v| {
                    const free_height = ks.height == null and ks.height_percent == null;
                    if (e[1] == null) f.y = ch - v - f.h;
                    if (e[1] != null and free_height) f.h = @max(0, ch - f.y - v);
                }
            }
            if (ks.position) |p| {
                f.x = p[0];
                f.y = p[1];
            }
            f.w = @max(ks.min_width, @min(f.w, ks.max_width orelse f.w));
            f.h = @max(ks.min_height, @min(f.h, ks.max_height orelse f.h));
            frames[at] = f;
        }
    }

    fn gridFlow(c: *Ctx, i: u32, spec: *const types.GridSpec, cw: f32, ch: f32) Flow {
        const s = c.all[i].style;
        const k = c.kids(i);
        const frames = c.arena.alloc(Rect, k.len) catch return .{};
        @memset(frames, .{});
        const flow_idx = c.arena.alloc(usize, k.len) catch return .{};
        const items = c.arena.alloc(grid.Item, k.len) catch return .{};
        var count: usize = 0;
        for (k, 0..) |kid, at| {
            const ks = c.all[kid].style;
            if (skipped(c.all, kid)) continue;
            const d = c.dims(kid, cw, ch);
            frames[at] = .{ .w = d[0], .h = d[1] };
            if (absolute(ks)) continue;
            flow_idx[count] = at;
            items[count] = .{
                .col_span = ks.grid_col_span,
                .row_span = ks.grid_row_span,
                .intrinsic = d,
            };
            count += 1;
        }
        var g = grid.placeAndColumns(c.arena, spec, items[0..count], cw) catch return .{};
        const heights = c.arena.alloc(f32, count) catch return .{};
        for (0..count) |m| {
            const kid = k[flow_idx[m]];
            const cell_w = grid.cellWidth(&g, spec, m);
            heights[m] = c.dims(kid, cell_w, ch)[1];
        }
        const bounded_h = s.height != null or s.height_percent != null or s.grow > 0;
        const avail_h = if (bounded_h) ch else 0;
        const placed = grid.finishRows(c.arena, &g, spec, heights, avail_h) catch return .{};
        for (0..count) |m| frames[flow_idx[m]] = placed[m];
        c.placeAbsolute(k, frames, cw, ch);
        return .{ .frames = frames, .extent = @max(0, g.height), .right = @max(0, g.width) };
    }

    fn listFlow(c: *Ctx, i: u32, cw: f32, ch: f32) Flow {
        const s = c.all[i].style;
        const wl = &c.all[i].widget.window_list;
        const k = c.kids(i);
        const frames = c.arena.alloc(Rect, k.len) catch return .{};
        const across = s.row and !s.wrap;
        const wrapped = s.wrap and !across;
        const fixed = wl.per_row > 0;
        const a: usize = if (across) 0 else 1;
        const tile_grid = s.wrap and s.gap == tokens.look.dark.grid[0];
        const gap: [2]f32 = if (tile_grid) c.l.grid else @splat(s.gap);
        const lone: list.Fit = .{ .gap = gap, .cross = 1, .room = cw, .wrap = true };
        var lane = cw;
        if (wrapped and fixed) lane = list.geometry(wl, lone).cell;
        const first = if (k.len > 0) c.dims(k[0], lane, ch) else [2]f32{ 0, 0 };
        const grow = k.len > 0 and c.all[k[0]].style.grow > 0;
        const e = c.entry(i);
        const room = if (across) ch else cw;
        if (@abs(e.room - room) > 64) {
            e.room = room;
            e.pitch = 0;
        }
        e.pitch = if (fixed) first[a] else @max(e.pitch, first[a]);
        const g = list.geometry(wl, .{
            .gap = gap,
            .main = e.pitch,
            .cross = first[1 - a],
            .room = room,
            .wrap = wrapped,
            .grow = grow,
        });
        var far: f32 = 0;
        const stacked = !s.wrap and !across;
        const variable = wl.variable_height and g.cols == 1 and stacked;
        if (variable) e.heights.reset(c.l.gpa, g.total, g.pitch, s.gap);
        const head: f32 = if (wl.columns.len > 0 and !across) head_band else 0;
        var run: ?f32 = null;
        var after: u64 = 0;
        const span = @min(if (across) cw else ch, 1e6);
        const near = e.rows orelse Rows{
            .first = 0,
            .end = if (variable) e.heights.visible(0, span)[1] else list.visible(g, 0, span)[1],
        };
        for (k, frames) |kid, *f| {
            const r = c.all[kid].row;
            const outside = r + 2 * g.cols < near.first or r >= near.end + 2 * g.cols;
            const d = if (wrapped or outside) first else c.dims(kid, cw, ch);
            if (variable and !outside) e.heights.setHeight(r, d[1]);
            const at = if (variable)
                e.heights.prefix(r)
            else if (stacked)
                run orelse list.start(g, r)
            else
                list.start(g, r);
            if (stacked and !variable) {
                run = at + d[1] + s.gap;
                after = r + 1;
            }
            if (across) {
                f.* = .{ .x = at, .y = 0, .w = d[0], .h = d[1] };
                far = @max(far, f.y + f.h);
            } else {
                const col: f32 = @floatFromInt(r % g.cols);
                const width = if (s.wrap) g.cell else d[0];
                f.* = .{ .x = col * (g.cell + gap[0]), .y = at + head, .w = width, .h = d[1] };
                far = @max(far, f.x + f.w);
            }
        }
        if (across) return .{ .frames = frames, .extent = far, .right = g.extent, .geo = g };
        if (variable) return .{
            .frames = frames,
            .extent = e.heights.totalExtent() + head,
            .right = far,
            .geo = g,
        };
        const drift = if (run) |end| end - list.start(g, after) else 0;
        const extent = @max(0, g.extent + drift) + head;
        return .{ .frames = frames, .extent = extent, .right = far, .geo = g };
    }

    fn stack(c: *Ctx, i: u32, cw: f32, ch: f32) Flow {
        const s = c.all[i].style;
        const k = c.kids(i);
        const block = c.arena.alloc(Rect, k.len + (k.len + 1) / 2) catch return .{};
        const frames = block[0..k.len];
        const tail: []u32 = @ptrCast(block[k.len..]);
        const spots = tail[0..k.len];
        const weights: []f32 = @ptrCast(tail[k.len .. 2 * k.len]);
        @memset(weights, 0);
        const vertical = s.writing_mode != .horizontal;
        const row = s.row or vertical;
        const wrap = row and s.wrap and !vertical;
        var pick: ?usize = null;
        if (s.fit and k.len > 0) {
            pick = k.len - 1;
            for (k, 0..) |kid, at| if (c.all[kid].style.min_height <= ch) {
                pick = at;
                break;
            };
        }
        var count: usize = 0;
        var fixed: f32 = 0;
        var growing: f32 = 0;
        for (k, 0..) |kid, at| {
            const ks = c.all[kid].style;
            frames[at] = .{};
            if ((pick != null and pick.? != at) or skipped(c.all, kid)) continue;
            var d = c.dims(kid, cw, ch);
            if (wrap and c.kids(kid).len > 0) d[0] = @min(d[0], cw);
            frames[at] = .{ .w = d[0], .h = d[1] };
            if (absolute(ks) or (!row and d[1] == 0 and ks.grow == 0)) continue;
            spots[count] = @intCast(at);
            count += 1;
            const free_width = ks.width == null and ks.width_percent == null;
            const fill = row and !vertical and !wrap and ks.full_width and free_width;
            if (ks.grow > 0 and (!wrap or ks.width != null)) {
                weights[at] = ks.grow;
            } else if (fill) weights[at] = 1;
            if (weights[at] > 0) {
                growing += weights[at];
                if (!row) fixed += ks.min_height else if (ks.width != null) fixed += d[0];
            } else fixed += if (row) d[0] else d[1];
        }
        const gaps = s.gap * @as(f32, @floatFromInt(count -| 1));
        const spill = wrap and fixed + gaps > cw;
        if (row and !spill and growing > 0) {
            var rem_space = @max(0, cw - fixed - gaps);
            var rem_grow = growing;
            const frozen = c.arena.alloc(bool, count) catch return .{};
            @memset(frozen, false);
            var done = false;
            while (!done and rem_grow > 0) {
                done = true;
                for (spots[0..count], 0..) |at, m| {
                    if (frozen[m] or weights[at] == 0) continue;
                    const ks = c.all[k[at]].style;
                    const base: f32 = if (ks.width != null) frames[at].w else 0;
                    const share = rem_space * weights[at] / rem_grow;
                    if (base + share < ks.min_width) {
                        frozen[m] = true;
                        frames[at].w = ks.min_width;
                        rem_grow -= weights[at];
                        rem_space = @max(0, rem_space - @max(0, ks.min_width - base));
                        done = false;
                    }
                }
            }
            for (spots[0..count], 0..) |at, m| {
                if (weights[at] == 0) continue;
                const ks = c.all[k[at]].style;
                if (!frozen[m]) {
                    const base: f32 = if (ks.width != null) frames[at].w else 0;
                    const share = if (rem_grow > 0) rem_space * weights[at] / rem_grow else 0;
                    frames[at].w = @max(ks.min_width, base + share);
                }
                frames[at].h = c.dims(k[at], frames[at].w, ch)[1];
            }
        } else if (row and spill and growing > 0) {
            for (spots[0..count]) |at| {
                if (weights[at] == 0) continue;
                const ks = c.all[k[at]].style;
                frames[at].w = @max(ks.min_width, cw);
                frames[at].h = c.dims(k[at], frames[at].w, ch)[1];
            }
        }
        if (s.row and !wrap and !s.scroll_x) {
            var total_w = gaps;
            for (spots[0..count]) |at| total_w += frames[at].w;
            var over = total_w - cw;
            if (over > 0.001) {
                for (spots[0..count]) |at| {
                    if (!(over > 0.001)) break;
                    const ks = c.all[k[at]].style;
                    const clipped = ks.clip and weights[at] == 0 and ks.width == null;
                    if (!clipped or !(ks.shrink > 0)) continue;
                    const room = @max(0, frames[at].w - ks.min_width);
                    const cut = std.math.clamp(over, 0, room);
                    frames[at].w -= cut;
                    over -= cut;
                }
                var iter: usize = 0;
                while (over > 0.001 and iter < count) : (iter += 1) {
                    var total_weight: f32 = 0;
                    for (spots[0..count]) |at| {
                        const ks = c.all[k[at]].style;
                        if (ks.shrink > 0 and frames[at].w > ks.min_width + 0.001) {
                            total_weight += ks.shrink * frames[at].w;
                        }
                    }
                    if (!(total_weight > 0)) break;
                    var reduced: f32 = 0;
                    for (spots[0..count]) |at| {
                        const ks = c.all[k[at]].style;
                        if (!(ks.shrink > 0) or frames[at].w <= ks.min_width + 0.001) continue;
                        const room = frames[at].w - ks.min_width;
                        const want_cut = over * (ks.shrink * frames[at].w) / total_weight;
                        const cut = @min(room, want_cut);
                        frames[at].w -= cut;
                        reduced += cut;
                    }
                    if (reduced <= 0.0001) break;
                    over -= reduced;
                }
            }
        }
        var x: f32 = 0;
        var y: f32 = 0;
        var line: f32 = 0;
        var extent: f32 = 0;
        var right: f32 = 0;
        var line_at: usize = 0;
        for (spots[0..count], 0..) |at, n| {
            const kid = k[at];
            const ks = c.all[kid].style;
            const w = frames[at].w;
            var h = frames[at].h;
            if (!row and growing > 0 and weights[at] > 0) {
                const rest = @max(0, ch - fixed - gaps);
                const share = rest * weights[at] / growing;
                const cap = ks.max_height orelse inf;
                h = @max(ks.min_height, @min(ks.min_height + share, cap));
            }
            if (wrap and c.kids(kid).len > 0 and w != c.dims(kid, cw, ch)[0]) {
                const kpad = padEdges(ks);
                const inner = c.flow(kid, @max(0, w - kpad[1] - kpad[3]), 0);
                h = @max(ks.min_height, inner.extent + kpad[0] + kpad[2]);
            }
            if (spill and x > 0 and x + w > cw) {
                if (s.center) shiftLine(frames, spots[line_at..n], (cw - x + s.gap) / 2);
                y += line + s.gap;
                x = 0;
                line = 0;
                line_at = n;
            }
            const column_x = if (s.center) (cw - w) / 2 else 0;
            frames[at] = .{ .x = if (row) x else column_x, .y = y, .w = w, .h = h };
            right = @max(right, frames[at].x + w);
            if (row) {
                line = @max(line, h);
                x += w + s.gap;
                extent = y + line;
            } else {
                extent = y + h;
                y += h + s.gap;
            }
        }
        if (row and s.center) {
            shiftLine(frames, spots[line_at..count], @max(0, (cw - x + s.gap) / 2));
            if (!wrap) for (spots[0..count]) |at| {
                frames[at].y = @max(0, (ch - frames[at].h) / 2);
            };
        }
        if (!row and s.center) {
            const lift = @max(0, (ch - extent) / 2);
            for (spots[0..count]) |at| frames[at].y += lift;
        }
        c.placeAbsolute(k, frames, cw, ch);
        if (vertical and s.writing_mode == .vertical_rl) {
            for (spots[0..count]) |at| frames[at].x = right - frames[at].x - frames[at].w;
        }
        return .{ .frames = frames, .extent = @max(0, extent), .right = right };
    }

    fn locateIn(c: *Ctx, i: u32, fl: Flow, tid: ?[]const u8) ?Rect {
        const n = &c.all[i];
        const s = n.style;
        const k = c.kids(i);
        if (tid) |wanted| for (k, fl.frames) |kid, fr| {
            if (std.mem.eql(u8, c.all[kid].id, wanted)) return fr;
        };
        if (n.widget == .window_list) if (n.widget.window_list.anchor) |an| {
            const cols = n.widget.window_list.columns.len;
            const across = s.row and !s.wrap;
            const head: f32 = if (cols > 0 and !across) head_band else 0;
            const at = list.start(fl.geo, an.index);
            const len = @max(0, fl.geo.pitch - s.gap);
            return if (across) .{ .x = at, .w = len } else .{ .y = at + head, .h = len };
        };
        for (k, fl.frames) |kid, fr| {
            const kn = &c.all[kid];
            const ks = kn.style;
            if (ks.scroll_follow != null or ks.scroll_x or ks.scroll_y) continue;
            const found = for (c.all[kid..kn.end]) |*d| {
                const anchored = d.widget == .window_list and d.widget.window_list.anchor != null;
                if (anchored or (tid != null and std.mem.eql(u8, d.id, tid.?))) break true;
            } else false;
            if (!found) continue;
            const kpad = padEdges(ks);
            const kw = @max(0, fr.w - kpad[1] - kpad[3]);
            const kh = @max(0, fr.h - kpad[0] - kpad[2]);
            const sub = c.flow(kid, kw, kh);
            if (c.locateIn(kid, sub, tid)) |in| {
                return .{
                    .x = fr.x + kpad[3] + in.x,
                    .y = fr.y + kpad[0] + in.y,
                    .w = in.w,
                    .h = in.h,
                };
            }
        }
        return null;
    }

    fn scrollOf(c: *Ctx, i: u32, fl: Flow, cw: f32, ch: f32) [2]f32 {
        const n = &c.all[i];
        const s = n.style;
        const now = c.now;
        const a: usize = if (s.scroll_x and !s.scroll_y) 0 else 1;
        const limit = [2]f32{
            if (s.scroll_x) @max(0, fl.right - cw) else 0,
            if (s.scroll_y or n.widget == .popup) @max(0, fl.extent - ch) else 0,
        };
        var goal: ?f32 = null;
        const e = c.entry(i);
        const kept = if (e.away and e.limit[a] == limit[a]) e.target else null;
        e.limit = limit;
        e.view = .{ cw, ch };
        if (n.widget == .window_list) {
            const wl = &n.widget.window_list;
            if (e.generation != wl.generation) {
                e.generation = wl.generation;
                e.scroll = .{ 0, 0 };
                for (&e.glide) |*g| g.active = false;
            }
            if (wl.per_row > 0) {
                if (e.rows) |r| if (e.cols != fl.geo.cols or @abs(e.step - fl.geo.pitch) > 0.5) {
                    e.scroll[a] = list.start(fl.geo, r.first);
                    for (&e.glide) |*g| g.active = false;
                };
                e.cols = fl.geo.cols;
                e.step = fl.geo.pitch;
            }
            if (wl.anchor) |an| if (an.request != e.anchor) {
                e.anchor = an.request;
                e.scroll[a] = list.start(fl.geo, an.index) + an.offset;
                for (&e.glide) |*g| g.active = false;
            };
        }
        var span: ?[2]f32 = null;
        const size = if (a == 0) cw else ch;
        if (s.scroll_follow) |f| {
            const at = c.locateIn(i, fl, f.target);
            span = if (at) |fr| (if (a == 0) .{ fr.x, fr.w } else .{ fr.y, fr.h }) else kept;
            const h = if (f.target) |tid| hash(0, tid) else 0;
            const fresh = (h != 0 and h != e.follow) or (!e.paused and e.follow == 0);
            if (span) |sp| if (e.locate or (f.enabled and (fresh or f.@"resume" != e.resumed))) {
                e.locate = false;
                e.resumed = f.@"resume";
                e.paused = false;
                if (h != 0) e.follow = h;
                goal = sp[0] - (size - sp[1]) * f.@"align";
            };
        }
        current(e, now);
        for (0..2) |ax| e.scroll[ax] = std.math.clamp(e.scroll[ax], 0, limit[ax]);
        if (goal) |g| {
            const to = std.math.clamp(g, 0, limit[a]);
            if (c.l.reduced) {
                e.scroll[a] = to;
            } else {
                if (!e.glide[a].active) e.glide[a].to = e.scroll[a];
                e.glide[a].go(now, motion.glide, to, true);
            }
        }
        e.tags = .{ tagOf(c.scene, n.id, 1), tagOf(c.scene, n.id, 2) };
        var pinned = false;
        for (c.kids(i)) |kid| pinned = pinned or c.all[kid].style.sticky != null;
        for (0..2) |ax| {
            const to: f32 = if (e.glide[ax].active) @floatCast(e.glide[ax].to) else e.scroll[ax];
            e.base[ax] = if (pinned) e.scroll[ax] else std.math.clamp(to, 0, limit[ax]);
            const zero_pad = pinned or !e.paused or limit[ax] <= 0;
            const pad: f32 = if (zero_pad) 0 else e.view[ax] + 1;
            const lo = @min(e.scroll[ax], e.base[ax]) - pad;
            const hi = @max(e.scroll[ax], e.base[ax]) + pad;
            e.reach[ax] = .{ @max(0, lo), @min(limit[ax], hi) };
        }
        if (pinned and (e.glide[0].active or e.glide[1].active)) c.l.busy = true;
        e.away = false;
        e.target = span;
        if (span) |sp| {
            e.axis = @intCast(a);
            if (goal == null and (e.paused or !e.glide[a].active)) {
                const pos: f32 = if (e.glide[a].active) @floatCast(e.glide[a].to) else e.scroll[a];
                e.away = sp[0] - pos + sp[1] <= 0 or sp[0] - pos >= size;
            }
        }
        return e.base;
    }

    fn placeKids(c: *Ctx, i: u32, fl: Flow, org: [2]f32, scr: [2]f32, ch: f32, pass: Pass) void {
        const k = c.kids(i);
        const shown = if (c.all[i].widget == .window_list) c.entry(i).rows else null;
        var lift: f32 = 0;
        if (shown) |rows| if (k.len != 0) {
            const first = c.all[k[0]].row;
            const last = c.all[k[k.len - 1]].row;
            if (last < rows.first or first >= rows.end) {
                const middle = (rows.first + rows.end) / 2 -| (last - first) / 2;
                lift = list.start(fl.geo, middle) - list.start(fl.geo, first);
            }
        };
        var band_scroll: f32 = 0;
        for (k, fl.frames) |kid, f| {
            const row = c.all[kid].row;
            if (shown) |rows| {
                const outside = row + fl.geo.cols < rows.first or row >= rows.end + fl.geo.cols;
                if (row >= fl.geo.total or (lift == 0 and outside)) continue;
            }
            const in_band = absolute(c.all[kid].style) and f.y + f.h <= head_band;
            var y = f.y + lift - scr[1] - if (in_band) band_scroll else 0;
            var held = pass;
            if (c.all[kid].style.sticky) |st| {
                var at = if (c.all[i].style.scroll_y) c.all[i].end else i + 1;
                const inner = while (at < c.all[i].end) : (at += 1) {
                    const d = &c.all[at];
                    if (!d.style.scroll_y and d.widget != .window_list) continue;
                    const e = c.sc.map.getPtr(hash(0, d.id)) orelse continue;
                    if (e.seen +% 1 == c.sc.tick) break e.scroll[1];
                } else 0;
                if (st.reveal_after) |tid| for (k, fl.frames) |sib, sf| {
                    const seen = sf.y + sf.h - scr[1] - inner > 0;
                    if (std.mem.eql(u8, c.all[sib].id, tid)) held.unstuck = seen;
                };
                y = @min(@max(y, st.top), @max(y, ch - scr[1] - f.h));
            }
            const x = org[0] + f.x - scr[0];
            c.place(kid, .{ .x = x, .y = org[1] + y, .w = f.w, .h = f.h }, held);
            const table = c.all[kid].widget == .window_list and !c.all[kid].style.row;
            const headed = table and c.all[kid].widget.window_list.columns.len > 0;
            if (headed) band_scroll = c.boxes[kid].scroll[1];
        }
    }

    fn placePopup(c: *Ctx, i: u32, at: Rect, layer: i32) void {
        const n = &c.all[i];
        const pointed = c.l.pointed;
        const opener = if (n.parent == types.none) "" else c.all[n.parent].id;
        const at_pointer = pointed.scene == c.scene and pointed.key == hash(0, opener);
        const shut = !n.widget.popup.open;
        if (at_pointer and shut and pointed.shown) c.l.pointed = .{};
        if (at_pointer and !shut) c.l.pointed.shown = true;
        if (shut) return;
        var outer = n.parent;
        while (outer != types.none and c.all[outer].widget != .popup) outer = c.all[outer].parent;
        const beside = outer != types.none and !at_pointer;
        const on_row = beside and c.hover >= n.parent and c.hover < c.all[n.parent].end;
        const idle = c.hover == types.none or c.hover == outer;
        const kept = idle and c.sc.map.contains(hash(0, n.id));
        if (beside and !on_row and !kept) return;
        const tied = beside or (absolute(n.style) and n.parent != types.none);
        const host = if (tied) c.boxes[n.parent].rect else at;
        const level = if (beside) host else at;
        var anchor: Rect = .{ .x = host.x, .y = level.y, .w = host.w, .h = level.h };
        if (anchor.h <= 0) anchor.h = n.style.height orelse 0;
        if (at_pointer) anchor = .{ .x = pointed.at[0], .y = pointed.at[1] };
        const lim = if (c.l.screen.w > 0) c.l.screen else c.area;
        const k = c.kids(i);
        const pads = 2 * popup_pad;
        const declared = if (absolute(n.style)) n.style.width else null;
        const least = declared orelse tokens.size.menu;
        var w = @min(lim.w, if (beside) least else @max(least, at.w));
        for (k) |kid| {
            const wide = @max(c.dims(kid, w - pads, lim.h - pads)[0], c.want(kid));
            w = @min(lim.w, @max(w, wide + pads));
        }
        const frames = c.arena.alloc(Rect, k.len) catch return;
        var extent: f32 = pads;
        for (k, frames) |kid, *f| {
            const ch = c.dims(kid, w - pads, lim.h - pads)[1];
            f.* = .{ .x = popup_pad, .y = extent - popup_pad, .w = w - pads, .h = ch };
            extent += ch;
        }
        var h = @min(lim.h, extent);
        const below = @max(0, lim.h - anchor.y - anchor.h);
        const room = @max(below, anchor.y - 8);
        if (!beside and anchor.w > 1 and anchor.h > 1 and room > 0) h = @min(h, room);
        const edge = @min(8, @max(0, (lim.w - w) / 2));
        const rise = @min(8, @max(0, (lim.h - h) / 2));
        const up = !beside and h > below and anchor.y >= h;
        const centered = anchor.x + (anchor.w - w) / 2;
        const flipped = @min(lim.w - edge, anchor.x + anchor.w) - w;
        const fits = anchor.x + w <= lim.w - edge;
        const pinned = if (n.style.inset) |e| e[0] == null and e[2] != null else false;
        const hang = if ((fits and !pinned) or at_pointer) anchor.x else flipped;
        const aside = anchor.x + anchor.w + submenu_gap;
        const turned = aside + w > lim.w - edge;
        const side = if (turned) anchor.x - submenu_gap - w else aside;
        const start = if (beside) side else if (up and anchor.w > 1 and !pinned) centered else hang;
        const x = @max(edge, @min(lim.w - edge - w, start));
        const gap: f32 = if (at_pointer) 0 else popup_gap;
        const lead = if (beside) anchor.y - popup_pad else anchor.y + anchor.h;
        const low = @max(rise, @min(lim.h - h - rise, lead));
        const y = if (up) @max(rise, anchor.y - h - gap) else low;
        const panel = Rect{ .x = x, .y = y, .w = w, .h = h };
        const fl: Flow = .{ .frames = frames, .extent = extent, .right = w };
        const scroll = c.scrollOf(i, fl, w, h);
        const top = layer + 100000;
        const e = c.entry(i);
        const sink = c.sinkOf(n);
        const still: motion.Moment = .{ .now = c.now, .reduced = c.l.reduced };
        const pose = e.motion.step(&popup_motion, n.style, panel, still);
        const goal = e.motion.view(&popup_motion, n.style, motion.far_ms, c.l.reduced);
        if (e.motion.send(&popup_motion, .{ pose, goal }, sink)) c.l.busy = true;
        const from_left = beside and !turned;
        const across = if (up) x + w / 2 else if (from_left) x else x + w;
        const anchored = [6]f32{ 1, 0, 0, 1, across, if (up) y + h else y };
        const pivot = if (at_pointer) [6]f32{ 1, 0, 0, 1, x, y } else anchored;
        const p = tokens.motion.pop;
        const fade = c.enter(.{ .tag = sink.tags[0], .parent = types.none, .node = i, .exit = p });
        const own = c.enter(.{ .tag = sink.tags[1], .parent = fade, .node = i, .pivot = pivot });
        c.boxes[i] = .{
            .rect = panel,
            .clip = lim,
            .local = lim,
            .content = .{ w, extent },
            .scroll = scroll,
            .layer = top,
            .frame = own,
            .own = own,
            .shown = true,
        };
        const inner: Pass = .{
            .clip = panel,
            .local = unbounded,
            .cull = reach(panel, e),
            .layer = top,
            .frame = c.scrolled(i, own, panel, 0),
        };
        c.placeKids(i, fl, .{ x, y }, scroll, extent - popup_pad, inner);
    }

    fn place(c: *Ctx, i: u32, target: Rect, pass: Pass) void {
        const n = &c.all[i];
        const s = n.style;
        const pt = s.paint orelse &plain;
        const tip: i32 = if (pt.tooltip or s.sticky != null) above_page else 0;
        if (n.widget == .popup) return c.placePopup(i, target, pass.layer + pt.z_index + tip);
        var layer = pass.layer + pt.z_index + tip;
        var move = s.translation orelse [2]f32{ 0, 0 };
        var size = [2]f32{ target.w, target.h };
        var live = true;
        var hidden = pass.hidden;
        var frame = pass.frame;
        var own = pass.frame;
        var local = pass.local;
        if (s.motion) |m| {
            const e = c.entry(i);
            var spot = target;
            spot.x += pass.space[0];
            spot.y += pass.space[1];
            const hot = c.hovered(i, if (m.hover) |h| h.ancestor else false);
            const when: motion.Moment = .{ .now = c.now, .reduced = c.l.reduced, .hovered = hot };
            const pose = e.motion.step(m, s, spot, when);
            const goal = e.motion.view(m, s, motion.far_ms, c.l.reduced);
            const sink = c.sinkOf(n);
            if (e.motion.send(m, .{ pose, goal }, sink)) c.l.busy = true;
            move = goal.translation;
            size = .{ pose.rect.w, pose.rect.h };
            layer = pass.layer + pose.z + tip;
            const still_zero = pose.opacity <= 0.001 and pose.active == 0;
            live = !(m.exiting and still_zero);
            if (still_zero and m.exit == null) hidden = true;
            if (m.exiting and pose.active != 0) c.l.due = true;
            frame = c.enter(.{
                .tag = sink.tags[0],
                .parent = frame,
                .node = i,
                .clip = bounded(local),
                .round = pass.round,
                .motion = true,
                .exit = if (m.exit) |out| out.transition else null,
            });
            local = unbounded;
        }
        const shift = [2]f32{ pass.shift[0] + move[0], pass.shift[1] + move[1] };
        const shown: Rect = .{
            .x = target.x + shift[0],
            .y = target.y + shift[1],
            .w = size[0],
            .h = size[1],
        };
        if (s.motion != null or s.rotation != null) {
            const o = s.origin orelse [2]f32{ 0.5, 0.5 };
            const at = [2]f32{ shown.x + shown.w * o[0], shown.y + shown.h * o[1] };
            const r = std.math.degreesToRadians(s.rotation orelse 0);
            const pivot: [6]f32 = .{ @cos(r), @sin(r), -@sin(r), @cos(r), at[0], at[1] };
            const tag = tagOf(c.scene, n.id, 3);
            own = c.enter(.{ .tag = tag, .parent = frame, .node = i, .pivot = pivot });
        }
        const scrolling = s.scroll_x or s.scroll_y;
        var next = pass;
        next.shift = shift;
        next.layer = layer;
        next.frame = frame;
        next.local = local;
        next.hidden = hidden;
        if (s.clip or scrolling) {
            next.clip = pass.clip.overlap(shown);
            next.local = local.overlap(shown);
            next.round = s.radius;
            next.cull = pass.cull.overlap(shown);
        }
        const visible = pass.cull.overlap(shown);
        c.boxes[i] = .{
            .rect = shown,
            .clip = pass.clip,
            .local = local,
            .round = pass.round,
            .frame = frame,
            .own = own,
            .layer = layer,
            .shown = live and visible.w > 0 and visible.h > 0,
            .hidden = hidden,
            .unstuck = pass.unstuck,
        };
        if (s.motion != null and !c.boxes[i].shown) c.entry(i).motion.sent = .{};
        if (c.kids(i).len == 0 and n.widget != .window_list) return;
        const pad = padEdges(s);
        const px = pad[1] + pad[3];
        const py = pad[0] + pad[2];
        const cw = @max(0, target.w - px);
        const ch = @max(0, target.h - py);
        const fl = c.flow(i, cw, ch);
        var scroll = [2]f32{ 0, 0 };
        if (scrolling) {
            scroll = c.scrollOf(i, fl, cw, ch);
            next.space = .{ pass.space[0] + scroll[0], pass.space[1] + scroll[1] };
            c.boxes[i].away = c.entry(i).away;
        }
        if (n.widget == .window_list and n.widget.window_list.columns.len > 0 and !s.row) {
            const below = pad[0] + @max(0, head_band - scroll[1]);
            var body = shown;
            body.y += below;
            body.h = @max(0, shown.h - below);
            next.clip = next.clip.overlap(body);
            next.local = next.local.overlap(body);
            next.cull = next.cull.overlap(body);
        }
        c.boxes[i].content = .{ fl.right + px, fl.extent + py };
        c.boxes[i].scroll = scroll;
        if (scrolling) {
            next.frame = c.scrolled(i, frame, next.local, next.round);
            next.local = unbounded;
            next.cull = reach(next.cull, c.entry(i));
        }
        if (n.widget == .window_list) {
            const e = c.entry(i);
            const seen = next.cull;
            const lo = seen.y - shown.y;
            const hi = seen.y + seen.h - shown.y;
            const across = s.row and !s.wrap;
            const wide = [2]f32{ seen.x - shown.x, seen.x + seen.w - shown.x };
            const span = if (across) wide else [2]f32{ lo, hi };
            const a: usize = if (across) 0 else 1;
            const lead_pad = if (a == 0) pad[3] else pad[0];
            const off = scroll[a] - lead_pad;
            const variable = n.widget.window_list.variable_height and fl.geo.cols == 1 and !across;
            const r = if (variable)
                e.heights.visible(span[0] + off, span[1] + off)
            else
                list.visible(fl.geo, span[0] + off, span[1] + off);
            const full = !scrolling and fl.geo.total <= 64;
            e.rows = .{
                .first = if (full) 0 else r[0],
                .end = if (full) fl.geo.total else r[1],
            };
        }
        c.placeKids(i, fl, .{ target.x + pad[3], target.y + pad[0] }, scroll, fl.extent, next);
        for (c.kids(i)) |kid| {
            const thumb = c.all[kid].style.paint orelse continue;
            if (!thumb.thumb) continue;
            var at = i + 1;
            const goal = while (at < n.end) : (at += 1) {
                if (at != kid and c.all[at].active) break c.boxes[at].rect;
            } else Rect{};
            var spot = goal;
            spot.x -= next.shift[0];
            spot.y -= next.shift[1];
            c.place(kid, spot, next);
        }
    }
};

const Marked = struct { scene: u32 = 0, id: []u8 = &.{} };

pub const Layout = struct {
    gpa: Allocator,
    texts: *text.Text,
    scenes: std.AutoHashMapUnmanaged(u32, Scene) = .empty,
    reduced: bool = false,
    stale: bool = false,
    due: bool = false,
    busy: bool = false,
    motions: std.ArrayList(paint.Motion) = .empty,
    hover: Marked = .{},
    host: Marked = .{},
    focus: Marked = .{},
    screen: Rect = .{},
    grid: [2]f32 = tokens.look.dark.grid,
    pointed: Pointed = .{},

    pub fn open(gpa: Allocator, texts: *text.Text) Error!*Layout {
        const l = try gpa.create(Layout);
        l.* = .{ .gpa = gpa, .texts = texts };
        return l;
    }

    pub fn close(l: *Layout) void {
        var it = l.scenes.valueIterator();
        while (it.next()) |sc| l.release(sc);
        l.scenes.deinit(l.gpa);
        l.motions.deinit(l.gpa);
        for ([_][]u8{ l.hover.id, l.host.id, l.focus.id }) |s| l.gpa.free(s);
        l.gpa.destroy(l);
    }

    pub fn release(l: *Layout, sc: *Scene) void {
        var it = sc.map.valueIterator();
        while (it.next()) |e| e.heights.deinit(l.gpa);
        sc.map.deinit(l.gpa);
        sc.frames.deinit(l.gpa);
    }

    pub fn forget(l: *Layout, scene: u32) void {
        if (l.scenes.fetchRemove(scene)) |kv| {
            var sc = kv.value;
            l.release(&sc);
        }
    }

    pub fn frames(l: *const Layout, scene: u32) []const Frame {
        const sc = l.scenes.getPtr(scene) orelse return &.{};
        return sc.frames.items;
    }

    pub fn drift(l: *const Layout, scene: u32, f: Frame, node: *const Node, now_ns: u64) [2]f32 {
        const e = l.find(scene, node.id) orelse return .{ 0, 0 };
        const now = @as(f64, @floatFromInt(now_ns)) / 1e6;
        if (f.motion) if (node.style.motion) |m| {
            const goal = e.motion.view(m, node.style, motion.far_ms, l.reduced);
            return motion.lookOf(e.motion.view(m, node.style, now, l.reduced), goal).move;
        };
        if (!f.scroll) return .{ 0, 0 };
        var out = e.base;
        for (0..2) |a| {
            var glide = e.glide[a];
            const at: f32 = if (glide.active) @floatCast(glide.get(now).value) else e.scroll[a];
            out[a] -= at;
        }
        return out;
    }

    fn slide(l: *Layout, e: *const Entry, from: [2]f32, to: [2]f32, glide: bool, at_ns: u64) void {
        const moves = [2][2]f32{
            .{ e.base[0] - from[0], e.base[1] - from[1] },
            .{ e.base[0] - to[0], e.base[1] - to[1] },
        };
        var bars = moves;
        for (&bars) |*pair| for (pair, e.pace) |*v, pace| {
            v.* = -v.* * pace;
        };
        const curve = if (glide) motion.glide else motion.linear;
        for (e.tags, [2][2][2]f32{ moves, bars }) |tag, pair| {
            const made: paint.Motion = .{
                .tag = tag,
                .property = .translation,
                .from = pair[0],
                .to = pair[1],
                .transition = curve,
                .at_ns = at_ns,
            };
            l.motions.append(l.gpa, made) catch {
                l.stale = true;
            };
        }
    }

    fn follow(l: *Layout, e: *Entry, before: [2]f32, at_ns: u64, glide: bool) void {
        var target = e.scroll;
        var inside = e.tags[0] != 0;
        for (0..2) |a| {
            if (e.glide[a].active) target[a] = @floatCast(e.glide[a].to);
            inside = inside and target[a] >= e.reach[a][0] and target[a] <= e.reach[a][1];
        }
        if (e.target) |span| {
            const at = span[0] - target[e.axis];
            if ((at + span[1] <= 0 or at >= e.view[e.axis]) != e.away) inside = false;
        }
        if (!inside) {
            l.stale = true;
            return;
        }
        l.slide(e, before, target, glide, at_ns);
        e.drift = true;
    }

    pub fn mark(l: *Layout, marked: *Marked, scene: u32, id: ?[]const u8) void {
        const src = id orelse "";
        if (marked.scene == scene and std.mem.eql(u8, marked.id, src)) return;
        const copy = l.gpa.dupe(u8, src) catch return;
        l.gpa.free(marked.id);
        marked.* = .{ .scene = scene, .id = copy };
    }

    pub fn find(l: *const Layout, scene: u32, id: []const u8) ?*Entry {
        const sc = l.scenes.getPtr(scene) orelse return null;
        return sc.map.getPtr(hash(0, id));
    }

    pub fn barTag(l: *const Layout, scene: u32, id: []const u8) u32 {
        return (l.find(scene, id) orelse return 0).tags[1];
    }

    pub fn rows(l: *const Layout, scene: u32, id: []const u8) ?Rows {
        return (l.find(scene, id) orelse return null).rows;
    }

    pub fn scrollTo(l: *Layout, scene: u32, id: []const u8, offset: [2]f32, now_ns: u64) void {
        const e = l.find(scene, id) orelse return;
        current(e, @as(f64, @floatFromInt(now_ns)) / 1e6);
        const before = e.scroll;
        for (0..2) |a| {
            e.scroll[a] = std.math.clamp(offset[a], 0, e.limit[a]);
            e.glide[a].active = false;
        }
        e.paused = true;
        l.follow(e, before, now_ns, false);
    }

    pub fn locate(l: *Layout, scene: u32, id: []const u8) void {
        const e = l.find(scene, id) orelse return;
        e.locate = true;
        l.stale = true;
    }

    pub fn scrollBy(
        l: *Layout,
        scene: u32,
        id: []const u8,
        delta: [2]f32,
        lines: ?[2]f32,
        now_ns: u64,
    ) bool {
        const e = l.find(scene, id) orelse return false;
        const now = @as(f64, @floatFromInt(now_ns)) / 1e6;
        current(e, now);
        const before = e.scroll;
        const glide = lines != null and !l.reduced;
        var moved = false;
        for (0..2) |a| {
            const step = if (lines) |w|
                (if (w[a] != 0) w[a] * e.view[a] / 8 else delta[a])
            else
                delta[a];
            if (step == 0) continue;
            const cur = if (e.glide[a].active) @as(f32, @floatCast(e.glide[a].to)) else e.scroll[a];
            const to = std.math.clamp(cur + step, 0, e.limit[a]);
            if (to == cur) continue;
            moved = true;
            if (glide) {
                if (!e.glide[a].active) e.glide[a].to = e.scroll[a];
                e.glide[a].go(now, motion.glide, to, true);
            } else {
                e.scroll[a] = to;
                e.glide[a].active = false;
            }
        }
        if (moved) {
            e.paused = true;
            l.follow(e, before, now_ns, glide);
        }
        return moved;
    }

    pub fn arrange(l: *Layout, arena: Allocator, task: Arrange) []const Box {
        const n = task.list.len;
        const boxes = arena.alloc(Box, n) catch return &.{};
        @memset(boxes, .{});
        if (n == 0) return boxes;
        const got = l.scenes.getOrPut(l.gpa, task.scene) catch return boxes;
        if (!got.found_existing) got.value_ptr.* = .{};
        const sc = got.value_ptr;
        sc.tick +%= 1;
        const start = arena.alloc(u32, n + 1) catch return boxes;
        const flat = arena.alloc(u32, n) catch return boxes;
        const dmemo = arena.alloc(Memo, n) catch return boxes;
        const fmemo = arena.alloc(FlowMemo, n) catch return boxes;
        @memset(start, 0);
        @memset(dmemo, .{});
        @memset(fmemo, .{});
        for (task.list[1..]) |node| if (node.parent < n) {
            start[node.parent + 1] += 1;
        };
        for (0..n) |i| start[i + 1] += start[i];
        const cursor = arena.dupe(u32, start[0..n]) catch return boxes;
        for (task.list[1..], 1..) |node, i| if (node.parent < n) {
            flat[cursor[node.parent]] = @intCast(i);
            cursor[node.parent] += 1;
        };
        const free = arena.alloc(u2, n) catch return boxes;
        @memset(free, 0);
        var back = n;
        while (back > 0) {
            back -= 1;
            const s = task.list[back].style;
            const block = switch (task.list[back].widget) {
                .window_list, .popup => false,
                else => s.writing_mode == .horizontal,
            };
            var alone = block and s.height_percent == null and !s.fit and s.grid == null;
            var placed = !s.center;
            for (flat[start[back]..start[back + 1]]) |kid| {
                const kid_style = task.list[kid].style;
                const pinned = absolute(kid_style);
                alone = alone and (pinned or (free[kid] != 0 and (s.row or kid_style.grow == 0)));
                placed = placed and !pinned;
            }
            const wide = s.width != null or s.full_width or s.width_percent != null;
            const fixed = s.height != null and s.height_percent == null and wide;
            free[back] = if (alone and placed) 2 else if (alone or fixed) 1 else 0;
        }
        sc.hover = types.none;
        sc.focus = types.none;
        const host = if (l.host.scene == task.scene) l.host.id else "";
        const wanted = if (l.hover.scene == task.scene) l.hover.id else host;
        const focused = if (l.focus.scene == task.scene) l.focus.id else "";
        for (task.list, 0..) |node, i| {
            const hover_left = wanted.len > 0 and sc.hover == types.none;
            const focus_left = focused.len > 0 and sc.focus == types.none;
            if (!hover_left and !focus_left) break;
            if (hover_left and std.mem.eql(u8, node.id, wanted)) sc.hover = @intCast(i);
            if (focus_left and std.mem.eql(u8, node.id, focused)) sc.focus = @intCast(i);
        }
        var c: Ctx = .{
            .l = l,
            .arena = arena,
            .all = task.list,
            .boxes = boxes,
            .sc = sc,
            .area = task.area,
            .now = @as(f64, @floatFromInt(task.now_ns)) / 1e6,
            .at_ns = task.now_ns,
            .scene = task.scene,
            .start = start,
            .flat = flat[0..start[n]],
            .dmemo = dmemo,
            .fmemo = fmemo,
            .free = free,
            .hover = sc.hover,
            .spare = .{},
        };
        for (0..n) |i| {
            const k = c.flat[start[i]..start[i + 1]];
            var ordered = false;
            for (k) |kid| ordered = ordered or task.list[kid].order >= 0;
            if (ordered) std.sort.insertion(u32, @constCast(k), task.list, orderBefore);
        }
        const root = c.dims(0, task.area.w, task.area.h);
        const at: [2]f32 = task.list[0].style.position orelse .{ task.area.x, task.area.y };
        boxes[0].rect = .{ .x = at[0], .y = at[1], .w = root[0], .h = root[1] };
        if (!task.placing) return boxes;
        sc.frames.clearRetainingCapacity();
        const whole: Pass = .{ .clip = task.area, .local = task.area, .cull = task.area };
        c.place(0, boxes[0].rect, whole);
        const before = sc.map.count();
        var keys = sc.map.iterator();
        while (keys.next()) |kv| if (kv.value_ptr.seen != sc.tick) {
            kv.value_ptr.heights.deinit(l.gpa);
            sc.map.removeByPtr(kv.key_ptr);
        };
        if (sc.map.count() != before) sc.map.rehash(units.Hashed{});
        return boxes;
    }
};
