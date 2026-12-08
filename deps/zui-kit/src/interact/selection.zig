// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const unicode = @import("unicode");
const units = @import("../units.zig");

const Allocator = std.mem.Allocator;
const Rect = units.Rect;
const hash = std.hash.Wyhash.hash;

pub const HitFn = *const fn (ctx: ?*const anyopaque, block: *const Block, point: [2]f32) usize;
pub const RectsFn = *const fn (
    ctx: ?*const anyopaque,
    arena: Allocator,
    block: *const Block,
    range: [2]usize,
) Allocator.Error![]const Rect;

pub const Callbacks = struct {
    ctx: ?*const anyopaque = null,
    hit: ?HitFn = null,
    rects: ?RectsFn = null,
};

pub const Block = struct {
    id: []const u8,
    id_hash: u64,
    rect: Rect,
    text: []const u8,
    callbacks: Callbacks = .{},
};

pub const Mode = enum(u8) { char, word, paragraph };

pub const Point = struct {
    block_hash: u64,
    offset: usize,
};

const Bounds = struct {
    start_idx: usize,
    start_off: usize,
    end_idx: usize,
    end_off: usize,
};

const Hit = struct {
    index: usize,
    offset: usize,
};

fn inside(r: Rect, p: [2]f32) bool {
    return p[0] >= r.x and p[1] >= r.y and p[0] < r.x + r.w and p[1] < r.y + r.h;
}

fn far(a: [2]f32, b: [2]f32, slop: f32) bool {
    return @abs(a[0] - b[0]) > slop or @abs(a[1] - b[1]) > slop;
}

fn asciiWordRange(text: []const u8, off: usize) [2]usize {
    if (text.len == 0) return .{ 0, 0 };
    const at = @min(off, text.len - 1);
    const is_word = std.ascii.isAlphanumeric(text[at]) or text[at] == '_';
    var lo = at;
    while (lo > 0) : (lo -= 1) {
        const c = text[lo - 1];
        if ((std.ascii.isAlphanumeric(c) or c == '_') != is_word) break;
    }
    var hi = at + 1;
    while (hi < text.len) : (hi += 1) {
        const c = text[hi];
        if ((std.ascii.isAlphanumeric(c) or c == '_') != is_word) break;
    }
    return .{ lo, hi };
}

pub fn wordRange(text: []const u8, off: usize) [2]usize {
    if (text.len == 0) return .{ 0, 0 };
    const clamped = @min(off, text.len);
    var it = unicode.wordBounds(text) catch return asciiWordRange(text, clamped);
    var pos: usize = 0;
    var last: [2]usize = .{ 0, 0 };
    while (it.next()) |seg| {
        const end = pos + seg.len;
        last = .{ pos, end };
        if (clamped >= pos and clamped < end) return .{ pos, end };
        pos = end;
    }
    return last;
}

fn offsetInBlock(b: *const Block, point: [2]f32) usize {
    if (b.callbacks.hit) |f| return @min(b.text.len, f(b.callbacks.ctx, b, point));
    if (b.text.len == 0 or !(b.rect.w > 0)) return 0;
    if (point[0] <= b.rect.x) return 0;
    if (point[0] >= b.rect.x + b.rect.w) return b.text.len;
    const t = std.math.clamp((point[0] - b.rect.x) / b.rect.w, 0, 1);
    var count_it = unicode.graphemes(b.text) catch {
        const idx: usize = @intFromFloat(@round(t * @as(f32, @floatFromInt(b.text.len))));
        return @min(b.text.len, idx);
    };
    var total: usize = 0;
    while (count_it.next() != null) total += 1;
    if (total == 0) return 0;
    const target: usize = @intFromFloat(@round(t * @as(f32, @floatFromInt(total))));
    if (target >= total) return b.text.len;
    var walk = unicode.graphemes(b.text) catch return 0;
    var step_idx: usize = 0;
    var pos: usize = 0;
    while (walk.next()) |g| {
        if (step_idx == target) return pos;
        pos += g.len;
        step_idx += 1;
    }
    return b.text.len;
}

fn graphemeCount(text: []const u8) usize {
    var it = unicode.graphemes(text) catch return text.len;
    var n: usize = 0;
    while (it.next() != null) n += 1;
    return n;
}

pub const Selection = struct {
    blocks: std.ArrayList(Block) = .empty,
    anchor: ?Point = null,
    focus: ?Point = null,
    anchor_span: [2]usize = .{ 0, 0 },
    mode: Mode = .char,
    dragging: bool = false,
    last_click_ms: u64 = 0,
    last_click_at: [2]f32 = .{ 0, 0 },
    click_count: u8 = 0,

    pub fn deinit(s: *Selection, gpa: Allocator) void {
        s.blocks.deinit(gpa);
        s.* = .{};
    }

    pub fn beginFrame(s: *Selection) void {
        s.blocks.clearRetainingCapacity();
    }

    pub fn registerBlock(
        s: *Selection,
        gpa: Allocator,
        id: []const u8,
        rect: Rect,
        text: []const u8,
    ) Allocator.Error!void {
        try s.registerBlockWith(gpa, id, rect, text, .{});
    }

    pub fn registerBlockWith(
        s: *Selection,
        gpa: Allocator,
        id: []const u8,
        rect: Rect,
        text: []const u8,
        callbacks: Callbacks,
    ) Allocator.Error!void {
        try s.blocks.append(gpa, .{
            .id = id,
            .id_hash = hash(0, id),
            .rect = rect,
            .text = text,
            .callbacks = callbacks,
        });
    }

    pub fn clear(s: *Selection) void {
        s.anchor = null;
        s.focus = null;
        s.anchor_span = .{ 0, 0 };
        s.mode = .char;
        s.dragging = false;
    }

    pub fn selectAll(s: *Selection) void {
        if (s.blocks.items.len == 0) return s.clear();
        const first = &s.blocks.items[0];
        const last = &s.blocks.items[s.blocks.items.len - 1];
        s.anchor = .{ .block_hash = first.id_hash, .offset = 0 };
        s.focus = .{ .block_hash = last.id_hash, .offset = last.text.len };
        s.mode = .char;
        s.dragging = false;
    }

    fn indexOfHash(s: *const Selection, h: u64) ?usize {
        for (s.blocks.items, 0..) |b, idx| {
            if (b.id_hash == h) return idx;
        }
        return null;
    }

    fn hitExact(s: *const Selection, point: [2]f32) ?Hit {
        for (s.blocks.items, 0..) |*b, idx| {
            if (!inside(b.rect, point)) continue;
            return .{ .index = idx, .offset = offsetInBlock(b, point) };
        }
        return null;
    }

    fn hitClamped(s: *const Selection, point: [2]f32) ?Hit {
        if (s.blocks.items.len == 0) return null;
        if (s.hitExact(point)) |exact| return exact;
        const first = &s.blocks.items[0];
        if (point[1] < first.rect.y) return .{ .index = 0, .offset = 0 };
        const last_idx = s.blocks.items.len - 1;
        const last = &s.blocks.items[last_idx];
        if (point[1] >= last.rect.y + last.rect.h) {
            return .{ .index = last_idx, .offset = last.text.len };
        }
        var best_idx: usize = 0;
        var best_dy: f32 = std.math.inf(f32);
        var best_dx: f32 = std.math.inf(f32);
        for (s.blocks.items, 0..) |*b, idx| {
            const dy: f32 = if (point[1] < b.rect.y)
                b.rect.y - point[1]
            else if (point[1] > b.rect.y + b.rect.h)
                point[1] - (b.rect.y + b.rect.h)
            else
                0;
            const dx: f32 = if (point[0] < b.rect.x)
                b.rect.x - point[0]
            else if (point[0] > b.rect.x + b.rect.w)
                point[0] - (b.rect.x + b.rect.w)
            else
                0;
            if (dy < best_dy or (dy == best_dy and dx < best_dx)) {
                best_dy = dy;
                best_dx = dx;
                best_idx = idx;
            }
        }
        const blk = &s.blocks.items[best_idx];
        const off = if (point[1] < blk.rect.y)
            0
        else if (point[1] > blk.rect.y + blk.rect.h)
            blk.text.len
        else
            offsetInBlock(blk, point);
        return .{ .index = best_idx, .offset = off };
    }

    pub fn pointerDownTimed(s: *Selection, point: [2]f32, now_ms: u64) bool {
        const repeat = s.last_click_ms != 0 and
            now_ms >= s.last_click_ms and
            (now_ms - s.last_click_ms) < 400 and
            !far(point, s.last_click_at, 6);
        s.click_count = if (repeat) (s.click_count % 3) + 1 else 1;
        s.last_click_ms = now_ms;
        s.last_click_at = point;
        return s.pointerDown(point, s.click_count);
    }

    pub fn pointerDown(s: *Selection, point: [2]f32, clicks: u8) bool {
        const hit = s.hitExact(point) orelse {
            s.clear();
            return false;
        };
        const blk = &s.blocks.items[hit.index];
        s.dragging = true;
        if (clicks >= 3) {
            s.mode = .paragraph;
            s.anchor_span = .{ 0, blk.text.len };
            s.anchor = .{ .block_hash = blk.id_hash, .offset = 0 };
            s.focus = .{ .block_hash = blk.id_hash, .offset = blk.text.len };
        } else if (clicks == 2) {
            const wr = wordRange(blk.text, hit.offset);
            s.mode = .word;
            s.anchor_span = wr;
            s.anchor = .{ .block_hash = blk.id_hash, .offset = wr[0] };
            s.focus = .{ .block_hash = blk.id_hash, .offset = wr[1] };
        } else {
            s.mode = .char;
            s.anchor_span = .{ hit.offset, hit.offset };
            s.anchor = .{ .block_hash = blk.id_hash, .offset = hit.offset };
            s.focus = s.anchor;
        }
        return true;
    }

    pub fn pointerDrag(s: *Selection, point: [2]f32) bool {
        if (!s.dragging) return false;
        const anc = s.anchor orelse return false;
        const ai = s.indexOfHash(anc.block_hash) orelse return false;
        const hit = s.hitClamped(point) orelse return false;
        const fblk = &s.blocks.items[hit.index];
        const ablk = &s.blocks.items[ai];
        switch (s.mode) {
            .char => {
                s.focus = .{ .block_hash = fblk.id_hash, .offset = hit.offset };
            },
            .word => {
                const wr = wordRange(fblk.text, hit.offset);
                const forward = hit.index > ai or (hit.index == ai and wr[1] >= s.anchor_span[1]);
                if (forward) {
                    s.anchor = .{ .block_hash = ablk.id_hash, .offset = s.anchor_span[0] };
                    s.focus = .{ .block_hash = fblk.id_hash, .offset = wr[1] };
                } else {
                    s.anchor = .{ .block_hash = ablk.id_hash, .offset = s.anchor_span[1] };
                    s.focus = .{ .block_hash = fblk.id_hash, .offset = wr[0] };
                }
            },
            .paragraph => {
                if (hit.index >= ai) {
                    s.anchor = .{ .block_hash = ablk.id_hash, .offset = 0 };
                    s.focus = .{ .block_hash = fblk.id_hash, .offset = fblk.text.len };
                } else {
                    s.anchor = .{ .block_hash = ablk.id_hash, .offset = ablk.text.len };
                    s.focus = .{ .block_hash = fblk.id_hash, .offset = 0 };
                }
            },
        }
        return true;
    }

    pub fn pointerUp(s: *Selection) void {
        s.dragging = false;
    }

    fn orderedBounds(s: *const Selection) ?Bounds {
        const anc = s.anchor orelse return null;
        const foc = s.focus orelse return null;
        const ai = s.indexOfHash(anc.block_hash) orelse return null;
        const fi = s.indexOfHash(foc.block_hash) orelse return null;
        const ao = @min(anc.offset, s.blocks.items[ai].text.len);
        const fo = @min(foc.offset, s.blocks.items[fi].text.len);
        if (ai == fi and ao == fo) return null;
        if (ai < fi or (ai == fi and ao <= fo)) {
            return .{ .start_idx = ai, .start_off = ao, .end_idx = fi, .end_off = fo };
        }
        return .{ .start_idx = fi, .start_off = fo, .end_idx = ai, .end_off = ao };
    }

    pub fn hasSelection(s: *const Selection) bool {
        return s.orderedBounds() != null;
    }

    pub fn blockRange(s: *const Selection, block_index: usize) ?[2]usize {
        if (block_index >= s.blocks.items.len) return null;
        const b = s.orderedBounds() orelse return null;
        if (block_index < b.start_idx or block_index > b.end_idx) return null;
        const text_len = s.blocks.items[block_index].text.len;
        const lo: usize = if (block_index == b.start_idx) b.start_off else 0;
        const hi: usize = if (block_index == b.end_idx) b.end_off else text_len;
        if (lo >= hi) return null;
        return .{ lo, hi };
    }

    pub fn blockRects(
        s: *const Selection,
        arena: Allocator,
        block_index: usize,
    ) Allocator.Error![]const Rect {
        const range = s.blockRange(block_index) orelse return &.{};
        const blk = &s.blocks.items[block_index];
        if (blk.callbacks.rects) |f| return f(blk.callbacks.ctx, arena, blk, range);
        const total = graphemeCount(blk.text);
        if (total == 0) return &.{};
        const g0 = graphemeCount(blk.text[0..range[0]]);
        const g1 = graphemeCount(blk.text[0..range[1]]);
        const den: f32 = @floatFromInt(total);
        const x0 = blk.rect.x + blk.rect.w * (@as(f32, @floatFromInt(g0)) / den);
        const x1 = blk.rect.x + blk.rect.w * (@as(f32, @floatFromInt(g1)) / den);
        const out = try arena.alloc(Rect, 1);
        out[0] = .{ .x = x0, .y = blk.rect.y, .w = @max(0, x1 - x0), .h = blk.rect.h };
        return out;
    }

    pub fn copy(s: *const Selection, arena: Allocator) Allocator.Error!?[]u8 {
        const b = s.orderedBounds() orelse return null;
        var total: usize = 0;
        for (b.start_idx .. b.end_idx + 1) |idx| {
            if (idx > b.start_idx) total += 1;
            const txt = s.blocks.items[idx].text;
            const lo: usize = if (idx == b.start_idx) b.start_off else 0;
            const hi: usize = if (idx == b.end_idx) b.end_off else txt.len;
            total += hi - lo;
        }
        if (total == 0) return null;
        const out = try arena.alloc(u8, total);
        var pos: usize = 0;
        for (b.start_idx .. b.end_idx + 1) |idx| {
            if (idx > b.start_idx) {
                out[pos] = '\n';
                pos += 1;
            }
            const txt = s.blocks.items[idx].text;
            const lo: usize = if (idx == b.start_idx) b.start_off else 0;
            const hi: usize = if (idx == b.end_idx) b.end_off else txt.len;
            const seg = txt[lo..hi];
            @memcpy(out[pos .. pos + seg.len], seg);
            pos += seg.len;
        }
        return out;
    }
};

test "selection supports single-block drag and copied output" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var sel: Selection = .{};
    defer sel.deinit(gpa);
    sel.beginFrame();
    try sel.registerBlock(gpa, "p0", .{ .x = 0, .y = 0, .w = 110, .h = 20 }, "Hello world");
    try std.testing.expect(sel.pointerDown(.{ 20, 10 }, 1));
    try std.testing.expect(!sel.hasSelection());
    try std.testing.expect(sel.pointerDrag(.{ 80, 10 }));
    sel.pointerUp();
    try std.testing.expectEqual(@as(?[2]usize, .{ 2, 8 }), sel.blockRange(0));
    const copied = (try sel.copy(arena.allocator())).?;
    try std.testing.expectEqualStrings("llo wo", copied);
}

test "selection supports multi-block cross-paragraph drag and reverse drag" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var sel: Selection = .{};
    defer sel.deinit(gpa);
    sel.beginFrame();
    try sel.registerBlock(gpa, "p0", .{ .x = 0, .y = 0, .w = 100, .h = 20 }, "First line");
    try sel.registerBlock(gpa, "p1", .{ .x = 0, .y = 30, .w = 110, .h = 20 }, "Middle line");
    try sel.registerBlock(gpa, "p2", .{ .x = 0, .y = 60, .w = 90, .h = 20 }, "Last line");
    try std.testing.expect(sel.pointerDown(.{ 60, 10 }, 1));
    try std.testing.expect(sel.pointerDrag(.{ 40, 70 }));
    sel.pointerUp();
    try std.testing.expectEqual(@as(?[2]usize, .{ 6, 10 }), sel.blockRange(0));
    try std.testing.expectEqual(@as(?[2]usize, .{ 0, 11 }), sel.blockRange(1));
    try std.testing.expectEqual(@as(?[2]usize, .{ 0, 4 }), sel.blockRange(2));
    const fwd_txt = (try sel.copy(arena.allocator())).?;
    try std.testing.expectEqualStrings("line\nMiddle line\nLast", fwd_txt);

    try std.testing.expect(sel.pointerDown(.{ 40, 70 }, 1));
    try std.testing.expect(sel.pointerDrag(.{ 60, 10 }));
    sel.pointerUp();
    try std.testing.expectEqual(@as(?[2]usize, .{ 6, 10 }), sel.blockRange(0));
    try std.testing.expectEqual(@as(?[2]usize, .{ 0, 11 }), sel.blockRange(1));
    try std.testing.expectEqual(@as(?[2]usize, .{ 0, 4 }), sel.blockRange(2));
    const rev_txt = (try sel.copy(arena.allocator())).?;
    try std.testing.expectEqualStrings("line\nMiddle line\nLast", rev_txt);
}

test "selection supports double-click word and triple-click paragraph selection" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var sel: Selection = .{};
    defer sel.deinit(gpa);
    sel.beginFrame();
    try sel.registerBlock(gpa, "p0", .{ .x = 0, .y = 0, .w = 110, .h = 20 }, "hello world");
    try sel.registerBlock(gpa, "p1", .{ .x = 0, .y = 30, .w = 110, .h = 20 }, "second item");

    try std.testing.expect(sel.pointerDown(.{ 75, 10 }, 2));
    sel.pointerUp();
    try std.testing.expectEqual(@as(?[2]usize, .{ 6, 11 }), sel.blockRange(0));
    try std.testing.expectEqualStrings("world", (try sel.copy(arena.allocator())).?);

    try std.testing.expect(sel.pointerDown(.{ 25, 40 }, 3));
    sel.pointerUp();
    try std.testing.expect(sel.blockRange(0) == null);
    try std.testing.expectEqual(@as(?[2]usize, .{ 0, 11 }), sel.blockRange(1));
    try std.testing.expectEqualStrings("second item", (try sel.copy(arena.allocator())).?);

    try std.testing.expect(!sel.pointerDown(.{ 200, 200 }, 1));
    try std.testing.expect(!sel.hasSelection());
    try std.testing.expect((try sel.copy(arena.allocator())) == null);
}
