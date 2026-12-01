//! 每输出的 `wl_shm` 三槽缓冲池。
//!
//! 生命周期：`Pool::new` 创建 memfd → `ftruncate` → mmap →
//! `wl_shm.create_pool` → 3 个 `wl_buffer`。`Drop` 显式 `destroy` 三个
//! buffer 与 pool（wayland-client 0.31 的代理 Drop **不**发送 destructor
//! 请求），再 munmap（memfd 由 `OwnedFd` Drop 关闭）。
//!
//! 槽位状态机：`free → busy（commit 提交）→ free（wl_buffer.release 事件）`。
//! 三槽配"最多两帧在飞"（`pressure::MAX_FRAMES_IN_FLIGHT`）：≤2 个槽被合成器
//! 持有、1 个槽给 CPU 正在写的那一帧，恒有空槽周转，`SLOT_WAIT` 不应触发。
//! **扩到 3 帧在飞必须同时扩池**，否则会退化成 250ms 的空槽等待。

// 本模块经 sys 封装触碰 mmap 切片；unsafe 集中在 sys.rs（见其模块文档），
// 这里的两个 unsafe 调用点逐条 SAFETY 注明。
#![allow(unsafe_code)]

use std::os::fd::{AsFd, AsRawFd, OwnedFd};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

use wayland_client::{
    Proxy, QueueHandle,
    protocol::{wl_buffer, wl_shm, wl_shm_pool},
};

use super::state::{BufferUdata, WlState};
use super::sys;

/// 池内槽位数。
pub(crate) const SLOT_COUNT: u32 = 3;

/// 打洞回收前的静默期：最近一次提交之后至少空闲这么久，才认为画面已经静止。
///
/// 打洞会让槽位重新变成"未实例化"的 tmpfs 页，下一次写入要重新分配并清零
/// 物理页——在本机 2560×1600（16 MiB/槽）实测 memcpy 从 0.8 ms 涨到 8.3 ms
/// （p90 12.8 ms），4K 约 25 ms/帧。转场/CPU 帧播放期间每 tick 打洞会直接
/// 吃掉整帧预算，所以只在真正静止后回收；播放中的内存等切走后再还。
const RECLAIM_QUIET: Duration = Duration::from_secs(2);

/// 静默期判据（`last_present` 为空说明从未提交过，可立即回收）。
fn reclaim_is_due(last_present: Option<Instant>, now: Instant) -> bool {
    match last_present {
        None => true,
        Some(at) => now.saturating_duration_since(at) >= RECLAIM_QUIET,
    }
}

static NEXT_POOL_ID: AtomicU64 = AtomicU64::new(1);

struct Slot {
    buffer: wl_buffer::WlBuffer,
    busy: bool,
    /// 该槽位自创建或上次 `punch_hole` 后是否写入过像素数据。
    written: bool,
}

/// 一个输出专属的共享内存池。不可 `Send`（wayland 代理跨线程语义由
/// wayland-backend 保证，但本后端是单线程使用，见 `WaylandBackend`）。
pub(crate) struct Pool {
    pool_id: u64,
    /// memfd 所有权句柄：仅用于持有（fd 已交给 wl_shm，但映射在
    /// `Drop`（munmap → close）前必须保持文件打开）。
    file: OwnedFd,
    ptr: *mut u8,
    len: usize,
    /// 单槽字节数 = `stride * height`。
    slot_bytes: usize,
    stride: u32,
    height: u32,
    /// 该池 buffer 的 `wl_shm` 格式。
    format: wl_shm::Format,
    pool: wl_shm_pool::WlShmPool,
    slots: Vec<Slot>,
    /// 最近一次提交给合成器的槽位，回收时始终保留，避免零化当前画面。
    last_committed: Option<u32>,
    /// 最近一次提交的时刻；用于静默期判断（避免播放/转场中打洞）。
    last_present: Option<Instant>,
}

impl std::fmt::Debug for Pool {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // 不打印 ptr/file/pool（含裸指针与内部句柄，无调试价值）。
        f.debug_struct("Pool")
            .field("dims", &self.dims())
            .field("format", &self.format)
            .field("slot_bytes", &self.slot_bytes)
            .field("len", &self.len)
            .field("free_slots", &self.free_slot_count())
            .finish()
    }
}

impl Pool {
    /// 创建 `width × height`、三槽、指定格式的池。
    ///
    /// `frame_pool` 只用于把 buffer 的 `release` 事件路由回正确的池：
    /// 整屏合成池与快路径帧池可能同时存在且槽位编号会重名。
    ///
    /// # Errors
    ///
    /// memfd/mmap 失败或尺寸溢出时返回错误消息（映射到
    /// `DisplayError::Failed`）。
    pub(crate) fn new(
        shm: &wl_shm::WlShm,
        qh: &QueueHandle<WlState>,
        global: u32,
        width: u32,
        height: u32,
        format: wl_shm::Format,
        frame_pool: bool,
    ) -> Result<Self, String> {
        let Some(stride) = width.checked_mul(4) else {
            return Err(format!("宽度 {width} 溢出（stride 计算）"));
        };
        let Some(slot_bytes) = (stride as usize).checked_mul(height as usize) else {
            return Err(format!("{width}x{height} 溢出（槽字节数计算）"));
        };
        let Some(len) = slot_bytes.checked_mul(SLOT_COUNT as usize) else {
            return Err(format!("{width}x{height} 溢出（池字节数计算）"));
        };
        let file =
            sys::memfd_owned(b"liuguang-wlshm\0").map_err(|e| format!("memfd_create 失败: {e}"))?;
        sys::ftruncate(file.as_raw_fd(), len).map_err(|e| format!("ftruncate 失败: {e}"))?;
        let ptr =
            sys::mmap_shared_rw(file.as_raw_fd(), len).map_err(|e| format!("mmap 失败: {e}"))?;

        let pool_id = NEXT_POOL_ID.fetch_add(1, Ordering::Relaxed);
        // BorrowedFd 借用只存在于本次调用；fd 所有权仍在 `file`。
        let pool = shm.create_pool(file.as_fd(), len as i32, qh, ());
        let mut slots = Vec::with_capacity(SLOT_COUNT as usize);
        for slot in 0..SLOT_COUNT {
            let offset = slot as usize * slot_bytes;
            let buffer = pool.create_buffer(
                offset as i32,
                width as i32,
                height as i32,
                stride as i32,
                // 格式由调用方决定：整屏合成走 `Xrgb8888`；视频快路径直接用与
                // 帧内存字节序一致的格式（`Abgr8888` = 内存 [R,G,B,A]），
                // 这样每帧只剩一次行拷贝，缩放交给合成器 GPU。
                format,
                qh,
                BufferUdata {
                    global,
                    pool_id,
                    slot,
                    frame_pool,
                },
            );
            slots.push(Slot {
                buffer,
                busy: false,
                written: false,
            });
        }
        Ok(Self {
            pool_id,
            file,
            ptr,
            len,
            slot_bytes,
            stride,
            height,
            format,
            pool,
            slots,
            last_committed: None,
            last_present: None,
        })
    }

    pub(crate) fn id(&self) -> u64 {
        self.pool_id
    }

    /// 池尺寸（像素）。
    pub(crate) fn dims(&self) -> (u32, u32) {
        (self.stride / 4, self.height)
    }

    /// 池内 buffer 的 `wl_shm` 格式。
    pub(crate) fn format(&self) -> wl_shm::Format {
        self.format
    }

    /// 取第一个空闲槽位序号；全部 in-flight 时返回 `None`。
    pub(crate) fn free_slot(&self) -> Option<u32> {
        self.slots.iter().position(|s| !s.busy).map(|i| i as u32)
    }

    /// 空闲槽位数（仅诊断）。
    pub(crate) fn free_slot_count(&self) -> usize {
        self.slots.iter().filter(|s| !s.busy).count()
    }

    /// 标记槽位为 in-flight（commit 阶段调用）。
    pub(crate) fn mark_busy(&mut self, slot: u32) {
        if let Some(s) = self.slots.get_mut(slot as usize) {
            s.busy = true;
            s.written = true;
            self.last_committed = Some(slot);
        }
        self.last_present = Some(Instant::now());
    }

    /// `wl_buffer.release` 事件回收槽位。
    pub(crate) fn release_slot(&mut self, slot: u32) {
        if let Some(s) = self.slots.get_mut(slot as usize) {
            s.busy = false;
        }
    }

    /// 归还除最近一次提交外所有已释放旧槽位占用的 memfd 物理页（静态壁纸结束后防三槽常驻）。
    ///
    /// 只在静默期（见 [`RECLAIM_QUIET`]）执行：动画期间打洞会让下一帧重新缺页，
    /// 实测每槽多付 7.5 ms（1600p）到 24 ms（4K），远大于回收收益。
    pub(crate) fn reclaim_unused_slots(&mut self) {
        if !reclaim_is_due(self.last_present, Instant::now()) {
            return;
        }
        let fd = self.file.as_raw_fd();
        for (idx, slot) in self.slots.iter_mut().enumerate() {
            if !slot.busy && slot.written && Some(idx as u32) != self.last_committed {
                let start = idx * self.slot_bytes;
                if sys::punch_hole_range(fd, start, self.slot_bytes).is_ok() {
                    slot.written = false;
                }
            }
        }
    }

    /// 槽位的 `wl_buffer` 代理（attach 用）。
    pub(crate) fn buffer(&self, slot: u32) -> Option<&wl_buffer::WlBuffer> {
        self.slots.get(slot as usize).map(|s| &s.buffer)
    }

    /// 槽位的可写映射窗口（长度 `slot_bytes`）。
    ///
    /// 内部约定：`slot` 必须来自 [`Self::free_slot`]（< [`SLOT_COUNT`]），
    /// 开发期由 `debug_assert` 兜底；违反约定是本 crate 内部逻辑错误，
    /// 不是运行期可恢复状态。
    pub(crate) fn slot_data(&mut self, slot: u32) -> &mut [u8] {
        let start = slot as usize * self.slot_bytes;
        debug_assert!(start + self.slot_bytes <= self.len, "槽位越界：slot={slot}");
        // SAFETY: [ptr, ptr+len) 是本 Pool 独占的 MAP_SHARED 映射：
        // 单线程（后端无跨线程访问）、写窗口只在 present 提交阶段、
        // 池重建先 Drop 旧池（映射先解除再新建，无别名窗口）。
        // slice 借用期不跨过任何其他 slot_data 调用。
        unsafe { sys::slice_mut(self.ptr.add(start), self.slot_bytes) }
    }
}

impl Drop for Pool {
    fn drop(&mut self) {
        for slot in &self.slots {
            if slot.buffer.is_alive() {
                slot.buffer.destroy();
            }
        }
        if self.pool.is_alive() {
            self.pool.destroy();
        }
        // SAFETY: ptr/len 来自 sys::mmap_shared_rw，本 Drop 是唯一 munmap 点；
        // 所有切片借用已在结构体销毁前结束。
        unsafe { sys::munmap(self.ptr, self.len) };
        // `file` 由 OwnedFd Drop 关闭。
    }
}

/// 占位黑帧（1×1 像素）字节长度：XRGB8888 每像素 4 字节。
pub(crate) const PLACEHOLDER_BYTES: usize = 4;

/// 1×1 单槽 `wl_shm` 占位缓冲：仅用于在视频暂停卸载后替换掉表面上持有的 DMA-BUF `wl_buffer`。
///
/// 只占 4 字节匿名内存（1 个 memfd + 1 个 `wl_buffer`），避免为此额外建立三槽全屏池。
pub(crate) struct PlaceholderBuffer {
    _file: OwnedFd,
    ptr: *mut u8,
    len: usize,
    pool: wl_shm_pool::WlShmPool,
    buffer: wl_buffer::WlBuffer,
}

impl std::fmt::Debug for PlaceholderBuffer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PlaceholderBuffer")
            .field("len", &self.len)
            .finish()
    }
}

impl PlaceholderBuffer {
    /// 创建 1×1 不透明黑色（`Xrgb8888` `[0, 0, 0, 0xff]`）占位缓冲。
    pub(crate) fn new(
        shm: &wl_shm::WlShm,
        qh: &QueueHandle<WlState>,
        global: u32,
    ) -> Result<Self, String> {
        let len = PLACEHOLDER_BYTES;
        let file = sys::memfd_owned(b"liuguang-placeholder\0")
            .map_err(|e| format!("占位 memfd_create 失败: {e}"))?;
        sys::ftruncate(file.as_raw_fd(), len).map_err(|e| format!("占位 ftruncate 失败: {e}"))?;
        let ptr = sys::mmap_shared_rw(file.as_raw_fd(), len)
            .map_err(|e| format!("占位 mmap 失败: {e}"))?;
        // SAFETY: `[ptr, ptr+4)` 刚刚映射成功，独占 4 字节且无其他引用。
        unsafe {
            let dst = sys::slice_mut(ptr, len);
            dst.copy_from_slice(&[0, 0, 0, 0xff]);
        }
        let pool = shm.create_pool(file.as_fd(), len as i32, qh, ());
        let buffer = pool.create_buffer(
            0,
            1,
            1,
            4,
            wl_shm::Format::Xrgb8888,
            qh,
            BufferUdata {
                global,
                pool_id: 0,
                slot: 0,
                frame_pool: false,
            },
        );
        Ok(Self {
            _file: file,
            ptr,
            len,
            pool,
            buffer,
        })
    }

    pub(crate) fn buffer(&self) -> &wl_buffer::WlBuffer {
        &self.buffer
    }
}

impl Drop for PlaceholderBuffer {
    fn drop(&mut self) {
        if self.buffer.is_alive() {
            self.buffer.destroy();
        }
        if self.pool.is_alive() {
            self.pool.destroy();
        }
        // SAFETY: ptr/len 来自 sys::mmap_shared_rw，本 Drop 是唯一 munmap 点。
        unsafe { sys::munmap(self.ptr, self.len) };
    }
}

#[cfg(test)]
mod reclaim_tests {
    use super::{PLACEHOLDER_BYTES, RECLAIM_QUIET, reclaim_is_due};
    use std::time::{Duration, Instant};

    #[test]
    fn placeholder_buffer_size_is_single_xrgb_pixel() {
        assert_eq!(PLACEHOLDER_BYTES, 4);
    }

    #[test]
    fn idle_pool_is_reclaimed_after_the_quiet_period() {
        let now = Instant::now();
        assert!(reclaim_is_due(None, now), "从未提交过的池可立即回收");
        assert!(
            !reclaim_is_due(Some(now - Duration::from_millis(500)), now),
            "刚提交过（500ms）的池必须跳过打洞"
        );
        assert!(
            reclaim_is_due(Some(now - RECLAIM_QUIET - Duration::from_millis(1)), now),
            "超过静默期后应允许回收"
        );
    }
}
