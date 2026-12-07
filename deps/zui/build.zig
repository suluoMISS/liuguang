// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const zui = b.addModule("zui", .{ .root_source_file = b.path("src/root.zig") });
    link(b, zui, target, optimize);
    const tests = b.addRunArtifact(b.addTest(.{ .root_module = zui }));
    b.step("test", "Run the unit tests").dependOn(&tests.step);
    const windows = b.createModule(.{ .root_source_file = b.path("src/root.zig") });
    const gnu = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu });
    link(b, windows, gnu, optimize);
    const check_windows = b.step("check-windows", "Compile zui for x86_64-windows-gnu");
    check_windows.dependOn(&b.addTest(.{ .root_module = windows }).step);
    const macos = b.createModule(.{ .root_source_file = b.path("src/root.zig") });
    link(b, macos, b.resolveTargetQuery(.{ .cpu_arch = .aarch64, .os_tag = .macos }), optimize);
    const check_macos = b.step("check-macos", "Compile zui for aarch64-macos");
    check_macos.dependOn(&b.addTest(.{ .root_module = macos }).step);
    const check = @import("build-support/line-limit.zig").addCheck(b);
    check.dependOn(check_windows);
    check.dependOn(check_macos);
}

fn link(
    b: *std.Build,
    zui: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
) void {
    zui.resolved_target = target;
    zui.optimize = optimize;
    zui.link_libc = true;
    const vulkan = b.addTranslateC(.{
        .root_source_file = b.path("src/gpu/vulkan.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const env = &b.graph.environ_map;
    if (env.get("RYN_VULKAN_INCLUDE")) |path| vulkan.addIncludePath(.{ .cwd_relative = path });
    zui.addImport("vulkan", vulkan.createModule());
    if (target.result.os.tag == .linux) return zui.linkSystemLibrary("freetype", .{});
    const root = env.get("RYN_FREETYPE") orelse return;
    for ([_][]const u8{ "freetype", "brotlidec", "brotlicommon" }) |name| {
        zui.addObjectFile(.{ .cwd_relative = b.fmt("{s}/lib/lib{s}.a", .{ root, name }) });
    }
}
