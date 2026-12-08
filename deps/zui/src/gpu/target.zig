// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const gpu = @import("device.zig");
const system = @import("window_system.zig");
const exporting = @import("export.zig");
const Device = gpu.Device;
const check = gpu.check;
const allocator = std.heap.c_allocator;

pub const staging_keep = 64 << 10;
const steady_keep = 4 << 20;
const staging_idle_ns = 2 * std.time.ns_per_s;
const forever = std.math.maxInt(u64);
const color_aspect = vk.VK_IMAGE_ASPECT_COLOR_BIT;
const attachment = vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
const views = [2]vk.VkImageViewType{ vk.VK_IMAGE_VIEW_TYPE_2D, vk.VK_IMAGE_VIEW_TYPE_2D_ARRAY };
const visible = vk.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | vk.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
const memory_kinds = [2][]const vk.VkMemoryPropertyFlags{
    &.{ visible | vk.VK_MEMORY_PROPERTY_HOST_CACHED_BIT, visible },
    &.{vk.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT},
};
const semaphore_info = vk.VkSemaphoreCreateInfo{
    .sType = vk.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO,
};
pub const read_layout = vk.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
pub const write_layout = vk.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
pub const source_layout = vk.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
const color_read = vk.VK_ACCESS_COLOR_ATTACHMENT_READ_BIT;
const color_access = color_read | vk.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT;
const Layout = vk.VkImageLayout;

pub const Shape = struct {
    width: u32,
    height: u32,
    layers: u32 = 1,
    levels: u32 = 1,
    array: bool = false,
};

pub const Extra = struct {
    tiling: vk.VkImageTiling = vk.VK_IMAGE_TILING_OPTIMAL,
    image: ?*const anyopaque = null,
    memory: ?*const anyopaque = null,
};

pub const Image = struct {
    handle: vk.VkImage = null,
    memory: vk.VkDeviceMemory = null,
    view: vk.VkImageView = null,
    width: u32 = 0,
    height: u32 = 0,
    layers: u32 = 1,
    levels: u32 = 1,
    layout: Layout = vk.VK_IMAGE_LAYOUT_UNDEFINED,
    footprint: u64 = 0,

    pub fn create(
        device: *Device,
        shape: Shape,
        format: vk.VkFormat,
        usage: vk.VkImageUsageFlags,
    ) !Image {
        return make(device, shape, format, usage, .{});
    }

    pub fn make(
        device: *Device,
        shape: Shape,
        format: vk.VkFormat,
        usage: vk.VkImageUsageFlags,
        extra: Extra,
    ) !Image {
        const d = &device.d;
        const info = vk.VkImageCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .pNext = extra.image,
            .imageType = vk.VK_IMAGE_TYPE_2D,
            .format = format,
            .extent = .{ .width = shape.width, .height = shape.height, .depth = 1 },
            .mipLevels = shape.levels,
            .arrayLayers = shape.layers,
            .samples = vk.VK_SAMPLE_COUNT_1_BIT,
            .tiling = extra.tiling,
            .usage = usage,
            .sharingMode = vk.VK_SHARING_MODE_EXCLUSIVE,
            .initialLayout = vk.VK_IMAGE_LAYOUT_UNDEFINED,
        };
        var image = Image{
            .width = shape.width,
            .height = shape.height,
            .layers = shape.layers,
            .levels = shape.levels,
        };
        try check(d.vkCreateImage(device.handle, &info, null, &image.handle));
        errdefer d.vkDestroyImage(device.handle, image.handle, null);
        var needs: vk.VkMemoryRequirements = undefined;
        d.vkGetImageMemoryRequirements(device.handle, image.handle, &needs);
        image.footprint = needs.size;
        image.memory = try device.allocate(needs, memory_kinds[1], extra.memory);
        errdefer d.vkFreeMemory(device.handle, image.memory, null);
        try check(d.vkBindImageMemory(device.handle, image.handle, image.memory, 0));
        const view_info = vk.VkImageViewCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
            .image = image.handle,
            .viewType = views[@intFromBool(shape.array)],
            .format = format,
            .subresourceRange = subrange(0, image.levels, 0, image.layers),
        };
        try check(d.vkCreateImageView(device.handle, &view_info, null, &image.view));
        return image;
    }

    pub fn destroy(self: *Image, device: *Device) void {
        if (self.view != null) device.d.vkDestroyImageView(device.handle, self.view, null);
        if (self.memory != null) {
            device.d.vkDestroyImage(device.handle, self.handle, null);
            device.d.vkFreeMemory(device.handle, self.memory, null);
        }
        self.* = .{};
    }
};

pub const Buffer = struct {
    handle: vk.VkBuffer = null,
    memory: vk.VkDeviceMemory = null,
    bytes: [*]u8 = undefined,
    size: usize = 0,
    used: usize = 0,
    footprint: u64 = 0,

    pub fn create(device: *Device, size: usize, usage: vk.VkBufferUsageFlags, local: bool) !Buffer {
        const d = &device.d;
        const info = vk.VkBufferCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
            .size = size,
            .usage = usage,
            .sharingMode = vk.VK_SHARING_MODE_EXCLUSIVE,
        };
        var buffer = Buffer{ .size = size };
        try check(d.vkCreateBuffer(device.handle, &info, null, &buffer.handle));
        errdefer d.vkDestroyBuffer(device.handle, buffer.handle, null);
        var needs: vk.VkMemoryRequirements = undefined;
        d.vkGetBufferMemoryRequirements(device.handle, buffer.handle, &needs);
        buffer.footprint = needs.size;
        buffer.memory = try device.allocate(needs, memory_kinds[@intFromBool(local)], null);
        errdefer d.vkFreeMemory(device.handle, buffer.memory, null);
        try check(d.vkBindBufferMemory(device.handle, buffer.handle, buffer.memory, 0));
        if (local) return buffer;
        var mapped: ?*anyopaque = null;
        try check(d.vkMapMemory(device.handle, buffer.memory, 0, vk.VK_WHOLE_SIZE, 0, &mapped));
        buffer.bytes = @ptrCast(mapped.?);
        return buffer;
    }

    pub fn destroy(self: *Buffer, device: *Device) void {
        if (self.handle == null) return;
        device.d.vkDestroyBuffer(device.handle, self.handle, null);
        device.d.vkFreeMemory(device.handle, self.memory, null);
        self.* = .{};
    }
};

pub const Span = struct {
    buffer: vk.VkBuffer,
    offset: usize,
    bytes: [*]u8,
};

pub const Retired = union(enum) {
    image: Image,
    buffer: Buffer,
    set: vk.VkDescriptorSet,
    swapchain: vk.VkSwapchainKHR,
    semaphore: vk.VkSemaphore,
};

pub const Mark = struct { slot: usize, round: u32 };

const Slot = struct {
    pool: vk.VkCommandPool = null,
    commands: vk.VkCommandBuffer = null,
    fence: vk.VkFence = null,
    pending: bool = false,
    timed: bool = false,
    acquired: vk.VkSemaphore = null,
    staging: Buffer = .{},
    retired: std.ArrayList(Retired) = .empty,
    round: u32 = 0,
    touched: u64 = 0,
    crowded: u64 = 0,
};

pub const Shot = struct {
    buffer: Buffer = .{},
    rects: [16]vk.VkRect2D = undefined,
    count: usize = 0,
    bytes: usize = 0,
    slot: usize = 0,
    round: u32 = 0,
    ns: u64 = 0,
};

pub const Target = struct {
    device: *Device,
    width: u32,
    height: u32,
    surface: vk.VkSurfaceKHR = null,
    swapchain: vk.VkSwapchainKHR = null,
    stale: bool = true,
    frames: []Image = &.{},
    finished: []vk.VkSemaphore = &.{},
    current: ?u32 = null,
    await_image: vk.VkSemaphore = null,
    canvas: Image = .{},
    slots: [2]Slot = .{ .{}, .{} },
    slot: usize = 0,
    timer: vk.VkQueryPool = null,
    gpu_ns: u64 = 0,
    recording: bool = false,
    rendering: bool = false,
    blended: bool = false,
    mailbox: bool = false,
    images: u32 = 0,
    modal: bool = false,
    lean: bool = true,
    now_ns: u64 = 0,
    exports: []exporting.Buffer = &.{},
    signal: vk.VkSemaphore = null,
    fence: i32 = -1,
    shown: ?u8 = null,
    previous: ?u32 = null,
    last: [16]vk.VkRect2D = undefined,
    last_count: usize = 0,
    last_whole: bool = true,
    damage: [16]vk.VkRect2D = undefined,
    damaged: usize = 0,
    whole: bool = true,
    shots: [3]Shot = @splat(.{}),
    shot: usize = 0,
    unread: usize = 0,
    tapping: bool = false,

    pub fn addDamage(self: *Target, raw: [4]i32) void {
        const wide: i32 = @intCast(self.width);
        const high: i32 = @intCast(self.height);
        const left = std.math.clamp(raw[0], 0, wide);
        const top = std.math.clamp(raw[1], 0, high);
        const right = std.math.clamp(raw[2], left, wide);
        const bottom = std.math.clamp(raw[3], top, high);
        if (self.whole or right == left or bottom == top) return;
        var box = [4]i32{ left, top, right, bottom };
        var at: usize = 0;
        while (at < self.damaged) {
            const x = self.damage[at].offset.x;
            const y = self.damage[at].offset.y;
            const far_x = x + @as(i32, @intCast(self.damage[at].extent.width));
            const far_y = y + @as(i32, @intCast(self.damage[at].extent.height));
            if (x >= box[2] or box[0] >= far_x or y >= box[3] or box[1] >= far_y) {
                at += 1;
                continue;
            }
            box = .{ @min(box[0], x), @min(box[1], y), @max(box[2], far_x), @max(box[3], far_y) };
            self.damaged -= 1;
            self.damage[at] = self.damage[self.damaged];
            at = 0;
        }
        if (self.damaged == self.damage.len) {
            self.whole = true;
            return;
        }
        self.damage[self.damaged] = .{
            .offset = .{ .x = box[0], .y = box[1] },
            .extent = .{ .width = @intCast(box[2] - box[0]), .height = @intCast(box[3] - box[1]) },
        };
        self.damaged += 1;
    }

    pub fn changed(self: *const Target) bool {
        return self.whole or self.damaged > 0;
    }

    pub fn open(
        display: *system.Connection,
        window: *system.Window,
        width: u32,
        height: u32,
    ) !*Target {
        const self = try start(display, width, height);
        errdefer self.close();
        const s = &self.device.s;
        try check(system.createSurface(s, self.device.instance, display, window, &self.surface));
        return self;
    }

    pub fn openExport(
        display: *system.Connection,
        width: u32,
        height: u32,
        modifiers: []const u64,
        count: u32,
    ) !*Target {
        const self = try start(display, width, height);
        errdefer self.close();
        const device = self.device;
        self.blended = true;
        self.exports = try allocator.alloc(exporting.Buffer, std.math.clamp(count, 1, 2));
        @memset(self.exports, .{});
        for (self.exports) |*b| b.* = try .create(device, self.width, self.height, modifiers);
        const shared = vk.VkExportSemaphoreCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_EXPORT_SEMAPHORE_CREATE_INFO,
            .handleTypes = vk.VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT,
        };
        var info = semaphore_info;
        info.pNext = &shared;
        try check(device.d.vkCreateSemaphore(device.handle, &info, null, &self.signal));
        return self;
    }

    fn start(display: *system.Connection, width: u32, height: u32) !*Target {
        const device = try Device.acquire(display);
        errdefer device.release();
        const self = try allocator.create(Target);
        errdefer allocator.destroy(self);
        self.* = .{ .device = device, .width = @max(width, 1), .height = @max(height, 1) };
        errdefer self.destroyObjects();
        const d = &device.d;
        for (&self.slots) |*slot| {
            const pool_info = vk.VkCommandPoolCreateInfo{
                .sType = vk.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
                .queueFamilyIndex = device.family,
            };
            try check(d.vkCreateCommandPool(device.handle, &pool_info, null, &slot.pool));
            const buffer_info = vk.VkCommandBufferAllocateInfo{
                .sType = vk.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
                .commandPool = slot.pool,
                .level = vk.VK_COMMAND_BUFFER_LEVEL_PRIMARY,
                .commandBufferCount = 1,
            };
            try check(d.vkAllocateCommandBuffers(device.handle, &buffer_info, &slot.commands));
            const fence_info = vk.VkFenceCreateInfo{
                .sType = vk.VK_STRUCTURE_TYPE_FENCE_CREATE_INFO,
            };
            try check(d.vkCreateFence(device.handle, &fence_info, null, &slot.fence));
            try check(d.vkCreateSemaphore(device.handle, &semaphore_info, null, &slot.acquired));
        }
        const query_info = vk.VkQueryPoolCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO,
            .queryType = vk.VK_QUERY_TYPE_TIMESTAMP,
            .queryCount = 2 * self.slots.len,
        };
        try check(d.vkCreateQueryPool(device.handle, &query_info, null, &self.timer));
        return self;
    }

    pub fn close(self: *Target) void {
        const device = self.device;
        self.destroyObjects();
        allocator.destroy(self);
        device.release();
    }

    fn destroyObjects(self: *Target) void {
        const device = self.device;
        const d = &device.d;
        self.settle();
        for (&self.slots) |*slot| {
            self.release(slot);
            slot.retired.deinit(allocator);
            slot.staging.destroy(device);
            d.vkDestroySemaphore(device.handle, slot.acquired, null);
            d.vkDestroyFence(device.handle, slot.fence, null);
            d.vkDestroyCommandPool(device.handle, slot.pool, null);
        }
        for (&self.shots) |*shot| shot.buffer.destroy(device);
        d.vkDestroyQueryPool(device.handle, self.timer, null);
        if (self.exports.len == 0) self.canvas.destroy(device);
        for (self.finished) |semaphore| d.vkDestroySemaphore(device.handle, semaphore, null);
        self.destroyFrames();
        for (self.exports) |*b| b.destroy(device);
        allocator.free(self.exports);
        d.vkDestroySemaphore(device.handle, self.signal, null);
        exporting.shut(self.fence);
        d.vkDestroySwapchainKHR(device.handle, self.swapchain, null);
        device.i.vkDestroySurfaceKHR(device.instance, self.surface, null);
    }

    fn destroyFrames(self: *Target) void {
        allocator.free(self.frames);
        allocator.free(self.finished);
        self.frames = &.{};
        self.finished = &.{};
    }

    pub fn settle(self: *Target) void {
        if (self.recording) self.send() catch {};
        for (&self.slots) |*slot| _ = self.idle(slot, forever) catch false;
    }

    pub fn trim(self: *Target, keep: usize) bool {
        var whole = true;
        for (&self.slots, 0..) |*slot, index| {
            const recorded = self.recording and index == self.slot;
            if (recorded or !(self.idle(slot, 0) catch false)) {
                whole = false;
                continue;
            }
            self.release(slot);
            if (self.spent(slot, keep, forever)) slot.staging.destroy(self.device);
        }
        return whole;
    }

    fn release(self: *Target, slot: *Slot) void {
        for (slot.retired.items) |item| self.destroy(item);
        slot.retired.clearRetainingCapacity();
    }

    pub fn destroy(self: *Target, item: Retired) void {
        const d = &self.device.d;
        const handle = self.device.handle;
        switch (item) {
            inline .image, .buffer => |object| {
                var owned = object;
                owned.destroy(self.device);
            },
            .set => |set| self.device.pipelines.?.free(set),
            .swapchain => |chain| d.vkDestroySwapchainKHR(handle, chain, null),
            .semaphore => |semaphore| d.vkDestroySemaphore(handle, semaphore, null),
        }
    }

    pub fn hold(self: *Target, count: usize) !void {
        _ = try self.commands();
        try self.slots[self.slot].retired.ensureUnusedCapacity(allocator, count);
    }

    pub fn retire(self: *Target, object: Retired) void {
        if (!self.recording) {
            self.settle();
            return self.destroy(object);
        }
        self.slots[self.slot].retired.appendAssumeCapacity(object);
    }

    pub fn resize(self: *Target, width: u32, height: u32) void {
        const wide = @max(width, 1);
        const high = @max(height, 1);
        if (wide == self.width and high == self.height) return;
        self.width = wide;
        self.height = high;
        self.stale = true;
        self.whole = true;
    }

    pub fn commands(self: *Target) !vk.VkCommandBuffer {
        if (self.recording) return self.slots[self.slot].commands;
        const d = &self.device.d;
        const next = (self.slot + 1) % self.slots.len;
        const slot = &self.slots[next];
        if (!try self.idle(slot, 0)) return error.Busy;
        slot.round +%= 1;
        self.slot = next;
        self.release(slot);
        self.collect(self.slot);
        const staging = &slot.staging;
        if (self.spent(slot, 0, self.now_ns)) staging.destroy(self.device);
        staging.used = 0;
        try check(d.vkResetCommandPool(self.device.handle, slot.pool, 0));
        const info = vk.VkCommandBufferBeginInfo{
            .sType = vk.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
            .flags = vk.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
        };
        try check(d.vkBeginCommandBuffer(slot.commands, &info));
        const first: u32 = @intCast(self.slot * 2);
        d.vkCmdResetQueryPool(slot.commands, self.timer, first, 2);
        const top = vk.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT;
        d.vkCmdWriteTimestamp(slot.commands, top, self.timer, first);
        self.recording = true;
        return slot.commands;
    }

    fn spent(self: *const Target, slot: *const Slot, keep: usize, now_ns: u64) bool {
        const staging = slot.staging;
        if (!self.lean) return staging.size > steady_keep and staging.used == 0;
        const untouched = now_ns -% slot.touched >= staging_idle_ns;
        const roomy = staging.size > staging_keep and now_ns -% slot.crowded >= staging_idle_ns;
        return staging.size > keep and (untouched or roomy);
    }

    fn idle(self: *Target, slot: *Slot, timeout: u64) !bool {
        if (!slot.pending) return true;
        const d = &self.device.d;
        const result = d.vkWaitForFences(self.device.handle, 1, &slot.fence, 1, timeout);
        if (result == vk.VK_TIMEOUT) return false;
        try check(result);
        try check(d.vkResetFences(self.device.handle, 1, &slot.fence));
        slot.pending = false;
        return true;
    }

    pub fn mark(self: *const Target) Mark {
        return .{ .slot = self.slot, .round = self.slots[self.slot].round };
    }

    pub fn passed(self: *Target, m: Mark) bool {
        const slot = &self.slots[m.slot];
        if (slot.round != m.round) return true;
        if (self.recording and self.slot == m.slot) return false;
        return self.idle(slot, 0) catch false;
    }

    pub fn tapped(self: *Target) !?*Shot {
        self.whole = self.whole or !self.tapping;
        self.tapping = true;
        if (self.unread == 0) return null;
        const shot = &self.shots[(self.shot + self.shots.len - self.unread) % self.shots.len];
        const slot = &self.slots[shot.slot];
        if (slot.round == shot.round and !try self.idle(slot, 0)) return null;
        self.unread -= 1;
        return shot;
    }

    fn snap(self: *Target, buffer: vk.VkCommandBuffer, count: usize) !*Shot {
        const shot = &self.shots[self.shot];
        const size: vk.VkExtent2D = .{ .width = self.canvas.width, .height = self.canvas.height };
        const whole = [1]vk.VkRect2D{.{ .offset = .{ .x = 0, .y = 0 }, .extent = size }};
        const lost = count == 0 or self.unread == self.shots.len;
        const boxes = if (lost) whole[0..] else self.damage[0..count];
        var regions: [16]vk.VkBufferImageCopy = undefined;
        var bytes: usize = 0;
        for (boxes, regions[0..boxes.len]) |box, *region| {
            const extent = box.extent;
            region.* = .{
                .bufferOffset = bytes,
                .imageSubresource = sublayers(0, 0, 1),
                .imageOffset = .{ .x = box.offset.x, .y = box.offset.y, .z = 0 },
                .imageExtent = .{ .width = extent.width, .height = extent.height, .depth = 1 },
            };
            bytes += @as(usize, extent.width) * extent.height * 4;
        }
        if (shot.buffer.size < bytes) {
            shot.buffer.destroy(self.device);
            const usage = vk.VK_BUFFER_USAGE_TRANSFER_DST_BIT;
            shot.buffer = try Buffer.create(self.device, bytes, usage, false);
        }
        const d = &self.device.d;
        const canvas = self.canvas.handle;
        const into = shot.buffer.handle;
        const pieces: u32 = @intCast(boxes.len);
        d.vkCmdCopyImageToBuffer(buffer, canvas, source_layout, into, pieces, &regions);
        const readable = vk.VkMemoryBarrier{
            .sType = vk.VK_STRUCTURE_TYPE_MEMORY_BARRIER,
            .srcAccessMask = vk.VK_ACCESS_TRANSFER_WRITE_BIT,
            .dstAccessMask = vk.VK_ACCESS_HOST_READ_BIT,
        };
        const from = vk.VK_PIPELINE_STAGE_TRANSFER_BIT;
        const host = vk.VK_PIPELINE_STAGE_HOST_BIT;
        d.vkCmdPipelineBarrier(buffer, from, host, 0, 1, &readable, 0, null, 0, null);
        @memcpy(shot.rects[0..boxes.len], boxes);
        shot.count = boxes.len;
        shot.bytes = bytes;
        shot.slot = self.slot;
        shot.round = self.slots[self.slot].round;
        return shot;
    }

    pub fn reserve(self: *Target, bytes: usize, step: usize) !Span {
        _ = try self.commands();
        const buffer = &self.slots[self.slot].staging;
        var offset = std.mem.alignForwardAnyAlign(usize, buffer.used, step);
        if (offset + bytes > buffer.size) {
            const usage = vk.VK_BUFFER_USAGE_TRANSFER_SRC_BIT;
            const keep: usize = if (self.lean) staging_keep else steady_keep;
            const size = @max(buffer.size * 2, bytes, keep);
            try self.hold(1);
            const larger = try Buffer.create(self.device, size, usage, false);
            self.retire(.{ .buffer = buffer.* });
            buffer.* = larger;
            offset = 0;
        }
        buffer.used = offset + bytes;
        const slot = &self.slots[self.slot];
        slot.touched = self.now_ns;
        if (buffer.used > staging_keep) slot.crowded = self.now_ns;
        return .{ .buffer = buffer.handle, .offset = offset, .bytes = buffer.bytes + offset };
    }

    pub fn barrier(
        self: *Target,
        image: vk.VkImage,
        range: vk.VkImageSubresourceRange,
        before: Layout,
        after: Layout,
    ) !void {
        const to = use(after);
        const fresh = before == vk.VK_IMAGE_LAYOUT_UNDEFINED;
        const from: Use = if (fresh) .{ .stage = to.stage, .access = 0 } else use(before);
        const info = vk.VkImageMemoryBarrier{
            .sType = vk.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
            .srcAccessMask = from.access,
            .dstAccessMask = to.access,
            .oldLayout = before,
            .newLayout = after,
            .srcQueueFamilyIndex = vk.VK_QUEUE_FAMILY_IGNORED,
            .dstQueueFamilyIndex = vk.VK_QUEUE_FAMILY_IGNORED,
            .image = image,
            .subresourceRange = range,
        };
        const buffer = try self.commands();
        const d = &self.device.d;
        d.vkCmdPipelineBarrier(buffer, from.stage, to.stage, 0, 0, null, 0, null, 1, &info);
    }

    pub fn move(self: *Target, image: *Image, layout: Layout) !void {
        if (image.layout == layout) return;
        const range = subrange(0, image.levels, 0, image.layers);
        try self.barrier(image.handle, range, image.layout, layout);
        image.layout = layout;
    }

    pub fn begin(self: *Target) !bool {
        if (self.exports.len > 0) return self.claim();
        if (self.canvas.width != self.width or self.canvas.height != self.height) {
            try self.hold(1);
            const usage = attachment | vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
            const shape: Shape = .{ .width = self.width, .height = self.height };
            const made = try Image.create(self.device, shape, gpu.color_format, usage);
            self.retire(.{ .image = self.canvas });
            self.canvas = made;
            self.whole = true;
        }
        if (self.current != null) return true;
        _ = try self.commands();
        const device = self.device;
        const slot = &self.slots[self.slot];
        for (0..2) |_| {
            if (self.stale and !try self.rebuild()) return false;
            var index: u32 = 0;
            const acquire = device.d.vkAcquireNextImageKHR;
            var result = acquire(device.handle, self.swapchain, 0, slot.acquired, null, &index);
            if (result == vk.VK_NOT_READY or result == vk.VK_TIMEOUT) {
                // On NVIDIA Wayland WSI, timeout=0 does not pump the driver's internal
                // wl_event_queue (wl_buffer.release), locking up after 3 frames. A brief
                // 2ms wait lets WSI pump releases while keeping openShared (pure Graphic).
                result = acquire(device.handle, self.swapchain, 2 * std.time.ns_per_ms, slot.acquired, null, &index);
            }
            if (result == vk.VK_ERROR_OUT_OF_DATE_KHR) {
                self.stale = true;
                continue;
            }
            if (result == vk.VK_NOT_READY or result == vk.VK_TIMEOUT) return false;
            const fine = result == vk.VK_SUCCESS or result == vk.VK_SUBOPTIMAL_KHR;
            if (!fine) return error.VulkanFailed;
            self.current = index;
            self.await_image = slot.acquired;
            self.frames[index].layout = vk.VK_IMAGE_LAYOUT_UNDEFINED;
            return true;
        }
        return error.VulkanFailed;
    }

    fn claim(self: *Target) !bool {
        if (self.current != null) return true;
        const at = for (self.exports, 0..) |b, index| {
            if (!b.held) break index;
        } else return false;
        const buffer = try self.commands();
        self.canvas = self.exports[at].image;
        self.current = @intCast(at);
        const from = self.previous orelse return true;
        if (from == at or self.whole) return true;
        const written = vk.VkMemoryBarrier{
            .sType = vk.VK_STRUCTURE_TYPE_MEMORY_BARRIER,
            .srcAccessMask = vk.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
            .dstAccessMask = vk.VK_ACCESS_TRANSFER_READ_BIT,
        };
        const d = &self.device.d;
        const output = vk.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
        const copying = vk.VK_PIPELINE_STAGE_TRANSFER_BIT;
        d.vkCmdPipelineBarrier(buffer, output, copying, 0, 1, &written, 0, null, 0, null);
        try self.move(&self.canvas, write_layout);
        const size: vk.VkExtent2D = .{ .width = self.width, .height = self.height };
        const full = [1]vk.VkRect2D{.{ .offset = .{ .x = 0, .y = 0 }, .extent = size }};
        const boxes = if (self.last_whole) full[0..] else self.last[0..self.last_count];
        var regions: [16]vk.VkImageCopy = undefined;
        for (boxes, regions[0..boxes.len]) |box, *region| {
            const corner: vk.VkOffset3D = .{ .x = box.offset.x, .y = box.offset.y, .z = 0 };
            region.* = .{
                .srcSubresource = sublayers(0, 0, 1),
                .srcOffset = corner,
                .dstSubresource = sublayers(0, 0, 1),
                .dstOffset = corner,
                .extent = .{ .width = box.extent.width, .height = box.extent.height, .depth = 1 },
            };
        }
        const source = self.exports[from].image.handle;
        const count: u32 = @intCast(boxes.len);
        const into = self.canvas.handle;
        d.vkCmdCopyImage(buffer, source, general, into, write_layout, count, &regions);
        return true;
    }

    fn rebuild(self: *Target) !bool {
        const device = self.device;
        const d = &device.d;
        var limits: vk.VkSurfaceCapabilitiesKHR = undefined;
        const capabilities = device.i.vkGetPhysicalDeviceSurfaceCapabilitiesKHR;
        try check(capabilities(device.physical, self.surface, &limits));
        const fixed = limits.currentExtent.width != std.math.maxInt(u32);
        const low = limits.minImageExtent;
        const high = limits.maxImageExtent;
        const extent: vk.VkExtent2D = if (fixed) limits.currentExtent else .{
            .width = std.math.clamp(self.width, low.width, high.width),
            .height = std.math.clamp(self.height, low.height, high.height),
        };
        if (extent.width == 0 or extent.height == 0) return false;
        var modes: [8]vk.VkPresentModeKHR = @splat(vk.VK_PRESENT_MODE_FIFO_KHR);
        var mode_count: u32 = modes.len;
        const listed = device.i.vkGetPhysicalDeviceSurfacePresentModesKHR;
        _ = listed(device.physical, self.surface, &mode_count, &modes);
        const mailbox: vk.VkPresentModeKHR = vk.VK_PRESENT_MODE_MAILBOX_KHR;
        const found = std.mem.findScalar(vk.VkPresentModeKHR, modes[0..mode_count], mailbox);
        var mode: vk.VkPresentModeKHR = vk.VK_PRESENT_MODE_FIFO_KHR;
        if (self.mailbox and found != null) mode = mailbox;
        var least = limits.minImageCount;
        var each = vk.VkSurfacePresentModeKHR{
            .sType = vk.VK_STRUCTURE_TYPE_SURFACE_PRESENT_MODE_KHR,
            .presentMode = mode,
        };
        if (if (self.modal) device.capabilities else null) |query| {
            const surface_info = vk.VkPhysicalDeviceSurfaceInfo2KHR{
                .sType = vk.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SURFACE_INFO_2_KHR,
                .pNext = &each,
                .surface = self.surface,
            };
            var surface_limits = vk.VkSurfaceCapabilities2KHR{
                .sType = vk.VK_STRUCTURE_TYPE_SURFACE_CAPABILITIES_2_KHR,
            };
            const answer = query(device.physical, &surface_info, &surface_limits);
            if (answer == vk.VK_SUCCESS) least = surface_limits.surfaceCapabilities.minImageCount;
        }
        var wanted = @max(self.images, least);
        if (limits.maxImageCount != 0) wanted = @min(wanted, limits.maxImageCount);
        const chosen = vk.VkSwapchainPresentModesCreateInfoKHR{
            .sType = vk.VK_STRUCTURE_TYPE_SWAPCHAIN_PRESENT_MODES_CREATE_INFO_KHR,
            .presentModeCount = 1,
            .pPresentModes = &mode,
        };
        const premultiplied = vk.VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR;
        const blended = limits.supportedCompositeAlpha & premultiplied != 0;
        self.blended = blended;
        const old = self.swapchain;
        const info = vk.VkSwapchainCreateInfoKHR{
            .sType = vk.VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR,
            .pNext = if (self.modal and device.capabilities != null) &chosen else null,
            .surface = self.surface,
            .minImageCount = wanted,
            .imageFormat = gpu.color_format,
            .imageColorSpace = vk.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR,
            .imageExtent = extent,
            .imageArrayLayers = 1,
            .imageUsage = attachment | vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT,
            .imageSharingMode = vk.VK_SHARING_MODE_EXCLUSIVE,
            .preTransform = vk.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR,
            .compositeAlpha = if (blended) premultiplied else vk.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR,
            .presentMode = mode,
            .clipped = 1,
            .oldSwapchain = old,
        };
        try self.hold(self.finished.len + 1);
        var swapchain: vk.VkSwapchainKHR = null;
        try check(d.vkCreateSwapchainKHR(device.handle, &info, null, &swapchain));
        if (old != null) self.retire(.{ .swapchain = old });
        for (self.finished) |semaphore| self.retire(.{ .semaphore = semaphore });
        self.destroyFrames();
        self.swapchain = swapchain;
        var count: u32 = 0;
        try check(d.vkGetSwapchainImagesKHR(device.handle, swapchain, &count, null));
        const handles = try allocator.alloc(vk.VkImage, count);
        defer allocator.free(handles);
        try check(d.vkGetSwapchainImagesKHR(device.handle, swapchain, &count, handles.ptr));
        const frames = try allocator.alloc(Image, count);
        const finished = allocator.alloc(vk.VkSemaphore, count) catch |failure| {
            allocator.free(frames);
            return failure;
        };
        @memset(finished, null);
        self.frames = frames;
        self.finished = finished;
        for (frames, handles[0..count]) |*image, handle| {
            image.* = .{ .handle = handle, .width = extent.width, .height = extent.height };
        }
        for (finished) |*semaphore| {
            try check(d.vkCreateSemaphore(device.handle, &semaphore_info, null, semaphore));
        }
        self.stale = false;
        return true;
    }

    pub fn draw(
        self: *Target, color: *Image, clear: ?[4]f32, area: vk.VkRect2D,
    ) !vk.VkCommandBuffer {
        const device = self.device;
        const buffer = try self.commands();
        try self.move(color, vk.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
        const op: vk.VkAttachmentLoadOp = if (clear != null)
            vk.VK_ATTACHMENT_LOAD_OP_CLEAR
        else
            vk.VK_ATTACHMENT_LOAD_OP_LOAD;
        const color_info = vk.VkRenderingAttachmentInfo{
            .sType = vk.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO,
            .imageView = color.view, .imageLayout = vk.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .loadOp = op, .storeOp = vk.VK_ATTACHMENT_STORE_OP_STORE,
            .clearValue = .{ .color = .{ .float32 = clear orelse @splat(0) } },
        };
        const info = vk.VkRenderingInfo{
            .sType = vk.VK_STRUCTURE_TYPE_RENDERING_INFO,
            .renderArea = area,
            .layerCount = 1,
            .colorAttachmentCount = 1,
            .pColorAttachments = &color_info,
        };
        device.d.vkCmdBeginRendering(buffer, &info);
        const viewport = vk.VkViewport{
            .x = 0,
            .y = 0,
            .width = @floatFromInt(color.width),
            .height = @floatFromInt(color.height),
            .minDepth = 0,
            .maxDepth = 1,
        };
        device.d.vkCmdSetViewport(buffer, 0, 1, &viewport);
        device.d.vkCmdSetScissor(buffer, 0, 1, &area);
        self.rendering = true;
        return buffer;
    }

    pub fn drawn(self: *Target) void {
        if (!self.rendering) return;
        self.device.d.vkCmdEndRendering(self.slots[self.slot].commands);
        self.rendering = false;
    }

    pub fn send(self: *Target) !void {
        if (!self.recording) return;
        const device = self.device;
        const d = &device.d;
        const slot = &self.slots[self.slot];
        self.drawn();
        const bottom = vk.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT;
        d.vkCmdWriteTimestamp(slot.commands, bottom, self.timer, @intCast(self.slot * 2 + 1));
        slot.timed = true;
        try check(d.vkEndCommandBuffer(slot.commands));
        const stage: vk.VkPipelineStageFlags = vk.VK_PIPELINE_STAGE_TRANSFER_BIT;
        const present_layout = vk.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
        const at = self.current orelse 0;
        const chained = self.exports.len == 0 and self.current != null;
        const shown = chained and self.frames[at].layout == present_layout;
        const handed = self.exports.len > 0 and self.canvas.layout == general;
        const signal = if (shown) &self.finished[at] else if (handed) &self.signal else null;
        const info = vk.VkSubmitInfo{
            .sType = vk.VK_STRUCTURE_TYPE_SUBMIT_INFO,
            .waitSemaphoreCount = @intFromBool(self.await_image != null),
            .pWaitSemaphores = &self.await_image,
            .pWaitDstStageMask = &stage,
            .commandBufferCount = 1,
            .pCommandBuffers = &slot.commands,
            .signalSemaphoreCount = @intFromBool(signal != null),
            .pSignalSemaphores = signal,
        };
        try check(d.vkQueueSubmit(device.queue, 1, &info, slot.fence));
        self.await_image = null;
        slot.pending = true;
        self.recording = false;
    }

    fn collect(self: *Target, index: usize) void {
        const slot = &self.slots[index];
        if (!slot.timed) return;
        var stamps: [2]u64 = .{ 0, 0 };
        const first: u32 = @intCast(index * 2);
        const results = self.device.d.vkGetQueryPoolResults;
        const flags = vk.VK_QUERY_RESULT_64_BIT;
        const size = @sizeOf([2]u64);
        const done = results(self.device.handle, self.timer, first, 2, size, &stamps, 8, flags);
        if (done != vk.VK_SUCCESS) return;
        slot.timed = false;
        const ticks: f64 = @floatFromInt(stamps[1] -% stamps[0]);
        self.gpu_ns += @intFromFloat(ticks * self.device.tick);
    }

    pub fn elapsed(self: *Target) u64 {
        for (0..self.slots.len) |index| self.collect(index);
        defer self.gpu_ns = 0;
        return self.gpu_ns;
    }

    fn hand(self: *Target, index: u32, count: usize) !void {
        try self.move(&self.canvas, source_layout);
        const buffer = try self.commands();
        const shot = if (self.tapping) try self.snap(buffer, count) else null;
        try self.move(&self.canvas, general);
        self.last_whole = self.whole;
        self.last_count = count;
        @memcpy(self.last[0..count], self.damage[0..count]);
        self.whole = false;
        self.damaged = 0;
        try self.send();
        exporting.shut(self.fence);
        self.fence = exporting.fence(self.device, self.signal);
        self.exports[index].image = self.canvas;
        self.exports[index].held = true;
        self.canvas = .{};
        self.current = null;
        self.previous = index;
        self.shown = @intCast(index);
        if (shot) |taken| {
            taken.ns = clock();
            self.shot = (self.shot + 1) % self.shots.len;
            self.unread = @min(self.unread + 1, self.shots.len);
        }
    }

    pub fn present(self: *Target) !void {
        const device = self.device;
        const index = self.current orelse return self.send();
        self.drawn();
        var rects: [16]vk.VkRectLayerKHR = undefined;
        const count = if (self.whole) 0 else self.damaged;
        for (self.damage[0..count], rects[0..count]) |box, *shown| {
            shown.* = .{ .offset = box.offset, .extent = box.extent, .layer = 0 };
        }
        if (self.exports.len > 0) return self.hand(index, count);
        self.whole = false;
        self.damaged = 0;
        const image = &self.frames[index];
        try self.move(&self.canvas, source_layout);
        try self.move(image, write_layout);
        const layers = sublayers(0, 0, 1);
        const copy = vk.VkImageCopy{
            .srcSubresource = layers,
            .dstSubresource = layers,
            .extent = .{
                .width = @min(self.canvas.width, image.width),
                .height = @min(self.canvas.height, image.height),
                .depth = 1,
            },
        };
        const buffer = try self.commands();
        const canvas = self.canvas.handle;
        const target = image.handle;
        const d = &device.d;
        d.vkCmdCopyImage(buffer, canvas, source_layout, target, write_layout, 1, &copy);
        const shot = if (self.tapping) try self.snap(buffer, count) else null;
        try self.move(image, vk.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR);
        try self.send();
        self.current = null;
        const region = vk.VkPresentRegionKHR{
            .rectangleCount = @intCast(count),
            .pRectangles = &rects,
        };
        const regions = vk.VkPresentRegionsKHR{
            .sType = vk.VK_STRUCTURE_TYPE_PRESENT_REGIONS_KHR,
            .swapchainCount = 1,
            .pRegions = &region,
        };
        const info = vk.VkPresentInfoKHR{
            .sType = vk.VK_STRUCTURE_TYPE_PRESENT_INFO_KHR,
            .pNext = if (device.present_regions and count > 0) &regions else null,
            .waitSemaphoreCount = 1,
            .pWaitSemaphores = &self.finished[index],
            .swapchainCount = 1,
            .pSwapchains = &self.swapchain,
            .pImageIndices = &index,
        };
        const result = d.vkQueuePresentKHR(device.queue, &info);
        if (shot) |taken| {
            const io = std.Io.Threaded.global_single_threaded.io();
            taken.ns = @intCast(std.Io.Clock.awake.now(io).nanoseconds);
            self.shot = (self.shot + 1) % self.shots.len;
            self.unread = @min(self.unread + 1, self.shots.len);
        }
        if (result == vk.VK_ERROR_OUT_OF_DATE_KHR or result == vk.VK_SUBOPTIMAL_KHR) {
            self.stale = true;
        } else try check(result);
    }
};

const general = vk.VK_IMAGE_LAYOUT_GENERAL;

pub fn clock() u64 {
    const io = std.Io.Threaded.global_single_threaded.io();
    return @intCast(std.Io.Clock.awake.now(io).nanoseconds);
}

pub fn subrange(level: usize, levels: u32, layer: u32, layers: u32) vk.VkImageSubresourceRange {
    return .{
        .aspectMask = color_aspect,
        .baseMipLevel = @intCast(level),
        .levelCount = levels,
        .baseArrayLayer = layer,
        .layerCount = layers,
    };
}

pub fn sublayers(level: usize, layer: u32, layers: u32) vk.VkImageSubresourceLayers {
    return .{
        .aspectMask = color_aspect,
        .mipLevel = @intCast(level),
        .baseArrayLayer = layer,
        .layerCount = layers,
    };
}

const Use = struct { stage: vk.VkPipelineStageFlags, access: vk.VkAccessFlags };

fn use(layout: Layout) Use {
    return switch (layout) {
        write_layout => .{
            .stage = vk.VK_PIPELINE_STAGE_TRANSFER_BIT,
            .access = vk.VK_ACCESS_TRANSFER_WRITE_BIT,
        },
        source_layout => .{
            .stage = vk.VK_PIPELINE_STAGE_TRANSFER_BIT,
            .access = vk.VK_ACCESS_TRANSFER_READ_BIT,
        },
        read_layout => .{
            .stage = vk.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
            .access = vk.VK_ACCESS_SHADER_READ_BIT,
        },
        vk.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL => .{
            .stage = vk.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
            .access = color_access,
        },
        else => .{ .stage = vk.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, .access = 0 },
    };
}

var offsets: [2]u64 = .{ 0, 0 };

fn copied(
    _: vk.VkCommandBuffer,
    _: vk.VkImage,
    _: vk.VkImageLayout,
    _: vk.VkBuffer,
    count: u32,
    regions: [*c]const vk.VkBufferImageCopy,
) callconv(.c) void {
    for (regions[0..count], offsets[0..count]) |region, *offset| offset.* = region.bufferOffset;
}

fn fenced(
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
) callconv(.c) void {}

test "a tap packs each damage rectangle row by row and a full ring taps the whole canvas" {
    var device: Device = undefined;
    device.d.vkCmdCopyImageToBuffer = &copied;
    device.d.vkCmdPipelineBarrier = &fenced;
    var target: Target = .{ .device = &device, .width = 8, .height = 4, .whole = false };
    target.canvas = .{ .width = 8, .height = 4 };
    for (&target.shots) |*shot| shot.buffer.size = 1 << 10;
    target.damage[0] = .{ .offset = .{ .x = 1, .y = 1 }, .extent = .{ .width = 2, .height = 2 } };
    target.damage[1] = .{ .offset = .{ .x = 4, .y = 0 }, .extent = .{ .width = 3, .height = 1 } };
    const shot = try target.snap(null, 2);
    try std.testing.expectEqual(2, shot.count);
    try std.testing.expectEqual(28, shot.bytes);
    try std.testing.expectEqual([2]u64{ 0, 16 }, offsets);
    target.unread = target.shots.len;
    const whole = try target.snap(null, 2);
    try std.testing.expectEqual(1, whole.count);
    try std.testing.expectEqual(128, whole.bytes);
    try std.testing.expectEqual(8, whole.rects[0].extent.width);
}

test "rebuild takes a fixed surface extent, clamps a free one and skips a zero one" {
    const Fake = struct {
        var limits = std.mem.zeroes(vk.VkSurfaceCapabilitiesKHR);
        var extent: vk.VkExtent2D = .{ .width = 0, .height = 0 };
        var created: usize = 0;
        var request: [2]u32 = .{ 0, 0 };
        fn capabilities(
            _: vk.VkPhysicalDevice,
            _: vk.VkSurfaceKHR,
            out: [*c]vk.VkSurfaceCapabilitiesKHR,
        ) callconv(.c) vk.VkResult {
            out.* = limits;
            return vk.VK_SUCCESS;
        }
        fn modes(
            _: vk.VkPhysicalDevice,
            _: vk.VkSurfaceKHR,
            count: [*c]u32,
            _: [*c]vk.VkPresentModeKHR,
        ) callconv(.c) vk.VkResult {
            count.* = 1;
            return vk.VK_SUCCESS;
        }
        fn fewest(
            _: vk.VkPhysicalDevice,
            info: [*c]const vk.VkPhysicalDeviceSurfaceInfo2KHR,
            out: [*c]vk.VkSurfaceCapabilities2KHR,
        ) callconv(.c) vk.VkResult {
            const each: *const vk.VkSurfacePresentModeKHR = @ptrCast(@alignCast(info.*.pNext));
            const fifo = each.presentMode == vk.VK_PRESENT_MODE_FIFO_KHR;
            out.*.surfaceCapabilities.minImageCount = if (fifo) 2 else 4;
            return vk.VK_SUCCESS;
        }
        fn create(
            _: vk.VkDevice,
            info: [*c]const vk.VkSwapchainCreateInfoKHR,
            _: [*c]const vk.VkAllocationCallbacks,
            _: [*c]vk.VkSwapchainKHR,
        ) callconv(.c) vk.VkResult {
            extent = info.*.imageExtent;
            request = .{ info.*.minImageCount, @intCast(info.*.presentMode) };
            created += 1;
            return vk.VK_ERROR_INITIALIZATION_FAILED;
        }
    };
    var device: Device = undefined;
    device.i.vkGetPhysicalDeviceSurfaceCapabilitiesKHR = &Fake.capabilities;
    device.i.vkGetPhysicalDeviceSurfacePresentModesKHR = &Fake.modes;
    device.d.vkCreateSwapchainKHR = &Fake.create;
    device.capabilities = null;
    var target: Target = .{ .device = &device, .width = 800, .height = 600, .recording = true };
    defer target.slots[0].retired.deinit(allocator);
    Fake.limits.currentExtent = .{ .width = 640, .height = 480 };
    try std.testing.expectError(error.VulkanFailed, target.rebuild());
    try std.testing.expectEqual(vk.VkExtent2D{ .width = 640, .height = 480 }, Fake.extent);
    Fake.limits.minImageCount = 4;
    Fake.limits.maxImageCount = 5;
    try std.testing.expectError(error.VulkanFailed, target.rebuild());
    try std.testing.expectEqual([2]u32{ 4, vk.VK_PRESENT_MODE_FIFO_KHR }, Fake.request);
    device.capabilities = &Fake.fewest;
    target.mailbox = true;
    try std.testing.expectError(error.VulkanFailed, target.rebuild());
    try std.testing.expectEqual([2]u32{ 4, vk.VK_PRESENT_MODE_FIFO_KHR }, Fake.request);
    target.modal = true;
    try std.testing.expectError(error.VulkanFailed, target.rebuild());
    try std.testing.expectEqual([2]u32{ 2, vk.VK_PRESENT_MODE_FIFO_KHR }, Fake.request);
    target.images = 9;
    try std.testing.expectError(error.VulkanFailed, target.rebuild());
    try std.testing.expectEqual(5, Fake.request[0]);
    const free = std.math.maxInt(u32);
    Fake.limits.currentExtent = .{ .width = free, .height = free };
    Fake.limits.minImageExtent = .{ .width = 1, .height = 1 };
    Fake.limits.maxImageExtent = .{ .width = 700, .height = 4096 };
    try std.testing.expectError(error.VulkanFailed, target.rebuild());
    try std.testing.expectEqual(vk.VkExtent2D{ .width = 700, .height = 600 }, Fake.extent);
    Fake.limits.currentExtent = .{ .width = 0, .height = 0 };
    try std.testing.expectEqual(false, try target.rebuild());
    try std.testing.expectEqual(6, Fake.created);
}

test "a staging buffer goes 2 s after its last use, a large one 2 s after its last large use" {
    const second = std.time.ns_per_s;
    var target: Target = .{ .device = undefined, .width = 8, .height = 8 };
    var slot: Slot = .{ .touched = 10 * second, .crowded = 9 * second };
    slot.staging.size = staging_keep;
    try std.testing.expect(!target.spent(&slot, 0, 11 * second + second / 2));
    try std.testing.expect(target.spent(&slot, 0, 12 * second));
    try std.testing.expect(!target.spent(&slot, staging_keep, forever));
    slot.staging.size = 4 * staging_keep;
    try std.testing.expect(target.spent(&slot, 0, 11 * second));
    slot.crowded = 10 * second;
    try std.testing.expect(!target.spent(&slot, 0, 11 * second));
}

test "a target of an owned canvas keeps its staging up to 4 MiB and the rest while used" {
    var device: gpu.Device = undefined;
    var target: Target = .{ .device = &device, .width = 8, .height = 8, .lean = false };
    target.now_ns = 60 * std.time.ns_per_s;
    var slot: Slot = .{};
    slot.staging.size = steady_keep;
    try std.testing.expect(!target.spent(&slot, 0, forever));
    slot.staging.size = steady_keep + 1;
    try std.testing.expect(target.spent(&slot, 0, target.now_ns));
    slot.staging.used = 1;
    try std.testing.expect(!target.spent(&slot, 0, forever));
    target.lean = true;
    slot.staging.size = staging_keep;
    try std.testing.expect(target.spent(&slot, 0, target.now_ns));
}
