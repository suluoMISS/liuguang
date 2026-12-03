//! 运行期按需加载 `libvulkan.so.1` 的最小 Vulkan 1.3 + DRM/DMA-BUF FFI。
//!
//! 不链接静态 `libvulkan`：没有 Vulkan 运行时的机器上，探测函数安全返回空并
//! 回退到 VA-API 或软解路径，不影响服务启动。
use std::ffi::{c_char, c_void};

use crate::VaapiError;

pub type VkResult = i32;
pub type VkBool32 = u32;
pub type VkFlags = u32;
pub type VkFlags64 = u64;
pub type VkStructureType = u32;
pub type VkFormat = i32;
pub type VkDeviceSize = u64;

pub type VkInstance = *mut c_void;
pub type VkPhysicalDevice = *mut c_void;
pub type VkDevice = *mut c_void;
pub type VkQueue = *mut c_void;
pub type VkImage = *mut c_void;
pub type VkBuffer = *mut c_void;
pub type VkDeviceMemory = *mut c_void;
pub type VkCommandPool = *mut c_void;
pub type VkCommandBuffer = *mut c_void;
pub type VkFence = *mut c_void;
pub type VkSemaphore = *mut c_void;

pub const VK_SUCCESS: VkResult = 0;
pub const VK_TIMEOUT: VkResult = 2;
pub const VK_ERROR_DEVICE_LOST: VkResult = -4;
pub const VK_NULL_HANDLE: *mut c_void = std::ptr::null_mut();
pub const VK_QUEUE_FAMILY_IGNORED: u32 = u32::MAX;

pub const fn vk_make_api_version(variant: u32, major: u32, minor: u32, patch: u32) -> u32 {
    (variant << 29) | (major << 22) | (minor << 12) | patch
}

// ── StructureTypes ──────────────────────────────────────────────────────────
pub const VK_STRUCTURE_TYPE_APPLICATION_INFO: VkStructureType = 0;
pub const VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO: VkStructureType = 1;
pub const VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO: VkStructureType = 5;
pub const VK_STRUCTURE_TYPE_FENCE_CREATE_INFO: VkStructureType = 8;
pub const VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO: VkStructureType = 12;
pub const VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO: VkStructureType = 14;
pub const VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO: VkStructureType = 39;
pub const VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO: VkStructureType = 40;
pub const VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO: VkStructureType = 42;
pub const VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2: VkStructureType = 1_000_059_001;
pub const VK_STRUCTURE_TYPE_FORMAT_PROPERTIES_2: VkStructureType = 1_000_059_002;
pub const VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO: VkStructureType = 1_000_072_001;
pub const VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO: VkStructureType = 1_000_072_002;
pub const VK_STRUCTURE_TYPE_MEMORY_GET_FD_INFO_KHR: VkStructureType = 1_000_074_002;
pub const VK_STRUCTURE_TYPE_DEVICE_QUEUE_INFO_2: VkStructureType = 1_000_117_002;
pub const VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO: VkStructureType = 1_000_127_001;
pub const VK_STRUCTURE_TYPE_DRM_FORMAT_MODIFIER_PROPERTIES_LIST_EXT: VkStructureType =
    1_000_158_000;
pub const VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_LIST_CREATE_INFO_EXT: VkStructureType =
    1_000_158_003;
pub const VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_PROPERTIES_EXT: VkStructureType =
    1_000_158_005;
pub const VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRM_PROPERTIES_EXT: VkStructureType = 1_000_353_000;
pub const VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2: VkStructureType = 1_000_314_002;
pub const VK_STRUCTURE_TYPE_DEPENDENCY_INFO: VkStructureType = 1_000_314_003;
pub const VK_STRUCTURE_TYPE_SUBMIT_INFO_2: VkStructureType = 1_000_314_004;
pub const VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO: VkStructureType = 1_000_314_005;
pub const VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO: VkStructureType = 1_000_314_006;

// ── 格式与枚举 ──────────────────────────────────────────────────────────────
pub const VK_FORMAT_G8_B8R8_2PLANE_420_UNORM: VkFormat = 1_000_156_003;

pub const VK_IMAGE_TYPE_2D: u32 = 1;
pub const VK_SAMPLE_COUNT_1_BIT: u32 = 1;
pub const VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT: u32 = 1_000_158_000;
pub const VK_SHARING_MODE_EXCLUSIVE: u32 = 0;

pub const VK_IMAGE_USAGE_TRANSFER_SRC_BIT: u32 = 0x0000_0001;
pub const VK_IMAGE_USAGE_TRANSFER_DST_BIT: u32 = 0x0000_0002;
pub const VK_IMAGE_USAGE_SAMPLED_BIT: u32 = 0x0000_0004;
pub const VK_BUFFER_USAGE_TRANSFER_DST_BIT: u32 = 0x0000_0002;

pub const VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT: u32 = 0x0000_0001;
pub const VK_FORMAT_FEATURE_TRANSFER_SRC_BIT: u32 = 0x0000_4000;
pub const VK_FORMAT_FEATURE_TRANSFER_DST_BIT: u32 = 0x0000_8000;

pub const VK_IMAGE_LAYOUT_UNDEFINED: u32 = 0;
pub const VK_IMAGE_LAYOUT_GENERAL: u32 = 1;
pub const VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL: u32 = 6;
pub const VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL: u32 = 7;

pub const VK_IMAGE_ASPECT_COLOR_BIT: u32 = 0x0000_0001;
pub const VK_IMAGE_ASPECT_PLANE_0_BIT: u32 = 0x0000_0010;
pub const VK_IMAGE_ASPECT_PLANE_1_BIT: u32 = 0x0000_0020;
pub const VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT: u32 = 0x0000_0080;
pub const VK_IMAGE_ASPECT_MEMORY_PLANE_1_BIT_EXT: u32 = 0x0000_0100;

pub const VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT: u32 = 0x0000_0200;

pub const VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT: u32 = 0x0000_0001;
pub const VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT: u32 = 0x0000_0002;
pub const VK_MEMORY_PROPERTY_HOST_COHERENT_BIT: u32 = 0x0000_0004;
pub const VK_MEMORY_PROPERTY_HOST_CACHED_BIT: u32 = 0x0000_0008;

pub const VK_QUEUE_GRAPHICS_BIT: u32 = 0x0000_0001;
pub const VK_QUEUE_COMPUTE_BIT: u32 = 0x0000_0002;
pub const VK_QUEUE_TRANSFER_BIT: u32 = 0x0000_0004;

pub const VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT: u32 = 0x0000_0002;
pub const VK_COMMAND_BUFFER_LEVEL_PRIMARY: u32 = 0;
pub const VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT: u32 = 0x0000_0001;

pub const VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT: VkFlags64 = 0x0001_0000;
pub const VK_PIPELINE_STAGE_2_COPY_BIT: VkFlags64 = 0x0000_0001_0000_0000;
pub const VK_ACCESS_2_NONE: VkFlags64 = 0;
pub const VK_ACCESS_2_TRANSFER_READ_BIT: VkFlags64 = 0x0800;
pub const VK_ACCESS_2_TRANSFER_WRITE_BIT: VkFlags64 = 0x1000;
pub const VK_ACCESS_2_MEMORY_READ_BIT: VkFlags64 = 0x2000;

// ── 结构体定义 ──────────────────────────────────────────────────────────────
#[repr(C)]
pub struct VkApplicationInfo {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub p_application_name: *const c_char,
    pub application_version: u32,
    pub p_engine_name: *const c_char,
    pub engine_version: u32,
    pub api_version: u32,
}

#[repr(C)]
pub struct VkInstanceCreateInfo {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub flags: VkFlags,
    pub p_application_info: *const VkApplicationInfo,
    pub enabled_layer_count: u32,
    pub pp_enabled_layer_names: *const *const c_char,
    pub enabled_extension_count: u32,
    pub pp_enabled_extension_names: *const *const c_char,
}

#[repr(C)]
pub struct VkPhysicalDeviceProperties {
    pub api_version: u32,
    pub driver_version: u32,
    pub vendor_id: u32,
    pub device_id: u32,
    pub device_type: u32,
    pub device_name: [c_char; 256],
    pub pipeline_cache_uuid: [u8; 16],
    pub _limits_and_sparse_pad: [u8; 1024],
}

#[repr(C)]
pub struct VkPhysicalDeviceProperties2 {
    pub s_type: VkStructureType,
    pub p_next: *mut c_void,
    pub properties: VkPhysicalDeviceProperties,
}

#[repr(C)]
pub struct VkPhysicalDeviceDrmPropertiesEXT {
    pub s_type: VkStructureType,
    pub p_next: *mut c_void,
    pub has_primary: VkBool32,
    pub has_render: VkBool32,
    pub primary_major: i64,
    pub primary_minor: i64,
    pub render_major: i64,
    pub render_minor: i64,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VkExtensionProperties {
    pub extension_name: [c_char; 256],
    pub spec_version: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct VkFormatProperties {
    pub linear_tiling_features: VkFlags,
    pub optimal_tiling_features: VkFlags,
    pub buffer_features: VkFlags,
}

#[repr(C)]
pub struct VkFormatProperties2 {
    pub s_type: VkStructureType,
    pub p_next: *mut c_void,
    pub format_properties: VkFormatProperties,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct VkDrmFormatModifierPropertiesEXT {
    pub drm_format_modifier: u64,
    pub drm_format_modifier_plane_count: u32,
    pub drm_format_modifier_tiling_features: VkFlags,
}

#[repr(C)]
pub struct VkDrmFormatModifierPropertiesListEXT {
    pub s_type: VkStructureType,
    pub p_next: *mut c_void,
    pub drm_format_modifier_count: u32,
    pub p_drm_format_modifier_properties: *mut VkDrmFormatModifierPropertiesEXT,
}

#[repr(C)]
pub struct VkDeviceQueueInfo2 {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub flags: VkFlags,
    pub queue_family_index: u32,
    pub queue_index: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct VkMemoryType {
    pub property_flags: VkFlags,
    pub heap_index: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct VkMemoryHeap {
    pub size: VkDeviceSize,
    pub flags: VkFlags,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct VkPhysicalDeviceMemoryProperties {
    pub memory_type_count: u32,
    pub memory_types: [VkMemoryType; 32],
    pub memory_heap_count: u32,
    pub memory_heaps: [VkMemoryHeap; 16],
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct VkExtent3D {
    pub width: u32,
    pub height: u32,
    pub depth: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct VkOffset3D {
    pub x: i32,
    pub y: i32,
    pub z: i32,
}

#[repr(C)]
pub struct VkExternalMemoryImageCreateInfo {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub handle_types: VkFlags,
}

#[repr(C)]
pub struct VkImageDrmFormatModifierListCreateInfoEXT {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub drm_format_modifier_count: u32,
    pub p_drm_format_modifiers: *const u64,
}

#[repr(C)]
pub struct VkImageCreateInfo {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub flags: VkFlags,
    pub image_type: u32,
    pub format: VkFormat,
    pub extent: VkExtent3D,
    pub mip_levels: u32,
    pub array_layers: u32,
    pub samples: u32,
    pub tiling: u32,
    pub usage: VkFlags,
    pub sharing_mode: u32,
    pub queue_family_index_count: u32,
    pub p_queue_family_indices: *const u32,
    pub initial_layout: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct VkMemoryRequirements {
    pub size: VkDeviceSize,
    pub alignment: VkDeviceSize,
    pub memory_type_bits: u32,
}

#[repr(C)]
pub struct VkExportMemoryAllocateInfo {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub handle_types: VkFlags,
}

#[repr(C)]
pub struct VkMemoryDedicatedAllocateInfo {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub image: VkImage,
    pub buffer: VkBuffer,
}

#[repr(C)]
pub struct VkMemoryAllocateInfo {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub allocation_size: VkDeviceSize,
    pub memory_type_index: u32,
}

#[repr(C)]
pub struct VkMemoryGetFdInfoKHR {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub memory: VkDeviceMemory,
    pub handle_type: u32,
}

#[repr(C)]
pub struct VkImageDrmFormatModifierPropertiesEXT {
    pub s_type: VkStructureType,
    pub p_next: *mut c_void,
    pub drm_format_modifier: u64,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VkImageSubresource {
    pub aspect_mask: VkFlags,
    pub mip_level: u32,
    pub array_layer: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct VkSubresourceLayout {
    pub offset: VkDeviceSize,
    pub size: VkDeviceSize,
    pub row_pitch: VkDeviceSize,
    pub array_pitch: VkDeviceSize,
    pub depth_pitch: VkDeviceSize,
}

#[repr(C)]
pub struct VkBufferCreateInfo {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub flags: VkFlags,
    pub size: VkDeviceSize,
    pub usage: VkFlags,
    pub sharing_mode: u32,
    pub queue_family_index_count: u32,
    pub p_queue_family_indices: *const u32,
}

#[repr(C)]
pub struct VkCommandPoolCreateInfo {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub flags: VkFlags,
    pub queue_family_index: u32,
}

#[repr(C)]
pub struct VkCommandBufferAllocateInfo {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub command_pool: VkCommandPool,
    pub level: u32,
    pub command_buffer_count: u32,
}

#[repr(C)]
pub struct VkCommandBufferBeginInfo {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub flags: VkFlags,
    pub p_inheritance_info: *const c_void,
}

#[repr(C)]
pub struct VkFenceCreateInfo {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub flags: VkFlags,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VkImageSubresourceLayers {
    pub aspect_mask: VkFlags,
    pub mip_level: u32,
    pub base_array_layer: u32,
    pub layer_count: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VkImageSubresourceRange {
    pub aspect_mask: VkFlags,
    pub base_mip_level: u32,
    pub level_count: u32,
    pub base_array_layer: u32,
    pub layer_count: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VkImageCopy {
    pub src_subresource: VkImageSubresourceLayers,
    pub src_offset: VkOffset3D,
    pub dst_subresource: VkImageSubresourceLayers,
    pub dst_offset: VkOffset3D,
    pub extent: VkExtent3D,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VkBufferImageCopy {
    pub buffer_offset: VkDeviceSize,
    pub buffer_row_length: u32,
    pub buffer_image_height: u32,
    pub image_subresource: VkImageSubresourceLayers,
    pub image_offset: VkOffset3D,
    pub image_extent: VkExtent3D,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VkImageMemoryBarrier2 {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub src_stage_mask: VkFlags64,
    pub src_access_mask: VkFlags64,
    pub dst_stage_mask: VkFlags64,
    pub dst_access_mask: VkFlags64,
    pub old_layout: u32,
    pub new_layout: u32,
    pub src_queue_family_index: u32,
    pub dst_queue_family_index: u32,
    pub image: VkImage,
    pub subresource_range: VkImageSubresourceRange,
}

#[repr(C)]
pub struct VkDependencyInfo {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub dependency_flags: VkFlags,
    pub memory_barrier_count: u32,
    pub p_memory_barriers: *const c_void,
    pub buffer_memory_barrier_count: u32,
    pub p_buffer_memory_barriers: *const c_void,
    pub image_memory_barrier_count: u32,
    pub p_image_memory_barriers: *const VkImageMemoryBarrier2,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VkSemaphoreSubmitInfo {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub semaphore: VkSemaphore,
    pub value: u64,
    pub stage_mask: VkFlags64,
    pub device_index: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VkCommandBufferSubmitInfo {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub command_buffer: VkCommandBuffer,
    pub device_mask: u32,
}

#[repr(C)]
pub struct VkSubmitInfo2 {
    pub s_type: VkStructureType,
    pub p_next: *const c_void,
    pub flags: VkFlags,
    pub wait_semaphore_info_count: u32,
    pub p_wait_semaphore_infos: *const VkSemaphoreSubmitInfo,
    pub command_buffer_info_count: u32,
    pub p_command_buffer_infos: *const VkCommandBufferSubmitInfo,
    pub signal_semaphore_info_count: u32,
    pub p_signal_semaphore_infos: *const VkSemaphoreSubmitInfo,
}

// ── 函数指针表 ──────────────────────────────────────────────────────────────
pub type PfnGetInstanceProcAddr =
    unsafe extern "C" fn(instance: VkInstance, p_name: *const c_char) -> *const c_void;
pub type PfnGetDeviceProcAddr =
    unsafe extern "C" fn(device: VkDevice, p_name: *const c_char) -> *const c_void;

pub type PfnCreateInstance = unsafe extern "C" fn(
    p_create_info: *const VkInstanceCreateInfo,
    p_allocator: *const c_void,
    p_instance: *mut VkInstance,
) -> VkResult;
pub type PfnDestroyInstance =
    unsafe extern "C" fn(instance: VkInstance, p_allocator: *const c_void);
pub type PfnEnumeratePhysicalDevices = unsafe extern "C" fn(
    instance: VkInstance,
    p_count: *mut u32,
    p_devices: *mut VkPhysicalDevice,
) -> VkResult;
pub type PfnEnumerateDeviceExtensionProperties = unsafe extern "C" fn(
    phys_dev: VkPhysicalDevice,
    p_layer_name: *const c_char,
    p_count: *mut u32,
    p_props: *mut VkExtensionProperties,
) -> VkResult;
pub type PfnGetPhysicalDeviceProperties2 =
    unsafe extern "C" fn(phys_dev: VkPhysicalDevice, p_props: *mut VkPhysicalDeviceProperties2);
pub type PfnGetPhysicalDeviceFormatProperties2 = unsafe extern "C" fn(
    phys_dev: VkPhysicalDevice,
    format: VkFormat,
    p_props: *mut VkFormatProperties2,
);
pub type PfnGetPhysicalDeviceMemoryProperties = unsafe extern "C" fn(
    phys_dev: VkPhysicalDevice,
    p_props: *mut VkPhysicalDeviceMemoryProperties,
);

pub type PfnGetDeviceQueue2 = unsafe extern "C" fn(
    device: VkDevice,
    p_queue_info: *const VkDeviceQueueInfo2,
    p_queue: *mut VkQueue,
);
pub type PfnCreateImage = unsafe extern "C" fn(
    device: VkDevice,
    p_create_info: *const VkImageCreateInfo,
    p_allocator: *const c_void,
    p_image: *mut VkImage,
) -> VkResult;
pub type PfnDestroyImage =
    unsafe extern "C" fn(device: VkDevice, image: VkImage, p_allocator: *const c_void);
pub type PfnGetImageMemoryRequirements =
    unsafe extern "C" fn(device: VkDevice, image: VkImage, p_reqs: *mut VkMemoryRequirements);
pub type PfnAllocateMemory = unsafe extern "C" fn(
    device: VkDevice,
    p_alloc_info: *const VkMemoryAllocateInfo,
    p_allocator: *const c_void,
    p_memory: *mut VkDeviceMemory,
) -> VkResult;
pub type PfnFreeMemory =
    unsafe extern "C" fn(device: VkDevice, memory: VkDeviceMemory, p_allocator: *const c_void);
pub type PfnBindImageMemory = unsafe extern "C" fn(
    device: VkDevice,
    image: VkImage,
    memory: VkDeviceMemory,
    memory_offset: VkDeviceSize,
) -> VkResult;
pub type PfnGetMemoryFdKhr = unsafe extern "C" fn(
    device: VkDevice,
    p_info: *const VkMemoryGetFdInfoKHR,
    p_fd: *mut i32,
) -> VkResult;
pub type PfnGetImageDrmFormatModifierPropertiesExt = unsafe extern "C" fn(
    device: VkDevice,
    image: VkImage,
    p_props: *mut VkImageDrmFormatModifierPropertiesEXT,
) -> VkResult;
pub type PfnGetImageSubresourceLayout = unsafe extern "C" fn(
    device: VkDevice,
    image: VkImage,
    p_subresource: *const VkImageSubresource,
    p_layout: *mut VkSubresourceLayout,
);
pub type PfnCreateCommandPool = unsafe extern "C" fn(
    device: VkDevice,
    p_create_info: *const VkCommandPoolCreateInfo,
    p_allocator: *const c_void,
    p_pool: *mut VkCommandPool,
) -> VkResult;
pub type PfnDestroyCommandPool =
    unsafe extern "C" fn(device: VkDevice, pool: VkCommandPool, p_allocator: *const c_void);
pub type PfnAllocateCommandBuffers = unsafe extern "C" fn(
    device: VkDevice,
    p_alloc_info: *const VkCommandBufferAllocateInfo,
    p_cmd: *mut VkCommandBuffer,
) -> VkResult;
pub type PfnResetCommandPool =
    unsafe extern "C" fn(device: VkDevice, pool: VkCommandPool, flags: VkFlags) -> VkResult;
pub type PfnBeginCommandBuffer = unsafe extern "C" fn(
    cmd: VkCommandBuffer,
    p_begin_info: *const VkCommandBufferBeginInfo,
) -> VkResult;
pub type PfnEndCommandBuffer = unsafe extern "C" fn(cmd: VkCommandBuffer) -> VkResult;
pub type PfnCmdPipelineBarrier2 =
    unsafe extern "C" fn(cmd: VkCommandBuffer, p_dependency: *const VkDependencyInfo);
pub type PfnCmdCopyImage = unsafe extern "C" fn(
    cmd: VkCommandBuffer,
    src_image: VkImage,
    src_layout: u32,
    dst_image: VkImage,
    dst_layout: u32,
    region_count: u32,
    p_regions: *const VkImageCopy,
);
pub type PfnCmdCopyImageToBuffer = unsafe extern "C" fn(
    cmd: VkCommandBuffer,
    src_image: VkImage,
    src_layout: u32,
    dst_buffer: VkBuffer,
    region_count: u32,
    p_regions: *const VkBufferImageCopy,
);
pub type PfnQueueSubmit2 = unsafe extern "C" fn(
    queue: VkQueue,
    submit_count: u32,
    p_submits: *const VkSubmitInfo2,
    fence: VkFence,
) -> VkResult;
pub type PfnCreateFence = unsafe extern "C" fn(
    device: VkDevice,
    p_create_info: *const VkFenceCreateInfo,
    p_allocator: *const c_void,
    p_fence: *mut VkFence,
) -> VkResult;
pub type PfnDestroyFence =
    unsafe extern "C" fn(device: VkDevice, fence: VkFence, p_allocator: *const c_void);
pub type PfnResetFences =
    unsafe extern "C" fn(device: VkDevice, fence_count: u32, p_fences: *const VkFence) -> VkResult;
pub type PfnWaitForFences = unsafe extern "C" fn(
    device: VkDevice,
    fence_count: u32,
    p_fences: *const VkFence,
    wait_all: VkBool32,
    timeout: u64,
) -> VkResult;
pub type PfnCreateBuffer = unsafe extern "C" fn(
    device: VkDevice,
    p_create_info: *const VkBufferCreateInfo,
    p_allocator: *const c_void,
    p_buffer: *mut VkBuffer,
) -> VkResult;
pub type PfnDestroyBuffer =
    unsafe extern "C" fn(device: VkDevice, buffer: VkBuffer, p_allocator: *const c_void);
pub type PfnGetBufferMemoryRequirements =
    unsafe extern "C" fn(device: VkDevice, buffer: VkBuffer, p_reqs: *mut VkMemoryRequirements);
pub type PfnBindBufferMemory = unsafe extern "C" fn(
    device: VkDevice,
    buffer: VkBuffer,
    memory: VkDeviceMemory,
    memory_offset: VkDeviceSize,
) -> VkResult;
pub type PfnMapMemory = unsafe extern "C" fn(
    device: VkDevice,
    memory: VkDeviceMemory,
    offset: VkDeviceSize,
    size: VkDeviceSize,
    flags: VkFlags,
    pp_data: *mut *mut c_void,
) -> VkResult;
pub type PfnUnmapMemory = unsafe extern "C" fn(device: VkDevice, memory: VkDeviceMemory);

struct DlHandle(*mut c_void);

impl Drop for DlHandle {
    fn drop(&mut self) {
        if !self.0.is_null() {
            // SAFETY: `self.0` 由 `dlopen` 返回且仅在这里关闭一次。
            unsafe { libc::dlclose(self.0) };
        }
    }
}

/// 打开的 Vulkan 共享库与全局入口（用于创建探测实例，之后再按 `VkInstance` 解析实例级函数）。
pub struct VkLoader {
    _lib: DlHandle,
    pub get_instance_proc_addr: PfnGetInstanceProcAddr,
    pub create_instance: PfnCreateInstance,
}

/// 绑定在具体 `VkInstance` 上的实例级探测函数（必须在 `vkCreateInstance` 之后解析）。
pub struct VkInstanceDispatch {
    pub destroy_instance: PfnDestroyInstance,
    pub enumerate_physical_devices: PfnEnumeratePhysicalDevices,
    pub enumerate_device_extension_properties: PfnEnumerateDeviceExtensionProperties,
    pub get_physical_device_properties2: PfnGetPhysicalDeviceProperties2,
    pub get_physical_device_format_properties2: PfnGetPhysicalDeviceFormatProperties2,
}

macro_rules! load_vk_sym {
    ($fn_lookup:expr, $name:literal, $ty:ty) => {{
        let ptr = ($fn_lookup)($name.as_ptr().cast::<c_char>());
        if ptr.is_null() {
            return Err(VaapiError::Unsupported(format!(
                "Vulkan 缺少必要入口: {}",
                String::from_utf8_lossy($name)
            )));
        }
        // SAFETY: 符号签名与 Vulkan 1.3 C ABI 严格一致。
        std::mem::transmute::<*const c_void, $ty>(ptr)
    }};
}

impl VkLoader {
    pub fn load() -> Result<Self, VaapiError> {
        // SAFETY: 仅按标准库名只读打开 Vulkan loader 共享库。
        let handle = unsafe {
            libc::dlopen(
                c"libvulkan.so.1".as_ptr(),
                libc::RTLD_NOW | libc::RTLD_LOCAL,
            )
        };
        if handle.is_null() {
            return Err(VaapiError::Unsupported(
                "加载 libvulkan.so.1 失败（未安装 Vulkan 运行时）".to_string(),
            ));
        }
        let lib = DlHandle(handle);
        // SAFETY: `vkGetInstanceProcAddr` 是 Vulkan loader 的标准入口。
        let sym = unsafe { libc::dlsym(lib.0, c"vkGetInstanceProcAddr".as_ptr()) };
        if sym.is_null() {
            return Err(VaapiError::Unsupported(
                "libvulkan.so.1 缺少 vkGetInstanceProcAddr".to_string(),
            ));
        }
        // SAFETY: `sym` 非空，签名符合 `vkGetInstanceProcAddr`。
        let get_instance_proc_addr: PfnGetInstanceProcAddr =
            unsafe { std::mem::transmute::<*mut c_void, PfnGetInstanceProcAddr>(sym) };
        let lookup_global =
            |name: *const c_char| unsafe { get_instance_proc_addr(VK_NULL_HANDLE, name) };
        // SAFETY: 各符号经空指针校验后再转为函数指针；全局入口只取 `vkCreateInstance`。
        unsafe {
            let create_instance =
                load_vk_sym!(lookup_global, b"vkCreateInstance\0", PfnCreateInstance);
            Ok(Self {
                _lib: lib,
                get_instance_proc_addr,
                create_instance,
            })
        }
    }
}

impl VkInstanceDispatch {
    /// 从已创建的 `VkInstance` 解析实例级函数。
    ///
    /// # Safety
    ///
    /// `get_inst_proc` 与 `inst` 必须指向有效且尚未销毁的 `VkInstance`。
    pub unsafe fn load(
        get_inst_proc: PfnGetInstanceProcAddr,
        inst: VkInstance,
    ) -> Result<Self, VaapiError> {
        let lookup_inst = |name: *const c_char| unsafe { get_inst_proc(inst, name) };
        // SAFETY: 各实例级符号经非空校验后转型，绑定于有效的 `inst`。
        unsafe {
            Ok(Self {
                destroy_instance: load_vk_sym!(
                    lookup_inst,
                    b"vkDestroyInstance\0",
                    PfnDestroyInstance
                ),
                enumerate_physical_devices: load_vk_sym!(
                    lookup_inst,
                    b"vkEnumeratePhysicalDevices\0",
                    PfnEnumeratePhysicalDevices
                ),
                enumerate_device_extension_properties: load_vk_sym!(
                    lookup_inst,
                    b"vkEnumerateDeviceExtensionProperties\0",
                    PfnEnumerateDeviceExtensionProperties
                ),
                get_physical_device_properties2: load_vk_sym!(
                    lookup_inst,
                    b"vkGetPhysicalDeviceProperties2\0",
                    PfnGetPhysicalDeviceProperties2
                ),
                get_physical_device_format_properties2: load_vk_sym!(
                    lookup_inst,
                    b"vkGetPhysicalDeviceFormatProperties2\0",
                    PfnGetPhysicalDeviceFormatProperties2
                ),
            })
        }
    }
}

/// 绑定在 FFmpeg `AVVulkanDeviceContext` 上的实例与设备级函数指针表。
pub struct VkDeviceDispatch {
    pub get_physical_device_format_properties2: PfnGetPhysicalDeviceFormatProperties2,
    pub get_physical_device_memory_properties: PfnGetPhysicalDeviceMemoryProperties,
    pub get_device_queue2: PfnGetDeviceQueue2,
    pub create_image: PfnCreateImage,
    pub destroy_image: PfnDestroyImage,
    pub get_image_memory_requirements: PfnGetImageMemoryRequirements,
    pub allocate_memory: PfnAllocateMemory,
    pub free_memory: PfnFreeMemory,
    pub bind_image_memory: PfnBindImageMemory,
    pub get_memory_fd_khr: PfnGetMemoryFdKhr,
    pub get_image_drm_format_modifier_properties_ext: PfnGetImageDrmFormatModifierPropertiesExt,
    pub get_image_subresource_layout: PfnGetImageSubresourceLayout,
    pub create_command_pool: PfnCreateCommandPool,
    pub destroy_command_pool: PfnDestroyCommandPool,
    pub allocate_command_buffers: PfnAllocateCommandBuffers,
    pub reset_command_pool: PfnResetCommandPool,
    pub begin_command_buffer: PfnBeginCommandBuffer,
    pub end_command_buffer: PfnEndCommandBuffer,
    pub cmd_pipeline_barrier2: PfnCmdPipelineBarrier2,
    pub cmd_copy_image: PfnCmdCopyImage,
    pub cmd_copy_image_to_buffer: PfnCmdCopyImageToBuffer,
    pub queue_submit2: PfnQueueSubmit2,
    pub create_fence: PfnCreateFence,
    pub destroy_fence: PfnDestroyFence,
    pub reset_fences: PfnResetFences,
    pub wait_for_fences: PfnWaitForFences,
    pub create_buffer: PfnCreateBuffer,
    pub destroy_buffer: PfnDestroyBuffer,
    pub get_buffer_memory_requirements: PfnGetBufferMemoryRequirements,
    pub bind_buffer_memory: PfnBindBufferMemory,
    pub map_memory: PfnMapMemory,
    pub unmap_memory: PfnUnmapMemory,
}

impl VkDeviceDispatch {
    /// 从 FFmpeg 持有的 `(get_instance_proc_addr, inst, device)` 解析全部设备函数。
    ///
    /// # Safety
    ///
    /// `get_inst_proc`、`inst`、`device` 必须来自有效的 `AVVulkanDeviceContext`。
    pub unsafe fn load(
        get_inst_proc: PfnGetInstanceProcAddr,
        inst: VkInstance,
        device: VkDevice,
    ) -> Result<Self, VaapiError> {
        let lookup_inst = |name: *const c_char| unsafe { get_inst_proc(inst, name) };
        let get_dev_proc: PfnGetDeviceProcAddr =
            unsafe { load_vk_sym!(lookup_inst, b"vkGetDeviceProcAddr\0", PfnGetDeviceProcAddr) };
        let lookup_dev = |name: *const c_char| unsafe {
            let p = get_dev_proc(device, name);
            if p.is_null() {
                get_inst_proc(inst, name)
            } else {
                p
            }
        };
        // SAFETY: 每个入口在转型前都检查非空。
        unsafe {
            Ok(Self {
                get_physical_device_format_properties2: load_vk_sym!(
                    lookup_inst,
                    b"vkGetPhysicalDeviceFormatProperties2\0",
                    PfnGetPhysicalDeviceFormatProperties2
                ),
                get_physical_device_memory_properties: load_vk_sym!(
                    lookup_inst,
                    b"vkGetPhysicalDeviceMemoryProperties\0",
                    PfnGetPhysicalDeviceMemoryProperties
                ),
                get_device_queue2: load_vk_sym!(
                    lookup_dev,
                    b"vkGetDeviceQueue2\0",
                    PfnGetDeviceQueue2
                ),
                create_image: load_vk_sym!(lookup_dev, b"vkCreateImage\0", PfnCreateImage),
                destroy_image: load_vk_sym!(lookup_dev, b"vkDestroyImage\0", PfnDestroyImage),
                get_image_memory_requirements: load_vk_sym!(
                    lookup_dev,
                    b"vkGetImageMemoryRequirements\0",
                    PfnGetImageMemoryRequirements
                ),
                allocate_memory: load_vk_sym!(lookup_dev, b"vkAllocateMemory\0", PfnAllocateMemory),
                free_memory: load_vk_sym!(lookup_dev, b"vkFreeMemory\0", PfnFreeMemory),
                bind_image_memory: load_vk_sym!(
                    lookup_dev,
                    b"vkBindImageMemory\0",
                    PfnBindImageMemory
                ),
                get_memory_fd_khr: load_vk_sym!(
                    lookup_dev,
                    b"vkGetMemoryFdKHR\0",
                    PfnGetMemoryFdKhr
                ),
                get_image_drm_format_modifier_properties_ext: load_vk_sym!(
                    lookup_dev,
                    b"vkGetImageDrmFormatModifierPropertiesEXT\0",
                    PfnGetImageDrmFormatModifierPropertiesExt
                ),
                get_image_subresource_layout: load_vk_sym!(
                    lookup_dev,
                    b"vkGetImageSubresourceLayout\0",
                    PfnGetImageSubresourceLayout
                ),
                create_command_pool: load_vk_sym!(
                    lookup_dev,
                    b"vkCreateCommandPool\0",
                    PfnCreateCommandPool
                ),
                destroy_command_pool: load_vk_sym!(
                    lookup_dev,
                    b"vkDestroyCommandPool\0",
                    PfnDestroyCommandPool
                ),
                allocate_command_buffers: load_vk_sym!(
                    lookup_dev,
                    b"vkAllocateCommandBuffers\0",
                    PfnAllocateCommandBuffers
                ),
                reset_command_pool: load_vk_sym!(
                    lookup_dev,
                    b"vkResetCommandPool\0",
                    PfnResetCommandPool
                ),
                begin_command_buffer: load_vk_sym!(
                    lookup_dev,
                    b"vkBeginCommandBuffer\0",
                    PfnBeginCommandBuffer
                ),
                end_command_buffer: load_vk_sym!(
                    lookup_dev,
                    b"vkEndCommandBuffer\0",
                    PfnEndCommandBuffer
                ),
                cmd_pipeline_barrier2: load_vk_sym!(
                    lookup_dev,
                    b"vkCmdPipelineBarrier2\0",
                    PfnCmdPipelineBarrier2
                ),
                cmd_copy_image: load_vk_sym!(lookup_dev, b"vkCmdCopyImage\0", PfnCmdCopyImage),
                cmd_copy_image_to_buffer: load_vk_sym!(
                    lookup_dev,
                    b"vkCmdCopyImageToBuffer\0",
                    PfnCmdCopyImageToBuffer
                ),
                queue_submit2: load_vk_sym!(lookup_dev, b"vkQueueSubmit2\0", PfnQueueSubmit2),
                create_fence: load_vk_sym!(lookup_dev, b"vkCreateFence\0", PfnCreateFence),
                destroy_fence: load_vk_sym!(lookup_dev, b"vkDestroyFence\0", PfnDestroyFence),
                reset_fences: load_vk_sym!(lookup_dev, b"vkResetFences\0", PfnResetFences),
                wait_for_fences: load_vk_sym!(lookup_dev, b"vkWaitForFences\0", PfnWaitForFences),
                create_buffer: load_vk_sym!(lookup_dev, b"vkCreateBuffer\0", PfnCreateBuffer),
                destroy_buffer: load_vk_sym!(lookup_dev, b"vkDestroyBuffer\0", PfnDestroyBuffer),
                get_buffer_memory_requirements: load_vk_sym!(
                    lookup_dev,
                    b"vkGetBufferMemoryRequirements\0",
                    PfnGetBufferMemoryRequirements
                ),
                bind_buffer_memory: load_vk_sym!(
                    lookup_dev,
                    b"vkBindBufferMemory\0",
                    PfnBindBufferMemory
                ),
                map_memory: load_vk_sym!(lookup_dev, b"vkMapMemory\0", PfnMapMemory),
                unmap_memory: load_vk_sym!(lookup_dev, b"vkUnmapMemory\0", PfnUnmapMemory),
            })
        }
    }
}
