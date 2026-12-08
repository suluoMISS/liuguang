// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Build = std.Build;
const Target = Build.ResolvedTarget;
const Mode = std.builtin.OptimizeMode;

const specs = [_][2][]const u8{
    .{ "wayland-protocols", "stable/xdg-shell/xdg-shell.xml" },
    .{ "wayland-protocols", "unstable/xdg-decoration/xdg-decoration-unstable-v1.xml" },
    .{ "wayland-protocols", "stable/viewporter/viewporter.xml" },
    .{ "wayland-protocols", "unstable/xdg-output/xdg-output-unstable-v1.xml" },
    .{ "wayland-protocols", "staging/fractional-scale/fractional-scale-v1.xml" },
    .{ "wayland-protocols", "staging/xdg-activation/xdg-activation-v1.xml" },
    .{ "wayland-protocols", "unstable/text-input/text-input-unstable-v3.xml" },
    .{ "wayland-protocols", "staging/ext-background-effect/ext-background-effect-v1.xml" },
    .{ "wayland-protocols", "unstable/tablet/tablet-unstable-v2.xml" },
    .{ "wayland-protocols", "staging/cursor-shape/cursor-shape-v1.xml" },
    .{ "wlr-protocols", "unstable/wlr-layer-shell-unstable-v1.xml" },
};

fn xmlPath(b: *std.Build, spec: [2][]const u8) ?[]const u8 {
    const res = std.process.run(b.allocator, b.graph.io, .{
        .argv = &.{ "pkg-config", "--variable=pkgdatadir", spec[0] },
    }) catch return null;
    defer b.allocator.free(res.stderr);
    defer b.allocator.free(res.stdout);
    if (res.term != .exited or res.term.exited != 0) return null;
    const shared = std.mem.trim(u8, res.stdout, " \t\r\n");
    if (shared.len == 0) return null;
    return b.pathJoin(&.{ shared, spec[1] });
}

pub fn notices(b: *std.Build, dir: []const u8) void {
    for (specs) |spec| {
        const path = xmlPath(b, spec) orelse return;
        const xml: std.Build.LazyPath = .{ .cwd_relative = path };
        const kept = b.pathJoin(&.{ dir, "protocols", std.fs.path.basename(spec[1]) });
        b.getInstallStep().dependOn(&b.addInstallFileWithDir(xml, .prefix, kept).step);
    }
}

pub fn link(b: *Build, module: *Build.Module, dir: []const u8, target: Target, mode: Mode) void {
    var xmls: [specs.len][]const u8 = undefined;
    for (specs, 0..) |spec, i| {
        xmls[i] = xmlPath(b, spec) orelse return;
    }
    const headers = b.addWriteFiles();
    for (specs, xmls) |spec, xml| {
        const name = std.fs.path.stem(spec[1]);
        const header_name = b.fmt("{s}-client-protocol.h", .{name});
        const header = b.addSystemCommand(&.{ "wayland-scanner", "client-header", xml });
        _ = headers.addCopyFile(header.addOutputFileArg(header_name), header_name);
        const code = b.addSystemCommand(&.{ "wayland-scanner", "private-code", xml });
        const source = code.addOutputFileArg(b.fmt("{s}-protocol.c", .{name}));
        module.addCSourceFile(.{ .file = source, .flags = &.{"-std=c11"} });
    }
    const wayland = b.addTranslateC(.{
        .root_source_file = b.path(b.pathJoin(&.{ dir, "wayland.h" })),
        .target = target,
        .optimize = mode,
        .link_libc = true,
    });
    wayland.addIncludePath(headers.getDirectory());
    wayland.linkSystemLibrary("wayland-client", .{});
    wayland.linkSystemLibrary("xkbcommon", .{});
    module.addImport("wayland", wayland.createModule());
    module.linkSystemLibrary("wayland-client", .{});
    module.linkSystemLibrary("xkbcommon", .{});
}
