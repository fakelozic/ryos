//! Tests of the engine with made-up folders and names.

const std = @import("std");
const match = @import("match.zig");
const names = @import("names.zig");
const search = @import("search.zig");
const refresh = @import("refresh.zig");
const App = @import("apps.zig").App;
const Picks = @import("picks.zig").Picks;
const things = @import("things.zig");
const Server = @import("serve.zig").Server;
const t = std.testing;

test "a word counts most where a name starts, least in the middle" {
    const cases = [_]struct { []const u8, []const u8, i32 }{
        .{ "noon", "noon", match.whole },                 .{ "Report.md", "report", match.whole },
        .{ "report.tar.gz", "report", match.first_word }, .{ "report-2026.md", "report", match.first_word },
        .{ "reports", "report", match.front },            .{ "my report.md", "report", match.full_word },
        .{ "myReport.md", "report", match.full_word },    .{ "my-reports", "report", match.word_front },
        .{ "unreported", "report", match.inside },        .{ "catalog-log.txt", "log", match.full_word },
        .{ "v12", "12", match.full_word },                .{ "note", "e", 5 },
        .{ "note", "x", 0 },                              .{ "no", "note", 0 },
        .{ "", "note", 0 },
    };
    for (cases) |c| try t.expectEqual(c[2], match.place(c[0], c[1]));
}

test "words are cut at spaces and slashes" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w: match.Words = try .of(a, "  Zui/SRC  main ");
    try t.expectEqual(3, w.count);
    for ([_][]const u8{ "zui", "src", "main" }, w.slice()) |x, y| try t.expectEqualStrings(x, y);
    try t.expectEqual(7, w.bits());
    try t.expectEqual(0, (try match.Words.of(a, " / ")).count);
    const many: match.Words = try .of(a, "a b c d e f g h i j");
    try t.expectEqual(8, many.count);
    try t.expectEqual(255, many.bits());
}

test "first letters and slips" {
    try t.expect(match.initials("Visual Studio Code", "vsc"));
    try t.expect(match.initials("LibreOffice Calc", "loc"));
    try t.expect(!match.initials("Visual Studio Code", "vsx"));
    try t.expect(!match.initials("Firefox", "f"));
    for ([_][]const u8{ "fierfox", "firfox", "firrefox", "fitefox" }) |w| try t.expect(match.slip("Firefox", w));
    try t.expect(match.slip("System Settings", "setings"));
    for ([_][]const u8{ "firreefox", "fire1234" }) |w| try t.expect(!match.slip("Firefox", w));
    try t.expect(!match.slip("Fir", "firefox"));
}

test "folders of other machines are known" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const text = "/dev/sda1 / ext4 rw 0 0\nportal /home/me/doc fuse.portal rw 0 0\nx:/y /home/me/My\\040Phone nfs4 rw 0 0\n/dev/sdb /home/me/usb ext4 rw 0 0\n/dev/sdc /home/me/win fuseblk rw 0 0\ny /home/meme/a cifs rw 0 0\ny /home/me cifs rw 0 0\n\nbad\nbad line\nz /home/me/z cifs";
    const far = try refresh.farPlaces(arena.allocator(), text, "/home/me");
    try t.expectEqual(3, far.len);
    for ([_][]const u8{ "/home/me/doc", "/home/me/My Phone", "/home/me/z" }, far) |x, y| try t.expectEqualStrings(x, y);
}

test "an app from its file" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = App.parse("/a/tally.desktop", "# x\n[Desktop Entry]\nType=Application\nName=Tally\nName[de]=Rechner\nGenericName = Calculator\nKeywords=math;sum;\nIcon=tally\nExec=/usr/bin/tally %U\n[Desktop Action new]\nName=New\n", "KDE").?;
    try t.expectEqualStrings("Tally", x.name);
    try t.expectEqualStrings("tally", x.program);
    try t.expect(x.score(&try .of(a, "tal"), false) > x.score(&try .of(a, "calc"), false));
    for ([_][]const u8{ "calc", "tally sum" }) |w| try t.expect(x.score(&try .of(a, w), false) > 0);
    for ([_][]const u8{ "tally zzz", "tlaly" }) |w| try t.expectEqual(0, x.score(&try .of(a, w), false));
    try t.expect(x.score(&try .of(a, "tlaly"), true) > 0);
    const h = "[Desktop Entry]\nType=Application\nName=X\nExec=x\n";
    try t.expect(App.parse("/a", h ++ "NoDisplay=true\n", "KDE") == null);
    try t.expect(App.parse("/a", h ++ "OnlyShowIn=GNOME;XFCE;\n", "KDE") == null);
    try t.expect(App.parse("/a", h ++ "OnlyShowIn=GNOME;KDE;\n", "KDE") != null);
    try t.expect(App.parse("/a", h ++ "NotShowIn=KDE\n", "plasma:KDE") == null);
    try t.expect(App.parse("/a", h ++ "Type=Link\n", "KDE") == null);
    try t.expect(App.parse("/a", "", "") == null);
    try t.expect(App.parse("/a", "[Desktop Entry]\n=\n==\nName\nType=Application\nExec=\nName=Y", "") == null);
}

/// Settings with a few of its switches, a mouse app, and what was picked before.
const Inside = struct {
    a: std.mem.Allocator,
    s: Server,

    fn make(a: std.mem.Allocator, picks: []const u8) !Inside {
        const all = try a.dupe(App, &.{
            .{ .path = "/a/ryo-settings.desktop", .name = "Settings", .words = "preferences;wallpaper;", .icon = "gear" },
            .{ .path = "/a/mousepad.desktop", .name = "Mousepad", .icon = "pad" },
        });
        var list: std.ArrayList(things.Thing) = .empty;
        try things.parse(a, &list, &all[0], "mouse/wheel\tScroll speed\tMouse\tfast slow\nmouse/shake\tShake to find the pointer\tMouse\tcursor large lost\n" ++
            "look/mode\tMode\tAppearance\ttheme dark light\nmouse\tMouse\tMouse\n" ++
            // Nothing that could be used.
            "\tnothing\tx\n\t\t\t\nalone\nx\t\ty\tz\na\x00b\tn\tp\n\n" ++
            "clip/on\tKeep what I copy\tClipboard\tmouse history\nclip/most\tMost\tClipboard\tmouse\nclip/stay\tStay\tClipboard\tmouse");
        return .{ .a = a, .s = .{ .gpa = t.allocator, .apps = all, .things = list.items, .picks = try .parse(t.allocator, picks) } };
    }
    fn deinit(q: *Inside) void {
        q.s.picks.deinit();
    }
    fn rows(q: *const Inside, typed: []const u8) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (try q.s.answer(q.a, null, typed, 40, 1000)) |r| try out.print(q.a, "{s}{s}", .{ if (out.items.len > 0) ", " else "", if (r.kind == .thing) r.path[std.mem.findScalar(u8, r.path, '#').? + 1 ..] else r.title });
        return out.items;
    }
};

test "a switch inside an app is found by its name, its place, and what people call it" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var q: Inside = try .make(arena.allocator(), "");
    defer q.deinit();
    try t.expectEqual(7, q.s.things.len);
    for ([_][2][]const u8{
        .{ "scroll", "mouse/wheel" },
        .{ "dark", "look/mode" },
        .{ "cursor lost", "mouse/shake" },
        .{ "settings dark", "look/mode" },
        // The app itself, and none of its parts.
        .{ "settings", "Settings" },
        .{ "wallpaper", "Settings" },
        // A name before an app that only begins so, and no more than four.
        .{ "mouse", "mouse, Mousepad, mouse/wheel, mouse/shake, clip/most" },
        .{ "scrol", "mouse/wheel" },
        .{ "scrlol", "mouse/wheel" },
        .{ "scroll zzz", "" },
    }) |c| {
        errdefer std.debug.print("\"{s}\"\n", .{c[0]});
        try t.expectEqualStrings(c[1], try q.rows(c[0]));
    }
    const row = (try q.s.answer(q.a, null, "scroll", 40, 1000))[0];
    try t.expectEqualStrings("/a/ryo-settings.desktop#mouse/wheel", row.path);
    try t.expectEqualStrings("gear", row.icon);
    try t.expectEqualStrings("Settings · Mouse", row.place);
}

test "a switch that was picked comes first the next time, and one that is gone is left out" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var q: Inside = try .make(arena.allocator(), "1 900 /a/ryo-settings.desktop#mouse/shake\n1 800 /a/ryo-settings.desktop#no/more\n1 700 /a/mousepad.desktop\n");
    defer q.deinit();
    try t.expectEqualStrings("mouse/shake, Mousepad", try q.rows(""));
    // The one that is gone isn't there. "Mode" is a slip of the finger away.
    try t.expectEqualStrings("look/mode", try q.rows("more"));
    try t.expectEqualStrings("Mousepad, mouse, mouse/shake, mouse/wheel, clip/most", try q.rows("mouse"));
}

test "picks are kept, the newest first" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var picks: Picks = try .parse(t.allocator, "3 100 /a b\n1 50 /c\nrubbish\n0 1 /z\n1 2 relative\n99999999999999999999 1 /q\n1 5 ");
    defer picks.deinit();
    try t.expectEqual(2, picks.all.items.len);
    try picks.remember("/c", 200);
    try t.expectEqualStrings("2 200 /c\n3 100 /a b\n", try picks.text(arena.allocator()));
    try picks.remember("/new\nline", 300);
    try picks.remember("", 300);
    try t.expectEqual(2, picks.all.items.len);
    for (0..400) |i| try picks.remember(try arena.allocator().print("/many/{d}", .{i}), 400);
    try t.expectEqual(300, picks.all.items.len);
    try t.expectEqualStrings("/many/399", picks.all.items[0].path);
}

/// A small home folder, read for real: ~ holds a.txt, notes/ and b; notes holds plan.md and old/; old holds plan.txt.
const Home = struct {
    a: std.mem.Allocator,
    tmp: std.testing.TmpDir,
    root: [:0]const u8,

    fn make(a: std.mem.Allocator) !Home {
        var tmp = t.tmpDir(.{});
        const root = try a.printSentinel("{s}/.zig-cache/tmp/{s}/home", .{ try std.process.currentPathAlloc(t.io, a), tmp.sub_path }, 0);
        const h: Home = .{ .a = a, .tmp = tmp, .root = root };
        try tmp.dir.createDirPath(t.io, "home/notes/old");
        for ([_][]const u8{ "a.txt", "b", "notes/plan.md", "notes/old/plan.txt" }) |p| try h.touch(p);
        return h;
    }
    fn at(h: *const Home, path: []const u8) ![]const u8 {
        return h.a.print("home/{s}", .{path});
    }
    fn touch(h: *const Home, path: []const u8) !void {
        try h.tmp.dir.writeFile(t.io, .{ .sub_path = try h.at(path), .data = "x" });
    }
    /// The file of names, and whether the old one says the same. All is taken to be long settled.
    fn read(h: *const Home, far: []const []const u8, before: []const u8) !struct { []const u8, bool, usize } {
        const now: i64 = @intCast(@divTrunc(std.Io.Clock.real.now(t.io).nanoseconds, std.time.ns_per_s));
        const r: refresh.Read = try .all(h.a, h.root, far, before, now + 100);
        const f = try h.tmp.dir.createFile(t.io, "names", .{});
        defer f.close(t.io);
        const len = try r.write(h.a, f.handle);
        const b = try h.tmp.dir.readFileAlloc(t.io, "names", h.a, .limited(1 << 20));
        try t.expectEqual(b.len, len);
        try t.expect(names.Layout.of(b).?.whole());
        var again: usize = 0;
        for (r.parts) |p| for (p.pieces.items) |x| {
            again += @intFromBool(x.from == .part);
        };
        return .{ b, r.same(), again };
    }
};
fn paths(a: std.mem.Allocator, b: []const u8, typed: []const u8) ![]const u8 {
    const n = try search.Names.of(a, b) orelse return "";
    var out: std.ArrayList(u8) = .empty;
    const top = try search.best(a, &n, &try .of(a, typed));
    for (top) |h| try out.print(a, "{s} ", .{try n.l.path(a, n.l.folderOf(h.at()), n.l.nameAt(h.at()))});
    return out.items;
}

test "names are read, written and found, and a broken file is refused or read without harm" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h: Home = try .make(a);
    defer h.tmp.cleanup();
    const good, _, _ = try h.read(&.{}, "");
    const cases = [_][2][]const u8{ .{ "plan", "R/notes/plan.md R/notes/old/plan.txt " }, .{ "old plan", "R/notes/old/plan.txt " }, .{ "PLAN txt", "R/notes/old/plan.txt " }, .{ "notes", "R/notes " }, .{ "b", "R/b " }, .{ "a.txt", "R/a.txt " }, .{ "nothing", "" } };
    for (cases) |c| try t.expectEqualStrings(try std.mem.replaceOwned(u8, a, c[1], "R", h.root), try paths(a, good, c[0]));
    for (0..good.len) |n| try t.expect(names.Layout.of(good[0..n]) == null);
    const bad = try a.dupe(u8, good);
    var in: std.heap.ArenaAllocator = .init(t.allocator);
    defer in.deinit();
    for (0..good.len) |i| for ([_]u8{ 0, 1, 47, 128, 255 }) |v| {
        if (v == good[i]) continue;
        bad[i] = v;
        if (names.Layout.of(bad)) |l| try t.expect(!l.whole());
        for ([_][]const u8{ "p", "old plan" }) |w| _ = try paths(in.allocator(), bad, w);
        _ = in.reset(.retain_capacity);
        bad[i] = good[i];
    };
}

test "only what changed is read again, and it comes to the same as reading everything" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h: Home = try .make(a);
    defer h.tmp.cleanup();
    const d = h.tmp.dir;
    const io = t.io;
    var old, _, const first = try h.read(&.{}, "");
    try t.expectEqual(3, first);
    for (0..13) |step| {
        // How many folders have to be read again for it.
        const most: usize = switch (step) {
            0 => 0,
            1 => blk: {
                try h.touch("notes/new.md");
                break :blk 1;
            },
            2 => blk: {
                try d.deleteFile(io, "home/notes/old/plan.txt");
                break :blk 1;
            },
            3 => blk: {
                try d.rename("home/a.txt", d, "home/notes/z.txt", io);
                break :blk 2;
            },
            4 => blk: {
                try d.createDirPath(io, "home/notes/one/two/three");
                try h.touch("notes/one/two/three/deep.md");
                break :blk 4;
            },
            5 => blk: {
                try d.createDirPath(io, "home/notes/.git");
                break :blk 1;
            },
            6 => blk: {
                try d.rename("home/notes", d, "home/build", io);
                break :blk 8;
            },
            7 => blk: {
                try d.deleteTree(io, "home/build/.git");
                break :blk 1;
            },
            8 => blk: {
                try h.touch("build/one/CACHEDIR.TAG");
                break :blk 1;
            },
            9 => blk: {
                try d.deleteFile(io, "home/build/one/CACHEDIR.TAG");
                break :blk 4;
            },
            10 => blk: {
                try d.deleteTree(io, "home/build/one");
                try h.touch("build/one");
                break :blk 1;
            },
            11 => blk: {
                try d.deleteTree(io, "home/build/old");
                try d.symLink(io, "../..", "home/build/old", .{});
                break :blk 1;
            },
            else => blk: {
                try d.deleteTree(io, "home/build");
                break :blk 1;
            },
        };
        const new, const same, const again = try h.read(&.{}, old);
        const all, _, _ = try h.read(&.{}, "");
        try t.expectEqualSlices(u8, all, new);
        try t.expectEqual(step == 0, same);
        try t.expect(again <= most);
        old = new;
    }
}

test "a folder that gets other flags goes where a full reading has it" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h: Home = try .make(a);
    defer h.tmp.cleanup();
    for ([_][]const u8{ "home/p/.git", "home/q", "home/r/.git", "home/s" }) |p| try h.tmp.dir.createDirPath(t.io, p);
    var old, _, _ = try h.read(&.{}, "");
    for ([_][]const u8{ "home/p/.git", "home/r/.git" }) |p| {
        try h.tmp.dir.deleteTree(t.io, p);
        old, _, const again = try h.read(&.{}, old);
        try t.expectEqual(1, again);
        try t.expectEqualSlices(u8, (try h.read(&.{}, ""))[0], old);
    }
}

test "a file that is damaged, or of another home, isn't used again" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h: Home = try .make(a);
    defer h.tmp.cleanup();
    const good, _, _ = try h.read(&.{}, "");
    const bad = try a.dupe(u8, good);
    var i: usize = 0;
    while (i < good.len) : (i += 7) {
        bad[i] ^= 4;
        const new, const same, _ = try h.read(&.{}, bad);
        bad[i] = good[i];
        try t.expect(!same);
        try t.expectEqualSlices(u8, good, new);
    }
    const old_place = try a.print("{s}/notes/old", .{h.root});
    const without, const same, _ = try h.read(&.{old_place}, good);
    try t.expect(!same);
    try t.expectEqualStrings("", try paths(a, without, "txt plan"));
    _, const again, _ = try h.read(&.{old_place}, without);
    try t.expect(again);
    const back, _, _ = try h.read(&.{}, without);
    try t.expectEqualSlices(u8, good, back);
}

test "what is best is found wherever it is" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h: Home = try .make(a);
    defer h.tmp.cleanup();
    // Many that are as good, and few that are better behind them.
    for (0..300) |i| try h.touch(try a.print("xe{d:0>3}", .{i}));
    try h.tmp.dir.createDirPath(t.io, "home/notes/old/e");
    try h.touch("notes/old/E.txt");
    const b, _, _ = try h.read(&.{}, "");
    const found = try paths(a, b, "e");
    try t.expect(std.mem.startsWith(u8, found, try a.print("{0s}/notes/old/e {0s}/notes/old/E.txt {0s}/notes {0s}/xe000 {0s}/xe001 ", .{h.root})));
    try t.expectEqual(96, std.mem.countScalar(u8, found, ' '));
}
