// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const proto = @import("protocol.zig");
const cfg = @import("config.zig");
const ju = @import("json_util.zig");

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

    /// Fetches all pages of `list_media` over this already-open connection and returns a single JSON response.
    /// Zero-overhead fast path: when `total <= items.len` (single page), returns page 0's raw buffer untouched.
    pub fn fetchMergedMediaJson(self: *Client, gpa: std.mem.Allocator, req_page_size: u32) ![]u8 {
        var p0_buf: [64]u8 = undefined;
        const p0_params = std.fmt.bufPrint(&p0_buf, "{{\"page\":0,\"page_size\":{d}}}", .{@max(1, req_page_size)}) catch "{\"page\":0,\"page_size\":500}";
        const raw0 = try self.requestRaw(gpa, .list_media, p0_params);
        errdefer gpa.free(raw0);

        var tmp_arena = std.heap.ArenaAllocator.init(gpa);
        defer tmp_arena.deinit();
        const aa = tmp_arena.allocator();
        const val0 = std.json.parseFromSliceLeaky(std.json.Value, aa, raw0, .{}) catch return raw0;
        const res0 = ju.getResultObj(val0) orelse return raw0;
        const items0 = res0.get("items") orelse return raw0;
        if (items0 != .array) return raw0;
        const total = ju.getU64(res0, "total");
        var collected: usize = items0.array.items.len;
        if (collected == 0 or collected >= total) return raw0;

        // Honor daemon-reported page_size (Rust v0.3.7 clamps to 200; Zig 0.4.0 clamps to 500)
        // so `page * eff_ps` never skips items across versions!
        const eff_ps = @max(@as(u64, 1), ju.getU64(res0, "page_size"));
        var out: std.Io.Writer.Allocating = .init(gpa);
        errdefer out.deinit();
        const w = &out.writer;
        try w.print(
            "{{\"v\":1,\"id\":\"merged\",\"ok\":true,\"result\":{{\"page\":0,\"page_size\":{d},\"total\":{d},\"scan_id\":{d},\"scanning\":{},\"truncated\":false,\"generated_unix_ms\":{d},\"items\":[",
            .{
                total,
                total,
                ju.getU64(res0, "scan_id"),
                ju.getBool(res0, "scanning"),
                ju.getU64(res0, "generated_unix_ms"),
            },
        );
        var wrote_any = false;
        if (extractJsonArrayInner(raw0, "\"items\"")) |inner0| {
            if (inner0.len > 0) {
                try w.writeAll(inner0);
                wrote_any = true;
            }
        }
        var page: usize = 1;
        while (collected < total and page < 40) : (page += 1) {
            var pb: [64]u8 = undefined;
            const pp = std.fmt.bufPrint(&pb, "{{\"page\":{d},\"page_size\":{d}}}", .{ page, eff_ps }) catch break;
            const raw_n = self.requestRaw(gpa, .list_media, pp) catch break;
            defer gpa.free(raw_n);
            const inner_n = extractJsonArrayInner(raw_n, "\"items\"") orelse break;
            if (inner_n.len == 0) break;
            if (wrote_any) try w.writeByte(',');
            try w.writeAll(inner_n);
            wrote_any = true;
            // Advance by daemon page size (or exact array count if last partial page).
            var page_arena = std.heap.ArenaAllocator.init(gpa);
            defer page_arena.deinit();
            const vn = std.json.parseFromSliceLeaky(std.json.Value, page_arena.allocator(), raw_n, .{}) catch break;
            const rn = ju.getResultObj(vn) orelse break;
            const arr_n = rn.get("items") orelse break;
            if (arr_n != .array or arr_n.array.items.len == 0) break;
            collected += arr_n.array.items.len;
        }
        try w.writeAll("]}}");
        gpa.free(raw0);
        return out.toOwnedSlice();
    }
};

/// Zero-copy slice extraction of the inner contents of `"key":[...]` (quote- & depth-aware).
pub fn extractJsonArrayInner(raw: []const u8, key_quoted: []const u8) ?[]const u8 {
    const kpos = std.mem.indexOf(u8, raw, key_quoted) orelse return null;
    var i = kpos + key_quoted.len;
    while (i < raw.len and raw[i] != '[') : (i += 1) {}
    if (i >= raw.len) return null;
    const start = i + 1;
    var depth: usize = 1;
    var in_str = false;
    var esc = false;
    i = start;
    while (i < raw.len) : (i += 1) {
        const ch = raw[i];
        if (in_str) {
            if (esc) esc = false else if (ch == '\\') esc = true else if (ch == '"') in_str = false;
            continue;
        }
        if (ch == '"') {
            in_str = true;
        } else if (ch == '[') {
            depth += 1;
        } else if (ch == ']') {
            depth -= 1;
            if (depth == 0) return std.mem.trim(u8, raw[start..i], " \t\r\n");
        }
    }
    return null;
}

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

fn peerCred(fd: i32) ?Ucred {
    var cred: Ucred = undefined;
    var len: linux.socklen_t = @sizeOf(Ucred);
    if (linux.errno(linux.getsockopt(fd, linux.SOL.SOCKET, linux.SO.PEERCRED, std.mem.asBytes(&cred), &len)) != .SUCCESS) {
        return null;
    }
    return cred;
}

pub fn peerUid(fd: i32) ?u32 {
    const cred = peerCred(fd) orelse return null;
    return cred.uid;
}

pub fn peerPid(fd: i32) ?i32 {
    const cred = peerCred(fd) orelse return null;
    return if (cred.pid > 0) cred.pid else null;
}

pub fn currentUid() u32 {
    return linux.geteuid();
}

test "extractJsonArrayInner handles strings with brackets" {
    const raw = "{\"ok\":true,\"result\":{\"items\":[{\"name\":\"a[1]\"},{\"name\":\"b\"}]}}";
    try std.testing.expectEqualStrings("{\"name\":\"a[1]\"},{\"name\":\"b\"}", extractJsonArrayInner(raw, "\"items\"").?);
}
