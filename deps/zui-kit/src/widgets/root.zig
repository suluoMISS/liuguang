// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const features = @import("../features.zig").active;

pub const syntax = if (features.code_view or features.diff_view)
    @import("syntax.zig")
else
    struct {};
pub const code_view = if (features.code_view) @import("code_view.zig") else struct {};
pub const diff_view = if (features.diff_view) @import("diff_view.zig") else struct {};
pub const terminal_view = if (features.terminal) @import("terminal_view.zig") else struct {};
pub const inputs = if (features.widgets_extra) @import("inputs.zig") else struct {};
pub const tree = if (features.widgets_extra) @import("tree.zig") else struct {};

test {
    if (features.code_view or features.diff_view) _ = syntax;
    if (features.code_view) _ = code_view;
    if (features.diff_view) _ = diff_view;
    if (features.terminal) _ = terminal_view;
    if (features.widgets_extra) {
        _ = inputs;
        _ = tree;
    }
}
