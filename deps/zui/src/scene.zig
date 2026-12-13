// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const motion = @import("motion.zig");
const canvas = @import("canvas.zig");
const glass_mod = @import("glass.zig");
const Allocator = std.mem.Allocator;
const Rect = zui.Rect;
const Tag = zui.Tag;

pub const none: u16 = 0xffff;
const varied: u16 = none - 1;
const identity = [6]f32{ 1, 0, 0, 1, 0, 0 };

pub const Kind = enum(u8) { box, shadow, mask, picture };
const flag_gradient: u8 = 1;
const flag_colored: u8 = 2;

pub const Instance = extern struct {
    rect: [4]f32,
    radii: [4]f16 = @splat(0),
    fill: u32 = 0,
    edge_color: u32 = 0,
    edge_width: f16 = 0,
    soft: f16 = 0,
    source: [4]u16 = @splat(0),
    layer: u16 = 0,
    kind: Kind,
    flags: u8 = 0,
    transform: u16,
    clip: u16,
    opacity: f16,
    tone: [2]u8,
    texture: u8 = 0,
    spare: [7]u8 = @splat(0),
};
comptime {
    std.debug.assert(@sizeOf(Instance) == 64);
}
pub const TransformRecord = extern struct {
    matrix: [6]f32,
    parent: u16,
    motion: u16,
    spare: u32 = 0,
};
pub const ClipRecord = extern struct {
    rect: [4]f32,
    radius: f32,
    transform: u16,
    parent: u16,
    spare: [2]u32 = .{ 0, 0 },
};
pub const GradientRecord = extern struct {
    kind: u32,
    count: u32 = 0,
    spare: [2]u32 = .{ 0, 0 },
    params: [4]f32,
    colors: [8]u32 = @splat(0),
    positions: [8]f32 = @splat(0),
};
pub const MotionRecord = extern struct {
    from: [2]f32,
    velocity: [2]f32,
    to: [2]f32,
    spare: [2]f32 = .{ 0, 0 },
    start: f32,
    duration: f32,
    property: u8,
    curve: u8,
    next: u16,
    cycle: u32 = 0,
    params: [4]f32,
};
pub const Step = union(enum) { draw: struct { first: u32, count: u32 }, layer: u16, backdrop: u16 };

const Entry = struct { bounds: Rect, hash: u64, first: u32, count: u16, group: u16 };

const Eased = struct { tag: Tag, slot: u32, item: u32, ease: zui.Ease, to: Instance = undefined };

const Chunk = struct { bounds: Rect, group: u16 };

const Going = struct {
    slot: u32,
    order: u32,
    from: Instance,
    to: Instance,
    track: motion.Track,
    area: Rect,
};

fn earlier(_: void, a: Eased, b: Eased) bool {
    return a.tag < b.tag;
}

const Outside = struct { matrix: [6]f32, anchor: u16 };

const Build = struct {
    items: std.ArrayList(Entry) = .empty,
    nodes: std.ArrayList(Node) = .empty,
    clips: std.ArrayList(ClipRecord) = .empty,
    instances: std.ArrayList(Instance) = .empty,
    gradients: std.ArrayList(GradientRecord) = .empty,
    tags: std.ArrayList(Tag) = .empty,
    eased: std.ArrayList(Eased) = .empty,
    chunks: std.ArrayList(Chunk) = .empty,
    effects: std.ArrayList(glass_mod.Effect) = .empty,

    fn deinit(b: *Build, gpa: Allocator) void {
        inline for (@typeInfo(Build).@"struct".field_names) |name| @field(b, name).deinit(gpa);
    }

    fn clear(b: *Build) void {
        inline for (@typeInfo(Build).@"struct".field_names) |name| {
            @field(b, name).clearRetainingCapacity();
        }
    }

    fn node(b: *const Build, group: u16) *const Node {
        return if (group == none) &root else &b.nodes.items[group];
    }
};

const Owned = struct { tag: Tag, property: zui.Property, track: motion.Track };

const Tail = struct { node: u16, instance: u32, item: u32, gradient: u32, clip: u32 };
const Start = struct { tag: Tag, motion: zui.Motion };

pub const Node = struct {
    tag: Tag,
    parent: u16,
    frame: u16,
    local: [6]f32,
    world: [6]f32,
    delta: [6]f32 = identity,
    shade: f32 = 1,
    hue: [2]f32 = .{ 1, 1 },
    hash: u64,
    clip: u16,
    area: ?Rect = null,
    alpha: f32,
    tone: [2]f32,
    fade: ?[4]f32,
    blur: f32 = 0,
    backdrop_blur: f32 = 0,
    depth: u8,
    first: u32,
    end: u32 = 0,
    item_first: u32 = 0,
    item_end: u32 = 0,
    own: ?Rect = null,
    bounds: ?Rect = null,
    mask: ?Rect = null,
    live: ?Rect = null,
    image: u16 = none,
    effect: u16 = none,
    exit: ?zui.Motion = null,
    leaving: bool = false,
    content: u64 = 0,

    pub fn box(n: Node) ?Rect {
        return boundsOf(mul(n.delta, n.world), n.area orelse return null);
    }

    pub fn layered(n: Node) bool {
        return n.fade != null or n.blur > 0;
    }

    pub fn hasBackdrop(n: Node) bool {
        return n.backdrop_blur > 0 or n.effect != none;
    }
};

fn lower(comptime T: type, items: []const T, tag: Tag) usize {
    var low: usize = 0;
    var high = items.len;
    while (low < high) {
        const middle = (low + high) / 2;
        const key = if (T == Tag) items[middle] else items[middle].tag;
        if (key < tag) low = middle + 1 else high = middle;
    }
    return low;
}

pub const Scene = struct {
    diff: bool = true,
    gpa: Allocator,
    textures: *canvas.Textures,
    index: u5,
    scale: f32 = 1,
    now_ns: u64 = 0,
    now: Build = .{},
    before: Build = .{},
    owned: std.ArrayList(Owned) = .empty,
    stack: std.ArrayList(u16) = .empty,
    damage: std.ArrayList(Rect) = .empty,
    going: std.ArrayList(Going) = .empty,
    passing: std.ArrayList(Going) = .empty,
    sent: std.ArrayList(u64) = .empty,
    tail: ?Tail = null,
    whole: bool = false,
    fresh: bool = false,
    moved: bool = false,
    failed: bool = false,
    keeps: bool = false,

    pub fn init(gpa: Allocator, textures: *canvas.Textures, index: u5) Scene {
        return .{ .gpa = gpa, .textures = textures, .index = index };
    }

    pub fn deinit(s: *Scene) void {
        s.now.deinit(s.gpa);
        s.before.deinit(s.gpa);
        const lists = .{ &s.owned, &s.stack, &s.damage, &s.going, &s.passing, &s.sent };
        inline for (lists) |l| l.deinit(s.gpa);
    }

    pub fn begin(s: *Scene) void {
        std.mem.swap(Build, &s.now, &s.before);
        s.now.clear();
        s.stack.clearRetainingCapacity();
        s.failed = false;
        s.textures.builds[s.index] += 1;
        s.textures.start();
    }

    pub fn item(s: *Scene, tag: Tag, value: zui.Item) void {
        s.add(tag, value) catch {
            s.failed = true;
        };
    }

    pub fn push(s: *Scene, tag: Tag, group: zui.Group) void {
        s.open(tag, group) catch {
            s.failed = true;
        };
    }

    pub fn pop(s: *Scene) void {
        const group = s.stack.pop() orelse return;
        const n = &s.now.nodes.items[group];
        n.end = @intCast(s.now.instances.items.len);
        n.item_end = @intCast(s.now.items.items.len);
    }

    pub fn end(s: *Scene) void {
        while (s.stack.items.len > 0) s.pop();
        if (!s.failed) s.finish() catch {
            s.failed = true;
        };
        if (!s.failed) return;
        std.mem.swap(Build, &s.now, &s.before);
        s.textures.builds[s.index] -= 1;
    }

    fn finish(s: *Scene) !void {
        for (s.now.nodes.items) |n| if (n.tag != 0) try s.now.tags.append(s.gpa, n.tag);
        s.passing.clearRetainingCapacity();
        if (s.now.eased.items.len > 0) {
            try s.passing.ensureTotalCapacity(s.gpa, s.now.eased.items.len);
        }
        if (s.now.tags.items.len > 1) {
            std.mem.sortUnstable(Tag, s.now.tags.items, {}, std.sort.asc(Tag));
        }
        try s.keepLeaving();
        const nodes = s.now.nodes.items;
        const items = s.now.items.items;
        var base: usize = 0;
        while (base < items.len) : (base += 64) {
            const slice = items[base..@min(base + 64, items.len)];
            var box = slice[0].bounds;
            var group = slice[0].group;
            for (slice[1..]) |e| {
                box = join(box, e.bounds);
                if (e.group != group) group = varied;
            }
            if (group == varied) {
                for (slice) |e| {
                    if (e.group != none) nodes[e.group].own = join(nodes[e.group].own, e.bounds);
                }
            } else if (group != none) nodes[group].own = join(nodes[group].own, box);
            if (slice.len < 64) continue;
            try s.now.chunks.append(s.gpa, .{ .bounds = box, .group = group });
        }
        for (nodes) |*n| n.bounds = n.own;
        var reverse = std.mem.reverseIterator(nodes);
        while (reverse.next()) |n| {
            if (n.parent == none) continue;
            if (n.bounds) |b| nodes[n.parent].bounds = join(nodes[n.parent].bounds, b);
        }
        s.prune();
        for (s.now.nodes.items) |*n| s.locate(n);
        s.refresh();
        if (s.diff) s.compare();
        s.ease();
        for (s.now.nodes.items) |*n| if (n.layered()) {
            const drawn = s.now.instances.items[n.first..n.end];
            n.content = std.hash.Wyhash.hash(n.hash, std.mem.sliceAsBytes(drawn));
        };
        s.keeps = s.now.eased.items.len > 0 or s.tail != null;
        for (s.now.nodes.items) |n| s.keeps = s.keeps or n.exit != null;
        try s.sent.resize(s.gpa, (s.now.instances.items.len + 16383) >> 14);
        @memset(s.sent.items, 0);
        s.fresh = true;
        s.moved = true;
    }

    fn ease(s: *Scene) void {
        const list = s.now.eased.items;
        if (list.len == 0) {
            s.going.clearRetainingCapacity();
            return;
        }
        std.sort.block(Eased, list, {}, earlier);
        const old = s.before.eased.items;
        var cursor: usize = 0;
        for (list, 0..) |*e, at| {
            e.to = s.now.instances.items[e.slot];
            const found = lower(Eased, old, e.tag) + (at - lower(Eased, list, e.tag));
            if (found >= old.len or old[found].tag != e.tag) continue;
            var from = old[found].to;
            const going = s.going.items;
            while (cursor < going.len and going[cursor].order < found) cursor += 1;
            if (cursor < going.len and going[cursor].order == found) {
                from = blend(going[cursor], s.now_ns);
            }
            const to = e.to;
            const plain = (from.flags | to.flags) & flag_gradient == 0;
            if (!plain or from.kind != to.kind) continue;
            const same = std.meta.eql(from.rect, to.rect) and std.meta.eql(from.radii, to.radii);
            const tinted = from.fill == to.fill and from.edge_color == to.edge_color;
            const sized = from.edge_width == to.edge_width and from.soft == to.soft;
            if (same and tinted and sized) continue;
            const entry = s.now.items.items[e.item];
            const world = s.now.node(entry.group).world;
            const pad = @as(f32, from.soft) * 1.5 + 1;
            const before = boundsOf(world, widen(asRect(from.rect), pad));
            const going_now: Going = .{
                .slot = e.slot,
                .order = @intCast(at),
                .from = from,
                .to = to,
                .area = join(before, entry.bounds),
                .track = .{
                    .curve = e.ease.curve,
                    .start_ns = s.now_ns,
                    .duration_ms = e.ease.duration_ms,
                    .from = .{ 0, 0 },
                    .to = .{ 1, 1 },
                },
            };
            s.passing.appendAssumeCapacity(going_now);
            s.now.instances.items[e.slot] = blend(going_now, s.now_ns);
        }
        std.mem.swap(std.ArrayList(Going), &s.going, &s.passing);
    }

    fn keepLeaving(s: *Scene) !void {
        s.tail = null;
        const old = &s.before;
        const was = old.nodes.items;
        const any_exit = for (was) |n| {
            if (n.leaving or (n.tag != 0 and n.exit != null)) break true;
        } else false;
        if (!any_exit) return;
        var starts: std.ArrayList(Start) = .empty;
        defer starts.deinit(s.gpa);
        var chain: std.ArrayList(ClipRecord) = .empty;
        defer chain.deinit(s.gpa);
        var at: usize = 0;
        while (at < was.len) {
            var last = at + 1;
            while (last < was.len) : (last += 1) {
                var up = was[last].parent;
                while (up != none and up > at) up = was[up].parent;
                if (up != at) break;
            }
            const n = was[at];
            const gone = n.tag != 0 and n.exit != null and !s.known(n.tag);
            if (n.leaving and !gone and n.tag != 0) {
                var home = n.exit.?;
                home.to = motion.Track.rest(home.property).to;
                home.from = null;
                try starts.append(s.gpa, .{ .tag = n.tag, .motion = home });
            }
            if (!gone) {
                at += 1;
                continue;
            }
            const now = &s.now;
            if (now.nodes.items.len + last - at >= varied) return error.OutOfMemory;
            const base: u16 = @intCast(now.nodes.items.len);
            const shift: u32 = @intCast(now.instances.items.len);
            const item_shift: u32 = @intCast(now.items.items.len);
            if (s.tail == null) s.tail = .{
                .node = base,
                .instance = shift,
                .item = item_shift,
                .gradient = @intCast(now.gradients.items.len),
                .clip = @intCast(now.clips.items.len),
            };
            const low: u16 = @intCast(at);
            const high: u16 = @intCast(last);
            const floor = n.depth - @intFromBool(n.layered());
            for (was[at..last], at..) |part, index| {
                var copy = part;
                const outer = index == at or part.parent < low or part.parent >= high;
                copy.parent = if (outer) none else part.parent - low + base;
                const inner = part.frame >= low and part.frame < high;
                copy.frame = if (inner) part.frame - low + base else base;
                copy.first = part.first - n.first + shift;
                copy.end = part.end - n.first + shift;
                copy.item_first = part.item_first - n.item_first + item_shift;
                copy.item_end = part.item_end - n.item_first + item_shift;
                copy.depth = part.depth - floor;
                copy.own = null;
                copy.bounds = null;
                copy.mask = null;
                copy.live = null;
                copy.delta = identity;
                copy.leaving = index == at;
                copy.clip = none;
                if (part.effect != none) {
                    copy.effect = @intCast(now.effects.items.len);
                    try now.effects.append(s.gpa, old.effects.items[part.effect]);
                }
                if (index == at) copy.local = part.world;
                try now.nodes.append(s.gpa, copy);
            }
            for (old.instances.items[n.first..n.end]) |one| {
                var slot = one;
                const inner = slot.transform >= low and slot.transform < high;
                slot.transform = if (inner) slot.transform - low + base else base;
                chain.clearRetainingCapacity();
                var clip = one.clip;
                while (clip != none) {
                    var c = old.clips.items[clip];
                    clip = c.parent;
                    if (c.transform >= low and c.transform < high) {
                        c.transform = c.transform - low + base;
                    } else {
                        const rel = mul(invert(n.world), old.node(c.transform).world);
                        const kept = boundsOf(rel, asRect(c.rect));
                        c.rect = .{ kept.x, kept.y, kept.w, kept.h };
                        c.transform = base;
                    }
                    try chain.append(s.gpa, c);
                }
                slot.clip = none;
                while (chain.pop()) |c| {
                    var linked = c;
                    linked.parent = slot.clip;
                    slot.clip = @intCast(now.clips.items.len);
                    try now.clips.append(s.gpa, linked);
                }
                if (slot.flags & flag_gradient != 0) {
                    try now.gradients.append(s.gpa, old.gradients.items[slot.fill]);
                    slot.fill = @intCast(now.gradients.items.len - 1);
                }
                try now.instances.append(s.gpa, slot);
                if (slot.kind == .mask) s.textures.hold(slot.texture, s.index);
            }
            for (old.items.items[n.item_first..n.item_end]) |e| {
                var entry = e;
                entry.first = e.first - n.first + shift;
                const inner = e.group >= low and e.group < high;
                entry.group = if (inner) e.group - low + base else base;
                try now.items.append(s.gpa, entry);
            }
            try now.tags.append(s.gpa, n.tag);
            if (!n.leaving) try starts.append(s.gpa, .{ .tag = n.tag, .motion = n.exit.? });
            at = last;
        }
        if (s.tail != null) std.mem.sortUnstable(Tag, s.now.tags.items, {}, std.sort.asc(Tag));
        for (starts.items) |one| try s.animate(one.tag, one.motion, s.now_ns);
    }

    fn dropLeft(s: *Scene, now_ns: u64) void {
        const tail = s.tail orelse return;
        const nodes = s.now.nodes.items;
        for (nodes[tail.node..]) |n| {
            if (n.parent != none) continue;
            for (s.tracks(n.tag)) |o| if (!o.track.at(now_ns).done) return;
        }
        for (nodes[tail.node..]) |n| if (n.bounds) |b| s.mark(boundsOf(n.delta, b));
        const now = &s.now;
        now.nodes.shrinkRetainingCapacity(tail.node);
        now.instances.shrinkRetainingCapacity(tail.instance);
        const words = (now.instances.items.len + 16383) >> 14;
        if (s.sent.items.len > words) s.sent.shrinkRetainingCapacity(words);
        now.items.shrinkRetainingCapacity(tail.item);
        now.chunks.shrinkRetainingCapacity(tail.item >> 6);
        now.gradients.shrinkRetainingCapacity(tail.gradient);
        now.clips.shrinkRetainingCapacity(tail.clip);
        now.tags.clearRetainingCapacity();
        for (now.nodes.items) |n| if (n.tag != 0) now.tags.appendAssumeCapacity(n.tag);
        std.mem.sortUnstable(Tag, now.tags.items, {}, std.sort.asc(Tag));
        s.prune();
        s.tail = null;
        s.moved = true;
    }

    pub fn animate(s: *Scene, tag: Tag, value: zui.Motion, now_ns: u64) Allocator.Error!void {
        if (tag == 0 or !s.known(tag)) return;
        s.moved = true;
        for (s.tracks(tag)) |*o| {
            if (o.property == value.property) return o.track.go(now_ns, value);
        }
        var track = motion.Track.rest(value.property);
        track.go(now_ns, value);
        const owned: Owned = .{ .tag = tag, .property = value.property, .track = track };
        try s.owned.insert(s.gpa, lower(Owned, s.owned.items, tag), owned);
    }

    pub fn advance(s: *Scene, now_ns: u64) bool {
        s.now_ns = now_ns;
        var active = false;
        for (s.owned.items) |*o| {
            const state = o.track.at(now_ns);
            active = active or !state.done;
            if (!state.done or o.track.rested()) continue;
            o.track.settle();
            s.moved = true;
        }
        for (s.now.nodes.items) |*n| {
            const delta = n.delta;
            const shade = n.shade;
            const hue = n.hue;
            const old_mask = n.mask;
            s.locate(n);
            const same = std.meta.eql(delta, n.delta) and std.meta.eql(hue, n.hue);
            if (same and shade == n.shade) continue;
            if (n.tag == 0 or s.tracks(n.tag).len == 0) continue;
            const bounds = n.bounds orelse continue;
            const Span = struct { m: [6]f32, k: ?Rect };
            for ([2]Span{ .{ .m = delta, .k = old_mask }, .{ .m = n.delta, .k = n.mask } }) |sp| {
                const r = boundsOf(sp.m, bounds);
                if (sp.k) |m| {
                    const cut_r = r.overlap(m);
                    if (cut_r.w > 0 and cut_r.h > 0) s.mark(cut_r);
                } else s.mark(r);
            }
        }
        s.refresh();
        var kept: usize = 0;
        for (s.owned.items) |o| {
            if (o.track.still(o.property)) {
                s.moved = true;
                continue;
            }
            s.owned.items[kept] = o;
            kept += 1;
        }
        s.owned.shrinkRetainingCapacity(kept);
        var moving: usize = 0;
        for (s.going.items) |one| {
            s.now.instances.items[one.slot] = blend(one, now_ns);
            const page = one.slot >> 8;
            if ((page >> 6) < s.sent.items.len) {
                s.sent.items[page >> 6] &= ~(@as(u64, 1) << @intCast(page & 63));
            }
            if (s.diff) s.mark(one.area);
            if (one.track.at(now_ns).done) continue;
            s.going.items[moving] = one;
            moving += 1;
        }
        s.going.shrinkRetainingCapacity(moving);
        s.dropLeft(now_ns);
        return moving > 0 or active or s.tail != null;
    }

    pub fn steps(s: *const Scene, area: Rect, from: ?u16, out: *std.ArrayList(Step)) !void {
        const nodes = s.now.nodes.items;
        var at: u32 = if (from) |f| nodes[f].item_first else 0;
        const total: u32 = @intCast(s.now.items.items.len);
        const stop = if (from) |f| nodes[f].item_end else total;
        const depth: u8 = if (from) |f| nodes[f].depth + 1 else 1;
        var node_end: usize = nodes.len;
        if (from) |f| {
            node_end = f + 1;
            while (node_end < nodes.len) : (node_end += 1) {
                const up = nodes[node_end].parent;
                if (up == none or up < f) break;
            }
        }
        var next: usize = if (from) |f| f + 1 else 0;
        var run: ?[2]u32 = null;
        var cached_group: u32 = std.math.maxInt(u32);
        var delta: [6]f32 = identity;
        var direct = true;
        var local = area;
        while (true) {
            while (next < node_end and nodes[next].item_first < at) next += 1;
            if (next < node_end and nodes[next].item_first == at) {
                const n = nodes[next];
                const lay = n.layered();
                const layer_hit = lay and n.depth == depth;
                const back_hit = n.hasBackdrop() and n.depth == depth - @intFromBool(!lay);
                if (back_hit) {
                    try s.flush(out, &run);
                    const box = if (s.clipped(@intCast(next))) |k| k.rect else null;
                    if (box == null or meets(box.?, area)) {
                        try out.append(s.gpa, .{ .backdrop = @intCast(next) });
                    }
                }
                if (layer_hit) {
                    try s.flush(out, &run);
                    const box = if (s.clipped(@intCast(next))) |k| k.rect else null;
                    if (box == null or meets(box.?, area)) {
                        try out.append(s.gpa, .{ .layer = @intCast(next) });
                    }
                    at = n.item_end;
                    next += 1;
                    continue;
                }
                if (!n.layered() and !back_hit and (n.live == null or !meets(n.live.?, area))) {
                    if (n.item_end > at) try s.flush(out, &run);
                    at = n.item_end;
                    next += 1;
                    continue;
                }
                next += 1;
                continue;
            }
            if (at >= stop) break;
            const e = s.now.items.items[at];
            if (e.group != cached_group) {
                cached_group = e.group;
                delta = if (e.group == none) identity else nodes[e.group].delta;
                direct = delta[0] == 1 and delta[1] == 0 and delta[2] == 0 and delta[3] == 1;
                local = area;
                local.x -= delta[4];
                local.y -= delta[5];
            }
            const box = if (direct) local else area;
            const aligned = at & 63 == 0 and at + 64 <= stop;
            const clear = next >= node_end or nodes[next].item_first >= at + 64;
            if (aligned and clear) {
                const c = s.now.chunks.items[at >> 6];
                const keep = c.group == varied or
                    meets(if (direct) c.bounds else boundsOf(delta, c.bounds), box);
                if (!keep) {
                    try s.flush(out, &run);
                    at += 64;
                    continue;
                }
            }
            const hit = meets(if (direct) e.bounds else boundsOf(delta, e.bounds), box);
            if (hit) {
                const last = e.first + e.count - 1;
                if (run) |*r| r[1] = last else run = .{ e.first, last };
            }
            at += 1;
        }
        try s.flush(out, &run);
    }

    pub fn records(
        s: *const Scene,
        epoch_ns: u64,
        transforms: *std.ArrayList(TransformRecord),
        motions: *std.ArrayList(MotionRecord),
    ) !void {
        if (s.now.nodes.items.len + s.owned.items.len >= varied) return error.OutOfMemory;
        transforms.clearRetainingCapacity();
        motions.clearRetainingCapacity();
        var extra: u16 = @intCast(s.now.nodes.items.len);
        for (s.now.nodes.items) |n| {
            var head = none;
            for (s.tracks(n.tag)) |o| {
                try motions.append(s.gpa, motionRecord(o, epoch_ns, head));
                head = @intCast(motions.items.len - 1);
            }
            const outer = s.outside(transforms.items, n);
            if (head == none) {
                try transforms.append(s.gpa, .{
                    .matrix = mul(outer.matrix, n.local),
                    .parent = outer.anchor,
                    .motion = none,
                });
                continue;
            }
            const plain = std.meta.eql(outer.matrix, identity);
            const parent = if (plain) outer.anchor else extra;
            try transforms.append(s.gpa, .{ .matrix = n.local, .parent = parent, .motion = head });
            extra += @intFromBool(!plain);
        }
        for (s.now.nodes.items, 0..) |n, index| {
            if (transforms.items[index].motion == none) continue;
            const outer = s.outside(transforms.items, n);
            if (std.meta.eql(outer.matrix, identity)) continue;
            try transforms.append(s.gpa, .{
                .matrix = outer.matrix,
                .parent = outer.anchor,
                .motion = none,
            });
        }
    }

    fn outside(s: *const Scene, transforms: []const TransformRecord, n: Node) Outside {
        if (n.parent == none) return .{ .matrix = identity, .anchor = none };
        const parent = s.now.nodes.items[n.parent];
        const record = &transforms[n.parent];
        const anchor = if (record.motion != none) n.parent else record.parent;
        if (anchor == none) return .{ .matrix = parent.world, .anchor = none };
        const base = s.now.nodes.items[anchor].world;
        return .{ .matrix = mul(invert(base), parent.world), .anchor = anchor };
    }

    fn compare(s: *Scene) void {
        const old = s.before.items.items;
        const new = s.now.items.items;
        const old_nodes = s.before.nodes.items;
        const new_nodes = s.now.nodes.items;
        var extra: ?Rect = null;
        for (0..@max(old.len, new.len)) |at| {
            if (at < old.len and at < new.len) {
                const a = old[at];
                const b = new[at];
                if (a.hash == b.hash and std.meta.eql(a.bounds, b.bounds)) {
                    const da = if (a.group == none) identity else old_nodes[a.group].delta;
                    const db = if (b.group == none) identity else new_nodes[b.group].delta;
                    if (std.meta.eql(da, db)) continue;
                }
            }
            const was = if (at < old.len) shown(old_nodes, old[at]) else null;
            const is = if (at < new.len) shown(new_nodes, new[at]) else null;
            const both = was != null and is != null;
            if (both and old[at].hash == new[at].hash and std.meta.eql(was.?, is.?)) continue;
            for ([2]?Rect{ was, is }) |maybe| {
                const r = maybe orelse continue;
                if (s.damage.items.len < 8) s.mark(r) else extra = join(extra, r);
            }
        }
        if (extra) |r| s.mark(r);
        for (old_nodes, 0..) |n, at| if (n.hasBackdrop()) {
            if (at >= new_nodes.len or new_nodes[at].hash != n.hash) {
                if (n.box()) |r| s.mark(r) else s.whole = true;
            }
        };
        for (new_nodes, 0..) |n, at| if (n.hasBackdrop()) {
            if (at >= old_nodes.len or old_nodes[at].hash != n.hash) {
                if (s.clipped(@intCast(at))) |k| s.mark(k.rect) else s.whole = true;
            }
        };
    }

    fn flush(s: *const Scene, out: *std.ArrayList(Step), run: *?[2]u32) !void {
        const r = run.* orelse return;
        run.* = null;
        try out.append(s.gpa, .{ .draw = .{ .first = r[0], .count = r[1] - r[0] + 1 } });
    }

    fn refresh(s: *Scene) void {
        const nodes = s.now.nodes.items;
        for (nodes) |*n| n.live = if (n.own) |b| boundsOf(n.delta, b) else null;
        const all: Rect = .{ .x = -1e30, .y = -1e30, .w = 2e30, .h = 2e30 };
        var i = nodes.len;
        while (i > 0) {
            i -= 1;
            const n = &nodes[i];
            if (n.layered() or n.hasBackdrop()) {
                const box = if (s.clipped(@intCast(i))) |k| k.rect else all;
                n.live = if (n.layered()) box else join(n.live, box);
            } else if (n.mask) |m| {
                if (n.live) |l| {
                    const r = l.overlap(m);
                    n.live = if (r.w > 0 and r.h > 0) r else null;
                }
            }
            if (n.parent != none) {
                if (n.live) |l| nodes[n.parent].live = join(nodes[n.parent].live, l);
            }
        }
    }

    fn prune(s: *Scene) void {
        var kept: usize = 0;
        for (s.owned.items) |o| if (s.known(o.tag)) {
            s.owned.items[kept] = o;
            kept += 1;
        };
        s.owned.shrinkRetainingCapacity(kept);
    }

    fn known(s: *const Scene, tag: Tag) bool {
        const tags = s.now.tags.items;
        // During build, tags are indexed only by finish(); a newly pushed group
        // must still accept its entrance motion before scene.end().
        if (tags.len == 0) {
            for (s.now.nodes.items) |n| if (n.tag == tag) return true;
            return false;
        }
        const at = lower(Tag, tags, tag);
        return at < tags.len and tags[at] == tag;
    }

    fn tracks(s: *const Scene, tag: Tag) []Owned {
        const all = s.owned.items;
        const low = lower(Owned, all, tag);
        var high = low;
        while (high < all.len and all[high].tag == tag) high += 1;
        return all[low..high];
    }

    pub fn clipped(s: *const Scene, at: u16) ?zui.Clip {
        const n = s.now.nodes.items[at];
        var r = n.box();
        var least = std.math.inf(f32);
        var radius: f32 = 0;
        var clip = n.clip;
        while (clip != none) {
            const c = s.now.clips.items[clip];
            const frame = s.now.node(c.transform);
            const m = mul(frame.delta, frame.world);
            const b = boundsOf(m, asRect(c.rect));
            r = if (r) |o| o.overlap(b) else b;
            if (c.radius > 0 and b.w * b.h < least) {
                least = b.w * b.h;
                radius = c.radius * @sqrt(@abs(m[0] * m[3] - m[1] * m[2]));
            }
            clip = c.parent;
        }
        const box = r orelse return null;
        const fits = least - box.w * box.h <= 0.5 * (box.w + box.h);
        return .{ .rect = box, .radius = if (fits) radius else 0 };
    }

    pub fn layerKey(s: *const Scene, at: u16, box: [4]i32) u64 {
        const nodes = s.now.nodes.items;
        var last = @as(usize, at) + 1;
        while (last < nodes.len) : (last += 1) {
            var up = nodes[last].parent;
            while (up != none and up > at) up = nodes[up].parent;
            if (up != at) break;
        }
        var hash = std.hash.Wyhash.init(nodes[at].hash);
        hash.update(std.mem.asBytes(&box));
        hash.update(std.mem.asBytes(&nodes[at].blur));
        hash.update(std.mem.asBytes(&nodes[at].content));
        var still = s.going.items.len == 0;
        for (nodes[at..last]) |part| {
            hash.update(std.mem.asBytes(&part.world));
            hash.update(std.mem.asBytes(&part.alpha));
            hash.update(std.mem.asBytes(&part.hue));
            hash.update(std.mem.asBytes(&part.delta));
            hash.update(std.mem.asBytes(&part.shade));
            if (part.tag == 0) continue;
            for (s.tracks(part.tag)) |o| still = still and o.track.at(s.now_ns).done;
        }
        return if (still) hash.final() else 0;
    }

    fn locate(s: *Scene, n: *Node) void {
        const up = s.now.node(n.parent);
        if (n.tag == 0 or s.tracks(n.tag).len == 0) {
            n.delta = up.delta;
            n.shade = up.shade;
            n.hue = up.hue;
        } else {
            var local = n.local;
            var shade: f32 = 1;
            var hue = up.hue;
            for (s.tracks(n.tag)) |o| {
                const v = o.track.at(s.now_ns).value;
                switch (o.property) {
                    .translation => local = mul(.{ 1, 0, 0, 1, v[0], v[1] }, local),
                    .scale => local = mul(local, .{ v[0], 0, 0, v[1], 0, 0 }),
                    .opacity => shade *= v[0],
                    .tone => hue = .{ hue[0] * v[0], hue[1] * v[1] },
                }
            }
            n.hue = hue;
            const moved = mul(mul(up.delta, up.world), local);
            n.delta = mul(moved, invert(n.world));
            n.shade = shade * up.shade;
        }
        n.mask = if (n.box()) |b| (if (up.mask) |m| m.overlap(b) else b) else up.mask;
    }

    fn mark(s: *Scene, rect: Rect) void {
        if (!s.diff) return;
        s.damage.append(s.gpa, rect) catch {
            s.whole = true;
        };
    }

    fn untagged(s: *const Scene, from: u16, to: u16) bool {
        var group = from;
        while (group != to) : (group = s.now.nodes.items[group].parent) {
            if (s.now.nodes.items[group].tag != 0) return false;
        }
        return true;
    }

    fn open(s: *Scene, tag: Tag, g: zui.Group) !void {
        const parent = s.stack.last() orelse none;
        const index = s.now.nodes.items.len;
        if (index >= varied) return error.OutOfMemory;
        const up = s.now.node(parent);
        const moved = tag != 0 or !std.meta.eql(g.transform, identity);
        var made: Node = .{
            .tag = tag,
            .parent = parent,
            .frame = if (moved) @intCast(index) else up.frame,
            .local = g.transform,
            .world = if (moved) mul(up.world, g.transform) else up.world,
            .hash = if (s.diff) hashOf(up.hash, g) else 0,
            .clip = up.clip,
            .area = if (g.clip) |c| c.rect else null,
            .alpha = up.alpha * g.alpha,
            .tone = .{ up.tone[0] * g.tone[0], up.tone[1] * g.tone[1] },
            .fade = g.fade,
            .exit = g.exit,
            .blur = @max(0, g.blur),
            .backdrop_blur = @max(0, g.backdrop_blur),
            .depth = up.depth + @intFromBool(g.fade != null or g.blur > 0),
            .first = @intCast(s.now.instances.items.len),
            .item_first = @intCast(s.now.items.items.len),
        };
        if (g.glass) |gl| {
            made.effect = @intCast(s.now.effects.items.len);
            try s.now.effects.append(s.gpa, .{ .glass = gl.* });
        } else if (g.progressive_blur) |pb| {
            made.effect = @intCast(s.now.effects.items.len);
            try s.now.effects.append(s.gpa, .{ .progressive_blur = pb.* });
        } else if (g.theme_wave) |tw| {
            made.effect = @intCast(s.now.effects.items.len);
            try s.now.effects.append(s.gpa, .{ .theme_wave = tw.* });
        }
        if (g.clip) |c| made.clip = try s.cut(made, c);
        try s.now.nodes.append(s.gpa, made);
        try s.stack.append(s.gpa, @intCast(index));
    }

    fn cut(s: *Scene, made: Node, c: zui.Clip) !u16 {
        var rect = c.rect;
        var outer = made.clip;
        if (outer != none and made.tag == 0) {
            const o = s.now.clips.items[outer];
            const held = s.now.node(o.transform).world;
            const rel = if (made.frame == o.transform) identity else mul(invert(made.world), held);
            const plain = o.radius == 0 and rel[1] == 0 and rel[2] == 0;
            if (plain and s.untagged(made.parent, o.transform)) {
                const both = rect.overlap(boundsOf(rel, asRect(o.rect)));
                if (c.radius == 0 or std.meta.eql(both, rect)) {
                    rect = both;
                    outer = o.parent;
                }
            }
        }
        try s.now.clips.append(s.gpa, .{
            .rect = .{ rect.x, rect.y, rect.w, rect.h },
            .radius = c.radius,
            .transform = made.frame,
            .parent = outer,
        });
        return @intCast(s.now.clips.items.len - 1);
    }

    fn add(s: *Scene, tag: Tag, value: zui.Item) !void {
        const group = s.stack.last() orelse none;
        const owner = s.now.node(group);
        const seed = if (tag == 0) owner.hash else std.hash.Wyhash.hash(
            owner.hash,
            std.mem.asBytes(&tag),
        );
        const hash = if (s.diff) hashOf(seed, value) else 0;
        const plain = std.meta.eql(owner.world, identity);
        const first = s.now.instances.items.len;
        switch (value) {
            .box => |b| {
                const slot = try s.put(.box, b.rect, 1);
                slot.radii = toHalf(b.radii);
                if (b.edge) |e| {
                    slot.edge_color = pack(e.color);
                    slot.edge_width = @floatCast(e.width);
                }
                try s.paint(slot, b.fill);
                if (b.ease) |e| if (tag != 0) try s.now.eased.append(s.gpa, .{
                    .tag = tag,
                    .slot = @intCast(s.now.instances.items.len - 1),
                    .item = @intCast(s.now.items.items.len),
                    .ease = e,
                });
                const local = widen(b.rect, 1);
                try s.now.items.append(s.gpa, .{
                    .bounds = if (plain) local else boundsOf(owner.world, local),
                    .hash = hash,
                    .first = @intCast(first),
                    .count = 1,
                    .group = group,
                });
                return;
            },
            .shadow => |d| {
                const v = d.shadow;
                const rect: Rect = .{
                    .x = d.rect.x + v.offset[0] - v.spread,
                    .y = d.rect.y + v.offset[1] - v.spread,
                    .w = d.rect.w + 2 * v.spread,
                    .h = d.rect.h + 2 * v.spread,
                };
                if (rect.w <= 0 or rect.h <= 0) return;
                const slot = try s.put(.shadow, rect, 1);
                var radii = d.radii;
                for (&radii) |*r| r.* = @max(0, r.* + v.spread);
                slot.radii = toHalf(radii);
                slot.fill = pack(v.color);
                const soft_h: f16 = @floatCast(@max(0, v.blur));
                slot.soft = soft_h;
                if (d.ease) |e| if (tag != 0) try s.now.eased.append(s.gpa, .{
                    .tag = tag,
                    .slot = @intCast(s.now.instances.items.len - 1),
                    .item = @intCast(s.now.items.items.len),
                    .ease = e,
                });
                const local = widen(rect, @as(f32, soft_h) * 1.5 + 1);
                try s.now.items.append(s.gpa, .{
                    .bounds = if (plain) local else boundsOf(owner.world, local),
                    .hash = hash,
                    .first = @intCast(first),
                    .count = 1,
                    .group = group,
                });
                return;
            },
            .picture => |p| try s.picture(p),
            .glyphs => |g| {
                if (g.quads.len == 0) return;
                const colored = g.page & canvas.colored_page != 0;
                const place = canvas.placeOf(g.page);
                const V = @Vector(4, f32);
                const zero: V = @splat(0);
                const top: V = @splat(65535);
                const scale: V = @splat(65535.0 / @as(f32, @floatFromInt(zui.glyph_side)));
                var base: Instance = .{
                    .rect = undefined,
                    .fill = pack(g.color),
                    .layer = place.layer,
                    .kind = .mask,
                    .flags = if (colored) flag_colored else 0,
                    .transform = owner.frame,
                    .clip = owner.clip,
                    .opacity = @floatCast(std.math.clamp(owner.alpha, 0, 1)),
                    .tone = .{ byte(owner.tone[0]), byte(owner.tone[1]) },
                    .texture = place.texture,
                };
                try s.now.items.ensureUnusedCapacity(s.gpa, (g.quads.len + 65534) / 65535);
                const dst = try s.now.instances.addManyAsSlice(s.gpa, g.quads.len);
                var off: usize = 0;
                var part: u64 = 0;
                while (off < g.quads.len) : (part += 1) {
                    const count = @min(g.quads.len - off, 65535);
                    var min_x = std.math.inf(f32);
                    var min_y = min_x;
                    var max_x = -min_x;
                    var max_y = -min_x;
                    for (g.quads[off .. off + count], dst[off .. off + count]) |q, *slot| {
                        const r = q.dest;
                        const c = q.source;
                        min_x = @min(min_x, r.x);
                        min_y = @min(min_y, r.y);
                        max_x = @max(max_x, r.x + r.w);
                        max_y = @max(max_y, r.y + r.h);
                        base.rect = .{ r.x, r.y, r.w, r.h };
                        const uv = V{ c.x, c.y, c.x + c.w, c.y + c.h } * scale;
                        const clamped = @max(zero, @min(uv, top)) + @as(V, @splat(0.5));
                        base.source = @as(@Vector(4, u16), @intFromFloat(clamped));
                        slot.* = base;
                    }
                    const local: Rect = .{
                        .x = min_x - 1,
                        .y = min_y - 1,
                        .w = (max_x - min_x) + 2,
                        .h = (max_y - min_y) + 2,
                    };
                    const wide = if (plain) local else boundsOf(owner.world, local);
                    s.now.items.appendAssumeCapacity(.{
                        .bounds = wide,
                        .hash = hash +% part,
                        .first = @intCast(first + off),
                        .count = @intCast(count),
                        .group = group,
                    });
                    off += count;
                }
                return;
            },
            .path => |p| {
                const w = owner.world;
                const scale = [2]f32{
                    std.math.hypot(w[0], w[1]) * s.scale,
                    std.math.hypot(w[2], w[3]) * s.scale,
                };
                if (p.fill) |fill| if (try s.textures.path(p, scale, .fill, s.index)) |spot| {
                    try s.paint(try s.mask(spot, scale), fill);
                };
                if (p.stroke) |stroke| if (try s.textures.path(p, scale, .stroke, s.index)) |spot| {
                    (try s.mask(spot, scale)).fill = pack(stroke.color);
                };
            },
        }
        const added = s.now.instances.items[first..];
        if (added.len == 0) return;
        var box: ?Rect = null;
        for (added) |slot| {
            const local = widen(asRect(slot.rect), @as(f32, slot.soft) * 1.5 + 1);
            box = join(box, if (plain) local else boundsOf(owner.world, local));
        }
        try s.now.items.append(s.gpa, .{
            .bounds = box.?,
            .hash = hash,
            .first = @intCast(first),
            .count = @intCast(added.len),
            .group = group,
        });
    }

    fn picture(s: *Scene, p: @FieldType(zui.Item, "picture")) !void {
        const found = s.textures.picture(p.key, s.index) orelse return;
        if (!found.ready) return;
        const size = [2]f32{ @floatFromInt(found.width), @floatFromInt(found.height) };
        var rect = p.rect;
        var crop: Rect = .{ .w = size[0], .h = size[1] };
        const wide = p.rect.w / size[0];
        const high = p.rect.h / size[1];
        switch (p.fit) {
            .fill => {},
            .cover => {
                const ratio = @max(wide, high);
                crop.w = p.rect.w / ratio;
                crop.h = p.rect.h / ratio;
                crop.x = (size[0] - crop.w) / 2;
                crop.y = (size[1] - crop.h) / 2;
            },
            .contain => {
                const ratio = @min(wide, high);
                rect.w = size[0] * ratio;
                rect.h = size[1] * ratio;
                rect.x += (p.rect.w - rect.w) / 2;
                rect.y += (p.rect.h - rect.h) / 2;
            },
        }
        const slot = try s.put(.picture, rect, p.alpha);
        slot.radii = toHalf(p.radii);
        slot.texture = found.texture;
        slot.layer = found.layer;
        const tex_w: f32 = @floatFromInt(found.side);
        const tex_h: f32 = @floatFromInt(if (found.tex_h != 0) found.tex_h else found.side);
        slot.source = cornersRect(crop, tex_w, tex_h);
        if (p.flip_y) std.mem.swap(u16, &slot.source[1], &slot.source[3]);
    }

    fn put(s: *Scene, kind: Kind, rect: Rect, alpha: f32) !*Instance {
        const owner = s.now.node(s.stack.last() orelse none);
        const slot = try s.now.instances.addOne(s.gpa);
        slot.* = .{
            .rect = .{ rect.x, rect.y, rect.w, rect.h },
            .kind = kind,
            .transform = owner.frame,
            .clip = owner.clip,
            .opacity = @floatCast(std.math.clamp(alpha * owner.alpha, 0, 1)),
            .tone = .{ byte(owner.tone[0]), byte(owner.tone[1]) },
        };
        return slot;
    }

    fn mask(s: *Scene, spot: canvas.Spot, scale: [2]f32) !*Instance {
        const width: f32 = @floatFromInt(spot.width);
        const height: f32 = @floatFromInt(spot.height);
        const rect: Rect = .{
            .x = spot.origin[0] / scale[0],
            .y = spot.origin[1] / scale[1],
            .w = width / scale[0],
            .h = height / scale[1],
        };
        const slot = try s.put(.mask, rect, 1);
        slot.texture = spot.texture;
        slot.layer = spot.layer;
        const at = [2]f32{ @floatFromInt(spot.x), @floatFromInt(spot.y) };
        const source: Rect = .{ .x = at[0], .y = at[1], .w = width, .h = height };
        slot.source = corners(source, @floatFromInt(zui.glyph_side));
        return slot;
    }

    fn paint(s: *Scene, slot: *Instance, fill: zui.Fill) !void {
        const gradient = switch (fill) {
            .color => |c| {
                slot.fill = pack(c);
                return;
            },
            .gradient => |g| g,
        };
        var record: GradientRecord = switch (gradient) {
            .linear => |l| linear: {
                const a = l.angle_degrees * std.math.pi / 180;
                break :linear .{ .kind = 0, .params = .{ @sin(a), -@cos(a), 0, 0 } };
            },
            .radial => |r| .{
                .kind = 1,
                .params = .{ r.center[0], r.center[1], r.radius[0], r.radius[1] },
            },
        };
        const stops = switch (gradient) {
            inline else => |g| g.stops,
        };
        record.count = @intCast(@min(stops.len, record.colors.len));
        for (stops[0..record.count], 0..) |stop, at| {
            record.colors[at] = pack(stop.color);
            record.positions[at] = stop.position;
        }
        slot.fill = @intCast(s.now.gradients.items.len);
        slot.flags |= flag_gradient;
        try s.now.gradients.append(s.gpa, record);
    }
};

const root: Node = .{
    .tag = 0,
    .parent = none,
    .frame = none,
    .local = identity,
    .world = identity,
    .hash = 0,
    .clip = none,
    .alpha = 1,
    .tone = .{ 1, 1 },
    .fade = null,
    .depth = 0,
    .first = 0,
};

fn blend(g: Going, now_ns: u64) Instance {
    const t = g.track.at(now_ns).value[0];
    const h: f16 = @floatCast(t);
    var out = g.to;
    for (&out.rect, g.from.rect, g.to.rect) |*o, a, b| o.* = a + (b - a) * t;
    for (&out.radii, g.from.radii, g.to.radii) |*o, a, b| o.* = a + (b - a) * h;
    out.edge_width = g.from.edge_width + (g.to.edge_width - g.from.edge_width) * h;
    out.soft = g.from.soft + (g.to.soft - g.from.soft) * h;
    inline for (.{ "fill", "edge_color" }) |name| {
        var mixed: zui.Color = undefined;
        for (&mixed, 0..) |*channel, at| {
            const shift: u5 = @intCast(at * 8);
            const a: f32 = @floatFromInt((@field(g.from, name) >> shift) & 0xff);
            const b: f32 = @floatFromInt((@field(g.to, name) >> shift) & 0xff);
            channel.* = (a + (b - a) * t) / 255;
        }
        @field(out, name) = pack(mixed);
    }
    return out;
}

fn motionRecord(o: Owned, epoch_ns: u64, next: u16) MotionRecord {
    const t = o.track;
    const gap: i64 = @bitCast(t.start_ns -% epoch_ns);
    return .{
        .from = t.from,
        .velocity = t.velocity,
        .to = t.to,
        .start = @floatCast(@as(f64, @floatFromInt(gap)) / 1e9),
        .duration = t.duration_ms,
        .property = @backingInt(o.property),
        .curve = @backingInt(t.curve),
        .next = next,
        .cycle = @as(u32, t.repeat) | (@as(u32, @intFromBool(t.alternate)) << 16),
        .params = switch (t.curve) {
            .cubic => |c| c,
            .spring => |sp| .{ sp.stiffness, sp.damping, sp.mass, 0 },
            .decay => |d| .{ d.time_constant_ms, 0, 0, 0 },
        },
    };
}

fn hashOf(seed: u64, value: anytype) u64 {
    if (@TypeOf(value) == zui.Item) switch (value) {
        .box => |b| if (b.fill == .color and b.edge == null and b.ease == null) {
            const Key = extern struct { rect: [4]f32, radii: [4]f32, color: zui.Color };
            const key: Key = .{
                .rect = .{ b.rect.x, b.rect.y, b.rect.w, b.rect.h },
                .radii = b.radii,
                .color = b.fill.color,
            };
            return std.hash.Wyhash.hash(seed ^ 1, std.mem.asBytes(&key));
        },
        .glyphs => |g| {
            const Head = extern struct { page: u32, color: zui.Color };
            const head: Head = .{ .page = g.page, .color = g.color };
            var h = std.hash.Wyhash.init(seed ^ 2);
            h.update(std.mem.asBytes(&head));
            h.update(std.mem.sliceAsBytes(g.quads));
            return h.final();
        },
        else => {},
    };
    var h = std.hash.Wyhash.init(seed);
    feed(&h, value);
    return h.final();
}

inline fn flat(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .int, .float => @sizeOf(T) * 8 == @bitSizeOf(T),
        .array => |info| flat(info.child),
        .@"struct" => |info| {
            var size: usize = 0;
            inline for (info.field_types) |field| {
                if (!flat(field)) return false;
                size += @sizeOf(field);
            }
            return size == @sizeOf(T);
        },
        else => false,
    };
}

pub fn feed(h: *std.hash.Wyhash, value: anytype) void {
    if (comptime flat(@TypeOf(value))) return h.update(std.mem.asBytes(&value));
    switch (@typeInfo(@TypeOf(value))) {
        .void => {},
        .@"struct" => |info| inline for (info.field_names) |name| feed(h, @field(value, name)),
        .@"union" => switch (value) {
            inline else => |v, tag| {
                h.update(@tagName(tag));
                feed(h, v);
            },
        },
        .optional => if (value) |v| {
            h.update("1");
            feed(h, v);
        } else h.update("0"),
        .pointer => |ptr| if (ptr.size == .one) {
            feed(h, value.*);
        } else if (comptime flat(std.meta.Elem(@TypeOf(value)))) {
            h.update(std.mem.sliceAsBytes(value));
        } else for (value) |v| feed(h, v),
        .array => if (comptime flat(std.meta.Elem(@TypeOf(value)))) {
            h.update(std.mem.sliceAsBytes(&value));
        } else for (value) |v| feed(h, v),
        else => h.update(std.mem.asBytes(&value)),
    }
}

fn mul(a: [6]f32, b: [6]f32) [6]f32 {
    return .{
        a[0] * b[0] + a[2] * b[1],        a[1] * b[0] + a[3] * b[1],
        a[0] * b[2] + a[2] * b[3],        a[1] * b[2] + a[3] * b[3],
        a[0] * b[4] + a[2] * b[5] + a[4], a[1] * b[4] + a[3] * b[5] + a[5],
    };
}

fn invert(m: [6]f32) [6]f32 {
    const det = m[0] * m[3] - m[1] * m[2];
    if (det == 0) return identity;
    const d = 1 / det;
    return .{
        m[3] * d,                        -m[1] * d,                       -m[2] * d, m[0] * d,
        (m[2] * m[5] - m[3] * m[4]) * d, (m[1] * m[4] - m[0] * m[5]) * d,
    };
}

fn apply(m: [6]f32, p: [2]f32) [2]f32 {
    return .{ m[0] * p[0] + m[2] * p[1] + m[4], m[1] * p[0] + m[3] * p[1] + m[5] };
}

fn boundsOf(m: [6]f32, r: Rect) Rect {
    if (m[1] == 0 and m[2] == 0) {
        const a = apply(m, .{ r.x, r.y });
        const b = apply(m, .{ r.x + r.w, r.y + r.h });
        const size = [2]f32{ @abs(b[0] - a[0]), @abs(b[1] - a[1]) };
        return .{ .x = @min(a[0], b[0]), .y = @min(a[1], b[1]), .w = size[0], .h = size[1] };
    }
    var low = [2]f32{ std.math.inf(f32), std.math.inf(f32) };
    var high = [2]f32{ -std.math.inf(f32), -std.math.inf(f32) };
    for ([4][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |c| {
        const p = apply(m, .{ r.x + c[0] * r.w, r.y + c[1] * r.h });
        for (0..2) |axis| {
            low[axis] = @min(low[axis], p[axis]);
            high[axis] = @max(high[axis], p[axis]);
        }
    }
    return .{ .x = low[0], .y = low[1], .w = high[0] - low[0], .h = high[1] - low[1] };
}

fn join(a: ?Rect, b: Rect) Rect {
    const r = a orelse return b;
    const x = @min(r.x, b.x);
    const y = @min(r.y, b.y);
    const w = @max(r.x + r.w, b.x + b.w) - x;
    return .{ .x = x, .y = y, .w = w, .h = @max(r.y + r.h, b.y + b.h) - y };
}

fn asRect(r: [4]f32) Rect {
    return .{ .x = r[0], .y = r[1], .w = r[2], .h = r[3] };
}

pub fn widen(r: Rect, by: f32) Rect {
    return .{ .x = r.x - by, .y = r.y - by, .w = r.w + 2 * by, .h = r.h + 2 * by };
}

fn meets(a: Rect, b: Rect) bool {
    return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h;
}

fn shown(nodes: []const Node, e: Entry) ?Rect {
    if (e.group == none) return e.bounds;
    const n = nodes[e.group];
    const r = if (std.meta.eql(n.delta, identity)) e.bounds else boundsOf(n.delta, e.bounds);
    const m = n.mask orelse return r;
    const cut = r.overlap(m);
    return if (cut.w > 0 and cut.h > 0) cut else null;
}

pub fn touches(r: Rect, areas: []const Rect) bool {
    for (areas) |area| if (meets(r, area)) return true;
    return false;
}

fn pack(c: zui.Color) u32 {
    var out: u32 = 0;
    for (c, 0..) |channel, at| {
        const value: u32 = @intFromFloat(@round(std.math.clamp(channel, 0, 1) * 255));
        out |= value << @intCast(at * 8);
    }
    return out;
}

fn byte(value: f32) u8 {
    return @intFromFloat(@min(255, @round(std.math.clamp(value, 0, 2) * 128)));
}

fn toHalf(v: [4]f32) [4]f16 {
    return .{ @floatCast(v[0]), @floatCast(v[1]), @floatCast(v[2]), @floatCast(v[3]) };
}

fn corners(r: Rect, side: f32) [4]u16 {
    return cornersRect(r, side, side);
}

fn cornersRect(r: Rect, width: f32, height: f32) [4]u16 {
    const edges = [4]f32{ r.x / width, r.y / height, (r.x + r.w) / width, (r.y + r.h) / height };
    var out: [4]u16 = undefined;
    for (&out, edges) |*o, e| o.* = @intFromFloat(@round(std.math.clamp(e, 0, 1) * 65535));
    return out;
}

const testing = std.testing;
const ms = std.time.ns_per_ms;

const Bench = struct {
    textures: canvas.Textures,
    scene: Scene,

    fn open(b: *Bench) !void {
        b.textures = try canvas.Textures.init(testing.allocator);
        b.scene = Scene.init(testing.allocator, &b.textures, 0);
    }

    fn close(b: *Bench) void {
        b.scene.deinit();
        b.textures.deinit();
    }
};

fn square(x: f32, red: f32) zui.Item {
    const rect: Rect = .{ .x = x, .w = 10, .h = 10 };
    return .{ .box = .{ .rect = rect, .fill = .{ .color = .{ red, 0, 0, 1 } } } };
}

test "the instances and the records keep their sizes and field offsets" {
    const instance = .{
        .{ "rect", 0 },        .{ "radii", 16 }, .{ "fill", 24 },      .{ "edge_color", 28 },
        .{ "edge_width", 32 }, .{ "soft", 34 },  .{ "source", 36 },    .{ "layer", 44 },
        .{ "kind", 46 },       .{ "flags", 47 }, .{ "transform", 48 }, .{ "clip", 50 },
        .{ "opacity", 52 },    .{ "tone", 54 },  .{ "texture", 56 },
    };
    inline for (instance) |field| try testing.expectEqual(field[1], @offsetOf(Instance, field[0]));
    const sizes = .{ .{ Instance, 64 }, .{ TransformRecord, 32 }, .{ ClipRecord, 32 } } ++
        .{ .{ GradientRecord, 96 }, .{ MotionRecord, 64 } };
    inline for (sizes) |size| try testing.expectEqual(size[1], @sizeOf(size[0]));
    try testing.expectEqual(24, @offsetOf(TransformRecord, "parent"));
    try testing.expectEqual(26, @offsetOf(TransformRecord, "motion"));
    try testing.expectEqual(20, @offsetOf(ClipRecord, "transform"));
    try testing.expectEqual(22, @offsetOf(ClipRecord, "parent"));
    try testing.expectEqual(16, @offsetOf(GradientRecord, "params"));
    try testing.expectEqual(32, @offsetOf(GradientRecord, "colors"));
    try testing.expectEqual(64, @offsetOf(GradientRecord, "positions"));
    try testing.expectEqual(32, @offsetOf(MotionRecord, "start"));
    try testing.expectEqual(40, @offsetOf(MotionRecord, "property"));
    try testing.expectEqual(42, @offsetOf(MotionRecord, "next"));
    try testing.expectEqual(48, @offsetOf(MotionRecord, "params"));
}

test "a rebuild with one changed item damages only its rectangle" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    for (0..2) |round| {
        s.begin();
        for (0..3) |at| {
            const red: f32 = if (round == 1 and at == 1) 1 else 0.5;
            s.item(1, square(@as(f32, @floatFromInt(at)) * 20, red));
        }
        s.end();
        if (round == 0) s.damage.clearRetainingCapacity();
    }
    try testing.expect(s.damage.items.len > 0);
    for (s.damage.items) |r| try testing.expectEqual(Rect{ .x = 19, .y = -1, .w = 12, .h = 12 }, r);
}

fn slide(s: *Scene) !void {
    s.begin();
    s.push(7, .{});
    s.item(3, square(0, 1));
    s.pop();
    s.end();
    _ = s.advance(0);
    s.damage.clearRetainingCapacity();
    const move: zui.Motion = .{
        .property = .translation,
        .to = .{ 100, 0 },
        .duration_ms = 100,
        .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
    };
    try s.animate(7, move, 0);
}

fn expectMoved(s: *Scene, now: u64, active: bool, lefts: []const f32) !void {
    try testing.expectEqual(active, s.advance(now));
    try testing.expectEqual(lefts.len, s.damage.items.len);
    for (lefts, s.damage.items) |left, r| try testing.expectApproxEqAbs(left, r.x, 0.01);
    s.damage.clearRetainingCapacity();
}

test "an animate which cannot keep its track returns the error and adds no track" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(7, .{});
    s.item(3, square(0, 1));
    s.pop();
    s.end();
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    s.gpa = failing.allocator();
    defer s.gpa = testing.allocator;
    const move: zui.Motion = .{
        .property = .translation,
        .to = .{ 100, 0 },
        .duration_ms = 100,
        .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
    };
    try testing.expectError(error.OutOfMemory, s.animate(7, move, 0));
    try testing.expectEqual(0, s.owned.items.len);
}

test "a group motion damages its last and its new box and nothing after its end" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    try slide(&b.scene);
    try expectMoved(&b.scene, 50 * ms, true, &.{ -1, 49 });
    try expectMoved(&b.scene, 100 * ms, false, &.{ 49, 99 });
    try expectMoved(&b.scene, 150 * ms, false, &.{});
}

test "a slide back to the rest value damages its final frame" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    try slide(s);
    try expectMoved(s, 100 * ms, false, &.{ -1, 99 });
    const curve: zui.Curve = .{ .cubic = .{ 0, 0, 1, 1 } };
    const home: zui.Motion = .{
        .property = .translation,
        .to = .{ 0, 0 },
        .duration_ms = 100,
        .curve = curve,
    };
    try s.animate(7, home, s.now_ns);
    try expectMoved(s, 150 * ms, true, &.{ 99, 49 });
    try expectMoved(s, 200 * ms, false, &.{ 49, -1 });
    try expectMoved(s, 250 * ms, false, &.{});
    try testing.expectEqual(0, s.owned.items.len);
}

test "a motion with a start value begins there and keeps the velocity" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    try slide(s);
    const curve: zui.Curve = .{ .cubic = .{ 0, 0, 1, 1 } };
    const back: zui.Motion = .{
        .property = .translation,
        .to = .{ 0, 0 },
        .duration_ms = 100,
        .curve = curve,
        .from = .{ 40, 0 },
    };
    try s.animate(7, back, 50 * ms);
    try expectMoved(s, 100 * ms, true, &.{ -1, 19 });
    try expectMoved(s, 150 * ms, false, &.{ 19, -1 });
}

test "a newly pushed group accepts its entrance motion before end" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(42, .{});
    s.item(1, square(0, 1));
    try s.animate(42, .{
        .property = .opacity,
        .from = .{ 0, 0 },
        .to = .{ 1, 1 },
        .duration_ms = 100,
        .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
    }, 0);
    s.pop();
    s.end();
    try testing.expectEqual(1, s.owned.items.len);
    try testing.expectApproxEqAbs(@as(f32, 0), s.now.nodes.items[0].shade, 0.001);
    try testing.expect(s.advance(50 * ms));
    try testing.expectApproxEqAbs(@as(f32, 0.5), s.now.nodes.items[0].shade, 0.001);
}

test "an empty fade group does not hide the item after it" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(0, .{ .fade = .{ 4, 4, 4, 4 } });
    s.pop();
    s.item(1, square(0, 1));
    s.end();
    var out: std.ArrayList(Step) = .empty;
    defer out.deinit(testing.allocator);
    try s.steps(.{ .w = 100, .h = 100 }, null, &out);
    try testing.expectEqual(2, out.items.len);
    try testing.expectEqual(0, out.items[0].layer);
    const draw = out.items[1].draw;
    try testing.expectEqual([2]u32{ 0, 1 }, [2]u32{ draw.first, draw.count });
}

test "without layers each damage rectangle gets one draw" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    for (0..10) |at| s.item(0, square(@as(f32, @floatFromInt(at)) * 20, 1));
    s.end();
    var out: std.ArrayList(Step) = .empty;
    defer out.deinit(testing.allocator);
    const areas = [_]Rect{ .{ .x = 25, .w = 30, .h = 10 }, .{ .x = 150, .w = 100, .h = 10 } };
    const draws = [_][2]u32{ .{ 1, 2 }, .{ 7, 3 } };
    for (areas, draws) |area, draw| {
        out.clearRetainingCapacity();
        try s.steps(area, null, &out);
        try testing.expectEqual(1, out.items.len);
        try testing.expectEqual(draw, [2]u32{ out.items[0].draw.first, out.items[0].draw.count });
    }
}

fn painted(s: *Scene, red: f32, x: f32) void {
    var item = square(x, red);
    item.box.ease = .{ .duration_ms = 100, .curve = .{ .cubic = .{ 0, 0, 1, 1 } } };
    s.begin();
    s.item(5, item);
    s.end();
}

test "an eased box goes from its last color and place to the new ones" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    painted(s, 0, 0);
    _ = s.advance(0);
    painted(s, 1, 20);
    try testing.expectEqual(1, s.going.items.len);
    try testing.expectEqual(@as(f32, 0), s.now.instances.items[0].rect[0]);
    s.damage.clearRetainingCapacity();
    try testing.expect(s.advance(50 * ms));
    const half = s.now.instances.items[0];
    try testing.expectApproxEqAbs(@as(f32, 10), half.rect[0], 0.01);
    try testing.expectEqual(@as(u32, 128), half.fill & 0xff);
    try testing.expect(s.damage.items.len > 0);
    try testing.expect(!s.advance(100 * ms));
    try testing.expectEqual(@as(f32, 20), s.now.instances.items[0].rect[0]);
    try testing.expectEqual(0, s.going.items.len);
}

test "an ease cut off on the way starts again from the shown value" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    painted(s, 0, 0);
    _ = s.advance(0);
    painted(s, 0, 20);
    _ = s.advance(50 * ms);
    painted(s, 0, 0);
    try testing.expectApproxEqAbs(@as(f32, 10), s.going.items[0].from.rect[0], 0.01);
}

test "a shadow and a box under one tag each ease from their own last value" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const ease: zui.Ease = .{ .duration_ms = 100, .curve = .{ .cubic = .{ 0, 0, 1, 1 } } };
    const rect: Rect = .{ .w = 10, .h = 10 };
    for ([_]f32{ 0, 1 }) |red| {
        const color: zui.Color = .{ red, 0, 0, 1 };
        const shade: zui.Shadow = .{ .color = color, .offset = .{ 0, 2 }, .blur = 4, .spread = 0 };
        s.begin();
        s.item(5, .{ .shadow = .{ .rect = rect, .shadow = shade, .ease = ease } });
        s.item(5, .{ .box = .{ .rect = rect, .fill = .{ .color = color }, .ease = ease } });
        s.end();
        _ = s.advance(0);
    }
    try testing.expectEqual(2, s.going.items.len);
    try testing.expect(s.going.items[0].from.kind != s.going.items[1].from.kind);
}

const fade_out: zui.Motion = .{
    .property = .opacity,
    .to = .{ 0, 0 },
    .duration_ms = 100,
    .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
};

fn fading(s: *Scene, present: bool) void {
    s.begin();
    if (present) {
        s.push(7, .{ .exit = fade_out });
        s.item(3, square(0, 1));
        s.pop();
    }
    s.item(4, square(40, 1));
    s.end();
}

test "a group with an exit motion stays drawn until its exit ends and then goes" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    fading(s, true);
    _ = s.advance(0);
    fading(s, false);
    try testing.expectEqual(1, s.now.nodes.items.len);
    try testing.expect(s.now.nodes.items[0].leaving);
    try testing.expectEqual(2, s.now.instances.items.len);
    try testing.expectEqual(1, s.owned.items.len);
    try testing.expect(s.advance(50 * ms));
    try testing.expectEqual(1, s.now.nodes.items.len);
    fading(s, false);
    try testing.expectEqual(1, s.now.nodes.items.len);
    s.damage.clearRetainingCapacity();
    _ = s.advance(100 * ms);
    try testing.expectEqual(0, s.now.nodes.items.len);
    try testing.expectEqual(1, s.now.instances.items.len);
    try testing.expect(s.damage.items.len > 0);
    try testing.expectEqual(0, s.owned.items.len);
}

test "a group that comes back cancels its exit" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    fading(s, true);
    _ = s.advance(0);
    fading(s, false);
    fading(s, true);
    try testing.expectEqual(1, s.now.nodes.items.len);
    try testing.expect(!s.now.nodes.items[0].leaving);
}

test "a leaving group keeps the place of an outer clip without a transform" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    for ([_]bool{ true, false }) |present| {
        s.begin();
        s.push(0, .{ .clip = .{ .rect = .{ .x = 5, .y = 5, .w = 20, .h = 20 } } });
        if (present) {
            s.push(7, .{ .transform = .{ 1, 0, 0, 1, 30, 40 }, .exit = fade_out });
            s.item(3, square(0, 1));
            s.pop();
        }
        s.pop();
        s.end();
        try testing.expectEqual(none, s.now.clips.items[0].transform);
    }
    try testing.expect(!s.failed);
    try testing.expect(s.now.nodes.items[1].leaving);
    const held = s.now.clips.items[s.now.instances.items[0].clip];
    try testing.expectEqual(1, held.transform);
    try testing.expectEqual([4]f32{ -25, -35, 20, 20 }, held.rect);
}

test "a backdrop blur group emits a backdrop step before its own items and for empty groups" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.item(1, square(0, 1));
    const glass: zui.Clip = .{ .rect = .{ .x = 5, .y = 5, .w = 40, .h = 40 }, .radius = 8 };
    s.push(0, .{ .clip = glass, .backdrop_blur = 16 });
    s.item(2, square(10, 0.5));
    s.pop();
    s.push(0, .{ .clip = .{ .rect = .{ .x = 60, .y = 5, .w = 20, .h = 20 } }, .backdrop_blur = 8 });
    s.pop();
    s.end();
    var out: std.ArrayList(Step) = .empty;
    defer out.deinit(testing.allocator);
    try s.steps(.{ .w = 100, .h = 100 }, null, &out);
    try testing.expectEqual(4, out.items.len);
    try testing.expect(out.items[0] == .draw);
    try testing.expectEqual(@as(u16, 0), out.items[1].backdrop);
    try testing.expect(out.items[2] == .draw);
    try testing.expectEqual(@as(u16, 1), out.items[3].backdrop);
}

test "a blurred group draws through its own layer" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(0, .{ .blur = 8 });
    s.item(1, square(0, 1));
    s.pop();
    s.end();
    var out: std.ArrayList(Step) = .empty;
    defer out.deinit(testing.allocator);
    try s.steps(.{ .w = 100, .h = 100 }, null, &out);
    try testing.expectEqual(1, out.items.len);
    try testing.expectEqual(0, out.items[0].layer);
    try testing.expectEqual(1, s.now.nodes.items[0].depth);
    try testing.expect(!s.keeps);
    const first = s.now.nodes.items[0].content;
    try testing.expect(first != 0);
    s.begin();
    s.push(0, .{ .blur = 8 });
    s.item(1, square(4, 1));
    s.pop();
    s.end();
    try testing.expect(s.now.nodes.items[0].content != first);
}

test "a layer box is cut by every clip and takes the radius of the clip that bounds it" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(0, .{ .blur = 8 });
    s.item(1, square(0, 1));
    s.pop();
    s.push(0, .{ .clip = .{ .rect = .{ .x = 10, .y = 10, .w = 40, .h = 40 }, .radius = 8 } });
    const groups = [_]zui.Group{
        .{ .blur = 24, .clip = .{ .rect = .{ .y = 20, .w = 100, .h = 20 } } },
        .{ .blur = 24 },
        .{ .blur = 24, .clip = .{ .rect = .{ .x = 20, .y = 20, .w = 20, .h = 20 }, .radius = 6 } },
        .{ .blur = 24, .clip = .{ .rect = .{ .w = 100, .h = 100 }, .radius = 12 } },
    };
    for (groups, 2..) |g, tag| {
        s.push(0, g);
        s.item(@intCast(tag), square(0, 1));
        s.pop();
    }
    s.pop();
    s.end();
    try testing.expect(!s.failed);
    try testing.expect(s.clipped(0) == null);
    const want = [_]zui.Clip{
        .{ .rect = .{ .x = 10, .y = 20, .w = 40, .h = 20 } },
        .{ .rect = .{ .x = 10, .y = 10, .w = 40, .h = 40 }, .radius = 8 },
        .{ .rect = .{ .x = 20, .y = 20, .w = 20, .h = 20 }, .radius = 6 },
        .{ .rect = .{ .x = 10, .y = 10, .w = 40, .h = 40 }, .radius = 8 },
    };
    for (want, 2..) |k, at| try testing.expectEqual(k, s.clipped(@intCast(at)).?);
    var out: std.ArrayList(Step) = .empty;
    defer out.deinit(testing.allocator);
    try s.steps(.{ .x = 60, .w = 40, .h = 100 }, null, &out);
    for (out.items) |step| try testing.expect(step != .layer or step.layer == 0);
}

test "a tone motion tints the group and its children on the GPU chain and goes at rest" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(7, .{});
    s.push(0, .{ .tone = .{ 0.5, 1 } });
    s.item(3, square(0, 1));
    s.pop();
    s.pop();
    s.end();
    _ = s.advance(0);
    s.damage.clearRetainingCapacity();
    var lit: zui.Motion = .{
        .property = .tone,
        .to = .{ 1, 1.25 },
        .duration_ms = 100,
        .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
    };
    try s.animate(7, lit, 0);
    try testing.expect(s.advance(50 * ms));
    const nodes = s.now.nodes.items;
    try testing.expectApproxEqAbs(@as(f32, 1.125), nodes[0].hue[1], 0.001);
    try testing.expectEqual(nodes[0].hue, nodes[1].hue);
    try testing.expectEqual(2, s.damage.items.len);
    s.damage.clearRetainingCapacity();
    try testing.expect(!s.advance(100 * ms));
    try testing.expectApproxEqAbs(@as(f32, 1.25), nodes[0].hue[1], 0.001);
    var transforms: std.ArrayList(TransformRecord) = .empty;
    defer transforms.deinit(testing.allocator);
    var motions: std.ArrayList(MotionRecord) = .empty;
    defer motions.deinit(testing.allocator);
    try s.records(0, &transforms, &motions);
    try testing.expectEqual(1, motions.items.len);
    try testing.expectEqual(@backingInt(zui.Property.tone), motions.items[0].property);
    try testing.expectEqual(0, transforms.items[0].motion);
    lit.to = .{ 1, 1 };
    try s.animate(7, lit, 100 * ms);
    try testing.expect(!s.advance(200 * ms));
    try testing.expectEqual(0, s.owned.items.len);
    try testing.expectEqual([2]f32{ 1, 1 }, nodes[1].hue);
}

test "a layer key holds while the group is still and changes with its content" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const box = [4]i32{ 0, 0, 100, 100 };
    var keys: [4]u64 = undefined;
    for (&keys, [_]f32{ 0, 0, 4, 4 }, [_]f32{ 8, 8, 8, 4 }) |*key, x, blur| {
        s.begin();
        s.push(7, .{ .blur = blur });
        s.item(1, square(x, 1));
        s.pop();
        s.end();
        _ = s.advance(0);
        key.* = s.layerKey(0, box);
    }
    try testing.expect(keys[0] != 0);
    try testing.expectEqual(keys[0], keys[1]);
    try testing.expect(keys[2] != keys[1]);
    try testing.expect(keys[3] != keys[2]);
    try testing.expect(s.layerKey(0, .{ 0, 0, 50, 100 }) != keys[3]);
    const fade: zui.Motion = .{
        .property = .opacity,
        .to = .{ 0.5, 0 },
        .duration_ms = 100,
        .curve = .{ .cubic = .{ 0, 0, 1, 1 } },
    };
    try s.animate(7, fade, 0);
    try testing.expect(s.advance(50 * ms));
    try testing.expectEqual(0, s.layerKey(0, box));
    _ = s.advance(100 * ms);
    try testing.expect(s.layerKey(0, box) != 0);
}

test "steps skips off-area and clipped groups and splits draws around them" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(0, .{});
    s.item(1, square(200, 1));
    s.pop();
    s.push(0, .{ .clip = .{ .rect = .{ .x = 200, .w = 20, .h = 20 } } });
    s.item(2, square(0, 1));
    s.pop();
    s.end();
    var out: std.ArrayList(Step) = .empty;
    defer out.deinit(testing.allocator);
    try s.steps(.{ .w = 50, .h = 50 }, null, &out);
    try testing.expectEqual(0, out.items.len);
    s.begin();
    s.item(1, square(0, 1));
    s.push(0, .{});
    s.item(2, square(200, 1));
    s.pop();
    s.item(3, square(10, 1));
    s.push(0, .{ .clip = .{ .rect = .{ .x = 200, .w = 20, .h = 20 } } });
    s.item(4, square(15, 1));
    s.pop();
    s.item(5, square(20, 1));
    s.end();
    out.clearRetainingCapacity();
    try s.steps(.{ .w = 50, .h = 50 }, null, &out);
    try testing.expectEqual(3, out.items.len);
    const got = [3][2]u32{
        .{ out.items[0].draw.first, out.items[0].draw.count },
        .{ out.items[1].draw.first, out.items[1].draw.count },
        .{ out.items[2].draw.first, out.items[2].draw.count },
    };
    try testing.expectEqual([3][2]u32{ .{ 0, 1 }, .{ 2, 1 }, .{ 4, 1 } }, got);
}

test "advance clips group motion damage to an outer stationary clip" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.push(0, .{ .clip = .{ .rect = .{ .w = 50, .h = 50 } } });
    s.push(7, .{});
    s.item(3, square(40, 1));
    s.pop();
    s.pop();
    s.end();
    _ = s.advance(0);
    s.damage.clearRetainingCapacity();
    const curve: zui.Curve = .{ .cubic = .{ 0, 0, 1, 1 } };
    const go: zui.Motion = .{
        .property = .translation,
        .to = .{ 5, 0 },
        .duration_ms = 100,
        .curve = curve,
    };
    try s.animate(7, go, 0);
    try testing.expect(!s.advance(100 * ms));
    try testing.expectEqual(2, s.damage.items.len);
    try testing.expectEqual(Rect{ .x = 39, .y = 0, .w = 11, .h = 11 }, s.damage.items[0]);
    try testing.expectEqual(Rect{ .x = 44, .y = 0, .w = 6, .h = 11 }, s.damage.items[1]);
    s.damage.clearRetainingCapacity();
    const out: zui.Motion = .{
        .property = .translation,
        .from = .{ 60, 0 },
        .to = .{ 100, 0 },
        .duration_ms = 100,
        .curve = curve,
    };
    try s.animate(7, out, 100 * ms);
    try testing.expect(s.advance(150 * ms));
    try testing.expectEqual(1, s.damage.items.len);
    s.damage.clearRetainingCapacity();
    try testing.expect(!s.advance(200 * ms));
    try testing.expectEqual(0, s.damage.items.len);
}

test "multi-quad glyphs span one entry, decouple later eased items, and keep leaving" {
    try testing.expectEqual(32, @sizeOf(Entry));
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const quads = [_]zui.Quad{
        .{ .dest = .{ .x = 10, .y = 10, .w = 8, .h = 8 }, .source = .{ .w = 8, .h = 8 } },
        .{ .dest = .{ .x = 20, .y = 12, .w = 8, .h = 10 }, .source = .{ .x = 8, .w = 8, .h = 10 } },
        .{ .dest = .{ .x = 30, .y = 8, .w = 8, .h = 12 }, .source = .{ .x = 16, .w = 8, .h = 12 } },
    };
    const white: zui.Color = .{ 1, 1, 1, 1 };
    const glyphs: zui.Item = .{ .glyphs = .{ .page = 0, .quads = &quads, .color = white } };
    const ease: zui.Ease = .{ .duration_ms = 100, .curve = .{ .cubic = .{ 0, 0, 1, 1 } } };
    var box0 = square(100, 0);
    box0.box.ease = ease;
    s.begin();
    s.push(7, .{ .exit = fade_out });
    s.item(1, glyphs);
    s.pop();
    s.item(5, box0);
    s.end();
    _ = s.advance(0);
    try testing.expectEqual(4, s.now.instances.items.len);
    try testing.expectEqual(2, s.now.items.items.len);
    try testing.expectEqual(Rect{ .x = 9, .y = 7, .w = 30, .h = 16 }, s.now.items.items[0].bounds);
    try testing.expectEqual([4]u16{ 512, 0, 1024, 640 }, s.now.instances.items[1].source);
    var box1 = square(120, 1);
    box1.box.ease = ease;
    s.begin();
    s.item(2, .{ .glyphs = .{ .page = 0, .quads = quads[0..2], .color = .{ 1, 1, 1, 1 } } });
    s.item(5, box1);
    s.end();
    try testing.expectEqual(6, s.now.instances.items.len);
    try testing.expectEqual(3, s.now.items.items.len);
    try testing.expectEqual(1, s.going.items.len);
    try testing.expectEqual(@as(f32, 100), s.now.instances.items[2].rect[0]);
    try testing.expectEqual(@as(u32, 3), s.now.items.items[2].first);
    try testing.expectEqual(@as(u16, 3), s.now.items.items[2].count);
    var out: std.ArrayList(Step) = .empty;
    defer out.deinit(testing.allocator);
    try s.steps(.{ .w = 150, .h = 50 }, null, &out);
    try testing.expectEqual(1, out.items.len);
    try testing.expectEqual(Step{ .draw = .{ .first = 0, .count = 6 } }, out.items[0]);
    try testing.expect(s.advance(50 * ms));
    try testing.expectApproxEqAbs(@as(f32, 110), s.now.instances.items[2].rect[0], 0.01);
    try testing.expect(!s.advance(100 * ms));
    try testing.expectApproxEqAbs(@as(f32, 120), s.now.instances.items[2].rect[0], 0.01);
    try testing.expectEqual(0, s.now.nodes.items.len);
    try testing.expectEqual(3, s.now.instances.items.len);
    try testing.expectEqual(2, s.now.items.items.len);
    out.clearRetainingCapacity();
    try s.steps(.{ .w = 150, .h = 50 }, null, &out);
    try testing.expectEqual(1, out.items.len);
    try testing.expectEqual(Step{ .draw = .{ .first = 0, .count = 3 } }, out.items[0]);
}

test "steps skips off-area 64-entry chunks and splits draws even after upload clears instances" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    const quads = [_]zui.Quad{
        .{ .dest = .{ .w = 8, .h = 8 }, .source = .{ .w = 8, .h = 8 } },
        .{ .dest = .{ .x = 8, .w = 8, .h = 8 }, .source = .{ .w = 8, .h = 8 } },
        .{ .dest = .{ .x = 16, .w = 4, .h = 8 }, .source = .{ .w = 4, .h = 8 } },
    };
    s.begin();
    s.push(0, .{});
    s.item(1, .{ .glyphs = .{ .page = 0, .quads = &quads, .color = .{ 1, 1, 1, 1 } } });
    for (1..64) |_| s.item(0, square(0, 1));
    for (0..64) |_| s.item(0, square(200, 1));
    for (0..64) |_| s.item(0, square(10, 1));
    s.pop();
    s.end();
    try testing.expectEqual(3, s.now.chunks.items.len);
    s.now.instances.clearRetainingCapacity();
    var out: std.ArrayList(Step) = .empty;
    defer out.deinit(testing.allocator);
    try s.steps(.{ .w = 50, .h = 50 }, null, &out);
    try testing.expectEqual(2, out.items.len);
    const got = [2][2]u32{
        .{ out.items[0].draw.first, out.items[0].draw.count },
        .{ out.items[1].draw.first, out.items[1].draw.count },
    };
    try testing.expectEqual([2][2]u32{ .{ 0, 66 }, .{ 130, 64 } }, got);
    out.clearRetainingCapacity();
    try s.steps(.{ .x = 200, .w = 50, .h = 50 }, null, &out);
    try testing.expectEqual(1, out.items.len);
    try testing.expectEqual(Step{ .draw = .{ .first = 66, .count = 64 } }, out.items[0]);
}

test "compare clips offscreen diffs outside a clip and coalesces over eight damage rects" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    for ([_][2]f32{ .{ 100, 0.2 }, .{ 120, 0.8 } }) |pair| {
        s.begin();
        s.push(0, .{ .clip = .{ .rect = .{ .w = 50, .h = 50 } } });
        s.item(1, square(pair[0], pair[1]));
        s.pop();
        s.end();
        if (pair[1] < 0.5) s.damage.clearRetainingCapacity();
    }
    try testing.expectEqual(0, s.damage.items.len);
    s.begin();
    s.push(0, .{ .clip = .{ .rect = .{ .w = 50, .h = 50 } } });
    s.item(1, square(45, 1));
    s.pop();
    s.end();
    try testing.expectEqual(1, s.damage.items.len);
    try testing.expectEqual(Rect{ .x = 44, .y = 0, .w = 6, .h = 11 }, s.damage.items[0]);
    s.damage.clearRetainingCapacity();
    for ([_]f32{ 0.2, 0.8 }) |red| {
        s.begin();
        for (0..12) |at| s.item(1, square(@as(f32, @floatFromInt(at)) * 20, red));
        s.end();
        if (red < 0.5) s.damage.clearRetainingCapacity();
    }
    try testing.expectEqual(9, s.damage.items.len);
    try testing.expectEqual(Rect{ .x = 79, .y = -1, .w = 152, .h = 12 }, s.damage.items[8]);
}

test "sent tracks 256-instance pages and advance clears only eased slots without setting fresh" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    s.end();
    try testing.expectEqual(0, s.sent.items.len);
    const ease: zui.Ease = .{ .duration_ms = 100, .curve = .{ .cubic = .{ 0, 0, 1, 1 } } };
    for ([_]f32{ 0, 20 }) |x| {
        s.begin();
        for (0..16384) |_| s.item(0, square(0, 0));
        var box = square(x, 1);
        box.box.ease = ease;
        s.item(5, box);
        s.end();
        try testing.expectEqualSlices(u64, &.{ 0, 0 }, s.sent.items);
        if (x == 0) _ = s.advance(0);
    }
    try testing.expectEqual(1, s.going.items.len);
    try testing.expectEqual(@as(u32, 16384), s.going.items[0].slot);
    s.fresh = false;
    @memset(s.sent.items, ~@as(u64, 0));
    try testing.expect(s.advance(50 * ms));
    try testing.expect(!s.fresh);
    try testing.expectEqualSlices(u64, &.{ ~@as(u64, 0), ~@as(u64, 1) }, s.sent.items);
}

test "dropLeft shrinks sent without zeroing retained pages or setting fresh" {
    var b: Bench = undefined;
    try b.open();
    defer b.close();
    const s = &b.scene;
    s.begin();
    for (0..16384) |_| s.item(0, square(0, 0));
    s.push(7, .{ .exit = fade_out });
    s.item(3, square(0, 1));
    s.pop();
    s.end();
    _ = s.advance(0);
    s.begin();
    for (0..16384) |_| s.item(0, square(0, 0));
    s.end();
    try testing.expectEqual(2, s.sent.items.len);
    s.fresh = false;
    s.sent.items[0] = 0x55;
    _ = s.advance(100 * ms);
    try testing.expect(!s.fresh);
    try testing.expectEqualSlices(u64, &.{0x55}, s.sent.items);
}
