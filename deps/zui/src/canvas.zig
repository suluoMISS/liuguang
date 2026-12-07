// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const model = @import("scene.zig");
const vector = @import("path.zig");
const vk = @import("vulkan");
const system = @import("gpu/window_system.zig");
const gpu = @import("gpu/device.zig");
const targets = @import("gpu/target.zig");
const pipes = @import("gpu/pipelines.zig");
const exports = @import("gpu/export.zig");
const Allocator = std.mem.Allocator;
const Image = targets.Image;
const Scene = model.Scene;
const Atlas = @import("atlas.zig").Atlas;

pub const glyphs: u8 = 0;
pub const color_glyphs: u8 = 1;
const paths: u8 = 2;
const pictures: u8 = 3;
pub const colored_page: u32 = 1 << 31;
pub const seat_count = 8;
pub const canvas_scenes = 4;
pub const scene_ids = seat_count * canvas_scenes;

const upload_bytes = 2 << 20;
const epoch_limit_ns = 1000 * std.time.ns_per_s;
const sides = [4]u32{ 128, 256, 512, 1024 };
const depths = [4]u16{ 64, 64, 16, 8 };
pub const empty: u8 = 0xff;
const path_chunks = 2;
const layer_parts = 4;
const classes = pictures + std.enums.values(zui.Format).len * 2 * sides.len;
const quiet_share = 4;
const busy_share = 8;
const strides = [pipes.stores]u32{ 64, 32, 32, 96, 64 };
const read_layout = targets.read_layout;
const write_layout = targets.write_layout;
const source_layout = targets.source_layout;
const copy_usage = vk.VK_BUFFER_USAGE_TRANSFER_SRC_BIT | vk.VK_BUFFER_USAGE_TRANSFER_DST_BIT;
const store_usage = vk.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | copy_usage;
const vertex_stage = vk.VK_PIPELINE_STAGE_VERTEX_SHADER_BIT;
const shader_stages = vertex_stage | vk.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT;
const transfer = vk.VK_PIPELINE_STAGE_TRANSFER_BIT;
const transfer_access = vk.VK_ACCESS_TRANSFER_READ_BIT | vk.VK_ACCESS_TRANSFER_WRITE_BIT;
const shader_read = vk.VK_ACCESS_SHADER_READ_BIT;
const transfer_write = vk.VK_ACCESS_TRANSFER_WRITE_BIT;

const Record = enum { instances, transforms, clips, gradients, motions };

const Chunk = struct {
    format: vk.VkFormat,
    side: u32,
    levels: u32,
    layers: u16,
    block: bool = false,
};

pub fn chunk(class: u8) Chunk {
    if (class < pictures) {
        const formats = [2]vk.VkFormat{ vk.VK_FORMAT_R8_UNORM, vk.VK_FORMAT_R8G8B8A8_UNORM };
        const format = formats[@intFromBool(class == color_glyphs)];
        return .{ .format = format, .side = zui.glyph_side, .levels = 1, .layers = 4 };
    }
    const size = (class - pictures) % sides.len;
    const side = sides[size];
    const layers = depths[size];
    const steps = std.math.log2_int(u32, side);
    const kind = (class - pictures) / sides.len;
    const block = kind >= 2;
    const levels: u32 = if (kind % 2 == 1) 1 else if (block) steps - 1 else steps + 1;
    const formats = [2]vk.VkFormat{ vk.VK_FORMAT_R8G8B8A8_UNORM, vk.VK_FORMAT_BC7_UNORM_BLOCK };
    const format = formats[@intFromBool(block)];
    return .{ .format = format, .side = side, .levels = levels, .layers = layers, .block = block };
}

pub const Picture = struct {
    texture: u8,
    layer: u16,
    width: u32,
    height: u32,
    side: u32,
    levels: u8,
    ready: bool = false,
    used: u64 = 0,
    seen: [scene_ids]u64 = @splat(0),
};

pub const Spot = struct {
    texture: u8,
    layer: u16,
    x: u16,
    y: u16,
    width: u16,
    height: u16,
    origin: [2]f32,
};

pub const Place = struct { texture: u8, layer: u16 };

const Slots = struct {
    class: u8 = empty,
    layers: u16 = 0,
    count: u16 = 0,
    live: u16 = 0,
    stale: bool = false,
    used: u64 = 0,
    seen: [scene_ids]u64 = @splat(0),
    free: std.ArrayList(u16) = .empty,

    fn take(slots: *Slots) ?u16 {
        const layer = slots.free.pop() orelse layer: {
            if (slots.count == slots.layers) return null;
            slots.count += 1;
            break :layer slots.count - 1;
        };
        slots.live += 1;
        return layer;
    }
};

pub const Upload = struct {
    texture: u8,
    layer: u16,
    x: u32 = 0,
    y: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    levels: u8 = 1,
    row: u32 = 0,
    bytes: []u8 = &.{},
    key: ?[]const u8 = null,
    shown: u64 = std.math.maxInt(u64),
};

fn newer(_: void, a: Upload, b: Upload) bool {
    return a.shown > b.shown;
}

const Shelf = struct { place: ?Place = null, x: u32 = 0, y: u32 = 0, row: u32 = 0 };

pub const Textures = struct {
    gpa: Allocator,
    raster: vector.Raster,
    frame: u64 = 0,
    builds: [scene_ids]u64 = @splat(1),
    uploaded: u64 = 0,
    running: bool = false,
    slots: [pipes.arrays]Slots = @splat(.{}),
    pictures: std.StringHashMapUnmanaged(Picture) = .empty,
    paths: std.AutoHashMapUnmanaged(u64, Spot) = .empty,
    shelf: Shelf = .{},
    uploads: std.ArrayList(Upload) = .empty,
    lean: bool = true,

    pub fn init(gpa: Allocator) !Textures {
        return .{ .gpa = gpa, .raster = try vector.Raster.open() };
    }

    pub fn deinit(t: *Textures) void {
        for (t.uploads.items) |u| t.heap(u.key != null).free(u.bytes);
        t.uploads.deinit(t.gpa);
        var entries = t.pictures.iterator();
        while (entries.next()) |e| t.gpa.free(e.key_ptr.*);
        inline for (.{ &t.pictures, &t.paths }) |map| map.deinit(t.gpa);
        for (&t.slots) |*slots| slots.free.deinit(t.gpa);
        t.raster.close();
    }

    pub fn picture(t: *Textures, key: []const u8, scene: u5) ?Picture {
        const p = t.pictures.getPtr(key) orelse return null;
        p.seen[scene] = t.builds[scene];
        t.slots[p.texture].seen[scene] = t.builds[scene];
        t.slots[p.texture].used = t.frame;
        p.used = t.frame;
        return p.*;
    }

    pub fn start(t: *Textures) void {
        if (t.running) return;
        t.running = true;
        t.uploaded = 0;
    }

    pub fn due(t: *const Textures, key: []const u8) ?usize {
        const owned = (t.pictures.getEntry(key) orelse return null).key_ptr.*;
        const at = for (t.uploads.items, 0..) |u, index| {
            if (u.key != null and u.key.?.ptr == owned.ptr) break index;
        } else return null;
        if (deferred(t.uploaded, t.uploads.items[at].bytes.len)) return null;
        return at;
    }

    pub fn sent(t: *Textures, u: Upload) void {
        t.uploaded += u.bytes.len;
        t.heap(u.key != null).free(u.bytes);
        const key = u.key orelse return;
        t.pictures.getPtr(key).?.ready = true;
    }

    pub fn glyph(t: *const Textures, id: u32) ?Place {
        const place = placeOf(id);
        if (place.texture >= pipes.arrays) return null;
        const slots = t.slots[place.texture];
        const class = if (id & colored_page != 0) color_glyphs else glyphs;
        if (slots.class != class or place.layer >= slots.count) return null;
        if (std.mem.findScalar(u16, slots.free.items, place.layer) != null) return null;
        return place;
    }

    fn inUse(t: *const Textures, seen: [scene_ids]u64, slack: u64) bool {
        for (seen, t.builds) |at, build| if (at != 0 and at + slack >= build) return true;
        return false;
    }

    pub fn path(
        t: *Textures,
        value: zui.Path,
        scale: [2]f32,
        part: vector.Part,
        scene: u5,
    ) Allocator.Error!?Spot {
        var h = std.hash.Wyhash.init(@backingInt(part));
        if (value.id == 0) model.feed(&h, .{ value.commands, value.rule });
        model.feed(&h, value.id);
        if (part == .stroke) {
            const s = value.stroke.?;
            model.feed(&h, .{ s.width, s.join, s.cap });
        }
        model.feed(&h, [2]f32{ @round(scale[0] * 64), @round(scale[1] * 64) });
        const key = h.final();
        if (t.paths.get(key)) |kept| {
            if (!t.slots[kept.texture].stale) {
                t.hold(kept.texture, scene);
                return kept;
            }
        }
        try t.paths.ensureUnusedCapacity(t.gpa, 1);
        const spot = try t.rasterize(value, scale, part) orelse t.paths.get(key) orelse return null;
        t.paths.putAssumeCapacity(key, spot);
        t.hold(spot.texture, scene);
        return spot;
    }

    pub fn hold(t: *Textures, texture: u8, scene: u5) void {
        t.slots[texture].seen[scene] = t.builds[scene];
    }

    fn rasterize(t: *Textures, value: zui.Path, scale: [2]f32, part: vector.Part) !?Spot {
        const made = t.raster.render(t.gpa, value, scale, part) catch |err| {
            return if (err == error.OutOfMemory) error.OutOfMemory else null;
        };
        const mask = made orelse return null;
        errdefer t.gpa.free(mask.pixels);
        const spot = t.shelve(mask) orelse {
            t.gpa.free(mask.pixels);
            return null;
        };
        try t.uploads.ensureUnusedCapacity(t.gpa, 1);
        const upload: Upload = .{
            .texture = spot.texture,
            .layer = spot.layer,
            .x = spot.x,
            .y = spot.y,
            .width = mask.width,
            .height = mask.height,
            .row = mask.width,
            .bytes = mask.pixels,
        };
        t.uploads.appendAssumeCapacity(upload);
        return spot;
    }

    fn shelve(t: *Textures, mask: vector.Mask) ?Spot {
        const side = zui.glyph_side;
        const shelf = &t.shelf;
        if (shelf.x + mask.width + 1 > side) {
            shelf.x = 0;
            shelf.y += shelf.row;
            shelf.row = 0;
        }
        if (shelf.place == null or shelf.y + mask.height + 1 > side) {
            const place = while (true) {
                if (t.page(paths)) |found| break found;
                if (!t.evict() and !t.retire()) return null;
                shelf.* = .{};
            };
            shelf.* = .{ .place = place };
        }
        const spot: Spot = .{
            .texture = shelf.place.?.texture,
            .layer = shelf.place.?.layer,
            .x = @intCast(shelf.x),
            .y = @intCast(shelf.y),
            .width = @intCast(mask.width),
            .height = @intCast(mask.height),
            .origin = mask.origin,
        };
        shelf.x += mask.width + 1;
        shelf.row = @max(shelf.row, mask.height + 1);
        return spot;
    }

    pub fn page(t: *Textures, class: u8) ?Place {
        const place = t.claim(class) orelse return null;
        t.uploads.append(t.gpa, .{ .texture = place.texture, .layer = place.layer }) catch {
            t.give(place.texture, place.layer);
            return null;
        };
        return place;
    }

    fn claim(t: *Textures, class: u8) ?Place {
        var open: ?usize = null;
        var spare: ?usize = null;
        var held: usize = 0;
        for (&t.slots, 0..) |*slots, index| {
            if (slots.class == empty and open == null) open = index;
            if (slots.class != class or slots.stale) continue;
            held += 1;
            if (slots.live == 0) spare = index;
            if (slots.live == 0) continue;
            const layer = slots.take() orelse continue;
            return .{ .texture = @intCast(index), .layer = layer };
        }
        if (class == paths and held >= path_chunks and spare == null) return null;
        const index = spare orelse open orelse return null;
        const slots = &t.slots[index];
        if (spare == null) slots.layers = t.depth(class);
        slots.free.ensureTotalCapacity(t.gpa, slots.layers) catch return null;
        slots.class = class;
        return .{ .texture = @intCast(index), .layer = slots.take().? };
    }

    fn needy(t: *const Textures, share: u32) ?u8 {
        var free: [classes]u32 = @splat(0);
        var present: [classes]bool = @splat(false);
        for (t.slots) |slots| {
            if (slots.class == empty) continue;
            present[slots.class] = true;
            free[slots.class] += slots.layers - slots.live;
        }
        for (present, free, 0..) |shown, left, class| {
            if (shown and class != paths and left * share < t.depth(@intCast(class))) {
                return @intCast(class);
            }
        }
        return null;
    }

    fn depth(t: *const Textures, class: u8) u16 {
        if (!t.lean) return chunk(class).layers;
        var most: u16 = 0;
        for (t.slots) |slots| {
            if (slots.class == class and !slots.stale) most = @max(most, slots.layers);
        }
        return @min(chunk(class).layers, @max(1, most * 2));
    }

    pub fn give(t: *Textures, texture: u8, layer: u16) void {
        const slots = &t.slots[texture];
        if (slots.live == 0) return;
        slots.live -= 1;
        if (slots.live == 0) return t.clear(texture);
        t.unqueue(texture, layer);
        slots.free.appendAssumeCapacity(layer);
    }

    fn clear(t: *Textures, texture: u8) void {
        t.unqueue(texture, null);
        var free = t.slots[texture].free;
        free.clearRetainingCapacity();
        t.slots[texture] = .{ .free = free };
    }

    fn heap(t: *const Textures, keyed: bool) Allocator {
        return if (keyed and t.lean) std.heap.page_allocator else t.gpa;
    }

    fn unqueue(t: *Textures, texture: u8, layer: ?u16) void {
        var kept: usize = 0;
        for (t.uploads.items) |u| {
            if (u.texture == texture and (layer == null or u.layer == layer.?)) {
                t.heap(u.key != null).free(u.bytes);
                continue;
            }
            t.uploads.items[kept] = u;
            kept += 1;
        }
        t.uploads.shrinkRetainingCapacity(kept);
    }

    fn evict(t: *Textures) bool {
        for (t.slots, 0..) |slots, index| {
            if (slots.class != paths or t.inUse(slots.seen, 1)) continue;
            var entries = t.paths.iterator();
            while (entries.next()) |e| {
                if (e.value_ptr.texture == index) t.paths.removeByPtr(e.key_ptr);
            }
            t.clear(@intCast(index));
            return true;
        }
        return false;
    }

    fn retire(t: *Textures) bool {
        var held: usize = 0;
        var stale: usize = 0;
        var open = false;
        for (t.slots) |slots| {
            open = open or slots.class == empty;
            if (slots.class != paths) continue;
            if (slots.stale) stale += 1 else held += 1;
        }
        if (!open or held < path_chunks or stale >= path_chunks) return false;
        for (&t.slots) |*slots| {
            if (slots.class == paths) slots.stale = true;
        }
        return true;
    }

    pub fn sweep(t: *Textures) void {
        while (t.evict()) {}
        if (t.shelf.place) |place| {
            if (t.slots[place.texture].class == empty) t.shelf = .{};
        }
        for (t.slots, 0..) |slots, index| {
            if (slots.class >= pictures and slots.class != empty and slots.live == 0) {
                t.clear(@intCast(index));
            }
        }
    }

    pub fn store(t: *Textures, key: []const u8, pixels: zui.Pixels, compressed: bool) !void {
        t.drop(key);
        const block = pixels.format == .bc7;
        var p = pixels;
        p.levels = @max(1, p.levels);
        var need: usize = 0;
        for (0..p.levels) |level| need += levelBytes(block, p.width, p.height, level);
        if ((block and !compressed) or p.bytes.len < need) return;
        const largest = sides[sides.len - 1];
        while (p.levels > 1 and @max(p.width, p.height) > largest) {
            p.bytes = p.bytes[levelBytes(block, p.width, p.height, 0)..];
            p.levels -= 1;
            p.width = @max(1, p.width >> 1);
            p.height = @max(1, p.height >> 1);
        }
        if (!pixels.mips) p.levels = 1;
        if (!pixels.mips) p.bytes = p.bytes[0..levelBytes(block, p.width, p.height, 0)];
        var halves: u5 = 0;
        var long = @max(p.width, p.height);
        while (long > largest) : (halves += 1) long = (long + 1) >> 1;
        if (block and halves > 0) return;
        const size = for (sides, 0..) |side, index| {
            if (long <= side) break index;
        } else return;
        const kind = @as(usize, @backingInt(p.format)) * 2 + @intFromBool(!pixels.mips);
        const class: u8 = @intCast(pictures + kind * sides.len + size);
        const place = t.claim(class) orelse return;
        t.slots[place.texture].used = t.frame;
        errdefer t.give(place.texture, place.layer);
        const mem = t.heap(true);
        const first = levelBytes(false, p.width + 1, p.height + 1, 1);
        var bytes = try mem.alloc(u8, if (halves == 0) p.bytes.len else first);
        errdefer mem.free(bytes);
        if (halves == 0) @memcpy(bytes, p.bytes);
        var from: []const u8 = p.bytes;
        for (0..halves) |_| {
            const wide = @max(1, (p.width + 1) >> 1);
            const high = @max(1, (p.height + 1) >> 1);
            for (0..high) |y| {
                const rows = [2]usize{ 2 * y, @min(2 * y + 1, p.height - 1) };
                for (0..wide) |x| {
                    const columns = [2]usize{ 2 * x, @min(2 * x + 1, p.width - 1) };
                    var sum: @Vector(4, u16) = @splat(2);
                    for (0..4) |corner| {
                        const at = (rows[corner / 2] * p.width + columns[corner % 2]) * 4;
                        const texel: @Vector(4, u8) = from[at..][0..4].*;
                        sum += @as(@Vector(4, u16), @intCast(texel));
                    }
                    const mean: @Vector(4, u8) = @intCast(sum / @as(@Vector(4, u16), @splat(4)));
                    bytes[(y * wide + x) * 4 ..][0..4].* = mean;
                }
            }
            from = bytes;
            p.width = wide;
            p.height = high;
        }
        if (halves > 1) bytes = try mem.realloc(bytes, levelBytes(false, p.width, p.height, 0));
        const owned = try t.gpa.dupe(u8, key);
        errdefer t.gpa.free(owned);
        const entry: Picture = .{
            .texture = place.texture,
            .layer = place.layer,
            .width = p.width,
            .height = p.height,
            .side = sides[size],
            .levels = @intCast(@max(1, @min(p.levels, chunk(class).levels))),
        };
        try t.uploads.ensureUnusedCapacity(t.gpa, 1);
        try t.pictures.put(t.gpa, owned, entry);
        const upload: Upload = .{
            .texture = place.texture,
            .layer = place.layer,
            .width = p.width,
            .height = p.height,
            .levels = entry.levels,
            .row = p.width * 4,
            .bytes = bytes,
            .key = owned,
            .shown = 0,
        };
        t.uploads.appendAssumeCapacity(upload);
    }

    fn drop(t: *Textures, key: []const u8) void {
        const entry = t.pictures.fetchRemove(key) orelse return;
        t.give(entry.value.texture, entry.value.layer);
        t.gpa.free(entry.key);
    }

    pub fn trim(t: *Textures, limit_bytes: u64) void {
        var total: u64 = 0;
        for (t.slots) |slots| {
            if (slots.class >= pictures and slots.class != empty) total += weight(slots);
        }
        while (total > limit_bytes) {
            var chosen: ?usize = null;
            var least: u64 = std.math.maxInt(u64);
            for (t.slots, 0..) |slots, index| {
                if (slots.class < pictures or slots.class == empty) continue;
                if (t.inUse(slots.seen, 0)) continue;
                const rank = (@as(u64, @intFromBool(slots.live == 0)) << 63) | slots.used;
                if (rank >= least) continue;
                least = rank;
                chosen = index;
            }
            const index = chosen orelse return;
            const was = weight(t.slots[index]);
            var keys: [depths[0]][]const u8 = undefined;
            var count: usize = 0;
            var entries = t.pictures.iterator();
            while (entries.next()) |e| {
                if (e.value_ptr.texture != index or count == keys.len) continue;
                keys[count] = e.key_ptr.*;
                count += 1;
            }
            if (count == 0 and t.slots[index].live > 0) return;
            for (keys[0..count]) |key| t.drop(key);
            if (t.slots[index].live == 0) t.clear(@intCast(index));
            if (t.slots[index].class == empty) total -= was;
        }
    }

    pub fn pending(t: *const Textures) bool {
        for (t.uploads.items) |u| if (u.key != null) return true;
        return false;
    }
};

fn weight(slots: Slots) u64 {
    const k = chunk(slots.class);
    var texels = @as(u64, k.side) * k.side * slots.layers;
    if (k.levels > 1) texels = texels * 4 / 3;
    return if (k.block) texels else texels * 4;
}

fn levelBytes(block: bool, width: u32, height: u32, level: usize) u32 {
    const shift: u5 = @intCast(level);
    if (block) return blocks(width >> shift) * blocks(height >> shift) * 16;
    return @max(1, width >> shift) * @max(1, height >> shift) * 4;
}

fn cleared(blended: bool, background: zui.Color) [4]f32 {
    const a = if (blended) std.math.clamp(background[3], 0, 1) else 1;
    return .{ background[0] * a, background[1] * a, background[2] * a, a };
}

fn deferred(done: u64, bytes: u64) bool {
    return done > 0 and done + bytes > upload_bytes;
}

const Store = struct {
    buffer: targets.Buffer = .{},
    base: [4]u32 = @splat(0),
    cap: [4]u32 = @splat(0),
    used: [4]u32 = @splat(0),
};

const Layer = struct {
    image: Image = .{},
    set: vk.VkDescriptorSet = null,
    box: [4]i32 = @splat(0),
    soft: Image = .{},
    soft_set: vk.VkDescriptorSet = null,
    key: u64 = 0,

    fn limit(layer: Layer, texels: Image) [2]f32 {
        const V = @Vector(2, f32);
        const box: V = @floatFromInt(@as(@Vector(2, i32), layer.box[2..4].*));
        const full: V = @floatFromInt(@Vector(2, u32){ layer.image.width, layer.image.height });
        const half: V = @floatFromInt(@Vector(2, u32){ texels.width, texels.height });
        return box / full - @as(V, @splat(0.5)) / half;
    }
};

const Pass = struct {
    buffer: vk.VkCommandBuffer,
    scene: usize,
    view: [2]f32,
    origin: [2]f32,
};

pub const Canvas = struct {
    gpa: Allocator,
    target: *targets.Target,
    pipelines: *pipes.Pipelines,
    size: zui.Size,
    atlas: *Atlas,
    seat: u3 = 0,
    version: u64 = 0,
    scenes: [canvas_scenes]Scene = undefined,
    stores: [pipes.stores]Store = @splat(.{}),
    set: vk.VkDescriptorSet = null,
    stale: bool = true,
    copying: bool = false,
    layers: std.ArrayList(Layer) = .empty,
    used_layers: u16 = 0,
    steps: std.ArrayList(model.Step) = .empty,
    transforms: [4]std.ArrayList(model.TransformRecord) = @splat(.empty),
    motions: [4]std.ArrayList(model.MotionRecord) = @splat(.empty),
    epoch_ns: u64 = 0,
    now: f32 = 0,
    spares: bool = false,
    owns: bool = false,
    exported: [2]zui.Buffer = undefined,

    pub fn open(gpa: Allocator, surface: zui.Surface, size: zui.Size) zui.Error!*Canvas {
        const atlas = try Atlas.openOwned(gpa, surface.display);
        errdefer atlas.close();
        const display: *system.Connection = @ptrCast(surface.display);
        const window: *system.Window = @ptrCast(surface.window);
        const target = targets.Target.open(display, window, size.width, size.height) catch
            return error.Unavailable;
        target.mailbox = true;
        target.lean = false;
        const c = try adopt(gpa, atlas, target, size, .{ .present = .mailbox, .spare = true });
        c.owns = true;
        return c;
    }

    pub fn openShared(
        gpa: Allocator,
        atlas: *Atlas,
        surface: zui.Surface,
        size: zui.Size,
        options: zui.Options,
    ) zui.Error!*Canvas {
        const display: *system.Connection = @ptrCast(surface.display);
        const window: *system.Window = @ptrCast(surface.window);
        const target = targets.Target.open(display, window, size.width, size.height) catch
            return error.Unavailable;
        target.mailbox = options.present == .mailbox;
        target.images = options.images;
        target.modal = true;
        return adopt(gpa, atlas, target, size, options);
    }

    pub fn openExport(
        gpa: Allocator,
        atlas: *Atlas,
        display: *anyopaque,
        size: zui.Size,
        modifiers: []const u64,
        options: zui.Options,
    ) zui.Error!*Canvas {
        const connection: *system.Connection = @ptrCast(display);
        const w = size.width;
        const h = size.height;
        const count = if (options.images == 0) 2 else options.images;
        const target = targets.Target.openExport(connection, w, h, modifiers, count) catch
            return error.Unavailable;
        return adopt(gpa, atlas, target, size, options);
    }

    fn adopt(
        gpa: Allocator,
        atlas: *Atlas,
        target: *targets.Target,
        size: zui.Size,
        options: zui.Options,
    ) zui.Error!*Canvas {
        errdefer target.close();
        const device = target.device;
        if (device.pipelines == null) {
            device.pipelines = pipes.Pipelines.create(device, target.lean) catch
                return error.Unavailable;
        }
        const c = try gpa.create(Canvas);
        errdefer gpa.destroy(c);
        const seat = atlas.seat(target) orelse return error.Unavailable;
        c.* = .{
            .gpa = gpa,
            .target = target,
            .pipelines = device.pipelines.?,
            .size = size,
            .atlas = atlas,
            .seat = seat,
            .spares = options.spare,
        };
        for (&c.scenes, 0..) |*s, at| {
            s.* = Scene.init(gpa, &atlas.textures, @intCast(@as(u5, c.seat) * c.scenes.len + at));
            s.scale = size.scale;
        }
        errdefer c.release();
        for (std.enums.values(Record)) |table| {
            c.fit(table, @splat(0), @splat(true)) catch return error.Unavailable;
        }
        return c;
    }

    pub fn close(c: *Canvas) void {
        const atlas = if (c.owns) c.atlas else null;
        c.release();
        c.target.close();
        c.gpa.destroy(c);
        if (atlas) |a| a.close();
    }

    fn release(c: *Canvas) void {
        const t = c.target;
        t.settle();
        for (&c.scenes) |*s| s.deinit();
        c.atlas.unseat(c.seat, t);
        for (c.stores) |store| t.destroy(.{ .buffer = store.buffer });
        for (c.layers.items) |layer| c.drop(layer);
        if (c.set != null) t.destroy(.{ .set = c.set });
        for (&c.transforms, &c.motions) |*transforms, *motions| {
            transforms.deinit(c.gpa);
            motions.deinit(c.gpa);
        }
        inline for (.{ &c.layers, &c.steps }) |list| list.deinit(c.gpa);
    }

    fn drop(c: *Canvas, layer: Layer) void {
        c.target.retire(.{ .image = layer.image });
        if (layer.set != null) c.target.retire(.{ .set = layer.set });
        if (layer.soft.handle != null) c.target.retire(.{ .image = layer.soft });
        if (layer.soft_set != null) c.target.retire(.{ .set = layer.soft_set });
    }

    pub fn resize(c: *Canvas, size: zui.Size) void {
        c.size = size;
        c.target.resize(size.width, size.height);
        for (&c.scenes) |*s| s.scale = size.scale;
    }

    pub fn scene(c: *Canvas, index: u8) *Scene {
        return &c.scenes[index];
    }

    pub fn damage(c: *Canvas, rect: zui.Rect) void {
        c.target.addDamage(c.deviceBox(rect));
    }

    fn deviceBox(c: *const Canvas, r: zui.Rect) [4]i32 {
        const s = c.size.scale;
        return .{
            pixel(@floor(r.x * s)),
            pixel(@floor(r.y * s)),
            pixel(@ceil((r.x + r.w) * s)),
            pixel(@ceil((r.y + r.h) * s)),
        };
    }

    pub fn pictureUse(c: *Canvas, key: []const u8) ?[2]u32 {
        const due = c.atlas.due(c.target, key) orelse return null;
        const item = due.upload orelse return due.size;
        c.record(item) catch return null;
        c.atlas.sent(due.at);
        return due.size;
    }

    pub fn pictureTrim(c: *Canvas, limit_bytes: u64) void {
        c.atlas.pictureTrim(limit_bytes);
        if (c.owns) return;
        while (c.layers.items.len > c.used_layers) {
            if (c.target.recording) c.target.hold(layer_parts) catch c.target.settle();
            c.drop(c.layers.pop().?);
        }
        _ = c.target.trim(targets.staging_keep);
    }

    pub fn trim(c: *Canvas) void {
        const t = c.target;
        if (!t.trim(0)) return;
        for (c.layers.items) |layer| c.drop(layer);
        c.layers.clearAndFree(c.gpa);
        const whole = for (c.scenes) |s| {
            if (!s.diff) break false;
        } else true;
        if (whole and t.exports.len == 0) {
            t.retire(.{ .image = t.canvas });
            t.canvas = .{};
        }
        c.atlas.trim();
    }

    pub fn tapped(c: *Canvas) zui.Error!?zui.Tap {
        const found = c.target.tapped() catch return error.Unavailable;
        const shot = found orelse return null;
        const rects: []const zui.Box = @ptrCast(shot.rects[0..shot.count]);
        return .{ .ns = shot.ns, .rects = rects, .pixels = shot.buffer.bytes[0..shot.bytes] };
    }

    pub fn memory(c: *const Canvas) zui.Memory {
        const t = c.target;
        var m: zui.Memory = .{ .canvas = t.canvas.footprint, .images = @intCast(t.frames.len) };
        if (t.exports.len > 0) m.canvas = 0;
        for (t.exports) |b| m.canvas += b.image.footprint;
        for (t.frames) |image| m.swapchain += @as(u64, image.width) * image.height * 4;
        for (c.atlas.arrays, c.atlas.held) |image, class| {
            if (class == empty) continue;
            m.chunks += 1;
            const kind = switch (class) {
                glyphs, color_glyphs => &m.glyphs,
                paths => &m.paths,
                else => &m.pictures,
            };
            kind.* += image.footprint;
        }
        for (c.layers.items) |layer| m.layers += layer.image.footprint + layer.soft.footprint;
        for (c.stores) |store| m.records += store.buffer.footprint;
        for (t.slots) |slot| m.staging += slot.staging.footprint;
        for (t.shots) |shot| m.taps += shot.buffer.footprint;
        return m;
    }

    pub fn buffers(c: *Canvas) []const zui.Buffer {
        const t = c.target;
        for (t.exports, c.exported[0..t.exports.len]) |b, *out| out.* = .{
            .fd = b.fd,
            .width = b.image.width,
            .height = b.image.height,
            .stride = b.stride,
            .offset = b.offset,
            .modifier = b.modifier,
            .format = exports.fourcc,
        };
        return c.exported[0..t.exports.len];
    }

    pub fn released(c: *Canvas, index: u8) void {
        if (index < c.target.exports.len) c.target.exports[index].held = false;
    }

    pub fn gpuTime(c: *Canvas) u64 {
        return c.target.elapsed();
    }

    pub fn frame(c: *Canvas, now_ns: u64, background: zui.Color) zui.Frame {
        c.target.now_ns = now_ns;
        c.atlas.collect();
        c.atlas.textures.start();
        defer c.atlas.textures.running = false;
        c.atlas.textures.frame += 1;
        var active = false;
        for (&c.scenes) |*s| active = s.advance(now_ns) or active;
        if (now_ns -% c.epoch_ns > epoch_limit_ns) {
            c.epoch_ns = now_ns;
            for (&c.scenes) |*s| s.moved = true;
        }
        const seconds: f64 = @floatFromInt(now_ns -% c.epoch_ns);
        c.now = @floatCast(seconds / std.time.ns_per_s);
        const loaded = !std.meta.isError(c.upload());
        for (&c.scenes) |*s| {
            if (s.whole) c.target.whole = true;
            for (s.damage.items) |rect| c.damage(rect);
            s.damage.clearRetainingCapacity();
            s.whole = false;
        }
        var shown: zui.Frame = .{ .drawn = false, .more = false, .instances = 0, .draws = 0 };
        shown.drawn = c.show(loaded, background, &shown);
        const unread = c.target.unread > 0;
        shown.more = active or c.atlas.textures.pending() or c.target.changed() or unread;
        shown.clear = c.target.blended;
        shown.buffer = c.target.shown;
        shown.fence = c.target.fence;
        c.target.shown = null;
        c.target.fence = -1;
        if (c.spares) c.spare();
        return shown;
    }

    fn spare(c: *Canvas) void {
        const t = &c.atlas.textures;
        const class = t.needy(if (t.uploaded == 0) quiet_share else busy_share) orelse return;
        const index = for (t.slots, 0..) |slots, at| {
            if (slots.class == empty) break at;
        } else return;
        t.slots[index].layers = t.depth(class);
        t.slots[index].class = class;
        c.atlas.sync(index) catch t.clear(@intCast(index));
    }

    fn upload(c: *Canvas) !void {
        c.copying = false;
        const t = &c.atlas.textures;
        try c.atlas.own(c.target);
        for (0..pipes.arrays) |index| try c.atlas.sync(index);
        for (t.uploads.items) |*u| {
            const key = u.key orelse continue;
            const p = t.pictures.get(key).?;
            u.shown = if (t.inUse(p.seen, 0)) p.used + 1 else 0;
        }
        std.sort.block(Upload, t.uploads.items, {}, newer);
        for (0..2) |phase| {
            var kept: usize = 0;
            var wrote = false;
            for (t.uploads.items) |u| {
                const wanted = (u.bytes.len == 0) == (phase == 0);
                const late = u.key != null and deferred(t.uploaded, u.bytes.len);
                if (!wanted or late or std.meta.isError(c.record(u))) {
                    t.uploads.items[kept] = u;
                    kept += 1;
                    continue;
                }
                wrote = true;
                t.sent(u);
            }
            t.uploads.shrinkRetainingCapacity(kept);
            if (phase > 0 or !wrote) continue;
            try c.guard(transfer, transfer_write, transfer, transfer_access);
        }
        for (&c.scenes, 0..) |*s, index| {
            if (s.moved) try s.records(c.epoch_ns, &c.transforms[index], &c.motions[index]);
        }
        for (std.enums.values(Record)) |table| try c.write(table);
        for (&c.scenes) |*s| {
            if (s.fresh and !s.keeps) {
                s.now.instances.clearRetainingCapacity();
                s.now.gradients.clearRetainingCapacity();
            }
            s.fresh = false;
            s.moved = false;
        }
        if (c.copying) try c.guard(transfer, transfer_write, shader_stages, shader_read);
    }

    fn write(c: *Canvas, table: Record) !void {
        const store = &c.stores[@backingInt(table)];
        var counts = store.used;
        var parts: [4]?[]const u8 = undefined;
        var fresh: [4]bool = undefined;
        for (&parts, &counts, &fresh, 0..) |*part, *count, *rewritten, index| {
            part.* = c.content(index, table);
            rewritten.* = part.* != null;
            if (part.*) |bytes| count.* = @intCast(bytes.len / strides[@backingInt(table)]);
        }
        try c.fit(table, counts, fresh);
        for (parts, counts, 0..) |part, count, index| {
            store.used[index] = count;
            if (part) |bytes| try c.put(table, index, bytes);
        }
    }

    fn content(c: *const Canvas, index: usize, table: Record) ?[]const u8 {
        const s = &c.scenes[index];
        const bytes = std.mem.sliceAsBytes;
        const moving = table == .transforms or table == .motions;
        if (!(if (moving) s.moved else s.fresh)) return null;
        return switch (table) {
            .instances => bytes(s.now.instances.items),
            .transforms => bytes(c.transforms[index].items),
            .clips => bytes(s.now.clips.items),
            .gradients => bytes(s.now.gradients.items),
            .motions => bytes(c.motions[index].items),
        };
    }

    fn guard(
        c: *Canvas,
        from: vk.VkPipelineStageFlags,
        before: vk.VkAccessFlags,
        to: vk.VkPipelineStageFlags,
        after: vk.VkAccessFlags,
    ) !void {
        const info = vk.VkMemoryBarrier{
            .sType = vk.VK_STRUCTURE_TYPE_MEMORY_BARRIER,
            .srcAccessMask = before,
            .dstAccessMask = after,
        };
        const buffer = try c.target.commands();
        c.target.device.d.vkCmdPipelineBarrier(buffer, from, to, 0, 1, &info, 0, null, 0, null);
    }

    fn put(c: *Canvas, table: Record, index: usize, bytes: []const u8) !void {
        if (bytes.len == 0) return;
        const store = &c.stores[@backingInt(table)];
        try c.startCopy();
        const span = try c.target.reserve(bytes.len, 16);
        @memcpy(span.bytes[0..bytes.len], bytes);
        const stride = strides[@backingInt(table)];
        const region = vk.VkBufferCopy{
            .srcOffset = span.offset,
            .dstOffset = @as(u64, store.base[index]) * stride,
            .size = bytes.len,
        };
        const buffer = try c.target.commands();
        c.target.device.d.vkCmdCopyBuffer(buffer, span.buffer, store.buffer.handle, 1, &region);
    }

    fn startCopy(c: *Canvas) !void {
        if (c.copying) return;
        c.copying = true;
        const before = transfer_write | shader_read;
        try c.guard(transfer | shader_stages, before, transfer, transfer_access);
    }

    fn fit(c: *Canvas, table: Record, counts: [4]u32, fresh: [4]bool) !void {
        const s = &c.stores[@backingInt(table)];
        const exists = s.buffer.handle != null;
        var cap = s.cap;
        var grow = !exists;
        for (&cap, counts) |*room, count| {
            if (exists and count <= room.*) continue;
            room.* = @max(count, room.* * 2, 64);
            grow = true;
        }
        if (!grow) return;
        var base: [4]u32 = undefined;
        var total: u32 = 0;
        for (&base, cap) |*b, room| {
            b.* = total;
            total += room;
        }
        const stride = strides[@backingInt(table)];
        try c.target.hold(1);
        var larger = try targets.Buffer.create(c.target.device, total * stride, store_usage, true);
        errdefer larger.destroy(c.target.device);
        var regions: [4]vk.VkBufferCopy = undefined;
        var moved: u32 = 0;
        for (s.used, s.base, base, fresh) |used, from, to, rewritten| {
            if (used == 0 or rewritten) continue;
            regions[moved] = .{
                .srcOffset = @as(u64, from) * stride,
                .dstOffset = @as(u64, to) * stride,
                .size = @as(u64, used) * stride,
            };
            moved += 1;
        }
        if (moved > 0) {
            try c.startCopy();
            const buffer = try c.target.commands();
            const d = &c.target.device.d;
            d.vkCmdCopyBuffer(buffer, s.buffer.handle, larger.handle, moved, &regions);
        }
        if (exists) c.target.retire(.{ .buffer = s.buffer });
        s.buffer = larger;
        s.cap = cap;
        s.base = base;
        c.stale = true;
    }

    fn record(c: *Canvas, u: Upload) !void {
        const image = &c.atlas.arrays[u.texture];
        try c.target.move(image, write_layout);
        const d = &c.target.device.d;
        if (u.bytes.len == 0) {
            const zero: vk.VkClearColorValue = .{ .float32 = .{ 0, 0, 0, 0 } };
            const range = targets.subrange(0, image.levels, u.layer, 1);
            const buffer = try c.target.commands();
            d.vkCmdClearColorImage(buffer, image.handle, write_layout, &zero, 1, &range);
            return;
        }
        const class = c.atlas.held[u.texture];
        const k = chunk(class);
        const span = try c.target.reserve(u.bytes.len, 16);
        @memcpy(span.bytes[0..u.bytes.len], u.bytes);
        var regions: [16]vk.VkBufferImageCopy = undefined;
        var offset = span.offset;
        for (regions[0..u.levels], 0..) |*region, level| {
            const shift: u5 = @intCast(level);
            const limit = k.side >> shift;
            const plain = [2]u32{ @max(1, u.width >> shift), @max(1, u.height >> shift) };
            const whole = [2]u32{
                @min(blocks(u.width >> shift) * 4, limit),
                @min(blocks(u.height >> shift) * 4, limit),
            };
            const extent = if (k.block) whole else plain;
            region.* = .{
                .bufferOffset = offset,
                .bufferRowLength = if (k.block or level > 0) 0 else u.row / texelBytes(class),
                .imageSubresource = targets.sublayers(level, u.layer, 1),
                .imageOffset = .{ .x = @intCast(u.x), .y = @intCast(u.y), .z = 0 },
                .imageExtent = .{ .width = extent[0], .height = extent[1], .depth = 1 },
            };
            offset += levelBytes(k.block, u.width, u.height, level);
        }
        const buffer = try c.target.commands();
        const handle = image.handle;
        d.vkCmdCopyBufferToImage(buffer, span.buffer, handle, write_layout, u.levels, &regions);
        if (u.key != null and !k.block) try c.mips(image, u);
    }

    fn mips(c: *Canvas, image: *Image, u: Upload) !void {
        const t = c.target;
        const d = &t.device.d;
        if (u.levels >= image.levels) return;
        const corner = vk.VkOffset3D{ .x = 0, .y = 0, .z = 0 };
        const shift: u5 = @intCast(u.levels - 1);
        const top = [2]u32{ u.width >> shift, u.height >> shift };
        var size = [2]i32{ @intCast(@max(1, top[0])), @intCast(@max(1, top[1])) };
        for (u.levels..image.levels) |level| {
            const above = level - 1;
            const range = targets.subrange(above, 1, u.layer, 1);
            try t.barrier(image.handle, range, write_layout, source_layout);
            const next = [2]i32{ @divTrunc(size[0] + 1, 2), @divTrunc(size[1] + 1, 2) };
            const blit = vk.VkImageBlit{
                .srcSubresource = targets.sublayers(above, u.layer, 1),
                .srcOffsets = .{ corner, .{ .x = size[0], .y = size[1], .z = 1 } },
                .dstSubresource = targets.sublayers(level, u.layer, 1),
                .dstOffsets = .{ corner, .{ .x = next[0], .y = next[1], .z = 1 } },
            };
            const buffer = try t.commands();
            const linear = vk.VK_FILTER_LINEAR;
            const h = image.handle;
            d.vkCmdBlitImage(buffer, h, source_layout, h, write_layout, 1, &blit, linear);
            size = next;
        }
        const done = targets.subrange(u.levels - 1, image.levels - u.levels, u.layer, 1);
        try t.barrier(image.handle, done, source_layout, write_layout);
    }

    fn bind(c: *Canvas) !void {
        const t = c.target;
        for (&c.atlas.arrays) |*image| {
            if (image.handle != null) try t.move(image, read_layout);
        }
        try t.move(&c.atlas.blank, read_layout);
        if (!c.stale and c.version == c.atlas.version) return;
        c.version = c.atlas.version;
        var handles: [pipes.stores]vk.VkBuffer = undefined;
        for (&handles, c.stores) |*buffer, store| buffer.* = store.buffer.handle;
        var views: [pipes.arrays]vk.VkImageView = undefined;
        for (&views, c.atlas.arrays) |*view, image| {
            view.* = if (image.handle != null) image.view else c.atlas.blank.view;
        }
        try t.hold(1);
        const set = try c.pipelines.mainSet(handles, views);
        if (c.set != null) t.retire(.{ .set = c.set });
        c.set = set;
        c.stale = false;
    }

    fn show(c: *Canvas, loaded: bool, background: zui.Color, shown: *zui.Frame) bool {
        const t = c.target;
        defer c.atlas.disown(t);
        const ready = loaded and t.changed() and (t.begin() catch false);
        if (!ready or std.meta.isError(c.draw(background, shown))) {
            t.send() catch {};
            return false;
        }
        const rects: []const zui.Box = if (t.whole) &.{} else @ptrCast(t.damage[0..t.damaged]);
        t.present() catch return false;
        shown.rects = rects;
        return true;
    }

    fn draw(c: *Canvas, background: zui.Color, shown: *zui.Frame) !void {
        const t = c.target;
        try c.bind();
        const whole = vk.VkRect2D{
            .offset = .{ .x = 0, .y = 0 },
            .extent = .{ .width = t.canvas.width, .height = t.canvas.height },
        };
        const areas = if (t.whole) (&whole)[0..1] else t.damage[0..t.damaged];
        var logicals: [16]zui.Rect = undefined;
        for (areas, logicals[0..areas.len]) |area, *rect| rect.* = logical(c, area);
        const rects = logicals[0..areas.len];
        var used: u16 = 0;
        for (&c.scenes) |*s| {
            const nodes = s.now.nodes.items;
            for (nodes, 0..) |*n, at| {
                n.image = model.none;
                if (!n.layered()) continue;
                var up = n.parent;
                while (up != model.none and !nodes[up].layered()) up = nodes[up].parent;
                const inner = up != model.none and nodes[up].image != model.none;
                const box = c.edge(s.clipped(@intCast(at))).rect;
                if (!inner and !model.touches(box, rects)) continue;
                n.image = used;
                used += 1;
            }
        }
        c.used_layers = used;
        while (c.layers.items.len < used) try c.layers.append(c.gpa, .{});
        while (!c.owns and c.layers.items.len > layered(&c.scenes)) {
            try t.hold(layer_parts);
            c.drop(c.layers.pop().?);
        }
        for (&c.scenes, 0..) |*s, index| {
            var at = s.now.nodes.items.len;
            while (at > 0) {
                at -= 1;
                if (s.now.nodes.items[at].image == model.none) continue;
                try c.paint(s, index, @intCast(at), shown);
            }
        }
        const clear = cleared(t.blended, background);
        const view = [2]f32{ @floatFromInt(t.canvas.width), @floatFromInt(t.canvas.height) };
        for (areas, rects) |area, rect| {
            const buffer = try t.draw(&t.canvas, clear, area);
            for (&c.scenes, 0..) |*s, index| {
                const pass: Pass = .{
                    .buffer = buffer,
                    .scene = index,
                    .view = view,
                    .origin = @splat(0),
                };
                try c.run(pass, s, rect, null, shown);
            }
            t.drawn();
        }
    }

    fn edge(c: *const Canvas, k: ?zui.Clip) zui.Clip {
        const s = c.size.scale;
        const w: f32 = @floatFromInt(c.target.width);
        const h: f32 = @floatFromInt(c.target.height);
        return k orelse .{ .rect = .{ .w = w / s, .h = h / s } };
    }

    fn paint(c: *Canvas, s: *Scene, index: usize, at: u16, shown: *zui.Frame) !void {
        const t = c.target;
        const n = s.now.nodes.items[at];
        const corners = c.deviceBox(c.edge(s.clipped(at)).rect);
        const wide: i32 = @intCast(t.width);
        const high: i32 = @intCast(t.height);
        const left = std.math.clamp(corners[0], 0, wide - 1);
        const top = std.math.clamp(corners[1], 0, high - 1);
        const right = std.math.clamp(corners[2], left + 1, wide);
        const bottom = std.math.clamp(corners[3], top + 1, high);
        const layer = &c.layers.items[n.image];
        const box = [4]i32{ left, top, right - left, bottom - top };
        layer.box = box;
        const size = [2]u32{ @intCast(right - left), @intCast(bottom - top) };
        const key = s.layerKey(at, box);
        const grown = layer.image.width < size[0] or layer.image.height < size[1];
        if (key != 0 and key == layer.key and !grown) return;
        layer.key = 0;
        if (grown) {
            const shape: targets.Shape = .{
                .width = @max(size[0], layer.image.width),
                .height = @max(size[1], layer.image.height),
            };
            try t.hold(4);
            const usage = vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | vk.VK_IMAGE_USAGE_SAMPLED_BIT;
            var image = try Image.create(t.device, shape, gpu.color_format, usage);
            errdefer image.destroy(t.device);
            const set = try c.pipelines.textureSet(image.view);
            c.drop(layer.*);
            layer.* = .{ .image = image, .set = set, .box = box };
        }
        const full = vk.VkRect2D{
            .offset = .{ .x = 0, .y = 0 },
            .extent = .{ .width = layer.image.width, .height = layer.image.height },
        };
        const buffer = try t.draw(&layer.image, .{ 0, 0, 0, 0 }, full);
        const pass: Pass = .{
            .buffer = buffer,
            .scene = index,
            .view = .{ @floatFromInt(layer.image.width), @floatFromInt(layer.image.height) },
            .origin = .{ @floatFromInt(left), @floatFromInt(top) },
        };
        const scale = c.size.scale;
        const area: zui.Rect = .{
            .x = pass.origin[0] / scale,
            .y = pass.origin[1] / scale,
            .w = @as(f32, @floatFromInt(size[0])) / scale,
            .h = @as(f32, @floatFromInt(size[1])) / scale,
        };
        try c.run(pass, s, area, at, shown);
        t.drawn();
        try t.move(&layer.image, read_layout);
        if (n.blur > 0) try c.soften(layer, n.blur * scale);
        layer.key = key;
    }

    fn soften(c: *Canvas, layer: *Layer, reach: f32) !void {
        const t = c.target;
        const down: u32 = if (reach < 4) 1 else if (reach < 16) 2 else 4;
        const width = @max(1, layer.image.width / down);
        const height = @max(1, layer.image.height / down);
        if (layer.soft.width != width or layer.soft.height != height) {
            try t.hold(2);
            const usage = vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | vk.VK_IMAGE_USAGE_SAMPLED_BIT;
            const shape: targets.Shape = .{ .width = width, .height = height };
            var image = try Image.create(t.device, shape, gpu.color_format, usage);
            errdefer image.destroy(t.device);
            const set = try c.pipelines.textureSet(image.view);
            if (layer.soft.handle != null) t.retire(.{ .image = layer.soft });
            if (layer.soft_set != null) t.retire(.{ .set = layer.soft_set });
            layer.soft = image;
            layer.soft_set = set;
        }
        const full = vk.VkRect2D{
            .offset = .{ .x = 0, .y = 0 },
            .extent = .{ .width = width, .height = height },
        };
        const buffer = try t.draw(&layer.soft, .{ 0, 0, 0, 0 }, full);
        const d = &t.device.d;
        const p = c.pipelines;
        const wide: f32 = @floatFromInt(layer.image.width);
        const most = layer.limit(layer.image);
        const values: pipes.Filter = .{
            .destination = .{ -1, -1, 2, 2 },
            .edge_width = @splat(0),
            .edge_box = .{ 0, 0, 1, 1 },
            .layer_box = .{ 0, 0, 1, 1 },
            .filter_value = .{ 1, 1, 1, 0 },
            .blur = .{ reach / 12 / wide, 0, most[0], most[1] },
        };
        const graphics = vk.VK_PIPELINE_BIND_POINT_GRAPHICS;
        d.vkCmdBindPipeline(buffer, graphics, try p.filter());
        const filter = p.filter_layout;
        d.vkCmdBindDescriptorSets(buffer, graphics, filter, 0, 1, &layer.set, 0, null);
        d.vkCmdPushConstants(buffer, filter, pipes.stages, 0, @sizeOf(pipes.Filter), &values);
        d.vkCmdDraw(buffer, 4, 1, 0, 0);
        t.drawn();
        try t.move(&layer.soft, read_layout);
    }

    fn run(c: *Canvas, pass: Pass, s: *Scene, area: zui.Rect, from: ?u16, shown: *zui.Frame) !void {
        const first = c.steps.items.len;
        defer c.steps.shrinkRetainingCapacity(first);
        try s.steps(area, from, &c.steps);
        if (c.steps.items.len == first) return;
        try c.program(pass);
        const d = &c.target.device.d;
        const base = c.stores[@backingInt(Record.instances)].base[pass.scene];
        for (c.steps.items[first..]) |step| switch (step) {
            .draw => |range| {
                d.vkCmdDraw(pass.buffer, 6, range.count, 0, base + range.first);
                shown.instances += range.count;
                shown.draws += 1;
            },
            .layer => |at| {
                const n = s.now.nodes.items[at];
                if (n.image == model.none) continue;
                const own: ?zui.Clip = if (n.box()) |r| .{ .rect = r } else null;
                try c.composite(pass, n, c.edge(if (n.fade == null) s.clipped(at) else own));
                try c.program(pass);
            },
        };
    }

    fn program(c: *Canvas, pass: Pass) !void {
        const d = &c.target.device.d;
        const p = c.pipelines;
        const graphics = vk.VK_PIPELINE_BIND_POINT_GRAPHICS;
        d.vkCmdBindPipeline(pass.buffer, graphics, try p.program());
        d.vkCmdBindDescriptorSets(pass.buffer, graphics, p.program_layout, 0, 1, &c.set, 0, null);
        var bases: [4]u32 = undefined;
        for (&bases, c.stores[1..]) |*base, store| base.* = store.base[pass.scene];
        const push: pipes.Push = .{
            .view = pass.view,
            .origin = pass.origin,
            .scale = c.size.scale,
            .now = c.now,
            .bases = bases,
        };
        const size = @sizeOf(pipes.Push);
        d.vkCmdPushConstants(pass.buffer, p.program_layout, pipes.stages, 0, size, &push);
    }

    fn composite(c: *Canvas, pass: Pass, n: model.Node, k: zui.Clip) !void {
        const r = k.rect;
        const d = &c.target.device.d;
        const p = c.pipelines;
        const layer = c.layers.items[n.image];
        const scale = c.size.scale;
        const at = [2]f32{ @floatFromInt(layer.box[0]), @floatFromInt(layer.box[1]) };
        const size = [2]f32{ @floatFromInt(layer.image.width), @floatFromInt(layer.image.height) };
        const spread = n.blur * scale / 12 / size[1];
        const most = layer.limit(layer.soft);
        const values: pipes.Filter = .{
            .destination = .{
                2 * (at[0] - pass.origin[0]) / pass.view[0] - 1,
                2 * (at[1] - pass.origin[1]) / pass.view[1] - 1,
                2 * size[0] / pass.view[0],
                2 * size[1] / pass.view[1],
            },
            .edge_width = n.fade orelse @splat(0),
            .edge_box = .{ r.x, r.y, r.w, r.h },
            .layer_box = .{ at[0] / scale, at[1] / scale, size[0] / scale, size[1] / scale },
            .filter_value = .{ 1, 1, 1, k.radius },
            .blur = if (n.blur > 0) .{ 0, spread, most[0], most[1] } else @splat(0),
        };
        const graphics = vk.VK_PIPELINE_BIND_POINT_GRAPHICS;
        d.vkCmdBindPipeline(pass.buffer, graphics, try p.filter());
        const filter = p.filter_layout;
        const source = if (n.blur > 0) &layer.soft_set else &layer.set;
        d.vkCmdBindDescriptorSets(pass.buffer, graphics, filter, 0, 1, source, 0, null);
        d.vkCmdPushConstants(pass.buffer, filter, pipes.stages, 0, @sizeOf(pipes.Filter), &values);
        d.vkCmdDraw(pass.buffer, 4, 1, 0, 0);
    }
};

fn layered(scenes: []const Scene) usize {
    var count: usize = 0;
    for (scenes) |*s| {
        for (s.now.nodes.items) |n| count += @intFromBool(n.layered());
    }
    return count;
}

fn logical(c: *const Canvas, area: vk.VkRect2D) zui.Rect {
    const s = c.size.scale;
    return .{
        .x = @as(f32, @floatFromInt(area.offset.x)) / s,
        .y = @as(f32, @floatFromInt(area.offset.y)) / s,
        .w = @as(f32, @floatFromInt(area.extent.width)) / s,
        .h = @as(f32, @floatFromInt(area.extent.height)) / s,
    };
}

fn blocks(size: u32) u32 {
    return (@max(1, size) + 3) / 4;
}

pub fn placeOf(page: u32) Place {
    return .{ .texture = @truncate(page >> 16), .layer = @truncate(page) };
}

pub fn texelBytes(class: u8) u32 {
    return if (class == glyphs or class == paths) 1 else 4;
}

fn pixel(value: f32) i32 {
    return @intFromFloat(std.math.clamp(value, -1 << 20, 1 << 20));
}

test "an upload after the first waits only when the byte cap is spent" {
    try std.testing.expect(!deferred(0, 64 << 20));
    try std.testing.expect(!deferred(1 << 20, 1 << 20));
    try std.testing.expect(deferred(1 << 20, (1 << 20) + 1));
}

fn square(t: *Textures, key: []const u8, side: u32) !void {
    const bytes = try std.testing.allocator.alloc(u8, side * side * 4);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 0);
    try t.store(key, .{ .format = .rgba8, .width = side, .height = side, .bytes = bytes }, false);
}

test "trim drops the oldest chunk when chunks hold more than the limit" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const keys = [_][]const u8{ "a", "b", "c" };
    for (keys, [_]u32{ 100, 200, 400 }) |key, side| try square(&t, key, side);
    for ([_][]const u8{ "b", "a", "c" }) |key| {
        t.frame += 1;
        _ = t.picture(key, 0);
    }
    t.builds[0] += 1;
    const chunks = [2]u8{ t.pictures.get("a").?.texture, t.pictures.get("c").?.texture };
    t.trim(weight(t.slots[chunks[0]]) + weight(t.slots[chunks[1]]));
    try std.testing.expect(t.pictures.get("b") == null);
    try std.testing.expect(t.pictures.get("a") != null and t.pictures.get("c") != null);
}

test "a 2048 pixel picture halves into the 1024 class" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    try square(&t, "a", 2048);
    const entry = t.pictures.get("a") orelse return error.TestUnexpectedResult;
    const sizes = [3]u32{ entry.width, entry.height, entry.side };
    try std.testing.expectEqual([3]u32{ 1024, 1024, 1024 }, sizes);
    try std.testing.expectEqual(1024 * 1024 * 4, t.uploads.items[0].bytes.len);
}

test "a 4097 pixel picture halves three times with 2x2 means" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const bytes = try std.testing.allocator.alloc(u8, 4097 * 2 * 4);
    defer std.testing.allocator.free(bytes);
    for (bytes, 0..) |*byte, at| byte.* = @intCast((at / 4) % 251);
    try t.store("a", .{ .format = .rgba8, .width = 4097, .height = 2, .bytes = bytes }, false);
    const entry = t.pictures.get("a") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual([2]u32{ 513, 1 }, [2]u32{ entry.width, entry.height });
    const out = t.uploads.items[0].bytes;
    try std.testing.expectEqual(513 * 4, out.len);
    const texels = [3]u8{ out[0], out[256 * 4], out[512 * 4] };
    try std.testing.expectEqual([3]u8{ 44, 84, 121 }, texels);
    try std.testing.expectEqualSlices(u8, &.{ 121, 121, 121, 121 }, out[512 * 4 ..]);
}

test "halving keeps the last column and row of an odd picture" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const bytes = try std.testing.allocator.alloc(u8, 2049 * 3 * 4);
    defer std.testing.allocator.free(bytes);
    for (bytes, 0..) |*byte, at| {
        const edge = (at / 4) % 2049 == 2048 or at / 4 / 2049 == 2;
        byte.* = if (edge) 255 else 0;
    }
    try t.store("a", .{ .format = .rgba8, .width = 2049, .height = 3, .bytes = bytes }, false);
    const entry = t.pictures.get("a") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual([2]u32{ 513, 1 }, [2]u32{ entry.width, entry.height });
    const out = t.uploads.items[0].bytes;
    const texels = [3]u8{ out[0], out[511 * 4], out[512 * 4] };
    try std.testing.expectEqual([3]u8{ 128, 128, 255 }, texels);
}

test "a 2048 pixel picture with two levels uploads level 1" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const top = 2048 * 2048 * 4;
    const bytes = try std.testing.allocator.alloc(u8, top + 1024 * 1024 * 4);
    defer std.testing.allocator.free(bytes);
    for (bytes, 0..) |*byte, at| byte.* = @truncate(at % 253);
    const pixels: zui.Pixels = .{
        .format = .rgba8,
        .width = 2048,
        .height = 2048,
        .levels = 2,
        .bytes = bytes,
    };
    try t.store("a", pixels, false);
    const entry = t.pictures.get("a") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(1024, entry.width);
    try std.testing.expectEqualSlices(u8, bytes[top..], t.uploads.items[0].bytes);
}

test "a bc7 picture whose smallest level is over 1024 pixels is not kept" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const bytes = try std.testing.allocator.alloc(u8, 512 * 512 * 16);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 0);
    try t.store("a", .{ .format = .bc7, .width = 2048, .height = 2048, .bytes = bytes }, true);
    try std.testing.expect(t.pictures.get("a") == null);
}

test "the eight 256 pixel covers of a grid row are due in one frame however long its build ran" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const keys = [_][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h", "i" };
    for (keys) |key| try square(&t, key, 256);
    t.running = true;
    for (keys[0..8]) |key| {
        const at = t.due(key) orelse return error.TestUnexpectedResult;
        t.sent(t.uploads.orderedRemove(at));
    }
    try std.testing.expect(t.due("i") == null);
}

test "a picture asked for uploads at once while the frame cap allows" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    for ([_][]const u8{ "a", "b", "c" }) |key| try square(&t, key, 512);
    t.start();
    for ([_][]const u8{ "a", "b" }) |key| {
        const at = t.due(key) orelse return error.TestUnexpectedResult;
        t.sent(t.uploads.orderedRemove(at));
    }
    try std.testing.expect(t.due("c") == null);
    try std.testing.expectEqual(1, t.uploads.items.len);
}

test "a path that opens a new page queues the page and its mask in a full upload list" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    try t.uploads.ensureTotalCapacityPrecise(std.testing.allocator, 1);
    const corners = [_]zui.Command{
        .{ .move = .{ 0, 0 } },
        .{ .line = .{ 16, 0 } },
        .{ .line = .{ 0, 16 } },
    };
    const shape: zui.Path = .{ .commands = &corners, .fill = .{ .color = .{ 1, 1, 1, 1 } } };
    const spot = try t.path(shape, .{ 1, 1 }, .fill, 0) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(2, t.uploads.items.len);
    for (t.uploads.items) |u| try std.testing.expectEqual(spot.texture, u.texture);
    try std.testing.expectEqual(0, t.uploads.items[0].bytes.len);
    try std.testing.expectEqual(@as(usize, spot.width) * spot.height, t.uploads.items[1].bytes.len);
}

test "chunks of a class start with one layer and double up to the class depth" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    var names: [20][3]u8 = undefined;
    for (&names, 0..) |*name, at| _ = try std.fmt.bufPrint(name, "k{d:0>2}", .{at});
    for (&names) |*name| try square(&t, name, 512);
    var layers: [5]u16 = undefined;
    for (&layers, t.slots[0..5]) |*count, slots| count.* = slots.layers;
    try std.testing.expectEqual([5]u16{ 1, 2, 4, 8, 16 }, layers);
    try std.testing.expectEqual(512 * 512 * 16 * 4 / 3 * 4, weight(t.slots[4]));
    try std.testing.expectEqual(16, t.depth(pictures + 2));
    try std.testing.expectEqual(null, t.needy(4));
}

test "a class asks for a spare chunk when less than a quarter of its next chunk is free" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    try square(&t, "a", 128);
    try std.testing.expectEqual(pictures, t.needy(4).?);
    t.drop("a");
    try std.testing.expectEqual(null, t.needy(4));
}

test "a spare chunk is used last and trim drops it last" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    try square(&t, "x", 256);
    try square(&t, "a", 128);
    t.drop("x");
    t.slots[0].layers = 1;
    t.slots[0].class = pictures;
    t.slots[1].layers = 2;
    try t.slots[1].free.ensureTotalCapacity(std.testing.allocator, 2);
    try square(&t, "b", 128);
    try std.testing.expectEqual(1, t.pictures.get("b").?.texture);
    t.trim(weight(t.slots[1]));
    try std.testing.expectEqual(0, t.pictures.count());
    try std.testing.expectEqual(pictures, t.slots[0].class);
    t.trim(0);
    try std.testing.expectEqual(empty, t.slots[0].class);
}

var submits: u32 = 0;

fn ended(_: vk.VkCommandBuffer) callconv(.c) vk.VkResult {
    return vk.VK_SUCCESS;
}

fn submitted(
    _: vk.VkQueue,
    _: u32,
    _: [*c]const vk.VkSubmitInfo,
    _: vk.VkFence,
) callconv(.c) vk.VkResult {
    submits += 1;
    return vk.VK_SUCCESS;
}

fn stamped(
    _: vk.VkCommandBuffer,
    _: vk.VkPipelineStageFlags,
    _: vk.VkQueryPool,
    _: u32,
) callconv(.c) void {}

test "a frame without damage still submits its recorded uploads" {
    var device: gpu.Device = undefined;
    device.d.vkEndCommandBuffer = &ended;
    device.d.vkQueueSubmit = &submitted;
    device.d.vkCmdWriteTimestamp = &stamped;
    var target: targets.Target = .{ .device = &device, .width = 8, .height = 8, .whole = false };
    target.recording = true;
    var c: Canvas = undefined;
    c.target = &target;
    var atlas: Atlas = undefined;
    atlas.pending = null;
    c.atlas = &atlas;
    var shown: zui.Frame = .{ .drawn = false, .more = false, .instances = 0, .draws = 0 };
    submits = 0;
    try std.testing.expect(!c.show(true, .{ 0, 0, 0, 1 }, &shown));
    try std.testing.expectEqual(1, submits);
    try std.testing.expect(!target.recording and !target.changed());
}

var waited: ?u64 = null;

fn waiting(
    _: vk.VkDevice,
    _: u32,
    _: [*c]const vk.VkFence,
    _: vk.VkBool32,
    timeout: u64,
) callconv(.c) vk.VkResult {
    waited = timeout;
    return vk.VK_TIMEOUT;
}

test "a slot still in use makes commands fail at once and keeps the slot" {
    var device: gpu.Device = undefined;
    device.d.vkWaitForFences = &waiting;
    var target: targets.Target = .{ .device = &device, .width = 8, .height = 8 };
    target.slots[1].pending = true;
    try std.testing.expectError(error.Busy, target.commands());
    try std.testing.expectEqual(0, waited.?);
    try std.testing.expectEqual(0, target.slot);
    try std.testing.expect(!target.recording);
}

test "a tapped frame comes back in order once its slot is free and never waits" {
    var device: gpu.Device = undefined;
    device.d.vkWaitForFences = &waiting;
    var target: targets.Target = .{ .device = &device, .width = 8, .height = 8, .whole = false };
    try std.testing.expect(try target.tapped() == null);
    try std.testing.expect(target.tapping and target.whole);
    target.shots[0] = .{ .count = 1, .slot = 0, .round = 1, .ns = 5 };
    target.shots[1] = .{ .count = 1, .slot = 1, .round = 1, .ns = 6 };
    target.shot = 2;
    target.unread = 2;
    target.slots[0] = .{ .round = 1, .pending = true };
    target.slots[1].round = 1;
    waited = null;
    try std.testing.expect(try target.tapped() == null);
    try std.testing.expectEqual(0, waited.?);
    target.slots[0].round = 2;
    try std.testing.expectEqual(5, (try target.tapped()).?.ns);
    try std.testing.expectEqual(6, (try target.tapped()).?.ns);
    try std.testing.expect(try target.tapped() == null);
}

test "damage joins only the rectangles that overlap" {
    var target: targets.Target = .{ .device = undefined, .width = 100, .height = 100 };
    target.whole = false;
    for ([_][4]i32{ .{ 0, 0, 10, 10 }, .{ 90, 90, 100, 100 }, .{ 5, 5, 20, 20 } }) |box| {
        target.addDamage(box);
    }
    try std.testing.expectEqual(2, target.damaged);
    try std.testing.expectEqual(90, target.damage[0].offset.x);
    try std.testing.expectEqual(20, target.damage[1].extent.width);
    target.addDamage(.{ 15, 15, 95, 95 });
    try std.testing.expectEqual(1, target.damaged);
    try std.testing.expectEqual(100, target.damage[0].extent.height);
}

test "a clear keeps the background alpha only on a blended surface" {
    const background = zui.Color{ 0.5, 0.25, 1, 0.5 };
    try std.testing.expectEqual([4]f32{ 0.25, 0.125, 0.5, 0.5 }, cleared(true, background));
    try std.testing.expectEqual([4]f32{ 0.5, 0.25, 1, 1 }, cleared(false, background));
    try std.testing.expectEqual([4]f32{ 0, 0, 0, 0 }, cleared(true, .{ 1, 1, 1, -1 }));
    try std.testing.expectEqual([4]f32{ 1, 1, 1, 1 }, cleared(true, .{ 1, 1, 1, 2 }));
}

test "memory adds the bytes of each kind of allocation" {
    var frames = [2]Image{ .{ .width = 4, .height = 2 }, .{ .width = 4, .height = 2 } };
    var target: targets.Target = .{ .device = undefined, .width = 4, .height = 2 };
    target.frames = &frames;
    target.canvas.footprint = 100;
    target.slots[1].staging.footprint = 1 << 20;
    var c: Canvas = undefined;
    c.target = &target;
    var atlas: Atlas = undefined;
    c.atlas = &atlas;
    c.atlas.arrays = @splat(.{});
    c.atlas.held = @splat(empty);
    c.stores = @splat(.{});
    c.layers = .empty;
    for ([_]u8{ glyphs, paths, pictures, pictures + 5 }, 0..) |class, at| {
        c.atlas.held[at] = class;
        c.atlas.arrays[at].footprint = 1000 * (at + 1);
    }
    c.stores[2].buffer.footprint = 64;
    const m = c.memory();
    try std.testing.expectEqual(2, m.images);
    try std.testing.expectEqual(64, m.swapchain);
    try std.testing.expectEqual(100, m.canvas);
    const kinds = [3]u64{ m.glyphs, m.paths, m.pictures };
    try std.testing.expectEqual([3]u64{ 1000, 2000, 7000 }, kinds);
    try std.testing.expectEqual(4, m.chunks);
    try std.testing.expectEqual(64, m.records);
    try std.testing.expectEqual(1 << 20, m.staging);
}

test "a layer is kept only while a scene has a group that needs one" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    var scenes = [2]Scene{
        Scene.init(std.testing.allocator, &t, 0),
        Scene.init(std.testing.allocator, &t, 1),
    };
    defer for (&scenes) |*s| s.deinit();
    const fill: zui.Fill = .{ .color = @splat(1) };
    const box: zui.Item = .{ .box = .{ .rect = .{ .w = 8, .h = 8 }, .fill = fill } };
    for ([_]f32{ 8, 0 }, [_]usize{ 1, 0 }) |blur, count| {
        scenes[1].begin();
        scenes[1].push(1, .{ .blur = blur });
        scenes[1].item(2, box);
        scenes[1].pop();
        scenes[1].end();
        try std.testing.expectEqual(count, layered(&scenes));
    }
}

test "trim waits for no slot and reports a slot that the GPU still uses" {
    var device: gpu.Device = undefined;
    device.d.vkWaitForFences = &waiting;
    var target: targets.Target = .{ .device = &device, .width = 8, .height = 8 };
    target.slots[0].pending = true;
    waited = null;
    try std.testing.expect(!target.trim(0));
    try std.testing.expectEqual(0, waited.?);
    target.slots[0].pending = false;
    try std.testing.expect(target.trim(0));
}

test "a lean atlas keeps keyed upload bytes in pages and other bytes in its allocator" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    try std.testing.expectEqual(std.heap.page_allocator.vtable, t.heap(true).vtable);
    try std.testing.expectEqual(t.gpa.vtable, t.heap(false).vtable);
    try square(&t, "a", 128);
    try std.testing.expect(t.uploads.items[0].key != null);
    t.drop("a");
    try square(&t, "b", 128);
    var owned = try Textures.init(std.testing.allocator);
    defer owned.deinit();
    owned.lean = false;
    try square(&owned, "a", 128);
    try std.testing.expectEqual(owned.gpa.vtable, owned.heap(true).vtable);
}

test "a picture without mips keeps level 0 only in a chunk of one level" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const bytes = try std.testing.allocator.alloc(u8, 300 * 300 * 4 + 150 * 150 * 4);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 7);
    const pixels: zui.Pixels = .{
        .format = .rgba8,
        .width = 300,
        .height = 300,
        .levels = 2,
        .bytes = bytes,
        .mips = false,
    };
    try t.store("a", pixels, false);
    const entry = t.pictures.get("a") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(1, entry.levels);
    try std.testing.expectEqual(300 * 300 * 4, t.uploads.items[0].bytes.len);
    try std.testing.expectEqual(1, chunk(t.slots[entry.texture].class).levels);
    try std.testing.expectEqual(512 * 512 * 4, weight(t.slots[entry.texture]));
    try square(&t, "b", 300);
    const mipped = t.slots[t.pictures.get("b").?.texture];
    try std.testing.expectEqual(10, chunk(mipped.class).levels);
    try std.testing.expectEqual(512 * 512 * 4 / 3 * 4, weight(mipped));
}

test "an atlas of an owned canvas gives each chunk the full class depth at once" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    t.lean = false;
    try square(&t, "a", 512);
    try std.testing.expectEqual(pictures + 2, t.slots[0].class);
    try std.testing.expectEqual(16, t.slots[0].layers);
    try std.testing.expectEqual(chunk(glyphs).layers, t.depth(glyphs));
}

test "a new path gets a spot when paths still in use keep every path chunk busy" {
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const corners = [_]zui.Command{
        .{ .move = .{ 0, 0 } },
        .{ .line = .{ 16, 0 } },
        .{ .line = .{ 0, 16 } },
    };
    const shape: zui.Path = .{ .commands = &corners, .fill = .{ .color = .{ 1, 1, 1, 1 } } };
    var live: [2]?f32 = .{ null, null };
    var first: ?u8 = null;
    for (0..64) |at| {
        t.builds[0] += 1;
        const size = 24 + @as(f32, @floatFromInt(at)) / 8;
        const spot = try t.path(shape, @splat(size), .fill, 0);
        try std.testing.expect(spot != null);
        first = first orelse spot.?.texture;
        if (live[0] == null) live[0] = size;
        if (live[1] == null and spot.?.texture != first.?) live[1] = size;
        for (live) |kept| {
            const k = kept orelse continue;
            try std.testing.expect(try t.path(shape, @splat(k), .fill, 0) != null);
        }
    }
}
