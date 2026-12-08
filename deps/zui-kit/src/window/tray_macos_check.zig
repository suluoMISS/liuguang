// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const loop = @import("loop");
const objc = @import("objc");
const tray = @import("tray.zig");
const fixture = @import("tray_test.zig");
const testing = std.testing;
const gpa = testing.allocator;

fn title(menu: objc.Id, index: isize) []const u8 {
    const item = objc.send(objc.Id, menu, "itemAtIndex:", .{index});
    return objc.utf8(objc.send(objc.Id, item, "title", .{}));
}

test "the status item builds the menu model as an NSMenu and gives each pick to the sink" {
    if (!objc.session()) return error.SkipZigTest;
    const rt = try objc.load();
    const mark = rt.objc_autoreleasePoolPush();
    defer rt.objc_autoreleasePoolPop(mark);
    var events: loop.Loop = try .init(gpa, .{});
    defer events.deinit();
    var model: fixture.Model = .{ .grouped = true };
    var item: tray.Tray = undefined;
    try item.open(gpa, &events, model.options(.{}));
    defer item.close();
    const app = item.app.?;
    try testing.expectEqual(@as(isize, 1), objc.send(isize, app.app, "activationPolicy", .{}));
    try testing.expect(events.on_message != null);
    const menu = item.menu;
    try testing.expectEqual(@as(isize, 4), objc.send(isize, menu, "numberOfItems", .{}));
    const titles = [_][]const u8{ "Open", "Free", "Group", "Exit" };
    for (titles, 0..) |text, index| {
        try testing.expectEqualStrings(text, title(menu, @intCast(index)));
    }
    const parent = objc.send(objc.Id, menu, "itemAtIndex:", .{@as(isize, 2)});
    const group = objc.send(objc.Id, parent, "submenu", .{});
    try testing.expectEqual(@as(isize, 1), objc.send(isize, group, "numberOfItems", .{}));
    try testing.expectEqualStrings("Inner", title(group, 0));
    const inner = objc.send(objc.Id, group, "itemAtIndex:", .{@as(isize, 0)});
    try testing.expectEqual(@as(u8, 0), objc.send(u8, inner, "isEnabled", .{}));
    const perform = "performActionForItemAtIndex:";
    for ([_]isize{ 0, 1, 3 }) |index| objc.send(void, menu, perform, .{index});
    try testing.expectEqual(@as(usize, 3), model.count);
    try testing.expectEqual(fixture.open_id, model.events[0].pick);
    try testing.expectEqual(@as(i32, 200), model.events[1].pick);
    try testing.expectEqual(fixture.exit_id, model.events[2].pick);
    model.grouped = false;
    try item.update(.{});
    try testing.expectEqual(@as(isize, 2), objc.send(isize, item.menu, "numberOfItems", .{}));
    try testing.expectEqualStrings("Exit", title(item.menu, 1));
}

test "the status item is in the status bar (needs a window server session)" {
    if (!objc.session()) return error.SkipZigTest;
    var events: loop.Loop = try .init(gpa, .{});
    defer events.deinit();
    var model: fixture.Model = .{ .grouped = true };
    var item: tray.Tray = undefined;
    try item.open(gpa, &events, model.options(.{}));
    defer item.close();
    const values = item.status();
    std.debug.print("status item: shown={} connected={} error={?s} pid={d}\n", .{
        values.shown,
        values.connected,
        values.failure,
        std.c.getpid(),
    });
    try testing.expect(values.shown);
    try testing.expect(values.connected);
    try testing.expect(objc.send(objc.Id, item.item, "menu", .{}) == objc.nothing);
    const button = objc.send(objc.Id, item.item, "button", .{});
    try testing.expect(objc.send(objc.Id, button, "target", .{}) == item.target);
    const click = (try objc.load()).sel_registerName("click:");
    try testing.expect(objc.send(objc.Sel, button, "action", .{}) == click);
    objc.send(void, button, "performClick:", .{objc.nothing});
    try testing.expectEqual(@as(usize, 1), model.count);
    try testing.expect(model.events[0] == .popup);
    try testing.expect(objc.send(objc.Id, item.item, "menu", .{}) == objc.nothing);
    const image = objc.send(objc.Id, button, "image", .{});
    try testing.expect(objc.send(u8, image, "isTemplate", .{}) != 0);
    try testing.expectEqual(@as(f64, 18), objc.send(objc.Point, image, "size", .{}).x);
    const reps = objc.send(objc.Id, image, "representations", .{});
    const rep = objc.send(objc.Id, reps, "firstObject", .{});
    const pixels = objc.send([*]const u8, rep, "bitmapData", .{})[0 .. 36 * 36 * 4];
    try testing.expectEqual(@as(u8, 0), pixels[3]);
    var most: u8 = 0;
    for (0..36 * 36) |index| {
        most = @max(most, pixels[index * 4 + 3]);
    }
    try testing.expectEqual(@as(u8, 255), most);
}

test "a click opens the popup; a right or Control click shows the menu; middle gives the gesture" {
    const control: usize = 1 << 18;
    const Click = tray.Click;
    try testing.expectEqual(Click.popup, tray.clickOf(2, 0, 0));
    try testing.expectEqual(Click.menu, tray.clickOf(2, control, 0));
    try testing.expectEqual(Click.menu, tray.clickOf(4, 0, 1));
    try testing.expectEqual(Click.middle, tray.clickOf(26, 0, 2));
    try testing.expectEqual(Click.none, tray.clickOf(26, 0, 3));
    try testing.expectEqual(Click.popup, tray.clickOf(0, 0, 0));
}

test "the event pump stops when the last AppKit user leaves" {
    if (!objc.session()) return error.SkipZigTest;
    var events: loop.Loop = try .init(gpa, .{});
    defer events.deinit();
    var model: fixture.Model = .{ .grouped = true };
    var item: tray.Tray = undefined;
    try item.open(gpa, &events, model.options(.{}));
    const app = item.app.?;
    try testing.expectEqual(@as(usize, 1), app.others);
    item.close();
    try testing.expectEqual(@as(usize, 0), app.others);
    try testing.expect(events.on_message == null);
}

test "without a window server session the application is unavailable" {
    if (objc.session()) return error.SkipZigTest;
    try testing.expectError(error.Unavailable, objc.application());
    var events: loop.Loop = try .init(gpa, .{});
    defer events.deinit();
    var model: fixture.Model = .{ .grouped = true };
    var item: tray.Tray = undefined;
    try item.open(gpa, &events, model.options(.{}));
    defer item.close();
    const values = item.status();
    try testing.expect(!values.shown);
    try testing.expect(!values.connected);
    try testing.expect(values.failure != null);
    try testing.expect(events.on_message == null);
}
