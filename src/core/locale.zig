// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
//! Zero-copy BCP 47 locale preference & resolution modeled after Ryn's locale system.
//! Supports `system` (Follow system via LC_ALL/LC_MESSAGES/LANG/LANGUAGE), `zh-Hans`, and `en-US`,
//! plus explicit CLI `--lang` and `LIUGUANG_LANG` overrides with zero heap allocations.
const std = @import("std");
const config = @import("config.zig");

/// Active resolved UI/CLI language.
pub const Lang = enum(u1) {
    zh,
    en,

    pub fn tag(self: Lang) []const u8 {
        return switch (self) {
            .zh => "zh-Hans",
            .en => "en-US",
        };
    }

    pub fn nativeName(self: Lang) []const u8 {
        return switch (self) {
            .zh => "简体中文",
            .en => "English",
        };
    }
};

/// Persisted user locale preference (matches Ryn's `system` / `zh-Hans` / `en-US` schema).
pub const Pref = enum(u8) {
    system = 0,
    @"zh-Hans" = 1,
    @"en-US" = 2,

    pub const ALL = [_]Pref{ .system, .@"zh-Hans", .@"en-US" };

    pub fn wire(self: Pref) []const u8 {
        return switch (self) {
            .system => "system",
            .@"zh-Hans" => "zh-Hans",
            .@"en-US" => "en-US",
        };
    }

    pub fn next(self: Pref) Pref {
        return switch (self) {
            .system => .@"zh-Hans",
            .@"zh-Hans" => .@"en-US",
            .@"en-US" => .system,
        };
    }

    pub fn prev(self: Pref) Pref {
        return switch (self) {
            .system => .@"en-US",
            .@"zh-Hans" => .system,
            .@"en-US" => .@"zh-Hans",
        };
    }

    pub fn label(self: Pref, ui_lang: Lang) []const u8 {
        return switch (self) {
            .system => pick(ui_lang, "跟随系统", "Follow system"),
            .@"zh-Hans" => "简体中文",
            .@"en-US" => "English",
        };
    }

    pub fn parse(raw: []const u8) ?Pref {
        const s = std.mem.trim(u8, raw, " \t\r\n");
        if (s.len == 0) return null;
        if (eqlAsciiFold(s, "system") or eqlAsciiFold(s, "auto") or eqlAsciiFold(s, "default")) return .system;
        if (parseTag(s)) |l| return switch (l) {
            .zh => .@"zh-Hans",
            .en => .@"en-US",
        };
        if (eqlAsciiFold(s, "chinese")) return .@"zh-Hans";
        if (eqlAsciiFold(s, "english")) return .@"en-US";
        return null;
    }
};

/// Zero-copy string selector returning a borrowed static slice.
pub inline fn pick(lang: Lang, zh: []const u8, en: []const u8) []const u8 {
    return if (lang == .en) en else zh;
}

/// Parses a single POSIX / BCP 47 locale tag (`zh_CN.UTF-8`, `en-US`, `zh-Hans-CN@euro`, etc.)
/// into a supported `Lang`, returning `null` for `C`, `POSIX`, `und`, empty, or unknown tags.
pub fn parseTag(raw: []const u8) ?Lang {
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    if (trimmed.len == 0) return null;
    const end = std.mem.indexOfAny(u8, trimmed, ".@") orelse trimmed.len;
    const base = trimmed[0..end];
    if (base.len == 0) return null;
    if (eqlAsciiFold(base, "c") or eqlAsciiFold(base, "posix") or eqlAsciiFold(base, "und")) return null;
    const sep = std.mem.indexOfAny(u8, base, "-_") orelse base.len;
    const primary = base[0..sep];
    if (eqlAsciiFold(primary, "zh")) return .zh;
    if (eqlAsciiFold(primary, "en")) return .en;
    return null;
}

/// Detects the system UI language from POSIX environment variables in Ryn's precedence order:
/// `LC_ALL` -> `LC_MESSAGES` -> `LANG` -> `LANGUAGE` (colon-separated list).
/// Falls back to `.en` when unset or `C`/`POSIX`.
pub fn detectSystem(env: *const std.process.Environ.Map) Lang {
    for ([_][]const u8{ "LC_ALL", "LC_MESSAGES", "LANG" }) |name| {
        if (env.get(name)) |v| {
            if (parseTag(v)) |l| return l;
        }
    }
    if (env.get("LANGUAGE")) |list| {
        var it = std.mem.splitScalar(u8, list, ':');
        while (it.next()) |item| {
            if (parseTag(item)) |l| return l;
        }
    }
    return .en;
}

/// Resolves the active language using precedence:
/// 1. Explicit CLI `--lang` argument (if provided)
/// 2. `LIUGUANG_LANG` environment variable (if set & valid)
/// 3. Persisted `prefs.locale` (`gui.json`)
/// 4. System locale (`LC_ALL` / `LC_MESSAGES` / `LANG` / `LANGUAGE`)
pub fn resolve(cli_opt: ?[]const u8, pref_raw: []const u8, env: *const std.process.Environ.Map) Lang {
    if (cli_opt) |c| {
        if (Pref.parse(c)) |p| return resolvePref(p, env);
    }
    if (env.get("LIUGUANG_LANG")) |v| {
        if (Pref.parse(v)) |p| return resolvePref(p, env);
    }
    const saved = Pref.parse(pref_raw) orelse .system;
    return resolvePref(saved, env);
}

pub fn resolvePref(pref: Pref, env: *const std.process.Environ.Map) Lang {
    return switch (pref) {
        .@"zh-Hans" => .zh,
        .@"en-US" => .en,
        .system => detectSystem(env),
    };
}

/// Shared zero-copy labels used across CLI, TUI, and GUI.
pub fn fitLabel(lang: Lang, f: config.FitMode) []const u8 {
    return switch (f) {
        .cover => pick(lang, "裁切填充", "Cover"),
        .contain => pick(lang, "完整显示", "Contain"),
        .stretch => pick(lang, "拉伸铺满", "Stretch"),
        .center => pick(lang, "居中原始", "Center"),
    };
}

pub fn fitLabelIdx(lang: Lang, idx: usize) []const u8 {
    return switch (idx) {
        1 => pick(lang, "完整显示", "Contain"),
        2 => pick(lang, "拉伸铺满", "Stretch"),
        3 => pick(lang, "居中原始", "Center"),
        else => pick(lang, "裁切填充", "Cover"),
    };
}

pub fn sortLabel(lang: Lang, s: []const u8) []const u8 {
    if (std.mem.eql(u8, s, "size")) return pick(lang, "大小", "Size");
    if (std.mem.eql(u8, s, "mtime")) return pick(lang, "修改时间", "Modified");
    if (std.mem.eql(u8, s, "resolution")) return pick(lang, "分辨率", "Resolution");
    if (std.mem.eql(u8, s, "fps")) return pick(lang, "帧率", "FPS");
    return pick(lang, "名称", "Name");
}

pub fn filterLabel(lang: Lang, s: []const u8) []const u8 {
    if (std.mem.eql(u8, s, "image")) return pick(lang, "图片", "Images");
    if (std.mem.eql(u8, s, "video")) return pick(lang, "视频", "Videos");
    if (std.mem.eql(u8, s, "fav")) return pick(lang, "收藏", "Favorites");
    if (std.mem.eql(u8, s, "1080p")) return "1080p+";
    if (std.mem.eql(u8, s, "1440p")) return "1440p+";
    if (std.mem.eql(u8, s, "2160p")) return "4K+";
    if (std.mem.eql(u8, s, "4320p")) return "8K+";
    return pick(lang, "全部", "All");
}

pub fn mediaKindLabel(lang: Lang, k: []const u8) []const u8 {
    return if (std.mem.eql(u8, k, "video")) pick(lang, "视频", "Video") else pick(lang, "图片", "Image");
}

pub fn sourceKindLabel(lang: Lang, k: []const u8) []const u8 {
    if (std.mem.eql(u8, k, "video")) return pick(lang, "视频", "Video");
    if (std.mem.eql(u8, k, "all") or std.mem.eql(u8, k, "mixed")) return pick(lang, "混合", "Mixed");
    return pick(lang, "图片", "Image");
}

pub fn sourceKindDirLabel(lang: Lang, idx: u8) []const u8 {
    return switch (idx) {
        1 => pick(lang, "视频目录", "Video folder"),
        2 => pick(lang, "混合目录", "Mixed folder"),
        else => pick(lang, "图片目录", "Image folder"),
    };
}

pub fn pauseReason(lang: Lang, r: ?[]const u8) []const u8 {
    const s = r orelse return pick(lang, "已暂停", "Paused");
    if (s.len == 0) return pick(lang, "已暂停", "Paused");
    if (std.mem.eql(u8, s, "fullscreen")) return pick(lang, "全屏应用让路", "Paused for fullscreen app");
    if (std.mem.eql(u8, s, "maximized")) return pick(lang, "最大化窗口让路", "Paused for maximized window");
    if (std.mem.eql(u8, s, "display_off") or std.mem.eql(u8, s, "screen_off")) return pick(lang, "显示器熄屏暂停", "Paused (display off)");
    if (std.mem.eql(u8, s, "game_running")) return pick(lang, "游戏运行中让路", "Paused for game");
    if (std.mem.eql(u8, s, "gpu_memory")) return pick(lang, "显存压力暂停", "Paused (VRAM limit)");
    if (std.mem.eql(u8, s, "battery")) return pick(lang, "电池供电暂停", "Paused on battery");
    if (std.mem.eql(u8, s, "user") or std.mem.eql(u8, s, "manual")) return pick(lang, "手动暂停", "Paused manually");
    return s;
}

pub fn hardwareDecodeLabel(lang: Lang, v: []const u8) []const u8 {
    if (eqlAsciiFold(v, "required")) return pick(lang, "强制硬解（禁用软解）", "Required (No SW)");
    if (eqlAsciiFold(v, "off") or eqlAsciiFold(v, "disabled")) return pick(lang, "关闭（仅软解）", "Off (Software only)");
    return pick(lang, "自动（推荐）", "Auto (Recommended)");
}

pub fn preferredDecoderLabel(lang: Lang, v: []const u8) []const u8 {
    if (eqlAsciiFold(v, "vulkan")) return pick(lang, "Vulkan Video（推荐）", "Vulkan Video");
    if (eqlAsciiFold(v, "vaapi") or eqlAsciiFold(v, "vaapi-force")) return "VA-API";
    if (eqlAsciiFold(v, "software")) return pick(lang, "CPU 软解", "Software (CPU)");
    return pick(lang, "自动（按显卡选择）", "Auto (By GPU)");
}

pub fn dmabufRgbLabel(lang: Lang, v: []const u8) []const u8 {
    if (eqlAsciiFold(v, "always") or eqlAsciiFold(v, "on") or eqlAsciiFold(v, "true")) return pick(lang, "始终转 RGB", "Always RGB");
    if (eqlAsciiFold(v, "never") or eqlAsciiFold(v, "off") or eqlAsciiFold(v, "false")) return pick(lang, "保持 NV12", "Keep NV12");
    return pick(lang, "自动", "Auto");
}

pub fn hdrTonemapLabel(lang: Lang, v: []const u8) []const u8 {
    if (eqlAsciiFold(v, "hable")) return pick(lang, "Hable（自然高光）", "Hable (Filmic)");
    if (eqlAsciiFold(v, "mobius")) return pick(lang, "Mobius（保色相）", "Mobius (Preserve hue)");
    if (eqlAsciiFold(v, "reinhard")) return pick(lang, "Reinhard（明亮）", "Reinhard (Bright)");
    if (eqlAsciiFold(v, "none") or eqlAsciiFold(v, "off")) return pick(lang, "不映射", "None");
    return pick(lang, "自动（推荐）", "Auto (Recommended)");
}

pub fn transcodeEncoderLabel(lang: Lang, v: []const u8) []const u8 {
    if (eqlAsciiFold(v, "gpu")) return pick(lang, "只用 GPU", "GPU only");
    if (eqlAsciiFold(v, "cpu")) return pick(lang, "只用 CPU", "CPU only");
    if (eqlAsciiFold(v, "off") or eqlAsciiFold(v, "disabled")) return pick(lang, "关闭自动转码", "Off");
    return pick(lang, "自动（GPU 优先）", "Auto (GPU first)");
}

pub fn waylandLayerLabel(lang: Lang, v: []const u8) []const u8 {
    if (eqlAsciiFold(v, "background")) return pick(lang, "背景层 (background)", "Background");
    return pick(lang, "桌面底层 (bottom)", "Bottom");
}

pub fn vaapiNodeLabel(lang: Lang, v: []const u8) []const u8 {
    if (eqlAsciiFold(v, "off") or eqlAsciiFold(v, "disabled")) return pick(lang, "关闭 VA-API", "Off");
    if (v.len == 0 or eqlAsciiFold(v, "auto")) return pick(lang, "自动（默认）", "Auto");
    if (std.mem.startsWith(u8, v, "/dev/dri/")) return v["/dev/dri/".len..];
    return v;
}

fn eqlAsciiFold(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

test "locale tag parsing and env precedence match Ryn" {
    try std.testing.expectEqual(@as(?Lang, .zh), parseTag("zh_CN.UTF-8"));
    try std.testing.expectEqual(@as(?Lang, .zh), parseTag("zh-Hans-CN@euro"));
    try std.testing.expectEqual(@as(?Lang, .zh), parseTag("zh_TW"));
    try std.testing.expectEqual(@as(?Lang, .en), parseTag("en_US.UTF-8"));
    try std.testing.expectEqual(@as(?Lang, .en), parseTag("en-GB"));
    try std.testing.expectEqual(@as(?Lang, null), parseTag("C.UTF-8"));
    try std.testing.expectEqual(@as(?Lang, null), parseTag("POSIX"));
    try std.testing.expectEqual(@as(?Lang, null), parseTag("und"));
    try std.testing.expectEqual(@as(?Pref, .system), Pref.parse("auto"));
    try std.testing.expectEqual(@as(?Pref, .@"zh-Hans"), Pref.parse("zh"));
    try std.testing.expectEqual(@as(?Pref, .@"en-US"), Pref.parse("en-US"));

    var env = std.process.Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try std.testing.expectEqual(Lang.en, detectSystem(&env));
    try env.put("LANG", "zh_CN.UTF-8");
    try std.testing.expectEqual(Lang.zh, detectSystem(&env));
    try env.put("LC_ALL", "C");
    try std.testing.expectEqual(Lang.zh, detectSystem(&env));
    try env.put("LC_MESSAGES", "en_US.UTF-8");
    try std.testing.expectEqual(Lang.en, detectSystem(&env));
    try std.testing.expectEqual(Lang.zh, resolve(null, "zh-Hans", &env));
    try env.put("LIUGUANG_LANG", "en");
    try std.testing.expectEqual(Lang.en, resolve(null, "zh-Hans", &env));
    try std.testing.expectEqual(Lang.zh, resolve("zh", "en-US", &env));
    try std.testing.expectEqual(Lang.en, resolve("system", "zh-Hans", &env));
}
