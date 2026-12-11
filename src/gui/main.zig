// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const core = @import("core");
const zui = @import("zui");
const c = @import("c");
const Persona = core.persona.Persona;
const loop = core.loop;
const ju = core.json_util;
const window_mod = @import("window.zig");
const ui_mod = @import("ui.zig");
const state_mod = @import("state.zig");
const ipc_worker = @import("ipc_worker.zig");
const pages = @import("pages.zig");
const icons = @import("icons.zig");
const self_test = @import("self_test.zig");
const grid_mod = @import("grid.zig");
const virtual = @import("virtual.zig");
const TAG_WAYLAND: u64 = 1;
const TAG_IPC: u64 = 2;
const TAG_RETRY: u64 = 3;
const TAG_SIGNAL: u64 = 4;
const TAG_LIVE: u64 = 5;
const TAG_IDLE: u64 = 6;
const TAG_SUB: u64 = 7;
extern "c" fn setenv(name: [*:0]const u8, val: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn flock(fd: c_int, op: c_int) c_int;
extern "c" fn opendir(name: [*:0]const u8) ?*anyopaque;
const Dirent = extern struct { d_ino: u64, d_off: i64, d_reclen: u16, d_type: u8, d_name: [256]u8 };
extern "c" fn readdir(dirp: *anyopaque) ?*const Dirent;
extern "c" fn closedir(dirp: *anyopaque) c_int;
const LOCK_EX: c_int = 2;
const LOCK_NB: c_int = 4;

/// Filters out software Vulkan ICDs (lavapipe/swiftshader) and non-display GPU ICDs
/// before zui/Vulkan loader initialization so libLLVM/Mesa software drivers are not loaded (~22 MiB RSS saved).
fn filterGuiVulkanIcds() void {
    if (getenv("VK_LOADER_DRIVERS_DISABLE") == null) {
        _ = setenv("VK_LOADER_DRIVERS_DISABLE", "*lvp*,*lavapipe*,*swiftshader*,*gfxstream*", 0);
    }
    if (getenv("VK_DRIVER_FILES") != null or getenv("VK_ICD_FILENAMES") != null) return;
    const target_vendor = readConnectedDisplayVendorGui();
    if (target_vendor == 0) return;
    const dirs = [_][:0]const u8{
        "/usr/share/vulkan/icd.d",
        "/etc/vulkan/icd.d",
        "/run/opengl-driver/share/vulkan/icd.d",
    };
    var out: [4096]u8 = @splat(0);
    var out_len: usize = 0;
    var seen_names: [32][64]u8 = undefined;
    var seen_lens: [32]usize = @splat(0);
    var seen_cnt: usize = 0;
    for (dirs) |dir| {
        const dp = opendir(dir.ptr) orelse continue;
        defer _ = closedir(dp);
        while (readdir(dp)) |ent| {
            const name = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
            if (!std.mem.endsWith(u8, name, ".json")) continue;
            if (icdHas(name, "lvp") or icdHas(name, "lavapipe") or icdHas(name, "swiftshader") or icdHas(name, "virtio") or icdHas(name, "gfxstream")) continue;
            const match = switch (target_vendor) {
                0x10de => icdHas(name, "nvidia") or icdHas(name, "nouveau") or icdHas(name, "nvk"),
                0x1002 => icdHas(name, "radeon") or icdHas(name, "amd"),
                0x8086 => icdHas(name, "intel"),
                else => false,
            };
            if (!match) continue;
            var dup = false;
            for (0..seen_cnt) |si| {
                if (seen_lens[si] == name.len and std.mem.eql(u8, seen_names[si][0..seen_lens[si]], name)) {
                    dup = true;
                    break;
                }
            }
            if (dup) continue;
            if (seen_cnt < seen_names.len) {
                seen_lens[seen_cnt] = core.pathguard.copyToBuf(&seen_names[seen_cnt], name);
                seen_cnt += 1;
            }
            const sep: []const u8 = if (out_len > 0) ":" else "";
            if (std.fmt.bufPrint(out[out_len..], "{s}{s}/{s}", .{ sep, dir, name })) |s| {
                out_len += s.len;
            } else |_| break;
        }
    }
    if (out_len > 0 and out_len < out.len) {
        out[out_len] = 0;
        _ = setenv("VK_DRIVER_FILES", @ptrCast(&out[0]), 0);
    }
}

fn icdHas(hay: []const u8, ned: []const u8) bool {
    if (ned.len > hay.len) return false;
    var i: usize = 0;
    while (i + ned.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i .. i + ned.len], ned)) return true;
    }
    return false;
}

fn readConnectedDisplayVendorGui() u32 {
    const dp = opendir("/sys/class/drm") orelse return 0;
    defer _ = closedir(dp);
    var pbuf: [256]u8 = undefined;
    var vbuf: [64]u8 = undefined;
    while (readdir(dp)) |ent| {
        const name = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
        if (!std.mem.startsWith(u8, name, "card")) continue;
        const dash = std.mem.indexOfScalar(u8, name, '-') orelse continue;
        const card = name[0..dash];
        const status_path = std.fmt.bufPrint(&pbuf, "/sys/class/drm/{s}/status", .{name}) catch continue;
        const status_txt = core.pathguard.readFileBuf(&vbuf, status_path) catch continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, status_txt, " \t\r\n"), "connected")) continue;
        const vend_path = std.fmt.bufPrint(&pbuf, "/sys/class/drm/{s}/device/vendor", .{card}) catch continue;
        const vend_txt = core.pathguard.readFileBuf(&vbuf, vend_path) catch continue;
        const trimmed = std.mem.trim(u8, vend_txt, " \t\r\n");
        const hex = if (std.mem.startsWith(u8, trimmed, "0x") or std.mem.startsWith(u8, trimmed, "0X")) trimmed[2..] else trimmed;
        if (std.fmt.parseInt(u32, hex, 16)) |vid| {
            if (vid != 0) return vid;
        } else |_| {}
    }
    return 0;
}

fn acquireSingleInstanceLock(sock_path: []const u8) enum { ok, already_running, unavailable } {
    const dir = std.fs.path.dirname(sock_path) orelse return .unavailable;
    core.pathguard.mkdirAll(dir) catch return .unavailable;
    var lbuf: [4096]u8 = undefined;
    const lz = core.pathguard.fmtZ(&lbuf, "{s}/gui.lock", .{dir}) catch return .unavailable;
    const rc = linux.open(lz.ptr, .{ .ACCMODE = .RDWR, .CREAT = true, .CLOEXEC = true }, 0o600);
    if (linux.errno(rc) != .SUCCESS) return .unavailable;
    const fd: i32 = @intCast(rc);
    if (flock(fd, LOCK_EX | LOCK_NB) != 0) {
        _ = linux.close(fd);
        return .already_running;
    }
    // Intentionally keep fd open for process lifetime so kernel releases flock atomically on exit.
    return .ok;
}

const SubClient = struct {
    fd: i32 = -1,
    subscribed: bool = false,
    last_try_ns: u64 = 0,
    buf: [4096]u8 = undefined,
    len: usize = 0,

    fn close(self: *SubClient, lp: *loop.Loop) void {
        if (self.fd >= 0) {
            lp.remove(self.fd);
            _ = linux.close(self.fd);
            self.fd = -1;
        }
        self.subscribed = false;
        self.len = 0;
    }

    fn tryConnect(self: *SubClient, lp: *loop.Loop, sock_path: []const u8, now_ns: u64) void {
        if (self.fd >= 0) return;
        if (self.last_try_ns > 0 and now_ns -| self.last_try_ns < 5 * std.time.ns_per_s) return;
        self.last_try_ns = now_ns;
        var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
        _ = std.fmt.bufPrintSentinel(&addr.path, "{s}", .{sock_path}, 0) catch return;
        const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
        if (linux.errno(rc) != .SUCCESS) return;
        const fd: i32 = @intCast(rc);
        const cr = linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un));
        const ce = linux.errno(cr);
        if (ce != .SUCCESS and ce != .INPROGRESS) {
            _ = linux.close(fd);
            return;
        }
        const req = "{\"v\":1,\"id\":\"gui-sub\",\"method\":\"subscribe\",\"params\":{}}\n";
        _ = linux.write(fd, req.ptr, req.len);
        lp.add(fd, linux.EPOLL.IN, TAG_SUB) catch {
            _ = linux.close(fd);
            return;
        };
        self.fd = fd;
        self.len = 0;
        self.subscribed = false;
    }

    fn onReadable(self: *SubClient, gpa: std.mem.Allocator, lp: *loop.Loop, st: *state_mod.AppState, worker: *ipc_worker.IpcWorker, win: *window_mod.Window, now_ns: u64) void {
        if (self.fd < 0) return;
        while (true) {
            if (self.len >= self.buf.len) self.len = 0;
            const n = linux.read(self.fd, self.buf[self.len..].ptr, self.buf.len - self.len);
            const e = linux.errno(n);
            if (e == .AGAIN) break;
            if (e != .SUCCESS or n == 0) {
                self.close(lp);
                return;
            }
            self.len += n;
            var start: usize = 0;
            while (std.mem.indexOfScalarPos(u8, self.buf[0..self.len], start, '\n')) |nl| {
                const line = self.buf[start..nl];
                start = nl + 1;
                self.handleLine(gpa, st, worker, win, line, now_ns);
            }
            if (start > 0) {
                const rem = self.len - start;
                for (0..rem) |ri| self.buf[ri] = self.buf[start + ri];
                self.len = rem;
            }
        }
    }

    fn handleLine(self: *SubClient, gpa: std.mem.Allocator, st: *state_mod.AppState, worker: *ipc_worker.IpcWorker, win: *window_mod.Window, line: []const u8, now_ns: u64) void {
        if (line.len == 0) return;
        const parsed = std.json.parseFromSlice(std.json.Value, gpa, line, .{}) catch return;
        defer parsed.deinit();
        if (parsed.value != .object) return;
        const obj = parsed.value.object;
        if (obj.get("ok")) |ok_v| if (ok_v == .bool and ok_v.bool) {
            self.subscribed = true;
            return;
        };
        const kind = ju.getOptStr(obj, "kind") orelse return;
        if (std.mem.eql(u8, kind, "OUTPUT_CHANGED")) {
            worker.enqueue(.{ .kind = .refresh_outputs, .urgent = false });
        } else if (std.mem.eql(u8, kind, "STATE_CHANGED") or std.mem.eql(u8, kind, "MEDIA_CHANGED") or std.mem.eql(u8, kind, "WALLPAPER_APPLIED")) {
            worker.enqueue(.{ .kind = .poll_live, .urgent = false });
        } else if (std.mem.eql(u8, kind, "SCAN_FINISHED")) {
            worker.enqueue(.{ .kind = .refresh_media, .urgent = false });
        } else if (std.mem.eql(u8, kind, "MEDIA_PREPARED")) {
            st.prepare_active = false;
            st.prepare_progress = 100;
            setToast(st, .prepare_ready);
            if (ju.getOptStr(obj, "media")) |mp| {
                if (st.pending_apply_len > 0 and std.mem.eql(u8, st.pendingApplyPath(), mp)) {
                    st.pending_apply_len = 0;
                    worker.enqueueArgs(.apply_wallpaper, mp, st.targetOutput(), .{ .urgent = true });
                }
            }
            win.dirty = true;
        } else if (std.mem.eql(u8, kind, "ERROR")) {
            const msg = ju.getOptStr(obj, "message") orelse "daemon error";
            if (ju.getOptStr(obj, "media")) |mp| {
                if (st.prepare_path_len > 0 and std.mem.eql(u8, st.preparePath(), mp)) st.prepare_active = false;
                if (st.pending_apply_len > 0 and std.mem.eql(u8, st.pendingApplyPath(), mp)) st.pending_apply_len = 0;
            }
            recordErrorFeedback(st, msg, now_ns);
            win.dirty = true;
        }
    }
};
const help_text_zh =
    "liuguang-gui " ++ core.version ++ " — 流光控制面板 (ZUI / Vulkan 1.3)\n" ++
    \\
    \\用法:
    \\  liuguang-gui [--persona auto|user|system] [--lang system|zh-Hans|en-US]
    \\               [--socket PATH] [--config PATH]
    \\               [--open-page library|playlists|displays|settings|about]
    \\               [--show-shortcuts] [--frosted-glass|--no-frosted-glass]
    \\               [--liquid-glass|--no-liquid-glass]
    \\               [--scroll-y PX] [--dump-layout PATH] [--demo-prepare ITEM]
    \\               [--demo-apply ITEM] [--self-test]
    \\
    ;
const help_text_en =
    "liuguang-gui " ++ core.version ++ " — Liuguang Control Panel (ZUI / Vulkan 1.3)\n" ++
    \\
    \\Usage:
    \\  liuguang-gui [--persona auto|user|system] [--lang system|zh-Hans|en-US]
    \\               [--socket PATH] [--config PATH]
    \\               [--open-page library|playlists|displays|settings|about]
    \\               [--show-shortcuts] [--frosted-glass|--no-frosted-glass]
    \\               [--liquid-glass|--no-liquid-glass]
    \\               [--scroll-y PX] [--dump-layout PATH] [--demo-prepare ITEM]
    \\               [--demo-apply ITEM] [--self-test]
    \\
    ;
pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    var persona_arg: ?[]const u8 = null;
    var lang_arg: ?[]const u8 = null;
    var sock_ov: ?[]const u8 = null;
    var cfg_ov: ?[]const u8 = null;
    var open_page: ?state_mod.Page = null;
    var want_help = false;
    var show_shortcuts = false;
    var run_self_test = false;
    var frosted_ov: ?bool = null;
    var liquid_glass_ov: ?bool = null;
    var scroll_y_ov: ?f32 = null;
    var dump_layout_path: ?[]const u8 = null;
    var demo_prepare: ?[]const u8 = null;
    var demo_apply: ?[]const u8 = null;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        if (std.mem.eql(u8, a, "-h") or std.mem.eql(u8, a, "--help") or std.mem.eql(u8, a, "help")) {
            want_help = true;
        } else if (core.config.takeOpt(argv, &i, "--lang")) |v| {
            lang_arg = v orelse return 2;
        } else if (core.config.takeOpt(argv, &i, "--persona")) |v| {
            persona_arg = v orelse return 2;
        } else if (core.config.takeOpt(argv, &i, "--socket")) |v| {
            sock_ov = v orelse return 2;
        } else if (core.config.takeOpt(argv, &i, "--config")) |v| {
            cfg_ov = v orelse return 2;
        } else if (core.config.takeOpt(argv, &i, "--open-page")) |v| {
            open_page = state_mod.Page.parse(v orelse return 2) orelse return 2;
        } else if (std.mem.eql(u8, a, "--show-shortcuts")) {
            show_shortcuts = true;
        } else if (std.mem.eql(u8, a, "--self-test")) {
            run_self_test = true;
        } else if (std.mem.eql(u8, a, "--frosted-glass")) {
            frosted_ov = true;
        } else if (std.mem.eql(u8, a, "--no-frosted-glass")) {
            frosted_ov = false;
        } else if (std.mem.eql(u8, a, "--liquid-glass")) {
            liquid_glass_ov = true;
        } else if (std.mem.eql(u8, a, "--no-liquid-glass")) {
            liquid_glass_ov = false;
        } else if (core.config.takeOpt(argv, &i, "--scroll-y")) |v| {
            scroll_y_ov = std.fmt.parseFloat(f32, v orelse return 2) catch return 2;
        } else if (core.config.takeOpt(argv, &i, "--dump-layout")) |v| {
            dump_layout_path = v orelse return 2;
        } else if (core.config.takeOpt(argv, &i, "--demo-prepare")) |v| {
            demo_prepare = v orelse return 2;
        } else if (core.config.takeOpt(argv, &i, "--demo-apply")) |v| {
            demo_apply = v orelse return 2;
        } else {
            const l = core.locale.resolve(lang_arg, "system", init.environ_map);
            const em = core.locale.pick(l, "liuguang-gui: 未知选项\n", "liuguang-gui: unknown option\n");
            _ = linux.write(2, em.ptr, em.len);
            return 2;
        }
    }
    const persona = Persona.resolve(persona_arg, init.environ_map) catch return 2;
    var cfg_buf: [4096]u8 = undefined;
    var prefs_buf: [4096]u8 = undefined;
    var sock_buf: [4096]u8 = undefined;
    const cfg_path = cfg_ov orelse try persona.configPathBuf(&cfg_buf, init.environ_map);
    const prefs_path = try persona.prefsPathBuf(&prefs_buf, init.environ_map, cfg_ov);
    const sock_path = sock_ov orelse try persona.socketPathBuf(&sock_buf, init.environ_map);
    if (lang_arg) |la| if (core.locale.Pref.parse(la) == null) {
        const l = core.locale.resolve(null, "system", init.environ_map);
        const em = core.locale.pick(l, "liuguang-gui: 无效的 --lang（应为 system|zh-Hans|en-US）\n", "liuguang-gui: invalid --lang (expected system|zh-Hans|en-US)\n");
        _ = linux.write(2, em.ptr, em.len);
        return 2;
    };
    if (want_help) {
        var pf = core.config.Prefs.loadFile(gpa, prefs_path) catch null;
        var saved_loc: []const u8 = "system";
        if (pf) |*p| {
            saved_loc = if (core.locale.Pref.parse(p.locale)) |pr| pr.wire() else "system";
            p.deinit(gpa);
        }
        const h = core.locale.pick(core.locale.resolve(lang_arg, saved_loc, init.environ_map), help_text_zh, help_text_en);
        _ = linux.write(1, h.ptr, h.len);
        return 0;
    }
    if (run_self_test) {
        return try self_test.run(gpa, sock_path, cfg_path, prefs_path);
    }
    if (dump_layout_path == null) {
        if (acquireSingleInstanceLock(sock_path) == .already_running) {
            const l = core.locale.resolve(lang_arg, "system", init.environ_map);
            const em = core.locale.pick(l, "liuguang-gui: 已有实例正在运行\n", "liuguang-gui: another instance is already running\n");
            _ = linux.write(2, em.ptr, em.len);
            return 0;
        }
    }
    filterGuiVulkanIcds();
    var st = try state_mod.AppState.init(gpa, persona, sock_path, cfg_path, prefs_path, lang_arg, init.environ_map);
    defer st.deinit();
    st.syncTextBuffersFromConfig();
    st.autostart_enabled = isAutostartEnabled(gpa, init.environ_map);
    st.demo_prepare_arg = demo_prepare;
    st.demo_apply_arg = demo_apply;
    if (open_page) |p| st.page = p;
    if (show_shortcuts) st.show_shortcuts = true;
    if (frosted_ov) |fg| {
        st.prefs.frosted_glass = fg;
        st.pal.frosted = fg;
    }
    if (liquid_glass_ov) |lg| {
        st.prefs.liquid_glass = lg;
    }
    if (scroll_y_ov) |sy| {
        st.scrollPtr(.settings).setImmediate(sy);
        st.scrollPtr(.lib).setImmediate(sy);
    }
    const win = window_mod.Window.create(
        gpa,
        @intCast(st.prefs.window_width),
        @intCast(st.prefs.window_height),
        st.prefs.frosted_glass,
    ) catch |err| {
        const msg = if (err == error.WaylandConnect)
            core.locale.pick(
                st.lang,
                "liuguang-gui: 无法连接到 Wayland 合成器（需要 Wayland 会话；纯 X11/TTY 环境请使用 `liuguangctl tui`）。\n",
                "liuguang-gui: failed to connect to Wayland compositor (requires a Wayland session; use `liuguangctl tui` on X11/TTY).\n",
            )
        else
            core.locale.pick(
                st.lang,
                "liuguang-gui: 图形窗口初始化失败（可在终端中使用 `liuguangctl tui`）。\n",
                "liuguang-gui: window initialization failed (you can use `liuguangctl tui` in a terminal).\n",
            );
        _ = linux.write(2, msg.ptr, msg.len);
        return 1;
    };
    defer win.deinit();
    win.setTitle(if (st.lang == .zh) "流光" else "Liuguang");
    if (st.prefs.window_maximized and dump_layout_path == null) win.setMaximized(true);
    const worker = try ipc_worker.IpcWorker.spawn(gpa, init.io, st.socket_path, st.config_path, st.lang);
    defer worker.deinit();
    worker.enqueue(.{ .kind = .refresh_all, .urgent = true });
    if (st.persona == .user) worker.enqueue(.{ .kind = .query_service, .urgent = false });
    var lp = try loop.Loop.init();
    defer lp.deinit();
    const retry_tfd = try loop.timerCreate();
    defer _ = linux.close(retry_tfd);
    const live_tfd = try loop.timerCreate();
    defer _ = linux.close(live_tfd);
    const idle_tfd = try loop.timerCreate();
    defer _ = linux.close(idle_tfd);
    const sig_fd = try loop.signalCreate();
    defer _ = linux.close(sig_fd);
    try lp.add(win.fd(), linux.EPOLL.IN, TAG_WAYLAND);
    try lp.add(worker.wake_fd, linux.EPOLL.IN, TAG_IPC);
    try lp.add(retry_tfd, linux.EPOLL.IN, TAG_RETRY);
    try lp.add(live_tfd, linux.EPOLL.IN, TAG_LIVE);
    try lp.add(idle_tfd, linux.EPOLL.IN, TAG_IDLE);
    try lp.add(sig_fd, linux.EPOLL.IN, TAG_SIGNAL);
    if (dump_layout_path == null) loop.timerArmOnceMs(live_tfd, 2000);
    var sub: SubClient = .{};
    defer sub.close(&lp);
    if (dump_layout_path == null) sub.tryConnect(&lp, st.socket_path, loop.monoNs());
    var icon_uploaded = false;
    var layout_dumped = false;
    var glass_pane_pool: [4][zui.glass_mod.max_panes]zui.GlassPane = undefined;
    var replies: std.ArrayList(ipc_worker.WorkerReply) = .empty;
    defer replies.deinit(gpa);
    var evs: [16]linux.epoll_event = undefined;
    while (win.open) {
        const now_ns = loop.monoNs();
        worker.drainReplies(&replies);
        for (replies.items) |rep| {
            applyReply(gpa, &st, win, worker, rep, now_ns);
            win.dirty = true;
        }
        replies.clearRetainingCapacity();
        if (win.pending_events.items.len > 0) {
            syncWindowScrollDrifts(&st, win, now_ns);
            for (win.pending_events.items) |ev| handleEvent(&st, win, worker, init.environ_map, ev, now_ns);
            win.pending_events.clearRetainingCapacity();
            win.dragging = st.dragging_id != 0 or st.scrollbar_drag_slot != .none;
        }
        win.setImeActive(st.focused != .none);
        if (win.configured and win.frame_cb == null and (win.dirty or win.gpu_dirty or win.more)) {
            if (win.ensureCanvas()) |cv| {
                const frame_ns = loop.monoNs();
                const at = win.atlas.?;
                if (!icon_uploaded) {
                    if (decodeAppIcon(gpa, init.environ_map)) |ic| {
                        uploadDecodedIcon(at, ic);
                        gpa.free(ic.rgba);
                    }
                    icon_uploaded = true;
                }
                const scene = cv.scene(0);
                var ui_dumped: ?ui_mod.Ui = null;
                var ui_deferred = false;
                if (win.dirty) {
                    win.text.beginFrame(at);
                    var ui: ui_mod.Ui = .{
                        .gpa = gpa,
                        .atlas = at,
                        .canvas = cv,
                        .scene = scene,
                        .text = &win.text,
                        .pal = &st.pal,
                        .hits = &win.hits,
                        .hover_id = win.hover_id,
                        .width = @floatFromInt(win.width),
                        .height = @floatFromInt(win.height),
                        .liquid_glass = st.prefs.liquid_glass,
                        .glass_pane_pool = &glass_pane_pool,
                    };
                    ui.begin();
                    pages.buildAll(&ui, &st, worker, frame_ns);
                    ui.end();
                    ui_deferred = ui.deferred_picture;
                    if (st.focused != .none) if (st.ime_rect) |ir| {
                        win.setImeCursorRect(@intFromFloat(@max(0.0, ir.x)), @intFromFloat(@max(0.0, ir.y)), @intFromFloat(@max(1.0, ir.w)), @intFromFloat(@max(1.0, ir.h)));
                    };
                    applyAllScrollMotions(&st, scene, frame_ns);
                    ui_dumped = ui;
                }
                syncWindowScrollDrifts(&st, win, frame_ns);
                const was_more = win.more;
                const drawn = win.presentFrame(frame_ns, st.pal.windowBg());
                if (ui_deferred) win.dirty = true;
                if (dump_layout_path) |dp| {
                    if (drawn and !layout_dumped and st.daemon_online) {
                        if (ui_dumped) |*u| u.dumpLayoutJson(dp) catch {};
                        layout_dumped = true;
                    }
                }
                if (drawn) {
                    if (!win.more) {
                        // Settle sync once after a GPU glide stops so newly visible thumbs load & hover refreshes.
                        if (was_more) {
                            var need_sync = win.refreshHover();
                            for (&st.scrolls) |*sc| {
                                _ = sc.settleAt(frame_ns);
                                if (sc.needsSettleSync(frame_ns)) need_sync = true;
                            }
                            if (need_sync) win.dirty = true;
                        }
                        loop.timerArmOnceMs(idle_tfd, 800);
                    } else {
                        loop.timerDisarm(idle_tfd);
                    }
                }
                const hover_video = if (st.hover_card_idx) |hidx| (hidx < st.media.items.len and st.media.items[hidx].isVideo()) else false;
                var retry_ms: ?u32 = null;
                if (!drawn and (win.dirty or win.gpu_dirty)) {
                    retry_ms = 4;
                } else {
                    if (st.transform_pending) retry_ms = 65;
                    if (hover_video) {
                        const hms: u32 = if (st.hover_preview_at_ms == 0) 320 else 900;
                        retry_ms = if (retry_ms) |r| @min(r, hms) else hms;
                    }
                    if (st.toast_kind != null and frame_ns < st.toast_until_ns) {
                        retry_ms = if (retry_ms) |r| @min(r, 1000) else 1000;
                    }
                    if (st.thumb_retry_at_ns != 0) {
                        const rem_ms: u32 = @intCast(@max(@as(u64, 16), (st.thumb_retry_at_ns -| frame_ns + std.time.ns_per_ms - 1) / std.time.ns_per_ms));
                        retry_ms = if (retry_ms) |r| @min(r, rem_ms) else rem_ms;
                    }
                }
                if (retry_ms) |ms| loop.timerArmOnceMs(retry_tfd, ms) else loop.timerDisarm(retry_tfd);
            }
        }
        if (!win.prepareRead()) {
            win.open = false;
            break;
        }
        if (win.pending_events.items.len > 0 or (win.configured and win.frame_cb == null and (win.dirty or win.gpu_dirty or win.more))) {
            win.cancelRead();
            continue;
        }
        const ready = lp.wait(&evs, -1);
        var wl_read = false;
        for (ready) |ev| {
            if (ev.data.u64 == TAG_WAYLAND) {
                wl_read = true;
                if (!win.readAndDispatch()) win.open = false;
                break;
            }
        }
        if (!wl_read) win.cancelRead();
        const wake_ns = loop.monoNs();
        for (ready) |ev| {
            switch (ev.data.u64) {
                TAG_WAYLAND => {},
                TAG_IPC => {},
                TAG_SUB => {
                    if ((ev.events & (linux.EPOLL.HUP | linux.EPOLL.ERR)) != 0) {
                        sub.close(&lp);
                    } else {
                        sub.onReadable(gpa, &lp, &st, worker, win, wake_ns);
                    }
                },
                TAG_RETRY => {
                    _ = loop.timerDrain(retry_tfd);
                    if (st.transform_pending and wake_ns -| st.transform_last_send_ns >= 60 * std.time.ns_per_ms) {
                        flushPendingTransform(&st, worker, wake_ns);
                    }
                    if (st.thumb_retry_at_ns != 0 and wake_ns >= st.thumb_retry_at_ns) {
                        st.thumb_retry_at_ns = 0;
                        win.dirty = true;
                    }
                    if (st.hover_card_idx) |hidx| {
                        if (hidx < st.media.items.len and st.media.items[hidx].isVideo()) {
                            const wait_ns: u64 = if (st.hover_preview_at_ms == 0) 300 * std.time.ns_per_ms else 880 * std.time.ns_per_ms;
                            const ref_ns = if (st.hover_preview_at_ms == 0) st.hover_since_ns else st.hover_last_step_ns;
                            if (wake_ns -| ref_ns >= wait_ns) {
                                st.hover_preview_at_ms = switch (st.hover_preview_at_ms) {
                                    0 => 1000,
                                    1000 => 2000,
                                    2000 => 3000,
                                    else => 1000,
                                };
                                st.hover_last_step_ns = wake_ns;
                                win.dirty = true;
                            } else {
                                loop.timerArmOnceMs(retry_tfd, 120);
                            }
                        }
                    } else if (st.toast_kind != null and wake_ns >= st.toast_until_ns) {
                        st.toast_kind = null;
                        win.dirty = true;
                    } else if (!win.dirty and !win.gpu_dirty and win.more) {
                        win.gpu_dirty = true;
                    }
                    if (!win.dirty and st.thumb_retry_at_ns != 0 and wake_ns < st.thumb_retry_at_ns) {
                        const rem_ms: u32 = @intCast(@max(@as(u64, 16), (st.thumb_retry_at_ns -| wake_ns + std.time.ns_per_ms - 1) / std.time.ns_per_ms));
                        loop.timerArmOnceMs(retry_tfd, rem_ms);
                    }
                },
                TAG_LIVE => {
                    _ = loop.timerDrain(live_tfd);
                    if (dump_layout_path == null and sub.fd < 0) sub.tryConnect(&lp, st.socket_path, wake_ns);
                    worker.enqueue(.{ .kind = .poll_live, .urgent = false });
                    if (st.prepare_active) {
                        const pp = if (st.prepare_path_len > 0) st.preparePath() else if (st.selectedItem()) |it| it.path else null;
                        if (pp) |path| worker.enqueueArgs(.prepare_media, path, null, .{ .urgent = false });
                    }
                    loop.timerArmOnceMs(live_tfd, if (st.prepare_active) 500 else if (sub.subscribed) 5000 else 2000);
                },
                TAG_IDLE => {
                    _ = loop.timerDrain(idle_tfd);
                    const idle_ns = loop.monoNs();
                    var need_sync = false;
                    for (&st.scrolls) |*sc| {
                        _ = sc.settleAt(idle_ns);
                        if (sc.needsSettleSync(idle_ns)) need_sync = true;
                    }
                    if (need_sync) {
                        win.dirty = true;
                        loop.timerArmOnceMs(idle_tfd, 800);
                    } else if (!win.dirty and !win.gpu_dirty and !win.more) {
                        win.idleTrim();
                    }
                },
                TAG_SIGNAL => {
                    while (loop.signalDrain(sig_fd)) |sig| {
                        if (sig == @backingInt(linux.SIG.TERM) or sig == @backingInt(linux.SIG.INT)) {
                            win.open = false;
                        }
                    }
                },
                else => {},
            }
        }
    }
    if (dump_layout_path == null and win.width > 200 and win.height > 200) {
        if (!win.maximized) {
            st.prefs.window_width = @intCast(win.width);
            st.prefs.window_height = @intCast(win.height);
        }
        st.prefs.window_maximized = win.maximized;
        st.prefs.show_page = st.page.name();
        st.prefs.saveAtomic(gpa, st.prefs_path) catch {};
    }
    return 0;
}

fn decodeAppIcon(gpa: std.mem.Allocator, env: *const std.process.Environ.Map) ?icons.DecodedPng {
    var exe_buf: [512]u8 = undefined;
    var rel_buf: [600]u8 = undefined;
    var xdg_buf: [600]u8 = undefined;
    var rel_icon: ?[]const u8 = null;
    const rc = linux.readlink("/proc/self/exe", &exe_buf, exe_buf.len);
    if (linux.errno(rc) == .SUCCESS and rc > 0) {
        const exe = exe_buf[0..rc];
        if (std.mem.lastIndexOfScalar(u8, exe, '/')) |slash| {
            rel_icon = std.fmt.bufPrint(&rel_buf, "{s}/../share/icons/hicolor/256x256/apps/liuguang.png", .{exe[0..slash]}) catch null;
        }
    }
    const xdg_icon: ?[]const u8 = if (env.get("XDG_DATA_HOME")) |xd|
        (if (xd.len > 0) std.fmt.bufPrint(&xdg_buf, "{s}/icons/hicolor/256x256/apps/liuguang.png", .{std.mem.trimEnd(u8, xd, "/")}) catch null else null)
    else if (env.get("HOME")) |h|
        std.fmt.bufPrint(&xdg_buf, "{s}/.local/share/icons/hicolor/256x256/apps/liuguang.png", .{std.mem.trimEnd(u8, h, "/")}) catch null
    else
        null;
    const candidates = [_]?[]const u8{
        rel_icon,
        xdg_icon,
        "packaging/icons/liuguang-256.png",
        "/usr/local/share/icons/hicolor/256x256/apps/liuguang.png",
        "/usr/share/icons/hicolor/256x256/apps/liuguang.png",
    };
    for (candidates) |opt_p| {
        const p = opt_p orelse continue;
        const bytes = core.pathguard.readFileAlloc(gpa, p, 512 * 1024) catch continue;
        defer gpa.free(bytes);
        return icons.decodePngPremul(gpa, bytes) catch continue;
    }
    return null;
}

fn uploadDecodedIcon(at: *zui.Atlas, img: icons.DecodedPng) void {
    at.picture("app:liuguang-icon", .{
        .format = .rgba8,
        .width = img.width,
        .height = img.height,
        .bytes = img.rgba,
        .mips = false,
    }) catch {};
}

fn syncWindowScrollDrifts(st: *const state_mod.AppState, win: *window_mod.Window, now_ns: u64) void {
    for (0..virtual.SLOT_COUNT) |i| {
        win.scroll_drifts[i] = st.scrolls[i].driftAt(now_ns);
    }
}

fn applyAllScrollMotions(st: *const state_mod.AppState, scene: *zui.Scene, now_ns: u64) void {
    inline for (1..virtual.SLOT_COUNT) |i| {
        const slot: virtual.ScrollSlot = @fromBackingInt(@intCast(i));
        st.scrolls[i].applyMotion(slot, scene, now_ns);
    }
}

fn scrollTargetSlot(st: *const state_mod.AppState, x: f32, y: f32) virtual.ScrollSlot {
    return switch (st.page) {
        .library => if (st.prefs.show_details and st.scrolls[virtual.ScrollSlot.details.idx()].containsPoint(x, y)) .details else .lib,
        .playlists => if (st.scrolls[virtual.ScrollSlot.playlist_entries.idx()].containsPoint(x, y))
            .playlist_entries
        else if (st.scrolls[virtual.ScrollSlot.playlists_list.idx()].containsPoint(x, y))
            .playlists_list
        else
            .none,
        .displays => .displays,
        .settings => .settings,
        .about => .about,
    };
}

fn commitScrollResult(st: *const state_mod.AppState, win: *window_mod.Window, slot: virtual.ScrollSlot, res: virtual.ScrollResult, now_ns: u64) void {
    switch (res) {
        .none => {},
        .gpu_only => {
            if (win.canvas) |cv| {
                st.scrolls[slot.idx()].applyMotion(slot, cv.scene(0), now_ns);
                win.scroll_drifts[slot.idx()] = st.scrolls[slot.idx()].driftAt(now_ns);
                win.gpu_dirty = true;
            } else {
                win.dirty = true;
            }
        },
        .rebuild => {
            win.dirty = true;
        },
    }
}

fn handleEvent(st: *state_mod.AppState, win: *window_mod.Window, worker: *ipc_worker.IpcWorker, env: *const std.process.Environ.Map, ev: window_mod.Event, now_ns: u64) void {
    switch (ev) {
        .resized => {
            st.invalidateAllScrolls();
            win.dirty = true;
        },
        .hover => |hid| {
            if (hid >= pages.ID_CARD_BASE and hid < pages.ID_CARD_FAV_BASE) {
                const idx = hid - pages.ID_CARD_BASE;
                if (st.hover_card_idx == null or st.hover_card_idx.? != idx) {
                    st.hover_card_idx = idx;
                    st.hover_since_ns = now_ns;
                    st.hover_last_step_ns = now_ns;
                    st.hover_preview_at_ms = 0;
                }
            } else if (hid >= pages.ID_CARD_FAV_BASE and hid < pages.ID_PL_ENT_UP_BASE) {
                // Keep parent card hovered when moving onto its favorite star.
            } else {
                st.hover_card_idx = null;
                st.hover_preview_at_ms = 0;
            }
            win.dirty = true;
        },
        .motion => |m| {
            if (st.scrollbar_drag_slot != .none) {
                const slot = st.scrollbar_drag_slot;
                const res = st.scrollPtr(slot).dragScrollbarTo(m.y, st.scrollbar_drag_grab, now_ns);
                commitScrollResult(st, win, slot, res, now_ns);
            } else if (st.dragging_id == pages.ID_LIB_ZOOM) {
                const t = std.math.clamp((m.x - st.zoom_slider_x) / @max(1.0, st.zoom_slider_w), 0.0, 1.0);
                const next_sz = 160 + @as(i32, @intFromFloat(@round(t * 10.0))) * 20;
                if (next_sz != st.prefs.card_size) {
                    st.prefs.card_size = next_sz;
                    st.scrollPtr(.lib).invalidate();
                    win.dirty = true;
                }
            } else if (st.dragging_id == pages.ID_DET_BRI_SLIDER) {
                const t = std.math.clamp((m.x - st.bri_slider_x) / @max(1.0, st.bri_slider_w), 0.0, 1.0);
                const val = std.math.clamp(@round((0.10 + t * 1.40) * 20.0) / 20.0, core.config.MIN_BRIGHTNESS, core.config.MAX_BRIGHTNESS);
                pushTransformDebounced(st, worker, .{ .brightness = val }, now_ns);
                win.dirty = true;
            } else if (st.dragging_id == pages.ID_DET_PAPER_INTENSITY) {
                const t = std.math.clamp((m.x - st.paper_slider_x) / @max(1.0, st.paper_slider_w), 0.0, 1.0);
                pushTransformDebounced(st, worker, .{ .filter_intensity = @round(t * 100.0) / 100.0 }, now_ns);
                win.dirty = true;
            }
        },
        .release => {
            if (st.dragging_id == pages.ID_LIB_ZOOM) st.prefs.saveAtomic(st.gpa, st.prefs_path) catch {};
            if (st.dragging_id == pages.ID_DET_BRI_SLIDER and st.transform_pending) flushPendingTransform(st, worker, now_ns);
            if (st.dragging_id == pages.ID_DET_PAPER_INTENSITY and st.transform_pending) flushPendingTransform(st, worker, now_ns);
            if (st.scrollbar_drag_slot != .none or st.dragging_id != 0) win.dirty = true;
            st.dragging_id = 0;
            st.scrollbar_drag_slot = .none;
        },
        .ime_commit => |txt| {
            st.preedit_len = 0;
            appendFocusedText(st, txt);
            win.dirty = true;
        },
        .ime_preedit => |txt| {
            st.setPreedit(txt);
            win.dirty = true;
        },
        .scroll => |sc_ev| {
            const had_dd = st.open_dropdown != 0;
            st.open_dropdown = 0;
            if (had_dd) win.dirty = true;
            // Clear card hover while scrolling (matches Ryn pointer.scrollFrom) to avoid hover churn.
            if (st.hover_card_idx != null) {
                st.hover_card_idx = null;
                st.hover_preview_at_ms = 0;
            }
            const slot = scrollTargetSlot(st, sc_ev.x, sc_ev.y);
            if (slot != .none) {
                const res = st.scrollPtr(slot).scrollBy(sc_ev.dy * 3.0, sc_ev.lines, sc_ev.wheel, now_ns);
                commitScrollResult(st, win, slot, res, now_ns);
            }
        },
        .key => |k| {
            win.dirty = true;
            if (k.ctrl and (k.sym == 'k' or k.sym == 'K')) {
                st.show_palette = !st.show_palette;
                if (st.show_palette) {
                    st.palette_len = 0;
                    st.palette_sel = 0;
                    st.focused = .palette;
                    st.open_dropdown = 0;
                    st.ctx_menu_idx = null;
                    st.show_telemetry = false;
                } else if (st.focused == .palette) {
                    st.clearFocus();
                }
                return;
            }
            if (k.ctrl and (k.sym == 'f' or k.sym == 'F')) {
                st.show_palette = false;
                st.page = .library;
                st.focused = .search;
                st.search_focused = true;
                return;
            }
            if (k.sym == 0xff1b) {
                if (st.show_palette) {
                    st.show_palette = false;
                } else if (st.confirm_delete_playlist) st.confirm_delete_playlist = false else if (st.show_shortcuts) st.show_shortcuts = false else if (st.show_about_modal) st.show_about_modal = false else if (st.open_dropdown != 0) st.open_dropdown = 0 else if (st.ctx_menu_idx != null) st.ctx_menu_idx = null else if (st.show_telemetry) st.show_telemetry = false else if (st.search_len > 0) {
                    st.search_len = 0;
                    st.rebuildFiltered();
                }
                flushSettingsFocus(st, worker);
                st.clearFocus();
                return;
            }
            if (st.show_palette) {
                var entries: [8]state_mod.PaletteEntry = undefined;
                var q_buf: [256]u8 = undefined;
                const q = st.formatInputWithPreedit(.palette, st.palette_buf[0..st.palette_len], &q_buf);
                const cnt = state_mod.collectPaletteEntries(st, q, &entries);
                if (k.sym == 0xff52) {
                    if (st.palette_sel > 0) st.palette_sel -= 1;
                    return;
                } else if (k.sym == 0xff54) {
                    if (cnt > 0 and st.palette_sel + 1 < cnt) st.palette_sel += 1;
                    return;
                } else if (k.sym == 0xff0d) {
                    if (cnt > 0 and st.palette_sel < cnt) {
                        executePaletteAction(st, win, worker, entries[st.palette_sel].action);
                    }
                    st.show_palette = false;
                    st.clearFocus();
                    return;
                }
            }
            if (k.sym == 0xffbe) {
                st.show_shortcuts = !st.show_shortcuts;
                return;
            }
            if (k.sym == 0xffc2) {
                st.invalidateThumbs();
                worker.enqueue(.{ .kind = .rescan, .urgent = true });
                return;
            }
            if (st.focused != .none) {
                if (k.sym == 0xff08) {
                    popFocusedText(st);
                } else if (k.ctrl and (k.sym == 'u' or k.sym == 'U')) {
                    clearFocusedText(st);
                } else if (k.sym == 0xff0d) {
                    flushSettingsFocus(st, worker);
                    st.clearFocus();
                } else if (k.text.len > 0 and k.text[0] >= 0x20) appendFocusedText(st, k.text);
                return;
            }
            if (k.sym == ' ') {
                worker.enqueue(.{ .kind = if (st.paused) .resume_play else .pause, .urgent = true });
            } else if (k.sym == 0xff53) {
                worker.enqueue(.{ .kind = .next, .urgent = true });
            } else if (k.sym == 0xff51) {
                if (st.history.items.len > 0) {
                    worker.enqueue(.{ .kind = .apply_wallpaper, .arg1 = st.history.pop().?, .urgent = true });
                } else setToast(st, .no_history);
            }
        },
        .press => |p| {
            win.dirty = true;
            if (p.button == 0x111) {
                if (p.id >= pages.ID_CARD_BASE and p.id < pages.ID_CARD_FAV_BASE) {
                    st.ctx_menu_idx = p.id - pages.ID_CARD_BASE;
                    st.ctx_menu_x = p.x;
                    st.ctx_menu_y = p.y;
                } else st.ctx_menu_idx = null;
                return;
            }
            if (p.button != 0x110) return;
            if (virtual.ScrollSlot.fromScrollbarHitId(p.id)) |slot| {
                st.open_dropdown = 0;
                st.scrollbar_drag_slot = slot;
                const drag = st.scrollPtr(slot).beginScrollbarDrag(p.y, now_ns);
                st.scrollbar_drag_grab = drag.grab;
                commitScrollResult(st, win, slot, drag.res, now_ns);
                return;
            }
            if (p.id == pages.ID_MODAL_BACKDROP) {
                st.ctx_menu_idx = null;
                st.open_dropdown = 0;
                return;
            }
            if (p.id >= pages.ID_DD_ITEM_BASE and p.id < pages.ID_DD_ITEM_BASE + 32) {
                applyDropdownChoice(st, win, worker, env, p.id - pages.ID_DD_ITEM_BASE);
                st.open_dropdown = 0;
                return;
            }
            if (isDropdownId(p.id)) {
                if (st.open_dropdown == p.id) {
                    st.open_dropdown = 0;
                } else {
                    st.open_dropdown = p.id;
                    for (win.hits.items) |h| if (h.id == p.id) {
                        const dy = if (h.scroll_slot != .none) win.scroll_drifts[h.scroll_slot.idx()] else 0.0;
                        st.dd_x = h.rect.x;
                        st.dd_y = h.rect.y + dy;
                        st.dd_w = h.rect.w;
                        st.dd_h = h.rect.h;
                        break;
                    };
                }
                return;
            }
            st.open_dropdown = 0;
            if (p.id != pages.ID_LIB_SEARCH and p.id != pages.ID_SET_SRC_PATH and p.id != pages.ID_PL_NAME_INPUT and
                p.id != pages.ID_SET_GAMES_INPUT and p.id != pages.ID_SET_IGNORE_INPUT and p.id != pages.ID_PAL_INPUT)
            {
                flushSettingsFocus(st, worker);
                st.clearFocus();
            }
            if (p.id == pages.ID_PAL_INPUT) {
                st.focused = .palette;
                return;
            }
            if (p.id >= pages.ID_PAL_ITEM_BASE and p.id < pages.ID_PAL_ITEM_BASE + 8) {
                const pick = p.id - pages.ID_PAL_ITEM_BASE;
                var entries: [8]state_mod.PaletteEntry = undefined;
                var q_buf: [256]u8 = undefined;
                const q = st.formatInputWithPreedit(.palette, st.palette_buf[0..st.palette_len], &q_buf);
                const cnt = state_mod.collectPaletteEntries(st, q, &entries);
                if (pick < cnt) executePaletteAction(st, win, worker, entries[pick].action);
                st.show_palette = false;
                st.clearFocus();
                return;
            }
            if (p.id != pages.ID_HDR_FPS) st.show_telemetry = false;
            if (p.id >= pages.ID_PL_ENT_DEL_BASE) {
                if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
                    const ei = p.id - pages.ID_PL_ENT_DEL_BASE;
                    if (ei < st.playlists.items[pi].entries.items.len) {
                        _ = st.playlists.items[pi].entries.orderedRemove(ei);
                        st.playlist_dirty = true;
                    }
                };
                return;
            }
            if (p.id >= pages.ID_PL_ENT_DN_BASE) {
                if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
                    const ei = p.id - pages.ID_PL_ENT_DN_BASE;
                    const es = st.playlists.items[pi].entries.items;
                    if (ei + 1 < es.len) {
                        std.mem.swap([]const u8, &es[ei], &es[ei + 1]);
                        st.playlist_dirty = true;
                    }
                };
                return;
            }
            if (p.id >= pages.ID_PL_ENT_UP_BASE) {
                if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
                    const ei = p.id - pages.ID_PL_ENT_UP_BASE;
                    const es = st.playlists.items[pi].entries.items;
                    if (ei > 0 and ei < es.len) {
                        std.mem.swap([]const u8, &es[ei], &es[ei - 1]);
                        st.playlist_dirty = true;
                    }
                };
                return;
            }
            if (p.id >= pages.ID_CARD_FAV_BASE) {
                const idx = p.id - pages.ID_CARD_FAV_BASE;
                if (idx < st.media.items.len) st.toggleFavorite(st.media.items[idx].id);
                return;
            }
            if (p.id >= pages.ID_CARD_BASE and p.id < pages.ID_CARD_FAV_BASE) {
                const idx = p.id - pages.ID_CARD_BASE;
                if (idx < st.media.items.len) {
                    const item = &st.media.items[idx];
                    st.setSelected(item.id);
                    st.press_anim_idx = idx;
                    st.press_anim_ns = now_ns;
                    if (st.last_card_click_idx != null and st.last_card_click_idx.? == idx and now_ns -| st.last_card_click_ns < 500 * std.time.ns_per_ms) {
                        return;
                    }
                    st.last_card_click_idx = idx;
                    st.last_card_click_ns = now_ns;
                    if (std.mem.eql(u8, item.compat, "unsupported")) {
                        setToast(st, .media_unsupported);
                        return;
                    }
                    if (st.currentMediaPath()) |cp| st.pushHistory(cp);
                    worker.enqueueArgs(.apply_wallpaper, item.path, st.targetOutput(), .{ .urgent = true });
                }
                return;
            }
            if (p.id >= pages.ID_PL_ROW_BASE and p.id < pages.ID_DISP_APPLY_BASE) {
                const idx = p.id - pages.ID_PL_ROW_BASE;
                if (idx < st.playlists.items.len) {
                    st.selected_playlist_idx = idx;
                    st.playlist_dirty = false;
                    st.scrollPtr(.playlist_entries).setImmediate(0);
                    st.syncPlaylistNameBuf();
                }
                return;
            }
            if (p.id >= pages.ID_DISP_APPLY_BASE and p.id < pages.ID_DISP_NEXT_BASE) {
                const idx = p.id - pages.ID_DISP_APPLY_BASE;
                if (idx < st.channels.items.len) {
                    const mp = if (st.selectedItem()) |it| it.path else st.currentMediaPath() orelse return;
                    worker.enqueueArgs(.apply_wallpaper, mp, st.channels.items[idx].output, .{ .urgent = true });
                }
                return;
            }
            if (p.id >= pages.ID_DISP_NEXT_BASE and p.id < pages.ID_DISP_PIN_BASE) {
                const idx = p.id - pages.ID_DISP_NEXT_BASE;
                if (idx < st.channels.items.len) worker.enqueueArgs(.next, st.channels.items[idx].output, null, .{ .urgent = true });
                return;
            }
            if (p.id >= pages.ID_DISP_PIN_BASE and p.id < pages.ID_SET_SRC_REFRESH_BASE) {
                const idx = p.id - pages.ID_DISP_PIN_BASE;
                if (idx < st.channels.items.len) worker.enqueueArgs(.set_pinned, st.channels.items[idx].output, null, .{ .pin = !st.channels.items[idx].pinned, .urgent = true });
                return;
            }
            if (p.id >= pages.ID_SET_SRC_REFRESH_BASE and p.id < pages.ID_SET_SRC_DELETE_BASE) {
                const idx = p.id - pages.ID_SET_SRC_REFRESH_BASE;
                st.invalidateThumbs();
                if (idx < st.sources.items.len) {
                    worker.enqueueArgs(.scan_source, st.sources.items[idx].id, null, .{ .urgent = true });
                } else {
                    worker.enqueue(.{ .kind = .rescan, .urgent = true });
                }
                return;
            }
            if (p.id >= pages.ID_SET_SRC_DELETE_BASE and p.id < pages.ID_DD_ITEM_BASE) {
                const idx = p.id - pages.ID_SET_SRC_DELETE_BASE;
                if (idx < st.sources.items.len) {
                    worker.enqueueArgs(.remove_source, st.sources.items[idx].id, null, .{ .urgent = true });
                }
                return;
            }
            switch (p.id) {
                pages.ID_NAV_LIBRARY => {
                    st.page = .library;
                    st.invalidateAllScrolls();
                },
                pages.ID_NAV_PLAYLISTS => {
                    st.page = .playlists;
                    st.invalidateAllScrolls();
                },
                pages.ID_NAV_DISPLAYS => {
                    st.page = .displays;
                    st.invalidateAllScrolls();
                },
                pages.ID_NAV_SETTINGS => {
                    st.page = .settings;
                    st.invalidateAllScrolls();
                },
                pages.ID_NAV_ABOUT => {
                    st.page = .about;
                    st.invalidateAllScrolls();
                },
                pages.ID_HDR_DRAG => win.startMove(),
                pages.ID_WIN_MIN => win.minimize(),
                pages.ID_WIN_MAX => win.toggleMaximize(),
                pages.ID_WIN_CLOSE => win.open = false,
                pages.ID_HDR_REFRESH, pages.ID_SET_RESCAN => {
                    st.invalidateThumbs();
                    worker.enqueue(.{ .kind = .rescan, .urgent = true });
                    worker.enqueue(.{ .kind = .refresh_all, .urgent = true });
                },
                pages.ID_DISP_REFRESH => {
                    worker.enqueue(.{ .kind = .refresh_outputs, .urgent = true });
                },
                pages.ID_LIB_EMPTY_ACTION => {
                    if (st.media.items.len > 0) {
                        st.search_len = 0;
                        st.prefs.filter = "all";
                        st.rebuildFiltered();
                        st.prefs.saveAtomic(st.gpa, st.prefs_path) catch {};
                    } else {
                        st.page = .settings;
                        st.invalidateAllScrolls();
                    }
                },
                pages.ID_HDR_PAUSE => worker.enqueue(.{ .kind = if (st.paused) .resume_play else .pause, .urgent = true }),
                pages.ID_HDR_NEXT => worker.enqueue(.{ .kind = .next, .urgent = true }),
                pages.ID_HDR_FPS => st.show_telemetry = !st.show_telemetry,
                pages.ID_HDR_GRID => {
                    st.prefs.view = "grid";
                    st.scrollPtr(.lib).setImmediate(0);
                    st.prefs.saveAtomic(st.gpa, st.prefs_path) catch {};
                },
                pages.ID_HDR_LIST => {
                    st.prefs.view = "list";
                    st.scrollPtr(.lib).setImmediate(0);
                    st.prefs.saveAtomic(st.gpa, st.prefs_path) catch {};
                },
                pages.ID_HDR_INSPECTOR => {
                    st.prefs.show_details = !st.prefs.show_details;
                    st.invalidateAllScrolls();
                    st.prefs.saveAtomic(st.gpa, st.prefs_path) catch {};
                },
                pages.ID_LIB_SEARCH => {
                    st.focused = .search;
                    st.search_focused = true;
                },
                pages.ID_LIB_ZOOM => {
                    st.dragging_id = pages.ID_LIB_ZOOM;
                    const t = std.math.clamp((p.x - st.zoom_slider_x) / @max(1.0, st.zoom_slider_w), 0.0, 1.0);
                    st.prefs.card_size = 160 + @as(i32, @intFromFloat(@round(t * 10.0))) * 20;
                    st.prefs.saveAtomic(st.gpa, st.prefs_path) catch {};
                },
                pages.ID_DET_APPLY => {
                    if (st.selectedItem()) |it| {
                        if (std.mem.eql(u8, it.compat, "unsupported")) {
                            setToast(st, .media_unsupported);
                            return;
                        }
                        if (st.currentMediaPath()) |cp| st.pushHistory(cp);
                        enqueueApplyWallpaperWithTransform(st, worker, it.path);
                    }
                },
                pages.ID_DET_FAV => {
                    if (st.selectedItem()) |it| st.toggleFavorite(it.id);
                },
                pages.ID_DET_OPEN_DIR => {
                    if (st.selectedItem()) |it| {
                        const dir = std.fs.path.dirname(it.path) orelse it.path;
                        worker.enqueueArgs(.open_dir, dir, null, .{ .urgent = true });
                    }
                },
                pages.ID_DET_BRI_50 => pushTransform(st, worker, .{ .brightness = 0.50 }),
                pages.ID_DET_BRI_75 => pushTransform(st, worker, .{ .brightness = 0.75 }),
                pages.ID_DET_BRI_100 => pushTransform(st, worker, .{ .brightness = 1.00 }),
                pages.ID_DET_BRI_SLIDER => {
                    st.dragging_id = pages.ID_DET_BRI_SLIDER;
                    const t = std.math.clamp((p.x - st.bri_slider_x) / @max(1.0, st.bri_slider_w), 0.0, 1.0);
                    const val = std.math.clamp(@round((0.10 + t * 1.40) * 20.0) / 20.0, core.config.MIN_BRIGHTNESS, core.config.MAX_BRIGHTNESS);
                    pushTransformDebounced(st, worker, .{ .brightness = val }, now_ns);
                },
                pages.ID_DET_ZOOM_DEC => pushTransform(st, worker, .{ .zoom = @max(0.25, st.zoom - 0.05) }),
                pages.ID_DET_ZOOM_INC => pushTransform(st, worker, .{ .zoom = @min(4.0, st.zoom + 0.05) }),
                pages.ID_DET_OX_DEC => pushTransform(st, worker, .{ .offset_x = st.offset_x - 8.0 }),
                pages.ID_DET_OX_INC => pushTransform(st, worker, .{ .offset_x = st.offset_x + 8.0 }),
                pages.ID_DET_OY_DEC => pushTransform(st, worker, .{ .offset_y = st.offset_y - 8.0 }),
                pages.ID_DET_OY_INC => pushTransform(st, worker, .{ .offset_y = st.offset_y + 8.0 }),
                pages.ID_DET_PAPER_NONE => pushTransform(st, worker, .{ .paper_filter = .none }),
                pages.ID_DET_PAPER_XUAN => pushTransform(st, worker, .{ .paper_filter = .xuan }),
                pages.ID_DET_PAPER_COTTON => pushTransform(st, worker, .{ .paper_filter = .cotton }),
                pages.ID_DET_PAPER_GRAIN => pushTransform(st, worker, .{ .paper_filter = .grain }),
                pages.ID_DET_PAPER_INTENSITY => {
                    st.dragging_id = pages.ID_DET_PAPER_INTENSITY;
                    const t = std.math.clamp((p.x - st.paper_slider_x) / @max(1.0, st.paper_slider_w), 0.0, 1.0);
                    pushTransformDebounced(st, worker, .{ .filter_intensity = @round(t * 100.0) / 100.0 }, now_ns);
                },
                pages.ID_DET_RESET => pushTransform(st, worker, .{ .fit = .cover, .zoom = 1.0, .offset_x = 0, .offset_y = 0, .rotation = .r0, .brightness = 1.0, .paper_filter = .none, .filter_intensity = 1.0 }),
                pages.ID_DET_EXPANDER => st.details_expanded = !st.details_expanded,
                pages.ID_DET_PREPARE => {
                    if (st.selectedItem()) |it| {
                        st.prepare_active = true;
                        st.prepare_progress = 0;
                        st.setPreparePath(it.path);
                        worker.enqueueArgs(.prepare_media, it.path, null, .{ .urgent = true });
                    }
                },
                pages.ID_CTX_APPLY, pages.ID_CTX_PIN, pages.ID_CTX_PREPARE, pages.ID_CTX_FAV, pages.ID_CTX_OPEN_DIR, pages.ID_CTX_DELETE => {
                    if (st.ctx_menu_idx) |cidx| if (cidx < st.media.items.len) {
                        const it = &st.media.items[cidx];
                        if (p.id == pages.ID_CTX_APPLY or p.id == pages.ID_CTX_PIN) {
                            if (std.mem.eql(u8, it.compat, "unsupported")) {
                                setToast(st, .media_unsupported);
                            } else {
                                if (st.currentMediaPath()) |cp| st.pushHistory(cp);
                                worker.enqueueArgs(.apply_wallpaper, it.path, st.targetOutput(), .{ .pin = p.id == pages.ID_CTX_PIN, .urgent = true });
                            }
                        } else if (p.id == pages.ID_CTX_PREPARE) {
                            st.prepare_active = true;
                            st.prepare_progress = 0;
                            st.setPreparePath(it.path);
                            worker.enqueueArgs(.prepare_media, it.path, null, .{ .urgent = true });
                        } else if (p.id == pages.ID_CTX_FAV) {
                            st.toggleFavorite(it.id);
                        } else if (p.id == pages.ID_CTX_OPEN_DIR) {
                            worker.enqueueArgs(.open_dir, std.fs.path.dirname(it.path) orelse it.path, null, .{ .urgent = true });
                        } else if (p.id == pages.ID_CTX_DELETE) {
                            worker.enqueueArgs(.delete_media, it.path, null, .{ .urgent = true });
                        }
                    };
                    st.ctx_menu_idx = null;
                },
                pages.ID_PL_NEW => {
                    st.playlist_dirty = false;
                    worker.enqueue(.{ .kind = .create_playlist, .static_arg = st.t("新播放列表", "New Playlist"), .urgent = true });
                },
                pages.ID_PL_NAME_INPUT => st.focused = .pl_name,
                pages.ID_PL_ADD_SEL => {
                    if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) if (st.selectedItem()) |it| {
                        for (st.playlists.items[pi].entries.items) |ex| {
                            if (std.mem.eql(u8, ex, it.path)) {
                                setToast(st, .pl_dup_entry);
                                return;
                            }
                        }
                        const stored = core.pathguard.fmtInto(st.playlists_snap.ensure(st.gpa), "{s}", .{it.path}) catch return;
                        st.playlists.items[pi].entries.append(st.gpa, stored) catch {};
                        st.playlist_dirty = true;
                    };
                },
                pages.ID_PL_CLEAR => {
                    if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
                        st.playlists.items[pi].entries.clearRetainingCapacity();
                        st.playlist_dirty = true;
                    };
                },
                pages.ID_PL_IV_DEC => {
                    if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
                        st.playlists.items[pi].interval_seconds = if (st.playlists.items[pi].interval_seconds > 30) st.playlists.items[pi].interval_seconds - 30 else 1;
                        st.playlist_dirty = true;
                    };
                },
                pages.ID_PL_IV_INC => {
                    if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
                        st.playlists.items[pi].interval_seconds = @min(86400, st.playlists.items[pi].interval_seconds + 30);
                        st.playlist_dirty = true;
                    };
                },
                pages.ID_PL_NO_REP => {
                    if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
                        st.playlists.items[pi].avoid_repeat = !st.playlists.items[pi].avoid_repeat;
                        st.playlist_dirty = true;
                    };
                },
                pages.ID_PL_SAVE => {
                    st.playlist_dirty = false;
                    saveSelectedPlaylist(st, worker, false);
                },
                pages.ID_PL_APPLY => {
                    st.playlist_dirty = false;
                    saveSelectedPlaylist(st, worker, true);
                },
                pages.ID_PL_DELETE => {
                    if (st.selected_playlist_idx) |idx| if (idx < st.playlists.items.len) {
                        st.confirm_delete_playlist = true;
                    };
                },
                pages.ID_PL_CONFIRM_DELETE => {
                    st.confirm_delete_playlist = false;
                    if (st.selected_playlist_idx) |idx| if (idx < st.playlists.items.len) {
                        st.playlist_dirty = false;
                        worker.enqueueArgs(.delete_playlist, st.playlists.items[idx].id, null, .{ .urgent = true });
                        st.selected_playlist_idx = null;
                    };
                },
                pages.ID_SET_SVC_START => enqueueSvc(worker, "start"),
                pages.ID_SET_SVC_RESTART => enqueueSvc(worker, "restart"),
                pages.ID_SET_SVC_STOP => enqueueSvc(worker, "stop"),
                pages.ID_SET_SVC_AUTO => enqueueSvc(worker, if (st.svc_enabled) "disable" else "enable"),
                pages.ID_SET_SVC_INIT => {
                    _ = core.config.Config.ensureUserSetup(st.gpa, env, st.config_path) catch false;
                    enqueueSvc(worker, "setup");
                    setToast(st, .setup_verified);
                },
                pages.ID_SET_SRC_PATH => st.focused = .src_path,
                pages.ID_SET_PICK_FOLDER => worker.enqueue(.{ .kind = .pick_folder, .urgent = true }),
                pages.ID_SET_ADD_SRC => {
                    if (st.src_path_len > 0) {
                        const k = if (st.src_kind_idx == 1) "video" else if (st.src_kind_idx == 2) "all" else "image";
                        worker.enqueueArgs(.add_source, st.src_path_buf[0..st.src_path_len], k, .{ .urgent = true });
                        st.src_path_len = 0;
                    } else setToast(st, .need_src_path);
                },
                pages.ID_SET_IV_DEC => {
                    st.config.slideshow_interval_seconds = if (st.config.slideshow_interval_seconds > 30) st.config.slideshow_interval_seconds - 30 else 1;
                    commitSettingsLive(st, worker);
                },
                pages.ID_SET_IV_INC => {
                    st.config.slideshow_interval_seconds = @min(86400, st.config.slideshow_interval_seconds + 30);
                    commitSettingsLive(st, worker);
                },
                pages.ID_SET_GAMES_INPUT => st.focused = .game_procs,
                pages.ID_SET_IGNORE_INPUT => st.focused = .game_ignore,
                pages.ID_SET_VRAM_ABOVE_DEC => {
                    if (st.config.pause_when_gpu_memory_above >= 5) st.config.pause_when_gpu_memory_above -= 5;
                    if (st.config.pause_when_gpu_memory_above > 0 and st.config.pause_when_gpu_memory_above <= st.config.resume_when_gpu_memory_below) {
                        st.config.resume_when_gpu_memory_below = st.config.pause_when_gpu_memory_above -| 5;
                    }
                    commitSettingsLive(st, worker);
                },
                pages.ID_SET_VRAM_ABOVE_INC => {
                    st.config.pause_when_gpu_memory_above = @min(100, st.config.pause_when_gpu_memory_above + 5);
                    if (st.config.pause_when_gpu_memory_above <= st.config.resume_when_gpu_memory_below) {
                        st.config.resume_when_gpu_memory_below = st.config.pause_when_gpu_memory_above -| 5;
                    }
                    commitSettingsLive(st, worker);
                },
                pages.ID_SET_VRAM_BELOW_DEC => {
                    if (st.config.resume_when_gpu_memory_below >= 5) st.config.resume_when_gpu_memory_below -= 5;
                    commitSettingsLive(st, worker);
                },
                pages.ID_SET_VRAM_BELOW_INC => {
                    const max_b: u32 = if (st.config.pause_when_gpu_memory_above > 0) st.config.pause_when_gpu_memory_above -| 5 else 95;
                    st.config.resume_when_gpu_memory_below = @min(max_b, st.config.resume_when_gpu_memory_below + 5);
                    commitSettingsLive(st, worker);
                },
                pages.ID_SET_PEAK_DEC => {
                    st.config.hdr_peak_nits = @max(100, st.config.hdr_peak_nits -| 100);
                    commitSettingsLive(st, worker);
                },
                pages.ID_SET_PEAK_INC => {
                    st.config.hdr_peak_nits = @min(10000, st.config.hdr_peak_nits + 100);
                    commitSettingsLive(st, worker);
                },
                pages.ID_SET_AUTOSTART => {
                    st.autostart_enabled = !st.autostart_enabled;
                    setAutostart(st.gpa, env, st.autostart_enabled);
                    setToast(st, if (st.autostart_enabled) .autostart_on else .autostart_off);
                },
                pages.ID_SET_FROSTED_GLASS => {
                    st.prefs.frosted_glass = !st.prefs.frosted_glass;
                    st.pal.frosted = st.prefs.frosted_glass;
                    win.setFrostedGlass(st.prefs.frosted_glass);
                    st.prefs.saveAtomic(st.gpa, st.prefs_path) catch {};
                },
                pages.ID_SET_LIQUID_GLASS => {
                    st.prefs.liquid_glass = !st.prefs.liquid_glass;
                    st.prefs.saveAtomic(st.gpa, st.prefs_path) catch {};
                },
                pages.ID_SET_ANIMATIONS => {
                    st.prefs.animations = !st.prefs.animations;
                    st.prefs.saveAtomic(st.gpa, st.prefs_path) catch {};
                    win.dirty = true;
                },
                pages.ID_SET_FULLSCREEN => {
                    st.config.pause_on_fullscreen = !st.config.pause_on_fullscreen;
                    commitSettingsLive(st, worker);
                },
                pages.ID_SET_MAXIMIZED => {
                    st.config.pause_on_maximized = !st.config.pause_on_maximized;
                    commitSettingsLive(st, worker);
                },
                pages.ID_SET_DPMS => {
                    st.config.pause_when_display_off = !st.config.pause_when_display_off;
                    commitSettingsLive(st, worker);
                },
                pages.ID_SET_GAMES => {
                    st.config.detect_games = !st.config.detect_games;
                    commitSettingsLive(st, worker);
                },
                pages.ID_SET_BATTERY => {
                    st.config.pause_on_battery = !st.config.pause_on_battery;
                    commitSettingsLive(st, worker);
                },
                pages.ID_SET_CPU => {
                    st.config.reduce_load_on_cpu_pressure = !st.config.reduce_load_on_cpu_pressure;
                    commitSettingsLive(st, worker);
                },
                pages.ID_SET_ABOUT, pages.ID_ABOUT_DIALOG => st.show_about_modal = true,
                pages.ID_ABOUT_SHORTCUTS => st.show_shortcuts = true,
                pages.ID_MODAL_CLOSE => {
                    st.show_palette = false;
                    st.show_shortcuts = false;
                    st.show_about_modal = false;
                    st.confirm_delete_playlist = false;
                    st.ctx_menu_idx = null;
                },
                pages.ID_NOTICE_CLOSE => {
                    st.offline_notice = false;
                    st.clearErrorNotice();
                },
                pages.ID_NOTICE_ACTION => {
                    if (!st.daemon_online and st.persona == .user) {
                        _ = core.config.Config.ensureUserSetup(st.gpa, env, st.config_path) catch false;
                        enqueueSvc(worker, "enable");
                    } else st.page = .settings;
                },
                else => {},
            }
        },
    }
}

fn isDropdownId(id: u32) bool {
    return switch (id) {
        pages.ID_SET_LOCALE,
        pages.ID_SET_LAYER,
        pages.ID_SET_VAAPI_NODE,
        pages.ID_SET_HW_DECODE,
        pages.ID_SET_PREF_DECODER,
        pages.ID_SET_DMABUF_RGB,
        pages.ID_SET_TONEMAP,
        pages.ID_SET_ENCODER,
        pages.ID_SET_SRC_KIND,
        pages.ID_LIB_SORT,
        pages.ID_LIB_FILTER,
        pages.ID_DET_OUTPUT,
        pages.ID_DET_FIT,
        pages.ID_DET_ROT,
        pages.ID_PL_MODE,
        pages.ID_PL_VID_END,
        pages.ID_PL_OUTPUT,
        => true,
        else => false,
    };
}
fn applyDropdownChoice(
    st: *state_mod.AppState,
    win: *window_mod.Window,
    worker: *ipc_worker.IpcWorker,
    env: *const std.process.Environ.Map,
    idx: usize,
) void {
    switch (st.open_dropdown) {
        pages.ID_SET_LOCALE => if (idx < core.locale.Pref.ALL.len) {
            const pref = core.locale.Pref.ALL[idx];
            st.setLocalePref(pref, env);
            worker.setLang(st.lang);
            win.setTitle(if (st.lang == .zh) "流光" else "Liuguang");
            setToast(st, switch (pref) {
                .system => .locale_system,
                .@"zh-Hans" => .locale_zh,
                .@"en-US" => .locale_en,
            });
        },
        pages.ID_SET_LAYER => {
            const opts = [_][]const u8{ "bottom", "background" };
            if (idx < opts.len) {
                st.config.display_layer = opts[idx];
                commitSettingsLive(st, worker);
            }
        },
        pages.ID_SET_VAAPI_NODE => if (idx < st.vaapiOptionCount()) {
            const v = st.vaapiOptionValue(idx);
            if (st.config.intern(v)) |iv| st.config.video_vaapi = iv else |_| {}
            commitSettingsLive(st, worker);
        },
        pages.ID_SET_HW_DECODE => {
            const opts = [_][]const u8{ "auto", "required", "off" };
            if (idx < opts.len) {
                st.config.hardware_decode = opts[idx];
                commitSettingsLive(st, worker);
            }
        },
        pages.ID_SET_PREF_DECODER => {
            const opts = [_][]const u8{ "auto", "vulkan", "vaapi", "software" };
            if (idx < opts.len) {
                st.config.preferred_decoder = opts[idx];
                commitSettingsLive(st, worker);
            }
        },
        pages.ID_SET_DMABUF_RGB => {
            const opts = [_][]const u8{ "auto", "always", "never" };
            if (idx < opts.len) {
                st.config.video_dmabuf_rgb = opts[idx];
                commitSettingsLive(st, worker);
            }
        },
        pages.ID_SET_TONEMAP => {
            const opts = [_][]const u8{ "auto", "hable", "mobius", "reinhard", "none" };
            if (idx < opts.len) {
                st.config.hdr_tonemap = opts[idx];
                commitSettingsLive(st, worker);
            }
        },
        pages.ID_SET_ENCODER => {
            const opts = [_][]const u8{ "auto", "gpu", "cpu" };
            if (idx < opts.len) {
                st.config.transcode_encoder = opts[idx];
                commitSettingsLive(st, worker);
            }
        },
        pages.ID_SET_SRC_KIND => if (idx < 3) {
            st.src_kind_idx = @intCast(idx);
        },
        pages.ID_LIB_SORT => {
            const opts = [_][]const u8{ "name", "size", "mtime", "resolution", "fps" };
            if (idx < opts.len) {
                st.prefs.sort = opts[idx];
                st.rebuildFiltered();
                st.prefs.saveAtomic(st.gpa, st.prefs_path) catch {};
            }
        },
        pages.ID_LIB_FILTER => {
            const opts = [_][]const u8{ "all", "image", "video", "1080p", "1440p", "2160p", "4320p", "fav" };
            if (idx < opts.len) {
                st.prefs.filter = opts[idx];
                st.rebuildFiltered();
                st.prefs.saveAtomic(st.gpa, st.prefs_path) catch {};
            }
        },
        pages.ID_DET_OUTPUT => if (idx <= st.connectedOutputCount()) {
            st.active_output_idx = idx;
            if (st.targetOutput()) |o| if (st.config.findOutput(o)) |oc| {
                st.fit = oc.fit;
                st.zoom = oc.zoom;
                st.offset_x = oc.offset_x;
                st.offset_y = oc.offset_y;
                st.rotation = oc.rotation;
                st.brightness = oc.brightness;
                st.paper_filter = oc.paper_filter;
                st.filter_intensity = oc.filter_intensity;
            };
        },
        pages.ID_DET_FIT => {
            const modes = [_]core.config.FitMode{ .cover, .contain, .stretch, .center };
            if (idx < modes.len) pushTransform(st, worker, .{ .fit = modes[idx] });
        },
        pages.ID_DET_ROT => {
            const rots = [_]core.config.Rotation{ .r0, .r90, .r180, .r270 };
            if (idx < rots.len) pushTransform(st, worker, .{ .rotation = rots[idx] });
        },
        pages.ID_PL_MODE => if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
            st.playlists.items[pi].order = if (idx == 1) "random" else "sequential";
            st.playlist_dirty = true;
        },
        pages.ID_PL_VID_END => if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
            st.playlists.items[pi].video_end = if (idx == 1) "loop" else "next";
            st.playlist_dirty = true;
        },
        pages.ID_PL_OUTPUT => if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
            const pl = &st.playlists.items[pi];
            if (idx == 0) {
                pl.output = null;
                st.playlist_dirty = true;
            } else if (st.connectedOutputNameAt(idx - 1)) |o| {
                pl.output = core.pathguard.fmtInto(st.playlists_snap.ensure(st.gpa), "{s}", .{o}) catch null;
                st.playlist_dirty = true;
            }
        },
        else => {},
    }
}
fn enqueueSvc(worker: *ipc_worker.IpcWorker, act: []const u8) void {
    worker.enqueue(.{ .kind = .service_cmd, .static_arg = act, .urgent = true });
}
fn setToast(st: *state_mod.AppState, kind: state_mod.ToastKind) void {
    st.toast_kind = kind;
    st.toast_until_ns = loop.monoNs() + 4 * std.time.ns_per_s;
}
fn recordErrorFeedback(st: *state_mod.AppState, msg: []const u8, now_ns: u64) void {
    st.setErrorNotice(msg);
    const same_recent = st.last_err_toast_len == msg.len and
        std.mem.eql(u8, st.last_err_toast_buf[0..st.last_err_toast_len], msg) and
        now_ns -| st.last_err_toast_ns < 5 * std.time.ns_per_s;
    if (!same_recent) {
        st.last_err_toast_len = core.pathguard.copyToBuf(&st.last_err_toast_buf, msg);
        st.last_err_toast_ns = now_ns;
        st.custom_toast_len = core.pathguard.copyToBuf(&st.custom_toast_buf, msg);
        setToast(st, .custom_error);
    }
}
fn focusedBuf(st: *state_mod.AppState) ?struct { buf: []u8, len: *usize } {
    return switch (st.focused) {
        .search => .{ .buf = &st.search_buf, .len = &st.search_len },
        .src_path => .{ .buf = &st.src_path_buf, .len = &st.src_path_len },
        .pl_name => .{ .buf = &st.pl_name_buf, .len = &st.pl_name_len },
        .game_procs => .{ .buf = &st.games_buf, .len = &st.games_len },
        .game_ignore => .{ .buf = &st.ignore_buf, .len = &st.ignore_len },
        .palette => .{ .buf = &st.palette_buf, .len = &st.palette_len },
        .none => null,
    };
}
fn appendFocusedText(st: *state_mod.AppState, txt: []const u8) void {
    const fb = focusedBuf(st) orelse return;
    const room = fb.buf.len - fb.len.*;
    const n = @min(room, txt.len);
    if (n == 0) return;
    fb.len.* += if (std.fmt.bufPrint(fb.buf[fb.len.*..][0..n], "{s}", .{txt[0..n]})) |s| s.len else |_| 0;
    if (st.focused == .search) st.rebuildFiltered() else if (st.focused == .pl_name) {
        st.playlist_dirty = true;
    } else if (st.focused == .palette) {
        st.palette_sel = 0;
    }
}
fn popFocusedText(st: *state_mod.AppState) void {
    const fb = focusedBuf(st) orelse return;
    state_mod.popUtf8(fb.buf, fb.len);
    if (st.focused == .search) st.rebuildFiltered() else if (st.focused == .pl_name) {
        st.playlist_dirty = true;
    } else if (st.focused == .palette) {
        st.palette_sel = 0;
    }
}
fn clearFocusedText(st: *state_mod.AppState) void {
    const fb = focusedBuf(st) orelse return;
    fb.len.* = 0;
    if (st.focused == .search) st.rebuildFiltered() else if (st.focused == .pl_name) {
        st.playlist_dirty = true;
    } else if (st.focused == .palette) {
        st.palette_sel = 0;
    }
}
fn executePaletteAction(st: *state_mod.AppState, win: *window_mod.Window, worker: *ipc_worker.IpcWorker, action: state_mod.PaletteAction) void {
    switch (action) {
        .toggle_pause => worker.enqueue(.{ .kind = if (st.paused) .resume_play else .pause, .urgent = true }),
        .next_wallpaper => worker.enqueue(.{ .kind = .next, .urgent = true }),
        .prev_wallpaper => {
            if (st.history.items.len > 0) {
                worker.enqueue(.{ .kind = .apply_wallpaper, .arg1 = st.history.pop().?, .urgent = true });
            } else setToast(st, .no_history);
        },
        .rescan => {
            st.invalidateThumbs();
            worker.enqueue(.{ .kind = .rescan, .urgent = true });
        },
        .toggle_view => {
            st.prefs.view = if (std.mem.eql(u8, st.prefs.view, "grid")) "list" else "grid";
            st.prefs.saveAtomic(st.gpa, st.prefs_path) catch {};
        },
        .toggle_frosted => {
            st.prefs.frosted_glass = !st.prefs.frosted_glass;
            st.pal.frosted = st.prefs.frosted_glass;
            win.setFrostedGlass(st.prefs.frosted_glass);
            st.prefs.saveAtomic(st.gpa, st.prefs_path) catch {};
        },
        .toggle_liquid_glass => {
            st.prefs.liquid_glass = !st.prefs.liquid_glass;
            st.prefs.saveAtomic(st.gpa, st.prefs_path) catch {};
        },
        .toggle_layer => {
            st.config.display_layer = if (std.ascii.eqlIgnoreCase(st.config.display_layer, "background")) "bottom" else "background";
            commitSettingsLive(st, worker);
        },
        .open_page => |p| st.page = p,
        .show_shortcuts => st.show_shortcuts = true,
        .apply_media => |idx| {
            if (idx < st.media.items.len) {
                const item = &st.media.items[idx];
                st.setSelected(item.id);
                if (std.mem.eql(u8, item.compat, "unsupported")) {
                    setToast(st, .media_unsupported);
                    return;
                }
                if (st.currentMediaPath()) |cp| st.pushHistory(cp);
                worker.enqueueArgs(.apply_wallpaper, item.path, st.targetOutput(), .{ .urgent = true });
            }
        },
    }
}
fn flushSettingsFocus(st: *state_mod.AppState, worker: *ipc_worker.IpcWorker) void {
    if (st.focused == .game_procs or st.focused == .game_ignore) commitSettingsLive(st, worker);
}
fn commitSettingsLive(st: *state_mod.AppState, worker: *ipc_worker.IpcWorker) void {
    splitCsvInto(st.gpa, &st.config, &st.config.game_processes, st.games_buf[0..st.games_len]);
    splitCsvInto(st.gpa, &st.config, &st.config.game_ignore_processes, st.ignore_buf[0..st.ignore_len]);
    enqueueApplySettings(st, worker);
}
fn splitCsvInto(gpa: std.mem.Allocator, conf: *core.config.Config, list: *std.ArrayList([]const u8), raw: []const u8) void {
    list.clearRetainingCapacity();
    var it = std.mem.splitScalar(u8, raw, ',');
    while (it.next()) |tok| {
        const t = std.mem.trim(u8, tok, " \t");
        if (t.len > 0) if (conf.intern(t)) |d| list.append(gpa, d) catch {} else |_| {};
    }
}
fn enqueueApplySettings(st: *const state_mod.AppState, worker: *ipc_worker.IpcWorker) void {
    const co = &st.config;
    var sb: std.Io.Writer.Allocating = .init(st.gpa);
    const w = &sb.writer;
    const ok = blk: {
        w.print(
            "{{\"slideshow_interval_seconds\":{d},\"pause_on_fullscreen\":{},\"pause_on_maximized\":{},\"pause_when_display_off\":{},\"detect_games\":{},\"pause_on_battery\":{},\"reduce_load_on_cpu_pressure\":{},\"pause_when_gpu_memory_above\":{d},\"resume_when_gpu_memory_below\":{d},\"hdr_peak_nits\":{d}",
            .{
                co.slideshow_interval_seconds, co.pause_on_fullscreen,         co.pause_on_maximized,          co.pause_when_display_off,       co.detect_games,
                co.pause_on_battery,           co.reduce_load_on_cpu_pressure, co.pause_when_gpu_memory_above, co.resume_when_gpu_memory_below, co.hdr_peak_nits,
            },
        ) catch break :blk false;
        w.writeAll(",\"hardware_decode\":") catch break :blk false;
        core.config.writeJsonStr(w, co.hardware_decode) catch break :blk false;
        w.writeAll(",\"preferred_decoder\":") catch break :blk false;
        core.config.writeJsonStr(w, co.preferred_decoder) catch break :blk false;
        w.writeAll(",\"video_dmabuf_rgb\":") catch break :blk false;
        core.config.writeJsonStr(w, co.video_dmabuf_rgb) catch break :blk false;
        w.writeAll(",\"video_vaapi\":") catch break :blk false;
        core.config.writeJsonStr(w, co.video_vaapi) catch break :blk false;
        w.writeAll(",\"wayland_layer\":") catch break :blk false;
        core.config.writeJsonStr(w, co.display_layer) catch break :blk false;
        w.writeAll(",\"hdr_tonemap\":") catch break :blk false;
        core.config.writeJsonStr(w, co.hdr_tonemap) catch break :blk false;
        w.writeAll(",\"transcode_encoder\":") catch break :blk false;
        core.config.writeJsonStr(w, co.transcode_encoder) catch break :blk false;
        w.writeAll(",\"game_processes\":[") catch break :blk false;
        for (co.game_processes.items, 0..) |gp, gi| {
            if (gi > 0) w.writeByte(',') catch break :blk false;
            core.config.writeJsonStr(w, gp) catch break :blk false;
        }
        w.writeAll("],\"game_ignore_processes\":[") catch break :blk false;
        for (co.game_ignore_processes.items, 0..) |gp, gi| {
            if (gi > 0) w.writeByte(',') catch break :blk false;
            core.config.writeJsonStr(w, gp) catch break :blk false;
        }
        w.writeAll("]}") catch break :blk false;
        break :blk true;
    };
    if (!ok) {
        sb.deinit();
        return;
    }
    const settings_json = sb.toOwnedSlice() catch {
        sb.deinit();
        return;
    };
    const media_opts = core.pathguard.fmtInto(
        st.gpa,
        "{{\"hdr_tonemap\":\"{s}\",\"hdr_peak_nits\":{d},\"transcode_encoder\":\"{s}\"}}",
        .{ co.hdr_tonemap, co.hdr_peak_nits, co.transcode_encoder },
    ) catch {
        st.gpa.free(settings_json);
        return;
    };
    worker.enqueue(.{ .kind = .apply_settings, .arg1 = settings_json, .arg2 = media_opts, .urgent = true });
}
fn saveSelectedPlaylist(st: *state_mod.AppState, worker: *ipc_worker.IpcWorker, apply_now: bool) void {
    const pi = st.selected_playlist_idx orelse return;
    if (pi >= st.playlists.items.len) return;
    const pl = &st.playlists.items[pi];
    const nm = if (st.pl_name_len > 0) st.pl_name_buf[0..st.pl_name_len] else pl.name;
    var pb: std.Io.Writer.Allocating = .init(st.gpa);
    const w = &pb.writer;
    const ok = blk: {
        w.writeAll("{\"playlist_id\":") catch break :blk false;
        core.config.writeJsonStr(w, pl.id) catch break :blk false;
        w.writeAll(",\"name\":") catch break :blk false;
        core.config.writeJsonStr(w, nm) catch break :blk false;
        w.writeAll(",\"entries\":[") catch break :blk false;
        for (pl.entries.items, 0..) |e, i| {
            if (i > 0) w.writeByte(',') catch break :blk false;
            w.writeAll("{\"media_id\":") catch break :blk false;
            core.config.writeJsonStr(w, e) catch break :blk false;
            w.writeByte('}') catch break :blk false;
        }
        w.writeAll("],\"mode\":") catch break :blk false;
        core.config.writeJsonStr(w, pl.order) catch break :blk false;
        w.print(",\"interval_seconds\":{d},\"on_video_end\":", .{pl.interval_seconds}) catch break :blk false;
        core.config.writeJsonStr(w, pl.video_end) catch break :blk false;
        w.print(",\"no_repeat\":{}", .{pl.avoid_repeat}) catch break :blk false;
        if (pl.output) |o| {
            w.writeAll(",\"output\":") catch break :blk false;
            core.config.writeJsonStr(w, o) catch break :blk false;
        }
        w.writeByte('}') catch break :blk false;
        break :blk true;
    };
    if (!ok) {
        pb.deinit();
        return;
    }
    if (pb.toOwnedSlice()) |pd| {
        if (apply_now) {
            const first: ?[]u8 = if (pl.entries.items.len > 0) (core.pathguard.fmtInto(st.gpa, "{s}", .{pl.entries.items[0]}) catch null) else null;
            worker.enqueue(.{ .kind = .apply_playlist_start, .arg1 = pd, .arg2 = first, .urgent = true });
        } else {
            worker.enqueue(.{ .kind = .save_playlist, .arg1 = pd, .urgent = true });
        }
    } else |_| pb.deinit();
}
fn autostartPathBuf(buf: []u8, env: *const std.process.Environ.Map) ?[:0]const u8 {
    if (env.get("XDG_CONFIG_HOME")) |x| if (x.len > 0) return core.pathguard.fmtZ(buf, "{s}/autostart/liuguang-gui.desktop", .{x}) catch null;
    const h = env.get("HOME") orelse return null;
    return core.pathguard.fmtZ(buf, "{s}/.config/autostart/liuguang-gui.desktop", .{h}) catch null;
}
fn isAutostartEnabled(_: std.mem.Allocator, env: *const std.process.Environ.Map) bool {
    var pbuf: [4096]u8 = undefined;
    const p = autostartPathBuf(&pbuf, env) orelse return false;
    var fbuf: [8192]u8 = undefined;
    const bytes = core.pathguard.readFileBuf(&fbuf, p) catch return false;
    return std.mem.indexOf(u8, bytes, "Hidden=true") == null and std.mem.indexOf(u8, bytes, "X-GNOME-Autostart-enabled=false") == null;
}
fn setAutostart(gpa: std.mem.Allocator, env: *const std.process.Environ.Map, on: bool) void {
    var pbuf: [4096]u8 = undefined;
    const p = autostartPathBuf(&pbuf, env) orelse return;
    if (on) {
        const content = "[Desktop Entry]\nType=Application\nName=Liuguang\nName[zh_CN]=流光\nExec=liuguang-gui\nIcon=liuguang\nX-GNOME-Autostart-enabled=true\n";
        core.pathguard.writeFileAtomic(gpa, p, content) catch {};
    } else _ = linux.unlink(p.ptr);
}

const TransformPatch = struct {
    fit: ?core.config.FitMode = null,
    zoom: ?f64 = null,
    offset_x: ?f64 = null,
    offset_y: ?f64 = null,
    rotation: ?core.config.Rotation = null,
    brightness: ?f64 = null,
    paper_filter: ?core.config.PaperFilter = null,
    filter_intensity: ?f64 = null,
};
fn applyTransformPatch(st: *state_mod.AppState, patch: TransformPatch) void {
    if (patch.fit) |v| st.fit = v;
    if (patch.zoom) |v| st.zoom = v;
    if (patch.offset_x) |v| st.offset_x = v;
    if (patch.offset_y) |v| st.offset_y = v;
    if (patch.rotation) |v| st.rotation = v;
    if (patch.brightness) |v| st.brightness = std.math.clamp(v, core.config.MIN_BRIGHTNESS, core.config.MAX_BRIGHTNESS);
    if (patch.paper_filter) |v| st.paper_filter = v;
    if (patch.filter_intensity) |v| st.filter_intensity = std.math.clamp(v, 0.0, 1.0);
}
fn flushPendingTransform(st: *state_mod.AppState, worker: *ipc_worker.IpcWorker, now_ns: u64) void {
    st.transform_pending = false;
    st.transform_last_send_ns = now_ns;
    var pb: std.Io.Writer.Allocating = .init(st.gpa);
    const w = &pb.writer;
    const ok = blk: {
        w.writeByte('{') catch break :blk false;
        if (st.targetOutput()) |o| {
            w.writeAll("\"output\":") catch break :blk false;
            core.config.writeJsonStr(w, o) catch break :blk false;
            w.writeByte(',') catch break :blk false;
        }
        w.print(
            "\"fit\":\"{s}\",\"zoom\":{d:.2},\"offset_x\":{d:.1},\"offset_y\":{d:.1},\"rotation\":{d},\"brightness\":{d:.2},\"paper_filter\":\"{s}\",\"filter_intensity\":{d:.2}}}",
            .{ st.fit.wire(), st.zoom, st.offset_x, st.offset_y, @backingInt(st.rotation), st.brightness, st.paper_filter.wire(), st.filter_intensity },
        ) catch break :blk false;
        break :blk true;
    };
    if (!ok) {
        pb.deinit();
        return;
    }
    if (pb.toOwnedSlice()) |json| worker.enqueue(.{ .kind = .set_transform, .arg1 = json, .urgent = true }) else |_| pb.deinit();
}
fn pushTransform(st: *state_mod.AppState, worker: *ipc_worker.IpcWorker, patch: TransformPatch) void {
    applyTransformPatch(st, patch);
    flushPendingTransform(st, worker, loop.monoNs());
}
fn pushTransformDebounced(st: *state_mod.AppState, worker: *ipc_worker.IpcWorker, patch: TransformPatch, now_ns: u64) void {
    applyTransformPatch(st, patch);
    if (now_ns -| st.transform_last_send_ns >= 65 * std.time.ns_per_ms) {
        flushPendingTransform(st, worker, now_ns);
    } else {
        st.transform_pending = true;
    }
}
fn enqueueApplyWallpaperWithTransform(st: *const state_mod.AppState, worker: *ipc_worker.IpcWorker, path: []const u8) void {
    var pb: std.Io.Writer.Allocating = .init(st.gpa);
    const w = &pb.writer;
    const ok = blk: {
        w.writeAll("{\"path\":") catch break :blk false;
        core.config.writeJsonStr(w, path) catch break :blk false;
        if (st.targetOutput()) |o| {
            w.writeAll(",\"output\":") catch break :blk false;
            core.config.writeJsonStr(w, o) catch break :blk false;
        }
        w.print(
            ",\"fit\":\"{s}\",\"zoom\":{d:.2},\"offset_x\":{d:.1},\"offset_y\":{d:.1},\"rotation\":{d},\"brightness\":{d:.2},\"paper_filter\":\"{s}\",\"filter_intensity\":{d:.2}}}",
            .{ st.fit.wire(), st.zoom, st.offset_x, st.offset_y, @backingInt(st.rotation), st.brightness, st.paper_filter.wire(), st.filter_intensity },
        ) catch break :blk false;
        break :blk true;
    };
    if (!ok) {
        pb.deinit();
        return;
    }
    const json = pb.toOwnedSlice() catch {
        pb.deinit();
        return;
    };
    const path_copy = core.pathguard.fmtInto(st.gpa, "{s}", .{path}) catch {
        st.gpa.free(json);
        return;
    };
    worker.enqueue(.{ .kind = .apply_wallpaper, .arg1 = json, .arg2 = path_copy, .urgent = true });
}

fn parseResObjArena(arena: std.mem.Allocator, raw: []const u8) ?std.json.ObjectMap {
    const val = std.json.parseFromSliceLeaky(std.json.Value, arena, raw, .{}) catch return null;
    if (val == .object) if (val.object.get("result")) |rv| if (rv == .object) return rv.object;
    return null;
}

fn applyReply(gpa: std.mem.Allocator, st: *state_mod.AppState, win: *window_mod.Window, worker: *ipc_worker.IpcWorker, rep: ipc_worker.WorkerReply, now_ns: u64) void {
    switch (rep) {
        .daemon_offline => {
            st.daemon_online = false;
            st.offline_notice = true;
        },
        .outputs_json => |raw| {
            var arena = std.heap.ArenaAllocator.init(gpa);
            const res = parseResObjArena(arena.allocator(), raw) orelse {
                arena.deinit();
                gpa.free(raw);
                return;
            };
            const arr = res.get("outputs") orelse {
                arena.deinit();
                gpa.free(raw);
                return;
            };
            if (arr != .array) {
                arena.deinit();
                gpa.free(raw);
                return;
            }
            st.outputs_snap.take(gpa, raw, arena);
            st.outputs.clearRetainingCapacity();
            for (arr.array.items) |it| {
                if (it != .object) continue;
                const oo = it.object;
                st.outputs.append(gpa, .{
                    .name = ju.getStr(oo, "name", ""),
                    .connected = if (oo.get("connected") != null) ju.getBool(oo, "connected") else true,
                    .mode = ju.getStr(oo, "mode", "preferred"),
                    .width = @intCast(ju.getU64(oo, "width")),
                    .height = @intCast(ju.getU64(oo, "height")),
                    .state = ju.getStr(oo, "state", "Idle"),
                }) catch {};
            }
        },
        .status_json => |raw| {
            const was_online = st.daemon_online;
            st.daemon_online = true;
            st.offline_notice = false;
            if (!was_online) {
                st.requested_thumbs.clearRetainingCapacity();
                st.thumb_retry_at_ns = 0;
            }
            var arena = std.heap.ArenaAllocator.init(gpa);
            const o = parseResObjArena(arena.allocator(), raw) orelse {
                arena.deinit();
                gpa.free(raw);
                return;
            };
            st.status_snap.take(gpa, raw, arena);
            if (o.get("paused")) |v| if (v == .bool) {
                st.paused = v.bool;
            };
            if (o.get("decoder")) |v| if (v == .string) {
                st.decoder_str = v.string;
            };
            st.channels.clearRetainingCapacity();
            if (o.get("channels")) |arr| if (arr == .array) {
                for (arr.array.items) |it| {
                    if (it != .object) continue;
                    const co = it.object;
                    var ch: state_mod.ChannelInfo = .{
                        .output = ju.getStr(co, "output", "DP-1"),
                        .state = ju.getStr(co, "state", "Idle"),
                        .media = ju.getOptStr(co, "media"),
                        .mode = ju.getStr(co, "mode", "preferred"),
                        .decoder = ju.getStr(co, "decoder", "vaapi"),
                        .paused = ju.getBool(co, "paused"),
                        .pinned = ju.getBool(co, "pinned"),
                        .pause_reason = ju.getOptStr(co, "pause_reason"),
                    };
                    if (co.get("video")) |vv| if (vv == .object) {
                        ch.present_ok = ju.getU64(vv.object, "present_ok");
                        ch.present_total = ju.getU64(vv.object, "presented");
                        ch.fps = ju.videoFps(vv.object);
                        st.fps = ch.fps;
                    };
                    st.channels.append(gpa, ch) catch {};
                }
            };
            if (st.currentMediaPath()) |cp| {
                st.syncDynamicTheme();
                var kb: [512]u8 = undefined;
                if (std.fmt.bufPrint(&kb, "{s}@0", .{cp})) |tk| {
                    if (st.markThumbRequested(tk, now_ns)) {
                        worker.enqueueArgs(.thumb, cp, null, .{ .max_w = 480, .max_h = 270, .at_ms = 0, .urgent = true });
                    }
                } else |_| {}
            }
        },
        .media_json => |raw| {
            var arena = std.heap.ArenaAllocator.init(gpa);
            const res = parseResObjArena(arena.allocator(), raw) orelse {
                arena.deinit();
                gpa.free(raw);
                return;
            };
            const arr = res.get("items") orelse {
                arena.deinit();
                gpa.free(raw);
                return;
            };
            if (arr != .array) {
                arena.deinit();
                gpa.free(raw);
                return;
            }
            st.media_snap.take(gpa, raw, arena);
            st.media.clearRetainingCapacity();
            for (arr.array.items) |it| {
                if (it != .object) continue;
                const mo = it.object;
                var item: state_mod.MediaItem = .{
                    .id = ju.getStr(mo, "id", ""),
                    .name = ju.getStr(mo, "name", ""),
                    .path = ju.getStr(mo, "path", ""),
                    .kind = ju.getStr(mo, "kind", "image"),
                    .size_bytes = ju.getU64(mo, "size_bytes"),
                    .modified_unix = @intCast(ju.getU64(mo, "modified_unix")),
                };
                if (mo.get("details")) |dv| if (dv == .object) {
                    item.width = @intCast(ju.getU64(dv.object, "width"));
                    item.height = @intCast(ju.getU64(dv.object, "height"));
                    item.fps_millihz = @intCast(ju.getU64(dv.object, "fps_millihz"));
                    item.duration_ms = ju.getU64(dv.object, "duration_ms");
                    if (ju.getOptStr(dv.object, "codec")) |v| item.codec = v;
                    if (ju.getOptStr(dv.object, "pix_fmt")) |v| item.pix_fmt = v;
                };
                if (ju.getOptStr(mo, "compat")) |v| item.compat = v;
                st.media.append(gpa, item) catch {};
            }
            st.rebuildFiltered();
            if (!st.demo_done and (st.demo_prepare_arg != null or st.demo_apply_arg != null)) {
                st.demo_done = true;
                const target = st.demo_prepare_arg orelse st.demo_apply_arg.?;
                for (st.media.items) |*m| {
                    if (std.mem.eql(u8, m.name, target) or std.mem.eql(u8, m.path, target) or std.mem.endsWith(u8, m.path, target)) {
                        st.setSelected(m.id);
                        if (st.demo_prepare_arg != null) {
                            st.prepare_active = true;
                            worker.enqueueArgs(.prepare_media, m.path, null, .{ .urgent = true });
                        } else worker.enqueueArgs(.apply_wallpaper, m.path, null, .{ .urgent = true });
                        break;
                    }
                }
            }
        },
        .sources_json => |raw| {
            var arena = std.heap.ArenaAllocator.init(gpa);
            const res = parseResObjArena(arena.allocator(), raw) orelse {
                arena.deinit();
                gpa.free(raw);
                return;
            };
            const arr = res.get("sources") orelse {
                arena.deinit();
                gpa.free(raw);
                return;
            };
            if (arr != .array) {
                arena.deinit();
                gpa.free(raw);
                return;
            }
            st.sources_snap.take(gpa, raw, arena);
            st.sources.clearRetainingCapacity();
            for (arr.array.items) |it| {
                if (it != .object) continue;
                const so = it.object;
                const sid = ju.getStr(so, "id", "");
                st.sources.append(gpa, .{ .id = sid, .path = ju.getStr(so, "path", sid), .kind = ju.getStr(so, "kind", "image") }) catch {};
            }
        },
        .playlists_json => |raw| {
            if (st.playlist_dirty) {
                gpa.free(raw);
                return;
            }
            var arena = std.heap.ArenaAllocator.init(gpa);
            const res = parseResObjArena(arena.allocator(), raw) orelse {
                arena.deinit();
                gpa.free(raw);
                return;
            };
            const arr = res.get("playlists") orelse {
                arena.deinit();
                gpa.free(raw);
                return;
            };
            if (arr != .array) {
                arena.deinit();
                gpa.free(raw);
                return;
            }
            st.playlists_snap.take(gpa, raw, arena);
            for (st.playlists.items) |*p| p.deinit(gpa);
            st.playlists.clearRetainingCapacity();
            for (arr.array.items) |it| {
                if (it != .object) continue;
                const po = it.object;
                var pl: state_mod.PlaylistItem = .{
                    .id = ju.getStr(po, "id", ""),
                    .name = ju.getStr(po, "name", ""),
                    .order = ju.getStr(po, "mode", ju.getStr(po, "order", "sequential")),
                    .interval_seconds = @max(1, ju.getU64(po, "interval_seconds")),
                    .video_end = ju.getStr(po, "on_video_end", ju.getStr(po, "video_end", "next")),
                    .avoid_repeat = if (po.get("no_repeat") != null) ju.getBool(po, "no_repeat") else ju.getBool(po, "avoid_repeat"),
                    .output = ju.getOptStr(po, "output"),
                };
                if (po.get("entries")) |ev| if (ev == .array) {
                    for (ev.array.items) |e| {
                        if (e == .string) pl.entries.append(gpa, e.string) catch {} else if (e == .object) {
                            const ms = ju.getStr(e.object, "media_id", ju.getStr(e.object, "path", ""));
                            if (ms.len > 0) pl.entries.append(gpa, ms) catch {};
                        }
                    }
                };
                st.playlists.append(gpa, pl) catch pl.deinit(gpa);
            }
            if (st.selected_playlist_idx == null and st.playlists.items.len > 0) {
                st.selected_playlist_idx = 0;
                st.syncPlaylistNameBuf();
            }
        },
        .metrics_json => |raw| {
            defer gpa.free(raw);
            var arena = std.heap.ArenaAllocator.init(gpa);
            defer arena.deinit();
            const mo = parseResObjArena(arena.allocator(), raw) orelse return;
            const f = ju.getF64(mo, "fps");
            if (f > 0.5) st.fps = f;
            st.cpu_pct = ju.getF64(mo, "cpu_percent");
            st.rss_bytes = ju.metricsMemBytes(mo);
            st.thumb_disk_bytes = ju.metricsCacheBytes(mo, "thumb_disk_bytes", "thumb_cache_bytes");
            st.transcode_disk_bytes = ju.metricsCacheBytes(mo, "transcode_disk_bytes", "transcode_cache_bytes");
        },
        .settings_json => |raw| {
            defer gpa.free(raw);
            var arena = std.heap.ArenaAllocator.init(gpa);
            defer arena.deinit();
            const so = parseResObjArena(arena.allocator(), raw) orelse return;
            state_mod.applySettingsObj(gpa, &st.config, so);
            st.syncTextBuffersFromConfig();
        },
        .service_state => |ss| {
            st.svc_enabled = ss.enabled;
            if (ss.active and !st.daemon_online) worker.enqueue(.{ .kind = .refresh_all, .urgent = true });
        },
        .picked_dir => |dir| {
            defer gpa.free(dir);
            const n = @min(st.src_path_buf.len, dir.len);
            st.src_path_len = if (std.fmt.bufPrint(&st.src_path_buf, "{s}", .{dir[0..n]})) |s| s.len else |_| 0;
        },
        .prepare_state => |ps| {
            st.prepare_progress = ps.progress;
            if (ps.state == .ready) {
                st.prepare_active = false;
                setToast(st, .prepare_ready);
                if (st.pending_apply_len > 0) {
                    var pbuf: [4096]u8 = undefined;
                    const pn = core.pathguard.copyToBuf(&pbuf, st.pendingApplyPath());
                    st.pending_apply_len = 0;
                    if (pn > 0) worker.enqueueArgs(.apply_wallpaper, pbuf[0..pn], st.targetOutput(), .{ .urgent = true });
                }
            } else if (ps.state == .failed) {
                st.prepare_active = false;
                st.pending_apply_len = 0;
                setToast(st, .prepare_failed);
            }
        },
        .needs_preparation => |mp| {
            defer gpa.free(mp);
            st.prepare_active = true;
            st.prepare_progress = 0;
            st.setPreparePath(mp);
            st.setPendingApplyPath(mp);
            setToast(st, .media_preparing);
            worker.enqueueArgs(.prepare_media, mp, null, .{ .urgent = false });
        },
        .rpc_error => |msg| {
            defer gpa.free(msg);
            recordErrorFeedback(st, msg, now_ns);
        },
        .thumb => |t| {
            defer worker.freeReply(rep);
            st.markThumbDone(t.key);
            const at = win.atlas orelse blk: {
                const op = zui.Atlas.open(gpa, win.display) catch null;
                win.atlas = op;
                break :blk op;
            };
            if (at) |atlas| atlas.picture(t.key, .{ .format = .rgba8, .width = t.width, .height = t.height, .bytes = t.rgba, .mips = false }) catch {};
            st.cacheThumbAccent(t.mediaId(), t.accent);
        },
        .thumb_failed => |key| {
            defer gpa.free(key);
            st.markThumbBackoff(key, now_ns, 1200 * std.time.ns_per_ms);
        },
        .toast => |kind| setToast(st, kind),
    }
}

test {
    _ = grid_mod;
    _ = virtual;
    _ = state_mod;
    _ = @import("theme.zig");
}
