//! Both sides together.

const std = @import("std");
const zui = @import("zui");
const line = @import("line.zig");
const sys = zui.os.sys;
const linux = std.os.linux;
const t = std.testing;

const Said = union(enum) { loud: struct { now: u32 }, done };
const Asked = union(enum) { louder: struct { by: i32 }, read };
const Part = line.Server(Asked, struct { asks: u32 = 0 });
const Shell = line.Client(Said);

const Pair = struct {
    room: line.place.Room,
    part: Part,
    loud: u32 = 50,
    asks: usize = 0,
    guests: usize = 0,

    fn init(p: *Pair) !void {
        p.* = .{ .room = undefined, .part = undefined };
        try p.room.init();
        errdefer p.room.deinit();
        p.part = try .init(t.allocator, p.room.env(), "loud");
    }
    fn deinit(p: *Pair) void {
        p.part.deinit();
        p.room.deinit();
    }
    /// One turn of the part.
    fn work(p: *Pair) void {
        while (p.part.next()) |event| switch (event) {
            .came => p.guests += 1,
            .went => p.guests -= 1,
            .asked => |a| {
                a.from.mine.asks += 1;
                p.asks += 1;
                switch (a.what) {
                    .louder => |l| {
                        p.loud = @intCast(@as(i32, @intCast(p.loud)) + l.by);
                        p.part.owe();
                    },
                    .read => a.from.owed = true,
                }
            },
        };
        while (p.part.owed()) |g| {
            g.say(Said{ .loud = .{ .now = p.loud } });
            g.say(@as(Said, .done));
        }
        p.part.flush();
    }
};

/// The newest, if the state was said in whole.
fn heard(c: *Shell) !?u32 {
    var now: ?u32 = null;
    var whole = true;
    while (c.next(0)) |event| switch (event) {
        .said => |s| switch (s) {
            .loud => |l| {
                now = l.now;
                whole = false;
            },
            .done => whole = true,
        },
        .began, .ended => {},
    };
    try t.expect(whole);
    return now;
}

test "a guest is told how things are, asks, and all hear of it" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    var a: Shell = try .init(t.allocator, p.room.env(), "loud");
    defer a.deinit();
    var b: Shell = try .init(t.allocator, p.room.env(), "loud");
    defer b.deinit();
    try t.expect(!a.ask(Asked{ .louder = .{ .by = 1 } }));
    try t.expect(a.next(0).? == .began);
    try t.expect(b.next(0).? == .began);
    p.work();
    try t.expectEqual(2, p.guests);
    try t.expectEqual(50, (try heard(&a)).?);
    try t.expectEqual(50, (try heard(&b)).?);
    try t.expectEqual(null, a.deadline());
    try t.expect(a.ask(Asked{ .louder = .{ .by = 5 } }));
    p.work();
    try t.expectEqual(55, (try heard(&a)).?);
    try t.expectEqual(55, (try heard(&b)).?);
    // Nothing is said when nothing is new.
    p.work();
    try t.expectEqual(null, try heard(&a));
    a.deinit();
    p.work();
    try t.expectEqual(1, p.guests);
    a = try .init(t.allocator, p.room.env(), "loud");
}

test "one that is slow hears the newest, and nobody waits for it" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    var slow: Shell = try .init(t.allocator, p.room.env(), "loud");
    defer slow.deinit();
    try t.expect(slow.next(0).? == .began);
    p.work();
    // Its socket is full.
    const g = p.part.guests.items[0];
    while (g.wire.idle()) {
        for (0..200) |_| {
            g.say(Said{ .loud = .{ .now = 7 } });
            g.say(@as(Said, .done));
        }
        g.wire.flush();
    }
    const behind = g.wire.out.written().len;
    p.part.flush();
    for (0..1000) |i| {
        p.loud = @intCast(i);
        p.part.owe();
        p.work();
    }
    // Nothing was added for it.
    try t.expect(g.wire.out.written().len <= behind and g.owed);
    // The part sleeps, and wakes when there is room to say more.
    try t.expect(!ready(p.part.fd));
    while (slow.wire.?.fill()) {}
    try t.expect(ready(p.part.fd));
    var last: ?u32 = null;
    for (0..1000) |_| {
        last = try heard(&slow) orelse last;
        p.work();
        if (last == 999) break;
    }
    try t.expectEqual(999, last.?);
}

fn ready(fd: sys.fd_t) bool {
    var fds = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    sys.poll(&fds, 0) catch return false;
    return fds[0].revents != 0;
}

test "much that is asked at once goes out as the part reads it" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    var c: Shell = try .init(t.allocator, p.room.env(), "loud");
    defer c.deinit();
    try t.expect(c.next(0).? == .began);
    p.work();
    _ = try heard(&c);
    // A word the part doesn't know, so it says nothing back that would wake us.
    const Hum = union(enum) { hum: struct { text: []const u8 } };
    const long: [40 << 10]u8 = @splat('m');
    var n: usize = 0;
    while (c.wire.?.idle()) : (n += 1) try t.expect(c.ask(Hum{ .hum = .{ .text = &long } }));
    try t.expect(!ready(c.fd));
    for (0..100) |_| {
        p.work();
        if (c.wire.?.idle()) break;
        try t.expect(ready(c.fd));
        try t.expectEqual(null, c.next(0));
    }
    p.work();
    try t.expect(c.wire.?.idle() and p.part.refused == n);
    // And then it rests.
    try t.expect(!ready(c.fd) and !ready(p.part.fd));
}

test "a part that broke is found again, and its new line begins anew" {
    var p: Pair = undefined;
    try p.init();
    defer p.room.deinit();
    var c: Shell = try .init(t.allocator, p.room.env(), "loud");
    defer c.deinit();
    try t.expect(c.next(0).? == .began);
    p.work();
    try t.expectEqual(50, (try heard(&c)).?);
    p.part.deinit();
    const second = std.time.ns_per_s;
    try t.expect(c.next(second).? == .ended);
    // Not there: less and less often.
    var now = c.deadline().?;
    try t.expect(now > second);
    var wait: u64 = 0;
    for (0..4) |_| {
        try t.expectEqual(null, c.next(now - 1));
        try t.expectEqual(null, c.next(now));
        const next = c.deadline().?;
        try t.expect(next - now > wait);
        wait = next - now;
        now = next;
    }
    p.part = try .init(t.allocator, p.room.env(), "loud");
    p.loud = 9;
    try t.expect(c.next(now).? == .began);
    p.work();
    try t.expectEqual(9, (try heard(&c)).?);
    // It works for a while, so it is called again soon should it break now, however long it was gone before.
    p.part.deinit();
    now += second;
    const soon = 50 * std.time.ns_per_ms;
    try t.expect(c.next(now).? == .ended);
    try t.expect(c.deadline().? - now <= soon);
    // Not there yet, so soon once more, and only then less and less often.
    now = c.deadline().?;
    try t.expectEqual(null, c.next(now));
    try t.expect(c.deadline().? - now <= soon);
    // One that breaks as soon as it spoke is left alone for longer and longer.
    for (0..4) |_| {
        now = c.deadline().?;
        p.part = try .init(t.allocator, p.room.env(), "loud");
        try t.expect(c.next(now).? == .began);
        p.work();
        try t.expectEqual(9, (try heard(&c)).?);
        p.part.deinit();
        try t.expect(c.next(now).? == .ended);
    }
    try t.expect(c.deadline().? - now >= second);
    p.part = try .init(t.allocator, p.room.env(), "loud");
    p.part.deinit();
}

test "much that is said at once is heard in one turn" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    var c: Shell = try .init(t.allocator, p.room.env(), "loud");
    defer c.deinit();
    try t.expect(c.next(0).? == .began);
    p.work();
    _ = try heard(&c);
    // Many times what one look at the socket brings.
    const g = p.part.guests.items[0];
    for (0..5000) |i| g.say(Said{ .loud = .{ .now = @intCast(i) } });
    g.say(@as(Said, .done));
    g.wire.flush();
    try t.expect(g.wire.idle());
    try t.expectEqual(4999, (try heard(&c)).?);
    try t.expect(!ready(c.fd));
}

test "asked before the part runs, it is heard when it does" {
    var room: line.place.Room = undefined;
    try room.init();
    defer room.deinit();
    const listener = try line.place.open(room.env(), "loud");
    var c: Shell = try .init(t.allocator, room.env(), "loud");
    defer c.deinit();
    try t.expect(c.next(0).? == .began);
    try t.expect(c.ask(Asked{ .louder = .{ .by = 3 } }));
    var p: Pair = .{ .room = room, .part = try .with(t.allocator, "loud", listener) };
    defer p.part.deinit();
    p.work();
    try t.expect(p.loud == 53 and p.asks == 1);
}

test "who asks for two things at once hears both" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    var c: Shell = try .init(t.allocator, p.room.env(), "loud");
    defer c.deinit();
    try t.expect(c.next(0).? == .began);
    p.work();
    _ = try heard(&c);
    // The answer to the first is still to go out when the second is to be answered.
    try sys.writeAll(c.wire.?.fd, "ping\nlouder by=1\n");
    p.work();
    try t.expectEqual(51, (try heard(&c)).?);
}

test "every part answers ping, and leaves out what it doesn't know" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    var w: line.Wire = .init(t.allocator, try line.place.call(p.room.env(), "loud"));
    defer w.deinit();
    try sys.writeAll(w.fd, "hello\nping n=7\nlouder by=much\nlouder by=2\nping\n");
    p.work();
    _ = w.fill();
    var pongs: usize = 0;
    while (w.next()) |l| {
        const pong = (line.read(line.Pong, l) catch continue).pong;
        try t.expectEqualStrings("loud", pong.part);
        try t.expectEqual(@as(u32, @intCast(linux.getpid())), pong.pid);
        try t.expect(pong.n == 7 or pongs == 1);
        pongs += 1;
    }
    try t.expect(pongs == 2 and p.loud == 52 and p.part.refused == 2);
}

test "a guest that floods it doesn't keep the others waiting, and too many are turned away" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    var flood: line.Wire = .init(t.allocator, try line.place.call(p.room.env(), "loud"));
    defer flood.deinit();
    var guests: [40]line.Wire = undefined;
    for (&guests) |*g| g.* = .init(t.allocator, line.place.call(p.room.env(), "loud") catch {
        // The kernel has no room for more that nobody let in yet.
        p.work();
        g.* = .init(t.allocator, try line.place.call(p.room.env(), "loud"));
        continue;
    });
    defer for (&guests) |*g| g.deinit();
    for (0..20) |_| {
        while (true) sys.writeAll(flood.fd, "louder by=0\n") catch break;
        p.work();
    }
    try t.expect(p.guests == 32 and p.part.guests.items.len == 32);
    var told: usize = 0;
    var away: usize = 0;
    for (&guests) |*g| {
        _ = g.fill();
        if (g.closed) away += 1 else if (g.next() != null) {
            told += 1;
        }
    }
    try t.expect(told == 31 and away == 9);
}

test "whatever is sent, the part lives" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    var random: std.Random.DefaultPrng = .init(3);
    const r = random.random();
    for (0..200) |_| {
        const fd = try line.place.call(p.room.env(), "loud");
        defer sys.close(fd);
        for (0..r.uintAtMost(usize, 5)) |_| {
            var buf: [300]u8 = undefined;
            const part = buf[0..r.uintLessThan(usize, buf.len)];
            r.bytes(part);
            for (part) |*c| if (r.uintLessThan(u8, 8) == 0) {
                c.* = '\n';
            };
            sys.writeAll(fd, part) catch {};
            if (r.boolean()) sys.writeAll(fd, "\nlouder by=0\n") catch {};
            p.work();
        }
    }
    p.work();
    p.work();
    try t.expectEqual(0, p.guests);
    try t.expect(p.asks > 200 and p.part.refused > 100);
}

test "with no numbers left for files guests are turned away, one after the other, and the part rests" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    for (0..3) |_| {
        var one: line.Wire = .init(t.allocator, try line.place.call(p.room.env(), "loud"));
        defer one.deinit();
        const free: u64 = @intCast(try sys.check(linux.fcntl(one.fd, linux.F.DUPFD_CLOEXEC, 0)));
        sys.close(@intCast(free));
        var limit: linux.rlimit = undefined;
        _ = try sys.check(linux.getrlimit(.NOFILE, &limit));
        _ = try sys.check(linux.setrlimit(.NOFILE, &.{ .cur = free, .max = limit.max }));
        p.work();
        const rests = !ready(p.part.fd);
        _ = try sys.check(linux.setrlimit(.NOFILE, &limit));
        try t.expect(rests and p.guests == 0 and p.part.spare != null);
        _ = one.fill();
        try t.expect(one.closed);
    }
    var one: line.Wire = .init(t.allocator, try line.place.call(p.room.env(), "loud"));
    defer one.deinit();
    p.work();
    try t.expectEqual(1, p.guests);
}

test "a script that asks and says no more is answered" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    const fd = try line.place.call(p.room.env(), "loud");
    var w: line.Wire = .init(t.allocator, fd);
    defer w.deinit();
    try sys.writeAll(fd, "ping n=4\nlouder by=2\n");
    _ = try sys.check(linux.shutdown(fd, linux.SHUT.WR));
    for (0..3) |_| p.work();
    try t.expect(p.guests == 0 and !ready(p.part.fd));
    // One that asked for more than fits is waited for, asleep.
    const slow = try line.place.call(p.room.env(), "loud");
    defer sys.close(slow);
    const pings: [800][5]u8 = @splat("ping\n".*);
    for (0..10) |_| try sys.writeAll(slow, std.mem.sliceAsBytes(&pings));
    _ = try sys.check(linux.shutdown(slow, linux.SHUT.WR));
    for (0..20) |_| p.work();
    try t.expect(p.guests == 1 and !p.part.guests.items[0].wire.idle() and !p.part.guests.items[0].behind);
    try t.expect(!ready(p.part.fd));
    while (!w.closed) _ = w.fill();
    try t.expectEqual(4, (try line.read(line.Pong, w.next().?)).pong.n);
    try t.expectEqual(52, (try line.read(Said, w.next().?)).loud.now);
    try t.expect(try line.read(Said, w.next().?) == .done and w.next() == null);
}

test "one that asks more than it reads is listened to as fast as it reads" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    var w: line.Wire = .init(t.allocator, try line.place.call(p.room.env(), "loud"));
    defer w.deinit();
    var asked: usize = 0;
    var answered: usize = 0;
    var most: usize = 0;
    const pings: [800][5]u8 = @splat("ping\n".*);
    const many = std.mem.sliceAsBytes(&pings);
    while (asked < 200_000) {
        // What it asks at once has answers longer than all that may lie unread.
        while (sys.write(w.fd, many)) |n| asked += n / 5 else |_| {}
        for (0..20) |_| p.work();
        try t.expect(p.guests == 1 and !ready(p.part.fd));
        most = @max(most, p.part.guests.items[0].wire.unread());
        for (0..10) |_| {
            _ = w.fill();
            while (w.next()) |l| if (line.read(line.Pong, l)) |_| {
                answered += 1;
            } else |_| {};
        }
    }
    try t.expect(most > 200 << 10 and most < 300 << 10);
    for (0..100_000) |_| {
        if (answered == asked) break;
        p.work();
        _ = w.fill();
        while (w.next()) |l| if (line.read(line.Pong, l)) |_| {
            answered += 1;
        } else |_| {};
    }
    try t.expectEqual(asked, answered);
    // One that goes while it is behind is gone.
    while (sys.write(w.fd, many)) |_| {} else |_| {}
    p.work();
    try t.expect(p.part.guests.items[0].behind);
    w.close();
    p.work();
    try t.expect(p.guests == 0 and !ready(p.part.fd));
}
