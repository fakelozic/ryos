//! Files dragged with the mouse: where they go, and above all where they don't.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const bench = @import("bench.zig");
const drag_mod = @import("drag.zig");
const draw_mod = @import("draw.zig");
const fs = @import("shared").fs;
const layout_mod = @import("layout.zig");
const list = @import("list.zig");
const places = @import("places.zig");
const tests = @import("app_tests.zig");

const Room = tests.Room;
const linux = std.os.linux;
const testing = std.testing;
const expect = testing.expect;
const expectEqual = testing.expectEqual;
const expectEqualStrings = testing.expectEqualStrings;
const gpa = testing.allocator;
const ms = std.time.ns_per_ms;
const left = 0x110;

fn folder(r: *Room, name: []const u8) !void {
    _ = try fs.ok(linux.mkdirat(linux.AT.FDCWD, try r.at(name), 0o755));
}
fn mode(r: *Room, name: []const u8, m: u32) !void {
    _ = try fs.ok(linux.fchmodat(linux.AT.FDCWD, try r.at(name), m));
}
fn findPlaces(r: *Room) !void {
    r.b.app.places = try places.all(r.b.arena.allocator(), r.home, r.home, &.{}, &.{}, &.{}, .empty);
    r.b.app.reload();
}
pub fn paint(b: *bench.Bench) !void {
    const w: usize = @trunc(b.app.size[0]);
    const h: usize = @trunc(b.app.size[1]);
    const px = try gpa.alloc(u32, w * h);
    defer gpa.free(px);
    var canvas: zui.draw.Canvas = .init(px, w, h, .argb8888, .one);
    b.app.paint(&canvas, b.app.now);
}
pub fn named(b: *bench.Bench, name: []const u8) [2]f32 {
    return b.row(b.app.rowNamed(name) orelse std.debug.panic("no {s}", .{name}));
}
fn button(b: *bench.Bench, act: app_mod.Act) [2]f32 {
    const r = draw_mod.find(&b.app, act) orelse std.debug.panic("no button for {any}", .{act});
    return .{ r.x + r.w / 2, r.y + r.h / 2 };
}
/// Presses on `name`, and takes it a little way off.
pub fn take(b: *bench.Bench, name: []const u8) !void {
    const p = named(b, name);
    b.app.mods = .{};
    b.app.now += 1000 * ms;
    _ = b.button(left, true, p[0], p[1]);
    b.app.now += 150 * ms;
    b.move(p[0] + 9, p[1]);
    try expect(b.app.drag != null);
}
/// Moves what is held to `to`, and shows it there.
pub fn over(b: *bench.Bench, to: [2]f32) !void {
    b.app.now += 200 * ms;
    b.move(to[0], to[1]);
    try paint(b);
    b.app.now += drag_mod.seen_ns;
}
pub fn drop(b: *bench.Bench) void {
    const p = b.app.pointer.?;
    expectEqual(.nothing, b.button(left, false, p[0], p[1])) catch unreachable;
    expect(b.app.drag == null and b.app.held == null) catch unreachable;
    b.settle();
}
pub fn lit(b: *bench.Bench, want: ?drag_mod.Kind) !void {
    try expectEqual(want, if (b.app.drag.?.over) |o| o.lit else null);
}
pub fn note(b: *bench.Bench, want: []const u8) !void {
    try expectEqualStrings(want, b.app.note[0..b.app.note_len]);
}

test "drag: a file goes into the folder that lit up, says so, and comes back" {
    for ([_]layout_mod.View{ .list, .grid }) |view| {
        var r: Room = undefined;
        try r.init();
        defer r.deinit();
        const b = &r.b;
        b.app.here.view = view;
        try take(b, "notes.txt");
        try over(b, named(b, "music"));
        try lit(b, .move);
        try expectEqual(.grabbing, b.app.shape());
        drop(b);
        try expect(r.has("music/notes.txt") and !r.has("notes.txt"));
        try note(b, "Moved notes.txt to music");
        try expect(b.app.note_undo);
        try r.shows("docs|music|photo 2.jpg|photo 10.jpg");
        b.key(.z, true);
        b.settle();
        try expect(!r.has("music/notes.txt") and r.has("notes.txt"));
        // With Ctrl it stays here as well.
        try take(b, "notes.txt");
        try over(b, named(b, "music"));
        b.app.mods = .{ .ctrl = true };
        try paint(b);
        b.app.now += 100 * ms;
        try lit(b, .copy);
        try expectEqual(.grabbing, b.app.shape());
        drop(b);
        b.app.mods = .{};
        try expect(r.has("music/notes.txt") and r.has("notes.txt"));
        try note(b, "Copied notes.txt to music");
    }
}

test "drag: nothing goes where nothing was lit" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const size = b.app.size;
    const home: app_mod.Act = .{ .go = r.home };
    const all = "docs|music|[notes.txt]|photo 2.jpg|photo 10.jpg";
    // On itself, on a file, on empty room, on the bars, on this very folder, outside.
    for ([_][2]f32{ named(b, "notes.txt"), named(b, "photo 2.jpg"), .{ 500, size[1] - 60 }, .{ 700, 10 }, button(b, .more), button(b, home), .{ -40, 100 }, .{ 300, size[1] + 50 }, .{ size[0], 100 } }) |p| {
        try take(b, "notes.txt");
        try over(b, p);
        try lit(b, null);
        try expectEqual(.grabbing, b.app.shape());
        drop(b);
        try r.shows(all);
        try expectEqual(0, b.app.undo.items.len);
    }
    // Over a folder, but let go before that was drawn; and drawn on one, let go on the next.
    try take(b, "notes.txt");
    const p = named(b, "music");
    b.move(p[0], p[1]);
    drop(b);
    try r.shows(all);
    try take(b, "notes.txt");
    try over(b, named(b, "music"));
    const q = named(b, "docs");
    _ = b.button(left, false, q[0], q[1]);
    b.settle();
    try r.shows(all);
    // The hand slips to the next folder just before; or Ctrl comes up just before.
    for (0..2) |n| {
        try take(b, "notes.txt");
        if (n == 1) b.app.mods = .{ .ctrl = true };
        try over(b, named(b, "music"));
        if (n == 1) b.app.mods = .{} else b.move(q[0], q[1]);
        try paint(b);
        try lit(b, .move);
        b.app.now += drag_mod.seen_ns - 1;
        drop(b);
        try r.shows(all);
    }
    try expect(b.app.undo.items.len == 0 and b.app.ask == null and b.app.note_len == 0);
    // Ctrl let go after the last picture: what was drawn is done.
    try take(b, "notes.txt");
    b.app.mods = .{ .ctrl = true };
    try over(b, named(b, "music"));
    b.app.mods = .{};
    drop(b);
    try expect(r.has("notes.txt") and r.has("music/notes.txt"));
}

test "drag: a shaky click is a click" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const p = named(b, "notes.txt");
    // 8 pixels in any time; any way in a short one.
    for ([_]struct { f32, u64 }{ .{ 8, 900 }, .{ 100, 119 } }) |c| {
        b.app.now += 1000 * ms;
        _ = b.button(left, true, p[0], p[1]);
        b.app.now += c[1] * ms;
        b.move(p[0] + c[0], p[1]);
        try expect(b.app.drag == null);
        _ = b.button(left, false, p[0] + c[0], p[1]);
        try r.shows("docs|music|[notes.txt]|photo 2.jpg|photo 10.jpg");
    }
    b.app.now += 1000 * ms;
    _ = b.button(left, true, p[0], p[1]);
    b.app.now += drag_mod.least_ns;
    b.move(p[0] + 9, p[1]);
    try expect(b.app.drag != null);
    b.key(.escape, false);
    _ = b.button(left, false, p[0], p[1]);
    // Quick, and off to the folder beside: nothing moves, and the folder doesn't open.
    b.app.now += 1000 * ms;
    const q = named(b, "music");
    _ = b.button(left, true, p[0], q[1] + 22);
    b.app.now += 60 * ms;
    b.move(p[0], q[1] + 8);
    try paint(b);
    _ = b.button(left, false, p[0], q[1] + 8);
    b.settle();
    try expect(r.has("notes.txt"));
    try expectEqualStrings(r.home, b.app.here.listing.path);
}

test "drag: thrown onto a folder, a file is held though the hand lies still by then" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const p = named(b, "notes.txt");
    const q = named(b, "music");
    const all = "docs|music|[notes.txt]|photo 2.jpg|photo 10.jpg";
    for (0..4) |way| {
        b.app.now += 1000 * ms;
        const when = b.app.now;
        _ = b.button(left, true, p[0], p[1]);
        // A press that lies still, or shakes a little, asks for nothing.
        try expectEqual(null, b.app.wake(b.app.now));
        b.app.now += 30 * ms;
        b.move(p[0] + 8, p[1]);
        try expectEqual(null, b.app.wake(b.app.now));
        b.app.now += 30 * ms;
        b.move(q[0], q[1]);
        try expectEqual(when + drag_mod.least_ns, b.app.wake(b.app.now));
        // A picture before that moment changes nothing.
        b.app.now = when + drag_mod.least_ns - 1;
        try paint(b);
        try expect(b.app.drag == null);
        switch (way) {
            // Let go too early.
            0 => _ = b.button(left, false, q[0], q[1]),
            // Back again by then.
            1 => {
                b.move(p[0] + 8, p[1]);
                try expectEqual(null, b.app.wake(b.app.now));
                b.app.now += 500 * ms;
                try paint(b);
                try expect(b.app.drag == null);
                _ = b.button(left, false, p[0] + 8, p[1]);
            },
            // In time, but the folder has been lit too short; then long enough.
            else => {
                b.app.now += 1;
                try paint(b);
                try lit(b, .move);
                try expectEqual(.grabbing, b.app.shape());
                b.app.now += drag_mod.seen_ns - @as(u64, if (way == 2) 1 else 0);
                // Lying still it asks for nothing more.
                try expectEqual(null, b.app.wake(b.app.now + 1000 * ms));
                drop(b);
            },
        }
        b.settle();
        if (way < 3) try r.shows(all);
        try expect(b.app.held == null and b.app.drag == null and b.app.wake(b.app.now) == if (way == 3) b.app.note_until else null);
    }
    try expect(r.has("music/notes.txt") and !r.has("notes.txt"));
}

test "drag: a press moves nothing; the preview comes when the button is up" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    for (0..30) |i| try r.file(try std.fmt.allocPrint(r.arena.allocator(), "f{d:0>2}.txt", .{i}), "x");
    const b = &r.b;
    b.app.reload();
    b.app.here.view = .grid;
    b.app.size = .{ 700, 500 };
    // One that the bottom cuts off.
    const row = for (0..b.app.here.order.items.len) |n| {
        const i = b.app.layout().item(n);
        if (i.y < b.app.layout().items.bottom() - 20 and i.bottom() > b.app.layout().items.bottom() + 5) break n;
    } else unreachable;
    const was = b.app.layout().item(row);
    const p: [2]f32 = .{ was.x + 20, was.y + 8 };
    _ = b.button(left, true, p[0], p[1]);
    try expect(b.app.item(row).picked and !b.app.here.looking);
    try expectEqual(0, b.app.here.target);
    try expectEqual(was, b.app.layout().item(row));
    _ = b.button(left, false, p[0], p[1]);
    try expect(b.app.here.looking and b.app.here.target > 0 and b.app.layout().info.w > 0);
    // The second click opens it, though all has moved.
    b.app.now += 150 * ms;
    try expectEqual(.open, b.button(left, true, p[0], p[1]));
}

test "drag: several stay picked, and go together" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    for ([_]usize{ 0, 2, 3 }) |n| b.app.item(n).picked = true;
    // A click without a drag picks that one alone, when the button comes up.
    const p = named(b, "photo 2.jpg");
    _ = b.button(left, true, p[0], p[1]);
    try r.shows("[docs]|music|[notes.txt]|[photo 2.jpg]|photo 10.jpg");
    _ = b.button(left, false, p[0], p[1]);
    try r.shows("docs|music|notes.txt|[photo 2.jpg]|photo 10.jpg");
    // With Ctrl it is taken out of them, then too.
    b.app.now += 1000 * ms;
    b.app.item(2).picked = true;
    b.app.mods = .{ .ctrl = true };
    _ = b.button(left, true, p[0], p[1]);
    try r.shows("docs|music|[notes.txt]|[photo 2.jpg]|photo 10.jpg");
    _ = b.button(left, false, p[0], p[1]);
    try r.shows("docs|music|[notes.txt]|photo 2.jpg|photo 10.jpg");
    b.app.mods = .{};
    b.app.item(0).picked = true;
    try take(b, "notes.txt");
    try expectEqual(2, b.app.drag.?.things.len);
    try over(b, named(b, "docs"));
    try lit(b, null); // one of them
    try over(b, named(b, "music"));
    drop(b);
    try expect(r.has("music/docs/deep") and r.has("music/notes.txt") and !r.has("docs"));
    try note(b, "Moved 2 things to music");
    b.key(.z, true);
    b.settle();
    try expect(r.has("docs/deep") and r.has("notes.txt"));
    // A folder that isn't picked goes alone, whatever else is.
    try r.shows("[docs]|music|[notes.txt]|photo 2.jpg|photo 10.jpg");
    try take(b, "music");
    try r.shows("docs|[music]|notes.txt|photo 2.jpg|photo 10.jpg");
    try over(b, named(b, "docs"));
    drop(b);
    try expect(r.has("docs/music") and r.has("notes.txt"));
}

test "drag: a folder never goes into itself, by any way" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    // The same folder by another name, and a link to one deep inside it.
    _ = try fs.ok(linux.symlinkat("docs", linux.AT.FDCWD, try r.at("same")));
    _ = try fs.ok(linux.symlinkat("docs/deep", linux.AT.FDCWD, try r.at("way in")));
    b.app.reload();
    try take(b, "docs");
    for ([_][]const u8{ "docs", "same", "way in" }) |n| {
        try over(b, named(b, n));
        try lit(b, null);
        try expectEqual(@as(zui.input.Shape, if (n[0] == 'w') .no_drop else .grabbing), b.app.shape());
    }
    drop(b);
    try expect(r.has("docs/deep") and b.app.undo.items.len == 0);
    try note(b, "A folder can't go into itself");
    // A link goes as a link, but not into what it leads to when that is itself.
    try take(b, "same");
    try over(b, named(b, "same"));
    try lit(b, null);
    try over(b, named(b, "docs"));
    try lit(b, .move);
    drop(b);
    try expect(r.has("docs/same") and r.has("docs/deep") and !r.has("same"));
    // Through a link into a folder: it goes there.
    try take(b, "notes.txt");
    try over(b, named(b, "way in"));
    drop(b);
    try expect(r.has("docs/deep/notes.txt"));
}

test "drag: the places, the path and the folders beside take files too" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    try folder(&r, "Pictures");
    try folder(&r, "docs/deep/deeper");
    try findPlaces(&r);
    b.app.size = .{ 958, 700 };
    try take(b, "photo 2.jpg");
    try over(b, button(b, .{ .go = list.recent_path }));
    try lit(b, null);
    try expectEqual(.no_drop, b.app.shape());
    try over(b, button(b, .{ .go = try r.at("Pictures") }));
    drop(b);
    try expect(r.has("Pictures/photo 2.jpg"));
    try note(b, "Moved photo 2.jpg to Pictures");
    // The trash, where Ctrl changes nothing.
    try take(b, "photo 10.jpg");
    b.app.mods = .{ .ctrl = true };
    try over(b, button(b, .{ .go = list.trash_path }));
    try lit(b, .trash);
    try expectEqual(.grabbing, b.app.shape());
    drop(b);
    b.app.mods = .{};
    try expect(!r.has("photo 10.jpg"));
    try note(b, "photo 10.jpg is in the trash");
    // Beside a folder that is no place.
    b.app.go(try r.at("docs"), .new);
    try take(b, "notes.txt");
    try over(b, button(b, .{ .beside = 1 }));
    try expectEqualStrings(try r.at("docs"), b.app.drag.?.over.?.path());
    try lit(b, null);
    try over(b, button(b, .{ .beside = 2 }));
    drop(b);
    try expect(r.has("music/notes.txt"));
    b.app.go(try r.at("docs/deep"), .new);
    try take(b, "deeper");
    try over(b, button(b, .{ .go = r.home }));
    try lit(b, .move);
    try over(b, button(b, .{ .beside = 0 }));
    drop(b);
    try expect(r.has("docs/deeper") and !r.has("docs/deep/deeper"));
}

test "drag: the places themselves stay, and so does what can't be taken" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    try folder(&r, "Pictures");
    try folder(&r, "shut");
    try r.file("shut/inside.txt", "x");
    try mode(&r, "shut", 0o555);
    defer mode(&r, "shut", 0o755) catch {};
    try findPlaces(&r);
    try take(b, "Pictures");
    try over(b, named(b, "music"));
    try lit(b, null);
    try expectEqual(.no_drop, b.app.shape());
    drop(b);
    try expect(r.has("Pictures"));
    try note(b, "Pictures is one of the places, so it stays. Ctrl copies it");
    try take(b, "notes.txt");
    try over(b, named(b, "shut"));
    try lit(b, null);
    drop(b);
    try expect(r.has("notes.txt"));
    try note(b, "Nothing can be put into shut");
    // From where nothing can be taken: a copy, and the trash can't have it.
    b.app.go(try r.at("shut"), .new);
    try take(b, "inside.txt");
    try over(b, button(b, .{ .go = r.home }));
    try lit(b, .copy);
    try expectEqual(.grabbing, b.app.shape());
    drop(b);
    try expect(r.has("inside.txt") and r.has("shut/inside.txt"));
}

test "drag: every way out leaves all as it was" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const p = named(b, "music");
    for (0..11) |way| {
        try take(b, "notes.txt");
        try over(b, p);
        try lit(b, .move);
        const size = b.app.size;
        switch (way) {
            0 => b.key(.escape, false),
            1 => _ = b.button(0x111, true, p[0], p[1]),
            2 => _ = b.button(0x112, true, p[0], p[1]),
            3 => _ = b.button(0x113, true, p[0], p[1]),
            4 => _ = b.app.mouse(&.{ .surface = 1, .x = p[0], .y = p[1], .cancelled = true }, b.app.now),
            5 => _ = b.app.mouse(&.{ .left = 1, .cancelled = true }, b.app.now),
            6 => b.app.letGo(),
            7 => {
                b.app.size[0] += 100;
                try paint(b);
            },
            8 => b.app.go(try r.at("docs"), .new),
            // A release that was swallowed: the next press is a new one.
            9 => _ = b.button(left, true, 500, b.app.size[1] - 60),
            else => {
                // Any other key does nothing at all.
                for ([_]zui.input.Key{ .delete, .enter, .left, .f5, .x, .a, .z }) |k| b.key(k, k == .z or k == .x or k == .a);
                try expect(b.app.drag != null);
                b.key(.escape, false);
            },
        }
        try expect(b.app.drag == null);
        // The button comes up after all, on the folder.
        try expectEqual(.nothing, b.button(left, false, p[0], p[1]));
        b.settle();
        if (way == 8) {
            try r.shows("deep|notes.txt");
            b.app.go(r.home, .new);
        }
        b.app.size = size;
        try expect(r.has("notes.txt") and !r.has("music/notes.txt"));
        try expect(b.app.menu == null and b.app.undo.items.len == 0 and !b.app.moving(b.app.now + 1000 * ms));
        try expectEqualStrings(r.home, b.app.here.listing.path);
    }
}

test "drag: the list stands still under what is held" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    // A press, then another program puts a folder first; the drag is still of what was pressed.
    const p = named(b, "notes.txt");
    _ = b.button(left, true, p[0], p[1]);
    try folder(&r, "aaa");
    b.app.reload();
    try r.shows("docs|music|[notes.txt]|photo 2.jpg|photo 10.jpg");
    b.app.now += 200 * ms;
    b.move(p[0] + 9, p[1]);
    try over(b, named(b, "music"));
    // A job ends, and the folder is read again: not under the hand.
    b.app.do(.{ .discard = &.{try r.at("photo 2.jpg")} });
    b.settle();
    try note(b, "photo 2.jpg is in the trash");
    try r.shows("docs|music|[notes.txt]|photo 2.jpg|photo 10.jpg");
    drop(b);
    try expect(r.has("music/notes.txt") and !r.has("aaa/notes.txt"));
    try r.shows("aaa|docs|music|photo 10.jpg");
    // Given up, it is read then too.
    try take(b, "photo 10.jpg");
    try folder(&r, "aab");
    b.app.reload();
    b.key(.escape, false);
    try r.shows("aaa|aab|docs|music|[photo 10.jpg]");
    // The folder that was lit makes room for another of its name.
    try take(b, "photo 10.jpg");
    try over(b, named(b, "aaa"));
    _ = try fs.ok(linux.renameat(linux.AT.FDCWD, try r.at("aaa"), linux.AT.FDCWD, try r.at("gone")));
    try folder(&r, "aaa");
    drop(b);
    try expect(r.has("photo 10.jpg"));
    try note(b, "aaa has changed, so nothing was moved");
}

test "drag: carried by the desktop, the window is painted again only when something in it changes" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const app = &b.app;
    app.here.view = .list;
    try take(b, "notes.txt");
    const music = named(b, "music");
    const docs = named(b, "docs");
    app.carriedTo(.{ music[0], music[1] }, app.now);
    try paint(b);
    try lit(b, .move);
    app.dirty = false;
    // All over the same folder.
    for (0..100) |i| {
        app.now += ms;
        app.carriedTo(.{ music[0] + @as(f32, @floatFromInt(i % 40)), music[1] + @as(f32, @floatFromInt(i % 5)) }, app.now);
    }
    try expect(!app.dirty);
    // Onto the next one, off it, and to the list's end.
    const l = app.layout();
    for ([_][2]f32{ docs, .{ l.items.x + 20, l.items.bottom() - 60 }, .{ l.items.x + 20, l.items.bottom() - 61 }, music }, [_]bool{ true, true, false, true }) |p, changes| {
        app.dirty = false;
        app.now += ms;
        app.carriedTo(p, app.now);
        try expectEqual(changes, app.dirty);
        if (changes) try paint(b);
    }
    app.now += drag_mod.seen_ns;
    try expect(app.carriedIn(true, app.now));
    b.settle();
    try expect(r.has("music/notes.txt"));
}

test "drag: at its ends the list scrolls, and nothing is lit while it does" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    for (0..40) |i| try folder(&r, try std.fmt.allocPrint(r.arena.allocator(), "d{d:0>2}", .{i}));
    const b = &r.b;
    b.app.reload();
    const l = b.app.layout();
    try take(b, "d05");
    const x = l.items.x + 200;
    // At rest anywhere else, nothing moves and nothing wakes it.
    try over(b, .{ x, l.items.y + drag_mod.zone_px + 40 });
    try lit(b, .move);
    b.app.now += 1000 * ms;
    try expect(!b.app.moving(b.app.now));
    try expectEqual(null, b.app.wake(b.app.now));
    // At the top there is nowhere to go.
    try over(b, .{ x, l.items.y + 10 });
    try expectEqual(null, b.app.wake(b.app.now));
    try lit(b, .move);
    // At the bottom: a folder there can still be meant, for a while.
    try over(b, .{ x, l.items.bottom() - 10 });
    try lit(b, .move);
    const rest = drag_mod.wait_ns - drag_mod.seen_ns;
    try expectEqual(b.app.now + rest, b.app.wake(b.app.now));
    try expect(!b.app.moving(b.app.now));
    b.app.now += rest;
    try expect(b.app.moving(b.app.now));
    var was = b.app.here.target;
    for (0..10) |_| {
        b.app.now += 16 * ms;
        try paint(b);
        try expect(b.app.here.target > was and b.app.here.target - was < 20);
        try expectEqual(null, b.app.drag.?.over);
        was = b.app.here.target;
    }
    // A picture that took long doesn't make it jump.
    b.app.now += 900 * ms;
    try paint(b);
    try expect(b.app.here.target - was < 61);
    // Out of there it stops, and what is under the pointer lights up.
    try over(b, .{ x, l.items.y + 200 });
    try expect(!b.app.moving(b.app.now) and b.app.wake(b.app.now) == null);
    try lit(b, .move);
    // To the very end: there the last folders can be reached again.
    try over(b, .{ x, l.items.bottom() + 15 });
    for (0..200) |_| {
        b.app.now += 16 * ms;
        try paint(b);
    }
    b.app.now += 16 * ms;
    try expectEqual(l.deepest(b.app.here.order.items.len), b.app.here.target);
    try expect(!b.app.moving(b.app.now));
    // The wheel works too, and while the list glides nothing is lit.
    try over(b, .{ x, l.items.y + 200 });
    var f: zui.input.Frame = .{ .surface = 1, .x = x, .y = l.items.y + 200 };
    f.scroll.steps120[1] = -120;
    _ = b.app.mouse(&f, b.app.now);
    try paint(b);
    try expectEqual(null, b.app.drag.?.over);
    b.app.now += 200 * ms;
    try paint(b);
    try lit(b, .move);
    b.key(.escape, false);
    // The side pane does the same, where it is higher than the window; the list stands still then.
    for ([_][]const u8{ "Desktop", "Documents", "Downloads", "Music", "Pictures", "Videos" }) |n| try folder(&r, n);
    try findPlaces(&r);
    b.app.size = .{ 360, 300 };
    try paint(b);
    const n = b.app.layout();
    try expectEqual(0, b.app.here.side_top);
    b.app.here.target = 0;
    b.app.here.scroll.jump(0);
    try take(b, "d00");
    was = b.app.here.target;
    const q: [2]f32 = .{ n.side.x + n.side.w / 2, n.side.bottom() - 4 };
    try over(b, q);
    try expectEqual(0, b.app.here.side_top);
    b.app.now += rest;
    try paint(b);
    b.app.now += 16 * ms;
    try paint(b);
    try expect(b.app.here.side_top > 0 and b.app.here.side_top < 40 and b.app.drag.?.over == null);
    for (0..200) |_| {
        b.app.now += 16 * ms;
        try paint(b);
    }
    // At its end it rests.
    try expect(b.app.here.side_top > 40);
    try expect(!b.app.moving(b.app.now) and b.app.wake(b.app.now) == null);
    try over(b, .{ q[0], n.side.y + 4 });
    for (0..200) |_| {
        b.app.now += 16 * ms;
        try paint(b);
    }
    try expectEqual(0, b.app.here.side_top);
    try expectEqual(was, b.app.here.target);
    b.key(.escape, false);
}

/// How many of this test's own things are in the trash that is shown: other tests and other disks
/// have theirs there too.
fn thrown(r: *Room) usize {
    var n: usize = 0;
    for (r.b.app.here.listing.items) |i| n += @intFromBool(std.mem.startsWith(u8, i.from, r.home));
    return n;
}

test "drag: out of the trash into any folder, and back" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    try r.file("Pictures", ""); // no folder: no place
    b.app.pickName("notes.txt");
    b.key(.delete, false);
    b.settle();
    b.app.go(list.trash_path, .new);
    try expectEqual(1, thrown(&r));
    try take(b, "notes.txt");
    try over(b, button(b, .{ .go = list.trash_path }));
    try lit(b, null);
    b.app.mods = .{ .ctrl = true };
    try over(b, button(b, .{ .go = r.home }));
    b.app.mods = .{};
    try lit(b, .restore);
    drop(b);
    try expect(r.has("notes.txt"));
    try note(b, "notes.txt is back in Home");
    try expectEqual(0, thrown(&r));
    b.key(.z, true);
    b.settle();
    try expect(!r.has("notes.txt"));
}

test "drag: a name that is taken is asked about, and nothing is written over" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    try take(b, "notes.txt");
    try over(b, named(b, "docs"));
    drop(b);
    const ask = b.app.ask.?;
    try expectEqualStrings("notes.txt is already in docs", ask.words[0..ask.len]);
    try expect(r.has("notes.txt"));
    // While that is asked, nothing else is taken along.
    const p = named(b, "photo 2.jpg");
    b.app.now += 1000 * ms;
    _ = b.button(left, true, p[0], p[1]);
    b.app.now += 200 * ms;
    b.move(p[0] + 40, p[1]);
    try expectEqual(null, b.app.drag);
    _ = b.button(left, false, p[0] + 40, p[1]);
    b.key(.enter, false);
    b.settle();
    try expect(r.has("docs/notes.txt") and r.has("docs/notes (2).txt") and !r.has("notes.txt"));
}

test "drag: from recent, and never in another app's window" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    try folder(&r, "Pictures");
    try findPlaces(&r);
    b.fake.recents = &.{ .{ .path = try r.at("docs/notes.txt"), .when = 1_700_000_000 }, .{ .path = try r.at("Pictures"), .when = 1_600_000_000 } };
    b.app.go(list.recent_path, .new);
    try take(b, "notes.txt");
    try over(b, button(b, .{ .go = try r.at("Pictures") }));
    try lit(b, .move);
    drop(b);
    try expect(r.has("Pictures/notes.txt") and !r.has("docs/notes.txt"));
    b.app.go(r.home, .new);
    tests.asks(&r, .many, "", &.{});
    const p = named(b, "notes.txt");
    b.app.now += 1000 * ms;
    _ = b.button(left, true, p[0], p[1]);
    b.app.now += 200 * ms;
    try over(b, named(b, "music"));
    try expectEqual(null, b.app.drag);
    _ = b.button(left, false, p[0], p[1]);
    b.settle();
    try expect(r.has("notes.txt"));
}

test "drag: long names leave room for where it went" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const long = @as([240]u8, @splat('n')) ++ ".txt";
    try r.file(long, "x");
    b.app.reload();
    for ([_]f32{ 360, 958 }) |w| {
        b.app.size = .{ w, 400 };
        try take(b, long);
        try over(b, named(b, "music"));
        try over(b, .{ w - 1, 399 });
        try over(b, named(b, "music"));
        try lit(b, .move);
        drop(b);
        try expect(r.has("music/" ++ long));
        try note(b, "Moved nnnnnnnnnnnnnnnnnnnnnnnn…nnnnnnnn.txt to music");
        b.key(.z, true);
        b.settle();
        try expect(r.has(long));
    }
}

/// The names of all files, wherever in the room they are, and where.
fn gather(a: std.mem.Allocator, path: []const u8, out: *std.StringHashMapUnmanaged([]const u8)) !void {
    const fd = try fs.openDir(linux.AT.FDCWD, try a.dupeSentinel(u8, path, 0), false);
    defer fs.close(fd);
    var names: fs.Names = .{ .fd = fd };
    while (try names.next()) |e| {
        const full = try a.print("{s}/{s}", .{ path, e.name });
        if ((try fs.info(fd, e.name)).isDir()) try gather(a, full, out) else try out.put(a, try a.dupe(u8, e.name), try a.dupe(u8, path));
    }
}

test "drag: at random, a file goes only where it was lit, and none is lost, 1" {
    try random(0);
}
test "drag: at random, a file goes only where it was lit, and none is lost, 2" {
    try random(1);
}
test "drag: at random, a file goes only where it was lit, and none is lost, 3" {
    try random(2);
}

fn random(seed: u64) !void {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const a = r.arena.allocator();
    for ([_][]const u8{ "Pictures", "docs/deep/one", "docs/two", "music/three" }) |d| try folder(&r, d);
    for (0..12) |i| try r.file(try a.print("{s}/file {d}.txt", .{ ([_][]const u8{ "docs", "music", "docs/deep", "Pictures" })[i % 4], i }), "x");
    _ = try fs.ok(linux.unlink(try r.at("docs/notes.txt")));
    try findPlaces(&r);
    b.app.size = .{ 560, 360 };
    var prng: std.Random.DefaultPrng = .init(seed);
    const rng = prng.random();
    var before: std.StringHashMapUnmanaged([]const u8) = .empty;
    try gather(a, r.home, &before);
    var drops: usize = 0;
    for (0..500) |n| {
        // Taken back every so often, step by step: or all folders end up in one another.
        if (n % 40 == 0) for (0..b.app.undo.items.len) |_| {
            b.key(.z, true);
            b.settle();
        };
        // The home folder is the one most seen: there is most in it.
        if (n % 4 == 0 or !std.mem.startsWith(u8, b.app.here.listing.path, r.home) or b.app.here.order.items.len == 0) b.app.go(try r.at(([_][]const u8{ "", "", "docs", "music" })[rng.uintLessThan(usize, 4)]), .new);
        if (std.mem.endsWith(u8, b.app.here.listing.path, "/")) b.app.go(r.home, .new);
        b.app.here.view = if (rng.boolean()) .grid else .list;
        const count = b.app.here.order.items.len;
        if (count == 0) continue;
        b.app.mods = .{};
        if (rng.uintLessThan(u8, 4) == 0) for (0..count) |i| {
            b.app.item(i).picked = rng.uintLessThan(u8, 3) == 0;
        };
        b.app.now += 1000 * ms;
        const from = b.row(rng.uintLessThan(usize, count));
        _ = b.button(left, true, from[0], from[1]);
        // Now and then something is new in the folder at the worst moment.
        for (0..1 + rng.uintLessThan(usize, 4)) |_| {
            b.app.now += (60 + rng.uintLessThan(u64, 400)) * ms;
            var at: [2]f32 = .{ rng.float(f32) * b.app.size[0], rng.float(f32) * b.app.size[1] };
            if (rng.uintLessThan(u8, 3) > 0) at = b.row(rng.uintLessThan(usize, count));
            b.move(at[0], at[1]);
            if (rng.uintLessThan(u8, 5) > 0) try paint(b);
            if (rng.uintLessThan(u8, 5) == 0) {
                try r.file(try a.print("aa{d}", .{rng.int(u16)}), "x");
                b.app.reload();
            }
        }
        // What was drawn last, and long enough to be seen: this is all that letting go may do.
        b.app.now += rng.uintLessThan(u64, 300) * ms;
        var goal: ?[]const u8 = null;
        var things: std.StringHashMapUnmanaged(void) = .empty;
        if (b.app.drag) |*d| {
            for (d.things) |t| try things.put(a, try a.dupe(u8, t.path), {});
            if (d.over) |*o| if (o.lit) |k| if (b.app.now - o.seen >= 80 * ms) {
                goal = try a.dupe(u8, if (k == .trash) list.trash_path else o.path());
            };
        }
        const had = b.app.undo.items.len;
        const p = if (rng.uintLessThan(u8, 8) == 0) from else b.app.pointer.?;
        _ = b.button(left, false, p[0], p[1]);
        if (b.app.ask != null) b.key(if (rng.boolean()) .enter else .escape, false);
        b.settle();
        try expect(b.app.drag == null and b.app.held == null and !b.app.late);
        if (b.app.undo.items.len == had) continue;
        drops += 1;
        try expect(goal != null);
        for (b.app.undo.last().?.r.steps) |s| switch (s) {
            .moved => |m| {
                try expectEqualStrings(goal.?, fs.parentPath(m.to).?);
                try expect(things.contains(m.from));
            },
            .discarded => |x| {
                try expectEqualStrings(goal.?, list.trash_path);
                try expect(things.contains(x.path));
            },
            .made => return error.NothingWasCopied,
        };
    }
    for (0..b.app.undo.items.len) |_| {
        b.key(.z, true);
        b.settle();
    }
    if (drops < 15) std.debug.print("only {d} drops\n", .{drops});
    try expect(drops >= 15);
    var after: std.StringHashMapUnmanaged([]const u8) = .empty;
    try gather(a, r.home, &after);
    var it = before.iterator();
    while (it.next()) |e| try expectEqualStrings(e.value_ptr.*, after.get(e.key_ptr.*).?);
}
