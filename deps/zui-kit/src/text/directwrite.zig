// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const com = @import("com");
const fonts = @import("fonts.zig");

const c = com.c;
const call = com.call;
const release = com.release;
const ok = com.ok;
const Allocator = std.mem.Allocator;

const iid_factory = com.guid("0439fc60-ca44-4994-8dee-3a9af7b732ec");
const iid_local = com.guid("b2d9f3ec-c9fe-4a11-a2ec-d86208f7c0a2");
const iid_font = com.guid("29748ed6-8c9c-4a6a-be0b-d912e8538944");
const iid_source = com.guid("688e1a58-5094-47c8-adc8-fbcea60ae92b");
const iid_unknown = com.guid("00000000-0000-0000-c000-000000000046");
const default_family = std.unicode.utf8ToUtf16LeStringLiteral("Segoe UI");

pub const Cover = *c.IDWriteFont;
pub const Set = struct { weight: u16, italic: bool };

const gdi32 = struct {
    extern "gdi32" fn AddFontMemResourceEx(
        *const anyopaque,
        u32,
        ?*anyopaque,
        *u32,
    ) callconv(.winapi) ?*anyopaque;
    extern "gdi32" fn RemoveFontMemResourceEx(*anyopaque) callconv(.winapi) i32;
    extern "gdi32" fn AddFontResourceExW([*:0]const u16, u32, ?*anyopaque) callconv(.winapi) i32;
};

pub fn covers(cover: Cover, scalar: u21) bool {
    var exists: c.BOOL = 0;
    return ok(call(cover, "HasCharacter", .{ @as(u32, scalar), &exists })) and exists != 0;
}

const Source = extern struct {
    table: *const [8]*const anyopaque = &methods,
    text: [*]const u16,
    len: u32,
    locale: [*:0]const u16,

    const methods = [8]*const anyopaque{
        &query, &count, &count, &after, &before, &direction, &localeAt, &numbers,
    };

    fn query(s: *Source, iid: *const c.GUID, out: *?*anyopaque) callconv(.winapi) i32 {
        const known = same(iid, &iid_source) or same(iid, &iid_unknown);
        out.* = if (known) s else null;
        return if (known) 0 else @bitCast(@as(u32, 0x80004002));
    }

    fn count(_: *Source) callconv(.winapi) u32 {
        return 1;
    }

    fn after(s: *Source, at: u32, text: *?[*]const u16, len: *u32) callconv(.winapi) i32 {
        text.* = if (at < s.len) s.text + at else null;
        len.* = s.len -| at;
        return 0;
    }

    fn before(s: *Source, at: u32, text: *?[*]const u16, len: *u32) callconv(.winapi) i32 {
        const inside = at > 0 and at <= s.len;
        text.* = if (inside) s.text else null;
        len.* = if (inside) at else 0;
        return 0;
    }

    fn direction(_: *Source) callconv(.winapi) i32 {
        return 0;
    }

    fn localeAt(s: *Source, at: u32, len: *u32, out: *?[*:0]const u16) callconv(.winapi) i32 {
        len.* = s.len -| at;
        out.* = s.locale;
        return 0;
    }

    fn numbers(s: *Source, at: u32, len: *u32, out: *?*anyopaque) callconv(.winapi) i32 {
        len.* = s.len -| at;
        out.* = null;
        return 0;
    }
};

fn same(a: *const c.GUID, b: *const c.GUID) bool {
    return std.mem.eql(u8, std.mem.asBytes(a), std.mem.asBytes(b));
}

pub const System = struct {
    factory: *c.IDWriteFactory2,
    collection: *c.IDWriteFontCollection,
    mapper: *c.IDWriteFontFallback,
    locale: [85:0]u16 = @splat(0),
    mem_fonts: [32]?*anyopaque = @splat(null),
    mem_count: usize = 0,

    pub fn init() error{Unavailable}!System {
        var factory: ?*c.IDWriteFactory2 = null;
        const made = c.DWriteCreateFactory(0, &iid_factory, @ptrCast(&factory));
        if (!ok(made)) return error.Unavailable;
        errdefer release(factory);
        var collection: ?*c.IDWriteFontCollection = null;
        const listed = call(factory.?, "GetSystemFontCollection", .{ &collection, 0 });
        if (!ok(listed)) return error.Unavailable;
        errdefer release(collection);
        var mapper: ?*c.IDWriteFontFallback = null;
        if (!ok(call(factory.?, "GetSystemFontFallback", .{&mapper}))) return error.Unavailable;
        var s: System = .{ .factory = factory.?, .collection = collection.?, .mapper = mapper.? };
        _ = c.GetUserDefaultLocaleName(&s.locale, s.locale.len);
        return s;
    }

    pub fn deinit(s: *System) void {
        for (s.mem_fonts[0..s.mem_count]) |maybe| {
            if (maybe) |handle| _ = gdi32.RemoveFontMemResourceEx(handle);
        }
        release(s.mapper);
        release(s.collection);
        release(s.factory);
    }

    pub fn registerBytes(s: *System, bytes: []const u8) void {
        if (bytes.len == 0 or bytes.len > std.math.maxInt(u32)) return;
        var added: u32 = 0;
        const handle = gdi32.AddFontMemResourceEx(bytes.ptr, @intCast(bytes.len), null, &added);
        if (handle) |h| if (s.mem_count < s.mem_fonts.len) {
            s.mem_fonts[s.mem_count] = h;
            s.mem_count += 1;
        };
    }

    pub fn registerFile(s: *System, gpa: Allocator, path: []const u8) void {
        const wide = std.unicode.utf8ToUtf16LeAllocZ(gpa, path) catch return;
        defer gpa.free(wide);
        if (gdi32.AddFontResourceExW(wide, 0x10, null) <= 0) return;
        var next: ?*c.IDWriteFontCollection = null;
        if (ok(call(s.factory, "GetSystemFontCollection", .{ &next, 1 }))) {
            if (next) |col| {
                release(s.collection);
                s.collection = col;
            }
        }
    }

    pub fn drop(_: *System, gpa: Allocator, found: fonts.Found) void {
        for (found.entries.items) |entry| {
            gpa.free(entry.path);
            release(entry.cover);
        }
    }

    pub fn chain(
        s: *System,
        gpa: Allocator,
        families: []const []const u8,
        weight: u16,
        italic: bool,
        _: []const u8,
    ) ?fonts.Found {
        const w: u16 = if (weight == 0) 400 else weight;
        var found: fonts.Found = .{ .set = .{ .weight = w, .italic = italic }, .entries = .empty };
        var wide: [128:0]u16 = undefined;
        for (families) |raw| {
            const name = generic(std.mem.trim(u8, raw, " \t\"'"));
            if (name.len == 0 or name.len >= wide.len) continue;
            const n = std.unicode.utf8ToUtf16Le(&wide, name) catch continue;
            wide[n] = 0;
            s.add(gpa, &found, &wide);
        }
        s.add(gpa, &found, default_family);
        if (found.entries.items.len == 0) _ = s.fallback(gpa, &found, 'A');
        if (found.entries.items.len > 0) return found;
        found.entries.deinit(gpa);
        return null;
    }

    fn add(s: *System, gpa: Allocator, found: *fonts.Found, name: [*:0]const u16) void {
        var at: u32 = 0;
        var exists: c.BOOL = 0;
        const looked = call(s.collection, "FindFamilyName", .{ name, &at, &exists });
        if (!ok(looked) or exists == 0) return;
        var family: ?*c.IDWriteFontFamily = null;
        if (!ok(call(s.collection, "GetFontFamily", .{ at, &family }))) return;
        defer release(family);
        var font: ?*c.IDWriteFont = null;
        const slant: u32 = if (found.set.italic) 2 else 0;
        const matched = call(family.?, "GetFirstMatchingFont", .{
            found.set.weight,
            5,
            slant,
            &font,
        });
        if (!ok(matched)) return;
        defer release(font);
        _ = keep(gpa, found, font.?);
    }

    pub fn fallback(s: *System, gpa: Allocator, found: *fonts.Found, scalar: u21) ?usize {
        var bytes: [4]u8 = undefined;
        const size = std.unicode.utf8Encode(scalar, &bytes) catch return null;
        var wide: [2]u16 = undefined;
        const n: u32 = @intCast(std.unicode.utf8ToUtf16Le(&wide, bytes[0..size]) catch return null);
        var source: Source = .{ .text = &wide, .len = n, .locale = &s.locale };
        var mapped: u32 = 0;
        var font: ?*c.IDWriteFont = null;
        var scale: f32 = 1;
        const slant: u32 = if (found.set.italic) 2 else 0;
        const result = call(s.mapper, "MapCharacters", .{
            &source,
            0,
            n,
            s.collection,
            default_family,
            found.set.weight,
            slant,
            5,
            &mapped,
            &font,
            &scale,
        });
        if (!ok(result)) return null;
        const chosen = font orelse return null;
        defer release(chosen);
        return keep(gpa, found, chosen);
    }
};

fn keep(gpa: Allocator, found: *fonts.Found, font: *c.IDWriteFont) ?usize {
    var face: ?*c.IDWriteFontFace = null;
    if (!ok(call(font, "CreateFontFace", .{&face}))) return null;
    defer release(face);
    var count: u32 = 1;
    var file: ?*c.IDWriteFontFile = null;
    if (!ok(call(face.?, "GetFiles", .{ &count, &file }))) return null;
    const one = file orelse return null;
    defer release(one);
    var key: ?*const anyopaque = null;
    var size: u32 = 0;
    if (!ok(call(one, "GetReferenceKey", .{ &key, &size }))) return null;
    var loader: ?*c.IDWriteFontFileLoader = null;
    if (!ok(call(one, "GetLoader", .{&loader}))) return null;
    defer release(loader);
    const local = com.query(c.IDWriteLocalFontFileLoader, loader.?, &iid_local) orelse return null;
    defer release(local);
    var wide: [1024]u16 = undefined;
    var length: u32 = 0;
    _ = call(local, "GetFilePathLengthFromKey", .{ key, size, &length });
    if (length == 0 or length >= wide.len) return null;
    if (!ok(call(local, "GetFilePathFromKey", .{ key, size, &wide, length + 1 }))) return null;
    const index: c_int = @intCast(call(face.?, "GetIndex", .{}));
    const path = std.unicode.utf16LeToUtf8Alloc(gpa, wide[0..length]) catch return null;
    for (found.entries.items, 0..) |entry, position| {
        if (entry.index != index or !std.mem.eql(u8, entry.path, path)) continue;
        gpa.free(path);
        return position;
    }
    const entry: fonts.Entry = .{
        .path = path,
        .index = index,
        .cover = font,
        .color = colored(font),
    };
    found.entries.append(gpa, entry) catch {
        gpa.free(path);
        return null;
    };
    _ = call(font, "AddRef", .{});
    return found.entries.items.len - 1;
}

fn colored(font: *c.IDWriteFont) bool {
    const rich = com.query(c.IDWriteFont2, font, &iid_font) orelse return false;
    defer release(rich);
    return call(rich, "IsColorFont", .{}) != 0;
}

fn generic(name: []const u8) []const u8 {
    const map = std.StaticStringMap([]const u8).initComptime(.{
        .{ "sans-serif", "Segoe UI" },
        .{ "system-ui", "Segoe UI" },
        .{ "ui-sans-serif", "Segoe UI" },
        .{ "serif", "Times New Roman" },
        .{ "ui-serif", "Times New Roman" },
        .{ "monospace", "Consolas" },
        .{ "ui-monospace", "Consolas" },
        .{ "emoji", "Segoe UI Emoji" },
    });
    return map.get(name) orelse name;
}
