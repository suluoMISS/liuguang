// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const Build = std.Build;

const Protocol = struct { env: []const u8, rel: []const u8, name: []const u8 };

const wp_env = "LIUGUANG_WAYLAND_PROTOCOLS";
const wlr_env = "LIUGUANG_WLR_PROTOCOLS";

const daemon_protocols = [_]Protocol{
    .{ .env = wp_env, .rel = "stable/xdg-shell/xdg-shell.xml", .name = "xdg-shell" },
    .{ .env = wp_env, .rel = "stable/viewporter/viewporter.xml", .name = "viewporter" },
    .{ .env = wp_env, .rel = "stable/linux-dmabuf/linux-dmabuf-v1.xml", .name = "linux-dmabuf-v1" },
    .{ .env = wp_env, .rel = "staging/fractional-scale/fractional-scale-v1.xml", .name = "fractional-scale-v1" },
    .{ .env = wp_env, .rel = "staging/single-pixel-buffer/single-pixel-buffer-v1.xml", .name = "single-pixel-buffer-v1" },
    .{ .env = wp_env, .rel = "staging/alpha-modifier/alpha-modifier-v1.xml", .name = "alpha-modifier-v1" },
    .{ .env = wlr_env, .rel = "unstable/wlr-layer-shell-unstable-v1.xml", .name = "wlr-layer-shell-unstable-v1" },
    .{ .env = wlr_env, .rel = "unstable/wlr-foreign-toplevel-management-unstable-v1.xml", .name = "wlr-foreign-toplevel-management-unstable-v1" },
    .{ .env = wlr_env, .rel = "unstable/wlr-output-power-management-unstable-v1.xml", .name = "wlr-output-power-management-unstable-v1" },
};

const gui_protocols = [_]Protocol{
    .{ .env = wp_env, .rel = "stable/xdg-shell/xdg-shell.xml", .name = "xdg-shell" },
    .{ .env = wp_env, .rel = "unstable/xdg-decoration/xdg-decoration-unstable-v1.xml", .name = "xdg-decoration-unstable-v1" },
    .{ .env = wp_env, .rel = "stable/viewporter/viewporter.xml", .name = "viewporter" },
    .{ .env = wp_env, .rel = "staging/fractional-scale/fractional-scale-v1.xml", .name = "fractional-scale-v1" },
    .{ .env = wp_env, .rel = "stable/tablet/tablet-v2.xml", .name = "tablet-v2" },
    .{ .env = wp_env, .rel = "staging/cursor-shape/cursor-shape-v1.xml", .name = "cursor-shape-v1" },
    .{ .env = wp_env, .rel = "unstable/text-input/text-input-unstable-v3.xml", .name = "text-input-unstable-v3" },
    .{ .env = wp_env, .rel = "staging/ext-background-effect/ext-background-effect-v1.xml", .name = "ext-background-effect-v1" },
};

const daemon_hdr_libs = [_][]const u8{ "wayland-client", "libavformat", "libavcodec", "libavutil", "libswscale", "libdrm" };
const daemon_link_libs = [_][]const u8{"wayland-client"};
const gui_libs = [_][]const u8{ "wayland-client", "freetype2", "harfbuzz", "fontconfig", "xkbcommon", "libpng16" };

fn pkgQuery(b: *Build, flag: []const u8, pkgs: []const []const u8) []const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    argv.append(b.allocator, "pkg-config") catch @panic("oom");
    argv.append(b.allocator, flag) catch @panic("oom");
    for (pkgs) |p| argv.append(b.allocator, p) catch @panic("oom");
    return b.run(argv.items);
}

fn addPkgConfig(b: *Build, c_step: ?*Build.Step.TranslateC, mod: ?*Build.Module, pkgs: []const []const u8) void {
    var it_i = std.mem.tokenizeAny(u8, pkgQuery(b, "--cflags-only-I", pkgs), " \t\r\n");
    while (it_i.next()) |flag| if (std.mem.startsWith(u8, flag, "-I")) {
        const dir: Build.LazyPath = .{ .cwd_relative = flag[2..] };
        if (c_step) |cs| cs.addIncludePath(dir);
        if (mod) |m| m.addIncludePath(dir);
    };
    if (mod) |m| {
        var it_l = std.mem.tokenizeAny(u8, pkgQuery(b, "--libs-only-L", pkgs), " \t\r\n");
        while (it_l.next()) |flag| if (std.mem.startsWith(u8, flag, "-L")) {
            const dir: Build.LazyPath = .{ .cwd_relative = flag[2..] };
            m.addLibraryPath(dir);
            m.addRPath(dir);
        };
        var it_n = std.mem.tokenizeAny(u8, pkgQuery(b, "--libs-only-l", pkgs), " \t\r\n");
        while (it_n.next()) |flag| if (std.mem.startsWith(u8, flag, "-l")) {
            m.linkSystemLibrary(flag[2..], .{ .preferred_link_mode = .dynamic });
        };
    }
}

fn tryPkgQuery(b: *Build, flag: []const u8, pkgs: []const []const u8) ?[]const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    argv.append(b.allocator, "pkg-config") catch @panic("oom");
    argv.append(b.allocator, flag) catch @panic("oom");
    for (pkgs) |p| argv.append(b.allocator, p) catch @panic("oom");
    var code: u8 = 0;
    const out = b.runAllowFail(argv.items, &code, .ignore) catch return null;
    return if (code == 0) out else null;
}

fn fileExists(path: []const u8) bool {
    var zbuf: [4096]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&zbuf, "{s}", .{path}, 0) catch return false;
    var st: std.os.linux.Statx = undefined;
    return std.os.linux.errno(std.os.linux.statx(std.os.linux.AT.FDCWD, z.ptr, 0, .{ .TYPE = true }, &st)) == .SUCCESS;
}

fn addVulkanInclude(b: *Build, tc: *Build.Step.TranslateC) void {
    if (b.graph.environ_map.get("RYN_VULKAN_INCLUDE")) |inc| if (inc.len > 0) {
        tc.addIncludePath(.{ .cwd_relative = inc });
    };
    if (b.graph.environ_map.get("LIUGUANG_VULKAN_INCLUDE")) |inc| if (inc.len > 0) {
        tc.addIncludePath(.{ .cwd_relative = inc });
    };
    if (tryPkgQuery(b, "--cflags-only-I", &.{"vulkan"})) |flags| {
        var it = std.mem.tokenizeAny(u8, flags, " \t\r\n");
        while (it.next()) |flag| if (std.mem.startsWith(u8, flag, "-I")) {
            tc.addIncludePath(.{ .cwd_relative = flag[2..] });
        };
    }
}

fn resolveProtocolXml(b: *Build, p: Protocol) Build.LazyPath {
    const is_wp = std.mem.eql(u8, p.env, wp_env);
    const pkg_name = if (is_wp) "wayland-protocols" else "wlr-protocols";
    const sys_dir = if (is_wp) "/usr/share/wayland-protocols" else "/usr/share/wlr-protocols";
    const bundled_sub = if (is_wp) "protocols/wayland" else "protocols/wlr";

    if (b.graph.environ_map.get(p.env)) |root| if (root.len > 0) {
        const full = b.pathJoin(&.{ root, p.rel });
        if (fileExists(full)) return .{ .cwd_relative = full };
    };
    if (tryPkgQuery(b, "--variable=pkgdatadir", &.{pkg_name})) |raw| {
        const root = std.mem.trim(u8, raw, " \t\r\n");
        if (root.len > 0) {
            const full = b.pathJoin(&.{ root, p.rel });
            if (fileExists(full)) return .{ .cwd_relative = full };
        }
    }
    const sys_full = b.pathJoin(&.{ sys_dir, p.rel });
    if (fileExists(sys_full)) return .{ .cwd_relative = sys_full };

    const bundled = b.pathJoin(&.{ bundled_sub, p.rel });
    return b.path(bundled);
}

fn scanProtocol(b: *Build, p: Protocol, kind: []const u8, suffix: []const u8) Build.LazyPath {
    const xml = resolveProtocolXml(b, p);
    const run = b.addSystemCommand(&.{ "wayland-scanner", kind });
    run.addFileArg(xml);
    return run.addOutputFileArg(b.fmt("{s}{s}", .{ p.name, suffix }));
}

fn buildZuiModule(
    b: *Build,
    target: Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
) *Build.Module {
    const zui_override = b.option([]const u8, "zui-dir", "Read-only path to zui repository") orelse
        b.graph.environ_map.get("LIUGUANG_ZUI_DIR");
    const use_override = zui_override != null and zui_override.?.len > 0;
    const root_src: Build.LazyPath = if (use_override)
        .{ .cwd_relative = b.pathJoin(&.{ zui_override.?, "src/root.zig" }) }
    else
        b.path("deps/zui/src/root.zig");
    const vk_hdr: Build.LazyPath = if (use_override)
        .{ .cwd_relative = b.pathJoin(&.{ zui_override.?, "src/gpu/vulkan.h" }) }
    else
        b.path("deps/zui/src/gpu/vulkan.h");

    const zui_mod = b.createModule(.{
        .root_source_file = root_src,
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const vk_c = b.addTranslateC(.{
        .root_source_file = vk_hdr,
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    addVulkanInclude(b, vk_c);
    zui_mod.addImport("vulkan", vk_c.createModule());
    addPkgConfig(b, null, zui_mod, &.{"freetype2"});
    return zui_mod;
}

fn buildZuiKitModule(
    b: *Build,
    target: Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
    zui_mod: *Build.Module,
) *Build.Module {
    const kit_opts = b.addOptions();
    kit_opts.addOption(bool, "lean", false);
    kit_opts.addOption(bool, "glass", true);
    kit_opts.addOption(bool, "surfaces", false);
    kit_opts.addOption(bool, "rich_text", false);
    kit_opts.addOption(bool, "markdown", false);
    kit_opts.addOption(bool, "code_view", false);
    kit_opts.addOption(bool, "diff_view", false);
    kit_opts.addOption(bool, "terminal", false);
    kit_opts.addOption(bool, "charts", false);
    kit_opts.addOption(bool, "overlays_extra", false);
    kit_opts.addOption(bool, "widgets_extra", false);
    kit_opts.addOption(bool, "image_formats", false);
    kit_opts.addOption(bool, "webview_multi", false);
    const kit_options_mod = kit_opts.createModule();

    const loop_mod = b.createModule(.{
        .root_source_file = b.path("deps/zui-kit/src/loop/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const unicode_mod = b.createModule(.{
        .root_source_file = b.path("deps/zui-kit/src/unicode/unicode.zig"),
        .target = target,
        .optimize = optimize,
    });
    const values_mod = b.createModule(.{
        .root_source_file = b.path("deps/zui-kit/src/values/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const environ_mod = b.createModule(.{
        .root_source_file = b.path("deps/zui-kit/src/platform/environ.zig"),
        .target = target,
        .optimize = optimize,
    });
    return b.createModule(.{
        .root_source_file = b.path("deps/zui-kit/src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "zui", .module = zui_mod },
            .{ .name = "kit_options", .module = kit_options_mod },
            .{ .name = "loop", .module = loop_mod },
            .{ .name = "unicode", .module = unicode_mod },
            .{ .name = "environ", .module = environ_mod },
            .{ .name = "values", .module = values_mod },
        },
    });
}

fn makeProtoTranslate(
    b: *Build,
    header_path: []const u8,
    protos: []const Protocol,
    pkgs: []const []const u8,
    target: Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
) struct { mod: *Build.Module, sources: []Build.LazyPath } {
    const tc = b.addTranslateC(.{
        .root_source_file = b.path(header_path),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    addVulkanInclude(b, tc);
    addPkgConfig(b, tc, null, pkgs);
    const sources = b.allocator.alloc(Build.LazyPath, protos.len) catch @panic("oom");
    for (protos, 0..) |p, i| {
        const hdr = scanProtocol(b, p, "client-header", "-client-protocol.h");
        tc.addIncludePath(hdr.dirname());
        sources[i] = scanProtocol(b, p, "private-code", ".c");
    }
    return .{ .mod = tc.createModule(), .sources = sources };
}

pub fn build(b: *Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const build_daemon = b.option(bool, "daemon", "Build liuguang daemon") orelse true;
    const build_ctl = b.option(bool, "ctl", "Build liuguangctl CLI") orelse true;
    const build_gui = b.option(bool, "gui", "Build liuguang-gui ZUI app") orelse true;

    const core_mod = b.createModule(.{
        .root_source_file = b.path("src/core/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    const test_step = b.step("test", "Run unit tests (no GPU, no compositor)");
    const core_tests = b.addTest(.{ .root_module = core_mod });
    test_step.dependOn(&b.addRunArtifact(core_tests).step);

    if (build_ctl) {
        const ctl_mod = b.createModule(.{
            .root_source_file = b.path("src/ctl/main.zig"),
            .target = target,
            .optimize = if (optimize == .fast) .small else optimize,
            .strip = optimize != .debug,
            .link_libc = true,
            .imports = &.{.{ .name = "core", .module = core_mod }},
        });
        const ctl_exe = b.addExecutable(.{ .name = "liuguangctl", .root_module = ctl_mod });
        b.installArtifact(ctl_exe);
        const ctl_tests = b.addTest(.{ .root_module = ctl_mod });
        test_step.dependOn(&b.addRunArtifact(ctl_tests).step);
    }

    if (build_daemon) {
        const c_daemon = makeProtoTranslate(b, "src/c_daemon.h", &daemon_protocols, &daemon_hdr_libs, target, optimize);
        const web_opt = b.option(bool, "web", "Build daemon with WPE WebKit web-wallpaper support (needs wpe-webkit-2.0)") orelse false;
        const daemon_opts = b.addOptions();
        daemon_opts.addOption(bool, "web_wallpaper", web_opt);
        const daemon_mod = b.createModule(.{
            .root_source_file = b.path("src/daemon/main.zig"),
            .target = target,
            .optimize = optimize,
            .strip = optimize != .debug,
            .link_libc = true,
            .imports = &.{
                .{ .name = "core", .module = core_mod },
                .{ .name = "c", .module = c_daemon.mod },
                .{ .name = "daemon_options", .module = daemon_opts.createModule() },
            },
        });
        if (web_opt) {
            const webkit_tc = b.addTranslateC(.{
                .root_source_file = b.path("deps/zui-kit/src/webview/webkit.h"),
                .target = target,
                .optimize = optimize,
                .link_libc = true,
            });
            webkit_tc.linkSystemLibrary("wpe-webkit-2.0", .{});
            webkit_tc.linkSystemLibrary("wpe-platform-2.0", .{});
            const wpe_mod = b.createModule(.{
                .root_source_file = b.path("deps/zui-kit/src/webview/wpe.zig"),
                .target = target,
                .optimize = optimize,
                .link_libc = true,
                .imports = &.{.{ .name = "webkit", .module = webkit_tc.createModule() }},
            });
            wpe_mod.linkSystemLibrary("wpe-webkit-2.0", .{});
            wpe_mod.linkSystemLibrary("wpe-platform-2.0", .{});
            wpe_mod.linkSystemLibrary("glib-2.0", .{});
            daemon_mod.addImport("wpekit", wpe_mod);
        }
        addPkgConfig(b, null, daemon_mod, &daemon_link_libs);
        for (c_daemon.sources) |s| daemon_mod.addCSourceFile(.{ .file = s, .flags = &.{"-std=c11"} });
        if (b.graph.environ_map.get("LIUGUANG_LIBVA_LIB")) |va_lib| daemon_mod.addRPath(.{ .cwd_relative = va_lib });
        if (b.graph.environ_map.get("LIUGUANG_VULKAN_LOADER_LIB")) |vl| daemon_mod.addRPath(.{ .cwd_relative = vl });
        b.installArtifact(b.addExecutable(.{ .name = "liuguang", .root_module = daemon_mod }));
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = daemon_mod })).step);
    }
    if (build_gui) {
        const zui_mod = buildZuiModule(b, target, optimize);
        const kit_mod = buildZuiKitModule(b, target, optimize, zui_mod);
        const c_gui = makeProtoTranslate(b, "src/c_gui.h", &gui_protocols, &gui_libs, target, optimize);
        const gui_mod = b.createModule(.{
            .root_source_file = b.path("src/gui/main.zig"),
            .target = target,
            .optimize = if (optimize == .fast) .small else optimize,
            .strip = optimize != .debug,
            .link_libc = true,
            .imports = &.{
                .{ .name = "core", .module = core_mod },
                .{ .name = "zui", .module = zui_mod },
                .{ .name = "zui_kit", .module = kit_mod },
                .{ .name = "c", .module = c_gui.mod },
            },
        });
        addPkgConfig(b, null, gui_mod, &gui_libs);
        for (c_gui.sources) |s| gui_mod.addCSourceFile(.{ .file = s, .flags = &.{"-std=c11"} });
        if (b.graph.environ_map.get("LIUGUANG_VULKAN_LOADER_LIB")) |vl| gui_mod.addRPath(.{ .cwd_relative = vl });
        b.installArtifact(b.addExecutable(.{ .name = "liuguang-gui", .root_module = gui_mod }));
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = gui_mod })).step);
    }

    const fmt_paths = [_]Build.LazyPath{ b.path("src"), b.path("build.zig"), b.path("build-support") };
    const fmt_step = b.step("fmt", "Format all Zig source files with zig fmt");
    const fmt_run = b.addFmt(.{ .paths = &fmt_paths });
    fmt_step.dependOn(&fmt_run.step);

    const lint_mod = b.createModule(.{
        .root_source_file = b.path("build-support/zero-copy.zig"),
        .target = b.graph.host,
        .optimize = .safe,
    });
    const lint_tests = b.addTest(.{ .root_module = lint_mod });
    test_step.dependOn(&b.addRunArtifact(lint_tests).step);

    const lint_exe = b.addExecutable(.{ .name = "zero-copy-lint", .root_module = lint_mod });
    const lint_run = b.addRunArtifact(lint_exe);
    lint_run.addArgs(&.{ "src", "build.zig", "build-support/zero-copy.zig" });
    lint_run.setCwd(b.path("."));
    lint_run.has_side_effects = true;

    const lint_step = b.step("lint", "Run zero_copy lint and zig fmt --check across the entire codebase");
    const fmt_check = b.addFmt(.{ .paths = &fmt_paths, .check = true });
    lint_step.dependOn(&fmt_check.step);
    lint_step.dependOn(&lint_run.step);

    const check_step = b.step("check", "Run unit tests, zero_copy lint, and zig fmt --check");
    check_step.dependOn(test_step);
    check_step.dependOn(lint_step);
}
