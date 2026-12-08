// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Allocator = std.mem.Allocator;
const value_zig = @import("value.zig");
const names = @import("names.zig");
const encode = @import("encode.zig");
const Value = value_zig.Value;
const Failure = value_zig.Failure;
const Kind = encode.Kind;

pub const max_depth = 64;

pub const Malformed = error{
    Truncated,
    Boolean,
    NotUtf8,
    NotTerminated,
    ObjectPath,
    Signature,
    VariantSignature,
    TooDeep,
    ArrayTooLong,
    ArrayLength,
    Type,
    HeaderField,
    HeaderFieldType,
    Header,
    MissingHeaderField,
    BodySignature,
    BodyLength,
};

pub const Error = Malformed || Allocator.Error;

pub fn message(err: Malformed) []const u8 {
    return switch (err) {
        inline else => |e| comptime "Malformed D-Bus message: " ++ detail(e),
    };
}

pub fn detail(comptime err: Malformed) []const u8 {
    return switch (err) {
        error.Truncated => "truncated",
        error.Boolean => "boolean",
        error.NotUtf8 => "text is not UTF-8",
        error.NotTerminated => "text is not terminated",
        error.ObjectPath => "object path",
        error.Signature => "signature",
        error.VariantSignature => "variant signature",
        error.TooDeep => "nesting is too deep",
        error.ArrayTooLong => "array is too long",
        error.ArrayLength => "array length",
        error.Type => "type",
        error.HeaderField => "header field",
        error.HeaderFieldType => "header field type",
        error.Header => "header",
        error.MissingHeaderField => "missing header field",
        error.BodySignature => "body signature",
        error.BodyLength => "body length",
    };
}

pub fn failure(err: Malformed) Failure {
    return .failed(message(err));
}

const Decoder = struct {
    arena: Allocator,
    bytes: []const u8,
    pos: usize,

    fn skipTo(d: *Decoder, alignment: usize) Malformed!void {
        const next = std.mem.alignForward(usize, d.pos, alignment);
        if (next > d.bytes.len) return error.Truncated;
        d.pos = next;
    }

    fn take(d: *Decoder, len: usize) Malformed![]const u8 {
        if (len > d.bytes.len - d.pos) return error.Truncated;
        defer d.pos += len;
        return d.bytes[d.pos..][0..len];
    }

    fn int(d: *Decoder, comptime T: type) Malformed!T {
        try d.skipTo(@sizeOf(T));
        return std.mem.readInt(T, (try d.take(@sizeOf(T)))[0..@sizeOf(T)], .little);
    }

    fn text(d: *Decoder, len: usize) Malformed![]const u8 {
        const bytes = try d.take(len);
        if (!std.unicode.utf8ValidateSlice(bytes)) return error.NotUtf8;
        const end = try d.take(1);
        if (end[0] != 0 or std.mem.findScalar(u8, bytes, 0) != null) return error.NotTerminated;
        return bytes;
    }

    fn string(d: *Decoder) Malformed![]const u8 {
        return d.text(try d.int(u32));
    }

    fn signature(d: *Decoder) Malformed![]const u8 {
        const sig = try d.text((try d.take(1))[0]);
        if (!names.isSignature(sig)) return error.Signature;
        return sig;
    }

    fn arrayHead(d: *Decoder, element_alignment: usize) Malformed!usize {
        const len = try d.int(u32);
        if (len > encode.max_array) return error.ArrayTooLong;
        try d.skipTo(element_alignment);
        if (len > d.bytes.len - d.pos) return error.Truncated;
        return d.pos + len;
    }

    fn value(d: *Decoder, sig: []const u8, depth: usize) Error!Value {
        if (depth > max_depth) return error.TooDeep;
        return switch (sig[0]) {
            'y' => .{ .byte = (try d.take(1))[0] },
            'b' => switch (try d.int(u32)) {
                0 => .{ .boolean = false },
                1 => .{ .boolean = true },
                else => error.Boolean,
            },
            'n' => .{ .int32 = try d.int(i16) },
            'q' => .{ .uint32 = try d.int(u16) },
            'i' => .{ .int32 = try d.int(i32) },
            'u' => .{ .uint32 = try d.int(u32) },
            'x' => .{ .int64 = try d.int(i64) },
            't' => .{ .uint64 = try d.int(u64) },
            'd' => .{ .float64 = @bitCast(try d.int(u64)) },
            's' => .{ .string = try d.string() },
            'o' => blk: {
                const path = try d.string();
                if (!names.isObjectPath(path)) return error.ObjectPath;
                break :blk .{ .path = path };
            },
            'g' => .{ .signature = try d.signature() },
            'v' => blk: {
                const inner_sig = try d.signature();
                if (!names.isSingleType(inner_sig)) return error.VariantSignature;
                const inner = try d.arena.create(Value);
                inner.* = try d.value(inner_sig, depth + 1);
                break :blk .{ .variant = inner };
            },
            '(' => blk: {
                try d.skipTo(8);
                var fields: std.ArrayList(Value) = .empty;
                var pos: usize = 1;
                while (sig[pos] != ')') {
                    const len = names.completeTypeLen(sig[pos..]).?;
                    try fields.append(d.arena, try d.value(sig[pos..][0..len], depth + 1));
                    pos += len;
                }
                break :blk .{ .structure = try fields.toOwnedSlice(d.arena) };
            },
            'a' => try d.array(sig[1..], depth),
            else => error.Type,
        };
    }

    fn array(d: *Decoder, element: []const u8, depth: usize) Error!Value {
        if (std.mem.eql(u8, element, "y")) {
            const end = try d.arrayHead(1);
            return .{ .bytes = try d.take(end - d.pos) };
        }
        const end = try d.arrayHead(names.alignment(element[0]));
        if (std.mem.eql(u8, element, "{sv}")) {
            var entries: std.ArrayList(Value.Entry) = .empty;
            while (d.pos < end) {
                try d.skipTo(8);
                if (depth + 2 > max_depth) return error.TooDeep;
                const key = try d.string();
                const v = try d.value("v", depth + 2);
                try entries.append(d.arena, .{ .key = key, .value = v.variant.* });
            }
            if (d.pos != end) return error.ArrayLength;
            return .{ .dict = try entries.toOwnedSlice(d.arena) };
        }
        var items: std.ArrayList(Value) = .empty;
        while (d.pos < end) {
            if (element[0] == '{') {
                try d.skipTo(8);
                const key_sig = element[1..2];
                const value_sig = element[2 .. element.len - 1];
                const pair = try d.arena.alloc(Value, 2);
                pair[0] = try d.value(key_sig, depth + 2);
                pair[1] = try d.value(value_sig, depth + 2);
                try items.append(d.arena, .{ .structure = pair });
            } else {
                try items.append(d.arena, try d.value(element, depth + 1));
            }
        }
        if (d.pos != end) return error.ArrayLength;
        return .{ .array = .{ .element = element, .items = try items.toOwnedSlice(d.arena) } };
    }
};

pub fn frameLength(fixed: *const [16]u8) ?usize {
    if (fixed[0] != 'l' or fixed[3] != 1) return null;
    const body_len = std.mem.readInt(u32, fixed[4..8], .little);
    const fields_len = std.mem.readInt(u32, fixed[12..16], .little);
    if (fields_len > encode.max_array) return null;
    const len = std.mem.alignForward(u64, 16 + @as(u64, fields_len), 8) + body_len;
    if (len > encode.max_frame) return null;
    return @intCast(len);
}

pub const Header = struct {
    kind: Kind,
    flags: u8,
    serial: u32,
    path: ?[]const u8 = null,
    interface: ?[]const u8 = null,
    member: ?[]const u8 = null,
    error_name: ?[]const u8 = null,
    reply_serial: ?u32 = null,
    destination: ?[]const u8 = null,
    sender: ?[]const u8 = null,
    signature: ?[]const u8 = null,
    body_start: usize,

    pub fn silent(head: Header) bool {
        return head.flags & encode.no_reply_expected != 0;
    }
};

fn headerText(v: Value) Malformed![]const u8 {
    return switch (v) {
        .string, .path, .signature => |t| t,
        else => error.HeaderFieldType,
    };
}

fn present(text: ?[]const u8) bool {
    return if (text) |t| t.len > 0 else false;
}

pub fn header(arena: Allocator, frame: []const u8) Error!Header {
    const end = 16 + @as(usize, std.mem.readInt(u32, frame[12..16], .little));
    var result: Header = .{
        .kind = @fromBackingInt(@intCast(frame[1])),
        .flags = frame[2],
        .serial = std.mem.readInt(u32, frame[8..12], .little),
        .body_start = std.mem.alignForward(usize, end, 8),
    };
    var d: Decoder = .{ .arena = arena, .bytes = frame, .pos = 16 };
    while (d.pos < end) {
        try d.skipTo(8);
        const code = (try d.take(1))[0];
        const sig = try d.signature();
        if (!names.isSingleType(sig)) return error.HeaderField;
        const v = try d.value(sig, 1);
        switch (code) {
            1 => result.path = try headerText(v),
            2 => result.interface = try headerText(v),
            3 => result.member = try headerText(v),
            4 => result.error_name = try headerText(v),
            5 => result.reply_serial = switch (value_zig.plain(v)) {
                .uint32 => |n| n,
                else => return error.HeaderFieldType,
            },
            6 => result.destination = try headerText(v),
            7 => result.sender = try headerText(v),
            8 => result.signature = try headerText(v),
            else => {},
        }
    }
    if (d.pos != end or result.serial == 0) return error.Header;
    const path = present(result.path);
    const member = present(result.member);
    const reply = (result.reply_serial orelse 0) != 0;
    const complete = switch (result.kind) {
        .call => path and member,
        .@"return" => reply,
        .@"error" => present(result.error_name) and reply,
        .signal => path and present(result.interface) and member,
        _ => false,
    };
    if (!complete) return error.MissingHeaderField;
    return result;
}

pub fn body(arena: Allocator, frame: []const u8, head: Header) Error![]const Value {
    const sig = head.signature orelse "";
    var d: Decoder = .{ .arena = arena, .bytes = frame, .pos = head.body_start };
    var values: std.ArrayList(Value) = .empty;
    var pos: usize = 0;
    while (pos < sig.len) {
        const len = names.completeTypeLen(sig[pos..]) orelse return error.BodySignature;
        try values.append(arena, try d.value(sig[pos..][0..len], 0));
        pos += len;
    }
    if (d.pos != frame.len) return error.BodyLength;
    return values.toOwnedSlice(arena);
}

const testing = std.testing;

fn testFrame(gpa: Allocator, sig: []const u8, body_bytes: []const u8) ![]u8 {
    const out = try encode.frame(
        gpa,
        .{ .kind = .signal, .serial = 1, .path = "/", .interface = "a.b", .member = "c" },
        &.{},
    );
    defer gpa.free(out);
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(gpa);
    try list.appendSlice(gpa, out[0 .. 16 + std.mem.readInt(u32, out[12..16], .little)]);
    try list.appendNTimes(gpa, 0, std.mem.alignForward(usize, list.items.len, 8) - list.items.len);
    try list.appendSlice(gpa, &.{ 8, 1, 'g', 0, @intCast(sig.len) });
    try list.appendSlice(gpa, sig);
    try list.append(gpa, 0);
    std.mem.writeInt(u32, list.items[12..16], @intCast(list.items.len - 16), .little);
    try list.appendNTimes(gpa, 0, std.mem.alignForward(usize, list.items.len, 8) - list.items.len);
    std.mem.writeInt(u32, list.items[4..8], @intCast(body_bytes.len), .little);
    try list.appendSlice(gpa, body_bytes);
    return list.toOwnedSlice(gpa);
}

fn decodeBody(arena: Allocator, sig: []const u8, body_bytes: []const u8) ![]const Value {
    const frame = try testFrame(arena, sig, body_bytes);
    try testing.expectEqual(frame.len, frameLength(frame[0..16]).?);
    return body(arena, frame, try header(arena, frame));
}

test "decode numbers, 16-bit values and a{su}" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const values = try decodeBody(arena, "nqa{su}", &.{
        0xff, 0xff, 0x02, 0x00, 0x0c, 0, 0, 0,
        1,    0,    0,    0,    'k',  0, 0, 0,
        5,    0,    0,    0,
    });
    try testing.expectEqual(-1, values[0].int32);
    try testing.expectEqual(2, values[1].uint32);
    const pairs = values[2].array;
    try testing.expectEqualStrings("{su}", pairs.element);
    try testing.expectEqualStrings("k", pairs.items[0].structure[0].string);
    try testing.expectEqual(5, pairs.items[0].structure[1].uint32);
}

test "decode failures give the detail word" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectError(error.Boolean, decodeBody(arena, "b", &.{ 2, 0, 0, 0 }));
    try testing.expectError(error.Truncated, decodeBody(arena, "u", &.{ 2, 0 }));
    try testing.expectError(error.BodyLength, decodeBody(arena, "y", &.{ 2, 0 }));
    try testing.expectError(error.NotTerminated, decodeBody(arena, "s", &.{ 1, 0, 0, 0, 'a', 1 }));
    try testing.expectError(error.NotUtf8, decodeBody(arena, "s", &.{ 1, 0, 0, 0, 0xff, 0 }));
    try testing.expectError(error.NotUtf8, decodeBody(arena, "s", &.{ 1, 0, 0, 0, 0xff }));
    try testing.expectError(error.ObjectPath, decodeBody(arena, "o", &.{ 1, 0, 0, 0, 'a', 0 }));
    try testing.expectError(error.VariantSignature, decodeBody(arena, "v", &.{ 2, 'i', 'i', 0 }));
    try testing.expectError(error.ArrayTooLong, decodeBody(arena, "ai", &.{ 1, 0, 0, 5 }));
    try testing.expectError(
        error.ArrayLength,
        decodeBody(arena, "ai", &.{ 2, 0, 0, 0, 1, 0, 0, 0 }),
    );
    try testing.expectEqualStrings(
        "Malformed D-Bus message: array length",
        message(error.ArrayLength),
    );
}

test "body decode reads one complete type at a time" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const head: Header = .{
        .kind = .@"return",
        .flags = 0,
        .serial = 9,
        .reply_serial = 1,
        .signature = "i(",
        .body_start = 0,
    };
    try testing.expectError(error.Truncated, body(arena, &.{}, head));
    try testing.expectError(error.BodySignature, body(arena, &.{ 1, 0, 0, 0 }, head));
    const bytes: [300]u8 = @splat(7);
    var long = head;
    const sig: [300]u8 = @splat('y');
    long.signature = &sig;
    const values = try body(arena, &bytes, long);
    try testing.expectEqual(300, values.len);
    try testing.expectEqual(7, values[299].byte);
}

test "nesting is too deep" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var bytes: std.ArrayList(u8) = .empty;
    for (0..64) |_| try bytes.appendSlice(arena, &.{ 1, 'v', 0 });
    try bytes.appendSlice(arena, &.{ 1, 'y', 0, 7 });
    try testing.expectError(error.TooDeep, decodeBody(arena, "v", bytes.items));
    const ok = try decodeBody(arena, "v", bytes.items[3..]);
    try testing.expectEqual(7, value_zig.plain(ok[0]).byte);
}

test "fixed header checks" {
    var fixed: [16]u8 = @splat(0);
    fixed[0] = 'B';
    fixed[3] = 1;
    try testing.expectEqual(null, frameLength(&fixed));
    fixed[0] = 'l';
    std.mem.writeInt(u32, fixed[12..16], encode.max_array + 1, .little);
    try testing.expectEqual(null, frameLength(&fixed));
    std.mem.writeInt(u32, fixed[12..16], 0, .little);
    std.mem.writeInt(u32, fixed[4..8], encode.max_frame, .little);
    try testing.expectEqual(null, frameLength(&fixed));
}

test "empty text fields and reply serial 0 are missing" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const reply_zero = [_]u8{
        'l',
        2,
        0,
        1,
        0,
        0,
        0,
        0,
        9,
        0,
        0,
        0,
        8,
        0,
        0,
        0,
        5,
        1,
        'u',
        0,
        0,
        0,
        0,
        0,
    };
    try testing.expectError(error.MissingHeaderField, header(arena, &reply_zero));
    const empty_member = [_]u8{
        'l', 1, 0,   1, 0, 0, 0, 0, 9,   0,   0, 0, 0x19, 0, 0, 0,
        1,   1, 'o', 0, 2, 0, 0, 0, '/', 'a', 0, 0, 0,    0, 0, 0,
        3,   1, 's', 0, 0, 0, 0, 0, 0,   0,   0, 0, 0,    0, 0, 0,
    };
    try testing.expectEqual(empty_member.len, frameLength(empty_member[0..16]).?);
    try testing.expectError(error.MissingHeaderField, header(arena, &empty_member));
}
