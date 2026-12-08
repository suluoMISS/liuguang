// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const testing = std.testing;

pub const rtl_scripts = [_][]const u8{
    "Adlm", "Arab", "Armi", "Avst", "Chrs", "Cprt", "Elym", "Gara", "Hatr", "Hebr", "Hung", "Khar",
    "Lydi", "Mand", "Mani", "Mend", "Merc", "Mero", "Narb", "Nbat", "Nkoo", "Orkh", "Ougr", "Palm",
    "Phli", "Phlp", "Phnx", "Prti", "Rohg", "Samr", "Sarb", "Sidt", "Sogd", "Sogo", "Syrc", "Thaa",
    "Yezi",
};

pub const rtl_languages = [_][]const u8{
    "apc", "ar", "az", "bal", "bgn", "ckb", "dv",  "fa",  "ha",  "he", "ks", "lrc", "ms", "mzn",
    "nqo", "pa", "ps", "rhg", "sd",  "sdh", "skr", "syr", "trw", "ug", "ur", "uz",  "yi",
};

pub fn isRtlScript(script: []const u8) bool {
    return contains(&rtl_scripts, script);
}

pub fn isRtlLanguage(language: []const u8) bool {
    return contains(&rtl_languages, language);
}

fn contains(sorted: []const []const u8, item: []const u8) bool {
    return std.sort.binarySearch([]const u8, sorted, item, orderText) != null;
}

pub fn orderText(key: []const u8, item: []const u8) std.math.Order {
    return std.mem.order(u8, key, item);
}

pub fn isRegion(piece: []const u8) bool {
    return switch (piece.len) {
        2 => all(piece, std.ascii.isAlphabetic),
        3 => all(piece, std.ascii.isDigit),
        else => false,
    };
}

pub fn all(bytes: []const u8, comptime predicate: fn (u8) bool) bool {
    for (bytes) |c| if (!predicate(c)) return false;
    return true;
}

const record_len = 12;
const key_len = 6;
const script_start = 7;
const script_len = 4;

const likely_scripts = @embedFile("likely-scripts.txt");
const record_count = likely_scripts.len / record_len;

comptime {
    if (likely_scripts.len % record_len != 0)
        @compileError("likely-scripts.txt: bad record length");
}

pub fn likelyScript(language: []const u8, region: ?[]const u8) ?[]const u8 {
    if (language.len > 3) return null;
    if (region) |r| if (find(language, r)) |script| return script;
    return find(language, "");
}

fn find(language: []const u8, region: []const u8) ?[]const u8 {
    if (region.len > 2) return null;
    var key: [key_len]u8 = @splat(' ');
    @memcpy(key[0..language.len], language);
    @memcpy(key[4..][0..region.len], region);
    var low: usize = 0;
    var high: usize = record_count;
    while (low < high) {
        const mid = low + (high - low) / 2;
        const record = likely_scripts[mid * record_len ..][0..record_len];
        switch (std.mem.order(u8, record[0..key_len], &key)) {
            .lt => low = mid + 1,
            .gt => high = mid,
            .eq => return record[script_start..][0..script_len],
        }
    }
    return null;
}

test "likely-script table: layout, order and unique keys" {
    try testing.expectEqual(366, record_count);
    var languages: usize = 0;
    var i: usize = 0;
    while (i < record_count) : (i += 1) {
        const record = likely_scripts[i * record_len ..][0..record_len];
        try testing.expectEqual(' ', record[key_len]);
        try testing.expectEqual('\n', record[record_len - 1]);
        if (std.mem.eql(u8, record[4..key_len], "  ")) languages += 1;
        if (i > 0) {
            const previous = likely_scripts[(i - 1) * record_len ..][0..key_len];
            try testing.expectEqual(.lt, std.mem.order(u8, previous, record[0..key_len]));
        }
    }
    try testing.expectEqual(312, languages);
}

test "likelyScript: SPEC.md 10.1 examples" {
    const cases = [_]struct { []const u8, ?[]const u8, ?[]const u8 }{
        .{ "zh", null, "Hans" },
        .{ "zh", "CN", "Hans" },
        .{ "zh", "TW", "Hant" },
        .{ "zh", "001", "Hans" },
        .{ "sr", "ME", "Latn" },
        .{ "sr", "RS", "Cyrl" },
        .{ "pa", "PK", "Arab" },
        .{ "de", "DE", null },
        .{ "ja", null, null },
        .{ "und", "CN", null },
        .{ "filipino", null, null },
    };
    for (cases) |case| {
        const got = likelyScript(case[0], case[1]);
        if (case[2]) |want| {
            try testing.expectEqualStrings(want, got orelse return error.TestExpectedScript);
        } else try testing.expectEqual(null, got);
    }
}

test "right-to-left lists are sorted and have the CLDR counts" {
    try testing.expectEqual(37, rtl_scripts.len);
    try testing.expectEqual(27, rtl_languages.len);
    for (rtl_scripts[1..], rtl_scripts[0 .. rtl_scripts.len - 1]) |b, a|
        try testing.expect(std.mem.lessThan(u8, a, b));
    for (rtl_languages[1..], rtl_languages[0 .. rtl_languages.len - 1]) |b, a|
        try testing.expect(std.mem.lessThan(u8, a, b));
    try testing.expect(isRtlScript("Arab"));
    try testing.expect(!isRtlScript("Latn"));
    try testing.expect(isRtlLanguage("yi"));
    try testing.expect(!isRtlLanguage("en"));
}
