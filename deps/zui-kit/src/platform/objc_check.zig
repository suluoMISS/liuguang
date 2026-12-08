// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const objc = @import("objc");
const testing = std.testing;

const Id = objc.Id;

extern "c" fn _Block_copy(literal: Id) Id;
extern "c" fn _Block_release(literal: Id) void;
extern "c" fn dispatch_queue_create(label: [*:0]const u8, attributes: Id) Id;
extern "c" fn dispatch_sync(queue: Id, literal: Id) void;
extern "c" fn dispatch_release(object: Id) void;

var calls: u32 = 0;
var visits: u32 = 0;
var first: []const u8 = "";

fn count(_: Id) callconv(.c) void {
    calls += 1;
}

fn give(literal: *const objc.Holding) callconv(.c) Id {
    return literal.object;
}

fn visit(_: Id, item: Id, index: usize, stop: *u8) callconv(.c) void {
    visits += 1;
    if (index == 0) first = objc.utf8(item);
    stop.* = 1;
}

test "a global block stays the same object through copy and release" {
    _ = try objc.load();
    const literal = objc.block(&count, "v8@?0");
    try testing.expectEqual(literal, _Block_copy(literal));
    _Block_release(literal);
    const class = objc.send(Id, literal, "class", .{});
    const name = objc.send(Id, class, "description", .{});
    try testing.expectEqualStrings("__NSGlobalBlock__", objc.utf8(name));
}

test "libdispatch and NSBlock call the invoke function" {
    _ = try objc.load();
    const literal = objc.block(&count, "v8@?0");
    calls = 0;
    const queue = dispatch_queue_create("objc.check", null);
    defer dispatch_release(queue);
    dispatch_sync(queue, literal);
    objc.send(void, literal, "invoke", .{});
    try testing.expectEqual(2, calls);
}

test "NSArray passes the arguments and reads the stop flag of the block" {
    _ = try objc.load();
    const items = [_]Id{ objc.string("first"), objc.string("second") };
    const count_of_items: usize = items.len;
    const list = objc.classOf("NSArray");
    const array = objc.send(Id, list, "arrayWithObjects:count:", .{ &items, count_of_items });
    const literal = objc.block(&visit, "v32@?0@8Q16^B24");
    visits = 0;
    objc.send(void, array, "enumerateObjectsUsingBlock:", .{literal});
    try testing.expectEqual(1, visits);
    try testing.expectEqualStrings("first", first);
}

test "a holding block retains its object in the heap copy and releases it at the end" {
    _ = try objc.load();
    const made = objc.send(Id, objc.classOf("NSObject"), "alloc", .{});
    const object = objc.send(Id, made, "init", .{});
    const before = objc.send(usize, object, "retainCount", .{});
    const literal = objc.holding(&give, "@8@?0", object);
    const stack: Id = @constCast(&literal);
    const copy = _Block_copy(stack);
    try testing.expect(copy != stack);
    try testing.expectEqual(before + 1, objc.send(usize, object, "retainCount", .{}));
    const held: *const objc.Holding = @ptrCast(@alignCast(copy.?));
    const call: *const fn (*const objc.Holding) callconv(.c) Id = @ptrCast(@alignCast(held.invoke));
    try testing.expectEqual(object, call(held));
    _Block_release(copy);
    try testing.expectEqual(before, objc.send(usize, object, "retainCount", .{}));
}
