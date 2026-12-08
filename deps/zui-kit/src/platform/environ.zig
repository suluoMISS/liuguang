// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const mac = @import("builtin").os.tag == .macos;
const Map = std.process.Environ.Map;

pub fn read(gpa: std.mem.Allocator) std.mem.Allocator.Error!Map {
    if (@import("builtin").os.tag == .windows) {
        const global: std.process.Environ = .{ .block = .global };
        return global.createMap(gpa) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.Unexpected => .init(gpa),
        };
    }
    var map: Map = .init(gpa);
    errdefer map.deinit();
    if (mac) {
        for (std.mem.span(std.c.environ)) |entry| try put(&map, std.mem.span(entry.?));
        return map;
    }
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(gpa);
    const opened = linux.open("/proc/self/environ", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(opened) != .SUCCESS) return map;
    const fd: linux.fd_t = @intCast(opened);
    defer _ = linux.close(fd);
    while (true) {
        try list.ensureUnusedCapacity(gpa, 4096);
        const free = list.unusedCapacitySlice();
        const count = linux.read(fd, free.ptr, free.len);
        switch (linux.errno(count)) {
            .SUCCESS => {},
            .INTR => continue,
            else => return map,
        }
        if (count == 0) break;
        list.items.len += count;
    }
    try fill(&map, list.items);
    return map;
}

fn fill(map: *Map, list: []const u8) std.mem.Allocator.Error!void {
    var entries = std.mem.splitScalar(u8, list, 0);
    while (entries.next()) |entry| try put(map, entry);
}

fn put(map: *Map, entry: []const u8) std.mem.Allocator.Error!void {
    const equals = std.mem.findScalar(u8, entry, '=') orelse return;
    if (equals == 0 or map.get(entry[0..equals]) != null) return;
    try map.put(entry[0..equals], entry[equals + 1 ..]);
}

const testing = std.testing;

test "fill keeps the first value of a name and skips entries without a name" {
    var map: Map = .init(testing.allocator);
    defer map.deinit();
    try fill(&map, "A=1\x00B=x=y\x00A=2\x00junk\x00=v\x00C=\x00");
    try testing.expectEqualStrings("1", map.get("A").?);
    try testing.expectEqualStrings("x=y", map.get("B").?);
    try testing.expectEqualStrings("", map.get("C").?);
    try testing.expectEqual(@as(usize, 3), map.count());
}

test "fill reads NAME=value entries" {
    var map: Map = .init(testing.allocator);
    defer map.deinit();
    try fill(&map, "HOME=/home/a\x00LANG=ja_JP.UTF-8\x00LC_ALL=\x00LANGUAGE=x\x00");
    try testing.expectEqualStrings("", map.get("LC_ALL").?);
    try testing.expectEqual(@as(?[]const u8, null), map.get("LC_MESSAGES"));
    try testing.expectEqualStrings("ja_JP.UTF-8", map.get("LANG").?);
}

test "the process environment reads" {
    var map = try read(testing.allocator);
    defer map.deinit();
}
