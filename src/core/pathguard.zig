// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;

extern "c" fn realpath(path: [*:0]const u8, resolved: ?[*]u8) ?[*:0]u8;

pub fn toZ(buf: []u8, s: []const u8) error{NameTooLong}![:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}", .{s}, 0) catch return error.NameTooLong;
}

pub fn fmtZ(buf: []u8, comptime fmt: []const u8, args: anytype) error{NameTooLong}![:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, fmt, args, 0) catch return error.NameTooLong;
}

pub fn fmtInto(alloc: std.mem.Allocator, comptime fmt: []const u8, args: anytype) ![]u8 {
    const len = std.fmt.count(fmt, args);
    const buf = try alloc.alloc(u8, len);
    return std.fmt.bufPrint(buf, fmt, args) catch unreachable;
}

pub fn copyToBuf(dst: []u8, src: []const u8) usize {
    const n = @min(dst.len, src.len);
    return if (std.fmt.bufPrint(dst[0..n], "{s}", .{src[0..n]})) |r| r.len else |_| 0;
}

pub const MediaKind = enum {
    image,
    video,
    web,
    three,

    pub fn wire(self: MediaKind) []const u8 {
        return switch (self) {
            .image => "image",
            .video => "video",
            .web => "web",
            .three => "three",
        };
    }
};

/// A web wallpaper package is a self-contained directory with an index.html
/// entry point (assets live next to it; the package defines itself).
pub fn isWebPackage(path: []const u8) bool {
    const trimmed = std.mem.trimEnd(u8, path, "/");
    if (trimmed.len == 0) return false;
    var buf: [4096]u8 = undefined;
    const z = fmtZ(&buf, "{s}/index.html", .{trimmed}) catch return false;
    return linux.errno(linux.access(z.ptr, 0)) == .SUCCESS;
}

/// A ThreeRT 3D wallpaper package is a directory with a bundled three.js
/// scene entry (transpiled scene.js; assets/ sits next to it).
pub fn isThreePackage(path: []const u8) bool {
    const trimmed = std.mem.trimEnd(u8, path, "/");
    if (trimmed.len == 0) return false;
    var buf: [4096]u8 = undefined;
    const z = fmtZ(&buf, "{s}/scene.js", .{trimmed}) catch return false;
    return linux.errno(linux.access(z.ptr, 0)) == .SUCCESS;
}

pub const image_exts = [_][]const u8{ "png", "jpg", "jpeg", "webp", "bmp", "gif" };
pub const video_exts = [_][]const u8{ "mp4", "mkv", "webm", "mov", "m4v", "avi" };

pub fn classifyPath(path: []const u8) ?MediaKind {
    const ext = std.fs.path.extension(path);
    if (ext.len <= 1) {
        if (isThreePackage(path)) return .three;
        if (isWebPackage(path)) return .web;
        return null;
    }
    const bare = ext[1..];
    for (image_exts) |e| {
        if (std.ascii.eqlIgnoreCase(bare, e)) return .image;
    }
    for (video_exts) |e| {
        if (std.ascii.eqlIgnoreCase(bare, e)) return .video;
    }
    if (isThreePackage(path)) return .three;
    if (isWebPackage(path)) return .web;
    return null;
}

pub fn canonicalizeBuf(buf: *[4096]u8, path: []const u8) ![]const u8 {
    var zbuf: [4096]u8 = undefined;
    const z = try toZ(&zbuf, path);
    const resolved = realpath(z.ptr, buf) orelse return error.PathNotFound;
    return std.mem.span(resolved);
}

pub fn isWithinRoot(canonical_path: []const u8, canonical_root: []const u8) bool {
    if (std.mem.eql(u8, canonical_root, "/")) return true;
    const root = std.mem.trimEnd(u8, canonical_root, "/");
    if (!std.mem.startsWith(u8, canonical_path, root)) return false;
    return canonical_path.len == root.len or canonical_path[root.len] == '/';
}

pub fn checkAllowedBuf(
    buf: *[4096]u8,
    path: []const u8,
    roots: []const []const u8,
    require_root: bool,
) ![]const u8 {
    const canon = try canonicalizeBuf(buf, path);
    if (isWithinRoot(canon, "/proc") or isWithinRoot(canon, "/sys") or isWithinRoot(canon, "/dev")) {
        return error.OutsideAllowedRoots;
    }
    if (roots.len == 0) {
        if (require_root) return error.OutsideAllowedRoots;
        return canon;
    }
    var rbuf: [4096]u8 = undefined;
    for (roots) |r| {
        const cr = canonicalizeBuf(&rbuf, r) catch continue;
        if (isWithinRoot(canon, cr)) return canon;
    }
    return error.OutsideAllowedRoots;
}

pub fn isDir(path: []const u8) bool {
    var zbuf: [4096]u8 = undefined;
    const z = toZ(&zbuf, path) catch return false;
    var stx: linux.Statx = undefined;
    if (linux.errno(linux.statx(linux.AT.FDCWD, z.ptr, 0, .{ .TYPE = true }, &stx)) != .SUCCESS) return false;
    return (stx.mode & linux.S.IFMT) == linux.S.IFDIR;
}

pub fn sha256Hex(input: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(input, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

pub fn ensureParentDir(path: []const u8) !void {
    const dir = std.fs.path.dirname(path) orelse return;
    try mkdirAll(dir);
}

pub fn mkdirAll(path: []const u8) !void {
    if (path.len == 0 or std.mem.eql(u8, path, "/")) return;
    var buf: [4096]u8 = undefined;
    const z = try toZ(&buf, path);
    var i: usize = 1;
    while (i <= z.len) : (i += 1) {
        if (i == z.len or buf[i] == '/') {
            const saved = buf[i];
            buf[i] = 0;
            const rc = linux.mkdir(@ptrCast(&buf[0]), 0o755);
            buf[i] = saved;
            const e = linux.errno(rc);
            if (e != .SUCCESS and e != .EXIST) return error.MkdirFailed;
        }
    }
}

pub fn readFileBuf(buf: []u8, path: []const u8) ![]const u8 {
    var zbuf: [4096]u8 = undefined;
    const z = try toZ(&zbuf, path);
    const rc = linux.open(z.ptr, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return error.FileNotFound;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var total: usize = 0;
    while (total < buf.len) {
        const n = linux.read(fd, buf[total..].ptr, buf.len - total);
        const e = linux.errno(n);
        if (e == .INTR) continue;
        if (e != .SUCCESS) return error.ReadFailed;
        if (n == 0) break;
        total += n;
    }
    return buf[0..total];
}

pub fn readFileAlloc(gpa: std.mem.Allocator, path: []const u8, max_bytes: usize) ![]u8 {
    var zbuf: [4096]u8 = undefined;
    const z = try toZ(&zbuf, path);
    const rc = linux.open(z.ptr, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return error.FileNotFound;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    while (true) {
        const remaining = max_bytes - out.items.len;
        const want: usize = @min(remaining + 1, 8192);
        try out.ensureUnusedCapacity(gpa, want);
        const dst = out.unusedCapacitySlice()[0..want];
        const n = linux.read(fd, dst.ptr, want);
        const e = linux.errno(n);
        if (e == .INTR) continue;
        if (e != .SUCCESS) return error.ReadFailed;
        if (n == 0) break;
        if (out.items.len + n > max_bytes) return error.FileTooBig;
        out.items.len += n;
    }
    return out.toOwnedSlice(gpa);
}

pub fn writeFileAtomic(_: std.mem.Allocator, path: []const u8, data: []const u8) !void {
    try ensureParentDir(path);
    var tmp_buf: [4096]u8 = undefined;
    const tmp_z = try fmtZ(&tmp_buf, "{s}.tmp.{d}", .{ path, linux.getpid() });
    var dst_buf: [4096]u8 = undefined;
    const dst_z = try toZ(&dst_buf, path);

    _ = linux.unlink(tmp_z.ptr);
    const rc = linux.open(tmp_z.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, 0o600);
    if (linux.errno(rc) != .SUCCESS) return error.WriteFailed;
    const fd: i32 = @intCast(rc);
    errdefer {
        _ = linux.close(fd);
        _ = linux.unlink(tmp_z.ptr);
    }
    var off: usize = 0;
    while (off < data.len) {
        const n = linux.write(fd, data[off..].ptr, data.len - off);
        const e = linux.errno(n);
        if (e == .INTR) continue;
        if (e != .SUCCESS) return error.WriteFailed;
        off += n;
    }
    _ = linux.fsync(fd);
    _ = linux.close(fd);
    if (linux.errno(linux.rename(tmp_z.ptr, dst_z.ptr)) != .SUCCESS) {
        _ = linux.unlink(tmp_z.ptr);
        return error.RenameFailed;
    }
}

test "classify all image and video formats" {
    try std.testing.expectEqual(MediaKind.image, classifyPath("/a/b.jpg").?);
    try std.testing.expectEqual(MediaKind.image, classifyPath("/a/b.WEBP").?);
    try std.testing.expectEqual(MediaKind.image, classifyPath("/a/b.png").?);
    try std.testing.expectEqual(MediaKind.video, classifyPath("/a/b.mp4").?);
    try std.testing.expectEqual(MediaKind.video, classifyPath("/a/b.mkv").?);
    try std.testing.expectEqual(@as(?MediaKind, null), classifyPath("/a/b.txt"));
    try std.testing.expect(isWithinRoot("/srv/wallpapers/a/1.mp4", "/srv/wallpapers"));
    try std.testing.expect(!isWithinRoot("/srv/wallpapers2/1.mp4", "/srv/wallpapers"));
}
