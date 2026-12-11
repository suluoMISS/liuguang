// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const core = @import("core");
const c = @import("c");
const Persona = core.persona.Persona;
const cfg = core.config;
const proto = core.protocol;
const ipc = core.ipc;
const loop = core.loop;
const pg = core.pathguard;
const ju = core.json_util;
const vaapi = @import("vaapi.zig");
const vk_video = @import("vk_video.zig");
const media = @import("media.zig");
const wayland = @import("wayland.zig");
const drm_kms = @import("drm_kms.zig");
const library = @import("library.zig");
const thumb = @import("thumb.zig");
const transcode = @import("transcode.zig");
const policy = @import("policy.zig");
const TAG_SIGNAL: u64 = 1;
const TAG_LISTEN: u64 = 2;
const TAG_WAYLAND: u64 = 3;
const TAG_FRAME: u64 = 4;
const TAG_POLICY: u64 = 5;
const TAG_SLIDE: u64 = 6;
const TAG_HYPR: u64 = 7;
const TAG_SCAN: u64 = 8;
const TAG_THUMB: u64 = 9;
const TAG_CLIENT_BASE: u64 = 1000;
const MAX_CLIENTS: usize = 64;
const ActiveThumb = struct {
    pid: i32 = -1,
    started_ns: u64 = 0,
    cache_buf: [4096]u8 = undefined,
    cache_len: usize = 0,
    tmp_buf: [4096]u8 = undefined,
    tmp_len: usize = 0,
    fn cacheSlice(self: *const ActiveThumb) []const u8 {
        return self.cache_buf[0..self.cache_len];
    }
    fn tmpSlice(self: *const ActiveThumb) []const u8 {
        return self.tmp_buf[0..self.tmp_len];
    }
};
const ThumbWaiter = struct {
    client_idx: usize = 0,
    client_gen: u64 = 0,
    req_id_buf: [64]u8 = @splat(0),
    req_id_len: usize = 0,
    media_id_buf: [4096]u8 = undefined,
    media_id_len: usize = 0,
    canon_buf: [4096]u8 = undefined,
    canon_len: usize = 0,
    cache_buf: [4096]u8 = undefined,
    cache_len: usize = 0,
    mw: u32 = 320,
    mh: u32 = 200,
    at_ms: u64 = 0,
    fn init(client_idx: usize, client_gen: u64, req_id: []const u8, media_id: []const u8, canon: []const u8, cache: []const u8, mw: u32, mh: u32, at_ms: u64) ThumbWaiter {
        var tw: ThumbWaiter = .{
            .client_idx = client_idx,
            .client_gen = client_gen,
            .mw = mw,
            .mh = mh,
            .at_ms = at_ms,
        };
        tw.req_id_len = pg.copyToBuf(&tw.req_id_buf, req_id);
        tw.media_id_len = pg.copyToBuf(&tw.media_id_buf, media_id);
        tw.canon_len = pg.copyToBuf(&tw.canon_buf, canon);
        tw.cache_len = pg.copyToBuf(&tw.cache_buf, cache);
        return tw;
    }
    fn reqId(self: *const ThumbWaiter) []const u8 {
        return self.req_id_buf[0..self.req_id_len];
    }
    fn mediaId(self: *const ThumbWaiter) []const u8 {
        return self.media_id_buf[0..self.media_id_len];
    }
    fn canonSlice(self: *const ThumbWaiter) []const u8 {
        return self.canon_buf[0..self.canon_len];
    }
    fn cacheSlice(self: *const ThumbWaiter) []const u8 {
        return self.cache_buf[0..self.cache_len];
    }
};
const PendingApply = struct {
    active: bool = false,
    output_buf: [64]u8 = @splat(0),
    output_len: usize = 0,
    media_buf: [4096]u8 = undefined,
    media_len: usize = 0,
    pinned_opt: ?bool = null,
    fn outputName(self: *const PendingApply) []const u8 {
        return self.output_buf[0..self.output_len];
    }
    fn mediaPath(self: *const PendingApply) []const u8 {
        return self.media_buf[0..self.media_len];
    }
};
const ScanWaiterKind = enum { rescan, scan_source, add_source };
const ScanWaiter = struct {
    client_idx: usize = 0,
    client_gen: u64 = 0,
    req_id_buf: [64]u8 = @splat(0),
    req_id_len: usize = 0,
    kind: ScanWaiterKind = .rescan,
    canon_buf: [4096]u8 = undefined,
    canon_len: usize = 0,
    created: bool = false,
    superseded: bool = false,
    needs_fresh_scan: bool = false,
    fn init(client_idx: usize, client_gen: u64, req_id: []const u8, kind: ScanWaiterKind, canon: []const u8, created: bool, superseded: bool, needs_fresh_scan: bool) ScanWaiter {
        var sw: ScanWaiter = .{
            .client_idx = client_idx,
            .client_gen = client_gen,
            .kind = kind,
            .created = created,
            .superseded = superseded,
            .needs_fresh_scan = needs_fresh_scan,
        };
        sw.req_id_len = pg.copyToBuf(&sw.req_id_buf, req_id);
        sw.canon_len = pg.copyToBuf(&sw.canon_buf, canon);
        return sw;
    }
    fn reqId(self: *const ScanWaiter) []const u8 {
        return self.req_id_buf[0..self.req_id_len];
    }
    fn canonSlice(self: *const ScanWaiter) []const u8 {
        return self.canon_buf[0..self.canon_len];
    }
};
const ScanWorker = struct {
    active: bool = false,
    pending_rerun: bool = false,
    pending_full: bool = false,
    pending_source_buf: [4096]u8 = undefined,
    pending_source_len: usize = 0,
    thread: ?std.Thread = null,
    spec: ?library.ScanSpec = null,
    result: ?library.Library = null,
    waiters: [16]ScanWaiter = undefined,
    waiter_cnt: usize = 0,
    fn pushWaiter(self: *ScanWorker, sw: ScanWaiter) bool {
        if (self.waiter_cnt >= self.waiters.len) return false;
        self.waiters[self.waiter_cnt] = sw;
        self.waiter_cnt += 1;
        return true;
    }
    fn pendingSourceSlice(self: *const ScanWorker) []const u8 {
        return if (self.pending_full) "" else self.pending_source_buf[0..self.pending_source_len];
    }
};
const ClientConn = struct {
    fd: i32 = -1,
    gen: u64 = 0,
    in_buf: std.ArrayList(u8) = .empty,
    in_off: usize = 0,
    out_buf: ?std.Io.Writer.Allocating = null,
    out_off: usize = 0,
    subscribed: bool = false,
    waiting_scan: bool = false,
    waiting_thumb: bool = false,
    last_active_ns: u64 = 0,
    fn ensureOut(self: *ClientConn, gpa: std.mem.Allocator) *std.Io.Writer.Allocating {
        if (self.out_buf == null) self.out_buf = .init(gpa);
        return &self.out_buf.?;
    }
    fn close(self: *ClientConn, gpa: std.mem.Allocator, lp: *loop.Loop) void {
        if (self.fd >= 0) {
            lp.remove(self.fd);
            _ = linux.close(self.fd);
            self.fd = -1;
        }
        self.in_buf.clearAndFree(gpa);
        self.in_off = 0;
        if (self.out_buf) |*ob| ob.deinit();
        self.out_buf = null;
        self.out_off = 0;
        self.subscribed = false;
        self.waiting_scan = false;
        self.waiting_thumb = false;
    }
};
const BackendKind = enum {
    wayland,
    drm,
    mock,
    fn name(self: BackendKind) []const u8 {
        return switch (self) {
            .wayland => "wayland",
            .drm => "drm",
            .mock => "mock",
        };
    }
    fn resolve(cli: ?[]const u8, conf: []const u8, env: *const std.process.Environ.Map, headless: bool) BackendKind {
        if (headless) return .mock;
        const raw = if (cli != null and !std.ascii.eqlIgnoreCase(cli.?, "auto")) cli.? else conf;
        if (std.ascii.eqlIgnoreCase(raw, "mock")) return .mock;
        if (std.ascii.eqlIgnoreCase(raw, "wayland") or std.ascii.eqlIgnoreCase(raw, "wl")) return .wayland;
        if (std.ascii.eqlIgnoreCase(raw, "drm") or std.ascii.eqlIgnoreCase(raw, "kms")) return .drm;
        return if (env.get("WAYLAND_DISPLAY") != null) .wayland else .drm;
    }
};
const Channel = struct {
    output_buf: [64]u8 = @splat(0),
    output_len: usize = 0,
    wl_out: ?*wayland.WlOutput = null,
    drm_out: ?*drm_kms.DrmOutput = null,
    media_buf: [4096]u8 = undefined,
    media_len: usize = 0,
    kind: ?pg.MediaKind = null,
    pinned: bool = false,
    manual_paused: bool = false,
    policy_paused: bool = false,
    pause_reason: ?[]const u8 = null,
    paused_since_ns: u64 = 0,
    unloaded_while_paused: bool = false,
    decoder: ?media.VideoDecoder = null,
    sidecar_pid: i32 = 0,
    sidecar_stopped: bool = false,
    three_fail_streak: u8 = 0,
    transform: wayland.OutputTransform = .{},
    present_ok: u64 = 0,
    present_failures: u64 = 0,
    consecutive_failures: u64 = 0,
    dmabuf_fallbacks: u64 = 0,
    last_pts_ms: u64 = 0,
    next_frame_ns: u64 = 0,
    last_slide_ns: u64 = 0,
    fps_est: f64 = 0.0,
    trans_start_ns: u64 = 0,
    trans_duration_ms: u32 = 0,
    is_dmabuf: bool = false,
    using_transcode_cache: bool = false,
    lib_cursor: usize = 0,
    fn initName(name: []const u8) Channel {
        var ch: Channel = .{ .last_slide_ns = loop.monoNs() };
        ch.output_len = pg.copyToBuf(&ch.output_buf, name);
        return ch;
    }
    fn recordPresentOk(self: *Channel) void {
        self.present_ok += 1;
        self.consecutive_failures = 0;
    }
    fn recordPresentFail(self: *Channel) void {
        self.present_failures += 1;
        self.consecutive_failures += 1;
    }
    fn outputName(self: *const Channel) []const u8 {
        return self.output_buf[0..self.output_len];
    }
    fn mediaPath(self: *const Channel) ?[]const u8 {
        return if (self.media_len > 0) self.media_buf[0..self.media_len] else null;
    }
    fn setMediaPath(self: *Channel, path: []const u8) void {
        self.media_len = pg.copyToBuf(&self.media_buf, path);
    }
    fn deinit(self: *Channel) void {
        self.stopSidecar();
        if (self.decoder) |*d| d.deinit();
        self.decoder = null;
        self.media_len = 0;
    }
    fn stopSidecar(self: *Channel) void {
        if (self.sidecar_pid <= 0) return;
        const pid = self.sidecar_pid;
        // A SIGSTOP-paused sidecar ignores SIGTERM until continued, and
        // the host's teardown can outlast a short grace window; killing
        // without a confirming reap leaves a zombie no one collects
        // (pid was zeroed unconditionally). Continue first, poll the
        // reap after each signal, and keep the pid if it still has not
        // been reaped so the patrol later collects the zombie.
        core.proc.killPid(pid, linux.SIG.CONT);
        core.proc.killPid(pid, linux.SIG.TERM);
        if (!pollReapSidecar(pid)) {
            core.proc.killPid(pid, linux.SIG.KILL);
            _ = pollReapSidecar(pid);
        }
        if (core.proc.reapChild(pid) != null) self.sidecar_pid = 0;
        self.sidecar_stopped = false;
    }
    fn pollReapSidecar(pid: i32) bool {
        var i: usize = 0;
        while (i < 10) : (i += 1) {
            if (core.proc.reapChild(pid) != null) return true;
            var ts: linux.timespec = .{ .sec = 0, .nsec = 50 * std.time.ns_per_ms };
            _ = linux.nanosleep(&ts, null);
        }
        return core.proc.reapChild(pid) != null;
    }
    fn syncSidecarPause(self: *Channel) void {
        if (self.sidecar_pid <= 0) return;
        const want_stop = self.isPaused();
        if (want_stop != self.sidecar_stopped) {
            core.proc.killPid(self.sidecar_pid, (if (want_stop) linux.SIG.STOP else linux.SIG.CONT));
            self.sidecar_stopped = want_stop;
        }
    }
    fn isPaused(self: *const Channel) bool {
        return self.manual_paused or self.policy_paused;
    }
    fn stateName(self: *const Channel) []const u8 {
        if (self.media_len == 0) return "Idle";
        if (self.isPaused()) return "Paused";
        if (self.kind == .three) return "ThreePlaying";
        return if (self.kind == .video) "VideoPlaying" else "ImageStatic";
    }
    fn decoderName(self: *const Channel) []const u8 {
        if (self.decoder) |*d| return d.decoderLabel();
        if (self.kind == .three) return "threert(sidecar)";
        return if (self.kind == .image) "ffmpeg:image(shm)" else "idle";
    }
};
const Daemon = struct {
    gpa: std.mem.Allocator,
    path_arena: std.heap.ArenaAllocator,
    env: *const std.process.Environ.Map,
    persona: Persona,
    config_path: []const u8,
    state_path: []const u8,
    socket_path: []const u8,
    thumb_dir: []const u8,
    transcode_dir: []const u8,
    headless: bool,
    backend_kind: BackendKind = .wayland,
    reconnect_ticks: u32 = 0,
    config: cfg.Config,
    vk: vk_video.VkVideoContext,
    va: vaapi.VaRuntime,
    wl: ?*wayland.WaylandHost = null,
    drm: ?*drm_kms.DrmHost = null,
    lib: library.Library = .{},
    transcoder: transcode.Transcoder = .{},
    pol: policy.PolicyMonitor,
    lp: loop.Loop,
    sig_fd: i32,
    listen_fd: i32,
    listen_dev: u64 = 0,
    listen_ino: u64 = 0,
    socket_gid: ?u32 = null,
    frame_tfd: i32,
    policy_tfd: i32,
    slide_tfd: i32,
    scan_efd: i32,
    thumb_tfd: i32,
    next_policy_ns: u64 = 0,
    va_hint_buf: [64]u8 = @splat(0),
    va_hint_len: usize = 0,
    scan_worker: ScanWorker = .{},
    thumb_active: [2]ActiveThumb = @splat(.{}),
    thumb_waiters: std.ArrayList(ThumbWaiter) = .empty,
    thumb_seq: u64 = 0,
    pending_applies: [8]PendingApply = @splat(.{}),
    channels: std.ArrayList(Channel) = .empty,
    removed_sources: std.ArrayList([]const u8) = .empty,
    hidden_media: std.ArrayList([]const u8) = .empty,
    static_wp_buf: [4096]u8 = undefined,
    static_wp_len: usize = 0,
    clients: [MAX_CLIENTS]ClientConn = @splat(.{}),
    next_client_gen: u64 = 1,
    running: bool = true,
    start_ns: u64 = 0,
    last_slide_ns: u64 = 0,
    prng: std.Random.DefaultPrng = undefined,
    fn staticWallpaper(self: *const Daemon) ?[]const u8 {
        return if (self.static_wp_len > 0) self.static_wp_buf[0..self.static_wp_len] else null;
    }
    fn setStaticWallpaper(self: *Daemon, path: []const u8) void {
        self.static_wp_len = pg.copyToBuf(&self.static_wp_buf, path);
    }
    fn init(
        gpa: std.mem.Allocator,
        env: *const std.process.Environ.Map,
        persona: Persona,
        backend_arg: ?[]const u8,
        cfg_ov: ?[]const u8,
        sock_ov: ?[]const u8,
        state_ov: ?[]const u8,
        dev_ov: ?[]const u8,
        layer_ov: ?[]const u8,
        ns_ov: ?[]const u8,
        headless: bool,
    ) !*Daemon {
        const self = try gpa.create(Daemon);
        errdefer gpa.destroy(self);
        var path_arena = std.heap.ArenaAllocator.init(gpa);
        errdefer path_arena.deinit();
        const pa = path_arena.allocator();
        var tmp_buf: [4096]u8 = undefined;
        const cpath: []const u8 = if (cfg_ov) |p| p else try pg.fmtInto(pa, "{s}", .{try persona.configPathBuf(&tmp_buf, env)});
        if (persona == .user and cfg_ov == null) _ = cfg.Config.ensureUserSetup(gpa, env, cpath) catch false;
        var config = try cfg.Config.loadFile(gpa, cpath);
        if (dev_ov) |d| config.display_device = d;
        if (layer_ov) |l| config.display_layer = try config.intern(l);
        if (env.get("LIUGUANG_TRANSCODE")) |v| if (v.len > 0) {
            config.transcode = v;
        };
        if (env.get("LIUGUANG_VIDEO_VAAPI")) |v| if (v.len > 0) {
            config.video_vaapi = v;
        };
        if (env.get("LIUGUANG_DMABUF_RGB")) |v| if (v.len > 0) {
            config.video_dmabuf_rgb = v;
        };
        const spath_ov = resolveConfigPath(persona, state_ov, config.runtime_state_file, "/var/lib/liuguang/state.json");
        const spath: []const u8 = try pg.fmtInto(pa, "{s}", .{spath_ov orelse try persona.statePathBuf(&tmp_buf, env)});
        const sock_chosen = resolveConfigPath(persona, sock_ov, config.ipc_socket_path, "/run/liuguang/control.sock");
        const sock: []const u8 = try pg.fmtInto(pa, "{s}", .{sock_chosen orelse try persona.socketPathBuf(&tmp_buf, env)});
        const tdir: []const u8 = try pg.fmtInto(pa, "{s}", .{try persona.thumbCacheDirBuf(&tmp_buf, env)});
        const tcdir: []const u8 = try pg.fmtInto(pa, "{s}", .{try persona.transcodeCacheDirBuf(&tmp_buf, env)});
        const lp = try loop.Loop.init();
        const sig_fd = try loop.signalCreate();
        const frame_tfd = try loop.timerCreate();
        const policy_tfd = try loop.timerCreate();
        const slide_tfd = try loop.timerCreate();
        const scan_efd = try loop.eventCreate();
        const thumb_tfd = try loop.timerCreate();
        const lfd = try bindUnixSocket(sock);
        var st: linux.Statx = undefined;
        var ldev: u64 = 0;
        var lino: u64 = 0;
        var lgid: ?u32 = null;
        if (pg.toZ(&tmp_buf, sock)) |sz| {
            if (linux.errno(linux.statx(linux.AT.FDCWD, sz.ptr, 0, .{ .INO = true, .GID = true }, &st)) == .SUCCESS) {
                ldev = (@as(u64, st.dev_major) << 32) | st.dev_minor;
                lino = st.ino;
                lgid = st.gid;
            }
        } else |_| {}
        const va_hint = effectiveVaHint(&config);
        vk_video.initVulkanLoaderEnv(va_hint);
        transcode.sweepStaleTemps(tcdir, ".part");
        transcode.sweepStaleTemps(tdir, ".tmp.");
        const vk = vk_video.VkVideoContext.init(va_hint);
        const va = vaapi.VaRuntime.init(va_hint);
        const pol = policy.PolicyMonitor.init(gpa, env);
        const bkind = BackendKind.resolve(backend_arg, config.display_backend, env, headless);
        self.* = .{
            .gpa = gpa,
            .path_arena = path_arena,
            .env = env,
            .persona = persona,
            .config_path = cpath,
            .state_path = spath,
            .socket_path = sock,
            .thumb_dir = tdir,
            .transcode_dir = tcdir,
            .headless = bkind == .mock,
            .backend_kind = bkind,
            .config = config,
            .vk = vk,
            .va = va,
            .pol = pol,
            .lp = lp,
            .sig_fd = sig_fd,
            .listen_fd = lfd,
            .listen_dev = ldev,
            .listen_ino = lino,
            .socket_gid = lgid,
            .frame_tfd = frame_tfd,
            .policy_tfd = policy_tfd,
            .slide_tfd = slide_tfd,
            .scan_efd = scan_efd,
            .thumb_tfd = thumb_tfd,
            .start_ns = loop.monoNs(),
            .last_slide_ns = loop.monoNs(),
            .prng = std.Random.DefaultPrng.init(loop.monoNs()),
        };
        self.va_hint_len = pg.copyToBuf(&self.va_hint_buf, va_hint);
        try self.lp.add(sig_fd, linux.EPOLL.IN, TAG_SIGNAL);
        try self.lp.add(lfd, linux.EPOLL.IN, TAG_LISTEN);
        try self.lp.add(frame_tfd, linux.EPOLL.IN, TAG_FRAME);
        try self.lp.add(policy_tfd, linux.EPOLL.IN, TAG_POLICY);
        try self.lp.add(slide_tfd, linux.EPOLL.IN, TAG_SLIDE);
        try self.lp.add(scan_efd, linux.EPOLL.IN, TAG_SCAN);
        try self.lp.add(thumb_tfd, linux.EPOLL.IN, TAG_THUMB);
        if (self.pol.hypr_fd >= 0) {
            try self.lp.add(self.pol.hypr_fd, linux.EPOLL.IN, TAG_HYPR);
        }
        if (bkind == .wayland) {
            if (wayland.WaylandHost.initWith(gpa, self.config.display_layer, ns_ov orelse "liuguang")) |host| {
                host.vsync_enabled = self.config.vsync;
                host.pointer_cb = &onWebPointer;
                host.pointer_ctx = self;
                self.wl = host;
                try self.lp.add(host.fd(), linux.EPOLL.IN, TAG_WAYLAND);
                for (host.outputs.items) |o| {
                    const name = if (o.nameSlice().len > 0) o.nameSlice() else "WAYLAND-1";
                    var ch = Channel.initName(name);
                    ch.wl_out = o;
                    if (self.config.findOutput(name)) |oc| {
                        ch.transform = oc.toTransform();
                        o.transform = ch.transform;
                    }
                    try self.channels.append(gpa, ch);
                }
            } else |_| {}
        } else if (bkind == .drm) {
            self.tryConnectDrm();
        }
        if (self.channels.items.len == 0) {
            const name = if (self.config.outputs.items.len > 0) self.config.outputs.items[0].name else "MOCK-1";
            var ch = Channel.initName(name);
            if (self.config.findOutput(name)) |oc| ch.transform = oc.toTransform();
            try self.channels.append(gpa, ch);
        }
        self.initLibraryAndRestoreState();
        self.pol.sampleLazyResources(self.gpa, &self.config);
        self.applyPolicyState();
        self.syncTimers();
        vaapi.trimMemory();
        return self;
    }
    fn deinit(self: *Daemon) void {
        if (self.scan_worker.thread) |t| t.join();
        self.scan_worker.thread = null;
        if (self.scan_worker.spec) |*sp| sp.deinit(self.gpa);
        self.scan_worker.spec = null;
        if (self.scan_worker.result) |*rl| rl.deinit(self.gpa);
        self.scan_worker.result = null;
        for (&self.thumb_active) |*at| {
            if (at.pid > 0) {
                _ = linux.kill(-at.pid, linux.SIG.KILL);
                var st_t: i32 = 0;
                _ = linux.waitpid(at.pid, &st_t, 0);
                var tbuf: [4096]u8 = undefined;
                if (pg.toZ(&tbuf, at.tmpSlice())) |tz| _ = linux.unlink(tz.ptr) else |_| {}
                at.pid = -1;
            }
        }
        self.thumb_waiters.deinit(self.gpa);
        for (&self.clients) |*cl| cl.close(self.gpa, &self.lp);
        for (self.channels.items) |*ch| ch.deinit();
        self.channels.deinit(self.gpa);
        self.removed_sources.deinit(self.gpa);
        self.hidden_media.deinit(self.gpa);
        if (self.wl) |w| w.deinit();
        if (self.drm) |d| d.deinit();
        self.transcoder.deinit(self.gpa);
        self.lib.deinit(self.gpa);
        self.vk.deinit();
        self.va.deinit();
        self.pol.deinit();
        self.config.deinit(self.gpa);
        _ = linux.close(self.thumb_tfd);
        _ = linux.close(self.scan_efd);
        _ = linux.close(self.slide_tfd);
        _ = linux.close(self.policy_tfd);
        _ = linux.close(self.frame_tfd);
        _ = linux.close(self.sig_fd);
        self.unlinkSocketIfOwned();
        _ = linux.close(self.listen_fd);
        self.lp.deinit();
        self.path_arena.deinit();
        self.gpa.destroy(self);
    }
    fn unlinkSocketIfOwned(self: *const Daemon) void {
        var zbuf: [4096]u8 = undefined;
        const z = pg.toZ(&zbuf, self.socket_path) catch return;
        var st: linux.Statx = undefined;
        if (linux.errno(linux.statx(linux.AT.FDCWD, z.ptr, 0, .{ .INO = true }, &st)) == .SUCCESS) {
            const dev = (@as(u64, st.dev_major) << 32) | st.dev_minor;
            if (dev == self.listen_dev and st.ino == self.listen_ino) {
                _ = linux.unlink(z.ptr);
            }
        }
    }
    fn runLoop(self: *Daemon) void {
        var events: [32]linux.epoll_event = undefined;
        while (self.running) {
            if (self.wl) |w| w.flush();
            const ready = self.lp.wait(&events, -1);
            const now = loop.monoNs();
            for (ready) |ev| {
                const tag = ev.data.u64;
                if (tag == TAG_SIGNAL) {
                    while (loop.signalDrain(self.sig_fd)) |sig| {
                        if (sig == @backingInt(linux.SIG.TERM) or sig == @backingInt(linux.SIG.INT)) {
                            self.running = false;
                        } else if (sig == @backingInt(linux.SIG.HUP)) {
                            self.reloadConfig() catch {};
                        }
                    }
                } else if (tag == TAG_LISTEN) {
                    self.acceptClients(now);
                } else if (tag == TAG_WAYLAND) {
                    if (self.wl) |w| {
                        if ((ev.events & (linux.EPOLL.HUP | linux.EPOLL.ERR)) != 0 or !w.dispatchPending()) {
                            self.lp.remove(w.fd());
                            for (self.channels.items) |*ch| ch.wl_out = null;
                            w.deinit();
                            self.wl = null;
                        } else {
                            if (w.outputs_dirty) self.syncWaylandOutputs();
                            self.pol.display_off = w.any_dpms_off;
                            self.pol.wl_fullscreen = w.fullscreen_count > 0;
                            self.pol.wl_maximized = w.maximized_count > 0;
                            self.applyPolicyState();
                        }
                    }
                } else if (tag == TAG_HYPR) {
                    if (self.pol.drainHyprEvents(self.gpa)) {
                        self.applyPolicyState();
                    }
                } else if (tag == TAG_FRAME) {
                    _ = loop.timerDrain(self.frame_tfd);
                    self.stepFrames(now);
                } else if (tag == TAG_POLICY) {
                    _ = loop.timerDrain(self.policy_tfd);
                    self.next_policy_ns = 0;
                    self.reconnect_ticks +%= 1;
                    if (self.backend_kind == .wayland and self.wl == null and (self.reconnect_ticks % 5 == 0)) self.tryReconnectWayland();
                    if (self.backend_kind == .drm and self.drm == null and (self.reconnect_ticks % 5 == 0)) self.tryConnectDrm();
                    if (self.drm) |dh| if (dh.pollMasterRecovery(now)) self.repaintAfterMasterHeal(now);
                    self.pol.sampleLazyResources(self.gpa, &self.config);
                    self.applyPolicyState();
                    self.maybeUnloadPausedChannels(now);
                    var fin_buf: [8]transcode.PollFinished = undefined;
                    const fin_cnt = self.transcoder.pollAllNotify(&self.config, &fin_buf);
                    if (fin_cnt > 0) {
                        var any_ok = false;
                        for (fin_buf[0..fin_cnt]) |f| {
                            if (f.ok) {
                                any_ok = true;
                                self.broadcastMediaPrepared(f.source_path, f.cache_path);
                                self.applyPendingForMedia(f.source_path);
                            } else {
                                self.clearPendingForMedia(f.source_path);
                                self.broadcastError(f.source_path, f.err_msg);
                            }
                        }
                        if (any_ok) self.hotSwapReadyTranscodes();
                    }
                    if (self.reconnect_ticks % 60 == 0) self.pruneCaches();
                    self.reapIdleClients(now);
                } else if (tag == TAG_SLIDE) {
                    _ = loop.timerDrain(self.slide_tfd);
                    self.stepSlideshow(now);
                } else if (tag == TAG_SCAN) {
                    self.finishAsyncScan();
                } else if (tag == TAG_THUMB) {
                    _ = loop.timerDrain(self.thumb_tfd);
                    self.pollThumbQueue(now);
                } else if (tag >= TAG_CLIENT_BASE and tag < TAG_CLIENT_BASE + MAX_CLIENTS) {
                    self.handleClientEvent(@intCast(tag - TAG_CLIENT_BASE), ev.events, now);
                }
            }
            self.syncTimers();
        }
    }
    fn syncWaylandOutputs(self: *Daemon) void {
        const w = self.wl orelse return;
        w.outputs_dirty = false;
        for (self.channels.items) |*ch| {
            if (ch.wl_out) |wo| {
                var still = false;
                for (w.outputs.items) |o| if (o == wo) {
                    still = true;
                    break;
                };
                if (!still) ch.wl_out = null;
            }
        }
        for (w.outputs.items) |o| {
            const name = if (o.nameSlice().len > 0) o.nameSlice() else "WAYLAND-1";
            if (self.findChannel(name)) |existing| {
                existing.wl_out = o;
                o.transform = existing.transform;
                if (existing.kind == .three and existing.sidecar_pid <= 0 and !existing.isPaused() and existing.three_fail_streak < 3) {
                    if (existing.mediaPath()) |mp| {
                        var mp_buf: [4096]u8 = undefined;
                        const mp_len = pg.copyToBuf(&mp_buf, mp);
                        self.setChannelMedia(existing, mp_buf[0..mp_len], null) catch {};
                    }
                }
                continue;
            }
            var ch = Channel.initName(name);
            ch.wl_out = o;
            if (self.config.findOutput(name)) |oc| {
                ch.transform = oc.toTransform();
                o.transform = ch.transform;
            }
            self.channels.append(self.gpa, ch) catch ch.deinit();
        }
        for (self.channels.items) |*ch| self.syncChannelInput(ch);
        self.broadcastOutputChanged();
    }
    fn tryReconnectWayland(self: *Daemon) void {
        if (wayland.WaylandHost.init(self.gpa)) |host| {
            host.vsync_enabled = self.config.vsync;
            host.pointer_cb = &onWebPointer;
            host.pointer_ctx = self;
            self.wl = host;
            self.lp.add(host.fd(), linux.EPOLL.IN, TAG_WAYLAND) catch {};
            host.outputs_dirty = true;
            self.syncWaylandOutputs();
        } else |_| {}
    }
    fn tryConnectDrm(self: *Daemon) void {
        const host = drm_kms.DrmHost.open(self.gpa, self.config.display_device, self.config.display_mode) catch return;
        self.drm = host;
        var added: usize = 0;
        for (host.outputs.items) |o| {
            if (!o.connected or o.modes.items.len == 0) continue;
            const name = o.nameSlice();
            if (self.findChannel(name)) |ex| {
                ex.drm_out = o;
                o.transform = ex.transform;
                added += 1;
                continue;
            }
            var ch = Channel.initName(name);
            ch.drm_out = o;
            if (self.config.findOutput(name)) |oc| {
                ch.transform = oc.toTransform();
                o.transform = ch.transform;
            }
            self.channels.append(self.gpa, ch) catch {
                ch.deinit();
                continue;
            };
            added += 1;
        }
        if (added == 0 and host.outputs.items.len > 0) {
            const o = host.outputs.items[0];
            if (self.findChannel(o.nameSlice())) |ex| {
                ex.drm_out = o;
            } else {
                var ch = Channel.initName(o.nameSlice());
                ch.drm_out = o;
                self.channels.append(self.gpa, ch) catch ch.deinit();
            }
        }
    }
    fn repaintAfterMasterHeal(self: *Daemon, now: u64) void {
        for (self.channels.items) |*ch| {
            if (ch.kind == .image) {
                if (ch.mediaPath()) |p| self.setChannelMedia(ch, p, null) catch {};
            } else if (ch.kind == .video and ch.decoder != null) {
                ch.next_frame_ns = now;
            }
        }
        self.broadcastStateChanged();
    }
    fn presentShmToDrm(dh: *drm_kms.DrmHost, dout: *drm_kms.DrmOutput, img: media.ShmImage) !void {
        if (img.size == 0 or img.fd < 0) return error.InvalidShm;
        try dh.presentShmFd(dout, img.fd, img.width, img.height, img.stride);
    }
    fn channelSlideIntervalSec(self: *const Daemon, ch: *const Channel) ?u64 {
        if (ch.pinned or ch.isPaused() or self.staticWallpaper() != null) return null;
        if (self.activePlaylistFor(ch.outputName())) |pl| {
            if (pl.entries.items.len <= 1) return null;
            if (ch.kind == .video and std.mem.eql(u8, pl.video_end, "loop")) return null;
            return @max(@as(u64, 1), pl.interval_seconds);
        }
        if (!self.config.slideshow_enabled or self.lib.items.items.len <= 1) return null;
        if (self.config.findOutput(ch.outputName())) |oc| {
            if (oc.interval_seconds) |iv| if (iv > 0) return iv;
        }
        return @max(@as(u64, 1), self.config.slideshow_interval_seconds);
    }
    fn syncTimers(self: *Daemon) void {
        const now = loop.monoNs();
        var soonest_ns: ?u64 = null;
        var any_video_active = false;
        var any_video_present = false;
        var any_policy_paused = false;
        var any_paused_loaded = false;
        var any_sidecar = false;
        var slide_soonest_ns: ?u64 = null;
        for (self.channels.items) |*ch| {
            if (ch.kind == .video) any_video_present = true;
            if (ch.policy_paused) any_policy_paused = true;
            if (ch.isPaused() and ch.decoder != null) any_paused_loaded = true;
            if (ch.sidecar_pid > 0) any_sidecar = true;
            if (self.channelSlideIntervalSec(ch)) |iv_s| {
                const iv_ns = iv_s * std.time.ns_per_s;
                const elapsed = now -| ch.last_slide_ns;
                const rem = if (elapsed >= iv_ns) 1_000_000_000 else iv_ns - elapsed;
                slide_soonest_ns = if (slide_soonest_ns) |s| @min(s, rem) else rem;
            }
            if (!ch.isPaused() and ch.decoder != null) {
                any_video_active = true;
                const wait = if (ch.next_frame_ns > now) ch.next_frame_ns - now else 1_000_000;
                soonest_ns = if (soonest_ns) |s| @min(s, wait) else wait;
            }
            if (ch.trans_duration_ms > 0) {
                const wait: u64 = 16 * std.time.ns_per_ms;
                soonest_ns = if (soonest_ns) |s| @min(s, wait) else wait;
            }
        }
        if (soonest_ns) |ns| {
            loop.timerArmOnceNs(self.frame_tfd, ns);
        } else {
            loop.timerDisarm(self.frame_tfd);
        }
        const need_policy = any_video_active or any_policy_paused or any_paused_loaded or any_sidecar or self.transcoder.hasActive() or
            (self.config.pause_when_display_off and any_video_present) or
            (self.backend_kind == .wayland and self.wl == null) or
            (self.backend_kind == .drm and (self.drm == null or self.drm.?.master.state != .yes));
        if (need_policy) {
            const want_iv_ns: u64 = (if (self.transcoder.hasActive()) @as(u64, 500) else @as(u64, 2000)) * std.time.ns_per_ms;
            if (self.next_policy_ns == 0 or self.next_policy_ns > now + want_iv_ns) {
                self.next_policy_ns = now + want_iv_ns;
                const rem_ns = if (self.next_policy_ns > now) self.next_policy_ns - now else 1_000_000;
                loop.timerArmOnceNs(self.policy_tfd, rem_ns);
            }
        } else if (self.next_policy_ns != 0) {
            self.next_policy_ns = 0;
            loop.timerDisarm(self.policy_tfd);
        }
        if (slide_soonest_ns) |rem| {
            loop.timerArmOnceNs(self.slide_tfd, rem);
        } else {
            loop.timerDisarm(self.slide_tfd);
        }
    }
    fn syncChannelInput(self: *Daemon, ch: *Channel) void {
        const w = self.wl orelse return;
        const wo = ch.wl_out orelse return;
        const on = self.config.web_interactive and ch.kind == .web and ch.decoder != null and !ch.isPaused() and !wo.external;
        w.setInputInteractive(wo, on);
    }

    fn applyPolicyState(self: *Daemon) void {
        const now = loop.monoNs();
        var changed = false;
        for (self.channels.items) |*ch| {
            const wl_state: ?policy.WlOutState = if (self.wl) |w| (if (ch.wl_out) |wo| w.outputPolicyState(wo) else null) else null;
            const reason = self.pol.pauseReasonForChannel(&self.config, ch.outputName(), wl_state);
            const was_paused = ch.isPaused();
            const want = reason != null;
            if (ch.policy_paused != want or (want and (ch.pause_reason == null or !std.mem.eql(u8, ch.pause_reason.?, reason.?)))) {
                ch.policy_paused = want;
                ch.pause_reason = if (want) reason else if (ch.manual_paused) "user" else null;
                if (ch.isPaused() and !was_paused) ch.paused_since_ns = now;
                if (!ch.isPaused()) ch.paused_since_ns = 0;
                changed = true;
            }
            ch.syncSidecarPause();
            self.syncChannelInput(ch);
        }
        self.maybeResumeUnloadedChannels();
        self.maybeUnloadPausedChannels(now);
        if (changed) self.broadcastStateChanged();
    }
    fn pauseUnloadDelayNs(reason: ?[]const u8) u64 {
        const r = reason orelse return 20 * std.time.ns_per_s;
        if (std.mem.eql(u8, r, "gpu_memory")) return 0;
        if (std.mem.eql(u8, r, "fullscreen") or std.mem.eql(u8, r, "maximized") or std.mem.eql(u8, r, "game") or std.mem.eql(u8, r, "game_running") or std.mem.eql(u8, r, "display_off")) return 5 * std.time.ns_per_s;
        return 20 * std.time.ns_per_s;
    }
    fn presentPauseImage(self: *Daemon, ch: *Channel, img_in: media.ShmImage) bool {
        var img = img_in;
        if (self.wl) |w| if (ch.wl_out) |wo| {
            ch.trans_duration_ms = 0;
            w.endTransition(wo);
            if (w.presentShm(wo, img)) return true;
            img.deinit();
            return false;
        };
        if (self.drm) |dh| if (ch.drm_out) |dout| {
            defer img.deinit();
            presentShmToDrm(dh, dout, img) catch return false;
            return true;
        };
        img.deinit();
        return false;
    }
    fn maybeUnloadPausedChannels(self: *Daemon, now: u64) void {
        var unloaded_any = false;
        var need_cpu_fallback: [16]usize = undefined;
        var fallback_cnt: usize = 0;
        for (self.channels.items, 0..) |*ch, ci| {
            const has_sidecar = ch.sidecar_pid > 0;
            if (!ch.isPaused() or (ch.decoder == null and !has_sidecar)) continue;
            if (ch.paused_since_ns == 0) ch.paused_since_ns = now;
            if (now -| ch.paused_since_ns < pauseUnloadDelayNs(ch.pause_reason)) continue;
            if (has_sidecar) {
                ch.stopSidecar();
                ch.unloaded_while_paused = true;
                unloaded_any = true;
                if (self.wl) |w| if (ch.wl_out) |wo| {
                    w.setExternal(wo, false);
                    w.presentBlack(wo);
                    w.flush();
                };
                continue;
            }
            const need_snapshot = ch.is_dmabuf or ch.present_ok == 0;
            var snap_ok = false;
            if (need_snapshot) {
                if (ch.decoder.?.capturePauseSnapshot()) |snap| {
                    snap_ok = self.presentPauseImage(ch, snap);
                }
            }
            if (self.wl) |w| if (ch.wl_out) |wo| {
                w.clearPersistentBuffers(wo);
                w.flush();
            };
            ch.decoder.?.deinit();
            ch.decoder = null;
            ch.is_dmabuf = false;
            ch.fps_est = 0.0;
            ch.unloaded_while_paused = true;
            unloaded_any = true;
            if (need_snapshot and !snap_ok and fallback_cnt < need_cpu_fallback.len) {
                need_cpu_fallback[fallback_cnt] = ci;
                fallback_cnt += 1;
            }
        }
        if (unloaded_any) {
            if (self.wl) |w| w.sync();
            var any_vid = false;
            for (self.channels.items) |*c2| if (c2.decoder != null) {
                any_vid = true;
            };
            if (!any_vid) {
                self.vk.unload();
                self.va.unload();
                vaapi.trimMemory();
            }
            for (need_cpu_fallback[0..fallback_cnt]) |ci| {
                const ch = &self.channels.items[ci];
                var ok = false;
                if (ch.mediaPath()) |mp| {
                    if (media.decodeImageToShm(self.gpa, mp, 2560, 1600, cfg.paperParamsFor(ch.transform.paper_filter, ch.transform.filter_intensity))) |img| {
                        ok = self.presentPauseImage(ch, img);
                    } else |_| {}
                }
                if (!ok) {
                    if (self.wl) |w| if (ch.wl_out) |wo| {
                        w.presentBlack(wo);
                        w.flush();
                    };
                    if (self.drm) |dh| if (ch.drm_out) |dout| dh.presentBlack(dout);
                }
            }
        }
    }
    fn maybeResumeUnloadedChannels(self: *Daemon) void {
        for (self.channels.items) |*ch| {
            if (ch.isPaused() or !ch.unloaded_while_paused) continue;
            if (ch.kind == .three and ch.three_fail_streak >= 3) continue;
            ch.unloaded_while_paused = false;
            const p = ch.mediaPath() orelse continue;
            self.setChannelMedia(ch, p, null) catch {};
        }
    }
    fn stepFrames(self: *Daemon, now: u64) void {
        for (self.channels.items) |*ch| {
            if (ch.sidecar_pid > 0 and core.proc.reapChild(ch.sidecar_pid) != null) {
                ch.sidecar_pid = 0;
                ch.sidecar_stopped = false;
                if (ch.three_fail_streak < 255) ch.three_fail_streak += 1;
                if (self.wl) |w| if (ch.wl_out) |wo| w.setExternal(wo, false);
                self.broadcastStateChanged();
                if (ch.kind == .three and ch.three_fail_streak < 3 and !ch.isPaused()) {
                    if (ch.mediaPath()) |mp| {
                        var mp_buf: [4096]u8 = undefined;
                        const n = pg.copyToBuf(&mp_buf, mp);
                        self.setChannelMedia(ch, mp_buf[0..n], null) catch {};
                    }
                }
            }
        }
        for (self.channels.items) |*ch| {
            if (ch.trans_duration_ms > 0) {
                const elapsed_ms = (now -| ch.trans_start_ns) / std.time.ns_per_ms;
                if (elapsed_ms >= ch.trans_duration_ms) {
                    ch.trans_duration_ms = 0;
                    if (ch.wl_out) |wo| {
                        if (self.wl) |w| {
                            w.endTransition(wo);
                            w.applyGeometry(wo);
                        }
                    }
                } else if (ch.wl_out) |wo| {
                    const raw_t = @as(f64, @floatFromInt(elapsed_ms)) / @as(f64, @floatFromInt(ch.trans_duration_ms));
                    wo.transition_alpha = easeCurve(raw_t, self.config.transition_easing);
                    if (self.wl) |w| w.applyGeometry(wo);
                }
            }
            if (ch.isPaused()) continue;
            if (ch.decoder == null) continue;
            if (ch.next_frame_ns > now) continue;
            if (self.config.vsync) {
                if (ch.wl_out) |wo| if (wo.isFrameThrottled(now)) {
                    ch.next_frame_ns = now + 8 * std.time.ns_per_ms;
                    continue;
                };
            }
            if (self.drm) |dh| if (dh.master.state == .no) {
                ch.fps_est = 0.0;
                ch.next_frame_ns = now + 500 * std.time.ns_per_ms;
                continue;
            };
            const dec = &ch.decoder.?;
            dec.setPaperFilter(cfg.paperParamsFor(ch.transform.paper_filter, ch.transform.filter_intensity));
            const busy: u8 = if (ch.wl_out) |wo| wo.busyMask() else 0;
            const frame = dec.nextFrame(busy) catch |err| {
                if (err == error.WouldBlock) {
                    ch.next_frame_ns = now + 8 * std.time.ns_per_ms;
                    continue;
                }
                if (err == error.EndOfStream) {
                    self.advanceChannel(ch);
                    continue;
                }
                ch.recordPresentFail();
                ch.next_frame_ns = now + 50 * std.time.ns_per_ms;
                continue;
            };
            switch (frame) {
                .vk_slot => |vs| {
                    ch.last_pts_ms = vs.pts_ns / std.time.ns_per_ms;
                    if (self.drm) |dh| {
                        if (ch.drm_out) |dout| {
                            if (dh.presentDmabuf(dout, vs.info.fd, vs.info.width, vs.info.height, vs.info.stride, vs.info.fourcc, vs.info.modifier)) |_| {
                                ch.is_dmabuf = true;
                                ch.recordPresentOk();
                            } else |err| {
                                ch.is_dmabuf = false;
                                if (err == error.MasterUnavailable) {} else if (dec.capturePauseSnapshot()) |snap_const| {
                                    var snap = snap_const;
                                    defer snap.deinit();
                                    if (presentShmToDrm(dh, dout, snap)) |_| ch.recordPresentOk() else |e2| {
                                        if (e2 != error.MasterUnavailable) ch.recordPresentFail();
                                    }
                                } else ch.recordPresentFail();
                            }
                        } else ch.recordPresentOk();
                    } else {
                        ch.is_dmabuf = true;
                        const presented = if (self.wl) |w| (if (ch.wl_out) |wo| w.presentExportSlot(wo, vs.info) else false) else false;
                        if (presented or self.wl == null or ch.wl_out == null) ch.recordPresentOk() else ch.recordPresentFail();
                    }
                },
                .dmabuf => |dm| {
                    ch.last_pts_ms = dm.pts_ns / std.time.ns_per_ms;
                    const presented = if (self.wl) |w| (if (ch.wl_out) |wo| w.presentDmaBuf(wo, dm.desc, dm.av_frame, dm.visible_w, dm.visible_h) else false) else false;
                    if (presented) {
                        ch.is_dmabuf = true;
                        ch.recordPresentOk();
                    } else {
                        if (self.wl == null or ch.wl_out == null) {
                            var d = dm.desc;
                            d.closeFds();
                            ch.is_dmabuf = true;
                            ch.recordPresentOk();
                        } else {
                            ch.is_dmabuf = false;
                            ch.dmabuf_fallbacks += 1;
                            ch.recordPresentFail();
                            dec.notifyDmabufRejected();
                        }
                        media.freeAvFrame(dm.av_frame);
                    }
                },
                .shm => |sm| {
                    ch.last_pts_ms = sm.pts_ns / std.time.ns_per_ms;
                    ch.is_dmabuf = false;
                    if (self.drm) |dh| {
                        var img = sm.img;
                        defer img.deinit();
                        if (ch.drm_out) |dout| {
                            if (presentShmToDrm(dh, dout, img)) |_| {
                                ch.recordPresentOk();
                            } else |err| {
                                if (err != error.MasterUnavailable) ch.recordPresentFail();
                            }
                        } else ch.recordPresentOk();
                    } else {
                        const presented = if (self.wl) |w| (if (ch.wl_out) |wo| w.presentShm(wo, sm.img) else false) else false;
                        if (presented) {
                            ch.recordPresentOk();
                        } else {
                            var img = sm.img;
                            img.deinit();
                            if (self.wl == null or ch.wl_out == null) ch.recordPresentOk() else ch.recordPresentFail();
                        }
                    }
                },
            }
            const base_iv = dec.frameIntervalNs();
            var iv = if (self.pol.cpu_pressure) base_iv * 2 else base_iv;
            if (self.config.refresh_matched_pacing and !self.pol.cpu_pressure) {
                const refresh_mhz: u64 = if (ch.wl_out) |wo| (if (wo.refresh_mhz > 0) @intCast(wo.refresh_mhz) else 0) else if (ch.drm_out) |dout| blk: {
                    if (dout.active_mode) |*m| break :blk drm_kms.modeRefreshMhz(m);
                    break :blk 0;
                } else 0;
                if (refresh_mhz >= 24_000 and iv > 0) {
                    const refresh_hz = @as(f64, @floatFromInt(refresh_mhz)) / 1000.0;
                    const source_fps = @as(f64, std.time.ns_per_s) / @as(f64, @floatFromInt(iv));
                    if (source_fps > 0.0) {
                        const ratio = refresh_hz / source_fps;
                        if (ratio >= 1.9) {
                            const mult = @max(1.0, @round(ratio));
                            const paced_fps = refresh_hz / mult;
                            const rate = paced_fps / source_fps;
                            if (rate >= 0.90 and rate <= 1.00) {
                                iv = @intFromFloat(@as(f64, std.time.ns_per_s) / paced_fps);
                            }
                        }
                    }
                }
            }
            ch.fps_est = @as(f64, std.time.ns_per_s) / @as(f64, @floatFromInt(iv));
            ch.next_frame_ns = now + iv;
        }
    }
    fn activePlaylistFor(self: *const Daemon, out_name: []const u8) ?*const cfg.PlaylistConfig {
        for (self.config.playlists.items) |*p| {
            if (p.entries.items.len > 0 and p.output != null and std.mem.eql(u8, p.output.?, out_name)) return p;
        }
        for (self.config.playlists.items) |*p| {
            if (p.entries.items.len > 0 and p.output == null) return p;
        }
        return null;
    }
    fn stepSlideshow(self: *Daemon, now: u64) void {
        self.last_slide_ns = now;
        if (self.staticWallpaper() != null) return;
        for (self.channels.items) |*ch| {
            const iv_s = self.channelSlideIntervalSec(ch) orelse continue;
            const iv_ns = iv_s * std.time.ns_per_s;
            if (now -| ch.last_slide_ns < iv_ns) continue;
            ch.last_slide_ns = now;
            self.advanceChannel(ch);
        }
    }
    fn advanceChannel(self: *Daemon, ch: *Channel) void {
        const oc = self.config.findOutput(ch.outputName());
        if (self.activePlaylistFor(ch.outputName())) |pl| {
            const n = pl.entries.items.len;
            if (n == 0) return;
            const is_rand = std.mem.eql(u8, pl.order, "random") or std.mem.eql(u8, pl.order, "shuffle");
            const idx = self.pickIndex(n, ch.lib_cursor, is_rand, pl.avoid_repeat, ch.mediaPath(), pl.entries.items);
            ch.lib_cursor = idx;
            self.setChannelMedia(ch, pl.entries.items[idx], null) catch {
                if (oc) |o| if (o.fallback_image) |fb| self.setChannelMedia(ch, fb, null) catch {};
            };
            return;
        }
        const n = self.lib.items.items.len;
        if (n == 0) return;
        const order_s = if (oc) |o| (o.order orelse self.config.slideshow_order) else self.config.slideshow_order;
        const is_rand = std.mem.eql(u8, order_s, "shuffle") or std.mem.eql(u8, order_s, "random");
        if (oc) |o| if (o.media_directory) |mdir| {
            var cbuf: [4096]u8 = undefined;
            const root_canon = pg.canonicalizeBuf(&cbuf, mdir) catch mdir;
            var matched: std.ArrayList(usize) = .empty;
            defer matched.deinit(self.gpa);
            for (self.lib.items.items, 0..) |it, li| {
                if (pg.isWithinRoot(it.path, root_canon)) matched.append(self.gpa, li) catch {};
            }
            if (matched.items.len > 0) {
                const mn = matched.items.len;
                var mi = if (is_rand) self.prng.random().uintLessThan(usize, mn) else (ch.lib_cursor + 1) % mn;
                if (self.config.slideshow_avoid_repeat and mn > 1) {
                    if (ch.mediaPath()) |cur| {
                        if (std.mem.eql(u8, self.lib.items.items[matched.items[mi]].path, cur)) mi = (mi + 1) % mn;
                    }
                }
                ch.lib_cursor = mi;
                self.setChannelMedia(ch, self.lib.items.items[matched.items[mi]].path, null) catch {
                    if (o.fallback_image) |fb| self.setChannelMedia(ch, fb, null) catch {};
                };
                return;
            }
        };
        var idx = if (is_rand) self.prng.random().uintLessThan(usize, n) else (ch.lib_cursor + 1) % n;
        if (self.config.slideshow_avoid_repeat and n > 1) {
            if (ch.mediaPath()) |cur| {
                if (std.mem.eql(u8, self.lib.items.items[idx].path, cur)) idx = (idx + 1) % n;
            }
        }
        ch.lib_cursor = idx;
        self.setChannelMedia(ch, self.lib.items.items[idx].path, null) catch {
            if (oc) |o| if (o.fallback_image) |fb| self.setChannelMedia(ch, fb, null) catch {};
        };
    }
    fn pickIndex(self: *Daemon, n: usize, cur_idx: usize, is_rand: bool, no_rep: bool, cur_path: ?[]const u8, entries: []const []const u8) usize {
        var idx = if (is_rand) self.prng.random().uintLessThan(usize, n) else (cur_idx + 1) % n;
        if (no_rep and n > 1) {
            if (cur_path) |cp| {
                if (std.mem.eql(u8, entries[idx], cp)) idx = (idx + 1) % n;
            }
        }
        return idx;
    }
    fn collectAllowedRoots(self: *const Daemon, out: *std.ArrayList([]const u8)) void {
        for (self.config.allowed_roots.items) |r| out.append(self.gpa, r) catch {};
        if (self.config.allowed_roots.items.len > 0 or self.persona == .system) {
            if (self.config.library_root) |r| out.append(self.gpa, r) catch {};
            if (self.config.slideshow_directory) |d| out.append(self.gpa, d) catch {};
            for (self.config.sources.items) |s| out.append(self.gpa, s.path) catch {};
            for (self.config.image_dirs.items) |d| out.append(self.gpa, d) catch {};
            for (self.config.video_dirs.items) |d| out.append(self.gpa, d) catch {};
            out.append(self.gpa, self.transcode_dir) catch {};
        }
    }
    fn checkPathBuf(self: *const Daemon, buf: *[4096]u8, raw_path: []const u8) ![]const u8 {
        var roots: std.ArrayList([]const u8) = .empty;
        defer roots.deinit(self.gpa);
        self.collectAllowedRoots(&roots);
        return pg.checkAllowedBuf(buf, raw_path, roots.items, self.persona == .system);
    }
    fn startChannelTransition(self: *Daemon, ch: *Channel, wo: *wayland.WlOutput) void {
        if (self.config.transition_enabled and self.config.transition_duration_ms > 0 and !std.mem.eql(u8, self.config.transition_effect, "none")) {
            var eff: []const u8 = self.config.transition_effect;
            if (std.mem.eql(u8, eff, "random")) {
                const choices = [_][]const u8{ "fade", "slide", "wipe", "circle" };
                eff = choices[self.prng.random().uintLessThan(usize, choices.len)];
            }
            if (self.wl) |w| w.beginTransition(wo, eff, self.config.transition_direction);
            ch.trans_start_ns = loop.monoNs();
            ch.trans_duration_ms = self.config.transition_duration_ms;
            wo.transition_alpha = 0.05;
        } else {
            wo.transition_alpha = 1.0;
        }
    }
    fn compositorNeedsRgb(env: *const std.process.Environ.Map) bool {
        if (env.get("HYPRLAND_INSTANCE_SIGNATURE") != null) return true;
        const keys = [_][]const u8{ "XDG_CURRENT_DESKTOP", "XDG_SESSION_DESKTOP", "DESKTOP_SESSION" };
        for (keys) |k| {
            const v = env.get(k) orelse continue;
            if (strContainsIcase(v, "hyprland") or strContainsIcase(v, "denial") or strContainsIcase(v, "umbriel")) return true;
        }
        return false;
    }
    fn setPendingApply(self: *Daemon, out_name: []const u8, media_path: []const u8, pinned_opt: ?bool) void {
        for (&self.pending_applies) |*pa| {
            if (pa.active and std.mem.eql(u8, pa.outputName(), out_name)) {
                pa.media_len = pg.copyToBuf(&pa.media_buf, media_path);
                pa.pinned_opt = pinned_opt;
                return;
            }
        }
        for (&self.pending_applies) |*pa| {
            if (!pa.active) {
                pa.active = true;
                pa.output_len = pg.copyToBuf(&pa.output_buf, out_name);
                pa.media_len = pg.copyToBuf(&pa.media_buf, media_path);
                pa.pinned_opt = pinned_opt;
                return;
            }
        }
    }
    fn clearPendingForOutput(self: *Daemon, out_name: []const u8) void {
        for (&self.pending_applies) |*pa| {
            if (pa.active and std.mem.eql(u8, pa.outputName(), out_name)) pa.active = false;
        }
    }
    fn clearPendingForMedia(self: *Daemon, media_path: []const u8) void {
        for (&self.pending_applies) |*pa| {
            if (pa.active and std.mem.eql(u8, pa.mediaPath(), media_path)) pa.active = false;
        }
    }
    fn applyPendingForMedia(self: *Daemon, media_path: []const u8) void {
        for (&self.pending_applies) |*pa| {
            if (!pa.active or !std.mem.eql(u8, pa.mediaPath(), media_path)) continue;
            pa.active = false;
            if (self.findChannel(pa.outputName())) |ch| {
                self.setChannelMedia(ch, pa.mediaPath(), pa.pinned_opt) catch {};
            }
        }
    }
    fn syncVaRuntimeFromConfig(self: *Daemon) void {
        const next_hint = effectiveVaHint(&self.config);
        vk_video.initVulkanLoaderEnv(next_hint);
        if (std.mem.eql(u8, self.va_hint_buf[0..self.va_hint_len], next_hint)) return;
        self.va_hint_len = pg.copyToBuf(&self.va_hint_buf, next_hint);
        self.va.deinit();
        self.va = vaapi.VaRuntime.init(next_hint);
    }
    fn reopenVideoChannelsForSettings(self: *Daemon) void {
        // Close active decoders before reinitializing VA runtime to prevent dangling hw_dev_ctx references.
        var synced_pause = false;
        for (self.channels.items) |*ch| {
            if (ch.kind != .video) continue;
            if (ch.isPaused() and ch.decoder != null and ch.is_dmabuf) {
                if (ch.decoder.?.capturePauseSnapshot()) |snap| {
                    if (self.presentPauseImage(ch, snap)) synced_pause = true;
                }
            }
            if (self.wl) |w| if (ch.wl_out) |wo| {
                w.clearPersistentBuffers(wo);
                w.flush();
            };
            if (ch.decoder) |*old| old.deinit();
            ch.decoder = null;
            if (ch.isPaused()) {
                ch.is_dmabuf = false;
                ch.unloaded_while_paused = true;
            }
        }
        if (synced_pause) {
            if (self.wl) |w| w.sync();
        }
        self.vk.unload();
        self.va.unload();
        self.syncVaRuntimeFromConfig();
        vaapi.trimMemory();
        for (self.channels.items) |*ch| {
            if ((ch.kind != .video and ch.kind != .web) or ch.isPaused()) continue;
            var pbuf: [4096]u8 = undefined;
            const mp = ch.mediaPath() orelse continue;
            const n = pg.copyToBuf(&pbuf, mp);
            if (n > 0) self.setChannelMedia(ch, pbuf[0..n], null) catch {};
        }
    }
    fn threeSidecarPaths(self: *Daemon, bin_buf: *[4096]u8, rt_buf: *[4096]u8) ?struct { bin: [:0]const u8, rt: [:0]const u8 } {
        const bin: [:0]const u8 = blk: {
            if (self.config.threert_binary.len > 0) {
                break :blk pg.toZ(bin_buf, self.config.threert_binary) catch return null;
            }
            var sib_buf: [512]u8 = undefined;
            const sib = core.proc.siblingBinBuf(&sib_buf, "threert-wallpaper") orelse return null;
            break :blk pg.toZ(bin_buf, sib) catch return null;
        };
        if (linux.errno(linux.access(bin.ptr, 0)) != .SUCCESS) return null;
        const rt: [:0]const u8 = blk: {
            if (self.config.threert_runtime.len > 0) {
                break :blk pg.toZ(rt_buf, self.config.threert_runtime) catch return null;
            }
            const dir = std.fs.path.dirname(bin) orelse return null;
            break :blk pg.fmtZ(rt_buf, "{s}/runtime.js", .{dir}) catch return null;
        };
        if (linux.errno(linux.access(rt.ptr, 0)) != .SUCCESS) return null;
        return .{ .bin = bin, .rt = rt };
    }
    fn sidecarLogPath(self: *Daemon, buf: *[4096]u8, output_name: []const u8) ?[]const u8 {
        const dir = std.fs.path.dirname(self.state_path) orelse return null;
        var dbuf: [1024]u8 = undefined;
        const log_dir = std.fmt.bufPrint(&dbuf, "{s}/logs", .{dir}) catch return null;
        pg.mkdirAll(log_dir) catch {};
        var name_buf: [128]u8 = undefined;
        var nlen: usize = 0;
        for (output_name) |byte| {
            if (nlen >= name_buf.len) break;
            const ok = (byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z') or (byte >= '0' and byte <= '9') or byte == '-' or byte == '_';
            name_buf[nlen] = if (ok) byte else '_';
            nlen += 1;
        }
        return std.fmt.bufPrint(buf, "{s}/logs/threert-{s}.log", .{ dir, name_buf[0..nlen] }) catch null;
    }
    fn setChannelMedia(self: *Daemon, ch: *Channel, raw_path: []const u8, pinned_opt: ?bool) !void {
        var canon_buf: [4096]u8 = undefined;
        const canon = try self.checkPathBuf(&canon_buf, raw_path);
        const kind = pg.classifyPath(canon) orelse return error.UnsupportedMedia;
        if (kind == .web and (!self.config.web_enabled or !media.webSupported())) return error.UnsupportedMedia;
        if (kind == .three and (self.headless or self.backend_kind != .wayland)) return error.UnsupportedMedia;
        var tcbuf: [4096]u8 = undefined;
        var cached: ?[]const u8 = null;
        if (kind == .video) {
            cached = self.transcoder.readyCachePathBuf(&tcbuf, self.transcode_dir, canon, &self.config);
            var tdir_buf: [4096]u8 = undefined;
            const tc_root = pg.canonicalizeBuf(&tdir_buf, self.transcode_dir) catch self.transcode_dir;
            if (!pg.isWithinRoot(canon, tc_root)) {
                var probe_opt: ?media.ProbeInfo = null;
                var compat: []const u8 = "playable";
                if (self.lib.findById(canon)) |e| {
                    probe_opt = e.probe;
                    compat = e.compat;
                } else if (media.probeFile(self.gpa, canon)) |p| {
                    probe_opt = p;
                    compat = library.classifyCompat(kind, p, self.va.caps);
                } else |_| {
                    compat = "unsupported";
                }
                if (std.mem.eql(u8, compat, "unsupported")) return error.UnsupportedMedia;
                if (std.mem.eql(u8, compat, "needs_conversion") and cached == null) {
                    if (std.ascii.eqlIgnoreCase(self.config.transcode, "off")) return error.UnsupportedMedia;
                    _ = self.transcoder.findOrStart(self.gpa, self.transcode_dir, canon, probe_opt, &self.config, false) catch return error.UnsupportedMedia;
                    self.setPendingApply(ch.outputName(), canon, pinned_opt);
                    return error.NeedsPreparation;
                }
            }
        }
        ch.stopSidecar();
        if (self.wl) |w| if (ch.wl_out) |wo| {
            w.setInputInteractive(wo, false);
            w.setExternal(wo, false);
            w.clearPersistentBuffers(wo);
        };
        if (ch.decoder) |*old| old.deinit();
        ch.decoder = null;
        ch.unloaded_while_paused = false;
        ch.is_dmabuf = false;
        ch.dmabuf_fallbacks = 0;
        ch.using_transcode_cache = false;
        ch.fps_est = 0.0;
        const same_media = if (ch.mediaPath()) |old| std.mem.eql(u8, old, canon) else false;
        if (kind == .image) {
            if (!self.headless) {
                var img = try media.decodeImageToShm(self.gpa, canon, 3840, 2160, cfg.paperParamsFor(ch.transform.paper_filter, ch.transform.filter_intensity));
                var presented = false;
                if (self.drm) |dh| {
                    defer img.deinit();
                    if (ch.drm_out) |dout| {
                        dout.transform = ch.transform;
                        if (presentShmToDrm(dh, dout, img)) |_| {
                            presented = true;
                        } else |err| {
                            if (err != error.MasterUnavailable) ch.recordPresentFail();
                        }
                    }
                    if (presented) ch.recordPresentOk();
                } else {
                    if (self.wl) |w| if (ch.wl_out) |wo| {
                        wo.transform = ch.transform;
                        self.startChannelTransition(ch, wo);
                        presented = w.presentShm(wo, img);
                    };
                    if (presented) ch.recordPresentOk() else img.deinit();
                }
            } else {
                var img = try media.decodeImageToShm(self.gpa, canon, 1920, 1080, .{});
                img.deinit();
                ch.recordPresentOk();
            }
            var any_vid = false;
            for (self.channels.items) |*c2| if (c2.decoder != null) {
                any_vid = true;
            };
            if (!any_vid) {
                self.vk.unload();
                self.va.unload();
            }
            vaapi.trimMemory();
        } else if (kind == .three) {
            var bin_buf: [4096]u8 = undefined;
            var rt_buf: [4096]u8 = undefined;
            const paths = self.threeSidecarPaths(&bin_buf, &rt_buf) orelse return error.UnsupportedMedia;
            const wo = ch.wl_out orelse return error.UnsupportedMedia;
            var script_buf: [4096]u8 = undefined;
            const script = pg.fmtZ(&script_buf, "{s}/scene.js", .{canon}) catch return error.UnsupportedMedia;
            var assets_buf: [4096]u8 = undefined;
            const assets = pg.fmtZ(&assets_buf, "{s}/assets", .{canon}) catch return error.UnsupportedMedia;
            var log_buf: [4096]u8 = undefined;
            const log_path = self.sidecarLogPath(&log_buf, ch.outputName());
            const pid = core.proc.spawnTracked(&.{ paths.bin, "--runtime", paths.rt, "--script", script, "--assets", assets, "--output", wo.nameSlice(), "--layer", self.config.display_layer, "--no-occlusion-pause" }, log_path) orelse return error.UnsupportedMedia;
            ch.sidecar_pid = pid;
            ch.sidecar_stopped = false;
            if (self.wl) |w| w.setExternal(wo, true);
            ch.recordPresentOk();
            ch.syncSidecarPause();
        } else {
            const rgb_policy = vaapi.RgbPolicy.parse(self.config.video_dmabuf_rgb);
            const force_rgb_comp = compositorNeedsRgb(self.env);
            const hw_disabled = std.ascii.eqlIgnoreCase(self.config.hardware_decode, "disabled") or
                std.ascii.eqlIgnoreCase(self.config.hardware_decode, "off");
            const hw_required = std.ascii.eqlIgnoreCase(self.config.hardware_decode, "required");
            const allow_sw = !hw_required and self.config.software_decode_fallback;
            const allow_vk = !hw_disabled and !std.ascii.eqlIgnoreCase(self.config.preferred_decoder, "software") and
                !media.isVulkanEnvDisabled(self.env.get("LIUGUANG_VIDEO_VULKAN"));
            const hints = if (self.wl) |w| w.dmabufHints() else if (self.drm) |dh| dh.dmabufHints() else vk_video.DmabufHints{};
            const web_w: u32 = if (ch.wl_out) |w| @intCast(@max(w.logical_w, 1)) else 0;
            const web_h: u32 = if (ch.wl_out) |w| @intCast(@max(w.logical_h, 1)) else 0;
            const allow_dmabuf = !self.headless and (self.backend_kind == .wayland or self.backend_kind == .drm);
            var used_cache = cached != null;
            var dec = media.VideoDecoder.open(self.gpa, cached orelse canon, &self.vk, &self.va, self.config.video_fps_limit, allow_sw, rgb_policy, force_rgb_comp, allow_vk, allow_dmabuf, self.config.preferred_decoder, hints, web_w, web_h) catch |err| blk: {
                if (cached) |cp| {
                    var uzbuf: [4096]u8 = undefined;
                    if (pg.toZ(&uzbuf, cp)) |z| _ = linux.unlink(z.ptr) else |_| {}
                    used_cache = false;
                    break :blk try media.VideoDecoder.open(self.gpa, canon, &self.vk, &self.va, self.config.video_fps_limit, allow_sw, rgb_policy, force_rgb_comp, allow_vk, allow_dmabuf, self.config.preferred_decoder, hints, web_w, web_h);
                }
                if (!std.ascii.eqlIgnoreCase(self.config.transcode, "off")) {
                    const po: ?media.ProbeInfo = if (self.lib.findById(canon)) |e| e.probe else null;
                    _ = self.transcoder.findOrStart(self.gpa, self.transcode_dir, canon, po, &self.config, true) catch {};
                }
                return err;
            };
            if (!used_cache and !std.ascii.eqlIgnoreCase(self.config.transcode, "off")) {
                if (self.lib.findById(canon)) |e| if (std.mem.eql(u8, e.compat, "needs_conversion")) {
                    _ = self.transcoder.findOrStart(self.gpa, self.transcode_dir, canon, e.probe, &self.config, false) catch {};
                };
            }
            const eff_pin = pinned_opt orelse ch.pinned;
            dec.setLoopOnEof(eff_pin or blk: {
                if (self.activePlaylistFor(ch.outputName())) |pl| {
                    break :blk !std.mem.eql(u8, pl.video_end, "next") or pl.entries.items.len <= 1;
                }
                break :blk true;
            });
            ch.decoder = dec;
            ch.using_transcode_cache = used_cache;
            ch.next_frame_ns = loop.monoNs();
            if (ch.drm_out) |dout| dout.transform = ch.transform;
            if (ch.wl_out) |wo| {
                wo.transform = ch.transform;
                if (!same_media) self.startChannelTransition(ch, wo) else wo.transition_alpha = 1.0;
            }
        }
        ch.setMediaPath(canon);
        ch.kind = kind;
        ch.last_slide_ns = loop.monoNs();
        if (pinned_opt) |p| ch.pinned = p;
        self.clearPendingForOutput(ch.outputName());
        self.saveState();
        self.broadcastMediaChanged(ch.outputName(), canon, kind.wire());
        self.maybePreloadNext(ch);
        self.syncChannelInput(ch);
    }
    fn maybePreloadNext(self: *Daemon, ch: *const Channel) void {
        if (self.pol.cpu_pressure) return;
        if (!self.config.preload_next or std.ascii.eqlIgnoreCase(self.config.transcode, "off") or self.transcoder.hasActive()) return;
        var next_path: ?[]const u8 = null;
        if (self.activePlaylistFor(ch.outputName())) |pl| {
            if (pl.entries.items.len > 1 and !std.mem.eql(u8, pl.order, "random") and !std.mem.eql(u8, pl.order, "shuffle")) {
                next_path = pl.entries.items[(ch.lib_cursor + 1) % pl.entries.items.len];
            }
        } else if (self.lib.items.items.len > 1 and std.mem.eql(u8, self.config.slideshow_order, "sequential")) {
            next_path = self.lib.items.items[(ch.lib_cursor + 1) % self.lib.items.items.len].path;
        }
        const np = next_path orelse return;
        const ent = self.lib.findById(np) orelse return;
        if (ent.kind != .video or !std.mem.eql(u8, ent.compat, "needs_conversion")) return;
        var tcbuf: [4096]u8 = undefined;
        if (self.transcoder.readyCachePathBuf(&tcbuf, self.transcode_dir, ent.path, &self.config) != null) return;
        _ = self.transcoder.findOrStart(self.gpa, self.transcode_dir, ent.path, ent.probe, &self.config, false) catch {};
    }
    fn hotSwapReadyTranscodes(self: *Daemon) void {
        for (self.channels.items) |*ch| {
            if (ch.kind != .video or ch.isPaused() or ch.using_transcode_cache) continue;
            const mp = ch.mediaPath() orelse continue;
            var tcbuf: [4096]u8 = undefined;
            if (self.transcoder.readyCachePathBuf(&tcbuf, self.transcode_dir, mp, &self.config) != null) {
                self.setChannelMedia(ch, mp, null) catch {};
            }
        }
    }
    fn pruneCaches(self: *Daemon) void {
        const thumb_budget: u64 = @max(@as(u64, 32), @as(u64, self.config.max_cache_mb)) * 1024 * 1024;
        const tc_budget: u64 = @max(@as(u64, 256), @as(u64, self.config.max_cache_mb) * 4) * 1024 * 1024;
        var keep_buf: [4096]u8 = undefined;
        const keep_tc: ?[]const u8 = if (self.channels.items.len > 0) blk: {
            if (self.channels.items[0].mediaPath()) |mp| {
                break :blk self.transcoder.readyCachePathBuf(&keep_buf, self.transcode_dir, mp, &self.config);
            }
            break :blk null;
        } else null;
        policy.pruneDirToBudget(self.gpa, self.thumb_dir, thumb_budget, null);
        policy.pruneDirToBudget(self.gpa, self.transcode_dir, tc_budget, keep_tc);
    }
    fn findChannel(self: *Daemon, output_name: ?[]const u8) ?*Channel {
        if (self.channels.items.len == 0) return null;
        const want = output_name orelse return &self.channels.items[0];
        for (self.channels.items) |*ch| {
            if (std.mem.eql(u8, ch.outputName(), want)) return ch;
        }
        return null;
    }
    /// Writes v4 state.json WITH top-level "media" mirror so calico wallpaper.sh jq works!
    fn saveState(self: *const Daemon) void {
        var buf: std.Io.Writer.Allocating = .init(self.gpa);
        defer buf.deinit();
        const w = &buf.writer;
        w.writeAll("{\n  \"version\": 4,\n") catch return;
        if (self.channels.items.len > 0) {
            if (self.channels.items[0].mediaPath()) |m| {
                w.writeAll("  \"media\": ") catch return;
                cfg.writeJsonStr(w, m) catch return;
                w.writeAll(",\n") catch return;
            }
        }
        w.writeAll("  \"channels\": [\n") catch return;
        for (self.channels.items, 0..) |*ch, i| {
            if (i > 0) w.writeAll(",\n") catch return;
            var mb: [48]u8 = undefined;
            const ms = if (ch.wl_out) |wo| wo.modeString(&mb) else "preferred";
            w.writeAll("    {\"output\": ") catch return;
            cfg.writeJsonStr(w, ch.outputName()) catch return;
            w.writeAll(", \"mode\": ") catch return;
            cfg.writeJsonStr(w, ms) catch return;
            if (ch.mediaPath()) |m| {
                w.writeAll(", \"media\": ") catch return;
                cfg.writeJsonStr(w, m) catch return;
            }
            const filter_bypassed = ch.transform.paper_filter != .none and ch.transform.filter_intensity > 0 and (if (ch.decoder) |*d| d.paperBypassed() else false);
            w.print(
                ", \"fit\": \"{s}\", \"zoom\": {d:.2}, \"offset_x\": {d:.1}, \"offset_y\": {d:.1}, \"pinned\": {}, \"rotation\": {d}, \"brightness\": {d:.2}, \"paper_filter\": \"{s}\", \"filter_intensity\": {d:.2}, \"filter_bypassed\": {}}}",
                .{
                    ch.transform.fit.wire(),            ch.transform.zoom,       ch.transform.offset_x,            ch.transform.offset_y,         ch.pinned,
                    @backingInt(ch.transform.rotation), ch.transform.brightness, ch.transform.paper_filter.wire(), ch.transform.filter_intensity, filter_bypassed,
                },
            ) catch return;
        }
        if (self.hidden_media.items.len > 0) {
            w.writeAll("\n  ],\n  \"hidden_media\": [\n") catch return;
            for (self.hidden_media.items, 0..) |hm, hi| {
                if (hi > 0) w.writeAll(",\n") catch return;
                w.writeAll("    ") catch return;
                cfg.writeJsonStr(w, hm) catch return;
            }
            w.writeAll("\n  ]\n}\n") catch return;
        } else {
            w.writeAll("\n  ]\n}\n") catch return;
        }
        pg.writeFileAtomic(self.gpa, self.state_path, buf.written()) catch {};
    }
    fn addHiddenMedia(self: *Daemon, path: []const u8) void {
        if (path.len == 0) return;
        for (self.hidden_media.items) |ex| if (std.mem.eql(u8, ex, path)) return;
        const stored = pg.fmtInto(self.path_arena.allocator(), "{s}", .{path}) catch return;
        self.hidden_media.append(self.gpa, stored) catch {};
    }
    fn unhideUnderDir(self: *Daemon, dir: []const u8) bool {
        const trimmed = std.mem.trimEnd(u8, dir, "/");
        if (trimmed.len == 0) return false;
        var changed = false;
        var i: usize = 0;
        while (i < self.hidden_media.items.len) {
            const p = self.hidden_media.items[i];
            const inside = std.mem.eql(u8, p, trimmed) or (std.mem.startsWith(u8, p, trimmed) and p.len > trimmed.len and p[trimmed.len] == '/');
            if (inside) {
                _ = self.hidden_media.orderedRemove(i);
                changed = true;
            } else i += 1;
        }
        return changed;
    }
    fn initLibraryAndRestoreState(self: *Daemon) void {
        const raw = pg.readFileAlloc(self.gpa, self.state_path, 512 * 1024) catch null;
        defer if (raw) |r| self.gpa.free(r);
        var parsed_opt: ?std.json.Parsed(std.json.Value) = if (raw) |r| (std.json.parseFromSlice(std.json.Value, self.gpa, r, .{}) catch null) else null;
        defer if (parsed_opt) |*p| p.deinit();
        if (parsed_opt) |p| if (p.value == .object) {
            if (p.value.object.get("hidden_media")) |hv| if (hv == .array) {
                for (hv.array.items) |it| if (it == .string and it.string.len > 0) {
                    self.addHiddenMedia(it.string);
                };
            };
        };
        self.lib.scanAllFiltered(self.gpa, &self.config, self.va.caps, self.removed_sources.items, self.hidden_media.items) catch {};
        if (parsed_opt) |p| if (p.value == .object) {
            self.restoreChannelsFromObj(p.value.object);
        };
    }
    fn restoreChannelsFromObj(self: *Daemon, root: std.json.ObjectMap) void {
        const chs = root.get("channels") orelse return;
        if (chs != .array) return;
        for (chs.array.items) |it| {
            if (it != .object) continue;
            const co = it.object;
            const out_name = ju.getOptStr(co, "output") orelse continue;
            const ch = self.findChannel(out_name) orelse continue;
            if (ju.getOptStr(co, "fit")) |fs| if (cfg.FitMode.parse(fs)) |fm| {
                ch.transform.fit = fm;
            };
            if (ju.getOptFloat(co, "zoom")) |z| if (z > 0.0 and z <= cfg.MAX_ZOOM) {
                ch.transform.zoom = z;
            };
            if (ju.getOptFloat(co, "offset_x")) |v| ch.transform.offset_x = v;
            if (ju.getOptFloat(co, "offset_y")) |v| ch.transform.offset_y = v;
            if (parseOptRotation(co, "rotation")) |r| ch.transform.rotation = r;
            if (ju.getOptFloat(co, "brightness")) |b| ch.transform.brightness = std.math.clamp(b, cfg.MIN_BRIGHTNESS, cfg.MAX_BRIGHTNESS);
            if (ju.getOptStr(co, "paper_filter")) |pf| if (cfg.PaperFilter.parse(pf)) |v| {
                ch.transform.paper_filter = v;
            };
            if (ju.getOptFloat(co, "filter_intensity")) |v| ch.transform.filter_intensity = std.math.clamp(v, 0.0, 1.0);
            if (ch.wl_out) |wo| wo.transform = ch.transform;
            if (ch.drm_out) |dout| dout.transform = ch.transform;
            const pinned = ju.getOptBool(co, "pinned") orelse false;
            if (ju.getOptStr(co, "media")) |p| {
                self.setChannelMedia(ch, p, pinned) catch {
                    if (self.config.findOutput(ch.outputName())) |oc| {
                        if (oc.fallback_image) |fb| self.setChannelMedia(ch, fb, pinned) catch {};
                    }
                };
            }
        }
    }
    fn launchScanThread(self: *Daemon, only_source_id: []const u8) !void {
        const spec = try library.ScanSpec.buildForSource(self.gpa, &self.config, self.va.caps, self.removed_sources.items, self.hidden_media.items, &self.lib, only_source_id);
        self.scan_worker.spec = spec;
        self.scan_worker.result = null;
        self.scan_worker.active = true;
        self.scan_worker.thread = std.Thread.spawn(.{ .stack_size = 512 * 1024 }, scanThreadEntry, .{self}) catch |err| {
            self.scan_worker.active = false;
            if (self.scan_worker.spec) |*sp| sp.deinit(self.gpa);
            self.scan_worker.spec = null;
            return err;
        };
    }
    fn scanThreadEntry(self: *Daemon) void {
        if (self.scan_worker.spec) |*sp| {
            self.scan_worker.result = library.buildScannedLibrary(self.gpa, sp) catch null;
        }
        loop.eventSignal(self.scan_efd);
    }
    fn startAsyncScan(self: *Daemon, waiter: ?ScanWaiter, only_source_id: []const u8) !void {
        if (self.scan_worker.active) {
            if (!self.scan_worker.pending_rerun) {
                self.scan_worker.pending_rerun = true;
                self.scan_worker.pending_full = (only_source_id.len == 0);
                self.scan_worker.pending_source_len = pg.copyToBuf(&self.scan_worker.pending_source_buf, only_source_id);
            } else if (only_source_id.len == 0 or (!self.scan_worker.pending_full and !std.mem.eql(u8, self.scan_worker.pendingSourceSlice(), only_source_id))) {
                self.scan_worker.pending_full = true;
                self.scan_worker.pending_source_len = 0;
            }
            if (waiter) |sw_in| {
                var sw = sw_in;
                sw.superseded = true;
                sw.needs_fresh_scan = true;
                if (!self.scan_worker.pushWaiter(sw)) return error.ScanQueueFull;
                self.clients[sw.client_idx].waiting_scan = true;
            }
            return;
        }
        try self.launchScanThread(only_source_id);
        if (waiter) |sw| {
            if (!self.scan_worker.pushWaiter(sw)) return error.ScanQueueFull;
            self.clients[sw.client_idx].waiting_scan = true;
        }
    }
    fn completeScanWaiter(self: *Daemon, sw: *const ScanWaiter) void {
        if (sw.client_idx >= MAX_CLIENTS) return;
        const cl = &self.clients[sw.client_idx];
        if (cl.fd < 0 or cl.gen != sw.client_gen) return;
        cl.waiting_scan = false;
        const ob = cl.ensureOut(self.gpa);
        const w = &ob.writer;
        switch (sw.kind) {
            .rescan, .scan_source => {
                proto.writeOkBegin(w, sw.reqId()) catch {};
                w.print("{{\"accepted\":true,\"scan_id\":{d},\"superseded_running\":{}}}", .{ self.lib.scan_id, sw.superseded }) catch {};
                proto.writeOkEnd(w) catch {};
            },
            .add_source => {
                proto.writeOkBegin(w, sw.reqId()) catch {};
                w.writeAll("{\"source_id\":") catch {};
                cfg.writeJsonStr(w, sw.canonSlice()) catch {};
                w.writeAll(",\"id\":") catch {};
                cfg.writeJsonStr(w, sw.canonSlice()) catch {};
                w.print(",\"created\":{}}}", .{sw.created}) catch {};
                proto.writeOkEnd(w) catch {};
            },
        }
        self.flushClient(sw.client_idx);
        if (self.clients[sw.client_idx].fd >= 0) self.drainClientLines(sw.client_idx);
    }
    fn finishAsyncScan(self: *Daemon) void {
        _ = loop.eventDrain(self.scan_efd);
        if (self.scan_worker.thread) |t| t.join();
        self.scan_worker.thread = null;
        self.scan_worker.active = false;
        if (self.scan_worker.spec) |*sp| sp.deinit(self.gpa);
        self.scan_worker.spec = null;
        if (self.scan_worker.result) |next_lib| {
            var old = self.lib;
            self.lib = next_lib;
            self.scan_worker.result = null;
            old.deinit(self.gpa);
            vaapi.trimMemory();
        }
        var done: [16]ScanWaiter = undefined;
        var done_cnt: usize = 0;
        var keep: usize = 0;
        for (0..self.scan_worker.waiter_cnt) |wi| {
            const sw = self.scan_worker.waiters[wi];
            if (sw.needs_fresh_scan and self.scan_worker.pending_rerun) {
                self.scan_worker.waiters[keep] = sw;
                self.scan_worker.waiters[keep].needs_fresh_scan = false;
                keep += 1;
            } else {
                done[done_cnt] = sw;
                done_cnt += 1;
            }
        }
        self.scan_worker.waiter_cnt = keep;
        if (self.scan_worker.pending_rerun) {
            self.scan_worker.pending_rerun = false;
            var next_src_buf: [4096]u8 = undefined;
            const next_src_len = pg.copyToBuf(&next_src_buf, self.scan_worker.pendingSourceSlice());
            self.scan_worker.pending_full = false;
            self.scan_worker.pending_source_len = 0;
            self.launchScanThread(next_src_buf[0..next_src_len]) catch {
                for (0..self.scan_worker.waiter_cnt) |ri| {
                    done[done_cnt] = self.scan_worker.waiters[ri];
                    done_cnt += 1;
                }
                self.scan_worker.waiter_cnt = 0;
            };
        }
        self.broadcastScanFinished();
        for (0..done_cnt) |di| self.completeScanWaiter(&done[di]);
    }
    fn completeThumbWaiters(self: *Daemon, cache_key: []const u8, res_opt: ?thumb.ThumbResult) void {
        var i: usize = 0;
        while (i < self.thumb_waiters.items.len) {
            if (!std.mem.eql(u8, self.thumb_waiters.items[i].cacheSlice(), cache_key)) {
                i += 1;
                continue;
            }
            const tw = self.thumb_waiters.orderedRemove(i);
            if (tw.client_idx >= MAX_CLIENTS) continue;
            const cl = &self.clients[tw.client_idx];
            if (cl.fd < 0 or cl.gen != tw.client_gen) continue;
            cl.waiting_thumb = false;
            const ob = cl.ensureOut(self.gpa);
            const w = &ob.writer;
            if (res_opt) |th| {
                writeThumbResp(w, tw.reqId(), tw.mediaId(), th) catch {};
            } else {
                proto.writeErrorResp(w, tw.reqId(), "INTERNAL", "thumbnail failed") catch {};
            }
            self.flushClient(tw.client_idx);
            if (self.clients[tw.client_idx].fd >= 0) self.drainClientLines(tw.client_idx);
        }
    }
    fn pumpThumbQueue(self: *Daemon, now: u64) void {
        var wi: usize = 0;
        while (wi < self.thumb_waiters.items.len) {
            const tw = &self.thumb_waiters.items[wi];
            if (tw.client_idx >= MAX_CLIENTS or self.clients[tw.client_idx].fd < 0 or self.clients[tw.client_idx].gen != tw.client_gen) {
                _ = self.thumb_waiters.orderedRemove(wi);
            } else wi += 1;
        }
        for (&self.thumb_active) |*at| {
            if (at.pid > 0) continue;
            var picked_idx: ?usize = null;
            for (self.thumb_waiters.items, 0..) |*tw, idx| {
                var already_running = false;
                for (&self.thumb_active) |*other| {
                    if (other.pid > 0 and std.mem.eql(u8, other.cacheSlice(), tw.cacheSlice())) {
                        already_running = true;
                        break;
                    }
                }
                if (!already_running) {
                    picked_idx = idx;
                    break;
                }
            }
            const pi = picked_idx orelse break;
            var cache_copy: [4096]u8 = undefined;
            const cache_len = pg.copyToBuf(&cache_copy, self.thumb_waiters.items[pi].cacheSlice());
            const cache_slice = cache_copy[0..cache_len];
            if (thumb.readPngCached(self.gpa, cache_slice)) |hit| {
                defer self.gpa.free(hit.png_b64);
                self.completeThumbWaiters(cache_slice, hit);
                continue;
            }
            pg.mkdirAll(self.thumb_dir) catch {};
            self.thumb_seq +%= 1;
            var tmp_buf: [4096]u8 = undefined;
            const tmp_z = pg.fmtZ(&tmp_buf, "{s}.tmp.{d}.{d}", .{ cache_slice, linux.getpid(), self.thumb_seq }) catch {
                self.completeThumbWaiters(cache_slice, null);
                continue;
            };
            const tw = &self.thumb_waiters.items[pi];
            const pid = thumb.spawnFfmpegThumbAsync(tw.canonSlice(), tmp_z, tw.mw, tw.mh, tw.at_ms) catch {
                self.completeThumbWaiters(cache_slice, null);
                continue;
            };
            at.pid = pid;
            at.started_ns = now;
            at.cache_len = pg.copyToBuf(&at.cache_buf, cache_slice);
            at.tmp_len = pg.copyToBuf(&at.tmp_buf, tmp_z);
        }
        var active_cnt: usize = 0;
        for (&self.thumb_active) |*at| {
            if (at.pid > 0) active_cnt += 1;
        }
        if (active_cnt > 0) {
            loop.timerArmOnceMs(self.thumb_tfd, 25);
        } else {
            loop.timerDisarm(self.thumb_tfd);
            if (self.thumb_waiters.items.len == 0) self.thumb_waiters.clearAndFree(self.gpa);
        }
    }
    fn pollThumbQueue(self: *Daemon, now: u64) void {
        for (&self.thumb_active) |*at| {
            if (at.pid <= 0) continue;
            var status: i32 = 0;
            const wrc = linux.waitpid(at.pid, &status, linux.W.NOHANG);
            const done = (linux.errno(wrc) == .SUCCESS and wrc > 0);
            const timed_out = !done and (now -| at.started_ns >= 10 * std.time.ns_per_s);
            if (!done and !timed_out) continue;
            if (timed_out) {
                _ = linux.kill(-at.pid, linux.SIG.KILL);
                _ = linux.waitpid(at.pid, &status, 0);
            }
            at.pid = -1;
            var cache_buf: [4096]u8 = undefined;
            var tmp_buf: [4096]u8 = undefined;
            const cache_z = pg.toZ(&cache_buf, at.cacheSlice()) catch null;
            const tmp_z = pg.toZ(&tmp_buf, at.tmpSlice()) catch null;
            const ustat: u32 = @bitCast(status);
            const ok = done and linux.W.IFEXITED(ustat) and linux.W.EXITSTATUS(ustat) == 0;
            var result: ?thumb.ThumbResult = null;
            if (ok and cache_z != null and tmp_z != null and linux.errno(linux.rename(tmp_z.?.ptr, cache_z.?.ptr)) == .SUCCESS) {
                if (thumb.readPngCached(self.gpa, cache_z.?)) |res| {
                    result = .{ .width = res.width, .height = res.height, .png_b64 = res.png_b64, .cache_hit = false };
                }
            } else if (tmp_z) |tz| {
                _ = linux.unlink(tz.ptr);
            }
            defer if (result) |r| self.gpa.free(r.png_b64);
            self.completeThumbWaiters(at.cacheSlice(), result);
        }
        self.pumpThumbQueue(now);
    }
    fn reloadConfig(self: *Daemon) !void {
        var next = try cfg.Config.loadFile(self.gpa, self.config_path);
        errdefer next.deinit(self.gpa);
        try next.validate();
        const decode_changed = !std.mem.eql(u8, self.config.hardware_decode, next.hardware_decode) or
            !std.mem.eql(u8, self.config.preferred_decoder, next.preferred_decoder) or
            !std.mem.eql(u8, self.config.video_vaapi, next.video_vaapi) or
            !std.mem.eql(u8, self.config.video_dmabuf_rgb, next.video_dmabuf_rgb) or
            !std.mem.eql(u8, self.config.hdr_tonemap, next.hdr_tonemap) or
            self.config.hdr_peak_nits != next.hdr_peak_nits or
            !std.mem.eql(u8, self.config.transcode_encoder, next.transcode_encoder);
        if (decode_changed) {
            for (self.channels.items) |*ch| if (ch.kind == .video) {
                if (ch.decoder) |*old| old.deinit();
                ch.decoder = null;
            };
        }
        self.config.deinit(self.gpa);
        self.config = next;
        if (self.wl) |host| {
            host.vsync_enabled = self.config.vsync;
            host.setLayer(self.config.display_layer);
        }
        for (self.channels.items) |*ch| self.syncChannelInput(ch);
        if (decode_changed) self.reopenVideoChannelsForSettings() else self.syncVaRuntimeFromConfig();
        for (self.channels.items) |*ch| {
            if (self.config.findOutput(ch.outputName())) |oc| {
                ch.transform = oc.toTransform();
                if (ch.wl_out) |wo| {
                    wo.transform = ch.transform;
                    if (self.wl) |w| w.applyGeometry(wo);
                }
                if (ch.drm_out) |dout| dout.transform = ch.transform;
            }
        }
        self.startAsyncScan(null, "") catch {
            self.lib.scanAllFiltered(self.gpa, &self.config, self.va.caps, self.removed_sources.items, self.hidden_media.items) catch {};
        };
        self.applyPolicyState();
        self.broadcastStateChanged();
    }
    fn acceptClients(self: *Daemon, now: u64) void {
        while (true) {
            const rc = linux.accept4(self.listen_fd, null, null, linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK);
            const e = linux.errno(rc);
            if (e == .AGAIN) break;
            if (e != .SUCCESS) break;
            const cfd: i32 = @intCast(rc);
            if (!ipc.authorizePeer(cfd, ipc.currentUid(), self.socket_gid)) {
                _ = linux.close(cfd);
                continue;
            }
            var slot: ?usize = null;
            for (&self.clients, 0..) |*cl, idx| {
                if (cl.fd < 0) {
                    slot = idx;
                    break;
                }
            }
            if (slot == null) {
                var w: std.Io.Writer.Allocating = .init(self.gpa);
                defer w.deinit();
                proto.writeErrorResp(&w.writer, "", "SERVER_BUSY", "too many connections") catch {};
                _ = linux.write(cfd, w.written().ptr, w.written().len);
                _ = linux.close(cfd);
                continue;
            }
            const idx = slot.?;
            self.clients[idx].fd = cfd;
            self.clients[idx].gen = self.next_client_gen;
            self.next_client_gen +%= 1;
            self.clients[idx].last_active_ns = now;
            self.lp.add(cfd, linux.EPOLL.IN, TAG_CLIENT_BASE + idx) catch {
                _ = linux.close(cfd);
                self.clients[idx].fd = -1;
            };
        }
    }
    fn reapIdleClients(self: *Daemon, now: u64) void {
        const timeout_ns: u64 = 30 * std.time.ns_per_s;
        for (&self.clients) |*cl| {
            if (cl.fd >= 0 and !cl.subscribed and now -| cl.last_active_ns > timeout_ns) {
                cl.close(self.gpa, &self.lp);
            }
        }
    }
    fn handleClientEvent(self: *Daemon, idx: usize, ev: u32, now: u64) void {
        var cl = &self.clients[idx];
        if (cl.fd < 0) return;
        if ((ev & (linux.EPOLL.ERR | linux.EPOLL.HUP)) != 0) {
            cl.close(self.gpa, &self.lp);
            return;
        }
        if ((ev & linux.EPOLL.OUT) != 0) {
            self.flushClient(idx);
            if (cl.fd < 0) return;
        }
        if ((ev & linux.EPOLL.IN) != 0) {
            while (true) {
                cl.in_buf.ensureUnusedCapacity(self.gpa, 4096) catch {
                    cl.close(self.gpa, &self.lp);
                    return;
                };
                const dst = cl.in_buf.unusedCapacitySlice()[0..4096];
                const n = linux.read(cl.fd, dst.ptr, dst.len);
                const e = linux.errno(n);
                if (e == .AGAIN) break;
                if (e != .SUCCESS or n == 0) {
                    cl.close(self.gpa, &self.lp);
                    return;
                }
                cl.in_buf.items.len += n;
                if (cl.in_buf.items.len - cl.in_off > proto.MAX_MESSAGE_BYTES) {
                    var eb: std.Io.Writer.Allocating = .init(self.gpa);
                    defer eb.deinit();
                    proto.writeErrorResp(&eb.writer, "", "MESSAGE_TOO_LARGE", "message exceeds 1 MiB") catch {};
                    _ = linux.write(cl.fd, eb.written().ptr, eb.written().len);
                    cl.close(self.gpa, &self.lp);
                    return;
                }
                cl.last_active_ns = now;
            }
            self.drainClientLines(idx);
        }
    }
    fn drainClientLines(self: *Daemon, idx: usize) void {
        const cl = &self.clients[idx];
        if (cl.fd < 0) return;
        while (!self.clients[idx].waiting_scan and !self.clients[idx].waiting_thumb) {
            const nl = std.mem.indexOfScalarPos(u8, cl.in_buf.items, cl.in_off, '\n') orelse break;
            const line = cl.in_buf.items[cl.in_off..nl];
            cl.in_off = nl + 1;
            self.dispatchRpc(idx, line);
            if (self.clients[idx].fd < 0) return;
        }
        if (cl.in_off >= cl.in_buf.items.len) {
            cl.in_buf.clearRetainingCapacity();
            cl.in_off = 0;
        }
    }
    fn flushClient(self: *Daemon, idx: usize) void {
        var cl = &self.clients[idx];
        if (cl.fd < 0) return;
        const ob = if (cl.out_buf) |*b| b else return;
        const written = ob.written();
        while (cl.out_off < written.len) {
            const slice = written[cl.out_off..];
            const n = linux.write(cl.fd, slice.ptr, slice.len);
            const e = linux.errno(n);
            if (e == .AGAIN) {
                self.lp.modify(cl.fd, linux.EPOLL.IN | linux.EPOLL.OUT, TAG_CLIENT_BASE + idx) catch {};
                return;
            }
            if (e != .SUCCESS or n == 0) {
                cl.close(self.gpa, &self.lp);
                return;
            }
            cl.out_off += n;
        }
        ob.clearRetainingCapacity();
        cl.out_off = 0;
        self.lp.modify(cl.fd, linux.EPOLL.IN, TAG_CLIENT_BASE + idx) catch {};
    }
    fn hasSubscribers(self: *const Daemon) bool {
        for (&self.clients) |*cl| {
            if (cl.fd >= 0 and cl.subscribed) return true;
        }
        return false;
    }
    fn broadcastEvent(self: *Daemon, name: []const u8, data_json: []const u8) void {
        for (&self.clients, 0..) |*cl, idx| {
            if (cl.fd >= 0 and cl.subscribed) {
                const ob = cl.ensureOut(self.gpa);
                if (ob.written().len < 256 * 1024) {
                    proto.writeEvent(&ob.writer, name, data_json) catch {
                        cl.close(self.gpa, &self.lp);
                        continue;
                    };
                    self.flushClient(idx);
                }
            }
        }
    }
    fn broadcastStateChanged(self: *Daemon) void {
        if (!self.hasSubscribers()) return;
        const primary: ?*const Channel = if (self.channels.items.len > 0) &self.channels.items[0] else null;
        var buf: [256]u8 = undefined;
        const extra = std.fmt.bufPrint(&buf, "\"state\":\"{s}\",\"paused\":{},\"channels\":{d}", .{
            if (primary) |p| p.stateName() else "Idle",
            if (primary) |p| p.isPaused() else false,
            self.channels.items.len,
        }) catch return;
        self.broadcastEvent("STATE_CHANGED", extra);
    }
    fn broadcastOutputChanged(self: *Daemon) void {
        if (!self.hasSubscribers()) return;
        var buf: [64]u8 = undefined;
        const extra = std.fmt.bufPrint(&buf, "\"outputs\":{d}", .{self.channels.items.len}) catch return;
        self.broadcastEvent("OUTPUT_CHANGED", extra);
    }
    fn broadcastScanFinished(self: *Daemon) void {
        if (!self.hasSubscribers()) return;
        var buf: [160]u8 = undefined;
        const extra = std.fmt.bufPrint(&buf, "\"scan_id\":{d},\"found\":{d},\"truncated\":{},\"done\":true", .{
            self.lib.scan_id, self.lib.items.items.len, self.lib.truncated,
        }) catch return;
        self.broadcastEvent("SCAN_FINISHED", extra);
    }
    fn broadcastMediaChanged(self: *Daemon, out_name: []const u8, media_path: []const u8, kind_s: []const u8) void {
        if (!self.hasSubscribers()) return;
        var ab: std.Io.Writer.Allocating = .init(self.gpa);
        defer ab.deinit();
        const w = &ab.writer;
        jKv(w, "\"output\":", out_name) catch return;
        jKv(w, ",\"media\":", media_path) catch return;
        jKv(w, ",\"kind\":", kind_s) catch return;
        self.broadcastEvent("MEDIA_CHANGED", ab.written());
    }
    fn broadcastMediaPrepared(self: *Daemon, source_path: []const u8, cache_path: []const u8) void {
        if (!self.hasSubscribers()) return;
        var ab: std.Io.Writer.Allocating = .init(self.gpa);
        defer ab.deinit();
        const w = &ab.writer;
        jKv(w, "\"media\":", source_path) catch return;
        jKv(w, ",\"cache_path\":", cache_path) catch return;
        self.broadcastEvent("MEDIA_PREPARED", ab.written());
    }
    fn broadcastError(self: *Daemon, media_path: []const u8, message: []const u8) void {
        if (!self.hasSubscribers()) return;
        var ab: std.Io.Writer.Allocating = .init(self.gpa);
        defer ab.deinit();
        const w = &ab.writer;
        jKv(w, "\"media\":", media_path) catch return;
        jKv(w, ",\"message\":", message) catch return;
        self.broadcastEvent("ERROR", ab.written());
    }
    fn broadcastWallpaperApplied(self: *Daemon, out_name: []const u8, media_path: []const u8) void {
        if (!self.hasSubscribers()) return;
        var ab: std.Io.Writer.Allocating = .init(self.gpa);
        defer ab.deinit();
        const w = &ab.writer;
        w.writeAll("\"ok\":true") catch return;
        jKv(w, ",\"output\":", out_name) catch return;
        jKv(w, ",\"media\":", media_path) catch return;
        self.broadcastEvent("WALLPAPER_APPLIED", ab.written());
    }
    fn dispatchRpc(self: *Daemon, idx: usize, line: []const u8) void {
        var cl = &self.clients[idx];
        if (cl.fd < 0) return;
        const ob = cl.ensureOut(self.gpa);
        const w = &ob.writer;
        const mark = ob.written().len;
        const parsed = std.json.parseFromSlice(std.json.Value, self.gpa, line, .{}) catch {
            proto.writeErrorResp(w, "", "INVALID_MESSAGE", "invalid JSON") catch {};
            self.flushClient(idx);
            return;
        };
        defer parsed.deinit();
        if (parsed.value != .object) {
            proto.writeErrorResp(w, "", "INVALID_MESSAGE", "request must be object") catch {};
            self.flushClient(idx);
            return;
        }
        const obj = parsed.value.object;
        const id = if (obj.get("id")) |v| if (v == .string) v.string else "" else "";
        if (ju.getOptInt(obj, "v")) |ver| {
            if (ver != proto.PROTOCOL_VERSION) {
                proto.writeErrorResp(w, id, "UNSUPPORTED_VERSION", "unsupported protocol version") catch {};
                self.flushClient(idx);
                return;
            }
        }
        const mname = if (obj.get("method")) |v| if (v == .string) v.string else "" else "";
        const params = if (obj.get("params")) |v| if (v == .object) v.object else std.json.ObjectMap.empty else std.json.ObjectMap.empty;
        const method = proto.Method.fromWire(mname) orelse {
            proto.writeErrorResp(w, id, "UNSUPPORTED_METHOD", "unknown method") catch {};
            self.flushClient(idx);
            return;
        };
        if (method.isUnimplementedContract()) {
            proto.writeErrorResp(w, id, "UNSUPPORTED_METHOD", "not implemented") catch {};
            self.flushClient(idx);
            return;
        }
        self.handleMethod(idx, method, id, params, w) catch |err| {
            self.clients[idx].waiting_scan = false;
            self.clients[idx].waiting_thumb = false;
            ob.writer.end = mark;
            proto.writeErrorResp(w, id, "INTERNAL", @errorName(err)) catch {};
        };
        if (!self.clients[idx].waiting_scan and !self.clients[idx].waiting_thumb) self.flushClient(idx);
    }
    fn handleMethod(
        self: *Daemon,
        idx: usize,
        method: proto.Method,
        id: []const u8,
        params: std.json.ObjectMap,
        w: *std.Io.Writer,
    ) !void {
        switch (method) {
            .status => try self.writeStatus(id, w),
            .outputs => try self.writeOutputs(id, w),
            .get_metrics => try self.writeMetrics(id, w),
            .subscribe => {
                self.clients[idx].subscribed = true;
                try proto.writeAcceptedResp(w, id);
            },
            .pause => {
                const now = loop.monoNs();
                if (ju.getOptStr(params, "output")) |t| {
                    const ch = self.findChannel(t) orelse return proto.writeErrorResp(w, id, "UNKNOWN_OUTPUT", "output not found");
                    if (!ch.isPaused()) ch.paused_since_ns = now;
                    ch.manual_paused = true;
                    ch.pause_reason = "user";
                } else {
                    for (self.channels.items) |*ch| {
                        if (!ch.isPaused()) ch.paused_since_ns = now;
                        ch.manual_paused = true;
                        ch.pause_reason = "user";
                    }
                }
                for (self.channels.items) |*ch| {
                    ch.syncSidecarPause();
                    self.syncChannelInput(ch);
                }
                self.broadcastStateChanged();
                try proto.writeAcceptedResp(w, id);
            },
            .resume_play => {
                if (ju.getOptStr(params, "output")) |t| {
                    const ch = self.findChannel(t) orelse return proto.writeErrorResp(w, id, "UNKNOWN_OUTPUT", "output not found");
                    ch.manual_paused = false;
                    ch.pause_reason = if (ch.policy_paused) ch.pause_reason else null;
                    if (!ch.isPaused()) ch.paused_since_ns = 0;
                } else {
                    for (self.channels.items) |*ch| {
                        ch.manual_paused = false;
                        ch.pause_reason = if (ch.policy_paused) ch.pause_reason else null;
                        if (!ch.isPaused()) ch.paused_since_ns = 0;
                    }
                }
                self.maybeResumeUnloadedChannels();
                for (self.channels.items) |*ch| {
                    ch.syncSidecarPause();
                    self.syncChannelInput(ch);
                }
                self.broadcastStateChanged();
                try proto.writeAcceptedResp(w, id);
            },
            .set_pinned => {
                const pinned = ju.getOptBool(params, "pinned") orelse ju.getOptBool(params, "pin") orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "missing pinned");
                const ch = self.findChannel(ju.getOptStr(params, "output")) orelse return proto.writeErrorResp(w, id, "UNKNOWN_OUTPUT", "output not found");
                if (pinned and ch.mediaPath() == null) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "no active media to pin");
                ch.pinned = pinned;
                self.saveState();
                self.broadcastStateChanged();
                try proto.writeOkBegin(w, id);
                try w.print("{{\"pinned\":{},\"output\":", .{ch.pinned});
                try cfg.writeJsonStr(w, ch.outputName());
                try w.writeByte('}');
                try proto.writeOkEnd(w);
            },
            .next => {
                const ch = self.findChannel(ju.getOptStr(params, "output")) orelse return proto.writeErrorResp(w, id, "UNKNOWN_OUTPUT", "output not found");
                self.advanceChannel(ch);
                try proto.writeAcceptedResp(w, id);
            },
            .set_wallpaper => {
                const path = ju.getOptStr(params, "path") orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "missing path");
                const ch = self.findChannel(ju.getOptStr(params, "output")) orelse return proto.writeErrorResp(w, id, "UNKNOWN_OUTPUT", "output not found");
                if (ju.getOptStr(params, "fit")) |fs| {
                    ch.transform.fit = cfg.FitMode.parse(fs) orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid fit");
                }
                if (ju.getOptFloat(params, "zoom")) |z| {
                    if (!(z > 0.0 and z <= cfg.MAX_ZOOM)) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "zoom out of range");
                    ch.transform.zoom = z;
                }
                if (ju.getOptFloat(params, "offset_x")) |v| ch.transform.offset_x = v;
                if (ju.getOptFloat(params, "offset_y")) |v| ch.transform.offset_y = v;
                if (params.get("rotation") != null) {
                    ch.transform.rotation = parseOptRotation(params, "rotation") orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid rotation");
                }
                if (ju.getOptFloat(params, "brightness")) |b| {
                    if (!(b >= cfg.MIN_BRIGHTNESS and b <= cfg.MAX_BRIGHTNESS)) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "brightness out of range");
                    ch.transform.brightness = b;
                }
                if (ju.getOptStr(params, "paper_filter")) |pf| {
                    ch.transform.paper_filter = cfg.PaperFilter.parse(pf) orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid paper_filter");
                }
                if (ju.getOptFloat(params, "filter_intensity")) |v| {
                    if (!(v >= 0.0 and v <= 1.0)) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "filter_intensity out of range");
                    ch.transform.filter_intensity = v;
                }
                if (ju.getOptStr(params, "layer")) |ls| {
                    const nl = cfg.matchOneOf(ls, &.{ "bottom", "background" }) orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid layer");
                    self.config.display_layer = nl;
                    if (self.wl) |host| host.setLayer(nl);
                    self.syncChannelInput(ch);
                }
                const pin_opt = ju.getOptBool(params, "pin") orelse ju.getOptBool(params, "pinned");
                ch.three_fail_streak = 0;
                self.setChannelMedia(ch, path, pin_opt) catch |err| {
                    if (err == error.NeedsPreparation) {
                        return proto.writeErrorRespDetail(w, id, "NEEDS_PREPARATION", "NEEDS_PREPARATION", "media needs preparation");
                    }
                    const code = switch (err) {
                        error.OutsideAllowedRoots => "PERMISSION_DENIED",
                        error.PathNotFound => "FILE_UNAVAILABLE",
                        error.UnsupportedMedia => "UNSUPPORTED_CODEC",
                        else => "INVALID_PARAMS",
                    };
                    return proto.writeErrorRespDetail(w, id, code, if (err == error.PathNotFound) "NOT_FOUND" else null, @errorName(err));
                };
                self.broadcastWallpaperApplied(ch.outputName(), ch.mediaPath() orelse path);
                try proto.writeOkBegin(w, id);
                try w.writeAll("{\"accepted\":true,\"request_id\":");
                try cfg.writeJsonStr(w, id);
                try w.writeByte('}');
                try proto.writeOkEnd(w);
            },
            .set_static_wallpaper => {
                const path = ju.getOptStr(params, "path") orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "missing path");
                var canon_buf: [4096]u8 = undefined;
                const canon = self.checkPathBuf(&canon_buf, path) catch |err| return proto.writeErrorResp(w, id, if (err == error.OutsideAllowedRoots) "PERMISSION_DENIED" else "FILE_UNAVAILABLE", @errorName(err));
                if (pg.classifyPath(canon) != .image) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "static wallpaper must be an image");
                const already = if (self.staticWallpaper()) |sw| std.mem.eql(u8, sw, canon) else false;
                if (!already) {
                    for (self.channels.items) |*ch| self.setChannelMedia(ch, canon, null) catch {};
                    self.setStaticWallpaper(canon);
                }
                try proto.writeOkBegin(w, id);
                try w.writeAll("{\"accepted\":true,\"path\":");
                try cfg.writeJsonStr(w, canon);
                try w.print(",\"already_active\":{}}}", .{already});
                try proto.writeOkEnd(w);
            },
            .clear_static_wallpaper => {
                const had = self.static_wp_len > 0;
                self.static_wp_len = 0;
                var advanced = false;
                if (had and self.lib.items.items.len > 0) {
                    for (self.channels.items) |*ch| {
                        if (!ch.isPaused()) {
                            self.advanceChannel(ch);
                            advanced = true;
                        }
                    }
                }
                try proto.writeOkBegin(w, id);
                try w.print("{{\"accepted\":true,\"had_static_wallpaper\":{},\"advanced\":{}}}", .{ had, advanced });
                try proto.writeOkEnd(w);
            },
            .set_output_transform => {
                if (ju.getOptStr(params, "fit")) |fs| if (cfg.FitMode.parse(fs) == null) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid fit");
                if (ju.getOptFloat(params, "zoom")) |z| if (!(z > 0.0 and z <= cfg.MAX_ZOOM)) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "zoom out of range");
                if (params.get("rotation") != null and parseOptRotation(params, "rotation") == null) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid rotation");
                if (ju.getOptFloat(params, "brightness")) |b| if (!(b >= cfg.MIN_BRIGHTNESS and b <= cfg.MAX_BRIGHTNESS)) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "brightness out of range");
                if (ju.getOptStr(params, "paper_filter")) |pf| if (cfg.PaperFilter.parse(pf) == null) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid paper_filter");
                if (ju.getOptFloat(params, "filter_intensity")) |v| if (!(v >= 0.0 and v <= 1.0)) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "filter_intensity out of range");
                const out_name = ju.getOptStr(params, "output");
                const applyOne = struct {
                    fn f(d: *Daemon, ch: *Channel, ps: std.json.ObjectMap) void {
                        if (ju.getOptStr(ps, "fit")) |fs| if (cfg.FitMode.parse(fs)) |fm| {
                            ch.transform.fit = fm;
                        };
                        if (ju.getOptFloat(ps, "zoom")) |z| ch.transform.zoom = z;
                        if (ju.getOptFloat(ps, "offset_x")) |v| ch.transform.offset_x = v;
                        if (ju.getOptFloat(ps, "offset_y")) |v| ch.transform.offset_y = v;
                        if (parseOptRotation(ps, "rotation")) |r| ch.transform.rotation = r;
                        if (ju.getOptFloat(ps, "brightness")) |b| ch.transform.brightness = b;
                        const paper_changed = ps.get("paper_filter") != null or ps.get("filter_intensity") != null;
                        if (ju.getOptStr(ps, "paper_filter")) |pf| if (cfg.PaperFilter.parse(pf)) |v| {
                            ch.transform.paper_filter = v;
                        };
                        if (ju.getOptFloat(ps, "filter_intensity")) |v| ch.transform.filter_intensity = std.math.clamp(v, 0.0, 1.0);
                        if (ch.wl_out) |wo| {
                            wo.transform = ch.transform;
                            if (d.wl) |host| host.applyGeometry(wo);
                        }
                        if (ch.drm_out) |dout| {
                            dout.transform = ch.transform;
                            if (ch.kind == .image) if (ch.mediaPath()) |p| {
                                d.setChannelMedia(ch, p, null) catch {};
                            };
                        }
                        if (paper_changed and ch.kind == .image and ch.drm_out == null) {
                            if (ch.mediaPath()) |p| d.setChannelMedia(ch, p, null) catch {};
                        }
                        if (d.config.upsertOutput(d.gpa, ch.outputName())) |oc| {
                            oc.fit = ch.transform.fit;
                            oc.zoom = ch.transform.zoom;
                            oc.offset_x = ch.transform.offset_x;
                            oc.offset_y = ch.transform.offset_y;
                            oc.rotation = ch.transform.rotation;
                            oc.brightness = ch.transform.brightness;
                            oc.paper_filter = ch.transform.paper_filter;
                            oc.filter_intensity = ch.transform.filter_intensity;
                        } else |_| {}
                    }
                }.f;
                if (out_name) |t| {
                    const ch = self.findChannel(t) orelse return proto.writeErrorResp(w, id, "UNKNOWN_OUTPUT", "output not found");
                    applyOne(self, ch, params);
                } else {
                    for (self.channels.items) |*ch| applyOne(self, ch, params);
                }
                self.saveState();
                self.config.saveAtomic(self.gpa, self.config_path) catch {};
                self.broadcastStateChanged();
                try proto.writeAcceptedResp(w, id);
            },
            .transition => {
                if (ju.getOptStr(params, "effect")) |eff| {
                    self.config.transition_effect = cfg.matchOneOf(eff, &.{ "none", "fade", "slide", "wipe", "circle", "random" }) orelse
                        return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid effect");
                }
                if (ju.getOptInt(params, "duration_ms")) |d| {
                    if (d < 0 or d > cfg.MAX_TRANSITION_DURATION_MS) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "duration_ms out of range");
                    self.config.transition_duration_ms = @intCast(d);
                }
                if (ju.getOptStr(params, "easing")) |e| {
                    self.config.transition_easing = cfg.matchOneOf(e, &.{ "linear", "ease-in", "ease-out", "ease-in-out" }) orelse
                        return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid easing");
                }
                if (ju.getOptStr(params, "direction")) |dir| {
                    self.config.transition_direction = cfg.matchOneOf(dir, &.{ "left", "right", "up", "down" }) orelse
                        return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid direction");
                }
                self.config.transition_enabled = ju.getOptBool(params, "enabled") orelse !std.mem.eql(u8, self.config.transition_effect, "none");
                self.config.saveAtomic(self.gpa, self.config_path) catch {};
                self.broadcastStateChanged();
                try proto.writeAcceptedResp(w, id);
            },
            .reload => {
                self.reloadConfig() catch |err| return proto.writeErrorResp(w, id, "INVALID_PARAMS", @errorName(err));
                try proto.writeAcceptedResp(w, id);
            },
            .rescan_library => {
                const sw = ScanWaiter.init(idx, self.clients[idx].gen, id, .rescan, "", false, false, false);
                try self.startAsyncScan(sw, "");
            },
            .scan_source => {
                const sid = ju.getOptStr(params, "source_id") orelse "";
                const full = (ju.getOptBool(params, "full") orelse false) or sid.len == 0;
                if (!full) {
                    var merged = try self.config.mergedSources(self.gpa);
                    defer merged.deinit(self.gpa);
                    var found_src = false;
                    for (merged.items()) |s| {
                        var masked = false;
                        for (self.removed_sources.items) |rm| if (std.mem.eql(u8, rm, s.path)) {
                            masked = true;
                            break;
                        };
                        if (masked) continue;
                        if (std.mem.eql(u8, s.id, sid) or std.mem.eql(u8, s.path, sid)) {
                            found_src = true;
                            break;
                        }
                    }
                    if (!found_src) return proto.writeErrorRespDetail(w, id, "FILE_UNAVAILABLE", "NOT_FOUND", "source not found");
                }
                const sw = ScanWaiter.init(idx, self.clients[idx].gen, id, .scan_source, "", false, false, false);
                try self.startAsyncScan(sw, if (full) "" else sid);
            },
            .list_sources => try self.writeSources(id, w),
            .add_source => {
                const path = ju.getOptStr(params, "path") orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "missing path");
                if (path.len == 0 or path[0] != '/' or hasDotDotSeg(path)) {
                    return proto.writeErrorResp(w, id, "INVALID_PARAMS", "source path must be absolute without '..'");
                }
                const kind = cfg.matchOneOf(ju.getOptStr(params, "kind") orelse "image", &.{ "image", "video", "all", "mixed" }) orelse "all";
                const rec = ju.getOptBool(params, "recursive") orelse true;
                if (!pg.isDir(path)) return proto.writeErrorRespDetail(w, id, "FILE_UNAVAILABLE", "NOT_FOUND", "directory not found");
                var cbuf: [4096]u8 = undefined;
                const canon = pg.canonicalizeBuf(&cbuf, path) catch return proto.writeErrorRespDetail(w, id, "FILE_UNAVAILABLE", "NOT_FOUND", "path not found");
                if (pg.isWithinRoot(canon, "/proc") or pg.isWithinRoot(canon, "/sys") or pg.isWithinRoot(canon, "/dev")) {
                    return proto.writeErrorResp(w, id, "PERMISSION_DENIED", "virtual filesystem path rejected");
                }
                if (self.persona == .system) {
                    var ok_root = false;
                    var rbuf: [4096]u8 = undefined;
                    if (self.config.library_root) |lr| {
                        const clr = pg.canonicalizeBuf(&rbuf, lr) catch lr;
                        if (pg.isWithinRoot(canon, clr)) ok_root = true;
                    }
                    for (self.config.allowed_roots.items) |ar| {
                        const car = pg.canonicalizeBuf(&rbuf, ar) catch ar;
                        if (pg.isWithinRoot(canon, car)) ok_root = true;
                    }
                    if (!ok_root) return proto.writeErrorResp(w, id, "PERMISSION_DENIED", "source outside allowed roots");
                }
                var ri: usize = 0;
                while (ri < self.removed_sources.items.len) {
                    if (std.mem.eql(u8, self.removed_sources.items[ri], canon)) {
                        _ = self.removed_sources.orderedRemove(ri);
                    } else ri += 1;
                }
                if (self.unhideUnderDir(canon)) self.saveState();
                var created = true;
                for (self.config.sources.items) |s| if (std.mem.eql(u8, s.path, canon)) {
                    created = false;
                    break;
                };
                if (created) {
                    const stored = try self.config.intern(canon);
                    try self.config.sources.append(self.gpa, .{
                        .id = stored,
                        .path = stored,
                        .kind = kind,
                        .recursive = rec,
                    });
                }
                const sw = ScanWaiter.init(idx, self.clients[idx].gen, id, .add_source, canon, created, false, false);
                try self.startAsyncScan(sw, "");
            },
            .remove_source => {
                const sid = ju.getOptStr(params, "source_id") orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "missing source_id");
                var matched = false;
                var i: usize = 0;
                while (i < self.config.sources.items.len) {
                    if (std.mem.eql(u8, self.config.sources.items[i].id, sid) or std.mem.eql(u8, self.config.sources.items[i].path, sid)) {
                        self.lib.removeBySource(self.config.sources.items[i].path);
                        _ = self.config.sources.orderedRemove(i);
                        matched = true;
                    } else i += 1;
                }
                var merged = try self.config.mergedSources(self.gpa);
                defer merged.deinit(self.gpa);
                for (merged.items()) |s| {
                    if (std.mem.eql(u8, s.id, sid) or std.mem.eql(u8, s.path, sid)) {
                        const stored = try pg.fmtInto(self.path_arena.allocator(), "{s}", .{s.path});
                        try self.removed_sources.append(self.gpa, stored);
                        self.lib.removeBySource(s.path);
                        matched = true;
                    }
                }
                if (!matched) return proto.writeErrorRespDetail(w, id, "FILE_UNAVAILABLE", "NOT_FOUND", "source not found");
                self.broadcastScanFinished();
                try proto.writeAcceptedResp(w, id);
            },
            .list_media => try self.writeListMedia(id, params, w),
            .get_media => {
                const mid = ju.getOptStr(params, "id") orelse ju.getOptStr(params, "path") orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "missing id");
                const ent = self.lib.findById(mid) orelse return proto.writeErrorRespDetail(w, id, "FILE_UNAVAILABLE", "NOT_FOUND", "media not found");
                try proto.writeOkBegin(w, id);
                try w.writeAll("{\"item\":");
                try writeMediaEntry(w, ent);
                try w.print(",\"compat\":{{\"state\":\"{s}\"}}}}", .{ent.compat});
                try proto.writeOkEnd(w);
            },
            .delete_media => {
                const mid = ju.getOptStr(params, "path") orelse ju.getOptStr(params, "id") orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "missing path");
                var cbuf: [4096]u8 = undefined;
                const canon = pg.canonicalizeBuf(&cbuf, mid) catch mid;
                const removed = self.lib.removeById(self.gpa, mid) or (!std.mem.eql(u8, canon, mid) and self.lib.removeById(self.gpa, canon));
                self.addHiddenMedia(canon);
                for (self.config.playlists.items) |*pl| {
                    var pi: usize = 0;
                    while (pi < pl.entries.items.len) {
                        if (std.mem.eql(u8, pl.entries.items[pi], mid) or std.mem.eql(u8, pl.entries.items[pi], canon)) {
                            _ = pl.entries.orderedRemove(pi);
                        } else pi += 1;
                    }
                }
                var switched: std.ArrayList([]const u8) = .empty;
                defer switched.deinit(self.gpa);
                for (self.channels.items) |*ch| {
                    if (ch.mediaPath()) |mp| if (std.mem.eql(u8, mp, mid) or std.mem.eql(u8, mp, canon)) {
                        self.advanceChannel(ch);
                        switched.append(self.gpa, ch.outputName()) catch {};
                    };
                }
                self.saveState();
                try proto.writeOkBegin(w, id);
                try w.print("{{\"removed\":{},\"removed_count\":{d},\"switched_outputs\":[", .{ removed, @intFromBool(removed) });
                for (switched.items, 0..) |o, oi| {
                    if (oi > 0) try w.writeByte(',');
                    try cfg.writeJsonStr(w, o);
                }
                try w.writeAll("]}");
                try proto.writeOkEnd(w);
            },
            .get_thumbnail => {
                const mid = ju.getOptStr(params, "id") orelse ju.getOptStr(params, "path") orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "missing id");
                const mw: u32 = @intCast(std.math.clamp(ju.getOptInt(params, "max_width") orelse 320, 16, 1920));
                const mh: u32 = @intCast(std.math.clamp(ju.getOptInt(params, "max_height") orelse 200, 16, 1080));
                const at_ms: u64 = @intCast(@max(0, ju.getOptInt(params, "at_ms") orelse 0));
                var cbuf: [4096]u8 = undefined;
                const canon = self.checkPathBuf(&cbuf, mid) catch |err| {
                    return proto.writeErrorRespDetail(w, id, if (err == error.OutsideAllowedRoots) "PERMISSION_DENIED" else "FILE_UNAVAILABLE", "NOT_FOUND", "media not found");
                };
                const dims = thumb.clampDims(mw, mh);
                var cache_buf: [4096]u8 = undefined;
                const cache_z = thumb.cachePathForMedia(&cache_buf, self.thumb_dir, canon, dims.w, dims.h, at_ms) catch {
                    return proto.writeErrorResp(w, id, "INTERNAL", "thumbnail failed");
                };
                if (thumb.tryFastThumb(self.gpa, cache_z, canon, dims.w, dims.h, at_ms)) |th| {
                    defer self.gpa.free(th.png_b64);
                    try writeThumbResp(w, id, mid, th);
                    return;
                }
                if (self.thumb_waiters.items.len >= 32) {
                    return proto.writeErrorResp(w, id, "SERVER_BUSY", "thumbnail queue full");
                }
                const tw = ThumbWaiter.init(idx, self.clients[idx].gen, id, mid, canon, cache_z, dims.w, dims.h, at_ms);
                self.thumb_waiters.append(self.gpa, tw) catch {
                    return proto.writeErrorResp(w, id, "SERVER_BUSY", "thumbnail queue full");
                };
                self.clients[idx].waiting_thumb = true;
                self.pumpThumbQueue(loop.monoNs());
            },
            .prepare_media => {
                const mid = ju.getOptStr(params, "path") orelse ju.getOptStr(params, "id") orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "missing path");
                const force = ju.getOptBool(params, "force") orelse false;
                var cbuf: [4096]u8 = undefined;
                const canon = self.checkPathBuf(&cbuf, mid) catch |err| {
                    return proto.writeErrorRespDetail(w, id, if (err == error.OutsideAllowedRoots) "PERMISSION_DENIED" else "FILE_UNAVAILABLE", "NOT_FOUND", "media not found");
                };
                const kind = pg.classifyPath(canon) orelse return proto.writeErrorResp(w, id, "UNSUPPORTED_CODEC", "unsupported media");
                if (!force) {
                    if (self.transcoder.findJob(canon, &self.config)) |job| {
                        return writePrepareJobResp(w, id, job.state.wire(), job.progress, job.cache_path);
                    }
                    var tcbuf: [4096]u8 = undefined;
                    if (self.transcoder.readyCachePathBuf(&tcbuf, self.transcode_dir, canon, &self.config)) |cp| {
                        return writePrepareJobResp(w, id, "ready", 100, cp);
                    }
                }
                const entry_opt = self.lib.findById(canon);
                const need_tc = force or (kind == .video and blk: {
                    if (entry_opt) |e| break :blk std.mem.eql(u8, e.compat, "needs_conversion");
                    break :blk false;
                });
                if (!need_tc) {
                    return writePrepareJobResp(w, id, "ready", 100, canon);
                }
                const probe_opt: ?media.ProbeInfo = if (entry_opt) |e| e.probe else null;
                const job = try self.transcoder.findOrStart(self.gpa, self.transcode_dir, canon, probe_opt, &self.config, force);
                try writePrepareJobResp(w, id, job.state.wire(), job.progress, job.cache_path);
            },
            .list_playlists => try self.writePlaylists(id, w),
            .update_playlist => try self.handleUpdatePlaylist(id, params, w),
            .delete_playlist => {
                const pid = ju.getOptStr(params, "playlist_id") orelse ju.getOptStr(params, "id") orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "missing playlist_id");
                var removed = false;
                var i: usize = 0;
                while (i < self.config.playlists.items.len) {
                    if (std.mem.eql(u8, self.config.playlists.items[i].id, pid)) {
                        var old = self.config.playlists.orderedRemove(i);
                        old.deinit(self.gpa);
                        removed = true;
                    } else i += 1;
                }
                try self.config.saveAtomic(self.gpa, self.config_path);
                try proto.writeOkBegin(w, id);
                try w.print("{{\"removed\":{},\"playlist_id\":", .{removed});
                try cfg.writeJsonStr(w, pid);
                try w.writeAll(",\"rebuilt_outputs\":[]}");
                try proto.writeOkEnd(w);
            },
            .save_config => {
                self.pruneRemovedSources();
                try self.config.saveAtomic(self.gpa, self.config_path);
                var verify_cfg = try cfg.Config.loadFile(self.gpa, self.config_path);
                defer verify_cfg.deinit(self.gpa);
                try verify_cfg.validate();
                const saved_bytes: usize = if (pg.readFileAlloc(self.gpa, self.config_path, 1024 * 1024)) |b| blk: {
                    defer self.gpa.free(b);
                    break :blk b.len;
                } else |_| 0;
                var ms = try self.config.mergedSources(self.gpa);
                defer ms.deinit(self.gpa);
                try proto.writeOkBegin(w, id);
                try w.print("{{\"saved\":true,\"verified\":true,\"merged_sources\":{d},\"bytes\":{d},\"path\":", .{ ms.items().len, saved_bytes });
                try cfg.writeJsonStr(w, self.config_path);
                try w.writeByte('}');
                try proto.writeOkEnd(w);
            },
            .get_media_options => try self.writeMediaOptions(id, w),
            .set_media_options => {
                if (ju.getOptStr(params, "hdr_tonemap")) |s| {
                    self.config.hdr_tonemap = cfg.matchOneOf(s, &.{ "auto", "hable", "mobius", "reinhard", "none" }) orelse
                        return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid hdr_tonemap");
                }
                if (ju.getOptInt(params, "hdr_peak_nits")) |n| {
                    if (n < 100 or n > 10_000) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "hdr_peak_nits out of range");
                    self.config.hdr_peak_nits = @intCast(n);
                }
                if (ju.getOptStr(params, "transcode_encoder")) |s| {
                    self.config.transcode_encoder = cfg.matchOneOf(s, &.{ "auto", "gpu", "cpu" }) orelse
                        return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid transcode_encoder");
                }
                try self.writeMediaOptions(id, w);
            },
            .get_settings => try self.writeSettings(id, w),
            .set_settings => try self.handleSetSettings(id, params, w),
        }
    }
    fn pruneRemovedSources(self: *Daemon) void {
        if (self.removed_sources.items.len == 0) return;
        const pruneList = struct {
            fn f(list: *std.ArrayList([]const u8), rm: []const []const u8) void {
                var i: usize = 0;
                while (i < list.items.len) {
                    var hit = false;
                    for (rm) |r| if (std.mem.eql(u8, list.items[i], r)) {
                        hit = true;
                        break;
                    };
                    if (hit) _ = list.orderedRemove(i) else i += 1;
                }
            }
        }.f;
        pruneList(&self.config.image_dirs, self.removed_sources.items);
        pruneList(&self.config.video_dirs, self.removed_sources.items);
        if (self.config.slideshow_directory) |sd| {
            for (self.removed_sources.items) |r| if (std.mem.eql(u8, sd, r)) {
                self.config.slideshow_directory = null;
                break;
            };
        }
    }
    fn writeDrmExtraJson(self: *const Daemon, w: *std.Io.Writer) !void {
        const dh = self.drm orelse return;
        const cs = dh.commit_stats;
        try w.print(",\"commit\":{{\"commit_ok\":{d},\"retried_after_busy\":{d},\"legacy_fallback\":{d},\"failed\":{d},\"commit_success_total\":{d},\"attempts\":{d}}}", .{
            cs.commit_ok, cs.retried_after_busy, cs.legacy_fallback, cs.failed, cs.successTotal(), cs.attempts(),
        });
        const mval: []const u8 = switch (dh.master.state) {
            .yes => "true",
            .no => "false",
            .unknown => "null",
        };
        try w.print(",\"master\":{{\"master\":{s},\"acquire_result\":", .{mval});
        try cfg.writeJsonStr(w, dh.master.acquireSlice());
        try w.writeAll(",\"holders\":[");
        for (0..dh.master.holder_cnt) |i| {
            if (i > 0) try w.writeByte(',');
            try cfg.writeJsonStr(w, dh.master.holderSlice(i));
        }
        try w.writeAll("],\"remedy_hint\":");
        try cfg.writeJsonStr(w, dh.master.remedySlice());
        try w.writeByte('}');
    }
    fn chanModeStr(ch: *const Channel, buf: []u8) []const u8 {
        if (ch.wl_out) |wo| return wo.modeString(buf);
        if (ch.drm_out) |dout| return dout.modeString(buf);
        return "preferred";
    }
    fn writeStatus(self: *const Daemon, id: []const u8, w: *std.Io.Writer) !void {
        try proto.writeOkBegin(w, id);
        const primary: ?*const Channel = if (self.channels.items.len > 0) &self.channels.items[0] else null;
        var mode_buf: [48]u8 = undefined;
        const mode_s = if (primary) |p| chanModeStr(p, &mode_buf) else "preferred";
        try jKv(w, "{\"state\":", if (primary) |p| p.stateName() else "Idle");
        try jOpt(w, ",\"output\":", if (primary) |p| p.outputName() else null);
        try jOpt(w, ",\"media\":", if (primary) |p| p.mediaPath() else null);
        try jKv(w, ",\"mode\":", mode_s);
        const uptime_s = (loop.monoNs() -| self.start_ns) / std.time.ns_per_s;
        try w.print(",\"paused\":{},\"uptime_seconds\":{d},\"display_backend\":\"{s}\",\"wayland_layer\":\"{s}\",\"playback_source\":\"{s}\"", .{
            if (primary) |p| p.isPaused() else false,                                                                                                                      uptime_s,
            self.backend_kind.name(),                                                                                                                                      self.config.display_layer,
            if (self.staticWallpaper() != null) "static" else if (primary != null and self.activePlaylistFor(primary.?.outputName()) != null) "playlist" else "directory",
        });
        var paused_fs: usize = 0;
        for (self.channels.items) |*ch| {
            if (ch.pause_reason) |r| if (std.mem.eql(u8, r, "fullscreen")) {
                paused_fs += 1;
            };
        }
        if (self.pol.wl_fullscreen or self.pol.hypr_fullscreen or paused_fs > 0) {
            try w.writeAll(",\"fullscreen\":{");
            if (self.wl) |host| {
                if (host.firstFullscreenInfo()) |fi| {
                    if (fi.app_id.len > 0) {
                        try jKv(w, "\"app_id\":", fi.app_id);
                        try w.writeByte(',');
                    }
                    if (fi.title.len > 0) {
                        try jKv(w, "\"title\":", fi.title);
                        try w.writeByte(',');
                    }
                }
            }
            try w.writeAll("\"outputs\":[");
            var emitted_fs: usize = 0;
            for (self.channels.items) |*ch| {
                if (ch.pause_reason) |r| if (std.mem.eql(u8, r, "fullscreen")) {
                    if (emitted_fs > 0) try w.writeByte(',');
                    try cfg.writeJsonStr(w, ch.outputName());
                    emitted_fs += 1;
                };
            }
            if (emitted_fs == 0) {
                if (primary) |p| try cfg.writeJsonStr(w, p.outputName());
            }
            try w.print("],\"paused_channels\":{d}}}", .{paused_fs});
        }
        try jKv(w, ",\"decoder\":", if (primary) |p| p.decoderName() else "vaapi:zero-copy");
        try w.writeAll(",\"channels\":[");
        for (self.channels.items, 0..) |*ch, i| {
            if (i > 0) try w.writeByte(',');
            var mb: [48]u8 = undefined;
            try jKv(w, "{\"output\":", ch.outputName());
            try jKv(w, ",\"state\":", ch.stateName());
            try jOpt(w, ",\"media\":", ch.mediaPath());
            try jKv(w, ",\"mode\":", chanModeStr(ch, &mb));
            try jKv(w, ",\"decoder\":", ch.decoderName());
            try w.print(",\"paused\":{},\"pinned\":{}", .{ ch.isPaused(), ch.pinned });
            if (ch.pause_reason) |r| try jKv(w, ",\"pause_reason\":", r);
            if (ch.kind == .video) {
                const fb_cnt = ch.dmabuf_fallbacks + (if (ch.decoder) |*d| d.dmabufFallbacks() else 0);
                try w.print(",\"video\":{{\"presented\":{d},\"present_ok\":{d},\"present_failures\":{d},\"present_failures_consecutive\":{d},\"dropped_late\":0,\"dropped_queue_full\":0,\"queue_len\":1,\"last_pts_ms\":{d},\"is_dmabuf\":{},\"dmabuf_fallbacks\":{d},\"dmabuf_keepalive_len\":1,\"fps\":{d:.1},\"source_fps\":{d:.1}}}", .{ ch.present_ok, ch.present_ok, ch.present_failures, ch.consecutive_failures, ch.last_pts_ms, ch.is_dmabuf, fb_cnt, ch.fps_est, ch.fps_est });
            }
            try w.writeByte('}');
        }
        try w.writeByte(']');
        try self.writeDrmExtraJson(w);
        try w.writeByte('}');
        try proto.writeOkEnd(w);
    }
    fn writeOutputs(self: *const Daemon, id: []const u8, w: *std.Io.Writer) !void {
        try proto.writeOkBegin(w, id);
        try w.writeAll("{\"outputs\":[");
        if (self.drm) |dh| {
            for (dh.outputs.items, 0..) |o, i| {
                if (i > 0) try w.writeByte(',');
                var mb: [48]u8 = undefined;
                try jKv(w, "{\"name\":", o.nameSlice());
                try w.print(",\"connected\":{},\"mode_count\":{d},\"mode\":", .{ o.connected, o.modes.items.len });
                if (o.connected and o.modes.items.len > 0) try cfg.writeJsonStr(w, o.modeString(&mb)) else try w.writeAll("null");
                try w.print(",\"width\":{d},\"height\":{d}", .{ o.modeWidth(), o.modeHeight() });
                var st: []const u8 = "Idle";
                for (self.channels.items) |*ch| if (std.mem.eql(u8, ch.outputName(), o.nameSlice())) {
                    st = ch.stateName();
                    break;
                };
                try jKv(w, ",\"state\":", st);
                try w.writeByte('}');
            }
        } else {
            for (self.channels.items, 0..) |*ch, i| {
                if (i > 0) try w.writeByte(',');
                var mb: [48]u8 = undefined;
                try jKv(w, "{\"name\":", ch.outputName());
                try jKv(w, ",\"connected\":true,\"mode_count\":1,\"mode\":", chanModeStr(ch, &mb));
                try w.print(",\"width\":{d},\"height\":{d}", .{ if (ch.wl_out) |wo| wo.phys_w else 1920, if (ch.wl_out) |wo| wo.phys_h else 1080 });
                try jKv(w, ",\"state\":", ch.stateName());
                try w.writeByte('}');
            }
        }
        try w.writeAll("]}");
        try proto.writeOkEnd(w);
    }
    fn writeMetrics(self: *Daemon, id: []const u8, w: *std.Io.Writer) !void {
        self.pol.sampleSelfCpu();
        try proto.writeOkBegin(w, id);
        const rss = policy.readSelfRssKb() * 1024;
        const tb = policy.readDirSizeBytes(self.gpa, self.thumb_dir);
        const tcb = policy.readDirSizeBytes(self.gpa, self.transcode_dir);
        const fps = if (self.channels.items.len > 0) self.channels.items[0].fps_est else 0.0;
        const ok_total = if (self.channels.items.len > 0) self.channels.items[0].present_ok else 0;
        try w.print("{{\"mem_bytes\":{d},\"rss_bytes\":{d},\"threads\":{d},\"uptime_seconds\":{d},\"cpu_percent\":{d:.1}", .{
            rss, rss, policy.readSelfThreads(), (loop.monoNs() -| self.start_ns) / std.time.ns_per_s, self.pol.self_cpu_pct,
        });
        if (self.config.reduce_load_on_cpu_pressure) {
            if (!self.pol.cpu_reading.active) {
                self.pol.cpu_reading = policy.sampleCpuPressure();
                self.pol.cpu_pressure = self.pol.cpu_reading.shedding;
            }
            try w.print(",\"cpu_pressure\":{{\"percent\":{d:.1},\"source\":\"{s}\",\"shedding\":{}}}", .{
                self.pol.cpu_reading.percent, self.pol.cpu_reading.source, self.pol.cpu_reading.shedding,
            });
        }
        try w.print(",\"fps\":{d:.1},\"present_ok\":{d},\"thumb_disk_bytes\":{d},\"thumb_cache_bytes\":{d},\"transcode_disk_bytes\":{d},\"transcode_cache_bytes\":{d},\"channels\":[", .{
            fps, ok_total, tb, tb, tcb, tcb,
        });
        for (self.channels.items, 0..) |*ch, i| {
            if (i > 0) try w.writeByte(',');
            try jKv(w, "{\"output\":", ch.outputName());
            try w.print(",\"presented\":{d},\"present_ok\":{d},\"present_failures\":{d},\"present_failures_consecutive\":{d},\"is_dmabuf\":{},\"fps\":{d:.1}}}", .{
                ch.present_ok, ch.present_ok, ch.present_failures, ch.consecutive_failures, ch.is_dmabuf, ch.fps_est,
            });
        }
        try w.writeByte(']');
        try self.writeDrmExtraJson(w);
        try w.writeByte('}');
        try proto.writeOkEnd(w);
    }
    fn writeSources(self: *const Daemon, id: []const u8, w: *std.Io.Writer) !void {
        var sources = try self.config.mergedSources(self.gpa);
        defer sources.deinit(self.gpa);
        var missing_cnt: usize = 0;
        for (sources.items()) |s| {
            var masked = false;
            for (self.removed_sources.items) |rm| if (std.mem.eql(u8, rm, s.path)) {
                masked = true;
                break;
            };
            if (!masked and !pg.isDir(s.path)) missing_cnt += 1;
        }
        try proto.writeOkBegin(w, id);
        try jKv(w, "{\"root\":", self.config.library_root orelse "");
        try w.print(",\"missing\":{d},\"sources\":[", .{missing_cnt});
        var emitted: usize = 0;
        for (sources.items()) |s| {
            var masked = false;
            for (self.removed_sources.items) |rm| if (std.mem.eql(u8, rm, s.path)) {
                masked = true;
                break;
            };
            if (masked) continue;
            if (emitted > 0) try w.writeByte(',');
            emitted += 1;
            try jKv(w, "{\"id\":", s.path);
            try jKv(w, ",\"name\":", std.fs.path.basename(s.path));
            try jKv(w, ",\"path\":", s.path);
            try jKv(w, ",\"kind\":", s.kind);
            try w.print(",\"available\":{},\"recursive\":{}}}", .{ pg.isDir(s.path), s.recursive });
        }
        try w.writeAll("]}");
        try proto.writeOkEnd(w);
    }
    fn writeListMedia(self: *const Daemon, id: []const u8, params: std.json.ObjectMap, w: *std.Io.Writer) !void {
        const filter = ju.getOptStr(params, "filter") orelse "all";
        if (filter.len > 0 and !isStrIn(filter, &.{ "all", "image", "video" })) {
            return proto.writeErrorRespDetail(w, id, "INVALID_PARAMS", "INVALID_FILTER", "invalid filter");
        }
        const src_f = ju.getOptStr(params, "source_id");
        const search = ju.getOptStr(params, "search");
        const sort_k = ju.getOptStr(params, "sort") orelse "name";
        const page: usize = @intCast(@max(0, ju.getOptInt(params, "page") orelse 0));
        const page_size: usize = @intCast(std.math.clamp(ju.getOptInt(params, "page_size") orelse 200, 1, 500));
        var idxs: std.ArrayList(usize) = .empty;
        defer idxs.deinit(self.gpa);
        for (self.lib.items.items, 0..) |*it, i| {
            if (std.mem.eql(u8, filter, "image") and it.kind != .image) continue;
            if (std.mem.eql(u8, filter, "video") and it.kind != .video) continue;
            if (src_f) |sf| if (sf.len > 0 and !std.mem.eql(u8, it.source_id, sf)) continue;
            if (search) |sq| if (sq.len > 0 and !strContainsIcase(it.name, sq) and !strContainsIcase(it.path, sq)) continue;
            try idxs.append(self.gpa, i);
        }
        const Ctx = struct { items: []const library.MediaEntry, sort_k: []const u8 };
        std.mem.sort(usize, idxs.items, Ctx{ .items = self.lib.items.items, .sort_k = sort_k }, struct {
            fn lt(ctx: Ctx, a: usize, b: usize) bool {
                const ma = ctx.items[a];
                const mb = ctx.items[b];
                if (std.mem.eql(u8, ctx.sort_k, "size")) return ma.size_bytes > mb.size_bytes;
                if (std.mem.eql(u8, ctx.sort_k, "modified") or std.mem.eql(u8, ctx.sort_k, "mtime")) return ma.modified_unix > mb.modified_unix;
                return std.ascii.lessThanIgnoreCase(ma.name, mb.name);
            }
        }.lt);
        const total = idxs.items.len;
        const start = @min(page * page_size, total);
        const end = @min(start + page_size, total);
        try proto.writeOkBegin(w, id);
        try w.print(
            "{{\"page\":{d},\"page_size\":{d},\"total\":{d},\"scan_id\":{d},\"scanning\":{},\"truncated\":{},\"generated_unix_ms\":{d},\"items\":[",
            .{ page, page_size, total, self.lib.scan_id, self.scan_worker.active, self.lib.truncated, self.lib.generated_unix_ms },
        );
        for (idxs.items[start..end], 0..) |mi, i| {
            if (i > 0) try w.writeByte(',');
            try writeMediaEntry(w, &self.lib.items.items[mi]);
        }
        try w.writeAll("]}");
        try proto.writeOkEnd(w);
    }
    fn writePlaylists(self: *const Daemon, id: []const u8, w: *std.Io.Writer) !void {
        try proto.writeOkBegin(w, id);
        try w.writeAll("{\"playlists\":[");
        for (self.config.playlists.items, 0..) |*p, i| {
            if (i > 0) try w.writeByte(',');
            try writePlaylistJson(w, p);
        }
        try w.writeAll("]}");
        try proto.writeOkEnd(w);
    }
    fn handleUpdatePlaylist(self: *Daemon, id: []const u8, params: std.json.ObjectMap, w: *std.Io.Writer) !void {
        const pl_obj = if (params.get("playlist")) |v| if (v == .object) v.object else params else params;
        const pid = ju.getOptStr(pl_obj, "playlist_id") orelse ju.getOptStr(pl_obj, "id") orelse "";
        const name = ju.getOptStr(pl_obj, "name") orelse "未命名播放列表";
        const order = cfg.matchOneOf(ju.getOptStr(pl_obj, "mode") orelse ju.getOptStr(pl_obj, "order") orelse "sequential", &.{ "sequential", "random", "shuffle" }) orelse
            return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid playlist mode");
        const video_end = cfg.matchOneOf(ju.getOptStr(pl_obj, "on_video_end") orelse ju.getOptStr(pl_obj, "video_end") orelse "next", &.{ "next", "loop" }) orelse
            return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid on_video_end");
        const interval: u64 = @intCast(std.math.clamp(ju.getOptInt(pl_obj, "interval_seconds") orelse 30, 1, 86400));
        const avoid_rep = ju.getOptBool(pl_obj, "no_repeat") orelse ju.getOptBool(pl_obj, "avoid_repeat") orelse false;
        const out_opt = ju.getOptStr(pl_obj, "output");
        var entries: std.ArrayList([]const u8) = .empty;
        errdefer entries.deinit(self.gpa);
        if (pl_obj.get("entries")) |ev| if (ev == .array) {
            for (ev.array.items) |it| {
                const raw_entry: ?[]const u8 = if (it == .string) it.string else if (it == .object) (ju.getOptStr(it.object, "media_id") orelse ju.getOptStr(it.object, "path")) else null;
                if (raw_entry) |ms| {
                    var ebuf: [4096]u8 = undefined;
                    const ec = self.checkPathBuf(&ebuf, ms) catch |err| {
                        return proto.writeErrorResp(w, id, if (err == error.OutsideAllowedRoots) "PERMISSION_DENIED" else "FILE_UNAVAILABLE", @errorName(err));
                    };
                    try entries.append(self.gpa, try self.config.intern(ec));
                }
            }
        };
        const stored_name = try self.config.intern(name);
        const stored_out: ?[]const u8 = if (out_opt) |o| (if (o.len > 0) try self.config.intern(o) else null) else null;
        var saved_ptr: *const cfg.PlaylistConfig = undefined;
        var found = false;
        for (self.config.playlists.items) |*p| {
            if (pid.len > 0 and std.mem.eql(u8, p.id, pid)) {
                p.name = stored_name;
                p.entries.deinit(self.gpa);
                p.entries = entries;
                p.order = order;
                p.video_end = video_end;
                p.interval_seconds = interval;
                p.avoid_repeat = avoid_rep;
                p.output = stored_out;
                saved_ptr = p;
                found = true;
                break;
            }
        }
        if (!found) {
            const new_id = if (pid.len > 0) try self.config.intern(pid) else try self.config.internFmt("pl-{d}", .{loop.unixMs()});
            try self.config.playlists.append(self.gpa, .{
                .id = new_id,
                .name = stored_name,
                .entries = entries,
                .order = order,
                .interval_seconds = interval,
                .video_end = video_end,
                .avoid_repeat = avoid_rep,
                .output = stored_out,
            });
            saved_ptr = &self.config.playlists.items[self.config.playlists.items.len - 1];
        }
        try self.config.saveAtomic(self.gpa, self.config_path);
        try proto.writeOkBegin(w, id);
        try writePlaylistJson(w, saved_ptr);
        try proto.writeOkEnd(w);
    }
    fn writeMediaOptions(self: *const Daemon, id: []const u8, w: *std.Io.Writer) !void {
        try proto.writeOkBegin(w, id);
        try w.writeAll("{\"hdr_tonemap\":");
        try cfg.writeJsonStr(w, self.config.hdr_tonemap);
        try w.print(",\"hdr_peak_nits\":{d},\"transcode_encoder\":", .{self.config.hdr_peak_nits});
        try cfg.writeJsonStr(w, self.config.transcode_encoder);
        try w.writeByte('}');
        try proto.writeOkEnd(w);
    }
    fn writeSettings(self: *const Daemon, id: []const u8, w: *std.Io.Writer) !void {
        const co = &self.config;
        try proto.writeOkBegin(w, id);
        try w.print(
            "{{\"slideshow_interval_seconds\":{d},\"pause_on_fullscreen\":{},\"pause_on_maximized\":{},\"pause_when_display_off\":{},\"detect_games\":{},\"pause_on_battery\":{},\"reduce_load_on_cpu_pressure\":{},\"pause_when_gpu_memory_above\":{d},\"resume_when_gpu_memory_below\":{d},\"hdr_peak_nits\":{d},\"vsync\":{},\"refresh_matched_pacing\":{},\"preload_next\":{},\"max_cache_mb\":{d},\"transition_enabled\":{},\"transition_duration_ms\":{d}",
            .{
                co.slideshow_interval_seconds, co.pause_on_fullscreen,         co.pause_on_maximized,          co.pause_when_display_off,       co.detect_games,
                co.pause_on_battery,           co.reduce_load_on_cpu_pressure, co.pause_when_gpu_memory_above, co.resume_when_gpu_memory_below, co.hdr_peak_nits,
                co.vsync,                      co.refresh_matched_pacing,      co.preload_next,                co.max_cache_mb,                 co.transition_enabled,
                co.transition_duration_ms,
            },
        );
        try jKv(w, ",\"hardware_decode\":", co.hardware_decode);
        try jKv(w, ",\"preferred_decoder\":", co.preferred_decoder);
        try jKv(w, ",\"video_dmabuf_rgb\":", co.video_dmabuf_rgb);
        try jKv(w, ",\"video_vaapi\":", co.video_vaapi);
        try jKv(w, ",\"wayland_layer\":", co.display_layer);
        try jKv(w, ",\"hdr_tonemap\":", co.hdr_tonemap);
        try jKv(w, ",\"transcode_encoder\":", co.transcode_encoder);
        try jKv(w, ",\"transition_effect\":", co.transition_effect);
        try jKv(w, ",\"transition_easing\":", co.transition_easing);
        try jKv(w, ",\"transition_direction\":", co.transition_direction);
        try w.writeAll(",\"game_processes\":[");
        for (co.game_processes.items, 0..) |gp, gi| {
            if (gi > 0) try w.writeByte(',');
            try cfg.writeJsonStr(w, gp);
        }
        try w.writeAll("],\"game_ignore_processes\":[");
        for (co.game_ignore_processes.items, 0..) |gp, gi| {
            if (gi > 0) try w.writeByte(',');
            try cfg.writeJsonStr(w, gp);
        }
        try w.writeAll("]}");
        try proto.writeOkEnd(w);
    }
    fn replaceStringListParam(self: *Daemon, list: *std.ArrayList([]const u8), val: std.json.Value) !void {
        var next: std.ArrayList([]const u8) = .empty;
        errdefer next.deinit(self.gpa);
        switch (val) {
            .array => |arr| {
                for (arr.items) |it| if (it == .string) {
                    const t = std.mem.trim(u8, it.string, " \t\r\n");
                    if (t.len > 0) try next.append(self.gpa, try self.config.intern(t));
                };
            },
            .string => |s| {
                var it = std.mem.splitScalar(u8, s, ',');
                while (it.next()) |tok| {
                    const t = std.mem.trim(u8, tok, " \t\r\n");
                    if (t.len > 0) try next.append(self.gpa, try self.config.intern(t));
                }
            },
            else => return error.InvalidParam,
        }
        list.deinit(self.gpa);
        list.* = next;
    }
    fn handleSetSettings(self: *Daemon, id: []const u8, params: std.json.ObjectMap, w: *std.Io.Writer) !void {
        const next_iv: u64 = if (ju.getOptInt(params, "slideshow_interval_seconds")) |n| blk: {
            if (n < 1 or n > 31_536_000) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "slideshow_interval_seconds out of range");
            break :blk @intCast(n);
        } else self.config.slideshow_interval_seconds;
        const next_above: u32 = if (ju.getOptInt(params, "pause_when_gpu_memory_above")) |n| blk: {
            if (n < 0 or n > 100) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "pause_when_gpu_memory_above out of range");
            break :blk @intCast(n);
        } else self.config.pause_when_gpu_memory_above;
        const next_below: u32 = if (ju.getOptInt(params, "resume_when_gpu_memory_below")) |n| blk: {
            if (n < 0 or n > 100) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "resume_when_gpu_memory_below out of range");
            break :blk @intCast(n);
        } else self.config.resume_when_gpu_memory_below;
        if (next_above > 0 and next_above <= next_below) {
            return proto.writeErrorResp(w, id, "INVALID_PARAMS", "pause_when_gpu_memory_above must exceed resume_when_gpu_memory_below");
        }
        const next_peak: u32 = if (ju.getOptInt(params, "hdr_peak_nits")) |n| blk: {
            if (n < 100 or n > 10_000) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "hdr_peak_nits out of range");
            break :blk @intCast(n);
        } else self.config.hdr_peak_nits;
        const next_cache: u32 = if (ju.getOptInt(params, "max_cache_mb")) |n| blk: {
            if (n < 1 or n > 1_048_576) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "max_cache_mb out of range");
            break :blk @intCast(n);
        } else self.config.max_cache_mb;
        const next_rgb: []const u8 = if (ju.getOptStr(params, "video_dmabuf_rgb")) |s|
            cfg.matchOneOf(s, &.{ "auto", "always", "never" }) orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid video_dmabuf_rgb")
        else
            self.config.video_dmabuf_rgb;
        const next_tm: []const u8 = if (ju.getOptStr(params, "hdr_tonemap")) |s|
            cfg.matchOneOf(s, &.{ "auto", "hable", "mobius", "reinhard", "none" }) orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid hdr_tonemap")
        else
            self.config.hdr_tonemap;
        const next_enc: []const u8 = if (ju.getOptStr(params, "transcode_encoder")) |s|
            cfg.matchOneOf(s, &.{ "auto", "gpu", "cpu" }) orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid transcode_encoder")
        else
            self.config.transcode_encoder;
        const next_hw: []const u8 = if (ju.getOptStr(params, "hardware_decode")) |s|
            cfg.matchOneOf(s, &.{ "auto", "required", "disabled", "off" }) orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid hardware_decode")
        else
            self.config.hardware_decode;
        const next_pref: []const u8 = if (ju.getOptStr(params, "preferred_decoder")) |s|
            cfg.matchOneOf(s, &.{ "auto", "vulkan", "vaapi", "vaapi-force", "cuda", "nvdec", "software" }) orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid preferred_decoder")
        else
            self.config.preferred_decoder;
        const next_trans_dur: u32 = if (ju.getOptInt(params, "transition_duration_ms")) |n| blk: {
            if (n < 0 or n > cfg.MAX_TRANSITION_DURATION_MS) return proto.writeErrorResp(w, id, "INVALID_PARAMS", "transition_duration_ms out of range");
            break :blk @intCast(n);
        } else self.config.transition_duration_ms;
        const next_trans_eff: []const u8 = if (ju.getOptStr(params, "transition_effect")) |s|
            cfg.matchOneOf(s, &.{ "none", "fade", "slide", "wipe", "circle", "random" }) orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid transition_effect")
        else
            self.config.transition_effect;
        const next_trans_ease: []const u8 = if (ju.getOptStr(params, "transition_easing")) |s|
            cfg.matchOneOf(s, &.{ "linear", "ease-in", "ease-out", "ease-in-out" }) orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid transition_easing")
        else
            self.config.transition_easing;
        const next_trans_dir: []const u8 = if (ju.getOptStr(params, "transition_direction")) |s|
            cfg.matchOneOf(s, &.{ "left", "right", "up", "down" }) orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid transition_direction")
        else
            self.config.transition_direction;
        const next_layer: []const u8 = if (ju.getOptStr(params, "wayland_layer") orelse ju.getOptStr(params, "layer")) |s|
            cfg.matchOneOf(s, &.{ "bottom", "background" }) orelse return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid wayland_layer")
        else
            self.config.display_layer;
        const next_vaapi: []const u8 = if (ju.getOptStr(params, "video_vaapi")) |s| blk: {
            const t = std.mem.trim(u8, s, " \t\r\n");
            if (t.len == 0) break :blk "auto";
            if (cfg.matchOneOf(t, &.{ "auto", "on", "force", "off", "disabled" })) |m| break :blk m;
            if (std.mem.startsWith(u8, t, "/dev/dri/")) break :blk try self.config.intern(t);
            return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid video_vaapi");
        } else self.config.video_vaapi;
        if (params.get("game_processes")) |v| self.replaceStringListParam(&self.config.game_processes, v) catch return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid game_processes");
        if (params.get("game_ignore_processes")) |v| self.replaceStringListParam(&self.config.game_ignore_processes, v) catch return proto.writeErrorResp(w, id, "INVALID_PARAMS", "invalid game_ignore_processes");
        const decode_changed = !std.mem.eql(u8, self.config.hardware_decode, next_hw) or
            !std.mem.eql(u8, self.config.preferred_decoder, next_pref) or
            !std.mem.eql(u8, self.config.video_vaapi, next_vaapi) or
            !std.mem.eql(u8, self.config.video_dmabuf_rgb, next_rgb) or
            !std.mem.eql(u8, self.config.hdr_tonemap, next_tm) or
            self.config.hdr_peak_nits != next_peak or
            !std.mem.eql(u8, self.config.transcode_encoder, next_enc);
        self.config.display_layer = next_layer;
        self.config.video_vaapi = next_vaapi;
        self.config.slideshow_interval_seconds = next_iv;
        self.config.pause_when_gpu_memory_above = next_above;
        self.config.resume_when_gpu_memory_below = next_below;
        self.config.hdr_peak_nits = next_peak;
        self.config.max_cache_mb = next_cache;
        self.config.video_dmabuf_rgb = next_rgb;
        self.config.hdr_tonemap = next_tm;
        self.config.transcode_encoder = next_enc;
        self.config.hardware_decode = next_hw;
        self.config.preferred_decoder = next_pref;
        self.config.transition_duration_ms = next_trans_dur;
        self.config.transition_effect = next_trans_eff;
        self.config.transition_easing = next_trans_ease;
        self.config.transition_direction = next_trans_dir;
        if (ju.getOptBool(params, "transition_enabled")) |b| self.config.transition_enabled = b;
        if (ju.getOptBool(params, "pause_on_fullscreen")) |b| self.config.pause_on_fullscreen = b;
        if (ju.getOptBool(params, "pause_on_maximized")) |b| self.config.pause_on_maximized = b;
        if (ju.getOptBool(params, "pause_when_display_off")) |b| self.config.pause_when_display_off = b;
        if (ju.getOptBool(params, "detect_games")) |b| self.config.detect_games = b;
        if (ju.getOptBool(params, "pause_on_battery")) |b| self.config.pause_on_battery = b;
        if (ju.getOptBool(params, "reduce_load_on_cpu_pressure")) |b| self.config.reduce_load_on_cpu_pressure = b;
        if (ju.getOptBool(params, "vsync")) |b| self.config.vsync = b;
        if (ju.getOptBool(params, "refresh_matched_pacing")) |b| self.config.refresh_matched_pacing = b;
        if (ju.getOptBool(params, "preload_next")) |b| self.config.preload_next = b;
        if (self.wl) |host| {
            host.vsync_enabled = self.config.vsync;
            host.setLayer(self.config.display_layer);
        }
        for (self.channels.items) |*ch| self.syncChannelInput(ch);
        if (decode_changed) self.reopenVideoChannelsForSettings() else self.syncVaRuntimeFromConfig();
        self.pruneRemovedSources();
        try self.config.saveAtomic(self.gpa, self.config_path);
        self.applyPolicyState();
        self.syncTimers();
        self.broadcastStateChanged();
        try self.writeSettings(id, w);
    }
};
fn effectiveVaHint(config: *const cfg.Config) []const u8 {
    return if (std.ascii.eqlIgnoreCase(config.hardware_decode, "disabled") or std.ascii.eqlIgnoreCase(config.hardware_decode, "off")) "off" else config.video_vaapi;
}
fn hasDotDotSeg(path: []const u8) bool {
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |seg| {
        if (std.mem.eql(u8, seg, "..")) return true;
    }
    return false;
}
fn writeThumbResp(w: *std.Io.Writer, id: []const u8, mid: []const u8, th: thumb.ThumbResult) !void {
    try proto.writeOkBegin(w, id);
    try w.writeAll("{\"id\":");
    try cfg.writeJsonStr(w, mid);
    try w.print(",\"format\":\"png\",\"width\":{d},\"height\":{d},\"cache_hit\":{},\"data_b64\":", .{ th.width, th.height, th.cache_hit });
    try cfg.writeJsonStr(w, th.png_b64);
    try w.writeByte('}');
    try proto.writeOkEnd(w);
}
fn writePrepareJobResp(w: *std.Io.Writer, id: []const u8, state_s: []const u8, progress: u8, cache_path: []const u8) !void {
    try proto.writeOkBegin(w, id);
    try w.print("{{\"state\":\"{s}\",\"progress\":{d},\"progress_permille\":{d},\"cache_path\":", .{ state_s, progress, @as(u32, progress) * 10 });
    try cfg.writeJsonStr(w, cache_path);
    try w.writeByte('}');
    try proto.writeOkEnd(w);
}
fn writeMediaEntry(w: *std.Io.Writer, it: *const library.MediaEntry) !void {
    try jKv(w, "{\"id\":", it.id);
    try jKv(w, ",\"source_id\":", it.source_id);
    try jKv(w, ",\"name\":", it.name);
    try jKv(w, ",\"path\":", it.path);
    try w.print(",\"kind\":\"{s}\",\"size_bytes\":{d},\"modified_unix\":{d},\"compat\":\"{s}\"", .{ it.kind.wire(), it.size_bytes, it.modified_unix, it.compat });
    if (it.probe.width > 0 and it.probe.height > 0) {
        try w.print(",\"details\":{{\"width\":{d},\"height\":{d}", .{ it.probe.width, it.probe.height });
        if (it.probe.fps_millihz > 0) try w.print(",\"fps_millihz\":{d}", .{it.probe.fps_millihz});
        if (it.probe.duration_ms > 0) try w.print(",\"duration_ms\":{d}", .{it.probe.duration_ms});
        if (it.probe.codecSlice().len > 0) try jKv(w, ",\"codec\":", it.probe.codecSlice());
        if (it.probe.pixFmtSlice().len > 0) try jKv(w, ",\"pix_fmt\":", it.probe.pixFmtSlice());
        if (it.probe.transferSlice().len > 0) try jKv(w, ",\"color_transfer\":", it.probe.transferSlice());
        if (it.probe.primariesSlice().len > 0) try jKv(w, ",\"color_primaries\":", it.probe.primariesSlice());
        try w.writeByte('}');
    }
    try w.writeByte('}');
}

fn writeMsg(fd: i32, msg: []const u8) void {
    _ = linux.write(fd, msg.ptr, msg.len);
}
fn jKv(w: *std.Io.Writer, prefix: []const u8, val: []const u8) !void {
    try w.writeAll(prefix);
    try cfg.writeJsonStr(w, val);
}
fn jOpt(w: *std.Io.Writer, prefix: []const u8, val: ?[]const u8) !void {
    try w.writeAll(prefix);
    if (val) |v| try cfg.writeJsonStr(w, v) else try w.writeAll("null");
}

fn writePlaylistJson(w: *std.Io.Writer, p: *const cfg.PlaylistConfig) !void {
    try jKv(w, "{\"id\":", p.id);
    try jKv(w, ",\"name\":", p.name);
    try w.writeAll(",\"entries\":[");
    for (p.entries.items, 0..) |e, j| {
        if (j > 0) try w.writeByte(',');
        try jKv(w, "{\"media_id\":", e);
        try w.writeByte('}');
    }
    const mode_s = if (std.mem.eql(u8, p.order, "shuffle") or std.mem.eql(u8, p.order, "random")) "random" else "sequential";
    try jKv(w, "],\"mode\":", mode_s);
    try jKv(w, ",\"order\":", mode_s);
    try w.print(",\"interval_seconds\":{d}", .{p.interval_seconds});
    try jKv(w, ",\"on_video_end\":", p.video_end);
    try jKv(w, ",\"video_end\":", p.video_end);
    try w.print(",\"no_repeat\":{},\"avoid_repeat\":{},\"output\":", .{ p.avoid_repeat, p.avoid_repeat });
    if (p.output) |o| try cfg.writeJsonStr(w, o) else try w.writeAll("null");
    try w.writeByte('}');
}

fn easeCurve(t_in: f64, easing: []const u8) f64 {
    const t = std.math.clamp(t_in, 0.0, 1.0);
    if (std.mem.eql(u8, easing, "ease-in")) return t * t;
    if (std.mem.eql(u8, easing, "ease-out")) return 1.0 - (1.0 - t) * (1.0 - t);
    if (std.mem.eql(u8, easing, "ease-in-out")) return if (t < 0.5) 2.0 * t * t else 1.0 - 2.0 * (1.0 - t) * (1.0 - t);
    return t;
}

fn isStrIn(val: []const u8, set: []const []const u8) bool {
    for (set) |s| if (std.ascii.eqlIgnoreCase(val, s)) return true;
    return false;
}

fn strContainsIcase(hay: []const u8, ned: []const u8) bool {
    if (ned.len > hay.len) return false;
    var i: usize = 0;
    while (i + ned.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i .. i + ned.len], ned)) return true;
    }
    return false;
}

fn parseOptRotation(obj: std.json.ObjectMap, key: []const u8) ?cfg.Rotation {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .integer => switch (v.integer) {
            0 => .r0,
            90 => .r90,
            180 => .r180,
            270 => .r270,
            else => null,
        },
        .string => cfg.Rotation.parse(v.string),
        else => null,
    };
}

fn bindUnixSocket(path: []const u8) !i32 {
    try pg.ensureParentDir(path);
    var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
    const zp = std.fmt.bufPrintSentinel(&addr.path, "{s}", .{path}, 0) catch return error.PathTooLong;
    const prc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
    if (linux.errno(prc) == .SUCCESS) {
        const pfd: i32 = @intCast(prc);
        const cr = linux.connect(pfd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un));
        const ce = linux.errno(cr);
        _ = linux.close(pfd);
        if (ce == .SUCCESS or ce == .INPROGRESS) return error.AlreadyBound;
    }
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
    if (linux.errno(rc) != .SUCCESS) return error.SocketCreate;
    const fd: i32 = @intCast(rc);
    errdefer _ = linux.close(fd);
    _ = linux.unlink(zp.ptr);
    if (linux.errno(linux.bind(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un))) != .SUCCESS) return error.BindFailed;
    _ = linux.chmod(zp.ptr, 0o600);
    if (linux.errno(linux.listen(fd, 64)) != .SUCCESS) return error.ListenFailed;
    return fd;
}

pub fn main(init: std.process.Init) !u8 {
    vaapi.tuneAllocator();
    const gpa = init.gpa;
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    var persona_arg: ?[]const u8 = null;
    var backend_arg: ?[]const u8 = null;
    var cfg_ov: ?[]const u8 = null;
    var sock_ov: ?[]const u8 = null;
    var state_ov: ?[]const u8 = null;
    var dev_ov: ?[]const u8 = null;
    var layer_ov: ?[]const u8 = null;
    var ns_ov: ?[]const u8 = null;
    var lang_arg: ?[]const u8 = null;
    var want_help = false;
    var want_version = false;
    var headless = false;
    var pos: std.ArrayList([]const u8) = .empty;
    defer pos.deinit(gpa);
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        if (std.mem.eql(u8, a, "-h") or std.mem.eql(u8, a, "--help")) {
            want_help = true;
        } else if (std.mem.eql(u8, a, "-V") or std.mem.eql(u8, a, "--version")) {
            want_version = true;
        } else if (cfg.takeOpt(argv, &i, "--lang")) |v| {
            lang_arg = v orelse return 2;
        } else if (cfg.takeOpt(argv, &i, "--persona")) |v| {
            persona_arg = v orelse return 2;
        } else if (cfg.takeOpt(argv, &i, "--config")) |v| {
            cfg_ov = v orelse return 2;
        } else if (cfg.takeOpt(argv, &i, "--socket")) |v| {
            sock_ov = v orelse return 2;
        } else if (cfg.takeOpt(argv, &i, "--state-file")) |v| {
            state_ov = v orelse return 2;
        } else if (cfg.takeOpt(argv, &i, "--device")) |v| {
            dev_ov = v orelse return 2;
        } else if (cfg.takeOpt(argv, &i, "--layer")) |v| {
            const lv = v orelse return 2;
            layer_ov = cfg.matchOneOf(lv, &.{ "bottom", "background" }) orelse return 2;
        } else if (cfg.takeOpt(argv, &i, "--namespace")) |v| {
            ns_ov = v orelse return 2;
        } else if (cfg.takeOpt(argv, &i, "--backend")) |v| {
            const bv = v orelse return 2;
            if (!isStrIn(bv, &.{ "auto", "wayland", "wl", "drm", "kms", "mock" })) {
                const l = core.locale.resolve(lang_arg, "system", init.environ_map);
                writeMsg(2, core.locale.pick(l, "liuguang: 无效的 --backend（应为 auto|wayland|drm|mock）\n", "liuguang: invalid --backend (expected auto|wayland|drm|mock)\n"));
                return 2;
            }
            backend_arg = bv;
            if (std.ascii.eqlIgnoreCase(bv, "mock")) headless = true;
        } else if (std.mem.eql(u8, a, "--headless")) {
            headless = true;
        } else if (pos.items.len > 0 and std.mem.eql(u8, pos.items[0], "show")) {
            try pos.append(gpa, a);
        } else if (std.mem.startsWith(u8, a, "-")) {
            const l = core.locale.resolve(lang_arg, "system", init.environ_map);
            writeMsg(2, core.locale.pick(l, "liuguang: 未知选项\n", "liuguang: unknown option\n"));
            return 2;
        } else {
            try pos.append(gpa, a);
        }
    }
    const resolved_persona = Persona.resolveWithBackend(persona_arg, backend_arg, init.environ_map);
    var saved_locale: []const u8 = "system";
    if (resolved_persona) |p| {
        var pb: [4096]u8 = undefined;
        if (p.prefsPathBuf(&pb, init.environ_map, cfg_ov)) |pp| {
            if (cfg.Prefs.loadFile(gpa, pp)) |loaded_p| {
                var lp = loaded_p;
                saved_locale = if (core.locale.Pref.parse(lp.locale)) |pr| pr.wire() else "system";
                lp.deinit(gpa);
            } else |_| {}
        } else |_| {}
    } else |_| {}
    if (lang_arg) |la| if (core.locale.Pref.parse(la) == null) {
        const l = core.locale.resolve(null, saved_locale, init.environ_map);
        writeMsg(2, core.locale.pick(l, "liuguang: 无效的 --lang（应为 system|zh-Hans|en-US）\n", "liuguang: invalid --lang (expected system|zh-Hans|en-US)\n"));
        return 2;
    };
    const lang = core.locale.resolve(lang_arg, saved_locale, init.environ_map);
    if (want_help) {
        const msg = core.locale.pick(lang, "liuguang " ++ core.version ++ " — 零拷贝 Wayland / DRM 动态壁纸守护进程\n" ++
            \\用法:
            \\  liuguang [--backend auto|wayland|drm|mock] [--persona auto|user|system]
            \\           [--layer bottom|background] [--namespace NAME]
            \\           [--lang system|zh-Hans|en-US] [--config PATH] [--socket PATH]
            \\           [--state-file PATH] [--device DEV] [--headless]
            \\  liuguang wayland-caps
            \\  liuguang check-config [PATH]
            \\  liuguang show <PATH> [--output NAME] [--layer bottom|background] [--namespace NAME]
            \\                [--fit cover|contain|stretch|center] [--zoom N] [--offset-x N]
            \\                [--offset-y N] [--rotation 0|90|180|270] [--brightness 0.1..1.5]
            \\
        , "liuguang " ++ core.version ++ " — Zero-copy Wayland / DRM live wallpaper daemon\n" ++
            \\Usage:
            \\  liuguang [--backend auto|wayland|drm|mock] [--persona auto|user|system]
            \\           [--layer bottom|background] [--namespace NAME]
            \\           [--lang system|zh-Hans|en-US] [--config PATH] [--socket PATH]
            \\           [--state-file PATH] [--device DEV] [--headless]
            \\  liuguang wayland-caps
            \\  liuguang check-config [PATH]
            \\  liuguang show <PATH> [--output NAME] [--layer bottom|background] [--namespace NAME]
            \\                [--fit cover|contain|stretch|center] [--zoom N] [--offset-x N]
            \\                [--offset-y N] [--rotation 0|90|180|270] [--brightness 0.1..1.5]
            \\
        );
        writeMsg(1, msg);
        return 0;
    }
    if (want_version) {
        writeMsg(1, "liuguang " ++ core.version ++ "\n");
        return 0;
    }
    const persona = resolved_persona catch return 2;
    if (pos.items.len > 0) {
        const sub = pos.items[0];
        if (std.mem.eql(u8, sub, "wayland-caps")) {
            const rep = wayland.probeCaps() catch {
                writeMsg(2, "layer_shell=no missing=wayland_display interfaces=0\n");
                return 1;
            };
            var b: [160]u8 = undefined;
            writeMsg(1, std.fmt.bufPrint(&b, "layer_shell={s} missing={s} interfaces={d}\n", .{ if (rep.layer_shell) "yes" else "no", if (rep.layer_shell) "-" else "zwlr_layer_shell_v1", rep.interfaces }) catch "");
            return if (rep.layer_shell) 0 else 1;
        } else if (std.mem.eql(u8, sub, "check-config")) {
            var cp_buf: [4096]u8 = undefined;
            const cp = if (pos.items.len > 1) pos.items[1] else if (cfg_ov) |p| p else try persona.configPathBuf(&cp_buf, init.environ_map);
            const raw = pg.readFileAlloc(gpa, cp, 2 * 1024 * 1024) catch {
                writeMsg(2, core.locale.pick(lang, "liuguang: 无法读取配置文件\n", "liuguang: failed to read config file\n"));
                return 1;
            };
            defer gpa.free(raw);
            var parsed = cfg.Config.parseToml(gpa, raw) catch {
                writeMsg(2, core.locale.pick(lang, "liuguang: 配置解析失败\n", "liuguang: failed to parse config\n"));
                return 1;
            };
            defer parsed.deinit(gpa);
            parsed.validate() catch {
                writeMsg(2, core.locale.pick(lang, "liuguang: 配置校验失败\n", "liuguang: config validation failed\n"));
                return 1;
            };
            var b: [512]u8 = undefined;
            const ok_msg = if (lang == .zh)
                std.fmt.bufPrint(&b, "配置有效: {s}（输出段 {d} 个，轮换间隔 {d} 秒）\n", .{ cp, parsed.outputs.items.len, parsed.slideshow_interval_seconds }) catch ""
            else
                std.fmt.bufPrint(&b, "Config valid: {s} ({d} output section(s), interval {d}s)\n", .{ cp, parsed.outputs.items.len, parsed.slideshow_interval_seconds }) catch "";
            writeMsg(1, ok_msg);
            return 0;
        } else if (std.mem.eql(u8, sub, "show")) {
            const code = runShow(gpa, init.environ_map, persona, cfg_ov, backend_arg, dev_ov, layer_ov, ns_ov, pos.items[1..]);
            if (media.webEverStarted()) std.c._Exit(0);
            return code;
        } else {
            writeMsg(2, core.locale.pick(lang, "liuguang: 未知子命令\n", "liuguang: unknown subcommand\n"));
            return 2;
        }
    }
    const daemon = Daemon.init(gpa, init.environ_map, persona, backend_arg, cfg_ov, sock_ov, state_ov, dev_ov, layer_ov, ns_ov, headless) catch |err| {
        var b: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&b, "liuguang: init failed: {s}\n", .{@errorName(err)}) catch "liuguang: init failed\n";
        _ = linux.write(2, msg.ptr, msg.len);
        return 1;
    };
    daemon.runLoop();
    daemon.deinit();
    if (media.webEverStarted()) std.c._Exit(0);
    return 0;
}

fn dupShmImage(src: media.ShmImage) ?media.ShmImage {
    const fd_rc = linux.fcntl(src.fd, linux.F.DUPFD_CLOEXEC, 3);
    if (linux.errno(fd_rc) != .SUCCESS) return null;
    var cp = src;
    cp.fd = @intCast(fd_rc);
    return cp;
}

fn presentFrameShow(wl: *wayland.WaylandHost, outs: []*wayland.WlOutput, frame: media.DecodedFrame, dec: *media.VideoDecoder) void {
    switch (frame) {
        .vk_slot => |vs| for (outs) |o| {
            _ = wl.presentExportSlot(o, vs.info);
        },
        .dmabuf => |dm| {
            const first = if (outs.len > 0) outs[0] else null;
            if (first == null or !wl.presentDmaBuf(first.?, dm.desc, dm.av_frame, dm.visible_w, dm.visible_h)) {
                var d = dm.desc;
                d.closeFds();
                dec.notifyDmabufRejected();
                media.freeAvFrame(dm.av_frame);
            }
        },
        .shm => |sm| {
            var base = sm.img;
            defer base.deinit();
            for (outs) |o| {
                const cp = dupShmImage(base) orelse continue;
                if (!wl.presentShm(o, cp)) {
                    var tmp = cp;
                    tmp.deinit();
                }
            }
        },
    }
}

fn onWebPointer(ctx: ?*anyopaque, out: *wayland.WlOutput, kind: u8, x: f64, y: f64, button: u32, time_ms: u32, dx: f64, dy: f64) callconv(.c) void {
    const self: *Daemon = @ptrCast(@alignCast(ctx orelse return));
    for (self.channels.items) |*ch| {
        if (ch.wl_out != out or ch.kind != .web) continue;
        if (ch.decoder) |*dec| dec.sendPointer(kind, x, y, button, time_ms, dx, dy);
    }
}

fn runShow(
    gpa: std.mem.Allocator,
    env: *const std.process.Environ.Map,
    persona: Persona,
    cfg_ov: ?[]const u8,
    backend_arg: ?[]const u8,
    dev_init: ?[]const u8,
    layer_init: ?[]const u8,
    ns_init: ?[]const u8,
    args: []const []const u8,
) u8 {
    var cfg_buf: [4096]u8 = undefined;
    var loaded_cfg: ?cfg.Config = blk: {
        const cp = if (cfg_ov) |p| p else persona.configPathBuf(&cfg_buf, env) catch break :blk null;
        break :blk cfg.Config.loadFile(gpa, cp) catch null;
    };
    defer if (loaded_cfg) |*lc| lc.deinit(gpa);
    var path: ?[]const u8 = null;
    var out_name: ?[]const u8 = null;
    var dev_spec: []const u8 = dev_init orelse (if (loaded_cfg) |*lc| lc.display_device else "auto");
    var mode_spec: []const u8 = if (loaded_cfg) |*lc| lc.display_mode else "preferred";
    var layer_spec: []const u8 = layer_init orelse (if (loaded_cfg) |*lc| lc.display_layer else "bottom");
    var ns_spec: ?[]const u8 = ns_init;
    var fit_ov: ?cfg.FitMode = null;
    var zoom_ov: ?f64 = null;
    var ox_ov: ?f64 = null;
    var oy_ov: ?f64 = null;
    var rot_ov: ?cfg.Rotation = null;
    var bri_ov: ?f64 = null;
    var j: usize = 0;
    while (j < args.len) : (j += 1) {
        if (cfg.takeOpt(args, &j, "--output")) |v| {
            out_name = v orelse return 2;
        } else if (cfg.takeOpt(args, &j, "--device")) |v| {
            dev_spec = v orelse return 2;
        } else if (cfg.takeOpt(args, &j, "--mode")) |v| {
            mode_spec = v orelse return 2;
        } else if (cfg.takeOpt(args, &j, "--layer")) |v| {
            layer_spec = cfg.matchOneOf(v orelse return 2, &.{ "bottom", "background" }) orelse return 2;
        } else if (cfg.takeOpt(args, &j, "--namespace")) |v| {
            ns_spec = v orelse return 2;
        } else if (cfg.takeOpt(args, &j, "--fit")) |v| {
            fit_ov = cfg.FitMode.parse(v orelse return 2) orelse return 2;
        } else if (cfg.takeOpt(args, &j, "--zoom")) |v| {
            zoom_ov = std.fmt.parseFloat(f64, v orelse return 2) catch return 2;
        } else if (cfg.takeOpt(args, &j, "--offset-x")) |v| {
            ox_ov = std.fmt.parseFloat(f64, v orelse return 2) catch return 2;
        } else if (cfg.takeOpt(args, &j, "--offset-y")) |v| {
            oy_ov = std.fmt.parseFloat(f64, v orelse return 2) catch return 2;
        } else if (cfg.takeOpt(args, &j, "--rotation")) |v| {
            rot_ov = cfg.Rotation.parse(v orelse return 2) orelse return 2;
        } else if (cfg.takeOpt(args, &j, "--brightness")) |v| {
            const bv = std.fmt.parseFloat(f64, v orelse return 2) catch return 2;
            if (!(bv >= cfg.MIN_BRIGHTNESS and bv <= cfg.MAX_BRIGHTNESS)) return 2;
            bri_ov = bv;
        } else if (path == null) {
            path = args[j];
        } else return 2;
    }
    const media_path = path orelse return 2;
    const kind = pg.classifyPath(media_path) orelse .image;
    var tr: wayland.OutputTransform = .{};
    if (loaded_cfg) |*lc| {
        if (out_name) |on| {
            if (lc.findOutput(on)) |oc| tr = oc.toTransform();
        } else if (lc.outputs.items.len > 0) {
            tr = lc.outputs.items[0].toTransform();
        }
    }
    if (fit_ov) |v| tr.fit = v;
    if (zoom_ov) |v| tr.zoom = v;
    if (ox_ov) |v| tr.offset_x = v;
    if (oy_ov) |v| tr.offset_y = v;
    if (rot_ov) |v| tr.rotation = v;
    if (bri_ov) |v| tr.brightness = v;
    const backend_conf = if (loaded_cfg) |*lc| lc.display_backend else "auto";
    const bkind = BackendKind.resolve(backend_arg, backend_conf, env, false);
    if (bkind == .drm) {
        const dh = drm_kms.DrmHost.open(gpa, dev_spec, mode_spec) catch return 1;
        defer dh.deinit();
        const out = dh.findOutput(out_name) orelse return 1;
        out.transform = tr;
        var img = media.decodeImageToShm(gpa, media_path, 3840, 2160, cfg.paperParamsFor(tr.paper_filter, tr.filter_intensity)) catch return 1;
        defer img.deinit();
        Daemon.presentShmToDrm(dh, out, img) catch return 1;
        var lp = loop.Loop.init() catch return 1;
        defer lp.deinit();
        const sfd = loop.signalCreate() catch return 1;
        defer _ = linux.close(sfd);
        lp.add(sfd, linux.EPOLL.IN, 1) catch {};
        var evs: [4]linux.epoll_event = undefined;
        while (true) for (lp.wait(&evs, -1)) |ev| if (ev.data.u64 == 1) return 0;
    }
    const ns_final = ns_spec orelse (if (std.ascii.eqlIgnoreCase(layer_spec, "background")) "liuguang-bg" else "liuguang-show");
    const wl = wayland.WaylandHost.initWith(gpa, layer_spec, ns_final) catch return 1;
    defer wl.deinit();
    var targets: [16]*wayland.WlOutput = undefined;
    var n_targets: usize = 0;
    if (out_name) |on| {
        targets[0] = wl.findOutput(on) orelse return 1;
        n_targets = 1;
    } else {
        for (wl.outputs.items) |o| {
            if (n_targets < targets.len) {
                targets[n_targets] = o;
                n_targets += 1;
            }
        }
    }
    if (n_targets == 0) return 1;
    for (targets[0..n_targets]) |o| o.transform = tr;
    var lp = loop.Loop.init() catch return 1;
    defer lp.deinit();
    const sfd = loop.signalCreate() catch return 1;
    defer _ = linux.close(sfd);
    lp.add(sfd, linux.EPOLL.IN, 1) catch {};
    lp.add(wl.fd(), linux.EPOLL.IN, 2) catch {};
    const va_hint = if (loaded_cfg) |*lc| effectiveVaHint(lc) else "auto";
    var vk = vk_video.VkVideoContext.init(va_hint);
    defer vk.deinit();
    var va = vaapi.VaRuntime.init(va_hint);
    defer va.deinit();
    var vdec: ?media.VideoDecoder = null;
    defer if (vdec) |*d| d.deinit();
    const frame_tfd = loop.timerCreate() catch -1;
    defer if (frame_tfd >= 0) {
        _ = linux.close(frame_tfd);
    };
    if (kind == .image) {
        var img = media.decodeImageToShm(gpa, media_path, 3840, 2160, cfg.paperParamsFor(tr.paper_filter, tr.filter_intensity)) catch return 1;
        defer img.deinit();
        for (targets[0..n_targets]) |o| {
            const cp = dupShmImage(img) orelse continue;
            if (!wl.presentShm(o, cp)) {
                var tmp = cp;
                tmp.deinit();
            }
        }
    } else {
        const pref = if (loaded_cfg) |*lc| lc.preferred_decoder else "auto";
        const rgb_p = if (loaded_cfg) |*lc| vaapi.RgbPolicy.parse(lc.video_dmabuf_rgb) else .auto;
        const fps_lim: u32 = if (loaded_cfg) |*lc| lc.video_fps_limit else 0;
        const allow_vk = !media.isVulkanEnvDisabled(env.get("LIUGUANG_VIDEO_VULKAN")) and !std.ascii.eqlIgnoreCase(pref, "software");
        var dec = media.VideoDecoder.open(gpa, media_path, &vk, &va, fps_lim, true, rgb_p, Daemon.compositorNeedsRgb(env), allow_vk, true, pref, wl.dmabufHints(), 0, 0) catch return 1;
        dec.setLoopOnEof(true);
        dec.setPaperFilter(cfg.paperParamsFor(tr.paper_filter, tr.filter_intensity));
        vdec = dec;
        if (frame_tfd >= 0) {
            lp.add(frame_tfd, linux.EPOLL.IN, 3) catch {};
            loop.timerArmOnceNs(frame_tfd, 1_000_000);
        }
    }
    var evs: [8]linux.epoll_event = undefined;
    while (true) {
        wl.flush();
        for (lp.wait(&evs, -1)) |ev| {
            if (ev.data.u64 == 1) return 0;
            if (ev.data.u64 == 2 and !wl.dispatchPending()) return 0;
            if (ev.data.u64 == 3) {
                _ = loop.timerDrain(frame_tfd);
                if (vdec) |*dec| {
                    var busy: u8 = 0;
                    for (targets[0..n_targets]) |o| busy |= o.busyMask();
                    if (dec.nextFrame(busy)) |frame| {
                        presentFrameShow(wl, targets[0..n_targets], frame, dec);
                        loop.timerArmOnceNs(frame_tfd, dec.frameIntervalNs());
                    } else |_| loop.timerArmOnceNs(frame_tfd, 33 * std.time.ns_per_ms);
                }
            }
        }
    }
}

/// Ignores system-persona default paths from shared config.toml when running in user persona
/// (upgrading from Rust v0.3.7, which wrote `/run/liuguang/control.sock` & `/var/lib/liuguang/state.json`).
fn resolveConfigPath(persona: Persona, cli_ov: ?[]const u8, cfg_val: ?[]const u8, sys_default: []const u8) ?[]const u8 {
    if (cli_ov) |v| return v;
    const raw = cfg_val orelse return null;
    if (raw.len == 0) return null;
    if (persona == .user and std.mem.eql(u8, raw, sys_default)) return null;
    return raw;
}

test "resolveConfigPath ignores system defaults in user persona" {
    try std.testing.expectEqual(@as(?[]const u8, null), resolveConfigPath(.user, null, "/run/liuguang/control.sock", "/run/liuguang/control.sock"));
    try std.testing.expectEqual(@as(?[]const u8, null), resolveConfigPath(.user, null, "/var/lib/liuguang/state.json", "/var/lib/liuguang/state.json"));
    try std.testing.expectEqualStrings("/tmp/custom.sock", resolveConfigPath(.user, null, "/tmp/custom.sock", "/run/liuguang/control.sock").?);
    try std.testing.expectEqualStrings("/run/liuguang/control.sock", resolveConfigPath(.system, null, "/run/liuguang/control.sock", "/run/liuguang/control.sock").?);
    try std.testing.expectEqualStrings("/tmp/cli.sock", resolveConfigPath(.user, "/tmp/cli.sock", "/tmp/custom.sock", "/run/liuguang/control.sock").?);
}

test "pauseUnloadDelayNs keeps immediate gpu_memory unload and 5s game/fullscreen grace" {
    try std.testing.expectEqual(@as(u64, 0), Daemon.pauseUnloadDelayNs("gpu_memory"));
    try std.testing.expectEqual(@as(u64, 5 * std.time.ns_per_s), Daemon.pauseUnloadDelayNs("game_running"));
    try std.testing.expectEqual(@as(u64, 5 * std.time.ns_per_s), Daemon.pauseUnloadDelayNs("fullscreen"));
    try std.testing.expectEqual(@as(u64, 20 * std.time.ns_per_s), Daemon.pauseUnloadDelayNs("user"));
}

test {
    _ = drm_kms;
    _ = vaapi;
    _ = media;
    _ = transcode;
    _ = library;
    _ = policy;
    _ = @import("thumb.zig");
    _ = @import("mp4.zig");
}
