//! 守护进程的纯函数与小类型：视频/配置决策。
//!
//! 这些函数不碰 `Runtime` 状态，只做"输入 → 输出"的判定，从 `daemon.rs` 顶部
//! 迁出，降低主文件体积；可见性 `pub(super)`：只给 `daemon` 模块用。

use liuguang_core::config::Config;
use liuguang_display::DisplayBackend;
use liuguang_media::video::DecoderKind;
use std::path::Path;
use std::time::Duration;

pub(super) fn default_persisted_brightness() -> f64 {
    1.0
}

/// 解析适配模式名（CLI/IPC/持久化共用）。
#[must_use]
pub(super) fn parse_fit(name: &str) -> Option<liuguang_core::config::FitMode> {
    // 兼容历史状态文件里的 Debug 名（"Cover"/"Contain"/...）以及用户输入的大小写；
    // 持久化统一写小写（见 `FitMode::as_str`），这里只做宽松读取。
    match name.to_ascii_lowercase().as_str() {
        "cover" => Some(liuguang_core::config::FitMode::Cover),
        "contain" => Some(liuguang_core::config::FitMode::Contain),
        "stretch" => Some(liuguang_core::config::FitMode::Stretch),
        "center" => Some(liuguang_core::config::FitMode::Center),
        _ => None,
    }
}

/// 8K 级 H.264 的**产品级告警**（`None` = 没有这个问题）。
///
/// 事实依据：NVDEC 的 H.264 硬解上限是 4096 像素宽，7680×4320 的 H.264 只能软解；
/// 8K **HEVC** 可以硬解。具体吞吐/CPU/内存数字随机器与素材变化，只写在
/// `docs/VERIFICATION_2026-11-22_MATRIX.md` 里 —— 面向用户的文案只陈述确定事实，
/// 免得下次复跑数字一变就变成"文档说谎"。
///
/// 判据：容器头（[`crate::probe`]）里的宽 > 4096 且编码属于 H.264 家族。
/// **不用** `MediaInfo.codec` 作为唯一依据：软解路径曾把它写死成 `"h264"`，
/// 单靠它会误报；两条都拿不到时才退回 `MediaInfo`。
pub(super) fn eight_k_h264_alert(
    path: &Path,
    info: &liuguang_core::types::MediaInfo,
) -> Option<String> {
    let details = crate::probe::probe(path, "video");
    let width = details
        .as_ref()
        .map_or(info.width, |d| d.width.max(info.width));
    let height = details
        .as_ref()
        .map_or(info.height, |d| d.height.max(info.height));
    let codec = details
        .as_ref()
        .and_then(|d| d.codec.clone())
        .or_else(|| info.codec.clone())
        .unwrap_or_default()
        .to_ascii_lowercase();
    let is_h264 = codec.contains("h264") || codec.contains("avc");
    if width > 4096 && is_h264 {
        // 只陈述**确定的事实**：具体 fps/核数/内存随机器与素材变化（t21 F5 指出旧文案
        // 里的硬编码数字与复跑结果不符），一律不写死。
        Some(format!(
            "{width}×{height} H.264 超出 NVDEC 的 H.264 解码上限（4096 像素宽），\
             只能软件解码：解码速度会明显跟不上、并占用较多 CPU 与内存；\
             建议改用 HEVC 版本（同尺寸可硬解）"
        ))
    } else {
        None
    }
}

/// VA-API 打开失败是否是**源本身的能力问题**（换节点也无解）。
///
/// 判据是解码器给出的结论，不是字符串猜测式归因：
/// - `10bit`：P010/YUV420P10 源在整个解码/RGB 链路上都只支持 8bit NV12；
/// - `没有可用的 VA-API 硬件解码器`：该编码在本机 ffmpeg 构建里没有硬解实现。
///
/// 其余（节点被占、修饰符不被合成器接受、首帧超时）都是**环境**问题，
/// 换节点/换路径可能就好了 —— 那些必须继续回退。
///
/// 下面这个自由函数判断 `[media].video_vaapi`（含 `LIUGUANG_VIDEO_VAAPI` 覆盖）
/// 是否允许 VA-API 零拷贝：构造期（还没有 `Runtime`）与含 `&self` 的判定都要用
/// 同一份规则，否则"判定用的路径"与"播放用的路径"会分叉（t33 / t37）。
///
/// 自由函数版本：构造期（还没有 `Runtime`）与含 `&self` 的判定都要用同一份规则，
/// 否则"判定用的路径"与"播放用的路径"会分叉（t33 / t37）。
/// 内容帧率与输出刷新率不是整数倍时，返回一句可执行的提示（否则 `None`）。
///
/// 165 Hz 面板上播 30 fps：每帧占 **5.5** 个刷新周期，合成器只能让每帧交替停留
/// 5 个或 6 个周期（30.30 / 36.36 ms 交替，周期约 6 ms 的节拍跳动，慢摇镜头最明显）。
/// 这不是丢帧：daemon 侧按内容帧率稳定提交（实测 33.3 ms ±0.2 ms、零丢弃），
/// 抖动来自"刷新周期就近取整"。60 fps 在 165 Hz 上是 2.75 个周期，因帧密而观感较轻；
/// 60 Hz 下 30 fps 正好 2.0 个周期，完全均匀——所以提示里给的是整数倍候选。
pub(super) fn refresh_beat_note(source_fps: Option<f64>, refresh_hz: f64) -> Option<String> {
    let fps = source_fps?;
    if !(fps.is_finite() && fps > 1.0) || !(refresh_hz.is_finite() && refresh_hz > 1.0) {
        return None;
    }
    let ratio = refresh_hz / fps;
    if ratio < 1.5 {
        return None;
    }
    // 0.5% 的容差：165.002/30 = 5.5001 要按 5.5 处理，59.94/30 = 1.998 要当成 2 倍
    // （否则 NTSC 素材会被误报）。
    let residual = (ratio - ratio.round()).abs();
    if residual <= ratio * 0.005 {
        return None;
    }
    let multiples: Vec<String> = [2.0, 3.0, 4.0, 5.0]
        .into_iter()
        .map(|multiple| fps * multiple)
        .filter(|hz| *hz <= refresh_hz + 0.5)
        .map(|hz| format!("{hz:.0}"))
        .collect();
    let suggestion = if multiples.is_empty() {
        String::new()
    } else {
        format!("（如 {} Hz 可完全消除）", multiples.join(" / "))
    };
    Some(format!(
        "视频 {fps:.3} fps 与输出 {refresh_hz:.3} Hz 不是整数倍：每帧 {ratio:.2} 个刷新周期，\
         合成器只能交替停留 {:.0} / {:.0} 个周期，慢摇镜头会有约 {:.1} ms 的节拍跳动；\
         把输出刷新率切到该帧率的整数倍{suggestion}",
        ratio.floor(),
        ratio.ceil(),
        1000.0 / refresh_hz
    ))
}

pub(super) fn vaapi_setting_enabled_in(config: &Config) -> bool {
    let setting = std::env::var("LIUGUANG_VIDEO_VAAPI")
        .ok()
        .filter(|value| !value.trim().is_empty())
        .unwrap_or_else(|| config.media.video_vaapi.clone());
    let lowered = setting.trim().to_ascii_lowercase();
    !matches!(lowered.as_str(), "off" | "0" | "false" | "no" | "none")
}

/// 启动期的默认解码路径（只用作**默认值/日志**）。
///
/// 真正的判定必须按输出求值（[`Runtime::playback_consumer`]）：VAAPI 构建 +
/// `LIUGUANG_VIDEO_VAAPI=off` 时，设备探测仍然说 Vaapi，但这条输出实际走
/// GStreamer —— 转码产物要跟着后者走（t37 F2）。
pub(super) fn startup_consumer(
    config: &Config,
    backend: &dyn DisplayBackend,
) -> crate::compat::DecodeConsumer {
    // 复用短命子进程探测（`--internal-probe-vaapi`）：既避免在主进程加载 libLLVM/Mesa，
    // 又保证"编了 vaapi 但本机无可用设备"时启动期转码目标与真实播放路径一致。
    let probed = crate::compat::detect_consumer();
    crate::compat::DecodeConsumer::for_playback(
        cfg!(feature = "vaapi"),
        vaapi_setting_enabled_in(config),
        backend.supports_dmabuf_scanout(),
        probed,
    )
}

#[cfg(feature = "vaapi")]
pub(super) fn vaapi_rejection_is_permanent(message: &str) -> bool {
    message.contains("10bit") || message.contains("没有可用的 VA-API 硬件解码器")
}

/// 解码器类别 → `status.decoder` 里的短名（可观测）。
///
/// 不加 feature 门：`attach_video_player`（两条生产线共用）在**默认构型**下
/// 也会编译，它要用这个名字拼 `status.decoder`。
// 默认（无 gstreamer / vaapi）构型下视频链路整体不可用，这两个只在带 feature 时被调用；
// 用 allow 而不是 cfg 门控：它们的**签名与语义**与 feature 无关，门控会让三种构型
// 编译出不同的 API 形状，反而更难维护。
#[cfg_attr(not(any(feature = "gstreamer", feature = "vaapi")), allow(dead_code))]
pub(super) fn decoder_kind_name(kind: DecoderKind) -> &'static str {
    match kind {
        DecoderKind::Vaapi => "vaapi",
        DecoderKind::Software => "software",
        DecoderKind::Mock => "mock",
        DecoderKind::None => "none",
    }
}

/// 视频生产者类别（`show_video_with` 的唯一决策点，纯函数便于无硬件单测）。
#[cfg(feature = "gstreamer")]
#[derive(Debug, PartialEq, Eq)]
pub(super) enum ProducerKind {
    /// 系统内存 NV12/RGBA（不碰 DMA-BUF）。
    Cpu,
    /// 按环境变量 `LIUGUANG_VIDEO_DMABUF` 决定，可尝试直通。
    Auto,
    /// RGBA 像素级处理（旋转等）。
    Rgba,
}

/// **生产者必须与显示后端的实际能力一致**（2026-10-20 审核 P1-1）。
///
/// 直通扫描输出已从显示侧移除，但 `DrmKmsBackend` 之外还可能有接受直通的后端，
/// 所以判据是 [`DisplayBackend::supports_dmabuf_scanout`] 的返回值，而不是环境变量。
/// 遗留 `LIUGUANG_VIDEO_DMABUF=1` 的旧 unit 若仍按直通协商开管线，每一帧都会被
/// 显示侧拒绝 ⇒ 视频从"能播"回归成"播不了"。
///
/// 优先级保持与历史一致：需要像素级变换（旋转/亮度）⇒ RGBA；已闩死/后端不支持 ⇒ CPU；否则 Auto。
#[cfg(feature = "gstreamer")]
pub(super) fn producer_kind(
    force_cpu: bool,
    backend_dmabuf: bool,
    needs_pixel_transform: bool,
) -> ProducerKind {
    if needs_pixel_transform {
        ProducerKind::Rgba
    } else if force_cpu || !backend_dmabuf {
        ProducerKind::Cpu
    } else {
        ProducerKind::Auto
    }
}

/// `performance.max_cache_mb` → 预加载缓存的**字节**预算。
///
/// 这是"应用缓存软预算"（计划 §10 注释），不是整机内存限制：预算只约束
/// [`liuguang_media::prepared::PreloadCache`] 里**解码后**的图片缓冲总字节数。
pub(super) fn preload_budget_bytes(config: &Config) -> usize {
    (config.performance.max_cache_mb as usize).saturating_mul(1024 * 1024)
}

/// 轮换预解码的提前窗口（只在即将切图前 15 秒才提前解下一张，避免长间隔期间白占 ~32 MiB）。
pub(super) const PRELOAD_LEAD_TIME: Duration = Duration::from_secs(15);

/// 预解码内存软水位：当 `RSS + 预估解码帧 > 116 MiB` 时跳过预解码（切图时再同步解码）。
pub(super) const PRELOAD_RSS_SOFT_LIMIT_BYTES: u64 = 116 * 1024 * 1024;

/// "文件还是不是预加载时那一份"的凭据。
///
/// 预加载与显示之间隔着一次轮换（默认间隔 600s）。素材被换掉却仍命中缓存，
/// 用户看到的就是**上一版的像素**——而且没有任何日志会说这件事。
/// 因此命中前必须核对，宁可多重做一次同步解码。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) struct FileStamp {
    /// 字节数。
    len: u64,
    /// 修改时间（某些文件系统不给 ⇒ 只比长度）。
    mtime: Option<std::time::SystemTime>,
}

/// 读取 [`FileStamp`]；不可 stat 时返回 `None`（调用方按"不命中"处理）。
pub(super) fn file_stamp(path: &Path) -> Option<FileStamp> {
    let meta = std::fs::metadata(path).ok()?;
    Some(FileStamp {
        len: meta.len(),
        mtime: meta.modified().ok(),
    })
}

/// 配置 → 解码器策略（解码器守卫的配置入口）。
///
/// - `disabled`：只允许软解（配置意图优先）。
/// - `required`：必须硬解，拿不到就报错（**不接受**任何软解回退）。
/// - `auto`：硬解优先，是否允许软解回退由 `media.software_decode_fallback` 决定；
///   允许时也必须大声告警。
#[cfg(feature = "gstreamer")]
pub(super) fn video_policy(config: &Config) -> liuguang_media::gstreamer::DecoderPolicy {
    use liuguang_core::config::HardwareDecode;
    match config.media.hardware_decode {
        HardwareDecode::Disabled => liuguang_media::gstreamer::DecoderPolicy {
            prefer_software: true,
            require_hardware: false,
            allow_software_fallback: true,
        },
        HardwareDecode::Required => liuguang_media::gstreamer::DecoderPolicy {
            prefer_software: false,
            require_hardware: true,
            allow_software_fallback: false,
        },
        HardwareDecode::Auto => liuguang_media::gstreamer::DecoderPolicy {
            prefer_software: false,
            require_hardware: false,
            allow_software_fallback: config.media.software_decode_fallback,
        },
    }
}

/// 为「播放节奏对齐刷新率整数分频」挑一个节奏系数（`1.0` 表示不必改）。
///
/// 返回 `Some(rate)` 的条件（全部满足才动播放速度）：
/// - 内容帧率与刷新率**不是**整数倍（整数倍时合成器本来就能均匀停留）；
/// - 刷新率至少是内容帧率的 1.9 倍（低于两倍没有可对齐的空间）；
/// - 按 `round(refresh/fps)` 分频后的节奏比原速慢，且慢不超过 10%
///   （`0.90..1.0`，恰好整分频时不算）；
/// - 从不为提速而改节奏（提速要靠丢帧，画面会跳）。
///
/// 例：`165.002 Hz + 30 fps → 0.9167`（27.5 fps，每帧 6 个刷新周期）；
/// `60 Hz + 30 fps → None`（本来 2 个周期）；`144 Hz + 60 fps → None`（需提速）。
pub(super) fn refresh_matched_pace_rate(refresh_hz: f64, source_fps: f64) -> Option<f64> {
    if !refresh_hz.is_finite() || !source_fps.is_finite() {
        return None;
    }
    if refresh_hz <= 0.0 || source_fps <= 0.0 {
        return None;
    }
    let ratio = refresh_hz / source_fps;
    if ratio < 1.9 {
        return None;
    }
    let divisor = ratio.round();
    if divisor < 2.0 {
        return None;
    }
    let paced_fps = refresh_hz / divisor;
    let rate = paced_fps / source_fps;
    if !(0.90..=1.0).contains(&rate) || (rate - 1.0).abs() < 0.005 {
        return None;
    }
    Some(rate)
}

#[cfg(test)]
mod tests {
    use super::{refresh_beat_note, refresh_matched_pace_rate};

    #[test]
    fn refresh_beat_note_flags_165hz_thirty_fps() {
        let note = refresh_beat_note(Some(30.0), 165.002).expect("5.5 个刷新周期必须提示");
        assert!(note.contains("5.50"), "实际: {note}");
        assert!(
            note.contains("60 /"),
            "候选里必须给出能整除的刷新率: {note}"
        );
        assert!(note.contains("Hz 可完全消除"), "实际: {note}");
    }

    #[test]
    fn refresh_beat_note_is_silent_on_integer_multiples() {
        assert!(refresh_beat_note(Some(30.0), 60.0).is_none());
        assert!(refresh_beat_note(Some(60.0), 120.0).is_none());
        // 59.94 与 30 的比例是 1.998，按整数倍处理（NTSC 素材不该被误报）。
        assert!(refresh_beat_note(Some(30.0), 59.94).is_none());
    }

    #[test]
    fn refresh_beat_note_flags_165hz_sixty_fps() {
        assert!(refresh_beat_note(Some(60.0), 165.002).is_some());
    }

    #[test]
    fn refresh_beat_note_ignores_unknown_or_degenerate_values() {
        assert!(refresh_beat_note(None, 165.002).is_none());
        assert!(refresh_beat_note(Some(0.0), 165.002).is_none());
        assert!(refresh_beat_note(Some(f64::NAN), 165.002).is_none());
        assert!(refresh_beat_note(Some(30.0), 0.0).is_none());
        assert!(refresh_beat_note(Some(30.0), f64::INFINITY).is_none());
        // 内容比刷新快（30 fps 播在 24 Hz 屏上）不在本提示的职责里。
        assert!(refresh_beat_note(Some(30.0), 24.0).is_none());
    }
    #[test]
    fn pace_rate_matches_165hz_panels() {
        // 165.002 / 30 = 5.5 → 6 分频 = 27.5 fps → 0.9167 倍速。
        let rate = refresh_matched_pace_rate(165.002, 30.0).expect("5.5 个周期需要对齐");
        assert!((rate - 0.9167).abs() < 1e-3, "实际 {rate}");
        // 60 → 165/3 = 55 fps → 同样 0.9167 倍速。
        let rate = refresh_matched_pace_rate(165.002, 60.0).expect("2.75 个周期需要对齐");
        assert!((rate - 0.9167).abs() < 1e-3, "实际 {rate}");
    }

    #[test]
    fn pace_rate_leaves_integer_multiples_alone() {
        assert!(refresh_matched_pace_rate(60.0, 30.0).is_none());
        assert!(refresh_matched_pace_rate(120.0, 60.0).is_none());
        assert!(refresh_matched_pace_rate(59.94, 30.0).is_none());
        // 24 fps 在 165 Hz 上是 6.875 个周期（交替停 6/7 个，抖动 23%）：
        // 压到 7 个周期只要慢 1.8%，属于"该对齐"的典型。
        let rate = refresh_matched_pace_rate(165.002, 24.0).expect("6.875 个周期该对齐");
        assert!((rate - 0.982).abs() < 1e-3, "实际 {rate}");
    }

    #[test]
    fn pace_rate_never_speeds_up_and_ignores_bad_input() {
        // 144/60：整分频要提速到 72 fps，拒绝。
        assert!(refresh_matched_pace_rate(144.0, 60.0).is_none());
        // 144/30 = 4.8 → 5 分频 = 28.8 fps（慢 4%），接受。
        let rate = refresh_matched_pace_rate(144.0, 30.0).expect("4.8 个周期可以对齐");
        assert!((rate - 0.96).abs() < 1e-3, "实际 {rate}");
        assert!(refresh_matched_pace_rate(f64::NAN, 30.0).is_none());
        assert!(refresh_matched_pace_rate(0.0, 30.0).is_none());
        assert!(refresh_matched_pace_rate(165.002, 0.0).is_none());
        assert!(refresh_matched_pace_rate(165.002, f64::INFINITY).is_none());
    }
}
