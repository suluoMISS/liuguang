// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Writer = std.Io.Writer;
const testing = std.testing;
const tag_zig = @import("tag.zig");
const TextDirection = tag_zig.TextDirection;

pub const MessageArgument = union(enum) {
    string: []const u8,
    integer: i64,
    number: f64,
    bool: bool,
    duration_millis: u64,
    unix_millis: i64,
};

pub const Argument = struct {
    name: []const u8,
    value: MessageArgument,
};

pub const MessageRef = struct {
    key: []const u8,
    arguments: []const Argument = &.{},
    fallback: []const u8,
};

pub const Literal = struct {
    text: []const u8,
    language: ?[]const u8 = null,
    direction: ?TextDirection = null,
};

pub const UiText = union(enum) {
    literal: Literal,
    message: MessageRef,
};

pub fn sortArguments(items: []Argument) []Argument {
    std.mem.sort(Argument, items, {}, nameLessThan);
    var kept: usize = 0;
    for (items) |item| {
        if (kept > 0 and std.mem.eql(u8, items[kept - 1].name, item.name)) {
            items[kept - 1] = item;
            continue;
        }
        items[kept] = item;
        kept += 1;
    }
    return items[0..kept];
}

fn nameLessThan(_: void, lhs: Argument, rhs: Argument) bool {
    return std.mem.lessThan(u8, lhs.name, rhs.name);
}

pub const LocalizedField = enum { kind, text, language, direction, key, fallback, arguments };

pub const LocalizedFields = struct {
    kind: ?[]const u8 = null,
    text: ?[]const u8 = null,
    language: ??[]const u8 = null,
    direction: ??TextDirection = null,
    key: ?[]const u8 = null,
    fallback: ?[]const u8 = null,
    arguments: ?[]const Argument = null,
};

pub const ShapeError = error{
    UnknownKind,
    NoTextOrKey,
    LiteralCarriesMessageFields,
    MessageCarriesLiteralFields,
    MissingText,
    MissingKey,
    MissingFallback,
};

pub fn localizedText(fields: LocalizedFields) ShapeError!UiText {
    const Shape = enum { literal, message };
    const shape: Shape = if (fields.kind) |kind|
        std.meta.stringToEnum(Shape, kind) orelse return error.UnknownKind
    else if (fields.key != null)
        .message
    else if (fields.text != null)
        .literal
    else
        return error.NoTextOrKey;
    switch (shape) {
        .literal => {
            if (fields.key != null or fields.fallback != null or fields.arguments != null)
                return error.LiteralCarriesMessageFields;
            return .{ .literal = .{
                .text = fields.text orelse return error.MissingText,
                .language = fields.language orelse null,
                .direction = fields.direction orelse null,
            } };
        },
        .message => {
            if (fields.text != null or fields.language != null or fields.direction != null)
                return error.MessageCarriesLiteralFields;
            return .{ .message = .{
                .key = fields.key orelse return error.MissingKey,
                .fallback = fields.fallback orelse return error.MissingFallback,
                .arguments = fields.arguments orelse &.{},
            } };
        },
    }
}

pub fn writeShapeError(w: *Writer, err: ShapeError, fields: LocalizedFields) Writer.Error!void {
    switch (err) {
        error.UnknownKind => try w.print(
            "unknown variant `{s}`, expected `literal` or `message`",
            .{fields.kind orelse ""},
        ),
        error.NoTextOrKey => try w.writeAll(
            "localized text needs a literal `text` or a message `key`",
        ),
        error.LiteralCarriesMessageFields => try w.writeAll(
            "literal localized text cannot carry message fields",
        ),
        error.MessageCarriesLiteralFields => try w.writeAll(
            "message localized text cannot carry literal fields",
        ),
        error.MissingText => try w.writeAll("missing field `text`"),
        error.MissingKey => try w.writeAll("missing field `key`"),
        error.MissingFallback => try w.writeAll("missing field `fallback`"),
    }
}

fn expectShapeError(expected: []const u8, fields: LocalizedFields) !void {
    const err = if (localizedText(fields)) |_| return error.TestExpectedError else |e| e;
    var buffer: [128]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    try writeShapeError(&w, err, fields);
    try testing.expectEqualStrings(expected, w.buffered());
}

test "localizedText: SPEC.md 11.3 examples" {
    const play = try localizedText(.{ .text = "Play" });
    try testing.expectEqualStrings("Play", play.literal.text);
    try testing.expectEqual(null, play.literal.language);

    const x =
        try localizedText(.{ .kind = "literal", .text = "x", .language = @as(?[]const u8, null) });
    try testing.expectEqual(null, x.literal.language);

    const k = try localizedText(.{ .key = "k", .fallback = "F" });
    try testing.expectEqualStrings("k", k.message.key);
    try testing.expectEqualStrings("F", k.message.fallback);
    try testing.expectEqual(0, k.message.arguments.len);

    try expectShapeError("missing field `fallback`", .{ .kind = "message", .key = "k" });
    try expectShapeError(
        "unknown variant `other`, expected `literal` or `message`",
        .{ .kind = "other" },
    );
    try expectShapeError(
        "localized text needs a literal `text` or a message `key`",
        .{ .fallback = "F" },
    );
    try expectShapeError(
        "message localized text cannot carry literal fields",
        .{ .text = "x", .key = "k" },
    );
    try expectShapeError(
        "literal localized text cannot carry message fields",
        .{ .kind = "literal", .text = "x", .fallback = "F" },
    );
    try expectShapeError("missing field `text`", .{ .kind = "literal" });
    try expectShapeError("missing field `key`", .{ .kind = "message", .fallback = "F" });
    try expectShapeError(
        "message localized text cannot carry literal fields",
        .{ .key = "k", .fallback = "F", .direction = @as(?TextDirection, null) },
    );
}

test "localizedText keeps the literal language and direction" {
    const text =
        try localizedText(.{ .text = "שלום", .language = "he", .direction = .right_to_left });
    try testing.expectEqualStrings("he", text.literal.language.?);
    try testing.expectEqual(.right_to_left, text.literal.direction.?);
}

test "sortArguments: byte order, the last duplicate stays" {
    var items = [_]Argument{
        .{ .name = "b", .value = .{ .integer = 1 } },
        .{ .name = "a", .value = .{ .bool = true } },
        .{ .name = "b", .value = .{ .integer = 2 } },
        .{ .name = "B", .value = .{ .string = "upper" } },
    };
    const sorted = sortArguments(&items);
    try testing.expectEqual(3, sorted.len);
    try testing.expectEqualStrings("B", sorted[0].name);
    try testing.expectEqualStrings("a", sorted[1].name);
    try testing.expectEqual(2, sorted[2].value.integer);
}

test "LocalizedField names" {
    try testing.expectEqual(.arguments, std.meta.stringToEnum(LocalizedField, "arguments").?);
    try testing.expectEqual(null, std.meta.stringToEnum(LocalizedField, "Kind"));
}
