// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const webp = @import("webp.zig");
const svg = @import("svg.zig");

const Allocator = std.mem.Allocator;

pub const Image = struct {
    width: u32,
    height: u32,
    rgba: []u8,
};

pub const Frame = struct {
    width: u32,
    height: u32,
    delay_ms: u32,
    rgba: []u8,
};

pub const Format = enum {
    png,
    jpeg,
    gif,
    ico,
    webp,
    svg,
    unknown,
};

pub const ApngInfo = struct {
    num_frames: u32,
    num_plays: u32,
    has_fdat: bool,
    total_duration_ms: u64,
    delays_ms: [64]u32,
    delay_count: usize,
};

pub const SvgDoc = svg.SvgDoc;
pub const PngDecodeFn = *const fn (gpa: Allocator, bytes: []const u8) anyerror!Image;

pub fn freeFrames(gpa: Allocator, frames: []Frame) void {
    for (frames) |f| gpa.free(f.rgba);
    gpa.free(frames);
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0 or needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
    }
    return false;
}

pub fn detectFormat(bytes: []const u8) Format {
    if (bytes.len >= 4 and std.mem.startsWith(u8, bytes, "\x89PNG")) return .png;
    if (bytes.len >= 3 and std.mem.startsWith(u8, bytes, "\xff\xd8\xff")) return .jpeg;
    if (bytes.len >= 6 and (std.mem.startsWith(u8, bytes, "GIF87a") or
        std.mem.startsWith(u8, bytes, "GIF89a")))
    {
        return .gif;
    }
    if (bytes.len >= 6 and bytes[0] == 0 and bytes[1] == 0 and bytes[2] == 1 and bytes[3] == 0) {
        if (std.mem.readInt(u16, bytes[4..6], .little) > 0) return .ico;
    }
    if (bytes.len >= 12 and std.mem.eql(u8, bytes[0..4], "RIFF") and
        std.mem.eql(u8, bytes[8..12], "WEBP"))
    {
        return .webp;
    }
    var s = bytes;
    if (std.mem.startsWith(u8, s, "\xef\xbb\xbf")) s = s[3..];
    s = std.mem.trimStart(u8, s, " \t\r\n");
    if (s.len >= 4) {
        if (std.ascii.startsWithIgnoreCase(s, "<svg")) return .svg;
        if (std.ascii.startsWithIgnoreCase(s, "<?xml") or
            std.ascii.startsWithIgnoreCase(s, "<!doctype svg"))
        {
            const probe = s[0..@min(s.len, 1024)];
            if (containsIgnoreCase(probe, "<svg")) return .svg;
        }
    }
    return .unknown;
}

pub fn decodeApngInfo(bytes: []const u8) ?ApngInfo {
    if (bytes.len < 8 or !std.mem.eql(u8, bytes[0..8], "\x89PNG\r\n\x1a\n")) return null;
    var pos: usize = 8;
    var found_actl = false;
    var info: ApngInfo = .{
        .num_frames = 0,
        .num_plays = 0,
        .has_fdat = false,
        .total_duration_ms = 0,
        .delays_ms = @splat(0),
        .delay_count = 0,
    };
    while (pos + 12 <= bytes.len) {
        const len = std.mem.readInt(u32, bytes[pos..][0..4], .big);
        const tag = bytes[pos + 4 .. pos + 8];
        const data_start = pos + 8;
        const data_end = data_start + len;
        if (data_end + 4 > bytes.len) break;
        const data = bytes[data_start..data_end];
        if (std.mem.eql(u8, tag, "acTL") and data.len >= 8) {
            found_actl = true;
            info.num_frames = std.mem.readInt(u32, data[0..4], .big);
            info.num_plays = std.mem.readInt(u32, data[4..8], .big);
        } else if (std.mem.eql(u8, tag, "fcTL") and data.len >= 26) {
            const num = std.mem.readInt(u16, data[20..22], .big);
            const raw_den = std.mem.readInt(u16, data[22..24], .big);
            const den: u32 = if (raw_den == 0) 100 else raw_den;
            const ms: u32 = (@as(u32, num) * 1000) / den;
            info.total_duration_ms += ms;
            if (info.delay_count < info.delays_ms.len) {
                info.delays_ms[info.delay_count] = ms;
                info.delay_count += 1;
            }
        } else if (std.mem.eql(u8, tag, "fdAT")) {
            info.has_fdat = true;
        } else if (std.mem.eql(u8, tag, "IEND")) {
            break;
        }
        pos = data_end + 4;
    }
    return if (found_actl) info else null;
}

pub fn decodeIco(gpa: Allocator, bytes: []const u8) !Image {
    return decodeIcoWithPng(gpa, bytes, null);
}

pub fn decodeIcoWithPng(gpa: Allocator, bytes: []const u8, png_cb: ?PngDecodeFn) !Image {
    if (bytes.len < 6) return error.InvalidIco;
    const reserved = std.mem.readInt(u16, bytes[0..2], .little);
    const kind = std.mem.readInt(u16, bytes[2..4], .little);
    const count = std.mem.readInt(u16, bytes[4..6], .little);
    if (reserved != 0 or kind != 1 or count == 0) return error.InvalidIco;
    if (6 + @as(usize, count) * 16 > bytes.len) return error.InvalidIco;

    var best_idx: ?usize = null;
    var best_score: u64 = 0;
    var best_bmp_idx: ?usize = null;
    var best_bmp_score: u64 = 0;

    for (0..count) |i| {
        const e = bytes[6 + i * 16 ..][0..16];
        const w: u32 = if (e[0] == 0) 256 else e[0];
        const h: u32 = if (e[1] == 0) 256 else e[1];
        const bpp: u32 = std.mem.readInt(u16, e[6..8], .little);
        const size: usize = std.mem.readInt(u32, e[8..12], .little);
        const off: usize = std.mem.readInt(u32, e[12..16], .little);
        if (size == 0 or off + size > bytes.len) continue;
        const score = ((@as(u64, w) * @as(u64, h)) << 16) | bpp;
        const entry_bytes = bytes[off .. off + size];
        const is_png = std.mem.startsWith(u8, entry_bytes, "\x89PNG");
        if (score >= best_score) {
            best_score = score;
            best_idx = i;
        }
        if (!is_png and score >= best_bmp_score) {
            best_bmp_score = score;
            best_bmp_idx = i;
        }
    }

    const pick = blk: {
        const top = best_idx orelse return error.InvalidIco;
        const e = bytes[6 + top * 16 ..][0..16];
        const size: usize = std.mem.readInt(u32, e[8..12], .little);
        const off: usize = std.mem.readInt(u32, e[12..16], .little);
        if (std.mem.startsWith(u8, bytes[off .. off + size], "\x89PNG") and png_cb == null) {
            break :blk best_bmp_idx orelse top;
        }
        break :blk top;
    };

    const e = bytes[6 + pick * 16 ..][0..16];
    const dir_w: u32 = if (e[0] == 0) 256 else e[0];
    const dir_h: u32 = if (e[1] == 0) 256 else e[1];
    const size: usize = std.mem.readInt(u32, e[8..12], .little);
    const off: usize = std.mem.readInt(u32, e[12..16], .little);
    const data = bytes[off .. off + size];
    if (std.mem.startsWith(u8, data, "\x89PNG")) {
        const cb = png_cb orelse return error.UnsupportedIcoPng;
        return cb(gpa, data);
    }
    return decodeIcoDib(gpa, data, dir_w, dir_h);
}

fn decodeIcoDib(gpa: Allocator, data: []const u8, dir_w: u32, dir_h: u32) !Image {
    if (data.len < 40) return error.InvalidIco;
    const hdr_size = std.mem.readInt(u32, data[0..4], .little);
    if (hdr_size < 40 or hdr_size > data.len) return error.InvalidIco;
    const raw_w = std.mem.readInt(i32, data[4..8], .little);
    const raw_h = std.mem.readInt(i32, data[8..12], .little);
    const bpp = std.mem.readInt(u16, data[14..16], .little);
    const comp = std.mem.readInt(u32, data[16..20], .little);
    const clr_used = std.mem.readInt(u32, data[32..36], .little);
    if (comp != 0) return error.UnsupportedIcoFormat;
    const w: u32 = if (raw_w > 0) @intCast(raw_w) else dir_w;
    const top_down = raw_h < 0;
    const abs_h: u32 = @intCast(if (raw_h < 0) -raw_h else raw_h);
    const h: u32 = if (abs_h >= 2) abs_h / 2 else dir_h;
    if (w == 0 or h == 0 or w > 4096 or h > 4096) return error.InvalidIco;

    const palette_entries: usize = if (bpp <= 8)
        (if (clr_used > 0) clr_used else @as(usize, 1) << @intCast(bpp))
    else
        0;
    const palette_off: usize = hdr_size;
    const xor_off = palette_off + palette_entries * 4;
    const xor_stride: usize = ((@as(usize, w) * bpp + 31) / 32) * 4;
    const xor_size = xor_stride * h;
    if (xor_off + xor_size > data.len) return error.InvalidIco;
    const and_off = xor_off + xor_size;
    const and_stride: usize = ((@as(usize, w) + 31) / 32) * 4;
    const has_and = and_off + and_stride * h <= data.len;

    const rgba = try gpa.alloc(u8, @as(usize, w) * h * 4);
    errdefer gpa.free(rgba);

    var any_alpha = false;
    for (0..h) |y| {
        const src_y = if (top_down) y else h - 1 - y;
        const row = data[xor_off + src_y * xor_stride ..][0..xor_stride];
        for (0..w) |x| {
            const out = rgba[(y * w + x) * 4 ..][0..4];
            switch (bpp) {
                32 => {
                    const p = row[x * 4 ..][0..4];
                    out.* = .{ p[2], p[1], p[0], p[3] };
                    if (p[3] != 0) any_alpha = true;
                },
                24 => {
                    const p = row[x * 3 ..][0..3];
                    out.* = .{ p[2], p[1], p[0], 255 };
                },
                8 => {
                    const idx: usize = row[x];
                    if (idx < palette_entries) {
                        const p = data[palette_off + idx * 4 ..][0..4];
                        out.* = .{ p[2], p[1], p[0], 255 };
                    } else out.* = .{ 0, 0, 0, 255 };
                },
                4 => {
                    const byte = row[x >> 1];
                    const idx: usize = if ((x & 1) == 0) (byte >> 4) else (byte & 0xf);
                    if (idx < palette_entries) {
                        const p = data[palette_off + idx * 4 ..][0..4];
                        out.* = .{ p[2], p[1], p[0], 255 };
                    } else out.* = .{ 0, 0, 0, 255 };
                },
                1 => {
                    const bit = (row[x >> 3] >> @intCast(7 - (x & 7))) & 1;
                    if (bit < palette_entries) {
                        const p = data[palette_off + @as(usize, bit) * 4 ..][0..4];
                        out.* = .{ p[2], p[1], p[0], 255 };
                    } else out.* = .{ 0, 0, 0, 255 };
                },
                else => return error.UnsupportedIcoFormat,
            }
        }
    }

    if (has_and and (bpp != 32 or !any_alpha)) {
        for (0..h) |y| {
            const src_y = if (top_down) y else h - 1 - y;
            const mask_row = data[and_off + src_y * and_stride ..][0..and_stride];
            for (0..w) |x| {
                const masked = ((mask_row[x >> 3] >> @intCast(7 - (x & 7))) & 1) != 0;
                rgba[(y * w + x) * 4 + 3] = if (masked) 0 else 255;
            }
        }
    }
    return .{ .width = w, .height = h, .rgba = rgba };
}

fn gifSkipSubBlocks(bytes: []const u8, pos: *usize) !void {
    while (pos.* < bytes.len) {
        const len = bytes[pos.*];
        pos.* += 1;
        if (len == 0) return;
        if (pos.* + len > bytes.len) return error.InvalidGif;
        pos.* += len;
    }
    return error.InvalidGif;
}

const SubBlockReader = struct {
    bytes: []const u8,
    pos: usize,
    rem: usize = 0,
    done: bool = false,
    buf: u32 = 0,
    bits: u5 = 0,

    fn nextByte(r: *SubBlockReader) ?u8 {
        if (r.done) return null;
        while (r.rem == 0) {
            if (r.pos >= r.bytes.len) {
                r.done = true;
                return null;
            }
            const sz = r.bytes[r.pos];
            r.pos += 1;
            if (sz == 0) {
                r.done = true;
                return null;
            }
            if (r.pos + sz > r.bytes.len) {
                r.done = true;
                return null;
            }
            r.rem = sz;
        }
        const b = r.bytes[r.pos];
        r.pos += 1;
        r.rem -= 1;
        return b;
    }

    fn readCode(r: *SubBlockReader, width: u5) ?u16 {
        while (r.bits < width) {
            const b = r.nextByte() orelse return null;
            r.buf |= @as(u32, b) << r.bits;
            r.bits += 8;
        }
        const mask = (@as(u32, 1) << width) - 1;
        const val: u16 = @intCast(r.buf & mask);
        r.buf >>= width;
        r.bits -= width;
        return val;
    }

    fn finish(r: *SubBlockReader) void {
        if (!r.done) {
            r.pos += r.rem;
            r.rem = 0;
            while (r.pos < r.bytes.len) {
                const sz = r.bytes[r.pos];
                r.pos += 1;
                if (sz == 0) break;
                r.pos = @min(r.pos + sz, r.bytes.len);
            }
            r.done = true;
        }
    }
};

fn decodeGifLzw(
    gpa: Allocator,
    bytes: []const u8,
    pos: *usize,
    min_code_size: u8,
    out_len: usize,
) ![]u8 {
    if (min_code_size < 2 or min_code_size > 8) return error.InvalidGif;
    const clear_code: u16 = @as(u16, 1) << @intCast(min_code_size);
    const eoi_code: u16 = clear_code + 1;
    var prefix: [4096]u16 = undefined;
    var suffix: [4096]u8 = undefined;
    var stack: [4096]u8 = undefined;
    for (0..clear_code) |i| {
        prefix[i] = 0;
        suffix[i] = @intCast(i);
    }

    const out = try gpa.alloc(u8, out_len);
    errdefer gpa.free(out);
    @memset(out, 0);

    var reader: SubBlockReader = .{ .bytes = bytes, .pos = pos.* };
    var code_size: u5 = @intCast(min_code_size + 1);
    var next_code: u16 = eoi_code + 1;
    var prev_code: ?u16 = null;
    var first_char: u8 = 0;
    var written: usize = 0;

    while (reader.readCode(code_size)) |code| {
        if (code == clear_code) {
            code_size = @intCast(min_code_size + 1);
            next_code = eoi_code + 1;
            prev_code = null;
            continue;
        }
        if (code == eoi_code) break;
        var sp: usize = 0;
        var cur = code;
        if (cur >= next_code) {
            if (cur > next_code or prev_code == null) break;
            stack[sp] = first_char;
            sp += 1;
            cur = prev_code.?;
        }
        while (cur >= clear_code and sp < stack.len) {
            stack[sp] = suffix[cur];
            sp += 1;
            cur = prefix[cur];
        }
        first_char = suffix[cur];
        if (sp < stack.len) {
            stack[sp] = first_char;
            sp += 1;
        }
        while (sp > 0 and written < out_len) {
            sp -= 1;
            out[written] = stack[sp];
            written += 1;
        }
        if (prev_code) |pc| {
            if (next_code < 4096) {
                prefix[next_code] = pc;
                suffix[next_code] = first_char;
                next_code += 1;
                if (next_code == (@as(u16, 1) << @as(u4, @intCast(code_size))) and code_size < 12) {
                    code_size += 1;
                }
            }
        }
        prev_code = code;
        if (written >= out_len) break;
    }
    reader.finish();
    pos.* = reader.pos;
    return out;
}

fn decodeGifInternal(gpa: Allocator, bytes: []const u8, first_only: bool) ![]Frame {
    if (bytes.len < 13) return error.InvalidGif;
    if (!std.mem.eql(u8, bytes[0..6], "GIF87a") and !std.mem.eql(u8, bytes[0..6], "GIF89a")) {
        return error.InvalidGif;
    }
    const screen_w: u32 = std.mem.readInt(u16, bytes[6..8], .little);
    const screen_h: u32 = std.mem.readInt(u16, bytes[8..10], .little);
    if (screen_w == 0 or screen_h == 0 or screen_w > 16384 or screen_h > 16384) {
        return error.InvalidGif;
    }
    const packed_hdr = bytes[10];
    var pos: usize = 13;
    var gct: []const u8 = &.{};
    if ((packed_hdr & 0x80) != 0) {
        const count: usize = @as(usize, 1) << @intCast((packed_hdr & 0x07) + 1);
        const len = count * 3;
        if (pos + len > bytes.len) return error.InvalidGif;
        gct = bytes[pos .. pos + len];
        pos += len;
    }

    const canvas_len = @as(usize, screen_w) * screen_h * 4;
    const canvas = try gpa.alloc(u8, canvas_len);
    defer gpa.free(canvas);
    @memset(canvas, 0);
    var backup: []u8 = &.{};
    defer if (backup.len > 0) gpa.free(backup);

    var frames: std.ArrayList(Frame) = .empty;
    errdefer {
        for (frames.items) |f| gpa.free(f.rgba);
        frames.deinit(gpa);
    }

    var disposal: u8 = 0;
    var has_trans = false;
    var trans_idx: u8 = 0;
    var delay_ms: u32 = 0;

    while (pos < bytes.len) {
        const block = bytes[pos];
        pos += 1;
        if (block == 0x3b) break;
        if (block == 0x21) {
            if (pos >= bytes.len) break;
            const label = bytes[pos];
            pos += 1;
            if (label == 0xf9) {
                if (pos + 6 > bytes.len) return error.InvalidGif;
                const sz = bytes[pos];
                if (sz == 4) {
                    const gce = bytes[pos + 1];
                    disposal = (gce >> 2) & 0x07;
                    has_trans = (gce & 0x01) != 0;
                    const delay_cs = std.mem.readInt(u16, bytes[pos + 2 ..][0..2], .little);
                    delay_ms = @as(u32, delay_cs) * 10;
                    trans_idx = bytes[pos + 4];
                }
                try gifSkipSubBlocks(bytes, &pos);
            } else {
                try gifSkipSubBlocks(bytes, &pos);
            }
            continue;
        }
        if (block != 0x2c) continue;
        if (pos + 9 > bytes.len) return error.InvalidGif;
        const left: u32 = std.mem.readInt(u16, bytes[pos..][0..2], .little);
        const top: u32 = std.mem.readInt(u16, bytes[pos + 2 ..][0..2], .little);
        const img_w: u32 = std.mem.readInt(u16, bytes[pos + 4 ..][0..2], .little);
        const img_h: u32 = std.mem.readInt(u16, bytes[pos + 6 ..][0..2], .little);
        const desc = bytes[pos + 8];
        pos += 9;
        var table = gct;
        if ((desc & 0x80) != 0) {
            const count: usize = @as(usize, 1) << @intCast((desc & 0x07) + 1);
            const len = count * 3;
            if (pos + len > bytes.len) return error.InvalidGif;
            table = bytes[pos .. pos + len];
            pos += len;
        }
        if (pos >= bytes.len) return error.InvalidGif;
        const min_code = bytes[pos];
        pos += 1;
        const indices = try decodeGifLzw(gpa, bytes, &pos, min_code, @as(usize, img_w) * img_h);
        defer gpa.free(indices);

        if (disposal == 3) {
            if (backup.len == 0) backup = try gpa.alloc(u8, canvas_len);
            @memcpy(backup, canvas);
        }

        const interlaced = (desc & 0x40) != 0;
        const pass_starts = [4]u32{ 0, 4, 2, 1 };
        const pass_steps = [4]u32{ 8, 8, 4, 2 };
        var src_row: usize = 0;
        if (interlaced) {
            for (0..4) |p| {
                var ry = pass_starts[p];
                while (ry < img_h) : (ry += pass_steps[p]) {
                    paintGifRow(
                        canvas,
                        screen_w,
                        screen_h,
                        left,
                        top + ry,
                        img_w,
                        indices[src_row * img_w ..][0..img_w],
                        table,
                        has_trans,
                        trans_idx,
                    );
                    src_row += 1;
                }
            }
        } else {
            for (0..img_h) |ry| {
                paintGifRow(
                    canvas,
                    screen_w,
                    screen_h,
                    left,
                    top + @as(u32, @intCast(ry)),
                    img_w,
                    indices[ry * img_w ..][0..img_w],
                    table,
                    has_trans,
                    trans_idx,
                );
            }
        }

        const snap = try gpa.dupe(u8, canvas);
        try frames.append(gpa, .{
            .width = screen_w,
            .height = screen_h,
            .delay_ms = delay_ms,
            .rgba = snap,
        });
        if (first_only) break;

        if (disposal == 2) {
            const x_end = @min(screen_w, left + img_w);
            const y_end = @min(screen_h, top + img_h);
            for (top..y_end) |cy| {
                const start_px = (cy * screen_w + left) * 4;
                const end_px = (cy * screen_w + x_end) * 4;
                if (end_px > start_px) @memset(canvas[start_px..end_px], 0);
            }
        } else if (disposal == 3 and backup.len == canvas.len) {
            @memcpy(canvas, backup);
        }
        disposal = 0;
        has_trans = false;
        trans_idx = 0;
        delay_ms = 0;
    }

    if (frames.items.len == 0) return error.InvalidGif;
    return frames.toOwnedSlice(gpa);
}

fn paintGifRow(
    canvas: []u8,
    screen_w: u32,
    screen_h: u32,
    left: u32,
    cy: u32,
    img_w: u32,
    row: []const u8,
    table: []const u8,
    has_trans: bool,
    trans_idx: u8,
) void {
    if (cy >= screen_h) return;
    const pal_entries = table.len / 3;
    for (0..img_w) |rx| {
        const cx = left + @as(u32, @intCast(rx));
        if (cx >= screen_w) break;
        const idx = row[rx];
        if (has_trans and idx == trans_idx) continue;
        if (idx >= pal_entries) continue;
        const dst = canvas[(cy * screen_w + cx) * 4 ..][0..4];
        const pal = table[@as(usize, idx) * 3 ..][0..3];
        dst.* = .{ pal[0], pal[1], pal[2], 255 };
    }
}

pub fn decodeGif(gpa: Allocator, bytes: []const u8) !Image {
    const frames = try decodeGifInternal(gpa, bytes, true);
    const first = frames[0];
    gpa.free(frames);
    return .{ .width = first.width, .height = first.height, .rgba = first.rgba };
}

pub fn decodeGifFrames(gpa: Allocator, bytes: []const u8) ![]Frame {
    return decodeGifInternal(gpa, bytes, false);
}

pub fn decodeWebpLossless(gpa: Allocator, bytes: []const u8) !Image {
    const img = try webp.decodeLossless(gpa, bytes);
    return .{ .width = img.width, .height = img.height, .rgba = img.rgba };
}

pub fn parseSvg(arena: Allocator, bytes: []const u8) !SvgDoc {
    return svg.parseSvg(arena, bytes);
}

pub fn rasterizeSvg(gpa: Allocator, doc: SvgDoc, width: u32, height: u32) !Image {
    const img = try svg.rasterizeSvg(gpa, doc, width, height);
    return .{ .width = img.width, .height = img.height, .rgba = img.rgba };
}

test "detectFormat recognizes PNG, JPEG, GIF, ICO, WebP, SVG, and unknown" {
    try std.testing.expectEqual(Format.png, detectFormat("\x89PNG\r\n\x1a\n"));
    try std.testing.expectEqual(Format.jpeg, detectFormat("\xff\xd8\xff\xe0"));
    try std.testing.expectEqual(Format.gif, detectFormat("GIF89a......"));
    try std.testing.expectEqual(Format.ico, detectFormat("\x00\x00\x01\x00\x01\x00"));
    try std.testing.expectEqual(Format.webp, detectFormat("RIFF\x10\x00\x00\x00WEBP"));
    try std.testing.expectEqual(Format.svg, detectFormat("  <svg viewBox=\"0 0 10 10\"/>"));
    try std.testing.expectEqual(Format.svg, detectFormat("<?xml version=\"1.0\"?><svg/>"));
    try std.testing.expectEqual(Format.unknown, detectFormat("hello world"));
}

test "decodeIco decodes 32-bit BGRA and 24-bit + AND mask entries and picks largest" {
    const gpa = std.testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    const hdr = [_]u8{ 0, 0, 1, 0, 1, 0 };
    try buf.appendSlice(gpa, &hdr);
    const dib_size: u32 = 40 + 8 * 2 + 4 * 2;
    var entry: [16]u8 = @splat(0);
    entry[0] = 2;
    entry[1] = 2;
    std.mem.writeInt(u16, entry[6..8], 24, .little);
    std.mem.writeInt(u32, entry[8..12], dib_size, .little);
    std.mem.writeInt(u32, entry[12..16], 22, .little);
    try buf.appendSlice(gpa, &entry);
    var bih: [40]u8 = @splat(0);
    std.mem.writeInt(u32, bih[0..4], 40, .little);
    std.mem.writeInt(i32, bih[4..8], 2, .little);
    std.mem.writeInt(i32, bih[8..12], 4, .little);
    std.mem.writeInt(u16, bih[12..14], 1, .little);
    std.mem.writeInt(u16, bih[14..16], 24, .little);
    try buf.appendSlice(gpa, &bih);
    const row_bottom = [_]u8{ 255, 0, 0, 0, 255, 0, 0, 0 };
    const row_top = [_]u8{ 0, 0, 255, 10, 20, 30, 0, 0 };
    try buf.appendSlice(gpa, &row_bottom);
    try buf.appendSlice(gpa, &row_top);
    const and_bottom = [_]u8{ 0x00, 0, 0, 0 };
    const and_top = [_]u8{ 0x40, 0, 0, 0 };
    try buf.appendSlice(gpa, &and_bottom);
    try buf.appendSlice(gpa, &and_top);

    const img = try decodeIco(gpa, buf.items);
    defer gpa.free(img.rgba);
    try std.testing.expectEqual(@as(u32, 2), img.width);
    try std.testing.expectEqual(@as(u32, 2), img.height);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, img.rgba[0..4]);
    try std.testing.expectEqual(@as(u8, 0), img.rgba[7]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, img.rgba[8..12]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 255, 0, 255 }, img.rgba[12..16]);
}

test "decodeGifFrames decodes multi-frame GIF89a with transparency and delays" {
    const gpa = std.testing.allocator;
    const gif = [_]u8{
        'G',  'I',  'F',  '8',  '9',  'a',
        2,    0,    1,    0,    0x80, 0,    0,
        255,  0,    0,    0,    255,  0,
        0x21, 0xf9, 4,    0x00, 10,   0,    0,    0,
        0x2c, 0,    0,    0,    0,    2,    0,    1,    0,    0,
        2,    2,    0x44, 0x0a, 0,
        0x21, 0xf9, 4,    0x01, 20,   0,    0,    0,
        0x2c, 0,    0,    0,    0,    2,    0,    1,    0,    0,
        2,    2,    0x44, 0x0a, 0,
        0x3b,
    };
    const frames = try decodeGifFrames(gpa, &gif);
    defer freeFrames(gpa, frames);
    try std.testing.expectEqual(@as(usize, 2), frames.len);
    try std.testing.expectEqual(@as(u32, 100), frames[0].delay_ms);
    try std.testing.expectEqual(@as(u32, 200), frames[1].delay_ms);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, frames[0].rgba[0..4]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 255, 0, 255 }, frames[0].rgba[4..8]);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, frames[1].rgba[0..4]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 255, 0, 255 }, frames[1].rgba[4..8]);
}

test "decodeApngInfo detects acTL, fcTL delays, and fdAT chunks" {
    var png: [8 + (12 + 8) + (12 + 26) + (12 + 4) + 12]u8 = @splat(0);
    @memcpy(png[0..8], "\x89PNG\r\n\x1a\n");
    var p: usize = 8;
    std.mem.writeInt(u32, png[p..][0..4], 8, .big);
    @memcpy(png[p + 4 ..][0..4], "acTL");
    std.mem.writeInt(u32, png[p + 8 ..][0..4], 2, .big);
    std.mem.writeInt(u32, png[p + 12 ..][0..4], 0, .big);
    p += 20;
    std.mem.writeInt(u32, png[p..][0..4], 26, .big);
    @memcpy(png[p + 4 ..][0..4], "fcTL");
    std.mem.writeInt(u16, png[p + 8 + 20 ..][0..2], 5, .big);
    std.mem.writeInt(u16, png[p + 8 + 22 ..][0..2], 100, .big);
    p += 38;
    std.mem.writeInt(u32, png[p..][0..4], 4, .big);
    @memcpy(png[p + 4 ..][0..4], "fdAT");
    p += 16;
    std.mem.writeInt(u32, png[p..][0..4], 0, .big);
    @memcpy(png[p + 4 ..][0..4], "IEND");

    const info = decodeApngInfo(&png) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 2), info.num_frames);
    try std.testing.expect(info.has_fdat);
    try std.testing.expectEqual(@as(usize, 1), info.delay_count);
    try std.testing.expectEqual(@as(u32, 50), info.delays_ms[0]);
    try std.testing.expectEqual(@as(?ApngInfo, null), decodeApngInfo("\x89PNG\r\n\x1a\n"));
}

test "decodeWebpLossless decodes valid VP8L bitstream and rejects lossy VP8 cleanly" {
    const gpa = std.testing.allocator;
    const lossy = "RIFF\x0c\x00\x00\x00WEBPVP8 \x00\x00\x00\x00";
    try std.testing.expectError(error.UnsupportedWebpFormat, decodeWebpLossless(gpa, lossy));

    const BitWriter = struct {
        out: std.ArrayList(u8) = .empty,
        buf: u64 = 0,
        bits: u7 = 0,
        fn put(w: *@This(), alloc: Allocator, val: u32, n: u5) !void {
            w.buf |= @as(u64, val) << @intCast(w.bits);
            w.bits += n;
            while (w.bits >= 8) {
                try w.out.append(alloc, @truncate(w.buf));
                w.buf >>= 8;
                w.bits -= 8;
            }
        }
        fn flush(w: *@This(), alloc: Allocator) !void {
            if (w.bits > 0) try w.out.append(alloc, @truncate(w.buf));
        }
    };
    var bw: BitWriter = .{};
    defer bw.out.deinit(gpa);
    try bw.put(gpa, 0x2f, 8);
    try bw.put(gpa, 1, 14);
    try bw.put(gpa, 0, 14);
    try bw.put(gpa, 1, 1);
    try bw.put(gpa, 0, 3);
    try bw.put(gpa, 1, 1);
    try bw.put(gpa, 2, 2);
    try bw.put(gpa, 0, 1);
    try bw.put(gpa, 0, 1);
    try bw.put(gpa, 0, 1);
    try bw.put(gpa, 1, 1);
    try bw.put(gpa, 0, 1);
    try bw.put(gpa, 1, 1);
    try bw.put(gpa, 40, 8);
    try bw.put(gpa, 1, 1);
    try bw.put(gpa, 0, 1);
    try bw.put(gpa, 1, 1);
    try bw.put(gpa, 60, 8);
    try bw.put(gpa, 1, 1);
    try bw.put(gpa, 0, 1);
    try bw.put(gpa, 1, 1);
    try bw.put(gpa, 20, 8);
    try bw.put(gpa, 1, 1);
    try bw.put(gpa, 0, 1);
    try bw.put(gpa, 1, 1);
    try bw.put(gpa, 255, 8);
    try bw.put(gpa, 1, 1);
    try bw.put(gpa, 0, 1);
    try bw.put(gpa, 0, 1);
    try bw.put(gpa, 0, 1);
    try bw.flush(gpa);

    var riff: std.ArrayList(u8) = .empty;
    defer riff.deinit(gpa);
    const vp8l_len: u32 = @intCast(bw.out.items.len);
    const pad: usize = vp8l_len & 1;
    try riff.appendSlice(gpa, "RIFF");
    var tmp4: [4]u8 = undefined;
    std.mem.writeInt(u32, &tmp4, 4 + 8 + vp8l_len + @as(u32, @intCast(pad)), .little);
    try riff.appendSlice(gpa, &tmp4);
    try riff.appendSlice(gpa, "WEBPVP8L");
    std.mem.writeInt(u32, &tmp4, vp8l_len, .little);
    try riff.appendSlice(gpa, &tmp4);
    try riff.appendSlice(gpa, bw.out.items);
    if (pad == 1) try riff.append(gpa, 0);

    const img = try decodeWebpLossless(gpa, riff.items);
    defer gpa.free(img.rgba);
    try std.testing.expectEqual(@as(u32, 2), img.width);
    try std.testing.expectEqual(@as(u32, 1), img.height);
    try std.testing.expectEqualSlices(u8, &.{ 100, 40, 60, 255 }, img.rgba[0..4]);
    try std.testing.expectEqualSlices(u8, &.{ 100, 40, 60, 255 }, img.rgba[4..8]);
}

test "parseSvg and rasterizeSvg render shapes, paths, arcs, and colors to RGBA8" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc_src =
        \\<svg viewBox="0 0 24 24" width="24" height="24">
        \\  <rect x="2" y="2" width="20" height="20" rx="2" fill="#204080"/>
        \\  <circle cx="12" cy="12" r="5" fill="rgb(255, 0, 0)"/>
        \\  <path d="M 4 20 L 20 20 C 20 18 18 18 16 18 Q 12 16 8 18 A 2 2 0 0 1 4 20 Z"
        \\        fill="none" stroke="#ffffff" stroke-width="1.5"/>
        \\</svg>
    ;
    const doc = try parseSvg(arena.allocator(), doc_src);
    try std.testing.expectEqual(@as(usize, 3), doc.shapes.len);
    const img = try rasterizeSvg(std.testing.allocator, doc, 24, 24);
    defer std.testing.allocator.free(img.rgba);
    try std.testing.expectEqual(@as(u32, 24), img.width);
    try std.testing.expectEqual(@as(u32, 24), img.height);
    const center = img.rgba[(12 * 24 + 12) * 4 ..][0..4];
    try std.testing.expectEqual(@as(u8, 255), center[0]);
    try std.testing.expectEqual(@as(u8, 0), center[1]);
    try std.testing.expectEqual(@as(u8, 255), center[3]);
    const bg = img.rgba[(4 * 24 + 4) * 4 ..][0..4];
    try std.testing.expectEqual(@as(u8, 0x20), bg[0]);
    try std.testing.expectEqual(@as(u8, 0x40), bg[1]);
    try std.testing.expectEqual(@as(u8, 0x80), bg[2]);
    const corner = img.rgba[0..4];
    try std.testing.expectEqual(@as(u8, 0), corner[3]);
}
