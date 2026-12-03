//! 媒体列表与详情（宽/中/小档共用；只读 [`AppState`]）。
//!
//! 列表**只渲染当前页**（分页在 daemon 侧完成，10k 条也不会拖慢渲染）；
//! 文件名按**显示宽度**截断，完整路径只在详情面板展示（换行不丢字符）。

use crate::model::{AppState, FIT_MODES, Focus, is_video, size_label};
use crate::ui::theme as th;
use crate::ui::widgets::text::{display_width, pad_display, truncate_display, wrap_display};
use crate::ui::widgets::{kv_w, section_focused, section_inner_cols};
use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::Paragraph;

/// 选中行标记。
pub const SELECT_MARKER: &str = th::SELECT_ROW;

/// 列表表头（筛选/排序/搜索/页码/扫描状态）。
pub fn list_header(st: &AppState, cols: usize) -> String {
    let search = if st.search.is_empty() {
        String::new()
    } else {
        format!(" 搜索「{}」", st.search)
    };
    let scanning = if st.media.scanning {
        " · 正在扫描…"
    } else {
        ""
    };
    let truncated = if st.media.truncated {
        " · 已截断（服务端上限）"
    } else {
        ""
    };
    truncate_display(
        &format!(
            "筛选 {} · 排序 {} · {} · 共 {} 项{search}{scanning}{truncated}",
            st.filter.label(),
            st.sort.label(),
            st.page_label(),
            st.media.total
        ),
        cols,
    )
}

/// 是否显示列表次级表头（默认在顶部筛选条已展开、且无搜索/扫描/截断提示时隐藏以保持清爽）。
#[must_use]
pub fn show_list_header(st: &AppState, show_pills: bool) -> bool {
    !show_pills || !st.search.is_empty() || st.media.scanning || st.media.truncated
}

/// 列表正文行（带表头与翻页脚，兼容默认测试调用）。
pub fn media_lines(st: &AppState, rows: usize, cols: usize) -> Vec<Line<'static>> {
    media_lines_with_options(st, rows, cols, true, true)
}

/// 列表正文行（可由页面控制是否显示次级表头与底部翻页脚）。
pub fn media_lines_with_options(
    st: &AppState,
    rows: usize,
    cols: usize,
    show_header: bool,
    show_footer: bool,
) -> Vec<Line<'static>> {
    let mut out = Vec::new();
    if show_header {
        out.push(Line::from(Span::styled(list_header(st, cols), th::muted())));
    }

    if !st.connection.is_online() {
        out.push(Line::from(Span::styled(
            format!(
                " ⚠ {} — 显示最近一次已知数据（不是实时）",
                st.connection.label()
            ),
            th::error_bold(),
        )));
    }
    if st.media.items.is_empty() {
        out.push(Line::from(Span::styled(
            if st.connection.is_online() {
                if st.media.scanning {
                    " （正在扫描，稍后按 R 或等待 SCAN_FINISHED 事件）"
                } else {
                    " （空）没有匹配的媒体；按 I 输入服务器绝对路径，或 R 重扫来源"
                }
            } else {
                " （断线）无法读取媒体列表；按 e 重连"
            },
            th::warn(),
        )));
        return out;
    }

    let footer_rows = usize::from(show_footer && st.page_count() > 1);
    let body_rows = rows.saturating_sub(
        usize::from(show_header) + usize::from(!st.connection.is_online()) + footer_rows,
    );
    let start = st.media_cursor.saturating_sub(body_rows.saturating_sub(1));
    for idx in start..st.media.items.len().min(start + body_rows.max(1)) {
        let item = &st.media.items[idx];
        let selected = idx == st.media_cursor;
        let active = st.is_media_active(item);
        let fav = st.is_favorite(&item.id) || st.is_favorite(&item.path);
        let pinned_here = active && st.any_pinned();
        let video = is_video(item);
        let marker = if selected { SELECT_MARKER } else { " " };
        let abs_idx = st.media.page * st.media.page_size + idx + 1;
        let idx_badge = format!("{abs_idx:02}");
        let mut status_badges = String::new();
        if active {
            status_badges.push_str("● ");
        }
        if fav {
            status_badges.push_str("★ ");
        }
        if pinned_here {
            status_badges.push_str("📌 ");
        }
        let prep_badge = st
            .prepare
            .get(&item.path)
            .or_else(|| st.prepare.get(&item.id))
            .map(|p| match p.state {
                liuguang_ipc::protocol::PrepareState::Queued => " ⏳队列".to_string(),
                liuguang_ipc::protocol::PrepareState::Running => {
                    format!(" ⏳{}%", p.progress_permille / 10)
                }
                liuguang_ipc::protocol::PrepareState::Ready => " ✓已转换".to_string(),
                liuguang_ipc::protocol::PrepareState::Failed => " ✘转码失败".to_string(),
            })
            .unwrap_or_default();
        let fps_badge = item
            .details
            .as_ref()
            .and_then(|d| d.fps_millihz)
            .filter(|&mhz| mhz > 0)
            .map(|mhz| format!(" ▶{}", (f64::from(mhz) / 1000.0).round() as u32))
            .unwrap_or_default();
        let kind = if video { "视频" } else { "图片" };
        let size = size_label(item.size_bytes);
        let suffix = format!("{kind}{fps_badge}{prep_badge} · {size}");
        let prefix = format!("{marker}{idx_badge} {status_badges}");
        let suffix_w = display_width(&suffix);
        let prefix_w = display_width(&prefix);

        if selected {
            let right_w = if cols > prefix_w + suffix_w + 5 {
                suffix_w + 1
            } else {
                0
            };
            let line_text = if right_w > 0 {
                let name_budget = cols.saturating_sub(prefix_w + right_w);
                let shown_name = truncate_display(&item.name, name_budget);
                let used = prefix_w + display_width(&shown_name);
                let pad = cols.saturating_sub(used + suffix_w);
                truncate_display(
                    &format!("{prefix}{shown_name}{}{suffix}", " ".repeat(pad)),
                    cols,
                )
            } else {
                truncate_display(&format!("{prefix}{}", item.name), cols)
            };
            out.push(Line::from(Span::styled(
                pad_display(&line_text, cols),
                th::selected_row(),
            )));
        } else {
            let mut spans = vec![Span::styled(format!("{marker}{idx_badge} "), th::muted())];
            let mut used = display_width(&format!("{marker}{idx_badge} "));
            if active {
                spans.push(Span::styled("● ", th::ok_bold()));
                used += 2;
            }
            if fav {
                spans.push(Span::styled("★ ", th::warn_bold()));
                used += 2;
            }
            if pinned_here {
                spans.push(Span::styled("📌 ", th::accent_bold()));
                used += 3;
            }
            let right_w = if cols > used + suffix_w + 5 {
                suffix_w + 1
            } else {
                0
            };
            let name_max = cols.saturating_sub(used + right_w);
            let name_clip = truncate_display(&item.name, name_max);
            used += display_width(&name_clip);
            let name_style = if active { th::ok_bold() } else { th::text() };
            spans.push(Span::styled(name_clip, name_style));
            if right_w > 0 {
                let pad = cols.saturating_sub(used + suffix_w);
                if pad > 0 {
                    spans.push(Span::raw(" ".repeat(pad)));
                }
                let kind_part = format!("{kind}{fps_badge}{prep_badge}");
                let size_part = format!(" · {size}");
                spans.push(Span::styled(
                    kind_part,
                    if video { th::video() } else { th::muted() },
                ));
                spans.push(Span::styled(size_part, th::muted()));
            }
            out.push(Line::from(spans));
        }
    }
    if show_footer && st.page_count() > 1 {
        out.push(Line::from(Span::styled(
            truncate_display(
                &format!(
                    " 第 {}–{} 项 / 共 {} 项 · PgUp/PgDn 翻页",
                    st.media.page * st.media.page_size + 1,
                    st.media.page * st.media.page_size + st.media.items.len(),
                    st.media.total
                ),
                cols,
            ),
            th::muted(),
        )));
    }
    out
}

/// 渲染媒体列表。
pub fn render_media_list(f: &mut Frame, area: Rect, st: &AppState) {
    if area.width == 0 || area.height == 0 {
        return;
    }
    let lines = media_lines(st, area.height as usize, area.width as usize);
    f.render_widget(Paragraph::new(lines), area);
}

/// 选中项纯属性详情（文件名/类型大小/标签/转码状态/规格/完整路径/异常，供双卡片布局上卡使用）。
pub fn media_info_lines(st: &AppState, cols: usize) -> Vec<Line<'static>> {
    let mut out = Vec::new();
    let Some(item) = st.selected_media() else {
        out.push(Line::from(Span::styled("（无选中项）", th::muted())));
        return out;
    };
    out.push(Line::from(Span::styled(
        truncate_display(&item.name, cols),
        Style::default().add_modifier(Modifier::BOLD),
    )));
    out.push(Line::from(Span::styled(
        format!(
            "{} · {}",
            if is_video(item) { "视频" } else { "图片" },
            size_label(item.size_bytes)
        ),
        th::muted(),
    )));
    let active = st.is_media_active(item);
    let fav = st.is_favorite(&item.id) || st.is_favorite(&item.path);
    let pinned_here = active && st.any_pinned();
    let mut chips: Vec<Span<'static>> = Vec::new();
    if active {
        chips.push(Span::styled("● 正在使用", th::chip_live()));
    }
    if fav {
        if !chips.is_empty() {
            chips.push(Span::raw("  "));
        }
        chips.push(Span::styled("★ 已收藏", th::chip_warn()));
    }
    if pinned_here {
        if !chips.is_empty() {
            chips.push(Span::raw("  "));
        }
        chips.push(Span::styled("📌 只放", th::chip_info()));
    }
    let detail_item = st
        .detail
        .as_ref()
        .filter(|d| d.id == item.id)
        .unwrap_or(item);
    if let Some(compat) = st
        .detail_compat
        .as_ref()
        .filter(|_| st.detail.as_ref().is_some_and(|d| d.id == item.id))
    {
        match compat.state {
            liuguang_ipc::protocol::CompatState::Playable => {}
            liuguang_ipc::protocol::CompatState::NeedsConversion => {
                if !chips.is_empty() {
                    chips.push(Span::raw("  "));
                }
                chips.push(Span::styled("⚠ 需转码", th::chip_warn()));
            }
            liuguang_ipc::protocol::CompatState::Unsupported => {
                if !chips.is_empty() {
                    chips.push(Span::raw("  "));
                }
                chips.push(Span::styled("✘ 不支持", th::chip_error()));
            }
        }
    }
    if !chips.is_empty() {
        out.push(Line::from(chips));
    }
    if let Some(compat) = st
        .detail_compat
        .as_ref()
        .filter(|_| st.detail.as_ref().is_some_and(|d| d.id == item.id))
        && matches!(
            compat.state,
            liuguang_ipc::protocol::CompatState::NeedsConversion
                | liuguang_ipc::protocol::CompatState::Unsupported
        )
    {
        if let Some(reason) = compat.reason.as_deref() {
            out.push(Line::from(Span::styled(
                truncate_display(&format!("原因：{reason}"), cols),
                th::warn(),
            )));
        }
        if let Some(target) = compat.target.as_deref() {
            out.push(Line::from(Span::styled(
                truncate_display(&format!("目标：{target}"), cols),
                th::muted(),
            )));
        }
        if compat.state == liuguang_ipc::protocol::CompatState::NeedsConversion {
            out.push(Line::from(vec![
                Span::styled("[p]", th::keycap()),
                Span::styled(" 准备（后台转码，源文件不改）", th::muted()),
            ]));
        }
    }
    if let Some(prep) = st
        .prepare
        .get(&item.path)
        .or_else(|| st.prepare.get(&item.id))
    {
        match prep.state {
            liuguang_ipc::protocol::PrepareState::Queued
            | liuguang_ipc::protocol::PrepareState::Running => {
                let pct = (prep.progress_permille as f32 / 1000.0).clamp(0.0, 1.0);
                let mut bar = vec![Span::styled("转码中  ", th::muted())];
                bar.extend(th::bar_spans(
                    pct,
                    cols.saturating_sub(20).clamp(6, 16),
                    th::accent(),
                ));
                bar.push(Span::styled(
                    format!(" {}%", prep.progress_permille / 10),
                    th::text(),
                ));
                out.push(Line::from(bar));
            }
            liuguang_ipc::protocol::PrepareState::Ready => {
                out.push(Line::from(Span::styled(
                    "✓ 兼容缓存已就绪（Apply 将直接使用缓存）",
                    th::ok(),
                )));
            }
            liuguang_ipc::protocol::PrepareState::Failed => {
                out.push(Line::from(Span::styled(
                    truncate_display(
                        &format!(
                            "✘ 准备失败：{}",
                            prep.message.as_deref().unwrap_or("未知原因")
                        ),
                        cols,
                    ),
                    th::error(),
                )));
            }
        }
    }
    if let Some(d) = detail_item.details.as_ref() {
        out.push(Line::from(""));
        if d.width > 0 && d.height > 0 {
            let mut res = format!("{} × {}", d.width, d.height);
            if let Some(mhz) = d.fps_millihz.filter(|&m| m > 0) {
                res.push_str(&format!(
                    " · {}",
                    crate::model::format_fps_int(f64::from(mhz) / 1000.0)
                ));
            }
            out.push(kv_w("分辨率", &res, cols, 6));
        }
        let mut enc_parts: Vec<String> = Vec::new();
        if let Some(codec) = d.codec.as_deref().filter(|s| !s.is_empty()) {
            enc_parts.push(codec.to_string());
        }
        if let Some(pix) = d.pix_fmt.as_deref().filter(|s| !s.is_empty()) {
            enc_parts.push(pix.to_string());
        }
        if let Some(ms) = d.duration_ms.filter(|&v| v > 0) {
            enc_parts.push(format!("{}s", ms / 1000));
        }
        if !enc_parts.is_empty() {
            out.push(kv_w("编码", &enc_parts.join(" · "), cols, 6));
        }
    }
    out.push(Line::from(""));
    out.push(Line::from(Span::styled("路径", th::muted())));
    for l in wrap_display(&item.path, cols.max(8)) {
        out.push(Line::from(l));
    }
    if st.detail.as_ref().is_none_or(|d| d.id != item.id)
        && let Some(err) = &st.detail_error
    {
        out.push(Line::from(""));
        out.push(Line::from(Span::styled(
            format!("元数据获取失败：{err}"),
            th::error(),
        )));
    }
    out
}

/// 当前正在播放的壁纸 + 目标输出与实时适配控制（供媒体库右侧下卡使用）。
pub fn now_playing_transform_lines(st: &AppState, cols: usize) -> Vec<Line<'static>> {
    let mut out = Vec::new();
    let playing = st
        .current_media()
        .map(|p| crate::model::split_media_path(&p).0.to_string())
        .unwrap_or_else(|| "（暂无播放）".to_string());
    let (badge, bstyle) = if !st.connection.is_online() {
        ("✖", th::error_bold())
    } else if st.active_pause_reason().is_some() {
        ("⏸", th::warn_bold())
    } else if st.current_media().is_some() {
        ("▶", th::ok_bold())
    } else {
        ("■", th::muted())
    };
    let name_max = cols.saturating_sub(3).max(8);
    out.push(Line::from(vec![
        Span::styled(format!(" {badge} "), bstyle),
        Span::styled(
            truncate_display(&playing, name_max.saturating_sub(1)),
            Style::default().add_modifier(Modifier::BOLD),
        ),
    ]));
    let out_name = st.selected_output.as_deref().unwrap_or("(未选)");
    let ui_label = st.ui_status().label();
    out.push(kv_w("输出", &format!("{out_name} · {ui_label}"), cols, 6));
    out.push(kv_w("目标", &st.apply_target.label(), cols, 6));
    let mut fit_summary = format!(
        "{} · {:.2}×",
        crate::model::fit_label(&st.transform.fit),
        st.transform.zoom,
    );
    if st.transform.rotation != 0 {
        fit_summary.push_str(&format!(" · {}°", st.transform.rotation));
    }
    out.push(kv_w("适配", &fit_summary, cols, 6));
    let mut bright_spans = vec![Span::styled(" 亮度    ", th::muted())];
    bright_spans.extend(th::bar_spans(
        st.transform.brightness,
        cols.saturating_sub(17).clamp(6, 14),
        th::accent(),
    ));
    bright_spans.push(Span::styled(
        format!(" {}%", st.transform.brightness_percent()),
        th::text(),
    ));
    out.push(Line::from(bright_spans));
    out
}

/// 选中项完整详情（属性 + 适配摘要合并版，供紧凑高度及详情页降级使用）。
pub fn media_detail_lines(st: &AppState, cols: usize) -> Vec<Line<'static>> {
    let mut out = media_info_lines(st, cols);
    if st.selected_media().is_none() {
        return out;
    }
    out.push(Line::from(""));
    out.push(kv_w("目标", &st.apply_target.label(), cols, 6));
    let mut bright_spans = vec![Span::styled(" 亮度    ", th::muted())];
    bright_spans.extend(th::bar_spans(
        st.transform.brightness,
        cols.saturating_sub(17).clamp(6, 12),
        th::accent(),
    ));
    bright_spans.push(Span::styled(
        format!(" {}%", st.transform.brightness_percent()),
        th::text(),
    ));
    out.push(Line::from(bright_spans));
    let mut fit_summary = format!(
        "{} · {:.2}×",
        crate::model::fit_label(&st.transform.fit),
        st.transform.zoom,
    );
    if st.transform.rotation != 0 {
        fit_summary.push_str(&format!(" · {}°", st.transform.rotation));
    }
    out.push(kv_w("适配", &fit_summary, cols, 6));
    out
}

/// 渲染媒体详情卡片（支持聚焦边框）。
pub fn render_media_detail(f: &mut Frame, area: Rect, st: &AppState) {
    if area.width == 0 || area.height == 0 {
        return;
    }
    let cols = section_inner_cols(area);
    let lines = media_detail_lines(st, cols);
    section_focused(f, area, "媒体详情", None, st.focus == Focus::Detail, lines);
}

/// 输出详情（Outputs 页右栏：分栏胶囊 + 亮度仪表条 + 聚焦边框）。
pub fn render_output_detail(f: &mut Frame, area: Rect, st: &AppState) {
    if area.width == 0 || area.height == 0 {
        return;
    }
    let cols = section_inner_cols(area);
    let mut lines: Vec<Line<'static>> = Vec::new();
    match st.selected_output.clone() {
        None => lines.push(Line::from(Span::styled(
            " （未选输出；按 3 到显示器页用 ↑↓ 选择）",
            th::muted(),
        ))),
        Some(name) => {
            let out = st.outputs.outputs.iter().find(|o| o.name == name);
            let ch = st.status.channels.iter().find(|c| c.output == name);
            match out {
                Some(o) => {
                    let (conn_badge, conn_style) = if o.connected {
                        (" ● 已连接 ", th::chip_live())
                    } else {
                        (" ○ 已断开 ", th::muted())
                    };
                    let mut head = vec![
                        Span::raw(" "),
                        Span::styled(name.clone(), th::accent_bold()),
                        Span::raw("  "),
                        Span::styled(conn_badge, conn_style),
                    ];
                    if ch.is_some_and(|c| c.pinned) {
                        head.push(Span::raw(" "));
                        head.push(Span::styled(" 📌 只放这一项 ", th::chip_warn()));
                    }
                    lines.push(Line::from(head));
                    lines.push(kv_w(
                        "模式",
                        &format!(
                            "{} · {} 个可用模式",
                            o.mode.as_deref().unwrap_or("-"),
                            o.mode_count
                        ),
                        cols,
                        8,
                    ));
                    if let Some((w, h, hz)) = parse_mode(o.mode.as_deref()) {
                        lines.push(kv_w("分辨率", &format!("{w}x{h} @ {hz} Hz"), cols, 8));
                    }
                    if let Some(c) = ch {
                        lines.push(kv_w(
                            "解码器",
                            &format!("{} · {}", c.state, c.decoder),
                            cols,
                            8,
                        ));
                    }
                }
                None => lines.push(Line::from(Span::styled(
                    format!(" {name}（daemon 已不再报告该输出）"),
                    th::warn(),
                ))),
            }
            lines.push(Line::from(""));
            lines.push(Line::from(Span::styled(" 实时适配", th::muted())));
            let mut fit_spans = vec![Span::styled("  fit     ", th::muted())];
            for mode in FIT_MODES {
                let active = st.transform.fit == mode;
                fit_spans.push(Span::styled(
                    format!(" {mode} "),
                    if active {
                        th::chip_tab_active()
                    } else {
                        th::chip_tab_inactive()
                    },
                ));
                fit_spans.push(Span::raw(" "));
            }
            lines.push(Line::from(fit_spans));
            lines.push(Line::from(vec![
                Span::styled("  适配    ", th::muted()),
                Span::styled(
                    format!(
                        "{} · zoom {:.2}× · offset ({:.0}, {:.0})",
                        crate::model::fit_label(&st.transform.fit),
                        st.transform.zoom,
                        st.transform.offset_x,
                        st.transform.offset_y
                    ),
                    th::text(),
                ),
            ]));
            let mut rot_spans = vec![Span::styled("  旋转    ", th::muted())];
            for deg in [0u32, 90, 180, 270] {
                let active = st.transform.rotation == deg;
                rot_spans.push(Span::styled(
                    format!(" {deg}° "),
                    if active {
                        th::chip_tab_active()
                    } else {
                        th::chip_tab_inactive()
                    },
                ));
                rot_spans.push(Span::raw(" "));
            }
            rot_spans.push(Span::styled("(X)", th::muted()));
            lines.push(Line::from(rot_spans));

            let mut bright_spans = vec![Span::styled("  亮度    ", th::muted())];
            bright_spans.extend(th::bar_spans(st.transform.brightness, 10, th::accent()));
            bright_spans.push(Span::styled(
                format!(" {}% (b/B)", st.transform.brightness_percent()),
                th::text(),
            ));
            lines.push(Line::from(bright_spans));
            if st.dirty {
                lines.push(Line::from(Span::styled(
                    "  * 有未保存改动（S 才会写入配置）",
                    th::warn_bold(),
                )));
            }
        }
    }
    section_focused(
        f,
        area,
        "输出与实时适配",
        None,
        st.focus == Focus::Detail,
        lines,
    );
}

/// 解析 `WxH@R.RRR`（daemon 模式串）。
pub fn parse_mode(mode: Option<&str>) -> Option<(u32, u32, String)> {
    let mode = mode?;
    let (wh, hz) = mode.split_once('@')?;
    let (w, h) = wh.split_once('x')?;
    Some((w.parse().ok()?, h.parse().ok()?, hz.to_string()))
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::expect_used)]

    use super::*;
    use crate::model::MEDIA_PAGE_SIZE;
    use crate::ui::widgets::text::display_width;
    use liuguang_ipc::protocol::MediaItem;

    fn item(i: usize, name: &str) -> MediaItem {
        MediaItem {
            id: format!("/srv/{i}"),
            source_id: "s".into(),
            name: name.to_string(),
            path: format!("/srv/wallpapers/收藏/{name}"),
            kind: if i % 3 == 2 {
                "video".into()
            } else {
                "image".into()
            },
            size_bytes: 1024 * 1024,
            modified_unix: 1_760_000_000,
            details: None,
        }
    }

    fn state(n: usize, name: &str) -> AppState {
        let mut st = AppState::new();
        st.media.items = (0..n)
            .map(|i| item(i, &format!("{name}_{i}.png")))
            .collect();
        st.media.total = n;
        st.media.page_size = MEDIA_PAGE_SIZE;
        st
    }

    #[test]
    fn empty_library_is_actionable() {
        let st = state(0, "x");
        let text: String = media_lines(&st, 10, 80)
            .iter()
            .map(|l| l.to_string())
            .collect::<Vec<_>>()
            .join("\n");
        assert!(text.contains("空"));
        assert!(text.contains("输入服务器绝对路径"));
    }

    #[test]
    fn scanning_state_is_visible() {
        let mut st = state(0, "x");
        st.media.scanning = true;
        let text: String = media_lines(&st, 10, 80)
            .iter()
            .map(|l| l.to_string())
            .collect::<Vec<_>>()
            .join("\n");
        assert!(text.contains("正在扫描"), "{text}");
    }

    #[test]
    fn long_chinese_names_are_width_safe() {
        let st = state(
            3,
            "城市夜景_最终版_3840x2400_第三批修订_请勿删除_很长很长的文件名",
        );
        for cols in [20usize, 30, 40, 60] {
            for line in media_lines(&st, 10, cols) {
                let s = line.to_string();
                assert!(
                    display_width(&s) <= cols.max(4) + 2,
                    "cols={cols} 超宽: {s}"
                );
                assert!(!s.contains('\u{FFFD}'));
            }
        }
    }

    #[test]
    fn selected_row_marked_and_styled() {
        let mut st = state(5, "a");
        st.media_cursor = 2;
        let lines = media_lines(&st, 10, 80);
        let body: Vec<&Line> = lines
            .iter()
            .filter(|l| l.to_string().starts_with(SELECT_MARKER))
            .collect();
        assert_eq!(body.len(), 1);
        assert!(body[0].to_string().contains("a_2.png"));
    }

    #[test]
    fn offline_state_visible() {
        let mut st = state(3, "a");
        st.connection = crate::model::Connection::Offline("boom".into());
        let text: String = media_lines(&st, 10, 80)
            .iter()
            .map(|l| l.to_string())
            .collect::<Vec<_>>()
            .join("\n");
        assert!(text.contains("断线"));
        assert!(text.contains("最近一次"));
    }

    #[test]
    fn paging_hint_only_when_needed() {
        let mut st = state(10, "a");
        let text: String = media_lines(&st, 40, 80)
            .iter()
            .map(|l| l.to_string())
            .collect::<Vec<_>>()
            .join("\n");
        assert!(!text.contains("PgUp/PgDn"));
        st.media.total = 10_000;
        let text: String = media_lines(&st, 40, 80)
            .iter()
            .map(|l| l.to_string())
            .collect::<Vec<_>>()
            .join("\n");
        assert!(text.contains("PgUp/PgDn"));
        assert!(text.contains("共 10000 项"));
    }

    #[test]
    fn detail_keeps_full_path() {
        let st = state(
            1,
            "城市夜景_最终版_3840x2400_第三批修订_请勿删除_很长很长的文件名.png",
        );
        let expected = st.media.items[0].path.clone();
        for cols in [20usize, 40, 100] {
            let joined: String = media_detail_lines(&st, cols)
                .iter()
                .map(|l| l.to_string())
                .collect::<Vec<_>>()
                .join("");
            let compact: String = joined.chars().filter(|c| !c.is_whitespace()).collect();
            for c in expected.chars().filter(|c| !c.is_whitespace()) {
                assert!(compact.contains(c), "cols={cols} 丢失 {c:?}");
            }
        }
    }

    #[test]
    fn detail_shows_metadata_state() {
        let mut st = state(1, "a.png");
        let text: String = media_detail_lines(&st, 60)
            .iter()
            .map(|l| l.to_string())
            .collect::<Vec<_>>()
            .join("\n");
        assert!(!text.contains("完整元数据"), "{text}");
        assert!(!text.contains("待取"), "{text}");
        st.detail = Some(st.media.items[0].clone());
        let text: String = media_detail_lines(&st, 60)
            .iter()
            .map(|l| l.to_string())
            .collect::<Vec<_>>()
            .join("\n");
        assert!(!text.contains("完整元数据"), "{text}");
        st.detail = None;
        st.detail_error = Some("NOT_FOUND: x".into());
        let text: String = media_detail_lines(&st, 60)
            .iter()
            .map(|l| l.to_string())
            .collect::<Vec<_>>()
            .join("\n");
        assert!(text.contains("获取失败"), "{text}");
    }

    #[test]
    fn selected_row_right_aligns_suffix() {
        let mut st = state(3, "sample");
        st.media_cursor = 0;
        let lines = media_lines_with_options(&st, 10, 60, false, false);
        let row0 = lines[0].to_string();
        let row1 = lines[1].to_string();
        assert_eq!(display_width(&row0), 60, "选中行应整行对齐 60 列：{row0:?}");
        assert!(row0.ends_with("图片 · 1.0 MiB"), "{row0:?}");
        assert!(row1.ends_with("图片 · 1.0 MiB"), "{row1:?}");
        assert_eq!(
            row0.find("图片 · 1.0 MiB")
                .map(|b| display_width(&row0[..b])),
            row1.find("图片 · 1.0 MiB")
                .map(|b| display_width(&row1[..b])),
            "选中行与未选中行的右侧标签应垂直对齐：\n{row0}\n{row1}"
        );
    }

    #[test]
    fn mode_parsing() {
        assert_eq!(
            parse_mode(Some("3840x2400@60.000")),
            Some((3840, 2400, "60.000".to_string()))
        );
        assert_eq!(parse_mode(Some("bad")), None);
        assert_eq!(parse_mode(None), None);
    }
}
