// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const backdrop = @import("backdrop");
const wpe = @import("wpe.zig");
const c = wpe.c;

const IoFunc = *const fn (c_int, c.GIOCondition, c.gpointer) callconv(.c) c.gboolean;
extern fn g_unix_fd_add(
    fd: c_int,
    condition: c.GIOCondition,
    function: IoFunc,
    user_data: c.gpointer,
) c.guint;
extern fn g_source_remove(tag: c.guint) c.gboolean;

const buffer_key = "zui-backdrop-buffer";
const instance_key = "zui-backdrop-instance";
const max_slots = 16;

var slots: [max_slots]?*Instance = @splat(null);

fn slotShown(comptime i: usize) *const fn () void {
    return &struct {
        fn call() void {
            if (slots[i]) |inst| inst.onShown();
        }
    }.call;
}

const slot_fns = blk: {
    var fns: [max_slots]*const fn () void = undefined;
    for (0..max_slots) |i| fns[i] = slotShown(i);
    break :blk fns;
};

fn claimSlot(inst: *Instance) !usize {
    if (inst.slot) |existing| return existing;
    for (&slots, 0..) |*slot, i| {
        if (slot.* == null) {
            slot.* = inst;
            inst.slot = i;
            return i;
        }
    }
    return error.TooManyInstances;
}

pub const Instance = struct {
    surface: ?*backdrop.Surface = null,
    screen: ?*c.WPEScreen = null,
    view: ?*c.WPEView = null,
    toplevel: ?*c.WPEToplevel = null,
    lost: ?*const fn () void = null,
    pending: ?*c.WPEBuffer = null,
    fd_source: c.guint = 0,
    slot: ?usize = null,

    pub fn display(
        inst: *Instance,
        namespace: [*:0]const u8,
        classes: wpe.Classes,
    ) !?*c.WPEDisplay {
        const idx = try claimSlot(inst);
        errdefer {
            slots[idx] = null;
            inst.slot = null;
        }
        const opened = try backdrop.Surface.open(std.heap.c_allocator, namespace, slot_fns[idx]);
        inst.surface = opened;
        inst.screen = wpe.headlessScreen(
            classes,
            opened.width,
            opened.height,
            @floatFromInt(opened.scale),
            @min(opened.refresh_mhz, 60_000),
            render,
        );
        return c.wpe_display_headless_new();
    }

    pub fn attach(
        inst: *Instance,
        wpe_view: ?*c.WPEView,
        top: ?*c.WPEToplevel,
        on_lost: *const fn () void,
    ) void {
        const opened = inst.surface orelse return;
        inst.view = wpe_view;
        inst.toplevel = top;
        inst.lost = on_lost;
        if (wpe_view) |v| c.g_object_set_data(@ptrCast(v), instance_key, inst);
        _ = c.wpe_toplevel_resize(top, opened.width, opened.height);
        c.wpe_toplevel_scale_changed(top, @floatFromInt(opened.scale));
        const cond = c.G_IO_IN | c.G_IO_ERR | c.G_IO_HUP;
        inst.fd_source = g_unix_fd_add(opened.fd(), cond, ready, inst);
    }

    pub fn close(inst: *Instance) void {
        if (inst.fd_source != 0) {
            _ = g_source_remove(inst.fd_source);
            inst.fd_source = 0;
        }
        if (inst.view) |v| c.g_object_set_data(@ptrCast(v), instance_key, null);
        if (inst.surface) |s| s.close();
        if (inst.slot) |idx| slots[idx] = null;
        inst.* = .{};
    }

    fn onShown(inst: *Instance) void {
        const target = inst.pending orelse return;
        inst.pending = null;
        c.wpe_view_buffer_rendered(inst.view, target);
    }

    fn imported(
        inst: *Instance,
        opened: *backdrop.Surface,
        buffer: *c.WPEBuffer,
    ) ?*backdrop.Buffer {
        c.g_object_set_data(@ptrCast(buffer), instance_key, inst);
        if (c.g_object_get_data(@ptrCast(buffer), buffer_key)) |cached| {
            return @ptrCast(@alignCast(cached));
        }
        const dmabuf_type = c.wpe_buffer_dma_buf_get_type();
        if (c.g_type_check_instance_is_a(@ptrCast(buffer), dmabuf_type) == 0) return null;
        const dmabuf: *c.WPEBufferDMABuf = @ptrCast(buffer);
        var planes: [4]backdrop.Plane = undefined;
        const count = @min(@as(usize, c.wpe_buffer_dma_buf_get_n_planes(dmabuf)), planes.len);
        for (planes[0..count], 0..) |*plane, index| {
            const at: c.guint = @intCast(index);
            plane.* = .{
                .fd = c.wpe_buffer_dma_buf_get_fd(dmabuf, at),
                .offset = c.wpe_buffer_dma_buf_get_offset(dmabuf, at),
                .stride = c.wpe_buffer_dma_buf_get_stride(dmabuf, at),
            };
        }
        const made = opened.import(.{
            .width = c.wpe_buffer_get_width(buffer),
            .height = c.wpe_buffer_get_height(buffer),
            .format = c.wpe_buffer_dma_buf_get_format(dmabuf),
            .modifier = c.wpe_buffer_dma_buf_get_modifier(dmabuf),
            .planes = planes[0..count],
            .context = buffer,
            .released = released,
        }) catch return null;
        c.g_object_set_data_full(@ptrCast(buffer), buffer_key, made, destroyBuffer);
        return made;
    }
};

pub var default_instance: Instance = .{};

pub fn display(namespace: [*:0]const u8, classes: wpe.Classes) !?*c.WPEDisplay {
    return default_instance.display(namespace, classes);
}

pub fn attach(wpe_view: ?*c.WPEView, top: ?*c.WPEToplevel, on_lost: *const fn () void) void {
    default_instance.attach(wpe_view, top, on_lost);
}

fn ready(_: c_int, _: c.GIOCondition, data: c.gpointer) callconv(.c) c.gboolean {
    const inst: *Instance = if (data) |p| @ptrCast(@alignCast(p)) else &default_instance;
    const opened = inst.surface orelse return 0;
    if (!opened.dispatch()) {
        if (inst.lost) |report| report();
        return 0;
    }
    if (opened.resized) {
        opened.resized = false;
        c.wpe_screen_set_size(inst.screen, opened.width, opened.height);
        _ = c.wpe_toplevel_resize(inst.toplevel, opened.width, opened.height);
    }
    return 1;
}

fn released(context: ?*anyopaque) void {
    const buffer: *c.WPEBuffer = @ptrCast(@alignCast(context));
    const raw = c.g_object_get_data(@ptrCast(buffer), instance_key);
    const inst: *Instance = if (raw) |p| @ptrCast(@alignCast(p)) else &default_instance;
    c.wpe_view_buffer_released(inst.view, buffer);
}

fn destroyBuffer(data: c.gpointer) callconv(.c) void {
    const buffer: *backdrop.Buffer = @ptrCast(@alignCast(data));
    buffer.destroy();
}

fn render(
    wpe_view: ?*c.WPEView,
    buffer: ?*c.WPEBuffer,
    _: [*c]const c.WPERectangle,
    _: c.guint,
    failure: [*c][*c]c.GError,
) callconv(.c) c.gboolean {
    const raw = if (wpe_view) |v| c.g_object_get_data(@ptrCast(v), instance_key) else null;
    const inst: *Instance = if (raw) |p| @ptrCast(@alignCast(p)) else &default_instance;
    const opened = inst.surface orelse return 0;
    const target = buffer orelse return 0;
    const made = inst.imported(opened, target) orelse {
        c.g_set_error_literal(
            failure,
            c.wpe_view_error_quark(),
            c.WPE_VIEW_ERROR_RENDER_FAILED,
            "the background layer cannot show this buffer",
        );
        return 0;
    };
    inst.pending = target;
    opened.show(made);
    return 1;
}
