// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const core = @import("core");
const proto = core.protocol;
const ipc = core.ipc;
const loop = core.loop;
const proc = core.proc;
const icons = @import("icons.zig");
const theme = @import("theme.zig");
const state_mod = @import("state.zig");
extern "c" fn malloc_trim(pad: usize) c_int;
extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
pub const ReqKind = enum {
    refresh_all,
    poll_live,
    apply_wallpaper,
    pause,
    resume_play,
    next,
    set_pinned,
    set_transform,
    rescan,
    reload,
    save_config,
    add_source,
    remove_source,
    delete_media,
    prepare_media,
    create_playlist,
    save_playlist,
    delete_playlist,
    set_media_options,
    apply_settings,
    service_cmd,
    query_service,
    pick_folder,
    open_dir,
    thumb,
};
pub const WorkReq = struct {
    kind: ReqKind,
    arg1: ?[]u8 = null,
    arg2: ?[]u8 = null,
    static_arg: []const u8 = "",
    pin: bool = false,
    max_w: u32 = 400,
    max_h: u32 = 250,
    at_ms: u64 = 0,
    urgent: bool = true,
};
pub const DecodedThumb = struct {
    key: []u8,
    media_id_len: usize,
    width: u32,
    height: u32,
    rgba: []u8,
    accent: [3]u8,
    pub fn mediaId(self: *const DecodedThumb) []const u8 {
        return self.key[0..self.media_id_len];
    }
};
pub const PrepareStatus = enum { running, ready, failed };
pub const WorkerReply = union(enum) {
    status_json: []u8,
    media_json: []u8,
    sources_json: []u8,
    playlists_json: []u8,
    metrics_json: []u8,
    settings_json: []u8,
    thumb: DecodedThumb,
    service_state: struct { active: bool, enabled: bool },
    picked_dir: []u8,
    prepare_state: struct { state: PrepareStatus, progress: u8 },
    daemon_offline: void,
    toast: state_mod.ToastKind,
};
/// Dual-lane background worker (urgent commands never block behind thumbnails!).
/// Wakes UI epoll via eventfd -> 0% idle CPU polling!
pub const IpcWorker = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    socket_path: []const u8,
    config_path: []const u8,
    wake_fd: i32,
    lang: std.atomic.Value(u8) = std.atomic.Value(u8).init(@backingInt(core.locale.Lang.en)),
    stop: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    mu: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,
    urgent_q: std.ArrayList(WorkReq) = .empty,
    thumb_q: std.ArrayList(WorkReq) = .empty,
    replies: std.ArrayList(WorkerReply) = .empty,
    thread: ?std.Thread = null,
    pub fn spawn(gpa: std.mem.Allocator, io: std.Io, socket_path: []const u8, config_path: []const u8, lang: core.locale.Lang) !*IpcWorker {
        const w = try gpa.create(IpcWorker);
        errdefer gpa.destroy(w);
        const efd = try loop.eventCreate();
        w.* = .{
            .gpa = gpa,
            .io = io,
            .socket_path = socket_path,
            .config_path = config_path,
            .wake_fd = efd,
            .lang = std.atomic.Value(u8).init(@backingInt(lang)),
        };
        w.thread = try std.Thread.spawn(.{ .stack_size = 512 * 1024 }, runThread, .{w});
        return w;
    }
    pub fn setLang(self: *IpcWorker, lang: core.locale.Lang) void {
        self.lang.store(@backingInt(lang), .release);
    }
    fn currentLang(self: *const IpcWorker) core.locale.Lang {
        return @fromBackingInt(@intCast(self.lang.load(.acquire)));
    }
    pub fn deinit(self: *IpcWorker) void {
        self.stop.store(true, .release);
        self.mu.lockUncancelable(self.io);
        self.cond.broadcast(self.io);
        self.mu.unlock(self.io);
        if (self.thread) |t| t.join();
        for (self.urgent_q.items) |r| self.freeReq(r);
        self.urgent_q.deinit(self.gpa);
        for (self.thumb_q.items) |r| self.freeReq(r);
        self.thumb_q.deinit(self.gpa);
        for (self.replies.items) |rep| self.freeReply(rep);
        self.replies.deinit(self.gpa);
        _ = std.os.linux.close(self.wake_fd);
        self.gpa.destroy(self);
    }
    fn freeReq(self: *IpcWorker, r: WorkReq) void {
        if (r.arg1) |s| self.gpa.free(s);
        if (r.arg2) |s| self.gpa.free(s);
    }
    pub fn freeReply(self: *IpcWorker, rep: WorkerReply) void {
        switch (rep) {
            .status_json, .media_json, .sources_json, .playlists_json, .metrics_json, .settings_json, .picked_dir => |s| self.gpa.free(s),
            .thumb => |t| {
                self.gpa.free(t.key);
                self.gpa.free(t.rgba);
            },
            .prepare_state, .service_state, .daemon_offline, .toast => {},
        }
    }
    pub fn enqueueArgs(
        self: *IpcWorker,
        kind: ReqKind,
        a1: ?[]const u8,
        a2: ?[]const u8,
        opts: struct { pin: bool = false, max_w: u32 = 400, max_h: u32 = 250, at_ms: u64 = 0, urgent: bool = true },
    ) void {
        const d1: ?[]u8 = if (a1) |s| (core.pathguard.fmtInto(self.gpa, "{s}", .{s}) catch return) else null;
        const d2: ?[]u8 = if (a2) |s| (core.pathguard.fmtInto(self.gpa, "{s}", .{s}) catch {
            if (d1) |x| self.gpa.free(x);
            return;
        }) else null;
        self.enqueue(.{
            .kind = kind,
            .arg1 = d1,
            .arg2 = d2,
            .pin = opts.pin,
            .max_w = opts.max_w,
            .max_h = opts.max_h,
            .at_ms = opts.at_ms,
            .urgent = opts.urgent,
        });
    }
    pub fn enqueue(self: *IpcWorker, req: WorkReq) void {
        self.mu.lockUncancelable(self.io);
        defer self.mu.unlock(self.io);
        if (req.urgent) {
            self.urgent_q.append(self.gpa, req) catch {
                self.freeReq(req);
                return;
            };
        } else {
            if (self.thumb_q.items.len >= 48) {
                self.freeReq(self.thumb_q.orderedRemove(0));
            }
            self.thumb_q.append(self.gpa, req) catch {
                self.freeReq(req);
                return;
            };
        }
        self.cond.signal(self.io);
    }
    pub fn drainReplies(self: *IpcWorker, out: *std.ArrayList(WorkerReply)) void {
        _ = loop.eventDrain(self.wake_fd);
        self.mu.lockUncancelable(self.io);
        defer self.mu.unlock(self.io);
        for (self.replies.items) |rep| out.append(self.gpa, rep) catch self.freeReply(rep);
        self.replies.clearRetainingCapacity();
    }
    fn pushReply(self: *IpcWorker, rep: WorkerReply) void {
        self.mu.lockUncancelable(self.io);
        self.replies.append(self.gpa, rep) catch self.freeReply(rep);
        self.mu.unlock(self.io);
        loop.eventSignal(self.wake_fd);
    }
    fn runThread(self: *IpcWorker) void {
        var did_work = false;
        while (!self.stop.load(.acquire)) {
            var next_req: ?WorkReq = null;
            self.mu.lockUncancelable(self.io);
            if (did_work and self.urgent_q.items.len == 0 and self.thumb_q.items.len == 0) {
                self.mu.unlock(self.io);
                _ = malloc_trim(0);
                did_work = false;
                self.mu.lockUncancelable(self.io);
            }
            while (!self.stop.load(.acquire) and self.urgent_q.items.len == 0 and self.thumb_q.items.len == 0) {
                self.cond.waitUncancelable(self.io, &self.mu);
            }
            if (self.urgent_q.items.len > 0) {
                next_req = self.urgent_q.orderedRemove(0);
            } else if (self.thumb_q.items.len > 0) {
                // LIFO for background thumbnails: decode the latest visible viewport items first!
                next_req = self.thumb_q.pop();
            }
            self.mu.unlock(self.io);
            if (next_req) |req| {
                defer self.freeReq(req);
                did_work = true;
                self.process(req);
            }
        }
    }
    fn process(self: *IpcWorker, req: WorkReq) void {
        switch (req.kind) {
            .open_dir => {
                if (req.arg1) |dir| _ = proc.spawnDetached(&.{ "xdg-open", dir });
                return;
            },
            .pick_folder => {
                const title_arg = core.locale.pick(self.currentLang(), "--title=选择媒体目录", "--title=Select Media Folder");
                if (proc.runCapture(self.gpa, &.{ "zenity", "--file-selection", "--directory", title_arg }) orelse
                    proc.runCapture(self.gpa, &.{ "kdialog", "--getexistingdirectory" })) |dir|
                {
                    if (dir.len > 0) self.pushReply(.{ .picked_dir = dir }) else self.gpa.free(dir);
                } else self.pushToast(.no_folder_picker);
                return;
            },
            .query_service => {
                const st = self.queryServiceState();
                self.pushReply(.{ .service_state = .{ .active = st.active, .enabled = st.enabled } });
                return;
            },
            .service_cmd => {
                const act = if (req.static_arg.len > 0) req.static_arg else (req.arg1 orelse return);
                self.runServiceCmd(act);
                self.pushToast(.svc_done);
                const st = self.queryServiceState();
                self.pushReply(.{ .service_state = .{ .active = st.active, .enabled = st.enabled } });
                return;
            },
            else => {},
        }
        var client = ipc.Client.connect(self.socket_path, 4000) catch {
            if (req.kind == .apply_settings) {
                if (req.arg1) |sjson| {
                    self.saveSettingsOffline(sjson);
                    self.pushToast(.settings_saved);
                }
            } else if (req.kind == .refresh_all or req.kind == .poll_live) {
                self.pushReply(.daemon_offline);
            }
            return;
        };
        defer client.close();
        switch (req.kind) {
            .poll_live => {
                if (client.requestRaw(self.gpa, .status, "{}")) |s| self.pushReply(.{ .status_json = s }) else |_| {}
                if (client.requestRaw(self.gpa, .get_metrics, "{}")) |m| self.pushReply(.{ .metrics_json = m }) else |_| {}
            },
            .refresh_all => {
                if (client.requestRaw(self.gpa, .status, "{}")) |s| self.pushReply(.{ .status_json = s }) else |_| {}
                self.fetchMedia(&client);
                if (client.requestRaw(self.gpa, .list_sources, "{}")) |s| self.pushReply(.{ .sources_json = s }) else |_| {}
                if (client.requestRaw(self.gpa, .list_playlists, "{}")) |p| self.pushReply(.{ .playlists_json = p }) else |_| {}
                if (client.requestRaw(self.gpa, .get_metrics, "{}")) |m| self.pushReply(.{ .metrics_json = m }) else |_| {}
                self.fetchSettings(&client);
            },
            .apply_wallpaper => {
                const path = req.arg1 orelse return;
                var pb: std.Io.Writer.Allocating = .init(self.gpa);
                defer pb.deinit();
                pb.writer.writeAll("{\"path\":") catch return;
                core.config.writeJsonStr(&pb.writer, path) catch return;
                if (req.arg2) |o| {
                    pb.writer.writeAll(",\"output\":") catch return;
                    core.config.writeJsonStr(&pb.writer, o) catch return;
                }
                if (req.pin) pb.writer.writeAll(",\"pin\":true") catch return;
                pb.writer.writeByte('}') catch return;
                const r = client.requestRaw(self.gpa, .set_wallpaper, pb.written()) catch return;
                self.gpa.free(r);
                self.pushToast(if (req.pin) .applied_pinned else .applied);
                if (client.requestRaw(self.gpa, .status, "{}")) |s| self.pushReply(.{ .status_json = s }) else |_| {}
            },
            .pause, .resume_play, .next => {
                const m: proto.Method = switch (req.kind) {
                    .pause => .pause,
                    .resume_play => .resume_play,
                    else => .next,
                };
                var pb: std.Io.Writer.Allocating = .init(self.gpa);
                defer pb.deinit();
                if (req.arg1) |o| {
                    pb.writer.writeAll("{\"output\":") catch return;
                    core.config.writeJsonStr(&pb.writer, o) catch return;
                    pb.writer.writeByte('}') catch return;
                } else pb.writer.writeAll("{}") catch return;
                const r = client.requestRaw(self.gpa, m, pb.written()) catch return;
                self.gpa.free(r);
                if (client.requestRaw(self.gpa, .status, "{}")) |s| self.pushReply(.{ .status_json = s }) else |_| {}
            },
            .set_pinned => {
                var pb: std.Io.Writer.Allocating = .init(self.gpa);
                defer pb.deinit();
                pb.writer.print("{{\"pinned\":{}", .{req.pin}) catch return;
                if (req.arg1) |o| {
                    pb.writer.writeAll(",\"output\":") catch return;
                    core.config.writeJsonStr(&pb.writer, o) catch return;
                }
                pb.writer.writeByte('}') catch return;
                const r = client.requestRaw(self.gpa, .set_pinned, pb.written()) catch return;
                self.gpa.free(r);
                self.pushToast(if (req.pin) .pinned else .unpinned);
                if (client.requestRaw(self.gpa, .status, "{}")) |s| self.pushReply(.{ .status_json = s }) else |_| {}
            },
            .set_transform => {
                const params = req.arg1 orelse return;
                const r = client.requestRaw(self.gpa, .set_output_transform, params) catch return;
                self.gpa.free(r);
            },
            .rescan => {
                const r = client.requestRaw(self.gpa, .rescan_library, "{}") catch return;
                self.gpa.free(r);
                self.fetchMedia(&client);
                self.pushToast(.rescan_done);
            },
            .reload => {
                const r = client.requestRaw(self.gpa, .reload, "{}") catch return;
                self.gpa.free(r);
                if (client.requestRaw(self.gpa, .status, "{}")) |s| self.pushReply(.{ .status_json = s }) else |_| {}
                if (client.requestRaw(self.gpa, .list_sources, "{}")) |s| self.pushReply(.{ .sources_json = s }) else |_| {}
                self.fetchSettings(&client);
                self.pushToast(.reload_done);
            },
            .save_config => {
                const r = client.requestRaw(self.gpa, .save_config, "{}") catch return;
                self.gpa.free(r);
            },
            .add_source => {
                const path = req.arg1 orelse return;
                const p = self.json2("path", path, "kind", req.arg2 orelse "image") orelse return;
                defer self.gpa.free(p);
                self.reqDrop(&client, .add_source, p);
                self.reqDrop(&client, .save_config, "{}");
                self.fetchSourcesAndMedia(&client);
                self.pushToast(.src_added);
            },
            .remove_source => {
                const p = self.json1("source_id", req.arg1 orelse return) orelse return;
                defer self.gpa.free(p);
                self.reqDrop(&client, .remove_source, p);
                self.reqDrop(&client, .save_config, "{}");
                self.fetchSourcesAndMedia(&client);
                self.pushToast(.src_removed);
            },
            .delete_media => {
                const p = self.json1("path", req.arg1 orelse return) orelse return;
                defer self.gpa.free(p);
                self.reqDrop(&client, .delete_media, p);
                self.fetchMedia(&client);
                if (client.requestRaw(self.gpa, .status, "{}")) |s| self.pushReply(.{ .status_json = s }) else |_| {}
                self.pushToast(.media_removed);
            },
            .prepare_media => {
                const p = self.json1("path", req.arg1 orelse return) orelse return;
                defer self.gpa.free(p);
                const raw = client.requestRaw(self.gpa, .prepare_media, p) catch return;
                defer self.gpa.free(raw);
                const parsed = std.json.parseFromSlice(std.json.Value, self.gpa, raw, .{}) catch return;
                defer parsed.deinit();
                if (parsed.value == .object) if (parsed.value.object.get("result")) |rv| if (rv == .object) {
                    const st_s = if (rv.object.get("state")) |v| if (v == .string) v.string else "ready" else "ready";
                    const prog: u8 = if (rv.object.get("progress")) |v| if (v == .integer) @intCast(std.math.clamp(v.integer, 0, 100)) else 100 else 100;
                    const ps: PrepareStatus = if (std.mem.eql(u8, st_s, "ready")) .ready else if (std.mem.eql(u8, st_s, "failed")) .failed else .running;
                    self.pushReply(.{ .prepare_state = .{ .state = ps, .progress = prog } });
                };
            },
            .create_playlist => {
                var pb: std.Io.Writer.Allocating = .init(self.gpa);
                defer pb.deinit();
                pb.writer.writeAll("{\"name\":") catch return;
                const def_pl = core.locale.pick(self.currentLang(), "新建播放列表", "New Playlist");
                const pname = if (req.static_arg.len > 0) req.static_arg else (req.arg1 orelse def_pl);
                core.config.writeJsonStr(&pb.writer, pname) catch return;
                pb.writer.writeAll(",\"entries\":[],\"mode\":\"sequential\",\"interval_seconds\":30,\"on_video_end\":\"next\",\"no_repeat\":false}") catch return;
                self.reqDrop(&client, .update_playlist, pb.written());
                if (client.requestRaw(self.gpa, .list_playlists, "{}")) |pl| self.pushReply(.{ .playlists_json = pl }) else |_| {}
                self.pushToast(.playlist_created);
            },
            .save_playlist => {
                self.reqDrop(&client, .update_playlist, req.arg1 orelse return);
                self.reqDrop(&client, .save_config, "{}");
                if (client.requestRaw(self.gpa, .list_playlists, "{}")) |pl| self.pushReply(.{ .playlists_json = pl }) else |_| {}
                self.pushToast(.playlist_saved);
            },
            .delete_playlist => {
                const p = self.json1("playlist_id", req.arg1 orelse return) orelse return;
                defer self.gpa.free(p);
                self.reqDrop(&client, .delete_playlist, p);
                if (client.requestRaw(self.gpa, .list_playlists, "{}")) |pl| self.pushReply(.{ .playlists_json = pl }) else |_| {}
                self.pushToast(.playlist_deleted);
            },
            .set_media_options => self.reqDrop(&client, .set_media_options, req.arg1 orelse return),
            .apply_settings => {
                const sjson = req.arg1 orelse return;
                if (client.requestRaw(self.gpa, .set_settings, sjson)) |resp| {
                    if (std.mem.indexOf(u8, resp, "\"ok\":true") != null) {
                        self.pushReply(.{ .settings_json = resp });
                        self.pushToast(.settings_saved);
                        return;
                    }
                    self.gpa.free(resp);
                } else |_| {}
                // Fallback for older daemons (e.g. Rust v0.3.7) without set_settings RPC.
                self.saveSettingsOffline(sjson);
                if (req.arg2) |mjson| self.reqDrop(&client, .set_media_options, mjson);
                self.reqDrop(&client, .reload, "{}");
                self.pushToast(.settings_saved);
            },
            .thumb => {
                const id = req.arg1 orelse return;
                var pb: std.Io.Writer.Allocating = .init(self.gpa);
                defer pb.deinit();
                pb.writer.writeAll("{\"id\":") catch return;
                core.config.writeJsonStr(&pb.writer, id) catch return;
                pb.writer.print(",\"max_width\":{d},\"max_height\":{d},\"at_ms\":{d}}}", .{ req.max_w, req.max_h, req.at_ms }) catch return;
                const raw = client.requestRaw(self.gpa, .get_thumbnail, pb.written()) catch return;
                defer self.gpa.free(raw);
                const parsed = std.json.parseFromSlice(std.json.Value, self.gpa, raw, .{}) catch return;
                defer parsed.deinit();
                if (parsed.value != .object) return;
                const res = parsed.value.object.get("result") orelse return;
                if (res != .object) return;
                const b64_v = res.object.get("data_b64") orelse res.object.get("png_base64") orelse res.object.get("data_base64") orelse return;
                if (b64_v != .string) return;
                const dec_len = std.base64.standard.Decoder.calcSizeForSlice(b64_v.string) catch return;
                const png_bytes = self.gpa.alloc(u8, dec_len) catch return;
                defer self.gpa.free(png_bytes);
                std.base64.standard.Decoder.decode(png_bytes, b64_v.string) catch return;
                const img = icons.decodePngPremul(self.gpa, png_bytes) catch return;
                const accent = theme.extractAccentColor(img.rgba);
                const key = core.pathguard.fmtInto(self.gpa, "{s}@{d}", .{ id, req.at_ms }) catch {
                    self.gpa.free(img.rgba);
                    return;
                };
                self.pushReply(.{ .thumb = .{
                    .key = key,
                    .media_id_len = id.len,
                    .width = img.width,
                    .height = img.height,
                    .rgba = img.rgba,
                    .accent = accent,
                } });
            },
            else => {},
        }
    }
    fn reqDrop(self: *IpcWorker, client: *ipc.Client, m: proto.Method, params: []const u8) void {
        if (client.requestRaw(self.gpa, m, params)) |r| self.gpa.free(r) else |_| {}
    }
    fn fetchMedia(self: *IpcWorker, client: *ipc.Client) void {
        if (client.fetchMergedMediaJson(self.gpa, 500)) |m| self.pushReply(.{ .media_json = m }) else |_| {}
    }
    fn fetchSettings(self: *IpcWorker, client: *ipc.Client) void {
        if (client.requestRaw(self.gpa, .get_settings, "{}")) |s| {
            if (std.mem.indexOf(u8, s, "\"ok\":true") != null) {
                self.pushReply(.{ .settings_json = s });
                return;
            }
            self.gpa.free(s);
        } else |_| {}
        if (client.requestRaw(self.gpa, .get_media_options, "{}")) |mo| {
            if (std.mem.indexOf(u8, mo, "\"ok\":true") != null) {
                self.pushReply(.{ .settings_json = mo });
            } else self.gpa.free(mo);
        } else |_| {}
    }
    fn saveSettingsOffline(self: *IpcWorker, settings_json: []const u8) void {
        const parsed = std.json.parseFromSlice(std.json.Value, self.gpa, settings_json, .{}) catch return;
        defer parsed.deinit();
        if (parsed.value != .object) return;
        var conf = core.config.Config.loadFile(self.gpa, self.config_path) catch return;
        defer conf.deinit(self.gpa);
        state_mod.applySettingsObj(self.gpa, &conf, parsed.value.object);
        conf.saveAtomic(self.gpa, self.config_path) catch {};
    }
    fn queryServiceState(self: *const IpcWorker) struct { active: bool, enabled: bool } {
        if (proc.hasSystemdUserSession()) {
            return .{
                .active = proc.runExit0(&.{ "systemctl", "--user", "is-active", "--quiet", "liuguang.service" }),
                .enabled = proc.runExit0(&.{ "systemctl", "--user", "is-enabled", "--quiet", "liuguang.service" }),
            };
        }
        const active = if (ipc.Client.connect(self.socket_path, 400)) |cl_in| blk: {
            var cl = cl_in;
            cl.close();
            break :blk true;
        } else |_| false;
        return .{ .active = active, .enabled = isDaemonAutostartEnabled() };
    }
    fn stopDaemonDirect(self: *const IpcWorker) void {
        var cl = ipc.Client.connect(self.socket_path, 400) catch return;
        const pid_opt = ipc.peerPid(cl.fd);
        cl.close();
        if (pid_opt) |pid| {
            if (pid > 1) {
                _ = linux.kill(pid, linux.SIG.TERM);
                var ts: linux.timespec = .{ .sec = 0, .nsec = 150 * std.time.ns_per_ms };
                _ = linux.nanosleep(&ts, null);
            }
        }
    }
    fn startDaemonDirect(self: *const IpcWorker) void {
        var bbuf: [512]u8 = undefined;
        const bin: []const u8 = proc.siblingBinBuf(&bbuf, "liuguang") orelse "liuguang";
        _ = proc.spawnDetached(&.{ bin, "--socket", self.socket_path, "--config", self.config_path });
        var ts: linux.timespec = .{ .sec = 0, .nsec = 150 * std.time.ns_per_ms };
        _ = linux.nanosleep(&ts, null);
    }
    fn runServiceCmd(self: *const IpcWorker, act: []const u8) void {
        if (proc.hasSystemdUserSession()) {
            if (std.mem.eql(u8, act, "start")) _ = proc.runExit0(&.{ "systemctl", "--user", "start", "liuguang.service" }) else if (std.mem.eql(u8, act, "restart")) _ = proc.runExit0(&.{ "systemctl", "--user", "restart", "liuguang.service" }) else if (std.mem.eql(u8, act, "stop")) _ = proc.runExit0(&.{ "systemctl", "--user", "stop", "liuguang.service" }) else if (std.mem.eql(u8, act, "enable")) _ = proc.runExit0(&.{ "systemctl", "--user", "enable", "--now", "liuguang.service" }) else if (std.mem.eql(u8, act, "disable")) _ = proc.runExit0(&.{ "systemctl", "--user", "disable", "liuguang.service" }) else if (std.mem.eql(u8, act, "setup")) _ = proc.runExit0(&.{ "systemctl", "--user", "daemon-reload" });
            return;
        }
        if (std.mem.eql(u8, act, "start")) {
            self.startDaemonDirect();
        } else if (std.mem.eql(u8, act, "stop")) {
            self.stopDaemonDirect();
        } else if (std.mem.eql(u8, act, "restart")) {
            self.stopDaemonDirect();
            self.startDaemonDirect();
        } else if (std.mem.eql(u8, act, "enable")) {
            setDaemonAutostart(self.gpa, true);
            if (!self.queryServiceState().active) self.startDaemonDirect();
        } else if (std.mem.eql(u8, act, "disable")) {
            setDaemonAutostart(self.gpa, false);
        }
    }
    fn fetchSourcesAndMedia(self: *IpcWorker, client: *ipc.Client) void {
        if (client.requestRaw(self.gpa, .list_sources, "{}")) |s| self.pushReply(.{ .sources_json = s }) else |_| {}
        self.fetchMedia(client);
    }
    fn json1(self: *IpcWorker, k: []const u8, v: []const u8) ?[]u8 {
        var pb: std.Io.Writer.Allocating = .init(self.gpa);
        errdefer pb.deinit();
        pb.writer.print("{{\"{s}\":", .{k}) catch return null;
        core.config.writeJsonStr(&pb.writer, v) catch return null;
        pb.writer.writeByte('}') catch return null;
        return pb.toOwnedSlice() catch null;
    }
    fn json2(self: *IpcWorker, k1: []const u8, v1: []const u8, k2: []const u8, v2: []const u8) ?[]u8 {
        var pb: std.Io.Writer.Allocating = .init(self.gpa);
        errdefer pb.deinit();
        pb.writer.print("{{\"{s}\":", .{k1}) catch return null;
        core.config.writeJsonStr(&pb.writer, v1) catch return null;
        pb.writer.print(",\"{s}\":", .{k2}) catch return null;
        core.config.writeJsonStr(&pb.writer, v2) catch return null;
        pb.writer.writeByte('}') catch return null;
        return pb.toOwnedSlice() catch null;
    }
    fn pushToast(self: *IpcWorker, kind: state_mod.ToastKind) void {
        self.pushReply(.{ .toast = kind });
    }
};

fn daemonAutostartPathBuf(buf: *[4096]u8) ?[:0]const u8 {
    if (getenv("XDG_CONFIG_HOME")) |xc| {
        const x = std.mem.span(xc);
        if (x.len > 0) return core.pathguard.fmtZ(buf, "{s}/autostart/liuguang-daemon.desktop", .{std.mem.trimEnd(u8, x, "/")}) catch null;
    }
    const hc = getenv("HOME") orelse return null;
    const h = std.mem.span(hc);
    if (h.len == 0) return null;
    return core.pathguard.fmtZ(buf, "{s}/.config/autostart/liuguang-daemon.desktop", .{std.mem.trimEnd(u8, h, "/")}) catch null;
}

fn isDaemonAutostartEnabled() bool {
    var pbuf: [4096]u8 = undefined;
    const p = daemonAutostartPathBuf(&pbuf) orelse return false;
    var fbuf: [4096]u8 = undefined;
    const bytes = core.pathguard.readFileBuf(&fbuf, p) catch return false;
    return std.mem.indexOf(u8, bytes, "Hidden=true") == null and std.mem.indexOf(u8, bytes, "X-GNOME-Autostart-enabled=false") == null;
}

fn setDaemonAutostart(gpa: std.mem.Allocator, on: bool) void {
    var pbuf: [4096]u8 = undefined;
    const p = daemonAutostartPathBuf(&pbuf) orelse return;
    if (on) {
        var bbuf: [512]u8 = undefined;
        const bin: []const u8 = proc.siblingBinBuf(&bbuf, "liuguang") orelse "liuguang";
        var cbuf: [1024]u8 = undefined;
        const content = std.fmt.bufPrint(&cbuf, "[Desktop Entry]\nType=Application\nName=Liuguang Daemon\nExec={s}\nX-GNOME-Autostart-enabled=true\n", .{bin}) catch return;
        core.pathguard.writeFileAtomic(gpa, p, content) catch {};
    } else _ = linux.unlink(p.ptr);
}
