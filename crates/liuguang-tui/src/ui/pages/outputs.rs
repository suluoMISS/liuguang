//! 显示器 Outputs：每个输出的状态、上屏计数、一键应用/下一张/取消只放、实时画质适配。

use crate::model::{AppState, Focus, pause_reason_label, split_media_path};
use crate::ui::theme as th;
use crate::ui::widgets::text::{pad_display, truncate_display};
use crate::ui::widgets::{disabled_note, section_focused, section_inner_cols, text_line};
use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::text::{Line, Span};

/// 主体：输出列表（含通道状态/壁纸/暂停原因/上屏计数）+ 实时适配操作提示。
pub fn render(f: &mut Frame, area: Rect, st: &AppState) {
    let cols = section_inner_cols(area);
    let mut lines = Vec::new();
    if st.outputs.outputs.is_empty() {
        lines.push(Line::from(Span::styled(
            if st.connection.is_online() {
                " （daemon 未报告任何输出；HeadlessReady）"
            } else {
                " （断线：输出列表可能过期；按 e 重连）"
            },
            th::muted(),
        )));
    }
    for (i, o) in st.outputs.outputs.iter().enumerate() {
        let selected = i == st.outputs_cursor || st.selected_output.as_deref() == Some(&o.name);
        let ch = st.status.channels.iter().find(|c| c.output == o.name);
        let pinned = ch.is_some_and(|c| c.pinned);
        let state_label = match ch {
            Some(c) if c.paused => c
                .pause_reason
                .as_deref()
                .map(pause_reason_label)
                .unwrap_or("已暂停"),
            Some(c) => c.state.as_str(),
            None if o.connected => "未接管",
            None => "已断开",
        };
        let mode = ch
            .and_then(|c| c.mode.as_deref())
            .or(o.mode.as_deref())
            .unwrap_or("-");
        let media_name = ch
            .and_then(|c| c.media.as_deref())
            .map(|p| split_media_path(p).0)
            .unwrap_or("（无画面）");
        let pin_tag = if pinned { " 📌只放" } else { "" };
        let present = st
            .metrics
            .channels
            .iter()
            .find(|m| m.output == o.name)
            .map(|m| format!(" · 上屏 {}/{}", m.present_ok, m.presented))
            .unwrap_or_default();
        if selected {
            let text = truncate_display(
                &format!(
                    "{} {} · {} · {} · {}{}{}",
                    th::SELECT_ROW,
                    o.name,
                    state_label,
                    mode,
                    media_name,
                    pin_tag,
                    present
                ),
                cols,
            );
            lines.push(Line::from(Span::styled(
                pad_display(&text, cols),
                th::selected_row(),
            )));
        } else {
            let text = truncate_display(
                &format!(
                    " {} {} · {} · {} · {}{}{}",
                    if o.connected { "●" } else { "○" },
                    o.name,
                    state_label,
                    mode,
                    media_name,
                    pin_tag,
                    present
                ),
                cols,
            );
            lines.push(Line::from(Span::styled(
                text,
                if o.connected { th::text() } else { th::muted() },
            )));
        }
    }
    lines.push(text_line("", cols));
    lines.push(Line::from(
        vec![
            Span::styled(" 画面亮度  ", th::muted()),
            Span::styled(
                format!("{}% ", st.transform.brightness_percent()),
                th::accent_bold(),
            ),
        ]
        .into_iter()
        .chain(th::bar_spans(
            st.transform.brightness,
            cols.saturating_sub(26).clamp(8, 18),
            th::accent(),
        ))
        .collect::<Vec<_>>(),
    ));
    if st.selected_output.is_none() {
        lines.push(disabled_note("尚未选择输出：操作会被拒绝并给出提示", cols));
    }
    if !st.outputs.outputs.iter().any(|o| o.connected) {
        lines.push(disabled_note(
            "没有**已连接**的输出：应用会被 daemon 拒绝",
            cols,
        ));
    }
    let footer = format!("共 {} 个输出", st.outputs.outputs.len());
    section_focused(
        f,
        area,
        "显示器",
        Some(&footer),
        st.focus == Focus::List,
        lines,
    );
}
