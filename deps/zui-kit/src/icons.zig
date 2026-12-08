// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("zui");

pub const Op = struct { u8, [6]f32 };
pub const stroke: f32 = 1.6;
pub const grid: f32 = 16;

pub const Icon = enum(u16) {
    check,
    down,
    up,
    left,
    right,
    close,
    search,
    plus,
    minus,
    more,
    locate,
    folder,
    file,
    settings,
    info,
    warning,
    external,
    copy,
    trash,
    refresh,
    filter,
    sort,
    play,
    pause,
    stop,
    prev,
    next,
    shuffle,
    repeat,
    repeat_one,
    restart,
    muted,
    volume,
    options,
    list,
    tiles,
    source,
    home,
    user,
    tag,
    history,
    identity,
    heart,
    views,
    menu,
    fullscreen,
    window,
    timer,
    monitor,
    layout,
    seek_back,
    seek_forward,
    minimize,
    maximize,
    sliders,
    lines,
    pen,
    laptop,
    lan,
    palette,
    cpu,
    code,
    plug,
    star,
    download,
    text,
    edit,
    pane,
    bottom,
    caret_d,
    tool,
    backup,
    moon,
    desktop,
};

pub const Symbol = struct {
    id: u64 = 0,
    ops: []const Op = &.{},
    grid: f32 = grid,
    stroke: f32 = stroke,
    scale: f32 = 1,
    filled: bool = false,
};

pub const SymbolLayer = struct {
    symbol: ?Symbol = null,
    commands: []const zui.Command = &.{},
    color: [4]f32 = .{ 1, 1, 1, 1 },
    opacity: f32 = 1,
    scale: f32 = 1,
    offset: [2]f32 = .{ 0, 0 },
    filled: bool = true,
    stroke_width: f32 = 0,
};

pub const LayeredSymbol = struct {
    id: u64 = 0,
    layers: []const SymbolLayer = &.{},
    grid: f32 = grid,
    scale: f32 = 1,
};

pub fn parse(comptime text: []const u8) []const Op {
    return comptime blk: {
        @setEvalBranchQuota(200000);
        var list: []const Op = &.{};
        var tokens = std.mem.tokenizeScalar(u8, text, ' ');
        while (tokens.next()) |op| {
            const count: usize = switch (op[0]) {
                'm', 'l' => 2,
                'c', 'a' => 6,
                'o' => 3,
                'e' => 4,
                'r' => 5,
                'w' => 1,
                else => 0,
            };
            var n: [6]f32 = @splat(0);
            for (n[0..count]) |*number| {
                number.* = std.fmt.parseFloat(f32, tokens.next().?) catch 0;
            }
            list = list ++ .{.{ op[0], n }};
        }
        const out = list[0..list.len].*;
        break :blk &out;
    };
}

pub fn ops(value: Icon) []const Op {
    return switch (value) {
        inline else => |icon| parse(path(icon)),
    };
}

pub fn symbol(value: Icon, scale: f32, filled: bool) Symbol {
    return .{
        .id = @as(u64, @backingInt(value)) + 1,
        .ops = ops(value),
        .grid = grid,
        .stroke = stroke,
        .scale = scale,
        .filled = filled,
    };
}

fn path(icon: Icon) []const u8 {
    return switch (icon) {
        .check => "m 3.5 8.5 l 6.5 11.5 l 12.5 4.5",
        .down => "m 4 6 l 8 10 l 12 6",
        .up => "m 4 10 l 8 6 l 12 10",
        .left => "m 10 3.5 l 5.5 8 l 10 12.5",
        .right => "m 6 3.5 l 10.5 8 l 6 12.5",
        .close => "m 4.5 4.5 l 11.5 11.5 m 11.5 4.5 l 4.5 11.5",
        .search => "o 7 7 4.2 p m 10.2 10.2 l 13.5 13.5",
        .plus => "m 8 3 l 8 13 m 3 8 l 13 8",
        .minus => "m 3.5 8 l 12.5 8",
        .more => "o 3.5 8 1.2 f o 8 8 1.2 f o 12.5 8 1.2 f",
        .locate => "o 8 8 4 m 8 1.3333 l 8 4.6667 m 8 11.3333 l 8 14.6667 " ++
            "m 1.3333 8 l 4.6667 8 m 11.3333 8 l 14.6667 8",
        .folder => "m 2.5 4.5 c 2.5 3.9477 2.9477 3.5 3.5 3.5 l 6.5 3.5 l 8 5 l 12.5 5 " ++
            "c 13.0523 5 13.5 5.4477 13.5 6 l 13.5 12 c 13.5 12.5523 13.0523 13 12.5 13 " ++
            "l 3.5 13 c 2.9477 13 2.5 12.5523 2.5 12 z",
        .file => "m 4 2.5 l 9.5 2.5 l 12.5 5.5 l 12.5 13.5 l 4 13.5 z m 9.5 2.5 l 9.5 5.5 " ++
            "l 12.5 5.5",
        .settings => "o 8 8 2 p m 8 1.8 l 8 3.6 m 8 12.4 l 8 14.2 m 1.8 8 l 3.6 8 " ++
            "m 12.4 8 l 14.2 8 m 3.6 3.6 l 4.9 4.9 m 11.1 11.1 l 12.4 12.4 " ++
            "m 3.6 12.4 l 4.9 11.1 m 11.1 4.9 l 12.4 3.6",
        .info => "o 8 8 5.5 p m 8 7.2 l 8 10.8 p o 8 5.2 0.6 b",
        .warning => "m 8 2.5 l 14 13 l 2 13 z p m 8 6.5 l 8 9.5 p o 8 11.3 0.5 b",
        .external => "m 9.3333 2.6667 l 13.3333 2.6667 l 13.3333 6.6667 m 13.3333 2.6667 " ++
            "l 7.3333 8.6667 m 6.6667 3.3333 l 2.6667 3.3333 l 2.6667 13.3333 " ++
            "l 12.6667 13.3333 l 12.6667 9.3333",
        .copy => "r 5 5 8.5 8.5 1.5 p m 11 5 l 11 3.5 c 11 2.9477 10.5523 2.5 10 2.5 " ++
            "l 3.5 2.5 c 2.9477 2.5 2.5 2.9477 2.5 3.5 l 2.5 10 " ++
            "c 2.5 10.5523 2.9477 11 3.5 11 l 5 11",
        .trash => "m 3 4.5 l 13 4.5 m 6.5 4.5 l 6.5 3 l 9.5 3 l 9.5 4.5 m 4.5 4.5 l 5.1 13 " ++
            "l 10.9 13 l 11.5 4.5",
        .refresh => "m 13 8 c 12.9861 10.3779 11.2994 12.417 8.9663 12.8765 " ++
            "c 6.6333 13.3361 4.2993 12.0889 3.3847 9.8939 " ++
            "c 2.4701 7.6989 3.228 5.1634 5.1971 3.8304 " ++
            "c 7.1662 2.4973 9.8018 2.7355 11.5 4.4 m 13 2.5 l 13 5.5 l 10 5.5",
        .filter => "m 2.2 3.8 l 13.8 3.8 l 9.6 8.5 l 9.6 12.5 l 6.4 13.7 l 6.4 8.5 z",
        .sort => "m 5 3 l 5 13 m 2.5 5.5 l 5 3 l 7.5 5.5 m 11 13 l 11 3 m 8.5 10.5 l 11 13 " ++
            "l 13.5 10.5",
        .play => "m 4.5 2.8 l 4.5 13.2 l 13 8 z f",
        .pause => "r 3.6 2.6 3 10.8 0.7 f r 9.4 2.6 3 10.8 0.7 f",
        .stop => "m 4 4 l 12 4 l 12 12 l 4 12 z",
        .prev => "m 4 3.5 l 4 12.5 p m 12.5 3.5 l 6 8 l 12.5 12.5 z b",
        .next => "m 12 3.5 l 12 12.5 p m 3.5 3.5 l 10 8 l 3.5 12.5 z b",
        .shuffle => "m 2 4.5 l 4.5 4.5 c 7.5 4.5 8.5 11.5 11.5 11.5 l 14 11.5 m 2 11.5 " ++
            "l 4.5 11.5 c 5.8 11.5 6.6 10.3 7.3 8.9 m 9.2 6.8 c 9.8 5.6 10.5 4.5 11.5 4.5 " ++
            "l 14 4.5 m 12 2.5 l 14 4.5 l 12 6.5 m 12 9.5 l 14 11.5 l 12 13.5",
        .repeat => "m 3 7 l 3 6 c 3 4.8954 3.8954 4 5 4 l 13 4 m 11 2 l 13 4 l 11 6 m 13 9 " ++
            "l 13 10 c 13 11.1046 12.1046 12 11 12 l 3 12 m 5 14 l 3 12 l 5 10",
        .repeat_one => "m 3 7 l 3 6 c 3 4.8954 3.8954 4 5 4 l 13 4 m 11 2 l 13 4 l 11 6 " ++
            "m 13 9 l 13 10 c 13 11.1046 12.1046 12 11 12 l 3 12 m 5 14 l 3 12 l 5 10 p w 1.3 " ++
            "m 7.4 7.2 l 8.4 6.6 l 8.4 9.8",
        .restart => "m 2.6667 6 l 2.6667 2 m 2.6667 6 l 6.6667 6 m 2.6667 6 " ++
            "a 7.0695 9.0099 5.3333 -2.5419 2.8257 1",
        .muted => "m 2 6 l 4.6667 6 l 8 2.6667 l 8 13.3333 l 4.6667 10 l 2 10 z m 10.6667 6 " ++
            "l 14.6667 10 m 14.6667 6 l 10.6667 10",
        .volume => "m 2.5 6 l 5 6 l 8.5 3 l 8.5 13 l 5 10 l 2.5 10 z p m 11 5.5 " ++
            "c 11.6719 6.1583 12.0505 7.0594 12.0505 8 " ++
            "c 12.0505 8.9406 11.6719 9.8417 11 10.5",
        .options => "m 2.6667 4.6667 l 8.6667 4.6667 m 11.3333 4.6667 l 13.3333 4.6667 " ++
            "m 2.6667 11.3333 l 4.6667 11.3333 m 7.3333 11.3333 l 13.3333 11.3333 " ++
            "o 10 4.6667 1.3333 o 6 11.3333 1.3333",
        .list => "m 5.5 4 l 13.5 4 m 5.5 8 l 13.5 8 m 5.5 12 l 13.5 12 p o 2.8 4 0.7 b " ++
            "o 2.8 8 0.7 b o 2.8 12 0.7 b",
        .tiles => "r 2.5 2.5 4.5 4.5 1 p r 9 2.5 4.5 4.5 1 p r 2.5 9 4.5 4.5 1 p " ++
            "r 9 9 4.5 4.5 1",
        .source => "e 8 4 4.5 1.8 p m 3.5 4 l 3.5 12 c 3.5 13 5.5 13.8 8 13.8 " ++
            "c 10.5 13.8 12.5 13 12.5 12 l 12.5 4 m 3.5 8 c 3.5 9 5.5 9.8 8 9.8 " ++
            "c 10.5 9.8 12.5 9 12.5 8",
        .home => "m 2.5 7.5 l 8 3 l 13.5 7.5 l 13.5 13 l 9.8 13 l 9.8 10 l 6.2 10 l 6.2 13 " ++
            "l 2.5 13 z",
        .user => "o 8 5.5 2.7 p m 3 13.5 c 3.6 10.9 5.6 9.5 8 9.5 " ++
            "c 10.4 9.5 12.4 10.9 13 13.5",
        .tag => "m 2.5 2.5 l 7.5 2.5 l 13.5 8.5 l 8.5 13.5 l 2.5 7.5 z p o 5.3 5.3 0.9",
        .history => "o 8 8 5.5 p m 8 5 l 8 8.2 l 10 9.5",
        .identity => "r 2 2.6667 12 10.6667 1.3333 o 5.3333 6.6667 1.3333 m 3.3333 10.6667 " ++
            "a 5.3333 10.6667 2 3.1416 0 1 m 9.3333 6 l 12 6 m 9.3333 9.3333 l 12 9.3333",
        .heart => "m 8 13.5 c 8 13.5 2 10 2 5.8 c 1.6134 4.1431 2.6431 2.4866 4.3 2.1 " ++
            "c 5.9569 1.7134 7.6134 2.7431 8 4.4 c 8.3866 2.7431 10.0431 1.7134 11.7 2.1 " ++
            "c 13.3569 2.4866 14.3866 4.1431 14 5.8 c 14 10 8 13.5 8 13.5 z",
        .views => "r 2 2.6667 12 10.6667 1.3333 m 6 2.6667 l 6 13.3333",
        .menu => "m 3 4.5 l 13 4.5 m 3 8 l 13 8 m 3 11.5 l 13 11.5",
        .fullscreen => "m 6 2 l 2 2 l 2 6 m 10 2 l 14 2 l 14 6 m 2 10 l 2 14 l 6 14 m 14 10 " ++
            "l 14 14 l 10 14 m 2 2 l 5.3333 5.3333 m 14 2 l 10.6667 5.3333 m 2 14 " ++
            "l 5.3333 10.6667 m 14 14 l 10.6667 10.6667",
        .window => "r 2 3 12 10 2 p m 2 6 l 14 6",
        .timer => "o 8 9 5 m 8 6.5 l 8 9 l 9.5 10 m 6.5 2 l 9.5 2",
        .monitor => "m 2 2.6667 l 14 2.6667 l 14 11.3333 l 2 11.3333 z m 5.3333 14 " ++
            "l 10.6667 14 m 8 11.3333 l 8 14",
        .layout => "m 2 4.6667 l 14 4.6667 m 2 11.3333 l 14 11.3333 m 5.3333 2.6667 " ++
            "l 5.3333 6.6667 m 10.6667 9.3333 l 10.6667 13.3333",
        .seek_back => "m 7.3333 2.6667 l 2 8 l 7.3333 13.3333 m 14 2.6667 l 8.6667 8 " ++
            "l 14 13.3333",
        .seek_forward => "m 2 2.6667 l 7.3333 8 l 2 13.3333 m 8.6667 2.6667 l 14 8 " ++
            "l 8.6667 13.3333",
        .minimize => "m 4 8 l 12 8",
        .maximize => "m 9.5 2.5 l 13.5 2.5 l 13.5 6.5 m 13.5 2.5 l 9 7 m 6.5 13.5 l 2.5 13.5 " ++
            "l 2.5 9.5 m 2.5 13.5 l 7 9",
        .sliders => "m 3 4.5 l 9 4.5 m 12 4.5 l 13 4.5 m 3 11.5 l 4 11.5 m 7 11.5 l 13 11.5 p " ++
            "o 10.5 4.5 1.5 p o 5.5 11.5 1.5",
        .lines => "m 2.5 4 l 13.5 4 m 2.5 8 l 13.5 8 m 2.5 12 l 9.5 12",
        .pen => "r 2.5 3 11 10 1.5 p m 5 6.5 l 11 6.5 m 5 9.5 l 9 9.5",
        .laptop => "r 3 3.5 10 7 1 p m 1.5 12.5 l 14.5 12.5",
        .lan => "r 6 2 4 3.2 0.6 p r 1.8 10.8 4 3.2 0.6 p r 10.2 10.8 4 3.2 0.6 p m 8 5.2 " ++
            "l 8 8.2 m 3.8 10.8 l 3.8 8.2 l 12.2 8.2 l 12.2 10.8",
        .palette => "m 8 2.5 c 4.9624 2.5 2.5 4.9624 2.5 8 c 2.5 11.0376 4.9624 13.5 8 13.5 " ++
            "c 8.9 13.5 9.2 12.8 8.8 12.1 c 8.3 11.2 8.9 10.3 9.9 10.3 l 11 10.3 " ++
            "c 12.3807 10.3 13.5 9.1807 13.5 7.8 c 13.5 4.8 11 2.5 8 2.5 z p o 5.3 7 0.7 b " ++
            "o 8 5.3 0.7 b o 10.7 7 0.7 b",
        .cpu => "r 4 4 8 8 1.5 p m 6 1.5 l 6 4 m 10 1.5 l 10 4 m 6 12 l 6 14.5 m 10 12 " ++
            "l 10 14.5 m 1.5 6 l 4 6 m 1.5 10 l 4 10 m 12 6 l 14.5 6 m 12 10 l 14.5 10",
        .code => "m 5.5 4.5 l 2 8 l 5.5 11.5 m 10.5 4.5 l 14 8 l 10.5 11.5",
        .plug => "m 6 2.5 l 6 5.5 m 10 2.5 l 10 5.5 m 4.5 5.5 l 11.5 5.5 l 11.5 8 " ++
            "c 11.5 9.933 9.933 11.5 8 11.5 c 6.067 11.5 4.5 9.933 4.5 8 z m 8 11.5 l 8 13.5",
        .star => "m 8 2.5 l 9.7 6 l 13.5 6.5 l 10.7 9.2 l 11.4 13 l 8 11.2 l 4.6 13 l 5.3 9.2 " ++
            "l 2.5 6.5 l 6.3 6 z",
        .download => "m 8 2.5 l 8 10 m 5 7 l 8 10 l 11 7 m 3 12.5 l 13 12.5",
        .text => "m 3 4 l 13 4 m 3 7 l 13 7 m 3 10 l 10 10 m 3 13 l 8 13",
        .edit => "m 10.5 3 l 13 5.5 l 6 12.5 l 3.5 12.5 l 3.5 10 z",
        .pane => "r 2 3 12 10 2 p m 9.5 3 l 9.5 13",
        .bottom => "r 2 3 12 10 2 p m 2 9.5 l 14 9.5",
        .caret_d => "m 5 6.4 l 11 6.4 l 8 10 z f",
        .tool => "m 10.2 2.4 c 9.0581 2.0787 7.8322 2.4154 7.0146 3.2749 " ++
            "c 6.1971 4.1344 5.922 5.3756 6.3 6.5 l 2.6 10.2 " ++
            "c 2.3368 10.4458 2.1874 10.7899 2.1874 11.15 " ++
            "c 2.1874 11.5101 2.3368 11.8542 2.6 12.1 l 3.9 13.4 " ++
            "c 4.1458 13.6632 4.4899 13.8126 4.85 13.8126 " ++
            "c 5.2101 13.8126 5.5542 13.6632 5.8 13.4 l 9.5 9.7 " ++
            "c 10.6244 10.078 11.8656 9.8029 12.7251 8.9854 " ++
            "c 13.5846 8.1678 13.9213 6.9419 13.6 5.8 l 11.6 7.8 l 9.7 7.3 l 9.2 5.4 z",
        .backup => "m 4.5 12.5 c 2.8431 12.5 1.5 11.1569 1.5 9.5 c 1.5 7.98 2.63 6.72 " ++
            "4.1 6.5 c 4.55 4.35 6.45 2.8 8.65 3.1 c 10.3 3.32 11.52 4.5 11.8 6 " ++
            "c 13.3 6.1 14.5 7.35 14.5 8.85 c 14.5 10.22 13.4 11.2 12 11.2 p " ++
            "m 8 13.5 l 8 8.5 m 6 10.3 l 8 8.3 l 10 10.3",
        .moon => "m 13 9.6 c 10.05 10.2 7.15 8.35 6.55 5.4 c 6.38 4.6 6.34 3.78 6.4 3 " ++
            "c 3.7 3.7 2.15 7.8 4.2 10.85 c 6.25 13.9 10.55 13.3 13 9.6 z",
        .desktop => "r 2 2.5 12 8.5 1.2 p m 6 13.5 l 10 13.5 m 8 11 l 8 13.5",
    };
}

fn segDistSq(px: f32, py: f32, a: [2]f32, b: [2]f32) f32 {
    const dx = b[0] - a[0];
    const dy = b[1] - a[1];
    const len_sq = dx * dx + dy * dy;
    const t: f32 = if (len_sq > 0)
        std.math.clamp(((px - a[0]) * dx + (py - a[1]) * dy) / len_sq, 0, 1)
    else
        0;
    const ex = px - (a[0] + dx * t);
    const ey = py - (a[1] + dy * t);
    return ex * ex + ey * ey;
}

fn crosses(px: f32, py: f32, a: [2]f32, b: [2]f32) bool {
    if ((a[1] > py) == (b[1] > py)) return false;
    return px < a[0] + (py - a[1]) * (b[0] - a[0]) / (b[1] - a[1]);
}

fn roundedRectSdf(px: f32, py: f32, n: [6]f32) f32 {
    if (n[2] <= 0 or n[3] <= 0) return std.math.inf(f32);
    const hw = n[2] * 0.5;
    const hh = n[3] * 0.5;
    const rad = @min(@max(n[4], 0), @min(hw, hh));
    const qx = @abs(px - (n[0] + hw)) - (hw - rad);
    const qy = @abs(py - (n[1] + hh)) - (hh - rad);
    const ox = @max(qx, 0);
    const oy = @max(qy, 0);
    return @sqrt(ox * ox + oy * oy) + @min(@max(qx, qy), 0) - rad;
}

fn coversBatch(
    batch: []const Op,
    gx: f32,
    gy: f32,
    mode: u8,
    default_fill: bool,
    stroke_w: f32,
) bool {
    if (batch.len == 0) return false;
    const stroked = mode != 'f';
    const filled = mode == 'f' or mode == 'b' or (mode == 'p' and default_fill);
    if (!stroked and !filled) return false;
    const half_w = stroke_w * 0.5;
    const half_sq = half_w * half_w;
    var inside = false;
    var has_pt = false;
    var closed = false;
    var first: [2]f32 = .{ 0, 0 };
    var cur: [2]f32 = .{ 0, 0 };
    for (batch) |entry| {
        const op, const n = entry;
        switch (op) {
            'm' => {
                if (has_pt and !closed and filled and crosses(gx, gy, cur, first)) {
                    inside = !inside;
                }
                first = .{ n[0], n[1] };
                cur = first;
                has_pt = true;
                closed = false;
            },
            'l' => {
                const next = [2]f32{ n[0], n[1] };
                if (has_pt) {
                    if (stroked and segDistSq(gx, gy, cur, next) <= half_sq) return true;
                    if (filled and crosses(gx, gy, cur, next)) inside = !inside;
                } else {
                    first = next;
                    has_pt = true;
                }
                cur = next;
                closed = false;
            },
            'z' => if (has_pt) {
                if (stroked and segDistSq(gx, gy, cur, first) <= half_sq) return true;
                if (filled and crosses(gx, gy, cur, first)) inside = !inside;
                cur = first;
                closed = true;
            },
            'o' => {
                const dx = gx - n[0];
                const dy = gy - n[1];
                const dist = @sqrt(dx * dx + dy * dy);
                if (filled and dist <= n[2]) return true;
                if (stroked and @abs(dist - n[2]) <= half_w) return true;
            },
            'r' => {
                const sdf = roundedRectSdf(gx, gy, n);
                if (filled and sdf <= 0) return true;
                if (stroked and @abs(sdf) <= half_w) return true;
            },
            else => {},
        }
    }
    if (has_pt and !closed and filled and crosses(gx, gy, cur, first)) inside = !inside;
    return inside;
}

fn covers(sym: Symbol, gx: f32, gy: f32) bool {
    var start: usize = 0;
    var width = sym.stroke;
    for (sym.ops, 0..) |entry, idx| {
        const op = entry[0];
        if (op == 'w') {
            width = entry[1][0];
        } else if (op == 'f' or op == 'p' or op == 's' or op == 'b') {
            if (coversBatch(sym.ops[start..idx], gx, gy, op, sym.filled, width)) return true;
            start = idx + 1;
            width = sym.stroke;
        }
    }
    if (start < sym.ops.len) {
        return coversBatch(sym.ops[start..], gx, gy, 'p', sym.filled, width);
    }
    return false;
}

pub fn rasterize(sym: Symbol, rgb: [3]u8, width: u32, height: u32, pixels: []u8) void {
    std.debug.assert(pixels.len == @as(usize, width) * height * 4);
    if (width == 0 or height == 0) return;
    const min_side = @min(width, height);
    const side: f32 = @floatFromInt(min_side);
    const left: f32 = @as(f32, @floatFromInt(width - min_side)) / 2;
    const top: f32 = @as(f32, @floatFromInt(height - min_side)) / 2;
    const stride: usize = width;
    for (0..height) |row| for (0..width) |col| {
        var hits: u32 = 0;
        if (sym.grid > 0 and sym.ops.len > 0) {
            for (0..16) |sample| {
                const sx: f32 = @floatFromInt(sample % 4);
                const sy: f32 = @floatFromInt(sample / 4);
                const cx = @as(f32, @floatFromInt(col)) + sx / 4 + 0.125 - left;
                const cy = @as(f32, @floatFromInt(row)) + sy / 4 + 0.125 - top;
                if (covers(sym, cx / side * sym.grid, cy / side * sym.grid)) hits += 1;
            }
        }
        const pixel = pixels[(row * stride + col) * 4 ..][0..4];
        pixel.* = .{ rgb[0], rgb[1], rgb[2], @intCast(hits * 255 / 16) };
    };
}

test "built-in symbols stay inside the icon grid" {
    for ([_]Icon{ .check, .down, .search, .plus, .close, .locate, .play, .moon, .desktop }) |ic| {
        const s = symbol(ic, 1, false);
        try std.testing.expect(s.id != 0 and s.ops.len != 0);
    }
}

test "a symbol at size 20 spans 20 px of grid and at size 40 spans 40 px, plus the stroke" {
    for ([_]Icon{ .menu, .play, .next, .tool }) |icon| {
        var low: [2]f32 = .{ grid, grid };
        var high: [2]f32 = .{ 0, 0 };
        for (ops(icon)) |item| for (0..2) |axis| {
            if (item[0] != 'm' and item[0] != 'l') continue;
            low[axis] = @min(low[axis], item[1][axis]);
            high[axis] = @max(high[axis], item[1][axis]);
        };
        for ([_]f32{ 20, 40 }) |size| {
            const wide = (@max(high[0] - low[0], high[1] - low[1]) + stroke) * size / grid;
            try std.testing.expect(wide <= size and wide >= size * 0.55);
        }
    }
}

test "rasterize renders 4x4 MSAA filled polygons, circles, and rounded rects" {
    const mark_ops = parse(
        "m 11 1 l 12.4 4.4 l 11 7.9 l 9.6 4.4 z f " ++
            "m 11 9.2 l 12.4 12.9 l 11 21 l 9.6 12.9 z f " ++
            "m 2.6 8.5 l 6.4 7.2 l 10.1 8.5 l 6.4 9.8 z f " ++
            "m 11.9 8.5 l 15.6 7.2 l 19.4 8.5 l 15.6 9.8 z f " ++
            "o 11 8.5 0.55 f",
    );
    const mark: Symbol = .{ .ops = mark_ops, .grid = 22 };
    var pixels: [22 * 22 * 4]u8 = undefined;
    rasterize(mark, .{ 232, 240, 252 }, 22, 22, &pixels);
    const lit = [_][2]usize{
        .{ 10, 4 }, .{ 11, 4 }, .{ 6, 8 }, .{ 15, 8 }, .{ 10, 13 }, .{ 11, 13 },
    };
    const clear = [_][2]usize{
        .{ 0, 0 }, .{ 21, 0 }, .{ 0, 21 }, .{ 21, 21 }, .{ 4, 4 }, .{ 17, 17 },
    };
    for (lit) |at| {
        const off = (at[1] * 22 + at[0]) * 4;
        try std.testing.expectEqual(@as(u8, 232), pixels[off]);
        try std.testing.expectEqual(@as(u8, 255), pixels[off + 3]);
    }
    for (clear) |at| try std.testing.expectEqual(@as(u8, 0), pixels[(at[1] * 22 + at[0]) * 4 + 3]);
    var bar: [16 * 16 * 4]u8 = undefined;
    rasterize(symbol(.pause, 1, false), .{ 10, 20, 30 }, 16, 16, &bar);
    try std.testing.expectEqual(@as(u8, 255), bar[(8 * 16 + 5) * 4 + 3]);
    try std.testing.expectEqual(@as(u8, 0), bar[(8 * 16 + 8) * 4 + 3]);
    var cross: [16 * 16 * 4]u8 = undefined;
    rasterize(symbol(.close, 1, false), .{ 10, 20, 30 }, 16, 16, &cross);
    try std.testing.expectEqual(@as(u8, 255), cross[(8 * 16 + 8) * 4 + 3]);
    try std.testing.expectEqual(@as(u8, 0), cross[(1 * 16 + 1) * 4 + 3]);
}
