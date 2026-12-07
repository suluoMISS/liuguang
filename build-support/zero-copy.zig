// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
// Ported from Ryn's build-support/zero-copy.zig AST rule (no line-count or width limits).
const std = @import("std");
const Ast = std.zig.Ast;
const Io = std.Io;

const Ban = struct { name: []const u8, receiver: ?[]const u8 = null };

const bans = [_]Ban{
    .{ .name = "@memcpy" },
    .{ .name = "@memmove" },
    .{ .name = "dupe" },
    .{ .name = "dupeZ" },
    .{ .name = "dupeSentinel" },
    .{ .name = "clone" },
    .{ .name = "copyForwards" },
    .{ .name = "copyBackwards" },
    .{ .name = "appendSlice" },
    .{ .name = "appendSliceAssumeCapacity" },
    .{ .name = "insertSlice" },
    .{ .name = "allocPrint" },
    .{ .name = "allocPrintSentinel" },
    .{ .name = "replaceOwned" },
    .{ .name = "concat", .receiver = "mem" },
    .{ .name = "concatWithSentinel", .receiver = "mem" },
    .{ .name = "join", .receiver = "mem" },
    .{ .name = "join", .receiver = "path" },
    .{ .name = "joinZ", .receiver = "mem" },
    .{ .name = "joinZ", .receiver = "path" },
};

fn banned(tree: Ast, node: Ast.Node.Index) ?[]const u8 {
    var buffer: [1]Ast.Node.Index = undefined;
    var receiver: ?[]const u8 = null;
    const name = switch (tree.nodeTag(node)) {
        .builtin_call, .builtin_call_comma, .builtin_call_two, .builtin_call_two_comma => {
            return pick(tree.tokenSlice(tree.nodeMainToken(node)), null);
        },
        .assign => return deref(tree, tree.nodeData(node).node_and_node[1]),
        .simple_var_decl, .local_var_decl, .aligned_var_decl, .global_var_decl => {
            return deref(tree, tree.fullVarDecl(node).?.ast.init_node.unwrap() orelse return null);
        },
        else => blk: {
            const call = tree.fullCall(&buffer, node) orelse return null;
            const callee = call.ast.fn_expr;
            const last = tree.lastToken(callee);
            if (tree.nodeTag(callee) == .field_access) receiver = tree.tokenSlice(last - 2);
            break :blk tree.tokenSlice(last);
        },
    };
    return pick(name, receiver);
}

fn pick(name: []const u8, receiver: ?[]const u8) ?[]const u8 {
    for (bans) |ban| {
        if (!std.mem.eql(u8, ban.name, name)) continue;
        const want = ban.receiver orelse return name;
        if (std.mem.eql(u8, want, receiver orelse continue)) return name;
    }
    return null;
}

fn deref(tree: Ast, value: Ast.Node.Index) ?[]const u8 {
    return if (tree.nodeTag(value) == .deref) "a by-value .* read" else null;
}

fn lintSource(
    gpa: std.mem.Allocator,
    path: []const u8,
    source: [:0]const u8,
    out: *Io.Writer,
) !usize {
    var tree = try Ast.parse(gpa, source, .{ .mode = .zig });
    defer tree.deinit(gpa);

    const test_toks = try gpa.alloc(bool, tree.tokens.len);
    defer gpa.free(test_toks);
    @memset(test_toks, false);

    for (0..tree.nodes.len) |index| {
        const node: Ast.Node.Index = @fromBackingInt(@intCast(index));
        if (tree.nodeTag(node) != .test_decl) continue;
        const first = tree.firstToken(node);
        const last = tree.lastToken(node);
        if (first <= last and last < test_toks.len) {
            @memset(test_toks[first .. last + 1], true);
        }
    }

    var count: usize = 0;
    for (0..tree.nodes.len) |index| {
        const node: Ast.Node.Index = @fromBackingInt(@intCast(index));
        const name = banned(tree, node) orelse continue;
        const tok = tree.nodeMainToken(node);
        if (tok < test_toks.len and test_toks[tok]) continue;
        const loc = tree.tokenLocation(0, tok);
        try out.print("{s}:{d}:{d}: zero_copy: {s} copies data; borrow it instead\n", .{
            path,
            loc.line + 1,
            loc.column + 1,
            name,
        });
        count += 1;
    }
    return count;
}

fn lintFile(
    io: Io,
    gpa: std.mem.Allocator,
    path: []const u8,
    out: *Io.Writer,
) !usize {
    const source = try Io.Dir.cwd().readFileAllocOptions(io, path, gpa, .unlimited, .of(u8), 0);
    defer gpa.free(source);
    return lintSource(gpa, path, source, out);
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);

    var out_buf: [8192]u8 = undefined;
    var stderr = Io.File.stderr().writerStreaming(io, &out_buf);
    const out = &stderr.interface;

    var total_files: usize = 0;
    var total_problems: usize = 0;

    for (args[1..]) |arg| {
        if (std.mem.endsWith(u8, arg, ".zig")) {
            total_files += 1;
            total_problems += try lintFile(io, gpa, arg, out);
            continue;
        }
        var dir = try Io.Dir.cwd().openDir(io, arg, .{ .iterate = true });
        defer dir.close(io);
        var walker = try dir.walk(gpa);
        defer walker.deinit();
        while (try walker.next(io)) |entry| {
            if (entry.kind != .file) continue;
            if (!std.mem.endsWith(u8, entry.path, ".zig")) continue;
            var path_buf: [4096]u8 = undefined;
            const full = try std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ arg, entry.path });
            total_files += 1;
            total_problems += try lintFile(io, gpa, full, out);
        }
    }

    try out.print("zero_copy: {d} problems across {d} files\n", .{ total_problems, total_files });
    try out.flush();
    if (total_problems != 0) std.process.exit(1);
}

test "zero_copy rule catches all banned patterns and skips tests" {
    const gpa = std.testing.allocator;
    const src: [:0]const u8 =
        \\const std = @import("std");
        \\fn bad(a: std.mem.Allocator, p: *const u32, dst: []u8, src: []const u8) !void {
        \\    @memcpy(dst, src);
        \\    @memmove(dst, src);
        \\    _ = try a.dupe(u8, src);
        \\    _ = try a.dupeZ(u8, src);
        \\    _ = try std.fmt.allocPrint(a, "{s}", .{src});
        \\    _ = try std.fs.path.join(a, &.{ "a", "b" });
        \\    _ = try std.mem.concat(a, u8, &.{src});
        \\    const v = p.*;
        \\    var w: u32 = 0;
        \\    w = p.*;
        \\    _ = v + w;
        \\}
        \\fn ok(p: *u32) u32 {
        \\    p.* = 1;
        \\    const q = p;
        \\    return q.@"0";
        \\}
        \\test "ignored" {
        \\    var a = [_]u8{1};
        \\    var b = [_]u8{0};
        \\    @memcpy(&b, &a);
        \\}
    ;
    var buf: Io.Writer.Allocating = .init(gpa);
    defer buf.deinit();
    const n = try lintSource(gpa, "sample.zig", src, &buf.writer);
    try std.testing.expectEqual(@as(usize, 9), n);
}
