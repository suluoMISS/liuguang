// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const value = @import("value.zig");
const address = @import("address.zig");
const standard = @import("standard.zig");

pub const Value = value.Value;
pub const Failure = value.Failure;
pub const Message = value.Message;
pub const Outcome = value.Outcome;
pub const Callback = value.Callback;
pub const plain = value.plain;
pub const text = value.text;
pub const items = value.items;
pub const entry = value.entry;
pub const strings = value.strings;
pub const signatureOf = value.signatureOf;

pub const sessionAddress = address.session;
pub const no_session_bus = address.no_session_bus;

pub const Connection = @import("Connection.zig");
pub const open = Connection.open;
pub const Handlers = Connection.Handlers;
pub const Pending = Connection.Pending;
pub const Subscription = Connection.Subscription;
pub const Served = Connection.Served;
pub const Call = Connection.Call;
pub const bus_name = Connection.bus_name;
pub const bus_path = Connection.bus_path;
pub const properties_interface = standard.properties;
pub const disconnected = Connection.disconnected;

pub const Standard = standard.Standard;
pub const Property = standard.Property;
pub const classify = standard.classify;
pub const introspectReply = standard.introspectReply;
pub const getReply = standard.getReply;
pub const getAllReply = standard.getAllReply;
pub const readOnly = standard.readOnly;
pub const unknownMethod = standard.unknownMethod;

pub const internal = struct {
    pub const names = @import("names.zig");
    pub const encode = @import("encode.zig");
    pub const decode = @import("decode.zig");
    pub const address = @import("address.zig");
    pub const outgoing = @import("outgoing.zig");
    pub const show = @import("show.zig");
    pub const ScriptBus = @import("ScriptBus.zig");
};

test {
    _ = value;
    _ = address;
    _ = standard;
    _ = Connection;
    _ = internal.names;
    _ = internal.encode;
    _ = internal.decode;
    _ = internal.outgoing;
    _ = internal.show;
    _ = internal.ScriptBus;
    _ = @import("sys.zig");
    _ = @import("tests.zig");
}
