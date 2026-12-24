const std = @import("std");
const zui = @import("zui");
const line = @import("line");
const start = @import("start");
const ask = @import("ask.zig");
const sys = zui.os.sys;
const linux = std.os.linux;
const t = std.testing;

const ms = std.time.ns_per_ms;
const sec = std.time.ns_per_s;

fn todo(args: []const [:0]const u8) ?ask.Todo {
    return ask.arguments(args);
}

test "what is asked for, and what is wrong use" {
    try t.expect(todo(&.{}).? == .table);
    try t.expect(todo(&.{"--help"}).? == .help);
    try t.expectEqualStrings("sound", todo(&.{"sound"}).?.listen);
    const send = todo(&.{ "sound", "set volume=3", "-x" }).?.send;
    try t.expectEqualStrings("sound", send.name);
    try t.expectEqual(2, send.lines.len);
    try t.expectEqual(2000, todo(&.{ "--time", "sound" }).?.time.n);
    try t.expectEqual(5, todo(&.{ "--time", "sound", "5" }).?.time.n);
    for ([_][]const [:0]const u8{
        &.{"--what"},             &.{ "--help", "x" },               &.{"--time"},
        &.{ "--time", "a/b" },    &.{ "--time", "sound", "0" },      &.{ "--time", "sound", "many" },
        &.{""},                   &.{".."},                          &.{"a.b"},
        &.{ "../sound", "ping" }, &.{ "--time", "sound", "100001" }, &.{ "--time", "sound", "1", "2" },
    }) |wrong| try t.expectEqual(null, todo(wrong));
    try t.expect(ask.isName("a1Z") and !ask.isName("a b") and !ask.isName("-a") and !ask.isName("abcdefghijabcdefghijabcdefghij123"));
}

test "the memory and the processor time in /proc's words" {
    try t.expectEqual(1234, ask.pss("00400000-7ffd [rollup]\nRss:    9999 kB\nPss:                1234 kB\nPss_Anon:  7 kB\n"));
    try t.expectEqual(null, ask.pss("Pss_Anon:  7 kB\n"));
    try t.expectEqual(null, ask.pss("Pss: kB\n"));
    try t.expectEqual(null, ask.pss(""));
    try t.expectEqual(30, ask.cpu("12 (a) b) (c) S 1 2 3 4 5 6 7 8 9 10 13 17 99 99\n"));
    try t.expectEqual(null, ask.cpu("12 (a) S 1 2 3\n"));
    try t.expectEqual(null, ask.cpu("12 a S"));
    var me: ask.Row = .{ .name = .of("me"), .state = "runs", .pid = @intCast(linux.getpid()) };
    ask.measure(&me);
    try t.expect(me.pss_kb.? > 100 and me.ticks != null);
}

test "the table, column under column" {
    var buf: [1000]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try ask.writeTable(&w, &.{
        .{ .name = .of("sound"), .state = "runs", .pid = 812, .starts = 2, .last = .of("signal SEGV"), .pss_kb = 1536, .ticks = 1203 },
        .{ .name = .of("notifications"), .state = "rests", .starts = 0 },
    });
    try t.expectEqualStrings(
        \\part           state  pid  memory  processor  started  ended last
        \\sound          runs   812  1.5 MB    12.03 s        2  signal SEGV
        \\notifications  rests    -       -          -        0  -
        \\
    , w.buffered());
}

test "usually, 99 of 100, at worst" {
    var all: [200]u64 = undefined;
    for (&all, 0..) |*v, i| v.* = 200 - i;
    const times = ask.Times.of(&all);
    try t.expectEqual(101, times.usually);
    try t.expectEqual(198, times.most);
    try t.expectEqual(200, times.worst);
    var one = [_]u64{7};
    try t.expectEqual(ask.Times{ .usually = 7, .most = 7, .worst = 7 }, ask.Times.of(&one));
}

fn pipe() ![2]sys.fd_t {
    var fds: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.pipe2(&fds, .{ .CLOEXEC = true }));
    return fds;
}

/// What was written to a pipe whose other end is closed.
fn rest(fd: sys.fd_t, buf: []u8) ![]const u8 {
    var len: usize = 0;
    while (true) {
        const n = try sys.read(fd, buf[len..]);
        if (n == 0) return buf[0..len];
        len += n;
    }
}

/// Answers each piece it gets with the same, and leaves after `bye`.
fn echo(fd: sys.fd_t, got: *[200]u8, len: *usize) void {
    while (true) {
        const n = sys.read(fd, got[len.*..]) catch break;
        if (n == 0) break;
        sys.writeAll(fd, got[len.*..][0..n]) catch break;
        len.* += n;
        if (std.mem.find(u8, got[0..len.*], "bye") != null) break;
    }
    _ = linux.shutdown(fd, linux.SHUT.RDWR);
}

test "lines are sent, what is said is printed, and quiet ends it" {
    const ends = try sys.socketPair();
    defer for (ends) |fd| sys.close(fd);
    var got: [200]u8 = undefined;
    var len: usize = 0;
    const thread = try std.Thread.spawn(.{}, echo, .{ ends[1], &got, &len });
    const out = try pipe();
    defer sys.close(out[0]);
    const lines = try ask.joined(t.allocator, &.{ "ping n=1", "read" });
    defer t.allocator.free(lines);
    const before = sys.monoNs();
    try t.expectEqual(.heard, try ask.talk(ends[0], null, out[1], lines, 200 * ms));
    const took = sys.monoNs() - before;
    try t.expect(took >= 200 * ms and took < 2 * sec);
    sys.close(out[1]);
    var buf: [200]u8 = undefined;
    try t.expectEqualStrings("ping n=1\nread\n", try rest(out[0], &buf));
    _ = linux.shutdown(ends[0], linux.SHUT.RDWR);
    thread.join();
}

test "quiet is counted from what was said last" {
    const ends = try sys.socketPair();
    defer for (ends) |fd| sys.close(fd);
    const out = try pipe();
    defer sys.close(out[0]);
    // Longer all together than the quiet it takes to end, never so long between two.
    const thread = try std.Thread.spawn(.{}, struct {
        fn say(fd: sys.fd_t) void {
            for (0..6) |_| {
                sys.sleepNs(80 * ms);
                sys.writeAll(fd, "more\n") catch return;
            }
        }
    }.say, .{ends[1]});
    defer thread.join();
    try t.expectEqual(.heard, try ask.talk(ends[0], null, out[1], "", 300 * ms));
    sys.close(out[1]);
    var buf: [100]u8 = undefined;
    try t.expectEqualStrings("more\nmore\nmore\nmore\nmore\nmore\n", try rest(out[0], &buf));
}

test "what is typed is sent, the last line too, and the part's end ends it" {
    const ends = try sys.socketPair();
    defer for (ends) |fd| sys.close(fd);
    var got: [200]u8 = undefined;
    var len: usize = 0;
    const thread = try std.Thread.spawn(.{}, echo, .{ ends[1], &got, &len });
    const in = try pipe();
    defer sys.close(in[0]);
    const out = try pipe();
    defer sys.close(out[0]);
    // No end of line at the end.
    try sys.writeAll(in[1], "one\nbye");
    sys.close(in[1]);
    _ = try ask.talk(ends[0], in[0], out[1], "", null);
    sys.close(out[1]);
    var buf: [200]u8 = undefined;
    try t.expectEqualStrings("one\nbye", (try rest(out[0], &buf))[0..7]);
    thread.join();
}

test "one that needs a while for its first word is waited for, and one that never stops isn't" {
    const ends = try sys.socketPair();
    defer sys.close(ends[0]);
    const out = try sys.open("/dev/null", .{ .ACCMODE = .WRONLY }, 0);
    defer sys.close(out);
    const thread = try std.Thread.spawn(.{}, struct {
        fn say(fd: sys.fd_t) void {
            defer sys.close(fd);
            sys.sleepNs(600 * ms);
            for (0..200) |_| {
                sys.writeAll(fd, "more\n") catch return;
                sys.sleepNs(20 * ms);
            }
        }
    }.say, .{ends[1]});
    const before = sys.monoNs();
    try t.expectEqual(.heard, try ask.talk(ends[0], null, out, "", 100 * ms));
    const took = sys.monoNs() - before;
    try t.expect(took > 2 * sec and took < 3500 * ms);
    _ = linux.shutdown(ends[0], linux.SHUT.RDWR);
    thread.join();
}

test "a typed line without an end gets one" {
    const ends = try sys.socketPair();
    defer for (ends) |fd| sys.close(fd);
    const in = try pipe();
    defer sys.close(in[0]);
    const out = try pipe();
    defer for (out) |fd| sys.close(fd);
    try sys.writeAll(in[1], "word");
    sys.close(in[1]);
    try t.expectEqual(.silent, try ask.talk(ends[0], in[0], out[1], "", 100 * ms));
    var buf: [20]u8 = undefined;
    const n = try sys.read(ends[1], &buf);
    try t.expectEqualStrings("word\n", buf[0..n]);
}

test "a part that doesn't listen doesn't hold it for ever" {
    const ends = try sys.socketPair();
    defer for (ends) |fd| sys.close(fd);
    const out = try pipe();
    defer for (out) |fd| sys.close(fd);
    const much = try t.allocator.alloc(u8, 4 << 20);
    defer t.allocator.free(much);
    @memset(much, 'x');
    const before = sys.monoNs();
    try t.expectEqual(.unsent, try ask.talk(ends[0], null, out[1], much, 100 * ms));
    try t.expect(sys.monoNs() - before < 3 * sec);
}

const Sleeper = struct {
    room: line.place.Room,
    all: start.Start,
    stop: sys.fd_t,
    thread: std.Thread,

    /// A ryo-start with one part that runs and one that rests.
    fn init(s: *Sleeper) !void {
        try s.room.init();
        const path = try sys.Path.join(&.{ s.room.dir.slice(), "ryo-a" });
        const fd = try sys.open(path.z(), .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o700);
        try sys.writeAll(fd, "#!/bin/sh\nexec /usr/bin/sleep 30\n");
        sys.close(fd);
        try s.all.init(t.allocator, s.room.env(), s.room.dir.slice(), &.{ .{ .name = "a", .when = .always }, .{ .name = "b" } }, .{ .out = null });
        s.stop = try sys.eventFd();
        s.thread = try std.Thread.spawn(.{}, struct {
            fn go(one: *Sleeper) void {
                one.all.run(one.stop) catch {};
            }
        }.go, .{s});
    }
    fn deinit(s: *Sleeper) void {
        sys.wake(s.stop);
        s.thread.join();
        s.all.deinit();
        sys.close(s.stop);
        s.room.deinit();
    }
};

test "the table of a ryo-start that runs, and of none" {
    var room: line.place.Room = undefined;
    try room.init();
    defer room.deinit();
    var buf: [1000]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try t.expectError(error.NotThere, ask.table(t.allocator, room.env(), &w, sec));
    try t.expectError(error.NoFolder, ask.table(t.allocator, .empty, &w, sec));
    // Somebody is there and says nothing.
    const mute = try line.place.open(room.env(), "start");
    defer sys.close(mute);
    try t.expectError(error.Silent, ask.table(t.allocator, room.env(), &w, 100 * ms));

    var s: Sleeper = undefined;
    try s.init();
    defer s.deinit();
    var rows: [start.most]ask.Row = undefined;
    var got = try ask.parts(t.allocator, s.room.env(), &rows, 5 * sec);
    // It may be asked before the part is started.
    while (got[0].pid == 0) got = try ask.parts(t.allocator, s.room.env(), &rows, 5 * sec);
    try t.expectEqual(2, got.len);
    try t.expectEqualStrings("runs", got[0].state);
    try t.expectEqualStrings("rests", got[1].state);
    try ask.table(t.allocator, s.room.env(), &w, 5 * sec);
    try t.expect(std.mem.find(u8, w.buffered(), " MB ") != null);
    try t.expect(std.mem.find(u8, w.buffered(), "\nb     rests") != null);
}

test "pings are timed" {
    var room: line.place.Room = undefined;
    try room.init();
    defer room.deinit();
    const Part = line.Server(union(enum) { none }, struct {});
    var part: Part = try .init(t.allocator, room.env(), "quick");
    defer part.deinit();
    var on: std.atomic.Value(bool) = .init(true);
    const thread = try std.Thread.spawn(.{}, struct {
        fn serve(p: *Part, going: *std.atomic.Value(bool)) void {
            while (going.load(.acquire)) {
                while (p.next()) |_| {}
                p.wait(sys.monoNs() + 10 * ms);
            }
        }
    }.serve, .{ &part, &on });
    defer {
        on.store(false, .release);
        thread.join();
    }
    const times = try ask.time(t.allocator, room.env(), "quick", 50);
    try t.expect(times.usually > 0 and times.usually <= times.most and times.most <= times.worst and times.worst < 2 * sec);
    try t.expectError(error.NotThere, ask.time(t.allocator, room.env(), "nobody", 1));
}
