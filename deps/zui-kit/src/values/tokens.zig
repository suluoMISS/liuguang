// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const t = @import("root.zig");

pub const Theme = struct {
    background: [4]f32 = .{ 0.06, 0.06, 0.07, 1 },
    veil: [4]f32 = .{ 0.06, 0.06, 0.07, 1 },
    card: [4]f32 = .{ 0.12, 0.12, 0.14, 1 },
    popover: [4]f32 = .{ 0.13, 0.13, 0.15, 1 },
    border: [4]f32 = .{ 1, 1, 1, 0.12 },
    border_strong: [4]f32 = .{ 1, 1, 1, 0.22 },
    text: [4]f32 = .{ 0.94, 0.94, 0.96, 1 },
    text_secondary: [4]f32 = .{ 0.74, 0.74, 0.78, 1 },
    muted: [4]f32 = .{ 0.56, 0.56, 0.60, 1 },
    dim: [4]f32 = .{ 0.44, 0.44, 0.48, 1 },
    accent: [4]f32 = .{ 0.35, 0.62, 0.98, 1 },
    on_accent: [4]f32 = .{ 0.05, 0.06, 0.08, 1 },
    accent_line: [4]f32 = .{ 0.35, 0.62, 0.98, 0.65 },
    accent_subtle: [4]f32 = .{ 0.35, 0.62, 0.98, 0.16 },
    rail: [4]f32 = .{ 1, 1, 1, 0.18 },
    knob: [4]f32 = .{ 0.94, 0.94, 0.96, 1 },
};

pub const dark_theme: Theme = .{};
pub const light_theme: Theme = .{
    .background = .{ 0.96, 0.96, 0.97, 1 },
    .veil = .{ 0.96, 0.96, 0.97, 1 },
    .card = .{ 1, 1, 1, 1 },
    .popover = .{ 0.99, 0.99, 1, 1 },
    .border = .{ 0, 0, 0, 0.12 },
    .border_strong = .{ 0, 0, 0, 0.22 },
    .text = .{ 0.10, 0.10, 0.12, 1 },
    .text_secondary = .{ 0.28, 0.28, 0.32, 1 },
    .muted = .{ 0.46, 0.46, 0.50, 1 },
    .dim = .{ 0.58, 0.58, 0.62, 1 },
    .accent = .{ 0.14, 0.44, 0.88, 1 },
    .on_accent = .{ 1, 1, 1, 1 },
    .accent_line = .{ 0.14, 0.44, 0.88, 0.55 },
    .accent_subtle = .{ 0.14, 0.44, 0.88, 0.12 },
    .rail = .{ 0, 0, 0, 0.18 },
    .knob = .{ 1, 1, 1, 1 },
};

pub const Type = struct { size: f32, weight: u16, line_height: f32, tracking: f32 = 0 };

pub const font = struct {
    pub const display: Type = .{ .size = 30, .weight = 700, .line_height = 34.5, .tracking = -0.3 };
    pub const heading: Type = .{ .size = 24, .weight = 700, .line_height = 30, .tracking = -0.24 };
    pub const title: Type = .{ .size = 20, .weight = 600, .line_height = 26 };
    pub const section: Type = .{ .size = 16, .weight = 600, .line_height = 20.8 };
    pub const body_strong: Type = .{ .size = 13, .weight = 500, .line_height = 18.85 };
    pub const body: Type = .{ .size = 13, .weight = 400, .line_height = 18.85 };
    pub const secondary: Type = .{ .size = 12, .weight = 400, .line_height = 16.8 };
    pub const label: Type = .{ .size = 11, .weight = 500, .line_height = 14.3, .tracking = 0.66 };
    pub const readout: Type = .{ .size = 11, .weight = 500, .line_height = 14.3 };
    pub const micro: Type = .{ .size = 10, .weight = 600, .line_height = 12, .tracking = 1 };
    pub const count: Type = .{ .size = 12, .weight = 500, .line_height = 12 };
    pub const Families = []const []const u8;
    pub const ui: Families = &.{ "Inter", "Noto Sans SC", "Noto Sans CJK SC", "Microsoft YaHei" };
    pub const jp: Families = &.{ "Noto Sans JP", "Noto Sans CJK JP", "Yu Gothic" };
    pub const mono: Families = &.{ "JetBrains Mono", "IBM Plex Mono", "monospace" };
    pub const center_to_baseline: f32 = 0.36;
    pub const line_height: f32 = 1.6;
};

pub const space = struct {
    pub const s1: f32 = 4;
    pub const s2: f32 = 8;
    pub const s3: f32 = 12;
    pub const s4: f32 = 16;
    pub const s6: f32 = 24;
    pub const s8: f32 = 32;
    pub const s12: f32 = 48;
};

pub const opacity = struct {
    pub const disabled: f32 = 0.45;
};

pub const glass = struct {
    pub const low: f32 = 0.5;
    pub const balanced: f32 = 1;
    pub const strong: f32 = 1.5;
};

pub const radius = struct {
    pub const xs: f32 = 2;
    pub const tick: f32 = 3;
    pub const sm: f32 = 4;
    pub const md: f32 = 6;
    pub const lg: f32 = 10;
    pub const xl: f32 = 14;
    pub const xxl: f32 = 20;
    pub const full: f32 = 9999;
};

pub const size = struct {
    pub const menu: f32 = 232;
    pub const context_menu: f32 = 216;
    pub const submenu: f32 = 200;
    pub const button_chrome: f32 = 28;
    pub const toggle_chrome: f32 = 44;
    pub const lead_icon: f32 = 16;
    pub const lead_room: f32 = 24;
};

pub const Shadows = struct {
    ring: t.Shadow,
    card: t.Shadow,
    lift: t.Shadow,
    float: t.Shadow,
    thumb: t.Shadow,
    action: t.Shadow,
    edge: ?t.Shadow,
};

pub const Layers = struct {
    card: ?t.Shadow = null,
    lift: ?t.Shadow = null,
    thumb: ?t.Shadow = null,
    segment: ?t.Shadow = null,
};

pub const motion = struct {
    pub const curve: [4]f64 = .{ 0.2, 0.7, 0.2, 1 };
    pub const quick: t.Transition = .{ .cubic = .{ .duration_ms = 150, .control = curve } };
    pub const pop: t.Transition = .{ .cubic = .{ .duration_ms = 160, .control = curve } };
    pub const base: t.Transition = .{ .cubic = .{ .duration_ms = 200, .control = curve } };
    pub const slide: t.Transition = .{ .cubic = .{ .duration_ms = 250, .control = curve } };
    pub const lift: t.Transition = .{ .cubic = .{ .duration_ms = 280, .control = curve } };
    pub const fade: t.Transition = .{ .cubic = .{ .duration_ms = 300, .control = curve } };
    pub const layout: t.Transition = .{ .cubic = .{ .duration_ms = 340, .control = curve } };
    pub const scroll: t.Transition = .{ .cubic = .{ .duration_ms = 600, .control = curve } };
    pub const plain: [4]f64 = .{ 0, 0, 1, 1 };
    pub const css: [4]f64 = .{ 0.25, 0.1, 0.25, 1 };
    pub const tint: t.Transition = .{ .cubic = .{ .duration_ms = 150, .control = plain } };
    pub const ring: t.Transition = .{ .cubic = .{ .duration_ms = 200, .control = plain } };
};

const knob_ink: [4]f32 = .{ 0, 0, 0, 0.3 };
const drop_ink: [4]f32 = .{ 0, 0, 0, 0.35 };
const thumb_sh: t.Shadow = .{ .color = drop_ink, .offset = .{ 0, 1 }, .blur = 3, .spread = 0 };
const act_sh: t.Shadow = .{ .color = drop_ink, .offset = .{ 0, 6 }, .blur = 16, .spread = 0 };

pub const shadow = struct {
    pub const knob: t.Shadow = .{ .color = knob_ink, .offset = .{ 0, 1 }, .blur = 3, .spread = 0 };
    pub const dark: Shadows = .{
        .ring = .{ .color = .{ 1, 1, 1, 0.07 }, .offset = .{ 0, 0 }, .blur = 0, .spread = 1 },
        .card = .{ .color = .{ 0, 0, 0, 0.6 }, .offset = .{ 0, 8 }, .blur = 20, .spread = 0 },
        .lift = .{ .color = .{ 0, 0, 0, 0.8 }, .offset = .{ 0, 16 }, .blur = 32, .spread = 0 },
        .float = .{ .color = .{ 0, 0, 0, 0.7 }, .offset = .{ 0, 12 }, .blur = 32, .spread = 0 },
        .thumb = thumb_sh,
        .action = act_sh,
        .edge = .{ .color = .{ 1, 1, 1, 0.04 }, .offset = .{ 0, 1 }, .blur = 0, .spread = 0 },
    };
    pub const glass_shadows: Shadows = .{
        .ring = .{ .color = .{ 1, 1, 1, 0.16 }, .offset = .{ 0, 0 }, .blur = 0, .spread = 1 },
        .card = .{ .color = .{ 0, 0, 0, 0.35 }, .offset = .{ 0, 10 }, .blur = 28, .spread = 0 },
        .lift = .{ .color = .{ 0, 0, 0, 0.45 }, .offset = .{ 0, 18 }, .blur = 40, .spread = 0 },
        .float = .{ .color = .{ 0, 0, 0, 0.35 }, .offset = .{ 0, 24 }, .blur = 48, .spread = 0 },
        .thumb = thumb_sh,
        .action = act_sh,
        .edge = .{ .color = .{ 1, 1, 1, 0.22 }, .offset = .{ 0, 1 }, .blur = 0, .spread = 0 },
    };
    const dusk: [3]f32 = .{ 0.08, 0.07, 0.05 };
    pub const light: Shadows = .{
        .ring = .{ .color = .{ 0, 0, 0, 0.06 }, .offset = .{ 0, 0 }, .blur = 0, .spread = 1 },
        .card = .{ .color = dusk ++ [_]f32{0.1}, .offset = .{ 0, 6 }, .blur = 18, .spread = 0 },
        .lift = .{ .color = dusk ++ [_]f32{0.16}, .offset = .{ 0, 14 }, .blur = 32, .spread = 0 },
        .float = .{ .color = dusk ++ [_]f32{0.14}, .offset = .{ 0, 12 }, .blur = 32, .spread = 0 },
        .thumb = .{ .color = dusk ++ [_]f32{0.25}, .offset = .{ 0, 1 }, .blur = 3, .spread = 0 },
        .action = .{ .color = dusk ++ [_]f32{0.25}, .offset = .{ 0, 6 }, .blur = 16, .spread = 0 },
        .edge = null,
    };
    pub const under: Layers = .{
        .card = .{ .color = dusk ++ [_]f32{0.06}, .offset = .{ 0, 1 }, .blur = 2, .spread = 0 },
        .lift = .{ .color = dusk ++ [_]f32{0.06}, .offset = .{ 0, 2 }, .blur = 4, .spread = 0 },
        .thumb = .{ .color = dusk ++ [_]f32{0.12}, .offset = .{ 0, 0 }, .blur = 0, .spread = 1 },
        .segment = .{ .color = dusk ++ [_]f32{0.12}, .offset = .{ 0, 1 }, .blur = 2, .spread = 0 },
    };
};

pub const Look = struct {
    shadows: Shadows = shadow.dark,
    under: Layers = .{},
    seam: bool = false,
    grid: [2]f32 = .{ 24, 32 },
};

pub const look = struct {
    pub const dark: Look = .{ .shadows = shadow.dark };
    pub const glass_look: Look = .{ .shadows = shadow.glass_shadows };
    pub const light: Look = .{
        .shadows = shadow.light,
        .under = shadow.under,
        .seam = true,
        .grid = .{ 28, 36 },
    };
};

pub fn rgba(word: u32) [4]f32 {
    const bytes: [4]u8 = @bitCast(std.mem.nativeToBig(u32, word));
    const channels: @Vector(4, f32) = @floatFromInt(@as(@Vector(4, u8), bytes));
    return channels / @as(@Vector(4, f32), @splat(255));
}
