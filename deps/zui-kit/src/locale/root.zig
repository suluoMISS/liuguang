// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const ascii = std.ascii;
const Allocator = std.mem.Allocator;
const testing = std.testing;
const cldr = @import("cldr.zig");
const all = cldr.all;
const tag_zig = @import("tag.zig");
const context_zig = @import("context.zig");
const text_zig = @import("text.zig");
const catalog_zig = @import("catalog.zig");

pub const und = "und";

pub const invalid_tag_text = "invalid BCP 47 language tag: ";

pub const pseudo_expanded = tag_zig.pseudo_expanded;
pub const pseudo_rtl = tag_zig.pseudo_rtl;
pub const Tag = tag_zig.Tag;
pub const Fallbacks = tag_zig.Fallbacks;
pub const TextDirection = tag_zig.TextDirection;
pub const likelyScript = cldr.likelyScript;
pub const Context = context_zig.Context;

pub const MessageArgument = text_zig.MessageArgument;
pub const Argument = text_zig.Argument;
pub const MessageRef = text_zig.MessageRef;
pub const Literal = text_zig.Literal;
pub const UiText = text_zig.UiText;
pub const sortArguments = text_zig.sortArguments;
pub const LocalizedField = text_zig.LocalizedField;
pub const LocalizedFields = text_zig.LocalizedFields;
pub const ShapeError = text_zig.ShapeError;
pub const localizedText = text_zig.localizedText;
pub const writeShapeError = text_zig.writeShapeError;
pub const CatalogEntry = catalog_zig.CatalogEntry;
pub const CatalogDocument = catalog_zig.CatalogDocument;
pub const CatalogError = catalog_zig.CatalogError;
pub const CatalogFailure = catalog_zig.CatalogFailure;
pub const writeCatalogError = catalog_zig.writeCatalogError;
pub const OwnerInstall = catalog_zig.OwnerInstall;
pub const OwnerTextResolver = catalog_zig.OwnerTextResolver;
pub const ResolvedText = catalog_zig.ResolvedText;
pub const ResolutionSource = catalog_zig.ResolutionSource;
pub const Diagnostic = catalog_zig.Diagnostic;
pub const pseudoExpand = catalog_zig.pseudoExpand;
pub const pseudoRtl = catalog_zig.pseudoRtl;

test {
    _ = cldr;
    _ = tag_zig;
    _ = context_zig;
    _ = text_zig;
    _ = catalog_zig;
    _ = @import("pattern.zig");
    _ = @import("icu.zig");
}

pub const ParseError = Allocator.Error || error{
    InvalidTag,
};

pub fn parse(gpa: Allocator, input: []const u8) ParseError![]u8 {
    var variants: std.ArrayList([]const u8) = .empty;
    defer variants.deinit(gpa);
    const tag = try classify(gpa, input, &variants) orelse return error.InvalidTag;
    return render(gpa, tag, sortUnique(variants.items));
}

pub fn parseOrUnd(gpa: Allocator, input: []const u8) Allocator.Error![]u8 {
    return parse(gpa, input) catch |err| switch (err) {
        error.InvalidTag => gpa.dupe(u8, und),
        error.OutOfMemory => |e| e,
    };
}

const Pieces = struct {
    language: []const u8,
    script: ?[]const u8 = null,
    region: ?[]const u8 = null,
};

fn classify(
    gpa: Allocator,
    input: []const u8,
    variants: *std.ArrayList([]const u8),
) Allocator.Error!?Pieces {
    var pieces = std.mem.splitAny(u8, input, "-_");
    var tag: Pieces = .{ .language = pieces.first() };
    if (!isLanguage(tag.language)) return null;
    while (pieces.next()) |piece| {
        const early = tag.region == null and variants.items.len == 0;
        if (early and tag.script == null and isScript(piece)) {
            tag.script = piece;
        } else if (early and cldr.isRegion(piece)) {
            tag.region = piece;
        } else if (isVariant(piece)) {
            try variants.append(gpa, piece);
        } else return null;
    }
    return tag;
}

fn sortUnique(items: [][]const u8) []const []const u8 {
    std.mem.sort([]const u8, items, {}, lessThanIgnoreCase);
    var kept: usize = 0;
    for (items) |item| {
        if (kept > 0 and ascii.eqlIgnoreCase(items[kept - 1], item)) continue;
        items[kept] = item;
        kept += 1;
    }
    return items[0..kept];
}

fn lessThanIgnoreCase(_: void, lhs: []const u8, rhs: []const u8) bool {
    return ascii.lessThanIgnoreCase(lhs, rhs);
}

fn render(gpa: Allocator, tag: Pieces, variants: []const []const u8) Allocator.Error![]u8 {
    var len = tag.language.len;
    if (tag.script) |script| len += 1 + script.len;
    if (tag.region) |region| len += 1 + region.len;
    for (variants) |variant| len += 1 + variant.len;

    const out = try gpa.alloc(u8, len);
    var list: std.ArrayList(u8) = .initBuffer(out);
    appendPiece(&list, tag.language, .lower);
    if (tag.script) |script| appendPiece(&list, script, .title);
    if (tag.region) |region| appendPiece(&list, region, .upper);
    for (variants) |variant| appendPiece(&list, variant, .lower);
    std.debug.assert(list.items.len == len);
    return out;
}

const Case = enum { lower, upper, title };

fn appendPiece(list: *std.ArrayList(u8), piece: []const u8, case: Case) void {
    if (list.items.len > 0) list.appendAssumeCapacity('-');
    const dest = list.addManyAsSliceAssumeCapacity(piece.len);
    for (dest, piece, 0..) |*d, c, i| d.* = switch (case) {
        .lower => ascii.toLower(c),
        .upper => ascii.toUpper(c),
        .title => if (i == 0) ascii.toUpper(c) else ascii.toLower(c),
    };
}

fn isLanguage(piece: []const u8) bool {
    return switch (piece.len) {
        2, 3, 5...8 => all(piece, ascii.isAlphabetic),
        else => false,
    };
}

fn isScript(piece: []const u8) bool {
    return piece.len == 4 and all(piece, ascii.isAlphabetic);
}

fn isVariant(piece: []const u8) bool {
    return switch (piece.len) {
        4 => all(piece, isVariantByte) and
            (ascii.isDigit(piece[0]) or all(piece[1..], ascii.isAlphanumeric)),
        5...8 => all(piece, ascii.isAlphanumeric),
        else => false,
    };
}

fn isVariantByte(c: u8) bool {
    return c != 0 and ascii.isAscii(c);
}

fn expectCanonical(expected: []const u8, input: []const u8) !void {
    const out = try parseOrUnd(testing.allocator, input);
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(expected, out);
}

const spec_vectors = [_]struct { []const u8, []const u8 }{
    .{ "en", "en" },
    .{ "EN_us", "en-US" },
    .{ "zh_hans_cn", "zh-Hans-CN" },
    .{ "zh-hANS-cn", "zh-Hans-CN" },
    .{ "ZH-HANT", "zh-Hant" },
    .{ "UND", "und" },
    .{ "und-latn", "und-Latn" },
    .{ "es-419", "es-419" },
    .{ "zh-001", "zh-001" },
    .{ "ca-ES-valencia", "ca-ES-valencia" },
    .{ "sl-rozaj-BISKE-1994", "sl-1994-biske-rozaj" },
    .{ "sl-rozaj-rozaj", "sl-rozaj" },
    .{ "sl-Latn-IT-rozaj-1994-ROZAJ", "sl-Latn-IT-1994-rozaj" },
    .{ "en-US-1996-1996", "en-US-1996" },
    .{ "de-1996", "de-1996" },
    .{ "de-CH-1901-1996", "de-CH-1901-1996" },
    .{ "fr-FR-1606nict", "fr-FR-1606nict" },
    .{ "EN-us-POSIX", "en-US-posix" },
    .{ "filipino", "filipino" },
    .{ "abcdefgh", "abcdefgh" },
    .{ "en-Latn-abcd", "en-Latn-abcd" },
    .{ "en-US-Latn", "en-US-latn" },
    .{ "en-Latn-Cyrl", "en-Latn-cyrl" },
    .{ "en-Latn-Latn", "en-Latn-latn" },
    .{ "en-1996-Latn", "en-1996-latn" },
    .{ "en-1 bc", "en-1 bc" },
    .{ "en-1\tbc", "en-1\tbc" },
    .{ "en-1\x7fbc", "en-1\x7fbc" },
    .{ "en-.ABC", "en-.abc" },
    .{ "en- abc", "en- abc" },
    .{ "art-lojban", "art-lojban" },
    .{ "iw", "iw" },
    .{ "", "und" },
    .{ "e", "und" },
    .{ "abcd", "und" },
    .{ "abcdefghi", "und" },
    .{ "toolonglang", "und" },
    .{ "e1", "und" },
    .{ "en-", "und" },
    .{ "en_", "und" },
    .{ "-en", "und" },
    .{ "en--US", "und" },
    .{ "en-US-", "und" },
    .{ "en-US-GB", "und" },
    .{ "en-US-Latn-x", "und" },
    .{ "en-Latn-Cyrl-x", "und" },
    .{ "en-Latn-1996-US", "und" },
    .{ "en-u-nu-arab", "und" },
    .{ "en-latn-us-u", "und" },
    .{ "en-x-private", "und" },
    .{ "ja-JP-x", "und" },
    .{ "x-private", "und" },
    .{ "i-klingon", "und" },
    .{ "en-1", "und" },
    .{ "en-12", "und" },
    .{ "en-abc", "und" },
    .{ "en-US-abc", "und" },
    .{ "en-1234567890", "und" },
    .{ "en-a.bc", "und" },
    .{ "en-Ab c", "und" },
    .{ "en-AB.C", "und" },
    .{ "\x65\x6E\x2D\xC3\xA9\x31", "und" },
    .{ "\x65\x6E\x2D\x31\xC3\xA9\x31", "und" },
    .{ "en-1\x00bc", "und" },
    .{ "not a tag", "und" },
};

test "parseOrUnd: SPEC.md 4.5 test vectors" {
    for (spec_vectors) |v| try expectCanonical(v[1], v[0]);
}

test "parse: SPEC.md 4.5 test vectors, strict (SPEC.md 3.1)" {
    for (spec_vectors) |v| {
        const input, const expected = v;
        if (std.mem.eql(u8, expected, und) and !ascii.eqlIgnoreCase(input, und)) {
            try testing.expectError(error.InvalidTag, parse(testing.allocator, input));
            continue;
        }
        const out = try parse(testing.allocator, input);
        defer testing.allocator.free(out);
        try testing.expectEqualStrings(expected, out);
    }
}

test "parse: invalid UTF-8 gives error.InvalidTag" {
    for ([_][]const u8{ "\x65\x6E\x2D\xFF", "\xC3", "\x65\x6E\x80" }) |input| {
        try testing.expectError(error.InvalidTag, parse(testing.allocator, input));
    }
}

test "parseOrUnd: invalid UTF-8 gives und (SPEC.md replay step 4)" {
    for ([_][]const u8{ "\x65\x6E\x2D\xFF", "\xC3", "\x65\x6E\x80" }) |input| {
        try expectCanonical(und, input);
    }
}

test "parseOrUnd: output length bounds (SPEC.md 3.1)" {
    const alphabet = "aZ1-_. \x00\x7f\xc3";
    var prng: std.Random.DefaultPrng = .init(0x10ca1e);
    const random = prng.random();
    var input: [24]u8 = undefined;
    for (0..20_000) |_| {
        const text = input[0..random.uintAtMost(usize, input.len)];
        for (text) |*c| c.* = alphabet[random.uintLessThan(usize, alphabet.len)];
        const out = try parseOrUnd(testing.allocator, text);
        defer testing.allocator.free(out);
        try testing.expect(out.len >= 2);
        try testing.expect(out.len <= @max(text.len, und.len));
    }
}

test "parseOrUnd: no leak on any allocation failure" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(gpa: Allocator) !void {
            for ([_][]const u8{ "sl-Latn-IT-rozaj-1994-ROZAJ", "en-u", "EN_us" }) |input| {
                gpa.free(try parseOrUnd(gpa, input));
            }
        }
    }.run, .{});
}
