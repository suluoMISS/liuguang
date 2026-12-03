//! 渲染层：布局判定 + 页面/部件组合。
//!
//! **只读 [`AppState`]**：不做事件处理、不做 IPC、不碰终端能力探测。
//! 入口是 [`draw`]，它按四档布局把顶栏/导航/页面/底栏/弹窗依次画到 `Frame`。

pub mod layout;
pub mod pages;
pub mod theme;
pub mod widgets;

pub use layout::{Regions, Tier, compute, tier};

use crate::model::AppState;
use ratatui::Frame;

/// 渲染一帧（`Frame` 由调用方持有；本函数不做任何 I/O）。
pub fn draw(f: &mut Frame, st: &AppState) {
    let area = f.area();
    // 仅清屏，不铺实心底块，以透传终端原生背景（含透明/毛玻璃终端）。
    f.render_widget(ratatui::widgets::Clear, area);
    let t = tier(area);

    if t == Tier::Tiny {
        // 极小档：只显示"终端过小 + 当前状态 + 最小快捷键"（不画弹窗，避免挤压）
        widgets::status::render_tiny(f, area, st);
        return;
    }

    let r = compute(area, t);
    match t {
        Tier::Wide | Tier::Medium => {
            widgets::nav::render_tabs(f, r.tabs, st);
            pages::render(f, r, st, false);
            widgets::bars::render_bottom_bar(f, r.bottom, st);
        }
        Tier::Small => {
            widgets::bars::render_top_compact(f, r.top, st, true);
            pages::render(f, r, st, true);
            widgets::bars::render_bottom_small(f, r.bottom, st);
        }
        Tier::Tiny => unreachable!("上面已提前返回"),
    }

    // 弹窗最后画（视觉上捕获焦点）
    widgets::modal::render_modal(f, area, st);
}
