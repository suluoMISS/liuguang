//! 播放列表 Playlists：模式选择器（←/→）+ 列表浏览/编辑（`A` 下发运行时 / `S` 保存配置）。

use crate::model::{AppState, Focus, PlayMode};
use crate::ui::theme as th;
use crate::ui::widgets::text::{display_width, pad_display, truncate_display};
use crate::ui::widgets::{
    disabled_note, kv_w, render_scrollbar, section_focused, section_inner_cols, text_line,
};
use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::Modifier;
use ratatui::text::{Line, Span};

/// 主体。
pub fn render(f: &mut Frame, area: Rect, st: &AppState) {
    let cols = section_inner_cols(area);
    let mut lines = Vec::new();
    // **t67：页顶三选一模式选择器**（←/→ 立即生效）。
    lines.push(mode_selector_line(st, cols));
    lines.push(Line::from(Span::styled("─".repeat(cols), th::border())));
    if st.playlists.is_empty() {
        lines.push(Line::from(Span::styled(
            if st.connection.is_online() {
                " （当前无播放列表：按 n 新建）"
            } else {
                " （断线：无法读取播放列表）"
            },
            th::muted(),
        )));
    }
    for (i, p) in st.playlists.iter().enumerate() {
        let selected = i == st.playlists_cursor;
        let out_suffix = p
            .output
            .as_ref()
            .map(|o| format!(" · {o}"))
            .unwrap_or_default();
        if selected {
            let text = truncate_display(
                &format!(
                    "▍ {} · {} 项 · {} · {}s{out_suffix}",
                    p.name,
                    p.entries.len(),
                    p.mode,
                    p.interval_seconds
                ),
                cols,
            );
            lines.push(Line::from(Span::styled(
                pad_display(&text, cols),
                th::selected_row(),
            )));
        } else {
            let meta = format!(
                "{} 项 · {} · {}s{out_suffix}",
                p.entries.len(),
                p.mode,
                p.interval_seconds
            );
            let meta_w = display_width(&meta);
            let name_budget = cols.saturating_sub(meta_w + 5).max(6);
            let name = truncate_display(&p.name, name_budget);
            let used = 2 + display_width(&name);
            let mut spans = vec![Span::raw("  "), Span::styled(name, th::text())];
            if cols > used + meta_w + 1 {
                let gap = cols - used - meta_w;
                spans.push(Span::raw(" ".repeat(gap)));
                spans.push(Span::styled(meta, th::muted()));
            }
            lines.push(Line::from(spans));
        }
    }
    lines.push(text_line("", cols));
    if let Some(edit) = &st.playlist_edit {
        lines.push(Line::from(vec![
            Span::styled(" ✎ 编辑中：", th::warn_bold()),
            Span::styled(
                truncate_display(
                    &format!(
                        "{}{}",
                        edit.name,
                        edit.id
                            .as_ref()
                            .map(|i| format!("（{i}）"))
                            .unwrap_or_else(|| "（新建）".to_string())
                    ),
                    cols.saturating_sub(12),
                ),
                th::text().add_modifier(Modifier::BOLD),
            ),
        ]));
        lines.push(kv_w("模式", &edit.mode, cols, 14));
        lines.push(kv_w(
            "间隔/播完",
            &format!("{} 秒 · {}", edit.interval_seconds, edit.on_video_end),
            cols,
            14,
        ));
        lines.push(kv_w(
            "输出/防重复",
            &format!(
                "{} · {}",
                edit.output.as_deref().unwrap_or("(默认)"),
                if edit.no_repeat {
                    "禁止连播同项"
                } else {
                    "允许重复"
                }
            ),
            cols,
            14,
        ));
        lines.push(kv_w(
            "条目",
            &format!("{} 项", edit.entries.len()),
            cols,
            14,
        ));
        lines.push(Line::from(vec![
            Span::raw(" "),
            Span::styled("[A]", th::keycap()),
            Span::styled(" 应用运行时  ", th::muted()),
            Span::styled("[S]", th::keycap()),
            Span::styled(" 保存  ", th::muted()),
            Span::styled("[Esc]", th::keycap()),
            Span::styled(" 放弃  ", th::muted()),
            Span::styled("[c]", th::keycap()),
            Span::styled(" 清空  ", th::muted()),
            Span::styled("[?]", th::keycap()),
            Span::styled(" 高级", th::muted()),
        ]));
    }
    let footer = format!("共 {} 个", st.playlists.len());
    section_focused(
        f,
        area,
        "播放列表",
        Some(&footer),
        st.focus == Focus::List,
        lines,
    );
    let viewport = area.height.saturating_sub(8).max(1) as usize;
    render_scrollbar(f, area, st.playlists.len(), st.playlists_cursor, viewport);
}

/// 详情栏。
pub fn render_detail(f: &mut Frame, area: Rect, st: &AppState) {
    let cols = section_inner_cols(area);
    let focused = st.focus == Focus::Detail;
    // 键最长「禁止连续重复」（显示宽 12）：统一 12 列对齐
    let kv = |k: &str, v: &str, c: usize| kv_w(k, v, c, 12);
    let mut lines = Vec::new();
    if let Some(edit) = &st.playlist_edit {
        lines.push(Line::from(Span::styled(
            truncate_display(&format!(" ✎ 编辑：{}", edit.name), cols),
            th::warn_bold(),
        )));
        lines.push(kv("ID", edit.id.as_deref().unwrap_or("(新建)"), cols));
        lines.push(kv("条目", &edit.entries.len().to_string(), cols));
        lines.push(kv("模式", &edit.mode, cols));
        lines.push(kv("间隔", &format!("{} 秒", edit.interval_seconds), cols));
        lines.push(kv("播完行为", &edit.on_video_end, cols));
        lines.push(kv("输出", edit.output.as_deref().unwrap_or("(默认)"), cols));
        lines.push(kv(
            "禁止连续重复",
            if edit.no_repeat { "是" } else { "否" },
            cols,
        ));
        lines.push(text_line("", cols));
        for (i, id) in edit.entries.iter().enumerate() {
            let mark = if i == edit.cursor { "▍" } else { " " };
            let row_text = truncate_display(&format!("{mark}{id}"), cols);
            if i == edit.cursor {
                lines.push(Line::from(Span::styled(
                    pad_display(&row_text, cols),
                    th::selected_row(),
                )));
            } else {
                lines.push(Line::from(Span::styled(row_text, th::text())));
            }
        }
        lines.push(text_line("", cols));
        lines.push(disabled_note("A = 下发（只改运行时）；S 才写入配置", cols));
        section_focused(f, area, "列表详情", None, focused, lines);
        return;
    }
    match st.playlists.get(st.playlists_cursor) {
        Some(p) => {
            lines.push(Line::from(Span::styled(
                truncate_display(&format!(" {}", p.name), cols),
                th::text().add_modifier(Modifier::BOLD),
            )));
            lines.push(kv("ID", &p.id, cols));
            lines.push(kv("条目", &p.entries.len().to_string(), cols));
            lines.push(kv("模式", &p.mode, cols));
            lines.push(kv("间隔", &format!("{} 秒", p.interval_seconds), cols));
            lines.push(kv("播完行为", &p.on_video_end, cols));
            lines.push(kv("输出", p.output.as_deref().unwrap_or("(默认)"), cols));
        }
        None => lines.push(Line::from(Span::styled(" （未选中）", th::muted()))),
    }
    section_focused(f, area, "列表详情", None, focused, lines);
}

/// 页顶"播放模式"选择器（t67）。
///
/// 当前项高亮 `[ … ]`；没有播放列表时给出**可操作**指引（不静默）。
fn mode_selector_line(st: &AppState, cols: usize) -> Line<'static> {
    let current = st.playlist_mode();
    let mut plain = String::from(" 播放模式: ");
    for (i, m) in PlayMode::ALL.iter().enumerate() {
        if i > 0 {
            plain.push_str("  ");
        }
        if current == Some(*m) {
            plain.push_str(&format!("[ {} ]", m.label()));
        } else {
            plain.push_str(m.label());
        }
    }
    match current {
        None => plain.push_str("   （还没有播放列表：按 n 新建）"),
        Some(_) => plain.push_str("   ←→ 切换"),
    }
    if display_width(&plain) > cols {
        return text_line(&plain, cols);
    }
    let mut spans: Vec<Span<'static>> = vec![Span::styled(" 播放模式: ".to_string(), th::muted())];
    for (i, m) in PlayMode::ALL.iter().enumerate() {
        if i > 0 {
            spans.push(Span::raw(" "));
        }
        if current == Some(*m) {
            spans.push(Span::styled(
                format!("[ {} ]", m.label()),
                th::chip_tab_active(),
            ));
        } else {
            spans.push(Span::styled(
                format!(" {} ", m.label()),
                th::chip_tab_inactive(),
            ));
        }
    }
    spans.push(Span::styled(
        if current.is_some() {
            "  ←→ 切换".to_string()
        } else {
            "  （还没有播放列表：按 n 新建）".to_string()
        },
        if current.is_some() {
            th::muted()
        } else {
            th::warn()
        },
    ));
    Line::from(spans)
}
