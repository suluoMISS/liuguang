// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const units = @import("../units.zig");

const Allocator = std.mem.Allocator;
const Color = units.Color;

pub const Language = enum(u8) {
    plain,
    zig,
    go,
    rust,
    json,
    yaml,
    typescript,
    python,
    shell,
    markdown,
    diff,
};

pub const TokenKind = enum(u8) {
    plain,
    keyword,
    type_name,
    string,
    number,
    comment,
    operator,
    punctuation,
    function,
    property,
    added,
    removed,
    heading,
};

pub const Token = struct {
    start: u32,
    end: u32,
    kind: TokenKind,
};

pub const Palette = struct {
    plain: Color,
    keyword: Color,
    type_name: Color,
    string: Color,
    number: Color,
    comment: Color,
    operator: Color,
    punctuation: Color,
    function: Color,
    property: Color,
    added: Color,
    removed: Color,
    heading: Color,

    pub const dark: Palette = .{
        .plain = .{ 0.88, 0.90, 0.94, 1 },
        .keyword = .{ 0.78, 0.56, 0.96, 1 },
        .type_name = .{ 0.92, 0.76, 0.45, 1 },
        .string = .{ 0.58, 0.84, 0.54, 1 },
        .number = .{ 0.94, 0.65, 0.42, 1 },
        .comment = .{ 0.50, 0.54, 0.60, 1 },
        .operator = .{ 0.48, 0.80, 0.88, 1 },
        .punctuation = .{ 0.68, 0.72, 0.78, 1 },
        .function = .{ 0.44, 0.72, 0.98, 1 },
        .property = .{ 0.88, 0.52, 0.56, 1 },
        .added = .{ 0.42, 0.84, 0.56, 1 },
        .removed = .{ 0.94, 0.44, 0.48, 1 },
        .heading = .{ 0.46, 0.76, 0.98, 1 },
    };

    pub const light: Palette = .{
        .plain = .{ 0.14, 0.16, 0.20, 1 },
        .keyword = .{ 0.55, 0.20, 0.74, 1 },
        .type_name = .{ 0.68, 0.42, 0.08, 1 },
        .string = .{ 0.18, 0.52, 0.24, 1 },
        .number = .{ 0.72, 0.34, 0.08, 1 },
        .comment = .{ 0.46, 0.50, 0.56, 1 },
        .operator = .{ 0.08, 0.48, 0.58, 1 },
        .punctuation = .{ 0.36, 0.40, 0.46, 1 },
        .function = .{ 0.12, 0.42, 0.80, 1 },
        .property = .{ 0.72, 0.18, 0.24, 1 },
        .added = .{ 0.12, 0.56, 0.28, 1 },
        .removed = .{ 0.78, 0.16, 0.22, 1 },
        .heading = .{ 0.12, 0.40, 0.78, 1 },
    };

    pub fn color(p: Palette, kind: TokenKind) Color {
        return switch (kind) {
            .plain => p.plain,
            .keyword => p.keyword,
            .type_name => p.type_name,
            .string => p.string,
            .number => p.number,
            .comment => p.comment,
            .operator => p.operator,
            .punctuation => p.punctuation,
            .function => p.function,
            .property => p.property,
            .added => p.added,
            .removed => p.removed,
            .heading => p.heading,
        };
    }
};

pub fn languageFromName(name: []const u8) Language {
    const trimmed = std.mem.trim(u8, name, " \t\r\n");
    if (trimmed.len == 0) return .plain;
    const direct = matchLangTag(trimmed);
    if (direct != .plain) return direct;
    if (std.mem.lastIndexOfScalar(u8, trimmed, '.')) |dot| {
        if (dot + 1 < trimmed.len) return matchLangTag(trimmed[dot + 1 ..]);
    }
    return .plain;
}

fn matchLangTag(raw: []const u8) Language {
    const tag = if (raw.len > 0 and raw[0] == '.') raw[1..] else raw;
    if (eqlCI(tag, "zig")) return .zig;
    if (eqlCI(tag, "go") or eqlCI(tag, "golang")) return .go;
    if (eqlCI(tag, "rs") or eqlCI(tag, "rust")) return .rust;
    if (eqlCI(tag, "json") or eqlCI(tag, "jsonc")) return .json;
    if (eqlCI(tag, "yaml") or eqlCI(tag, "yml")) return .yaml;
    if (eqlCI(tag, "ts") or eqlCI(tag, "tsx") or eqlCI(tag, "typescript") or
        eqlCI(tag, "js") or eqlCI(tag, "jsx") or eqlCI(tag, "javascript") or
        eqlCI(tag, "mjs") or eqlCI(tag, "cjs")) return .typescript;
    if (eqlCI(tag, "py") or eqlCI(tag, "python") or eqlCI(tag, "pyi")) return .python;
    if (eqlCI(tag, "sh") or eqlCI(tag, "bash") or eqlCI(tag, "zsh") or
        eqlCI(tag, "shell") or eqlCI(tag, "fish")) return .shell;
    if (eqlCI(tag, "md") or eqlCI(tag, "markdown") or eqlCI(tag, "mdx")) return .markdown;
    if (eqlCI(tag, "diff") or eqlCI(tag, "patch")) return .diff;
    return .plain;
}

fn eqlCI(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

pub fn tokenize(
    arena: Allocator,
    lang: Language,
    source: []const u8,
) Allocator.Error![]const Token {
    if (source.len == 0) return &.{};
    var out: std.ArrayList(Token) = .empty;
    switch (lang) {
        .plain => try emit(&out, arena, 0, source.len, .plain),
        .diff => try lexDiff(&out, arena, source),
        .markdown => try lexMarkdown(&out, arena, source),
        .json => try lexJson(&out, arena, source),
        .yaml => try lexYaml(&out, arena, source),
        .zig, .go, .rust, .typescript, .python, .shell => {
            try lexCode(&out, arena, lang, source);
        },
    }
    return out.items;
}

fn emit(
    out: *std.ArrayList(Token),
    arena: Allocator,
    start: usize,
    end: usize,
    kind: TokenKind,
) Allocator.Error!void {
    if (end <= start) return;
    const s: u32 = @intCast(start);
    const e: u32 = @intCast(end);
    if (out.items.len > 0) {
        const last = &out.items[out.items.len - 1];
        if (last.kind == kind and last.end == s) {
            last.end = e;
            return;
        }
    }
    try out.append(arena, .{ .start = s, .end = e, .kind = kind });
}

fn lineEnd(src: []const u8, from: usize) usize {
    var i = from;
    while (i < src.len and src[i] != '\n') : (i += 1) {}
    return i;
}

fn lexDiff(out: *std.ArrayList(Token), arena: Allocator, src: []const u8) Allocator.Error!void {
    var i: usize = 0;
    while (i < src.len) {
        const end = lineEnd(src, i);
        const line = src[i..end];
        const kind: TokenKind = if (std.mem.startsWith(u8, line, "+++") or
            std.mem.startsWith(u8, line, "---") or
            std.mem.startsWith(u8, line, "diff ") or
            std.mem.startsWith(u8, line, "index "))
            .heading
        else if (std.mem.startsWith(u8, line, "@@"))
            .keyword
        else if (line.len > 0 and line[0] == '+')
            .added
        else if (line.len > 0 and line[0] == '-')
            .removed
        else
            .plain;
        try emit(out, arena, i, end, kind);
        if (end < src.len) {
            try emit(out, arena, end, end + 1, .plain);
            i = end + 1;
        } else {
            i = end;
        }
    }
}

fn lexMarkdown(
    out: *std.ArrayList(Token),
    arena: Allocator,
    src: []const u8,
) Allocator.Error!void {
    var i: usize = 0;
    var in_fence = false;
    while (i < src.len) {
        const end = lineEnd(src, i);
        const line = src[i..end];
        const trim = std.mem.trimStart(u8, line, " \t");
        if (std.mem.startsWith(u8, trim, "```") or std.mem.startsWith(u8, trim, "~~~")) {
            in_fence = !in_fence;
            try emit(out, arena, i, end, .comment);
        } else if (in_fence) {
            try emit(out, arena, i, end, .string);
        } else if (trim.len > 0 and trim[0] == '#') {
            try emit(out, arena, i, end, .heading);
        } else if (trim.len > 0 and trim[0] == '>') {
            try emit(out, arena, i, end, .comment);
        } else {
            try lexMarkdownInline(out, arena, src, i, end);
        }
        if (end < src.len) {
            try emit(out, arena, end, end + 1, .plain);
            i = end + 1;
        } else {
            i = end;
        }
    }
}

fn lexMarkdownInline(
    out: *std.ArrayList(Token),
    arena: Allocator,
    src: []const u8,
    from: usize,
    end: usize,
) Allocator.Error!void {
    var i = from;
    while (i < end and (src[i] == ' ' or src[i] == '\t')) : (i += 1) {}
    if (i > from) try emit(out, arena, from, i, .plain);
    if (i + 1 < end and (src[i] == '-' or src[i] == '*' or src[i] == '+') and src[i + 1] == ' ') {
        try emit(out, arena, i, i + 1, .punctuation);
        i += 1;
    }
    var plain_start = i;
    while (i < end) {
        if (src[i] == '`') {
            try emit(out, arena, plain_start, i, .plain);
            const start = i;
            i += 1;
            while (i < end and src[i] != '`') : (i += 1) {}
            if (i < end) i += 1;
            try emit(out, arena, start, i, .string);
            plain_start = i;
        } else if (i + 1 < end and src[i] == '*' and src[i + 1] == '*') {
            try emit(out, arena, plain_start, i, .plain);
            const start = i;
            i += 2;
            while (i + 1 < end and !(src[i] == '*' and src[i + 1] == '*')) : (i += 1) {}
            if (i + 1 < end) i += 2 else i = end;
            try emit(out, arena, start, i, .keyword);
            plain_start = i;
        } else if (src[i] == '[') {
            const close = std.mem.indexOfScalarPos(u8, src[0..end], i + 1, ']');
            if (close) |c| {
                try emit(out, arena, plain_start, i, .plain);
                try emit(out, arena, i, c + 1, .function);
                i = c + 1;
                if (i < end and src[i] == '(') {
                    const paren = std.mem.indexOfScalarPos(u8, src[0..end], i + 1, ')');
                    if (paren) |p_end| {
                        try emit(out, arena, i, p_end + 1, .string);
                        i = p_end + 1;
                    }
                }
                plain_start = i;
                continue;
            }
            i += 1;
        } else {
            i += 1;
        }
    }
    try emit(out, arena, plain_start, end, .plain);
}

fn lexJson(out: *std.ArrayList(Token), arena: Allocator, src: []const u8) Allocator.Error!void {
    var i: usize = 0;
    while (i < src.len) {
        const ch = src[i];
        if (std.ascii.isWhitespace(ch)) {
            const start = i;
            while (i < src.len and std.ascii.isWhitespace(src[i])) : (i += 1) {}
            try emit(out, arena, start, i, .plain);
        } else if (ch == '"') {
            const start = i;
            i = scanQuoted(src, i, '"');
            var look = i;
            while (look < src.len and (src[look] == ' ' or src[look] == '\t')) : (look += 1) {}
            const kind: TokenKind = if (look < src.len and src[look] == ':')
                .property
            else
                .string;
            try emit(out, arena, start, i, kind);
        } else if (ch == '-' or std.ascii.isDigit(ch)) {
            const start = i;
            if (ch == '-') i += 1;
            i = scanNumber(src, i);
            try emit(out, arena, start, i, .number);
        } else if (std.ascii.isAlphabetic(ch)) {
            const start = i;
            while (i < src.len and std.ascii.isAlphabetic(src[i])) : (i += 1) {}
            const word = src[start..i];
            const is_kw = std.mem.eql(u8, word, "true") or
                std.mem.eql(u8, word, "false") or
                std.mem.eql(u8, word, "null");
            try emit(out, arena, start, i, if (is_kw) .keyword else .plain);
        } else if (ch == '{' or ch == '}' or ch == '[' or ch == ']' or ch == ':' or ch == ',') {
            try emit(out, arena, i, i + 1, .punctuation);
            i += 1;
        } else {
            try emit(out, arena, i, i + 1, .plain);
            i += 1;
        }
    }
}

fn lexYaml(out: *std.ArrayList(Token), arena: Allocator, src: []const u8) Allocator.Error!void {
    var i: usize = 0;
    while (i < src.len) {
        const end = lineEnd(src, i);
        var pos = i;
        while (pos < end and (src[pos] == ' ' or src[pos] == '\t')) : (pos += 1) {}
        if (pos > i) try emit(out, arena, i, pos, .plain);
        if (pos < end and src[pos] == '#') {
            try emit(out, arena, pos, end, .comment);
        } else if (pos + 2 < end and
            (std.mem.eql(u8, src[pos .. pos + 3], "---") or
            std.mem.eql(u8, src[pos .. pos + 3], "...")))
        {
            try emit(out, arena, pos, end, .heading);
        } else {
            if (pos + 1 <= end and src[pos] == '-' and
                (pos + 1 == end or src[pos + 1] == ' '))
            {
                try emit(out, arena, pos, pos + 1, .punctuation);
                pos += 1;
                while (pos < end and src[pos] == ' ') : (pos += 1) {}
            }
            if (findYamlColon(src, pos, end)) |colon| {
                try emit(out, arena, pos, colon, .property);
                try emit(out, arena, colon, colon + 1, .punctuation);
                pos = colon + 1;
            }
            try lexYamlValue(out, arena, src, pos, end);
        }
        if (end < src.len) {
            try emit(out, arena, end, end + 1, .plain);
            i = end + 1;
        } else {
            i = end;
        }
    }
}

fn findYamlColon(src: []const u8, from: usize, end: usize) ?usize {
    var i = from;
    if (i >= end or src[i] == '"' or src[i] == '\'' or src[i] == '#') return null;
    while (i < end) : (i += 1) {
        if (src[i] == '#') return null;
        if (src[i] == ':' and (i + 1 == end or src[i + 1] == ' ' or src[i + 1] == '\t')) {
            return if (i > from) i else null;
        }
    }
    return null;
}

fn lexYamlValue(
    out: *std.ArrayList(Token),
    arena: Allocator,
    src: []const u8,
    from: usize,
    end: usize,
) Allocator.Error!void {
    var i = from;
    while (i < end) {
        const ch = src[i];
        if (ch == ' ' or ch == '\t') {
            const start = i;
            while (i < end and (src[i] == ' ' or src[i] == '\t')) : (i += 1) {}
            try emit(out, arena, start, i, .plain);
        } else if (ch == '#') {
            try emit(out, arena, i, end, .comment);
            return;
        } else if (ch == '"' or ch == '\'') {
            const start = i;
            i = @min(end, scanQuoted(src[0..end], i, ch));
            try emit(out, arena, start, i, .string);
        } else if (ch == '[' or ch == ']' or ch == '{' or ch == '}' or ch == ',') {
            try emit(out, arena, i, i + 1, .punctuation);
            i += 1;
        } else {
            const start = i;
            while (i < end and src[i] != '#' and src[i] != ',' and
                src[i] != '[' and src[i] != ']' and src[i] != '{' and src[i] != '}') : (i += 1)
            {}
            const raw = std.mem.trimEnd(u8, src[start..i], " \t");
            const val_end = start + raw.len;
            const kind: TokenKind = if (isYamlBoolOrNull(raw))
                .keyword
            else if (isYamlNumber(raw))
                .number
            else
                .string;
            try emit(out, arena, start, val_end, kind);
            if (val_end < i) try emit(out, arena, val_end, i, .plain);
        }
    }
}

fn isYamlBoolOrNull(w: []const u8) bool {
    return eqlCI(w, "true") or eqlCI(w, "false") or eqlCI(w, "null") or
        eqlCI(w, "yes") or eqlCI(w, "no") or std.mem.eql(u8, w, "~");
}

fn isYamlNumber(w: []const u8) bool {
    if (w.len == 0) return false;
    var i: usize = if (w[0] == '-' or w[0] == '+') 1 else 0;
    if (i >= w.len or !std.ascii.isDigit(w[i])) return false;
    var dots: u8 = 0;
    while (i < w.len) : (i += 1) {
        if (w[i] == '.') {
            dots += 1;
            if (dots > 1) return false;
        } else if (!std.ascii.isDigit(w[i]) and w[i] != '_') {
            return false;
        }
    }
    return true;
}

fn lexCode(
    out: *std.ArrayList(Token),
    arena: Allocator,
    lang: Language,
    src: []const u8,
) Allocator.Error!void {
    const c_slash = lang == .zig or lang == .go or lang == .rust or lang == .typescript;
    const c_block = lang == .go or lang == .rust or lang == .typescript;
    const hash_comment = lang == .python or lang == .shell;
    const backtick = lang == .go or lang == .typescript or lang == .shell;
    var i: usize = 0;
    var prev_dot = false;
    while (i < src.len) {
        const ch = src[i];
        if (std.ascii.isWhitespace(ch)) {
            const start = i;
            while (i < src.len and std.ascii.isWhitespace(src[i])) : (i += 1) {}
            try emit(out, arena, start, i, .plain);
            continue;
        }
        if (c_slash and ch == '/' and i + 1 < src.len and src[i + 1] == '/') {
            const end = lineEnd(src, i);
            try emit(out, arena, i, end, .comment);
            i = end;
            prev_dot = false;
            continue;
        }
        if (c_block and ch == '/' and i + 1 < src.len and src[i + 1] == '*') {
            const start = i;
            i = scanBlockComment(src, i, lang == .rust);
            try emit(out, arena, start, i, .comment);
            prev_dot = false;
            continue;
        }
        if (hash_comment and ch == '#') {
            const end = lineEnd(src, i);
            try emit(out, arena, i, end, .comment);
            i = end;
            prev_dot = false;
            continue;
        }
        if (lang == .zig and ch == '\\' and i + 1 < src.len and src[i + 1] == '\\') {
            const end = lineEnd(src, i);
            try emit(out, arena, i, end, .string);
            i = end;
            prev_dot = false;
            continue;
        }
        if (lang == .python and (ch == '"' or ch == '\'') and i + 2 < src.len and
            src[i + 1] == ch and src[i + 2] == ch)
        {
            const start = i;
            i = scanTripleQuote(src, i, ch);
            try emit(out, arena, start, i, .string);
            prev_dot = false;
            continue;
        }
        if (ch == '"' or (backtick and ch == '`')) {
            const start = i;
            i = if (ch == '`') scanBacktick(src, i) else scanQuoted(src, i, '"');
            try emit(out, arena, start, i, .string);
            prev_dot = false;
            continue;
        }
        if (ch == '\'') {
            const start = i;
            if (lang == .rust and isRustLifetime(src, i)) {
                i += 1;
                while (i < src.len and isIdentCont(src[i])) : (i += 1) {}
                try emit(out, arena, start, i, .type_name);
            } else {
                i = scanQuoted(src, i, '\'');
                try emit(out, arena, start, i, .string);
            }
            prev_dot = false;
            continue;
        }
        if (lang == .zig and ch == '@' and i + 1 < src.len and isIdentStart(src[i + 1])) {
            const start = i;
            i += 1;
            while (i < src.len and isIdentCont(src[i])) : (i += 1) {}
            try emit(out, arena, start, i, .function);
            prev_dot = false;
            continue;
        }
        if (lang == .shell and ch == '$') {
            const start = i;
            i = scanShellVar(src, i);
            try emit(out, arena, start, i, .property);
            prev_dot = false;
            continue;
        }
        if (std.ascii.isDigit(ch)) {
            const start = i;
            i = scanNumber(src, i);
            try emit(out, arena, start, i, .number);
            prev_dot = false;
            continue;
        }
        if (isIdentStart(ch)) {
            const start = i;
            while (i < src.len and isIdentCont(src[i])) : (i += 1) {}
            const word = src[start..i];
            const kind = classifyIdent(lang, word, src, i, prev_dot);
            try emit(out, arena, start, i, kind);
            prev_dot = false;
            continue;
        }
        if (isPunct(ch)) {
            try emit(out, arena, i, i + 1, .punctuation);
            prev_dot = ch == '.';
            i += 1;
            continue;
        }
        if (isOp(ch)) {
            const start = i;
            while (i < src.len and isOp(src[i])) : (i += 1) {}
            try emit(out, arena, start, i, .operator);
            prev_dot = false;
            continue;
        }
        try emit(out, arena, i, i + 1, .plain);
        prev_dot = false;
        i += 1;
    }
}

fn scanQuoted(src: []const u8, from: usize, quote: u8) usize {
    var i = from + 1;
    while (i < src.len) : (i += 1) {
        if (src[i] == '\\' and i + 1 < src.len) {
            i += 1;
            continue;
        }
        if (src[i] == quote) return i + 1;
        if (src[i] == '\n') return i;
    }
    return src.len;
}

fn scanBacktick(src: []const u8, from: usize) usize {
    var i = from + 1;
    while (i < src.len) : (i += 1) {
        if (src[i] == '\\' and i + 1 < src.len) {
            i += 1;
            continue;
        }
        if (src[i] == '`') return i + 1;
    }
    return src.len;
}

fn scanTripleQuote(src: []const u8, from: usize, q: u8) usize {
    var i = from + 3;
    while (i + 2 < src.len) : (i += 1) {
        if (src[i] == '\\' and i + 1 < src.len) {
            i += 1;
            continue;
        }
        if (src[i] == q and src[i + 1] == q and src[i + 2] == q) return i + 3;
    }
    return src.len;
}

fn scanBlockComment(src: []const u8, from: usize, nested: bool) usize {
    var i = from + 2;
    var depth: usize = 1;
    while (i + 1 < src.len) : (i += 1) {
        if (nested and src[i] == '/' and src[i + 1] == '*') {
            depth += 1;
            i += 1;
        } else if (src[i] == '*' and src[i + 1] == '/') {
            depth -= 1;
            i += 2;
            if (depth == 0) return i;
            i -= 1;
        }
    }
    return src.len;
}

fn isRustLifetime(src: []const u8, from: usize) bool {
    if (from + 1 >= src.len or !isIdentStart(src[from + 1])) return false;
    var i = from + 2;
    while (i < src.len and isIdentCont(src[i])) : (i += 1) {}
    return i >= src.len or src[i] != '\'';
}

fn scanShellVar(src: []const u8, from: usize) usize {
    var i = from + 1;
    if (i >= src.len) return i;
    if (src[i] == '{') {
        i += 1;
        while (i < src.len and src[i] != '}' and src[i] != '\n') : (i += 1) {}
        if (i < src.len and src[i] == '}') i += 1;
        return i;
    }
    while (i < src.len and isIdentCont(src[i])) : (i += 1) {}
    return i;
}

fn scanNumber(src: []const u8, from: usize) usize {
    var i = from;
    if (i + 1 < src.len and src[i] == '0' and
        (src[i + 1] == 'x' or src[i + 1] == 'X' or
        src[i + 1] == 'b' or src[i + 1] == 'B' or
        src[i + 1] == 'o' or src[i + 1] == 'O'))
    {
        i += 2;
        while (i < src.len and (std.ascii.isHex(src[i]) or src[i] == '_')) : (i += 1) {}
        return i;
    }
    while (i < src.len and (std.ascii.isDigit(src[i]) or src[i] == '_')) : (i += 1) {}
    if (i + 1 < src.len and src[i] == '.' and std.ascii.isDigit(src[i + 1])) {
        i += 1;
        while (i < src.len and (std.ascii.isDigit(src[i]) or src[i] == '_')) : (i += 1) {}
    }
    if (i < src.len and (src[i] == 'e' or src[i] == 'E')) {
        i += 1;
        if (i < src.len and (src[i] == '+' or src[i] == '-')) i += 1;
        while (i < src.len and (std.ascii.isDigit(src[i]) or src[i] == '_')) : (i += 1) {}
    }
    return i;
}

fn isIdentStart(ch: u8) bool {
    return std.ascii.isAlphabetic(ch) or ch == '_';
}

fn isIdentCont(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '_';
}

fn isPunct(ch: u8) bool {
    return switch (ch) {
        '(', ')', '[', ']', '{', '}', ',', ';', '.' => true,
        else => false,
    };
}

fn isOp(ch: u8) bool {
    return switch (ch) {
        '+', '-', '*', '/', '%', '=', '!', '<', '>', '&', '|', '^', '~', '?', ':' => true,
        else => false,
    };
}

fn classifyIdent(
    lang: Language,
    word: []const u8,
    src: []const u8,
    after: usize,
    prev_dot: bool,
) TokenKind {
    if (isKeyword(lang, word)) return .keyword;
    if (isTypeName(lang, word)) return .type_name;
    var look = after;
    while (look < src.len and (src[look] == ' ' or src[look] == '\t')) : (look += 1) {}
    if (look < src.len and src[look] == '(') return .function;
    if (prev_dot) return .property;
    if (word.len > 1 and std.ascii.isUpper(word[0]) and hasLower(word)) return .type_name;
    return .plain;
}

fn hasLower(w: []const u8) bool {
    for (w) |c| if (std.ascii.isLower(c)) return true;
    return false;
}

fn inList(word: []const u8, list: []const []const u8) bool {
    for (list) |item| if (std.mem.eql(u8, word, item)) return true;
    return false;
}

fn isKeyword(lang: Language, w: []const u8) bool {
    return switch (lang) {
        .zig => inList(w, &zig_kw),
        .go => inList(w, &go_kw),
        .rust => inList(w, &rust_kw),
        .typescript => inList(w, &ts_kw),
        .python => inList(w, &py_kw),
        .shell => inList(w, &sh_kw),
        else => false,
    };
}

fn isTypeName(lang: Language, w: []const u8) bool {
    return switch (lang) {
        .zig => isZigIntType(w) or inList(w, &zig_types),
        .go => inList(w, &go_types),
        .rust => inList(w, &rust_types),
        .typescript => inList(w, &ts_types),
        .python => inList(w, &py_types),
        else => false,
    };
}

fn isZigIntType(w: []const u8) bool {
    if (w.len < 2 or (w[0] != 'u' and w[0] != 'i')) return false;
    for (w[1..]) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

const zig_kw = [_][]const u8{
    "addrspace", "align", "allowzero", "and", "anyframe", "anytype", "asm", "async",
    "await", "bitpack", "break", "callconv", "catch", "comptime", "const", "continue",
    "defer", "else", "enum", "errdefer", "error", "export", "extern", "false", "fn",
    "for", "if", "inline", "linksection", "noalias", "noinline", "nosuspend", "null",
    "opaque", "or", "orelse", "packed", "pub", "resume", "return", "struct", "suspend",
    "switch", "test", "threadlocal", "true", "try", "undefined", "union", "unreachable",
    "var", "volatile", "while",
};

const zig_types = [_][]const u8{
    "bool", "void", "noreturn", "type", "anyerror", "anyopaque", "usize", "isize",
    "f16", "f32", "f64", "f80", "f128", "c_int", "c_uint", "c_long", "c_ulong",
    "c_char", "comptime_int", "comptime_float",
};

const go_kw = [_][]const u8{
    "break", "case", "chan", "const", "continue", "default", "defer", "else",
    "fallthrough", "false", "for", "func", "go", "goto", "if", "import", "interface",
    "map", "nil", "package", "range", "return", "select", "struct", "switch", "true",
    "type", "var",
};

const go_types = [_][]const u8{
    "any", "bool", "byte", "comparable", "complex64", "complex128", "error",
    "float32", "float64", "int", "int8", "int16", "int32", "int64", "rune",
    "string", "uint", "uint8", "uint16", "uint32", "uint64", "uintptr",
};

const rust_kw = [_][]const u8{
    "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else",
    "enum", "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop",
    "match", "mod", "move", "mut", "pub", "ref", "return", "self", "Self", "static",
    "struct", "super", "trait", "true", "type", "unsafe", "use", "where", "while",
};

const rust_types = [_][]const u8{
    "bool", "char", "f32", "f64", "i8", "i16", "i32", "i64", "i128", "isize",
    "str", "u8", "u16", "u32", "u64", "u128", "usize", "Option", "Result", "String",
    "Vec", "Box",
};

const ts_kw = [_][]const u8{
    "abstract", "as", "async", "await", "break", "case", "catch", "class", "const",
    "continue", "debugger", "declare", "default", "delete", "do", "else", "enum",
    "export", "extends", "false", "finally", "for", "from", "function", "get", "if",
    "implements", "import", "in", "instanceof", "interface", "is", "keyof", "let",
    "namespace", "new", "null", "of", "override", "private", "protected", "public",
    "readonly", "return", "satisfies", "set", "static", "super", "switch", "this",
    "throw", "true", "try", "type", "typeof", "undefined", "var", "void", "while",
    "with", "yield",
};

const ts_types = [_][]const u8{
    "any", "bigint", "boolean", "never", "number", "object", "string", "symbol",
    "unknown", "Array", "Map", "Promise", "Record", "Set",
};

const py_kw = [_][]const u8{
    "and", "as", "assert", "async", "await", "break", "class", "continue", "def",
    "del", "elif", "else", "except", "False", "finally", "for", "from", "global",
    "if", "import", "in", "is", "lambda", "None", "nonlocal", "not", "or", "pass",
    "raise", "return", "True", "try", "while", "with", "yield",
};

const py_types = [_][]const u8{
    "bool", "bytes", "dict", "float", "int", "list", "object", "set", "str", "tuple",
};

const sh_kw = [_][]const u8{
    "case", "do", "done", "elif", "else", "esac", "export", "fi", "for", "function",
    "if", "in", "local", "readonly", "return", "select", "then", "until", "while",
};

test "languageFromName resolves names, aliases, and file extensions" {
    try std.testing.expectEqual(Language.zig, languageFromName("zig"));
    try std.testing.expectEqual(Language.zig, languageFromName("src/main.zig"));
    try std.testing.expectEqual(Language.go, languageFromName("GOLANG"));
    try std.testing.expectEqual(Language.rust, languageFromName("lib.rs"));
    try std.testing.expectEqual(Language.json, languageFromName("package.json"));
    try std.testing.expectEqual(Language.yaml, languageFromName("config.yml"));
    try std.testing.expectEqual(Language.typescript, languageFromName("app.tsx"));
    try std.testing.expectEqual(Language.python, languageFromName("script.py"));
    try std.testing.expectEqual(Language.shell, languageFromName("build.sh"));
    try std.testing.expectEqual(Language.markdown, languageFromName("README.md"));
    try std.testing.expectEqual(Language.diff, languageFromName("fix.patch"));
    try std.testing.expectEqual(Language.plain, languageFromName("notes.txt"));
}

test "tokenize lexes zig, json, diff, markdown, yaml, python, rust, and shell" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const zig_src = "pub fn add(x: u32) u32 { return x + 1; } " ++ "/" ++ "/ note";
    const zig_toks = try tokenize(a, .zig, zig_src);
    try std.testing.expect(zig_toks.len > 8);
    try std.testing.expectEqual(TokenKind.keyword, zig_toks[0].kind);
    try std.testing.expectEqual(TokenKind.comment, zig_toks[zig_toks.len - 1].kind);

    const json_src = "{\"key\": 42, \"ok\": true}";
    const json_toks = try tokenize(a, .json, json_src);
    var saw_prop = false;
    var saw_num = false;
    var saw_kw = false;
    for (json_toks) |tok| {
        if (tok.kind == .property) saw_prop = true;
        if (tok.kind == .number) saw_num = true;
        if (tok.kind == .keyword) saw_kw = true;
    }
    try std.testing.expect(saw_prop and saw_num and saw_kw);

    const diff_src = "--- a.zig\n+++ b.zig\n@@ -1 +1 @@\n-old\n+new";
    const diff_toks = try tokenize(a, .diff, diff_src);
    var saw_add = false;
    var saw_rem = false;
    var saw_head = false;
    for (diff_toks) |tok| {
        if (tok.kind == .added) saw_add = true;
        if (tok.kind == .removed) saw_rem = true;
        if (tok.kind == .heading) saw_head = true;
    }
    try std.testing.expect(saw_add and saw_rem and saw_head);

    const md_src = "# Title\nUse `code` and **bold**";
    const md_toks = try tokenize(a, .markdown, md_src);
    try std.testing.expectEqual(TokenKind.heading, md_toks[0].kind);

    const yaml_src = "name: app\nenabled: true\ncount: 7 # comment";
    const yaml_toks = try tokenize(a, .yaml, yaml_src);
    try std.testing.expectEqual(TokenKind.property, yaml_toks[0].kind);

    const py_toks = try tokenize(a, .python, "def hi(): return 'ok' # c");
    try std.testing.expectEqual(TokenKind.keyword, py_toks[0].kind);

    const rs_toks = try tokenize(a, .rust, "fn f<'a>(x: &'a str) -> usize { 0 }");
    try std.testing.expectEqual(TokenKind.keyword, rs_toks[0].kind);

    const sh_toks = try tokenize(a, .shell, "if [ -n \"$HOME\" ]; then echo hi; fi");
    try std.testing.expectEqual(TokenKind.keyword, sh_toks[0].kind);

    try std.testing.expect(Palette.dark.color(.keyword)[3] == 1);
    try std.testing.expect(Palette.light.color(.string)[3] == 1);
}
