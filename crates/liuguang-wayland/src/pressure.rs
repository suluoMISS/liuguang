//! 呈现背压的纯逻辑：在飞帧数 → 提交/等待/跳过，以及计数记账。
//!
//! 这里刻意不碰任何 `wl_*` 类型，决策与记账可以离线单测；`backend.rs`
//! 只负责把决策落到协议调用上（arm 回调、commit、或返回 `Throttled`）。
//!
//! 语义（默认 `PresentBackpressure::Coalesce`）：
//!
//! | 在飞帧数 | 最老在飞帧年龄 | 决策 | 说明 |
//! |---|---|---|---|
//! | 0 | — | 直接提交 | 稳态 |
//! | 1 | — | **直接提交**（计 `commits_coalesced`） | 不等回调，让合成器合并；这正是"生产者不被节流" |
//! | 2 | 未超上限 | 等待 ≤ [`full_queue_wait`] | 等一个回调腾位；等不到 ⇒ 跳过本帧（`Throttled`） |
//! | 2 | 已超上限 | 直接跳过 | 回调已经明显迟到（遮挡/隐藏时 Smithay 约 1 次/秒），不再逐帧空等 |
//!
//! 在飞帧数由"已提交但尚未呈现的 `wl_surface.frame` 回调"个数给出：wayland.xml
//! 规定 frame 请求随下一次 commit 生效、每个已提交请求恰好一次 done，且通知
//! 按 commit 顺序投递，所以回调队列长度就是可靠的在飞计数。

use std::collections::VecDeque;
use std::time::Duration;

use liuguang_display::{PresentBackpressure, PresentPressure};

/// 允许同时"已提交但尚未呈现"的最大帧数。
///
/// 3 个 `wl_shm` 槽 = 最多 2 帧在飞 + 1 帧正被合成器扫描输出 ⇒ 恒有一个空槽
/// 可写，不会触发 `SLOT_WAIT`。**把这个数改大就必须同时扩池**（见 `pool.rs`）。
pub(crate) const MAX_FRAMES_IN_FLIGHT: usize = 2;

/// 队列已满（两帧在飞）时的等待下限。
///
/// 实际上限由 [`full_queue_wait`] 按输出刷新周期算：`max(2 × 刷新周期, 16ms)`。
/// 165Hz 时是 16ms（超过两个 vblank 还没回调就说明这一拍真没出帧，继续等只会
/// 冻结生产者）；60Hz 时约 33ms。上限有界保证最坏情况下主线程也只被占用这么久
/// （旧实现每次 present 都可能空等 100ms）。
pub(crate) const MIN_FULL_QUEUE_WAIT: Duration = Duration::from_millis(16);

/// 按刷新周期算出"队列满"时的等待上限：两个刷新周期，且不小于
/// [`MIN_FULL_QUEUE_WAIT`]。
///
/// `refresh_period = None`（wl_output 尚未报告 mode）时退回下限：宁可早一点丢弃
/// 本帧，也不要把生产者压在等待里。
pub(crate) fn full_queue_wait(refresh_period: Option<Duration>) -> Duration {
    match refresh_period {
        Some(period) => (period * 2).max(MIN_FULL_QUEUE_WAIT),
        None => MIN_FULL_QUEUE_WAIT,
    }
}

/// 在飞帧超过这么久还没呈现，就认定这条回调已经丢了（自愈丢弃，继续准入）。
///
/// 取 3 个刷新周期，但**不低于 48ms**（`3 × MIN_FULL_QUEUE_WAIT`）：
/// 真机切换窗口里合成器停顿实测 45–48ms，3 × 165Hz = 18.2ms 会把"慢"误判成
/// "丢"，进而超发帧撑爆三槽池；48ms 既能兜住这种停顿，也远小于遮挡时的
/// ~1 次/秒（Smithay `HIDDEN_FRAME_INTERVAL`），不会让在飞计数卡住生产者。
pub(crate) fn lost_after(refresh_period: Option<Duration>) -> Duration {
    let floor = MIN_FULL_QUEUE_WAIT * 3;
    match refresh_period {
        Some(period) => (period * 3).max(floor),
        None => floor,
    }
}

/// 一次 present 的准入决策（由 [`decide`] 给出，不产生副作用）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Decision {
    /// 直接提交；`coalesced` = 提交时上一帧仍在飞（交给合成器合并）。
    Commit {
        /// 提交时是否已有未呈现的帧。
        coalesced: bool,
    },
    /// 队列已满：先等一个回调腾位，等到才提交（最多 [`full_queue_wait`]）。
    WaitForSlot,
    /// 队列已满且不等待（策略为 `skip`，或回调已经迟到）：跳过本帧。
    Skip,
}

/// 决策执行完的最终结论。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Admission {
    /// 直接提交（含与在飞帧合并）。
    Commit,
    /// 等待腾位后提交。
    CommitAfterWait,
    /// 跳过本帧（调用方应返回 `DisplayError::Throttled`）。
    Throttle,
}

/// 按策略、在飞帧数与"回调是否已经迟到"给出准入决策。
///
/// `stalled`：最老的未呈现帧已经超过本次等待上限。它只在队列满时起短路作用——
/// 避免表面被遮挡（Smithay 的 `HIDDEN_FRAME_INTERVAL` ≈ 1 次回调/秒）时每帧都
/// 先在 `wait_for` 里睡满一个上限。
pub(crate) fn decide(strategy: PresentBackpressure, in_flight: usize, stalled: bool) -> Decision {
    match strategy {
        // 旧语义：任何时候有帧在飞都要等（回归对照，故意不看 `stalled`）。
        PresentBackpressure::Strict => {
            if in_flight == 0 {
                Decision::Commit { coalesced: false }
            } else {
                Decision::WaitForSlot
            }
        }
        // 默认：上一帧未呈现也直接提交，只有两帧都在飞才等。
        PresentBackpressure::Coalesce => {
            if in_flight < MAX_FRAMES_IN_FLIGHT {
                Decision::Commit {
                    coalesced: in_flight > 0,
                }
            } else if stalled {
                Decision::Skip
            } else {
                Decision::WaitForSlot
            }
        }
        // A/B 对照：队列满就丢，不占用主线程。
        PresentBackpressure::CoalesceSkip => {
            if in_flight < MAX_FRAMES_IN_FLIGHT {
                Decision::Commit {
                    coalesced: in_flight > 0,
                }
            } else {
                Decision::Skip
            }
        }
    }
}

/// 把决策的执行结果记账并给出最终结论。
///
/// `slot_freed`：`Some(true)` = 等待期间腾出了槽位；`Some(false)` = 等到
/// [`full_queue_wait`] 仍没腾出；`None` = 该决策不需要等待（直接提交或直接跳过）。
///
/// 计数语义：
/// - `frame_waits`：提交时上一帧仍未呈现（`in_flight > 0`）的次数；
/// - `commits_coalesced`：在飞时**仍然直接提交**的次数（没被节流）；
/// - `frame_wait_timeouts`：因队列满而丢弃本帧的次数（等待超时 + 策略不等待）。
pub(crate) fn settle(
    pressure: &mut PresentPressure,
    decision: Decision,
    slot_freed: Option<bool>,
) -> Admission {
    match decision {
        Decision::Commit { coalesced } => {
            if coalesced {
                pressure.frame_waits = pressure.frame_waits.saturating_add(1);
                pressure.commits_coalesced = pressure.commits_coalesced.saturating_add(1);
            }
            Admission::Commit
        }
        Decision::WaitForSlot => {
            pressure.frame_waits = pressure.frame_waits.saturating_add(1);
            if slot_freed == Some(true) {
                Admission::CommitAfterWait
            } else {
                pressure.frame_wait_timeouts = pressure.frame_wait_timeouts.saturating_add(1);
                Admission::Throttle
            }
        }
        Decision::Skip => {
            pressure.frame_waits = pressure.frame_waits.saturating_add(1);
            pressure.frame_wait_timeouts = pressure.frame_wait_timeouts.saturating_add(1);
            Admission::Throttle
        }
    }
}

/// 从"按 commit 顺序"的在飞回调里摘下 `frame_gen` 对应的那一项并返回其载荷。
///
/// 先按代次精确匹配；**匹配不到时回退到队首**——wayland.xml 保证 done 事件按
/// commit 顺序投递，队首就是这次 done 对应的提交（代次对不上可能是 surface
/// 重建、或缓存里的帧被自愈丢弃）。只返回 `None` 而不摘队列会让在飞计数永久
/// 卡死（真机 BLOCKER 的直接成因之一）。
///
/// 唯一例外：到达的代次**比队首还旧**，说明它是给已丢弃/已重建代次的迟到事件，
/// 这时必须忽略，绝不能拿它吞掉一条新的在飞记录。
pub(crate) fn take_matching<T>(
    list: &mut VecDeque<T>,
    frame_gen: u64,
    key: impl Fn(&T) -> u64,
) -> Option<T> {
    if let Some(index) = list.iter().position(|item| key(item) == frame_gen) {
        return list.remove(index);
    }
    let front_gen = list.front().map(&key)?;
    if front_gen > frame_gen {
        return None;
    }
    list.pop_front()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn coalesce_commits_while_a_previous_frame_is_in_flight() {
        // 关键回归点：上一帧未呈现时**不再等回调**，直接提交（由合成器合并）。
        assert_eq!(
            decide(PresentBackpressure::Coalesce, 0, false),
            Decision::Commit { coalesced: false }
        );
        assert_eq!(
            decide(PresentBackpressure::Coalesce, 1, false),
            Decision::Commit { coalesced: true }
        );
    }

    #[test]
    fn coalesce_only_waits_when_two_frames_are_in_flight() {
        assert_eq!(
            decide(PresentBackpressure::Coalesce, MAX_FRAMES_IN_FLIGHT, false),
            Decision::WaitForSlot
        );
        assert_eq!(
            decide(
                PresentBackpressure::Coalesce,
                MAX_FRAMES_IN_FLIGHT + 7,
                false
            ),
            Decision::WaitForSlot
        );
    }

    #[test]
    fn coalesce_skips_instead_of_waiting_once_a_callback_is_late() {
        // 遮挡/隐藏：回调可能约 1 次/秒。队列满且最老在飞帧已超上限时，
        // 必须直接跳过，不能每帧先在 wait_for 里睡满一个上限。
        assert_eq!(
            decide(PresentBackpressure::Coalesce, MAX_FRAMES_IN_FLIGHT, true),
            Decision::Skip
        );
        // 队列没满时 `stalled` 无关紧要：仍然提交，生产者不被节流。
        assert_eq!(
            decide(PresentBackpressure::Coalesce, 1, true),
            Decision::Commit { coalesced: true }
        );
    }

    #[test]
    fn skip_policy_never_waits_on_a_full_queue() {
        assert_eq!(
            decide(PresentBackpressure::CoalesceSkip, 2, false),
            Decision::Skip
        );
        assert_eq!(
            decide(PresentBackpressure::CoalesceSkip, 1, false),
            Decision::Commit { coalesced: true }
        );
    }

    #[test]
    fn strict_policy_keeps_the_old_single_frame_semantics() {
        assert_eq!(
            decide(PresentBackpressure::Strict, 0, true),
            Decision::Commit { coalesced: false }
        );
        // 回归对照策略故意不看 `stalled`：旧实现就是宁可等满 100ms 也不丢帧。
        assert_eq!(
            decide(PresentBackpressure::Strict, 1, true),
            Decision::WaitForSlot
        );
        assert_eq!(
            decide(PresentBackpressure::Strict, 2, false),
            Decision::WaitForSlot
        );
    }

    #[test]
    fn full_queue_wait_follows_the_refresh_period_with_a_floor() {
        // 165Hz：2 × 6.06ms = 12.1ms，被 16ms 下限抬起。
        assert_eq!(
            full_queue_wait(Some(Duration::from_nanos(6_060_606))),
            Duration::from_millis(16)
        );
        // 60Hz：2 × 16.67ms = 33.3ms，超过下限就按刷新算。
        let at_60hz = full_queue_wait(Some(Duration::from_nanos(16_666_667)));
        assert_eq!(at_60hz, Duration::from_nanos(33_333_334));
        // 还没报告 mode：退回下限。宁可早丢一帧，也不把生产者压在等待里。
        assert_eq!(full_queue_wait(None), MIN_FULL_QUEUE_WAIT);
    }

    #[test]
    fn settle_records_waits_coalesces_and_timeouts_separately() {
        let mut pressure = PresentPressure::default();
        // 稳态提交：不计数。
        assert_eq!(
            settle(&mut pressure, Decision::Commit { coalesced: false }, None),
            Admission::Commit
        );
        assert_eq!(pressure, PresentPressure::default());
        // 在飞时直接提交：frame_waits + commits_coalesced，各 +1。
        assert_eq!(
            settle(&mut pressure, Decision::Commit { coalesced: true }, None),
            Admission::Commit
        );
        assert_eq!(pressure.frame_waits, 1);
        assert_eq!(pressure.commits_coalesced, 1);
        assert_eq!(pressure.frame_wait_timeouts, 0);
        // 队列满、等待超时：frame_waits + frame_wait_timeouts。
        assert_eq!(
            settle(&mut pressure, Decision::WaitForSlot, Some(false)),
            Admission::Throttle
        );
        assert_eq!(pressure.frame_waits, 2);
        assert_eq!(pressure.commits_coalesced, 1);
        assert_eq!(pressure.frame_wait_timeouts, 1);
        // 策略不等待：同样记一次丢弃。
        assert_eq!(
            settle(&mut pressure, Decision::Skip, None),
            Admission::Throttle
        );
        assert_eq!(pressure.frame_waits, 3);
        assert_eq!(pressure.frame_wait_timeouts, 2);
    }

    #[test]
    fn full_queue_wait_without_a_callback_times_out_and_throttles() {
        // 两帧在飞、回调未迟到 ⇒ 决定是"有界等待"（上限由刷新周期算出）；
        // 等到上限仍没回调 ⇒ settle 必须给出 Throttle 并计入 frame_wait_timeouts，
        // 语义钉在纯逻辑层，不依赖 backend 的计时实现。
        let mut pressure = PresentPressure::default();
        let decision = decide(PresentBackpressure::Coalesce, MAX_FRAMES_IN_FLIGHT, false);
        assert_eq!(decision, Decision::WaitForSlot);
        assert_eq!(
            full_queue_wait(Some(Duration::from_nanos(6_060_606))),
            Duration::from_millis(16)
        );
        assert_eq!(
            settle(&mut pressure, decision, Some(false)),
            Admission::Throttle
        );
        assert_eq!(pressure.frame_wait_timeouts, 1);
        assert_eq!(pressure.commits_coalesced, 0);
    }

    #[test]
    fn full_queue_wait_that_frees_a_slot_admits_the_frame() {
        let mut pressure = PresentPressure::default();
        let decision = decide(PresentBackpressure::Coalesce, 2, false);
        assert_eq!(
            settle(&mut pressure, decision, Some(true)),
            Admission::CommitAfterWait
        );
        assert_eq!(pressure.frame_wait_timeouts, 0);
        assert_eq!(pressure.frame_waits, 1);
        assert_eq!(pressure.commits_coalesced, 0);
    }

    #[test]
    fn a_static_single_commit_after_idle_is_neither_blocked_nor_counted() {
        // 静态壁纸切换是一次性提交：稳态（in_flight = 0）直接放行，
        // 不产生任何背压计数，也不会引入周期性提交。
        let mut pressure = PresentPressure::default();
        let decision = decide(PresentBackpressure::Coalesce, 0, false);
        assert_eq!(settle(&mut pressure, decision, None), Admission::Commit);
        assert_eq!(pressure, PresentPressure::default());
    }

    #[test]
    fn take_matching_consumes_each_callback_exactly_once() {
        let mut queue: VecDeque<(u64, u32)> = VecDeque::new();
        queue.push_back((3, 30));
        queue.push_back((4, 40));
        let key = |item: &(u64, u32)| item.0;
        assert_eq!(take_matching(&mut queue, 3, key), Some((3, 30)));
        assert_eq!(queue.len(), 1);
        // 重复/迟到事件不得重复计数。
        assert_eq!(take_matching(&mut queue, 3, key), None);
        assert_eq!(take_matching(&mut queue, 4, key), Some((4, 40)));
        assert_eq!(take_matching(&mut queue, 4, key), None);
        // 未知代次。
        assert_eq!(take_matching(&mut queue, 99, key), None);
    }

    #[test]
    fn lost_after_is_three_refresh_periods_with_a_48ms_floor() {
        // 165Hz ≈ 6.06ms/刷新 ⇒ 3 个刷新周期只有 18.2ms，低于下限，取 48ms：
        // 真机切换窗口里合成器停顿 45–48ms 很常见，不能把"慢"误判成"丢"。
        assert_eq!(
            lost_after(Some(Duration::from_micros(6060))),
            MIN_FULL_QUEUE_WAIT * 3
        );
        // 60Hz ⇒ 50ms（3 × 16.67ms，高于下限）。
        assert_eq!(
            lost_after(Some(Duration::from_micros(16667))),
            Duration::from_micros(50001)
        );
        // 刷新率未知：同样用 48ms，不能无限期等。
        assert_eq!(lost_after(None), MIN_FULL_QUEUE_WAIT * 3);
    }

    #[test]
    fn take_matching_falls_back_to_the_oldest_pending_commit() {
        // 真机 BLOCKER 的回归点：回调代次与队首对不上（surface 重建/自愈丢弃
        // 之后）也必须推进在飞计数，否则两帧之后永久卡在 MAX。
        let mut queue: VecDeque<(u64, u32)> = VecDeque::new();
        queue.push_back((3, 30));
        queue.push_back((4, 40));
        // 代次 5 不在队列里，但比队首新 ⇒ 队首就是这次 done 对应的提交。
        assert_eq!(take_matching(&mut queue, 5, |item| item.0), Some((3, 30)));
        assert_eq!(queue.len(), 1);
        // 再来一次：队列只剩 (4,40)，代次 9 仍然只能落到队首。
        assert_eq!(take_matching(&mut queue, 9, |item| item.0), Some((4, 40)));
        assert!(queue.is_empty());
    }

    #[test]
    fn take_matching_ignores_a_late_callback_older_than_the_queue() {
        // 给已丢弃/已重建代次的迟到 done：忽略，且绝不能吞掉队首那条新记录。
        let mut queue: VecDeque<(u64, u32)> = VecDeque::new();
        queue.push_back((7, 70));
        assert_eq!(take_matching(&mut queue, 5, |item| item.0), None);
        assert_eq!(queue.len(), 1);
        assert_eq!(queue.front().copied(), Some((7, 70)));
    }

    #[test]
    fn take_matching_ignores_callbacks_from_a_rebuilt_surface() {
        let mut queue: VecDeque<(u64, u32)> = VecDeque::new();
        queue.push_back((7, 70));
        // surface 重建：在飞回调全部作废（backend 会 clear），旧代次的 done 不命中。
        queue.clear();
        assert_eq!(take_matching(&mut queue, 7, |item| item.0), None);
    }
}
