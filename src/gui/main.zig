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
const help_text_zh =
    \\liuguang-gui 0.4.0 — 流光控制面板 (ZUI / Vulkan 1.3)
    \\
    \\用法:
    \\  liuguang-gui [--persona auto|user|system] [--lang system|zh-Hans|en-US]
    \\               [--socket PATH] [--config PATH]
    \\               [--open-page library|playlists|displays|settings|about]
    \\               [--show-shortcuts] [--frosted-glass|--no-frosted-glass]
    \\               [--scroll-y PX] [--dump-layout PATH] [--demo-prepare ITEM]
    \\               [--demo-apply ITEM] [--self-test]
    \\
;
const help_text_en =
    \\liuguang-gui 0.4.0 — Liuguang Control Panel (ZUI / Vulkan 1.3)
    \\
    \\Usage:
    \\  liuguang-gui [--persona auto|user|system] [--lang system|zh-Hans|en-US]
    \\               [--socket PATH] [--config PATH]
    \\               [--open-page library|playlists|displays|settings|about]
    \\               [--show-shortcuts] [--frosted-glass|--no-frosted-glass]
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
    var icon_uploaded = false;
    var layout_dumped = false;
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
                    uploadAppIcon(gpa, at, init.environ_map);
                    icon_uploaded = true;
                }
                const scene = cv.scene(0);
                var ui_dumped: ?ui_mod.Ui = null;
                if (win.dirty) {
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
                    };
                    ui.begin();
                    pages.buildAll(&ui, &st, worker, frame_ns);
                    ui.end();
                    if (st.focused != .none) if (st.ime_rect) |ir| {
                        win.setImeCursorRect(@intFromFloat(@max(0.0, ir.x)), @intFromFloat(@max(0.0, ir.y)), @intFromFloat(@max(1.0, ir.w)), @intFromFloat(@max(1.0, ir.h)));
                    };
                    applyAllScrollMotions(&st, scene, frame_ns);
                    ui_dumped = ui;
                }
                syncWindowScrollDrifts(&st, win, frame_ns);
                const was_more = win.more;
                const drawn = win.presentFrame(frame_ns, st.pal.windowBg());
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
                if (!drawn) {
                    loop.timerArmOnceMs(retry_tfd, 4);
                } else if (st.hover_card_idx != null and st.hover_preview_at_ms == 0) {
                    loop.timerArmOnceMs(retry_tfd, 320);
                } else if (st.toast_kind != null and frame_ns < st.toast_until_ns) {
                    loop.timerArmOnceMs(retry_tfd, 1000);
                } else {
                    loop.timerDisarm(retry_tfd);
                }
            }
        }
        win.flush();
        const ready = lp.wait(&evs, -1);
        for (ready) |ev| {
            switch (ev.data.u64) {
                TAG_WAYLAND => {
                    if (!win.dispatch()) win.open = false;
                },
                TAG_IPC => {},
                TAG_RETRY => {
                    _ = loop.timerDrain(retry_tfd);
                    if (st.hover_card_idx) |hidx| {
                        if (hidx < st.media.items.len and st.media.items[hidx].isVideo() and loop.monoNs() -| st.hover_since_ns >= 300 * std.time.ns_per_ms) {
                            st.hover_preview_at_ms = if (st.hover_preview_at_ms == 1000) 2000 else 1000;
                            win.dirty = true;
                        }
                    } else if (st.toast_kind != null and loop.monoNs() >= st.toast_until_ns) {
                        st.toast_kind = null;
                        win.dirty = true;
                    } else if (!win.dirty and !win.gpu_dirty and win.more) {
                        win.gpu_dirty = true;
                    }
                },
                TAG_LIVE => {
                    _ = loop.timerDrain(live_tfd);
                    worker.enqueue(.{ .kind = .poll_live, .urgent = false });
                    if (st.prepare_active) {
                        if (st.selectedItem()) |it| worker.enqueueArgs(.prepare_media, it.path, null, .{ .urgent = false });
                    }
                    loop.timerArmOnceMs(live_tfd, if (st.prepare_active) 500 else 2000);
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

fn uploadAppIcon(gpa: std.mem.Allocator, at: *zui.Atlas, env: *const std.process.Environ.Map) void {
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
        const img = icons.decodePngPremul(gpa, bytes) catch continue;
        defer gpa.free(img.rgba);
        at.picture("app:liuguang-icon", .{
            .format = .rgba8,
            .width = img.width,
            .height = img.height,
            .bytes = img.rgba,
            .mips = false,
        }) catch {};
        return;
    }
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
                    st.hover_preview_at_ms = 0;
                }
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
                pushTransform(st, worker, .{ .brightness = @round((0.10 + t * 0.90) * 20.0) / 20.0 });
                win.dirty = true;
            }
        },
        .release => {
            if (st.dragging_id == pages.ID_LIB_ZOOM) st.prefs.saveAtomic(st.gpa, st.prefs_path) catch {};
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
            if (k.ctrl and (k.sym == 'f' or k.sym == 'F')) {
                st.page = .library;
                st.focused = .search;
                st.search_focused = true;
                return;
            }
            if (k.sym == 0xff1b) {
                if (st.show_shortcuts) st.show_shortcuts = false else if (st.show_about_modal) st.show_about_modal = false else if (st.open_dropdown != 0) st.open_dropdown = 0 else if (st.ctx_menu_idx != null) st.ctx_menu_idx = null else if (st.show_telemetry) st.show_telemetry = false else if (st.search_len > 0) {
                    st.search_len = 0;
                    st.rebuildFiltered();
                }
                st.clearFocus();
                return;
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
                p.id != pages.ID_SET_VAAPI_INPUT and p.id != pages.ID_SET_GAMES_INPUT and p.id != pages.ID_SET_IGNORE_INPUT)
            {
                st.clearFocus();
            }
            if (p.id != pages.ID_HDR_FPS) st.show_telemetry = false;
            if (p.id >= pages.ID_PL_ENT_DEL_BASE) {
                if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
                    const ei = p.id - pages.ID_PL_ENT_DEL_BASE;
                    if (ei < st.playlists.items[pi].entries.items.len) _ = st.playlists.items[pi].entries.orderedRemove(ei);
                };
                return;
            }
            if (p.id >= pages.ID_PL_ENT_DN_BASE) {
                if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
                    const ei = p.id - pages.ID_PL_ENT_DN_BASE;
                    const es = st.playlists.items[pi].entries.items;
                    if (ei + 1 < es.len) std.mem.swap([]const u8, &es[ei], &es[ei + 1]);
                };
                return;
            }
            if (p.id >= pages.ID_PL_ENT_UP_BASE) {
                if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
                    const ei = p.id - pages.ID_PL_ENT_UP_BASE;
                    const es = st.playlists.items[pi].entries.items;
                    if (ei > 0 and ei < es.len) std.mem.swap([]const u8, &es[ei], &es[ei - 1]);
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
                    if (st.currentMediaPath()) |cp| st.pushHistory(cp);
                    st.setSelected(item.id);
                    worker.enqueueArgs(.apply_wallpaper, item.path, st.targetOutput(), .{ .urgent = true });
                }
                return;
            }
            if (p.id >= pages.ID_PL_ROW_BASE and p.id < pages.ID_DISP_APPLY_BASE) {
                const idx = p.id - pages.ID_PL_ROW_BASE;
                if (idx < st.playlists.items.len) {
                    st.selected_playlist_idx = idx;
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
                st.invalidateThumbs();
                worker.enqueue(.{ .kind = .rescan, .urgent = true });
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
                pages.ID_HDR_REFRESH, pages.ID_DISP_REFRESH, pages.ID_SET_RESCAN => {
                    st.invalidateThumbs();
                    worker.enqueue(.{ .kind = .rescan, .urgent = true });
                    worker.enqueue(.{ .kind = .refresh_all, .urgent = true });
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
                        worker.enqueueArgs(.apply_wallpaper, it.path, st.targetOutput(), .{ .urgent = true });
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
                    pushTransform(st, worker, .{ .brightness = @round((0.10 + t * 0.90) * 20.0) / 20.0 });
                },
                pages.ID_DET_ZOOM_DEC => pushTransform(st, worker, .{ .zoom = @max(0.25, st.zoom - 0.05) }),
                pages.ID_DET_ZOOM_INC => pushTransform(st, worker, .{ .zoom = @min(4.0, st.zoom + 0.05) }),
                pages.ID_DET_OX_DEC => pushTransform(st, worker, .{ .offset_x = st.offset_x - 8.0 }),
                pages.ID_DET_OX_INC => pushTransform(st, worker, .{ .offset_x = st.offset_x + 8.0 }),
                pages.ID_DET_OY_DEC => pushTransform(st, worker, .{ .offset_y = st.offset_y - 8.0 }),
                pages.ID_DET_OY_INC => pushTransform(st, worker, .{ .offset_y = st.offset_y + 8.0 }),
                pages.ID_DET_RESET => pushTransform(st, worker, .{ .fit = .cover, .zoom = 1.0, .offset_x = 0, .offset_y = 0, .rotation = .r0, .brightness = 1.0 }),
                pages.ID_DET_EXPANDER => st.details_expanded = !st.details_expanded,
                pages.ID_DET_PREPARE => {
                    if (st.selectedItem()) |it| {
                        st.prepare_active = true;
                        worker.enqueueArgs(.prepare_media, it.path, null, .{ .urgent = true });
                    }
                },
                pages.ID_CTX_APPLY, pages.ID_CTX_PIN, pages.ID_CTX_PREPARE, pages.ID_CTX_FAV, pages.ID_CTX_OPEN_DIR, pages.ID_CTX_DELETE => {
                    if (st.ctx_menu_idx) |cidx| if (cidx < st.media.items.len) {
                        const it = &st.media.items[cidx];
                        if (p.id == pages.ID_CTX_APPLY or p.id == pages.ID_CTX_PIN) {
                            worker.enqueueArgs(.apply_wallpaper, it.path, null, .{ .pin = p.id == pages.ID_CTX_PIN, .urgent = true });
                        } else if (p.id == pages.ID_CTX_PREPARE) {
                            st.prepare_active = true;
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
                    worker.enqueue(.{ .kind = .create_playlist, .static_arg = st.t("新播放列表", "New Playlist"), .urgent = true });
                },
                pages.ID_PL_NAME_INPUT => st.focused = .pl_name,
                pages.ID_PL_ADD_SEL => {
                    if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) if (st.selectedItem()) |it| {
                        const stored = core.pathguard.fmtInto(st.playlists_snap.ensure(st.gpa), "{s}", .{it.path}) catch return;
                        st.playlists.items[pi].entries.append(st.gpa, stored) catch {};
                    };
                },
                pages.ID_PL_CLEAR => {
                    if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
                        st.playlists.items[pi].entries.clearRetainingCapacity();
                    };
                },
                pages.ID_PL_IV_DEC => {
                    if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
                        st.playlists.items[pi].interval_seconds = if (st.playlists.items[pi].interval_seconds > 30) st.playlists.items[pi].interval_seconds - 30 else 1;
                    };
                },
                pages.ID_PL_IV_INC => {
                    if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
                        st.playlists.items[pi].interval_seconds = @min(86400, st.playlists.items[pi].interval_seconds + 30);
                    };
                },
                pages.ID_PL_NO_REP => {
                    if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
                        st.playlists.items[pi].avoid_repeat = !st.playlists.items[pi].avoid_repeat;
                    };
                },
                pages.ID_PL_SAVE, pages.ID_PL_APPLY => saveSelectedPlaylist(st, worker),
                pages.ID_PL_DELETE => {
                    if (st.selected_playlist_idx) |idx| if (idx < st.playlists.items.len) {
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
                    st.settings_dirty = true;
                },
                pages.ID_SET_IV_INC => {
                    st.config.slideshow_interval_seconds = @min(86400, st.config.slideshow_interval_seconds + 30);
                    st.settings_dirty = true;
                },
                pages.ID_SET_GAMES_INPUT => st.focused = .game_procs,
                pages.ID_SET_IGNORE_INPUT => st.focused = .game_ignore,
                pages.ID_SET_VAAPI_INPUT => st.focused = .vaapi_node,
                pages.ID_SET_VRAM_ABOVE_DEC => {
                    if (st.config.pause_when_gpu_memory_above >= 5) st.config.pause_when_gpu_memory_above -= 5;
                    st.settings_dirty = true;
                },
                pages.ID_SET_VRAM_ABOVE_INC => {
                    st.config.pause_when_gpu_memory_above = @min(100, st.config.pause_when_gpu_memory_above + 5);
                    st.settings_dirty = true;
                },
                pages.ID_SET_VRAM_BELOW_DEC => {
                    if (st.config.resume_when_gpu_memory_below >= 5) st.config.resume_when_gpu_memory_below -= 5;
                    st.settings_dirty = true;
                },
                pages.ID_SET_VRAM_BELOW_INC => {
                    st.config.resume_when_gpu_memory_below = @min(95, st.config.resume_when_gpu_memory_below + 5);
                    st.settings_dirty = true;
                },
                pages.ID_SET_PEAK_DEC => {
                    st.config.hdr_peak_nits = @max(100, st.config.hdr_peak_nits -| 100);
                    st.settings_dirty = true;
                },
                pages.ID_SET_PEAK_INC => {
                    st.config.hdr_peak_nits = @min(10000, st.config.hdr_peak_nits + 100);
                    st.settings_dirty = true;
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
                pages.ID_SET_FULLSCREEN => {
                    st.config.pause_on_fullscreen = !st.config.pause_on_fullscreen;
                    st.settings_dirty = true;
                },
                pages.ID_SET_DPMS => {
                    st.config.pause_when_display_off = !st.config.pause_when_display_off;
                    st.settings_dirty = true;
                },
                pages.ID_SET_GAMES => {
                    st.config.detect_games = !st.config.detect_games;
                    st.settings_dirty = true;
                },
                pages.ID_SET_BATTERY => {
                    st.config.pause_on_battery = !st.config.pause_on_battery;
                    st.settings_dirty = true;
                },
                pages.ID_SET_CPU => {
                    st.config.reduce_load_on_cpu_pressure = !st.config.reduce_load_on_cpu_pressure;
                    st.settings_dirty = true;
                },
                pages.ID_SET_APPLY => {
                    applyTextBuffersToConfig(st);
                    st.settings_dirty = false;
                    enqueueApplySettings(st, worker);
                },
                pages.ID_SET_RELOAD => {
                    if (core.config.Config.loadFile(st.gpa, st.config_path)) |nc| {
                        st.config.deinit(st.gpa);
                        st.config = nc;
                        st.syncTextBuffersFromConfig();
                        st.settings_dirty = false;
                    } else |_| {}
                    worker.enqueue(.{ .kind = .reload, .urgent = true });
                },
                pages.ID_SET_ABOUT, pages.ID_ABOUT_DIALOG => st.show_about_modal = true,
                pages.ID_ABOUT_SHORTCUTS => st.show_shortcuts = true,
                pages.ID_MODAL_CLOSE => {
                    st.show_shortcuts = false;
                    st.show_about_modal = false;
                    st.ctx_menu_idx = null;
                },
                pages.ID_NOTICE_CLOSE => {
                    st.offline_notice = false;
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
        pages.ID_SET_DMABUF_RGB => {
            const opts = [_][]const u8{ "auto", "always", "never" };
            if (idx < opts.len) {
                st.config.video_dmabuf_rgb = opts[idx];
                st.settings_dirty = true;
            }
        },
        pages.ID_SET_TONEMAP => {
            const opts = [_][]const u8{ "auto", "hable", "mobius", "reinhard", "none" };
            if (idx < opts.len) {
                st.config.hdr_tonemap = opts[idx];
                st.settings_dirty = true;
            }
        },
        pages.ID_SET_ENCODER => {
            const opts = [_][]const u8{ "auto", "gpu", "cpu" };
            if (idx < opts.len) {
                st.config.transcode_encoder = opts[idx];
                st.settings_dirty = true;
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
        pages.ID_DET_OUTPUT => if (idx <= st.channels.items.len) {
            st.active_output_idx = idx;
            if (st.targetOutput()) |o| if (st.config.findOutput(o)) |oc| {
                st.fit = oc.fit;
                st.zoom = oc.zoom;
                st.offset_x = oc.offset_x;
                st.offset_y = oc.offset_y;
                st.rotation = oc.rotation;
                st.brightness = oc.brightness;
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
        },
        pages.ID_PL_VID_END => if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
            st.playlists.items[pi].video_end = if (idx == 1) "loop" else "next";
        },
        pages.ID_PL_OUTPUT => if (st.selected_playlist_idx) |pi| if (pi < st.playlists.items.len) {
            const pl = &st.playlists.items[pi];
            if (idx == 0) {
                pl.output = null;
            } else if (idx - 1 < st.channels.items.len) {
                const o = st.channels.items[idx - 1].output;
                pl.output = core.pathguard.fmtInto(st.playlists_snap.ensure(st.gpa), "{s}", .{o}) catch null;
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
fn focusedBuf(st: *state_mod.AppState) ?struct { buf: []u8, len: *usize } {
    return switch (st.focused) {
        .search => .{ .buf = &st.search_buf, .len = &st.search_len },
        .src_path => .{ .buf = &st.src_path_buf, .len = &st.src_path_len },
        .pl_name => .{ .buf = &st.pl_name_buf, .len = &st.pl_name_len },
        .vaapi_node => .{ .buf = &st.vaapi_buf, .len = &st.vaapi_len },
        .game_procs => .{ .buf = &st.games_buf, .len = &st.games_len },
        .game_ignore => .{ .buf = &st.ignore_buf, .len = &st.ignore_len },
        .none => null,
    };
}
fn appendFocusedText(st: *state_mod.AppState, txt: []const u8) void {
    const fb = focusedBuf(st) orelse return;
    const room = fb.buf.len - fb.len.*;
    const n = @min(room, txt.len);
    if (n == 0) return;
    fb.len.* += if (std.fmt.bufPrint(fb.buf[fb.len.*..][0..n], "{s}", .{txt[0..n]})) |s| s.len else |_| 0;
    if (st.focused == .search) st.rebuildFiltered() else if (st.focused != .src_path and st.focused != .pl_name) {
        st.settings_dirty = true;
    }
}
fn popFocusedText(st: *state_mod.AppState) void {
    const fb = focusedBuf(st) orelse return;
    state_mod.popUtf8(fb.buf, fb.len);
    if (st.focused == .search) st.rebuildFiltered() else if (st.focused != .src_path and st.focused != .pl_name) {
        st.settings_dirty = true;
    }
}
fn clearFocusedText(st: *state_mod.AppState) void {
    const fb = focusedBuf(st) orelse return;
    fb.len.* = 0;
    if (st.focused == .search) st.rebuildFiltered();
}
fn applyTextBuffersToConfig(st: *state_mod.AppState) void {
    if (st.vaapi_len > 0) {
        if (st.config.intern(st.vaapi_buf[0..st.vaapi_len])) |v| {
            st.config.video_vaapi = v;
        } else |_| {}
    }
    splitCsvInto(st.gpa, &st.config, &st.config.game_processes, st.games_buf[0..st.games_len]);
    splitCsvInto(st.gpa, &st.config, &st.config.game_ignore_processes, st.ignore_buf[0..st.ignore_len]);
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
            "{{\"slideshow_interval_seconds\":{d},\"pause_on_fullscreen\":{},\"pause_when_display_off\":{},\"detect_games\":{},\"pause_on_battery\":{},\"reduce_load_on_cpu_pressure\":{},\"pause_when_gpu_memory_above\":{d},\"resume_when_gpu_memory_below\":{d},\"hdr_peak_nits\":{d}",
            .{
                co.slideshow_interval_seconds,  co.pause_on_fullscreen,         co.pause_when_display_off,       co.detect_games,  co.pause_on_battery,
                co.reduce_load_on_cpu_pressure, co.pause_when_gpu_memory_above, co.resume_when_gpu_memory_below, co.hdr_peak_nits,
            },
        ) catch break :blk false;
        w.writeAll(",\"video_dmabuf_rgb\":") catch break :blk false;
        core.config.writeJsonStr(w, co.video_dmabuf_rgb) catch break :blk false;
        w.writeAll(",\"video_vaapi\":") catch break :blk false;
        core.config.writeJsonStr(w, co.video_vaapi) catch break :blk false;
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
fn saveSelectedPlaylist(st: *state_mod.AppState, worker: *ipc_worker.IpcWorker) void {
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
    if (pb.toOwnedSlice()) |pd| worker.enqueue(.{ .kind = .save_playlist, .arg1 = pd, .urgent = true }) else |_| pb.deinit();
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
};
fn pushTransform(st: *state_mod.AppState, worker: *ipc_worker.IpcWorker, patch: TransformPatch) void {
    if (patch.fit) |v| st.fit = v;
    if (patch.zoom) |v| st.zoom = v;
    if (patch.offset_x) |v| st.offset_x = v;
    if (patch.offset_y) |v| st.offset_y = v;
    if (patch.rotation) |v| st.rotation = v;
    if (patch.brightness) |v| st.brightness = v;
    const json = core.pathguard.fmtInto(
        st.gpa,
        "{{\"fit\":\"{s}\",\"zoom\":{d:.2},\"offset_x\":{d:.1},\"offset_y\":{d:.1},\"rotation\":\"{s}\",\"brightness\":{d:.2}}}",
        .{ st.fit.wire(), st.zoom, st.offset_x, st.offset_y, st.rotation.wire(), st.brightness },
    ) catch return;
    worker.enqueue(.{ .kind = .set_transform, .arg1 = json, .urgent = true });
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
        .status_json => |raw| {
            st.daemon_online = true;
            st.offline_notice = false;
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
            if (st.settings_dirty) return;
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
            } else if (ps.state == .failed) {
                st.prepare_active = false;
                setToast(st, .prepare_failed);
            }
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
        .toast => |kind| setToast(st, kind),
    }
}

test {
    _ = grid_mod;
    _ = virtual;
    _ = @import("theme.zig");
}
