// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const c = @import("text_c");
const fonts = @import("fonts.zig");

const Allocator = std.mem.Allocator;
const zero = fonts.zero;
const log = std.log.scoped(.fonts);

pub fn add(directory: []const u8) void {
    var buffer: [1024]u8 = undefined;
    if (c.FcConfigAppFontAddDir(null, zero(&buffer, directory)) != c.FcFalse) return;
    log.warn("fontconfig did not add the fonts in {s}", .{directory});
}

pub const Cover = *c.FcCharSet;
pub const Set = *c.FcFontSet;

pub fn covers(cover: Cover, scalar: u21) bool {
    return c.FcCharSetHasChar(cover, scalar) != c.FcFalse;
}

pub const System = struct {
    pub fn init() error{Unavailable}!System {
        return .{};
    }

    pub fn deinit(_: *System) void {}

    pub fn drop(_: *System, _: Allocator, found: fonts.Found) void {
        c.FcFontSetDestroy(found.set);
    }

    pub fn fallback(_: *System, _: Allocator, _: *fonts.Found, _: u21) ?usize {
        return null;
    }

    pub fn registerBytes(_: *System, _: []const u8) void {}

    pub fn registerFile(_: *System, _: Allocator, path: []const u8) void {
        var buffer: [1024]u8 = undefined;
        if (c.FcConfigAppFontAddFile(null, zero(&buffer, path)) != c.FcFalse) return;
        log.warn("fontconfig did not add the font {s}", .{path});
    }

    pub fn chain(
        _: *System,
        gpa: Allocator,
        families: []const []const u8,
        weight: u16,
        italic: bool,
        language: []const u8,
    ) ?fonts.Found {
        const pattern = c.FcPatternCreate() orelse return null;
        defer c.FcPatternDestroy(pattern);
        var buffer: [1024]u8 = undefined;
        for (families) |name| _ = c.FcPatternAddString(pattern, c.FC_FAMILY, zero(&buffer, name));
        _ = c.FcPatternAddString(pattern, c.FC_FAMILY, "sans-serif");
        _ = c.FcPatternAddInteger(pattern, c.FC_WEIGHT, c.FcWeightFromOpenType(@intCast(weight)));
        if (italic) _ = c.FcPatternAddInteger(pattern, c.FC_SLANT, c.FC_SLANT_ITALIC);
        _ = c.FcPatternAddBool(pattern, c.FC_VARIABLE, c.FcFalse);
        if (language.len > 0) _ = c.FcPatternAddString(pattern, c.FC_LANG, zero(&buffer, language));
        _ = c.FcConfigSubstitute(null, pattern, c.FcMatchPattern);
        c.FcDefaultSubstitute(pattern);
        var result: c.FcResult = undefined;
        const sorted = c.FcFontSort(null, pattern, c.FcTrue, null, &result) orelse return null;
        var found: fonts.Found = .{ .set = sorted, .entries = .empty };
        for (sorted.*.fonts[0..@intCast(sorted.*.nfont)]) |p| {
            var file: [*c]c.FcChar8 = null;
            var index: c_int = 0;
            var charset: ?*c.FcCharSet = null;
            var color: c.FcBool = c.FcFalse;
            if (c.FcPatternGetString(p, c.FC_FILE, 0, &file) != c.FcResultMatch) continue;
            if (c.FcPatternGetCharSet(p, c.FC_CHARSET, 0, &charset) != c.FcResultMatch) continue;
            _ = c.FcPatternGetInteger(p, c.FC_INDEX, 0, &index);
            _ = c.FcPatternGetBool(p, c.FC_COLOR, 0, &color);
            found.entries.append(gpa, .{
                .path = std.mem.span(file),
                .index = index,
                .cover = charset.?,
                .color = color != c.FcFalse,
            }) catch break;
        }
        if (found.entries.items.len > 0) return found;
        found.entries.deinit(gpa);
        c.FcFontSetDestroy(sorted);
        return null;
    }
};
