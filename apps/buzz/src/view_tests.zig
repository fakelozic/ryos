//! What the window shows and how it answers the mouse and the keys: panes, views, menus, renaming,
//! recent and starred.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const bench = @import("bench.zig");
const draw_mod = @import("draw.zig");
const layout = @import("layout.zig");
const list = @import("list.zig");
const places = @import("places.zig");
const fs = @import("shared").fs;
const tests = @import("app_tests.zig");

const Room = tests.Room;
const Rect = zui.draw.Rect;
const linux = std.os.linux;
const testing = std.testing;
const expect = testing.expect;
const expectEqual = testing.expectEqual;
const expectEqualStrings = testing.expectEqualStrings;
const gpa = testing.allocator;
const ms = std.time.ns_per_ms;
const left = 0x110;
const right = 0x111;

fn folder(r: *Room, name: []const u8) !void {
    _ = try fs.ok(linux.mkdirat(linux.AT.FDCWD, try r.at(name), 0o755));
}
/// Finds the places again, after folders were made.
fn findPlaces(r: *Room) !void {
    r.b.app.places = try places.all(r.b.arena.allocator(), r.home, r.home, &.{}, &.{}, &.{}, .empty);
    r.b.app.reload();
}
fn at(r: *Room, name: []const u8) !void {
    try expectEqualStrings(std.mem.trimEnd(u8, try r.at(name), "/"), r.b.app.here.listing.path);
}
fn paint(b: *bench.Bench) !void {
    const w: usize = @trunc(b.app.size[0]);
    const h: usize = @trunc(b.app.size[1]);
    const px = try gpa.alloc(u32, w * h);
    defer gpa.free(px);
    var canvas: zui.draw.Canvas = .init(px, w, h, .argb8888, .one);
    b.app.paint(&canvas, b.app.now);
}
/// Does what the menu's line `words` says.
fn choose(b: *bench.Bench, words: []const u8) !app_mod.Want {
    const m = &b.app.menu.?;
    for (m.lines, 0..) |l, i| if (std.mem.eql(u8, l.words, words)) {
        const r = draw_mod.lineAt(m, i);
        return b.click(left, r.x + 20, r.y + r.h / 2);
    };
    std.debug.print("no line \"{s}\"\n", .{words});
    return error.TestUnexpectedResult;
}
fn has(b: *bench.Bench, words: []const u8) bool {
    for (b.app.menu.?.lines) |l| if (std.mem.eql(u8, l.words, words)) return true;
    return false;
}

test "one click picks a folder, two open it" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    for ([_]layout.View{ .list, .grid }) |view| {
        b.app.go(r.home, .new);
        b.app.here.view = view;
        b.app.now += 1000 * ms;
        const p = b.row(0);
        b.press(left, p[0], p[1]);
        try at(&r, "");
        try r.shows("[docs]|music|notes.txt|photo 2.jpg|photo 10.jpg");
        // Slowly, it is another first click; so is one on another folder.
        b.app.now += 500 * ms;
        b.press(left, p[0], p[1]);
        b.app.now += 100 * ms;
        _ = b.clickRow(left, 1);
        try at(&r, "");
        try r.shows("docs|[music]|notes.txt|photo 2.jpg|photo 10.jpg");
        b.app.now += 500 * ms;
        b.press(left, p[0], p[1]);
        b.app.now += 150 * ms;
        b.press(left, p[0] + 3, p[1]);
        try at(&r, "docs");
        try r.shows("deep|notes.txt");
        // A third click so soon does nothing to what is under it now; a later one does.
        try expectEqual(0, b.app.hover);
        b.app.now += 150 * ms;
        b.press(left, p[0] + 3, p[1]);
        try r.shows("deep|notes.txt");
        b.app.now += 500 * ms;
        b.press(left, p[0] + 3, p[1]);
        try r.shows("[deep]|notes.txt");
        try at(&r, "docs");
    }
}

test "one click picks a file, two open it; other clicks pick folders" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    try expectEqual(.nothing, b.clickRow(left, 2));
    try r.shows("docs|music|[notes.txt]|photo 2.jpg|photo 10.jpg");
    b.app.now += 100 * ms;
    try expectEqual(.open, b.clickRow(left, 2));
    b.app.now += 1000 * ms;
    b.app.mods = .{ .ctrl = true };
    _ = b.clickRow(left, 0);
    try r.shows("[docs]|music|[notes.txt]|photo 2.jpg|photo 10.jpg");
    b.app.mods = .{ .shift = true };
    _ = b.clickRow(left, 1);
    try r.shows("[docs]|[music]|notes.txt|photo 2.jpg|photo 10.jpg");
    b.app.mods = .{};
    try expectEqual(.menu, b.clickRow(right, 1));
    try r.shows("[docs]|[music]|notes.txt|photo 2.jpg|photo 10.jpg");
    try expectEqual(.menu, b.clickRow(right, 3));
    try r.shows("docs|music|notes.txt|[photo 2.jpg]|photo 10.jpg");
    // A box from the empty room under them.
    const l = b.app.layout();
    _ = b.button(left, true, l.items.right() - 20, l.items.bottom() - 10);
    const to = b.row(1);
    b.move(to[0], to[1]);
    try r.shows("docs|[music]|[notes.txt]|[photo 2.jpg]|[photo 10.jpg]");
    _ = b.button(left, false, to[0], to[1]);
    try at(&r, "");
}

test "the bar moves the window, and twice makes it as large as the screen" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const x = b.app.size[0] * 0.6;
    try expectEqual(.nothing, b.button(left, true, x, 17));
    try expectEqual(.drag, b.app.mouse(&.{ .surface = 1, .x = x + 9, .y = 17, .moved = true }, b.app.now));
    // Only once.
    try expectEqual(.nothing, b.app.mouse(&.{ .surface = 1, .x = x + 19, .y = 17, .moved = true }, b.app.now));
    _ = b.button(left, false, x + 19, 17);
    b.app.now += 1000 * ms;
    try expectEqual(.nothing, b.click(left, x, 17));
    b.app.now += 200 * ms;
    try expectEqual(.maximize, b.click(left, x, 17));
    // A third click is the first of the next two.
    try expectEqual(.nothing, b.click(left, x, 17));
    // A button in the bar is no part of it.
    b.app.now += 1000 * ms;
    const more = draw_mod.find(&b.app, .more).?;
    try expectEqual(.nothing, b.button(left, true, more.x + 9, more.y + 9));
    try expectEqual(.nothing, b.app.mouse(&.{ .surface = 1, .x = more.x + 60, .y = 17, .moved = true }, b.app.now));
}

test "a place has the places beside it, any other folder its own neighbours and a preview" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    try folder(&r, "Downloads");
    try folder(&r, "Downloads/new");
    try findPlaces(&r);
    try expectEqual(.places, b.app.layout().panes);
    b.app.go(try r.at("docs"), .new);
    try expectEqual(.columns, b.app.layout().panes);
    try expectEqualStrings("docs", b.app.here.beside.?.names[0]);
    // To the one beside it, and to the one both are in.
    _ = b.clickOn(.{ .beside = 3 });
    try at(&r, "music");
    b.app.now += 1000 * ms;
    _ = b.clickOn(.{ .beside = 0 });
    try at(&r, "");
    b.app.now += 1000 * ms;
    // By a place, and by another path to the same folder.
    _ = b.clickOn(.{ .go = try r.at("Downloads") });
    try at(&r, "Downloads");
    try expectEqual(.places, b.app.layout().panes);
    try expectEqualStrings("Downloads", b.app.places[b.app.here.place.?].name);
    _ = try fs.ok(linux.symlinkat(try r.at("Downloads"), linux.AT.FDCWD, try r.at("docs/link")));
    b.app.go(try r.at("docs/link"), .new);
    try expectEqual(.places, b.app.layout().panes);
    try expectEqualStrings("Downloads", b.app.places[b.app.here.place.?].name);
    b.app.go(try r.at("docs/link/new"), .new);
    try expectEqual(.columns, b.app.layout().panes);
    for ([_][]const u8{ list.recent_path, list.starred_path, list.trash_path, "/" }) |p| {
        b.app.go(p, .new);
        try expectEqual(.places, b.app.layout().panes);
    }
}

test "F9 hides the side panes, until another folder" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    b.key(.f9, false);
    try expectEqual(.none, b.app.layout().panes);
    try expectEqual(0, b.app.layout().pane.x);
    // Looking at the same folder again changes nothing.
    b.app.reload();
    try expectEqual(.none, b.app.layout().panes);
    b.key(.f9, false);
    try expectEqual(.places, b.app.layout().panes);
    _ = b.clickOn(.panes);
    try expectEqual(.none, b.app.layout().panes);
    b.app.go(try r.at("docs"), .new);
    try expectEqual(.columns, b.app.layout().panes);
    // The places are still in the menu, there and where there are none.
    _ = b.clickOn(.more);
    _ = try choose(b, "Places");
    _ = try choose(b, "Home");
    try at(&r, "");
}

test "a heading sorts, a second click turns it round, and other folders follow" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    try r.file("big.txt", &@as([900]u8, @splat(120)));
    b.app.reload();
    _ = b.clickOn(.{ .sort = .size });
    try expectEqual(list.Sort{ .key = .size }, b.app.here.sort);
    try expectEqualStrings("big.txt", b.app.item(2).name);
    _ = b.clickOn(.{ .sort = .size });
    try expectEqualStrings("big.txt", b.app.item(b.app.here.order.items.len - 1).name);
    try expect(b.app.item(0).folder);
    b.app.go(try r.at("docs"), .new);
    try expectEqual(list.Sort{ .key = .size, .back = true }, b.app.sorted());
    // By the bottom bar too.
    _ = b.clickOn(.sorting);
    _ = try choose(b, "Modified");
    try expectEqual(list.Sort{ .key = .when }, b.app.here.sort);
    // Recent and the trash start with the newest; what is chosen there stays there.
    b.app.here.sort = .{ .key = .name };
    b.app.go(list.trash_path, .new);
    try expectEqual(list.Sort{ .key = .when }, b.app.sorted());
    _ = b.clickOn(.{ .sort = .size });
    try expectEqual(list.Sort{ .key = .size }, b.app.sorted());
    try expectEqual(list.Sort{ .key = .name }, b.app.here.sort);
    b.app.go(r.home, .new);
    try expectEqual(list.Sort{ .key = .name }, b.app.sorted());
}

test "the arrows in a grid, and in a list" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    for (0..9) |i| try r.file(try r.arena.allocator().print("z{d}", .{i}), "");
    b.app.reload();
    b.app.previews = false; // it would make the grid narrower
    b.key(.digit_2, true);
    try expectEqual(.grid, b.app.layout().view);
    const across = b.app.layout().across;
    try expectEqual(5, across);
    b.key(.right, false);
    try expectEqual(0, b.app.here.cursor.?);
    b.key(.right, false);
    try expectEqual(1, b.app.here.cursor.?);
    b.key(.down, false);
    try expectEqual(1 + across, b.app.here.cursor.?);
    b.key(.left, false);
    try expectEqual(across, b.app.here.cursor.?);
    b.key(.up, false);
    try expectEqual(0, b.app.here.cursor.?);
    try at(&r, "");
    b.key(.end, false);
    try expectEqual(13, b.app.here.cursor.?);
    b.key(.down, false);
    try expectEqual(13, b.app.here.cursor.?);
    // A box in the grid takes what it touches.
    const l = b.app.layout();
    const one = l.item(5);
    const gone = l.item(6);
    _ = b.button(left, true, one.x + 20, one.bottom() + 3);
    b.move(gone.x + 20, one.y + 30);
    try expectEqual(2, b.app.picked());
    _ = b.button(left, false, gone.x + 20, one.y + 30);
    b.key(.digit_1, true);
    try expectEqual(.list, b.app.layout().view);
    // In a list: into the folder, and up again.
    b.key(.home, false);
    b.key(.right, false);
    try at(&r, "docs");
    b.key(.left, false);
    try at(&r, "");
    try expectEqualStrings("docs", b.app.looked().?.name);
    b.key(.down, false);
    b.key(.down, false);
    b.key(.right, false); // a file: nothing to go into
    try at(&r, "");
    // Beside the folder above there are only names, but the grid is there again in a place.
    b.key(.digit_2, true);
    b.app.go(try r.at("docs"), .new);
    try expectEqual(.list, b.app.layout().view);
    b.key(.digit_1, true);
    b.app.go(r.home, .new);
    try expectEqual(.grid, b.app.layout().view);
    _ = b.clickOn(.{ .view = .list });
    try expectEqual(.list, b.app.layout().view);
}

test "Space looks closer" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    b.write(" ");
    try expect(!b.app.peek); // nothing picked
    _ = b.clickRow(left, 2);
    const space: zui.input.KeyEvent = .{ .key = .space, .state = .pressed, .text_len = 1, .text_buf = [1]u8{' '} ++ @as(@FieldType(zui.input.KeyEvent, "text_buf"), @splat(0))[1..].* };
    _ = b.app.key(&space, b.app.now);
    try expect(b.app.peek);
    try paint(b);
    // The arrows go on to the next one; nothing under it can be clicked.
    b.key(.right, false);
    try expectEqualStrings("photo 2.jpg", b.app.looked().?.name);
    b.key(.up, false);
    try expectEqualStrings("notes.txt", b.app.looked().?.name);
    try expect(b.app.peek);
    b.move(b.row(0)[0], b.row(0)[1]);
    try expectEqual(null, b.app.hover);
    _ = b.app.key(&space, b.app.now);
    try expect(!b.app.peek);
    _ = b.app.key(&space, b.app.now);
    b.key(.escape, false);
    try expect(!b.app.peek);
    try r.shows("docs|music|[notes.txt]|photo 2.jpg|photo 10.jpg");
    _ = b.app.key(&space, b.app.now);
    _ = b.clickRow(left, 0);
    try expect(!b.app.peek);
    try at(&r, "");
    // Enter opens what is shown.
    _ = b.app.key(&space, b.app.now);
    try expectEqual(.open, b.app.key(&.{ .key = .enter, .state = .pressed }, b.app.now));
    // In a search it is a letter.
    b.write("photo");
    _ = b.app.key(&space, b.app.now);
    try expect(!b.app.peek);
    try expectEqualStrings("photo ", b.app.here.find.text());
}

test "searching by Ctrl+F, by the button and by just typing" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    b.key(.f, true);
    try expect(b.app.seeking());
    b.write("mus");
    try r.shows("[music]");
    b.key(.f, true); // again: what is typed stays
    try r.shows("[music]");
    _ = b.clickOn(.search); // the × in the field
    try expect(!b.app.seeking());
    try r.shows("docs|music|notes.txt|photo 2.jpg|photo 10.jpg");
    _ = b.clickOn(.search);
    try expect(b.app.seeking());
    b.key(.backspace, false); // empty: closed, and not up a folder
    try expect(!b.app.seeking());
    try at(&r, "");
    b.write("no");
    try r.shows("[notes.txt]");
    b.key(.escape, false);
    try expect(!b.app.seeking());
}

test "stars: given, shown, kept when renamed, taken" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    b.app.go(try r.at("docs"), .new);
    _ = b.clickRow(right, 1);
    b.app.fileMenu(&.{}, b.row(1));
    _ = try choose(b, "Star");
    try expect(b.app.extras.isStarred(try r.at("docs/notes.txt")));
    b.app.fileMenu(&.{}, b.row(1));
    try expect(has(b, "Remove star") and !has(b, "Show in folder"));
    b.app.closeMenu();
    b.app.go(r.home, .new);
    b.app.pickName("music");
    b.app.fileMenu(&.{}, b.row(1));
    _ = try choose(b, "Star");
    // Folders and files from everywhere, each with its own path.
    b.app.go(list.starred_path, .new);
    try r.shows("music|notes.txt");
    b.app.pickName("notes.txt");
    const paths = try b.app.pickedPaths(r.arena.allocator());
    try expectEqualStrings(try r.at("docs/notes.txt"), paths[0]);
    // Renamed here: it is the file that is renamed, and it stays starred.
    b.key(.f2, false);
    b.write("letter");
    b.key(.enter, false);
    b.settle();
    try expect(r.has("docs/letter.txt"));
    try r.shows("music|[letter.txt]");
    // Nothing can be put here.
    b.app.bring(b.app.here.listing.path, &.{try r.at("photo 2.jpg")}, true);
    _ = b.app.key(&.{ .key = .n, .state = .pressed, .mods = .{ .ctrl = true, .shift = true } }, b.app.now);
    b.settle();
    try expect(r.has("photo 2.jpg") and b.app.ask == null and b.app.editing == .no and b.app.note_len == 0);
    b.app.mods = .{};
    b.app.can_paste = true;
    try expectEqual(null, draw_mod.find(&b.app, .paste));
    try expectEqual(null, draw_mod.find(&b.app, .folder));
    // To where it is.
    b.app.fileMenu(&.{}, b.row(1));
    _ = try choose(b, "Show in folder");
    try at(&r, "docs");
    try expectEqualStrings("letter.txt", b.app.looked().?.name);
    // Into the starred folder with two clicks, and back to take its star.
    b.app.go(list.starred_path, .new);
    for (0..2) |_| _ = b.clickRow(left, 0);
    try at(&r, "music");
    b.app.go(list.starred_path, .new);
    b.app.pickName("music");
    b.app.fileMenu(&.{}, b.row(0));
    _ = try choose(b, "Remove star");
    try r.shows("letter.txt");
    // Thrown away from here, the file goes.
    b.app.pickName("letter.txt");
    b.key(.delete, false);
    b.settle();
    try expect(!r.has("docs/letter.txt"));
    try r.shows("");
}

test "recent: the newest first, what is gone left out" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    b.fake.recents = &.{
        .{ .path = try r.at("photo 2.jpg"), .when = 1_600_000_000 },
        .{ .path = try r.at("gone.txt"), .when = 1_700_000_000 },
        .{ .path = try r.at("docs/notes.txt"), .when = 1_650_000_000 },
    };
    b.app.go(list.recent_path, .new);
    try r.shows("notes.txt|photo 2.jpg");
    try expectEqual(.columns, blk: {
        b.app.pickName("notes.txt");
        b.app.fileMenu(&.{}, b.row(0));
        _ = try choose(b, "Show in folder");
        break :blk b.app.layout().panes;
    });
    try at(&r, "docs");
}

test "a name is changed where it stands, in every view" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    for ([_][]const u8{ "", "", "docs" }, 0..) |in, n| {
        b.app.go(std.mem.trimEnd(u8, try r.at(in), "/"), .new);
        b.app.here.view = if (n == 1) .grid else .list;
        b.app.reload();
        const name = try r.arena.allocator().print("notes.txt", .{});
        b.app.pickName(name);
        const row = b.app.here.cursor.?;
        b.key(.f2, false);
        const cell = b.app.layout().item(row);
        const f = draw_mod.fieldAt(&b.app, .{ b.row(row)[0], if (n == 1) cell.bottom() - 30 else b.row(row)[1] }) orelse return error.TestUnexpectedResult;
        try expect(f.box.x >= cell.x and f.box.right() <= cell.right() and f.box.y >= cell.y and f.box.bottom() <= cell.bottom());
        // A click in it moves the caret and keeps it open; what is typed goes there.
        b.press(left, f.x + 1, f.box.y + f.box.h / 2);
        try expect(b.app.editing == .name);
        try expectEqual(0, b.app.field.caret);
        b.write("my ");
        try paint(b);
        // A click elsewhere is as good as Enter.
        b.press(left, b.app.layout().items.right() - 20, b.app.layout().items.bottom() - 5);
        b.settle();
        try expect(r.has(try r.arena.allocator().print("{s}/my notes.txt", .{in})));
        b.key(.z, true);
        b.settle();
        try expect(r.has(try r.arena.allocator().print("{s}/notes.txt", .{in})));
    }
    // A new folder is there at once, being named.
    _ = b.clickOn(.folder);
    b.settle();
    try expect(b.app.editing == .name and r.has("docs/New folder"));
    try expectEqualStrings("New folder", b.app.field.text());
}

test "a menu stays in the window, and scrolls where that is too low" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    b.app.pickName("notes.txt");
    for ([_][2]f32{ .{ 958, 600 }, .{ 360, 240 } }) |size| {
        b.app.size = size;
        for ([_][2]f32{ .{ 1, 1 }, .{ size[0] - 1, size[1] - 1 }, .{ size[0] / 2, size[1] / 2 }, .{ 1, size[1] - 1 } }) |p| {
            b.app.fileMenu(&.{ "One program", "Another program with a long name" }, p);
            const box = b.app.menu.?.box;
            try expect(box.x >= 6 and box.y >= 6 and box.right() <= size[0] - 6 and box.bottom() <= size[1] - 6);
            // And the one beside it.
            b.key(.down, false);
            b.key(.down, false);
            b.key(.right, false);
            const side = b.app.menu.?.beside.?.box;
            try expect(side.x >= 6 and side.y >= 6 and side.right() <= size[0] - 6 and side.bottom() <= size[1] - 6);
            try paint(b);
            b.key(.left, false);
        }
    }
    // The last line is reached with the keys, and with the wheel.
    const m = &b.app.menu.?;
    const last = m.lines.len - 1;
    m.hover = null;
    try expect(draw_mod.lineAt(m, last).bottom() > m.box.bottom());
    b.key(.up, false);
    try expectEqual(last, m.hover.?);
    try expect(draw_mod.lineAt(m, last).bottom() <= m.box.bottom() and draw_mod.lineAt(m, last).y >= m.box.y);
    b.key(.down, false);
    try expect(draw_mod.lineAt(m, 0).y >= m.box.y);
    var f: zui.input.Frame = .{ .surface = 1, .x = m.box.x + 30, .y = m.box.y + 30 };
    f.scroll.steps120[1] = 1200;
    _ = b.app.mouse(&f, b.app.now);
    try expect(draw_mod.lineAt(m, last).bottom() <= m.box.bottom());
    try paint(b);
    // A button's menu is under it, or above it at the bottom.
    b.app.size = .{ 958, 600 };
    b.app.closeMenu();
    _ = b.clickOn(.more);
    try expect(b.app.menu.?.box.y > draw_mod.find(&b.app, .more).?.bottom());
    b.app.closeMenu();
    _ = b.clickOn(.sorting);
    try expect(b.app.menu.?.box.bottom() < draw_mod.find(&b.app, .sorting).?.y);
    // The same button closes it.
    _ = b.clickOn(.sorting);
    try expectEqual(null, b.app.menu);
}

test "the bottom bar's buttons" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    try folder(&r, "Documents");
    try findPlaces(&r);
    for ([_]app_mod.Act{ .copy, .rename, .discard, .paste }) |a| try expectEqual(null, draw_mod.find(&b.app, a));
    b.app.can_paste = true;
    try expectEqual(.paste, b.clickOn(.paste));
    b.app.pickName("notes.txt");
    try expectEqual(.copy, b.clickOn(.copy));
    _ = b.clickOn(.rename);
    try expect(b.app.editing == .name);
    b.key(.escape, false);
    // One of the places isn't thrown away with one click; it is with the key.
    b.app.pickName("Documents");
    try expectEqual(null, draw_mod.find(&b.app, .discard));
    b.key(.a, true);
    _ = b.clickOn(.rename);
    try expect(b.app.many != null);
    _ = b.clickOn(.many_close);
    _ = b.clickOn(.discard);
    b.settle();
    try r.shows("");
    // Its question fills the bar: nothing else is there to click.
    b.app.go(list.trash_path, .new);
    _ = b.clickOn(.more);
    _ = try choose(b, "Empty trash");
    try expect(b.app.ask != null and draw_mod.find(&b.app, .sorting) == null);
    _ = b.clickOn(.{ .answer = 1 });
    try expectEqual(null, b.app.ask);
}

test "in a chooser a note has a line of its own, over the buttons" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    for (std.enums.values(@FieldType(app_mod.Choose, "kind"))) |kind| for ([_][2]f32{ .{ 800, 560 }, .{ 655, 460 }, .{ 520, 400 }, .{ 360, 300 } }) |size| {
        if (b.app.choosing) |*c| c.name.deinit(gpa);
        b.app.size = size;
        tests.asks(&r, kind, "a.jpg", &.{.{ .name = "A rather long name for the pictures it takes", .globs = &.{"*"} }});
        b.app.note_len = 0;
        const before = b.app.layout();
        b.app.say("Something went wrong with a very long explanation of what it was", .{}, true);
        const l = b.app.layout();
        try expectEqual(before.foot, l.foot);
        try expect(l.note.h > 0 and l.note.bottom() == l.foot.y and l.items.bottom() == l.note.y);
        try expect(draw_mod.find(&b.app, .undo).?.y < draw_mod.find(&b.app, .accept).?.y);
        try b.apart();
        try paint(b);
    };
    b.app.note_len = 0;
    try expectEqual(.close, b.clickOn(.cancel));
}

test "no button lies on another, whatever is shown, down to the smallest window" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    try folder(&r, "docs/A folder with a name that is a good deal longer than most of them are");
    const deep = try r.at("docs/A folder with a name that is a good deal longer than most of them are");
    b.app.can_paste = true;
    for ([_]f32{ 1400, 958, 801, 800, 700, 655, 560, 520, 440, 360 }) |w| for ([_][]const u8{ r.home, try r.at("docs"), deep, "/usr/share", list.trash_path, list.recent_path }) |path| {
        b.app.size = .{ w, 300 };
        b.app.go(path, .new);
        for (std.enums.values(layout.View)) |v| for (0..6) |state| {
            b.app.here.view = v;
            b.app.note_len = 0;
            b.app.ask = null;
            b.app.here.find.set(gpa, "", 0);
            b.app.here.searching = false;
            b.app.here.alone = state == 1;
            if (state == 2 and b.app.here.order.items.len > 0) b.key(.home, false);
            if (state == 3) b.app.say("photo 2.jpg is in the trash", .{}, true);
            if (state == 4) b.key(.f, true);
            if (state == 5) b.app.ask = .{ .answers = &.{ "Keep both", "Replace", "Cancel" }, .about = .clash };
            try b.apart();
        };
    };
    b.app.ask = null;
}

test "a long path folds up, and the menu has what was left out" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    try folder(&r, "docs/deep/deeper still");
    try folder(&r, "docs/deep/deeper still/and the last one of them");
    b.app.size = .{ 655, 460 };
    b.app.go(try r.at("docs/deep/deeper still/and the last one of them"), .new);
    const fold = draw_mod.find(&b.app, .{ .fold = 3 }) orelse return error.TestUnexpectedResult;
    try expectEqual(null, draw_mod.find(&b.app, .{ .go = try r.at("docs") }));
    b.press(left, fold.x + 5, fold.y + 5);
    // Not the root and not the last ones: those are in the bar.
    try expectEqual(3, b.app.menu.?.lines.len);
    try expect(has(b, "docs") and has(b, "deep") and has(b, "deeper still"));
    _ = try choose(b, "docs");
    try at(&r, "docs");
    // One step up by the path.
    b.app.size = .{ 958, 600 };
    _ = b.clickOn(.{ .go = r.home });
    try at(&r, "");
}

test "a folder's pictures: two or three beside it, a click picks one" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    var red: [300 * 200]u32 = @splat(0xffc04040);
    for ([_][]const u8{ "docs/a.jpg", "docs/b.jpg" }) |f| {
        try r.file(f, "x");
        try b.fake.pictures.put(gpa, fs.baseName(f), .{ .pixels = &red, .width = 300, .height = 200 });
    }
    b.app.go(try r.at("docs"), .new);
    try paint(b);
    try expectEqual(4, b.fake.asked); // two in the list, two beside it
    const i = b.app.here.order.items[2];
    _ = b.clickOn(.{ .pick = i });
    try expectEqualStrings("b.jpg", b.app.looked().?.name);
    try expectEqual(null, draw_mod.find(&b.app, .{ .pick = i }));
    // Never asked for larger than the room there is, on a screen of twice the density either.
    const px = try gpa.alloc(u32, 958 * 600 * 4);
    defer gpa.free(px);
    var canvas: zui.draw.Canvas = .init(px, 958 * 2, 1200, .argb8888, .whole(2));
    b.app.paint(&canvas, b.app.now);
    try expect(b.fake.largest <= @as(u32, @trunc(2 * b.app.layout().info.w)));
    b.app.peek = true;
    b.app.paint(&canvas, b.app.now);
    try expect(b.fake.largest <= 958 * 2);
}

test "a preview fits its column, whatever size its picture comes in" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    try r.file("docs/a.jpg", "x");
    const red = try gpa.alloc(u32, 1000 * 900);
    defer gpa.free(red);
    @memset(red, 0xffff0000);
    for ([_][2]u32{ .{ 1000, 900 }, .{ 256, 40 }, .{ 40, 900 }, .{ 16, 16 }, .{ 240, 240 } }) |s| for ([_]f32{ 958, 655, 360 }) |w| {
        try b.fake.pictures.put(gpa, "a.jpg", .{ .pixels = red.ptr[0 .. s[0] * s[1]], .width = s[0], .height = s[1] });
        b.app.size = .{ w, 600 };
        b.app.go(try r.at("docs"), .new);
        b.app.pickName("a.jpg");
        b.app.now += 1000 * ms;
        const px = try gpa.alloc(u32, @as(usize, @trunc(w)) * 600);
        defer gpa.free(px);
        var canvas: zui.draw.Canvas = .init(px, @trunc(w), 600, .argb8888, .one);
        b.app.paint(&canvas, b.app.now);
        const l = b.app.layout();
        var widest: usize = 0;
        for (72..500) |y| {
            const line = px[y * canvas.width ..][0..canvas.width];
            for (line, 0..) |p, x| if (p == 0xffff0000 and @as(f32, @floatFromInt(x)) >= l.pane.right()) {
                try expect(@as(f32, @floatFromInt(x)) >= l.info.x + 8 and @as(f32, @floatFromInt(x)) < l.info.right() - 7);
                widest = @max(widest, x);
            };
        }
        try expect(widest > 0);
    };
}

test "at rest nothing asks for a frame or wakes the loop" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const second = std.time.ns_per_s;
    b.app.go(try r.at("docs"), .new); // the panes change: that moves for a moment
    try expect(b.app.moving(b.app.now + 50 * ms));
    b.app.pickName("notes.txt");
    b.app.fileMenu(&.{}, .{ 300, 200 });
    try expect(!b.app.moving(b.app.now + second));
    try expectEqual(null, b.app.wake(b.app.now));
    // Told to keep still, nothing moves at all.
    b.app.closeMenu();
    b.app.now += second;
    b.app.look.still = true;
    b.app.go(r.home, .new);
    b.app.fileMenu(&.{}, .{ 300, 200 });
    try expect(!b.app.moving(b.app.now));
    try expectEqual(1, b.app.progress(b.app.menu.?.when, 95 * ms));
    // A note goes by itself, and the loop is told when.
    b.app.say("Hello", .{}, false);
    try expectEqual(b.app.now + 6 * second, b.app.wake(b.app.now).?);
}

test "the places: what there is, in its order, each folder once" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const a = r.arena.allocator();
    for ([_][]const u8{ "Desktop", "Bilder", "Videos", "projects", "disk" }) |f| try folder(&r, f);
    try r.file("user-dirs.dirs", "# x\nXDG_PICTURES_DIR=\"$HOME/Bilder/\"\nXDG_MUSIC_DIR=\"$HOME\"\nXDG_DOCUMENTS_DIR=\"/nowhere/at all\"\n");
    var names: std.ArrayList(u8) = .empty;
    const mounts = [_][:0]const u8{ "/", "/proc", "/boot", try r.at("disk") };
    const all = try places.all(a, r.home, r.home, &mounts, &.{}, &.{}, .empty);
    for (all, 0..) |p, i| {
        if (i > 0) try names.appendSlice(a, if (all[i - 1].group == p.group) ", " else " | ");
        try names.appendSlice(a, p.name);
    }
    // Music is home itself here, and so is left out; the documents are nowhere. Projects is a folder like any other.
    try expectEqualStrings("Home, Recent, Starred | Desktop, Bilder, Videos | Trash | Local Disk", names.items);
    try expectEqual(0, places.find(all, r.home));
    try expectEqual(null, places.find(all, try r.at("disk")));
    try expectEqual(4, places.find(all, try r.at("Desktop/../Bilder")));
    try expectEqual(all.len - 1, places.find(all, "/"));
    // Pinned folders under a line of their own: not those that have a place, none twice, and none that is gone.
    const pins = [_]@import("pinned.zig").Pin{ .{ .path = try r.at("docs"), .name = "Papers" }, .{ .path = try r.at("Desktop"), .name = "Desktop" }, .{ .path = try r.at("docs/../docs"), .name = "docs" }, .{ .path = "/nowhere/at all", .name = "gone" }, .{ .path = try r.at("disk"), .name = "disk" } };
    const with = try places.all(a, r.home, r.home, &.{}, &.{}, &pins, .empty);
    try expectEqual(all.len + 2, with.len);
    try expectEqualStrings("Papers", with[3].name);
    try expectEqualStrings("disk", with[4].name);
    try expect(with[3].group == .pinned and with[4].group == .pinned and with[5].group == .folders);
}

test "a folder is pinned from its line, from inside it, and unpinned at the side" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    b.app.go(r.home, .new);
    b.app.pickName("docs");
    b.app.fileMenu(&.{}, b.row(1));
    _ = try choose(b, "Pin");
    try expect(b.app.extras.isPinned(try r.at("docs")) and b.app.places_old);
    b.app.fileMenu(&.{}, b.row(1));
    try expect(has(b, "Unpin"));
    b.app.closeMenu();
    // Only folders can be.
    b.app.go(try r.at("docs"), .new);
    b.app.pickName("notes.txt");
    b.app.fileMenu(&.{}, b.row(1));
    try expect(!has(b, "Pin") and !has(b, "Unpin"));
    b.app.closeMenu();
    b.app.pickNone();
    b.app.fileMenu(&.{}, .{ 300, 300 });
    try expect(has(b, "Unpin"));
    b.app.closeMenu();
    const all = try places.all(r.arena.allocator(), r.home, r.home, &.{}, &.{}, &.{.{ .path = try r.at("docs"), .name = "docs" }}, .empty);
    b.app.go(r.home, .new);
    b.app.places = all;
    b.app.here.place = places.find(all, b.app.here.listing.path);
    try expect(all[3].group == .pinned);
    const side = draw_mod.find(&b.app, .{ .go = all[3].path }).?;
    _ = b.click(right, side.x + 30, side.y + 10);
    _ = try choose(b, "Unpin");
    try expect(!b.app.extras.isPinned(try r.at("docs")));
    // Home is always near.
    // Home is in the path at the top too.
    var buttons: draw_mod.Buttons = .{};
    const l = b.app.layout();
    draw_mod.buttons(&b.app, &l, &buttons);
    const near = for (buttons.all()) |x| {
        if (x.how == .place and std.mem.eql(u8, x.act.go, all[0].path)) break x.r;
    } else return error.TestUnexpectedResult;
    _ = b.click(right, near.x + 30, near.y + 10);
    try expect(has(b, "Open") and !has(b, "Unpin") and !has(b, "Pin"));
}

test "a bar's corner is never cut by the window's" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const draw = zui.draw;
    const chrome: zui.surface.Chrome = .{};
    b.app.here.view = .grid;
    for ([_][2]f32{ .{ 958, 600 }, .{ 801, 421 }, .{ 800, 560 }, .{ 655, 460 }, .{ 520, 400 }, .{ 360, 300 } }) |size| {
        b.app.size = size;
        b.app.choosing = null;
        const back = draw_mod.find(&b.app, .back).?.inset(layout.plate);
        const more = draw_mod.find(&b.app, .more).?.inset(layout.plate);
        const grid = draw_mod.find(&b.app, .{ .view = .grid }).?;
        b.app.choosing = .{ .kind = .save, .accept = "Save" };
        const accept = draw_mod.find(&b.app, .accept).?;
        const l = b.app.layout();
        const name = draw_mod.fieldAt(&b.app, .{ 20, l.foot.y + l.foot.h / 2 }).?.box;
        const parts = [_]struct { Rect, f32, draw.corner.Corner }{ .{ back, 4, .top_left }, .{ more, 4, .top_right }, .{ grid, 5, .bottom_right }, .{ accept, 5, .bottom_right }, .{ name, 5, .bottom_left } };
        for ([_]draw.Scale{ .one, .{ .per120 = 150 }, .{ .per120 = 180 }, .whole(2) }) |scale| {
            const window = chrome.shapeAt(.{ @trunc(size[0]), @trunc(size[1]) }, scale);
            for (parts, 0..) |p, n| {
                const band = draw.corner.band(window, draw.canvas.Shape.init(p[0].snap(scale), scale.px(p[1]), draw.circle_exponent), p[2]);
                // Along the sides the band is the button's distance from them. Round its corner the
                // window's curve may leave more room, never less.
                const ok = band.least >= @min(band.side_x, band.side_y) - 1e-3;
                if (!ok) std.debug.print("{any} at {d}, part {d}: {any}\n", .{ size, scale.factor(), n, band });
                try expect(ok);
            }
        }
    }
    b.app.choosing = null;
}

/// Where line `words` of the open menu is.
fn lineOf(b: *bench.Bench, words: []const u8) [2]f32 {
    const m = &b.app.menu.?;
    for (m.lines, 0..) |l, i| if (std.mem.eql(u8, l.words, words)) {
        const r = draw_mod.lineAt(m, i);
        return .{ r.x + 20, r.y + r.h / 2 };
    };
    std.debug.panic("no line {s}", .{words});
}
fn besideOf(b: *bench.Bench, n: usize) [2]f32 {
    const r = draw_mod.besideLine(&b.app.menu.?, n);
    return .{ r.x + 20, r.y + r.h / 2 };
}

test "Open with: one line, and a menu of the programs beside it" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    b.app.pickName("notes.txt");
    const names = [_][]const u8{ "First", "Second", "Third" };
    // With one program there is nothing to choose, with none nothing to say.
    b.app.fileMenu(names[0..1], .{ 300, 100 });
    try expect(has(b, "Open with First") and !has(b, "Open with"));
    try expectEqual(app_mod.Want.open_with, try choose(b, "Open with First"));
    b.app.fileMenu(&.{}, .{ 300, 100 });
    try expect(!has(b, "Open with"));

    // It opens when the pointer comes, and a click in it picks.
    b.app.fileMenu(&names, .{ 300, 100 });
    try expect(has(b, "Open with") and !has(b, "Open with First"));
    var p = lineOf(b, "Open with");
    b.move(p[0], p[1]);
    try expectEqual(3, b.app.menu.?.openers.len);
    try expect(b.app.menu.?.beside.?.hover == null);
    // The two stand a little apart; between them the pointer closes nothing, nor does a click.
    const first = b.app.menu.?.box;
    const second = b.app.menu.?.beside.?.box;
    try expectEqual(4, second.x - first.right());
    b.move(first.right() + 2, p[1]);
    b.app.now += 500 * ms;
    try paint(b);
    try expectEqual(app_mod.Want.nothing, b.click(left, first.right() + 2, p[1]));
    try expect(b.app.menu.?.beside != null);
    p = besideOf(b, 1);
    // On its way it crosses another line: the second menu waits.
    const other = lineOf(b, "Copy");
    b.move(other[0], other[1]);
    try expect(b.app.menu.?.beside != null);
    try expect(b.app.wake(b.app.now) != null);
    b.app.now += 100 * ms;
    try paint(b);
    b.move(p[0], p[1]);
    b.app.now += 500 * ms;
    try paint(b);
    try expectEqual(1, b.app.menu.?.beside.?.hover.?);
    try expectEqual(b.app.menu.?.beside.?.line, b.app.menu.?.hover.?);
    try expectEqual(app_mod.Want.open_with, b.click(left, p[0], p[1]));
    try expectEqual(1, b.app.choice);
    try expectEqual(null, b.app.menu);

    // Staying on another line closes it; the first menu is still there.
    b.app.fileMenu(&names, .{ 300, 100 });
    p = lineOf(b, "Open with");
    b.move(p[0], p[1]);
    b.move(other[0], other[1]);
    b.app.now += 300 * ms;
    try paint(b);
    try expect(b.app.menu != null and b.app.menu.?.beside == null);
    // A click on the line opens it too, and a second one leaves it open.
    try expectEqual(app_mod.Want.nothing, b.click(left, p[0], p[1]));
    try expectEqual(app_mod.Want.nothing, b.click(left, p[0], p[1]));
    try expect(b.app.menu.?.beside != null);
    // One outside both closes everything.
    b.press(left, 950, 580);
    try expectEqual(null, b.app.menu);
}

test "Open with, by the keys" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    b.app.pickName("notes.txt");
    b.app.fileMenu(&.{ "First", "Second", "Third" }, .{ 300, 100 });
    b.key(.down, false);
    b.key(.right, false); // "Open" has none
    try expect(b.app.menu.?.beside == null);
    b.key(.down, false);
    b.key(.right, false);
    try expectEqual(0, b.app.menu.?.beside.?.hover.?);
    b.key(.up, false);
    try expectEqual(2, b.app.menu.?.beside.?.hover.?);
    b.key(.down, false);
    b.key(.down, false);
    try expectEqual(1, b.app.menu.?.beside.?.hover.?);
    b.key(.escape, false);
    try expect(b.app.menu != null and b.app.menu.?.beside == null);
    b.key(.enter, false);
    b.key(.down, false);
    b.key(.left, false);
    b.key(.right, false);
    b.key(.down, false);
    const w = b.app.key(&.{ .key = .enter, .state = .pressed }, b.app.now);
    try expectEqual(app_mod.Want.open_with, w);
    try expectEqual(1, b.app.choice);
    try expectEqual(null, b.app.menu);
}

test "a file clicked in a place shows its preview" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const app = &b.app;
    try expect(app.layout().panes == .places and app.layout().info.w == 0);
    b.app.pickName("docs"); // a folder brings none
    try expect(app.layout().info.w == 0);
    _ = b.clickRow(left, 2);
    try expect(app.layout().info.w > 200 and app.layout().panes == .places);
    try expectEqualStrings("notes.txt", app.looked().?.name);
    try paint(b);
    try b.apart();
    // It stays, for a folder as well and for nothing; another folder starts without.
    b.key(.home, false);
    try expect(app.looked().?.folder and app.layout().info.w > 0);
    try paint(b);
    b.press(left, app.layout().pane.right() - 20, app.layout().items.bottom() - 5);
    try expect(app.picked() == 0 and app.layout().info.w > 0);
    try paint(b);
    app.go(list.recent_path, .new);
    try expect(app.layout().info.w == 0);
    app.go(r.home, .new);
    try expect(app.layout().info.w == 0);
    // The arrows bring it too.
    b.key(.end, false);
    try expect(app.layout().info.w > 0);
    // F11 and the ⋯ menu put it away, and it stays away until asked for.
    b.key(.f11, false);
    try expect(app.layout().info.w == 0 and !app.previews);
    _ = b.clickRow(left, 3);
    app.go(r.home, .new);
    _ = b.clickRow(left, 3);
    try expect(app.layout().info.w == 0);
    _ = b.clickOn(.more);
    _ = try choose(b, "Show preview");
    try expect(app.layout().info.w > 0 and app.previews);
    _ = b.clickOn(.more);
    try expect(has(b, "Hide preview"));
    app.closeMenu();
    // A narrow window has no room for it, nor says it has.
    app.size = .{ 640, 500 };
    try expect(app.layout().info.w == 0);
    _ = b.clickOn(.more);
    try expect(!has(b, "Hide preview") and !has(b, "Show preview"));
    app.closeMenu();
    app.size = .{ 958, 600 };
    try expect(app.layout().info.w > 0);
}

test "a double click opens the file it began on, though the preview moves it" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const app = &b.app;
    for (0..60) |i| try r.file(try r.arena.allocator().print("z{d:0>2}", .{i}), "");
    for ([_]layout.View{ .grid, .list }) |view| for ([_]usize{ 4, 9, 33 }) |n| {
        app.go(list.recent_path, .new);
        app.here.view = view;
        app.go(r.home, .new);
        app.now += 1000 * ms;
        const l = app.layout();
        app.scrollTo(l.item(n).y - l.items.y - 200, false);
        const p = b.row(n);
        const y = l.item(n).y - app.top();
        try expectEqual(app_mod.Want.nothing, b.click(left, p[0], p[1]));
        try expect(app.layout().info.w > 0);
        const name = app.item(n).name;
        try expectEqualStrings(name, app.looked().?.name);
        // It is as high as it was, unless the top or the end is nearer.
        if (n == 33) try testing.expectApproxEqAbs(y, app.layout().item(n).y - app.top(), 1);
        app.now += 100 * ms;
        try expectEqual(app_mod.Want.open, b.click(left, p[0], p[1]));
        try expectEqualStrings(name, app.looked().?.name);
        // A third click so soon starts anew.
        app.now += 100 * ms;
        try expectEqual(app_mod.Want.nothing, b.click(left, p[0], p[1]));
        // Later it is just a click on what is there now.
        app.now += 1000 * ms;
        try expectEqual(app_mod.Want.nothing, b.click(left, p[0], p[1]));
    };
}

test "the slider makes the icons larger and smaller" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const app = &b.app;
    // In a place, and in a folder further in, which has its columns.
    for ([_][]const u8{ "", "docs/" }) |dir| for (0..90) |i| try r.file(try r.arena.allocator().print("{s}z{d:0>2}", .{ dir, i }), "");
    app.reload();
    for ([_]zui.input.Key{ .digit_1, .digit_2, .digit_3 }) |view| {
        if (view == .digit_3) app.go(try r.at("docs"), .new) else b.key(view, true);
        try expectEqual(view == .digit_3, app.layout().panes == .columns);
        const grid = app.layout().view == .grid;
        const art = if (grid) &app.art else &app.row_art;
        const other = if (grid) &app.row_art else &app.art;
        app.row_art = layout.usual_row;
        const others = other.*;
        const stops = layout.stopsOf(app.layout().view);
        const s = draw_mod.find(app, .art).?;
        const mid = s.y + s.h / 2;
        const before = app.layout();
        // Held at one end and pulled past the other.
        _ = b.button(left, true, s.x + 1, mid);
        try expectEqual(stops[0], art.*);
        try expect(if (grid) app.layout().across > before.across else app.layout().row < before.row);
        var was = art.*;
        var x = s.x;
        while (x < s.right() + 60) : (x += 3) {
            b.move(x, mid - 40); // it needn't stay on it
            try expect(art.* >= was);
            was = art.*;
            try paint(b);
        }
        try expectEqual(stops[stops.len - 1], art.*);
        try expect(if (grid) app.layout().across < before.across and app.layout().cell[1] > before.cell[1] else app.layout().row > before.row);
        _ = b.button(left, false, s.right() + 60, mid - 40);
        b.move(s.x, mid);
        try expectEqual(was, art.*);
        // The wheel over it goes a stop at a time, and the files stay where they are.
        var f: zui.input.Frame = .{ .surface = 1, .x = s.x + 20, .y = mid };
        f.scroll.steps120[1] = 120;
        _ = app.mouse(&f, app.now);
        try expectEqual(stops[stops.len - 2], art.*);
        f.scroll.steps120[1] = -120;
        for (0..3) |_| _ = app.mouse(&f, app.now);
        try expectEqual(was, art.*);
        // The file looked at stays where it was, whatever the size.
        app.pickName("z60");
        app.show(app.here.cursor.?);
        app.now += 1000 * ms;
        const y = app.layout().item(app.here.cursor.?).y - app.top();
        for ([_]f32{ 2, 30, 50, 70, 94 }) |to| {
            b.press(left, s.x + to, mid);
            app.now += 1000 * ms;
            try testing.expectApproxEqAbs(y, app.layout().item(app.here.cursor.?).y - app.top(), 1);
            try b.apart();
        }
        // The grid and the lists have each their own size.
        try expectEqual(others, other.*);
        // Ctrl with + is still the whole window's.
        was = art.*;
        b.key(.equal, true);
        try expectEqual(was, art.*);
        b.key(.digit_0, true);
    }
}

test "a list's rows are as high as their icons need, and leave the names room" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const app = &b.app;
    try r.file("docs/a", "");
    for ([_][]const u8{ r.home, try r.at("docs") }) |dir| for ([_]f32{ 360, 520, 655, 800, 958, 1500 }) |w| {
        app.go(dir, .new);
        b.key(.home, false);
        app.size = .{ w, 600 };
        app.row_art = layout.usual_row;
        const usual = app.layout();
        try expectEqual(usual.usual_high, usual.row);
        var last: layout.Layout = undefined;
        for (layout.row_stops, 0..) |stop, i| {
            app.row_art = stop;
            const l = app.layout();
            // Only what the files are listed in changes.
            try expectEqual(usual.items, l.items);
            try expectEqual(usual.usual_high, l.usual_high);
            try expectEqual(usual.siblingAt(3), l.siblingAt(3));
            try expect(l.row >= l.icon + 10);
            try expect(l.nameIn(l.item(0)).w >= 90);
            if (i > 0) try expect(l.icon >= last.icon and l.row >= last.row);
            last = l;
            // A name being typed stays inside its row.
            b.key(.f2, false);
            try paint(b);
            b.key(.escape, false);
            // The slider is there wherever there is room for it.
            try expectEqual(w > 655, draw_mod.find(app, .art) != null);
        }
        if (w >= 800) try expectEqual(64, last.icon);
        // Beside a wide preview there is less room for them.
        app.wide = 900;
        app.now += 1000 * ms;
        b.press(left, last.item(0).x + 60, last.item(0).y + 8);
        const l = app.layout();
        try expect(l.icon <= @max(usual.icon, l.items.w * 0.3 + 1));
        app.wide = null;
        app.row_art = layout.usual_row;
        b.key(.home, false);
    };
}

test "the preview's edge is dragged, and goes no further than is good" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const app = &b.app;
    for ([_][]const u8{ "", "docs/" }) |dir| for (0..90) |i| try r.file(try r.arena.allocator().print("{s}z{d:0>2}", .{ dir, i }), "");
    app.reload();
    for (0..3) |n| {
        app.wide = null;
        if (n < 2) b.key(if (n == 0) .digit_1 else .digit_2, true) else app.go(try r.at("docs"), .new);
        app.mods = .{};
        app.show(app.rowNamed("z03").?);
        app.now += 1000 * ms;
        _ = b.clickRow(left, app.rowNamed("z03").?);
        app.now += 1000 * ms;
        const usual = app.layout().info;
        try expect(usual.w > 0);
        app.scrollTo(400, false);
        const picked = app.here.cursor;
        // The files' scroll bar is left of the line, so there it is the bar that is taken.
        b.move(usual.x - 2, 300);
        try expectEqual(.default, app.shape());
        _ = b.button(left, true, usual.x - 2, 300);
        try expect(app.edging == null and app.grab != null);
        _ = b.button(left, false, usual.x - 2, 300);
        app.scrollTo(400, false);
        const first = app.layout().lineAt(app.layout().items.y, app.top()).? * app.layout().across;
        for ([_]f32{ 0, 7 }) |off| {
            const at_ = app.layout().info.x + off;
            b.move(at_, 300);
            try expectEqual(.col_resize, app.shape());
            // Taken hold of, it doesn't jump; then it goes along with the pointer.
            _ = b.button(left, true, at_, 300);
            try expectEqual(at_ - off, app.layout().info.x);
            for ([_]f32{ 0, -40, -80, 25, 60, -9 }) |by| {
                b.move(at_ + by, 200);
                try expectEqual(at_ - off + by, app.layout().info.x);
                try expectEqual(app.size[0], app.layout().info.right());
                try expect(app.hover == null and app.hot == null);
                try expectEqual(.col_resize, app.shape());
                try b.apart();
                try paint(b);
            }
            // As far as it goes, and it is with the pointer again when that comes back.
            b.move(3, 200);
            const l = app.layout();
            try expectEqual(200, l.pane.w);
            // It is the edge that is held, not the place under the pointer.
            b.move(60, 98);
            try expect(app.hover == null and app.hot == null and app.shape() == .col_resize);
            // What is kept is how far it went, not how far the pointer did.
            app.size[0] += 300;
            try expectEqual(l.info.w, app.layout().info.w);
            app.size[0] -= 300;
            b.move(app.size[0] + 50, 200);
            try expectEqual(160, app.layout().info.w);
            b.move(at_ - 30, 200);
            try expectEqual(at_ - off - 30, app.layout().info.x);
            _ = b.button(left, false, at_ - 30, 200);
            b.move(at_ + 90, 200);
            try expectEqual(at_ - off - 30, app.layout().info.x);
            try expect(app.edging == null and app.shape() == .default);
            app.now += 1000 * ms;
        }
        // The files stay where they are, and what is picked stays picked.
        if (n != 1) try expectEqual(first, app.layout().lineAt(app.layout().items.y, app.top()).?);
        try expectEqual(picked, app.here.cursor);
        // In a grid the file looked at does, however many are beside it.
        app.show(app.rowNamed("z60").?);
        app.now += 1000 * ms;
        _ = b.clickRow(left, app.rowNamed("z60").?);
        app.now += 1000 * ms;
        const y = app.layout().item(app.here.cursor.?).y - app.top();
        const held = app.layout().info.x + 2;
        const across = app.layout().across;
        _ = b.button(left, true, held, 300);
        for ([_]f32{ -60, -130, 100 }) |by| {
            b.move(held + by, 300);
            try expectEqual(y, app.layout().item(app.here.cursor.?).y - app.top());
            if (n == 1 and by == -130) try expect(app.layout().across < across);
        }
        b.move(held, 300);
        _ = b.button(left, false, held, 300);
        app.now += 1000 * ms;
        // In a smaller window, too, there is room for both; in a larger one it is as it was made.
        const made = app.layout().info.w;
        app.size[0] = 700;
        try expect(app.layout().pane.w >= 200);
        app.size[0] = 958;
        try expectEqual(made, app.layout().info.w);
        // Two clicks bring back the usual width.
        const edge = app.layout().info.x + 4;
        b.press(left, edge, 300);
        app.now += 100 * ms;
        b.press(left, edge, 300);
        try expectEqual(null, app.wide);
        try expectEqual(usual, app.layout().info);
        // Two that are far apart in time don't, nor does one alone make it another width.
        app.now += 1000 * ms;
        b.press(left, usual.x + 2, 300);
        try expectEqual(null, app.wide);
        app.wide = 300;
        app.now += 1000 * ms;
        b.press(left, app.layout().info.x + 2, 300);
        try expectEqual(300, app.wide);
        app.now += 1000 * ms;
    }
}

test "the preview's edge without a scroll bar, and when the preview goes while it is held" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const app = &b.app;
    try r.file("z", "");
    app.reload();
    _ = b.clickRow(left, app.rowNamed("z").?);
    app.now += 1000 * ms;
    const x = app.layout().info.x;
    // Both sides of the line, 8 pixels in all; not in the bars.
    for ([_]struct { f32, f32, bool }{ .{ -5, 300, false }, .{ -4, 300, true }, .{ 3.9, 300, true }, .{ 4.1, 300, false }, .{ 0, 20, false }, .{ 0, 590, false }, .{ 0, 36, true } }) |c| {
        b.move(x + c[0], c[1]);
        try expectEqual(if (c[2]) .col_resize else zui.input.Shape.default, app.shape());
    }
    // Not while something else is dragged over it.
    _ = b.button(left, true, x - 90, 400);
    b.move(x, 300);
    try expectEqual(.default, app.shape());
    _ = b.button(left, false, x, 300);
    try expectEqual(.col_resize, app.shape());
    _ = b.clickRow(left, app.rowNamed("z").?);
    app.now += 1000 * ms;
    // Not under the large preview or a menu.
    app.peek = true;
    b.move(x, 300);
    try expectEqual(.default, app.shape());
    app.peek = false;
    _ = b.clickOn(.more);
    b.move(x, 300);
    try expectEqual(.default, app.shape());
    b.key(.escape, false);
    _ = b.button(left, true, x, 300);
    b.key(.f11, false);
    try expectEqual(0, app.layout().info.w);
    b.move(x - 50, 300);
    try expect(app.edging == null and app.wide == null);
    _ = b.button(left, false, x - 50, 300);
    b.key(.f11, false);
    // Scrolled to its end, it still is when it gets shorter.
    app.size[1] = 260;
    var l = app.layout();
    app.here.info_top = draw_mod.infoDeepest(app, &l);
    app.now += 1000 * ms;
    _ = b.button(left, true, l.info.x, 150);
    b.move(l.info.x + 50, 150);
    _ = b.button(left, false, l.info.x + 50, 150);
    try expect(app.here.info_top > 0);
    l = app.layout();
    try expectEqual(draw_mod.infoDeepest(app, &l), app.here.info_top);
    app.size[1] = 600;
    app.here.info_top = 0;
    app.wide = null;
    // A grab the compositor takes away ends it.
    app.now += 1000 * ms;
    _ = b.button(left, true, x, 300);
    b.move(x - 50, 300);
    _ = app.mouse(&.{ .surface = 1, .x = x - 60, .y = 300, .cancelled = true }, app.now);
    b.move(x + 40, 300);
    try expect(app.edging == null and app.layout().info.x < x - 40);
}

/// The pointer rests in the middle of the button for `act`.
fn restOn(b: *bench.Bench, act: app_mod.Act) void {
    const r = draw_mod.find(&b.app, act).?;
    b.move(r.x + r.w / 2, r.y + r.h / 2);
}
/// Whether the words beside a button show, some time later.
fn told(b: *bench.Bench, later: u64) !bool {
    b.app.now += later;
    try paint(b);
    return b.app.tip.out;
}

test "words come beside a button once the pointer rests on it" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const app = &b.app;
    app.pickName("notes.txt");
    restOn(b, .copy);
    try expectEqual(app.now + 500 * ms, app.wake(app.now).?);
    try expect(!try told(b, 499 * ms));
    // Moving on the same button is no rest.
    const r_copy = draw_mod.find(app, .copy).?;
    b.move(r_copy.x + 3, r_copy.y + 3);
    try expect(!try told(b, 499 * ms));
    try expect(try told(b, 1 * ms));
    // They fade in, and then there is nothing more to wait for.
    try expect(app.moving(app.now) and app.wake(app.now) == null);
    try expect(try told(b, 100 * ms));
    try expect(!app.moving(app.now) and app.wake(app.now) == null);
    b.move(r_copy.x + 5, r_copy.y + 5);
    try expect(app.tip.out);
    // The next button's come at once, also over a short gap; not after a longer one.
    restOn(b, .rename);
    try expect(try told(b, 0) and !app.moving(app.now));
    b.move(500, 300);
    try expect(!try told(b, 200 * ms));
    restOn(b, .discard);
    try expect(try told(b, 0));
    b.move(500, 300);
    try expect(!try told(b, 301 * ms));
    restOn(b, .discard);
    try expect(!try told(b, 499 * ms));
    try expect(try told(b, 1 * ms));
    // The pointer leaves the window.
    _ = app.mouse(&.{ .left = 1 }, app.now);
    try expect(!try told(b, 2000 * ms));
    // A press, a key or the wheel sends them away, or keeps them from coming; and they stay away
    // until the pointer has been elsewhere.
    for (0..6) |n| {
        const act: app_mod.Act = if (n % 3 == 0) .back else .art;
        restOn(b, act);
        if (n < 3) try expect(try told(b, 500 * ms));
        const p = app.pointer.?;
        switch (n % 3) {
            0 => b.press(left, p[0], p[1]),
            1 => b.key(.left_shift, false),
            else => {
                var f: zui.input.Frame = .{ .surface = 1, .x = p[0], .y = p[1] };
                f.scroll.steps120[1] = 120;
                _ = app.mouse(&f, app.now);
            },
        }
        try expectEqual(null, app.wake(app.now));
        try expect(!try told(b, 0));
        b.move(p[0] + 1, p[1]);
        try expect(!try told(b, 2000 * ms));
        b.move(500, 300);
        app.now += 1000 * ms;
    }
    // Nor do they come after a click that was the first the button heard of the pointer.
    _ = b.clickOn(.back);
    try expect(!try told(b, 2000 * ms));
    b.move(500, 300);
    app.now += 1000 * ms;
    // Nor for a button that comes under a pointer that lies still.
    b.key(.escape, false);
    try expect(draw_mod.find(app, .rename) == null);
    _ = b.button(left, true, r_copy.x + 5, r_copy.y + 5);
    app.pickName("notes.txt");
    var up: zui.input.Frame = .{ .surface = 1, .x = r_copy.x + 5, .y = r_copy.y + 5, .button_count = 1 };
    up.buttons_buf[0] = .{ .code = left, .pressed = false, .serial = 1 };
    _ = app.mouse(&up, app.now);
    try expect(draw_mod.find(app, .rename) != null);
    try expect(!try told(b, 2000 * ms));
    b.move(500, 300);
    app.now += 1000 * ms;
    // None while a button is held, whatever is dragged, nor under a menu.
    restOn(b, .art);
    const s = app.pointer.?;
    _ = b.button(left, true, s[0], s[1]);
    restOn(b, .copy);
    try expect(!try told(b, 2000 * ms));
    _ = b.button(left, false, r_copy.x + 4, r_copy.y + 4);
    try expect(try told(b, 500 * ms));
    b.app.fileMenu(&.{}, .{ 300, 200 });
    restOn(b, .copy);
    try expect(!try told(b, 2000 * ms));
    b.key(.escape, false);
    // Without motion they are there or not.
    app.look.still = true;
    b.move(500, 300);
    app.now += 1000 * ms;
    restOn(b, .copy);
    try expect(try told(b, 500 * ms) and !app.moving(app.now));
}

test "every button that is only a symbol says what it does, near it and inside the window" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const app = &b.app;
    app.can_paste = true;
    var seen: usize = 0;
    for ([_][]const u8{ r.home, try r.at("docs/deep"), list.trash_path, list.recent_path }) |path| for ([_]f32{ 1500, 958, 800, 655, 520, 360, 330 }) |w| for (0..5) |n| {
        app.size = .{ w, 500 };
        app.go(path, .new);
        app.choosing = null;
        switch (n) {
            0 => {},
            1 => b.key(.home, false),
            2 => _ = b.clickOn(.search),
            3 => app.choosing = .{ .kind = .open, .accept = "Open" },
            else => app.here.view = if (app.here.view == .grid) .list else .grid,
        }
        const l = app.layout();
        var all: draw_mod.Buttons = .{};
        draw_mod.buttons(app, &l, &all);
        for (all.all()) |x| {
            // The window's own are the same everywhere, and say nothing.
            if (x.how == .window) continue;
            const says = draw_mod.tipOf(app, &x) orelse {
                // Its own words, or a picture.
                try expect(x.words.len > 0 or x.how == .picture);
                continue;
            };
            try expect(says.words.len > 0 and (x.words.len == 0 or x.how == .crumb));
            seen += 1;
            const box = draw_mod.tipBox(app, &l, x.r, says);
            try expect(box.x >= 0 and box.right() <= w and box.y >= 0 and box.bottom() <= 500);
            // Below in the bar and above at the bottom, never where the pointer is.
            try expect(if (l.bar.contains(x.r.x, x.r.y)) box.y >= x.r.bottom() else box.bottom() <= x.r.y);
        }
    };
    try expect(seen > 500);
    // A menu's line says the same as the button for it.
    app.choosing = null;
    app.size = .{ 958, 600 };
    app.here.view = .list;
    app.go(r.home, .new);
    app.pickName("notes.txt");
    _ = b.clickOn(.more);
    var same: usize = 0;
    for ([_]app_mod.Act{ .panes, .search, .folder, .paste, .copy, .rename, .discard }) |act| for (app.menu.?.lines) |x| if (std.meta.eql(x.act, act)) {
        same += 1;
        try expectEqualStrings(app.said(act).words, x.words);
        try expectEqualStrings(app.said(act).hint, x.hint);
    };
    try expectEqual(7, same);
}

test "details are offered for files and folders, not in the trash or to an app that asks for a file" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const enter: zui.input.KeyEvent = .{ .key = .enter, .state = .pressed, .mods = .{ .alt = true } };
    // With something picked, and for the folder itself.
    for ([_]bool{ true, false }) |picked| {
        for (b.app.here.listing.items) |*i| i.picked = picked;
        b.app.fileMenu(&.{}, .{ 300, 200 });
        try expect(has(b, "Details"));
        try expectEqual(.details, try choose(b, "Details"));
        try expectEqual(.details, b.app.key(&enter, b.app.now));
    }
    b.app.choosing = .{ .kind = .open, .accept = "Open" };
    b.app.fileMenu(&.{}, .{ 300, 200 });
    try expect(!has(b, "Details"));
    b.app.closeMenu();
    try expectEqual(.nothing, b.app.key(&enter, b.app.now));
    b.app.choosing = null;
    // A list of files from everywhere is no folder.
    for ([_][]const u8{ list.trash_path, list.recent_path }) |p| {
        b.app.go(p, .new);
        try expectEqual(.nothing, b.app.key(&enter, b.app.now));
    }
    // Nor for what is in the trash, picked or not.
    b.app.go(r.home, .new);
    b.app.pickName("notes.txt");
    b.key(.delete, false);
    b.settle();
    b.app.go(list.trash_path, .new);
    try expectEqual(1, b.app.here.listing.items.len);
    for ([_]bool{ false, true }) |picked| {
        b.app.here.listing.items[0].picked = picked;
        b.app.fileMenu(&.{}, .{ 300, 200 });
        try expect(!has(b, "Details"));
        b.app.closeMenu();
        try expectEqual(.nothing, b.app.key(&enter, b.app.now));
    }
}

test "at the side nothing lies behind what is read" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const app = &r.b.app;
    try findPlaces(&r);
    app.size = .{ 958, 900 };
    for ([_]bool{ true, false }) |dark| {
        app.look.dark = dark;
        var shown: zui.draw.List = .init(gpa);
        defer shown.deinit();
        try app.record(&shown, .one, app.now);
        const l = app.layout();
        for (shown.commands.items) |*c| switch (c.*) {
            .image => |*one| try expect(one.rect.x >= l.side.right() or one.rect.y < l.side.y or one.rect.w <= 32),
            else => {},
        };
    }
}

test "memory that runs out while a folder is read leaves rows that are there" {
    const Way = enum { again, into, hide };
    for ([_]Way{ .again, .into, .hide }) |way| {
        var fail: usize = 0;
        while (true) : (fail += 1) {
            var r: Room = undefined;
            try r.init();
            defer r.deinit();
            const app = &r.b.app;
            // With hidden files shown first, the last row's number is one too high once they go.
            if (way == .hide) r.b.key(.h, true);
            app.pickName("photo 10.jpg");
            try expectEqual(app.here.order.items.len - 1, app.here.cursor.?);
            // The folder gets shorter than the row the keyboard is at.
            for ([_][]const u8{ "notes.txt", "photo 2.jpg", "photo 10.jpg" }) |n| _ = try fs.ok(linux.unlinkat(linux.AT.FDCWD, try r.at(n), 0));
            var failing: testing.FailingAllocator = .init(gpa, .{ .fail_index = fail });
            app.gpa = failing.allocator();
            switch (way) {
                .again => app.reload(),
                .into => app.go(try r.at("music"), .new),
                .hide => r.b.key(.h, true),
            }
            app.gpa = gpa;
            for (app.here.order.items) |i| try expect(i < app.here.listing.items.len);
            if (app.here.cursor) |c| try expect(c < app.here.order.items.len);
            try paint(&r.b);
            if (!failing.has_induced_failure) break;
        }
        // Hiding needs no memory at all.
        try expect(way == .hide or fail > 3);
    }
}

test "a window in which no folder at all could be opened is drawn empty" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const app = &r.b.app;
    app.here.listing.deinit();
    app.here.listing = .{ .arena = .init(gpa), .path = "" };
    app.here.order.clearRetainingCapacity();
    app.here.place = null;
    app.here.cursor = null;
    for ([_][2]f32{ .{ 660, 460 }, .{ 360, 300 }, .{ 1200, 800 } }) |size| {
        app.size = size;
        try paint(&r.b);
    }
    app.reload();
    try paint(&r.b);
}

test "the trash is emptied for good, the way a person does it" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    try folder(&r, "Letters");
    try folder(&r, "Letters/2025");
    b.app.go(try r.at(""), .new);
    b.settle();
    b.key(.a, true);
    b.key(.delete, false);
    b.settle();
    b.app.go(list.trash_path, .new);
    b.settle();
    const had = b.app.here.listing.items.len;
    try expect(had >= 2);
    try paint(b);
    // The right button, on nothing.
    const l = b.app.layout();
    const spot: [2]f32 = .{ l.items.right() - 12, l.items.bottom() - 12 };
    try expectEqual(.menu, b.click(right, spot[0], spot[1]));
    b.app.fileMenu(&.{}, spot);
    _ = try choose(b, "Empty trash");
    try paint(b);
    // The question lies over the window: a click beside it does nothing, and Escape is a no.
    try expect(b.app.covered());
    _ = b.click(left, l.items.x + 40, l.items.y + 10);
    try expect(b.app.ask != null);
    b.key(.escape, false);
    try expect(b.app.ask == null and b.app.here.listing.items.len == had);
    // The same by the button that lies over the files at their lower right, and goes with the last thing. The files can be
    // scrolled out from under it.
    const size_was = b.app.size;
    const view_was = b.app.here.view;
    for ([_][2]f32{ .{ 360, 300 }, .{ 958, 600 } }) |size| for ([_]@TypeOf(b.app.here.view){ .grid, .list }) |view| {
        b.app.size = size;
        b.app.here.view = view;
        const now = b.app.layout();
        const lies = draw_mod.find(&b.app, .empty).?;
        try expect(lies.right() < now.items.right() and lies.bottom() < now.items.bottom() and lies.x > now.items.x);
        const n = b.app.here.order.items.len;
        const last = now.item(n - 1);
        try expect(last.bottom() - now.deepest(n) <= lies.y or now.deepest(n) == 0 and last.bottom() <= now.items.bottom());
        try paint(b);
    };
    b.app.size = size_was;
    b.app.here.view = view_was;
    try paint(b);
    _ = b.clickOn(.empty);
    _ = b.clickOn(.{ .answer = 0 });
    b.settle();
    try expectEqual(0, b.app.here.listing.items.len);
    try expectEqual(null, draw_mod.find(&b.app, .empty));
    // It is gone from the disk, not only from the window.
    var dir = try std.Io.Dir.openDirAbsolute(testing.io, b.app.trash.home, .{ .iterate = true });
    defer dir.close(testing.io);
    for ([_][]const u8{ "files", "info" }) |name| {
        var sub = try dir.openDir(testing.io, name, .{ .iterate = true });
        defer sub.close(testing.io);
        var all = sub.iterate();
        try expect(try all.next(testing.io) == null);
    }
}

test "only what is new is drawn: a row under the pointer, and what a scroll brings in" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    var name: [40]u8 = undefined;
    for (0..200) |i| try r.file(try std.fmt.bufPrint(&name, "music/file {d:0>3}.txt", .{i}), "x");
    b.app.size = .{ 958, 600 };
    for ([_]u32{ 120, 150, 180, 240 }) |per120| for ([_]layout.View{ .list, .grid }) |view| {
        const scale: zui.draw.Scale = .{ .per120 = per120 };
        var screen: bench.Screen = .init(gpa);
        defer screen.deinit();
        b.app.go(try r.at("music"), .new);
        b.app.here.view = view;
        b.app.now += 1000 * ms;
        const whole = try screen.show(&b.app, scale);
        try expectEqual(screen.px.len, whole);
        // Nothing happened.
        try expectEqual(0, try screen.show(&b.app, scale));
        const p = b.row(3);
        b.move(p[0], p[1]);
        try expect(try screen.show(&b.app, scale) < whole / 15);
        try screen.check(&b.app, scale);
        var most: u64 = 0;
        for (0..12) |i| {
            b.app.here.target += @as(f32, if (i < 8) 11 else -7);
            b.app.here.scroll.jump(b.app.here.target);
            most = @max(most, try screen.show(&b.app, scale));
            try screen.check(&b.app, scale);
        }
        if (most > whole / 5) {
            std.debug.print("{t} at {d}: a scroll draws {d} of {d} pixels\n", .{ view, per120, most, whole });
            return error.DrawsTooMuch;
        }
    };
}

test "the light of the transfers, painted in the same place each time, is drawn again when it changes" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const h = try gpa.create(@import("jobs.zig").Worker.Held);
    var paths = [_][]const u8{ "one.iso", "/there/one.iso" };
    var disks = [_]u64{1};
    h.* = .{ .id = 1, .arena = .init(gpa), .job = .{ .copy = .{ .from = &.{}, .to = "/there" } }, .paths = &paths, .reads = 1, .disks = &disks, .since = 1 };
    h.progress.total.raw = 1 << 40;
    try b.worker.held.append(gpa, h);
    defer {
        _ = b.worker.held.pop();
        h.arena.deinit();
        gpa.destroy(h);
    }
    b.app.transfers.open = true;
    var screen: bench.Screen = .init(gpa);
    defer screen.deinit();
    for (0..30) |i| {
        b.app.now += 500 * ms;
        h.progress.done.raw += 1_000_000 * (3 + i % 7);
        const drawn = try screen.show(&b.app, .one);
        try screen.check(&b.app, .one);
        // The curve moved, and the rest of the window stayed.
        if (i > 3) try expect(drawn > 300 * 40 and drawn < screen.px.len / 4);
    }
    try expect(b.app.transfers.known > 0);
}
