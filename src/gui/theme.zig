// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");

pub fn rgba(hex: u32, a: f32) zui.Color {
    const r: f32 = @as(f32, @floatFromInt((hex >> 16) & 0xff)) / 255.0;
    const g: f32 = @as(f32, @floatFromInt((hex >> 8) & 0xff)) / 255.0;
    const b: f32 = @as(f32, @floatFromInt(hex & 0xff)) / 255.0;
    return .{ r, g, b, a };
}

pub fn rgb8(r: u8, g: u8, b: u8, a: f32) zui.Color {
    return .{ @as(f32, @floatFromInt(r)) / 255.0, @as(f32, @floatFromInt(g)) / 255.0, @as(f32, @floatFromInt(b)) / 255.0, a };
}

pub fn mixRgb(base_hex: u32, r2: u8, g2: u8, b2: u8, t: f32, a: f32) zui.Color {
    const r1: f32 = @as(f32, @floatFromInt((base_hex >> 16) & 0xff)) / 255.0;
    const g1: f32 = @as(f32, @floatFromInt((base_hex >> 8) & 0xff)) / 255.0;
    const b1: f32 = @as(f32, @floatFromInt(base_hex & 0xff)) / 255.0;
    const tr: f32 = @as(f32, @floatFromInt(r2)) / 255.0;
    const tg: f32 = @as(f32, @floatFromInt(g2)) / 255.0;
    const tb: f32 = @as(f32, @floatFromInt(b2)) / 255.0;
    return .{
        r1 + (tr - r1) * t,
        g1 + (tg - g1) * t,
        b1 + (tb - b1) * t,
        a,
    };
}

pub const Palette = struct {
    frosted: bool = false,
    accent_r: u8 = 156,
    accent_g: u8 = 136,
    accent_b: u8 = 255,
    accent_bg_r: u8 = 122,
    accent_bg_g: u8 = 92,
    accent_bg_b: u8 = 255,
    /// Exact port of HEAD ui.rs::contrast_safe_accent (Rec.709 lum cap 125 for bg, highlight from original RGB).
    pub fn setDynamicAccent(self: *Palette, r: u8, g: u8, b: u8) void {
        const lum = 0.2126 * @as(f64, @floatFromInt(r)) + 0.7152 * @as(f64, @floatFromInt(g)) + 0.0722 * @as(f64, @floatFromInt(b));
        const sc: f64 = if (lum > 125.0) 125.0 / lum else 1.0;
        self.accent_bg_r = @intFromFloat(std.math.clamp(@round(@as(f64, @floatFromInt(r)) * sc), 0.0, 255.0));
        self.accent_bg_g = @intFromFloat(std.math.clamp(@round(@as(f64, @floatFromInt(g)) * sc), 0.0, 255.0));
        self.accent_bg_b = @intFromFloat(std.math.clamp(@round(@as(f64, @floatFromInt(b)) * sc), 0.0, 255.0));
        self.accent_r = r +| @max((255 - r) / 5, 16);
        self.accent_g = g +| @max((255 - g) / 5, 16);
        self.accent_b = b +| @max((255 - b) / 5, 16);
    }

    pub fn windowBg(self: *const Palette) zui.Color {
        return rgba(0x0b0d14, if (self.frosted) 0.64 else 1.0);
    }
    pub fn sidebarHeaderBg(self: *const Palette) zui.Color {
        return rgba(0x0e111a, if (self.frosted) 0.48 else 1.0);
    }
    pub fn sidebarBg(self: *const Palette) zui.Color {
        return rgba(0x0d1018, if (self.frosted) 0.52 else 1.0);
    }
    pub fn headerBg(self: *const Palette) zui.Color {
        return if (self.frosted) rgba(0x14171e, 0.48) else rgba(0x12151c, 0.96);
    }
    pub fn subToolbarBg(self: *const Palette) zui.Color {
        return rgba(0x0e1119, if (self.frosted) 0.40 else 0.86);
    }
    pub fn subToolbarTray(self: *const Palette) zui.Color {
        return if (self.frosted) rgba(0x13161f, 0.52) else rgba(0x12151e, 0.94);
    }
    pub fn tileWallBg(self: *const Palette) zui.Color {
        return rgba(0x06080d, if (self.frosted) 0.36 else 1.0);
    }
    pub fn detailsBg(self: *const Palette) zui.Color {
        return rgba(0x0f121c, if (self.frosted) 0.56 else 1.0);
    }
    pub fn adwCardBg(self: *const Palette) zui.Color {
        return mixRgb(0x191b22, self.accent_bg_r, self.accent_bg_g, self.accent_bg_b, 0.13, if (self.frosted) 0.66 else 0.84);
    }
    pub fn outputCardBg(self: *const Palette) zui.Color {
        return mixRgb(0x0e111a, self.accent_bg_r, self.accent_bg_g, self.accent_bg_b, 0.06, if (self.frosted) 0.66 else 0.92);
    }
    pub fn accent(self: *const Palette, a: f32) zui.Color {
        return rgb8(self.accent_r, self.accent_g, self.accent_b, a);
    }
    pub fn accentBg(self: *const Palette, a: f32) zui.Color {
        return rgb8(self.accent_bg_r, self.accent_bg_g, self.accent_bg_b, a);
    }
    pub fn switchOn(self: *const Palette) zui.Color {
        return rgb8(
            @intCast((@as(u16, self.accent_r) * 3 + @as(u16, self.accent_bg_r)) / 4),
            @intCast((@as(u16, self.accent_g) * 3 + @as(u16, self.accent_bg_g)) / 4),
            @intCast((@as(u16, self.accent_b) * 3 + @as(u16, self.accent_bg_b)) / 4),
            0.96,
        );
    }
    pub fn sliderFill(self: *const Palette) zui.Color {
        return self.accent(0.92);
    }
    pub fn primaryTop(self: *const Palette) zui.Color {
        return rgb8(self.accent_bg_r +| 22, self.accent_bg_g +| 22, self.accent_bg_b +| 20, 1.0);
    }
    pub fn primaryBot(self: *const Palette) zui.Color {
        return rgb8(self.accent_bg_r, self.accent_bg_g, self.accent_bg_b, 1.0);
    }
    pub fn textPrimary() zui.Color {
        return rgba(0xedf0f7, 1.0);
    }
    pub fn textMuted() zui.Color {
        return rgba(0x9aa4ba, 0.88);
    }
    pub fn textDim() zui.Color {
        return rgba(0x7c869c, 0.82);
    }
    pub fn seam(self: *const Palette) zui.Color {
        return if (self.frosted) rgba(0xffffff, 0.12) else rgba(0xffffff, 0.07);
    }
    pub fn divider() zui.Color {
        return rgba(0xffffff, 0.08);
    }
    pub fn cardDivider() zui.Color {
        return rgba(0xffffff, 0.07);
    }
    pub fn btnFill(self: *const Palette, hovered: bool) zui.Color {
        return if (hovered) rgba(0x262d40, if (self.frosted) 0.84 else 0.94) else rgba(0x1a1f2e, if (self.frosted) 0.74 else 0.88);
    }
    pub fn btnBorder() zui.Color {
        return rgba(0xffffff, 0.10);
    }
    pub fn inputFill(self: *const Palette) zui.Color {
        return rgba(0x151926, if (self.frosted) 0.72 else 0.88);
    }
};

/// Exact port of thumbs.rs::extract_accent_color (chroma-weighted HSL clamp).
pub fn extractAccentColor(rgba_bytes: []const u8) [3]u8 {
    const fallback = [3]u8{ 122, 92, 255 };
    const total = rgba_bytes.len / 4;
    if (total == 0) return fallback;
    const stride = @max(total / 384, 1);
    var sr: f64 = 0;
    var sg: f64 = 0;
    var sb: f64 = 0;
    var ws: f64 = 0;
    var idx: usize = 0;
    while (idx < total) : (idx += stride) {
        const base = idx * 4;
        const a = rgba_bytes[base + 3];
        if (a < 128) continue;
        const af: f64 = @as(f64, @floatFromInt(a)) / 255.0;
        const r = @min(255.0, @as(f64, @floatFromInt(rgba_bytes[base])) / af);
        const g = @min(255.0, @as(f64, @floatFromInt(rgba_bytes[base + 1])) / af);
        const b = @min(255.0, @as(f64, @floatFromInt(rgba_bytes[base + 2])) / af);
        const mx = @max(r, @max(g, b));
        const mn = @min(r, @min(g, b));
        const ch = mx - mn;
        if (mx < 28.0 or ch < 18.0 or (mn > 228.0 and ch < 24.0)) continue;
        const w = ch * (ch / @max(mx, 1.0));
        sr += r * w;
        sg += g * w;
        sb += b * w;
        ws += w;
    }
    if (ws <= 1e-6) return fallback;
    const hsl = rgbToHsl((sr / ws) / 255.0, (sg / ws) / 255.0, (sb / ws) / 255.0);
    return hslToRgb(hsl[0], std.math.clamp(hsl[1], 0.48, 0.78), std.math.clamp(hsl[2], 0.58, 0.68));
}

fn rgbToHsl(r: f64, g: f64, b: f64) [3]f64 {
    const mx = @max(r, @max(g, b));
    const mn = @min(r, @min(g, b));
    const l = (mx + mn) * 0.5;
    const d = mx - mn;
    if (d <= 1e-9) return .{ 0, 0, l };
    const s = if (l > 0.5) d / (2.0 - mx - mn) else d / (mx + mn);
    const h = if (mx == r) (g - b) / d + (if (g < b) @as(f64, 6.0) else 0.0) else if (mx == g) (b - r) / d + 2.0 else (r - g) / d + 4.0;
    return .{ h / 6.0, s, l };
}

fn hue2rgb(p: f64, q: f64, t_in: f64) f64 {
    var t = t_in;
    if (t < 0.0) t += 1.0;
    if (t > 1.0) t -= 1.0;
    if (t < 1.0 / 6.0) return p + (q - p) * 6.0 * t;
    if (t < 0.5) return q;
    if (t < 2.0 / 3.0) return p + (q - p) * (2.0 / 3.0 - t) * 6.0;
    return p;
}

fn hslToRgb(h: f64, s: f64, l: f64) [3]u8 {
    if (s <= 1e-9) {
        const v: u8 = @intFromFloat(@round(l * 255.0));
        return .{ v, v, v };
    }
    const q = if (l < 0.5) l * (1.0 + s) else l + s - l * s;
    const p = 2.0 * l - q;
    return .{
        @intFromFloat(@round(std.math.clamp(hue2rgb(p, q, h + 1.0 / 3.0), 0.0, 1.0) * 255.0)),
        @intFromFloat(@round(std.math.clamp(hue2rgb(p, q, h), 0.0, 1.0) * 255.0)),
        @intFromFloat(@round(std.math.clamp(hue2rgb(p, q, h - 1.0 / 3.0), 0.0, 1.0) * 255.0)),
    };
}

test "setDynamicAccent matches HEAD contrast_safe_accent" {
    var pal: Palette = .{};
    pal.setDynamicAccent(215, 200, 95);
    const bg_lum = 0.2126 * @as(f64, @floatFromInt(pal.accent_bg_r)) + 0.7152 * @as(f64, @floatFromInt(pal.accent_bg_g)) + 0.0722 * @as(f64, @floatFromInt(pal.accent_bg_b));
    try std.testing.expect(bg_lum <= 126.5);
    try std.testing.expect(pal.accent_r > 215);
    try std.testing.expect(pal.accent_g > 200);
    try std.testing.expect(pal.accent_r > pal.accent_b);
}
