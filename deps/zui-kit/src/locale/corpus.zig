// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Io = std.Io;

pub fn readRecord(io: Io, arena: std.mem.Allocator, dir: []const u8, name: []const u8) ![]u8 {
    const path = try arena.print("{s}/{s}", .{ dir, name });
    return Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 30)) catch |err| switch (err) {
        error.FileNotFound => {
            std.log.err("record file missing: {s}", .{path});
            return error.RecordFileMissing;
        },
        else => |e| return e,
    };
}

pub const Group = struct { name: []const u8, end: usize };

const Kind = enum { spec, spec_text, rust_tests, pilot, edge, exhaustive, random };
const kinds = std.enums.values(Kind);
pub const Groups = [kinds.len]Group;

pub const Vector = struct { input: []const u8, output: []const u8 };

pub const spec_vectors = [_]Vector{
    .{ .input = "en", .output = "en" },
    .{ .input = "EN_us", .output = "en-US" },
    .{ .input = "zh_hans_cn", .output = "zh-Hans-CN" },
    .{ .input = "zh-hANS-cn", .output = "zh-Hans-CN" },
    .{ .input = "ZH-HANT", .output = "zh-Hant" },
    .{ .input = "UND", .output = "und" },
    .{ .input = "und-latn", .output = "und-Latn" },
    .{ .input = "es-419", .output = "es-419" },
    .{ .input = "zh-001", .output = "zh-001" },
    .{ .input = "ca-ES-valencia", .output = "ca-ES-valencia" },
    .{ .input = "sl-rozaj-BISKE-1994", .output = "sl-1994-biske-rozaj" },
    .{ .input = "sl-rozaj-rozaj", .output = "sl-rozaj" },
    .{ .input = "sl-Latn-IT-rozaj-1994-ROZAJ", .output = "sl-Latn-IT-1994-rozaj" },
    .{ .input = "en-US-1996-1996", .output = "en-US-1996" },
    .{ .input = "de-1996", .output = "de-1996" },
    .{ .input = "de-CH-1901-1996", .output = "de-CH-1901-1996" },
    .{ .input = "fr-FR-1606nict", .output = "fr-FR-1606nict" },
    .{ .input = "EN-us-POSIX", .output = "en-US-posix" },
    .{ .input = "filipino", .output = "filipino" },
    .{ .input = "abcdefgh", .output = "abcdefgh" },
    .{ .input = "en-Latn-abcd", .output = "en-Latn-abcd" },
    .{ .input = "en-US-Latn", .output = "en-US-latn" },
    .{ .input = "en-Latn-Cyrl", .output = "en-Latn-cyrl" },
    .{ .input = "en-Latn-Latn", .output = "en-Latn-latn" },
    .{ .input = "en-1996-Latn", .output = "en-1996-latn" },
    .{ .input = "en-1 bc", .output = "en-1 bc" },
    .{ .input = "en-1\tbc", .output = "en-1\tbc" },
    .{ .input = "en-1\x7fbc", .output = "en-1\x7fbc" },
    .{ .input = "en-.ABC", .output = "en-.abc" },
    .{ .input = "en- abc", .output = "en- abc" },
    .{ .input = "art-lojban", .output = "art-lojban" },
    .{ .input = "iw", .output = "iw" },
    .{ .input = "", .output = "und" },
    .{ .input = "e", .output = "und" },
    .{ .input = "abcd", .output = "und" },
    .{ .input = "abcdefghi", .output = "und" },
    .{ .input = "toolonglang", .output = "und" },
    .{ .input = "e1", .output = "und" },
    .{ .input = "en-", .output = "und" },
    .{ .input = "en_", .output = "und" },
    .{ .input = "-en", .output = "und" },
    .{ .input = "en--US", .output = "und" },
    .{ .input = "en-US-", .output = "und" },
    .{ .input = "en-US-GB", .output = "und" },
    .{ .input = "en-US-Latn-x", .output = "und" },
    .{ .input = "en-Latn-Cyrl-x", .output = "und" },
    .{ .input = "en-Latn-1996-US", .output = "und" },
    .{ .input = "en-u-nu-arab", .output = "und" },
    .{ .input = "en-latn-us-u", .output = "und" },
    .{ .input = "en-x-private", .output = "und" },
    .{ .input = "ja-JP-x", .output = "und" },
    .{ .input = "x-private", .output = "und" },
    .{ .input = "i-klingon", .output = "und" },
    .{ .input = "en-1", .output = "und" },
    .{ .input = "en-12", .output = "und" },
    .{ .input = "en-abc", .output = "und" },
    .{ .input = "en-US-abc", .output = "und" },
    .{ .input = "en-1234567890", .output = "und" },
    .{ .input = "en-a.bc", .output = "und" },
    .{ .input = "en-Ab c", .output = "und" },
    .{ .input = "en-AB.C", .output = "und" },
    .{ .input = "en-\xC3\xA91", .output = "und" },
    .{ .input = "en-1\xC3\xA91", .output = "und" },
    .{ .input = "en-1\x00bc", .output = "und" },
    .{ .input = "not a tag", .output = "und" },
};

const spec_text = [_][]const u8{
    "en-1 bc", "en-.abc", "en-a.bc", "en-Latn-abcd", "en-US-abcd", "en-Latn-US-abcd",
} ++
    [_][]const u8{
        "en-US-Latn", "en-Latn-Cyrl", "en-US-GB", "en-Latn-1996-US", "en-u-x",
        "en-x-a",     "en-u",         "\x00",     "en\x00",          "en-US\x00",
    } ++
    [_][]const u8{ "i-klingon", "art-lojban", "zh-yue", "iw", "zh", "und-Latn", "und" } ++
    [_][]const u8{ " en", "en ", "\ten", "en-US ", " en-US", "en- US" };

const rust_tests = [_][]const u8{
    "en",             "EN_us",          "zh-hANS-cn",     "UND",
    "und-latn",       "es-419",         "ca-ES-valencia", "sl-rozaj-BISKE-1994",
    "sl-rozaj-rozaj", "de-1996",        "filipino",       "",
    "e",              "abcd",           "toolonglang",    "e1",
    "en-",            "en--US",         "-en",            "en-US-Latn-x",
    "en-US-GB",       "en-Latn-Cyrl-x", "en-u-nu-arab",   "en-x-private",
    "en-12",          "en-1234567890",  "en-US-abc",      "en-\xC3\xA91",
    "en-1\xC3\xA91",  "en-1\x00bc",     "not a tag",      "en-Latn-abcd",
    "en-US-Latn",     "ar",             "he",             "ar-Latn",
    "az-Arab",        "az-Latn",        "und-Hebr",       "ja",
    "zh-Hant",        "ar-Cyrl",        "ar-Mlym",        "ar-Jpan",
    "und-Zyyy",       "und-Zinh",       "und-Zzzz",
};

const pilot = [_][]const u8{ "zh_hans_cn", "en-us", "", "DE-rozaj-1901-rozaj", "en", "und-Latn" };

const exhaustive_alphabet = "aZ1-_. ";
const exhaustive_max_len = 6;

const random_count = 100_000;
const random_max_len = 40;
const random_bytes = "-_" ++ "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz" ++
    "0123456789" ++
    "!\"#$%&'()*+,./:;<=>?@[\\]^`{|}~ " ++ "\x00\x09\x7f";
const e_acute = "\xC3\xA9";

pub fn write(w: *Io.Writer) Io.Writer.Error!Groups {
    var c: Corpus = .{ .w = w };
    var groups: Groups = undefined;
    for (&groups, kinds) |*group, kind| {
        switch (kind) {
            .spec => for (spec_vectors) |v| try c.add(v.input),
            .spec_text => for (spec_text) |input| try c.add(input),
            .rust_tests => for (rust_tests) |input| try c.add(input),
            .pilot => for (pilot) |input| try c.add(input),
            .edge => try edge(&c),
            .exhaustive => try exhaustive(&c),
            .random => try random(&c),
        }
        group.* = .{ .name = @tagName(kind), .end = c.count };
    }
    return groups;
}

const Corpus = struct {
    w: *Io.Writer,
    count: usize = 0,
    buffer: [8192]u8 = undefined,

    fn add(c: *Corpus, input: []const u8) Io.Writer.Error!void {
        std.debug.assert(std.unicode.utf8ValidateSlice(input));
        try c.addAny(input);
    }

    fn addAny(c: *Corpus, input: []const u8) Io.Writer.Error!void {
        try c.w.writeInt(u32, @intCast(input.len), .little);
        try c.w.writeAll(input);
        c.count += 1;
    }

    fn join(c: *Corpus, parts: []const []const u8) Io.Writer.Error!void {
        try c.add(c.concat(parts));
    }

    fn joinAny(c: *Corpus, parts: []const []const u8) Io.Writer.Error!void {
        try c.addAny(c.concat(parts));
    }

    fn concat(c: *Corpus, parts: []const []const u8) []const u8 {
        var list: std.ArrayList(u8) = .initBuffer(&c.buffer);
        for (parts) |part| list.appendSliceAssumeCapacity(part);
        return list.items;
    }
};

fn edge(c: *Corpus) Io.Writer.Error!void {
    const letters = "abcdefghij";
    const digits = "1234567890";
    const mixed = "1a2b3c4d5e";
    const prefixes =
        [_][]const u8{ "", "en-", "en-Latn-", "en-US-", "en-419-", "en-1996-", "en-Latn-US-" };
    const suffixes = [_][]const u8{ "", "-Latn", "-US", "-419", "-1996", "-rozaj" };
    for (prefixes) |prefix| for ([_][]const u8{ letters, digits, mixed }) |source| {
        for (0..source.len + 1) |len| for (suffixes) |suffix| {
            try c.join(&.{ prefix, source[0..len], suffix });
        };
    };
    for ([_][]const u8{ "en-", "en-Latn-", "en-US-", "en-1996-" }) |prefix| {
        for ([_][]const u8{ "1abc", "abcd", "ABCD" }) |base|
            for (0..base.len) |at| for (0..0x80) |byte| {
                var piece = base[0..4].*;
                piece[at] = @intCast(byte);
                try c.join(&.{ prefix, &piece });
            };
    }
    for (0..0x80) |byte| {
        const b: []const u8 = &.{@intCast(byte)};
        try c.join(&.{ "e", b });
        try c.join(&.{ "e", b, "-US" });
        try c.join(&.{ "en-U", b });
        try c.join(&.{ "en-4", b, "9" });
        try c.join(&.{ "en-rozA", b });
        try c.join(&.{ b, "en" });
        try c.join(&.{ "en", b, "US" });
    }
    for ([_][]const u8{
        "eN-lATN-uS-ROZAJ", "EN-LATN",      "en-latn",          "En-Us",       "SL-LATN-IT-ROZAJ",
        "abcdefgh-ZYXW-ZZ", "ABCDEFGH-999", "zZ-zZzZ-zZ-zZzZz", "und-zzzz-ZZ",
    }) |input| try c.add(input);
    for ([_][]const u8{
        "en-19960-1996",                         "en-1996-19960",
        "sl-ROZAJ-rozaj-Rozaj",                  "en-abcde-ABCDE-abcd",
        "en-Latn-abcd-ABCD",                     "en-US-zzzzz-aaaaa-11111",
        "en-a1234-1abc-9999",                    "en-US-.abc-1 bc",
        "en-12345678-1234567-123456-12345-1234", "en-~abc-!abc-0abc",
    }) |input| try c.add(input);
    try repeat(c, "en-US", "-rozaj", 1000);
    try repeat(c, "en", "-1996", 1500);
    try repeat(c, "", "a", 5000);
    try repeat(c, "en-", "-", 1000);
    var list: std.ArrayList(u8) = .initBuffer(&c.buffer);
    list.appendSliceAssumeCapacity("zh-Hant-TW");
    var n: usize = 500;
    while (n > 0) {
        n -= 1;
        list.printAssumeCapacity("-v{d:0>4}", .{n});
    }
    try c.add(list.items);
}

fn repeat(c: *Corpus, head: []const u8, unit: []const u8, times: usize) Io.Writer.Error!void {
    var list: std.ArrayList(u8) = .initBuffer(&c.buffer);
    list.appendSliceAssumeCapacity(head);
    for (0..times) |_| list.appendSliceAssumeCapacity(unit);
    try c.add(list.items);
}

fn exhaustive(c: *Corpus) Io.Writer.Error!void {
    var digits: [exhaustive_max_len]u8 = undefined;
    var text: [exhaustive_max_len]u8 = undefined;
    for (0..exhaustive_max_len + 1) |len| {
        @memset(digits[0..len], 0);
        while (true) {
            for (text[0..len], digits[0..len]) |*t, d| t.* = exhaustive_alphabet[d];
            try c.add(text[0..len]);
            var i = len;
            while (i > 0) {
                i -= 1;
                digits[i] += 1;
                if (digits[i] < exhaustive_alphabet.len) break;
                digits[i] = 0;
            } else break;
        }
    }
}

fn random(c: *Corpus) Io.Writer.Error!void {
    var prng: std.Random.DefaultPrng = .init(0x5259_4E5F_4C4F43);
    const r = prng.random();
    const alnum = random_bytes[2..64];
    for (0..random_count) |index| {
        const max_len = r.uintAtMost(usize, random_max_len);
        var list: std.ArrayList(u8) = .initBuffer(c.buffer[0..random_max_len]);
        if (index % 2 == 0) {
            while (true) {
                const token = r.uintAtMost(usize, random_bytes.len);
                const bytes = if (token == random_bytes.len)
                    e_acute
                else
                    random_bytes[token..][0..1];
                if (list.items.len + bytes.len > max_len) break;
                list.appendSliceAssumeCapacity(bytes);
            }
        } else {
            while (list.items.len < max_len) {
                if (list.items.len > 0)
                    list.appendAssumeCapacity("-_"[r.uintLessThan(usize, 9) / 8]);
                const piece_len = r.uintAtMost(usize, 9);
                for (0..piece_len) |_| {
                    if (list.items.len == max_len) break;
                    const roll = r.uintLessThan(usize, 50);
                    if (roll == 0 and list.items.len + e_acute.len <= max_len) {
                        list.appendSliceAssumeCapacity(e_acute);
                    } else if (roll == 1) {
                        list.appendAssumeCapacity(
                            random_bytes[r.uintLessThan(usize, random_bytes.len)],
                        );
                    } else {
                        list.appendAssumeCapacity(alnum[r.uintLessThan(usize, alnum.len)]);
                    }
                }
            }
        }
        try c.add(list.items);
    }
}

pub fn writeZigOnly(w: *Io.Writer) Io.Writer.Error!usize {
    var c: Corpus = .{ .w = w };
    for ([_][]const u8{ "en-\xFF", "\xC3", "en\x80" }) |input| try c.addAny(input);
    for ([_][]const u8{ "zh-Hans-CN", "en-US-1996", "en-1 bc", "en-.abc" }) |tag| {
        for ([_]u8{ 0x80, 0xA9, 0xC3, 0xE9, 0xFF }) |byte| for (0..tag.len + 1) |at| {
            try c.joinAny(&.{ tag[0..at], &.{byte}, tag[at..] });
            if (at < tag.len) try c.joinAny(&.{ tag[0..at], &.{byte}, tag[at + 1 ..] });
        };
    }
    return c.count;
}

fn countRequests(bytes: []const u8) !usize {
    var r: Io.Reader = .fixed(bytes);
    var count: usize = 0;
    while (r.seek < bytes.len) : (count += 1) {
        const len = try r.takeInt(u32, .little);
        _ = try r.take(len);
    }
    return count;
}

test "write: group sizes follow the record plan" {
    var aw: Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    const groups = try write(&aw.writer);
    try std.testing.expectEqual(groups[groups.len - 1].end, try countRequests(aw.written()));
    var start: usize = 0;
    for (groups, kinds) |group, kind| {
        const size = group.end - start;
        start = group.end;
        switch (kind) {
            .spec => try std.testing.expectEqual(spec_vectors.len, size),
            .exhaustive => try std.testing.expectEqual(137_257, size),
            .random => try std.testing.expectEqual(random_count, size),
            .spec_text, .rust_tests, .pilot, .edge => try std.testing.expect(size > 0),
        }
    }
}

test "write: the corpus is the same in each run" {
    var first: Io.Writer.Allocating = .init(std.testing.allocator);
    defer first.deinit();
    var second: Io.Writer.Allocating = .init(std.testing.allocator);
    defer second.deinit();
    _ = try write(&first.writer);
    _ = try write(&second.writer);
    try std.testing.expectEqualSlices(u8, first.written(), second.written());
}

test "writeZigOnly: each input is invalid UTF-8" {
    var aw: Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    const count = try writeZigOnly(&aw.writer);
    var r: Io.Reader = .fixed(aw.written());
    for (0..count) |_| {
        const input = try r.take(try r.takeInt(u32, .little));
        try std.testing.expect(!std.unicode.utf8ValidateSlice(input));
    }
    try std.testing.expectEqual(aw.written().len, r.seek);
}
