//! "Keep recording when closed": Watchtower started without a window, by the person's own systemd
//! (`keeping.zig`). It reads what a window would, once a second, and keeps the last hour of it in
//! memory: the whole PC, each thread of its processor, and each app's processor and memory. It never writes a file. A window that
//! opens asks it for all of it (`past.zig`).
//!
//! It takes as little as it can: `Log` is made once, and nothing in it grows.

const std = @import("std");
const zui = @import("zui");
const model = @import("model.zig");
const read = @import("read.zig");
const wire = @import("wire.zig");
const sys = zui.os.sys;
const linux = std.os.linux;

/// The word that makes `watchtower` this and not a window.
pub const word = "--recorder";
/// One more whenever what is sent is laid out or worked out in another way.
pub const version = 2;
/// Before the version, which a line's end follows.
pub const greeting = "watchtower recorder ";
/// Seconds kept.
pub const hour = 3600;

/// Counts whole seconds, on the clock that goes on while the PC sleeps. The recorder and the window
/// count in the same way, so the one goes on where the other ended.
pub const Beat = struct {
    /// When the last second was, or should have been: one that came late doesn't push the others back.
    last: u64,

    /// The next second is at `now`. Gives back how many went by before it that nobody saw.
    pub fn step(b: *Beat, now: u64) u32 {
        const gone = (now -| b.last) / std.time.ns_per_s;
        b.last = if (gone > 1) now else b.last + std.time.ns_per_s;
        return std.math.lossyCast(u32, gone -| 1);
    }

    pub fn clock() u64 {
        var t: linux.timespec = undefined;
        _ = linux.clock_gettime(.BOOTTIME, &t);
        return @as(u64, @intCast(t.sec)) * std.time.ns_per_s + @as(u64, @intCast(t.nsec));
    }
};

/// An app as it is sent.
pub const Named = struct { id: u64, kind: read.Kind, name: []const u8, icon: []const u8 };
/// What an app used in a second; `name` is its place in `Head.names`.
pub const Use = struct { name: u8, cpu: f16, mem: f16 };
pub const Second = struct {
    /// So many before it nobody saw.
    missed: u32,
    /// Wall clock, seconds.
    wall: i64,
    facts: [model.Fact.count]f16,
    /// Percent of each thread of the processor, as `read.Sample.cores`.
    cores: []const u8,
    apps: []const Use,
};
/// Comes first; the seconds follow until the end, the oldest first.
pub const Head = struct {
    /// `Beat.last` of the newest second.
    at: u64,
    names: []const Named,
};
pub const most_names = 256;
/// More threads than any PC has, and as many as are read.
pub const most_cores = 1024;

/// The last hour.
pub const Log = struct {
    names: [most_names]Name = undefined,
    named: usize = 0,
    blocks: [most_blocks]Block = @splat(.{}),
    /// The bytes of the blocks. Linux gives the memory only when something is written there.
    room: *[most_blocks][block_size]u8,
    /// The number of the newest second; the first is 1. Those nobody saw are counted too.
    now: u64 = 0,

    const block_size = 4096;
    /// Enough for an hour with a hundred apps at a time and 64 threads. With more it is less than an hour.
    const most_blocks = 640;
    /// So many apps at a time have a place of their own; the last one is for all others.
    const others = most_names - 1;
    comptime {
        const second = 4 + 8 + 2 * model.Fact.count + 4 + 64 + 4 + 5 * 100;
        std.debug.assert(hour / (block_size / second) < most_blocks and longest_second <= block_size);
    }
    const longest_second = 4 + 8 + 2 * model.Fact.count + 4 + most_cores + 4 + 5 * most_names;

    /// Some seconds, one after another. One without bytes is free.
    const Block = struct { first: u64 = 0, last: u64 = 0, len: usize = 0 };
    const Name = struct {
        id: u64,
        kind: read.Kind,
        /// The last second it was there.
        seen: u64,
        name_len: u8,
        icon_len: u8,
        name: [120]u8,
        icon: [255]u8,

        fn set(n: *Name, name: []const u8) void {
            // Not in the middle of a letter.
            var len = @min(name.len, n.name.len);
            while (len < name.len and len > 0 and name[len] & 0xc0 == 0x80) len -= 1;
            n.name_len = @intCast(len);
            @memcpy(n.name[0..len], name[0..len]);
        }
    };

    pub fn init() error{OutOfMemory}!Log {
        const room = std.heap.page_allocator.rawAlloc(most_blocks * block_size, .fromByteUnits(block_size), @returnAddress()) orelse return error.OutOfMemory;
        return .{ .room = @ptrCast(room) };
    }
    pub fn deinit(l: *Log) void {
        std.heap.page_allocator.rawFree(@as([*]u8, @ptrCast(l.room))[0 .. most_blocks * block_size], .fromByteUnits(block_size), @returnAddress());
    }

    /// Writes one more second down, after `missed` that nobody saw.
    pub fn add(l: *Log, s: *const read.Sample, missed: u32) void {
        l.now += @as(u64, missed) + 1;
        for (&l.blocks) |*b| if (b.len > 0 and b.last + hour <= l.now) {
            b.len = 0;
        };
        var uses: [most_names]Use = undefined;
        var list: std.ArrayList(Use) = .initBuffer(&uses);
        var more: ?[2]f32 = null;
        for (s.apps) |*a| {
            // What is in the memory that is no app's isn't told in parts.
            if (a.of != 0) continue;
            const cpu = a.v[@backingInt(model.Part.cpu)];
            const mem = a.v[@backingInt(model.Part.mem)];
            if (l.place(a)) |i| {
                list.appendAssumeCapacity(.{ .name = i, .cpu = model.half(cpu), .mem = model.half(mem) });
            } else {
                const so_far = more orelse .{ 0, 0 };
                more = .{ so_far[0] + cpu, so_far[1] + mem };
            }
        }
        if (more) |m| {
            const n = &l.names[others];
            n.id = read.app_bit | 5;
            n.kind = .app;
            n.icon_len = 0;
            n.set("Other apps");
            l.named = most_names;
            n.seen = l.now;
            list.appendAssumeCapacity(.{ .name = others, .cpu = model.half(m[0]), .mem = model.half(m[1]) });
        }
        var second: Second = .{ .missed = missed, .wall = s.wall, .facts = undefined, .cores = s.cores[0..@min(s.cores.len, most_cores)], .apps = list.items };
        for (&second.facts, s.facts) |*to, v| to.* = model.half(v);
        var buf: [longest_second]u8 = undefined;
        var out: std.ArrayList(u8) = .initBuffer(&buf);
        wire.put(&out, .failing, second) catch unreachable; // it fits
        const i = l.blockFor(out.items.len);
        const b = &l.blocks[i];
        @memcpy(l.room[i][b.len..][0..out.items.len], out.items);
        if (b.len == 0) b.first = l.now;
        b.last = l.now;
        b.len += out.items.len;
    }

    /// The place of an app's name, or null when all are taken by those of the last hour.
    fn place(l: *Log, a: *const read.App) ?u8 {
        const used = @min(l.named, others);
        const i = for (l.names[0..used], 0..) |*n, i| {
            if (n.id == a.id) break i;
        } else blk: {
            const oldest = l.first();
            const free = if (used < others) used else for (l.names[0..others], 0..) |*n, i| {
                if (n.seen < oldest) break i;
            } else return null;
            l.named = @max(l.named, free + 1);
            const n = &l.names[free];
            n.id = a.id;
            n.kind = a.kind;
            // Half a path is none.
            n.icon_len = if (a.icon.len <= n.icon.len) @intCast(a.icon.len) else 0;
            @memcpy(n.icon[0..n.icon_len], a.icon[0..n.icon_len]);
            break :blk free;
        };
        // It may have got a shorter one.
        l.names[i].set(a.name);
        l.names[i].seen = l.now;
        return @intCast(i);
    }

    /// The oldest second there is, or the newest when there is none.
    fn first(l: *const Log) u64 {
        var out = l.now;
        for (&l.blocks) |*b| if (b.len > 0) {
            out = @min(out, b.first);
        };
        return out;
    }

    /// The block with room for so many bytes more: the newest, a free one, or the oldest one.
    fn blockFor(l: *Log, len: usize) usize {
        var free: ?usize = null;
        var newest: ?usize = null;
        var old: usize = 0;
        for (&l.blocks, 0..) |*b, i| {
            if (b.len == 0) {
                // The first free one: those never used take no memory.
                if (free == null) free = i;
                continue;
            }
            if (newest == null or b.last > l.blocks[newest.?].last) newest = i;
            if (l.blocks[old].len == 0 or b.last < l.blocks[old].last) old = i;
        }
        if (newest) |i| if (l.blocks[i].len + len <= block_size) return i;
        const i = free orelse old;
        l.blocks[i].len = 0;
        return i;
    }

    /// The next block after second `t`.
    fn after(l: *const Log, t: u64) ?usize {
        var best: ?usize = null;
        for (&l.blocks, 0..) |*b, i| {
            if (b.len > 0 and b.first > t and (best == null or b.first < l.blocks[best.?].first)) best = i;
        }
        return best;
    }

    /// Everything, for a window: the greeting, how many bytes follow, a `Head` and each `Second`. `at`
    /// is the newest one's `Beat.last`.
    pub fn send(l: *const Log, fd: sys.fd_t, at: u64, a: std.mem.Allocator, until: u64) !void {
        var names: [most_names]Named = undefined;
        for (names[0..l.named], l.names[0..l.named]) |*to, *n| to.* = .{ .id = n.id, .kind = n.kind, .name = n.name[0..n.name_len], .icon = n.icon[0..n.icon_len] };
        var head: std.ArrayList(u8) = .empty;
        defer head.deinit(a);
        try head.appendSlice(a, std.fmt.comptimePrint("{s}{d}\n", .{ greeting, version }));
        const len_at = head.items.len;
        try wire.put(&head, a, @as(u32, 0));
        try wire.put(&head, a, Head{ .at = at, .names = names[0..l.named] });
        var len = head.items.len - len_at - 4;
        for (&l.blocks) |*b| len += b.len;
        std.mem.writeInt(u32, head.items[len_at..][0..4], @intCast(len), .little);
        try sendAll(fd, head.items, until);
        var t: u64 = 0;
        while (l.after(t)) |i| : (t = l.blocks[i].last) try sendAll(fd, l.room[i][0..l.blocks[i].len], until);
    }
};

fn sendAll(fd: sys.fd_t, bytes: []const u8, until: u64) !void {
    var left = bytes;
    while (left.len > 0) {
        // Without the signal that ends a program whose listener has gone.
        const n = sys.check(linux.sendto(fd, left.ptr, left.len, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, null, 0)) catch |e| switch (e) {
            error.WouldBlock => {
                const now = sys.monoNs();
                if (now >= until) return error.TooSlow;
                var fds = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.OUT, .revents = 0 }};
                try sys.poll(&fds, until - now);
                continue;
            },
            error.Interrupted => continue,
            else => return e,
        };
        left = left[n..];
    }
}

/// Whether the other end of a socket is the same person's.
pub fn ours(fd: sys.fd_t) bool {
    const Who = extern struct { pid: i32, uid: u32, gid: u32 };
    var who: Who = undefined;
    var len: linux.socklen_t = @sizeOf(Who);
    _ = sys.check(linux.getsockopt(fd, linux.SOL.SOCKET, linux.SO.PEERCRED, std.mem.asBytes(&who), &len)) catch return false;
    return len == @sizeOf(Who) and who.uid == linux.getuid();
}

/// The folder of the socket, in the person's own folder that is only in memory.
fn folder(env: sys.Environ) !sys.Path {
    return sys.Path.join(&.{ env.folder("XDG_RUNTIME_DIR") orelse return error.NoRuntimeFolder, "watchtower" });
}
pub fn address(env: sys.Environ) !linux.sockaddr.un {
    return sys.unixAddressIn((try folder(env)).slice(), "recorder");
}

/// Where windows ask.
pub const Door = struct {
    fd: sys.fd_t,
    /// The folder, locked for as long as this one lives: there is only one recorder.
    lock: sys.fd_t,

    pub fn open(env: sys.Environ) !Door {
        const dir = try folder(env);
        try sys.makePath(dir.slice(), 0o700);
        const lock = try sys.open(dir.z(), .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
        errdefer sys.close(lock);
        if (!try sys.tryLock(lock)) return error.Taken;
        const at = try address(env);
        // One that crashed leaves it behind.
        try sys.removeIfThere(@ptrCast(&at.path));
        const fd: sys.fd_t = @intCast(try sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0)));
        errdefer sys.close(fd);
        _ = try sys.check(linux.bind(fd, @ptrCast(&at), @sizeOf(linux.sockaddr.un)));
        _ = try sys.check(linux.chmod(@ptrCast(&at.path), 0o600));
        _ = try sys.check(linux.listen(fd, 4));
        return .{ .fd = fd, .lock = lock };
    }
    pub fn close(d: *const Door) void {
        sys.close(d.fd);
        sys.close(d.lock);
    }

    /// Tells the one that knocked, if it is ours. One that doesn't listen is left soon: the next second
    /// has to be read.
    fn answer(d: *const Door, l: *const Log, at: u64, gpa: std.mem.Allocator) void {
        const fd: sys.fd_t = @intCast(sys.check(linux.accept4(d.fd, null, null, linux.SOCK.CLOEXEC)) catch return);
        defer sys.close(fd);
        if (ours(fd)) l.send(fd, at, gpa, sys.monoNs() + 300 * std.time.ns_per_ms) catch {};
    }
};

/// The whole life of a recorder. Gives back its exit code. It says nothing while all is well: what a
/// service says is written to the disk.
pub fn main(gpa: std.mem.Allocator, env: sys.Environ) u8 {
    const door = Door.open(env) catch |e| {
        if (e == error.Taken) return 0;
        std.debug.print("The recorder can't start: {s}\n", .{sys.describe(e)});
        return 1;
    };
    defer door.close();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const folders = @import("names.zig").Folders.fromEnv(arena.allocator(), env) catch return 1;
    run(gpa, .{ .folders = folders, .small = true }, &door, null) catch return 1;
    return 0;
}

/// Records until `stop` rings.
pub fn run(gpa: std.mem.Allocator, options: read.Options, door: *const Door, stop: ?zui.os.sync.Bell) !void {
    var sampler: read.Sampler = try .init(gpa, options);
    defer sampler.deinit();
    var log: Log = try .init();
    defer log.deinit();
    var out: read.Sample = .{ .arena = .init(gpa) };
    defer out.arena.deinit();
    var beat: Beat = .{ .last = 0 };
    var next = sys.monoNs();
    while (true) {
        const now = sys.monoNs();
        if (now < next) {
            var fds = [_]linux.pollfd{ .{ .fd = door.fd, .events = linux.POLL.IN, .revents = 0 }, .{ .fd = if (stop) |s| s.fd else -1, .events = linux.POLL.IN, .revents = 0 } };
            sys.poll(&fds, next - now) catch {};
            if (fds[1].revents != 0) return;
            if (fds[0].revents != 0) door.answer(&log, beat.last, gpa);
            continue;
        }
        const time = Beat.clock();
        // One that can't be read whole is one that nobody saw.
        if (sampler.brief(&out, now)) |_| {
            // The first look only says what has been until now.
            if (beat.last == 0) beat.last = time else log.add(&out, beat.step(time));
        } else |_| {}
        next += std.time.ns_per_s;
        // After a sleep of the PC, go on from now.
        if (next <= sys.monoNs()) next = now + std.time.ns_per_s;
    }
}

const testing = std.testing;

/// For tests and made-up pictures: what a window gets of `l`, the caller's.
pub fn tell(l: *const Log, at: u64, a: std.mem.Allocator) ![]u8 {
    const ends = try sys.socketPair();
    defer sys.close(ends[1]);
    try sys.setNonblocking(ends[1], true);
    const until = sys.monoNs() + 5 * std.time.ns_per_s;
    const S = struct {
        fn send(log: *const Log, fd: sys.fd_t, when: u64, gpa: std.mem.Allocator, end: u64) void {
            defer sys.close(fd);
            log.send(fd, when, gpa, end) catch {};
        }
    };
    const thread = try std.Thread.spawn(.{}, S.send, .{ l, ends[0], at, a, until });
    defer thread.join();
    return switch (try @import("past.zig").hear(a, ends[1], until)) {
        .all => |b| b,
        else => error.NotToldAll,
    };
}

/// Makes the seconds of a made-up PC.
pub const Tape = struct {
    log: Log,
    sample: read.Sample,
    apps: [400]read.App = undefined,
    words: [200][24]u8 = undefined,
    /// The last thread is off.
    cores: [3]u8 = .{ 0, 50, model.unknown },
    at: u64 = 1000 * std.time.ns_per_s,

    pub fn init() !Tape {
        return .{ .log = try .init(), .sample = .{ .arena = undefined, .wall = 1_800_000_000 } };
    }
    pub fn deinit(t: *Tape) void {
        t.log.deinit();
    }
    pub fn app(t: *Tape, i: usize, name: []const u8, cpu: f32, mem: f32) void {
        t.apps[i] = .{ .id = read.app_bit | std.hash.Wyhash.hash(0, name), .name = name, .icon = "", .kind = .app, .v = @splat(0), .parts = 1 };
        t.apps[i].v[0] = cpu;
        t.apps[i].v[1] = mem;
    }
    /// One more second with the first `n` of `apps`, after `missed` that nobody saw.
    pub fn add(t: *Tape, n: usize, missed: u32) void {
        t.sample.wall += missed + 1;
        t.at += (@as(u64, missed) + 1) * std.time.ns_per_s;
        t.sample.apps = t.apps[0..n];
        t.sample.facts[0] = @floatFromInt(@mod(t.sample.wall, 100));
        t.cores[0] = @intCast(@mod(t.sample.wall, 100));
        t.sample.cores = &t.cores;
        t.log.add(&t.sample, missed);
    }
    /// What a window gets, the caller's.
    pub fn told(t: *Tape, a: std.mem.Allocator) ![]u8 {
        return tell(&t.log, t.at, a);
    }
};

const Told = struct {
    head: Head,
    seconds: []Second,

    fn of(t: *Tape, a: std.mem.Allocator) !Told {
        var r: wire.Reader = .{ .left = try t.told(a), .a = a };
        const head = try r.get(Head);
        var list: std.ArrayList(Second) = .empty;
        while (r.left.len > 0) try list.append(a, try r.get(Second));
        return .{ .head = head, .seconds = list.items };
    }
};

test "seconds are counted by the clock, whether they come late, not at all, or after a sleep" {
    const s = std.time.ns_per_s;
    const ms = std.time.ns_per_ms;
    var b: Beat = .{ .last = 100 * s };
    try testing.expectEqual(0, b.step(101 * s + 3 * ms));
    // Late, and the next one on time again.
    try testing.expectEqual(0, b.step(102 * s + 900 * ms));
    try testing.expectEqual(0, b.step(103 * s + 1 * ms));
    // A little early.
    try testing.expectEqual(0, b.step(104 * s - 2 * ms));
    try testing.expectEqual(104 * s, b.last);
    try testing.expectEqual(1, b.step(106 * s + 5 * ms));
    try testing.expectEqual(0, b.step(107 * s + 5 * ms));
    // Eight hours of sleep.
    try testing.expectEqual(8 * 3600 - 1, b.step((107 + 8 * 3600) * s + 6 * ms));
    try testing.expectEqual(0, b.step((108 + 8 * 3600) * s + 6 * ms));
    // A clock that went back is none, but nothing falls over.
    try testing.expectEqual(0, b.step(0));
}

test "the last hour stays and what is older goes, in the same room" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var t: Tape = try .init();
    defer t.deinit();
    var names: [30][8]u8 = undefined;
    for (&names, 0..) |*n, i| t.app(i, try std.fmt.bufPrint(n, "app {d}", .{i}), @floatFromInt(i), 0.5);
    var most: usize = 0;
    for (0..3 * hour) |i| {
        t.add(names.len, 0);
        var used: usize = 0;
        for (&t.log.blocks) |*b| used += @intFromBool(b.len > 0);
        if (i < 2 * hour) most = @max(most, used) else try testing.expect(used <= most);
    }
    // 221 bytes each: 18 in a block.
    try testing.expect(most <= hour / 18 + 2);
    const told: Told = try .of(&t, a);
    try testing.expectEqual(t.at, told.head.at);
    try testing.expectEqual(names.len, told.head.names.len);
    try testing.expect(told.seconds.len >= hour and told.seconds.len <= hour + 18);
    for (told.seconds, 0..) |s, i| {
        try testing.expectEqual(t.sample.wall - @as(i64, @intCast(told.seconds.len - 1 - i)), s.wall);
        try testing.expectEqual(@as(f16, @floatFromInt(@mod(s.wall, 100))), s.facts[0]);
        try testing.expect(std.math.isNan(s.facts[2]));
        try testing.expectEqualSlices(u8, &.{ @intCast(@mod(s.wall, 100)), 50, model.unknown }, s.cores);
        try testing.expectEqual(0, s.missed);
        try testing.expectEqual(names.len, s.apps.len);
    }
    for (told.seconds[7].apps) |u| {
        try testing.expectEqualStrings(names[u.name][0..if (u.name < 10) 5 else 6], told.head.names[u.name].name);
        try testing.expectEqual(@as(f16, @floatFromInt(u.name)), u.cpu);
    }
}

test "after a long sleep only what is new is left, and a short one is a gap" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var t: Tape = try .init();
    defer t.deinit();
    t.app(0, "Notes", 1, 1);
    for (0..500) |_| t.add(1, 0);
    t.add(1, 600);
    for (0..9) |_| t.add(1, 0);
    var told: Told = try .of(&t, arena.allocator());
    try testing.expectEqual(510, told.seconds.len);
    try testing.expectEqual(600, told.seconds[500].missed);
    t.add(1, 8 * hour);
    told = try .of(&t, arena.allocator());
    // The block it is in may have some from before.
    try testing.expect(told.seconds.len < 80);
    try testing.expectEqual(8 * hour, told.seconds[told.seconds.len - 1].missed);
}

test "more apps than there are places: the others are one, and a place is free an hour after its app has gone" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var t: Tape = try .init();
    defer t.deinit();
    for (0..300) |i| t.app(i, try a.print("first {d}", .{i}), 0.25, 0.125);
    t.add(300, 0);
    var told: Told = try .of(&t, a);
    try testing.expectEqual(most_names, told.head.names.len);
    const others = &told.head.names[most_names - 1];
    try testing.expectEqualStrings("Other apps", others.name);
    const last = told.seconds[0].apps[most_names - 1];
    try testing.expectEqual(most_names - 1, last.name);
    try testing.expectEqual(45 * 0.25, last.cpu);
    try testing.expectEqual(45 * 0.125, last.mem);
    // A busy hour, each second with others. The room is used up before the hour is.
    for (0..2 * hour) |s| {
        for (0..200) |i| t.app(i, try std.fmt.bufPrint(t.words[i][0..], "{d} of {d}", .{ i, s / 600 }), 0.25, 0.125);
        t.add(200, 0);
    }
    told = try .of(&t, a);
    try testing.expect(told.seconds.len > 600);
    for (told.seconds) |s| {
        var sum: f32 = 0;
        for (s.apps) |u| sum += u.cpu;
        try testing.expectEqual(200 * 0.25, sum);
    }
    // Quiet again. Once an hour has gone by, a new one has a place of its own.
    for (0..2 * hour + 100) |_| {
        t.app(0, "Notes", 1, 1);
        t.add(1, 0);
    }
    told = try .of(&t, a);
    for (told.seconds) |s| try testing.expectEqualStrings("Notes", told.head.names[s.apps[0].name].name);
}

test "long and odd names, an icon with too long a path, and parts of the memory" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var t: Tape = try .init();
    defer t.deinit();
    const e: [200][2]u8 = @splat("é".*);
    const es: []const u8 = @ptrCast(&e);
    const slashes: [256]u8 = @splat('/');
    t.app(0, try std.mem.concat(a, u8, &.{ "a", es }), 1, 1);
    t.app(1, "", 2, 1);
    t.app(2, "\xff\xfe\n\x00", 3, 1);
    t.app(3, &@as([5000]u8, @splat('x')), 4, 1);
    t.app(4, "Part", 0, 1);
    t.apps[4].of = t.apps[0].id;
    t.apps[1].icon = &slashes;
    t.apps[2].icon = slashes[1..];
    t.add(5, 0);
    const told: Told = try .of(&t, a);
    const n = told.head.names;
    try testing.expectEqual(4, n.len);
    // 120 bytes would be half a letter more.
    try testing.expectEqual(119, n[0].name.len);
    try testing.expectEqualStrings(es[0..118], n[0].name[1..]);
    try testing.expectEqualStrings("", n[1].name);
    try testing.expectEqualStrings("", n[1].icon);
    try testing.expectEqualStrings("\xff\xfe\n\x00", n[2].name);
    try testing.expectEqual(255, n[2].icon.len);
    try testing.expectEqual(120, n[3].name.len);
    try testing.expectEqual(t.apps[3].id, n[3].id);
}

/// A runtime folder of its own, and the environment that names it.
pub const Runtime = struct {
    root: sys.Path,
    line: [200:0]u8 = @splat(0),
    list: [1:null]?[*:0]const u8 = .{null},

    pub fn make(r: *Runtime) !sys.Environ {
        // Not beside the build: a socket's path may only have 107 bytes.
        var buf: [40]u8 = undefined;
        r.* = .{ .root = try .from(try std.fmt.bufPrint(&buf, "/tmp/watchtower-test-{d}", .{linux.getpid()})) };
        try zui.os.private_file.testing_dir.removeTree(r.root.slice());
        try sys.makePath(r.root.slice(), 0o700);
        _ = try std.fmt.bufPrint(&r.line, "XDG_RUNTIME_DIR={s}", .{r.root.slice()});
        r.list[0] = &r.line;
        return .{ .block = &r.list };
    }
    pub fn deinit(r: *const Runtime) void {
        zui.os.private_file.testing_dir.removeTree(r.root.slice()) catch {};
    }
};

test "one recorder at a time, only the person's own, and one that crashed is no hindrance" {
    var r: Runtime = undefined;
    const env = try r.make();
    defer r.deinit();
    const door: Door = try .open(env);
    try testing.expectError(error.Taken, Door.open(env));
    try testing.expectEqual(0, main(testing.allocator, env));
    const at = try address(env);
    const file = (try sys.stat(@ptrCast(&at.path), true));
    try testing.expectEqual(0o600, file.mode & 0o777);
    const dir = try folder(env);
    try testing.expectEqual(0o700, (try sys.stat(dir.z(), true)).mode & 0o777);
    // It leaves its socket behind.
    door.close();
    try testing.expect((sys.stat(@ptrCast(&at.path), true) catch null) != null);
    const again: Door = try .open(env);
    again.close();
    // Without a folder in memory there is nowhere to be asked.
    const none = [_:null]?[*:0]const u8{};
    try testing.expectError(error.NoRuntimeFolder, Door.open(.{ .block = &none }));
}
