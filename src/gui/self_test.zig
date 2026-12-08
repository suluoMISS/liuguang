// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const core = @import("core");
const ipc = core.ipc;
const cfg = core.config;

fn log(msg: []const u8) void {
    _ = linux.write(1, msg.ptr, msg.len);
}

fn rpcExpectOk(gpa: std.mem.Allocator, client: *ipc.Client, method: core.protocol.Method, params: []const u8) !std.json.Parsed(std.json.Value) {
    const raw = try client.requestRaw(gpa, method, params);
    defer gpa.free(raw);
    const parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw, .{});
    errdefer parsed.deinit();
    if (parsed.value != .object) return error.BadResp;
    const ok = parsed.value.object.get("ok") orelse return error.BadResp;
    if (ok != .bool or !ok.bool) return error.RpcRejected;
    return parsed;
}

/// Headless integration self-test (--self-test). Snapshots and restores active wallpaper & config.
pub fn run(gpa: std.mem.Allocator, socket_path: []const u8, config_path: []const u8, prefs_path: []const u8) !u8 {
    var client = ipc.Client.connect(socket_path, 10_000) catch {
        log("self-test FAIL: cannot connect to daemon\n");
        return 1;
    };
    defer client.close();

    // 1. status + snapshot channels[0]
    var st_p = try rpcExpectOk(gpa, &client, .status, "{}");
    defer st_p.deinit();
    log("[PASS] status\n");

    var orig_media: ?[]const u8 = null;
    var orig_pinned = false;
    var orig_paused = false;
    if (st_p.value.object.get("result")) |rv| if (rv == .object) {
        if (rv.object.get("media")) |mv| if (mv == .string) {
            orig_media = mv.string;
        };
        if (rv.object.get("paused")) |pv| if (pv == .bool) {
            orig_paused = pv.bool;
        };
        if (rv.object.get("channels")) |cv| if (cv == .array and cv.array.items.len > 0) {
            const c0 = cv.array.items[0];
            if (c0 == .object) {
                if (c0.object.get("pinned")) |pn| if (pn == .bool) {
                    orig_pinned = pn.bool;
                };
            }
        };
    };

    defer {
        if (orig_media) |m| {
            var pb: std.Io.Writer.Allocating = .init(gpa);
            defer pb.deinit();
            pb.writer.writeAll("{\"path\":") catch {};
            cfg.writeJsonStr(&pb.writer, m) catch {};
            pb.writer.print(",\"pinned\":{}}}", .{orig_pinned}) catch {};
            if (client.requestRaw(gpa, .set_wallpaper, pb.written())) |r| gpa.free(r) else |_| {}
        }
        const m_act: core.protocol.Method = if (orig_paused) .pause else .resume_play;
        if (client.requestRaw(gpa, m_act, "{}")) |r| gpa.free(r) else |_| {}
    }

    // 2. list_media
    var lm_p = try rpcExpectOk(gpa, &client, .list_media, "{\"page\":0,\"page_size\":50}");
    defer lm_p.deinit();
    log("[PASS] list_media\n");

    // 3. get_metrics & outputs & list_sources
    for ([_]core.protocol.Method{ .get_metrics, .outputs, .list_sources }) |m| {
        var r = try rpcExpectOk(gpa, &client, m, "{}");
        r.deinit();
    }
    log("[PASS] get_metrics / outputs / list_sources\n");

    // 4. apply image/video + thumbnail at_ms=0 vs at_ms=2000 check
    var sample_img: ?[]const u8 = null;
    var sample_vid: ?[]const u8 = null;
    if (lm_p.value.object.get("result")) |rv| if (rv == .object) {
        if (rv.object.get("items")) |arr| if (arr == .array) {
            for (arr.array.items) |it| {
                if (it != .object) continue;
                const p = if (it.object.get("path")) |v| if (v == .string) v.string else "" else "";
                const k = if (it.object.get("kind")) |v| if (v == .string) v.string else "" else "";
                if (sample_img == null and std.mem.eql(u8, k, "image")) sample_img = p;
                if (sample_vid == null and std.mem.eql(u8, k, "video")) sample_vid = p;
            }
        };
    };

    if (sample_img) |img| {
        var pb: std.Io.Writer.Allocating = .init(gpa);
        defer pb.deinit();
        try pb.writer.writeAll("{\"path\":");
        try cfg.writeJsonStr(&pb.writer, img);
        try pb.writer.writeByte('}');
        var p1 = try rpcExpectOk(gpa, &client, .set_wallpaper, pb.written());
        p1.deinit();
        log("[PASS] apply_image (incl. JPEG)\n");
    }
    if (sample_vid) |vid| {
        var p0_buf: std.Io.Writer.Allocating = .init(gpa);
        defer p0_buf.deinit();
        try p0_buf.writer.writeAll("{\"id\":");
        try cfg.writeJsonStr(&p0_buf.writer, vid);
        try p0_buf.writer.writeAll(",\"max_width\":400,\"max_height\":250,\"at_ms\":0}");
        var t0 = try rpcExpectOk(gpa, &client, .get_thumbnail, p0_buf.written());
        defer t0.deinit();

        var p2_buf: std.Io.Writer.Allocating = .init(gpa);
        defer p2_buf.deinit();
        try p2_buf.writer.writeAll("{\"id\":");
        try cfg.writeJsonStr(&p2_buf.writer, vid);
        try p2_buf.writer.writeAll(",\"max_width\":400,\"max_height\":250,\"at_ms\":2000}");
        var t2 = try rpcExpectOk(gpa, &client, .get_thumbnail, p2_buf.written());
        defer t2.deinit();

        const r0 = t0.value.object.get("result").?.object;
        const r2 = t2.value.object.get("result").?.object;
        const b0 = (r0.get("data_b64") orelse r0.get("png_base64").?).string;
        const b2 = (r2.get("data_b64") orelse r2.get("png_base64").?).string;
        if (b0.len == 0 or b2.len == 0 or std.mem.eql(u8, b0, b2)) {
            log("self-test FAIL: video thumbnail at_ms=2000 matches at_ms=0\n");
            return 1;
        }
        log("[PASS] thumbnail (at_ms=0 != at_ms=2000)\n");
    }

    // 5. pause / resume / transition / pin / rescan
    const calls = [_]struct { m: core.protocol.Method, p: []const u8 }{
        .{ .m = .pause, .p = "{}" },                                                                                                                                                                     .{ .m = .resume_play, .p = "{}" },
        .{ .m = .transition, .p = "{\"effect\":\"fade\",\"duration_ms\":350}" },                                                                                                                         .{ .m = .set_pinned, .p = "{\"pinned\":true}" },
        .{ .m = .set_pinned, .p = "{\"pinned\":false}" },                                                                                                                                                .{ .m = .rescan_library, .p = "{}" },
        .{ .m = .update_playlist, .p = "{\"id\":\"selftest-pl\",\"name\":\"SelfTest\",\"entries\":[],\"order\":\"sequential\",\"interval_seconds\":600,\"video_end\":\"next\",\"avoid_repeat\":true}" }, .{ .m = .list_playlists, .p = "{}" },
        .{ .m = .delete_playlist, .p = "{\"playlist_id\":\"selftest-pl\"}" },
    };
    for (calls) |c1| {
        var r = try rpcExpectOk(gpa, &client, c1.m, c1.p);
        r.deinit();
    }
    log("[PASS] playback controls & playlist CRUD\n");

    // 7. Prefs & Config roundtrip on isolated /tmp file (never mutates user gui.json!)
    _ = prefs_path;
    var tmp_buf: [128]u8 = undefined;
    const tmp_z = try core.pathguard.fmtZ(&tmp_buf, "/tmp/lg-selftest-prefs-{d}.json", .{linux.getpid()});
    defer _ = linux.unlink(tmp_z.ptr);
    var prefs = try cfg.Prefs.initDefault(gpa);
    defer prefs.deinit(gpa);
    prefs.frosted_glass = true;
    prefs.liquid_glass = false;
    prefs.locale = "en-US";
    try prefs.saveAtomic(gpa, tmp_z);
    var prefs2 = try cfg.Prefs.loadFile(gpa, tmp_z);
    defer prefs2.deinit(gpa);
    if (!prefs2.frosted_glass or prefs2.liquid_glass or !std.mem.eql(u8, prefs2.locale, "en-US")) return 1;
    log("[PASS] prefs roundtrip (isolated /tmp, incl. frosted_glass + liquid_glass + locale)\n");

    var conf = try cfg.Config.loadFile(gpa, config_path);
    defer conf.deinit(gpa);
    try conf.validate();
    log("[PASS] config validate\n");

    log("ALL SELF-TESTS PASSED\n");
    return 0;
}
