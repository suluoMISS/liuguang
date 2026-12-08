// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("root.zig");
const features = @import("features.zig");

pub const SurfaceOptions = struct {
    streaming: bool = false,
    double_buffered: bool = false,
};

pub const ExternalFormat = enum(u8) {
    bgra8,
    rgba8,
};

pub const ExternalHandle = union(enum) {
    dma_buf: struct {
        fd: i32,
        stride: u32,
        offset: u32 = 0,
        modifier: u64 = 0,
    },
    dxgi_shared: struct {
        handle: usize,
        nt_handle: bool = true,
        dedicated: bool = true,
    },
    metal_iosurface: struct {
        iosurface: *anyopaque,
        metal_texture: ?*anyopaque = null,
    },
};

pub const ExternalTexture = struct {
    width: u32,
    height: u32,
    format: ExternalFormat = .bgra8,
    handle: ExternalHandle,
};

pub const SlotInfo = struct {
    width: u32 = 0,
    height: u32 = 0,
    streaming: bool = false,
    external: bool = false,
    layers: u16 = 1,
    active_layer: u16 = 0,

    pub fn nextLayer(s: *SlotInfo) u16 {
        if (s.layers <= 1) return 0;
        s.active_layer = @intCast((@as(u32, s.active_layer) + 1) % s.layers);
        return s.active_layer;
    }
};

pub fn validateDimensions(width: u32, height: u32, max_dim: u32) bool {
    if (!features.active.surfaces) return false;
    return width > 0 and height > 0 and width <= max_dim and height <= max_dim;
}

pub fn expectedRgbaBytes(width: u32, height: u32) usize {
    return @as(usize, width) * @as(usize, height) * 4;
}

test "surface double-buffer layer toggles cleanly and validates bounds" {
    if (!features.active.surfaces) return;
    var info: SlotInfo = .{ .width = 2560, .height = 1440, .streaming = true, .layers = 2 };
    try std.testing.expect(validateDimensions(2560, 1440, 16384));
    try std.testing.expect(!validateDimensions(0, 1440, 16384));
    try std.testing.expectEqual(@as(u16, 1), info.nextLayer());
    try std.testing.expectEqual(@as(u16, 0), info.nextLayer());
    try std.testing.expectEqual(@as(usize, 2560 * 1440 * 4), expectedRgbaBytes(2560, 1440));
}
