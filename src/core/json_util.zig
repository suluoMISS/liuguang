// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
//! Shared zero-copy JSON accessors and cross-version IPC normalization helpers
//! reused across daemon, liuguangctl CLI, TUI, and GUI.
const std = @import("std");

pub fn getResultObj(val: std.json.Value) ?std.json.ObjectMap {
    if (val != .object) return null;
    const r = val.object.get("result") orelse return null;
    return if (r == .object) r.object else null;
}

pub fn getOptStr(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

pub fn getStr(obj: std.json.ObjectMap, key: []const u8, fallback: []const u8) []const u8 {
    return getOptStr(obj, key) orelse fallback;
}

pub fn getOptBool(obj: std.json.ObjectMap, key: []const u8) ?bool {
    const v = obj.get(key) orelse return null;
    return if (v == .bool) v.bool else null;
}

pub fn getBool(obj: std.json.ObjectMap, key: []const u8) bool {
    return getOptBool(obj, key) orelse false;
}

pub fn getOptInt(obj: std.json.ObjectMap, key: []const u8) ?i64 {
    const v = obj.get(key) orelse return null;
    return if (v == .integer) v.integer else null;
}

pub fn getU64(obj: std.json.ObjectMap, key: []const u8) u64 {
    const v = obj.get(key) orelse return 0;
    return if (v == .integer and v.integer > 0) @intCast(v.integer) else 0;
}

pub fn getOptFloat(obj: std.json.ObjectMap, key: []const u8) ?f64 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .float => if (std.math.isFinite(v.float)) v.float else null,
        .integer => @floatFromInt(v.integer),
        else => null,
    };
}

pub fn getF64(obj: std.json.ObjectMap, key: []const u8) f64 {
    return getOptFloat(obj, key) orelse 0.0;
}

/// Cross-version video FPS helper: accepts both Zig 0.4.0 `"fps"` and Rust v0.3.7 `"source_fps"`.
pub fn videoFps(vo: std.json.ObjectMap) f64 {
    const f = getF64(vo, "fps");
    if (f > 0.0) return f;
    return getF64(vo, "source_fps");
}

/// Cross-version daemon memory helper: prefers `pss_bytes`, then `mem_bytes` (Rust v0.3.7), then `rss_bytes`.
pub fn metricsMemBytes(mo: std.json.ObjectMap) u64 {
    const pss = getU64(mo, "pss_bytes");
    if (pss > 0) return pss;
    const mem = getU64(mo, "mem_bytes");
    if (mem > 0) return mem;
    return getU64(mo, "rss_bytes");
}

/// Cross-version cache bytes helper: reads `disk_key` (Rust v0.3.7 / Zig 0.4.0), falling back to `cache_key`.
pub fn metricsCacheBytes(mo: std.json.ObjectMap, disk_key: []const u8, cache_key: []const u8) u64 {
    if (mo.get(disk_key) != null) return getU64(mo, disk_key);
    return getU64(mo, cache_key);
}

pub const CpuPressureInfo = struct {
    active: bool = false,
    percent: f64 = 0.0,
    source: []const u8 = "psi",
};

/// Cross-version `get_metrics.cpu_pressure` helper: handles both the Rust v0.3.7 / Zig 0.4.0 object
/// `{"percent": 1.3, "shedding": false, "source": "psi"}` and legacy boolean `true`/`false`.
pub fn parseCpuPressure(mo: std.json.ObjectMap) CpuPressureInfo {
    const v = mo.get("cpu_pressure") orelse return .{};
    return switch (v) {
        .bool => |b| .{ .active = b, .percent = if (b) 100.0 else 0.0, .source = "psi" },
        .object => |co| .{
            .active = getBool(co, "shedding"),
            .percent = getF64(co, "percent"),
            .source = getStr(co, "source", "psi"),
        },
        else => .{},
    };
}

test "cross-version IPC field helpers handle Rust v0.3.7 and Zig 0.4.0 schemas" {
    const gpa = std.testing.allocator;
    const rust_status =
        \\{"v":1,"ok":true,"result":{"channels":[{"video":{"presented":120,"source_fps":60.0}}]}}
    ;
    const p1 = try std.json.parseFromSlice(std.json.Value, gpa, rust_status, .{});
    defer p1.deinit();
    const res1 = getResultObj(p1.value).?;
    const vo1 = res1.get("channels").?.array.items[0].object.get("video").?.object;
    try std.testing.expectApproxEqAbs(@as(f64, 60.0), videoFps(vo1), 1e-6);

    const rust_metrics =
        \\{"v":1,"ok":true,"result":{"mem_bytes":291672064,"thumb_disk_bytes":4096,"cpu_pressure":{"percent":1.3,"shedding":true,"source":"psi"}}}
    ;
    const p2 = try std.json.parseFromSlice(std.json.Value, gpa, rust_metrics, .{});
    defer p2.deinit();
    const res2 = getResultObj(p2.value).?;
    try std.testing.expectEqual(@as(u64, 291672064), metricsMemBytes(res2));
    try std.testing.expectEqual(@as(u64, 4096), metricsCacheBytes(res2, "thumb_disk_bytes", "thumb_cache_bytes"));
    const cp2 = parseCpuPressure(res2);
    try std.testing.expect(cp2.active);
    try std.testing.expectApproxEqAbs(@as(f64, 1.3), cp2.percent, 1e-6);
    try std.testing.expectEqualStrings("psi", cp2.source);

    const bool_metrics =
        \\{"v":1,"ok":true,"result":{"rss_bytes":16777216,"cpu_pressure":true}}
    ;
    const p3 = try std.json.parseFromSlice(std.json.Value, gpa, bool_metrics, .{});
    defer p3.deinit();
    const res3 = getResultObj(p3.value).?;
    try std.testing.expectEqual(@as(u64, 16777216), metricsMemBytes(res3));
    try std.testing.expect(parseCpuPressure(res3).active);
}
