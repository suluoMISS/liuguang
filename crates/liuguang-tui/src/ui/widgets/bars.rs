//! 顶栏 / 底栏：页码上下文与"随页面与焦点变化的快捷键"。
//!
//! - 宽档：顶栏 2 行、底栏 2 行（`docs/TUI_DESIGN.md` §4）；
//! - 中/小档：各 1 行紧凑形式（信息不丢，只做压缩）；
//! - 未保存标记 `*` 必须出现在**顶栏**（2 行内）。

use crate::model::{AppState, Focus, NotificationKind, Page};
use crate::ui::theme as th;
use crate::ui::widgets::text::{display_width, truncate_display};
use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::Paragraph;

/// 一条快捷键提示。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Hint {
    /// 键。
    pub key: String,
    /// 说明。
    pub label: String,
}

impl Hint {
    /// 构造。
    pub fn new(key: &str, label: &str) -> Self {
        Self {
            key: key.to_string(),
            label: label.to_string(),
        }
    }

    /// `键 说明` 纯文本形式（不涉及渲染；命名不再借 `render`）。
    pub fn plain(&self) -> String {
        format!("{} {}", self.key, self.label)
    }
}

/// **随页面与焦点变化的快捷键**（底栏内容；单测断言其差异）。
pub fn shortcuts(st: &AppState) -> Vec<Hint> {
    let mut out = Vec::new();
    match st.page {
        Page::Library => match st.focus {
            Focus::Detail => {
                out.push(Hint::new("Esc", "返回列表"));
                out.push(Hint::new("Enter", "应用壁纸"));
                out.push(Hint::new("P", "只放"));
                out.push(Hint::new("*", "收藏"));
                out.push(Hint::new("a", "入列"));
                out.push(Hint::new("Y", "复制路径"));
            }
            _ => {
                out.push(Hint::new("Enter", "应用"));
                out.push(Hint::new("P", "只放"));
                out.push(Hint::new("*", "收藏"));
                out.push(Hint::new("a", "入列"));
                out.push(Hint::new("/", "搜索"));
                out.push(Hint::new("F", "筛选"));
                out.push(Hint::new("I", "路径"));
                out.push(Hint::new("S", "来源管理"));
            }
        },
        Page::Playlists => {
            out.push(Hint::new("↑↓", "选择"));
            out.push(Hint::new("←→", "切模式"));
            out.push(Hint::new("Enter", "播放"));
            out.push(Hint::new("a", "加入条目"));
            if st.playlist_edit.is_some() {
                out.push(Hint::new("d", "移除条目"));
                out.push(Hint::new("k/j", "移动"));
                out.push(Hint::new("c", "清空"));
                out.push(Hint::new("Esc", "放弃编辑"));
            } else {
                out.push(Hint::new("n", "新建"));
                out.push(Hint::new("e", "编辑"));
                out.push(Hint::new("D", "删除"));
            }
        }
        Page::Outputs => {
            out.push(Hint::new("↑↓", "选择输出"));
            out.push(Hint::new("Enter", "应用当前壁纸"));
            out.push(Hint::new("N", "下一张"));
            out.push(Hint::new("P", "只放/取消"));
            out.push(Hint::new("b/B", "亮度"));
            out.push(Hint::new("0", "重置"));
            out.push(Hint::new("X", "旋转"));
            out.push(Hint::new("A", "推流"));
            out.push(Hint::new("S", "保存配置"));
        }
        Page::Settings => {
            out.push(Hint::new("↑↓", "选来源"));
            out.push(Hint::new("a", "新增"));
            out.push(Hint::new("d", "删除"));
            out.push(Hint::new("t", "HDR曲线"));
            out.push(Hint::new("e", "编码器"));
            out.push(Hint::new("[ ]", "转场"));
            out.push(Hint::new("< >", "时长"));
            out.push(Hint::new("A", "试用转场"));
            out.push(Hint::new("S", "保存配置"));
            out.push(Hint::new("L", "重载"));
        }
        Page::Overview => {
            out.push(Hint::new("Space", "暂停/继续"));
            out.push(Hint::new("Backspace", "上一张"));
            out.push(Hint::new("N", "下一张"));
            out.push(Hint::new("R", "重载配置"));
            out.push(Hint::new("e", "重连"));
            out.push(Hint::new("S", "保存配置"));
        }
    }
    out.push(Hint::new("1-5", "切页"));
    out.push(Hint::new("Tab", "焦点"));
    out.push(Hint::new("?", "帮助"));
    out.push(Hint::new("Q", "退出"));
    out
}

/// 底栏快捷键做成一行文本（必要时按宽度截断）。
pub fn shortcuts_line(st: &AppState, cols: usize) -> String {
    let joined = shortcuts(st)
        .into_iter()
        .map(|h| {
            if h.key == "1-5" || h.key == "Tab" || h.key == "?" || h.key == "Q" {
                format!("{} {}", h.key, h.label)
            } else {
                format!("[{}] {}", h.key, h.label)
            }
        })
        .collect::<Vec<_>>()
        .join("  ");
    truncate_display(&joined, cols)
}

/// 宽档顶栏（2 行）：第 1 行品牌+页名+连接胶囊+暂停胶囊+右对齐实时遥测；第 2 行分段管道摘要。
pub fn render_top_wide(f: &mut Frame, area: Rect, st: &AppState) {
    if area.height == 0 || area.width == 0 {
        return;
    }
    let cols = area.width as usize;
    let unsaved = if st.dirty { " *" } else { "" };
    let mem_mib = st.metrics.mem_bytes as f64 / (1024.0 * 1024.0);
    let telemetry = if st.connection.is_online() {
        format!(
            " {} · CPU {:.1}% · {:.0} MiB ",
            crate::model::format_fps_int(f64::from(st.metrics.fps)),
            st.metrics.cpu_percent,
            mem_mib
        )
    } else {
        String::new()
    };

    let mut left1 = vec![
        Span::styled(" ✦ 流光 ", th::accent_bold()),
        Span::styled(
            format!(" {}{unsaved} ", st.page.title()),
            Style::default().add_modifier(Modifier::BOLD),
        ),
        Span::raw(" "),
        if st.connection.is_online() {
            Span::styled(format!("● {}", st.connection.label()), th::chip_live())
        } else {
            Span::styled(format!("✖ {}", st.connection.label()), th::chip_error())
        },
    ];
    if let Some(reason) = st.active_pause_reason() {
        left1.push(Span::raw("  "));
        left1.push(Span::styled(format!("⏸ {reason}"), th::chip_warn()));
    }
    if st.any_pinned() {
        left1.push(Span::raw("  "));
        left1.push(Span::styled("📌 只放", th::chip_info()));
    }
    let left_w: usize = left1.iter().map(|s| display_width(&s.content)).sum();
    let right_w = display_width(&telemetry);
    if !telemetry.is_empty() && cols > left_w + right_w {
        left1.push(Span::raw(" ".repeat(cols - left_w - right_w)));
        left1.push(Span::styled(telemetry, th::muted()));
    }
    let line1 = Line::from(left1);

    let current_name = st
        .current_media()
        .map(|p| crate::model::split_media_path(&p).0.to_string())
        .unwrap_or_else(|| "（未选择壁纸）".to_string());
    let output_label = st.selected_output.as_deref().unwrap_or("(未选输出)");
    let ui_label = st.ui_status().label();
    let mut line2_spans = vec![
        Span::styled(" 当前 ", th::muted()),
        Span::styled(
            truncate_display(&current_name, cols.saturating_sub(36).max(12)),
            th::text(),
        ),
        Span::styled(format!("  ·  {output_label}"), th::accent()),
        Span::styled(format!("  ·  {ui_label}"), th::muted()),
    ];
    if let Some(op) = st.pending_ops.values().next_back() {
        line2_spans.push(Span::styled("  ·  ", th::muted()));
        line2_spans.push(Span::styled(
            format!("{}: {}", op.what, op.state.label()),
            th::warn(),
        ));
    }
    let line2 = Line::from(line2_spans);
    let bg = if st.connection.is_online() {
        th::bar_bg()
    } else {
        th::offline_bar_bg()
    };
    f.render_widget(Paragraph::new(vec![line1, line2]).style(bg), area);
}

/// 窄档紧凑顶栏（1 行）：胶囊页签 + 紧凑页码 + 连接状态 + `[子页] ←→`。
///
/// `show_subpage`：小档（单栏）需要显示当前子页与 `←→` 提示。
pub fn render_top_compact(f: &mut Frame, area: Rect, st: &AppState, show_subpage: bool) {
    if area.height == 0 || area.width == 0 {
        return;
    }
    let cols = area.width as usize;
    let unsaved = if st.dirty { " *" } else { "" };
    let online_bg = st.connection.is_online();
    let bar_style = if online_bg {
        th::bar_bg()
    } else {
        th::offline_bar_bg()
    };

    let active_pill = format!(" {} {}{} ", st.page.hotkey(), st.page.title(), unsaved);
    let conn_badge = if online_bg {
        format!(" ● {}", st.connection.label())
    } else {
        format!(" ✖ {}", st.connection.label())
    };
    let out_badge = st
        .selected_output
        .as_deref()
        .map(|o| format!(" · {o}"))
        .unwrap_or_default();
    let sub_text = if show_subpage {
        format!(" [{}] ←→ ", st.subpage.label())
    } else {
        String::new()
    };

    let mut spans = vec![
        Span::styled(" ✦ ", th::accent_bold()),
        Span::styled(active_pill.clone(), th::chip_tab_active()),
        Span::styled(
            conn_badge.clone(),
            if online_bg {
                th::ok_bold()
            } else {
                th::error_bold()
            },
        ),
        Span::styled(out_badge.clone(), th::muted()),
    ];
    let mut used =
        3 + display_width(&active_pill) + display_width(&conn_badge) + display_width(&out_badge);

    // 窄终端若宽度允许，显示未激活页码 `2 3 ...` 方便发现全部 7 页
    let right_w = display_width(&sub_text);
    let pages_str: String = Page::ALL
        .iter()
        .filter(|p| **p != st.page)
        .map(|p| p.hotkey().to_string())
        .collect::<Vec<_>>()
        .join(" ");
    let pages_pill = format!(" │ {pages_str}");
    if cols >= 68 && used + display_width(&pages_pill) + right_w < cols {
        spans.push(Span::styled(pages_pill.clone(), th::muted()));
        used += display_width(&pages_pill);
    }

    if !sub_text.is_empty() {
        let gap = cols.saturating_sub(used + right_w);
        if gap > 0 {
            spans.push(Span::raw(" ".repeat(gap)));
            spans.push(Span::styled(sub_text, th::accent()));
        } else {
            let rem = cols.saturating_sub(used);
            if rem > 0 {
                spans.push(Span::styled(truncate_display(&sub_text, rem), th::accent()));
            }
        }
    }
    f.render_widget(Paragraph::new(Line::from(spans)).style(bar_style), area);
}

/// 底栏第 1 行：通知 / 进行中请求 / 断线提示（左侧） + 焦点胶囊（右侧）。
pub fn render_bottom_status(f: &mut Frame, area: Rect, st: &AppState) {
    if area.height == 0 || area.width == 0 {
        return;
    }
    let cols = area.width as usize;
    let focus_badge = format!("焦点 {} ", st.focus.label());
    let focus_w = display_width(&focus_badge);
    let left_budget = cols.saturating_sub(focus_w + 1);

    let (text, style) = match st.last_notification() {
        Some(n) => {
            let prefix = match n.kind {
                NotificationKind::Info => "ℹ ",
                NotificationKind::Warn => "⚠ ",
                NotificationKind::Error => "✖ ",
            };
            (
                truncate_display(&format!(" {prefix}{}", n.text), left_budget),
                th::notification_style(Some(n.kind)),
            )
        }
        None if !st.connection.is_online() => (
            truncate_display(
                &format!(
                    " ✖ {}：数据可能不是最新（页面显示最近一次已知状态）",
                    st.connection.label()
                ),
                left_budget,
            ),
            th::error(),
        ),
        None => (String::new(), th::muted()),
    };
    let left_w = display_width(&text);
    let gap = cols.saturating_sub(left_w + focus_w);
    let mut spans = vec![Span::styled(text, style)];
    if gap > 0 {
        spans.push(Span::raw(" ".repeat(gap)));
    }
    if left_w + focus_w <= cols {
        spans.push(Span::styled(focus_badge, th::muted()));
    }
    f.render_widget(Paragraph::new(Line::from(spans)).style(th::bar_bg()), area);
}

/// 底栏第 2 行：快捷键（随页面与焦点变化）。
pub fn render_bottom_keys(f: &mut Frame, area: Rect, st: &AppState) {
    if area.height == 0 || area.width == 0 {
        return;
    }
    let cols = area.width as usize;
    f.render_widget(
        Paragraph::new(shortcuts_styled_line(st, cols)).style(th::bar_bg()),
        area,
    );
}

/// 底栏快捷键的**高对比着色**形式：键位亮青加粗、说明跟随终端前景高对比。
pub fn shortcuts_styled_line(st: &AppState, cols: usize) -> Line<'static> {
    let mut spans: Vec<Span> = vec![Span::raw(" ")];
    let mut used = 1usize;
    for h in shortcuts(st) {
        let global = matches!(h.key.as_str(), "1-5" | "Tab" | "?" | "Q");
        let key_text = if global {
            h.key.clone()
        } else {
            format!("[{}]", h.key)
        };
        let need = display_width(&key_text) + 1 + display_width(&h.label) + 2;
        if used + need > cols {
            let remain = cols.saturating_sub(used);
            if remain > display_width(&key_text) + 2 {
                let label_cols = remain.saturating_sub(display_width(&key_text) + 1);
                let label = truncate_display(&h.label, label_cols);
                if !label.is_empty() {
                    spans.push(Span::styled(key_text, th::keycap()));
                    spans.push(Span::styled(format!(" {label}"), th::text()));
                }
            }
            break;
        }
        spans.push(Span::styled(key_text, th::keycap()));
        spans.push(Span::styled(format!(" {}  ", h.label), th::text()));
        used += need;
    }
    Line::from(spans)
}

/// 宽/中档统一单行底栏：有通知或断线时在左侧高亮反馈，日常展示高清快捷键，右侧对齐当前焦点。
pub fn render_bottom_bar(f: &mut Frame, area: Rect, st: &AppState) {
    if area.height == 0 || area.width == 0 {
        return;
    }
    let cols = area.width as usize;
    let right_text = if st.pending_ops.is_empty() {
        format!(" 焦点 {} ", st.focus.label())
    } else if let Some(op) = st.pending_ops.values().next_back() {
        format!(
            " {}:{} · 焦点 {} ",
            op.what,
            op.state.label(),
            st.focus.label()
        )
    } else {
        format!(" 焦点 {} ", st.focus.label())
    };
    let right_w = display_width(&right_text);
    let left_budget = cols.saturating_sub(right_w + 1);

    let mut spans = match st.last_notification() {
        Some(n) => {
            let prefix = match n.kind {
                NotificationKind::Info => "ℹ ",
                NotificationKind::Warn => "⚠ ",
                NotificationKind::Error => "✖ ",
            };
            vec![Span::styled(
                truncate_display(&format!(" {prefix}{}", n.text), left_budget),
                th::notification_style(Some(n.kind)),
            )]
        }
        None if !st.connection.is_online() => vec![Span::styled(
            truncate_display(
                &format!(
                    " ✖ {}：数据可能不是最新（按 e 重连）",
                    st.connection.label()
                ),
                left_budget,
            ),
            th::error_bold(),
        )],
        None => shortcuts_styled_line(st, left_budget).spans,
    };

    let used: usize = spans.iter().map(|s| display_width(&s.content)).sum();
    if used + right_w <= cols {
        spans.push(Span::raw(" ".repeat(cols - used - right_w)));
        spans.push(Span::styled(right_text, th::muted()));
    }
    f.render_widget(Paragraph::new(Line::from(spans)).style(th::bar_bg()), area);
}

/// 小档紧凑底栏（1 行）：错误/警告通知优先；平时展示键帽快捷键 + 焦点徽章，彻底消灭小终端"盲操作"。
pub fn render_bottom_small(f: &mut Frame, area: Rect, st: &AppState) {
    if area.height == 0 || area.width == 0 {
        return;
    }
    if st
        .last_notification()
        .is_some_and(|n| n.kind != NotificationKind::Info)
    {
        render_bottom_status(f, area, st);
        return;
    }
    let cols = area.width as usize;
    let right = if let Some(n) = st.last_notification() {
        format!(" ℹ {} ", truncate_display(&n.text, cols / 3))
    } else {
        format!(" 焦点:{} ", st.focus.label())
    };
    let right_w = display_width(&right);
    let key_budget = cols.saturating_sub(right_w + 1);
    let mut spans = shortcuts_styled_line(st, key_budget).spans;
    let used: usize = spans.iter().map(|s| display_width(&s.content)).sum();
    if used + right_w <= cols {
        spans.push(Span::raw(" ".repeat(cols - used - right_w)));
        spans.push(Span::styled(
            right,
            if st.last_notification().is_some() {
                th::chip_info()
            } else {
                th::muted()
            },
        ));
    }
    f.render_widget(Paragraph::new(Line::from(spans)).style(th::bar_bg()), area);
}

/// 紧凑底栏（中档 1 行）：键帽快捷键 + 右侧状态/通知。
pub fn render_bottom_compact(f: &mut Frame, area: Rect, st: &AppState) {
    if area.height == 0 || area.width == 0 {
        return;
    }
    let cols = area.width as usize;
    let status = match st.last_notification() {
        Some(n) => format!(" {} ", truncate_display(&n.text, cols / 3)),
        None => format!(" {} │ 焦点 {} ", st.page_label(), st.focus.label()),
    };
    let status_w = display_width(&status);
    let key_budget = cols.saturating_sub(status_w + 1);
    let mut spans = shortcuts_styled_line(st, key_budget).spans;
    let used: usize = spans.iter().map(|s| display_width(&s.content)).sum();
    if used + status_w <= cols {
        spans.push(Span::raw(" ".repeat(cols - used - status_w)));
        spans.push(Span::styled(
            status,
            th::notification_style(st.last_notification().map(|n| n.kind)),
        ));
    }
    f.render_widget(Paragraph::new(Line::from(spans)).style(th::bar_bg()), area);
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::expect_used)]

    use super::*;
    use crate::model::Page;

    #[test]
    fn shortcuts_change_with_page() {
        let mut st = AppState::new();
        st.page = Page::Overview;
        let ov = shortcuts_line(&st, 200);
        assert!(ov.contains("暂停"));
        assert!(!ov.contains("来源管理"));

        st.page = Page::Library;
        st.focus = Focus::List;
        let lib = shortcuts_line(&st, 200);
        assert!(lib.contains("来源管理"));
        assert!(lib.contains("应用"));

        st.page = Page::Settings;
        let sys = shortcuts_line(&st, 200);
        assert!(sys.contains("保存配置"));
        assert!(!sys.contains("只放"));
    }

    #[test]
    fn shortcuts_change_with_focus_inside_same_page() {
        let mut st = AppState::new();
        st.page = Page::Library;
        st.focus = Focus::List;
        let list = shortcuts_line(&st, 200);
        let mut st2 = st.clone();
        st2.focus = Focus::Detail;
        let detail = shortcuts_line(&st2, 200);
        assert_ne!(list, detail, "同一页面不同焦点应给出不同快捷键");
        assert!(detail.contains("返回列表"));
    }

    #[test]
    fn shortcuts_line_is_width_safe() {
        let mut st = AppState::new();
        for page in Page::ALL {
            st.page = page;
            for cols in [10usize, 20, 40, 80, 0] {
                let line = shortcuts_line(&st, cols);
                assert!(
                    display_width(&line) <= cols,
                    "{page:?} cols={cols} 超宽: {line}"
                );
            }
        }
    }

    /// **t67**：播放列表页主提示栏 = **核心操作**（入口 + 新选择器 + 加入/播放）。
    #[test]
    fn playlists_page_advertises_the_real_entry_points() {
        let mut st = AppState::new();
        st.page = Page::Playlists;
        st.playlist_edit = None;
        let idle = shortcuts(&st);
        let keys: Vec<&str> = idle.iter().map(|h| h.key.as_str()).collect();
        for want in ["n", "e", "D", "←→", "a", "Enter", "↑↓"] {
            assert!(
                keys.contains(&want),
                "主提示栏必须显示 `{want}`（核心操作），实际 {keys:?}"
            );
        }

        // 编辑态：核心编辑键（`d`/`k/j`/`c`/`Esc`），其余进高级面板。
        st.playlist_edit = Some(crate::model::PlaylistEdit::new_default());
        let editing = shortcuts(&st);
        let ekeys: Vec<&str> = editing.iter().map(|h| h.key.as_str()).collect();
        for want in ["a", "d", "k/j", "c", "Esc", "←→", "Enter"] {
            assert!(
                ekeys.contains(&want),
                "编辑态主提示栏必须显示 `{want}`，实际 {ekeys:?}"
            );
        }
    }

    /// **t67**：媒体库页必须提示 `a` 加入播放列表，且提示真实绑定的 `P`（只放这一项）。
    #[test]
    fn library_page_advertises_a_to_join_playlist_and_pin() {
        let mut st = AppState::new();
        st.page = Page::Library;
        st.focus = Focus::List;
        let keys: Vec<String> = shortcuts(&st).iter().map(|h| h.key.clone()).collect();
        assert!(
            keys.iter().any(|k| k == "a"),
            "媒体库页必须提示 `a` 加入播放列表，实际 {keys:?}"
        );
        assert!(
            keys.iter().any(|k| k == "P"),
            "媒体库页 `P` 已统一绑定为只放这一项，实际 {keys:?}"
        );
    }

    /// 媒体库页的 `S` 是**来源管理**（不是保存配置）：提示文案必须如实。
    #[test]
    fn library_page_describes_s_as_source_management() {
        let mut st = AppState::new();
        st.page = Page::Library;
        st.focus = Focus::List;
        let hints = shortcuts(&st);
        let s_labels: Vec<&str> = hints
            .iter()
            .filter(|h| h.key == "S")
            .map(|h| h.label.as_str())
            .collect();
        assert!(
            s_labels.iter().all(|l| *l == "来源管理"),
            "媒体库页 `S` 只能标成“来源管理”，实际 {s_labels:?}"
        );
    }

    #[test]
    fn every_shortcut_has_key_and_label() {
        let mut st = AppState::new();
        for page in Page::ALL {
            st.page = page;
            for f in [Focus::Nav, Focus::List, Focus::Detail, Focus::Actions] {
                st.focus = f;
                for h in shortcuts(&st) {
                    assert!(!h.key.is_empty(), "{page:?}/{f:?} 有空键位");
                    assert!(!h.label.is_empty(), "{page:?}/{f:?} 有空说明");
                }
            }
        }
    }
}
