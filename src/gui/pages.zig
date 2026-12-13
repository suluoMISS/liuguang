// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const core = @import("core");
const theme = @import("theme.zig");
const ui_mod = @import("ui.zig");
const text_mod = @import("text.zig");
const icons = @import("icons.zig");
const grid_mod = @import("grid.zig");
const virtual = @import("virtual.zig");
const state_mod = @import("state.zig");
const ipc_worker = @import("ipc_worker.zig");
const Ui = ui_mod.Ui;
const AppState = state_mod.AppState;
pub const ID_NAV_LIBRARY: u32 = 10;
pub const ID_NAV_PLAYLISTS: u32 = 11;
pub const ID_NAV_DISPLAYS: u32 = 12;
pub const ID_NAV_SETTINGS: u32 = 13;
pub const ID_NAV_ABOUT: u32 = 14;
pub const ID_HDR_REFRESH: u32 = 20;
pub const ID_HDR_PAUSE: u32 = 21;
pub const ID_HDR_NEXT: u32 = 22;
pub const ID_HDR_FPS: u32 = 23;
pub const ID_HDR_GRID: u32 = 24;
pub const ID_HDR_LIST: u32 = 25;
pub const ID_HDR_INSPECTOR: u32 = 26;
pub const ID_WIN_MIN: u32 = 27;
pub const ID_WIN_MAX: u32 = 28;
pub const ID_WIN_CLOSE: u32 = 29;
pub const ID_HDR_DRAG: u32 = 30;
pub const ID_LIB_SORT: u32 = 40;
pub const ID_LIB_FILTER: u32 = 41;
pub const ID_LIB_ZOOM: u32 = 42;
pub const ID_LIB_SEARCH: u32 = 43;
pub const ID_DET_APPLY: u32 = 50;
pub const ID_DET_FAV: u32 = 51;
pub const ID_DET_OPEN_DIR: u32 = 52;
pub const ID_DET_OUTPUT: u32 = 53;
pub const ID_DET_BRI_SLIDER: u32 = 54;
pub const ID_DET_BRI_50: u32 = 55;
pub const ID_DET_BRI_75: u32 = 56;
pub const ID_DET_BRI_100: u32 = 57;
pub const ID_DET_FIT: u32 = 58;
pub const ID_DET_ZOOM_DEC: u32 = 59;
pub const ID_DET_ZOOM_INC: u32 = 60;
pub const ID_DET_OX_DEC: u32 = 61;
pub const ID_DET_OX_INC: u32 = 62;
pub const ID_DET_OY_DEC: u32 = 63;
pub const ID_DET_OY_INC: u32 = 64;
pub const ID_DET_ROT: u32 = 65;
pub const ID_DET_RESET: u32 = 66;
pub const ID_DET_EXPANDER: u32 = 67;
pub const ID_DET_PREPARE: u32 = 68;
pub const ID_PL_NEW: u32 = 70;
pub const ID_PL_SAVE: u32 = 71;
pub const ID_PL_DELETE: u32 = 72;
pub const ID_PL_NAME_INPUT: u32 = 73;
pub const ID_PL_ADD_SEL: u32 = 74;
pub const ID_PL_CLEAR: u32 = 75;
pub const ID_PL_MODE: u32 = 76;
pub const ID_PL_IV_DEC: u32 = 77;
pub const ID_PL_IV_INC: u32 = 78;
pub const ID_PL_VID_END: u32 = 79;
pub const ID_PL_NO_REP: u32 = 84;
pub const ID_PL_OUTPUT: u32 = 85;
pub const ID_PL_APPLY: u32 = 86;
pub const ID_DISP_REFRESH: u32 = 80;
pub const ID_DISP_APPLY_BASE: u32 = 1000;
pub const ID_DISP_NEXT_BASE: u32 = 1100;
pub const ID_DISP_PIN_BASE: u32 = 1200;
pub const ID_SET_SVC_START: u32 = 90;
pub const ID_SET_SVC_RESTART: u32 = 91;
pub const ID_SET_SVC_STOP: u32 = 92;
pub const ID_SET_SVC_AUTO: u32 = 93;
pub const ID_SET_SVC_INIT: u32 = 94;
pub const ID_SET_RESCAN: u32 = 95;
pub const ID_SET_ADD_SRC: u32 = 96;
pub const ID_SET_FULLSCREEN: u32 = 97;
pub const ID_SET_DPMS: u32 = 98;
pub const ID_SET_GAMES: u32 = 99;
pub const ID_SET_BATTERY: u32 = 100;
pub const ID_SET_CPU: u32 = 101;
pub const ID_SET_AUTOSTART: u32 = 102;
pub const ID_SET_FROSTED_GLASS: u32 = 103;
pub const ID_SET_ABOUT: u32 = 106;
pub const ID_SET_PICK_FOLDER: u32 = 107;
pub const ID_SET_SRC_KIND: u32 = 108;
pub const ID_SET_SRC_PATH: u32 = 109;
pub const ID_SET_IV_DEC: u32 = 114;
pub const ID_SET_IV_INC: u32 = 115;
pub const ID_SET_GAMES_INPUT: u32 = 116;
pub const ID_SET_IGNORE_INPUT: u32 = 117;
pub const ID_SET_VRAM_ABOVE_DEC: u32 = 118;
pub const ID_SET_VRAM_ABOVE_INC: u32 = 119;
pub const ID_SET_VRAM_BELOW_DEC: u32 = 120;
pub const ID_SET_VRAM_BELOW_INC: u32 = 121;
pub const ID_SET_DMABUF_RGB: u32 = 122;
pub const ID_SET_VAAPI_NODE: u32 = 123;
pub const ID_SET_TONEMAP: u32 = 124;
pub const ID_SET_PEAK_DEC: u32 = 125;
pub const ID_SET_PEAK_INC: u32 = 126;
pub const ID_SET_ENCODER: u32 = 127;
pub const ID_SET_LAYER: u32 = 143;
pub const ID_ABOUT_SHORTCUTS: u32 = 110;
pub const ID_ABOUT_DIALOG: u32 = 111;
pub const ID_MODAL_CLOSE: u32 = 112;
pub const ID_MODAL_BACKDROP: u32 = 128;
pub const ID_NOTICE_CLOSE: u32 = 129;
pub const ID_NOTICE_ACTION: u32 = 130;
pub const ID_CTX_APPLY: u32 = 131;
pub const ID_CTX_PIN: u32 = 132;
pub const ID_CTX_PREPARE: u32 = 133;
pub const ID_CTX_FAV: u32 = 134;
pub const ID_CTX_OPEN_DIR: u32 = 135;
pub const ID_CTX_DELETE: u32 = 136;
pub const ID_SET_LOCALE: u32 = 137;
pub const ID_SET_HW_DECODE: u32 = 138;
pub const ID_SET_PREF_DECODER: u32 = 139;
pub const ID_PL_CONFIRM_DELETE: u32 = 140;
pub const ID_LIB_EMPTY_ACTION: u32 = 141;
pub const ID_SET_MAXIMIZED: u32 = 142;
pub const ID_SET_ANIMATIONS: u32 = 105;
pub const ID_PAL_INPUT: u32 = 144;
pub const ID_SET_LIQUID_GLASS: u32 = 145;
pub const ID_LIB_TRAY: u32 = 146;
pub const ID_DET_PAPER_NONE: u32 = 147;
pub const ID_DET_PAPER_XUAN: u32 = 148;
pub const ID_DET_PAPER_COTTON: u32 = 149;
pub const ID_DET_PAPER_GRAIN: u32 = 150;
pub const ID_DET_PAPER_INTENSITY: u32 = 151;
// Motion language: nearby things glide, distant things dissolve. Keep the
// wallpaper tool quiet; large travel and bouncy springs would feel like a demo.
const ANIM_CURVE: zui.Curve = .{ .cubic = .{ 0.16, 1.0, 0.3, 1.0 } };
const SOFT_CURVE: zui.Curve = .{ .cubic = .{ 0.2, 0.8, 0.2, 1.0 } };
const NAV_CURVE: zui.Curve = .{ .spring = .{ .stiffness = 250, .damping = 28, .mass = 1 } };
const PRESS_CURVE: zui.Curve = .{ .spring = .{ .stiffness = 320, .damping = 24, .mass = 1 } };
const PAGE_TAG_BASE: zui.Tag = 900;
const PAGE_SHIFT_BASE: zui.Tag = 910;
const HEADER_TITLE_BASE: zui.Tag = 920;
const DETAILS_TAG: zui.Tag = 880;
const NAV_INDICATOR_TAG: zui.Tag = 890;
const CARD_TAG_BASE: zui.Tag = 1000; // + page * 64 + slot
const CARD_PRESS_BASE: zui.Tag = 1400;
const TOAST_TAG: zui.Tag = 700;
const NOTICE_TAG: zui.Tag = 702;
const CONTEXT_TAG: zui.Tag = 704;
const DROPDOWN_TAG: zui.Tag = 706;
const TELEMETRY_TAG: zui.Tag = 708;
const PALETTE_TAG: zui.Tag = 710;
const MODAL_SCRIM_BASE: zui.Tag = 720;
const MODAL_CARD_BASE: zui.Tag = 730;
const AnimLayer = enum(usize) { telemetry, context_menu, notice, dropdown, toast, confirm, shortcuts, about, palette, details };
fn layerStart(st: *AppState, layer: AnimLayer, present: bool, now_ns: u64) u64 {
    const slot = &st.anim_layer_start_ns[@backingInt(layer)];
    if (!present) {
        slot.* = 0;
        return 0;
    }
    if (slot.* == 0) slot.* = @max(now_ns, 1);
    return slot.*;
}
fn exitFade(duration_ms: f32) zui.Motion {
    return .{ .property = .opacity, .to = .{ 0, 0 }, .duration_ms = duration_ms, .curve = SOFT_CURVE };
}
fn overlayEnter(ui: *Ui, st: *AppState, tag: zui.Tag, start_ns: u64, dx: f32, dy: f32, duration_ms: f32) void {
    if (!st.prefs.animations) return;
    ui.scene.animate(tag, .{ .property = .opacity, .from = .{ 0, 0 }, .to = .{ 1, 1 }, .duration_ms = duration_ms, .curve = SOFT_CURVE }, start_ns) catch {};
    ui.scene.animate(tag, .{ .property = .translation, .from = .{ dx, dy }, .to = .{ 0, 0 }, .duration_ms = duration_ms, .curve = ANIM_CURVE }, start_ns) catch {};
}
fn modalBegin(ui: *Ui, st: *AppState, layer: AnimLayer, w: f32, h: f32, now_ns: u64, close_label: []const u8) u64 {
    const start_ns = layerStart(st, layer, true, now_ns);
    const idx: zui.Tag = @intCast(@backingInt(layer));
    if (st.prefs.animations) ui.scene.push(MODAL_SCRIM_BASE + idx, .{ .exit = exitFade(140) });
    ui.rectFill(.{ .x = 0, .y = 0, .w = w, .h = h }, 0, theme.rgba(0x05070c, if (layer == .palette) 0.48 else 0.58));
    ui.registerHit(ID_MODAL_CLOSE, "scrim", close_label, .{ .x = 0, .y = 0, .w = w, .h = h });
    if (st.prefs.animations) {
        ui.scene.pop();
        overlayEnter(ui, st, MODAL_SCRIM_BASE + idx, start_ns, 0, 0, 170);
        ui.scene.push(MODAL_CARD_BASE + idx, .{ .exit = exitFade(150) });
    }
    return start_ns;
}
fn modalEnd(ui: *Ui, st: *AppState, layer: AnimLayer, start_ns: u64) void {
    if (!st.prefs.animations) return;
    const tag = MODAL_CARD_BASE + @as(zui.Tag, @intCast(@backingInt(layer)));
    ui.scene.pop();
    overlayEnter(ui, st, tag, start_ns, 0, 10, 250);
    ui.scene.animate(tag, .{ .property = .scale, .from = .{ 0.985, 0.985 }, .to = .{ 1, 1 }, .duration_ms = 280, .curve = ANIM_CURVE }, start_ns) catch {};
}
fn animateCard(ui: *Ui, st: *AppState, move_tag: zui.Tag, press_tag: zui.Tag, vis_idx: u32, item_idx: usize, hov: bool, previous_hover: ?usize, hover_changed: bool, now_ns: u64) void {
    if (!st.prefs.animations) return;
    if (now_ns -| st.anim_enter_ns < 900 * std.time.ns_per_ms and vis_idx < 24) {
        const delay: f32 = @as(f32, @floatFromInt(@min(vis_idx, 15))) * 18.0;
        ui.scene.animate(move_tag, .{ .property = .translation, .from = .{ 0, 10 }, .to = .{ 0, 0 }, .duration_ms = 340, .delay_ms = delay, .curve = ANIM_CURVE }, st.anim_enter_ns) catch {};
        ui.scene.animate(move_tag, .{ .property = .opacity, .from = .{ 0, 0 }, .to = .{ 1, 1 }, .duration_ms = 280, .delay_ms = delay, .curve = SOFT_CURVE }, st.anim_enter_ns) catch {};
        ui.scene.animate(move_tag, .{ .property = .scale, .from = .{ 0.985, 0.985 }, .to = .{ 1, 1 }, .duration_ms = 340, .delay_ms = delay, .curve = ANIM_CURVE }, st.anim_enter_ns) catch {};
    }
    // Both directions are animated; from=null retains position and velocity.
    if (hover_changed and (hov or previous_hover == item_idx)) {
        ui.scene.animate(move_tag, .{ .property = .translation, .to = .{ 0, if (hov) -3 else 0 }, .duration_ms = 220, .curve = ANIM_CURVE }, now_ns) catch {};
    }
    if (st.press_anim_idx == item_idx and now_ns -| st.press_anim_ns < 450 * std.time.ns_per_ms) {
        ui.scene.animate(press_tag, .{ .property = .tone, .from = .{ 0.94, 0.94 }, .to = .{ 1, 1 }, .duration_ms = 200, .curve = SOFT_CURVE }, st.press_anim_ns) catch {};
        ui.scene.animate(press_tag, .{ .property = .scale, .from = .{ 0.982, 0.982 }, .to = .{ 1, 1 }, .duration_ms = 300, .curve = PRESS_CURVE }, st.press_anim_ns) catch {};
    }
}
pub const ID_PL_ROW_BASE: u32 = 500;
pub const ID_SET_SRC_REFRESH_BASE: u32 = 1300;
pub const ID_SET_SRC_DELETE_BASE: u32 = 1400;
pub const ID_DD_ITEM_BASE: u32 = 1600;
pub const ID_PAL_ITEM_BASE: u32 = 1800;
pub const ID_SCROLLBAR_BASE: u32 = virtual.ID_SCROLLBAR_BASE;
pub const ID_CARD_BASE: u32 = 10000;
pub const ID_CARD_FAV_BASE: u32 = 20000;
pub const ID_PL_ENT_UP_BASE: u32 = 30000;
pub const ID_PL_ENT_DN_BASE: u32 = 40000;
pub const ID_PL_ENT_DEL_BASE: u32 = 50000;
pub fn buildAll(ui: *Ui, st: *AppState, worker: *ipc_worker.IpcWorker, now_ns: u64) void {
    st.ime_rect = null;
    const w = ui.width;
    const h = ui.height;
    const sidebar_w: f32 = std.math.clamp(@round(w * 0.16), 184.0, 220.0);
    const content_x = sidebar_w;
    const content_w = w - sidebar_w;
    const glow1_stops = [_]zui.Stop{
        .{ .color = st.pal.accentBg(if (st.pal.frosted) 0.16 else 0.22), .position = 0.0 },
        .{ .color = .{ 0, 0, 0, 0 }, .position = 1.0 },
    };
    ui.box(.{ .x = content_x, .y = 0, .w = content_w, .h = h }, 0, .{ .gradient = .{ .radial = .{
        .center = .{ content_x + content_w * 0.16, 0.0 },
        .radius = .{ content_w * 0.56, @max(460.0, h * 0.58) },
        .stops = &glow1_stops,
    } } }, null);
    const glow2_stops = [_]zui.Stop{
        .{ .color = st.pal.accent(if (st.pal.frosted) 0.09 else 0.12), .position = 0.0 },
        .{ .color = .{ 0, 0, 0, 0 }, .position = 1.0 },
    };
    ui.box(.{ .x = content_x, .y = 0, .w = content_w, .h = h }, 0, .{ .gradient = .{ .radial = .{
        .center = .{ content_x + content_w * 0.86, h * 0.16 },
        .radius = .{ content_w * 0.48, @max(380.0, h * 0.48) },
        .stops = &glow2_stops,
    } } }, null);
    const previous_page = st.anim_page;
    const page_changed = previous_page != st.page;
    const direction: f32 = if (@backingInt(st.page) >= @backingInt(previous_page)) 1 else -1;
    if (page_changed) {
        st.anim_page = st.page;
        st.anim_enter_ns = now_ns;
    }
    buildSidebar(ui, st, sidebar_w, h, previous_page, page_changed, now_ns);
    buildHeaderbar(ui, st, content_x, content_w, page_changed, direction, now_ns);
    const page_anims = st.prefs.animations;
    const page_tag = PAGE_TAG_BASE + @as(zui.Tag, @intCast(@backingInt(st.page)));
    const shift_tag = PAGE_SHIFT_BASE + @as(zui.Tag, @intCast(@backingInt(st.page)));
    if (page_anims) {
        ui.scene.push(0, .{ .clip = .{ .rect = .{ .x = content_x, .y = 49, .w = content_w, .h = h - 49 } } });
        ui.scene.push(page_tag, .{ .exit = exitFade(150) });
        ui.scene.push(shift_tag, .{});
    }
    switch (st.page) {
        .library => buildLibraryPage(ui, st, worker, content_x, content_w, h, now_ns),
        .playlists => buildPlaylistsPage(ui, st, content_x, content_w, h, now_ns),
        .displays => buildDisplaysPage(ui, st, worker, content_x, content_w, h, now_ns),
        .settings => buildSettingsPage(ui, st, content_x, content_w, h, now_ns),
        .about => buildAboutPage(ui, st, content_x, content_w, h, now_ns),
    }
    if (page_anims) {
        ui.scene.pop();
        ui.scene.pop();
        ui.scene.pop();
        if (page_changed) {
            ui.scene.animate(shift_tag, .{ .property = .translation, .from = .{ direction * 18, 4 }, .to = .{ 0, 0 }, .duration_ms = 340, .curve = ANIM_CURVE }, now_ns) catch {};
            ui.scene.animate(page_tag, .{ .property = .opacity, .from = .{ 0, 0 }, .to = .{ 1, 1 }, .duration_ms = 220, .curve = SOFT_CURVE }, now_ns) catch {};
        }
    }
    // Reset clocks for closed layers as well as open ones, so reopening is a
    // fresh entrance rather than a timestamp left over from the last showing.
    _ = layerStart(st, .telemetry, st.show_telemetry, now_ns);
    _ = layerStart(st, .context_menu, st.ctx_menu_idx != null, now_ns);
    _ = layerStart(st, .notice, st.offline_notice or st.error_notice_len > 0, now_ns);
    _ = layerStart(st, .dropdown, st.open_dropdown != 0, now_ns);
    const toast_present = st.toast_kind != null and core.loop.monoNs() < st.toast_until_ns;
    _ = layerStart(st, .toast, toast_present, now_ns);
    _ = layerStart(st, .confirm, st.confirm_delete_playlist, now_ns);
    _ = layerStart(st, .shortcuts, st.show_shortcuts, now_ns);
    _ = layerStart(st, .about, st.show_about_modal, now_ns);
    _ = layerStart(st, .palette, st.show_palette, now_ns);
    _ = layerStart(st, .details, st.page == .library and st.prefs.show_details, now_ns);
    if (st.show_telemetry) buildTelemetryPopover(ui, st, content_x, now_ns);
    if (st.ctx_menu_idx != null) buildContextMenu(ui, st, w, h, now_ns);
    if (st.offline_notice or st.error_notice_len > 0) buildNoticeBar(ui, st, content_x, content_w, h, now_ns);
    if (st.open_dropdown != 0) buildDropdownPopover(ui, st, w, h, now_ns);
    if (st.toast_kind) |tk| if (toast_present) {
        const msg = if (tk == .custom_error and st.custom_toast_len > 0) st.custom_toast_buf[0..st.custom_toast_len] else tk.text(st.lang);
        buildToast(ui, st, content_x, content_w, h, msg, now_ns);
    };
    if (st.confirm_delete_playlist) buildConfirmDeletePlaylistModal(ui, st, w, h, now_ns);
    if (st.show_shortcuts) buildShortcutsModal(ui, st, w, h, now_ns);
    if (st.show_about_modal) buildAboutModal(ui, st, w, h, now_ns);
    if (st.show_palette) buildCommandPalette(ui, st, w, h, now_ns);
}

fn navY(page: state_mod.Page, h: f32) f32 {
    return switch (page) {
        .library => 54,
        .playlists => 98,
        .displays => 142,
        .settings => h - 96,
        .about => h - 52,
    };
}
fn buildSidebar(ui: *Ui, st: *const AppState, sw: f32, h: f32, previous_page: state_mod.Page, animate_nav: bool, now_ns: u64) void {
    ui.rectFill(.{ .x = 0, .y = 0, .w = sw - 1, .h = 47 }, 0, st.pal.sidebarHeaderBg());
    ui.divider(0, 47, sw - 1, 1, st.pal.seam());
    ui.rectFill(.{ .x = 0, .y = 48, .w = sw - 1, .h = h - 48 }, 0, st.pal.sidebarBg());
    ui.divider(sw - 2, 0, 1, h, theme.rgba(0x080a12, 0.9));
    ui.divider(sw - 1, 0, 1, h, st.pal.seam());
    ui.label(.{ .x = 0, .y = 0, .w = sw - 2, .h = 47 }, st.t("流光", "Liuguang"), 13.5, .bold, .center, theme.Palette.textPrimary());
    const NavItem = struct { page: state_mod.Page, id: u32, icon: icons.Icon, text: []const u8, y: f32 };
    const top_items = [_]NavItem{
        .{ .page = .library, .id = ID_NAV_LIBRARY, .icon = .grid, .text = st.t("媒体库", "Library"), .y = 54 },
        .{ .page = .playlists, .id = ID_NAV_PLAYLISTS, .icon = .list, .text = st.t("播放列表", "Playlists"), .y = 98 },
        .{ .page = .displays, .id = ID_NAV_DISPLAYS, .icon = .display, .text = st.t("显示器", "Displays"), .y = 142 },
    };
    const bot_items = [_]NavItem{
        .{ .page = .settings, .id = ID_NAV_SETTINGS, .icon = .settings, .text = st.t("设置", "Settings"), .y = h - 96 },
        .{ .page = .about, .id = ID_NAV_ABOUT, .icon = .info, .text = st.t("关于", "About"), .y = h - 52 },
    };
    const indicator_rect: zui.Rect = .{ .x = 8, .y = navY(st.page, h), .w = sw - 18, .h = 40 };
    if (st.prefs.animations) ui.scene.push(NAV_INDICATOR_TAG, .{});
    ui.liquidGlass(indicator_rect, 10.0, st.pal.accentBg(if (st.pal.frosted) 0.30 else 0.24), 0.22, 0.15, st.pal.accent(0.42));
    ui.rectFill(.{ .x = 17, .y = indicator_rect.y + 9, .w = 3, .h = 22 }, 1.5, st.pal.accent(0.92));
    if (st.prefs.animations) {
        ui.scene.pop();
        if (animate_nav) {
            const travel = std.math.clamp(navY(previous_page, h) - navY(st.page, h), -88, 88);
            ui.scene.animate(NAV_INDICATOR_TAG, .{ .property = .translation, .from = .{ 0, travel }, .to = .{ 0, 0 }, .duration_ms = 420, .curve = NAV_CURVE }, now_ns) catch {};
        }
    }
    for (top_items) |it| drawNavRow(ui, st, it.id, it.page == st.page, it.icon, it.text, it.y, sw);
    ui.divider(12, h - 107, sw - 26, 1, theme.Palette.divider());
    for (bot_items) |it| drawNavRow(ui, st, it.id, it.page == st.page, it.icon, it.text, it.y, sw);
}

fn drawNavRow(ui: *Ui, st: *const AppState, id: u32, active: bool, ic: icons.Icon, txt: []const u8, y: f32, sw: f32) void {
    _ = st;
    const rect: zui.Rect = .{ .x = 8, .y = y, .w = sw - 18, .h = 40 };
    const hov = ui.isHovered(id);
    if (!active and hov) {
        ui.rectFill(rect, 10.0, theme.rgba(0xffffff, 0.06));
    }
    const fg = if (active) theme.rgba(0xffffff, 1.0) else theme.rgba(0xe2e8f6, 0.84);
    ui.icon(ic, .{ .x = 27, .y = y + 12, .w = 16, .h = 16 }, fg);
    ui.label(.{ .x = 53.5, .y = y, .w = rect.w - 50, .h = 40 }, txt, 13.5, if (active) .bold else .regular, .start, fg);
    ui.registerHit(id, "nav", txt, rect);
}

fn buildHeaderbar(ui: *Ui, st: *const AppState, cx: f32, cw: f32, title_changed: bool, direction: f32, now_ns: u64) void {
    ui.rectFill(.{ .x = cx, .y = 0, .w = cw, .h = 48 }, 0, st.pal.headerBg());
    ui.divider(cx, 48, cw, 1, st.pal.seam());
    ui.registerHit(ID_HDR_DRAG, "drag", "titlebar", .{ .x = cx + 230, .y = 0, .w = cw - 460, .h = 48 });
    const r_ref: zui.Rect = .{ .x = cx + 6, .y = 6, .w = 34, .h = 36 };
    if (ui.isHovered(ID_HDR_REFRESH)) ui.rectFill(r_ref, 7, theme.rgba(0xffffff, 0.08));
    ui.icon(.refresh, .{ .x = cx + 15, .y = 16.5, .w = 16, .h = 15 }, theme.Palette.textPrimary());
    ui.registerHit(ID_HDR_REFRESH, "header_btn", st.t("重新扫描", "Rescan"), r_ref);
    const r_pause: zui.Rect = .{ .x = cx + 46, .y = 6, .w = 34, .h = 36 };
    if (ui.isHovered(ID_HDR_PAUSE)) ui.rectFill(r_pause, 7, theme.rgba(0xffffff, 0.08));
    ui.icon(if (st.paused) .play else .pause, .{ .x = cx + 57, .y = 17, .w = 12, .h = 14 }, theme.Palette.textPrimary());
    ui.registerHit(ID_HDR_PAUSE, "header_btn", if (st.paused) st.t("继续播放", "Resume") else st.t("暂停播放", "Pause"), r_pause);
    const r_next: zui.Rect = .{ .x = cx + 86, .y = 6, .w = 34, .h = 36 };
    if (ui.isHovered(ID_HDR_NEXT)) ui.rectFill(r_next, 7, theme.rgba(0xffffff, 0.08));
    ui.icon(.next, .{ .x = cx + 95, .y = 17, .w = 16, .h = 14 }, theme.Palette.textPrimary());
    ui.registerHit(ID_HDR_NEXT, "header_btn", st.t("下一张", "Next"), r_next);
    const r_fps: zui.Rect = .{ .x = cx + 130, .y = 6, .w = 89, .h = 36 };
    const fps_hov = ui.isHovered(ID_HDR_FPS);
    ui.liquidGlass(
        r_fps,
        7.0,
        theme.rgba(0x1f2229, if (st.pal.frosted) 0.54 else 0.68),
        0.24,
        if (fps_hov) 0.8 else 0.0,
        theme.rgba(0xffffff, if (fps_hov) 0.22 else 0.12),
    );
    var fps_buf: [24]u8 = undefined;
    const fps_txt = if (st.fps > 0.5)
        std.fmt.bufPrint(&fps_buf, "{d:.1} fps", .{st.fps}) catch "— fps"
    else
        "— fps";
    ui.label(r_fps, fps_txt, 11.5, .medium, .center, theme.rgba(0xd6def0, 1.0));
    ui.registerHit(ID_HDR_FPS, "telemetry_pill", st.t("帧率指示", "Frame rate"), r_fps);
    const title_pair: [2][]const u8 = switch (st.page) {
        .library => .{ st.t("媒体库", "Library"), st.t("悬停预览 · 单击应用", "Hover to preview · Click to apply") },
        .playlists => .{ st.t("播放列表", "Playlists"), st.t("把媒体排成序列，按间隔轮换", "Queue media and rotate on an interval") },
        .displays => .{ st.t("显示器", "Displays"), st.t("每个输出的实时状态", "Live status for each output") },
        .settings => .{ st.t("设置", "Settings"), st.t("媒体来源、性能与桌面集成", "Media sources, performance & desktop") },
        .about => .{ st.t("关于", "About"), st.t("关于流光", "About Liuguang") },
    };
    const tw: f32 = if (cw > 820) 340.0 else 280.0;
    const tx = cx + cw * 0.5 - tw * 0.5;
    const title_tag = HEADER_TITLE_BASE + @as(zui.Tag, @intCast(@backingInt(st.page)));
    if (st.prefs.animations) {
        ui.scene.push(0, .{ .clip = .{ .rect = .{ .x = tx - 12, .y = 0, .w = tw + 24, .h = 48 } } });
        ui.scene.push(title_tag, .{ .exit = exitFade(110) });
    }
    ui.label(.{ .x = tx, .y = 4, .w = tw, .h = 22 }, title_pair[0], 14.0, .bold, .center, theme.Palette.textPrimary());
    ui.label(.{ .x = tx, .y = 26, .w = tw, .h = 16 }, title_pair[1], 11.5, .regular, .center, theme.Palette.textMuted());
    if (st.prefs.animations) {
        ui.scene.pop();
        ui.scene.pop();
        if (title_changed) {
            ui.scene.animate(title_tag, .{ .property = .translation, .from = .{ direction * 9, 3 }, .to = .{ 0, 0 }, .duration_ms = 260, .delay_ms = 35, .curve = ANIM_CURVE }, now_ns) catch {};
            ui.scene.animate(title_tag, .{ .property = .opacity, .from = .{ 0, 0 }, .to = .{ 1, 1 }, .duration_ms = 200, .delay_ms = 35, .curve = SOFT_CURVE }, now_ns) catch {};
        }
    }
    const right_edge = cx + cw;
    if (st.page == .library) {
        const is_grid = std.mem.eql(u8, st.prefs.view, "grid");
        const seg_x = right_edge - 227;
        const r_seg: zui.Rect = .{ .x = seg_x, .y = 6, .w = 67, .h = 36 };
        const r_g: zui.Rect = .{ .x = seg_x, .y = 6, .w = 33, .h = 36 };
        const r_l: zui.Rect = .{ .x = seg_x + 34, .y = 6, .w = 33, .h = 36 };
        const r_insp: zui.Rect = .{ .x = right_edge - 154, .y = 6, .w = 34, .h = 36 };
        const grp_hov: f32 = if (ui.isHovered(ID_HDR_GRID) or ui.isHovered(ID_HDR_LIST) or ui.isHovered(ID_HDR_INSPECTOR)) 0.6 else 0.0;
        ui.liquidGlassGroup(
            &.{ .{ .rect = r_seg, .radii = @splat(8.0) }, .{ .rect = r_insp, .radii = @splat(8.0) } },
            theme.rgba(0x212329, 0.68),
            0.26,
            20.0,
            grp_hov,
        );
        ui.rectBorder(r_seg, 8, .{ 0, 0, 0, 0 }, theme.rgba(0xffffff, 0.14), 1.0);
        const seg_hi = theme.rgba(0xffffff, if (ui.liquid_glass) 0.14 else 0.18);
        if (is_grid) ui.rectFill(r_g, 6, seg_hi) else ui.rectFill(r_l, 6, seg_hi);
        ui.divider(seg_x + 33, 7, 1, 34, theme.rgba(0xffffff, 0.12));
        ui.icon(.grid, .{ .x = seg_x + 9.5, .y = 17, .w = 14, .h = 14 }, theme.Palette.textPrimary());
        ui.icon(.list, .{ .x = seg_x + 43.5, .y = 17, .w = 14, .h = 14 }, theme.Palette.textPrimary());
        ui.registerHit(ID_HDR_GRID, "view_btn", st.t("网格视图", "Grid view"), r_g);
        ui.registerHit(ID_HDR_LIST, "view_btn", st.t("列表视图", "List view"), r_l);
        ui.rectBorder(
            r_insp,
            8,
            if (st.prefs.show_details) st.pal.accentBg(0.28) else .{ 0, 0, 0, 0 },
            if (st.prefs.show_details) st.pal.accent(0.48) else theme.rgba(0xffffff, 0.14),
            1.0,
        );
        ui.icon(.sidebar_right, .{ .x = r_insp.x + 9, .y = 16.5, .w = 16, .h = 15 }, theme.Palette.textPrimary());
        ui.registerHit(ID_HDR_INSPECTOR, "toggle_btn", st.t("属性面板", "Inspector"), r_insp);
    }
    const r_min: zui.Rect = .{ .x = right_edge - 109, .y = 12, .w = 24, .h = 24 };
    const r_max: zui.Rect = .{ .x = right_edge - 72, .y = 12, .w = 24, .h = 24 };
    const r_cls: zui.Rect = .{ .x = right_edge - 35, .y = 12, .w = 24, .h = 24 };
    ui.rectFill(r_min, 12, theme.rgba(0x1c1f24, if (ui.isHovered(ID_WIN_MIN)) 1.0 else 0.85));
    ui.rectFill(r_max, 12, theme.rgba(0x22252b, if (ui.isHovered(ID_WIN_MAX)) 1.0 else 0.92));
    ui.rectFill(r_cls, 12, theme.rgba(0x22252b, if (ui.isHovered(ID_WIN_CLOSE)) 1.0 else 0.92));
    ui.icon(.minimize, .{ .x = r_min.x + 6, .y = r_min.y + 6, .w = 12, .h = 12 }, theme.rgba(0xd0d6e4, 0.72));
    ui.icon(.maximize, .{ .x = r_max.x + 6, .y = r_max.y + 6, .w = 12, .h = 12 }, theme.rgba(0xd0d6e4, 0.85));
    ui.icon(.close, .{ .x = r_cls.x + 6, .y = r_cls.y + 6, .w = 12, .h = 12 }, theme.rgba(0xe8edf7, 0.92));
    ui.registerHit(ID_WIN_MIN, "win_btn", st.t("最小化", "Minimize"), r_min);
    ui.registerHit(ID_WIN_MAX, "win_btn", st.t("最大化", "Maximize"), r_max);
    ui.registerHit(ID_WIN_CLOSE, "win_btn", st.t("关闭", "Close"), r_cls);
}

fn buildLibraryPage(ui: *Ui, st: *AppState, worker: *ipc_worker.IpcWorker, cx: f32, cw: f32, h: f32, now_ns: u64) void {
    const det_w: f32 = if (st.prefs.show_details) 332.0 else 0.0;
    const left_w = cw - det_w;
    const is_grid = std.mem.eql(u8, st.prefs.view, "grid");
    if (st.anim_view_grid != is_grid) {
        st.anim_view_grid = is_grid;
        st.anim_enter_ns = now_ns;
    }
    const top_pad: f32 = if (ui.liquid_glass) 70.0 else 0.0;
    const wall: zui.Rect = if (ui.liquid_glass)
        .{ .x = cx, .y = 49, .w = left_w, .h = h - 49 }
    else
        .{ .x = cx, .y = 118, .w = left_w, .h = h - 118 };

    if (ui.liquid_glass) {
        ui.rectFill(wall, 0, st.pal.tileWallBg());
        if (st.filtered.items.len == 0) {
            const has_any = st.media.items.len > 0;
            const ey = wall.y + top_pad + (wall.h - top_pad) * 0.40;
            ui.label(.{ .x = wall.x, .y = ey, .w = wall.w, .h = 28 }, if (has_any) st.t("没有匹配的壁纸", "No matching wallpapers") else st.t("媒体库是空的", "Library is empty"), 18, .bold, .center, theme.Palette.textPrimary());
            ui.label(.{ .x = wall.x, .y = ey + 34, .w = wall.w, .h = 20 }, if (has_any) st.t("尝试调整搜索词或筛选条件。", "Try clearing your search query or filters.") else st.t("把图片或视频放进壁纸目录，然后点“重新扫描”。", "Add images or videos to your wallpaper folder, then click Rescan."), 12.5, .regular, .center, theme.Palette.textMuted());
            const act_lbl = if (has_any) st.t("清空搜索与筛选", "Clear Search & Filters") else st.t("前往设置添加目录", "Add Folder in Settings");
            ui.primaryButton(ID_LIB_EMPTY_ACTION, .{ .x = wall.x + wall.w * 0.5 - 92, .y = ey + 68, .w = 184, .h = 36 }, act_lbl, 8.0);
        } else if (is_grid) {
            buildMondrianGrid(ui, st, worker, wall, top_pad, now_ns);
        } else {
            buildListWall(ui, st, worker, wall, top_pad, now_ns);
        }
        if (st.filtered.items.len > 0 and st.scrollPtr(.lib).currentAt(now_ns) > 2.0) {
            ui.scrollEdgeBlur(.{ .x = wall.x, .y = 49, .w = wall.w, .h = 28.0 }, true, st.pal.windowBg());
        }
        const r_tray: zui.Rect = .{ .x = cx + 16, .y = 57, .w = left_w - 32, .h = 50 };
        ui.scene.item(0, .{ .shadow = .{ .rect = r_tray, .radii = @splat(14), .shadow = .{ .color = theme.rgba(0x000000, 0.36), .offset = .{ 0, 6 }, .blur = 18, .spread = 0 } } });
        ui.liquidGlass(r_tray, 14.0, theme.rgba(0x141724, if (st.pal.frosted) 0.42 else 0.52), 0.30, 0.0, theme.rgba(0xffffff, 0.15));
        ui.registerHit(ID_LIB_TRAY, "toolbar_capsule", "", r_tray);
    } else {
        ui.rectFill(.{ .x = cx, .y = 49, .w = left_w, .h = 68 }, 0, st.pal.subToolbarBg());
        ui.divider(cx, 117, left_w, 1, theme.rgba(0x353839, 0.95));
        ui.rectFill(.{ .x = cx + 16, .y = 59, .w = left_w - 32, .h = 48 }, 6, st.pal.subToolbarTray());
    }

    const sort_lbl = core.locale.sortLabel(st.lang, st.prefs.sort);
    const flt_lbl = core.locale.filterLabel(st.lang, st.prefs.filter);
    const r_sort: zui.Rect = .{ .x = cx + 22, .y = 65, .w = 104, .h = 36 };
    const sort_open = st.open_dropdown == ID_LIB_SORT;
    ui.rectBorder(r_sort, 8, theme.rgba(0x161925, if (ui.liquid_glass) 0.46 else 0.92), if (sort_open) st.pal.accent(0.85) else theme.rgba(0xffffff, 0.12), 1.0);
    ui.icon(.sort, .{ .x = r_sort.x + 10, .y = r_sort.y + 11, .w = 14, .h = 14 }, theme.Palette.textPrimary());
    ui.label(.{ .x = r_sort.x + 28, .y = r_sort.y, .w = 72, .h = 36 }, sort_lbl, 12.0, .medium, .start, theme.Palette.textPrimary());
    ui.registerHit(ID_LIB_SORT, "toolbar_pill", sort_lbl, r_sort);
    if (sort_open) syncDropdownAnchor(ui, st, r_sort);
    const r_flt: zui.Rect = .{ .x = cx + 134, .y = 65, .w = 100, .h = 36 };
    const flt_open = st.open_dropdown == ID_LIB_FILTER;
    ui.rectBorder(r_flt, 8, theme.rgba(0x151925, if (ui.liquid_glass) 0.46 else 0.92), if (flt_open) st.pal.accent(0.85) else theme.rgba(0xffffff, 0.12), 1.0);
    ui.icon(.filter, .{ .x = r_flt.x + 10, .y = r_flt.y + 11, .w = 14, .h = 14 }, theme.Palette.textPrimary());
    ui.label(.{ .x = r_flt.x + 28, .y = r_flt.y, .w = 68, .h = 36 }, flt_lbl, 12.0, .medium, .start, theme.Palette.textPrimary());
    ui.registerHit(ID_LIB_FILTER, "toolbar_pill", flt_lbl, r_flt);
    if (flt_open) syncDropdownAnchor(ui, st, r_flt);
    if (is_grid) {
        ui.icon(.zoom_in, .{ .x = cx + 244, .y = 75, .w = 16, .h = 16 }, theme.Palette.textMuted());
        const t = (@as(f32, @floatFromInt(st.prefs.card_size)) - 160.0) / 200.0;
        st.zoom_slider_x = cx + 272;
        st.zoom_slider_w = 100;
        ui.slider(ID_LIB_ZOOM, .{ .x = cx + 272, .y = 73, .w = 100, .h = 20 }, t, st.t("卡片缩放", "Card zoom"));
    }
    const sx = cx + 388;
    const sw = @min(278.0, @max(140.0, left_w - 460.0));
    const r_search: zui.Rect = .{ .x = sx, .y = 65, .w = sw, .h = 36 };
    ui.rectBorder(r_search, 8, theme.rgba(0x141720, if (ui.liquid_glass) 0.50 else 0.94), if (st.focused == .search) st.pal.accent(0.75) else theme.rgba(0xffffff, 0.12), 1.0);
    ui.icon(.search, .{ .x = sx + 12, .y = 76, .w = 14, .h = 14 }, theme.Palette.textMuted());
    if (st.focused == .search) st.ime_rect = .{ .x = r_search.x, .y = r_search.y + ui.offset_y, .w = r_search.w, .h = r_search.h };
    var sq_buf: [256]u8 = undefined;
    const q = st.formatInputWithPreedit(.search, st.search_buf[0..st.search_len], &sq_buf);
    if (q.len > 0) {
        ui.label(.{ .x = sx + 34, .y = 65, .w = sw - 42, .h = 36 }, q, 12.5, .regular, .start, theme.Palette.textPrimary());
    } else {
        ui.label(.{ .x = sx + 34, .y = 65, .w = sw - 42, .h = 36 }, st.t("搜索媒体…（Ctrl+F）", "Search media… (Ctrl+F)"), 12.5, .regular, .start, theme.Palette.textDim());
    }
    ui.registerHit(ID_LIB_SEARCH, "search_entry", st.t("搜索媒体", "Search media"), r_search);
    var cnt_buf: [32]u8 = undefined;
    const cnt_txt = if (st.lang == .zh)
        (if (st.filtered.items.len == st.media.items.len)
            std.fmt.bufPrint(&cnt_buf, "{d} 项", .{st.media.items.len}) catch "0 项"
        else
            std.fmt.bufPrint(&cnt_buf, "{d} / {d} 项", .{ st.filtered.items.len, st.media.items.len }) catch "0 项")
    else
        (if (st.filtered.items.len == st.media.items.len)
            std.fmt.bufPrint(&cnt_buf, "{d} items", .{st.media.items.len}) catch "0 items"
        else
            std.fmt.bufPrint(&cnt_buf, "{d} / {d}", .{ st.filtered.items.len, st.media.items.len }) catch "0");
    ui.label(.{ .x = cx + left_w - 110, .y = 65, .w = 88, .h = 36 }, cnt_txt, 11.5, .regular, .end, theme.Palette.textMuted());

    if (!ui.liquid_glass) {
        ui.rectFill(wall, 0, st.pal.tileWallBg());
        if (st.filtered.items.len == 0) {
            const has_any = st.media.items.len > 0;
            ui.label(.{ .x = wall.x, .y = wall.y + wall.h * 0.40, .w = wall.w, .h = 28 }, if (has_any) st.t("没有匹配的壁纸", "No matching wallpapers") else st.t("媒体库是空的", "Library is empty"), 18, .bold, .center, theme.Palette.textPrimary());
            ui.label(.{ .x = wall.x, .y = wall.y + wall.h * 0.40 + 34, .w = wall.w, .h = 20 }, if (has_any) st.t("尝试调整搜索词或筛选条件。", "Try clearing your search query or filters.") else st.t("把图片或视频放进壁纸目录，然后点“重新扫描”。", "Add images or videos to your wallpaper folder, then click Rescan."), 12.5, .regular, .center, theme.Palette.textMuted());
            const act_lbl = if (has_any) st.t("清空搜索与筛选", "Clear Search & Filters") else st.t("前往设置添加目录", "Add Folder in Settings");
            ui.primaryButton(ID_LIB_EMPTY_ACTION, .{ .x = wall.x + wall.w * 0.5 - 92, .y = wall.y + wall.h * 0.40 + 68, .w = 184, .h = 36 }, act_lbl, 8.0);
        } else if (is_grid) {
            buildMondrianGrid(ui, st, worker, wall, 0.0, now_ns);
        } else {
            buildListWall(ui, st, worker, wall, 0.0, now_ns);
        }
    }
    const details_start = layerStart(st, .details, st.prefs.show_details, now_ns);
    if (st.prefs.show_details) {
        if (st.prefs.animations) ui.scene.push(DETAILS_TAG, .{ .exit = exitFade(160) });
        buildDetailsPane(ui, st, worker, cx + left_w, det_w, h, now_ns);
        if (st.prefs.animations) ui.scene.pop();
        overlayEnter(ui, st, DETAILS_TAG, details_start, 18, 0, 280);
    }
}

fn formatThumbKey(media_id: []const u8, at_ms: u64, buf: *[512]u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s}@{d}", .{ media_id, at_ms }) catch "";
}

fn ensureThumbRequested(st: *AppState, worker: *ipc_worker.IpcWorker, tkey: []const u8, media_id: []const u8, at_ms: u64, mw: u32, mh: u32, urgent: bool, now_ns: u64) void {
    if (tkey.len == 0) return;
    if (st.markThumbRequested(tkey, now_ns)) {
        worker.enqueueArgs(.thumb, media_id, null, .{ .max_w = mw, .max_h = mh, .at_ms = at_ms, .urgent = urgent });
    }
}

fn buildMondrianGrid(ui: *Ui, st: *AppState, worker: *ipc_worker.IpcWorker, wall: zui.Rect, top_pad: f32, now_ns: u64) void {
    const avail_w: i32 = @intFromFloat(@max(64.0, wall.w - 15.0));
    const lay = st.ensureEditorialLayout(avail_w) orelse return;
    const sc = st.scrollPtr(.lib);
    const spec = sc.prepareBuild(wall, top_pad + lay.total_height + 12.0, now_ns);
    const cur_scroll = sc.currentAt(now_ns);
    const pref_lo = @max(0.0, cur_scroll - 220.0);
    const pref_hi = cur_scroll + wall.h + 220.0;
    ui.pushScroll(.lib, wall, 0, spec);
    const previous_hover = st.hover_anim_idx;
    const hover_changed = previous_hover != st.hover_card_idx;
    if (hover_changed) {
        st.hover_anim_ns = now_ns;
        st.hover_anim_idx = st.hover_card_idx;
    }
    const active_path = st.currentMediaPath();
    const sel = st.selectedItem();
    const lay_from = @max(0.0, spec.vis_from - top_pad - 4.0);
    const lay_to = @max(0.0, spec.vis_to - top_pad);
    const range = lay.visibleRange(lay_from, lay_to);
    const visible_tiles = lay.tiles.items[range[0]..range[1]];
    var vis_idx: u32 = 0;
    for (visible_tiles) |t| {
        if (top_pad + 4.0 + t.y + t.height < spec.vis_from - 4.0) continue;
        const ty = wall.y + top_pad + 4.0 + t.y;
        const item_idx = st.filtered.items[t.index];
        const item = &st.media.items[item_idx];
        const rect: zui.Rect = .{ .x = wall.x + 4.0 + t.x, .y = ty, .w = t.width, .h = t.height };
        const want_at: u64 = if (item.isVideo() and st.hover_card_idx != null and st.hover_card_idx.? == item_idx and st.hover_preview_at_ms > 0) st.hover_preview_at_ms else 0;
        var key_buf: [512]u8 = undefined;
        const tkey = formatThumbKey(item.id, want_at, &key_buf);
        var fb_buf: [512]u8 = undefined;
        const fb_key = formatThumbKey(item.id, 0, &fb_buf);
        const card_tag = CARD_TAG_BASE + @as(zui.Tag, @intCast(@as(u32, @backingInt(st.page)) * 64 + @min(vis_idx, 47)));
        const press_tag = CARD_PRESS_BASE + @as(zui.Tag, @intCast(@as(u32, @backingInt(st.page)) * 64 + @min(vis_idx, 47)));
        const anims = st.prefs.animations;
        if (anims) {
            ui.scene.push(card_tag, .{});
            ui.scene.push(press_tag, .{});
        }
        ui.rectFill(rect, 3.0, theme.rgba(0x10131d, 1.0));
        const has_main = tkey.len > 0 and ui.picture(tkey, rect, .cover, 3.0);
        if (!has_main and want_at > 0 and fb_key.len > 0) {
            _ = ui.picture(fb_key, rect, .cover, 3.0);
        }
        const in_use = active_path != null and std.mem.eql(u8, active_path.?, item.path);
        const is_sel = sel != null and std.mem.eql(u8, sel.?.id, item.id);
        const card_id = ID_CARD_BASE + @as(u32, @intCast(item_idx));
        const fav_id = ID_CARD_FAV_BASE + @as(u32, @intCast(item_idx));
        const hov = ui.isHovered(card_id) or ui.isHovered(fav_id);
        const veil_a: f32 = if (in_use or hov) 0.04 else 0.20;
        const edge_col = if (in_use)
            theme.rgba(0x72e6aa, 0.92)
        else if (is_sel or hov)
            st.pal.accent(0.95)
        else
            theme.rgba(0xffffff, 0.07);
        ui.rectBorder(rect, 3.0, theme.rgba(0x07090f, veil_a), edge_col, if (in_use or is_sel or hov) 2.0 else 1.0);
        const scrim_h = @min(56.0, rect.h * 0.42);
        const scrim_stops = [_]zui.Stop{
            .{ .color = .{ 0, 0, 0, 0 }, .position = 0.0 },
            .{ .color = theme.rgba(0x05070b, 0.84), .position = 1.0 },
        };
        ui.box(.{ .x = rect.x, .y = rect.y + rect.h - scrim_h, .w = rect.w, .h = scrim_h }, 3.0, .{
            .gradient = .{ .linear = .{ .angle_degrees = 180, .stops = &scrim_stops } },
        }, null);
        var ibuf: [8]u8 = undefined;
        const idx_txt = std.fmt.bufPrint(&ibuf, "{d:0>2}", .{t.index + 1}) catch "01";
        ui.rectFill(.{ .x = rect.x + 8, .y = rect.y + 8, .w = 25, .h = 19 }, 5, theme.rgba(0x090c12, 0.72));
        ui.label(.{ .x = rect.x + 8, .y = rect.y + 8, .w = 25, .h = 19 }, idx_txt, 10.0, .bold, .center, theme.rgba(0xf3f6fc, 0.95));
        const fav = st.isFavorite(item.id);
        var rx = rect.x + rect.w - 8;
        if (in_use) {
            rx -= 66;
            ui.rectFill(.{ .x = rx, .y = rect.y + 8, .w = 66, .h = 20 }, 10, theme.rgba(0x090c12, 0.74));
            ui.rectBorder(.{ .x = rx, .y = rect.y + 8, .w = 66, .h = 20 }, 10, theme.rgba(0x1cb272, 0.28), theme.rgba(0x72e6aa, 0.55), 1.0);
            ui.label(.{ .x = rx, .y = rect.y + 8, .w = 66, .h = 20 }, st.t("● 正在使用", "● Active"), 10.0, .bold, .center, theme.rgba(0x82f0b8, 1.0));
            rx -= 6;
        }
        if (std.mem.eql(u8, item.compat, "needs_conversion")) {
            const cw_p: f32 = if (st.lang == .zh) 48 else 56;
            rx -= cw_p;
            ui.rectFill(.{ .x = rx, .y = rect.y + 8, .w = cw_p, .h = 20 }, 6, theme.rgba(0x090c12, 0.78));
            ui.rectBorder(.{ .x = rx, .y = rect.y + 8, .w = cw_p, .h = 20 }, 6, theme.rgba(0xe8a838, 0.28), theme.rgba(0xf5c469, 0.60), 1.0);
            ui.label(.{ .x = rx, .y = rect.y + 8, .w = cw_p, .h = 20 }, st.t("需转码", "Convert"), 9.5, .bold, .center, theme.rgba(0xffd580, 1.0));
            rx -= 6;
        } else if (std.mem.eql(u8, item.compat, "unsupported")) {
            const cw_p: f32 = if (st.lang == .zh) 48 else 72;
            rx -= cw_p;
            ui.rectFill(.{ .x = rx, .y = rect.y + 8, .w = cw_p, .h = 20 }, 6, theme.rgba(0x090c12, 0.78));
            ui.rectBorder(.{ .x = rx, .y = rect.y + 8, .w = cw_p, .h = 20 }, 6, theme.rgba(0xe05561, 0.30), theme.rgba(0xff7a86, 0.65), 1.0);
            ui.label(.{ .x = rx, .y = rect.y + 8, .w = cw_p, .h = 20 }, st.t("不支持", "Unsupported"), 9.5, .bold, .center, theme.rgba(0xffadb5, 1.0));
            rx -= 6;
        }
        if (item.isVideo()) {
            var vbuf: [16]u8 = undefined;
            const vfb = st.t("▶ 视频", "▶ Vid");
            const vtxt = if (item.fps_millihz >= 1000)
                std.fmt.bufPrint(&vbuf, "▶ {d}", .{item.fps_millihz / 1000}) catch vfb
            else
                vfb;
            const vw: f32 = 44;
            rx -= vw;
            ui.rectFill(.{ .x = rx, .y = rect.y + 8, .w = vw, .h = 20 }, 6, theme.rgba(0x090c12, 0.78));
            ui.label(.{ .x = rx, .y = rect.y + 8, .w = vw, .h = 20 }, vtxt, 10.0, .bold, .center, theme.rgba(0xf3f6fc, 0.95));
        }
        const stem = std.fs.path.stem(item.name);
        ui.label(.{ .x = rect.x + 10, .y = rect.y + rect.h - 36, .w = rect.w - 20, .h = 16 }, stem, 12.5, .bold, .start, theme.rgba(0xf4f7ff, 0.96));
        var mbuf: [64]u8 = undefined;
        const mtxt = formatCardMeta(&mbuf, item);
        ui.label(.{ .x = rect.x + 10, .y = rect.y + rect.h - 19, .w = rect.w - 20, .h = 14 }, mtxt, 10.5, .regular, .start, theme.rgba(0xc8d2e8, 0.80));
        // Register card_id BEFORE fav_id: hitTest scans hits in reverse so fav_id stays clickable on top!
        ui.registerHit(card_id, "media_card", item.name, rect);
        if (fav or hov) {
            const fr: zui.Rect = .{ .x = rect.x + 37, .y = rect.y + 7, .w = 22, .h = 22 };
            ui.rectFill(fr, 11, theme.rgba(0x090c12, 0.72));
            ui.label(fr, if (fav) "★" else "☆", 11.5, .bold, .center, if (fav) theme.rgba(0xffd166, 1.0) else theme.rgba(0xe0e6f5, 0.85));
            ui.registerHit(fav_id, "fav_star", st.t("收藏", "Favorite"), fr);
        }
        if (anims) {
            ui.scene.pop();
            ui.scene.pop();
        }
        animateCard(ui, st, card_tag, press_tag, vis_idx, item_idx, hov, previous_hover, hover_changed, now_ns);
        vis_idx += 1;
    }
    // Enqueue in reverse order (overscan first, on-screen visible second) so LIFO thumb_q pops top-left cards first.
    for ([_]bool{ true, false }) |overscan_pass| {
        var ri = visible_tiles.len;
        while (ri > 0) {
            ri -= 1;
            const t = visible_tiles[ri];
            const tile_top = top_pad + 4.0 + t.y;
            if (tile_top + t.height < spec.vis_from - 4.0) continue;
            const is_vis = tile_top + t.height >= cur_scroll and tile_top <= cur_scroll + wall.h;
            const in_pref = tile_top + t.height >= pref_lo and tile_top <= pref_hi;
            if (overscan_pass and (is_vis or !in_pref)) continue;
            if (!overscan_pass and !is_vis) continue;
            const item_idx = st.filtered.items[t.index];
            const item = &st.media.items[item_idx];
            const want_at: u64 = if (item.isVideo() and st.hover_card_idx != null and st.hover_card_idx.? == item_idx and st.hover_preview_at_ms > 0) st.hover_preview_at_ms else 0;
            var key_buf: [512]u8 = undefined;
            const tkey = formatThumbKey(item.id, want_at, &key_buf);
            if (tkey.len > 0 and !ui.hasPicture(tkey)) {
                const mw: u32 = if (t.width > 500) 512 else 480;
                ensureThumbRequested(st, worker, tkey, item.id, want_at, mw, 320, want_at > 0, now_ns);
            }
        }
    }
    ui.popScroll(spec.base);
    ui.drawScrollbar(.lib, sc, st.scrollbar_drag_slot == .lib);
}

fn buildListWall(ui: *Ui, st: *AppState, worker: *ipc_worker.IpcWorker, wall: zui.Rect, top_pad: f32, now_ns: u64) void {
    const row_h: f32 = 78.0;
    const total_h: f32 = top_pad + @as(f32, @floatFromInt(st.filtered.items.len)) * row_h + 12.0;
    const sc = st.scrollPtr(.lib);
    const spec = sc.prepareBuild(wall, total_h, now_ns);
    const cur_scroll = sc.currentAt(now_ns);
    const pref_lo = @max(0.0, cur_scroll - 220.0);
    const pref_hi = cur_scroll + wall.h + 220.0;
    ui.pushScroll(.lib, wall, 0, spec);
    const active_path = st.currentMediaPath();
    const range = virtual.uniformRange(
        st.filtered.items.len,
        row_h,
        1,
        @max(0.0, spec.vis_from - top_pad - 6.0),
        @max(0.0, spec.vis_to - top_pad - 6.0),
    );
    const vis_items = st.filtered.items[range.first..range.end];
    const previous_hover = st.hover_anim_idx;
    const hover_changed = previous_hover != st.hover_card_idx;
    if (hover_changed) {
        st.hover_anim_ns = now_ns;
        st.hover_anim_idx = st.hover_card_idx;
    }
    for (vis_items, range.first..) |midx, i| {
        const item = &st.media.items[midx];
        const row_y = top_pad + 6.0 + @as(f32, @floatFromInt(i)) * row_h;
        const ry = wall.y + row_y;
        const rect: zui.Rect = .{ .x = wall.x + 12, .y = ry, .w = wall.w - 24, .h = row_h - 6 };
        const cid = ID_CARD_BASE + @as(u32, @intCast(midx));
        const fav_id = ID_CARD_FAV_BASE + @as(u32, @intCast(midx));
        const in_use = active_path != null and std.mem.eql(u8, active_path.?, item.path);
        const fav = st.isFavorite(item.id);
        const hov = ui.isHovered(cid) or ui.isHovered(fav_id);
        const vis_idx: u32 = @intCast(i - range.first);
        const card_tag = CARD_TAG_BASE + @as(zui.Tag, @intCast(@as(u32, @backingInt(st.page)) * 64 + @min(vis_idx, 47)));
        const press_tag = CARD_PRESS_BASE + @as(zui.Tag, @intCast(@as(u32, @backingInt(st.page)) * 64 + @min(vis_idx, 47)));
        if (st.prefs.animations) {
            ui.scene.push(card_tag, .{});
            ui.scene.push(press_tag, .{});
        }
        ui.rectBorder(rect, 10, theme.rgba(0x121520, if (hov) 0.96 else 0.85), if (in_use) theme.rgba(0x72e6aa, 0.7) else theme.rgba(0xffffff, 0.08), 1.0);
        var kb: [512]u8 = undefined;
        const tk = formatThumbKey(item.id, 0, &kb);
        const tr: zui.Rect = .{ .x = rect.x + 8, .y = rect.y + 4, .w = 104, .h = 64 };
        ui.rectFill(tr, 6, theme.rgba(0x0a0d14, 1.0));
        if (tk.len > 0) _ = ui.picture(tk, tr, .cover, 6);
        var rx = rect.x + rect.w - 12;
        const fr: zui.Rect = .{ .x = rx - 26, .y = rect.y + 23, .w = 26, .h = 26 };
        rx -= 34;
        if (in_use) {
            rx -= 66;
            ui.rectBorder(.{ .x = rx, .y = rect.y + 26, .w = 66, .h = 20 }, 10, theme.rgba(0x1cb272, 0.25), theme.rgba(0x72e6aa, 0.55), 1.0);
            ui.label(.{ .x = rx, .y = rect.y + 26, .w = 66, .h = 20 }, st.t("● 正在使用", "● Active"), 10.0, .bold, .center, theme.rgba(0x82f0b8, 1.0));
            rx -= 6;
        }
        if (std.mem.eql(u8, item.compat, "needs_conversion")) {
            const cw_p: f32 = if (st.lang == .zh) 50 else 58;
            rx -= cw_p;
            ui.rectBorder(.{ .x = rx, .y = rect.y + 26, .w = cw_p, .h = 20 }, 6, theme.rgba(0xe8a838, 0.25), theme.rgba(0xf5c469, 0.55), 1.0);
            ui.label(.{ .x = rx, .y = rect.y + 26, .w = cw_p, .h = 20 }, st.t("需转码", "Convert"), 9.5, .bold, .center, theme.rgba(0xffd580, 1.0));
            rx -= 6;
        } else if (std.mem.eql(u8, item.compat, "unsupported")) {
            const cw_p: f32 = if (st.lang == .zh) 50 else 72;
            rx -= cw_p;
            ui.rectBorder(.{ .x = rx, .y = rect.y + 26, .w = cw_p, .h = 20 }, 6, theme.rgba(0xe05561, 0.28), theme.rgba(0xff7a86, 0.65), 1.0);
            ui.label(.{ .x = rx, .y = rect.y + 26, .w = cw_p, .h = 20 }, st.t("不支持", "Unsupported"), 9.5, .bold, .center, theme.rgba(0xffadb5, 1.0));
            rx -= 6;
        }
        if (item.isVideo()) {
            const vw: f32 = 46;
            rx -= vw;
            ui.rectFill(.{ .x = rx, .y = rect.y + 26, .w = vw, .h = 20 }, 6, theme.rgba(0x202534, 0.90));
            ui.label(.{ .x = rx, .y = rect.y + 26, .w = vw, .h = 20 }, st.t("▶ 视频", "▶ Vid"), 10.0, .bold, .center, theme.rgba(0xf3f6fc, 0.95));
            rx -= 6;
        }
        const txt_w = @max(60.0, rx - (rect.x + 124));
        ui.label(.{ .x = rect.x + 124, .y = rect.y + 12, .w = txt_w, .h = 22 }, item.name, 13.5, .bold, .start, theme.Palette.textPrimary());
        var mb: [64]u8 = undefined;
        ui.label(.{ .x = rect.x + 124, .y = rect.y + 38, .w = txt_w, .h = 18 }, formatCardMeta(&mb, item), 11.5, .regular, .start, theme.Palette.textMuted());
        ui.registerHit(cid, "media_row", item.name, rect);
        ui.rectFill(fr, 13, theme.rgba(0x1c202e, if (ui.isHovered(fav_id)) 0.95 else 0.72));
        ui.label(fr, if (fav) "★" else "☆", 12.0, .bold, .center, if (fav) theme.rgba(0xffd166, 1.0) else theme.rgba(0xc8d2e8, 0.85));
        ui.registerHit(fav_id, "fav_star", st.t("收藏", "Favorite"), fr);
        if (st.prefs.animations) {
            ui.scene.pop();
            ui.scene.pop();
        }
        animateCard(ui, st, card_tag, press_tag, vis_idx, midx, hov, previous_hover, hover_changed, now_ns);
    }
    for ([_]bool{ true, false }) |overscan_pass| {
        var ri = vis_items.len;
        while (ri > 0) {
            ri -= 1;
            const midx = vis_items[ri];
            const row_y = top_pad + 6.0 + @as(f32, @floatFromInt(range.first + ri)) * row_h;
            const is_vis = row_y + row_h >= cur_scroll and row_y <= cur_scroll + wall.h;
            const in_pref = row_y + row_h >= pref_lo and row_y <= pref_hi;
            if (overscan_pass and (is_vis or !in_pref)) continue;
            if (!overscan_pass and !is_vis) continue;
            const item = &st.media.items[midx];
            var kb: [512]u8 = undefined;
            const tk = formatThumbKey(item.id, 0, &kb);
            if (tk.len > 0 and !ui.hasPicture(tk)) {
                ensureThumbRequested(st, worker, tk, item.id, 0, 240, 150, false, now_ns);
            }
        }
    }
    ui.popScroll(spec.base);
    ui.drawScrollbar(.lib, sc, st.scrollbar_drag_slot == .lib);
}

fn buildDetailsPane(ui: *Ui, st: *AppState, worker: *ipc_worker.IpcWorker, dx: f32, dw: f32, h: f32, now_ns: u64) void {
    ui.divider(dx, 49, 1, h - 49, theme.rgba(0x23262e, 1.0));
    const dvp: zui.Rect = .{ .x = dx + 1, .y = 49, .w = dw - 1, .h = h - 49 };
    ui.rectFill(dvp, 0, st.pal.detailsBg());
    const px = dx + 15;
    const pw = dw - 29;
    const item = st.selectedItem() orelse {
        ui.label(.{ .x = px, .y = 260, .w = pw, .h = 26 }, st.t("未选择媒体", "No media selected"), 16, .bold, .center, theme.Palette.textPrimary());
        ui.label(.{ .x = px, .y = 290, .w = pw, .h = 20 }, st.t("从库里点一张图片或视频，这里会显示它的属性。", "Click an image or video to view its details."), 12, .regular, .center, theme.Palette.textMuted());
        return;
    };
    const is_unsupported = std.mem.eql(u8, item.compat, "unsupported");
    const needs_conv = std.mem.eql(u8, item.compat, "needs_conversion");
    const active_prep_this = st.prepare_active and (st.prepare_path_len == 0 or std.mem.eql(u8, st.preparePath(), item.path));
    const show_compat_card = needs_conv or is_unsupported or active_prep_this;
    const extra_compat_h: f32 = if (show_compat_card) 92.0 else 0.0;
    const det_total_h: f32 = (if (st.details_expanded) @as(f32, 1330.0) else @as(f32, 1060.0)) + extra_compat_h;
    const sc = st.scrollPtr(.details);
    const spec = sc.prepareBuild(dvp, det_total_h, now_ns);
    ui.pushScroll(.details, dvp, 0, spec);
    const hero: zui.Rect = .{ .x = px, .y = 63, .w = pw, .h = 205 };
    if (ui.isVisibleY(hero.y, hero.h)) {
        ui.scene.item(0, .{ .shadow = .{
            .rect = hero,
            .radii = @splat(9),
            .shadow = .{ .color = theme.rgba(0x000000, 0.42), .offset = .{ 0, 8 }, .blur = 18, .spread = 0 },
        } });
        ui.rectBorder(hero, 9, theme.rgba(0x07090e, 0.90), theme.rgba(0xffffff, 0.11), 1.0);
        var kb: [512]u8 = undefined;
        const tk = formatThumbKey(item.id, 0, &kb);
        if (tk.len > 0 and !ui.picture(tk, hero, .cover, 9) and !ui.hasPicture(tk)) {
            ensureThumbRequested(st, worker, tk, item.id, 0, 512, 320, true, now_ns);
        }
    }
    ui.label(.{ .x = px, .y = 278, .w = pw, .h = 26 }, item.name, 18.0, .bold, .start, theme.Palette.textPrimary());
    // Status & compatibility pills outside details_expanded
    var pill_x = px;
    const pill_y: f32 = 307;
    const is_active = if (st.currentMediaPath()) |cp| std.mem.eql(u8, cp, item.path) else false;
    if (is_active) {
        const w_act: f32 = 72;
        ui.rectBorder(.{ .x = pill_x, .y = pill_y, .w = w_act, .h = 20 }, 10, theme.rgba(0x1cb272, 0.25), theme.rgba(0x72e6aa, 0.55), 1.0);
        ui.label(.{ .x = pill_x, .y = pill_y, .w = w_act, .h = 20 }, st.t("● 正在使用", "● Active"), 10.0, .bold, .center, theme.rgba(0x82f0b8, 1.0));
        pill_x += w_act + 6;
    }
    const kind_w: f32 = 52;
    ui.rectBorder(.{ .x = pill_x, .y = pill_y, .w = kind_w, .h = 20 }, 10, theme.rgba(0x1f2433, 0.85), theme.rgba(0xffffff, 0.12), 1.0);
    ui.label(.{ .x = pill_x, .y = pill_y, .w = kind_w, .h = 20 }, if (item.isVideo()) st.t("视频", "Video") else st.t("图片", "Image"), 10.0, .medium, .center, theme.Palette.textPrimary());
    pill_x += kind_w + 6;
    if (is_unsupported) {
        const cw_p: f32 = 74;
        ui.rectBorder(.{ .x = pill_x, .y = pill_y, .w = cw_p, .h = 20 }, 10, theme.rgba(0xe05561, 0.26), theme.rgba(0xff7a86, 0.60), 1.0);
        ui.label(.{ .x = pill_x, .y = pill_y, .w = cw_p, .h = 20 }, st.t("不支持", "Unsupported"), 10.0, .bold, .center, theme.rgba(0xffadb5, 1.0));
    } else if (needs_conv) {
        const cw_p: f32 = 84;
        ui.rectBorder(.{ .x = pill_x, .y = pill_y, .w = cw_p, .h = 20 }, 10, theme.rgba(0xe8a838, 0.24), theme.rgba(0xf5c469, 0.55), 1.0);
        ui.label(.{ .x = pill_x, .y = pill_y, .w = cw_p, .h = 20 }, st.t("需后台转码", "Needs Convert"), 10.0, .bold, .center, theme.rgba(0xffd580, 1.0));
    } else {
        const cw_p: f32 = 66;
        ui.rectBorder(.{ .x = pill_x, .y = pill_y, .w = cw_p, .h = 20 }, 10, theme.rgba(0x1cb272, 0.18), theme.rgba(0x72e6aa, 0.42), 1.0);
        ui.label(.{ .x = pill_x, .y = pill_y, .w = cw_p, .h = 20 }, st.t("可直接播", "Playable"), 10.0, .medium, .center, theme.rgba(0x82f0b8, 1.0));
    }
    var y: f32 = 336;
    if (is_unsupported) {
        ui.button(ID_DET_APPLY, .{ .x = px, .y = y, .w = pw, .h = 40 }, st.t("格式不受支持", "Unsupported Media"), 10.0, true);
    } else {
        ui.primaryButton(ID_DET_APPLY, .{ .x = px, .y = y, .w = pw, .h = 40 }, st.t("应用壁纸", "Apply Wallpaper"), 10.0);
    }
    y += 48;
    const fav_txt = if (st.isFavorite(item.id)) st.t("取消收藏", "Unfavorite") else st.t("收藏", "Favorite");
    ui.button(ID_DET_FAV, .{ .x = px, .y = y, .w = 148, .h = 39 }, fav_txt, 9.0, false);
    ui.button(ID_DET_OPEN_DIR, .{ .x = px + 156, .y = y, .w = 147, .h = 39 }, st.t("打开目录", "Open Folder"), 9.0, false);
    y += 47;
    if (show_compat_card) {
        ui.rectBorder(.{ .x = px, .y = y, .w = pw, .h = 84 }, 9, theme.rgba(0x171b27, 0.92), if (is_unsupported) theme.rgba(0xe05561, 0.45) else theme.rgba(0xe8a838, 0.42), 1.0);
        if (is_unsupported) {
            ui.label(.{ .x = px + 12, .y = y + 10, .w = pw - 24, .h = 20 }, st.t("不兼容媒体", "Incompatible Media"), 12.5, .bold, .start, theme.rgba(0xff9aa5, 1.0));
            drawWrappedLines(ui, .{ .x = px + 12, .y = y + 34, .w = pw - 24, .h = 38 }, st.t("无法解析视频轨道或编码不受支持。", "Unable to decode video stream or unsupported codec."), 11.0, 15.0, 2, theme.Palette.textMuted());
        } else {
            var ptxt: [40]u8 = undefined;
            const title_p = if (active_prep_this) (if (st.lang == .zh)
                std.fmt.bufPrint(&ptxt, "正在后台转码准备 ({d}%)", .{st.prepare_progress}) catch "正在后台转码…"
            else
                std.fmt.bufPrint(&ptxt, "Preparing transcode ({d}%)", .{st.prepare_progress}) catch "Preparing…") else st.t("需转码为 8-bit SDR 以流畅硬解", "Convert to 8-bit SDR for hardware decode");
            ui.label(.{ .x = px + 12, .y = y + 8, .w = pw - 24, .h = 18 }, title_p, 11.5, .bold, .start, theme.rgba(0xffd580, 1.0));
            if (active_prep_this) {
                const bar_r: zui.Rect = .{ .x = px + 12, .y = y + 30, .w = pw - 24, .h = 6 };
                ui.rectFill(bar_r, 3, theme.rgba(0xffffff, 0.12));
                const frac = @as(f32, @floatFromInt(std.math.clamp(st.prepare_progress, 2, 100))) / 100.0;
                ui.rectFill(.{ .x = bar_r.x, .y = bar_r.y, .w = bar_r.w * frac, .h = bar_r.h }, 3, st.pal.accent(1.0));
            }
            const btn_lbl = if (active_prep_this) st.t("转码进行中…", "Transcoding…") else st.t("立即准备（后台转码）", "Prepare Now (Transcode)");
            ui.button(ID_DET_PREPARE, .{ .x = px + 12, .y = y + 44, .w = pw - 24, .h = 32 }, btn_lbl, 7, active_prep_this);
        }
        y += 92;
    }
    ui.divider(px, y, pw, 1, theme.Palette.divider());
    y += 14;
    ui.label(.{ .x = px, .y = y, .w = pw, .h = 20 }, st.t("实时画质与适配", "Live Transform & Fit"), 13.0, .bold, .start, theme.Palette.textPrimary());
    y += 28;
    const r_out: zui.Rect = .{ .x = px, .y = y, .w = pw, .h = 34 };
    const out_open = st.open_dropdown == ID_DET_OUTPUT;
    ui.rectBorder(r_out, 7, st.pal.inputFill(), if (out_open) st.pal.accent(0.85) else theme.rgba(0xffffff, 0.08), 1.0);
    const out_lbl = st.targetOutput() orelse st.t("全部输出", "All outputs");
    ui.label(.{ .x = px + 12, .y = y, .w = pw - 36, .h = 34 }, out_lbl, 12.5, .medium, .start, theme.Palette.textPrimary());
    ui.icon(.chevron_down, .{ .x = px + pw - 22, .y = y + 11, .w = 12, .h = 12 }, theme.Palette.textMuted());
    ui.registerHit(ID_DET_OUTPUT, "dropdown", out_lbl, r_out);
    if (out_open) syncDropdownAnchor(ui, st, r_out);
    y += 43;
    ui.label(.{ .x = px, .y = y, .w = 100, .h = 20 }, st.t("亮度", "Brightness"), 12.0, .regular, .start, theme.Palette.textMuted());
    var bbuf: [16]u8 = undefined;
    const btxt = std.fmt.bufPrint(&bbuf, "{d:.0}%", .{st.brightness * 100.0}) catch "100%";
    ui.label(.{ .x = px + pw - 60, .y = y, .w = 60, .h = 20 }, btxt, 12.0, .medium, .end, theme.Palette.textPrimary());
    y += 32;
    const bri_t: f32 = @floatCast(std.math.clamp((st.brightness - 0.10) / 1.40, 0.0, 1.0));
    st.bri_slider_x = px + 12;
    st.bri_slider_w = pw - 16;
    ui.slider(ID_DET_BRI_SLIDER, .{ .x = px + 12, .y = y, .w = pw - 16, .h = 20 }, bri_t, st.t("亮度滑杆", "Brightness slider"));
    y += 33;
    ui.rectBorder(.{ .x = px, .y = y, .w = pw, .h = 32 }, 9, theme.rgba(0x131723, 0.92), theme.rgba(0x2b2e39, 1.0), 1.0);
    const presets = [_]struct { id: u32, txt: []const u8, val: f64 }{
        .{ .id = ID_DET_BRI_50, .txt = "50%", .val = 0.50 },   .{ .id = ID_DET_BRI_75, .txt = "75%", .val = 0.75 },
        .{ .id = ID_DET_BRI_100, .txt = "100%", .val = 1.00 },
    };
    for (presets, 0..) |pr, idx| {
        const cr: zui.Rect = .{ .x = px + 3.0 + @as(f32, @floatFromInt(idx)) * 99.0, .y = y + 3, .w = 99.0, .h = 26 };
        const act = @abs(st.brightness - pr.val) < 0.03;
        if (act) ui.rectFill(cr, 7, st.pal.accentBg(0.32));
        ui.label(cr, pr.txt, 12.0, .medium, .center, if (act) st.pal.accent(1.0) else theme.Palette.textMuted());
        ui.registerHit(pr.id, "segmented", pr.txt, cr);
    }
    y += 42;
    ui.label(.{ .x = px, .y = y, .w = 120, .h = 20 }, st.t("纸质滤镜", "Paper Filter"), 12.0, .regular, .start, theme.Palette.textMuted());
    y += 26;
    ui.rectBorder(.{ .x = px, .y = y, .w = pw, .h = 32 }, 9, theme.rgba(0x131723, 0.92), theme.rgba(0x2b2e39, 1.0), 1.0);
    const paper_opts = [_]struct { id: u32, txt: []const u8, val: core.config.PaperFilter }{
        .{ .id = ID_DET_PAPER_NONE, .txt = st.t("无", "None"), .val = .none },
        .{ .id = ID_DET_PAPER_XUAN, .txt = st.t("宣纸", "Xuan"), .val = .xuan },
        .{ .id = ID_DET_PAPER_COTTON, .txt = st.t("棉纸", "Cotton"), .val = .cotton },
        .{ .id = ID_DET_PAPER_GRAIN, .txt = st.t("细颗粒", "Fine Grain"), .val = .grain },
    };
    const paper_cw: f32 = (pw - 15.0) / 4.0;
    for (paper_opts, 0..) |po, idx| {
        const cr: zui.Rect = .{ .x = px + 3.0 + @as(f32, @floatFromInt(idx)) * (paper_cw + 3.0), .y = y + 3, .w = paper_cw, .h = 26 };
        const act = st.paper_filter == po.val;
        if (act) ui.rectFill(cr, 7, st.pal.accentBg(0.32));
        ui.label(cr, po.txt, 11.5, .medium, .center, if (act) st.pal.accent(1.0) else theme.Palette.textMuted());
        ui.registerHit(po.id, "segmented", po.txt, cr);
    }
    y += 40;
    st.paper_slider_x = px + 12;
    st.paper_slider_w = pw - 16;
    if (st.paper_filter != .none) {
        ui.label(.{ .x = px, .y = y, .w = 120, .h = 20 }, st.t("滤镜强度", "Filter Intensity"), 12.0, .regular, .start, theme.Palette.textMuted());
        var pbuf: [16]u8 = undefined;
        const ptxt = std.fmt.bufPrint(&pbuf, "{d:.0}%", .{st.filter_intensity * 100.0}) catch "100%";
        ui.label(.{ .x = px + pw - 60, .y = y, .w = 60, .h = 20 }, ptxt, 12.0, .medium, .end, theme.Palette.textPrimary());
        y += 22;
        const paper_t: f32 = @floatCast(std.math.clamp(st.filter_intensity, 0.0, 1.0));
        ui.slider(ID_DET_PAPER_INTENSITY, .{ .x = px + 12, .y = y, .w = pw - 16, .h = 20 }, paper_t, st.t("滤镜强度滑杆", "Filter intensity slider"));
        y += 28;
    }
    const cx2 = px + 70;
    const cw2 = pw - 70;
    drawDropdownRow(ui, st, st.t("适配", "Fit"), core.locale.fitLabel(st.lang, st.fit), ID_DET_FIT, px, cx2, y, cw2);
    y += 42;
    var zb: [16]u8 = undefined;
    drawSpinRow(ui, st, st.t("缩放", "Zoom"), std.fmt.bufPrint(&zb, "{d:.2}", .{st.zoom}) catch "1.00", ID_DET_ZOOM_DEC, ID_DET_ZOOM_INC, px, cx2, y, cw2);
    y += 42;
    var oxb: [16]u8 = undefined;
    drawSpinRow(ui, st, st.t("水平偏移", "Offset X"), std.fmt.bufPrint(&oxb, "{d:.0}", .{st.offset_x}) catch "0", ID_DET_OX_DEC, ID_DET_OX_INC, px, cx2, y, cw2);
    y += 42;
    var oyb: [16]u8 = undefined;
    drawSpinRow(ui, st, st.t("垂直偏移", "Offset Y"), std.fmt.bufPrint(&oyb, "{d:.0}", .{st.offset_y}) catch "0", ID_DET_OY_DEC, ID_DET_OY_INC, px, cx2, y, cw2);
    y += 42;
    var rb: [16]u8 = undefined;
    drawDropdownRow(ui, st, st.t("旋转", "Rotation"), std.fmt.bufPrint(&rb, "{s}°", .{st.rotation.wire()}) catch "0°", ID_DET_ROT, px, cx2, y, cw2);
    y += 44;
    ui.button(ID_DET_RESET, .{ .x = px, .y = y, .w = pw, .h = 38 }, st.t("重置适配", "Reset Transform"), 9.0, false);
    y += 48;
    ui.divider(px, y, pw, 1, theme.Palette.divider());
    y += 9;
    const r_exp: zui.Rect = .{ .x = px, .y = y, .w = pw, .h = 28 };
    ui.icon(if (st.details_expanded) .chevron_down else .chevron_right, .{ .x = px + 4, .y = y + 8, .w = 12, .h = 12 }, theme.Palette.textMuted());
    ui.label(.{ .x = px + 18, .y = y, .w = pw - 20, .h = 28 }, st.t("文件详情与路径", "File Details & Path"), 13.0, .medium, .start, theme.Palette.textPrimary());
    ui.registerHit(ID_DET_EXPANDER, "expander", st.t("文件详情与路径", "File Details & Path"), r_exp);
    if (st.details_expanded) {
        var ey: f32 = y + 34;
        drawWrappedLines(ui, .{ .x = px, .y = ey, .w = pw, .h = 34 }, item.path, 11.0, 15.0, 2, theme.Palette.textMuted());
        ey += 38;
        var rb1: [32]u8 = undefined;
        var rb2: [32]u8 = undefined;
        var rb3: [32]u8 = undefined;
        var rb4: [32]u8 = undefined;
        const dur_str = if (item.duration_ms > 0) (if (st.lang == .zh)
            std.fmt.bufPrint(&rb3, "{d:.1} 秒", .{@as(f64, @floatFromInt(item.duration_ms)) / 1000.0}) catch "—"
        else
            std.fmt.bufPrint(&rb3, "{d:.1} s", .{@as(f64, @floatFromInt(item.duration_ms)) / 1000.0}) catch "—") else "—";
        const rows = [_][2][]const u8{
            .{ st.t("分辨率", "Resolution"), std.fmt.bufPrint(&rb1, "{d} × {d}", .{ item.width, item.height }) catch "—" },
            .{ st.t("帧率", "Frame rate"), if (item.fps_millihz > 0) std.fmt.bufPrint(&rb2, "{d:.1} fps", .{@as(f64, @floatFromInt(item.fps_millihz)) / 1000.0}) catch "—" else "—" },
            .{ st.t("时长", "Duration"), dur_str },
            .{ st.t("编码", "Codec"), if (item.codec.len > 0) item.codec else "—" },
            .{ st.t("像素格式", "Pixel fmt"), if (item.pix_fmt.len > 0) item.pix_fmt else "—" },
            .{ st.t("文件大小", "File size"), std.fmt.bufPrint(&rb4, "{d:.2} MB", .{@as(f64, @floatFromInt(item.size_bytes)) / (1024.0 * 1024.0)}) catch "—" },
            .{ st.t("兼容性", "Compat"), if (item.compat.len > 0) item.compat else "playable" },
        };
        for (rows) |r| {
            ui.label(.{ .x = px, .y = ey, .w = 86, .h = 20 }, r[0], 11.5, .medium, .start, theme.Palette.textMuted());
            ui.label(.{ .x = px + 88, .y = ey, .w = pw - 88, .h = 20 }, r[1], 11.5, .regular, .end, theme.Palette.textPrimary());
            ey += 22;
        }
        if (item.isVideo() and !show_compat_card) {
            var ptxt: [32]u8 = undefined;
            const lbl = if (st.prepare_active) (if (st.lang == .zh)
                std.fmt.bufPrint(&ptxt, "准备中 {d}%…", .{st.prepare_progress}) catch "准备中…"
            else
                std.fmt.bufPrint(&ptxt, "Preparing {d}%…", .{st.prepare_progress}) catch "Preparing…") else st.t("准备（后台转码）", "Prepare (Transcode)");
            ui.button(ID_DET_PREPARE, .{ .x = px, .y = ey + 6, .w = pw, .h = 34 }, lbl, 8, st.prepare_active);
        }
    }
    ui.popScroll(spec.base);
    ui.drawScrollbar(.details, sc, st.scrollbar_drag_slot == .details);
}

fn syncDropdownAnchor(ui: *const Ui, st: *AppState, rect: zui.Rect) void {
    st.dd_x = rect.x;
    st.dd_y = rect.y + ui.offset_y;
    st.dd_w = rect.w;
    st.dd_h = rect.h;
}

fn drawDropdownRow(ui: *Ui, st: *AppState, lbl: []const u8, val: []const u8, id: u32, lx: f32, cx2: f32, y: f32, cw2: f32) void {
    const lw = @max(56.0, cx2 - lx - 8.0);
    ui.label(.{ .x = lx, .y = y, .w = lw, .h = 34 }, lbl, if (lw > 80.0) 13.0 else 12.0, if (lw > 80.0) .medium else .regular, .start, if (lw > 80.0) theme.Palette.textPrimary() else theme.Palette.textMuted());
    const r: zui.Rect = .{ .x = cx2, .y = y, .w = cw2, .h = 34 };
    const is_open = st.open_dropdown == id;
    const hov = ui.isHovered(id);
    ui.rectBorder(r, 7, st.pal.inputFill(), if (is_open) st.pal.accent(0.85) else if (hov) theme.rgba(0xffffff, 0.20) else theme.rgba(0xffffff, 0.08), 1.0);
    ui.label(.{ .x = cx2 + 12, .y = y, .w = cw2 - 34, .h = 34 }, val, 12.5, .regular, .start, theme.Palette.textPrimary());
    ui.icon(.chevron_down, .{ .x = cx2 + cw2 - 22, .y = y + 11, .w = 12, .h = 12 }, if (is_open) st.pal.accent(1.0) else theme.Palette.textMuted());
    ui.registerHit(id, "dropdown", lbl, r);
    if (is_open) syncDropdownAnchor(ui, st, r);
}

fn drawSpinRow(ui: *Ui, st: *const AppState, lbl: []const u8, val: []const u8, dec_id: u32, inc_id: u32, lx: f32, cx2: f32, y: f32, cw2: f32) void {
    const lw = @max(56.0, cx2 - lx - 8.0);
    ui.label(.{ .x = lx, .y = y, .w = lw, .h = 34 }, lbl, if (lw > 80.0) 13.0 else 12.0, if (lw > 80.0) .medium else .regular, .start, if (lw > 80.0) theme.Palette.textPrimary() else theme.Palette.textMuted());
    const r: zui.Rect = .{ .x = cx2, .y = y, .w = cw2, .h = 34 };
    ui.rectBorder(r, 7, st.pal.inputFill(), theme.rgba(0xffffff, 0.08), 1.0);
    ui.label(.{ .x = cx2 + 12, .y = y, .w = cw2 - 78, .h = 34 }, val, 12.5, .regular, .start, theme.Palette.textPrimary());
    const dec_r: zui.Rect = .{ .x = cx2 + cw2 - 66, .y = y, .w = 33, .h = 34 };
    const inc_r: zui.Rect = .{ .x = cx2 + cw2 - 33, .y = y, .w = 33, .h = 34 };
    ui.divider(dec_r.x, y + 4, 1, 26, theme.rgba(0x393c45, 1.0));
    ui.divider(inc_r.x, y + 4, 1, 26, theme.rgba(0x393c45, 1.0));
    ui.label(dec_r, "−", 14.0, .medium, .center, theme.Palette.textPrimary());
    ui.label(inc_r, "+", 14.0, .medium, .center, theme.Palette.textPrimary());
    ui.registerHit(dec_id, "spin_dec", lbl, dec_r);
    ui.registerHit(inc_id, "spin_inc", lbl, inc_r);
}

fn buildPlaylistsPage(ui: *Ui, st: *AppState, cx: f32, cw: f32, h: f32, now_ns: u64) void {
    const left_w: f32 = 280.0;
    ui.divider(cx + left_w, 49, 1, h - 49, theme.rgba(0x363839, 0.95));
    ui.divider(cx, 99, left_w, 1, theme.rgba(0x3b3d3b, 0.95));
    ui.label(.{ .x = cx + 10, .y = 62, .w = 140, .h = 28 }, st.t("播放列表", "Playlists"), 14.0, .bold, .start, theme.Palette.textPrimary());
    ui.primaryButton(ID_PL_NEW, .{ .x = cx + 214, .y = 59, .w = 56, .h = 40 }, st.t("新建", "New"), 8.0);
    if (st.playlists.items.len == 0) {
        ui.icon(.list, .{ .x = cx + 88, .y = 411, .w = 104, .h = 104 }, theme.rgba(0x9aa4ba, 0.45));
        ui.label(.{ .x = cx, .y = 560, .w = left_w, .h = 28 }, st.t("还没有播放列表", "No playlists yet"), 17.5, .bold, .center, theme.Palette.textPrimary());
        ui.label(.{ .x = cx, .y = 598, .w = left_w, .h = 20 }, st.t("点右上角的「新建」开始", "Click \"New\" above to get started"), 12.0, .regular, .center, theme.Palette.textMuted());
    } else {
        const left_vp: zui.Rect = .{ .x = cx, .y = 100, .w = left_w, .h = @max(60.0, h - 100.0) };
        const total_l = @as(f32, @floatFromInt(st.playlists.items.len)) * 58.0 + 16.0;
        const sc_l = st.scrollPtr(.playlists_list);
        const spec_l = sc_l.prepareBuild(left_vp, total_l, now_ns);
        ui.pushScroll(.playlists_list, left_vp, 0, spec_l);
        const lrange = virtual.uniformRange(st.playlists.items.len, 58.0, 1, @max(0.0, spec_l.vis_from - 8.0), spec_l.vis_to);
        for (st.playlists.items[lrange.first..lrange.end], lrange.first..) |p, idx| {
            const ry = 108.0 + @as(f32, @floatFromInt(idx)) * 58.0;
            const r: zui.Rect = .{ .x = cx + 8, .y = ry, .w = left_w - 18, .h = 52 };
            const sel = st.selected_playlist_idx != null and st.selected_playlist_idx.? == idx;
            ui.rectBorder(r, 8, if (sel) st.pal.accentBg(0.24) else st.pal.adwCardBg(), if (sel) st.pal.accent(0.5) else theme.rgba(0xffffff, 0.06), 1.0);
            ui.label(.{ .x = r.x + 12, .y = ry + 6, .w = r.w - 24, .h = 20 }, p.name, 13.0, .bold, .start, theme.Palette.textPrimary());
            var sb: [48]u8 = undefined;
            const sub = if (st.lang == .zh)
                std.fmt.bufPrint(&sb, "{d} 项 · {d} 秒", .{ p.entries.items.len, p.interval_seconds }) catch ""
            else
                std.fmt.bufPrint(&sb, "{d} items · {d}s", .{ p.entries.items.len, p.interval_seconds }) catch "";
            ui.label(.{ .x = r.x + 12, .y = ry + 28, .w = r.w - 24, .h = 16 }, sub, 11.0, .regular, .start, theme.Palette.textMuted());
            ui.registerHit(ID_PL_ROW_BASE + @as(u32, @intCast(idx)), "playlist_row", p.name, r);
        }
        ui.popScroll(spec_l.base);
        ui.drawScrollbar(.playlists_list, sc_l, st.scrollbar_drag_slot == .playlists_list);
    }
    const rx = cx + left_w + 1;
    const rw = cw - left_w - 1;
    if (st.selected_playlist_idx == null or st.selected_playlist_idx.? >= st.playlists.items.len) {
        ui.icon(.list, .{ .x = rx + rw * 0.5 - 52, .y = 378, .w = 104, .h = 104 }, theme.rgba(0x9aa4ba, 0.45));
        ui.label(.{ .x = rx, .y = 532, .w = rw, .h = 32 }, st.t("还没有选择播放列表", "No playlist selected"), 22.0, .bold, .center, theme.Palette.textPrimary());
        ui.label(.{ .x = rx, .y = 580, .w = rw, .h = 22 }, st.t("在左侧新建一个，或者点一个已有的开始编辑。", "Create one on the left or select an existing playlist to edit."), 13.5, .regular, .center, theme.Palette.textMuted());
    } else {
        const pl = &st.playlists.items[st.selected_playlist_idx.?];
        const ex = rx + 24;
        const ew = rw - 48;
        ui.label(.{ .x = ex, .y = 66, .w = 80, .h = 34 }, st.t("名称", "Name"), 13.0, .medium, .start, theme.Palette.textMuted());
        const r_name: zui.Rect = .{ .x = ex + 64, .y = 66, .w = ew - 240, .h = 34 };
        ui.rectBorder(r_name, 7, st.pal.inputFill(), if (st.focused == .pl_name) st.pal.accent(0.8) else theme.rgba(0xffffff, 0.1), 1.0);
        if (st.focused == .pl_name) st.ime_rect = .{ .x = r_name.x, .y = r_name.y + ui.offset_y, .w = r_name.w, .h = r_name.h };
        var nm_buf: [256]u8 = undefined;
        const nm_base = if (st.pl_name_len > 0) st.pl_name_buf[0..st.pl_name_len] else pl.name;
        const nm = st.formatInputWithPreedit(.pl_name, nm_base, &nm_buf);
        ui.label(.{ .x = r_name.x + 12, .y = r_name.y, .w = r_name.w - 24, .h = 34 }, nm, 13.5, .bold, .start, theme.Palette.textPrimary());
        ui.registerHit(ID_PL_NAME_INPUT, "text_input", st.t("播放列表名称", "Playlist name"), r_name);
        ui.primaryButton(ID_PL_APPLY, .{ .x = ex + ew - 160, .y = 66, .w = 160, .h = 34 }, st.t("保存并应用此列表", "Save & Apply"), 8);
        ui.label(.{ .x = ex, .y = 116, .w = 280, .h = 24 }, st.t("条目（支持上下排序与增删）", "Entries (reorder, add, or remove)"), 13.5, .bold, .start, theme.Palette.textPrimary());
        ui.button(ID_PL_ADD_SEL, .{ .x = ex + ew - 196, .y = 112, .w = 116, .h = 30 }, st.t("加入所选媒体", "Add Selected"), 7, st.selectedItem() == null);
        ui.button(ID_PL_CLEAR, .{ .x = ex + ew - 72, .y = 112, .w = 72, .h = 30 }, st.t("清空", "Clear"), 7, pl.entries.items.len == 0);
        const list_r: zui.Rect = .{ .x = ex, .y = 150, .w = ew, .h = 280 };
        ui.rectBorder(list_r, 8, theme.rgba(0x12151f, 0.85), theme.rgba(0xffffff, 0.07), 1.0);
        if (pl.entries.items.len == 0) {
            ui.label(list_r, st.t("暂无条目 — 在媒体库选择壁纸后点击「加入所选媒体」", "No entries yet — pick a wallpaper in Library and click \"Add Selected\""), 12.5, .regular, .center, theme.Palette.textMuted());
        } else {
            const total_e = @as(f32, @floatFromInt(pl.entries.items.len)) * 38.0 + 12.0;
            const sc_e = st.scrollPtr(.playlist_entries);
            const spec_e = sc_e.prepareBuild(list_r, total_e, now_ns);
            ui.pushScroll(.playlist_entries, list_r, 8, spec_e);
            const erange = virtual.uniformRange(pl.entries.items.len, 38.0, 1, @max(0.0, spec_e.vis_from - 6.0), spec_e.vis_to);
            for (pl.entries.items[erange.first..erange.end], erange.first..) |ent, ei| {
                const ey = list_r.y + 6.0 + @as(f32, @floatFromInt(ei)) * 38.0;
                if (ei > 0) ui.divider(ex + 10, ey - 2, ew - 24, 1, theme.Palette.cardDivider());
                var nb: [12]u8 = undefined;
                ui.label(.{ .x = ex + 12, .y = ey, .w = 34, .h = 34 }, std.fmt.bufPrint(&nb, "#{d}", .{ei + 1}) catch "#", 12.0, .bold, .start, st.pal.accent(1.0));
                ui.label(.{ .x = ex + 48, .y = ey, .w = ew - 178, .h = 34 }, std.fs.path.basename(ent), 12.5, .regular, .start, theme.Palette.textPrimary());
                ui.button(ID_PL_ENT_UP_BASE + @as(u32, @intCast(ei)), .{ .x = ex + ew - 120, .y = ey + 3, .w = 30, .h = 28 }, "↑", 6, ei == 0);
                ui.button(ID_PL_ENT_DN_BASE + @as(u32, @intCast(ei)), .{ .x = ex + ew - 84, .y = ey + 3, .w = 30, .h = 28 }, "↓", 6, ei + 1 >= pl.entries.items.len);
                ui.button(ID_PL_ENT_DEL_BASE + @as(u32, @intCast(ei)), .{ .x = ex + ew - 48, .y = ey + 3, .w = 30, .h = 28 }, "×", 6, false);
            }
            ui.popScroll(spec_e.base);
            ui.drawScrollbar(.playlist_entries, sc_e, st.scrollbar_drag_slot == .playlist_entries);
        }
        ui.label(.{ .x = ex, .y = 446, .w = 200, .h = 22 }, st.t("播放设置", "Playback Settings"), 14.0, .bold, .start, theme.Palette.textPrimary());
        ui.rectBorder(.{ .x = ex, .y = 474, .w = ew, .h = 260 }, 10.0, st.pal.adwCardBg(), theme.rgba(0xffffff, 0.07), 1.0);
        const is_rand = std.mem.eql(u8, pl.order, "random") or std.mem.eql(u8, pl.order, "shuffle");
        drawDropdownRow(ui, st, st.t("顺序模式", "Order"), if (is_rand) st.t("随机播放", "Shuffle") else st.t("顺序播放", "Sequential"), ID_PL_MODE, ex + 14, ex + ew - 220, 483, 206);
        ui.divider(ex, 526, ew, 1, theme.Palette.cardDivider());
        var piv: [16]u8 = undefined;
        drawSpinRow(ui, st, st.t("间隔(秒)", "Interval (s)"), std.fmt.bufPrint(&piv, "{d}", .{pl.interval_seconds}) catch "600", ID_PL_IV_DEC, ID_PL_IV_INC, ex + 14, ex + ew - 220, 535, 206);
        ui.divider(ex, 578, ew, 1, theme.Palette.cardDivider());
        drawDropdownRow(ui, st, st.t("视频结束", "On video end"), if (std.mem.eql(u8, pl.video_end, "loop")) st.t("单曲循环", "Loop video") else st.t("播完切下一个", "Advance to next"), ID_PL_VID_END, ex + 14, ex + ew - 220, 587, 206);
        ui.divider(ex, 630, ew, 1, theme.Palette.cardDivider());
        ui.label(.{ .x = ex + 14, .y = 640, .w = 200, .h = 34 }, st.t("避免重复", "Avoid repeats"), 12.5, .medium, .start, theme.Palette.textPrimary());
        ui.toggleSwitch(ID_PL_NO_REP, ex + ew - 60, 644, pl.avoid_repeat, st.t("避免重复", "Avoid repeats"));
        ui.divider(ex, 682, ew, 1, theme.Palette.cardDivider());
        drawDropdownRow(ui, st, st.t("绑定输出", "Bind output"), pl.output orelse st.t("不绑定（跟随默认）", "Unbound (default)"), ID_PL_OUTPUT, ex + 14, ex + ew - 220, 691, 206);
        ui.button(ID_PL_DELETE, .{ .x = rx + rw - 176, .y = h - 60, .w = 74, .h = 38 }, st.t("删除", "Delete"), 9, false);
        ui.primaryButton(ID_PL_SAVE, .{ .x = rx + rw - 92, .y = h - 60, .w = 74, .h = 38 }, st.t("保存", "Save"), 9);
    }
}

fn buildDisplaysPage(ui: *Ui, st: *AppState, worker: *ipc_worker.IpcWorker, cx: f32, cw: f32, h: f32, now_ns: u64) void {
    ui.label(.{ .x = cx + 16, .y = 64, .w = 200, .h = 22 }, st.t("显示器", "Displays"), 13.5, .bold, .start, theme.Palette.textPrimary());
    var paused_n: usize = 0;
    var pinned_n: usize = 0;
    for (st.channels.items) |ch| {
        if (ch.paused) paused_n += 1;
        if (ch.pinned) pinned_n += 1;
    }
    var sub_buf: [96]u8 = undefined;
    const sub_txt = if (st.channels.items.len == 0)
        st.t("等待守护进程报告通道…", "Waiting for daemon outputs…")
    else if (st.lang == .zh)
        std.fmt.bufPrint(&sub_buf, "{d} 个输出 · {d} 个暂停 · {d} 个只放这一项", .{ st.channels.items.len, paused_n, pinned_n }) catch ""
    else
        std.fmt.bufPrint(&sub_buf, "{d} outputs · {d} paused · {d} pinned", .{ st.channels.items.len, paused_n, pinned_n }) catch "";
    ui.label(.{ .x = cx + 16, .y = 88, .w = 400, .h = 18 }, sub_txt, 11.5, .regular, .start, theme.Palette.textMuted());
    const r_ref: zui.Rect = .{ .x = cx + cw - 50, .y = 61, .w = 34, .h = 43 };
    ui.rectBorder(r_ref, 7, theme.rgba(0x161a25, 0.94), theme.rgba(0x2e313b, 1.0), 1.0);
    ui.icon(.refresh, .{ .x = r_ref.x + 9, .y = r_ref.y + 14, .w = 16, .h = 15 }, theme.Palette.textPrimary());
    ui.registerHit(ID_DISP_REFRESH, "icon_btn", st.t("刷新显示器", "Refresh displays"), r_ref);
    // Count extra unmanaged / disconnected outputs from `outputs` RPC not already in `channels`
    var extra_outs: [16]usize = undefined;
    var extra_cnt: usize = 0;
    for (st.outputs.items, 0..) |o, oi| {
        if (extra_cnt >= extra_outs.len) break;
        var found_ch = false;
        for (st.channels.items) |ch| if (std.mem.eql(u8, ch.output, o.name)) {
            found_ch = true;
            break;
        };
        if (!found_ch) {
            extra_outs[extra_cnt] = oi;
            extra_cnt += 1;
        }
    }
    const total_cards = st.channels.items.len + extra_cnt;
    if (total_cards == 0) {
        ui.label(.{ .x = cx, .y = 320, .w = cw, .h = 28 }, st.t("还没有输出通道", "No output channels yet"), 18, .bold, .center, theme.Palette.textPrimary());
        return;
    }
    const cols: usize = @max(1, @min(3, @as(usize, @intFromFloat(@max(1.0, (cw - 24.0) / 408.0)))));
    const rows_n = (total_cards + cols - 1) / cols;
    const total_h = @as(f32, @floatFromInt(rows_n)) * 408.0 + 16.0;
    const dvp: zui.Rect = .{ .x = cx, .y = 112, .w = cw, .h = @max(120.0, h - 112.0) };
    const sc = st.scrollPtr(.displays);
    const spec = sc.prepareBuild(dvp, total_h, now_ns);
    ui.pushScroll(.displays, dvp, 0, spec);
    const drange = virtual.uniformRange(total_cards, 408.0, cols, @max(0.0, spec.vis_from - 7.0), spec.vis_to);
    for (drange.first..drange.end) |idx| {
        const card_x = cx + 19.0 + @as(f32, @floatFromInt(idx % cols)) * 408.0;
        const card_y = 119.0 + @as(f32, @floatFromInt(idx / cols)) * 408.0;
        const card: zui.Rect = .{ .x = card_x, .y = card_y, .w = 394, .h = 394 };
        ui.rectBorder(card, 6, st.pal.outputCardBg(), theme.rgba(0xffffff, 0.06), 1.0);
        const bezel: zui.Rect = .{ .x = card_x + 14, .y = card_y + 14, .w = 366, .h = 196 };
        ui.rectBorder(bezel, 9, theme.rgba(0x090b10, 1.0), theme.rgba(0x2b2d31, 1.0), 2.0);
        const scr: zui.Rect = .{ .x = card_x + 22, .y = card_y + 22, .w = 350, .h = 180 };
        ui.rectFill(scr, 5, theme.rgba(0x0d1018, 1.0));
        if (idx >= st.channels.items.len) {
            const out_i = st.outputs.items[extra_outs[idx - st.channels.items.len]];
            ui.rectFill(.{ .x = scr.x + 8, .y = scr.y + 8, .w = 72, .h = 22 }, 6, theme.rgba(0x090c12, 0.78));
            ui.label(.{ .x = scr.x + 8, .y = scr.y + 8, .w = 72, .h = 22 }, out_i.name, 10.5, .bold, .center, theme.rgba(0xf3f6fc, 1.0));
            const disc_lbl = if (out_i.connected) st.t("未接管", "Unmanaged") else st.t("未连接", "Disconnected");
            ui.rectBorder(.{ .x = scr.x + scr.w - 80, .y = scr.y + 8, .w = 72, .h = 22 }, 11, theme.rgba(0x2a2d38, 0.55), theme.rgba(0xffffff, 0.18), 1.0);
            ui.label(.{ .x = scr.x + scr.w - 80, .y = scr.y + 8, .w = 72, .h = 22 }, disc_lbl, 10.0, .bold, .center, theme.Palette.textMuted());
            ui.rectBorder(.{ .x = card_x + 179, .y = card_y + 216, .w = 36, .h = 12 }, 2, theme.rgba(0x22252b, 1.0), theme.rgba(0x3d3f44, 1.0), 1.0);
            ui.rectFill(.{ .x = card_x + 141, .y = card_y + 234, .w = 112, .h = 5 }, 2.5, theme.rgba(0x34363e, 1.0));
            const mx = card_x + 14;
            ui.label(.{ .x = mx, .y = card_y + 248, .w = 366, .h = 22 }, out_i.name, 14.5, .bold, .start, theme.Palette.textPrimary());
            ui.label(.{ .x = mx, .y = card_y + 272, .w = 366, .h = 18 }, out_i.mode, 11.5, .regular, .start, theme.Palette.textMuted());
            ui.label(.{ .x = mx, .y = card_y + 294, .w = 366, .h = 18 }, disc_lbl, 11.5, .regular, .start, theme.Palette.textDim());
            continue;
        }
        const ch = st.channels.items[idx];
        if (ch.media) |mp| {
            var kb: [512]u8 = undefined;
            const tk = formatThumbKey(mp, 0, &kb);
            if (tk.len > 0 and !ui.picture(tk, scr, .cover, 5) and !ui.hasPicture(tk)) {
                ensureThumbRequested(st, worker, tk, mp, 0, 480, 270, true, now_ns);
            }
        }
        ui.rectFill(.{ .x = scr.x + 8, .y = scr.y + 8, .w = 48, .h = 22 }, 6, theme.rgba(0x090c12, 0.78));
        ui.label(.{ .x = scr.x + 8, .y = scr.y + 8, .w = 48, .h = 22 }, ch.output, 10.5, .bold, .center, theme.rgba(0xf3f6fc, 1.0));
        const st_lbl = if (ch.paused) st.t("已暂停", "Paused") else if (std.mem.eql(u8, ch.state, "VideoPlaying")) st.t("播放中", "Playing") else st.t("静态画面", "Static");
        const st_bg = if (ch.paused) theme.rgba(0xe8a838, 0.24) else theme.rgba(0x1cb272, 0.24);
        const st_bd = if (ch.paused) theme.rgba(0xf5c469, 0.50) else theme.rgba(0x72e6aa, 0.45);
        const st_fg = if (ch.paused) theme.rgba(0xffd580, 1.0) else theme.rgba(0x82f0b8, 1.0);
        ui.rectFill(.{ .x = scr.x + scr.w - 70, .y = scr.y + 8, .w = 62, .h = 22 }, 11, theme.rgba(0x090c12, 0.74));
        ui.rectBorder(.{ .x = scr.x + scr.w - 70, .y = scr.y + 8, .w = 62, .h = 22 }, 11, st_bg, st_bd, 1.0);
        ui.label(.{ .x = scr.x + scr.w - 70, .y = scr.y + 8, .w = 62, .h = 22 }, st_lbl, 10.5, .bold, .center, st_fg);
        ui.rectBorder(.{ .x = card_x + 179, .y = card_y + 216, .w = 36, .h = 12 }, 2, theme.rgba(0x22252b, 1.0), theme.rgba(0x3d3f44, 1.0), 1.0);
        ui.rectFill(.{ .x = card_x + 141, .y = card_y + 234, .w = 112, .h = 5 }, 2.5, theme.rgba(0x34363e, 1.0));
        const mx = card_x + 14;
        const mname = if (ch.media) |m| std.fs.path.basename(m) else st.t("（没有画面）", "(No media)");
        ui.label(.{ .x = mx, .y = card_y + 248, .w = 366, .h = 22 }, mname, 14.5, .bold, .start, theme.Palette.textPrimary());
        ui.label(.{ .x = mx, .y = card_y + 272, .w = 366, .h = 18 }, ch.mode, 11.5, .regular, .start, theme.Palette.textMuted());
        ui.label(.{ .x = mx, .y = card_y + 294, .w = 366, .h = 18 }, if (ch.paused) core.locale.pauseReason(st.lang, ch.pause_reason) else st.t("未暂停", "Active"), 11.5, .regular, .start, theme.Palette.textMuted());
        var pbuf: [128]u8 = undefined;
        const ptxt = if (st.lang == .zh)
            std.fmt.bufPrint(&pbuf, "上屏 {d}/{d} · {d:.1} fps · CPU {d:.0}% · {s}", .{
                ch.present_ok, @max(ch.present_ok, ch.present_total), if (ch.fps > 0) ch.fps else st.fps, st.cpu_pct, ch.decoder,
            }) catch ""
        else
            std.fmt.bufPrint(&pbuf, "Frames {d}/{d} · {d:.1} fps · CPU {d:.0}% · {s}", .{
                ch.present_ok, @max(ch.present_ok, ch.present_total), if (ch.fps > 0) ch.fps else st.fps, st.cpu_pct, ch.decoder,
            }) catch "";
        ui.label(.{ .x = mx, .y = card_y + 316, .w = 366, .h = 18 }, ptxt, 11.0, .regular, .start, theme.Palette.textMuted());
        const uidx: u32 = @intCast(idx);
        ui.primaryButton(ID_DISP_APPLY_BASE + uidx, .{ .x = mx, .y = card_y + 340, .w = 122, .h = 40 }, st.t("应用当前壁纸", "Apply Current"), 9.0);
        ui.button(ID_DISP_NEXT_BASE + uidx, .{ .x = mx + 128, .y = card_y + 340, .w = 68, .h = 40 }, st.t("下一张", "Next"), 9.0, false);
        ui.button(ID_DISP_PIN_BASE + uidx, .{ .x = mx + 202, .y = card_y + 340, .w = 122, .h = 40 }, if (ch.pinned) st.t("取消只放这一项", "Unpin") else st.t("只放这一项", "Pin This"), 9.0, false);
    }
    ui.popScroll(spec.base);
    ui.drawScrollbar(.displays, sc, st.scrollbar_drag_slot == .displays);
}

fn buildSettingsPage(ui: *Ui, st: *AppState, cx: f32, cw: f32, h: f32, now_ns: u64) void {
    const vp: zui.Rect = .{ .x = cx, .y = 49, .w = cw, .h = @max(120.0, h - 49.0) };
    const is_user = st.persona == .user;
    const src_rows: usize = @max(1, st.sources.items.len);
    const g1_h: f32 = if (is_user) 294.0 else 0.0;
    const g2_h: f32 = 168.0 + @as(f32, @floatFromInt(src_rows)) * 56.0;
    const play_h: f32 = 115.0;
    const perf_h: f32 = 10.0 * 56.0;
    const decode_h: f32 = 7.0 * 56.0;
    const desktop_h: f32 = if (is_user) 290.0 else 232.0;
    const total_h: f32 = 75.0 + g1_h + (59.0 + g2_h + 32.0) + (play_h + 62.0) + (perf_h + 60.0) + (decode_h + 58.0) + (desktop_h + 58.0) + 120.0;
    const sc = st.scrollPtr(.settings);
    const spec = sc.prepareBuild(vp, total_h, now_ns);
    const col_w: f32 = 576.0;
    const col_x = cx + (cw - col_w) * 0.5;
    ui.pushScroll(.settings, vp, 0, spec);
    var y: f32 = 75.0;
    if (is_user) {
        if (ui.isVisibleY(y, 276.0)) {
            ui.label(.{ .x = col_x, .y = y, .w = col_w, .h = 20 }, st.t("后台壁纸服务", "Background Service"), 14.0, .bold, .start, theme.Palette.textPrimary());
            ui.label(.{ .x = col_x, .y = y + 26, .w = col_w, .h = 20 }, st.t("桌面版默认通过 systemd --user 管理后台壁纸守护进程，无需手动切命令行。", "Managed via systemd --user so the live wallpaper runs cleanly in the background."), 12.0, .regular, .start, theme.Palette.textMuted());
            const cy = y + 59.0;
            ui.rectBorder(.{ .x = col_x, .y = cy, .w = col_w, .h = 209 }, 10.0, st.pal.adwCardBg(), theme.rgba(0xffffff, 0.07), 1.0);
            ui.divider(col_x, cy + 59, col_w, 1, theme.Palette.cardDivider());
            ui.divider(col_x, cy + 119, col_w, 1, theme.Palette.cardDivider());
            ui.label(.{ .x = col_x + 14, .y = cy + 10, .w = 240, .h = 20 }, st.t("后台服务状态", "Service status"), 13.0, .medium, .start, theme.Palette.textPrimary());
            ui.label(.{ .x = col_x + 14, .y = cy + 32, .w = 340, .h = 16 }, if (st.daemon_online) st.t("运行中（Wayland 零拷贝）", "Running (Wayland zero-copy)") else st.t("未运行", "Stopped"), 11.0, .regular, .start, theme.Palette.textMuted());
            ui.primaryButton(ID_SET_SVC_START, .{ .x = col_x + 368, .y = cy + 2, .w = 60, .h = 55 }, st.t("启动", "Start"), 8.0);
            ui.button(ID_SET_SVC_RESTART, .{ .x = col_x + 434, .y = cy + 2, .w = 66, .h = 55 }, st.t("重启", "Restart"), 8.0, !st.daemon_online);
            ui.button(ID_SET_SVC_STOP, .{ .x = col_x + 506, .y = cy + 2, .w = 56, .h = 55 }, st.t("停止", "Stop"), 8.0, !st.daemon_online);
            ui.label(.{ .x = col_x + 14, .y = cy + 71, .w = 360, .h = 20 }, st.t("登录时自动启动壁纸服务", "Start daemon at login"), 13.0, .medium, .start, theme.Palette.textPrimary());
            ui.label(.{ .x = col_x + 14, .y = cy + 93, .w = 420, .h = 16 }, st.t("启用或禁用用户服务自启", "Enable or disable the systemd user unit"), 11.0, .regular, .start, theme.Palette.textMuted());
            ui.toggleSwitch(ID_SET_SVC_AUTO, col_x + 516, cy + 76, st.svc_enabled, st.t("登录时自动启动壁纸服务", "Start daemon at login"));
            ui.label(.{ .x = col_x + 14, .y = cy + 128, .w = 360, .h = 18 }, st.t("桌面配置文件与默认目录", "Config file & default directories"), 13.0, .medium, .start, theme.Palette.textPrimary());
            var cfg_sub_buf: [512]u8 = undefined;
            const cfg_sub = if (st.lang == .zh)
                std.fmt.bufPrint(&cfg_sub_buf, "配置已就绪：{s}", .{st.config_path}) catch st.config_path
            else
                std.fmt.bufPrint(&cfg_sub_buf, "Config ready: {s}", .{st.config_path}) catch st.config_path;
            drawWrappedLines(ui, .{ .x = col_x + 14, .y = cy + 149, .w = 415, .h = 54 }, cfg_sub, 11.0, 16.0, 3, theme.Palette.textMuted());
            ui.button(ID_SET_SVC_INIT, .{ .x = col_x + 441, .y = cy + 122, .w = 121, .h = 85 }, st.t("确认目录与环境", "Verify Setup"), 8.0, false);
        }
        y += 294.0;
    }
    if (ui.isVisibleY(y, g2_h + 64.0)) {
        ui.label(.{ .x = col_x, .y = y, .w = col_w, .h = 20 }, st.t("媒体来源", "Media Sources"), 14.0, .bold, .start, theme.Palette.textPrimary());
        ui.label(.{ .x = col_x, .y = y + 26, .w = col_w, .h = 20 }, st.t("把壁纸文件夹加进来，支持多个图片和视频目录。", "Add wallpaper folders; supports multiple image and video directories."), 12.0, .regular, .start, theme.Palette.textMuted());
        const c2 = y + 59.0;
        ui.rectBorder(.{ .x = col_x, .y = c2, .w = col_w, .h = g2_h }, 10.0, st.pal.adwCardBg(), theme.rgba(0xffffff, 0.07), 1.0);
        ui.divider(col_x, c2 + 54, col_w, 1, theme.Palette.cardDivider());
        ui.divider(col_x, c2 + 109, col_w, 1, theme.Palette.cardDivider());
        ui.divider(col_x, c2 + 168, col_w, 1, theme.Palette.cardDivider());
        const r_spath: zui.Rect = .{ .x = col_x + 8, .y = c2 + 8, .w = 510, .h = 38 };
        if (st.focused == .src_path) {
            ui.rectBorder(r_spath, 6, theme.rgba(0x1b1e28, 0.7), st.pal.accent(0.75), 1.0);
            st.ime_rect = .{ .x = r_spath.x, .y = r_spath.y + ui.offset_y, .w = r_spath.w, .h = r_spath.h };
        }
        var sp_buf: [384]u8 = undefined;
        const sp_val = st.formatInputWithPreedit(.src_path, st.src_path_buf[0..st.src_path_len], &sp_buf);
        const sp_txt = if (sp_val.len > 0) sp_val else st.t("媒体目录（绝对路径）", "Media folder (absolute path)");
        ui.label(.{ .x = col_x + 14, .y = c2 + 17, .w = 472, .h = 20 }, sp_txt, 13.0, .regular, .start, if (sp_val.len > 0) theme.Palette.textPrimary() else theme.Palette.textMuted());
        ui.icon(.pencil, .{ .x = col_x + 498, .y = c2 + 19, .w = 15, .h = 15 }, theme.Palette.textMuted());
        ui.registerHit(ID_SET_SRC_PATH, "text_input", st.t("媒体目录路径", "Media folder path"), r_spath);
        const r_pick: zui.Rect = .{ .x = col_x + 528, .y = c2 + 10, .w = 34, .h = 34 };
        ui.rectBorder(r_pick, 7, theme.rgba(0x1f222a, 0.9), theme.rgba(0x363943, 1.0), 1.0);
        ui.icon(.folder, .{ .x = r_pick.x + 9, .y = r_pick.y + 9, .w = 16, .h = 16 }, theme.Palette.textPrimary());
        ui.registerHit(ID_SET_PICK_FOLDER, "icon_btn", st.t("选择目录", "Browse folder"), r_pick);
        const r_kind: zui.Rect = .{ .x = col_x, .y = c2 + 55, .w = col_w, .h = 54 };
        ui.label(.{ .x = col_x + 14, .y = c2 + 72, .w = 140, .h = 20 }, st.t("类型", "Kind"), 13.0, .medium, .start, theme.Palette.textPrimary());
        const kind_lbl = core.locale.sourceKindDirLabel(st.lang, st.src_kind_idx);
        ui.label(.{ .x = col_x + 410, .y = c2 + 72, .w = 130, .h = 20 }, kind_lbl, 13.0, .regular, .end, theme.Palette.textPrimary());
        ui.icon(.chevron_down, .{ .x = col_x + 548, .y = c2 + 76, .w = 12, .h = 12 }, if (st.open_dropdown == ID_SET_SRC_KIND) st.pal.accent(1.0) else theme.Palette.textMuted());
        ui.registerHit(ID_SET_SRC_KIND, "dropdown", st.t("类型", "Kind"), r_kind);
        if (st.open_dropdown == ID_SET_SRC_KIND) syncDropdownAnchor(ui, st, .{ .x = col_x + 356, .y = c2 + 65, .w = 206, .h = 34 });
        ui.label(.{ .x = col_x + 14, .y = c2 + 119, .w = 240, .h = 20 }, st.t("来源操作", "Source actions"), 13.0, .medium, .start, theme.Palette.textPrimary());
        ui.label(.{ .x = col_x + 14, .y = c2 + 141, .w = 360, .h = 16 }, st.t("添加后自动保存配置并扫描媒体目录", "Automatically saves config and scans after adding"), 11.0, .regular, .start, theme.Palette.textMuted());
        ui.button(ID_SET_RESCAN, .{ .x = col_x + 392, .y = c2 + 112, .w = 82, .h = 55 }, st.t("重新扫描", "Rescan"), 8.0, false);
        ui.button(ID_SET_ADD_SRC, .{ .x = col_x + 480, .y = c2 + 112, .w = 82, .h = 55 }, st.t("添加目录", "Add Dir"), 8.0, false);
        if (st.sources.items.len == 0) {
            const sy = c2 + 168.0;
            ui.label(.{ .x = col_x + 14, .y = sy + 18, .w = col_w - 28, .h = 20 }, st.t("尚未添加任何媒体目录，请点击上方按钮添加", "No media folders configured yet — add one above"), 12.0, .regular, .start, theme.Palette.textMuted());
        } else {
            for (st.sources.items, 0..) |src, si| {
                const sy = c2 + 168.0 + @as(f32, @floatFromInt(si)) * 56.0;
                if (!ui.isVisibleY(sy, 56.0)) continue;
                if (si > 0) ui.divider(col_x, sy, col_w, 1, theme.Palette.cardDivider());
                const sk_lbl = core.locale.sourceKindLabel(st.lang, src.kind);
                ui.label(.{ .x = col_x + 14, .y = sy + 9, .w = 380, .h = 20 }, std.fs.path.basename(src.path), 13.0, .medium, .start, theme.Palette.textPrimary());
                var sb: [512]u8 = undefined;
                ui.label(.{ .x = col_x + 14, .y = sy + 31, .w = 458, .h = 16 }, std.fmt.bufPrint(&sb, "{s} · {s}", .{ sk_lbl, src.path }) catch src.path, 11.0, .regular, .start, theme.Palette.textMuted());
                const r_sref: zui.Rect = .{ .x = col_x + 488, .y = sy + 3, .w = 34, .h = 51 };
                const ref_id = ID_SET_SRC_REFRESH_BASE + @as(u32, @intCast(si));
                ui.rectBorder(r_sref, 8, st.pal.btnFill(ui.isHovered(ref_id)), theme.Palette.btnBorder(), 1.0);
                ui.icon(.refresh, .{ .x = r_sref.x + 9, .y = r_sref.y + 18, .w = 16, .h = 15 }, theme.Palette.textPrimary());
                ui.registerHit(ref_id, "icon_btn", st.t("刷新来源", "Rescan source"), r_sref);
                const r_sdel: zui.Rect = .{ .x = col_x + 528, .y = sy + 3, .w = 34, .h = 51 };
                const del_id = ID_SET_SRC_DELETE_BASE + @as(u32, @intCast(si));
                ui.rectBorder(r_sdel, 8, st.pal.btnFill(ui.isHovered(del_id)), theme.Palette.btnBorder(), 1.0);
                ui.icon(.trash, .{ .x = r_sdel.x + 9, .y = r_sdel.y + 18, .w = 16, .h = 15 }, theme.Palette.textPrimary());
                ui.registerHit(del_id, "icon_btn", st.t("删除来源", "Remove source"), r_sdel);
            }
        }
    }
    y += 59.0 + g2_h + 32.0;
    if (ui.isVisibleY(y, play_h + 36.0)) {
        ui.label(.{ .x = col_x, .y = y, .w = col_w, .h = 20 }, st.t("播放与层级", "Playback & Layer"), 14.0, .bold, .start, theme.Palette.textPrimary());
        ui.rectBorder(.{ .x = col_x, .y = y + 32, .w = col_w, .h = play_h }, 10.0, st.pal.adwCardBg(), theme.rgba(0xffffff, 0.07), 1.0);
        ui.label(.{ .x = col_x + 14, .y = y + 41, .w = 240, .h = 20 }, st.t("轮换间隔", "Slideshow interval"), 13.0, .medium, .start, theme.Palette.textPrimary());
        ui.label(.{ .x = col_x + 14, .y = y + 63, .w = 330, .h = 16 }, st.t("秒；输出自己的 interval_seconds 会覆盖这个值", "Seconds; per-output interval_seconds overrides this"), 11.0, .regular, .start, theme.Palette.textMuted());
        var ivb: [16]u8 = undefined;
        ui.label(.{ .x = col_x + 420, .y = y + 51, .w = 56, .h = 20 }, std.fmt.bufPrint(&ivb, "{d}", .{st.config.slideshow_interval_seconds}) catch "600", 13.0, .regular, .end, theme.Palette.textPrimary());
        const r_iv_dec: zui.Rect = .{ .x = col_x + 490, .y = y + 46, .w = 30, .h = 30 };
        ui.rectBorder(r_iv_dec, 15, theme.rgba(0x3a3a3d, 1.0), theme.rgba(0xffffff, 0.08), 1.0);
        ui.label(r_iv_dec, "−", 14.0, .medium, .center, theme.Palette.textPrimary());
        ui.registerHit(ID_SET_IV_DEC, "spin_dec", st.t("轮换间隔减", "Decrease interval"), r_iv_dec);
        const r_iv_inc: zui.Rect = .{ .x = col_x + 530, .y = y + 46, .w = 30, .h = 30 };
        ui.rectBorder(r_iv_inc, 15, theme.rgba(0x3a3a3d, 1.0), theme.rgba(0xffffff, 0.08), 1.0);
        ui.label(r_iv_inc, "+", 14.0, .medium, .center, theme.Palette.textPrimary());
        ui.registerHit(ID_SET_IV_INC, "spin_inc", st.t("轮换间隔加", "Increase interval"), r_iv_inc);
        ui.divider(col_x, y + 91, col_w, 1, theme.Palette.cardDivider());
        drawDropdownRow(ui, st, st.t("Wayland 层级", "Wayland layer"), core.locale.waylandLayerLabel(st.lang, st.config.display_layer), ID_SET_LAYER, col_x + 14, col_x + 356, y + 102, 206);
    }
    y += play_h + 62.0;
    const perf_y = y + 32.0;
    if (ui.isVisibleY(y, perf_h + 36.0)) {
        ui.label(.{ .x = col_x, .y = y, .w = col_w, .h = 20 }, st.t("性能", "Performance"), 14.0, .bold, .start, theme.Palette.textPrimary());
        const perf_rows = [_]struct { id: u32, title: []const u8, sub: []const u8, on: bool }{
            .{ .id = ID_SET_FULLSCREEN, .title = st.t("全屏时让路", "Pause on fullscreen"), .sub = st.t("检测到全屏窗口时自动暂停动态壁纸", "Automatically pause wallpaper when a fullscreen app is active"), .on = st.config.pause_on_fullscreen },
            .{ .id = ID_SET_MAXIMIZED, .title = st.t("最大化窗口时让路", "Pause on maximized"), .sub = st.t("有窗口最大化遮挡桌面时自动暂停动态壁纸", "Pause wallpaper while a maximized window covers the desktop"), .on = st.config.pause_on_maximized },
            .{ .id = ID_SET_DPMS, .title = st.t("熄屏时暂停", "Pause when display off"), .sub = st.t("显示器关闭时停止渲染并释放功耗", "Stop rendering while monitors are asleep to save power"), .on = st.config.pause_when_display_off },
            .{ .id = ID_SET_GAMES, .title = st.t("游戏运行时让路", "Pause while gaming"), .sub = st.t("运行游戏时自动让出显存和帧时间", "Yield VRAM and GPU time when games are running"), .on = st.config.detect_games },
            .{ .id = ID_SET_BATTERY, .title = st.t("电池供电时自动暂停", "Pause on battery"), .sub = st.t("脱离交流电后自动节省续航", "Conserve battery life when unplugged"), .on = st.config.pause_on_battery },
            .{ .id = ID_SET_CPU, .title = st.t("CPU 压力时降载", "Reduce load under CPU pressure"), .sub = st.t("系统高负载时降低动态壁纸帧率", "Lower video frame rate during high system load"), .on = st.config.reduce_load_on_cpu_pressure },
        };
        ui.rectBorder(.{ .x = col_x, .y = perf_y, .w = col_w, .h = perf_h }, 10.0, st.pal.adwCardBg(), theme.rgba(0xffffff, 0.07), 1.0);
        for (perf_rows, 0..) |pr, idx| {
            const ry = perf_y + @as(f32, @floatFromInt(idx)) * 56.0;
            if (!ui.isVisibleY(ry, 56.0)) continue;
            if (idx > 0) ui.divider(col_x, ry, col_w, 1, theme.Palette.cardDivider());
            ui.label(.{ .x = col_x + 14, .y = ry + 10, .w = 340, .h = 20 }, pr.title, 13.0, .medium, .start, theme.Palette.textPrimary());
            ui.label(.{ .x = col_x + 14, .y = ry + 32, .w = 460, .h = 16 }, pr.sub, 11.0, .regular, .start, theme.Palette.textMuted());
            ui.toggleSwitch(pr.id, col_x + 516, ry + 15, pr.on, pr.title);
        }
        const p_ex = perf_y + 6.0 * 56.0;
        ui.divider(col_x, p_ex, col_w, 1, theme.Palette.cardDivider());
        drawSettingsTextRow(ui, st, .game_procs, st.t("附加游戏特征", "Game processes"), st.games_buf[0..st.games_len], st.t("逗号分隔进程名", "Comma-separated process names"), ID_SET_GAMES_INPUT, col_x, p_ex, col_w);
        ui.divider(col_x, p_ex + 56, col_w, 1, theme.Palette.cardDivider());
        drawSettingsTextRow(ui, st, .game_ignore, st.t("排除非游戏特征", "Ignore processes"), st.ignore_buf[0..st.ignore_len], st.t("逗号分隔忽略名", "Comma-separated ignore names"), ID_SET_IGNORE_INPUT, col_x, p_ex + 56, col_w);
        ui.divider(col_x, p_ex + 112, col_w, 1, theme.Palette.cardDivider());
        var vb1: [16]u8 = undefined;
        drawSpinRow(ui, st, st.t("显存高于%", "Pause VRAM above"), std.fmt.bufPrint(&vb1, "{d}%", .{st.config.pause_when_gpu_memory_above}) catch "85%", ID_SET_VRAM_ABOVE_DEC, ID_SET_VRAM_ABOVE_INC, col_x + 14, col_x + 356, p_ex + 123, 206);
        ui.divider(col_x, p_ex + 168, col_w, 1, theme.Palette.cardDivider());
        var vb2: [16]u8 = undefined;
        drawSpinRow(ui, st, st.t("显存低于%", "Resume VRAM below"), std.fmt.bufPrint(&vb2, "{d}%", .{st.config.resume_when_gpu_memory_below}) catch "75%", ID_SET_VRAM_BELOW_DEC, ID_SET_VRAM_BELOW_INC, col_x + 14, col_x + 356, p_ex + 179, 206);
    }
    y = perf_y + perf_h + 28.0;
    const d0 = y + 30.0;
    if (ui.isVisibleY(y, decode_h + 34.0)) {
        ui.label(.{ .x = col_x, .y = y, .w = col_w, .h = 20 }, st.t("解码与 HDR", "Decode & HDR"), 14.0, .bold, .start, theme.Palette.textPrimary());
        ui.rectBorder(.{ .x = col_x, .y = d0, .w = col_w, .h = decode_h }, 10.0, st.pal.adwCardBg(), theme.rgba(0xffffff, 0.07), 1.0);
        drawDropdownRow(ui, st, st.t("硬件解码", "Hardware decode"), core.locale.hardwareDecodeLabel(st.lang, st.config.hardware_decode), ID_SET_HW_DECODE, col_x + 14, col_x + 356, d0 + 11, 206);
        ui.divider(col_x, d0 + 56, col_w, 1, theme.Palette.cardDivider());
        drawDropdownRow(ui, st, st.t("首选解码器", "Preferred decoder"), core.locale.preferredDecoderLabel(st.lang, st.config.preferred_decoder), ID_SET_PREF_DECODER, col_x + 14, col_x + 356, d0 + 67, 206);
        ui.divider(col_x, d0 + 112, col_w, 1, theme.Palette.cardDivider());
        drawDropdownRow(ui, st, st.t("RGB策略", "RGB strategy"), core.locale.dmabufRgbLabel(st.lang, st.config.video_dmabuf_rgb), ID_SET_DMABUF_RGB, col_x + 14, col_x + 356, d0 + 123, 206);
        ui.divider(col_x, d0 + 168, col_w, 1, theme.Palette.cardDivider());
        drawDropdownRow(ui, st, st.t("VA-API 节点", "VA-API node"), st.vaapiCurrentLabel(), ID_SET_VAAPI_NODE, col_x + 14, col_x + 356, d0 + 179, 206);
        ui.divider(col_x, d0 + 224, col_w, 1, theme.Palette.cardDivider());
        drawDropdownRow(ui, st, st.t("HDR映射", "HDR tonemap"), core.locale.hdrTonemapLabel(st.lang, st.config.hdr_tonemap), ID_SET_TONEMAP, col_x + 14, col_x + 356, d0 + 235, 206);
        ui.divider(col_x, d0 + 280, col_w, 1, theme.Palette.cardDivider());
        var nb_pk: [16]u8 = undefined;
        drawSpinRow(ui, st, st.t("峰值亮度", "Peak luminance"), std.fmt.bufPrint(&nb_pk, "{d} nit", .{st.config.hdr_peak_nits}) catch "1000", ID_SET_PEAK_DEC, ID_SET_PEAK_INC, col_x + 14, col_x + 356, d0 + 291, 206);
        ui.divider(col_x, d0 + 336, col_w, 1, theme.Palette.cardDivider());
        drawDropdownRow(ui, st, st.t("转码编码", "Transcode encoder"), core.locale.transcodeEncoderLabel(st.lang, st.config.transcode_encoder), ID_SET_ENCODER, col_x + 14, col_x + 356, d0 + 347, 206);
    }
    const g6_y = d0 + decode_h + 28.0;
    if (ui.isVisibleY(g6_y, desktop_h + 36.0)) {
        ui.label(.{ .x = col_x, .y = g6_y, .w = col_w, .h = 20 }, st.t("界面与桌面集成", "Interface & Desktop"), 14.0, .bold, .start, theme.Palette.textPrimary());
        ui.rectBorder(.{ .x = col_x, .y = g6_y + 30, .w = col_w, .h = desktop_h }, 10.0, st.pal.adwCardBg(), theme.rgba(0xffffff, 0.07), 1.0);
        drawDropdownRow(ui, st, st.t("界面语言", "Interface language"), st.lang_pref.label(st.lang), ID_SET_LOCALE, col_x + 14, col_x + 356, g6_y + 42, 206);
        var dy6 = g6_y + 88.0;
        if (is_user) {
            ui.divider(col_x, dy6, col_w, 1, theme.Palette.cardDivider());
            ui.label(.{ .x = col_x + 14, .y = dy6 + 10, .w = 340, .h = 20 }, st.t("开机自启", "Launch at login"), 13.0, .medium, .start, theme.Palette.textPrimary());
            ui.label(.{ .x = col_x + 14, .y = dy6 + 32, .w = 420, .h = 16 }, st.t("登录桌面后自动启动流光控制面板", "Open Liuguang control panel automatically after login"), 11.0, .regular, .start, theme.Palette.textMuted());
            ui.toggleSwitch(ID_SET_AUTOSTART, col_x + 516, dy6 + 16, st.autostart_enabled, st.t("开机自启", "Launch at login"));
            dy6 += 58.0;
        }
        ui.divider(col_x, dy6, col_w, 1, theme.Palette.cardDivider());
        ui.label(.{ .x = col_x + 14, .y = dy6 + 10, .w = 340, .h = 20 }, st.t("毛玻璃效果", "Frosted glass"), 13.0, .medium, .start, theme.Palette.textPrimary());
        ui.label(.{ .x = col_x + 14, .y = dy6 + 32, .w = 440, .h = 16 }, st.t("启用半透明窗口背景与 Wayland 合成器毛玻璃模糊", "Enable translucent window backdrop with Wayland compositor blur"), 11.0, .regular, .start, theme.Palette.textMuted());
        ui.toggleSwitch(ID_SET_FROSTED_GLASS, col_x + 516, dy6 + 16, st.prefs.frosted_glass, st.t("毛玻璃效果", "Frosted glass"));
        dy6 += 58.0;
        ui.divider(col_x, dy6, col_w, 1, theme.Palette.cardDivider());
        ui.label(.{ .x = col_x + 14, .y = dy6 + 10, .w = 340, .h = 20 }, st.t("液态玻璃材质", "Liquid Glass material"), 13.0, .medium, .start, theme.Palette.textPrimary());
        ui.label(.{ .x = col_x + 14, .y = dy6 + 32, .w = 440, .h = 16 }, st.t("浮动胶囊、分组药丸与弹出层的实时 Vulkan 光学折射玻璃", "Real-time Vulkan refractive optical glass on floating bars & overlays"), 11.0, .regular, .start, theme.Palette.textMuted());
        ui.toggleSwitch(ID_SET_LIQUID_GLASS, col_x + 516, dy6 + 16, st.prefs.liquid_glass, st.t("液态玻璃材质", "Liquid Glass material"));
        dy6 += 58.0;
        ui.divider(col_x, dy6, col_w, 1, theme.Palette.cardDivider());
        ui.label(.{ .x = col_x + 14, .y = dy6 + 10, .w = 340, .h = 20 }, st.t("界面动画", "Interface animations"), 13.0, .medium, .start, theme.Palette.textPrimary());
        ui.label(.{ .x = col_x + 14, .y = dy6 + 32, .w = 440, .h = 16 }, st.t("页面转场与卡片入场动画", "Page transitions and card entrance animations"), 11.0, .regular, .start, theme.Palette.textMuted());
        ui.toggleSwitch(ID_SET_ANIMATIONS, col_x + 516, dy6 + 16, st.prefs.animations, st.t("界面动画", "Interface animations"));
    }
    const g7_y = g6_y + desktop_h + 58.0;
    if (ui.isVisibleY(g7_y, 96.0)) {
        ui.label(.{ .x = col_x, .y = g7_y, .w = col_w, .h = 20 }, st.t("其他", "Other"), 14.0, .bold, .start, theme.Palette.textPrimary());
        ui.rectBorder(.{ .x = col_x, .y = g7_y + 30, .w = col_w, .h = 58 }, 10.0, st.pal.adwCardBg(), theme.rgba(0xffffff, 0.07), 1.0);
        ui.label(.{ .x = col_x + 14, .y = g7_y + 49, .w = 240, .h = 20 }, st.t("版本 " ++ core.version, "Version " ++ core.version), 13.0, .medium, .start, theme.Palette.textPrimary());
        ui.button(ID_SET_ABOUT, .{ .x = col_x + 468, .y = g7_y + 41, .w = 94, .h = 36 }, st.t("关于流光", "About"), 8.0, false);
    }
    ui.popScroll(spec.base);
    ui.drawScrollbar(.settings, sc, st.scrollbar_drag_slot == .settings);
}

fn buildAboutPage(ui: *Ui, st: *AppState, cx: f32, cw: f32, h: f32, now_ns: u64) void {
    const avp: zui.Rect = .{ .x = cx, .y = 49, .w = cw, .h = @max(120.0, h - 49.0) };
    const sc = st.scrollPtr(.about);
    const spec = sc.prepareBuild(avp, 730.0, now_ns);
    ui.pushScroll(.about, avp, 0, spec);
    const mid_x = cx + cw * 0.5;
    const icon_r: zui.Rect = .{ .x = mid_x - 42, .y = 80, .w = 82, .h = 82 };
    if (!ui.picture("app:liuguang-icon", icon_r, .contain, 18)) {
        ui.rectBorder(icon_r, 20, st.pal.accentBg(0.28), st.pal.accent(0.8), 2.0);
        ui.icon(.play, .{ .x = icon_r.x + 25, .y = icon_r.y + 23, .w = 34, .h = 36 }, theme.rgba(0xffffff, 0.95));
    }
    ui.label(.{ .x = mid_x - 160, .y = 182, .w = 320, .h = 34 }, st.t("流光", "Liuguang"), 24.0, .bold, .center, theme.Palette.textPrimary());
    ui.label(.{ .x = mid_x - 280, .y = 230, .w = 560, .h = 20 }, st.t("动态壁纸：Wayland 背景层 + 解码/转换都在守护进程里", "Live Wallpaper: Wayland layer-shell & zero-copy decode run in the daemon"), 12.0, .regular, .center, theme.Palette.textMuted());
    const card_w: f32 = 753.0;
    const card_x = mid_x - card_w * 0.5;
    const card_y: f32 = 262.0;
    ui.rectBorder(.{ .x = card_x, .y = card_y, .w = card_w, .h = 343 }, 10.0, st.pal.adwCardBg(), theme.rgba(0xffffff, 0.07), 1.0);
    const rows = [_][2][]const u8{
        .{ st.t("界面版本", "UI Version"), core.version ++ " (ZUI 0.1.2 + zui-kit 0.1.0 / Vulkan 1.3)" },
        .{ st.t("构建", "Build"), st.t("Zig 0.17.1 ReleaseFast · 零拷贝架构", "Zig 0.17.1 ReleaseFast · Zero-copy architecture") },
        .{ st.t("仓库", "Repository"), "https://github.com/suluoMISS/liuguang" },
        .{ st.t("运行时", "Runtime"), if (st.persona == .user) st.t("用户桌面会话（user）", "User desktop session (user)") else st.t("系统服务（system）", "System service (system)") },
        .{ st.t("解码器", "Decoder"), if (st.decoder_str.len > 0) st.decoder_str else "vulkan:zero-copy(dmabuf-nv12)" },
        .{ st.t("配置目录", "Config file"), st.config_path },
        .{ st.t("控制套接字", "Control socket"), st.socket_path },
        .{ st.t("界面偏好", "Preferences"), st.prefs_path },
    };
    for (rows, 0..) |row, idx| {
        const ry = card_y + @as(f32, @floatFromInt(idx)) * 43.0;
        if (idx > 0) ui.divider(card_x, ry, card_w, 1, theme.Palette.cardDivider());
        ui.label(.{ .x = card_x + 13, .y = ry, .w = 110, .h = 42 }, row[0], 12.5, .medium, .start, theme.Palette.textMuted());
        const val_sz: f32 = if (idx >= 5) 11.0 else 12.5;
        ui.label(.{ .x = card_x + 126, .y = ry, .w = card_w - 134, .h = 42 }, row[1], val_sz, .regular, .start, theme.Palette.textPrimary());
    }
    ui.label(.{ .x = mid_x - 280, .y = 618, .w = 560, .h = 18 }, st.t("图形界面只做显示和控制，不直接解码或渲染壁纸。", "The GUI handles browsing and control only; decoding and rendering stay in the daemon."), 11.5, .regular, .center, theme.Palette.textMuted());
    ui.label(.{ .x = mid_x - 280, .y = 636, .w = 560, .h = 18 }, st.t("关闭本窗口不会中断后台动态壁纸播放。", "Closing this window will not interrupt live wallpaper playback."), 11.5, .regular, .center, theme.Palette.textDim());
    ui.button(ID_ABOUT_SHORTCUTS, .{ .x = mid_x - 106, .y = 665, .w = 126, .h = 34 }, st.t("快捷键（F1）", "Shortcuts (F1)"), 5.0, false);
    const r_abt: zui.Rect = .{ .x = mid_x + 28, .y = 665, .w = 80, .h = 34 };
    ui.rectBorder(r_abt, 17.0, st.pal.accentBg(0.20), st.pal.accent(0.55), 1.0);
    ui.label(r_abt, st.t("关于窗口", "About"), 12.0, .medium, .center, st.pal.accent(1.0));
    ui.registerHit(ID_ABOUT_DIALOG, "pill_button", st.t("关于窗口", "About dialog"), r_abt);
    ui.popScroll(spec.base);
    ui.drawScrollbar(.about, sc, st.scrollbar_drag_slot == .about);
}

fn buildTelemetryPopover(ui: *Ui, st: *AppState, cx: f32, now_ns: u64) void {
    const start_ns = layerStart(st, .telemetry, true, now_ns);
    if (st.prefs.animations) ui.scene.push(TELEMETRY_TAG, .{ .exit = exitFade(140) });
    defer if (st.prefs.animations) {
        ui.scene.pop();
        overlayEnter(ui, st, TELEMETRY_TAG, start_ns, 0, -6, 190);
    };
    const r: zui.Rect = .{ .x = cx + 130, .y = 48, .w = 310, .h = 166 };
    ui.registerHit(ID_MODAL_BACKDROP, "popover", "telemetry", r);
    ui.scene.item(0, .{ .shadow = .{ .rect = r, .radii = @splat(10), .shadow = .{ .color = theme.rgba(0x000000, 0.5), .offset = .{ 0, 8 }, .blur = 20, .spread = 0 } } });
    ui.liquidGlass(r, 10, theme.rgba(0x141724, 0.34), 0.34, 0.0, theme.rgba(0xffffff, 0.16));
    ui.label(.{ .x = r.x + 14, .y = r.y + 10, .w = r.w - 28, .h = 20 }, st.t("播放状态与性能", "Playback & Performance"), 13.0, .bold, .start, theme.Palette.textPrimary());
    ui.divider(r.x + 12, r.y + 36, r.w - 24, 1, theme.Palette.divider());
    var b1: [96]u8 = undefined;
    const t1 = if (st.lang == .zh)
        std.fmt.bufPrint(&b1, "帧率 {d:.1} fps · CPU {d:.1}%", .{ st.fps, st.cpu_pct }) catch ""
    else
        std.fmt.bufPrint(&b1, "FPS {d:.1} · CPU {d:.1}%", .{ st.fps, st.cpu_pct }) catch "";
    ui.label(.{ .x = r.x + 14, .y = r.y + 44, .w = r.w - 28, .h = 20 }, t1, 12.0, .regular, .start, theme.Palette.textPrimary());
    var b2: [96]u8 = undefined;
    const t2 = if (st.lang == .zh)
        std.fmt.bufPrint(&b2, "守护进程内存 {d:.1} MB", .{@as(f64, @floatFromInt(st.rss_bytes)) / (1024.0 * 1024.0)}) catch ""
    else
        std.fmt.bufPrint(&b2, "Daemon memory {d:.1} MB", .{@as(f64, @floatFromInt(st.rss_bytes)) / (1024.0 * 1024.0)}) catch "";
    ui.label(.{ .x = r.x + 14, .y = r.y + 68, .w = r.w - 28, .h = 20 }, t2, 12.0, .regular, .start, theme.Palette.textMuted());
    var b3: [96]u8 = undefined;
    const t3 = if (st.lang == .zh)
        std.fmt.bufPrint(&b3, "缓存 缩略图 {d:.1} MB · 转码 {d:.1} MB", .{
            @as(f64, @floatFromInt(st.thumb_disk_bytes)) / (1024.0 * 1024.0), @as(f64, @floatFromInt(st.transcode_disk_bytes)) / (1024.0 * 1024.0),
        }) catch ""
    else
        std.fmt.bufPrint(&b3, "Cache: Thumbs {d:.1} MB · Transcode {d:.1} MB", .{
            @as(f64, @floatFromInt(st.thumb_disk_bytes)) / (1024.0 * 1024.0), @as(f64, @floatFromInt(st.transcode_disk_bytes)) / (1024.0 * 1024.0),
        }) catch "";
    ui.label(.{ .x = r.x + 14, .y = r.y + 92, .w = r.w - 28, .h = 20 }, t3, 11.5, .regular, .start, theme.Palette.textMuted());
    ui.label(.{ .x = r.x + 14, .y = r.y + 118, .w = r.w - 28, .h = 20 }, if (st.pal.frosted) st.t("外观：Wayland 毛玻璃（已开启）", "Look: Wayland frosted glass (On)") else st.t("外观：曜晶深色（不透明）", "Look: Obsidian dark (Opaque)"), 11.5, .regular, .start, st.pal.accent(1.0));
    ui.label(.{ .x = r.x + 14, .y = r.y + 138, .w = r.w - 28, .h = 18 }, if (st.prefs.liquid_glass) st.t("材质：zui-kit 液态玻璃折射（已开启）", "Material: zui-kit Liquid Glass (On)") else st.t("材质：纯色平面回退", "Material: Solid fallback (Off)"), 11.0, .regular, .start, theme.Palette.textMuted());
}

fn buildDropdownPopover(ui: *Ui, st: *AppState, w: f32, h: f32, now_ns: u64) void {
    var labels: [16][]const u8 = undefined;
    var count: usize = 0;
    var selected: usize = 0;
    switch (st.open_dropdown) {
        ID_SET_LOCALE => {
            for (core.locale.Pref.ALL, 0..) |lp, i| labels[i] = lp.label(st.lang);
            count = core.locale.Pref.ALL.len;
            selected = @backingInt(st.lang_pref);
        },
        ID_SET_LAYER => {
            const opts = [_][]const u8{ "bottom", "background" };
            for (opts, 0..) |o, i| {
                labels[i] = core.locale.waylandLayerLabel(st.lang, o);
                if (std.ascii.eqlIgnoreCase(st.config.display_layer, o)) selected = i;
            }
            count = opts.len;
        },
        ID_SET_VAAPI_NODE => {
            const n = @min(labels.len, st.vaapiOptionCount());
            for (0..n) |i| {
                labels[i] = st.vaapiOptionLabel(i);
                if (std.ascii.eqlIgnoreCase(st.config.video_vaapi, st.vaapiOptionValue(i))) selected = i;
            }
            count = n;
        },
        ID_SET_HW_DECODE => {
            const opts = [_][]const u8{ "auto", "required", "off" };
            for (opts, 0..) |o, i| {
                labels[i] = core.locale.hardwareDecodeLabel(st.lang, o);
                if (std.mem.eql(u8, st.config.hardware_decode, o) or (std.mem.eql(u8, o, "off") and std.mem.eql(u8, st.config.hardware_decode, "disabled"))) selected = i;
            }
            count = opts.len;
        },
        ID_SET_PREF_DECODER => {
            const opts = [_][]const u8{ "auto", "vulkan", "vaapi", "software" };
            for (opts, 0..) |o, i| {
                labels[i] = core.locale.preferredDecoderLabel(st.lang, o);
                if (std.mem.eql(u8, st.config.preferred_decoder, o)) selected = i;
            }
            count = opts.len;
        },
        ID_SET_DMABUF_RGB => {
            const opts = [_][]const u8{ "auto", "always", "never" };
            for (opts, 0..) |o, i| {
                labels[i] = core.locale.dmabufRgbLabel(st.lang, o);
                if (std.mem.eql(u8, st.config.video_dmabuf_rgb, o)) selected = i;
            }
            count = opts.len;
        },
        ID_SET_TONEMAP => {
            const opts = [_][]const u8{ "auto", "hable", "mobius", "reinhard", "none" };
            for (opts, 0..) |o, i| {
                labels[i] = core.locale.hdrTonemapLabel(st.lang, o);
                if (std.mem.eql(u8, st.config.hdr_tonemap, o)) selected = i;
            }
            count = opts.len;
        },
        ID_SET_ENCODER => {
            const opts = [_][]const u8{ "auto", "gpu", "cpu" };
            for (opts, 0..) |o, i| {
                labels[i] = core.locale.transcodeEncoderLabel(st.lang, o);
                if (std.mem.eql(u8, st.config.transcode_encoder, o)) selected = i;
            }
            count = opts.len;
        },
        ID_SET_SRC_KIND => {
            for (0..3) |i| labels[i] = core.locale.sourceKindDirLabel(st.lang, @intCast(i));
            count = 3;
            selected = @min(st.src_kind_idx, 2);
        },
        ID_LIB_SORT => {
            const opts = [_][]const u8{ "name", "size", "mtime", "resolution", "fps" };
            for (opts, 0..) |o, i| {
                labels[i] = core.locale.sortLabel(st.lang, o);
                if (std.mem.eql(u8, st.prefs.sort, o)) selected = i;
            }
            count = opts.len;
        },
        ID_LIB_FILTER => {
            const opts = [_][]const u8{ "all", "image", "video", "1080p", "1440p", "2160p", "4320p", "fav" };
            for (opts, 0..) |o, i| {
                labels[i] = core.locale.filterLabel(st.lang, o);
                if (std.mem.eql(u8, st.prefs.filter, o)) selected = i;
            }
            count = opts.len;
        },
        ID_DET_OUTPUT => {
            labels[0] = st.t("全部输出", "All outputs");
            count = 1;
            const out_n = st.connectedOutputCount();
            for (0..out_n) |oi| {
                if (count >= labels.len) break;
                if (st.connectedOutputNameAt(oi)) |nm| {
                    labels[count] = nm;
                    count += 1;
                }
            }
            selected = if (st.active_output_idx < count) st.active_output_idx else 0;
        },
        ID_DET_FIT => {
            const modes = [_]core.config.FitMode{ .cover, .contain, .stretch, .center };
            for (modes, 0..) |m, i| {
                labels[i] = core.locale.fitLabel(st.lang, m);
                if (st.fit == m) selected = i;
            }
            count = modes.len;
        },
        ID_DET_ROT => {
            const rots = [_]core.config.Rotation{ .r0, .r90, .r180, .r270 };
            const txts = [_][]const u8{ "0°", "90°", "180°", "270°" };
            for (rots, 0..) |r, i| {
                labels[i] = txts[i];
                if (st.rotation == r) selected = i;
            }
            count = rots.len;
        },
        ID_PL_MODE => {
            labels[0] = st.t("顺序播放", "Sequential");
            labels[1] = st.t("随机播放", "Shuffle");
            count = 2;
            if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
                const o = st.playlists.items[pi].order;
                selected = if (std.mem.eql(u8, o, "random") or std.mem.eql(u8, o, "shuffle")) 1 else 0;
            };
        },
        ID_PL_VID_END => {
            labels[0] = st.t("播完切下一个", "Advance to next");
            labels[1] = st.t("单曲循环", "Loop video");
            count = 2;
            if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
                selected = if (std.mem.eql(u8, st.playlists.items[pi].video_end, "loop")) 1 else 0;
            };
        },
        ID_PL_OUTPUT => {
            labels[0] = st.t("不绑定（跟随默认）", "Unbound (default)");
            count = 1;
            const cur = if (st.selected_playlist_idx) |pi| (if (pi < st.playlists.items.len) st.playlists.items[pi].output else null) else null;
            const out_n = st.connectedOutputCount();
            for (0..out_n) |oi| {
                if (count >= labels.len) break;
                if (st.connectedOutputNameAt(oi)) |nm| {
                    labels[count] = nm;
                    if (cur) |co| if (std.mem.eql(u8, co, nm)) {
                        selected = count;
                    };
                    count += 1;
                }
            }
        },
        else => return,
    }
    if (count == 0) return;
    const start_ns = layerStart(st, .dropdown, true, now_ns);
    if (st.prefs.animations) ui.scene.push(DROPDOWN_TAG, .{ .exit = exitFade(120) });
    ui.registerHit(ID_MODAL_BACKDROP, "scrim", st.t("关闭下拉菜单", "Close dropdown"), .{ .x = 0, .y = 0, .w = w, .h = h });
    const row_h: f32 = 32.0;
    const mw: f32 = @min(w - 16.0, @max(st.dd_w, 168.0));
    const mh: f32 = @as(f32, @floatFromInt(count)) * row_h + 12.0;
    const mx = std.math.clamp(st.dd_x, 8.0, @max(8.0, w - mw - 8.0));
    const below_y = st.dd_y + st.dd_h + 4.0;
    const above_y = st.dd_y - mh - 4.0;
    const my = if (below_y + mh <= h - 8.0 or above_y < 8.0)
        std.math.clamp(below_y, 8.0, @max(8.0, h - mh - 8.0))
    else
        above_y;
    const r: zui.Rect = .{ .x = mx, .y = my, .w = mw, .h = mh };
    defer if (st.prefs.animations) {
        ui.scene.pop();
        overlayEnter(ui, st, DROPDOWN_TAG, start_ns, 0, if (my == above_y) 6 else -6, 180);
    };
    ui.scene.item(0, .{ .shadow = .{ .rect = r, .radii = @splat(10), .shadow = .{ .color = theme.rgba(0x000000, 0.55), .offset = .{ 0, 8 }, .blur = 22, .spread = 0 } } });
    ui.liquidGlass(r, 10, theme.rgba(0x141726, 0.36), 0.32, 0.0, theme.rgba(0xffffff, 0.16));
    for (0..count) |i| {
        const item_id = ID_DD_ITEM_BASE + @as(u32, @intCast(i));
        const er: zui.Rect = .{ .x = mx + 6.0, .y = my + 6.0 + @as(f32, @floatFromInt(i)) * row_h, .w = mw - 12.0, .h = row_h - 2.0 };
        const is_sel = i == selected;
        const hov = ui.isHovered(item_id);
        if (hov) {
            ui.rectFill(er, 6, st.pal.accentBg(0.32));
        } else if (is_sel) {
            ui.rectFill(er, 6, st.pal.accentBg(0.18));
        }
        ui.label(.{ .x = er.x + 10.0, .y = er.y, .w = er.w - 34.0, .h = er.h }, labels[i], 12.5, if (is_sel) .bold else .regular, .start, if (is_sel) st.pal.accent(1.0) else theme.Palette.textPrimary());
        if (is_sel) {
            ui.label(.{ .x = er.x + er.w - 24.0, .y = er.y, .w = 18.0, .h = er.h }, "✓", 12.0, .bold, .center, st.pal.accent(1.0));
        }
        ui.registerHit(item_id, "dropdown_item", labels[i], er);
    }
}

fn buildContextMenu(ui: *Ui, st: *AppState, w: f32, h: f32, now_ns: u64) void {
    const idx = st.ctx_menu_idx orelse return;
    if (idx >= st.media.items.len) return;
    const start_ns = layerStart(st, .context_menu, true, now_ns);
    if (st.prefs.animations) ui.scene.push(CONTEXT_TAG, .{ .exit = exitFade(120) });
    defer if (st.prefs.animations) {
        ui.scene.pop();
        overlayEnter(ui, st, CONTEXT_TAG, start_ns, 0, -4, 180);
    };
    const item = &st.media.items[idx];
    ui.registerHit(ID_MODAL_BACKDROP, "scrim", st.t("关闭菜单", "Close menu"), .{ .x = 0, .y = 0, .w = w, .h = h });
    const mw: f32 = 224;
    const mh: f32 = 204;
    const mx = std.math.clamp(st.ctx_menu_x, 8, w - mw - 8);
    const my = std.math.clamp(st.ctx_menu_y, 8, h - mh - 8);
    const r: zui.Rect = .{ .x = mx, .y = my, .w = mw, .h = mh };
    ui.scene.item(0, .{ .shadow = .{ .rect = r, .radii = @splat(10), .shadow = .{ .color = theme.rgba(0x000000, 0.55), .offset = .{ 0, 8 }, .blur = 22, .spread = 0 } } });
    ui.liquidGlass(r, 10, theme.rgba(0x141726, 0.36), 0.32, 0.0, theme.rgba(0xffffff, 0.16));
    const entries = [_]struct { id: u32, txt: []const u8 }{
        .{ .id = ID_CTX_APPLY, .txt = st.t("应用壁纸", "Apply wallpaper") },
        .{ .id = ID_CTX_PIN, .txt = st.t("只放这一项（锁定）", "Pin this wallpaper") },
        .{ .id = ID_CTX_PREPARE, .txt = st.t("准备（后台转码）", "Prepare (transcode)") },
        .{ .id = ID_CTX_FAV, .txt = if (st.isFavorite(item.id)) st.t("取消收藏", "Remove favorite") else st.t("加入收藏", "Add to favorites") },
        .{ .id = ID_CTX_OPEN_DIR, .txt = st.t("在文件管理器中显示", "Show in file manager") },
        .{ .id = ID_CTX_DELETE, .txt = st.t("从库中移除（不删文件）", "Remove from library (keep file)") },
    };
    for (entries, 0..) |e, i| {
        const er: zui.Rect = .{ .x = mx + 6, .y = my + 6 + @as(f32, @floatFromInt(i)) * 32.0, .w = mw - 12, .h = 30 };
        if (ui.isHovered(e.id)) ui.rectFill(er, 6, st.pal.accentBg(0.28));
        ui.label(.{ .x = er.x + 10, .y = er.y, .w = er.w - 20, .h = er.h }, e.txt, 12.0, .medium, .start, if (e.id == ID_CTX_DELETE) theme.rgba(0xff9aa5, 1.0) else theme.Palette.textPrimary());
        ui.registerHit(e.id, "menu_item", e.txt, er);
    }
}

fn buildNoticeBar(ui: *Ui, st: *AppState, cx: f32, cw: f32, h: f32, now_ns: u64) void {
    const start_ns = layerStart(st, .notice, true, now_ns);
    if (st.prefs.animations) ui.scene.push(NOTICE_TAG, .{ .exit = exitFade(150) });
    defer if (st.prefs.animations) {
        ui.scene.pop();
        overlayEnter(ui, st, NOTICE_TAG, start_ns, 0, 10, 220);
    };
    const r: zui.Rect = .{ .x = cx, .y = h - 42, .w = cw, .h = 42 };
    ui.rectFill(r, 0, theme.rgba(0x28131a, 0.94));
    ui.divider(cx, h - 42, cw, 1, theme.rgba(0xe05561, 0.45));
    if (st.error_notice_len > 0) {
        ui.label(.{ .x = cx + 16, .y = h - 42, .w = cw - 68, .h = 42 }, st.errorNotice(), 12.0, .medium, .start, theme.rgba(0xffb3bd, 1.0));
    } else {
        const msg = st.t("后台壁纸服务尚未运行，可前往「设置 → 后台壁纸服务」启动。", "Background wallpaper service is not running. Start it in Settings -> Background Service.");
        ui.label(.{ .x = cx + 16, .y = h - 42, .w = cw - 260, .h = 42 }, msg, 12.0, .medium, .start, theme.rgba(0xffb3bd, 1.0));
        const act_lbl = if (!st.daemon_online and st.persona == .user) st.t("一键启动并启用服务", "Start & Enable Service") else st.t("前往设置", "Open Settings");
        ui.primaryButton(ID_NOTICE_ACTION, .{ .x = cx + cw - 224, .y = h - 35, .w = 176, .h = 28 }, act_lbl, 6);
    }
    const cr: zui.Rect = .{ .x = cx + cw - 38, .y = h - 34, .w = 26, .h = 26 };
    ui.rectFill(cr, 13, theme.rgba(0xffffff, 0.10));
    ui.icon(.close, .{ .x = cr.x + 7, .y = cr.y + 7, .w = 12, .h = 12 }, theme.Palette.textPrimary());
    ui.registerHit(ID_NOTICE_CLOSE, "icon_btn", st.t("关闭提示", "Dismiss"), cr);
}

fn buildConfirmDeletePlaylistModal(ui: *Ui, st: *AppState, w: f32, h: f32, now_ns: u64) void {
    const enter_ns = modalBegin(ui, st, .confirm, w, h, now_ns, st.t("取消删除", "Cancel delete"));
    defer modalEnd(ui, st, .confirm, enter_ns);
    const mw: f32 = 380;
    const mh: f32 = 176;
    const mx = (w - mw) * 0.5;
    const my = (h - mh) * 0.5;
    const modal: zui.Rect = .{ .x = mx, .y = my, .w = mw, .h = mh };
    ui.registerHit(ID_MODAL_BACKDROP, "modal", st.t("删除确认", "Confirm delete"), modal);
    ui.scene.item(0, .{ .shadow = .{ .rect = modal, .radii = @splat(14), .shadow = .{ .color = theme.rgba(0x000000, 0.6), .offset = .{ 0, 14 }, .blur = 32, .spread = 0 } } });
    ui.liquidGlass(modal, 14, theme.rgba(0x161924, 0.40), 0.35, 0.0, theme.rgba(0xe05561, 0.42));
    ui.label(.{ .x = mx + 22, .y = my + 20, .w = mw - 44, .h = 24 }, st.t("删除播放列表？", "Delete playlist?"), 16.5, .bold, .start, theme.Palette.textPrimary());
    const pl_name = if (st.selected_playlist_idx) |pi| (if (pi < st.playlists.items.len) st.playlists.items[pi].name else "") else "";
    var mbuf: [192]u8 = undefined;
    const msg = if (st.lang == .zh)
        std.fmt.bufPrint(&mbuf, "确定要删除「{s}」吗？源文件不会被删除。", .{pl_name}) catch "确定要删除该播放列表吗？"
    else
        std.fmt.bufPrint(&mbuf, "Delete \"{s}\"? Source media files will not be deleted.", .{pl_name}) catch "Delete this playlist?";
    drawWrappedLines(ui, .{ .x = mx + 22, .y = my + 54, .w = mw - 44, .h = 44 }, msg, 12.5, 18.0, 2, theme.Palette.textMuted());
    ui.button(ID_MODAL_CLOSE, .{ .x = mx + mw - 196, .y = my + mh - 52, .w = 82, .h = 34 }, st.t("取消", "Cancel"), 8, false);
    const del_r: zui.Rect = .{ .x = mx + mw - 104, .y = my + mh - 52, .w = 82, .h = 34 };
    ui.rectBorder(del_r, 8, theme.rgba(0xd94452, if (ui.isHovered(ID_PL_CONFIRM_DELETE)) 0.96 else 0.85), theme.rgba(0xff8e99, 0.55), 1.0);
    ui.label(del_r, st.t("删除", "Delete"), 13.0, .bold, .center, theme.rgba(0xffffff, 1.0));
    ui.registerHit(ID_PL_CONFIRM_DELETE, "danger_button", st.t("确认删除", "Confirm delete"), del_r);
}

fn buildAboutModal(ui: *Ui, st: *AppState, w: f32, h: f32, now_ns: u64) void {
    const enter_ns = modalBegin(ui, st, .about, w, h, now_ns, st.t("关闭关于", "Close about"));
    defer modalEnd(ui, st, .about, enter_ns);
    const mw: f32 = 430;
    const mh: f32 = 340;
    const mx = (w - mw) * 0.5;
    const my = (h - mh) * 0.5;
    const modal: zui.Rect = .{ .x = mx, .y = my, .w = mw, .h = mh };
    ui.registerHit(ID_MODAL_BACKDROP, "modal", st.t("关于窗口", "About"), modal);
    ui.scene.item(0, .{ .shadow = .{ .rect = modal, .radii = @splat(14), .shadow = .{ .color = theme.rgba(0x000000, 0.6), .offset = .{ 0, 14 }, .blur = 32, .spread = 0 } } });
    ui.liquidGlass(modal, 14, theme.rgba(0x161924, 0.40), 0.35, 0.0, theme.rgba(0xffffff, 0.16));
    _ = ui.picture("app:liuguang-icon", .{ .x = mx + mw * 0.5 - 36, .y = my + 28, .w = 72, .h = 72 }, .contain, 16);
    ui.label(.{ .x = mx, .y = my + 112, .w = mw, .h = 28 }, st.t("流光 Liuguang", "Liuguang"), 20.0, .bold, .center, theme.Palette.textPrimary());
    ui.label(.{ .x = mx, .y = my + 144, .w = mw, .h = 20 }, st.t("版本 " ++ core.version ++ " · ZUI 0.1.2 + zui-kit 0.1.0 · Vulkan 1.3", "Version " ++ core.version ++ " · ZUI 0.1.2 + zui-kit 0.1.0 · Vulkan 1.3"), 11.5, .regular, .center, theme.Palette.textMuted());
    ui.label(.{ .x = mx + 24, .y = my + 182, .w = mw - 48, .h = 20 }, st.t("零拷贝 Wayland 动态壁纸引擎与控制面板", "Zero-copy Wayland live wallpaper engine & control panel"), 12.5, .regular, .center, theme.Palette.textPrimary());
    ui.label(.{ .x = mx + 24, .y = my + 210, .w = mw - 48, .h = 18 }, "MIT License · https://github.com/suluoMISS/liuguang", 11.5, .regular, .center, st.pal.accent(1.0));
    ui.button(ID_MODAL_CLOSE, .{ .x = mx + mw * 0.5 - 52, .y = my + mh - 54, .w = 104, .h = 34 }, st.t("关闭", "Close"), 8, false);
}

fn drawSettingsTextRow(ui: *Ui, st: *AppState, field: state_mod.FocusedField, title: []const u8, val: []const u8, ph: []const u8, id: u32, col_x: f32, ry: f32, col_w: f32) void {
    const focused = st.focused == field;
    const cx2 = col_x + 356.0;
    const cw2 = col_w - 370.0;
    ui.label(.{ .x = col_x + 14, .y = ry + 18, .w = 330, .h = 20 }, title, 13.0, .medium, .start, theme.Palette.textPrimary());
    const r: zui.Rect = .{ .x = cx2, .y = ry + 11, .w = cw2, .h = 34 };
    if (focused) st.ime_rect = .{ .x = r.x, .y = r.y + ui.offset_y, .w = r.w, .h = r.h };
    ui.rectBorder(r, 7, st.pal.inputFill(), if (focused) st.pal.accent(0.8) else theme.rgba(0xffffff, 0.08), 1.0);
    var disp_buf: [384]u8 = undefined;
    const disp = st.formatInputWithPreedit(field, val, &disp_buf);
    ui.label(.{ .x = r.x + 10, .y = r.y, .w = r.w - 20, .h = 34 }, if (disp.len > 0) disp else ph, 12.0, .regular, .start, if (disp.len > 0) theme.Palette.textPrimary() else theme.Palette.textDim());
    ui.registerHit(id, "text_input", title, r);
}

fn buildToast(ui: *Ui, st: *AppState, cx: f32, cw: f32, h: f32, msg: []const u8, now_ns: u64) void {
    const start_ns = layerStart(st, .toast, true, now_ns);
    if (st.prefs.animations) ui.scene.push(TOAST_TAG, .{ .exit = exitFade(160) });
    defer if (st.prefs.animations) {
        ui.scene.pop();
        overlayEnter(ui, st, TOAST_TAG, start_ns, 0, 12, 240);
    };
    const tw: f32 = 380;
    const r: zui.Rect = .{ .x = cx + (cw - tw) * 0.5, .y = h - 64, .w = tw, .h = 38 };
    ui.liquidGlass(r, 19, theme.rgba(0x1b2030, 0.38), 0.35, 0.0, theme.rgba(0xffffff, 0.18));
    ui.label(r, msg, 12.5, .medium, .center, theme.Palette.textPrimary());
}

fn buildShortcutsModal(ui: *Ui, st: *AppState, w: f32, h: f32, now_ns: u64) void {
    const enter_ns = modalBegin(ui, st, .shortcuts, w, h, now_ns, st.t("关闭快捷键", "Close shortcuts"));
    defer modalEnd(ui, st, .shortcuts, enter_ns);
    const mw: f32 = 520;
    const mh: f32 = 520;
    const mx = (w - mw) * 0.5;
    const my = (h - mh) * 0.5;
    const modal: zui.Rect = .{ .x = mx, .y = my, .w = mw, .h = mh };
    ui.registerHit(ID_MODAL_BACKDROP, "modal", st.t("快捷键", "Keyboard Shortcuts"), modal);
    ui.scene.item(0, .{ .shadow = .{ .rect = modal, .radii = @splat(14), .shadow = .{ .color = theme.rgba(0x000000, 0.6), .offset = .{ 0, 14 }, .blur = 32, .spread = 0 } } });
    ui.liquidGlass(modal, 14, theme.rgba(0x161924, if (st.pal.frosted) 0.34 else 0.42), 0.35, 0.0, theme.rgba(0xffffff, 0.16));
    ui.label(.{ .x = mx + 24, .y = my + 20, .w = 240, .h = 26 }, st.t("快捷键", "Keyboard Shortcuts"), 18.0, .bold, .start, theme.Palette.textPrimary());
    ui.label(.{ .x = mx + 24, .y = my + 48, .w = mw - 80, .h = 18 }, st.t("在这些按键之外，卡片上单击即应用", "Beyond these keys, clicking any card applies it immediately"), 12.0, .regular, .start, theme.Palette.textMuted());
    const cr: zui.Rect = .{ .x = mx + mw - 44, .y = my + 18, .w = 26, .h = 26 };
    ui.rectFill(cr, 13, theme.rgba(0x282c38, 1.0));
    ui.icon(.close, .{ .x = cr.x + 7, .y = cr.y + 7, .w = 12, .h = 12 }, theme.Palette.textPrimary());
    ui.registerHit(ID_MODAL_CLOSE, "modal_close", st.t("关闭快捷键", "Close shortcuts"), cr);
    const groups = [_]struct { title: []const u8, items: []const [2][]const u8 }{
        .{ .title = st.t("媒体库", "Library"), .items = if (st.lang == .zh) &.{ .{ "Ctrl + F", "聚焦搜索框" }, .{ "Esc", "清空搜索 / 关闭弹窗" }, .{ "F5", "重新扫描媒体库" } } else &.{ .{ "Ctrl + F", "Focus search box" }, .{ "Esc", "Clear search / close dialog" }, .{ "F5", "Rescan media library" } } },
        .{ .title = st.t("播放", "Playback"), .items = if (st.lang == .zh) &.{ .{ "Space", "暂停 / 继续播放" }, .{ "→", "切换到下一张壁纸" }, .{ "←", "返回上一张壁纸" } } else &.{ .{ "Space", "Pause / resume playback" }, .{ "→", "Next wallpaper" }, .{ "←", "Previous wallpaper" } } },
        .{ .title = st.t("通用", "General"), .items = if (st.lang == .zh) &.{ .{ "Ctrl + K", "打开命令面板" }, .{ "F1", "打开快捷键说明" } } else &.{ .{ "Ctrl + K", "Open command palette" }, .{ "F1", "Toggle shortcuts dialog" } } },
    };
    var gy = my + 82;
    for (groups) |g| {
        ui.label(.{ .x = mx + 24, .y = gy, .w = 200, .h = 20 }, g.title, 13.0, .bold, .start, st.pal.accent(1.0));
        gy += 24;
        for (g.items) |kv| {
            ui.rectBorder(.{ .x = mx + 24, .y = gy, .w = mw - 48, .h = 34 }, 7, theme.rgba(0x1f2330, 0.9), theme.rgba(0xffffff, 0.06), 1.0);
            ui.label(.{ .x = mx + 36, .y = gy, .w = 300, .h = 34 }, kv[1], 12.5, .regular, .start, theme.Palette.textPrimary());
            ui.rectBorder(.{ .x = mx + mw - 124, .y = gy + 5, .w = 88, .h = 24 }, 6, theme.rgba(0x2a2f40, 1.0), theme.rgba(0xffffff, 0.12), 1.0);
            ui.label(.{ .x = mx + mw - 124, .y = gy + 5, .w = 88, .h = 24 }, kv[0], 11.5, .bold, .center, theme.Palette.textPrimary());
            gy += 40;
        }
        gy += 8;
    }
}

fn buildCommandPalette(ui: *Ui, st: *AppState, w: f32, h: f32, now_ns: u64) void {
    const enter_ns = modalBegin(ui, st, .palette, w, h, now_ns, st.t("关闭命令面板", "Close command palette"));
    defer modalEnd(ui, st, .palette, enter_ns);

    var entries: [8]state_mod.PaletteEntry = undefined;
    var q_buf: [256]u8 = undefined;
    const q = st.formatInputWithPreedit(.palette, st.palette_buf[0..st.palette_len], &q_buf);
    const cnt = state_mod.collectPaletteEntries(st, q, &entries);
    if (cnt > 0 and st.palette_sel >= cnt) st.palette_sel = cnt - 1 else if (cnt == 0) st.palette_sel = 0;

    const mw: f32 = @min(560.0, w - 40.0);
    const row_h: f32 = 46.0;
    const body_h: f32 = if (cnt > 0) @as(f32, @floatFromInt(cnt)) * row_h + 12.0 else 58.0;
    const mh: f32 = 58.0 + body_h;
    const mx = (w - mw) * 0.5;
    const my = std.math.clamp(h * 0.14, 32.0, @max(32.0, h - mh - 24.0));
    const modal: zui.Rect = .{ .x = mx, .y = my, .w = mw, .h = mh };
    ui.registerHit(ID_MODAL_BACKDROP, "modal", st.t("命令面板", "Command Palette"), modal);
    ui.scene.item(0, .{ .shadow = .{ .rect = modal, .radii = @splat(14), .shadow = .{ .color = theme.rgba(0x000000, 0.62), .offset = .{ 0, 16 }, .blur = 36, .spread = 0 } } });
    ui.liquidGlass(modal, 14, theme.rgba(0x161926, 0.36), 0.34, 0.0, theme.rgba(0xffffff, 0.18));

    const r_inp: zui.Rect = .{ .x = mx + 12.0, .y = my + 10.0, .w = mw - 24.0, .h = 38.0 };
    if (st.focused == .palette) st.ime_rect = .{ .x = r_inp.x, .y = r_inp.y + ui.offset_y, .w = r_inp.w, .h = r_inp.h };
    ui.rectBorder(r_inp, 9, theme.rgba(0x10131e, if (ui.liquid_glass) 0.44 else 0.72), st.pal.accent(0.55), 1.0);
    ui.icon(.search, .{ .x = r_inp.x + 12.0, .y = r_inp.y + 11.0, .w = 15.0, .h = 15.0 }, theme.Palette.textMuted());
    if (q.len > 0) {
        ui.label(.{ .x = r_inp.x + 36.0, .y = r_inp.y, .w = r_inp.w - 110.0, .h = 38.0 }, q, 13.0, .regular, .start, theme.Palette.textPrimary());
    } else {
        ui.label(.{ .x = r_inp.x + 36.0, .y = r_inp.y, .w = r_inp.w - 110.0, .h = 38.0 }, st.t("输入命令或搜索壁纸名称…", "Type a command or wallpaper name…"), 13.0, .regular, .start, theme.Palette.textDim());
    }
    ui.rectBorder(.{ .x = r_inp.x + r_inp.w - 68.0, .y = r_inp.y + 8.0, .w = 58.0, .h = 22.0 }, 5, theme.rgba(0x252a3a, 0.9), theme.rgba(0xffffff, 0.12), 1.0);
    ui.label(.{ .x = r_inp.x + r_inp.w - 68.0, .y = r_inp.y + 8.0, .w = 58.0, .h = 22.0 }, "Ctrl+K", 10.5, .bold, .center, theme.Palette.textMuted());
    ui.registerHit(ID_PAL_INPUT, "palette_input", st.t("命令搜索框", "Palette input"), r_inp);

    ui.divider(mx + 12.0, my + 56.0, mw - 24.0, 1.0, theme.Palette.divider());

    if (cnt == 0) {
        ui.label(.{ .x = mx + 20.0, .y = my + 62.0, .w = mw - 40.0, .h = 44.0 }, st.t("没有匹配的命令或壁纸", "No matching commands or wallpapers"), 12.5, .regular, .center, theme.Palette.textMuted());
        return;
    }

    for (0..cnt) |i| {
        const entry = &entries[i];
        const row_id = ID_PAL_ITEM_BASE + @as(u32, @intCast(i));
        const rr: zui.Rect = .{ .x = mx + 10.0, .y = my + 62.0 + @as(f32, @floatFromInt(i)) * row_h, .w = mw - 20.0, .h = row_h - 4.0 };
        const sel = i == st.palette_sel;
        const hov = ui.isHovered(row_id);
        if (sel) {
            ui.rectBorder(rr, 8, st.pal.accentBg(0.32), st.pal.accent(0.55), 1.0);
        } else if (hov) {
            ui.rectFill(rr, 8, theme.rgba(0xffffff, 0.08));
        }
        if (entry.subtitle.len > 0) {
            ui.label(.{ .x = rr.x + 12.0, .y = rr.y + 4.0, .w = rr.w - 108.0, .h = 20.0 }, entry.title, 13.0, if (sel) .bold else .medium, .start, theme.Palette.textPrimary());
            ui.label(.{ .x = rr.x + 12.0, .y = rr.y + 22.0, .w = rr.w - 108.0, .h = 16.0 }, entry.subtitle, 11.0, .regular, .start, theme.Palette.textMuted());
        } else {
            ui.label(.{ .x = rr.x + 12.0, .y = rr.y, .w = rr.w - 108.0, .h = rr.h }, entry.title, 13.0, if (sel) .bold else .medium, .start, theme.Palette.textPrimary());
        }
        const br: zui.Rect = .{ .x = rr.x + rr.w - 86.0, .y = rr.y + 9.0, .w = 74.0, .h = 24.0 };
        ui.rectBorder(br, 6, theme.rgba(0x262b3b, 0.88), theme.rgba(0xffffff, 0.12), 1.0);
        ui.label(br, entry.badge, 11.0, .medium, .center, if (sel) st.pal.accent(1.0) else theme.Palette.textMuted());
        ui.registerHit(row_id, "palette_item", entry.title, rr);
    }
}

fn drawWrappedLines(ui: *Ui, rect: zui.Rect, text: []const u8, size: f32, line_h: f32, max_lines: usize, color: zui.Color) void {
    if (!ui.isVisibleY(rect.y, rect.h)) return;
    var rem = text;
    var line: usize = 0;
    while (rem.len > 0 and line < max_lines) : (line += 1) {
        const cut = if (line + 1 < max_lines) ui.text.fitPrefix(rem, rect.w, size, .regular) else rem.len;
        ui.label(.{ .x = rect.x, .y = rect.y + @as(f32, @floatFromInt(line)) * line_h, .w = rect.w, .h = line_h }, rem[0..cut], size, .regular, .start, color);
        rem = rem[cut..];
    }
}

fn formatCardMeta(buf: []u8, item: *const state_mod.MediaItem) []const u8 {
    var sbuf: [32]u8 = undefined;
    const sz_str = if (item.size_bytes >= 1024 * 1024)
        std.fmt.bufPrint(&sbuf, "{d:.1} MB", .{@as(f64, @floatFromInt(item.size_bytes)) / (1024.0 * 1024.0)}) catch ""
    else if (item.size_bytes >= 1024)
        std.fmt.bufPrint(&sbuf, "{d:.1} KB", .{@as(f64, @floatFromInt(item.size_bytes)) / 1024.0}) catch ""
    else
        std.fmt.bufPrint(&sbuf, "{d} B", .{item.size_bytes}) catch "";
    const res: ?[]const u8 = if (item.height >= 2160) "4K" else if (item.height >= 1440) "2K" else if (item.height >= 1080) "1080p" else null;
    if (item.isVideo() and item.fps_millihz >= 1000) {
        if (res) |r| return std.fmt.bufPrint(buf, "{s} · {d} fps · {s}", .{ r, item.fps_millihz / 1000, sz_str }) catch "";
        return std.fmt.bufPrint(buf, "{d} fps · {s}", .{ item.fps_millihz / 1000, sz_str }) catch "";
    }
    if (res) |r| return std.fmt.bufPrint(buf, "{s} · {s}", .{ r, sz_str }) catch "";
    return std.fmt.bufPrint(buf, "{s}", .{sz_str}) catch "";
}
