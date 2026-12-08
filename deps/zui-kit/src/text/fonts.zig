// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const c = @import("text_c");
const stacks = @import("../tokens.zig").font;
pub const windows = @import("builtin").os.tag == .windows;
const lookup = switch (@import("builtin").os.tag) {
    .windows => @import("directwrite.zig"),
    .macos => @import("coretext.zig"),
    else => @import("fontconfig.zig"),
};

const Allocator = std.mem.Allocator;

pub const Face = struct {
    ft: c.FT_Face,
    hb: *c.hb_font_t,
    data: []const u8,
    path: []u8,
    index: c_int,
    color: bool,
    scalable: bool,
    han: bool,
    size: u32 = 0,
    strike: i32 = -1,
};

pub const Entry = struct {
    path: []const u8,
    index: c_int,
    cover: lookup.Cover,
    color: bool,
    face: i32 = -1,
};

pub const Found = struct { set: lookup.Set, entries: std.ArrayList(Entry) };

pub const Bundled = struct {
    face_index: usize,
    family: []u8,
    weight: u16,
    italic: bool,
    owned_bytes: ?[]u8 = null,
};

const Chain = struct {
    hash: u64,
    weight: u16,
    italic: bool,
    found: ?Found,
    bundled_faces: std.ArrayList(usize) = .empty,
    covered: std.AutoHashMapUnmanaged(u32, i32) = .empty,
    ascii_face: i32 = -2,
};

pub const Fonts = struct {
    gpa: Allocator,
    library: c.FT_Library,
    system: lookup.System,
    faces: std.ArrayList(Face) = .empty,
    bundled: std.ArrayList(Bundled) = .empty,
    chains: std.ArrayList(Chain) = .empty,
    skin: std.heap.ArenaAllocator,
    family: []const u8 = "",
    ui: stacks.Families = stacks.ui,
    jp: stacks.Families = stacks.jp,
    ellipsis_face: u16 = std.math.maxInt(u16),
    ellipsis_scale: c_int = 0,
    ellipsis_spacing: f32 = 0,
    ellipsis_id: u32 = 0,
    ellipsis_advance: f32 = 0,

    pub fn init(gpa: Allocator) error{Unavailable}!Fonts {
        var found: lookup.System = try .init();
        var library: c.FT_Library = null;
        if (c.FT_Init_FreeType(&library) != 0) {
            found.deinit();
            return error.Unavailable;
        }
        return .{ .gpa = gpa, .library = library, .system = found, .skin = .init(gpa) };
    }

    pub fn deinit(f: *Fonts) void {
        f.dropChains();
        f.chains.deinit(f.gpa);
        for (f.faces.items) |face| {
            _ = c.FT_Done_Face(face.ft);
            c.hb_font_destroy(face.hb);
            f.gpa.free(face.path);
        }
        f.faces.deinit(f.gpa);
        for (f.bundled.items) |entry| {
            f.gpa.free(entry.family);
            if (entry.owned_bytes) |buf| f.gpa.free(buf);
        }
        f.bundled.deinit(f.gpa);
        _ = c.FT_Done_FreeType(f.library);
        f.system.deinit();
        f.skin.deinit();
    }

    pub fn release(f: *Fonts) void {
        if (windows) return;
        for (f.faces.items) |face| {
            const start = @constCast(face.data.ptr);
            if (face.data.len == 0 or @intFromPtr(start) % std.heap.pageSize() != 0) continue;
            inline for (.{ std.posix.MADV.RANDOM, std.posix.MADV.DONTNEED }) |advice| {
                std.posix.madvise(@ptrCast(@alignCast(start)), face.data.len, advice) catch |err|
                    std.log.scoped(.fonts).warn("font pages stay resident: {t}", .{err});
            }
        }
        if (@import("builtin").os.tag == .linux) releaseCaches();
    }

    fn releaseCaches() void {
        const linux = std.os.linux;
        const fd_rc = linux.open("/proc/self/maps", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        if (linux.errno(fd_rc) != .SUCCESS) return;
        const fd: i32 = @intCast(fd_rc);
        defer _ = linux.close(fd);
        var buf: [4096]u8 = undefined;
        var kept: usize = 0;
        while (true) {
            const rc = linux.read(fd, buf[kept..].ptr, buf.len - kept);
            const got = if (linux.errno(rc) == .SUCCESS) rc else 0;
            const end = kept + got;
            var pos: usize = 0;
            while (std.mem.indexOfScalarPos(u8, buf[0..end], pos, '\n')) |nl| : (pos = nl + 1) {
                const line = buf[pos..nl];
                if (!isCacheMap(line)) continue;
                const dash = std.mem.indexOfScalar(u8, line, '-') orelse continue;
                const space = std.mem.indexOfScalarPos(u8, line, dash + 1, ' ') orelse continue;
                const lo = std.fmt.parseInt(usize, line[0..dash], 16) catch continue;
                const hi = std.fmt.parseInt(usize, line[dash + 1 .. space], 16) catch continue;
                if (hi > lo) _ = linux.madvise(@ptrFromInt(lo), hi - lo, linux.MADV.DONTNEED);
            }
            if (got == 0) break;
            kept = if (pos < end) end - pos else 0;
            if (kept == buf.len) {
                kept = 0;
            } else if (kept > 0) std.mem.copyForwards(u8, buf[0..kept], buf[pos..end]);
        }
    }

    pub fn dropChains(f: *Fonts) void {
        for (f.chains.items) |*held| {
            held.covered.deinit(f.gpa);
            held.bundled_faces.deinit(f.gpa);
            if (held.found) |*found| {
                f.system.drop(f.gpa, found.*);
                found.entries.deinit(f.gpa);
            }
        }
        f.chains.clearRetainingCapacity();
    }

    pub fn registerFontBytes(f: *Fonts, bytes: []const u8) !void {
        if (bytes.len == 0) return error.InvalidFont;
        const owned = try f.gpa.dupe(u8, bytes);
        var stored = false;
        errdefer if (!stored) f.gpa.free(owned);
        const blob = c.hb_blob_create(
            @ptrCast(owned.ptr),
            @intCast(owned.len),
            c.HB_MEMORY_MODE_READONLY,
            null,
            null,
        ) orelse return error.Unavailable;
        defer c.hb_blob_destroy(blob);
        try f.registerBlob(blob, owned, "", owned, &stored);
        f.system.registerBytes(owned);
        f.dropChains();
        f.ellipsis_face = std.math.maxInt(u16);
    }

    pub fn registerFontFile(f: *Fonts, path: []const u8) !void {
        if (path.len == 0) return error.InvalidFont;
        f.system.registerFile(f.gpa, path);
        const c_path = try f.gpa.dupeSentinel(u8, path, 0);
        defer f.gpa.free(c_path);
        const blob = c.hb_blob_create_from_file_or_fail(c_path) orelse return error.FileNotFound;
        defer c.hb_blob_destroy(blob);
        var length: c_uint = 0;
        const raw: [*]const u8 = @ptrCast(c.hb_blob_get_data(blob, &length) orelse
            return error.InvalidFont);
        var stored = false;
        try f.registerBlob(blob, raw[0..length], path, null, &stored);
        f.dropChains();
        f.ellipsis_face = std.math.maxInt(u16);
    }

    fn registerBlob(
        f: *Fonts,
        blob: *c.hb_blob_t,
        bytes: []const u8,
        path: []const u8,
        owned_bytes: ?[]u8,
        stored: *bool,
    ) !void {
        var total_faces: c_long = 1;
        var idx: c_long = 0;
        while (idx < total_faces) : (idx += 1) {
            var ft: c.FT_Face = null;
            if (c.FT_New_Memory_Face(
                f.library,
                bytes.ptr,
                @intCast(bytes.len),
                idx,
                &ft,
            ) != 0) {
                if (idx == 0) return error.InvalidFont;
                break;
            }
            if (idx == 0 and ft.*.num_faces > 1) total_faces = ft.*.num_faces;
            const hb_face = c.hb_face_create(blob, @intCast(idx));
            const font = c.hb_font_create(hb_face) orelse {
                c.hb_face_destroy(hb_face);
                _ = c.FT_Done_Face(ft);
                return error.Unavailable;
            };
            c.hb_face_destroy(hb_face);
            const path_copy = f.gpa.dupe(u8, path) catch |err| {
                c.hb_font_destroy(font);
                _ = c.FT_Done_Face(ft);
                return err;
            };
            const fam_raw: []const u8 = if (ft.*.family_name != null)
                std.mem.span(ft.*.family_name)
            else
                "";
            const fam_copy = f.gpa.dupe(u8, fam_raw) catch |err| {
                f.gpa.free(path_copy);
                c.hb_font_destroy(font);
                _ = c.FT_Done_Face(ft);
                return err;
            };
            const face_index = f.faces.items.len;
            f.faces.append(f.gpa, .{
                .ft = ft,
                .hb = font,
                .data = &.{},
                .path = path_copy,
                .index = @intCast(idx),
                .color = ft.*.face_flags & (1 << 14) != 0,
                .scalable = ft.*.face_flags & 1 != 0,
                .han = c.FT_Get_Char_Index(ft, 0x4E00) != 0,
            }) catch |err| {
                f.gpa.free(fam_copy);
                f.gpa.free(path_copy);
                c.hb_font_destroy(font);
                _ = c.FT_Done_Face(ft);
                return err;
            };
            const is_italic = (ft.*.style_flags & 1) != 0;
            const is_bold = (ft.*.style_flags & 2) != 0;
            const take_owned = if (!stored.*) owned_bytes else null;
            f.bundled.append(f.gpa, .{
                .face_index = face_index,
                .family = fam_copy,
                .weight = if (is_bold) 700 else 400,
                .italic = is_italic,
                .owned_bytes = take_owned,
            }) catch |err| {
                f.gpa.free(fam_copy);
                return err;
            };
            if (take_owned != null) stored.* = true;
        }
    }

    pub fn chain(f: *Fonts, families: []const []const u8, weight: u16, locale: []const u8) ?usize {
        return f.chainStyled(families, weight, false, locale);
    }

    pub fn chainStyled(
        f: *Fonts,
        families: []const []const u8,
        weight: u16,
        italic: bool,
        locale: []const u8,
    ) ?usize {
        var tags = std.mem.splitScalar(u8, locale, '-');
        const tag = tags.first();
        const japanese = std.mem.eql(u8, tag, "ja");
        const cjk = japanese or std.mem.eql(u8, tag, "zh") or std.mem.eql(u8, tag, "ko");
        const lang = if (cjk) locale else "";
        const names = if (families.len != 0) families else if (japanese) f.jp else f.ui;
        const seed = @as(u64, weight) | (@as(u64, @intFromBool(italic)) << 16);
        var hasher = std.hash.Wyhash.init(seed);
        for (names) |name| hasher.update(name);
        hasher.update(lang);
        const hash = hasher.final();
        for (f.chains.items, 0..) |held, index| if (held.hash == hash) return index;
        var matched: std.ArrayList(usize) = .empty;
        errdefer matched.deinit(f.gpa);
        f.matchBundled(&matched, names, weight, italic);
        var found = f.system.chain(f.gpa, names, weight, italic, lang);
        if (found == null and matched.items.len == 0 and f.bundled.items.len == 0) {
            matched.deinit(f.gpa);
            return null;
        }
        f.chains.append(f.gpa, .{
            .hash = hash,
            .weight = if (weight == 0) 400 else weight,
            .italic = italic,
            .found = found,
            .bundled_faces = matched,
        }) catch {
            matched.deinit(f.gpa);
            if (found) |*fd| {
                f.system.drop(f.gpa, fd.*);
                fd.entries.deinit(f.gpa);
            }
            return null;
        };
        return f.chains.items.len - 1;
    }

    fn matchBundled(
        f: *const Fonts,
        out: *std.ArrayList(usize),
        families: []const []const u8,
        weight: u16,
        italic: bool,
    ) void {
        if (f.bundled.items.len == 0) return;
        const target_w: i32 = if (weight == 0) 400 else weight;
        for (families) |raw| {
            const name = std.mem.trim(u8, raw, " \t\"'");
            if (name.len == 0) continue;
            var best_idx: ?usize = null;
            var best_score: i32 = std.math.maxInt(i32);
            for (f.bundled.items) |entry| {
                if (!std.ascii.eqlIgnoreCase(entry.family, name)) continue;
                const slant_pen: i32 = if (entry.italic == italic) 0 else 1000;
                const diff = @as(i32, entry.weight) - target_w;
                const score = slant_pen + (if (diff < 0) -diff else diff);
                if (score < best_score) {
                    best_score = score;
                    best_idx = entry.face_index;
                }
            }
            if (best_idx) |fi| {
                const seen = for (out.items) |prev| {
                    if (prev == fi) break true;
                } else false;
                if (!seen) out.append(f.gpa, fi) catch {};
            }
        }
    }

    pub fn asciiFace(f: *Fonts, chain_index: usize) ?usize {
        const ch = &f.chains.items[chain_index];
        if (ch.ascii_face != -2) return if (ch.ascii_face < 0) null else @intCast(ch.ascii_face);
        ch.ascii_face = -1;
        const primary = f.covering(chain_index, ' ', false) orelse return null;
        if (ch.bundled_faces.items.len > 0 and ch.bundled_faces.items[0] == primary) {
            const face = &f.faces.items[primary];
            if (face.color) return null;
            for (0x20..0x7f) |cp| if (c.FT_Get_Char_Index(face.ft, @intCast(cp)) == 0) return null;
            ch.ascii_face = @intCast(primary);
            return primary;
        }
        const found = ch.found orelse return null;
        if (found.entries.items.len == 0) return null;
        const e = found.entries.items[0];
        if (e.color or f.open(chain_index, 0) != primary) return null;
        for (0x20..0x7f) |cp| if (!lookup.covers(e.cover, @intCast(cp))) return null;
        ch.ascii_face = @intCast(primary);
        return primary;
    }

    pub fn covering(f: *Fonts, chain_index: usize, scalar: u21, emoji: bool) ?usize {
        const chain_ptr = &f.chains.items[chain_index];
        const key = (@as(u32, scalar) << 1) | @intFromBool(emoji);
        if (chain_ptr.covered.get(key)) |known| return if (known < 0) null else @intCast(known);
        var bundled_other: ?usize = null;
        for (chain_ptr.bundled_faces.items) |fi| {
            const face = &f.faces.items[fi];
            if (c.FT_Get_Char_Index(face.ft, scalar) == 0) continue;
            if (face.color != emoji) {
                if (bundled_other == null) bundled_other = fi;
                continue;
            }
            chain_ptr.covered.put(f.gpa, key, @intCast(fi)) catch {};
            return fi;
        }
        var face_out: ?usize = null;
        if (chain_ptr.found) |*sys_found| {
            var other: ?usize = null;
            var found: ?usize = null;
            for (sys_found.entries.items, 0..) |entry, position| {
                if (!lookup.covers(entry.cover, scalar)) continue;
                if (entry.color != emoji) {
                    if (other == null) other = position;
                    continue;
                }
                found = position;
                break;
            }
            if (found == null and (other == null or emoji)) {
                found = f.system.fallback(f.gpa, sys_found, scalar);
            }
            if (found) |pos| {
                face_out = f.open(chain_index, pos);
            } else if (other) |pos| {
                face_out = f.open(chain_index, pos);
            }
        }
        if (face_out == null) {
            var best_fb: ?usize = null;
            var best_score: i32 = std.math.maxInt(i32);
            const target_w: i32 = chain_ptr.weight;
            for (f.bundled.items) |entry| {
                const face = &f.faces.items[entry.face_index];
                if (c.FT_Get_Char_Index(face.ft, scalar) == 0) continue;
                const color_pen: i32 = if (face.color == emoji) 0 else 2000;
                const slant_pen: i32 = if (entry.italic == chain_ptr.italic) 0 else 1000;
                const diff = @as(i32, entry.weight) - target_w;
                const score = color_pen + slant_pen + (if (diff < 0) -diff else diff);
                if (score < best_score) {
                    best_score = score;
                    best_fb = entry.face_index;
                }
            }
            face_out = best_fb orelse bundled_other;
        }
        if (face_out == null) {
            if (chain_ptr.bundled_faces.items.len > 0) {
                face_out = chain_ptr.bundled_faces.items[0];
            } else if (chain_ptr.found != null and chain_ptr.found.?.entries.items.len > 0) {
                face_out = f.open(chain_index, 0);
            } else if (f.bundled.items.len > 0) {
                face_out = f.bundled.items[0].face_index;
            }
        }
        chain_ptr.covered.put(f.gpa, key, if (face_out) |index| @intCast(index) else -1) catch {};
        return face_out;
    }

    fn open(f: *Fonts, chain_index: usize, position: usize) ?usize {
        const found = &(f.chains.items[chain_index].found orelse return null);
        const entry = &found.entries.items[position];
        if (entry.face >= 0) return @intCast(entry.face);
        if (entry.face == -2) return null;
        entry.face = -2;
        var same: ?*c.hb_face_t = null;
        for (f.faces.items, 0..) |held, index| {
            if (!std.mem.eql(u8, held.path, entry.path)) continue;
            same = c.hb_font_get_face(held.hb);
            if (held.index != entry.index) continue;
            entry.face = @intCast(index);
            return index;
        }
        var buffer: [1024]u8 = undefined;
        const path = zero(&buffer, entry.path);
        const shared = if (same) |owner| c.hb_face_reference_blob(owner) else null;
        const blob = shared orelse c.hb_blob_create_from_file_or_fail(path) orelse return null;
        var length: c_uint = 0;
        const bytes: [*]const u8 = @ptrCast(c.hb_blob_get_data(blob, &length) orelse {
            c.hb_blob_destroy(blob);
            return null;
        });
        var ft: c.FT_Face = null;
        if (c.FT_New_Memory_Face(f.library, bytes, @intCast(length), entry.index, &ft) != 0) {
            c.hb_blob_destroy(blob);
            return null;
        }
        const hb_face = c.hb_face_create(blob, @intCast(entry.index & 0xffff));
        const font = c.hb_font_create(hb_face).?;
        c.hb_face_destroy(hb_face);
        c.hb_blob_destroy(blob);
        const instance = entry.index >> 16;
        if (instance > 0) c.hb_font_set_var_named_instance(font, @intCast(instance - 1));
        const path_copy = f.gpa.dupe(u8, entry.path) catch return null;
        f.faces.append(f.gpa, .{
            .ft = ft,
            .hb = font,
            .data = bytes[0..length],
            .path = path_copy,
            .index = entry.index,
            .color = ft.*.face_flags & (1 << 14) != 0,
            .scalable = ft.*.face_flags & 1 != 0,
            .han = c.FT_Get_Char_Index(ft, 0x4E00) != 0,
        }) catch return null;
        entry.face = @intCast(f.faces.items.len - 1);
        return f.faces.items.len - 1;
    }
};

fn isCacheMap(line: []const u8) bool {
    const has = std.mem.indexOf;
    if (has(u8, line, ".so") != null) return false;
    if (has(u8, line, " r--p ") == null and has(u8, line, " r--s ") == null) return false;
    return has(u8, line, ".cache-") != null or has(u8, line, "locale-archive") != null;
}

pub fn zero(buffer: []u8, text: []const u8) [*:0]const u8 {
    const n = @min(text.len, buffer.len - 1);
    @memcpy(buffer[0..n], text[0..n]);
    buffer[n] = 0;
    return @ptrCast(buffer.ptr);
}

test "releaseCaches only advises fontconfig cache files and locale-archive, never .so RELRO" {
    const ok = std.testing.expect;
    try ok(isCacheMap("7f00-7f10 r--s 0000 00:1a 1 /var/cache/fontconfig/abc-le64.cache-9"));
    try ok(isCacheMap("7f00-7f10 r--p 0000 00:1a 2 /nix/store/x/lib/locale/locale-archive"));
    try ok(!isCacheMap("7f00-7f10 r--p 0004 00:1a 3 /nix/store/fontconfig/libfontconfig.so.1"));
    try ok(!isCacheMap("7f00-7f10 rw-p 0000 00:1a 4 /var/cache/fontconfig/abc-le64.cache-9"));
}

test "faces of one font file share one mapping of the file" {
    var f = try Fonts.init(std.testing.allocator);
    defer f.deinit();
    const regular = f.chain(&.{}, 400, "") orelse return error.SkipZigTest;
    const bold = f.chain(&.{}, 700, "") orelse return error.SkipZigTest;
    const first = f.faces.items[f.open(regular, 0) orelse return error.SkipZigTest];
    const second = f.faces.items[f.open(bold, 0) orelse return error.SkipZigTest];
    if (first.index == second.index) return error.SkipZigTest;
    if (!std.mem.eql(u8, first.path, second.path)) return error.SkipZigTest;
    try std.testing.expectEqual(first.data.ptr, second.data.ptr);
}
