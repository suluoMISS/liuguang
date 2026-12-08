// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Allocator = std.mem.Allocator;
const value_zig = @import("value.zig");
const names = @import("names.zig");
const encode = @import("encode.zig");
const Value = value_zig.Value;
const Failure = value_zig.Failure;

pub const invalid_data: Failure = .invalidArgs(
    "A name or a value of the message is not valid D-Bus data",
);
pub const array_too_long: Failure = .invalidArgs("An array is longer than 64 MiB");
pub const message_too_long: Failure = .invalidArgs("A message is longer than 128 MiB");

pub fn validHeader(h: encode.Header) bool {
    const interface_ok = h.interface.len == 0 or names.isInterface(h.interface);
    return switch (h.kind) {
        .call => names.isBusName(
            h.destination,
        ) and names.isObjectPath(h.path) and interface_ok and names.isMember(h.member),
        .signal => (h.destination.len == 0 or names.isBusName(
            h.destination,
        )) and names.isObjectPath(h.path) and
            names.isInterface(h.interface) and names.isMember(h.member),
        .@"return" => names.isBusName(h.destination) and interface_ok,
        .@"error" => names.isBusName(
            h.destination,
        ) and interface_ok and names.isInterface(h.error_name),
        _ => false,
    };
}

pub fn validBody(body: []const Value) bool {
    var buffer: [names.max_signature]u8 = undefined;
    if (encode.bodySignature(&buffer, body) == null) return false;
    for (body) |v| if (!names.isValidValue(v, 0)) return false;
    return true;
}

pub fn check(header: encode.Header, body: []const Value) ?Failure {
    if (!validHeader(header) or !validBody(body)) return invalid_data;
    return null;
}

pub fn append(
    gpa: Allocator,
    out: *std.ArrayList(u8),
    header: encode.Header,
    body: []const Value,
) Allocator.Error!?Failure {
    encode.appendFrame(gpa, out, header, body) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.ArrayTooLong => array_too_long,
        error.MessageTooLong => message_too_long,
    };
    return null;
}

const testing = std.testing;

test "send checks" {
    const call: encode.Header = .{
        .kind = .call,
        .serial = 0,
        .destination = "a.b",
        .path = "/",
        .member = "M",
    };
    try testing.expectEqual(null, check(call, &.{}));
    var bad = call;
    bad.destination = "";
    try testing.expectEqualStrings(invalid_data.text, check(bad, &.{}).?.text);
    const signal: encode.Header = .{
        .kind = .signal,
        .serial = 0,
        .path = "/",
        .interface = "a.b",
        .member = "M",
    };
    try testing.expectEqual(null, check(signal, &.{}));
    bad = signal;
    bad.interface = "";
    try testing.expect(check(bad, &.{}) != null);
    try testing.expect(check(call, &.{.{ .path = "x" }}) != null);
    try testing.expect(
        check(
            .{ .kind = .@"error", .serial = 0, .destination = ":1.1", .error_name = "x" },
            &.{},
        ) != null,
    );
    try testing.expectEqual(
        null,
        check(.{ .kind = .@"return", .serial = 0, .destination = ":1.1" }, &.{}),
    );
}
