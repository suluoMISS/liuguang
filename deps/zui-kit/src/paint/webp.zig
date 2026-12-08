// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Image = struct {
    width: u32,
    height: u32,
    rgba: []u8,
};

pub const Error = error{
    InvalidWebp,
    UnsupportedWebpFormat,
    UnexpectedEof,
} || Allocator.Error;

const BitReader = struct {
    data: []const u8,
    pos: usize = 0,
    buf: u64 = 0,
    bits: u7 = 0,

    fn fill(r: *BitReader) void {
        while (r.bits <= 56 and r.pos < r.data.len) {
            r.buf |= @as(u64, r.data[r.pos]) << @intCast(r.bits);
            r.pos += 1;
            r.bits += 8;
        }
    }

    fn readBits(r: *BitReader, n: u5) Error!u32 {
        if (n == 0) return 0;
        r.fill();
        if (r.bits < n) return error.UnexpectedEof;
        const mask = (@as(u64, 1) << n) - 1;
        const val: u32 = @intCast(r.buf & mask);
        r.buf >>= n;
        r.bits -= n;
        return val;
    }

    fn peekBits(r: *BitReader, n: u5) u32 {
        r.fill();
        const mask = (@as(u64, 1) << n) - 1;
        return @intCast(r.buf & mask);
    }

    fn dropBits(r: *BitReader, n: u5) Error!void {
        if (r.bits < n) return error.UnexpectedEof;
        r.buf >>= n;
        r.bits -= n;
    }
};

const HuffNode = struct {
    left: i32 = -1,
    right: i32 = -1,
    sym: u16 = 0,
};

const FastEntry = struct {
    sym: u16 = 0,
    bits: u8 = 0,
};

const HuffTree = struct {
    single: ?u16 = null,
    fast: [256]FastEntry = @splat(.{}),
    nodes: std.ArrayList(HuffNode) = .empty,

    fn deinit(t: *HuffTree, gpa: Allocator) void {
        t.nodes.deinit(gpa);
    }

    fn build(t: *HuffTree, gpa: Allocator, lengths: []const u8) Error!void {
        var counts: [16]u32 = @splat(0);
        var max_len: u5 = 0;
        var nonzero: usize = 0;
        var last_sym: u16 = 0;
        for (lengths, 0..) |len, sym| {
            if (len > 15) return error.InvalidWebp;
            if (len > 0) {
                counts[len] += 1;
                if (len > max_len) max_len = @intCast(len);
                nonzero += 1;
                last_sym = @intCast(sym);
            }
        }
        if (nonzero == 0) return error.InvalidWebp;
        if (nonzero == 1) {
            t.single = last_sym;
            return;
        }
        var next_code: [16]u32 = @splat(0);
        var code: u32 = 0;
        for (1..16) |bits| {
            code = (code + counts[bits - 1]) << 1;
            next_code[bits] = code;
        }
        try t.nodes.append(gpa, .{});
        for (lengths, 0..) |len, sym_idx| {
            if (len == 0) continue;
            const sym: u16 = @intCast(sym_idx);
            const c = next_code[len];
            next_code[len] += 1;
            var cur: usize = 0;
            var b: usize = len;
            while (b > 0) {
                b -= 1;
                const bit = (c >> @intCast(b)) & 1;
                const node_ref = &t.nodes.items[cur];
                const next_idx = if (bit == 0) node_ref.left else node_ref.right;
                if (next_idx < 0) {
                    const created: i32 = @intCast(t.nodes.items.len);
                    if (bit == 0) {
                        t.nodes.items[cur].left = created;
                    } else {
                        t.nodes.items[cur].right = created;
                    }
                    try t.nodes.append(gpa, .{});
                    cur = @intCast(created);
                } else {
                    cur = @intCast(next_idx);
                }
            }
            t.nodes.items[cur].sym = sym;
            if (len <= 8) {
                const rev = reverseBits(c, @intCast(len));
                const step: usize = @as(usize, 1) << @intCast(len);
                var fill_idx: usize = rev;
                while (fill_idx < 256) : (fill_idx += step) {
                    t.fast[fill_idx] = .{ .sym = sym, .bits = len };
                }
            }
        }
    }

    fn read(t: *const HuffTree, br: *BitReader) Error!u16 {
        if (t.single) |s| return s;
        const peek = br.peekBits(8);
        const fast = t.fast[peek];
        if (fast.bits > 0) {
            try br.dropBits(@intCast(fast.bits));
            return fast.sym;
        }
        var cur: usize = 0;
        while (true) {
            const node = t.nodes.items[cur];
            if (node.left < 0 and node.right < 0) return node.sym;
            const bit = try br.readBits(1);
            const next = if (bit == 0) node.left else node.right;
            if (next < 0) return error.InvalidWebp;
            cur = @intCast(next);
        }
    }
};

fn reverseBits(val: u32, len: u5) u32 {
    var out: u32 = 0;
    var v = val;
    var i: u5 = 0;
    while (i < len) : (i += 1) {
        out = (out << 1) | (v & 1);
        v >>= 1;
    }
    return out;
}

const code_len_order = [19]u8{
    17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
};

fn readHuffTree(gpa: Allocator, br: *BitReader, alphabet: usize) Error!HuffTree {
    var tree: HuffTree = .{};
    errdefer tree.deinit(gpa);
    const simple = try br.readBits(1);
    if (simple == 1) {
        const num_syms = (try br.readBits(1)) + 1;
        const first_8 = try br.readBits(1);
        const sym0 = try br.readBits(if (first_8 == 1) 8 else 1);
        if (sym0 >= alphabet) return error.InvalidWebp;
        if (num_syms == 1) {
            tree.single = @intCast(sym0);
            return tree;
        }
        const sym1 = try br.readBits(8);
        if (sym1 >= alphabet) return error.InvalidWebp;
        const lengths = try gpa.alloc(u8, alphabet);
        defer gpa.free(lengths);
        @memset(lengths, 0);
        lengths[sym0] = 1;
        lengths[sym1] = 1;
        try tree.build(gpa, lengths);
        return tree;
    }
    const num_cl = (try br.readBits(4)) + 4;
    if (num_cl > code_len_order.len) return error.InvalidWebp;
    var cl_lens: [19]u8 = @splat(0);
    for (0..num_cl) |i| {
        cl_lens[code_len_order[i]] = @intCast(try br.readBits(3));
    }
    var cl_tree: HuffTree = .{};
    defer cl_tree.deinit(gpa);
    try cl_tree.build(gpa, &cl_lens);

    var max_symbol = alphabet;
    if ((try br.readBits(1)) == 1) {
        const len_nbits: u5 = @intCast(2 + 2 * (try br.readBits(3)));
        max_symbol = 2 + (try br.readBits(len_nbits));
        if (max_symbol > alphabet) return error.InvalidWebp;
    }
    const sym_lens = try gpa.alloc(u8, alphabet);
    defer gpa.free(sym_lens);
    @memset(sym_lens, 0);
    var prev_len: u8 = 8;
    var idx: usize = 0;
    var rem = max_symbol;
    while (idx < alphabet and rem > 0) {
        rem -= 1;
        const sym = try cl_tree.read(br);
        if (sym < 16) {
            sym_lens[idx] = @intCast(sym);
            if (sym != 0) prev_len = @intCast(sym);
            idx += 1;
        } else if (sym == 16) {
            const rep = 3 + (try br.readBits(2));
            if (idx + rep > alphabet) return error.InvalidWebp;
            @memset(sym_lens[idx .. idx + rep], prev_len);
            idx += rep;
        } else if (sym == 17) {
            const rep = 3 + (try br.readBits(3));
            if (idx + rep > alphabet) return error.InvalidWebp;
            idx += rep;
        } else if (sym == 18) {
            const rep = 11 + (try br.readBits(7));
            if (idx + rep > alphabet) return error.InvalidWebp;
            idx += rep;
        } else {
            return error.InvalidWebp;
        }
    }
    try tree.build(gpa, sym_lens);
    return tree;
}

const HuffGroup = struct {
    trees: [5]HuffTree = @splat(.{}),

    fn deinit(g: *HuffGroup, gpa: Allocator) void {
        for (&g.trees) |*t| t.deinit(gpa);
    }
};

const dist_map = [120][2]i8{
    .{ 0, 1 },   .{ 1, 0 },   .{ 1, 1 },   .{ -1, 1 },  .{ 0, 2 },   .{ 2, 0 },
    .{ 1, 2 },   .{ -1, 2 },  .{ 2, 1 },   .{ -2, 1 },  .{ 2, 2 },   .{ -2, 2 },
    .{ 0, 3 },   .{ 3, 0 },   .{ 1, 3 },   .{ -1, 3 },  .{ 3, 1 },   .{ -3, 1 },
    .{ 2, 3 },   .{ -2, 3 },  .{ 3, 2 },   .{ -3, 2 },  .{ 0, 4 },   .{ 4, 0 },
    .{ 1, 4 },   .{ -1, 4 },  .{ 4, 1 },   .{ -4, 1 },  .{ 3, 3 },   .{ -3, 3 },
    .{ 2, 4 },   .{ -2, 4 },  .{ 4, 2 },   .{ -4, 2 },  .{ 0, 5 },   .{ 3, 4 },
    .{ -3, 4 },  .{ 4, 3 },   .{ -4, 3 },  .{ 5, 0 },   .{ 1, 5 },   .{ -1, 5 },
    .{ 5, 1 },   .{ -5, 1 },  .{ 2, 5 },   .{ -2, 5 },  .{ 5, 2 },   .{ -5, 2 },
    .{ 4, 4 },   .{ -4, 4 },  .{ 3, 5 },   .{ -3, 5 },  .{ 5, 3 },   .{ -5, 3 },
    .{ 0, 6 },   .{ 6, 0 },   .{ 1, 6 },   .{ -1, 6 },  .{ 6, 1 },   .{ -6, 1 },
    .{ 2, 6 },   .{ -2, 6 },  .{ 6, 2 },   .{ -6, 2 },  .{ 4, 5 },   .{ -4, 5 },
    .{ 5, 4 },   .{ -5, 4 },  .{ 3, 6 },   .{ -3, 6 },  .{ 6, 3 },   .{ -6, 3 },
    .{ 0, 7 },   .{ 7, 0 },   .{ 1, 7 },   .{ -1, 7 },  .{ 5, 5 },   .{ -5, 5 },
    .{ 7, 1 },   .{ -7, 1 },  .{ 4, 6 },   .{ -4, 6 },  .{ 6, 4 },   .{ -6, 4 },
    .{ 2, 7 },   .{ -2, 7 },  .{ 7, 2 },   .{ -7, 2 },  .{ 3, 7 },   .{ -3, 7 },
    .{ 7, 3 },   .{ -7, 3 },  .{ 5, 6 },   .{ -5, 6 },  .{ 6, 5 },   .{ -6, 5 },
    .{ 8, 0 },   .{ 4, 7 },   .{ -4, 7 },  .{ 7, 4 },   .{ -7, 4 },  .{ 8, 1 },
    .{ 8, 2 },   .{ 6, 6 },   .{ -6, 6 },  .{ 8, 3 },   .{ 5, 7 },   .{ -5, 7 },
    .{ 7, 5 },   .{ -7, 5 },  .{ 8, 4 },   .{ 6, 7 },   .{ -6, 7 },  .{ 7, 6 },
    .{ -7, 6 },  .{ 8, 5 },   .{ 7, 7 },   .{ -7, 7 },  .{ 8, 6 },   .{ 8, 7 },
};

fn decodePrefix(br: *BitReader, code: u32) Error!u32 {
    if (code < 4) return code + 1;
    const extra: u5 = @intCast((code - 2) >> 1);
    const offset = (2 + (code & 1)) << extra;
    return offset + (try br.readBits(extra)) + 1;
}

fn planeToDistance(width: u32, plane_code: u32) u32 {
    if (plane_code > 120) return plane_code - 120;
    const pair = dist_map[plane_code - 1];
    const dist = @as(i64, pair[1]) * @as(i64, width) + @as(i64, pair[0]);
    return if (dist < 1) 1 else @intCast(dist);
}

fn cacheHash(argb: u32, bits: u5) usize {
    return @intCast((argb *% 0x1e35a7bd) >> @intCast(@as(u6, 32) - bits));
}

fn divCeilPow2(val: u32, bits: u5) u32 {
    const mask = (@as(u32, 1) << bits) - 1;
    return (val + mask) >> bits;
}

fn decodeImageStream(
    gpa: Allocator,
    br: *BitReader,
    width: u32,
    height: u32,
    top_level: bool,
) Error![]u32 {
    var cache_bits: u5 = 0;
    var cache: []u32 = &.{};
    defer if (cache.len > 0) gpa.free(cache);
    if ((try br.readBits(1)) == 1) {
        const cb = try br.readBits(4);
        if (cb < 1 or cb > 11) return error.InvalidWebp;
        cache_bits = @intCast(cb);
        cache = try gpa.alloc(u32, @as(usize, 1) << cache_bits);
        @memset(cache, 0);
    }

    var huff_bits: u5 = 0;
    var huff_w: u32 = 1;
    var entropy_img: []u32 = &.{};
    defer if (entropy_img.len > 0) gpa.free(entropy_img);
    var num_groups: usize = 1;
    if (top_level and (try br.readBits(1)) == 1) {
        huff_bits = @intCast((try br.readBits(3)) + 2);
        huff_w = divCeilPow2(width, huff_bits);
        const huff_h = divCeilPow2(height, huff_bits);
        entropy_img = try decodeImageStream(gpa, br, huff_w, huff_h, false);
        var max_id: usize = 0;
        for (entropy_img) |px| {
            const gid: usize = (px >> 8) & 0xffff;
            if (gid > max_id) max_id = gid;
        }
        num_groups = max_id + 1;
    }

    const groups = try gpa.alloc(HuffGroup, num_groups);
    for (groups) |*g| g.* = .{};
    defer {
        for (groups) |*g| g.deinit(gpa);
        gpa.free(groups);
    }
    const alphabets = [5]usize{ 256 + 24 + cache.len, 256, 256, 256, 40 };
    for (groups) |*g| {
        for (0..5) |k| {
            g.trees[k] = try readHuffTree(gpa, br, alphabets[k]);
        }
    }

    const total = @as(usize, width) * @as(usize, height);
    const pixels = try gpa.alloc(u32, total);
    errdefer gpa.free(pixels);

    var pos: usize = 0;
    while (pos < total) {
        const g_idx: usize = if (entropy_img.len > 0) blk: {
            const x: u32 = @intCast(pos % width);
            const y: u32 = @intCast(pos / width);
            const idx = @as(usize, y >> huff_bits) * huff_w + (x >> huff_bits);
            break :blk (entropy_img[idx] >> 8) & 0xffff;
        } else 0;
        const g = &groups[g_idx];
        const sym = try g.trees[0].read(br);
        if (sym < 256) {
            const r = try g.trees[1].read(br);
            const b = try g.trees[2].read(br);
            const a = try g.trees[3].read(br);
            const argb: u32 = (@as(u32, a) << 24) |
                (@as(u32, r) << 16) |
                (@as(u32, sym) << 8) |
                @as(u32, b);
            pixels[pos] = argb;
            if (cache.len > 0) cache[cacheHash(argb, cache_bits)] = argb;
            pos += 1;
        } else if (sym < 256 + 24) {
            const length = try decodePrefix(br, sym - 256);
            const dist_sym = try g.trees[4].read(br);
            const plane = try decodePrefix(br, dist_sym);
            const dist = planeToDistance(width, plane);
            if (dist > pos or pos + length > total) return error.InvalidWebp;
            for (0..length) |_| {
                const px = pixels[pos - dist];
                pixels[pos] = px;
                if (cache.len > 0) cache[cacheHash(px, cache_bits)] = px;
                pos += 1;
            }
        } else {
            const c_idx = sym - 280;
            if (c_idx >= cache.len) return error.InvalidWebp;
            const px = cache[c_idx];
            pixels[pos] = px;
            pos += 1;
        }
    }
    return pixels;
}

fn addPixels(a: u32, b: u32) u32 {
    const aa = ((a >> 24) + (b >> 24)) & 0xff;
    const rr = ((a >> 16) + (b >> 16)) & 0xff;
    const gg = ((a >> 8) + (b >> 8)) & 0xff;
    const bb = (a + b) & 0xff;
    return (aa << 24) | (rr << 16) | (gg << 8) | bb;
}

fn avg2(a: u32, b: u32) u32 {
    return (((a ^ b) & 0xfefefefe) >> 1) + (a & b);
}

fn clampByte(v: i32) u32 {
    return @intCast(std.math.clamp(v, 0, 255));
}

fn selectPred(l: u32, t: u32, tl: u32) u32 {
    var pa: i32 = 0;
    var pb: i32 = 0;
    inline for (.{ 24, 16, 8, 0 }) |shift| {
        const lc: i32 = @intCast((l >> shift) & 0xff);
        const tc: i32 = @intCast((t >> shift) & 0xff);
        const tlc: i32 = @intCast((tl >> shift) & 0xff);
        const p = lc + tc - tlc;
        pa += @intCast(@abs(p - lc));
        pb += @intCast(@abs(p - tc));
    }
    return if (pa <= pb) l else t;
}

fn clampAddSubFull(a: u32, b: u32, c: u32) u32 {
    var out: u32 = 0;
    inline for (.{ 24, 16, 8, 0 }) |shift| {
        const ac: i32 = @intCast((a >> shift) & 0xff);
        const bc: i32 = @intCast((b >> shift) & 0xff);
        const cc: i32 = @intCast((c >> shift) & 0xff);
        out |= clampByte(ac + bc - cc) << shift;
    }
    return out;
}

fn clampAddSubHalf(a: u32, b: u32) u32 {
    var out: u32 = 0;
    inline for (.{ 24, 16, 8, 0 }) |shift| {
        const ac: i32 = @intCast((a >> shift) & 0xff);
        const bc: i32 = @intCast((b >> shift) & 0xff);
        out |= clampByte(ac + @divTrunc(ac - bc, 2)) << shift;
    }
    return out;
}

fn predict(mode: u32, l: u32, t: u32, tl: u32, tr: u32) u32 {
    return switch (mode) {
        0 => 0xff000000,
        1 => l,
        2 => t,
        3 => tr,
        4 => tl,
        5 => avg2(avg2(l, tr), t),
        6 => avg2(l, tl),
        7 => avg2(l, t),
        8 => avg2(tl, t),
        9 => avg2(t, tr),
        10 => avg2(avg2(l, tl), avg2(t, tr)),
        11 => selectPred(l, t, tl),
        12 => clampAddSubFull(l, t, tl),
        13 => clampAddSubHalf(avg2(l, t), tl),
        else => 0xff000000,
    };
}

fn colorDelta(t_u8: u8, c_u8: u8) u8 {
    const t: i32 = @as(i8, @bitCast(t_u8));
    const c: i32 = @as(i8, @bitCast(c_u8));
    return @truncate(@as(u32, @bitCast((t * c) >> 5)));
}

const Transform = struct {
    kind: u2,
    size_bits: u5 = 0,
    width_bits: u5 = 0,
    orig_width: u32 = 0,
    data: []u32 = &.{},
};

fn decodeVp8l(gpa: Allocator, data: []const u8) Error!Image {
    var br: BitReader = .{ .data = data };
    if ((try br.readBits(8)) != 0x2f) return error.InvalidWebp;
    const width = (try br.readBits(14)) + 1;
    const height = (try br.readBits(14)) + 1;
    _ = try br.readBits(1);
    const version = try br.readBits(3);
    if (version != 0 or width > 16384 or height > 16384) return error.InvalidWebp;

    var transforms: [4]Transform = undefined;
    var t_count: usize = 0;
    var seen_mask: u4 = 0;
    defer for (transforms[0..t_count]) |tr| {
        if (tr.data.len > 0) gpa.free(tr.data);
    };

    var cur_w = width;
    while ((try br.readBits(1)) == 1) {
        const kind: u2 = @intCast(try br.readBits(2));
        const bit = @as(u4, 1) << kind;
        if ((seen_mask & bit) != 0 or t_count >= 4) return error.InvalidWebp;
        seen_mask |= bit;
        switch (kind) {
            0, 1 => {
                const sb: u5 = @intCast((try br.readBits(3)) + 2);
                const tw = divCeilPow2(cur_w, sb);
                const th = divCeilPow2(height, sb);
                const sub = try decodeImageStream(gpa, &br, tw, th, false);
                transforms[t_count] = .{
                    .kind = kind,
                    .size_bits = sb,
                    .orig_width = cur_w,
                    .data = sub,
                };
                t_count += 1;
            },
            2 => {
                transforms[t_count] = .{ .kind = 2, .orig_width = cur_w };
                t_count += 1;
            },
            3 => {
                const pal_len = (try br.readBits(8)) + 1;
                const pal = try decodeImageStream(gpa, &br, pal_len, 1, false);
                for (1..pal_len) |i| pal[i] = addPixels(pal[i], pal[i - 1]);
                const wb: u5 = if (pal_len <= 2)
                    3
                else if (pal_len <= 4)
                    2
                else if (pal_len <= 16)
                    1
                else
                    0;
                transforms[t_count] = .{
                    .kind = 3,
                    .width_bits = wb,
                    .orig_width = cur_w,
                    .data = pal,
                };
                t_count += 1;
                cur_w = divCeilPow2(cur_w, wb);
            },
        }
    }

    var pixels = try decodeImageStream(gpa, &br, cur_w, height, true);
    errdefer gpa.free(pixels);

    var ti = t_count;
    while (ti > 0) {
        ti -= 1;
        const tr = transforms[ti];
        switch (tr.kind) {
            2 => {
                for (pixels) |*px| {
                    const g: u8 = @truncate(px.* >> 8);
                    const r: u8 = @as(u8, @truncate(px.* >> 16)) +% g;
                    const b: u8 = @as(u8, @truncate(px.*)) +% g;
                    px.* = (px.* & 0xff00ff00) | (@as(u32, r) << 16) | @as(u32, b);
                }
            },
            1 => {
                const bw = divCeilPow2(cur_w, tr.size_bits);
                for (0..height) |y| {
                    const by = y >> tr.size_bits;
                    for (0..cur_w) |x| {
                        const m = tr.data[by * bw + (x >> tr.size_bits)];
                        const g2r: u8 = @truncate(m);
                        const g2b: u8 = @truncate(m >> 8);
                        const r2b: u8 = @truncate(m >> 16);
                        const idx = y * cur_w + x;
                        const px = pixels[idx];
                        const g: u8 = @truncate(px >> 8);
                        const r: u8 = @as(u8, @truncate(px >> 16)) +% colorDelta(g2r, g);
                        var b: u8 = @as(u8, @truncate(px)) +% colorDelta(g2b, g);
                        b = b +% colorDelta(r2b, r);
                        pixels[idx] = (px & 0xff00ff00) | (@as(u32, r) << 16) | @as(u32, b);
                    }
                }
            },
            0 => {
                const bw = divCeilPow2(cur_w, tr.size_bits);
                if (pixels.len > 0) pixels[0] = addPixels(pixels[0], 0xff000000);
                for (1..cur_w) |x| pixels[x] = addPixels(pixels[x], pixels[x - 1]);
                for (1..height) |y| {
                    const row = y * cur_w;
                    const prev = (y - 1) * cur_w;
                    pixels[row] = addPixels(pixels[row], pixels[prev]);
                    const by = y >> tr.size_bits;
                    for (1..cur_w) |x| {
                        const mode = (tr.data[by * bw + (x >> tr.size_bits)] >> 8) & 0xf;
                        const l = pixels[row + x - 1];
                        const t = pixels[prev + x];
                        const tl = pixels[prev + x - 1];
                        const tr_px = if (x + 1 < cur_w) pixels[prev + x + 1] else pixels[row];
                        const pred = predict(mode, l, t, tl, tr_px);
                        pixels[row + x] = addPixels(pixels[row + x], pred);
                    }
                }
            },
            3 => {
                const out_w = tr.orig_width;
                const expanded = try gpa.alloc(u32, @as(usize, out_w) * height);
                const bits_per_px: u5 = @as(u5, 8) >> @as(u3, @intCast(tr.width_bits));
                const mask: u32 = (@as(u32, 1) << bits_per_px) - 1;
                const per_pack = @as(usize, 1) << tr.width_bits;
                for (0..height) |y| {
                    for (0..out_w) |x| {
                        const packed_px = pixels[y * cur_w + (x >> tr.width_bits)];
                        const shift: u5 = @intCast((x & (per_pack - 1)) * bits_per_px);
                        const idx: usize = ((packed_px >> 8) >> shift) & mask;
                        expanded[y * out_w + x] = if (idx < tr.data.len) tr.data[idx] else 0;
                    }
                }
                gpa.free(pixels);
                pixels = expanded;
                cur_w = out_w;
            },
        }
    }

    const rgba = try gpa.alloc(u8, @as(usize, width) * height * 4);
    for (pixels, 0..) |px, i| {
        rgba[i * 4 + 0] = @truncate(px >> 16);
        rgba[i * 4 + 1] = @truncate(px >> 8);
        rgba[i * 4 + 2] = @truncate(px);
        rgba[i * 4 + 3] = @truncate(px >> 24);
    }
    gpa.free(pixels);
    return .{ .width = width, .height = height, .rgba = rgba };
}

pub fn decodeLossless(gpa: Allocator, bytes: []const u8) Error!Image {
    if (bytes.len < 12) return error.InvalidWebp;
    if (!std.mem.eql(u8, bytes[0..4], "RIFF")) return error.InvalidWebp;
    if (!std.mem.eql(u8, bytes[8..12], "WEBP")) return error.InvalidWebp;
    var pos: usize = 12;
    var saw_lossy = false;
    while (pos + 8 <= bytes.len) {
        const tag = bytes[pos .. pos + 4];
        const size = std.mem.readInt(u32, bytes[pos + 4 ..][0..4], .little);
        const start = pos + 8;
        const end = start + size;
        if (end > bytes.len) return error.InvalidWebp;
        if (std.mem.eql(u8, tag, "VP8L")) {
            return decodeVp8l(gpa, bytes[start..end]);
        }
        if (std.mem.eql(u8, tag, "VP8 ") or std.mem.eql(u8, tag, "ANIM")) {
            saw_lossy = true;
        }
        pos = end + (size & 1);
    }
    return if (saw_lossy) error.UnsupportedWebpFormat else error.InvalidWebp;
}
