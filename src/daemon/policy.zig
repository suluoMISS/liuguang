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
    dpms_off: bool = false,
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
        self.on_battery = if (config.pause_on_battery) readBatteryDischarging() else false;
        self.game_running = if (config.detect_games) detectGameRunning(config) else false;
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
            self.cpu_reading = sampleCpuPressure();
            self.cpu_pressure = self.cpu_reading.shedding;
        } else {
            self.cpu_reading = .{};
            self.cpu_pressure = false;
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
        const dpms_off = if (wl_state) |ws| ws.dpms_off else self.display_off;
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
fn readBatteryDischarging() bool {
    const dp = opendir("/sys/class/power_supply") orelse return false;
    defer _ = closedir(dp);
    var tbuf: [32]u8 = undefined;
    var sbuf: [32]u8 = undefined;
    var pbuf: [160]u8 = undefined;
    while (readdir(dp)) |ent| {
        const name = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
        if (name.len == 0 or name[0] == '.') continue;
        const tp = std.fmt.bufPrintSentinel(&pbuf, "/sys/class/power_supply/{s}/type", .{name}, 0) catch continue;
        const ty = readSmallFile(tp, &tbuf) orelse continue;
        if (!std.mem.eql(u8, ty, "Battery")) continue;
        const sp = std.fmt.bufPrintSentinel(&pbuf, "/sys/class/power_supply/{s}/status", .{name}, 0) catch continue;
        if (readSmallFile(sp, &sbuf)) |st| if (std.mem.eql(u8, st, "Discharging")) return true;
    }
    return false;
}
const builtin_games = [_][]const u8{
    "gamescope",
    "wine64-preload",
    "wineserver",
    "proton",
    "reaper",
    "steam_app_",
    "cs2",
    "dota2",
    "hl2_linux",
};
fn detectGameRunning(config: *const cfg.Config) bool {
    const dp = opendir("/proc") orelse return false;
    defer _ = closedir(dp);
    var pbuf: [64]u8 = undefined;
    var cbuf: [64]u8 = undefined;
    while (readdir(dp)) |ent| {
        const name = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
        if (name.len == 0 or name[0] < '0' or name[0] > '9') continue;
        const cp = std.fmt.bufPrintSentinel(&pbuf, "/proc/{s}/comm", .{name}, 0) catch continue;
        const comm = readSmallFile(cp, &cbuf) orelse continue;
        var ignored = false;
        for (config.game_ignore_processes.items) |ig| {
            if (ig.len > 0 and containsIcase(comm, ig)) {
                ignored = true;
                break;
            }
        }
        if (ignored) continue;
        for (config.game_processes.items) |gp| if (gp.len > 0 and containsIcase(comm, gp)) return true;
        for (builtin_games) |bg| if (containsIcase(comm, bg)) return true;
    }
    return false;
}
fn containsIcase(hay: []const u8, ned: []const u8) bool {
    if (ned.len > hay.len) return false;
    var i: usize = 0;
    while (i + ned.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i .. i + ned.len], ned)) return true;
    }
    return false;
}
fn readVramPct() ?u32 {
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
        if (total > 0) return @intCast(@min(100, (used * 100) / total));
    }
    return readNvmlVramPct();
}
const NvmlMemory = extern struct { total: u64, free: u64, used: u64 };
var nvml_tried = false;
var nvml_dev: ?*anyopaque = null;
var nvml_get_mem: ?*const fn (?*anyopaque, *NvmlMemory) callconv(.c) c_int = null;
fn readNvmlVramPct() ?u32 {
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
pub fn sampleCpuPressure() CpuPressureReading {
    var buf: [256]u8 = undefined;
    if (readSmallFile("/proc/pressure/cpu", &buf)) |text| {
        if (std.mem.indexOf(u8, text, "avg10=")) |idx| {
            const rest = text[idx + 6 ..];
            const end = std.mem.indexOfScalar(u8, rest, ' ') orelse rest.len;
            const v = std.math.clamp(std.fmt.parseFloat(f64, rest[0..end]) catch 0.0, 0.0, 100.0);
            return .{ .active = true, .percent = v, .source = "psi", .shedding = v >= 40.0 };
        }
    }
    if (readSmallFile("/proc/loadavg", &buf)) |la| {
        const sp = std.mem.indexOfScalar(u8, la, ' ') orelse la.len;
        const load1 = std.fmt.parseFloat(f64, la[0..sp]) catch 0.0;
        const cpus: f64 = @floatFromInt(@max(1, std.Thread.getCpuCount() catch 4));
        const pct = std.math.clamp((load1 / cpus) * 100.0, 0.0, 100.0);
        return .{ .active = true, .percent = pct, .source = "loadavg", .shedding = load1 >= cpus * 1.25 };
    }
    return .{};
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
        if (linux.errno(linux.statx(linux.AT.FDCWD, fp.ptr, 0, .{ .SIZE = true }, &stx)) == .SUCCESS) {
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
        if (linux.errno(linux.statx(linux.AT.FDCWD, fp.ptr, 0, .{ .TYPE = true, .SIZE = true, .MTIME = true }, &stx)) != .SUCCESS) continue;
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
