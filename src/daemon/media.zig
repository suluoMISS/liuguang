// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
//! Media probing & decoding: Pure-Zig Vulkan Video H.264 fast path (zero FFmpeg/LLVM!)
//! with lazy dlopen FFmpeg fallback for HEVC/AV1/VP9/MKV/WebM and static images.
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const core = @import("core");
const vaapi = @import("vaapi.zig");
const mp4 = @import("mp4.zig");
const vk_video = @import("vk_video.zig");
const cfg = core.config;
const pg = core.pathguard;
const daemon_options = @import("daemon_options");
pub const web_enabled = daemon_options.web_wallpaper;

pub fn webSupported() bool {
    return web_enabled;
}
pub const FfmpegDyn = struct {
    lib_fmt: std.DynLib,
    lib_cod: std.DynLib,
    lib_utl: std.DynLib,
    lib_sws: std.DynLib,
    open_input: *const fn (*?*c.AVFormatContext, [*:0]const u8, ?*const c.AVInputFormat, ?*?*c.AVDictionary) callconv(.c) c_int,
    close_input: *const fn (*?*c.AVFormatContext) callconv(.c) void,
    find_stream_info: *const fn (*c.AVFormatContext, ?*?*c.AVDictionary) callconv(.c) c_int,
    find_best_stream: *const fn (*c.AVFormatContext, c.enum_AVMediaType, c_int, c_int, ?*?*const c.AVCodec, c_int) callconv(.c) c_int,
    read_frame: *const fn (*c.AVFormatContext, *c.AVPacket) callconv(.c) c_int,
    seek_frame: *const fn (*c.AVFormatContext, c_int, i64, c_int) callconv(.c) c_int,
    codec_get_name: *const fn (c.enum_AVCodecID) callconv(.c) ?[*:0]const u8,
    find_decoder_by_name: *const fn ([*:0]const u8) callconv(.c) ?*const c.AVCodec,
    alloc_context3: *const fn (?*const c.AVCodec) callconv(.c) ?*c.AVCodecContext,
    free_context: *const fn (*?*c.AVCodecContext) callconv(.c) void,
    params_to_ctx: *const fn (*c.AVCodecContext, *const c.AVCodecParameters) callconv(.c) c_int,
    codec_open2: *const fn (*c.AVCodecContext, ?*const c.AVCodec, ?*?*c.AVDictionary) callconv(.c) c_int,
    send_packet: *const fn (*c.AVCodecContext, ?*const c.AVPacket) callconv(.c) c_int,
    receive_frame: *const fn (*c.AVCodecContext, *c.AVFrame) callconv(.c) c_int,
    flush_buffers: *const fn (*c.AVCodecContext) callconv(.c) void,
    packet_alloc: *const fn () callconv(.c) ?*c.AVPacket,
    packet_free: *const fn (*?*c.AVPacket) callconv(.c) void,
    packet_unref: *const fn (*c.AVPacket) callconv(.c) void,
    frame_alloc: *const fn () callconv(.c) ?*c.AVFrame,
    frame_free: *const fn (*?*c.AVFrame) callconv(.c) void,
    frame_ref: *const fn (*c.AVFrame, *const c.AVFrame) callconv(.c) c_int,
    frame_unref: *const fn (*c.AVFrame) callconv(.c) void,
    buffer_ref: *const fn (*c.AVBufferRef) callconv(.c) ?*c.AVBufferRef,
    buffer_unref: *const fn (*?*c.AVBufferRef) callconv(.c) void,
    hwdevice_ctx_alloc: *const fn (c.enum_AVHWDeviceType) callconv(.c) ?*c.AVBufferRef,
    hwdevice_ctx_init: *const fn (*c.AVBufferRef) callconv(.c) c_int,
    hwdevice_ctx_create: *const fn (*?*c.AVBufferRef, c.enum_AVHWDeviceType, ?[*:0]const u8, ?*c.AVDictionary, c_int) callconv(.c) c_int,
    hwframe_transfer_data: *const fn (*c.AVFrame, *const c.AVFrame, c_int) callconv(.c) c_int,
    get_pix_fmt_name: *const fn (c.enum_AVPixelFormat) callconv(.c) ?[*:0]const u8,
    color_transfer_name: *const fn (c.enum_AVColorTransferCharacteristic) callconv(.c) ?[*:0]const u8,
    color_primaries_name: *const fn (c.enum_AVColorPrimaries) callconv(.c) ?[*:0]const u8,
    sws_getContext: *const fn (c_int, c_int, c.enum_AVPixelFormat, c_int, c_int, c.enum_AVPixelFormat, c_int, ?*c.SwsFilter, ?*c.SwsFilter, ?[*]const f64) callconv(.c) ?*c.SwsContext,
    sws_getCachedContext: *const fn (?*c.SwsContext, c_int, c_int, c.enum_AVPixelFormat, c_int, c_int, c.enum_AVPixelFormat, c_int, ?*c.SwsFilter, ?*c.SwsFilter, ?[*]const f64) callconv(.c) ?*c.SwsContext,
    sws_freeContext: *const fn (?*c.SwsContext) callconv(.c) void,
    sws_scale: *const fn (*c.SwsContext, [*c]const [*c]const u8, [*c]const c_int, c_int, c_int, [*c]const [*c]u8, [*c]const c_int) callconv(.c) c_int,
};
var g_ff: ?FfmpegDyn = null;
// 0 = uninit, 1 = loading, 2 = ready, 3 = failed (thread-safe for async background library scan)
var g_ff_state = std.atomic.Value(u8).init(0);
fn openAny(names: []const []const u8) ?std.DynLib {
    for (names) |n| if (std.DynLib.open(n)) |l| return l else |_| {};
    return null;
}
pub fn ffmpegLoaded() ?*FfmpegDyn {
    return if (g_ff_state.load(.acquire) == 2) &g_ff.? else null;
}
pub fn ensureFfmpeg() ?*FfmpegDyn {
    const st = g_ff_state.load(.acquire);
    if (st == 2) return &g_ff.?;
    if (st == 3) return null;
    if (g_ff_state.cmpxchgStrong(0, 1, .acq_rel, .acquire) != null) {
        while (g_ff_state.load(.acquire) == 1) std.atomic.spinLoopHint();
        return if (g_ff_state.load(.acquire) == 2) &g_ff.? else null;
    }
    const fmt_compile = std.fmt.comptimePrint("libavformat.so.{d}", .{c.LIBAVFORMAT_VERSION_MAJOR});
    const cod_compile = std.fmt.comptimePrint("libavcodec.so.{d}", .{c.LIBAVCODEC_VERSION_MAJOR});
    const utl_compile = std.fmt.comptimePrint("libavutil.so.{d}", .{c.LIBAVUTIL_VERSION_MAJOR});
    const sws_compile = std.fmt.comptimePrint("libswscale.so.{d}", .{c.LIBSWSCALE_VERSION_MAJOR});
    var lf = openAny(&.{ fmt_compile, "libavformat.so.63", "libavformat.so.62", "libavformat.so.61", "libavformat.so.60", "libavformat.so.59", "libavformat.so" }) orelse {
        g_ff_state.store(3, .release);
        return null;
    };
    var lc = openAny(&.{ cod_compile, "libavcodec.so.63", "libavcodec.so.62", "libavcodec.so.61", "libavcodec.so.60", "libavcodec.so.59", "libavcodec.so" }) orelse {
        lf.close();
        g_ff_state.store(3, .release);
        return null;
    };
    var lu = openAny(&.{ utl_compile, "libavutil.so.61", "libavutil.so.60", "libavutil.so.59", "libavutil.so.58", "libavutil.so.57", "libavutil.so" }) orelse {
        lc.close();
        lf.close();
        g_ff_state.store(3, .release);
        return null;
    };
    var ls = openAny(&.{ sws_compile, "libswscale.so.10", "libswscale.so.9", "libswscale.so.8", "libswscale.so.7", "libswscale.so.6", "libswscale.so" }) orelse {
        lu.close();
        lc.close();
        lf.close();
        g_ff_state.store(3, .release);
        return null;
    };
    const loaded: FfmpegDyn = .{
        .lib_fmt = lf,
        .lib_cod = lc,
        .lib_utl = lu,
        .lib_sws = ls,
        .open_input = lf.lookup(@TypeOf(@as(FfmpegDyn, undefined).open_input), "avformat_open_input") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .close_input = lf.lookup(@TypeOf(@as(FfmpegDyn, undefined).close_input), "avformat_close_input") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .find_stream_info = lf.lookup(@TypeOf(@as(FfmpegDyn, undefined).find_stream_info), "avformat_find_stream_info") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .find_best_stream = lf.lookup(@TypeOf(@as(FfmpegDyn, undefined).find_best_stream), "av_find_best_stream") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .read_frame = lf.lookup(@TypeOf(@as(FfmpegDyn, undefined).read_frame), "av_read_frame") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .seek_frame = lf.lookup(@TypeOf(@as(FfmpegDyn, undefined).seek_frame), "av_seek_frame") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .codec_get_name = lc.lookup(@TypeOf(@as(FfmpegDyn, undefined).codec_get_name), "avcodec_get_name") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .find_decoder_by_name = lc.lookup(@TypeOf(@as(FfmpegDyn, undefined).find_decoder_by_name), "avcodec_find_decoder_by_name") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .alloc_context3 = lc.lookup(@TypeOf(@as(FfmpegDyn, undefined).alloc_context3), "avcodec_alloc_context3") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .free_context = lc.lookup(@TypeOf(@as(FfmpegDyn, undefined).free_context), "avcodec_free_context") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .params_to_ctx = lc.lookup(@TypeOf(@as(FfmpegDyn, undefined).params_to_ctx), "avcodec_parameters_to_context") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .codec_open2 = lc.lookup(@TypeOf(@as(FfmpegDyn, undefined).codec_open2), "avcodec_open2") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .send_packet = lc.lookup(@TypeOf(@as(FfmpegDyn, undefined).send_packet), "avcodec_send_packet") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .receive_frame = lc.lookup(@TypeOf(@as(FfmpegDyn, undefined).receive_frame), "avcodec_receive_frame") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .flush_buffers = lc.lookup(@TypeOf(@as(FfmpegDyn, undefined).flush_buffers), "avcodec_flush_buffers") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .packet_alloc = lc.lookup(@TypeOf(@as(FfmpegDyn, undefined).packet_alloc), "av_packet_alloc") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .packet_free = lc.lookup(@TypeOf(@as(FfmpegDyn, undefined).packet_free), "av_packet_free") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .packet_unref = lc.lookup(@TypeOf(@as(FfmpegDyn, undefined).packet_unref), "av_packet_unref") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .frame_alloc = lu.lookup(@TypeOf(@as(FfmpegDyn, undefined).frame_alloc), "av_frame_alloc") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .frame_free = lu.lookup(@TypeOf(@as(FfmpegDyn, undefined).frame_free), "av_frame_free") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .frame_ref = lu.lookup(@TypeOf(@as(FfmpegDyn, undefined).frame_ref), "av_frame_ref") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .frame_unref = lu.lookup(@TypeOf(@as(FfmpegDyn, undefined).frame_unref), "av_frame_unref") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .buffer_ref = lu.lookup(@TypeOf(@as(FfmpegDyn, undefined).buffer_ref), "av_buffer_ref") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .buffer_unref = lu.lookup(@TypeOf(@as(FfmpegDyn, undefined).buffer_unref), "av_buffer_unref") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .hwdevice_ctx_alloc = lu.lookup(@TypeOf(@as(FfmpegDyn, undefined).hwdevice_ctx_alloc), "av_hwdevice_ctx_alloc") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .hwdevice_ctx_init = lu.lookup(@TypeOf(@as(FfmpegDyn, undefined).hwdevice_ctx_init), "av_hwdevice_ctx_init") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .hwdevice_ctx_create = lu.lookup(@TypeOf(@as(FfmpegDyn, undefined).hwdevice_ctx_create), "av_hwdevice_ctx_create") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .hwframe_transfer_data = lu.lookup(@TypeOf(@as(FfmpegDyn, undefined).hwframe_transfer_data), "av_hwframe_transfer_data") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .get_pix_fmt_name = lu.lookup(@TypeOf(@as(FfmpegDyn, undefined).get_pix_fmt_name), "av_get_pix_fmt_name") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .color_transfer_name = lu.lookup(@TypeOf(@as(FfmpegDyn, undefined).color_transfer_name), "av_color_transfer_name") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .color_primaries_name = lu.lookup(@TypeOf(@as(FfmpegDyn, undefined).color_primaries_name), "av_color_primaries_name") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .sws_getContext = ls.lookup(@TypeOf(@as(FfmpegDyn, undefined).sws_getContext), "sws_getContext") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .sws_getCachedContext = ls.lookup(@TypeOf(@as(FfmpegDyn, undefined).sws_getCachedContext), "sws_getCachedContext") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .sws_freeContext = ls.lookup(@TypeOf(@as(FfmpegDyn, undefined).sws_freeContext), "sws_freeContext") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
        .sws_scale = ls.lookup(@TypeOf(@as(FfmpegDyn, undefined).sws_scale), "sws_scale") orelse {
            g_ff_state.store(3, .release);
            return null;
        },
    };
    g_ff = loaded;
    g_ff_state.store(2, .release);
    return &g_ff.?;
}
pub fn freeAvFrame(frame: *c.AVFrame) void {
    if (ffmpegLoaded()) |ff| {
        var fp: ?*c.AVFrame = frame;
        ff.frame_free(&fp);
    }
}
pub const ProbeInfo = struct {
    width: u32 = 0,
    height: u32 = 0,
    fps_millihz: u32 = 0,
    duration_ms: u64 = 0,
    codec: [32]u8 = @splat(0),
    codec_len: usize = 0,
    pix_fmt: [32]u8 = @splat(0),
    pix_fmt_len: usize = 0,
    color_transfer: [24]u8 = @splat(0),
    color_transfer_len: usize = 0,
    color_primaries: [24]u8 = @splat(0),
    color_primaries_len: usize = 0,
    codec_id: c.enum_AVCodecID = c.AV_CODEC_ID_NONE,
    raw_pix_fmt: c_int = c.AV_PIX_FMT_NONE,
    is_hdr: bool = false,
    pub fn codecSlice(self: *const ProbeInfo) []const u8 {
        return self.codec[0..self.codec_len];
    }
    pub fn pixFmtSlice(self: *const ProbeInfo) []const u8 {
        return self.pix_fmt[0..self.pix_fmt_len];
    }
    pub fn transferSlice(self: *const ProbeInfo) []const u8 {
        return self.color_transfer[0..self.color_transfer_len];
    }
    pub fn primariesSlice(self: *const ProbeInfo) []const u8 {
        return self.color_primaries[0..self.color_primaries_len];
    }
};
fn copySlice(dst: []u8, src: []const u8) usize {
    return @import("core").pathguard.copyToBuf(dst, src);
}
fn copyName(dst: []u8, src_opt: ?[*:0]const u8) usize {
    return if (src_opt) |p| copySlice(dst, std.mem.span(p)) else 0;
}
/// Zero-FFmpeg fast probe for MP4/MOV/PNG/JPEG/WebP/BMP/GIF; falls back to lazy dlopen FFmpeg only for MKV/WebM/etc.
pub fn probeFile(gpa: std.mem.Allocator, path: []const u8) !ProbeInfo {
    var info: ProbeInfo = .{};
    if (mp4.probeImageFast(path)) |im| {
        info.width = im.w;
        info.height = im.h;
        info.codec_len = copySlice(&info.codec, im.codec);
        info.pix_fmt_len = copySlice(&info.pix_fmt, "rgba");
        return info;
    }
    if (mp4.openMp4(gpa, path, false)) |trk_const| {
        var trk = trk_const;
        defer trk.deinit(gpa);
        if (trk.width > 0 and trk.height > 0) {
            info.width = trk.width;
            info.height = trk.height;
            info.fps_millihz = trk.fpsMillihz();
            info.duration_ms = trk.durationMs();
            const is_avc = std.mem.eql(u8, &trk.codec, "avc1") or std.mem.eql(u8, &trk.codec, "avc3");
            const is_hevc = std.mem.eql(u8, &trk.codec, "hvc1") or std.mem.eql(u8, &trk.codec, "hev1");
            const is_av1 = std.mem.eql(u8, &trk.codec, "av01");
            const is_vp9 = std.mem.eql(u8, &trk.codec, "vp09");
            info.codec_len = copySlice(&info.codec, if (is_avc) "h264" else if (is_hevc) "hevc" else if (is_av1) "av1" else if (is_vp9) "vp9" else &trk.codec);
            info.codec_id = if (is_avc) c.AV_CODEC_ID_H264 else if (is_hevc) c.AV_CODEC_ID_HEVC else if (is_av1) c.AV_CODEC_ID_AV1 else if (is_vp9) c.AV_CODEC_ID_VP9 else c.AV_CODEC_ID_NONE;
            info.is_hdr = trk.color.transfer == 16 or trk.color.transfer == 18;
            const pf_name: []const u8 = if (trk.bit_depth >= 12)
                (if (trk.chroma_idc == 3) "yuv444p12le" else if (trk.chroma_idc == 2) "yuv422p12le" else "yuv420p12le")
            else if (trk.bit_depth >= 10 or info.is_hdr)
                (if (trk.chroma_idc == 3) "yuv444p10le" else if (trk.chroma_idc == 2) "yuv422p10le" else "yuv420p10le")
            else if (trk.chroma_idc == 3)
                "yuv444p"
            else if (trk.chroma_idc == 2)
                "yuv422p"
            else
                "yuv420p";
            info.pix_fmt_len = copySlice(&info.pix_fmt, pf_name);
            info.color_transfer_len = copySlice(&info.color_transfer, if (trk.color.transfer == 16) "smpte2084" else if (trk.color.transfer == 18) "arib-std-b67" else "bt709");
            info.color_primaries_len = copySlice(&info.color_primaries, if (trk.color.primaries == 9) "bt2020" else "bt709");
            return info;
        }
    } else |_| {}
    const ff = ensureFfmpeg() orelse return error.ProbeOpenFailed;
    var zbuf: [4096]u8 = undefined;
    const z = try @import("core").pathguard.toZ(&zbuf, path);
    var fmt_ctx: ?*c.AVFormatContext = null;
    if (ff.open_input(&fmt_ctx, z.ptr, null, null) < 0 or fmt_ctx == null) return error.ProbeOpenFailed;
    defer ff.close_input(&fmt_ctx);
    fmt_ctx.?.*.probesize = 32768;
    fmt_ctx.?.*.max_analyze_duration = 0;
    _ = ff.find_stream_info(fmt_ctx.?, null);
    const sidx = ff.find_best_stream(fmt_ctx.?, c.AVMEDIA_TYPE_VIDEO, -1, -1, null, 0);
    if (sidx < 0) return info;
    const st = fmt_ctx.?.*.streams[@intCast(sidx)];
    const par = st.*.codecpar;
    info.width = if (par.*.width > 0) @intCast(par.*.width) else 0;
    info.height = if (par.*.height > 0) @intCast(par.*.height) else 0;
    info.codec_id = par.*.codec_id;
    info.raw_pix_fmt = par.*.format;
    if (st.*.avg_frame_rate.den > 0 and st.*.avg_frame_rate.num > 0) {
        const mhz = @divTrunc(@as(i64, st.*.avg_frame_rate.num) * 1000, st.*.avg_frame_rate.den);
        if (mhz > 0 and mhz <= 240_000) info.fps_millihz = @intCast(mhz);
    }
    if (fmt_ctx.?.*.duration > 0) info.duration_ms = @intCast(@divTrunc(fmt_ctx.?.*.duration, 1000));
    info.codec_len = copyName(&info.codec, ff.codec_get_name(par.*.codec_id));
    info.pix_fmt_len = copyName(&info.pix_fmt, ff.get_pix_fmt_name(par.*.format));
    info.color_transfer_len = copyName(&info.color_transfer, ff.color_transfer_name(par.*.color_trc));
    info.color_primaries_len = copyName(&info.color_primaries, ff.color_primaries_name(par.*.color_primaries));
    info.is_hdr = par.*.color_trc == c.AVCOL_TRC_SMPTE2084 or par.*.color_trc == c.AVCOL_TRC_ARIB_STD_B67;
    return info;
}
pub const ShmImage = struct {
    fd: i32,
    width: u32,
    height: u32,
    stride: u32,
    size: usize,
    pub fn deinit(self: *ShmImage) void {
        if (self.fd >= 0) {
            _ = linux.close(self.fd);
            self.fd = -1;
        }
    }
};
pub fn createMemfd(size: usize) !struct { fd: i32, mem: []align(4096) u8 } {
    const rc = linux.memfd_create("liuguang-shm", linux.MFD.CLOEXEC);
    if (linux.errno(rc) != .SUCCESS) return error.MemfdCreate;
    const fd: i32 = @intCast(rc);
    errdefer _ = linux.close(fd);
    if (linux.errno(linux.ftruncate(fd, @intCast(size))) != .SUCCESS) return error.Truncate;
    const m = linux.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
    if (linux.errno(m) != .SUCCESS) return error.Mmap;
    const ptr: [*]align(4096) u8 = @ptrFromInt(m);
    return .{ .fd = fd, .mem = ptr[0..size] };
}
fn paperHash(x: u32, y: u32) f32 {
    var hh: u32 = x *% 374761393 +% y *% 668265263;
    hh = (hh ^ (hh >> 13)) *% 1274126177;
    return @as(f32, @floatFromInt((hh ^ (hh >> 16)) & 1023)) / 1023.0;
}

fn paperVnoise(px: f32, py: f32) f32 {
    const ix: u32 = @intFromFloat(@floor(px));
    const iy: u32 = @intFromFloat(@floor(py));
    const fx = px - @as(f32, @floatFromInt(ix));
    const fy = py - @as(f32, @floatFromInt(iy));
    const ux = fx * fx * (3.0 - 2.0 * fx);
    const uy = fy * fy * (3.0 - 2.0 * fy);
    const v00 = paperHash(ix, iy);
    const v10 = paperHash(ix + 1, iy);
    const v01 = paperHash(ix, iy + 1);
    const v11 = paperHash(ix + 1, iy + 1);
    return std.math.lerp(std.math.lerp(v00, v10, ux), std.math.lerp(v01, v11, ux), uy);
}

fn bgrAt(buf: []const u8, x: i64, y: i64, stride: u32, w: u32, h: u32) [3]f32 {
    const cx: u32 = @intCast(std.math.clamp(x, 0, @as(i64, w) - 1));
    const cy: u32 = @intCast(std.math.clamp(y, 0, @as(i64, h) - 1));
    const o = @as(usize, cy) * stride + @as(usize, cx) * 4;
    return .{
        @as(f32, @floatFromInt(buf[o + 2])) / 255.0,
        @as(f32, @floatFromInt(buf[o + 1])) / 255.0,
        @as(f32, @floatFromInt(buf[o + 0])) / 255.0,
    };
}

/// CPU mirror of the VK paper shader for static images (BGR0 rows, in place).
/// Mirrors nv12_bgra.comp after conversion, with seed fixed at 0 (static).
fn applyPaperFilterBgr0(mem: []u8, w: u32, h: u32, stride: u32, fp: cfg.PaperParams) void {
    if (fp.intensity <= 0.003 or w == 0 or h == 0) return;
    const total: usize = @as(usize, stride) * h;
    if (total > mem.len) return;
    const rows = std.posix.mmap(null, @as(usize, stride) * 2, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0) catch return;
    defer std.posix.munmap(rows);
    const prev_row = rows[0..stride];
    const cur_row = rows[@as(usize, stride) .. @as(usize, stride) * 2];
    for (prev_row, mem[0..stride]) |*d, s| d.* = s;
    const lum = struct {
        fn f(colv: [3]f32) f32 {
            return colv[0] * 0.299 + colv[1] * 0.587 + colv[2] * 0.114;
        }
    }.f;
    var y: u32 = 0;
    while (y < h) : (y += 1) {
        const cur_slice = mem[@as(usize, y) * stride ..][0..stride];
        for (cur_row, cur_slice) |*d, s| d.* = s;
        const down_row: []const u8 = if (y + 1 < h) mem[@as(usize, y + 1) * stride ..][0..stride] else cur_row;
        var x: u32 = 0;
        while (x < w) : (x += 1) {
            var col = bgrAt(cur_row, x, 0, stride, w, 1);
            const orig = col;
            if (fp.diffusion > 0.003) {
                const l = bgrAt(cur_row, @as(i64, x) - 1, 0, stride, w, 1);
                const r = bgrAt(cur_row, @as(i64, x) + 1, 0, stride, w, 1);
                const u = if (y == 0) bgrAt(cur_row, x, 0, stride, w, 1) else bgrAt(prev_row, x, 0, stride, w, 1);
                const d = bgrAt(down_row, x, 0, stride, w, 1);
                for (0..3) |i| {
                    const bl = col[i] * 0.4 + (l[i] + r[i] + u[i] + d[i]) * 0.15;
                    col[i] = std.math.lerp(col[i], bl, fp.diffusion);
                }
            }
            for (0..3) |i| col[i] = std.math.clamp((col[i] - 0.5) * fp.contrast + 0.5, 0.0, 1.0);
            if (fp.lift > 0.003) {
                const m = fp.lift * (1.0 - lum(col));
                col = .{
                    std.math.lerp(col[0], 0.95, m),
                    std.math.lerp(col[1], 0.91, m),
                    std.math.lerp(col[2], 0.80, m),
                };
            }
            if (fp.desat > 0.003) {
                const l = lum(col);
                for (0..3) |i| col[i] = std.math.lerp(col[i], l, fp.desat);
            }
            col[0] *= fp.tint_r;
            col[1] *= fp.tint_g;
            col[2] *= fp.tint_b;
            if (fp.fiber_amp > 0.003) {
                const f = paperVnoise(@as(f32, @floatFromInt(x)) * 0.10, @as(f32, @floatFromInt(y)) * fp.fiber_aniso * 0.10);
                const s = 1.0 + (f - 0.5) * 2.0 * fp.fiber_amp;
                for (0..3) |i| col[i] *= s;
            }
            if (fp.mottle_amp > 0.003) {
                const mx = @as(f32, @floatFromInt(x)) * 0.004;
                const my = @as(f32, @floatFromInt(y)) * 0.004;
                const m = paperVnoise(mx, my) * 0.6 + paperVnoise(mx * 2.3, my * 2.3) * 0.4;
                const s = 1.0 + (m - 0.5) * 2.0 * fp.mottle_amp;
                for (0..3) |i| col[i] *= s;
            }
            if (fp.grain_amp > 0.003) {
                const g = paperHash(x, y) - 0.5;
                const s = g * fp.grain_amp * (0.35 + 0.65 * (1.0 - lum(col)));
                for (0..3) |i| col[i] += s;
            }
            if (fp.vignette > 0.003) {
                const nx = ((@as(f32, @floatFromInt(x)) + 0.5) / @as(f32, @floatFromInt(w))) * 2.0 - 1.0;
                const ny = ((@as(f32, @floatFromInt(y)) + 0.5) / @as(f32, @floatFromInt(h))) * 2.0 - 1.0;
                const dist = @sqrt(nx * nx + ny * ny);
                const vt = std.math.clamp((dist - 0.55) / 0.70, 0.0, 1.0);
                const s = 1.0 - fp.vignette * (vt * vt * (3.0 - 2.0 * vt)) * 0.55;
                for (0..3) |i| col[i] *= s;
            }
            const o = @as(usize, y) * stride + @as(usize, x) * 4;
            for (0..3) |i| {
                const v = std.math.clamp(std.math.lerp(orig[i], col[i], fp.intensity), 0.0, 1.0);
                mem[o + (2 - i)] = @intFromFloat(@round(v * 255.0));
            }
        }
        for (prev_row, cur_row) |*d, s| d.* = s;
    }
}

pub fn decodeImageToShm(_: std.mem.Allocator, path: []const u8, max_w: u32, max_h: u32, fp: cfg.PaperParams) !ShmImage {
    const ff = ensureFfmpeg() orelse return error.ImageOpen;
    var zbuf: [4096]u8 = undefined;
    const z = try @import("core").pathguard.toZ(&zbuf, path);
    var fmt_ctx: ?*c.AVFormatContext = null;
    if (ff.open_input(&fmt_ctx, z.ptr, null, null) < 0 or fmt_ctx == null) return error.ImageOpen;
    defer ff.close_input(&fmt_ctx);
    _ = ff.find_stream_info(fmt_ctx.?, null);
    var dec: ?*const c.AVCodec = null;
    const sidx = ff.find_best_stream(fmt_ctx.?, c.AVMEDIA_TYPE_VIDEO, -1, -1, &dec, 0);
    if (sidx < 0 or dec == null) return error.ImageNoStream;
    const st = fmt_ctx.?.*.streams[@intCast(sidx)];
    var ctx_opt: ?*c.AVCodecContext = ff.alloc_context3(dec) orelse return error.Oom;
    defer ff.free_context(&ctx_opt);
    const ctx = ctx_opt.?;
    if (ff.params_to_ctx(ctx, st.*.codecpar) < 0) return error.CodecParams;
    if (ff.codec_open2(ctx, dec, null) < 0) return error.CodecOpen;
    var pkt_opt: ?*c.AVPacket = ff.packet_alloc() orelse return error.Oom;
    defer ff.packet_free(&pkt_opt);
    const pkt = pkt_opt.?;
    var frame_opt: ?*c.AVFrame = ff.frame_alloc() orelse return error.Oom;
    defer ff.frame_free(&frame_opt);
    const frame = frame_opt.?;
    var got = false;
    while (ff.read_frame(fmt_ctx.?, pkt) >= 0) {
        defer ff.packet_unref(pkt);
        if (pkt.*.stream_index != sidx) continue;
        if (ff.send_packet(ctx, pkt) < 0) continue;
        if (ff.receive_frame(ctx, frame) == 0) {
            got = true;
            break;
        }
    }
    if (!got) {
        _ = ff.send_packet(ctx, null);
        if (ff.receive_frame(ctx, frame) == 0) got = true;
    }
    if (!got or frame.*.width <= 0 or frame.*.height <= 0) return error.ImageDecode;
    var dst_w: u32 = @intCast(frame.*.width);
    var dst_h: u32 = @intCast(frame.*.height);
    if (max_w > 0 and max_h > 0 and (dst_w > max_w or dst_h > max_h)) {
        const sc = @min(@as(f64, @floatFromInt(max_w)) / @as(f64, @floatFromInt(dst_w)), @as(f64, @floatFromInt(max_h)) / @as(f64, @floatFromInt(dst_h)));
        dst_w = @max(1, @as(u32, @intFromFloat(@round(@as(f64, @floatFromInt(dst_w)) * sc))));
        dst_h = @max(1, @as(u32, @intFromFloat(@round(@as(f64, @floatFromInt(dst_h)) * sc))));
    }
    if (dst_w > 65536 or dst_h > 65536) return error.ImageDecode;
    const stride = dst_w * 4;
    const size: usize = @as(usize, stride) * dst_h;
    const shm = try createMemfd(size);
    defer _ = linux.munmap(shm.mem.ptr, shm.mem.len);
    const sws = ff.sws_getContext(frame.*.width, frame.*.height, frame.*.format, @intCast(dst_w), @intCast(dst_h), c.AV_PIX_FMT_BGR0, c.SWS_BILINEAR, null, null, null) orelse {
        _ = linux.close(shm.fd);
        return error.SwsInit;
    };
    defer ff.sws_freeContext(sws);
    var dst_data = [4]?[*]u8{ shm.mem.ptr, null, null, null };
    var dst_lines = [4]c_int{ @intCast(stride), 0, 0, 0 };
    _ = ff.sws_scale(sws, @ptrCast(&frame.*.data), &frame.*.linesize, 0, frame.*.height, @ptrCast(&dst_data), &dst_lines);
    applyPaperFilterBgr0(shm.mem, dst_w, dst_h, stride, fp);
    return .{ .fd = shm.fd, .width = dst_w, .height = dst_h, .stride = stride, .size = size };
}
fn selectHwFmt(comptime want: c.enum_AVPixelFormat) fn (?*c.AVCodecContext, [*c]const c.enum_AVPixelFormat) callconv(.c) c.enum_AVPixelFormat {
    return struct {
        fn f(_: ?*c.AVCodecContext, pix_fmts: [*c]const c.enum_AVPixelFormat) callconv(.c) c.enum_AVPixelFormat {
            var i: usize = 0;
            while (pix_fmts[i] != c.AV_PIX_FMT_NONE) : (i += 1) if (pix_fmts[i] == want) return want;
            return c.AV_PIX_FMT_NONE;
        }
    }.f;
}
pub fn isVulkanEnvDisabled(val_opt: ?[]const u8) bool {
    const raw = val_opt orelse return false;
    const v = std.mem.trim(u8, raw, " \t\r\n");
    if (v.len == 0) return false;
    return std.mem.eql(u8, v, "0") or
        std.ascii.eqlIgnoreCase(v, "false") or
        std.ascii.eqlIgnoreCase(v, "off") or
        std.ascii.eqlIgnoreCase(v, "no");
}
pub fn shouldPreferVaapiFirst(pref_dec: []const u8, target_vendor_id: u32, explicit_vaapi_node: bool) bool {
    if (std.ascii.eqlIgnoreCase(pref_dec, "vulkan") or std.ascii.eqlIgnoreCase(pref_dec, "software")) return false;
    if (std.ascii.eqlIgnoreCase(pref_dec, "vaapi-force")) return true;
    if (std.ascii.eqlIgnoreCase(pref_dec, "vaapi") or std.ascii.eqlIgnoreCase(pref_dec, "vaapi-force")) return true;
    if (pref_dec.len == 0 or std.ascii.eqlIgnoreCase(pref_dec, "auto")) return explicit_vaapi_node or target_vendor_id == 0x8086;
    return false;
}
pub fn hwBackendOrder(pref_dec: []const u8, target_vendor_id: u32, explicit_vaapi_node: bool) [3]HwMode {
    if (shouldPreferVaapiFirst(pref_dec, target_vendor_id, explicit_vaapi_node)) return .{ .vaapi, .vulkan, .cuda };
    if (std.ascii.eqlIgnoreCase(pref_dec, "cuda") or std.ascii.eqlIgnoreCase(pref_dec, "nvdec")) return .{ .cuda, .vulkan, .vaapi };
    return .{ .vulkan, .vaapi, .cuda };
}
fn primeFirstHwFrame(
    ff: *FfmpegDyn,
    fmt_ctx: *c.AVFormatContext,
    stream_idx: c_int,
    codec_ctx: *c.AVCodecContext,
    pkt: *c.AVPacket,
    want_fmt: c.enum_AVPixelFormat,
    eof_draining: *bool,
) ?*c.AVFrame {
    const averror_eagain: c_int = -@as(c_int, @backingInt(linux.E.AGAIN));
    const frame = ff.frame_alloc() orelse return null;
    var flushed = false;
    var tries: u32 = 0;
    while (tries < 64) : (tries += 1) {
        const r = ff.receive_frame(codec_ctx, frame);
        if (r == 0) {
            if (frame.*.format == want_fmt) {
                eof_draining.* = flushed;
                return frame;
            }
            var f: ?*c.AVFrame = frame;
            ff.frame_free(&f);
            return null;
        }
        if (r != averror_eagain) break;
        if (flushed) break;
        if (ff.read_frame(fmt_ctx, pkt) < 0) {
            flushed = true;
            _ = ff.send_packet(codec_ctx, null);
            continue;
        }
        defer ff.packet_unref(pkt);
        if (pkt.*.stream_index != stream_idx) continue;
        const sr = ff.send_packet(codec_ctx, pkt);
        if (sr < 0 and sr != averror_eagain) break;
    }
    var f: ?*c.AVFrame = frame;
    ff.frame_free(&f);
    return null;
}
fn ffVkLockQueue(ctx: ?*c.AVHWDeviceContext, _: u32, _: u32) callconv(.c) void {
    const vk: *vk_video.VkVideoContext = @ptrCast(@alignCast((ctx orelse return).user_opaque orelse return));
    vk.lockQueue();
}
fn ffVkUnlockQueue(ctx: ?*c.AVHWDeviceContext, _: u32, _: u32) callconv(.c) void {
    const vk: *vk_video.VkVideoContext = @ptrCast(@alignCast((ctx orelse return).user_opaque orelse return));
    vk.unlockQueue();
}
fn createSharedVulkanHwDev(ff: *FfmpegDyn, vk: *vk_video.VkVideoContext) ?*c.AVBufferRef {
    const ref = ff.hwdevice_ctx_alloc(c.AV_HWDEVICE_TYPE_VULKAN) orelse return null;
    const dctx: *c.AVHWDeviceContext = @ptrCast(@alignCast(ref.*.data));
    dctx.user_opaque = vk;
    const vctx: *c.AVVulkanDeviceContext = @ptrCast(@alignCast(dctx.hwctx));
    vctx.get_proc_addr = vk.fn_.getInstProc;
    vctx.inst = vk.inst;
    vctx.phys_dev = vk.pd;
    vctx.act_dev = vk.dev;
    vctx.enabled_dev_extensions = @ptrCast(&vk.enabled_exts);
    vctx.nb_enabled_dev_extensions = @intCast(vk.enabled_ext_cnt);
    vctx.lock_queue = ffVkLockQueue;
    vctx.unlock_queue = ffVkUnlockQueue;
    vctx.qf[0] = .{ .idx = @intCast(vk.gfx_qf), .num = 1, .flags = @intCast(vk.gfx_q_flags), .video_caps = 0 };
    if (vk.dec_qf != vk.gfx_qf) {
        vctx.qf[1] = .{ .idx = @intCast(vk.dec_qf), .num = 1, .flags = @intCast(vk.dec_q_flags), .video_caps = @intCast(vk.dec_video_caps) };
        vctx.nb_qf = 2;
    } else {
        vctx.qf[0].video_caps = @intCast(vk.dec_video_caps);
        vctx.nb_qf = 1;
    }
    if (ff.hwdevice_ctx_init(ref) < 0) {
        var r: ?*c.AVBufferRef = ref;
        ff.buffer_unref(&r);
        return null;
    }
    return ref;
}
fn vkSupportsCodec(vk: *const vk_video.VkVideoContext, cid: c.enum_AVCodecID) bool {
    return switch (cid) {
        c.AV_CODEC_ID_H264 => vk.h264_ok,
        c.AV_CODEC_ID_HEVC => vk.has_h265,
        c.AV_CODEC_ID_AV1 => vk.has_av1,
        c.AV_CODEC_ID_VP9 => vk.has_vp9,
        else => false,
    };
}
pub const HwMode = enum { sw, vulkan, cuda, vaapi };
pub const DecodedFrame = union(enum) {
    vk_slot: struct { info: vk_video.ExportSlotInfo, pts_ns: u64 },
    dmabuf: struct { desc: vaapi.VaDrmPrimeDescriptor, av_frame: *c.AVFrame, visible_w: u32, visible_h: u32, pts_ns: u64 },
    shm: struct { img: ShmImage, pts_ns: u64 },
};
const FfmpegVideo = struct {
    ff: *FfmpegDyn,
    fmt_ctx: *c.AVFormatContext,
    codec_ctx: *c.AVCodecContext,
    pkt: *c.AVPacket,
    sws: ?*c.SwsContext = null,
    stream_idx: c_int,
    hw_mode: HwMode = .sw,
    fp: cfg.PaperParams = .{},
    fp_seed: u32 = 0,
    rgb_policy: vaapi.RgbPolicy = .auto,
    force_rgb_compositor: bool = false,
    latch_vpp_rgb: bool = false,
    va_using_rgb: bool = false,
    counted_fallback: bool = false,
    dmabuf_fallbacks: u64 = 0,
    allow_dmabuf: bool = true,
    visible_w: u32,
    visible_h: u32,
    frame_interval_ns: u64,
    frame_index: u64 = 0,
    loop_on_eof: bool = true,
    va: *vaapi.VaRuntime,
    shared_vk: ?*vk_video.VkVideoContext = null,
    vk_pool: ?vk_video.VkExportPool = null,
    hints: vk_video.DmabufHints = .{},
    is_full_range: bool = false,
    matrix_coeffs: u16 = 1,
    last_frame: ?*c.AVFrame = null,
    primed_frame: ?*c.AVFrame = null,
    eof_draining: bool = false,
    fn open(
        _: std.mem.Allocator,
        path: []const u8,
        vk: *vk_video.VkVideoContext,
        va: *vaapi.VaRuntime,
        fps_limit: u32,
        allow_sw: bool,
        rgb_policy: vaapi.RgbPolicy,
        force_rgb_compositor: bool,
        allow_vk: bool,
        allow_dmabuf: bool,
        pref_dec: []const u8,
        hints: vk_video.DmabufHints,
        vaapi_only: bool,
        target_vendor_id: u32,
    ) !FfmpegVideo {
        const ff = ensureFfmpeg() orelse return error.VideoOpen;
        var zbuf: [4096]u8 = undefined;
        const z = try @import("core").pathguard.toZ(&zbuf, path);
        var fmt_ctx: ?*c.AVFormatContext = null;
        if (ff.open_input(&fmt_ctx, z.ptr, null, null) < 0 or fmt_ctx == null) return error.VideoOpen;
        errdefer ff.close_input(&fmt_ctx);
        fmt_ctx.?.*.probesize = 32768;
        fmt_ctx.?.*.max_analyze_duration = 0;
        if (ff.find_stream_info(fmt_ctx.?, null) < 0) return error.StreamInfo;
        var base_dec: ?*const c.AVCodec = null;
        const sidx = ff.find_best_stream(fmt_ctx.?, c.AVMEDIA_TYPE_VIDEO, -1, -1, &base_dec, 0);
        if (sidx < 0 or base_dec == null) return error.NoVideoStream;
        const st = fmt_ctx.?.*.streams[@intCast(sidx)];
        const cid = st.*.codecpar.*.codec_id;
        const hw_dec: ?*const c.AVCodec = if (cid == c.AV_CODEC_ID_AV1) (ff.find_decoder_by_name("av1") orelse base_dec) else base_dec;
        const hw_disabled = va.disabled and !allow_vk;
        const want_hw = !hw_disabled and !std.ascii.eqlIgnoreCase(pref_dec, "software");
        const order = hwBackendOrder(pref_dec, target_vendor_id, va.explicit_node);
        var pkt_opt: ?*c.AVPacket = ff.packet_alloc();
        if (pkt_opt == null) return error.Oom;
        errdefer ff.packet_free(&pkt_opt);
        const pkt = pkt_opt.?;
        var opened_ctx: ?*c.AVCodecContext = null;
        var hw_mode: HwMode = .sw;
        var shared_vk: ?*vk_video.VkVideoContext = null;
        var primed_frame: ?*c.AVFrame = null;
        var eof_draining = false;
        errdefer if (primed_frame != null) ff.frame_free(&primed_frame);
        if (want_hw) for (order) |cand| {
            if (vaapi_only and cand != .vaapi) continue;
            var hw_ref: ?*c.AVBufferRef = null;
            var cand_shared: ?*vk_video.VkVideoContext = null;
            switch (cand) {
                .vulkan => {
                    if (!allow_vk) continue;
                    if (vk.ensureReadyHints(hints) and vkSupportsCodec(vk, cid)) {
                        if (createSharedVulkanHwDev(ff, vk)) |r| {
                            hw_ref = r;
                            cand_shared = vk;
                        }
                    }
                },
                .cuda => {
                    if (hw_disabled) continue;
                    if (ff.hwdevice_ctx_create(&hw_ref, c.AV_HWDEVICE_TYPE_CUDA, null, null, 0) < 0) hw_ref = null;
                },
                .vaapi => {
                    if (va.supportsCodecForDevice(cid, st.*.codecpar.*.format, hints.main_dev)) if (va.hw_dev_ctx) |hw| {
                        hw_ref = ff.buffer_ref(hw);
                    };
                },
                .sw => continue,
            }
            if (hw_ref == null) continue;
            var c_opt: ?*c.AVCodecContext = ff.alloc_context3(hw_dec);
            if (c_opt == null) {
                ff.buffer_unref(&hw_ref);
                continue;
            }
            if (ff.params_to_ctx(c_opt.?, st.*.codecpar) < 0) {
                ff.buffer_unref(&hw_ref);
                ff.free_context(&c_opt);
                continue;
            }
            c_opt.?.*.hw_device_ctx = hw_ref;
            const want_fmt: c.enum_AVPixelFormat = switch (cand) {
                .vulkan => c.AV_PIX_FMT_VULKAN,
                .cuda => c.AV_PIX_FMT_CUDA,
                .vaapi => c.AV_PIX_FMT_VAAPI,
                .sw => c.AV_PIX_FMT_NONE,
            };
            c_opt.?.*.get_format = switch (cand) {
                .vulkan => selectHwFmt(c.AV_PIX_FMT_VULKAN),
                .cuda => selectHwFmt(c.AV_PIX_FMT_CUDA),
                .vaapi => selectHwFmt(c.AV_PIX_FMT_VAAPI),
                .sw => null,
            };
            c_opt.?.*.thread_count = 1;
            if (ff.codec_open2(c_opt.?, hw_dec, null) == 0) {
                var drained = false;
                if (primeFirstHwFrame(ff, fmt_ctx.?, sidx, c_opt.?, pkt, want_fmt, &drained)) |pf| {
                    opened_ctx = c_opt;
                    hw_mode = cand;
                    shared_vk = cand_shared;
                    primed_frame = pf;
                    eof_draining = drained;
                    break;
                }
                _ = ff.seek_frame(fmt_ctx.?, sidx, 0, c.AVSEEK_FLAG_BACKWARD);
            }
            ff.free_context(&c_opt);
        };
        if (opened_ctx == null) {
            if (!allow_sw) return error.HardwareUnsupported;
            var c_opt: ?*c.AVCodecContext = ff.alloc_context3(base_dec);
            if (c_opt == null) return error.Oom;
            errdefer ff.free_context(&c_opt);
            if (ff.params_to_ctx(c_opt.?, st.*.codecpar) < 0) return error.CodecParams;
            c_opt.?.*.thread_count = 2;
            if (ff.codec_open2(c_opt.?, base_dec, null) < 0) return error.CodecOpen;
            opened_ctx = c_opt;
            hw_mode = .sw;
        }
        errdefer ff.free_context(&opened_ctx);
        var fps: f64 = 30.0;
        if (st.*.avg_frame_rate.den > 0 and st.*.avg_frame_rate.num > 0) {
            const f = @as(f64, @floatFromInt(st.*.avg_frame_rate.num)) / @as(f64, @floatFromInt(st.*.avg_frame_rate.den));
            if (f >= 1.0 and f <= 240.0) fps = f;
        }
        if (fps_limit > 0) fps = @min(fps, @as(f64, @floatFromInt(fps_limit)));
        const iv: u64 = @intFromFloat(@as(f64, std.time.ns_per_s) / fps);
        return .{
            .ff = ff,
            .fmt_ctx = fmt_ctx.?,
            .codec_ctx = opened_ctx.?,
            .pkt = pkt,
            .stream_idx = sidx,
            .hw_mode = hw_mode,
            .rgb_policy = rgb_policy,
            .force_rgb_compositor = force_rgb_compositor,
            .allow_dmabuf = allow_dmabuf,
            .visible_w = if (st.*.codecpar.*.width > 0) @intCast(st.*.codecpar.*.width) else 1920,
            .visible_h = if (st.*.codecpar.*.height > 0) @intCast(st.*.codecpar.*.height) else 1080,
            .frame_interval_ns = @max(iv, 4 * std.time.ns_per_ms),
            .va = va,
            .shared_vk = shared_vk,
            .hints = hints,
            .is_full_range = st.*.codecpar.*.color_range == c.AVCOL_RANGE_JPEG,
            .matrix_coeffs = @intCast(if (st.*.codecpar.*.color_space >= 0) st.*.codecpar.*.color_space else 1),
            .primed_frame = primed_frame,
            .eof_draining = eof_draining,
        };
    }
    fn deinit(self: *FfmpegVideo) void {
        if (self.primed_frame != null) {
            self.ff.frame_free(&self.primed_frame);
        }
        if (self.last_frame != null) {
            self.ff.frame_free(&self.last_frame);
        }
        if (self.vk_pool) |*p| {
            p.deinit();
            self.vk_pool = null;
        }
        if (self.sws) |s| self.ff.sws_freeContext(s);
        var p: ?*c.AVPacket = self.pkt;
        self.ff.packet_free(&p);
        var cc: ?*c.AVCodecContext = self.codec_ctx;
        self.ff.free_context(&cc);
        var fc: ?*c.AVFormatContext = self.fmt_ctx;
        self.ff.close_input(&fc);
    }
    fn nextFrame(self: *FfmpegVideo, busy_mask: u8) !DecodedFrame {
        const ff = self.ff;
        var have_frame = false;
        const frame = if (self.primed_frame) |pf| blk: {
            self.primed_frame = null;
            have_frame = true;
            break :blk pf;
        } else (ff.frame_alloc() orelse return error.Oom);
        errdefer {
            var f: ?*c.AVFrame = frame;
            ff.frame_free(&f);
        }
        var loops: u32 = 0;
        while (loops < 4) {
            if (have_frame or ff.receive_frame(self.codec_ctx, frame) == 0) {
                have_frame = false;
                self.frame_index += 1;
                // Skip pinning an extra 4K AVVkFrame in last_frame once vk_pool is active (pause snapshot reads back vk_pool).
                if (self.vk_pool != null) {
                    if (self.last_frame != null) ff.frame_free(&self.last_frame);
                } else {
                    if (self.last_frame == null) self.last_frame = ff.frame_alloc();
                    if (self.last_frame) |lf| {
                        ff.frame_unref(lf);
                        _ = ff.frame_ref(lf, frame);
                    }
                }
                const vw: u32 = if (frame.*.width > 0) @intCast(frame.*.width) else self.visible_w;
                const vh: u32 = if (frame.*.height > 0) @intCast(frame.*.height) else self.visible_h;
                const tb = self.fmt_ctx.streams[@intCast(self.stream_idx)].*.time_base;
                const pts_ns: u64 = if (frame.*.best_effort_timestamp != c.AV_NOPTS_VALUE and tb.den > 0 and frame.*.best_effort_timestamp >= 0)
                    @intCast(@divTrunc(@as(i128, frame.*.best_effort_timestamp) * tb.num * std.time.ns_per_s, tb.den))
                else
                    self.frame_index * self.frame_interval_ns;
                if (self.hw_mode == .vulkan and frame.*.format == c.AV_PIX_FMT_VULKAN) {
                    if (self.shared_vk) |vk| if (self.allow_dmabuf and frame.*.hw_frames_ctx != null and frame.*.data[0] != null) {
                        const fc: *c.AVHWFramesContext = @ptrCast(@alignCast(frame.*.hw_frames_ctx.?.*.data));
                        if (fc.sw_format == c.AV_PIX_FMT_NV12) {
                            if (self.vk_pool == null) self.vk_pool = vk_video.VkExportPool.init(vk, vw, vh, self.hints) catch null;
                            if (self.vk_pool) |*pool| {
                                const fc_hw: *c.AVVulkanFramesContext = @ptrCast(@alignCast(fc.hwctx));
                                const vkf: *c.AVVkFrame = @ptrCast(@alignCast(frame.*.data[0]));
                                if (fc_hw.lock_frame) |lf| lf(fc, vkf);
                                const cw: u32 = if (fc.width > 0) @intCast(fc.width) else vw;
                                const ch: u32 = if (fc.height > 0) @intCast(fc.height) else vh;
                                const push = vk_video.makePushParams(vw, vh, cw, ch, self.is_full_range, self.matrix_coeffs, self.fp, self.fp_seed);
                                self.fp_seed += 1;
                                const conv = pool.convertAvVkFrame(vkf, &push, busy_mask);
                                if (fc_hw.unlock_frame) |uf| uf(fc, vkf);
                                if (conv) |info| {
                                    if (self.last_frame != null) ff.frame_free(&self.last_frame);
                                    var f: ?*c.AVFrame = frame;
                                    ff.frame_free(&f);
                                    return .{ .vk_slot = .{ .info = info, .pts_ns = pts_ns } };
                                } else |_| {}
                            }
                        }
                    };
                    const swf = ff.frame_alloc() orelse return error.Oom;
                    defer {
                        var fp: ?*c.AVFrame = swf;
                        ff.frame_free(&fp);
                    }
                    if (ff.hwframe_transfer_data(swf, frame, 0) < 0) return error.ExportFailed;
                    const shm = try self.frameToShm(swf, vw, vh);
                    var f: ?*c.AVFrame = frame;
                    ff.frame_free(&f);
                    return .{ .shm = .{ .img = shm, .pts_ns = pts_ns } };
                }
                if (self.hw_mode == .cuda and frame.*.format == c.AV_PIX_FMT_CUDA) {
                    const swf = ff.frame_alloc() orelse return error.Oom;
                    defer {
                        var fp: ?*c.AVFrame = swf;
                        ff.frame_free(&fp);
                    }
                    if (ff.hwframe_transfer_data(swf, frame, 0) < 0) return error.ExportFailed;
                    const shm = try self.frameToShm(swf, vw, vh);
                    var f: ?*c.AVFrame = frame;
                    ff.frame_free(&f);
                    return .{ .shm = .{ .img = shm, .pts_ns = pts_ns } };
                }
                if (self.hw_mode == .vaapi and frame.*.format == c.AV_PIX_FMT_VAAPI) {
                    if (self.allow_dmabuf) {
                        const force_rgb = self.latch_vpp_rgb or (self.rgb_policy == .auto and self.force_rgb_compositor);
                        if (self.va.exportFrame(frame, self.rgb_policy, force_rgb, self.hints)) |res| {
                            self.va_using_rgb = res.is_rgb;
                            if (res.promoted_fallback) {
                                self.latch_vpp_rgb = true;
                                if (!self.counted_fallback) {
                                    self.counted_fallback = true;
                                    self.dmabuf_fallbacks += 1;
                                }
                            }
                            return .{ .dmabuf = .{ .desc = res.desc, .av_frame = frame, .visible_w = vw, .visible_h = vh, .pts_ns = pts_ns } };
                        } else |_| {
                            self.va_using_rgb = false;
                            self.allow_dmabuf = false;
                            if (!self.counted_fallback) {
                                self.counted_fallback = true;
                                self.dmabuf_fallbacks += 1;
                            }
                        }
                    }
                    const swf = ff.frame_alloc() orelse return error.Oom;
                    defer {
                        var fp: ?*c.AVFrame = swf;
                        ff.frame_free(&fp);
                    }
                    if (ff.hwframe_transfer_data(swf, frame, 0) < 0) return error.ExportFailed;
                    const shm = try self.frameToShm(swf, vw, vh);
                    var f: ?*c.AVFrame = frame;
                    ff.frame_free(&f);
                    return .{ .shm = .{ .img = shm, .pts_ns = pts_ns } };
                }
                const shm = try self.frameToShm(frame, vw, vh);
                var f: ?*c.AVFrame = frame;
                ff.frame_free(&f);
                return .{ .shm = .{ .img = shm, .pts_ns = pts_ns } };
            }
            if (self.eof_draining) {
                if (!self.loop_on_eof) return error.EndOfStream;
                _ = ff.seek_frame(self.fmt_ctx, self.stream_idx, 0, c.AVSEEK_FLAG_BACKWARD);
                ff.flush_buffers(self.codec_ctx);
                self.eof_draining = false;
                loops += 1;
                continue;
            }
            if (ff.read_frame(self.fmt_ctx, self.pkt) < 0) {
                self.eof_draining = true;
                _ = ff.send_packet(self.codec_ctx, null);
                continue;
            }
            defer ff.packet_unref(self.pkt);
            if (self.pkt.*.stream_index != self.stream_idx) continue;
            _ = ff.send_packet(self.codec_ctx, self.pkt);
        }
        return error.DecodeStalled;
    }
    fn frameToShm(self: *FfmpegVideo, frame: *c.AVFrame, w: u32, h: u32) !ShmImage {
        if (w > 65536 or h > 65536) return error.ImageDecode;
        const stride = w * 4;
        const size: usize = @as(usize, stride) * h;
        const shm = try createMemfd(size);
        defer _ = linux.munmap(shm.mem.ptr, shm.mem.len);
        self.sws = self.ff.sws_getCachedContext(self.sws, frame.*.width, frame.*.height, frame.*.format, @intCast(w), @intCast(h), c.AV_PIX_FMT_BGR0, c.SWS_FAST_BILINEAR, null, null, null);
        const sws = self.sws orelse {
            _ = linux.close(shm.fd);
            return error.SwsInit;
        };
        var dst_data = [4]?[*]u8{ shm.mem.ptr, null, null, null };
        var dst_lines = [4]c_int{ @intCast(stride), 0, 0, 0 };
        _ = self.ff.sws_scale(sws, @ptrCast(&frame.*.data), &frame.*.linesize, 0, frame.*.height, @ptrCast(&dst_data), &dst_lines);
        return .{ .fd = shm.fd, .width = w, .height = h, .stride = stride, .size = size };
    }
};
/// Web wallpaper decoder: a WPE WebKit view on a headless screen, rendered on
/// its own GLib-main-loop thread; frames are published as generic DMA-BUF
/// descriptors (dup'd plane fds) and presented through the existing dmabuf
/// path. Only compiled in with `zig build -Dweb=true` (needs wpe-webkit-2.0);
/// otherwise open() fails with error.WebUnsupported.
pub const WebDecoder = struct {
    gpa: std.mem.Allocator,
    thread: ?std.Thread = null,
    loop: ?*anyopaque = null,
    view: ?*anyopaque = null,
    screen: ?*anyopaque = null,
    quit: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    mutex: std.atomic.Mutex = .unlocked,
    latest: ?vaapi.VaDrmPrimeDescriptor = null,
    seq: u64 = 0,
    taken_seq: u64 = 0,
    started: bool = false,
    failed: bool = false,
    frame_interval_ns: u64 = 8_333_333,
    uri_buf: [4096]u8 = undefined,
    uri: [:0]const u8 = &.{},
    width: u32 = 1920,
    height: u32 = 1080,

    pub fn open(gpa: std.mem.Allocator, path: []const u8, width: u32, height: u32) !*WebDecoder {
        if (!web_enabled) return error.WebUnsupported;
        const self = try gpa.create(WebDecoder);
        self.* = .{
            .gpa = gpa,
            .width = if (width > 0) width else 1920,
            .height = if (height > 0) height else 1080,
        };
        const trimmed = std.mem.trimEnd(u8, path, "/");
        const uri_slice = std.fmt.bufPrint(&self.uri_buf, "file://{s}/index.html", .{trimmed}) catch |e| {
            gpa.destroy(self);
            return e;
        };
        self.uri_buf[uri_slice.len] = 0;
        self.uri = self.uri_buf[0..uri_slice.len :0];
        self.thread = std.Thread.spawn(.{}, WebImpl.threadMain, .{self}) catch |e| {
            gpa.destroy(self);
            return e;
        };
        const deadline = core.loop.monoNs() + 5 * std.time.ns_per_s;
        while (core.loop.monoNs() < deadline) {
            self.lock();
            const done = self.started or self.failed;
            self.unlock();
            if (done) break;
            nap(10 * std.time.ns_per_ms);
        }
        self.lock();
        const ok = self.started and !self.failed;
        self.unlock();
        if (!ok) {
            self.deinit();
            return error.WebStartFailed;
        }
        return self;
    }

    pub fn deinit(self: *WebDecoder) void {
        self.quit.store(true, .release);
        self.lock();
        const lp = self.loop;
        self.unlock();
        if (lp) |l| WebImpl.quitLoop(l);
        if (self.thread) |t| {
            t.join();
            self.thread = null;
        }
        if (self.latest) |*d| d.closeFds();
        self.gpa.destroy(self);
    }

    pub fn sendPointer(self: *WebDecoder, kind: u8, x: f64, y: f64, button: u32, time_ms: u32, dx: f64, dy: f64) void {
        if (!web_enabled) return;
        WebImpl.enqueuePointer(self, kind, x, y, button, time_ms, dx, dy);
    }

    pub fn nextFrame(self: *WebDecoder) !DecodedFrame {
        self.lock();
        defer self.unlock();
        if (self.failed) return error.EndOfStream;
        var waits: u32 = 0;
        while ((self.latest == null or self.seq == self.taken_seq) and waits < 3 and !self.quit.load(.acquire)) {
            self.unlock();
            nap(8 * std.time.ns_per_ms);
            self.lock();
            waits += 1;
        }
        const cur = self.latest orelse return error.WouldBlock;
        if (self.seq == self.taken_seq) return error.WouldBlock;
        self.taken_seq = self.seq;
        var desc = cur;
        for (0..@min(desc.num_objects, 4)) |i| {
            const src_fd = desc.objects[i].fd;
            if (src_fd < 0) return error.WouldBlock;
            const rc = linux.fcntl(src_fd, linux.F.DUPFD_CLOEXEC, 3);
            if (linux.errno(rc) != .SUCCESS) {
                return error.WouldBlock;
            }
            desc.objects[i].fd = @intCast(rc);
        }
        const ff = ensureFfmpeg() orelse {
            desc.closeFds();
            return error.WouldBlock;
        };
        const av = ff.frame_alloc() orelse {
            desc.closeFds();
            return error.OutOfMemory;
        };
        return .{ .dmabuf = .{ .desc = desc, .av_frame = av, .visible_w = desc.width, .visible_h = desc.height, .pts_ns = core.loop.monoNs() } };
    }

    fn nap(nsec: u64) void {
        const ts: linux.timespec = .{ .sec = @intCast(nsec / std.time.ns_per_s), .nsec = @intCast(nsec % std.time.ns_per_s) };
        _ = linux.nanosleep(&ts, null);
    }

    fn lock(self: *WebDecoder) void {
        while (!self.mutex.tryLock()) std.Thread.yield() catch {};
    }

    fn unlock(self: *WebDecoder) void {
        self.mutex.unlock();
    }

    fn markState(self: *WebDecoder, started: bool, failed: bool) void {
        self.lock();
        self.started = started;
        self.failed = failed;
        self.unlock();
    }

    fn publish(self: *WebDecoder, desc: vaapi.VaDrmPrimeDescriptor) void {
        self.lock();
        if (self.latest) |*old| old.closeFds();
        self.latest = desc;
        self.seq += 1;
        self.unlock();
    }
};

var web_ever_started: bool = false;

/// True once any web decoder thread ran this process. libWPEWebKit's exit
/// handler aborts during teardown, so main() bypasses atexit in that case.
pub fn webEverStarted() bool {
    return @atomicLoad(bool, &web_ever_started, .acquire);
}

const WebImpl = if (web_enabled) struct {
    const wpe = @import("wpekit");
    const wc = wpe.c;
    const instance_key = "liuguang-web-decoder";

    pub fn quitLoop(loop: *anyopaque) void {
        wc.g_main_loop_quit(@ptrCast(@alignCast(loop)));
    }

    const PointerEvent = struct {
        dec: *WebDecoder,
        kind: u8,
        x: f64,
        y: f64,
        button: u32,
        time_ms: u32,
        dx: f64,
        dy: f64,
    };

    pub fn enqueuePointer(self: *WebDecoder, kind: u8, x: f64, y: f64, button: u32, time_ms: u32, dx: f64, dy: f64) void {
        self.lock();
        const lp = self.loop;
        self.unlock();
        const loop = lp orelse return;
        const ev = self.gpa.create(PointerEvent) catch return;
        ev.* = .{ .dec = self, .kind = kind, .x = x, .y = y, .button = button, .time_ms = time_ms, .dx = dx, .dy = dy };
        const ctx = wc.g_main_loop_get_context(@ptrCast(@alignCast(loop)));
        wc.g_main_context_invoke(ctx, &dispatchPointer, ev);
    }

    fn dispatchPointer(ptr: ?*anyopaque) callconv(.c) wc.gboolean {
        const raw = ptr orelse return 0;
        const ev: *PointerEvent = @ptrCast(@alignCast(raw));
        const self = ev.dec;
        defer self.gpa.destroy(ev);
        self.lock();
        const view = self.view;
        self.unlock();
        const v = view orelse return 0;
        const wv = wc.webkit_web_view_get_wpe_view(@ptrCast(@alignCast(v))) orelse return 0;
        const src = wc.WPE_INPUT_SOURCE_MOUSE;
        switch (ev.kind) {
            0, 1, 2 => {
                const t: c_uint = @intCast(switch (ev.kind) {
                    0 => wc.WPE_EVENT_POINTER_ENTER,
                    1 => wc.WPE_EVENT_POINTER_LEAVE,
                    else => wc.WPE_EVENT_POINTER_MOVE,
                });
                if (wc.wpe_event_pointer_move_new(t, wv, src, ev.time_ms, 0, ev.x, ev.y, ev.dx, ev.dy)) |e| wc.wpe_view_event(wv, e);
            },
            3, 4 => {
                const t: c_uint = @intCast(if (ev.kind == 3) wc.WPE_EVENT_POINTER_DOWN else wc.WPE_EVENT_POINTER_UP);
                var pc: c_uint = 0;
                if (ev.kind == 3) pc = wc.wpe_view_compute_press_count(wv, ev.x, ev.y, ev.button, ev.time_ms);
                if (wc.wpe_event_pointer_button_new(t, wv, src, ev.time_ms, 0, ev.button, ev.x, ev.y, pc)) |e| wc.wpe_view_event(wv, e);
            },
            5 => {
                if (wc.wpe_event_scroll_new(wv, src, ev.time_ms, 0, ev.dx, ev.dy, 0, 0, ev.x, ev.y)) |e| wc.wpe_view_event(wv, e);
            },
            else => {},
        }
        return 0;
    }

    fn failStart(self: *WebDecoder) void {
        self.markState(false, true);
        self.lock();
        const lp = self.loop;
        self.unlock();
        if (lp) |l| quitLoop(l);
    }

    fn renderBuffer(
        view: ?*wc.WPEView,
        buffer: ?*wc.WPEBuffer,
        _: [*c]const wc.WPERectangle,
        _: c_uint,
        failure: [*c][*c]wc.GError,
    ) callconv(.c) wc.gboolean {
        const raw = if (view) |v| wc.g_object_get_data(@ptrCast(v), instance_key) else null;
        const self: *WebDecoder = if (raw) |p| @ptrCast(@alignCast(p)) else {
            wc.g_set_error_literal(failure, wc.wpe_view_error_quark(), wc.WPE_VIEW_ERROR_RENDER_FAILED, "liuguang web decoder not attached");
            return 0;
        };
        const target = buffer orelse return 0;
        defer wc.wpe_view_buffer_released(view, target);
        if (wc.g_type_check_instance_is_a(@ptrCast(target), wc.wpe_buffer_dma_buf_get_type()) == 0) return 1;
        const dmabuf: *wc.WPEBufferDMABuf = @ptrCast(@alignCast(target));
        var desc: vaapi.VaDrmPrimeDescriptor = .{
            .fourcc = wc.wpe_buffer_dma_buf_get_format(dmabuf),
            .width = @intCast(@max(0, wc.wpe_buffer_get_width(target))),
            .height = @intCast(@max(0, wc.wpe_buffer_get_height(target))),
            .num_layers = 1,
        };
        desc.layers[0].drm_format = desc.fourcc;
        const nplanes = @min(@as(usize, wc.wpe_buffer_dma_buf_get_n_planes(dmabuf)), 4);
        if (desc.width == 0 or desc.height == 0 or nplanes == 0) return 1;
        desc.num_objects = @intCast(nplanes);
        desc.layers[0].num_planes = @intCast(nplanes);
        for (0..nplanes) |i| {
            const at: wc.guint = @intCast(i);
            const src_fd = wc.wpe_buffer_dma_buf_get_fd(dmabuf, at);
            const rc = linux.fcntl(src_fd, linux.F.DUPFD_CLOEXEC, 3);
            if (linux.errno(rc) != .SUCCESS) {
                desc.closeFds();
                return 1;
            }
            desc.objects[i] = .{
                .fd = @intCast(rc),
                .size = 0,
                .drm_format_modifier = wc.wpe_buffer_dma_buf_get_modifier(dmabuf),
            };
            desc.layers[0].object_index[i] = @intCast(i);
            desc.layers[0].offset[i] = wc.wpe_buffer_dma_buf_get_offset(dmabuf, at);
            desc.layers[0].pitch[i] = wc.wpe_buffer_dma_buf_get_stride(dmabuf, at);
        }
        self.publish(desc);
        wc.wpe_view_buffer_rendered(view, target);
        return 1;
    }

    pub fn threadMain(self: *WebDecoder) void {
        // The hardened systemd service namespace cannot create WebKit's
        // bubblewrap sandbox (fatal GLib ERROR -> abort). Web wallpapers
        // load local files with full access by design, so disable it.
        _ = c.setenv("WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS", "1", 1);
        @atomicStore(bool, &web_ever_started, true, .release);
        const loop = wc.g_main_loop_new(null, 0) orelse {
            self.markState(false, true);
            return;
        };
        self.lock();
        self.loop = loop;
        self.unlock();
        const screen = wpe.headlessScreen(
            .{ .timer = "LiuguangWebTimer", .screen = "LiuguangWebScreen" },
            @intCast(self.width),
            @intCast(self.height),
            1.0,
            120_000,
            renderBuffer,
        ) orelse {
            failStart(self);
            return;
        };
        self.lock();
        self.screen = screen;
        self.unlock();
        const display = wc.wpe_display_headless_new() orelse {
            failStart(self);
            return;
        };
        var gerr: ?*wc.GError = null;
        _ = wc.wpe_display_connect(display, &gerr);
        if (gerr) |e| {
            wc.g_error_free(e);
            failStart(self);
            return;
        }
        const ctx = wc.webkit_web_context_get_default();
        const made = wc.g_object_new(wc.webkit_web_view_get_type(), "display", display, "web-context", ctx, @as(?*anyopaque, null)) orelse {
            failStart(self);
            return;
        };
        const view: *wc.WebKitWebView = @ptrCast(@alignCast(made));
        self.lock();
        self.view = view;
        self.unlock();
        if (wc.webkit_web_view_get_wpe_view(view)) |wv0| {
            wc.g_object_set_data(@ptrCast(wv0), instance_key, self);
        }
        const settings = wc.webkit_web_view_get_settings(view);
        // Full web capability: media, WebGL, WebRTC, storage, file access.
        wc.webkit_settings_set_enable_javascript(settings, 1);
        wc.webkit_settings_set_enable_webgl(settings, 1);
        wc.webkit_settings_set_enable_2d_canvas_acceleration(settings, 1);
        wc.webkit_settings_set_enable_media(settings, 1);
        wc.webkit_settings_set_enable_mediasource(settings, 1);
        wc.webkit_settings_set_enable_webaudio(settings, 1);
        wc.webkit_settings_set_enable_webrtc(settings, 1);
        wc.webkit_settings_set_enable_media_stream(settings, 1);
        wc.webkit_settings_set_enable_encrypted_media(settings, 1);
        wc.webkit_settings_set_enable_fullscreen(settings, 1);
        wc.webkit_settings_set_enable_html5_local_storage(settings, 1);
        wc.webkit_settings_set_enable_html5_database(settings, 1);
        wc.webkit_settings_set_allow_file_access_from_file_urls(settings, 1);
        wc.webkit_settings_set_allow_universal_access_from_file_urls(settings, 1);
        wpe.allowScreenRate(view);
        if (wc.webkit_web_view_get_wpe_view(view)) |wv| {
            if (wc.wpe_view_get_toplevel(wv)) |top| {
                _ = wc.wpe_toplevel_resize(top, @intCast(self.width), @intCast(self.height));
                wc.wpe_toplevel_scale_changed(top, 1.0);
            }
        }
        if (wc.webkit_web_view_get_wpe_view(view)) |wv2| {
            if (wc.wpe_view_get_toplevel(wv2)) |top2| {
                var st: c_uint = @intCast(wc.wpe_toplevel_get_state(top2));
                st |= @as(c_uint, @intCast(wc.WPE_TOPLEVEL_STATE_ACTIVE));
                wc.wpe_toplevel_state_changed(top2, st);
            }
        }
        wc.webkit_web_view_load_uri(view, self.uri);
        self.markState(true, false);
        wc.g_main_loop_run(loop);
        wc.g_object_unref(view);
        wc.g_object_unref(display);
        wc.g_object_unref(screen);
        wc.g_main_loop_unref(loop);
        self.lock();
        self.loop = null;
        self.view = null;
        self.screen = null;
        self.unlock();
    }
} else struct {
    pub fn quitLoop(_: *anyopaque) void {}
    pub fn enqueuePointer(_: *WebDecoder, _: u8, _: f64, _: f64, _: u32, _: u32, _: f64, _: f64) void {}
    pub fn threadMain(self: *WebDecoder) void {
        self.markState(false, true);
    }
};

pub const VideoDecoder = union(enum) {
    vk_h264: *vk_video.VkH264Decoder,
    ffmpeg: FfmpegVideo,
    web: *WebDecoder,
    pub fn open(
        gpa: std.mem.Allocator,
        path: []const u8,
        vk: *vk_video.VkVideoContext,
        va: *vaapi.VaRuntime,
        fps_limit: u32,
        allow_sw: bool,
        rgb_policy: vaapi.RgbPolicy,
        force_rgb_compositor: bool,
        allow_vk: bool,
        allow_dmabuf: bool,
        pref_dec: []const u8,
        hints: vk_video.DmabufHints,
        web_w: u32,
        web_h: u32,
    ) !VideoDecoder {
        if (pg.isWebPackage(path)) {
            return .{ .web = try WebDecoder.open(gpa, path, web_w, web_h) };
        }
        const force_cuda = std.ascii.eqlIgnoreCase(pref_dec, "cuda") or std.ascii.eqlIgnoreCase(pref_dec, "nvdec");
        const target_vendor = vk_video.resolveTargetVendorId(if (va.explicit_node) va.nodeSlice() else "", hints.main_dev, va.vendor_id);
        const vaapi_first = shouldPreferVaapiFirst(pref_dec, target_vendor, va.explicit_node);
        if (vaapi_first and !va.disabled and va.ensureReadyForDevice(hints.main_dev)) {
            if (FfmpegVideo.open(gpa, path, vk, va, fps_limit, false, rgb_policy, force_rgb_compositor, false, allow_dmabuf, pref_dec, hints, true, target_vendor)) |ffv| {
                return .{ .ffmpeg = ffv };
            } else |_| {}
        }
        if (allow_vk and !force_cuda and !std.ascii.eqlIgnoreCase(pref_dec, "software")) {
            if (vk_video.VkH264Decoder.openWithHints(gpa, path, vk, fps_limit, hints)) |vkd| return .{ .vk_h264 = vkd } else |_| {}
        }
        return .{ .ffmpeg = try FfmpegVideo.open(gpa, path, vk, va, fps_limit, allow_sw, rgb_policy, force_rgb_compositor, allow_vk, allow_dmabuf, pref_dec, hints, false, target_vendor) };
    }
    pub fn sendPointer(self: *VideoDecoder, kind: u8, x: f64, y: f64, button: u32, time_ms: u32, dx: f64, dy: f64) void {
        switch (self.*) {
            .web => |d| d.sendPointer(kind, x, y, button, time_ms, dx, dy),
            else => {},
        }
    }

    pub fn readbackVkFrame(self: *VideoDecoder) ?[]const u8 {
        return switch (self.*) {
            .vk_h264 => |v| v.readbackLastFrame(),
            .ffmpeg => |*f| if (f.vk_pool) |*p| p.readbackLastFrame() else null,
            .web => null,
        };
    }
    pub fn deinit(self: *VideoDecoder) void {
        switch (self.*) {
            .vk_h264 => |v| v.deinit(),
            .ffmpeg => |*f| f.deinit(),
            .web => |w| w.deinit(),
        }
    }
    pub fn frameIntervalNs(self: *const VideoDecoder) u64 {
        return switch (self.*) {
            .vk_h264 => |v| v.frame_interval_ns,
            .ffmpeg => |*f| f.frame_interval_ns,
            .web => |w| w.frame_interval_ns,
        };
    }
    pub fn setLoopOnEof(self: *VideoDecoder, v: bool) void {
        switch (self.*) {
            .vk_h264 => |vkd| vkd.loop_on_eof = v,
            .ffmpeg => |*f| f.loop_on_eof = v,
            .web => {},
        }
    }
    pub fn decoderLabel(self: *const VideoDecoder) []const u8 {
        return switch (self.*) {
            .vk_h264 => |v| if (v.pool.use_staging) "vulkan:h264(dmabuf-copy)" else "vulkan:h264(dmabuf-xrgb)",
            .ffmpeg => |*f| switch (f.hw_mode) {
                .vulkan => if (f.shared_vk != null and f.allow_dmabuf) "ffmpeg:vulkan(dmabuf-xrgb)" else "ffmpeg:vulkan(hw-shm)",
                .cuda => "ffmpeg:cuda(nvdec)",
                .vaapi => if (!f.allow_dmabuf)
                    "vaapi:hw(shm)"
                else if (f.va_using_rgb or f.latch_vpp_rgb or (f.rgb_policy == .auto and f.force_rgb_compositor) or f.rgb_policy == .always)
                    "vaapi:zero-copy(dmabuf-xrgb)"
                else
                    "vaapi:zero-copy(dmabuf-nv12)",
                .sw => "ffmpeg:sw(shm)",
            },
            .web => "web:wpe(dmabuf)",
        };
    }
    pub fn dmabufFallbacks(self: *const VideoDecoder) u64 {
        return switch (self.*) {
            .vk_h264 => 0,
            .ffmpeg => |*f| f.dmabuf_fallbacks,
            .web => 0,
        };
    }
    pub fn notifyDmabufRejected(self: *VideoDecoder) void {
        switch (self.*) {
            .vk_h264 => {},
            .ffmpeg => |*f| {
                if (f.hw_mode == .vaapi and !f.va_using_rgb and !f.latch_vpp_rgb) {
                    f.latch_vpp_rgb = true;
                } else {
                    f.allow_dmabuf = false;
                }
            },
            .web => {},
        }
    }
    pub fn setPaperFilter(self: *VideoDecoder, fp: cfg.PaperParams) void {
        switch (self.*) {
            .vk_h264 => |d| d.fp = fp,
            .ffmpeg => |*f| f.fp = fp,
            .web => {},
        }
    }

    /// True when an active paper filter cannot be applied on this decode path
    /// (only the Vulkan paths run the shader; everything else is bypassed).
    pub fn paperBypassed(self: *const VideoDecoder) bool {
        return switch (self.*) {
            .vk_h264 => false,
            .ffmpeg => |*f| f.hw_mode != .vulkan,
            .web => true,
        };
    }

    pub fn nextFrame(self: *VideoDecoder, busy_mask: u8) !DecodedFrame {
        return switch (self.*) {
            .vk_h264 => |v| blk: {
                const f = try v.nextFrameBusy(busy_mask);
                break :blk .{ .vk_slot = .{ .info = v.exportInfo(f.slot), .pts_ns = f.pts_ns } };
            },
            .ffmpeg => |*f| f.nextFrame(busy_mask),
            .web => |w| w.nextFrame(),
        };
    }
    pub fn capturePauseSnapshot(self: *VideoDecoder) ?ShmImage {
        const pool_opt: ?*vk_video.VkExportPool = switch (self.*) {
            .vk_h264 => |v| if (v.has_pool) &v.pool else null,
            .ffmpeg => |*f| if (f.vk_pool != null) &f.vk_pool.? else null,
            .web => null,
        };
        if (pool_opt) |p| {
            const src = p.readbackLastFrame() orelse return null;
            const stride = p.visible_w * 4;
            const size: usize = @as(usize, stride) * p.visible_h;
            if (src.len < size) return null;
            const rc = linux.memfd_create("liuguang-shm", linux.MFD.CLOEXEC);
            if (linux.errno(rc) != .SUCCESS) return null;
            const fd: i32 = @intCast(rc);
            @import("core").ipc.writeAll(fd, src[0..size]) catch {
                _ = linux.close(fd);
                return null;
            };
            return .{ .fd = fd, .width = p.visible_w, .height = p.visible_h, .stride = stride, .size = size };
        }
        // Fallback for VA-API / CUDA / Vulkan-non-pool / FFmpeg SW using refcounted last_frame (0 per-frame copy).
        if (self.* == .ffmpeg) {
            const f = &self.ffmpeg;
            const lf = f.last_frame orelse return null;
            const vw: u32 = if (lf.*.width > 0) @intCast(lf.*.width) else f.visible_w;
            const vh: u32 = if (lf.*.height > 0) @intCast(lf.*.height) else f.visible_h;
            if (vw == 0 or vh == 0) return null;
            const is_hw = lf.*.format == c.AV_PIX_FMT_VAAPI or lf.*.format == c.AV_PIX_FMT_CUDA or lf.*.format == c.AV_PIX_FMT_VULKAN;
            if (is_hw) {
                const swf = f.ff.frame_alloc() orelse return null;
                defer {
                    var fp: ?*c.AVFrame = swf;
                    f.ff.frame_free(&fp);
                }
                if (f.ff.hwframe_transfer_data(swf, lf, 0) < 0) return null;
                return f.frameToShm(swf, vw, vh) catch null;
            }
            return f.frameToShm(lf, vw, vh) catch null;
        }
        return null;
    }
};
test "selectHwFmt rejects missing hardware pixel format instead of silent sw downgrade" {
    const fmts = [_]c.enum_AVPixelFormat{ c.AV_PIX_FMT_YUV420P, c.AV_PIX_FMT_NV12, c.AV_PIX_FMT_NONE };
    const vk_cb = selectHwFmt(c.AV_PIX_FMT_VULKAN);
    try std.testing.expectEqual(c.AV_PIX_FMT_NONE, vk_cb(null, &fmts));

    const va_fmts = [_]c.enum_AVPixelFormat{ c.AV_PIX_FMT_YUV420P, c.AV_PIX_FMT_VAAPI, c.AV_PIX_FMT_NONE };
    const va_cb = selectHwFmt(c.AV_PIX_FMT_VAAPI);
    try std.testing.expectEqual(c.AV_PIX_FMT_VAAPI, va_cb(null, &va_fmts));
}
test "hardware backend ordering and vulkan env parsing" {
    try std.testing.expect(isVulkanEnvDisabled("0"));
    try std.testing.expect(isVulkanEnvDisabled("FALSE"));
    try std.testing.expect(isVulkanEnvDisabled(" off "));
    try std.testing.expect(isVulkanEnvDisabled("No"));
    try std.testing.expect(!isVulkanEnvDisabled("1"));
    try std.testing.expect(!isVulkanEnvDisabled(""));
    try std.testing.expect(!isVulkanEnvDisabled(null));

    try std.testing.expect(shouldPreferVaapiFirst("auto", 0x8086, false));
    try std.testing.expect(!shouldPreferVaapiFirst("auto", 0x10de, false));
    try std.testing.expect(shouldPreferVaapiFirst("vaapi", 0x10de, false));
    try std.testing.expect(shouldPreferVaapiFirst("vaapi", 0x10de, true));
    try std.testing.expect(shouldPreferVaapiFirst("vaapi-force", 0x10de, false));
    try std.testing.expect(shouldPreferVaapiFirst("vaapi", 0x8086, false));
    try std.testing.expect(!shouldPreferVaapiFirst("vulkan", 0x8086, false));

    try std.testing.expectEqual([3]HwMode{ .vaapi, .vulkan, .cuda }, hwBackendOrder("auto", 0x8086, false));
    try std.testing.expectEqual([3]HwMode{ .vulkan, .vaapi, .cuda }, hwBackendOrder("auto", 0x10de, false));
    try std.testing.expectEqual([3]HwMode{ .vaapi, .vulkan, .cuda }, hwBackendOrder("vaapi", 0x10de, false));
    try std.testing.expectEqual([3]HwMode{ .vaapi, .vulkan, .cuda }, hwBackendOrder("vaapi", 0x10de, true));
    try std.testing.expectEqual([3]HwMode{ .cuda, .vulkan, .vaapi }, hwBackendOrder("nvdec", 0x8086, false));
}
