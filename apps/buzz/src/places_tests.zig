//! Own places at the side: folders are dragged there, put in order, and the desktop's own can be hidden.

const std = @import("std");
const app_mod = @import("app.zig");
const bench = @import("bench.zig");
const drag = @import("drag_tests.zig");
const draw_mod = @import("draw.zig");
const fs = @import("shared").fs;
const places = @import("places.zig");
const tests = @import("app_tests.zig");

const Room = tests.Room;
const linux = std.os.linux;
const testing = std.testing;
const expect = testing.expect;
const expectEqual = testing.expectEqual;
const left = 0x110;
const right = 0x111;
const ms = std.time.ns_per_ms;

fn start(r: *Room) !void {
    try r.init();
    for ([_][]const u8{ "Desktop", "Videos" }) |n| _ = try fs.ok(linux.mkdirat(linux.AT.FDCWD, try r.at(n), 0o755));
    try find(r);
}
/// Reads the places again, as the window does when they have changed.
fn find(r: *Room) !void {
    const a = r.b.arena.allocator();
    const app = &r.b.app;
    app.places = try places.all(a, r.home, r.home, &.{}, &.{}, app.extras.pinned(a), app.hidden_places);
    app.known = try places.all(a, r.home, r.home, &.{}, &.{}, &.{}, .empty);
    app.places_old = false;
    app.reload();
}
fn side(r: *Room, want: []const u8) !void {
    try find(r);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    const all = r.b.app.places;
    for (all, 0..) |p, i| {
        if (i > 0) try out.appendSlice(testing.allocator, if (all[i - 1].group == p.group) " " else "|");
        try out.appendSlice(testing.allocator, p.name);
    }
    try testing.expectEqualStrings(want, out.items);
}
fn at(r: *Room, name: []const u8) draw_mod.Button {
    var b: draw_mod.Buttons = .{};
    const l = r.b.app.layout();
    draw_mod.buttons(&r.b.app, &l, &b);
    for (b.all()) |x| if (x.how == .place and std.mem.eql(u8, x.words, name)) return x;
    std.debug.panic("no {s} at the side", .{name});
}
/// Takes the pinned place `name` and lets it go at `y`.
fn carry(r: *Room, name: []const u8, y: f32) !void {
    const b = &r.b;
    const from = at(r, name).r;
    b.app.now += 1000 * ms;
    _ = b.button(left, true, from.x + 30, from.y + 15);
    b.move(from.x + 34, y);
    try drag.paint(b);
    _ = b.button(left, false, from.x + 34, y);
}

test "own places: a folder let go between two places is pinned there, and on one it goes into it" {
    var r: Room = undefined;
    try start(&r);
    defer r.deinit();
    const b = &r.b;
    try side(&r, "Home Recent Starred|Desktop Videos|Trash|Local Disk");
    // There is no pinned one yet: the first goes under the line below Starred.
    const starred = at(&r, "Starred").r;
    try drag.take(b, "docs");
    try drag.over(b, .{ starred.x + 40, starred.bottom() + 6 });
    try drag.lit(b, .pin);
    drag.drop(b);
    try side(&r, "Home Recent Starred|docs|Desktop Videos|Trash|Local Disk");
    // Over the line it goes before, under it after.
    try drag.take(b, "music");
    try drag.over(b, .{ starred.x + 40, at(&r, "docs").r.y + 2 });
    try drag.lit(b, .pin);
    drag.drop(b);
    try side(&r, "Home Recent Starred|music docs|Desktop Videos|Trash|Local Disk");
    // In the middle of one it goes into that folder.
    try drag.take(b, "docs");
    try drag.over(b, .{ starred.x + 40, at(&r, "music").r.y + 18 });
    try drag.lit(b, .move);
    b.app.letGo();
    // A file can't be pinned, and a folder that has a place needs no second one.
    for ([_][]const u8{ "notes.txt", "Videos" }) |n| {
        try drag.take(b, n);
        try drag.over(b, .{ starred.x + 40, at(&r, "docs").r.bottom() });
        try expect(b.app.drag.?.over == null or b.app.drag.?.over.?.at != .pin);
        b.app.letGo();
    }
    try side(&r, "Home Recent Starred|music docs|Desktop Videos|Trash|Local Disk");
}

test "own places: a pinned one opens with a click, and is carried to another place in the row" {
    var r: Room = undefined;
    try start(&r);
    defer r.deinit();
    const b = &r.b;
    for ([_][]const u8{ "docs", "music" }) |n| b.app.extras.pin(try r.at(n), true);
    try side(&r, "Home Recent Starred|docs music|Desktop Videos|Trash|Local Disk");
    const docs = at(&r, "docs").r;
    _ = b.button(left, true, docs.x + 30, docs.y + 15);
    // Not before the button comes up: it may be carried away.
    try testing.expectEqualStrings(r.home, b.app.here.listing.path);
    _ = b.button(left, false, docs.x + 30, docs.y + 15);
    try testing.expectEqualStrings(try r.at("docs"), b.app.here.listing.path);
    try carry(&r, "docs", at(&r, "music").r.bottom());
    try side(&r, "Home Recent Starred|music docs|Desktop Videos|Trash|Local Disk");
    try carry(&r, "docs", at(&r, "music").r.y);
    try side(&r, "Home Recent Starred|docs music|Desktop Videos|Trash|Local Disk");
    // Let go somewhere else, or given up with Escape, it stays where it was, and opens nothing.
    b.app.go(r.home, .new);
    try carry(&r, "music", b.app.size[1] - 60);
    try side(&r, "Home Recent Starred|docs music|Desktop Videos|Trash|Local Disk");
    const music = at(&r, "music").r;
    _ = b.button(left, true, music.x + 30, music.y + 15);
    b.move(music.x + 30, docs.y);
    b.key(.escape, false);
    _ = b.button(left, false, music.x + 30, docs.y);
    try side(&r, "Home Recent Starred|docs music|Desktop Videos|Trash|Local Disk");
    try testing.expectEqualStrings(r.home, b.app.here.listing.path);
}

fn choose(r: *Room, words: []const u8) !void {
    const b = &r.b;
    for (b.app.menu.?.lines, 0..) |l, n| if (std.mem.eql(u8, l.words, words)) {
        const m = draw_mod.lineAt(&b.app.menu.?, n);
        _ = b.click(left, m.x + 20, m.y + 10);
        return;
    };
    return error.NoSuchLine;
}

test "own places: what isn't wanted is hidden, stays what it is, and comes back" {
    var r: Room = undefined;
    try start(&r);
    defer r.deinit();
    const b = &r.b;
    for ([_][]const u8{ "Videos", "Recent" }) |n| {
        const p = at(&r, n).r;
        b.app.now += 1000 * ms;
        _ = b.click(right, p.x + 30, p.y + 10);
        try choose(&r, "Hide");
        try expect(b.app.places_old);
        try find(&r);
    }
    try side(&r, "Home Starred|Desktop|Trash|Local Disk");
    // One click must not throw it away, hidden or not.
    b.app.pickName("Videos");
    try expectEqual(null, draw_mod.find(&b.app, .discard));
    // Home can't be hidden.
    const home = at(&r, "Home").r;
    _ = b.click(right, home.x + 30, home.y + 10);
    try testing.expectError(error.NoSuchLine, choose(&r, "Hide"));
    b.app.closeMenu();
    // The empty part of the side brings them back.
    b.app.now += 1000 * ms;
    _ = b.click(right, home.x + 30, at(&r, "Trash").r.bottom() + 15);
    try choose(&r, "Show hidden places");
    try side(&r, "Home Recent Starred|Desktop Videos|Trash|Local Disk");
}
