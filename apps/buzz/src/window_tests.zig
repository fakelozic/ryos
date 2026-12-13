//! buzz's window against a scripted compositor: what wakes it while nobody can see it.

const std = @import("std");
const zui = @import("zui");
const Main = @import("main.zig").Main;
const Room = @import("app_tests.zig").Room;
const fs = @import("fs.zig");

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
        w.m = .{
            .gpa = gpa,
            .env = .of(testing.environ),
            .app = b.app,
            .display = &w.display,
            .seat = &w.seat,
            .clip = try .init(gpa, &w.display.conn, &w.display.globals, w.seat.id),
            .types = &b.types,
            .data = &.{},
            .config = &.{},
            .exe = "",
            .look = .{},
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
        w.m.window.deinit();
        w.m.clip.deinit();
        w.seat.deinit();
        w.display.deinit();
        w.comp.join() catch {};
        fs.close(w.m.watch);
        w.room.deinit();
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
