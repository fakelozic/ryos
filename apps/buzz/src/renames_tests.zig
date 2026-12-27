//! Many files get new names at once.

const std = @import("std");
const bench = @import("bench.zig");
const drag = @import("drag_tests.zig");
const draw_mod = @import("draw.zig");
const fs = @import("shared").fs;
const tests = @import("app_tests.zig");

const Room = tests.Room;
const linux = std.os.linux;
const testing = std.testing;
const expect = testing.expect;
const expectEqual = testing.expectEqual;
const expectEqualStrings = testing.expectEqualStrings;

/// A folder with these files, all of them picked, and the card open. Each file has its first name in it.
fn start(r: *Room, names: []const []const u8) !void {
    try r.init();
    _ = try fs.ok(linux.mkdirat(linux.AT.FDCWD, try r.at("many"), 0o755));
    var buf: [300]u8 = undefined;
    for (names) |n| try r.file(try std.fmt.bufPrint(&buf, "many/{s}", .{n}), n);
    r.b.app.go(try r.at("many"), .new);
    r.b.key(.a, true);
    r.b.key(.f2, false);
    try expect(r.b.app.many != null);
}
/// The new names, in the order of the rows.
fn news(r: *Room, want: []const u8) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    for (r.b.app.many.?.rows, 0..) |*row, n| {
        if (n > 0) try out.append(testing.allocator, '|');
        try out.appendSlice(testing.allocator, row.new);
    }
    try expectEqualStrings(want, out.items);
}
fn says(r: *Room, want: []const u8) !void {
    var buf: [300]u8 = undefined;
    try expectEqualStrings(want, r.b.app.many.?.say(&buf));
}
/// What was in a file when it was made: its first name.
fn holds(r: *Room, name: []const u8, want: []const u8) !void {
    var buf: [300]u8 = undefined;
    const got = @import("shared").trash.readWhole(testing.allocator, try r.at(try std.fmt.bufPrint(&buf, "many/{s}", .{name}))) orelse return error.Gone;
    defer testing.allocator.free(got);
    try expectEqualStrings(want, got);
}

test "rename many: what is typed becomes the name of each, counted, with its own ending" {
    var r: Room = undefined;
    try start(&r, &.{ "DSC_1.JPG", "DSC_2.JPG", "DSC_10.png" });
    defer r.deinit();
    const b = &r.b;
    // The old names are in the field, and typing takes their place.
    try says(&r, "These are the names they have now");
    try expect(draw_mod.find(&b.app, .many_go) != null);
    b.key(.enter, false);
    try expect(b.app.many != null);
    b.write("Coast");
    // Nobody asked for numbers, but three files can't have one name.
    try news(&r, "Coast 01.JPG|Coast 02.JPG|Coast 03.png");
    try drag.paint(b);
    try b.apart();
    _ = b.clickOn(.{ .many_from = 1 });
    try news(&r, "Coast 02.JPG|Coast 03.JPG|Coast 04.png");
    b.key(.enter, false);
    try expectEqual(null, b.app.many);
    b.settle();
    try holds(&r, "Coast 02.JPG", "DSC_1.JPG");
    try holds(&r, "Coast 04.png", "DSC_10.png");
    try r.shows("[Coast 02.JPG]|[Coast 03.JPG]|[Coast 04.png]");
    b.key(.z, true);
    b.settle();
    try r.shows("[DSC_1.JPG]|[DSC_2.JPG]|[DSC_10.png]");
}

test "rename many: a token is one letter in the field, and goes with one Backspace" {
    var r: Room = undefined;
    try start(&r, &.{ "a.txt", "b.txt" });
    defer r.deinit();
    const b = &r.b;
    b.key(.right, false);
    b.write(" x ");
    _ = b.clickOn(.{ .many_add = .number });
    try news(&r, "a x 01.txt|b x 02.txt");
    b.key(.backspace, false);
    // The space at the end is not part of a name.
    try news(&r, "a x.txt|b x.txt");
    try expectEqual(null, draw_mod.find(&b.app, .{ .many_from = 1 }));
    // A click between two words and tokens goes to the nearest place, never into one.
    try drag.paint(b);
    for (0..60) |i| {
        const at = draw_mod.find(&b.app, .{ .many_add = .number }).?;
        _ = b.click(@import("zui").input.pointer.button.left, at.x + @as(f32, @floatFromInt(i)) * 4, at.y - 20);
        const f = &b.app.many.?.line;
        try expect(std.unicode.utf8ValidateSlice(f.text()[0..f.caret]));
    }
}

test "rename many: a name that is taken, used twice or impossible is told, and nothing happens" {
    var r: Room = undefined;
    try start(&r, &.{ "1.txt", "2.txt", "keep 02.txt" });
    defer r.deinit();
    const b = &r.b;
    b.key(.escape, false);
    try expectEqual(null, b.app.many);
    b.app.here.listing.items[b.app.here.order.items[2]].picked = false;
    b.key(.f2, false);
    b.write("keep");
    try says(&r, "keep 02.txt is already there");
    b.key(.enter, false);
    try expect(b.app.many != null);
    b.key(.a, true);
    b.write("a/b");
    try says(&r, "A name can't have / in it");
    b.key(.a, true);
    b.key(.backspace, false);
    try says(&r, "Type a name");
    try expect(!b.app.many.?.ready());
    b.write(&@as([252]u8, @splat('x')));
    try says(&r, "That name is too long");
    // Replacing can make two the same.
    _ = b.clickOn(.many_replace);
    try says(&r, "Type what is to go out of the names");
    b.write("7");
    try says(&r, "None of the names has that in it");
    b.key(.backspace, false);
    b.write("1");
    b.key(.tab, false);
    b.write("2");
    try says(&r, "Two files would be called 2.txt");
    for ([_][]const u8{ "1.txt", "2.txt", "keep 02.txt" }) |n| try holds(&r, n, n);
}

test "rename many: names they still have themselves are free, also when they swap them" {
    var r: Room = undefined;
    try start(&r, &.{ "1.txt", "2.txt", "3.txt", "4.txt" });
    defer r.deinit();
    const b = &r.b;
    // Each gets the name of the next one.
    _ = b.clickOn(.{ .many_add = .number });
    b.app.many.?.start = 2;
    b.app.many.?.work();
    b.key(.escape, false);
    const Job = @import("jobs.zig").Job;
    var ring: [4]Job.New = undefined;
    var buf: [4][300]u8 = undefined;
    for (&ring, &buf, 0..) |*x, *one, i| x.* = .{ .path = try testing.allocator.dupeSentinel(u8, try r.at(try std.fmt.bufPrint(one, "many/{d}.txt", .{i + 1})), 0), .name = ([_][]const u8{ "2.txt", "3.txt", "1.txt", "5.txt" })[i] };
    defer for (ring) |x| testing.allocator.free(x.path);
    b.app.do(.{ .rename_many = &ring });
    b.settle();
    try holds(&r, "2.txt", "1.txt");
    try holds(&r, "3.txt", "2.txt");
    try holds(&r, "1.txt", "3.txt");
    try holds(&r, "5.txt", "4.txt");
    try r.shows("[1.txt]|[2.txt]|[3.txt]|[5.txt]");
    b.key(.z, true);
    b.settle();
    for ([_][]const u8{ "1.txt", "2.txt", "3.txt", "4.txt" }) |n| try holds(&r, n, n);
    try r.shows("[1.txt]|[2.txt]|[3.txt]|[4.txt]");
    b.key(.y, true);
    b.settle();
    try holds(&r, "1.txt", "3.txt");
}

test "rename many: one that is taken meanwhile stays as it is, and so do those waiting for its name" {
    var r: Room = undefined;
    try start(&r, &.{ "a", "b", "other" });
    defer r.deinit();
    const b = &r.b;
    b.key(.escape, false);
    var one: [300]u8 = undefined;
    var two: [300]u8 = undefined;
    const pa = try std.fmt.bufPrintSentinel(&one, "{s}/a", .{b.app.here.listing.path}, 0);
    const pb = try std.fmt.bufPrintSentinel(&two, "{s}/b", .{b.app.here.listing.path}, 0);
    b.app.do(.{ .rename_many = &.{ .{ .path = pa, .name = "b" }, .{ .path = pb, .name = "other" } } });
    b.settle();
    for ([_][]const u8{ "a", "b", "other" }) |n| try holds(&r, n, n);
}

test "rename many: a folder and what was found in it both get their names" {
    var r: Room = undefined;
    try start(&r, &.{ "a", "b" });
    defer r.deinit();
    const b = &r.b;
    b.key(.escape, false);
    _ = try fs.ok(linux.mkdirat(linux.AT.FDCWD, try r.at("many/in"), 0o755));
    try r.file("many/in/x", "x");
    var one: [300]u8 = undefined;
    var two: [300]u8 = undefined;
    const folder = try std.fmt.bufPrintSentinel(&one, "{s}/in", .{b.app.here.listing.path}, 0);
    const x = try std.fmt.bufPrintSentinel(&two, "{s}/in/x", .{b.app.here.listing.path}, 0);
    b.app.do(.{ .rename_many = &.{ .{ .path = folder, .name = "out" }, .{ .path = x, .name = "y" } } });
    b.settle();
    try holds(&r, "out/y", "x");
    b.key(.z, true);
    b.settle();
    try holds(&r, "in/x", "x");
}

test "rename many: the date taken comes from the picture, and else from when the file was changed" {
    var r: Room = undefined;
    try start(&r, &.{ "a.txt", "b.txt" });
    defer r.deinit();
    const b = &r.b;
    b.key(.escape, false);
    var buf: [512]u8 = undefined;
    try r.file("many/photo.jpg", @import("exif.zig").sample(&buf, .big));
    b.app.reload();
    b.key(.a, true);
    b.key(.f2, false);
    _ = b.clickOn(.{ .many_add = .date });
    try says(&r, "Reading the dates…");
    try expect(b.app.wake(b.app.now) != null);
    for (0..100) |_| if (b.app.many.?.waits()) try drag.paint(b);
    const rows = b.app.many.?.rows;
    try expectEqualStrings("2020-02-03 04.05 03.jpg", rows[2].new);
    try expectEqual("2026-12-27 14.20 01.txt".len, rows[0].new.len);
    try drag.paint(b);
}

test "rename many: nothing under the card can be reached, and another folder closes it" {
    var r: Room = undefined;
    try start(&r, &.{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x" });
    defer r.deinit();
    const b = &r.b;
    try drag.paint(b);
    try expect(draw_mod.manyDeepest(&b.app) > 0);
    b.key(.page_down, false);
    try expect(b.app.many.?.top > 0);
    for (0..40) |_| b.key(.page_down, false);
    try expectEqual(draw_mod.manyDeepest(&b.app), b.app.many.?.top);
    try drag.paint(b);
    _ = b.click(@import("zui").input.pointer.button.left, 5, b.app.size[1] - 60);
    _ = b.click(@import("zui").input.pointer.button.right, 5, b.app.size[1] - 60);
    try expect(b.app.many != null and b.app.menu == null);
    try expectEqual(24, b.app.picked());
    // Text from the clipboard goes into its field.
    try expectEqual(.many, b.app.spot().what);
    b.app.pasteText("Trip\n");
    try expectEqualStrings("Trip 24", b.app.many.?.rows[23].new);
    for ([_][2]f32{ .{ 360, 420 }, .{ 500, 400 }, .{ 1400, 900 } }) |size| {
        b.app.size = size;
        try drag.paint(b);
        try b.apart();
    }
    b.app.go(try r.at("docs"), .new);
    try expectEqual(null, b.app.many);
}
