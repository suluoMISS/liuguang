// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const core = @import("core");
const cfg = core.config;
const pg = core.pathguard;
const media = @import("media.zig");
const vaapi = @import("vaapi.zig");
extern "c" fn opendir(name: [*:0]const u8) ?*anyopaque;
extern "c" fn readdir(dirp: *anyopaque) ?*Dirent;
extern "c" fn closedir(dirp: *anyopaque) c_int;
const Dirent = extern struct {
    d_ino: u64,
    d_off: i64,
    d_reclen: u16,
    d_type: u8,
    d_name: [256]u8,
};
pub const MediaEntry = struct {
    id: []const u8,
    source_id: []const u8,
    name: []const u8,
    path: []const u8,
    kind: pg.MediaKind,
    size_bytes: u64,
    modified_unix: i64,
    probe: media.ProbeInfo = .{},
    compat: []const u8 = "playable",
};
pub const Library = struct {
    arena: ?std.heap.ArenaAllocator = null,
    items: std.ArrayList(MediaEntry) = .empty,
    scan_id: u64 = 0,
    generated_unix_ms: i64 = 0,
    pub fn deinit(self: *Library, gpa: std.mem.Allocator) void {
        self.items.deinit(gpa);
        if (self.arena) |*a| a.deinit();
        self.arena = null;
    }
    pub fn clear(self: *Library) void {
        self.items.clearRetainingCapacity();
        if (self.arena) |*a| a.deinit();
        self.arena = null;
    }
    fn ensureArena(self: *Library, gpa: std.mem.Allocator) std.mem.Allocator {
        if (self.arena == null) self.arena = .init(gpa);
        return self.arena.?.allocator();
    }
    pub fn scanAll(self: *Library, gpa: std.mem.Allocator, config: *const cfg.Config, va: *const vaapi.VaRuntime) !void {
        return self.scanAllFiltered(gpa, config, va, &.{});
    }
    pub fn scanAllFiltered(
        self: *Library,
        gpa: std.mem.Allocator,
        config: *const cfg.Config,
        va: *const vaapi.VaRuntime,
        removed_sources: []const []const u8,
    ) !void {
        const PrevVal = struct { mtime: i64, size: u64, probe: media.ProbeInfo, compat: []const u8 };
        var old_arena = self.arena;
        defer if (old_arena) |*a| a.deinit();
        self.arena = .init(gpa);
        var prev = std.StringHashMap(PrevVal).init(gpa);
        defer prev.deinit();
        for (self.items.items) |it| {
            prev.put(it.path, .{ .mtime = it.modified_unix, .size = it.size_bytes, .probe = it.probe, .compat = it.compat }) catch {};
        }
        self.items.clearRetainingCapacity();
        var sources = try config.mergedSources(gpa);
        defer sources.deinit(gpa);
        var seen_paths = std.StringHashMap(void).init(gpa);
        defer seen_paths.deinit();
        const arena = self.ensureArena(gpa);
        for (sources.items()) |src| {
            var masked = false;
            for (removed_sources) |rm| {
                if (std.mem.eql(u8, rm, src.path) or std.mem.eql(u8, rm, src.id)) {
                    masked = true;
                    break;
                }
            }
            if (masked) continue;
            const stable_src = try pg.fmtInto(arena, "{s}", .{src.path});
            try self.scanDir(gpa, arena, stable_src, src.path, src.kind, src.recursive, config, va, &seen_paths, &prev, 0);
        }
        std.mem.sort(MediaEntry, self.items.items, {}, struct {
            fn lessThan(_: void, a: MediaEntry, b: MediaEntry) bool {
                return std.ascii.lessThanIgnoreCase(a.name, b.name);
            }
        }.lessThan);
        self.scan_id += 1;
        self.generated_unix_ms = core.loop.unixMs();
    }
    pub fn scanOne(
        self: *Library,
        gpa: std.mem.Allocator,
        config: *const cfg.Config,
        va: *const vaapi.VaRuntime,
        source_id: []const u8,
        full: bool,
    ) !bool {
        if (full or source_id.len == 0) {
            try self.scanAll(gpa, config, va);
            return true;
        }
        var sources = try config.mergedSources(gpa);
        defer sources.deinit(gpa);
        const arena = self.ensureArena(gpa);
        for (sources.items()) |src| {
            if (!std.mem.eql(u8, src.id, source_id) and !std.mem.eql(u8, src.path, source_id)) continue;
            var i: usize = 0;
            while (i < self.items.items.len) {
                if (std.mem.eql(u8, self.items.items[i].source_id, src.path) or std.mem.eql(u8, self.items.items[i].source_id, src.id)) {
                    _ = self.items.orderedRemove(i);
                } else i += 1;
            }
            var seen = std.StringHashMap(void).init(gpa);
            defer seen.deinit();
            for (self.items.items) |it| try seen.put(it.id, {});
            const stable_src = try pg.fmtInto(arena, "{s}", .{src.path});
            try self.scanDir(gpa, arena, stable_src, src.path, src.kind, src.recursive, config, va, &seen, null, 0);
            self.scan_id += 1;
            self.generated_unix_ms = core.loop.unixMs();
            return true;
        }
        return false;
    }
    pub fn removeById(self: *Library, _: std.mem.Allocator, id: []const u8) bool {
        for (self.items.items, 0..) |*it, idx| {
            if (std.mem.eql(u8, it.id, id) or std.mem.eql(u8, it.path, id)) {
                _ = self.items.orderedRemove(idx);
                return true;
            }
        }
        return false;
    }
    pub fn findById(self: *const Library, id: []const u8) ?*const MediaEntry {
        for (self.items.items) |*it| {
            if (std.mem.eql(u8, it.id, id) or std.mem.eql(u8, it.path, id)) return it;
        }
        return null;
    }
    fn scanDir(
        self: *Library,
        gpa: std.mem.Allocator,
        arena: std.mem.Allocator,
        source_id: []const u8,
        dir_path: []const u8,
        source_kind: []const u8,
        recursive: bool,
        config: *const cfg.Config,
        va: *const vaapi.VaRuntime,
        seen: *std.StringHashMap(void),
        prev: anytype,
        depth: u8,
    ) !void {
        if (depth > 16) return;
        var dz_buf: [4096]u8 = undefined;
        const z = pg.toZ(&dz_buf, dir_path) catch return;
        const dp = opendir(z.ptr) orelse return;
        defer _ = closedir(dp);
        const trimmed_dir = std.mem.trimEnd(u8, dir_path, "/");
        while (readdir(dp)) |ent| {
            const name_ptr: [*:0]const u8 = @ptrCast(&ent.d_name[0]);
            const name = std.mem.span(name_ptr);
            if (name.len == 0 or name[0] == '.') continue;
            var full_buf: [4096]u8 = undefined;
            const full_z = pg.fmtZ(&full_buf, "{s}/{s}", .{ trimmed_dir, name }) catch continue;
            const full_path: []const u8 = full_z;
            var st: linux.Statx = undefined;
            if (linux.errno(linux.statx(linux.AT.FDCWD, full_z.ptr, 0, .{ .TYPE = true, .SIZE = true, .MTIME = true }, &st)) != .SUCCESS) continue;
            const mode_type = st.mode & linux.S.IFMT;
            if (mode_type == linux.S.IFDIR) {
                if (recursive) try self.scanDir(gpa, arena, source_id, full_path, source_kind, recursive, config, va, seen, prev, depth + 1);
                continue;
            }
            if (mode_type != linux.S.IFREG) continue;
            const sz: u64 = st.size;
            if (config.max_file_bytes > 0 and sz > config.max_file_bytes) continue;
            const kind = pg.classifyPath(full_path) orelse continue;
            if (config.allowed_extensions.items.len > 0) {
                const ext = std.mem.trimStart(u8, std.fs.path.extension(full_path), ".");
                var allowed = false;
                for (config.allowed_extensions.items) |ae| {
                    if (std.ascii.eqlIgnoreCase(std.mem.trimStart(u8, ae, "."), ext)) {
                        allowed = true;
                        break;
                    }
                }
                if (!allowed) continue;
            }
            if (std.mem.eql(u8, source_kind, "image") and kind != .image) continue;
            if (std.mem.eql(u8, source_kind, "video") and kind != .video) continue;
            var cbuf: [4096]u8 = undefined;
            const canon_tmp = pg.canonicalizeBuf(&cbuf, full_path) catch continue;
            if (seen.contains(canon_tmp)) continue;
            var pinfo: media.ProbeInfo = .{};
            var compat: []const u8 = "playable";
            var cached = false;
            if (@TypeOf(prev) != @TypeOf(null)) {
                if (prev.get(canon_tmp)) |hit| {
                    if (hit.mtime == st.mtime.sec and hit.size == sz) {
                        pinfo = hit.probe;
                        compat = hit.compat;
                        cached = true;
                    }
                }
            }
            if (!cached) {
                pinfo = media.probeFile(gpa, canon_tmp) catch media.ProbeInfo{};
                compat = classifyCompat(kind, pinfo, va);
            }
            const stored_path = try pg.fmtInto(arena, "{s}", .{canon_tmp});
            try seen.put(stored_path, {});
            try self.items.append(gpa, .{
                .id = stored_path,
                .source_id = source_id,
                .name = std.fs.path.basename(stored_path),
                .path = stored_path,
                .kind = kind,
                .size_bytes = sz,
                .modified_unix = st.mtime.sec,
                .probe = pinfo,
                .compat = compat,
            });
        }
    }
};
fn classifyCompat(kind: pg.MediaKind, p: media.ProbeInfo, va: *const vaapi.VaRuntime) []const u8 {
    if (kind == .image) return "playable";
    if (p.width == 0 or p.height == 0) return "unsupported";
    const pf = p.pixFmtSlice();
    const is_10bit = std.mem.indexOf(u8, pf, "10") != null or std.mem.indexOf(u8, pf, "12") != null;
    if (is_10bit and !va.caps.hevc10 and !va.caps.av1) return "needs_conversion";
    if (p.width > 4096 and std.mem.eql(u8, p.codecSlice(), "h264")) return "needs_conversion";
    return "playable";
}
