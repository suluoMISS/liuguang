// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
//! Shared zero-allocation subprocess execution (inheriting $PATH & session env)
//! and Wayland socket discovery reused by daemon and GUI.
const std = @import("std");
const linux = std.os.linux;
const pg = @import("pathguard.zig");

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;

const fallback_dirs = [_][]const u8{
    "/run/current-system/sw/bin",
    "/usr/local/bin",
    "/usr/bin",
    "/bin",
};

/// Searches `$PATH` (plus standard system fallbacks) and executes `prog` while preserving
/// the parent process environment (`WAYLAND_DISPLAY`, `XDG_RUNTIME_DIR`, `DBUS_SESSION_BUS_ADDRESS`, etc.).
pub fn execSearch(prog: []const u8, argv: [*:null]const ?[*:0]const u8) noreturn {
    const envp: [*:null]const ?[*:0]const u8 = @ptrCast(std.c.environ);
    var pbuf: [4096]u8 = undefined;
    if (std.mem.indexOfScalar(u8, prog, '/') != null) {
        if (pg.toZ(&pbuf, prog)) |zp| {
            _ = linux.execve(zp.ptr, argv, envp);
        } else |_| {}
        linux.exit_group(127);
    }
    if (getenv("PATH")) |raw_path| {
        const path_s = std.mem.span(raw_path);
        var it = std.mem.splitScalar(u8, path_s, ':');
        while (it.next()) |dir| {
            if (dir.len == 0) continue;
            const trimmed = std.mem.trimEnd(u8, dir, "/");
            const full = std.fmt.bufPrintSentinel(&pbuf, "{s}/{s}", .{ trimmed, prog }, 0) catch continue;
            _ = linux.execve(full.ptr, argv, envp);
        }
    }
    for (fallback_dirs) |dir| {
        const full = std.fmt.bufPrintSentinel(&pbuf, "{s}/{s}", .{ dir, prog }, 0) catch continue;
        _ = linux.execve(full.ptr, argv, envp);
    }
    linux.exit_group(127);
}

pub fn fillArgv(zbufs: *[8][1024]u8, argv: *[9:null]?[*:0]const u8, args: []const []const u8) bool {
    const n = @min(args.len, 8);
    if (n == 0) return false;
    for (0..n) |i| {
        const z = pg.toZ(&zbufs[i], args[i]) catch return false;
        argv[i] = z.ptr;
    }
    argv[n] = null;
    return true;
}

pub fn spawnDetached(args: []const []const u8) bool {
    var zbufs: [8][1024]u8 = undefined;
    var argv: [9:null]?[*:0]const u8 = @splat(null);
    if (!fillArgv(&zbufs, &argv, args)) return false;
    const rc = linux.fork();
    if (linux.errno(rc) != .SUCCESS) return false;
    if (rc == 0) {
        _ = linux.setsid();
        const dn = linux.open("/dev/null", .{ .ACCMODE = .RDWR }, 0);
        if (linux.errno(dn) == .SUCCESS) {
            const fd: i32 = @intCast(dn);
            _ = linux.dup2(fd, 0);
            _ = linux.dup2(fd, 1);
            _ = linux.dup2(fd, 2);
            _ = linux.close(fd);
        }
        execSearch(args[0], &argv);
    }
    return true;
}

/// Spawns a long-lived child in the caller's session (no setsid) and returns
/// its pid so the caller can signal/reap it. stdout/stdin go to /dev/null;
/// stderr goes to `stderr_path` when given (sidecar logs), else /dev/null.
pub fn spawnTracked(args: []const []const u8, stderr_path: ?[]const u8) ?i32 {
    var zbufs: [16][1024]u8 = undefined;
    var argv: [17:null]?[*:0]const u8 = @splat(null);
    if (args.len == 0 or args.len > 16) return null;
    for (args, 0..) |a, i| {
        const z = pg.toZ(&zbufs[i], a) catch return null;
        argv[i] = z.ptr;
    }
    const rc = linux.fork();
    if (linux.errno(rc) != .SUCCESS) return null;
    if (rc == 0) {
        const dn = linux.open("/dev/null", .{ .ACCMODE = .RDWR }, 0);
        if (linux.errno(dn) == .SUCCESS) {
            const fd: i32 = @intCast(dn);
            _ = linux.dup2(fd, 0);
            _ = linux.dup2(fd, 1);
            if (fd > 2) _ = linux.close(fd);
        }
        if (stderr_path) |sp| {
            var ebuf: [1024]u8 = undefined;
            if (pg.toZ(&ebuf, sp)) |ez| {
                const ef = linux.open(ez.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true }, 0o644);
                if (linux.errno(ef) == .SUCCESS) {
                    const efd: i32 = @intCast(ef);
                    _ = linux.dup2(efd, 2);
                    if (efd > 2) _ = linux.close(efd);
                }
            } else |_| {}
        }
        execSearch(args[0], &argv);
    }
    return @intCast(rc);
}

pub fn killPid(pid: i32, sig: linux.SIG) void {
    _ = linux.kill(pid, sig);
}

/// Non-blocking reap: null while still running; exit status once exited.
pub fn reapChild(pid: i32) ?u32 {
    var st: i32 = 0;
    const rc = linux.waitpid(pid, &st, linux.W.NOHANG);
    if (linux.errno(rc) != .SUCCESS or rc == 0) return null;
    return @bitCast(st);
}

pub fn runExit0(args: []const []const u8) bool {
    var zbufs: [8][1024]u8 = undefined;
    var argv: [9:null]?[*:0]const u8 = @splat(null);
    if (!fillArgv(&zbufs, &argv, args)) return false;
    const pid = linux.fork();
    if (linux.errno(pid) != .SUCCESS) return false;
    if (pid == 0) {
        const dn = linux.open("/dev/null", .{ .ACCMODE = .RDWR }, 0);
        if (linux.errno(dn) == .SUCCESS) {
            const fd: i32 = @intCast(dn);
            _ = linux.dup2(fd, 0);
            _ = linux.dup2(fd, 1);
            _ = linux.dup2(fd, 2);
            _ = linux.close(fd);
        }
        execSearch(args[0], &argv);
    }
    var st: i32 = 0;
    _ = linux.waitpid(@intCast(pid), &st, 0);
    const ust: u32 = @bitCast(st);
    return linux.W.IFEXITED(ust) and linux.W.EXITSTATUS(ust) == 0;
}

pub fn runCapture(gpa: std.mem.Allocator, args: []const []const u8) ?[]u8 {
    var fds: [2]i32 = undefined;
    if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true })) != .SUCCESS) return null;
    var zbufs: [8][1024]u8 = undefined;
    var argv: [9:null]?[*:0]const u8 = @splat(null);
    if (!fillArgv(&zbufs, &argv, args)) {
        _ = linux.close(fds[0]);
        _ = linux.close(fds[1]);
        return null;
    }
    const pid = linux.fork();
    if (linux.errno(pid) != .SUCCESS) {
        _ = linux.close(fds[0]);
        _ = linux.close(fds[1]);
        return null;
    }
    if (pid == 0) {
        _ = linux.close(fds[0]);
        _ = linux.dup2(fds[1], 1);
        _ = linux.close(fds[1]);
        const dn = linux.open("/dev/null", .{ .ACCMODE = .RDWR }, 0);
        if (linux.errno(dn) == .SUCCESS) {
            _ = linux.dup2(@intCast(dn), 2);
            _ = linux.close(@intCast(dn));
        }
        execSearch(args[0], &argv);
    }
    _ = linux.close(fds[1]);
    var buf: [512]u8 = undefined;
    const rn = linux.read(fds[0], &buf, buf.len);
    _ = linux.close(fds[0]);
    var st: i32 = 0;
    _ = linux.waitpid(@intCast(pid), &st, 0);
    const ust: u32 = @bitCast(st);
    if (!linux.W.IFEXITED(ust) or linux.W.EXITSTATUS(ust) != 0 or linux.errno(rn) != .SUCCESS or rn == 0) return null;
    return pg.fmtInto(gpa, "{s}", .{std.mem.trim(u8, buf[0..rn], " \t\r\n")}) catch null;
}

/// Discovers `wayland-<n>` under `$XDG_RUNTIME_DIR` when `WAYLAND_DISPLAY` is unset or empty.
pub fn discoverWaylandSocketBuf(buf: *[64]u8) ?[:0]const u8 {
    if (getenv("WAYLAND_DISPLAY")) |wd| {
        if (std.mem.span(wd).len > 0) return null;
    }
    var rbuf: [128]u8 = undefined;
    const xdg: []const u8 = if (getenv("XDG_RUNTIME_DIR")) |xr| blk: {
        const s = std.mem.span(xr);
        break :blk if (s.len > 0) s else std.fmt.bufPrint(&rbuf, "/run/user/{d}", .{linux.geteuid()}) catch return null;
    } else std.fmt.bufPrint(&rbuf, "/run/user/{d}", .{linux.geteuid()}) catch return null;

    var pbuf: [256]u8 = undefined;
    for (0..10) |idx| {
        const full = std.fmt.bufPrintSentinel(&pbuf, "{s}/wayland-{d}", .{ std.mem.trimEnd(u8, xdg, "/"), idx }, 0) catch continue;
        var st: linux.Statx = undefined;
        if (linux.errno(linux.statx(linux.AT.FDCWD, full.ptr, 0, .{ .TYPE = true }, &st)) == .SUCCESS and
            (st.mode & linux.S.IFMT) == linux.S.IFSOCK)
        {
            return std.fmt.bufPrintSentinel(buf, "wayland-{d}", .{idx}, 0) catch null;
        }
    }
    return null;
}

/// Checks whether a systemd `--user` bus socket is active in this session.
pub fn hasSystemdUserSession() bool {
    var pbuf: [256]u8 = undefined;
    const xdg_c = getenv("XDG_RUNTIME_DIR") orelse return false;
    const xdg = std.mem.span(xdg_c);
    if (xdg.len == 0) return false;
    const full = std.fmt.bufPrintSentinel(&pbuf, "{s}/systemd/private", .{std.mem.trimEnd(u8, xdg, "/")}, 0) catch return false;
    var st: linux.Statx = undefined;
    return linux.errno(linux.statx(linux.AT.FDCWD, full.ptr, 0, .{ .TYPE = true }, &st)) == .SUCCESS;
}

/// Resolves a sibling binary next to `/proc/self/exe` (returns null if not found).
pub fn siblingBinBuf(buf: *[512]u8, name: []const u8) ?[:0]const u8 {
    var exe_buf: [512]u8 = undefined;
    const rc = linux.readlink("/proc/self/exe", &exe_buf, exe_buf.len);
    if (linux.errno(rc) != .SUCCESS or rc == 0) return null;
    const exe = exe_buf[0..rc];
    const slash = std.mem.lastIndexOfScalar(u8, exe, '/') orelse return null;
    const full = std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ exe[0..slash], name }, 0) catch return null;
    var st: linux.Statx = undefined;
    if (linux.errno(linux.statx(linux.AT.FDCWD, full.ptr, 0, .{ .TYPE = true }, &st)) == .SUCCESS and
        (st.mode & linux.S.IFMT) == linux.S.IFREG)
    {
        return full;
    }
    return null;
}

test "proc fillArgv populates null-terminated argv" {
    var zbufs: [8][1024]u8 = undefined;
    var argv: [9:null]?[*:0]const u8 = @splat(null);
    try std.testing.expect(fillArgv(&zbufs, &argv, &.{ "echo", "hello" }));
    try std.testing.expectEqualStrings("echo", std.mem.span(argv[0].?));
    try std.testing.expectEqualStrings("hello", std.mem.span(argv[1].?));
    try std.testing.expectEqual(@as(?[*:0]const u8, null), argv[2]);
}
