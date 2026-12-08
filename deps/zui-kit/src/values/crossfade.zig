// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT

const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Layer = struct {
    path: std.ArrayList(u8) = .empty,
    serial: u64 = 0,
    ends: u64 = 0,
};

pub const Step = struct {
    reset: bool = false,
    fade_ns: u64 = 0,
    now: u64 = 0,
};

pub const Outcome = struct {
    changed: bool,
    until: u64,
};

pub fn update(
    layers: []Layer,
    gpa: Allocator,
    path: []const u8,
    step: Step,
) Allocator.Error!Outcome {
    if (layers.len == 0) return .{ .changed = false, .until = 0 };
    const top = layers.len - 1;
    const changed = step.reset or !std.mem.eql(u8, path, layers[top].path.items);
    const fades = step.fade_ns != 0 and path.len != 0;
    const wiped = changed and (step.reset or !fades);
    var settled: usize = top;
    while (settled > 0 and step.now < layers[settled].ends) settled -= 1;
    const gone = if (wiped) layers.len else settled;
    const full = gone == 0 and layers[0].path.items.len != 0;
    const slot: usize = if (full) top else 0;
    if (changed) try layers[slot].path.ensureTotalCapacity(gpa, path.len);
    const dropped = gone != 0 and layers[gone - 1].path.items.len != 0;
    for (layers[0..gone]) |*layer| layer.path.clearRetainingCapacity();
    if (changed) {
        const serial = layers[top].serial + 1;
        if (!full) std.mem.rotate(Layer, layers, 1);
        const layer = &layers[top];
        layer.path.clearRetainingCapacity();
        layer.path.appendSliceAssumeCapacity(path);
        layer.serial = serial;
        layer.ends = if (fades) step.now + step.fade_ns else step.now;
    }
    var bottom: usize = 0;
    while (bottom < top and layers[bottom].path.items.len == 0) bottom += 1;
    return .{
        .changed = changed or dropped,
        .until = if (bottom < top) layers[bottom + 1].ends else 0,
    };
}

pub fn Stack(comptime capacity: usize) type {
    return struct {
        const Self = @This();

        layers: [capacity]Layer = @splat(.{}),
        until: u64 = 0,

        pub fn deinit(stack: *Self, gpa: Allocator) void {
            for (&stack.layers) |*layer| layer.path.deinit(gpa);
        }

        pub fn take(
            stack: *Self,
            gpa: Allocator,
            path: []const u8,
            step: Step,
        ) Allocator.Error!bool {
            const out = try update(&stack.layers, gpa, path, step);
            stack.until = out.until;
            return out.changed;
        }
    };
}

test "crossfade stack keeps fading layers during rapid changes and drops settled layers" {
    const testing = std.testing;
    const gpa = testing.allocator;
    const fade: u64 = 600;
    var stack: Stack(3) = .{};
    defer stack.deinit(gpa);

    try testing.expect(try stack.take(gpa, "a", .{ .fade_ns = fade, .now = 100 }));
    try testing.expectEqual(@as(u64, 0), stack.until);
    try testing.expectEqualStrings("a", stack.layers[2].path.items);

    try testing.expect(try stack.take(gpa, "b", .{ .fade_ns = fade, .now = 1000 }));
    try testing.expectEqual(@as(u64, 1600), stack.until);
    try testing.expectEqualStrings("a", stack.layers[1].path.items);
    try testing.expectEqualStrings("b", stack.layers[2].path.items);

    try testing.expect(try stack.take(gpa, "c", .{ .fade_ns = fade, .now = 1200 }));
    try testing.expectEqualStrings("a", stack.layers[0].path.items);
    try testing.expectEqualStrings("b", stack.layers[1].path.items);
    try testing.expectEqualStrings("c", stack.layers[2].path.items);

    try testing.expect(try stack.take(gpa, "d", .{ .fade_ns = fade, .now = 1300 }));
    try testing.expectEqualStrings("a", stack.layers[0].path.items);
    try testing.expectEqualStrings("b", stack.layers[1].path.items);
    try testing.expectEqualStrings("d", stack.layers[2].path.items);

    try testing.expect(!try stack.take(gpa, "d", .{ .fade_ns = fade, .now = 1500 }));
    try testing.expect(try stack.take(gpa, "d", .{ .fade_ns = fade, .now = 1600 }));
    try testing.expectEqualStrings("", stack.layers[0].path.items);
    try testing.expectEqualStrings("b", stack.layers[1].path.items);
    try testing.expectEqualStrings("d", stack.layers[2].path.items);

    try testing.expect(try stack.take(gpa, "d", .{ .fade_ns = fade, .now = 1900 }));
    try testing.expectEqual(@as(u64, 0), stack.until);
    try testing.expectEqualStrings("", stack.layers[1].path.items);
    try testing.expectEqualStrings("d", stack.layers[2].path.items);

    try testing.expect(try stack.take(gpa, "", .{ .fade_ns = fade, .now = 2000 }));
    try testing.expectEqual(@as(u64, 0), stack.until);
    try testing.expectEqualStrings("", stack.layers[2].path.items);
}
