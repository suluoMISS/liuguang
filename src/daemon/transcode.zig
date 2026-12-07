// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const core = @import("core");
const pg = core.pathguard;
const media = @import("media.zig");
const Dirent = extern struct { d_ino: u64, d_off: i64, d_reclen: u16, d_type: u8, d_name: [256]u8 };
extern "c" fn opendir(path: [*:0]const u8) ?*anyopaque;
extern "c" fn readdir(dir: *anyopaque) ?*Dirent;
extern "c" fn closedir(dir: *anyopaque) c_int;

pub fn sweepStaleTemps(dir_path: []const u8, needle: []const u8) void {
    var dz_buf: [4096]u8 = undefined;
    const dz = pg.toZ(&dz_buf, dir_path) catch return;
    const dp = opendir(dz.ptr) orelse return;
    defer _ = closedir(dp);
    while (readdir(dp)) |ent| {
        const nm = std.mem.span(@as([*:0]const u8, @ptrCast(&ent.d_name[0])));
        if (std.mem.eql(u8, nm, ".") or std.mem.eql(u8, nm, "..")) continue;
        if (std.mem.indexOf(u8, nm, needle) == null) continue;
        var fbuf: [4096]u8 = undefined;
        const fz = pg.fmtZ(&fbuf, "{s}/{s}", .{ std.mem.trimEnd(u8, dir_path, "/"), nm }) catch continue;
        _ = linux.unlink(fz.ptr);
    }
}

pub const PollFinished = struct {
    source_path: []const u8,
    cache_path: []const u8,
    ok: bool,
    err_msg: []const u8,
};

pub const JobState = enum {
    queued,
    running,
    ready,
    failed,
    pub fn wire(self: JobState) []const u8 {
        return @tagName(self);
    }
};
pub const TranscodeJob = struct {
    source_path: []u8,
    cache_path: []u8,
    part_path: []u8,
    state: JobState = .queued,
    progress: u8 = 0,
    pid: i32 = -1,
    prog_fd: i32 = -1,
    err_fd: i32 = -1,
    duration_ms: u64 = 0,
    started_ns: u64 = 0,
    last_activity_ns: u64 = 0,
    prog_buf: [256]u8 = @splat(0),
    prog_len: usize = 0,
    err_buf: [256]u8 = @splat(0),
    err_len: usize = 0,
    err_msg: ?[]const u8 = null,
    is_hdr: bool = false,
    is_high_bit: bool = false,
    src_width: u32 = 0,
    can_fallback_cpu: bool = false,
    used_fallback: bool = false,
    reported: bool = false,
    pub fn deinit(self: *TranscodeJob, gpa: std.mem.Allocator) void {
        self.terminate();
        gpa.free(self.source_path);
        gpa.free(self.cache_path);
        gpa.free(self.part_path);
    }
    fn closePipes(self: *TranscodeJob) void {
        if (self.prog_fd >= 0) {
            _ = linux.close(self.prog_fd);
            self.prog_fd = -1;
        }
        if (self.err_fd >= 0) {
            _ = linux.close(self.err_fd);
            self.err_fd = -1;
        }
    }
    /// Terminates entire process group via direct linux.kill(-pgid, SIGTERM).
    /// Fixes P1 Bug #14 where spawning external `kill` failed silently under minimal PATH.
    pub fn terminate(self: *TranscodeJob) void {
        self.closePipes();
        if (self.pid > 0) {
            _ = linux.kill(-self.pid, linux.SIG.TERM);
            var status: i32 = 0;
            _ = linux.waitpid(self.pid, &status, linux.W.NOHANG);
            self.pid = -1;
        }
    }
};
pub const Transcoder = struct {
    jobs: std.ArrayList(TranscodeJob) = .empty,
    pub fn deinit(self: *Transcoder, gpa: std.mem.Allocator) void {
        for (self.jobs.items) |*j| j.deinit(gpa);
        self.jobs.deinit(gpa);
    }
    pub fn cachePathBuf(buf: *[4096]u8, cache_dir: []const u8, source_path: []const u8, config: *const core.config.Config) ![:0]const u8 {
        var mtime: i64 = 0;
        var sz: u64 = 0;
        var zbuf: [4096]u8 = undefined;
        if (pg.toZ(&zbuf, source_path)) |z| {
            var st: linux.Statx = undefined;
            if (linux.errno(linux.statx(linux.AT.FDCWD, z.ptr, 0, .{ .SIZE = true, .MTIME = true }, &st)) == .SUCCESS) {
                mtime = st.mtime.sec;
                sz = st.size;
            }
        } else |_| {}
        var key_buf: [4608]u8 = undefined;
        const key = try std.fmt.bufPrint(&key_buf, "{s}|{d}|{d}|{d}|{s}|{d}|{d}|{d:.2}|{s}|{s}|v4", .{
            source_path,
            mtime,
            sz,
            config.transcode_max_width,
            config.hdr_tonemap,
            config.hdr_peak_nits,
            config.hdr_reference_white_nits,
            config.hdr_desaturation,
            config.transcode_encoder,
            config.transcode_crf_or_bitrate,
        });
        const hash = pg.sha256Hex(key);
        return pg.fmtZ(buf, "{s}/{s}.mp4", .{ std.mem.trimEnd(u8, cache_dir, "/"), hash });
    }
    pub fn cachePathFor(gpa: std.mem.Allocator, cache_dir: []const u8, source_path: []const u8, config: *const core.config.Config) ![]u8 {
        var buf: [4096]u8 = undefined;
        const path = try cachePathBuf(&buf, cache_dir, source_path, config);
        return pg.fmtInto(gpa, "{s}", .{path});
    }
    /// Zero-allocation lookup of a ready transcoded cache file for `source_path`.
    pub fn readyCachePathBuf(
        self: *Transcoder,
        buf: *[4096]u8,
        cache_dir: []const u8,
        source_path: []const u8,
        config: *const core.config.Config,
    ) ?[]const u8 {
        if (std.ascii.eqlIgnoreCase(config.transcode, "off")) return null;
        for (self.jobs.items) |*j| {
            if (std.mem.eql(u8, j.source_path, source_path)) {
                if (j.state == .running) self.pollJob(j, config);
                if (j.state == .ready and fileReady(j.cache_path)) {
                    const n = pg.copyToBuf(buf, j.cache_path);
                    return if (n > 0) buf[0..n] else null;
                }
            }
        }
        const cand = cachePathBuf(buf, cache_dir, source_path, config) catch return null;
        return if (fileReady(cand)) cand else null;
    }
    pub fn findJob(self: *Transcoder, source_path: []const u8, config: *const core.config.Config) ?*TranscodeJob {
        var idx = self.jobs.items.len;
        while (idx > 0) {
            idx -= 1;
            const j = &self.jobs.items[idx];
            if (std.mem.eql(u8, j.source_path, source_path)) {
                if (j.state == .running) self.pollJob(j, config);
                return j;
            }
        }
        return null;
    }
    pub fn findOrStart(
        self: *Transcoder,
        gpa: std.mem.Allocator,
        cache_dir: []const u8,
        source_path: []const u8,
        probe_opt: ?media.ProbeInfo,
        config: *const core.config.Config,
        force: bool,
    ) !*TranscodeJob {
        if (!force) {
            if (self.findJob(source_path, config)) |existing| {
                if (existing.state != .failed) return existing;
            }
        }
        try pg.mkdirAll(cache_dir);
        const out_path = try cachePathFor(gpa, cache_dir, source_path, config);
        errdefer gpa.free(out_path);
        const part_path = try pg.fmtInto(gpa, "{s}.part.mp4", .{out_path});
        errdefer gpa.free(part_path);
        const pinfo = probe_opt orelse (media.probeFile(gpa, source_path) catch media.ProbeInfo{});
        const pf = pinfo.pixFmtSlice();
        const is_high_bit = std.mem.indexOf(u8, pf, "10") != null or std.mem.indexOf(u8, pf, "12") != null;
        var job: TranscodeJob = .{
            .source_path = try pg.fmtInto(gpa, "{s}", .{source_path}),
            .cache_path = out_path,
            .part_path = part_path,
            .duration_ms = pinfo.duration_ms,
            .is_hdr = pinfo.is_hdr,
            .is_high_bit = is_high_bit,
            .src_width = pinfo.width,
        };
        if (std.ascii.eqlIgnoreCase(config.transcode, "off")) {
            job.state = .failed;
            job.err_msg = "transcode disabled";
        } else if (!force and fileReady(out_path)) {
            job.state = .ready;
            job.progress = 100;
            job.reported = true;
        } else {
            try spawnFfmpeg(&job, config, false);
        }
        try self.jobs.append(gpa, job);
        return &self.jobs.items[self.jobs.items.len - 1];
    }
    pub fn pollAllNotify(self: *Transcoder, config: *const core.config.Config, out_buf: []PollFinished) usize {
        var cnt: usize = 0;
        for (self.jobs.items) |*j| {
            if (j.state == .running) self.pollJob(j, config);
            if (!j.reported and (j.state == .ready or j.state == .failed)) {
                j.reported = true;
                if (cnt < out_buf.len) {
                    out_buf[cnt] = .{
                        .source_path = j.source_path,
                        .cache_path = j.cache_path,
                        .ok = (j.state == .ready),
                        .err_msg = j.err_msg orelse (if (j.err_len > 0) j.err_buf[0..j.err_len] else "transcode failed"),
                    };
                    cnt += 1;
                }
            }
        }
        return cnt;
    }
    pub fn pollAll(self: *Transcoder, config: *const core.config.Config) bool {
        var tmp: [8]PollFinished = undefined;
        return self.pollAllNotify(config, &tmp) > 0;
    }
    pub fn hasActive(self: *const Transcoder) bool {
        for (self.jobs.items) |j| {
            if (j.state == .running) return true;
        }
        return false;
    }
    fn drainProgressPipe(j: *TranscodeJob, now_ns: u64) void {
        if (j.prog_fd < 0) return;
        var tmp: [512]u8 = undefined;
        while (true) {
            const nr = linux.read(j.prog_fd, &tmp, tmp.len);
            if (linux.errno(nr) != .SUCCESS or nr == 0) break;
            j.last_activity_ns = now_ns;
            for (tmp[0..nr]) |ch| {
                if (ch == '\n' or ch == '\r') {
                    const line = std.mem.trim(u8, j.prog_buf[0..j.prog_len], " \t");
                    if (std.mem.startsWith(u8, line, "out_time_us=") or std.mem.startsWith(u8, line, "out_time_ms=")) {
                        const val_s = line[12..];
                        if (std.fmt.parseInt(i64, val_s, 10)) |us| {
                            if (us > 0 and j.duration_ms > 0) {
                                const pct_u64 = (@as(u64, @intCast(us)) * 100) / (j.duration_ms * 1000);
                                j.progress = @intCast(std.math.clamp(pct_u64, 1, 99));
                            } else if (us > 0 and j.progress < 95) {
                                j.progress = @min(95, j.progress + 1);
                            }
                        } else |_| {}
                    }
                    j.prog_len = 0;
                } else if (j.prog_len < j.prog_buf.len) {
                    j.prog_buf[j.prog_len] = ch;
                    j.prog_len += 1;
                }
            }
        }
    }
    fn drainErrPipe(j: *TranscodeJob) void {
        if (j.err_fd < 0) return;
        var tmp: [256]u8 = undefined;
        while (true) {
            const nr = linux.read(j.err_fd, &tmp, tmp.len);
            if (linux.errno(nr) != .SUCCESS or nr == 0) break;
            const trimmed = std.mem.trim(u8, tmp[0..nr], " \t\r\n");
            if (trimmed.len > 0) {
                j.err_len = pg.copyToBuf(&j.err_buf, trimmed);
            }
        }
    }
    fn pollJob(_: *Transcoder, j: *TranscodeJob, config: *const core.config.Config) void {
        if (j.pid <= 0) return;
        const now_ns = core.loop.monoNs();
        drainProgressPipe(j, now_ns);
        drainErrPipe(j);
        var status: i32 = 0;
        const rc = linux.waitpid(j.pid, &status, linux.W.NOHANG);
        if (linux.errno(rc) != .SUCCESS or rc == 0) {
            const elapsed = now_ns -| j.started_ns;
            const stalled = now_ns -| j.last_activity_ns;
            if (elapsed >= 20 * 60 * std.time.ns_per_s or stalled >= 90 * std.time.ns_per_s) {
                _ = linux.kill(-j.pid, linux.SIG.KILL);
                _ = linux.waitpid(j.pid, &status, 0);
                j.pid = -1;
                j.closePipes();
                var pbuf: [4096]u8 = undefined;
                if (pg.toZ(&pbuf, j.part_path)) |pz| _ = linux.unlink(pz.ptr) else |_| {}
                j.err_msg = "transcode timed out";
                j.state = .failed;
            }
            return;
        }
        j.pid = -1;
        drainProgressPipe(j, now_ns);
        drainErrPipe(j);
        j.closePipes();
        const ustat: u32 = @bitCast(status);
        var pbuf: [4096]u8 = undefined;
        var dbuf: [4096]u8 = undefined;
        const pz = pg.toZ(&pbuf, j.part_path) catch null;
        const dz = pg.toZ(&dbuf, j.cache_path) catch null;
        if (linux.W.IFEXITED(ustat) and linux.W.EXITSTATUS(ustat) == 0 and pz != null and dz != null and
            linux.errno(linux.rename(pz.?.ptr, dz.?.ptr)) == .SUCCESS)
        {
            j.state = .ready;
            j.progress = 100;
        } else {
            if (pz) |s| _ = linux.unlink(s.ptr);
            // Automatic 1-shot CPU fallback only when transcode_encoder == "auto" (never when "gpu").
            if (j.can_fallback_cpu and !j.used_fallback) {
                j.used_fallback = true;
                j.progress = 1;
                j.err_len = 0;
                j.err_msg = null;
                spawnFfmpeg(j, config, true) catch {
                    j.state = .failed;
                    if (j.err_len > 0) j.err_msg = j.err_buf[0..j.err_len];
                };
            } else {
                j.state = .failed;
                if (j.err_len > 0) j.err_msg = j.err_buf[0..j.err_len] else if (j.err_msg == null) j.err_msg = "ffmpeg transcode failed";
            }
        }
    }
};

fn fileReady(path: []const u8) bool {
    var zbuf: [4096]u8 = undefined;
    const z = pg.toZ(&zbuf, path) catch return false;
    var st: linux.Statx = undefined;
    return linux.errno(linux.statx(linux.AT.FDCWD, z.ptr, 0, .{ .SIZE = true }, &st)) == .SUCCESS and st.size > 1024;
}

fn pathExists(path: [*:0]const u8) bool {
    var st: linux.Statx = undefined;
    return linux.errno(linux.statx(linux.AT.FDCWD, path, 0, .{ .TYPE = true }, &st)) == .SUCCESS;
}

pub const FfmpegPlan = struct {
    encoder_buf: [64]u8 = @splat(0),
    encoder_len: usize = 0,
    vaapi_dev_buf: [64]u8 = @splat(0),
    vaapi_dev_len: usize = 0,
    vf_buf: [512]u8 = @splat(0),
    vf_len: usize = 0,
    rate_buf: [8][48]u8 = undefined,
    rate_lens: [8]usize = @splat(0),
    rate_cnt: usize = 0,
    add_preset_veryfast: bool = false,
    add_hvc1_tag: bool = false,
    use_vaapi_upload: bool = false,
    can_fallback_cpu: bool = false,

    pub fn encoder(self: *const FfmpegPlan) []const u8 {
        return self.encoder_buf[0..self.encoder_len];
    }
    pub fn vf(self: *const FfmpegPlan) []const u8 {
        return self.vf_buf[0..self.vf_len];
    }
    pub fn vaapiDev(self: *const FfmpegPlan) []const u8 {
        return self.vaapi_dev_buf[0..self.vaapi_dev_len];
    }
    pub fn rateArg(self: *const FfmpegPlan, idx: usize) []const u8 {
        return self.rate_buf[idx][0..self.rate_lens[idx]];
    }
    fn pushRate(self: *FfmpegPlan, s: []const u8) void {
        if (self.rate_cnt >= self.rate_buf.len or s.len == 0 or s.len >= self.rate_buf[0].len) return;
        const n = pg.copyToBuf(&self.rate_buf[self.rate_cnt], s);
        self.rate_buf[self.rate_cnt][n] = 0;
        self.rate_lens[self.rate_cnt] = n;
        self.rate_cnt += 1;
    }
    fn setEncoder(self: *FfmpegPlan, s: []const u8) void {
        const n = pg.copyToBuf(self.encoder_buf[0 .. self.encoder_buf.len - 1], s);
        self.encoder_buf[n] = 0;
        self.encoder_len = n;
    }
};

fn isBareNumericOrBitrate(tok: []const u8) bool {
    return tok.len > 0 and tok[0] >= '0' and tok[0] <= '9';
}

fn isCpuEncoder(name: []const u8) bool {
    return std.mem.eql(u8, name, "libx264") or std.mem.eql(u8, name, "libx265") or
        std.mem.eql(u8, name, "libsvtav1") or std.mem.eql(u8, name, "libvpx-vp9");
}

pub fn buildFfmpegPlan(
    config: *const core.config.Config,
    is_hdr: bool,
    is_high_bit: bool,
    src_width: u32,
    force_cpu_fallback: bool,
    has_nvidia: bool,
    vaapi_node: ?[]const u8,
) FfmpegPlan {
    var plan: FfmpegPlan = .{};
    // Parse `transcode_crf_or_bitrate` into optional encoder + rate tokens.
    var spec_enc: ?[]const u8 = null;
    var extra_toks: [8][]const u8 = undefined;
    var extra_cnt: usize = 0;
    var it = std.mem.tokenizeAny(u8, config.transcode_crf_or_bitrate, " \t");
    if (it.next()) |first| {
        if (first[0] == '-') {
            extra_toks[extra_cnt] = first;
            extra_cnt += 1;
        } else if (isBareNumericOrBitrate(first)) {
            const has_unit = first[first.len - 1] == 'M' or first[first.len - 1] == 'm' or first[first.len - 1] == 'k' or first[first.len - 1] == 'K';
            extra_toks[0] = if (has_unit) "-b:v" else "-crf";
            extra_toks[1] = first;
            extra_cnt = 2;
        } else {
            spec_enc = first;
        }
    }
    while (it.next()) |tok| {
        if (extra_cnt < extra_toks.len) {
            extra_toks[extra_cnt] = tok;
            extra_cnt += 1;
        }
    }

    const want_cpu = force_cpu_fallback or std.ascii.eqlIgnoreCase(config.transcode_encoder, "cpu");
    const want_gpu_only = std.ascii.eqlIgnoreCase(config.transcode_encoder, "gpu");

    if (want_cpu) {
        const use_x265 = !force_cpu_fallback and spec_enc != null and std.mem.eql(u8, spec_enc.?, "libx265");
        plan.setEncoder(if (use_x265) "libx265" else "libx264");
        plan.add_preset_veryfast = true;
        plan.add_hvc1_tag = use_x265;
        if (!force_cpu_fallback and extra_cnt > 0) {
            for (extra_toks[0..extra_cnt]) |t| plan.pushRate(t);
        } else {
            plan.pushRate("-crf");
            plan.pushRate("20");
        }
    } else {
        // GPU or auto policy.
        const raw_enc = spec_enc orelse "h264_nvenc";
        const spec_is_vaapi = std.mem.indexOf(u8, raw_enc, "vaapi") != null;
        const spec_is_nvenc = std.mem.indexOf(u8, raw_enc, "nvenc") != null;
        if (spec_is_vaapi or (spec_is_nvenc and !has_nvidia and vaapi_node != null)) {
            const va_enc = if (spec_is_vaapi) raw_enc else "h264_vaapi";
            plan.setEncoder(va_enc);
            plan.use_vaapi_upload = true;
            plan.add_hvc1_tag = std.mem.indexOf(u8, va_enc, "hevc") != null;
            const node = vaapi_node orelse "/dev/dri/renderD128";
            const n = pg.copyToBuf(plan.vaapi_dev_buf[0 .. plan.vaapi_dev_buf.len - 1], node);
            plan.vaapi_dev_buf[n] = 0;
            plan.vaapi_dev_len = n;
        } else if (isCpuEncoder(raw_enc) and !want_gpu_only) {
            plan.setEncoder(raw_enc);
            plan.add_preset_veryfast = true;
            plan.add_hvc1_tag = std.mem.eql(u8, raw_enc, "libx265");
        } else {
            plan.setEncoder(raw_enc);
            plan.add_hvc1_tag = std.mem.indexOf(u8, raw_enc, "hevc") != null;
        }
        if (extra_cnt > 0) {
            for (extra_toks[0..extra_cnt]) |t| plan.pushRate(t);
        } else if (plan.add_preset_veryfast) {
            plan.pushRate("-crf");
            plan.pushRate("20");
        } else {
            plan.pushRate("-b:v");
            plan.pushRate("20M");
        }
        plan.can_fallback_cpu = !want_gpu_only and !isCpuEncoder(plan.encoder());
    }

    // Build filtergraph: HDR tonemap (zscale+tonemap) -> bit-depth / scale -> optional VAAPI hwupload.
    const is_h264 = std.mem.indexOf(u8, plan.encoder(), "264") != null;
    const eff_max_w: u32 = if (config.transcode_max_width >= 320)
        (if (is_h264) @min(config.transcode_max_width, 4096) else config.transcode_max_width)
    else if (is_h264 and src_width > 4096)
        4096
    else
        0;

    const curve: ?[]const u8 = if (force_cpu_fallback or !is_hdr or std.ascii.eqlIgnoreCase(config.hdr_tonemap, "none"))
        null
    else if (std.ascii.eqlIgnoreCase(config.hdr_tonemap, "auto"))
        "hable"
    else
        config.hdr_tonemap;

    var pos: usize = 0;
    const appendVf = struct {
        fn f(buf: *[512]u8, p: *usize, comptime fmt: []const u8, args: anytype) void {
            if (p.* > 0 and p.* + 1 < buf.len) {
                buf[p.*] = ',';
                p.* += 1;
            }
            const wrote = std.fmt.bufPrint(buf[p.* .. buf.len - 1], fmt, args) catch return;
            p.* += wrote.len;
        }
    }.f;

    if (curve) |cv| {
        if (eff_max_w > 0) {
            const mid = @max(eff_max_w, std.math.clamp(eff_max_w * 2, 1920, 2560));
            appendVf(&plan.vf_buf, &pos, "scale='min({d},iw)':-2:flags=lanczos,format=yuv420p10le", .{mid});
        } else {
            appendVf(&plan.vf_buf, &pos, "format=yuv420p10le", .{});
        }
        const ref_w = @max(@as(u32, 50), config.hdr_reference_white_nits);
        const peak_ratio = @as(f64, @floatFromInt(config.hdr_peak_nits)) / @as(f64, @floatFromInt(ref_w));
        appendVf(
            &plan.vf_buf,
            &pos,
            "zscale=t=linear:npl={d},format=gbrpf32le,zscale=p=bt709,tonemap=tonemap={s}:desat={d:.2}:peak={d:.3},zscale=t=bt709:m=bt709:r=tv,format=yuv420p",
            .{ ref_w, cv, config.hdr_desaturation, peak_ratio },
        );
        if (eff_max_w > 0) appendVf(&plan.vf_buf, &pos, "scale='min({d},iw)':-2:flags=lanczos", .{eff_max_w});
    } else {
        if (eff_max_w > 0) appendVf(&plan.vf_buf, &pos, "scale='min({d},iw)':-2", .{eff_max_w});
        if (is_high_bit and !plan.use_vaapi_upload) appendVf(&plan.vf_buf, &pos, "format=yuv420p", .{});
    }
    if (plan.use_vaapi_upload) appendVf(&plan.vf_buf, &pos, "format=nv12,hwupload", .{});
    plan.vf_buf[pos] = 0;
    plan.vf_len = pos;
    return plan;
}

fn detectVaapiNode(buf: *[64]u8, hint: []const u8) ?[]const u8 {
    if (std.ascii.eqlIgnoreCase(hint, "off") or std.ascii.eqlIgnoreCase(hint, "disabled")) return null;
    if (hint.len > 0 and !std.ascii.eqlIgnoreCase(hint, "auto") and !std.ascii.eqlIgnoreCase(hint, "on") and !std.ascii.eqlIgnoreCase(hint, "force")) {
        const z = std.fmt.bufPrintSentinel(buf, "{s}", .{hint}, 0) catch return null;
        return if (pathExists(z.ptr)) z else null;
    }
    var n: u32 = 128;
    while (n < 136) : (n += 1) {
        const z = std.fmt.bufPrintSentinel(buf, "/dev/dri/renderD{d}", .{n}, 0) catch continue;
        if (pathExists(z.ptr)) return z;
    }
    return null;
}

fn spawnFfmpeg(job: *TranscodeJob, config: *const core.config.Config, force_cpu_fallback: bool) !void {
    var src_buf: [4096]u8 = undefined;
    const src_z = try pg.toZ(&src_buf, job.source_path);
    var part_buf: [4096]u8 = undefined;
    const part_z = try pg.toZ(&part_buf, job.part_path);
    var va_buf: [64]u8 = undefined;
    const va_node = detectVaapiNode(&va_buf, config.video_vaapi);
    const has_nv = pathExists("/dev/nvidia0");
    var plan = buildFfmpegPlan(config, job.is_hdr, job.is_high_bit, job.src_width, force_cpu_fallback, has_nv, va_node);
    job.can_fallback_cpu = plan.can_fallback_cpu;

    const prog_name: []const u8 = if (!std.ascii.eqlIgnoreCase(config.transcode, "auto") and config.transcode.len > 0)
        config.transcode
    else
        "ffmpeg";
    var prog_buf: [4096]u8 = undefined;
    const prog_z = try pg.toZ(&prog_buf, prog_name);

    var prog_pipe = [2]i32{ -1, -1 };
    var err_pipe = [2]i32{ -1, -1 };
    if (linux.errno(linux.pipe2(&prog_pipe, .{ .CLOEXEC = true })) != .SUCCESS) prog_pipe = .{ -1, -1 };
    if (linux.errno(linux.pipe2(&err_pipe, .{ .CLOEXEC = true })) != .SUCCESS) err_pipe = .{ -1, -1 };

    const pid_rc = linux.fork();
    if (linux.errno(pid_rc) != .SUCCESS) {
        if (prog_pipe[0] >= 0) _ = linux.close(prog_pipe[0]);
        if (prog_pipe[1] >= 0) _ = linux.close(prog_pipe[1]);
        if (err_pipe[0] >= 0) _ = linux.close(err_pipe[0]);
        if (err_pipe[1] >= 0) _ = linux.close(err_pipe[1]);
        job.state = .failed;
        return;
    }
    const pid: i32 = @intCast(pid_rc);
    if (pid == 0) {
        _ = linux.setsid();
        const devnull = linux.open("/dev/null", .{ .ACCMODE = .RDWR }, 0);
        if (linux.errno(devnull) == .SUCCESS) {
            const dn: i32 = @intCast(devnull);
            _ = linux.dup2(dn, 0);
            if (prog_pipe[1] < 0) _ = linux.dup2(dn, 1);
            if (err_pipe[1] < 0) _ = linux.dup2(dn, 2);
            _ = linux.close(dn);
        }
        if (prog_pipe[0] >= 0) _ = linux.close(prog_pipe[0]);
        if (prog_pipe[1] >= 0) {
            _ = linux.dup2(prog_pipe[1], 1);
            _ = linux.close(prog_pipe[1]);
        }
        if (err_pipe[0] >= 0) _ = linux.close(err_pipe[0]);
        if (err_pipe[1] >= 0) {
            _ = linux.dup2(err_pipe[1], 2);
            _ = linux.close(err_pipe[1]);
        }
        var args: [48:null]?[*:0]const u8 = @splat(null);
        var n: usize = 0;
        const push = struct {
            fn f(arr: *[48:null]?[*:0]const u8, cnt: *usize, s: [*:0]const u8) void {
                if (cnt.* < 47) {
                    arr[cnt.*] = s;
                    cnt.* += 1;
                }
            }
        }.f;
        push(&args, &n, prog_z.ptr);
        push(&args, &n, "-hide_banner");
        push(&args, &n, "-loglevel");
        push(&args, &n, "error");
        push(&args, &n, "-progress");
        push(&args, &n, "pipe:1");
        push(&args, &n, "-nostats");
        push(&args, &n, "-y");
        push(&args, &n, "-nostdin");
        if (plan.use_vaapi_upload and plan.vaapi_dev_len > 0) {
            push(&args, &n, "-vaapi_device");
            push(&args, &n, @ptrCast(&plan.vaapi_dev_buf[0]));
        }
        push(&args, &n, "-i");
        push(&args, &n, src_z.ptr);
        push(&args, &n, "-map");
        push(&args, &n, "0:v:0");
        push(&args, &n, "-an");
        if (plan.vf_len > 0) {
            push(&args, &n, "-vf");
            push(&args, &n, @ptrCast(&plan.vf_buf[0]));
        }
        push(&args, &n, "-c:v");
        push(&args, &n, @ptrCast(&plan.encoder_buf[0]));
        if (!plan.use_vaapi_upload) {
            push(&args, &n, "-pix_fmt");
            push(&args, &n, "yuv420p");
        }
        if (plan.add_preset_veryfast) {
            push(&args, &n, "-preset");
            push(&args, &n, "veryfast");
        }
        if (plan.add_hvc1_tag) {
            push(&args, &n, "-tag:v");
            push(&args, &n, "hvc1");
        }
        for (0..plan.rate_cnt) |ri| {
            push(&args, &n, @ptrCast(&plan.rate_buf[ri][0]));
        }
        push(&args, &n, "-movflags");
        push(&args, &n, "+faststart");
        push(&args, &n, "-f");
        push(&args, &n, "mp4");
        push(&args, &n, part_z.ptr);
        core.proc.execSearch(prog_name, &args);
    }
    if (prog_pipe[1] >= 0) _ = linux.close(prog_pipe[1]);
    if (err_pipe[1] >= 0) _ = linux.close(err_pipe[1]);
    job.closePipes();
    if (prog_pipe[0] >= 0) {
        _ = linux.fcntl(prog_pipe[0], linux.F.SETFL, @as(u32, @bitCast(linux.O{ .NONBLOCK = true })));
        job.prog_fd = prog_pipe[0];
    }
    if (err_pipe[0] >= 0) {
        _ = linux.fcntl(err_pipe[0], linux.F.SETFL, @as(u32, @bitCast(linux.O{ .NONBLOCK = true })));
        job.err_fd = err_pipe[0];
    }
    job.pid = pid;
    job.state = .running;
    job.progress = 1;
    job.prog_len = 0;
    job.started_ns = core.loop.monoNs();
    job.last_activity_ns = job.started_ns;
}

test "transcode plan wires HDR tonemap, GPU/CPU encoders, bitrate, and cache key sensitivity" {
    const gpa = std.testing.allocator;
    var c = try core.config.Config.initDefault(gpa);
    defer c.deinit(gpa);
    c.hdr_tonemap = "mobius";
    c.hdr_peak_nits = 1200;
    c.hdr_reference_white_nits = 100;
    c.transcode_encoder = "gpu";
    c.transcode_crf_or_bitrate = "hevc_nvenc -b:v 24M";
    const p_nv = buildFfmpegPlan(&c, true, true, 3840, false, true, null);
    try std.testing.expectEqualStrings("hevc_nvenc", p_nv.encoder());
    try std.testing.expect(!p_nv.can_fallback_cpu);
    try std.testing.expect(p_nv.add_hvc1_tag);
    try std.testing.expect(std.mem.indexOf(u8, p_nv.vf(), "tonemap=tonemap=mobius:desat=1.00:peak=12.000") != null);
    try std.testing.expectEqualStrings("-b:v", p_nv.rateArg(0));
    try std.testing.expectEqualStrings("24M", p_nv.rateArg(1));

    // On non-NVIDIA machine with VA-API render node and `auto`, falls back to h264_vaapi + cpu fallback allowed.
    c.transcode_encoder = "auto";
    const p_va = buildFfmpegPlan(&c, false, false, 1920, false, false, "/dev/dri/renderD128");
    try std.testing.expectEqualStrings("h264_vaapi", p_va.encoder());
    try std.testing.expect(p_va.use_vaapi_upload);
    try std.testing.expect(p_va.can_fallback_cpu);

    // CPU mode honors custom CRF.
    c.transcode_encoder = "cpu";
    c.transcode_crf_or_bitrate = "-crf 18";
    const p_cpu = buildFfmpegPlan(&c, false, false, 1920, false, false, null);
    try std.testing.expectEqualStrings("libx264", p_cpu.encoder());
    try std.testing.expectEqualStrings("-crf", p_cpu.rateArg(0));
    try std.testing.expectEqualStrings("18", p_cpu.rateArg(1));

    // Cache path changes when hdr_peak_nits or bitrate changes.
    var b1: [4096]u8 = undefined;
    var b2: [4096]u8 = undefined;
    const k1 = try Transcoder.cachePathBuf(&b1, "/tmp/tc", "/tmp/demo.mp4", &c);
    c.hdr_peak_nits = 2000;
    const k2 = try Transcoder.cachePathBuf(&b2, "/tmp/tc", "/tmp/demo.mp4", &c);
    try std.testing.expect(!std.mem.eql(u8, k1, k2));
}
