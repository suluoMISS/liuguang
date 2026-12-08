// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const testing = std.testing;
const pattern_zig = @import("pattern.zig");
const Pattern = pattern_zig.Pattern;
const Context = @import("context.zig").Context;
const tag_zig = @import("tag.zig");
const orderText = @import("cldr.zig").orderText;
const all = @import("cldr.zig").all;
const Tag = tag_zig.Tag;
const TextDirection = tag_zig.TextDirection;
const text_zig = @import("text.zig");
const UiText = text_zig.UiText;
const Literal = text_zig.Literal;
const MessageRef = text_zig.MessageRef;
const Argument = text_zig.Argument;

pub const catalog_format_major: u32 = 1;
pub const source_locale_default = "en-US";
const max_owner_bytes = 128;
const max_key_bytes = 256;
const max_pattern_bytes = 65536;

pub const CatalogEntry = struct {
    key: []const u8,
    pattern: []const u8,
};

pub const CatalogDocument = struct {
    format_major: u32,
    owner: []const u8,
    locale: []const u8,
    messages: []const CatalogEntry,
};

pub const CatalogError = Allocator.Error || error{
    UnsupportedFormatMajor,
    OwnerMismatch,
    EmptyCatalog,
    InvalidOwner,
    InvalidKey,
    DuplicateKey,
    ForeignKey,
    InvalidPattern,
};

pub const CatalogFailure = struct {
    owner: []const u8 = "",
    found: []const u8 = "",
    found_major: u32 = 0,
    key: []const u8 = "",
    line: usize = 0,
    message: []const u8 = "",
};

pub fn writeCatalogError(w: *Writer, err: CatalogError, failure: CatalogFailure) Writer.Error!void {
    switch (err) {
        error.UnsupportedFormatMajor => try w.print(
            "unsupported catalog format major {d}; expected {d}",
            .{ failure.found_major, catalog_format_major },
        ),
        error.OwnerMismatch => try w.print(
            "catalog owner {s} does not match verified package owner {s}",
            .{ failure.found, failure.owner },
        ),
        error.EmptyCatalog => try w.writeAll("catalog must contain at least one message"),
        error.InvalidOwner => try w.print("invalid catalog owner: {s}", .{failure.owner}),
        error.InvalidKey => try w.print("invalid catalog message key: {s}", .{failure.key}),
        error.DuplicateKey => try w.print("duplicate catalog message key: {s}", .{failure.key}),
        error.ForeignKey => try w.print(
            "catalog key {s} is outside owner {s}",
            .{ failure.key, failure.owner },
        ),
        error.InvalidPattern => if (failure.line == 0)
            try w.print(
                "invalid catalog pattern for {s}: pattern must contain 1..={d} UTF-8 bytes",
                .{ failure.key, max_pattern_bytes },
            )
        else
            try w.print(
                "invalid catalog pattern for {s}: line {d}: {s}",
                .{ failure.key, failure.line, failure.message },
            ),
        error.OutOfMemory => try w.writeAll("out of memory"),
    }
}

pub const OwnerInstall = struct {
    owner: []const u8,
    source_locale: []const u8,
    locales: []const []const u8,
    replaced: bool,
};

pub const ResolutionSource = union(enum) {
    literal,
    catalog: []const u8,
    pseudo_expanded: []const u8,
    pseudo_rtl: []const u8,
    message_fallback,
};

pub const Diagnostic = struct {
    kind: Kind,
    key: []const u8,
    locale: ?[]const u8 = null,

    pub const Kind = enum { invalid_key, missing_key, invalid_arguments, missing_owner };
};

pub const ResolvedText = struct {
    text: []const u8,
    language: ?[]const u8,
    direction: TextDirection,
    source: ResolutionSource,
    generation: u64,
    diagnostics: []const Diagnostic = &.{},
};

const Catalog = struct {
    locale: []const u8,
    keys: []const []const u8,
    patterns: []const Pattern,

    fn find(catalog: Catalog, key: []const u8) ?Pattern {
        const index = std.sort.binarySearch([]const u8, catalog.keys, key, orderText) orelse
            return null;
        return catalog.patterns[index];
    }
};

const Owner = struct {
    arena: std.heap.ArenaAllocator,
    name: []const u8,
    source_locale: []const u8,
    catalogs: []const Catalog,

    fn catalog(owner: *const Owner, locale: []const u8) ?Catalog {
        for (owner.catalogs) |item| if (std.mem.eql(u8, item.locale, locale)) return item;
        return null;
    }

    fn resolve(
        owner: *const Owner,
        arena: Allocator,
        context: *const Context,
        message: MessageRef,
    ) Allocator.Error!ResolvedText {
        if (!validKey(message.key) or !keyBelongsTo(owner.name, message.key)) {
            const diagnostics = try arena.alloc(Diagnostic, 1);
            diagnostics[0] = .{ .kind = .invalid_key, .key = message.key };
            return owner.messageFallback(arena, context, message, diagnostics);
        }
        const ui = Tag.of(context.ui_locale);
        if (ui.isPseudoExpanded() or ui.isPseudoRtl())
            return owner.resolvePseudo(arena, context, message, ui.isPseudoRtl());

        const chain = try context.catalogFallbacks(arena, owner.source_locale);
        var diagnostics: std.ArrayList(Diagnostic) = try .initCapacity(arena, chain.len + 1);
        for (chain) |locale| {
            const item = owner.catalog(locale) orelse continue;
            const found = item.find(message.key) orelse continue;
            if (try render(arena, found, item.locale, context, message.arguments)) |text| return .{
                .text = text,
                .language = item.locale,
                .direction = context.resolvedDirection(item.locale),
                .source = .{ .catalog = item.locale },
                .generation = context.generation,
                .diagnostics = diagnostics.items,
            };
            diagnostics.appendAssumeCapacity(
                .{ .kind = .invalid_arguments, .key = message.key, .locale = item.locale },
            );
        }
        diagnostics.appendAssumeCapacity(.{ .kind = .missing_key, .key = message.key });
        return owner.messageFallback(arena, context, message, diagnostics.items);
    }

    fn resolvePseudo(
        owner: *const Owner,
        arena: Allocator,
        context: *const Context,
        message: MessageRef,
        rtl: bool,
    ) Allocator.Error!ResolvedText {
        var diagnostics: std.ArrayList(Diagnostic) = try .initCapacity(arena, 2);
        const found = if (owner.catalog(owner.source_locale)) |item|
            item.find(message.key)
        else
            null;
        const rendered = if (found) |item|
            try render(arena, item, owner.source_locale, context, message.arguments)
        else
            null;
        if (found != null and rendered == null)
            diagnostics.appendAssumeCapacity(
                .{ .kind = .invalid_arguments, .key = message.key, .locale = owner.source_locale },
            );
        if (rendered == null)
            diagnostics.appendAssumeCapacity(.{ .kind = .missing_key, .key = message.key });
        return pseudoResult(
            arena,
            context,
            rendered orelse message.fallback,
            rtl,
            owner.source_locale,
            diagnostics.items,
        );
    }

    fn messageFallback(
        owner: *const Owner,
        arena: Allocator,
        context: *const Context,
        message: MessageRef,
        diagnostics: []const Diagnostic,
    ) Allocator.Error!ResolvedText {
        var failure: pattern_zig.Failure = .{};
        const compiled = pattern_zig.compile(arena, message.fallback, &failure) catch |err|
            if (err == error.OutOfMemory) return error.OutOfMemory else null;
        const formatted = if (compiled) |item|
            try render(arena, item, owner.source_locale, context, message.arguments)
        else
            null;
        return .{
            .text = formatted orelse message.fallback,
            .language = owner.source_locale,
            .direction = context.resolvedDirection(owner.source_locale),
            .source = .message_fallback,
            .generation = context.generation,
            .diagnostics = diagnostics,
        };
    }
};

fn pseudoResult(
    arena: Allocator,
    context: *const Context,
    text: []const u8,
    rtl: bool,
    base: []const u8,
    diagnostics: []const Diagnostic,
) Allocator.Error!ResolvedText {
    return .{
        .text = if (rtl) try pseudoRtl(arena, text) else try pseudoExpand(arena, text),
        .language = context.ui_locale,
        .direction = if (rtl) .right_to_left else .left_to_right,
        .source = if (rtl) .{ .pseudo_rtl = base } else .{ .pseudo_expanded = base },
        .generation = context.generation,
        .diagnostics = diagnostics,
    };
}

fn render(
    arena: Allocator,
    pattern: Pattern,
    language: []const u8,
    context: *const Context,
    arguments: []const Argument,
) Allocator.Error!?[]const u8 {
    var out: Writer.Allocating = .init(arena);
    const done = pattern.format(&out.writer, language, context, arguments) catch
        return error.OutOfMemory;
    if (!done) {
        out.deinit();
        return null;
    }
    return try out.toOwnedSlice();
}

pub const OwnerTextResolver = struct {
    gpa: Allocator,
    entries: std.ArrayList(Owner) = .empty,

    pub fn init(gpa: Allocator) OwnerTextResolver {
        return .{ .gpa = gpa };
    }

    pub fn deinit(resolver: *OwnerTextResolver) void {
        for (resolver.entries.items) |*entry| entry.arena.deinit();
        resolver.entries.deinit(resolver.gpa);
    }

    pub fn installOwner(
        resolver: *OwnerTextResolver,
        owner: []const u8,
        documents: []const CatalogDocument,
        failure: *CatalogFailure,
    ) CatalogError!OwnerInstall {
        if (!validOwner(owner)) {
            failure.owner = owner;
            return error.InvalidOwner;
        }
        if (documents.len == 0) return error.EmptyCatalog;
        try resolver.entries.ensureUnusedCapacity(resolver.gpa, 1);

        const back = if (builtin.is_test) resolver.gpa else std.heap.page_allocator;
        var arena_state: std.heap.ArenaAllocator = .init(back);
        errdefer arena_state.deinit();
        const arena = arena_state.allocator();
        var scratch_state: std.heap.ArenaAllocator = .init(back);
        defer scratch_state.deinit();
        const scratch = scratch_state.allocator();
        const compiled = try scratch.alloc(Catalog, documents.len);
        for (documents, compiled) |document, *item| {
            item.* = try compileDocument(arena, scratch, owner, document, failure);
        }

        const source = for (documents, 0..) |document, index| {
            if (std.mem.eql(u8, document.locale, source_locale_default)) break index;
        } else 0;
        const catalogs = try arena.alloc(Catalog, documents.len);
        const locales = try arena.alloc([]const u8, documents.len);
        catalogs[0] = compiled[source];
        locales[0] = compiled[source].locale;
        var count: usize = 1;
        for (compiled, 0..) |item, index| {
            if (index == source) continue;
            const slot = for (catalogs[0..count], 0..) |kept, position| {
                if (std.mem.eql(u8, kept.locale, item.locale)) break position;
            } else next: {
                locales[count] = item.locale;
                count += 1;
                break :next count - 1;
            };
            catalogs[slot] = item;
        }

        const name = try arena.dupe(u8, owner);
        const entry: Owner = .{
            .arena = arena_state,
            .name = name,
            .source_locale = compiled[source].locale,
            .catalogs = catalogs[0..count],
        };
        const result: OwnerInstall = .{
            .owner = entry.name,
            .source_locale = entry.source_locale,
            .locales = locales[0..count],
            .replaced = resolver.find(owner) != null,
        };
        const position = std.sort.lowerBound(Owner, resolver.entries.items, owner, orderOwner);
        if (result.replaced) {
            resolver.entries.items[position].arena.deinit();
            resolver.entries.items[position] = entry;
        } else resolver.entries.insertAssumeCapacity(position, entry);
        return result;
    }

    pub fn retireOwner(resolver: *OwnerTextResolver, owner: []const u8) bool {
        const index = std.sort.binarySearch(Owner, resolver.entries.items, owner, orderOwner) orelse
            return false;
        var removed = resolver.entries.orderedRemove(index);
        removed.arena.deinit();
        return true;
    }

    pub fn owners(
        resolver: *const OwnerTextResolver,
        arena: Allocator,
    ) Allocator.Error![]const []const u8 {
        const names = try arena.alloc([]const u8, resolver.entries.items.len);
        for (resolver.entries.items, names) |entry, *name| name.* = entry.name;
        return names;
    }

    pub fn ownerOfKey(resolver: *const OwnerTextResolver, key: []const u8) ?[]const u8 {
        var best: ?[]const u8 = null;
        for (resolver.entries.items) |entry| {
            if (keyBelongsTo(entry.name, key) and
                entry.name.len > (if (best) |name| name.len else 0)) best = entry.name;
        }
        return best;
    }

    pub fn resolve(
        resolver: *const OwnerTextResolver,
        arena: Allocator,
        context: *const Context,
        text: UiText,
        owner_hint: ?[]const u8,
    ) Allocator.Error!ResolvedText {
        const message = switch (text) {
            .literal => |literal| return resolveLiteral(context, literal),
            .message => |message| message,
        };
        const name = owner_hint orelse resolver.ownerOfKey(message.key);
        const entry = if (name) |owner| resolver.find(owner) else null;
        if (entry) |owner| return owner.resolve(arena, context, message);

        const diagnostics = try arena.alloc(Diagnostic, 1);
        diagnostics[0] = .{ .kind = .missing_owner, .key = message.key };
        const ui = Tag.of(context.ui_locale);
        if (ui.isPseudoExpanded() or ui.isPseudoRtl())
            return pseudoResult(
                arena,
                context,
                message.fallback,
                ui.isPseudoRtl(),
                source_locale_default,
                diagnostics,
            );
        return .{
            .text = message.fallback,
            .language = source_locale_default,
            .direction = context.resolvedDirection(source_locale_default),
            .source = .message_fallback,
            .generation = context.generation,
            .diagnostics = diagnostics,
        };
    }

    fn find(resolver: *const OwnerTextResolver, owner: []const u8) ?*const Owner {
        const index = std.sort.binarySearch(Owner, resolver.entries.items, owner, orderOwner) orelse
            return null;
        return &resolver.entries.items[index];
    }
};

fn resolveLiteral(context: *const Context, literal: Literal) ResolvedText {
    const explicit = literal.direction orelse .auto;
    return .{
        .text = literal.text,
        .language = literal.language,
        .direction = if (explicit != .auto)
            explicit
        else if (literal.language) |language|
            Tag.of(language).contentDirection()
        else if (literal.direction != null)
            .auto
        else
            context.resolvedDirection(null),
        .source = .literal,
        .generation = context.generation,
    };
}

fn compileDocument(
    arena: Allocator,
    scratch: Allocator,
    owner: []const u8,
    document: CatalogDocument,
    failure: *CatalogFailure,
) CatalogError!Catalog {
    if (document.format_major != catalog_format_major) {
        failure.found_major = document.format_major;
        return error.UnsupportedFormatMajor;
    }
    if (!std.mem.eql(u8, document.owner, owner)) {
        failure.owner = owner;
        failure.found = document.owner;
        return error.OwnerMismatch;
    }
    const order = try scratch.alloc(*const CatalogEntry, document.messages.len);
    for (document.messages, order) |*message, *item| item.* = message;
    std.mem.sort(*const CatalogEntry, order, {}, entryLessThan);
    for (order, 0..) |message, index| {
        failure.key = message.key;
        if (!validKey(message.key)) return error.InvalidKey;
        const size = message.pattern.len;
        if (size == 0 or size > max_pattern_bytes) return error.InvalidPattern;
        const repeated = index > 0 and std.mem.eql(u8, order[index - 1].key, message.key);
        if (repeated) return error.DuplicateKey;
    }
    if (order.len == 0) return error.EmptyCatalog;

    const keys = try arena.alloc([]const u8, order.len);
    const patterns = try arena.alloc(Pattern, order.len);
    for (order, keys, patterns) |message, *key, *compiled| {
        var detail: pattern_zig.Failure = .{};
        compiled.* = pattern_zig.compile(arena, message.pattern, &detail) catch |err| {
            failure.key = message.key;
            failure.line = detail.line;
            failure.message = detail.message;
            return err;
        };
        key.* = try arena.dupe(u8, message.key);
    }
    for (order) |message| {
        if (!keyBelongsTo(owner, message.key)) {
            failure.owner = owner;
            failure.key = message.key;
            return error.ForeignKey;
        }
    }
    return .{ .locale = try arena.dupe(u8, document.locale), .keys = keys, .patterns = patterns };
}

fn entryLessThan(_: void, left: *const CatalogEntry, right: *const CatalogEntry) bool {
    return std.mem.lessThan(u8, left.key, right.key);
}

fn orderOwner(name: []const u8, entry: Owner) std.math.Order {
    return std.mem.order(u8, name, entry.name);
}

fn isNameByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_' or byte == '.';
}

fn validOwner(owner: []const u8) bool {
    return owner.len > 0 and owner.len <= max_owner_bytes and owner[0] != '.' and
        owner[owner.len - 1] != '.' and
        std.mem.indexOf(u8, owner, "..") == null and all(owner, isNameByte);
}

fn validKey(key: []const u8) bool {
    if (key.len > max_key_bytes or std.mem.indexOfScalar(u8, key, '.') == null) return false;
    return all(key, isNameByte);
}

fn keyBelongsTo(owner: []const u8, key: []const u8) bool {
    return std.mem.startsWith(u8, key, owner) and key.len > owner.len and key[owner.len] == '.';
}

const isolate_open = [_][]const u8{ "\u{2066}", "\u{2067}", "\u{2068}" };
const isolate_close = "\u{2069}";

fn accent(byte: u8) ?[]const u8 {
    return switch (byte) {
        'a' => "á",
        'A' => "Á",
        'e' => "ë",
        'E' => "Ë",
        'i' => "ï",
        'I' => "Ï",
        'o' => "ô",
        'O' => "Ô",
        'u' => "ü",
        'U' => "Ü",
        'y' => "ý",
        'Y' => "Ý",
        else => null,
    };
}

const PseudoWalk = struct {
    input: []const u8,
    index: usize = 0,
    depth: usize = 0,

    fn next(walk: *PseudoWalk) ?[]const u8 {
        if (walk.index >= walk.input.len) return null;
        const rest = walk.input[walk.index..];
        for (isolate_open) |mark| if (std.mem.startsWith(u8, rest, mark)) {
            walk.depth += 1;
            walk.index += mark.len;
            return mark;
        };
        if (std.mem.startsWith(u8, rest, isolate_close)) {
            walk.depth -|= 1;
            walk.index += isolate_close.len;
            return isolate_close;
        }
        walk.index += 1;
        if (walk.depth == 0) if (accent(rest[0])) |changed| return changed;
        return rest[0..1];
    }
};

pub fn pseudoExpand(arena: Allocator, input: []const u8) Allocator.Error![]u8 {
    var size: usize = 0;
    var changed: usize = 0;
    var walk: PseudoWalk = .{ .input = input };
    while (walk.next()) |piece| {
        size += piece.len;
        if (piece.len == 2) changed += 1;
    }
    const padding = @max((changed + 2) / 3, 2);
    var out: std.ArrayList(u8) = try .initCapacity(arena, size + padding * "·".len + "⟦⟧".len);
    out.appendSliceAssumeCapacity("⟦");
    walk = .{ .input = input };
    while (walk.next()) |piece| out.appendSliceAssumeCapacity(piece);
    for (0..padding) |_| out.appendSliceAssumeCapacity("·");
    out.appendSliceAssumeCapacity("⟧");
    return out.items;
}

pub fn pseudoRtl(arena: Allocator, input: []const u8) Allocator.Error![]u8 {
    return std.mem.concat(arena, u8, &.{ "\u{2067}⟦", input, "⟧\u{2069}" });
}

fn testDocument(
    owner: []const u8,
    locale: []const u8,
    messages: []const CatalogEntry,
) CatalogDocument {
    return .{ .format_major = 1, .owner = owner, .locale = locale, .messages = messages };
}

fn expectInstallError(
    expected: []const u8,
    owner: []const u8,
    documents: []const CatalogDocument,
) !void {
    var resolver: OwnerTextResolver = .init(testing.allocator);
    defer resolver.deinit();
    var failure: CatalogFailure = .{};
    const err = if (resolver.installOwner(owner, documents, &failure)) |_|
        return error.TestUnexpectedResult
    else |err|
        err;
    var buffer: [512]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    try writeCatalogError(&w, err, failure);
    try testing.expectEqualStrings(expected, w.buffered());
    try testing.expectEqual(@as(usize, 0), resolver.entries.items.len);
}

test "installOwner: SPEC.md 12.3 error texts" {
    try expectInstallError(
        "invalid catalog owner: .ui",
        ".ui",
        &.{testDocument(".ui", "en-US", &.{.{ .key = "ui.a", .pattern = "A" }})},
    );
    try expectInstallError("catalog must contain at least one message", "ui", &.{});
    try expectInstallError(
        "unsupported catalog format major 2; expected 1",
        "ui",
        &.{.{ .format_major = 2, .owner = "ui", .locale = "en-US", .messages = &.{} }},
    );
    try expectInstallError(
        "catalog owner other does not match verified package owner ui",
        "ui",
        &.{testDocument("other", "en-US", &.{.{ .key = "ui.a", .pattern = "A" }})},
    );
    try expectInstallError(
        "invalid catalog message key: nodot",
        "ui",
        &.{testDocument("ui", "en-US", &.{.{ .key = "nodot", .pattern = "A" }})},
    );
    try expectInstallError(
        "invalid catalog pattern for ui.a: pattern must contain 1..=65536 UTF-8 bytes",
        "ui",
        &.{testDocument("ui", "en-US", &.{.{ .key = "ui.a", .pattern = "" }})},
    );
    try expectInstallError(
        "duplicate catalog message key: ui.a",
        "ui",
        &.{
            testDocument(
                "ui",
                "en-US",
                &.{ .{ .key = "ui.a", .pattern = "A" }, .{ .key = "ui.a", .pattern = "B" } },
            ),
        },
    );
    try expectInstallError(
        "catalog must contain at least one message",
        "ui",
        &.{testDocument("ui", "en-US", &.{})},
    );
    try expectInstallError(
        "invalid catalog pattern for ui.b: line 1: a name must start with a letter",
        "ui",
        &.{
            testDocument(
                "ui",
                "en-US",
                &.{ .{ .key = "ui.b", .pattern = "{ $1 }" }, .{ .key = "x.c", .pattern = "C" } },
            ),
        },
    );
    try expectInstallError(
        "catalog key other.title is outside owner player-ui",
        "player-ui",
        &.{
            testDocument(
                "player-ui",
                "en-US",
                &.{
                    .{ .key = "player-ui.title", .pattern = "T" },
                    .{ .key = "other.title", .pattern = "O" },
                },
            ),
        },
    );
    try expectInstallError("catalog key ui.b is outside owner ui.a", "ui.a", &.{
        testDocument("ui.a", "fr", &.{.{ .key = "ui.a.x", .pattern = "X" }}),
        testDocument("ui.a", "en-US", &.{.{ .key = "ui.b", .pattern = "B" }}),
    });
    const key = "core-session.queue-summary";
    const one_line = "{ $count -> [one] One track *[other] { $count } tracks } · { $length }";
    const broken = [_]CatalogEntry{.{ .key = key, .pattern = one_line }};
    const refused = "invalid catalog pattern for " ++ key ++ ": line 1: ";
    const bad = testDocument("core-session", "en-US", &broken);
    try expectInstallError(refused ++ "a line break must follow `->`", "core-session", &.{bad});
}

test "installOwner: source, locales, replace and retire (SPEC.md 12.4)" {
    var resolver: OwnerTextResolver = .init(testing.allocator);
    defer resolver.deinit();
    var failure: CatalogFailure = .{};
    const first = try resolver.installOwner("ui", &.{
        testDocument("ui", "fr", &.{.{ .key = "ui.a", .pattern = "Un" }}),
        testDocument("ui", "en-US", &.{.{ .key = "ui.a", .pattern = "One" }}),
        testDocument("ui", "de", &.{.{ .key = "ui.a", .pattern = "Eins" }}),
        testDocument("ui", "fr", &.{.{ .key = "ui.a", .pattern = "Une" }}),
    }, &failure);
    try testing.expectEqualStrings("en-US", first.source_locale);
    try testing.expectEqual(@as(usize, 3), first.locales.len);
    try testing.expectEqualStrings("en-US", first.locales[0]);
    try testing.expectEqualStrings("fr", first.locales[1]);
    try testing.expectEqualStrings("de", first.locales[2]);
    try testing.expect(!first.replaced);

    const second = try resolver.installOwner(
        "ui",
        &.{testDocument("ui", "ja", &.{.{ .key = "ui.a", .pattern = "Ichi" }})},
        &failure,
    );
    try testing.expect(second.replaced);
    try testing.expectEqualStrings("ja", second.source_locale);
    _ = try resolver.installOwner(
        "ui.sub",
        &.{testDocument("ui.sub", "en-US", &.{.{ .key = "ui.sub.a", .pattern = "S" }})},
        &failure,
    );
    try testing.expectEqualStrings(
        "ui.sub",
        resolver.ownerOfKey("ui.sub.a") orelse return error.TestUnexpectedResult,
    );
    try testing.expectEqualStrings(
        "ui",
        resolver.ownerOfKey("ui.subx") orelse return error.TestUnexpectedResult,
    );
    try testing.expect(resolver.ownerOfKey("uix.a") == null);

    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const names = try resolver.owners(arena_state.allocator());
    try testing.expectEqual(@as(usize, 2), names.len);
    try testing.expectEqualStrings("ui", names[0]);
    try testing.expect(resolver.retireOwner("ui"));
    try testing.expect(!resolver.retireOwner("ui"));
    try testing.expectEqualStrings(
        "ui.sub",
        resolver.ownerOfKey("ui.sub.a") orelse return error.TestUnexpectedResult,
    );
    try testing.expect(resolver.ownerOfKey("ui.a") == null);
}

fn expectResolved(
    resolver: *const OwnerTextResolver,
    ui_locale: []const u8,
    text: UiText,
    hint: ?[]const u8,
    expected_text: []const u8,
    expected_language: ?[]const u8,
    expected_direction: TextDirection,
    expected_source: std.meta.Tag(ResolutionSource),
    expected_diagnostics: []const Diagnostic.Kind,
) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const context =
        try (try Context.init(arena, ui_locale, 7)).withFallbackLocales(arena, &.{"fr"});
    const resolved = try resolver.resolve(arena, &context, text, hint);
    try testing.expectEqualStrings(expected_text, resolved.text);
    if (expected_language) |language|
        try testing.expectEqualStrings(
            language,
            resolved.language orelse return error.TestUnexpectedResult,
        )
    else
        try testing.expect(resolved.language == null);
    try testing.expectEqual(expected_direction, resolved.direction);
    try testing.expectEqual(expected_source, std.meta.activeTag(resolved.source));
    try testing.expectEqual(@as(u64, 7), resolved.generation);
    try testing.expectEqual(expected_diagnostics.len, resolved.diagnostics.len);
    for (expected_diagnostics, resolved.diagnostics) |kind, diagnostic|
        try testing.expectEqual(kind, diagnostic.kind);
}

test "installOwner keeps the patterns after the caller frees the source" {
    const source = "{ \"[\" }{ $name }{ $kind ->\n [a] Ay\n *[other] Oh\n}";
    const messages = [_]CatalogEntry{.{ .key = "ui.mix", .pattern = source }};
    var kept: OwnerTextResolver = .init(testing.allocator);
    defer kept.deinit();
    var freed: OwnerTextResolver = .init(testing.allocator);
    defer freed.deinit();
    var failure: CatalogFailure = .{};
    _ = try kept.installOwner("ui", &.{testDocument("ui", "en-US", &messages)}, &failure);
    {
        var scratch: std.heap.ArenaAllocator = .init(testing.allocator);
        defer scratch.deinit();
        const copy = try scratch.allocator().dupe(u8, source);
        const key = try scratch.allocator().dupe(u8, "ui.mix");
        const entries = [_]CatalogEntry{.{ .key = key, .pattern = copy }};
        _ = try freed.installOwner("ui", &.{testDocument("ui", "en-US", &entries)}, &failure);
    }
    const arguments: []const Argument = &.{
        .{ .name = "kind", .value = .{ .string = "a" } },
        .{ .name = "name", .value = .{ .string = "Ann" } },
    };
    const text: UiText = .{
        .message = .{ .key = "ui.mix", .arguments = arguments, .fallback = "x" },
    };
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const context: Context = try .init(arena, "en-US", 1);
    const want = try kept.resolve(arena, &context, text, null);
    const got = try freed.resolve(arena, &context, text, null);
    try testing.expect(want.source == .catalog);
    try testing.expectEqualStrings(want.text, got.text);
    try testing.expect(std.mem.indexOf(u8, got.text, "Ann") != null);
    try testing.expect(std.mem.indexOf(u8, got.text, "Ay") != null);
}

test "resolve: SPEC.md 12.6 paths" {
    var resolver: OwnerTextResolver = .init(testing.allocator);
    defer resolver.deinit();
    var failure: CatalogFailure = .{};
    _ = try resolver.installOwner("ui", &.{
        testDocument(
            "ui",
            "en-US",
            &.{
                .{ .key = "ui.play", .pattern = "Play" },
                .{ .key = "ui.hello", .pattern = "Hello, { $name }" },
                .{ .key = "ui.only", .pattern = "Only" },
            },
        ),
        testDocument(
            "ui",
            "fr",
            &.{
                .{ .key = "ui.play", .pattern = "Lire" },
                .{ .key = "ui.hello", .pattern = "Salut { $other }" },
            },
        ),
        testDocument("ui", "ar", &.{.{ .key = "ui.play", .pattern = "تشغيل" }}),
    }, &failure);
    const name: []const Argument = &.{.{ .name = "name", .value = .{ .string = "Ann" } }};
    const play: UiText = .{ .message = .{ .key = "ui.play", .fallback = "Play!" } };
    const hello: UiText = .{
        .message = .{ .key = "ui.hello", .arguments = name, .fallback = "Hi" },
    };

    try expectResolved(
        &resolver,
        "fr-FR",
        play,
        null,
        "Lire",
        "fr",
        .left_to_right,
        .catalog,
        &.{},
    );
    try expectResolved(&resolver, "ar", play, null, "تشغيل", "ar", .right_to_left, .catalog, &.{});
    try expectResolved(
        &resolver,
        "de",
        .{ .message = .{ .key = "ui.only", .fallback = "x" } },
        null,
        "Only",
        "en-US",
        .left_to_right,
        .catalog,
        &.{},
    );
    try expectResolved(
        &resolver,
        "fr",
        hello,
        null,
        "Hello, \u{2068}Ann\u{2069}",
        "en-US",
        .left_to_right,
        .catalog,
        &.{.invalid_arguments},
    );
    try expectResolved(
        &resolver,
        "fr",
        .{ .message = .{ .key = "ui.none", .arguments = name, .fallback = "Bye { $name }" } },
        null,
        "Bye \u{2068}Ann\u{2069}",
        "en-US",
        .left_to_right,
        .message_fallback,
        &.{.missing_key},
    );
    try expectResolved(
        &resolver,
        "fr",
        .{ .message = .{ .key = "ui.none", .fallback = "Bye { $name }" } },
        null,
        "Bye { $name }",
        "en-US",
        .left_to_right,
        .message_fallback,
        &.{.missing_key},
    );
    try expectResolved(
        &resolver,
        "fr",
        .{ .message = .{ .key = "other.play", .fallback = "P" } },
        "ui",
        "P",
        "en-US",
        .left_to_right,
        .message_fallback,
        &.{.invalid_key},
    );
    try expectResolved(
        &resolver,
        "fr",
        .{ .message = .{ .key = "x.play", .fallback = "P" } },
        null,
        "P",
        "en-US",
        .left_to_right,
        .message_fallback,
        &.{.missing_owner},
    );
    try expectResolved(
        &resolver,
        "ar",
        .{ .message = .{ .key = "ui.play", .fallback = "P" } },
        "nobody",
        "P",
        "en-US",
        .left_to_right,
        .message_fallback,
        &.{.missing_owner},
    );
    try expectResolved(
        &resolver,
        "en-XA",
        play,
        null,
        "⟦Pláý··⟧",
        "en-XA",
        .left_to_right,
        .pseudo_expanded,
        &.{},
    );
    try expectResolved(
        &resolver,
        "ar-XB",
        play,
        null,
        "\u{2067}⟦Play⟧\u{2069}",
        "ar-XB",
        .right_to_left,
        .pseudo_rtl,
        &.{},
    );
    try expectResolved(
        &resolver,
        "en-XA",
        .{ .message = .{ .key = "ui.hello", .fallback = "Hi" } },
        null,
        "⟦Hï··⟧",
        "en-XA",
        .left_to_right,
        .pseudo_expanded,
        &.{ .invalid_arguments, .missing_key },
    );
    try expectResolved(
        &resolver,
        "en-XA",
        .{ .message = .{ .key = "x.a", .fallback = "Hi" } },
        null,
        "⟦Hï··⟧",
        "en-XA",
        .left_to_right,
        .pseudo_expanded,
        &.{.missing_owner},
    );
    try expectResolved(
        &resolver,
        "fr",
        .{ .literal = .{ .text = "שלום", .language = "he" } },
        null,
        "שלום",
        "he",
        .right_to_left,
        .literal,
        &.{},
    );
    try expectResolved(
        &resolver,
        "ar",
        .{ .literal = .{ .text = "a" } },
        null,
        "a",
        null,
        .right_to_left,
        .literal,
        &.{},
    );
    try expectResolved(
        &resolver,
        "ar",
        .{ .literal = .{ .text = "a", .direction = .auto } },
        null,
        "a",
        null,
        .auto,
        .literal,
        &.{},
    );
    try expectResolved(
        &resolver,
        "ar",
        .{ .literal = .{ .text = "a", .language = "he", .direction = .left_to_right } },
        null,
        "a",
        "he",
        .left_to_right,
        .literal,
        &.{},
    );
}

test "pseudoExpand and pseudoRtl: SPEC.md 12.7" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("⟦Pláý··⟧", try pseudoExpand(arena, "Play"));
    try testing.expectEqualStrings("⟦··⟧", try pseudoExpand(arena, ""));
    try testing.expectEqualStrings("⟦áëïôüýÁËÏÔÜÝ····⟧", try pseudoExpand(arena, "aeiouyAEIOUY"));
    try testing.expectEqualStrings(
        "⟦x \u{2068}ae\u{2069} á\u{2069}ë·· é··⟧",
        try pseudoExpand(arena, "x \u{2068}ae\u{2069} a\u{2069}e·· é"),
    );
    try testing.expectEqualStrings("\u{2067}⟦ab⟧\u{2069}", try pseudoRtl(arena, "ab"));
}

test "installOwner and resolve: no leak on allocation failure" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(gpa: Allocator) !void {
            var resolver: OwnerTextResolver = .init(gpa);
            defer resolver.deinit();
            var failure: CatalogFailure = .{};
            const documents: []const CatalogDocument = &.{
                testDocument(
                    "ui",
                    "en-US",
                    &.{
                        .{ .key = "ui.b", .pattern = "B { $n }" },
                        .{ .key = "ui.a", .pattern = "A" },
                    },
                ),
                testDocument("ui", "fr", &.{.{ .key = "ui.a", .pattern = "Un" }}),
            };
            _ = try resolver.installOwner("ui", documents, &failure);
            _ = try resolver.installOwner("ui", documents, &failure);
            _ = try resolver.installOwner(
                "zz",
                &.{testDocument("zz", "en-US", &.{.{ .key = "zz.a", .pattern = "Z" }})},
                &failure,
            );
            var arena_state: std.heap.ArenaAllocator = .init(gpa);
            defer arena_state.deinit();
            const arena = arena_state.allocator();
            const context = try Context.init(arena, "fr", 1);
            _ = try resolver.resolve(
                arena,
                &context,
                .{ .message = .{ .key = "ui.b", .fallback = "F { $n }" } },
                null,
            );
            _ = try resolver.resolve(
                arena,
                &context,
                .{ .message = .{ .key = "ui.a", .fallback = "F" } },
                null,
            );
            const pseudo = try Context.init(arena, "en-XA", 1);
            _ = try resolver.resolve(
                arena,
                &pseudo,
                .{ .message = .{ .key = "ui.a", .fallback = "F" } },
                null,
            );
        }
    }.run, .{});
}
