// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const pictures = @import("pictures");
const unicode = @import("unicode");

const Allocator = std.mem.Allocator;

pub const attr_bold: u8 = 1;
pub const attr_dim: u8 = 2;
pub const attr_italic: u8 = 4;
pub const attr_under: u8 = 8;

pub const ImageMode = enum {
    auto,
    kitty,
    blocks,
    none,

    pub fn next(mode: ImageMode) ImageMode {
        return switch (mode) {
            .auto, .kitty => .blocks,
            .blocks => .none,
            .none => .kitty,
        };
    }
};

pub const Style = packed struct(u64) {
    fg: u24 = 0xffffff,
    bg: u24 = 0x000000,
    attrs: u8 = 0,
    pad: u8 = 0,
};

pub const Rect = struct { x: u16, y: u16, w: u16, h: u16 };

pub const ImageLook = struct { bg: u24, accent: u24, border: u24, label: []const u8 };

const Cell = struct { ch: u21 = ' ', style: Style = .{} };

const ImgReq = struct {
    active: bool = false,
    key: u64 = 0,
    rect: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    image: pictures.Image = .{ .width = 0, .height = 0, .data = &.{} },
    bg: u24 = 0x000000,
};

const ImgPlaced = struct {
    shown: bool = false,
    key: u64 = 0,
    rect: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
};

pub const Surface = struct {
    w: u16 = 0,
    h: u16 = 0,
    cells: []Cell = &.{},
    prev: []Cell = &.{},
    pix_buf: std.ArrayList(u8) = .empty,
    enc_buf: std.ArrayList(u8) = .empty,
    slots: [2]ImgReq = @splat(.{}),
    placed: [2]ImgPlaced = @splat(.{}),
    full: bool = true,

    pub fn deinit(s: *Surface, gpa: Allocator) void {
        if (s.cells.len > 0) gpa.free(s.cells);
        if (s.prev.len > 0) gpa.free(s.prev);
        s.pix_buf.deinit(gpa);
        s.enc_buf.deinit(gpa);
        s.* = .{};
    }

    pub fn resize(s: *Surface, gpa: Allocator, w: u16, h: u16) !void {
        const nw: u16 = @max(w, 20);
        const nh: u16 = @max(h, 8);
        if (nw == s.w and nh == s.h and s.cells.len > 0) return;
        const count = @as(usize, nw) * nh;
        const cells = try gpa.alloc(Cell, count);
        errdefer gpa.free(cells);
        const prev = try gpa.alloc(Cell, count);
        if (s.cells.len > 0) gpa.free(s.cells);
        if (s.prev.len > 0) gpa.free(s.prev);
        @memset(cells, .{});
        @memset(prev, .{ .ch = 0 });
        s.w = nw;
        s.h = nh;
        s.cells = cells;
        s.prev = prev;
        s.placed = @splat(.{});
        s.full = true;
    }

    pub fn clear(s: *Surface, style: Style) void {
        @memset(s.cells, .{ .ch = ' ', .style = style });
        s.slots = @splat(.{});
    }

    pub fn setCell(s: *Surface, x: u16, y: u16, ch: u21, style: Style) void {
        if (x >= s.w or y >= s.h) return;
        const idx = @as(usize, y) * s.w + x;
        if (s.cells[idx].ch == 0 and x > 0) s.cells[idx - 1].ch = ' ';
        if (unicode.scalarWidth(s.cells[idx].ch) == 2 and x + 1 < s.w) s.cells[idx + 1].ch = ' ';
        s.cells[idx] = .{ .ch = ch, .style = style };
    }

    pub fn fill(s: *Surface, r: Rect, ch: u21, style: Style) void {
        const y_end = @min(r.y +| r.h, s.h);
        const x_end = @min(r.x +| r.w, s.w);
        var y = r.y;
        while (y < y_end) : (y += 1) {
            var x = r.x;
            while (x < x_end) : (x += 1) s.setCell(x, y, ch, style);
        }
    }

    pub fn hline(s: *Surface, x: u16, y: u16, w: u16, ch: u21, style: Style) void {
        s.fill(.{ .x = x, .y = y, .w = w, .h = 1 }, ch, style);
    }

    pub fn vline(s: *Surface, x: u16, y: u16, h: u16, ch: u21, style: Style) void {
        s.fill(.{ .x = x, .y = y, .w = 1, .h = h }, ch, style);
    }

    pub fn box(s: *Surface, r: Rect, border: Style, fill_bg: ?u24) void {
        if (r.w < 2 or r.h < 2) return;
        if (fill_bg) |bg| s.fill(r, ' ', .{ .fg = border.fg, .bg = bg });
        s.hline(r.x + 1, r.y, r.w - 2, 0x2500, border);
        s.hline(r.x + 1, r.y + r.h - 1, r.w - 2, 0x2500, border);
        s.vline(r.x, r.y + 1, r.h - 2, 0x2502, border);
        s.vline(r.x + r.w - 1, r.y + 1, r.h - 2, 0x2502, border);
        s.setCell(r.x, r.y, 0x256d, border);
        s.setCell(r.x + r.w - 1, r.y, 0x256e, border);
        s.setCell(r.x, r.y + r.h - 1, 0x2570, border);
        s.setCell(r.x + r.w - 1, r.y + r.h - 1, 0x256f, border);
    }

    pub fn putText(
        s: *Surface,
        x: u16,
        y: u16,
        bytes: []const u8,
        style: Style,
        max_w: u16,
    ) u16 {
        if (y >= s.h or x >= s.w or max_w == 0) return 0;
        const limit = @min(x +| max_w, s.w);
        const need_cut = unicode.displayWidth(bytes) > limit - x;
        const cap = if (need_cut and limit - x > 1) limit - 1 else limit;
        var col = x;
        var i: usize = 0;
        while (i < bytes.len and col < cap) {
            const step = unicode.nextScalar(bytes[i..]);
            i += step.len;
            const cp: u21 = if (step.cp < 32 or step.cp == 127) ' ' else step.cp;
            const cw = unicode.scalarWidth(cp);
            if (cw == 0) continue;
            if (col + cw > cap) break;
            s.setCell(col, y, cp, style);
            if (cw == 2 and col + 1 < s.w) {
                s.cells[@as(usize, y) * s.w + col + 1] = .{ .ch = 0, .style = style };
            }
            col += cw;
        }
        if (need_cut and col < limit) {
            s.setCell(col, y, 0x2026, style);
            col += 1;
        }
        return col - x;
    }

    pub fn putFmt(
        s: *Surface,
        x: u16,
        y: u16,
        st: Style,
        max_w: u16,
        comptime fmt: []const u8,
        args: anytype,
    ) u16 {
        var buf: [256]u8 = undefined;
        return s.putText(x, y, std.fmt.bufPrint(&buf, fmt, args) catch buf[0..0], st, max_w);
    }

    pub fn putImage(
        s: *Surface,
        slot: u1,
        r: Rect,
        mode: ImageMode,
        key: u64,
        img: ?pictures.Image,
        look: ImageLook,
    ) void {
        if (r.w < 4 or r.h < 2 or r.x >= s.w or r.y >= s.h) return;
        const cl: Rect = .{
            .x = r.x,
            .y = r.y,
            .w = @min(r.w, s.w - r.x),
            .h = @min(r.h, s.h - r.y),
        };
        const bg = look.bg;
        const accent = look.accent;
        if (mode == .none or img == null or img.?.width == 0 or img.?.height == 0) {
            s.box(cl, .{ .fg = look.border, .bg = bg }, bg);
            if (cl.h >= 3 and cl.w >= 6) {
                const lx = cl.x + (cl.w -| unicode.displayWidth(look.label)) / 2;
                const st: Style = .{ .fg = accent, .bg = bg, .attrs = attr_dim };
                _ = s.putText(lx, cl.y + cl.h / 2, look.label, st, cl.w - 2);
            }
            return;
        }
        const pic = img.?;
        if (mode == .kitty) {
            s.fill(cl, ' ', .{ .fg = accent, .bg = bg });
            s.slots[slot] = .{ .active = true, .key = key, .rect = cl, .image = pic, .bg = bg };
            return;
        }
        var cy: u16 = 0;
        while (cy < cl.h) : (cy += 1) {
            var cx: u16 = 0;
            while (cx < cl.w) : (cx += 1) {
                const top = sampleFitted(pic, cx, @as(u32, cy) * 2, cl.w, @as(u32, cl.h) * 2, bg);
                const y2 = @as(u32, cy) * 2 + 1;
                const bot = sampleFitted(pic, cx, y2, cl.w, @as(u32, cl.h) * 2, bg);
                s.setCell(cl.x + cx, cl.y + cy, 0x2580, .{ .fg = top, .bg = bot });
            }
        }
    }

    pub fn render(s: *Surface, gpa: Allocator, mode: ImageMode, out: *std.ArrayList(u8)) !bool {
        out.clearRetainingCapacity();
        var changed = s.full;
        if (!changed) for (s.cells, s.prev) |cur, old| if (!std.meta.eql(cur, old)) {
            changed = true;
            break;
        };
        var same: [2]bool = @splat(false);
        var img_dirty = false;
        for (0..2) |i| {
            const req = s.slots[i];
            const old = s.placed[i];
            const kept = req.key == old.key and std.meta.eql(req.rect, old.rect);
            same[i] = !s.full and req.active and old.shown and kept;
            if (req.active != old.shown or (req.active and !same[i])) img_dirty = true;
        }
        if (!changed and !img_dirty) return false;

        try out.appendSlice(gpa, "\x1b[?2026h");
        if (s.full) {
            try out.appendSlice(gpa, "\x1b[0m\x1b[2J");
            s.placed = @splat(.{});
        }
        for (&s.placed, same, 1..) |*old, kept, id| if (old.shown and !(kept and mode == .kitty)) {
            try appendFmt(out, gpa, "\x1b_Ga=d,d=i,i={d},q=2\x1b\\", .{id});
            old.* = .{};
        };
        if (changed) try s.emitCellDiffs(gpa, out);
        if (mode == .kitty) {
            for (s.slots, &s.placed, 1..) |req, *old, id| if (req.active and !old.shown) {
                try s.emitKittyImage(gpa, out, @intCast(id), req);
                old.* = .{ .shown = true, .key = req.key, .rect = req.rect };
            };
        }
        try out.appendSlice(gpa, "\x1b[0m\x1b[?2026l");
        @memcpy(s.prev, s.cells);
        s.full = false;
        return true;
    }

    fn emitCellDiffs(s: *Surface, gpa: Allocator, out: *std.ArrayList(u8)) !void {
        var have_style = false;
        var cur_style: Style = .{};
        var y: u16 = 0;
        while (y < s.h) : (y += 1) {
            const row = @as(usize, y) * s.w;
            var x: u16 = 0;
            while (x < s.w) {
                if (!s.full and std.meta.eql(s.cells[row + x], s.prev[row + x])) {
                    x += 1;
                    continue;
                }
                if (s.cells[row + x].ch == 0 and x > 0) x -= 1;
                var end = x + 1;
                var scan = end;
                while (scan < s.w) : (scan += 1) {
                    if (s.full or !std.meta.eql(s.cells[row + scan], s.prev[row + scan])) {
                        end = scan + 1;
                    } else if (scan - end >= 3) break;
                }
                if (end < s.w and s.cells[row + end].ch == 0) end += 1;
                try appendFmt(out, gpa, "\x1b[{d};{d}H", .{ y + 1, x + 1 });
                var col = x;
                while (col < end) : (col += 1) {
                    const cell = s.cells[row + col];
                    if (cell.ch == 0) continue;
                    if (!have_style or !std.meta.eql(cell.style, cur_style)) {
                        try emitStyle(out, gpa, cell.style);
                        cur_style = cell.style;
                        have_style = true;
                    }
                    var ubuf: [4]u8 = undefined;
                    const ulen = std.unicode.utf8Encode(cell.ch, &ubuf) catch 1;
                    if (ulen == 1 and cell.ch >= 0x80) ubuf[0] = '?';
                    try out.appendSlice(gpa, ubuf[0..ulen]);
                }
                x = end;
            }
        }
    }

    fn emitKittyImage(
        s: *Surface,
        gpa: Allocator,
        out: *std.ArrayList(u8),
        id: u8,
        req: ImgReq,
    ) !void {
        const cell_span: u32 = @max(1, @max(@as(u32, req.rect.w), @as(u32, req.rect.h) * 2));
        const unit: u32 = @max(2, @min(10, 256 / cell_span));
        const pw: u32 = @as(u32, req.rect.w) * unit;
        const ph: u32 = @as(u32, req.rect.h) * 2 * unit;
        const byte_len = @as(usize, pw) * ph * 4;
        s.pix_buf.clearRetainingCapacity();
        try s.pix_buf.resize(gpa, byte_len);
        var py: u32 = 0;
        while (py < ph) : (py += 1) {
            var px: u32 = 0;
            while (px < pw) : (px += 1) {
                const rgb = sampleFitted(req.image, px, py, pw, ph, req.bg);
                const off = (@as(usize, py) * pw + px) * 4;
                s.pix_buf.items[off..][0..4].* = .{
                    @intCast((rgb >> 16) & 0xff),
                    @intCast((rgb >> 8) & 0xff),
                    @intCast(rgb & 0xff),
                    255,
                };
            }
        }
        const enc = std.base64.standard.Encoder;
        const enc_len = enc.calcSize(byte_len);
        s.enc_buf.clearRetainingCapacity();
        try s.enc_buf.resize(gpa, enc_len);
        _ = enc.encode(s.enc_buf.items, s.pix_buf.items);

        try appendFmt(out, gpa, "\x1b[{d};{d}H", .{ req.rect.y + 1, req.rect.x + 1 });
        var off: usize = 0;
        while (off < enc_len) {
            const take = @min(4096, enc_len - off);
            const more: u8 = @intFromBool(off + take < enc_len);
            if (off == 0) {
                try appendFmt(
                    out,
                    gpa,
                    "\x1b_Ga=T,f=32,s={d},v={d},c={d},r={d},z=1,C=1,q=2,i={d},m={d};",
                    .{ pw, ph, req.rect.w, req.rect.h, id, more },
                );
            } else {
                try appendFmt(out, gpa, "\x1b_Gm={d};", .{more});
            }
            try out.appendSlice(gpa, s.enc_buf.items[off .. off + take]);
            try out.appendSlice(gpa, "\x1b\\");
            off += take;
        }
    }

    pub fn dump(s: *const Surface, gpa: Allocator) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        var y: u16 = 0;
        while (y < s.h) : (y += 1) {
            const row = @as(usize, y) * s.w;
            var end: usize = s.w;
            while (end > 0 and
                (s.cells[row + end - 1].ch == ' ' or s.cells[row + end - 1].ch == 0)) end -= 1;
            for (s.cells[row .. row + end]) |cell| {
                if (cell.ch == 0) continue;
                var ubuf: [4]u8 = undefined;
                const ulen = std.unicode.utf8Encode(cell.ch, &ubuf) catch continue;
                try out.appendSlice(gpa, ubuf[0..ulen]);
            }
            try out.append(gpa, '\n');
        }
        return out.toOwnedSlice(gpa);
    }
};

fn emitStyle(out: *std.ArrayList(u8), gpa: Allocator, st: Style) !void {
    try out.appendSlice(gpa, "\x1b[0");
    const bits = [_]struct { u8, []const u8 }{
        .{ attr_bold, ";1" }, .{ attr_dim, ";2" }, .{ attr_italic, ";3" }, .{ attr_under, ";4" },
    };
    for (bits) |b| if (st.attrs & b[0] != 0) try out.appendSlice(gpa, b[1]);
    const args = .{
        (st.fg >> 16) & 0xff, (st.fg >> 8) & 0xff, st.fg & 0xff,
        (st.bg >> 16) & 0xff, (st.bg >> 8) & 0xff, st.bg & 0xff,
    };
    try appendFmt(out, gpa, ";38;2;{d};{d};{d};48;2;{d};{d};{d}m", args);
}

fn appendFmt(
    out: *std.ArrayList(u8),
    gpa: Allocator,
    comptime fmt: []const u8,
    args: anytype,
) !void {
    var buf: [128]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, fmt, args) catch return error.OutOfMemory;
    try out.appendSlice(gpa, text);
}

fn sampleFitted(pic: pictures.Image, gx: u32, gy: u32, gw: u32, gh: u32, bg: u24) u24 {
    if (gw == 0 or gh == 0 or pic.width == 0 or pic.height == 0) return bg;
    var fit_w = gw;
    var fit_h = gh;
    if (@as(u64, pic.width) * gh > @as(u64, pic.height) * gw) {
        fit_h = @max(1, @as(u32, @intCast((@as(u64, gw) * pic.height) / pic.width)));
    } else {
        fit_w = @max(1, @as(u32, @intCast((@as(u64, gh) * pic.width) / pic.height)));
    }
    const ox = (gw - fit_w) / 2;
    const oy = (gh - fit_h) / 2;
    if (gx < ox or gx >= ox + fit_w or gy < oy or gy >= oy + fit_h) return bg;
    const lx = gx - ox;
    const ly = gy - oy;
    const xa: u32 = @intCast((@as(u64, lx) * pic.width) / fit_w);
    const xb: u32 = @max(
        xa + 1,
        @min(pic.width, @as(u32, @intCast((@as(u64, lx + 1) * pic.width) / fit_w))),
    );
    const ya: u32 = @intCast((@as(u64, ly) * pic.height) / fit_h);
    const yb: u32 = @max(
        ya + 1,
        @min(pic.height, @as(u32, @intCast((@as(u64, ly + 1) * pic.height) / fit_h))),
    );
    var sr: u64 = 0;
    var sg: u64 = 0;
    var sb: u64 = 0;
    var count: u64 = 0;
    const bgr: u32 = (bg >> 16) & 0xff;
    const bgg: u32 = (bg >> 8) & 0xff;
    const bgb: u32 = bg & 0xff;
    var py = ya;
    while (py < yb) : (py += 1) {
        var px = xa;
        while (px < xb) : (px += 1) {
            const p = pic.data[(@as(usize, py) * pic.width + px) * 4 ..][0..4];
            const a: u32 = p[3];
            const inv: u32 = 255 - a;
            sr += @min(255, p[0] + (bgr * inv) / 255);
            sg += @min(255, p[1] + (bgg * inv) / 255);
            sb += @min(255, p[2] + (bgb * inv) / 255);
            count += 1;
        }
    }
    if (count == 0) return bg;
    const rr: u24 = @intCast(sr / count);
    const rg: u24 = @intCast(sg / count);
    return (rr << 16) | (rg << 8) | @as(u24, @intCast(sb / count));
}

const testing = std.testing;

test "surface wide CJK cells, truncation, half-block and kitty image protocols" {
    const gpa = testing.allocator;
    var s: Surface = .{};
    defer s.deinit(gpa);
    try s.resize(gpa, 20, 6);
    s.clear(.{ .bg = 0x0d1017 });
    _ = s.putText(0, 0, "a中b", .{}, 8);
    const dumped = try s.dump(gpa);
    defer gpa.free(dumped);
    try testing.expect(std.mem.startsWith(u8, dumped, "a中b\n"));

    var rgba: [16]u8 = .{ 240, 180, 80, 255, 240, 180, 80, 255, 30, 50, 90, 255, 30, 50, 90, 255 };
    const img: pictures.Image = .{ .width = 2, .height = 2, .data = &rgba };
    const look: ImageLook = .{
        .bg = 0x0d1017,
        .accent = 0xe2b354,
        .border = 0x2a3346,
        .label = "",
    };
    s.clear(.{ .bg = 0x0d1017 });
    s.putImage(0, .{ .x = 2, .y = 1, .w = 4, .h = 2 }, .blocks, 42, img, look);
    try testing.expectEqual(@as(u21, 0x2580), s.cells[1 * 20 + 3].ch);

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    s.clear(.{ .bg = 0x0d1017 });
    s.putImage(0, .{ .x = 2, .y = 1, .w = 6, .h = 3 }, .kitty, 77, img, look);
    try testing.expect(try s.render(gpa, .kitty, &out));
    try testing.expect(std.mem.indexOf(u8, out.items, "\x1b_Ga=T,f=32,") != null);

    s.clear(.{ .bg = 0x0d1017 });
    s.putImage(0, .{ .x = 2, .y = 1, .w = 6, .h = 3 }, .kitty, 77, img, look);
    try testing.expect(!(try s.render(gpa, .kitty, &out)));

    s.clear(.{ .bg = 0x0d1017 });
    try testing.expect(try s.render(gpa, .kitty, &out));
    try testing.expect(std.mem.indexOf(u8, out.items, "\x1b_Ga=d,d=i,i=1,q=2\x1b\\") != null);
}

test "image placeholder draws the caller label inside a box" {
    const gpa = testing.allocator;
    var s: Surface = .{};
    defer s.deinit(gpa);
    try s.resize(gpa, 20, 6);
    s.clear(.{});
    const look: ImageLook = .{
        .bg = 0x101010,
        .accent = 0xc0c0c0,
        .border = 0x404040,
        .label = "NO ART",
    };
    s.putImage(0, .{ .x = 2, .y = 1, .w = 10, .h = 3 }, .none, 0, null, look);
    try testing.expectEqual(@as(u21, 0x256d), s.cells[1 * 20 + 2].ch);
    try testing.expectEqual(@as(u24, 0x404040), s.cells[1 * 20 + 2].style.fg);
    try testing.expectEqual(@as(u21, 'N'), s.cells[2 * 20 + 4].ch);
    try testing.expectEqual(@as(u24, 0xc0c0c0), s.cells[2 * 20 + 4].style.fg);
    try testing.expectEqual(attr_dim, s.cells[2 * 20 + 4].style.attrs);
    const dumped = try s.dump(gpa);
    defer gpa.free(dumped);
    try testing.expect(std.mem.indexOf(u8, dumped, "NO ART") != null);
}
