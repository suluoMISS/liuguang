// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const dbus = @import("dbus");
const unicode = @import("unicode");
const tray = @import("tray.zig");
const log = std.log.scoped(.tray);

const Allocator = std.mem.Allocator;
const Value = dbus.Value;
const Property = dbus.Property;
const Call = dbus.Call;
const Options = tray.Options;
const MenuItem = tray.MenuItem;
const MenuSource = tray.MenuSource;

pub const item_path = "/StatusNotifierItem";
pub const menu_path = "/Menu";
pub const watcher = "org.kde.StatusNotifierWatcher";
pub const watcher_path = "/StatusNotifierWatcher";
pub const item_interface = "org.kde.StatusNotifierItem";
pub const menu_interface = "com.canonical.dbusmenu";

pub const Kind = enum { item, menu };

pub const Effect = union(enum) {
    none,
    event: tray.Event,
    activate: [2]i32,
    token: []const u8,
};

pub const Answer = struct {
    reply: dbus.Outcome([]const Value),
    effect: Effect = .none,
};

const root_item: MenuItem = .{ .id = 0, .label = "", .submenu = true };

pub fn answer(
    call: *Call,
    kind: Kind,
    model: *const Options,
    revision: u32,
) Allocator.Error!Answer {
    const arena = call.arena.allocator();
    const message = call.message();
    var fault: dbus.Failure = undefined;
    const class = dbus.classify(message, &fault) catch return .{ .reply = .{ .failure = fault } };
    const list: ?[]const Property = switch (class) {
        .get => |get| try objectProperties(arena, kind, get.interface, model),
        .get_all => |all| try objectProperties(arena, kind, all.interface, model),
        .introspect, .set, .other => null,
    };
    switch (class) {
        .introspect => {
            const xml = switch (kind) {
                .item => item_xml,
                .menu => menu_xml,
            };
            return ok(arena, &try dbus.introspectReply(arena, xml));
        },
        .get => |get| return single(arena, try dbus.getReply(arena, get.interface, get.name, list)),
        .get_all => |all| return single(arena, try dbus.getAllReply(arena, all.interface, list)),
        .set => |set| return .{ .reply = .{ .failure = try dbus.readOnly(arena, set.name) } },
        .other => return switch (kind) {
            .item => itemCall(arena, message),
            .menu => menuCall(arena, message, model.source, revision),
        },
    }
}

fn ok(arena: Allocator, values: []const Value) Allocator.Error!Answer {
    return .{ .reply = .{ .ok = try arena.dupe(Value, values) } };
}

fn single(arena: Allocator, reply: dbus.Outcome([1]Value)) Allocator.Error!Answer {
    return switch (reply) {
        .ok => |values| ok(arena, &values),
        .failure => |failure| .{ .reply = .{ .failure = failure } },
    };
}

fn objectProperties(
    arena: Allocator,
    kind: Kind,
    interface: []const u8,
    model: *const Options,
) Allocator.Error!?[]const Property {
    return switch (kind) {
        .item => if (std.mem.eql(u8, interface, item_interface))
            try itemProperties(arena, model)
        else
            null,
        .menu => if (std.mem.eql(u8, interface, menu_interface)) &menu_properties else null,
    };
}

const no_pixmap: Value = .{ .array = .{ .element = "(iiay)", .items = &.{} } };

pub fn toolTip(arena: Allocator, tip: tray.Tip) Allocator.Error!Value {
    return .{ .structure = try arena.dupe(Value, &.{
        .{ .string = "" },
        no_pixmap,
        .{ .string = tip.title },
        .{ .string = tip.detail },
    }) };
}

fn itemProperties(arena: Allocator, model: *const Options) Allocator.Error![]const Property {
    var pixmaps: [2]Value = undefined;
    for (&pixmaps, [_]u32{ 22, 44 }) |*pixmap, side| {
        const pixels = try arena.alloc(u8, side * side * 4);
        model.render_icon(side, side, pixels);
        for (0..side * side) |at| std.mem.rotate(u8, pixels[at * 4 ..][0..4], 3);
        pixmap.* = .{ .structure = try arena.dupe(Value, &.{
            .{ .int32 = @intCast(side) },
            .{ .int32 = @intCast(side) },
            .{ .bytes = pixels },
        }) };
    }
    const icons: Value = .{ .array = .{
        .element = "(iiay)",
        .items = try arena.dupe(Value, &pixmaps),
    } };
    return arena.dupe(Property, &.{
        .{ .key = "Category", .value = .{ .string = "ApplicationStatus" } },
        .{ .key = "Id", .value = .{ .string = model.id } },
        .{ .key = "Title", .value = .{ .string = model.title } },
        .{ .key = "Status", .value = .{ .string = "Active" } },
        .{ .key = "WindowId", .value = .{ .int32 = 0 } },
        .{ .key = "IconName", .value = .{ .string = "" } },
        .{ .key = "IconPixmap", .value = icons },
        .{ .key = "OverlayIconName", .value = .{ .string = "" } },
        .{ .key = "OverlayIconPixmap", .value = no_pixmap },
        .{ .key = "AttentionIconName", .value = .{ .string = "" } },
        .{ .key = "AttentionIconPixmap", .value = no_pixmap },
        .{ .key = "AttentionMovie", .value = .{ .string = "" } },
        .{ .key = "ToolTip", .value = try toolTip(arena, model.tip) },
        .{ .key = "Menu", .value = .{ .path = menu_path } },
        .{ .key = "ItemIsMenu", .value = .{ .boolean = false } },
    });
}

const menu_properties = [_]Property{
    .{ .key = "Version", .value = .{ .uint32 = 3 } },
    .{ .key = "TextDirection", .value = .{ .string = "ltr" } },
    .{ .key = "Status", .value = .{ .string = "normal" } },
    .{ .key = "IconThemePath", .value = .{ .array = .{ .element = "s", .items = &.{} } } },
};

const Tag = std.meta.Tag(Value);

fn bodyIs(body: []const Value, comptime shape: []const ?Tag) bool {
    if (body.len != shape.len) return false;
    inline for (shape, 0..) |tag, i| {
        if (tag) |expected| if (body[i] != expected) return false;
    }
    return true;
}

fn called(comptime Bodies: type, message: dbus.Message) ?std.meta.FieldEnum(Bodies) {
    inline for (@typeInfo(Bodies).@"struct".field_names) |name| {
        if (std.mem.eql(u8, name, message.member)) {
            if (!bodyIs(message.body, @field(Bodies{}, name))) return null;
            return @field(std.meta.FieldEnum(Bodies), name);
        }
    }
    return null;
}

const xy_body: []const ?Tag = &.{ .int32, .int32 };

const ItemBodies = struct {
    ContextMenu: []const ?Tag = xy_body,
    Activate: []const ?Tag = xy_body,
    SecondaryActivate: []const ?Tag = xy_body,
    Scroll: []const ?Tag = &.{ .int32, .string },
    ProvideXdgActivationToken: []const ?Tag = &.{.string},
};

fn itemCall(arena: Allocator, message: dbus.Message) Allocator.Error!Answer {
    const body = message.body;
    const xy = bodyIs(body, xy_body);
    const at: [2]i32 = if (xy) .{ body[0].int32, body[1].int32 } else @splat(0);
    if (xy) log.info("{s} {d} {d}", .{ message.member, at[0], at[1] });
    if (!std.mem.eql(u8, message.interface, item_interface)) return unknownMethod(arena, message);
    const member = called(ItemBodies, message) orelse return unknownMethod(arena, message);
    return .{ .reply = .{ .ok = &.{} }, .effect = switch (member) {
        .ContextMenu => .none,
        .Activate => .{ .activate = at },
        .SecondaryActivate => .{ .event = .middle },
        .Scroll => scroll(body),
        .ProvideXdgActivationToken => .{ .token = body[0].string },
    } };
}

fn unknownMethod(arena: Allocator, message: dbus.Message) Allocator.Error!Answer {
    return .{ .reply = .{ .failure = try dbus.unknownMethod(arena, message) } };
}

fn scroll(body: []const Value) Effect {
    const orientation = body[1].string;
    if (orientation.len != 0 and !std.ascii.eqlIgnoreCase(orientation, "vertical")) return .none;
    return .{ .event = .{ .scroll = body[0].int32 } };
}

fn menuCall(
    arena: Allocator,
    message: dbus.Message,
    source: MenuSource,
    revision: u32,
) Allocator.Error!Answer {
    const Member = enum {
        GetLayout,
        GetGroupProperties,
        GetProperty,
        Event,
        AboutToShow,
        AboutToShowGroup,
    };
    const body = message.body;
    if (!std.mem.eql(u8, message.interface, menu_interface)) return unknownMethod(arena, message);
    const member = std.meta.stringToEnum(Member, message.member) orelse
        return unknownMethod(arena, message);
    switch (member) {
        .GetLayout => {
            if (!bodyIs(body, &.{ .int32, .int32, .array })) return unknownMethod(arena, message);
            const names = try texts(arena, body[2].array.items);
            const id = body[0].int32;
            const shown = try find(arena, source, root_item, id);
            return ok(arena, &.{
                .{ .uint32 = revision },
                try layout(arena, source, id, shown, body[1].int32, names),
            });
        },
        .GetGroupProperties => {
            if (!bodyIs(body, &.{ .array, .array })) return unknownMethod(arena, message);
            const names = try texts(arena, body[1].array.items);
            var groups: std.ArrayList(Value) = .empty;
            for (body[0].array.items) |item| switch (dbus.plain(item)) {
                .int32 => |id| {
                    const shown = try find(arena, source, root_item, id);
                    try groups.append(arena, .{ .structure = try arena.dupe(Value, &.{
                        .{ .int32 = id },
                        .{ .dict = try properties(arena, shown, names) },
                    }) });
                },
                else => {},
            };
            return ok(arena, &.{.{ .array = .{ .element = "(ia{sv})", .items = groups.items } }});
        },
        .GetProperty => {
            if (!bodyIs(body, &.{ .int32, .string })) return unknownMethod(arena, message);
            const name = body[1].string;
            const shown = try find(arena, source, root_item, body[0].int32);
            for (try properties(arena, shown, &.{})) |property| {
                if (std.mem.eql(u8, property.key, name)) {
                    const value = try arena.create(Value);
                    value.* = property.value;
                    return ok(arena, &.{.{ .variant = value }});
                }
            }
            return .{ .reply = .{ .failure = .invalidArgs(try unknownProperty(arena, name)) } };
        },
        .Event => {
            if (!bodyIs(body, &.{ .int32, .string, null, .uint32 })) {
                return unknownMethod(arena, message);
            }
            const id = body[0].int32;
            const shown = try find(arena, source, root_item, id);
            const exposed = if (shown) |entry| !entry.submenu else false;
            const clicked = std.mem.eql(u8, body[1].string, "clicked");
            if (clicked and exposed) {
                return .{ .reply = .{ .ok = &.{} }, .effect = .{ .event = .{ .pick = id } } };
            }
            return .{ .reply = .{ .ok = &.{} } };
        },
        .AboutToShow => {
            if (!bodyIs(body, &.{.int32})) return unknownMethod(arena, message);
            return ok(arena, &.{.{ .boolean = false }});
        },
        .AboutToShowGroup => {
            if (!bodyIs(body, &.{.array})) return unknownMethod(arena, message);
            const none: Value = .{ .array = .{ .element = "i", .items = &.{} } };
            return ok(arena, &.{ none, none });
        },
    }
}

fn unknownProperty(arena: Allocator, name: []const u8) Allocator.Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    out.writer.writeAll("unknown DBusMenu property ") catch return error.OutOfMemory;
    unicode.writeDebug(&out.writer, name, .string) catch |err| switch (err) {
        error.WriteFailed => return error.OutOfMemory,
        error.InvalidUtf8 => unreachable,
    };
    return out.written();
}

fn texts(arena: Allocator, list: []const Value) Allocator.Error![]const []const u8 {
    var result: std.ArrayList([]const u8) = .empty;
    for (list) |item| if (dbus.text(item)) |text| try result.append(arena, text);
    return result.items;
}

fn find(
    arena: Allocator,
    source: MenuSource,
    parent: MenuItem,
    id: i32,
) Allocator.Error!?MenuItem {
    if (parent.id == id) return parent;
    if (!parent.submenu) return null;
    for (try source.children(source.context, arena, parent.id)) |entry| {
        if (try find(arena, source, entry, id)) |found| return found;
    }
    return null;
}

pub fn properties(
    arena: Allocator,
    shown: ?MenuItem,
    names: []const []const u8,
) Allocator.Error![]const Property {
    const entry = shown orelse return &.{};
    const all = [_]Property{
        .{ .key = "enabled", .value = .{ .boolean = entry.enabled } },
        .{ .key = "visible", .value = .{ .boolean = true } },
        .{ .key = "label", .value = .{ .string = entry.label } },
        .{ .key = "children-display", .value = .{ .string = "submenu" } },
    };
    var result: std.ArrayList(Property) = .empty;
    for (all[0..if (entry.submenu) all.len else all.len - 1]) |property| {
        const wanted = names.len == 0 or for (names) |name| {
            if (std.mem.eql(u8, name, property.key)) break true;
        } else false;
        if (wanted) try result.append(arena, property);
    }
    return result.items;
}

pub fn layout(
    arena: Allocator,
    source: MenuSource,
    id: i32,
    shown: ?MenuItem,
    depth: i32,
    names: []const []const u8,
) Allocator.Error!Value {
    var children: std.ArrayList(Value) = .empty;
    const child_depth: i32 = if (depth < 0) -1 else depth - 1;
    const parent = if (shown) |entry| entry.submenu else false;
    if (depth != 0 and parent) for (try source.children(source.context, arena, id)) |member| {
        try children.append(arena, try child(arena, source, member, child_depth, names));
    };
    return .{ .structure = try arena.dupe(Value, &.{
        .{ .int32 = id },
        .{ .dict = try properties(arena, shown, names) },
        .{ .array = .{ .element = "v", .items = children.items } },
    }) };
}

fn child(
    arena: Allocator,
    source: MenuSource,
    member: MenuItem,
    depth: i32,
    names: []const []const u8,
) Allocator.Error!Value {
    const node = try arena.create(Value);
    node.* = try layout(arena, source, member.id, member, depth, names);
    return .{ .variant = node };
}

pub fn layoutUpdated(revision: u32) [2]Value {
    return .{ .{ .uint32 = revision }, .{ .int32 = 0 } };
}

pub fn changedProperties(arena: Allocator, tip: tray.Tip) Allocator.Error![1]Property {
    return .{.{ .key = "ToolTip", .value = try toolTip(arena, tip) }};
}

const item_xml =
    \\<interface name="org.kde.StatusNotifierItem">
    \\<method name="ContextMenu"><arg name="x" type="i" direction="in"/>
++
    \\<arg name="y" type="i" direction="in"/></method>
    \\<method name="Activate"><arg name="x" type="i" direction="in"/>
++
    \\<arg name="y" type="i" direction="in"/></method>
    \\<method name="SecondaryActivate"><arg name="x" type="i" direction="in"/>
++
    \\<arg name="y" type="i" direction="in"/></method>
    \\<method name="Scroll"><arg name="delta" type="i" direction="in"/>
++
    \\<arg name="orientation" type="s" direction="in"/></method>
    \\<method name="ProvideXdgActivationToken"><arg name="token" type="s" direction="in"/>
++
    \\</method>
    \\<signal name="NewIcon"/>
    \\<signal name="NewToolTip"/>
    \\<property name="Category" type="s" access="read"/>
    \\<property name="Id" type="s" access="read"/>
    \\<property name="Title" type="s" access="read"/>
    \\<property name="Status" type="s" access="read"/>
    \\<property name="WindowId" type="i" access="read"/>
    \\<property name="IconName" type="s" access="read"/>
    \\<property name="IconPixmap" type="a(iiay)" access="read"/>
    \\<property name="OverlayIconName" type="s" access="read"/>
    \\<property name="OverlayIconPixmap" type="a(iiay)" access="read"/>
    \\<property name="AttentionIconName" type="s" access="read"/>
    \\<property name="AttentionIconPixmap" type="a(iiay)" access="read"/>
    \\<property name="AttentionMovie" type="s" access="read"/>
    \\<property name="ToolTip" type="(sa(iiay)ss)" access="read"/>
    \\<property name="Menu" type="o" access="read"/>
    \\<property name="ItemIsMenu" type="b" access="read"/>
    \\</interface>
;
const menu_xml =
    \\<interface name="com.canonical.dbusmenu">
    \\<method name="GetLayout"><arg name="parentId" type="i" direction="in"/>
++
    \\<arg name="recursionDepth" type="i" direction="in"/>
++
    \\<arg name="propertyNames" type="as" direction="in"/>
++
    \\<arg name="revision" type="u" direction="out"/>
++
    \\<arg name="layout" type="(ia{sv}av)" direction="out"/></method>
    \\<method name="GetGroupProperties"><arg name="ids" type="ai" direction="in"/>
++
    \\<arg name="propertyNames" type="as" direction="in"/>
++
    \\<arg name="properties" type="a(ia{sv})" direction="out"/></method>
    \\<method name="GetProperty"><arg name="id" type="i" direction="in"/>
++
    \\<arg name="name" type="s" direction="in"/><arg name="value" type="v" direction="out"/>
++
    \\</method>
    \\<method name="Event"><arg name="id" type="i" direction="in"/>
++
    \\<arg name="eventId" type="s" direction="in"/><arg name="data" type="v" direction="in"/>
++
    \\<arg name="timestamp" type="u" direction="in"/></method>
    \\<method name="AboutToShow"><arg name="id" type="i" direction="in"/>
++
    \\<arg name="needUpdate" type="b" direction="out"/></method>
    \\<method name="AboutToShowGroup"><arg name="ids" type="ai" direction="in"/>
++
    \\<arg name="updatesNeeded" type="ai" direction="out"/>
++
    \\<arg name="idErrors" type="ai" direction="out"/></method>
    \\<signal name="LayoutUpdated"><arg name="revision" type="u"/><arg name="parent" type="i"/>
++
    \\</signal>
    \\<property name="Version" type="u" access="read"/>
    \\<property name="TextDirection" type="s" access="read"/>
    \\<property name="Status" type="s" access="read"/>
    \\<property name="IconThemePath" type="as" access="read"/>
    \\</interface>
;

const testing = std.testing;
const fixture = @import("tray_test.zig");

fn incoming(interface: []const u8, member: []const u8, body: []const Value) dbus.Message {
    return .{
        .sender = ":1.5",
        .path = item_path,
        .interface = interface,
        .member = member,
        .body = body,
    };
}

test "the introspection XML has the Rust length" {
    try testing.expectEqual(@as(usize, 1501), item_xml.len);
    try testing.expectEqual(@as(usize, 1525), menu_xml.len);
}

fn ask(
    call: *Call,
    kind: Kind,
    model: *const Options,
    message: dbus.Message,
) Allocator.Error!Answer {
    call.incoming = message;
    return answer(call, kind, model, 9);
}

test "the item calls give gestures; a wrong body is an unknown method" {
    var call: Call = .{ .connection = undefined, .arena = .init(testing.allocator) };
    defer call.arena.deinit();
    const a = call.arena.allocator();
    var menu: fixture.Model = .{};
    const model = menu.options(.{});
    const item = item_interface;
    const xy = [_]Value{ .{ .int32 = 1 }, .{ .int32 = 2 } };
    const activate = try ask(&call, .item, &model, incoming(item, "Activate", &xy));
    try testing.expectEqual(Effect{ .activate = .{ 1, 2 } }, activate.effect);
    const context = try ask(&call, .item, &model, incoming(item, "ContextMenu", &xy));
    try testing.expectEqual(Effect.none, context.effect);
    const middle = try ask(&call, .item, &model, incoming(item, "SecondaryActivate", &xy));
    try testing.expect(middle.effect.event == .middle);
    const vertical = [_]Value{ .{ .int32 = 0 }, .{ .string = "VERTICAL" } };
    const up = try ask(&call, .item, &model, incoming(item, "Scroll", &vertical));
    try testing.expect(up.effect.event.scroll >= 0);
    const blank = [_]Value{ .{ .int32 = -1 }, .{ .string = "" } };
    const down = try ask(&call, .item, &model, incoming(item, "Scroll", &blank));
    try testing.expect(down.effect.event.scroll < 0);
    const horizontal = [_]Value{ .{ .int32 = 1 }, .{ .string = "horizontal" } };
    const side = try ask(&call, .item, &model, incoming(item, "Scroll", &horizontal));
    try testing.expectEqual(Effect.none, side.effect);
    try testing.expect(side.reply == .ok);
    const tok = [_]Value{.{ .string = "tok" }};
    const token = try ask(&call, .item, &model, incoming(item, "ProvideXdgActivationToken", &tok));
    try testing.expectEqualStrings("tok", token.effect.token);
    const wrong_call = incoming(item, "Activate", &.{.{ .int32 = 1 }});
    const wrong = try ask(&call, .item, &model, wrong_call);
    try testing.expectEqualDeep(try dbus.unknownMethod(a, wrong_call), wrong.reply.failure);
}

test "the standard interfaces" {
    var call: Call = .{ .connection = undefined, .arena = .init(testing.allocator) };
    defer call.arena.deinit();
    var menu: fixture.Model = .{};
    const model = menu.options(.{});
    const introspect = incoming("org.freedesktop.DBus.Introspectable", "Introspect", &.{});
    const xml = try ask(&call, .item, &model, introspect);
    try testing.expectStringStartsWith(item_xml, "<interface name=\"org.kde.StatusNotifierItem\">");
    try testing.expectEqualStrings("<node>" ++ item_xml ++ "</node>", xml.reply.ok[0].string);
    const props = dbus.properties_interface;
    const item: Value = .{ .string = item_interface };
    const icon_name = [_]Value{ item, .{ .string = "IconName" } };
    const icon = try ask(&call, .item, &model, incoming(props, "Get", &icon_name));
    try testing.expectEqualStrings("", icon.reply.ok[0].variant.string);
    const title_name = [_]Value{ item, .{ .string = "Title" } };
    const named = try ask(&call, .item, &model, incoming(props, "Get", &title_name));
    try testing.expectEqualStrings("Zui", named.reply.ok[0].variant.string);
    const dbusmenu: Value = .{ .string = menu_interface };
    const all = try ask(&call, .menu, &model, incoming(props, "GetAll", &.{dbusmenu}));
    try testing.expectEqual(@as(usize, 4), all.reply.ok[0].dict.len);
    const other = try ask(&call, .menu, &model, incoming(props, "GetAll", &.{item}));
    try testing.expect(other.reply == .failure);
    const title = [_]Value{ item, .{ .string = "Title" }, .{ .string = "x" } };
    const set = try ask(&call, .item, &model, incoming(props, "Set", &title));
    try testing.expect(set.reply == .failure);
}

test "the menu layout, the properties and the events" {
    var call: Call = .{ .connection = undefined, .arena = .init(testing.allocator) };
    defer call.arena.deinit();
    const a = call.arena.allocator();
    var entries: fixture.Model = .{ .grouped = true };
    const model = entries.options(.{});

    const menu = menu_interface;
    const tree = [_]Value{ .{ .int32 = 0 }, .{ .int32 = -1 }, try dbus.strings(a, &.{}) };
    const reply = try ask(&call, .menu, &model, incoming(menu, "GetLayout", &tree));
    try testing.expectEqual(@as(u32, 9), reply.reply.ok[0].uint32);
    const root = reply.reply.ok[1].structure;
    const children = root[2].array.items;
    try testing.expectEqual(@as(usize, 4), children.len);
    const ids = [_]i32{ 3, 200, 300, 4 };
    for (children, ids) |node, id| try testing.expectEqual(id, node.variant.structure[0].int32);
    const group = children[2].variant.structure;
    try testing.expectEqual(@as(usize, 1), group[2].array.items.len);
    try testing.expectEqual(@as(usize, 4), group[1].dict.len);
    const open = children[0].variant.structure;
    try testing.expectEqualStrings("Open", open[1].dict[2].value.string);

    const shown = try find(a, model.source, root_item, 300);
    const filtered = try properties(a, shown, &.{"label"});
    try testing.expectEqual(@as(usize, 1), filtered.len);

    const icon = [_]Value{ .{ .int32 = 3 }, .{ .string = "ic\"on" } };
    const get = "GetProperty";
    const missing = (try ask(&call, .menu, &model, incoming(menu, get, &icon))).reply.failure;
    try testing.expectEqualStrings("unknown DBusMenu property \"ic\\\"on\"", missing.text);
    const flag = [_]Value{ .{ .int32 = 4 }, .{ .string = "enabled" } };
    const enabled = try ask(&call, .menu, &model, incoming(menu, get, &flag));
    try testing.expect(enabled.reply.ok[0].variant.boolean);

    const data: Value = .{ .int32 = 0 };
    const clicked: Value = .{ .string = "clicked" };
    const time: Value = .{ .uint32 = 0 };
    const exit_event = [_]Value{ .{ .int32 = 4 }, clicked, .{ .variant = &data }, time };
    const exit = try ask(&call, .menu, &model, incoming(menu, "Event", &exit_event));
    try testing.expectEqual(fixture.exit_id, exit.effect.event.pick);
    const toggle_event = [_]Value{ .{ .int32 = 1 }, clicked, data, time };
    const toggle = try ask(&call, .menu, &model, incoming(menu, "Event", &toggle_event));
    try testing.expectEqual(Effect.none, toggle.effect);
    const entry_event = [_]Value{ .{ .int32 = 200 }, clicked, data, time };
    const entry = try ask(&call, .menu, &model, incoming(menu, "Event", &entry_event));
    try testing.expectEqual(@as(i32, 200), entry.effect.event.pick);
    const hover_event = [_]Value{ .{ .int32 = 3 }, .{ .string = "hovered" }, data, time };
    const hovered = try ask(&call, .menu, &model, incoming(menu, "Event", &hover_event));
    try testing.expectEqual(Effect.none, hovered.effect);
    const parent_event = [_]Value{ .{ .int32 = 300 }, clicked, data, time };
    const parent = try ask(&call, .menu, &model, incoming(menu, "Event", &parent_event));
    try testing.expectEqual(Effect.none, parent.effect);

    const group_ids = [_]Value{ .{ .int32 = 3 }, .{ .variant = &data }, .{ .string = "x" } };
    const asked: Value = .{ .array = .{ .element = "i", .items = &group_ids } };
    const lists = [_]Value{ asked, try dbus.strings(a, &.{"label"}) };
    const groups = try ask(&call, .menu, &model, incoming(menu, "GetGroupProperties", &lists));
    const found = groups.reply.ok[0].array.items;
    try testing.expectEqual(@as(usize, 2), found.len);
    try testing.expectEqual(@as(usize, 1), found[0].structure[1].dict.len);
    try testing.expectEqual(@as(usize, 1), found[1].structure[1].dict.len);
}
