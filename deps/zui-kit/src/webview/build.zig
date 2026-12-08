// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Build = std.Build;
const Module = Build.Module;

const wpe_libraries = [_][]const u8{ "wpe-webkit-2.0", "wpe-platform-2.0" };
const win_libraries = [_][]const u8{ "kernel32", "user32", "ole32" };
const event_token =
    \\typedef struct EventRegistrationToken { long long value; } EventRegistrationToken;
    \\
;

pub const Kit = struct {
    dir: Build.LazyPath,
    backdrop: ?*Module = null,
    objc: ?*Module = null,
    com: ?*Module = null,

    pub fn of(dep: *Build.Dependency) Kit {
        return .{
            .dir = dep.path("src/webview"),
            .backdrop = dep.builder.modules.get("backdrop"),
            .objc = dep.builder.modules.get("objc"),
            .com = dep.builder.modules.get("com"),
        };
    }
};

pub const Options = struct {
    target: Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    sdk: ?[]const u8 = null,
    exported: bool = false,
};

pub fn available(b: *Build) bool {
    const argv = [_][]const u8{ "pkg-config", "--exists" } ++ wpe_libraries;
    const res = std.process.run(b.allocator, b.graph.io, .{ .argv = &argv }) catch return false;
    defer b.allocator.free(res.stderr);
    defer b.allocator.free(res.stdout);
    return res.term == .exited and res.term.exited == 0;
}

pub fn module(b: *Build, kit: Kit, options: Options) *Module {
    return switch (options.target.result.os.tag) {
        .macos => macos(b, kit, options),
        .windows => windows(b, kit, options),
        else => linux(b, kit, options),
    };
}

fn create(b: *Build, kit: Kit, options: Options, root: []const u8) *Module {
    const made: Module.CreateOptions = .{
        .root_source_file = kit.dir.path(b, root),
        .target = options.target,
        .optimize = options.optimize,
        .link_libc = true,
    };
    return if (options.exported) b.addModule("webview", made) else b.createModule(made);
}

fn macos(b: *Build, kit: Kit, options: Options) *Module {
    const made = create(b, kit, options, "macos.zig");
    made.addImport("objc", kit.objc.?);
    return made;
}

fn linux(b: *Build, kit: Kit, options: Options) *Module {
    const webkit = b.addTranslateC(.{
        .root_source_file = kit.dir.path(b, "webkit.h"),
        .target = options.target,
        .optimize = options.optimize,
    });
    for (wpe_libraries) |name| webkit.linkSystemLibrary(name, .{});
    const made = create(b, kit, options, "wpe.zig");
    made.addImport("webkit", webkit.createModule());
    made.addImport("backdrop", kit.backdrop.?);
    for (wpe_libraries) |name| made.linkSystemLibrary(name, .{});
    return made;
}

fn windows(b: *Build, kit: Kit, options: Options) *Module {
    const headers = b.addWriteFiles();
    _ = headers.add("EventToken.h", event_token);
    const webview2 = b.addTranslateC(.{
        .root_source_file = kit.dir.path(b, "webview2.h"),
        .target = options.target,
        .optimize = options.optimize,
        .link_libc = true,
    });
    webview2.addIncludePath(headers.getDirectory());
    if (options.sdk) |sdk| {
        webview2.addIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "include" }) });
    }
    const made = create(b, kit, options, "webview2.zig");
    made.addImport("webview2", webview2.createModule());
    made.addImport("com", kit.com.?);
    for (win_libraries) |name| made.linkSystemLibrary(name, .{});
    return made;
}
