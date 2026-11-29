//! `liuguang-timeline-probe`：读取 Denial 帧时间线授予节拍的小工具。
//!
//! 用法：`liuguang-timeline-probe [秒数]`（默认 6 秒）。
//! 不创建任何表面，只绑定时间线管理器与一个输出，因此不会影响用户画面。

fn main() {
    let seconds = std::env::args()
        .nth(1)
        .map(|raw| raw.parse::<u64>().unwrap_or(6))
        .unwrap_or(6);
    match liuguang_wayland::timeline::probe(seconds) {
        Ok(stats) => {
            println!(
                "manager_present={} output={:?} grants={} epochs={} period_ns={:?} latch_interval_ns={:?} target_minus_latch_ns={:?} lead_ns={:?} rate_hz={:?} target_interval_min_ns={:?} target_interval_p50_ns={:?} target_interval_p95_ns={:?} target_interval_max_ns={:?}",
                stats.manager_present,
                stats.output,
                stats.grants,
                stats.epochs,
                stats.period_ns,
                stats.latch_interval_ns,
                stats.target_minus_latch_ns,
                stats.lead_ns,
                stats.grant_rate_hz,
                stats.target_interval_min_ns,
                stats.target_interval_p50_ns,
                stats.target_interval_p95_ns,
                stats.target_interval_max_ns,
            );
        }
        Err(error) => {
            eprintln!("探针失败: {error}");
            std::process::exit(2);
        }
    }
}
