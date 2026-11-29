//! Denial 合成器的帧时间线客户端（`denial_frame_timeline_v1`）。
//!
//! Denial（Smithay + Flutter）不使用 `wp_presentation`，而是用私有协议把
//! **未来某一次真正的呈现机会**授予客户端：`grant` 携带机会身份
//! （epoch/sequence）、合成器调度边界（`latch_*`，ready 的定向提交必须在
//! 这个时刻之前到达）、预测的物理上屏时刻（`target_*`）与该输出的标称刷新
//! 周期（`period_ns`）。客户端把下一次 `wl_surface.commit` 用 `set_target`
//! 钉到某个机会上，合成器就会在那个 latch 上精确 latch 该帧；迟到则记一次
//! miss 并顺延到下一个机会（协议保证不会丢弃、不会重标）。
//!
//! 本模块只做两件事：
//!
//! 1. [`probe_grants`]：连接用户的合成器，订阅一个输出的时间线并统计授予
//!    节拍（用于在没有 `wp_presentation` 的 Denial 上取证，不创建任何窗口/表面）；
//! 2. 把生成的协议类型重新导出，供 daemon 侧的定向提交使用。
//!
//! 协议 XML 来自 Denial 上游 `compositor/protocol/denial-frame-timeline-v1.xml`
//! （MIT），原样放在 `protocols/` 下。

#![allow(unsafe_code)]

use std::collections::VecDeque;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use crate::state::WlState;
use wayland_client::{
    Connection, Dispatch, EventQueue, Proxy, QueueHandle,
    globals::{GlobalListContents, registry_queue_init},
    protocol::{wl_output, wl_registry},
};

/// 由协议 XML 生成的类型（`wayland-scanner` 在编译期展开）。
pub mod protocol {
    #![allow(dead_code)]
    #![allow(non_camel_case_types)]
    #![allow(non_snake_case)]
    #![allow(non_upper_case_globals)]
    #![allow(unused_imports)]
    #![allow(unused_unsafe)]
    #![allow(unused_variables)]
    #![allow(missing_docs)]
    #![allow(clippy::all)]

    use wayland_client;
    use wayland_client::protocol::*;

    /// 接口静态表（协议对象身份）。
    pub mod __interfaces {
        use wayland_client::protocol::__interfaces::*;

        wayland_scanner::generate_interfaces!("protocols/denial-frame-timeline-v1.xml");
    }

    use self::__interfaces::*;

    wayland_scanner::generate_client_code!("protocols/denial-frame-timeline-v1.xml");
}

pub use protocol::denial_frame_timeline_manager_v1::DenialFrameTimelineManagerV1;
pub use protocol::denial_output_frame_timeline_v1::DenialOutputFrameTimelineV1;
pub use protocol::denial_surface_frame_timeline_v1::DenialSurfaceFrameTimelineV1;

/// 一次被授予的呈现机会。
#[derive(Debug, Clone, Copy)]
pub struct Grant {
    /// 机会所属的时间线纪元（纪元变化后旧机会全部作废）。
    pub epoch: u64,
    /// 纪元内的机会序号。
    pub sequence: u64,
    /// 合成器的调度边界：ready 的定向提交必须在此之前到达。
    pub latch: Duration,
    /// 预测的物理上屏时刻（合成器时钟域）。
    pub target: Duration,
    /// 该输出的标称刷新周期。
    pub period: Duration,
    /// 本进程收到该 grant 的时刻（接收侧测量，用于估算 latch 余量）。
    pub received: Instant,
}

impl Grant {
    /// 预测的物理上屏时刻与本进程收到 grant 时已流逝时间的差：
    /// 正数表示"还有多少余量可用来准备并提交这一帧"。
    #[must_use]
    pub fn lead(&self) -> Option<Duration> {
        let now = monotonic_since_boot();
        self.latch.checked_sub(now)
    }
}

/// 探针的统计结果。
#[derive(Debug, Clone, Default)]
pub struct GrantStats {
    /// 收到的 grant 数。
    pub grants: usize,
    /// 收到的 epoch 事件数（>1 表示合成器重设过时间线）。
    pub epochs: usize,
    /// 标称刷新周期的众数（ns）。
    pub period_ns: Option<u64>,
    /// 相邻 grant 的 latch 间隔中位数（ns）。
    pub latch_interval_ns: Option<u64>,
    /// `target - latch` 的估计（合成器预测的上屏偏移）中位数（ns）。
    pub target_minus_latch_ns: Option<u64>,
    /// 从收到 grant 到 latch 的余量中位数（ns，负数表示收到时已过界）。
    pub lead_ns: Option<i64>,
    /// 观测窗口内推算的授予频率（Hz）。
    pub grant_rate_hz: Option<f64>,
    /// 相邻授予的 `target` 间隔（= 合成器预测的物理上屏间隔）的最小/中位/p95/最大（ns）。
    pub target_interval_min_ns: Option<u64>,
    pub target_interval_p50_ns: Option<u64>,
    pub target_interval_p95_ns: Option<u64>,
    pub target_interval_max_ns: Option<u64>,
    /// 探针是否找到了时间线管理器（false = 合成器不支持该协议）。
    pub manager_present: bool,
    /// 探针绑定的输出名（`wl_output.name`，Denial 下与 DRM 连接器同名）。
    pub output: Option<String>,
}

/// 时钟域：`wp_presentation` 与 Denial 的时间线都用 `CLOCK_MONOTONIC`（含 BOOTTIME 语义的纳秒）。
fn monotonic_since_boot() -> Duration {
    let mut ts = libc::timespec {
        tv_sec: 0,
        tv_nsec: 0,
    };
    // SAFETY: `ts` 是本函数栈上的有效 `libc::timespec`；`CLOCK_MONOTONIC` 是
    // 合法时钟 id；`clock_gettime` 只写 `ts`，返回 0 或 -1（后者不改 `ts`，
    // 这里按 0 处理，探针容忍该退化）。
    unsafe {
        libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut ts);
    }
    let secs = u64::try_from(ts.tv_sec).unwrap_or(0);
    let nanos = u32::try_from(ts.tv_nsec).unwrap_or(0);
    Duration::new(secs, nanos)
}

fn join_u64(hi: u32, lo: u32) -> u64 {
    (u64::from(hi) << 32) | u64::from(lo)
}

fn median_i64(values: &mut [i64]) -> Option<i64> {
    if values.is_empty() {
        return None;
    }
    values.sort_unstable();
    Some(values[values.len() / 2])
}

fn median_u64(values: &mut [u64]) -> Option<u64> {
    if values.is_empty() {
        return None;
    }
    values.sort_unstable();
    Some(values[values.len() / 2])
}

struct ProbeState {
    grants: Arc<Mutex<Vec<Grant>>>,
    epochs: Arc<Mutex<usize>>,
    output_name: Arc<Mutex<Option<String>>>,
}

impl Dispatch<wl_registry::WlRegistry, GlobalListContents> for ProbeState {
    fn event(
        _state: &mut Self,
        _proxy: &wl_registry::WlRegistry,
        _event: wl_registry::Event,
        _data: &GlobalListContents,
        _conn: &Connection,
        _qhandle: &QueueHandle<Self>,
    ) {
        // GlobalListContents 由 wayland-client 自己维护，这里不需要动作。
    }
}

impl Dispatch<wl_output::WlOutput, ()> for ProbeState {
    fn event(
        state: &mut Self,
        _proxy: &wl_output::WlOutput,
        event: wl_output::Event,
        _data: &(),
        _conn: &Connection,
        _qhandle: &QueueHandle<Self>,
    ) {
        if let wl_output::Event::Name { name } = event {
            if let Ok(mut slot) = state.output_name.lock() {
                *slot = Some(name);
            }
        }
    }
}

impl Dispatch<DenialFrameTimelineManagerV1, ()> for ProbeState {
    fn event(
        _state: &mut Self,
        _proxy: &DenialFrameTimelineManagerV1,
        _event: <DenialFrameTimelineManagerV1 as Proxy>::Event,
        _data: &(),
        _conn: &Connection,
        _qhandle: &QueueHandle<Self>,
    ) {
        // 管理器没有事件。
    }
}

impl Dispatch<DenialOutputFrameTimelineV1, ()> for ProbeState {
    fn event(
        state: &mut Self,
        _proxy: &DenialOutputFrameTimelineV1,
        event: <DenialOutputFrameTimelineV1 as Proxy>::Event,
        _data: &(),
        _conn: &Connection,
        _qhandle: &QueueHandle<Self>,
    ) {
        use protocol::denial_output_frame_timeline_v1::Event;
        match event {
            Event::Grant {
                epoch_hi,
                epoch_lo,
                sequence_hi,
                sequence_lo,
                latch_sec_hi,
                latch_sec_lo,
                latch_nsec,
                target_sec_hi,
                target_sec_lo,
                target_nsec,
                period_ns_hi,
                period_ns_lo,
            } => {
                let latch = Duration::new(
                    join_u64(latch_sec_hi, latch_sec_lo),
                    latch_nsec.min(999_999_999),
                );
                let target = Duration::new(
                    join_u64(target_sec_hi, target_sec_lo),
                    target_nsec.min(999_999_999),
                );
                if let Ok(mut grants) = state.grants.lock() {
                    grants.push(Grant {
                        epoch: join_u64(epoch_hi, epoch_lo),
                        sequence: join_u64(sequence_hi, sequence_lo),
                        latch,
                        target,
                        period: Duration::from_nanos(join_u64(period_ns_hi, period_ns_lo)),
                        received: Instant::now(),
                    });
                }
            }
            Event::Epoch { .. } => {
                if let Ok(mut epochs) = state.epochs.lock() {
                    *epochs += 1;
                }
                // 纪元变化后旧机会全部作废，序号的连续性不再可比。
                if let Ok(mut grants) = state.grants.lock() {
                    grants.clear();
                }
            }
        }
    }
}

/// 连接当前会话的合成器，订阅一个输出的帧时间线并统计 `seconds` 秒内的授予节拍。
///
/// 不创建任何 `wl_surface`：只绑定管理器与一个 `wl_output`，因此不会影响用户可见画面。
///
/// # Errors
///
/// 连接失败（无 Wayland 会话）、找不到时间线管理器、绑定或订阅失败时返回错误文本。
pub fn probe_grants(seconds: u64) -> Result<GrantStats, String> {
    let conn = Connection::connect_to_env().map_err(|e| format!("连接合成器失败: {e}"))?;
    let (globals, mut queue) =
        registry_queue_init::<ProbeState>(&conn).map_err(|e| format!("读取全局对象失败: {e}"))?;
    let qh: QueueHandle<ProbeState> = queue.handle();

    let manager = globals
        .bind::<DenialFrameTimelineManagerV1, _, ()>(&qh, 1..=1, ())
        .map_err(|e| format!("合成器没有 denial_frame_timeline_manager_v1: {e}"))?;
    let output = globals
        .bind::<wl_output::WlOutput, _, ()>(&qh, 4..=4, ())
        .map_err(|e| format!("绑定 wl_output 失败: {e}"))?;

    let grants = Arc::new(Mutex::new(Vec::<Grant>::new()));
    let epochs = Arc::new(Mutex::new(0usize));
    let output_name = Arc::new(Mutex::new(None::<String>));

    let mut state = ProbeState {
        grants: Arc::clone(&grants),
        epochs: Arc::clone(&epochs),
        output_name: Arc::clone(&output_name),
    };

    let timeline = manager.get_timeline(&output, &qh, ());
    timeline.set_active(1);
    queue.flush().map_err(|e| format!("flush 失败: {e}"))?;

    let deadline = Instant::now() + Duration::from_secs(seconds);
    while Instant::now() < deadline {
        let now = Instant::now();
        if now >= deadline {
            break;
        }
        let step = (deadline - now).min(Duration::from_millis(200));
        let _ = queue.dispatch_pending(&mut state);
        // 驱动一次事件读取；`blocking_dispatch` 在没有事件时会阻塞到下一次
        // 合成器帧，因此用 `prepare_read` + 一小段睡眠切分，保证能按窗口退出。
        if let Some(guard) = queue.prepare_read() {
            let _ = guard.read();
        }
        let _ = queue.dispatch_pending(&mut state);
        std::thread::sleep(step.min(Duration::from_millis(1)));
    }

    let snapshot = grants.lock().map(|g| g.clone()).unwrap_or_default();
    let epoch_count = epochs.lock().map(|e| *e).unwrap_or_default();
    let output = output_name.lock().ok().and_then(|n| n.clone());

    let mut stats = GrantStats {
        grants: snapshot.len(),
        epochs: epoch_count,
        manager_present: true,
        output,
        ..GrantStats::default()
    };
    if snapshot.len() >= 2 {
        let mut periods: Vec<u64> = Vec::with_capacity(snapshot.len());
        let mut intervals: Vec<u64> = Vec::with_capacity(snapshot.len() - 1);
        let mut offsets: Vec<u64> = Vec::with_capacity(snapshot.len());
        let mut leads: Vec<i64> = Vec::with_capacity(snapshot.len());
        for g in &snapshot {
            periods.push(g.period.as_nanos() as u64);
            if let Some(delta) = g.target.checked_sub(g.latch) {
                offsets.push(delta.as_nanos() as u64);
            }
            if let Some(lead) = g.lead() {
                leads.push(i64::try_from(lead.as_nanos()).unwrap_or(i64::MAX));
            }
        }
        for pair in snapshot.windows(2) {
            if let Some(delta) = pair[1].latch.checked_sub(pair[0].latch) {
                intervals.push(delta.as_nanos() as u64);
            }
        }
        let period_mode = {
            let mut sorted = periods.clone();
            sorted.sort_unstable();
            sorted.get(sorted.len() / 2).copied()
        };
        stats.period_ns = period_mode;
        stats.latch_interval_ns = median_u64(&mut intervals);
        stats.target_minus_latch_ns = median_u64(&mut offsets);
        stats.lead_ns = median_i64(&mut leads);
        let mut targets: Vec<u64> = Vec::with_capacity(snapshot.len().saturating_sub(1));
        for pair in snapshot.windows(2) {
            if let Some(delta) = pair[1].target.checked_sub(pair[0].target) {
                targets.push(delta.as_nanos() as u64);
            }
        }
        if !targets.is_empty() {
            let mut sorted = targets.clone();
            sorted.sort_unstable();
            stats.target_interval_min_ns = sorted.first().copied();
            stats.target_interval_max_ns = sorted.last().copied();
            stats.target_interval_p50_ns = sorted.get(sorted.len() / 2).copied();
            stats.target_interval_p95_ns =
                sorted.get(sorted.len().saturating_mul(95) / 100).copied();
        }
        if let (Some(first), Some(last)) = (snapshot.first(), snapshot.last()) {
            if let Some(span) = last.latch.checked_sub(first.latch) {
                let span_s = span.as_secs_f64();
                if span_s > 0.0 {
                    stats.grant_rate_hz = Some((snapshot.len().saturating_sub(1)) as f64 / span_s);
                }
            }
        }
    }

    timeline.destroy();
    manager.destroy();
    let _ = queue.roundtrip(&mut state);
    Ok(stats)
}

/// 探针入口的阻塞包装：(窗口秒数) -> 统计。
///
/// # Errors
///
/// 同 [`probe_grants`]。
pub fn probe(seconds: u64) -> Result<GrantStats, String> {
    probe_grants(seconds)
}

/// 等待合成器把初始 roundtrip 派发完（供 daemon 在 surface 就绪后调用）。
pub fn flush_queue<State: 'static>(queue: &mut EventQueue<State>, state: &mut State) {
    let _ = queue.roundtrip(state);
}

// ---------------------------------------------------------------------------
// daemon 侧的时间线会话（定向提交 + 统计）
// ---------------------------------------------------------------------------

/// 时间线对象的用户数据：输出 global 名（回到 `WlState.outputs` 找会话）。
#[derive(Debug, Clone, Copy)]
pub(crate) struct TimelineUdata(pub u32);

/// 定向提交至少要留的余量：小于它的机会已经来不及在 latch 前送到。
const MIN_LEAD: Duration = Duration::from_micros(700);
/// 只做统计用的目标间隔样本上限（约 8 秒 @30fps，足够算中位数/分位）。
const TARGET_SAMPLES: usize = 240;
/// 未消费的授予上限：合成器每秒 165 个，只留最近的几个就够。
const MAX_PENDING_GRANTS: usize = 8;

/// 一次可读的时间线统计（`log_pressure` 每 5 秒取一次）。
#[derive(Debug, Clone, Copy, Default)]
pub(crate) struct TimelineSummary {
    pub grants: u64,
    pub epochs: u64,
    pub commits: u64,
    pub targeted: u64,
    pub skipped: u64,
    /// 最近一次定向提交选定机会时的余量（µs，负数表示收到时已过界）。
    pub lead_us: i64,
    /// 相邻定向目标间隔的中位数（µs）= 合成器预测的物理上屏间隔。
    pub target_interval_p50_us: i64,
    pub target_interval_p95_us: i64,
}

/// 一个输出的时间线会话：输出时间线（收授予）+ surface 时间线（钉目标）。
#[derive(Debug)]
pub(crate) struct OutputTimeline {
    output: DenialOutputFrameTimelineV1,
    surface: DenialSurfaceFrameTimelineV1,
    /// 是否真的做定向提交（`false` = 只观察授予，A/B 用）。
    target_enabled: bool,
    queue: GrantQueue,
    stats: TimelineStats,
}

#[derive(Debug, Clone, Default)]
struct TimelineStats {
    grants: u64,
    epochs: u64,
    commits: u64,
    targeted: u64,
    skipped: u64,
    lead_us: i64,
    targets: VecDeque<u32>,
    last_target: Option<Duration>,
}

impl OutputTimeline {
    pub(crate) fn new(
        output: DenialOutputFrameTimelineV1,
        surface: DenialSurfaceFrameTimelineV1,
        target_enabled: bool,
    ) -> Self {
        Self {
            output,
            surface,
            target_enabled,
            queue: GrantQueue::default(),
            stats: TimelineStats::default(),
        }
    }

    /// 收到一次 `grant`：旧纪元的授予直接丢弃（协议要求跨纪元不得混用）。
    fn on_grant(&mut self, grant: Grant) {
        self.stats.grants += 1;
        self.queue.on_grant(grant);
    }

    /// 收到 `epoch`：新纪元开始，之前的机会全部作废。
    fn on_epoch(&mut self, epoch: u64) {
        self.stats.epochs += 1;
        self.queue.on_epoch(epoch);
    }

    /// 在 `commit` 之前调用：把这次提交钉到最近一个还来得及的机会。
    ///
    /// 没有合适的授予时保持非定向提交（协议保证这仍然会上屏，只是少了
    /// 「精确 latch」的保证），因此本函数永远不会让一帧丢失。
    pub(crate) fn target_commit(&mut self) {
        if !self.target_enabled {
            return;
        }
        let now = monotonic_since_boot();
        let skipped = self.stats.skipped;
        let Some(grant) = self.queue.choose(now) else {
            self.stats.skipped = skipped;
            return;
        };
        self.stats.skipped = skipped + 1;
        let (epoch_hi, epoch_lo) = split_u64(grant.epoch);
        let (sequence_hi, sequence_lo) = split_u64(grant.sequence);
        self.surface
            .set_target(&self.output, epoch_hi, epoch_lo, sequence_hi, sequence_lo);
        self.stats.targeted += 1;
        self.stats.lead_us = match grant.latch.checked_sub(monotonic_since_boot()) {
            Some(lead) => i64::try_from(lead.as_micros()).unwrap_or(i64::MAX),
            None => -1,
        };
        if let Some(previous) = self.stats.last_target {
            let delta = grant.target.saturating_sub(previous).as_micros();
            self.stats
                .targets
                .push_back(u32::try_from(delta.min(u128::from(u32::MAX))).unwrap_or(u32::MAX));
            while self.stats.targets.len() > TARGET_SAMPLES {
                self.stats.targets.pop_front();
            }
        }
        self.stats.last_target = Some(grant.target);
    }

    /// 提交之后登记一帧（只做统计）。
    pub(crate) fn on_commit(&mut self) {
        self.stats.commits += 1;
    }

    pub(crate) fn summary(&self) -> TimelineSummary {
        let mut samples: Vec<u32> = self.stats.targets.iter().copied().collect();
        samples.sort_unstable();
        let pick = |q: f64| -> i64 {
            if samples.is_empty() {
                return 0;
            }
            let index = ((samples.len() - 1) as f64 * q).round() as usize;
            i64::from(samples[index])
        };
        TimelineSummary {
            grants: self.stats.grants,
            epochs: self.stats.epochs,
            commits: self.stats.commits,
            targeted: self.stats.targeted,
            skipped: self.stats.skipped,
            lead_us: self.stats.lead_us,
            target_interval_p50_us: pick(0.5),
            target_interval_p95_us: pick(0.95),
        }
    }
}

impl Dispatch<DenialFrameTimelineManagerV1, ()> for WlState {
    fn event(
        _state: &mut Self,
        _proxy: &DenialFrameTimelineManagerV1,
        _event: <DenialFrameTimelineManagerV1 as Proxy>::Event,
        _data: &(),
        _conn: &Connection,
        _qhandle: &QueueHandle<Self>,
    ) {
        // 管理器没有事件。
    }
}

impl Dispatch<DenialSurfaceFrameTimelineV1, TimelineUdata> for WlState {
    fn event(
        _state: &mut Self,
        _proxy: &DenialSurfaceFrameTimelineV1,
        _event: <DenialSurfaceFrameTimelineV1 as Proxy>::Event,
        _data: &TimelineUdata,
        _conn: &Connection,
        _qhandle: &QueueHandle<Self>,
    ) {
        // surface 时间线没有事件（只有 set_target/destroy）。
    }
}

impl Dispatch<DenialOutputFrameTimelineV1, TimelineUdata> for WlState {
    fn event(
        state: &mut Self,
        _proxy: &DenialOutputFrameTimelineV1,
        event: <DenialOutputFrameTimelineV1 as Proxy>::Event,
        data: &TimelineUdata,
        _conn: &Connection,
        _qhandle: &QueueHandle<Self>,
    ) {
        let Some(entry) = state.outputs.get_mut(&data.0) else {
            return;
        };
        let Some(timeline) = entry.timeline.as_mut() else {
            return;
        };
        match event {
            protocol::denial_output_frame_timeline_v1::Event::Grant {
                epoch_hi,
                epoch_lo,
                sequence_hi,
                sequence_lo,
                latch_sec_hi,
                latch_sec_lo,
                latch_nsec,
                target_sec_hi,
                target_sec_lo,
                target_nsec,
                period_ns_hi,
                period_ns_lo,
            } => {
                timeline.on_grant(grant_from_parts(
                    epoch_hi,
                    epoch_lo,
                    sequence_hi,
                    sequence_lo,
                    latch_sec_hi,
                    latch_sec_lo,
                    latch_nsec,
                    target_sec_hi,
                    target_sec_lo,
                    target_nsec,
                    period_ns_hi,
                    period_ns_lo,
                ));
            }
            protocol::denial_output_frame_timeline_v1::Event::Epoch { epoch_hi, epoch_lo } => {
                timeline.on_epoch(join_u64(epoch_hi, epoch_lo));
            }
        }
    }
}

/// 待用的呈现机会队列（纯数据，便于单元测试）。
#[derive(Debug, Default)]
struct GrantQueue {
    grants: VecDeque<Grant>,
    epoch: Option<u64>,
}

impl GrantQueue {
    fn on_grant(&mut self, grant: Grant) {
        if self.epoch.is_some_and(|epoch| epoch != grant.epoch) {
            return;
        }
        if self.grants.len() >= MAX_PENDING_GRANTS {
            self.grants.pop_front();
        }
        self.grants.push_back(grant);
    }

    fn on_epoch(&mut self, epoch: u64) {
        self.epoch = Some(epoch);
        self.grants.clear();
    }

    /// 挑一个"还来得及在 latch 前送达、且尚未过时"的机会。
    ///
    /// 返回 `None` 时调用方保持普通提交；被跳过的机会（已过 latch 或 target
    /// 已过、或属于旧纪元）会从队列里移除，避免每次都从头扫描。
    fn choose(&mut self, now: Duration) -> Option<Grant> {
        while let Some(front) = self.grants.front().copied() {
            let wrong_epoch = self.epoch.is_some_and(|epoch| epoch != front.epoch);
            let too_late = front.latch <= now + MIN_LEAD;
            let stale = front.target < now;
            if wrong_epoch || too_late || stale {
                self.grants.pop_front();
                continue;
            }
            self.grants.pop_front();
            return Some(front);
        }
        None
    }

    #[cfg(test)]
    fn len(&self) -> usize {
        self.grants.len()
    }
}

fn split_u64(value: u64) -> (u32, u32) {
    ((value >> 32) as u32, value as u32)
}

/// 把 `grant` 的 12 个 32 位字段拼成 [`Grant`]。
#[allow(clippy::too_many_arguments)]
fn grant_from_parts(
    epoch_hi: u32,
    epoch_lo: u32,
    sequence_hi: u32,
    sequence_lo: u32,
    latch_sec_hi: u32,
    latch_sec_lo: u32,
    latch_nsec: u32,
    target_sec_hi: u32,
    target_sec_lo: u32,
    target_nsec: u32,
    period_ns_hi: u32,
    period_ns_lo: u32,
) -> Grant {
    let latch = Duration::new(
        join_u64(latch_sec_hi, latch_sec_lo),
        latch_nsec.min(999_999_999),
    );
    let target = Duration::new(
        join_u64(target_sec_hi, target_sec_lo),
        target_nsec.min(999_999_999),
    );
    let period_raw = join_u64(period_ns_hi, period_ns_lo);
    Grant {
        epoch: join_u64(epoch_hi, epoch_lo),
        sequence: join_u64(sequence_hi, sequence_lo),
        latch,
        target,
        period: Duration::from_nanos(period_raw),
        received: Instant::now(),
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used)]

    use super::*;

    fn grant(epoch: u64, sequence: u64, latch_ms: u64, target_ms: u64) -> Grant {
        Grant {
            epoch,
            sequence,
            latch: Duration::from_millis(latch_ms),
            target: Duration::from_millis(target_ms),
            period: Duration::from_micros(6060),
            received: Instant::now(),
        }
    }

    #[test]
    fn choose_skips_opportunities_that_are_too_late() {
        let mut queue = GrantQueue::default();
        queue.on_grant(grant(7, 1, 100, 120));
        queue.on_grant(grant(7, 2, 200, 220));
        queue.on_grant(grant(7, 3, 300, 320));
        // 100ms 的机会已经过了 latch；200ms 的还来得及。
        let chosen = queue
            .choose(Duration::from_millis(150))
            .expect("应有可用机会");
        assert_eq!(chosen.sequence, 2);
        assert_eq!(queue.len(), 1, "更晚的机会仍然保留");
    }

    #[test]
    fn choose_ignores_grants_from_a_previous_epoch() {
        let mut queue = GrantQueue::default();
        queue.on_grant(grant(6, 99, 400, 420));
        queue.on_epoch(7);
        queue.on_grant(grant(7, 1, 402, 422));
        let chosen = queue.choose(Duration::ZERO).expect("应选中新纪元");
        assert_eq!(chosen.epoch, 7);
        assert_eq!(queue.len(), 0);
    }

    #[test]
    fn choose_never_targets_a_past_presentation() {
        let mut queue = GrantQueue::default();
        queue.on_grant(grant(3, 1, 50, 5));
        // target 已过（预测上屏时刻早于现在）⇒ 不用它。
        assert!(queue.choose(Duration::from_millis(10)).is_none());
        assert_eq!(queue.len(), 0);
    }

    #[test]
    fn epoch_event_clears_pending_grants() {
        let mut queue = GrantQueue::default();
        queue.on_grant(grant(1, 1, 100, 120));
        queue.on_grant(grant(1, 2, 200, 220));
        queue.on_epoch(2);
        assert_eq!(queue.len(), 0);
    }
}
