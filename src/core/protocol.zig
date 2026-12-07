// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const cfg = @import("config.zig");

pub const PROTOCOL_VERSION: u32 = 1;
pub const MAX_MESSAGE_BYTES: usize = 1024 * 1024;

pub const Method = enum {
    status,
    outputs,
    set_wallpaper,
    next,
    pause,
    resume_play,
    set_pinned,
    reload,
    transition,
    subscribe,
    get_metrics,
    list_sources,
    list_media,
    get_media,
    get_thumbnail,
    prepare_media,
    scan_source,
    rescan_library,
    add_source,
    remove_source,
    delete_media,
    list_playlists,
    update_playlist,
    delete_playlist,
    set_output_transform,
    save_config,
    get_media_options,
    set_media_options,
    get_settings,
    set_settings,
    set_static_wallpaper,
    clear_static_wallpaper,

    pub fn fromWire(name: []const u8) ?Method {
        if (std.mem.eql(u8, name, "resume")) return .resume_play;
        return std.meta.stringToEnum(Method, name);
    }

    pub fn wireName(self: Method) []const u8 {
        return switch (self) {
            .resume_play => "resume",
            else => @tagName(self),
        };
    }

    pub fn isUnimplementedContract(self: Method) bool {
        _ = self;
        return false;
    }
};

pub fn writeErrorResp(w: *std.Io.Writer, id: []const u8, code: []const u8, msg: []const u8) !void {
    return writeErrorRespDetail(w, id, code, null, msg);
}

pub fn writeErrorRespDetail(w: *std.Io.Writer, id: []const u8, code: []const u8, detail_code: ?[]const u8, msg: []const u8) !void {
    try w.writeAll("{\"v\":1,\"id\":");
    try cfg.writeJsonStr(w, id);
    try w.writeAll(",\"ok\":false,\"error\":{\"code\":");
    try cfg.writeJsonStr(w, code);
    if (detail_code) |dc| {
        try w.writeAll(",\"detail_code\":");
        try cfg.writeJsonStr(w, dc);
    }
    try w.writeAll(",\"message\":");
    try cfg.writeJsonStr(w, msg);
    try w.writeAll("}}\n");
}

pub fn writeOkBegin(w: *std.Io.Writer, id: []const u8) !void {
    try w.writeAll("{\"v\":1,\"id\":");
    try cfg.writeJsonStr(w, id);
    try w.writeAll(",\"ok\":true,\"result\":");
}

pub fn writeOkEnd(w: *std.Io.Writer) !void {
    try w.writeAll("}\n");
}

pub fn writeAcceptedResp(w: *std.Io.Writer, id: []const u8) !void {
    try writeOkBegin(w, id);
    try w.writeAll("{\"accepted\":true}");
    try writeOkEnd(w);
}

pub fn writeEvent(w: *std.Io.Writer, kind: []const u8, extra_fields_json: []const u8) !void {
    var ts: std.os.linux.timespec = .{ .sec = 0, .nsec = 0 };
    _ = std.os.linux.clock_gettime(.REALTIME, &ts);
    const at_ms: u64 = @intCast(@max(0, ts.sec * 1000 + @divFloor(ts.nsec, 1_000_000)));
    try w.writeAll("{\"v\":1,\"kind\":");
    try cfg.writeJsonStr(w, kind);
    try w.print(",\"at_ms\":{d}", .{at_ms});
    if (extra_fields_json.len > 0 and extra_fields_json[0] != '{') {
        try w.writeByte(',');
        try w.writeAll(extra_fields_json);
    }
    try w.writeAll("}\n");
}

test "protocol wire mapping" {
    try std.testing.expectEqual(Method.resume_play, Method.fromWire("resume").?);
    try std.testing.expectEqualStrings("resume", Method.resume_play.wireName());
    try std.testing.expectEqual(Method.get_thumbnail, Method.fromWire("get_thumbnail").?);
    try std.testing.expect(!Method.set_static_wallpaper.isUnimplementedContract());
}
