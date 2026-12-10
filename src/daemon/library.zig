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
pub const PrevCacheEntry = struct {
    path: []const u8,
    mtime: i64,
    size: u64,
    probe: media.ProbeInfo,
    compat: []const u8,
};

pub const MAX_SCAN_DEPTH: u8 = 8;
pub const MAX_SCAN_ENTRIES: usize = 20_000;
pub const SCAN_TIMEOUT_NS: u64 = 30 * std.time.ns_per_s;

pub const ScanSpec = struct {
    arena: std.heap.ArenaAllocator,
    sources: std.ArrayList(cfg.SourceEntry) = .empty,
    removed_sources: std.ArrayList([]const u8) = .empty,
    hidden_media: std.ArrayList([]const u8) = .empty,
    allowed_extensions: std.ArrayList([]const u8) = .empty,
    prev_entries: std.ArrayList(PrevCacheEntry) = .empty,
    preserved_items: std.ArrayList(MediaEntry) = .empty,
    only_source_id: []const u8 = "",
    max_file_bytes: u64 = 0,
    va_caps: vaapi.VaCaps = .{},
    next_scan_id: u64 = 1,

    pub fn build(
        gpa: std.mem.Allocator,
        config: *const cfg.Config,
        va_caps: vaapi.VaCaps,
        removed_sources: []const []const u8,
        hidden_media: []const []const u8,
        prev_lib: *const Library,
    ) !ScanSpec {
        return buildForSource(gpa, config, va_caps, removed_sources, hidden_media, prev_lib, "");
    }

    pub fn buildForSource(
        gpa: std.mem.Allocator,
        config: *const cfg.Config,
        va_caps: vaapi.VaCaps,
        removed_sources: []const []const u8,
        hidden_media: []const []const u8,
        prev_lib: *const Library,
        only_source_id: []const u8,
    ) !ScanSpec {
        var spec: ScanSpec = .{
            .arena = .init(gpa),
            .max_file_bytes = config.max_file_bytes,
            .va_caps = va_caps,
            .next_scan_id = prev_lib.scan_id + 1,
        };
        errdefer spec.deinit(gpa);
        const aa = spec.arena.allocator();
        if (only_source_id.len > 0) spec.only_source_id = try pg.fmtInto(aa, "{s}", .{only_source_id});
        var merged = try config.mergedSources(gpa);
        defer merged.deinit(gpa);
        var target_path: []const u8 = "";
        for (merged.items()) |s| {
            if (only_source_id.len > 0) {
                if (!std.mem.eql(u8, s.id, only_source_id) and !std.mem.eql(u8, s.path, only_source_id)) continue;
                target_path = s.path;
            }
            try spec.sources.append(gpa, .{
                .id = try pg.fmtInto(aa, "{s}", .{s.id}),
                .path = try pg.fmtInto(aa, "{s}", .{s.path}),
                .kind = try pg.fmtInto(aa, "{s}", .{s.kind}),
                .recursive = s.recursive,
            });
        }
        for (removed_sources) |rm| try spec.removed_sources.append(gpa, try pg.fmtInto(aa, "{s}", .{rm}));
        for (hidden_media) |hm| try spec.hidden_media.append(gpa, try pg.fmtInto(aa, "{s}", .{hm}));
        for (config.allowed_extensions.items) |ae| try spec.allowed_extensions.append(gpa, try pg.fmtInto(aa, "{s}", .{ae}));
        for (prev_lib.items.items) |it| {
            const p_copy = try pg.fmtInto(aa, "{s}", .{it.path});
            try spec.prev_entries.append(gpa, .{
                .path = p_copy,
                .mtime = it.modified_unix,
                .size = it.size_bytes,
                .probe = it.probe,
                .compat = it.compat,
            });
            if (only_source_id.len > 0 and !std.mem.eql(u8, it.source_id, only_source_id) and
                (target_path.len == 0 or !std.mem.eql(u8, it.source_id, target_path)))
            {
                const sid_copy = try pg.fmtInto(aa, "{s}", .{it.source_id});
                try spec.preserved_items.append(gpa, .{
                    .id = p_copy,
                    .source_id = sid_copy,
                    .name = std.fs.path.basename(p_copy),
                    .path = p_copy,
                    .kind = it.kind,
                    .size_bytes = it.size_bytes,
                    .modified_unix = it.modified_unix,
                    .probe = it.probe,
                    .compat = it.compat,
                });
            }
        }
        return spec;
    }

    pub fn deinit(self: *ScanSpec, gpa: std.mem.Allocator) void {
        self.sources.deinit(gpa);
        self.removed_sources.deinit(gpa);
        self.hidden_media.deinit(gpa);
        self.allowed_extensions.deinit(gpa);
        self.prev_entries.deinit(gpa);
        self.preserved_items.deinit(gpa);
        self.arena.deinit();
    }
};

pub fn buildScannedLibrary(gpa: std.mem.Allocator, spec: *const ScanSpec) !Library {
    var lib: Library = .{ .arena = .init(gpa) };
    errdefer lib.deinit(gpa);
    const PrevVal = struct { mtime: i64, size: u64, probe: media.ProbeInfo, compat: []const u8 };
    var prev = std.StringHashMap(PrevVal).init(gpa);
    defer prev.deinit();
    for (spec.prev_entries.items) |pe| {
        prev.put(pe.path, .{ .mtime = pe.mtime, .size = pe.size, .probe = pe.probe, .compat = pe.compat }) catch {};
    }
    var seen_paths = std.StringHashMap(void).init(gpa);
    defer seen_paths.deinit();
    const arena = lib.ensureArena(gpa);
    const deadline_ns = core.loop.monoNs() + SCAN_TIMEOUT_NS;
    for (spec.preserved_items.items) |pit| {
        if (lib.items.items.len >= MAX_SCAN_ENTRIES) {
            lib.truncated = true;
            break;
        }
        const stored_path = try pg.fmtInto(arena, "{s}", .{pit.path});
        const stored_sid = try pg.fmtInto(arena, "{s}", .{pit.source_id});
        try seen_paths.put(stored_path, {});
        try lib.items.append(gpa, .{
            .id = stored_path,
            .source_id = stored_sid,
            .name = std.fs.path.basename(stored_path),
            .path = stored_path,
            .kind = pit.kind,
            .size_bytes = pit.size_bytes,
            .modified_unix = pit.modified_unix,
            .probe = pit.probe,
            .compat = pit.compat,
        });
    }
    for (spec.sources.items) |src| {
        var masked = false;
        for (spec.removed_sources.items) |rm| {
            if (std.mem.eql(u8, rm, src.path) or std.mem.eql(u8, rm, src.id)) {
                masked = true;
                break;
            }
        }
        if (masked) continue;
        var root_cbuf: [4096]u8 = undefined;
        const root_canon_tmp = pg.canonicalizeBuf(&root_cbuf, src.path) catch src.path;
        const root_canon = try pg.fmtInto(arena, "{s}", .{root_canon_tmp});
        const stable_src = try pg.fmtInto(arena, "{s}", .{src.path});
        try lib.scanDirCore(
            gpa,
            arena,
            stable_src,
            root_canon,
            src.path,
            src.kind,
            src.recursive,
            spec.max_file_bytes,
            spec.allowed_extensions.items,
            spec.hidden_media.items,
            spec.va_caps,
            &seen_paths,
            &prev,
            0,
            deadline_ns,
        );
    }
    std.mem.sort(MediaEntry, lib.items.items, {}, struct {
        fn lessThan(_: void, a: MediaEntry, b: MediaEntry) bool {
            return std.ascii.lessThanIgnoreCase(a.name, b.name);
        }
    }.lessThan);
    lib.scan_id = spec.next_scan_id;
    lib.generated_unix_ms = core.loop.unixMs();
    return lib;
}

pub const Library = struct {
    arena: ?std.heap.ArenaAllocator = null,
    items: std.ArrayList(MediaEntry) = .empty,
    scan_id: u64 = 0,
    generated_unix_ms: i64 = 0,
    truncated: bool = false,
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
    pub fn scanAll(self: *Library, gpa: std.mem.Allocator, config: *const cfg.Config, va_caps: vaapi.VaCaps) !void {
        return self.scanAllFiltered(gpa, config, va_caps, &.{}, &.{});
    }
    pub fn scanAllFiltered(
        self: *Library,
        gpa: std.mem.Allocator,
        config: *const cfg.Config,
        va_caps: vaapi.VaCaps,
        removed_sources: []const []const u8,
        hidden_media: []const []const u8,
    ) !void {
        var spec = try ScanSpec.build(gpa, config, va_caps, removed_sources, hidden_media, self);
        defer spec.deinit(gpa);
        const next_lib = try buildScannedLibrary(gpa, &spec);
        self.deinit(gpa);
        self.* = next_lib;
    }
    pub fn removeBySource(self: *Library, sid: []const u8) void {
        var i: usize = 0;
        while (i < self.items.items.len) {
            if (std.mem.eql(u8, self.items.items[i].source_id, sid)) {
                _ = self.items.orderedRemove(i);
            } else i += 1;
        }
        self.scan_id += 1;
        self.generated_unix_ms = core.loop.unixMs();
    }
    pub fn scanOne(
        self: *Library,
        gpa: std.mem.Allocator,
        config: *const cfg.Config,
        va_caps: vaapi.VaCaps,
        source_id: []const u8,
        full: bool,
        hidden_media: []const []const u8,
    ) !bool {
        if (full or source_id.len == 0) {
            try self.scanAllFiltered(gpa, config, va_caps, &.{}, hidden_media);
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
            var root_cbuf: [4096]u8 = undefined;
            const root_canon_tmp = pg.canonicalizeBuf(&root_cbuf, src.path) catch src.path;
            const root_canon = try pg.fmtInto(arena, "{s}", .{root_canon_tmp});
            const stable_src = try pg.fmtInto(arena, "{s}", .{src.path});
            try self.scanDirCore(gpa, arena, stable_src, root_canon, src.path, src.kind, src.recursive, config.max_file_bytes, config.allowed_extensions.items, hidden_media, va_caps, &seen, null, 0, core.loop.monoNs() + SCAN_TIMEOUT_NS);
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
    fn scanDirCore(
        self: *Library,
        gpa: std.mem.Allocator,
        arena: std.mem.Allocator,
        source_id: []const u8,
        root_canon: []const u8,
        dir_path: []const u8,
        source_kind: []const u8,
        recursive: bool,
        max_file_bytes: u64,
        allowed_extensions: []const []const u8,
        hidden_media: []const []const u8,
        va_caps: vaapi.VaCaps,
        seen: *std.StringHashMap(void),
        prev: anytype,
        depth: u8,
        deadline_ns: u64,
    ) !void {
        if (depth > MAX_SCAN_DEPTH) return;
        if (self.items.items.len >= MAX_SCAN_ENTRIES or core.loop.monoNs() >= deadline_ns) {
            self.truncated = true;
            return;
        }
        var dz_buf: [4096]u8 = undefined;
        const z = pg.toZ(&dz_buf, dir_path) catch return;
        const dp = opendir(z.ptr) orelse return;
        defer _ = closedir(dp);
        const trimmed_dir = std.mem.trimEnd(u8, dir_path, "/");
        while (readdir(dp)) |ent| {
            if (self.items.items.len >= MAX_SCAN_ENTRIES or core.loop.monoNs() >= deadline_ns) {
                self.truncated = true;
                return;
            }
            const name_ptr: [*:0]const u8 = @ptrCast(&ent.d_name[0]);
            const name = std.mem.span(name_ptr);
            if (name.len == 0 or name[0] == '.') continue;
            var full_buf: [4096]u8 = undefined;
            const full_z = pg.fmtZ(&full_buf, "{s}/{s}", .{ trimmed_dir, name }) catch continue;
            const full_path: []const u8 = full_z;
            var st: linux.Statx = undefined;
            // AT.SYMLINK_NOFOLLOW: never follow symlinks outside allowed roots.
            if (linux.errno(linux.statx(linux.AT.FDCWD, full_z.ptr, linux.AT.SYMLINK_NOFOLLOW, .{ .TYPE = true, .SIZE = true, .MTIME = true }, &st)) != .SUCCESS) continue;
            const mode_type = st.mode & linux.S.IFMT;
            if (mode_type == linux.S.IFLNK) continue;
            if (mode_type == linux.S.IFDIR) {
                const pkg_kind: ?pg.MediaKind = if (pg.isThreePackage(full_path)) .three else if (pg.isWebPackage(full_path)) .web else null;
                if (pkg_kind != null and !std.mem.eql(u8, source_kind, "image")) {
                    var wbuf: [4096]u8 = undefined;
                    const wcanon = pg.canonicalizeBuf(&wbuf, full_path) catch full_path;
                    if (pg.isWithinRoot(wcanon, root_canon) and !seen.contains(wcanon)) {
                        var hidden_pkg = false;
                        for (hidden_media) |hm| {
                            if (std.mem.eql(u8, hm, wcanon)) {
                                hidden_pkg = true;
                                break;
                            }
                        }
                        if (!hidden_pkg) {
                            const stored = try pg.fmtInto(arena, "{s}", .{wcanon});
                            try seen.put(stored, {});
                            try self.items.append(gpa, .{
                                .id = stored,
                                .source_id = source_id,
                                .name = std.fs.path.basename(stored),
                                .path = stored,
                                .kind = pkg_kind.?,
                                .size_bytes = st.size,
                                .modified_unix = st.mtime.sec,
                                .probe = .{},
                                .compat = "playable",
                            });
                        }
                    }
                    continue;
                }
                if (recursive) try self.scanDirCore(gpa, arena, source_id, root_canon, full_path, source_kind, recursive, max_file_bytes, allowed_extensions, hidden_media, va_caps, seen, prev, depth + 1, deadline_ns);
                continue;
            }
            if (mode_type != linux.S.IFREG) continue;
            const sz: u64 = st.size;
            if (max_file_bytes > 0 and sz > max_file_bytes) continue;
            const kind = pg.classifyPath(full_path) orelse continue;
            if (allowed_extensions.len > 0) {
                const ext = std.mem.trimStart(u8, std.fs.path.extension(full_path), ".");
                var allowed = false;
                for (allowed_extensions) |ae| {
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
            if (!pg.isWithinRoot(canon_tmp, root_canon)) continue;
            if (seen.contains(canon_tmp)) continue;
            var is_hidden = false;
            for (hidden_media) |hm| {
                if (std.mem.eql(u8, hm, canon_tmp)) {
                    is_hidden = true;
                    break;
                }
            }
            if (is_hidden) continue;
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
                compat = classifyCompat(kind, pinfo, va_caps);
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
pub fn classifyCompat(kind: pg.MediaKind, p: media.ProbeInfo, va_caps: vaapi.VaCaps) []const u8 {
    _ = va_caps;
    if (kind == .image or kind == .web or kind == .three) return "playable";
    if (p.width == 0 or p.height == 0) return "unsupported";
    if (p.is_hdr) return "needs_conversion";
    const pf = p.pixFmtSlice();
    if (std.mem.indexOf(u8, pf, "422") != null or
        std.mem.indexOf(u8, pf, "444") != null or
        std.mem.startsWith(u8, pf, "gbr") or
        std.mem.startsWith(u8, pf, "rgb") or
        std.mem.startsWith(u8, pf, "bgr"))
    {
        return "needs_conversion";
    }
    const is_10bit = std.mem.indexOf(u8, pf, "10") != null or std.mem.indexOf(u8, pf, "12") != null;
    if (is_10bit) return "needs_conversion";
    if (p.width > 4096 and std.mem.eql(u8, p.codecSlice(), "h264")) return "needs_conversion";
    return "playable";
}

test "classifyCompat flags non-4:2:0 chroma subsampling as needs_conversion" {
    var p: media.ProbeInfo = .{ .width = 1920, .height = 1080 };
    p.codec_len = pg.copyToBuf(&p.codec, "h264");
    p.pix_fmt_len = pg.copyToBuf(&p.pix_fmt, "yuv444p");
    try std.testing.expectEqualStrings("needs_conversion", classifyCompat(.video, p, .{ .available = true, .h264 = true }));
    p.pix_fmt_len = pg.copyToBuf(&p.pix_fmt, "yuv422p");
    try std.testing.expectEqualStrings("needs_conversion", classifyCompat(.video, p, .{ .available = true, .h264 = true }));
    p.pix_fmt_len = pg.copyToBuf(&p.pix_fmt, "yuv420p");
    try std.testing.expectEqualStrings("playable", classifyCompat(.video, p, .{ .available = true, .h264 = true }));
}

test "classifyCompat flags 10-bit, 12-bit, HDR, and >4K H.264 as needs_conversion" {
    var p: media.ProbeInfo = .{ .width = 3840, .height = 2160 };
    p.codec_len = pg.copyToBuf(&p.codec, "hevc");
    p.pix_fmt_len = pg.copyToBuf(&p.pix_fmt, "yuv420p10le");
    try std.testing.expectEqualStrings("needs_conversion", classifyCompat(.video, p, .{ .available = true }));

    p.pix_fmt_len = pg.copyToBuf(&p.pix_fmt, "yuv420p12le");
    try std.testing.expectEqualStrings("needs_conversion", classifyCompat(.video, p, .{ .available = true }));

    p.pix_fmt_len = pg.copyToBuf(&p.pix_fmt, "yuv420p");
    p.is_hdr = true;
    try std.testing.expectEqualStrings("needs_conversion", classifyCompat(.video, p, .{ .available = true }));

    p.is_hdr = false;
    try std.testing.expectEqualStrings("playable", classifyCompat(.video, p, .{ .available = true }));

    p.codec_len = pg.copyToBuf(&p.codec, "h264");
    p.width = 7680;
    p.height = 4320;
    try std.testing.expectEqualStrings("needs_conversion", classifyCompat(.video, p, .{ .available = true }));
}

test "Library.scanAll skips symlinks via AT.SYMLINK_NOFOLLOW" {
    const H = struct {
        fn writeFile(p: [:0]const u8, data: []const u8) void {
            const rc = linux.open(p.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644);
            if (linux.errno(rc) != .SUCCESS) return;
            const fd: i32 = @intCast(rc);
            defer _ = linux.close(fd);
            _ = linux.write(fd, data.ptr, data.len);
        }
    };
    const gpa = std.testing.allocator;
    const pid = linux.getpid();
    var b_base: [128]u8 = undefined;
    var b_root: [160]u8 = undefined;
    var b_out: [160]u8 = undefined;
    var b_real: [192]u8 = undefined;
    var b_ext: [192]u8 = undefined;
    var b_link: [192]u8 = undefined;
    const base = try std.fmt.bufPrintSentinel(&b_base, "/tmp/lg-lib-test-{d}", .{pid}, 0);
    const root = try std.fmt.bufPrintSentinel(&b_root, "{s}/root", .{base}, 0);
    const out_dir = try std.fmt.bufPrintSentinel(&b_out, "{s}/outside", .{base}, 0);
    const real_png = try std.fmt.bufPrintSentinel(&b_real, "{s}/real.png", .{root}, 0);
    const ext_png = try std.fmt.bufPrintSentinel(&b_ext, "{s}/secret.png", .{out_dir}, 0);
    const link_png = try std.fmt.bufPrintSentinel(&b_link, "{s}/escape.png", .{root}, 0);

    _ = linux.mkdir(base.ptr, 0o755);
    _ = linux.mkdir(root.ptr, 0o755);
    _ = linux.mkdir(out_dir.ptr, 0o755);
    defer {
        _ = linux.unlink(link_png.ptr);
        _ = linux.unlink(real_png.ptr);
        _ = linux.unlink(ext_png.ptr);
        _ = linux.rmdir(root.ptr);
        _ = linux.rmdir(out_dir.ptr);
        _ = linux.rmdir(base.ptr);
    }

    const tiny_png = "\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00\x90wS\xde";
    H.writeFile(real_png, tiny_png);
    H.writeFile(ext_png, tiny_png);
    _ = linux.symlink(ext_png.ptr, link_png.ptr);

    var conf = try cfg.Config.initDefault(gpa);
    defer conf.deinit(gpa);
    try conf.sources.append(gpa, .{ .id = root, .path = root, .kind = "all", .recursive = true });

    var lib: Library = .{};
    defer lib.deinit(gpa);
    try lib.scanAll(gpa, &conf, .{});
    try std.testing.expectEqual(@as(usize, 1), lib.items.items.len);
    try std.testing.expectEqualStrings("real.png", lib.items.items[0].name);
}
