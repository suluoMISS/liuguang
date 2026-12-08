// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
pub const c = @import("win");

pub fn guid(comptime text: []const u8) c.GUID {
    const hex = std.fmt.parseInt;
    const tail = hex(u64, text[19..23] ++ text[24..36], 16) catch unreachable;
    return .{
        .Data1 = hex(u32, text[0..8], 16) catch unreachable,
        .Data2 = hex(u16, text[9..13], 16) catch unreachable,
        .Data3 = hex(u16, text[14..18], 16) catch unreachable,
        .Data4 = @bitCast(std.mem.nativeToBig(u64, tail)),
    };
}

fn Slot(comptime V: type, comptime name: []const u8) type {
    if (@hasField(V, name)) return @FieldType(V, name);
    return Slot(@FieldType(V, "Base"), name);
}

fn slot(vt: anytype, comptime name: []const u8) Slot(@TypeOf(vt), name) {
    if (@hasField(@TypeOf(vt), name)) return @field(vt, name);
    return slot(vt.Base, name);
}

fn Method(comptime V: type, comptime name: []const u8) type {
    return @typeInfo(@typeInfo(Slot(V, name)).optional.child).pointer.child;
}

fn arg(comptime P: type, a: anytype) P {
    const A = @TypeOf(a);
    if (A == P) return a;
    return switch (@typeInfo(P)) {
        .pointer, .optional => if (@typeInfo(A) == .pointer or @typeInfo(A) == .optional)
            @ptrCast(@alignCast(@constCast(a)))
        else
            a,
        .@"struct", .@"union" => @as(*const P, @ptrCast(&a)).*,
        .int => @intCast(a),
        else => a,
    };
}

pub inline fn call(
    obj: anytype,
    comptime name: []const u8,
    args: anytype,
) @typeInfo(Method(@TypeOf(obj.lpVtbl.*), name)).@"fn".return_type.? {
    const F = Method(@TypeOf(obj.lpVtbl.*), name);
    var tuple: std.meta.ArgsTuple(F) = undefined;
    tuple[0] = @ptrCast(obj);
    inline for (0..args.len) |i| tuple[i + 1] = arg(@TypeOf(tuple[i + 1]), args[i]);
    return @call(.auto, slot(obj.lpVtbl.*, name).?, tuple);
}

pub fn release(object: anytype) void {
    if (@typeInfo(@TypeOf(object)) == .optional) {
        if (object) |o| _ = call(o, "Release", .{});
    } else _ = call(object, "Release", .{});
}

pub fn ok(result: anytype) bool {
    return result >= 0;
}

pub fn query(comptime T: type, object: anytype, iid: *const c.GUID) ?*T {
    var out: ?*anyopaque = null;
    if (!ok(call(object, "QueryInterface", .{ iid, &out }))) return null;
    return @ptrCast(@alignCast(out));
}

const unknown_iid = guid("00000000-0000-0000-c000-000000000046");
const no_interface: i32 = @bitCast(@as(u32, 0x80004002));

pub fn Handler(comptime Interface: type, comptime iid: []const u8, comptime invoke: anytype) type {
    return struct {
        const Table = @typeInfo(@FieldType(Interface, "lpVtbl")).pointer.child;
        const own_iid = guid(iid);
        const table: Table = .{
            .QueryInterface = @ptrCast(&answer),
            .AddRef = @ptrCast(&hold),
            .Release = @ptrCast(&hold),
            .Invoke = @ptrCast(&invoke),
        };
        pub var object: Interface = .{ .lpVtbl = &table };

        fn answer(
            self: *anyopaque,
            wanted: *const [16]u8,
            out: *?*anyopaque,
        ) callconv(.winapi) i32 {
            const known = std.mem.eql(u8, wanted, std.mem.asBytes(&unknown_iid)) or
                std.mem.eql(u8, wanted, std.mem.asBytes(&own_iid));
            out.* = if (known) self else null;
            return if (known) 0 else no_interface;
        }

        fn hold(_: *anyopaque) callconv(.winapi) u32 {
            return 1;
        }
    };
}
