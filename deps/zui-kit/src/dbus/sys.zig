// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const loop = @import("loop");
const linux = std.os.linux;

pub const Fd = linux.fd_t;
pub const Errno = linux.E;

pub fn Result(comptime T: type) type {
    return union(enum) { ok: T, fail: Errno };
}

fn result(rc: usize) Result(usize) {
    return switch (linux.errno(rc)) {
        .SUCCESS => .{ .ok = rc },
        else => |e| .{ .fail = e },
    };
}

pub const Place = union(enum) {
    path: []const u8,
    abstract: []const u8,
};

pub fn openSocket() Result(Fd) {
    const flags = linux.SOCK.STREAM | linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC;
    return switch (result(linux.socket(linux.AF.UNIX, flags, 0))) {
        .ok => |fd| .{ .ok = @intCast(fd) },
        .fail => |e| .{ .fail = e },
    };
}

pub fn connect(fd: Fd, place: Place) Errno {
    var address: linux.sockaddr.un = .{ .path = @splat(0) };
    const name, const offset: usize = switch (place) {
        .path => |p| if (std.mem.findScalar(u8, p, 0) != null) return .INVAL else .{ p, 0 },
        .abstract => |a| .{ a, 1 },
    };
    if (name.len > address.path.len - 1) return .NAMETOOLONG;
    @memcpy(address.path[offset..][0..name.len], name);
    const used = offset + name.len + @intFromBool(place == .path);
    const len: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + used);
    return linux.errno(linux.connect(fd, &address, len));
}

pub fn socketError(fd: Fd) Errno {
    var value: i32 = 0;
    var len: linux.socklen_t = @sizeOf(i32);
    const rc = linux.getsockopt(fd, linux.SOL.SOCKET, linux.SO.ERROR, @ptrCast(&value), &len);
    return switch (linux.errno(rc)) {
        .SUCCESS => @fromBackingInt(@intCast(value)),
        else => |e| e,
    };
}

pub fn read(fd: Fd, buffer: []u8) Result(usize) {
    while (true) switch (result(linux.read(fd, buffer.ptr, buffer.len))) {
        .fail => |e| if (e != .INTR) return .{ .fail = e },
        .ok => |n| return .{ .ok = n },
    };
}

pub fn send(fd: Fd, bytes: []const u8) Result(usize) {
    while (true) switch (result(
        linux.sendto(fd, bytes.ptr, bytes.len, linux.MSG.NOSIGNAL, null, 0),
    )) {
        .fail => |e| if (e != .INTR) return .{ .fail = e },
        .ok => |n| return .{ .ok = n },
    };
}

pub fn effectiveUid() u32 {
    return linux.geteuid();
}

pub fn exists(path: [:0]const u8) bool {
    return linux.errno(linux.faccessat(linux.AT.FDCWD, path, linux.F_OK, 0)) == .SUCCESS;
}

pub fn errorName(errno: Errno) []const u8 {
    return switch (errno) {
        .NOENT => "FileNotFound",
        .CONNREFUSED => "ConnectionRefused",
        .ACCES => "AccessDenied",
        .PERM => "PermissionDenied",
        .NAMETOOLONG => "NameTooLong",
        .NOTDIR => "NotDir",
        .CONNRESET => "ConnectionResetByPeer",
        .PIPE => "BrokenPipe",
        .AGAIN => "WouldBlock",
        .TIMEDOUT => "ConnectionTimedOut",
        .NOTSOCK => "FileDescriptorNotASocket",
        .PROTOTYPE => "ProtocolNotSupported",
        .ADDRNOTAVAIL => "AddressUnavailable",
        .NOMEM, .NOBUFS => "SystemResources",
        .LOOP => "SymLinkLoop",
        else => "Unexpected",
    };
}

const testing = std.testing;

test "connect to a missing path and a long name" {
    const fd = switch (openSocket()) {
        .ok => |fd| fd,
        .fail => return error.SkipZigTest,
    };
    defer loop.closeFd(fd);
    try testing.expectEqual(Errno.NOENT, connect(fd, .{ .path = "/nonexistent/zui-dbus-test" }));
    try testing.expectEqual(
        Errno.NAMETOOLONG,
        connect(fd, .{ .path = &@as([108]u8, @splat('x')) }),
    );
    try testing.expectEqual(Errno.INVAL, connect(fd, .{ .path = "/run/bus\x00x" }));
    try testing.expectEqualStrings("ConnectionRefused", errorName(.CONNREFUSED));
    try testing.expect(exists("/"));
    try testing.expect(!exists("/nonexistent/zui-dbus-test"));
}
