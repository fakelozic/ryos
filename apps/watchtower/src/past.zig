//! What the recorder (`recorder.zig`) has kept, for a window that opens: asked for, looked through and
//! made into a `Model`, all on the reading thread. The first look of the window then stands for the
//! newest second of it, and the next one comes a second later, so there is no gap and no second is there
//! twice. Nothing the other end says is taken on trust: without a good answer, and soon, it is as if
//! nobody had recorded.

const std = @import("std");
const zui = @import("zui");
const model = @import("model.zig");
const read = @import("read.zig");
const recorder = @import("recorder.zig");
const wire = @import("wire.zig");
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const nan = std.math.nan(f32);

/// The recorder answers in a millisecond. One that hangs holds back the first numbers for so long.
const patience = 250 * std.time.ns_per_ms;
/// Far more than an hour ever takes.
const most_bytes = 4 << 20;

pub const Answer = union(enum) {
    /// The names and the seconds, the caller's.
    all: []u8,
    /// One of an earlier Watchtower, whose words this one doesn't know.
    older,
    none,
};

pub fn ask(gpa: Allocator, env: sys.Environ) Answer {
    const at = recorder.address(env) catch return .none;
    const fd: sys.fd_t = @intCast(sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0)) catch return .none);
    defer sys.close(fd);
    _ = sys.check(linux.connect(fd, @ptrCast(&at), @sizeOf(linux.sockaddr.un))) catch return .none;
    if (!recorder.ours(fd)) return .none;
    return hear(gpa, fd, sys.monoNs() + patience) catch .none;
}

pub fn hear(gpa: Allocator, fd: sys.fd_t, until: u64) !Answer {
    // The greeting, up to its line's end, and how much follows.
    var buf: [recorder.greeting.len + 12]u8 = undefined;
    var n: usize = 0;
    const theirs = while (n < buf.len) {
        try whole(fd, buf[n..][0..1], until);
        n += 1;
        if (buf[n - 1] != '\n') continue;
        const number = std.mem.cutPrefix(u8, buf[0 .. n - 1], recorder.greeting) orelse return error.Rubbish;
        break try std.fmt.parseInt(u32, number, 10);
    } else return error.Rubbish;
    if (theirs != recorder.version) return if (theirs < recorder.version) .older else .none;
    var len: [4]u8 = undefined;
    try whole(fd, &len, until);
    const size = std.mem.readInt(u32, &len, .little);
    if (size > most_bytes) return error.Rubbish;
    const bytes = try gpa.alloc(u8, size);
    errdefer gpa.free(bytes);
    try whole(fd, bytes, until);
    return .{ .all = bytes };
}

/// Fills `to`, or fails.
fn whole(fd: sys.fd_t, to: []u8, until: u64) !void {
    var n: usize = 0;
    while (n < to.len) {
        const got = sys.read(fd, to[n..]) catch |e| switch (e) {
            error.Interrupted => continue,
            error.WouldBlock => {
                const now = sys.monoNs();
                if (now >= until) return error.TooSlow;
                var fds = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
                try sys.poll(&fds, until - now);
                continue;
            },
            else => return e,
        };
        if (got == 0) return error.Rubbish;
        n += got;
    }
}

pub const Past = struct {
    arena: std.heap.ArenaAllocator,
    /// Who was there in the last hour.
    names: []const recorder.Named,
    /// When the newest second was, on `Beat.clock`.
    at: u64,
    /// All seconds but the newest.
    model: model.Model,
    newest: read.Sample,

    /// Null when nothing was recorded yet. `now` is on `Beat.clock`.
    pub fn from(gpa: Allocator, bytes: []const u8, now: u64) wire.Reader.Error!?Past {
        var p: Past = .{ .arena = .init(gpa), .names = &.{}, .at = 0, .model = try .init(gpa), .newest = .{ .arena = .init(gpa) } };
        errdefer p.deinit();
        var r: wire.Reader = .{ .left = bytes, .a = p.arena.allocator() };
        const head = try r.get(recorder.Head);
        if (head.at > now +| std.time.ns_per_s or head.names.len > recorder.most_names) return error.Rubbish;
        p.at = @min(head.at, now);
        p.names = head.names;
        for (p.names, 0..) |*n, i| {
            if (n.id & read.app_bit == 0) return error.Rubbish;
            for (p.names[0..i]) |*other| if (other.id == n.id) return error.Rubbish;
        }
        var count: usize = 0;
        var missed: u64 = 0;
        while (r.left.len > 0) : (count += 1) {
            if (count > 0) try p.model.take(&p.newest);
            // The oldest ones may be older than an hour: they go some at a time.
            if (count == model.keep) return error.Rubbish;
            _ = p.newest.arena.reset(.retain_capacity);
            r.a = p.newest.arena.allocator();
            const s = try r.get(recorder.Second);
            try p.second(&s);
            // What was before the first one doesn't matter.
            if (count == 0) p.newest.missed = 0;
            // Each costs a little time: a PC that slept so often would have hardly a second between.
            missed += @min(p.newest.missed, model.keep);
            if (missed > 16 * model.keep) return error.Rubbish;
        }
        if (count > 0) return p;
        p.deinit();
        return null;
    }

    pub fn deinit(p: *Past) void {
        p.newest.arena.deinit();
        p.model.deinit();
        p.arena.deinit();
    }

    fn second(p: *Past, s: *const recorder.Second) wire.Reader.Error!void {
        // No clock says that: it is only there so that no sum with it can overflow.
        if (s.wall < 0 or s.wall > 1 << 40) return error.Rubbish;
        const out = &p.newest;
        out.* = .{ .arena = out.arena, .wall = s.wall, .origin = .recorded, .missed = s.missed };
        for (&out.facts, s.facts) |*to, v| to.* = sane(v);
        if (s.cores.len > recorder.most_cores) return error.Rubbish;
        out.cores = try out.arena.allocator().dupe(u8, s.cores);
        for (out.cores) |*v| if (v.* > 100) {
            v.* = model.unknown;
        };
        out.apps = try out.arena.allocator().alloc(read.App, s.apps.len);
        var seen: std.StaticBitSet(recorder.most_names) = .empty;
        for (out.apps, s.apps) |*a, u| {
            if (u.name >= p.names.len or seen.isSet(u.name)) return error.Rubbish;
            seen.set(u.name);
            const n = &p.names[u.name];
            a.* = .{ .id = n.id, .name = n.name, .icon = n.icon, .kind = n.kind, .v = @splat(nan), .parts = 0 };
            a.v[@backingInt(model.Part.cpu)] = sane(u.cpu);
            a.v[@backingInt(model.Part.mem)] = sane(u.mem);
        }
    }

    fn sane(v: f32) f32 {
        return if (v >= 0 and v < std.math.inf(f32)) v else nan;
    }

    /// The past with the window's first look `s` in it, taken at `time`, and when the next one is due. That
    /// first look stands for the newest second: it knows more than was recorded, but not yet what takes
    /// two looks to tell, which is the recorder's. `p` is used up, also by an error.
    pub fn join(p: *Past, s: *read.Sample, time: u64) error{OutOfMemory}!struct { model: model.Model, due: u64 } {
        defer p.arena.deinit();
        defer p.newest.arena.deinit();
        errdefer p.model.deinit();
        const second_ns = std.time.ns_per_s;
        if (time -| p.at >= second_ns * 3 / 2) {
            // Nothing was recorded for a while: it is a second of its own.
            var beat: recorder.Beat = .{ .last = p.at };
            try p.model.take(&p.newest);
            s.missed = beat.step(time);
        } else {
            s.wall = p.newest.wall;
            s.missed = p.newest.missed;
            for (&s.facts, p.newest.facts) |*to, v| if (std.math.isNan(to.*)) {
                to.* = v;
            };
            const n = @min(s.cores.len, p.newest.cores.len);
            for (s.cores[0..n], p.newest.cores[0..n]) |*to, v| if (to.* == model.unknown) {
                to.* = v;
            };
            const two_looks = [_]model.Part{ .cpu, .disk, .read, .net, .down };
            for (s.apps) |*a| {
                // Memory that is no app's has none of that.
                if (a.kind.bare()) continue;
                for (two_looks) |k| a.v[@backingInt(k)] = nan;
                for (p.newest.apps) |*was| if (was.id == a.id) {
                    a.v[@backingInt(model.Part.cpu)] = was.v[@backingInt(model.Part.cpu)];
                };
            }
            for (s.procs) |*x| for (two_looks) |k| {
                x.v[@backingInt(k)] = nan;
            };
        }
        try p.model.take(s);
        return .{ .model = p.model, .due = @max(time + read.Worker.soon, p.at + second_ns) };
    }
};

const testing = std.testing;
const Tape = recorder.Tape;
const s_ns = std.time.ns_per_s;

/// A window's first look, `after` ns after the newest recorded second.
const First = struct {
    sample: read.Sample,
    apps: [2]read.App = undefined,
    procs: [1]read.Proc = undefined,
    /// One look alone doesn't tell how busy a thread is. One more than was recorded.
    cores: [4]u8 = @splat(model.unknown),

    fn fill(f: *First, notes: u64) void {
        f.* = .{ .sample = .{ .arena = undefined, .wall = 5 } };
        f.apps[0] = .{ .id = notes, .name = "Notes", .icon = "", .kind = .app, .v = @splat(0), .parts = 1 };
        f.apps[0].v[@backingInt(model.Part.mem)] = 2;
        f.apps[0].v[@backingInt(model.Part.threads)] = 4;
        f.apps[1] = .{ .id = read.app_bit | 9, .name = "New", .icon = "", .kind = .app, .v = @splat(0), .parts = 0 };
        f.procs[0] = .{ .id = 12, .pid = 12, .parent = 1, .app = 0, .name = "notes", .cmd = "notes", .user = "sam", .started = 1, .v = @splat(0) };
        f.sample.apps = &f.apps;
        f.sample.procs = &f.procs;
        f.sample.cores = &f.cores;
        f.sample.facts[@backingInt(model.Fact.mem)] = 7;
    }
};

test "the first look stands for the newest second, wherever in it the window opens" {
    const cpu = @backingInt(model.Part.cpu);
    // The recorder has just looked, is about to, and is a little late.
    for ([_]u64{ 0, 1, 500, 999, 1040, 1499 }, [_]u64{ 1000, 1000, 1000, 1399, 1440, 1899 }) |after, due| {
        var t: Tape = try .init();
        defer t.deinit();
        t.app(0, "Notes", 12, 1);
        for (0..100) |_| t.add(1, 0);
        const bytes = try t.told(testing.allocator);
        defer testing.allocator.free(bytes);
        const now = t.at + after * std.time.ns_per_ms;
        var p = (try Past.from(testing.allocator, bytes, now)).?;
        try testing.expectEqual(99, p.model.now);
        var f: First = undefined;
        f.fill(t.apps[0].id);
        var got = try p.join(&f.sample, now);
        const m = &got.model;
        defer m.deinit();
        try testing.expectEqual(t.at + due * std.time.ns_per_ms, got.due);
        // None twice, none missing: each has the wall clock and the number of its own.
        try testing.expectEqual(100, m.now);
        for (1..101) |i| {
            try testing.expectEqual(t.sample.wall - 100 + @as(i64, @intCast(i)), m.wall(i));
            try testing.expectEqual(@as(f32, @floatFromInt(@mod(m.wall(i), 100))), m.fact(.cpu, i));
            try testing.expectEqual(if (i < 100) model.Origin.recorded else .live, m.origin(i));
            // Each thread too, the one that was off and the one nobody recorded unknown.
            try testing.expectEqual(m.fact(.cpu, i), m.core(0, i));
            try testing.expectEqual(50, m.core(1, i));
            for (2..4) |thread| try testing.expect(std.math.isNan(m.core(thread, i)));
        }
        // One app all along, with its processor from the recorder and its memory of now.
        const notes = m.byId(t.apps[0].id).?;
        try testing.expectEqual(1, notes.from);
        try testing.expectEqual(12, notes.v[cpu]);
        try testing.expectEqual(2, notes.v[@backingInt(model.Part.mem)]);
        try testing.expect(std.math.isNan(notes.v[@backingInt(model.Part.disk)]));
        try testing.expect(std.math.isNan(m.byId(12).?.v[cpu]));
        try testing.expect(std.math.isNan(m.byId(read.app_bit | 9).?.v[cpu]));
        var line: [100]f32 = undefined;
        m.trace(notes, .cpu, 1, &line);
        for (line) |v| try testing.expectEqual(12, v);
        // Nobody recorded its disk, and one look alone doesn't tell: that isn't 0.
        m.trace(notes, .disk, 1, &line);
        for (line) |v| try testing.expect(std.math.isNan(v));
        // The next look, on time: the second after it.
        var beat: recorder.Beat = .{ .last = got.due - s_ns };
        try testing.expectEqual(0, beat.step(got.due + 100_000));
        try testing.expectEqual(0, beat.step(got.due + s_ns + 50_000));
    }
}

test "a recorder that stood still leaves a gap as long as that" {
    var t: Tape = try .init();
    defer t.deinit();
    t.app(0, "Notes", 12, 1);
    for (0..10) |_| t.add(1, 0);
    t.add(1, 4);
    const bytes = try t.told(testing.allocator);
    defer testing.allocator.free(bytes);
    const now = t.at + 20 * s_ns + 5;
    var p = (try Past.from(testing.allocator, bytes, now)).?;
    var f: First = undefined;
    f.fill(t.apps[0].id);
    var got = try p.join(&f.sample, now);
    const m = &got.model;
    defer m.deinit();
    try testing.expectEqual(now + read.Worker.soon, got.due);
    // Ten, four nobody saw, one, nineteen nobody saw, and now.
    try testing.expectEqual(35, m.now);
    for (1..36) |i| {
        const want: model.Origin = if (i <= 10 or i == 15) .recorded else if (i == 35) .live else .none;
        try testing.expectEqual(want, m.origin(i));
        try testing.expectEqual(want != .recorded, std.math.isNan(m.fact(.cpu, i)));
        try testing.expectEqual(want != .recorded, std.math.isNan(m.core(1, i)));
        var one: [1]f32 = undefined;
        m.trace(m.byId(t.apps[0].id).?, .mem, i, &one);
        try testing.expectEqual(want == .none, std.math.isNan(one[0]));
    }
    try testing.expectEqual(5, m.wall(35));
    try testing.expectEqual(4, m.wall(34));
}

test "one second is a past already, none isn't, and more than an hour is as much as is kept" {
    var t: Tape = try .init();
    defer t.deinit();
    t.app(0, "Notes", 12, 1);
    for ([_]usize{ 0, 1, 2 * recorder.hour }) |n| {
        for (0..n) |_| t.add(1, 0);
        const bytes = try t.told(testing.allocator);
        defer testing.allocator.free(bytes);
        var p = try Past.from(testing.allocator, bytes, t.at) orelse {
            try testing.expectEqual(0, n);
            continue;
        };
        var f: First = undefined;
        f.fill(t.apps[0].id);
        var got = try p.join(&f.sample, t.at);
        defer got.model.deinit();
        try testing.expect(got.model.now == n or (n > 1 and got.model.now >= recorder.hour));
        try testing.expectEqual(t.sample.wall, got.model.wall(got.model.now));
    }
}

test "what is cut off, changed or makes no sense is thrown away or harmless" {
    var t: Tape = try .init();
    defer t.deinit();
    t.app(0, "Notes", 12, 1);
    t.app(1, "Sums", 1, 3);
    for (0..4) |i| t.add(2, @intCast(i));
    const good = try t.told(testing.allocator);
    defer testing.allocator.free(good);
    // Cut off anywhere: only whole seconds are any good.
    for (0..good.len) |n| if (Past.from(testing.allocator, good[0..n], t.at)) |got| if (got) |x| {
        var p = x;
        try testing.expect(p.model.now < 3 + 6);
        p.deinit();
    } else {} else |e| try testing.expectEqual(error.Rubbish, e);
    const bad = try testing.allocator.dupe(u8, good);
    defer testing.allocator.free(bad);
    var random: std.Random.DefaultPrng = .init(7);
    const r = random.random();
    var fine: usize = 0;
    for (0..4000) |_| {
        @memcpy(bad, good);
        for (0..r.intRangeAtMost(usize, 1, 4)) |_| bad[r.uintLessThan(usize, bad.len)] = switch (r.uintLessThan(u8, 4)) {
            0 => 0,
            1 => 0xff,
            2 => 0x7f,
            else => r.int(u8),
        };
        var p = (Past.from(testing.allocator, bad, t.at) catch continue) orelse continue;
        fine += 1;
        var f: First = undefined;
        f.fill(t.apps[0].id);
        var got = try p.join(&f.sample, t.at);
        defer got.model.deinit();
        for (1..got.model.now + 1) |i| {
            const v = got.model.fact(.cpu, i);
            try testing.expect(std.math.isNan(v) or v >= 0);
            for (0..3) |k| {
                const c = got.model.core(k, i);
                try testing.expect(std.math.isNan(c) or c <= 100);
            }
        }
    }
    try testing.expect(fine > 100);
    // From the future.
    try testing.expectError(error.Rubbish, Past.from(testing.allocator, good, t.at - 2 * s_ns));
}

/// Somebody who is no recorder, on the recorder's place, and what the window makes of it.
fn meet(says: []const u8, stays: bool) !struct { Answer, u64 } {
    var r: recorder.Runtime = undefined;
    const env = try r.make();
    defer r.deinit();
    const door: recorder.Door = try .open(env);
    defer door.close();
    const S = struct {
        fn run(d: *const recorder.Door, words: []const u8, stay: bool, over: *zui.os.sync.Bell) void {
            var fds = [_]linux.pollfd{.{ .fd = d.fd, .events = linux.POLL.IN, .revents = 0 }};
            sys.poll(&fds, 5 * s_ns) catch return;
            const fd: sys.fd_t = @intCast(sys.check(linux.accept4(d.fd, null, null, linux.SOCK.CLOEXEC)) catch return);
            defer sys.close(fd);
            _ = sys.check(linux.sendto(fd, words.ptr, words.len, linux.MSG.NOSIGNAL, null, 0)) catch {};
            fds[0].fd = over.fd;
            if (stay) sys.poll(&fds, 5 * s_ns) catch {};
        }
    };
    var over: zui.os.sync.Bell = try .open();
    defer over.close();
    const thread = try std.Thread.spawn(.{}, S.run, .{ &door, says, stays, &over });
    defer thread.join();
    defer over.ring();
    const start = sys.monoNs();
    const got = ask(testing.allocator, env);
    return .{ got, (sys.monoNs() - start) / std.time.ns_per_ms };
}

test "nobody there, one that says nothing, another version, and rubbish" {
    const hello = recorder.greeting;
    const ours = std.fmt.comptimePrint("{s}{d}\n", .{ hello, recorder.version });
    const newer = std.fmt.comptimePrint("{s}{d}\n", .{ hello, recorder.version + 1 });
    for ([_][]const u8{ "", ours, ours ++ "\x08\x00\x00\x00half", hello }) |says| {
        const got, const ms = try meet(says, true);
        try testing.expectEqual(Answer.none, got);
        try testing.expect(ms >= 240 and ms < 1000);
    }
    for ([_][]const u8{ newer ++ "\xff\xff\xff\xff", ours ++ "\xff\xff\xff\xff", ours ++ "\x08\x00\x00\x00half", "HTTP/1.1 400 Bad Request\r\n\r\n", hello ++ "99999999999\n", hello ++ "123456789012345\n", "" }) |says| {
        const got, const ms = try meet(says, false);
        try testing.expectEqual(Answer.none, got);
        try testing.expect(ms < 240);
    }
    const old, _ = try meet(hello ++ "0\nwhatever it said then", true);
    try testing.expectEqual(Answer.older, old);
    const all, _ = try meet(ours ++ "\x03\x00\x00\x00abc", true);
    defer testing.allocator.free(all.all);
    try testing.expectEqualStrings("abc", all.all);

    var r: recorder.Runtime = undefined;
    const env = try r.make();
    defer r.deinit();
    try testing.expectEqual(Answer.none, ask(testing.allocator, env));
    // One that crashed has left its place behind.
    (try recorder.Door.open(env)).close();
    try testing.expectEqual(Answer.none, ask(testing.allocator, env));
}

test "a real recorder and a real window's reader, one after the other: each second once" {
    var r: recorder.Runtime = undefined;
    const env = try r.make();
    defer r.deinit();
    const options: read.Options = .{ .proc = "/nowhere", .sys = "/nowhere", .folders = .{ .dirs = &.{} }, .gpu = false, .net = false, .in_memory = &.{} };
    const S = struct {
        fn record(o: read.Options, door: *const recorder.Door, stop: zui.os.sync.Bell) void {
            recorder.run(testing.allocator, o, door, stop) catch {};
        }
    };
    const door: recorder.Door = try .open(env);
    defer door.close();
    var stop: zui.os.sync.Bell = try .open();
    defer stop.close();
    const thread = try std.Thread.spawn(.{}, S.record, .{ options, &door, stop });
    defer thread.join();
    defer stop.ring();
    // The window opens in the middle of a second.
    sys.sleepNs(s_ns * 5 / 2);
    const from = recorder.Beat.clock();
    var w: read.Worker = try .init(testing.allocator, options);
    defer w.deinit();
    w.env = env;
    try w.start();
    var m: ?model.Model = null;
    defer if (m) |*x| x.deinit();
    while (recorder.Beat.clock() < from + s_ns * 27 / 10) : (sys.sleepNs(5 * std.time.ns_per_ms)) {
        if (!w.ready.take()) continue;
        w.mutex.lock();
        defer w.mutex.unlock();
        if (w.past) |p| {
            w.past = null;
            m = p;
            // Two whole seconds had been recorded; the window's look stands for the second one.
            try testing.expectEqual(2, p.now);
            try testing.expect(recorder.Beat.clock() - from < 200 * std.time.ns_per_ms);
        }
        if (w.waits) {
            w.waits = false;
            try testing.expectEqual(0, w.front.missed);
            try m.?.take(&w.front);
        }
    }
    // Seconds 3, 4 and 5 began half a second, and one and a half, and two and a half, after it opened.
    try testing.expectEqual(5, m.?.now);
    for ([_]model.Origin{ .recorded, .live, .live, .live, .live }, 1..) |o, t| try testing.expectEqual(o, m.?.origin(t));
    for (2..6) |t| try testing.expect(m.?.wall(t) - m.?.wall(t - 1) <= 2);
}
