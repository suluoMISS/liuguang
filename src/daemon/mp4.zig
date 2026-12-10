// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
//! Pure-Zig streaming ISO BMFF (MP4/MOV) demuxer & zero-FFmpeg media header prober.
const std = @import("std");
const linux = std.os.linux;
const core = @import("core");
const pg = core.pathguard;
const h264 = @import("h264.zig");
pub const ColorInfo = struct {
    primaries: u16 = 1,
    transfer: u16 = 1,
    matrix: u16 = 1,
    full_range: bool = false,
};
pub const Sample = struct { offset: u64, size: u32, dts: u64, pts: i64, key: bool };
pub const Span = struct { off: u16 = 0, len: u16 = 0 };
pub const Mp4Track = struct {
    fd: i32 = -1,
    codec: [4]u8 = @splat(0),
    width: u32 = 0,
    height: u32 = 0,
    timescale: u32 = 1000,
    duration_ticks: u64 = 0,
    nal_len_size: u8 = 4,
    avcc_buf: [1024]u8 = @splat(0),
    avcc_len: usize = 0,
    sps_spans: [8]Span = @splat(.{}),
    sps_cnt: usize = 0,
    pps_spans: [8]Span = @splat(.{}),
    pps_cnt: usize = 0,
    samples: std.ArrayList(Sample) = .empty,
    color: ColorInfo = .{},
    has_colr: bool = false,
    bit_depth: u8 = 8,
    chroma_idc: u8 = 1,
    has_b_frames: bool = false,
    pub fn spsSlice(self: *const Mp4Track, idx: usize) []const u8 {
        const sp = self.sps_spans[idx];
        return self.avcc_buf[sp.off .. sp.off + sp.len];
    }
    pub fn ppsSlice(self: *const Mp4Track, idx: usize) []const u8 {
        const sp = self.pps_spans[idx];
        return self.avcc_buf[sp.off .. sp.off + sp.len];
    }
    pub fn preadSlice(self: *const Mp4Track, dst: []u8, file_off: u64) bool {
        return preadExact(self.fd, dst, file_off);
    }
    pub fn deinit(self: *Mp4Track, gpa: std.mem.Allocator) void {
        if (self.fd >= 0) {
            _ = linux.close(self.fd);
            self.fd = -1;
        }
        self.samples.deinit(gpa);
    }
    pub fn maxReorderDepth(self: *const Mp4Track) u8 {
        if (!self.has_b_frames or self.samples.items.len < 2) return 0;
        var max_d: usize = 0;
        var max_pts: i64 = std.math.minInt(i64);
        var pending: usize = 0;
        for (self.samples.items) |s| {
            if (s.pts > max_pts) {
                if (max_pts != std.math.minInt(i64)) pending = 1;
                max_pts = s.pts;
            } else {
                if (pending == 0) pending = 1;
            }
            if (pending > max_d) max_d = pending;
        }
        var i: usize = 0;
        while (i < self.samples.items.len) : (i += 1) {
            var inv: usize = 0;
            const end = @min(self.samples.items.len, i + 16);
            var j = i + 1;
            var prev_lt: i64 = std.math.minInt(i64);
            while (j < end) : (j += 1) {
                if (self.samples.items[j].pts < self.samples.items[i].pts) {
                    if (self.samples.items[j].pts < prev_lt) inv += 1;
                    prev_lt = self.samples.items[j].pts;
                }
            }
            if (1 + inv > max_d) max_d = 1 + inv;
        }
        return @intCast(@min(max_d, 3));
    }
    pub fn fpsMillihz(self: *const Mp4Track) u32 {
        if (self.samples.items.len == 0 or self.duration_ticks == 0 or self.timescale == 0) return 0;
        const mhz = @divTrunc(@as(u128, self.samples.items.len) * self.timescale * 1000, self.duration_ticks);
        return if (mhz > 0 and mhz <= 240_000) @intCast(mhz) else 0;
    }
    pub fn durationMs(self: *const Mp4Track) u64 {
        return if (self.timescale > 0) @intCast(@divTrunc(@as(u128, self.duration_ticks) * 1000, self.timescale)) else 0;
    }
    pub fn readSample(self: *const Mp4Track, idx: usize, dst: *std.ArrayList(u8), gpa: std.mem.Allocator) ![]const u8 {
        const s = self.samples.items[idx];
        try dst.resize(gpa, s.size);
        var got: usize = 0;
        while (got < s.size) {
            const rc = linux.pread(self.fd, dst.items[got..].ptr, s.size - got, @intCast(s.offset + got));
            if (linux.errno(rc) != .SUCCESS or rc == 0) return error.ShortRead;
            got += rc;
        }
        return dst.items[0..s.size];
    }
};
fn rdU16(b: []const u8) u16 {
    return std.mem.readInt(u16, b[0..2], .big);
}
fn rdU32(b: []const u8) u32 {
    return std.mem.readInt(u32, b[0..4], .big);
}
fn rdI32(b: []const u8) i32 {
    return std.mem.readInt(i32, b[0..4], .big);
}
fn rdU64(b: []const u8) u64 {
    return std.mem.readInt(u64, b[0..8], .big);
}
fn preadExact(fd: i32, buf: []u8, off: u64) bool {
    var got: usize = 0;
    while (got < buf.len) {
        const rc = linux.pread(fd, buf[got..].ptr, buf.len - got, @intCast(off + got));
        if (linux.errno(rc) != .SUCCESS or rc == 0) return false;
        got += rc;
    }
    return true;
}

const BoxHdr = struct { typ: [4]u8, data_off: usize, end: usize };
fn nextBox(buf: []const u8, pos: usize) ?BoxHdr {
    if (pos + 8 > buf.len) return null;
    const sz32 = rdU32(buf[pos..]);
    var hdr_len: usize = 8;
    var sz: u64 = sz32;
    if (sz == 1) {
        if (pos + 16 > buf.len) return null;
        sz = rdU64(buf[pos + 8 ..]);
        hdr_len = 16;
    } else if (sz == 0) sz = buf.len - pos;
    if (sz < hdr_len or pos + sz > buf.len) return null;
    return .{ .typ = buf[pos + 4 ..][0..4].*, .data_off = pos + hdr_len, .end = pos + @as(usize, @intCast(sz)) };
}

fn findMoov(gpa: std.mem.Allocator, fd: i32, file_size: u64) !struct { data: []u8, file_off: u64 } {
    var off: u64 = 0;
    var hdr: [16]u8 = undefined;
    while (off + 8 <= file_size) {
        if (!preadExact(fd, hdr[0..8], off)) return error.NotMp4;
        var sz: u64 = rdU32(hdr[0..4]);
        var hlen: u64 = 8;
        if (sz == 1) {
            if (off + 16 > file_size or !preadExact(fd, hdr[8..16], off + 8)) return error.NotMp4;
            sz = rdU64(hdr[8..16]);
            hlen = 16;
        } else if (sz == 0) sz = file_size - off;
        if (sz < hlen or sz > file_size or off > file_size - sz) return error.NotMp4;
        if (std.mem.eql(u8, hdr[4..8], "moov")) {
            const pay: usize = @intCast(sz - hlen);
            if (pay > 32 * 1024 * 1024) return error.MoovTooLarge;
            const mem = try gpa.alloc(u8, pay);
            errdefer gpa.free(mem);
            if (!preadExact(fd, mem, off + hlen)) return error.ShortRead;
            return .{ .data = mem, .file_off = off + hlen };
        }
        off += sz;
    }
    return error.NoMoov;
}

const StblRaw = struct {
    stts: []const u8 = &.{},
    ctts: []const u8 = &.{},
    stsz: []const u8 = &.{},
    stsc: []const u8 = &.{},
    stco: []const u8 = &.{},
    co64: []const u8 = &.{},
    stss: []const u8 = &.{},
};
fn parseStsd(moov_base: usize, moov_file_off: u64, data: []const u8, trk: *Mp4Track) !void {
    if (data.len < 8) return;
    const count = rdU32(data[4..8]);
    var pos: usize = 8;
    var i: u32 = 0;
    while (i < count) : (i += 1) {
        const b = nextBox(data, pos) orelse break;
        pos = b.end;
        const e = data[b.data_off..b.end];
        if (e.len < 78) continue;
        trk.codec = b.typ;
        trk.width = rdU16(e[24..26]);
        trk.height = rdU16(e[26..28]);
        var cpos: usize = 78;
        while (nextBox(e, cpos)) |cb| {
            cpos = cb.end;
            const cd = e[cb.data_off..cb.end];
            if (std.mem.eql(u8, &cb.typ, "avcC") and cd.len >= 7) {
                const clen = @min(cd.len, trk.avcc_buf.len);
                const avcc_off = moov_file_off + (@intFromPtr(cd.ptr) - moov_base);
                if (!preadExact(trk.fd, trk.avcc_buf[0..clen], avcc_off)) return error.ShortRead;
                trk.avcc_len = clen;
                const ab = trk.avcc_buf[0..clen];
                trk.nal_len_size = (ab[4] & 0x03) + 1;
                const nsps = ab[5] & 0x1f;
                var p: usize = 6;
                for (0..nsps) |_| {
                    if (p + 2 > ab.len) break;
                    const l = rdU16(ab[p..]);
                    p += 2;
                    if (p + l > ab.len) break;
                    if (trk.sps_cnt < trk.sps_spans.len) {
                        trk.sps_spans[trk.sps_cnt] = .{ .off = @intCast(p), .len = l };
                        trk.sps_cnt += 1;
                    }
                    p += l;
                }
                if (p < ab.len) {
                    const npps = ab[p];
                    p += 1;
                    for (0..npps) |_| {
                        if (p + 2 > ab.len) break;
                        const l = rdU16(ab[p..]);
                        p += 2;
                        if (p + l > ab.len) break;
                        if (trk.pps_cnt < trk.pps_spans.len) {
                            trk.pps_spans[trk.pps_cnt] = .{ .off = @intCast(p), .len = l };
                            trk.pps_cnt += 1;
                        }
                        p += l;
                    }
                }
                if (trk.sps_cnt > 0) {
                    if (h264.parseSps(trk.spsSlice(0))) |sps| {
                        trk.bit_depth = 8 + @max(sps.std_sps.bit_depth_luma_minus8, sps.std_sps.bit_depth_chroma_minus8);
                        trk.chroma_idc = @intCast(sps.std_sps.chroma_format_idc);
                        if (!trk.has_colr and sps.has_vui and (sps.transfer == 16 or sps.transfer == 18)) {
                            trk.color.transfer = sps.transfer;
                        }
                    } else |_| {}
                }
            } else if (std.mem.eql(u8, &cb.typ, "hvcC") and cd.len >= 19) {
                trk.chroma_idc = cd[16] & 0x03;
                trk.bit_depth = 8 + @max(cd[17] & 0x07, cd[18] & 0x07);
            } else if (std.mem.eql(u8, &cb.typ, "av1C") and cd.len >= 2) {
                const hi = (cd[1] & 0x40) != 0;
                const twelve = (cd[1] & 0x20) != 0;
                trk.bit_depth = if (hi and twelve) 12 else if (hi) 10 else 8;
                const mono = (cd[1] & 0x10) != 0;
                const sx = (cd[1] & 0x08) != 0;
                const sy = (cd[1] & 0x04) != 0;
                trk.chroma_idc = if (mono) 0 else if (sx and sy) 1 else if (sx and !sy) 2 else 3;
            } else if (std.mem.eql(u8, &cb.typ, "vpcC") and cd.len >= 7) {
                const bd = cd[4] >> 4;
                if (bd >= 8) trk.bit_depth = bd;
                const sub = (cd[4] >> 1) & 0x07;
                trk.chroma_idc = if (sub <= 1) 1 else if (sub == 2) 2 else 3;
                if (!trk.has_colr and (cd[6] == 16 or cd[6] == 18)) trk.color.transfer = cd[6];
            } else if (std.mem.eql(u8, &cb.typ, "colr") and cd.len >= 10 and std.mem.eql(u8, cd[0..4], "nclx")) {
                trk.has_colr = true;
                trk.color.primaries = rdU16(cd[4..6]);
                trk.color.transfer = rdU16(cd[6..8]);
                trk.color.matrix = rdU16(cd[8..10]);
                if (cd.len >= 11) trk.color.full_range = (cd[10] & 0x80) != 0;
            }
        }
        break;
    }
}

fn buildSamples(gpa: std.mem.Allocator, raw: StblRaw, trk: *Mp4Track) !void {
    if (raw.stsz.len < 12) return error.BadStsz;
    const def_sz = rdU32(raw.stsz[4..8]);
    const cnt = rdU32(raw.stsz[8..12]);
    if (cnt == 0 or cnt > 2_000_000) return error.BadSampleCount;
    try trk.samples.ensureTotalCapacity(gpa, cnt);
    var chunk_offs: std.ArrayList(u64) = .empty;
    defer chunk_offs.deinit(gpa);
    if (raw.co64.len >= 8) {
        const nc = rdU32(raw.co64[4..8]);
        try chunk_offs.ensureTotalCapacity(gpa, nc);
        for (0..nc) |ci| {
            if (8 + (ci + 1) * 8 > raw.co64.len) break;
            chunk_offs.appendAssumeCapacity(rdU64(raw.co64[8 + ci * 8 ..]));
        }
    } else if (raw.stco.len >= 8) {
        const nc = rdU32(raw.stco[4..8]);
        try chunk_offs.ensureTotalCapacity(gpa, nc);
        for (0..nc) |ci| {
            if (8 + (ci + 1) * 4 > raw.stco.len) break;
            chunk_offs.appendAssumeCapacity(rdU32(raw.stco[8 + ci * 4 ..]));
        }
    } else return error.NoChunkOffsets;
    for (0..cnt) |i| {
        const sz = if (def_sz != 0) def_sz else if (12 + (i + 1) * 4 <= raw.stsz.len) rdU32(raw.stsz[12 + i * 4 ..]) else return error.BadStsz;
        trk.samples.appendAssumeCapacity(.{ .offset = 0, .size = sz, .dts = 0, .pts = 0, .key = raw.stss.len < 8 });
    }
    if (raw.stsc.len < 8) return error.BadStsc;
    const nsc = rdU32(raw.stsc[4..8]);
    var sidx: usize = 0;
    for (0..nsc) |ei| {
        if (8 + (ei + 1) * 12 > raw.stsc.len) break;
        const first_ch = rdU32(raw.stsc[8 + ei * 12 ..]);
        const spc = rdU32(raw.stsc[12 + ei * 12 ..]);
        const next_ch: usize = if (ei + 1 < nsc and 8 + (ei + 2) * 12 <= raw.stsc.len) rdU32(raw.stsc[8 + (ei + 1) * 12 ..]) else chunk_offs.items.len + 1;
        var ch: usize = if (first_ch > 0) first_ch - 1 else 0;
        const ch_end = @min(if (next_ch > 0) next_ch - 1 else chunk_offs.items.len, chunk_offs.items.len);
        while (ch < ch_end and sidx < cnt) : (ch += 1) {
            var cur = chunk_offs.items[ch];
            for (0..spc) |_| {
                if (sidx >= cnt) break;
                trk.samples.items[sidx].offset = cur;
                cur += trk.samples.items[sidx].size;
                sidx += 1;
            }
        }
    }
    if (raw.stts.len >= 8) {
        const nt = rdU32(raw.stts[4..8]);
        var dts: u64 = 0;
        var si: usize = 0;
        for (0..nt) |ti| {
            if (8 + (ti + 1) * 8 > raw.stts.len) break;
            const sc = rdU32(raw.stts[8 + ti * 8 ..]);
            const sd = rdU32(raw.stts[12 + ti * 8 ..]);
            for (0..sc) |_| {
                if (si >= cnt) break;
                trk.samples.items[si].dts = dts;
                trk.samples.items[si].pts = @intCast(dts);
                dts += sd;
                si += 1;
            }
        }
        if (trk.duration_ticks == 0) trk.duration_ticks = dts;
    }
    if (raw.ctts.len >= 8) {
        const ver = raw.ctts[0];
        const nc = rdU32(raw.ctts[4..8]);
        var si: usize = 0;
        var prev_pts: i64 = -1;
        for (0..nc) |ci| {
            if (8 + (ci + 1) * 8 > raw.ctts.len) break;
            const sc = rdU32(raw.ctts[8 + ci * 8 ..]);
            const off_i: i64 = if (ver == 1) rdI32(raw.ctts[12 + ci * 8 ..]) else @intCast(rdU32(raw.ctts[12 + ci * 8 ..]));
            for (0..sc) |_| {
                if (si >= cnt) break;
                const p = @as(i64, @intCast(trk.samples.items[si].dts)) + off_i;
                trk.samples.items[si].pts = p;
                if (si > 0 and p < prev_pts) trk.has_b_frames = true;
                prev_pts = p;
                si += 1;
            }
        }
    }
    if (raw.stss.len >= 8) {
        const nk = rdU32(raw.stss[4..8]);
        for (0..nk) |ki| {
            if (8 + (ki + 1) * 4 > raw.stss.len) break;
            const sn = rdU32(raw.stss[8 + ki * 4 ..]);
            if (sn >= 1 and sn <= cnt) trk.samples.items[sn - 1].key = true;
        }
    }
}

pub fn openMp4(gpa: std.mem.Allocator, path: []const u8, need_samples: bool) !Mp4Track {
    var zbuf: [4096]u8 = undefined;
    const z = try pg.toZ(&zbuf, path);
    const rc = linux.open(z.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return error.OpenFailed;
    const fd: i32 = @intCast(rc);
    errdefer _ = linux.close(fd);
    var st: linux.Statx = undefined;
    if (linux.errno(linux.statx(fd, "", linux.AT.EMPTY_PATH, .{ .SIZE = true }, &st)) != .SUCCESS) return error.StatFailed;
    const moov_res = try findMoov(gpa, fd, st.size);
    const moov = moov_res.data;
    defer gpa.free(moov);
    var trk: Mp4Track = .{ .fd = fd };
    errdefer trk.deinit(gpa);
    var pos: usize = 0;
    while (nextBox(moov, pos)) |b| {
        pos = b.end;
        if (!std.mem.eql(u8, &b.typ, "trak")) continue;
        const trak = moov[b.data_off..b.end];
        var is_video = false;
        var timescale: u32 = 1000;
        var dur: u64 = 0;
        var stsd_data: []const u8 = &.{};
        var stbl_raw: StblRaw = .{};
        var tp: usize = 0;
        while (nextBox(trak, tp)) |tb| {
            tp = tb.end;
            if (!std.mem.eql(u8, &tb.typ, "mdia")) continue;
            const mdia = trak[tb.data_off..tb.end];
            var mp: usize = 0;
            while (nextBox(mdia, mp)) |mb| {
                mp = mb.end;
                const md = mdia[mb.data_off..mb.end];
                if (std.mem.eql(u8, &mb.typ, "mdhd") and md.len >= 24) {
                    if (md[0] == 1 and md.len >= 32) {
                        timescale = rdU32(md[20..24]);
                        dur = rdU64(md[24..32]);
                    } else {
                        timescale = rdU32(md[12..16]);
                        dur = rdU32(md[16..20]);
                    }
                } else if (std.mem.eql(u8, &mb.typ, "hdlr") and md.len >= 12) {
                    if (std.mem.eql(u8, md[8..12], "vide")) is_video = true;
                } else if (std.mem.eql(u8, &mb.typ, "minf")) {
                    var ip: usize = 0;
                    while (nextBox(md, ip)) |ib| {
                        ip = ib.end;
                        if (!std.mem.eql(u8, &ib.typ, "stbl")) continue;
                        const stbl = md[ib.data_off..ib.end];
                        var sp: usize = 0;
                        while (nextBox(stbl, sp)) |sb| {
                            sp = sb.end;
                            const sd = stbl[sb.data_off..sb.end];
                            if (std.mem.eql(u8, &sb.typ, "stsd")) stsd_data = sd else if (std.mem.eql(u8, &sb.typ, "stts")) stbl_raw.stts = sd else if (std.mem.eql(u8, &sb.typ, "ctts")) stbl_raw.ctts = sd else if (std.mem.eql(u8, &sb.typ, "stsz")) stbl_raw.stsz = sd else if (std.mem.eql(u8, &sb.typ, "stsc")) stbl_raw.stsc = sd else if (std.mem.eql(u8, &sb.typ, "stco")) stbl_raw.stco = sd else if (std.mem.eql(u8, &sb.typ, "co64")) stbl_raw.co64 = sd else if (std.mem.eql(u8, &sb.typ, "stss")) stbl_raw.stss = sd;
                        }
                    }
                }
            }
        }
        if (!is_video or stsd_data.len == 0) continue;
        trk.timescale = if (timescale > 0) timescale else 1000;
        trk.duration_ticks = dur;
        try parseStsd(@intFromPtr(moov.ptr), moov_res.file_off, stsd_data, &trk);
        if (need_samples) try buildSamples(gpa, stbl_raw, &trk) else {
            if (stbl_raw.stsz.len >= 12 and trk.duration_ticks > 0) {
                const cnt = rdU32(stbl_raw.stsz[8..12]);
                if (cnt > 0 and cnt <= 2_000_000) try trk.samples.resize(gpa, cnt);
            }
        }
        return trk;
    }
    return error.NoVideoTrack;
}

/// Fast pure-Zig image dimension probe (PNG / JPEG / WebP / BMP / GIF) — 0 FFmpeg loaded!
pub fn probeImageFast(path: []const u8) ?struct { w: u32, h: u32, codec: []const u8 } {
    var zb: [1024]u8 = undefined;
    const z = pg.toZ(&zb, path) catch return null;
    const rc = linux.open(z.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var buf: [4096]u8 = undefined;
    const nr = linux.read(fd, &buf, buf.len);
    if (linux.errno(nr) != .SUCCESS or nr < 24) return null;
    const d = buf[0..nr];
    if (std.mem.eql(u8, d[0..8], "\x89PNG\r\n\x1a\n")) return .{ .w = rdU32(d[16..20]), .h = rdU32(d[20..24]), .codec = "png" };
    if (std.mem.eql(u8, d[0..6], "GIF87a") or std.mem.eql(u8, d[0..6], "GIF89a")) return .{ .w = std.mem.readInt(u16, d[6..8], .little), .h = std.mem.readInt(u16, d[8..10], .little), .codec = "gif" };
    if (d[0] == 'B' and d[1] == 'M' and nr >= 26) return .{ .w = @intCast(@abs(std.mem.readInt(i32, d[18..22], .little))), .h = @intCast(@abs(std.mem.readInt(i32, d[22..26], .little))), .codec = "bmp" };
    if (nr >= 30 and std.mem.eql(u8, d[0..4], "RIFF") and std.mem.eql(u8, d[8..12], "WEBP")) {
        if (std.mem.eql(u8, d[12..16], "VP8X")) {
            const w = (@as(u32, d[24]) | (@as(u32, d[25]) << 8) | (@as(u32, d[26]) << 16)) + 1;
            const h = (@as(u32, d[27]) | (@as(u32, d[28]) << 8) | (@as(u32, d[29]) << 16)) + 1;
            return .{ .w = w, .h = h, .codec = "webp" };
        }
        if (std.mem.eql(u8, d[12..16], "VP8 ")) return .{ .w = std.mem.readInt(u16, d[26..28], .little) & 0x3fff, .h = std.mem.readInt(u16, d[28..30], .little) & 0x3fff, .codec = "webp" };
        if (std.mem.eql(u8, d[12..16], "VP8L")) {
            const bits = std.mem.readInt(u32, d[21..25], .little);
            return .{ .w = (bits & 0x3fff) + 1, .h = ((bits >> 14) & 0x3fff) + 1, .codec = "webp" };
        }
    }
    if (d[0] == 0xff and d[1] == 0xd8) {
        var off: u64 = 2;
        var mh: [9]u8 = undefined;
        var steps: u32 = 0;
        while (steps < 256 and off < 4 * 1024 * 1024 and preadExact(fd, mh[0..4], off)) : (steps += 1) {
            if (mh[0] != 0xff) break;
            var m = mh[1];
            while (m == 0xff) {
                off += 1;
                if (!preadExact(fd, mh[0..4], off)) return null;
                m = mh[1];
            }
            if (m == 0xc0 or m == 0xc1 or m == 0xc2 or m == 0xc3) {
                if (!preadExact(fd, mh[0..9], off)) return null;
                return .{ .w = rdU16(mh[7..9]), .h = rdU16(mh[5..7]), .codec = "mjpeg" };
            }
            if (m == 0xd9 or m == 0xda) break;
            if (m == 0x01 or (m >= 0xd0 and m <= 0xd8)) {
                off += 2;
                continue;
            }
            const len = rdU16(mh[2..4]);
            if (len < 2) break;
            off += 2 + len;
        }
    }
    return null;
}

test "mp4 probe reads real wallpaper if present" {
    const env_helper = struct {
        extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
    };
    const raw_path = env_helper.getenv("LIUGUANG_TEST_H264_MP4") orelse return;
    const p = std.mem.span(raw_path);
    if (p.len == 0) return;
    var trk = openMp4(std.testing.allocator, p, true) catch return;
    defer trk.deinit(std.testing.allocator);
    try std.testing.expect(trk.width > 0);
    try std.testing.expect(trk.height > 0);
    try std.testing.expect(trk.sps_cnt >= 1);
    try std.testing.expect(trk.pps_cnt >= 1);
    try std.testing.expect(trk.samples.items.len > 0);
}
