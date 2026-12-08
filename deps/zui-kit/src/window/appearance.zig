// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");

pub const Appearance = struct {
    dark: bool = false,
    reduce_motion: bool = false,
    reduce_transparency: bool = false,
    high_contrast: bool = false,
};

pub fn parsePortalScheme(value: u32) bool {
    return value == 1;
}

pub fn detectFromEnv(
    gtk_theme: ?[]const u8,
    colorfgbg: ?[]const u8,
    reduce_motion: ?[]const u8,
    prefers_reduced_motion: ?[]const u8,
    high_contrast: ?[]const u8,
    reduce_transparency: ?[]const u8,
) Appearance {
    var out: Appearance = .{};
    if (gtk_theme) |theme| {
        if (containsIgnoreCase(theme, "dark")) out.dark = true;
        if (containsIgnoreCase(theme, "highcontrast") or
            containsIgnoreCase(theme, "high-contrast")) out.high_contrast = true;
    } else if (colorfgbg) |fgbg| {
        out.dark = darkColorFgBg(fgbg);
    }
    if (truthyEnv(reduce_motion) or truthyEnv(prefers_reduced_motion)) out.reduce_motion = true;
    if (truthyEnv(high_contrast)) out.high_contrast = true;
    if (truthyEnv(reduce_transparency)) out.reduce_transparency = true;
    return out;
}

pub fn detect() Appearance {
    return switch (builtin.os.tag) {
        .windows => detectWindows(),
        .macos => detectMacos(),
        else => detectLinux(),
    };
}

fn envValue(name: [*:0]const u8) ?[]const u8 {
    const raw = std.c.getenv(name) orelse return null;
    return std.mem.span(raw);
}

fn detectLinux() Appearance {
    return detectFromEnv(
        envValue("GTK_THEME"),
        envValue("COLORFGBG"),
        envValue("REDUCE_MOTION"),
        envValue("PREFERS_REDUCED_MOTION"),
        envValue("HIGH_CONTRAST"),
        envValue("REDUCE_TRANSPARENCY"),
    );
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0 or needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
    }
    return false;
}

fn truthyEnv(raw: ?[]const u8) bool {
    const value = std.mem.trim(u8, raw orelse return false, " \t\r\n");
    if (value.len == 0) return false;
    const words = [_][]const u8{ "1", "true", "yes", "on", "reduce", "more" };
    for (words) |word| {
        if (std.ascii.eqlIgnoreCase(value, word)) return true;
    }
    return false;
}

fn darkColorFgBg(value: []const u8) bool {
    var parts = std.mem.splitBackwardsScalar(u8, std.mem.trim(u8, value, " \t\r\n"), ';');
    const bg_text = parts.first();
    const bg = std.fmt.parseInt(u32, bg_text, 10) catch return false;
    return bg <= 6 or bg == 8;
}

fn detectWindows() Appearance {
    if (builtin.os.tag != .windows) return .{};
    const HighContrast = extern struct {
        size: u32 = @sizeOf(@This()),
        flags: u32 = 0,
        scheme: ?[*:0]u16 = null,
    };
    const win_api = struct {
        extern "advapi32" fn RegGetValueW(
            usize,
            ?[*:0]const u16,
            ?[*:0]const u16,
            u32,
            ?*u32,
            ?*anyopaque,
            ?*u32,
        ) callconv(.winapi) i32;
        extern "user32" fn SystemParametersInfoW(
            u32,
            u32,
            ?*anyopaque,
            u32,
        ) callconv(.winapi) i32;
    };
    const hkey_current_user: usize = 0x80000001;
    const rrf_rt_reg_dword: u32 = 0x00000010;
    const spi_gethighcontrast: u32 = 0x0042;
    const spi_getclientareaanimation: u32 = 0x1042;
    const subkey = std.unicode.utf8ToUtf16LeStringLiteral(
        "Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
    );
    const light_name = std.unicode.utf8ToUtf16LeStringLiteral("AppsUseLightTheme");
    const trans_name = std.unicode.utf8ToUtf16LeStringLiteral("EnableTransparency");

    var out: Appearance = .{};
    var val: u32 = 1;
    var size: u32 = @sizeOf(u32);
    if (win_api.RegGetValueW(
        hkey_current_user,
        subkey,
        light_name,
        rrf_rt_reg_dword,
        null,
        &val,
        &size,
    ) == 0) {
        out.dark = val == 0;
    }
    val = 1;
    size = @sizeOf(u32);
    if (win_api.RegGetValueW(
        hkey_current_user,
        subkey,
        trans_name,
        rrf_rt_reg_dword,
        null,
        &val,
        &size,
    ) == 0) {
        out.reduce_transparency = val == 0;
    }
    var anim: i32 = 1;
    if (win_api.SystemParametersInfoW(spi_getclientareaanimation, 0, &anim, 0) != 0) {
        out.reduce_motion = anim == 0;
    }
    var hc: HighContrast = .{};
    if (win_api.SystemParametersInfoW(spi_gethighcontrast, @sizeOf(HighContrast), &hc, 0) != 0) {
        out.high_contrast = (hc.flags & 1) != 0;
    }
    return out;
}

fn detectMacos() Appearance {
    if (builtin.os.tag != .macos) return .{};
    const objc = @import("objc");
    const rt = objc.load() catch return .{};
    const pool = rt.objc_autoreleasePoolPush();
    defer rt.objc_autoreleasePoolPop(pool);
    var out: Appearance = .{};
    if (objc.classOf("NSApplication")) |app_cls| {
        if (objc.send(objc.Id, app_cls, "sharedApplication", .{})) |app| {
            if (objc.send(objc.Id, app, "effectiveAppearance", .{})) |eff| {
                const name = objc.utf8(objc.send(objc.Id, eff, "name", .{}));
                out.dark = containsIgnoreCase(name, "dark");
            }
        }
    }
    if (objc.classOf("NSWorkspace")) |ws_cls| {
        if (objc.send(objc.Id, ws_cls, "sharedWorkspace", .{})) |ws| {
            const motion_sel = "accessibilityDisplayShouldReduceMotion";
            const trans_sel = "accessibilityDisplayShouldReduceTransparency";
            const contrast_sel = "accessibilityDisplayShouldIncreaseContrast";
            if (objc.send(u8, ws, "respondsToSelector:", .{rt.sel_registerName(motion_sel)}) != 0) {
                out.reduce_motion = objc.send(u8, ws, motion_sel, .{}) != 0;
            }
            if (objc.send(u8, ws, "respondsToSelector:", .{rt.sel_registerName(trans_sel)}) != 0) {
                out.reduce_transparency = objc.send(u8, ws, trans_sel, .{}) != 0;
            }
            const has_hc = objc.send(
                u8,
                ws,
                "respondsToSelector:",
                .{rt.sel_registerName(contrast_sel)},
            );
            if (has_hc != 0) {
                out.high_contrast = objc.send(u8, ws, contrast_sel, .{}) != 0;
            }
        }
    }
    return out;
}

test "portal color-scheme 1 prefers dark, others prefer light" {
    try std.testing.expect(!parsePortalScheme(0));
    try std.testing.expect(parsePortalScheme(1));
    try std.testing.expect(!parsePortalScheme(2));
}

test "env hints detect dark mode, motion, contrast, and transparency" {
    const dark = detectFromEnv("Adwaita:dark", null, "1", null, "true", "yes");
    try std.testing.expect(dark.dark);
    try std.testing.expect(dark.reduce_motion);
    try std.testing.expect(dark.high_contrast);
    try std.testing.expect(dark.reduce_transparency);

    const light = detectFromEnv("Adwaita", "15;0", null, "reduce", null, null);
    try std.testing.expect(!light.dark);
    try std.testing.expect(light.reduce_motion);
    try std.testing.expect(!light.high_contrast);
    try std.testing.expect(!light.reduce_transparency);

    const fgbg_dark = detectFromEnv(null, "15;0", null, null, null, null);
    try std.testing.expect(fgbg_dark.dark);

    const fgbg_light = detectFromEnv(null, "0;15", null, null, null, null);
    try std.testing.expect(!fgbg_light.dark);

    const hc_theme = detectFromEnv("HighContrastInverse", null, null, null, null, null);
    try std.testing.expect(hc_theme.high_contrast);
}

test "detect runs without error on current host" {
    _ = detect();
}
