// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const surface = @import("surface.zig");
const tty = @import("tty.zig");
const keys = @import("keys.zig");

pub const attr_bold = surface.attr_bold;
pub const attr_dim = surface.attr_dim;
pub const attr_italic = surface.attr_italic;
pub const attr_under = surface.attr_under;
pub const ImageMode = surface.ImageMode;
pub const ImageLook = surface.ImageLook;
pub const Style = surface.Style;
pub const Rect = surface.Rect;
pub const Surface = surface.Surface;
pub const Tty = tty.Tty;
pub const writeAll = tty.writeAll;
pub const k_enter = keys.k_enter;
pub const k_esc = keys.k_esc;
pub const k_tab = keys.k_tab;
pub const k_back = keys.k_back;
pub const k_up = keys.k_up;
pub const k_down = keys.k_down;
pub const k_right = keys.k_right;
pub const k_left = keys.k_left;
pub const k_pgup = keys.k_pgup;
pub const k_pgdn = keys.k_pgdn;
pub const k_home = keys.k_home;
pub const k_end = keys.k_end;
pub const k_btab = keys.k_btab;
pub const k_delete = keys.k_delete;
pub const nextKey = keys.nextKey;
pub const tokenKey = keys.tokenKey;

test {
    _ = surface;
    _ = tty;
    _ = keys;
}
