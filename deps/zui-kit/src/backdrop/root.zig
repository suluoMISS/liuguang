// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const c = @import("wayland");

pub const Plane = struct { fd: i32, offset: u32, stride: u32 };

pub const Image = struct {
    width: i32,
    height: i32,
    format: u32,
    modifier: u64,
    planes: []const Plane,
    context: ?*anyopaque,
    released: *const fn (?*anyopaque) void,
};

pub const Buffer = struct {
    allocator: std.mem.Allocator,
    handle: *c.struct_wl_buffer,
    width: i32,
    context: ?*anyopaque,
    released: *const fn (?*anyopaque) void,

    pub fn destroy(buffer: *Buffer) void {
        c.wl_buffer_destroy(buffer.handle);
        buffer.allocator.destroy(buffer);
    }
};

pub const Surface = struct {
    allocator: std.mem.Allocator,
    display: *c.struct_wl_display,
    registry: ?*c.struct_wl_registry = null,
    compositor: ?*c.struct_wl_compositor = null,
    shell: ?*c.struct_zwlr_layer_shell_v1 = null,
    dmabuf: ?*c.struct_zwp_linux_dmabuf_v1 = null,
    output: ?*c.struct_wl_output = null,
    surface: ?*c.struct_wl_surface = null,
    layer: ?*c.struct_zwlr_layer_surface_v1 = null,
    width: i32 = 0,
    height: i32 = 0,
    scale: i32 = 1,
    refresh_mhz: i32 = 60_000,
    configured: bool = false,
    resized: bool = false,
    closed: bool = false,
    shown: *const fn () void,

    pub fn open(
        allocator: std.mem.Allocator,
        namespace: [*:0]const u8,
        shown: *const fn () void,
    ) !*Surface {
        const display = c.wl_display_connect(null) orelse return error.NoDisplay;
        const surface = allocator.create(Surface) catch |err| {
            c.wl_display_disconnect(display);
            return err;
        };
        surface.* = .{ .allocator = allocator, .display = display, .shown = shown };
        errdefer surface.close();
        surface.registry = c.wl_display_get_registry(display);
        _ = c.wl_registry_add_listener(surface.registry, &registry_listener, surface);
        if (c.wl_display_roundtrip(display) < 0 or c.wl_display_roundtrip(display) < 0) {
            return error.Protocol;
        }
        const compositor = surface.compositor orelse return error.NoCompositor;
        const shell = surface.shell orelse return error.NoLayerShell;
        if (surface.dmabuf == null) return error.NoDmabuf;
        surface.surface = c.wl_compositor_create_surface(compositor);
        const layer = c.zwlr_layer_shell_v1_get_layer_surface(
            shell,
            surface.surface,
            surface.output,
            c.ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND,
            namespace,
        ) orelse return error.Protocol;
        surface.layer = layer;
        _ = c.zwlr_layer_surface_v1_add_listener(layer, &layer_listener, surface);
        const all_edges = c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP |
            c.ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM |
            c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT |
            c.ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT;
        c.zwlr_layer_surface_v1_set_anchor(layer, all_edges);
        c.zwlr_layer_surface_v1_set_exclusive_zone(layer, -1);
        c.wl_surface_commit(surface.surface);
        while (!surface.configured) {
            if (c.wl_display_dispatch(display) < 0 or surface.closed) return error.Protocol;
        }
        surface.resized = false;
        return surface;
    }

    pub fn close(surface: *Surface) void {
        if (surface.layer) |layer| c.zwlr_layer_surface_v1_destroy(layer);
        if (surface.surface) |made| c.wl_surface_destroy(made);
        if (surface.output) |output| c.wl_output_destroy(output);
        if (surface.dmabuf) |dmabuf| c.zwp_linux_dmabuf_v1_destroy(dmabuf);
        if (surface.shell) |shell| c.zwlr_layer_shell_v1_destroy(shell);
        if (surface.compositor) |compositor| c.wl_compositor_destroy(compositor);
        if (surface.registry) |registry| c.wl_registry_destroy(registry);
        c.wl_display_disconnect(surface.display);
        surface.allocator.destroy(surface);
    }

    pub fn fd(surface: *const Surface) i32 {
        return c.wl_display_get_fd(surface.display);
    }

    pub fn dispatch(surface: *Surface) bool {
        return c.wl_display_dispatch(surface.display) >= 0 and !surface.closed;
    }

    pub fn import(surface: *Surface, image: Image) !*Buffer {
        const params = c.zwp_linux_dmabuf_v1_create_params(surface.dmabuf) orelse
            return error.Protocol;
        defer c.zwp_linux_buffer_params_v1_destroy(params);
        for (image.planes, 0..) |plane, index| {
            c.zwp_linux_buffer_params_v1_add(
                params,
                plane.fd,
                @intCast(index),
                plane.offset,
                plane.stride,
                @truncate(image.modifier >> 32),
                @truncate(image.modifier),
            );
        }
        const handle = c.zwp_linux_buffer_params_v1_create_immed(
            params,
            image.width,
            image.height,
            image.format,
            0,
        ) orelse return error.Protocol;
        const buffer = surface.allocator.create(Buffer) catch |err| {
            c.wl_buffer_destroy(handle);
            return err;
        };
        buffer.* = .{
            .allocator = surface.allocator,
            .handle = handle,
            .width = image.width,
            .context = image.context,
            .released = image.released,
        };
        _ = c.wl_buffer_add_listener(handle, &buffer_listener, buffer);
        return buffer;
    }

    pub fn show(surface: *Surface, buffer: *const Buffer) void {
        const scaled = buffer.width == surface.width * surface.scale;
        c.wl_surface_set_buffer_scale(surface.surface, if (scaled) surface.scale else 1);
        c.wl_surface_attach(surface.surface, buffer.handle, 0, 0);
        const max = std.math.maxInt(i32);
        c.wl_surface_damage_buffer(surface.surface, 0, 0, max, max);
        if (c.wl_surface_frame(surface.surface)) |frame| {
            _ = c.wl_callback_add_listener(frame, &frame_listener, surface);
        }
        c.wl_surface_commit(surface.surface);
        _ = c.wl_display_flush(surface.display);
    }
};

fn surfaceOf(data: ?*anyopaque) *Surface {
    return @ptrCast(@alignCast(data));
}

fn global(
    data: ?*anyopaque,
    registry: ?*c.struct_wl_registry,
    name: u32,
    interface: [*c]const u8,
    version: u32,
) callconv(.c) void {
    const surface = surfaceOf(data);
    const text = std.mem.span(interface);
    if (std.mem.eql(u8, text, "wl_compositor") and version >= 4) {
        const bound = c.wl_registry_bind(registry, name, &c.wl_compositor_interface, 4);
        surface.compositor = @ptrCast(bound);
    } else if (std.mem.eql(u8, text, "zwlr_layer_shell_v1")) {
        const bound = c.wl_registry_bind(registry, name, &c.zwlr_layer_shell_v1_interface, 1);
        surface.shell = @ptrCast(bound);
    } else if (std.mem.eql(u8, text, "zwp_linux_dmabuf_v1") and version >= 3) {
        const bound = c.wl_registry_bind(registry, name, &c.zwp_linux_dmabuf_v1_interface, 3);
        surface.dmabuf = @ptrCast(bound);
    } else if (std.mem.eql(u8, text, "wl_output") and version >= 2 and surface.output == null) {
        const raw = c.wl_registry_bind(registry, name, &c.wl_output_interface, 2) orelse return;
        const output: *c.struct_wl_output = @ptrCast(raw);
        surface.output = output;
        _ = c.wl_output_add_listener(output, &output_listener, surface);
    }
}

fn globalRemove(_: ?*anyopaque, _: ?*c.struct_wl_registry, _: u32) callconv(.c) void {}

fn outputGeometry(
    _: ?*anyopaque,
    _: ?*c.struct_wl_output,
    _: i32,
    _: i32,
    _: i32,
    _: i32,
    _: i32,
    _: [*c]const u8,
    _: [*c]const u8,
    _: i32,
) callconv(.c) void {}

fn outputMode(
    data: ?*anyopaque,
    _: ?*c.struct_wl_output,
    flags: u32,
    _: i32,
    _: i32,
    refresh: i32,
) callconv(.c) void {
    if (flags & c.WL_OUTPUT_MODE_CURRENT != 0 and refresh > 0) {
        surfaceOf(data).refresh_mhz = refresh;
    }
}

fn outputDone(_: ?*anyopaque, _: ?*c.struct_wl_output) callconv(.c) void {}

fn outputScale(data: ?*anyopaque, _: ?*c.struct_wl_output, factor: i32) callconv(.c) void {
    surfaceOf(data).scale = @max(1, factor);
}

fn layerConfigure(
    data: ?*anyopaque,
    layer: ?*c.struct_zwlr_layer_surface_v1,
    serial: u32,
    width: u32,
    height: u32,
) callconv(.c) void {
    const surface = surfaceOf(data);
    c.zwlr_layer_surface_v1_ack_configure(layer, serial);
    const next_width: i32 = @intCast(width);
    const next_height: i32 = @intCast(height);
    if (next_width != surface.width or next_height != surface.height) surface.resized = true;
    surface.width = next_width;
    surface.height = next_height;
    surface.configured = true;
}

fn layerClosed(data: ?*anyopaque, _: ?*c.struct_zwlr_layer_surface_v1) callconv(.c) void {
    surfaceOf(data).closed = true;
}

fn bufferRelease(data: ?*anyopaque, _: ?*c.struct_wl_buffer) callconv(.c) void {
    const buffer: *Buffer = @ptrCast(@alignCast(data));
    buffer.released(buffer.context);
}

fn frameDone(data: ?*anyopaque, frame: ?*c.struct_wl_callback, _: u32) callconv(.c) void {
    c.wl_callback_destroy(frame);
    surfaceOf(data).shown();
}

const registry_listener: c.struct_wl_registry_listener = .{
    .global = global,
    .global_remove = globalRemove,
};
const output_listener: c.struct_wl_output_listener = .{
    .geometry = outputGeometry,
    .mode = outputMode,
    .done = outputDone,
    .scale = outputScale,
};
const layer_listener: c.struct_zwlr_layer_surface_v1_listener = .{
    .configure = layerConfigure,
    .closed = layerClosed,
};
const buffer_listener: c.struct_wl_buffer_listener = .{ .release = bufferRelease };
const frame_listener: c.struct_wl_callback_listener = .{ .done = frameDone };

test "linux backdrop surface and buffer declarations compile" {
    std.testing.refAllDecls(Surface);
    std.testing.refAllDecls(Buffer);
}
