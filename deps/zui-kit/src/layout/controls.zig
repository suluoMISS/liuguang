// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const types = @import("../types.zig");
const tokens = @import("../tokens.zig");
const icons = @import("../icons.zig");
const units = @import("../units.zig");
const Painter = @import("../paint/paint.zig").Painter;
const text = @import("../text/text.zig");
const layout = @import("layout.zig");
const motion = @import("motion.zig");

const Allocator = std.mem.Allocator;
const Rect = units.Rect;
const Node = types.Node;
const Box = layout.Box;

pub const State = types.State;
pub const Edit = struct {
    text: []const u8,
    caret: u32,
    anchor: u32,
    preedit: []const u8,
    scroll_y: f32 = 0,
};
pub const Composed = struct {
    text: []const u8,
    caret: u32,
    anchor: u32,
};

const plain: types.Paint = .{};
const line_height = tokens.font.line_height;
const bullet = "\u{2022}";
const focus_line: f32 = 1.5;

fn paintOf(n: *const Node) *const types.Paint {
    return n.style.paint orelse &plain;
}

fn boxy(n: *const Node) bool {
    return switch (n.widget) {
        .button, .choice, .menu, .file_picker => true,
        else => false,
    };
}

fn field(n: *const Node) bool {
    return n.widget == .text_input or n.widget == .text_area;
}

pub fn textStyle(n: *const Node) text.Style {
    const s = n.style;
    const p = paintOf(n);
    const multi = s.text_wrap or n.widget == .text_area;
    return .{
        .size = s.font_size * n.text_scale,
        .weight = p.font_weight orelse 400,
        .color = s.foreground,
        .alignment = if (boxy(n) and n.widget != .choice and p.text_align == .start)
            .center
        else
            p.text_align,
        .vertical = if (n.widget == .text_area) .top else .middle,
        .wrap = multi,
        .lines = if (multi) 0 else 1,
        .line_height = p.line_height orelse 0,
        .letter_spacing = p.letter_spacing orelse 0,
        .families = p.font_families,
        .language = n.language,
        .writing_mode = s.writing_mode,
    };
}

pub fn textRect(n: *const Node, box: *const Box) Rect {
    const s = n.style;
    const pad = layout.padEdges(s);
    const margin: f32 = if (field(n)) tokens.space.s2 else 0;
    const left = pad[3] + margin;
    const right = pad[1] + margin;
    const extra_y: f32 = if (n.widget == .text_area) 6 else 0;
    const top = pad[0] + extra_y;
    const bottom = pad[2] + extra_y;
    const w = @max(0, box.rect.w - left - right);
    const h = @max(0, box.rect.h - top - bottom);
    var r: Rect = .{ .x = box.rect.x + left, .y = box.rect.y + top, .w = w, .h = h };
    switch (n.widget) {
        .toggle => {
            r.x += tokens.size.toggle_chrome;
            r.w = @max(0, r.w - tokens.size.toggle_chrome);
        },
        .choice, .button => {
            const lead: f32 = if (paintOf(n).symbol != null) tokens.size.lead_room else 0;
            r.x += lead;
            r.w = @max(0, r.w - lead - @as(f32, if (n.widget == .choice) 24 else 0));
        },
        .menu => r.w = @max(0, r.w - 24),
        .range => r.h = @min(r.h, s.font_size * line_height),
        else => {},
    }
    return r;
}

pub fn track(n: *const Node, box: *const Box) Rect {
    const s = n.style;
    const pad = layout.padEdges(s);
    const spec = paintOf(n).range;
    const thumb = if (spec) |g| g.thumb_size else 14;
    const height = if (spec) |g| g.track_height else 4;
    const label: f32 = if (paintOf(n).hide_label) 0 else s.font_size * line_height;
    const top = box.rect.y + pad[0] + label;
    const room = @max(0, box.rect.h - pad[0] - pad[2] - label);
    const left = box.rect.x + pad[3] + thumb / 2;
    const w = @max(0, box.rect.w - pad[1] - pad[3] - thumb);
    return .{ .x = left, .y = top + (room - height) / 2, .w = w, .h = height };
}

fn dim(c: units.Color, a: f32) units.Color {
    return .{ c[0], c[1], c[2], c[3] * a };
}

fn maskText(buf: []u8, source: []const u8) []const u8 {
    const count = @min(
        buf.len / bullet.len,
        std.unicode.utf8CountCodepoints(source) catch source.len,
    );
    for (0..count) |i| @memcpy(buf[i * bullet.len ..][0..bullet.len], bullet);
    return buf[0 .. count * bullet.len];
}

fn maskOffset(source: []const u8, offset: u32) u32 {
    const head = source[0..@min(offset, source.len)];
    return @intCast((std.unicode.utf8CountCodepoints(head) catch head.len) * bullet.len);
}

pub fn textAreaRows(
    rows: u16,
    min_rows: u16,
    max_rows: u16,
    measured_h: f32,
    line_h: f32,
) f32 {
    if (min_rows == 0 and max_rows == 0) return @floatFromInt(rows);
    const floor_rows: u16 = if (min_rows > 0)
        min_rows
    else if (max_rows > 0)
        @min(@max(@as(u16, 1), rows), max_rows)
    else
        @max(@as(u16, 1), rows);
    const wrapped: f32 = if (line_h > 0 and measured_h > 0) @ceil(measured_h / line_h) else 1;
    var count = @max(@as(f32, @floatFromInt(floor_rows)), wrapped);
    if (max_rows > 0) {
        const cap: f32 = @floatFromInt(@max(max_rows, floor_rows));
        count = @min(count, cap);
    }
    return count;
}

pub fn textAreaHeightFor(n: *const Node, measured_h: f32) f32 {
    const w = n.widget.text_area;
    const ts = textStyle(n);
    const lh = if (ts.line_height > 0) ts.line_height else ts.size * line_height;
    const rows = textAreaRows(w.rows, w.min_rows, w.max_rows, measured_h, lh);
    const pad = layout.padEdges(n.style);
    const extra_pad: f32 = if (w.min_rows > 0 or w.max_rows > 0) pad[0] + pad[2] else 0;
    return rows * lh + 12 + extra_pad;
}

pub fn textAreaHeight(texts: *text.Text, n: *const Node, avail_w: f32) f32 {
    const w = n.widget.text_area;
    if (w.min_rows == 0 and w.max_rows == 0) return textAreaHeightFor(n, 0);
    const ts = textStyle(n);
    const lh = if (ts.line_height > 0) ts.line_height else ts.size * line_height;
    const pad = layout.padEdges(n.style);
    const inner_w = @max(1, avail_w - pad[1] - pad[3] - 2 * tokens.space.s2);
    var mh = if (w.value.len > 0) texts.measure(w.value, inner_w, &ts)[1] else lh;
    if (w.value.len > 0 and w.value[w.value.len - 1] == '\n') mh += lh;
    return textAreaHeightFor(n, mh);
}

pub fn caretScrollY(
    current: f32,
    caret_y: f32,
    caret_h: f32,
    view_h: f32,
    content_h: f32,
) f32 {
    if (!(view_h > 0)) return 0;
    const max_scroll = @max(0, content_h - view_h);
    var scroll = std.math.clamp(current, 0, max_scroll);
    if (caret_y < scroll) {
        scroll = caret_y;
    } else if (caret_y + caret_h > scroll + view_h) {
        scroll = caret_y + caret_h - view_h;
    }
    return std.math.clamp(scroll, 0, max_scroll);
}

pub fn composeEdit(arena: Allocator, e: *const Edit, secret: bool) Allocator.Error!Composed {
    if (secret) {
        const count = std.unicode.utf8CountCodepoints(e.text) catch e.text.len;
        const buf = try arena.alloc(u8, count * bullet.len);
        return .{
            .text = maskText(buf, e.text),
            .caret = maskOffset(e.text, e.caret),
            .anchor = maskOffset(e.text, e.anchor),
        };
    }
    if (e.preedit.len > 0 and e.caret <= e.text.len) {
        const total = e.text.len + e.preedit.len;
        const buf = try arena.alloc(u8, total);
        const after = e.caret + e.preedit.len;
        @memcpy(buf[0..e.caret], e.text[0..e.caret]);
        @memcpy(buf[e.caret..after], e.preedit);
        @memcpy(buf[after..total], e.text[e.caret..]);
        const caret = e.caret + @as(u32, @intCast(e.preedit.len));
        return .{ .text = buf, .caret = caret, .anchor = caret };
    }
    return .{ .text = e.text, .caret = e.caret, .anchor = e.anchor };
}

fn editField(
    p: *Painter,
    texts: *text.Text,
    n: *const Node,
    box: *const Box,
    state: State,
    edit: ?*const Edit,
    secret: bool,
) void {
    const s = n.style;
    const arena = p.arena.allocator();
    const multi = n.widget == .text_area;
    const value = switch (n.widget) {
        .text_input => |w| w.value,
        .text_area => |w| w.value,
        else => "",
    };
    const area = textRect(n, box);
    const ts = textStyle(n);
    p.save();
    defer p.restore();
    p.clip(area, 0);
    const e = edit orelse {
        if (value.len == 0) {
            var faint = ts;
            faint.color = dim(s.foreground, 0.5);
            texts.draw(n.label, area, &faint);
        } else if (secret) {
            const count = std.unicode.utf8CountCodepoints(value) catch value.len;
            const buf = arena.alloc(u8, count * bullet.len) catch return;
            texts.draw(maskText(buf, value), area, &ts);
        } else texts.draw(value, area, &ts);
        return;
    };
    const composed = composeEdit(arena, e, secret) catch return;
    const shown = composed.text;
    const caret = composed.caret;
    const anchor = composed.anchor;
    const size: [2]f32 = if (multi) .{ area.w, 0 } else .{ area.w, area.h };
    const c = texts.caret(shown, size, &ts, caret);
    const content_h: f32 = if (multi)
        @max(texts.measure(shown, area.w, &ts)[1], c.y + c.h)
    else
        area.h;
    const scroll_y: f32 = if (multi) caretScrollY(e.scroll_y, c.y, c.h, area.h, content_h) else 0;
    if (caret != anchor) {
        const from = @min(caret, anchor);
        const to = @max(caret, anchor);
        for (texts.selection(arena, shown, size, &ts, from, to)) |r| {
            const marked: Rect = .{
                .x = area.x + r.x,
                .y = area.y + r.y - scroll_y,
                .w = r.w,
                .h = r.h,
            };
            p.fill(marked, @splat(0), dim(s.foreground, 0.3));
        }
    }
    const draw_area: Rect = if (multi)
        .{ .x = area.x, .y = area.y - scroll_y, .w = area.w, .h = @max(area.h, content_h + 1) }
    else
        area;
    texts.draw(shown, draw_area, &ts);
    if (state.focused) {
        const bar: Rect = .{
            .x = area.x + c.x,
            .y = area.y + c.y - scroll_y,
            .w = 1.5,
            .h = c.h,
        };
        p.fill(bar, @splat(0), s.foreground);
    }
}

pub fn barSpan(n: *const Node, box: *const Box, a: usize) ?[2]f32 {
    const s = n.style;
    const len = if (a == 1) box.rect.h else box.rect.w;
    const on = if (a == 1) s.scroll_y or n.widget == .popup else s.scroll_x;
    if (s.hide_scroll_bar or !on or box.content[a] <= len + 1) return null;
    const size = @max(24, len * len / box.content[a]);
    return .{ size, (len - size) / (box.content[a] - len) };
}

pub fn barThumb(n: *const Node, box: *const Box, a: usize) ?Rect {
    const span = barSpan(n, box, a) orelse return null;
    const r = box.rect;
    const at = span[1] * box.scroll[a];
    if (a == 1) return .{ .x = r.x + r.w - 7, .y = r.y + at, .w = 4, .h = span[0] };
    return .{ .x = r.x + at, .y = r.y + r.h - 7, .w = span[0], .h = 4 };
}

pub fn locateRect(n: *const Node, box: *const Box) ?Rect {
    if (!box.away) return null;
    const v = box.clip.overlap(box.rect);
    if (n.label.len == 0) return .{ .x = v.x + v.w - 76, .y = v.y + v.h - 48, .w = 40, .h = 40 };
    return .{ .x = v.x + v.w - 148, .y = v.y + v.h - 28, .w = 120, .h = 20 };
}

pub fn bars(p: *Painter, texts: *text.Text, n: *const Node, box: *const Box, tag: u32) void {
    p.group(tag, null, 0, .{ 1, 0, 0, 1, 0, 0 }, null);
    for (0..2) |a| if (barThumb(n, box, a)) |t| p.fill(t, @splat(2), dim(n.style.foreground, 0.14));
    p.restore();
    const r = locateRect(n, box) orelse return;
    if (n.label.len == 0) {
        const icon = icons.symbol(.locate, 1, false);
        p.fill(r, @splat(20), p.theme.card);
        p.symbol(icon, .{ .x = r.x + 9, .y = r.y + 9, .w = 22, .h = 22 }, p.theme.muted);
        return;
    }
    var ts = textStyle(n);
    ts.size = 12;
    ts.color = p.theme.muted;
    ts.alignment = .end;
    texts.draw(n.label, r, &ts);
}

fn controlEaseTag(scene: u32, id: []const u8, r: Rect, is_thumb: bool) u32 {
    var h = std.hash.Wyhash.init(scene);
    h.update(id);
    if (is_thumb) {
        const band = [2]i32{ @intFromFloat(@round(r.y)), @intFromFloat(@round(r.h)) };
        h.update(std.mem.asBytes(&band));
    } else {
        const place = [4]i32{
            @intFromFloat(@round(r.x)),
            @intFromFloat(@round(r.y)),
            @intFromFloat(@round(r.w)),
            @intFromFloat(@round(r.h)),
        };
        h.update(std.mem.asBytes(&place));
    }
    return @max(1, @as(u32, @truncate(h.final())));
}

fn drawToggle(
    p: *Painter,
    scene: u32,
    n: *const Node,
    r: Rect,
    checked: bool,
    tag: u32,
    pace: ?types.Transition,
) void {
    const pad = layout.padEdges(n.style);
    const at = Rect{ .x = r.x + pad[3], .y = r.y + (r.h - 20) / 2, .w = 36, .h = 20 };
    const shift: f32 = if (checked) 18 else 2;
    const knob = Rect{ .x = at.x + shift, .y = at.y + 2, .w = 16, .h = 16 };
    p.eased(tag +% 7, pace);
    p.fill(at, @splat(10), if (checked) p.theme.accent else p.theme.rail);
    var kh = std.hash.Wyhash.init(scene);
    kh.update(n.id);
    const ky: i32 = @intFromFloat(@round(at.y));
    kh.update(std.mem.asBytes(&ky));
    const ktag = @max(1, @as(u32, @truncate(kh.final())));
    p.eased(ktag, pace);
    p.shadow(knob, @splat(8), tokens.shadow.knob);
    p.eased(ktag +% 2, pace);
    p.fill(knob, @splat(8), if (checked) p.theme.on_accent else p.theme.knob);
    p.eased(0, null);
}

pub fn draw(
    p: *Painter,
    texts: *text.Text,
    scene: u32,
    n: *const Node,
    box: *const Box,
    state: State,
    edit: ?*const Edit,
) void {
    if (!box.shown) return;
    const s = n.style;
    const pt = paintOf(n);
    const r = box.rect;
    const rad: @Vector(4, f32) = s.corners orelse @splat(s.radius);
    p.save();
    defer p.restore();
    const pace = if (state.pressed and pt.ease != null) motion.linear else pt.ease;
    const eased = pt.ease != null;
    const tag = controlEaseTag(scene, n.id, r, pt.thumb);
    defer p.eased(0, null);
    if (!n.enabled) p.opacity(pt.disabled_alpha orelse tokens.opacity.disabled);
    const seg = if (pt.thumb and pt.shadow != null) p.look.under.segment else null;
    if (seg) |under| {
        p.eased(tag, pace);
        p.shadow(r, rad, under);
    }
    if (pt.shadow) |sh| {
        p.eased(tag +% 2, pace);
        p.shadow(r, rad, sh);
    }
    const ground = if (box.unstuck) dim(s.background, 0) else s.background;
    if (s.background[3] > 0 or eased) {
        p.eased(tag +% 4, pace);
        p.fill(r, rad, ground);
    }
    const lit = !pt.hide_lift and (boxy(n) or n.widget == .item);
    const held = state.pressed and !pt.hide_lift and n.widget != .range;
    const lift: f32 = if (held) 0.12 else if (lit and state.hovered) 0.06 else 0;
    if (lift > 0 or (lit and eased)) {
        p.eased(tag +% 5, pace);
        p.fill(r, rad, dim(s.foreground, lift));
    }
    p.eased(0, null);
    for (pt.gradients) |g| p.gradient(r, rad, g);
    if (pt.image) |url| _ = p.picture(url, r, pt.image_fit, rad, 1, false);
    const lit_ink = if (state.hovered and !n.selected) pt.hover_ink else null;
    if (pt.symbol) |sy| {
        const pad = layout.padEdges(s);
        const leads = n.widget == .choice or n.widget == .button;
        const lead = leads and !pt.hide_label and n.label.len > 0;
        const fit = @min(r.w - pad[1] - pad[3], r.h - pad[0] - pad[2]);
        const side = if (lead) tokens.size.lead_icon else fit;
        const inset: [2]f32 = .{ if (lead) pad[3] else (r.w - side) / 2, (r.h - side) / 2 };
        const spot: Rect = .{ .x = r.x + inset[0], .y = r.y + inset[1], .w = side, .h = side };
        p.symbol(sy, spot, lit_ink orelse s.foreground);
    }
    if (pt.polyline.len > 0) p.polyline(pt.polyline, r, s.foreground, 1.5);
    const focused = state.focused and s.focus_width != null;
    const lit_edge = lit_ink orelse s.border_color;
    const edge = if (focused) p.theme.accent_line else lit_edge;
    if (s.border > 0 or (eased and !pt.thumb)) {
        p.eased(tag +% 6, pace);
        const bw = if (s.border > 0) (if (focused) focus_line else s.border) else 1;
        p.outline(r, rad, if (s.border > 0) edge else dim(edge, 0), bw);
        p.eased(0, null);
    }
    const ring: Rect = .{ .x = r.x - 1, .y = r.y - 1, .w = r.w + 2, .h = r.h + 2 };
    const wider = rad + @as(@Vector(4, f32), @splat(1));
    var label = n.label.len > 0;
    switch (n.widget) {
        .image => |im| {
            label = false;
            _ = p.picture(im.url, r, pt.image_fit, rad, im.opacity, im.flip_y);
        },
        .toggle => |w| drawToggle(p, scene, n, r, w.checked, tag, pace),
        .range => |w| {
            const spec = pt.range;
            const tr = track(n, box);
            const span = w.max - w.min;
            const moved = w.value - w.min;
            const frac: f32 = if (span > 0) @floatCast(std.math.clamp(moved / span, 0, 1)) else 0;
            const back = if (spec) |g| g.background else dim(s.foreground, 0.25);
            const knob = if (spec) |g| g.thumb else s.foreground;
            const rest: f32 = if (spec) |g| g.thumb_size else 14;
            const active: f32 = if (spec) |g| g.active_thumb_size else rest;
            const size = if (rest == 0 or state.pressed) active else rest;
            const seen: f32 = if (rest > 0 or state.hovered or state.pressed) 1 else 0;
            const lead = if (frac > 0) s.foreground else dim(s.foreground, 0);
            const round: @Vector(4, f32) = @splat(tr.h / 2);
            p.fill(tr, round, back);
            p.fill(.{ .x = tr.x, .y = tr.y, .w = @max(tr.w * frac, tr.h), .h = tr.h }, round, lead);
            const left = tr.x + tr.w * frac - size / 2;
            const dot: Rect = .{ .x = left, .y = tr.y + (tr.h - size) / 2, .w = size, .h = size };
            if (rest > 0) p.shadow(dot, @splat(size / 2), tokens.shadow.dark.thumb);
            p.fill(dot, @splat(size / 2), dim(knob, seen));
        },
        .choice, .menu => if (!pt.hide_label) {
            const pad = layout.padEdges(s);
            const down = icons.symbol(.down, 1, false);
            const side: f32 = if (n.widget == .choice) 12 else 16;
            const right = r.x + r.w - pad[1] - side;
            const middle = r.y + (r.h - side) / 2;
            const ink = if (n.widget == .choice) p.theme.muted else s.foreground;
            p.symbol(down, .{ .x = right, .y = middle, .w = side, .h = side }, ink);
        },
        .popup => |w| {
            label = false;
            const round: @Vector(4, f32) = @splat(tokens.radius.xl);
            if (w.open and s.background[3] == 0) {
                p.shadow(r, round, tokens.shadow.dark.float);
                p.fill(r, round, p.theme.popover);
            }
            if (w.open and s.border == 0) p.outline(r, round, p.theme.border, 1);
        },
        .text_input => |w| {
            label = false;
            editField(p, texts, n, box, state, edit, w.secret);
        },
        .text_area => {
            label = false;
            editField(p, texts, n, box, state, edit, false);
        },
        .custom => |w| {
            label = false;
            w.draw(w.context, p, texts, r, state);
        },
        .container, .window_list, .window_surface => label = false,
        .surface, .gesture, .drag_region => label = false,
        else => {},
    }
    if (state.ring and !field(n)) p.outline(ring, wider, s.foreground, focus_line);
    if (pt.hide_label and n.widget != .text) label = false;
    if (label) {
        var ts = textStyle(n);
        if (lit_ink) |col| ts.color = col;
        texts.draw(n.label, textRect(n, box), &ts);
    }
}

const fixtures = @import("../fixtures.zig");

fn fixture(widget: types.Widget) Node {
    return fixtures.node("", widget, &fixtures.plain);
}

test "a button text is centered and a text area text wraps from the top" {
    const button = fixture(.{ .button = "Play" });
    try std.testing.expectEqual(types.TextAlign.center, textStyle(&button).alignment);
    try std.testing.expectEqual(@as(u16, 1), textStyle(&button).lines);
    const area = fixture(.{ .text_area = .{
        .label = "",
        .value = "",
        .rows = 3,
    } });
    const style = textStyle(&area);
    try std.testing.expect(style.wrap);
    try std.testing.expectEqual(@as(u16, 0), style.lines);
    try std.testing.expect(style.vertical == .top);
    const line = textStyle(&fixture(fixtures.input("")));
    try std.testing.expect(!line.wrap);
    try std.testing.expect(line.vertical == .middle);
    try std.testing.expectEqual(types.TextAlign.start, line.alignment);
}

test "a text field insets its text by the padding and the field margin" {
    const style: types.Style = .{ .padding = .{ 4, 2 } };
    const node = fixtures.node("", fixtures.input(""), &style);
    const blank = "";
    const switch_off: types.Widget = .{ .toggle = .{ .label = blank, .checked = false } };
    const toggle = fixtures.node("", switch_off, &style);
    const box: Box = .{ .rect = .{ .x = 10, .y = 20, .w = 200, .h = 40 } };
    try fixtures.expectRect(.{ .x = 22, .y = 22, .w = 176, .h = 36 }, textRect(&node, &box));
    try fixtures.expectRect(.{ .x = 58, .y = 22, .w = 148, .h = 36 }, textRect(&toggle, &box));
}

test "a range track keeps room for the label and the thumb" {
    const style: types.Style = .{ .padding = .{ 5, 3 }, .font_size = 10 };
    const node = fixtures.node("", fixtures.slider(), &style);
    const box: Box = .{ .rect = .{ .x = 0, .y = 0, .w = 214, .h = 60 } };
    try fixtures.expectRect(.{ .x = 12, .y = 36, .w = 190, .h = 4 }, track(&node, &box));
}

test "a secret value shows one bullet for each character" {
    var buf: [16]u8 = undefined;
    try std.testing.expectEqualStrings("\u{2022}\u{2022}\u{2022}", maskText(&buf, "abc"));
    try std.testing.expectEqualStrings("\u{2022}\u{2022}", maskText(&buf, "\u{4f60}\u{597d}"));
    var small: [6]u8 = undefined;
    try std.testing.expectEqualStrings("\u{2022}\u{2022}", maskText(&small, "abc"));
}

test "a caret offset in a secret value counts bullets" {
    try std.testing.expectEqual(@as(u32, 3), maskOffset("\u{4f60}\u{597d}", 3));
    try std.testing.expectEqual(@as(u32, 9), maskOffset("abc", 99));
    try std.testing.expectEqual(@as(u32, 0), maskOffset("abc", 0));
}

test "a scroll bar thumb follows the scroll offset 3 px inside the edge, hides without scroll" {
    const style: types.Style = .{ .scroll_y = true };
    const node = fixtures.node("", .container, &style);
    const rect: Rect = .{ .x = 10, .y = 20, .w = 50, .h = 100 };
    var box: Box = .{ .rect = rect, .content = .{ 50, 400 }, .scroll = .{ 0, 150 } };
    try fixtures.expectRect(.{ .x = 53, .y = 57.5, .w = 4, .h = 25 }, barThumb(&node, &box, 1).?);
    try std.testing.expect(barThumb(&node, &box, 0) == null);
    const both: types.Style = .{ .scroll_x = true, .scroll_y = true };
    const wide: Box = .{ .rect = rect, .content = .{ 200, 400 }, .scroll = .{ 75, 150 } };
    const across = barThumb(&fixtures.node("", .container, &both), &wide, 0).?;
    try fixtures.expectRect(.{ .x = 23, .y = 113, .w = 24, .h = 4 }, across);
    box.content = .{ 50, 100 };
    try std.testing.expect(barThumb(&node, &box, 1) == null);
    const hidden: types.Style = .{ .scroll_y = true, .hide_scroll_bar = true };
    box.content = .{ 50, 400 };
    try std.testing.expect(barThumb(&fixtures.node("", .container, &hidden), &box, 1) == null);
}

test "composeEdit and arena selection handle > 2048 bytes with IME preedit without truncation" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const big = try arena.allocator().alloc(u8, 3072);
    @memset(big, 'a');
    const pre = "\u{65e5}\u{672c}\u{8a9e}";
    const ed: Edit = .{ .text = big, .caret = 1500, .anchor = 1500, .preedit = pre };
    const got = try composeEdit(arena.allocator(), &ed, false);
    try std.testing.expectEqual(@as(usize, 3072 + pre.len), got.text.len);
    try std.testing.expectEqualStrings(pre, got.text[1500 .. 1500 + pre.len]);
    try std.testing.expectEqual(@as(u32, 1500 + @as(u32, @intCast(pre.len))), got.caret);
    try std.testing.expectEqual(got.caret, got.anchor);

    const masked = try composeEdit(arena.allocator(), &ed, true);
    try std.testing.expectEqual(@as(usize, 3072 * bullet.len), masked.text.len);
    try std.testing.expectEqual(@as(u32, 1500 * @as(u32, @intCast(bullet.len))), masked.caret);

    const lines_mod = @import("../text/lines.zig");
    const line_count: usize = 100;
    const clusters = try arena.allocator().alloc(lines_mod.PCluster, line_count);
    const lines = try arena.allocator().alloc(lines_mod.PLine, line_count);
    for (0..line_count) |idx| {
        const start: u32 = @intCast(idx * 30);
        clusters[idx] = .{ .start = start, .end = start + 30, .x = 0, .width = 180, .rtl = false };
        lines[idx] = .{
            .start = start,
            .end = start + 30,
            .x = 0,
            .top = @as(f32, @floatFromInt(idx)) * 18,
            .width = 180,
            .height = 18,
            .cluster = @intCast(idx),
            .clusters = 1,
        };
    }
    const laid: lines_mod.Layout = .{
        .clusters = clusters,
        .lines = lines,
        .width = 180,
        .height = @as(f32, @floatFromInt(line_count)) * 18,
    };
    const rects = lines_mod.selection(&laid, arena.allocator(), 0, 0, line_count * 30);
    try std.testing.expectEqual(line_count, rects.len);
    try fixtures.expectRect(.{ .x = 0, .y = 99 * 18, .w = 180, .h = 18 }, rects[99]);
}

test "text_area honors min_rows and max_rows auto-grow and preserves rows when both are zero" {
    try std.testing.expectEqual(@as(f32, 3), textAreaRows(3, 0, 0, 200, 20));
    try std.testing.expectEqual(@as(f32, 2), textAreaRows(3, 2, 6, 20, 20));
    try std.testing.expectEqual(@as(f32, 4), textAreaRows(3, 2, 6, 80, 20));
    try std.testing.expectEqual(@as(f32, 6), textAreaRows(3, 2, 6, 200, 20));
    try std.testing.expectEqual(@as(f32, 10), textAreaRows(3, 2, 0, 200, 20));
    try std.testing.expectEqual(@as(f32, 2), textAreaRows(3, 0, 2, 200, 20));

    const style: types.Style = .{ .font_size = 10, .padding_edges = .{ 4, 6, 8, 6 } };
    const area: types.Widget = .{ .text_area = .{
        .rows = 3,
        .min_rows = 2,
        .max_rows = 5,
    } };
    const node = fixtures.node("ta", area, &style);
    const lh = 10 * line_height;
    try std.testing.expectApproxEqAbs(2 * lh + 12 + 12, textAreaHeightFor(&node, lh), 0.001);
    try std.testing.expectApproxEqAbs(4 * lh + 12 + 12, textAreaHeightFor(&node, 4 * lh), 0.001);
    try std.testing.expectApproxEqAbs(5 * lh + 12 + 12, textAreaHeightFor(&node, 9 * lh), 0.001);
}

test "caretScrollY keeps the caret line inside the visible text_area viewport" {
    try std.testing.expectApproxEqAbs(@as(f32, 0), caretScrollY(0, 0, 20, 60, 200), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0), caretScrollY(0, 40, 20, 60, 200), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 20), caretScrollY(0, 60, 20, 60, 200), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 140), caretScrollY(20, 180, 20, 60, 200), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 140), caretScrollY(140, 140, 20, 60, 200), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 120), caretScrollY(140, 120, 20, 60, 200), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0), caretScrollY(50, 20, 20, 60, 40), 0.001);
}
