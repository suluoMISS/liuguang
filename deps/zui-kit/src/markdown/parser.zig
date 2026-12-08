// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

const Allocator = std.mem.Allocator;
const max_depth: usize = 16;

pub const AlertKind = enum { note, tip, important, warning, caution };
pub const Align = enum { none, left, center, right };

pub const Inline = union(enum) {
    text: []const u8,
    strong: []const Inline,
    emphasis: []const Inline,
    strike: []const Inline,
    code: []const u8,
    link: struct { label: []const Inline, url: []const u8 },
    image: struct { alt: []const u8, url: []const u8 },
    soft_break,
    hard_break,
};

pub const ListItem = struct {
    checked: ?bool = null,
    blocks: []const Block,
};

pub const Block = union(enum) {
    heading: struct { level: u8, inlines: []const Inline },
    paragraph: []const Inline,
    code_block: struct { language: []const u8, code: []const u8, closed: bool },
    blockquote: struct { alert: ?AlertKind, blocks: []const Block },
    list: struct { ordered: bool, start: u32, items: []const ListItem },
    table: struct {
        alignments: []const Align,
        header: []const []const Inline,
        rows: []const []const []const Inline,
    },
    rule,
};

pub const Document = struct {
    blocks: []const Block = &.{},
};

const Line = struct {
    text: []const u8,
    start: usize,
    end: usize,
};

pub fn parse(arena: Allocator, input: []const u8) Allocator.Error!Document {
    return .{ .blocks = try parseBlocks(arena, input, 0) };
}

fn splitLines(arena: Allocator, input: []const u8) Allocator.Error![]const Line {
    var out: std.ArrayList(Line) = .empty;
    var i: usize = 0;
    while (i < input.len) {
        const start = i;
        while (i < input.len and input[i] != '\n') : (i += 1) {}
        const raw_end = i;
        const text_end = if (raw_end > start and input[raw_end - 1] == '\r')
            raw_end - 1
        else
            raw_end;
        try out.append(arena, .{ .text = input[start..text_end], .start = start, .end = text_end });
        if (i < input.len and input[i] == '\n') i += 1;
    }
    return out.toOwnedSlice(arena);
}

fn trimSpaces(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t");
}

fn leadingSpaces(s: []const u8) usize {
    var n: usize = 0;
    while (n < s.len and s[n] == ' ') : (n += 1) {}
    return n;
}

fn isBlank(s: []const u8) bool {
    return trimSpaces(s).len == 0;
}

const FenceInfo = struct { ch: u8, count: usize, lang: []const u8 };

fn parseFenceOpen(line: []const u8) ?FenceInfo {
    const indent = leadingSpaces(line);
    if (indent > 3 or indent >= line.len) return null;
    const ch = line[indent];
    if (ch != '`' and ch != '~') return null;
    var count: usize = 0;
    while (indent + count < line.len and line[indent + count] == ch) : (count += 1) {}
    if (count < 3) return null;
    const rest = trimSpaces(line[indent + count ..]);
    if (ch == '`' and std.mem.indexOfScalar(u8, rest, '`') != null) return null;
    var lang_end: usize = 0;
    while (lang_end < rest.len and rest[lang_end] != ' ' and rest[lang_end] != '\t') {
        lang_end += 1;
    }
    return .{ .ch = ch, .count = count, .lang = rest[0..lang_end] };
}

fn isFenceClose(line: []const u8, ch: u8, min_count: usize) bool {
    const indent = leadingSpaces(line);
    if (indent > 3 or indent >= line.len) return false;
    var count: usize = 0;
    while (indent + count < line.len and line[indent + count] == ch) : (count += 1) {}
    if (count < min_count) return false;
    return trimSpaces(line[indent + count ..]).len == 0;
}

const HeadingInfo = struct { level: u8, text: []const u8 };

fn parseHeading(line: []const u8) ?HeadingInfo {
    const indent = leadingSpaces(line);
    if (indent > 3 or indent >= line.len or line[indent] != '#') return null;
    var level: usize = 0;
    while (indent + level < line.len and line[indent + level] == '#' and level <= 6) {
        level += 1;
    }
    if (level == 0 or level > 6) return null;
    if (indent + level < line.len and
        line[indent + level] != ' ' and
        line[indent + level] != '\t')
    {
        return null;
    }
    var content = trimSpaces(line[indent + level ..]);
    var end = content.len;
    while (end > 0 and content[end - 1] == '#') : (end -= 1) {}
    if (end == 0 or (end < content.len and (content[end - 1] == ' ' or content[end - 1] == '\t'))) {
        content = trimSpaces(content[0..end]);
    }
    return .{ .level = @intCast(level), .text = content };
}

fn isRule(line: []const u8) bool {
    const indent = leadingSpaces(line);
    if (indent > 3 or indent >= line.len) return false;
    const ch = line[indent];
    if (ch != '-' and ch != '*' and ch != '_') return false;
    var count: usize = 0;
    for (line[indent..]) |c| {
        if (c == ch) {
            count += 1;
        } else if (c != ' ' and c != '\t') {
            return false;
        }
    }
    return count >= 3;
}

fn isQuoteLine(line: []const u8) bool {
    const indent = leadingSpaces(line);
    return indent <= 3 and indent < line.len and line[indent] == '>';
}

fn stripQuoteMarker(line: []const u8) []const u8 {
    const indent = leadingSpaces(line);
    if (indent > 3 or indent >= line.len or line[indent] != '>') return line;
    var pos = indent + 1;
    if (pos < line.len and line[pos] == ' ') pos += 1;
    return line[pos..];
}

fn parseAlertMarker(line: []const u8) ?AlertKind {
    const trimmed = trimSpaces(line);
    if (trimmed.len < 4 or !std.mem.startsWith(u8, trimmed, "[!") or
        trimmed[trimmed.len - 1] != ']')
    {
        return null;
    }
    const name = trimmed[2 .. trimmed.len - 1];
    if (std.ascii.eqlIgnoreCase(name, "note")) return .note;
    if (std.ascii.eqlIgnoreCase(name, "tip")) return .tip;
    if (std.ascii.eqlIgnoreCase(name, "important")) return .important;
    if (std.ascii.eqlIgnoreCase(name, "warning")) return .warning;
    if (std.ascii.eqlIgnoreCase(name, "caution")) return .caution;
    return null;
}

const ListMarker = struct {
    ordered: bool,
    start: u32,
    bullet: u8,
    content_col: usize,
    rest: []const u8,
};

fn parseListMarker(line: []const u8) ?ListMarker {
    const indent = leadingSpaces(line);
    if (indent > 3 or indent >= line.len) return null;
    const ch = line[indent];
    if (ch == '-' or ch == '*' or ch == '+') {
        if (indent + 1 == line.len) {
            return .{
                .ordered = false,
                .start = 1,
                .bullet = ch,
                .content_col = indent + 2,
                .rest = "",
            };
        }
        if (line[indent + 1] != ' ' and line[indent + 1] != '\t') return null;
        var pos = indent + 1;
        while (pos < line.len and (line[pos] == ' ' or line[pos] == '\t')) : (pos += 1) {}
        return .{
            .ordered = false,
            .start = 1,
            .bullet = ch,
            .content_col = pos,
            .rest = line[pos..],
        };
    }
    if (std.ascii.isDigit(ch)) {
        var digits: usize = 0;
        var value: u32 = 0;
        while (indent + digits < line.len and
            std.ascii.isDigit(line[indent + digits]) and
            digits < 9)
        {
            value = value * 10 + (line[indent + digits] - '0');
            digits += 1;
        }
        const after = indent + digits;
        if (after >= line.len) return null;
        const delim = line[after];
        if (delim != '.' and delim != ')') return null;
        if (after + 1 < line.len and line[after + 1] != ' ' and line[after + 1] != '\t') {
            return null;
        }
        var pos = after + 1;
        while (pos < line.len and (line[pos] == ' ' or line[pos] == '\t')) : (pos += 1) {}
        return .{
            .ordered = true,
            .start = value,
            .bullet = delim,
            .content_col = if (after + 1 < line.len) pos else after + 2,
            .rest = if (pos <= line.len) line[pos..] else "",
        };
    }
    return null;
}

fn splitTableCells(arena: Allocator, line: []const u8) Allocator.Error![]const []const u8 {
    var trimmed = trimSpaces(line);
    if (trimmed.len > 0 and trimmed[0] == '|') trimmed = trimmed[1..];
    if (trimmed.len > 0 and trimmed[trimmed.len - 1] == '|') {
        var backslashes: usize = 0;
        var k = trimmed.len - 1;
        while (k > 0 and trimmed[k - 1] == '\\') : (k -= 1) backslashes += 1;
        if (backslashes % 2 == 0) trimmed = trimmed[0 .. trimmed.len - 1];
    }
    var cells: std.ArrayList([]const u8) = .empty;
    var start: usize = 0;
    var i: usize = 0;
    while (i < trimmed.len) : (i += 1) {
        if (trimmed[i] == '\\' and i + 1 < trimmed.len) {
            i += 1;
            continue;
        }
        if (trimmed[i] == '|') {
            try cells.append(arena, trimSpaces(trimmed[start..i]));
            start = i + 1;
        }
    }
    try cells.append(arena, trimSpaces(trimmed[start..]));
    return cells.toOwnedSlice(arena);
}

fn parseTableDelimiter(arena: Allocator, line: []const u8) Allocator.Error!?[]const Align {
    const trimmed = trimSpaces(line);
    if (trimmed.len == 0 or std.mem.indexOfScalar(u8, trimmed, '-') == null) return null;
    if (std.mem.indexOfScalar(u8, trimmed, '|') == null) return null;
    const cells = try splitTableCells(arena, trimmed);
    if (cells.len == 0) return null;
    var aligns = try arena.alloc(Align, cells.len);
    for (cells, 0..) |cell, idx| {
        if (cell.len == 0) return null;
        var s = cell;
        const left_col = s[0] == ':';
        if (left_col) s = s[1..];
        const right_col = s.len > 0 and s[s.len - 1] == ':';
        if (right_col) s = s[0 .. s.len - 1];
        if (s.len == 0) return null;
        for (s) |c| if (c != '-') return null;
        aligns[idx] = if (left_col and right_col)
            .center
        else if (left_col)
            .left
        else if (right_col)
            .right
        else
            .none;
    }
    return aligns;
}

fn isTableStart(arena: Allocator, lines: []const Line, idx: usize) Allocator.Error!?[]const Align {
    if (idx + 1 >= lines.len) return null;
    if (std.mem.indexOfScalar(u8, lines[idx].text, '|') == null) return null;
    const aligns = try parseTableDelimiter(arena, lines[idx + 1].text) orelse return null;
    const header_cells = try splitTableCells(arena, lines[idx].text);
    if (header_cells.len != aligns.len) return null;
    return aligns;
}

fn startsOtherBlock(line: []const u8) bool {
    return parseFenceOpen(line) != null or
        parseHeading(line) != null or
        isRule(line) or
        isQuoteLine(line) or
        parseListMarker(line) != null;
}

fn joinLines(arena: Allocator, parts: []const []const u8) Allocator.Error![]const u8 {
    if (parts.len == 0) return "";
    if (parts.len == 1) return parts[0];
    var total: usize = parts.len - 1;
    for (parts) |p| total += p.len;
    const buf = try arena.alloc(u8, total);
    var pos: usize = 0;
    for (parts, 0..) |p, idx| {
        if (idx > 0) {
            buf[pos] = '\n';
            pos += 1;
        }
        @memcpy(buf[pos .. pos + p.len], p);
        pos += p.len;
    }
    return buf;
}

fn parseBlocks(arena: Allocator, input: []const u8, depth: usize) Allocator.Error![]const Block {
    const lines = try splitLines(arena, input);
    var blocks: std.ArrayList(Block) = .empty;
    var i: usize = 0;
    while (i < lines.len) {
        const line = lines[i].text;
        if (isBlank(line)) {
            i += 1;
            continue;
        }
        if (parseFenceOpen(line)) |fence| {
            i += 1;
            const content_start = if (i < lines.len) lines[i].start else input.len;
            var content_end = content_start;
            var closed = false;
            while (i < lines.len) : (i += 1) {
                if (isFenceClose(lines[i].text, fence.ch, fence.count)) {
                    closed = true;
                    i += 1;
                    break;
                }
                content_end = lines[i].end;
            }
            const code = if (content_end >= content_start)
                input[content_start..content_end]
            else
                "";
            try blocks.append(arena, .{ .code_block = .{
                .language = fence.lang,
                .code = code,
                .closed = closed,
            } });
            continue;
        }
        if (parseHeading(line)) |h| {
            try blocks.append(arena, .{ .heading = .{
                .level = h.level,
                .inlines = try parseInlines(arena, h.text, 0),
            } });
            i += 1;
            continue;
        }
        if (isRule(line)) {
            try blocks.append(arena, .rule);
            i += 1;
            continue;
        }
        if (isQuoteLine(line) and depth < max_depth) {
            var q_lines: std.ArrayList([]const u8) = .empty;
            while (i < lines.len and isQuoteLine(lines[i].text)) : (i += 1) {
                try q_lines.append(arena, stripQuoteMarker(lines[i].text));
            }
            var alert: ?AlertKind = null;
            var body_slice = q_lines.items;
            if (body_slice.len > 0) {
                if (parseAlertMarker(body_slice[0])) |kind| {
                    alert = kind;
                    body_slice = body_slice[1..];
                }
            }
            const inner_text = try joinLines(arena, body_slice);
            const inner_blocks = try parseBlocks(arena, inner_text, depth + 1);
            try blocks.append(arena, .{ .blockquote = .{
                .alert = alert,
                .blocks = inner_blocks,
            } });
            continue;
        }
        if (try isTableStart(arena, lines, i)) |aligns| {
            const raw_head = try splitTableCells(arena, lines[i].text);
            const header = try arena.alloc([]const Inline, aligns.len);
            for (0..aligns.len) |col| {
                const cell = if (col < raw_head.len) raw_head[col] else "";
                header[col] = try parseInlines(arena, cell, 0);
            }
            i += 2;
            var rows: std.ArrayList([]const []const Inline) = .empty;
            while (i < lines.len) : (i += 1) {
                const row_line = lines[i].text;
                if (isBlank(row_line) or startsOtherBlock(row_line)) break;
                if (std.mem.indexOfScalar(u8, row_line, '|') == null) break;
                const raw_row = try splitTableCells(arena, row_line);
                const cells = try arena.alloc([]const Inline, aligns.len);
                for (0..aligns.len) |col| {
                    const cell = if (col < raw_row.len) raw_row[col] else "";
                    cells[col] = try parseInlines(arena, cell, 0);
                }
                try rows.append(arena, cells);
            }
            try blocks.append(arena, .{ .table = .{
                .alignments = aligns,
                .header = header,
                .rows = try rows.toOwnedSlice(arena),
            } });
            continue;
        }
        if (parseListMarker(line)) |first_mark| {
            if (depth < max_depth) {
                var items: std.ArrayList(ListItem) = .empty;
                while (i < lines.len) {
                    const mark = parseListMarker(lines[i].text) orelse break;
                    if (mark.ordered != first_mark.ordered) break;
                    if (!mark.ordered and mark.bullet != first_mark.bullet) break;
                    if (isRule(lines[i].text)) break;
                    var item_lines: std.ArrayList([]const u8) = .empty;
                    var first_rest = mark.rest;
                    var checked: ?bool = null;
                    if (first_rest.len >= 3 and first_rest[0] == '[' and first_rest[2] == ']' and
                        (first_rest.len == 3 or first_rest[3] == ' ' or first_rest[3] == '\t'))
                    {
                        if (first_rest[1] == ' ') {
                            checked = false;
                            first_rest = if (first_rest.len > 3) first_rest[4..] else "";
                        } else if (first_rest[1] == 'x' or first_rest[1] == 'X') {
                            checked = true;
                            first_rest = if (first_rest.len > 3) first_rest[4..] else "";
                        }
                    }
                    try item_lines.append(arena, first_rest);
                    i += 1;
                    while (i < lines.len) {
                        const next_line = lines[i].text;
                        if (isBlank(next_line)) {
                            if (i + 1 < lines.len and
                                leadingSpaces(lines[i + 1].text) >= mark.content_col)
                            {
                                try item_lines.append(arena, "");
                                i += 1;
                                continue;
                            }
                            break;
                        }
                        const ind = leadingSpaces(next_line);
                        if (ind >= mark.content_col) {
                            try item_lines.append(arena, next_line[mark.content_col..]);
                            i += 1;
                            continue;
                        }
                        if (startsOtherBlock(next_line)) break;
                        try item_lines.append(arena, trimSpaces(next_line));
                        i += 1;
                    }
                    const item_src = try joinLines(arena, item_lines.items);
                    const item_blocks = try parseBlocks(arena, item_src, depth + 1);
                    try items.append(arena, .{ .checked = checked, .blocks = item_blocks });
                    if (i < lines.len and isBlank(lines[i].text)) {
                        var peek = i;
                        while (peek < lines.len and isBlank(lines[peek].text)) : (peek += 1) {}
                        if (peek < lines.len) {
                            if (parseListMarker(lines[peek].text)) |nm| {
                                if (nm.ordered == first_mark.ordered and
                                    (nm.ordered or nm.bullet == first_mark.bullet) and
                                    !isRule(lines[peek].text))
                                {
                                    i = peek;
                                    continue;
                                }
                            }
                        }
                        break;
                    }
                }
                try blocks.append(arena, .{ .list = .{
                    .ordered = first_mark.ordered,
                    .start = first_mark.start,
                    .items = try items.toOwnedSlice(arena),
                } });
                continue;
            }
        }
        var para_lines: std.ArrayList([]const u8) = .empty;
        try para_lines.append(arena, line);
        i += 1;
        while (i < lines.len) : (i += 1) {
            const next_line = lines[i].text;
            if (isBlank(next_line) or startsOtherBlock(next_line)) break;
            if (try isTableStart(arena, lines, i) != null) break;
            try para_lines.append(arena, next_line);
        }
        const para_src = try joinLines(arena, para_lines.items);
        try blocks.append(arena, .{ .paragraph = try parseInlines(arena, para_src, 0) });
    }
    return blocks.toOwnedSlice(arena);
}

fn pushText(arena: Allocator, out: *std.ArrayList(Inline), slice: []const u8) Allocator.Error!void {
    if (slice.len == 0) return;
    if (out.items.len > 0) {
        switch (out.items[out.items.len - 1]) {
            .text => |*prev| {
                const prev_end = @intFromPtr(prev.ptr) + prev.len;
                if (prev_end == @intFromPtr(slice.ptr)) {
                    prev.* = prev.ptr[0 .. prev.len + slice.len];
                    return;
                }
            },
            else => {},
        }
    }
    try out.append(arena, .{ .text = slice });
}

fn isEscapable(ch: u8) bool {
    return switch (ch) {
        '\\', '`', '*', '_', '{', '}', '[', ']', '(', ')', '#', '+', '-', '.', '!', '|',
        '~',
        => true,
        else => false,
    };
}

fn findClosingDelim(src: []const u8, start: usize, delim: []const u8) ?usize {
    var i = start;
    while (i + delim.len <= src.len) : (i += 1) {
        if (src[i] == '\\' and i + 1 < src.len) {
            i += 1;
            continue;
        }
        if (src[i] == '`') {
            var ticks: usize = 0;
            while (i + ticks < src.len and src[i + ticks] == '`') : (ticks += 1) {}
            if (findBacktickClose(src, i + ticks, ticks)) |end| {
                i = end + ticks - 1;
                continue;
            }
            i += ticks - 1;
            continue;
        }
        if (std.mem.eql(u8, src[i .. i + delim.len], delim)) {
            if (i > start and src[i - 1] != ' ' and src[i - 1] != '\t') {
                if (delim.len == 1 and i + 1 < src.len and src[i + 1] == delim[0]) {
                    i += 1;
                    continue;
                }
                return i;
            }
        }
    }
    return null;
}

fn findBacktickClose(src: []const u8, start: usize, count: usize) ?usize {
    var i = start;
    while (i < src.len) {
        if (src[i] == '`') {
            var run: usize = 0;
            while (i + run < src.len and src[i + run] == '`') : (run += 1) {}
            if (run == count) return i;
            i += run;
            continue;
        }
        i += 1;
    }
    return null;
}

fn findBracketEnd(src: []const u8, open: usize) ?usize {
    var depth: usize = 1;
    var i = open + 1;
    while (i < src.len) : (i += 1) {
        if (src[i] == '\\' and i + 1 < src.len) {
            i += 1;
            continue;
        }
        if (src[i] == '[') {
            depth += 1;
        } else if (src[i] == ']') {
            depth -= 1;
            if (depth == 0) return i;
        }
    }
    return null;
}

fn findUrlEnd(src: []const u8, open_paren: usize) ?usize {
    var depth: usize = 1;
    var i = open_paren + 1;
    while (i < src.len) : (i += 1) {
        if (src[i] == '\\' and i + 1 < src.len) {
            i += 1;
            continue;
        }
        if (src[i] == '\n') return null;
        if (src[i] == '(') {
            depth += 1;
        } else if (src[i] == ')') {
            depth -= 1;
            if (depth == 0) return i;
        }
    }
    return null;
}

fn isWordChar(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch);
}

fn parseInlines(arena: Allocator, src: []const u8, depth: usize) Allocator.Error![]const Inline {
    var out: std.ArrayList(Inline) = .empty;
    var i: usize = 0;
    while (i < src.len) {
        const ch = src[i];
        if (ch == '\\' and i + 1 < src.len) {
            if (src[i + 1] == '\n') {
                try out.append(arena, .hard_break);
                i += 2;
                continue;
            }
            if (isEscapable(src[i + 1])) {
                try pushText(arena, &out, src[i + 1 .. i + 2]);
                i += 2;
                continue;
            }
        }
        if (ch == '\n') {
            var hard = false;
            if (out.items.len > 0) switch (out.items[out.items.len - 1]) {
                .text => |*prev| {
                    var spaces: usize = 0;
                    while (spaces < prev.len and prev.*[prev.len - 1 - spaces] == ' ') {
                        spaces += 1;
                    }
                    if (spaces >= 2) {
                        prev.* = prev.*[0 .. prev.len - spaces];
                        hard = true;
                    }
                },
                else => {},
            };
            try out.append(arena, if (hard) .hard_break else .soft_break);
            i += 1;
            continue;
        }
        if (ch == '`') {
            var ticks: usize = 0;
            while (i + ticks < src.len and src[i + ticks] == '`') : (ticks += 1) {}
            if (findBacktickClose(src, i + ticks, ticks)) |close| {
                var code = src[i + ticks .. close];
                if (code.len >= 2 and code[0] == ' ' and code[code.len - 1] == ' ') {
                    const all_spaces = for (code) |b| {
                        if (b != ' ') break false;
                    } else true;
                    if (!all_spaces) code = code[1 .. code.len - 1];
                }
                try out.append(arena, .{ .code = code });
                i = close + ticks;
                continue;
            }
            try pushText(arena, &out, src[i .. i + ticks]);
            i += ticks;
            continue;
        }
        if (ch == '!' and i + 1 < src.len and src[i + 1] == '[') {
            if (findBracketEnd(src, i + 1)) |close_br| {
                if (close_br + 1 < src.len and src[close_br + 1] == '(') {
                    if (findUrlEnd(src, close_br + 1)) |close_p| {
                        const alt = src[i + 2 .. close_br];
                        const url = trimSpaces(src[close_br + 2 .. close_p]);
                        try out.append(arena, .{ .image = .{ .alt = alt, .url = url } });
                        i = close_p + 1;
                        continue;
                    }
                }
            }
        }
        if (ch == '[' and depth < max_depth) {
            if (findBracketEnd(src, i)) |close_br| {
                if (close_br + 1 < src.len and src[close_br + 1] == '(') {
                    if (findUrlEnd(src, close_br + 1)) |close_p| {
                        const label_src = src[i + 1 .. close_br];
                        const url = trimSpaces(src[close_br + 2 .. close_p]);
                        const label = try parseInlines(arena, label_src, depth + 1);
                        try out.append(arena, .{ .link = .{ .label = label, .url = url } });
                        i = close_p + 1;
                        continue;
                    }
                }
            }
        }
        if (ch == '~' and i + 1 < src.len and src[i + 1] == '~' and depth < max_depth) {
            if (i + 2 < src.len and src[i + 2] != ' ' and src[i + 2] != '\t') {
                if (findClosingDelim(src, i + 2, "~~")) |close| {
                    const inner = try parseInlines(arena, src[i + 2 .. close], depth + 1);
                    try out.append(arena, .{ .strike = inner });
                    i = close + 2;
                    continue;
                }
            }
        }
        if ((ch == '*' or ch == '_') and depth < max_depth) {
            const intra = ch == '_' and i > 0 and isWordChar(src[i - 1]);
            if (!intra) {
                const has3 = i + 2 < src.len and src[i + 1] == ch and src[i + 2] == ch;
                const has2 = i + 1 < src.len and src[i + 1] == ch;
                if (has3 and i + 3 < src.len and src[i + 3] != ' ' and src[i + 3] != '\t') {
                    const d3 = if (ch == '*') "***" else "___";
                    if (findClosingDelim(src, i + 3, d3)) |close| {
                        const inner = try parseInlines(arena, src[i + 3 .. close], depth + 1);
                        const em_slice = try arena.alloc(Inline, 1);
                        em_slice[0] = .{ .emphasis = inner };
                        try out.append(arena, .{ .strong = em_slice });
                        i = close + 3;
                        continue;
                    }
                }
                if (has2 and i + 2 < src.len and src[i + 2] != ' ' and src[i + 2] != '\t') {
                    const d2 = if (ch == '*') "**" else "__";
                    if (findClosingDelim(src, i + 2, d2)) |close| {
                        const inner = try parseInlines(arena, src[i + 2 .. close], depth + 1);
                        try out.append(arena, .{ .strong = inner });
                        i = close + 2;
                        continue;
                    }
                }
                if (!has2 and i + 1 < src.len and src[i + 1] != ' ' and src[i + 1] != '\t') {
                    const d1 = if (ch == '*') "*" else "_";
                    if (findClosingDelim(src, i + 1, d1)) |close| {
                        const ok_end = ch != '_' or close + 1 >= src.len or
                            !isWordChar(src[close + 1]);
                        if (ok_end) {
                            const inner = try parseInlines(arena, src[i + 1 .. close], depth + 1);
                            try out.append(arena, .{ .emphasis = inner });
                            i = close + 1;
                            continue;
                        }
                    }
                }
            }
        }
        try pushText(arena, &out, src[i .. i + 1]);
        i += 1;
    }
    return out.toOwnedSlice(arena);
}

test "streaming partial fence never panics and marks closed correctly" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const partial = "```zig\nconst x: u32 = 42;\n";
    const doc = try parse(a, partial);
    try std.testing.expectEqual(@as(usize, 1), doc.blocks.len);
    const cb = doc.blocks[0].code_block;
    try std.testing.expectEqualStrings("zig", cb.language);
    try std.testing.expectEqualStrings("const x: u32 = 42;", cb.code);
    try std.testing.expect(!cb.closed);

    const closed_doc = try parse(a, partial ++ "```\n");
    try std.testing.expectEqual(@as(usize, 1), closed_doc.blocks.len);
    try std.testing.expect(closed_doc.blocks[0].code_block.closed);
}

test "github alerts, pipe tables, task lists, and nested inline formatting" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\# Title
        \\
        \\> [!WARNING]
        \\> Watch out for **bold *italic* and `code`** with [docs](https://example.com) and ~~old~~.
        \\
        \\- [x] Done task
        \\- [ ] Open task
        \\
        \\| Name | Value | Notes |
        \\| :--- | :---: | ---: |
        \\| `a` | **1** | ok |
        \\
        \\---
        \\
    ;
    const doc = try parse(a, src);
    try std.testing.expectEqual(@as(usize, 5), doc.blocks.len);
    try std.testing.expectEqual(@as(u8, 1), doc.blocks[0].heading.level);

    const bq = doc.blocks[1].blockquote;
    try std.testing.expectEqual(@as(?AlertKind, .warning), bq.alert);
    try std.testing.expectEqual(@as(usize, 1), bq.blocks.len);
    const p_inlines = bq.blocks[0].paragraph;
    var saw_strong = false;
    var saw_link = false;
    var saw_strike = false;
    for (p_inlines) |inl| switch (inl) {
        .strong => |kids| {
            saw_strong = true;
            var saw_em = false;
            var saw_code = false;
            for (kids) |k| switch (k) {
                .emphasis => saw_em = true,
                .code => saw_code = true,
                else => {},
            };
            try std.testing.expect(saw_em and saw_code);
        },
        .link => |lk| {
            saw_link = true;
            try std.testing.expectEqualStrings("https://example.com", lk.url);
        },
        .strike => saw_strike = true,
        else => {},
    };
    try std.testing.expect(saw_strong and saw_link and saw_strike);

    const list = doc.blocks[2].list;
    try std.testing.expect(!list.ordered);
    try std.testing.expectEqual(@as(usize, 2), list.items.len);
    try std.testing.expectEqual(@as(?bool, true), list.items[0].checked);
    try std.testing.expectEqual(@as(?bool, false), list.items[1].checked);

    const tbl = doc.blocks[3].table;
    try std.testing.expectEqualSlices(Align, &.{ .left, .center, .right }, tbl.alignments);
    try std.testing.expectEqual(@as(usize, 3), tbl.header.len);
    try std.testing.expectEqual(@as(usize, 1), tbl.rows.len);
    try std.testing.expectEqualStrings("a", tbl.rows[0][0][0].code);

    try std.testing.expect(doc.blocks[4] == .rule);

    for (0..src.len) |prefix_len| {
        _ = try parse(a, src[0..prefix_len]);
    }
}
