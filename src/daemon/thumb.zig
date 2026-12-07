// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
//! Disk-cached PNG thumbnailer: reads cached PNGs directly in-process (0.1ms),
//! and isolates rare cache misses into a short-lived ffmpeg child process so FFmpeg never bloats daemon RAM.
const std = @import("std");
const linux = std.os.linux;
const core = @import("core");
const pg = core.pathguard;

pub const ThumbResult = struct { width: u32, height: u32, png_b64: []u8, cache_hit: bool };

pub fn getThumbnail(
    gpa: std.mem.Allocator,
    cache_dir: []const u8,
    media_path: []const u8,
    max_w: u32,
    max_h: u32,
    at_ms: u64,
) !ThumbResult {
    const mw = std.math.clamp(if (max_w == 0) 400 else max_w, 32, 1024);
    const mh = std.math.clamp(if (max_h == 0) 250 else max_h, 32, 1024);
    var key_buf: [4200]u8 = undefined;
    const key_raw = try std.fmt.bufPrint(&key_buf, "{s}|{d}x{d}|{d}", .{ media_path, mw, mh, at_ms });
    const hash = pg.sha256Hex(key_raw);
    var cache_buf: [4096]u8 = undefined;
    const cache_z = try pg.fmtZ(&cache_buf, "{s}/{s}.png", .{ cache_dir, hash });

    if (readPngCached(gpa, cache_z)) |hit| return hit;

    var tmp_buf: [4096]u8 = undefined;
    const tmp_z = try pg.fmtZ(&tmp_buf, "{s}.tmp.{d}", .{ cache_z, linux.getpid() });
    try spawnFfmpegThumb(media_path, tmp_z, mw, mh, at_ms);
    _ = linux.rename(tmp_z.ptr, cache_z.ptr);
    if (readPngCached(gpa, cache_z)) |res| return .{ .width = res.width, .height = res.height, .png_b64 = res.png_b64, .cache_hit = false };
    return error.ThumbDecode;
}

fn readPngCached(gpa: std.mem.Allocator, path: []const u8) ?ThumbResult {
    const png_bytes = pg.readFileAlloc(gpa, path, 2 * 1024 * 1024) catch return null;
    defer gpa.free(png_bytes);
    if (png_bytes.len <= 24 or !std.mem.eql(u8, png_bytes[0..8], "\x89PNG\r\n\x1a\n")) return null;
    const w = std.mem.readInt(u32, png_bytes[16..20], .big);
    const h = std.mem.readInt(u32, png_bytes[20..24], .big);
    const b64 = encodeBase64(gpa, png_bytes) catch return null;
    return .{ .width = w, .height = h, .png_b64 = b64, .cache_hit = true };
}

fn spawnFfmpegThumb(src: []const u8, dst_z: [:0]const u8, mw: u32, mh: u32, at_ms: u64) !void {
    var sc_buf: [128]u8 = undefined;
    const sc_z = try pg.fmtZ(&sc_buf, "scale=w={d}:h={d}:force_original_aspect_ratio=decrease", .{ mw, mh });
    var ss_buf: [64]u8 = undefined;
    const ss_z = try pg.fmtZ(&ss_buf, "{d}.{d:0>3}", .{ at_ms / 1000, at_ms % 1000 });
    var src_buf: [4096]u8 = undefined;
    const src_z = try pg.toZ(&src_buf, src);

    if (std.fs.path.dirname(dst_z)) |dir| {
        var dir_buf: [4096]u8 = undefined;
        if (pg.toZ(&dir_buf, dir)) |dz| _ = linux.mkdir(dz.ptr, 0o755) else |_| {}
    }

    const pid_rc = linux.fork();
    if (linux.errno(pid_rc) != .SUCCESS) return error.ThumbFork;
    const pid: i32 = @intCast(pid_rc);
    if (pid == 0) {
        const devnull = linux.open("/dev/null", .{ .ACCMODE = .RDWR }, 0);
        if (linux.errno(devnull) == .SUCCESS) {
            _ = linux.dup2(@intCast(devnull), 1);
            _ = linux.dup2(@intCast(devnull), 2);
            _ = linux.close(@intCast(devnull));
        }
        const argv = [_:null]?[*:0]const u8{
            "ffmpeg",  "-hide_banner", "-loglevel", "error",   "-y",
            "-ss",     ss_z.ptr,       "-i",        src_z.ptr, "-frames:v",
            "1",       "-vf",          sc_z.ptr,    "-f",      "image2",
            "-vcodec", "png",          dst_z.ptr,   null,
        };
        const envp = std.c.environ;
        _ = execvp("ffmpeg", @ptrCast(&argv));
        _ = envp;
        linux.exit_group(127);
    }
    var status: i32 = 0;
    _ = linux.waitpid(pid, &status, 0);
    if ((status & 0x7f) != 0 or ((status >> 8) & 0xff) != 0) return error.ThumbDecode;
}

extern "c" fn execvp(file: [*:0]const u8, argv: [*]const ?[*:0]const u8) c_int;

fn encodeBase64(gpa: std.mem.Allocator, raw: []const u8) ![]u8 {
    const enc = std.base64.standard.Encoder;
    const out = try gpa.alloc(u8, enc.calcSize(raw.len));
    _ = enc.encode(out, raw);
    return out;
}
