// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const model = @import("scene.zig");
const canvas = @import("canvas.zig");
const vk = @import("vulkan");
const gpu = @import("gpu/device.zig");
const targets = @import("gpu/target.zig");
const Atlas = @import("atlas.zig").Atlas;
const Canvas = canvas.Canvas;
const Textures = canvas.Textures;
const Scene = model.Scene;
const Image = targets.Image;
const glyphs = canvas.glyphs;
const paths = canvas.paths;
const pictures = canvas.pictures;
const empty = canvas.empty;
const weight = canvas.weight;
const cleared = canvas.cleared;
const deferred = canvas.deferred;
const layered = canvas.layered;
const chunk = canvas.chunk;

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
    c.backdrop = .{};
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

test "ship uploads only intersecting 256-instance pages, coalesces, and skips sent pages" {
    const Mock = struct {
        var copies: [4][2]u64 = undefined;
        var count: usize = 0;
        var barriers: usize = 0;
        fn copy(
            _: vk.VkCommandBuffer,
            _: vk.VkBuffer,
            _: vk.VkBuffer,
            n: u32,
            regions: [*c]const vk.VkBufferCopy,
        ) callconv(.c) void {
            for (regions[0..n]) |r| {
                copies[count] = .{ r.dstOffset, r.size };
                count += 1;
            }
        }
        fn barrier(
            _: vk.VkCommandBuffer,
            _: vk.VkPipelineStageFlags,
            _: vk.VkPipelineStageFlags,
            _: vk.VkDependencyFlags,
            _: u32,
            _: [*c]const vk.VkMemoryBarrier,
            _: u32,
            _: [*c]const vk.VkBufferMemoryBarrier,
            _: u32,
            _: [*c]const vk.VkImageMemoryBarrier,
        ) callconv(.c) void {
            barriers += 1;
        }
    };
    Mock.count = 0;
    Mock.barriers = 0;
    var device: gpu.Device = undefined;
    device.d.vkCmdCopyBuffer = &Mock.copy;
    device.d.vkCmdPipelineBarrier = &Mock.barrier;
    const staging = try std.testing.allocator.alloc(u8, 64 << 10);
    defer std.testing.allocator.free(staging);
    var target: targets.Target = .{ .device = &device, .width = 8, .height = 8, .recording = true };
    target.slots[0].staging = .{ .size = staging.len, .bytes = staging.ptr };
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    var c: Canvas = undefined;
    c.target = &target;
    c.stores = @splat(.{});
    c.stores[0].base[0] = 10;
    c.steps = .empty;
    defer c.steps.deinit(std.testing.allocator);
    c.scenes[0] = Scene.init(std.testing.allocator, &t, 0);
    defer c.scenes[0].deinit();
    const fill: zui.Fill = .{ .color = @splat(1) };
    const on: zui.Item = .{ .box = .{ .rect = .{ .w = 10, .h = 10 }, .fill = fill } };
    const off: zui.Item = .{ .box = .{ .rect = .{ .x = 500, .w = 10, .h = 10 }, .fill = fill } };
    const s = &c.scenes[0];
    s.begin();
    for (0..256) |_| s.item(0, on);
    for (0..256) |_| s.item(0, off);
    for (0..44) |_| s.item(0, on);
    s.end();
    const stride = @sizeOf(model.Instance);
    const view: zui.Rect = .{ .w = 50, .h = 50 };
    try c.ship(0, &.{view}, null);
    try std.testing.expectEqual(2, Mock.count);
    try std.testing.expectEqual([2]u64{ 10 * stride, 256 * stride }, Mock.copies[0]);
    try std.testing.expectEqual([2]u64{ (10 + 512) * stride, 44 * stride }, Mock.copies[1]);
    try std.testing.expectEqual(2, Mock.barriers);
    try std.testing.expectEqual(@as(u64, 5), s.sent.items[0]);
    try c.ship(0, &.{view}, null);
    try std.testing.expectEqual(2, Mock.count);
    const far: zui.Rect = .{ .x = 500, .w = 50, .h = 50 };
    try c.ship(0, &.{far}, null);
    try std.testing.expectEqual(3, Mock.count);
    try std.testing.expectEqual([2]u64{ (10 + 256) * stride, 256 * stride }, Mock.copies[2]);
    try std.testing.expectEqual(@as(u64, 7), s.sent.items[0]);
    s.begin();
    for (0..300) |_| s.item(0, on);
    s.end();
    try c.ship(0, &.{view}, null);
    try std.testing.expectEqual(4, Mock.count);
    try std.testing.expectEqual([2]u64{ 10 * stride, 300 * stride }, Mock.copies[3]);
    try std.testing.expectEqual(@as(u64, 3), s.sent.items[0]);
}

test "full-res surface keeps 2560x1440 dimensions and double-buffered streams swap layers" {
    if (!zui.features.active.surfaces) return;
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    const w: u32 = 2560;
    const h: u32 = 1440;
    const bytes = try std.testing.allocator.alloc(u8, w * h * 4);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 42);
    const pix: zui.Pixels = .{ .format = .rgba8, .width = w, .height = h, .bytes = bytes };
    try t.storeFullRes("wall", pix, .{}, 16384);
    const entry = t.pictures.get("wall") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual([2]u32{ w, h }, [2]u32{ entry.width, entry.height });
    try std.testing.expectEqual([2]u32{ w, h }, [2]u32{ entry.side, entry.tex_h });
    try std.testing.expectEqual(canvas.surface_class, t.slots[entry.texture].class);

    try t.storeFullRes("osr", pix, .{ .streaming = true, .double_buffered = true }, 16384);
    const s0 = t.pictures.get("osr") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u16, 0), s0.layer);
    try std.testing.expect(t.uploads.items[t.uploads.items.len - 1].immediate);
    try t.storeFullRes("osr", pix, .{ .streaming = true, .double_buffered = true }, 16384);
    const s1 = t.pictures.get("osr") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(s0.texture, s1.texture);
    try std.testing.expectEqual(@as(u16, 1), s1.layer);
    t.drop("osr");
    try std.testing.expectEqual(empty, t.slots[s0.texture].class);
}

test "glass group records effect out of line and preserves 64-byte instance stride" {
    try std.testing.expectEqual(@as(usize, 64), @sizeOf(model.Instance));
    var t = try Textures.init(std.testing.allocator);
    defer t.deinit();
    var s = Scene.init(std.testing.allocator, &t, 0);
    defer s.deinit();
    const gl: zui.Glass = .{ .blur = 10, .bezel = 36, .radii = @splat(16) };
    s.begin();
    s.push(1, .{ .clip = .{ .rect = .{ .w = 200, .h = 100 }, .radius = 16 }, .glass = &gl });
    s.pop();
    s.end();
    try std.testing.expectEqual(@as(usize, 1), s.now.effects.items.len);
    try std.testing.expect(s.now.nodes.items[0].hasBackdrop());
}
