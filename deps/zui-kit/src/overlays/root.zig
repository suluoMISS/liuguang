// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
pub const confirm = @import("confirm.zig");
pub const toast = @import("toast.zig");
pub const popover = @import("popover.zig");
pub const palette = @import("palette.zig");

test {
    _ = confirm;
    _ = toast;
    _ = popover;
    _ = palette;
}
