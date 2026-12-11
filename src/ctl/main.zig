// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const core = @import("core");
const Persona = core.persona.Persona;
const cfg = core.config;
const proto = core.protocol;
const ipc = core.ipc;
const ju = core.json_util;
const loc = core.locale;
const takeOpt = cfg.takeOpt;
const Lang = loc.Lang;
const tui = @import("tui.zig");
const EXIT_OK: u8 = 0;
const EXIT_ERROR: u8 = 1;
const EXIT_USAGE: u8 = 2;
const EXIT_UNAVAILABLE: u8 = 3;
fn writeFd(fd: i32, data: []const u8) void {
    var off: usize = 0;
    while (off < data.len) {
        const n = linux.write(fd, data[off..].ptr, data.len - off);
        if (linux.errno(n) != .SUCCESS or n == 0) return;
        off += n;
    }
}
const help_text_zh =
    "liuguangctl " ++ core.version ++ " — 流光控制端 CLI\n" ++
    \\
    \\用法:
    \\  liuguangctl [--socket PATH] [--persona auto|user|system] [--media-dir DIR]
    \\              [--lang system|zh-Hans|en-US] [--json] <command> [args...]
    \\
    \\命令:
    \\  status                               查询守护进程与通道状态
    \\  outputs                              枚举显示输出（name\tconnected\tmode）
    \\  set <PATH> [--output NAME] [--fit cover|contain|stretch|center]
    \\             [--zoom N] [--offset-x N] [--offset-y N] [--rotation 0|90|180|270]
    \\             [--brightness 0.1..1.5] [--layer bottom|background] [--pin|--no-pin]
    \\  next [--output NAME]                 切换到下一项
    \\  pin [on|off|toggle] [--output NAME]  锁定/解锁当前项（省略参数则切换）
    \\  pause [--output NAME]                暂停播放
    \\  resume [--output NAME]               恢复播放
    \\  layer [get|bottom|background]        查看或热切换 Wayland 壁纸层级
    \\  transition <fade|slide|wipe|circle|random|none>
    \\             [--duration 0..10000] [--easing linear|ease-in|ease-out|ease-in-out]
    \\             [--direction left|right|up|down]
    \\  reload                               重载配置
    \\  rescan                               重新扫描媒体库
    \\  lang [get|system|zh-Hans|en-US]      查看或切换 CLI/TUI/GUI 界面语言
    \\  tui                                  打开终端交互控制台（SSH/无桌面友好）
    \\
    ;
const help_text_en =
    "liuguangctl " ++ core.version ++ " — Liuguang Control CLI\n" ++
    \\
    \\Usage:
    \\  liuguangctl [--socket PATH] [--persona auto|user|system] [--media-dir DIR]
    \\              [--lang system|zh-Hans|en-US] [--json] <command> [args...]
    \\
    \\Commands:
    \\  status                               Query daemon and channel status
    \\  outputs                              List display outputs (name\tconnected\tmode)
    \\  set <PATH> [--output NAME] [--fit cover|contain|stretch|center]
    \\             [--zoom N] [--offset-x N] [--offset-y N] [--rotation 0|90|180|270]
    \\             [--brightness 0.1..1.5] [--layer bottom|background] [--pin|--no-pin]
    \\  next [--output NAME]                 Switch to the next item
    \\  pin [on|off|toggle] [--output NAME]  Pin/unpin current item (toggles if omitted)
    \\  pause [--output NAME]                Pause playback
    \\  resume [--output NAME]               Resume playback
    \\  layer [get|bottom|background]        Get or live-switch Wayland layer
    \\  transition <fade|slide|wipe|circle|random|none>
    \\             [--duration 0..10000] [--easing linear|ease-in|ease-out|ease-in-out]
    \\             [--direction left|right|up|down]
    \\  reload                               Reload configuration
    \\  rescan                               Rescan media library
    \\  lang [get|system|zh-Hans|en-US]      Show or switch CLI/TUI/GUI interface language
    \\  tui                                  Open terminal dashboard (SSH/headless friendly)
    \\
    ;
fn helpText(lang: Lang) []const u8 {
    return loc.pick(lang, help_text_zh, help_text_en);
}
pub fn main(init: std.process.Init) !u8 {
    const gpa = init.arena.allocator();
    const argv = try init.minimal.args.toSlice(gpa);
    var out: std.Io.Writer.Allocating = .init(gpa);
    var err: std.Io.Writer.Allocating = .init(gpa);
    const code = run(gpa, init.environ_map, argv[1..], &out.writer, &err.writer) catch blk: {
        const fb_lang = loc.resolve(null, "system", init.environ_map);
        err.writer.writeAll(loc.pick(fb_lang, "liuguangctl: 内部错误\n", "liuguangctl: internal error\n")) catch {};
        break :blk EXIT_ERROR;
    };
    writeFd(1, out.written());
    writeFd(2, err.written());
    return code;
}
fn parseFinite(raw: []const u8) ?f64 {
    const t = std.mem.trim(u8, raw, " \t");
    const v = std.fmt.parseFloat(f64, t) catch return null;
    return if (std.math.isFinite(v)) v else null;
}
fn run(
    gpa: std.mem.Allocator,
    env: *const std.process.Environ.Map,
    args: []const []const u8,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
) !u8 {
    var socket_override: ?[]const u8 = null;
    var persona_arg: ?[]const u8 = null;
    var media_dir_arg: ?[]const u8 = null;
    var lang_arg: ?[]const u8 = null;
    var json_out = false;
    var want_help = false;
    var want_version = false;
    var pos: std.ArrayList([]const u8) = .empty;
    // First pass: capture global options (including --lang before --help).
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "-h") or std.mem.eql(u8, a, "--help") or std.mem.eql(u8, a, "help")) {
            want_help = true;
        } else if (std.mem.eql(u8, a, "-V") or std.mem.eql(u8, a, "--version")) {
            want_version = true;
        } else if (std.mem.eql(u8, a, "--json")) {
            json_out = true;
        } else if (takeOpt(args, &i, "--lang")) |v| {
            lang_arg = v orelse {
                const l = loc.resolve(null, "system", env);
                return usageErr(err, loc.pick(l, "--lang 需要参数（system|zh-Hans|en-US）", "--lang requires a value (system|zh-Hans|en-US)"));
            };
        } else if (takeOpt(args, &i, "--socket")) |v| {
            socket_override = v orelse {
                const l = loc.resolve(lang_arg, "system", env);
                return usageErr(err, loc.pick(l, "--socket 需要路径参数", "--socket requires a path"));
            };
        } else if (takeOpt(args, &i, "--persona")) |v| {
            persona_arg = v orelse {
                const l = loc.resolve(lang_arg, "system", env);
                return usageErr(err, loc.pick(l, "--persona 需要参数", "--persona requires a value"));
            };
        } else if (takeOpt(args, &i, "--media-dir")) |v| {
            media_dir_arg = v orelse {
                const l = loc.resolve(lang_arg, "system", env);
                return usageErr(err, loc.pick(l, "--media-dir 需要路径参数", "--media-dir requires a path"));
            };
        } else {
            try pos.append(gpa, a);
        }
    }
    var prefs_buf: [4096]u8 = undefined;
    var prefs_path: []const u8 = "";
    var saved_locale: []const u8 = "system";
    const resolved_persona = Persona.resolve(persona_arg, env);
    if (resolved_persona) |p| {
        if (p.prefsPathBuf(&prefs_buf, env, null)) |pp| {
            prefs_path = pp;
            var pf = cfg.Prefs.loadFile(gpa, pp) catch null;
            if (pf) |*loaded| {
                saved_locale = loaded.locale;
                loaded.deinit(gpa);
            }
        } else |_| {}
    } else |_| {}
    var lang_override: ?loc.Pref = null;
    if (lang_arg) |la| {
        lang_override = loc.Pref.parse(la) orelse {
            const l = loc.resolve(null, saved_locale, env);
            return usageErr(err, loc.pick(l, "无效的 --lang 值（应为 system|zh-Hans|en-US）", "invalid --lang value (expected system|zh-Hans|en-US)"));
        };
    }
    const lang = loc.resolve(lang_arg, saved_locale, env);
    if (want_help) {
        try out.writeAll(helpText(lang));
        return EXIT_OK;
    }
    if (want_version) {
        try out.print("liuguangctl {s}\n", .{core.version});
        return EXIT_OK;
    }
    if (pos.items.len == 0) {
        try err.writeAll(helpText(lang));
        return EXIT_USAGE;
    }
    const persona = resolved_persona catch {
        try err.writeAll(loc.pick(lang, "liuguangctl: 无效的 --persona 值（应为 auto|user|system）\n", "liuguangctl: invalid --persona value (expected auto|user|system)\n"));
        return EXIT_USAGE;
    };
    const cmd = pos.items[0];
    const rest = pos.items[1..];
    if (std.mem.eql(u8, cmd, "lang")) {
        return runLangCmd(gpa, env, prefs_path, rest, json_out, lang, out, err);
    }
    var sock_buf: [4096]u8 = undefined;
    const sock_path = socket_override orelse try persona.socketPathBuf(&sock_buf, env);
    var cfg_buf: [4096]u8 = undefined;
    const config_path = persona.configPathBuf(&cfg_buf, env) catch "";
    if (std.mem.eql(u8, cmd, "tui")) {
        if (rest.len == 1 and std.mem.eql(u8, rest[0], "--dump")) {
            return tui.dumpFrame(gpa, sock_path, prefs_path, config_path, media_dir_arg, lang_override, env, "120x32:1", out);
        }
        if (rest.len == 2 and std.mem.eql(u8, rest[0], "--dump")) {
            return tui.dumpFrame(gpa, sock_path, prefs_path, config_path, media_dir_arg, lang_override, env, rest[1], out);
        }
        if (rest.len != 0) return usageErr(err, loc.pick(lang, "tui 不接受额外参数", "tui does not accept extra arguments"));
        return tui.run(gpa, sock_path, prefs_path, config_path, media_dir_arg, lang_override, env);
    }
    // Validate ALL CLI arguments BEFORE connecting to the daemon (exit code 2 wins over 3).
    var method: proto.Method = .status;
    var is_layer_cmd = false;
    var params_buf: std.Io.Writer.Allocating = .init(gpa);
    var toggle_pin = false;
    var pin_output: ?[]const u8 = null;
    if (std.mem.eql(u8, cmd, "status")) {
        if (rest.len != 0) return usageErr(err, loc.pick(lang, "status 不接受额外参数", "status does not accept extra arguments"));
        method = .status;
        try params_buf.writer.writeAll("{}");
    } else if (std.mem.eql(u8, cmd, "outputs")) {
        if (rest.len != 0) return usageErr(err, loc.pick(lang, "outputs 不接受额外参数", "outputs does not accept extra arguments"));
        method = .outputs;
        try params_buf.writer.writeAll("{}");
    } else if (std.mem.eql(u8, cmd, "reload")) {
        method = .reload;
        try params_buf.writer.writeAll("{}");
    } else if (std.mem.eql(u8, cmd, "rescan")) {
        method = .rescan_library;
        try params_buf.writer.writeAll("{}");
    } else if (std.mem.eql(u8, cmd, "layer")) {
        is_layer_cmd = true;
        if (rest.len == 0 or (rest.len == 1 and std.mem.eql(u8, rest[0], "get"))) {
            method = .get_settings;
            try params_buf.writer.writeAll("{}");
        } else if (rest.len == 1) {
            const lv = cfg.matchOneOf(rest[0], &.{ "bottom", "background" }) orelse
                return usageErr(err, loc.pick(lang, "layer 参数应为 get|bottom|background", "layer argument must be get|bottom|background"));
            method = .set_settings;
            try params_buf.writer.print("{{\"wayland_layer\":\"{s}\"}}", .{lv});
        } else {
            return usageErr(err, loc.pick(lang, "layer 用法：liuguangctl layer [get|bottom|background]", "usage: liuguangctl layer [get|bottom|background]"));
        }
    } else if (std.mem.eql(u8, cmd, "next") or std.mem.eql(u8, cmd, "pause") or std.mem.eql(u8, cmd, "resume")) {
        method = if (std.mem.eql(u8, cmd, "next")) .next else if (std.mem.eql(u8, cmd, "pause")) .pause else .resume_play;
        const output = parseOutputOpt(rest) orelse return usageErr(err, loc.pick(lang, "无效选项（仅支持 --output NAME）", "invalid option (only --output NAME is supported)"));
        if (output) |o| {
            try params_buf.writer.writeAll("{\"output\":");
            try cfg.writeJsonStr(&params_buf.writer, o);
            try params_buf.writer.writeByte('}');
        } else {
            try params_buf.writer.writeAll("{}");
        }
    } else if (std.mem.eql(u8, cmd, "pin")) {
        method = .set_pinned;
        var pin_val: ?bool = null;
        var j: usize = 0;
        while (j < rest.len) : (j += 1) {
            const a = rest[j];
            if (takeOpt(rest, &j, "--output")) |v| {
                pin_output = v orelse return usageErr(err, loc.pick(lang, "--output 需要名称", "--output requires a name"));
            } else if (std.mem.eql(u8, a, "on") or std.mem.eql(u8, a, "true")) {
                pin_val = true;
            } else if (std.mem.eql(u8, a, "off") or std.mem.eql(u8, a, "false")) {
                pin_val = false;
            } else if (std.mem.eql(u8, a, "toggle")) {
                toggle_pin = true;
            } else {
                return usageErr(err, loc.pick(lang, "pin 参数应为 on|off|toggle", "pin argument must be on|off|toggle"));
            }
        }
        if (pin_val == null) {
            toggle_pin = true;
        } else {
            try writePinParams(&params_buf.writer, pin_val.?, pin_output);
        }
    } else if (std.mem.eql(u8, cmd, "set")) {
        method = .set_wallpaper;
        var path: ?[]const u8 = null;
        var output: ?[]const u8 = null;
        var fit: ?cfg.FitMode = null;
        var zoom: ?f64 = null;
        var ox: ?f64 = null;
        var oy: ?f64 = null;
        var rot: ?cfg.Rotation = null;
        var bri: ?f64 = null;
        var layer: ?[]const u8 = null;
        var pin: ?bool = null;
        var j: usize = 0;
        while (j < rest.len) : (j += 1) {
            const a = rest[j];
            if (takeOpt(rest, &j, "--output")) |v| {
                output = v orelse return usageErr(err, loc.pick(lang, "--output 需要值", "--output requires a value"));
            } else if (takeOpt(rest, &j, "--fit")) |v| {
                const sv = v orelse return usageErr(err, loc.pick(lang, "--fit 需要值", "--fit requires a value"));
                fit = cfg.FitMode.parse(sv) orelse return usageErr(err, loc.pick(lang, "无效 --fit（cover|contain|stretch|center）", "invalid --fit (cover|contain|stretch|center)"));
            } else if (takeOpt(rest, &j, "--zoom")) |v| {
                const sv = v orelse return usageErr(err, loc.pick(lang, "--zoom 需要数值", "--zoom requires a number"));
                const z = parseFinite(sv) orelse return usageErr(err, loc.pick(lang, "--zoom 必须是有限数值", "--zoom must be a finite number"));
                if (!(z > 0.0 and z <= cfg.MAX_ZOOM)) return usageErr(err, loc.pick(lang, "--zoom 必须在 (0, 10] 区间内", "--zoom must be within (0, 10]"));
                zoom = z;
            } else if (takeOpt(rest, &j, "--offset-x") orelse takeOpt(rest, &j, "--offset_x")) |v| {
                const sv = v orelse return usageErr(err, loc.pick(lang, "--offset-x 需要数值", "--offset-x requires a number"));
                ox = parseFinite(sv) orelse return usageErr(err, loc.pick(lang, "--offset-x 必须是有限数值", "--offset-x must be a finite number"));
            } else if (takeOpt(rest, &j, "--offset-y") orelse takeOpt(rest, &j, "--offset_y")) |v| {
                const sv = v orelse return usageErr(err, loc.pick(lang, "--offset-y 需要数值", "--offset-y requires a number"));
                oy = parseFinite(sv) orelse return usageErr(err, loc.pick(lang, "--offset-y 必须是有限数值", "--offset-y must be a finite number"));
            } else if (takeOpt(rest, &j, "--rotation")) |v| {
                const sv = v orelse return usageErr(err, loc.pick(lang, "--rotation 需要 0|90|180|270", "--rotation requires 0|90|180|270"));
                rot = cfg.Rotation.parse(sv) orelse return usageErr(err, loc.pick(lang, "无效 --rotation（0|90|180|270）", "invalid --rotation (0|90|180|270)"));
            } else if (takeOpt(rest, &j, "--brightness")) |v| {
                const sv = v orelse return usageErr(err, loc.pick(lang, "--brightness 需要数值", "--brightness requires a number"));
                const b = parseFinite(sv) orelse return usageErr(err, loc.pick(lang, "--brightness 必须是有限数值", "--brightness must be a finite number"));
                if (!(b >= cfg.MIN_BRIGHTNESS and b <= cfg.MAX_BRIGHTNESS)) return usageErr(err, loc.pick(lang, "--brightness 必须在 0.1..=1.5 之间", "--brightness must be between 0.1 and 1.5"));
                bri = b;
            } else if (takeOpt(rest, &j, "--layer")) |v| {
                const sv = v orelse return usageErr(err, loc.pick(lang, "--layer 需要 bottom|background", "--layer requires bottom|background"));
                layer = cfg.matchOneOf(sv, &.{ "bottom", "background" }) orelse return usageErr(err, loc.pick(lang, "无效 --layer（bottom|background）", "invalid --layer (bottom|background)"));
            } else if (std.mem.eql(u8, a, "--pin")) {
                if (pin != null and pin.? == false) return usageErr(err, loc.pick(lang, "--pin 与 --no-pin 互斥", "--pin and --no-pin are mutually exclusive"));
                pin = true;
            } else if (std.mem.eql(u8, a, "--no-pin")) {
                if (pin != null and pin.? == true) return usageErr(err, loc.pick(lang, "--pin 与 --no-pin 互斥", "--pin and --no-pin are mutually exclusive"));
                pin = false;
            } else if (std.mem.startsWith(u8, a, "-")) {
                return usageErr(err, loc.pick(lang, "未知选项", "unknown option"));
            } else if (path == null) {
                path = a;
            } else {
                return usageErr(err, loc.pick(lang, "多余的位置参数", "unexpected extra positional argument"));
            }
        }
        const media_path = path orelse return usageErr(err, loc.pick(lang, "set 需要媒体路径", "set requires a media path"));
        const w = &params_buf.writer;
        try w.writeAll("{\"path\":");
        try cfg.writeJsonStr(w, media_path);
        if (output) |o| {
            try w.writeAll(",\"output\":");
            try cfg.writeJsonStr(w, o);
        }
        if (fit) |f| {
            try w.writeAll(",\"fit\":");
            try cfg.writeJsonStr(w, f.wire());
        }
        if (zoom) |z| try w.print(",\"zoom\":{d}", .{z});
        if (ox) |v| try w.print(",\"offset_x\":{d}", .{v});
        if (oy) |v| try w.print(",\"offset_y\":{d}", .{v});
        if (rot) |r| try w.print(",\"rotation\":{d}", .{@backingInt(r)});
        if (bri) |b| try w.print(",\"brightness\":{d}", .{b});
        if (layer) |l| try w.print(",\"layer\":\"{s}\"", .{l});
        if (pin) |p| try w.print(",\"pin\":{}", .{p});
        try w.writeByte('}');
    } else if (std.mem.eql(u8, cmd, "transition")) {
        method = .transition;
        if (rest.len == 0) return usageErr(err, loc.pick(lang, "transition 需要效果名", "transition requires an effect name"));
        const effect = rest[0];
        if (!isOneOf(effect, &.{ "fade", "slide", "wipe", "circle", "random", "none" })) return usageErr(err, loc.pick(lang, "无效转场效果（fade|slide|wipe|circle|random|none）", "invalid transition effect (fade|slide|wipe|circle|random|none)"));
        var duration: u32 = 350;
        var easing: ?[]const u8 = null;
        var direction: ?[]const u8 = null;
        var j: usize = 1;
        while (j < rest.len) : (j += 1) {
            if (takeOpt(rest, &j, "--duration")) |v| {
                const sv = v orelse return usageErr(err, loc.pick(lang, "--duration 需要毫秒值", "--duration requires milliseconds"));
                const d = std.fmt.parseInt(u32, sv, 10) catch return usageErr(err, loc.pick(lang, "--duration 必须是整数", "--duration must be an integer"));
                if (d > cfg.MAX_TRANSITION_DURATION_MS) return usageErr(err, loc.pick(lang, "--duration 超出范围 0..=10000", "--duration out of range 0..=10000"));
                duration = d;
            } else if (takeOpt(rest, &j, "--easing")) |v| {
                const sv = v orelse return usageErr(err, loc.pick(lang, "--easing 需要值", "--easing requires a value"));
                if (!isOneOf(sv, &.{ "linear", "ease-in", "ease-out", "ease-in-out" })) return usageErr(err, loc.pick(lang, "无效 --easing（linear|ease-in|ease-out|ease-in-out）", "invalid --easing (linear|ease-in|ease-out|ease-in-out)"));
                easing = sv;
            } else if (takeOpt(rest, &j, "--direction")) |v| {
                const sv = v orelse return usageErr(err, loc.pick(lang, "--direction 需要值", "--direction requires a value"));
                if (!isOneOf(sv, &.{ "left", "right", "up", "down" })) return usageErr(err, loc.pick(lang, "无效 --direction（left|right|up|down）", "invalid --direction (left|right|up|down)"));
                direction = sv;
            } else {
                return usageErr(err, loc.pick(lang, "transition 未知选项", "unknown transition option"));
            }
        }
        const w = &params_buf.writer;
        try w.writeAll("{\"effect\":");
        try cfg.writeJsonStr(w, effect);
        try w.print(",\"duration_ms\":{d}", .{duration});
        if (easing) |e| {
            try w.writeAll(",\"easing\":");
            try cfg.writeJsonStr(w, e);
        }
        if (direction) |d| {
            try w.writeAll(",\"direction\":");
            try cfg.writeJsonStr(w, d);
        }
        try w.writeByte('}');
    } else {
        return usageErr(err, loc.pick(lang, "未知子命令", "unknown subcommand"));
    }
    var client = ipc.Client.connect(sock_path, 5000) catch {
        if (lang == .zh) {
            try err.print("liuguangctl: 无法连接 liuguang（{s}）\n", .{sock_path});
        } else {
            try err.print("liuguangctl: cannot connect to liuguang ({s})\n", .{sock_path});
        }
        return EXIT_UNAVAILABLE;
    };
    defer client.close();
    if (toggle_pin) {
        const s_raw = client.requestRaw(gpa, .status, "{}") catch {
            try err.writeAll(loc.pick(lang, "liuguangctl: 通信失败\n", "liuguangctl: communication failed\n"));
            return EXIT_UNAVAILABLE;
        };
        const cur_pinned = extractPinned(gpa, s_raw, pin_output);
        try writePinParams(&params_buf.writer, !cur_pinned, pin_output);
    }
    const resp_raw = client.requestRaw(gpa, method, params_buf.written()) catch {
        try err.writeAll(loc.pick(lang, "liuguangctl: 通信失败\n", "liuguangctl: communication failed\n"));
        return EXIT_UNAVAILABLE;
    };
    const parsed = std.json.parseFromSlice(std.json.Value, gpa, resp_raw, .{}) catch {
        try err.writeAll(loc.pick(lang, "liuguangctl: 无效的服务端响应\n", "liuguangctl: invalid daemon response\n"));
        return EXIT_ERROR;
    };
    if (parsed.value != .object) return EXIT_ERROR;
    const ok_val = parsed.value.object.get("ok") orelse return EXIT_ERROR;
    if (ok_val != .bool or !ok_val.bool) {
        if (parsed.value.object.get("error")) |ev| if (ev == .object) {
            const code_s = if (ev.object.get("code")) |cv| if (cv == .string) cv.string else "ERROR" else "ERROR";
            const fb_msg = loc.pick(lang, "请求被拒绝", "request rejected");
            const msg_s = if (ev.object.get("message")) |mv| if (mv == .string) mv.string else fb_msg else fb_msg;
            try err.print("liuguangctl: {s}: {s}\n", .{ code_s, msg_s });
            return EXIT_ERROR;
        };
        try err.writeAll(loc.pick(lang, "liuguangctl: 请求失败\n", "liuguangctl: request failed\n"));
        return EXIT_ERROR;
    }
    if (json_out) {
        try out.writeAll(resp_raw);
        try out.writeByte('\n');
        return EXIT_OK;
    }
    const res = parsed.value.object.get("result") orelse std.json.Value.null;
    switch (method) {
        .status => try printStatus(out, res, lang),
        .outputs => try printOutputs(out, res),
        .get_settings, .set_settings => if (is_layer_cmd and res == .object) {
            try out.print("{s}\n", .{jsonStr(res.object, "wayland_layer", "bottom")});
        } else try out.writeAll("ok\n"),
        .next => {}, // Upstream `liuguangctl next` is silent on stdout!
        .set_pinned => if (res == .object) {
            const p = jsonBool(res.object, "pinned");
            const o = jsonStr(res.object, "output", "");
            if (o.len > 0) try out.print("{s} ({s})\n", .{ if (p) "pinned" else "unpinned", o }) else try out.print("{s}\n", .{if (p) "pinned" else "unpinned"});
        } else try out.writeAll("ok\n"),
        else => try out.writeAll("ok\n"),
    }
    return EXIT_OK;
}
fn runLangCmd(
    gpa: std.mem.Allocator,
    env: *const std.process.Environ.Map,
    prefs_path: []const u8,
    rest: []const []const u8,
    json_out: bool,
    lang: Lang,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
) !u8 {
    if (rest.len == 0 or (rest.len == 1 and std.mem.eql(u8, rest[0], "get"))) {
        var prefs = try cfg.Prefs.loadFile(gpa, prefs_path);
        defer prefs.deinit(gpa);
        const cur_pref = loc.Pref.parse(prefs.locale) orelse .system;
        const eff = loc.resolvePref(cur_pref, env);
        if (json_out) {
            try out.print("{{\"ok\":true,\"result\":{{\"locale\":\"{s}\",\"effective\":\"{s}\"}}}}\n", .{ cur_pref.wire(), eff.tag() });
        } else if (lang == .zh) {
            try out.print("界面语言: {s}（{s}；当前生效: {s}）\n", .{ cur_pref.wire(), cur_pref.label(lang), eff.tag() });
        } else {
            try out.print("Language: {s} ({s}; effective: {s})\n", .{ cur_pref.wire(), cur_pref.label(lang), eff.tag() });
        }
        return EXIT_OK;
    }
    if (rest.len != 1) {
        return usageErr(err, loc.pick(lang, "lang 用法：liuguangctl lang [get|system|zh-Hans|en-US]", "usage: liuguangctl lang [get|system|zh-Hans|en-US]"));
    }
    const new_pref = loc.Pref.parse(rest[0]) orelse {
        return usageErr(err, loc.pick(lang, "无效语言（应为 system|zh-Hans|en-US）", "invalid language (expected system|zh-Hans|en-US)"));
    };
    if (prefs_path.len == 0) {
        try err.writeAll(loc.pick(lang, "liuguangctl: 无法定位偏好文件路径\n", "liuguangctl: cannot resolve preferences path\n"));
        return EXIT_ERROR;
    }
    var prefs = try cfg.Prefs.loadFile(gpa, prefs_path);
    defer prefs.deinit(gpa);
    prefs.locale = new_pref.wire();
    prefs.saveAtomic(gpa, prefs_path) catch {
        if (lang == .zh) {
            try err.print("liuguangctl: 无法写入偏好文件（{s}）\n", .{prefs_path});
        } else {
            try err.print("liuguangctl: failed to save preferences ({s})\n", .{prefs_path});
        }
        return EXIT_ERROR;
    };
    const eff = loc.resolvePref(new_pref, env);
    if (json_out) {
        try out.print("{{\"ok\":true,\"result\":{{\"locale\":\"{s}\",\"effective\":\"{s}\"}}}}\n", .{ new_pref.wire(), eff.tag() });
    } else if (eff == .zh) {
        try out.print("已切换界面语言: {s}（{s}）\n", .{ new_pref.wire(), new_pref.label(eff) });
    } else {
        try out.print("Language switched to: {s} ({s})\n", .{ new_pref.wire(), new_pref.label(eff) });
    }
    return EXIT_OK;
}
fn usageErr(err: *std.Io.Writer, msg: []const u8) !u8 {
    try err.print("liuguangctl: {s}\n", .{msg});
    return EXIT_USAGE;
}
fn parseOutputOpt(rest: []const []const u8) ??[]const u8 {
    if (rest.len == 0) return @as(?[]const u8, null);
    var idx: usize = 0;
    if (takeOpt(rest, &idx, "--output")) |v| {
        if (idx + 1 == rest.len and v != null) return v;
    }
    return null;
}
fn isOneOf(e: []const u8, valid: []const []const u8) bool {
    for (valid) |v| if (std.mem.eql(u8, e, v)) return true;
    return false;
}
fn writePinParams(w: *std.Io.Writer, pinned: bool, output: ?[]const u8) !void {
    try w.print("{{\"pinned\":{}", .{pinned});
    if (output) |o| {
        try w.writeAll(",\"output\":");
        try cfg.writeJsonStr(w, o);
    }
    try w.writeByte('}');
}
fn extractPinned(gpa: std.mem.Allocator, raw: []const u8, output: ?[]const u8) bool {
    const parsed = std.json.parseFromSlice(std.json.Value, gpa, raw, .{}) catch return false;
    if (parsed.value != .object) return false;
    const res = parsed.value.object.get("result") orelse return false;
    if (res != .object) return false;
    const chs = res.object.get("channels") orelse return false;
    if (chs != .array) return false;
    for (chs.array.items) |ch| {
        if (ch != .object) continue;
        if (output) |want| {
            const oname = if (ch.object.get("output")) |v| if (v == .string) v.string else "" else "";
            if (!std.mem.eql(u8, oname, want)) continue;
        }
        if (ch.object.get("pinned")) |pv| if (pv == .bool) return pv.bool;
    }
    return false;
}
const jsonStr = ju.getStr;
const jsonBool = ju.getBool;
const jsonU64 = ju.getU64;
const jsonF64 = ju.getF64;
/// Prints status cleanly WITHOUT emitting the substring "paused" when active,
/// fixing calico/Ryn-shell status.sh's `*paused*` false-positive!
fn printStatus(out: *std.Io.Writer, res: std.json.Value, lang: Lang) !void {
    if (res != .object) return;
    const obj = res.object;
    const is_paused = jsonBool(obj, "paused");
    try out.print("state:      {s}\n", .{if (is_paused) "paused" else jsonStr(obj, "state", "playing")});
    try out.print("output:     {s}\n", .{jsonStr(obj, "output", "-")});
    try out.print("media:      {s}\n", .{jsonStr(obj, "media", "-")});
    try out.print("mode:       {s}\n", .{jsonStr(obj, "mode", "-")});
    if (is_paused) {
        try out.writeAll("paused:     true\n");
    } else {
        try out.writeAll("active:     true\n");
    }
    try out.print("backend:    {s}\n", .{jsonStr(obj, "display_backend", "wayland")});
    try out.print("layer:      {s}\n", .{jsonStr(obj, "wayland_layer", "bottom")});
    try out.print("decoder:    {s}\n", .{jsonStr(obj, "decoder", "vaapi")});
    if (obj.get("channels")) |chs| if (chs == .array) {
        var any_reason = false;
        for (chs.array.items) |ch| {
            if (ch != .object) continue;
            const r = jsonStr(ch.object, "pause_reason", "");
            if (r.len > 0) {
                if (!any_reason) {
                    try out.writeAll("paused_by:  ");
                    any_reason = true;
                } else try out.writeAll(", ");
                try out.print("{s}={s}", .{ jsonStr(ch.object, "output", "-"), r });
            }
        }
        if (any_reason) try out.writeByte('\n');
        for (chs.array.items) |ch| {
            if (ch != .object) continue;
            const co = ch.object;
            const cp = jsonBool(co, "paused");
            try out.print("channel[{s}]: state={s} media={s} decoder={s} pinned={}", .{
                jsonStr(co, "output", "-"),
                jsonStr(co, "state", "-"),
                jsonStr(co, "media", "-"),
                jsonStr(co, "decoder", "-"),
                jsonBool(co, "pinned"),
            });
            if (cp) try out.print(" paused=true reason={s}", .{jsonStr(co, "pause_reason", "user")});
            try out.writeByte('\n');
            if (co.get("video")) |vv| if (vv == .object) {
                const vo = vv.object;
                try out.print("  video:   presented={d} fps={d:.1} dropped_late={d} dropped_full={d} queue={d} last_pts_ms={d}\n", .{
                    jsonU64(vo, "presented"),
                    ju.videoFps(vo),
                    jsonU64(vo, "dropped_late"),
                    jsonU64(vo, "dropped_queue_full"),
                    jsonU64(vo, "queue_len"),
                    jsonU64(vo, "last_pts_ms"),
                });
                try out.print("  present: ok={d} fail={d} consecutive_fail={d}\n", .{
                    jsonU64(vo, "present_ok"),
                    jsonU64(vo, "present_failures"),
                    jsonU64(vo, "present_failures_consecutive"),
                });
                try out.print("  dmabuf:  is_dmabuf={} fallbacks={d} keepalive={d}\n", .{
                    jsonBool(vo, "is_dmabuf"),
                    jsonU64(vo, "dmabuf_fallbacks"),
                    jsonU64(vo, "dmabuf_keepalive_len"),
                });
            };
        }
    };
    if (obj.get("commit")) |cv| if (cv == .object) {
        const co = cv.object;
        try out.print("commit:     ok={d} retried={d} legacy_fallback={d} failed={d} success_total={d} attempts={d}\n", .{
            jsonU64(co, "commit_ok"), jsonU64(co, "retried_after_busy"),   jsonU64(co, "legacy_fallback"),
            jsonU64(co, "failed"),    jsonU64(co, "commit_success_total"), jsonU64(co, "attempts"),
        });
    };
    const na_line = loc.pick(lang, "master:     -（该后端不适用）\n", "master:     - (not applicable for this backend)\n");
    if (obj.get("master")) |mv| if (mv == .object) {
        const mo = mv.object;
        const m_st = mo.get("master");
        if (m_st != null and m_st.? == .bool and m_st.?.bool) {
            try out.writeAll("master:     yes\n");
        } else if (m_st != null and m_st.? == .bool and !m_st.?.bool) {
            try out.writeAll(loc.pick(lang, "master:     NO —— 画面不会更新\n", "master:     NO -- display will not update\n"));
        } else {
            try out.writeAll("master:     unknown");
            if (mo.get("holders")) |hv| if (hv == .array and hv.array.items.len > 0) {
                try out.writeAll(loc.pick(lang, "（occupied_by=", " (occupied_by="));
                for (hv.array.items, 0..) |h, i| if (h == .string) {
                    if (i > 0) try out.writeAll(", ");
                    try out.writeAll(h.string);
                };
                try out.writeAll(loc.pick(lang, "）", ")"));
            };
            try out.writeByte('\n');
        }
        const acq = jsonStr(mo, "acquire_result", "");
        if (acq.len > 0) try out.print("acquire:    {s}\n", .{acq});
        const rem = jsonStr(mo, "remedy_hint", "");
        if (rem.len > 0 and (m_st == null or m_st.? != .bool or !m_st.?.bool)) try out.print("remedy:     {s}\n", .{rem});
    } else try out.writeAll(na_line) else try out.writeAll(na_line);
    if (obj.get("uptime_seconds")) |uv| if (uv == .integer and uv.integer >= 0) {
        try out.print("uptime:     {d}s\n", .{uv.integer});
    };
}
fn printOutputs(out: *std.Io.Writer, res: std.json.Value) !void {
    if (res != .object) return;
    const arr = res.object.get("outputs") orelse return;
    if (arr != .array) return;
    for (arr.array.items) |it| {
        if (it != .object) continue;
        const o = it.object;
        const conn = if (o.get("connected")) |cv| (if (cv == .bool) cv.bool else true) else true;
        try out.print("{s}\t{s}\t{s}\n", .{
            jsonStr(o, "name", "-"),
            if (conn) "connected" else "disconnected",
            jsonStr(o, "mode", "-"),
        });
    }
}
test "ctl usage errors and bilingual language switching" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var env = std.process.Environ.Map.init(gpa);
    var out: std.Io.Writer.Allocating = .init(gpa);
    var err: std.Io.Writer.Allocating = .init(gpa);
    const c_help_en = try run(gpa, &env, &.{ "--lang", "en-US", "--help" }, &out.writer, &err.writer);
    try std.testing.expectEqual(EXIT_OK, c_help_en);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "Liuguang Control CLI") != null);
    out.clearRetainingCapacity();
    const c_help_zh = try run(gpa, &env, &.{ "--help", "--lang=zh-Hans" }, &out.writer, &err.writer);
    try std.testing.expectEqual(EXIT_OK, c_help_zh);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "流光控制端 CLI") != null);
    out.clearRetainingCapacity();
    err.clearRetainingCapacity();
    const c_dur = try run(gpa, &env, &.{ "--socket", "/tmp/nonexistent-lg.sock", "transition", "fade", "--duration", "99999" }, &out.writer, &err.writer);
    try std.testing.expectEqual(EXIT_USAGE, c_dur);
    err.clearRetainingCapacity();
    const c_zoom = try run(gpa, &env, &.{ "set", "/tmp/a.png", "--zoom", "-1" }, &out.writer, &err.writer);
    try std.testing.expectEqual(EXIT_USAGE, c_zoom);
    err.clearRetainingCapacity();
    const c_ease = try run(gpa, &env, &.{ "transition", "fade", "--easing=bogus", "--socket=/tmp/nonexistent-lg.sock" }, &out.writer, &err.writer);
    try std.testing.expectEqual(EXIT_USAGE, c_ease);
    err.clearRetainingCapacity();
    const c_subhelp = try run(gpa, &env, &.{ "set", "--help" }, &out.writer, &err.writer);
    try std.testing.expectEqual(EXIT_OK, c_subhelp);
    err.clearRetainingCapacity();
    const c_unreach_zh = try run(gpa, &env, &.{ "--lang", "zh", "status", "--socket=/tmp/nonexistent-lg-xyz.sock" }, &out.writer, &err.writer);
    try std.testing.expectEqual(EXIT_UNAVAILABLE, c_unreach_zh);
    try std.testing.expect(std.mem.indexOf(u8, err.written(), "无法连接") != null);
    err.clearRetainingCapacity();
    const c_unreach_en = try run(gpa, &env, &.{ "--lang", "en", "status", "--socket=/tmp/nonexistent-lg-xyz.sock" }, &out.writer, &err.writer);
    try std.testing.expectEqual(EXIT_UNAVAILABLE, c_unreach_en);
    try std.testing.expect(std.mem.indexOf(u8, err.written(), "cannot connect") != null);
}

test {
    _ = tui;
}
