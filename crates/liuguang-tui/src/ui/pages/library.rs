//! 媒体库 Library：列表 + 右侧属性/实时适配面板 + 筛选/排序/搜索/分页（全部来自 IPC）。
//!
//! **本页不做任何目录扫描**：`std::fs` 媒体扫描已从 TUI 移除，路径校验由 daemon 负责。

use crate::model::{AppState, ApplyPhase, Focus, MediaFilter};
use crate::ui::theme as th;
use crate::ui::widgets::list::{
    media_detail_lines, media_info_lines, media_lines_with_options, now_playing_transform_lines,
    show_list_header,
};
use crate::ui::widgets::text::{display_width, truncate_display};
use crate::ui::widgets::{disabled_note, render_scrollbar, section_focused, section_inner_cols};
use ratatui::Frame;
use ratatui::layout::{Constraint, Direction, Layout, Rect};
use ratatui::text::{Line, Span};

/// 根据可用列宽决定顶部展示哪些筛选胶囊（与 `mouse_effect` 共享同一计算）。
#[must_use]
pub fn visible_filters(st: &AppState, cols: usize) -> Vec<MediaFilter> {
    let sort_reserve = display_width(&format!("  排序:{} (O)", st.sort.label()));
    let budget = cols.saturating_sub(sort_reserve + 2);
    let mut all_fit = Vec::new();
    let mut used = 1usize;
    for (i, f) in MediaFilter::ALL.into_iter().enumerate() {
        let w = display_width(&format!(" {} ", f.label())) + usize::from(i > 0);
        if used + w <= budget {
            used += w;
            all_fit.push(f);
        } else {
            break;
        }
    }
    if all_fit.len() == MediaFilter::ALL.len() || all_fit.contains(&st.filter) {
        return all_fit;
    }
    // 较窄终端：保留核心项并确保当前激活筛选一定在胶囊 strip 里。
    let core = [
        MediaFilter::All,
        MediaFilter::Image,
        MediaFilter::Video,
        st.filter,
        MediaFilter::Favorite,
    ];
    let mut compact = Vec::new();
    for f in MediaFilter::ALL {
        if core.contains(&f) && !compact.contains(&f) {
            compact.push(f);
        }
    }
    compact
}

/// 列表正文前占用的非条目行数（筛选条+分隔线/搜索条/应用态/次级表头/断线提示），供鼠标点击行号对齐共用。
#[must_use]
pub fn list_header_rows(st: &AppState, show_pills: bool) -> usize {
    let show_hdr = show_list_header(st, show_pills);
    usize::from(show_pills) * 2
        + usize::from(st.search_focus)
        + usize::from(st.apply_phase.is_some())
        + usize::from(show_hdr)
        + usize::from(!st.connection.is_online())
}

/// 主体：筛选条 + 分隔线 + 分页列表 + 滚动条（只渲染当前页；10k 条也不拖慢）。
pub fn render(f: &mut Frame, area: Rect, st: &AppState) {
    let cols = section_inner_cols(area);
    let show_pills = !st.search_focus && st.apply_phase.is_none() && area.height >= 12;
    let show_header = show_list_header(st, show_pills);
    let body_rows = area.height.saturating_sub(2 + u16::from(show_pills) * 2) as usize;
    let mut lines = media_lines_with_options(st, body_rows, cols, show_header, false);
    if show_pills {
        lines.insert(0, Line::from(Span::styled("─".repeat(cols), th::border())));
        lines.insert(0, filter_pill_strip(st, cols));
    }
    if st.search_focus {
        lines.insert(
            0,
            Line::from(Span::styled(
                format!(
                    " 搜索中（防抖 250ms）：{}▏  Enter 结束 · Esc 取消",
                    st.search
                ),
                th::warn(),
            )),
        );
    }
    if !st.connection.is_online() {
        lines.push(disabled_note(
            "断线：媒体列表来自最近一次成功响应，可能已过期",
            cols,
        ));
    }
    // T25-F2：操作页自身必须能看到最终失败态（不能只在总览页可见）
    if let Some(phase) = &st.apply_phase {
        let text = match phase {
            ApplyPhase::Sending => "已发出：等待 daemon 应答…".to_string(),
            ApplyPhase::Accepted => format!(
                "已受理，等待 daemon 确认上屏…（{}）——**尚未**上屏",
                st.apply_target.label()
            ),
            ApplyPhase::Applied => {
                format!("已应用（daemon 已确认）：{}", st.apply_target.label())
            }
            ApplyPhase::Failed(reason) => {
                format!("应用失败（当前壁纸未改变）：{reason}")
            }
        };
        lines.insert(
            0,
            Line::from(Span::styled(
                truncate_display(
                    &format!(
                        " {} {text}",
                        match phase {
                            ApplyPhase::Sending | ApplyPhase::Accepted => "⏳",
                            ApplyPhase::Applied => "✔",
                            ApplyPhase::Failed(_) => "✘",
                        }
                    ),
                    cols,
                ),
                th::apply_phase_style(phase),
            )),
        );
    }
    let footer = if st.page_count() > 1 {
        format!(
            "{}/{} · 共 {} 项 · PgUp/PgDn",
            st.media.page + 1,
            st.page_count(),
            st.media.total
        )
    } else {
        format!("共 {} 项", st.media.total)
    };
    section_focused(
        f,
        area,
        "媒体库",
        Some(&footer),
        st.focus == Focus::List,
        lines,
    );
    let viewport = body_rows.saturating_sub(2).max(1);
    render_scrollbar(f, area, st.media.items.len(), st.media_cursor, viewport);
}

fn filter_pill_strip(st: &AppState, cols: usize) -> Line<'static> {
    let mut spans: Vec<Span<'static>> = vec![Span::raw(" ")];
    for (i, filter) in visible_filters(st, cols).into_iter().enumerate() {
        if i > 0 {
            spans.push(Span::raw(" "));
        }
        let active = st.filter == filter;
        spans.push(Span::styled(
            format!(" {} ", filter.label()),
            if active {
                th::chip_tab_active()
            } else {
                th::chip_tab_inactive()
            },
        ));
    }
    let sort_hint = format!("  排序:{} (O)", st.sort.label());
    let used: usize = spans.iter().map(|s| display_width(&s.content)).sum();
    if used + display_width(&sort_hint) <= cols {
        spans.push(Span::styled(sort_hint, th::muted()));
    }
    Line::from(spans)
}

/// 详情栏：高度充裕时拆成上卡「属性」与下卡「当前播放与适配」，紧凑高度合并展示。
pub fn render_detail(f: &mut Frame, area: Rect, st: &AppState) {
    let cols = section_inner_cols(area);
    if area.height >= 20 {
        let chunks = Layout::default()
            .direction(Direction::Vertical)
            .constraints([Constraint::Min(10), Constraint::Length(8)])
            .split(area);
        let info = media_info_lines(st, cols);
        section_focused(f, chunks[0], "属性", None, st.focus == Focus::Detail, info);
        let playing = now_playing_transform_lines(st, cols);
        section_focused(
            f,
            chunks[1],
            "当前播放与适配",
            None,
            st.focus == Focus::Detail,
            playing,
        );
    } else {
        let lines = media_detail_lines(st, cols);
        section_focused(
            f,
            area,
            "属性与适配",
            None,
            st.focus == Focus::Detail,
            lines,
        );
    }
}
