//! The whole file manager driven by keys and clicks, without a window.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const bench = @import("bench.zig");
const fs = @import("fs.zig");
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
    fn shows(r: *Room, want: []const u8) !void {
        var out: std.ArrayList(u8) = .empty;
        const a = r.arena.allocator();
        for (r.b.app.order.items, 0..) |_, i| {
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
    b.press(0x110, 100, 40 + 30 * 2 + 10);
    b.app.mods = .{ .shift = true };
    b.press(0x110, 100, 40 + 30 * 3 + 10);
    try r.shows("docs|music|[notes.txt]|[photo 2.jpg]|photo 10.jpg");
    b.key(.delete, false);
    b.settle();
    try r.shows("docs|music|photo 10.jpg");
    try testing.expectEqualStrings("2 things are in the trash", b.app.note[0..b.app.note_len]);
    // The word Undo, at the right of the strip.
    b.press(0x110, b.app.size[0] - 30, b.app.size[1] - 25);
    b.settle();
    try r.shows("docs|music|[notes.txt]|[photo 2.jpg]|photo 10.jpg");
    _ = b.app.key(&.{ .key = .z, .state = .pressed, .mods = .{ .ctrl = true, .shift = true } }, b.app.now);
    b.settle();
    try r.shows("docs|music|photo 10.jpg");
    // In the trash: put one back, delete the other for good.
    b.app.go(list.trash_path, .new);
    var mine: usize = 0;
    for (b.app.listing.items) |i| mine += @intFromBool(std.mem.startsWith(u8, i.from, r.home));
    try testing.expectEqual(2, mine);
}

test "copy, cut, rename, new folder" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    // Into a folder that has one by that name: a question, and Replace.
    const from = [_][:0]const u8{ try r.at("notes.txt"), try r.at("photo 2.jpg") };
    b.app.go(try r.at("docs"), .new);
    b.app.bring(b.app.listing.path, &from, false);
    try testing.expectEqualStrings("notes.txt is already here", b.app.ask.?.words[0..b.app.ask.?.len]);
    b.key(.escape, false);
    b.settle();
    try r.shows("deep|notes.txt");
    b.app.bring(b.app.listing.path, &from, false);
    b.key(.enter, false);
    b.settle();
    try r.shows("deep|notes.txt|[notes (2).txt]|[photo 2.jpg]");
    b.key(.z, true);
    b.settle();
    try r.shows("deep|notes.txt");
    b.app.bring(b.app.listing.path, &from, true);
    _ = b.app.key(&.{ .key = .enter, .state = .pressed }, b.app.now);
    b.settle();
    try testing.expect(!r.has("notes.txt") and r.has("docs/notes (2).txt"));
    // A copy beside the original.
    b.app.bring(b.app.listing.path, &.{try r.at("docs/photo 2.jpg")}, false);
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
    try testing.expectEqualStrings("Couldn't rename trip: there is one with that name already", b.app.note[0..b.app.note_len]);
    // The folder itself goes: up to the next one there is.
    b.app.go(try r.at("docs/trip"), .new);
    _ = linux.unlinkat(cwd, try r.at("docs/trip"), linux.AT.REMOVEDIR);
    b.app.reload();
    try testing.expectEqualStrings(try r.at("docs"), b.app.listing.path);
}

test "keys and clicks at random" {
    var px: [700 * 500]u32 = undefined;
    for (0..12) |seed| {
        var r: Room = undefined;
        try r.init();
        defer r.deinit();
        var prng: std.Random.DefaultPrng = .init(seed);
        const rng = prng.random();
        const b = &r.b;
        // Half of the time as the window another app opened.
        if (seed % 2 == 1) asks(&r, @fromBackingInt(@intCast(seed / 2 % 5)), "photo 2.jpg", &.{ .{ .name = "Pictures", .kinds = &.{"image/*"} }, .{ .name = "All", .globs = &.{"*"} } });
        const keys = [_]zui.input.Key{ .up, .down, .left, .right, .enter, .escape, .backspace, .delete, .f2, .home, .end, .page_down, .tab, .a, .h, .x, .c, .n, .l, .z, .y };
        for (0..700) |_| {
            b.app.now += rng.uintLessThan(u64, 300) * ms;
            // Stay in the room: this is a real disk.
            const inside = b.app.inTrash() or std.mem.startsWith(u8, b.app.listing.path, r.home);
            if (!inside) b.app.go(r.home, .new);
            if (b.app.inTrash()) b.app.go(r.home, .new);
            const x = rng.float(f32) * b.app.size[0];
            const y = rng.float(f32) * b.app.size[1];
            const want: app_mod.Want = switch (rng.uintLessThan(u8, 10)) {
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
                    b.app.size = .{ 200 + rng.float(f32) * 500, 120 + rng.float(f32) * 380 };
                    b.app.closeMenu();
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
                .open => if (b.app.picked() == 1 and !b.app.inTrash()) for (b.app.order.items) |o| {
                    const i = b.app.listing.items[o];
                    if (i.picked and i.folder) {
                        try r.open();
                        break;
                    }
                },
                .cut => b.app.markCut(),
                .paste => b.app.bring(b.app.listing.path, &.{ try r.at("docs"), try r.at("notes.txt") }, rng.boolean()),
                else => {},
            }
            if (rng.uintLessThan(u8, 4) == 0) b.settle();
            const w: usize = @trunc(b.app.size[0]);
            const h: usize = @trunc(b.app.size[1]);
            var canvas: zui.draw.Canvas = .init(px[0 .. w * h], w, h, .argb8888, .one);
            b.app.paint(&canvas, b.app.now);
        }
        b.settle();
    }
}

fn asks(r: *Room, kind: @FieldType(app_mod.Choose, "kind"), name: []const u8, filters: []const app_mod.Filter) void {
    var c: app_mod.Choose = .{ .kind = kind, .accept = "Go", .filters = filters, .typing = kind == .save };
    c.name.set(gpa, name, fs.stemEnd(name));
    r.b.app.choosing = c;
    r.b.app.go(r.b.app.listing.path, .same);
}

fn press(r: *Room, k: zui.input.Key) app_mod.Want {
    return r.b.app.key(&.{ .key = k, .state = .pressed }, r.b.app.now);
}

fn chosen(r: *Room, want: []const u8) !void {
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
    try testing.expectEqualStrings("cat.jpg", b.app.choosing.?.name.words.items);
    try testing.expectEqual(.choose, press(&r, .enter));
    try chosen(&r, "/cat.jpg");
    // Into a folder with the arrows; the name comes along.
    try testing.expectEqual(.nothing, press(&r, .down));
    try testing.expectEqual(.nothing, press(&r, .enter));
    try r.shows("deep|notes.txt");
    try testing.expectEqual(.choose, b.click(0x110, b.app.size[0] - 25, b.app.size[1] - 24));
    try chosen(&r, "/docs/cat.jpg");
    // A file there is asked about; no is the way out.
    b.press(0x110, 100, 40 + 30 + 10);
    try testing.expectEqualStrings("notes.txt", b.app.choosing.?.name.words.items);
    try testing.expectEqual(.nothing, press(&r, .enter));
    try r.shows("deep|[notes.txt]");
    _ = b.click(0x110, b.app.size[0] - 25, b.app.size[1] - 24);
    try testing.expect(b.app.ask != null);
    try testing.expectEqual(.nothing, press(&r, .escape));
    _ = b.click(0x110, b.app.size[0] - 25, b.app.size[1] - 24);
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
    b.press(0x110, 100, 40 + 60 + 10);
    b.press(0x110, 100, 40 + 90 + 10);
    b.app.mods = .{};
    // Only one was asked for.
    try r.shows("docs|music|photo 2.jpg|[photo 10.jpg]");
    try testing.expectEqual(.choose, press(&r, .enter));
    try chosen(&r, "/photo 10.jpg");
    b.press(0x110, 30, b.app.size[1] - 24);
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
    try testing.expectEqual(.choose, b.click(0x110, b.app.size[0] - 25, b.app.size[1] - 24));
    try chosen(&r, "");
    _ = press(&r, .down);
    _ = b.click(0x110, b.app.size[0] - 25, b.app.size[1] - 24);
    try chosen(&r, "/docs");
}

test "the window's corner never cuts into the margin round the strip, the save dialog's foot or the places circle" {
    const draw = zui.draw;
    const chrome: zui.surface.Chrome = .{};
    for ([_][2]f32{ .{ 660, 420 }, .{ 661, 421 }, .{ 900, 600 }, .{ 1280, 800 }, .{ 360, 240 } }) |size| {
        const w = size[0];
        const h = size[1];
        // As `draw.zig` places them (`stripRect`, `footRects`, `bar`) and draws them (`strip`,
        // `foot`, `bar`): at zui's G2 exponent the strip 8 px in, with corners of radius 8, and the
        // save dialog's name field (bottom left) and button (bottom right) 10 px in, with radius
        // 7; the places circle (top left), 14 px wide, 13 px in.
        const strip: draw.Rect = .{ .x = 8, .y = h - app_mod.strip_h - 8, .w = w - 16, .h = app_mod.strip_h };
        const foot_y = h - app_mod.foot_h + 8;
        const foot_h = app_mod.foot_h - 18;
        const g2 = draw.g2_exponent;
        const parts = [_]struct { name: []const u8, rect: draw.Rect, radius: f32, exponent: f32 = g2, at: draw.corner.Corner }{
            .{ .name = "strip", .rect = strip, .radius = 8, .at = .bottom_left },
            .{ .name = "strip", .rect = strip, .radius = 8, .at = .bottom_right },
            .{ .name = "name field", .rect = .{ .x = 10, .y = foot_y, .w = 120, .h = foot_h }, .radius = 7, .at = .bottom_left },
            .{ .name = "button", .rect = .{ .x = w - 10 - 70, .y = foot_y, .w = 70, .h = foot_h }, .radius = 7, .at = .bottom_right },
            .{ .name = "places circle", .rect = .{ .x = 13, .y = app_mod.bar_h / 2 - 7, .w = 14, .h = 14 }, .radius = 7, .exponent = draw.circle_exponent, .at = .top_left },
        };
        for ([_]draw.Scale{ .one, .{ .per120 = 150 }, .whole(2) }) |scale| {
            const window = chrome.shapeAt(.{ @trunc(w), @trunc(h) }, scale);
            for (parts) |p| {
                const b = draw.corner.band(window, draw.canvas.Shape.init(p.rect.snap(scale), scale.px(p.radius), p.exponent), p.at);
                // Along the sides the band is the content's inset. Round its corner the window's
                // curve may leave more room, never less.
                const ok = b.least >= @min(b.side_x, b.side_y) - 1e-3;
                if (!ok) std.debug.print("{d}x{d} at {d}, {s} {t}: {any}\n", .{ w, h, scale.factor(), p.name, p.at, b });
                try testing.expect(ok);
            }
        }
    }
}
