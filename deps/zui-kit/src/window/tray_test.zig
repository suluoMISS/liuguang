// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const tray = @import("tray.zig");

const Allocator = std.mem.Allocator;
const MenuItem = tray.MenuItem;

pub const open_id: i32 = 3;
pub const exit_id: i32 = 4;

const plain = [_]MenuItem{
    .{ .id = open_id, .label = "Open" },
    .{ .id = exit_id, .label = "Exit" },
};
const grouped = [_]MenuItem{
    .{ .id = open_id, .label = "Open" },
    .{ .id = 200, .label = "Free" },
    .{ .id = 300, .label = "Group", .submenu = true },
    .{ .id = exit_id, .label = "Exit" },
};
const group = [_]MenuItem{.{ .id = 201, .label = "Inner", .enabled = false }};

pub const Model = struct {
    grouped: bool = false,
    events: [8]tray.Event = undefined,
    count: usize = 0,

    pub fn source(model: *Model) tray.MenuSource {
        return .{ .context = model, .children = children };
    }

    pub fn sink(model: *Model) tray.Sink {
        return .{ .context = model, .event = record };
    }

    pub fn options(model: *Model, tip: tray.Tip) tray.Options {
        return .{
            .title = "Zui",
            .id = "zui-kit-check",
            .bus_name = "org.zui.KitCheck",
            .tip = tip,
            .sink = model.sink(),
            .source = model.source(),
            .render_icon = render,
        };
    }

    fn children(context: *anyopaque, _: Allocator, parent: i32) Allocator.Error![]const MenuItem {
        const model: *Model = @ptrCast(@alignCast(context));
        if (parent == 0) return if (model.grouped) &grouped else &plain;
        return if (model.grouped and parent == 300) &group else &.{};
    }

    fn record(context: *anyopaque, which: tray.Event) void {
        const model: *Model = @ptrCast(@alignCast(context));
        model.events[model.count] = which;
        model.count += 1;
    }
};

pub fn render(width: u32, height: u32, pixels: []u8) void {
    @memset(pixels, 0);
    const middle = (height / 2 * width + width / 2) * 4;
    @memset(pixels[middle..][0..4], 255);
}
