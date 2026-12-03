//! t70：TUI 与 GUI 核心交互逻辑对齐测试。

#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::time::Instant;

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers, MouseButton, MouseEvent, MouseEventKind};
use liuguang_ipc::protocol::{CompatState, EventKind, EventMessage};
use liuguang_tui::{
    Action, App, AppState, MediaFilter, MediaSort, MockCall, MockControl, MockScenario, Page,
};
use ratatui::Terminal;
use ratatui::backend::TestBackend;

fn key(code: KeyCode) -> KeyEvent {
    KeyEvent::new(code, KeyModifiers::NONE)
}

fn mouse_click(col: u16, row: u16) -> MouseEvent {
    MouseEvent {
        kind: MouseEventKind::Down(MouseButton::Left),
        column: col,
        row,
        modifiers: KeyModifiers::NONE,
    }
}

fn draw(app: &mut App<MockControl>, w: u16, h: u16) -> Vec<String> {
    let mut term = Terminal::new(TestBackend::new(w, h)).expect("TestBackend");
    term.draw(|f| liuguang_tui::ui::draw(f, &app.state))
        .expect("draw");
    let buf = term.backend().buffer().clone();
    let mut lines = Vec::with_capacity(buf.area.height as usize);
    for y in 0..buf.area.height {
        let mut line = String::new();
        let mut skip = 0usize;
        for x in 0..buf.area.width {
            if skip > 0 {
                skip -= 1;
                continue;
            }
            let sym = buf[(x, y)].symbol();
            line.push_str(sym);
            let cw = unicode_width::UnicodeWidthStr::width(sym);
            if cw > 1 {
                skip = cw - 1;
            }
        }
        lines.push(line);
    }
    lines
}

#[test]
fn default_landing_page_is_library_and_5_pages_match_gui() {
    let state = AppState::new();
    assert_eq!(state.page, Page::Library);
    assert_eq!(
        Page::ALL,
        [
            Page::Library,
            Page::Playlists,
            Page::Outputs,
            Page::Settings,
            Page::Overview,
        ]
    );
}

#[test]
fn library_enter_applies_immediately_and_blocks_unsupported() {
    let mut app = App::new(MockControl::from_scenario(MockScenario {
        outputs: 1,
        media: 3,
        ..MockScenario::default()
    }));
    app.refresh_all();
    assert_eq!(app.state.page, Page::Library);

    app.on_key(key(KeyCode::Enter));
    assert!(
        app.client
            .calls()
            .iter()
            .any(|c| matches!(c, MockCall::SetWallpaper { .. })),
        "Enter 在媒体库应立即触发 SetWallpaper：{:?}",
        app.client.calls()
    );

    // Unsupported 媒体应在客户端直接拦截，不得再触发 SetWallpaper
    let mut unsupported_app = App::new(MockControl::from_scenario(MockScenario {
        outputs: 1,
        media: 2,
        compat_state: Some(CompatState::Unsupported),
        ..MockScenario::default()
    }));
    unsupported_app.refresh_all();
    // 移动光标触发选中项详情兼容查询，然后确认 Enter 拦截
    unsupported_app.on_key(key(KeyCode::Down));
    unsupported_app.on_key(key(KeyCode::Enter));
    let unsupported_sets = unsupported_app
        .client
        .calls()
        .iter()
        .filter(|c| matches!(c, MockCall::SetWallpaper { .. }))
        .count();
    assert_eq!(unsupported_sets, 0, "Unsupported 媒体不得发送 SetWallpaper");
    assert!(
        !unsupported_app.state.recent_errors.is_empty()
            || unsupported_app
                .state
                .notifications
                .iter()
                .any(|n| n.text.contains("不兼容") || n.text.contains("支持")),
        "Unsupported 应给用户明确提示"
    );
}

#[test]
fn needs_preparation_triggers_prepare_and_single_auto_retry() {
    let mut app = App::new(MockControl::from_scenario(MockScenario {
        outputs: 1,
        media: 2,
        needs_preparation: true,
        ..MockScenario::default()
    }));
    app.refresh_all();
    let media_id = app.state.media.items[0].id.clone();

    app.on_action(Action::ApplyWallpaper);
    app.tick(Instant::now());

    assert!(
        app.client
            .calls()
            .iter()
            .any(|c| matches!(c, MockCall::PrepareMedia(p, _) if p == &media_id)),
        "NEEDS_PREPARATION 后应自动调用 PrepareMedia：{:?}",
        app.client.calls()
    );
    let set_calls = app
        .client
        .calls()
        .iter()
        .filter(|c| matches!(c, MockCall::SetWallpaper { .. }))
        .count();
    assert_eq!(
        set_calls,
        2,
        "首次返回 NEEDS_PREPARATION 后，MediaPrepared 应仅自动重试一次 SetWallpaper：{:?}",
        app.client.calls()
    );
    assert!(
        app.state.auto_apply.is_none(),
        "自动重试后应清理 auto_apply"
    );

    // 预期内的"完成后会自动播放"错误事件不得计为 recent_errors
    let mut app2 = App::new(MockControl::from_scenario(MockScenario::default()));
    app2.refresh_all();
    let err_before = app2.state.recent_errors.len();
    app2.client.push_event(
        EventMessage::new(EventKind::Error).with_message("媒体需要转码，完成后会自动播放"),
    );
    app2.drain_events();
    assert_eq!(
        app2.state.recent_errors.len(),
        err_before,
        "预期中的'完成后会自动播放'不得记入 recent_errors"
    );
    assert!(
        app2.state
            .notifications
            .iter()
            .any(|n| n.text.contains("转码准备中")),
        "应以 Info 通知提示转码准备中"
    );
}

#[test]
fn live_transform_push_on_library_and_outputs() {
    let mut app = App::new(MockControl::from_scenario(MockScenario {
        outputs: 1,
        media: 1,
        ..MockScenario::default()
    }));
    app.refresh_all();

    app.on_action(Action::CycleFit(true));
    assert!(
        app.client
            .calls()
            .iter()
            .any(|c| matches!(c, MockCall::SetOutputTransform { .. })),
        "媒体库切 fit 应实时下发 SetOutputTransform：{:?}",
        app.client.calls()
    );

    let before = app
        .client
        .calls()
        .iter()
        .filter(|c| matches!(c, MockCall::SetOutputTransform { .. }))
        .count();
    app.on_action(Action::Goto(Page::Outputs));
    app.on_action(Action::CycleRotation);
    let after = app
        .client
        .calls()
        .iter()
        .filter(|c| matches!(c, MockCall::SetOutputTransform { .. }))
        .count();
    assert_eq!(
        after,
        before + 1,
        "显示器页旋转角度应实时下发 SetOutputTransform"
    );
}

#[test]
fn pin_toggle_favorites_filter_sort_and_history() {
    let mut app = App::new(MockControl::from_scenario(MockScenario {
        outputs: 1,
        media: 3,
        ..MockScenario::default()
    }));
    app.refresh_all();
    assert!(
        app.state.prefs_path.is_none(),
        "测试构造不应触碰真实 gui.json"
    );

    app.on_action(Action::TogglePin);
    assert!(
        app.client
            .calls()
            .iter()
            .any(|c| matches!(c, MockCall::SetPinned { .. })),
        "P 应下发 SetPinned：{:?}",
        app.client.calls()
    );

    // 收藏与筛选/排序
    app.on_action(Action::ToggleFavorite);
    let fav_id = app.state.media.items[0].id.clone();
    assert!(app.state.is_favorite(&fav_id));

    app.on_action(Action::SetFilter(MediaFilter::Favorite));
    assert_eq!(app.state.filter, MediaFilter::Favorite);
    assert_eq!(app.state.media.items.len(), 1);
    assert_eq!(app.state.media.items[0].id, fav_id);

    app.on_action(Action::SetFilter(MediaFilter::All));
    assert_eq!(app.state.media.items.len(), 3);
    while app.state.sort != MediaSort::Resolution {
        app.on_action(Action::SortCycle);
    }
    assert_eq!(app.state.sort, MediaSort::Resolution);
    app.on_action(Action::SortCycle);
    assert_eq!(app.state.sort, MediaSort::Fps);

    // 历史栈回退
    app.state.media_cursor = 0;
    app.on_action(Action::ApplyWallpaper);
    app.on_key(key(KeyCode::Down));
    app.on_action(Action::ApplyWallpaper);
    let calls_before_prev = app
        .client
        .calls()
        .iter()
        .filter(|c| matches!(c, MockCall::SetWallpaper { .. }))
        .count();
    app.on_action(Action::PrevWallpaper);
    let calls_after_prev = app
        .client
        .calls()
        .iter()
        .filter(|c| matches!(c, MockCall::SetWallpaper { .. }))
        .count();
    assert_eq!(
        calls_after_prev,
        calls_before_prev + 1,
        "PrevWallpaper 应从历史栈回退并下发 SetWallpaper"
    );
}

#[test]
fn playlist_delete_requires_confirm_modal() {
    let mut app = App::new(MockControl::from_scenario(MockScenario::default()));
    app.refresh_all();
    app.on_action(Action::Goto(Page::Playlists));
    if app.state.playlists.is_empty() {
        return;
    }

    app.on_action(Action::PlaylistDelete);
    assert!(app.state.modal.is_some(), "D 删除播放列表应先弹确认框");
    assert!(
        !app.client
            .calls()
            .iter()
            .any(|c| matches!(c, MockCall::DeletePlaylist(_))),
        "确认前不得直接删除"
    );

    app.on_key(key(KeyCode::Enter));
    assert!(
        app.client
            .calls()
            .iter()
            .any(|c| matches!(c, MockCall::DeletePlaylist(_))),
        "确认后应调用 DeletePlaylist：{:?}",
        app.client.calls()
    );
}

#[test]
fn mouse_row_click_selects_and_second_click_applies() {
    let mut app = App::new(MockControl::from_scenario(MockScenario {
        outputs: 1,
        media: 3,
        long_names: false,
        ..MockScenario::default()
    }));
    app.state.size = (120, 36);
    app.refresh_all();
    let lines = draw(&mut app, 120, 36);
    let second_title = app.state.media.items[1].name.clone();
    let row = lines
        .iter()
        .position(|l| l.contains(&second_title))
        .expect("应能渲染出第 2 条媒体行") as u16;

    // 首次点击仅选中，不应用（col=30 落在中栏媒体列表区）
    app.on_mouse(mouse_click(30, row));
    assert_eq!(app.state.media_cursor, 1, "首次点击应选中第 2 行");
    let before = app
        .client
        .calls()
        .iter()
        .filter(|c| matches!(c, MockCall::SetWallpaper { .. }))
        .count();

    // 再次点击同一行触发立即应用
    app.on_mouse(mouse_click(30, row));
    let after = app
        .client
        .calls()
        .iter()
        .filter(|c| matches!(c, MockCall::SetWallpaper { .. }))
        .count();
    assert_eq!(after, before + 1, "再次点击已选中媒体行应立即应用壁纸");
}
