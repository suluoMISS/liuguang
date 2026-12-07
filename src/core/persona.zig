// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;

pub const Persona = enum {
    user,
    system,

    pub fn parseArg(raw: []const u8) ?enum { auto, user, system } {
        if (std.ascii.eqlIgnoreCase(raw, "auto")) return .auto;
        if (std.ascii.eqlIgnoreCase(raw, "user") or
            std.ascii.eqlIgnoreCase(raw, "session") or
            std.ascii.eqlIgnoreCase(raw, "desktop")) return .user;
        if (std.ascii.eqlIgnoreCase(raw, "system") or
            std.ascii.eqlIgnoreCase(raw, "sys") or
            std.ascii.eqlIgnoreCase(raw, "root")) return .system;
        return null;
    }

    pub fn detect(env: *const std.process.Environ.Map) Persona {
        if (env.get("WAYLAND_DISPLAY") != null) return .user;
        if (linux.geteuid() == 0) return .system;
        return .user;
    }

    pub fn resolve(arg: ?[]const u8, env: *const std.process.Environ.Map) !Persona {
        return resolveWithBackend(arg, null, env);
    }

    pub fn resolveWithBackend(arg: ?[]const u8, backend_arg: ?[]const u8, env: *const std.process.Environ.Map) !Persona {
        if (arg) |raw| {
            const parsed = parseArg(raw) orelse return error.InvalidPersona;
            return switch (parsed) {
                .auto => if (backend_arg != null and std.ascii.eqlIgnoreCase(backend_arg.?, "drm")) .system else detect(env),
                .user => .user,
                .system => .system,
            };
        }
        if (backend_arg) |b| if (std.ascii.eqlIgnoreCase(b, "drm")) return .system;
        return detect(env);
    }

    pub fn name(self: Persona) []const u8 {
        return switch (self) {
            .user => "user",
            .system => "system",
        };
    }

    pub fn configPathBuf(self: Persona, buf: []u8, env: *const std.process.Environ.Map) ![]const u8 {
        if (self == .system) return "/etc/liuguang/config.toml";
        if (env.get("XDG_CONFIG_HOME")) |xdg| {
            if (xdg.len > 0) return std.fmt.bufPrint(buf, "{s}/liuguang/config.toml", .{xdg});
        }
        const home = env.get("HOME") orelse "/tmp";
        return std.fmt.bufPrint(buf, "{s}/.config/liuguang/config.toml", .{home});
    }

    pub fn prefsPathBuf(
        self: Persona,
        buf: []u8,
        env: *const std.process.Environ.Map,
        config_override: ?[]const u8,
    ) ![]const u8 {
        if (config_override) |cfg| {
            const dir = std.fs.path.dirname(cfg) orelse ".";
            return std.fmt.bufPrint(buf, "{s}/gui.json", .{dir});
        }
        var cbuf: [4096]u8 = undefined;
        const cfg = try self.configPathBuf(&cbuf, env);
        const dir = std.fs.path.dirname(cfg) orelse ".";
        return std.fmt.bufPrint(buf, "{s}/gui.json", .{dir});
    }

    pub fn statePathBuf(self: Persona, buf: []u8, env: *const std.process.Environ.Map) ![]const u8 {
        if (self == .system) return "/var/lib/liuguang/state.json";
        if (env.get("XDG_STATE_HOME")) |xdg| {
            if (xdg.len > 0) return std.fmt.bufPrint(buf, "{s}/liuguang/state.json", .{xdg});
        }
        const home = env.get("HOME") orelse "/tmp";
        return std.fmt.bufPrint(buf, "{s}/.local/state/liuguang/state.json", .{home});
    }

    pub fn cacheDirBuf(self: Persona, buf: []u8, env: *const std.process.Environ.Map) ![]const u8 {
        if (self == .system) return "/var/cache/liuguang";
        if (env.get("XDG_CACHE_HOME")) |xdg| {
            if (xdg.len > 0) return std.fmt.bufPrint(buf, "{s}/liuguang", .{xdg});
        }
        const home = env.get("HOME") orelse "/tmp";
        return std.fmt.bufPrint(buf, "{s}/.cache/liuguang", .{home});
    }

    pub fn thumbCacheDirBuf(self: Persona, buf: []u8, env: *const std.process.Environ.Map) ![]const u8 {
        var bbuf: [4096]u8 = undefined;
        const base = try self.cacheDirBuf(&bbuf, env);
        return std.fmt.bufPrint(buf, "{s}/thumbs", .{base});
    }

    pub fn transcodeCacheDirBuf(self: Persona, buf: []u8, env: *const std.process.Environ.Map) ![]const u8 {
        var bbuf: [4096]u8 = undefined;
        const base = try self.cacheDirBuf(&bbuf, env);
        return std.fmt.bufPrint(buf, "{s}/transcode", .{base});
    }

    pub fn socketPathBuf(self: Persona, buf: []u8, env: *const std.process.Environ.Map) ![]const u8 {
        if (self == .system) return "/run/liuguang/control.sock";
        if (env.get("XDG_RUNTIME_DIR")) |xdg| {
            if (xdg.len > 0) return std.fmt.bufPrint(buf, "{s}/liuguang/control.sock", .{xdg});
        }
        return std.fmt.bufPrint(buf, "/run/user/{d}/liuguang/control.sock", .{linux.geteuid()});
    }

    pub fn mediaDirBuf(self: Persona, buf: []u8, env: *const std.process.Environ.Map) ![]const u8 {
        if (self == .system) return "/srv/wallpapers";
        const home = env.get("HOME") orelse "/tmp";
        var pbuf: [4096]u8 = undefined;
        const base: []const u8 = blk: {
            if (env.get("XDG_PICTURES_DIR")) |p| {
                if (p.len > 0) break :blk p;
            }
            if (readUserPicturesDirBuf(&pbuf, env, home)) |p| break :blk p;
            break :blk try std.fmt.bufPrint(&pbuf, "{s}/Pictures", .{home});
        };
        return std.fmt.bufPrint(buf, "{s}/Wallpapers", .{std.mem.trimEnd(u8, base, "/")});
    }
};

fn readUserPicturesDirBuf(buf: []u8, env: *const std.process.Environ.Map, home: []const u8) ?[]const u8 {
    const cfg_dir = env.get("XDG_CONFIG_HOME") orelse "";
    var ud_buf: [4096]u8 = undefined;
    const ud_path = if (cfg_dir.len > 0)
        std.fmt.bufPrint(&ud_buf, "{s}/user-dirs.dirs", .{cfg_dir}) catch return null
    else
        std.fmt.bufPrint(&ud_buf, "{s}/.config/user-dirs.dirs", .{home}) catch return null;
    var fbuf: [16384]u8 = undefined;
    const bytes = @import("pathguard.zig").readFileBuf(&fbuf, ud_path) catch return null;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, line, "XDG_PICTURES_DIR=")) continue;
        const val = std.mem.trim(u8, line["XDG_PICTURES_DIR=".len..], "\"' \t");
        if (std.mem.startsWith(u8, val, "$HOME/")) {
            return std.fmt.bufPrint(buf, "{s}/{s}", .{ home, val["$HOME/".len..] }) catch null;
        }
        if (val.len > 0 and val[0] == '/') return std.fmt.bufPrint(buf, "{s}", .{val}) catch null;
    }
    return null;
}

test "persona system cache dir is absolute" {
    const gpa = std.testing.allocator;
    var env = std.process.Environ.Map.init(gpa);
    defer env.deinit();
    var buf1: [4096]u8 = undefined;
    const tdir = try Persona.system.thumbCacheDirBuf(&buf1, &env);
    try std.testing.expectEqualStrings("/var/cache/liuguang/thumbs", tdir);
    var buf2: [4096]u8 = undefined;
    const sock = try Persona.system.socketPathBuf(&buf2, &env);
    try std.testing.expectEqualStrings("/run/liuguang/control.sock", sock);
}
