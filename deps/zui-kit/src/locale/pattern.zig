// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const testing = std.testing;
const icu = @import("icu.zig");
const Context = @import("context.zig").Context;
const Tag = @import("tag.zig").Tag;
const text_zig = @import("text.zig");
const Argument = text_zig.Argument;
const MessageArgument = text_zig.MessageArgument;

pub const Pattern = struct {
    elements: []const Element,

    pub fn format(
        pattern: Pattern,
        w: *Writer,
        language: []const u8,
        context: *const Context,
        arguments: []const Argument,
    ) Writer.Error!bool {
        const scope: Scope = .{ .language = language, .context = context, .arguments = arguments };
        return scope.write(w, pattern.elements);
    }
};

const Element = union(enum) {
    text: []const u8,
    variable: []const u8,
    select: Select,
};

const Select = struct {
    selector: []const u8,
    variants: []const Variant,
    default: usize,
};

const Variant = struct {
    key: []const u8,
    elements: []const Element,
};

pub const Failure = struct {
    line: usize = 0,
    message: []const u8 = "",
};

pub const CompileError = Allocator.Error || error{InvalidPattern};

pub fn compile(arena: Allocator, source: []const u8, failure: *Failure) CompileError!Pattern {
    var lines: std.ArrayList(u8) = try .initCapacity(arena, source.len + 1);
    var it = std.mem.splitScalar(u8, source, '\n');
    while (it.next()) |line| {
        if (it.index == null and line.len == 0) break;
        lines.appendSliceAssumeCapacity(std.mem.trimEnd(u8, line, "\r"));
        lines.appendAssumeCapacity('\n');
    }
    var parser: Parser = .{ .arena = arena, .source = lines.items, .failure = failure };
    const elements = try parser.elements(false);
    if (parser.peekAfterSpaces()) |byte| return parser.fail(switch (byte) {
        '}' => "`}` has no `{`; write a brace as `{ \"}\" }`",
        '.' => "a text line after the first cannot start with `.`",
        else => "a text line after the first cannot start with `[` or `*`; write `{ \"[\" }`",
    });
    return .{ .elements = elements orelse return parser.fail("the pattern has no text") };
}

const Parser = struct {
    arena: Allocator,
    source: []const u8,
    at: usize = 0,
    failure: *Failure,

    const Piece = union(enum) {
        text: struct { start: usize, end: usize, indent: ?usize },
        placeable: Element,
    };

    fn elements(p: *Parser, in_variant: bool) CompileError!?[]const Element {
        var pieces: std.ArrayList(Piece) = .empty;
        var used: usize = 0;
        var common: ?usize = null;
        _ = p.skipSpaces();
        var at_line_start = p.take('\n');
        while (at_line_start and p.peekAfterSpaces() == '\n') {
            _ = p.skipSpaces();
            p.at += 1;
        }
        while (p.at < p.source.len) {
            const start = p.at;
            var indent: ?usize = null;
            if (at_line_start) {
                indent = p.skipSpaces();
                if (p.peek() == null or std.mem.indexOfScalar(u8, ".}[*", p.peek().?) != null) {
                    p.at = start;
                    break;
                }
            }
            if (p.take('{')) {
                try pieces.append(p.arena, .{ .placeable = try p.placeable(in_variant) });
                used = pieces.items.len;
                at_line_start = false;
                continue;
            }
            const rest = p.source[p.at..];
            const length = std.mem.indexOfAny(u8, rest, "\n{}") orelse rest.len;
            if (length < rest.len and rest[length] == '}') {
                p.at += length;
                return p.fail("`}` has no `{`; write a brace as `{ \"}\" }`");
            }
            const blank = std.mem.trimStart(u8, rest[0..length], " \r").len == 0;
            const ends_line = length < rest.len and rest[length] == '\n';
            p.at += length + @intFromBool(ends_line);
            if (length > 0 or ends_line) {
                if (indent != null and !blank) common = @min(indent.?, common orelse indent.?);
                if (!at_line_start or !blank or ends_line) {
                    try pieces.append(
                        p.arena,
                        .{ .text = .{ .start = start, .end = p.at, .indent = indent } },
                    );
                    if (!blank) used = pieces.items.len;
                }
            }
            at_line_start = ends_line;
        }
        return if (used == 0) null else try p.build(pieces.items[0..used], common);
    }

    fn build(p: *Parser, pieces: []const Piece, common: ?usize) Allocator.Error![]const Element {
        var result: std.ArrayList(Element) = .empty;
        var text: std.ArrayList(u8) = .empty;
        var has_text = false;
        for (pieces, 0..) |piece, index| {
            const value = switch (piece) {
                .text => |range| blk: {
                    const removed = if (range.indent) |indent|
                        @min(indent, common orelse indent)
                    else
                        0;
                    const value = p.source[range.start + removed .. range.end];
                    break :blk if (index + 1 == pieces.len) std.mem.trimEnd(
                        u8,
                        value,
                        " \n\r",
                    ) else value;
                },
                .placeable => |element| switch (element) {
                    .text => |literal| literal,
                    else => {
                        if (has_text)
                            try result.append(p.arena, .{ .text = try text.toOwnedSlice(p.arena) });
                        has_text = false;
                        try result.append(p.arena, element);
                        continue;
                    },
                },
            };
            try text.appendSlice(p.arena, value);
            has_text = true;
        }
        if (has_text) try result.append(p.arena, .{ .text = try text.toOwnedSlice(p.arena) });
        return result.toOwnedSlice(p.arena);
    }

    fn placeable(p: *Parser, in_variant: bool) CompileError!Element {
        p.skipBlank();
        const element: Element = switch (p.peek() orelse 0) {
            '$' => blk: {
                p.at += 1;
                const name = try p.identifier();
                p.skipBlank();
                if (!std.mem.startsWith(u8, p.source[p.at..], "->"))
                    break :blk .{ .variable = name };
                if (in_variant) return p.fail("a select expression in a variant is not supported");
                p.at += 2;
                break :blk .{ .select = try p.select(name) };
            },
            '"' => blk: {
                p.at += 1;
                const rest = p.source[p.at..];
                const length = std.mem.indexOfAny(u8, rest, "\"\\\n") orelse rest.len;
                p.at += length;
                switch (p.peek() orelse 0) {
                    '"' => p.at += 1,
                    '\\' => return p.fail(
                        "an escape sequence in a string literal is not supported",
                    ),
                    else => return p.fail("the string literal has no closing `\"`"),
                }
                p.skipBlank();
                if (std.mem.startsWith(u8, p.source[p.at..], "->"))
                    return p.fail("the selector of a select expression must be a variable");
                break :blk .{ .text = rest[0..length] };
            },
            '{' => return p.fail("a placeable in a placeable is not supported"),
            '-', '0'...'9' => return p.fail("a number or a term reference is not supported"),
            'a'...'z', 'A'...'Z' => return p.fail(
                "a message reference or a function is not supported; " ++
                    "write a variable as `{ $name }`",
            ),
            else => return p.fail("a placeable must hold a variable or a string literal"),
        };
        _ = p.skipSpaces();
        if (!p.take('}')) return p.fail("the placeable has no closing `}`");
        return element;
    }

    fn select(p: *Parser, selector: []const u8) CompileError!Select {
        _ = p.skipSpaces();
        if (!p.take('\n')) return p.fail("a line break must follow `->`");
        p.skipBlank();
        var variants: std.ArrayList(Variant) = .empty;
        var default: ?usize = null;
        while (true) {
            const is_default = p.take('*');
            if (!p.take('[')) {
                if (is_default) return p.fail("`[` must follow `*`");
                break;
            }
            if (is_default) {
                if (default != null)
                    return p.fail("a select expression has only one default variant");
                default = variants.items.len;
            }
            p.skipBlank();
            if (p.peek()) |byte|
                if (byte == '-' or std.ascii.isDigit(byte))
                    return p.fail("a number as a variant key is not supported");
            const key = try p.identifier();
            p.skipBlank();
            if (!p.take(']')) return p.fail("the variant key has no closing `]`");
            const value = try p.elements(true) orelse
                return p.fail("the variant has no text; write an empty variant as `{ \"\" }`");
            try variants.append(p.arena, .{ .key = key, .elements = value });
            p.skipBlank();
        }
        return .{
            .selector = selector,
            .variants = try variants.toOwnedSlice(p.arena),
            .default = default orelse
                return p.fail("a select expression must have a default variant, written `*[key]`"),
        };
    }

    fn identifier(p: *Parser) error{InvalidPattern}![]const u8 {
        const rest = p.source[p.at..];
        var length: usize = 0;
        while (length < rest.len and
            (std.ascii.isAlphanumeric(rest[length]) or rest[length] == '-' or rest[length] == '_'))
            length += 1;
        if (rest.len == 0 or !std.ascii.isAlphabetic(rest[0]))
            return p.fail("a name must start with a letter");
        p.at += length;
        return rest[0..length];
    }

    fn peek(p: *const Parser) ?u8 {
        return if (p.at < p.source.len) p.source[p.at] else null;
    }

    fn peekAfterSpaces(p: *const Parser) ?u8 {
        const rest = std.mem.trimStart(u8, p.source[p.at..], " ");
        return if (rest.len > 0) rest[0] else null;
    }

    fn take(p: *Parser, byte: u8) bool {
        const found = p.peek() == byte;
        p.at += @intFromBool(found);
        return found;
    }

    fn skipSpaces(p: *Parser) usize {
        const spaces = p.source.len - p.at - std.mem.trimStart(u8, p.source[p.at..], " ").len;
        p.at += spaces;
        return spaces;
    }

    fn skipBlank(p: *Parser) void {
        p.at = p.source.len - std.mem.trimStart(u8, p.source[p.at..], " \n").len;
    }

    fn fail(p: *const Parser, message: []const u8) error{InvalidPattern} {
        p.failure.* = .{
            .line = std.mem.count(u8, p.source[0..p.at], "\n") + 1,
            .message = message,
        };
        return error.InvalidPattern;
    }
};

const Scope = struct {
    language: []const u8,
    context: *const Context,
    arguments: []const Argument,

    fn write(scope: Scope, w: *Writer, elements: []const Element) Writer.Error!bool {
        const isolate = elements.len > 1;
        for (elements) |element| {
            if (element == .text) {
                try w.writeAll(element.text);
                continue;
            }
            if (isolate) try w.writeAll("\u{2068}");
            const written = switch (element) {
                .text => true,
                .variable => |name| try scope.writeArgument(
                    w,
                    scope.find(name) orelse return false,
                ),
                .select => |select| try scope.write(
                    w,
                    select.variants[scope.choose(select) orelse return false].elements,
                ),
            };
            if (!written) return false;
            if (isolate) try w.writeAll("\u{2069}");
        }
        return true;
    }

    fn find(scope: Scope, name: []const u8) ?MessageArgument {
        var index = scope.arguments.len;
        while (index > 0) {
            index -= 1;
            if (std.mem.eql(u8, scope.arguments[index].name, name))
                return scope.arguments[index].value;
        }
        return null;
    }

    fn choose(scope: Scope, select: Select) ?usize {
        var buffer: [512]u8 = undefined;
        const key: ?[]const u8 = switch (scope.find(select.selector) orelse return null) {
            .string => |string| string,
            .bool => |flag| if (flag) "true" else "false",
            else => |number| if (icu.pluralCategory(
                scope.language,
                decimalText(&buffer, number) orelse "",
            )) |category|
                @tagName(category)
            else
                null,
        };
        for (select.variants, 0..) |variant, index| {
            if (std.mem.eql(u8, variant.key, key orelse break)) return index;
        }
        return select.default;
    }

    fn writeArgument(scope: Scope, w: *Writer, value: MessageArgument) Writer.Error!bool {
        const ui = scope.context.ui_locale;
        const tag = if (Tag.of(ui).isPseudoExpanded()) "en-US" else ui;
        const locale = (if (scope.context.numbering_system) |numbering|
            icu.Locale.parseWithNumbering(tag, numbering)
        else
            icu.Locale.parse(tag)) orelse
            return false;
        switch (value) {
            .string => |string| try w.writeAll(string),
            .bool => |flag| try w.writeAll(if (flag) "true" else "false"),
            .unix_millis => return false,
            .integer, .number => {
                var buffer: [512]u8 = undefined;
                const symbols = icu.Symbols.of(&locale) orelse return false;
                return symbols.writeDecimal(
                    w,
                    decimalText(&buffer, value) orelse return false,
                    false,
                );
            },
            .duration_millis => |millis| {
                const symbols = icu.Symbols.of(&locale) orelse return false;
                const seconds = millis / 1000;
                const fields = [3]u64{ seconds / 3600, (seconds / 60) % 60, seconds % 60 };
                const first: usize = if (seconds >= 3600) 0 else 1;
                for (fields[first..], first..) |field, index| {
                    var buffer: [24]u8 = undefined;
                    const text = (if (index == first)
                        std.fmt.bufPrint(&buffer, "{d}", .{field})
                    else
                        std.fmt.bufPrint(&buffer, "{d:0>2}", .{field})) catch
                        return false;
                    if (index > first) try w.writeAll(":");
                    if (!try symbols.writeDecimal(w, text, true)) return false;
                }
            },
        }
        return true;
    }
};

fn decimalText(buffer: []u8, value: MessageArgument) ?[]const u8 {
    return switch (value) {
        .string, .bool => null,
        inline else => |number| std.fmt.bufPrint(buffer, "{d}", .{number}) catch null,
    };
}

fn expectFormat(
    expected: ?[]const u8,
    source: []const u8,
    ui: []const u8,
    arguments: []const Argument,
) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var failure: Failure = .{};
    const pattern = try compile(arena, source, &failure);
    const context: Context = try .init(arena, ui, 1);
    var buffer: [256]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    const written = try pattern.format(&w, ui, &context, arguments);
    if (expected) |text|
        try testing.expectEqualStrings(text, w.buffered())
    else
        try testing.expect(!written);
}

fn expectFailure(line: usize, message: []const u8, source: []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var failure: Failure = .{};
    try testing.expectError(
        error.InvalidPattern,
        compile(arena_state.allocator(), source, &failure),
    );
    try testing.expectEqual(line, failure.line);
    try testing.expectEqualStrings(message, failure.message);
}

test "pattern format" {
    const count = "{ $count ->\n   [one] One track\n  *[other] { $count } tracks\n}";
    try expectFormat(
        "One track",
        count,
        "en-US",
        &.{.{ .name = "count", .value = .{ .integer = 1 } }},
    );
    try expectFormat(
        "\u{2068}4\u{2069} tracks",
        count,
        "en-US",
        &.{.{ .name = "count", .value = .{ .integer = 4 } }},
    );
    try expectFormat(null, count, "en-US", &.{});
    try expectFormat(
        "Hello, \u{2068}Ann\u{2069}",
        "Hello, { $name }",
        "en-US",
        &.{.{ .name = "name", .value = .{ .string = "Ann" } }},
    );
    try expectFormat("a\n  b\nc", "a\n    b\n  c\r\n", "en-US", &.{});
    try expectFormat("{x}", "{ \"{\" }x{ \"}\" }", "en-US", &.{});
    try expectFormat(
        "1:02:05",
        "{ $d }",
        "en-US",
        &.{.{ .name = "d", .value = .{ .duration_millis = 3_725_000 } }},
    );
    try expectFormat(
        "1:05",
        "{ $d }",
        "en-US",
        &.{.{ .name = "d", .value = .{ .duration_millis = 65_999 } }},
    );
    try expectFormat(
        "1,234.5",
        "{ $n }",
        "en-US",
        &.{.{ .name = "n", .value = .{ .number = 1234.5 } }},
    );
    try expectFormat(
        "-1.234.567",
        "{ $n }",
        "de",
        &.{.{ .name = "n", .value = .{ .integer = -1234567 } }},
    );
    try expectFormat(
        null,
        "{ $n }",
        "en",
        &.{.{ .name = "n", .value = .{ .number = std.math.inf(f64) } }},
    );
    try expectFormat(null, "{ $t }", "en", &.{.{ .name = "t", .value = .{ .unix_millis = 0 } }});
    try expectFormat(
        "yes",
        "{ $b ->\n [true] yes\n *[false] no\n}",
        "en",
        &.{.{ .name = "b", .value = .{ .bool = true } }},
    );
}

test "pattern compile failures" {
    try expectFailure(3, "the pattern has no text", " \n  \n");
    try expectFailure(1, "`}` has no `{`; write a brace as `{ \"}\" }`", "a }");
    try expectFailure(2, "a text line after the first cannot start with `.`", "a\n .b");
    try expectFailure(
        2,
        "a text line after the first cannot start with `[` or `*`; write `{ \"[\" }`",
        "a\n[b]",
    );
    try expectFailure(1, "a name must start with a letter", "{ $1 }");
    try expectFailure(
        3,
        "a select expression has only one default variant",
        "{ $a ->\n *[x] y\n *[z] w\n}",
    );
    try expectFailure(
        3,
        "a select expression must have a default variant, written `*[key]`",
        "{ $a ->\n [x] y\n}",
    );
    try expectFailure(1, "an escape sequence in a string literal is not supported", "{ \"a\\n\" }");
    try expectFailure(
        1,
        "a message reference or a function is not supported; write a variable as `{ $name }`",
        "{ NUMBER($a) }",
    );
    try expectFailure(
        2,
        "a select expression in a variant is not supported",
        "{ $a ->\n *[x] { $b -> }\n}",
    );
}

test "pattern compile: no leak on allocation failure" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(gpa: Allocator) !void {
            var arena_state: std.heap.ArenaAllocator = .init(gpa);
            defer arena_state.deinit();
            var failure: Failure = .{};
            _ = try compile(
                arena_state.allocator(),
                "a { $b }\n  c { $d ->\n *[x] y { \"z\" }\n}",
                &failure,
            );
        }
    }.run, .{});
}
