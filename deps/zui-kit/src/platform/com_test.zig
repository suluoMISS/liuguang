// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const com = @import("com");

pub const GUID = extern struct { Data1: u32, Data2: u16, Data3: u16, Data4: [8]u8 };

const Unknown = extern struct { lpVtbl: *const Vtbl, refs: u32 };

const Vtbl = extern struct {
    QueryInterface: ?*const fn (*Unknown, *const GUID, *?*anyopaque) callconv(.c) i32,
    Release: ?*const fn (*Unknown) callconv(.c) u32,
};

const vtbl: Vtbl = .{ .QueryInterface = &queryInterface, .Release = &releaseRef };
const known_iid = com.guid("0439fc60-ca44-4994-8dee-3a9af7b732ec");
const other_iid = com.guid("00000000-0000-0000-c000-000000000046");

fn queryInterface(self: *Unknown, iid: *const GUID, out: *?*anyopaque) callconv(.c) i32 {
    const known = std.mem.eql(u8, std.mem.asBytes(iid), std.mem.asBytes(&known_iid));
    out.* = if (known) self else null;
    return if (known) 0 else -1;
}

fn releaseRef(self: *Unknown) callconv(.c) u32 {
    self.refs -= 1;
    return self.refs;
}

test "guid reads the text form in COM byte order" {
    try std.testing.expectEqual(0x0439fc60, known_iid.Data1);
    try std.testing.expectEqual(0xca44, known_iid.Data2);
    try std.testing.expectEqual(0x4994, known_iid.Data3);
    const tail = [8]u8{ 0x8d, 0xee, 0x3a, 0x9a, 0xf7, 0xb7, 0x32, 0xec };
    try std.testing.expectEqualSlices(u8, &tail, &known_iid.Data4);
    try std.testing.expectEqual(0xc0, other_iid.Data4[0]);
    try std.testing.expectEqual(0x46, other_iid.Data4[7]);
}

test "query and release call the vtable" {
    var object: Unknown = .{ .lpVtbl = &vtbl, .refs = 2 };
    try std.testing.expectEqual(&object, com.query(Unknown, &object, &known_iid).?);
    try std.testing.expect(com.query(Unknown, &object, &other_iid) == null);
    try std.testing.expect(com.ok(@as(i32, 0)) and !com.ok(@as(i32, -1)));
    com.release(&object);
    com.release(@as(?*Unknown, &object));
    com.release(@as(?*Unknown, null));
    try std.testing.expectEqual(0, object.refs);
}

const Callback = extern struct { lpVtbl: *const CallbackVtbl };

const CallbackVtbl = extern struct {
    QueryInterface: ?*const fn (*Callback, *const GUID, *?*anyopaque) callconv(.winapi) i32,
    AddRef: ?*const fn (*Callback) callconv(.winapi) u32,
    Release: ?*const fn (*Callback) callconv(.winapi) u32,
    Invoke: ?*const fn (*Callback, i32) callconv(.winapi) i32,
};

const third_iid = com.guid("99fa3ff4-1742-42a6-902e-087d41f965ec");
const refused: i32 = @bitCast(@as(u32, 0x80004002));
var heard: i32 = 0;

fn hear(_: *anyopaque, value: i32) callconv(.winapi) i32 {
    heard = value;
    return 7;
}

const handler = com.Handler(Callback, "0439fc60-ca44-4994-8dee-3a9af7b732ec", hear);

test "a handler answers its own and the unknown interface, holds one reference and invokes" {
    const object = &handler.object;
    try std.testing.expectEqual(object, com.query(Callback, object, &known_iid).?);
    try std.testing.expectEqual(object, com.query(Callback, object, &other_iid).?);
    var out: ?*anyopaque = object;
    try std.testing.expectEqual(refused, com.call(object, "QueryInterface", .{ &third_iid, &out }));
    try std.testing.expect(out == null);
    try std.testing.expectEqual(1, com.call(object, "AddRef", .{}));
    try std.testing.expectEqual(1, com.call(object, "Release", .{}));
    try std.testing.expectEqual(7, com.call(object, "Invoke", .{@as(i32, 5)}));
    try std.testing.expectEqual(5, heard);
}
