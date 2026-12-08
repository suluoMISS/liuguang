// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

const kept = [_][]const u8{ "Unicode-3.0.txt", "CLDR-PROVENANCE.md" };

pub fn notices(b: *std.Build, dir: []const u8) void {
    const kit = b.dependency("zui_kit", .{});
    for (kept) |name| {
        const source = kit.path(b.pathJoin(&.{ "src/locale/licenses", name }));
        const target = b.pathJoin(&.{ dir, "locale", name });
        b.getInstallStep().dependOn(&b.addInstallFileWithDir(source, .prefix, target).step);
    }
}
