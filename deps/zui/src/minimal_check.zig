// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
pub const zui = @import("root.zig");
pub const zui_features: zui.Features = .{
    .glass = false,
    .surfaces = false,
    .external_import = false,
    .theme_wave = false,
};

pub fn main() void {
    comptime {
        std.debug.assert(!zui.features.active.glass);
        std.debug.assert(!zui.features.active.surfaces);
        std.debug.assert(!zui.features.active.external_import);
        std.debug.assert(!zui.features.active.theme_wave);
        std.debug.assert(!zui.features.needs_glass_pipeline);
    }
    _ = zui.Canvas;
    _ = zui.Scene;
    _ = zui.Atlas;
}
