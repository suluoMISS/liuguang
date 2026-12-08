// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Ast = std.zig.Ast;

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

pub fn banned(tree: Ast, node: Ast.Node.Index) ?[]const u8 {
    var buffer: [1]Ast.Node.Index = undefined;
    var receiver: ?[]const u8 = null;
    const name = switch (tree.nodeTag(node)) {
        .builtin_call, .builtin_call_comma, .builtin_call_two, .builtin_call_two_comma => {
            return pick(tree.tokenSlice(tree.nodeMainToken(node)), null);
        },
        .assign => return deref(tree, tree.nodeData(node).node_and_node[1]),
        .simple_var_decl, .local_var_decl, .aligned_var_decl, .global_var_decl => {
            const decl = tree.fullVarDecl(node).?;
            return deref(tree, decl.ast.init_node.unwrap() orelse return null);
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
