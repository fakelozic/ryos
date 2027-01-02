//! buzz's window against a scripted compositor: what wakes it while nobody can see it, and pasting
//! from another app that is slow, stops or goes away.

const std = @import("std");
const zui = @import("zui");
const Main = @import("main.zig").Main;
const Room = @import("app_tests.zig").Room;
const fs = @import("shared").fs;
const list = @import("list.zig");
const trash_mod = @import("shared").trash;

const input = zui.input;
const surface = zui.surface;
const sys = zui.os.sys;
const linux = std.os.linux;
const testing = std.testing;
const gpa = testing.allocator;
const Compositor = surface.testing.Compositor;
const State = zui.wl.protocol.xdg_toplevel.State;
const ms = std.time.ns_per_ms;

const Window = struct {
    room: Room,
    comp: Compositor = .{},
    /// A second compositor, for the clipboard alone: the one that shows windows has none.
    other: input.testing.Harness = .{},
    display: surface.Display = undefined,
    seat: zui.input.Seat = undefined,
    m: Main = undefined,
    loop: surface.Loop = undefined,

    fn init(w: *Window) !void {
        w.* = .{ .room = undefined };
        try w.room.init();
        const b = &w.room.b;
        try w.display.initConn(try w.comp.start());
        try w.seat.init(&w.display.conn, &w.display.globals, .{ .xkb = false });
        try w.other.start(.{ .xkb = false });
        w.m = .{
            .gpa = gpa,
            .env = .of(testing.environ),
            .scene = .init(gpa),
            .app = b.app,
            .display = &w.display,
            .seat = &w.seat,
            .clip = try .init(gpa, &w.other.conn, &w.other.globals, w.other.seat.id),
            .types = &b.types,
            .data = &.{},
            .config = &.{"/nowhere"},
            .exe = "",
            .look = .{},
            .thumbs = undefined,
            .counts = undefined,
            .places = .init(gpa),
            .watch = @intCast(try fs.ok(linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC))),
        };
        try w.m.window.init(&w.display, .{ .size = .{ 660, 460 }, .surface = .{ .format = .argb8888 } });
        w.loop = .init(&w.display.conn);
        w.m.bell = try w.loop.add(b.worker.wake, linux.POLL.IN);
        w.m.news = try w.loop.add(w.m.watch, linux.POLL.IN);
        for (0..8) |_| try w.pass();
        try testing.expect(w.loop.deadline == null and !w.m.window.wantsFrame());
    }
    fn deinit(w: *Window) void {
        w.room.b.app = w.m.app;
        w.m.watched_path.deinit(gpa);
        w.m.scene.deinit();
        w.m.window.deinit();
        w.m.places.deinit();
        w.m.endPaste();
        w.m.clip.deinit();
        w.other.finish() catch {};
        w.seat.deinit();
        w.display.deinit();
        w.comp.join() catch {};
        fs.close(w.m.watch);
        w.room.deinit();
    }

    // ── Another app's clipboard ──

    /// What the compositor has to say of the clipboard, to buzz as its window would hear it.
    fn hear(w: *Window) !void {
        for (0..2) |_| {
            try w.other.comp.sync(&w.other.conn);
            while (try w.other.conn.next()) |msg| try w.m.hearClip(msg);
        }
    }
    /// Another app copies something, in these forms.
    fn offer(w: *Window, mimes: []const []const u8) !void {
        try w.other.send(input.testing.Compositor.offerSelection, .{mimes});
        try w.hear();
    }
    fn key(w: *Window, k: input.Key, ctrl: bool) !void {
        try w.m.take(.{ .key = .{ .key = k, .state = .pressed, .mods = .{ .ctrl = ctrl } } });
    }
    /// The end the other app writes into, which has been asked for `mime`.
    fn asked(w: *Window, mime: []const u8) !sys.fd_t {
        try w.hear();
        const fd = w.other.comp.takeAsked() orelse return error.NothingAsked;
        try testing.expectEqualStrings(mime, w.other.comp.askedMime());
        return fd;
    }
    /// The other app has been asked for `mime`, and gives `data`, whole.
    fn give(w: *Window, mime: []const u8, data: []const u8) !void {
        const fd = try w.asked(mime);
        try sys.writeAll(fd, data);
        sys.close(fd);
        try w.pass();
    }
    /// The other app has been asked for `mime`, and does nothing until buzz gives up.
    fn ignore(w: *Window, mime: []const u8) !void {
        const fd = try w.asked(mime);
        defer sys.close(fd);
        const until = w.m.pasting.?.reading.?.until;
        try w.m.carryOn(until - 1);
        try testing.expectEqual(until, w.m.pasting.?.reading.?.until);
        try w.m.carryOn(until);
    }
    /// Nothing is under way or waited for any more, and nothing more was asked of the other app.
    fn over(w: *Window) !void {
        try testing.expect(w.m.pasting == null);
        try w.hear();
        try testing.expectEqual(null, w.other.comp.takeAsked());
        try w.pass();
        try testing.expectEqual(null, w.m.paste_slot);
    }
    /// Waits for the thread that copies and moves.
    fn settle(w: *Window) !void {
        const worker = &w.room.b.worker;
        for (0..20_000) |_| {
            if (!worker.busy()) break;
            sys.sleepNs(ms / 4);
        } else return error.Slow;
        w.m.app.finished();
    }
    fn go(w: *Window, folder: []const u8) !void {
        w.m.app.go(try w.room.at(folder), .new);
        try w.pass();
    }
    /// The address of a file in the room.
    fn address(w: *Window, name: []const u8) ![]const u8 {
        return w.room.arena.allocator().print("file://{s}/{s}", .{ w.room.home, name });
    }
    fn has(w: *Window, names: []const []const u8, not: []const []const u8) !void {
        for (names) |n| if (!w.room.has(n)) {
            std.debug.print("{s} isn't there\n", .{n});
            return error.Missing;
        };
        for (not) |n| if (w.room.has(n)) {
            std.debug.print("{s} is there\n", .{n});
            return error.NotGone;
        };
    }

    /// One pass of the loop with everything the compositor has to say, without the sleep after it:
    /// what `loop.deadline` is then, the loop would sleep until.
    fn pass(w: *Window) !void {
        try w.comp.sync(&w.display.conn);
        try w.loop.dispatch(&w.m);
        w.loop.deadline = null;
        try w.m.update(&w.loop);
        try w.comp.sync(&w.display.conn);
    }
    /// Runs the loop as `Loop.run` does for `ns`, and counts its passes.
    fn passes(w: *Window, ns: u64) !usize {
        const end = sys.monoNs() + ns;
        var n: usize = 0;
        while (sys.monoNs() < end) : (n += 1) {
            try w.loop.dispatch(&w.m);
            try w.m.update(&w.loop);
            w.loop.wakeAt(end);
            try w.loop.wait();
        }
        return n;
    }
    fn state(w: *Window, s: u32) !void {
        const set = struct {
            fn set(comp: *Compositor, id: u32, v: u32) anyerror!void {
                comp.states[0] = v;
                comp.state_count = 1;
                try comp.configureToplevel(id, 0, 0);
            }
        }.set;
        try w.comp.send(&w.display.conn, set, .{ w.m.window.surface.id, s });
    }
    fn callbacks(w: *Window, how: surface.testing.Frames) !void {
        const set = struct {
            fn set(comp: *Compositor, f: surface.testing.Frames) anyerror!void {
                comp.frames = f;
                if (f == .on_commit) try comp.sendFrames(0);
            }
        }.set;
        try w.comp.send(&w.display.conn, set, .{how});
    }
    /// Frames shown so far.
    fn frames(w: *Window) u32 {
        return w.comp.surface(w.m.window.surface.id).?.buffer_commits;
    }
    /// The pixels on the screen, as one number.
    fn picture(w: *Window) u64 {
        const id = w.m.window.surface.id;
        const size = w.comp.bufferSize(id).?;
        var h: std.hash.Wyhash = .init(0);
        for (0..@intCast(size[1])) |y| for (0..@intCast(size[0])) |x| h.update(std.mem.asBytes(&w.comp.pixel(id, x, y).?));
        return h.final();
    }
};

/// A note is up, the window is hidden, the note's time passes, the window comes back.
fn hiddenNote(how: enum { suspended, withheld }) !void {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    // In use, as it is again at the end: its own buttons are paler while it isn't.
    try w.state(State.activated);
    try w.pass();
    const bare = w.picture();

    if (how == .withheld) try w.callbacks(.held);
    app.say("3 things copied", .{}, true);
    try w.pass();
    const noted = w.picture();
    try testing.expect(noted != bare);
    if (how == .suspended) try w.state(State.suspended);
    try w.pass();

    // Until the note ends it is the one thing to wake for (100 ms here, not 6 s).
    app.note_until = sys.monoNs() + 100 * ms;
    try w.pass();
    try testing.expectEqual(app.note_until, w.loop.deadline.?);
    const before = w.frames();

    // Its time passes. Without a fix this is hundreds of thousands of passes.
    const n = try w.passes(400 * ms);
    try testing.expect(sys.monoNs() >= app.note_until);
    if (n > 4) {
        std.debug.print("hidden ({t}): {d} passes of the loop in 400 ms\n", .{ how, n });
        return error.Spins;
    }
    // Nothing more to wake for, once zui has also given up on the callback.
    if (how == .withheld) w.m.window.surface.frame_asked -|= 2 * std.time.ns_per_s;
    for (0..3) |_| {
        try w.pass();
        try testing.expectEqual(@as(?u64, null), w.loop.deadline);
    }
    try testing.expect(!w.m.window.visible() and !w.m.window.wantsFrame());
    try testing.expectEqual(before, w.frames());
    try testing.expectEqual(noted, w.picture());

    // Back again: the first frame is without the note, and then it is quiet.
    switch (how) {
        .suspended => try w.state(State.activated),
        .withheld => try w.callbacks(.on_commit),
    }
    try w.pass();
    try testing.expectEqual(before + 1, w.frames());
    try testing.expectEqual(0, app.note_len);
    try testing.expectEqual(bare, w.picture());
    for (0..4) |_| try w.pass();
    try testing.expectEqual(before + 1, w.frames());
    try testing.expect(w.m.window.visible() and w.loop.deadline == null);
    try testing.expectEqual(0, w.comp.problem_count);
}

test "a note that ends while the window is suspended lets the loop sleep, and is gone when it is back" {
    try hiddenNote(.suspended);
}

test "a note that ends while frame callbacks are withheld lets the loop sleep, and is gone when they are back" {
    try hiddenNote(.withheld);
}

test "a note that ends in sight goes by itself" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const bare = w.picture();
    w.m.app.say("3 things copied", .{}, true);
    try w.pass();
    w.m.app.note_until = sys.monoNs() + 50 * ms;
    try testing.expect(try w.passes(200 * ms) <= 8);
    try w.pass();
    try testing.expectEqual(0, w.m.app.note_len);
    try testing.expectEqual(bare, w.picture());
    try testing.expectEqual(@as(?u64, null), w.loop.deadline);
}

// ── Pasting ──

const gnome = "x-special/gnome-copied-files";
const uri_list = "text/uri-list";
const kde_cut = "application/x-kde-cutselection";
const plain = "text/plain";

fn openFds() !usize {
    var d = try std.Io.Dir.openDirAbsolute(testing.io, "/proc/self/fd", .{ .iterate = true });
    defer d.close(testing.io);
    var it = d.iterate();
    var n: usize = 0;
    while (try it.next(testing.io)) |_| n += 1;
    return n;
}

test "a slow app holds up no frame, and its pipe wakes the loop" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    try w.go("docs");
    const fds = try openFds();
    try w.offer(&.{uri_list});
    const start = sys.monoNs();
    try w.key(.v, true);
    const fd = try w.asked(uri_list);
    // It says nothing, then half of an address: every pass still draws, and the loop would sleep
    // until it is given up at the latest.
    const line = try w.address("photo 2.jpg\r\n");
    for (0..10) |i| {
        if (i == 5) try sys.writeAll(fd, line[0..20]);
        const before = w.frames();
        // Everything is new: where nothing is, no picture goes up, and that is as it should be.
        w.m.window.surface.damageAll();
        try w.pass();
        try testing.expectEqual(before + 1, w.frames());
        try testing.expect(w.loop.deadline.? <= w.m.pasting.?.reading.?.until);
    }
    try testing.expect(sys.monoNs() - start < input.clipboard.patience_ns / 2);
    try testing.expect(!w.room.has("docs/photo 2.jpg"));
    // The rest comes while the loop sleeps, and then the end of it.
    for ([_]bool{ false, true }) |end| {
        if (end) sys.close(fd) else try sys.writeAll(fd, line[20..]);
        w.loop.wakeAt(sys.monoNs() + 1000 * ms);
        try w.loop.wait();
        try testing.expect(w.loop.ready(w.m.paste_slot.?) != 0);
        try w.pass();
    }
    try w.settle();
    try w.has(&.{ "docs/photo 2.jpg", "photo 2.jpg" }, &.{});
    try w.over();
    try testing.expectEqual(fds, try openFds());
}

test "files land in the folder that was open when they were pasted" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    try w.go("docs");
    try w.offer(&.{ uri_list, plain });
    try w.key(.v, true);
    try w.go("music");
    try w.give(uri_list, try w.address("photo 2.jpg\r\n"));
    try w.settle();
    try w.has(&.{"docs/photo 2.jpg"}, &.{"music/photo 2.jpg"});
    try testing.expectEqual(0, w.m.app.here.order.items.len);
    try w.over();

    // One with that name is there: the question says where, and the answer counts there too.
    try w.go("docs");
    try w.key(.v, true);
    try w.go("music");
    try w.give(uri_list, try w.address("photo 2.jpg\r\n"));
    const ask = w.m.app.ask.?;
    try testing.expectEqualStrings("photo 2.jpg is already in docs", ask.words[0..ask.len]);
    try w.key(.enter, false);
    try w.settle();
    try w.has(&.{"docs/photo 2 (2).jpg"}, &.{"music/photo 2 (2).jpg"});
}

test "files cut in Dolphin are moved, copied ones copied" {
    // The mark, and whether they move. None: it is asked for and never comes.
    for ([_]struct { ?[]const u8, bool }{ .{ "1", true }, .{ "0", false }, .{ "", false }, .{ null, false } }) |c| {
        var w: Window = undefined;
        try w.init();
        defer w.deinit();
        try w.go("docs");
        try w.offer(&.{ uri_list, kde_cut, plain });
        try w.key(.v, true);
        try w.give(uri_list, try w.address("photo 2.jpg\r\n"));
        // Nothing happens until it is known which.
        try testing.expect(!w.room.b.worker.busy() and w.m.pasting != null);
        if (c[0]) |mark| try w.give(kde_cut, mark) else try w.ignore(kde_cut);
        try w.settle();
        try w.has(&.{"docs/photo 2.jpg"}, &.{});
        try testing.expectEqual(!c[1], w.room.has("photo 2.jpg"));
        try w.over();
    }
}

test "GNOME's word says whether files are moved" {
    for ([_]bool{ true, false }) |cut| {
        var w: Window = undefined;
        try w.init();
        defer w.deinit();
        try w.go("docs");
        try w.offer(&.{ gnome, uri_list, plain });
        try w.key(.v, true);
        const a = w.room.arena.allocator();
        try w.give(gnome, try a.print("{s}\n{s}\n{s}", .{ if (cut) "cut" else "copy", try w.address("photo 2.jpg"), try w.address("photo 10.jpg") }));
        try w.settle();
        try w.has(&.{ "docs/photo 2.jpg", "docs/photo 10.jpg" }, &.{});
        try testing.expectEqual(!cut, w.room.has("photo 2.jpg"));
        try testing.expectEqual(!cut, w.room.has("photo 10.jpg"));
        try w.over();
    }
}

test "an app that closes early or never answers is asked for the next kind, then left" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const fds = try openFds();
    try w.offer(&.{ gnome, uri_list, plain });
    // Closed with nothing said, then an answer.
    try w.go("docs");
    try w.key(.v, true);
    try w.give(gnome, "");
    try w.give(uri_list, try w.address("photo 2.jpg\r\n"));
    try w.settle();
    try w.has(&.{"docs/photo 2.jpg"}, &.{});
    try w.over();
    // Half an address, then silence: a part is no use.
    try w.key(.v, true);
    const fd = try w.asked(gnome);
    try sys.writeAll(fd, "cut\nfile:///");
    try w.pass();
    try w.m.carryOn(w.m.pasting.?.reading.?.until);
    sys.close(fd);
    // And nothing at all.
    try w.ignore(uri_list);
    try w.ignore(plain);
    try testing.expect(!w.room.b.worker.busy() and w.m.app.ask == null);
    try w.over();
    try testing.expectEqual(fds, try openFds());
}

test "a second paste takes the place of the first" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const fds = try openFds();
    try w.offer(&.{uri_list});
    try w.go("docs");
    try w.key(.v, true);
    const first = try w.asked(uri_list);
    try w.pass();
    try w.go("music");
    try w.key(.v, true);
    const second = try w.asked(uri_list);
    try w.pass();
    // Nobody reads the first any more.
    if (sys.write(first, "x")) |_| return error.StillRead else |_| {}
    sys.close(first);
    try sys.writeAll(second, try w.address("photo 2.jpg\r\n"));
    sys.close(second);
    try w.pass();
    try w.settle();
    try w.has(&.{"music/photo 2.jpg"}, &.{"docs/photo 2.jpg"});
    try w.over();
    try testing.expectEqual(fds, try openFds());
}

test "text goes into the field it was asked for, or nowhere" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    try w.offer(&.{ uri_list, plain });
    app.pickName("notes.txt");
    try w.key(.f2, false);
    // Only text is asked for while a name is typed. It takes the place of what is marked.
    try w.key(.v, true);
    try w.give(plain, "words\n");
    try testing.expectEqualStrings("words.txt", app.field.text());
    try w.over();
    // An app that dies leaves the field as it is.
    try w.key(.a, true);
    try w.key(.v, true);
    try w.give(plain, "");
    try testing.expectEqualStrings("words.txt", app.field.text());
    // Closed before it comes, and closed with another opened.
    for ([_]bool{ false, true }) |again| {
        try w.key(.v, true);
        try w.key(.escape, false);
        if (again) try w.key(.f2, false);
        try w.give(plain, "late");
        try testing.expectEqual(0, app.here.find.text().len);
        if (again) try testing.expectEqualStrings("notes.txt", app.field.text()) else try w.key(.f2, false);
    }
    try w.key(.escape, false);
    // With no field open, text is looked for in the folder it was pasted in.
    try w.offer(&.{plain});
    try w.key(.v, true);
    try w.go("docs");
    try w.give(plain, "notes");
    try testing.expectEqual(0, app.here.find.text().len);
    try w.key(.v, true);
    try w.give(plain, "notes");
    try testing.expectEqualStrings("notes", app.here.find.text());
    try w.over();
}

test "what buzz cut is moved at once, and only once; other apps see that it was cut" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    app.pickName("photo 2.jpg");
    try w.key(.x, true);
    try w.hear();
    var ends: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.pipe2(&ends, .{ .CLOEXEC = true }));
    defer sys.close(ends[0]);
    try w.other.send(input.testing.Compositor.askSource, .{ kde_cut, ends[1] });
    try w.hear();
    var buf: [8]u8 = undefined;
    try testing.expectEqualStrings("1", buf[0..try sys.read(ends[0], &buf)]);
    try w.go("docs");
    try w.key(.v, true);
    try w.over();
    try w.settle();
    try w.has(&.{"docs/photo 2.jpg"}, &.{"photo 2.jpg"});
    try testing.expect(app.cut == null and !w.m.clip.has(.files));
    // Copied, it stays.
    app.pickName("notes.txt");
    try w.key(.c, true);
    try w.go("music");
    for (0..2) |_| {
        try w.key(.v, true);
        try w.settle();
        if (app.ask != null) try w.key(.escape, false);
    }
    try w.has(&.{ "docs/notes.txt", "music/notes.txt" }, &.{});
    try testing.expect(w.m.clip.has(.files));
}

test "a clipboard that changes during a paste is not mixed into it" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    // Copied files on the way, then another app cuts something: its mark says nothing of them.
    try w.go("docs");
    try w.offer(&.{ uri_list, kde_cut });
    try w.key(.v, true);
    var fd = try w.asked(uri_list);
    try w.offer(&.{ uri_list, kde_cut });
    try sys.writeAll(fd, try w.address("photo 2.jpg\r\n"));
    sys.close(fd);
    try w.pass();
    try w.over();
    try w.settle();
    try w.has(&.{ "docs/photo 2.jpg", "photo 2.jpg" }, &.{});
    // Cut files on the way, then buzz cuts something: that is still cut when they are here.
    try w.offer(&.{gnome});
    try w.key(.v, true);
    fd = try w.asked(gnome);
    app.pickName("notes.txt");
    try w.key(.x, true);
    try sys.writeAll(fd, try w.room.arena.allocator().print("cut\n{s}", .{try w.address("photo 10.jpg")}));
    sys.close(fd);
    try w.pass();
    try w.settle();
    try w.has(&.{ "docs/photo 10.jpg", "docs/notes.txt" }, &.{"photo 10.jpg"});
    try testing.expect(app.cut != null and w.m.clip.has(.files));
}

test "a question on the screen is answered before pasted files bring theirs" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    try w.offer(&.{uri_list});
    try w.go("docs");
    try w.key(.v, true);
    app.ask = .{ .answers = &.{ "Delete", "Cancel" }, .about = .erase };
    try w.give(uri_list, try w.address("notes.txt\r\n"));
    // The folder's rows have come in: nothing to wake for but the answer.
    app.awake_until = 0;
    for (0..4) |_| try w.pass();
    try testing.expect(app.ask.?.about == .erase);
    try testing.expect(w.loop.deadline == null and w.m.paste_slot == null);
    try w.key(.escape, false);
    try w.pass();
    const ask = app.ask.?;
    try testing.expectEqualStrings("notes.txt is already here", ask.words[0..ask.len]);
    try w.over();
}

test "a window closed during a paste leaves nothing behind" {
    const fds = try openFds();
    {
        var w: Window = undefined;
        try w.init();
        defer w.deinit();
        try w.offer(&.{ uri_list, kde_cut });
        try w.key(.v, true);
        try w.give(uri_list, try w.address("photo 2.jpg\r\n"));
        const fd = try w.asked(kde_cut);
        defer sys.close(fd);
        w.m.closing = true;
        try w.m.update(&w.loop);
        try testing.expect(w.loop.stopped and w.m.pasting != null);
    }
    try testing.expectEqual(fds, try openFds());
}

test "files can't be pasted into starred or recent, and aren't lost by trying" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    app.pickName("photo 2.jpg");
    try w.key(.x, true);
    for ([_][]const u8{ list.starred_path, list.recent_path }) |path| {
        app.go(path, .new);
        try w.key(.v, true);
        try w.settle();
        try testing.expectEqualStrings("Files can't be pasted here", app.note[0..app.note_len]);
        try testing.expect(app.cut != null and w.m.clip.has(.files) and app.can_paste);
    }
    try w.go("docs");
    try w.key(.v, true);
    try w.settle();
    try w.has(&.{"docs/photo 2.jpg"}, &.{"photo 2.jpg"});
}

test "the view and the order are kept for the next window" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const a = w.room.arena.allocator();
    const path = try w.room.at("config/buzz/view");
    w.m.kept_file = path;
    try w.pass();
    try w.has(&.{}, &.{"config"});
    try w.key(.digit_2, true);
    try w.pass();
    try testing.expectEqualStrings("grid name 66\n", trash_mod.readWhole(a, path).?);
    // As clicks on its heading do: the smallest first, then the largest.
    for (0..2) |_| _ = w.m.app.act(.{ .sort = .size });
    try w.pass();
    try testing.expectEqualStrings("grid size back 66\n", trash_mod.readWhole(a, path).?);
    w.m.app.art = 128;
    w.m.app.previews = false;
    try w.pass();
    try testing.expectEqualStrings("grid size back 128 alone\n", trash_mod.readWhole(a, path).?);
    w.m.app.row_art = 48;
    w.m.app.wide = 300;
    try w.pass();
    const all = "grid size back 128 alone rows=48 preview=300\n";
    try testing.expectEqualStrings(all, trash_mod.readWhole(a, path).?);
    // An edge that is being dragged is kept where it is let go.
    w.m.app.wide = 310;
    w.m.app.edging = .{ .off = 0, .was = null };
    try w.pass();
    try testing.expectEqualStrings(all, trash_mod.readWhole(a, path).?);
    w.m.app.edging = null;
    try w.pass();
    try testing.expectEqualStrings("grid size back 128 alone rows=48 preview=310\n", trash_mod.readWhole(a, path).?);
    // The next window finds it all.
    w.m.app.here.view = .list;
    w.m.app.here.sort = .{};
    w.m.app.art = 66;
    w.m.app.row_art = 26;
    w.m.app.previews = true;
    w.m.app.wide = null;
    w.m.recall(path);
    try testing.expect(w.m.app.here.view == .grid and w.m.app.here.sort.key == .size and w.m.app.here.sort.back and w.m.app.art == 128 and w.m.app.row_art == 48 and !w.m.app.previews and w.m.app.wide == 310);
    w.m.app.row_art = 26;
    w.m.app.wide = null;
    w.m.app.art = 66;
    w.m.app.previews = true;
    // The trash's own order is not kept.
    w.m.app.go(list.trash_path, .new);
    try w.pass();
    try testing.expectEqualStrings("grid size back 66\n", trash_mod.readWhole(a, path).?);
}

test "the words beside a button go when all gets larger and the button is elsewhere" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const r = @import("draw.zig").find(&w.m.app, .folder).?;
    try w.m.take(.{ .pointer = .{ .surface = w.m.window.surface.id, .x = r.x + 5, .y = r.y + 5, .moved = true } });
    _ = try w.passes(600 * ms);
    try testing.expect(w.m.app.tip.out);
    try w.key(.equal, true);
    try testing.expect(w.m.zoom > 1 and !w.m.app.tip.out);
}

test "at rest the loop sleeps, whatever is shown" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    for (0..8) |what| {
        switch (what) {
            0 => try w.key(.digit_2, true),
            1 => try w.go("docs"),
            2 => app.pickName("notes.txt"),
            3 => app.peek = true,
            4 => app.fileMenu(&.{}, .{ 300, 200 }),
            5 => {
                app.closeMenu();
                app.peek = false;
                try w.go("");
                app.pickName("docs");
                try w.key(.down, false);
                try w.key(.down, false);
                try testing.expect(app.here.looking and app.layout().info.w > 0);
            },
            // The words beside a button, which come by themselves.
            6 => {
                const r = @import("draw.zig").find(app, .folder).?;
                try w.m.take(.{ .pointer = .{ .surface = w.m.window.surface.id, .x = r.x + 5, .y = r.y + 5, .moved = true } });
                try testing.expect(!app.tip.out);
                _ = try w.passes(600 * ms);
                try testing.expect(app.tip.out);
            },
            // The second menu, on its way out and gone.
            else => {
                app.fileMenu(&.{ "One", "Two" }, .{ 300, 200 });
                _ = app.menu.?;
                try w.key(.down, false);
                try w.key(.down, false);
                try w.key(.enter, false);
                try testing.expect(app.menu.?.beside != null);
                app.menu.?.beside.?.left = app.now;
            },
        }
        app.dirty = true;
        // Whatever moves has come to rest after this.
        _ = try w.passes(300 * ms);
        for (0..3) |_| try w.pass();
        try testing.expectEqual(null, w.loop.deadline);
        const before = w.frames();
        const n = try w.passes(100 * ms);
        try testing.expect(n <= 2);
        try testing.expectEqual(before, w.frames());
    }
}

test "drag: the window's keys, wheel, focus and pastes, while files are dragged" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    const id = w.m.window.surface.id;
    const row = struct {
        fn row(a: *@import("app.zig").App, name: []const u8) [2]f32 {
            const r = a.layout().item(a.rowNamed(name).?).offset(0, -a.top());
            return .{ r.x + 100, r.y + r.h / 2 };
        }
    }.row;
    const from = row(app, "notes.txt");
    const to = row(app, "music");
    const Frame = input.Frame;
    var press: Frame = .{ .surface = id, .x = from[0], .y = from[1], .button_count = 1 };
    press.buttons_buf[0] = .{ .code = 0x110, .pressed = true, .serial = 1 };
    var release: Frame = .{ .surface = id, .x = to[0], .y = to[1], .button_count = 1 };
    release.buttons_buf[0] = .{ .code = 0x110, .pressed = false, .serial = 2 };
    for (0..2) |n| {
        try w.m.take(.{ .pointer = press });
        // The second time it is thrown there: the drag begins with the hand lying still.
        if (n == 0) sys.sleepNs(130 * ms);
        try w.m.take(.{ .pointer = .{ .surface = id, .x = to[0], .y = to[1], .moved = true } });
        try testing.expectEqual(n == 0, app.drag != null);
        _ = try w.passes(300 * ms);
        try testing.expectEqual(.move, app.drag.?.over.?.lit);
        try testing.expectEqual(.grabbing, w.m.seat.cursor);
        // Lying still it draws nothing and wakes nothing.
        const still = w.picture();
        const before = w.frames();
        try testing.expect(try w.passes(200 * ms) <= 2);
        try testing.expectEqual(before, w.frames());
        // Ctrl alone, without the pointer moving.
        try w.m.take(.{ .modifiers = .{ .ctrl = true } });
        for (0..3) |_| try w.pass();
        try testing.expectEqual(.copy, app.drag.?.over.?.lit);
        try testing.expect(w.picture() != still);
        // The wheel scrolls and the keys do nothing: neither zooms.
        var wheel: Frame = .{ .surface = id, .x = to[0], .y = to[1] };
        wheel.scroll.steps120[1] = -120;
        try w.m.take(.{ .pointer = wheel });
        try w.key(.equal, true);
        try testing.expectEqual(1, w.m.zoom);
        try testing.expect(app.drag != null);
        // At the window's own edge nothing is said of resizing it.
        try w.m.take(.{ .pointer = .{ .surface = id, .x = 1, .y = 200, .moved = true } });
        try testing.expectEqual(0, w.m.edge);
        try w.m.take(.{ .pointer = .{ .surface = id, .x = to[0], .y = to[1], .moved = true } });
        try w.m.take(.{ .modifiers = .{} });
        _ = try w.passes(150 * ms);
        if (n == 0) {
            try w.m.take(.{ .focus = .{ .surface = id, .in = false, .serial = 3 } });
            try testing.expectEqual(null, app.drag);
        }
        try w.m.take(.{ .pointer = release });
        try w.settle();
        if (n == 0) try w.has(&.{"notes.txt"}, &.{"music/notes.txt"}) else try w.has(&.{"music/notes.txt"}, &.{"notes.txt"});
        _ = try w.passes(500 * ms);
    }
}

test "drag: files that arrive from the clipboard wait until nothing is held" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    const id = w.m.window.surface.id;
    try w.offer(&.{ uri_list, plain });
    try w.key(.v, true);
    app.mods = .{};
    const r = app.layout().item(app.rowNamed("photo 2.jpg").?);
    var f: input.Frame = .{ .surface = id, .x = r.x + 60, .y = r.y + 9, .button_count = 1 };
    f.buttons_buf[0] = .{ .code = 0x110, .pressed = true, .serial = 1 };
    try w.m.take(.{ .pointer = f });
    sys.sleepNs(130 * ms);
    try w.m.take(.{ .pointer = .{ .surface = id, .x = r.x + 100, .y = r.y + 9, .moved = true } });
    try testing.expect(app.drag != null);
    try w.give(uri_list, try w.address("docs/notes.txt\r\n"));
    try testing.expectEqual(null, app.ask);
    try testing.expect(app.drag != null and w.m.pasting != null);
    // Disks come and go too: the places stay where they are until then.
    const was = app.places.ptr;
    w.m.other_disks = true;
    try w.pass();
    try testing.expectEqual(was, app.places.ptr);
    w.m.other_disks = false;
    app.letGo();
    try w.pass();
    try testing.expect(app.ask != null);
    try testing.expectEqual(null, w.m.pasting);
}

const p = zui.wl.protocol;
const Desk = input.testing.Compositor;

/// Takes hold of `name` with the mouse, as the compositor's press number 7.
fn takeHold(w: *Window, name: []const u8) !void {
    const app = &w.m.app;
    const r = app.layout().item(app.rowNamed(name).?).offset(0, -app.top());
    var f: input.Frame = .{ .surface = w.m.window.surface.id, .x = (r.x + 60) * w.m.zoom, .y = (r.y + 9) * w.m.zoom, .button_count = 1 };
    f.buttons_buf[0] = .{ .code = 0x110, .pressed = true, .serial = 7 };
    try w.m.take(.{ .pointer = f });
    sys.sleepNs(130 * ms);
    try w.m.take(.{ .pointer = .{ .surface = w.m.window.surface.id, .x = (r.x + 100) * w.m.zoom, .y = (r.y + 9) * w.m.zoom, .moved = true } });
    try testing.expect(app.drag != null);
    for (0..4) |_| try w.pass();
    try w.hear();
}
fn over(w: *Window, name: []const u8) [2]i32 {
    const app = &w.m.app;
    const r = app.layout().item(app.rowNamed(name).?).offset(0, -app.top());
    return .{ @trunc((r.x + 100) * w.m.zoom), @trunc((r.y + r.h / 2) * w.m.zoom) };
}
fn desk(w: *Window, comptime what: anytype, args: anytype) !void {
    try w.other.send(what, args);
    try w.hear();
}
/// The desktop has taken the pointer: it leaves the window with the button down.
fn taken(w: *Window) !void {
    try w.m.take(.{ .pointer = .{ .left = w.m.window.surface.id, .cancelled = true } });
}

test "drag: the desktop carries files, into this window's folders as before" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    const id = w.m.window.surface.id;
    const comp = &w.other.comp;
    // The second time everything is drawn larger.
    for ([_]f32{ 1, 1.5 }, 1..) |zoom, n| {
        w.m.zoom = zoom;
        for (0..6) |_| try w.pass();
        try takeHold(&w, "notes.txt");
        try testing.expectEqual(n, comp.drag.count);
        try testing.expectEqual(7, comp.drag.serial);
        try testing.expectEqual(id, comp.drag.origin);
        try testing.expectEqual(w.m.held.?.id, comp.drag.icon);
        const A = p.wl_data_device_manager.DndAction;
        try testing.expectEqual(A.copy | A.move, comp.drag.actions);
        try testing.expect(w.m.held.?.shown and !w.m.held.?.wantsFrame());
        // Losing the pointer and the keyboard is part of it.
        try taken(&w);
        try w.m.take(.{ .focus = .{ .surface = id, .in = false, .serial = 3 } });
        try testing.expect(app.drag != null and app.pointer == null);
        const at = over(&w, "music");
        try desk(&w, Desk.dragEnter, .{ id, at[0], at[1] });
        _ = try w.passes(200 * ms);
        try testing.expectEqual(.move, app.drag.?.over.?.lit);
        try testing.expect(comp.drag.accepted);
        // The keys are the desktop's to read: ours may be old.
        app.mods.ctrl = true;
        try testing.expect(!app.drag.?.copies(true));
        app.mods.ctrl = false;
        try desk(&w, Desk.dragSource, .{p.wl_data_source.Event{ .action = .{ .dnd_action = A.copy } }});
        _ = try w.passes(200 * ms);
        try testing.expectEqual(.copy, app.drag.?.over.?.lit);
        try desk(&w, Desk.dragSource, .{p.wl_data_source.Event{ .action = .{ .dnd_action = A.move } }});
        _ = try w.passes(200 * ms);
        // Out, and in again.
        try desk(&w, Desk.dragEvent, .{p.wl_data_device.Event{ .leave = .{} }});
        try testing.expect(app.drag.?.over == null);
        try desk(&w, Desk.dragEnter, .{ id, at[0], at[1] });
        _ = try w.passes(200 * ms);
        try desk(&w, Desk.dragEvent, .{p.wl_data_device.Event{ .drop = .{} }});
        try testing.expectEqual(null, app.drag);
        try w.settle();
        try w.has(&.{"music/notes.txt"}, &.{"notes.txt"});
        try w.pass();
        try testing.expect(w.m.held == null and !w.m.clip.dragging());
        try w.key(.z, true);
        try w.settle();
        try w.has(&.{"notes.txt"}, &.{"music/notes.txt"});
        app.mods = .{};
        _ = try w.passes(300 * ms);
    }
}

test "drag: another app reads the files, and nothing here changes" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    try takeHold(&w, "notes.txt");
    try taken(&w);
    try desk(&w, Desk.dragSource, .{p.wl_data_source.Event{ .dnd_drop_performed = .{} }});
    try testing.expectEqual(null, app.drag);
    for (0..3) |_| try w.pass();
    try testing.expect(w.m.held == null);
    // It reads only now.
    var ends: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.pipe2(&ends, .{ .CLOEXEC = true }));
    defer sys.close(ends[0]);
    try desk(&w, Desk.askSource, .{ uri_list, ends[1] });
    var buf: [512]u8 = undefined;
    try testing.expectEqualStrings(try w.address("notes.txt\r\n"), buf[0..try sys.read(ends[0], &buf)]);
    try desk(&w, Desk.dragSource, .{p.wl_data_source.Event{ .dnd_finished = .{} }});
    try w.settle();
    try w.has(&.{"notes.txt"}, &.{"music/notes.txt"});
}

test "drag: refused, given up, never taken, and not said to be over" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    const id = w.m.window.surface.id;
    const comp = &w.other.comp;
    const cancelled: p.wl_data_source.Event = .{ .cancelled = .{} };
    const music = over(&w, "music");

    // A folder can't go into itself, but that is no reason for a sign that says no.
    try takeHold(&w, "music");
    try taken(&w);
    try desk(&w, Desk.dragEnter, .{ id, music[0], music[1] });
    try testing.expect(comp.drag.accepted);
    try desk(&w, Desk.dragSource, .{cancelled});
    try testing.expectEqual(null, app.drag);

    // Nothing can be put into it: the pointer says no, and letting go says why.
    _ = try fs.ok(linux.fchmodat(linux.AT.FDCWD, try w.room.at("music"), 0o555));
    defer _ = linux.fchmodat(linux.AT.FDCWD, w.room.at("music") catch unreachable, 0o755);
    try takeHold(&w, "notes.txt");
    try taken(&w);
    try desk(&w, Desk.dragEnter, .{ id, music[0], music[1] });
    if (linux.getuid() != 0) {
        try testing.expect(!comp.drag.accepted);
        try desk(&w, Desk.dragSource, .{cancelled});
        try testing.expectEqualStrings("Nothing can be put into music", app.note[0..app.note_len]);
    }
    _ = try fs.ok(linux.fchmodat(linux.AT.FDCWD, try w.room.at("music"), 0o755));

    // Given up over a folder that is lit: nothing moves.
    try takeHold(&w, "notes.txt");
    try taken(&w);
    try desk(&w, Desk.dragEnter, .{ id, music[0], music[1] });
    _ = try w.passes(200 * ms);
    try testing.expectEqual(.move, app.drag.?.over.?.lit);
    try desk(&w, Desk.dragSource, .{cancelled});
    try testing.expectEqual(null, app.drag);

    // The button came up before the desktop heard of it: the pointer goes on as if nothing were.
    try takeHold(&w, "notes.txt");
    var f: input.Frame = .{ .surface = id, .x = 300, .y = 440, .button_count = 1 };
    f.buttons_buf[0] = .{ .code = 0x110, .pressed = false, .serial = 8 };
    try w.m.take(.{ .pointer = f });
    try testing.expectEqual(null, app.drag);
    try w.pass();
    try testing.expect(w.m.held == null and !w.m.clip.dragging());

    // Esc, where the desktop leaves it to us.
    try takeHold(&w, "notes.txt");
    try taken(&w);
    try w.key(.escape, false);
    try testing.expectEqual(null, app.drag);
    try w.pass();
    try testing.expect(!w.m.clip.dragging());

    // The desktop never says that it is over: the next press is a press.
    try takeHold(&w, "notes.txt");
    try taken(&w);
    try w.m.take(.{ .pointer = .{ .surface = id, .x = 300, .y = 300, .moved = true } });
    try testing.expect(app.drag != null and app.pointer == null);
    f.buttons_buf[0].pressed = true;
    try w.m.take(.{ .pointer = f });
    try testing.expectEqual(null, app.drag);
    try w.settle();
    try w.has(&.{"notes.txt"}, &.{"music/notes.txt"});
}

// ── Files that another window drags over this one ──

const Act = p.wl_data_device_manager.DndAction;
const both = Act.copy | Act.move;

/// Where nothing is but the list itself: under its last line.
fn room(w: *Window) [2]i32 {
    const l = w.m.app.layout();
    return .{ @trunc((l.items.x + l.items.w / 2) * w.m.zoom), @trunc((l.items.bottom() - 60) * w.m.zoom) };
}
/// Another window drags `lines` (file addresses) to `at`, and has said what they are.
fn guest(w: *Window, at: [2]i32, lines: []const u8, allows: u32) !void {
    try desk(w, Desk.dragIn, .{ w.m.window.surface.id, at[0], at[1], &[_][]const u8{ uri_list, plain }, allows });
    try w.give(uri_list, lines);
    try w.hear();
    _ = try w.passes(120 * ms);
}
/// The line round the list, where it is lit.
fn rimOf(w: *Window) u32 {
    const r = w.m.app.layout().items.inset(2).snap(@import("zoom.zig").scaled(.one, w.m.zoom));
    return w.comp.pixel(w.m.window.surface.id, @intCast(@divTrunc(r.x0 + r.x1, 2)), @intCast(r.y1 - 1)).?;
}
fn guestTo(w: *Window, at: [2]i32) !void {
    try desk(w, Desk.dragEvent, .{p.wl_data_device.Event{ .motion = .{ .time = 1, .x = .fromInt(at[0]), .y = .fromInt(at[1]) } }});
    try w.hear();
    _ = try w.passes(120 * ms);
}
fn guestLit(w: *Window, want: ?@import("drag.zig").Kind) !void {
    const d = if (w.m.app.drag) |*d| d else return error.NothingDragged;
    try testing.expectEqual(want, if (d.over) |*o| o.lit else null);
}
/// They are let go. The other window hears `state`.
fn guestDrop(w: *Window, state: @TypeOf(@as(Desk, undefined).incoming.state)) !void {
    try desk(w, Desk.dragInLetGo, .{});
    try testing.expect(w.m.app.drag == null and w.m.guest == null);
    try w.hear();
    try testing.expectEqual(state, w.other.comp.incoming.state);
    try testing.expectEqual(0, w.other.comp.problem_count);
    try w.settle();
    try w.pass();
    try testing.expectEqual(null, w.m.guest_slot);
}
fn tellsUs(w: *Window, want: []const u8) !void {
    try testing.expectEqualStrings(want, w.m.app.note[0..w.m.app.note_len]);
}

test "drag in: anywhere in the list is the folder shown; Ctrl copies; it comes back" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    const in = &w.other.comp.incoming;
    try w.room.file("music/song.txt", "la");
    for ([_]f32{ 1, 1.5 }) |zoom| {
        w.m.zoom = zoom;
        try w.go("music");
        app.pickName("song.txt");
        app.note_len = 0;
        _ = try w.passes(300 * ms);
        const bare = w.picture();
        try guest(&w, room(&w), try w.address("notes.txt\r\n"), both);
        try testing.expect(in.accepted and in.prefers == Act.move);
        try guestLit(&w, .move);
        try testing.expect(app.drag.?.over.?.at == .shown);
        const lit = w.picture();
        const rim = rimOf(&w);
        try testing.expect(lit != bare);
        // Lying still it draws nothing and wakes nothing.
        const before = w.frames();
        try testing.expect(try w.passes(200 * ms) <= 2);
        try testing.expectEqual(before, w.frames());
        // On the bottom bar there is nothing to be let go into.
        try guestTo(&w, .{ room(&w)[0], @as(i32, @trunc(app.size[1] * zoom)) - 12 });
        try guestLit(&w, null);
        try testing.expectEqual(bare, w.picture());
        try testing.expect(rim != rimOf(&w));
        // It leaves, and all is as it was.
        try desk(&w, Desk.dragEvent, .{p.wl_data_device.Event{ .leave = .{} }});
        try testing.expect(app.drag == null and app.pointer == null);
        for (0..3) |_| try w.pass();
        try testing.expectEqual(bare, w.picture());
        // In again, and let go.
        try guest(&w, room(&w), try w.address("notes.txt\r\n"), both);
        try testing.expectEqual(lit, w.picture());
        try guestDrop(&w, .finished);
        try w.has(&.{"music/notes.txt"}, &.{"notes.txt"});
        try testing.expectEqual(1, app.picked());
        try w.key(.z, true);
        app.mods = .{};
        try w.settle();
        try w.has(&.{"notes.txt"}, &.{"music/notes.txt"});
        // The keys are the desktop's to read: the other window has the keyboard.
        try guest(&w, room(&w), try w.address("notes.txt\r\n"), both);
        try desk(&w, Desk.dragInKeys, .{Act.copy});
        _ = try w.passes(120 * ms);
        try guestLit(&w, .copy);
        try guestDrop(&w, .finished);
        try w.has(&.{ "notes.txt", "music/notes.txt" }, &.{});
        try w.key(.z, true);
        app.mods = .{};
        try w.settle();
        try w.has(&.{"notes.txt"}, &.{"music/notes.txt"});
    }
}

test "drag in: a folder in the list, one that has it already, and several files" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    // They are in the folder shown already: nothing to do there, and no sign that says no.
    try guest(&w, room(&w), try w.address("notes.txt\r\n"), both);
    try guestLit(&w, null);
    try testing.expect(w.other.comp.incoming.accepted);
    try guestDrop(&w, .cancelled);
    try testing.expectEqual(0, app.note_len);
    try testing.expectEqual(null, app.ask);
    try w.has(&.{"notes.txt"}, &.{});
    // Over a file it is the folder shown, over a folder that one.
    try guest(&w, over(&w, "notes.txt"), try w.address("photo%202.jpg\r\n"), both);
    try testing.expect(app.drag.?.over.?.at == .shown);
    try guestTo(&w, over(&w, "music"));
    try testing.expect(app.drag.?.over.?.at == .row);
    try guestLit(&w, .move);
    try guestDrop(&w, .finished);
    try w.has(&.{"music/photo 2.jpg"}, &.{"photo 2.jpg"});
    try tellsUs(&w, "Moved photo 2.jpg to music");
    // A folder never goes into itself.
    try guest(&w, over(&w, "music"), try w.address("music\r\n"), both);
    try guestLit(&w, null);
    try guestDrop(&w, .cancelled);
    try w.go("docs/deep");
    try guest(&w, room(&w), try w.address("docs\r\n"), both);
    try guestLit(&w, null);
    try testing.expect(!w.other.comp.incoming.accepted);
    try guestDrop(&w, .cancelled);
    // Two, a comment as the format has them, one that is gone, and an address on the web.
    const lines = try w.room.arena.allocator().print("# two\r\n{s}\r\n{s}\r\n{s}\r\nhttps://x/y\r\n", .{ try w.address("notes.txt"), try w.address("gone.txt"), try w.address("photo%2010.jpg") });
    try guest(&w, room(&w), lines, both);
    try testing.expectEqual(2, app.drag.?.things.len);
    try guestDrop(&w, .finished);
    try w.has(&.{ "docs/deep/notes.txt", "docs/deep/photo 10.jpg" }, &.{ "notes.txt", "photo 10.jpg" });
    try testing.expectEqual(2, app.picked());
}

test "drag in: a name that is taken is asked about" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    try w.go("docs");
    try guest(&w, room(&w), try w.address("notes.txt\r\n"), both);
    try guestDrop(&w, .finished);
    try testing.expectEqualStrings("notes.txt is already here", app.ask.?.words[0..app.ask.?.len]);
    try w.has(&.{ "notes.txt", "docs/notes.txt" }, &.{});
    // Until it is answered nothing more comes in.
    try desk(&w, Desk.dragIn, .{ w.m.window.surface.id, 400, 300, &[_][]const u8{uri_list}, both });
    try testing.expectEqual(null, w.other.comp.takeAsked());
    try testing.expect(!w.other.comp.incoming.accepted);
    try desk(&w, Desk.dragInLetGo, .{});
    try testing.expect(w.m.guest == null and app.ask != null);
}

test "drag in: what may only be copied, the trash, and a folder that can't be written to" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    try w.go("music");
    // The other app keeps its own.
    try guest(&w, room(&w), try w.address("notes.txt\r\n"), Act.copy);
    try guestLit(&w, .copy);
    try guestDrop(&w, .finished);
    try w.has(&.{ "notes.txt", "music/notes.txt" }, &.{});
    // The trash takes only what may be moved.
    app.go(list.trash_path, .new);
    try w.pass();
    try guest(&w, room(&w), try w.address("notes.txt\r\n"), Act.copy);
    try guestLit(&w, null);
    try guestDrop(&w, .cancelled);
    try w.has(&.{"notes.txt"}, &.{});
    try guest(&w, room(&w), try w.address("notes.txt\r\n"), both);
    try guestLit(&w, .trash);
    try guestDrop(&w, .finished);
    try w.has(&.{}, &.{"notes.txt"});
    try tellsUs(&w, "notes.txt is in the trash");
    try w.key(.z, true);
    app.mods = .{};
    try w.settle();
    try w.has(&.{"notes.txt"}, &.{});
    if (linux.getuid() == 0) return;
    // Out of a folder that can't be written to there is only a copy; into one there is nothing.
    const docs = try w.room.at("docs");
    _ = try fs.ok(linux.fchmodat(linux.AT.FDCWD, docs, 0o555));
    defer _ = linux.fchmodat(linux.AT.FDCWD, docs, 0o755);
    try w.go("music/..");
    try w.go("");
    try guest(&w, over(&w, "docs"), try w.address("photo%202.jpg\r\n"), both);
    try guestLit(&w, null);
    try testing.expect(!w.other.comp.incoming.accepted);
    try guestDrop(&w, .cancelled);
    try guest(&w, room(&w), try w.address("docs/deep\r\n"), both);
    try guestLit(&w, .copy);
    try guestDrop(&w, .finished);
    try w.has(&.{ "deep", "docs/deep" }, &.{});
}

test "drag in: nothing comes of what isn't files, is let go too soon, or is refused here" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    const id = w.m.window.surface.id;
    const comp = &w.other.comp;
    try w.go("music");
    const at = room(&w);
    // Text alone isn't asked for.
    try desk(&w, Desk.dragIn, .{ id, at[0], at[1], &[_][]const u8{plain}, both });
    try testing.expectEqual(null, comp.takeAsked());
    try guestDrop(&w, .cancelled);
    // Pages of the web, files that are gone, nothing at all.
    for ([_][]const u8{ "https://x/y\r\n", "file:///no/such/file\r\n", "" }) |lines| {
        try guest(&w, at, lines, both);
        try testing.expect(app.drag == null and !comp.incoming.accepted);
        try guestTo(&w, .{ at[0] + 5, at[1] });
        try testing.expectEqual(null, comp.takeAsked());
        try guestDrop(&w, .cancelled);
    }
    // Let go before they are known, and what is said afterwards goes nowhere.
    try desk(&w, Desk.dragIn, .{ id, at[0], at[1], &[_][]const u8{uri_list}, both });
    try w.hear();
    const late = comp.takeAsked().?;
    try w.pass();
    try testing.expect(w.m.guest_slot != null);
    try guestDrop(&w, .cancelled);
    sys.close(late);
    // A name is typed while they are on their way.
    try desk(&w, Desk.dragIn, .{ id, at[0], at[1], &[_][]const u8{uri_list}, both });
    app.editing = .path;
    try w.give(uri_list, try w.address("notes.txt\r\n"));
    app.editing = .no;
    try testing.expect(app.drag == null and w.m.guest != null);
    try guestDrop(&w, .cancelled);
    // Known, and let go before they were seen lit.
    try desk(&w, Desk.dragIn, .{ id, at[0], at[1], &[_][]const u8{uri_list}, both });
    try w.give(uri_list, try w.address("notes.txt\r\n"));
    try w.hear();
    try w.pass();
    try testing.expect(comp.incoming.accepted);
    try guestDrop(&w, .cancelled);
    try w.has(&.{"notes.txt"}, &.{"music/notes.txt"});
    // The other app stops half way: a part is no use, and the loop doesn't wait for ever.
    try desk(&w, Desk.dragIn, .{ id, at[0], at[1], &[_][]const u8{uri_list}, both });
    try w.hear();
    const slow = comp.takeAsked().?;
    defer sys.close(slow);
    try sys.writeAll(slow, try w.address("notes.txt\r\n"));
    try w.pass();
    const until = w.m.guest.?.reading.?.until;
    try testing.expect(w.loop.deadline != null and w.loop.deadline.? <= until);
    try w.m.hearGuest(until);
    try testing.expect(app.drag == null and w.m.guest.?.reading == null);
    try guestDrop(&w, .cancelled);
    // A list that is no folder takes nothing, but the places beside it do.
    app.go(list.recent_path, .new);
    try w.pass();
    try guest(&w, at, try w.address("notes.txt\r\n"), both);
    try testing.expect(app.drag != null and !comp.incoming.accepted);
    try guestDrop(&w, .cancelled);
    // Esc, where the desktop leaves it to us: not taken up again while it is here.
    try w.go("music");
    try guest(&w, at, try w.address("notes.txt\r\n"), both);
    try guestLit(&w, .move);
    try w.key(.escape, false);
    try guestTo(&w, .{ at[0] + 5, at[1] });
    try testing.expect(app.drag == null and !comp.incoming.accepted);
    try guestDrop(&w, .cancelled);
    // A name is being typed.
    try guest(&w, at, try w.address("notes.txt\r\n"), both);
    try desk(&w, Desk.dragEvent, .{p.wl_data_device.Event{ .leave = .{} }});
    app.editing = .path;
    try desk(&w, Desk.dragIn, .{ id, at[0], at[1], &[_][]const u8{uri_list}, both });
    try testing.expectEqual(null, comp.takeAsked());
    app.editing = .no;
    try guestDrop(&w, .cancelled);
    try w.has(&.{"notes.txt"}, &.{"music/notes.txt"});
}

test "drag: what another window moves out of a list leaves it" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    w.room.b.fake.recents = &.{.{ .path = try w.room.at("docs/notes.txt"), .when = 1_700_000_000 }};
    app.go(list.recent_path, .new);
    try w.pass();
    try takeHold(&w, "notes.txt");
    try taken(&w);
    try desk(&w, Desk.dragSource, .{p.wl_data_source.Event{ .dnd_drop_performed = .{} }});
    // Everything else that was to be looked at has been.
    _ = try w.passes(200 * ms);
    try testing.expect(app.rowNamed("notes.txt") != null and !app.late and w.m.look_at == 0);
    _ = try fs.ok(linux.renameat(linux.AT.FDCWD, try w.room.at("docs/notes.txt"), linux.AT.FDCWD, try w.room.at("music/notes.txt")));
    _ = try w.passes(300 * ms);
    try testing.expectEqual(null, app.rowNamed("notes.txt"));
    // Undone there, they are back.
    _ = try fs.ok(linux.renameat(linux.AT.FDCWD, try w.room.at("music/notes.txt"), linux.AT.FDCWD, try w.room.at("docs/notes.txt")));
    _ = try w.passes(300 * ms);
    try testing.expect(app.rowNamed("notes.txt") != null);
    try w.go("docs");
    for (w.m.watching_from) |x| try testing.expectEqual(-1, x);
}

test "the window shows what it would if all of it were drawn, whatever happened before" {
    var w: Window = undefined;
    try w.init();
    defer w.deinit();
    const app = &w.m.app;
    try w.state(State.activated);
    var name: [40]u8 = undefined;
    for (0..60) |i| try w.room.file(try std.fmt.bufPrint(&name, "docs/file {d}.txt", .{i}), "x");
    try w.go("docs");
    var prng: std.Random.DefaultPrng = .init(5);
    const rng = prng.random();
    const id = w.m.window.surface.id;
    var moved: usize = 0;
    for (0..150) |n| {
        const x = rng.float(f32) * 660;
        const y = rng.float(f32) * 460;
        switch (rng.uintLessThan(u8, 8)) {
            0, 1, 2 => {
                // By hand, or gliding.
                app.scrollTo(app.here.target + rng.float(f32) * 90 - 35, rng.boolean());
                moved += 1;
            },
            3, 4 => try w.m.take(.{ .pointer = .{ .surface = id, .x = x, .y = y, .moved = true } }),
            5 => try w.key(if (rng.boolean()) .down else .up, false),
            6 => try w.key(.f2, false),
            else => {
                try w.key(.escape, false);
                if (n % 5 == 0) try w.key(if (rng.boolean()) .equal else .digit_0, true);
            },
        }
        app.dirty = true;
        for (0..1 + rng.uintLessThan(usize, 3)) |_| try w.pass();
        // Both of its buffers, one after the other.
        if (n % 5 == 4) {
            _ = try w.passes(200 * ms);
            const got = w.picture();
            w.m.window.surface.damageAll();
            try w.pass();
            try testing.expectEqual(w.picture(), got);
        }
    }
    try testing.expect(moved > 20);
    try testing.expectEqual(0, w.comp.problem_count);
}
