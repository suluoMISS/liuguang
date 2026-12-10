// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const pg = @import("pathguard.zig");
pub const MAX_ZOOM: f64 = 10.0;
pub const MIN_BRIGHTNESS: f64 = 0.1;
pub const MAX_BRIGHTNESS: f64 = 1.5;
pub const MAX_TRANSITION_DURATION_MS: u32 = 10_000;
pub const FitMode = enum {
    cover,
    contain,
    stretch,
    center,
    pub fn parse(s: []const u8) ?FitMode {
        inline for (.{ .{ "cover", .cover }, .{ "contain", .contain }, .{ "stretch", .stretch }, .{ "center", .center } }) |kv| {
            if (std.ascii.eqlIgnoreCase(s, kv[0])) return kv[1];
        }
        return null;
    }
    pub fn wire(self: FitMode) []const u8 {
        return @tagName(self);
    }
};
pub const Rotation = enum(u16) {
    r0 = 0,
    r90 = 90,
    r180 = 180,
    r270 = 270,
    pub fn parse(s: []const u8) ?Rotation {
        if (eql(s, "0") or eql(s, "0°")) return .r0;
        if (eql(s, "90") or eql(s, "90°")) return .r90;
        if (eql(s, "180") or eql(s, "180°")) return .r180;
        if (eql(s, "270") or eql(s, "270°")) return .r270;
        return null;
    }
    pub fn wire(self: Rotation) []const u8 {
        return switch (self) {
            .r0 => "0",
            .r90 => "90",
            .r180 => "180",
            .r270 => "270",
        };
    }
};
pub const SourceEntry = struct {
    id: []const u8,
    path: []const u8,
    kind: []const u8,
    recursive: bool = true,
};
pub const MergedSources = struct {
    arena: std.heap.ArenaAllocator,
    list: std.ArrayList(SourceEntry) = .empty,

    pub fn items(self: *const MergedSources) []const SourceEntry {
        return self.list.items;
    }

    pub fn deinit(self: *MergedSources, gpa: std.mem.Allocator) void {
        self.list.deinit(gpa);
        self.arena.deinit();
    }
};
pub const OutputTransform = struct {
    fit: FitMode = .cover,
    zoom: f64 = 1.0,
    offset_x: f64 = 0.0,
    offset_y: f64 = 0.0,
    rotation: Rotation = .r0,
    brightness: f64 = 1.0,
    paper_filter: PaperFilter = .none,
    filter_intensity: f64 = 1.0,
};

pub const PaperFilter = enum {
    none,
    xuan,
    cotton,
    grain,
    pub fn wire(self: PaperFilter) []const u8 {
        return switch (self) {
            .none => "none",
            .xuan => "xuan",
            .cotton => "cotton",
            .grain => "grain",
        };
    }
    pub fn parse(s: []const u8) ?PaperFilter {
        if (eql(s, "none")) return .none;
        if (eql(s, "xuan")) return .xuan;
        if (eql(s, "cotton")) return .cotton;
        if (eql(s, "grain")) return .grain;
        return null;
    }
};

/// Paper-grain filter coefficients, produced by `paperParamsFor` and consumed
/// by the VK compute shader (push constants) and the CPU image filter.
/// `intensity == 0` is the identity: every path must short-circuit on it.
pub const PaperParams = struct {
    tint_r: f32 = 1.0,
    tint_g: f32 = 1.0,
    tint_b: f32 = 1.0,
    intensity: f32 = 0.0,
    contrast: f32 = 1.0,
    desat: f32 = 0.0,
    diffusion: f32 = 0.0,
    vignette: f32 = 0.0,
    fiber_amp: f32 = 0.0,
    mottle_amp: f32 = 0.0,
    grain_amp: f32 = 0.0,
    lift: f32 = 0.0,
    fiber_aniso: f32 = 1.0,
};

pub fn paperParamsFor(f: PaperFilter, intensity: f64) PaperParams {
    const inten: f32 = @floatCast(std.math.clamp(intensity, 0.0, 1.0));
    return switch (f) {
        .none => .{},
        .xuan => .{
            .tint_r = 1.05,
            .tint_g = 1.00,
            .tint_b = 0.90,
            .intensity = inten,
            .contrast = 0.92,
            .desat = 0.08,
            .diffusion = 0.35,
            .vignette = 0.22,
            .fiber_amp = 0.10,
            .mottle_amp = 0.06,
            .grain_amp = 0.0,
            .lift = 0.18,
            .fiber_aniso = 6.0,
        },
        .cotton => .{
            .tint_r = 1.03,
            .tint_g = 1.00,
            .tint_b = 0.95,
            .intensity = inten,
            .contrast = 0.96,
            .desat = 0.04,
            .diffusion = 0.18,
            .vignette = 0.12,
            .fiber_amp = 0.045,
            .mottle_amp = 0.07,
            .grain_amp = 0.0,
            .lift = 0.10,
            .fiber_aniso = 1.0,
        },
        .grain => .{
            .tint_r = 1.0,
            .tint_g = 1.0,
            .tint_b = 1.0,
            .intensity = inten,
            .contrast = 1.04,
            .desat = 0.10,
            .diffusion = 0.05,
            .vignette = 0.0,
            .fiber_amp = 0.0,
            .mottle_amp = 0.0,
            .grain_amp = 0.14,
            .lift = 0.0,
            .fiber_aniso = 1.0,
        },
    };
}

pub fn takeOpt(argv: []const []const u8, idx: *usize, flag: []const u8) ??[]const u8 {
    const a = argv[idx.*];
    if (std.mem.eql(u8, a, flag)) {
        if (idx.* + 1 >= argv.len) return @as(?[]const u8, null);
        idx.* += 1;
        return @as(?[]const u8, argv[idx.*]);
    }
    if (std.mem.startsWith(u8, a, flag) and a.len > flag.len and a[flag.len] == '=') {
        return @as(?[]const u8, a[flag.len + 1 ..]);
    }
    return null;
}

pub const OutputConfig = struct {
    name: []const u8,
    fit: FitMode = .cover,
    zoom: f64 = 1.0,
    offset_x: f64 = 0.0,
    offset_y: f64 = 0.0,
    rotation: Rotation = .r0,
    brightness: f64 = 1.0,
    paper_filter: PaperFilter = .none,
    filter_intensity: f64 = 1.0,
    fallback_image: ?[]const u8 = null,
    media_directory: ?[]const u8 = null,
    interval_seconds: ?u64 = null,
    order: ?[]const u8 = null,
    pub fn toTransform(self: OutputConfig) OutputTransform {
        return .{
            .fit = self.fit,
            .zoom = self.zoom,
            .offset_x = self.offset_x,
            .offset_y = self.offset_y,
            .rotation = self.rotation,
            .brightness = self.brightness,
            .paper_filter = self.paper_filter,
            .filter_intensity = self.filter_intensity,
        };
    }
    pub fn deinit(_: *OutputConfig, _: std.mem.Allocator) void {}
};
pub const PlaylistConfig = struct {
    id: []const u8,
    name: []const u8,
    entries: std.ArrayList([]const u8) = .empty,
    order: []const u8,
    interval_seconds: u64 = 30,
    video_end: []const u8,
    avoid_repeat: bool = false,
    output: ?[]const u8 = null,
    pub fn deinit(self: *PlaylistConfig, gpa: std.mem.Allocator) void {
        self.entries.deinit(gpa);
    }
};
pub const Config = struct {
    arena: std.heap.ArenaAllocator,
    library_root: ?[]const u8 = null,
    image_dirs: std.ArrayList([]const u8) = .empty,
    video_dirs: std.ArrayList([]const u8) = .empty,
    recursive: bool = true,
    allowed_extensions: std.ArrayList([]const u8) = .empty,
    max_file_bytes: u64 = 2 * 1024 * 1024 * 1024,
    sources: std.ArrayList(SourceEntry) = .empty,
    display_backend: []const u8 = "auto",
    display_device: []const u8 = "auto",
    display_mode: []const u8 = "preferred",
    display_layer: []const u8 = "bottom",
    vsync: bool = true,
    hardware_decode: []const u8 = "auto",
    preferred_decoder: []const u8 = "auto",
    video_fps_limit: u32 = 0,
    mute: bool = true,
    refresh_matched_pacing: bool = false,
    web_enabled: bool = true,
    web_interactive: bool = false,
    threert_binary: []const u8 = "",
    threert_runtime: []const u8 = "",
    software_decode_fallback: bool = true,
    video_vaapi: []const u8 = "auto",
    video_dmabuf_rgb: []const u8 = "auto",
    allowed_roots: std.ArrayList([]const u8) = .empty,
    transcode: []const u8 = "auto",
    transcode_max_width: u32 = 0,
    transcode_crf_or_bitrate: []const u8 = "hevc_nvenc -b:v 20M",
    transcode_encoder: []const u8 = "auto",
    hdr_tonemap: []const u8 = "auto",
    hdr_peak_nits: u32 = 1000,
    hdr_reference_white_nits: u32 = 100,
    hdr_desaturation: f64 = 1.0,
    preload_next: bool = true,
    max_cache_mb: u32 = 128,
    frame_queue_size: u32 = 3,
    pause_when_display_off: bool = true,
    pause_on_fullscreen: bool = true,
    pause_on_maximized: bool = false,
    reduce_load_on_cpu_pressure: bool = true,
    pause_when_gpu_memory_above: u32 = 85,
    resume_when_gpu_memory_below: u32 = 75,
    detect_games: bool = true,
    game_processes: std.ArrayList([]const u8) = .empty,
    game_ignore_processes: std.ArrayList([]const u8) = .empty,
    pause_on_battery: bool = true,
    slideshow_enabled: bool = true,
    slideshow_directory: ?[]const u8 = null,
    slideshow_interval_seconds: u64 = 600,
    slideshow_order: []const u8 = "shuffle",
    slideshow_avoid_repeat: bool = true,
    transition_enabled: bool = true,
    transition_effect: []const u8 = "fade",
    transition_duration_ms: u32 = 350,
    transition_easing: []const u8 = "ease-in-out",
    transition_direction: []const u8 = "left",
    ipc_socket_path: ?[]const u8 = null,
    runtime_state_file: ?[]const u8 = null,
    outputs: std.ArrayList(OutputConfig) = .empty,
    playlists: std.ArrayList(PlaylistConfig) = .empty,

    pub fn initDefault(gpa: std.mem.Allocator) !Config {
        return .{ .arena = .init(gpa) };
    }

    pub fn intern(self: *Config, s: []const u8) ![]const u8 {
        if (s.len == 0) return "";
        return pg.fmtInto(self.arena.allocator(), "{s}", .{s});
    }

    pub fn internFmt(self: *Config, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return pg.fmtInto(self.arena.allocator(), fmt, args);
    }

    pub fn deinit(self: *Config, gpa: std.mem.Allocator) void {
        inline for (@typeInfo(Config).@"struct".field_names) |fname| {
            if (@FieldType(Config, fname) == std.ArrayList([]const u8)) {
                @field(self, fname).deinit(gpa);
            }
        }
        self.sources.deinit(gpa);
        self.outputs.deinit(gpa);
        for (self.playlists.items) |*p| p.deinit(gpa);
        self.playlists.deinit(gpa);
        self.arena.deinit();
    }
    pub fn findOutput(self: *const Config, name: []const u8) ?OutputConfig {
        for (self.outputs.items) |o| {
            if (std.mem.eql(u8, o.name, name)) return o;
        }
        return null;
    }
    pub fn upsertOutput(self: *Config, gpa: std.mem.Allocator, name: []const u8) !*OutputConfig {
        for (self.outputs.items) |*o| {
            if (std.mem.eql(u8, o.name, name)) return o;
        }
        try self.outputs.append(gpa, .{ .name = try self.intern(name) });
        return &self.outputs.items[self.outputs.items.len - 1];
    }
    /// Unified, deduplicated source list (fixes P0 Bug #7 where [[library.sources]] was dropped).
    pub fn mergedSources(self: *const Config, gpa: std.mem.Allocator) !MergedSources {
        var out: MergedSources = .{ .arena = .init(gpa) };
        errdefer out.deinit(gpa);
        const addIfNew = struct {
            fn f(
                a: std.mem.Allocator,
                arena: std.mem.Allocator,
                list: *std.ArrayList(SourceEntry),
                path: []const u8,
                kind: []const u8,
                rec: bool,
                explicit_id: ?[]const u8,
            ) !void {
                if (path.len == 0) return;
                for (list.items) |*ex| {
                    if (std.mem.eql(u8, ex.path, path)) {
                        if (!std.mem.eql(u8, ex.kind, kind)) ex.kind = "mixed";
                        return;
                    }
                }
                const id_str = explicit_id orelse try pg.fmtInto(arena, "src-{d}", .{list.items.len + 1});
                try list.append(a, .{
                    .id = id_str,
                    .path = path,
                    .kind = kind,
                    .recursive = rec,
                });
            }
        }.f;
        const arena = out.arena.allocator();
        for (self.sources.items) |s| {
            const p = try resolveRelDir(arena, self.library_root, s.path);
            try addIfNew(gpa, arena, &out.list, p, normSourceKind(s.kind), s.recursive, s.id);
        }
        for (self.image_dirs.items) |d| {
            const p = try resolveRelDir(arena, self.library_root, d);
            try addIfNew(gpa, arena, &out.list, p, "image", self.recursive, null);
        }
        for (self.video_dirs.items) |d| {
            const p = try resolveRelDir(arena, self.library_root, d);
            try addIfNew(gpa, arena, &out.list, p, "video", self.recursive, null);
        }
        if (self.slideshow_directory) |d| try addIfNew(gpa, arena, &out.list, d, "all", self.recursive, null);
        if (out.list.items.len == 0) {
            if (self.library_root) |r| try addIfNew(gpa, arena, &out.list, r, "all", self.recursive, null);
        }
        return out;
    }
    pub fn validate(self: *const Config) !void {
        if (self.transition_duration_ms > MAX_TRANSITION_DURATION_MS) return error.InvalidConfig;
        if (self.slideshow_interval_seconds == 0 or self.slideshow_interval_seconds > 31_536_000) return error.InvalidConfig;
        if (self.video_fps_limit > 240) return error.InvalidConfig;
        if (self.hdr_peak_nits < 100 or self.hdr_peak_nits > 10_000) return error.InvalidConfig;
        if (self.hdr_reference_white_nits < 50 or self.hdr_reference_white_nits > 500) return error.InvalidConfig;
        if (!std.math.isFinite(self.hdr_desaturation) or self.hdr_desaturation < 0.0 or self.hdr_desaturation > 2.0) return error.InvalidConfig;
        if (self.max_cache_mb == 0 or self.frame_queue_size == 0 or self.frame_queue_size > 16) return error.InvalidConfig;
        if (self.transcode_max_width != 0 and (self.transcode_max_width < 320 or self.transcode_max_width > 7680)) return error.InvalidConfig;
        if (self.pause_when_gpu_memory_above > 100 or self.resume_when_gpu_memory_below > 100) return error.InvalidConfig;
        if (self.pause_when_gpu_memory_above > 0 and self.pause_when_gpu_memory_above <= self.resume_when_gpu_memory_below) return error.InvalidConfig;
        if (!isOneOf(self.display_backend, &.{ "auto", "wayland", "drm", "mock" })) return error.InvalidConfig;
        if (!std.ascii.eqlIgnoreCase(self.display_device, "auto") and !std.mem.startsWith(u8, self.display_device, "/dev/dri/")) return error.InvalidConfig;
        if (!isValidDisplayMode(self.display_mode)) return error.InvalidConfig;
        if (!isOneOf(self.display_layer, &.{ "bottom", "background" })) return error.InvalidConfig;
        if (!isOneOf(self.hardware_decode, &.{ "auto", "required", "disabled", "off" })) return error.InvalidConfig;
        if (!isOneOf(self.preferred_decoder, &.{ "auto", "vulkan", "vaapi", "vaapi-force", "cuda", "nvdec", "software" })) return error.InvalidConfig;
        if (!isOneOf(self.video_vaapi, &.{ "auto", "on", "force", "off", "disabled" }) and !std.mem.startsWith(u8, self.video_vaapi, "/dev/dri/")) return error.InvalidConfig;
        if (!isOneOf(self.transcode, &.{ "auto", "gpu", "cpu", "off", "disabled" }) and !std.mem.startsWith(u8, self.transcode, "/")) return error.InvalidConfig;
        if (std.mem.trim(u8, self.transcode_crf_or_bitrate, " \t\r\n").len == 0) return error.InvalidConfig;
        if (!isOneOf(self.slideshow_order, &.{ "sequential", "shuffle", "random" })) return error.InvalidConfig;
        if (!isOneOf(self.hdr_tonemap, &.{ "auto", "hable", "mobius", "reinhard", "none", "off" })) return error.InvalidConfig;
        if (!isOneOf(self.transcode_encoder, &.{ "auto", "gpu", "cpu", "off" })) return error.InvalidConfig;
        if (!isOneOf(self.video_dmabuf_rgb, &.{ "auto", "always", "never", "on", "off" })) return error.InvalidConfig;
        if (!isOneOf(self.transition_effect, &.{ "none", "fade", "slide", "wipe", "circle", "random" })) return error.InvalidConfig;
        if (!isOneOf(self.transition_easing, &.{ "linear", "ease-in", "ease-out", "ease-in-out" })) return error.InvalidConfig;
        if (!isOneOf(self.transition_direction, &.{ "left", "right", "up", "down" })) return error.InvalidConfig;
        if (self.library_root) |r| if (!isValidAbsPath(r)) return error.InvalidConfig;
        if (self.slideshow_directory) |d| if (self.slideshow_enabled and !isValidAbsPath(d)) return error.InvalidConfig;
        if (self.ipc_socket_path) |p| if (p.len > 0 and !isValidAbsPath(p)) return error.InvalidConfig;
        if (self.runtime_state_file) |p| if (p.len > 0 and !isValidAbsPath(p)) return error.InvalidConfig;
        for (self.allowed_roots.items) |r| if (!isValidAbsPath(r)) return error.InvalidConfig;
        for (self.image_dirs.items) |d| if (!isValidMemberPath(d, self.library_root != null)) return error.InvalidConfig;
        for (self.video_dirs.items) |d| if (!isValidMemberPath(d, self.library_root != null)) return error.InvalidConfig;
        for (self.sources.items) |s| {
            if (!isValidMemberPath(s.path, self.library_root != null)) return error.InvalidConfig;
            if (!isOneOf(s.kind, &.{ "all", "image", "video" })) return error.InvalidConfig;
        }
        for (self.outputs.items) |o| {
            if (std.mem.trim(u8, o.name, " \t\r\n").len == 0) return error.InvalidConfig;
            if (!std.math.isFinite(o.zoom) or o.zoom <= 0.0 or o.zoom > MAX_ZOOM) return error.InvalidConfig;
            if (!std.math.isFinite(o.offset_x) or !std.math.isFinite(o.offset_y)) return error.InvalidConfig;
            if (!std.math.isFinite(o.brightness) or o.brightness < MIN_BRIGHTNESS or o.brightness > MAX_BRIGHTNESS) {
                return error.InvalidConfig;
            }
            if (!std.math.isFinite(o.filter_intensity) or o.filter_intensity < 0.0 or o.filter_intensity > 1.0) {
                return error.InvalidConfig;
            }
            if (o.interval_seconds) |iv| if (iv == 0 or iv > 31_536_000) return error.InvalidConfig;
            if (o.order) |ord| if (!isOneOf(ord, &.{ "sequential", "shuffle", "random" })) return error.InvalidConfig;
            if (o.fallback_image) |fb| if (fb.len > 0 and !isValidAbsPath(fb)) return error.InvalidConfig;
            if (o.media_directory) |md| if (md.len > 0 and !isValidAbsPath(md)) return error.InvalidConfig;
        }
        for (self.playlists.items, 0..) |pl, i| {
            if (std.mem.trim(u8, pl.id, " \t\r\n").len == 0) return error.InvalidConfig;
            for (self.playlists.items[0..i]) |prev| {
                if (eql(prev.id, pl.id)) return error.InvalidConfig;
            }
            if (!isOneOf(pl.order, &.{ "sequential", "random", "shuffle" })) return error.InvalidConfig;
            if (!isOneOf(pl.video_end, &.{ "next", "loop" })) return error.InvalidConfig;
            if (pl.interval_seconds == 0 or pl.interval_seconds > 86_400) return error.InvalidConfig;
            for (pl.entries.items) |ent| {
                if (std.mem.trim(u8, ent, " \t\r\n").len == 0) return error.InvalidConfig;
            }
        }
    }
    pub fn ensureUserSetup(gpa: std.mem.Allocator, env: *const std.process.Environ.Map, cfg_path: []const u8) !bool {
        const persona = @import("persona.zig").Persona.user;
        var wbuf: [4096]u8 = undefined;
        const wdir = try persona.mediaDirBuf(&wbuf, env);
        pg.mkdirAll(wdir) catch {};
        var cbuf: [4096]u8 = undefined;
        const cdir = try persona.cacheDirBuf(&cbuf, env);
        pg.mkdirAll(cdir) catch {};
        var sbuf: [4096]u8 = undefined;
        const spath = try persona.statePathBuf(&sbuf, env);
        pg.ensureParentDir(spath) catch {};
        var probe: [1]u8 = undefined;
        if (pg.readFileBuf(&probe, cfg_path)) |_| return false else |_| {}
        var def = try Config.initDefault(gpa);
        defer def.deinit(gpa);
        def.slideshow_directory = wdir;
        def.library_root = wdir;
        try def.image_dirs.append(gpa, wdir);
        try def.saveAtomic(gpa, cfg_path);
        return true;
    }
    pub fn loadFile(gpa: std.mem.Allocator, path: []const u8) !Config {
        const bytes = pg.readFileAlloc(gpa, path, 2 * 1024 * 1024) catch |err| switch (err) {
            error.FileNotFound => return Config.initDefault(gpa),
            else => return err,
        };
        defer gpa.free(bytes);
        return parseToml(gpa, bytes);
    }
    pub fn parseToml(gpa: std.mem.Allocator, src: []const u8) !Config {
        var cfg = try Config.initDefault(gpa);
        errdefer cfg.deinit(gpa);
        const arena = cfg.arena.allocator();
        const Section = enum {
            root,
            library,
            library_source,
            display,
            media,
            performance,
            slideshow,
            transition,
            ipc,
            runtime,
            output,
            playlist,
            unknown,
        };
        var sec: Section = .root;
        var cur_out_idx: usize = 0;
        const flat = try flattenMultilineArrays(arena, src);
        var lines = std.mem.splitScalar(u8, flat, '\n');
        while (lines.next()) |raw_line| {
            const line = stripTomlComment(raw_line);
            if (line.len == 0) continue;
            if (std.mem.startsWith(u8, line, "[[") and std.mem.endsWith(u8, line, "]]")) {
                const name = std.mem.trim(u8, line[2 .. line.len - 2], " \t");
                if (eql(name, "library.sources")) {
                    sec = .library_source;
                    try cfg.sources.append(gpa, .{
                        .id = try pg.fmtInto(arena, "src-{d}", .{cfg.sources.items.len + 1}),
                        .path = "",
                        .kind = "all",
                    });
                } else if (eql(name, "playlists")) {
                    sec = .playlist;
                    try cfg.playlists.append(gpa, .{
                        .id = try pg.fmtInto(arena, "pl-{d}", .{cfg.playlists.items.len + 1}),
                        .name = "未命名播放列表",
                        .order = "sequential",
                        .video_end = "next",
                    });
                } else sec = .unknown;
                continue;
            }
            if (line[0] == '[' and line[line.len - 1] == ']') {
                const name = std.mem.trim(u8, line[1 .. line.len - 1], " \t");
                if (std.mem.startsWith(u8, name, "outputs.")) {
                    const o = try cfg.upsertOutput(gpa, unquoteTrim(name["outputs.".len..]));
                    cur_out_idx = (@intFromPtr(o) - @intFromPtr(cfg.outputs.items.ptr)) / @sizeOf(OutputConfig);
                    sec = .output;
                } else sec = std.meta.stringToEnum(Section, name) orelse .unknown;
                continue;
            }
            const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
            const key = std.mem.trim(u8, line[0..eq], " \t");
            const val = std.mem.trim(u8, line[eq + 1 ..], " \t");
            switch (sec) {
                .library => {
                    if (eql(key, "sources")) {
                        if (!eql(std.mem.trim(u8, val, " \t"), "[]")) return error.InvalidConfig;
                    } else {
                        try applyScalarSec(gpa, arena, &cfg, .library, key, val);
                    }
                },
                .display => {
                    if (eql(key, "match_content_refresh")) {
                        _ = try parseBoolStrict(val);
                    } else {
                        try applyScalarSec(gpa, arena, &cfg, .display, key, val);
                    }
                },
                .media => try applyScalarSec(gpa, arena, &cfg, .media, key, val),
                .performance => try applyScalarSec(gpa, arena, &cfg, .performance, key, val),
                .slideshow => try applyScalarSec(gpa, arena, &cfg, .slideshow, key, val),
                .transition => try applyScalarSec(gpa, arena, &cfg, .transition, key, val),
                .ipc => try applyScalarSec(gpa, arena, &cfg, .ipc, key, val),
                .runtime => try applyScalarSec(gpa, arena, &cfg, .runtime, key, val),
                .library_source => {
                    const s = &cfg.sources.items[cfg.sources.items.len - 1];
                    if (eql(key, "id")) s.id = try unescapeToml(arena, val) else if (eql(key, "path")) s.path = try unescapeToml(arena, val) else if (eql(key, "kind")) s.kind = try unescapeToml(arena, val) else if (eql(key, "recursive")) s.recursive = try parseBoolStrict(val) else return error.InvalidConfig;
                },
                .output => {
                    const o = &cfg.outputs.items[cur_out_idx];
                    if (eql(key, "fit")) {
                        o.fit = FitMode.parse(unquoteTrim(val)) orelse return error.InvalidConfig;
                    } else if (eql(key, "zoom")) o.zoom = try parseFloatStrict(val) else if (eql(key, "offset_x")) o.offset_x = try parseFloatStrict(val) else if (eql(key, "offset_y")) o.offset_y = try parseFloatStrict(val) else if (eql(key, "rotation")) {
                        o.rotation = Rotation.parse(unquoteTrim(val)) orelse return error.InvalidConfig;
                    } else if (eql(key, "brightness")) o.brightness = try parseFloatStrict(val) else if (eql(key, "paper_filter")) o.paper_filter = PaperFilter.parse(unquoteTrim(val)) orelse return error.InvalidConfig else if (eql(key, "filter_intensity")) o.filter_intensity = try parseFloatStrict(val) else if (eql(key, "fallback_image")) o.fallback_image = try unescapeToml(arena, val) else if (eql(key, "media_directory")) o.media_directory = try unescapeToml(arena, val) else if (eql(key, "interval_seconds")) o.interval_seconds = try parseIntStrict(u64, val) else if (eql(key, "order")) o.order = try unescapeToml(arena, val) else return error.InvalidConfig;
                },
                .playlist => {
                    const p = &cfg.playlists.items[cfg.playlists.items.len - 1];
                    if (eql(key, "id")) p.id = try unescapeToml(arena, val) else if (eql(key, "name")) p.name = try unescapeToml(arena, val) else if (eql(key, "entries")) try parsePlaylistEntries(gpa, arena, &p.entries, val) else if (eql(key, "mode") or eql(key, "order")) p.order = try unescapeToml(arena, val) else if (eql(key, "interval_seconds")) p.interval_seconds = try parseIntStrict(u64, val) else if (eql(key, "on_video_end") or eql(key, "video_end")) p.video_end = try unescapeToml(arena, val) else if (eql(key, "no_repeat") or eql(key, "avoid_repeat")) p.avoid_repeat = try parseBoolStrict(val) else if (eql(key, "output")) p.output = try unescapeToml(arena, val) else return error.InvalidConfig;
                },
                .root, .unknown => return error.InvalidConfig,
            }
        }
        return cfg;
    }
    fn applyScalarSec(gpa: std.mem.Allocator, arena: std.mem.Allocator, cfg: *Config, comptime target_sec: ScalarSec, key: []const u8, val: []const u8) !void {
        inline for (scalar_specs) |sp| {
            if (comptime sp.sec == target_sec) {
                if (eql(key, sp.key)) {
                    const FT = @FieldType(Config, sp.fname);
                    const p = &@field(cfg, sp.fname);
                    if (FT == []const u8) p.* = try unescapeToml(arena, val) else if (FT == ?[]const u8) p.* = try unescapeToml(arena, val) else if (FT == bool) p.* = try parseBoolStrict(val) else if (FT == u32) p.* = try parseIntStrict(u32, val) else if (FT == u64) p.* = try parseIntStrict(u64, val) else if (FT == f64) p.* = try parseFloatStrict(val) else if (FT == std.ArrayList([]const u8)) try parseStrArray(gpa, arena, p, val);
                    return;
                }
            }
        }
        return error.InvalidConfig;
    }
    pub fn saveAtomic(self: *const Config, gpa: std.mem.Allocator, path: []const u8) !void {
        try self.validate();
        var buf: std.Io.Writer.Allocating = .init(gpa);
        defer buf.deinit();
        if (pg.readFileAlloc(gpa, path, 2 * 1024 * 1024)) |orig| {
            defer gpa.free(orig);
            const patched_ok = blk: {
                self.patchExistingToml(orig, &buf.writer) catch break :blk false;
                var chk = Config.parseToml(gpa, buf.written()) catch break :blk false;
                defer chk.deinit(gpa);
                chk.validate() catch break :blk false;
                break :blk true;
            };
            if (!patched_ok) {
                buf.clearRetainingCapacity();
                try self.serializeFullToml(&buf.writer);
            }
        } else |_| {
            try self.serializeFullToml(&buf.writer);
        }
        try pg.writeFileAtomic(gpa, path, buf.written());
    }

    const ScalarSec = enum { library, display, media, performance, slideshow, transition, ipc, runtime };
    const ScalarSpec = struct { sec: ScalarSec, key: []const u8, fname: []const u8 };
    const scalar_specs = [_]ScalarSpec{
        .{ .sec = .library, .key = "root", .fname = "library_root" },
        .{ .sec = .library, .key = "image_dirs", .fname = "image_dirs" },
        .{ .sec = .library, .key = "video_dirs", .fname = "video_dirs" },
        .{ .sec = .library, .key = "recursive", .fname = "recursive" },
        .{ .sec = .library, .key = "allowed_extensions", .fname = "allowed_extensions" },
        .{ .sec = .library, .key = "max_file_bytes", .fname = "max_file_bytes" },
        .{ .sec = .display, .key = "backend", .fname = "display_backend" },
        .{ .sec = .display, .key = "device", .fname = "display_device" },
        .{ .sec = .display, .key = "mode", .fname = "display_mode" },
        .{ .sec = .display, .key = "layer", .fname = "display_layer" },
        .{ .sec = .display, .key = "vsync", .fname = "vsync" },
        .{ .sec = .media, .key = "hardware_decode", .fname = "hardware_decode" },
        .{ .sec = .media, .key = "preferred_decoder", .fname = "preferred_decoder" },
        .{ .sec = .media, .key = "video_fps_limit", .fname = "video_fps_limit" },
        .{ .sec = .media, .key = "mute", .fname = "mute" },
        .{ .sec = .media, .key = "refresh_matched_pacing", .fname = "refresh_matched_pacing" },
        .{ .sec = .media, .key = "web_enabled", .fname = "web_enabled" },
        .{ .sec = .media, .key = "web_interactive", .fname = "web_interactive" },
        .{ .sec = .media, .key = "threert_binary", .fname = "threert_binary" },
        .{ .sec = .media, .key = "threert_runtime", .fname = "threert_runtime" },
        .{ .sec = .media, .key = "software_decode_fallback", .fname = "software_decode_fallback" },
        .{ .sec = .media, .key = "video_vaapi", .fname = "video_vaapi" },
        .{ .sec = .media, .key = "video_dmabuf_rgb", .fname = "video_dmabuf_rgb" },
        .{ .sec = .media, .key = "allowed_roots", .fname = "allowed_roots" },
        .{ .sec = .media, .key = "transcode", .fname = "transcode" },
        .{ .sec = .media, .key = "transcode_max_width", .fname = "transcode_max_width" },
        .{ .sec = .media, .key = "transcode_crf_or_bitrate", .fname = "transcode_crf_or_bitrate" },
        .{ .sec = .media, .key = "transcode_encoder", .fname = "transcode_encoder" },
        .{ .sec = .media, .key = "hdr_tonemap", .fname = "hdr_tonemap" },
        .{ .sec = .media, .key = "hdr_peak_nits", .fname = "hdr_peak_nits" },
        .{ .sec = .media, .key = "hdr_reference_white_nits", .fname = "hdr_reference_white_nits" },
        .{ .sec = .media, .key = "hdr_desaturation", .fname = "hdr_desaturation" },
        .{ .sec = .performance, .key = "preload_next", .fname = "preload_next" },
        .{ .sec = .performance, .key = "max_cache_mb", .fname = "max_cache_mb" },
        .{ .sec = .performance, .key = "frame_queue_size", .fname = "frame_queue_size" },
        .{ .sec = .performance, .key = "pause_when_display_off", .fname = "pause_when_display_off" },
        .{ .sec = .performance, .key = "pause_on_fullscreen", .fname = "pause_on_fullscreen" },
        .{ .sec = .performance, .key = "pause_on_maximized", .fname = "pause_on_maximized" },
        .{ .sec = .performance, .key = "reduce_load_on_cpu_pressure", .fname = "reduce_load_on_cpu_pressure" },
        .{ .sec = .performance, .key = "pause_when_gpu_memory_above", .fname = "pause_when_gpu_memory_above" },
        .{ .sec = .performance, .key = "resume_when_gpu_memory_below", .fname = "resume_when_gpu_memory_below" },
        .{ .sec = .performance, .key = "detect_games", .fname = "detect_games" },
        .{ .sec = .performance, .key = "game_processes", .fname = "game_processes" },
        .{ .sec = .performance, .key = "game_ignore_processes", .fname = "game_ignore_processes" },
        .{ .sec = .performance, .key = "pause_on_battery", .fname = "pause_on_battery" },
        .{ .sec = .slideshow, .key = "enabled", .fname = "slideshow_enabled" },
        .{ .sec = .slideshow, .key = "directory", .fname = "slideshow_directory" },
        .{ .sec = .slideshow, .key = "interval_seconds", .fname = "slideshow_interval_seconds" },
        .{ .sec = .slideshow, .key = "order", .fname = "slideshow_order" },
        .{ .sec = .slideshow, .key = "avoid_repeat", .fname = "slideshow_avoid_repeat" },
        .{ .sec = .transition, .key = "enabled", .fname = "transition_enabled" },
        .{ .sec = .transition, .key = "effect", .fname = "transition_effect" },
        .{ .sec = .transition, .key = "duration_ms", .fname = "transition_duration_ms" },
        .{ .sec = .transition, .key = "easing", .fname = "transition_easing" },
        .{ .sec = .transition, .key = "direction", .fname = "transition_direction" },
        .{ .sec = .ipc, .key = "socket_path", .fname = "ipc_socket_path" },
        .{ .sec = .runtime, .key = "state_file", .fname = "runtime_state_file" },
    };

    fn writeScalarField(self: *const Config, w: *std.Io.Writer, comptime fname: []const u8, key: []const u8, suffix: []const u8) !bool {
        const FT = @FieldType(Config, fname);
        const val = @field(self, fname);
        if (FT == ?[]const u8) {
            const s = val orelse return false;
            try w.print("{s} = ", .{key});
            try writeJsonStr(w, s);
        } else if (FT == []const u8) {
            try w.print("{s} = ", .{key});
            try writeJsonStr(w, val);
        } else if (FT == bool) {
            try w.print("{s} = {}", .{ key, val });
        } else if (FT == u32 or FT == u64) {
            try w.print("{s} = {d}", .{ key, val });
        } else if (FT == f64) {
            try w.print("{s} = {d:.2}", .{ key, val });
        } else if (FT == std.ArrayList([]const u8)) {
            try w.print("{s} = [", .{key});
            for (val.items, 0..) |it, i| {
                if (i > 0) try w.writeAll(", ");
                try writeJsonStr(w, it);
            }
            try w.writeByte(']');
        }
        try w.writeAll(suffix);
        try w.writeByte('\n');
        return true;
    }

    fn scalarIsNonDefault(self: *const Config, comptime fname: []const u8) bool {
        const defaults: Config = .{ .arena = undefined };
        const FT = @FieldType(Config, fname);
        const cur = @field(self, fname);
        const def = @field(defaults, fname);
        if (FT == ?[]const u8) return cur != null;
        if (FT == []const u8) return !eql(cur, def);
        if (FT == bool or FT == u32 or FT == u64) return cur != def;
        if (FT == f64) return @abs(cur - def) > 1e-9;
        if (FT == std.ArrayList([]const u8)) return cur.items.len > 0;
        return false;
    }

    fn flushSectionMissing(self: *const Config, w: *std.Io.Writer, sec: ScalarSec, emitted: *[scalar_specs.len]bool) !void {
        inline for (scalar_specs, 0..) |sp, idx| {
            if (sp.sec == sec and !emitted[idx] and self.scalarIsNonDefault(sp.fname)) {
                _ = try self.writeScalarField(w, sp.fname, sp.key, "");
                emitted[idx] = true;
            }
        }
    }

    fn patchExistingToml(self: *const Config, orig: []const u8, w: *std.Io.Writer) !void {
        var emitted: [scalar_specs.len]bool = @splat(false);
        var seen_sec: [8]bool = @splat(false);
        var cur_sec: ?ScalarSec = null;
        var in_managed = false;
        var skip_bracket_depth: usize = 0;

        var lines = std.mem.splitScalar(u8, orig, '\n');
        while (lines.next()) |raw_line| {
            const line = std.mem.trimEnd(u8, raw_line, "\r");
            if (skip_bracket_depth > 0) {
                skip_bracket_depth = updateBracketDepth(skip_bracket_depth, line);
                continue;
            }
            const stripped = stripTomlComment(line);
            if (stripped.len == 0) {
                if (!in_managed) {
                    try w.writeAll(line);
                    try w.writeByte('\n');
                }
                continue;
            }
            if (std.mem.startsWith(u8, stripped, "[[") and std.mem.endsWith(u8, stripped, "]]")) {
                if (cur_sec) |cs| try self.flushSectionMissing(w, cs, &emitted);
                cur_sec = null;
                const name = std.mem.trim(u8, stripped[2 .. stripped.len - 2], " \t");
                if (eql(name, "library.sources") or eql(name, "playlists")) {
                    in_managed = true;
                } else {
                    in_managed = false;
                    try w.writeAll(line);
                    try w.writeByte('\n');
                }
                continue;
            }
            if (stripped[0] == '[' and stripped[stripped.len - 1] == ']') {
                if (cur_sec) |cs| try self.flushSectionMissing(w, cs, &emitted);
                const name = std.mem.trim(u8, stripped[1 .. stripped.len - 1], " \t");
                if (std.mem.startsWith(u8, name, "outputs.")) {
                    cur_sec = null;
                    in_managed = true;
                } else {
                    in_managed = false;
                    cur_sec = std.meta.stringToEnum(ScalarSec, name);
                    if (cur_sec) |cs| seen_sec[@backingInt(cs)] = true;
                    try w.writeAll(line);
                    try w.writeByte('\n');
                }
                continue;
            }
            if (in_managed) continue;

            if (cur_sec) |cs| {
                if (std.mem.indexOfScalar(u8, stripped, '=')) |eq| {
                    const key = std.mem.trim(u8, stripped[0..eq], " \t");
                    const val_part = std.mem.trim(u8, stripped[eq + 1 ..], " \t");
                    const trailing = trailingCommentSuffix(line);
                    var handled = false;
                    inline for (scalar_specs, 0..) |sp, idx| {
                        if (sp.sec == cs and eql(sp.key, key)) {
                            handled = true;
                            emitted[idx] = true;
                            _ = try self.writeScalarField(w, sp.fname, sp.key, trailing);
                            skip_bracket_depth = updateBracketDepth(0, val_part);
                        }
                    }
                    if (handled) continue;
                }
            }
            try w.writeAll(line);
            try w.writeByte('\n');
        }
        if (cur_sec) |cs| try self.flushSectionMissing(w, cs, &emitted);

        inline for (.{ ScalarSec.library, ScalarSec.display, ScalarSec.media, ScalarSec.performance, ScalarSec.slideshow, ScalarSec.transition, ScalarSec.ipc, ScalarSec.runtime }) |sec| {
            if (!seen_sec[@backingInt(sec)]) {
                var need = false;
                inline for (scalar_specs, 0..) |sp, idx| {
                    if (sp.sec == sec and !emitted[idx] and self.scalarIsNonDefault(sp.fname)) need = true;
                }
                if (need) {
                    try w.print("\n[{s}]\n", .{@tagName(sec)});
                    try self.flushSectionMissing(w, sec, &emitted);
                }
            }
        }
        try self.writeDynamicTables(w);
    }

    fn writeDynamicTables(self: *const Config, w: *std.Io.Writer) !void {
        for (self.sources.items) |s| {
            try w.writeAll("\n[[library.sources]]\n");
            try writeTomlKvStr(w, "path", s.path);
            try writeTomlKvStr(w, "kind", normSourceKind(s.kind));
            try w.print("recursive = {}\n", .{s.recursive});
        }
        for (self.outputs.items) |o| {
            try w.print("\n[outputs.\"{s}\"]\n", .{o.name});
            try writeTomlKvStr(w, "fit", o.fit.wire());
            try w.print("zoom = {d:.2}\noffset_x = {d:.1}\noffset_y = {d:.1}\n", .{ o.zoom, o.offset_x, o.offset_y });
            try writeTomlKvStr(w, "rotation", o.rotation.wire());
            try w.print("brightness = {d:.2}\n", .{o.brightness});
            if (o.paper_filter != .none) try writeTomlKvStr(w, "paper_filter", o.paper_filter.wire());
            if (o.filter_intensity != 1.0) try w.print("filter_intensity = {d:.2}\n", .{o.filter_intensity});
            if (o.fallback_image) |f| try writeTomlKvStr(w, "fallback_image", f);
            if (o.media_directory) |d| try writeTomlKvStr(w, "media_directory", d);
            if (o.interval_seconds) |iv| try w.print("interval_seconds = {d}\n", .{iv});
            if (o.order) |ord| try writeTomlKvStr(w, "order", ord);
        }
        for (self.playlists.items) |p| {
            try w.writeAll("\n[[playlists]]\n");
            try writeTomlKvStr(w, "id", p.id);
            try writeTomlKvStr(w, "name", p.name);
            try w.writeAll("entries = [");
            for (p.entries.items, 0..) |e, idx| {
                if (idx > 0) try w.writeAll(", ");
                try w.writeAll("{ media_id = ");
                try writeJsonStr(w, e);
                try w.writeAll(" }");
            }
            try w.writeAll("]\n");
            try writeTomlKvStr(w, "mode", if (eql(p.order, "shuffle") or eql(p.order, "random")) "random" else "sequential");
            try w.print("interval_seconds = {d}\n", .{p.interval_seconds});
            try writeTomlKvStr(w, "on_video_end", p.video_end);
            try w.print("no_repeat = {}\n", .{p.avoid_repeat});
            if (p.output) |o| try writeTomlKvStr(w, "output", o);
        }
    }

    fn serializeFullToml(self: *const Config, w: *std.Io.Writer) !void {
        try w.writeAll("# Liuguang configuration\n[library]\n");
        if (self.library_root) |r| try writeTomlKvStr(w, "root", r);
        try writeTomlKvArr(w, "image_dirs", self.image_dirs.items);
        try writeTomlKvArr(w, "video_dirs", self.video_dirs.items);
        try w.print("recursive = {}\n", .{self.recursive});
        try writeTomlKvArr(w, "allowed_extensions", self.allowed_extensions.items);
        try w.print("max_file_bytes = {d}\n", .{self.max_file_bytes});
        try w.writeAll("\n[display]\n");
        try writeTomlKvStr(w, "backend", self.display_backend);
        try writeTomlKvStr(w, "device", self.display_device);
        try writeTomlKvStr(w, "mode", self.display_mode);
        try writeTomlKvStr(w, "layer", self.display_layer);
        try w.print("vsync = {}\n\n[media]\n", .{self.vsync});
        try writeTomlKvStr(w, "hardware_decode", self.hardware_decode);
        try writeTomlKvStr(w, "preferred_decoder", self.preferred_decoder);
        try w.print("video_fps_limit = {d}\nmute = {}\nrefresh_matched_pacing = {}\nweb_enabled = {}\nweb_interactive = {}\nsoftware_decode_fallback = {}\n", .{
            self.video_fps_limit,
            self.mute,
            self.refresh_matched_pacing,
            self.web_enabled,
            self.web_interactive,
            self.software_decode_fallback,
        });
        try writeTomlKvStr(w, "video_vaapi", self.video_vaapi);
        try writeTomlKvStr(w, "video_dmabuf_rgb", self.video_dmabuf_rgb);
        try writeTomlKvStr(w, "threert_binary", self.threert_binary);
        try writeTomlKvStr(w, "threert_runtime", self.threert_runtime);
        try writeTomlKvArr(w, "allowed_roots", self.allowed_roots.items);
        try writeTomlKvStr(w, "transcode", self.transcode);
        try w.print("transcode_max_width = {d}\n", .{self.transcode_max_width});
        try writeTomlKvStr(w, "transcode_crf_or_bitrate", self.transcode_crf_or_bitrate);
        try writeTomlKvStr(w, "transcode_encoder", self.transcode_encoder);
        try writeTomlKvStr(w, "hdr_tonemap", self.hdr_tonemap);
        try w.print("hdr_peak_nits = {d}\nhdr_reference_white_nits = {d}\nhdr_desaturation = {d:.2}\n\n[performance]\npreload_next = {}\nmax_cache_mb = {d}\nframe_queue_size = {d}\npause_when_display_off = {}\npause_on_fullscreen = {}\npause_on_maximized = {}\nreduce_load_on_cpu_pressure = {}\npause_when_gpu_memory_above = {d}\nresume_when_gpu_memory_below = {d}\ndetect_games = {}\n", .{
            self.hdr_peak_nits,          self.hdr_reference_white_nits, self.hdr_desaturation,   self.preload_next,                self.max_cache_mb,                self.frame_queue_size,
            self.pause_when_display_off, self.pause_on_fullscreen,      self.pause_on_maximized, self.reduce_load_on_cpu_pressure, self.pause_when_gpu_memory_above, self.resume_when_gpu_memory_below,
            self.detect_games,
        });
        try writeTomlKvArr(w, "game_processes", self.game_processes.items);
        try writeTomlKvArr(w, "game_ignore_processes", self.game_ignore_processes.items);
        try w.print("pause_on_battery = {}\n\n[slideshow]\nenabled = {}\n", .{ self.pause_on_battery, self.slideshow_enabled });
        if (self.slideshow_directory) |d| try writeTomlKvStr(w, "directory", d);
        try w.print("interval_seconds = {d}\n", .{self.slideshow_interval_seconds});
        try writeTomlKvStr(w, "order", self.slideshow_order);
        try w.print("avoid_repeat = {}\n\n[transition]\nenabled = {}\n", .{ self.slideshow_avoid_repeat, self.transition_enabled });
        try writeTomlKvStr(w, "effect", self.transition_effect);
        try w.print("duration_ms = {d}\n", .{self.transition_duration_ms});
        try writeTomlKvStr(w, "easing", self.transition_easing);
        try writeTomlKvStr(w, "direction", self.transition_direction);
        if (self.ipc_socket_path) |s| {
            try w.writeAll("\n[ipc]\n");
            try writeTomlKvStr(w, "socket_path", s);
        }
        if (self.runtime_state_file) |s| {
            try w.writeAll("\n[runtime]\n");
            try writeTomlKvStr(w, "state_file", s);
        }
        try self.writeDynamicTables(w);
    }
};
pub const Prefs = struct {
    arena: std.heap.ArenaAllocator,
    window_width: i32 = 1440,
    window_height: i32 = 920,
    window_maximized: bool = false,
    show_page: []const u8 = "library",
    view: []const u8 = "grid",
    card_size: i32 = 240,
    show_details: bool = true,
    sort: []const u8 = "name",
    filter: []const u8 = "all",
    locale: []const u8 = "system",
    frosted_glass: bool = false,
    liquid_glass: bool = true,
    animations: bool = true,
    favorites: std.ArrayList([]const u8) = .empty,
    pub fn initDefault(gpa: std.mem.Allocator) !Prefs {
        return .{ .arena = .init(gpa) };
    }
    pub fn intern(self: *Prefs, s: []const u8) ![]const u8 {
        if (s.len == 0) return "";
        return pg.fmtInto(self.arena.allocator(), "{s}", .{s});
    }
    pub fn deinit(self: *Prefs, gpa: std.mem.Allocator) void {
        self.favorites.deinit(gpa);
        self.arena.deinit();
    }
    pub fn loadFile(gpa: std.mem.Allocator, path: []const u8) !Prefs {
        var p = try Prefs.initDefault(gpa);
        errdefer p.deinit(gpa);
        const arena = p.arena.allocator();
        const bytes = pg.readFileAlloc(arena, path, 512 * 1024) catch return p;
        const val = std.json.parseFromSliceLeaky(std.json.Value, arena, bytes, .{}) catch return p;
        if (val != .object) return p;
        const obj = val.object;
        if (obj.get("window_width")) |v| if (v == .integer) {
            p.window_width = @intCast(std.math.clamp(v.integer, 720, 8000));
        };
        if (obj.get("window_height")) |v| if (v == .integer) {
            p.window_height = @intCast(std.math.clamp(v.integer, 480, 8000));
        };
        if (obj.get("window_maximized")) |v| if (v == .bool) {
            p.window_maximized = v.bool;
        };
        if (obj.get("card_size")) |v| if (v == .integer) {
            p.card_size = @intCast(std.math.clamp(v.integer, 160, 360));
        };
        if (obj.get("show_details")) |v| if (v == .bool) {
            p.show_details = v.bool;
        };
        if (obj.get("frosted_glass")) |v| if (v == .bool) {
            p.frosted_glass = v.bool;
        };
        if (obj.get("liquid_glass")) |v| if (v == .bool) {
            p.liquid_glass = v.bool;
        };
        if (obj.get("animations")) |v| if (v == .bool) {
            p.animations = v.bool;
        };
        inline for (.{ "show_page", "view", "sort", "filter" }) |k| {
            if (obj.get(k)) |v| if (v == .string) {
                @field(p, k) = v.string;
            };
        }
        if (obj.get("locale")) |v| if (v == .string) {
            if (@import("locale.zig").Pref.parse(v.string)) |lp| p.locale = lp.wire();
        };
        if (obj.get("favorites")) |v| if (v == .array) {
            for (v.array.items) |it| if (it == .string) try p.favorites.append(gpa, it.string);
        };
        return p;
    }
    pub fn saveAtomic(self: *const Prefs, gpa: std.mem.Allocator, path: []const u8) !void {
        var buf: std.Io.Writer.Allocating = .init(gpa);
        defer buf.deinit();
        const w = &buf.writer;
        try w.print(
            "{{\n  \"window_width\": {d},\n  \"window_height\": {d},\n  \"window_maximized\": {},\n  \"show_page\": \"{s}\",\n  \"view\": \"{s}\",\n  \"card_size\": {d},\n  \"show_details\": {},\n  \"sort\": \"{s}\",\n  \"filter\": \"{s}\",\n  \"locale\": \"{s}\",\n  \"frosted_glass\": {},\n  \"liquid_glass\": {},\n  \"animations\": {},\n  \"favorites\": [",
            .{
                self.window_width, self.window_height, self.window_maximized, self.show_page,    self.view,       self.card_size, self.show_details, self.sort,
                self.filter,       self.locale,        self.frosted_glass,    self.liquid_glass, self.animations,
            },
        );
        for (self.favorites.items, 0..) |f, i| {
            if (i > 0) try w.writeAll(", ");
            try writeJsonStr(w, f);
        }
        try w.writeAll("]\n}\n");
        try pg.writeFileAtomic(gpa, path, buf.written());
    }
};
pub fn writeJsonStr(w: *std.Io.Writer, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |ch| switch (ch) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        else => if (ch < 0x20) try w.print("\\u{x:0>4}", .{ch}) else try w.writeByte(ch),
    };
    try w.writeByte('"');
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

pub fn matchOneOf(val: []const u8, allowed: []const []const u8) ?[]const u8 {
    for (allowed) |a| if (std.ascii.eqlIgnoreCase(val, a)) return a;
    return null;
}

fn isOneOf(val: []const u8, allowed: []const []const u8) bool {
    return matchOneOf(val, allowed) != null;
}

fn normSourceKind(kind: []const u8) []const u8 {
    if (std.ascii.eqlIgnoreCase(kind, "image")) return "image";
    if (std.ascii.eqlIgnoreCase(kind, "video")) return "video";
    return "all";
}

fn resolveRelDir(arena: std.mem.Allocator, root: ?[]const u8, dir: []const u8) ![]const u8 {
    if (dir.len > 0 and dir[0] == '/') return dir;
    if (root) |r| {
        if (r.len > 0) return pg.fmtInto(arena, "{s}/{s}", .{ std.mem.trimEnd(u8, r, "/"), dir });
    }
    return dir;
}

fn flattenMultilineArrays(gpa: std.mem.Allocator, src: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var depth: usize = 0;
    var in_str = false;
    var esc = false;
    var in_comment = false;
    var line_start = true;
    for (src) |ch| {
        if (in_comment) {
            if (ch == '\n') {
                in_comment = false;
                if (depth == 0) {
                    try out.append(gpa, '\n');
                    line_start = true;
                }
            }
            continue;
        }
        if (in_str) {
            try out.append(gpa, ch);
            if (esc) esc = false else if (ch == '\\') esc = true else if (ch == '"') in_str = false;
            continue;
        }
        if (ch == '#') {
            in_comment = true;
            continue;
        }
        if (ch == '"') {
            in_str = true;
            line_start = false;
            try out.append(gpa, ch);
            continue;
        }
        if (ch == '[' and !line_start) {
            depth += 1;
            try out.append(gpa, ch);
            continue;
        }
        if (ch == ']' and depth > 0) {
            depth -= 1;
            try out.append(gpa, ch);
            continue;
        }
        if (ch == '\n') {
            try out.append(gpa, if (depth > 0) ' ' else '\n');
            if (depth == 0) line_start = true;
            continue;
        }
        if (ch != ' ' and ch != '\t' and ch != '\r') line_start = false;
        try out.append(gpa, ch);
    }
    return out.toOwnedSlice(gpa);
}

fn parsePlaylistEntries(gpa: std.mem.Allocator, arena: std.mem.Allocator, list: *std.ArrayList([]const u8), val: []const u8) !void {
    list.clearRetainingCapacity();
    const t = std.mem.trim(u8, val, " \t");
    if (t.len < 2 or t[0] != '[' or t[t.len - 1] != ']') return;
    if (std.mem.indexOf(u8, t, "{") == null) return parseStrArray(gpa, arena, list, val);
    var i: usize = 1;
    while (i < t.len - 1) : (i += 1) {
        if (t[i] != '{') continue;
        // Find matching '}' outside quoted strings.
        var j = i + 1;
        var in_q: u8 = 0;
        var esc = false;
        while (j < t.len - 1) : (j += 1) {
            const ch = t[j];
            if (in_q != 0) {
                if (esc) esc = false else if (ch == '\\' and in_q == '"') esc = true else if (ch == in_q) in_q = 0;
                continue;
            }
            if (ch == '"' or ch == '\'') in_q = ch else if (ch == '}') break;
        }
        if (j >= t.len - 1 or t[j] != '}') break;
        const inner = t[i + 1 .. j];
        if (extractInlineTableMedia(inner)) |raw_val| {
            try list.append(gpa, try unescapeToml(arena, raw_val));
        }
        i = j;
    }
}

fn extractInlineTableMedia(inner: []const u8) ?[]const u8 {
    var fallback: ?[]const u8 = null;
    var pos: usize = 0;
    while (pos < inner.len) {
        var end = pos;
        var in_q: u8 = 0;
        var esc = false;
        while (end < inner.len) : (end += 1) {
            const ch = inner[end];
            if (in_q != 0) {
                if (esc) esc = false else if (ch == '\\' and in_q == '"') esc = true else if (ch == in_q) in_q = 0;
                continue;
            }
            if (ch == '"' or ch == '\'') in_q = ch else if (ch == ',') break;
        }
        const field = std.mem.trim(u8, inner[pos..end], " \t");
        if (std.mem.indexOfScalar(u8, field, '=')) |eq| {
            const k = std.mem.trim(u8, field[0..eq], " \t\"'");
            const v = std.mem.trim(u8, field[eq + 1 ..], " \t");
            if (v.len > 0) {
                if (eql(k, "media_id") or eql(k, "path")) return v;
                if (fallback == null) fallback = v;
            }
        }
        pos = if (end < inner.len) end + 1 else inner.len;
    }
    return fallback;
}

fn trailingCommentSuffix(line: []const u8) []const u8 {
    var in_str = false;
    var esc = false;
    for (line, 0..) |ch, i| {
        if (in_str) {
            if (esc) esc = false else if (ch == '\\') esc = true else if (ch == '"') in_str = false;
        } else if (ch == '"') {
            in_str = true;
        } else if (ch == '#') {
            var start = i;
            while (start > 0 and (line[start - 1] == ' ' or line[start - 1] == '\t')) start -= 1;
            return line[start..];
        }
    }
    return "";
}

fn updateBracketDepth(init_depth: usize, text: []const u8) usize {
    var depth = init_depth;
    var in_str = false;
    var esc = false;
    for (text) |ch| {
        if (in_str) {
            if (esc) esc = false else if (ch == '\\') esc = true else if (ch == '"') in_str = false;
            continue;
        }
        if (ch == '#') break;
        if (ch == '"') in_str = true else if (ch == '[') depth += 1 else if (ch == ']' and depth > 0) depth -= 1;
    }
    return depth;
}

fn stripTomlComment(line: []const u8) []const u8 {
    var in_str = false;
    var esc = false;
    for (line, 0..) |ch, i| {
        if (in_str) {
            if (esc) esc = false else if (ch == '\\') esc = true else if (ch == '"') in_str = false;
        } else if (ch == '"') {
            in_str = true;
        } else if (ch == '#') {
            return std.mem.trim(u8, line[0..i], " \t\r");
        }
    }
    return std.mem.trim(u8, line, " \t\r");
}

fn unquoteTrim(val: []const u8) []const u8 {
    const t = std.mem.trim(u8, val, " \t");
    if (t.len >= 2 and ((t[0] == '"' and t[t.len - 1] == '"') or (t[0] == '\'' and t[t.len - 1] == '\''))) {
        return t[1 .. t.len - 1];
    }
    return t;
}

fn unescapeToml(arena: std.mem.Allocator, val: []const u8) ![]const u8 {
    const raw = unquoteTrim(val);
    if (std.mem.indexOfScalar(u8, raw, '\\') == null) return raw;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        if (raw[i] == '\\' and i + 1 < raw.len) {
            i += 1;
            const c2 = switch (raw[i]) {
                'n' => @as(u8, '\n'),
                'r' => '\r',
                't' => '\t',
                '"' => '"',
                '\\' => '\\',
                else => raw[i],
            };
            try out.append(arena, c2);
        } else {
            try out.append(arena, raw[i]);
        }
    }
    return out.items;
}

fn parseStrArray(gpa: std.mem.Allocator, arena: std.mem.Allocator, list: *std.ArrayList([]const u8), val: []const u8) !void {
    list.clearRetainingCapacity();
    const t = std.mem.trim(u8, val, " \t");
    if (t.len < 2 or t[0] != '[' or t[t.len - 1] != ']') return;
    const inner = t[1 .. t.len - 1];
    var i: usize = 0;
    while (i < inner.len) {
        while (i < inner.len and (inner[i] == ' ' or inner[i] == '\t' or inner[i] == ',')) : (i += 1) {}
        if (i >= inner.len) break;
        if (inner[i] == '"') {
            const start = i;
            i += 1;
            var esc = false;
            while (i < inner.len) : (i += 1) {
                if (esc) esc = false else if (inner[i] == '\\') esc = true else if (inner[i] == '"') {
                    i += 1;
                    break;
                }
            }
            try list.append(gpa, try unescapeToml(arena, inner[start..i]));
        } else {
            const start = i;
            while (i < inner.len and inner[i] != ',') : (i += 1) {}
            try list.append(gpa, try unescapeToml(arena, inner[start..i]));
        }
    }
}

fn hasDotDotSegment(p: []const u8) bool {
    var it = std.mem.splitScalar(u8, p, '/');
    while (it.next()) |seg| {
        if (eql(seg, "..")) return true;
    }
    return false;
}

fn isValidAbsPath(p: []const u8) bool {
    return p.len > 0 and p[0] == '/' and !hasDotDotSegment(p);
}

fn isValidMemberPath(p: []const u8, has_root: bool) bool {
    if (p.len == 0 or hasDotDotSegment(p)) return false;
    return p[0] == '/' or has_root;
}

fn isValidDisplayMode(mode: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(mode, "preferred")) return true;
    const x_idx = std.mem.indexOfAny(u8, mode, "xX") orelse return false;
    const w = std.fmt.parseInt(u32, mode[0..x_idx], 10) catch return false;
    if (w == 0) return false;
    const rest = mode[x_idx + 1 ..];
    if (std.mem.indexOfScalar(u8, rest, '@')) |at| {
        const h = std.fmt.parseInt(u32, rest[0..at], 10) catch return false;
        const hz = std.fmt.parseFloat(f64, rest[at + 1 ..]) catch return false;
        return h > 0 and std.math.isFinite(hz) and hz > 0.0;
    }
    const h = std.fmt.parseInt(u32, rest, 10) catch return false;
    return h > 0;
}

fn parseBoolStrict(val: []const u8) !bool {
    if (std.mem.eql(u8, val, "true")) return true;
    if (std.mem.eql(u8, val, "false")) return false;
    return error.InvalidConfig;
}

fn parseIntStrict(comptime T: type, val: []const u8) !T {
    return std.fmt.parseInt(T, val, 10) catch return error.InvalidConfig;
}

fn parseFloatStrict(val: []const u8) !f64 {
    const v = std.fmt.parseFloat(f64, val) catch return error.InvalidConfig;
    return if (std.math.isFinite(v)) v else error.InvalidConfig;
}

fn writeTomlKvStr(w: *std.Io.Writer, key: []const u8, val: []const u8) !void {
    try w.print("{s} = ", .{key});
    try writeJsonStr(w, val);
    try w.writeByte('\n');
}

fn writeTomlKvArr(w: *std.Io.Writer, key: []const u8, items: []const []const u8) !void {
    try w.print("{s} = [", .{key});
    for (items, 0..) |it, i| {
        if (i > 0) try w.writeAll(", ");
        try writeJsonStr(w, it);
    }
    try w.writeAll("]\n");
}

test "config toml roundtrip and mergedSources includes library.sources" {
    const gpa = std.testing.allocator;
    const sample =
        \\[library]
        \\root = "/a"
        \\image_dirs = [
        \\  "images",
        \\]
        \\[[library.sources]]
        \\path = "/c"
        \\kind = "video"
        \\[outputs.DP-2]
        \\fit = "contain"
        \\brightness = 0.75
        \\[[playlists]]
        \\id = "p1"
        \\name = "Demo"
        \\entries = [{ media_id = "/c/1.mp4" }]
        \\mode = "random"
        \\on_video_end = "loop"
        \\no_repeat = true
    ;
    var cfg = try Config.parseToml(gpa, sample);
    defer cfg.deinit(gpa);
    try cfg.validate();
    var merged = try cfg.mergedSources(gpa);
    defer merged.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 2), merged.items().len);
    try std.testing.expectEqualStrings("/a/images", merged.items()[1].path);
    try std.testing.expectEqual(@as(usize, 1), cfg.playlists.items[0].entries.items.len);
    try std.testing.expectEqualStrings("/c/1.mp4", cfg.playlists.items[0].entries.items[0]);
    const out = cfg.findOutput("DP-2").?;
    try std.testing.expectEqual(FitMode.contain, out.fit);
    try std.testing.expectApproxEqAbs(@as(f64, 0.75), out.brightness, 1e-6);
}

test "config multi-field playlist inline tables and comment-preserving saveAtomic" {
    const gpa = std.testing.allocator;
    const sample =
        \\# Top header comment
        \\[media]
        \\hdr_tonemap = "hable" # inline comment
        \\hdr_peak_nits = 1000
        \\
        \\[performance]
        \\# Keep this comment
        \\pause_on_fullscreen = true
        \\
        \\[[playlists]]
        \\id = "p2"
        \\name = "Multi"
        \\entries = [{ weight = 3, media_id = "/v/a,b.mp4", tag = "x" }, { path = "/v/c.png", weight = 1 }]
        \\mode = "sequential"
        \\on_video_end = "next"
        \\
    ;
    var cfg = try Config.parseToml(gpa, sample);
    defer cfg.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 2), cfg.playlists.items[0].entries.items.len);
    try std.testing.expectEqualStrings("/v/a,b.mp4", cfg.playlists.items[0].entries.items[0]);
    try std.testing.expectEqualStrings("/v/c.png", cfg.playlists.items[0].entries.items[1]);

    var pbuf: [128]u8 = undefined;
    const tmp_path = try pg.fmtZ(&pbuf, "/tmp/lg-cfg-comment-test-{d}.toml", .{std.os.linux.getpid()});
    defer _ = std.os.linux.unlink(tmp_path.ptr);
    try pg.writeFileAtomic(gpa, tmp_path, sample);

    cfg.hdr_tonemap = "mobius";
    cfg.hdr_peak_nits = 1400;
    cfg.pause_on_fullscreen = false;
    try cfg.saveAtomic(gpa, tmp_path);

    const saved = try pg.readFileAlloc(gpa, tmp_path, 65536);
    defer gpa.free(saved);
    try std.testing.expect(std.mem.indexOf(u8, saved, "# Top header comment") != null);
    try std.testing.expect(std.mem.indexOf(u8, saved, "# inline comment") != null);
    try std.testing.expect(std.mem.indexOf(u8, saved, "# Keep this comment") != null);
    try std.testing.expect(std.mem.indexOf(u8, saved, "hdr_tonemap = \"mobius\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, saved, "hdr_peak_nits = 1400") != null);
    try std.testing.expect(std.mem.indexOf(u8, saved, "pause_on_fullscreen = false") != null);

    var reloaded = try Config.parseToml(gpa, saved);
    defer reloaded.deinit(gpa);
    try std.testing.expectEqualStrings("mobius", reloaded.hdr_tonemap);
    try std.testing.expectEqual(@as(u32, 1400), reloaded.hdr_peak_nits);
    try std.testing.expect(!reloaded.pause_on_fullscreen);
}

test "config defaults, brightness 1.5, strict section isolation, and path validation" {
    const gpa = std.testing.allocator;
    var def = try Config.initDefault(gpa);
    defer def.deinit(gpa);
    try std.testing.expectEqualStrings("auto", def.preferred_decoder);
    try std.testing.expectApproxEqAbs(@as(f64, 1.5), MAX_BRIGHTNESS, 1e-6);

    var c_ok = try Config.parseToml(gpa, "[outputs.eDP-1]\nbrightness = 1.5\n");
    defer c_ok.deinit(gpa);
    try c_ok.validate();

    var c_hi = try Config.parseToml(gpa, "[outputs.eDP-1]\nbrightness = 1.6\n");
    defer c_hi.deinit(gpa);
    try std.testing.expectError(error.InvalidConfig, c_hi.validate());

    try std.testing.expectError(error.InvalidConfig, Config.parseToml(gpa, "[media]\nbogus_key = 1\n"));
    try std.testing.expectError(error.InvalidConfig, Config.parseToml(gpa, "[slideshow]\neffect = \"fade\"\n"));

    var c_rel = try Config.parseToml(gpa, "[media]\nallowed_roots = [\"rel/dir\"]\n");
    defer c_rel.deinit(gpa);
    try std.testing.expectError(error.InvalidConfig, c_rel.validate());

    var c_dotdot = try Config.parseToml(gpa, "[media]\nallowed_roots = [\"/srv/../etc\"]\n");
    defer c_dotdot.deinit(gpa);
    try std.testing.expectError(error.InvalidConfig, c_dotdot.validate());

    var c_legacy = try Config.parseToml(gpa, "[library]\nsources = []\n[display]\nmatch_content_refresh = false\n");
    defer c_legacy.deinit(gpa);
    try c_legacy.validate();

    try std.testing.expectError(error.InvalidConfig, Config.parseToml(gpa, "[library]\nsources = [\"bad\"]\n"));
}

test "paper filter keys parse, validate, and save only when non-default" {
    const gpa = std.testing.allocator;
    var cfg = try Config.parseToml(gpa, "[outputs.eDP-1]\npaper_filter = \"cotton\"\nfilter_intensity = 0.5\n");
    defer cfg.deinit(gpa);
    try cfg.validate();
    const out = cfg.findOutput("eDP-1").?;
    try std.testing.expectEqual(PaperFilter.cotton, out.paper_filter);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), out.filter_intensity, 1e-6);
    const tr = out.toTransform();
    try std.testing.expectEqual(PaperFilter.cotton, tr.paper_filter);

    try std.testing.expectError(error.InvalidConfig, Config.parseToml(gpa, "[outputs.eDP-1]\npaper_filter = \"sepia\"\n"));

    var bad = try Config.parseToml(gpa, "[outputs.eDP-1]\npaper_filter = \"grain\"\nfilter_intensity = 1.5\n");
    defer bad.deinit(gpa);
    try std.testing.expectError(error.InvalidConfig, bad.validate());

    const params = paperParamsFor(.xuan, 1.0);
    try std.testing.expect(params.intensity > 0.99);
    try std.testing.expect(params.fiber_amp > params.diffusion * 0.2);
    try std.testing.expectEqual(@as(f32, 0.0), paperParamsFor(.none, 1.0).intensity);

    var pbuf: [128]u8 = undefined;
    const tmp_path = try pg.fmtZ(&pbuf, "/tmp/lg-paper-cfg-test-{d}.toml", .{std.os.linux.getpid()});
    defer _ = std.os.linux.unlink(tmp_path.ptr);
    try cfg.saveAtomic(gpa, tmp_path);
    const saved = try pg.readFileAlloc(gpa, tmp_path, 65536);
    defer gpa.free(saved);
    try std.testing.expect(std.mem.indexOf(u8, saved, "paper_filter = \"cotton\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, saved, "filter_intensity = 0.50") != null);

    var plain = try Config.initDefault(gpa);
    defer plain.deinit(gpa);
    try plain.saveAtomic(gpa, tmp_path);
    const saved_plain = try pg.readFileAlloc(gpa, tmp_path, 65536);
    defer gpa.free(saved_plain);
    try std.testing.expect(std.mem.indexOf(u8, saved_plain, "paper_filter") == null);
    try std.testing.expect(std.mem.indexOf(u8, saved_plain, "filter_intensity") == null);
}
