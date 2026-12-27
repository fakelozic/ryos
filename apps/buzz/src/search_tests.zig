//! What is typed is found in the folders below as well.

const std = @import("std");
const bench = @import("bench.zig");
const drag = @import("drag_tests.zig");
const draw_mod = @import("draw.zig");
const fs = @import("shared").fs;
const sys = @import("zui").os.sys;
const tests = @import("app_tests.zig");

const Room = tests.Room;
const linux = std.os.linux;
const testing = std.testing;
const expect = testing.expect;
const expectEqual = testing.expectEqual;
const expectEqualStrings = testing.expectEqualStrings;

/// Waits until the search is over, as the window's loop does.
fn finish(b: *bench.Bench) !void {
    for (0..5000) |_| {
        b.app.hear();
        if (b.app.looking() != .on) return b.app.hear();
        sys.sleepNs(std.time.ns_per_ms);
    }
    return error.TooSlow;
}
fn start(r: *Room) !void {
    try r.init();
    for ([_][]const u8{ "mint", "docs/deep/more" }) |d| _ = try fs.ok(linux.mkdirat(linux.AT.FDCWD, try r.at(d), 0o755));
    for ([_][]const u8{ "mint/linux.iso", "docs/deep/more/old.iso", "mint/visor.txt", "music/song.flac" }) |f| try r.file(f, f);
    r.b.app.reload();
}

test "search: a file in a folder below is found by its ending, with the folder it is in" {
    var r: Room = undefined;
    try start(&r);
    defer r.deinit();
    const b = &r.b;
    b.write(".iso");
    // Nothing of it is in this folder, and it says that it goes on.
    try r.shows("");
    try expectEqual(.on, b.app.looking());
    try drag.paint(b);
    try finish(b);
    try r.shows("[linux.iso]|old.iso");
    try expectEqualStrings("mint", b.app.item(0).under);
    try expectEqualStrings("docs/deep/more", b.app.item(1).under);
    for ([_]@TypeOf(b.app.here.view){ .list, .grid }) |v| {
        b.app.here.view = v;
        try drag.paint(b);
        try b.apart();
    }
    b.app.here.view = .list;
    // Read again they stay, and what has gone goes.
    b.app.pickName("old.iso");
    b.app.reload();
    try r.shows("linux.iso|[old.iso]");
    _ = linux.unlink(try r.at("mint/linux.iso"));
    b.app.reload();
    try r.shows("[old.iso]");
    // Put away, only the folder's own are left.
    b.key(.escape, false);
    try r.shows("docs|mint|music|notes.txt|photo 2.jpg|photo 10.jpg");
    try expectEqual(null, b.app.here.search);
}

test "search: this folder's own come first, and nothing already shown moves" {
    var r: Room = undefined;
    try start(&r);
    defer r.deinit();
    const b = &r.b;
    try r.file("music/a note.txt", "");
    b.write("note");
    try r.shows("[notes.txt]");
    try finish(b);
    try expectEqualStrings("notes.txt", b.app.item(0).name);
    try expect(b.app.item(0).under.len == 0 and b.app.item(0).picked);
    try expectEqual(3, b.app.here.order.items.len);
    // More letters: only what fits both.
    b.write("s");
    try finish(b);
    try r.shows("[notes.txt]|notes.txt");
    // Their paths are their own.
    _ = b.clickRow(0x110, 1);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try expectEqualStrings(try r.at("docs/notes.txt"), (try b.app.pickedPaths(arena.allocator()))[0]);
}

test "search: only one kind of files, in all folders" {
    var r: Room = undefined;
    try start(&r);
    defer r.deinit();
    const b = &r.b;
    b.key(.f, true);
    _ = b.clickOn(.kinds);
    try drag.paint(b);
    const m = &b.app.menu.?;
    const at = for (m.lines, 0..) |l, i| {
        if (std.mem.eql(u8, l.words, "Music")) break draw_mod.lineAt(m, i);
    } else return error.NoLine;
    b.press(0x110, at.x + 20, at.y + 10);
    try finish(b);
    try r.shows("song.flac");
    _ = b.app.act(.{ .kind = .pictures });
    try finish(b);
    try r.shows("photo 2.jpg|photo 10.jpg");
    b.write("10");
    try finish(b);
    try r.shows("[photo 10.jpg]");
    // Another folder: any kind again.
    b.app.go(try r.at("mint"), .new);
    try r.shows("linux.iso|visor.txt");
    for ([_][2]f32{ .{ 958, 600 }, .{ 656, 400 }, .{ 360, 300 } }) |size| {
        b.app.sized(size);
        b.key(.f, true);
        try b.apart();
        try drag.paint(b);
        b.key(.escape, false);
    }
}

test "search: what was found and moved by us is still found, where it is" {
    var r: Room = undefined;
    try start(&r);
    defer r.deinit();
    const b = &r.b;
    b.write("linux");
    try finish(b);
    b.app.pickName("linux.iso");
    b.app.do(.{ .rename = .{ .path = try r.at("mint/linux.iso"), .name = "linux 22.iso" } });
    b.settle();
    try r.shows("[linux 22.iso]");
    try expectEqualStrings("mint", b.app.item(0).under);
    b.key(.z, true);
    b.settle();
    try r.shows("[linux.iso]");
}

test "search: tabs and two folders each have their own" {
    var r: Room = undefined;
    try start(&r);
    defer r.deinit();
    const b = &r.b;
    _ = b.app.act(.split);
    b.write("visor");
    b.app.turn();
    b.write("song");
    b.app.openTab(try r.at("docs"), true);
    b.write("old");
    try finish(b);
    b.app.showTab(0);
    try finish(b);
    try r.shows("[song.flac]");
    b.app.turn();
    try finish(b);
    try r.shows("[visor.txt]");
    // Closed while it still looks.
    b.app.openTab(r.home, true);
    b.write("x");
    _ = b.app.act(.{ .close_tab = b.app.tab });
}
