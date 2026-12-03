//! 统一视觉语言：终端原生配色 + 透明背景（仿 `btop++` 自适应终端主题）。
//!
//! 全部面板背景、主画布与状态栏均使用 [`Color::Reset`] 透传终端原生背景（含毛玻璃/半透明终端），
//! 语义高亮采用标准 ANSI 16 色，确保在深色、浅色及自定义终端主题下均具备高可读性。
//!
//! 全部函数都是纯函数，仅依赖 `model` 的只读类型，可无终端单测。

use crate::model::{ApplyPhase, Connection, NotificationKind};
use ratatui::style::{Color, Modifier, Style};
use ratatui::text::Span;

// ---- 终端原生 ANSI 调色板（Zero Hardcoded RGB） -------------------------------

/// 窗口主画布底色（透传终端原生背景）。
pub const SURFACE_BG: Color = Color::Reset;
/// 卡片/面板底色（透传终端原生背景）。
pub const PANEL_BG: Color = Color::Reset;
/// 次级抬升面板底色（透传终端原生背景）。
pub const PANEL_ELEVATED: Color = Color::Reset;
/// 键帽背景（透传终端原生背景）。
pub const KEYCAP_BG: Color = Color::Reset;
/// 键帽前景（终端青色）。
pub const KEYCAP_FG: Color = Color::Cyan;
/// 信息强调蓝。
pub const INFO: Color = Color::Cyan;
/// 非激活 Tab 底色（透传终端原生背景）。
pub const TAB_INACTIVE_BG: Color = Color::Reset;
/// 边框/分隔线（清晰可见的中灰，适配半透明与深浅终端）。
pub const BORDER: Color = Color::Gray;
/// 聚焦面板边框（终端青色）。
pub const BORDER_ACTIVE: Color = Color::Cyan;
/// 次要信息（标签、提示、页脚，使用 Gray 保证半透明终端下清晰可读）。
pub const MUTED: Color = Color::Gray;
/// 普通文本（跟随终端默认前景色）。
pub const TEXT: Color = Color::Reset;
/// 强调色（终端青色）。
pub const ACCENT: Color = Color::Cyan;
/// 成功/在线/正在使用（终端绿色）。
pub const OK: Color = Color::Green;
/// 警告/进行中/自动让路（终端黄色）。
pub const WARN: Color = Color::Yellow;
/// 错误/断线（终端红色）。
pub const ERROR: Color = Color::Red;
/// 视频类条目（终端品红）。
pub const VIDEO: Color = Color::Magenta;
/// 选中行背景（低眩光深灰条，清晰托底白字）。
pub const SELECT_BG: Color = Color::DarkGray;
/// 选中行前景（纯白）。
pub const SELECT_FG: Color = Color::White;
/// 编辑器光标背景（保留高对比白块，与终端测试契约一致）。
pub const CURSOR_BG: Color = Color::White;
/// 编辑器光标前景。
pub const CURSOR_FG: Color = Color::Black;
/// 顶栏底色（透传终端原生背景）。
pub const BAR_BG: Color = Color::Reset;
/// 断线时顶栏强调色。
pub const OFFLINE_BG: Color = Color::Red;

// ---- 标记字符 ------------------------------------------------------------

/// 列表/输出的"选中行"标记。
pub const SELECT_ROW: &str = "▍";
/// 导航的"当前页"标记。
pub const CURRENT_PAGE: &str = "▸";
/// 未选中占位（显式命名，避免各处裸写空格）。
pub const UNSELECTED: &str = " ";

// ---- 样式（纯函数） ------------------------------------------------------

/// 主画布背景（透传终端原生背景与前景色）。
#[must_use]
pub fn surface_bg() -> Style {
    Style::default()
}

/// 面板背景（透传终端原生背景与前景色）。
#[must_use]
pub fn panel_bg() -> Style {
    Style::default()
}

/// 视频类条目样式。
#[must_use]
pub fn video() -> Style {
    Style::default().fg(VIDEO)
}

/// 边框样式（默认）。
#[must_use]
pub fn border() -> Style {
    Style::default().fg(BORDER)
}

/// 按聚焦态区分边框颜色。
#[must_use]
pub fn border_focused(active: bool) -> Style {
    if active {
        Style::default()
            .fg(BORDER_ACTIVE)
            .add_modifier(Modifier::BOLD)
    } else {
        border()
    }
}

/// 次要文本。
#[must_use]
pub fn muted() -> Style {
    Style::default().fg(MUTED)
}

/// 普通文本（跟随终端默认前景色）。
#[must_use]
pub fn text() -> Style {
    Style::default()
}

/// 强调文本。
#[must_use]
pub fn accent() -> Style {
    Style::default().fg(ACCENT)
}

/// 强调文本 + 加粗。
#[must_use]
pub fn accent_bold() -> Style {
    Style::default().fg(ACCENT).add_modifier(Modifier::BOLD)
}

/// 成功。
#[must_use]
pub fn ok() -> Style {
    Style::default().fg(OK)
}

/// 成功 + 加粗。
#[must_use]
pub fn ok_bold() -> Style {
    Style::default().fg(OK).add_modifier(Modifier::BOLD)
}

/// 正在使用/在线标签（纯前景高亮，无实心底块）。
#[must_use]
pub fn chip_live() -> Style {
    Style::default().fg(OK).add_modifier(Modifier::BOLD)
}

/// 警告标签。
#[must_use]
pub fn chip_warn() -> Style {
    Style::default().fg(WARN).add_modifier(Modifier::BOLD)
}

/// 错误标签。
#[must_use]
pub fn chip_error() -> Style {
    Style::default().fg(ERROR).add_modifier(Modifier::BOLD)
}

/// 信息标签。
#[must_use]
pub fn chip_info() -> Style {
    Style::default().fg(INFO).add_modifier(Modifier::BOLD)
}

/// 键帽徽章样式（终端原生背景 + 青色加粗）。
#[must_use]
pub fn keycap() -> Style {
    Style::default().fg(KEYCAP_FG).add_modifier(Modifier::BOLD)
}

/// 视频标签样式。
#[must_use]
pub fn chip_video() -> Style {
    Style::default().fg(VIDEO)
}

/// 图片标签样式。
#[must_use]
pub fn chip_image() -> Style {
    Style::default().fg(INFO)
}

/// 激活页签样式（终端原生 REVERSED 反显 + 加粗）。
#[must_use]
pub fn chip_tab_active() -> Style {
    Style::default()
        .fg(ACCENT)
        .add_modifier(Modifier::BOLD | Modifier::REVERSED)
}

/// 非激活页签样式。
#[must_use]
pub fn chip_tab_inactive() -> Style {
    Style::default().fg(MUTED)
}

/// 按聚焦态区分面板标题样式（聚焦亮青加粗，未聚焦使用终端默认前景色加粗）。
#[must_use]
pub fn title_focused(active: bool) -> Style {
    if active {
        accent_bold()
    } else {
        Style::default().add_modifier(Modifier::BOLD)
    }
}

/// 根据占比返回平滑仪表盘前景色（绿 < 55%、黄 < 80%、红 >= 80%）。
#[must_use]
pub fn meter_style(ratio: f32) -> Style {
    let r = if ratio.is_finite() {
        ratio.clamp(0.0, 1.0)
    } else {
        0.0
    };
    if r >= 0.80 {
        error()
    } else if r >= 0.55 {
        warn()
    } else {
        ok()
    }
}

/// 细线分段进度条 `Span`（已填 `━` + 空白 `─`，仿 btop++ 仪表风）。
#[must_use]
pub fn bar_spans(ratio: f32, width: usize, fill_style: Style) -> Vec<Span<'static>> {
    let w = width.max(1);
    let r = if ratio.is_finite() {
        ratio.clamp(0.0, 1.0)
    } else {
        0.0
    };
    let filled = ((r * w as f32).round() as usize).min(w);
    let empty = w.saturating_sub(filled);
    let mut out = Vec::with_capacity(2);
    if filled > 0 {
        out.push(Span::styled("━".repeat(filled), fill_style));
    }
    if empty > 0 {
        out.push(Span::styled("─".repeat(empty), border()));
    }
    out
}

/// 警告。
#[must_use]
pub fn warn() -> Style {
    Style::default().fg(WARN)
}

/// 警告 + 加粗。
#[must_use]
pub fn warn_bold() -> Style {
    Style::default().fg(WARN).add_modifier(Modifier::BOLD)
}

/// 错误。
#[must_use]
pub fn error() -> Style {
    Style::default().fg(ERROR)
}

/// 错误 + 加粗。
#[must_use]
pub fn error_bold() -> Style {
    Style::default().fg(ERROR).add_modifier(Modifier::BOLD)
}

/// 选中行（柔和深灰底 + 纯白加粗：低眩光、高对比）。
#[must_use]
pub fn selected_row() -> Style {
    Style::default()
        .bg(SELECT_BG)
        .fg(SELECT_FG)
        .add_modifier(Modifier::BOLD)
}

/// 编辑器光标（高对比反显块）。
#[must_use]
pub fn cursor() -> Style {
    Style::default()
        .bg(CURSOR_BG)
        .fg(CURSOR_FG)
        .add_modifier(Modifier::BOLD)
}

/// 顶栏/底栏样式（透传终端原生背景与前景色）。
#[must_use]
pub fn bar_bg() -> Style {
    Style::default()
}

/// 断线顶栏样式（终端红反显，一眼可见）。
#[must_use]
pub fn offline_bar_bg() -> Style {
    Style::default()
        .fg(OFFLINE_BG)
        .add_modifier(Modifier::BOLD | Modifier::REVERSED)
}

/// 连接状态样式（顶栏/底栏共用）。
#[must_use]
pub fn connection_style(conn: &Connection) -> Style {
    match conn {
        Connection::Online => ok_bold(),
        Connection::Offline(_) => error_bold(),
        Connection::Reconnecting => warn_bold(),
    }
}

/// 底栏通知样式（按级别着色，无通知为默认文本）。
#[must_use]
pub fn notification_style(kind: Option<NotificationKind>) -> Style {
    match kind {
        Some(NotificationKind::Error) => error(),
        Some(NotificationKind::Warn) => warn(),
        _ => text(),
    }
}

/// 应用生命周期样式（Sending/Accepted=警告，Applied=成功，Failed=错误加粗）。
#[must_use]
pub fn apply_phase_style(phase: &ApplyPhase) -> Style {
    match phase {
        ApplyPhase::Sending | ApplyPhase::Accepted => warn(),
        ApplyPhase::Applied => ok_bold(),
        ApplyPhase::Failed(_) => error_bold(),
    }
}

/// 等宽进度条（`ratio` 自动钳制在 `0.0..=1.0`）。
#[must_use]
pub fn progress_bar(ratio: f32, width: usize) -> String {
    let w = width.max(1);
    let r = if ratio.is_finite() {
        ratio.clamp(0.0, 1.0)
    } else {
        0.0
    };
    let filled = ((r * w as f32).round() as usize).min(w);
    format!("[{}{}]", "█".repeat(filled), "░".repeat(w - filled))
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::expect_used)]

    use super::*;

    #[test]
    fn selected_and_cursor_styles_are_distinct_from_plain() {
        assert_ne!(selected_row(), Style::default());
        assert_ne!(cursor(), Style::default());
        assert_ne!(selected_row(), cursor());
    }

    #[test]
    fn connection_styles_differ_per_state() {
        let online = connection_style(&Connection::Online);
        let offline = connection_style(&Connection::Offline("x".into()));
        let retry = connection_style(&Connection::Reconnecting);
        assert_ne!(online, offline);
        assert_ne!(online, retry);
        assert_ne!(offline, retry);
    }

    #[test]
    fn apply_phase_styles_follow_lifecycle() {
        assert_eq!(apply_phase_style(&ApplyPhase::Sending), warn());
        assert_eq!(apply_phase_style(&ApplyPhase::Accepted), warn());
        assert_eq!(apply_phase_style(&ApplyPhase::Applied), ok_bold());
        assert_ne!(apply_phase_style(&ApplyPhase::Failed("x".into())), warn());
    }

    #[test]
    fn progress_bar_renders_clamped_width() {
        assert_eq!(progress_bar(1.0, 10), "[██████████]");
        assert_eq!(progress_bar(0.0, 10), "[░░░░░░░░░░]");
        assert_eq!(progress_bar(0.5, 10), "[█████░░░░░]");
        assert_eq!(progress_bar(f32::NAN, 4), "[░░░░]");
    }

    #[test]
    fn theme_uses_terminal_native_background_and_ansi_colors() {
        assert_eq!(SURFACE_BG, Color::Reset);
        assert_eq!(PANEL_BG, Color::Reset);
        assert_eq!(BAR_BG, Color::Reset);
        assert!(surface_bg().bg.is_none());
        assert!(panel_bg().bg.is_none());
        assert!(bar_bg().bg.is_none());
        assert!(text().fg.is_none());

        for st in [
            surface_bg(),
            panel_bg(),
            bar_bg(),
            offline_bar_bg(),
            text(),
            muted(),
            accent(),
            accent_bold(),
            ok(),
            ok_bold(),
            warn(),
            warn_bold(),
            error(),
            error_bold(),
            video(),
            border(),
            border_focused(true),
            chip_live(),
            chip_warn(),
            chip_error(),
            chip_info(),
            chip_video(),
            chip_image(),
            chip_tab_active(),
            chip_tab_inactive(),
            keycap(),
            selected_row(),
        ] {
            assert!(!matches!(st.fg, Some(Color::Rgb(_, _, _))));
            assert!(!matches!(st.bg, Some(Color::Rgb(_, _, _))));
        }
    }
}
