// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const vk = @import("vulkan");
const gpu = @import("device.zig");
const targets = @import("target.zig");
const check = gpu.check;

pub const fourcc: u32 = 0x34325241;
const features = vk.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT |
    vk.VK_FORMAT_FEATURE_TRANSFER_SRC_BIT | vk.VK_FORMAT_FEATURE_TRANSFER_DST_BIT;
const usage = vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT |
    vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT;
const dma_buf = vk.VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT;
const Known = vk.VkDrmFormatModifierPropertiesEXT;

pub const Buffer = struct {
    image: targets.Image = .{},
    fd: i32 = -1,
    stride: u32 = 0,
    offset: u32 = 0,
    modifier: u64 = 0,
    held: bool = false,

    pub fn create(device: *gpu.Device, width: u32, height: u32, offered: []const u64) !Buffer {
        const calls = device.exporting orelse return error.VulkanFailed;
        var known: [64]Known = undefined;
        var list = vk.VkDrmFormatModifierPropertiesListEXT{
            .sType = vk.VK_STRUCTURE_TYPE_DRM_FORMAT_MODIFIER_PROPERTIES_LIST_EXT,
            .drmFormatModifierCount = known.len,
            .pDrmFormatModifierProperties = &known,
        };
        var properties = vk.VkFormatProperties2{
            .sType = vk.VK_STRUCTURE_TYPE_FORMAT_PROPERTIES_2,
            .pNext = &list,
        };
        const query = device.i.vkGetPhysicalDeviceFormatProperties2;
        query(device.physical, gpu.color_format, &properties);
        var chosen: [64]u64 = undefined;
        const usable = choose(offered, known[0..list.drmFormatModifierCount], &chosen);
        if (usable.len == 0) return error.VulkanFailed;
        const listed = vk.VkImageDrmFormatModifierListCreateInfoEXT{
            .sType = vk.VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_LIST_CREATE_INFO_EXT,
            .drmFormatModifierCount = @intCast(usable.len),
            .pDrmFormatModifiers = usable.ptr,
        };
        const external = vk.VkExternalMemoryImageCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
            .pNext = &listed,
            .handleTypes = dma_buf,
        };
        const memory = vk.VkExportMemoryAllocateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO,
            .handleTypes = dma_buf,
        };
        const shape: targets.Shape = .{ .width = width, .height = height };
        const extra: targets.Extra = .{ .image = &external, .memory = &memory, .tiling = drm };
        var b: Buffer = .{ .image = try .make(device, shape, gpu.color_format, usage, extra) };
        errdefer b.destroy(device);
        const handle = device.handle;
        var drm_info = vk.VkImageDrmFormatModifierPropertiesEXT{
            .sType = vk.VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_PROPERTIES_EXT,
        };
        const image = b.image.handle;
        try check(calls.vkGetImageDrmFormatModifierPropertiesEXT(handle, image, &drm_info));
        const aspect = vk.VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT;
        const plane = vk.VkImageSubresource{ .aspectMask = aspect };
        var layout: vk.VkSubresourceLayout = undefined;
        calls.vkGetImageSubresourceLayout(handle, image, &plane, &layout);
        const fd_info = vk.VkMemoryGetFdInfoKHR{
            .sType = vk.VK_STRUCTURE_TYPE_MEMORY_GET_FD_INFO_KHR,
            .memory = b.image.memory,
            .handleType = dma_buf,
        };
        try check(calls.vkGetMemoryFdKHR(handle, &fd_info, &b.fd));
        b.stride = @intCast(layout.rowPitch);
        b.offset = @intCast(layout.offset);
        b.modifier = drm_info.drmFormatModifier;
        return b;
    }

    pub fn destroy(b: *Buffer, device: *gpu.Device) void {
        b.image.destroy(device);
        shut(b.fd);
        b.* = .{};
    }
};

const drm = vk.VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT;

pub fn choose(offered: []const u64, known: []const Known, out: []u64) []u64 {
    var count: usize = 0;
    for (known) |k| {
        if (k.drmFormatModifierPlaneCount != 1 or count == out.len) continue;
        if (k.drmFormatModifierTilingFeatures & features != features) continue;
        if (std.mem.findScalar(u64, offered, k.drmFormatModifier) == null) continue;
        out[count] = k.drmFormatModifier;
        count += 1;
    }
    return out[0..count];
}

pub fn fence(device: *gpu.Device, semaphore: vk.VkSemaphore) i32 {
    const calls = device.exporting orelse return -1;
    const info = vk.VkSemaphoreGetFdInfoKHR{
        .sType = vk.VK_STRUCTURE_TYPE_SEMAPHORE_GET_FD_INFO_KHR,
        .semaphore = semaphore,
        .handleType = vk.VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT,
    };
    var fd: c_int = -1;
    return if (calls.vkGetSemaphoreFdKHR(device.handle, &info, &fd) == vk.VK_SUCCESS) fd else -1;
}

pub fn shut(fd: i32) void {
    if (builtin.os.tag != .windows and fd >= 0) _ = std.c.close(fd);
}

test "a modifier is chosen when the caller offers it and it has one plane and the features" {
    const all = features | vk.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT;
    const rows = [4][3]u64{ .{ 0, 1, all }, .{ 7, 2, all }, .{ 9, 1, 1 }, .{ 5, 1, all } };
    var known: [4]Known = undefined;
    for (&known, rows) |*k, row| k.* = .{
        .drmFormatModifier = row[0],
        .drmFormatModifierPlaneCount = @intCast(row[1]),
        .drmFormatModifierTilingFeatures = @intCast(row[2]),
    };
    var out: [4]u64 = undefined;
    try std.testing.expectEqualSlices(u64, &.{ 0, 5 }, choose(&.{ 5, 7, 9, 0 }, &known, &out));
    try std.testing.expectEqual(0, choose(&.{3}, &known, &out).len);
}
