// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT

const std = @import("std");

pub fn contains(bounds: []const u21, scalar: u21) bool {
    return std.sort.partitionPoint(u21, bounds, scalar, boundAtOrBefore) % 2 == 1;
}

pub fn boundAtOrBefore(scalar: u21, bound: u21) bool {
    return bound <= scalar;
}

test contains {
    const bounds = [_]u21{ 3, 5, 9, 10 };
    const inside = [_]u21{ 3, 4, 9 };
    const outside = [_]u21{ 0, 2, 5, 8, 10, 0x1FFFFF };
    for (inside) |scalar| try std.testing.expect(contains(&bounds, scalar));
    for (outside) |scalar| try std.testing.expect(!contains(&bounds, scalar));
    try std.testing.expect(!contains(&.{}, 0));
}
