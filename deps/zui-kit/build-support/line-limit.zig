// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const zero_copy = @import("zero-copy-core.zig");

const limit = 100;
const file_limit = 2000;
const code = [_][]const u8{
    ".zig", ".zon", ".c", ".h", ".cpp", ".cc", ".hpp", ".glsl", ".vert", ".frag", ".comp",
    ".sh", ".nix",
};
const first_party = [_][]const u8{
    ".zig", ".c", ".h", ".cpp", ".hpp", ".glsl", ".vert", ".frag", ".comp",
};
const third_party = [_][]const u8{"third_party/"};
const exempt = third_party ++ [_][]const u8{
    "build-support/", "build.zig", "build.zig.zon", "Benchmark/",
};
const kept_comments = [_][]const u8{
    "// Copyright ",
    "// SPDX-License-Identifier: ",
    "// line-limit: ",
};
const author_mark = [_]u8{ 'B', 'i', 'n', 't', 'i', 's', '@', 'X', 'i', 'r', 'y', 'n' };
const banned_tag = [_]u8{ 'r', 'y', 'n' };

const Total = struct { lines: usize = 0, tests: usize = 0, fns: usize = 0 };
const Found = struct {
    files: usize = 0,
    lines: usize = 0,
    comments: usize = 0,
    copies: usize = 0,
    branded: usize = 0,
    size: Total = .{},
};
const Spans = []const [2]usize;
const Changes = std.StringHashMapUnmanaged(Spans);

fn listed(name: []const u8, skip: []const []const u8, extensions: []const []const u8) bool {
    for (skip) |prefix| {
        if (std.mem.startsWith(u8, name, prefix)) return false;
        if (std.mem.eql(u8, std.fs.path.basename(name), prefix)) return false;
    }
    for (extensions) |extension| {
        if (std.mem.endsWith(u8, name, extension)) return true;
    }
    return false;
}

fn inside(spans: []const [2]usize, offset: usize) bool {
    for (spans) |span| if (offset >= span[0] and offset <= span[1]) return true;
    return false;
}

fn within(spans: Spans, line: usize) bool {
    for (spans) |span| if (line >= span[0] and line < span[1]) return true;
    return false;
}

fn comment(line: []const u8) bool {
    const text = std.mem.trimStart(u8, line, " \t");
    if (!std.mem.startsWith(u8, text, "//")) return false;
    for (kept_comments) |prefix| if (std.mem.startsWith(u8, text, prefix)) return false;
    return true;
}

fn hasBrand(line: []const u8) bool {
    var i: usize = 0;
    while (i + banned_tag.len <= line.len) : (i += 1) {
        if (i + author_mark.len <= line.len and
            std.mem.eql(u8, line[i .. i + author_mark.len], &author_mark))
        {
            i += author_mark.len - 1;
            continue;
        }
        if (std.ascii.eqlIgnoreCase(line[i .. i + banned_tag.len], &banned_tag)) return true;
    }
    return false;
}

fn lineAt(text: []const u8, offset: usize) usize {
    return std.mem.count(u8, text[0..@min(offset, text.len)], "\n") + 1;
}

fn measureAndCopy(
    gpa: Allocator,
    name: []const u8,
    text: [:0]const u8,
    spans: ?Spans,
    all_copies: bool,
    out: *Io.Writer,
    found: *Found,
) !Total {
    const open = text.len != 0 and text[text.len - 1] != '\n';
    var size: Total = .{ .lines = std.mem.count(u8, text, "\n") + @intFromBool(open) };
    if (!std.mem.endsWith(u8, name, ".zig")) return size;
    var parts = std.mem.splitBackwardsScalar(u8, std.fs.path.stem(name), '_');
    if (std.mem.eql(u8, std.mem.trimEnd(u8, parts.first(), "s"), "test")) {
        return .{ .lines = size.lines, .tests = size.lines };
    }
    var tree = try Ast.parse(gpa, text, .{});
    defer tree.deinit(gpa);
    var tests: std.ArrayList([2]usize) = .empty;
    defer tests.deinit(gpa);
    const tags = tree.nodes.items(.tag);
    for (tags, 0..) |tag, index| {
        if (tag != .test_decl) continue;
        const node: Ast.Node.Index = @enumFromInt(@as(u32, @intCast(index)));
        const head = text[0..tree.tokenStart(tree.firstToken(node))];
        const first = std.mem.trimEnd(u8, head, " \t\r\n").len;
        const span: [2]usize = .{ first, tree.tokenStart(tree.lastToken(node)) };
        size.tests += std.mem.count(u8, text[span[0]..span[1]], "\n") + @intFromBool(first == 0);
        try tests.append(gpa, span);
    }
    for (tags, 0..) |tag, index| {
        if (tag != .fn_decl) continue;
        const node: Ast.Node.Index = @enumFromInt(@as(u32, @intCast(index)));
        size.fns += @intFromBool(!inside(tests.items, tree.tokenStart(tree.firstToken(node))));
    }
    if (!listed(name, &exempt, &first_party)) return size;
    const check_copies = all_copies or spans != null;
    if (!check_copies) return size;
    for (0..tree.nodes.len) |index| {
        const node: Ast.Node.Index = @enumFromInt(@as(u32, @intCast(index)));
        const bad = zero_copy.banned(tree, node) orelse continue;
        const start = tree.tokenStart(tree.firstToken(node));
        if (inside(tests.items, start)) continue;
        const line = lineAt(text, start);
        if (!all_copies) if (spans) |changed| if (!within(changed, line)) continue;
        try out.print("{s}:{d}: zero_copy: {s} copies data; borrow it instead\n", .{
            name, line, bad,
        });
        found.copies += 1;
    }
    return size;
}

fn checkLines(
    text: []const u8,
    name: []const u8,
    is_zig: bool,
    out: *Io.Writer,
    found: *Found,
) !void {
    var number: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| : (number += 1) {
        if (raw.len == 0 and lines.index == null) break;
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (hasBrand(line)) {
            try out.print("{s}:{d}: forbidden app tag\n", .{ name, number + 1 });
            found.branded += 1;
        }
        if (!is_zig) continue;
        if (comment(line)) {
            try out.print("{s}:{d}: comment\n", .{ name, number + 1 });
            found.comments += 1;
        }
        const length = std.unicode.utf8CountCodepoints(line) catch line.len;
        if (length > limit) {
            const clip = line[0..@min(line.len, 60)];
            try out.print("{s}:{d}: {d}: {s}\n", .{ name, number + 1, length, clip });
            found.lines += 1;
        }
    }
}

fn scan(
    io: Io,
    dir: Io.Dir,
    gpa: Allocator,
    list: []const u8,
    changed: ?*const Changes,
    all_copies: bool,
    out: [2]*Io.Writer,
) !Found {
    const files, const long = out;
    var found: Found = .{};
    var names = std.mem.tokenizeScalar(u8, list, 0);
    while (names.next()) |name| {
        const is_code = listed(name, &third_party, &code);
        const read = dir.readFileAllocOptions(io, name, gpa, .unlimited, .of(u8), 0);
        const text = read catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        defer gpa.free(text);
        const is_zig = std.mem.endsWith(u8, name, ".zig");
        try checkLines(text, name, is_zig, long, &found);
        if (!is_code) continue;
        const spans: ?Spans = if (changed) |c| c.get(name) orelse &.{} else null;
        const size = try measureAndCopy(gpa, name, text, spans, all_copies, long, &found);
        if (listed(name, &exempt, &first_party)) {
            found.size.lines += size.lines - size.tests;
            found.size.fns += size.fns;
        }
        if (size.lines > file_limit) {
            try files.print("{s}: {d} lines\n", .{ name, size.lines });
            found.files += 1;
        }
    }
    return found;
}

fn mergeBase(io: Io, arena: Allocator) !?[]const u8 {
    const probes = [_][]const []const u8{
        &.{ "git", "merge-base", "HEAD", "origin/main" },
        &.{ "git", "rev-parse", "--verify", "HEAD" },
    };
    for (probes) |argv| {
        const res = std.process.run(arena, io, .{ .argv = argv }) catch continue;
        if (res.term != .exited or res.term.exited != 0) continue;
        const commit = std.mem.trimEnd(u8, res.stdout, "\r\n");
        if (commit.len != 0) return commit;
    }
    return null;
}

fn changes(arena: Allocator, diff: []const u8) !Changes {
    var map: Changes = .empty;
    var spans: std.ArrayList([2]usize) = .empty;
    var file: ?[]const u8 = null;
    var rows = std.mem.splitScalar(u8, diff, '\n');
    while (rows.next()) |row| {
        if (std.mem.startsWith(u8, row, "+++ ")) {
            if (file) |name| try map.put(arena, name, try spans.toOwnedSlice(arena));
            const path = row[4..];
            file = if (std.mem.startsWith(u8, path, "b/")) path[2..] else null;
            continue;
        }
        if (file == null or !std.mem.startsWith(u8, row, "@@ ")) continue;
        const plus = std.mem.indexOfScalar(u8, row, '+') orelse return error.BadDiff;
        const end = std.mem.indexOfScalarPos(u8, row, plus, ' ') orelse return error.BadDiff;
        var range = std.mem.splitScalar(u8, row[plus + 1 .. end], ',');
        const start = try std.fmt.parseInt(usize, range.first(), 10);
        const count = if (range.next()) |n| try std.fmt.parseInt(usize, n, 10) else 1;
        if (count > 0) try spans.append(arena, .{ start, start + count });
    }
    if (file) |name| try map.put(arena, name, try spans.toOwnedSlice(arena));
    return map;
}

fn baseline(io: Io, gpa: Allocator, arena: Allocator, commit: []const u8) !Total {
    const format = "--format=%(objectname) %(path)";
    const tree = try std.process.run(arena, io, .{
        .argv = &.{ "git", "ls-tree", "-rz", format, commit },
    });
    const batch = [_][]const u8{ "git", "cat-file", "--batch=%(objectsize)" };
    var git = try std.process.spawn(io, .{ .argv = &batch, .stdin = .pipe, .stdout = .pipe });
    defer git.kill(io);
    var req_buf: [256]u8 = undefined;
    var rep_buf: [64 * 1024]u8 = undefined;
    var request = git.stdin.?.writerStreaming(io, &req_buf);
    var reply = git.stdout.?.readerStreaming(io, &rep_buf);
    var dummy: Io.Writer.Allocating = .init(arena);
    var found: Found = .{};
    var total: Total = .{};
    var entries = std.mem.tokenizeScalar(u8, tree.stdout, 0);
    while (entries.next()) |entry| {
        const space = std.mem.indexOfScalar(u8, entry, ' ') orelse return error.BadTree;
        const path = entry[space + 1 ..];
        if (!listed(path, &exempt, &first_party)) continue;
        try request.interface.print("{s}\n", .{entry[0..space]});
        try request.interface.flush();
        const header = try reply.interface.takeDelimiterInclusive('\n');
        const length = try std.fmt.parseInt(usize, header[0 .. header.len - 1], 10);
        const body = try reply.interface.readAllocAll(gpa, length + 1);
        defer gpa.free(body);
        body[length] = 0;
        const size = try measureAndCopy(
            gpa, path, body[0..length :0], null, false, &dummy.writer, &found,
        );
        total.lines += size.lines - size.tests;
        total.fns += size.fns;
    }
    return total;
}

pub fn addCheck(b: *std.Build) *std.Build.Step {
    const limits = b.createModule(.{
        .root_source_file = b.path("build-support/line-limit.zig"),
        .target = b.graph.host,
    });
    const limit_tests = b.addRunArtifact(b.addTest(.{ .root_module = limits }));
    const listing = b.addSystemCommand(&.{ "git", "ls-files", "-z" });
    listing.setCwd(b.path("."));
    listing.has_side_effects = true;
    const scan_run = b.addRunArtifact(b.addExecutable(.{ .name = "lines", .root_module = limits }));
    scan_run.addFileArg(listing.captureStdOut(.{}));
    scan_run.setCwd(b.path("."));
    scan_run.has_side_effects = true;
    scan_run.step.dependOn(&limit_tests.step);
    const diff_check = b.addSystemCommand(&.{ "git", "diff", "--check" });
    diff_check.setCwd(b.path("."));
    diff_check.step.dependOn(&scan_run.step);
    const check = b.step("check", "Run tests, cross-checks, line-limit and zero-copy lint");
    check.dependOn(&diff_check.step);
    return check;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var all_copies = false;
    for (args[1..]) |arg| if (std.mem.eql(u8, arg, "--all-zero-copy")) {
        all_copies = true;
    };
    var buffer: [4096]u8 = undefined;
    var stderr = Io.File.stderr().writerStreaming(io, &buffer);
    const out = &stderr.interface;
    const list = try Io.Dir.cwd().readFileAlloc(io, args[1], arena, .unlimited);
    var files: Io.Writer.Allocating = .init(arena);
    var long: Io.Writer.Allocating = .init(arena);
    const commit = try mergeBase(io, arena);
    var changed_map: Changes = .empty;
    var changed_ptr: ?*const Changes = null;
    if (commit) |base_ref| {
        const diff = try std.process.run(arena, io, .{
            .argv = &.{ "git", "diff", "-U0", "--no-color", "--no-ext-diff", base_ref },
        });
        changed_map = try changes(arena, diff.stdout);
        changed_ptr = &changed_map;
    }
    const found = try scan(
        io, .cwd(), init.gpa, list, changed_ptr, all_copies, .{ &files.writer, &long.writer },
    );
    const base = if (commit) |c| try baseline(io, init.gpa, arena, c) else found.size;
    const now = found.size;
    const lines = @as(i64, @intCast(now.lines)) - @as(i64, @intCast(base.lines));
    const fns = @as(i64, @intCast(now.fns)) - @as(i64, @intCast(base.fns));
    const total = "{d} code files over {d} lines\n{d} Zig lines over {d} code points\n" ++
        "{d} zero-copy problems\n{d} comment lines\n{d} forbidden app tags\n" ++
        "first-party lines {d} -> {d} ({d})\nfirst-party functions {d} -> {d} ({d})\n";
    const counts = .{
        found.files, file_limit, found.lines, limit, found.copies, found.comments, found.branded,
        base.lines, now.lines, lines, base.fns, now.fns, fns,
    };
    try out.print("{s}{s}" ++ total, .{ files.written(), long.written() } ++ counts);
    try out.flush();
    const growth = init.environ_map.get("ZUI_ALLOW_NEW_FEATURE_GROWTH");
    const allow = if (growth) |v| std.mem.eql(u8, v, "1") else false;
    const net_bad = !allow and (lines > 0 or fns > 0);
    const bad = found.files + found.lines + found.copies + found.comments + found.branded;
    if (bad != 0 or net_bad) std.process.exit(1);
}

test "line width, comments, zero-copy, and app tag checks catch violations" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var files: Io.Writer.Allocating = .init(std.testing.allocator);
    defer files.deinit();
    var long: Io.Writer.Allocating = .init(std.testing.allocator);
    defer long.deinit();
    const head = "// Copyright (c) 2026 Bintis@Xiryn\n// SPDX-License-Identifier: MIT\n";
    const wide: [limit + 1]u8 = @splat('a');
    const zig = head ++
        "// note\nfn f(p: *const u8) u8 {\n    const x = p.*;\n    return x;\n}\n" ++
        "const s = \"" ++ &wide ++ "\";\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "a.zig", .data = zig });
    const found = try scan(
        io,
        tmp.dir,
        std.testing.allocator,
        "a.zig\x00",
        null,
        true,
        .{ &files.writer, &long.writer },
    );
    try std.testing.expectEqual(@as(usize, 0), found.files);
    try std.testing.expectEqual(@as(usize, 1), found.lines);
    try std.testing.expectEqual(@as(usize, 1), found.comments);
    try std.testing.expectEqual(@as(usize, 1), found.copies);
    try std.testing.expectEqual(@as(usize, 0), found.branded);
}
