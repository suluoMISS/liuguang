// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const loop = @import("loop");
const types = @import("../types.zig");
const window = @import("window.zig");

const Allocator = std.mem.Allocator;

pub const Request = struct {
    mode: types.FilePickerMode,
    save: ?types.FilePickerSave = null,
    title: []const u8 = "",
};

pub const Callback = struct {
    context: *anyopaque,
    done: *const fn (*anyopaque, []const []const u8) void,
};

fn pushBytes(gpa: Allocator, list: *std.ArrayList(u8), bytes: []const u8) Allocator.Error!void {
    try list.appendSlice(gpa, bytes);
}

fn parseLines(
    gpa: Allocator,
    text: []const u8,
    out: *std.ArrayList([]const u8),
) Allocator.Error!void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len > 0) try out.append(gpa, line);
    }
}

const linux_impl = if (builtin.os.tag != .windows and builtin.os.tag != .macos) struct {
    const linux = std.os.linux;

    pub const Impl = struct {
        gpa: Allocator,
        events: loop.EventLoop,
        watcher: loop.Watcher = .{},
        fd: linux.fd_t = -1,
        pid: linux.pid_t = 0,
        buf: std.ArrayList(u8) = .empty,
        cb: ?Callback = null,

        pub fn init(gpa: Allocator, events: loop.EventLoop) Impl {
            return .{ .gpa = gpa, .events = events };
        }

        pub fn deinit(d: *Impl) void {
            d.closeActive();
            d.buf.deinit(d.gpa);
        }

        pub fn open(d: *Impl, owner: ?*window.Window, req: Request, cb: Callback) void {
            _ = owner;
            d.closeActive();
            var arena_state: std.heap.ArenaAllocator = .init(d.gpa);
            defer arena_state.deinit();
            const arena = arena_state.allocator();
            const path_env = if (std.c.getenv("PATH")) |p|
                std.mem.span(p)
            else
                "/usr/local/bin:/usr/bin:/bin";
            const plan = resolvePlan(arena, path_env, req) catch {
                cb.done(cb.context, &.{});
                return;
            };
            const chosen = plan orelse {
                cb.done(cb.context, &.{});
                return;
            };
            if (!d.spawnChild(chosen.exe, chosen.argv, cb)) {
                cb.done(cb.context, &.{});
            }
        }

        fn closeActive(d: *Impl) void {
            if (d.fd >= 0) {
                d.events.unwatch(&d.watcher);
                _ = linux.close(d.fd);
                d.fd = -1;
            }
            if (d.pid > 0) {
                _ = linux.kill(d.pid, .TERM);
                _ = reap(d.pid);
                d.pid = 0;
            }
            d.buf.clearRetainingCapacity();
            d.cb = null;
        }

        fn spawnChild(
            d: *Impl,
            exe: [*:0]const u8,
            argv: [:null]const ?[*:0]const u8,
            cb: Callback,
        ) bool {
            var fds: [2]linux.fd_t = undefined;
            if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true })) != .SUCCESS) return false;
            const envp: [*:null]const ?[*:0]const u8 = @ptrCast(std.c.environ);
            const rc = linux.fork();
            if (linux.errno(rc) != .SUCCESS) {
                _ = linux.close(fds[0]);
                _ = linux.close(fds[1]);
                return false;
            }
            const pid: linux.pid_t = @intCast(rc);
            if (pid == 0) {
                dup2Retry(fds[1], 1);
                const dev_in = linux.openat(
                    linux.AT.FDCWD,
                    "/dev/null",
                    .{ .ACCMODE = .RDONLY },
                    0,
                );
                if (linux.errno(dev_in) == .SUCCESS) {
                    const fd_in: linux.fd_t = @intCast(dev_in);
                    dup2Retry(fd_in, 0);
                    if (fd_in > 2) _ = linux.close(fd_in);
                }
                const dev_err = linux.openat(
                    linux.AT.FDCWD,
                    "/dev/null",
                    .{ .ACCMODE = .WRONLY },
                    0,
                );
                if (linux.errno(dev_err) == .SUCCESS) {
                    const fd_err: linux.fd_t = @intCast(dev_err);
                    dup2Retry(fd_err, 2);
                    if (fd_err > 2) _ = linux.close(fd_err);
                }
                _ = linux.execve(exe, argv.ptr, envp);
                linux.exit_group(127);
            }
            _ = linux.close(fds[1]);
            return d.attachPipe(fds[0], pid, cb);
        }

        fn attachPipe(d: *Impl, fd: linux.fd_t, pid: linux.pid_t, cb: Callback) bool {
            const flags = linux.fcntl(fd, linux.F.GETFL, @as(usize, 0));
            if (linux.errno(flags) == .SUCCESS) {
                const nonblock: usize = @as(u32, @bitCast(linux.O{ .NONBLOCK = true }));
                _ = linux.fcntl(fd, linux.F.SETFL, flags | nonblock);
            }
            d.fd = fd;
            d.pid = pid;
            d.cb = cb;
            d.buf.clearRetainingCapacity();
            d.events.watch(&d.watcher, fd, .read, .init(d, onRead)) catch {
                d.closeActive();
                return false;
            };
            return true;
        }

        fn onRead(d: *Impl, readiness: loop.Readiness) void {
            var chunk: [4096]u8 = undefined;
            var done = false;
            while (true) {
                const rc = linux.read(d.fd, &chunk, chunk.len);
                switch (linux.errno(rc)) {
                    .SUCCESS => {
                        if (rc == 0) {
                            done = true;
                            break;
                        }
                        pushBytes(d.gpa, &d.buf, chunk[0..rc]) catch {
                            done = true;
                            break;
                        };
                    },
                    .INTR => continue,
                    .AGAIN => {
                        if (readiness.hangup or readiness.failure) done = true;
                        break;
                    },
                    else => {
                        done = true;
                        break;
                    },
                }
            }
            if (!done) return;
            d.events.unwatch(&d.watcher);
            _ = linux.close(d.fd);
            d.fd = -1;
            const pid = d.pid;
            d.pid = 0;
            const cb = d.cb orelse {
                d.buf.clearRetainingCapacity();
                if (pid > 0) _ = reap(pid);
                return;
            };
            d.cb = null;
            var owned = d.buf;
            d.buf = .empty;
            defer owned.deinit(d.gpa);
            const ok = if (pid > 0) reap(pid) else true;
            if (!ok) {
                cb.done(cb.context, &.{});
                return;
            }
            var paths: std.ArrayList([]const u8) = .empty;
            defer paths.deinit(d.gpa);
            parseLines(d.gpa, owned.items, &paths) catch {
                cb.done(cb.context, &.{});
                return;
            };
            cb.done(cb.context, paths.items);
        }
    };

    const Plan = struct {
        exe: [*:0]const u8,
        argv: [:null]const ?[*:0]const u8,
    };

    fn copyZ(arena: Allocator, parts: []const []const u8) Allocator.Error![:0]u8 {
        return std.mem.concatWithSentinel(arena, u8, parts, 0);
    }

    fn findInPath(
        arena: Allocator,
        path_env: []const u8,
        name: []const u8,
    ) Allocator.Error!?[:0]const u8 {
        var dirs = std.mem.splitScalar(u8, path_env, ':');
        while (dirs.next()) |dir| {
            const base = if (dir.len == 0) "." else dir;
            const candidate = try copyZ(arena, &.{ base, "/", name });
            if (linux.errno(linux.access(candidate.ptr, 1)) == .SUCCESS) return candidate;
        }
        return null;
    }

    fn resolvePlan(arena: Allocator, path_env: []const u8, req: Request) Allocator.Error!?Plan {
        if (try findInPath(arena, path_env, "zenity")) |exe| {
            return .{ .exe = exe.ptr, .argv = try buildZenityArgs(arena, req) };
        }
        if (try findInPath(arena, path_env, "kdialog")) |exe| {
            return .{ .exe = exe.ptr, .argv = try buildKdialogArgs(arena, req) };
        }
        return null;
    }

    fn buildZenityArgs(
        arena: Allocator,
        req: Request,
    ) Allocator.Error![:null]const ?[*:0]const u8 {
        var args: std.ArrayList(?[*:0]const u8) = .empty;
        try args.append(arena, "zenity");
        try args.append(arena, "--file-selection");
        if (req.title.len > 0) {
            try args.append(arena, (try copyZ(arena, &.{ "--title=", req.title })).ptr);
        }
        switch (req.mode) {
            .file => {},
            .files => {
                try args.append(arena, "--multiple");
                try args.append(arena, "--separator=\n");
            },
            .directory => try args.append(arena, "--directory"),
            .save => {
                try args.append(arena, "--save");
                try args.append(arena, "--confirm-overwrite");
            },
        }
        if (req.save) |save| {
            if (save.suggested_filename.len > 0) {
                const flag = try copyZ(arena, &.{ "--filename=", save.suggested_filename });
                try args.append(arena, flag.ptr);
            }
            for (save.filters) |filter| {
                if (filter.patterns.len == 0) continue;
                var line: std.ArrayList(u8) = .empty;
                try pushBytes(arena, &line, "--file-filter=");
                if (filter.label.len > 0) {
                    try pushBytes(arena, &line, filter.label);
                    try pushBytes(arena, &line, " | ");
                }
                for (filter.patterns, 0..) |pat, idx| {
                    if (idx > 0) try line.append(arena, ' ');
                    try pushBytes(arena, &line, pat);
                }
                const item = try line.toOwnedSliceSentinel(arena, 0);
                try args.append(arena, item.ptr);
            }
        }
        return args.toOwnedSliceSentinel(arena, null);
    }

    fn buildKdialogArgs(
        arena: Allocator,
        req: Request,
    ) Allocator.Error![:null]const ?[*:0]const u8 {
        var args: std.ArrayList(?[*:0]const u8) = .empty;
        try args.append(arena, "kdialog");
        if (req.title.len > 0) {
            try args.append(arena, "--title");
            try args.append(arena, (try copyZ(arena, &.{req.title})).ptr);
        }
        switch (req.mode) {
            .file => {
                try args.append(arena, "--getopenfilename");
                try args.append(arena, ".");
            },
            .files => {
                try args.append(arena, "--getopenfilename");
                try args.append(arena, "--multiple");
                try args.append(arena, "--separate-output");
                try args.append(arena, ".");
            },
            .directory => {
                try args.append(arena, "--getexistingdirectory");
                try args.append(arena, ".");
            },
            .save => {
                try args.append(arena, "--getsavefilename");
                const start = if (req.save) |s|
                    if (s.suggested_filename.len > 0) s.suggested_filename else "."
                else
                    ".";
                try args.append(arena, (try copyZ(arena, &.{start})).ptr);
            },
        }
        if (req.mode != .directory) if (req.save) |save| {
            if (save.filters.len > 0) {
                var line: std.ArrayList(u8) = .empty;
                var wrote: usize = 0;
                for (save.filters) |filter| {
                    if (filter.patterns.len == 0) continue;
                    if (wrote > 0) try line.append(arena, '\n');
                    wrote += 1;
                    if (filter.label.len > 0) {
                        try pushBytes(arena, &line, filter.label);
                        try pushBytes(arena, &line, " (");
                    }
                    for (filter.patterns, 0..) |pat, idx| {
                        if (idx > 0) try line.append(arena, ' ');
                        try pushBytes(arena, &line, pat);
                    }
                    if (filter.label.len > 0) try line.append(arena, ')');
                }
                if (wrote > 0) {
                    const item = try line.toOwnedSliceSentinel(arena, 0);
                    try args.append(arena, item.ptr);
                }
            }
        };
        return args.toOwnedSliceSentinel(arena, null);
    }

    fn dup2Retry(from: linux.fd_t, to: linux.fd_t) void {
        while (true) {
            switch (linux.errno(linux.dup2(from, to))) {
                .INTR, .BUSY => continue,
                else => return,
            }
        }
    }

    fn reap(pid: linux.pid_t) bool {
        var info: linux.siginfo_t = undefined;
        @memset(std.mem.asBytes(&info), 0);
        while (true) {
            switch (linux.errno(linux.waitid(.PID, pid, &info, linux.W.EXITED, null))) {
                .SUCCESS => {
                    const raw: u32 = @bitCast(info.fields.common.second.sigchld.status);
                    return info.code == @backingInt(linux.CLD.EXITED) and
                        @as(u8, @truncate(raw)) == 0;
                },
                .INTR => continue,
                else => return false,
            }
        }
    }
} else struct {
    pub const Impl = void;
};

const win_impl = if (builtin.os.tag == .windows) struct {
    const com = @import("com");
    const Guid = com.c.GUID;
    const Obj = *anyopaque;
    const Opt = ?*anyopaque;
    const Wide = [*:0]const u16;
    const Hr = i32;

    const clsid_file_open = com.guid("dc1c5a9c-e88a-4dde-a5a1-60f82a20aef7");
    const clsid_file_save = com.guid("c0b4e2f3-ba21-4773-8dba-335ec946eb8b");
    const iid_file_dialog = com.guid("42f85136-db7e-439c-85f1-e4075d135fc8");
    const iid_file_open = com.guid("d57c7288-d4ad-4768-be02-9d969532d960");

    const coinit_apartment: u32 = 0x2 | 0x4;
    const clsctx_inproc: u32 = 1;
    const fos_overwriteprompt: u32 = 0x00000002;
    const fos_pickfolders: u32 = 0x00000020;
    const fos_forcefilesystem: u32 = 0x00000040;
    const fos_allowmultiselect: u32 = 0x00000200;
    const sigdn_filesyspath: u32 = 0x80058000;

    const FilterSpec = extern struct {
        name: Wide,
        spec: Wide,
    };

    const IShellItem = extern struct { lpVtbl: *const IShellItemVtbl };
    const IShellItemVtbl = extern struct {
        QueryInterface: ?*const fn (Obj, *const Guid, *Opt) callconv(.winapi) Hr,
        AddRef: ?*const fn (Obj) callconv(.winapi) u32,
        Release: ?*const fn (Obj) callconv(.winapi) u32,
        BindToHandler: ?*const fn (Obj, Opt, *const Guid, *const Guid, *Opt) callconv(.winapi) Hr,
        GetParent: ?*const fn (Obj, *?*IShellItem) callconv(.winapi) Hr,
        GetDisplayName: ?*const fn (Obj, u32, *?[*:0]u16) callconv(.winapi) Hr,
        GetAttributes: ?*const fn (Obj, u32, *u32) callconv(.winapi) Hr,
        Compare: ?*const fn (Obj, *IShellItem, u32, *i32) callconv(.winapi) Hr,
    };

    const IShellItemArray = extern struct { lpVtbl: *const IShellItemArrayVtbl };
    const IShellItemArrayVtbl = extern struct {
        QueryInterface: ?*const fn (Obj, *const Guid, *Opt) callconv(.winapi) Hr,
        AddRef: ?*const fn (Obj) callconv(.winapi) u32,
        Release: ?*const fn (Obj) callconv(.winapi) u32,
        BindToHandler: ?*const fn (Obj, Opt, *const Guid, *const Guid, *Opt) callconv(.winapi) Hr,
        GetPropertyStore: ?*const fn (Obj, u32, *const Guid, *Opt) callconv(.winapi) Hr,
        GetPropertyDescriptionList: ?*const fn (
            Obj,
            ?*const anyopaque,
            *const Guid,
            *Opt,
        ) callconv(.winapi) Hr,
        GetAttributes: ?*const fn (Obj, u32, u32, *u32) callconv(.winapi) Hr,
        GetCount: ?*const fn (Obj, *u32) callconv(.winapi) Hr,
        GetItemAt: ?*const fn (Obj, u32, *?*IShellItem) callconv(.winapi) Hr,
        EnumItems: ?*const fn (Obj, *Opt) callconv(.winapi) Hr,
    };

    const IFileDialog = extern struct { lpVtbl: *const IFileDialogVtbl };
    const IFileDialogVtbl = extern struct {
        QueryInterface: ?*const fn (Obj, *const Guid, *Opt) callconv(.winapi) Hr,
        AddRef: ?*const fn (Obj) callconv(.winapi) u32,
        Release: ?*const fn (Obj) callconv(.winapi) u32,
        Show: ?*const fn (Obj, Opt) callconv(.winapi) Hr,
        SetFileTypes: ?*const fn (Obj, u32, [*]const FilterSpec) callconv(.winapi) Hr,
        SetFileTypeIndex: ?*const fn (Obj, u32) callconv(.winapi) Hr,
        GetFileTypeIndex: ?*const fn (Obj, *u32) callconv(.winapi) Hr,
        Advise: ?*const fn (Obj, Opt, *u32) callconv(.winapi) Hr,
        Unadvise: ?*const fn (Obj, u32) callconv(.winapi) Hr,
        SetOptions: ?*const fn (Obj, u32) callconv(.winapi) Hr,
        GetOptions: ?*const fn (Obj, *u32) callconv(.winapi) Hr,
        SetDefaultFolder: ?*const fn (Obj, ?*IShellItem) callconv(.winapi) Hr,
        SetFolder: ?*const fn (Obj, ?*IShellItem) callconv(.winapi) Hr,
        GetFolder: ?*const fn (Obj, *?*IShellItem) callconv(.winapi) Hr,
        GetCurrentSelection: ?*const fn (Obj, *?*IShellItem) callconv(.winapi) Hr,
        SetFileName: ?*const fn (Obj, Wide) callconv(.winapi) Hr,
        GetFileName: ?*const fn (Obj, *?[*:0]u16) callconv(.winapi) Hr,
        SetTitle: ?*const fn (Obj, Wide) callconv(.winapi) Hr,
        SetOkButtonLabel: ?*const fn (Obj, Wide) callconv(.winapi) Hr,
        SetFileNameLabel: ?*const fn (Obj, Wide) callconv(.winapi) Hr,
        GetResult: ?*const fn (Obj, *?*IShellItem) callconv(.winapi) Hr,
        AddPlace: ?*const fn (Obj, ?*IShellItem, u32) callconv(.winapi) Hr,
        SetDefaultExtension: ?*const fn (Obj, Wide) callconv(.winapi) Hr,
        Close: ?*const fn (Obj, Hr) callconv(.winapi) Hr,
        SetClientGuid: ?*const fn (Obj, *const Guid) callconv(.winapi) Hr,
        ClearClientData: ?*const fn (Obj) callconv(.winapi) Hr,
        SetFilter: ?*const fn (Obj, Opt) callconv(.winapi) Hr,
    };

    const IFileOpenDialog = extern struct { lpVtbl: *const IFileOpenDialogVtbl };
    const IFileOpenDialogVtbl = extern struct {
        Base: IFileDialogVtbl,
        GetResults: ?*const fn (Obj, *?*IShellItemArray) callconv(.winapi) Hr,
        GetSelectedItems: ?*const fn (Obj, *?*IShellItemArray) callconv(.winapi) Hr,
    };

    extern "ole32" fn CoInitializeEx(Opt, u32) callconv(.winapi) Hr;
    extern "ole32" fn CoUninitialize() callconv(.winapi) void;
    extern "ole32" fn CoCreateInstance(
        *const Guid,
        Opt,
        u32,
        *const Guid,
        *Opt,
    ) callconv(.winapi) Hr;
    extern "ole32" fn CoTaskMemFree(Opt) callconv(.winapi) void;

    pub const Impl = struct {
        gpa: Allocator,
        events: loop.EventLoop,

        pub fn init(gpa: Allocator, events: loop.EventLoop) Impl {
            return .{ .gpa = gpa, .events = events };
        }

        pub fn deinit(_: *Impl) void {}

        pub fn open(d: *Impl, owner: ?*window.Window, req: Request, cb: Callback) void {
            var arena_state: std.heap.ArenaAllocator = .init(d.gpa);
            defer arena_state.deinit();
            const arena = arena_state.allocator();
            const init_hr = CoInitializeEx(null, coinit_apartment);
            const uninit = com.ok(init_hr);
            defer if (uninit) CoUninitialize();
            const hwnd: Opt = if (owner) |w| w.surface().window else null;
            var paths: std.ArrayList([]const u8) = .empty;
            if (req.mode == .save) {
                runSave(arena, hwnd, req, &paths);
            } else {
                runOpen(arena, hwnd, req, &paths);
            }
            cb.done(cb.context, paths.items);
        }
    };

    fn configure(arena: Allocator, dlg: anytype, req: Request) void {
        var opts: u32 = 0;
        _ = com.call(dlg, "GetOptions", .{&opts});
        opts |= fos_forcefilesystem;
        switch (req.mode) {
            .file => {},
            .files => opts |= fos_allowmultiselect,
            .directory => opts |= fos_pickfolders,
            .save => opts |= fos_overwriteprompt,
        }
        _ = com.call(dlg, "SetOptions", .{opts});
        if (req.title.len > 0) {
            if (std.unicode.utf8ToUtf16LeAllocZ(arena, req.title)) |wide| {
                _ = com.call(dlg, "SetTitle", .{wide.ptr});
            } else |_| {}
        }
        if (req.save) |save| {
            if (save.suggested_filename.len > 0) {
                if (std.unicode.utf8ToUtf16LeAllocZ(arena, save.suggested_filename)) |wide| {
                    _ = com.call(dlg, "SetFileName", .{wide.ptr});
                } else |_| {}
            }
            if (req.mode != .directory and save.filters.len > 0) {
                setFilters(arena, dlg, save.filters);
            }
        }
    }

    fn setFilters(arena: Allocator, dlg: anytype, filters: []const types.FilePickerFilter) void {
        var specs: std.ArrayList(FilterSpec) = .empty;
        for (filters) |filter| {
            if (filter.patterns.len == 0) continue;
            var joined: std.ArrayList(u8) = .empty;
            for (filter.patterns, 0..) |pat, idx| {
                if (idx > 0) joined.append(arena, ';') catch continue;
                pushBytes(arena, &joined, pat) catch continue;
            }
            const label_src = if (filter.label.len > 0) filter.label else "Files";
            const wname = std.unicode.utf8ToUtf16LeAllocZ(arena, label_src) catch continue;
            const wspec = std.unicode.utf8ToUtf16LeAllocZ(arena, joined.items) catch continue;
            specs.append(arena, .{ .name = wname.ptr, .spec = wspec.ptr }) catch continue;
        }
        if (specs.items.len > 0) {
            const count: u32 = @intCast(specs.items.len);
            _ = com.call(dlg, "SetFileTypes", .{ count, specs.items.ptr });
        }
    }

    fn runSave(
        arena: Allocator,
        hwnd: Opt,
        req: Request,
        out: *std.ArrayList([]const u8),
    ) void {
        var raw: Opt = null;
        const hr = CoCreateInstance(&clsid_file_save, null, clsctx_inproc, &iid_file_dialog, &raw);
        if (!com.ok(hr)) return;
        const dlg: *IFileDialog = @ptrCast(@alignCast(raw orelse return));
        defer com.release(dlg);
        configure(arena, dlg, req);
        if (!com.ok(com.call(dlg, "Show", .{hwnd}))) return;
        var item: ?*IShellItem = null;
        if (!com.ok(com.call(dlg, "GetResult", .{&item}))) return;
        const one = item orelse return;
        defer com.release(one);
        if (shellItemPath(arena, one)) |path| out.append(arena, path) catch {};
    }

    fn runOpen(
        arena: Allocator,
        hwnd: Opt,
        req: Request,
        out: *std.ArrayList([]const u8),
    ) void {
        var raw: Opt = null;
        const hr = CoCreateInstance(&clsid_file_open, null, clsctx_inproc, &iid_file_open, &raw);
        if (!com.ok(hr)) return;
        const dlg: *IFileOpenDialog = @ptrCast(@alignCast(raw orelse return));
        defer com.release(dlg);
        configure(arena, dlg, req);
        if (!com.ok(com.call(dlg, "Show", .{hwnd}))) return;
        if (req.mode == .files) {
            var list: ?*IShellItemArray = null;
            if (!com.ok(com.call(dlg, "GetResults", .{&list}))) return;
            const array = list orelse return;
            defer com.release(array);
            var count: u32 = 0;
            if (!com.ok(com.call(array, "GetCount", .{&count}))) return;
            for (0..count) |i| {
                var item: ?*IShellItem = null;
                if (!com.ok(com.call(array, "GetItemAt", .{ @as(u32, @intCast(i)), &item }))) {
                    continue;
                }
                const one = item orelse continue;
                defer com.release(one);
                if (shellItemPath(arena, one)) |path| out.append(arena, path) catch {};
            }
            return;
        }
        var item: ?*IShellItem = null;
        if (!com.ok(com.call(dlg, "GetResult", .{&item}))) return;
        const one = item orelse return;
        defer com.release(one);
        if (shellItemPath(arena, one)) |path| out.append(arena, path) catch {};
    }

    fn shellItemPath(arena: Allocator, item: *IShellItem) ?[]const u8 {
        var wide: ?[*:0]u16 = null;
        if (!com.ok(com.call(item, "GetDisplayName", .{ sigdn_filesyspath, &wide }))) return null;
        const ptr = wide orelse return null;
        defer CoTaskMemFree(ptr);
        return std.unicode.utf16LeToUtf8Alloc(arena, std.mem.span(ptr)) catch null;
    }
} else struct {
    pub const Impl = void;
};

const mac_impl = if (builtin.os.tag == .macos) struct {
    const objc = @import("objc");
    const Id = objc.Id;
    const send = objc.send;
    const classOf = objc.classOf;

    pub const Impl = struct {
        gpa: Allocator,
        events: loop.EventLoop,

        pub fn init(gpa: Allocator, events: loop.EventLoop) Impl {
            return .{ .gpa = gpa, .events = events };
        }

        pub fn deinit(_: *Impl) void {}

        pub fn open(d: *Impl, owner: ?*window.Window, req: Request, cb: Callback) void {
            _ = owner;
            const rt = objc.load() catch {
                cb.done(cb.context, &.{});
                return;
            };
            const pool = rt.objc_autoreleasePoolPush();
            defer rt.objc_autoreleasePoolPop(pool);
            const panel = if (req.mode == .save)
                send(Id, classOf("NSSavePanel"), "savePanel", .{})
            else
                send(Id, classOf("NSOpenPanel"), "openPanel", .{});
            if (panel == null) {
                cb.done(cb.context, &.{});
                return;
            }
            if (req.mode != .save) {
                const dirs: u8 = @intFromBool(req.mode == .directory);
                const files: u8 = @intFromBool(req.mode != .directory);
                const multi: u8 = @intFromBool(req.mode == .files);
                send(void, panel, "setCanChooseDirectories:", .{dirs});
                send(void, panel, "setCanChooseFiles:", .{files});
                send(void, panel, "setAllowsMultipleSelection:", .{multi});
            }
            if (req.title.len > 0) {
                const title = objc.string(req.title);
                defer send(void, title, "release", .{});
                send(void, panel, "setTitle:", .{title});
            }
            if (req.save) |save| {
                if (save.suggested_filename.len > 0) {
                    const name = objc.string(save.suggested_filename);
                    defer send(void, name, "release", .{});
                    send(void, panel, "setNameFieldStringValue:", .{name});
                }
                if (req.mode != .directory and save.filters.len > 0) {
                    applyFilters(panel, save.filters);
                }
            }
            if (send(isize, panel, "runModal", .{}) != 1) {
                cb.done(cb.context, &.{});
                return;
            }
            var arena_state: std.heap.ArenaAllocator = .init(d.gpa);
            defer arena_state.deinit();
            const arena = arena_state.allocator();
            var paths: std.ArrayList([]const u8) = .empty;
            if (req.mode == .save) {
                const url = send(Id, panel, "URL", .{});
                if (url != null) {
                    const text = objc.utf8(send(Id, url, "path", .{}));
                    if (text.len > 0) paths.append(arena, text) catch {};
                }
            } else {
                const urls = send(Id, panel, "URLs", .{});
                const count = send(usize, urls, "count", .{});
                for (0..count) |i| {
                    const url = send(Id, urls, "objectAtIndex:", .{i});
                    const text = objc.utf8(send(Id, url, "path", .{}));
                    if (text.len > 0) paths.append(arena, text) catch {};
                }
            }
            cb.done(cb.context, paths.items);
        }
    };

    fn applyFilters(panel: Id, filters: []const types.FilePickerFilter) void {
        const array = send(Id, classOf("NSMutableArray"), "array", .{});
        if (array == null) return;
        for (filters) |filter| {
            for (filter.patterns) |pat| {
                if (std.mem.eql(u8, pat, "*") or std.mem.eql(u8, pat, "*.*")) return;
                if (!std.mem.startsWith(u8, pat, "*.")) continue;
                const ext = pat[2..];
                if (ext.len == 0 or std.mem.indexOfAny(u8, ext, "*?") != null) continue;
                const ns = objc.string(ext);
                defer send(void, ns, "release", .{});
                send(void, array, "addObject:", .{ns});
            }
        }
        if (send(usize, array, "count", .{}) > 0) {
            send(void, panel, "setAllowedFileTypes:", .{array});
        }
    }
} else struct {
    pub const Impl = void;
};

pub const Dialog = switch (builtin.os.tag) {
    .windows => win_impl.Impl,
    .macos => mac_impl.Impl,
    else => linux_impl.Impl,
};

test "parseLines extracts non-empty newline separated paths" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList([]const u8) = .empty;
    defer out.deinit(gpa);
    try parseLines(gpa, "/tmp/one\n\n/tmp/two\r\n/tmp/three\n", &out);
    try std.testing.expectEqual(@as(usize, 3), out.items.len);
    try std.testing.expectEqualStrings("/tmp/one", out.items[0]);
    try std.testing.expectEqualStrings("/tmp/two", out.items[1]);
    try std.testing.expectEqualStrings("/tmp/three", out.items[2]);
}

test "linux dialog reads pipe paths on the event loop without threads" {
    if (builtin.os.tag != .linux) return;
    const gpa = std.testing.allocator;
    const linux = std.os.linux;
    var raw: loop.Loop = try .init(gpa, .{});
    defer raw.deinit();
    var dlg = Dialog.init(gpa, loop.EventLoop.from(&raw));
    defer dlg.deinit();

    const Sink = struct {
        events: *loop.Loop,
        count: usize = 0,
        first: [32]u8 = @splat(0),
        first_len: usize = 0,
        second: [32]u8 = @splat(0),
        second_len: usize = 0,

        fn done(ctx: *anyopaque, paths: []const []const u8) void {
            const s: *@This() = @ptrCast(@alignCast(ctx));
            s.count = paths.len;
            if (paths.len > 0) {
                @memcpy(s.first[0..paths[0].len], paths[0]);
                s.first_len = paths[0].len;
            }
            if (paths.len > 1) {
                @memcpy(s.second[0..paths[1].len], paths[1]);
                s.second_len = paths[1].len;
            }
            s.events.stop();
        }
    };

    var fds: [2]linux.fd_t = undefined;
    const pipe_rc = linux.pipe2(&fds, .{ .CLOEXEC = true });
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(pipe_rc));
    const payload = "/a/first.flac\n/b/second.wav\n";
    _ = linux.write(fds[1], payload.ptr, payload.len);
    _ = linux.close(fds[1]);
    var sink: Sink = .{ .events = &raw };
    try std.testing.expect(dlg.attachPipe(fds[0], 0, .{ .context = &sink, .done = Sink.done }));
    try raw.run();
    try std.testing.expectEqual(@as(usize, 2), sink.count);
    try std.testing.expectEqualStrings("/a/first.flac", sink.first[0..sink.first_len]);
    try std.testing.expectEqualStrings("/b/second.wav", sink.second[0..sink.second_len]);
}
