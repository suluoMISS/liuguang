//! 总览 Overview：Bento 全局控制台 + 系统对账与关于（全部来自 daemon IPC）。

use crate::model::{
    AppState, Focus, UiStatus, format_fps_int, format_uptime, pause_reason_label, split_media_path,
};
use crate::ui::theme as th;
use crate::ui::widgets::text::{display_width, truncate_display, wrap_display};
use crate::ui::widgets::{kv_spans, kv_w, section_focused, section_inner_cols, text_line};
use ratatui::Frame;
use ratatui::layout::{Constraint, Direction, Layout, Rect};
use ratatui::style::Modifier;
use ratatui::text::{Line, Span};
use ratatui::widgets::{Block, Borders, Sparkline};

/// 主体：Bento 多卡片总览。
pub fn render(f: &mut Frame, area: Rect, st: &AppState) {
    render_with_mode(f, area, st, false);
}

/// 按布局模式渲染 Bento 总览（`single_column == true` 时嵌入输出通道摘要）。
pub fn render_with_mode(f: &mut Frame, area: Rect, st: &AppState, single_column: bool) {
    if area.width == 0 || area.height == 0 {
        return;
    }
    let hero_focused = st.focus == Focus::List;
    if area.height < 16 {
        render_hero_card(f, area, st, hero_focused);
        return;
    }

    let hero_h = hero_height_for(st, area.height);
    if area.width < 64 && area.height >= 22 {
        let gauge_h: u16 = 6;
        let spark_h: u16 = 6;
        let has_bottom = area.height.saturating_sub(hero_h + gauge_h + spark_h) >= 5;
        let constraints = if has_bottom {
            vec![
                Constraint::Length(hero_h),
                Constraint::Length(gauge_h),
                Constraint::Length(spark_h),
                Constraint::Min(5),
            ]
        } else {
            vec![
                Constraint::Length(hero_h),
                Constraint::Length(gauge_h),
                Constraint::Min(5),
            ]
        };
        let chunks = Layout::default()
            .direction(Direction::Vertical)
            .constraints(constraints)
            .split(area);
        render_hero_card(f, chunks[0], st, hero_focused);
        render_telemetry_gauges(f, chunks[1], st, "资源占用");
        render_cpu_sparkline(f, chunks[2], st);
        if has_bottom && chunks.len() >= 4 {
            render_context_card(f, chunks[3], st, single_column);
        }
        return;
    }

    let telemetry_h = if area.height >= 26 { 8 } else { 7 };
    let has_bottom = area.height.saturating_sub(hero_h + telemetry_h) >= 5;
    let constraints = if has_bottom {
        vec![
            Constraint::Length(hero_h),
            Constraint::Length(telemetry_h),
            Constraint::Min(5),
        ]
    } else {
        vec![Constraint::Length(hero_h), Constraint::Min(6)]
    };
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints(constraints)
        .split(area);

    render_hero_card(f, chunks[0], st, hero_focused);
    render_telemetry_row(f, chunks[1], st);
    if has_bottom && chunks.len() >= 3 {
        render_context_card(f, chunks[2], st, single_column);
    }
}

fn hero_height_for(st: &AppState, total_h: u16) -> u16 {
    let mut need: u16 = 6;
    if !st.connection.is_online() {
        need += 1;
    }
    if st.apply_phase.is_some() {
        need += 1;
    }
    if total_h < 22 {
        need.min(total_h.saturating_sub(6)).max(4)
    } else {
        need.min(9)
    }
}

fn render_hero_card(f: &mut Frame, area: Rect, st: &AppState, focused: bool) {
    let cols = section_inner_cols(area);
    let mut lines: Vec<Line<'static>> = Vec::new();
    if !st.connection.is_online() {
        lines.push(Line::from(Span::styled(
            truncate_display(
                &format!(
                    " ✖ 断线：{}（按 e 重连；以下为最近一次已知状态）",
                    st.connection.label()
                ),
                cols,
            ),
            th::error_bold(),
        )));
    }

    let ui = st.ui_status();
    let (badge_text, badge_style) = if !st.connection.is_online() {
        (" ✖ 已断线 ", th::chip_error())
    } else {
        match ui {
            UiStatus::Playing => (" ▶ 播放中 ", th::chip_live()),
            UiStatus::Paused => (" ⏸ 已暂停 ", th::chip_warn()),
            UiStatus::Static => (" ▣ 静态壁纸 ", th::chip_info()),
            UiStatus::Loading => (" ⏳ 加载中 ", th::chip_warn()),
            UiStatus::Error => (" ✖ 异常 ", th::chip_error()),
            UiStatus::HeadlessReady => (" ◆ Headless ", th::chip_info()),
            UiStatus::Unknown => (" ■ 待命 ", th::muted()),
        }
    };
    let status_tag = format!("{}  ", ui.label());
    let raw_media = st
        .current_media()
        .unwrap_or_else(|| "（暂无播放媒体）".to_string());
    let (name, parent) = split_media_path(&raw_media);
    let pin_chip = if st.any_pinned() { " 📌只放 " } else { "" };
    let fixed_w =
        2 + display_width(badge_text) + display_width(&status_tag) + display_width(pin_chip);
    let name_max = cols.saturating_sub(fixed_w).max(8);
    let shown_name = truncate_display(name, name_max);
    let mut head_spans = vec![
        Span::raw(" "),
        Span::styled(badge_text, badge_style),
        Span::raw(" "),
    ];
    if st.any_pinned() {
        head_spans.push(Span::styled(pin_chip, th::chip_warn()));
        head_spans.push(Span::raw(" "));
    }
    head_spans.push(Span::styled(status_tag, th::muted()));
    head_spans.push(Span::styled(
        shown_name,
        th::text().add_modifier(Modifier::BOLD),
    ));
    lines.push(Line::from(head_spans));

    if !parent.is_empty() {
        lines.push(kv_w("媒体目录", parent, cols, 10));
    }

    let out_name = st.selected_output.as_deref().unwrap_or("(未选)");
    let mode_text = st.status.mode.as_deref().unwrap_or("-");
    let dec_text = st.status.decoder.as_str();
    let pipe_spans = vec![
        Span::styled(format!(" {out_name} "), th::chip_info()),
        Span::styled(format!("  {mode_text}  "), th::text()),
        Span::styled(
            format!(" {dec_text} "),
            if dec_text.starts_with("vulkan") || dec_text.starts_with("vaapi") {
                th::chip_video()
            } else {
                th::muted()
            },
        ),
        Span::styled(
            format!(
                "  亮度 {}% · 运行 {}",
                st.transform.brightness_percent(),
                format_uptime(st.status.uptime_seconds)
            ),
            th::muted(),
        ),
    ];
    lines.push(kv_spans("输出通道", pipe_spans, cols, 10));

    let pause_text = st.active_pause_reason().unwrap_or("未暂停");
    let source_text = format!(
        "{}  │  daemon: {}  │  暂停: {}",
        st.playlist_source_label(),
        st.status.state,
        pause_text
    );
    lines.push(kv_w("播放来源", &source_text, cols, 10));

    if let Some(phase) = &st.apply_phase {
        lines.push(Line::from(Span::styled(
            truncate_display(&format!(" 应用状态：{}", phase.label()), cols),
            th::apply_phase_style(phase),
        )));
    }

    let title = format!("总览 · {}", st.page_label());
    let footer = format!("通道 {} 个", st.status.channels.len());
    section_focused(f, area, &title, Some(&footer), focused, lines);
}

fn render_telemetry_row(f: &mut Frame, area: Rect, st: &AppState) {
    if area.width < 66 {
        render_telemetry_gauges(f, area, st, "实时遥测");
        return;
    }
    let cols = Layout::default()
        .direction(Direction::Horizontal)
        .constraints([
            Constraint::Percentage(55),
            Constraint::Length(1),
            Constraint::Min(20),
        ])
        .split(area);
    render_telemetry_gauges(f, cols[0], st, "资源占用");
    render_cpu_sparkline(f, cols[2], st);
}

fn render_telemetry_gauges(f: &mut Frame, area: Rect, st: &AppState, title: &str) {
    let cols = section_inner_cols(area);
    let m = &st.metrics;
    let bar_w = cols.saturating_sub(26).clamp(8, 20);
    let fps_ratio = if m.fps.is_finite() && m.fps > 0.0 {
        (m.fps / 60.0).clamp(0.0, 1.0)
    } else {
        0.0
    };
    let cpu_ratio = if m.cpu_percent.is_finite() && m.cpu_percent > 0.0 {
        (m.cpu_percent / 100.0).clamp(0.0, 1.0)
    } else {
        0.0
    };
    let mem_mib = m.mem_bytes as f64 / (1024.0 * 1024.0);
    let mem_ratio = ((mem_mib / 512.0) as f32).clamp(0.0, 1.0);

    let mut fps_spans = th::bar_spans(fps_ratio, bar_w, th::ok());
    fps_spans.push(Span::styled(
        format!("  {}", format_fps_int(f64::from(m.fps))),
        th::text(),
    ));

    let mut cpu_spans = th::bar_spans(cpu_ratio, bar_w, th::meter_style(cpu_ratio));
    cpu_spans.push(Span::styled(
        format!("  {:.1}%  ({} 线程)", m.cpu_percent, m.threads),
        th::text(),
    ));

    let mut mem_spans = th::bar_spans(mem_ratio, bar_w, th::meter_style(mem_ratio));
    mem_spans.push(Span::styled(format!("  {:.0} MiB", mem_mib), th::text()));

    let mut lines = vec![
        kv_spans("帧率", fps_spans, cols, 6),
        kv_spans("CPU", cpu_spans, cols, 6),
        kv_spans("内存", mem_spans, cols, 6),
    ];
    if area.height >= 7 {
        lines.push(kv_w(
            "缓存",
            &format!(
                "预读 {} 项 ({:.1} MiB) · 转码 {:.1} MiB",
                m.preload_cache_items,
                m.preload_cache_bytes as f64 / (1024.0 * 1024.0),
                m.transcode_disk_bytes as f64 / (1024.0 * 1024.0)
            ),
            cols,
            6,
        ));
    }
    section_focused(f, area, title, None, false, lines);
}

fn render_cpu_sparkline(f: &mut Frame, area: Rect, st: &AppState) {
    if area.width < 6 || area.height < 3 {
        return;
    }
    let mut series = st.telemetry.cpu_series();
    if series.is_empty() {
        let cur = if st.metrics.cpu_percent.is_finite() && st.metrics.cpu_percent > 0.0 {
            (st.metrics.cpu_percent * 10.0).round() as u64
        } else {
            0
        };
        series.push(cur);
    }
    let max_val = series.iter().copied().max().unwrap_or(100).max(100);
    let inner_w = area.width.saturating_sub(2) as usize;
    let tail_start = series.len().saturating_sub(inner_w);
    let visible = &series[tail_start..];
    let title = format!(
        " 负载走势 · CPU {:.1}% · {} ",
        st.metrics.cpu_percent,
        format_fps_int(f64::from(st.metrics.fps))
    );
    let mut block = Block::default()
        .borders(Borders::ALL)
        .border_type(ratatui::widgets::BorderType::Rounded)
        .border_style(th::border())
        .style(th::panel_bg())
        .title(Line::from(Span::styled(title, th::title_focused(false))));
    if area.width >= 6 {
        block = block.padding(ratatui::widgets::Padding::horizontal(1));
    }
    let spark = Sparkline::default()
        .block(block)
        .data(visible)
        .max(max_val)
        .style(th::accent());
    f.render_widget(spark, area);
}

fn render_context_card(f: &mut Frame, area: Rect, st: &AppState, single_column: bool) {
    let cols = section_inner_cols(area);
    let mut lines: Vec<Line<'static>> = Vec::new();
    if single_column {
        if st.status.channels.is_empty() {
            lines.push(Line::from(Span::styled(
                " （当前无活动输出通道）",
                th::muted(),
            )));
        } else {
            for ch in &st.status.channels {
                let (badge, bstyle) = if ch.paused {
                    let label = ch
                        .pause_reason
                        .as_deref()
                        .map(pause_reason_label)
                        .unwrap_or("已暂停");
                    (format!(" ⏸ {label} "), th::chip_warn())
                } else {
                    (" ● 播放中 ".to_string(), th::chip_live())
                };
                lines.push(Line::from(vec![
                    Span::raw(" "),
                    Span::styled(ch.output.clone(), th::accent_bold()),
                    Span::raw("  "),
                    Span::styled(badge, bstyle),
                    Span::styled(format!("  {} · {}", ch.state, ch.decoder), th::muted()),
                ]));
            }
        }
        if let Some(p) = st.selected_media()
            && area.height >= (st.status.channels.len() as u16 + 6)
        {
            lines.push(text_line("", cols));
            lines.push(Line::from(Span::styled(" 媒体库选中项：", th::muted())));
            for l in wrap_display(&p.path, cols.saturating_sub(2).max(8)) {
                lines.push(Line::from(vec![
                    Span::raw("  "),
                    Span::styled(l, th::text()),
                ]));
            }
        }
        section_focused(f, area, "输出通道", Some("3 显示器 · 4 设置"), false, lines);
        return;
    }

    let m = &st.metrics;
    let commit_str = match &m.commit {
        Some(c) => format!(
            "成功 {} / 尝试 {} / 失败 {}",
            c.commit_success_total, c.attempts, c.failed
        ),
        None => "daemon 未提供（后端不适用）".to_string(),
    };
    let master_str = match &m.master {
        Some(ms) => match ms.master {
            Some(true) => "yes".to_string(),
            Some(false) => "NO（画面可能不更新）".to_string(),
            None => "未知（待首帧确认）".to_string(),
        },
        None => "daemon 未提供".to_string(),
    };
    lines.push(kv_w(
        "提交与DRM",
        &format!("{commit_str} · master={master_str}"),
        cols,
        12,
    ));
    section_focused(f, area, "对账摘要", None, false, lines);
}

/// 详情栏：输出通道状态 + 系统会话/协议/版本/路径/最近错误。
pub fn render_detail(f: &mut Frame, area: Rect, st: &AppState) {
    let focused = st.focus == Focus::Detail;
    let cols = section_inner_cols(area);
    let mut lines: Vec<Line<'static>> = Vec::new();
    if st.status.channels.is_empty() {
        lines.push(Line::from(Span::styled(" （无活动输出通道）", th::muted())));
    }
    for ch in &st.status.channels {
        let (badge, bstyle) = if ch.paused {
            let label = ch
                .pause_reason
                .as_deref()
                .map(pause_reason_label)
                .unwrap_or("已暂停");
            (format!(" ⏸ {label} "), th::chip_warn())
        } else {
            (" ● 播放中 ".to_string(), th::chip_live())
        };
        lines.push(Line::from(vec![
            Span::styled(format!(" ● {}", ch.output), th::accent_bold()),
            Span::raw("  "),
            Span::styled(badge, bstyle),
        ]));
        lines.push(Line::from(Span::styled(
            truncate_display(&format!("   {} · {}", ch.state, ch.decoder), cols),
            th::muted(),
        )));
    }
    lines.push(text_line("", cols));
    lines.push(Line::from(Span::styled(
        " 关于与诊断（仅只读事实）",
        th::accent_bold(),
    )));
    lines.push(kv_w("界面版本", env!("CARGO_PKG_VERSION"), cols, 12));
    lines.push(Line::from(Span::styled(
        truncate_display(
            &format!(
                " 会话 {} · 协议 v{}",
                st.session_kind,
                liuguang_ipc::PROTOCOL_VERSION
            ),
            cols,
        ),
        th::text(),
    )));
    if st.reconnect_attempts > 0 {
        lines.push(kv_w(
            "重连尝试",
            &st.reconnect_attempts.to_string(),
            cols,
            12,
        ));
    }
    let decoder = {
        let top = st.status.decoder.as_str();
        if st.status.channels.is_empty() && top.is_empty() {
            "（未连接或无通道）"
        } else if !st.status.channels.is_empty() {
            st.status.channels[0].decoder.as_str()
        } else {
            top
        }
    };
    lines.push(Line::from(Span::styled(
        " 硬解（daemon status）",
        th::muted(),
    )));
    lines.push(Line::from(Span::styled(
        truncate_display(&format!("  {decoder}"), cols),
        th::text(),
    )));
    lines.push(Line::from(Span::styled(" daemon 版本", th::muted())));
    lines.push(Line::from(Span::styled(
        truncate_display("  daemon 未提供该字段（不猜）", cols),
        th::muted(),
    )));
    lines.push(kv_w("socket", &st.socket_path, cols, 12));
    lines.push(kv_w(
        "配置",
        st.config_path
            .as_deref()
            .unwrap_or("（尚未保存过；按 S 回传实际路径）"),
        cols,
        12,
    ));
    lines.push(text_line("", cols));
    if st.recent_errors.is_empty() {
        lines.push(Line::from(Span::styled(" 最近错误：（无）", th::muted())));
    } else {
        lines.push(Line::from(Span::styled(
            format!(" 最近错误（最多 {} 条）：", crate::model::MAX_RECENT_ERRORS),
            th::error(),
        )));
        for err in st.recent_errors.iter().rev().take(3) {
            let max_w = cols.saturating_sub(4).max(12);
            let full = format!("  · {err}");
            if unicode_width::UnicodeWidthStr::width(full.as_str()) <= cols {
                lines.push(Line::from(Span::styled(full, th::error())));
            } else {
                // 优先按冒号折行（当后半段能完整放进第二行时），其次按空格/宽度截断，避免英文短语被劈开
                let colon_byte = err
                    .char_indices()
                    .take_while(|&(i, _)| {
                        unicode_width::UnicodeWidthStr::width(&err[..i]) + 4 < cols
                    })
                    .filter_map(|(i, ch)| {
                        if matches!(ch, '：' | ':') {
                            let b = i + ch.len_utf8();
                            if unicode_width::UnicodeWidthStr::width(err[b..].trim_start()) <= max_w
                            {
                                Some(b)
                            } else {
                                None
                            }
                        } else {
                            None
                        }
                    })
                    .next();
                let split_byte = colon_byte.or_else(|| {
                    err.char_indices()
                        .take_while(|&(i, _)| {
                            unicode_width::UnicodeWidthStr::width(&err[..i]) + 4 < cols
                        })
                        .filter_map(|(i, ch)| {
                            if matches!(ch, '：' | ':' | ' ') {
                                Some(i + ch.len_utf8())
                            } else {
                                None
                            }
                        })
                        .last()
                });
                let (head, tail) = if let Some(b) = split_byte {
                    (err[..b].trim_end(), err[b..].trim_start())
                } else {
                    let mut w = 4usize;
                    let mut cut = 0usize;
                    for (i, ch) in err.char_indices() {
                        let cw = unicode_width::UnicodeWidthChar::width(ch).unwrap_or(1);
                        if w + cw > cols {
                            break;
                        }
                        w += cw;
                        cut = i + ch.len_utf8();
                    }
                    (&err[..cut], err[cut..].trim_start())
                };
                lines.push(Line::from(Span::styled(
                    truncate_display(&format!("  · {head}"), cols),
                    th::error(),
                )));
                if !tail.is_empty() {
                    lines.push(Line::from(Span::styled(
                        truncate_display(&format!("    {tail}"), max_w + 4),
                        th::error(),
                    )));
                }
            }
        }
    }
    lines.push(text_line("", cols));
    lines.push(Line::from(vec![
        Span::raw(" "),
        Span::styled("[e]", th::keycap()),
        Span::styled(" 按 e 重连  ", th::muted()),
        Span::styled("[R]", th::keycap()),
        Span::styled(" 重载  ", th::muted()),
        Span::styled("[S]", th::keycap()),
        Span::styled(" 保存", th::muted()),
    ]));
    section_focused(f, area, "输出与关于", None, focused, lines);
}
