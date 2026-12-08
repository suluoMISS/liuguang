// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Io = std.Io;

const limit = 100;
const file_limit = 2000;
const code = [_][]const u8{ ".zig", ".c", ".h", ".glsl", ".vert", ".frag", ".comp" };
const third_party = [_][]const u8{};
const exempt = third_party ++ [_][]const u8{ "build.zig", "build-support/", "Benchmark/" };
const merge_base =
    \\base=$(git merge-base HEAD origin/main) &&
    \\git ls-tree -r --format='%(objectname) %(path)' "$base" |
    \\git cat-file --batch='%(objectsize) %(rest)'
;
const Size = struct { lines: usize = 0, functions: usize = 0 };
const Found = struct { files: usize = 0, lines: usize = 0, total: Size = .{} };

fn kept(name: []const u8, skip: []const []const u8) bool {
    for (skip) |prefix| {
        if (std.mem.startsWith(u8, name, prefix)) return false;
    }
    for (code) |kind| {
        if (std.mem.eql(u8, kind, std.fs.path.extension(name))) return true;
    }
    return false;
}

fn measure(total: *Size, name: []const u8, source: [:0]const u8) void {
    const zig = std.mem.eql(u8, std.fs.path.extension(name), ".zig");
    total.lines += std.mem.count(u8, source, "\n");
    total.lines += @intFromBool(source.len != 0 and source[source.len - 1] != '\n');
    var tokens: std.zig.Tokenizer = .init(source);
    var previous: std.zig.Token.Tag = .eof;
    var depth: usize = 0;
    var test_at: ?usize = null;
    var test_depth: usize = 0;
    while (true) {
        const token = tokens.next();
        switch (token.tag) {
            .eof => return,
            .keyword_test => if (zig and test_at == null) {
                test_at = token.loc.start;
                test_depth = depth;
            },
            .identifier => if (zig and previous == .keyword_fn and test_at == null) {
                total.functions += 1;
            },
            .l_brace => {
                total.functions += @intFromBool(!zig and depth == 0 and previous == .r_paren);
                depth += 1;
            },
            .r_brace => {
                depth -|= 1;
                if (test_at != null and depth == test_depth) {
                    total.lines -= std.mem.count(u8, source[test_at.?..token.loc.end], "\n") + 1;
                    test_at = null;
                }
            },
            else => {},
        }
        previous = token.tag;
    }
}

fn tally(batch: []u8) !Size {
    var total: Size = .{};
    var at: usize = 0;
    while (std.mem.findScalarPos(u8, batch, at, '\n')) |end| {
        const header = batch[at..end];
        const length, const name = std.mem.cutScalar(u8, header, ' ') orelse return error.Batch;
        const stop = end + 1 + try std.fmt.parseInt(usize, length, 10);
        if (stop >= batch.len) return error.Batch;
        batch[stop] = 0;
        if (kept(name, &exempt)) measure(&total, name, batch[end + 1 .. stop :0]);
        at = stop + 1;
    }
    return total;
}

fn scan(io: Io, dir: Io.Dir, gpa: std.mem.Allocator, list: []const u8, out: [2]*Io.Writer) !Found {
    const files, const long = out;
    var found: Found = .{};
    var names = std.mem.tokenizeScalar(u8, list, 0);
    while (names.next()) |name| {
        if (!kept(name, &third_party)) continue;
        const read = dir.readFileAllocOptions(io, name, gpa, .unlimited, .of(u8), 0);
        const text = read catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        defer gpa.free(text);
        if (kept(name, &exempt)) measure(&found.total, name, text);
        var count: usize = 0;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            if (lines.peek() == null and raw.len == 0) break;
            count += 1;
            const line = std.mem.trimEnd(u8, raw, "\r");
            const length = std.unicode.utf8CountCodepoints(line) catch line.len;
            if (length <= limit or !std.mem.endsWith(u8, name, ".zig")) continue;
            try long.print("{s}: {d}: {s}\n", .{ name, length, line[0..@min(line.len, 60)] });
            found.lines += 1;
        }
        if (count <= file_limit) continue;
        try files.print("{s}: {d} lines\n", .{ name, count });
        found.files += 1;
    }
    return found;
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
    const program = b.addRunArtifact(b.addExecutable(.{ .name = "lines", .root_module = limits }));
    program.addFileArg(listing.captureStdOut(.{}));
    program.setCwd(b.path("."));
    program.has_side_effects = true;
    program.step.dependOn(&limit_tests.step);
    const check = b.step("check", "Check file length, Zig line width, and net first-party totals");
    check.dependOn(&program.step);
    return check;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var buffer: [4096]u8 = undefined;
    var stderr = Io.File.stderr().writerStreaming(io, &buffer);
    const out = &stderr.interface;
    const git = try std.process.run(arena, io, .{ .argv = &.{ "sh", "-c", merge_base } });
    if (git.term != .exited or git.term.exited != 0) {
        try out.writeAll(git.stderr);
        try out.flush();
        std.process.exit(1);
    }
    const base = try tally(git.stdout);
    const list = try Io.Dir.cwd().readFileAlloc(io, args[1], arena, .unlimited);
    var files: Io.Writer.Allocating = .init(arena);
    var long: Io.Writer.Allocating = .init(arena);
    const found = try scan(io, .cwd(), init.gpa, list, .{ &files.writer, &long.writer });
    const total = "{d} code files over {d} lines\n{d} Zig lines over {d} code points\n";
    const counts = .{ found.files, file_limit, found.lines, limit };
    try out.print(total, counts);
    try out.print("{s}{s}" ++ total, .{ files.written(), long.written() } ++ counts);
    inline for (.{ "lines", "functions" }) |field| {
        const was: i64 = @intCast(@field(base, field));
        const now: i64 = @intCast(@field(found.total, field));
        const net = "first-party {s}: merge-base {d}, now {d}, change {d}\n";
        try out.print(net, .{ field, was, now, now - was });
    }
    try out.flush();
    if (found.files + found.lines != 0) std.process.exit(1);
}

test "every line of a tracked Zig file counts in code points; other code files skip the width" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var files: Io.Writer.Allocating = .init(std.testing.allocator);
    defer files.deinit();
    var long: Io.Writer.Allocating = .init(std.testing.allocator);
    defer long.deinit();
    const wide: [limit + 1][3]u8 = @splat("歌".*);
    const line: [303]u8 = @bitCast(wide);
    const zig = "old\n" ++ line[3..] ++ "\n" ++ line ++ "\r\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "x.zig", .data = zig });
    try tmp.dir.writeFile(io, .{ .sub_path = "y.glsl", .data = &line });
    const list = "x.zig\x00y.glsl\x00";
    const out: [2]*Io.Writer = .{ &files.writer, &long.writer };
    const found = try scan(io, tmp.dir, std.testing.allocator, list, out);
    try std.testing.expectEqual(Found{ .lines = 1, .total = .{ .lines = 4 } }, found);
    try std.testing.expectEqualStrings("x.zig: 101: " ++ line[0..60] ++ "\n", long.written());
}

test "a code file over 2000 lines fails, build.zig too; build.zig is out of the net total" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var files: Io.Writer.Allocating = .init(std.testing.allocator);
    defer files.deinit();
    var long: Io.Writer.Allocating = .init(std.testing.allocator);
    defer long.deinit();
    const rows: [file_limit][2]u8 = @splat("a\n".*);
    const full: [2 * file_limit]u8 = @bitCast(rows);
    try tmp.dir.writeFile(io, .{ .sub_path = "ok.c", .data = &full });
    try tmp.dir.writeFile(io, .{ .sub_path = "big.c", .data = full ++ "a" });
    try tmp.dir.writeFile(io, .{ .sub_path = "build.zig", .data = full ++ "a" });
    try tmp.dir.writeFile(io, .{ .sub_path = "zui.vert.spv", .data = &(full ++ full) });
    const list = "ok.c\x00big.c\x00build.zig\x00zui.vert.spv\x00gone.zig\x00";
    const out: [2]*Io.Writer = .{ &files.writer, &long.writer };
    const found = try scan(io, tmp.dir, std.testing.allocator, list, out);
    try std.testing.expectEqual(Found{ .files = 2, .total = .{ .lines = 4001 } }, found);
    const over = "big.c: 2001 lines\nbuild.zig: 2001 lines\n";
    try std.testing.expectEqualStrings(over, files.written());
}

test "Zig test blocks count no lines and no functions; fn types are not functions" {
    const source =
        \\const S = struct {
        \\    pub fn a(f: *const fn () void) void {
        \\        f();
        \\    }
        \\};
        \\test "a" {
        \\    const T = struct {
        \\        fn b() void {}
        \\    };
        \\    T.b();
        \\}
        \\fn c() void {}
        \\
    ;
    var total: Size = .{};
    measure(&total, "x.zig", source);
    try std.testing.expectEqual(Size{ .lines = 6, .functions = 2 }, total);
}

test "a C or GLSL function is a top-level brace after a closing parenthesis" {
    const source =
        \\#define F(x) { x }
        \\layout(push_constant) uniform Filter {
        \\    vec4 tone;
        \\} filter_values;
        \\void main() {
        \\    if (tone.x > 0.0) {
        \\    }
        \\}
        \\float test(float x)
        \\{
        \\    return x;
        \\}
    ;
    var total: Size = .{};
    measure(&total, "x.frag", source);
    try std.testing.expectEqual(Size{ .lines = 12, .functions = 2 }, total);
}

test "the merge-base batch counts code files outside the skip and build script prefixes" {
    const counted = "15 src/a.zig\nfn a() void {}\n\n";
    const binary = "3 src/a.vert.spv\nabc\n";
    const tool = "15 build-support/b.zig\nfn b() void {}\n\n";
    const script = "15 build.zig\nfn c() void {}\n\n";
    var batch = (counted ++ binary ++ tool ++ script).*;
    try std.testing.expectEqual(Size{ .lines = 1, .functions = 1 }, try tally(&batch));
    try std.testing.expect(kept("src/a.zig", &.{"vendor/"}));
    try std.testing.expect(!kept("vendor/a.c", &.{"vendor/"}));
    try std.testing.expect(!kept("build-support/line-limit.zig", &exempt));
    try std.testing.expect(!kept("Benchmark/src/main.zig", &exempt));
    try std.testing.expect(kept("build-support/line-limit.zig", &third_party));
    try std.testing.expect(!kept("build.zig", &exempt));
    try std.testing.expect(!kept("build.zig.zon", &exempt));
    try std.testing.expect(kept("build.zig", &third_party));
}
