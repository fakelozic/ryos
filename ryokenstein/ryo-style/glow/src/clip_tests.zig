//! The clipboard history as a whole, without a window program: what apps do is said by hand.

const std = @import("std");
const zui = @import("zui");
const file = @import("clip_file.zig");
const clip_mod = @import("clip.zig");
const work_mod = @import("clip_work.zig");
const prefs = @import("prefs.zig");
const App = @import("app.zig").App;
const Item = clip_mod.Item;
const sys = zui.os.sys;
const private_file = zui.os.private_file;
const t = std.testing;

pub fn thing(gpa: std.mem.Allocator, what: file.What, bytes: []const u8, beside: ?file.Part) !work_mod.Made {
    var parts: [2]file.Part = .{ .{ .kind = switch (what) {
        .text => .text,
        .files => .uris,
        .picture => .png,
    }, .bytes = bytes }, undefined };
    if (beside) |b| parts[1] = b;
    const size = file.head_size + bytes.len + if (beside) |b| b.bytes.len else 0;
    const all = try file.pack(work_mod.roomFor(gpa, size), what, .{ 0, 0 }, parts[0..if (beside == null) 1 else 2]);
    return .{ .facts = file.facts(all, all.len).?, .blob = try .make(gpa, all), .words = try file.wordsOf(gpa, what, bytes) };
}

/// An app copies a text, and it is read at once.
pub fn copy(app: *App, words: []const u8) !void {
    app.clip.heard(app, .there);
    app.clip.made(app, app.clip.turn, try thing(app.gpa, .text, words, null));
}

const Desk = struct {
    app: App,
    home: sys.Path,

    fn init(d: *Desk, name: []const u8) !void {
        d.home = try private_file.testing_dir.make(name);
        d.app = try .init(t.allocator, .empty);
        d.app.store.now = .{};
        d.app.clip = .init(t.allocator, d.app.choices());
    }
    fn deinit(d: *Desk) void {
        d.app.deinit();
        private_file.testing_dir.removeTree(d.home.slice()) catch {};
    }
    fn begin(d: *Desk) !void {
        try d.app.clip.start(d.home, .{});
        // The first news is what was kept.
        if (d.app.clip.stay) try d.news();
    }
    /// The panel ends and begins again.
    fn again(d: *Desk) !void {
        d.app.clip.deinit();
        d.app.clip = .init(t.allocator, d.app.choices());
        try d.begin();
    }
    fn news(d: *Desk) !void {
        const end = sys.monoNs() + 5 * std.time.ns_per_s;
        while (sys.monoNs() < end) {
            var fds = [1]std.os.linux.pollfd{.{ .fd = d.app.clip.work.?.done.fd, .events = std.os.linux.POLL.IN, .revents = 0 }};
            try sys.poll(&fds, end -| sys.monoNs());
            if (d.app.clip.take(&d.app)) return;
        }
        return error.NothingCame;
    }
    fn expect(d: *Desk, want: []const []const u8) !void {
        errdefer for (d.app.clip.items.items) |i| std.debug.print("  {s}\n", .{i.words});
        try t.expectEqual(want.len, d.app.clip.items.items.len);
        for (want, d.app.clip.items.items) |w, i| try t.expectEqualStrings(w, i.words);
    }
};

test "what goes is gone from the disk too, at once" {
    var d: Desk = undefined;
    try d.init("clip-gone");
    defer d.deinit();
    const app = &d.app;
    const c = &app.clip;
    for ([_]enum { taken, cleared, not_kept, pushed_out }{ .taken, .cleared, .not_kept, .pushed_out }) |how| {
        try d.begin();
        for ([_][]const u8{ "a", "b" }) |w| try copy(app, w);
        c.save();
        while (c.items.items[0].disk != .yes or c.items.items[1].disk != .yes) try d.news();
        const old = [_]u64{ c.items.items[0].number, c.items.items[1].number };
        for (old) |n| sys.close(try file.openThing(&d.home, n));
        // An app has something else there by now.
        c.heard(app, .there);
        c.made(app, c.turn, try thing(t.allocator, .text, "c", null));
        c.remove(app, c.items.items[0]);
        switch (how) {
            .taken => for (0..2) |_| c.remove(app, c.items.items[0]),
            .cleared => {
                app.store.now.clip.cleared += 1;
                c.chosen(app);
            },
            .not_kept => {
                app.store.now.clip.stay = false;
                c.chosen(app);
                try d.expect(&.{ "b", "a" });
            },
            .pushed_out => {
                app.store.now.clip.most = 1;
                try copy(app, "d");
            },
        }
        // Its thread does what it was told, and ends.
        c.deinit();
        for (old) |n| try t.expectError(error.NotFound, file.openThing(&d.home, n));
        app.store.now.clip = .{ .cleared = app.store.now.clip.cleared + 1 };
        c.* = .init(t.allocator, app.choices());
    }
}

test "the longest list is kept over a restart" {
    var d: Desk = undefined;
    try d.init("clip-long");
    defer d.deinit();
    d.app.store.now.clip.most = 500;
    try d.begin();
    for (0..520) |i| {
        var b: [8]u8 = undefined;
        try copy(&d.app, try std.fmt.bufPrint(&b, "{d}", .{i}));
    }
    try d.again();
    try t.expectEqual(500, d.app.clip.items.items.len);
    for (d.app.clip.items.items, 0..) |i, k| {
        var b: [8]u8 = undefined;
        try t.expectEqualStrings(try std.fmt.bufPrint(&b, "{d}", .{519 - k}), i.words);
    }
}

test "one that comes when there are enough newer ones isn't kept" {
    var d: Desk = undefined;
    try d.init("clip-late");
    defer d.deinit();
    const app = &d.app;
    app.store.now.clip.most = 3;
    try d.begin();
    app.clip.heard(app, .there);
    const late = app.clip.turn;
    for ([_][]const u8{ "a", "b", "c" }) |w| try copy(app, w);
    app.clip.made(app, late, try thing(t.allocator, .text, "late", null));
    try d.expect(&.{ "c", "b", "a" });
    try t.expectEqualStrings("c", app.clip.current.?.words);
}

test "the newest is first, the same thing is there once, and no more than was chosen" {
    var d: Desk = undefined;
    try d.init("clip-list");
    defer d.deinit();
    const app = &d.app;
    const c = &app.clip;
    c.ready = true;
    app.store.now.clip.most = 50;
    for ([_][]const u8{ "a", "b", "c", "a", "  a", " \n" }) |w| try copy(app, w);
    // "  a" is another thing, though it looks the same. What can't be seen isn't in the list, but can be pasted.
    try d.expect(&.{ "a", "a", "c", "b" });
    try t.expect(c.current != null and !c.current.?.listed);
    app.wall += 100;
    try copy(app, "b");
    try d.expect(&.{ "b", "a", "a", "c" });
    try t.expectEqual(app.wall, c.items.items[0].at);
    // One that was slow finds its place, and isn't what is on the clipboard.
    c.heard(app, .there);
    const slow = c.turn;
    try copy(app, "quick");
    c.made(app, slow, try thing(t.allocator, .text, "slow", null));
    try d.expect(&.{ "quick", "slow", "b", "a", "a", "c" });
    try t.expectEqualStrings("quick", c.current.?.words);
    for (0..60) |i| {
        var b: [8]u8 = undefined;
        try copy(app, try std.fmt.bufPrint(&b, "n{d}", .{i}));
    }
    try t.expectEqual(50, c.items.items.len);
    try t.expectEqualStrings("n10", c.items.items[49].words);
    // Now with another form: it moves up and has it.
    c.heard(app, .there);
    c.made(app, c.turn, try thing(t.allocator, .text, "n30", .{ .kind = .html, .bytes = "<b>n30</b>" }));
    try t.expectEqual(50, c.items.items.len);
    try t.expect(c.items.items[0].facts.form(.html) != null and std.mem.eql(u8, c.items.items[0].words, "n30"));
}

test "large things push out the oldest, but never the one just copied" {
    var d: Desk = undefined;
    try d.init("clip-large");
    defer d.deinit();
    const c = &d.app.clip;
    c.ready = true;
    c.stay = false;
    const long = try t.allocator.alloc(u8, 15 << 20);
    defer t.allocator.free(long);
    @memset(long, 'x');
    for (0..6) |i| {
        long[0] = 'a' + @as(u8, @intCast(i));
        try copy(&d.app, long);
    }
    try t.expectEqual(4, c.items.items.len);
    try t.expectEqual('f', c.items.items[0].words[0]);
}

test "what was copied outlives its app, unless it was emptied or is a secret" {
    var d: Desk = undefined;
    try d.init("clip-outlive");
    defer d.deinit();
    const app = &d.app;
    const c = &app.clip;
    c.ready = true;
    for ([_]bool{ true, false }) |on| {
        app.store.now.clip.on = on;
        try copy(app, "one");
        try t.expectEqual(null, c.offered);
        c.heard(app, .nothing);
        try t.expectEqualStrings("one", c.offered.?.words);
        c.heard(app, .ours);
        // Another app copies: ours goes.
        try copy(app, "two");
        c.heard(app, .cancelled);
        try t.expectEqual(null, c.offered);
        // It ends before all of it is read: the older one doesn't come back meanwhile.
        c.heard(app, .there);
        c.reads.append(t.allocator, c.turn) catch unreachable;
        c.heard(app, .nothing);
        try t.expectEqual(null, c.offered);
        c.answered(c.turn);
        c.made(app, c.turn, try thing(t.allocator, .text, "three", null));
        c.settle();
        try t.expectEqualStrings("three", c.offered.?.words);
        // Emptied by an app: it stays empty.
        try copy(app, "four");
        c.heard(app, .cancelled);
        c.emptied = true;
        c.heard(app, .nothing);
        try t.expect(c.offered == null and c.current == null);
    }
    try d.expect(&.{ "four", "three", "two", "one" });
}

test "choosing puts it on the clipboard and into the app in use; removing takes it from both" {
    var d: Desk = undefined;
    try d.init("clip-choose");
    defer d.deinit();
    const app = &d.app;
    const c = &app.clip;
    c.ready = true;
    for ([_][]const u8{ "a", "b", "c" }) |w| try copy(app, w);
    // Nothing is in use.
    c.choose(app, c.items.items[1]);
    try d.expect(&.{ "b", "c", "a" });
    try t.expect(c.pasted == .only_copied and c.offered == c.items.items[0] and app.open == .none);
    try app.desk.take(1, 0, .{ .active = true }, "firefox", "x");
    c.choose(app, c.items.items[2]);
    try t.expectEqual(.paste, app.desk.asked.what);
    // One the app itself still offers stays the app's: it knows more forms of it.
    try copy(app, "d");
    c.heard(app, .cancelled);
    c.choose(app, c.items.items[0]);
    try t.expect(c.offered == null and app.desk.asked.what == .paste);
    for ([_]struct { []const u8, @TypeOf(c.pasted) }{
        .{ "com.mitchellh.ghostty", .terminal }, .{ "org.kde.konsole", .terminal },  .{ "kitty", .terminal }, .{ "org.gnome.Console", .terminal },
        .{ "emacs", .only_copied },              .{ "org.gnu.emacs", .only_copied }, .{ "folio", .usual },    .{ "stone", .usual },
    }) |q| {
        try app.desk.take(1, 0, .{ .active = true }, q[0], "x");
        c.choose(app, c.items.items[1]);
        try t.expectEqual(q[1], c.pasted);
    }
    c.heard(app, .ours);
    // Out of the list, and off the clipboard, for it is ours.
    const first = c.offered.?;
    try t.expect(first == c.items.items[0]);
    c.remove(app, first);
    try t.expect(c.offered == null and c.current == null and c.items.items.len == 3);
    c.heard(app, .nothing);
    try t.expectEqual(null, c.offered);
    c.clear(app);
    try d.expect(&.{});
}

test "what was kept is there after a restart, and is gone when Settings says so" {
    var d: Desk = undefined;
    try d.init("clip-again");
    defer d.deinit();
    const app = &d.app;
    const c = &app.clip;
    try d.begin();
    try copy(app, "one");
    app.clip.heard(app, .there);
    c.made(app, c.turn, try thing(t.allocator, .files, "file:///a/two.txt", null));
    try t.expect(c.save_at != null);
    // Not before a while: many copies are one write.
    app.time = sys.monoNs();
    try t.expect(c.step(app) != null);
    try t.expectEqual(.absent, std.meta.activeTag(sys.versionAt(file.pathOf(&d.home, 1).?.z())));
    try d.again();
    try d.expect(&.{ "two.txt", "one" });
    try t.expect(c.items.items[0].blob == null and c.items.items[1].disk == .yes);
    // The clipboard was empty: the newest is there again.
    try t.expect(c.offered == c.items.items[0]);
    // What an app had there before us isn't a new copy.
    try d.again();
    const at = c.items.items[1].at;
    app.wall += 500;
    c.heard(app, .there);
    c.made(app, c.turn, try thing(t.allocator, .text, "one", null));
    try d.expect(&.{ "two.txt", "one" });
    try t.expectEqual(at, c.items.items[1].at);
    // Not to be kept: the files go, the list stays while we run.
    app.store.now.clip.stay = false;
    c.chosen(app);
    try t.expect(c.items.items[0].blob != null and c.items.items.len == 2);
    try d.again();
    try d.expect(&.{});
    // Kept again, then emptied from Settings while we run, and while we don't.
    app.store.now.clip.stay = true;
    c.chosen(app);
    for (0..2) |k| {
        try copy(app, "three");
        c.save();
        while (c.items.items[0].disk != .yes) try d.news();
        try t.expect(c.items.items[0].blob == null);
        app.store.now.clip.cleared += 1;
        if (k == 0) c.chosen(app) else {
            c.cleared = app.store.now.clip.cleared;
            c.deinit();
            c.* = .init(t.allocator, app.choices());
            // As it was on the disk before.
            const x = try file.packIndex(t.allocator, .{ .cleared = c.cleared - 1, .list = &.{.{ .number = 3, .at = 1 }} });
            defer t.allocator.free(x);
            try file.writeIndex(&d.home, x);
            try d.begin();
        }
        try d.expect(&.{});
    }
}

test "a password is never read, unless somebody wants that" {
    var d: Desk = undefined;
    try d.init("clip-secret");
    defer d.deinit();
    const app = &d.app;
    const c = &app.clip;
    try d.begin();
    try copy(app, "before");
    // With a line that leads nowhere nothing can be asked: that counts as a secret too.
    c.line.there = .{ .id = 5, .hint = .usual };
    c.heard(app, .there);
    try t.expect(c.current == null and c.reads.items.len == 0);
    c.heard(app, .nothing);
    try t.expect(c.offered == null);
    try d.expect(&.{"before"});
    // The word of the app itself.
    for ([_][]const u8{ "secret", "other" }) |word| {
        c.line.there = .{};
        try copy(app, "again");
        c.turn += 1;
        c.there_turn = c.turn;
        c.theirs = true;
        const ends = try work_mod.pipe();
        try c.reads.append(t.allocator, c.turn);
        try c.work.?.ask(.{ .hint = .{ .turn = c.turn, .fd = ends[0] } });
        try sys.writeAll(ends[1], word);
        sys.close(ends[1]);
        try d.news();
        try t.expectEqual(0, c.reads.items.len);
        try t.expectEqual(word[0] == 's', c.current == null);
    }
}

test "finding, in any alphabet" {
    for ([_]struct { []const u8, []const u8, bool }{
        .{ "Hello World", "world", true }, .{ "Hello", "hello world", false },
        .{ "GRÜSSE", "grüsse", true },
        .{ "Übermut", "über", true },
        .{ "Привет", "ПРИВЕТ", true },
        .{ "Čeština Žluť", "žluť", true },
        .{ "ΑΒΓ", "βγ", true },
        .{ "naïve", "naive", false },
        .{ "x\u{fffd}y", "Y", true },      .{ "a", "", true },
        .{ "日本語", "本", true },
        .{ "Ё", "ё", true },
    }) |c| try t.expectEqual(c[2], clip_mod.has(c[0], c[1]));
}

test "whatever is copied, chosen, taken away and chosen anew: nothing is lost track of" {
    var random: std.Random.DefaultPrng = .init(t.random_seed);
    errdefer std.debug.print("seed {d}\n", .{t.random_seed});
    const r = random.random();
    var d: Desk = undefined;
    try d.init("clip-any");
    defer d.deinit();
    const app = &d.app;
    const c = &app.clip;
    try d.begin();
    app.store.now.clip.most = 12;
    try app.desk.take(1, 0, .{ .active = true }, "folio", "x");
    // Copied, and still on their way.
    var late: std.ArrayList(u64) = .empty;
    defer late.deinit(t.allocator);
    for (0..3000) |_| {
        var b: [8]u8 = undefined;
        const words = try std.fmt.bufPrint(&b, "{d}", .{r.uintLessThan(u8, 80)});
        const some: ?*Item = if (c.items.items.len > 0) c.items.items[r.uintLessThan(usize, c.items.items.len)] else null;
        switch (r.uintLessThan(u8, 22)) {
            0...6 => try copy(app, words),
            7 => {
                c.heard(app, .there);
                try late.append(t.allocator, c.turn);
            },
            8 => if (late.items.len > 0) {
                const n = late.swapRemove(r.uintLessThan(usize, late.items.len));
                c.made(app, n, try thing(t.allocator, .text, words, if (r.boolean()) .{ .kind = .html, .bytes = "x" } else null));
                c.settle();
            },
            9 => c.heard(app, .nothing),
            10 => {
                c.emptied = true;
                c.heard(app, .nothing);
            },
            11 => if (c.offered != null) c.heard(app, .ours),
            12 => c.heard(app, .cancelled),
            13, 14 => if (some) |i| c.choose(app, i),
            15 => if (some) |i| c.remove(app, i),
            16 => c.save(),
            17 => _ = c.take(app),
            18 => if (r.uintLessThan(u8, 10) == 0) {
                app.store.now.clip.stay = !app.store.now.clip.stay;
                c.chosen(app);
            },
            19 => if (r.uintLessThan(u8, 20) == 0) {
                app.store.now.clip.cleared += 1;
                c.chosen(app);
            },
            20 => if (r.uintLessThan(u8, 40) == 0) try d.again(),
            else => {
                app.store.now.clip.on = r.uintLessThan(u8, 5) > 0;
                const ends = try work_mod.pipe();
                sys.close(ends[0]);
                c.heard(app, .{ .send = .{ .kind = .text, .fd = ends[1] } });
            },
        }
        // Where something else is there, or nothing, ours was taken away.
        if (c.theirs or c.current == null) c.heard(app, .cancelled);
        try t.expect(c.items.items.len <= 12);
        for (c.items.items, 0..) |i, k| {
            try t.expect(i.listed and (i.blob != null or i.disk == .yes));
            if (k > 0) try t.expect(c.items.items[k - 1].turn >= i.turn);
            for (c.items.items[0..k]) |o| try t.expect(!o.facts.same(&i.facts) and o.number != i.number);
        }
        try t.expect(c.offered == null or c.offered == c.current);
    }
    // All that is still in the list can be read again from the disk.
    app.store.now.clip.stay = true;
    c.chosen(app);
    const n = c.items.items.len;
    try d.again();
    try t.expectEqual(n, c.items.items.len);
    var buf: [64 << 10]u8 = undefined;
    for (c.items.items) |i| {
        const fd = try file.openThing(&d.home, i.number);
        defer sys.close(fd);
        const got = buf[0..try file.readAt(fd, &buf, 0)];
        try t.expectEqualDeep(i.facts, file.facts(got, got.len).?);
    }
}
