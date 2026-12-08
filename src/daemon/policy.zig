// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const core = @import("core");
const cfg = core.config;
const pg = core.pathguard;
extern "c" fn opendir(name: [*:0]const u8) ?*anyopaque;
extern "c" fn readdir(dirp: *anyopaque) ?*Dirent;
extern "c" fn closedir(dirp: *anyopaque) c_int;
const Dirent = extern struct {
    d_ino: u64,
    d_off: i64,
    d_reclen: u16,
    d_type: u8,
    d_name: [256]u8,
};
pub const HyprMon = struct {
    name: [32]u8 = @splat(0),
    name_len: usize = 0,
    id: i64 = -1,
    active_ws: i64 = -999999,
    special_ws: i64 = -999999,
    has_special: bool = false,
    log_w: f64 = 0,
    log_h: f64 = 0,
    has_fs: bool = false,
    has_max: bool = false,
    pub fn nameSlice(self: *const HyprMon) []const u8 {
        return self.name[0..self.name_len];
    }
};
pub const WlOutState = struct {
    fullscreen: bool = false,
    maximized: bool = false,
    dpms_off: ?bool = null,
};
pub const CpuPressureReading = struct {
    active: bool = false,
    percent: f64 = 0.0,
    source: []const u8 = "psi",
    shedding: bool = false,
};
/// Event-driven Hyprland .socket2.sock + ground-truth .socket.sock + lazy sysfs resource policy monitor.
/// Zero subprocesses, zero background threads, 0 Hz when paused or static image.
pub const PolicyMonitor = struct {
    hypr_fd: i32 = -1,
    hypr_cmd_path: [108]u8 = @splat(0),
    hypr_cmd_len: usize = 0,
    hypr_line: [512]u8 = undefined,
    hypr_line_len: usize = 0,
    hypr_mons: [8]HyprMon = @splat(.{}),
    hypr_mon_cnt: usize = 0,
    hypr_fullscreen: bool = false,
    hypr_maximized: bool = false,
    wl_fullscreen: bool = false,
    wl_maximized: bool = false,
    display_off: bool = false,
    on_battery: bool = false,
    game_running: bool = false,
    game_hit_streak: u8 = 0,
    game_miss_streak: u8 = 0,
    gpu_pressure: bool = false,
    cpu_pressure: bool = false,
    cpu_reading: CpuPressureReading = .{},
    prev_cpu_ticks: u64 = 0,
    prev_cpu_ns: u64 = 0,
    self_cpu_pct: f64 = 0.0,
    pub fn init(gpa: std.mem.Allocator, env: *const std.process.Environ.Map) PolicyMonitor {
        var self: PolicyMonitor = .{};
        self.connectHypr(gpa, env);
        return self;
    }
    pub fn deinit(self: *PolicyMonitor) void {
        if (self.hypr_fd >= 0) {
            _ = linux.close(self.hypr_fd);
            self.hypr_fd = -1;
        }
    }
    pub fn hyprAuthoritative(self: *const PolicyMonitor) bool {
        return self.hypr_fd >= 0 and self.hypr_cmd_len > 0;
    }
    fn tryConnectHyprSig(self: *PolicyMonitor, gpa: std.mem.Allocator, xdg: []const u8, sig: []const u8) bool {
        var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
        _ = std.fmt.bufPrintSentinel(&addr.path, "{s}/hypr/{s}/.socket2.sock", .{ xdg, sig }, 0) catch return false;
        const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
        if (linux.errno(rc) != .SUCCESS) return false;
        const fd: i32 = @intCast(rc);
        const e = linux.errno(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un)));
        if (e != .SUCCESS and e != .INPROGRESS) {
            _ = linux.close(fd);
            return false;
        }
        if (std.fmt.bufPrint(&self.hypr_cmd_path, "{s}/hypr/{s}/.socket.sock", .{ xdg, sig })) |cp| {
            self.hypr_cmd_len = cp.len;
        } else |_| {}
        self.hypr_fd = fd;
        _ = self.refreshHyprState(gpa);
        return true;
    }
    fn connectHypr(self: *PolicyMonitor, gpa: std.mem.Allocator, env: *const std.process.Environ.Map) void {
        const xdg = env.get("XDG_RUNTIME_DIR") orelse "/run/user/1000";
        if (env.get("HYPRLAND_INSTANCE_SIGNATURE")) |sig| {
            if (self.tryConnectHyprSig(gpa, xdg, sig)) return;
        }
        var dbuf: [128]u8 = undefined;
        const hdir = std.fmt.bufPrintSentinel(&dbuf, "{s}/hypr", .{xdg}, 0) catch return;
        const dp = opendir(hdir.ptr) orelse return;
        defer _ = closedir(dp);
        while (readdir(dp)) |ent| {
            const name = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
            if (name.len == 0 or name[0] == '.') continue;
            if (self.tryConnectHyprSig(gpa, xdg, name)) return;
        }
    }
    fn queryHyprJson(self: *const PolicyMonitor, gpa: std.mem.Allocator, cmd: []const u8) ?[]u8 {
        if (self.hypr_cmd_len == 0) return null;
        var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
        _ = std.fmt.bufPrintSentinel(&addr.path, "{s}", .{self.hypr_cmd_path[0..self.hypr_cmd_len]}, 0) catch return null;
        const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        if (linux.errno(rc) != .SUCCESS) return null;
        const fd: i32 = @intCast(rc);
        defer _ = linux.close(fd);
        const tv: linux.timeval = .{ .sec = 0, .usec = 150_000 };
        _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.RCVTIMEO, std.mem.asBytes(&tv), @sizeOf(linux.timeval));
        _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.SNDTIMEO, std.mem.asBytes(&tv), @sizeOf(linux.timeval));
        if (linux.errno(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un))) != .SUCCESS) return null;
        var sent: usize = 0;
        while (sent < cmd.len) {
            const w = linux.write(fd, cmd[sent..].ptr, cmd.len - sent);
            if (linux.errno(w) != .SUCCESS or w == 0) return null;
            sent += w;
        }
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        while (out.items.len < 256 * 1024) {
            out.ensureUnusedCapacity(gpa, 4096) catch return null;
            const dst = out.unusedCapacitySlice()[0..4096];
            const r = linux.read(fd, dst.ptr, dst.len);
            if (linux.errno(r) != .SUCCESS or r == 0) break;
            out.items.len += r;
        }
        return out.toOwnedSlice(gpa) catch null;
    }
    pub fn refreshHyprState(self: *PolicyMonitor, gpa: std.mem.Allocator) bool {
        if (self.hypr_cmd_len == 0) return false;
        const mon_raw = self.queryHyprJson(gpa, "j/monitors") orelse return false;
        defer gpa.free(mon_raw);
        const cli_raw = self.queryHyprJson(gpa, "j/clients") orelse return false;
        defer gpa.free(cli_raw);
        var new_mons: [8]HyprMon = @splat(.{});
        const new_cnt = evaluateHyprJson(gpa, mon_raw, cli_raw, &new_mons) orelse return false;
        var any_fs = false;
        var any_max = false;
        for (new_mons[0..new_cnt]) |m| {
            if (m.has_fs) any_fs = true;
            if (m.has_max) any_max = true;
        }
        var changed = (any_fs != self.hypr_fullscreen) or (any_max != self.hypr_maximized) or (new_cnt != self.hypr_mon_cnt);
        if (!changed) for (0..new_cnt) |i| {
            if (new_mons[i].has_fs != self.hypr_mons[i].has_fs or new_mons[i].has_max != self.hypr_mons[i].has_max or
                !std.mem.eql(u8, new_mons[i].nameSlice(), self.hypr_mons[i].nameSlice()))
            {
                changed = true;
                break;
            }
        };
        self.hypr_mons = new_mons;
        self.hypr_mon_cnt = new_cnt;
        self.hypr_fullscreen = any_fs;
        self.hypr_maximized = any_max;
        return changed;
    }
    fn hyprLineRelevant(line: []const u8) bool {
        for ([_][]const u8{ "fullscreen>>", "workspace>>", "workspacev2>>", "focusedmon>>", "focusedmonv2>>", "activespecial>>", "activespecialv2>>", "openwindow>>", "closewindow>>", "movewindow>>", "movewindowv2>>" }) |pfx| {
            if (std.mem.startsWith(u8, line, pfx)) return true;
        }
        return false;
    }
    /// Reads pending events from Hyprland .socket2.sock non-blockingly and queries ground truth on relevant changes.
    pub fn drainHyprEvents(self: *PolicyMonitor, gpa: std.mem.Allocator) bool {
        if (self.hypr_fd < 0) return false;
        var dirty = false;
        var closed = false;
        var chunk: [4096]u8 = undefined;
        while (true) {
            const n = linux.read(self.hypr_fd, &chunk, chunk.len);
            const e = linux.errno(n);
            if (e == .AGAIN) break;
            if (e != .SUCCESS or n == 0) {
                _ = linux.close(self.hypr_fd);
                self.hypr_fd = -1;
                closed = true;
                break;
            }
            var start: usize = 0;
            while (std.mem.indexOfScalarPos(u8, chunk[0..n], start, '\n')) |nl| {
                const seg = chunk[start..nl];
                if (self.hypr_line_len == 0) {
                    if (hyprLineRelevant(seg)) dirty = true;
                } else {
                    for (seg) |b| if (self.hypr_line_len < self.hypr_line.len) {
                        self.hypr_line[self.hypr_line_len] = b;
                        self.hypr_line_len += 1;
                    };
                    if (hyprLineRelevant(self.hypr_line[0..self.hypr_line_len])) dirty = true;
                    self.hypr_line_len = 0;
                }
                start = nl + 1;
            }
            for (chunk[start..n]) |b| if (self.hypr_line_len < self.hypr_line.len) {
                self.hypr_line[self.hypr_line_len] = b;
                self.hypr_line_len += 1;
            };
        }
        if (closed) {
            self.hypr_fullscreen = false;
            self.hypr_maximized = false;
            self.hypr_mon_cnt = 0;
            self.hypr_line_len = 0;
            return true;
        }
        return if (dirty) self.refreshHyprState(gpa) else false;
    }
    pub fn sampleLazyResources(self: *PolicyMonitor, gpa: std.mem.Allocator, config: *const cfg.Config) void {
        self.sampleSelfCpu();
        if (self.hyprAuthoritative() and (self.hypr_fullscreen or self.hypr_maximized)) _ = self.refreshHyprState(gpa);
        self.display_off = if (config.pause_when_display_off) readSysfsDpmsOff("") else false;
        self.on_battery = if (config.pause_on_battery) readBatteryDischarging() else false;
        if (config.detect_games) {
            self.stepGameWatch(detectGameRunning(config));
        } else {
            self.game_running = false;
            self.game_hit_streak = 0;
            self.game_miss_streak = 0;
        }
        if (config.pause_when_gpu_memory_above > 0) {
            if (readVramPct()) |pct| {
                if (pct >= config.pause_when_gpu_memory_above) {
                    self.gpu_pressure = true;
                } else if (pct <= config.resume_when_gpu_memory_below) {
                    self.gpu_pressure = false;
                }
            }
        } else {
            self.gpu_pressure = false;
        }
        if (config.reduce_load_on_cpu_pressure) {
            self.cpu_reading = sampleCpuPressureWithHysteresis(self.cpu_pressure);
            self.cpu_pressure = self.cpu_reading.shedding;
        } else {
            self.cpu_reading = .{};
            self.cpu_pressure = false;
        }
    }
    pub fn stepGameWatch(self: *PolicyMonitor, hit: bool) void {
        if (hit) {
            self.game_miss_streak = 0;
            if (self.game_hit_streak < 10) self.game_hit_streak += 1;
            if (self.game_hit_streak >= 2) self.game_running = true;
        } else {
            self.game_hit_streak = 0;
            if (self.game_miss_streak < 10) self.game_miss_streak += 1;
            if (self.game_miss_streak >= 4) self.game_running = false;
        }
    }
    pub fn sampleSelfCpu(self: *PolicyMonitor) void {
        const now = core.loop.monoNs();
        const ticks = readSelfCpuTicks();
        if (self.prev_cpu_ns > 0 and now > self.prev_cpu_ns and ticks >= self.prev_cpu_ticks) {
            const dt_s = @as(f64, @floatFromInt(now - self.prev_cpu_ns)) / @as(f64, std.time.ns_per_s);
            if (dt_s >= 0.2) {
                const dticks: f64 = @floatFromInt(ticks - self.prev_cpu_ticks);
                self.self_cpu_pct = std.math.clamp((dticks / 100.0) / dt_s * 100.0, 0.0, 400.0);
                self.prev_cpu_ticks = ticks;
                self.prev_cpu_ns = now;
            }
        } else {
            self.prev_cpu_ticks = ticks;
            self.prev_cpu_ns = now;
        }
    }
    pub fn pauseReasonForChannel(self: *const PolicyMonitor, config: *const cfg.Config, output_name: []const u8, wl_state: ?WlOutState) ?[]const u8 {
        const dpms_off = if (wl_state) |ws| (ws.dpms_off orelse (if (output_name.len > 0) readSysfsDpmsOff(output_name) else self.display_off)) else (if (output_name.len > 0 and self.display_off) readSysfsDpmsOff(output_name) else self.display_off);
        if (config.pause_when_display_off and dpms_off) return "display_off";
        if (self.hyprAuthoritative()) {
            var matched = false;
            for (self.hypr_mons[0..self.hypr_mon_cnt]) |*m| {
                if (output_name.len > 0 and std.mem.eql(u8, m.nameSlice(), output_name)) {
                    matched = true;
                    if (config.pause_on_fullscreen and m.has_fs) return "fullscreen";
                    if (config.pause_on_maximized and m.has_max) return "maximized";
                    break;
                }
            }
            if (!matched) {
                if (config.pause_on_fullscreen and self.hypr_fullscreen) return "fullscreen";
                if (config.pause_on_maximized and self.hypr_maximized) return "maximized";
            }
        } else {
            const fs = if (wl_state) |ws| ws.fullscreen else self.wl_fullscreen;
            const mx = if (wl_state) |ws| ws.maximized else self.wl_maximized;
            if (config.pause_on_fullscreen and fs) return "fullscreen";
            if (config.pause_on_maximized and mx) return "maximized";
        }
        if (config.detect_games and self.game_running) return "game_running";
        if (config.pause_on_battery and self.on_battery) return "battery";
        if (self.gpu_pressure) return "gpu_memory";
        return null;
    }
    pub fn pauseReasonForOutput(self: *const PolicyMonitor, config: *const cfg.Config, output_name: []const u8) ?[]const u8 {
        return self.pauseReasonForChannel(config, output_name, null);
    }
    pub fn pauseReason(self: *const PolicyMonitor, config: *const cfg.Config) ?[]const u8 {
        return self.pauseReasonForOutput(config, "");
    }
};
fn jFloat(v: std.json.Value) ?f64 {
    return switch (v) {
        .float => |f| f,
        .integer => |i| @floatFromInt(i),
        else => null,
    };
}
fn jInt(v: std.json.Value) ?i64 {
    return switch (v) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        else => null,
    };
}
pub fn evaluateHyprJson(gpa: std.mem.Allocator, mon_json: []const u8, cli_json: []const u8, out_mons: *[8]HyprMon) ?usize {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const aa = arena.allocator();
    const pm = std.json.parseFromSlice(std.json.Value, aa, mon_json, .{}) catch return null;
    const pc = std.json.parseFromSlice(std.json.Value, aa, cli_json, .{}) catch return null;
    if (pm.value != .array or pc.value != .array) return null;
    var cnt: usize = 0;
    for (pm.value.array.items) |mv| {
        if (mv != .object or cnt >= out_mons.len) continue;
        const mo = mv.object;
        if (mo.get("disabled")) |dv| if (dv == .bool and dv.bool) continue;
        var hm: HyprMon = .{};
        if (mo.get("name")) |nv| if (nv == .string) {
            hm.name_len = pg.copyToBuf(&hm.name, nv.string);
        };
        if (mo.get("id")) |iv| if (jInt(iv)) |id| {
            hm.id = id;
        };
        var mw = if (mo.get("width")) |v| jFloat(v) orelse 0 else 0;
        var mh = if (mo.get("height")) |v| jFloat(v) orelse 0 else 0;
        const sc = if (mo.get("scale")) |v| (if ((jFloat(v) orelse 1.0) > 0) jFloat(v).? else 1.0) else 1.0;
        if (mo.get("transform")) |tv| if (jInt(tv)) |t| if ((t & 1) != 0) std.mem.swap(f64, &mw, &mh);
        hm.log_w = mw / sc;
        hm.log_h = mh / sc;
        if (mo.get("activeWorkspace")) |aw| if (aw == .object) if (aw.object.get("id")) |idv| if (jInt(idv)) |id| {
            hm.active_ws = id;
        };
        if (mo.get("specialWorkspace")) |sw| if (sw == .object) {
            const sname = if (sw.object.get("name")) |nv| (if (nv == .string) nv.string else "") else "";
            if (sname.len > 0) if (sw.object.get("id")) |idv| if (jInt(idv)) |id| {
                hm.special_ws = id;
                hm.has_special = true;
            };
        };
        out_mons[cnt] = hm;
        cnt += 1;
    }
    for (pc.value.array.items) |cv| {
        if (cv != .object) continue;
        const co = cv.object;
        if (co.get("mapped")) |v| if (v == .bool and !v.bool) continue;
        if (co.get("hidden")) |v| if (v == .bool and v.bool) continue;
        if (co.get("visible")) |v| if (v == .bool and !v.bool) continue;
        const mid = if (co.get("monitor")) |v| jInt(v) orelse -1 else -1;
        var mon: ?*HyprMon = null;
        for (out_mons[0..cnt]) |*m| if (m.id == mid) {
            mon = m;
            break;
        };
        const m = mon orelse continue;
        const pinned = if (co.get("pinned")) |v| (v == .bool and v.bool) else false;
        const ws_id = if (co.get("workspace")) |wv| (if (wv == .object) (if (wv.object.get("id")) |iv| jInt(iv) orelse -999999 else -999999) else -999999) else -999999;
        if (!pinned and ws_id != m.active_ws and !(m.has_special and ws_id == m.special_ws)) continue;
        const fs: i64 = if (co.get("fullscreen")) |fv| switch (fv) {
            .integer => |i| i,
            .bool => |b| if (b) @as(i64, 2) else 0,
            else => 0,
        } else 0;
        if (fs <= 0) continue;
        var cw: f64 = 0;
        var ch: f64 = 0;
        if (co.get("size")) |sv| if (sv == .array and sv.array.items.len >= 2) {
            cw = jFloat(sv.array.items[0]) orelse 0;
            ch = jFloat(sv.array.items[1]) orelse 0;
        };
        const covers = m.log_w > 0 and m.log_h > 0 and cw >= m.log_w - 3.0 and ch >= m.log_h - 3.0;
        if (fs >= 2 or (fs == 1 and covers)) m.has_fs = true else m.has_max = true;
    }
    return cnt;
}
fn readSmallFile(path: [:0]const u8, buf: []u8) ?[]const u8 {
    const rc = linux.open(path.ptr, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const n = linux.read(fd, buf.ptr, buf.len);
    if (linux.errno(n) != .SUCCESS or n == 0) return null;
    return std.mem.trim(u8, buf[0..n], " \t\r\n");
}
pub fn readSysfsDpmsOff(output_name: []const u8) bool {
    const dp = opendir("/sys/class/drm") orelse return false;
    defer _ = closedir(dp);
    var pbuf: [160]u8 = undefined;
    var sbuf: [32]u8 = undefined;
    var dbuf: [32]u8 = undefined;
    var saw_any_status = false;
    var saw_connected = false;
    var all_connected_off = true;
    while (readdir(dp)) |ent| {
        const nm = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
        if (!std.mem.startsWith(u8, nm, "card")) continue;
        const dash = std.mem.indexOfScalar(u8, nm, '-') orelse continue;
        if (dash <= 4 or dash + 1 >= nm.len) continue;
        const sp = std.fmt.bufPrintSentinel(&pbuf, "/sys/class/drm/{s}/status", .{nm}, 0) catch continue;
        const st = readSmallFile(sp, &sbuf) orelse continue;
        saw_any_status = true;
        if (!std.mem.eql(u8, st, "connected")) continue;
        saw_connected = true;
        const dpp = std.fmt.bufPrintSentinel(&pbuf, "/sys/class/drm/{s}/dpms", .{nm}, 0) catch continue;
        const dpms = readSmallFile(dpp, &dbuf) orelse {
            all_connected_off = false;
            continue;
        };
        const is_off = std.ascii.eqlIgnoreCase(dpms, "Off") or std.ascii.eqlIgnoreCase(dpms, "Standby") or std.ascii.eqlIgnoreCase(dpms, "Suspend");
        if (output_name.len > 0 and std.mem.eql(u8, nm[dash + 1 ..], output_name)) {
            return is_off;
        }
        if (!is_off) all_connected_off = false;
    }
    if (!saw_any_status) return false;
    if (!saw_connected) return true;
    return all_connected_off;
}

pub fn readBatteryDischargingInDir(root_z: [*:0]const u8) bool {
    const root = std.mem.span(root_z);
    const dp = opendir(root_z) orelse return false;
    defer _ = closedir(dp);
    var tbuf: [32]u8 = undefined;
    var sbuf: [32]u8 = undefined;
    var scbuf: [32]u8 = undefined;
    var obuf: [16]u8 = undefined;
    var pbuf: [256]u8 = undefined;
    var has_sys_battery = false;
    var any_external_online = false;
    var any_discharging = false;
    while (readdir(dp)) |ent| {
        const name = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
        if (name.len == 0 or name[0] == '.') continue;
        const tp = std.fmt.bufPrintSentinel(&pbuf, "{s}/{s}/type", .{ root, name }, 0) catch continue;
        const ty = readSmallFile(tp, &tbuf) orelse continue;
        if (std.ascii.eqlIgnoreCase(ty, "Battery")) {
            const scp = std.fmt.bufPrintSentinel(&pbuf, "{s}/{s}/scope", .{ root, name }, 0) catch continue;
            if (readSmallFile(scp, &scbuf)) |sc| {
                if (std.ascii.eqlIgnoreCase(sc, "Device")) continue;
            }
            has_sys_battery = true;
            const sp = std.fmt.bufPrintSentinel(&pbuf, "{s}/{s}/status", .{ root, name }, 0) catch continue;
            if (readSmallFile(sp, &sbuf)) |st| if (std.ascii.eqlIgnoreCase(st, "Discharging")) {
                any_discharging = true;
            };
        } else {
            const op = std.fmt.bufPrintSentinel(&pbuf, "{s}/{s}/online", .{ root, name }, 0) catch continue;
            if (readSmallFile(op, &obuf)) |on| if (std.mem.eql(u8, on, "1")) {
                any_external_online = true;
            };
        }
    }
    return has_sys_battery and !any_external_online and any_discharging;
}

fn readBatteryDischarging() bool {
    return readBatteryDischargingInDir("/sys/class/power_supply");
}

const steam_tool_app_ids = [_][]const u8{
    "1070560", "1391110", "1628350", "228980",
    "1493710", "1887720", "2348590", "2805730",
    "2180100",
};
const steam_runtime_comms = [_][]const u8{ "pv-adverb", "srt-bwrap", "srt-logger" };
const steam_runtime_markers = [_][]const u8{
    "pv-runtime",          "steamrt/",         "steamrt64/",            "steamrt32/",
    "steam-runtime-tools", "pressure-vessel/", "shader_cache_temp_dir",
};
const game_wrapper_bins = [_][]const u8{ "gamescope", "umu-run", "lutris-wrapper" };
const wine_loader_bins = [_][]const u8{ "wine", "wine64", "wine-preloader", "wine64-preloader", "wine64-preloade" };
const emulator_and_native_bins = [_][]const u8{
    "rpcs3",     "ryujinx",   "yuzu",        "suyu",           "citron",  "eden",
    "pcsx2",     "pcsx2-qt",  "dolphin-emu", "cemu",           "xemu",    "ppsspp",
    "ppssppsdl", "ppssppqt",  "duckstation", "duckstation-qt", "flycast", "melonds",
    "azahar",    "retroarch", "mame",        "cs2",            "dota2",   "hl2_linux",
};
const minecraft_markers = [_][]const u8{
    "net.minecraft.",    "cpw.mods.bootstraplauncher", "net.fabricmc.",
    "org.prismlauncher", ".minecraft/versions/",       "quiltmc.",
};
const game_env_keys = [_][]const u8{
    "STEAMGAMEID", "STEAMAPPID",       "STEAM_COMPAT_APP_ID", "UMU_ID",
    "PROTONPATH",  "LUTRIS_GAME_UUID", "GAMEID",
};
const wine_infra_exes = [_][]const u8{
    "explorer.exe",         "services.exe",          "csrss.exe",               "lsass.exe",
    "winedevice.exe",       "plugplay.exe",          "svchost.exe",             "rpcss.exe",
    "wineboot.exe",         "conhost.exe",           "winemenubuilder.exe",     "tabtip.exe",
    "steam.exe",            "steamwebhelper.exe",    "start.exe",               "rundll32.exe",
    "regedit.exe",          "msiexec.exe",           "taskmgr.exe",             "winecfg.exe",
    "control.exe",          "uninstaller.exe",       "xalia.exe",               "iexplore.exe",
    "winebrowser.exe",      "wineserver.exe",        "spoolsv.exe",             "mscorsvw.exe",
    "ngen.exe",             "dxdiag.exe",            "dpnsvr.exe",              "regsvr32.exe",
    "winepath.exe",         "winhlp32.exe",          "wordpad.exe",             "hh.exe",
    "crashhandler.exe",     "winedbg.exe",           "d3ddriverquery.exe",      "d3ddriverquery32.exe",
    "d3ddriverquery64.exe", "vulkandriverquery.exe", "vulkandriverquery64.exe", "gldriverquery.exe",
    "gldriverquery64.exe",  "fossilize_replay.exe",  "steamhelper.exe",
};
const known_app_exes = [_][]const u8{
    "qq.exe",           "wechat.exe",      "weixin.exe",   "tim.exe",
    "wemeetapp.exe",    "dingtalk.exe",    "wxwork.exe",   "feishu.exe",
    "lark.exe",         "notepad.exe",     "cmd.exe",      "powershell.exe",
    "pwsh.exe",         "wps.exe",         "et.exe",       "wpp.exe",
    "foxmail.exe",      "thunderbird.exe", "telegram.exe", "discord.exe",
    "baidunetdisk.exe",
};
const non_game_bins = [_][]const u8{
    "bash",              "sh",               "dash",           "zsh",          "fish",           "sleep",
    "grep",              "rg",               "cat",            "less",         "more",           "find",
    "fd",                "rsync",            "cp",             "mv",           "rm",             "tar",
    "unzip",             "7z",               "vim",            "nvim",         "emacs",          "helix",
    "hx",                "nano",             "kate",           "gedit",        "code",           "codium",
    "cursor",            "zed",              "subl",           "python",       "python3",        "node",
    "deno",              "bun",              "cargo",          "rustc",        "git",            "zig",
    "tmux",              "screen",           "ssh",            "make",         "ninja",          "cmake",
    "perl",              "ruby",             "ffmpeg",         "ffprobe",      "mpv",            "vlc",
    "obs",               "steam",            "steamwebhelper", "steamservice", "gldriverquery",  "vulkaninfo",
    "vulkandriverquery", "fossilize_replay", "gameoverlayui",  "firefox",      "firefox-bin",    "chromium",
    "chrome",            "google-chrome",    "brave",          "vivaldi",      "msedge",         "dolphin",
    "nautilus",          "nemo",             "thunar",         "pcmanfm",      "kitty",          "alacritty",
    "wezterm",           "wezterm-gui",      "foot",           "konsole",      "gnome-terminal", "ghostty",
    "electron",          "discord",          "vesktop",        "obsidian",     "spotify",        "systemctl",
    "journalctl",        "pgrep",            "pkill",          "htop",         "btop",           "top",
    "ps",                "curl",             "wget",           "xdg-open",     "wineserver",
};

fn basenameAny(s: []const u8) []const u8 {
    var end = s.len;
    while (end > 0 and (s[end - 1] == '/' or s[end - 1] == '\\')) end -= 1;
    const trimmed = s[0..end];
    var i = trimmed.len;
    while (i > 0) {
        i -= 1;
        if (trimmed[i] == '/' or trimmed[i] == '\\') return trimmed[i + 1 ..];
    }
    return trimmed;
}

fn inListIcase(s: []const u8, list: []const []const u8) bool {
    if (s.len == 0) return false;
    for (list) |it| if (std.ascii.eqlIgnoreCase(s, it)) return true;
    return false;
}

fn isSelfBinary(name: []const u8) bool {
    return std.ascii.eqlIgnoreCase(name, "liuguang") or
        std.ascii.eqlIgnoreCase(name, "liuguangctl") or
        std.ascii.eqlIgnoreCase(name, "liuguang-tui") or
        std.ascii.eqlIgnoreCase(name, "liuguang-gui");
}

fn containsIcaseNorm(hay: []const u8, ned: []const u8) bool {
    if (ned.len == 0 or ned.len > hay.len) return false;
    var i: usize = 0;
    while (i + ned.len <= hay.len) : (i += 1) {
        var ok = true;
        for (0..ned.len) |j| {
            var hc = hay[i + j];
            var nc = ned[j];
            if (hc == 0) hc = ' ';
            if (hc == '\\') hc = '/';
            if (nc == '\\') nc = '/';
            if (std.ascii.toLower(hc) != std.ascii.toLower(nc)) {
                ok = false;
                break;
            }
        }
        if (ok) return true;
    }
    return false;
}

fn readRawFile(path: [:0]const u8, buf: []u8) usize {
    const rc = linux.open(path.ptr, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return 0;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const n = linux.read(fd, buf.ptr, buf.len);
    if (linux.errno(n) != .SUCCESS) return 0;
    return n;
}

fn firstArg(cmdline: []const u8) []const u8 {
    if (cmdline.len == 0) return "";
    const nul = std.mem.indexOfScalar(u8, cmdline, 0) orelse cmdline.len;
    return cmdline[0..nul];
}

fn isProtonWaitCmd(cmdline: []const u8) bool {
    var has_proton = false;
    var has_wait = false;
    var target: ?[]const u8 = null;
    var it = std.mem.splitScalar(u8, cmdline, 0);
    while (it.next()) |arg| {
        if (arg.len == 0) continue;
        if (std.ascii.eqlIgnoreCase(basenameAny(arg), "proton")) has_proton = true;
        if (!has_wait) {
            if (std.ascii.eqlIgnoreCase(arg, "waitforexitandrun")) has_wait = true;
        } else if (target == null and arg[0] != '-') {
            target = basenameAny(arg);
        }
    }
    if (!has_proton or !has_wait) return false;
    if (target) |tb| {
        if (inListIcase(tb, &wine_infra_exes) or inListIcase(tb, &known_app_exes)) return false;
        if (std.ascii.startsWithIgnoreCase(tb, "d3ddriverquery") or
            std.ascii.startsWithIgnoreCase(tb, "vulkandriverquery") or
            std.ascii.startsWithIgnoreCase(tb, "gldriverquery")) return false;
    }
    return true;
}

fn isCompatDataZeroPath(val: []const u8) bool {
    const marker = "compatdata/0";
    if (val.len < marker.len) return false;
    var i: usize = 0;
    while (i + marker.len <= val.len) : (i += 1) {
        if (i > 0 and val[i - 1] != '/' and val[i - 1] != '\\' and val[i - 1] != ':') continue;
        var ok = true;
        for (0..marker.len) |j| {
            var hc = val[i + j];
            if (hc == '\\') hc = '/';
            if (std.ascii.toLower(hc) != marker[j]) {
                ok = false;
                break;
            }
        }
        if (!ok) continue;
        const end = i + marker.len;
        if (end == val.len or val[end] == '/' or val[end] == '\\') return true;
    }
    return false;
}

fn isSteamProbeCmdline(cmdline: []const u8) bool {
    var it = std.mem.splitScalar(u8, cmdline, 0);
    while (it.next()) |arg| {
        if (arg.len == 0) continue;
        if (containsIcaseNorm(arg, "shader_cache_temp_dir") or isCompatDataZeroPath(arg)) return true;
        const b = basenameAny(arg);
        if (inListIcase(b, &wine_infra_exes) and
            (std.ascii.startsWithIgnoreCase(b, "d3ddriverquery") or
                std.ascii.startsWithIgnoreCase(b, "vulkandriverquery") or
                std.ascii.startsWithIgnoreCase(b, "gldriverquery") or
                std.ascii.eqlIgnoreCase(b, "fossilize_replay.exe"))) return true;
        if (std.ascii.eqlIgnoreCase(b, "vulkandriverquery") or
            std.ascii.eqlIgnoreCase(b, "gldriverquery") or
            std.ascii.eqlIgnoreCase(b, "fossilize_replay")) return true;
    }
    return false;
}

fn hasPythonGameWrapper(cmdline: []const u8) bool {
    var it = std.mem.splitScalar(u8, cmdline, 0);
    _ = it.next();
    while (it.next()) |arg| {
        if (arg.len == 0 or arg[0] == '-') continue;
        return inListIcase(basenameAny(arg), &game_wrapper_bins);
    }
    return false;
}

fn isSteamRuntimeHelper(comm: []const u8, argv0_base: []const u8, argv0: []const u8, exe: []const u8) bool {
    if (inListIcase(comm, &steam_runtime_comms) or inListIcase(argv0_base, &steam_runtime_comms)) return true;
    if (std.ascii.startsWithIgnoreCase(comm, "srt-") or std.ascii.startsWithIgnoreCase(comm, "pv-") or
        std.ascii.startsWithIgnoreCase(argv0_base, "srt-") or std.ascii.startsWithIgnoreCase(argv0_base, "pv-")) return true;
    for (steam_runtime_markers) |m| {
        if (containsIcaseNorm(argv0, m) or containsIcaseNorm(exe, m)) return true;
    }
    return false;
}

fn extractExeTarget(comm: []const u8, argv0_base: []const u8, cmdline: []const u8, exe_base: []const u8) ?[]const u8 {
    if (std.ascii.endsWithIgnoreCase(argv0_base, ".exe")) return argv0_base;
    const is_wine_or_trunc = inListIcase(argv0_base, &wine_loader_bins) or
        inListIcase(exe_base, &wine_loader_bins) or
        inListIcase(comm, &wine_loader_bins) or
        comm.len >= 15;
    if (is_wine_or_trunc and cmdline.len > 0) {
        var it = std.mem.splitScalar(u8, cmdline, 0);
        _ = it.next();
        var checked: usize = 0;
        while (it.next()) |arg| {
            if (arg.len == 0) continue;
            checked += 1;
            if (checked > 8) break;
            if (arg[0] == '-') continue;
            const tb = basenameAny(arg);
            if (std.ascii.endsWithIgnoreCase(tb, ".exe")) return tb;
        }
    }
    if (std.ascii.endsWithIgnoreCase(comm, ".exe")) return comm;
    if (std.ascii.endsWithIgnoreCase(exe_base, ".exe")) return exe_base;
    return null;
}

fn isSteamReaperGame(comm: []const u8, argv0_base: []const u8, cmdline: []const u8) bool {
    if (!std.ascii.eqlIgnoreCase(comm, "reaper") and !std.ascii.eqlIgnoreCase(argv0_base, "reaper")) return false;
    var has_launch = false;
    var app_id: ?[]const u8 = null;
    var it = std.mem.splitScalar(u8, cmdline, 0);
    while (it.next()) |arg| {
        if (std.mem.eql(u8, arg, "SteamLaunch")) has_launch = true;
        if (std.mem.startsWith(u8, arg, "AppId=")) {
            const id = arg["AppId=".len..];
            if (id.len > 0 and !std.mem.eql(u8, id, "0")) {
                var all_digits = true;
                for (id) |ch| if (ch < '0' or ch > '9') {
                    all_digits = false;
                    break;
                };
                if (all_digits) app_id = id;
            }
        }
    }
    if (!has_launch) return false;
    const id = app_id orelse return false;
    return !inListIcase(id, &steam_tool_app_ids);
}

fn isSteamCommonGamePath(path: []const u8) bool {
    if (path.len == 0) return false;
    const marker = "steamapps/common/";
    var i: usize = 0;
    while (i + marker.len <= path.len) : (i += 1) {
        var ok = true;
        for (0..marker.len) |j| {
            var hc = path[i + j];
            if (hc == '\\') hc = '/';
            if (std.ascii.toLower(hc) != marker[j]) {
                ok = false;
                break;
            }
        }
        if (!ok) continue;
        const rest = path[i + marker.len ..];
        var end: usize = 0;
        while (end < rest.len and rest[end] != '/' and rest[end] != '\\') : (end += 1) {}
        const dir = std.mem.trim(u8, rest[0..end], " \t");
        if (dir.len == 0) return false;
        if (std.ascii.eqlIgnoreCase(dir, "proton") or
            std.ascii.startsWithIgnoreCase(dir, "proton ") or
            std.ascii.startsWithIgnoreCase(dir, "proton-") or
            std.ascii.startsWithIgnoreCase(dir, "proton_") or
            std.ascii.startsWithIgnoreCase(dir, "steamlinuxruntime") or
            std.ascii.startsWithIgnoreCase(dir, "steamworks") or
            std.ascii.startsWithIgnoreCase(dir, "steam controller")) return false;
        return true;
    }
    return false;
}

fn readProcEnvBuf(proc_root: []const u8, pid_str: []const u8, my_uid: u32, check_uid: bool, buf: []u8) []const u8 {
    var pbuf: [160]u8 = undefined;
    if (check_uid) {
        const dir_p = std.fmt.bufPrintSentinel(&pbuf, "{s}/{s}", .{ proc_root, pid_str }, 0) catch return "";
        var st: linux.Statx = undefined;
        if (linux.errno(linux.statx(linux.AT.FDCWD, dir_p.ptr, linux.AT.SYMLINK_NOFOLLOW, .{ .UID = true }, &st)) != .SUCCESS) return "";
        if (st.uid != my_uid) return "";
    }
    const ep = std.fmt.bufPrintSentinel(&pbuf, "{s}/{s}/environ", .{ proc_root, pid_str }, 0) catch return "";
    const elen = readRawFile(ep, buf);
    return buf[0..elen];
}

fn isSteamProbeEnv(env: []const u8) bool {
    if (env.len == 0) return false;
    var saw_app_id = false;
    var has_real_app_id = false;
    var it = std.mem.splitScalar(u8, env, 0);
    while (it.next()) |kv| {
        const eq = std.mem.indexOfScalar(u8, kv, '=') orelse continue;
        const k = kv[0..eq];
        const v = std.mem.trim(u8, kv[eq + 1 ..], " \t\r\n");
        if (std.ascii.eqlIgnoreCase(k, "STEAM_COMPAT_DATA_PATH")) {
            if (isCompatDataZeroPath(v) or containsIcaseNorm(v, "shader_cache_temp_dir")) return true;
        } else if (std.ascii.eqlIgnoreCase(k, "FOSSILIZE_DUMP_PATH") or
            std.ascii.eqlIgnoreCase(k, "MESA_SHADER_CACHE_DIR") or
            std.ascii.eqlIgnoreCase(k, "__GL_SHADER_DISK_CACHE_PATH"))
        {
            if (containsIcaseNorm(v, "shader_cache_temp_dir")) return true;
        } else if (std.ascii.eqlIgnoreCase(k, "STEAMAPPID") or
            std.ascii.eqlIgnoreCase(k, "STEAMGAMEID") or
            std.ascii.eqlIgnoreCase(k, "STEAM_COMPAT_APP_ID"))
        {
            if (v.len > 0) {
                saw_app_id = true;
                if (!std.mem.eql(u8, v, "0") and !inListIcase(v, &steam_tool_app_ids)) {
                    has_real_app_id = true;
                }
            }
        }
    }
    return saw_app_id and !has_real_app_id;
}

fn hasGameEnvEvidence(proc_root: []const u8, pid_str: []const u8, my_uid: u32, check_uid: bool) bool {
    var ebuf: [8192]u8 = undefined;
    const env = readProcEnvBuf(proc_root, pid_str, my_uid, check_uid, &ebuf);
    if (env.len == 0) return false;
    if (isSteamProbeEnv(env)) return false;
    var it = std.mem.splitScalar(u8, env, 0);
    while (it.next()) |kv| {
        const eq = std.mem.indexOfScalar(u8, kv, '=') orelse continue;
        const k = kv[0..eq];
        if (!inListIcase(k, &game_env_keys)) continue;
        const v = std.mem.trim(u8, kv[eq + 1 ..], " \t\r\n");
        if (v.len == 0 or std.mem.eql(u8, v, "0")) continue;
        if ((std.ascii.eqlIgnoreCase(k, "STEAMAPPID") or
            std.ascii.eqlIgnoreCase(k, "STEAMGAMEID") or
            std.ascii.eqlIgnoreCase(k, "STEAM_COMPAT_APP_ID")) and inListIcase(v, &steam_tool_app_ids)) continue;
        return true;
    }
    return false;
}

fn inspectProcPid(proc_root: []const u8, pid_str: []const u8, pid: u32, my_uid: u32, check_uid: bool, config: *const cfg.Config) bool {
    var pbuf: [160]u8 = undefined;
    var stat_buf: [256]u8 = undefined;
    var cbuf: [64]u8 = undefined;
    var cmd_buf: [2048]u8 = undefined;
    var exe_buf: [512]u8 = undefined;

    const cp = std.fmt.bufPrintSentinel(&pbuf, "{s}/{s}/comm", .{ proc_root, pid_str }, 0) catch return false;
    const comm = readSmallFile(cp, &cbuf) orelse "";
    const cmdp = std.fmt.bufPrintSentinel(&pbuf, "{s}/{s}/cmdline", .{ proc_root, pid_str }, 0) catch return false;
    const cmd_len = readRawFile(cmdp, &cmd_buf);
    const cmdline = cmd_buf[0..cmd_len];
    if (comm.len == 0 and cmdline.len == 0) return false;

    const stp = std.fmt.bufPrintSentinel(&pbuf, "{s}/{s}/stat", .{ proc_root, pid_str }, 0) catch return false;
    if (readSmallFile(stp, &stat_buf)) |st_txt| {
        if (std.mem.lastIndexOfScalar(u8, st_txt, ')')) |rp| {
            if (rp + 2 < st_txt.len) {
                const state_ch = st_txt[rp + 2];
                if (state_ch == 'Z' or state_ch == 'X' or state_ch == 'x') return false;
                if (cmdline.len == 0) {
                    var toks = std.mem.tokenizeScalar(u8, st_txt[rp + 2 ..], ' ');
                    _ = toks.next();
                    const ppid = std.fmt.parseInt(u32, toks.next() orelse "0", 10) catch 0;
                    if (pid == 2 or ppid == 2) return false;
                }
            }
        }
    }

    var exe: []const u8 = "";
    if (std.fmt.bufPrintSentinel(&pbuf, "{s}/{s}/exe", .{ proc_root, pid_str }, 0)) |exep| {
        const lrc = linux.readlink(exep.ptr, &exe_buf, exe_buf.len);
        if (linux.errno(lrc) == .SUCCESS and lrc > 0) exe = exe_buf[0..lrc];
    } else |_| {}

    const argv0 = firstArg(cmdline);
    const argv0_base = basenameAny(argv0);
    const exe_base = basenameAny(exe);
    if (isSelfBinary(comm) or isSelfBinary(argv0_base) or isSelfBinary(exe_base)) return false;

    for (config.game_ignore_processes.items) |ig| {
        if (ig.len > 0 and (containsIcaseNorm(comm, ig) or containsIcaseNorm(cmdline, ig) or containsIcaseNorm(exe, ig))) {
            return false;
        }
    }

    if (isSteamRuntimeHelper(comm, argv0_base, argv0, exe)) return false;
    if (isSteamProbeCmdline(cmdline)) return false;

    const is_py = std.ascii.eqlIgnoreCase(comm, "python") or std.ascii.startsWithIgnoreCase(comm, "python3") or
        std.ascii.eqlIgnoreCase(argv0_base, "python") or std.ascii.startsWithIgnoreCase(argv0_base, "python3");
    if (is_py) {
        if (isProtonWaitCmd(cmdline)) {
            var ebuf: [8192]u8 = undefined;
            if (isSteamProbeEnv(readProcEnvBuf(proc_root, pid_str, my_uid, check_uid, &ebuf))) return false;
            return true;
        }
        if (hasPythonGameWrapper(cmdline)) return true;
    }

    if (inListIcase(comm, &non_game_bins) or inListIcase(argv0_base, &non_game_bins) or inListIcase(exe_base, &non_game_bins)) {
        return false;
    }
    if (std.ascii.startsWithIgnoreCase(comm, "d3ddriverquery") or
        std.ascii.startsWithIgnoreCase(comm, "vulkandriverque") or
        std.ascii.startsWithIgnoreCase(comm, "fossilize_repla"))
    {
        return false;
    }

    // Stage 1: Windows *.exe (handles Wine/Proton/umu/Lutris/Bottles + 15-char truncated comm recovery)
    if (extractExeTarget(comm, argv0_base, cmdline, exe_base)) |exe_name| {
        if (inListIcase(exe_name, &wine_infra_exes) or inListIcase(exe_name, &known_app_exes)) return false;
        var ebuf: [8192]u8 = undefined;
        if (isSteamProbeEnv(readProcEnvBuf(proc_root, pid_str, my_uid, check_uid, &ebuf))) return false;
        return true;
    }

    // Stage 2: Steam reaper with non-zero non-tool AppId
    if (isSteamReaperGame(comm, argv0_base, cmdline)) return true;

    // Stage 3: Proton waitforexitandrun (non-python shebang)
    if (isProtonWaitCmd(cmdline)) {
        var ebuf: [8192]u8 = undefined;
        if (isSteamProbeEnv(readProcEnvBuf(proc_root, pid_str, my_uid, check_uid, &ebuf))) return false;
        return true;
    }

    // Stage 4: steamapps/common/<game>/
    if (isSteamCommonGamePath(argv0) or isSteamCommonGamePath(exe)) return true;

    // Stage 5: Wrappers, emulators, known native Linux games & steam_app_*
    if (inListIcase(comm, &game_wrapper_bins) or inListIcase(argv0_base, &game_wrapper_bins)) return true;
    if (inListIcase(comm, &emulator_and_native_bins) or inListIcase(argv0_base, &emulator_and_native_bins) or inListIcase(exe_base, &emulator_and_native_bins)) return true;
    if (std.ascii.startsWithIgnoreCase(comm, "steam_app_") or std.ascii.startsWithIgnoreCase(argv0_base, "steam_app_")) return true;

    // Stage 6: Minecraft Java
    if (std.ascii.eqlIgnoreCase(comm, "java") or std.ascii.eqlIgnoreCase(comm, "javaw") or
        std.ascii.eqlIgnoreCase(argv0_base, "java") or std.ascii.eqlIgnoreCase(argv0_base, "javaw"))
    {
        for (minecraft_markers) |mm| if (containsIcaseNorm(cmdline, mm)) return true;
    }

    // Stage 7: Lazy environ fallback (same-UID user processes only)
    if (hasGameEnvEvidence(proc_root, pid_str, my_uid, check_uid)) return true;

    // Stage 8: User-configured game_processes (supports >15-char patterns via cmdline & exe)
    for (config.game_processes.items) |gp| {
        if (gp.len > 0 and (containsIcaseNorm(comm, gp) or containsIcaseNorm(cmdline, gp) or containsIcaseNorm(exe, gp))) {
            return true;
        }
    }
    return false;
}

pub fn detectGameRunningInProc(proc_root_z: [*:0]const u8, self_pid: u32, my_uid: u32, check_uid: bool, config: *const cfg.Config) bool {
    const proc_root = std.mem.span(proc_root_z);
    const dp = opendir(proc_root_z) orelse return false;
    defer _ = closedir(dp);
    while (readdir(dp)) |ent| {
        const name = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
        if (name.len == 0 or name[0] < '0' or name[0] > '9') continue;
        const pid = std.fmt.parseInt(u32, name, 10) catch continue;
        if (self_pid != 0 and pid == self_pid) continue;
        if (inspectProcPid(proc_root, name, pid, my_uid, check_uid, config)) return true;
    }
    return false;
}

fn detectGameRunning(config: *const cfg.Config) bool {
    const self_pid: u32 = @intCast(@max(0, linux.getpid()));
    return detectGameRunningInProc("/proc", self_pid, linux.geteuid(), true, config);
}

fn isNvidiaAllSuspended() bool {
    const dp = opendir("/sys/bus/pci/devices") orelse return false;
    defer _ = closedir(dp);
    var pbuf: [160]u8 = undefined;
    var vbuf: [16]u8 = undefined;
    var sbuf: [32]u8 = undefined;
    var saw_nv = false;
    while (readdir(dp)) |ent| {
        const name = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
        if (name.len == 0 or name[0] == '.') continue;
        const vp = std.fmt.bufPrintSentinel(&pbuf, "/sys/bus/pci/devices/{s}/vendor", .{name}, 0) catch continue;
        const vend = readSmallFile(vp, &vbuf) orelse continue;
        if (!std.ascii.eqlIgnoreCase(vend, "0x10de")) continue;
        saw_nv = true;
        const rp = std.fmt.bufPrintSentinel(&pbuf, "/sys/bus/pci/devices/{s}/power/runtime_status", .{name}, 0) catch return false;
        const rs = readSmallFile(rp, &sbuf) orelse return false;
        if (!std.ascii.eqlIgnoreCase(rs, "suspended")) return false;
    }
    return saw_nv;
}

fn readVramPct() ?u32 {
    var best: ?u32 = readNvmlVramPct();
    var b1: [64]u8 = undefined;
    var b2: [64]u8 = undefined;
    var p1: [96]u8 = undefined;
    var p2: [96]u8 = undefined;
    for (0..4) |idx| {
        const up = std.fmt.bufPrintSentinel(&p1, "/sys/class/drm/card{d}/device/mem_info_vram_used", .{idx}, 0) catch continue;
        const tp = std.fmt.bufPrintSentinel(&p2, "/sys/class/drm/card{d}/device/mem_info_vram_total", .{idx}, 0) catch continue;
        const used_s = readSmallFile(up, &b1) orelse continue;
        const total_s = readSmallFile(tp, &b2) orelse continue;
        const used = std.fmt.parseInt(u64, used_s, 10) catch continue;
        const total = std.fmt.parseInt(u64, total_s, 10) catch continue;
        if (total > 0) {
            const pct: u32 = @intCast(@min(100, (used * 100) / total));
            best = if (best) |b| @max(b, pct) else pct;
        }
    }
    return best;
}
const NvmlMemory = extern struct { total: u64, free: u64, used: u64 };
var nvml_tried = false;
var nvml_dev: ?*anyopaque = null;
var nvml_get_mem: ?*const fn (?*anyopaque, *NvmlMemory) callconv(.c) c_int = null;
fn readNvmlVramPct() ?u32 {
    // Never wake a D3cold-suspended NVIDIA dGPU on Optimus laptops!
    if (isNvidiaAllSuspended()) return null;
    if (!nvml_tried) {
        nvml_tried = true;
        var lib = std.DynLib.open("libnvidia-ml.so.1") catch return null;
        const f_init = lib.lookup(*const fn () callconv(.c) c_int, "nvmlInit_v2") orelse return null;
        const f_get = lib.lookup(*const fn (c_uint, *?*anyopaque) callconv(.c) c_int, "nvmlDeviceGetHandleByIndex_v2") orelse return null;
        const f_mem = lib.lookup(*const fn (?*anyopaque, *NvmlMemory) callconv(.c) c_int, "nvmlDeviceGetMemoryInfo") orelse return null;
        if (f_init() != 0) return null;
        var dev: ?*anyopaque = null;
        if (f_get(0, &dev) != 0 or dev == null) return null;
        nvml_dev = dev;
        nvml_get_mem = f_mem;
    }
    const f = nvml_get_mem orelse return null;
    var mem: NvmlMemory = .{ .total = 0, .free = 0, .used = 0 };
    if (f(nvml_dev, &mem) != 0 or mem.total == 0) return null;
    return @intCast(@min(100, (mem.used * 100) / mem.total));
}
pub fn parsePsiSomeAvg10(text: []const u8) ?f64 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "some ")) continue;
        const idx = std.mem.indexOf(u8, line, "avg10=") orelse return null;
        const rest = line[idx + 6 ..];
        const end = std.mem.indexOfAny(u8, rest, " \t\r\n") orelse rest.len;
        const v = std.fmt.parseFloat(f64, rest[0..end]) catch return null;
        return if (std.math.isFinite(v)) std.math.clamp(v, 0.0, 100.0) else null;
    }
    return null;
}
pub fn applyCpuHysteresis(prev_shedding: bool, pct: f64, enter_pct: f64, exit_pct: f64) bool {
    if (pct >= enter_pct) return true;
    if (pct <= exit_pct) return false;
    return prev_shedding;
}
pub fn sampleCpuPressureWithHysteresis(prev_shedding: bool) CpuPressureReading {
    var buf: [256]u8 = undefined;
    if (readSmallFile("/proc/pressure/cpu", &buf)) |text| {
        if (parsePsiSomeAvg10(text)) |v| {
            return .{ .active = true, .percent = v, .source = "psi", .shedding = applyCpuHysteresis(prev_shedding, v, 20.0, 5.0) };
        }
    }
    if (readSmallFile("/proc/loadavg", &buf)) |la| {
        const sp = std.mem.indexOfScalar(u8, la, ' ') orelse la.len;
        const load1 = std.fmt.parseFloat(f64, la[0..sp]) catch 0.0;
        const cpus: f64 = @floatFromInt(@max(1, std.Thread.getCpuCount() catch 4));
        const pct = std.math.clamp((load1 / cpus) * 100.0, 0.0, 100.0);
        return .{ .active = true, .percent = pct, .source = "loadavg", .shedding = applyCpuHysteresis(prev_shedding, pct, 80.0, 70.0) };
    }
    return .{ .shedding = prev_shedding };
}
pub fn sampleCpuPressure() CpuPressureReading {
    return sampleCpuPressureWithHysteresis(false);
}
fn readSelfCpuTicks() u64 {
    var buf: [512]u8 = undefined;
    const text = readSmallFile("/proc/self/stat", &buf) orelse return 0;
    const rp = std.mem.lastIndexOfScalar(u8, text, ')') orelse return 0;
    if (rp + 2 >= text.len) return 0;
    var it = std.mem.tokenizeScalar(u8, text[rp + 2 ..], ' ');
    var idx: usize = 0;
    var utime: u64 = 0;
    var stime: u64 = 0;
    while (it.next()) |tok| : (idx += 1) {
        if (idx == 11) utime = std.fmt.parseInt(u64, tok, 10) catch 0;
        if (idx == 12) {
            stime = std.fmt.parseInt(u64, tok, 10) catch 0;
            break;
        }
    }
    return utime + stime;
}
pub fn readSelfThreads() u32 {
    var buf: [2048]u8 = undefined;
    const text = readSmallFile("/proc/self/status", &buf) orelse return 1;
    const idx = std.mem.indexOf(u8, text, "Threads:") orelse return 1;
    const rest = std.mem.trimStart(u8, text[idx + 8 ..], " \t");
    const nl = std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len;
    return std.fmt.parseInt(u32, std.mem.trim(u8, rest[0..nl], " \t\r"), 10) catch 1;
}
pub fn readDirSizeBytes(_: std.mem.Allocator, dir_path: []const u8) u64 {
    var zbuf: [4096]u8 = undefined;
    const z = pg.toZ(&zbuf, dir_path) catch return 0;
    const dp = opendir(z.ptr) orelse return 0;
    defer _ = closedir(dp);
    var total: u64 = 0;
    var pbuf: [512]u8 = undefined;
    while (readdir(dp)) |ent| {
        const name = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
        if (name.len == 0 or name[0] == '.') continue;
        const fp = std.fmt.bufPrintSentinel(&pbuf, "{s}/{s}", .{ std.mem.trimEnd(u8, dir_path, "/"), name }, 0) catch continue;
        var stx: linux.Statx = undefined;
        if (linux.errno(linux.statx(linux.AT.FDCWD, fp.ptr, linux.AT.SYMLINK_NOFOLLOW, .{ .TYPE = true, .SIZE = true }, &stx)) == .SUCCESS and (stx.mode & linux.S.IFMT) == linux.S.IFREG) {
            total += stx.size;
        }
    }
    return total;
}
pub fn pruneDirToBudget(gpa: std.mem.Allocator, dir_path: []const u8, max_bytes: u64, keep_path: ?[]const u8) void {
    if (max_bytes == 0) return;
    const total = readDirSizeBytes(gpa, dir_path);
    if (total <= max_bytes) return;
    var zbuf: [4096]u8 = undefined;
    const z = pg.toZ(&zbuf, dir_path) catch return;
    const dp = opendir(z.ptr) orelse return;
    defer _ = closedir(dp);
    const Entry = struct { name: []u8, mtime: i64, size: u64 };
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const aa = arena.allocator();
    var list: std.ArrayList(Entry) = .empty;
    defer list.deinit(gpa);
    const trimmed = std.mem.trimEnd(u8, dir_path, "/");
    var pbuf: [4096]u8 = undefined;
    while (readdir(dp)) |ent| {
        const name = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
        if (name.len == 0 or name[0] == '.') continue;
        if (std.mem.indexOf(u8, name, ".part") != null or std.mem.indexOf(u8, name, ".tmp.") != null) continue;
        const fp = pg.fmtZ(&pbuf, "{s}/{s}", .{ trimmed, name }) catch continue;
        if (keep_path) |kp| if (std.mem.eql(u8, kp, fp)) continue;
        var stx: linux.Statx = undefined;
        if (linux.errno(linux.statx(linux.AT.FDCWD, fp.ptr, linux.AT.SYMLINK_NOFOLLOW, .{ .TYPE = true, .SIZE = true, .MTIME = true }, &stx)) != .SUCCESS) continue;
        if ((stx.mode & linux.S.IFMT) != linux.S.IFREG) continue;
        const stored = pg.fmtInto(aa, "{s}", .{fp}) catch continue;
        list.append(gpa, .{ .name = stored, .mtime = stx.mtime.sec, .size = stx.size }) catch break;
    }
    std.mem.sort(Entry, list.items, {}, struct {
        fn lt(_: void, a: Entry, b: Entry) bool {
            return a.mtime < b.mtime;
        }
    }.lt);
    var cur = total;
    for (list.items) |it| {
        if (cur <= max_bytes) break;
        const zp = pg.toZ(&pbuf, it.name) catch continue;
        if (linux.errno(linux.unlink(zp.ptr)) == .SUCCESS) {
            cur -|= it.size;
        }
    }
}
pub fn readSelfRssKb() u64 {
    var buf: [128]u8 = undefined;
    const text = readSmallFile("/proc/self/statm", &buf) orelse return 0;
    var it = std.mem.tokenizeScalar(u8, text, ' ');
    _ = it.next();
    const res_pages = std.fmt.parseInt(u64, it.next() orelse "0", 10) catch 0;
    return res_pages * 4;
}
test "hypr fullscreen distinguishes maximized fs=1 vs true fullscreen fs=2 and inactive workspaces" {
    const mons = "[{\"id\":0,\"name\":\"DP-2\",\"width\":3840,\"height\":2160,\"scale\":2,\"transform\":0,\"disabled\":false,\"activeWorkspace\":{\"id\":2},\"specialWorkspace\":{\"name\":\"\"}}]";
    // fs=1 maximized on active ws (1898x1018 < 1920x1080) + true fullscreen fs=2 on INACTIVE ws=1
    const cli1 = "[{\"mapped\":true,\"hidden\":false,\"monitor\":0,\"workspace\":{\"id\":2},\"fullscreen\":1,\"size\":[1898,1018]},{\"mapped\":true,\"hidden\":false,\"monitor\":0,\"workspace\":{\"id\":1},\"fullscreen\":2,\"size\":[1920,1080]}]";
    var out: [8]HyprMon = @splat(.{});
    const n1 = evaluateHyprJson(std.testing.allocator, mons, cli1, &out).?;
    try std.testing.expectEqual(@as(usize, 1), n1);
    try std.testing.expect(!out[0].has_fs);
    try std.testing.expect(out[0].has_max);
    // true fullscreen fs=2 on ACTIVE ws=2
    const cli2 = "[{\"mapped\":true,\"hidden\":false,\"monitor\":0,\"workspace\":{\"id\":2},\"fullscreen\":2,\"size\":[1920,1080]}]";
    const n2 = evaluateHyprJson(std.testing.allocator, mons, cli2, &out).?;
    try std.testing.expectEqual(@as(usize, 1), n2);
    try std.testing.expect(out[0].has_fs);
}

test "game detection handles Linux .exe, Wine infra, Steam reaper, Minecraft, and hysteresis" {
    const H = struct {
        fn mkDir(p: [:0]const u8) void {
            _ = linux.mkdir(p.ptr, 0o755);
        }
        fn writeFile(p: [:0]const u8, data: []const u8) void {
            const rc = linux.open(p.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644);
            if (linux.errno(rc) != .SUCCESS) return;
            const fd: i32 = @intCast(rc);
            defer _ = linux.close(fd);
            _ = linux.write(fd, data.ptr, data.len);
        }
        fn cleanPid(root: []const u8, pid: []const u8) void {
            var b: [256]u8 = undefined;
            for ([_][]const u8{ "comm", "cmdline", "stat", "environ" }) |f| {
                if (std.fmt.bufPrintSentinel(&b, "{s}/{s}/{s}", .{ root, pid, f }, 0)) |p| _ = linux.unlink(p.ptr) else |_| {}
            }
            if (std.fmt.bufPrintSentinel(&b, "{s}/{s}", .{ root, pid }, 0)) |d| _ = linux.rmdir(d.ptr) else |_| {}
        }
        fn setProc(root: []const u8, pid: []const u8, comm: []const u8, cmdline: []const u8) void {
            var b: [256]u8 = undefined;
            if (std.fmt.bufPrintSentinel(&b, "{s}/{s}", .{ root, pid }, 0)) |d| mkDir(d) else |_| return;
            if (std.fmt.bufPrintSentinel(&b, "{s}/{s}/comm", .{ root, pid }, 0)) |p| writeFile(p, comm) else |_| {}
            if (std.fmt.bufPrintSentinel(&b, "{s}/{s}/cmdline", .{ root, pid }, 0)) |p| writeFile(p, cmdline) else |_| {}
            if (std.fmt.bufPrintSentinel(&b, "{s}/{s}/stat", .{ root, pid }, 0)) |p| writeFile(p, "42 (proc) S 1 1 1 0\n") else |_| {}
        }
    };

    const gpa = std.testing.allocator;
    var conf = try cfg.Config.initDefault(gpa);
    defer conf.deinit(gpa);

    var rbuf: [128]u8 = undefined;
    const root = try std.fmt.bufPrintSentinel(&rbuf, "/tmp/lg-proc-test-{d}", .{linux.getpid()}, 0);
    H.mkDir(root);
    defer {
        H.cleanPid(root, "200");
        _ = linux.rmdir(root.ptr);
    }

    // 1. 15-char truncated comm recovered via Wine/Windows cmdline (.exe)
    H.setProc(root, "200", "Cyberpunk2077.e\n", "Z:\\Games\\Cyberpunk 2077\\bin\\x64\\Cyberpunk2077.exe\x00");
    try std.testing.expect(detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    // 2. wine64-preloader launching a Windows .exe
    H.setProc(root, "200", "wine64-preloade\n", "/usr/bin/wine64-preloader\x00C:\\Game\\EldenRing.exe\x00");
    try std.testing.expect(detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    // 3. Wine infra & known desktop apps excluded
    H.setProc(root, "200", "services.exe\n", "C:\\windows\\system32\\services.exe\x00");
    try std.testing.expect(!detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    H.setProc(root, "200", "wineserver.exe\n", "wineserver.exe\x00");
    try std.testing.expect(!detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    H.setProc(root, "200", "WeChat.exe\n", "C:\\Program Files\\Tencent\\WeChat\\WeChat.exe\x00");
    try std.testing.expect(!detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    H.setProc(root, "200", "QQ.exe\n", "C:\\QQ\\QQ.exe\x00");
    try std.testing.expect(!detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    H.setProc(root, "200", "wps.exe\n", "C:\\WPS\\wps.exe\x00");
    try std.testing.expect(!detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    // 4. Steam reaper game vs Proton tool AppId vs Reaper DAW
    H.setProc(root, "200", "reaper\n", "reaper\x00SteamLaunch\x00AppId=1091500\x00--\x00");
    try std.testing.expect(detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    H.setProc(root, "200", "reaper\n", "reaper\x00SteamLaunch\x00AppId=1493710\x00--\x00");
    try std.testing.expect(!detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    H.setProc(root, "200", "reaper\n", "/usr/bin/reaper\x00proj.rpp\x00");
    try std.testing.expect(!detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    // 5. Minecraft Java vs plain Java server
    H.setProc(root, "200", "java\n", "java\x00-Xmx4G\x00net.fabricmc.loader.impl.launch.knot.KnotClient\x00");
    try std.testing.expect(detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    H.setProc(root, "200", "java\n", "java\x00-jar\x00server.jar\x00");
    try std.testing.expect(!detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    // 6. Steam startup shader-cache / compatdata/0 probes vs real Proton game
    H.setProc(root, "200", "python3\n", "/usr/bin/python3\x00/home/u/.local/share/Steam/compatibilitytools.d/GE-Proton11-11/proton\x00waitforexitandrun\x00/home/u/.local/share/Steam/bin/d3ddriverquery64.exe\x00");
    try std.testing.expect(!detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    H.setProc(root, "200", "d3ddriverquery6\n", "wine64-preloader\x00Z:\\home\\u\\.local\\share\\Steam\\bin\\d3ddriverquery64.exe\x00");
    try std.testing.expect(!detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    H.setProc(root, "200", "python3\n", "/usr/bin/python3\x00/home/u/.local/share/Steam/proton\x00waitforexitandrun\x00Z:\\tmp\\probe.exe\x00");
    {
        var epbuf: [160]u8 = undefined;
        const ep = try std.fmt.bufPrintSentinel(&epbuf, "{s}/200/environ", .{root}, 0);
        H.writeFile(ep, "STEAM_COMPAT_DATA_PATH=/home/u/.local/share/Steam/steamapps/compatdata/0\x00PROTONPATH=/tmp/p\x00");
    }
    try std.testing.expect(!detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    H.setProc(root, "200", "vulkandriverque\n", "/home/u/.local/share/Steam/ubuntu12_64/vulkandriverquery\x00");
    try std.testing.expect(!detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    H.setProc(root, "200", "fossilize_repla\n", "/home/u/.local/share/Steam/steamrt64/fossilize_replay\x00");
    try std.testing.expect(!detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    H.setProc(root, "200", "steam\n", "/home/u/.local/share/Steam/steamrt64/steam\x00-srt-logger-opened\x00");
    try std.testing.expect(!detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    H.setProc(root, "200", "x86_64-linux-gn\n", "/home/u/.local/share/Steam/steamrt64/pv-runtime/steam-runtime-tools-0/x86_64-linux-gnu-srt-launcher-service\x00");
    try std.testing.expect(!detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    H.setProc(root, "200", "python3\n", "/usr/bin/python3\x00/home/u/.local/share/Steam/proton\x00waitforexitandrun\x00/home/u/.local/share/Steam/steamapps/common/Hades/Hades.exe\x00");
    {
        var epbuf: [160]u8 = undefined;
        const ep = try std.fmt.bufPrintSentinel(&epbuf, "{s}/200/environ", .{root}, 0);
        H.writeFile(ep, "STEAM_COMPAT_DATA_PATH=/home/u/.local/share/Steam/steamapps/compatdata/1145360\x00STEAM_COMPAT_APP_ID=1145360\x00");
    }
    try std.testing.expect(detectGameRunningInProc(root.ptr, 1, 1000, false, &conf));
    H.cleanPid(root, "200");

    // 7. Hysteresis: 2 hits to confirm, 4 misses to clear
    var mon: PolicyMonitor = .{};
    mon.stepGameWatch(true);
    try std.testing.expect(!mon.game_running);
    mon.stepGameWatch(true);
    try std.testing.expect(mon.game_running);
    mon.stepGameWatch(false);
    mon.stepGameWatch(false);
    mon.stepGameWatch(false);
    try std.testing.expect(mon.game_running);
    mon.stepGameWatch(false);
    try std.testing.expect(!mon.game_running);
}

test "battery skips Device scope peripherals and PSI CPU hysteresis" {
    const H = struct {
        fn mkDir(p: [:0]const u8) void {
            _ = linux.mkdir(p.ptr, 0o755);
        }
        fn writeFile(p: [:0]const u8, data: []const u8) void {
            const rc = linux.open(p.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644);
            if (linux.errno(rc) != .SUCCESS) return;
            const fd: i32 = @intCast(rc);
            defer _ = linux.close(fd);
            _ = linux.write(fd, data.ptr, data.len);
        }
        fn cleanDev(root: []const u8, dev: []const u8) void {
            var b: [256]u8 = undefined;
            for ([_][]const u8{ "type", "scope", "status", "online" }) |f| {
                if (std.fmt.bufPrintSentinel(&b, "{s}/{s}/{s}", .{ root, dev, f }, 0)) |p| _ = linux.unlink(p.ptr) else |_| {}
            }
            if (std.fmt.bufPrintSentinel(&b, "{s}/{s}", .{ root, dev }, 0)) |d| _ = linux.rmdir(d.ptr) else |_| {}
        }
    };

    var rbuf: [128]u8 = undefined;
    const root = try std.fmt.bufPrintSentinel(&rbuf, "/tmp/lg-pwr-test-{d}", .{linux.getpid()}, 0);
    H.mkDir(root);
    defer {
        H.cleanDev(root, "hidpp_battery_0");
        H.cleanDev(root, "BAT0");
        H.cleanDev(root, "AC");
        _ = linux.rmdir(root.ptr);
    }

    var b: [256]u8 = undefined;
    // Peripheral wireless mouse battery discharging -> must NOT count as laptop on battery
    H.mkDir(try std.fmt.bufPrintSentinel(&b, "{s}/hidpp_battery_0", .{root}, 0));
    H.writeFile(try std.fmt.bufPrintSentinel(&b, "{s}/hidpp_battery_0/type", .{root}, 0), "Battery\n");
    H.writeFile(try std.fmt.bufPrintSentinel(&b, "{s}/hidpp_battery_0/scope", .{root}, 0), "Device\n");
    H.writeFile(try std.fmt.bufPrintSentinel(&b, "{s}/hidpp_battery_0/status", .{root}, 0), "Discharging\n");
    try std.testing.expect(!readBatteryDischargingInDir(root.ptr));

    // System battery discharging + AC offline -> true
    H.mkDir(try std.fmt.bufPrintSentinel(&b, "{s}/BAT0", .{root}, 0));
    H.writeFile(try std.fmt.bufPrintSentinel(&b, "{s}/BAT0/type", .{root}, 0), "Battery\n");
    H.writeFile(try std.fmt.bufPrintSentinel(&b, "{s}/BAT0/status", .{root}, 0), "Discharging\n");
    H.mkDir(try std.fmt.bufPrintSentinel(&b, "{s}/AC", .{root}, 0));
    H.writeFile(try std.fmt.bufPrintSentinel(&b, "{s}/AC/type", .{root}, 0), "Mains\n");
    H.writeFile(try std.fmt.bufPrintSentinel(&b, "{s}/AC/online", .{root}, 0), "0\n");
    try std.testing.expect(readBatteryDischargingInDir(root.ptr));

    // AC online -> false
    H.writeFile(try std.fmt.bufPrintSentinel(&b, "{s}/AC/online", .{root}, 0), "1\n");
    try std.testing.expect(!readBatteryDischargingInDir(root.ptr));

    // PSI parsing + hysteresis
    const psi = "some avg10=23.45 avg60=10.00 avg300=5.00 total=123\nfull avg10=99.00 avg60=0.00 avg300=0.00 total=0\n";
    try std.testing.expectApproxEqAbs(@as(f64, 23.45), parsePsiSomeAvg10(psi).?, 1e-6);
    try std.testing.expect(applyCpuHysteresis(false, 20.0, 20.0, 5.0));
    try std.testing.expect(applyCpuHysteresis(true, 12.0, 20.0, 5.0));
    try std.testing.expect(!applyCpuHysteresis(true, 5.0, 20.0, 5.0));
    try std.testing.expect(!applyCpuHysteresis(false, 12.0, 20.0, 5.0));
}
