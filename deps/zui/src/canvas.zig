// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const model = @import("scene.zig");
const vector = @import("path.zig");
const features = @import("features.zig");
const glass = @import("glass.zig");
const surf = @import("surface.zig");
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
pub const paths: u8 = 2;
pub const pictures: u8 = 3;
pub const colored_page: u32 = 1 << 31;
pub const seat_count = 8;
pub const canvas_scenes = 4;
pub const scene_ids = seat_count * canvas_scenes;

const upload_bytes = 2 << 20;
const epoch_limit_ns = 1000 * std.time.ns_per_s;
const sides = [4]u32{ 128, 256, 512, 1024 };
const depths = [4]u16{ 64, 64, 16, 8 };
pub const empty: u8 = 0xff;
pub const surface_class: u8 = 0xfd;
pub const external_class: u8 = 0xfc;
const path_chunks = 2;
const max_path_chunks = 16;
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
    format: vk.VkFormat, side: u32, levels: u32, layers: u16, block: bool = false,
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
    texture: u8, layer: u16, width: u32, height: u32, side: u32, levels: u8,
    tex_h: u32 = 0, ready: bool = false, used: u64 = 0, seen: [scene_ids]u64 = @splat(0),
};

pub const Spot = struct {
    texture: u8, layer: u16, x: u16, y: u16, width: u16, height: u16, origin: [2]f32,
};

pub const Place = struct { texture: u8, layer: u16 };

const Slots = struct {
    class: u8 = empty, layers: u16 = 0, count: u16 = 0, live: u16 = 0, stale: bool = false,
    used: u64 = 0, seen: [scene_ids]u64 = @splat(0), free: std.ArrayList(u16) = .empty,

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
    texture: u8, layer: u16, x: u32 = 0, y: u32 = 0, width: u32 = 0, height: u32 = 0,
    levels: u8 = 1, row: u32 = 0, bytes: []u8 = &.{}, key: ?[]const u8 = null,
    shown: u64 = std.math.maxInt(u64), immediate: bool = false,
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
    surfaces: [pipes.arrays]surf.SlotInfo = @splat(.{}),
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
        const u = t.uploads.items[at];
        if (!u.immediate and deferred(t.uploaded, u.bytes.len)) return null;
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
        var free_slots: usize = 0;
        for (&t.slots, 0..) |*slots, index| {
            if (slots.class == empty) {
                free_slots += 1;
                if (open == null) open = index;
            }
            if (slots.class != class or slots.stale) continue;
            held += 1;
            if (slots.live == 0) spare = index;
            if (slots.live == 0) continue;
            const layer = slots.take() orelse continue;
            return .{ .texture = @intCast(index), .layer = layer };
        }
        const path_cap: usize = if (free_slots > 8) max_path_chunks else path_chunks;
        if (class == paths and held >= path_cap and spare == null) return null;
        const index = spare orelse open orelse return null;
        const slots = &t.slots[index];
        if (spare == null) slots.layers = t.depth(class);
        slots.free.ensureTotalCapacity(t.gpa, slots.layers) catch return null;
        slots.class = class;
        return .{ .texture = @intCast(index), .layer = slots.take().? };
    }

    pub fn needy(t: *const Textures, share: u32) ?u8 {
        var free: [classes]u32 = @splat(0);
        var present: [classes]bool = @splat(false);
        for (t.slots) |slots| {
            if (slots.class == empty or slots.class >= external_class) continue;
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

    pub fn depth(t: *const Textures, class: u8) u16 {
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
        t.surfaces[texture] = .{};
    }

    pub fn heap(t: *const Textures, keyed: bool) Allocator {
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
            if (isBucketPicture(slots.class) and slots.live == 0) {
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
            .texture = place.texture, .layer = place.layer, .width = p.width, .height = p.height,
            .side = sides[size],
            .levels = @intCast(@max(1, @min(p.levels, chunk(class).levels))),
        };
        try t.uploads.ensureUnusedCapacity(t.gpa, 1);
        try t.pictures.put(t.gpa, owned, entry);
        const upload: Upload = .{
            .texture = place.texture, .layer = place.layer, .width = p.width, .height = p.height,
            .levels = entry.levels, .row = p.width * 4, .bytes = bytes, .key = owned,
            .shown = 0,
        };
        t.uploads.appendAssumeCapacity(upload);
    }

    pub fn storeFullRes(
        t: *Textures,
        key: []const u8,
        pixels: zui.Pixels,
        opts: surf.SurfaceOptions,
        max_dim: u32,
    ) !void {
        if (comptime !features.active.surfaces) return;
        if (pixels.format != .rgba8) return;
        if (!surf.validateDimensions(pixels.width, pixels.height, max_dim)) return;
        const need = surf.expectedRgbaBytes(pixels.width, pixels.height);
        if (pixels.bytes.len < need) return;
        if (opts.streaming) {
            if (t.pictures.getPtr(key)) |existing| {
                const idx = existing.texture;
                const info = &t.surfaces[idx];
                if (t.slots[idx].class == surface_class and
                    info.width == pixels.width and info.height == pixels.height)
                {
                    const layer = info.nextLayer();
                    t.unqueue(idx, layer);
                    const mem = t.heap(true);
                    const bytes = try mem.dupe(u8, pixels.bytes[0..need]);
                    errdefer mem.free(bytes);
                    existing.layer = layer;
                    const owned = t.pictures.getEntry(key).?.key_ptr.*;
                    try t.uploads.append(t.gpa, .{
                        .texture = idx,
                        .layer = layer,
                        .width = pixels.width,
                        .height = pixels.height,
                        .levels = 1,
                        .row = pixels.width * 4,
                        .bytes = bytes,
                        .key = owned,
                        .shown = std.math.maxInt(u64),
                        .immediate = true,
                    });
                    return;
                }
            }
        }
        t.drop(key);
        const idx: u8 = for (t.slots, 0..) |slots, at| {
            if (slots.class == empty) break @intCast(at);
        } else return;
        const layers: u16 = if (opts.streaming and opts.double_buffered) 2 else 1;
        t.slots[idx].class = surface_class;
        t.slots[idx].layers = layers;
        t.slots[idx].count = layers;
        t.slots[idx].live = layers;
        t.slots[idx].used = t.frame;
        t.surfaces[idx] = .{
            .width = pixels.width,
            .height = pixels.height,
            .streaming = opts.streaming,
            .layers = layers,
            .active_layer = 0,
        };
        errdefer t.clear(idx);
        const mem = t.heap(true);
        const bytes = try mem.dupe(u8, pixels.bytes[0..need]);
        errdefer mem.free(bytes);
        const owned = try t.gpa.dupe(u8, key);
        errdefer t.gpa.free(owned);
        const entry: Picture = .{
            .texture = idx,
            .layer = 0,
            .width = pixels.width,
            .height = pixels.height,
            .side = pixels.width,
            .tex_h = pixels.height,
            .levels = 1,
        };
        try t.uploads.ensureUnusedCapacity(t.gpa, 1);
        try t.pictures.put(t.gpa, owned, entry);
        t.uploads.appendAssumeCapacity(.{
            .texture = idx,
            .layer = 0,
            .width = pixels.width,
            .height = pixels.height,
            .levels = 1,
            .row = pixels.width * 4,
            .bytes = bytes,
            .key = owned,
            .shown = if (opts.streaming) std.math.maxInt(u64) else 0,
            .immediate = opts.streaming,
        });
    }

    pub fn attachExternal(t: *Textures, key: []const u8, width: u32, height: u32) !?u8 {
        if (comptime !features.active.external_import) return null;
        t.drop(key);
        const idx: u8 = for (t.slots, 0..) |slots, at| {
            if (slots.class == empty) break @intCast(at);
        } else return null;
        t.slots[idx].class = external_class;
        t.slots[idx].layers = 1;
        t.slots[idx].count = 1;
        t.slots[idx].live = 1;
        t.slots[idx].used = t.frame;
        t.surfaces[idx] = .{
            .width = width,
            .height = height,
            .external = true,
            .layers = 1,
        };
        errdefer t.clear(idx);
        const owned = try t.gpa.dupe(u8, key);
        errdefer t.gpa.free(owned);
        try t.pictures.put(t.gpa, owned, .{
            .texture = idx,
            .layer = 0,
            .width = width,
            .height = height,
            .side = width,
            .tex_h = height,
            .levels = 1,
            .ready = true,
        });
        return idx;
    }

    pub fn drop(t: *Textures, key: []const u8) void {
        const entry = t.pictures.fetchRemove(key) orelse return;
        const class = t.slots[entry.value.texture].class;
        if (class == surface_class or class == external_class) {
            t.clear(entry.value.texture);
        } else {
            t.give(entry.value.texture, entry.value.layer);
        }
        t.gpa.free(entry.key);
    }

    pub fn trim(t: *Textures, limit_bytes: u64) void {
        var total: u64 = 0;
        for (t.slots) |slots| {
            if (isBucketPicture(slots.class)) total += weight(slots);
        }
        while (total > limit_bytes) {
            var chosen: ?usize = null;
            var least: u64 = std.math.maxInt(u64);
            for (t.slots, 0..) |slots, index| {
                if (!isBucketPicture(slots.class)) continue;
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

pub fn isBucketPicture(class: u8) bool {
    return class >= pictures and class < external_class;
}

pub fn weight(slots: Slots) u64 {
    if (slots.class >= external_class) return 0;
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

pub fn cleared(blended: bool, background: zui.Color) [4]f32 {
    const a = if (blended) std.math.clamp(background[3], 0, 1) else 1;
    return .{ background[0] * a, background[1] * a, background[2] * a, a };
}

pub fn deferred(done: u64, bytes: u64) bool {
    return done > 0 and done + bytes > upload_bytes;
}

const Store = struct {
    buffer: targets.Buffer = .{}, base: [4]u32 = @splat(0),
    cap: [4]u32 = @splat(0), used: [4]u32 = @splat(0),
};

const Layer = struct {
    image: Image = .{}, set: vk.VkDescriptorSet = null, box: [4]i32 = @splat(0),
    soft: Image = .{}, soft_set: vk.VkDescriptorSet = null, key: u64 = 0,

    fn limit(layer: Layer, texels: Image) [2]f32 {
        const V = @Vector(2, f32);
        const box: V = @floatFromInt(@as(@Vector(2, i32), layer.box[2..4].*));
        const full: V = @floatFromInt(@Vector(2, u32){ layer.image.width, layer.image.height });
        const half: V = @floatFromInt(@Vector(2, u32){ texels.width, texels.height });
        return box / full - @as(V, @splat(0.5)) / half;
    }
};

const Pass = struct {
    buffer: vk.VkCommandBuffer, scene: usize, view: [2]f32, origin: [2]f32,
    target: *Image, area: vk.VkRect2D,
};

pub const Canvas = struct {
    gpa: Allocator, target: *targets.Target, pipelines: *pipes.Pipelines, size: zui.Size,
    atlas: *Atlas, seat: u3 = 0, version: u64 = 0, scenes: [canvas_scenes]Scene = undefined,
    stores: [pipes.stores]Store = @splat(.{}), set: vk.VkDescriptorSet = null,
    stale: bool = true, copying: bool = false, layers: std.ArrayList(Layer) = .empty,
    backdrop: Layer = .{}, used_layers: u16 = 0, steps: std.ArrayList(model.Step) = .empty,
    transforms: [4]std.ArrayList(model.TransformRecord) = @splat(.empty),
    motions: [4]std.ArrayList(model.MotionRecord) = @splat(.empty),
    epoch_ns: u64 = 0, now: f32 = 0, spares: bool = false, owns: bool = false,
    exported: [2]zui.Buffer = undefined,
    glass_buf: targets.Buffer = .{},
    glass_used: u32 = 0,
    glass_cap: u32 = 0,
    glass_set: vk.VkDescriptorSet = null,
    glass_views: [2]vk.VkImageView = .{ null, null },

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
        gpa: Allocator, atlas: *Atlas, surface: zui.Surface, size: zui.Size, options: zui.Options,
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
        gpa: Allocator, atlas: *Atlas, display: *anyopaque, size: zui.Size,
        modifiers: []const u64, options: zui.Options,
    ) zui.Error!*Canvas {
        const connection: *system.Connection = @ptrCast(display);
        const count = if (options.images == 0) 2 else options.images;
        const target = targets.Target.openExport(
            connection, size.width, size.height, modifiers, count,
        ) catch return error.Unavailable;
        return adopt(gpa, atlas, target, size, options);
    }

    fn adopt(
        gpa: Allocator, atlas: *Atlas, target: *targets.Target, size: zui.Size, opt: zui.Options,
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
            .gpa = gpa, .target = target, .pipelines = device.pipelines.?,
            .size = size, .atlas = atlas, .seat = seat, .spares = opt.spare,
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
        c.drop(c.backdrop);
        if (c.set != null) t.destroy(.{ .set = c.set });
        if (c.glass_set != null) t.destroy(.{ .set = c.glass_set });
        if (c.glass_buf.handle != null) t.destroy(.{ .buffer = c.glass_buf });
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
            pixel(@floor(r.x * s)), pixel(@floor(r.y * s)),
            pixel(@ceil((r.x + r.w) * s)), pixel(@ceil((r.y + r.h) * s)),
        };
    }

    pub fn pictureFullRes(
        c: *Canvas,
        key: []const u8,
        pixels: zui.Pixels,
        opts: surf.SurfaceOptions,
    ) Allocator.Error!void {
        return c.atlas.pictureFullRes(key, pixels, opts);
    }

    pub fn updateStream(c: *Canvas, key: []const u8, pixels: zui.Pixels) Allocator.Error!void {
        return c.atlas.updateStream(key, pixels);
    }

    pub fn importExternal(c: *Canvas, key: []const u8, desc: surf.ExternalTexture) !void {
        return c.atlas.importExternal(key, desc);
    }

    pub fn dropPicture(c: *Canvas, key: []const u8) void {
        c.atlas.dropPicture(key);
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
        c.drop(c.backdrop);
        c.backdrop = .{};
        if (c.glass_set != null) {
            t.retire(.{ .set = c.glass_set });
            c.glass_set = null;
            c.glass_views = .{ null, null };
        }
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
        m.layers += c.backdrop.image.footprint + c.backdrop.soft.footprint;
        for (c.stores) |store| m.records += store.buffer.footprint;
        for (t.slots) |slot| m.staging += slot.staging.footprint;
        for (t.shots) |shot| m.taps += shot.buffer.footprint;
        return m;
    }

    pub fn buffers(c: *Canvas) []const zui.Buffer {
        const t = c.target;
        for (t.exports, c.exported[0..t.exports.len]) |b, *out| out.* = .{
            .fd = b.fd, .width = b.image.width, .height = b.image.height,
            .stride = b.stride, .offset = b.offset,
            .modifier = b.modifier, .format = exports.fourcc,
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
        c.glass_used = 0;
        const seconds: f64 = @floatFromInt(now_ns -% c.epoch_ns);
        c.now = @floatCast(seconds / std.time.ns_per_s);
        const loaded = !std.meta.isError(c.upload());
        for (&c.scenes) |*s| {
            if (s.whole) c.target.whole = true;
            for (s.damage.items) |rect| c.damage(rect);
            s.damage.clearRetainingCapacity();
            s.whole = false;
        }
        if (!c.target.whole and c.target.damaged > 0) {
            var current: [16]zui.Rect = undefined;
            const n_dmg = c.target.damaged;
            const sc = c.size.scale;
            for (c.target.damage[0..n_dmg], current[0..n_dmg]) |d, *r| r.* = .{
                .x = @as(f32, @floatFromInt(d.offset.x)) / sc,
                .y = @as(f32, @floatFromInt(d.offset.y)) / sc,
                .w = @as(f32, @floatFromInt(d.extent.width)) / sc,
                .h = @as(f32, @floatFromInt(d.extent.height)) / sc,
            };
            for (&c.scenes) |*s| for (s.now.nodes.items, 0..) |n, at| if (n.hasBackdrop()) {
                const reach = if (n.effect != model.none)
                    s.now.effects.items[n.effect].blurReach()
                else
                    n.backdrop_blur;
                const box = c.edge(s.clipped(@intCast(at))).rect;
                if (model.touches(model.widen(box, reach), current[0..n_dmg])) {
                    c.damage(box);
                }
            };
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
                const late = u.key != null and !u.immediate and deferred(t.uploaded, u.bytes.len);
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
            if (s.fresh and !s.keeps) s.now.gradients.clearRetainingCapacity();
            s.fresh = false;
            s.moved = false;
        }
        if (c.copying) try c.guard(transfer, transfer_write, shader_stages, shader_read);
    }

    fn write(c: *Canvas, table: Record) !void {
        const store = &c.stores[@backingInt(table)];
        var counts = store.used;
        var parts: [4]?[]const u8 = @splat(null);
        var fresh: [4]bool = undefined;
        const bytes = std.mem.sliceAsBytes;
        const moving = table == .transforms or table == .motions;
        for (&c.scenes, &parts, &counts, &fresh, 0..) |*s, *part, *count, *rewritten, index| {
            rewritten.* = if (moving) s.moved else s.fresh;
            if (table == .instances) {
                count.* = @intCast(s.now.instances.items.len);
                continue;
            }
            if (!rewritten.*) continue;
            part.* = switch (table) {
                .instances => unreachable,
                .transforms => bytes(c.transforms[index].items),
                .clips => bytes(s.now.clips.items),
                .gradients => bytes(s.now.gradients.items),
                .motions => bytes(c.motions[index].items),
            };
            count.* = @intCast(part.*.?.len / strides[@backingInt(table)]);
        }
        try c.fit(table, counts, fresh);
        for (parts, counts, 0..) |part, count, index| {
            store.used[index] = count;
            if (part) |data| try c.put(table, store.base[index], data);
        }
    }

    fn guard(
        c: *Canvas, from: vk.VkPipelineStageFlags, before: vk.VkAccessFlags,
        to: vk.VkPipelineStageFlags, after: vk.VkAccessFlags,
    ) !void {
        const info = vk.VkMemoryBarrier{
            .sType = vk.VK_STRUCTURE_TYPE_MEMORY_BARRIER,
            .srcAccessMask = before, .dstAccessMask = after,
        };
        const buffer = try c.target.commands();
        c.target.device.d.vkCmdPipelineBarrier(buffer, from, to, 0, 1, &info, 0, null, 0, null);
    }

    fn put(c: *Canvas, table: Record, at: u64, bytes: []const u8) !void {
        if (bytes.len == 0) return;
        const store = &c.stores[@backingInt(table)];
        try c.startCopy();
        const span = try c.target.reserve(bytes.len, 16);
        @memcpy(span.bytes[0..bytes.len], bytes);
        const stride = strides[@backingInt(table)];
        const region = vk.VkBufferCopy{
            .srcOffset = span.offset, .dstOffset = at * stride, .size = bytes.len,
        };
        const buffer = try c.target.commands();
        c.target.device.d.vkCmdCopyBuffer(buffer, span.buffer, store.buffer.handle, 1, &region);
    }

    pub fn ship(c: *Canvas, one: ?usize, areas: []const zui.Rect, from: ?u16) !void {
        c.copying = false;
        const lo = one orelse 0;
        const hi = if (one) |i| i + 1 else c.scenes.len;
        for (areas) |area| {
            for (lo..hi) |index| try c.shipScene(index, area, from);
        }
        if (c.copying) try c.guard(transfer, transfer_write, shader_stages, shader_read);
    }

    fn shipScene(c: *Canvas, index: usize, area: zui.Rect, from: ?u16) !void {
        const s = &c.scenes[index];
        const total = s.now.instances.items.len;
        if (total == 0) return;
        const mark = c.steps.items.len;
        defer c.steps.shrinkRetainingCapacity(mark);
        try s.steps(area, from, &c.steps);
        const base = c.stores[@backingInt(Record.instances)].base[index];
        for (c.steps.items[mark..]) |step| {
            const range = switch (step) { .draw => |r| r, .layer, .backdrop => continue };
            if (range.count == 0) continue;
            var p: usize = range.first >> 8;
            const last = @as(usize, range.first) + range.count - 1;
            const p1 = @min(last >> 8, (total - 1) >> 8);
            while (p <= p1) {
                if ((s.sent.items[p >> 6] >> @intCast(p & 63)) & 1 != 0) {
                    p += 1;
                    continue;
                }
                var end_p = p + 1;
                while (end_p <= p1) : (end_p += 1) {
                    if ((s.sent.items[end_p >> 6] >> @intCast(end_p & 63)) & 1 != 0) break;
                }
                const first_i = p << 8;
                const end_i = @min(end_p << 8, total);
                const bytes = std.mem.sliceAsBytes(s.now.instances.items[first_i..end_i]);
                try c.put(.instances, @as(u64, base) + first_i, bytes);
                while (p < end_p) : (p += 1) {
                    s.sent.items[p >> 6] |= @as(u64, 1) << @intCast(p & 63);
                }
            }
        }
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
        if (class == surface_class) {
            const span = try c.target.reserve(u.bytes.len, 16);
            @memcpy(span.bytes[0..u.bytes.len], u.bytes);
            const region = vk.VkBufferImageCopy{
                .bufferOffset = span.offset,
                .bufferRowLength = u.row / 4,
                .imageSubresource = targets.sublayers(0, u.layer, 1),
                .imageOffset = .{ .x = @intCast(u.x), .y = @intCast(u.y), .z = 0 },
                .imageExtent = .{ .width = u.width, .height = u.height, .depth = 1 },
            };
            const buffer = try c.target.commands();
            d.vkCmdCopyBufferToImage(buffer, span.buffer, image.handle, write_layout, 1, &region);
            return;
        }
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

    pub fn show(c: *Canvas, loaded: bool, background: zui.Color, shown: *zui.Frame) bool {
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
        const scale = c.size.scale;
        for (areas, logicals[0..areas.len]) |area, *rect| rect.* = .{
            .x = @as(f32, @floatFromInt(area.offset.x)) / scale,
            .y = @as(f32, @floatFromInt(area.offset.y)) / scale,
            .w = @as(f32, @floatFromInt(area.extent.width)) / scale,
            .h = @as(f32, @floatFromInt(area.extent.height)) / scale,
        };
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
        try c.ship(null, rects, null);
        const clear = cleared(t.blended, background);
        const view = [2]f32{ @floatFromInt(t.canvas.width), @floatFromInt(t.canvas.height) };
        for (areas, rects) |area, rect| {
            const buffer = try t.draw(&t.canvas, clear, area);
            for (&c.scenes, 0..) |*s, index| {
                const pass: Pass = .{
                    .buffer = buffer, .scene = index, .view = view, .origin = @splat(0),
                    .target = &t.canvas, .area = area,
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
            const usage = vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT |
                vk.VK_IMAGE_USAGE_SAMPLED_BIT | vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
            var image = try Image.create(t.device, shape, gpu.color_format, usage);
            errdefer image.destroy(t.device);
            const set = try c.pipelines.textureSet(image.view);
            c.drop(layer.*);
            layer.* = .{ .image = image, .set = set, .box = box };
        }
        const scale = c.size.scale;
        const origin = [2]f32{ @floatFromInt(left), @floatFromInt(top) };
        const area: zui.Rect = .{
            .x = origin[0] / scale, .y = origin[1] / scale,
            .w = @as(f32, @floatFromInt(size[0])) / scale,
            .h = @as(f32, @floatFromInt(size[1])) / scale,
        };
        try c.ship(index, (&area)[0..1], at);
        const full = vk.VkRect2D{
            .offset = .{ .x = 0, .y = 0 },
            .extent = .{ .width = layer.image.width, .height = layer.image.height },
        };
        const buffer = try t.draw(&layer.image, .{ 0, 0, 0, 0 }, full);
        const pass: Pass = .{
            .buffer = buffer, .scene = index,
            .view = .{ @floatFromInt(layer.image.width), @floatFromInt(layer.image.height) },
            .origin = origin, .target = &layer.image, .area = full,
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
            .destination = .{ -1, -1, 2, 2 }, .edge_width = @splat(0),
            .edge_box = .{ 0, 0, 1, 1 }, .layer_box = .{ 0, 0, 1, 1 },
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
                const clip = c.edge(if (n.fade == null) s.clipped(at) else own);
                try c.composite(pass, c.layers.items[n.image], n.blur, n.fade, .{ 1, 1 }, 1, clip);
                try c.program(pass);
            },
            .backdrop => |at| {
                const n = s.now.nodes.items[at];
                const t = c.target;
                const sc = c.size.scale;
                const clip = c.edge(s.clipped(at));
                const b = c.deviceBox(clip.rect);
                const eff: ?glass.Effect = if (n.effect != model.none)
                    s.now.effects.items[n.effect]
                else
                    null;
                const blur_r = if (eff) |e| e.blurReach() else n.backdrop_blur;
                const pad: i32 = if (eff) |e|
                    e.padPixels(sc)
                else
                    @intFromFloat(@ceil(n.backdrop_blur * sc));
                const ox: i32 = @intFromFloat(pass.origin[0]);
                const oy: i32 = @intFromFloat(pass.origin[1]);
                const tw: i32 = @intCast(pass.target.width);
                const th: i32 = @intCast(pass.target.height);
                const x0 = std.math.clamp(b[0] - pad - ox, 0, tw);
                const y0 = std.math.clamp(b[1] - pad - oy, 0, th);
                const x1 = std.math.clamp(b[2] + pad - ox, x0, tw);
                const y1 = std.math.clamp(b[3] + pad - oy, y0, th);
                if (x1 <= x0 or y1 <= y0) continue;
                const w: u32 = @intCast(x1 - x0);
                const h: u32 = @intCast(y1 - y0);
                t.drawn();
                if (c.backdrop.image.width < w or c.backdrop.image.height < h) {
                    const shape: targets.Shape = .{
                        .width = @max(w, c.backdrop.image.width),
                        .height = @max(h, c.backdrop.image.height),
                    };
                    try t.hold(4);
                    const usage = vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT |
                        vk.VK_IMAGE_USAGE_SAMPLED_BIT | vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT;
                    var img = try Image.create(t.device, shape, gpu.color_format, usage);
                    errdefer img.destroy(t.device);
                    const set = try c.pipelines.textureSet(img.view);
                    c.drop(c.backdrop);
                    c.backdrop = .{ .image = img, .set = set };
                }
                c.backdrop.box = .{ ox + x0, oy + y0, @intCast(w), @intCast(h) };
                try t.move(pass.target, source_layout);
                try t.move(&c.backdrop.image, write_layout);
                const ls = targets.sublayers(0, 0, 1);
                const copy = vk.VkImageCopy{
                    .srcSubresource = ls, .srcOffset = .{ .x = x0, .y = y0, .z = 0 },
                    .dstSubresource = ls, .dstOffset = .{ .x = 0, .y = 0, .z = 0 },
                    .extent = .{ .width = w, .height = h, .depth = 1 },
                };
                const src = pass.target.handle;
                const dst = c.backdrop.image.handle;
                d.vkCmdCopyImage(pass.buffer, src, source_layout, dst, write_layout, 1, &copy);
                try t.move(&c.backdrop.image, read_layout);
                if (blur_r > 0) try c.soften(&c.backdrop, blur_r * sc);
                _ = try t.draw(pass.target, null, pass.area);
                const tone = [2]f32{ n.tone[0] * n.hue[0], n.tone[1] * n.hue[1] };
                const a = n.alpha * n.shade;
                if (eff) |e| {
                    if (comptime features.needs_glass_pipeline) {
                        try c.compositeEffect(pass, c.backdrop, e, a, clip);
                    }
                } else {
                    try c.composite(pass, c.backdrop, n.backdrop_blur, null, tone, a, clip);
                }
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
            .view = pass.view, .origin = pass.origin,
            .scale = c.size.scale, .now = c.now, .bases = bases,
        };
        const size = @sizeOf(pipes.Push);
        d.vkCmdPushConstants(pass.buffer, p.program_layout, pipes.stages, 0, size, &push);
    }

    fn composite(
        c: *Canvas, pass: Pass, layer: Layer, blur: f32,
        fade: ?[4]f32, tone: [2]f32, alpha: f32, k: zui.Clip,
    ) !void {
        const r = k.rect;
        const d = &c.target.device.d;
        const p = c.pipelines;
        const scale = c.size.scale;
        const at = [2]f32{ @floatFromInt(layer.box[0]), @floatFromInt(layer.box[1]) };
        const size = [2]f32{ @floatFromInt(layer.image.width), @floatFromInt(layer.image.height) };
        const spread = blur * scale / 12 / size[1];
        const most = layer.limit(layer.soft);
        const values: pipes.Filter = .{
            .destination = .{
                2 * (at[0] - pass.origin[0]) / pass.view[0] - 1,
                2 * (at[1] - pass.origin[1]) / pass.view[1] - 1,
                2 * size[0] / pass.view[0], 2 * size[1] / pass.view[1],
            },
            .edge_width = fade orelse @splat(0), .edge_box = .{ r.x, r.y, r.w, r.h },
            .layer_box = .{ at[0] / scale, at[1] / scale, size[0] / scale, size[1] / scale },
            .filter_value = .{ tone[0], tone[1], alpha, k.radius },
            .blur = if (blur > 0) .{ 0, spread, most[0], most[1] } else @splat(0),
        };
        const graphics = vk.VK_PIPELINE_BIND_POINT_GRAPHICS;
        d.vkCmdBindPipeline(pass.buffer, graphics, try p.filter());
        const filter = p.filter_layout;
        const source = if (blur > 0) &layer.soft_set else &layer.set;
        d.vkCmdBindDescriptorSets(pass.buffer, graphics, filter, 0, 1, source, 0, null);
        d.vkCmdPushConstants(pass.buffer, filter, pipes.stages, 0, @sizeOf(pipes.Filter), &values);
        d.vkCmdDraw(pass.buffer, 4, 1, 0, 0);
    }

    fn compositeEffect(
        c: *Canvas,
        pass: Pass,
        layer: Layer,
        eff: glass.Effect,
        alpha: f32,
        k: zui.Clip,
    ) !void {
        const d = &c.target.device.d;
        const p = c.pipelines;
        const scale = c.size.scale;
        const at = [2]f32{ @floatFromInt(layer.box[0]), @floatFromInt(layer.box[1]) };
        const size = [2]f32{ @floatFromInt(layer.image.width), @floatFromInt(layer.image.height) };
        const layer_box = [4]f32{ at[0] / scale, at[1] / scale, size[0] / scale, size[1] / scale };
        const edge_box = [4]f32{ k.rect.x, k.rect.y, k.rect.w, k.rect.h };
        const sharp_lim = layer.limit(layer.image);
        const has_blur = eff.blurReach() > 0 and layer.soft.view != null;
        const blur_view = if (has_blur) layer.soft.view else layer.image.view;
        const blur_lim = if (has_blur) layer.limit(layer.soft) else sharp_lim;
        const params: glass.GpuParams = switch (eff) {
            .glass => |g| glass.packGlass(
                g, layer_box, edge_box, sharp_lim, blur_lim, alpha, scale,
            ),
            .progressive_blur => |pb| glass.packProgressive(
                pb, layer_box, edge_box, sharp_lim, blur_lim, alpha, scale,
            ),
            .theme_wave => |tw| glass.packWave(
                tw, layer_box, edge_box, sharp_lim, blur_lim, alpha, scale,
            ),
        };
        if (c.glass_used >= c.glass_cap) {
            const next_cap = @max(16, c.glass_cap * 2);
            const usage = vk.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
            const buf = try targets.Buffer.create(
                c.target.device,
                @as(usize, next_cap) * @sizeOf(glass.GpuParams),
                usage,
                false,
            );
            if (c.glass_buf.handle != null) {
                const used_bytes = @as(usize, c.glass_used) * @sizeOf(glass.GpuParams);
                @memcpy(buf.bytes[0..used_bytes], c.glass_buf.bytes[0..used_bytes]);
                c.target.retire(.{ .buffer = c.glass_buf });
            }
            c.glass_buf = buf;
            c.glass_cap = next_cap;
            c.glass_views = .{ null, null };
        }
        const idx = c.glass_used;
        c.glass_used += 1;
        const slot_bytes = c.glass_buf.bytes[@as(usize, idx) * @sizeOf(glass.GpuParams) ..];
        @memcpy(slot_bytes[0..@sizeOf(glass.GpuParams)], std.mem.asBytes(&params));
        const same_views = c.glass_views[0] == layer.image.view and c.glass_views[1] == blur_view;
        if (c.glass_set == null or !same_views) {
            try c.target.hold(1);
            const set = try p.glassSet(layer.image.view, blur_view, c.glass_buf.handle);
            if (c.glass_set != null) c.target.retire(.{ .set = c.glass_set });
            c.glass_set = set;
            c.glass_views = .{ layer.image.view, blur_view };
        }
        const push: glass.Push = .{
            .destination = .{
                2 * (at[0] - pass.origin[0]) / pass.view[0] - 1,
                2 * (at[1] - pass.origin[1]) / pass.view[1] - 1,
                2 * size[0] / pass.view[0],
                2 * size[1] / pass.view[1],
            },
            .param_index = idx,
        };
        const graphics = vk.VK_PIPELINE_BIND_POINT_GRAPHICS;
        const gl_layout = p.glass_layout;
        d.vkCmdBindPipeline(pass.buffer, graphics, try p.glass());
        d.vkCmdBindDescriptorSets(pass.buffer, graphics, gl_layout, 0, 1, &c.glass_set, 0, null);
        d.vkCmdPushConstants(pass.buffer, gl_layout, pipes.stages, 0, @sizeOf(glass.Push), &push);
        d.vkCmdDraw(pass.buffer, 4, 1, 0, 0);
    }
};

pub fn layered(scenes: []const Scene) usize {
    var count: usize = 0;
    for (scenes) |*s| {
        for (s.now.nodes.items) |n| count += @intFromBool(n.layered());
    }
    return count;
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
