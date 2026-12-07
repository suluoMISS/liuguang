// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const c = @import("c");
const zui = @import("zui");
pub const Weight = enum(u8) { regular, medium, bold };
pub const Align = enum(u8) { start, center, end };
const GlyphKey = struct { slot: u8, px: u16, glyph_id: u32 };
const GlyphEntry = struct {
    page: u32,
    sx: u16,
    sy: u16,
    w: u16,
    h: u16,
    left: i16,
    top: i16,
};
const RunGlyph = struct {
    page: u32,
    pen_x: f32,
    dx: f32,
    dy: f32,
    w: f32,
    h: f32,
    sx: u16,
    sy: u16,
    sw: u16,
    sh: u16,
    adv: f32,
};
const CachedRun = struct {
    width: f32,
    start: u32,
    len: u32,
};
const MAX_CACHED_RUNS: usize = 640;
const FontSlot = struct {
    face: c.FT_Face = null,
    hb: ?*c.hb_font_t = null,
    active_px: u16 = 0,
    alias: ?u8 = null,
};
const patterns = [_][:0]const u8{
    "Inter:weight=regular",
    "Noto Sans CJK SC:weight=regular",
    "Inter:weight=medium",
    "Noto Sans CJK SC:weight=regular",
    "Inter:weight=bold",
    "Noto Sans CJK SC:weight=bold",
};
/// Compact FreeType + HarfBuzz + Fontconfig CJK text engine uploading directly to zui glyph pages.
pub const TextEngine = struct {
    gpa: std.mem.Allocator,
    ft: c.FT_Library = null,
    slots: [patterns.len]FontSlot = @splat(.{}),
    hb_buf: ?*c.hb_buffer_t = null,
    tnum: c.hb_feature_t = undefined,
    scale: f32 = 1.0,
    pages: [4]?u32 = @splat(null),
    page_idx: u8 = 0,
    needs_reset: bool = false,
    shelf_x: u32 = 1,
    shelf_y: u32 = 1,
    shelf_h: u32 = 0,
    cache: std.AutoHashMapUnmanaged(GlyphKey, GlyphEntry) = .empty,
    runs: std.AutoHashMapUnmanaged(u64, CachedRun) = .empty,
    run_glyphs: std.ArrayList(RunGlyph) = .empty,
    quads: std.ArrayList(zui.Quad) = .empty,
    pub fn init(gpa: std.mem.Allocator) !TextEngine {
        var self: TextEngine = .{ .gpa = gpa };
        if (c.FT_Init_FreeType(&self.ft) != 0) return error.FreeTypeInit;
        self.hb_buf = c.hb_buffer_create();
        _ = c.hb_feature_from_string("tnum", -1, &self.tnum);
        _ = c.FcInit();
        self.loadFonts();
        return self;
    }
    pub fn deinit(self: *TextEngine) void {
        self.cache.deinit(self.gpa);
        self.runs.deinit(self.gpa);
        self.run_glyphs.deinit(self.gpa);
        self.quads.deinit(self.gpa);
        for (&self.slots) |*s| {
            if (s.alias != null) continue;
            if (s.hb) |hb| c.hb_font_destroy(hb);
            if (s.face != null) _ = c.FT_Done_Face(s.face);
        }
        if (self.hb_buf) |b| c.hb_buffer_destroy(b);
        if (self.ft != null) _ = c.FT_Done_FreeType(self.ft);
    }
    fn dropAllPages(self: *TextEngine, atlas: *zui.Atlas) void {
        for (&self.pages) |*p| {
            if (p.*) |id| {
                atlas.glyphDrop(id);
                p.* = null;
            }
        }
        self.page_idx = 0;
        self.needs_reset = false;
        self.cache.clearRetainingCapacity();
        self.clearRuns();
        self.shelf_x = 1;
        self.shelf_y = 1;
        self.shelf_h = 0;
    }
    pub fn beginFrame(self: *TextEngine, atlas: *zui.Atlas) void {
        if (self.needs_reset) self.dropAllPages(atlas);
    }
    pub fn setScale(self: *TextEngine, atlas: *zui.Atlas, scale: f32) void {
        if (@abs(self.scale - scale) < 0.01) return;
        self.scale = scale;
        self.dropAllPages(atlas);
    }
    pub fn clearRuns(self: *TextEngine) void {
        self.runs.clearRetainingCapacity();
        self.run_glyphs.clearRetainingCapacity();
    }
    pub fn trimIdle(self: *TextEngine) void {
        if (self.runs.count() > 256) self.clearRuns();
    }
    fn loadFonts(self: *TextEngine) void {
        var matched_paths: [patterns.len][512]u8 = undefined;
        var matched_lens: [patterns.len]usize = @splat(0);
        var matched_indices: [patterns.len]c_int = @splat(0);
        var path_buf: [512]u8 = undefined;
        for (patterns, 0..) |pat_str, idx| {
            const m = matchFont(&path_buf, pat_str) orelse matchFont(&path_buf, if (idx % 2 == 1) "sans-serif:charset=4e2d" else "sans-serif") orelse continue;
            // Deduplicate identical (path, index) faces so large CJK .ttc collections are not mmap'd multiple times.
            var dup_slot: ?u8 = null;
            for (0..idx) |prev| {
                if (matched_lens[prev] == m.path.len and matched_indices[prev] == m.index and
                    std.mem.eql(u8, matched_paths[prev][0..matched_lens[prev]], m.path))
                {
                    dup_slot = self.slots[prev].alias orelse @as(u8, @intCast(prev));
                    break;
                }
            }
            if (dup_slot) |ds| {
                self.slots[idx].alias = ds;
                self.slots[idx].face = self.slots[ds].face;
                self.slots[idx].hb = self.slots[ds].hb;
                continue;
            }
            var face: c.FT_Face = null;
            if (c.FT_New_Face(self.ft, m.path.ptr, @intCast(m.index), &face) != 0 or face == null) continue;
            self.slots[idx].face = face;
            self.slots[idx].hb = c.hb_ft_font_create_referenced(face);
            const n = @min(matched_paths[idx].len, m.path.len);
            matched_lens[idx] = if (std.fmt.bufPrint(matched_paths[idx][0..n], "{s}", .{m.path[0..n]})) |s| s.len else |_| 0;
            matched_indices[idx] = m.index;
        }
        c.FcFini();
    }
    fn resolveSlot(self: *const TextEngine, slot_idx: u8) u8 {
        return self.slots[slot_idx].alias orelse slot_idx;
    }
    fn activate(self: *TextEngine, slot_in: u8, px: u16) bool {
        const slot_idx = self.resolveSlot(slot_in);
        var s = &self.slots[slot_idx];
        if (s.face == null or s.hb == null) return false;
        if (s.active_px == px) return true;
        if (c.FT_Set_Pixel_Sizes(s.face, 0, px) != 0) return false;
        c.hb_ft_font_changed(s.hb.?);
        s.active_px = px;
        return true;
    }
    fn pickSlot(self: *const TextEngine, cp: u21, weight: Weight) u8 {
        const base: u8 = switch (weight) {
            .regular => 0,
            .medium => 2,
            .bold => 4,
        };
        const r_base = self.resolveSlot(base);
        if (self.slots[r_base].face != null and c.FT_Get_Char_Index(self.slots[r_base].face, cp) != 0) {
            return r_base;
        }
        const r_cjk = self.resolveSlot(base + 1);
        if (self.slots[r_cjk].face != null and c.FT_Get_Char_Index(self.slots[r_cjk].face, cp) != 0) {
            return r_cjk;
        }
        const r_fb = self.resolveSlot(1);
        if (self.slots[r_fb].face != null and c.FT_Get_Char_Index(self.slots[r_fb].face, cp) != 0) return r_fb;
        return r_base;
    }
    fn runKey(text: []const u8, px: u16, weight: Weight) u64 {
        var h = std.hash.Wyhash.init((@as(u64, px) << 8) | @backingInt(weight));
        h.update(text);
        return h.final();
    }
    pub fn measure(self: *TextEngine, text: []const u8, size_lp: f32, weight: Weight) f32 {
        if (text.len == 0) return 0;
        const px: u16 = @max(6, @as(u16, @intFromFloat(@round(size_lp * self.scale))));
        if (self.runs.get(runKey(text, px, weight))) |hit| return hit.width;
        var pen: i32 = 0;
        var it = std.unicode.Utf8View.initUnchecked(text).iterator();
        var seg_start: usize = 0;
        var cur_slot: ?u8 = null;
        while (it.nextCodepointSlice()) |cp_slice| {
            const cp = std.unicode.utf8Decode(cp_slice) catch ' ';
            const sl = self.pickSlot(cp, weight);
            if (cur_slot != null and cur_slot.? != sl) {
                pen += self.shapeAdvance(cur_slot.?, px, text[seg_start .. it.i - cp_slice.len]);
                seg_start = it.i - cp_slice.len;
            }
            cur_slot = sl;
        }
        if (cur_slot) |sl| pen += self.shapeAdvance(sl, px, text[seg_start..]);
        return @as(f32, @floatFromInt(pen)) / 64.0 / self.scale;
    }
    /// O(log L) prefix fit over UTF-8 codepoint boundaries (avoids O(L^2) shaping on wrapped text).
    pub fn fitPrefix(self: *TextEngine, text: []const u8, max_w: f32, size_lp: f32, weight: Weight) usize {
        if (text.len == 0 or self.measure(text, size_lp, weight) <= max_w) return text.len;
        var offsets: [256]usize = undefined;
        var n: usize = 0;
        var it = std.unicode.Utf8View.initUnchecked(text).iterator();
        while (it.nextCodepointSlice()) |_| {
            if (n >= offsets.len) break;
            offsets[n] = it.i;
            n += 1;
        }
        if (n == 0) return text.len;
        var lo: usize = 0;
        var hi: usize = n;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (self.measure(text[0..offsets[mid]], size_lp, weight) <= max_w) lo = mid + 1 else hi = mid;
        }
        return if (lo > 0) offsets[lo - 1] else offsets[0];
    }
    fn shapeAdvance(self: *TextEngine, slot: u8, px: u16, seg: []const u8) i32 {
        if (seg.len == 0 or !self.activate(slot, px)) return 0;
        const buf = self.hb_buf orelse return 0;
        c.hb_buffer_clear_contents(buf);
        c.hb_buffer_add_utf8(buf, seg.ptr, @intCast(seg.len), 0, @intCast(seg.len));
        c.hb_buffer_guess_segment_properties(buf);
        c.hb_shape(self.slots[slot].hb.?, buf, &self.tnum, 1);
        var len: c_uint = 0;
        const pos = c.hb_buffer_get_glyph_positions(buf, &len);
        var adv: i32 = 0;
        for (0..len) |i| adv += pos[i].x_advance;
        return adv;
    }
    fn getOrShapeRun(self: *TextEngine, atlas: *zui.Atlas, text: []const u8, px: u16, weight: Weight) CachedRun {
        const key = runKey(text, px, weight);
        if (self.runs.get(key)) |hit| return hit;
        const start: u32 = @intCast(self.run_glyphs.items.len);
        var pen_x: f32 = 0.0;
        var it = std.unicode.Utf8View.initUnchecked(text).iterator();
        var seg_start: usize = 0;
        var cur_slot: ?u8 = null;
        while (it.nextCodepointSlice()) |cp_slice| {
            const cp = std.unicode.utf8Decode(cp_slice) catch ' ';
            const sl = self.pickSlot(cp, weight);
            if (cur_slot != null and cur_slot.? != sl) {
                self.shapeSegmentIntoCache(atlas, cur_slot.?, px, text[seg_start .. it.i - cp_slice.len], &pen_x);
                seg_start = it.i - cp_slice.len;
            }
            cur_slot = sl;
        }
        if (cur_slot) |sl| self.shapeSegmentIntoCache(atlas, sl, px, text[seg_start..], &pen_x);
        const run: CachedRun = .{
            .width = pen_x,
            .start = start,
            .len = @as(u32, @intCast(self.run_glyphs.items.len)) - start,
        };
        self.runs.put(self.gpa, key, run) catch {};
        return run;
    }
    fn shapeSegmentIntoCache(self: *TextEngine, atlas: *zui.Atlas, slot: u8, px: u16, seg: []const u8, pen_x: *f32) void {
        if (seg.len == 0 or !self.activate(slot, px)) return;
        const buf = self.hb_buf orelse return;
        c.hb_buffer_clear_contents(buf);
        c.hb_buffer_add_utf8(buf, seg.ptr, @intCast(seg.len), 0, @intCast(seg.len));
        c.hb_buffer_guess_segment_properties(buf);
        c.hb_shape(self.slots[slot].hb.?, buf, &self.tnum, 1);
        var len: c_uint = 0;
        const infos = c.hb_buffer_get_glyph_infos(buf, &len);
        const pos = c.hb_buffer_get_glyph_positions(buf, &len);
        const inv_s = 1.0 / self.scale;
        for (0..len) |i| {
            const gid = infos[i].codepoint;
            const adv = @as(f32, @floatFromInt(pos[i].x_advance)) / 64.0 * inv_s;
            if (self.rasterGlyph(atlas, slot, px, gid)) |g| {
                self.run_glyphs.append(self.gpa, .{
                    .page = g.page,
                    .pen_x = pen_x.*,
                    .dx = @as(f32, @floatFromInt(pos[i].x_offset)) / 64.0 * inv_s + @as(f32, @floatFromInt(g.left)) * inv_s,
                    .dy = -@as(f32, @floatFromInt(pos[i].y_offset)) / 64.0 * inv_s - @as(f32, @floatFromInt(g.top)) * inv_s,
                    .w = @as(f32, @floatFromInt(g.w)) * inv_s,
                    .h = @as(f32, @floatFromInt(g.h)) * inv_s,
                    .sx = g.sx,
                    .sy = g.sy,
                    .sw = g.w,
                    .sh = g.h,
                    .adv = adv,
                }) catch {};
            }
            pen_x.* += adv;
        }
    }
    pub fn draw(
        self: *TextEngine,
        atlas: *zui.Atlas,
        scene: *zui.Scene,
        rect: zui.Rect,
        text: []const u8,
        size_lp: f32,
        weight: Weight,
        alignment: Align,
        color: zui.Color,
    ) void {
        if (text.len == 0 or rect.w <= 1) return;
        if (self.runs.count() >= MAX_CACHED_RUNS or self.run_glyphs.items.len > 16384) self.clearRuns();
        const px: u16 = @max(6, @as(u16, @intFromFloat(@round(size_lp * self.scale))));
        const run = self.getOrShapeRun(atlas, text, px, weight);
        const overflows = run.width > rect.w + 1.0;
        const ell_run: CachedRun = if (overflows) self.getOrShapeRun(atlas, "…", px, weight) else .{ .width = 0, .start = 0, .len = 0 };
        if (run.start + run.len > self.run_glyphs.items.len) return;
        const start_x: f32 = switch (alignment) {
            .start => rect.x,
            .center => rect.x + (rect.w - @min(run.width, rect.w)) * 0.5,
            .end => rect.x + rect.w - @min(run.width, rect.w),
        };
        const baseline_y = rect.y + (rect.h + size_lp * 0.72) * 0.5;
        const max_adv = if (overflows and rect.w > ell_run.width + 6.0) rect.w - ell_run.width else rect.w;
        const inv_s = 1.0 / self.scale;
        self.quads.clearRetainingCapacity();
        var cur_page: ?u32 = null;
        var pen_end: f32 = 0.0;
        var truncated = false;
        const glyphs = self.run_glyphs.items[run.start .. run.start + run.len];
        for (glyphs) |g| {
            if (g.pen_x + g.adv > max_adv + 1.0) {
                truncated = true;
                break;
            }
            if (g.sw > 0 and g.sh > 0) {
                if (cur_page != null and cur_page.? != g.page and self.quads.items.len > 0) {
                    scene.item(0, .{ .glyphs = .{ .page = cur_page.?, .quads = self.quads.items, .color = color } });
                    self.quads.clearRetainingCapacity();
                }
                cur_page = g.page;
                const gx = @round((start_x + g.pen_x + g.dx) * self.scale) * inv_s;
                const gy = @round((baseline_y + g.dy) * self.scale) * inv_s;
                self.quads.append(self.gpa, .{
                    .dest = .{ .x = gx, .y = gy, .w = g.w, .h = g.h },
                    .source = .{ .x = @floatFromInt(g.sx), .y = @floatFromInt(g.sy), .w = @floatFromInt(g.sw), .h = @floatFromInt(g.sh) },
                }) catch {};
            }
            pen_end = g.pen_x + g.adv;
        }
        if (truncated and overflows and rect.w > ell_run.width + 6.0 and ell_run.start + ell_run.len <= self.run_glyphs.items.len) {
            for (self.run_glyphs.items[ell_run.start .. ell_run.start + ell_run.len]) |g| {
                if (g.sw > 0 and g.sh > 0) {
                    if (cur_page != null and cur_page.? != g.page and self.quads.items.len > 0) {
                        scene.item(0, .{ .glyphs = .{ .page = cur_page.?, .quads = self.quads.items, .color = color } });
                        self.quads.clearRetainingCapacity();
                    }
                    cur_page = g.page;
                    const gx = @round((start_x + pen_end + g.pen_x + g.dx) * self.scale) * inv_s;
                    const gy = @round((baseline_y + g.dy) * self.scale) * inv_s;
                    self.quads.append(self.gpa, .{
                        .dest = .{ .x = gx, .y = gy, .w = g.w, .h = g.h },
                        .source = .{ .x = @floatFromInt(g.sx), .y = @floatFromInt(g.sy), .w = @floatFromInt(g.sw), .h = @floatFromInt(g.sh) },
                    }) catch {};
                }
            }
        }
        if (self.quads.items.len > 0) {
            if (cur_page) |pg_id| {
                scene.item(0, .{ .glyphs = .{ .page = pg_id, .quads = self.quads.items, .color = color } });
            }
        }
    }
    fn rasterGlyph(self: *TextEngine, atlas: *zui.Atlas, slot_in: u8, px: u16, gid: u32) ?GlyphEntry {
        const slot = self.resolveSlot(slot_in);
        const key: GlyphKey = .{ .slot = slot, .px = px, .glyph_id = gid };
        if (self.cache.get(key)) |hit| return hit;
        const face = self.slots[slot].face orelse return null;
        if (c.FT_Load_Glyph(face, gid, c.FT_LOAD_RENDER | c.FT_LOAD_TARGET_LIGHT) != 0) return null;
        const g = face.*.glyph;
        const bm = g.*.bitmap;
        const bw: u32 = bm.width;
        const bh: u32 = bm.rows;
        if (bw == 0 or bh == 0 or bm.buffer == null) {
            const empty: GlyphEntry = .{ .page = self.pages[self.page_idx] orelse 0, .sx = 0, .sy = 0, .w = 0, .h = 0, .left = 0, .top = 0 };
            self.cache.put(self.gpa, key, empty) catch {};
            return empty;
        }
        if (self.pages[self.page_idx] == null) {
            self.pages[self.page_idx] = atlas.glyphPage(false) orelse return null;
        }
        if (self.shelf_x + bw + 1 >= zui.glyph_side) {
            self.shelf_x = 1;
            self.shelf_y += self.shelf_h + 1;
            self.shelf_h = 0;
        }
        if (self.shelf_y + bh + 1 >= zui.glyph_side) {
            // Advance to next free layer inside ZUI's existing 4-layer glyph array (0 extra VRAM);
            // never clear cache/runs mid-frame (prevents quad corruption & u32 underflow).
            if (self.page_idx + 1 < self.pages.len) {
                self.page_idx += 1;
                self.pages[self.page_idx] = atlas.glyphPage(false) orelse {
                    self.needs_reset = true;
                    return null;
                };
                self.shelf_x = 1;
                self.shelf_y = 1;
                self.shelf_h = 0;
            } else {
                self.needs_reset = true;
                return null;
            }
        }
        const pg_id = self.pages[self.page_idx] orelse return null;
        const sx = self.shelf_x;
        const sy = self.shelf_y;
        const pitch: u32 = @intCast(@abs(bm.pitch));
        const slice = bm.buffer[0 .. pitch * bh];
        atlas.glyphUpdate(pg_id, sx, sy, bw, bh, slice, pitch);
        self.shelf_x += bw + 1;
        if (bh > self.shelf_h) self.shelf_h = bh;
        const entry: GlyphEntry = .{
            .page = pg_id,
            .sx = @intCast(sx),
            .sy = @intCast(sy),
            .w = @intCast(bw),
            .h = @intCast(bh),
            .left = @intCast(g.*.bitmap_left),
            .top = @intCast(g.*.bitmap_top),
        };
        self.cache.put(self.gpa, key, entry) catch {};
        return entry;
    }
};
const FontMatch = struct { path: [:0]const u8, index: c_int };
fn matchFont(buf: *[512]u8, pat_str: [:0]const u8) ?FontMatch {
    const pat = c.FcNameParse(pat_str.ptr) orelse return null;
    defer c.FcPatternDestroy(pat);
    _ = c.FcConfigSubstitute(null, pat, c.FcMatchPattern);
    c.FcDefaultSubstitute(pat);
    var res: c.FcResult = c.FcResultMatch;
    const match = c.FcFontMatch(null, pat, &res) orelse return null;
    defer c.FcPatternDestroy(match);
    var file: [*c]c.FcChar8 = null;
    if (c.FcPatternGetString(match, c.FC_FILE, 0, &file) != c.FcResultMatch or file == null) return null;
    var face_idx: c_int = 0;
    _ = c.FcPatternGetInteger(match, c.FC_INDEX, 0, &face_idx);
    const span = std.mem.span(@as([*:0]const u8, @ptrCast(file)));
    const z = std.fmt.bufPrintSentinel(buf, "{s}", .{span}, 0) catch return null;
    return .{ .path = z, .index = face_idx };
}
