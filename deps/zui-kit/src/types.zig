// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const values = @import("values");
const zui = @import("zui");
const units = @import("units.zig");
const icons = @import("icons.zig");
const glass_mod = @import("glass/glass.zig");
const Painter = @import("paint/painter.zig").Painter;
const Text = @import("text/text.zig").Text;

pub const Rect = units.Rect;
pub const Color = units.Color;
pub const Symbol = icons.Symbol;
pub const LayeredSymbol = icons.LayeredSymbol;
pub const none: u32 = std.math.maxInt(u32);

pub const FontFeature = struct {
    tag: [4]u8,
    value: u32 = 1,

    pub const tnum: FontFeature = .{ .tag = "tnum".* };
    pub const zero: FontFeature = .{ .tag = "zero".* };
    pub const liga: FontFeature = .{ .tag = "liga".* };
};

pub const GridTrack = union(enum) {
    fixed: f32,
    fr: f32,
    auto: void,
    minmax: [2]f32,
};

pub const GridSpec = struct {
    columns: []const GridTrack = &.{},
    rows: []const GridTrack = &.{},
    col_gap: f32 = 0,
    row_gap: f32 = 0,
    auto_row: f32 = 0,
};

pub const SubmitMode = enum(u8) {
    newline_only,
    enter_submits,
    mod_enter_submits,
};

pub const State = values.State;
pub const Event = values.Event;
pub const Input = values.Input;
pub const ImageFit = values.ImageFit;
pub const TextAlign = values.TextAlign;
pub const TextDirection = values.TextDirection;
pub const WritingMode = values.WritingMode;
pub const DropAxis = values.DropAxis;
pub const DragTarget = values.DragTarget;
pub const FilePickerMode = values.FilePickerMode;
pub const LocalSuggestionSource = values.LocalSuggestionSource;
pub const ColorStop = values.ColorStop;
pub const Gradient = values.Gradient;
pub const Shadow = values.Shadow;
pub const Transition = values.Transition;
pub const Entrance = values.Entrance;
pub const Hover = values.Hover;
pub const TransformTimeline = values.TransformTimeline;
pub const Motion = values.Motion;
pub const RangePaint = values.RangePaint;
pub const DragDrop = values.DragDrop;
pub const ScrollFollow = values.ScrollFollow;
pub const Sticky = values.Sticky;
pub const ChoiceOption = values.ChoiceOption;
pub const FilePickerFilter = values.FilePickerFilter;
pub const FilePickerSave = values.FilePickerSave;
pub const FilePickerSelection = values.FilePickerSelection;
pub const PopupKeyboard = values.PopupKeyboard;
pub const Suggestions = values.Suggestions;
pub const WindowAnchor = values.WindowAnchor;
pub const WindowRange = values.WindowRange;
pub const WindowColumn = values.WindowColumn;
pub const WindowList = values.WindowList;
pub const Modifier = values.Modifier;
pub const ShortcutAction = values.ShortcutAction;
pub const Shortcut = values.Shortcut;
pub const named_keys = values.named_keys;

pub const Paint = struct {
    edge_fade: [4]f32 = @splat(0),
    edge_fade_percent: [4]f32 = @splat(0),
    image: ?[]const u8 = null,
    image_fit: ImageFit = .fill,
    symbol: ?Symbol = null,
    polyline: []const [2]f32 = &.{},
    gradients: []const Gradient = &.{},
    shadow: ?Shadow = null,
    font_weight: ?u16 = null,
    font_families: []const []const u8 = &.{},
    line_height: ?f32 = null,
    letter_spacing: ?f32 = null,
    text_align: TextAlign = .start,
    tooltip: bool = false,
    magnify: bool = false,
    z_index: i32 = 0,
    range: ?RangePaint = null,
    hide_label: bool = false,
    pan_surface: bool = false,
    focused: bool = false,
    focus_revision: u64 = 0,
    disabled: bool = false,
    overlay: ?[4]f32 = null,
    ease: ?Transition = null,
    thumb: bool = false,
    hide_lift: bool = false,
    hover_ink: ?Color = null,
    disabled_alpha: ?f32 = null,
    blur: f32 = 0,
    backdrop_blur: f32 = 0,
    tone: ?[2]f32 = null,
    font_features: []const FontFeature = &.{},
    italic: bool = false,
    glass: ?*const glass_mod.Options = null,
    progressive_blur: ?*const glass_mod.ProgressiveOptions = null,
    theme_wave: ?*const zui.ThemeWave = null,
    layered_symbol: ?*const LayeredSymbol = null,
    full_res_image: bool = false,
};

pub const Style = struct {
    drag_drop: ?DragDrop = null,
    files_drop: bool = false,
    width: ?f32 = null,
    height: ?f32 = null,
    max_height: ?f32 = null,
    max_width: ?f32 = null,
    position: ?[2]f32 = null,
    translation: ?[2]f32 = null,
    scale: ?[2]f32 = null,
    origin: ?[2]f32 = null,
    inset: ?[4]?f32 = null,
    width_percent: ?f32 = null,
    height_percent: ?f32 = null,
    paint: ?*const Paint = null,
    motion: ?*const Motion = null,
    clip: bool = false,
    scroll_y: bool = false,
    scroll_x: bool = false,
    hide_scroll_bar: bool = false,
    scroll_follow: ?ScrollFollow = null,
    writing_mode: WritingMode = .horizontal,
    sticky: ?Sticky = null,
    grow: f32 = 0,
    center: bool = false,
    row: bool = false,
    wrap: bool = false,
    text_wrap: bool = false,
    full_width: bool = false,
    fit: bool = false,
    gap: f32 = 0,
    padding: [2]f32 = @splat(0),
    padding_edges: ?[4]f32 = null,
    min_width: f32 = 0,
    min_height: f32 = 0,
    shrink: f32 = 1,
    grid: ?*const GridSpec = null,
    grid_col_span: u16 = 1,
    grid_row_span: u16 = 1,
    radius: f32 = 0,
    border: f32 = 0,
    font_size: f32 = 13,
    foreground: Color = @splat(1),
    background: Color = @splat(0),
    border_color: Color = @splat(0),
    corners: ?[4]f32 = null,
    focus_width: ?f32 = null,
    rotation: ?f32 = null,
};

pub const CustomWidget = struct {
    context: ?*const anyopaque = null,
    measure: ?*const fn (?*const anyopaque, avail: [2]f32) [2]f32 = null,
    draw: *const fn (?*const anyopaque, *Painter, *Text, Rect, State) void,
};

pub const Widget = union(enum(u16)) {
    container: void,
    window_list: WindowList,
    window_surface: struct { show_host_controls: bool = false, close: bool = false },
    surface: []const u8,
    gesture: struct { pointer: bool = false, wheel: bool = false, keyboard: bool = false },
    text: []const u8,
    button: []const u8,
    item: []const u8,
    file_picker: struct {
        label: []const u8 = "",
        mode: FilePickerMode = .file,
        selection: FilePickerSelection = .paths,
        save: ?FilePickerSave = null,
    },
    choice: struct {
        label: []const u8 = "",
        options: []const ChoiceOption = &.{},
        selected: ?[]const u8 = null,
    },
    menu: struct {
        label: []const u8 = "",
        options: []const ChoiceOption = &.{},
        selected: ?[]const u8 = null,
    },
    popup: struct {
        label: []const u8 = "",
        open: bool = false,
        keyboard: ?PopupKeyboard = null,
    },
    text_input: struct {
        label: []const u8 = "",
        value: []const u8 = "",
        secret: bool = false,
        edit_on_change: bool = false,
        submit: ?[]const u8 = null,
        suggestions: ?Suggestions = null,
    },
    text_area: struct {
        label: []const u8 = "",
        value: []const u8 = "",
        rows: u16 = 3,
        min_rows: u16 = 0,
        max_rows: u16 = 0,
        submit_mode: SubmitMode = .newline_only,
    },
    toggle: struct { label: []const u8 = "", checked: bool = false },
    drag_region: struct { label: []const u8 = "", target: DragTarget = .window },
    image: struct {
        url: []const u8 = "",
        alt: []const u8 = "",
        flip_y: bool = false,
        opacity: f32 = 1,
    },
    range: struct {
        label: []const u8 = "",
        value: f64 = 0,
        min: f64 = 0,
        max: f64 = 1,
        step: f64 = 0,
        interactive: bool = true,
    },
    custom: CustomWidget,
};

pub const Node = struct {
    id: []const u8,
    parent: u32 = none,
    end: u32 = 0,
    widget: Widget = .container,
    style: *const Style,
    label: []const u8 = "",
    row: u64 = 0,
    order: i64 = -1,
    enabled: bool = true,
    selected: bool = false,
    active: bool = false,
    interactive: bool = false,
    user_data: usize = 0,
    language: []const u8 = "",
    text_scale: f32 = 1,
    tip: []const u8 = "",
};
