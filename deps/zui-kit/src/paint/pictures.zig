// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const kit_options = @import("kit_options");
const windows = @import("builtin").os.tag == .windows;

pub const formats = @import("formats.zig");

const Allocator = std.mem.Allocator;
const pages = std.heap.page_allocator;

pub const edge = 512;

pub const Image = struct {
    width: u32,
    height: u32,
    data: []const u8,
    mapping: ?[]const u8 = null,
    borrowed: bool = false,

    pub fn release(image: Image) void {
        if (image.mapping) |whole| return unmap(whole);
        if (!image.borrowed) pages.free(@constCast(image.data));
    }
};

const PngImage = extern struct {
    handle: ?*anyopaque = null,
    version: u32 = 1,
    width: u32 = 0,
    height: u32 = 0,
    format: u32 = 0,
    flags: u32 = 0,
    colormap_entries: u32 = 0,
    warning_or_error: u32 = 0,
    message: [64]u8 = undefined,
};

const Scaling = extern struct { num: c_int, denom: c_int };

extern fn png_image_begin_read_from_memory(
    image: *PngImage,
    memory: [*]const u8,
    size: usize,
) c_int;
extern fn png_image_finish_read(
    image: *PngImage,
    background: ?*anyopaque,
    buffer: [*]u8,
    stride: c_int,
    map: ?*anyopaque,
) c_int;
extern fn png_image_free(image: *PngImage) void;
extern fn tjInitDecompress() ?*anyopaque;
extern fn tjInitCompress() ?*anyopaque;
extern fn tjCompress2(
    handle: ?*anyopaque,
    source: [*]const u8,
    width: c_int,
    pitch: c_int,
    height: c_int,
    format: c_int,
    out: *?[*]u8,
    size: *c_ulong,
    subsampling: c_int,
    quality: c_int,
    flags: c_int,
) c_int;
extern fn tjFree(buffer: ?[*]u8) void;
extern fn tjDestroy(handle: ?*anyopaque) c_int;
extern fn tjDecompressHeader3(
    handle: ?*anyopaque,
    jpeg: [*]const u8,
    size: c_ulong,
    width: *c_int,
    height: *c_int,
    subsampling: *c_int,
    colorspace: *c_int,
) c_int;
extern fn tjGetScalingFactors(count: *c_int) [*]const Scaling;
extern fn tjDecompress2(
    handle: ?*anyopaque,
    jpeg: [*]const u8,
    size: c_ulong,
    out: [*]u8,
    width: c_int,
    pitch: c_int,
    height: c_int,
    format: c_int,
    flags: c_int,
) c_int;
extern fn open(path: [*:0]const u8, flags: c_int, ...) c_int;
extern fn close(descriptor: c_int) c_int;
extern fn lseek(descriptor: c_int, offset: i64, whence: c_int) i64;
extern fn mmap(
    address: ?*anyopaque,
    length: usize,
    protection: c_int,
    flags: c_int,
    descriptor: c_int,
    offset: i64,
) ?*anyopaque;
extern fn munmap(address: *anyopaque, length: usize) c_int;
const k32 = struct {
    const H = *anyopaque;
    extern "kernel32" fn CreateFileW(
        [*:0]const u16,
        u32,
        u32,
        ?H,
        u32,
        u32,
        ?H,
    ) callconv(.winapi) ?H;
    extern "kernel32" fn GetFileSizeEx(H, *i64) callconv(.winapi) i32;
    extern "kernel32" fn CreateFileMappingW(H, ?H, u32, u32, u32, ?H) callconv(.winapi) ?H;
    extern "kernel32" fn MapViewOfFile(H, u32, u32, u32, usize) callconv(.winapi) ?[*]const u8;
    extern "kernel32" fn UnmapViewOfFile(*const anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn CloseHandle(H) callconv(.winapi) i32;
};

fn premultiply(dst: []u8, src: []const u8) void {
    var at: usize = 0;
    while (at < dst.len) : (at += 4) {
        const alpha: u32 = src[at + 3];
        for (dst[at..][0..3], src[at..][0..3]) |*channel, value| {
            channel.* = @intCast((@as(u32, value) * alpha + 127) / 255);
        }
        dst[at + 3] = src[at + 3];
    }
}

fn reduce(image: Image, limit: u32) ?Image {
    const longest = @max(image.width, image.height);
    if (longest <= limit) return image;
    defer image.release();
    const step = (longest + limit - 1) / limit;
    const width = @max(image.width / step, 1);
    const height = @max(image.height / step, 1);
    const out = pages.alloc(u8, @as(usize, width) * height * 4) catch return null;
    for (0..height) |y| for (0..width) |x| {
        const r_end = @min((y + 1) * step, image.height);
        const c_end = @min((x + 1) * step, image.width);
        const n: u32 = @intCast((r_end - y * step) * (c_end - x * step));
        var sum: [4]u32 = @splat(0);
        for (y * step..r_end) |r| for (x * step..c_end) |c| {
            for (&sum, image.data[(r * image.width + c) * 4 ..][0..4]) |*t, ch| t.* += ch;
        };
        for (out[(y * width + x) * 4 ..][0..4], sum) |*ch, t| ch.* = @intCast((t + n / 2) / n);
    };
    return .{ .width = width, .height = height, .data = out };
}

fn pngDecoded(bytes: []const u8, limit: u32) ?Image {
    var reader: PngImage = .{};
    if (png_image_begin_read_from_memory(&reader, bytes.ptr, bytes.len) == 0) return null;
    defer png_image_free(&reader);
    const w = reader.width;
    const h = reader.height;
    if (w < 1 or h < 1 or w > 16384 or h > 16384) return null;
    reader.format = 3;
    const data = pages.alloc(u8, @as(usize, w) * h * 4) catch return null;
    if (png_image_finish_read(&reader, null, data.ptr, 0, null) == 0) {
        pages.free(data);
        return null;
    }
    premultiply(data, data);
    const img: Image = .{ .width = w, .height = h, .data = data };
    return if (limit > 0) reduce(img, limit) else img;
}

fn pngForIco(gpa: Allocator, bytes: []const u8) !formats.Image {
    var reader: PngImage = .{};
    if (png_image_begin_read_from_memory(&reader, bytes.ptr, bytes.len) == 0) {
        return error.InvalidIco;
    }
    defer png_image_free(&reader);
    const w = reader.width;
    const h = reader.height;
    if (w < 1 or h < 1 or w > 16384 or h > 16384) return error.InvalidIco;
    reader.format = 3;
    const rgba = try gpa.alloc(u8, @as(usize, w) * h * 4);
    errdefer gpa.free(rgba);
    if (png_image_finish_read(&reader, null, rgba.ptr, 0, null) == 0) return error.InvalidIco;
    return .{ .width = w, .height = h, .rgba = rgba };
}

fn jpegDecoded(bytes: []const u8, limit: u32) ?Image {
    const decoder = tjInitDecompress() orelse return null;
    defer _ = tjDestroy(decoder);
    const len: c_ulong = @intCast(bytes.len);
    var size: [2]c_int = undefined;
    var kind: [2]c_int = undefined;
    if (tjDecompressHeader3(decoder, bytes.ptr, len, &size[0], &size[1], &kind[0], &kind[1]) != 0) {
        return null;
    }
    if (@min(size[0], size[1]) < 1 or @max(size[0], size[1]) > 16384) return null;
    var wanted = size;
    if (limit > 0) {
        var count: c_int = 0;
        const factors = tjGetScalingFactors(&count);
        var fit: [2]c_int = .{ 0, 0 };
        var least = size;
        const lim: c_int = @intCast(limit);
        for (factors[0..@intCast(count)]) |f| {
            if (f.num > f.denom) continue;
            const sw = @divFloor(size[0] * f.num + f.denom - 1, f.denom);
            const sh = @divFloor(size[1] * f.num + f.denom - 1, f.denom);
            if (sw <= lim and sh <= lim and sw > fit[0]) fit = .{ sw, sh };
            if (sw < least[0]) least = .{ sw, sh };
        }
        wanted = if (fit[0] > 0) fit else least;
    }
    const w = wanted[0];
    const h = wanted[1];
    const total = @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4;
    const data = pages.alloc(u8, total) catch return null;
    if (tjDecompress2(decoder, bytes.ptr, len, data.ptr, w, w * 4, h, 7, 0) != 0) {
        pages.free(data);
        return null;
    }
    const img: Image = .{ .width = @intCast(w), .height = @intCast(h), .data = data };
    return if (limit > 0) reduce(img, limit) else img;
}

fn extraFormat(bytes: []const u8, limit: u32) ?Image {
    if (comptime !kit_options.image_formats) return null;
    const gpa = std.heap.c_allocator;
    const decoded: formats.Image = switch (formats.detectFormat(bytes)) {
        .gif => formats.decodeGif(gpa, bytes) catch return null,
        .ico => formats.decodeIcoWithPng(gpa, bytes, pngForIco) catch return null,
        .webp => formats.decodeWebpLossless(gpa, bytes) catch return null,
        .svg => blk: {
            var arena = std.heap.ArenaAllocator.init(gpa);
            defer arena.deinit();
            const doc = formats.parseSvg(arena.allocator(), bytes) catch return null;
            var tw: u32 = @max(1, @as(u32, @intFromFloat(@ceil(@max(1, doc.width)))));
            var th: u32 = @max(1, @as(u32, @intFromFloat(@ceil(@max(1, doc.height)))));
            if (limit > 0 and @max(tw, th) > limit) {
                const sc = @as(f32, @floatFromInt(limit)) / @as(f32, @floatFromInt(@max(tw, th)));
                tw = @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(tw)) * sc))));
                th = @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(th)) * sc))));
            }
            break :blk formats.rasterizeSvg(gpa, doc, tw, th) catch return null;
        },
        else => return null,
    };
    defer gpa.free(decoded.rgba);
    const data = pages.alloc(u8, decoded.rgba.len) catch return null;
    premultiply(data, decoded.rgba);
    const img: Image = .{ .width = decoded.width, .height = decoded.height, .data = data };
    return if (limit > 0) reduce(img, limit) else img;
}

fn texture(bytes: []const u8) ?[2]u32 {
    if (bytes.len < 128) return null;
    const height = std.mem.readInt(u32, bytes[12..16], .little);
    const width = std.mem.readInt(u32, bytes[16..20], .little);
    const expected = 128 + @as(usize, width) * height * 4;
    if (width < 1 or height < 1 or width > 4096 or height > 4096 or bytes.len != expected) {
        return null;
    }
    return .{ width, height };
}

fn fromBytesLimit(bytes: []const u8, limit: u32) ?Image {
    if (std.mem.startsWith(u8, bytes, "\x89PNG")) return pngDecoded(bytes, limit);
    if (std.mem.startsWith(u8, bytes, "\xff\xd8\xff")) return jpegDecoded(bytes, limit);
    if (std.mem.startsWith(u8, bytes, "DDS ")) {
        const size = texture(bytes) orelse return null;
        return .{ .width = size[0], .height = size[1], .data = bytes[128..], .borrowed = true };
    }
    return extraFormat(bytes, limit);
}

pub fn fromBytes(bytes: []const u8) ?Image {
    return fromBytesLimit(bytes, edge);
}

pub fn fromBytesFullRes(bytes: []const u8) ?Image {
    return fromBytesLimit(bytes, 0);
}

fn jpegFits(bytes: []const u8, limit: u32) bool {
    const decoder = tjInitDecompress() orelse return false;
    defer _ = tjDestroy(decoder);
    var size: [2]c_int = undefined;
    var kind: [2]c_int = undefined;
    const len: c_ulong = @intCast(bytes.len);
    if (tjDecompressHeader3(decoder, bytes.ptr, len, &size[0], &size[1], &kind[0], &kind[1]) != 0) {
        return false;
    }
    return @min(size[0], size[1]) >= 1 and @max(size[0], size[1]) <= @as(c_int, @intCast(limit));
}

pub fn thumbnail(gpa: Allocator, bytes: []const u8, limit: u32) ?[]u8 {
    if (limit < 1) return null;
    if (std.mem.startsWith(u8, bytes, "\xff\xd8\xff") and jpegFits(bytes, limit)) {
        return gpa.dupe(u8, bytes) catch null;
    }
    const whole = fromBytes(bytes) orelse return null;
    const image = reduce(whole, limit) orelse return null;
    defer image.release();
    const handle = tjInitCompress() orelse return null;
    defer _ = tjDestroy(handle);
    var out: ?[*]u8 = null;
    var size: c_ulong = 0;
    const width: c_int = @intCast(image.width);
    const height: c_int = @intCast(image.height);
    const failed = tjCompress2(handle, image.data.ptr, width, 0, height, 7, &out, &size, 2, 85, 0);
    if (failed != 0) return null;
    defer tjFree(out);
    return gpa.dupe(u8, (out orelse return null)[0..size]) catch null;
}

fn map(gpa: Allocator, path: []const u8) ?[]const u8 {
    if (windows) {
        const name = std.unicode.utf8ToUtf16LeAllocZ(gpa, path) catch return null;
        defer gpa.free(name);
        const file = k32.CreateFileW(name, 0x80000000, 1, null, 3, 0x80, null) orelse return null;
        if (@intFromPtr(file) == std.math.maxInt(usize)) return null;
        defer _ = k32.CloseHandle(file);
        var size: i64 = 0;
        if (k32.GetFileSizeEx(file, &size) == 0 or size < 1) return null;
        const mapping = k32.CreateFileMappingW(file, null, 2, 0, 0, null) orelse return null;
        defer _ = k32.CloseHandle(mapping);
        const view = k32.MapViewOfFile(mapping, 4, 0, 0, 0) orelse return null;
        return view[0..@intCast(size)];
    }
    const name = gpa.dupeSentinel(u8, path, 0) catch return null;
    defer gpa.free(name);
    const descriptor = open(name, 0o2000000);
    if (descriptor < 0) return null;
    defer _ = close(descriptor);
    const size = lseek(descriptor, 0, 2);
    if (size < 1) return null;
    const address = mmap(null, @intCast(size), 1, 2, descriptor, 0) orelse return null;
    if (@intFromPtr(address) == std.math.maxInt(usize)) return null;
    return @as([*]const u8, @ptrCast(address))[0..@intCast(size)];
}

fn unmap(whole: []const u8) void {
    if (windows) {
        _ = k32.UnmapViewOfFile(whole.ptr);
    } else _ = munmap(@ptrCast(@constCast(whole.ptr)), whole.len);
}

pub fn fromFile(gpa: Allocator, path: []const u8) ?Image {
    return fromFileLimit(gpa, path, edge);
}

pub fn fromFileFullRes(gpa: Allocator, path: []const u8) ?Image {
    return fromFileLimit(gpa, path, 0);
}

fn fromFileLimit(gpa: Allocator, path: []const u8, limit: u32) ?Image {
    const whole = map(gpa, path) orelse return null;
    if (std.mem.startsWith(u8, whole, "DDS ")) if (texture(whole)) |size| return .{
        .width = size[0],
        .height = size[1],
        .data = whole[128..],
        .mapping = whole,
    };
    defer unmap(whole);
    return fromBytesLimit(whole, limit);
}

pub fn fromPixels(rgba: []const u8, width: u32, height: u32, row: u32) ?Image {
    return fromPixelsLimit(rgba, width, height, row, edge);
}

pub fn fromPixelsFullRes(rgba: []const u8, width: u32, height: u32, row: u32) ?Image {
    return fromPixelsLimit(rgba, width, height, row, 0);
}

fn fromPixelsLimit(rgba: []const u8, width: u32, height: u32, row: u32, limit: u32) ?Image {
    const span = @as(usize, width) * 4;
    if (width < 1 or height < 1 or row < span) return null;
    if (rgba.len < @as(usize, row) * (height - 1) + span) return null;
    const data = pages.alloc(u8, span * height) catch return null;
    const line = width * 4;
    for (0..height) |y| premultiply(data[y * line ..][0..line], rgba[y * row ..][0..line]);
    const img: Image = .{ .width = width, .height = height, .data = data };
    return if (limit > 0) reduce(img, limit) else img;
}

test "thumbnail downscales oversized JPEGs and keeps small JPEGs" {
    const gpa = std.testing.allocator;
    var pixels: [64 * 64 * 4]u8 = undefined;
    for (0..64 * 64) |i| {
        pixels[i * 4] = @intCast((i * 3) & 0xff);
        pixels[i * 4 + 1] = @intCast((i * 5) & 0xff);
        pixels[i * 4 + 2] = @intCast((i * 7) & 0xff);
        pixels[i * 4 + 3] = 255;
    }
    const enc = tjInitCompress() orelse return error.TestUnexpectedResult;
    defer _ = tjDestroy(enc);
    var raw: ?[*]u8 = null;
    var len: c_ulong = 0;
    const status = tjCompress2(enc, &pixels, 64, 0, 64, 7, &raw, &len, 2, 85, 0);
    try std.testing.expectEqual(@as(c_int, 0), status);
    defer tjFree(raw);
    const src = raw.?[0..len];

    const small = thumbnail(gpa, src, 16) orelse return error.TestUnexpectedResult;
    defer gpa.free(small);
    try std.testing.expect(std.mem.startsWith(u8, small, "\xff\xd8\xff"));
    const decoded = fromBytes(small) orelse return error.TestUnexpectedResult;
    defer decoded.release();
    try std.testing.expect(decoded.width >= 1 and decoded.width <= 16);
    try std.testing.expect(decoded.height >= 1 and decoded.height <= 16);

    const kept = thumbnail(gpa, small, 16) orelse return error.TestUnexpectedResult;
    defer gpa.free(kept);
    try std.testing.expectEqualSlices(u8, small, kept);
}

test "fromBytes decodes SVG and GIF seamlessly when image_formats is enabled" {
    if (comptime !kit_options.image_formats) return;
    const svg_bytes =
        \\<svg viewBox="0 0 16 16" width="16" height="16">
        \\  <rect x="0" y="0" width="16" height="16" fill="#ff0000"/>
        \\</svg>
    ;
    const svg_img = fromBytes(svg_bytes) orelse return error.TestUnexpectedResult;
    defer svg_img.release();
    try std.testing.expectEqual(@as(u32, 16), svg_img.width);
    try std.testing.expectEqual(@as(u32, 16), svg_img.height);
    try std.testing.expectEqual(@as(u8, 255), svg_img.data[0]);
    try std.testing.expectEqual(@as(u8, 255), svg_img.data[3]);

    const gif_bytes = [_]u8{
        'G',  'I',  'F',  '8',  '9',  'a',
        2,    0,    1,    0,    0x80, 0,    0,
        0,    255,  0,    0,    0,    255,
        0x2c, 0,    0,    0,    0,    2,    0,    1,    0,    0,
        2,    2,    0x44, 0x0a, 0,
        0x3b,
    };
    const gif_img = fromBytes(&gif_bytes) orelse return error.TestUnexpectedResult;
    defer gif_img.release();
    try std.testing.expectEqual(@as(u32, 2), gif_img.width);
    try std.testing.expectEqual(@as(u32, 1), gif_img.height);
    try std.testing.expectEqualSlices(u8, &.{ 0, 255, 0, 255 }, gif_img.data[0..4]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, gif_img.data[4..8]);
}

test {
    _ = formats;
}
