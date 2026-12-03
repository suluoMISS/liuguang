//! FFmpeg Vulkan Video（`AV_HWDEVICE_TYPE_VULKAN`）硬解 + Vulkan DMA-BUF 导出。
//!
//! # 为什么新增这一条路径
//!
//! NVIDIA 上经过 `libva-nvidia-driver` 的 VA-API 路径在 4K60 H.264 下常驻 **604 MiB VRAM**
//! 与 **~252 MiB PSS**（其中驱动自身占用 `/dev/nvidiactl` 130 MiB + 后端缓存/EGLStream）。
//! 改用 FFmpeg 原生 `VK_KHR_video_decode_*`（`AV_HWDEVICE_TYPE_VULKAN`）解码后，直接把
//! 解码出的 `AVVkFrame` 拷贝进固定有界的 `VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT` 输出槽，
//! 导出为标准单 fd `NV12` `DmaBufFrame`（交由合成器直扫或 `RgbConverter` 采样），
//! 彻底绕开 `libva-nvidia-driver` 与 CUDA 后端栈，4K60 显存可压至 ~213–250 MiB。
//!
//! 任何不支持 `VK_KHR_video_decode_queue` 或 DMA-BUF 导出的 GPU（如 Intel RPL-S、旧驱动）
//! 在 [`probe_node`] 或打开阶段即安静回退到原有 VA-API 路径。
use std::collections::HashMap;
use std::ffi::{CStr, CString, c_int, c_void};
use std::os::fd::{FromRawFd, OwnedFd};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use liuguang_core::types::{DmaBufFrame, FrameKeepalive, PixelFormat};

use crate::decoder::{
    SharedDevice, StreamInfo, device_init_lock, open_avformat_fast, open_hw_codec, profile_stage,
    select_hw_decoder, stream_frame_rate,
};
use crate::export::DRM_FORMAT_NV12;
#[cfg(test)]
use crate::vk_ffi::VkMemoryHeap;
use crate::vk_ffi::{
    PfnGetInstanceProcAddr, PfnGetPhysicalDeviceProperties2, VK_ACCESS_2_MEMORY_READ_BIT,
    VK_ACCESS_2_NONE, VK_ACCESS_2_TRANSFER_READ_BIT, VK_ACCESS_2_TRANSFER_WRITE_BIT,
    VK_BUFFER_USAGE_TRANSFER_DST_BIT, VK_COMMAND_BUFFER_LEVEL_PRIMARY,
    VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT, VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
    VK_ERROR_DEVICE_LOST, VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
    VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT, VK_FORMAT_FEATURE_TRANSFER_DST_BIT,
    VK_FORMAT_FEATURE_TRANSFER_SRC_BIT, VK_FORMAT_G8_B8R8_2PLANE_420_UNORM,
    VK_IMAGE_ASPECT_COLOR_BIT, VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT,
    VK_IMAGE_ASPECT_MEMORY_PLANE_1_BIT_EXT, VK_IMAGE_ASPECT_PLANE_0_BIT,
    VK_IMAGE_ASPECT_PLANE_1_BIT, VK_IMAGE_LAYOUT_GENERAL, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
    VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, VK_IMAGE_LAYOUT_UNDEFINED,
    VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT, VK_IMAGE_TYPE_2D, VK_IMAGE_USAGE_SAMPLED_BIT,
    VK_IMAGE_USAGE_TRANSFER_DST_BIT, VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
    VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, VK_MEMORY_PROPERTY_HOST_CACHED_BIT,
    VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT, VK_NULL_HANDLE,
    VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, VK_PIPELINE_STAGE_2_COPY_BIT, VK_QUEUE_COMPUTE_BIT,
    VK_QUEUE_FAMILY_IGNORED, VK_QUEUE_GRAPHICS_BIT, VK_QUEUE_TRANSFER_BIT, VK_SAMPLE_COUNT_1_BIT,
    VK_SHARING_MODE_EXCLUSIVE, VK_STRUCTURE_TYPE_APPLICATION_INFO,
    VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
    VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO,
    VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
    VK_STRUCTURE_TYPE_DEVICE_QUEUE_INFO_2,
    VK_STRUCTURE_TYPE_DRM_FORMAT_MODIFIER_PROPERTIES_LIST_EXT,
    VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO,
    VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO, VK_STRUCTURE_TYPE_FENCE_CREATE_INFO,
    VK_STRUCTURE_TYPE_FORMAT_PROPERTIES_2, VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
    VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_LIST_CREATE_INFO_EXT,
    VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_PROPERTIES_EXT,
    VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2, VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
    VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO,
    VK_STRUCTURE_TYPE_MEMORY_GET_FD_INFO_KHR, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRM_PROPERTIES_EXT,
    VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
    VK_STRUCTURE_TYPE_SUBMIT_INFO_2, VK_SUCCESS, VK_TIMEOUT, VkApplicationInfo, VkBuffer,
    VkBufferCreateInfo, VkBufferImageCopy, VkCommandBuffer, VkCommandBufferAllocateInfo,
    VkCommandBufferBeginInfo, VkCommandBufferSubmitInfo, VkCommandPool, VkCommandPoolCreateInfo,
    VkDependencyInfo, VkDevice, VkDeviceDispatch, VkDeviceMemory, VkDeviceQueueInfo2,
    VkDrmFormatModifierPropertiesEXT, VkDrmFormatModifierPropertiesListEXT,
    VkExportMemoryAllocateInfo, VkExtensionProperties, VkExtent3D, VkExternalMemoryImageCreateInfo,
    VkFence, VkFenceCreateInfo, VkFormatProperties2, VkImage, VkImageCopy, VkImageCreateInfo,
    VkImageDrmFormatModifierListCreateInfoEXT, VkImageDrmFormatModifierPropertiesEXT,
    VkImageMemoryBarrier2, VkImageSubresource, VkImageSubresourceLayers, VkImageSubresourceRange,
    VkInstance, VkInstanceCreateInfo, VkInstanceDispatch, VkLoader, VkMemoryAllocateInfo,
    VkMemoryDedicatedAllocateInfo, VkMemoryGetFdInfoKHR, VkMemoryRequirements, VkMemoryType,
    VkOffset3D, VkPhysicalDevice, VkPhysicalDeviceDrmPropertiesEXT,
    VkPhysicalDeviceMemoryProperties, VkPhysicalDeviceProperties, VkPhysicalDeviceProperties2,
    VkQueue, VkSemaphore, VkSemaphoreSubmitInfo, VkSubmitInfo2, VkSubresourceLayout,
    vk_make_api_version,
};
use crate::{VaapiError, ffi};

// 初始按需只分配 1 个导出槽位，RGB 转换模式全程只占 1 槽；直通 DMA-BUF 模式按需惰性扩到 MAX_SLOTS（3），
// 并在瞬时波峰回落后自动回收超过 TTL 的多余空闲槽位（至少保留 IDLE_SHRINK_KEEP=2 供双缓冲乒乓）。
const INITIAL_SLOTS: usize = 1;
const MAX_SLOTS: usize = 3;
const IDLE_SHRINK_KEEP: usize = 2;
const IDLE_SLOT_TTL: Duration = Duration::from_secs(10);
const FENCE_TIMEOUT_NS: u64 = 2_000_000_000;
const VK_PROBE_FAILURE_TTL: Duration = Duration::from_secs(60);

/// 检查是否启用 Vulkan Video 后端（`LIUGUANG_VIDEO_VULKAN=0/off/false/no` 关闭）。
#[must_use]
pub fn vulkan_enabled() -> bool {
    !matches!(
        std::env::var("LIUGUANG_VIDEO_VULKAN")
            .ok()
            .as_deref()
            .map(str::trim),
        Some("0" | "off" | "false" | "no" | "OFF" | "FALSE" | "NO")
    )
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct VkNodeCaps {
    device_index: u32,
    decode_h264: bool,
    decode_hevc: bool,
    decode_av1: bool,
    decode_vp9: bool,
}

impl VkNodeCaps {
    fn supports_codec(self, codec_id: c_int) -> bool {
        if codec_id == ffi::AV_CODEC_ID_H264 {
            self.decode_h264
        } else if codec_id == ffi::AV_CODEC_ID_HEVC {
            self.decode_hevc
        } else if codec_id == ffi::AV_CODEC_ID_AV1 {
            self.decode_av1
        } else if codec_id == ffi::AV_CODEC_ID_VP9 {
            self.decode_vp9
        } else {
            false
        }
    }
}

#[derive(Clone, Copy)]
struct VkProbeEntry {
    caps: Option<VkNodeCaps>,
    probed_at: Instant,
}

fn vk_probe_entry_is_fresh(entry: VkProbeEntry, now: Instant) -> bool {
    entry.caps.is_some() || now.saturating_duration_since(entry.probed_at) < VK_PROBE_FAILURE_TTL
}

fn vk_probe_cache() -> &'static Mutex<HashMap<PathBuf, VkProbeEntry>> {
    static CACHE: OnceLock<Mutex<HashMap<PathBuf, VkProbeEntry>>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

fn render_node_major_minor(render_node: &Path) -> Option<(i64, i64)> {
    let c_path = CString::new(render_node.to_string_lossy().as_bytes()).ok()?;
    let mut stat: libc::stat = unsafe { std::mem::zeroed() };
    // SAFETY: `c_path` 以 NUL 结尾，`stat` 有效可写。
    if unsafe { libc::stat(c_path.as_ptr(), &raw mut stat) } != 0 {
        return None;
    }
    if (stat.st_mode & libc::S_IFMT) != libc::S_IFCHR {
        return None;
    }
    let maj = i64::from(libc::major(stat.st_rdev));
    let min = i64::from(libc::minor(stat.st_rdev));
    Some((maj, min))
}

fn probe_node_uncached(render_node: &Path) -> Option<VkNodeCaps> {
    if !vulkan_enabled() {
        return None;
    }
    let (maj, min) = render_node_major_minor(render_node)?;
    let loader = VkLoader::load().ok()?;

    let app_name = c"liuguang";
    let app = VkApplicationInfo {
        s_type: VK_STRUCTURE_TYPE_APPLICATION_INFO,
        p_next: std::ptr::null(),
        p_application_name: app_name.as_ptr(),
        application_version: 1,
        p_engine_name: app_name.as_ptr(),
        engine_version: 1,
        api_version: vk_make_api_version(0, 1, 3, 0),
    };
    let ici = VkInstanceCreateInfo {
        s_type: VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        p_next: std::ptr::null(),
        flags: 0,
        p_application_info: &raw const app,
        enabled_layer_count: 0,
        pp_enabled_layer_names: std::ptr::null(),
        enabled_extension_count: 0,
        pp_enabled_extension_names: std::ptr::null(),
    };
    let mut inst: VkInstance = VK_NULL_HANDLE;
    // SAFETY: `ici` 与 `inst` 有效。
    if unsafe { (loader.create_instance)(&raw const ici, std::ptr::null(), &raw mut inst) }
        != VK_SUCCESS
        || inst.is_null()
    {
        return None;
    }

    struct InstGuard {
        destroy: unsafe extern "C" fn(VkInstance, *const c_void),
        inst: VkInstance,
    }
    impl Drop for InstGuard {
        fn drop(&mut self) {
            if !self.inst.is_null() {
                // SAFETY: 仅在这里销毁临时探测实例。
                unsafe { (self.destroy)(self.inst, std::ptr::null()) };
            }
        }
    }
    // SAFETY: `inst` 刚由 `vkCreateInstance` 成功返回。
    let inst_disp =
        unsafe { VkInstanceDispatch::load(loader.get_instance_proc_addr, inst) }.ok()?;
    let _guard = InstGuard {
        destroy: inst_disp.destroy_instance,
        inst,
    };

    let mut count: u32 = 0;
    // SAFETY: 先查物理设备数量。
    if unsafe { (inst_disp.enumerate_physical_devices)(inst, &raw mut count, std::ptr::null_mut()) }
        != VK_SUCCESS
        || count == 0
    {
        return None;
    }
    let mut devs = vec![VK_NULL_HANDLE; count as usize];
    // SAFETY: `devs` 容量足够 `count` 项。
    if unsafe { (inst_disp.enumerate_physical_devices)(inst, &raw mut count, devs.as_mut_ptr()) }
        != VK_SUCCESS
    {
        return None;
    }

    for (idx, &phys) in devs.iter().take(count as usize).enumerate() {
        let Some((rmaj, rmin)) = phys_dev_drm_render_ids(&inst_disp, phys) else {
            continue;
        };
        if rmaj != maj || rmin != min {
            continue;
        }
        let dev_idx = u32::try_from(idx).ok()?;
        let Some(caps) = query_device_video_caps(&inst_disp, phys, dev_idx) else {
            tracing::debug!(
                node = %render_node.display(),
                "Vulkan 节点缺少 VK_KHR_video_decode_* 或 DMA-BUF 导出扩展，继续用 VA-API"
            );
            return None;
        };
        let mods = query_nv12_modifiers(inst_disp.get_physical_device_format_properties2, phys);
        if mods.is_empty() {
            tracing::debug!(
                node = %render_node.display(),
                "Vulkan 节点不支持带 TRANSFER_DST+TRANSFER_SRC 的 NV12 DRM modifier，继续用 VA-API"
            );
            return None;
        }
        return Some(caps);
    }
    None
}

unsafe fn phys_dev_drm_render_ids_raw(
    get_props2: unsafe extern "C" fn(VkPhysicalDevice, *mut VkPhysicalDeviceProperties2),
    phys: VkPhysicalDevice,
) -> Option<(i64, i64)> {
    let mut drm = VkPhysicalDeviceDrmPropertiesEXT {
        s_type: VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRM_PROPERTIES_EXT,
        p_next: std::ptr::null_mut(),
        has_primary: 0,
        has_render: 0,
        primary_major: 0,
        primary_minor: 0,
        render_major: 0,
        render_minor: 0,
    };
    let mut p2 = VkPhysicalDeviceProperties2 {
        s_type: VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2,
        p_next: (&raw mut drm).cast::<c_void>(),
        // SAFETY: 全部为 POD 标量与定长数组。
        properties: unsafe { std::mem::zeroed::<VkPhysicalDeviceProperties>() },
    };
    // SAFETY: `p2` 与 `drm` 结构按 C 布局零初始化且链有效。
    unsafe { get_props2(phys, &raw mut p2) };
    (drm.has_render != 0).then_some((drm.render_major, drm.render_minor))
}

fn phys_dev_drm_render_ids(
    inst_disp: &VkInstanceDispatch,
    phys: VkPhysicalDevice,
) -> Option<(i64, i64)> {
    // SAFETY: 函数指针和 `phys` 来自已创建的 `VkInstance`。
    unsafe { phys_dev_drm_render_ids_raw(inst_disp.get_physical_device_properties2, phys) }
}

fn query_device_video_caps(
    inst_disp: &VkInstanceDispatch,
    phys: VkPhysicalDevice,
    device_index: u32,
) -> Option<VkNodeCaps> {
    let mut count: u32 = 0;
    // SAFETY: 查询设备扩展数量。
    if unsafe {
        (inst_disp.enumerate_device_extension_properties)(
            phys,
            std::ptr::null(),
            &raw mut count,
            std::ptr::null_mut(),
        )
    } != VK_SUCCESS
        || count == 0
    {
        return None;
    }
    let mut props = vec![
        VkExtensionProperties {
            extension_name: [0; 256],
            spec_version: 0,
        };
        count as usize
    ];
    // SAFETY: `props` 容量足够 `count` 项。
    if unsafe {
        (inst_disp.enumerate_device_extension_properties)(
            phys,
            std::ptr::null(),
            &raw mut count,
            props.as_mut_ptr(),
        )
    } != VK_SUCCESS
    {
        return None;
    }
    let has_ext = |target: &str| {
        props.iter().take(count as usize).any(|ext| {
            // SAFETY: `extension_name` 为 NUL 结尾定长缓冲区。
            let name = unsafe { CStr::from_ptr(ext.extension_name.as_ptr()) };
            name.to_str().is_ok_and(|s| s == target)
        })
    };
    let required = [
        "VK_KHR_video_decode_queue",
        "VK_KHR_external_memory_fd",
        "VK_EXT_external_memory_dma_buf",
        "VK_EXT_image_drm_format_modifier",
    ];
    if !required.iter().all(|need| has_ext(need)) {
        return None;
    }
    let caps = VkNodeCaps {
        device_index,
        decode_h264: has_ext("VK_KHR_video_decode_h264"),
        decode_hevc: has_ext("VK_KHR_video_decode_h265"),
        decode_av1: has_ext("VK_KHR_video_decode_av1"),
        decode_vp9: has_ext("VK_KHR_video_decode_vp9"),
    };
    (caps.decode_h264 || caps.decode_hevc || caps.decode_av1 || caps.decode_vp9).then_some(caps)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Nv12ModifierSupport {
    modifier: u64,
    sampled: bool,
}

fn query_nv12_modifiers(
    get_fmt_props2: unsafe extern "C" fn(VkPhysicalDevice, i32, *mut VkFormatProperties2),
    phys: VkPhysicalDevice,
) -> Vec<Nv12ModifierSupport> {
    let mut mod_list = VkDrmFormatModifierPropertiesListEXT {
        s_type: VK_STRUCTURE_TYPE_DRM_FORMAT_MODIFIER_PROPERTIES_LIST_EXT,
        p_next: std::ptr::null_mut(),
        drm_format_modifier_count: 0,
        p_drm_format_modifier_properties: std::ptr::null_mut(),
    };
    let mut fp2 = VkFormatProperties2 {
        s_type: VK_STRUCTURE_TYPE_FORMAT_PROPERTIES_2,
        p_next: (&raw mut mod_list).cast::<c_void>(),
        format_properties: Default::default(),
    };
    // SAFETY: 首次调用查数量。
    unsafe { get_fmt_props2(phys, VK_FORMAT_G8_B8R8_2PLANE_420_UNORM, &raw mut fp2) };
    if mod_list.drm_format_modifier_count == 0 {
        return Vec::new();
    }
    let mut mods = vec![
        VkDrmFormatModifierPropertiesEXT::default();
        mod_list.drm_format_modifier_count as usize
    ];
    mod_list.p_drm_format_modifier_properties = mods.as_mut_ptr();
    fp2.p_next = (&raw mut mod_list).cast::<c_void>();
    // SAFETY: `mods` 缓冲区大小与数量一致。
    unsafe { get_fmt_props2(phys, VK_FORMAT_G8_B8R8_2PLANE_420_UNORM, &raw mut fp2) };

    let mut out: Vec<Nv12ModifierSupport> = mods
        .into_iter()
        .filter(|m| {
            m.drm_format_modifier_plane_count == 2
                && (m.drm_format_modifier_tiling_features
                    & (VK_FORMAT_FEATURE_TRANSFER_DST_BIT | VK_FORMAT_FEATURE_TRANSFER_SRC_BIT))
                    == (VK_FORMAT_FEATURE_TRANSFER_DST_BIT | VK_FORMAT_FEATURE_TRANSFER_SRC_BIT)
        })
        .map(|m| Nv12ModifierSupport {
            modifier: m.drm_format_modifier,
            sampled: (m.drm_format_modifier_tiling_features & VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT)
                != 0,
        })
        .collect();
    // 优先带 SAMPLED 且非零 tiled modifier，LINEAR(0) 作为兜底放后面。
    out.sort_by_key(|m| (u8::from(!m.sampled), u8::from(m.modifier == 0)));
    out
}

fn pick_nv12_modifiers(device_mods: &[Nv12ModifierSupport], accepted: &[u64]) -> Vec<u64> {
    if accepted.is_empty() {
        return device_mods.iter().map(|m| m.modifier).collect();
    }
    let intersection: Vec<u64> = device_mods
        .iter()
        .filter(|m| accepted.contains(&m.modifier))
        .map(|m| m.modifier)
        .collect();
    if intersection.is_empty() {
        device_mods.iter().map(|m| m.modifier).collect()
    } else {
        intersection
    }
}

fn probe_node_caps(render_node: &Path) -> Option<VkNodeCaps> {
    if !vulkan_enabled() {
        return None;
    }
    let now = Instant::now();
    if let Ok(cache) = vk_probe_cache().lock()
        && let Some(&entry) = cache.get(render_node)
        && vk_probe_entry_is_fresh(entry, now)
    {
        return entry.caps;
    }
    let detected = probe_node_uncached(render_node);
    if let Ok(mut cache) = vk_probe_cache().lock() {
        cache.insert(
            render_node.to_path_buf(),
            VkProbeEntry {
                caps: detected,
                probed_at: Instant::now(),
            },
        );
    }
    detected
}

/// 探测该渲染节点是否支持 Vulkan Video 硬解 + NV12 DMA-BUF 导出；支持则返回 Vulkan 设备序号。
#[must_use]
pub fn probe_node(render_node: &Path) -> Option<u32> {
    probe_node_caps(render_node).map(|caps| caps.device_index)
}

// ── 共享 Vulkan AVHWDeviceContext 缓存 ─────────────────────────────────────
static LAST_VK_DEVICE_USE_MS: AtomicU64 = AtomicU64::new(0);

fn vk_clock() -> &'static Instant {
    static START: OnceLock<Instant> = OnceLock::new();
    START.get_or_init(Instant::now)
}

fn now_ms() -> u64 {
    vk_clock().elapsed().as_millis() as u64
}

fn mark_vk_device_used() {
    LAST_VK_DEVICE_USE_MS.store(now_ms(), Ordering::Relaxed);
}

fn vk_devices() -> &'static Mutex<HashMap<PathBuf, SharedDevice>> {
    static DEVICES: OnceLock<Mutex<HashMap<PathBuf, SharedDevice>>> = OnceLock::new();
    DEVICES.get_or_init(|| Mutex::new(HashMap::new()))
}

unsafe fn verify_vk_device_matches_node(
    device_ref: *mut ffi::AvBufferRef,
    render_node: &Path,
) -> Result<(), VaapiError> {
    let Some((want_maj, want_min)) = render_node_major_minor(render_node) else {
        return Err(VaapiError::Unsupported(format!(
            "无法读取渲染节点主次设备号: {}",
            render_node.display()
        )));
    };
    // SAFETY: `device_ref` 是刚建好的 `AV_HWDEVICE_TYPE_VULKAN`，直接复用其中的 `get_proc_addr` 与 `inst`。
    let (get_proc, inst, phys) = unsafe {
        let data = (*device_ref).data;
        if data.is_null() {
            return Err(VaapiError::Ffmpeg(
                "Vulkan AVHWDeviceContext data 为空".into(),
            ));
        }
        let hw = data.cast::<ffi::AvHwDeviceContext>();
        if (*hw).dev_type != ffi::AV_HWDEVICE_TYPE_VULKAN || (*hw).hwctx.is_null() {
            return Err(VaapiError::Ffmpeg(
                "设备类型不是 VULKAN 或 hwctx 为空".into(),
            ));
        }
        let vk_hw = (*hw).hwctx.cast::<u8>();
        let get_proc = std::ptr::read_unaligned(
            vk_hw
                .add(ffi::vk_offsets::DEV_GET_PROC_ADDR)
                .cast::<PfnGetInstanceProcAddr>(),
        );
        let inst =
            std::ptr::read_unaligned(vk_hw.add(ffi::vk_offsets::DEV_INST).cast::<VkInstance>());
        let phys = std::ptr::read_unaligned(
            vk_hw
                .add(ffi::vk_offsets::DEV_PHYS_DEV)
                .cast::<VkPhysicalDevice>(),
        );
        (get_proc, inst, phys)
    };
    if inst.is_null() || phys.is_null() {
        return Err(VaapiError::Ffmpeg(
            "AVVulkanDeviceContext::inst 或 phys_dev 为空".into(),
        ));
    }
    let fn_ptr = unsafe { get_proc(inst, c"vkGetPhysicalDeviceProperties2".as_ptr()) };
    if fn_ptr.is_null() {
        return Err(VaapiError::Unsupported(
            "AVVulkanDeviceContext 缺少 vkGetPhysicalDeviceProperties2".into(),
        ));
    }
    // SAFETY: 标准 Vulkan 1.1/1.3 入口，经非空检查。
    let get_props2: PfnGetPhysicalDeviceProperties2 = unsafe { std::mem::transmute(fn_ptr) };
    let Some((got_maj, got_min)) = (unsafe { phys_dev_drm_render_ids_raw(get_props2, phys) })
    else {
        return Err(VaapiError::Unsupported(format!(
            "Vulkan 设备未报告 DRM 主次设备号: {}",
            render_node.display()
        )));
    };
    if got_maj != want_maj || got_min != want_min {
        return Err(VaapiError::Unsupported(format!(
            "Vulkan 设备号不匹配：节点 {} 为 {want_maj}:{want_min}，实际打开 {got_maj}:{got_min}",
            render_node.display()
        )));
    }
    Ok(())
}

fn shared_vulkan_device(render_node: &Path) -> Result<*mut ffi::AvBufferRef, VaapiError> {
    let key = render_node.to_path_buf();
    if let Ok(cache) = vk_devices().lock()
        && let Some(entry) = cache.get(&key)
    {
        // SAFETY: `entry.reference` 非空；`av_buffer_ref` 增加引用计数。
        let reference = unsafe { ffi::av_buffer_ref(entry.reference) };
        if reference.is_null() {
            return Err(VaapiError::Ffmpeg("av_buffer_ref 失败".into()));
        }
        drop(cache);
        mark_vk_device_used();
        return Ok(reference);
    }

    let Some(vk_idx) = probe_node(render_node) else {
        return Err(VaapiError::Unsupported(format!(
            "节点不支持 Vulkan Video + DMA-BUF: {}",
            render_node.display()
        )));
    };

    let _init_guard = device_init_lock().lock();
    if let Ok(cache) = vk_devices().lock()
        && let Some(entry) = cache.get(&key)
    {
        // SAFETY: 同上。
        let reference = unsafe { ffi::av_buffer_ref(entry.reference) };
        if reference.is_null() {
            return Err(VaapiError::Ffmpeg("av_buffer_ref 失败".into()));
        }
        drop(cache);
        mark_vk_device_used();
        return Ok(reference);
    }

    let c_idx = CString::new(vk_idx.to_string())
        .map_err(|_| VaapiError::Unsupported("Vulkan 设备下标非法".into()))?;
    let mut created: *mut ffi::AvBufferRef = std::ptr::null_mut();
    // SAFETY: `c_idx` 为十进制设备下标字符串，由 FFmpeg 创建并初始化 `AVVulkanDeviceContext`。
    let status = unsafe {
        ffi::av_hwdevice_ctx_create(
            &raw mut created,
            ffi::AV_HWDEVICE_TYPE_VULKAN,
            c_idx.as_ptr(),
            std::ptr::null_mut(),
            0,
        )
    };
    if status < 0 || created.is_null() {
        return Err(VaapiError::Ffmpeg(format!(
            "创建 Vulkan 设备失败（{} index={vk_idx}）：{}",
            render_node.display(),
            ffi::av_error_text(status)
        )));
    }
    if let Err(error) = unsafe { verify_vk_device_matches_node(created, render_node) } {
        // SAFETY: 刚创建且校验未通过，立即释放。
        unsafe { ffi::av_buffer_unref(&raw mut created) };
        return Err(error);
    }

    let mut cache = vk_devices()
        .lock()
        .map_err(|_| VaapiError::Ffmpeg("Vulkan 设备缓存的锁被毒化".into()))?;
    if let Some(entry) = cache.get(&key) {
        // SAFETY: 若期间已被并发插入，释放本次多建的一份并复用缓存项。
        unsafe { ffi::av_buffer_unref(&raw mut created) };
        let reference = unsafe { ffi::av_buffer_ref(entry.reference) };
        if reference.is_null() {
            return Err(VaapiError::Ffmpeg("av_buffer_ref 失败".into()));
        }
        drop(cache);
        mark_vk_device_used();
        return Ok(reference);
    }
    let reference = unsafe { ffi::av_buffer_ref(created) };
    if reference.is_null() {
        unsafe { ffi::av_buffer_unref(&raw mut created) };
        return Err(VaapiError::Ffmpeg("av_buffer_ref 失败".into()));
    }
    cache.insert(key, SharedDevice { reference: created });
    drop(cache);
    mark_vk_device_used();
    tracing::info!(
        node = %render_node.display(),
        vk_index = vk_idx,
        "Vulkan Video 设备上下文已就绪（直接硬解，跳过 libva-nvidia-driver）"
    );
    Ok(reference)
}

/// 预热共享 Vulkan 设备上下文。
pub fn warm_shared_device(render_node: &Path) -> bool {
    match shared_vulkan_device(render_node) {
        Ok(mut reference) => {
            // SAFETY: 仅释放本地额外引用，缓存中保留一份。
            unsafe { ffi::av_buffer_unref(&raw mut reference) };
            true
        }
        Err(_) => false,
    }
}

/// 丢弃指定节点的共享 Vulkan 设备与探测缓存。
pub fn forget_device(render_node: &Path) {
    if let Ok(mut cache) = vk_devices().lock() {
        cache.remove(render_node);
    }
    forget_probe_cache_for(render_node);
}

/// 丢掉某个节点的 Vulkan 探测缓存。
pub(crate) fn forget_probe_cache_for(render_node: &Path) {
    if let Ok(mut cache) = vk_probe_cache().lock() {
        cache.remove(render_node);
    }
}

/// 丢掉全部 Vulkan 探测缓存。
pub(crate) fn forget_probe_cache() {
    if let Ok(mut cache) = vk_probe_cache().lock() {
        cache.clear();
    }
}

/// 清空全部缓存的共享 Vulkan 设备与探测缓存。
pub fn forget_all_devices() {
    if let Ok(mut cache) = vk_devices().lock() {
        cache.clear();
    }
    forget_probe_cache();
}

/// 拆掉闲置超过 `idle` 的共享 Vulkan 设备缓存。
pub fn release_idle_devices(idle: Duration) -> usize {
    let now = now_ms();
    let last = LAST_VK_DEVICE_USE_MS.load(Ordering::Relaxed);
    if now.saturating_sub(last) < idle.as_millis() as u64 {
        return 0;
    }
    match vk_devices().lock() {
        Ok(mut cache) => {
            let n = cache.len();
            cache.clear();
            n
        }
        Err(_) => 0,
    }
}

// ── Vulkan 输出槽与 DMA-BUF 导出池 ─────────────────────────────────────────
type LockQueueFn = unsafe extern "C" fn(*mut c_void, u32, u32);
type LockFrameFn = unsafe extern "C" fn(*mut c_void, *mut c_void);

struct DeviceRefGuard(*mut ffi::AvBufferRef);

// SAFETY: `AVBufferRef` 引用计数是原子操作的，`av_buffer_unref` 可在释放最后一个槽时跨线程调用。
unsafe impl Send for DeviceRefGuard {}
// SAFETY: 同上；仅在 `Drop` 时消费内部原始指针。
unsafe impl Sync for DeviceRefGuard {}

impl Drop for DeviceRefGuard {
    fn drop(&mut self) {
        if !self.0.is_null() {
            // SAFETY: 拥有该 `AVBufferRef` 所有权，确保 `VkDevice` 在所有 `VkImage`/`VkDeviceMemory` 销毁后释放。
            unsafe { ffi::av_buffer_unref(&raw mut self.0) };
        }
    }
}

struct ExportSlotResources {
    vk: Arc<VkDeviceDispatch>,
    device: VkDevice,
    image: VkImage,
    memory: VkDeviceMemory,
    // 必须放在最后：`Drop` 按声明逆序先释放 `image` 与 `memory`，再 unref `AVHWDeviceContext`。
    _device: Arc<DeviceRefGuard>,
}

// SAFETY: Vulkan  opaque handles 与函数指针表可在最后一个 `FrameKeepalive` 跨线程归还时安全释放，
// 且 `VkImage`/`VkDeviceMemory` 必在 `_device` 释放前销毁。
unsafe impl Send for ExportSlotResources {}
// SAFETY: 共享引用仅保活，不发生可变并发访问。
unsafe impl Sync for ExportSlotResources {}

impl Drop for ExportSlotResources {
    fn drop(&mut self) {
        // SAFETY: 资源由本槽位独占创建，且 `_device` 在本字段销毁后才可能释放 `VkDevice`。
        unsafe {
            if !self.image.is_null() {
                (self.vk.destroy_image)(self.device, self.image, std::ptr::null());
            }
            if !self.memory.is_null() {
                (self.vk.free_memory)(self.device, self.memory, std::ptr::null());
            }
        }
    }
}

struct ExportSlot {
    res: Arc<ExportSlotResources>,
    fd: Arc<OwnedFd>,
    modifier: u64,
    strides: [u32; 4],
    offsets: [u32; 4],
    initialized: bool,
    in_use: Arc<AtomicBool>,
    last_used: Instant,
}

/// 回收满足 `can_evict` 的多余空闲导出槽位，保留至少 `keep` 个槽位与 `last_slot`。
fn shrink_idle_slots_with<T>(
    slots: &mut Vec<T>,
    last_slot: &mut Option<usize>,
    next_slot: &mut usize,
    keep: usize,
    can_evict: impl Fn(&T) -> bool,
) -> usize {
    if slots.len() <= keep {
        return 0;
    }
    let mut removed = 0;
    let mut idx = slots.len();
    while idx > 0 && slots.len() > keep {
        idx -= 1;
        if Some(idx) == *last_slot {
            continue;
        }
        if can_evict(&slots[idx]) {
            slots.remove(idx);
            if let Some(last) = *last_slot
                && last > idx
            {
                *last_slot = Some(last - 1);
            }
            removed += 1;
        }
    }
    if !slots.is_empty() {
        *next_slot %= slots.len();
    } else {
        *next_slot = 0;
    }
    removed
}

impl ExportSlot {
    fn is_busy(&self) -> bool {
        self.in_use.load(Ordering::Acquire)
    }
}

struct SlotGuard {
    _res: Arc<ExportSlotResources>,
    slot_in_use: Arc<AtomicBool>,
    total_inflight: Arc<AtomicUsize>,
}

impl Drop for SlotGuard {
    fn drop(&mut self) {
        self.slot_in_use.store(false, Ordering::Release);
        self.total_inflight.fetch_sub(1, Ordering::Release);
    }
}

/// 按 `required` 过滤并优先匹配含 `preferred` 标志的 Vulkan 内存类型索引。
fn select_memory_type(
    types: &[VkMemoryType],
    type_bits: u32,
    preferred: u32,
    required: u32,
) -> Option<u32> {
    let mut fallback = None;
    for (idx, ty) in types.iter().enumerate().take(32) {
        if (type_bits & (1u32 << idx)) == 0 {
            continue;
        }
        if (ty.property_flags & required) != required {
            continue;
        }
        if (ty.property_flags & preferred) == preferred {
            return Some(idx as u32);
        }
        if fallback.is_none() {
            fallback = Some(idx as u32);
        }
    }
    fallback
}

struct VulkanExportPool {
    render_node: PathBuf,
    vk: Arc<VkDeviceDispatch>,
    hw_device_ctx: *mut c_void,
    device_guard: Arc<DeviceRefGuard>,
    device: VkDevice,
    queue_family: u32,
    queue: VkQueue,
    lock_queue: Option<LockQueueFn>,
    unlock_queue: Option<LockQueueFn>,
    mem_props: VkPhysicalDeviceMemoryProperties,
    command_pool: VkCommandPool,
    command_buffer: VkCommandBuffer,
    fence: VkFence,
    width: u32,
    height: u32,
    nv12_modifiers: Vec<u64>,
    slots: Vec<ExportSlot>,
    next_slot: usize,
    last_slot: Option<usize>,
    shared_inflight: Arc<AtomicUsize>,
    poisoned: bool,
}

impl VulkanExportPool {
    /// 从已建好的 `AV_HWDEVICE_TYPE_VULKAN` 设备引用初始化导出池（槽位在首帧按实际尺寸懒建）。
    unsafe fn new(
        render_node: &Path,
        device_ref: *mut ffi::AvBufferRef,
        accepted_nv12_mods: &[u64],
    ) -> Result<Self, VaapiError> {
        // SAFETY: 增加引用计数，保证 `VkDevice` 活过所有正在导出的槽位。
        let owned_dev_ref = unsafe { ffi::av_buffer_ref(device_ref) };
        if owned_dev_ref.is_null() {
            return Err(VaapiError::Ffmpeg("av_buffer_ref 失败".into()));
        }
        // SAFETY: 读取 FFmpeg 维护的 `AVVulkanDeviceContext` 字段。
        let (
            hw_device_ctx,
            get_proc_addr,
            inst,
            phys_dev,
            act_dev,
            lock_queue,
            unlock_queue,
            queue_family,
            queue_flags,
        ) = unsafe {
            let hw_device_ctx = (*owned_dev_ref).data.cast::<ffi::AvHwDeviceContext>();
            if hw_device_ctx.is_null()
                || (*hw_device_ctx).dev_type != ffi::AV_HWDEVICE_TYPE_VULKAN
                || (*hw_device_ctx).hwctx.is_null()
            {
                let mut tmp = owned_dev_ref;
                ffi::av_buffer_unref(&raw mut tmp);
                return Err(VaapiError::Ffmpeg("AVVulkanDeviceContext 无效".into()));
            }
            let vk_ctx = (*hw_device_ctx).hwctx.cast::<u8>();
            let get_proc = std::ptr::read_unaligned(
                vk_ctx
                    .add(ffi::vk_offsets::DEV_GET_PROC_ADDR)
                    .cast::<PfnGetInstanceProcAddr>(),
            );
            let inst = std::ptr::read_unaligned(
                vk_ctx.add(ffi::vk_offsets::DEV_INST).cast::<*mut c_void>(),
            );
            let phys_dev = std::ptr::read_unaligned(
                vk_ctx
                    .add(ffi::vk_offsets::DEV_PHYS_DEV)
                    .cast::<VkPhysicalDevice>(),
            );
            let act_dev = std::ptr::read_unaligned(
                vk_ctx.add(ffi::vk_offsets::DEV_ACT_DEV).cast::<VkDevice>(),
            );
            let (lock_q, unlock_q) = if ffi::vk_offsets::DEV_HAS_SYNC_QUEUES {
                let l = std::ptr::read_unaligned(
                    vk_ctx
                        .add(ffi::vk_offsets::DEV_LOCK_QUEUE)
                        .cast::<*const c_void>(),
                );
                let u = std::ptr::read_unaligned(
                    vk_ctx
                        .add(ffi::vk_offsets::DEV_UNLOCK_QUEUE)
                        .cast::<*const c_void>(),
                );
                (
                    (!l.is_null()).then(|| std::mem::transmute::<*const c_void, LockQueueFn>(l)),
                    (!u.is_null()).then(|| std::mem::transmute::<*const c_void, LockQueueFn>(u)),
                )
            } else {
                (None, None)
            };
            let nb_qf =
                std::ptr::read_unaligned(vk_ctx.add(ffi::vk_offsets::DEV_NB_QF).cast::<c_int>());
            let qf_base = vk_ctx.add(ffi::vk_offsets::DEV_QF);
            let mut best_qf: Option<(u8, u32)> = None;
            for i in 0..nb_qf.clamp(0, 64) as usize {
                let qf_ptr = qf_base.add(i * ffi::vk_offsets::QF_SIZE);
                let idx =
                    std::ptr::read_unaligned(qf_ptr.add(ffi::vk_offsets::QF_IDX).cast::<i32>());
                let num =
                    std::ptr::read_unaligned(qf_ptr.add(ffi::vk_offsets::QF_NUM).cast::<i32>());
                let flags =
                    std::ptr::read_unaligned(qf_ptr.add(ffi::vk_offsets::QF_FLAGS).cast::<u32>());
                if idx < 0 || num <= 0 {
                    continue;
                }
                let rank = if (flags & VK_QUEUE_GRAPHICS_BIT) != 0 {
                    0
                } else if (flags & VK_QUEUE_TRANSFER_BIT) != 0 {
                    1
                } else if (flags & VK_QUEUE_COMPUTE_BIT) != 0 {
                    2
                } else {
                    continue;
                };
                if best_qf.is_none_or(|(best_rank, _)| rank < best_rank) {
                    best_qf = Some((rank, idx as u32));
                }
            }
            let Some((_, queue_family)) = best_qf else {
                let mut tmp = owned_dev_ref;
                ffi::av_buffer_unref(&raw mut tmp);
                return Err(VaapiError::Unsupported(
                    "AVVulkanDeviceContext 没有可用于拷贝图像的队列族".into(),
                ));
            };
            let queue_flags = std::ptr::read_unaligned(
                vk_ctx.add(ffi::vk_offsets::DEV_QUEUE_FLAGS).cast::<u32>(),
            );
            (
                hw_device_ctx.cast::<c_void>(),
                get_proc,
                inst,
                phys_dev,
                act_dev,
                lock_q,
                unlock_q,
                queue_family,
                queue_flags,
            )
        };

        let vk = match unsafe { VkDeviceDispatch::load(get_proc_addr, inst, act_dev) } {
            Ok(vk) => Arc::new(vk),
            Err(err) => {
                let mut tmp = owned_dev_ref;
                unsafe { ffi::av_buffer_unref(&raw mut tmp) };
                return Err(err);
            }
        };

        let mut mem_props = VkPhysicalDeviceMemoryProperties::default();
        // SAFETY: `phys_dev` 与 `mem_props` 有效。
        unsafe { (vk.get_physical_device_memory_properties)(phys_dev, &raw mut mem_props) };

        let dev_mods = query_nv12_modifiers(vk.get_physical_device_format_properties2, phys_dev);
        let nv12_modifiers = pick_nv12_modifiers(&dev_mods, accepted_nv12_mods);
        if nv12_modifiers.is_empty() {
            let mut tmp = owned_dev_ref;
            unsafe { ffi::av_buffer_unref(&raw mut tmp) };
            return Err(VaapiError::Unsupported(
                "Vulkan 设备没有可用于 DMA-BUF 导出的 NV12 modifier".into(),
            ));
        }

        let qinfo = VkDeviceQueueInfo2 {
            s_type: VK_STRUCTURE_TYPE_DEVICE_QUEUE_INFO_2,
            p_next: std::ptr::null(),
            flags: queue_flags,
            queue_family_index: queue_family,
            queue_index: 0,
        };
        let mut queue: VkQueue = VK_NULL_HANDLE;
        // SAFETY: `act_dev` 与 `qinfo` 来自同一 `AVVulkanDeviceContext`。
        unsafe { (vk.get_device_queue2)(act_dev, &raw const qinfo, &raw mut queue) };
        if queue.is_null() {
            let mut tmp = owned_dev_ref;
            unsafe { ffi::av_buffer_unref(&raw mut tmp) };
            return Err(VaapiError::Ffmpeg("vkGetDeviceQueue2 返回空队列".into()));
        }

        let cp_info = VkCommandPoolCreateInfo {
            s_type: VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
            p_next: std::ptr::null(),
            flags: VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
            queue_family_index: queue_family,
        };
        let mut command_pool: VkCommandPool = VK_NULL_HANDLE;
        let cp_rc = unsafe {
            (vk.create_command_pool)(
                act_dev,
                &raw const cp_info,
                std::ptr::null(),
                &raw mut command_pool,
            )
        };
        if cp_rc != VK_SUCCESS || command_pool.is_null() {
            let mut tmp = owned_dev_ref;
            unsafe { ffi::av_buffer_unref(&raw mut tmp) };
            return Err(VaapiError::Ffmpeg(format!(
                "vkCreateCommandPool 失败 (VkResult={cp_rc})"
            )));
        }

        let cb_info = VkCommandBufferAllocateInfo {
            s_type: VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
            p_next: std::ptr::null(),
            command_pool,
            level: VK_COMMAND_BUFFER_LEVEL_PRIMARY,
            command_buffer_count: 1,
        };
        let mut command_buffer: VkCommandBuffer = VK_NULL_HANDLE;
        let cb_rc = unsafe {
            (vk.allocate_command_buffers)(act_dev, &raw const cb_info, &raw mut command_buffer)
        };
        if cb_rc != VK_SUCCESS || command_buffer.is_null() {
            unsafe { (vk.destroy_command_pool)(act_dev, command_pool, std::ptr::null()) };
            let mut tmp = owned_dev_ref;
            unsafe { ffi::av_buffer_unref(&raw mut tmp) };
            return Err(VaapiError::Ffmpeg(format!(
                "vkAllocateCommandBuffers 失败 (VkResult={cb_rc})"
            )));
        }

        let f_info = VkFenceCreateInfo {
            s_type: VK_STRUCTURE_TYPE_FENCE_CREATE_INFO,
            p_next: std::ptr::null(),
            flags: 0,
        };
        let mut fence: VkFence = VK_NULL_HANDLE;
        let f_rc = unsafe {
            (vk.create_fence)(act_dev, &raw const f_info, std::ptr::null(), &raw mut fence)
        };
        if f_rc != VK_SUCCESS || fence.is_null() {
            unsafe { (vk.destroy_command_pool)(act_dev, command_pool, std::ptr::null()) };
            let mut tmp = owned_dev_ref;
            unsafe { ffi::av_buffer_unref(&raw mut tmp) };
            return Err(VaapiError::Ffmpeg(format!(
                "vkCreateFence 失败 (VkResult={f_rc})"
            )));
        }

        Ok(Self {
            render_node: render_node.to_path_buf(),
            vk,
            hw_device_ctx,
            device_guard: Arc::new(DeviceRefGuard(owned_dev_ref)),
            device: act_dev,
            queue_family,
            queue,
            lock_queue,
            unlock_queue,
            mem_props,
            command_pool,
            command_buffer,
            fence,
            width: 0,
            height: 0,
            nv12_modifiers,
            slots: Vec::with_capacity(MAX_SLOTS),
            next_slot: 0,
            last_slot: None,
            shared_inflight: Arc::new(AtomicUsize::new(0)),
            poisoned: false,
        })
    }

    fn finish_or_poison(&mut self, rc: i32, op: &str) -> Result<(), VaapiError> {
        if rc == VK_SUCCESS {
            return Ok(());
        }
        self.poisoned = true;
        forget_device(&self.render_node);
        let detail = match rc {
            VK_ERROR_DEVICE_LOST => "Vulkan 设备丢失 (VK_ERROR_DEVICE_LOST)".to_string(),
            VK_TIMEOUT => "Vulkan fence 等待超时 (VK_TIMEOUT)".to_string(),
            other => format!("{op} 失败 (VkResult={other})"),
        };
        tracing::warn!(node = %self.render_node.display(), rc, "{detail}；已标记导出池失效并清理共享设备缓存");
        Err(VaapiError::Ffmpeg(detail))
    }

    fn find_memory_type(&self, type_bits: u32, preferred: u32, required: u32) -> Option<u32> {
        let count = self.mem_props.memory_type_count.min(32) as usize;
        select_memory_type(
            &self.mem_props.memory_types[..count],
            type_bits,
            preferred,
            required,
        )
    }

    fn ensure_slots(&mut self, width: u32, height: u32) -> Result<(u32, u32), VaapiError> {
        let even_w = width & !1;
        let even_h = height & !1;
        if even_w < 2 || even_h < 2 {
            return Err(VaapiError::Unsupported(format!(
                "Vulkan NV12 输出尺寸过小：{width}x{height}"
            )));
        }
        if self.width == even_w && self.height == even_h && !self.slots.is_empty() {
            return Ok((even_w, even_h));
        }
        self.slots.clear();
        self.next_slot = 0;
        self.last_slot = None;
        self.width = even_w;
        self.height = even_h;
        for _ in 0..INITIAL_SLOTS {
            let slot = self.allocate_slot(even_w, even_h)?;
            self.slots.push(slot);
        }
        Ok((even_w, even_h))
    }

    fn allocate_slot(&self, width: u32, height: u32) -> Result<ExportSlot, VaapiError> {
        let mod_list = VkImageDrmFormatModifierListCreateInfoEXT {
            s_type: VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_LIST_CREATE_INFO_EXT,
            p_next: std::ptr::null(),
            drm_format_modifier_count: self.nv12_modifiers.len() as u32,
            p_drm_format_modifiers: self.nv12_modifiers.as_ptr(),
        };
        let ext_info = VkExternalMemoryImageCreateInfo {
            s_type: VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
            p_next: (&raw const mod_list).cast::<c_void>(),
            handle_types: VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
        };
        let img_info = VkImageCreateInfo {
            s_type: VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            p_next: (&raw const ext_info).cast::<c_void>(),
            flags: 0,
            image_type: VK_IMAGE_TYPE_2D,
            format: VK_FORMAT_G8_B8R8_2PLANE_420_UNORM,
            extent: VkExtent3D {
                width,
                height,
                depth: 1,
            },
            mip_levels: 1,
            array_layers: 1,
            samples: VK_SAMPLE_COUNT_1_BIT,
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            usage: VK_IMAGE_USAGE_TRANSFER_DST_BIT
                | VK_IMAGE_USAGE_TRANSFER_SRC_BIT
                | VK_IMAGE_USAGE_SAMPLED_BIT,
            sharing_mode: VK_SHARING_MODE_EXCLUSIVE,
            queue_family_index_count: 0,
            p_queue_family_indices: std::ptr::null(),
            initial_layout: VK_IMAGE_LAYOUT_UNDEFINED,
        };
        let mut image: VkImage = VK_NULL_HANDLE;
        // SAFETY: 结构链已固定在当前栈帧内且有效。
        let rc = unsafe {
            (self.vk.create_image)(
                self.device,
                &raw const img_info,
                std::ptr::null(),
                &raw mut image,
            )
        };
        if rc != VK_SUCCESS || image.is_null() {
            return Err(VaapiError::Ffmpeg(format!(
                "vkCreateImage (NV12 DRM modifier) 失败 (VkResult={rc})"
            )));
        }
        let mut res = ExportSlotResources {
            vk: Arc::clone(&self.vk),
            device: self.device,
            image,
            memory: VK_NULL_HANDLE,
            _device: Arc::clone(&self.device_guard),
        };

        let mut reqs = VkMemoryRequirements::default();
        // SAFETY: `image` 刚创建有效。
        unsafe { (self.vk.get_image_memory_requirements)(self.device, image, &raw mut reqs) };
        let Some(mem_type_idx) = self.find_memory_type(
            reqs.memory_type_bits,
            VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT,
            0,
        ) else {
            return Err(VaapiError::Unsupported(
                "找不到满足 Vulkan NV12 DMA-BUF 导出的内存类型".into(),
            ));
        };

        let dedicated = VkMemoryDedicatedAllocateInfo {
            s_type: VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO,
            p_next: std::ptr::null(),
            image,
            buffer: VK_NULL_HANDLE,
        };
        let export_alloc = VkExportMemoryAllocateInfo {
            s_type: VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO,
            p_next: (&raw const dedicated).cast::<c_void>(),
            handle_types: VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
        };
        let alloc_info = VkMemoryAllocateInfo {
            s_type: VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
            p_next: (&raw const export_alloc).cast::<c_void>(),
            allocation_size: reqs.size,
            memory_type_index: mem_type_idx,
        };
        let mut memory: VkDeviceMemory = VK_NULL_HANDLE;
        let alloc_rc = unsafe {
            (self.vk.allocate_memory)(
                self.device,
                &raw const alloc_info,
                std::ptr::null(),
                &raw mut memory,
            )
        };
        if alloc_rc != VK_SUCCESS || memory.is_null() {
            return Err(VaapiError::Ffmpeg(format!(
                "vkAllocateMemory 失败 (VkResult={alloc_rc})"
            )));
        }
        res.memory = memory;

        let bind_rc = unsafe { (self.vk.bind_image_memory)(self.device, image, memory, 0) };
        if bind_rc != VK_SUCCESS {
            return Err(VaapiError::Ffmpeg(format!(
                "vkBindImageMemory 失败 (VkResult={bind_rc})"
            )));
        }

        let fd_info = VkMemoryGetFdInfoKHR {
            s_type: VK_STRUCTURE_TYPE_MEMORY_GET_FD_INFO_KHR,
            p_next: std::ptr::null(),
            memory,
            handle_type: VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
        };
        let mut raw_fd: i32 = -1;
        let fd_rc = unsafe {
            (self.vk.get_memory_fd_khr)(self.device, &raw const fd_info, &raw mut raw_fd)
        };
        if fd_rc != VK_SUCCESS || raw_fd < 0 {
            return Err(VaapiError::Ffmpeg(format!(
                "vkGetMemoryFdKHR 失败 (VkResult={fd_rc})"
            )));
        }
        // SAFETY: `raw_fd` 刚由 `vkGetMemoryFdKHR` 分配且调用方拥有其生命周期。
        let owned_fd = unsafe { OwnedFd::from_raw_fd(raw_fd) };

        let mut mod_props = VkImageDrmFormatModifierPropertiesEXT {
            s_type: VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_PROPERTIES_EXT,
            p_next: std::ptr::null_mut(),
            drm_format_modifier: 0,
        };
        let mod_rc = unsafe {
            (self.vk.get_image_drm_format_modifier_properties_ext)(
                self.device,
                image,
                &raw mut mod_props,
            )
        };
        if mod_rc != VK_SUCCESS {
            return Err(VaapiError::Ffmpeg(format!(
                "vkGetImageDrmFormatModifierPropertiesEXT 失败 (VkResult={mod_rc})"
            )));
        }

        let mut layout0 = VkSubresourceLayout::default();
        let mut layout1 = VkSubresourceLayout::default();
        let sub0 = VkImageSubresource {
            aspect_mask: VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT,
            mip_level: 0,
            array_layer: 0,
        };
        let sub1 = VkImageSubresource {
            aspect_mask: VK_IMAGE_ASPECT_MEMORY_PLANE_1_BIT_EXT,
            mip_level: 0,
            array_layer: 0,
        };
        unsafe {
            (self.vk.get_image_subresource_layout)(
                self.device,
                image,
                &raw const sub0,
                &raw mut layout0,
            );
            (self.vk.get_image_subresource_layout)(
                self.device,
                image,
                &raw const sub1,
                &raw mut layout1,
            );
        }

        Ok(ExportSlot {
            res: Arc::new(res),
            fd: Arc::new(owned_fd),
            modifier: mod_props.drm_format_modifier,
            strides: [
                u32::try_from(layout0.row_pitch).unwrap_or(0),
                u32::try_from(layout1.row_pitch).unwrap_or(0),
                0,
                0,
            ],
            offsets: [
                u32::try_from(layout0.offset).unwrap_or(0),
                u32::try_from(layout1.offset).unwrap_or(0),
                0,
                0,
            ],
            initialized: false,
            in_use: Arc::new(AtomicBool::new(false)),
            last_used: Instant::now(),
        })
    }

    fn shrink_idle_slots(&mut self, now: Instant) -> usize {
        shrink_idle_slots_with(
            &mut self.slots,
            &mut self.last_slot,
            &mut self.next_slot,
            IDLE_SHRINK_KEEP,
            |slot| {
                !slot.is_busy()
                    && Arc::strong_count(&slot.res) == 1
                    && now.saturating_duration_since(slot.last_used) >= IDLE_SLOT_TTL
            },
        )
    }

    fn inflight(&self) -> usize {
        self.shared_inflight.load(Ordering::Relaxed)
    }

    fn inflight_handle(&self) -> Arc<AtomicUsize> {
        Arc::clone(&self.shared_inflight)
    }

    fn max_slots(&self) -> usize {
        MAX_SLOTS
    }

    /// 把刚解码出的 `AVFrame (AV_PIX_FMT_VULKAN)` 拷贝进空槽位并导出为 `DmaBufFrame`。
    ///
    /// 拷贝与 `vkWaitForFences` 在此处完成：返回后调用方即可立即归还 `AVFrame` 给 FFmpeg DPB，
    /// 下游合成器持有的是我们自己的 `ExportSlot` 而非解码表面。
    unsafe fn copy_and_export(
        &mut self,
        av_frame: *mut ffi::AvFrame,
    ) -> Result<DmaBufFrame, VaapiError> {
        if self.poisoned {
            return Err(VaapiError::Ffmpeg("Vulkan 导出池已失效（等待重建）".into()));
        }
        // SAFETY: `av_frame` 为有效的 `AV_PIX_FMT_VULKAN` 帧。
        let (width, height, hw_frames_ref, vk_frame_ptr) = unsafe {
            (
                u32::try_from((*av_frame).width).unwrap_or(0),
                u32::try_from((*av_frame).height).unwrap_or(0),
                ffi::frame_hw_frames_ctx(av_frame),
                (*av_frame).data[0].cast::<u8>(),
            )
        };
        if width == 0 || height == 0 || hw_frames_ref.is_null() || vk_frame_ptr.is_null() {
            return Err(VaapiError::Unsupported(
                "Vulkan 解码帧缺少 hw_frames_ctx 或图像".into(),
            ));
        }
        // SAFETY: 核对 `sw_format == NV12`，否则下游无对应路径。
        let (hw_frames_ctx, sw_format, lock_frame, unlock_frame) = unsafe {
            let ctx = (*hw_frames_ref).data;
            if ctx.is_null() {
                return Err(VaapiError::Ffmpeg("hw_frames_ctx->data 为空".into()));
            }
            let sw = std::ptr::read_unaligned(
                ctx.add(ffi::vk_offsets::AVHWFRAMES_CTX_SW_FORMAT)
                    .cast::<c_int>(),
            );
            let vk_frames = std::ptr::read_unaligned(
                ctx.add(ffi::vk_offsets::AVHWFRAMES_CTX_HWCTX)
                    .cast::<*const u8>(),
            );
            if vk_frames.is_null() {
                return Err(VaapiError::Ffmpeg("AVVulkanFramesContext 为空".into()));
            }
            let l_ptr = std::ptr::read_unaligned(
                vk_frames
                    .add(ffi::vk_offsets::FRAMES_LOCK_FRAME)
                    .cast::<*const c_void>(),
            );
            let u_ptr = std::ptr::read_unaligned(
                vk_frames
                    .add(ffi::vk_offsets::FRAMES_UNLOCK_FRAME)
                    .cast::<*const c_void>(),
            );
            let lock_fn = (!l_ptr.is_null())
                .then(|| std::mem::transmute::<*const c_void, LockFrameFn>(l_ptr));
            let unlock_fn = (!u_ptr.is_null())
                .then(|| std::mem::transmute::<*const c_void, LockFrameFn>(u_ptr));
            (ctx.cast::<c_void>(), sw, lock_fn, unlock_fn)
        };
        if sw_format != ffi::AV_PIX_FMT_NV12 {
            return Err(VaapiError::Unsupported(format!(
                "Vulkan 解码输出像素格式暂不支持: {} (期望 nv12)",
                ffi::pix_fmt_name(sw_format)
            )));
        }

        let (width, height) = self.ensure_slots(width, height)?;
        // 优先复用最小空闲槽位，使双缓冲稳态稳定命中前 2 槽，波峰扩张出的多余槽位可自然闲置并被回收。
        let free = (0..self.slots.len()).find(|&idx| !self.slots[idx].is_busy());
        let slot_idx = match free {
            Some(idx) => idx,
            None if self.slots.len() < MAX_SLOTS => {
                let slot = self.allocate_slot(width, height)?;
                self.slots.push(slot);
                self.slots.len() - 1
            }
            None => return Err(VaapiError::Busy),
        };

        struct FrameLockGuard {
            ctx: *mut c_void,
            vkf: *mut c_void,
            unlock: Option<LockFrameFn>,
        }
        impl Drop for FrameLockGuard {
            fn drop(&mut self) {
                if let Some(u) = self.unlock {
                    unsafe { u(self.ctx, self.vkf) };
                }
            }
        }
        if let Some(l) = lock_frame {
            unsafe { l(hw_frames_ctx, vk_frame_ptr.cast::<c_void>()) };
        }
        let _frame_lock = FrameLockGuard {
            ctx: hw_frames_ctx,
            vkf: vk_frame_ptr.cast::<c_void>(),
            unlock: unlock_frame,
        };

        // 读取 AVVkFrame 图像、布局与 timeline semaphore。
        let (img0, img1, layout0, layout1, access0, access1, sem0, sem1, sem_val0, sem_val1) = unsafe {
            let imgs = std::ptr::read_unaligned(
                vk_frame_ptr
                    .add(ffi::vk_offsets::FRAME_IMG)
                    .cast::<[VkImage; 4]>(),
            );
            let layouts = std::ptr::read_unaligned(
                vk_frame_ptr
                    .add(ffi::vk_offsets::FRAME_LAYOUT)
                    .cast::<[u32; 4]>(),
            );
            let accesses = std::ptr::read_unaligned(
                vk_frame_ptr
                    .add(ffi::vk_offsets::FRAME_ACCESS)
                    .cast::<[u64; 4]>(),
            );
            let sems = std::ptr::read_unaligned(
                vk_frame_ptr
                    .add(ffi::vk_offsets::FRAME_SEM)
                    .cast::<[VkSemaphore; 4]>(),
            );
            let vals = std::ptr::read_unaligned(
                vk_frame_ptr
                    .add(ffi::vk_offsets::FRAME_SEM_VALUE)
                    .cast::<[u64; 4]>(),
            );
            (
                imgs[0],
                imgs[1],
                layouts[0],
                layouts[1],
                accesses[0],
                accesses[1],
                sems[0],
                sems[1],
                vals[0],
                vals[1],
            )
        };
        if img0.is_null() {
            return Err(VaapiError::Ffmpeg("AVVkFrame::img[0] 为空".into()));
        }
        let two_images = !img1.is_null();
        let src_y = img0;
        let src_uv = if two_images { img1 } else { img0 };
        let dst_img = self.slots[slot_idx].res.image;
        let dst_old_layout = if self.slots[slot_idx].initialized {
            VK_IMAGE_LAYOUT_GENERAL
        } else {
            VK_IMAGE_LAYOUT_UNDEFINED
        };

        unsafe {
            let rc = (self.vk.reset_command_pool)(self.device, self.command_pool, 0);
            if rc != VK_SUCCESS {
                return Err(VaapiError::Ffmpeg(format!(
                    "vkResetCommandPool 失败 ({rc})"
                )));
            }
            let begin = VkCommandBufferBeginInfo {
                s_type: VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
                p_next: std::ptr::null(),
                flags: VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
                p_inheritance_info: std::ptr::null(),
            };
            let rc = (self.vk.begin_command_buffer)(self.command_buffer, &raw const begin);
            if rc != VK_SUCCESS {
                return Err(VaapiError::Ffmpeg(format!(
                    "vkBeginCommandBuffer 失败 ({rc})"
                )));
            }

            let full_color = VkImageSubresourceRange {
                aspect_mask: VK_IMAGE_ASPECT_COLOR_BIT,
                base_mip_level: 0,
                level_count: 1,
                base_array_layer: 0,
                layer_count: 1,
            };
            let mut pre_barriers = [
                VkImageMemoryBarrier2 {
                    s_type: VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
                    p_next: std::ptr::null(),
                    src_stage_mask: VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                    src_access_mask: access0,
                    dst_stage_mask: VK_PIPELINE_STAGE_2_COPY_BIT,
                    dst_access_mask: VK_ACCESS_2_TRANSFER_READ_BIT,
                    old_layout: layout0,
                    new_layout: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                    src_queue_family_index: VK_QUEUE_FAMILY_IGNORED,
                    dst_queue_family_index: VK_QUEUE_FAMILY_IGNORED,
                    image: src_y,
                    subresource_range: full_color,
                },
                VkImageMemoryBarrier2 {
                    s_type: VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
                    p_next: std::ptr::null(),
                    src_stage_mask: VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                    src_access_mask: VK_ACCESS_2_NONE,
                    dst_stage_mask: VK_PIPELINE_STAGE_2_COPY_BIT,
                    dst_access_mask: VK_ACCESS_2_TRANSFER_WRITE_BIT,
                    old_layout: dst_old_layout,
                    new_layout: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                    src_queue_family_index: VK_QUEUE_FAMILY_IGNORED,
                    dst_queue_family_index: VK_QUEUE_FAMILY_IGNORED,
                    image: dst_img,
                    subresource_range: full_color,
                },
                VkImageMemoryBarrier2 {
                    s_type: VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
                    p_next: std::ptr::null(),
                    src_stage_mask: VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                    src_access_mask: access1,
                    dst_stage_mask: VK_PIPELINE_STAGE_2_COPY_BIT,
                    dst_access_mask: VK_ACCESS_2_TRANSFER_READ_BIT,
                    old_layout: layout1,
                    new_layout: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                    src_queue_family_index: VK_QUEUE_FAMILY_IGNORED,
                    dst_queue_family_index: VK_QUEUE_FAMILY_IGNORED,
                    image: src_uv,
                    subresource_range: full_color,
                },
            ];
            let pre_dep = VkDependencyInfo {
                s_type: VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
                p_next: std::ptr::null(),
                dependency_flags: 0,
                memory_barrier_count: 0,
                p_memory_barriers: std::ptr::null(),
                buffer_memory_barrier_count: 0,
                p_buffer_memory_barriers: std::ptr::null(),
                image_memory_barrier_count: if two_images { 3 } else { 2 },
                p_image_memory_barriers: pre_barriers.as_mut_ptr(),
            };
            (self.vk.cmd_pipeline_barrier2)(self.command_buffer, &raw const pre_dep);

            let y_copy = VkImageCopy {
                src_subresource: VkImageSubresourceLayers {
                    aspect_mask: if two_images {
                        VK_IMAGE_ASPECT_COLOR_BIT
                    } else {
                        VK_IMAGE_ASPECT_PLANE_0_BIT
                    },
                    mip_level: 0,
                    base_array_layer: 0,
                    layer_count: 1,
                },
                src_offset: VkOffset3D::default(),
                dst_subresource: VkImageSubresourceLayers {
                    aspect_mask: VK_IMAGE_ASPECT_PLANE_0_BIT,
                    mip_level: 0,
                    base_array_layer: 0,
                    layer_count: 1,
                },
                dst_offset: VkOffset3D::default(),
                extent: VkExtent3D {
                    width,
                    height,
                    depth: 1,
                },
            };
            let uv_copy = VkImageCopy {
                src_subresource: VkImageSubresourceLayers {
                    aspect_mask: if two_images {
                        VK_IMAGE_ASPECT_COLOR_BIT
                    } else {
                        VK_IMAGE_ASPECT_PLANE_1_BIT
                    },
                    mip_level: 0,
                    base_array_layer: 0,
                    layer_count: 1,
                },
                src_offset: VkOffset3D::default(),
                dst_subresource: VkImageSubresourceLayers {
                    aspect_mask: VK_IMAGE_ASPECT_PLANE_1_BIT,
                    mip_level: 0,
                    base_array_layer: 0,
                    layer_count: 1,
                },
                dst_offset: VkOffset3D::default(),
                extent: VkExtent3D {
                    width: (width / 2).max(1),
                    height: (height / 2).max(1),
                    depth: 1,
                },
            };
            (self.vk.cmd_copy_image)(
                self.command_buffer,
                src_y,
                VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                dst_img,
                VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                1,
                &raw const y_copy,
            );
            (self.vk.cmd_copy_image)(
                self.command_buffer,
                src_uv,
                VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                dst_img,
                VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                1,
                &raw const uv_copy,
            );

            let post_barrier = VkImageMemoryBarrier2 {
                s_type: VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
                p_next: std::ptr::null(),
                src_stage_mask: VK_PIPELINE_STAGE_2_COPY_BIT,
                src_access_mask: VK_ACCESS_2_TRANSFER_WRITE_BIT,
                dst_stage_mask: VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                dst_access_mask: VK_ACCESS_2_MEMORY_READ_BIT,
                old_layout: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                new_layout: VK_IMAGE_LAYOUT_GENERAL,
                src_queue_family_index: VK_QUEUE_FAMILY_IGNORED,
                dst_queue_family_index: VK_QUEUE_FAMILY_IGNORED,
                image: dst_img,
                subresource_range: full_color,
            };
            let post_dep = VkDependencyInfo {
                s_type: VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
                p_next: std::ptr::null(),
                dependency_flags: 0,
                memory_barrier_count: 0,
                p_memory_barriers: std::ptr::null(),
                buffer_memory_barrier_count: 0,
                p_buffer_memory_barriers: std::ptr::null(),
                image_memory_barrier_count: 1,
                p_image_memory_barriers: &raw const post_barrier,
            };
            (self.vk.cmd_pipeline_barrier2)(self.command_buffer, &raw const post_dep);

            let rc = (self.vk.end_command_buffer)(self.command_buffer);
            if rc != VK_SUCCESS {
                return Err(VaapiError::Ffmpeg(format!(
                    "vkEndCommandBuffer 失败 ({rc})"
                )));
            }
            let rc = (self.vk.reset_fences)(self.device, 1, &raw const self.fence);
            if rc != VK_SUCCESS {
                return Err(VaapiError::Ffmpeg(format!("vkResetFences 失败 ({rc})")));
            }

            let mut waits: Vec<VkSemaphoreSubmitInfo> = Vec::with_capacity(2);
            let mut signals: Vec<VkSemaphoreSubmitInfo> = Vec::with_capacity(2);
            if !sem0.is_null() {
                waits.push(VkSemaphoreSubmitInfo {
                    s_type: VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
                    p_next: std::ptr::null(),
                    semaphore: sem0,
                    value: sem_val0,
                    stage_mask: VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                    device_index: 0,
                });
                signals.push(VkSemaphoreSubmitInfo {
                    s_type: VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
                    p_next: std::ptr::null(),
                    semaphore: sem0,
                    value: sem_val0.saturating_add(1),
                    stage_mask: VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                    device_index: 0,
                });
            }
            if two_images && !sem1.is_null() && sem1 != sem0 {
                waits.push(VkSemaphoreSubmitInfo {
                    s_type: VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
                    p_next: std::ptr::null(),
                    semaphore: sem1,
                    value: sem_val1,
                    stage_mask: VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                    device_index: 0,
                });
                signals.push(VkSemaphoreSubmitInfo {
                    s_type: VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
                    p_next: std::ptr::null(),
                    semaphore: sem1,
                    value: sem_val1.saturating_add(1),
                    stage_mask: VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                    device_index: 0,
                });
            }
            let cmd_submit = VkCommandBufferSubmitInfo {
                s_type: VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO,
                p_next: std::ptr::null(),
                command_buffer: self.command_buffer,
                device_mask: 0,
            };
            let submit = VkSubmitInfo2 {
                s_type: VK_STRUCTURE_TYPE_SUBMIT_INFO_2,
                p_next: std::ptr::null(),
                flags: 0,
                wait_semaphore_info_count: waits.len() as u32,
                p_wait_semaphore_infos: waits.as_ptr(),
                command_buffer_info_count: 1,
                p_command_buffer_infos: &raw const cmd_submit,
                signal_semaphore_info_count: signals.len() as u32,
                p_signal_semaphore_infos: signals.as_ptr(),
            };
            let sub_rc = {
                if let Some(lock_q) = self.lock_queue {
                    lock_q(self.hw_device_ctx, self.queue_family, 0);
                }
                let sub_rc = (self.vk.queue_submit2)(self.queue, 1, &raw const submit, self.fence);
                if let Some(unlock_q) = self.unlock_queue {
                    unlock_q(self.hw_device_ctx, self.queue_family, 0);
                }
                sub_rc
            };
            self.finish_or_poison(sub_rc, "vkQueueSubmit2")?;

            // 更新 AVVkFrame 状态再解锁：告知 FFmpeg 布局与新 semaphore 值。
            let layout_arr = vk_frame_ptr
                .add(ffi::vk_offsets::FRAME_LAYOUT)
                .cast::<u32>();
            let access_arr = vk_frame_ptr
                .add(ffi::vk_offsets::FRAME_ACCESS)
                .cast::<u64>();
            let val_arr = vk_frame_ptr
                .add(ffi::vk_offsets::FRAME_SEM_VALUE)
                .cast::<u64>();
            layout_arr.write_unaligned(VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
            access_arr.write_unaligned(VK_ACCESS_2_TRANSFER_READ_BIT);
            if !sem0.is_null() {
                val_arr.write_unaligned(sem_val0.saturating_add(1));
            }
            if two_images {
                layout_arr
                    .add(1)
                    .write_unaligned(VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
                access_arr
                    .add(1)
                    .write_unaligned(VK_ACCESS_2_TRANSFER_READ_BIT);
                if !sem1.is_null() {
                    let next_val = if sem1 == sem0 {
                        sem_val0.saturating_add(1)
                    } else {
                        sem_val1.saturating_add(1)
                    };
                    val_arr.add(1).write_unaligned(next_val);
                }
            }
        }

        // 先解除帧锁再等 fence，随后立刻返回（NV12 像素已就绪、可直接交给合成器或 EGL）。
        drop(_frame_lock);
        let wait_rc = unsafe {
            (self.vk.wait_for_fences)(self.device, 1, &raw const self.fence, 1, FENCE_TIMEOUT_NS)
        };
        self.finish_or_poison(wait_rc, "vkWaitForFences")?;

        let now = Instant::now();
        self.slots[slot_idx].initialized = true;
        self.slots[slot_idx].in_use.store(true, Ordering::Release);
        self.slots[slot_idx].last_used = now;
        self.shared_inflight.fetch_add(1, Ordering::Release);
        self.last_slot = Some(slot_idx);
        let shrunk = self.shrink_idle_slots(now);
        if shrunk > 0 {
            tracing::debug!(
                shrunk,
                slots = self.slots.len(),
                "已回收闲置 Vulkan DMA-BUF 导出槽位"
            );
        }
        let slot_idx = self.last_slot.unwrap_or(slot_idx);
        self.next_slot = (slot_idx + 1) % self.slots.len();

        let slot = &self.slots[slot_idx];
        let keepalive = FrameKeepalive::new(SlotGuard {
            _res: Arc::clone(&slot.res),
            slot_in_use: Arc::clone(&slot.in_use),
            total_inflight: Arc::clone(&self.shared_inflight),
        });
        Ok(DmaBufFrame {
            width,
            height,
            stride: slot.strides[0],
            format: PixelFormat::Nv12,
            fourcc: DRM_FORMAT_NV12,
            modifier: slot.modifier,
            fds: vec![Arc::clone(&slot.fd)],
            object_index: [0, 0, 0, 0],
            strides: slot.strides,
            offsets: slot.offsets,
            keepalive: Some(keepalive),
        })
    }

    /// 暂停卸载或诊断探针时按需从最后一个已写好的输出槽回读 NV12 并转为顶到下的 `RGBA8888`。
    fn readback_last_rgba(&mut self) -> Result<(u32, u32, Vec<u8>), VaapiError> {
        let started = Instant::now();
        if self.poisoned {
            return Err(VaapiError::Ffmpeg("Vulkan 导出池已失效（等待重建）".into()));
        }
        let Some(slot_idx) = self.last_slot else {
            return Err(VaapiError::Unsupported("尚未产出任何 Vulkan 视频帧".into()));
        };
        let w = self.width;
        let h = self.height;
        if w == 0 || h == 0 {
            return Err(VaapiError::Unsupported("Vulkan 输出尺寸为空".into()));
        }
        let y_bytes = (w as usize) * (h as usize);
        let cw = (w / 2).max(1);
        let ch = (h / 2).max(1);
        let uv_bytes = (cw as usize) * 2 * (ch as usize);
        let total = (y_bytes + uv_bytes) as u64;
        let src_img = self.slots[slot_idx].res.image;

        let buf_info = VkBufferCreateInfo {
            s_type: VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
            p_next: std::ptr::null(),
            flags: 0,
            size: total,
            usage: VK_BUFFER_USAGE_TRANSFER_DST_BIT,
            sharing_mode: VK_SHARING_MODE_EXCLUSIVE,
            queue_family_index_count: 0,
            p_queue_family_indices: std::ptr::null(),
        };
        let mut staging: VkBuffer = VK_NULL_HANDLE;
        let rc = unsafe {
            (self.vk.create_buffer)(
                self.device,
                &raw const buf_info,
                std::ptr::null(),
                &raw mut staging,
            )
        };
        if rc != VK_SUCCESS || staging.is_null() {
            return Err(VaapiError::Ffmpeg(format!("vkCreateBuffer 失败 ({rc})")));
        }

        struct StagingGuard {
            vk: Arc<VkDeviceDispatch>,
            device: VkDevice,
            buffer: VkBuffer,
            memory: VkDeviceMemory,
        }
        impl Drop for StagingGuard {
            fn drop(&mut self) {
                unsafe {
                    if !self.buffer.is_null() {
                        (self.vk.destroy_buffer)(self.device, self.buffer, std::ptr::null());
                    }
                    if !self.memory.is_null() {
                        (self.vk.free_memory)(self.device, self.memory, std::ptr::null());
                    }
                }
            }
        }
        let mut guard = StagingGuard {
            vk: Arc::clone(&self.vk),
            device: self.device,
            buffer: staging,
            memory: VK_NULL_HANDLE,
        };

        let mut reqs = VkMemoryRequirements::default();
        unsafe { (self.vk.get_buffer_memory_requirements)(self.device, staging, &raw mut reqs) };
        let Some(mem_idx) = self.find_memory_type(
            reqs.memory_type_bits,
            VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT
                | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT
                | VK_MEMORY_PROPERTY_HOST_CACHED_BIT,
            VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT,
        ) else {
            return Err(VaapiError::Unsupported(
                "找不到 host-visible staging 内存".into(),
            ));
        };
        let host_cached = (self.mem_props.memory_types[mem_idx as usize].property_flags
            & VK_MEMORY_PROPERTY_HOST_CACHED_BIT)
            != 0;
        let alloc = VkMemoryAllocateInfo {
            s_type: VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
            p_next: std::ptr::null(),
            allocation_size: reqs.size,
            memory_type_index: mem_idx,
        };
        let mut staging_mem: VkDeviceMemory = VK_NULL_HANDLE;
        let rc = unsafe {
            (self.vk.allocate_memory)(
                self.device,
                &raw const alloc,
                std::ptr::null(),
                &raw mut staging_mem,
            )
        };
        if rc != VK_SUCCESS || staging_mem.is_null() {
            return Err(VaapiError::Ffmpeg(format!(
                "vkAllocateMemory staging 失败 ({rc})"
            )));
        }
        guard.memory = staging_mem;
        let rc = unsafe { (self.vk.bind_buffer_memory)(self.device, staging, staging_mem, 0) };
        if rc != VK_SUCCESS {
            return Err(VaapiError::Ffmpeg(format!(
                "vkBindBufferMemory 失败 ({rc})"
            )));
        }

        unsafe {
            let rc = (self.vk.reset_command_pool)(self.device, self.command_pool, 0);
            if rc != VK_SUCCESS {
                return Err(VaapiError::Ffmpeg(format!(
                    "vkResetCommandPool 失败 ({rc})"
                )));
            }
            let begin = VkCommandBufferBeginInfo {
                s_type: VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
                p_next: std::ptr::null(),
                flags: VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
                p_inheritance_info: std::ptr::null(),
            };
            let rc = (self.vk.begin_command_buffer)(self.command_buffer, &raw const begin);
            if rc != VK_SUCCESS {
                return Err(VaapiError::Ffmpeg(format!(
                    "vkBeginCommandBuffer 失败 ({rc})"
                )));
            }
            let range = VkImageSubresourceRange {
                aspect_mask: VK_IMAGE_ASPECT_COLOR_BIT,
                base_mip_level: 0,
                level_count: 1,
                base_array_layer: 0,
                layer_count: 1,
            };
            let to_src = VkImageMemoryBarrier2 {
                s_type: VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
                p_next: std::ptr::null(),
                src_stage_mask: VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                src_access_mask: VK_ACCESS_2_MEMORY_READ_BIT,
                dst_stage_mask: VK_PIPELINE_STAGE_2_COPY_BIT,
                dst_access_mask: VK_ACCESS_2_TRANSFER_READ_BIT,
                old_layout: VK_IMAGE_LAYOUT_GENERAL,
                new_layout: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                src_queue_family_index: VK_QUEUE_FAMILY_IGNORED,
                dst_queue_family_index: VK_QUEUE_FAMILY_IGNORED,
                image: src_img,
                subresource_range: range,
            };
            let dep1 = VkDependencyInfo {
                s_type: VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
                p_next: std::ptr::null(),
                dependency_flags: 0,
                memory_barrier_count: 0,
                p_memory_barriers: std::ptr::null(),
                buffer_memory_barrier_count: 0,
                p_buffer_memory_barriers: std::ptr::null(),
                image_memory_barrier_count: 1,
                p_image_memory_barriers: &raw const to_src,
            };
            (self.vk.cmd_pipeline_barrier2)(self.command_buffer, &raw const dep1);

            let regions = [
                VkBufferImageCopy {
                    buffer_offset: 0,
                    buffer_row_length: 0,
                    buffer_image_height: 0,
                    image_subresource: VkImageSubresourceLayers {
                        aspect_mask: VK_IMAGE_ASPECT_PLANE_0_BIT,
                        mip_level: 0,
                        base_array_layer: 0,
                        layer_count: 1,
                    },
                    image_offset: VkOffset3D::default(),
                    image_extent: VkExtent3D {
                        width: w,
                        height: h,
                        depth: 1,
                    },
                },
                VkBufferImageCopy {
                    buffer_offset: y_bytes as u64,
                    buffer_row_length: 0,
                    buffer_image_height: 0,
                    image_subresource: VkImageSubresourceLayers {
                        aspect_mask: VK_IMAGE_ASPECT_PLANE_1_BIT,
                        mip_level: 0,
                        base_array_layer: 0,
                        layer_count: 1,
                    },
                    image_offset: VkOffset3D::default(),
                    image_extent: VkExtent3D {
                        width: cw,
                        height: ch,
                        depth: 1,
                    },
                },
            ];
            (self.vk.cmd_copy_image_to_buffer)(
                self.command_buffer,
                src_img,
                VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                staging,
                2,
                regions.as_ptr(),
            );

            let back_gen = VkImageMemoryBarrier2 {
                s_type: VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
                p_next: std::ptr::null(),
                src_stage_mask: VK_PIPELINE_STAGE_2_COPY_BIT,
                src_access_mask: VK_ACCESS_2_TRANSFER_READ_BIT,
                dst_stage_mask: VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                dst_access_mask: VK_ACCESS_2_MEMORY_READ_BIT,
                old_layout: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                new_layout: VK_IMAGE_LAYOUT_GENERAL,
                src_queue_family_index: VK_QUEUE_FAMILY_IGNORED,
                dst_queue_family_index: VK_QUEUE_FAMILY_IGNORED,
                image: src_img,
                subresource_range: range,
            };
            let dep2 = VkDependencyInfo {
                s_type: VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
                p_next: std::ptr::null(),
                dependency_flags: 0,
                memory_barrier_count: 0,
                p_memory_barriers: std::ptr::null(),
                buffer_memory_barrier_count: 0,
                p_buffer_memory_barriers: std::ptr::null(),
                image_memory_barrier_count: 1,
                p_image_memory_barriers: &raw const back_gen,
            };
            (self.vk.cmd_pipeline_barrier2)(self.command_buffer, &raw const dep2);

            let rc = (self.vk.end_command_buffer)(self.command_buffer);
            if rc != VK_SUCCESS {
                return Err(VaapiError::Ffmpeg(format!(
                    "vkEndCommandBuffer 失败 ({rc})"
                )));
            }
            let rc = (self.vk.reset_fences)(self.device, 1, &raw const self.fence);
            if rc != VK_SUCCESS {
                return Err(VaapiError::Ffmpeg(format!("vkResetFences 失败 ({rc})")));
            }
            let cmd_sub = VkCommandBufferSubmitInfo {
                s_type: VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO,
                p_next: std::ptr::null(),
                command_buffer: self.command_buffer,
                device_mask: 0,
            };
            let submit = VkSubmitInfo2 {
                s_type: VK_STRUCTURE_TYPE_SUBMIT_INFO_2,
                p_next: std::ptr::null(),
                flags: 0,
                wait_semaphore_info_count: 0,
                p_wait_semaphore_infos: std::ptr::null(),
                command_buffer_info_count: 1,
                p_command_buffer_infos: &raw const cmd_sub,
                signal_semaphore_info_count: 0,
                p_signal_semaphore_infos: std::ptr::null(),
            };
            let sub_rc = {
                if let Some(lock_q) = self.lock_queue {
                    lock_q(self.hw_device_ctx, self.queue_family, 0);
                }
                let sub_rc = (self.vk.queue_submit2)(self.queue, 1, &raw const submit, self.fence);
                if let Some(unlock_q) = self.unlock_queue {
                    unlock_q(self.hw_device_ctx, self.queue_family, 0);
                }
                sub_rc
            };
            self.finish_or_poison(sub_rc, "vkQueueSubmit2")?;
            let wait_rc = (self.vk.wait_for_fences)(
                self.device,
                1,
                &raw const self.fence,
                1,
                FENCE_TIMEOUT_NS,
            );
            self.finish_or_poison(wait_rc, "vkWaitForFences")?;
        }

        let mut mapped: *mut c_void = std::ptr::null_mut();
        let rc =
            unsafe { (self.vk.map_memory)(self.device, staging_mem, 0, total, 0, &raw mut mapped) };
        if rc != VK_SUCCESS || mapped.is_null() {
            return Err(VaapiError::Ffmpeg(format!("vkMapMemory 失败 ({rc})")));
        }
        // SAFETY: `total` 字节在 fence 完成后已经由 GPU 写入 staging 内存。
        let bytes = unsafe { std::slice::from_raw_parts(mapped.cast::<u8>(), total as usize) };
        let rgba = if host_cached {
            let rgba = nv12_to_rgba_bt709(&bytes[..y_bytes], &bytes[y_bytes..], w, h);
            unsafe { (self.vk.unmap_memory)(self.device, staging_mem) };
            rgba
        } else {
            // 降级兜底：若驱动未提供 HOST_CACHED，先顺序块拷贝到常规内存，避免逐像素读 WC BAR 暴跌到秒级。
            let staged = bytes.to_vec();
            unsafe { (self.vk.unmap_memory)(self.device, staging_mem) };
            nv12_to_rgba_bt709(&staged[..y_bytes], &staged[y_bytes..], w, h)
        };
        tracing::debug!(
            width = w,
            height = h,
            host_cached,
            elapsed_ms = started.elapsed().as_millis() as u64,
            "Vulkan 导出槽位回读完成"
        );
        Ok((w, h, rgba))
    }
}

impl Drop for VulkanExportPool {
    fn drop(&mut self) {
        self.slots.clear();
        unsafe {
            if !self.fence.is_null() {
                (self.vk.destroy_fence)(self.device, self.fence, std::ptr::null());
            }
            if !self.command_pool.is_null() {
                (self.vk.destroy_command_pool)(self.device, self.command_pool, std::ptr::null());
            }
        }
    }
}

/// CPU 端 NV12 → RGBA8888 (BT.709 limited-range)，仅在暂停快照 / 诊断 `--ppm` 时调用。
pub(crate) fn nv12_to_rgba_bt709(
    y_plane: &[u8],
    uv_plane: &[u8],
    width: u32,
    height: u32,
) -> Vec<u8> {
    let w = width as usize;
    let h = height as usize;
    let uv_stride = ((width / 2).max(1) * 2) as usize;
    let mut out = vec![0u8; w * h * 4];
    let pairs = w / 2;
    let odd = (w & 1) == 1;
    let write_pixel = |y_sample: u8, rv: f32, guv: f32, bu: f32, dst_px: &mut [u8]| {
        let y = (f32::from(y_sample) - 16.0).max(0.0) * 1.164_383_6;
        dst_px[0] = (y + rv).round().clamp(0.0, 255.0) as u8;
        dst_px[1] = (y - guv).round().clamp(0.0, 255.0) as u8;
        dst_px[2] = (y + bu).round().clamp(0.0, 255.0) as u8;
        dst_px[3] = 255;
    };
    for py in 0..h {
        let y_row = &y_plane[py * w..(py + 1) * w];
        let uv_row = &uv_plane[(py / 2) * uv_stride..((py / 2) + 1) * uv_stride];
        let dst_row = &mut out[py * w * 4..(py + 1) * w * 4];
        for pair in 0..pairs {
            let uv_idx = pair * 2;
            let u = f32::from(uv_row[uv_idx]) - 128.0;
            let v = f32::from(uv_row[uv_idx + 1]) - 128.0;
            let rv = 1.792_741 * v;
            let guv = 0.213_249 * u + 0.532_909 * v;
            let bu = 2.112_402 * u;
            let y_idx = pair * 2;
            let dst_idx = pair * 8;
            write_pixel(
                y_row[y_idx],
                rv,
                guv,
                bu,
                &mut dst_row[dst_idx..dst_idx + 4],
            );
            write_pixel(
                y_row[y_idx + 1],
                rv,
                guv,
                bu,
                &mut dst_row[dst_idx + 4..dst_idx + 8],
            );
        }
        if odd {
            let uv_idx = (pairs * 2).min(uv_row.len().saturating_sub(2));
            let u = f32::from(uv_row[uv_idx]) - 128.0;
            let v = f32::from(uv_row[uv_idx + 1]) - 128.0;
            let rv = 1.792_741 * v;
            let guv = 0.213_249 * u + 0.532_909 * v;
            let bu = 2.112_402 * u;
            let dst_idx = pairs * 8;
            write_pixel(
                y_row[w - 1],
                rv,
                guv,
                bu,
                &mut dst_row[dst_idx..dst_idx + 4],
            );
        }
    }
    out
}

/// FFmpeg Vulkan Video 解码器 + DMA-BUF 导出管线。
pub struct VulkanDecoder {
    device_ref: *mut ffi::AvBufferRef,
    format: *mut ffi::AvFormatContext,
    codec: *mut ffi::AvCodecContext,
    packet: *mut ffi::AvPacket,
    scratch: *mut ffi::AvFrame,
    pool: VulkanExportPool,
    stream_index: c_int,
    time_base: f64,
    flushed: bool,
    width: u32,
    height: u32,
    source_fps: Option<f64>,
    codec_name: String,
}

// SAFETY: 解码器只在媒体/预读单线程上持有并推进；导出的 `DmaBufFrame::keepalive` 为线程安全 `Arc`。
unsafe impl Send for VulkanDecoder {}

/// [`VulkanDecoder::next_frame_with_horizon`] 的结果。
pub enum VulkanStep {
    /// 正常导出一帧。
    Frame { pts: Duration, frame: DmaBufFrame },
    /// 早于丢弃水位被跳过（未拷贝 DMA-BUF）。
    Skipped,
    /// 流结束。
    Ended,
}

impl VulkanDecoder {
    /// 打开一条 Vulkan Video 解码与 DMA-BUF 导出管线。
    pub fn open(
        path: &Path,
        render_node: &Path,
        accepted_nv12_mods: &[u64],
    ) -> Result<Self, VaapiError> {
        let format = open_avformat_fast(path)?;
        // 先找流并确认解码器支持 `AV_PIX_FMT_VULKAN`，再初始化共享 Vulkan 设备。
        let mut codec_ptr: *const ffi::AvCodec = std::ptr::null();
        let stream_index = unsafe {
            ffi::av_find_best_stream(
                format,
                ffi::AVMEDIA_TYPE_VIDEO,
                -1,
                -1,
                &raw mut codec_ptr,
                0,
            )
        };
        if stream_index < 0 || codec_ptr.is_null() {
            let mut fmt = format;
            unsafe { ffi::avformat_close_input(&raw mut fmt) };
            return Err(VaapiError::Unsupported(format!(
                "找不到可解码的视频流：{}",
                path.display()
            )));
        }
        let stream = unsafe { *(*format).streams.offset(stream_index as isize) };
        if stream.is_null() {
            let mut fmt = format;
            unsafe { ffi::avformat_close_input(&raw mut fmt) };
            return Err(VaapiError::Unsupported("视频流指针为空".into()));
        }
        let (parameters, time_base_r) = unsafe { ((*stream).codecpar, (*stream).time_base) };
        if parameters.is_null() || time_base_r.num <= 0 || time_base_r.den <= 0 {
            let mut fmt = format;
            unsafe { ffi::avformat_close_input(&raw mut fmt) };
            return Err(VaapiError::Unsupported(
                "视频流缺少有效编码参数或时基".into(),
            ));
        }
        let (width_i, height_i) = unsafe { ((*parameters).width, (*parameters).height) };
        if width_i <= 0 || height_i <= 0 {
            let mut fmt = format;
            unsafe { ffi::avformat_close_input(&raw mut fmt) };
            return Err(VaapiError::Unsupported(format!(
                "视频尺寸非法：{width_i}x{height_i}"
            )));
        }
        let src_pix_fmt = unsafe { ffi::codecpar_pix_fmt(parameters) };
        if ffi::is_ten_bit_pix_fmt(src_pix_fmt) {
            let mut fmt = format;
            unsafe { ffi::avformat_close_input(&raw mut fmt) };
            return Err(VaapiError::Unsupported(format!(
                "该素材是 10bit（{}），当前只支持 8bit NV12",
                ffi::pix_fmt_name(src_pix_fmt)
            )));
        }
        let (codec_id, codec_name) = unsafe {
            let id = (*parameters).codec_id;
            let name = ffi::avcodec_get_name(id);
            let label = if name.is_null() {
                format!("id:{id}")
            } else {
                CStr::from_ptr(name).to_string_lossy().into_owned()
            };
            (id, label)
        };
        let Some(node_caps) = probe_node_caps(render_node) else {
            let mut fmt = format;
            unsafe { ffi::avformat_close_input(&raw mut fmt) };
            return Err(VaapiError::Unsupported(format!(
                "节点不支持 Vulkan Video + DMA-BUF: {}",
                render_node.display()
            )));
        };
        if !node_caps.supports_codec(codec_id) {
            let mut fmt = format;
            unsafe { ffi::avformat_close_input(&raw mut fmt) };
            return Err(VaapiError::Unsupported(format!(
                "Vulkan 节点 {} 不支持 {codec_name} 硬解，回退 VA-API",
                render_node.display()
            )));
        }
        let source_fps = unsafe { stream_frame_rate(stream) };

        let selected_codec =
            match unsafe { select_hw_decoder(codec_ptr, ffi::AV_PIX_FMT_VULKAN, "Vulkan") } {
                Ok(c) => c,
                Err(err) => {
                    let mut fmt = format;
                    unsafe { ffi::avformat_close_input(&raw mut fmt) };
                    return Err(err);
                }
            };

        let stage = Instant::now();
        let device_ref = match shared_vulkan_device(render_node) {
            Ok(r) => r,
            Err(err) => {
                let mut fmt = format;
                unsafe { ffi::avformat_close_input(&raw mut fmt) };
                return Err(err);
            }
        };
        profile_stage("shared_vulkan_device", stage.elapsed());

        let pool =
            match unsafe { VulkanExportPool::new(render_node, device_ref, accepted_nv12_mods) } {
                Ok(pool) => pool,
                Err(err) => {
                    let mut tmp_dev = device_ref;
                    let mut fmt = format;
                    unsafe {
                        ffi::av_buffer_unref(&raw mut tmp_dev);
                        ffi::avformat_close_input(&raw mut fmt);
                    }
                    return Err(err);
                }
            };

        let codec = unsafe { ffi::avcodec_alloc_context3(selected_codec) };
        if codec.is_null() {
            let mut tmp_dev = device_ref;
            let mut fmt = format;
            unsafe {
                ffi::av_buffer_unref(&raw mut tmp_dev);
                ffi::avformat_close_input(&raw mut fmt);
            }
            return Err(VaapiError::Ffmpeg("avcodec_alloc_context3 失败".into()));
        }
        let mut decoder = Self {
            device_ref,
            format,
            codec,
            packet: std::ptr::null_mut(),
            scratch: std::ptr::null_mut(),
            pool,
            stream_index,
            time_base: f64::from(time_base_r.num) / f64::from(time_base_r.den),
            flushed: false,
            width: width_i as u32,
            height: height_i as u32,
            source_fps,
            codec_name,
        };
        let copied = unsafe { ffi::avcodec_parameters_to_context(decoder.codec, parameters) };
        if copied < 0 {
            return Err(VaapiError::Ffmpeg(format!(
                "复制编码参数失败：{}",
                ffi::av_error_text(copied)
            )));
        }
        unsafe { open_hw_codec(path, decoder.codec, decoder.device_ref)? };
        decoder.packet = unsafe { ffi::av_packet_alloc() };
        decoder.scratch = unsafe { ffi::av_frame_alloc() };
        if decoder.packet.is_null() || decoder.scratch.is_null() {
            return Err(VaapiError::Ffmpeg(
                "av_packet_alloc/av_frame_alloc 失败".into(),
            ));
        }
        Ok(decoder)
    }

    #[must_use]
    pub fn stream_info(&self) -> StreamInfo {
        StreamInfo {
            width: self.width,
            height: self.height,
            source_fps: self.source_fps,
        }
    }

    #[must_use]
    pub fn codec_name(&self) -> &str {
        &self.codec_name
    }

    #[must_use]
    pub fn inflight(&self) -> usize {
        self.pool.inflight()
    }

    #[must_use]
    pub fn inflight_handle(&self) -> Arc<AtomicUsize> {
        self.pool.inflight_handle()
    }

    #[must_use]
    pub fn max_slots(&self) -> usize {
        self.pool.max_slots()
    }

    pub fn seek_start(&mut self) -> Result<(), VaapiError> {
        let seeked = unsafe {
            ffi::av_seek_frame(self.format, self.stream_index, 0, ffi::AVSEEK_FLAG_BACKWARD)
        };
        if seeked < 0 {
            return Err(VaapiError::Ffmpeg(format!(
                "回到起点失败：{}",
                ffi::av_error_text(seeked)
            )));
        }
        unsafe { ffi::avcodec_flush_buffers(self.codec) };
        self.flushed = false;
        Ok(())
    }

    /// 抓最后一帧完整分辨率 RGBA（暂停快照 / 诊断探针）。
    pub fn readback_last_rgba(&mut self) -> Result<(u32, u32, Vec<u8>), VaapiError> {
        self.pool.readback_last_rgba()
    }

    /// 解码下一帧；若早于 `drop_horizon` 则不拷贝 DMA-BUF 直接返回 `VulkanStep::Skipped`。
    pub fn next_frame_with_horizon(
        &mut self,
        drop_before: Option<Duration>,
    ) -> Result<VulkanStep, VaapiError> {
        loop {
            let received = unsafe { ffi::avcodec_receive_frame(self.codec, self.scratch) };
            if received == 0 {
                let frame_format = unsafe { (*self.scratch).format };
                if frame_format != ffi::AV_PIX_FMT_VULKAN {
                    unsafe { ffi::av_frame_unref(self.scratch) };
                    return Err(VaapiError::Unsupported(format!(
                        "Vulkan 解码回落成软件帧（format={frame_format}，期望 VULKAN={}）",
                        ffi::AV_PIX_FMT_VULKAN
                    )));
                }
                let raw_pts = unsafe { (*self.scratch).pts };
                let pts = if raw_pts > 0 {
                    let secs = raw_pts as f64 * self.time_base;
                    if (0.0..1e12).contains(&secs) {
                        Duration::from_secs_f64(secs)
                    } else {
                        Duration::ZERO
                    }
                } else {
                    Duration::ZERO
                };
                if let Some(horizon) = drop_before
                    && pts < horizon
                {
                    unsafe { ffi::av_frame_unref(self.scratch) };
                    return Ok(VulkanStep::Skipped);
                }
                let exported = unsafe { self.pool.copy_and_export(self.scratch) };
                // 拷贝已由 fence 确认完成：立即 unref 归还 DPB 槽位给解码器。
                unsafe { ffi::av_frame_unref(self.scratch) };
                let frame = exported?;
                return Ok(VulkanStep::Frame { pts, frame });
            }
            if received == ffi::AVERROR_EOF {
                return Ok(VulkanStep::Ended);
            }
            if received != ffi::AVERROR_EAGAIN {
                return Err(VaapiError::Ffmpeg(format!(
                    "Vulkan 解码失败：{}",
                    ffi::av_error_text(received)
                )));
            }
            if self.flushed {
                return Ok(VulkanStep::Ended);
            }
            let read = unsafe { ffi::av_read_frame(self.format, self.packet) };
            if read < 0 {
                self.flushed = true;
                unsafe { ffi::avcodec_send_packet(self.codec, std::ptr::null()) };
                continue;
            }
            let packet_stream =
                unsafe { (*self.packet.cast::<ffi::AvPacketPrefix>()).stream_index };
            if packet_stream != self.stream_index {
                unsafe { ffi::av_packet_unref(self.packet) };
                continue;
            }
            let sent = unsafe { ffi::avcodec_send_packet(self.codec, self.packet) };
            unsafe { ffi::av_packet_unref(self.packet) };
            if sent < 0 && sent != ffi::AVERROR_EAGAIN {
                return Err(VaapiError::Ffmpeg(format!(
                    "Vulkan 送入解码器失败：{}",
                    ffi::av_error_text(sent)
                )));
            }
        }
    }
}

impl Drop for VulkanDecoder {
    fn drop(&mut self) {
        unsafe {
            if !self.scratch.is_null() {
                ffi::av_frame_free(&raw mut self.scratch);
            }
            if !self.packet.is_null() {
                ffi::av_packet_free(&raw mut self.packet);
            }
            if !self.codec.is_null() {
                ffi::avcodec_free_context(&raw mut self.codec);
            }
            if !self.device_ref.is_null() {
                ffi::av_buffer_unref(&raw mut self.device_ref);
            }
            if !self.format.is_null() {
                ffi::avformat_close_input(&raw mut self.format);
            }
        }
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used, clippy::expect_used)]
mod tests {
    use super::*;

    #[test]
    fn nv12_to_rgba_bt709_maps_gray_white_and_primary_colors() {
        // 限定范围 BT.709：(Y=16, U=128, V=128) → 黑；(Y=235, U=128, V=128) → 白。
        let y = vec![16, 16, 235, 235];
        let uv = vec![128, 128];
        let rgba = nv12_to_rgba_bt709(&y, &uv, 2, 2);
        assert_eq!(&rgba[0..4], &[0, 0, 0, 255]);
        assert_eq!(&rgba[8..12], &[255, 255, 255, 255]);

        // 奇数宽度（3×2）：不越界且尾像素正确输出。
        let y_odd = vec![16, 235, 235, 16, 235, 235];
        let uv_odd = vec![128, 128];
        let rgba_odd = nv12_to_rgba_bt709(&y_odd, &uv_odd, 3, 2);
        assert_eq!(rgba_odd.len(), 3 * 2 * 4);
        assert_eq!(&rgba_odd[0..4], &[0, 0, 0, 255]);
        assert_eq!(&rgba_odd[4..8], &[255, 255, 255, 255]);
        assert_eq!(&rgba_odd[8..12], &[255, 255, 255, 255]);
    }

    #[test]
    fn select_memory_type_prefers_host_cached_over_uncached_wc() {
        let host_wc = VkMemoryType {
            property_flags: VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT
                | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT,
            heap_index: 0,
        };
        let host_cached = VkMemoryType {
            property_flags: VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT
                | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT
                | VK_MEMORY_PROPERTY_HOST_CACHED_BIT,
            heap_index: 1,
        };
        let preferred = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT
            | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT
            | VK_MEMORY_PROPERTY_HOST_CACHED_BIT;
        let required = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;

        assert_eq!(
            select_memory_type(&[host_wc, host_cached], 0b11, preferred, required),
            Some(1)
        );
        assert_eq!(
            select_memory_type(&[host_wc], 0b1, preferred, required),
            Some(0)
        );
    }

    #[test]
    fn pick_nv12_modifiers_prefers_intersection_and_falls_back() {
        let dev = vec![
            Nv12ModifierSupport {
                modifier: 0x0300_0000_0060_6014,
                sampled: true,
            },
            Nv12ModifierSupport {
                modifier: 0,
                sampled: true,
            },
        ];
        assert_eq!(pick_nv12_modifiers(&dev, &[0, 0x1234]), vec![0]);
        assert_eq!(
            pick_nv12_modifiers(&dev, &[0x9999]),
            vec![0x0300_0000_0060_6014, 0]
        );
        assert_eq!(
            pick_nv12_modifiers(&dev, &[]),
            vec![0x0300_0000_0060_6014, 0]
        );
    }

    #[test]
    fn vk_structs_match_64bit_c_abi_sizes() {
        assert_eq!(std::mem::size_of::<VkExtent3D>(), 12);
        assert_eq!(std::mem::size_of::<VkOffset3D>(), 12);
        assert_eq!(std::mem::size_of::<VkMemoryType>(), 8);
        assert_eq!(std::mem::size_of::<VkMemoryHeap>(), 16);
        assert_eq!(std::mem::size_of::<VkExtensionProperties>(), 260);
        assert_eq!(std::mem::size_of::<VkDrmFormatModifierPropertiesEXT>(), 16);
        assert_eq!(std::mem::size_of::<VkPhysicalDeviceDrmPropertiesEXT>(), 56);
    }

    #[test]
    fn vk_node_caps_filters_supported_codecs_and_failure_ttl() {
        let caps = VkNodeCaps {
            device_index: 0,
            decode_h264: true,
            decode_hevc: false,
            decode_av1: true,
            decode_vp9: false,
        };
        assert!(caps.supports_codec(ffi::AV_CODEC_ID_H264));
        assert!(!caps.supports_codec(ffi::AV_CODEC_ID_HEVC));
        assert!(caps.supports_codec(ffi::AV_CODEC_ID_AV1));
        assert!(!caps.supports_codec(ffi::AV_CODEC_ID_VP9));

        let now = Instant::now();
        let fail_fresh = VkProbeEntry {
            caps: None,
            probed_at: now,
        };
        assert!(vk_probe_entry_is_fresh(
            fail_fresh,
            now + Duration::from_secs(10)
        ));
        assert!(!vk_probe_entry_is_fresh(
            fail_fresh,
            now + VK_PROBE_FAILURE_TTL + Duration::from_secs(1)
        ));
        let ok_old = VkProbeEntry {
            caps: Some(caps),
            probed_at: now,
        };
        assert!(vk_probe_entry_is_fresh(
            ok_old,
            now + Duration::from_secs(3600)
        ));
    }

    #[test]
    fn vulkan_pool_limits_and_idle_slot_shrink() {
        assert_eq!(INITIAL_SLOTS, 1);
        assert_eq!(MAX_SLOTS, 3);
        assert_eq!(IDLE_SHRINK_KEEP, 2);

        #[derive(Debug)]
        struct StubSlot {
            id: usize,
            idle: bool,
            last_used: Instant,
        }
        let now = Instant::now();
        let old = now - IDLE_SLOT_TTL - Duration::from_secs(1);
        let mut slots = vec![
            StubSlot {
                id: 0,
                idle: true,
                last_used: old,
            },
            StubSlot {
                id: 1,
                idle: true,
                last_used: old,
            },
            StubSlot {
                id: 2,
                idle: true,
                last_used: old,
            },
        ];
        // last_slot=2（索引 2），应从较低索引回收旧空闲槽位 1，保留 0 和 2（共 2 槽），并把 last_slot 更新为 1。
        let mut last_slot = Some(2);
        let mut next_slot = 2;
        let removed = shrink_idle_slots_with(
            &mut slots,
            &mut last_slot,
            &mut next_slot,
            IDLE_SHRINK_KEEP,
            |s| s.idle && now.saturating_duration_since(s.last_used) >= IDLE_SLOT_TTL,
        );
        assert_eq!(removed, 1);
        assert_eq!(slots.len(), 2);
        assert_eq!(slots.iter().map(|s| s.id).collect::<Vec<_>>(), vec![0, 2]);
        assert_eq!(last_slot, Some(1));
        assert!(next_slot < slots.len());
    }
}
