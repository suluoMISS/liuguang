// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Build = std.Build;
const Target = Build.ResolvedTarget;
const Mode = std.builtin.OptimizeMode;
const Module = Build.Module;

const layer_xml = "unstable/wlr-layer-shell-unstable-v1.xml";
const dmabuf_xml = "stable/linux-dmabuf/linux-dmabuf-v1.xml";
const xdg_xml = "stable/xdg-shell/xdg-shell.xml";

const specs = [_][3][]const u8{
    .{ "wlr-layer-shell-unstable-v1", "wlr-protocols", layer_xml },
    .{ "linux-dmabuf-v1", "wayland-protocols", dmabuf_xml },
    .{ "xdg-shell", "wayland-protocols", xdg_xml },
};

fn xmlPath(b: *Build, pkg: []const u8, rel: []const u8) ?[]const u8 {
    const res = std.process.run(b.allocator, b.graph.io, .{
        .argv = &.{ "pkg-config", "--variable=pkgdatadir", pkg },
    }) catch return null;
    defer b.allocator.free(res.stderr);
    defer b.allocator.free(res.stdout);
    if (res.term != .exited or res.term.exited != 0) return null;
    const dir = std.mem.trim(u8, res.stdout, " \t\r\n");
    if (dir.len == 0) return null;
    return b.pathJoin(&.{ dir, rel });
}

fn makeMod(b: *Build, exported: bool, name: []const u8, opts: Module.CreateOptions) *Module {
    return if (exported) b.addModule(name, opts) else b.createModule(opts);
}

pub fn module(
    b: *Build,
    exported: bool,
    dir: []const u8,
    target: Target,
    mode: Mode,
    objc_mod: ?*Module,
) *Module {
    if (target.result.os.tag == .macos) {
        return makeMod(b, exported, "backdrop", .{
            .root_source_file = b.path(b.pathJoin(&.{ dir, "macos.zig" })),
            .target = target,
            .optimize = mode,
            .link_libc = true,
            .imports = &.{.{ .name = "objc", .module = objc_mod.? }},
        });
    }
    if (target.result.os.tag == .windows) {
        const layer = makeMod(b, exported, "backdrop", .{
            .root_source_file = b.path(b.pathJoin(&.{ dir, "windows.zig" })),
            .target = target,
            .optimize = mode,
        });
        for ([_][]const u8{ "kernel32", "user32" }) |lib| layer.linkSystemLibrary(lib, .{});
        return layer;
    }
    const backdrop = makeMod(b, exported, "backdrop", .{
        .root_source_file = b.path(b.pathJoin(&.{ dir, "root.zig" })),
        .target = target,
        .optimize = mode,
        .link_libc = true,
    });
    var xmls: [specs.len][]const u8 = undefined;
    for (specs, 0..) |spec, i| {
        xmls[i] = xmlPath(b, spec[1], spec[2]) orelse return backdrop;
    }
    const headers = b.addWriteFiles();
    for (specs, xmls) |spec, xml| {
        const header = b.addSystemCommand(&.{ "wayland-scanner", "client-header", xml });
        const header_name = b.fmt("{s}-client-protocol.h", .{spec[0]});
        _ = headers.addCopyFile(header.addOutputFileArg(header_name), header_name);
        const code = b.addSystemCommand(&.{ "wayland-scanner", "private-code", xml });
        const source = code.addOutputFileArg(b.fmt("{s}-protocol.c", .{spec[0]}));
        backdrop.addCSourceFile(.{ .file = source, .flags = &.{"-std=c11"} });
    }
    const wayland = b.addTranslateC(.{
        .root_source_file = b.path(b.pathJoin(&.{ dir, "wayland.h" })),
        .target = target,
        .optimize = mode,
        .link_libc = true,
    });
    wayland.addIncludePath(headers.getDirectory());
    wayland.linkSystemLibrary("wayland-client", .{});
    backdrop.addImport("wayland", wayland.createModule());
    backdrop.linkSystemLibrary("wayland-client", .{});
    return backdrop;
}
