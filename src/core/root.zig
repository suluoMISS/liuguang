// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
pub const version = "0.4.2";
pub const persona = @import("persona.zig");
pub const config = @import("config.zig");
pub const protocol = @import("protocol.zig");
pub const ipc = @import("ipc.zig");
pub const loop = @import("loop.zig");
pub const pathguard = @import("pathguard.zig");
pub const locale = @import("locale.zig");
pub const json_util = @import("json_util.zig");
pub const proc = @import("proc.zig");

test {
    _ = persona;
    _ = config;
    _ = protocol;
    _ = ipc;
    _ = loop;
    _ = pathguard;
    _ = locale;
    _ = json_util;
    _ = proc;
}
