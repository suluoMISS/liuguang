//! 设置 Settings：媒体来源、转场效果、解码与 HDR 策略、配置保存与重载。

use crate::model::{AppState, DURATION_MAX_MS, Focus};
use crate::ui::theme as th;
use crate::ui::widgets::text::{pad_display, truncate_display};
use crate::ui::widgets::{
    disabled_note, kv_spans, kv_w, section_focused, section_inner_cols, text_line,
};
use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::text::{Line, Span};

/// 主体：媒体来源 + 转场草稿 + 解码/HDR 运行时选项 + 保存/重载。
pub fn render(f: &mut Frame, area: Rect, st: &AppState) {
    let cols = section_inner_cols(area);
    let mut lines: Vec<Line<'static>> = Vec::new();

    // 1) 媒体来源（与来源管理弹窗共享能力，光标直接在设置页可用 ↑↓ 选择）
    lines.push(Line::from(vec![
        Span::styled(" ✦ 媒体来源", th::accent_bold()),
        Span::styled(
            format!(
                "  （{} 个 · 缺失 {} · 新建 {}/递归={}）",
                st.sources.sources.len(),
                st.sources.missing,
                st.source_kind,
                if st.source_recursive { "是" } else { "否" }
            ),
            th::muted(),
        ),
    ]));
    if st.sources.sources.is_empty() {
        lines.push(Line::from(Span::styled(
            "  （daemon 未配置来源：按 a 新增目录）",
            th::warn(),
        )));
    } else {
        let max_show = 4usize;
        let start = st.sources_cursor.saturating_sub(max_show.saturating_sub(1));
        for (i, s) in st
            .sources
            .sources
            .iter()
            .enumerate()
            .skip(start)
            .take(max_show)
        {
            let selected = i == st.sources_cursor;
            let row = truncate_display(
                &format!(
                    "{} {} {} ({}){}",
                    if selected { th::SELECT_ROW } else { " " },
                    if s.available { "●" } else { "○" },
                    s.name,
                    s.kind,
                    if s.available { "" } else { " [缺失]" }
                ),
                cols,
            );
            if selected {
                lines.push(Line::from(Span::styled(
                    pad_display(&row, cols),
                    th::selected_row(),
                )));
            } else {
                lines.push(Line::from(Span::styled(row, th::text())));
            }
        }
    }
    lines.push(text_line("", cols));

    // 2) 转场效果
    let d = &st.transition;
    let mut effect_pills = Vec::new();
    for e in crate::model::EFFECTS_IMPLEMENTED {
        let active = d.effect == e;
        effect_pills.push(Span::styled(
            format!(" {e} "),
            if active {
                th::chip_tab_active()
            } else {
                th::chip_tab_inactive()
            },
        ));
        effect_pills.push(Span::raw(" "));
    }
    if !crate::model::effect_is_available(&d.effect) {
        effect_pills.push(Span::styled(
            format!(" {} (Disabled) ", d.effect),
            th::chip_warn(),
        ));
    }
    effect_pills.push(Span::styled(" ([ ])", th::muted()));

    let mut easing_pills = Vec::new();
    for e in crate::model::EASINGS {
        let active = d.easing == e;
        easing_pills.push(Span::styled(
            format!(" {e} "),
            if active {
                th::chip_tab_active()
            } else {
                th::chip_tab_inactive()
            },
        ));
        easing_pills.push(Span::raw(" "));
    }
    easing_pills.push(Span::styled(" ({ })", th::muted()));

    let ratio = (d.duration_ms as f32 / DURATION_MAX_MS as f32).clamp(0.0, 1.0);
    let bar_w = cols.saturating_sub(28).clamp(8, 20);
    let mut dur_spans = th::bar_spans(ratio, bar_w, th::accent());
    dur_spans.push(Span::styled(
        format!("  {} ms (< >)", d.duration_ms),
        th::text(),
    ));

    lines.push(Line::from(Span::styled(" ✦ 转场效果", th::accent_bold())));
    lines.push(kv_spans("效果", effect_pills, cols, 8));
    lines.push(kv_spans("缓动", easing_pills, cols, 8));
    lines.push(kv_spans("时长", dur_spans, cols, 8));

    if !crate::model::effect_is_available(&d.effect) {
        lines.push(disabled_note(
            &format!(
                "当前 `{}` 未实现（daemon 会回退成 fade）—— 请选 {} 再按 A 试用",
                d.effect,
                crate::model::EFFECTS_IMPLEMENTED.join("/")
            ),
            cols,
        ));
    }

    lines.push(text_line("", cols));

    // 3) 解码与 HDR 策略（与 GUI 设置页对应）
    lines.push(Line::from(Span::styled(" ✦ 解码与 HDR", th::accent_bold())));
    lines.push(kv_spans(
        "HDR 映射",
        vec![
            Span::styled(format!(" {} ", st.hdr_tonemap), th::chip_info()),
            Span::styled("  ", th::text()),
            Span::styled("[t]", th::keycap()),
            Span::styled(" 切换  · 峰值 ", th::muted()),
            Span::styled(format!("{} nits ", st.hdr_peak_nits), th::text()),
            Span::styled("[(/)]", th::keycap()),
        ],
        cols,
        12,
    ));
    lines.push(kv_spans(
        "转码编码器",
        vec![
            Span::styled(format!(" {} ", st.transcode_encoder), th::chip_video()),
            Span::styled("  ", th::text()),
            Span::styled("[e]", th::keycap()),
            Span::styled(" 切换（auto / gpu / cpu）", th::muted()),
        ],
        cols,
        12,
    ));

    if st.dirty || st.sources_dirty {
        lines.push(text_line("", cols));
        lines.push(disabled_note(
            "有未保存改动（S 才写入配置；放弃/重载不写磁盘）",
            cols,
        ));
    }
    let footer = format!("来源 {} 个", st.sources.sources.len());
    section_focused(
        f,
        area,
        "设置",
        Some(&footer),
        st.focus == Focus::List,
        lines,
    );
}

/// 详情栏：转场实现矩阵 + 配置路径与扫描状态。
pub fn render_detail(f: &mut Frame, area: Rect, st: &AppState) {
    let cols = section_inner_cols(area);
    let mut lines = vec![Line::from(Span::styled(
        " 转场可选效果（未实现项明确标 Disabled）",
        th::muted(),
    ))];
    for e in crate::model::EFFECTS {
        let active = e == st.transition.effect;
        let mark = if active { "▸ " } else { "  " };
        if crate::model::effect_is_available(e) {
            lines.push(Line::from(vec![
                Span::styled(
                    format!("  {mark}{e}"),
                    if active {
                        th::accent_bold()
                    } else {
                        th::text()
                    },
                ),
                Span::styled("  可用", th::ok()),
            ]));
        } else {
            lines.push(Line::from(vec![
                Span::styled(
                    format!("  {mark}{e}"),
                    if active { th::warn_bold() } else { th::muted() },
                ),
                Span::styled(
                    "  Disabled —— daemon 尚未实现（会回退成 fade）",
                    th::muted(),
                ),
            ]));
        }
    }
    lines.push(text_line("", cols));
    lines.push(Line::from(Span::styled(" 配置文件与索引状态", th::muted())));
    lines.push(kv_w(
        "配置路径",
        st.config_path
            .as_deref()
            .unwrap_or("（尚未保存过；按 S 后由 daemon 回传实际路径）"),
        cols,
        10,
    ));
    lines.push(kv_w("来源根", &st.sources.root, cols, 10));
    lines.push(kv_w("扫描状态", &st.scan.label(), cols, 10));
    lines.push(kv_w(
        "方向",
        st.transition.direction.as_deref().unwrap_or("(未指定)"),
        cols,
        10,
    ));
    section_focused(f, area, "设置详情", None, st.focus == Focus::Detail, lines);
}
