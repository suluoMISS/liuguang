// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const linux = std.os.linux;
const loop = @import("loop");
const c = @import("wayland");
const w = @import("window.zig");
const L = @import("linux.zig");

const mimes = [_][:0]const u8{ "text/plain;charset=utf-8", "UTF8_STRING", "text/plain" };
const png_mime: [:0]const u8 = "image/png";
const limit = 1 << 20;
const image_limit = 16 << 20;

const Offer = struct {
    proxy: ?*c.struct_wl_data_offer,
    rank: usize = mimes.len,
    files: bool = false,
    image: bool = false,
};

const Kind = enum { send, paste, drop };

const Job = struct {
    win: *L.Window,
    fd: i32,
    kind: Kind,
    watcher: loop.Watcher = .{},
    bytes: std.ArrayList(u8) = .empty,
    offset: usize = 0,
};

pub const State = struct {
    manager: ?*c.struct_wl_data_device_manager = null,
    device: ?*c.struct_wl_data_device = null,
    source: ?*c.struct_wl_data_source = null,
    value: []u8 = &.{},
    image: []u8 = &.{},
    selection: ?*Offer = null,
    drag: ?*Offer = null,
    jobs: std.ArrayList(*Job) = .empty,
};

const device_listener = L.listener(c.struct_wl_data_device_listener, .{
    .data_offer = &onOffer,
    .enter = &onEnter,
    .leave = &onLeave,
    .drop = &onDrop,
    .selection = &onSelection,
});
const offer_listener = L.listener(c.struct_wl_data_offer_listener, .{ .offer = &onMime });
const source_listener = L.listener(
    c.struct_wl_data_source_listener,
    .{ .send = &onSend, .cancelled = &onCancelled },
);

pub fn bind(win: *L.Window) void {
    const cl = &win.clip;
    if (cl.device != null or cl.manager == null or win.seat == null) return;
    cl.device = c.wl_data_device_manager_get_data_device(cl.manager, win.seat);
    _ = c.wl_data_device_add_listener(cl.device, &device_listener, win);
}

fn nonblock(fd: i32) void {
    _ = linux.fcntl(fd, linux.F.SETFL, @as(usize, @as(u32, @bitCast(linux.O{ .NONBLOCK = true }))));
}

fn finish(job: *Job) void {
    const win = job.win;
    win.events.unwatch(&job.watcher);
    _ = linux.close(job.fd);
    for (win.clip.jobs.items, 0..) |item, i| {
        if (item == job) {
            _ = win.clip.jobs.swapRemove(i);
            break;
        }
    }
    job.bytes.deinit(win.gpa);
    win.gpa.destroy(job);
}

fn start(win: *L.Window, kind: Kind, fd: i32, bytes: []const u8) void {
    const job = win.gpa.create(Job) catch {
        _ = linux.close(fd);
        return;
    };
    job.* = .{ .win = win, .fd = fd, .kind = kind };
    win.clip.jobs.append(win.gpa, job) catch return finish(job);
    job.bytes.appendSlice(win.gpa, bytes) catch return finish(job);
    const interest: loop.Interest = if (kind == .send) .write else .read;
    const cb = loop.SourceCallback.init(job, step);
    win.events.watch(&job.watcher, fd, interest, cb) catch return finish(job);
}

fn step(job: *Job, _: loop.Readiness) void {
    var chunk: [8192]u8 = undefined;
    if (job.kind == .send) {
        while (job.offset < job.bytes.items.len) {
            const tail = job.bytes.items[job.offset..];
            const rc = linux.write(job.fd, tail.ptr, tail.len);
            switch (linux.errno(rc)) {
                .SUCCESS => job.offset += rc,
                .AGAIN => return,
                .INTR => {},
                else => break,
            }
        }
        return finish(job);
    }
    while (true) {
        const rc = linux.read(job.fd, &chunk, chunk.len);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) return received(job);
                if (job.bytes.items.len + rc > limit) return finish(job);
                job.bytes.appendSlice(job.win.gpa, chunk[0..rc]) catch return finish(job);
            },
            .AGAIN => return,
            .INTR => {},
            else => return finish(job),
        }
    }
}

fn unescape(text: []u8) []u8 {
    var i: usize = 0;
    var o: usize = 0;
    while (i < text.len) : (o += 1) {
        if (text[i] == '%' and i + 2 < text.len) {
            if (std.fmt.parseInt(u8, text[i + 1 .. i + 3], 16)) |byte| {
                text[o] = byte;
                i += 3;
                continue;
            } else |_| {}
        }
        text[o] = text[i];
        i += 1;
    }
    return text[0..o];
}

fn received(job: *Job) void {
    const win = job.win;
    defer finish(job);
    if (job.kind == .paste) return win.emit(.{ .paste = job.bytes.items });
    var paths: std.ArrayList([]const u8) = .empty;
    defer paths.deinit(win.gpa);
    var lines = std.mem.tokenizeAny(u8, job.bytes.items, "\r\n");
    while (lines.next()) |line| {
        const rest = if (std.mem.startsWith(u8, line, "file://localhost/"))
            line[16..]
        else if (std.mem.startsWith(u8, line, "file:///"))
            line[7..]
        else
            continue;
        paths.append(win.gpa, unescape(@constCast(rest))) catch return;
    }
    if (paths.items.len > 0) win.emit(.{ .files = paths.items });
}

fn receive(win: *L.Window, offer: *Offer, mime: [:0]const u8) ?i32 {
    var fds: [2]i32 = undefined;
    if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true })) != .SUCCESS) return null;
    nonblock(fds[0]);
    c.wl_data_offer_receive(offer.proxy, mime.ptr, fds[1]);
    _ = linux.close(fds[1]);
    win.flush();
    return fds[0];
}

pub fn set(win: *L.Window, text: []const u8) void {
    const cl = &win.clip;
    const device = cl.device orelse return;
    if (!win.focused or win.serial == 0 or text.len > limit) return;
    const source = c.wl_data_device_manager_create_data_source(cl.manager) orelse return;
    const copy = win.gpa.dupe(u8, text) catch return c.wl_data_source_destroy(source);
    if (cl.source) |old| c.wl_data_source_destroy(old);
    win.gpa.free(cl.value);
    win.gpa.free(cl.image);
    cl.source = source;
    cl.value = copy;
    cl.image = &.{};
    _ = c.wl_data_source_add_listener(source, &source_listener, win);
    for (mimes) |mime| c.wl_data_source_offer(source, mime.ptr);
    c.wl_data_device_set_selection(device, source, win.serial);
    win.flush();
}

pub fn paste(win: *L.Window) void {
    const cl = &win.clip;
    if (cl.source != null) return win.emit(.{ .paste = cl.value });
    const offer = cl.selection orelse return win.emit(.{ .paste = "" });
    const fd = if (offer.rank < mimes.len) receive(win, offer, mimes[offer.rank]) else null;
    if (fd) |f| start(win, .paste, f, "") else win.emit(.{ .paste = "" });
}

pub fn writeImage(win: *L.Window, img: w.ClipboardImage) bool {
    if (img.png.len == 0 or img.png.len > image_limit) return false;
    const cl = &win.clip;
    const device = cl.device orelse return false;
    if (!win.focused or win.serial == 0) return false;
    const source = c.wl_data_device_manager_create_data_source(cl.manager) orelse return false;
    const copy = win.gpa.dupe(u8, img.png) catch {
        c.wl_data_source_destroy(source);
        return false;
    };
    if (cl.source) |old| c.wl_data_source_destroy(old);
    win.gpa.free(cl.value);
    win.gpa.free(cl.image);
    cl.source = source;
    cl.value = &.{};
    cl.image = copy;
    _ = c.wl_data_source_add_listener(source, &source_listener, win);
    c.wl_data_source_offer(source, png_mime.ptr);
    c.wl_data_device_set_selection(device, source, win.serial);
    win.flush();
    return true;
}

pub fn readImage(win: *L.Window, arena: std.mem.Allocator) ?w.ClipboardImage {
    const cl = &win.clip;
    if (cl.source != null) {
        if (cl.image.len == 0) return null;
        const copy = arena.dupe(u8, cl.image) catch return null;
        return .{ .png = copy };
    }
    const offer = cl.selection orelse return null;
    if (!offer.image) return null;
    const fd = receive(win, offer, png_mime) orelse return null;
    defer _ = linux.close(fd);
    var out: std.ArrayList(u8) = .empty;
    var pfd = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    var chunk: [8192]u8 = undefined;
    while (true) {
        const prc = linux.poll(&pfd, 1, 250);
        switch (linux.errno(prc)) {
            .INTR => continue,
            .SUCCESS => if (prc == 0) break,
            else => break,
        }
        const rc = linux.read(fd, &chunk, chunk.len);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) break;
                if (out.items.len + rc > image_limit) return null;
                out.appendSlice(arena, chunk[0..rc]) catch return null;
            },
            .AGAIN, .INTR => continue,
            else => return null,
        }
    }
    if (out.items.len == 0) return null;
    return .{ .png = out.items };
}

fn destroyOffer(win: *L.Window, offer: *Offer) void {
    c.wl_data_offer_destroy(offer.proxy);
    win.gpa.destroy(offer);
}

fn onOffer(data: ?*anyopaque, _: ?*anyopaque, proxy: ?*c.struct_wl_data_offer) callconv(.c) void {
    const win = L.self(data);
    const offer = win.gpa.create(Offer) catch return c.wl_data_offer_destroy(proxy);
    offer.* = .{ .proxy = proxy };
    _ = c.wl_data_offer_add_listener(proxy, &offer_listener, offer);
}

fn offerOf(proxy: ?*c.struct_wl_data_offer) ?*Offer {
    const p = proxy orelse return null;
    return @ptrCast(@alignCast(c.wl_data_offer_get_user_data(p)));
}

fn onMime(data: ?*anyopaque, _: ?*anyopaque, mime: [*c]const u8) callconv(.c) void {
    const offer: *Offer = @ptrCast(@alignCast(data.?));
    const name = std.mem.span(mime);
    if (std.mem.eql(u8, name, "text/uri-list")) offer.files = true;
    if (std.mem.eql(u8, name, png_mime)) offer.image = true;
    for (mimes, 0..) |item, i| {
        if (std.mem.eql(u8, item, name) and i < offer.rank) offer.rank = i;
    }
}

fn onSelection(
    data: ?*anyopaque,
    _: ?*anyopaque,
    proxy: ?*c.struct_wl_data_offer,
) callconv(.c) void {
    const win = L.self(data);
    const next = offerOf(proxy);
    if (win.clip.selection) |old| if (old != next) destroyOffer(win, old);
    win.clip.selection = next;
}

fn onEnter(
    data: ?*anyopaque,
    _: ?*anyopaque,
    serial: u32,
    surface: ?*anyopaque,
    _: i32,
    _: i32,
    proxy: ?*c.struct_wl_data_offer,
) callconv(.c) void {
    const win = L.self(data);
    const offer = offerOf(proxy) orelse return;
    if (surface != @as(?*anyopaque, win.focusSurface())) return destroyOffer(win, offer);
    win.clip.drag = offer;
    c.wl_data_offer_accept(proxy, serial, if (offer.files) "text/uri-list" else null);
}

fn onLeave(data: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
    const win = L.self(data);
    if (win.clip.drag) |offer| destroyOffer(win, offer);
    win.clip.drag = null;
}

fn onDrop(data: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
    const win = L.self(data);
    const offer = win.clip.drag orelse return;
    win.clip.drag = null;
    if (offer.files) {
        if (receive(win, offer, "text/uri-list")) |fd| start(win, .drop, fd, "");
    }
    destroyOffer(win, offer);
}

fn onSend(
    data: ?*anyopaque,
    source: ?*c.struct_wl_data_source,
    mime: [*c]const u8,
    fd: i32,
) callconv(.c) void {
    const win = L.self(data);
    const name = std.mem.span(mime);
    if (source != win.clip.source) {
        _ = linux.close(fd);
        return;
    }
    if (std.mem.eql(u8, name, png_mime) and win.clip.image.len > 0) {
        nonblock(fd);
        start(win, .send, fd, win.clip.image);
        return;
    }
    var known = false;
    for (mimes) |item| known = known or std.mem.eql(u8, item, name);
    if (!known or win.clip.image.len > 0) {
        _ = linux.close(fd);
        return;
    }
    nonblock(fd);
    start(win, .send, fd, win.clip.value);
}

fn onCancelled(data: ?*anyopaque, source: ?*c.struct_wl_data_source) callconv(.c) void {
    const win = L.self(data);
    if (win.clip.source != source) return;
    c.wl_data_source_destroy(source);
    win.clip.source = null;
    win.gpa.free(win.clip.value);
    win.clip.value = &.{};
    win.gpa.free(win.clip.image);
    win.clip.image = &.{};
}

pub fn deinit(win: *L.Window) void {
    const cl = &win.clip;
    while (cl.jobs.items.len > 0) finish(cl.jobs.items[cl.jobs.items.len - 1]);
    cl.jobs.deinit(win.gpa);
    if (cl.selection) |offer| destroyOffer(win, offer);
    if (cl.drag) |offer| destroyOffer(win, offer);
    if (cl.source) |s| c.wl_data_source_destroy(s);
    if (cl.device) |d| c.wl_data_device_destroy(d);
    if (cl.manager) |m| c.wl_data_device_manager_destroy(m);
    win.gpa.free(cl.value);
    win.gpa.free(cl.image);
    cl.* = .{};
}
