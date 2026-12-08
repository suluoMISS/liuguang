// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const gpu = @import("device.zig");
const features = @import("../features.zig");
const glass_mod = @import("../glass.zig");
const Device = gpu.Device;
const check = gpu.check;
const allocator = std.heap.c_allocator;

pub const stores = 5;
pub const arrays = 64;
pub const stages = vk.VK_SHADER_STAGE_VERTEX_BIT | vk.VK_SHADER_STAGE_FRAGMENT_BIT;

const set_limit = 256;
/// A lean pool serves every seated canvas of a shared atlas (8 seats). Each
/// canvas holds its live main set and can have one retired set in each of
/// its 2 slots until the fence of that slot signals, so 3 sets per seat.
const main_sets = 8 * 3;
const storage = vk.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
const sampled = vk.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
const fragment = vk.VK_SHADER_STAGE_FRAGMENT_BIT;
const Binding = vk.VkDescriptorSetLayoutBinding;
const SetLayout = vk.VkDescriptorSetLayout;

pub const Push = extern struct {
    view: [2]f32,
    origin: [2]f32,
    scale: f32,
    now: f32,
    bases: [4]u32,
};

pub const Filter = extern struct {
    destination: [4]f32,
    edge_width: [4]f32,
    edge_box: [4]f32,
    layer_box: [4]f32,
    filter_value: [4]f32,
    blur: [4]f32 = @splat(0),
};

pub const Pipelines = struct {
    device: *Device,
    main_layout: vk.VkDescriptorSetLayout = null,
    texture_layout: vk.VkDescriptorSetLayout = null,
    glass_set_layout: vk.VkDescriptorSetLayout = null,
    program_layout: vk.VkPipelineLayout = null,
    filter_layout: vk.VkPipelineLayout = null,
    glass_layout: vk.VkPipelineLayout = null,
    program_pipeline: vk.VkPipeline = null,
    filter_pipeline: vk.VkPipeline = null,
    glass_pipeline: vk.VkPipeline = null,
    sampler: vk.VkSampler = null,
    pool: vk.VkDescriptorPool = null,

    pub fn create(device: *Device, lean: bool) !*Pipelines {
        const self = try allocator.create(Pipelines);
        self.* = .{ .device = device };
        errdefer self.destroy();
        const d = &device.d;
        var bindings: [stores + 1]Binding = undefined;
        for (bindings[0..stores], 0..) |*binding, index| {
            binding.* = .{
                .binding = @intCast(index),
                .descriptorType = storage,
                .descriptorCount = 1,
                .stageFlags = stages,
            };
        }
        bindings[stores] = .{
            .binding = stores,
            .descriptorType = sampled,
            .descriptorCount = arrays,
            .stageFlags = fragment,
        };
        self.main_layout = try self.layout(&bindings);
        const texture = Binding{
            .binding = 0, .descriptorType = sampled, .descriptorCount = 1, .stageFlags = fragment,
        };
        self.texture_layout = try self.layout((&texture)[0..1]);
        if (comptime features.needs_glass_pipeline) {
            const glass_bindings = [_]Binding{
                .{
                    .binding = 0, .descriptorType = sampled,
                    .descriptorCount = 1, .stageFlags = fragment,
                },
                .{
                    .binding = 1, .descriptorType = sampled,
                    .descriptorCount = 1, .stageFlags = fragment,
                },
                .{
                    .binding = 2, .descriptorType = storage,
                    .descriptorCount = 1, .stageFlags = fragment,
                },
            };
            self.glass_set_layout = try self.layout(&glass_bindings);
            self.glass_layout = try self.pipelineLayout(
                self.glass_set_layout,
                @sizeOf(glass_mod.Push),
            );
        }
        self.program_layout = try self.pipelineLayout(self.main_layout, @sizeOf(Push));
        self.filter_layout = try self.pipelineLayout(self.texture_layout, @sizeOf(Filter));
        const sets: u32 = if (lean) main_sets else set_limit;
        const extra_glass: u32 = if (comptime features.needs_glass_pipeline) 64 else 0;
        const sizes = [_]vk.VkDescriptorPoolSize{
            .{ .type = storage, .descriptorCount = stores * sets + extra_glass },
            .{ .type = sampled, .descriptorCount = arrays * sets + set_limit + extra_glass * 2 },
        };
        const base_sets: u32 = if (lean) main_sets + set_limit else set_limit;
        const pool_info = vk.VkDescriptorPoolCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
            .flags = vk.VK_DESCRIPTOR_POOL_CREATE_FREE_DESCRIPTOR_SET_BIT,
            .maxSets = base_sets + extra_glass,
            .poolSizeCount = sizes.len,
            .pPoolSizes = &sizes,
        };
        try check(d.vkCreateDescriptorPool(device.handle, &pool_info, null, &self.pool));
        const linear = vk.VK_FILTER_LINEAR;
        const clamp = vk.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
        const sampler_info = vk.VkSamplerCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
            .magFilter = linear,
            .minFilter = linear,
            .mipmapMode = vk.VK_SAMPLER_MIPMAP_MODE_LINEAR,
            .addressModeU = clamp,
            .addressModeV = clamp,
            .addressModeW = clamp,
            .maxLod = 1000,
        };
        try check(d.vkCreateSampler(device.handle, &sampler_info, null, &self.sampler));
        return self;
    }

    pub fn destroy(self: *Pipelines) void {
        const device = self.device;
        const d = &device.d;
        const h = device.handle;
        if (self.program_pipeline != null) d.vkDestroyPipeline(h, self.program_pipeline, null);
        if (self.filter_pipeline != null) d.vkDestroyPipeline(h, self.filter_pipeline, null);
        if (self.glass_pipeline != null) d.vkDestroyPipeline(h, self.glass_pipeline, null);
        if (self.sampler != null) d.vkDestroySampler(h, self.sampler, null);
        if (self.pool != null) d.vkDestroyDescriptorPool(h, self.pool, null);
        if (self.glass_layout != null) d.vkDestroyPipelineLayout(h, self.glass_layout, null);
        if (self.filter_layout != null) d.vkDestroyPipelineLayout(h, self.filter_layout, null);
        if (self.program_layout != null) d.vkDestroyPipelineLayout(h, self.program_layout, null);
        const set_layouts = [_]vk.VkDescriptorSetLayout{
            self.glass_set_layout, self.texture_layout, self.main_layout,
        };
        for (set_layouts) |set| {
            if (set != null) d.vkDestroyDescriptorSetLayout(h, set, null);
        }
        allocator.destroy(self);
    }

    fn layout(self: *Pipelines, bindings: []const Binding) !vk.VkDescriptorSetLayout {
        const info = vk.VkDescriptorSetLayoutCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
            .bindingCount = @intCast(bindings.len),
            .pBindings = bindings.ptr,
        };
        var result: vk.VkDescriptorSetLayout = null;
        const d = &self.device.d;
        try check(d.vkCreateDescriptorSetLayout(self.device.handle, &info, null, &result));
        return result;
    }

    fn pipelineLayout(self: *Pipelines, set: SetLayout, size: u32) !vk.VkPipelineLayout {
        const range = vk.VkPushConstantRange{ .stageFlags = stages, .offset = 0, .size = size };
        const info = vk.VkPipelineLayoutCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
            .setLayoutCount = 1,
            .pSetLayouts = &set,
            .pushConstantRangeCount = 1,
            .pPushConstantRanges = &range,
        };
        var result: vk.VkPipelineLayout = null;
        try check(self.device.d.vkCreatePipelineLayout(self.device.handle, &info, null, &result));
        return result;
    }

    fn module(self: *Pipelines, comptime name: []const u8) !vk.VkShaderModule {
        const code align(4) = @embedFile("../shaders/" ++ name).*;
        const info = vk.VkShaderModuleCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
            .codeSize = code.len,
            .pCode = @ptrCast(&code),
        };
        var result: vk.VkShaderModule = null;
        try check(self.device.d.vkCreateShaderModule(self.device.handle, &info, null, &result));
        return result;
    }

    pub fn program(self: *Pipelines) !vk.VkPipeline {
        if (self.program_pipeline == null) {
            const list = vk.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;
            self.program_pipeline = try self.build("zui", self.program_layout, list);
        }
        return self.program_pipeline;
    }

    pub fn filter(self: *Pipelines) !vk.VkPipeline {
        if (self.filter_pipeline == null) {
            const strip = vk.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP;
            self.filter_pipeline = try self.build("filter", self.filter_layout, strip);
        }
        return self.filter_pipeline;
    }

    pub fn glass(self: *Pipelines) !vk.VkPipeline {
        if (comptime !features.needs_glass_pipeline) return error.VulkanFailed;
        if (self.glass_pipeline == null) {
            const strip = vk.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP;
            self.glass_pipeline = try self.buildPair("filter", "glass", self.glass_layout, strip);
        }
        return self.glass_pipeline;
    }

    fn build(
        self: *Pipelines,
        comptime name: []const u8,
        pipeline_layout: vk.VkPipelineLayout,
        topology: vk.VkPrimitiveTopology,
    ) !vk.VkPipeline {
        return self.buildPair(name, name, pipeline_layout, topology);
    }

    fn buildPair(
        self: *Pipelines,
        comptime vert: []const u8,
        comptime frag: []const u8,
        pipeline_layout: vk.VkPipelineLayout,
        topology: vk.VkPrimitiveTopology,
    ) !vk.VkPipeline {
        const device = self.device;
        const d = &device.d;
        const vertex = try self.module(vert ++ ".vert.spv");
        defer d.vkDestroyShaderModule(device.handle, vertex, null);
        const shading = try self.module(frag ++ ".frag.spv");
        defer d.vkDestroyShaderModule(device.handle, shading, null);
        const stage_type = vk.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
        const shaders = [_]vk.VkPipelineShaderStageCreateInfo{
            .{
                .sType = stage_type,
                .stage = vk.VK_SHADER_STAGE_VERTEX_BIT,
                .module = vertex,
                .pName = "main",
            },
            .{ .sType = stage_type, .stage = fragment, .module = shading, .pName = "main" },
        };
        const input = vk.VkPipelineVertexInputStateCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
        };
        const assembly = vk.VkPipelineInputAssemblyStateCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
            .topology = topology,
        };
        const viewport = vk.VkPipelineViewportStateCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO,
            .viewportCount = 1,
            .scissorCount = 1,
        };
        const raster = vk.VkPipelineRasterizationStateCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
            .polygonMode = vk.VK_POLYGON_MODE_FILL,
            .cullMode = vk.VK_CULL_MODE_NONE,
            .frontFace = vk.VK_FRONT_FACE_COUNTER_CLOCKWISE,
            .lineWidth = 1,
        };
        const samples = vk.VkPipelineMultisampleStateCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
            .rasterizationSamples = vk.VK_SAMPLE_COUNT_1_BIT,
        };
        const attachment = vk.VkPipelineColorBlendAttachmentState{
            .blendEnable = 1,
            .srcColorBlendFactor = vk.VK_BLEND_FACTOR_ONE,
            .dstColorBlendFactor = vk.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
            .colorBlendOp = vk.VK_BLEND_OP_ADD,
            .srcAlphaBlendFactor = vk.VK_BLEND_FACTOR_ONE,
            .dstAlphaBlendFactor = vk.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
            .alphaBlendOp = vk.VK_BLEND_OP_ADD,
            .colorWriteMask = 0xf,
        };
        const blending = vk.VkPipelineColorBlendStateCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
            .attachmentCount = 1,
            .pAttachments = &attachment,
        };
        const states = [_]vk.VkDynamicState{
            vk.VK_DYNAMIC_STATE_VIEWPORT,
            vk.VK_DYNAMIC_STATE_SCISSOR,
        };
        const dynamic = vk.VkPipelineDynamicStateCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO,
            .dynamicStateCount = states.len,
            .pDynamicStates = &states,
        };
        const color_format = gpu.color_format;
        const rendering = vk.VkPipelineRenderingCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO,
            .colorAttachmentCount = 1,
            .pColorAttachmentFormats = &color_format,
        };
        const info = vk.VkGraphicsPipelineCreateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
            .pNext = &rendering,
            .stageCount = shaders.len,
            .pStages = &shaders,
            .pVertexInputState = &input,
            .pInputAssemblyState = &assembly,
            .pViewportState = &viewport,
            .pRasterizationState = &raster,
            .pMultisampleState = &samples,
            .pColorBlendState = &blending,
            .pDynamicState = &dynamic,
            .layout = pipeline_layout,
        };
        var result: vk.VkPipeline = null;
        try check(d.vkCreateGraphicsPipelines(device.handle, null, 1, &info, null, &result));
        return result;
    }

    fn allocate(self: *Pipelines, set_layout: vk.VkDescriptorSetLayout) !vk.VkDescriptorSet {
        const info = vk.VkDescriptorSetAllocateInfo{
            .sType = vk.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
            .descriptorPool = self.pool,
            .descriptorSetCount = 1,
            .pSetLayouts = &set_layout,
        };
        var set: vk.VkDescriptorSet = null;
        try check(self.device.d.vkAllocateDescriptorSets(self.device.handle, &info, &set));
        return set;
    }

    pub fn mainSet(
        self: *Pipelines,
        buffers: [stores]vk.VkBuffer,
        views: [arrays]vk.VkImageView,
    ) !vk.VkDescriptorSet {
        const set = try self.allocate(self.main_layout);
        var buffer_infos: [stores]vk.VkDescriptorBufferInfo = undefined;
        var writes: [stores + 1]vk.VkWriteDescriptorSet = undefined;
        for (&buffer_infos, writes[0..stores], buffers, 0..) |*info, *write, buffer, index| {
            info.* = .{ .buffer = buffer, .offset = 0, .range = vk.VK_WHOLE_SIZE };
            write.* = .{
                .sType = vk.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
                .dstSet = set,
                .dstBinding = @intCast(index),
                .descriptorCount = 1,
                .descriptorType = storage,
                .pBufferInfo = info,
            };
        }
        var image_infos: [arrays]vk.VkDescriptorImageInfo = undefined;
        for (&image_infos, views) |*info, view| info.* = self.imageInfo(view);
        writes[stores] = .{
            .sType = vk.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
            .dstSet = set,
            .dstBinding = stores,
            .descriptorCount = arrays,
            .descriptorType = sampled,
            .pImageInfo = &image_infos,
        };
        self.device.d.vkUpdateDescriptorSets(self.device.handle, writes.len, &writes, 0, null);
        return set;
    }

    pub fn textureSet(self: *Pipelines, view: vk.VkImageView) !vk.VkDescriptorSet {
        const set = try self.allocate(self.texture_layout);
        const info = self.imageInfo(view);
        const write = vk.VkWriteDescriptorSet{
            .sType = vk.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
            .dstSet = set,
            .dstBinding = 0,
            .descriptorCount = 1,
            .descriptorType = sampled,
            .pImageInfo = &info,
        };
        self.device.d.vkUpdateDescriptorSets(self.device.handle, 1, &write, 0, null);
        return set;
    }

    pub fn glassSet(
        self: *Pipelines,
        sharp_view: vk.VkImageView,
        blur_view: vk.VkImageView,
        params_buffer: vk.VkBuffer,
    ) !vk.VkDescriptorSet {
        const set = try self.allocate(self.glass_set_layout);
        const sharp = self.imageInfo(sharp_view);
        const blur = self.imageInfo(blur_view);
        const buf = vk.VkDescriptorBufferInfo{
            .buffer = params_buffer,
            .offset = 0,
            .range = vk.VK_WHOLE_SIZE,
        };
        const writes = [_]vk.VkWriteDescriptorSet{
            .{
                .sType = vk.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
                .dstSet = set,
                .dstBinding = 0,
                .descriptorCount = 1,
                .descriptorType = sampled,
                .pImageInfo = &sharp,
            },
            .{
                .sType = vk.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
                .dstSet = set,
                .dstBinding = 1,
                .descriptorCount = 1,
                .descriptorType = sampled,
                .pImageInfo = &blur,
            },
            .{
                .sType = vk.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
                .dstSet = set,
                .dstBinding = 2,
                .descriptorCount = 1,
                .descriptorType = storage,
                .pBufferInfo = &buf,
            },
        };
        self.device.d.vkUpdateDescriptorSets(self.device.handle, writes.len, &writes, 0, null);
        return set;
    }

    fn imageInfo(self: *const Pipelines, view: vk.VkImageView) vk.VkDescriptorImageInfo {
        return .{
            .sampler = self.sampler,
            .imageView = view,
            .imageLayout = vk.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
        };
    }

    pub fn free(self: *Pipelines, set: vk.VkDescriptorSet) void {
        _ = self.device.d.vkFreeDescriptorSets(self.device.handle, self.pool, 1, &set);
    }
};
