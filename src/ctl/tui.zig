// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
//! Rust-parity 5-page dual-pane terminal UI (`liuguangctl tui`), matching upstream `d646554`:
//! - Transparent ANSI-16 high-contrast palette (zero hardcoded RGB)
//! - 4 responsive tiers: Tiny (<60x18), Small (<80x24), Medium (58/42 + gutter), Wide (62/38 + gutter)
//! - Unified 1-row top tab + telemetry bar, rounded cards with `✦` focus & right-border scrollbars
//! - 5 pages: 1 媒体库 / 2 播放列表 / 3 显示器 / 4 设置 / 5 总览 + 6 modals + SGR mouse + 60-sample sparkline
const std = @import("std");
const linux = std.os.linux;
const core = @import("core");
const cfg = core.config;
const proto = core.protocol;
const ipc = core.ipc;
const loc = core.locale;
const Lang = loc.Lang;
const TIOCGWINSZ: u32 = 0x5413;
const Winsize = extern struct { row: u16, col: u16, xpixel: u16, ypixel: u16 };
var g_resized: std.atomic.Value(bool) = std.atomic.Value(bool).init(false);
fn onWinch(_: linux.SIG) callconv(.c) void {
    g_resized.store(true, .release);
}
const Color = enum(u8) { reset = 0, gray = 37, cyan = 36, green = 32, yellow = 33, red = 31, magenta = 35, white_hi = 97, black = 30 };
const Bg = enum(u8) { reset = 0, dark_gray = 100, white_hi = 107 };
const Style = struct { fg: Color = .reset, bg: Bg = .reset, bold: bool = false, rev: bool = false };
const S_TEXT: Style = .{};
const S_MUTED: Style = .{ .fg = .gray };
const S_ACCENT: Style = .{ .fg = .cyan };
const S_ACCENT_B: Style = .{ .fg = .cyan, .bold = true };
const S_TITLE_U: Style = .{ .bold = true };
const S_OK: Style = .{ .fg = .green };
const S_OK_B: Style = .{ .fg = .green, .bold = true };
const S_WARN: Style = .{ .fg = .yellow };
const S_WARN_B: Style = .{ .fg = .yellow, .bold = true };
const S_ERR: Style = .{ .fg = .red };
const S_ERR_B: Style = .{ .fg = .red, .bold = true };
const S_VIDEO: Style = .{ .fg = .magenta };
const S_TAB_ACT: Style = .{ .fg = .cyan, .bold = true, .rev = true };
const S_OFFLINE: Style = .{ .fg = .red, .bold = true, .rev = true };
const S_SEL: Style = .{ .fg = .white_hi, .bg = .dark_gray, .bold = true };
const S_CURSOR: Style = .{ .fg = .black, .bg = .white_hi, .bold = true };
fn meterStyle(r: f64) Style {
    return if (r >= 0.80) S_ERR else if (r >= 0.55) S_WARN else S_OK;
}
const Rect = struct { x: usize, y: usize, w: usize, h: usize };
const Cell = struct { cp: u21 = ' ', st: Style = .{}, cont: bool = false };
pub fn charWidth(cp: u21) usize {
    if (cp == 0 or cp < 32 or (cp >= 0x300 and cp <= 0x36f) or cp == 0xfe0f or cp == 0x200d) return 0;
    if ((cp >= 0x1100 and cp <= 0x115f) or (cp >= 0x2e80 and cp <= 0x303e) or (cp >= 0x3041 and cp <= 0x33ff) or
        (cp >= 0x3400 and cp <= 0x4dbf) or (cp >= 0x4e00 and cp <= 0xa4cf) or (cp >= 0xac00 and cp <= 0xd7a3) or
        (cp >= 0xf900 and cp <= 0xfaff) or (cp >= 0xfe10 and cp <= 0xfe6f) or (cp >= 0xff01 and cp <= 0xff60) or
        (cp >= 0xffe0 and cp <= 0xffe6) or (cp >= 0x1f300 and cp <= 0x1faff) or (cp >= 0x20000 and cp <= 0x2fffd)) return 2;
    return 1;
}

pub fn displayWidth(s: []const u8) usize {
    var w: usize = 0;
    var it = (std.unicode.Utf8View.init(s) catch return s.len).iterator();
    while (it.nextCodepoint()) |cp| w += charWidth(cp);
    return w;
}

const Canvas = struct {
    gpa: std.mem.Allocator,
    w: usize = 0,
    h: usize = 0,
    cells: std.ArrayList(Cell) = .empty,
    fn deinit(self: *Canvas) void {
        self.cells.deinit(self.gpa);
    }
    fn clear(self: *Canvas, w: usize, h: usize) !void {
        self.w = w;
        self.h = h;
        try self.cells.resize(self.gpa, w * h);
        @memset(self.cells.items, .{});
    }
    fn put(self: *Canvas, x: usize, y: usize, cp: u21, st: Style) usize {
        if (x >= self.w or y >= self.h) return 0;
        const cw = charWidth(cp);
        if (cw == 0) return 0;
        if (cw == 2 and x + 1 >= self.w) return 0;
        self.cells.items[y * self.w + x] = .{ .cp = cp, .st = st, .cont = false };
        if (cw == 2) self.cells.items[y * self.w + x + 1] = .{ .cp = ' ', .st = st, .cont = true };
        return cw;
    }
    fn fill(self: *Canvas, r: Rect, st: Style) void {
        const y_end = @min(self.h, r.y + r.h);
        const x_end = @min(self.w, r.x + r.w);
        for (r.y..y_end) |y| for (r.x..x_end) |x| {
            self.cells.items[y * self.w + x] = .{ .cp = ' ', .st = st, .cont = false };
        };
    }
    fn putStr(self: *Canvas, x0: usize, y: usize, max_w: usize, s: []const u8, st: Style) usize {
        if (y >= self.h or max_w == 0 or x0 >= self.w) return 0;
        const lim = @min(max_w, self.w - x0);
        const full_w = displayWidth(s);
        var used: usize = 0;
        var it = (std.unicode.Utf8View.init(s) catch return 0).iterator();
        while (it.nextCodepoint()) |cp| {
            const cw = charWidth(cp);
            if (cw == 0) continue;
            if (full_w > lim and used + cw + 1 > lim) {
                if (used + 1 <= lim) used += self.put(x0 + used, y, '…', st);
                break;
            }
            if (used + cw > lim) break;
            used += self.put(x0 + used, y, cp, st);
        }
        return used;
    }
    fn putPadded(self: *Canvas, x0: usize, y: usize, w: usize, s: []const u8, st: Style) void {
        const used = self.putStr(x0, y, w, s, st);
        for (used..w) |dx| _ = self.put(x0 + dx, y, ' ', st);
    }
    fn putRule(self: *Canvas, x0: usize, y: usize, w: usize) void {
        for (0..w) |dx| _ = self.put(x0 + dx, y, '─', S_MUTED);
    }
    fn drawBox(self: *Canvas, r: Rect, title: []const u8, footer: []const u8, focused: bool, modal_cyan: bool) Rect {
        if (r.w < 2 or r.h < 2) return r;
        const bst = if (focused or modal_cyan) S_ACCENT_B else S_MUTED;
        const tst = if (focused or modal_cyan) S_ACCENT_B else S_TITLE_U;
        _ = self.put(r.x, r.y, '╭', bst);
        _ = self.put(r.x + r.w - 1, r.y, '╮', bst);
        _ = self.put(r.x, r.y + r.h - 1, '╰', bst);
        _ = self.put(r.x + r.w - 1, r.y + r.h - 1, '╯', bst);
        for (1..r.w - 1) |dx| {
            _ = self.put(r.x + dx, r.y, '─', bst);
            _ = self.put(r.x + dx, r.y + r.h - 1, '─', bst);
        }
        for (1..r.h - 1) |dy| {
            _ = self.put(r.x, r.y + dy, '│', bst);
            _ = self.put(r.x + r.w - 1, r.y + dy, '│', bst);
        }
        if (title.len > 0 and r.w > 4) {
            var tb: [128]u8 = undefined;
            const ts = if (focused or modal_cyan) std.fmt.bufPrint(&tb, " ✦ {s} ", .{title}) catch title else std.fmt.bufPrint(&tb, " {s} ", .{title}) catch title;
            _ = self.putStr(r.x + 1, r.y, r.w - 2, ts, tst);
        }
        if (footer.len > 0 and r.w > 4) {
            var fb: [128]u8 = undefined;
            const fs = std.fmt.bufPrint(&fb, " {s} ", .{footer}) catch footer;
            const fw = @min(displayWidth(fs), r.w - 2);
            _ = self.putStr(r.x + r.w - 1 - fw, r.y + r.h - 1, fw, fs, S_MUTED);
        }
        const pad: usize = if (r.w >= 6) 1 else 0;
        return .{ .x = r.x + 1 + pad, .y = r.y + 1, .w = r.w -| (2 + pad * 2), .h = r.h -| 2 };
    }
    fn drawScrollbar(self: *Canvas, r: Rect, offset: usize, total: usize, viewport: usize) void {
        const vp = @max(1, viewport);
        if (r.w < 3 or r.h < 4 or total <= vp) return;
        const track = r.h - 2;
        const thumb_h = @max(1, (vp * track) / total);
        const max_off = total - vp;
        const top = if (max_off == 0) 0 else (@min(offset, max_off) * (track - thumb_h)) / max_off;
        for (0..track) |i| {
            const is_t = i >= top and i < top + thumb_h;
            _ = self.put(r.x + r.w - 1, r.y + 1 + i, if (is_t) '┃' else '│', if (is_t) S_ACCENT else S_MUTED);
        }
    }
    fn drawKv(self: *Canvas, x: usize, y: usize, w: usize, key: []const u8, kcols: usize, val: []const u8, vst: Style) void {
        if (w < 4) return;
        var cx = x;
        cx += self.put(cx, y, ' ', S_MUTED);
        const kw = self.putStr(cx, y, @min(kcols, w -| 1), key, S_MUTED);
        cx += kw;
        var pad = (kcols -| kw) + 2;
        while (pad > 0 and cx < x + w) : (pad -= 1) cx += self.put(cx, y, ' ', S_MUTED);
        if (cx < x + w) _ = self.putStr(cx, y, (x + w) - cx, val, vst);
    }
    fn drawBar(self: *Canvas, x: usize, y: usize, bw: usize, ratio: f64, st: Style) usize {
        const r = std.math.clamp(ratio, 0.0, 1.0);
        const filled: usize = @intFromFloat(@round(r * @as(f64, @floatFromInt(bw))));
        for (0..bw) |i| _ = self.put(x + i, y, if (i < filled) '━' else '─', if (i < filled) st else S_MUTED);
        return bw;
    }
    fn flush(self: *const Canvas, out: *std.Io.Writer, ansi: bool) !void {
        if (ansi) try out.writeAll("\x1b[H\x1b[0m");
        var prev: Style = .{};
        for (0..self.h) |y| {
            if (ansi and y > 0) try out.writeAll("\r\n");
            if (!ansi and y > 0) try out.writeByte('\n');
            for (0..self.w) |x| {
                const cell = self.cells.items[y * self.w + x];
                if (cell.cont) continue;
                if (ansi and !std.meta.eql(cell.st, prev)) {
                    try writeSgr(out, cell.st);
                    prev = cell.st;
                }
                var ub: [4]u8 = undefined;
                const ul = std.unicode.utf8Encode(cell.cp, &ub) catch 1;
                try out.writeAll(ub[0..ul]);
            }
        }
        if (ansi) try out.writeAll("\x1b[0m");
    }
};
fn writeSgr(w: *std.Io.Writer, st: Style) !void {
    try w.writeAll("\x1b[0");
    if (st.bold) try w.writeAll(";1");
    if (st.rev) try w.writeAll(";7");
    if (st.fg != .reset) try w.print(";{d}", .{@backingInt(st.fg)});
    if (st.bg != .reset) try w.print(";{d}", .{@backingInt(st.bg)});
    try w.writeByte('m');
}

const Page = enum(u8) {
    library = 0,
    playlists = 1,
    outputs = 2,
    settings = 3,
    overview = 4,
    const ALL = [_]Page{ .library, .playlists, .outputs, .settings, .overview };
    fn hotkey(self: Page) u8 {
        return '1' + @backingInt(self);
    }
    fn title(self: Page, lang: Lang) []const u8 {
        return switch (self) {
            .library => loc.pick(lang, "媒体库", "Library"),
            .playlists => loc.pick(lang, "播放列表", "Playlists"),
            .outputs => loc.pick(lang, "显示器", "Displays"),
            .settings => loc.pick(lang, "设置", "Settings"),
            .overview => loc.pick(lang, "总览", "Overview"),
        };
    }
};
const Focus = enum(u8) {
    nav = 0,
    list = 1,
    detail = 2,
    actions = 3,
    fn label(self: Focus, lang: Lang) []const u8 {
        return switch (self) {
            .nav => loc.pick(lang, "导航", "Nav"),
            .list => loc.pick(lang, "列表", "List"),
            .detail => loc.pick(lang, "详情", "Detail"),
            .actions => loc.pick(lang, "操作", "Actions"),
        };
    }
    fn next(self: Focus) Focus {
        return @fromBackingInt(@intCast((@backingInt(self) + 1) % 4));
    }
    fn prev(self: Focus) Focus {
        return @fromBackingInt(@intCast((@backingInt(self) + 3) % 4));
    }
};
const SubPage = enum(u8) {
    list = 0,
    detail = 1,
    actions = 2,
    fn label(self: SubPage, lang: Lang) []const u8 {
        return switch (self) {
            .list => loc.pick(lang, "列表", "List"),
            .detail => loc.pick(lang, "详情", "Detail"),
            .actions => loc.pick(lang, "操作", "Actions"),
        };
    }
};
const Tier = enum { tiny, small, medium, wide };
fn tierFor(w: usize, h: usize) Tier {
    if (w < 60 or h < 18) return .tiny;
    if (w < 80 or h < 24) return .small;
    if (w < 120 or h < 28) return .medium;
    return .wide;
}

const Filter = enum(u8) {
    all = 0,
    image = 1,
    video = 2,
    p1080 = 3,
    p1440 = 4,
    p2160 = 5,
    p4320 = 6,
    fav = 7,
    const ALL = [_]Filter{ .all, .image, .video, .p1080, .p1440, .p2160, .p4320, .fav };
    fn label(self: Filter, lang: Lang) []const u8 {
        return switch (self) {
            .all => loc.pick(lang, "全部", "All"),
            .image => loc.pick(lang, "图片", "Img"),
            .video => loc.pick(lang, "视频", "Vid"),
            .p1080 => "1080p+",
            .p1440 => "1440p+",
            .p2160 => "4K+",
            .p4320 => "8K+",
            .fav => loc.pick(lang, "收藏", "Fav"),
        };
    }
};
const SortBy = enum(u8) {
    name = 0,
    size = 1,
    mtime = 2,
    res = 3,
    fps = 4,
    fn label(self: SortBy, lang: Lang) []const u8 {
        return switch (self) {
            .name => loc.pick(lang, "名称", "Name"),
            .size => loc.pick(lang, "大小", "Size"),
            .mtime => loc.pick(lang, "修改时间", "Mod"),
            .res => loc.pick(lang, "分辨率", "Res"),
            .fps => loc.pick(lang, "帧率", "FPS"),
        };
    }
};
const Modal = union(enum) {
    none,
    help,
    source_manage,
    path_input,
    text_input: enum { playlist_name, source_new },
    path_text: []const u8,
    confirm: enum { source_save, playlist_delete },
};
const MediaItem = struct {
    id: []const u8,
    name: []const u8,
    path: []const u8,
    kind: []const u8,
    codec: []const u8,
    pix_fmt: []const u8,
    compat: []const u8,
    size_bytes: u64 = 0,
    width: u32 = 0,
    height: u32 = 0,
    fps: f64 = 0,
    duration_ms: u64 = 0,
    mtime: i64 = 0,
};
const OutputItem = struct {
    name: []const u8,
    mode: []const u8,
    state: []const u8,
    media: []const u8,
    decoder: []const u8,
    pause_reason: []const u8,
    connected: bool = true,
    pinned: bool = false,
    ok: u64 = 0,
    presented: u64 = 0,
    fit: u8 = 0,
    zoom: f64 = 1.0,
    ox: f64 = 0.0,
    oy: f64 = 0.0,
    rot_idx: u8 = 0,
    brightness: f64 = 1.0,
};
const PlaylistItem = struct {
    id: []const u8,
    name: []const u8,
    mode: []const u8,
    video_end: []const u8,
    output: []const u8,
    interval: u64 = 600,
    no_repeat: bool = true,
    entries: std.ArrayList([]const u8) = .empty,
    fn deinit(self: *PlaylistItem, gpa: std.mem.Allocator) void {
        self.entries.deinit(gpa);
    }
};
const SourceItem = struct {
    id: []const u8,
    path: []const u8,
    kind: []const u8,
    exists: bool = true,
    recursive: bool = true,
};
const JsonSnap = struct {
    arena: ?std.heap.ArenaAllocator = null,
    fn ensure(self: *JsonSnap, gpa: std.mem.Allocator) std.mem.Allocator {
        if (self.arena == null) self.arena = .init(gpa);
        return self.arena.?.allocator();
    }
    fn swap(self: *JsonSnap, next: std.heap.ArenaAllocator) void {
        if (self.arena) |*a| a.deinit();
        self.arena = next;
    }
    fn deinit(self: *JsonSnap) void {
        if (self.arena) |*a| a.deinit();
        self.arena = null;
    }
};
const TabHit = struct { page: Page, x0: usize, x1: usize };
const PillHit = struct { filter: Filter, x0: usize, x1: usize };
const FITS = [_][]const u8{ "cover", "contain", "stretch", "center" };
const ROTS = [_]u32{ 0, 90, 180, 270 };
const EFFECTS = [_][]const u8{ "fade", "slide", "wipe", "circle", "random", "none" };
const EASINGS = [_][]const u8{ "linear", "ease-in", "ease-out", "ease-in-out" };
const TONEMAPS = [_][]const u8{ "auto", "hable", "mobius", "reinhard", "none" };
const ENCODERS = [_][]const u8{ "auto", "gpu", "cpu" };
const SRC_KINDS = [_][]const u8{ "all", "image", "video" };
const SPARK = [_]u21{ '▁', '▂', '▃', '▄', '▅', '▆', '▇', '█' };
pub const TuiApp = struct {
    gpa: std.mem.Allocator,
    sock_path: []const u8,
    prefs_path: []const u8,
    config_path: []const u8 = "",
    media_dir: ?[]const u8 = null,
    env: *const std.process.Environ.Map,
    lang_pref: loc.Pref = .system,
    lang: Lang = .en,
    client: ?ipc.Client = null,
    sub_client: ?ipc.Client = null,
    online: bool = false,
    reconnect_tries: u32 = 0,
    page: Page = .library,
    focus: Focus = .list,
    focus_before_modal: Focus = .list,
    subpage: SubPage = .list,
    modal: Modal = .none,
    media: std.ArrayList(MediaItem) = .empty,
    filtered: std.ArrayList(usize) = .empty,
    favs: std.StringHashMap(void),
    status_snap: JsonSnap = .{},
    media_snap: JsonSnap = .{},
    pl_snap: JsonSnap = .{},
    src_snap: JsonSnap = .{},
    fav_snap: JsonSnap = .{},
    lib_cursor: usize = 0,
    lib_page: usize = 0,
    filter: Filter = .all,
    sort_by: SortBy = .name,
    search_focus: bool = false,
    search: std.ArrayList(u8) = .empty,
    apply_target: usize = 0,
    history: std.ArrayList([]u8) = .empty,
    playlists: std.ArrayList(PlaylistItem) = .empty,
    pl_cursor: usize = 0,
    pl_editing: bool = false,
    pl_entry_cursor: usize = 0,
    outputs: std.ArrayList(OutputItem) = .empty,
    out_cursor: usize = 0,
    cur_state: []const u8 = "Idle",
    cur_media: []const u8 = "-",
    cur_output: []const u8 = "-",
    cur_mode: []const u8 = "-",
    cur_decoder: []const u8 = "-",
    cur_pause: []const u8 = "",
    cur_backend: []const u8 = "wayland",
    cur_paused: bool = false,
    cur_pinned: bool = false,
    uptime_s: u64 = 0,
    fps: f64 = 0,
    cpu_pct: f64 = 0,
    mem_mib: f64 = 0,
    threads: u32 = 1,
    thumb_mib: f64 = 0,
    trans_mib: f64 = 0,
    commit_ok: u64 = 0,
    commit_fail: u64 = 0,
    commit_attempts: u64 = 0,
    drm_master: enum { na, yes, no, unknown } = .na,
    cpu_hist: [60]u16 = @splat(0),
    cpu_hist_head: usize = 0,
    cpu_hist_len: usize = 0,
    sources: std.ArrayList(SourceItem) = .empty,
    src_cursor: usize = 0,
    src_new_kind: u8 = 0,
    src_new_rec: bool = false,
    effect_idx: u8 = 0,
    easing_idx: u8 = 3,
    duration_ms: u32 = 350,
    tonemap_idx: u8 = 1,
    hdr_peak: u32 = 1000,
    encoder_idx: u8 = 0,
    dirty: bool = false,
    editor: std.ArrayList(u8) = .empty,
    toast_kind: enum { none, info, warn, err } = .none,
    toast_buf: [192]u8 = @splat(0),
    toast_len: usize = 0,
    recent_err: [192]u8 = @splat(0),
    recent_err_len: usize = 0,
    tab_hits: [5]TabHit = undefined,
    tab_hit_cnt: usize = 0,
    pill_hits: [8]PillHit = undefined,
    pill_hit_cnt: usize = 0,
    list_rect: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    detail_rect: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    list_row_y0: usize = 0,
    list_row_start: usize = 0,
    needs_render: bool = true,
    quit: bool = false,
    pub fn init(
        gpa: std.mem.Allocator,
        sock_path: []const u8,
        prefs_path: []const u8,
        config_path: []const u8,
        media_dir: ?[]const u8,
        lang_override: ?loc.Pref,
        env: *const std.process.Environ.Map,
    ) !TuiApp {
        var self: TuiApp = .{
            .gpa = gpa,
            .sock_path = sock_path,
            .prefs_path = prefs_path,
            .config_path = config_path,
            .media_dir = media_dir,
            .env = env,
            .favs = std.StringHashMap(void).init(gpa),
        };
        self.loadPrefs();
        self.lang = if (lang_override) |ov| loc.resolvePref(ov, env) else loc.resolve(null, self.lang_pref.wire(), env);
        return self;
    }
    inline fn t(self: *const TuiApp, zh: []const u8, en: []const u8) []const u8 {
        return loc.pick(self.lang, zh, en);
    }
    pub fn deinit(self: *TuiApp) void {
        if (self.client) |*c| c.close();
        if (self.sub_client) |*c| c.close();
        self.clearLists();
        self.media.deinit(self.gpa);
        self.filtered.deinit(self.gpa);
        self.favs.deinit();
        for (self.history.items) |h| self.gpa.free(h);
        self.history.deinit(self.gpa);
        self.playlists.deinit(self.gpa);
        self.outputs.deinit(self.gpa);
        self.sources.deinit(self.gpa);
        self.search.deinit(self.gpa);
        self.editor.deinit(self.gpa);
        self.status_snap.deinit();
        self.media_snap.deinit();
        self.pl_snap.deinit();
        self.src_snap.deinit();
        self.fav_snap.deinit();
    }
    fn clearLists(self: *TuiApp) void {
        self.media.clearRetainingCapacity();
        for (self.playlists.items) |*p| p.deinit(self.gpa);
        self.playlists.clearRetainingCapacity();
        self.outputs.clearRetainingCapacity();
        self.sources.clearRetainingCapacity();
    }
    fn setToast(self: *TuiApp, kind: @TypeOf(self.toast_kind), msg: []const u8) void {
        self.toast_kind = kind;
        const n = @min(self.toast_buf.len, msg.len);
        self.toast_len = if (std.fmt.bufPrint(&self.toast_buf, "{s}", .{msg[0..n]})) |s| s.len else |_| 0;
        if (kind == .err) {
            const en = @min(self.recent_err.len, msg.len);
            self.recent_err_len = if (std.fmt.bufPrint(&self.recent_err, "{s}", .{msg[0..en]})) |s| s.len else |_| 0;
        }
        self.needs_render = true;
    }
    fn connect(self: *TuiApp) void {
        if (self.client) |*c| c.close();
        if (self.sub_client) |*c| c.close();
        self.client = null;
        self.sub_client = null;
        self.reconnect_tries += 1;
        if (ipc.Client.connect(self.sock_path, 1500)) |cl| {
            self.client = cl;
            self.online = true;
            if (ipc.Client.connect(self.sock_path, 1500)) |scl| {
                var sub = scl;
                _ = sub.requestRaw(self.gpa, .subscribe, "{}") catch {};
                self.sub_client = sub;
            } else |_| {}
            self.refreshAll();
        } else |_| {
            self.online = false;
        }
        self.needs_render = true;
    }
    fn rpc(self: *TuiApp, method: proto.Method, params: []const u8) ?[]u8 {
        return self.rpcIn(self.gpa, method, params);
    }
    fn rpcIn(self: *TuiApp, alloc: std.mem.Allocator, method: proto.Method, params: []const u8) ?[]u8 {
        if (self.client == null) return null;
        const raw = self.client.?.requestRaw(alloc, method, params) catch {
            self.online = false;
            if (self.client) |*c| c.close();
            self.client = null;
            return null;
        };
        return raw;
    }
    fn refreshAll(self: *TuiApp) void {
        self.refreshStatus();
        self.refreshMedia();
        self.refreshPlaylists();
        self.refreshSources();
        self.refreshMediaOptions();
        self.refreshMetrics();
        self.needs_render = true;
    }
    fn refreshMediaOptions(self: *TuiApp) void {
        const raw = self.rpc(.get_media_options, "{}") orelse return;
        defer self.gpa.free(raw);
        var p = std.json.parseFromSlice(std.json.Value, self.gpa, raw, .{}) catch return;
        defer p.deinit();
        const rv = getResultObj(p.value) orelse return;
        const tm = jStr(rv, "hdr_tonemap", "hable");
        for (TONEMAPS, 0..) |tm_opt, i| if (std.mem.eql(u8, tm_opt, tm)) {
            self.tonemap_idx = @intCast(i);
            break;
        };
        const pk = jU64(rv, "hdr_peak_nits");
        if (pk >= 100 and pk <= 10000) self.hdr_peak = @intCast(pk);
        const enc = jStr(rv, "transcode_encoder", "auto");
        for (ENCODERS, 0..) |e, i| if (std.mem.eql(u8, e, enc)) {
            self.encoder_idx = @intCast(i);
            break;
        };
    }
    fn pushMediaOptions(self: *TuiApp) void {
        var b: [160]u8 = undefined;
        const p = std.fmt.bufPrint(&b, "{{\"hdr_tonemap\":\"{s}\",\"hdr_peak_nits\":{d},\"transcode_encoder\":\"{s}\"}}", .{ TONEMAPS[self.tonemap_idx], self.hdr_peak, ENCODERS[self.encoder_idx] }) catch return;
        if (self.rpc(.set_media_options, p)) |r| {
            defer self.gpa.free(r);
            if (!self.checkRpcToast(r, self.t("更新媒体选项失败", "Failed to update media options"))) return;
            self.dirty = true;
            self.needs_render = true;
        } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
    }
    fn refreshStatus(self: *TuiApp) void {
        var next_arena = std.heap.ArenaAllocator.init(self.gpa);
        const aa = next_arena.allocator();
        const raw = self.rpcIn(aa, .status, "{}") orelse {
            next_arena.deinit();
            return;
        };
        const val = std.json.parseFromSliceLeaky(std.json.Value, aa, raw, .{}) catch {
            next_arena.deinit();
            return;
        };
        const rv = getResultObj(val) orelse {
            next_arena.deinit();
            return;
        };
        self.status_snap.swap(next_arena);
        self.cur_state = jStr(rv, "state", "Idle");
        self.cur_media = jStr(rv, "media", "-");
        self.cur_output = jStr(rv, "output", "-");
        self.cur_mode = jStr(rv, "mode", "-");
        self.cur_decoder = jStr(rv, "decoder", "-");
        self.cur_backend = jStr(rv, "display_backend", "wayland");
        if (rv.get("commit")) |cm| if (cm == .object) {
            self.commit_ok = jU64(cm.object, "commit_success_total");
            self.commit_fail = jU64(cm.object, "failed");
            self.commit_attempts = jU64(cm.object, "attempts");
        };
        if (rv.get("master")) |mv| if (mv == .object) {
            if (mv.object.get("master")) |ms| {
                self.drm_master = if (ms == .bool) (if (ms.bool) .yes else .no) else .unknown;
            } else self.drm_master = .unknown;
        } else {
            self.drm_master = .na;
        } else {
            self.drm_master = .na;
        }
        self.cur_paused = jBool(rv, "paused");
        self.uptime_s = jU64(rv, "uptime_seconds");
        self.cur_pinned = false;
        self.cur_pause = "";
        self.outputs.clearRetainingCapacity();
        if (rv.get("channels")) |cv| if (cv == .array) {
            for (cv.array.items) |ch| if (ch == .object) {
                const co = ch.object;
                const pin = jBool(co, "pinned");
                const pr = jStr(co, "pause_reason", "");
                if (pin) self.cur_pinned = true;
                if (pr.len > 0 and self.cur_pause.len == 0) self.cur_pause = pr;
                var ok: u64 = 0;
                var pres: u64 = 0;
                var fps: f64 = 0;
                if (co.get("video")) |vv| if (vv == .object) {
                    ok = jU64(vv.object, "present_ok");
                    pres = jU64(vv.object, "presented");
                    fps = core.json_util.videoFps(vv.object);
                    if (fps > self.fps or self.outputs.items.len == 0) self.fps = fps;
                };
                if (self.commit_attempts == 0) self.commit_ok = ok;
                const o: OutputItem = .{
                    .name = jStr(co, "output", "-"),
                    .mode = jStr(co, "mode", self.cur_mode),
                    .state = jStr(co, "state", "-"),
                    .media = jStr(co, "media", "-"),
                    .decoder = jStr(co, "decoder", "-"),
                    .pause_reason = pr,
                    .connected = true,
                    .pinned = pin,
                    .ok = ok,
                    .presented = pres,
                };
                self.outputs.append(self.gpa, o) catch {};
            };
        };
        if (self.outputs.items.len > 0 and self.out_cursor >= self.outputs.items.len) self.out_cursor = self.outputs.items.len - 1;
    }
    fn refreshMetrics(self: *TuiApp) void {
        const raw = self.rpc(.get_metrics, "{}") orelse return;
        defer self.gpa.free(raw);
        var p = std.json.parseFromSlice(std.json.Value, self.gpa, raw, .{}) catch return;
        defer p.deinit();
        const rv = getResultObj(p.value) orelse return;
        const fps = jF64(rv, "fps");
        if (fps > 0) self.fps = fps;
        self.cpu_pct = jF64(rv, "cpu_percent");
        self.mem_mib = @as(f64, @floatFromInt(core.json_util.metricsMemBytes(rv))) / (1024.0 * 1024.0);
        const th = jU64(rv, "threads");
        if (th > 0) self.threads = @intCast(@min(th, 999));
        self.thumb_mib = @as(f64, @floatFromInt(core.json_util.metricsCacheBytes(rv, "thumb_disk_bytes", "thumb_cache_bytes"))) / (1024.0 * 1024.0);
        self.trans_mib = @as(f64, @floatFromInt(core.json_util.metricsCacheBytes(rv, "transcode_disk_bytes", "transcode_cache_bytes"))) / (1024.0 * 1024.0);
        const sample: u16 = @intFromFloat(std.math.clamp(self.cpu_pct * 10.0, 0.0, 1000.0));
        self.cpu_hist[(self.cpu_hist_head + self.cpu_hist_len) % self.cpu_hist.len] = sample;
        if (self.cpu_hist_len < self.cpu_hist.len) {
            self.cpu_hist_len += 1;
        } else {
            self.cpu_hist_head = (self.cpu_hist_head + 1) % self.cpu_hist.len;
        }
        self.needs_render = true;
    }
    fn refreshMedia(self: *TuiApp) void {
        if (self.client == null) return;
        var next_arena = std.heap.ArenaAllocator.init(self.gpa);
        const aa = next_arena.allocator();
        const raw = self.client.?.fetchMergedMediaJson(aa, 500) catch {
            self.online = false;
            if (self.client) |*cl| cl.close();
            self.client = null;
            next_arena.deinit();
            return;
        };
        const val = std.json.parseFromSliceLeaky(std.json.Value, aa, raw, .{}) catch {
            next_arena.deinit();
            return;
        };
        const rv = getResultObj(val) orelse {
            next_arena.deinit();
            return;
        };
        self.media_snap.swap(next_arena);
        self.media.clearRetainingCapacity();
        if (rv.get("items")) |arr| if (arr == .array) {
            for (arr.array.items) |it| if (it == .object) {
                const o = it.object;
                const det = if (o.get("details")) |dv| (if (dv == .object) dv.object else o) else o;
                const fps_mhz = jU64(det, "fps_millihz");
                const fps_val = if (fps_mhz > 0) @as(f64, @floatFromInt(fps_mhz)) / 1000.0 else jF64(det, "fps");
                const mi: MediaItem = .{
                    .id = jStr(o, "id", jStr(o, "path", "")),
                    .name = jStr(o, "name", "?"),
                    .path = jStr(o, "path", ""),
                    .kind = jStr(o, "kind", "image"),
                    .codec = jStr(det, "codec", "-"),
                    .pix_fmt = jStr(det, "pix_fmt", "-"),
                    .compat = jStr(o, "compat", "playable"),
                    .size_bytes = jU64(o, "size_bytes"),
                    .width = @intCast(jU64(det, "width")),
                    .height = @intCast(jU64(det, "height")),
                    .fps = fps_val,
                    .duration_ms = jU64(det, "duration_ms"),
                    .mtime = @intCast(jU64(o, "modified_unix")),
                };
                self.media.append(self.gpa, mi) catch {};
            };
        };
        self.rebuildFiltered();
    }
    fn refreshPlaylists(self: *TuiApp) void {
        var next_arena = std.heap.ArenaAllocator.init(self.gpa);
        const aa = next_arena.allocator();
        const raw = self.rpcIn(aa, .list_playlists, "{}") orelse {
            next_arena.deinit();
            return;
        };
        const val = std.json.parseFromSliceLeaky(std.json.Value, aa, raw, .{}) catch {
            next_arena.deinit();
            return;
        };
        const rv = getResultObj(val) orelse {
            next_arena.deinit();
            return;
        };
        self.pl_snap.swap(next_arena);
        for (self.playlists.items) |*pl| pl.deinit(self.gpa);
        self.playlists.clearRetainingCapacity();
        if (rv.get("playlists")) |arr| if (arr == .array) {
            for (arr.array.items) |it| if (it == .object) {
                const o = it.object;
                const iv_raw = jU64(o, "interval_seconds");
                var pl: PlaylistItem = .{
                    .id = jStr(o, "id", ""),
                    .name = jStr(o, "name", self.t("未命名", "Untitled")),
                    .mode = jStr(o, "mode", jStr(o, "order", "sequential")),
                    .video_end = jStr(o, "on_video_end", jStr(o, "video_end", "next")),
                    .output = jStr(o, "output", ""),
                    .interval = if (iv_raw > 0) iv_raw else 600,
                    .no_repeat = if (o.get("no_repeat")) |nv| (nv == .bool and nv.bool) else jBool(o, "avoid_repeat"),
                };
                if (o.get("entries")) |ea| if (ea == .array) {
                    for (ea.array.items) |ev| {
                        if (extractPlaylistEntry(ev)) |entry| {
                            pl.entries.append(self.gpa, entry) catch {};
                        }
                    }
                };
                self.playlists.append(self.gpa, pl) catch {};
            };
        };
        if (self.playlists.items.len > 0 and self.pl_cursor >= self.playlists.items.len) self.pl_cursor = self.playlists.items.len - 1;
    }
    fn refreshSources(self: *TuiApp) void {
        var next_arena = std.heap.ArenaAllocator.init(self.gpa);
        const aa = next_arena.allocator();
        const raw = self.rpcIn(aa, .list_sources, "{}") orelse {
            next_arena.deinit();
            return;
        };
        const val = std.json.parseFromSliceLeaky(std.json.Value, aa, raw, .{}) catch {
            next_arena.deinit();
            return;
        };
        const rv = getResultObj(val) orelse {
            next_arena.deinit();
            return;
        };
        self.src_snap.swap(next_arena);
        self.sources.clearRetainingCapacity();
        if (rv.get("sources")) |arr| if (arr == .array) {
            for (arr.array.items) |it| if (it == .object) {
                const o = it.object;
                const si: SourceItem = .{
                    .id = jStr(o, "id", jStr(o, "path", "")),
                    .path = jStr(o, "path", ""),
                    .kind = jStr(o, "kind", "all"),
                    .exists = if (o.get("available") orelse o.get("exists")) |ev| (ev == .bool and ev.bool) else true,
                    .recursive = jBool(o, "recursive"),
                };
                self.sources.append(self.gpa, si) catch {};
            };
        };
        if (self.sources.items.len > 0 and self.src_cursor >= self.sources.items.len) self.src_cursor = self.sources.items.len - 1;
    }
    fn rebuildFiltered(self: *TuiApp) void {
        self.filtered.clearRetainingCapacity();
        const q = self.search.items;
        for (self.media.items, 0..) |m, idx| {
            const ok = switch (self.filter) {
                .all => true,
                .image => std.mem.eql(u8, m.kind, "image"),
                .video => std.mem.eql(u8, m.kind, "video"),
                .p1080 => m.height >= 1080 or m.width >= 1920,
                .p1440 => m.height >= 1440 or m.width >= 2560,
                .p2160 => m.height >= 2160 or m.width >= 3840,
                .p4320 => m.height >= 4320 or m.width >= 7680,
                .fav => self.favs.contains(m.path),
            };
            if (!ok) continue;
            if (q.len > 0 and !containsIgnoreCase(m.name, q) and !containsIgnoreCase(m.path, q)) continue;
            self.filtered.append(self.gpa, idx) catch {};
        }
        const Ctx = struct { items: []const MediaItem, s: SortBy };
        std.mem.sort(usize, self.filtered.items, Ctx{ .items = self.media.items, .s = self.sort_by }, struct {
            fn lt(ctx: Ctx, a: usize, b: usize) bool {
                const ma = ctx.items[a];
                const mb = ctx.items[b];
                return switch (ctx.s) {
                    .name => std.ascii.lessThanIgnoreCase(ma.name, mb.name),
                    .size => ma.size_bytes > mb.size_bytes,
                    .mtime => ma.mtime > mb.mtime,
                    .res => (@as(u64, ma.width) * ma.height) > (@as(u64, mb.width) * mb.height),
                    .fps => ma.fps > mb.fps,
                };
            }
        }.lt);
        if (self.filtered.items.len == 0) {
            self.lib_cursor = 0;
            self.lib_page = 0;
        } else {
            if (self.lib_cursor >= self.filtered.items.len) self.lib_cursor = self.filtered.items.len - 1;
            self.lib_page = self.lib_cursor / 50;
        }
    }
    fn selectedMedia(self: *const TuiApp) ?*const MediaItem {
        if (self.lib_cursor >= self.filtered.items.len) return null;
        return &self.media.items[self.filtered.items[self.lib_cursor]];
    }
    fn loadPrefs(self: *TuiApp) void {
        if (self.prefs_path.len == 0) return;
        var prefs = cfg.Prefs.loadFile(self.gpa, self.prefs_path) catch return;
        defer prefs.deinit(self.gpa);
        self.lang_pref = loc.Pref.parse(prefs.locale) orelse .system;
        const aa = self.fav_snap.ensure(self.gpa);
        for (prefs.favorites.items) |fav| {
            const stored = core.pathguard.fmtInto(aa, "{s}", .{fav}) catch continue;
            self.favs.put(stored, {}) catch {};
        }
    }
    fn savePrefs(self: *TuiApp) void {
        if (self.prefs_path.len == 0) return;
        var prefs = cfg.Prefs.loadFile(self.gpa, self.prefs_path) catch return;
        defer prefs.deinit(self.gpa);
        prefs.locale = self.lang_pref.wire();
        prefs.favorites.clearRetainingCapacity();
        var it = self.favs.keyIterator();
        while (it.next()) |k| {
            const stored = prefs.intern(k.*) catch continue;
            prefs.favorites.append(self.gpa, stored) catch {};
        }
        prefs.saveAtomic(self.gpa, self.prefs_path) catch {};
    }
    fn cycleLocale(self: *TuiApp) void {
        self.lang_pref = self.lang_pref.next();
        self.lang = loc.resolvePref(self.lang_pref, self.env);
        self.savePrefs();
        const msg = switch (self.lang_pref) {
            .system => self.t("界面语言：跟随系统", "Language: Follow system"),
            .@"zh-Hans" => "界面语言：简体中文",
            .@"en-US" => "Language: English",
        };
        self.setToast(.info, msg);
    }
    fn checkRpcToast(self: *TuiApp, raw: []const u8, fallback_err: []const u8) bool {
        var eb: [192]u8 = undefined;
        return switch (parseRpcOutcome(self.gpa, raw, &eb)) {
            .ok => true,
            .needs_preparation => {
                self.setToast(.warn, self.t("媒体需要后台转码准备", "Media needs background transcoding"));
                return false;
            },
            .err => |msg| {
                self.setToast(.err, if (msg.len > 0) msg else fallback_err);
                return false;
            },
        };
    }
    fn prepareMedia(self: *TuiApp, path: []const u8) void {
        var b: std.Io.Writer.Allocating = .init(self.gpa);
        defer b.deinit();
        b.writer.writeAll("{\"path\":") catch return;
        cfg.writeJsonStr(&b.writer, path) catch return;
        b.writer.writeByte('}') catch return;
        if (self.rpc(.prepare_media, b.written())) |raw| {
            defer self.gpa.free(raw);
            if (self.checkRpcToast(raw, self.t("启动转码准备失败", "Failed to start media preparation"))) {
                self.setToast(.warn, self.t("媒体需要转码，已在后台准备…", "Media needs transcoding; preparing in background…"));
            }
        } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
    }
    fn applyWallpaper(self: *TuiApp, path: []const u8, output: ?[]const u8, pin: ?bool) void {
        if (self.cur_media.len > 1 and !std.mem.eql(u8, self.cur_media, path)) {
            if (self.history.items.len >= 64) self.gpa.free(self.history.orderedRemove(0));
            if (core.pathguard.fmtInto(self.gpa, "{s}", .{self.cur_media})) |d| self.history.append(self.gpa, d) catch self.gpa.free(d) else |_| {}
        }
        var b: std.Io.Writer.Allocating = .init(self.gpa);
        defer b.deinit();
        b.writer.writeAll("{\"path\":") catch return;
        cfg.writeJsonStr(&b.writer, path) catch return;
        if (output) |o| {
            b.writer.writeAll(",\"output\":") catch return;
            cfg.writeJsonStr(&b.writer, o) catch return;
        }
        if (pin) |pv| b.writer.print(",\"pin\":{}", .{pv}) catch return;
        b.writer.writeByte('}') catch return;
        if (self.rpc(.set_wallpaper, b.written())) |raw| {
            defer self.gpa.free(raw);
            var eb: [192]u8 = undefined;
            switch (parseRpcOutcome(self.gpa, raw, &eb)) {
                .ok => {
                    self.setToast(.info, self.t("已应用壁纸", "Wallpaper applied"));
                    self.refreshStatus();
                },
                .needs_preparation => self.prepareMedia(path),
                .err => |msg| self.setToast(.err, if (msg.len > 0) msg else self.t("应用壁纸被拒绝", "Wallpaper rejected")),
            }
        } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
    }
    fn pushTransform(self: *TuiApp) void {
        if (self.out_cursor >= self.outputs.items.len) return;
        const o = self.outputs.items[self.out_cursor];
        var b: std.Io.Writer.Allocating = .init(self.gpa);
        defer b.deinit();
        b.writer.writeAll("{\"output\":") catch return;
        cfg.writeJsonStr(&b.writer, o.name) catch return;
        b.writer.print(",\"fit\":\"{s}\",\"zoom\":{d:.2},\"offset_x\":{d:.0},\"offset_y\":{d:.0},\"rotation\":{d},\"brightness\":{d:.2}}}", .{
            FITS[o.fit],
            o.zoom,
            o.ox,
            o.oy,
            ROTS[o.rot_idx],
            o.brightness,
        }) catch return;
        if (self.rpc(.set_output_transform, b.written())) |r| {
            defer self.gpa.free(r);
            if (!self.checkRpcToast(r, self.t("实时适配被拒绝", "Live transform rejected"))) return;
            self.dirty = true;
            self.setToast(.info, self.t("实时适配已生效（按 S 保存到配置）", "Live transform applied (press S to save)"));
        } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
    }
    fn pushPlaylist(self: *TuiApp, pl: *const PlaylistItem) bool {
        var b: std.Io.Writer.Allocating = .init(self.gpa);
        defer b.deinit();
        b.writer.writeAll("{\"playlist_id\":") catch return false;
        cfg.writeJsonStr(&b.writer, pl.id) catch return false;
        b.writer.writeAll(",\"name\":") catch return false;
        cfg.writeJsonStr(&b.writer, pl.name) catch return false;
        b.writer.print(",\"mode\":\"{s}\",\"on_video_end\":\"{s}\",\"interval_seconds\":{d},\"no_repeat\":{}", .{
            pl.mode,
            pl.video_end,
            pl.interval,
            pl.no_repeat,
        }) catch return false;
        if (pl.output.len > 0) {
            b.writer.writeAll(",\"output\":") catch return false;
            cfg.writeJsonStr(&b.writer, pl.output) catch return false;
        }
        b.writer.writeAll(",\"entries\":[") catch return false;
        for (pl.entries.items, 0..) |e, i| {
            if (i > 0) b.writer.writeByte(',') catch return false;
            b.writer.writeAll("{\"media_id\":") catch return false;
            cfg.writeJsonStr(&b.writer, e) catch return false;
            b.writer.writeByte('}') catch return false;
        }
        b.writer.writeAll("]}") catch return false;
        if (self.rpc(.update_playlist, b.written())) |r| {
            defer self.gpa.free(r);
            if (!self.checkRpcToast(r, self.t("更新播放列表失败", "Failed to update playlist"))) return false;
            return true;
        }
        self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
        return false;
    }
    pub fn render(self: *TuiApp, cv: *Canvas, w: usize, h: usize) !void {
        try cv.clear(w, h);
        self.tab_hit_cnt = 0;
        self.pill_hit_cnt = 0;
        const tier = tierFor(w, h);
        if (tier == .tiny) {
            self.renderTiny(cv, w, h);
            return;
        }
        if (tier == .small) self.renderTopCompact(cv, w) else self.renderTabs(cv, w);
        const body: Rect = .{ .x = 0, .y = 1, .w = w, .h = h -| 2 };
        if (tier == .small) {
            self.list_rect = body;
            self.detail_rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
            switch (self.subpage) {
                .list => self.renderLeftPane(cv, body, true),
                .detail => self.renderRightPane(cv, body),
                .actions => self.renderActionsSubpage(cv, body),
            }
        } else {
            const pct: usize = if (tier == .wide) 62 else 58;
            const main_w = (w * pct) / 100;
            const left: Rect = .{ .x = 0, .y = body.y, .w = main_w, .h = body.h };
            const right: Rect = .{ .x = main_w + 1, .y = body.y, .w = w -| (main_w + 1), .h = body.h };
            self.list_rect = left;
            self.detail_rect = right;
            self.renderLeftPane(cv, left, false);
            self.renderRightPane(cv, right);
        }
        if (tier == .small) self.renderBottomSmall(cv, w, h - 1) else self.renderBottomBar(cv, w, h - 1);
        if (self.modal != .none) self.renderModal(cv, w, h);
    }
    fn renderTiny(self: *const TuiApp, cv: *Canvas, w: usize, h: usize) void {
        var b: [128]u8 = undefined;
        const s0 = if (self.lang == .zh)
            std.fmt.bufPrint(&b, "终端过小（当前 {d}x{d}，至少需要 60x18）", .{ w, h }) catch ""
        else
            std.fmt.bufPrint(&b, "Terminal too small ({d}x{d}, minimum 60x18)", .{ w, h }) catch "";
        _ = cv.putStr(0, 0, w, s0, S_WARN_B);
        if (h > 1) {
            const s1 = if (self.lang == .zh)
                std.fmt.bufPrint(&b, "状态：{s} · 输出：{s}", .{ self.cur_state, self.cur_decoder }) catch ""
            else
                std.fmt.bufPrint(&b, "State: {s} · Decoder: {s}", .{ self.cur_state, self.cur_decoder }) catch "";
            _ = cv.putStr(0, 1, w, s1, S_MUTED);
        }
        if (h > 2) {
            const s2 = if (self.lang == .zh)
                std.fmt.bufPrint(&b, "页面：{s}（按 1-5 可切）", .{self.page.title(self.lang)}) catch ""
            else
                std.fmt.bufPrint(&b, "Page: {s} (press 1-5 to switch)", .{self.page.title(self.lang)}) catch "";
            _ = cv.putStr(0, 2, w, s2, S_TEXT);
        }
        if (h > 3) _ = cv.putStr(0, 3, w, self.t("Q 退出 · ? 帮助 · 1-5 切页", "Q Quit · ? Help · 1-5 Pages"), S_ACCENT);
    }
    fn renderTabs(self: *TuiApp, cv: *Canvas, w: usize) void {
        var rb: [160]u8 = undefined;
        const p_tag = self.t("⏸ 暂停  ", "⏸ Paused  ");
        const pin_tag = self.t("📌 只放  ", "📌 Pin  ");
        const conn_tag = self.t("● 已连接", "● Online");
        const off_tag = self.t(" ✖ 已断线 ", " ✖ Offline ");
        const wide_hdr = w >= (if (self.lang == .en) @as(usize, 126) else 110);
        const right_s = if (!self.online) off_tag else blk: {
            var fb: [24]u8 = undefined;
            const fps_s = if (self.fps >= 0.5) std.fmt.bufPrint(&fb, "{d:.0} fps", .{self.fps}) catch "—" else "—";
            break :blk if (wide_hdr)
                std.fmt.bufPrint(&rb, "{s}{s}{s}  {s} · {d:.1}% · {d:.0} MiB ", .{
                    if (self.cur_paused) p_tag else "",
                    if (self.cur_pinned) pin_tag else "",
                    conn_tag,
                    fps_s,
                    self.cpu_pct,
                    self.mem_mib,
                }) catch conn_tag
            else
                std.fmt.bufPrint(&rb, "{s} · {s} ", .{ conn_tag, fps_s }) catch conn_tag;
        };
        const rw = displayWidth(right_s);
        const tab_lim = if (w > rw + 18) w - rw else w;
        var x: usize = 0;
        if (wide_hdr) x += cv.putStr(x, 0, tab_lim -| x, self.t(" ✦ 流光 ", " ✦ Liuguang "), S_ACCENT_B) else x += cv.putStr(x, 0, 1, " ", S_TEXT);
        for (Page.ALL) |pg| {
            var tb: [40]u8 = undefined;
            const active = pg == self.page;
            const star: []const u8 = if (active and self.dirty) "*" else "";
            const label = if (active)
                std.fmt.bufPrint(&tb, " ▸ {c} {s}{s} ", .{ pg.hotkey(), pg.title(self.lang), star }) catch ""
            else
                std.fmt.bufPrint(&tb, " {c} {s} ", .{ pg.hotkey(), pg.title(self.lang) }) catch "";
            const x0 = x;
            const used = cv.putStr(x, 0, tab_lim -| x, label, if (active) S_TAB_ACT else S_TEXT);
            x += used;
            if (self.tab_hit_cnt < self.tab_hits.len) {
                self.tab_hits[self.tab_hit_cnt] = .{ .page = pg, .x0 = x0, .x1 = x };
                self.tab_hit_cnt += 1;
            }
            if (x < tab_lim) x += cv.put(x, 0, ' ', S_TEXT);
        }
        if (w > rw + 18) {
            var rx = w - rw;
            if (!self.online) {
                _ = cv.putStr(rx, 0, rw, right_s, S_OFFLINE);
            } else {
                if (wide_hdr) {
                    if (self.cur_paused) rx += cv.putStr(rx, 0, w -| rx, p_tag, S_WARN_B);
                    if (self.cur_pinned) rx += cv.putStr(rx, 0, w -| rx, pin_tag, S_ACCENT_B);
                }
                rx += cv.putStr(rx, 0, w -| rx, conn_tag, S_OK_B);
                var tb2: [80]u8 = undefined;
                var fb2: [24]u8 = undefined;
                const fps_s = if (self.fps >= 0.5) std.fmt.bufPrint(&fb2, "{d:.0} fps", .{self.fps}) catch "—" else "—";
                const tele = if (wide_hdr) std.fmt.bufPrint(&tb2, "  {s} · {d:.1}% · {d:.0} MiB ", .{ fps_s, self.cpu_pct, self.mem_mib }) catch "" else std.fmt.bufPrint(&tb2, " · {s} ", .{fps_s}) catch "";
                _ = cv.putStr(rx, 0, w -| rx, tele, S_MUTED);
            }
        }
    }
    fn renderTopCompact(self: *const TuiApp, cv: *Canvas, w: usize) void {
        if (!self.online) cv.fill(.{ .x = 0, .y = 0, .w = w, .h = 1 }, S_OFFLINE);
        var x: usize = 0;
        x += cv.putStr(x, 0, w, " ✦ ", S_ACCENT_B);
        var tb: [48]u8 = undefined;
        x += cv.putStr(x, 0, w -| x, std.fmt.bufPrint(&tb, " {c} {s}{s} ", .{ self.page.hotkey(), self.page.title(self.lang), if (self.dirty) " *" else "" }) catch "", S_TAB_ACT);
        x += cv.putStr(x, 0, w -| x, if (self.online) self.t(" ● 已连接", " ● Online") else self.t(" ✖ 已断线", " ✖ Offline"), if (self.online) S_OK_B else S_ERR_B);
        var sb: [32]u8 = undefined;
        const sub = std.fmt.bufPrint(&sb, " [{s}] ←→ ", .{self.subpage.label(self.lang)}) catch "";
        const sw = displayWidth(sub);
        if (w > sw + x) _ = cv.putStr(w - sw, 0, sw, sub, S_ACCENT);
    }
    fn renderLeftPane(self: *TuiApp, cv: *Canvas, r: Rect, is_small: bool) void {
        switch (self.page) {
            .library => self.renderLibraryLeft(cv, r),
            .playlists => self.renderPlaylistsLeft(cv, r),
            .outputs => self.renderOutputsLeft(cv, r),
            .settings => self.renderSettingsLeft(cv, r),
            .overview => self.renderOverviewLeft(cv, r, is_small),
        }
    }
    fn renderRightPane(self: *TuiApp, cv: *Canvas, r: Rect) void {
        switch (self.page) {
            .library => self.renderLibraryRight(cv, r),
            .playlists => self.renderPlaylistsRight(cv, r),
            .outputs => self.renderOutputsRight(cv, r),
            .settings => self.renderSettingsRight(cv, r),
            .overview => self.renderOverviewRight(cv, r),
        }
    }
    fn renderLibraryLeft(self: *TuiApp, cv: *Canvas, r: Rect) void {
        const total = self.filtered.items.len;
        const pages = @max(1, (total + 49) / 50);
        var fb: [64]u8 = undefined;
        const foot = if (self.lang == .zh)
            (if (pages > 1) std.fmt.bufPrint(&fb, "{d}/{d} · 共 {d} 项 · PgUp/PgDn", .{ self.lib_page + 1, pages, total }) catch "" else std.fmt.bufPrint(&fb, "共 {d} 项", .{total}) catch "")
        else
            (if (pages > 1) std.fmt.bufPrint(&fb, "{d}/{d} · {d} items · PgUp/PgDn", .{ self.lib_page + 1, pages, total }) catch "" else std.fmt.bufPrint(&fb, "{d} items", .{total}) catch "");
        const inner = cv.drawBox(r, self.t("媒体库", "Library"), foot, self.focus == .list, false);
        if (inner.w == 0 or inner.h == 0) return;
        var y = inner.y;
        const show_pills = !self.search_focus and r.h >= 12;
        if (self.search_focus) {
            var sb: [160]u8 = undefined;
            const stxt = if (self.lang == .zh)
                std.fmt.bufPrint(&sb, " 搜索中：{s}▏  Enter 结束 · Esc 取消", .{self.search.items}) catch ""
            else
                std.fmt.bufPrint(&sb, " Search: {s}▏  Enter done · Esc cancel", .{self.search.items}) catch "";
            _ = cv.putStr(inner.x, y, inner.w, stxt, S_WARN_B);
            y += 1;
        } else if (show_pills and y + 2 < inner.y + inner.h) {
            var px = inner.x;
            for (Filter.ALL) |flt| {
                var pb: [24]u8 = undefined;
                const act = flt == self.filter;
                const s = std.fmt.bufPrint(&pb, " {s} ", .{flt.label(self.lang)}) catch "";
                const pw = displayWidth(s);
                if (px + pw + 1 > inner.x + inner.w) break;
                const x0 = px;
                px += cv.putStr(px, y, inner.x + inner.w - px, s, if (act) S_TAB_ACT else S_MUTED);
                if (self.pill_hit_cnt < self.pill_hits.len) {
                    self.pill_hits[self.pill_hit_cnt] = .{ .filter = flt, .x0 = x0, .x1 = px };
                    self.pill_hit_cnt += 1;
                }
                if (px < inner.x + inner.w) px += cv.put(px, y, ' ', S_TEXT);
            }
            var sortb: [32]u8 = undefined;
            const ss = if (self.lang == .zh)
                std.fmt.bufPrint(&sortb, "  排序:{s} (O)", .{self.sort_by.label(self.lang)}) catch ""
            else
                std.fmt.bufPrint(&sortb, "  Sort:{s} (O)", .{self.sort_by.label(self.lang)}) catch "";
            if (px + displayWidth(ss) <= inner.x + inner.w) _ = cv.putStr(px, y, inner.x + inner.w - px, ss, S_MUTED);
            y += 1;
            cv.putRule(inner.x, y, inner.w);
            y += 1;
        }
        if ((!show_pills or self.search.items.len > 0) and y < inner.y + inner.h) {
            var hb: [160]u8 = undefined;
            const hs = if (self.lang == .zh)
                std.fmt.bufPrint(&hb, "筛选 {s} · 排序 {s} · 第 {d}/{d} 页 · 共 {d} 项{s}{s}", .{
                    self.filter.label(self.lang), self.sort_by.label(self.lang), self.lib_page + 1, pages, total,
                    if (self.search.items.len > 0) " 搜索「" else "",
                    self.search.items,
                }) catch ""
            else
                std.fmt.bufPrint(&hb, "Filter {s} · Sort {s} · Page {d}/{d} · {d} items{s}{s}", .{
                    self.filter.label(self.lang),                      self.sort_by.label(self.lang), self.lib_page + 1, pages, total,
                    if (self.search.items.len > 0) " Query: " else "", self.search.items,
                }) catch "";
            _ = cv.putStr(inner.x, y, inner.w, hs, S_MUTED);
            y += 1;
        }
        if (!self.online and y < inner.y + inner.h) {
            _ = cv.putStr(inner.x, y, inner.w, self.t("✖ 守护进程离线（按 e 重连）", "✖ Daemon offline (press e to reconnect)"), S_ERR_B);
            y += 1;
        }
        const body_h = (inner.y + inner.h) -| y;
        self.list_row_y0 = y;
        if (total == 0) {
            self.list_row_start = 0;
            if (body_h > 0) _ = cv.putStr(inner.x, y, inner.w, if (self.online) self.t("（媒体库为空：按 I 输入绝对路径，或 R 重扫来源）", "(Library empty: press I for path, or R to rescan)") else self.t("（离线：按 e 重连）", "(Offline: press e to reconnect)"), S_WARN);
            return;
        }
        const page_start = self.lib_page * 50;
        const page_end = @min(total, page_start + 50);
        const rel_cur = self.lib_cursor -| page_start;
        const win_start = page_start + (if (rel_cur >= body_h) rel_cur - body_h + 1 else 0);
        self.list_row_start = win_start;
        cv.drawScrollbar(r, win_start - page_start, page_end - page_start, body_h);
        var row: usize = 0;
        while (row < body_h and win_start + row < page_end) : (row += 1) {
            const fidx = win_start + row;
            const m = self.media.items[self.filtered.items[fidx]];
            const sel = fidx == self.lib_cursor;
            const is_act = std.mem.eql(u8, m.path, self.cur_media);
            const is_fav = self.favs.contains(m.path);
            const ry = y + row;
            if (sel) cv.fill(.{ .x = inner.x, .y = ry, .w = inner.w, .h = 1 }, S_SEL);
            var szb: [24]u8 = undefined;
            var sufb: [64]u8 = undefined;
            const kind_s: []const u8 = loc.mediaKindLabel(self.lang, m.kind);
            const suf = if (m.fps >= 0.5)
                std.fmt.bufPrint(&sufb, "{s} ▶{d:.0} · {s}", .{ kind_s, m.fps, fmtSize(&szb, m.size_bytes) }) catch ""
            else
                std.fmt.bufPrint(&sufb, "{s} · {s}", .{ kind_s, fmtSize(&szb, m.size_bytes) }) catch "";
            const sufw = displayWidth(suf);
            const left_lim = if (inner.w > sufw + 8) inner.w - sufw - 2 else inner.w;
            var cx = inner.x;
            const base_st = if (sel) S_SEL else S_TEXT;
            cx += cv.putStr(cx, ry, inner.w, if (sel) "▍" else " ", if (sel) S_SEL else S_ACCENT);
            var nb: [16]u8 = undefined;
            cx += cv.putStr(cx, ry, inner.x + left_lim -| cx, std.fmt.bufPrint(&nb, "{d:0>2} ", .{fidx + 1}) catch "", if (sel) S_SEL else S_MUTED);
            if (is_act) cx += cv.putStr(cx, ry, inner.x + left_lim -| cx, "● ", if (sel) S_SEL else S_OK_B);
            if (is_fav) cx += cv.putStr(cx, ry, inner.x + left_lim -| cx, "★ ", if (sel) S_SEL else S_WARN_B);
            if (is_act and self.cur_pinned) cx += cv.putStr(cx, ry, inner.x + left_lim -| cx, "📌 ", if (sel) S_SEL else S_ACCENT_B);
            _ = cv.putStr(cx, ry, inner.x + left_lim -| cx, m.name, if (sel) S_SEL else if (is_act) S_OK_B else base_st);
            if (inner.w > sufw + 8) {
                const sx = inner.x + inner.w - sufw;
                if (sel) {
                    _ = cv.putStr(sx, ry, sufw, suf, S_SEL);
                } else {
                    const kw = cv.putStr(sx, ry, sufw, kind_s, if (std.mem.eql(u8, m.kind, "video")) S_VIDEO else S_ACCENT);
                    _ = cv.putStr(sx + kw, ry, sufw -| kw, suf[kind_s.len..], S_MUTED);
                }
            }
        }
    }
    fn renderLibraryRight(self: *const TuiApp, cv: *Canvas, r: Rect) void {
        const foc = self.focus == .detail;
        if (r.h >= 20) {
            const bot_h: usize = 8;
            const top_r: Rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h - bot_h };
            const bot_r: Rect = .{ .x = r.x, .y = r.y + r.h - bot_h, .w = r.w, .h = bot_h };
            const ti = cv.drawBox(top_r, self.t("属性", "Details"), "", foc, false);
            self.drawMediaProps(cv, ti);
            const bi = cv.drawBox(bot_r, self.t("当前播放与适配", "Now Playing & Fit"), "", false, false);
            self.drawPlaybackCard(cv, bi);
        } else {
            const inner = cv.drawBox(r, self.t("属性与适配", "Details & Fit"), "", foc, false);
            self.drawMediaProps(cv, inner);
        }
    }
    fn drawMediaProps(self: *const TuiApp, cv: *Canvas, r: Rect) void {
        if (r.w == 0 or r.h == 0) return;
        const m = self.selectedMedia() orelse {
            _ = cv.putStr(r.x, r.y, r.w, self.t("（未选中媒体）", "(No media selected)"), S_MUTED);
            return;
        };
        const kw: usize = if (self.lang == .en) 10 else 6;
        var y = r.y;
        _ = cv.putStr(r.x, y, r.w, m.name, S_TITLE_U);
        y += 1;
        if (y >= r.y + r.h) return;
        var b: [96]u8 = undefined;
        var sb: [24]u8 = undefined;
        _ = cv.putStr(r.x, y, r.w, std.fmt.bufPrint(&b, "{s} · {s}", .{ loc.mediaKindLabel(self.lang, m.kind), fmtSize(&sb, m.size_bytes) }) catch "", S_MUTED);
        y += 1;
        if (y < r.y + r.h) {
            var cx = r.x;
            if (std.mem.eql(u8, m.path, self.cur_media)) cx += cv.putStr(cx, y, r.x + r.w -| cx, self.t("● 正在使用  ", "● Active  "), S_OK_B);
            if (self.favs.contains(m.path)) cx += cv.putStr(cx, y, r.x + r.w -| cx, self.t("★ 已收藏  ", "★ Favorite  "), S_WARN_B);
            if (std.mem.eql(u8, m.path, self.cur_media) and self.cur_pinned) cx += cv.putStr(cx, y, r.x + r.w -| cx, self.t("📌 只放  ", "📌 Pinned  "), S_ACCENT_B);
            if (std.mem.eql(u8, m.compat, "needs_conversion")) cx += cv.putStr(cx, y, r.x + r.w -| cx, self.t("⚠ 需转码", "⚠ Transcode"), S_WARN_B) else if (std.mem.eql(u8, m.compat, "unsupported")) cx += cv.putStr(cx, y, r.x + r.w -| cx, self.t("✘ 不支持", "✘ Unsupported"), S_ERR_B);
            y += 1;
        }
        y += 1;
        if (y < r.y + r.h) {
            const res = if (m.fps >= 0.5) std.fmt.bufPrint(&b, "{d} × {d} · {d:.0} fps", .{ m.width, m.height, m.fps }) catch "-" else std.fmt.bufPrint(&b, "{d} × {d}", .{ m.width, m.height }) catch "-";
            cv.drawKv(r.x, y, r.w, self.t("分辨率", "Resolution"), kw, res, S_TEXT);
            y += 1;
        }
        if (y < r.y + r.h) {
            const cod = if (m.duration_ms > 0) std.fmt.bufPrint(&b, "{s} · {s} · {d}s", .{ m.codec, m.pix_fmt, m.duration_ms / 1000 }) catch "-" else std.fmt.bufPrint(&b, "{s} · {s}", .{ m.codec, m.pix_fmt }) catch "-";
            cv.drawKv(r.x, y, r.w, self.t("编码", "Codec"), kw, cod, S_TEXT);
            y += 2;
        }
        if (y < r.y + r.h) {
            _ = cv.putStr(r.x, y, r.w, self.t("路径", "Path"), S_MUTED);
            y += 1;
        }
        if (y < r.y + r.h) _ = cv.putStr(r.x, y, r.w, m.path, S_TEXT);
    }
    fn drawPlaybackCard(self: *const TuiApp, cv: *Canvas, r: Rect) void {
        if (r.w == 0 or r.h == 0) return;
        const kw: usize = if (self.lang == .en) 7 else 6;
        var y = r.y;
        const icon: []const u8 = if (!self.online) "✖" else if (self.cur_paused) "⏸" else if (std.mem.eql(u8, self.cur_state, "VideoPlaying")) "▶" else "■";
        var b: [128]u8 = undefined;
        _ = cv.putStr(r.x, y, r.w, std.fmt.bufPrint(&b, " {s} {s}", .{ icon, std.fs.path.basename(self.cur_media) }) catch "", S_TITLE_U);
        y += 1;
        if (y < r.y + r.h) {
            cv.drawKv(r.x, y, r.w, self.t("输出", "Output"), kw, std.fmt.bufPrint(&b, "{s} · {s}", .{ self.cur_output, self.cur_state }) catch "-", S_TEXT);
            y += 1;
        }
        if (y < r.y + r.h) {
            const tgt: []const u8 = if (self.apply_target == 0) self.t("默认输出", "Default") else if (self.apply_target <= self.outputs.items.len) self.outputs.items[self.apply_target - 1].name else self.t("全部显示器", "All displays");
            cv.drawKv(r.x, y, r.w, self.t("目标", "Target"), kw, tgt, S_ACCENT);
            y += 1;
        }
        const fit_i: usize = if (self.out_cursor < self.outputs.items.len) self.outputs.items[self.out_cursor].fit else 0;
        const zoom: f64 = if (self.out_cursor < self.outputs.items.len) self.outputs.items[self.out_cursor].zoom else 1.0;
        const bri: f64 = if (self.out_cursor < self.outputs.items.len) self.outputs.items[self.out_cursor].brightness else 1.0;
        if (y < r.y + r.h) {
            cv.drawKv(r.x, y, r.w, self.t("适配", "Fit"), kw, std.fmt.bufPrint(&b, "{s} · {d:.2}×", .{ loc.fitLabelIdx(self.lang, fit_i), zoom }) catch "-", S_TEXT);
            y += 1;
        }
        if (y < r.y + r.h) {
            const bx = r.x + cv.putStr(r.x, y, 10, self.t(" 亮度    ", " Bright  "), S_MUTED);
            const bw = std.math.clamp((r.x + r.w) -| (bx + 7), 6, 14);
            const x2 = bx + cv.drawBar(bx, y, bw, bri, S_ACCENT);
            _ = cv.putStr(x2, y, r.x + r.w -| x2, std.fmt.bufPrint(&b, " {d:.0}%", .{bri * 100.0}) catch "", S_TEXT);
        }
    }
    fn renderPlaylistsLeft(self: *TuiApp, cv: *Canvas, r: Rect) void {
        var fb: [32]u8 = undefined;
        const foot = if (self.lang == .zh)
            std.fmt.bufPrint(&fb, "共 {d} 个", .{self.playlists.items.len}) catch ""
        else
            std.fmt.bufPrint(&fb, "{d} total", .{self.playlists.items.len}) catch "";
        const inner = cv.drawBox(r, self.t("播放列表", "Playlists"), foot, self.focus == .list, false);
        if (inner.w == 0 or inner.h == 0) return;
        var y = inner.y;
        const pm: u8 = if (self.pl_cursor < self.playlists.items.len) blk: {
            const p = self.playlists.items[self.pl_cursor];
            break :blk if (std.mem.eql(u8, p.mode, "random") or std.mem.eql(u8, p.mode, "shuffle")) @as(u8, 2) else if (std.mem.eql(u8, p.video_end, "next")) @as(u8, 1) else @as(u8, 0);
        } else 0;
        var cx = inner.x;
        cx += cv.putStr(cx, y, inner.w, self.t(" 播放模式: ", " Mode: "), S_MUTED);
        const modes_zh = [_][]const u8{ "单视频循环", "顺序循环", "随机播放" };
        const modes_en = [_][]const u8{ "Loop One", "Sequential", "Shuffle" };
        const modes = if (self.lang == .zh) &modes_zh else &modes_en;
        for (modes, 0..) |ml, mi| {
            var mb: [32]u8 = undefined;
            const s = std.fmt.bufPrint(&mb, " {s} ", .{ml}) catch "";
            cx += cv.putStr(cx, y, inner.x + inner.w -| cx, s, if (mi == pm) S_TAB_ACT else S_MUTED);
            if (cx < inner.x + inner.w) cx += cv.put(cx, y, ' ', S_TEXT);
        }
        _ = cv.putStr(cx, y, inner.x + inner.w -| cx, if (self.playlists.items.len == 0) self.t(" （按 n 新建）", " (press n: new)") else self.t(" ←→ 切换", " ←→ switch"), if (self.playlists.items.len == 0) S_WARN else S_MUTED);
        y += 1;
        if (y < inner.y + inner.h) {
            cv.putRule(inner.x, y, inner.w);
            y += 1;
        }
        self.list_row_y0 = y;
        self.list_row_start = 0;
        for (self.playlists.items, 0..) |pl, i| {
            if (y >= inner.y + inner.h) break;
            const sel = i == self.pl_cursor;
            var lb: [160]u8 = undefined;
            const row_s = if (self.lang == .zh)
                std.fmt.bufPrint(&lb, "{s} {s} · {d} 项 · {s} · {d}s", .{ if (sel) "▍" else " ", pl.name, pl.entries.items.len, pl.mode, pl.interval }) catch ""
            else
                std.fmt.bufPrint(&lb, "{s} {s} · {d} items · {s} · {d}s", .{ if (sel) "▍" else " ", pl.name, pl.entries.items.len, pl.mode, pl.interval }) catch "";
            if (sel) cv.putPadded(inner.x, y, inner.w, row_s, S_SEL) else _ = cv.putStr(inner.x, y, inner.w, row_s, S_TEXT);
            y += 1;
        }
        if (self.pl_editing and self.pl_cursor < self.playlists.items.len and y + 2 < inner.y + inner.h) {
            y += 1;
            const pl = self.playlists.items[self.pl_cursor];
            var eb: [128]u8 = undefined;
            const ed_s = if (self.lang == .zh) std.fmt.bufPrint(&eb, " ✎ 编辑中：{s}", .{pl.name}) catch "" else std.fmt.bufPrint(&eb, " ✎ Editing: {s}", .{pl.name}) catch "";
            _ = cv.putStr(inner.x, y, inner.w, ed_s, S_WARN_B);
            y += 1;
            if (y < inner.y + inner.h) _ = cv.putStr(inner.x, y, inner.w, self.t(" [A] 应用运行时  [S] 保存  [N] 改名  [c] 清空  [Esc] 放弃", " [A] Apply  [S] Save  [N] Rename  [c] Clear  [Esc] Discard"), S_ACCENT);
        }
    }
    fn renderPlaylistsRight(self: *const TuiApp, cv: *Canvas, r: Rect) void {
        const inner = cv.drawBox(r, self.t("列表详情", "Playlist Details"), "", self.focus == .detail, false);
        if (inner.w == 0 or inner.h == 0) return;
        if (self.pl_cursor >= self.playlists.items.len) {
            _ = cv.putStr(inner.x, inner.y, inner.w, self.t("（暂无播放列表，按 n 新建）", "(No playlists yet; press n to create)"), S_MUTED);
            return;
        }
        const pl = self.playlists.items[self.pl_cursor];
        var y = inner.y;
        var b: [128]u8 = undefined;
        const hdr = if (self.pl_editing) (if (self.lang == .zh) std.fmt.bufPrint(&b, " ✎ 编辑：{s}", .{pl.name}) catch pl.name else std.fmt.bufPrint(&b, " ✎ Edit: {s}", .{pl.name}) catch pl.name) else pl.name;
        _ = cv.putStr(inner.x, y, inner.w, hdr, if (self.pl_editing) S_WARN_B else S_TITLE_U);
        y += 1;
        if (y < inner.y + inner.h) {
            cv.drawKv(inner.x, y, inner.w, "ID", 10, pl.id, S_TEXT);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            const cnt = if (self.lang == .zh) std.fmt.bufPrint(&b, "{d} 项", .{pl.entries.items.len}) catch "-" else std.fmt.bufPrint(&b, "{d} items", .{pl.entries.items.len}) catch "-";
            cv.drawKv(inner.x, y, inner.w, self.t("条目", "Items"), 10, cnt, S_TEXT);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            cv.drawKv(inner.x, y, inner.w, self.t("模式", "Order"), 10, pl.mode, S_TEXT);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            const ivs = if (self.lang == .zh) std.fmt.bufPrint(&b, "{d} 秒", .{pl.interval}) catch "-" else std.fmt.bufPrint(&b, "{d}s", .{pl.interval}) catch "-";
            cv.drawKv(inner.x, y, inner.w, self.t("间隔", "Interval"), 10, ivs, S_TEXT);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            cv.drawKv(inner.x, y, inner.w, self.t("播完行为", "On End"), 10, pl.video_end, S_TEXT);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            cv.drawKv(inner.x, y, inner.w, self.t("避免重复", "No Repeat"), 10, if (pl.no_repeat) self.t("开启 (r)", "On (r)") else self.t("关闭 (r)", "Off (r)"), if (pl.no_repeat) S_OK else S_MUTED);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            cv.drawKv(inner.x, y, inner.w, self.t("输出", "Output"), 10, if (pl.output.len > 0) pl.output else self.t("(默认)", "(default)"), S_TEXT);
            y += 2;
        }
        for (pl.entries.items, 0..) |e, ei| {
            if (y + 1 >= inner.y + inner.h) break;
            const sel = self.pl_editing and ei == self.pl_entry_cursor;
            const es = std.fmt.bufPrint(&b, "{s} {s}", .{ if (sel) "▍" else " ", std.fs.path.basename(e) }) catch e;
            if (sel) cv.putPadded(inner.x, y, inner.w, es, S_SEL) else _ = cv.putStr(inner.x, y, inner.w, es, S_TEXT);
            y += 1;
        }
        if (self.pl_editing and y < inner.y + inner.h) _ = cv.putStr(inner.x, inner.y + inner.h - 1, inner.w, self.t(" ⚠ A = 下发（只改运行时）；S 才写入配置", " ⚠ A = apply live; press S to save to config"), S_WARN);
    }
    fn renderOutputsLeft(self: *TuiApp, cv: *Canvas, r: Rect) void {
        var fb: [32]u8 = undefined;
        const foot = if (self.lang == .zh) std.fmt.bufPrint(&fb, "共 {d} 个输出", .{self.outputs.items.len}) catch "" else std.fmt.bufPrint(&fb, "{d} outputs", .{self.outputs.items.len}) catch "";
        const inner = cv.drawBox(r, self.t("显示器", "Displays"), foot, self.focus == .list, false);
        if (inner.w == 0 or inner.h == 0) return;
        var y = inner.y;
        self.list_row_y0 = y;
        self.list_row_start = 0;
        if (self.outputs.items.len == 0) {
            _ = cv.putStr(inner.x, y, inner.w, self.t("（暂无已连接显示器）", "(No connected displays)"), S_WARN);
            return;
        }
        for (self.outputs.items, 0..) |o, i| {
            if (y >= inner.y + inner.h) break;
            const sel = i == self.out_cursor;
            var lb: [180]u8 = undefined;
            const row = std.fmt.bufPrint(&lb, "{s} {s} · {s} · {s} · {s}{s}", .{
                if (sel) "▍" else if (o.connected) "●" else "○",
                o.name,
                if (o.pause_reason.len > 0) o.pause_reason else o.state,
                o.mode,
                std.fs.path.basename(o.media),
                if (o.pinned) self.t(" 📌只放", " 📌Pin") else "",
            }) catch "";
            if (sel) cv.putPadded(inner.x, y, inner.w, row, S_SEL) else _ = cv.putStr(inner.x, y, inner.w, row, if (o.connected) S_TEXT else S_MUTED);
            y += 1;
        }
        y += 1;
        if (y < inner.y + inner.h and self.out_cursor < self.outputs.items.len) {
            const bri = self.outputs.items[self.out_cursor].brightness;
            var bb: [48]u8 = undefined;
            const bl = if (self.lang == .zh) std.fmt.bufPrint(&bb, " 画面亮度  {d:.0}% ", .{bri * 100.0}) catch "" else std.fmt.bufPrint(&bb, " Brightness  {d:.0}% ", .{bri * 100.0}) catch "";
            const x2 = inner.x + cv.putStr(inner.x, y, inner.w, bl, S_MUTED);
            _ = cv.drawBar(x2, y, std.math.clamp(inner.w -| 22, 8, 18), bri / cfg.MAX_BRIGHTNESS, S_ACCENT);
        }
    }
    fn renderOutputsRight(self: *const TuiApp, cv: *Canvas, r: Rect) void {
        const inner = cv.drawBox(r, self.t("输出与实时适配", "Output & Live Transform"), "", self.focus == .detail, false);
        if (inner.w == 0 or inner.h == 0 or self.out_cursor >= self.outputs.items.len) return;
        const o = self.outputs.items[self.out_cursor];
        var y = inner.y;
        var b: [128]u8 = undefined;
        var cx = inner.x;
        cx += cv.putStr(cx, y, inner.w, std.fmt.bufPrint(&b, " {s}  ", .{o.name}) catch "", S_TITLE_U);
        cx += cv.putStr(cx, y, inner.x + inner.w -| cx, if (o.connected) self.t("● 已连接", "● Connected") else self.t("○ 已断开", "○ Disconnected"), if (o.connected) S_OK_B else S_MUTED);
        if (o.pinned) _ = cv.putStr(cx, y, inner.x + inner.w -| cx, self.t("  📌 只放这一项", "  📌 Pinned"), S_ACCENT_B);
        y += 1;
        if (y < inner.y + inner.h) {
            cv.drawKv(inner.x, y, inner.w, self.t("模式", "Mode"), 8, o.mode, S_TEXT);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            cv.drawKv(inner.x, y, inner.w, self.t("解码器", "Decoder"), 8, std.fmt.bufPrint(&b, "{s} · {s}", .{ o.state, o.decoder }) catch "-", S_VIDEO);
            y += 2;
        }
        if (y < inner.y + inner.h) {
            _ = cv.putStr(inner.x, y, inner.w, self.t(" 实时适配", " Live Transform"), S_MUTED);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            var px = inner.x + 1;
            for (FITS, 0..) |ft, fi| {
                const s = std.fmt.bufPrint(&b, " {s} ", .{ft}) catch "";
                px += cv.putStr(px, y, inner.x + inner.w -| px, s, if (fi == o.fit) S_TAB_ACT else S_MUTED);
                if (px < inner.x + inner.w) px += cv.put(px, y, ' ', S_TEXT);
            }
            y += 1;
        }
        if (y < inner.y + inner.h) {
            cv.drawKv(inner.x, y, inner.w, self.t("适配", "Fit"), 8, std.fmt.bufPrint(&b, "{s} · zoom {d:.2}× · offset ({d:.0}, {d:.0})", .{ loc.fitLabelIdx(self.lang, o.fit), o.zoom, o.ox, o.oy }) catch "-", S_TEXT);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            var px = inner.x + 1;
            px += cv.putStr(px, y, 10, self.t("旋转  ", "Rotate  "), S_MUTED);
            for (ROTS, 0..) |rt, ri| {
                px += cv.putStr(px, y, inner.x + inner.w -| px, std.fmt.bufPrint(&b, " {d}° ", .{rt}) catch "", if (ri == o.rot_idx) S_TAB_ACT else S_MUTED);
                if (px < inner.x + inner.w) px += cv.put(px, y, ' ', S_TEXT);
            }
            _ = cv.putStr(px, y, inner.x + inner.w -| px, " (X)", S_MUTED);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            var px = inner.x + 1;
            px += cv.putStr(px, y, 10, self.t("亮度  ", "Bright  "), S_MUTED);
            px += cv.drawBar(px, y, 10, o.brightness / cfg.MAX_BRIGHTNESS, S_ACCENT);
            _ = cv.putStr(px, y, inner.x + inner.w -| px, std.fmt.bufPrint(&b, " {d:.0}% (b/B)", .{o.brightness * 100.0}) catch "", S_TEXT);
            y += 1;
        }
        if (self.dirty and y < inner.y + inner.h) _ = cv.putStr(inner.x, y, inner.w, self.t("  * 有未保存改动（S 才会写入配置）", "  * Unsaved changes (press S to write config)"), S_WARN_B);
    }
    fn renderSettingsLeft(self: *TuiApp, cv: *Canvas, r: Rect) void {
        var fb: [32]u8 = undefined;
        const foot = if (self.lang == .zh) std.fmt.bufPrint(&fb, "来源 {d} 个", .{self.sources.items.len}) catch "" else std.fmt.bufPrint(&fb, "{d} sources", .{self.sources.items.len}) catch "";
        const inner = cv.drawBox(r, self.t("设置", "Settings"), foot, self.focus == .list, false);
        if (inner.w == 0 or inner.h == 0) return;
        var y = inner.y;
        var b: [128]u8 = undefined;
        const src_hdr = if (self.lang == .zh)
            std.fmt.bufPrint(&b, " ✦ 媒体来源  （{d} 个 · 新建 {s}/递归={s}）", .{ self.sources.items.len, SRC_KINDS[self.src_new_kind], if (self.src_new_rec) "是" else "否" }) catch ""
        else
            std.fmt.bufPrint(&b, " ✦ Media Sources  ({d} · new {s}/rec={s})", .{ self.sources.items.len, SRC_KINDS[self.src_new_kind], if (self.src_new_rec) "yes" else "no" }) catch "";
        _ = cv.putStr(inner.x, y, inner.w, src_hdr, S_ACCENT_B);
        y += 1;
        self.list_row_y0 = y;
        self.list_row_start = 0;
        const max_s = @min(self.sources.items.len, 4);
        for (0..max_s) |i| {
            if (y >= inner.y + inner.h) break;
            const s = self.sources.items[i];
            const sel = i == self.src_cursor;
            const row = std.fmt.bufPrint(&b, "{s} {s} {s} ({s}){s}", .{ if (sel) "▍" else " ", if (s.exists) "●" else "○", s.path, s.kind, if (!s.exists) self.t(" [缺失]", " [missing]") else "" }) catch "";
            if (sel) cv.putPadded(inner.x, y, inner.w, row, S_SEL) else _ = cv.putStr(inner.x, y, inner.w, row, S_TEXT);
            y += 1;
        }
        y += 1;
        if (y < inner.y + inner.h) {
            _ = cv.putStr(inner.x, y, inner.w, self.t(" ✦ 转场效果", " ✦ Transitions"), S_ACCENT_B);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            var px = inner.x + cv.putStr(inner.x, y, 12, self.t(" 效果   ", " Effect   "), S_MUTED);
            for (EFFECTS, 0..) |ef, ei| {
                px += cv.putStr(px, y, inner.x + inner.w -| px, std.fmt.bufPrint(&b, " {s} ", .{ef}) catch "", if (ei == self.effect_idx) S_TAB_ACT else S_MUTED);
                if (px < inner.x + inner.w) px += cv.put(px, y, ' ', S_TEXT);
            }
            _ = cv.putStr(px, y, inner.x + inner.w -| px, " ([ ])", S_MUTED);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            var px = inner.x + cv.putStr(inner.x, y, 12, self.t(" 缓动   ", " Easing   "), S_MUTED);
            for (EASINGS, 0..) |ea, ei| {
                px += cv.putStr(px, y, inner.x + inner.w -| px, std.fmt.bufPrint(&b, " {s} ", .{ea}) catch "", if (ei == self.easing_idx) S_TAB_ACT else S_MUTED);
                if (px < inner.x + inner.w) px += cv.put(px, y, ' ', S_TEXT);
            }
            _ = cv.putStr(px, y, inner.x + inner.w -| px, " ({ })", S_MUTED);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            var px = inner.x + cv.putStr(inner.x, y, 12, self.t(" 时长   ", " Duration "), S_MUTED);
            px += cv.drawBar(px, y, std.math.clamp(inner.w -| 28, 8, 20), @as(f64, @floatFromInt(self.duration_ms)) / 10000.0, S_ACCENT);
            _ = cv.putStr(px, y, inner.x + inner.w -| px, std.fmt.bufPrint(&b, "  {d} ms (< >)", .{self.duration_ms}) catch "", S_TEXT);
            y += 2;
        }
        if (y < inner.y + inner.h) {
            _ = cv.putStr(inner.x, y, inner.w, self.t(" ✦ 解码与 HDR", " ✦ Decode & HDR"), S_ACCENT_B);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            var px = inner.x + cv.putStr(inner.x, y, 14, self.t(" HDR 映射   ", " HDR Tone   "), S_MUTED);
            px += cv.putStr(px, y, inner.x + inner.w -| px, std.fmt.bufPrint(&b, " {s} ", .{TONEMAPS[self.tonemap_idx]}) catch "", S_ACCENT_B);
            const pk_s = if (self.lang == .zh) std.fmt.bufPrint(&b, " [t] 切换 · 峰值 {d} nits [(/) ]", .{self.hdr_peak}) catch "" else std.fmt.bufPrint(&b, " [t] cycle · Peak {d} nits [(/) ]", .{self.hdr_peak}) catch "";
            _ = cv.putStr(px, y, inner.x + inner.w -| px, pk_s, S_TEXT);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            var px = inner.x + cv.putStr(inner.x, y, 14, self.t(" 转码编码器 ", " Encoder    "), S_MUTED);
            px += cv.putStr(px, y, inner.x + inner.w -| px, std.fmt.bufPrint(&b, " {s} ", .{ENCODERS[self.encoder_idx]}) catch "", S_VIDEO);
            _ = cv.putStr(px, y, inner.x + inner.w -| px, self.t(" [e] 切换（auto / gpu / cpu）", " [e] cycle (auto / gpu / cpu)"), S_TEXT);
            y += 2;
        }
        if (y < inner.y + inner.h) {
            _ = cv.putStr(inner.x, y, inner.w, self.t(" ✦ 界面语言", " ✦ Interface Language"), S_ACCENT_B);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            var px = inner.x + cv.putStr(inner.x, y, 14, self.t(" 语言       ", " Language   "), S_MUTED);
            for (loc.Pref.ALL) |lp| {
                px += cv.putStr(px, y, inner.x + inner.w -| px, std.fmt.bufPrint(&b, " {s} ", .{lp.label(self.lang)}) catch "", if (lp == self.lang_pref) S_TAB_ACT else S_MUTED);
                if (px < inner.x + inner.w) px += cv.put(px, y, ' ', S_TEXT);
            }
            _ = cv.putStr(px, y, inner.x + inner.w -| px, " [g]", S_MUTED);
            y += 1;
        }
        if (self.dirty and y < inner.y + inner.h) _ = cv.putStr(inner.x, y, inner.w, self.t("  * 有未保存设置（按 S 写入配置）", "  * Unsaved settings (press S to save)"), S_WARN_B);
    }
    fn renderSettingsRight(self: *const TuiApp, cv: *Canvas, r: Rect) void {
        const inner = cv.drawBox(r, self.t("设置详情", "Settings Info"), "", self.focus == .detail, false);
        if (inner.w == 0 or inner.h == 0) return;
        var y = inner.y;
        _ = cv.putStr(inner.x, y, inner.w, self.t(" 转场可选效果（按 A 立即应用）", " Transition effects (press A to apply)"), S_MUTED);
        y += 1;
        const eff_desc_zh = [_][]const u8{ "淡入淡出", "滑动切入", "线性擦除", "中心扩散", "随机抽选", "关闭转场" };
        const eff_desc_en = [_][]const u8{ "Cross-fade", "Slide in", "Linear wipe", "Center iris", "Random pick", "Disable" };
        for (EFFECTS, 0..) |ef, ei| {
            if (y >= inner.y + inner.h) break;
            var b: [96]u8 = undefined;
            const desc = if (self.lang == .zh) eff_desc_zh[ei] else eff_desc_en[ei];
            const line = std.fmt.bufPrint(&b, "{s}{s}  {s}", .{ if (ei == self.effect_idx) "▸ " else "  ", ef, desc }) catch "";
            _ = cv.putStr(inner.x, y, inner.w, line, if (ei == self.effect_idx) S_OK else S_TEXT);
            y += 1;
        }
        y += 1;
        if (y < inner.y + inner.h) {
            _ = cv.putStr(inner.x, y, inner.w, self.t(" 配置文件与索引状态", " Config & Library Status"), S_MUTED);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            cv.drawKv(inner.x, y, inner.w, self.t("配置路径", "Config"), 10, if (self.config_path.len > 0) self.config_path else "~/.config/liuguang/config.toml", S_TEXT);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            const src_root = if (self.sources.items.len > 0) self.sources.items[0].path else if (self.media_dir) |md| md else "-";
            cv.drawKv(inner.x, y, inner.w, self.t("来源根", "Source"), 10, src_root, S_TEXT);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            cv.drawKv(inner.x, y, inner.w, self.t("扫描状态", "Scan"), 10, self.t("就绪", "Ready"), S_OK);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            var lb: [48]u8 = undefined;
            const ls = std.fmt.bufPrint(&lb, "{s} ({s})", .{ self.lang_pref.label(self.lang), self.lang.tag() }) catch self.lang.tag();
            cv.drawKv(inner.x, y, inner.w, self.t("界面语言", "Language"), 10, ls, S_ACCENT);
        }
    }
    fn renderOverviewLeft(self: *const TuiApp, cv: *Canvas, r: Rect, is_small: bool) void {
        var b: [160]u8 = undefined;
        const hero_h: usize = std.math.clamp(if (r.h < 16) r.h else if (!self.online) @as(usize, 7) else @as(usize, 6), 4, r.h);
        const hero_r: Rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = hero_h };
        const ch_foot = if (self.lang == .zh) std.fmt.bufPrint(&b, "通道 {d} 个", .{self.outputs.items.len}) catch "" else std.fmt.bufPrint(&b, "{d} channels", .{self.outputs.items.len}) catch "";
        const hi = cv.drawBox(hero_r, self.t("总览", "Overview"), ch_foot, self.focus == .list, false);
        var hy = hi.y;
        if (hy < hi.y + hi.h) {
            const badge: []const u8 = if (!self.online) self.t("✖ 已断线", "✖ Offline") else if (self.cur_paused) self.t("⏸ 已暂停", "⏸ Paused") else if (std.mem.eql(u8, self.cur_state, "VideoPlaying")) self.t("▶ 播放中", "▶ Playing") else if (std.mem.eql(u8, self.cur_state, "ImageStatic")) self.t("▣ 静态壁纸", "▣ Static") else self.t("■ 待命", "■ Idle");
            const bst = if (!self.online) S_ERR_B else if (self.cur_paused) S_WARN_B else S_OK_B;
            var cx = hi.x;
            cx += cv.putStr(cx, hy, hi.w, badge, bst);
            if (self.cur_pinned) cx += cv.putStr(cx, hy, hi.x + hi.w -| cx, self.t("  📌只放", "  📌Pin"), S_ACCENT_B);
            _ = cv.putStr(cx, hy, hi.x + hi.w -| cx, std.fmt.bufPrint(&b, "  {s}", .{std.fs.path.basename(self.cur_media)}) catch "", S_TITLE_U);
            hy += 1;
        }
        if (hy < hi.y + hi.h) {
            const ov_s = if (self.lang == .zh)
                std.fmt.bufPrint(&b, "{s} · {s} · {s} · 运行 {d}s", .{ self.cur_output, self.cur_mode, self.cur_decoder, self.uptime_s }) catch "-"
            else
                std.fmt.bufPrint(&b, "{s} · {s} · {s} · up {d}s", .{ self.cur_output, self.cur_mode, self.cur_decoder, self.uptime_s }) catch "-";
            cv.drawKv(hi.x, hy, hi.w, self.t("输出通道", "Channel"), 10, ov_s, S_TEXT);
            hy += 1;
        }
        if (hy < hi.y + hi.h) {
            const src_s = if (self.lang == .zh)
                std.fmt.bufPrint(&b, "媒体库 │ daemon: {s} │ 暂停: {s}", .{ self.cur_state, if (self.cur_pause.len > 0) self.cur_pause else "未暂停" }) catch "-"
            else
                std.fmt.bufPrint(&b, "Library │ daemon: {s} │ pause: {s}", .{ self.cur_state, if (self.cur_pause.len > 0) self.cur_pause else "none" }) catch "-";
            cv.drawKv(hi.x, hy, hi.w, self.t("播放来源", "Source"), 10, src_s, S_MUTED);
        }
        if (r.h < 16) return;
        const rem_y = r.y + hero_h;
        const rem_h = r.h -| hero_h;
        const tele_h: usize = @min(rem_h, if (r.h >= 26) @as(usize, 8) else @as(usize, 7));
        if (r.w >= 66) {
            const gw = (r.w * 55) / 100;
            const gr: Rect = .{ .x = r.x, .y = rem_y, .w = gw, .h = tele_h };
            const sr: Rect = .{ .x = r.x + gw + 1, .y = rem_y, .w = r.w -| (gw + 1), .h = tele_h };
            self.drawTelemetryCard(cv, gr, self.t("资源占用", "Resources"));
            self.drawSparklineCard(cv, sr);
        } else {
            self.drawTelemetryCard(cv, .{ .x = r.x, .y = rem_y, .w = r.w, .h = tele_h }, self.t("实时遥测", "Telemetry"));
        }
        const ctx_y = rem_y + tele_h;
        if (ctx_y + 4 <= r.y + r.h) {
            const cr: Rect = .{ .x = r.x, .y = ctx_y, .w = r.w, .h = (r.y + r.h) - ctx_y };
            const ci = cv.drawBox(cr, if (is_small) self.t("输出通道", "Outputs") else self.t("对账摘要", "Commit Summary"), if (is_small) self.t("3 显示器 · 4 设置", "3 Displays · 4 Settings") else "", false, false);
            if (ci.h > 0) {
                const cs = if (self.lang == .zh)
                    std.fmt.bufPrint(&b, "成功 {d} / 尝试 {d} / 失败 {d}", .{ self.commit_ok, @max(self.commit_attempts, self.commit_ok + self.commit_fail), self.commit_fail }) catch "-"
                else
                    std.fmt.bufPrint(&b, "ok {d} / attempts {d} / fail {d}", .{ self.commit_ok, @max(self.commit_attempts, self.commit_ok + self.commit_fail), self.commit_fail }) catch "-";
                cv.drawKv(ci.x, ci.y, ci.w, self.t("提交统计", "Commits"), 10, cs, S_TEXT);
            }
            if (ci.h > 1) {
                const ms = switch (self.drm_master) {
                    .na => self.t("-（非DRM）", "- (non-DRM)"),
                    .yes => "yes",
                    .no => self.t("NO（画面可能不更新）", "NO (display may not update)"),
                    .unknown => self.t("未知（待首帧）", "unknown (pending first frame)"),
                };
                cv.drawKv(ci.x, ci.y + 1, ci.w, self.t("后端与Master", "Backend/DRM"), 13, std.fmt.bufPrint(&b, "{s} · master={s}", .{ self.cur_backend, ms }) catch "-", S_MUTED);
            }
        }
    }
    fn drawTelemetryCard(self: *const TuiApp, cv: *Canvas, r: Rect, title: []const u8) void {
        const inner = cv.drawBox(r, title, "", false, false);
        if (inner.w < 14 or inner.h == 0) return;
        const bw = std.math.clamp(inner.w -| 24, 6, 18);
        var b: [64]u8 = undefined;
        var y = inner.y;
        if (y < inner.y + inner.h) {
            var cx = inner.x + cv.putStr(inner.x, y, 8, self.t(" 帧率  ", " FPS   "), S_MUTED);
            cx += cv.drawBar(cx, y, bw, self.fps / 60.0, S_OK);
            _ = cv.putStr(cx, y, inner.x + inner.w -| cx, std.fmt.bufPrint(&b, " {d:.0} fps", .{self.fps}) catch "", S_TEXT);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            var cx = inner.x + cv.putStr(inner.x, y, 8, " CPU   ", S_MUTED);
            cx += cv.drawBar(cx, y, bw, self.cpu_pct / 100.0, meterStyle(self.cpu_pct / 100.0));
            const cpu_s = if (self.lang == .zh) std.fmt.bufPrint(&b, " {d:.1}% ({d} 线程)", .{ self.cpu_pct, self.threads }) catch "" else std.fmt.bufPrint(&b, " {d:.1}% ({d} thr)", .{ self.cpu_pct, self.threads }) catch "";
            _ = cv.putStr(cx, y, inner.x + inner.w -| cx, cpu_s, S_TEXT);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            var cx = inner.x + cv.putStr(inner.x, y, 8, self.t(" 内存  ", " Mem   "), S_MUTED);
            cx += cv.drawBar(cx, y, bw, self.mem_mib / 512.0, meterStyle(self.mem_mib / 512.0));
            _ = cv.putStr(cx, y, inner.x + inner.w -| cx, std.fmt.bufPrint(&b, " {d:.1} MiB", .{self.mem_mib}) catch "", S_TEXT);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            const cs = if (self.lang == .zh)
                std.fmt.bufPrint(&b, "缩略图 {d:.1} MiB · 转码 {d:.1} MiB", .{ self.thumb_mib, self.trans_mib }) catch "-"
            else
                std.fmt.bufPrint(&b, "Thumbs {d:.1} MiB · Transcode {d:.1} MiB", .{ self.thumb_mib, self.trans_mib }) catch "-";
            cv.drawKv(inner.x, y, inner.w, self.t("缓存", "Cache"), 6, cs, S_MUTED);
        }
    }
    fn drawSparklineCard(self: *const TuiApp, cv: *Canvas, r: Rect) void {
        var tb: [64]u8 = undefined;
        const stitle = if (self.lang == .zh)
            std.fmt.bufPrint(&tb, "负载走势 · CPU {d:.1}% · {d:.0} fps", .{ self.cpu_pct, self.fps }) catch "负载走势"
        else
            std.fmt.bufPrint(&tb, "Load Trend · CPU {d:.1}% · {d:.0} fps", .{ self.cpu_pct, self.fps }) catch "Load Trend";
        const inner = cv.drawBox(r, stitle, "", false, false);
        if (inner.w == 0 or inner.h == 0) return;
        const n = @min(inner.w, self.cpu_hist_len);
        const start = self.cpu_hist_len - n;
        var max_v: u16 = 100;
        for (0..n) |i| {
            const v = self.cpu_hist[(self.cpu_hist_head + start + i) % self.cpu_hist.len];
            if (v > max_v) max_v = v;
        }
        const y_base = inner.y + inner.h - 1;
        for (0..n) |i| {
            const v = self.cpu_hist[(self.cpu_hist_head + start + i) % self.cpu_hist.len];
            const idx: usize = @min(7, (@as(usize, v) * 7) / max_v);
            _ = cv.put(inner.x + i, y_base, SPARK[idx], S_ACCENT);
        }
    }
    fn renderOverviewRight(self: *const TuiApp, cv: *Canvas, r: Rect) void {
        const inner = cv.drawBox(r, self.t("输出与关于", "Outputs & About"), "", self.focus == .detail, false);
        if (inner.w == 0 or inner.h == 0) return;
        var y = inner.y;
        var b: [128]u8 = undefined;
        for (self.outputs.items) |o| {
            if (y + 2 >= inner.y + inner.h) break;
            _ = cv.putStr(inner.x, y, inner.w, std.fmt.bufPrint(&b, " ● {s}  {s}", .{ o.name, o.state }) catch "", S_OK_B);
            y += 1;
            _ = cv.putStr(inner.x, y, inner.w, std.fmt.bufPrint(&b, "   {s} · {s}", .{ o.mode, o.decoder }) catch "", S_MUTED);
            y += 1;
        }
        y += 1;
        if (y < inner.y + inner.h) {
            _ = cv.putStr(inner.x, y, inner.w, self.t(" 关于与诊断（仅只读事实）", " About & Diagnostics (read-only)"), S_ACCENT_B);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            cv.drawKv(inner.x, y, inner.w, self.t("界面版本", "Version"), 10, core.version, S_TEXT);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            const proto_s = if (std.mem.eql(u8, self.cur_backend, "drm")) "DRM/KMS · IPC v1" else if (std.mem.eql(u8, self.cur_backend, "mock")) "Mock · IPC v1" else "Wayland · IPC v1";
            cv.drawKv(inner.x, y, inner.w, self.t("会话协议", "Protocol"), 10, proto_s, S_TEXT);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            cv.drawKv(inner.x, y, inner.w, self.t("硬解状态", "Decoder"), 10, self.cur_decoder, S_VIDEO);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            cv.drawKv(inner.x, y, inner.w, self.t("socket", "Socket"), 10, self.sock_path, S_MUTED);
            y += 1;
        }
        if (y < inner.y + inner.h) {
            if (self.recent_err_len > 0) cv.drawKv(inner.x, y, inner.w, self.t("最近错误", "Last Err"), 10, self.recent_err[0..self.recent_err_len], S_ERR) else _ = cv.putStr(inner.x, y, inner.w, self.t(" 最近错误：（无）", " Last Error: (none)"), S_MUTED);
        }
        if (inner.h >= 2) _ = cv.putStr(inner.x, inner.y + inner.h - 1, inner.w, self.t(" [e] 重连  [R] 重载  [S] 保存", " [e] Reconnect  [R] Reload  [S] Save"), S_ACCENT);
    }
    fn renderActionsSubpage(self: *const TuiApp, cv: *Canvas, r: Rect) void {
        const inner = cv.drawBox(r, self.t("操作", "Actions"), "", true, false);
        if (inner.w == 0 or inner.h == 0) return;
        var b: [96]u8 = undefined;
        const hdr = if (self.lang == .zh) std.fmt.bufPrint(&b, " {s} · 可用操作", .{self.page.title(self.lang)}) catch "" else std.fmt.bufPrint(&b, " {s} · Available Actions", .{self.page.title(self.lang)}) catch "";
        _ = cv.putStr(inner.x, inner.y, inner.w, hdr, S_ACCENT_B);
        if (inner.h > 2) _ = cv.putStr(inner.x, inner.y + 2, inner.w, self.pageHints(), S_TEXT);
        if (inner.h > 4) _ = cv.putStr(inner.x, inner.y + 4, inner.w, self.t(" ↑↓ 移动 · Enter 执行/应用 · Esc 返回 · ←→ 切子页", " ↑↓ Move · Enter Apply · Esc Back · ←→ Subpage"), S_MUTED);
    }
    fn pageHints(self: *const TuiApp) []const u8 {
        return switch (self.page) {
            .library => if (self.focus == .detail)
                self.t("[Esc] 返回列表  [Enter] 应用壁纸  [P] 只放  [*] 收藏  [a] 入列  [Y] 复制路径", "[Esc] Back  [Enter] Apply  [P] Pin  [*] Fav  [a] Enqueue  [Y] Copy Path")
            else
                self.t("[Enter] 应用  [P] 只放  [*] 收藏  [a] 入列  [/] 搜索  [F] 筛选  [I] 路径  [S] 来源管理", "[Enter] Apply  [P] Pin  [*] Fav  [a] Enqueue  [/] Search  [F] Filter  [I] Path  [S] Sources"),
            .playlists => if (self.pl_editing)
                self.t("[↑↓] 选择  [←→] 切模式  [a] 加入条目  [d] 移除  [c] 清空  [A] 应用  [S] 保存  [Esc] 放弃", "[↑↓] Select  [←→] Mode  [a] Add  [d] Remove  [c] Clear  [A] Apply  [S] Save  [Esc] Discard")
            else
                self.t("[↑↓] 选择  [←→] 切模式  [Enter] 播放  [a] 加入条目  [n] 新建  [e] 编辑  [D] 删除", "[↑↓] Select  [←→] Mode  [Enter] Play  [a] Add  [n] New  [e] Edit  [D] Delete"),
            .outputs => self.t("[↑↓] 选择输出  [Enter] 应用当前壁纸  [N] 下一张  [P] 只放  [b/B] 亮度  [0] 重置  [X] 旋转  [S] 保存", "[↑↓] Output  [Enter] Apply  [N] Next  [P] Pin  [b/B] Bright  [0] Reset  [X] Rotate  [S] Save"),
            .settings => self.t("[↑↓] 选来源  [a] 新增  [d] 删除  [g] 语言  [t] HDR  [e] 编码器  [[ ]] 转场  [A] 试用  [S] 保存", "[↑↓] Source  [a] Add  [d] Del  [g] Lang  [t] HDR  [e] Enc  [[ ]] Fx  [A] Test  [S] Save"),
            .overview => self.t("[Space] 暂停/继续  [Backspace] 上一张  [N] 下一张  [R] 重载配置  [e] 重连  [S] 保存配置", "[Space] Pause/Resume  [Bksp] Prev  [N] Next  [R] Reload  [e] Reconnect  [S] Save"),
        };
    }
    fn renderBottomBar(self: *const TuiApp, cv: *Canvas, w: usize, y: usize) void {
        var rb: [32]u8 = undefined;
        const right = if (self.lang == .zh) std.fmt.bufPrint(&rb, " 焦点 {s} ", .{self.focus.label(self.lang)}) catch "" else std.fmt.bufPrint(&rb, " Focus {s} ", .{self.focus.label(self.lang)}) catch "";
        const rw = displayWidth(right);
        const lim = w -| rw;
        if (self.toast_kind != .none and self.toast_len > 0) {
            const pfx: []const u8 = switch (self.toast_kind) {
                .err => " ✖ ",
                .warn => " ⚠ ",
                else => " ℹ ",
            };
            const st = switch (self.toast_kind) {
                .err => S_ERR_B,
                .warn => S_WARN_B,
                else => S_TEXT,
            };
            const x1 = cv.putStr(0, y, lim, pfx, st);
            _ = cv.putStr(x1, y, lim -| x1, self.toast_buf[0..self.toast_len], st);
        } else if (!self.online) {
            _ = cv.putStr(0, y, lim, self.t(" ✖ 已断线：数据可能不是最新（按 e 重连）", " ✖ Offline: data may be stale (press e to reconnect)"), S_ERR_B);
        } else {
            var cx: usize = cv.put(0, y, ' ', S_TEXT);
            cx += drawStyledHints(cv, cx, y, lim -| cx, self.pageHints());
            _ = drawStyledHints(cv, cx, y, lim -| cx, self.t("  1-5 切页  Tab 焦点  ? 帮助  Q 退出", "  1-5 Pages  Tab Focus  ? Help  Q Quit"));
        }
        if (w >= rw) _ = cv.putStr(w - rw, y, rw, right, S_MUTED);
    }
    fn renderBottomSmall(self: *const TuiApp, cv: *Canvas, w: usize, y: usize) void {
        if (self.toast_kind == .warn or self.toast_kind == .err) {
            self.renderBottomBar(cv, w, y);
            return;
        }
        var rb: [32]u8 = undefined;
        const right = if (self.lang == .zh) std.fmt.bufPrint(&rb, " 焦点:{s} ", .{self.focus.label(self.lang)}) catch "" else std.fmt.bufPrint(&rb, " Focus:{s} ", .{self.focus.label(self.lang)}) catch "";
        const rw = displayWidth(right);
        _ = drawStyledHints(cv, 1, y, w -| (rw + 1), self.pageHints());
        if (w >= rw) _ = cv.putStr(w - rw, y, rw, right, S_MUTED);
    }
    fn renderModal(self: *const TuiApp, cv: *Canvas, w: usize, h: usize) void {
        const mw = @min(w, std.math.clamp((w * 3) / 4, 24, 88));
        const mh: usize = @min(h, switch (self.modal) {
            .help => @as(usize, 24),
            .source_manage => @as(usize, 12),
            .path_input => @as(usize, 10),
            .text_input => @as(usize, 7),
            .path_text => @as(usize, 8),
            .confirm => @as(usize, 7),
            .none => return,
        });
        const r: Rect = .{ .x = (w - mw) / 2, .y = (h - mh) / 3, .w = mw, .h = mh };
        cv.fill(r, S_TEXT);
        const title: []const u8 = switch (self.modal) {
            .help => self.t("帮助", "Help"),
            .source_manage => self.t("来源管理", "Media Sources"),
            .path_input => self.t("输入服务器绝对路径", "Enter Absolute Path"),
            .text_input => |ti| if (ti == .playlist_name) self.t("重命名播放列表", "Rename Playlist") else self.t("新增媒体来源路径", "Add Media Source Path"),
            .path_text => self.t("完整路径（可手动选中复制）", "Full Path (select to copy)"),
            .confirm => self.t("确认", "Confirm"),
            .none => "",
        };
        const inner = cv.drawBox(r, title, self.t("Esc 关闭", "Esc Close"), true, true);
        if (inner.w == 0 or inner.h == 0) return;
        var y = inner.y;
        switch (self.modal) {
            .help => {
                const lines_zh = [_][]const u8{
                    self.pageHints(), "",
                    "全局快捷键：",
                    "  1-5         切换页面（媒体库 / 播放列表 / 显示器 / 设置 / 总览）",
                    "  Tab / S-Tab 切换焦点（导航 / 列表 / 详情 / 操作）",
                    "  ↑↓ / j k    移动光标 · PgUp / PgDn 翻页 · ←→ 切子页/上下张",
                    "  Space       暂停 / 继续播放 · N 下一张 · Backspace 上一张",
                    "  C / V       适配模式 · +/- 缩放 · h/l/K/J 偏移 · X 旋转 · b/B 亮度 · 0 重置",
                    "  [ / ]       转场效果 · { / } 缓动 · < / > 时长 · g 语言(设置页) · S 保存",
                    "  Q / Ctrl+C  退出 TUI（不会停止 liuguang 守护进程）",
                };
                const lines_en = [_][]const u8{
                    self.pageHints(),                                            "",
                    "Global Shortcuts:",                                         "  1-5         Switch page (Library / Playlists / Displays / Settings / Overview)",
                    "  Tab / S-Tab Cycle focus (Nav / List / Detail / Actions)",
                    "  ↑↓ / j k    Move cursor · PgUp / PgDn page · ←→ subpage / prev-next",
                    "  Space       Pause / resume · N next · Backspace previous",
                    "  C / V       Fit mode · +/- zoom · h/l/K/J offset · X rotate · b/B bright · 0 reset",
                    "  [ / ]       Transition · { / } easing · < / > duration · g lang (Settings) · S save",
                    "  Q / Ctrl+C  Quit TUI (daemon keeps running)",
                };
                const lines = if (self.lang == .zh) &lines_zh else &lines_en;
                for (lines) |ln| {
                    if (y >= inner.y + inner.h) break;
                    _ = cv.putStr(inner.x, y, inner.w, ln, S_TEXT);
                    y += 1;
                }
            },
            .path_input, .text_input => {
                _ = cv.putStr(inner.x, y, inner.w, self.t(" 请输入路径/名称后按 Enter 确认，Esc 取消：", " Type path/name, press Enter to confirm or Esc to cancel:"), S_MUTED);
                y += 2;
                if (y < inner.y + inner.h) {
                    var cx = inner.x + cv.putStr(inner.x, y, 4, " > ", S_ACCENT_B);
                    cx += cv.putStr(cx, y, inner.x + inner.w -| (cx + 1), self.editor.items, S_TEXT);
                    _ = cv.put(cx, y, ' ', S_CURSOR);
                    y += 2;
                }
                if (self.modal == .path_input and y < inner.y + inner.h) {
                    const s = self.editor.items;
                    const hint = if (s.len == 0)
                        self.t(" 示例：/home/user/Pictures/Wallpapers/demo.mp4", " Example: /home/user/Pictures/Wallpapers/demo.mp4")
                    else if (s[0] == '/')
                        self.t(" ✓ 合法绝对路径格式", " ✓ Valid absolute path")
                    else if (std.mem.startsWith(u8, s, "http"))
                        self.t(" ✘ 不支持网络 URL，请填本地绝对路径", " ✘ Network URLs are not supported; enter a local path")
                    else
                        self.t(" ⚠ 需以 / 开头", " ⚠ Path must start with /");
                    _ = cv.putStr(inner.x, y, inner.w, hint, if (s.len > 0 and s[0] == '/') S_OK else S_WARN);
                }
            },
            .source_manage => {
                var b: [128]u8 = undefined;
                const sh = if (self.lang == .zh)
                    std.fmt.bufPrint(&b, " [a] 新增  [d] 删除  [k] 类型:{s}  [r] 递归:{s}  [R] 扫描  [s] 保存", .{ SRC_KINDS[self.src_new_kind], if (self.src_new_rec) "是" else "否" }) catch ""
                else
                    std.fmt.bufPrint(&b, " [a] Add  [d] Del  [k] Kind:{s}  [r] Rec:{s}  [R] Scan  [s] Save", .{ SRC_KINDS[self.src_new_kind], if (self.src_new_rec) "yes" else "no" }) catch "";
                _ = cv.putStr(inner.x, y, inner.w, sh, S_ACCENT);
                y += 2;
                for (self.sources.items, 0..) |s, i| {
                    if (y >= inner.y + inner.h) break;
                    const sel = i == self.src_cursor;
                    const row = std.fmt.bufPrint(&b, "{s} {s} {s} ({s})", .{ if (sel) "▍" else " ", if (s.exists) "●" else "○", s.path, s.kind }) catch "";
                    if (sel) cv.putPadded(inner.x, y, inner.w, row, S_SEL) else _ = cv.putStr(inner.x, y, inner.w, row, S_TEXT);
                    y += 1;
                }
            },
            .path_text => |pt| {
                _ = cv.putStr(inner.x, y, inner.w, pt, S_TEXT);
                if (y + 2 < inner.y + inner.h) _ = cv.putStr(inner.x, y + 2, inner.w, self.t(" 按 Enter 或 Esc 关闭", " Press Enter or Esc to close"), S_MUTED);
            },
            .confirm => |act| {
                const q = if (act == .source_save) self.t("确认将当前修改写入 config.toml？", "Write current changes to config.toml?") else self.t("确认删除当前选中的播放列表？", "Delete the selected playlist?");
                _ = cv.putStr(inner.x, y, inner.w, q, S_WARN_B);
                if (y + 2 < inner.y + inner.h) _ = cv.putStr(inner.x, y + 2, inner.w, self.t(" Enter 确认 · Esc 取消", " Enter Confirm · Esc Cancel"), S_ACCENT);
            },
            .none => {},
        }
    }
    fn openModal(self: *TuiApp, m: Modal) void {
        self.focus_before_modal = self.focus;
        self.modal = m;
        self.editor.clearRetainingCapacity();
        self.needs_render = true;
    }
    fn openSourceNewModal(self: *TuiApp) void {
        self.openModal(.{ .text_input = .source_new });
        if (self.media_dir) |md| {
            for (md) |ch| self.editor.append(self.gpa, ch) catch {};
        }
    }
    fn closeModal(self: *TuiApp) void {
        self.modal = .none;
        self.focus = self.focus_before_modal;
        self.needs_render = true;
    }
    fn handleInput(self: *TuiApp, seq: []const u8, cols: usize, rows: usize) void {
        if (seq.len == 0) return;
        if (seq[0] == 3) {
            self.quit = true;
            return;
        }
        if (seq.len >= 6 and seq[0] == 27 and seq[1] == '[' and seq[2] == '<') {
            self.handleMouse(seq[3..], cols, rows);
            return;
        }
        if (self.modal != .none) {
            self.handleModalKey(seq);
            return;
        }
        if (self.search_focus) {
            self.handleSearchKey(seq);
            return;
        }
        const key = decodeKey(seq);
        switch (self.page) {
            .settings => {
                if (key == .char) switch (key.char) {
                    'A' => {
                        var b: [160]u8 = undefined;
                        const p = std.fmt.bufPrint(&b, "{{\"effect\":\"{s}\",\"duration_ms\":{d},\"easing\":\"{s}\"}}", .{ EFFECTS[self.effect_idx], self.duration_ms, EASINGS[self.easing_idx] }) catch return;
                        if (self.rpc(.transition, p)) |r| {
                            defer self.gpa.free(r);
                            if (self.checkRpcToast(r, self.t("应用转场效果失败", "Failed to apply transition"))) {
                                self.setToast(.info, self.t("已应用转场效果", "Transition applied"));
                            }
                        } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
                        return;
                    },
                    'g' => {
                        self.cycleLocale();
                        return;
                    },
                    't' => {
                        self.tonemap_idx = (self.tonemap_idx + 1) % @as(u8, TONEMAPS.len);
                        self.pushMediaOptions();
                        return;
                    },
                    'e' => {
                        self.encoder_idx = (self.encoder_idx + 1) % @as(u8, ENCODERS.len);
                        self.pushMediaOptions();
                        return;
                    },
                    '(' => {
                        self.hdr_peak = @max(100, self.hdr_peak -| 100);
                        self.pushMediaOptions();
                        return;
                    },
                    ')' => {
                        self.hdr_peak = @min(10000, self.hdr_peak + 100);
                        self.pushMediaOptions();
                        return;
                    },
                    'a' => {
                        self.openSourceNewModal();
                        return;
                    },
                    'd' => {
                        self.removeSelectedSource();
                        return;
                    },
                    'r' => {
                        self.src_new_rec = !self.src_new_rec;
                        self.needs_render = true;
                        return;
                    },
                    'k' => {
                        self.src_new_kind = (self.src_new_kind + 1) % @as(u8, SRC_KINDS.len);
                        self.needs_render = true;
                        return;
                    },
                    'L' => {
                        if (self.rpc(.reload, "{}")) |r| {
                            defer self.gpa.free(r);
                            if (self.checkRpcToast(r, self.t("重载配置失败", "Failed to reload configuration"))) {
                                self.setToast(.info, self.t("已重载配置", "Configuration reloaded"));
                                self.refreshAll();
                            }
                        } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
                        return;
                    },
                    'E' => {
                        self.connect();
                        return;
                    },
                    else => {},
                };
            },
            .playlists => {
                if (key == .left or key == .right) {
                    if (self.pl_cursor < self.playlists.items.len) {
                        var pl = &self.playlists.items[self.pl_cursor];
                        const cur: i32 = if (std.mem.eql(u8, pl.mode, "random")) 2 else if (std.mem.eql(u8, pl.video_end, "next")) 1 else 0;
                        const nxt: usize = @intCast(@mod(cur + (if (key == .right) @as(i32, 1) else -1), 3));
                        pl.mode = if (nxt == 2) "random" else "sequential";
                        pl.video_end = if (nxt == 0) "loop" else "next";
                        if (!self.pl_editing) {
                            if (!self.pushPlaylist(pl)) return;
                        }
                        self.dirty = true;
                        self.needs_render = true;
                    }
                    return;
                }
                if (key == .enter and self.pl_cursor < self.playlists.items.len) {
                    const pl = self.playlists.items[self.pl_cursor];
                    if (pl.entries.items.len > 0) {
                        const idx = if (self.pl_editing) @min(self.pl_entry_cursor, pl.entries.items.len - 1) else 0;
                        self.applyWallpaper(pl.entries.items[idx], if (pl.output.len > 0) pl.output else null, null);
                    }
                    return;
                }
                if (key == .esc and self.pl_editing) {
                    self.pl_editing = false;
                    self.refreshPlaylists();
                    return;
                }
                if (key == .char) switch (key.char) {
                    'n' => if (!self.pl_editing) {
                        const pl: PlaylistItem = .{
                            .id = "",
                            .name = self.t("新播放列表", "New Playlist"),
                            .mode = "sequential",
                            .video_end = "next",
                            .output = "",
                            .interval = 600,
                            .no_repeat = true,
                        };
                        self.playlists.append(self.gpa, pl) catch return;
                        self.pl_cursor = self.playlists.items.len - 1;
                        self.pl_editing = true;
                        self.dirty = true;
                        self.needs_render = true;
                        return;
                    },
                    'e' => if (!self.pl_editing and self.pl_cursor < self.playlists.items.len) {
                        self.pl_editing = true;
                        self.pl_entry_cursor = 0;
                        self.needs_render = true;
                        return;
                    },
                    'a', 'p' => {
                        self.appendSelectedToPlaylist();
                        return;
                    },
                    'm' => if (self.pl_cursor < self.playlists.items.len) {
                        var pl = &self.playlists.items[self.pl_cursor];
                        pl.mode = if (std.mem.eql(u8, pl.mode, "random")) "sequential" else "random";
                        if (!self.pl_editing and !self.pushPlaylist(pl)) return;
                        self.dirty = true;
                        self.needs_render = true;
                        return;
                    },
                    '+', '=' => if (self.pl_cursor < self.playlists.items.len) {
                        var pl = &self.playlists.items[self.pl_cursor];
                        pl.interval = @min(86400, pl.interval + 30);
                        if (!self.pl_editing and !self.pushPlaylist(pl)) return;
                        self.dirty = true;
                        self.needs_render = true;
                        return;
                    },
                    '-' => if (self.pl_cursor < self.playlists.items.len) {
                        var pl = &self.playlists.items[self.pl_cursor];
                        pl.interval = @max(1, pl.interval -| 30);
                        if (!self.pl_editing and !self.pushPlaylist(pl)) return;
                        self.dirty = true;
                        self.needs_render = true;
                        return;
                    },
                    'v' => if (self.pl_cursor < self.playlists.items.len) {
                        var pl = &self.playlists.items[self.pl_cursor];
                        pl.video_end = if (std.mem.eql(u8, pl.video_end, "loop")) "next" else "loop";
                        if (!self.pl_editing and !self.pushPlaylist(pl)) return;
                        self.dirty = true;
                        self.needs_render = true;
                        return;
                    },
                    'r' => if (self.pl_cursor < self.playlists.items.len) {
                        var pl = &self.playlists.items[self.pl_cursor];
                        pl.no_repeat = !pl.no_repeat;
                        if (!self.pl_editing and !self.pushPlaylist(pl)) return;
                        self.dirty = true;
                        self.needs_render = true;
                        return;
                    },
                    'o' => if (self.pl_cursor < self.playlists.items.len) {
                        var pl = &self.playlists.items[self.pl_cursor];
                        if (self.outputs.items.len == 0) {
                            pl.output = "";
                        } else if (pl.output.len == 0) {
                            pl.output = core.pathguard.fmtInto(self.pl_snap.ensure(self.gpa), "{s}", .{self.outputs.items[0].name}) catch "";
                        } else {
                            var found_idx: ?usize = null;
                            for (self.outputs.items, 0..) |oi, idx| {
                                if (std.mem.eql(u8, oi.name, pl.output)) {
                                    found_idx = idx;
                                    break;
                                }
                            }
                            if (found_idx) |fi| {
                                if (fi + 1 < self.outputs.items.len) {
                                    pl.output = core.pathguard.fmtInto(self.pl_snap.ensure(self.gpa), "{s}", .{self.outputs.items[fi + 1].name}) catch "";
                                } else {
                                    pl.output = "";
                                }
                            } else {
                                pl.output = "";
                            }
                        }
                        if (!self.pl_editing and !self.pushPlaylist(pl)) return;
                        self.dirty = true;
                        self.needs_render = true;
                        return;
                    },
                    'D' => if (self.pl_cursor < self.playlists.items.len) {
                        self.openModal(.{ .confirm = .playlist_delete });
                        return;
                    },
                    'N' => if (self.pl_editing and self.pl_cursor < self.playlists.items.len) {
                        self.openModal(.{ .text_input = .playlist_name });
                        for (self.playlists.items[self.pl_cursor].name) |ch| self.editor.append(self.gpa, ch) catch {};
                        return;
                    },
                    'd', 'x' => if (self.pl_editing and self.pl_cursor < self.playlists.items.len) {
                        var pl = &self.playlists.items[self.pl_cursor];
                        if (self.pl_entry_cursor < pl.entries.items.len) {
                            _ = pl.entries.orderedRemove(self.pl_entry_cursor);
                            if (self.pl_entry_cursor >= pl.entries.items.len and pl.entries.items.len > 0) self.pl_entry_cursor -= 1;
                            self.dirty = true;
                            self.needs_render = true;
                        }
                        return;
                    },
                    '[', 'K' => if (self.pl_editing and self.pl_cursor < self.playlists.items.len) {
                        var pl = &self.playlists.items[self.pl_cursor];
                        if (self.pl_entry_cursor > 0 and self.pl_entry_cursor < pl.entries.items.len) {
                            const tmp = pl.entries.items[self.pl_entry_cursor - 1];
                            pl.entries.items[self.pl_entry_cursor - 1] = pl.entries.items[self.pl_entry_cursor];
                            pl.entries.items[self.pl_entry_cursor] = tmp;
                            self.pl_entry_cursor -= 1;
                            self.dirty = true;
                            self.needs_render = true;
                        }
                        return;
                    },
                    ']', 'J' => if (self.pl_editing and self.pl_cursor < self.playlists.items.len) {
                        var pl = &self.playlists.items[self.pl_cursor];
                        if (self.pl_entry_cursor + 1 < pl.entries.items.len) {
                            const tmp = pl.entries.items[self.pl_entry_cursor + 1];
                            pl.entries.items[self.pl_entry_cursor + 1] = pl.entries.items[self.pl_entry_cursor];
                            pl.entries.items[self.pl_entry_cursor] = tmp;
                            self.pl_entry_cursor += 1;
                            self.dirty = true;
                            self.needs_render = true;
                        }
                        return;
                    },
                    'c' => if (self.pl_editing and self.pl_cursor < self.playlists.items.len) {
                        var pl = &self.playlists.items[self.pl_cursor];
                        pl.entries.clearRetainingCapacity();
                        self.dirty = true;
                        self.needs_render = true;
                        return;
                    },
                    else => {},
                };
            },
            .library => {
                if (key == .enter) {
                    if (self.selectedMedia()) |m| {
                        if (std.mem.eql(u8, m.compat, "unsupported")) {
                            self.setToast(.err, self.t("该媒体格式不支持", "Unsupported media format"));
                            return;
                        }
                        const out_opt: ?[]const u8 = if (self.apply_target > 0 and self.apply_target <= self.outputs.items.len) self.outputs.items[self.apply_target - 1].name else null;
                        self.applyWallpaper(m.path, out_opt, null);
                    }
                    return;
                }
                if (key == .char) switch (key.char) {
                    'a' => {
                        self.appendSelectedToPlaylist();
                        return;
                    },
                    'p' => {
                        if (self.selectedMedia()) |m| {
                            if (std.mem.eql(u8, m.compat, "needs_conversion")) {
                                self.prepareMedia(m.path);
                                return;
                            }
                        }
                    },
                    '*' => {
                        if (self.selectedMedia()) |m| {
                            if (self.favs.fetchRemove(m.path)) |_| {} else {
                                const stored = core.pathguard.fmtInto(self.fav_snap.ensure(self.gpa), "{s}", .{m.path}) catch return;
                                self.favs.put(stored, {}) catch {};
                            }
                            self.savePrefs();
                            self.rebuildFiltered();
                            self.needs_render = true;
                        }
                        return;
                    },
                    'P' => {
                        if (self.selectedMedia()) |m| {
                            if (std.mem.eql(u8, m.path, self.cur_media)) self.togglePin(null) else self.applyWallpaper(m.path, null, true);
                        }
                        return;
                    },
                    'I' => {
                        self.openModal(.path_input);
                        return;
                    },
                    'S' => {
                        self.openModal(.source_manage);
                        return;
                    },
                    else => {},
                };
                if ((key == .left or key == .right) and cols >= 80) {
                    if (key == .left) self.prevWallpaper() else self.nextWallpaper();
                    return;
                }
            },
            .outputs => {
                if (key == .enter and self.out_cursor < self.outputs.items.len) {
                    const path = if (self.selectedMedia()) |m| m.path else self.cur_media;
                    if (path.len > 1) self.applyWallpaper(path, self.outputs.items[self.out_cursor].name, null);
                    return;
                }
                if (key == .char and key.char == 'P' and self.out_cursor < self.outputs.items.len) {
                    self.togglePin(self.outputs.items[self.out_cursor].name);
                    return;
                }
            },
            .overview => {
                if (key == .char and key.char == 'R') {
                    if (self.rpc(.reload, "{}")) |r| {
                        defer self.gpa.free(r);
                        if (self.checkRpcToast(r, self.t("重载配置失败", "Failed to reload configuration"))) {
                            self.setToast(.info, self.t("已重载配置", "Configuration reloaded"));
                            self.refreshAll();
                        }
                    } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
                    return;
                }
                if ((key == .left or key == .right) and cols >= 80) {
                    if (key == .left) self.prevWallpaper() else self.nextWallpaper();
                    return;
                }
            },
        }
        switch (key) {
            .up => self.moveCursor(-1),
            .down => self.moveCursor(1),
            .pgup => if (self.page == .library and self.lib_page > 0) {
                self.lib_page -= 1;
                self.lib_cursor = self.lib_page * 50;
                self.needs_render = true;
            },
            .pgdn => if (self.page == .library and (self.lib_page + 1) * 50 < self.filtered.items.len) {
                self.lib_page += 1;
                self.lib_cursor = self.lib_page * 50;
                self.needs_render = true;
            },
            .left => if (tierFor(cols, rows) == .small) {
                self.subpage = @fromBackingInt(@intCast((@backingInt(self.subpage) + 2) % 3));
                self.needs_render = true;
            },
            .right => if (tierFor(cols, rows) == .small) {
                self.subpage = @fromBackingInt(@intCast((@backingInt(self.subpage) + 1) % 3));
                self.needs_render = true;
            },
            .tab => {
                self.focus = self.focus.next();
                self.needs_render = true;
            },
            .backtab => {
                self.focus = self.focus.prev();
                self.needs_render = true;
            },
            .backspace => self.prevWallpaper(),
            .esc => {
                if (self.focus == .detail) {
                    self.focus = .list;
                    self.needs_render = true;
                }
            },
            .char => |ch| switch (ch) {
                'Q', 'q' => self.quit = true,
                '1'...'5' => {
                    const target: Page = @fromBackingInt(@intCast(ch - '1'));
                    if (target == self.page) self.focus = self.focus.next() else {
                        self.page = target;
                        self.focus = if (target == .settings or target == .overview) .actions else .list;
                    }
                    self.needs_render = true;
                },
                'k' => self.moveCursor(-1),
                'j' => self.moveCursor(1),
                '?' => self.openModal(.help),
                '/' => {
                    self.search_focus = true;
                    self.page = .library;
                    self.needs_render = true;
                },
                'F', 'f' => {
                    self.filter = @fromBackingInt(@intCast((@backingInt(self.filter) + 1) % Filter.ALL.len));
                    self.rebuildFiltered();
                    self.needs_render = true;
                },
                'O' => {
                    self.sort_by = @fromBackingInt(@intCast((@backingInt(self.sort_by) + 1) % 5));
                    self.rebuildFiltered();
                    self.needs_render = true;
                },
                ' ', 'p' => {
                    if (self.rpc(if (self.cur_paused) .resume_play else .pause, "{}")) |r| {
                        defer self.gpa.free(r);
                        if (self.checkRpcToast(r, self.t("切换播放状态失败", "Failed to toggle playback"))) {
                            self.setToast(.info, if (self.cur_paused) self.t("已恢复播放", "Playback resumed") else self.t("已暂停播放", "Playback paused"));
                            self.refreshStatus();
                        }
                    } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
                },
                'N', 'n' => self.nextWallpaper(),
                'R' => {
                    if (self.rpc(.rescan_library, "{}")) |r| {
                        defer self.gpa.free(r);
                        if (self.checkRpcToast(r, self.t("扫描媒体库失败", "Failed to rescan library"))) {
                            self.setToast(.info, self.t("已重新扫描媒体库", "Media library rescanned"));
                            self.refreshAll();
                        }
                    } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
                },
                'S' => {
                    if (self.rpc(.save_config, "{}")) |r| {
                        defer self.gpa.free(r);
                        if (self.checkRpcToast(r, self.t("保存配置失败", "Failed to save configuration"))) {
                            self.dirty = false;
                            self.setToast(.info, self.t("配置已保存", "Configuration saved"));
                        }
                    } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
                },
                'A' => {
                    if (self.page == .playlists and self.pl_editing and self.pl_cursor < self.playlists.items.len) {
                        if (self.pushPlaylist(&self.playlists.items[self.pl_cursor])) {
                            self.pl_editing = false;
                            self.refreshPlaylists();
                            self.setToast(.info, self.t("播放列表已下发运行时", "Playlist applied to daemon"));
                        }
                    } else self.pushTransform();
                },
                'T' => {
                    self.apply_target = (self.apply_target + 1) % (self.outputs.items.len + 2);
                    self.needs_render = true;
                },
                'Y' => if (self.selectedMedia()) |m| {
                    var b64b: [1024]u8 = undefined;
                    if (std.base64.standard.Encoder.calcSize(m.path.len) <= b64b.len) {
                        const enc = std.base64.standard.Encoder.encode(&b64b, m.path);
                        var osc: [1100]u8 = undefined;
                        if (std.fmt.bufPrint(&osc, "\x1b]52;c;{s}\x07", .{enc})) |s| writeFd(1, s) else |_| {}
                        self.setToast(.info, self.t("已复制路径到剪贴板（OSC52）", "Path copied to clipboard (OSC52)"));
                    } else self.openModal(.{ .path_text = m.path });
                },
                'C', 'V', '+', '=', '-', 'h', 'l', 'K', 'J', 'X', 'b', 'B', '0' => self.adjustTransform(ch),
                '[', ']' => {
                    self.effect_idx = @intCast(@mod(@as(i32, self.effect_idx) + (if (ch == ']') @as(i32, 1) else -1), @as(i32, EFFECTS.len)));
                    self.dirty = true;
                    self.needs_render = true;
                },
                '{', '}' => {
                    self.easing_idx = @intCast(@mod(@as(i32, self.easing_idx) + (if (ch == '}') @as(i32, 1) else -1), @as(i32, EASINGS.len)));
                    self.dirty = true;
                    self.needs_render = true;
                },
                '<', ',' => {
                    self.duration_ms = self.duration_ms -| 100;
                    self.dirty = true;
                    self.needs_render = true;
                },
                '>', '.' => {
                    self.duration_ms = @min(10000, self.duration_ms + 100);
                    self.dirty = true;
                    self.needs_render = true;
                },
                'e', 'E' => self.connect(),
                else => {},
            },
            else => {},
        }
    }
    fn adjustTransform(self: *TuiApp, ch: u8) void {
        if (self.out_cursor >= self.outputs.items.len) return;
        var o = &self.outputs.items[self.out_cursor];
        switch (ch) {
            'C' => o.fit = (o.fit + 3) % 4,
            'V' => o.fit = (o.fit + 1) % 4,
            '+', '=' => o.zoom = @min(10.0, o.zoom + 0.1),
            '-' => o.zoom = @max(0.1, o.zoom - 0.1),
            'h' => o.ox = @max(-4096.0, o.ox - 10.0),
            'l' => o.ox = @min(4096.0, o.ox + 10.0),
            'K' => o.oy = @max(-4096.0, o.oy - 10.0),
            'J' => o.oy = @min(4096.0, o.oy + 10.0),
            'X' => o.rot_idx = (o.rot_idx + 1) % 4,
            'b' => o.brightness = @max(cfg.MIN_BRIGHTNESS, o.brightness - 0.05),
            'B' => o.brightness = @min(cfg.MAX_BRIGHTNESS, o.brightness + 0.05),
            '0' => {
                o.fit = 0;
                o.zoom = 1.0;
                o.ox = 0;
                o.oy = 0;
                o.rot_idx = 0;
                o.brightness = 1.0;
            },
            else => return,
        }
        self.pushTransform();
    }
    fn handleSearchKey(self: *TuiApp, seq: []const u8) void {
        const k = decodeKey(seq);
        switch (k) {
            .esc => {
                self.search.clearRetainingCapacity();
                self.search_focus = false;
                self.rebuildFiltered();
                self.needs_render = true;
            },
            .enter => {
                self.search_focus = false;
                self.rebuildFiltered();
                self.needs_render = true;
            },
            .backspace => {
                popUtf8List(&self.search);
                self.rebuildFiltered();
                self.needs_render = true;
            },
            .up => self.moveCursor(-1),
            .down => self.moveCursor(1),
            .char => |c| if (c >= 32 and c < 127) {
                self.search.append(self.gpa, c) catch {};
                self.rebuildFiltered();
                self.needs_render = true;
            },
            .text => |txt| if (appendUtf8Printable(self.gpa, &self.search, txt)) {
                self.rebuildFiltered();
                self.needs_render = true;
            },
            else => {},
        }
    }
    fn handleModalKey(self: *TuiApp, seq: []const u8) void {
        const k = decodeKey(seq);
        if (k == .esc) {
            self.closeModal();
            return;
        }
        switch (self.modal) {
            .help, .path_text => if (k == .enter) self.closeModal(),
            .confirm => |act| if (k == .enter) {
                if (act == .source_save) {
                    if (self.rpc(.save_config, "{}")) |r| {
                        defer self.gpa.free(r);
                        if (self.checkRpcToast(r, self.t("保存配置失败", "Failed to save configuration"))) {
                            self.dirty = false;
                            self.setToast(.info, self.t("已保存配置", "Configuration saved"));
                        }
                    } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
                } else if (self.pl_cursor < self.playlists.items.len) {
                    var b: std.Io.Writer.Allocating = .init(self.gpa);
                    defer b.deinit();
                    b.writer.writeAll("{\"playlist_id\":") catch {};
                    cfg.writeJsonStr(&b.writer, self.playlists.items[self.pl_cursor].id) catch {};
                    b.writer.writeByte('}') catch {};
                    if (self.rpc(.delete_playlist, b.written())) |r| {
                        defer self.gpa.free(r);
                        if (self.checkRpcToast(r, self.t("删除播放列表失败", "Failed to delete playlist"))) {
                            self.refreshPlaylists();
                            self.setToast(.info, self.t("已删除播放列表", "Playlist deleted"));
                        }
                    } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
                }
                self.closeModal();
            },
            .source_manage => switch (k) {
                .up => if (self.src_cursor > 0) {
                    self.src_cursor -= 1;
                    self.needs_render = true;
                },
                .down => if (self.src_cursor + 1 < self.sources.items.len) {
                    self.src_cursor += 1;
                    self.needs_render = true;
                },
                .enter => self.closeModal(),
                .char => |ch| switch (ch) {
                    'a' => self.openSourceNewModal(),
                    'd' => self.removeSelectedSource(),
                    'k' => {
                        self.src_new_kind = (self.src_new_kind + 1) % @as(u8, SRC_KINDS.len);
                        self.needs_render = true;
                    },
                    'r' => {
                        self.src_new_rec = !self.src_new_rec;
                        self.needs_render = true;
                    },
                    'R' => {
                        if (self.rpc(.rescan_library, "{}")) |r| {
                            defer self.gpa.free(r);
                            if (self.checkRpcToast(r, self.t("重扫来源失败", "Failed to rescan sources"))) {
                                self.refreshAll();
                                self.setToast(.info, self.t("已重扫来源", "Sources rescanned"));
                            }
                        } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
                    },
                    's' => self.openModal(.{ .confirm = .source_save }),
                    else => {},
                },
                else => {},
            },
            .path_input, .text_input => switch (k) {
                .backspace => {
                    popUtf8List(&self.editor);
                    self.needs_render = true;
                },
                .enter => {
                    const txt = self.editor.items;
                    if (txt.len > 0) switch (self.modal) {
                        .path_input => self.applyWallpaper(txt, null, null),
                        .text_input => |ti| if (ti == .playlist_name and self.pl_cursor < self.playlists.items.len) {
                            const stored = core.pathguard.fmtInto(self.pl_snap.ensure(self.gpa), "{s}", .{txt}) catch return;
                            self.playlists.items[self.pl_cursor].name = stored;
                            self.dirty = true;
                        } else if (ti == .source_new) {
                            var b: std.Io.Writer.Allocating = .init(self.gpa);
                            defer b.deinit();
                            b.writer.writeAll("{\"path\":") catch {};
                            cfg.writeJsonStr(&b.writer, txt) catch {};
                            b.writer.print(",\"kind\":\"{s}\",\"recursive\":{}}}", .{ SRC_KINDS[self.src_new_kind], self.src_new_rec }) catch {};
                            if (self.rpc(.add_source, b.written())) |r| {
                                defer self.gpa.free(r);
                                if (self.checkRpcToast(r, self.t("新增来源失败", "Failed to add source"))) {
                                    self.refreshSources();
                                    self.dirty = true;
                                    self.setToast(.info, self.t("已新增来源", "Source added"));
                                }
                            } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
                        },
                        else => {},
                    };
                    self.closeModal();
                },
                .char => |ch| if (ch >= 32 and ch < 127) {
                    self.editor.append(self.gpa, ch) catch {};
                    self.needs_render = true;
                },
                .text => |txt| if (appendUtf8Printable(self.gpa, &self.editor, txt)) {
                    self.needs_render = true;
                },
                else => {},
            },
            .none => {},
        }
    }
    fn handleMouse(self: *TuiApp, body: []const u8, cols: usize, rows: usize) void {
        if (body.len < 4) return;
        const press = body[body.len - 1] == 'M';
        if (!press) return;
        var it = std.mem.splitScalar(u8, body[0 .. body.len - 1], ';');
        const btn = std.fmt.parseInt(u32, it.next() orelse return, 10) catch return;
        const mx = (std.fmt.parseInt(usize, it.next() orelse return, 10) catch return) -| 1;
        const my = (std.fmt.parseInt(usize, it.next() orelse return, 10) catch return) -| 1;
        if (btn == 64) {
            self.moveCursor(-1);
            return;
        }
        if (btn == 65) {
            self.moveCursor(1);
            return;
        }
        if (btn != 0 or self.modal != .none) return;
        if (my == 0) {
            if (tierFor(cols, rows) == .small and mx + 14 >= cols) {
                self.subpage = @fromBackingInt(@intCast((@backingInt(self.subpage) + 1) % 3));
                self.needs_render = true;
                return;
            }
            for (self.tab_hits[0..self.tab_hit_cnt]) |th| if (mx >= th.x0 and mx < th.x1) {
                self.page = th.page;
                self.focus = if (th.page == .settings or th.page == .overview) .actions else .list;
                self.needs_render = true;
                return;
            };
        }
        if (self.page == .library and my == 2) {
            for (self.pill_hits[0..self.pill_hit_cnt]) |ph| if (mx >= ph.x0 and mx < ph.x1) {
                self.filter = ph.filter;
                self.rebuildFiltered();
                self.needs_render = true;
                return;
            };
        }
        if (inRect(mx, my, self.detail_rect)) {
            self.focus = .detail;
            self.needs_render = true;
            return;
        }
        if (inRect(mx, my, self.list_rect)) {
            self.focus = .list;
            if (my >= self.list_row_y0) {
                const idx = self.list_row_start + (my - self.list_row_y0);
                if (self.page == .library and idx < self.filtered.items.len) {
                    if (idx == self.lib_cursor) {
                        if (self.selectedMedia()) |m| self.applyWallpaper(m.path, null, null);
                    } else self.lib_cursor = idx;
                } else if (self.page == .playlists and idx < self.playlists.items.len) self.pl_cursor = idx else if (self.page == .outputs and idx < self.outputs.items.len) self.out_cursor = idx else if (self.page == .settings and idx < self.sources.items.len) self.src_cursor = idx;
            }
            self.needs_render = true;
        }
    }
    fn moveCursor(self: *TuiApp, delta: i32) void {
        switch (self.page) {
            .library => if (self.filtered.items.len > 0) {
                self.lib_cursor = stepIdx(self.lib_cursor, self.filtered.items.len, delta);
                self.lib_page = self.lib_cursor / 50;
            },
            .playlists => if (self.pl_editing and self.pl_cursor < self.playlists.items.len) {
                const n = self.playlists.items[self.pl_cursor].entries.items.len;
                if (n > 0) self.pl_entry_cursor = stepIdx(self.pl_entry_cursor, n, delta);
            } else if (self.playlists.items.len > 0) {
                self.pl_cursor = stepIdx(self.pl_cursor, self.playlists.items.len, delta);
            },
            .outputs => if (self.outputs.items.len > 0) {
                self.out_cursor = stepIdx(self.out_cursor, self.outputs.items.len, delta);
            },
            .settings => if (self.sources.items.len > 0) {
                self.src_cursor = stepIdx(self.src_cursor, self.sources.items.len, delta);
            },
            .overview => {},
        }
        self.needs_render = true;
    }
    fn togglePin(self: *TuiApp, out: ?[]const u8) void {
        var b: std.Io.Writer.Allocating = .init(self.gpa);
        defer b.deinit();
        b.writer.print("{{\"pinned\":{}", .{!self.cur_pinned}) catch return;
        if (out) |o| {
            b.writer.writeAll(",\"output\":") catch return;
            cfg.writeJsonStr(&b.writer, o) catch return;
        }
        b.writer.writeByte('}') catch return;
        if (self.rpc(.set_pinned, b.written())) |r| {
            defer self.gpa.free(r);
            if (self.checkRpcToast(r, self.t("切换锁定状态失败", "Failed to toggle pin"))) {
                self.refreshStatus();
                self.setToast(.info, if (self.cur_pinned) self.t("已锁定当前壁纸", "Current wallpaper pinned") else self.t("已取消锁定", "Wallpaper unpinned"));
            }
        } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
    }
    fn nextWallpaper(self: *TuiApp) void {
        if (self.rpc(.next, "{}")) |r| {
            defer self.gpa.free(r);
            if (self.checkRpcToast(r, self.t("切换下一张失败", "Failed to switch wallpaper"))) {
                self.refreshStatus();
                self.setToast(.info, self.t("已切换到下一张", "Switched to next wallpaper"));
            }
        } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
    }
    fn prevWallpaper(self: *TuiApp) void {
        if (self.history.pop()) |prev| {
            defer self.gpa.free(prev);
            self.applyWallpaper(prev, null, null);
        } else self.setToast(.warn, self.t("没有上一张历史记录", "No previous wallpaper in history"));
    }
    fn appendSelectedToPlaylist(self: *TuiApp) void {
        const m = self.selectedMedia() orelse return;
        if (self.playlists.items.len == 0) {
            self.setToast(.warn, self.t("暂无播放列表，请先到 2 播放列表 按 n 新建", "No playlists yet; press 2 then n to create one"));
            return;
        }
        const pi = @min(self.pl_cursor, self.playlists.items.len - 1);
        var pl = &self.playlists.items[pi];
        for (pl.entries.items) |ex| {
            if (std.mem.eql(u8, ex, m.path)) {
                self.setToast(.warn, self.t("该媒体已在播放列表中", "Media is already in playlist"));
                return;
            }
        }
        const stored = core.pathguard.fmtInto(self.pl_snap.ensure(self.gpa), "{s}", .{m.path}) catch return;
        pl.entries.append(self.gpa, stored) catch return;
        if (!self.pl_editing) {
            if (!self.pushPlaylist(pl)) {
                _ = pl.entries.pop();
                return;
            }
        }
        self.dirty = true;
        self.setToast(.info, self.t("已加入播放列表", "Added to playlist"));
    }
    fn removeSelectedSource(self: *TuiApp) void {
        if (self.src_cursor >= self.sources.items.len) return;
        var b: std.Io.Writer.Allocating = .init(self.gpa);
        defer b.deinit();
        b.writer.writeAll("{\"source_id\":") catch return;
        cfg.writeJsonStr(&b.writer, self.sources.items[self.src_cursor].id) catch return;
        b.writer.writeByte('}') catch return;
        if (self.rpc(.remove_source, b.written())) |r| {
            defer self.gpa.free(r);
            if (self.checkRpcToast(r, self.t("删除来源失败", "Failed to remove source"))) {
                self.refreshSources();
                self.dirty = true;
                self.setToast(.info, self.t("已删除来源", "Source removed"));
            }
        } else self.setToast(.err, self.t("守护进程未连接", "Daemon disconnected"));
    }
};
pub const RpcOutcome = union(enum) {
    ok,
    needs_preparation,
    err: []const u8,
};
pub fn parseRpcOutcome(gpa: std.mem.Allocator, raw: []const u8, err_buf: []u8) RpcOutcome {
    var parsed = std.json.parseFromSlice(std.json.Value, gpa, raw, .{}) catch {
        const n = core.pathguard.copyToBuf(err_buf, "invalid response");
        return .{ .err = err_buf[0..n] };
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        const n = core.pathguard.copyToBuf(err_buf, "invalid response");
        return .{ .err = err_buf[0..n] };
    }
    if (parsed.value.object.get("ok")) |ov| {
        if (ov == .bool and ov.bool) return .ok;
    }
    if (parsed.value.object.get("error")) |ev| if (ev == .object) {
        const code = jStr(ev.object, "code", "");
        const msg = jStr(ev.object, "message", "");
        if (std.mem.eql(u8, code, "NEEDS_PREPARATION")) return .needs_preparation;
        if (code.len > 0 and msg.len > 0) {
            const s = std.fmt.bufPrint(err_buf, "{s}: {s}", .{ code, msg }) catch blk: {
                const n = core.pathguard.copyToBuf(err_buf, msg);
                break :blk err_buf[0..n];
            };
            return .{ .err = s };
        }
        if (msg.len > 0) {
            const n = core.pathguard.copyToBuf(err_buf, msg);
            return .{ .err = err_buf[0..n] };
        }
        if (code.len > 0) {
            const n = core.pathguard.copyToBuf(err_buf, code);
            return .{ .err = err_buf[0..n] };
        }
    };
    const n = core.pathguard.copyToBuf(err_buf, "request rejected");
    return .{ .err = err_buf[0..n] };
}
pub fn extractPlaylistEntry(ev: std.json.Value) ?[]const u8 {
    if (ev == .string and ev.string.len > 0) return ev.string;
    if (ev == .object) {
        const s = jStr(ev.object, "media_id", jStr(ev.object, "path", ""));
        if (s.len > 0) return s;
    }
    return null;
}
pub fn popUtf8List(list: *std.ArrayList(u8)) void {
    while (list.items.len > 0) {
        const b = list.pop().?;
        if ((b & 0xC0) != 0x80) break;
    }
}
pub fn appendUtf8Printable(gpa: std.mem.Allocator, list: *std.ArrayList(u8), bytes: []const u8) bool {
    const view = std.unicode.Utf8View.init(bytes) catch return false;
    var it = view.iterator();
    var added = false;
    while (it.nextCodepoint()) |cp| {
        if (cp < 32 or cp == 127) continue;
        var ub: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &ub) catch continue;
        for (ub[0..n]) |b| list.append(gpa, b) catch return added;
        added = true;
    }
    return added;
}
pub const Key = union(enum) { none, up, down, left, right, pgup, pgdn, tab, backtab, enter, esc, backspace, char: u8, text: []const u8 };
pub fn decodeKey(s: []const u8) Key {
    if (s.len == 0) return .none;
    if (s.len == 1) return switch (s[0]) {
        27 => .esc,
        '\r', '\n' => .enter,
        '\t' => .tab,
        127, 8 => .backspace,
        0...7, 11...12, 14...26, 28...31 => .{ .char = s[0] },
        32...126 => .{ .char = s[0] },
        else => .none,
    };
    if (s[0] == 27 and s.len >= 3 and s[1] == '[') {
        return switch (s[2]) {
            'A' => .up,
            'B' => .down,
            'C' => .right,
            'D' => .left,
            'Z' => .backtab,
            '5' => if (s.len >= 4 and s[3] == '~') .pgup else .none,
            '6' => if (s.len >= 4 and s[3] == '~') .pgdn else .none,
            else => .none,
        };
    }
    if (s[0] != 27 and std.unicode.utf8ValidateSlice(s)) return .{ .text = s };
    return .none;
}

fn drawStyledHints(cv: *Canvas, x0: usize, y: usize, max_w: usize, s: []const u8) usize {
    var x = x0;
    const end = x0 + max_w;
    var i: usize = 0;
    while (i < s.len and x + 1 < end) {
        if (s[i] == '[') {
            if (std.mem.indexOfScalarPos(u8, s, i + 1, ']')) |cl| {
                const seg = s[i .. cl + 1];
                const rem = end - x;
                const sw = displayWidth(seg);
                x += cv.putStr(x, y, rem, seg, S_ACCENT_B);
                if (sw > rem) break;
                i = cl + 1;
                continue;
            }
        }
        const nxt = std.mem.indexOfScalarPos(u8, s, i, '[') orelse s.len;
        const seg = s[i..nxt];
        const rem = end - x;
        const sw = displayWidth(seg);
        x += cv.putStr(x, y, rem, seg, S_TEXT);
        if (sw > rem) break;
        i = nxt;
    }
    return x - x0;
}

fn stepIdx(cur: usize, len: usize, delta: i32) usize {
    if (delta < 0) return cur -| @as(usize, @intCast(-delta));
    return @min(len - 1, cur + @as(usize, @intCast(delta)));
}
fn inRect(x: usize, y: usize, r: Rect) bool {
    return x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h;
}
fn fmtSize(buf: []u8, b: u64) []const u8 {
    if (b >= 1024 * 1024) return std.fmt.bufPrint(buf, "{d:.1} MB", .{@as(f64, @floatFromInt(b)) / (1024.0 * 1024.0)}) catch "-";
    if (b >= 1024) return std.fmt.bufPrint(buf, "{d} KB", .{b / 1024}) catch "-";
    return std.fmt.bufPrint(buf, "{d} B", .{b}) catch "-";
}
fn containsIgnoreCase(hay: []const u8, needle: []const u8) bool {
    if (needle.len == 0 or needle.len > hay.len) return needle.len == 0;
    for (0..hay.len - needle.len + 1) |i| if (std.ascii.eqlIgnoreCase(hay[i .. i + needle.len], needle)) return true;
    return false;
}
const getResultObj = core.json_util.getResultObj;
const jStr = core.json_util.getStr;
const jBool = core.json_util.getBool;
const jU64 = core.json_util.getU64;
const jF64 = core.json_util.getF64;

fn writeFd(fd: i32, data: []const u8) void {
    var off: usize = 0;
    while (off < data.len) {
        const n = linux.write(fd, data[off..].ptr, data.len - off);
        if (linux.errno(n) != .SUCCESS or n == 0) return;
        off += n;
    }
}

fn termSize() struct { w: usize, h: usize } {
    var ws: Winsize = .{ .row = 24, .col = 80, .xpixel = 0, .ypixel = 0 };
    if (linux.errno(linux.ioctl(1, TIOCGWINSZ, @intFromPtr(&ws))) == .SUCCESS and ws.col > 0 and ws.row > 0) {
        return .{ .w = ws.col, .h = ws.row };
    }
    return .{ .w = 80, .h = 24 };
}

pub fn run(
    gpa: std.mem.Allocator,
    sock_path: []const u8,
    prefs_path: []const u8,
    config_path: []const u8,
    media_dir: ?[]const u8,
    lang_override: ?loc.Pref,
    env: *const std.process.Environ.Map,
) !u8 {
    var app = try TuiApp.init(gpa, sock_path, prefs_path, config_path, media_dir, lang_override, env);
    defer app.deinit();
    app.connect();
    var orig: linux.termios = undefined;
    const is_tty = linux.errno(linux.ioctl(0, linux.T.CGETS, @intFromPtr(&orig))) == .SUCCESS;
    if (is_tty) {
        var raw = orig;
        raw.iflag.IXON = false;
        raw.iflag.ICRNL = false;
        raw.lflag.ICANON = false;
        raw.lflag.ECHO = false;
        raw.lflag.ISIG = false;
        _ = linux.ioctl(0, linux.T.CSETS, @intFromPtr(&raw));
        var sa: linux.Sigaction = .{ .handler = .{ .handler = onWinch }, .mask = linux.sigemptyset(), .flags = 0 };
        _ = linux.sigaction(linux.SIG.WINCH, &sa, null);
        writeFd(1, "\x1b[?1049h\x1b[?25l\x1b[?1000h\x1b[?1006h");
    }
    defer if (is_tty) {
        writeFd(1, "\x1b[?1006l\x1b[?1000l\x1b[?25h\x1b[0m\x1b[?1049l");
        _ = linux.ioctl(0, linux.T.CSETS, @intFromPtr(&orig));
    };
    var cv: Canvas = .{ .gpa = gpa };
    defer cv.deinit();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var last_metrics = core.loop.monoNs();
    while (!app.quit) {
        if (g_resized.swap(false, .acq_rel)) app.needs_render = true;
        const sz = termSize();
        if (app.needs_render) {
            app.needs_render = false;
            try app.render(&cv, sz.w, sz.h);
            out.clearRetainingCapacity();
            try cv.flush(&out.writer, true);
            writeFd(1, out.written());
        }
        var pfds = [2]linux.pollfd{
            .{ .fd = 0, .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = if (app.sub_client) |s| s.fd else -1, .events = linux.POLL.IN, .revents = 0 },
        };
        const nfds: usize = if (pfds[1].fd >= 0) 2 else 1;
        _ = linux.poll(&pfds, nfds, 250);
        if ((pfds[0].revents & linux.POLL.IN) != 0) {
            var ib: [64]u8 = undefined;
            const n = linux.read(0, &ib, ib.len);
            if (linux.errno(n) == .SUCCESS and n > 0) app.handleInput(ib[0..n], sz.w, sz.h);
        }
        if (nfds == 2 and (pfds[1].revents & (linux.POLL.IN | linux.POLL.HUP)) != 0) {
            var sb: [1024]u8 = undefined;
            const nr = linux.read(pfds[1].fd, &sb, sb.len);
            if (linux.errno(nr) != .SUCCESS or nr == 0) {
                if (app.sub_client) |*sc| sc.close();
                app.sub_client = null;
            } else {
                app.refreshStatus();
                app.needs_render = true;
            }
        }
        const now = core.loop.monoNs();
        if (app.online and now -| last_metrics >= 500 * std.time.ns_per_ms) {
            last_metrics = now;
            app.refreshMetrics();
        }
    }
    return 0;
}

/// Renders one plain-text frame at `WxH` for automated layout verification (`--dump WxH[:1..5]`).
pub fn dumpFrame(
    gpa: std.mem.Allocator,
    sock_path: []const u8,
    prefs_path: []const u8,
    config_path: []const u8,
    media_dir: ?[]const u8,
    lang_override: ?loc.Pref,
    env: *const std.process.Environ.Map,
    spec: []const u8,
    w_out: *std.Io.Writer,
) !u8 {
    var it = std.mem.splitScalar(u8, spec, ':');
    const dims = it.next() orelse "120x32";
    const pg_s = it.next() orelse "1";
    var dit = std.mem.splitScalar(u8, dims, 'x');
    const w = std.fmt.parseInt(usize, dit.next() orelse "120", 10) catch 120;
    const h = std.fmt.parseInt(usize, dit.next() orelse "32", 10) catch 32;
    const pg_n = std.fmt.parseInt(u8, pg_s, 10) catch 1;
    var app = try TuiApp.init(gpa, sock_path, prefs_path, config_path, media_dir, lang_override, env);
    defer app.deinit();
    app.connect();
    app.page = @fromBackingInt(@intCast(@min(4, pg_n -| 1)));
    var cv: Canvas = .{ .gpa = gpa };
    defer cv.deinit();
    try app.render(&cv, w, h);
    try cv.flush(w_out, false);
    try w_out.writeByte('\n');
    return 0;
}

test "tui renders all 4 responsive tiers and all 5 pages in zh and en" {
    var env = std.process.Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    for ([_]loc.Pref{ .@"zh-Hans", .@"en-US" }) |lp| {
        var app = try TuiApp.init(std.testing.allocator, "/tmp/nonexistent-tui-test.sock", "", "/etc/liuguang/config.toml", null, lp, &env);
        defer app.deinit();
        var cv: Canvas = .{ .gpa = std.testing.allocator };
        defer cv.deinit();
        const sizes = [_][2]usize{ .{ 50, 14 }, .{ 72, 22 }, .{ 100, 26 }, .{ 140, 36 } };
        for (sizes) |sz| {
            for (Page.ALL) |pg| {
                app.page = pg;
                try app.render(&cv, sz[0], sz[1]);
                try std.testing.expectEqual(sz[0] * sz[1], cv.cells.items.len);
            }
        }
    }
}

test "tui parses object playlist entries, UTF-8 text input/backspace, and RPC error outcomes" {
    const gpa = std.testing.allocator;
    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, "[{\"media_id\":\"/v/1.mp4\"},\"/v/2.png\"]", .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings("/v/1.mp4", extractPlaylistEntry(parsed.value.array.items[0]).?);
    try std.testing.expectEqualStrings("/v/2.png", extractPlaylistEntry(parsed.value.array.items[1]).?);

    const k = decodeKey("柠檬壁纸");
    try std.testing.expect(k == .text);
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    try std.testing.expect(appendUtf8Printable(gpa, &buf, k.text));
    try std.testing.expectEqualStrings("柠檬壁纸", buf.items);
    popUtf8List(&buf);
    try std.testing.expectEqualStrings("柠檬壁", buf.items);
    popUtf8List(&buf);
    try std.testing.expectEqualStrings("柠檬", buf.items);

    var eb: [128]u8 = undefined;
    try std.testing.expect(parseRpcOutcome(gpa, "{\"ok\":true,\"result\":{}}", &eb) == .ok);
    try std.testing.expect(parseRpcOutcome(gpa, "{\"ok\":false,\"error\":{\"code\":\"NEEDS_PREPARATION\",\"message\":\"transcode\"}}", &eb) == .needs_preparation);
    const err_out = parseRpcOutcome(gpa, "{\"ok\":false,\"error\":{\"code\":\"INVALID_PARAMS\",\"message\":\"bad\"}}", &eb);
    try std.testing.expect(err_out == .err);
    try std.testing.expectEqualStrings("INVALID_PARAMS: bad", err_out.err);
}
