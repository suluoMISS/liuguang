// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const builtin = @import("builtin");
const std = @import("std");
const vk = @import("vulkan");
const system = @import("window_system.zig");
const Pipelines = @import("pipelines.zig").Pipelines;

pub const color_format: vk.VkFormat = vk.VK_FORMAT_B8G8R8A8_UNORM;

const Needs = vk.VkMemoryRequirements;
const Flags = vk.VkMemoryPropertyFlags;

pub fn Pfn(comptime name: []const u8) type {
    return @typeInfo(@field(vk, "PFN_vk" ++ name)).optional.child;
}

fn load(comptime Calls: type, get: anytype, owner: anytype) !Calls {
    var calls: Calls = undefined;
    inline for (@typeInfo(Calls).@"struct".field_names) |field| {
        const found = get(owner, field) orelse return error.MissingVulkanFunction;
        @field(calls, field) = @ptrCast(found);
    }
    return calls;
}

pub const InstanceCalls = struct {
    vkDestroyInstance: Pfn("DestroyInstance"),
    vkEnumeratePhysicalDevices: Pfn("EnumeratePhysicalDevices"),
    vkGetPhysicalDeviceProperties: Pfn("GetPhysicalDeviceProperties"),
    vkGetPhysicalDeviceFeatures: Pfn("GetPhysicalDeviceFeatures"),
    vkGetPhysicalDeviceQueueFamilyProperties: Pfn("GetPhysicalDeviceQueueFamilyProperties"),
    vkGetPhysicalDeviceMemoryProperties: Pfn("GetPhysicalDeviceMemoryProperties"),
    vkEnumerateDeviceExtensionProperties: Pfn("EnumerateDeviceExtensionProperties"),
    vkCreateDevice: Pfn("CreateDevice"),
    vkGetDeviceProcAddr: Pfn("GetDeviceProcAddr"),
    vkDestroySurfaceKHR: Pfn("DestroySurfaceKHR"),
    vkGetPhysicalDeviceSurfaceCapabilitiesKHR: Pfn("GetPhysicalDeviceSurfaceCapabilitiesKHR"),
    vkGetPhysicalDeviceSurfacePresentModesKHR: Pfn("GetPhysicalDeviceSurfacePresentModesKHR"),
    vkGetPhysicalDeviceFormatProperties2: Pfn("GetPhysicalDeviceFormatProperties2"),
};

pub const ExportCalls = struct {
    vkGetMemoryFdKHR: Pfn("GetMemoryFdKHR"),
    vkGetSemaphoreFdKHR: Pfn("GetSemaphoreFdKHR"),
    vkGetImageDrmFormatModifierPropertiesEXT: Pfn("GetImageDrmFormatModifierPropertiesEXT"),
    vkGetImageSubresourceLayout: Pfn("GetImageSubresourceLayout"),
};
const maintenance1 = "VK_KHR_swapchain_maintenance1";
const exports = [_][:0]const u8{
    "VK_EXT_image_drm_format_modifier",
    "VK_EXT_external_memory_dma_buf",
    "VK_KHR_external_memory_fd",
    "VK_KHR_external_semaphore_fd",
};

pub const DeviceCalls = struct {
    vkDestroyDevice: Pfn("DestroyDevice"),
    vkGetDeviceQueue: Pfn("GetDeviceQueue"),
    vkDeviceWaitIdle: Pfn("DeviceWaitIdle"),
    vkCreateSwapchainKHR: Pfn("CreateSwapchainKHR"),
    vkDestroySwapchainKHR: Pfn("DestroySwapchainKHR"),
    vkGetSwapchainImagesKHR: Pfn("GetSwapchainImagesKHR"),
    vkAcquireNextImageKHR: Pfn("AcquireNextImageKHR"),
    vkQueuePresentKHR: Pfn("QueuePresentKHR"),
    vkCreateImage: Pfn("CreateImage"),
    vkDestroyImage: Pfn("DestroyImage"),
    vkGetImageMemoryRequirements: Pfn("GetImageMemoryRequirements"),
    vkBindImageMemory: Pfn("BindImageMemory"),
    vkCreateImageView: Pfn("CreateImageView"),
    vkDestroyImageView: Pfn("DestroyImageView"),
    vkCreateSampler: Pfn("CreateSampler"),
    vkDestroySampler: Pfn("DestroySampler"),
    vkCreateBuffer: Pfn("CreateBuffer"),
    vkDestroyBuffer: Pfn("DestroyBuffer"),
    vkGetBufferMemoryRequirements: Pfn("GetBufferMemoryRequirements"),
    vkBindBufferMemory: Pfn("BindBufferMemory"),
    vkAllocateMemory: Pfn("AllocateMemory"),
    vkFreeMemory: Pfn("FreeMemory"),
    vkMapMemory: Pfn("MapMemory"),
    vkCreateShaderModule: Pfn("CreateShaderModule"),
    vkDestroyShaderModule: Pfn("DestroyShaderModule"),
    vkCreateDescriptorSetLayout: Pfn("CreateDescriptorSetLayout"),
    vkDestroyDescriptorSetLayout: Pfn("DestroyDescriptorSetLayout"),
    vkCreatePipelineLayout: Pfn("CreatePipelineLayout"),
    vkDestroyPipelineLayout: Pfn("DestroyPipelineLayout"),
    vkCreateGraphicsPipelines: Pfn("CreateGraphicsPipelines"),
    vkDestroyPipeline: Pfn("DestroyPipeline"),
    vkCreateDescriptorPool: Pfn("CreateDescriptorPool"),
    vkDestroyDescriptorPool: Pfn("DestroyDescriptorPool"),
    vkAllocateDescriptorSets: Pfn("AllocateDescriptorSets"),
    vkFreeDescriptorSets: Pfn("FreeDescriptorSets"),
    vkUpdateDescriptorSets: Pfn("UpdateDescriptorSets"),
    vkCreateCommandPool: Pfn("CreateCommandPool"),
    vkDestroyCommandPool: Pfn("DestroyCommandPool"),
    vkResetCommandPool: Pfn("ResetCommandPool"),
    vkAllocateCommandBuffers: Pfn("AllocateCommandBuffers"),
    vkBeginCommandBuffer: Pfn("BeginCommandBuffer"),
    vkEndCommandBuffer: Pfn("EndCommandBuffer"),
    vkQueueSubmit: Pfn("QueueSubmit"),
    vkCreateFence: Pfn("CreateFence"),
    vkDestroyFence: Pfn("DestroyFence"),
    vkWaitForFences: Pfn("WaitForFences"),
    vkResetFences: Pfn("ResetFences"),
    vkCreateSemaphore: Pfn("CreateSemaphore"),
    vkDestroySemaphore: Pfn("DestroySemaphore"),
    vkCmdBeginRendering: Pfn("CmdBeginRendering"),
    vkCmdEndRendering: Pfn("CmdEndRendering"),
    vkCmdBindPipeline: Pfn("CmdBindPipeline"),
    vkCmdBindDescriptorSets: Pfn("CmdBindDescriptorSets"),
    vkCmdPushConstants: Pfn("CmdPushConstants"),
    vkCmdDraw: Pfn("CmdDraw"),
    vkCmdSetViewport: Pfn("CmdSetViewport"),
    vkCmdSetScissor: Pfn("CmdSetScissor"),
    vkCmdPipelineBarrier: Pfn("CmdPipelineBarrier"),
    vkCreateQueryPool: Pfn("CreateQueryPool"),
    vkDestroyQueryPool: Pfn("DestroyQueryPool"),
    vkCmdResetQueryPool: Pfn("CmdResetQueryPool"),
    vkCmdWriteTimestamp: Pfn("CmdWriteTimestamp"),
    vkGetQueryPoolResults: Pfn("GetQueryPoolResults"),
    vkCmdCopyBuffer: Pfn("CmdCopyBuffer"),
    vkCmdCopyImage: Pfn("CmdCopyImage"),
    vkCmdCopyImageToBuffer: Pfn("CmdCopyImageToBuffer"),
    vkCmdCopyBufferToImage: Pfn("CmdCopyBufferToImage"),
    vkCmdBlitImage: Pfn("CmdBlitImage"),
    vkCmdClearColorImage: Pfn("CmdClearColorImage"),
};

pub const Device = struct {
    library: system.Library,
    instance: vk.VkInstance,
    physical: vk.VkPhysicalDevice,
    handle: vk.VkDevice,
    queue: vk.VkQueue,
    family: u32,
    memory: vk.VkPhysicalDeviceMemoryProperties,
    present_regions: bool,
    compressed: bool,
    import_dmabuf: bool = false,
    import_win32: bool = false,
    import_metal: bool = false,
    max_image_dim: u32 = 4096,
    tick: f64,
    capabilities: ?Pfn("GetPhysicalDeviceSurfaceCapabilities2KHR") = null,
    exporting: ?ExportCalls = null,
    i: InstanceCalls,
    s: system.Calls,
    d: DeviceCalls,
    pipelines: ?*Pipelines = null,
    users: u32 = 0,

    var shared: ?*Device = null;

    pub fn acquire(display: *system.Connection) !*Device {
        if (shared) |device| {
            device.users += 1;
            return device;
        }
        const device = try std.heap.c_allocator.create(Device);
        errdefer std.heap.c_allocator.destroy(device);
        const narrowed = system.choose();
        open(device, display) catch |failure| {
            if (!narrowed) return failure;
            system.forget();
            try open(device, display);
        };
        device.users = 1;
        shared = device;
        return device;
    }

    pub fn release(self: *Device) void {
        self.users -= 1;
        if (self.users != 0) return;
        shared = null;
        _ = self.d.vkDeviceWaitIdle(self.handle);
        if (self.pipelines) |pipelines| pipelines.destroy();
        self.d.vkDestroyDevice(self.handle, null);
        self.i.vkDestroyInstance(self.instance, null);
        self.library.close();
        std.heap.c_allocator.destroy(self);
    }

    fn open(self: *Device, display: *system.Connection) !void {
        var library = try system.openLoader();
        errdefer library.close();
        const get = library.lookup(Pfn("GetInstanceProcAddr"), "vkGetInstanceProcAddr") orelse
            return error.MissingVulkanFunction;
        const named = get(null, "vkCreateInstance") orelse return error.MissingVulkanFunction;
        const create: Pfn("CreateInstance") = @ptrCast(named);
        const listed_name = get(null, "vkEnumerateInstanceExtensionProperties") orelse
            return error.MissingVulkanFunction;
        const list: Pfn("EnumerateInstanceExtensionProperties") = @ptrCast(listed_name);
        var instance_offer: [128]vk.VkExtensionProperties = undefined;
        var offer_count: u32 = instance_offer.len;
        if (list(null, &offer_count, &instance_offer) < 0) offer_count = 0;
        const offer = instance_offer[0..offer_count];
        const portable = has(offer, "VK_KHR_portability_enumeration");
        const enumerated = system.instance_flags == 0 or portable;
        var instance_names: [8][*c]const u8 = undefined;
        var instance_count = system.instance_extensions.len - @intFromBool(!enumerated);
        @memcpy(instance_names[0..instance_count], system.instance_extensions[0..instance_count]);
        const counts = [2][:0]const u8{
            "VK_KHR_get_surface_capabilities2",
            "VK_KHR_surface_maintenance1",
        };
        const surface_maintained = has(offer, counts[0]) and has(offer, counts[1]);
        if (surface_maintained) for (counts) |name| {
            instance_names[instance_count] = name;
            instance_count += 1;
        };
        const application = vk.VkApplicationInfo{
            .sType = vk.VK_STRUCTURE_TYPE_APPLICATION_INFO,
            .pApplicationName = "zui",
            .apiVersion = vk.VK_API_VERSION_1_3,
        };
        const instance_info = vk.VkInstanceCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
            .flags = if (enumerated) system.instance_flags else 0,
            .pApplicationInfo = &application,
            .enabledExtensionCount = @intCast(instance_count),
            .ppEnabledExtensionNames = &instance_names,
        };
        var instance: vk.VkInstance = null;
        try check(create(&instance_info, null, &instance));
        const i = try load(InstanceCalls, get, instance);
        errdefer i.vkDestroyInstance(instance, null);
        const s = try load(system.Calls, get, instance);

        var found: [8]vk.VkPhysicalDevice = undefined;
        var count: u32 = found.len;
        const listed = i.vkEnumeratePhysicalDevices(instance, &count, &found);
        if (listed != vk.VK_SUCCESS and listed != vk.VK_INCOMPLETE) return error.VulkanFailed;
        var chosen: ?vk.VkPhysicalDevice = null;
        var family: u32 = 0;
        var properties: vk.VkPhysicalDeviceProperties = undefined;
        for (found[0..count]) |candidate| {
            i.vkGetPhysicalDeviceProperties(candidate, &properties);
            if (properties.apiVersion < vk.VK_API_VERSION_1_3) continue;
            family = drawFamily(&i, &s, candidate, display) orelse continue;
            chosen = candidate;
            break;
        }
        const physical = chosen orelse return error.NoVulkanDevice;

        var available: [512]vk.VkExtensionProperties = undefined;
        var available_count: u32 = available.len;
        const enumerate = i.vkEnumerateDeviceExtensionProperties;
        const listing = enumerate(physical, null, &available_count, &available);
        if (listing != vk.VK_SUCCESS and listing != vk.VK_INCOMPLETE) available_count = 0;
        const known = available[0..available_count];
        const regions = has(known, "VK_KHR_incremental_present");
        const swapchain_maintained = surface_maintained and has(known, maintenance1);
        const exportable = for (exports) |name| {
            if (!has(known, name)) break false;
        } else true;
        const can_dmabuf = builtin.os.tag == .linux and
            has(known, "VK_EXT_external_memory_dma_buf") and
            has(known, "VK_KHR_external_memory_fd");
        const can_win32 = builtin.os.tag == .windows and
            has(known, "VK_KHR_external_memory_win32");
        const can_metal = builtin.os.tag == .macos and
            has(known, "VK_EXT_metal_objects");
        var extensions: [16][*c]const u8 = @splat("VK_KHR_swapchain");
        var extension_count: u32 = 1;
        const optional = [_][:0]const u8{
            "VK_KHR_incremental_present",
            "VK_KHR_portability_subset",
            maintenance1,
        };
        for (optional) |name| {
            if (!has(known, name)) continue;
            if (!swapchain_maintained and std.mem.eql(u8, name, maintenance1)) continue;
            extensions[extension_count] = name;
            extension_count += 1;
        }
        if (exportable) {
            for (exports) |name| {
                extensions[extension_count] = name;
                extension_count += 1;
            }
        } else if (can_dmabuf) {
            for ([_][:0]const u8{
                "VK_EXT_external_memory_dma_buf",
                "VK_KHR_external_memory_fd",
            }) |name| {
                extensions[extension_count] = name;
                extension_count += 1;
            }
            if (has(known, "VK_EXT_image_drm_format_modifier")) {
                extensions[extension_count] = "VK_EXT_image_drm_format_modifier";
                extension_count += 1;
            }
        }
        if (can_win32) {
            extensions[extension_count] = "VK_KHR_external_memory_win32";
            extension_count += 1;
        }
        if (can_metal) {
            extensions[extension_count] = "VK_EXT_metal_objects";
            extension_count += 1;
        }
        var offered: vk.VkPhysicalDeviceFeatures = undefined;
        i.vkGetPhysicalDeviceFeatures(physical, &offered);
        const features = vk.VkPhysicalDeviceFeatures{
            .textureCompressionBC = offered.textureCompressionBC,
        };
        const priority: f32 = 1;
        const queue_info = vk.VkDeviceQueueCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
            .queueFamilyIndex = family,
            .queueCount = 1,
            .pQueuePriorities = &priority,
        };
        var maintained = vk.VkPhysicalDeviceSwapchainMaintenance1FeaturesKHR{
            .sType = vk.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SWAPCHAIN_MAINTENANCE_1_FEATURES_KHR,
            .swapchainMaintenance1 = 1,
        };
        var modern = vk.VkPhysicalDeviceVulkan13Features{
            .sType = vk.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
            .pNext = if (swapchain_maintained) &maintained else null,
            .dynamicRendering = 1,
        };
        const device_info = vk.VkDeviceCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
            .pNext = &modern,
            .queueCreateInfoCount = 1,
            .pQueueCreateInfos = &queue_info,
            .enabledExtensionCount = extension_count,
            .ppEnabledExtensionNames = &extensions,
            .pEnabledFeatures = &features,
        };
        const capabilities_call = get(instance, "vkGetPhysicalDeviceSurfaceCapabilities2KHR");
        var handle: vk.VkDevice = null;
        try check(i.vkCreateDevice(physical, &device_info, null, &handle));
        const d = try load(DeviceCalls, i.vkGetDeviceProcAddr, handle);
        const export_calls = load(ExportCalls, i.vkGetDeviceProcAddr, handle) catch null;
        errdefer d.vkDestroyDevice(handle, null);

        self.* = .{
            .library = library,
            .instance = instance,
            .physical = physical,
            .handle = handle,
            .queue = null,
            .family = family,
            .memory = undefined,
            .present_regions = regions,
            .compressed = offered.textureCompressionBC != 0,
            .import_dmabuf = can_dmabuf,
            .import_win32 = can_win32,
            .import_metal = can_metal,
            .max_image_dim = properties.limits.maxImageDimension2D,
            .tick = properties.limits.timestampPeriod,
            .capabilities = if (swapchain_maintained) @ptrCast(capabilities_call) else null,
            .exporting = if (exportable) export_calls else null,
            .i = i,
            .s = s,
            .d = d,
        };
        d.vkGetDeviceQueue(handle, family, 0, &self.queue);
        i.vkGetPhysicalDeviceMemoryProperties(physical, &self.memory);
    }

    pub fn allocate(
        self: *const Device,
        needs: Needs,
        choices: []const Flags,
        next: ?*const anyopaque,
    ) !vk.VkDeviceMemory {
        const kinds = self.memory.memoryTypes[0..self.memory.memoryTypeCount];
        const index: u32 = found: for (choices) |flags| {
            for (kinds, 0..) |kind, at| {
                const allowed = (needs.memoryTypeBits >> @intCast(at)) & 1 != 0;
                if (allowed and kind.propertyFlags & flags == flags) break :found @intCast(at);
            }
        } else return error.NoVulkanMemoryType;
        const info = vk.VkMemoryAllocateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
            .pNext = next,
            .allocationSize = needs.size,
            .memoryTypeIndex = index,
        };
        var memory: vk.VkDeviceMemory = null;
        try check(self.d.vkAllocateMemory(self.handle, &info, null, &memory));
        return memory;
    }
};

pub fn check(result: vk.VkResult) !void {
    if (result != vk.VK_SUCCESS) return error.VulkanFailed;
}

fn has(available: []const vk.VkExtensionProperties, name: []const u8) bool {
    for (available) |*extension| {
        if (std.mem.eql(u8, std.mem.sliceTo(&extension.extensionName, 0), name)) return true;
    }
    return false;
}

fn drawFamily(
    i: *const InstanceCalls,
    s: *const system.Calls,
    physical: vk.VkPhysicalDevice,
    display: *system.Connection,
) ?u32 {
    var families: [16]vk.VkQueueFamilyProperties = undefined;
    var count: u32 = families.len;
    i.vkGetPhysicalDeviceQueueFamilyProperties(physical, &count, &families);
    for (families[0..count], 0..) |family, index| {
        if (family.queueFlags & vk.VK_QUEUE_GRAPHICS_BIT == 0) continue;
        if (!system.presents(s, physical, @intCast(index), display)) continue;
        return @intCast(index);
    }
    return null;
}
