//! The whole file manager driven by keys and clicks, without a window.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const bench = @import("bench.zig");
const draw_mod = @import("draw.zig");
const fs = @import("shared").fs;
const list = @import("list.zig");

const linux = std.os.linux;
const testing = std.testing;
const gpa = testing.allocator;
const cwd = linux.AT.FDCWD;
const ms = std.time.ns_per_ms;

pub const Room = struct {
    arena: std.heap.ArenaAllocator,
    home: []const u8,
    b: bench.Bench,

    pub fn init(r: *Room) !void {
        r.arena = .init(gpa);
        const a = r.arena.allocator();
        var here: [4096]u8 = undefined;
        var n: [8]u8 = undefined;
        _ = linux.getrandom(&n, 8, 0);
        r.home = try a.print("{s}/.zig-cache/buzz-test-{x}", .{ try zui.os.sys.currentFolder(&here), std.mem.readInt(u64, &n, .little) });
        for ([_][]const u8{ "", "/docs", "/docs/deep", "/music" }) |d| _ = try fs.ok(linux.mkdirat(cwd, try a.printSentinel("{s}{s}", .{ r.home, d }, 0), 0o755));
        for ([_][]const u8{ "notes.txt", "photo 2.jpg", "photo 10.jpg", "docs/notes.txt", ".secret" }) |f| try r.file(f, f);
        try r.b.init(gpa, r.home, &.{}, r.home);
        r.b.app.now = 1 << 40;
    }
    pub fn file(r: *Room, name: []const u8, data: []const u8) !void {
        const fd: linux.fd_t = @intCast(try fs.ok(linux.openat(cwd, try r.at(name), .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o644)));
        defer fs.close(fd);
        try zui.os.sys.writeAll(fd, data);
    }
    pub fn at(r: *Room, name: []const u8) ![:0]const u8 {
        return r.arena.allocator().printSentinel("{s}/{s}", .{ r.home, name }, 0);
    }
    pub fn has(r: *Room, name: []const u8) bool {
        return fs.exists(cwd, r.at(name) catch return false);
    }
    pub fn deinit(r: *Room) void {
        r.b.deinit();
        var p: fs.Progress = .{};
        var t: fs.Trouble = .{};
        var w: fs.Work = .{ .progress = &p, .trouble = &t, .buffer = &.{} };
        fs.erase(&w, cwd, r.at("") catch unreachable) catch {};
        r.arena.deinit();
    }
    /// The names shown, the picked ones in brackets.
    pub fn shows(r: *Room, want: []const u8) !void {
        var out: std.ArrayList(u8) = .empty;
        const a = r.arena.allocator();
        for (r.b.app.here.order.items, 0..) |_, i| {
            const it = r.b.app.item(i);
            if (i > 0) try out.append(a, '|');
            try out.appendSlice(a, if (it.picked) try a.print("[{s}]", .{it.shown}) else it.shown);
        }
        try testing.expectEqualStrings(want, out.items);
    }
    fn open(r: *Room) !void {
        // What the window does with `.open` for one folder.
        const p = try r.b.app.pickedPaths(r.arena.allocator());
        r.b.app.go(p[0], .new);
    }
};

test "moving about" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    try r.shows("docs|music|notes.txt|photo 2.jpg|photo 10.jpg");
    b.key(.down, false);
    try r.shows("[docs]|music|notes.txt|photo 2.jpg|photo 10.jpg");
    try r.open();
    try r.shows("deep|notes.txt");
    b.key(.backspace, false);
    try r.shows("[docs]|music|notes.txt|photo 2.jpg|photo 10.jpg");
    _ = b.app.key(&.{ .key = .left, .state = .pressed, .mods = .{ .alt = true } }, b.app.now);
    try r.shows("deep|notes.txt");
    b.key(.h, true);
    _ = b.app.key(&.{ .key = .right, .state = .pressed, .mods = .{ .alt = true } }, b.app.now);
    try r.shows("[docs]|music|.secret|notes.txt|photo 2.jpg|photo 10.jpg");
    b.key(.h, true);
    // Looking for something.
    b.write("ph 1");
    try r.shows("[photo 10.jpg]");
    b.key(.backspace, false);
    try r.shows("[photo 2.jpg]|photo 10.jpg");
    b.key(.escape, false);
    try r.shows("docs|music|notes.txt|photo 2.jpg|photo 10.jpg");
}

test "throwing away, bringing back" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    _ = b.clickRow(0x110, 2);
    b.app.mods = .{ .shift = true };
    _ = b.clickRow(0x110, 3);
    try r.shows("docs|music|[notes.txt]|[photo 2.jpg]|photo 10.jpg");
    b.key(.delete, false);
    b.settle();
    try r.shows("docs|music|photo 10.jpg");
    try testing.expectEqualStrings("2 things are in the trash", b.app.note[0..b.app.note_len]);
    // The word Undo, in the bottom bar.
    _ = b.clickOn(.undo);
    b.settle();
    try r.shows("docs|music|[notes.txt]|[photo 2.jpg]|photo 10.jpg");
    _ = b.app.key(&.{ .key = .z, .state = .pressed, .mods = .{ .ctrl = true, .shift = true } }, b.app.now);
    b.settle();
    try r.shows("docs|music|photo 10.jpg");
    // In the trash: put one back, delete the other for good.
    b.app.go(list.trash_path, .new);
    var mine: usize = 0;
    for (b.app.here.listing.items) |i| mine += @intFromBool(std.mem.startsWith(u8, i.from, r.home));
    try testing.expectEqual(2, mine);
}

test "an undo asks once when an app has saved over the file" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    b.app.do(.{ .rename = .{ .path = try r.at("notes.txt"), .name = "list.txt" } });
    b.settle();
    const saveOver = struct {
        fn f(room: *Room, name: []const u8) !void {
            try room.file("saving", "saved");
            _ = try fs.ok(linux.renameat(cwd, try room.at("saving"), cwd, try room.at(name)));
        }
    }.f;
    try saveOver(&r, "list.txt");
    b.key(.z, true);
    b.settle();
    try testing.expectEqualStrings("list.txt is another item now. Undo anyway?", b.app.note[0..b.app.note_len]);
    try testing.expect(r.has("list.txt") and !r.has("notes.txt"));
    // The word Undo beside it.
    _ = b.clickOn(.undo);
    b.settle();
    try testing.expectEqualStrings("Undone", b.app.note[0..b.app.note_len]);
    try testing.expect(!r.has("list.txt") and r.has("notes.txt"));
    // Doing it again asks the same way.
    try saveOver(&r, "notes.txt");
    for ([_][]const u8{ "notes.txt is another item now. Ctrl+Y does it again anyway", "Done again" }, 0..) |say, n| {
        b.key(.y, true);
        b.settle();
        try testing.expectEqualStrings(say, b.app.note[0..b.app.note_len]);
        try testing.expect(r.has("list.txt") == (n == 1));
    }
    b.key(.z, true);
    b.settle();
    try testing.expect(r.has("notes.txt") and b.app.undo.items.len == 0);
}

test "while a name is being looked for, keys leave the file it found and the folder alone" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    b.app.pasteText("photo");
    const found = "[photo 2.jpg]|photo 10.jpg";
    try r.shows(found);
    for ([_]zui.input.Key{ .delete, .left, .right, .delete }) |k| b.key(k, false);
    b.settle();
    try r.shows(found);
    try testing.expectEqualStrings("Click a file or press Down to choose it first", b.app.note[0..b.app.note_len]);
    try testing.expect(r.has("photo 2.jpg") and std.mem.eql(u8, b.app.here.listing.path, r.home));
    // Gone to with a key it is theirs, until more is typed.
    b.key(.down, false);
    try r.shows("photo 2.jpg|[photo 10.jpg]");
    b.app.seek(" 1");
    try r.shows("[photo 10.jpg]");
    b.key(.delete, false);
    b.settle();
    try testing.expect(r.has("photo 10.jpg"));
    _ = b.clickRow(0x110, 0);
    b.key(.delete, false);
    b.settle();
    try testing.expect(!r.has("photo 10.jpg"));
}

/// A key with Ctrl or Shift.
fn modded(b: *bench.Bench, k: zui.input.Key, mods: zui.input.Mods) app_mod.Want {
    return b.app.key(&.{ .key = k, .state = .pressed, .mods = mods }, b.app.now);
}

test "the search is a line of text: caret, selection, undo; the files under it stay as they are" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    // Something Ctrl+Z could take back among the files.
    b.app.pickName("notes.txt");
    b.key(.delete, false);
    b.settle();
    try testing.expect(!r.has("notes.txt"));
    // In a grid the arrows, Home and End would move among the files, too.
    for ([_]@TypeOf(b.app.here.view){ .list, .grid }) |view| {
        b.app.here.view = view;
        b.write("photo 2");
        try r.shows("[photo 2.jpg]");
        for ([_]zui.input.Key{ .left, .left }) |k| b.key(k, false);
        try testing.expectEqual(5, b.app.here.find.caret);
        b.key(.delete, false); // the blank
        try testing.expectEqualStrings("photo2", b.app.here.find.text());
        b.write(" ");
        try r.shows("[photo 2.jpg]");
        b.key(.home, false);
        try testing.expectEqual(0, b.app.here.find.caret);
        for (0..6) |_| b.key(.delete, false);
        try testing.expectEqualStrings("2", b.app.here.find.text());
        try r.shows("[photo 2.jpg]");
        // Emptied by Delete, and Delete again: the box stays, nothing is thrown away.
        for (0..3) |_| b.key(.delete, false);
        try testing.expectEqualStrings("", b.app.here.find.text());
        try testing.expect(b.app.seeking());
        // Back to the first letter and on: never the files' own undo.
        for (0..20) |_| b.key(.z, true);
        try testing.expectEqualStrings("", b.app.here.find.text());
        for (0..20) |_| _ = modded(b, .z, .{ .ctrl = true, .shift = true });
        try testing.expectEqualStrings("", b.app.here.find.text());
        for (0..2) |_| b.key(.z, true);
        b.settle();
        try testing.expect(b.app.here.find.text().len > 0 and !r.has("notes.txt"));
        b.key(.end, false);
        b.write(" x");
        b.key(.backspace, true);
        b.key(.a, true);
        try testing.expectEqualStrings(b.app.here.find.text(), b.app.here.find.picked());
        // Copying is for the words that are selected, not for the file that was found.
        try testing.expectEqual(.copy_text, modded(b, .c, .{ .ctrl = true }));
        try testing.expectEqual(.cut_text, modded(b, .x, .{ .ctrl = true }));
        b.app.cutText();
        try testing.expectEqualStrings("", b.app.here.find.text());
        b.write("deep");
        b.key(.a, true);
        b.write("mus");
        try r.shows("[music]");
        _ = modded(b, .left, .{ .shift = true });
        try testing.expectEqualStrings("s", b.app.here.find.picked());
        b.key(.escape, false); // what Buzz said about Delete
        b.key(.escape, false);
        try testing.expect(!b.app.seeking());
    }
    b.settle();
    try testing.expect(r.has("photo 2.jpg") and r.has("photo 10.jpg") and r.has("music") and std.mem.eql(u8, b.app.here.listing.path, r.home));
}

test "Delete throws nothing away while the search has the keys, however it got them" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const Way = enum { ctrl_f, button, typed, again, clicked };
    for (std.enums.values(Way)) |w| {
        // Chosen by hand first.
        b.app.now += std.time.ns_per_s;
        _ = b.clickRow(0x110, 2);
        try r.shows("docs|music|[notes.txt]|photo 2.jpg|photo 10.jpg");
        switch (w) {
            .ctrl_f => b.key(.f, true),
            .button => _ = b.clickOn(.search),
            .typed => b.write("notes"),
            .again, .clicked => {
                b.write("notes");
                b.key(.down, false);
                const f = draw_mod.fieldAt(&b.app, .{ b.app.layout().path.x + 40, b.app.layout().path.y + 10 }).?;
                if (w == .again) b.key(.f, true) else b.press(0x110, f.x + 1, f.box.y + 5);
                try testing.expectEqual(@as(usize, if (w == .again) 5 else 0), b.app.here.find.caret);
            },
        }
        try testing.expectEqual(1, b.app.picked());
        for ([_]zui.input.Mods{ .{}, .{ .shift = true }, .{ .ctrl = true } }) |mods| for (0..7) |_| {
            _ = modded(b, .delete, mods);
        };
        b.settle();
        try testing.expect(r.has("notes.txt") and b.app.ask == null);
        b.key(.escape, false); // the note
        b.key(.escape, false);
        try testing.expect(!b.app.seeking());
    }
    // A copy that is done picks what came, but the keys stay where they were.
    b.write("photo");
    b.app.bring(b.app.here.listing.path, &.{try r.at("photo 2.jpg")}, false);
    b.settle();
    try testing.expect(r.has("photo 2 (2).jpg"));
    try r.shows("photo 2.jpg|[photo 2 (2).jpg]|photo 10.jpg");
    for (0..3) |_| b.key(.delete, false);
    b.settle();
    try testing.expect(r.has("photo 2 (2).jpg") and r.has("photo 2.jpg"));
    b.key(.escape, false); // the note
    b.key(.escape, false);
    // Chosen while it was looked for, it is a file like any other.
    b.write("notes");
    b.key(.down, false);
    b.key(.delete, false);
    b.settle();
    try testing.expect(!r.has("notes.txt"));
}

test "copy, cut, rename, new folder" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    // Into a folder that has one by that name: a question, and Replace.
    const from = [_][:0]const u8{ try r.at("notes.txt"), try r.at("photo 2.jpg") };
    b.app.go(try r.at("docs"), .new);
    b.app.bring(b.app.here.listing.path, &from, false);
    try testing.expectEqualStrings("notes.txt is already here", b.app.ask.?.words[0..b.app.ask.?.len]);
    b.key(.escape, false);
    b.settle();
    try r.shows("deep|notes.txt");
    b.app.bring(b.app.here.listing.path, &from, false);
    b.key(.enter, false);
    b.settle();
    try r.shows("deep|notes.txt|[notes (2).txt]|[photo 2.jpg]");
    b.key(.z, true);
    b.settle();
    try r.shows("deep|notes.txt");
    b.app.bring(b.app.here.listing.path, &from, true);
    _ = b.app.key(&.{ .key = .enter, .state = .pressed }, b.app.now);
    b.settle();
    try testing.expect(!r.has("notes.txt") and r.has("docs/notes (2).txt"));
    // A copy beside the original.
    b.app.bring(b.app.here.listing.path, &.{try r.at("docs/photo 2.jpg")}, false);
    b.settle();
    try testing.expect(r.has("docs/photo 2 (2).jpg"));
    // Rename: the ending stays unless it is meant.
    b.key(.f2, false);
    try testing.expect(b.app.editing == .name);
    b.write("sea");
    b.key(.enter, false);
    b.settle();
    try testing.expect(r.has("docs/sea.jpg"));
    try r.shows("deep|notes.txt|notes (2).txt|photo 2.jpg|[sea.jpg]");
    _ = b.app.key(&.{ .key = .n, .state = .pressed, .mods = .{ .ctrl = true, .shift = true } }, b.app.now);
    b.settle();
    try testing.expect(b.app.editing == .name);
    b.write("trip");
    b.key(.enter, false);
    b.settle();
    try testing.expect(r.has("docs/trip"));
    // A name that is taken.
    b.key(.f2, false);
    b.key(.a, true);
    b.write("deep");
    b.key(.enter, false);
    b.settle();
    try testing.expectEqualStrings("Couldn't rename trip: that name is already in use", b.app.note[0..b.app.note_len]);
    // The folder itself goes: up to the next one there is.
    b.app.go(try r.at("docs/trip"), .new);
    _ = linux.unlinkat(cwd, try r.at("docs/trip"), linux.AT.REMOVEDIR);
    b.app.reload();
    try testing.expectEqualStrings(try r.at("docs"), b.app.here.listing.path);
}

// Four tests, so that they can run side by side with -Dtest-filter.
test "keys and clicks at random, 1" {
    for (0..3) |seed| try random(seed);
}
test "keys and clicks at random, 2" {
    for (3..6) |seed| try random(seed);
}
test "keys and clicks at random, 3" {
    for (6..9) |seed| try random(seed);
}
test "keys and clicks at random, 4" {
    for (9..12) |seed| try random(seed);
}

fn random(seed: usize) !void {
    var red: [90 * 60]u32 = @splat(0xffc04040);
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    var prng: std.Random.DefaultPrng = .init(seed);
    const rng = prng.random();
    const b = &r.b;
    var screen: bench.Screen = .init(gpa);
    defer screen.deinit();
    const scale: zui.draw.Scale = .{ .per120 = ([_]u32{ 120, 150, 180 })[seed % 3] };
    try b.fake.pictures.put(gpa, "photo 2.jpg", .{ .pixels = &red, .width = 90, .height = 60 });
    try b.fake.counts.put(gpa, "docs", 2);
    try b.fake.openings.put(gpa, "notes.txt", "one\ntwo");
    b.fake.recents = &.{ .{ .path = try r.at("notes.txt"), .when = 1_700_000_000 }, .{ .path = try r.at("docs/notes.txt"), .when = 1_600_000_000 } };
    // Half of the time as the window another app opened.
    if (seed % 2 == 1) asks(&r, @fromBackingInt(@intCast(seed / 2 % 5)), "photo 2.jpg", &.{ .{ .name = "Pictures", .kinds = &.{"image/*"} }, .{ .name = "All", .globs = &.{"*"} } });
    const keys = [_]zui.input.Key{ .up, .down, .left, .right, .enter, .escape, .backspace, .delete, .f2, .home, .end, .page_down, .tab, .a, .h, .x, .c, .n, .l, .z, .y, .f, .f9, .digit_1, .digit_2, .space };
    for (0..700) |_| {
        b.app.now += rng.uintLessThan(u64, 300) * ms;
        // Stay in the room: this is a real disk.
        const inside = std.mem.startsWith(u8, b.app.here.listing.path, r.home) or b.app.isVirtual() and !b.app.inTrash();
        if (!inside) b.app.go(r.home, .new);
        const x = rng.float(f32) * b.app.size[0];
        const y = rng.float(f32) * b.app.size[1];
        b.app.mods = .{ .ctrl = rng.uintLessThan(u8, 8) == 0, .shift = rng.uintLessThan(u8, 8) == 0 };
        const want: app_mod.Want = switch (rng.uintLessThan(u8, 13)) {
            0, 1, 2 => b.app.key(&.{ .key = keys[rng.uintLessThan(usize, keys.len)], .state = .pressed, .mods = .{ .ctrl = rng.uintLessThan(u8, 3) == 0, .shift = rng.boolean() } }, b.app.now),
            3 => blk: {
                b.write(&.{"abnopt. "[rng.uintLessThan(usize, 8)]});
                break :blk .nothing;
            },
            4, 5 => b.click(0x110, x, y),
            6 => b.click(0x111, x, y),
            7 => blk: {
                b.move(x, y);
                break :blk .nothing;
            },
            8 => blk: {
                b.app.size = .{ 200 + rng.float(f32) * 800, 120 + rng.float(f32) * 520 };
                b.app.closeMenu();
                break :blk .nothing;
            },
            9 => b.button(0x110, true, x, y),
            10 => b.button(0x110, false, x, y),
            11 => blk: {
                switch (rng.uintLessThan(u8, 6)) {
                    0 => b.app.go(list.recent_path, .new),
                    1 => b.app.go(list.starred_path, .new),
                    2 => b.app.go(try r.at("docs"), .new),
                    3 => b.app.can_paste = !b.app.can_paste,
                    4 => b.app.look.still = !b.app.look.still,
                    else => for (try b.app.pickedPaths(r.arena.allocator())) |p| b.app.extras.star(p, true),
                }
                break :blk .nothing;
            },
            else => blk: {
                var f: zui.input.Frame = .{ .surface = 1, .x = x, .y = y };
                f.scroll.steps120[1] = if (rng.boolean()) 120 else -120;
                break :blk b.app.mouse(&f, b.app.now);
            },
        };
        switch (want) {
            .menu => b.app.fileMenu(&.{"Something"}, .{ x, y }),
            .open => if (b.app.picked() == 1 and !b.app.inTrash()) for (b.app.here.order.items) |o| {
                const i = b.app.here.listing.items[o];
                if (i.picked and i.folder) {
                    try r.open();
                    break;
                }
            },
            .cut => b.app.markCut(),
            .paste => b.app.bring(b.app.here.listing.path, &.{ try r.at("docs"), try r.at("notes.txt") }, rng.boolean()),
            else => {},
        }
        if (rng.uintLessThan(u8, 4) == 0) b.settle();
        // Only what is new is drawn, and it looks as if all of it were.
        _ = try screen.show(&b.app, scale);
        try screen.check(&b.app, scale);
        if (b.app.size[0] >= 360 and b.app.size[1] >= 300) try b.apart();
    }
    b.settle();
}

pub fn asks(r: *Room, kind: @FieldType(app_mod.Choose, "kind"), name: []const u8, filters: []const app_mod.Filter) void {
    var c: app_mod.Choose = .{ .kind = kind, .accept = "Go", .filters = filters, .typing = kind == .save };
    c.name.set(gpa, name, fs.stemEnd(name));
    r.b.app.choosing = c;
    r.b.app.go(r.b.app.here.listing.path, .same);
}

pub fn press(r: *Room, k: zui.input.Key) app_mod.Want {
    return r.b.app.key(&.{ .key = k, .state = .pressed }, r.b.app.now);
}

pub fn chosen(r: *Room, want: []const u8) !void {
    const a = r.arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    for (try r.b.app.chosen(a), 0..) |p, i| {
        if (i > 0) try out.append(a, '|');
        try out.appendSlice(a, p[r.home.len..]);
    }
    try testing.expectEqualStrings(want, out.items);
}

test "saving for another app" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    asks(&r, .save, "19693.jpg", &.{.{ .name = "JPEG", .globs = &.{"*.jpg"} }});
    // Everything is there to see, the stem is picked: typing renames it, the ending stays.
    try r.shows("docs|music|notes.txt|photo 2.jpg|photo 10.jpg");
    b.write("cat");
    try testing.expectEqualStrings("cat.jpg", b.app.choosing.?.name.text());
    try testing.expectEqual(.choose, press(&r, .enter));
    try chosen(&r, "/cat.jpg");
    // Into a folder with the arrows; the name comes along.
    try testing.expectEqual(.nothing, press(&r, .down));
    try testing.expectEqual(.nothing, press(&r, .enter));
    try r.shows("deep|notes.txt");
    try testing.expectEqual(.choose, b.clickOn(.accept));
    try chosen(&r, "/docs/cat.jpg");
    // A file there is asked about; no is the way out.
    _ = b.clickRow(0x110, 1);
    try testing.expectEqualStrings("notes.txt", b.app.choosing.?.name.text());
    try testing.expectEqual(.nothing, press(&r, .enter));
    try r.shows("deep|[notes.txt]");
    try testing.expect(b.app.ask != null);
    try testing.expectEqual(.nothing, press(&r, .escape));
    _ = b.clickOn(.accept);
    try testing.expect(b.app.ask != null);
    try testing.expectEqual(.nothing, press(&r, .escape));
    _ = b.clickOn(.accept);
    try testing.expectEqual(.choose, press(&r, .enter));
    // Names that can't be, and a folder nobody may write in.
    _ = press(&r, .tab);
    b.key(.a, true);
    b.write("a/b");
    try testing.expectEqual(.nothing, press(&r, .enter));
    b.key(.a, true);
    b.write("x");
    b.app.go("/", .new);
    try testing.expectEqual(.nothing, press(&r, .enter));
    try testing.expectEqualStrings("You can't save in this folder", b.app.note[0..b.app.note_len]);
    try testing.expectEqual(.close, press(&r, .escape));
}

test "opening for another app" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const filters = [_]app_mod.Filter{ .{ .name = "Pictures", .kinds = &.{"image/*"} }, .{ .name = "All", .globs = &.{"*"} } };
    asks(&r, .open, "", &filters);
    try r.shows("docs|music|photo 2.jpg|photo 10.jpg");
    b.app.mods = .{ .ctrl = true };
    _ = b.clickRow(0x110, 2);
    _ = b.clickRow(0x110, 3);
    b.app.mods = .{};
    // Only one was asked for.
    try r.shows("docs|music|photo 2.jpg|[photo 10.jpg]");
    try testing.expectEqual(.choose, press(&r, .enter));
    try chosen(&r, "/photo 10.jpg");
    _ = b.clickOn(.filters);
    _ = press(&r, .down);
    _ = press(&r, .down);
    _ = press(&r, .enter);
    try r.shows("docs|music|notes.txt|photo 2.jpg|[photo 10.jpg]");
    b.app.choosing.?.kind = .many;
    b.key(.a, true);
    try testing.expectEqual(5, b.app.picked());
    b.app.choosing.?.kind = .folder;
    b.app.go(r.home, .new);
    try r.shows("docs|music");
    try testing.expectEqual(.choose, b.clickOn(.accept));
    try chosen(&r, "");
    _ = press(&r, .down);
    _ = b.clickOn(.accept);
    try chosen(&r, "/docs");
}
