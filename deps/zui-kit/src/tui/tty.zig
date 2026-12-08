// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const surface = @import("surface.zig");

const ImageMode = surface.ImageMode;
const c = struct {
    const winsize = extern struct {
        ws_row: u16 = 0,
        ws_col: u16 = 0,
        ws_xpixel: u16 = 0,
        ws_ypixel: u16 = 0,
    };
    const pollfd = extern struct { fd: c_int, events: i16, revents: i16 = 0 };
    const termios = extern struct {
        c_iflag: c_uint = 0,
        c_oflag: c_uint = 0,
        c_cflag: c_uint = 0,
        c_lflag: c_uint = 0,
        c_line: u8 = 0,
        c_cc: [32]u8 = @splat(0),
        c_ispeed: c_uint = 0,
        c_ospeed: c_uint = 0,
    };
    extern fn tcgetattr(fd: c_int, termios_p: *termios) c_int;
    extern fn tcsetattr(fd: c_int, optional_actions: c_int, termios_p: *const termios) c_int;
    extern fn ioctl(fd: c_int, request: c_ulong, ...) c_int;
    extern fn poll(fds: [*]pollfd, nfds: c_ulong, timeout: c_int) c_int;
};

pub const Tty = struct {
    saved: c.termios = .{},
    raw: bool = false,

    pub fn enter(t: *Tty) bool {
        if (c.tcgetattr(0, &t.saved) != 0) return false;
        var raw = t.saved;
        raw.c_iflag &= ~@as(c_uint, 0o0002 | 0o0400 | 0o0020 | 0o0040 | 0o2000);
        raw.c_oflag &= ~@as(c_uint, 0o0001);
        raw.c_lflag &= ~@as(c_uint, 0o0010 | 0o0002 | 0o100000 | 0o0001);
        raw.c_cc[6] = 1;
        raw.c_cc[5] = 0;
        if (c.tcsetattr(0, 2, &raw) != 0) return false;
        t.raw = true;
        writeAll(1, "\x1b[?1049h\x1b[?25l\x1b[2J");
        return true;
    }

    pub fn leave(t: *Tty) void {
        if (!t.raw) return;
        t.raw = false;
        writeAll(1, "\x1b_Ga=d,d=a,q=2\x1b\\\x1b[0m\x1b[?25h\x1b[?1049l");
        _ = c.tcsetattr(0, 2, &t.saved);
    }

    pub fn size() [2]u16 {
        var ws: c.winsize = .{};
        if (c.ioctl(1, 0x5413, &ws) != 0 or ws.ws_col == 0 or ws.ws_row == 0) return .{ 100, 30 };
        return .{ ws.ws_col, ws.ws_row };
    }

    pub fn probeKitty(term_env: []const u8) ImageMode {
        writeAll(1, "\x1b_Gi=31,s=1,v=1,a=q,t=d,f=32;AAAAAA==\x1b\\\x1b[c");
        var buf: [256]u8 = undefined;
        var len: usize = 0;
        var pfd: [1]c.pollfd = .{.{ .fd = 0, .events = 1 }};
        for (0..4) |_| {
            if (c.poll(&pfd, 1, 20) <= 0) break;
            const rc = std.os.linux.read(0, buf[len..].ptr, buf.len - len);
            if (@as(isize, @bitCast(rc)) <= 0) break;
            len += rc;
            if (std.mem.indexOf(u8, buf[0..len], "\x1b[?") != null and buf[len - 1] == 'c') break;
            if (len == buf.len) break;
        }
        writeAll(1, "\x1b_Ga=d,d=i,i=31,q=2\x1b\\");
        if (std.mem.indexOf(u8, buf[0..len], "_Gi=31;OK") != null) return .kitty;
        const is_kitty = std.mem.indexOf(u8, term_env, "kitty") != null or
            std.mem.indexOf(u8, term_env, "ghostty") != null;
        if (len == 0 and is_kitty) return .kitty;
        return .blocks;
    }
};

pub fn writeAll(fd: i32, bytes: []const u8) void {
    var at: usize = 0;
    while (at < bytes.len) {
        const rc = std.os.linux.write(fd, bytes[at..].ptr, bytes.len - at);
        const err = std.os.linux.errno(rc);
        if (err == .SUCCESS) at += rc else if (err != .INTR and err != .AGAIN) return;
    }
}
