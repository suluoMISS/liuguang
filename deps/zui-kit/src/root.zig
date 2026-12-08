// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
pub const units = @import("units.zig");
pub const features = @import("features.zig");
pub const types = @import("types.zig");
pub const tokens = @import("tokens.zig");
pub const icons = @import("icons.zig");
pub const loop = @import("loop");
pub const unicode = @import("unicode");
pub const values = @import("values");
pub const pictures = @import("pictures");
pub const formats = pictures.formats;
pub const zui = @import("zui");
pub const glass = if (features.active.glass) @import("glass/glass.zig") else struct {};
pub const markdown = if (features.active.markdown) @import("markdown/root.zig") else struct {};
pub const charts = if (features.active.charts) @import("charts/charts.zig") else struct {};
pub const widgets = @import("widgets/root.zig");
pub const overlays_extra = if (features.active.overlays_extra)
    @import("overlays/root.zig")
else
    struct {};
pub const grid = if (features.active.widgets_extra) @import("layout/grid.zig") else struct {};
pub const rich = if (features.active.rich_text) @import("text/rich.zig") else struct {};
pub const history = @import("interact/history.zig");
pub const selection = @import("interact/selection.zig");
pub const window = @import("window/window.zig");
pub const dialog = @import("window/dialog.zig");
pub const tray = @import("window/tray.zig");
pub const paint = @import("paint/paint.zig");
pub const text = @import("text/text.zig");
pub const layout = @import("layout/layout.zig");
pub const list = @import("layout/list.zig");
pub const motion = @import("layout/motion.zig");
pub const controls = @import("layout/controls.zig");
pub const interact = @import("interact/interact.zig");
pub const overlays = @import("overlays.zig");
pub const automation = @import("automation.zig");
pub const app = @import("app.zig");
pub const fixtures = @import("fixtures.zig");

pub const Rect = units.Rect;
pub const Color = units.Color;
pub const Node = types.Node;
pub const Style = types.Style;
pub const Paint = types.Paint;
pub const Widget = types.Widget;
pub const CustomWidget = types.CustomWidget;
pub const Symbol = types.Symbol;
pub const Theme = tokens.Theme;
pub const Look = tokens.Look;
pub const EventLoop = loop.EventLoop;
pub const WakerRef = loop.WakerRef;
pub const Watcher = loop.Watcher;
pub const Window = window.Window;
pub const Painter = paint.Painter;
pub const Text = text.Text;
pub const Layout = layout.Layout;
pub const HeightCache = list.HeightCache;
pub const Interact = interact.Interact;
pub const Driver = app.Driver;

test {
    _ = units;
    _ = features;
    _ = icons;
    _ = overlays;
    _ = automation;
    _ = app;
    _ = window.Window;
    _ = @import("window/appearance.zig");
    _ = dialog;
    _ = tray;
    _ = paint;
    _ = paint.decoder;
    _ = text.Text;
    _ = @import("text/lines.zig");
    _ = @import("text/atlas.zig");
    _ = layout;
    _ = @import("layout/layout_test.zig");
    _ = list;
    _ = motion;
    _ = controls;
    _ = @import("layout/popup_test.zig");
    _ = interact;
    _ = @import("interact/pointer.zig");
    _ = @import("interact/keys.zig");
    _ = @import("interact/edit.zig");
    _ = @import("interact/history.zig");
    _ = @import("interact/selection.zig");
    _ = @import("interact/damage.zig");
    if (comptime features.active.glass) _ = glass;
    if (comptime features.active.rich_text) _ = rich;
    if (comptime features.active.markdown) _ = markdown;
    if (comptime features.active.charts) _ = charts;
    if (comptime features.active.overlays_extra) _ = overlays_extra;
    if (comptime features.active.widgets_extra) _ = grid;
    _ = widgets;
}
