// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const c = @import("text_c");
const fonts = @import("fonts.zig");
const objc = @import("objc");

const Allocator = std.mem.Allocator;
const Ref = *const anyopaque;
const Matrix = ?*const anyopaque;
const Range = extern struct { location: isize, length: isize };
const utf8: u32 = 0x08000100;
const italic_trait: u32 = 1 << 0;
const bold: u32 = 1 << 1;
const color_glyphs: u32 = 1 << 13;
const default_family = "Helvetica Neue";
const framework = "/System/Library/Frameworks/CoreText.framework/CoreText";
const graphics_fw = "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics";
const foundation_fw = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation";

const Api = struct {
    CFRelease: *const fn (Ref) callconv(.c) void,
    CFStringCreateWithBytes: *const fn (?Ref, [*]const u8, isize, u32, u8) callconv(.c) ?Ref,
    CFStringCompare: *const fn (Ref, Ref, usize) callconv(.c) isize,
    CFStringGetCString: *const fn (Ref, [*]u8, isize, u32) callconv(.c) u8,
    CFURLGetFileSystemRepresentation: *const fn (Ref, u8, [*]u8, isize) callconv(.c) u8,
    CFCharacterSetIsLongCharacterMember: *const fn (Ref, u32) callconv(.c) u8,
    CTFontCreateWithName: *const fn (Ref, f64, Matrix) callconv(.c) ?Ref,
    CTFontCreateForString: *const fn (Ref, Ref, Range) callconv(.c) ?Ref,
    CTFontCreateCopyWithSymbolicTraits: *const fn (Ref, f64, Matrix, u32, u32) callconv(.c) ?Ref,
    CTFontCopyAttribute: *const fn (Ref, Ref) callconv(.c) ?Ref,
    CTFontCopyFamilyName: *const fn (Ref) callconv(.c) ?Ref,
    CTFontCopyPostScriptName: *const fn (Ref) callconv(.c) ?Ref,
    CTFontCopyCharacterSet: *const fn (Ref) callconv(.c) ?Ref,
    CTFontGetSymbolicTraits: *const fn (Ref) callconv(.c) u32,
    kCTFontURLAttribute: *const Ref,
};

const CgApi = struct {
    CGDataProviderCreateWithData: *const fn (
        ?*anyopaque,
        *const anyopaque,
        usize,
        ?*const anyopaque,
    ) callconv(.c) ?Ref,
    CGDataProviderRelease: *const fn (Ref) callconv(.c) void,
    CGFontCreateWithDataProvider: *const fn (Ref) callconv(.c) ?Ref,
    CGFontRelease: *const fn (Ref) callconv(.c) void,
};

const RegApi = struct {
    CTFontManagerRegisterGraphicsFont: *const fn (Ref, ?*?Ref) callconv(.c) u8,
    CTFontManagerRegisterFontsForURL: *const fn (Ref, u32, ?*?Ref) callconv(.c) u8,
};

const UrlFn = *const fn (?Ref, [*]const u8, isize, u8) callconv(.c) ?Ref;

var api: Api = undefined;
var loaded = false;
var cg_api: ?CgApi = null;
var reg_api: ?RegApi = null;
var url_fn: ?UrlFn = null;
var reg_tried = false;

pub const Cover = Ref;
pub const Set = struct { weight: u16, italic: bool };

fn ensureReg() void {
    if (reg_tried) return;
    reg_tried = true;
    if (std.DynLib.open(graphics_fw)) |lib| {
        var mut_lib = lib;
        cg_api = objc.bind(CgApi, &mut_lib);
    } else |_| {}
    if (std.DynLib.open(framework)) |lib| {
        var mut_lib = lib;
        reg_api = objc.bind(RegApi, &mut_lib);
    } else |_| {}
    if (std.DynLib.open(foundation_fw)) |lib| {
        var mut_lib = lib;
        url_fn = mut_lib.lookup(UrlFn, "CFURLCreateFromFileSystemRepresentation");
    } else |_| {}
}

pub fn covers(cover: Cover, scalar: u21) bool {
    return api.CFCharacterSetIsLongCharacterMember(cover, scalar) != 0;
}

pub const System = struct {
    base: Ref,

    pub fn init() error{Unavailable}!System {
        if (!loaded) {
            var library = std.DynLib.open(framework) catch return error.Unavailable;
            api = objc.bind(Api, &library) orelse return error.Unavailable;
            loaded = true;
        }
        return .{ .base = named(default_family, 400, false) orelse return error.Unavailable };
    }

    pub fn deinit(s: *System) void {
        api.CFRelease(s.base);
    }

    pub fn registerBytes(_: *System, bytes: []const u8) void {
        if (bytes.len == 0) return;
        ensureReg();
        const cg = cg_api orelse return;
        const reg = reg_api orelse return;
        const prov = cg.CGDataProviderCreateWithData(null, bytes.ptr, bytes.len, null) orelse
            return;
        defer cg.CGDataProviderRelease(prov);
        const font = cg.CGFontCreateWithDataProvider(prov) orelse return;
        defer cg.CGFontRelease(font);
        _ = reg.CTFontManagerRegisterGraphicsFont(font, null);
    }

    pub fn registerFile(_: *System, _: Allocator, path: []const u8) void {
        if (path.len == 0) return;
        ensureReg();
        const reg = reg_api orelse return;
        const make_url = url_fn orelse return;
        const url = make_url(null, path.ptr, @intCast(path.len), 0) orelse return;
        defer api.CFRelease(url);
        _ = reg.CTFontManagerRegisterFontsForURL(url, 1, null);
    }

    pub fn drop(_: *System, gpa: Allocator, found: fonts.Found) void {
        for (found.entries.items) |entry| {
            gpa.free(entry.path);
            api.CFRelease(entry.cover);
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
        for (families) |raw| {
            const name = generic(std.mem.trim(u8, raw, " \t\"'"));
            if (name.len > 0) add(gpa, &found, name);
        }
        add(gpa, &found, default_family);
        if (found.entries.items.len == 0) _ = s.fallback(gpa, &found, 'A');
        if (found.entries.items.len > 0) return found;
        found.entries.deinit(gpa);
        return null;
    }

    pub fn fallback(s: *System, gpa: Allocator, found: *fonts.Found, scalar: u21) ?usize {
        var bytes: [4]u8 = undefined;
        const size = std.unicode.utf8Encode(scalar, &bytes) catch return null;
        const text = string(bytes[0..size]) orelse return null;
        defer api.CFRelease(text);
        const range: Range = .{ .location = 0, .length = if (scalar > 0xffff) 2 else 1 };
        const chosen = api.CTFontCreateForString(s.base, text, range) orelse return null;
        defer api.CFRelease(chosen);
        const name = api.CTFontCopyPostScriptName(chosen) orelse return null;
        defer api.CFRelease(name);
        const last = string("LastResort") orelse return null;
        defer api.CFRelease(last);
        if (api.CFStringCompare(name, last, 0) == 0) return null;
        const position = keep(gpa, found, chosen) orelse return null;
        return if (covers(found.entries.items[position].cover, scalar)) position else null;
    }
};

fn string(bytes: []const u8) ?Ref {
    return api.CFStringCreateWithBytes(null, bytes.ptr, @intCast(bytes.len), utf8, 0);
}

fn named(name: []const u8, weight: u16, italic: bool) ?Ref {
    const wanted = string(name) orelse return null;
    defer api.CFRelease(wanted);
    const plain = api.CTFontCreateWithName(wanted, 0, null) orelse return null;
    const family = api.CTFontCopyFamilyName(plain);
    defer if (family) |held| api.CFRelease(held);
    if (family == null or api.CFStringCompare(family.?, wanted, 1) != 0) {
        api.CFRelease(plain);
        return null;
    }
    if (weight < 600 and !italic) return plain;
    var traits: u32 = 0;
    if (weight >= 600) traits |= bold;
    if (italic) traits |= italic_trait;
    const styled = api.CTFontCreateCopyWithSymbolicTraits(plain, 0, null, traits, traits) orelse
        (if (italic and weight >= 600)
            api.CTFontCreateCopyWithSymbolicTraits(plain, 0, null, italic_trait, italic_trait)
        else
            null) orelse
        (if (weight >= 600 and italic)
            api.CTFontCreateCopyWithSymbolicTraits(plain, 0, null, bold, bold)
        else
            null);
    if (styled == null) return plain;
    api.CFRelease(plain);
    return styled;
}

fn add(gpa: Allocator, found: *fonts.Found, name: []const u8) void {
    const chosen = named(name, found.set.weight, found.set.italic) orelse return;
    defer api.CFRelease(chosen);
    _ = keep(gpa, found, chosen);
}

fn keep(gpa: Allocator, found: *fonts.Found, chosen: Ref) ?usize {
    const url = api.CTFontCopyAttribute(chosen, api.kCTFontURLAttribute.*) orelse return null;
    defer api.CFRelease(url);
    var buffer: [1024:0]u8 = @splat(0);
    if (api.CFURLGetFileSystemRepresentation(url, 1, &buffer, buffer.len) == 0) return null;
    const path = std.mem.sliceTo(&buffer, 0);
    const index = faceIndex(chosen, &buffer);
    for (found.entries.items, 0..) |entry, position| {
        if (entry.index == index and std.mem.eql(u8, entry.path, path)) return position;
    }
    const cover = api.CTFontCopyCharacterSet(chosen) orelse return null;
    const traits = api.CTFontGetSymbolicTraits(chosen);
    const copy = gpa.dupe(u8, path) catch {
        api.CFRelease(cover);
        return null;
    };
    const entry: fonts.Entry = .{
        .path = copy,
        .index = index,
        .cover = cover,
        .color = traits & color_glyphs != 0,
    };
    found.entries.append(gpa, entry) catch {
        gpa.free(copy);
        api.CFRelease(cover);
        return null;
    };
    return found.entries.items.len - 1;
}

fn faceIndex(chosen: Ref, path: [*:0]const u8) c_int {
    const blob = c.hb_blob_create_from_file_or_fail(path) orelse return 0;
    defer c.hb_blob_destroy(blob);
    const count = c.hb_face_count(blob);
    if (count < 2) return 0;
    const name = api.CTFontCopyPostScriptName(chosen) orelse return 0;
    defer api.CFRelease(name);
    var wanted: [256:0]u8 = @splat(0);
    if (api.CFStringGetCString(name, &wanted, wanted.len, utf8) == 0) return 0;
    const target = std.mem.sliceTo(&wanted, 0);
    for (0..count) |index| {
        const face = c.hb_face_create(blob, @intCast(index));
        defer c.hb_face_destroy(face);
        var text: [256]u8 = undefined;
        var len: c_uint = text.len;
        const id = c.HB_OT_NAME_ID_POSTSCRIPT_NAME;
        _ = c.hb_ot_name_get_utf8(face, id, null, &len, &text);
        if (std.mem.eql(u8, text[0..@min(len, text.len)], target)) return @intCast(index);
    }
    return 0;
}

fn generic(name: []const u8) []const u8 {
    const map = std.StaticStringMap([]const u8).initComptime(.{
        .{ "sans-serif", default_family },
        .{ "system-ui", default_family },
        .{ "ui-sans-serif", default_family },
        .{ "serif", "Times New Roman" },
        .{ "ui-serif", "Times New Roman" },
        .{ "monospace", "Menlo" },
        .{ "ui-monospace", "Menlo" },
        .{ "emoji", "Apple Color Emoji" },
    });
    return map.get(name) orelse name;
}
