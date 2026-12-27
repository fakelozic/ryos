//! Archives: what the locked reader tells of them, what comes out, and what never may.

const std = @import("std");
const zui = @import("zui");
const archive = @import("archive.zig");
const fs = @import("shared").fs;
const drag = @import("drag_tests.zig");
const jobs = @import("jobs.zig");
const unpack = @import("unpack.zig");
const Room = @import("app_tests.zig").Room;

const linux = std.os.linux;
const cwd = linux.AT.FDCWD;
const t = std.testing;

const Rig = struct {
    r: Room,
    vars: [1:null]?[*:0]const u8,
    progress: fs.Progress = .{},

    fn init(g: *Rig) !void {
        archive.program = @import("test_paths").reader ++ "";
        g.progress = .{};
        try g.r.init();
        g.vars = .{try g.r.arena.allocator().printSentinel("HOME={s}", .{g.r.home}, 0)};
        g.r.b.app.worker.env = .{ .block = &g.vars };
    }
    fn deinit(g: *Rig) void {
        g.r.deinit();
    }
    fn run(g: *Rig, job: jobs.Job) jobs.Result {
        return jobs.run(t.allocator, g.r.b.app.trash, g.r.b.app.worker.env, job, &g.progress);
    }
    fn extract(g: *Rig, name: []const u8, x: struct { picks: jobs.Paths = &.{}, password: ?[]const u8 = null, clash: jobs.Clash = .both, look: bool = false }) !jobs.Result {
        return g.run(.{ .extract = .{ .from = try g.r.at(name), .sort = sort(name), .picks = x.picks, .password = x.password, .clash = x.clash, .look = x.look, .to = try g.r.at("out") } });
    }
    /// Waits until every folder asked for has been read.
    fn read(g: *Rig) !void {
        const app = &g.r.b.app;
        for (0..5000) |_| {
            app.hear();
            if (app.here.fetch == null) return;
            zui.os.sys.sleepNs(std.time.ns_per_ms);
        }
        return error.TooSlow;
    }
    fn settle(g: *Rig) !void {
        g.r.b.settle();
        try g.read();
    }
    fn go(g: *Rig, to: []const u8) !void {
        g.r.b.app.go(try g.r.at(to), .new);
        try g.read();
    }
    fn at(g: *Rig, want: []const u8) !void {
        try t.expectEqualStrings(if (want.len == 0) g.r.home else try g.r.at(want), g.r.b.app.here.listing.path);
    }
    fn note(g: *Rig, want: []const u8) !void {
        try t.expectEqualStrings(want, g.r.b.app.note[0..g.r.b.app.note_len]);
    }
    fn pick(g: *Rig, name: []const u8) void {
        g.r.b.app.pickNone();
        g.r.b.app.pickName(name);
    }
    fn sort(name: []const u8) archive.Sort {
        return if (std.mem.endsWith(u8, name, ".gz") and !std.mem.endsWith(u8, name, ".tar.gz")) .one else .many;
    }
    fn expectText(g: *Rig, name: []const u8, want: []const u8) !void {
        var buf: [4096]u8 = undefined;
        const fd: linux.fd_t = @intCast(try fs.ok(linux.open(try g.r.at(name), .{}, 0)));
        defer fs.close(fd);
        try t.expectEqualStrings(want, buf[0..try fs.ok(linux.read(fd, &buf, buf.len))]);
    }
    /// How many things lie in the folder `name`.
    fn count(g: *Rig, name: []const u8) !usize {
        const fd = try fs.openDir(cwd, try g.r.at(name), true);
        defer fs.close(fd);
        var names: fs.Names = .{ .fd = fd };
        var n: usize = 0;
        while (try names.next()) |_| n += 1;
        return n;
    }
    fn raw(g: *Rig, name: []const u8, comptime base64: []const u8) !void {
        const d = std.base64.standard.Decoder;
        const out = try g.r.arena.allocator().alloc(u8, try d.calcSizeForSlice(base64));
        try d.decode(out, base64);
        try g.r.file(name, out);
    }
};

const Entry = struct { name: []const u8, text: []const u8 = "", kind: u8 = '0', link: []const u8 = "", mode: u32 = 0o644 };
/// A tar file that says just what it is told to, however bad that is.
fn tar(a: std.mem.Allocator, entries: []const Entry) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (entries) |e| {
        var h: [512]u8 = @splat(0);
        @memcpy(h[0..e.name.len], e.name);
        _ = try std.fmt.bufPrint(h[100..108], "{o:0>7}", .{e.mode});
        _ = try std.fmt.bufPrint(h[108..116], "{o:0>7}", .{0});
        _ = try std.fmt.bufPrint(h[116..124], "{o:0>7}", .{0});
        _ = try std.fmt.bufPrint(h[124..136], "{o:0>11}", .{e.text.len});
        _ = try std.fmt.bufPrint(h[136..148], "{o:0>11}", .{1_700_000_000});
        h[156] = e.kind;
        @memcpy(h[157..][0..e.link.len], e.link);
        @memcpy(h[257..265], "ustar\x0000");
        @memset(h[148..156], ' ');
        var sum: u32 = 0;
        for (h) |c| sum += c;
        _ = try std.fmt.bufPrint(h[148..155], "{o:0>6}\x00", .{sum});
        try out.appendSlice(a, &h);
        try out.appendSlice(a, e.text);
        try out.appendNTimes(a, 0, (512 - e.text.len % 512) % 512);
    }
    try out.appendNTimes(a, 0, 1024);
    return out.items;
}

test "a folder becomes a zip file and comes out of it as it was" {
    var g: Rig = undefined;
    try g.init();
    defer g.deinit();
    const a = g.r.arena.allocator();
    for ([_][]const u8{ "out", "trip", "trip/día 語", "trip/empty" }) |d| _ = try fs.ok(linux.mkdir(try g.r.at(d), 0o755));
    try g.r.file("trip/día 語/note.txt", "hello");
    try g.r.file("trip/run.sh", "#!/bin/sh");
    _ = try fs.ok(linux.chmod(try g.r.at("trip/run.sh"), 0o755));
    _ = try fs.ok(linux.symlink("run.sh", try g.r.at("trip/again")));
    var packed_ = g.run(.{ .pack = .{ .from = &.{try g.r.at("trip")}, .to = try a.dupeSentinel(u8, g.r.home, 0), .name = "trip.zip" } });
    defer packed_.deinit();
    try t.expectEqual(1, packed_.worked);
    try t.expectEqualStrings(try g.r.at("trip.zip"), packed_.places[0]);

    // What is in it, without unpacking.
    const x: *archive.Index = try .load(try g.r.at("trip.zip"), .many, &g.progress.stop);
    defer x.release();
    try t.expect(x.fresh());
    var l = try x.listing(t.allocator, g.r.b.app.types, "trip");
    defer l.deinit();
    try t.expectEqual(4, l.items.len);
    for (l.items) |i| if (std.mem.eql(u8, i.name, "día 語")) {
        try t.expect(i.folder);
        try t.expectEqual(1, i.inside);
    } else if (std.mem.eql(u8, i.name, "run.sh")) try t.expectEqual(9, i.size);
    try t.expectEqual(5, x.weigh(&.{"trip/día 語"}));

    // It has one folder, which needs no other around it.
    var r = try g.extract("trip.zip", .{});
    defer r.deinit();
    try t.expectEqual(0, r.trouble.count);
    try t.expectEqualStrings(try g.r.at("out/trip"), r.places[0]);
    try g.expectText("out/trip/día 語/note.txt", "hello");
    try t.expectEqual(0o755, (try fs.info(cwd, try g.r.at("out/trip/run.sh"))).mode & 0o777);
    try t.expect((try fs.info(cwd, try g.r.at("out/trip/again"))).is(linux.S.IFLNK));
    try t.expectEqual(0, try g.count("out/trip/empty"));

    // Once more: both stay. And only one thing of it, over one that is there.
    var second = try g.extract("trip.zip", .{});
    defer second.deinit();
    try t.expectEqualStrings(try g.r.at("out/trip (2)"), second.places[0]);
    try g.r.file("out/note.txt", "old");
    var one = try g.extract("trip.zip", .{ .picks = &.{"trip/día 語/note.txt"}, .clash = .replace });
    defer one.deinit();
    try g.expectText("out/note.txt", "hello");
    try t.expect(one.steps[0] == .discarded);
    // Nothing of the work itself stays behind.
    try t.expectEqual(3, try g.count("out"));
}

test "nothing in an archive gets out of the folder it is unpacked to" {
    var g: Rig = undefined;
    try g.init();
    defer g.deinit();
    const a = g.r.arena.allocator();
    for ([_][]const u8{ "out", "secret" }) |d| _ = try fs.ok(linux.mkdir(try g.r.at(d), 0o755));
    try g.r.file("secret/key", "mine");
    try g.r.file("bad.tar", try tar(a, &.{
        .{ .name = "ok.txt", .text = "fine", .mode = 0o4777 },
        .{ .name = "../up.txt", .text = "bad" },
        .{ .name = "a/../../up.txt", .text = "bad" },
        // A place on the disk is one below the folder.
        .{ .name = "/etc/rooted", .text = "in here" },
        // Through a link of its own.
        .{ .name = "door", .kind = '2', .link = "../secret" },
        .{ .name = "door/planted", .text = "bad" },
        // Another name for a file that is outside, or behind the link.
        .{ .name = "hard1", .kind = '1', .link = "../secret/key" },
        .{ .name = "hard2", .kind = '1', .link = "door/key" },
        .{ .name = "hard3", .kind = '1', .link = "ok.txt" },
        // A disk, and a pipe.
        .{ .name = "disk", .kind = '4' },
        .{ .name = "pipe", .kind = '6' },
        // Written through the hard link, it would change the file of the other name.
        .{ .name = "hard3", .text = "new" },
    }));
    var r = try g.extract("bad.tar", .{});
    defer r.deinit();
    try t.expectEqual(1, r.places.len);
    try t.expectEqualStrings(try g.r.at("out/bad"), r.places[0]);
    try t.expectEqual(7, r.trouble.count);
    try g.expectText("out/bad/ok.txt", "fine");
    try g.expectText("out/bad/hard3", "new");
    try g.expectText("out/bad/etc/rooted", "in here");
    try t.expectEqual(0o777, (try fs.info(cwd, try g.r.at("out/bad/ok.txt"))).mode & 0o7777);
    try g.expectText("secret/key", "mine");
    try t.expectEqual(1, try g.count("secret"));
    try t.expectEqual(1, try g.count("out"));
    try t.expect(!fs.exists(cwd, try g.r.at("up.txt")) and !fs.exists(cwd, try g.r.at("out/up.txt")));
}

test "a damaged archive says so, and gives what is whole" {
    var g: Rig = undefined;
    try g.init();
    defer g.deinit();
    const a = g.r.arena.allocator();
    _ = try fs.ok(linux.mkdir(try g.r.at("out"), 0o755));
    try g.r.file("text.zip", "this is no zip file at all");
    try g.r.file("none.zip", "");
    for ([_][]const u8{ "text.zip", "none.zip" }) |name| {
        var r = try g.extract(name, .{});
        defer r.deinit();
        try t.expectEqual(0, r.worked);
        try t.expectEqual(error.Damaged, r.trouble.err);
        try t.expectEqual(0, try g.count("out"));
        if (archive.Index.load(try g.r.at(name), .many, &g.progress.stop)) |x| x.release() else |err| try t.expectEqual(error.Damaged, err);
    }
    // A download that broke off.
    const good = try tar(a, &.{ .{ .name = "one", .text = "1" }, .{ .name = "two", .text = &@as([5000]u8, @splat('x')) } });
    try g.r.file("cut.tar", good[0..3000]);
    var cut = try g.extract("cut.tar", .{});
    defer cut.deinit();
    try t.expectEqual(1, cut.trouble.count);
    try t.expectEqualStrings("two", cut.trouble.name());
    try t.expectEqual(1, try g.count("out"));
    try g.expectText("out/one", "1");
    // One byte of a file is wrong: that file is left out.
    var both: std.ArrayList(u8) = .empty;
    try g.r.file("one.txt", "the first file");
    try g.r.file("two.txt", "the second file");
    const home = try a.dupeSentinel(u8, g.r.home, 0);
    var p = g.run(.{ .pack = .{ .from = &.{ try g.r.at("one.txt"), try g.r.at("two.txt") }, .to = home, .name = "both.zip" } });
    defer p.deinit();
    try both.resize(a, 4096);
    const fd: linux.fd_t = @intCast(try fs.ok(linux.open(try g.r.at("both.zip"), .{ .ACCMODE = .RDWR }, 0)));
    defer fs.close(fd);
    both.items.len = try fs.ok(linux.read(fd, both.items.ptr, both.items.len));
    const at = std.mem.findLast(u8, both.items, "PK\x07\x08").? - 6;
    _ = try fs.ok(linux.pwrite(fd, &.{both.items[at] ^ 0x55}, 1, @intCast(at)));
    var r = try g.extract("both.zip", .{});
    defer r.deinit();
    try t.expectEqual(1, r.trouble.count);
    try t.expectEqual(error.Damaged, r.trouble.err);
    try t.expectEqualStrings("two.txt", r.trouble.name());
    try g.expectText("out/one.txt", "the first file");
    try t.expectEqual(2, try g.count("out"));
}

test "a password is asked for, and what can't be opened at all says why" {
    var g: Rig = undefined;
    try g.init();
    defer g.deinit();
    _ = try fs.ok(linux.mkdir(try g.r.at("out"), 0o755));
    try g.raw("locked.zip", @embedFile("test/locked.zip.b64"));
    try g.raw("aes.zip", @embedFile("test/aes.zip.b64"));
    try g.raw("hidden.7z", @embedFile("test/hidden.7z.b64"));
    for ([_][]const u8{ "locked.zip", "aes.zip" }) |name| {
        // Its names can be seen by anybody.
        const x: *archive.Index = try .load(try g.r.at(name), .many, &g.progress.stop);
        defer x.release();
        try t.expectEqualStrings("plan.txt", x.entries[0].name);
        for ([_]?[]const u8{ null, "wrong" }) |p| {
            var r = try g.extract(name, .{ .password = p });
            defer r.deinit();
            try t.expect(r.locked != null and r.wrong == (p != null));
            try t.expectEqual(0, r.trouble.count);
            try t.expectEqual(0, try g.count("out"));
        }
        var r = try g.extract(name, .{ .password = "open sesame", .clash = .replace });
        defer r.deinit();
        try t.expect(r.locked == null);
        try g.expectText("out/plan.txt", "a secret plan\n");
        _ = try fs.ok(linux.unlink(try g.r.at("out/plan.txt")));
    }
    try t.expectError(error.Secret, archive.Index.load(try g.r.at("hidden.7z"), .many, &g.progress.stop));
}

test "one packed file gets its own name back, and a file to look at can't be changed" {
    var g: Rig = undefined;
    try g.init();
    defer g.deinit();
    _ = try fs.ok(linux.mkdir(try g.r.at("out"), 0o755));
    try g.raw("letter.txt.gz", @embedFile("test/letter.txt.gz.b64"));
    var r = try g.extract("letter.txt.gz", .{});
    defer r.deinit();
    try t.expectEqualStrings(try g.r.at("out/letter.txt"), r.places[0]);
    try g.expectText("out/letter.txt", "Dear all\n");
    const x: *archive.Index = try .load(try g.r.at("letter.txt.gz"), .one, &g.progress.stop);
    defer x.release();
    try t.expectEqualStrings("letter.txt", x.entries[0].name);

    var look = try g.extract("letter.txt.gz", .{ .look = true });
    defer look.deinit();
    try t.expect(look.look and look.steps.len == 0);
    try t.expect(fs.isIn(look.places[0], try g.r.at(".cache/buzz/opened")));
    try t.expect(std.mem.endsWith(u8, look.places[0], "/letter.txt/letter.txt"));
    try t.expectEqual(0o444, (try fs.info(cwd, look.places[0])).mode & 0o777);
}

test "names from an archive never lead upwards" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][2]?[]const u8{ .{ "a/b", "a/b" }, .{ "./a//b/", "a/b" }, .{ "/etc/x", "etc/x" }, .{ "..", null }, .{ "a/../b", null }, .{ "./", null }, .{ "", null }, .{ "a\x00b", null }, .{ "..a/b..", "..a/b.." } }) |x| {
        const got = try archive.clean(a, x[0].?);
        if (x[1]) |w| try t.expectEqualStrings(w, got.?) else try t.expect(got == null);
    }
    try t.expectEqualStrings("release-1.4", archive.stem("release-1.4.tar.gz"));
    try t.expectEqualStrings(".zip", archive.stem(".zip"));
}

test "stopping ends an unpacking at once, and nothing of it stays" {
    var g: Rig = undefined;
    try g.init();
    defer g.deinit();
    const a = g.r.arena.allocator();
    _ = try fs.ok(linux.mkdir(try g.r.at("out"), 0o755));
    try g.r.file("a.tar", try tar(a, &.{.{ .name = "one", .text = "x" }}));
    const fd = try fs.openDir(cwd, try g.r.at("out"), true);
    defer fs.close(fd);
    var trouble: fs.Trouble = .{};
    var w: fs.Work = .{ .progress = &g.progress, .trouble = &trouble, .buffer = &.{} };
    g.progress.end();
    try t.expectError(error.Stopped, unpack.extract(t.allocator, &w, .{ .file = try g.r.at("a.tar"), .sort = .many }, fd));
    try t.expectEqual(0, try g.count("out"));
}

test "an archive is gone into like a folder, and out of again" {
    var g: Rig = undefined;
    try g.init();
    defer g.deinit();
    const a = g.r.arena.allocator();
    const app = &g.r.b.app;
    try g.r.file("docs/release.tar", try tar(a, &.{ .{ .name = "assets/fonts/one.ttf", .text = "font" }, .{ .name = "assets/cover.png", .text = "12345" }, .{ .name = "read.me", .text = "hi" } }));
    try g.go("docs");
    g.pick("release.tar");
    g.r.b.key(.enter, false);
    try g.read();
    try g.at("docs/release.tar");
    try g.r.shows("assets|read.me");
    try t.expect(app.inArchive() and app.isVirtual());
    try t.expectEqual(2, app.here.listing.items[0].inside);
    try t.expectEqual(.places, app.layout().panes);
    try t.expect(app.layout().extract != null and app.layout().new_folder == null);
    try g.r.b.apart();
    try drag.paint(&g.r.b);
    // Further in, it isn't read again.
    app.go(try g.r.at("docs/release.tar/assets"), .new);
    try t.expect(app.here.fetch == null);
    try g.r.shows("fonts|cover.png");
    var buf: [@import("draw.zig").max_crumbs]@import("draw.zig").Crumb = undefined;
    const way = @import("draw.zig").trail(app, &buf);
    try t.expectEqualStrings("assets", way[way.len - 1].words);
    try t.expectEqualStrings("release.tar", way[way.len - 2].words);
    app.up();
    try g.r.shows("[assets]|read.me");
    app.up();
    try g.at("docs");
    try t.expect(!app.inArchive());
    try g.r.shows("deep|notes.txt|[release.tar]");
    app.go(try g.r.at("docs/release.tar/assets"), .new);
    try g.read();
    // It is another one now, without that folder: its top is shown. Then it goes altogether.
    try g.r.file("docs/new", try tar(a, &.{.{ .name = "only", .text = "x" }}));
    _ = try fs.ok(linux.rename(try g.r.at("docs/new"), try g.r.at("docs/release.tar")));
    app.reload();
    try g.read();
    try g.at("docs/release.tar");
    try g.r.shows("only");
    _ = try fs.ok(linux.unlink(try g.r.at("docs/release.tar")));
    app.reload();
    try g.read();
    try g.at("docs");
    // One that can't be read isn't shown.
    try g.r.file("docs/bad.zip", "nothing");
    app.reload();
    try g.go("docs/bad.zip");
    try g.at("docs");
    try g.note("Can't open bad.zip: the archive is damaged");
}

test "what is in an archive comes out by the button, by copying and by dragging, and is not changed there" {
    var g: Rig = undefined;
    try g.init();
    defer g.deinit();
    const a = g.r.arena.allocator();
    const app = &g.r.b.app;
    try g.r.file("docs/release.tar", try tar(a, &.{ .{ .name = "assets/fonts/one.ttf", .text = "font" }, .{ .name = "assets/notes.txt", .text = "new" } }));
    try g.go("docs/release.tar");
    // Everything: it has one folder, which lies beside it then.
    _ = app.act(.extract);
    try g.settle();
    try g.note("Extracted release.tar to docs");
    try g.expectText("docs/assets/notes.txt", "new");
    _ = app.act(.undo);
    try g.settle();
    try t.expect(!g.r.has("docs/assets"));
    // One file, whose name is taken there.
    try g.go("docs/release.tar/assets");
    g.pick("notes.txt");
    _ = app.act(.extract);
    try t.expectEqualStrings("notes.txt is already in docs", app.ask.?.words[0..app.ask.?.len]);
    _ = app.act(.{ .answer = 1 });
    try g.settle();
    try g.expectText("docs/notes.txt", "new");
    // Pasted elsewhere, and into itself, where nothing happens.
    const paths = try app.pickedPaths(a);
    app.bring(try g.r.at("music"), paths, false);
    try g.settle();
    try g.expectText("music/notes.txt", "new");
    app.bring(try g.r.at("docs/release.tar"), &.{try g.r.at("photo 2.jpg")}, true);
    try g.settle();
    try t.expect(g.r.has("photo 2.jpg"));
    for ([_]@import("app.zig").Act{ .cut, .rename, .discard }) |x| {
        app.note_len = 0;
        try t.expectEqual(.nothing, app.act(x));
        try g.note("Extract it first: nothing can be changed in an archive");
        try t.expect(app.editing == .no and !app.worker.busy());
    }
    try drag.take(&g.r.b, "fonts");
    try t.expect(app.drag.?.inside and app.drag.?.stuck);
    app.letGo();
    // To look at it, a copy that can't be written to is made in the cache.
    g.pick("notes.txt");
    try t.expectEqual(.nothing, app.act(.open));
    try g.settle();
    try t.expectEqual(1, app.looks.items.len);
    try t.expect(fs.isIn(app.looks.items[0], try g.r.at(".cache/buzz/opened")));
}

test "a password card opens for an archive that has one, again when it was wrong, and goes when it was right" {
    var g: Rig = undefined;
    try g.init();
    defer g.deinit();
    const app = &g.r.b.app;
    try g.raw("docs/locked.zip", @embedFile("test/locked.zip.b64"));
    try g.go("docs");
    g.pick("locked.zip");
    _ = app.act(.extract);
    try g.settle();
    try t.expectEqualStrings("locked.zip", app.unlock.?.name);
    try drag.paint(&g.r.b);
    g.r.b.write("guess");
    g.r.b.key(.enter, false);
    try t.expect(app.unlock == null);
    try g.settle();
    try t.expect(app.unlock.?.state == .wrong and app.unlock.?.len == 0);
    g.r.b.write("open sesame");
    g.r.b.key(.enter, false);
    try g.settle();
    try t.expect(app.unlock == null and app.sealed == null);
    try g.expectText("docs/plan.txt", "a secret plan\n");
}

test "Compress makes a zip file beside what is picked" {
    var g: Rig = undefined;
    try g.init();
    defer g.deinit();
    const app = &g.r.b.app;
    g.pick("docs");
    _ = app.act(.compress);
    try g.settle();
    try g.r.shows("docs|music|[docs.zip]|notes.txt|photo 2.jpg|photo 10.jpg");
    for (app.here.listing.items) |*i| i.picked = std.mem.startsWith(u8, i.name, "photo");
    _ = app.act(.compress);
    try g.settle();
    try t.expect(g.r.has("Archive.zip"));
    g.pick("photo 2.jpg");
    _ = app.act(.compress);
    try g.settle();
    try t.expect(g.r.has("photo 2.zip"));
    // They come out again under the names they had.
    try g.go("Archive.zip");
    try g.r.shows("photo 2.jpg|photo 10.jpg");
}

test "every kind of file that Buzz says it opens is an archive it can read" {
    const text = @embedFile("buzz_desktop");
    const from = std.mem.find(u8, text, "MimeType=").? + "MimeType=".len;
    var kinds = std.mem.tokenizeScalar(u8, std.mem.sliceTo(text[from..], '\n'), ';');
    var n: usize = 0;
    while (kinds.next()) |k| if (!std.mem.eql(u8, k, "inode/directory")) {
        try t.expect(archive.sortOf(k) != .no);
        n += 1;
    };
    try t.expect(n > 10);
}
