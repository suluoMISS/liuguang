// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Class = @import("class.zig").Class;
const Word = @import("class.zig").Word;

const scalar_end = 0x110000;
const row_width = 96;

const Part = enum { tables, tables_class };

const Gcb = enum {
    other,
    control,
    cr,
    lf,
    prepend,
    spacing_mark,
    l,
    v,
    t,
    lv,
    lvt,
    regional_indicator,
    extend,
    zwj,
};

const gcb_names: std.StaticStringMap(Gcb) = .initComptime(.{
    .{ "Control", .control },
    .{ "CR", .cr },
    .{ "LF", .lf },
    .{ "Prepend", .prepend },
    .{ "SpacingMark", .spacing_mark },
    .{ "L", .l },
    .{ "V", .v },
    .{ "T", .t },
    .{ "LV", .lv },
    .{ "LVT", .lvt },
    .{ "Regional_Indicator", .regional_indicator },
    .{ "Extend", .extend },
    .{ "ZWJ", .zwj },
});

const word_names: std.StaticStringMap(Word) = .initComptime(.{
    .{ "CR", .cr },
    .{ "LF", .lf },
    .{ "Newline", .newline },
    .{ "Extend", .extend },
    .{ "ZWJ", .zwj },
    .{ "Regional_Indicator", .regional_indicator },
    .{ "Format", .format },
    .{ "Katakana", .katakana },
    .{ "Hebrew_Letter", .hebrew_letter },
    .{ "ALetter", .aletter },
    .{ "Single_Quote", .single_quote },
    .{ "Double_Quote", .double_quote },
    .{ "MidNumLet", .mid_num_let },
    .{ "MidLetter", .mid_letter },
    .{ "MidNum", .mid_num },
    .{ "Numeric", .numeric },
    .{ "ExtendNumLet", .extend_num_let },
    .{ "WSegSpace", .wseg_space },
});

const InCB = enum { none, consonant, extend, linker };

const incb_names: std.StaticStringMap(InCB) = .initComptime(.{
    .{ "Consonant", .consonant },
    .{ "Extend", .extend },
    .{ "Linker", .linker },
});

const Props = struct {
    white_space: bool = false,
    alphanumeric: bool = false,
    unprintable: bool = false,
    grapheme_extend: bool = false,
    cased: bool = false,
    case_ignorable: bool = false,
    pictographic: bool = false,
    gcb: Gcb = .other,
    incb: InCB = .none,
    word: Word = .other,
    lower: Lower = .{},
};

const Lower = struct {
    buffer: [3]u21 = @splat(0),
    len: u2 = 0,
};

const MultiLower = struct { u21, Lower };

const multi_format = ".{{ 0x{X:0>6}, .{{ .buffer = .{{ 0x{X:0>6}, 0x{X:0>6}, 0x{X:0>6} }}, " ++
    ".len = {d} }} }},";

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const part = (if (args.len == 3) std.meta.stringToEnum(Part, args[2]) else null) orelse {
        std.log.err("usage: gen <ucd-dir> <tables|tables_class>", .{});
        return error.Usage;
    };
    const ucd: Ucd = .{
        .io = io,
        .dir = try Io.Dir.cwd().openDir(io, args[1], .{}),
        .arena = arena,
    };
    defer ucd.dir.close(io);

    const readme = try ucd.read("ReadMe.txt");
    if (std.mem.find(u8, readme, "for Version 17.0.0 of the Unicode Standard") == null) {
        std.log.err("ReadMe.txt does not state version 17.0.0", .{});
        return error.WrongVersion;
    }

    const props = try arena.alloc(Props, scalar_end);
    @memset(props, .{});
    try readProperties(ucd, props);

    var buffer: [4096]u8 = undefined;
    var stdout: Io.File.Writer = .init(.stdout(), io, &buffer);
    const tables: Tables = try .collect(arena, props);
    try tables.write(part, &stdout.interface);
    try stdout.interface.flush();
}

fn readProperties(ucd: Ucd, props: []Props) !void {
    try markBinary(ucd, props, "PropList.txt", &.{"White_Space"}, "white_space");
    try markBinary(ucd, props, "DerivedCoreProperties.txt", &.{"Alphabetic"}, "alphanumeric");
    try markBinary(
        ucd,
        props,
        "extracted/DerivedGeneralCategory.txt",
        &.{ "Nd", "Nl", "No" },
        "alphanumeric",
    );
    try markBinary(
        ucd,
        props,
        "emoji/emoji-data.txt",
        &.{"Extended_Pictographic"},
        "pictographic",
    );
    try markBinary(
        ucd,
        props,
        "extracted/DerivedGeneralCategory.txt",
        &.{ "Cc", "Cf", "Cs", "Co", "Cn", "Zl", "Zp", "Zs" },
        "unprintable",
    );
    try markBinary(
        ucd,
        props,
        "DerivedCoreProperties.txt",
        &.{"Default_Ignorable_Code_Point"},
        "unprintable",
    );
    try markBinary(
        ucd,
        props,
        "DerivedCoreProperties.txt",
        &.{"Grapheme_Extend"},
        "grapheme_extend",
    );
    try markBinary(ucd, props, "DerivedCoreProperties.txt", &.{"Cased"}, "cased");
    try markBinary(
        ucd,
        props,
        "DerivedCoreProperties.txt",
        &.{"Case_Ignorable"},
        "case_ignorable",
    );

    var gcb = try ucd.lines("auxiliary/GraphemeBreakProperty.txt");
    while (try gcb.next()) |line| {
        const value = gcb_names.get(try gcb.value(line, 0)) orelse return gcb.fail();
        for (line.of(props)) |*p| p.gcb = value;
    }

    var word = try ucd.lines("auxiliary/WordBreakProperty.txt");
    while (try word.next()) |line| {
        const value = word_names.get(try word.value(line, 0)) orelse return word.fail();
        for (line.of(props)) |*p| p.word = value;
    }

    var incb = try ucd.lines("DerivedCoreProperties.txt");
    while (try incb.next()) |line| {
        if (!std.mem.eql(u8, try incb.value(line, 0), "InCB")) continue;
        const value = incb_names.get(try incb.value(line, 1)) orelse return incb.fail();
        for (line.of(props)) |*p| p.incb = value;
    }

    var data = try ucd.lines("UnicodeData.txt");
    while (try data.next()) |line| {
        const simple = try data.value(line, 12);
        if (simple.len == 0) continue;
        const lower: Lower = .{ .buffer = .{ try data.scalar(simple), 0, 0 }, .len = 1 };
        for (line.of(props)) |*p| p.lower = lower;
    }

    var special = try ucd.lines("SpecialCasing.txt");
    while (try special.next()) |line| {
        if ((try special.value(line, 3)).len > 0) continue;
        var lower: Lower = .{};
        var hexes = std.mem.tokenizeScalar(u8, try special.value(line, 0), ' ');
        while (hexes.next()) |hex| : (lower.len += 1) {
            if (lower.len == lower.buffer.len) return special.fail();
            lower.buffer[lower.len] = try special.scalar(hex);
        }
        if (lower.len == 0) return special.fail();
        for (line.of(props)) |*p| p.lower = lower;
    }
}

fn markBinary(
    ucd: Ucd,
    props: []Props,
    sub_path: []const u8,
    names: []const []const u8,
    comptime field: []const u8,
) !void {
    var lines = try ucd.lines(sub_path);
    while (try lines.next()) |line| {
        const name = try lines.value(line, 0);
        for (names) |wanted| {
            if (std.mem.eql(u8, name, wanted)) {
                for (line.of(props)) |*p| @field(p, field) = true;
            }
        }
    }
}

fn classify(p: Props) ?Class {
    if (p.pictographic) return if (p.gcb == .other and p.incb == .none) .pictographic else null;
    return switch (p.gcb) {
        .other => switch (p.incb) {
            .none => .other,
            .consonant => .consonant,
            .extend, .linker => null,
        },
        .extend => switch (p.incb) {
            .none => .extend,
            .extend => .extend_incb,
            .linker => .linker,
            .consonant => null,
        },
        .zwj => if (p.incb == .extend) .zwj else null,
        inline else => |gcb| if (p.incb == .none) @field(Class, @tagName(gcb)) else null,
    };
}

const Ucd = struct {
    io: Io,
    dir: Io.Dir,
    arena: Allocator,

    fn read(ucd: Ucd, sub_path: []const u8) ![]const u8 {
        return ucd.dir.readFileAlloc(ucd.io, sub_path, ucd.arena, .limited(8 << 20)) catch |err| {
            std.log.err("{s}: {t}", .{ sub_path, err });
            return err;
        };
    }

    fn lines(ucd: Ucd, sub_path: []const u8) !Lines {
        return .{
            .path = sub_path,
            .rest = std.mem.splitScalar(u8, try ucd.read(sub_path), '\n'),
        };
    }
};

const Line = struct {
    first: u21,
    last: u21,
    values: []const []const u8,

    fn of(line: Line, props: []Props) []Props {
        return props[line.first .. @as(usize, line.last) + 1];
    }
};

const Lines = struct {
    path: []const u8,
    rest: std.mem.SplitIterator(u8, .scalar),
    number: usize = 0,
    values: [16][]const u8 = undefined,

    fn next(lines: *Lines) error{BadFormat}!?Line {
        while (lines.rest.next()) |raw| {
            lines.number += 1;
            const data = std.mem.trim(
                u8,
                raw[0 .. std.mem.findScalar(u8, raw, '#') orelse raw.len],
                " \t\r",
            );
            if (data.len == 0) continue;
            var fields = std.mem.splitScalar(u8, data, ';');
            const range = std.mem.trim(u8, fields.first(), " ");
            const dots = std.mem.find(u8, range, "..");
            const first = try lines.scalar(range[0 .. dots orelse range.len]);
            const last = if (dots) |i| try lines.scalar(range[i + 2 ..]) else first;
            if (last < first) return lines.fail();
            var len: usize = 0;
            while (fields.next()) |field| : (len += 1) {
                if (len == lines.values.len) return lines.fail();
                lines.values[len] = std.mem.trim(u8, field, " ");
            }
            return .{ .first = first, .last = last, .values = lines.values[0..len] };
        }
        return null;
    }

    fn value(lines: *const Lines, line: Line, index: usize) error{BadFormat}![]const u8 {
        return if (index < line.values.len) line.values[index] else lines.fail();
    }

    fn scalar(lines: *const Lines, hex: []const u8) error{BadFormat}!u21 {
        const result = std.fmt.parseInt(u21, hex, 16) catch return lines.fail();
        return if (result < scalar_end) result else lines.fail();
    }

    fn fail(lines: *const Lines) error{BadFormat} {
        std.log.err("{s}:{d}: bad format", .{ lines.path, lines.number });
        return error.BadFormat;
    }
};

const Tables = struct {
    white_space: []const u21,
    alphanumeric: []const u21,
    printable: []const u21,
    debug_extend: []const u21,
    cased: []const u21,
    case_ignorable: []const u21,
    lowercase: []const [2]u21,
    lowercase_multi: []const MultiLower,
    class_starts: []const u21,
    class_values: []const Class,
    word_starts: []const u21,
    word_values: []const Word,

    fn collect(arena: Allocator, props: []const Props) !Tables {
        var white_space: std.ArrayList(u21) = .empty;
        var alphanumeric: Bounds = .{};
        var printable: Bounds = .{};
        var debug_extend: Bounds = .{};
        var cased: Bounds = .{};
        var case_ignorable: Bounds = .{};
        var lowercase: std.ArrayList([2]u21) = .empty;
        var lowercase_multi: std.ArrayList(MultiLower) = .empty;
        var class_starts: std.ArrayList(u21) = .empty;
        var class_values: std.ArrayList(Class) = .empty;
        var word_starts: std.ArrayList(u21) = .empty;
        var word_values: std.ArrayList(Word) = .empty;
        for (props, 0..) |p, i| {
            const scalar: u21 = @intCast(i);
            if (p.white_space) try white_space.append(arena, scalar);
            try alphanumeric.add(arena, scalar, p.alphanumeric);
            try printable.add(arena, scalar, !p.unprintable or scalar == ' ');
            try debug_extend.add(
                arena,
                scalar,
                p.grapheme_extend and std.mem.findScalar(u21, &rust_not_extend, scalar) == null,
            );
            try cased.add(arena, scalar, p.cased);
            try case_ignorable.add(arena, scalar, p.case_ignorable);
            switch (p.lower.len) {
                0 => {},
                1 => if (p.lower.buffer[0] != scalar)
                    try lowercase.append(arena, .{ scalar, p.lower.buffer[0] }),
                else => try lowercase_multi.append(arena, .{ scalar, p.lower }),
            }
            const class = classify(p) orelse {
                std.log.err(
                    "U+{X:0>4}: no class for {t}, InCB {t}, Extended_Pictographic {}",
                    .{ scalar, p.gcb, p.incb, p.pictographic },
                );
                return error.UnknownClass;
            };
            if (class_values.last() != class) {
                try class_starts.append(arena, scalar);
                try class_values.append(arena, class);
            }
            if (word_values.last() != p.word) {
                try word_starts.append(arena, scalar);
                try word_values.append(arena, p.word);
            }
        }
        return .{
            .white_space = white_space.items,
            .alphanumeric = try alphanumeric.finish(arena),
            .printable = try printable.finish(arena),
            .debug_extend = try debug_extend.finish(arena),
            .cased = try cased.finish(arena),
            .case_ignorable = try case_ignorable.finish(arena),
            .lowercase = lowercase.items,
            .lowercase_multi = lowercase_multi.items,
            .class_starts = class_starts.items,
            .class_values = class_values.items,
            .word_starts = word_starts.items,
            .word_values = word_values.items,
        };
    }

    fn write(tables: Tables, part: Part, w: *Io.Writer) !void {
        try w.writeAll(
            \\// Copyright (c) 2026 Bintis@Xiryn
            \\// SPDX-License-Identifier: MIT
            \\
            \\
        );
        switch (part) {
            .tables => {
                try w.writeAll(
                    \\const Lowercase = @import("unicode.zig").Lowercase;
                    \\const class_tables = @import("tables_class.zig");
                    \\
                    \\pub const class_starts = class_tables.class_starts;
                    \\pub const class_values = class_tables.class_values;
                    \\pub const word_starts = class_tables.word_starts;
                    \\pub const word_values = class_tables.word_values;
                    \\
                );
                try writeArray(w, "pub const white_space = [_]u21", tables.white_space);
                try writeArray(w, "pub const alphanumeric = [_]u21", tables.alphanumeric);
                try writeArray(w, "pub const printable = [_]u21", tables.printable);
                try writeArray(w, "pub const debug_extend = [_]u21", tables.debug_extend);
                try writeArray(w, "pub const cased = [_]u21", tables.cased);
                try writeArray(w, "pub const case_ignorable = [_]u21", tables.case_ignorable);
                try writeArray(w, "pub const lowercase = [_][2]u21", tables.lowercase);
                try writeArray(
                    w,
                    "pub const lowercase_multi = [_]struct {\n u21, Lowercase }",
                    tables.lowercase_multi,
                );
            },
            .tables_class => {
                try w.writeAll(
                    \\const Class = @import("class.zig").Class;
                    \\const Word = @import("class.zig").Word;
                    \\
                );
                try writeArray(w, "pub const class_starts = [_]u21", tables.class_starts);
                try writeArray(w, "pub const class_values = [_]Class", tables.class_values);
                try writeArray(w, "pub const word_starts = [_]u21", tables.word_starts);
                try writeArray(w, "pub const word_values = [_]Word", tables.word_values);
            },
        }
    }
};

const rust_not_extend = [_]u21{ 0xFF9E, 0xFF9F };

const Bounds = struct {
    list: std.ArrayList(u21) = .empty,
    inside: bool = false,

    fn add(bounds: *Bounds, arena: Allocator, scalar: u21, value: bool) !void {
        if (value == bounds.inside) return;
        try bounds.list.append(arena, scalar);
        bounds.inside = value;
    }

    fn finish(bounds: *Bounds, arena: Allocator) ![]const u21 {
        if (bounds.inside) try bounds.list.append(arena, scalar_end);
        return bounds.list.items;
    }
};

fn writeArray(w: *Io.Writer, declaration: []const u8, items: anytype) !void {
    try w.print("\n{s}{{\n", .{declaration});
    var buffer: [row_width]u8 = undefined;
    var column: usize = 0;
    for (items) |item| {
        const text = switch (@TypeOf(item)) {
            u21 => try std.fmt.bufPrint(&buffer, "0x{X:0>6},", .{item}),
            [2]u21 => try std.fmt.bufPrint(&buffer, ".{{ 0x{X:0>6}, 0x{X:0>6} }},", .{
                item[0], item[1],
            }),
            Class, Word => try std.fmt.bufPrint(&buffer, ".{t},", .{item}),
            MultiLower => try std.fmt.bufPrint(&buffer, multi_format, .{
                item[0], item[1].buffer[0], item[1].buffer[1], item[1].buffer[2], item[1].len,
            }),
            else => @compileError("no format for " ++ @typeName(@TypeOf(item))),
        };
        if (column != 0 and column + 1 + text.len > row_width) {
            try w.writeAll("\n");
            column = 0;
        }
        const gap: []const u8 = if (column == 0) "    " else " ";
        try w.writeAll(gap);
        try w.writeAll(text);
        column += gap.len + text.len;
    }
    try w.writeAll(if (column == 0) "};\n" else "\n};\n");
}
