// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const motion = @import("motion.zig");
const canvas = @import("canvas.zig");
const Allocator = std.mem.Allocator;
const Rect = zui.Rect;
const Tag = zui.Tag;

pub const none: u16 = 0xffff;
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

pub const Step = union(enum) {
    draw: struct { first: u32, count: u32 },
    layer: u16,
};

const Entry = struct { bounds: Rect, hash: u64, tag: Tag, group: u16, grow: f16 };

const Eased = struct { tag: Tag, slot: u32, ease: zui.Ease, to: Instance = undefined };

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

const Tail = struct { node: u16, instance: u32, gradient: u32, clip: u32 };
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
    depth: u8,
    first: u32,
    end: u32 = 0,
    bounds: ?Rect = null,
    image: u16 = none,
    exit: ?zui.Motion = null,
    leaving: bool = false,
    content: u64 = 0,

    pub fn box(n: Node) ?Rect {
        return boundsOf(mul(n.delta, n.world), n.area orelse return null);
    }

    pub fn layered(n: Node) bool {
        return n.fade != null or n.blur > 0;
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
    whole: bool = false,
    fresh: bool = false,
    moved: bool = false,
    failed: bool = false,
    keeps: bool = false,
    going: std.ArrayList(Going) = .empty,
    passing: std.ArrayList(Going) = .empty,
    tail: ?Tail = null,

    pub fn init(gpa: Allocator, textures: *canvas.Textures, index: u5) Scene {
        return .{ .gpa = gpa, .textures = textures, .index = index };
    }

    pub fn deinit(s: *Scene) void {
        s.now.deinit(s.gpa);
        s.before.deinit(s.gpa);
        inline for (.{ &s.owned, &s.stack, &s.damage }) |list| list.deinit(s.gpa);
        s.going.deinit(s.gpa);
        s.passing.deinit(s.gpa);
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
        s.now.nodes.items[group].end = @intCast(s.now.instances.items.len);
    }

    pub fn end(s: *Scene) void {
        while (s.stack.items.len > 0) s.pop();
        for (s.now.nodes.items) |n| if (n.tag != 0) s.now.tags.append(s.gpa, n.tag) catch {
            s.failed = true;
            break;
        };
        built: {
            if (s.failed) break :built;
            s.passing.clearRetainingCapacity();
            s.passing.ensureTotalCapacity(s.gpa, s.now.eased.items.len) catch {
                s.failed = true;
                break :built;
            };
            std.mem.sortUnstable(Tag, s.now.tags.items, {}, std.sort.asc(Tag));
            s.keepLeaving() catch {
                s.failed = true;
                break :built;
            };
            const nodes = s.now.nodes.items;
            for (s.now.items.items) |e| {
                if (e.group == none) continue;
                const box = &nodes[e.group].bounds;
                box.* = join(box.*, widen(e.bounds, e.grow));
            }
            var reverse = std.mem.reverseIterator(nodes);
            while (reverse.next()) |n| {
                if (n.parent == none) continue;
                if (n.bounds) |b| nodes[n.parent].bounds = join(nodes[n.parent].bounds, b);
            }
            var kept: usize = 0;
            for (s.owned.items) |o| {
                if (!s.known(o.tag)) continue;
                s.owned.items[kept] = o;
                kept += 1;
            }
            s.owned.shrinkRetainingCapacity(kept);
            for (s.now.nodes.items) |*n| s.locate(n);
            if (s.diff) s.compare();
            s.ease();
            for (s.now.nodes.items) |*n| if (n.layered()) {
                const drawn = s.now.instances.items[n.first..n.end];
                n.content = std.hash.Wyhash.hash(n.hash, std.mem.sliceAsBytes(drawn));
            };
            s.keeps = s.now.eased.items.len > 0 or s.tail != null;
            for (s.now.nodes.items) |n| s.keeps = s.keeps or n.exit != null;
            s.fresh = true;
            s.moved = true;
            return;
        }
        std.mem.swap(Build, &s.now, &s.before);
        s.textures.builds[s.index] -= 1;
    }

    fn ease(s: *Scene) void {
        const list = s.now.eased.items;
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
            const entry = s.now.items.items[e.slot];
            const world = s.now.node(entry.group).world;
            const before = widen(boundsOf(world, asRect(from.rect)), entry.grow);
            const going_now: Going = .{
                .slot = e.slot,
                .order = @intCast(at),
                .from = from,
                .to = to,
                .track = .{
                    .curve = e.ease.curve,
                    .start_ns = s.now_ns,
                    .duration_ms = e.ease.duration_ms,
                    .from = .{ 0, 0 },
                    .to = .{ 1, 1 },
                },
                .area = join(before, widen(entry.bounds, entry.grow)),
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
            if (now.nodes.items.len + last - at >= none) return error.OutOfMemory;
            const base: u16 = @intCast(now.nodes.items.len);
            const shift: u32 = @intCast(now.instances.items.len);
            if (s.tail == null) s.tail = .{
                .node = base,
                .instance = shift,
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
                copy.depth = part.depth - floor;
                copy.bounds = null;
                copy.delta = identity;
                copy.leaving = index == at;
                copy.clip = none;
                if (index == at) copy.local = part.world;
                try now.nodes.append(s.gpa, copy);
            }
            for (old.instances.items[n.first..n.end], old.items.items[n.first..n.end]) |one, e| {
                var slot = one;
                const frame = if (slot.transform >= low and slot.transform < high)
                    slot.transform - low + base
                else
                    base;
                slot.transform = frame;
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
                var entry = e;
                entry.group = if (e.group >= low and e.group < high) e.group - low + base else base;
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
        now.items.shrinkRetainingCapacity(tail.instance);
        now.gradients.shrinkRetainingCapacity(tail.gradient);
        now.clips.shrinkRetainingCapacity(tail.clip);
        now.tags.clearRetainingCapacity();
        for (now.nodes.items) |n| if (n.tag != 0) now.tags.appendAssumeCapacity(n.tag);
        std.mem.sortUnstable(Tag, now.tags.items, {}, std.sort.asc(Tag));
        var kept: usize = 0;
        for (s.owned.items) |o| {
            if (!s.known(o.tag)) continue;
            s.owned.items[kept] = o;
            kept += 1;
        }
        s.owned.shrinkRetainingCapacity(kept);
        s.tail = null;
        s.fresh = true;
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
            s.locate(n);
            const same = std.meta.eql(delta, n.delta) and std.meta.eql(hue, n.hue);
            if (same and shade == n.shade) continue;
            if (!s.owns(n.tag)) continue;
            const bounds = n.bounds orelse continue;
            s.mark(boundsOf(delta, bounds));
            s.mark(boundsOf(n.delta, bounds));
        }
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
        if (s.going.items.len > 0) s.fresh = true;
        var moving: usize = 0;
        for (s.going.items) |one| {
            s.now.instances.items[one.slot] = blend(one, now_ns);
            if (s.diff) s.mark(one.area);
            if (one.track.at(now_ns).done) continue;
            s.going.items[moving] = one;
            moving += 1;
        }
        s.going.shrinkRetainingCapacity(moving);
        s.dropLeft(now_ns);
        return moving > 0 or active or s.tail != null;
    }

    pub fn steps(
        s: *const Scene,
        area: Rect,
        from: ?u16,
        out: *std.ArrayList(Step),
    ) !void {
        const nodes = s.now.nodes.items;
        var at: u32 = if (from) |f| nodes[f].first else 0;
        const stop: u32 = if (from) |f| nodes[f].end else @intCast(s.now.items.items.len);
        const depth: u8 = if (from) |f| nodes[f].depth + 1 else 1;
        var next: usize = if (from) |f| f + 1 else 0;
        var run: ?[2]u32 = null;
        while (at < stop) {
            while (next < nodes.len and nodes[next].first < at) next += 1;
            if (s.layer(next, at, depth)) |fade| {
                try s.flush(out, &run);
                const box = if (s.clipped(fade)) |k| k.rect else null;
                if (box == null or meets(box.?, area)) try out.append(s.gpa, .{ .layer = fade });
                at = nodes[fade].end;
                next = fade + 1;
                continue;
            }
            if (meets(shown(nodes, s.now.items.items[at]), area)) {
                const first = if (run) |r| r[0] else at;
                run = .{ first, at };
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
        if (s.now.nodes.items.len + s.owned.items.len >= none) return error.OutOfMemory;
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
                const record: TransformRecord = .{
                    .matrix = mul(outer.matrix, n.local),
                    .parent = outer.anchor,
                    .motion = none,
                };
                try transforms.append(s.gpa, record);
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
            const record: TransformRecord = .{
                .matrix = outer.matrix,
                .parent = outer.anchor,
                .motion = none,
            };
            try transforms.append(s.gpa, record);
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
        for (0..@max(old.len, new.len)) |at| {
            const was = if (at < old.len) shown(s.before.nodes.items, old[at]) else null;
            const is = if (at < new.len) shown(s.now.nodes.items, new[at]) else null;
            if (was != null and is != null) {
                const a = old[at];
                const b = new[at];
                const same = a.tag == b.tag and a.hash == b.hash;
                if (same and std.meta.eql(was.?, is.?)) continue;
            }
            if (was) |r| s.mark(r);
            if (is) |r| s.mark(r);
        }
    }

    fn flush(s: *const Scene, out: *std.ArrayList(Step), run: *?[2]u32) !void {
        const r = run.* orelse return;
        run.* = null;
        try out.append(s.gpa, .{ .draw = .{ .first = r[0], .count = r[1] - r[0] + 1 } });
    }

    fn layer(s: *const Scene, from: usize, at: u32, depth: u8) ?u16 {
        for (s.now.nodes.items[from..], from..) |n, index| {
            if (n.first != at) return null;
            if (n.layered() and n.depth == depth) return @intCast(index);
        }
        return null;
    }

    fn known(s: *const Scene, tag: Tag) bool {
        const tags = s.now.tags.items;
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

    fn owns(s: *const Scene, tag: Tag) bool {
        return tag != 0 and s.tracks(tag).len > 0;
    }

    fn locate(s: *Scene, n: *Node) void {
        const up = s.now.node(n.parent);
        if (n.tag == 0 or !s.owns(n.tag)) {
            n.delta = up.delta;
            n.shade = up.shade;
            n.hue = up.hue;
            return;
        }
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

    fn mark(s: *Scene, rect: Rect) void {
        if (!s.diff) return;
        s.damage.append(s.gpa, rect) catch {
            s.whole = true;
        };
    }

    fn top(s: *const Scene) u16 {
        return s.stack.last() orelse none;
    }

    fn untagged(s: *const Scene, from: u16, to: u16) bool {
        var group = from;
        while (group != to) : (group = s.now.nodes.items[group].parent) {
            if (s.now.nodes.items[group].tag != 0) return false;
        }
        return true;
    }

    fn open(s: *Scene, tag: Tag, g: zui.Group) !void {
        const parent = s.top();
        const index = s.now.nodes.items.len;
        if (index >= none) return error.OutOfMemory;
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
            .depth = up.depth + @intFromBool(g.fade != null or g.blur > 0),
            .first = @intCast(s.now.instances.items.len),
        };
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
        const record: ClipRecord = .{
            .rect = .{ rect.x, rect.y, rect.w, rect.h },
            .radius = c.radius,
            .transform = made.frame,
            .parent = outer,
        };
        try s.now.clips.append(s.gpa, record);
        return @intCast(s.now.clips.items.len - 1);
    }

    fn add(s: *Scene, tag: Tag, value: zui.Item) !void {
        const group = s.top();
        const owner = s.now.node(group);
        const hash = if (s.diff) hashOf(owner.hash, value) else 0;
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
                    .ease = e,
                });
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
                slot.soft = @floatCast(@max(0, v.blur));
                if (d.ease) |e| if (tag != 0) try s.now.eased.append(s.gpa, .{
                    .tag = tag,
                    .slot = @intCast(s.now.instances.items.len - 1),
                    .ease = e,
                });
            },
            .picture => |p| try s.picture(p),
            .glyphs => |g| {
                const colored = g.page & canvas.colored_page != 0;
                const place = canvas.placeOf(g.page);
                for (g.quads) |q| {
                    const slot = try s.put(.mask, q.dest, 1);
                    slot.texture = place.texture;
                    slot.layer = place.layer;
                    slot.source = corners(q.source, @floatFromInt(zui.glyph_side));
                    slot.fill = pack(g.color);
                    if (colored) slot.flags = flag_colored;
                }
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
        for (s.now.instances.items[first..], 0..) |slot, part| {
            const local = asRect(slot.rect);
            const exact = boundsOf(owner.world, local);
            const wide = boundsOf(owner.world, widen(local, @as(f32, slot.soft) * 1.5 + 1));
            const entry: Entry = .{
                .bounds = exact,
                .grow = @floatCast(@max(exact.x - wide.x, exact.y - wide.y)),
                .hash = hash +% part,
                .tag = tag,
                .group = group,
            };
            try s.now.items.append(s.gpa, entry);
        }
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
        slot.source = corners(crop, @floatFromInt(found.side));
        if (p.flip_y) std.mem.swap(u16, &slot.source[1], &slot.source[3]);
    }

    fn put(s: *Scene, kind: Kind, rect: Rect, alpha: f32) !*Instance {
        const owner = s.now.node(s.top());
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
                const angle = l.angle_degrees * std.math.pi / 180;
                break :linear .{ .kind = 0, .params = .{ @sin(angle), -@cos(angle), 0, 0 } };
            },
            .radial => |r| .{ .kind = 1, .params = .{
                r.center[0],
                r.center[1],
                r.radius[0],
                r.radius[1],
            } },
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
        .pointer, .array => if (comptime flat(std.meta.Elem(@TypeOf(value)))) {
            h.update(std.mem.sliceAsBytes(value));
        } else for (value) |v| feed(h, v),
        else => h.update(std.mem.asBytes(&value)),
    }
}

fn mul(a: [6]f32, b: [6]f32) [6]f32 {
    return .{
        a[0] * b[0] + a[2] * b[1],
        a[1] * b[0] + a[3] * b[1],
        a[0] * b[2] + a[2] * b[3],
        a[1] * b[2] + a[3] * b[3],
        a[0] * b[4] + a[2] * b[5] + a[4],
        a[1] * b[4] + a[3] * b[5] + a[5],
    };
}

fn invert(m: [6]f32) [6]f32 {
    const det = m[0] * m[3] - m[1] * m[2];
    if (det == 0) return identity;
    const d = 1 / det;
    return .{
        m[3] * d,
        -m[1] * d,
        -m[2] * d,
        m[0] * d,
        (m[2] * m[5] - m[3] * m[4]) * d,
        (m[1] * m[4] - m[0] * m[5]) * d,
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

fn widen(r: Rect, by: f32) Rect {
    return .{ .x = r.x - by, .y = r.y - by, .w = r.w + 2 * by, .h = r.h + 2 * by };
}

fn meets(a: Rect, b: Rect) bool {
    return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h;
}

fn shown(nodes: []const Node, e: Entry) Rect {
    const r = widen(e.bounds, e.grow);
    if (e.group == none or std.meta.eql(nodes[e.group].delta, identity)) return r;
    return boundsOf(nodes[e.group].delta, r);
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
    const edges = [4]f32{ r.x, r.y, r.x + r.w, r.y + r.h };
    var out: [4]u16 = undefined;
    for (&out, edges) |*o, e| o.* = @intFromFloat(@round(std.math.clamp(e / side, 0, 1) * 65535));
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
