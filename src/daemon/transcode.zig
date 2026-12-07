// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const core = @import("core");
const pg = core.pathguard;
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
    err_msg: ?[]const u8 = null,
    pub fn deinit(self: *TranscodeJob, gpa: std.mem.Allocator) void {
        self.terminate();
        gpa.free(self.source_path);
        gpa.free(self.cache_path);
        gpa.free(self.part_path);
    }
    /// Terminates entire process group via direct linux.kill(-pgid, SIGTERM).
    /// Fixes P1 Bug #14 where spawning external `kill` failed silently under minimal PATH.
    pub fn terminate(self: *TranscodeJob) void {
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
    pub fn cachePathFor(gpa: std.mem.Allocator, cache_dir: []const u8, source_path: []const u8, config: *const core.config.Config) ![]u8 {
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
        const key = try std.fmt.bufPrint(&key_buf, "{s}|{d}|{d}|{d}|{s}|{s}", .{
            source_path, mtime, sz, config.transcode_max_width, config.hdr_tonemap, config.transcode_encoder,
        });
        const hash = pg.sha256Hex(key);
        return pg.fmtInto(gpa, "{s}/{s}.mp4", .{ cache_dir, hash });
    }
    pub fn findOrStart(
        self: *Transcoder,
        gpa: std.mem.Allocator,
        cache_dir: []const u8,
        source_path: []const u8,
        config: *const core.config.Config,
        force: bool,
    ) !*TranscodeJob {
        if (!force) {
            for (self.jobs.items) |*j| {
                if (std.mem.eql(u8, j.source_path, source_path)) {
                    self.pollJob(j);
                    return j;
                }
            }
        }
        try pg.mkdirAll(cache_dir);
        const out_path = try cachePathFor(gpa, cache_dir, source_path, config);
        errdefer gpa.free(out_path);
        const part_path = try pg.fmtInto(gpa, "{s}.part.mp4", .{out_path});
        errdefer gpa.free(part_path);
        var job: TranscodeJob = .{
            .source_path = try pg.fmtInto(gpa, "{s}", .{source_path}),
            .cache_path = out_path,
            .part_path = part_path,
        };
        if (std.ascii.eqlIgnoreCase(config.transcode, "off")) {
            job.state = .failed;
            job.err_msg = "transcode disabled";
        } else {
            var out_buf: [4096]u8 = undefined;
            const out_z = try pg.toZ(&out_buf, out_path);
            var st: linux.Statx = undefined;
            if (!force and linux.errno(linux.statx(linux.AT.FDCWD, out_z.ptr, 0, .{ .SIZE = true }, &st)) == .SUCCESS and st.size > 1024) {
                job.state = .ready;
                job.progress = 100;
            } else {
                try spawnFfmpeg(&job, config);
            }
        }
        try self.jobs.append(gpa, job);
        return &self.jobs.items[self.jobs.items.len - 1];
    }
    pub fn pollAll(self: *Transcoder, _: std.mem.Allocator) bool {
        var any_finished = false;
        for (self.jobs.items) |*j| {
            if (j.state == .running) {
                self.pollJob(j);
                if (j.state == .ready or j.state == .failed) any_finished = true;
            }
        }
        return any_finished;
    }
    pub fn hasActive(self: *const Transcoder) bool {
        for (self.jobs.items) |j| {
            if (j.state == .running) return true;
        }
        return false;
    }
    fn pollJob(_: *Transcoder, j: *TranscodeJob) void {
        if (j.pid <= 0) return;
        var status: i32 = 0;
        const rc = linux.waitpid(j.pid, &status, linux.W.NOHANG);
        if (linux.errno(rc) != .SUCCESS or rc == 0) {
            if (j.progress < 90) j.progress += 5;
            return;
        }
        j.pid = -1;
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
            j.state = .failed;
        }
    }
};
fn spawnFfmpeg(job: *TranscodeJob, config: *const core.config.Config) !void {
    var src_buf: [4096]u8 = undefined;
    const src_z = try pg.toZ(&src_buf, job.source_path);
    var part_buf: [4096]u8 = undefined;
    const part_z = try pg.toZ(&part_buf, job.part_path);
    var vf_buf: [128]u8 = undefined;
    var vf_z: ?[:0]u8 = null;
    if (config.transcode_max_width >= 320) {
        vf_z = std.fmt.bufPrintSentinel(&vf_buf, "scale='min({d},iw)':-2", .{config.transcode_max_width}, 0) catch null;
    }
    var bin_buf: [4096]u8 = undefined;
    const bin_custom: ?[:0]const u8 = if (!std.ascii.eqlIgnoreCase(config.transcode, "auto") and config.transcode.len > 0)
        try pg.toZ(&bin_buf, config.transcode)
    else
        null;
    const pid_rc = linux.fork();
    if (linux.errno(pid_rc) != .SUCCESS) {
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
            _ = linux.dup2(dn, 1);
            _ = linux.dup2(dn, 2);
            _ = linux.close(dn);
        }
        var args: [24:null]?[*:0]const u8 = @splat(null);
        var n: usize = 0;
        const push = struct {
            fn f(arr: *[24:null]?[*:0]const u8, cnt: *usize, s: [*:0]const u8) void {
                arr[cnt.*] = s;
                cnt.* += 1;
            }
        }.f;
        push(&args, &n, "ffmpeg");
        push(&args, &n, "-y");
        push(&args, &n, "-nostdin");
        push(&args, &n, "-i");
        push(&args, &n, src_z.ptr);
        push(&args, &n, "-an");
        if (vf_z) |vf| {
            push(&args, &n, "-vf");
            push(&args, &n, vf.ptr);
        }
        push(&args, &n, "-c:v");
        push(&args, &n, "libx264");
        push(&args, &n, "-pix_fmt");
        push(&args, &n, "yuv420p");
        push(&args, &n, "-preset");
        push(&args, &n, "veryfast");
        push(&args, &n, "-crf");
        push(&args, &n, "20");
        push(&args, &n, "-movflags");
        push(&args, &n, "+faststart");
        push(&args, &n, part_z.ptr);
        const envp = [_:null]?[*:0]const u8{ "PATH=/run/current-system/sw/bin:/usr/bin:/bin", null };
        if (bin_custom) |b| _ = linux.execve(b.ptr, &args, &envp);
        _ = linux.execve("/run/current-system/sw/bin/ffmpeg", &args, &envp);
        _ = linux.execve("/usr/bin/ffmpeg", &args, &envp);
        linux.exit_group(127);
    }
    job.pid = pid;
    job.state = .running;
    job.progress = 15;
}
