// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
//! Disk-cached PNG thumbnailer: reads cached PNGs directly in-process (0.1ms),
//! and isolates rare cache misses into a short-lived ffmpeg child process so FFmpeg never bloats daemon RAM.
const std = @import("std");
const linux = std.os.linux;
const core = @import("core");
const pg = core.pathguard;
const mp4 = @import("mp4.zig");

pub const ThumbResult = struct { width: u32, height: u32, png_b64: []u8, cache_hit: bool };

pub fn clampDims(max_w: u32, max_h: u32) struct { w: u32, h: u32 } {
    return .{
        .w = std.math.clamp(if (max_w == 0) 400 else max_w, 32, 1024),
        .h = std.math.clamp(if (max_h == 0) 250 else max_h, 32, 1024),
    };
}

pub fn cacheKeyHex(
    media_path: []const u8,
    size: u64,
    mtime_sec: i64,
    mtime_nsec: u32,
    mw: u32,
    mh: u32,
    at_ms: u64,
) ![64]u8 {
    var key_buf: [4352]u8 = undefined;
    const key_raw = try std.fmt.bufPrint(&key_buf, "{s}|{d}|{d}.{d}|{d}x{d}|{d}|v2", .{
        media_path,
        size,
        mtime_sec,
        mtime_nsec,
        mw,
        mh,
        at_ms,
    });
    return pg.sha256Hex(key_raw);
}

pub fn cachePathForMedia(
    buf: *[4096]u8,
    cache_dir: []const u8,
    media_path: []const u8,
    max_w: u32,
    max_h: u32,
    at_ms: u64,
) ![:0]const u8 {
    const dims = clampDims(max_w, max_h);
    var src_buf: [4096]u8 = undefined;
    const src_z = try pg.toZ(&src_buf, media_path);
    var st: linux.Statx = undefined;
    var sz: u64 = 0;
    var mt_sec: i64 = 0;
    var mt_nsec: u32 = 0;
    if (linux.errno(linux.statx(linux.AT.FDCWD, src_z.ptr, linux.AT.SYMLINK_NOFOLLOW, .{ .SIZE = true, .MTIME = true }, &st)) == .SUCCESS) {
        sz = st.size;
        mt_sec = st.mtime.sec;
        mt_nsec = st.mtime.nsec;
    }
    const hash = try cacheKeyHex(media_path, sz, mt_sec, mt_nsec, dims.w, dims.h, at_ms);
    return pg.fmtZ(buf, "{s}/{s}.png", .{ std.mem.trimEnd(u8, cache_dir, "/"), hash });
}

/// Fast synchronous path: returns cached PNG or small already-sized source PNG without spawning ffmpeg.
pub fn tryFastThumb(
    gpa: std.mem.Allocator,
    cache_path: []const u8,
    media_path: []const u8,
    max_w: u32,
    max_h: u32,
    at_ms: u64,
) ?ThumbResult {
    if (readPngCached(gpa, cache_path)) |hit| return hit;
    if (at_ms == 0 and std.ascii.endsWithIgnoreCase(media_path, ".png")) {
        const dims = clampDims(max_w, max_h);
        var src_buf: [4096]u8 = undefined;
        if (pg.toZ(&src_buf, media_path)) |src_z| {
            var st: linux.Statx = undefined;
            if (linux.errno(linux.statx(linux.AT.FDCWD, src_z.ptr, linux.AT.SYMLINK_NOFOLLOW, .{ .SIZE = true }, &st)) == .SUCCESS and st.size > 24 and st.size <= 512 * 1024) {
                if (mp4.probeImageFast(media_path)) |im| {
                    if (im.w > 0 and im.h > 0 and im.w <= dims.w and im.h <= dims.h) {
                        if (readPngCached(gpa, media_path)) |res| {
                            return .{ .width = res.width, .height = res.height, .png_b64 = res.png_b64, .cache_hit = true };
                        }
                    }
                }
            }
        } else |_| {}
    }
    return null;
}

pub fn getThumbnail(
    gpa: std.mem.Allocator,
    cache_dir: []const u8,
    media_path: []const u8,
    max_w: u32,
    max_h: u32,
    at_ms: u64,
) !ThumbResult {
    const dims = clampDims(max_w, max_h);
    var cache_buf: [4096]u8 = undefined;
    const cache_z = try cachePathForMedia(&cache_buf, cache_dir, media_path, dims.w, dims.h, at_ms);

    if (tryFastThumb(gpa, cache_z, media_path, dims.w, dims.h, at_ms)) |hit| return hit;

    try pg.mkdirAll(cache_dir);
    var tmp_buf: [4096]u8 = undefined;
    const tmp_z = try pg.fmtZ(&tmp_buf, "{s}.tmp.{d}", .{ cache_z, linux.getpid() });
    const pid = try spawnFfmpegThumbAsync(media_path, tmp_z, dims.w, dims.h, at_ms);
    var status: i32 = 0;
    const start_ns = core.loop.monoNs();
    while (true) {
        const wrc = linux.waitpid(pid, &status, linux.W.NOHANG);
        if (linux.errno(wrc) == .SUCCESS and wrc > 0) break;
        if (core.loop.monoNs() -| start_ns >= 10 * std.time.ns_per_s) {
            _ = linux.kill(-pid, linux.SIG.KILL);
            _ = linux.waitpid(pid, &status, 0);
            _ = linux.unlink(tmp_z.ptr);
            return error.ThumbDecode;
        }
        const ts: linux.timespec = .{ .sec = 0, .nsec = 10_000_000 };
        _ = linux.nanosleep(&ts, null);
    }
    const ustat: u32 = @bitCast(status);
    if (!linux.W.IFEXITED(ustat) or linux.W.EXITSTATUS(ustat) != 0) {
        _ = linux.unlink(tmp_z.ptr);
        return error.ThumbDecode;
    }
    _ = linux.rename(tmp_z.ptr, cache_z.ptr);
    if (readPngCached(gpa, cache_z)) |res| return .{ .width = res.width, .height = res.height, .png_b64 = res.png_b64, .cache_hit = false };
    return error.ThumbDecode;
}

pub fn readPngCached(gpa: std.mem.Allocator, path: []const u8) ?ThumbResult {
    const png_bytes = pg.readFileAlloc(gpa, path, 2 * 1024 * 1024) catch return null;
    defer gpa.free(png_bytes);
    if (png_bytes.len <= 24 or !std.mem.eql(u8, png_bytes[0..8], "\x89PNG\r\n\x1a\n")) return null;
    const w = std.mem.readInt(u32, png_bytes[16..20], .big);
    const h = std.mem.readInt(u32, png_bytes[20..24], .big);
    const b64 = encodeBase64(gpa, png_bytes) catch return null;
    return .{ .width = w, .height = h, .png_b64 = b64, .cache_hit = true };
}

pub fn spawnFfmpegThumbAsync(src_in: []const u8, dst_z: [:0]const u8, mw: u32, mh: u32, at_ms: u64) !i32 {
    // Web/three packages are directories: thumbnail their preview art
    // (preview.gif/png/jpg/webp in the package root) instead of the dir.
    var prev_buf: [4096]u8 = undefined;
    const src: []const u8 = blk: {
        for ([_][]const u8{ "preview.gif", "preview.png", "preview.jpg", "preview.webp" }) |name| {
            if (pg.fmtZ(&prev_buf, "{s}/{s}", .{ src_in, name })) |cand| {
                if (linux.errno(linux.access(cand.ptr, 0)) == .SUCCESS) break :blk prev_buf[0..cand.len];
            } else |_| {}
        }
        break :blk src_in;
    };
    var sc_buf: [128]u8 = undefined;
    const sc_z = try pg.fmtZ(&sc_buf, "scale=w={d}:h={d}:force_original_aspect_ratio=decrease", .{ mw, mh });
    var ss_buf: [64]u8 = undefined;
    const ss_z = try pg.fmtZ(&ss_buf, "{d}.{d:0>3}", .{ at_ms / 1000, at_ms % 1000 });
    var src_buf: [4096]u8 = undefined;
    const src_z = try pg.toZ(&src_buf, src);

    try pg.ensureParentDir(dst_z);

    const pid_rc = linux.fork();
    if (linux.errno(pid_rc) != .SUCCESS) return error.ThumbFork;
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
        const argv = [_:null]?[*:0]const u8{
            "ffmpeg",   "-hide_banner", "-nostdin", "-loglevel", "error", "-y",
            "-threads", "1",            "-ss",      ss_z.ptr,    "-i",    src_z.ptr,
            "-an",      "-sn",          "-dn",      "-frames:v", "1",     "-vf",
            sc_z.ptr,   "-f",           "image2",   "-vcodec",   "png",   dst_z.ptr,
            null,
        };
        core.proc.execSearch("ffmpeg", &argv);
    }
    return pid;
}

fn encodeBase64(gpa: std.mem.Allocator, raw: []const u8) ![]u8 {
    const enc = std.base64.standard.Encoder;
    const out = try gpa.alloc(u8, enc.calcSize(raw.len));
    _ = enc.encode(out, raw);
    return out;
}

test "cacheKeyHex changes when size, mtime, dimensions, or timestamp change" {
    const base = try cacheKeyHex("/wall/a.mp4", 1024, 1700000000, 123, 400, 250, 0);
    const diff_size = try cacheKeyHex("/wall/a.mp4", 2048, 1700000000, 123, 400, 250, 0);
    const diff_sec = try cacheKeyHex("/wall/a.mp4", 1024, 1700000001, 123, 400, 250, 0);
    const diff_nsec = try cacheKeyHex("/wall/a.mp4", 1024, 1700000000, 456, 400, 250, 0);
    const diff_dim = try cacheKeyHex("/wall/a.mp4", 1024, 1700000000, 123, 512, 250, 0);
    const diff_ms = try cacheKeyHex("/wall/a.mp4", 1024, 1700000000, 123, 400, 250, 1000);
    try std.testing.expect(!std.mem.eql(u8, &base, &diff_size));
    try std.testing.expect(!std.mem.eql(u8, &base, &diff_sec));
    try std.testing.expect(!std.mem.eql(u8, &base, &diff_nsec));
    try std.testing.expect(!std.mem.eql(u8, &base, &diff_dim));
    try std.testing.expect(!std.mem.eql(u8, &base, &diff_ms));
}
