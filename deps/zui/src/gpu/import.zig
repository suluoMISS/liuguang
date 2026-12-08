// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const vk = @import("vulkan");
const gpu = @import("device.zig");
const targets = @import("target.zig");
const surface = @import("../surface.zig");
const features = @import("../features.zig");
const check = gpu.check;

const sampled_usage = vk.VK_IMAGE_USAGE_SAMPLED_BIT | vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;

const ImportMemoryWin32 = extern struct {
    sType: u32 = 1000073000,
    pNext: ?*const anyopaque = null,
    handleType: u32,
    handle: ?*anyopaque,
    name: ?*const anyopaque = null,
};

const ImportMetalIOSurface = extern struct {
    sType: u32 = 1000311009,
    pNext: ?*const anyopaque = null,
    ioSurface: ?*anyopaque,
};

const ImportMetalTexture = extern struct {
    sType: u32 = 1000311005,
    pNext: ?*const anyopaque = null,
    plane: u32 = vk.VK_IMAGE_ASPECT_COLOR_BIT,
    mtlTexture: ?*anyopaque,
};

pub fn vkFormat(fmt: surface.ExternalFormat) vk.VkFormat {
    return switch (fmt) {
        .bgra8 => vk.VK_FORMAT_B8G8R8A8_UNORM,
        .rgba8 => vk.VK_FORMAT_R8G8B8A8_UNORM,
    };
}

pub fn importImage(device: *gpu.Device, desc: surface.ExternalTexture) !targets.Image {
    if (!features.active.external_import) return error.Unsupported;
    if (desc.width == 0 or desc.height == 0) return error.InvalidDimensions;
    const fmt = vkFormat(desc.format);
    return switch (desc.handle) {
        .dma_buf => |d| importDmaBuf(device, desc.width, desc.height, fmt, d),
        .dxgi_shared => |w| importWin32(device, desc.width, desc.height, fmt, w),
        .metal_iosurface => |m| importMetal(device, desc.width, desc.height, fmt, m),
    };
}

fn importDmaBuf(
    device: *gpu.Device,
    width: u32,
    height: u32,
    fmt: vk.VkFormat,
    d: @FieldType(surface.ExternalHandle, "dma_buf"),
) !targets.Image {
    if (builtin.os.tag != .linux) return error.Unsupported;
    if (d.fd < 0 or !device.import_dmabuf) return error.Unsupported;
    const plane = vk.VkSubresourceLayout{
        .offset = d.offset,
        .size = 0,
        .rowPitch = d.stride,
        .arrayPitch = 0,
        .depthPitch = 0,
    };
    const explicit = vk.VkImageDrmFormatModifierExplicitCreateInfoEXT{
        .sType = vk.VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_EXPLICIT_CREATE_INFO_EXT,
        .drmFormatModifier = d.modifier,
        .drmFormatModifierPlaneCount = 1,
        .pPlaneLayouts = &plane,
    };
    const use_drm = d.modifier != 0;
    const external = vk.VkExternalMemoryImageCreateInfo{
        .sType = vk.VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
        .pNext = if (use_drm) &explicit else null,
        .handleTypes = vk.VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
    };
    const dup_fd = std.c.dup(d.fd);
    if (dup_fd < 0) return error.VulkanFailed;
    var owned = true;
    errdefer if (owned) {
        _ = std.c.close(dup_fd);
    };
    const mem_import = vk.VkImportMemoryFdInfoKHR{
        .sType = vk.VK_STRUCTURE_TYPE_IMPORT_MEMORY_FD_INFO_KHR,
        .handleType = vk.VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
        .fd = dup_fd,
    };
    const shape: targets.Shape = .{ .width = width, .height = height, .array = true };
    const tiling = if (use_drm)
        vk.VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT
    else
        vk.VK_IMAGE_TILING_LINEAR;
    const extra: targets.Extra = .{
        .image = &external,
        .memory = &mem_import,
        .tiling = tiling,
    };
    const img = try targets.Image.make(device, shape, fmt, sampled_usage, extra);
    owned = false;
    return img;
}

fn importWin32(
    device: *gpu.Device,
    width: u32,
    height: u32,
    fmt: vk.VkFormat,
    w: @FieldType(surface.ExternalHandle, "dxgi_shared"),
) !targets.Image {
    if (builtin.os.tag != .windows) return error.Unsupported;
    if (w.handle == 0 or !device.import_win32) return error.Unsupported;
    const handle_type: u32 = if (w.nt_handle)
        vk.VK_EXTERNAL_MEMORY_HANDLE_TYPE_D3D11_TEXTURE_BIT
    else
        vk.VK_EXTERNAL_MEMORY_HANDLE_TYPE_D3D11_TEXTURE_KMT_BIT;
    const external = vk.VkExternalMemoryImageCreateInfo{
        .sType = vk.VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
        .handleTypes = handle_type,
    };
    const win32_mem = ImportMemoryWin32{
        .handleType = handle_type,
        .handle = @ptrFromInt(w.handle),
    };
    const shape: targets.Shape = .{ .width = width, .height = height, .array = true };
    const extra: targets.Extra = .{
        .image = &external,
        .memory = &win32_mem,
        .tiling = vk.VK_IMAGE_TILING_OPTIMAL,
    };
    return targets.Image.make(device, shape, fmt, sampled_usage, extra);
}

fn importMetal(
    device: *gpu.Device,
    width: u32,
    height: u32,
    fmt: vk.VkFormat,
    m: @FieldType(surface.ExternalHandle, "metal_iosurface"),
) !targets.Image {
    if (builtin.os.tag != .macos) return error.Unsupported;
    if (!device.import_metal) return error.Unsupported;
    const shape: targets.Shape = .{ .width = width, .height = height, .array = true };
    if (m.metal_texture) |tex| {
        const mtl_tex = ImportMetalTexture{ .mtlTexture = tex };
        const extra: targets.Extra = .{ .image = &mtl_tex };
        return createWithoutMemory(device, shape, fmt, extra);
    }
    const mtl_io = ImportMetalIOSurface{ .ioSurface = m.iosurface };
    const extra: targets.Extra = .{ .image = &mtl_io };
    return createWithoutMemory(device, shape, fmt, extra);
}

fn createWithoutMemory(
    device: *gpu.Device,
    shape: targets.Shape,
    fmt: vk.VkFormat,
    extra: targets.Extra,
) !targets.Image {
    const d = &device.d;
    const info = vk.VkImageCreateInfo{
        .sType = vk.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
        .pNext = extra.image,
        .imageType = vk.VK_IMAGE_TYPE_2D,
        .format = fmt,
        .extent = .{ .width = shape.width, .height = shape.height, .depth = 1 },
        .mipLevels = 1,
        .arrayLayers = 1,
        .samples = vk.VK_SAMPLE_COUNT_1_BIT,
        .tiling = vk.VK_IMAGE_TILING_OPTIMAL,
        .usage = sampled_usage,
        .sharingMode = vk.VK_SHARING_MODE_EXCLUSIVE,
        .initialLayout = vk.VK_IMAGE_LAYOUT_UNDEFINED,
    };
    var img = targets.Image{ .width = shape.width, .height = shape.height };
    try check(d.vkCreateImage(device.handle, &info, null, &img.handle));
    errdefer d.vkDestroyImage(device.handle, img.handle, null);
    const view_info = vk.VkImageViewCreateInfo{
        .sType = vk.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
        .image = img.handle,
        .viewType = vk.VK_IMAGE_VIEW_TYPE_2D_ARRAY,
        .format = fmt,
        .subresourceRange = targets.subrange(0, 1, 0, 1),
    };
    try check(d.vkCreateImageView(device.handle, &view_info, null, &img.view));
    return img;
}

test "external format maps cleanly to vulkan formats" {
    try std.testing.expectEqual(@as(vk.VkFormat, vk.VK_FORMAT_B8G8R8A8_UNORM), vkFormat(.bgra8));
    try std.testing.expectEqual(@as(vk.VkFormat, vk.VK_FORMAT_R8G8B8A8_UNORM), vkFormat(.rgba8));
}
