// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");
const core = @import("core");
const cfg = core.config;
const ju = core.json_util;
const theme = @import("theme.zig");
const grid_mod = @import("grid.zig");
const virtual = @import("virtual.zig");
pub const Page = enum {
    library,
    playlists,
    displays,
    settings,
    about,
    pub fn parse(s: []const u8) ?Page {
        return std.meta.stringToEnum(Page, s);
    }
    pub fn name(self: Page) []const u8 {
        return @tagName(self);
    }
};
pub const JsonSnap = struct {
    raw: ?[]u8 = null,
    arena: ?std.heap.ArenaAllocator = null,
    pub fn ensure(self: *JsonSnap, gpa: std.mem.Allocator) std.mem.Allocator {
        if (self.arena == null) self.arena = .init(gpa);
        return self.arena.?.allocator();
    }
    pub fn take(self: *JsonSnap, gpa: std.mem.Allocator, raw: []u8, arena: std.heap.ArenaAllocator) void {
        if (self.arena) |*a| a.deinit();
        if (self.raw) |r| gpa.free(r);
        self.raw = raw;
        self.arena = arena;
    }
    pub fn reset(self: *JsonSnap, gpa: std.mem.Allocator) void {
        if (self.arena) |*a| a.deinit();
        if (self.raw) |r| gpa.free(r);
        self.raw = null;
        self.arena = null;
    }
};
pub const MediaItem = struct {
    id: []const u8,
    name: []const u8,
    path: []const u8,
    kind: []const u8,
    size_bytes: u64 = 0,
    modified_unix: i64 = 0,
    width: u32 = 0,
    height: u32 = 0,
    fps_millihz: u32 = 0,
    duration_ms: u64 = 0,
    codec: []const u8 = "",
    pix_fmt: []const u8 = "",
    compat: []const u8 = "",
    pub fn aspect(self: *const MediaItem) f32 {
        return if (self.width > 0 and self.height > 0) @as(f32, @floatFromInt(self.width)) / @as(f32, @floatFromInt(self.height)) else 16.0 / 9.0;
    }
    pub fn isVideo(self: *const MediaItem) bool {
        return std.mem.eql(u8, self.kind, "video");
    }
    pub fn isWeb(self: *const MediaItem) bool {
        return std.mem.eql(u8, self.kind, "web");
    }
    pub fn isThree(self: *const MediaItem) bool {
        return std.mem.eql(u8, self.kind, "three");
    }
};
pub const ChannelInfo = struct {
    output: []const u8,
    state: []const u8,
    media: ?[]const u8 = null,
    mode: []const u8,
    decoder: []const u8,
    paused: bool = false,
    pinned: bool = false,
    pause_reason: ?[]const u8 = null,
    present_ok: u64 = 0,
    present_total: u64 = 0,
    fps: f64 = 0.0,
};
pub const OutputInfo = struct {
    name: []const u8,
    connected: bool = true,
    mode: []const u8 = "preferred",
    width: u32 = 0,
    height: u32 = 0,
    state: []const u8 = "Idle",
};
pub const SourceInfo = struct {
    id: []const u8,
    path: []const u8,
    kind: []const u8,
};
pub const PlaylistItem = struct {
    id: []const u8,
    name: []const u8,
    entries: std.ArrayList([]const u8) = .empty,
    order: []const u8,
    interval_seconds: u64 = 600,
    video_end: []const u8,
    avoid_repeat: bool = true,
    output: ?[]const u8 = null,
    pub fn deinit(self: *PlaylistItem, gpa: std.mem.Allocator) void {
        self.entries.deinit(gpa);
    }
};
pub const ToastKind = enum {
    no_folder_picker,
    svc_done,
    applied,
    applied_pinned,
    pinned,
    unpinned,
    rescan_done,
    reload_done,
    settings_saved,
    src_added,
    src_removed,
    media_removed,
    playlist_created,
    playlist_saved,
    playlist_deleted,
    no_history,
    setup_verified,
    need_src_path,
    autostart_on,
    autostart_off,
    prepare_ready,
    prepare_failed,
    locale_system,
    locale_zh,
    locale_en,
    vram_invalid,
    pl_dup_entry,
    media_unsupported,
    media_preparing,
    custom_error,

    pub fn text(self: ToastKind, lang: core.locale.Lang) []const u8 {
        return switch (self) {
            .no_folder_picker => core.locale.pick(lang, "未找到 zenity/kdialog，可直接点击输入框键入目录路径", "zenity/kdialog not found; click the box to type a path"),
            .svc_done => core.locale.pick(lang, "已执行后台服务操作", "Background service command executed"),
            .applied => core.locale.pick(lang, "已应用壁纸", "Wallpaper applied"),
            .applied_pinned => core.locale.pick(lang, "已应用并锁定当前壁纸", "Wallpaper applied & pinned"),
            .pinned => core.locale.pick(lang, "已锁定只放这一项", "Current wallpaper pinned"),
            .unpinned => core.locale.pick(lang, "已取消锁定", "Wallpaper unpinned"),
            .rescan_done => core.locale.pick(lang, "已完成媒体库扫描", "Media library rescan complete"),
            .reload_done => core.locale.pick(lang, "已重新读取并应用配置", "Configuration reloaded & applied"),
            .settings_saved => core.locale.pick(lang, "设置已保存并应用", "Settings saved & applied"),
            .src_added => core.locale.pick(lang, "已添加媒体目录并扫描", "Media folder added & scanned"),
            .src_removed => core.locale.pick(lang, "已移除媒体目录", "Media folder removed"),
            .media_removed => core.locale.pick(lang, "已从媒体库移除（源文件未删除）", "Removed from library (source file kept)"),
            .playlist_created => core.locale.pick(lang, "已新建播放列表", "Playlist created"),
            .playlist_saved => core.locale.pick(lang, "播放列表已保存", "Playlist saved"),
            .playlist_deleted => core.locale.pick(lang, "已删除播放列表", "Playlist deleted"),
            .no_history => core.locale.pick(lang, "没有更早的壁纸可回退", "No previous wallpaper in history"),
            .setup_verified => core.locale.pick(lang, "已确认目录与默认配置", "Directories and default config verified"),
            .need_src_path => core.locale.pick(lang, "请先选择或输入媒体目录路径", "Choose or enter a media folder path first"),
            .autostart_on => core.locale.pick(lang, "已开启控制面板开机自启", "Control panel autostart enabled"),
            .autostart_off => core.locale.pick(lang, "已关闭控制面板开机自启", "Control panel autostart disabled"),
            .prepare_ready => core.locale.pick(lang, "视频准备完成，可直接流畅播放", "Video prepared and ready to play"),
            .prepare_failed => core.locale.pick(lang, "转码失败，请检查 ffmpeg 与解码配置", "Transcode failed; check ffmpeg & decoder settings"),
            .locale_system => core.locale.pick(lang, "界面语言：跟随系统", "Interface language: Follow system"),
            .locale_zh => "界面语言：简体中文",
            .locale_en => "Interface language: English",
            .vram_invalid => core.locale.pick(lang, "显存暂停阈值必须高于恢复阈值（或设为 0 禁用）", "VRAM pause threshold must exceed resume threshold (or 0 to disable)"),
            .pl_dup_entry => core.locale.pick(lang, "该壁纸已在当前播放列表中", "Item is already in this playlist"),
            .media_unsupported => core.locale.pick(lang, "该媒体格式不受支持，无法应用", "This media format is unsupported"),
            .media_preparing => core.locale.pick(lang, "正在后台转码准备，完成后将自动应用…", "Preparing media in background; will auto-apply when ready…"),
            .custom_error => core.locale.pick(lang, "操作失败", "Operation failed"),
        };
    }
};
pub const FocusedField = enum { none, search, src_path, pl_name, game_procs, game_ignore, palette };
pub const PaletteAction = union(enum) {
    toggle_pause,
    next_wallpaper,
    prev_wallpaper,
    rescan,
    toggle_view,
    toggle_frosted,
    toggle_liquid_glass,
    toggle_layer,
    open_page: Page,
    show_shortcuts,
    apply_media: usize,
};
pub const PaletteEntry = struct {
    action: PaletteAction,
    title: []const u8,
    subtitle: []const u8,
    badge: []const u8,
    score: i32,
};
pub const AppState = struct {
    gpa: std.mem.Allocator,
    socket_path: []const u8,
    config_path: []const u8,
    prefs_path: []const u8,
    persona: core.persona.Persona,
    lang_pref: core.locale.Pref = .system,
    lang: core.locale.Lang = .en,
    page: Page = .library,
    config: cfg.Config,
    prefs: cfg.Prefs,
    pal: theme.Palette = .{},
    status_snap: JsonSnap = .{},
    outputs_snap: JsonSnap = .{},
    media_snap: JsonSnap = .{},
    sources_snap: JsonSnap = .{},
    playlists_snap: JsonSnap = .{},
    thumb_snap: JsonSnap = .{},
    media: std.ArrayList(MediaItem) = .empty,
    filtered: std.ArrayList(usize) = .empty,
    channels: std.ArrayList(ChannelInfo) = .empty,
    outputs: std.ArrayList(OutputInfo) = .empty,
    sources: std.ArrayList(SourceInfo) = .empty,
    playlists: std.ArrayList(PlaylistItem) = .empty,
    selected_id_buf: [4096]u8 = undefined,
    selected_id_len: usize = 0,
    selected_playlist_idx: ?usize = null,
    active_output_idx: usize = 0, // 0 = all outputs
    focused: FocusedField = .none,
    search_buf: [128]u8 = @splat(0),
    search_len: usize = 0,
    palette_buf: [128]u8 = @splat(0),
    palette_len: usize = 0,
    palette_sel: usize = 0,
    src_path_buf: [256]u8 = @splat(0),
    src_path_len: usize = 0,
    src_kind_idx: u8 = 0, // 0=image, 1=video, 2=all
    pl_name_buf: [128]u8 = @splat(0),
    pl_name_len: usize = 0,
    games_buf: [256]u8 = @splat(0),
    games_len: usize = 0,
    ignore_buf: [256]u8 = @splat(0),
    ignore_len: usize = 0,
    drm_nodes: [8][32]u8 = @splat(@splat(0)),
    drm_node_lens: [8]usize = @splat(0),
    drm_node_labels: [8][48]u8 = @splat(@splat(0)),
    drm_node_label_lens: [8]usize = @splat(0),
    drm_node_cnt: usize = 0,
    preedit_buf: [128]u8 = @splat(0),
    preedit_len: usize = 0,
    ime_rect: ?zui.Rect = null,
    search_focused: bool = false,
    // Transform live controls
    fit: cfg.FitMode = .cover,
    zoom: f64 = 1.0,
    offset_x: f64 = 0.0,
    offset_y: f64 = 0.0,
    rotation: cfg.Rotation = .r0,
    brightness: f64 = 1.0,
    paper_filter: cfg.PaperFilter = .none,
    filter_intensity: f64 = 1.0,
    details_expanded: bool = false,
    // Virtual scroll states (GPU-driven glide + overscan windowing per scrollable region)
    scrolls: [virtual.SLOT_COUNT]virtual.ScrollState = @splat(.{}),
    scrollbar_drag_slot: virtual.ScrollSlot = .none,
    scrollbar_drag_grab: f32 = 0,
    // Cached Mondrian editorial grid layout (avoids O(N) recompute & alloc per scroll frame)
    filtered_version: u64 = 0,
    grid_cache: grid_mod.EditorialLayout = .{},
    grid_cache_ver: u64 = std.math.maxInt(u64),
    grid_cache_w: i32 = 0,
    grid_cache_card: i32 = 0,
    dragging_id: u32 = 0,
    zoom_slider_x: f32 = 482,
    zoom_slider_w: f32 = 108,
    bri_slider_x: f32 = 1135,
    bri_slider_w: f32 = 287,
    paper_slider_x: f32 = 1135,
    paper_slider_w: f32 = 287,
    hover_card_idx: ?usize = null,
    anim_page: Page = .library,
    anim_enter_ns: u64 = 0,
    hover_anim_idx: ?usize = null,
    hover_anim_ns: u64 = 0,
    press_anim_idx: ?usize = null,
    press_anim_ns: u64 = 0,
    hover_since_ns: u64 = 0,
    hover_last_step_ns: u64 = 0,
    hover_preview_at_ms: u64 = 0,
    last_card_click_idx: ?usize = null,
    last_card_click_ns: u64 = 0,
    transform_pending: bool = false,
    transform_last_send_ns: u64 = 0,
    ctx_menu_idx: ?usize = null,
    ctx_menu_x: f32 = 0,
    ctx_menu_y: f32 = 0,
    show_shortcuts: bool = false,
    show_palette: bool = false,
    show_about_modal: bool = false,
    confirm_delete_playlist: bool = false,
    playlist_dirty: bool = false,
    show_telemetry: bool = false,
    open_dropdown: u32 = 0,
    dd_x: f32 = 0,
    dd_y: f32 = 0,
    dd_w: f32 = 0,
    dd_h: f32 = 0,
    daemon_online: bool = false,
    svc_enabled: bool = false,
    autostart_enabled: bool = false,
    paused: bool = false,
    fps: f64 = 0.0,
    cpu_pct: f64 = 0.0,
    rss_bytes: u64 = 0,
    thumb_disk_bytes: u64 = 0,
    transcode_disk_bytes: u64 = 0,
    prepare_progress: u8 = 0,
    prepare_active: bool = false,
    prepare_path_buf: [4096]u8 = undefined,
    prepare_path_len: usize = 0,
    pending_apply_buf: [4096]u8 = undefined,
    pending_apply_len: usize = 0,
    demo_prepare_arg: ?[]const u8 = null,
    demo_apply_arg: ?[]const u8 = null,
    demo_done: bool = false,
    decoder_str: []const u8 = "",
    // History stack (64 items, ← key)
    history: std.ArrayList([]u8) = .empty,
    offline_notice: bool = false,
    error_notice_buf: [256]u8 = @splat(0),
    error_notice_len: usize = 0,
    last_err_toast_buf: [256]u8 = @splat(0),
    last_err_toast_len: usize = 0,
    last_err_toast_ns: u64 = 0,
    custom_toast_buf: [256]u8 = @splat(0),
    custom_toast_len: usize = 0,
    toast_kind: ?ToastKind = null,
    toast_until_ns: u64 = 0,
    // In-flight thumbnail timestamps (auto-recovers evicted/dropped thumbs!) & dynamic accent cache.
    requested_thumbs: std.StringHashMapUnmanaged(u64) = .empty,
    thumb_retry_at_ns: u64 = 0,
    thumb_accents: std.StringHashMapUnmanaged([3]u8) = .empty,
    pub fn init(
        gpa: std.mem.Allocator,
        persona: core.persona.Persona,
        sock_path: []const u8,
        cfg_path: []const u8,
        prefs_path: []const u8,
        lang_cli: ?[]const u8,
        env: *const std.process.Environ.Map,
    ) !AppState {
        const config = try cfg.Config.loadFile(gpa, cfg_path);
        const prefs = try cfg.Prefs.loadFile(gpa, prefs_path);
        const lpref = core.locale.Pref.parse(prefs.locale) orelse .system;
        const lang = core.locale.resolve(lang_cli, prefs.locale, env);
        var st: AppState = .{
            .gpa = gpa,
            .socket_path = sock_path,
            .config_path = cfg_path,
            .prefs_path = prefs_path,
            .persona = persona,
            .lang_pref = lpref,
            .lang = lang,
            .page = Page.parse(prefs.show_page) orelse .library,
            .config = config,
            .prefs = prefs,
            .pal = .{ .frosted = prefs.frosted_glass },
        };
        if (st.config.outputs.items.len > 0) {
            const o = st.config.outputs.items[0];
            st.fit = o.fit;
            st.zoom = o.zoom;
            st.offset_x = o.offset_x;
            st.offset_y = o.offset_y;
            st.rotation = o.rotation;
            st.brightness = o.brightness;
            st.paper_filter = o.paper_filter;
            st.filter_intensity = o.filter_intensity;
        }
        st.probeDrmNodes();
        st.syncTextBuffersFromConfig();
        return st;
    }
    fn probeDrmNodes(self: *AppState) void {
        self.drm_node_cnt = 0;
        var vbuf: [32]u8 = undefined;
        var sbuf: [64]u8 = undefined;
        var n: u32 = 128;
        while (n < 136 and self.drm_node_cnt < self.drm_nodes.len) : (n += 1) {
            const p = std.fmt.bufPrintSentinel(&self.drm_nodes[self.drm_node_cnt], "/dev/dri/renderD{d}", .{n}, 0) catch continue;
            if (std.os.linux.errno(std.os.linux.access(p.ptr, 0)) != .SUCCESS) continue;
            const sp = std.fmt.bufPrint(&sbuf, "/sys/class/drm/renderD{d}/device/vendor", .{n}) catch "";
            const vtxt = if (sp.len > 0) (core.pathguard.readFileBuf(&vbuf, sp) catch "") else "";
            const vt = std.mem.trim(u8, vtxt, " \t\r\n");
            const tag: []const u8 = if (std.ascii.eqlIgnoreCase(vt, "0x8086")) " (Intel)" else if (std.ascii.eqlIgnoreCase(vt, "0x10de")) " (NVIDIA)" else if (std.ascii.eqlIgnoreCase(vt, "0x1002")) " (AMD)" else "";
            const lbl = std.fmt.bufPrint(&self.drm_node_labels[self.drm_node_cnt], "renderD{d}{s}", .{ n, tag }) catch p["/dev/dri/".len..];
            self.drm_node_lens[self.drm_node_cnt] = p.len;
            self.drm_node_label_lens[self.drm_node_cnt] = lbl.len;
            self.drm_node_cnt += 1;
        }
    }
    pub fn vaapiOptionCount(self: *const AppState) usize {
        return 2 + self.drm_node_cnt;
    }
    pub fn vaapiOptionValue(self: *const AppState, idx: usize) []const u8 {
        if (idx == 0) return "auto";
        if (idx == 1) return "off";
        const di = idx - 2;
        return if (di < self.drm_node_cnt) self.drm_nodes[di][0..self.drm_node_lens[di]] else "auto";
    }
    pub fn vaapiOptionLabel(self: *const AppState, idx: usize) []const u8 {
        if (idx < 2) return core.locale.vaapiNodeLabel(self.lang, self.vaapiOptionValue(idx));
        const di = idx - 2;
        return if (di < self.drm_node_cnt) self.drm_node_labels[di][0..self.drm_node_label_lens[di]] else self.t("自动（默认）", "Auto");
    }
    pub fn vaapiCurrentLabel(self: *const AppState) []const u8 {
        const cur = self.config.video_vaapi;
        for (0..self.vaapiOptionCount()) |i| {
            if (std.ascii.eqlIgnoreCase(cur, self.vaapiOptionValue(i))) return self.vaapiOptionLabel(i);
        }
        return core.locale.vaapiNodeLabel(self.lang, cur);
    }
    pub inline fn t(self: *const AppState, zh: []const u8, en: []const u8) []const u8 {
        return core.locale.pick(self.lang, zh, en);
    }
    pub fn setLocalePref(self: *AppState, pref: core.locale.Pref, env: *const std.process.Environ.Map) void {
        self.lang_pref = pref;
        self.prefs.locale = pref.wire();
        self.lang = core.locale.resolvePref(pref, env);
        self.prefs.saveAtomic(self.gpa, self.prefs_path) catch {};
    }
    pub fn deinit(self: *AppState) void {
        self.grid_cache.deinit(self.gpa);
        self.media.deinit(self.gpa);
        self.filtered.deinit(self.gpa);
        self.channels.deinit(self.gpa);
        self.outputs.deinit(self.gpa);
        self.sources.deinit(self.gpa);
        for (self.playlists.items) |*p| p.deinit(self.gpa);
        self.playlists.deinit(self.gpa);
        for (self.history.items) |h| self.gpa.free(h);
        self.history.deinit(self.gpa);
        self.requested_thumbs.deinit(self.gpa);
        self.thumb_accents.deinit(self.gpa);
        self.status_snap.reset(self.gpa);
        self.outputs_snap.reset(self.gpa);
        self.media_snap.reset(self.gpa);
        self.sources_snap.reset(self.gpa);
        self.playlists_snap.reset(self.gpa);
        self.thumb_snap.reset(self.gpa);
        self.config.deinit(self.gpa);
        self.prefs.deinit(self.gpa);
    }
    pub fn selectedId(self: *const AppState) ?[]const u8 {
        return if (self.selected_id_len > 0) self.selected_id_buf[0..self.selected_id_len] else null;
    }
    pub fn currentMediaPath(self: *const AppState) ?[]const u8 {
        if (self.channels.items.len > 0) return self.channels.items[0].media;
        return null;
    }
    pub fn selectedItem(self: *const AppState) ?*const MediaItem {
        if (self.selectedId()) |sid| {
            for (self.media.items) |*m| {
                if (std.mem.eql(u8, m.id, sid) or std.mem.eql(u8, m.path, sid)) return m;
            }
        }
        if (self.currentMediaPath()) |cp| {
            for (self.media.items) |*m| {
                if (std.mem.eql(u8, m.path, cp)) return m;
            }
        }
        if (self.media.items.len > 0) return &self.media.items[0];
        return null;
    }
    pub fn isFavorite(self: *const AppState, id: []const u8) bool {
        for (self.prefs.favorites.items) |f| {
            if (std.mem.eql(u8, f, id)) return true;
        }
        return false;
    }
    /// Toggles favorite and saves prefs ONCE (fixes GUI Bug #8 double save).
    pub fn toggleFavorite(self: *AppState, id: []const u8) void {
        for (self.prefs.favorites.items, 0..) |f, i| {
            if (std.mem.eql(u8, f, id)) {
                _ = self.prefs.favorites.orderedRemove(i);
                self.prefs.saveAtomic(self.gpa, self.prefs_path) catch {};
                self.rebuildFiltered();
                return;
            }
        }
        const stored = self.prefs.intern(id) catch return;
        self.prefs.favorites.append(self.gpa, stored) catch return;
        self.prefs.saveAtomic(self.gpa, self.prefs_path) catch {};
        self.rebuildFiltered();
    }
    pub fn setSelected(self: *AppState, id: []const u8) void {
        const n = @min(self.selected_id_buf.len, id.len);
        self.selected_id_len = if (std.fmt.bufPrint(&self.selected_id_buf, "{s}", .{id[0..n]})) |s| s.len else |_| 0;
    }
    pub fn connectedOutputCount(self: *const AppState) usize {
        var n: usize = 0;
        for (self.outputs.items) |o| {
            if (o.connected) n += 1;
        }
        return if (n > 0) n else self.channels.items.len;
    }
    pub fn connectedOutputNameAt(self: *const AppState, want_idx: usize) ?[]const u8 {
        var n: usize = 0;
        for (self.outputs.items) |o| {
            if (!o.connected) continue;
            if (n == want_idx) return o.name;
            n += 1;
        }
        if (n == 0 and want_idx < self.channels.items.len) return self.channels.items[want_idx].output;
        return null;
    }
    pub fn targetOutput(self: *const AppState) ?[]const u8 {
        if (self.active_output_idx == 0) return null;
        return self.connectedOutputNameAt(self.active_output_idx - 1);
    }
    pub fn errorNotice(self: *const AppState) []const u8 {
        return self.error_notice_buf[0..self.error_notice_len];
    }
    pub fn setErrorNotice(self: *AppState, msg: []const u8) void {
        self.error_notice_len = core.pathguard.copyToBuf(&self.error_notice_buf, msg);
    }
    pub fn clearErrorNotice(self: *AppState) void {
        self.error_notice_len = 0;
    }
    pub fn preparePath(self: *const AppState) []const u8 {
        return self.prepare_path_buf[0..self.prepare_path_len];
    }
    pub fn setPreparePath(self: *AppState, p: []const u8) void {
        self.prepare_path_len = core.pathguard.copyToBuf(&self.prepare_path_buf, p);
    }
    pub fn pendingApplyPath(self: *const AppState) []const u8 {
        return self.pending_apply_buf[0..self.pending_apply_len];
    }
    pub fn setPendingApplyPath(self: *AppState, p: []const u8) void {
        self.pending_apply_len = core.pathguard.copyToBuf(&self.pending_apply_buf, p);
    }
    pub fn pushHistory(self: *AppState, path: []const u8) void {
        if (self.history.items.len > 0 and std.mem.eql(u8, self.history.items[self.history.items.len - 1], path)) return;
        if (self.history.items.len >= 64) self.gpa.free(self.history.orderedRemove(0));
        const stored = core.pathguard.fmtInto(self.gpa, "{s}", .{path}) catch return;
        self.history.append(self.gpa, stored) catch self.gpa.free(stored);
    }
    pub fn scrollPtr(self: *AppState, slot: virtual.ScrollSlot) *virtual.ScrollState {
        return &self.scrolls[slot.idx()];
    }
    pub fn invalidateAllScrolls(self: *AppState) void {
        for (&self.scrolls) |*sc| sc.invalidate();
    }
    pub fn ensureEditorialLayout(self: *AppState, avail_w: i32) ?*const grid_mod.EditorialLayout {
        if (self.grid_cache_ver == self.filtered_version and
            self.grid_cache_w == avail_w and
            self.grid_cache_card == self.prefs.card_size)
        {
            return &self.grid_cache;
        }
        const n = self.filtered.items.len;
        const aspects = self.gpa.alloc(f32, n) catch return null;
        defer self.gpa.free(aspects);
        for (self.filtered.items, 0..) |midx, i| aspects[i] = self.media.items[midx].aspect();
        const next_lay = grid_mod.planEditorial(self.gpa, aspects, avail_w, self.prefs.card_size, 3) catch return null;
        self.grid_cache.deinit(self.gpa);
        self.grid_cache = next_lay;
        self.grid_cache_ver = self.filtered_version;
        self.grid_cache_w = avail_w;
        self.grid_cache_card = self.prefs.card_size;
        return &self.grid_cache;
    }
    pub fn markThumbRequested(self: *AppState, tkey: []const u8, now_ns: u64) bool {
        if (self.requested_thumbs.getPtr(tkey)) |ts| {
            // Allow re-request if previous request was dropped or evicted > 4s ago.
            if (now_ns -| ts.* < 4 * std.time.ns_per_s) return false;
            ts.* = now_ns;
            return true;
        }
        const stored = core.pathguard.fmtInto(self.thumb_snap.ensure(self.gpa), "{s}", .{tkey}) catch return false;
        self.requested_thumbs.put(self.gpa, stored, now_ns) catch return false;
        return true;
    }
    pub fn markThumbDone(self: *AppState, tkey: []const u8) void {
        _ = self.requested_thumbs.remove(tkey);
    }
    pub fn markThumbBackoff(self: *AppState, tkey: []const u8, now_ns: u64, delay_ns: u64) void {
        const retry_at = now_ns + delay_ns;
        if (self.requested_thumbs.getPtr(tkey)) |ts| {
            ts.* = retry_at -| (4 * std.time.ns_per_s);
        } else if (core.pathguard.fmtInto(self.thumb_snap.ensure(self.gpa), "{s}", .{tkey})) |stored| {
            self.requested_thumbs.put(self.gpa, stored, retry_at -| (4 * std.time.ns_per_s)) catch return;
        } else |_| {}
        if (self.thumb_retry_at_ns == 0 or retry_at < self.thumb_retry_at_ns) {
            self.thumb_retry_at_ns = retry_at;
        }
    }
    pub fn cacheThumbAccent(self: *AppState, media_id: []const u8, rgb: [3]u8) void {
        if (self.thumb_accents.getPtr(media_id)) |slot| {
            slot.* = rgb;
        } else {
            const stored = core.pathguard.fmtInto(self.thumb_snap.ensure(self.gpa), "{s}", .{media_id}) catch return;
            self.thumb_accents.put(self.gpa, stored, rgb) catch {};
        }
        self.syncDynamicTheme();
    }
    pub fn syncDynamicTheme(self: *AppState) void {
        const cp = self.currentMediaPath() orelse return;
        if (self.thumb_accents.get(cp)) |rgb| {
            self.pal.setDynamicAccent(rgb[0], rgb[1], rgb[2]);
        }
    }
    pub fn syncTextBuffersFromConfig(self: *AppState) void {
        if (self.focused != .game_procs) self.games_len = joinBuf(&self.games_buf, self.config.game_processes.items);
        if (self.focused != .game_ignore) self.ignore_len = joinBuf(&self.ignore_buf, self.config.game_ignore_processes.items);
    }
    pub fn setPreedit(self: *AppState, txt: []const u8) void {
        self.preedit_len = core.pathguard.copyToBuf(&self.preedit_buf, txt);
    }
    pub fn clearFocus(self: *AppState) void {
        self.focused = .none;
        self.search_focused = false;
        self.preedit_len = 0;
        self.ime_rect = null;
    }
    pub fn formatInputWithPreedit(self: *const AppState, field: FocusedField, val: []const u8, buf: []u8) []const u8 {
        if (self.focused != field or self.preedit_len == 0) return val;
        return std.fmt.bufPrint(buf, "{s}[{s}]", .{ val, self.preedit_buf[0..self.preedit_len] }) catch val;
    }
    pub fn syncPlaylistNameBuf(self: *AppState) void {
        if (self.selected_playlist_idx) |idx| {
            if (idx < self.playlists.items.len) {
                self.pl_name_len = copyBuf(&self.pl_name_buf, self.playlists.items[idx].name);
                return;
            }
        }
        self.pl_name_len = 0;
    }
    pub fn rebuildFiltered(self: *AppState) void {
        self.filtered.clearRetainingCapacity();
        const q = self.search_buf[0..self.search_len];
        const flt = self.prefs.filter;
        for (self.media.items, 0..) |*m, idx| {
            const long_edge = @max(m.width, m.height);
            if (std.mem.eql(u8, flt, "image") and (m.isVideo() or m.isWeb() or m.isThree())) continue;
            if (std.mem.eql(u8, flt, "video") and !m.isVideo() and !m.isWeb() and !m.isThree()) continue;
            if (std.mem.eql(u8, flt, "fav") and !self.isFavorite(m.id)) continue;
            if (std.mem.eql(u8, flt, "1080p") and long_edge < 1920) continue;
            if (std.mem.eql(u8, flt, "1440p") and long_edge < 2560) continue;
            if (std.mem.eql(u8, flt, "2160p") and long_edge < 3840) continue;
            if (std.mem.eql(u8, flt, "4320p") and long_edge < 7680) continue;
            if (q.len > 0 and !containsIgnoreCase(m.name, q) and !containsIgnoreCase(m.path, q) and !containsIgnoreCase(m.kind, q)) continue;
            self.filtered.append(self.gpa, idx) catch {};
        }
        const Ctx = struct { items: []const MediaItem, sort: []const u8 };
        std.mem.sort(usize, self.filtered.items, Ctx{ .items = self.media.items, .sort = self.prefs.sort }, struct {
            fn lt(ctx: Ctx, a: usize, b: usize) bool {
                const ma = ctx.items[a];
                const mb = ctx.items[b];
                if (std.mem.eql(u8, ctx.sort, "size")) return ma.size_bytes > mb.size_bytes;
                if (std.mem.eql(u8, ctx.sort, "mtime")) return ma.modified_unix > mb.modified_unix;
                if (std.mem.eql(u8, ctx.sort, "resolution")) return (@as(u64, ma.width) * ma.height) > (@as(u64, mb.width) * mb.height);
                if (std.mem.eql(u8, ctx.sort, "fps")) return ma.fps_millihz > mb.fps_millihz;
                return std.ascii.lessThanIgnoreCase(ma.name, mb.name);
            }
        }.lt);
        self.filtered_version +%= 1;
        self.scrolls[virtual.ScrollSlot.lib.idx()].invalidate();
    }
    pub fn invalidateThumbs(self: *AppState) void {
        self.requested_thumbs.clearRetainingCapacity();
        self.thumb_accents.clearRetainingCapacity();
        self.thumb_snap.reset(self.gpa);
    }
};
fn copyBuf(dst: []u8, src: []const u8) usize {
    const n = @min(dst.len, src.len);
    return if (std.fmt.bufPrint(dst[0..n], "{s}", .{src[0..n]})) |s| s.len else |_| 0;
}
fn joinBuf(dst: []u8, items: []const []const u8) usize {
    var pos: usize = 0;
    for (items, 0..) |it, i| {
        if (i > 0 and pos + 2 <= dst.len) {
            dst[pos] = ',';
            dst[pos + 1] = ' ';
            pos += 2;
        }
        const n = @min(dst.len - pos, it.len);
        pos += if (std.fmt.bufPrint(dst[pos..][0..n], "{s}", .{it[0..n]})) |s| s.len else |_| 0;
    }
    return pos;
}
pub fn popUtf8(buf: []u8, len: *usize) void {
    if (len.* == 0) return;
    len.* -= 1;
    while (len.* > 0 and (buf[len.*] & 0xC0) == 0x80) len.* -= 1;
}
pub fn applySettingsObj(gpa: std.mem.Allocator, conf: *cfg.Config, obj: std.json.ObjectMap) void {
    if (ju.getOptInt(obj, "slideshow_interval_seconds")) |n| if (n >= 1 and n <= 31_536_000) {
        conf.slideshow_interval_seconds = @intCast(n);
    };
    if (ju.getOptBool(obj, "pause_on_fullscreen")) |b| conf.pause_on_fullscreen = b;
    if (ju.getOptBool(obj, "pause_on_maximized")) |b| conf.pause_on_maximized = b;
    if (ju.getOptBool(obj, "pause_when_display_off")) |b| conf.pause_when_display_off = b;
    if (ju.getOptBool(obj, "detect_games")) |b| conf.detect_games = b;
    if (ju.getOptBool(obj, "pause_on_battery")) |b| conf.pause_on_battery = b;
    if (ju.getOptBool(obj, "reduce_load_on_cpu_pressure")) |b| conf.reduce_load_on_cpu_pressure = b;
    if (ju.getOptInt(obj, "pause_when_gpu_memory_above")) |n| if (n >= 0 and n <= 100) {
        conf.pause_when_gpu_memory_above = @intCast(n);
    };
    if (ju.getOptInt(obj, "resume_when_gpu_memory_below")) |n| if (n >= 0 and n <= 100) {
        conf.resume_when_gpu_memory_below = @intCast(n);
    };
    if (ju.getOptStr(obj, "hardware_decode")) |s| if (cfg.matchOneOf(s, &.{ "auto", "required", "disabled", "off" })) |m| {
        conf.hardware_decode = m;
    };
    if (ju.getOptStr(obj, "preferred_decoder")) |s| if (cfg.matchOneOf(s, &.{ "auto", "vulkan", "vaapi", "vaapi-force", "cuda", "nvdec", "software" })) |m| {
        conf.preferred_decoder = m;
    };
    if (ju.getOptStr(obj, "video_dmabuf_rgb")) |s| if (cfg.matchOneOf(s, &.{ "auto", "always", "never" })) |m| {
        conf.video_dmabuf_rgb = m;
    };
    if (ju.getOptStr(obj, "wayland_layer") orelse ju.getOptStr(obj, "layer")) |s| if (cfg.matchOneOf(s, &.{ "bottom", "background" })) |m| {
        conf.display_layer = m;
    };
    if (ju.getOptStr(obj, "video_vaapi")) |s| {
        const t = std.mem.trim(u8, s, " \t\r\n");
        if (t.len == 0) {
            conf.video_vaapi = "auto";
        } else if (conf.intern(t)) |v| {
            conf.video_vaapi = v;
        } else |_| {}
    }
    if (ju.getOptStr(obj, "hdr_tonemap")) |s| if (cfg.matchOneOf(s, &.{ "auto", "hable", "mobius", "reinhard", "none" })) |m| {
        conf.hdr_tonemap = m;
    };
    if (ju.getOptInt(obj, "hdr_peak_nits")) |n| if (n >= 100 and n <= 10_000) {
        conf.hdr_peak_nits = @intCast(n);
    };
    if (ju.getOptStr(obj, "transcode_encoder")) |s| if (cfg.matchOneOf(s, &.{ "auto", "gpu", "cpu" })) |m| {
        conf.transcode_encoder = m;
    };
    if (ju.getOptBool(obj, "transition_enabled")) |b| conf.transition_enabled = b;
    if (ju.getOptInt(obj, "transition_duration_ms")) |n| if (n >= 0 and n <= cfg.MAX_TRANSITION_DURATION_MS) {
        conf.transition_duration_ms = @intCast(n);
    };
    if (ju.getOptStr(obj, "transition_effect")) |s| if (cfg.matchOneOf(s, &.{ "none", "fade", "slide", "wipe", "circle", "random" })) |m| {
        conf.transition_effect = m;
    };
    if (ju.getOptStr(obj, "transition_easing")) |s| if (cfg.matchOneOf(s, &.{ "linear", "ease-in", "ease-out", "ease-in-out" })) |m| {
        conf.transition_easing = m;
    };
    if (ju.getOptStr(obj, "transition_direction")) |s| if (cfg.matchOneOf(s, &.{ "left", "right", "up", "down" })) |m| {
        conf.transition_direction = m;
    };
    if (obj.get("game_processes")) |v| replaceJsonStrList(gpa, conf, &conf.game_processes, v);
    if (obj.get("game_ignore_processes")) |v| replaceJsonStrList(gpa, conf, &conf.game_ignore_processes, v);
}
fn replaceJsonStrList(gpa: std.mem.Allocator, conf: *cfg.Config, list: *std.ArrayList([]const u8), val: std.json.Value) void {
    if (val != .array) return;
    list.clearRetainingCapacity();
    for (val.array.items) |it| if (it == .string) {
        const t = std.mem.trim(u8, it.string, " \t\r\n");
        if (t.len > 0) if (conf.intern(t)) |d| list.append(gpa, d) catch {} else |_| {};
    };
}
fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
    }
    return false;
}

/// UTF-8 substring + ASCII word-boundary fuzzy scorer for the Ctrl+K command palette.
pub fn paletteScore(query_raw: []const u8, title: []const u8, sub: []const u8) ?i32 {
    const query = std.mem.trim(u8, query_raw, " \t");
    if (query.len == 0) return 0;
    if (containsIgnoreCase(title, query)) {
        return 2000 - @as(i32, @intCast(@min(title.len, 200)));
    }
    if (containsIgnoreCase(sub, query)) {
        return 1200 - @as(i32, @intCast(@min(sub.len, 200)));
    }
    var qi: usize = 0;
    var last: isize = -2;
    var score: i32 = 100;
    var prev: u8 = 0;
    for (title, 0..) |ch, pos| {
        if (std.ascii.toLower(ch) == std.ascii.toLower(query[qi])) {
            const p: isize = @intCast(pos);
            const word_start = pos == 0 or !std.ascii.isAlphanumeric(prev) or (std.ascii.isLower(prev) and std.ascii.isUpper(ch));
            if (word_start) score += 24;
            if (p == last + 1) score += 14;
            score += 10 - @min(@as(i32, 10), @as(i32, @intCast(pos)));
            last = p;
            qi += 1;
            if (qi == query.len) return score;
        }
        prev = ch;
    }
    return null;
}

fn insertPaletteTop(out: *[8]PaletteEntry, count: usize, cand: PaletteEntry) usize {
    var next_count = count;
    var pos = count;
    if (pos == out.len and cand.score <= out[pos - 1].score) return next_count;
    if (pos < out.len) {
        next_count = pos + 1;
    } else {
        pos = out.len - 1;
    }
    while (pos > 0 and cand.score > out[pos - 1].score) : (pos -= 1) {
        out[pos] = out[pos - 1];
    }
    out[pos] = cand;
    return next_count;
}

pub fn collectPaletteEntries(self: *const AppState, query: []const u8, out: *[8]PaletteEntry) usize {
    var count: usize = 0;
    const is_grid = std.mem.eql(u8, self.prefs.view, "grid");
    const is_bg_layer = std.ascii.eqlIgnoreCase(self.config.display_layer, "background");
    const cmds = [_]struct {
        action: PaletteAction,
        title: []const u8,
        sub: []const u8,
        badge: []const u8,
    }{
        .{
            .action = .toggle_pause,
            .title = if (self.paused) self.t("继续播放壁纸", "Resume wallpaper") else self.t("暂停播放壁纸", "Pause wallpaper"),
            .sub = "playback pause resume space",
            .badge = "Space",
        },
        .{
            .action = .next_wallpaper,
            .title = self.t("切换到下一张壁纸", "Next wallpaper"),
            .sub = "next skip forward arrow",
            .badge = "→",
        },
        .{
            .action = .prev_wallpaper,
            .title = self.t("返回上一张壁纸", "Previous wallpaper"),
            .sub = "previous back history",
            .badge = "←",
        },
        .{
            .action = .rescan,
            .title = self.t("重新扫描媒体库", "Rescan media library"),
            .sub = "refresh scan reload library",
            .badge = "F5",
        },
        .{
            .action = .toggle_view,
            .title = if (is_grid) self.t("切换为列表视图", "Switch to List view") else self.t("切换为网格视图", "Switch to Grid view"),
            .sub = "view layout grid list",
            .badge = self.t("视图", "View"),
        },
        .{
            .action = .toggle_frosted,
            .title = if (self.prefs.frosted_glass) self.t("关闭窗口毛玻璃效果", "Disable frosted glass") else self.t("开启窗口毛玻璃效果", "Enable frosted glass"),
            .sub = "frosted glass backdrop blur translucent",
            .badge = self.t("外观", "Look"),
        },
        .{
            .action = .toggle_liquid_glass,
            .title = if (self.prefs.liquid_glass) self.t("关闭液态玻璃材质", "Disable Liquid Glass") else self.t("开启液态玻璃材质", "Enable Liquid Glass"),
            .sub = "liquid glass refraction shader optical",
            .badge = self.t("材质", "Glass"),
        },
        .{
            .action = .toggle_layer,
            .title = if (is_bg_layer) self.t("壁纸层级切换为 bottom（常规）", "Switch layer to bottom") else self.t("壁纸层级切换为 background（兼容兜底）", "Switch layer to background"),
            .sub = "wayland layer shell bottom background",
            .badge = self.t("层级", "Layer"),
        },
        .{
            .action = .{ .open_page = .library },
            .title = self.t("打开媒体库", "Go to Library"),
            .sub = "page library wallpapers",
            .badge = self.t("页面", "Page"),
        },
        .{
            .action = .{ .open_page = .playlists },
            .title = self.t("打开播放列表", "Go to Playlists"),
            .sub = "page playlists rotation",
            .badge = self.t("页面", "Page"),
        },
        .{
            .action = .{ .open_page = .displays },
            .title = self.t("打开显示器状态", "Go to Displays"),
            .sub = "page displays outputs monitors",
            .badge = self.t("页面", "Page"),
        },
        .{
            .action = .{ .open_page = .settings },
            .title = self.t("打开设置", "Go to Settings"),
            .sub = "page settings preferences vaapi hdr",
            .badge = self.t("页面", "Page"),
        },
        .{
            .action = .{ .open_page = .about },
            .title = self.t("打开关于页面", "Go to About"),
            .sub = "page about version",
            .badge = self.t("页面", "Page"),
        },
        .{
            .action = .show_shortcuts,
            .title = self.t("查看快捷键说明", "Keyboard shortcuts"),
            .sub = "help keys hotkeys f1",
            .badge = "F1",
        },
    };
    for (cmds, 0..) |cmd, idx| {
        const sc = paletteScore(query, cmd.title, cmd.sub) orelse continue;
        count = insertPaletteTop(out, count, .{
            .action = cmd.action,
            .title = cmd.title,
            .subtitle = "",
            .badge = cmd.badge,
            .score = if (query.len == 0) 5000 - @as(i32, @intCast(idx)) else sc + 100,
        });
    }
    const trimmed = std.mem.trim(u8, query, " \t");
    if (trimmed.len > 0) {
        for (self.media.items, 0..) |*m, idx| {
            const sc = paletteScore(trimmed, m.name, m.kind) orelse continue;
            count = insertPaletteTop(out, count, .{
                .action = .{ .apply_media = idx },
                .title = m.name,
                .subtitle = if (m.isThree()) self.t("应用 3D 壁纸", "Apply 3D wallpaper") else if (m.isWeb()) self.t("应用网页壁纸", "Apply web wallpaper") else if (m.isVideo()) self.t("应用视频壁纸", "Apply video wallpaper") else self.t("应用静态壁纸", "Apply image wallpaper"),
                .badge = if (m.isThree()) self.t("3D", "3D") else if (m.isWeb()) self.t("网页", "Web") else if (m.isVideo()) self.t("视频", "Video") else self.t("图片", "Image"),
                .score = sc,
            });
        }
    }
    return count;
}

test "popUtf8 deletes whole CJK codepoints and applySettingsObj normalizes fields" {
    var buf: [32]u8 = @splat(0);
    const init_s = "流光a";
    var len = core.pathguard.copyToBuf(&buf, init_s);
    popUtf8(&buf, &len);
    try std.testing.expectEqualStrings("流光", buf[0..len]);
    popUtf8(&buf, &len);
    try std.testing.expectEqualStrings("流", buf[0..len]);
    popUtf8(&buf, &len);
    try std.testing.expectEqual(@as(usize, 0), len);

    const gpa = std.testing.allocator;
    var conf = try cfg.Config.initDefault(gpa);
    defer conf.deinit(gpa);
    const raw = "{\"video_vaapi\":\"   \",\"hardware_decode\":\"required\",\"preferred_decoder\":\"vulkan\",\"pause_on_maximized\":true}";
    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw, .{});
    defer parsed.deinit();
    applySettingsObj(gpa, &conf, parsed.value.object);
    try std.testing.expectEqualStrings("auto", conf.video_vaapi);
    try std.testing.expectEqualStrings("required", conf.hardware_decode);
    try std.testing.expectEqualStrings("vulkan", conf.preferred_decoder);
    try std.testing.expect(conf.pause_on_maximized);

    try std.testing.expect(paletteScore("pause", "Pause wallpaper", "space").? > 0);
    try std.testing.expect(paletteScore("星夜", "星夜流樱_wallpaper.mp4", "video").? >= 1800);
    try std.testing.expectEqual(@as(?i32, null), paletteScore("xyznotfound", "Pause wallpaper", "space"));
}
