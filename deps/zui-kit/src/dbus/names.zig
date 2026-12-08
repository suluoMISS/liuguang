// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const value_zig = @import("value.zig");
const Value = value_zig.Value;
const signatureInto = value_zig.signatureInto;

pub const max_name = 255;
pub const max_signature = 255;
pub const max_send_depth = 30;

fn element(part: []const u8, digit_first: bool, dash: bool) bool {
    if (part.len == 0) return false;
    for (part, 0..) |c, i| {
        const ok = std.ascii.isAlphabetic(c) or c == '_' or
            (dash and c == '-') or
            (std.ascii.isDigit(c) and (digit_first or i > 0));
        if (!ok) return false;
    }
    return true;
}

fn dotted(name: []const u8, digit_first: bool, dash: bool) bool {
    if (std.mem.findScalar(u8, name, '.') == null) return false;
    var parts = std.mem.splitScalar(u8, name, '.');
    while (parts.next()) |part| if (!element(part, digit_first, dash)) return false;
    return true;
}

pub fn isObjectPath(path: []const u8) bool {
    if (path.len == 0 or path[0] != '/') return false;
    if (path.len == 1) return true;
    var parts = std.mem.splitScalar(u8, path[1..], '/');
    while (parts.next()) |part| if (!element(part, true, false)) return false;
    return true;
}

pub fn isBusName(name: []const u8) bool {
    if (name.len > max_name) return false;
    const unique = name.len > 0 and name[0] == ':';
    return dotted(if (unique) name[1..] else name, unique, true);
}

pub fn isInterface(name: []const u8) bool {
    return name.len <= max_name and dotted(name, false, false);
}

pub fn isMember(name: []const u8) bool {
    return name.len <= max_name and element(name, false, false);
}

fn isBasic(c: u8) bool {
    return std.mem.findScalar(u8, "ybnqiuxtdsog", c) != null;
}

pub fn completeTypeLen(signature: []const u8) ?usize {
    if (signature.len == 0) return null;
    switch (signature[0]) {
        'y', 'b', 'n', 'q', 'i', 'u', 'x', 't', 'd', 's', 'o', 'g', 'v' => return 1,
        'a' => {
            const rest = signature[1..];
            if (rest.len > 0 and rest[0] == '{') {
                if (rest.len < 2 or !isBasic(rest[1])) return null;
                const value_len = completeTypeLen(rest[2..]) orelse return null;
                const close = 2 + value_len;
                if (close >= rest.len or rest[close] != '}') return null;
                return 3 + 1 + value_len;
            }
            return 1 + (completeTypeLen(rest) orelse return null);
        },
        '(' => {
            var pos: usize = 1;
            while (pos < signature.len and signature[pos] != ')') {
                pos += completeTypeLen(signature[pos..]) orelse return null;
            }
            if (pos >= signature.len or pos == 1) return null;
            return pos + 1;
        },
        else => return null,
    }
}

pub fn isSingleType(signature: []const u8) bool {
    return completeTypeLen(signature) == signature.len;
}

pub fn isSignature(signature: []const u8) bool {
    if (signature.len > max_signature) return false;
    var pos: usize = 0;
    while (pos < signature.len) pos += completeTypeLen(signature[pos..]) orelse return false;
    return true;
}

pub fn alignment(type_byte: u8) u4 {
    return switch (type_byte) {
        'n', 'q' => 2,
        'b', 'i', 'u', 's', 'o', 'a' => 4,
        'x', 't', 'd', '(', '{' => 8,
        else => 1,
    };
}

fn isText(bytes: []const u8) bool {
    return std.mem.findScalar(u8, bytes, 0) == null and std.unicode.utf8ValidateSlice(bytes);
}

pub fn isValidValue(value: Value, depth: usize) bool {
    if (depth >= max_send_depth) return false;
    var sig_buffer: [max_signature]u8 = undefined;
    return switch (value) {
        .boolean, .byte, .int32, .uint32, .int64, .uint64, .float64, .bytes => true,
        .string => |s| isText(s),
        .path => |p| isObjectPath(p),
        .signature => |g| isSignature(g),
        .array => |array| {
            const e = array.element;
            if (e.len >= max_signature) return false;
            var full: [max_signature]u8 = undefined;
            full[0] = 'a';
            @memcpy(full[1..][0..e.len], e);
            if (!isSingleType(full[0 .. e.len + 1])) return false;
            for (array.items) |item| {
                if (!itemMatches(item, e, &sig_buffer)) return false;
                if (!isValidValue(item, depth + 1)) return false;
            }
            return true;
        },
        .dict => |entries| for (entries) |e| {
            if (!isText(e.key)) break false;
            if (signatureInto(&sig_buffer, e.value) == null) break false;
            if (!isValidValue(e.value, depth + 1)) break false;
        } else true,
        .structure => |fields| fields.len > 0 and for (fields) |field| {
            if (!isValidValue(field, depth + 1)) break false;
        } else true,
        .variant => |inner| signatureInto(&sig_buffer, inner.*) != null and
            isValidValue(inner.*, depth + 1),
    };
}

fn itemMatches(item: Value, element_sig: []const u8, buffer: *[max_signature]u8) bool {
    const sig = signatureInto(buffer, item) orelse return false;
    if (std.mem.eql(u8, sig, element_sig)) return true;
    if (element_sig[0] != '{' or item != .structure or item.structure.len != 2) return false;
    return sig.len == element_sig.len and
        std.mem.eql(u8, sig[1 .. sig.len - 1], element_sig[1 .. element_sig.len - 1]);
}

const testing = std.testing;

test "object paths" {
    for ([_][]const u8{ "/", "/a", "/a/b_c/9" }) |p| try testing.expect(isObjectPath(p));
    for ([_][]const u8{
        "",
        "a",
        "//",
        "/a/",
        "/a-b",
        "/a//b",
    }) |p| try testing.expect(!isObjectPath(p));
}

test "bus, interface and member names" {
    try testing.expect(isBusName("org.freedesktop.DBus"));
    try testing.expect(isBusName(":1.42"));
    try testing.expect(isBusName("a-b.c"));
    try testing.expect(!isBusName("org"));
    try testing.expect(!isBusName("1a.b"));
    try testing.expect(!isBusName("a..b"));
    try testing.expect(!isBusName(":"));
    try testing.expect(isInterface("org.a_b"));
    try testing.expect(!isInterface("org.a-b"));
    try testing.expect(!isInterface(":1.2"));
    try testing.expect(isMember("Hello2"));
    try testing.expect(!isMember("2Hello"));
    try testing.expect(!isMember("a.b"));
    try testing.expect(!isMember(""));
    const long = "a." ++ @as([254]u8, @splat('b'));
    try testing.expect(!isBusName(long));
    try testing.expect(isBusName(long[0..255]));
}

test "complete types and signature lists" {
    try testing.expectEqual(5, completeTypeLen("a{sv}i"));
    try testing.expectEqual(4, completeTypeLen("(ii)"));
    try testing.expectEqual(3, completeTypeLen("aas"));
    try testing.expectEqual(null, completeTypeLen("()"));
    try testing.expectEqual(null, completeTypeLen("a{vs}"));
    try testing.expectEqual(null, completeTypeLen("a{(i)s}"));
    try testing.expectEqual(null, completeTypeLen("{sv}"));
    try testing.expectEqual(null, completeTypeLen("h"));
    try testing.expectEqual(null, completeTypeLen("a"));
    try testing.expectEqual(null, completeTypeLen("(i"));
    try testing.expectEqual(null, completeTypeLen("a{s"));
    try testing.expect(isSignature(""));
    try testing.expect(isSignature("sa{sv}(ii)"));
    try testing.expect(!isSignature("s)"));
    try testing.expect(!isSignature(&@as([256]u8, @splat('y'))));
}

test "send validity" {
    try testing.expect(!isValidValue(.{ .string = "a\x00" }, 0));
    try testing.expect(!isValidValue(.{ .structure = &.{} }, 0));
    try testing.expect(!isValidValue(.{ .path = "x" }, 0));
    const pair = [_]Value{ .{ .string = "k" }, .{ .uint32 = 1 } };
    const entries = [_]Value{.{ .structure = &pair }};
    try testing.expect(isValidValue(.{ .array = .{ .element = "{su}", .items = &entries } }, 0));
    try testing.expect(!isValidValue(.{ .array = .{ .element = "{si}", .items = &entries } }, 0));
    try testing.expect(!isValidValue(.{ .array = .{ .element = "{", .items = &.{} } }, 0));
    const strs = [_]Value{ .{ .string = "a" }, .{ .uint32 = 2 } };
    try testing.expect(!isValidValue(.{ .array = .{ .element = "s", .items = &strs } }, 0));
    try testing.expect(isValidValue(.{ .array = .{ .element = "s", .items = strs[0..1] } }, 0));
    try testing.expect(!isValidValue(.{ .uint32 = 1 }, 30));
    try testing.expect(isValidValue(.{ .uint32 = 1 }, 29));
}
