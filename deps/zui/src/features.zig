// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const root = @import("root");

pub const Features = struct {
    glass: bool = true,
    surfaces: bool = true,
    external_import: bool = true,
    theme_wave: bool = true,
};

pub const active: Features = if (@hasDecl(root, "zui_features"))
    root.zui_features
else
    .{};

pub const needs_glass_pipeline: bool = active.glass or active.theme_wave;
