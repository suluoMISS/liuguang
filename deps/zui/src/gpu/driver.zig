// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const c = struct {
    extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, replace: c_int) c_int;
    extern "c" fn unsetenv(name: [*:0]const u8) c_int;
};

const selection = "VK_LOADER_DRIVERS_SELECT";

const drivers = [_][2][:0]const u8{
    .{ "amdgpu", "*radeon*" },
    .{ "radeon", "*radeon*" },
    .{ "i915", "*intel*" },
    .{ "xe", "*intel*" },
    .{ "nvidia", "*nvidia*" },
    .{ "nouveau", "*nouveau*" },
    .{ "virtio_gpu", "*virtio*" },
    .{ "msm_dpu", "*freedreno*" },
    .{ "v3d", "*broadcom*" },
    .{ "panfrost", "*panfrost*" },
    .{ "panthor", "*panfrost*" },
    .{ "asahi", "*asahi*" },
};

pub fn choose() bool {
    if (builtin.os.tag != .linux) return false;
    for ([_][*:0]const u8{ selection, "VK_DRIVER_FILES", "VK_ICD_FILENAMES" }) |name| {
        if (std.c.getenv(name) != null) return false;
    }
    var chosen: ?[:0]const u8 = null;
    for (128..136) |node| {
        var path_buffer: [64]u8 = undefined;
        const format = "/sys/class/drm/renderD{d}/device/driver";
        const path = std.fmt.bufPrintSentinel(&path_buffer, format, .{node}, 0) catch return false;
        var link: [256]u8 = undefined;
        const length = std.c.readlink(path.ptr, &link, link.len);
        if (length <= 0) continue;
        const name = std.fs.path.basename(link[0..@intCast(length)]);
        const pattern = for (drivers) |entry| {
            if (std.mem.eql(u8, entry[0], name)) break entry[1];
        } else return false;
        if (chosen) |earlier| {
            if (!std.mem.eql(u8, earlier, pattern)) return false;
        } else chosen = pattern;
    }
    const pattern = chosen orelse return false;
    return c.setenv(selection, pattern.ptr, 0) == 0;
}

pub fn forget() void {
    if (builtin.os.tag != .linux) return;
    _ = c.unsetenv(selection);
}
