// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const opts = @import("kit_options");

pub const Features = struct {
    lean: bool = false,
    glass: bool = true,
    surfaces: bool = true,
    rich_text: bool = true,
    markdown: bool = true,
    code_view: bool = true,
    diff_view: bool = true,
    terminal: bool = true,
    charts: bool = true,
    overlays_extra: bool = true,
    widgets_extra: bool = true,
    image_formats: bool = true,
    webview_multi: bool = true,
};

pub const active: Features = .{
    .lean = opts.lean,
    .glass = opts.glass,
    .surfaces = opts.surfaces,
    .rich_text = opts.rich_text,
    .markdown = opts.markdown,
    .code_view = opts.code_view,
    .diff_view = opts.diff_view,
    .terminal = opts.terminal,
    .charts = opts.charts,
    .overlays_extra = opts.overlays_extra,
    .widgets_extra = opts.widgets_extra,
    .image_formats = opts.image_formats,
    .webview_multi = opts.webview_multi,
};

test "active feature struct matches build options" {
    try std.testing.expectEqual(opts.glass, active.glass);
    try std.testing.expectEqual(opts.markdown, active.markdown);
    try std.testing.expectEqual(opts.charts, active.charts);
    try std.testing.expectEqual(opts.image_formats, active.image_formats);
}
