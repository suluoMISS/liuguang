//! 导航：宽档左侧圆角导航卡片（**持久高亮** + 微型运行摘要）与中档顶部胶囊 Tab。

use crate::model::{AppState, Focus, Page};
use crate::ui::theme as th;
use crate::ui::widgets::section_focused;
use crate::ui::widgets::text::{display_width, pad_display, truncate_display};
use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::text::{Line, Span};
use ratatui::widgets::Paragraph;

/// 当前页标记（持久高亮：`▸` + 整行反显）。
pub const CURRENT_MARKER: &str = th::CURRENT_PAGE;

/// 宽档左导航：圆角聚焦框内只保留 5 个页面入口，去除冗余汇总统计。
pub fn render_nav(f: &mut Frame, area: Rect, st: &AppState) {
    if area.width == 0 || area.height == 0 {
        return;
    }
    let focused = st.focus == Focus::Nav;
    let inner_cols = area.width.saturating_sub(2).max(1) as usize;
    let lines: Vec<Line<'static>> = Page::ALL
        .into_iter()
        .map(|page| nav_line(page, st.page == page, inner_cols))
        .collect();

    section_focused(f, area, "导航", None, focused, lines);
}

fn nav_line(page: Page, current: bool, cols: usize) -> Line<'static> {
    let text = format!(
        "{} {} {}",
        if current { CURRENT_MARKER } else { " " },
        page.hotkey(),
        page.title()
    );
    let text = truncate_display(&text, cols);
    if current {
        Line::from(Span::styled(pad_display(&text, cols), th::selected_row()))
    } else {
        Line::from(vec![Span::styled(text, th::text())])
    }
}

/// 一体化顶部 Tab 栏的每个页签在 X 轴上的命中范围 `(Page, x_start, x_end)`，供渲染与鼠标点击共用。
pub fn tab_hit_ranges(st: &AppState, cols: usize) -> Vec<(Page, u16, u16)> {
    let mut out = Vec::new();
    let mut x = if cols >= 110 {
        display_width(" ✦ 流光 ")
    } else {
        1
    };
    let budget = cols.saturating_sub(18);
    for page in Page::ALL {
        let current = st.page == page;
        let label = tab_pill_text(page, current, st.dirty);
        let w = display_width(&label);
        if x + w > budget {
            let rem = budget.saturating_sub(x);
            if rem >= 4 {
                out.push((page, x as u16, (x + rem) as u16));
            }
            break;
        }
        out.push((page, x as u16, (x + w) as u16));
        x += w + 1;
    }
    out
}

fn tab_pill_text(page: Page, current: bool, dirty: bool) -> String {
    let star = if current && dirty { "*" } else { "" };
    if current {
        format!(" ▸ {} {}{} ", page.hotkey(), page.title(), star)
    } else {
        format!(" {} {} ", page.hotkey(), page.title())
    }
}

/// 顶部一体化 Tab + 状态导航栏（宽档 / 中档共用，占第 0 行 1 整行）。
pub fn render_tabs(f: &mut Frame, area: Rect, st: &AppState) {
    if area.width == 0 || area.height == 0 {
        return;
    }
    let cols = area.width as usize;
    let mut spans: Vec<Span<'static>> = Vec::new();
    let mut used = 0usize;

    if cols >= 110 {
        let brand = " ✦ 流光 ";
        used += display_width(brand);
        spans.push(Span::styled(brand, th::accent_bold()));
    } else {
        spans.push(Span::raw(" "));
        used += 1;
    }

    // 右侧状态块：断线警示 / 暂停与只放标签 / 在线 + 遥测
    let mut right_spans: Vec<Span<'static>> = Vec::new();
    if !st.connection.is_online() {
        right_spans.push(Span::styled(
            format!(" ✖ {} ", st.connection.label()),
            th::offline_bar_bg(),
        ));
    } else {
        if let Some(reason) = st.active_pause_reason() {
            right_spans.push(Span::styled(format!("⏸ {reason}  "), th::chip_warn()));
        }
        if st.any_pinned() {
            right_spans.push(Span::styled("📌 只放  ", th::chip_info()));
        }
        right_spans.push(Span::styled(
            format!("● {}", st.connection.label()),
            th::ok_bold(),
        ));
        if cols >= 110 {
            let mem_mib = st.metrics.mem_bytes as f64 / (1024.0 * 1024.0);
            right_spans.push(Span::styled(
                format!(
                    "  {} · {:.1}% · {:.0} MiB ",
                    crate::model::format_fps_int(f64::from(st.metrics.fps)),
                    st.metrics.cpu_percent,
                    mem_mib
                ),
                th::muted(),
            ));
        } else {
            right_spans.push(Span::styled(
                format!(
                    " · {} ",
                    crate::model::format_fps_int(f64::from(st.metrics.fps))
                ),
                th::muted(),
            ));
        }
    }
    let right_w: usize = right_spans.iter().map(|s| display_width(&s.content)).sum();
    let tab_budget = if cols > right_w + 18 {
        cols.saturating_sub(right_w)
    } else {
        cols
    };

    for page in Page::ALL {
        let current = st.page == page;
        let pill = tab_pill_text(page, current, st.dirty);
        let pill_w = display_width(&pill);
        if used + pill_w > tab_budget {
            let rem = tab_budget.saturating_sub(used);
            if rem >= 4 {
                spans.push(Span::styled(
                    truncate_display(&pill, rem),
                    if current {
                        th::chip_tab_active()
                    } else {
                        th::text()
                    },
                ));
                used += rem;
            }
            break;
        }
        spans.push(Span::styled(
            pill,
            if current {
                th::chip_tab_active()
            } else {
                th::text()
            },
        ));
        used += pill_w;
        if used < tab_budget {
            spans.push(Span::raw(" "));
            used += 1;
        }
    }
    if cols > right_w + 18 && used <= cols.saturating_sub(right_w) {
        let pad = cols.saturating_sub(used + right_w);
        if pad > 0 {
            spans.push(Span::raw(" ".repeat(pad)));
        }
        spans.extend(right_spans);
    }
    f.render_widget(Paragraph::new(Line::from(spans)).style(th::bar_bg()), area);
}

/// 小档单行页面指示（含 `←→` 子页提示）。
pub fn render_page_indicator(f: &mut Frame, area: Rect, st: &AppState) {
    if area.width == 0 || area.height == 0 {
        return;
    }
    let text = format!(
        " {}/{} {} · {} [{}]",
        st.page.index() + 1,
        Page::ALL.len(),
        st.page.title(),
        st.subpage.label(),
        st.focus.label()
    );
    f.render_widget(
        Paragraph::new(truncate_display(&text, area.width as usize)).style(th::accent()),
        area,
    );
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::expect_used)]

    use super::*;

    #[test]
    fn nav_line_marks_current_page_only() {
        let current = nav_line(Page::Library, true, 20);
        let other = nav_line(Page::Library, false, 20);
        let current_text: String = current
            .spans
            .iter()
            .map(|s| s.content.to_string())
            .collect();
        let other_text: String = other.spans.iter().map(|s| s.content.to_string()).collect();
        assert!(current_text.starts_with(CURRENT_MARKER));
        assert!(!other_text.starts_with(CURRENT_MARKER));
        assert!(current_text.contains("媒体库"));
        // 高亮不仅仅是文字：样式必须不同（持久高亮的可访问性）
        assert_ne!(current.spans[0].style, other.spans[0].style);
    }

    #[test]
    fn nav_line_is_width_safe() {
        for cols in [0usize, 4, 8, 20] {
            let line = nav_line(Page::Library, true, cols);
            let text: String = line.spans.iter().map(|s| s.content.to_string()).collect();
            assert!(
                crate::ui::widgets::text::display_width(&text) <= cols.max(1) || cols == 0,
                "cols={cols} 超宽: {text}"
            );
        }
    }
}
