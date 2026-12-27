//! Tabs, and two folders side by side.

const std = @import("std");
const app_mod = @import("app.zig");
const bench = @import("bench.zig");
const drag = @import("drag_tests.zig");
const draw_mod = @import("draw.zig");
const input = @import("zui").input;
const list = @import("list.zig");
const tests = @import("app_tests.zig");

const Room = tests.Room;
const testing = std.testing;
const expect = testing.expect;
const expectEqual = testing.expectEqual;
const expectEqualStrings = testing.expectEqualStrings;
const left = 0x110;
const middle = 0x112;

fn press(b: *bench.Bench, k: input.Key, mods: @FieldType(input.KeyEvent, "mods")) app_mod.Want {
    return b.app.key(&.{ .key = k, .state = .pressed, .mods = mods }, b.app.now);
}
fn at(r: *Room, name: []const u8) !void {
    try expectEqualStrings(std.mem.trimEnd(u8, try r.at(name), "/"), r.b.app.here.listing.path);
}
/// The middle of what is shown at the other side for the file `name`.
fn beside(b: *bench.Bench, name: []const u8) [2]f32 {
    const hand = b.app.here;
    b.app.here = b.app.other().?;
    defer b.app.here = hand;
    return drag.named(b, name);
}
fn tabs(b: *bench.Bench) usize {
    return b.app.tabs.items.len;
}

test "tabs: one opens after the one shown, each keeps its folder and what is picked" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    try expectEqual(0, b.app.layout().tabs.h);
    b.app.pickName("notes.txt");
    b.key(.t, true);
    try expectEqual(2, tabs(b));
    try expectEqual(36, b.app.layout().tabs.h);
    try at(&r, "");
    try r.shows("docs|music|notes.txt|photo 2.jpg|photo 10.jpg");
    b.app.go(try r.at("docs"), .new);
    // Back is this tab's own.
    try expectEqual(1, b.app.here.behind.items.len);
    try b.apart();
    try drag.paint(b);
    _ = press(b, .tab, .{ .ctrl = true });
    try at(&r, "");
    try r.shows("docs|music|[notes.txt]|photo 2.jpg|photo 10.jpg");
    try expectEqual(0, b.app.here.behind.items.len);
    _ = press(b, .tab, .{ .ctrl = true, .shift = true });
    try at(&r, "docs");
    _ = press(b, .digit_1, .{ .alt = true });
    try at(&r, "");
    // There is no ninth.
    _ = press(b, .digit_9, .{ .alt = true });
    try at(&r, "");
    _ = b.clickOn(.{ .tab = 1 });
    try at(&r, "docs");
    // The last one is the window.
    try expectEqual(.nothing, press(b, .w, .{ .ctrl = true }));
    try expectEqual(1, tabs(b));
    try at(&r, "");
    try expectEqual(.close, press(b, .w, .{ .ctrl = true }));
}

test "tabs: Escape closes no window that has several, and Ctrl+Q still does" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    b.key(.t, true);
    try expectEqual(.nothing, press(b, .escape, .{}));
    try expectEqual(.close, press(b, .q, .{ .ctrl = true }));
    _ = press(b, .w, .{ .ctrl = true });
    try expectEqual(.close, press(b, .escape, .{}));
}

test "tabs: closed ones come back, the last one first, with both their folders" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    b.app.openTab(try r.at("music"), true);
    b.app.openTab(try r.at("docs"), true);
    _ = b.app.act(.split);
    b.app.go(try r.at("docs/deep"), .new);
    try expectEqual(3, tabs(b));
    // Its cross, and the middle button.
    _ = b.clickOn(.{ .close_tab = 2 });
    try at(&r, "music");
    const box = draw_mod.find(&b.app, .{ .tab = 1 }).?;
    _ = b.click(middle, box.x + 5, box.y + 5);
    try at(&r, "");
    try expectEqual(1, tabs(b));
    _ = press(b, .t, .{ .ctrl = true, .shift = true });
    try at(&r, "music");
    _ = press(b, .t, .{ .ctrl = true, .shift = true });
    try at(&r, "docs/deep");
    try expectEqualStrings(try r.at("docs"), b.app.other().?.listing.path);
    try expectEqual(3, tabs(b));
    // No more of them.
    try expectEqual(.nothing, press(b, .t, .{ .ctrl = true, .shift = true }));
    try expectEqual(3, tabs(b));
}

test "tabs: the middle button opens folders behind, and only so many" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    _ = b.clickRow(middle, b.app.rowNamed("docs").?);
    try expectEqual(2, tabs(b));
    try at(&r, "");
    try expectEqualStrings(try r.at("docs"), b.app.tabs.items[1].here().listing.path);
    // A file opens in no tab.
    _ = b.clickRow(middle, b.app.rowNamed("notes.txt").?);
    try expectEqual(2, tabs(b));
    // All that are picked, by the keyboard.
    b.app.pickName("docs");
    _ = press(b, .down, .{ .shift = true });
    _ = press(b, .enter, .{ .ctrl = true });
    try expectEqual(4, tabs(b));
    // What isn't there opens nothing.
    b.app.openTab(try r.at("nowhere"), true);
    try expectEqual(4, tabs(b));
    try at(&r, "");
    for (0..30) |_| b.key(.t, true);
    try expectEqual(app_mod.most_tabs, tabs(b));
    for ([_][2]f32{ .{ 1400, 900 }, .{ 958, 600 }, .{ 656, 400 }, .{ 360, 300 } }) |size| {
        b.app.sized(size);
        try b.apart();
        try drag.paint(b);
    }
}

test "tabs: files dropped on one go into its folder" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    b.app.openTab(try r.at("music"), false);
    try at(&r, "");
    try drag.take(b, "notes.txt");
    const box = draw_mod.find(&b.app, .{ .tab = 1 }).?;
    try drag.over(b, .{ box.x + 20, box.y + 18 });
    try drag.lit(b, .move);
    drag.drop(b);
    try expect(r.has("music/notes.txt") and !r.has("notes.txt"));
    b.app.showTab(1);
    try r.shows("notes.txt");
}

test "two folders: F3 opens the second, Tab changes sides, F3 leaves the one in hand" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    _ = press(b, .f3, .{});
    try expect(b.app.other() != null);
    try b.apart();
    try drag.paint(b);
    b.app.go(try r.at("docs"), .new);
    try r.shows("deep|notes.txt");
    _ = press(b, .tab, .{});
    try at(&r, "");
    try expectEqual(0, b.app.tabs.items[0].at);
    // A folder opened here leaves the other alone.
    b.app.go(try r.at("music"), .new);
    _ = press(b, .tab, .{});
    try at(&r, "docs");
    _ = press(b, .f3, .{});
    try expectEqual(null, b.app.other());
    try at(&r, "docs");
    try expectEqual(1, tabs(b));
    // Too narrow: it says so.
    b.app.sized(.{ 600, 500 });
    _ = press(b, .f3, .{});
    try expectEqual(null, b.app.other());
    try expectEqualStrings("Make the window wider for two folders", b.app.note[0..b.app.note_len]);
}

test "two folders: a press at the other side takes it in hand, and does what it does" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    _ = press(b, .f3, .{});
    b.app.go(try r.at("docs"), .new);
    // Hovered, the other side's row lights up, and nothing turns.
    const p = beside(b, "photo 2.jpg");
    b.move(p[0], p[1]);
    try at(&r, "docs");
    try expect(b.app.under == b.app.other().?);
    _ = b.click(left, p[0], p[1]);
    try at(&r, "");
    try r.shows("docs|music|notes.txt|[photo 2.jpg]|photo 10.jpg");
    // Its name over it only takes it in hand: the order stays.
    const head = b.app.layoutOf(b.app.other().?).headings;
    const sort = b.app.other().?.sort;
    _ = b.click(left, head.x + 30, head.y + 15);
    try at(&r, "docs");
    try expectEqual(sort, b.app.here.sort);
    // The wheel scrolls what is under the pointer.
    for (0..80) |n| try r.file(try r.arena.allocator().print("music/{d}", .{n}), "");
    b.app.go(try r.at("music"), .new);
    _ = press(b, .tab, .{});
    const o = b.app.layoutOf(b.app.other().?).items;
    var f: input.Frame = .{ .surface = 1, .x = o.x + 50, .y = o.y + 50 };
    f.scroll.steps120[1] = 360;
    _ = b.app.mouse(&f, b.app.now);
    try expect(b.app.other().?.target > 0);
    try expectEqual(0, b.app.here.target);
}

test "two folders: files go across by the mouse, by the menu, and come back" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    _ = press(b, .f3, .{});
    b.app.go(try r.at("music"), .new);
    _ = press(b, .tab, .{});
    // Anywhere at the other side.
    try drag.take(b, "notes.txt");
    const o = b.app.layoutOf(b.app.other().?).items;
    try drag.over(b, .{ o.x + o.w / 2, o.bottom() - 40 });
    try drag.lit(b, .move);
    try drag.paint(b);
    drag.drop(b);
    try expect(r.has("music/notes.txt") and !r.has("notes.txt"));
    try r.shows("docs|music|photo 2.jpg|photo 10.jpg");
    b.app.turn();
    try r.shows("[notes.txt]");
    b.key(.z, true);
    b.settle();
    try r.shows("");
    try expect(r.has("notes.txt"));
    b.app.turn();
    try r.shows("docs|music|[notes.txt]|photo 2.jpg|photo 10.jpg");
    // Into a folder that is shown there.
    b.app.turn();
    b.app.go(r.home, .new);
    b.app.turn();
    b.app.go(try r.at("docs"), .new);
    try drag.take(b, "notes.txt");
    try drag.over(b, beside(b, "music"));
    drag.drop(b);
    try expect(r.has("music/notes.txt") and !r.has("docs/notes.txt"));
    // By the menu's words.
    b.app.turn();
    b.app.pickName("photo 2.jpg");
    b.app.fileMenu(&.{}, .{ 300, 200 });
    const m = &b.app.menu.?;
    const line = for (m.lines, 0..) |l, i| {
        if (std.mem.eql(u8, l.words, "Copy to docs")) break draw_mod.lineAt(m, i);
    } else return error.NoLine;
    _ = b.click(left, line.x + 20, line.y + line.h / 2);
    b.settle();
    try expect(r.has("photo 2.jpg") and r.has("docs/photo 2.jpg"));
}

test "two folders: a drag to where it lies already does nothing" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    _ = press(b, .f3, .{});
    try drag.take(b, "notes.txt");
    const o = b.app.layoutOf(b.app.other().?).items;
    try drag.over(b, .{ o.x + o.w / 2, o.bottom() - 40 });
    drag.drop(b);
    try r.shows("docs|music|[notes.txt]|photo 2.jpg|photo 10.jpg");
    // Nor is there a line for it in the menu.
    b.app.fileMenu(&.{}, .{ 300, 200 });
    for (b.app.menu.?.lines) |l| try expect(!std.mem.startsWith(u8, l.words, "Copy to"));
}

test "two folders: the second goes while the window is narrow, and comes back" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    _ = press(b, .f3, .{});
    b.app.go(try r.at("docs"), .new);
    b.app.sized(.{ 600, 500 });
    try expectEqual(null, b.app.other());
    try at(&r, "docs");
    try b.apart();
    try drag.paint(b);
    try r.file("later.txt", "");
    b.app.sized(.{ 958, 600 });
    b.app.turn();
    try r.shows("docs|music|later.txt|notes.txt|photo 2.jpg|photo 10.jpg");
    for ([_]bool{ false, true }) |grid| for ([_][2]f32{ .{ 1400, 900 }, .{ 958, 600 }, .{ 801, 500 }, .{ 656, 400 } }) |size| {
        for (b.app.tabs.items[0].sides) |p| p.?.view = if (grid) .grid else .list;
        b.app.sized(size);
        try b.apart();
        try drag.paint(b);
    };
    // The places go for both.
    _ = b.app.act(.panes);
    try expectEqual(0, b.app.layout().side.w);
    try expectEqual(0, b.app.layoutOf(b.app.other().?).side.w);
    b.app.go(try r.at("music"), .new);
    try expectEqual(0, b.app.layout().side.w);
    try drag.paint(b);
}

test "a window that chooses a file has one folder" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    b.app.choosing = .{ .kind = .open, .accept = "Open" };
    b.key(.t, true);
    _ = press(b, .f3, .{});
    _ = b.clickRow(middle, 0);
    try expectEqual(1, tabs(b));
    try expectEqual(null, b.app.other());
    b.app.choosing = null;
}
