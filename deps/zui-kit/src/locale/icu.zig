// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const ascii = std.ascii;
const Writer = std.Io.Writer;
const testing = std.testing;
const t = @import("icu_tables.zig");
const cldr = @import("cldr.zig");
const all = cldr.all;

pub const Id = struct {
    language: [3]u8 = @splat(0),
    script: [4]u8 = @splat(0),
    region: [3]u8 = @splat(0),
    variant: [8]u8 = @splat(0),

    fn isUnknown(id: *const Id) bool {
        return std.mem.eql(u8, &id.language, "und") and id.script[0] == 0 and id.region[0] == 0 and
            id.variant[0] == 0;
    }

    fn key(id: *const Id, buffer: *[32]u8, attribute: []const u8) []const u8 {
        const parts = [_][]const u8{
            std.mem.sliceTo(&id.language, 0),
            if (id.script[0] == 0) "" else "-",
            std.mem.sliceTo(&id.script, 0),
            if (id.region[0] == 0) "" else "-",
            std.mem.sliceTo(&id.region, 0),
            if (id.variant[0] == 0) "" else "-",
            std.mem.sliceTo(&id.variant, 0),
            if (attribute.len == 0) "" else "\x1e",
            attribute,
        };
        var len: usize = 0;
        for (parts) |part| {
            @memcpy(buffer[len..][0..part.len], part);
            len += part.len;
        }
        return buffer[0..len];
    }
};

pub const Locale = struct {
    id: Id = .{},
    numbering: [8]u8 = @splat(0),

    pub fn parse(tag: []const u8) ?Locale {
        var locale: Locale = .{};
        var pieces = std.mem.splitScalar(u8, tag, '-');
        const language = pieces.first();
        if (language.len < 2 or language.len > 3 or !all(language, ascii.isAlphabetic)) return null;
        _ = ascii.lowerString(&locale.id.language, language);
        var position: enum { script, region, variant } = .script;
        while (pieces.next()) |piece| {
            if (piece.len == 1) return if (locale.readKeyword(piece, &pieces)) locale else null;
            if (position == .script and piece.len == 4 and all(piece, ascii.isAlphabetic)) {
                _ = ascii.lowerString(&locale.id.script, piece);
                locale.id.script[0] = ascii.toUpper(piece[0]);
                position = .region;
            } else if (position != .variant and cldr.isRegion(piece)) {
                _ = ascii.upperString(&locale.id.region, piece);
                position = .variant;
            } else if (isVariant(piece)) {
                var earlier = std.mem.splitScalar(
                    u8,
                    tag[0 .. @intFromPtr(piece.ptr) - @intFromPtr(tag.ptr)],
                    '-',
                );
                while (earlier.next()) |other| if (ascii.eqlIgnoreCase(other, piece)) return null;
                var variant: [8]u8 = @splat(0);
                _ = ascii.lowerString(&variant, piece);
                if (locale.id.variant[0] == 0 or
                    std.mem.order(u8, &variant, &locale.id.variant) == .lt)
                    locale.id.variant = variant;
                position = .variant;
            } else return null;
        }
        return locale;
    }

    pub fn parseWithNumbering(tag: []const u8, numbering: []const u8) ?Locale {
        var locale = parse(tag) orelse return null;
        return if (locale.numbering[0] == 0 and locale.setNumbering(numbering)) locale else null;
    }

    fn setNumbering(locale: *Locale, value: []const u8) bool {
        if (value.len < 3 or value.len > 8 or !all(value, ascii.isAlphanumeric)) return false;
        _ = ascii.lowerString(&locale.numbering, value);
        return true;
    }

    fn readKeyword(
        locale: *Locale,
        singleton: []const u8,
        pieces: *std.mem.SplitIterator(u8, .scalar),
    ) bool {
        if (ascii.toLower(singleton[0]) != 'u') return false;
        if (!ascii.eqlIgnoreCase(pieces.next() orelse return false, "nu")) return false;
        return locale.setNumbering(pieces.next() orelse return false) and pieces.next() == null;
    }
};

fn isVariant(piece: []const u8) bool {
    if (piece.len < 4 or piece.len > 8 or !all(piece, ascii.isAlphanumeric)) return false;
    return piece.len > 4 or ascii.isDigit(piece[0]);
}

fn get(strs: t.Strs, index: usize) []const u8 {
    return strs.text[if (index == 0) 0 else strs.ends[index - 1]..strs.ends[index]];
}

fn find(strs: t.Strs, key: []const u8) ?usize {
    var low: usize = 0;
    var high = strs.ends.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        switch (std.mem.order(u8, key, get(strs, middle))) {
            .eq => return middle,
            .lt => high = middle,
            .gt => low = middle + 1,
        }
    }
    return null;
}

fn findRow(rows: []const [10]u8, key: []const u8) ?*const [10]u8 {
    var low: usize = 0;
    var high = rows.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        switch (std.mem.order(u8, key, rows[middle][0..key.len])) {
            .eq => return &rows[middle],
            .lt => high = middle,
            .gt => low = middle + 1,
        }
    }
    return null;
}

fn likelyScript(language: [3]u8) [4]u8 {
    const row = findRow(t.LIKELY_LANGUAGE, &language) orelse return @splat(0);
    return row[3..7].*;
}

const Fallback = struct {
    current: Id,
    backup: [8]u8 = @splat(0),
    max_script: [4]u8,

    fn init(id: Id) Fallback {
        var current = id;
        var default: [4]u8 = @splat(0);
        if (current.script[0] != 0 or current.region[0] != 0) {
            if (current.region[0] != 0) {
                if (findRow(t.LIKELY_LANGUAGE_REGION, &(current.language ++ current.region))) |row|
                    default = row[6..10].*;
            }
            if (default[0] == 0) default = likelyScript(current.language);
            if (std.mem.eql(u8, &current.script, &default)) current.script = @splat(0);
        }
        return .{
            .current = current,
            .max_script = if (current.script[0] != 0) current.script else default,
        };
    }

    fn step(fallback: *Fallback) void {
        const current = &fallback.current;
        if (current.variant[0] != 0) {
            fallback.backup = current.variant;
            current.variant = @splat(0);
            return;
        }
        var buffer: [32]u8 = undefined;
        if (find(t.PARENT_KEYS, current.key(&buffer, ""))) |index| {
            const row = &t.PARENTS[index];
            current.* = .{
                .language = row[0..3].*,
                .script = row[3..7].*,
                .region = row[7..10].*,
                .variant = fallback.backup,
            };
        } else if (current.region[0] != 0) {
            const likely = likelyScript(current.language);
            current.script = if (std.mem.eql(u8, &likely, &fallback.max_script))
                @splat(0)
            else
                fallback.max_script;
            current.region = @splat(0);
            current.variant = fallback.backup;
        } else {
            current.script = @splat(0);
            current.language = "und".*;
            return;
        }
        fallback.backup = @splat(0);
    }
};

fn load(keys: t.Strs, id: Id, attribute: []const u8) ?usize {
    var buffer: [32]u8 = undefined;
    var fallback: Fallback = .init(id);
    if (find(keys, id.key(&buffer, attribute))) |index| return index;
    while (true) {
        if (find(keys, fallback.current.key(&buffer, attribute))) |index| return index;
        if (fallback.current.isUnknown()) return null;
        fallback.step();
    }
}

const Decimal = struct {
    negative: bool,
    integer: []const u8,
    fraction: []const u8,

    fn parse(text: []const u8) ?Decimal {
        const negative = text.len > 0 and text[0] == '-';
        const body = text[@intFromBool(negative)..];
        const dot = std.mem.indexOfScalar(u8, body, '.');
        const decimal: Decimal = .{
            .negative = negative,
            .integer = body[0 .. dot orelse body.len],
            .fraction = if (dot) |index| body[index + 1 ..] else "",
        };
        if (decimal.integer.len == 0 or (dot != null and decimal.fraction.len == 0)) return null;
        if (!all(decimal.integer, ascii.isDigit) or !all(decimal.fraction, ascii.isDigit))
            return null;
        return decimal;
    }
};

pub const Category = enum { zero, one, two, few, many, other };

pub fn pluralCategory(language: []const u8, number: []const u8) ?Category {
    const decimal = Decimal.parse(number) orelse return null;
    const locale = Locale.parse(language) orelse return null;
    const set = t.SETS[t.CARDINAL_SETS[load(t.CARDINAL_KEYS, locale.id, "") orelse return null]];
    const upper = decimal.integer.len - 1;
    var operands: Operands = .{
        .i = 0,
        .v = @min(decimal.fraction.len, 18),
        .w = 0,
        .f = 0,
        .t = 0,
    };
    for (decimal.integer[upper - @min(upper, 17) ..]) |c| operands.i = operands.i * 10 + (c - '0');
    if (upper > 17) operands.i += 1_000_000_000_000_000_000;
    for (decimal.fraction[0..operands.v], 1..) |c, position| {
        operands.f = operands.f * 10 + (c - '0');
        if (c != '0') {
            operands.t = operands.f;
            operands.w = position;
        }
    }
    for (set, 0..) |rule, category| {
        if (rule != 0 and operands.match(rule)) return @fromBackingInt(@intCast(category));
    }
    return .other;
}

const Operands = struct {
    i: u64,
    v: u64,
    w: u64,
    f: u64,
    t: u64,

    fn match(operands: Operands, rule: u16) bool {
        const words = t.RULE_WORDS[t.RULE_ENDS[rule - 1]..t.RULE_ENDS[rule]];
        var left = true;
        var at: usize = 0;
        while (at < words.len) {
            const head = words[at];
            const ranges = words[at + 2 ..][0 .. 2 * (head >> 8)];
            const is_or = head & 1 == 0;
            if (left and is_or) return true;
            if (left or is_or) left = operands.relation(head, words[at + 1], ranges);
            at += 2 + ranges.len;
        }
        return left;
    }

    fn relation(operands: Operands, head: u32, modulo: u32, ranges: []const u32) bool {
        const positive = head & 2 != 0;
        const raw: ?u64 = switch ((head >> 2) & 7) {
            0 => if (operands.w == 0) operands.i else null,
            1 => operands.i,
            2 => operands.v,
            3 => operands.w,
            4 => operands.f,
            5 => operands.t,
            else => 0,
        };
        const value = (if (modulo > 0) if (raw) |r| r % modulo else null else raw) orelse
            return !positive;
        var index: usize = 0;
        while (index < ranges.len) : (index += 2) {
            if (value >= ranges[index] and value <= ranges[index + 1]) return positive;
        }
        return !positive;
    }
};

pub const Symbols = struct {
    row: usize,
    digits: *const [10]u21,

    pub fn of(locale: *const Locale) ?Symbols {
        const numbering = std.mem.sliceTo(&locale.numbering, 0);
        const index =
            (if (numbering.len > 0) load(t.SYMBOLS_KEYS, locale.id, numbering) else null) orelse
            load(t.SYMBOLS_KEYS, locale.id, "") orelse return null;
        const row: usize = t.SYMBOLS_ROWS[index];
        const digits = find(t.DIGITS_KEYS, numbering) orelse
            find(t.DIGITS_KEYS, get(t.SYMBOLS_TEXT, row * 7 + 6)) orelse
            return null;
        return .{ .row = row, .digits = &t.DIGITS[digits] };
    }

    fn text(symbols: Symbols, column: usize) []const u8 {
        return get(t.SYMBOLS_TEXT, symbols.row * 7 + column);
    }

    pub fn writeDecimal(
        symbols: Symbols,
        w: *Writer,
        number: []const u8,
        clock: bool,
    ) Writer.Error!bool {
        const decimal = Decimal.parse(number) orelse return false;
        if (decimal.negative) try w.writeAll(symbols.text(0));
        const upper = decimal.integer.len - 1;
        for (decimal.integer, 0..) |c, position| {
            try w.printUnicodeCodepoint(symbols.digits[c - '0']);
            if (!clock and symbols.groupAfter(upper, upper - position))
                try w.writeAll(symbols.text(5));
        }
        if (decimal.fraction.len > 0) {
            try w.writeAll(symbols.text(4));
            for (decimal.fraction) |c| try w.printUnicodeCodepoint(symbols.digits[c - '0']);
        }
        if (decimal.negative) try w.writeAll(symbols.text(1));
        return true;
    }

    fn groupAfter(symbols: Symbols, upper: usize, magnitude: usize) bool {
        const sizes = t.SYMBOLS_GROUPING[symbols.row];
        const primary: usize = sizes[0];
        if (primary == 0 or magnitude < primary) return false;
        if (upper < primary + @max(1, sizes[2]) - 1) return false;
        return (magnitude - primary) % (if (sizes[1] == 0) primary else sizes[1]) == 0;
    }
};

fn expectDecimal(expected: []const u8, tag: []const u8, number: []const u8, clock: bool) !void {
    const locale = Locale.parse(tag) orelse return error.TestUnexpectedNull;
    const symbols = Symbols.of(&locale) orelse return error.TestUnexpectedNull;
    var buffer: [64]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    try testing.expect(try symbols.writeDecimal(&w, number, clock));
    try testing.expectEqualStrings(expected, w.buffered());
}

test "decimal format" {
    try expectDecimal("1,234,567", "en-US", "1234567", false);
    try expectDecimal("1.234.567,5", "de", "1234567.5", false);
    try expectDecimal("1234", "es", "1234", false);
    try expectDecimal("12,34,567", "en-IN", "1234567", false);
    try expectDecimal("٠٥", "ar-EG", "05", true);
    try expectDecimal("١٢٣٤", "en-u-nu-arab", "1234", true);
}

test "plural category" {
    try testing.expectEqual(.one, pluralCategory("en-US", "1"));
    try testing.expectEqual(.other, pluralCategory("en-US", "1.0"));
    try testing.expectEqual(.few, pluralCategory("ru", "23"));
    try testing.expectEqual(.many, pluralCategory("ru", "5"));
    try testing.expectEqual(.other, pluralCategory("zh-Hans", "1"));
    try testing.expectEqual(.one, pluralCategory("fr", "0.5"));
    try testing.expectEqual(.zero, pluralCategory("ar", "0"));
    try testing.expectEqual(null, pluralCategory("en", "inf"));
    try testing.expectEqual(null, pluralCategory("e", "1"));
}

test "locale parse" {
    const locale = Locale.parse("SR-latn-me-1994-u-NU-Latn") orelse return error.TestUnexpectedNull;
    var buffer: [32]u8 = undefined;
    const numbering = std.mem.sliceTo(&locale.numbering, 0);
    try testing.expectEqualStrings("sr-Latn-ME-1994\x1elatn", locale.id.key(&buffer, numbering));
    try testing.expectEqual(null, Locale.parse("en-1994-1994"));
    try testing.expectEqual(null, Locale.parse("en-x-private"));
    try testing.expectEqual(null, Locale.parse("en-u-ca-gregory"));
    try testing.expectEqual(null, Locale.parse("en--US"));
}
