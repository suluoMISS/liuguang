// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const proto = @import("protocol.zig");
const cfg = @import("config.zig");

const TimeVal = extern struct { tv_sec: isize, tv_usec: isize };
const Ucred = extern struct { pid: i32, uid: u32, gid: u32 };

pub const Client = struct {
    fd: i32,
    next_id: u64 = 1,

    pub fn connect(socket_path: []const u8, timeout_ms: u32) !Client {
        var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
        _ = std.fmt.bufPrintSentinel(&addr.path, "{s}", .{socket_path}, 0) catch return error.PathTooLong;

        const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        if (linux.errno(rc) != .SUCCESS) return error.SocketCreate;
        const fd: i32 = @intCast(rc);
        errdefer _ = linux.close(fd);

        if (timeout_ms > 0) {
            const tv: TimeVal = .{
                .tv_sec = @intCast(timeout_ms / 1000),
                .tv_usec = @intCast((timeout_ms % 1000) * 1000),
            };
            _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.RCVTIMEO, std.mem.asBytes(&tv), @sizeOf(TimeVal));
            _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.SNDTIMEO, std.mem.asBytes(&tv), @sizeOf(TimeVal));
        }

        if (linux.errno(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un))) != .SUCCESS) {
            return error.ConnectFailed;
        }
        return .{ .fd = fd };
    }

    pub fn close(self: *Client) void {
        if (self.fd >= 0) {
            _ = linux.close(self.fd);
            self.fd = -1;
        }
    }

    pub fn requestRaw(
        self: *Client,
        gpa: std.mem.Allocator,
        method: proto.Method,
        params_json: []const u8,
    ) ![]u8 {
        var req: std.Io.Writer.Allocating = .init(gpa);
        defer req.deinit();
        const id = self.next_id;
        self.next_id += 1;
        try req.writer.print("{{\"v\":1,\"id\":\"r{d}\",\"method\":", .{id});
        try cfg.writeJsonStr(&req.writer, method.wireName());
        try req.writer.writeAll(",\"params\":");
        try req.writer.writeAll(params_json);
        try req.writer.writeAll("}\n");

        try writeAll(self.fd, req.written());
        return readLineAlloc(self.fd, gpa, proto.MAX_MESSAGE_BYTES);
    }

    pub fn readLine(self: *Client, gpa: std.mem.Allocator) ![]u8 {
        return readLineAlloc(self.fd, gpa, proto.MAX_MESSAGE_BYTES);
    }
};

pub fn writeAll(fd: i32, bytes: []const u8) !void {
    var off: usize = 0;
    while (off < bytes.len) {
        const n = linux.write(fd, bytes[off..].ptr, bytes.len - off);
        const e = linux.errno(n);
        if (e == .INTR) continue;
        if (e != .SUCCESS or n == 0) return error.WriteFailed;
        off += n;
    }
}

pub fn readLineAlloc(fd: i32, gpa: std.mem.Allocator, max_bytes: usize) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var chunk: [4096]u8 = undefined;
    while (true) {
        const n = linux.recvfrom(fd, &chunk, chunk.len, linux.MSG.PEEK, null, null);
        const e = linux.errno(n);
        if (e == .INTR) continue;
        if (e != .SUCCESS) return error.ReadFailed;
        if (n == 0) {
            if (out.items.len > 0) return out.toOwnedSlice(gpa);
            return error.Closed;
        }
        const nl = std.mem.indexOfScalar(u8, chunk[0..n], '\n');
        const take = if (nl) |idx| idx + 1 else n;
        if (out.items.len + take > max_bytes) return error.MessageTooLarge;
        try out.ensureUnusedCapacity(gpa, take);
        const dst = out.unusedCapacitySlice()[0..take];
        const got = linux.recvfrom(fd, dst.ptr, take, 0, null, null);
        if (linux.errno(got) != .SUCCESS or got == 0) return error.ReadFailed;
        out.items.len += got;
        if (nl != null) {
            if (out.items.len > 0 and out.items[out.items.len - 1] == '\n') {
                _ = out.pop();
            }
            return out.toOwnedSlice(gpa);
        }
    }
}

pub fn peerUid(fd: i32) ?u32 {
    var cred: Ucred = undefined;
    var len: linux.socklen_t = @sizeOf(Ucred);
    if (linux.errno(linux.getsockopt(fd, linux.SOL.SOCKET, linux.SO.PEERCRED, std.mem.asBytes(&cred), &len)) != .SUCCESS) {
        return null;
    }
    return cred.uid;
}

pub fn currentUid() u32 {
    return linux.geteuid();
}
