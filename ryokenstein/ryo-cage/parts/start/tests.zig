//! With real processes: the parts here are small scripts. Time is made up where only the waits matter.

const std = @import("std");
const zui = @import("zui");
const line = @import("line");
const start = @import("start.zig");
const words = start.words;
const sys = zui.os.sys;
const linux = std.os.linux;
const t = std.testing;

const ms = std.time.ns_per_ms;
const sec = std.time.ns_per_s;

/// A part that answers: "heard LINE NAME PID". `die` ends it with code 3, `leave` with code 0.
const part_py =
    \\import os, select, socket, sys
    \\s = socket.socket(fileno=int(os.environ['RYO_LISTEN']))
    \\guests = []
    \\while True:
    \\    for c in select.select([s] + guests, [], [])[0]:
    \\        if c is s:
    \\            g = s.accept()[0]
    \\            g.setblocking(True)
    \\            guests.append(g)
    \\            continue
    \\        d = c.recv(4096)
    \\        if not d:
    \\            guests.remove(c)
    \\        for l in d.split(b'\n'):
    \\            if l == b'die': os._exit(3)
    \\            if l == b'leave': os._exit(0)
    \\            if l: c.sendall(b'heard %s %s %d\n' % (l, sys.argv[1].encode(), os.getpid()))
    \\
;

const House = struct {
    room: line.place.Room,
    all: start.Start,
    /// What was logged comes out here.
    log: [2]sys.fd_t,
    said: [8192]u8 = undefined,
    said_len: usize = 0,
    now: u64 = 1000 * sec,
    up: bool,

    fn init(h: *House, parts: []const start.Part, options: start.Options) !void {
        h.* = .{ .room = undefined, .all = undefined, .log = undefined, .up = false };
        try h.room.init();
        errdefer h.room.deinit();
        _ = try sys.check(linux.pipe2(&h.log, .{ .CLOEXEC = true, .NONBLOCK = true }));
        var with = options;
        with.log = h.log[1];
        with.out = null;
        try h.all.init(t.allocator, h.room.env(), h.room.dir.slice(), parts, with);
        h.up = true;
        try h.file("part.py", part_py, 0o600);
    }
    fn deinit(h: *House) void {
        if (h.up) h.all.deinit();
        for (h.log) |fd| sys.close(fd);
        h.room.deinit();
    }
    fn down(h: *House) void {
        h.all.deinit();
        h.up = false;
    }

    fn path(h: *House, name: []const u8) !sys.Path {
        return sys.Path.join(&.{ h.room.dir.slice(), name });
    }
    fn file(h: *House, name: []const u8, text: []const u8, mode: u32) !void {
        const p = try h.path(name);
        const fd = try sys.open(p.z(), .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, mode);
        defer sys.close(fd);
        try sys.writeAll(fd, text);
    }
    /// The program of a part. Each start leaves a mark.
    fn script(h: *House, name: []const u8, body: []const u8) !void {
        var file_name: [64]u8 = undefined;
        var text: [1000]u8 = undefined;
        try h.file(
            try std.fmt.bufPrint(&file_name, "ryo-{s}", .{name}),
            try std.fmt.bufPrint(&text, "#!/bin/sh\necho >> {s}/marks-{s}\n{s}\n", .{ h.room.dir.slice(), name, body }),
            0o700,
        );
    }
    fn answering(h: *House, name: []const u8) !void {
        var body: [200]u8 = undefined;
        try h.script(name, try std.fmt.bufPrint(&body, "exec /usr/bin/python3 -I -S {s}/part.py {s}", .{ h.room.dir.slice(), name }));
    }
    fn marks(h: *House, name: []const u8) usize {
        var file_name: [64]u8 = undefined;
        const p = h.path(std.fmt.bufPrint(&file_name, "marks-{s}", .{name}) catch unreachable) catch unreachable;
        const fd = sys.open(p.z(), .{}, 0) catch return 0;
        defer sys.close(fd);
        var buf: [256]u8 = undefined;
        return sys.read(fd, &buf) catch 0;
    }
    /// Until the script has run so far.
    fn marked(h: *House, name: []const u8, n: usize) !void {
        for (0..2000) |_| {
            if (h.marks(name) >= n) return;
            sys.sleepNs(5 * ms);
        }
        return error.TestUnexpectedResult;
    }

    fn turn(h: *House) void {
        h.all.work(h.now);
    }
    fn kept(h: *House, i: usize) @TypeOf(&h.all.kept[0]) {
        return &h.all.kept[i];
    }
    fn pid(h: *House, i: usize) linux.pid_t {
        return if (h.kept(i).running) |r| r.pid else 0;
    }
    /// Waits for the end of the running part, then takes a turn.
    fn end(h: *House, i: usize) !void {
        var fds = [_]linux.pollfd{.{ .fd = h.kept(i).running.?.exit, .events = linux.POLL.IN, .revents = 0 }};
        try sys.poll(&fds, 10 * sec);
        try t.expect(fds[0].revents != 0);
        h.turn();
    }
    fn logged(h: *House) []const u8 {
        while (true) {
            const n = sys.read(h.log[0], h.said[h.said_len..]) catch break;
            if (n == 0) break;
            h.said_len += n;
        }
        return h.said[0..h.said_len];
    }

    fn call(h: *House, name: []const u8) !sys.fd_t {
        return line.place.call(h.room.env(), name);
    }
};

/// One line from a socket that doesn't wait, within ten seconds.
fn hear(fd: sys.fd_t, buf: []u8) ![]const u8 {
    var len: usize = 0;
    while (std.mem.findScalar(u8, buf[0..len], '\n') == null) {
        var fds = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
        try sys.poll(&fds, 10 * sec);
        if (fds[0].revents == 0) return error.TestUnexpectedResult;
        const n = try sys.read(fd, buf[len..]);
        if (n == 0) return error.TestUnexpectedResult;
        len += n;
    }
    return buf[0..std.mem.findScalar(u8, buf[0..len], '\n').?];
}

/// "heard WHAT NAME PID": the pid of who answered.
fn answered(fd: sys.fd_t, what: []const u8, name: []const u8) !linux.pid_t {
    var buf: [200]u8 = undefined;
    const got = try hear(fd, &buf);
    var head: [100]u8 = undefined;
    const want = try std.fmt.bufPrint(&head, "heard {s} {s} ", .{ what, name });
    try t.expectStringStartsWith(got, want);
    return std.fmt.parseInt(linux.pid_t, got[want.len..], 10);
}

fn noChildren() !void {
    var status: i32 = 0;
    const rc = linux.waitpid(-1, &status, linux.W.NOHANG);
    try t.expectEqual(linux.E.CHILD, linux.errno(rc));
}

fn gone(h: *House, name: []const u8) !void {
    var rest: [64]u8 = undefined;
    const p = try h.path(try std.fmt.bufPrint(&rest, "ryo/{s}", .{name}));
    try t.expectError(error.NotFound, sys.stat(p.z(), false));
}

test "started when asked and not before, and what was asked before is heard" {
    var h: House = undefined;
    try h.init(&.{.{ .name = "a" }}, .{});
    defer h.deinit();
    try h.answering("a");
    for (0..3) |_| h.turn();
    try t.expectEqual(0, h.pid(0));
    const c = try h.call("a");
    defer sys.close(c);
    try sys.writeAll(c, "early\n");
    h.turn();
    try t.expect(h.pid(0) != 0);
    try t.expectEqual(h.pid(0), try answered(c, "early", "a"));
    // A Ctrl+C where we were started doesn't reach it.
    try t.expectEqual(@as(usize, @intCast(h.pid(0))), try sys.check(linux.getpgid(h.pid(0))));
    // While it runs it isn't started twice, whoever else comes.
    const first = h.pid(0);
    const d = try h.call("a");
    defer sys.close(d);
    h.turn();
    try sys.writeAll(d, "more\n");
    try t.expectEqual(first, try answered(d, "more", "a"));
    try t.expectEqual(1, h.kept(0).starts);
    try t.expectEqualStrings("", h.logged());
}

test "one that broke is started again when asked, and not before" {
    var h: House = undefined;
    try h.init(&.{.{ .name = "a" }}, .{});
    defer h.deinit();
    try h.answering("a");
    const c = try h.call("a");
    defer sys.close(c);
    try sys.writeAll(c, "one\n");
    h.turn();
    const first = try answered(c, "one", "a");
    try sys.writeAll(c, "die\n");
    try h.end(0);
    try t.expectEqualStrings("ryo-start: a ended: exit code 3\n", h.logged());
    try t.expectEqualStrings("exit code 3", h.kept(0).last.?.slice());
    h.now += 60 * sec;
    for (0..3) |_| h.turn();
    try t.expectEqual(0, h.pid(0));
    const d = try h.call("a");
    defer sys.close(d);
    try sys.writeAll(d, "two\n");
    h.turn();
    try t.expect(try answered(d, "two", "a") != first);
}

test "the waits get longer each time it ends early, and start over after a long life" {
    var h: House = undefined;
    try h.init(&.{.{ .name = "a" }}, .{});
    defer h.deinit();
    try h.script("a", "exit 3");
    // Never let in: it stays at the door.
    const c = try h.call("a");
    defer sys.close(c);
    h.turn();
    for ([_]u64{ 100, 500, 2000, 5000, 10_000, 10_000 }, 1..) |wait, n| {
        try t.expectEqual(n, h.kept(0).starts);
        try h.end(0);
        try t.expectEqual(h.now + wait * ms, h.kept(0).due.?);
        try t.expect(h.kept(0).held);
        h.now = h.kept(0).due.? - 1;
        h.turn();
        try t.expectEqual(0, h.pid(0));
        h.now += 1;
        h.turn();
        try t.expect(h.pid(0) != 0);
    }
    // Twenty seconds less a moment is still early.
    h.now += 20 * sec - 1;
    try h.end(0);
    try t.expectEqual(h.now + 10_000 * ms, h.kept(0).due.?);
    h.now = h.kept(0).due.?;
    h.turn();
    h.now += 20 * sec;
    try h.end(0);
    try t.expectEqual(h.now + 100 * ms, h.kept(0).due.?);
}

test "one that ends by itself rests, and one that does so with somebody at the door waits" {
    var h: House = undefined;
    try h.init(&.{.{ .name = "a" }}, .{});
    defer h.deinit();
    try h.answering("a");
    for (0..3) |_| {
        const c = try h.call("a");
        defer sys.close(c);
        try sys.writeAll(c, "hi\n");
        h.turn();
        _ = try answered(c, "hi", "a");
        try sys.writeAll(c, "leave\n");
        try h.end(0);
        // No fault: no longer waits, nothing said.
        try t.expect(!h.kept(0).held);
        try t.expectEqual(h.now + 100 * ms, h.kept(0).due.?);
        h.now += 100 * ms;
        h.turn();
        try t.expectEqual(0, h.pid(0));
    }
    try t.expectEqualStrings("", h.logged());
    try h.script("a", "exit 0");
    const c = try h.call("a");
    defer sys.close(c);
    h.turn();
    try h.end(0);
    try t.expect(h.kept(0).held);
    h.now = h.kept(0).due.?;
    h.turn();
    try h.end(0);
    try t.expectEqual(h.now + 500 * ms, h.kept(0).due.?);
    try t.expectEqualStrings("", h.logged());
}

test "one that is always there is started at once, and again when it ends" {
    var h: House = undefined;
    try h.init(&.{.{ .name = "a", .when = .always }}, .{});
    defer h.deinit();
    try h.script("a", "exec /usr/bin/sleep 30");
    h.turn();
    const first = h.pid(0);
    try t.expect(first != 0);
    try h.marked("a", 1);
    _ = linux.kill(first, .SEGV);
    try h.end(0);
    try t.expectStringStartsWith(h.logged(), "ryo-start: a ended: signal SEGV\n");
    try t.expectEqual(0, h.pid(0));
    h.now += 100 * ms;
    h.turn();
    try t.expect(h.pid(0) != 0 and h.pid(0) != first);
    // With code 0 too, and then the waits grow as well.
    try h.marked("a", 2);
    try h.script("a", "exit 0");
    _ = linux.kill(h.pid(0), .KILL);
    try h.end(0);
    h.now = h.kept(0).due.?;
    h.turn();
    try h.end(0);
    try t.expectEqual(h.now + 2000 * ms, h.kept(0).due.?);
}

test "a program that isn't there is said once, and tried like one that ends early" {
    var h: House = undefined;
    try h.init(&.{ .{ .name = "gone" }, .{ .name = "lost", .when = .always } }, .{});
    defer h.deinit();
    const c = try h.call("gone");
    defer sys.close(c);
    h.turn();
    for ([_]u64{ 100, 500, 2000, 5000 }) |wait| {
        try t.expectEqual(h.now + wait * ms, h.kept(0).due.?);
        try t.expectEqual(h.now + wait * ms, h.kept(1).due.?);
        h.now += wait * ms;
        h.turn();
    }
    try t.expectEqualStrings("not started", h.kept(0).last.?.slice());
    try t.expectEqual(1, std.mem.count(u8, h.logged(), "gone can't be started"));
    try t.expectEqual(1, std.mem.count(u8, h.logged(), "lost can't be started"));
    // It appears, and whoever waited is served.
    try h.answering("gone");
    try sys.writeAll(c, "still\n");
    h.now = h.kept(0).due.?;
    h.turn();
    h.turn();
    _ = try answered(c, "still", "gone");
    try noZombie(&h);
}

/// Every child there is, is a part that runs.
fn noZombie(h: *House) !void {
    var running: usize = 0;
    for (h.all.kept[0..h.all.len]) |k| {
        if (k.running != null) running += 1;
    }
    h.down();
    try noChildren();
    try t.expect(running > 0);
}

/// The newest ryo-start says to a guest, as one text. All that came before is read and left.
fn state(h: *House, guest: sys.fd_t, buf: []u8) ![]const u8 {
    h.turn();
    var len: usize = 0;
    while (true) {
        var fds = [_]linux.pollfd{.{ .fd = guest, .events = linux.POLL.IN, .revents = 0 }};
        const whole = std.mem.endsWith(u8, buf[0..len], "done\n");
        try sys.poll(&fds, if (whole) 0 else 10 * sec);
        if (fds[0].revents == 0) {
            if (whole) break;
            return error.TestUnexpectedResult;
        }
        const n = try sys.read(guest, buf[len..]);
        if (n == 0) return error.TestUnexpectedResult;
        len += n;
    }
    const before = std.mem.findLast(u8, buf[0 .. len - "done\n".len], "done\n");
    // Who does the job is for other tests.
    const all = buf[if (before) |at| at + "done\n".len else 0..len];
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, all, '\n');
    while (lines.next()) |l| {
        const kept = if (std.mem.find(u8, l, " by=")) |at| l[0..at] else l;
        @memmove(all[n..][0..kept.len], kept);
        n += kept.len;
        if (lines.index != null) all[n] = '\n';
        n += @intFromBool(lines.index != null);
    }
    return all[0..n];
}

test "it says how the parts are, and restarts one when asked" {
    var h: House = undefined;
    try h.init(&.{ .{ .name = "a" }, .{ .name = "b" } }, .{});
    defer h.deinit();
    try h.answering("a");
    try h.answering("b");
    const g = try h.call("start");
    defer sys.close(g);
    var buf: [4000]u8 = undefined;
    try t.expectEqualStrings("part name=a state=rests pid=0 starts=0\npart name=b state=rests pid=0 starts=0\ndone\n", try state(&h, g, &buf));
    const c = try h.call("a");
    defer sys.close(c);
    try sys.writeAll(c, "hi\n");
    var want: [200]u8 = undefined;
    const running = try state(&h, g, &buf);
    const first = try answered(c, "hi", "a");
    try t.expectEqualStrings(try std.fmt.bufPrint(&want, "part name=a state=runs pid={d} starts=1\npart name=b state=rests pid=0 starts=0\ndone\n", .{first}), running);
    // Asked twice in a row, it is ended and started once.
    try sys.writeAll(g, "restart name=a\nrestart name=a\nrestart name=nothing\n");
    h.turn();
    try h.end(0);
    const second = h.pid(0);
    try t.expect(second != 0 and second != first);
    try t.expectEqual(2, h.kept(0).starts);
    try t.expectEqual(null, h.kept(0).kill_at);
    try t.expectStringStartsWith(try state(&h, g, &buf), try std.fmt.bufPrint(&want, "part name=a state=runs pid={d} starts=2 last=\"signal TERM\"\n", .{second}));
    // One that rests is started.
    try sys.writeAll(g, "restart name=b\n");
    h.turn();
    try t.expect(h.pid(1) != 0);
    try t.expectEqualStrings("", h.logged());
    // One that broke, at once: its wait is over.
    const d = try h.call("a");
    defer sys.close(d);
    try sys.writeAll(d, "die\n");
    try h.end(0);
    try t.expectStringStartsWith(try state(&h, g, &buf), "part name=a state=waits pid=0 starts=2 last=\"exit code 3\"\n");
    try sys.writeAll(g, "restart name=a\n");
    h.turn();
    try t.expect(h.pid(0) != 0);
    try t.expectEqual(0, h.kept(0).fails);
}

test "one that doesn't end when told is killed, at a restart too" {
    var h: House = undefined;
    try h.init(&.{.{ .name = "a", .when = .always }}, .{});
    defer h.deinit();
    try h.script("a", "trap '' TERM\necho >> \"$0\".deaf\nexec /usr/bin/sleep 30");
    h.turn();
    const first = h.pid(0);
    try deaf(&h, 1);
    const g = try h.call("start");
    defer sys.close(g);
    h.turn();
    try sys.writeAll(g, "restart name=a\n");
    h.turn();
    try t.expectEqual(h.now + 2000 * ms, h.kept(0).kill_at.?);
    h.now += 2000 * ms - 1;
    // Asking again gives it no more time.
    try sys.writeAll(g, "restart name=a\n");
    h.turn();
    sys.sleepNs(100 * ms);
    h.turn();
    try t.expectEqual(first, h.pid(0));
    h.now += 1;
    h.turn();
    try h.end(0);
    try t.expect(h.pid(0) != 0 and h.pid(0) != first);
}

/// The script ignores TERM from now on.
fn deaf(h: *House, n: usize) !void {
    const p = try h.path("ryo-a.deaf");
    for (0..2000) |_| {
        const s = sys.stat(p.z(), false) catch {
            sys.sleepNs(5 * ms);
            continue;
        };
        if (s.size >= n) return;
        sys.sleepNs(5 * ms);
    }
    return error.TestUnexpectedResult;
}

test "two parts don't disturb each other" {
    var h: House = undefined;
    try h.init(&.{ .{ .name = "a" }, .{ .name = "b" } }, .{});
    defer h.deinit();
    try h.answering("a");
    try h.script("b", "exit 3");
    const a = try h.call("a");
    defer sys.close(a);
    const b = try h.call("b");
    defer sys.close(b);
    try sys.writeAll(a, "one\n");
    h.turn();
    const pid = try answered(a, "one", "a");
    for (0..3) |_| {
        try h.end(1);
        h.now = h.kept(1).due.?;
        h.turn();
    }
    try sys.writeAll(a, "two\n");
    try t.expectEqual(pid, try answered(a, "two", "a"));
    try t.expectEqual(1, h.kept(0).starts);
    try t.expectEqual(4, h.kept(1).starts);
}

test "ending ends every part, kills what ignores it, and removes the sockets" {
    var h: House = undefined;
    try h.init(&.{ .{ .name = "a", .when = .always }, .{ .name = "b", .when = .always }, .{ .name = "c" } }, .{ .grace = 300 });
    defer h.deinit();
    try h.script("a", "trap '' TERM\necho >> \"$0\".deaf\nexec /usr/bin/sleep 30");
    // It ends nicely on TERM, and leaves a mark that it was told.
    try h.script("b", "trap 'echo >> \"$0\".told; exit 0' TERM\necho >> \"$0\".set\n/usr/bin/sleep 30 & wait");
    h.turn();
    try deaf(&h, 1);
    const set = try h.path("ryo-b.set");
    while (sys.stat(set.z(), false) == error.NotFound) sys.sleepNs(5 * ms);
    const before = sys.monoNs();
    h.down();
    const took = sys.monoNs() - before;
    try t.expect(took >= 300 * ms and took < 5 * sec);
    const told = try h.path("ryo-b.told");
    _ = try sys.stat(told.z(), false);
    try noChildren();
    for ([_][]const u8{ "a", "b", "c", "start" }) |name| try gone(&h, name);
    try t.expectEqualStrings("", h.logged());
}

test "parts that end when told are not waited for" {
    var h: House = undefined;
    try h.init(&.{ .{ .name = "a", .when = .always }, .{ .name = "b", .when = .always } }, .{ .grace = 5000 });
    defer h.deinit();
    try h.script("a", "exec /usr/bin/sleep 30");
    try h.script("b", "exec /usr/bin/sleep 30");
    h.turn();
    try h.marked("a", 1);
    try h.marked("b", 1);
    const before = sys.monoNs();
    h.down();
    try t.expect(sys.monoNs() - before < 2 * sec);
    try noChildren();
}

test "a socket somebody else holds is left alone, and there is only one ryo-start" {
    var room: line.place.Room = undefined;
    try room.init();
    defer room.deinit();
    const theirs = try line.place.open(room.env(), "a");
    defer sys.close(theirs);
    const log = try sys.open("/dev/null", .{ .ACCMODE = .WRONLY }, 0);
    defer sys.close(log);
    var all: start.Start = undefined;
    try all.init(t.allocator, room.env(), room.dir.slice(), &.{ .{ .name = "a" }, .{ .name = "b" } }, .{ .log = log });
    try t.expectEqual(null, all.kept[0].listener);
    var other: start.Start = undefined;
    try t.expectError(error.Taken, other.init(t.allocator, room.env(), room.dir.slice(), &.{.{ .name = "b" }}, .{ .log = log }));
    sys.close(try line.place.call(room.env(), "start"));
    sys.close(try line.place.call(room.env(), "b"));
    all.deinit();
    sys.close(try line.place.call(room.env(), "a"));
    try t.expectError(error.NotFound, line.place.call(room.env(), "b"));
}

test "a socket that can't be had is tried again, and then the part is there" {
    var room: line.place.Room = undefined;
    try room.init();
    defer room.deinit();
    const theirs = try line.place.open(room.env(), "a");
    const log = try pipe();
    defer for (log) |fd| sys.close(fd);
    var all: start.Start = undefined;
    try all.init(t.allocator, room.env(), room.dir.slice(), &.{.{ .name = "a" }}, .{ .log = log[1] });
    defer all.deinit();
    const k = &all.kept[0];
    for (0..3) |_| {
        const at = k.due.?;
        all.work(at);
        try t.expect(k.due.? > at and k.listener == null);
    }
    try t.expectEqualStrings("no socket", k.last.?.slice());
    var buf: [1000]u8 = undefined;
    try t.expectEqual(1, std.mem.count(u8, buf[0..try sys.read(log[0], &buf)], "left alone"));
    sys.close(theirs);
    all.work(k.due.?);
    try t.expect(k.listener != null and k.fails == 0);
    sys.close(try line.place.call(room.env(), "a"));
}

test "a log that nobody reads holds nobody" {
    const log = try sys.check(linux.pipe2(&pipe_fds, .{ .CLOEXEC = true }));
    _ = log;
    defer for (pipe_fds) |fd| sys.close(fd);
    _ = try sys.check(linux.fcntl(pipe_fds[1], linux.F.SETPIPE_SZ, 4096));
    var room: line.place.Room = undefined;
    try room.init();
    defer room.deinit();
    var all: start.Start = undefined;
    try all.init(t.allocator, room.env(), room.dir.slice(), &.{.{ .name = "gone", .when = .always }}, .{ .log = pipe_fds[1] });
    defer all.deinit();
    // Filled to the last byte: the next word would wait for ever.
    const all_of_it: [4096]u8 = @splat('x');
    try sys.writeAll(pipe_fds[1], &all_of_it);
    all.work(sys.monoNs());
    try t.expect(all.kept[0].last != null);
}
var pipe_fds: [2]sys.fd_t = undefined;

test "it ends with who started it, however that ended, and doesn't begin without" {
    var line_buf: [40]u8 = undefined;
    var block: [1:null]?[*:0]const u8 = .{(try std.fmt.bufPrintSentinel(&line_buf, "RYO_STARTER={d}", .{linux.getpid()}, 0)).ptr};
    // Nobody we were started by.
    try t.expect(!start.staysWith(.{ .block = &block }));
    _ = linux.prctl(@backingInt(linux.PR.SET_PDEATHSIG), 0, 0, 0, 0);
    try t.expect(start.staysWith(.empty));
    const fds = try pipe();
    defer sys.close(fds[0]);
    const starter = try sys.check(linux.fork());
    if (starter == 0) {
        block[0] = (std.fmt.bufPrintSentinel(&line_buf, "RYO_STARTER={d}", .{linux.getpid()}, 0) catch linux.exit(1)).ptr;
        if (linux.fork() == 0) {
            if (start.staysWith(.{ .block = &block })) sys.writeAll(fds[1], "on") catch {};
        }
        sys.sleepNs(20 * sec);
        linux.exit(0);
    }
    sys.close(fds[1]);
    var buf: [4]u8 = undefined;
    var wait = [_]linux.pollfd{.{ .fd = fds[0], .events = linux.POLL.IN, .revents = 0 }};
    try sys.poll(&wait, 5 * sec);
    try t.expectEqual(2, try sys.read(fds[0], &buf));
    _ = linux.kill(@intCast(starter), .KILL);
    // The end of the pipe: nobody has it open any more.
    try sys.poll(&wait, 5 * sec);
    try t.expectEqual(0, try sys.read(fds[0], &buf));
    _ = zui.os.spawn.wait(@intCast(starter)) catch {};
}

test "what a part started ends with it" {
    var h: House = undefined;
    try h.init(&.{.{ .name = "a", .when = .always }}, .{});
    defer h.deinit();
    // The one it started doesn't listen to TERM.
    try h.script("a", "(trap '' TERM; echo >> \"$0\".deaf; exec /usr/bin/sleep 30) &\necho $! > \"$0\".child\nwait");
    h.turn();
    try deaf(&h, 1);
    var buf: [20]u8 = undefined;
    const p = try h.path("ryo-a.child");
    const fd = try sys.open(p.z(), .{}, 0);
    defer sys.close(fd);
    const child = try std.fmt.parseInt(linux.pid_t, std.mem.trim(u8, buf[0..try sys.read(fd, &buf)], "\n"), 10);
    try t.expectEqual(.SUCCESS, linux.errno(linux.kill(child, @fromBackingInt(0))));
    h.down();
    for (0..200) |_| {
        // It may be there a moment longer, for pid 1 to take what is left of it.
        const dead = linux.errno(linux.kill(child, @fromBackingInt(0))) == .SRCH or isZombie(child);
        if (dead) return;
        sys.sleepNs(5 * ms);
    }
    return error.TestUnexpectedResult;
}
fn isZombie(pid: linux.pid_t) bool {
    var b: [40]u8 = undefined;
    var text: [300]u8 = undefined;
    const fd = sys.open(std.fmt.bufPrintSentinel(&b, "/proc/{d}/stat", .{pid}, 0) catch unreachable, .{}, 0) catch return true;
    defer sys.close(fd);
    const n = sys.read(fd, &text) catch return true;
    const at = std.mem.findScalarLast(u8, text[0..n], ')') orelse return false;
    return text[at + 2] == 'Z';
}
fn pipe() ![2]sys.fd_t {
    var fds: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.pipe2(&fds, .{ .CLOEXEC = true, .NONBLOCK = true }));
    return fds;
}

/// Runs it as `main` does, for a while, and counts how often it went to sleep.
fn polls(h: *House, long: u64) !u64 {
    const stop = try sys.eventFd();
    defer sys.close(stop);
    const thread = try std.Thread.spawn(.{}, struct {
        fn go(all: *start.Start, fd: sys.fd_t) void {
            all.run(fd) catch {};
        }
    }.go, .{ &h.all, stop });
    sys.sleepNs(long);
    sys.wake(stop);
    thread.join();
    return h.all.polls;
}

test "with nothing to do it doesn't wake" {
    var h: House = undefined;
    try h.init(&.{ .{ .name = "a" }, .{ .name = "b", .when = .always } }, .{});
    defer h.deinit();
    try h.script("b", "exec /usr/bin/sleep 30");
    try t.expectEqual(1, try polls(&h, 400 * ms));
}

test "somebody at the door of a broken part doesn't keep it awake" {
    var h: House = undefined;
    try h.init(&.{.{ .name = "a" }}, .{});
    defer h.deinit();
    try h.script("a", "exit 3");
    const c = try h.call("a");
    defer sys.close(c);
    // Ends and waits of 100 and 500 ms: a handful of wakes, not thousands.
    const n = try polls(&h, 400 * ms);
    try t.expect(n >= 3 and n <= 8);
    try t.expectEqual(2, h.kept(0).starts);
}

/// The one line `start` says of its first part. Everything else is for `done`.
fn aboutIt(h: *House, buf: []u8) !words.Said {
    const g = try h.call("start");
    defer sys.close(g);
    h.turn();
    const got = try hear(g, buf);
    return line.read(words.Said, buf[0..got.len]);
}

fn say(h: *House, comptime format: []const u8, args: anytype) !void {
    var buf: [600]u8 = undefined;
    const g = try h.call("start");
    defer sys.close(g);
    h.turn();
    try sys.writeAll(g, try std.fmt.bufPrint(&buf, format ++ "\n", args));
    h.turn();
}

test "another program does a part's job for a while, and then the usual one again" {
    var h: House = undefined;
    try h.init(&.{.{ .name = "a" }}, .{});
    defer h.deinit();
    try h.answering("a");
    try h.answering("a.new");
    var buf: [500]u8 = undefined;
    const before = try h.call("a");
    defer sys.close(before);
    try sys.writeAll(before, "x\n");
    h.turn();
    _ = try answered(before, "x", "a");
    try say(&h, "try name=a program={s}/ryo-a.new", .{h.room.dir.slice()});
    // It was told to end, and somebody asks while nobody is there.
    const g = try h.call("a");
    defer sys.close(g);
    try sys.writeAll(g, "y\n");
    try h.end(0);
    const new = try answered(g, "y", "a.new");
    try t.expectEqual(h.pid(0), new);
    const it = (try aboutIt(&h, &buf)).part;
    try t.expectEqual(.trial, it.by);
    try t.expectEqualStrings((try h.path("ryo-a.new")).slice(), it.program.slice());
    // Told to begin anew it is still the one on trial.
    try say(&h, "restart name=a", .{});
    try h.end(0);
    try t.expectEqual(.trial, h.kept(0).by);
    try say(&h, "back name=a", .{});
    const again = try h.call("a");
    defer sys.close(again);
    try sys.writeAll(again, "z\n");
    try h.end(0);
    _ = try answered(again, "z", "a");
    const now = (try aboutIt(&h, &buf)).part;
    try t.expect(now.by == .ours and now.gave_up == null);
    // Nothing to go back from: it is left alone.
    const pid = h.pid(0);
    try say(&h, "back name=a", .{});
    try t.expect(h.pid(0) == pid and !h.kept(0).again);
    try t.expectEqualStrings("", h.logged());
}

test "one on trial that breaks again and again has to go, and who waits is answered by the usual one" {
    // One that breaks, and one that says it is done while somebody waits.
    for ([_][]const u8{ "exit 3", "exit 0" }) |how| {
        var h: House = undefined;
        try h.init(&.{.{ .name = "a" }}, .{ .waits = &.{ 100, 500 } });
        defer h.deinit();
        try h.answering("a");
        try h.script("a.new", how);
        const g = try h.call("a");
        defer sys.close(g);
        try sys.writeAll(g, "x\n");
        try say(&h, "try name=a program={s}/ryo-a.new", .{h.room.dir.slice()});
        if (h.kept(0).by == .trial and h.kept(0).again) try h.end(0);
        for (0..3) |i| {
            try t.expectEqual(.trial, h.kept(0).by);
            try h.marked("a.new", i + 1);
            try h.end(0);
            if (i < 2) h.now = h.kept(0).due.?;
            h.turn();
        }
        var buf: [500]u8 = undefined;
        const now = (try aboutIt(&h, &buf)).part;
        try t.expect(now.by == .ours and now.gave_up.? == .trial and now.state == .runs);
        const more = try h.call("a");
        defer sys.close(more);
        try sys.writeAll(more, "y\n");
        _ = try answered(more, "y", "a");
        try t.expect(std.mem.endsWith(u8, h.logged(), "ryo-start: a: the program on trial had to go, ours does its job now\n"));
        // The next one on trial has all its chances again.
        try h.answering("a.new");
        try say(&h, "try name=a program={s}/ryo-a.new", .{h.room.dir.slice()});
        try t.expect(h.kept(0).breaks == 0 and h.kept(0).gave_up == null);
    }
}

test "what is no program doesn't end the one that runs" {
    var h: House = undefined;
    try h.init(&.{.{ .name = "a", .when = .always }}, .{});
    defer h.deinit();
    try h.answering("a");
    try h.file("ryo-a.plain", "text", 0o600);
    h.turn();
    const pid = h.pid(0);
    const dir = h.room.dir.slice();
    try say(&h, "try name=a program={s}/ryo-a.plain", .{dir});
    try say(&h, "try name=a program={s}/nothing", .{dir});
    try say(&h, "try name=a program={s}", .{dir});
    try say(&h, "try name=a program=ryo-a", .{});
    try say(&h, "try name=b program={s}/ryo-a", .{dir});
    try t.expect(h.pid(0) == pid and !h.kept(0).again and h.kept(0).by == .ours);
    // One that goes before it could begin: the usual one is there at once.
    try h.answering("a.new");
    try say(&h, "try name=a program={s}/ryo-a.new", .{dir});
    try sys.removeIfThere((try h.path("ryo-a.new")).z());
    try h.end(0);
    try t.expect(h.pid(0) != 0 and h.pid(0) != pid);
    try t.expect(h.kept(0).by == .ours and h.kept(0).gave_up.? == .trial);
}

test "the person's own program goes before ours, until it breaks too often" {
    var h: House = undefined;
    var room: line.place.Room = undefined;
    try room.init();
    defer room.deinit();
    const own = try sys.Path.join(&.{ room.dir.slice(), "ryo-a" });
    try h.init(&.{.{ .name = "a", .when = .always }}, .{ .own = room.dir.slice(), .waits = &.{100} });
    defer h.deinit();
    try h.answering("a");
    try h.answering("a.own");
    h.turn();
    try t.expectEqual(.ours, h.kept(0).by);
    // It is noticed when the part begins anew.
    _ = try sys.check(linux.symlink((try h.path("ryo-a.own")).z(), own.z()));
    try say(&h, "restart name=a", .{});
    try h.end(0);
    try t.expectEqual(.own, h.kept(0).by);
    const g = try h.call("a");
    defer sys.close(g);
    try sys.writeAll(g, "x\n");
    _ = try answered(g, "x", "a.own");
    // One on trial breaks: back to the own one, which has all its chances.
    try h.script("a.new", "exit 3");
    try say(&h, "try name=a program={s}/ryo-a.new", .{h.room.dir.slice()});
    try h.end(0);
    for (0..3) |i| {
        try h.end(0);
        if (i < 2) h.now = h.kept(0).due.?;
        h.turn();
    }
    try t.expect(h.kept(0).by == .own and h.kept(0).gave_up.? == .trial and h.kept(0).breaks == 0);
    // Then the own one breaks, with a long life in between: that doesn't help it.
    for (0..3) |i| {
        h.now += 30 * sec;
        const c = try h.call("a");
        defer sys.close(c);
        try sys.writeAll(c, "die\n");
        try h.end(0);
        if (i < 2) h.now = h.kept(0).due.?;
        h.turn();
    }
    try t.expect(h.kept(0).by == .ours and h.kept(0).gave_up.? == .own);
    try t.expect(h.pid(0) != 0);
}
