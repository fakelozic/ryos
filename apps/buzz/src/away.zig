//! Work done away from the window's thread, for thumbs.zig and counts.zig: a few threads do what is
//! on screen now, in the order it was asked for. What no longer is on screen is forgotten.

const std = @import("std");
const zui = @import("zui");
const trash = @import("shared").trash;

const sys = zui.os.sys;
const sync = zui.os.sync;
const linux = std.os.linux;

/// `Hand` does the work; every thread has its own. It has
///   - `Job`, with a `key` that no other job has and the `path` it is about;
///   - `Got`, what comes of one, and `drop`, which frees one that nobody took;
///   - `hands`, how many threads there may be;
///   - `do`, which hands over what came of it with `Away.give`, and `rest`, called when there has
///     been nothing to do for `rest_after` ns.
pub fn Away(comptime Hand: type) type {
    return struct {
        const Self = @This();
        const Want = struct { job: Hand.Job, taken: bool };
        pub const Result = struct { key: u64, got: Hand.Got };

        gpa: std.mem.Allocator,
        /// Rings when there is something to `take`.
        done: sync.Bell,
        /// Rung once, never taken: everything is to end.
        quit: sync.Bell,
        /// Rung by the last thread to end.
        gone: sync.Bell,
        mutex: sync.Mutex = .{},
        /// Goes up when there is something new to look at; the threads sleep on it.
        news: u32 = 0,
        /// Holds the paths in `wanted`.
        words: std.heap.ArenaAllocator,
        wanted: std.ArrayList(Want) = .empty,
        busy: [Hand.hands]?u64 = @splat(null),
        results: std.ArrayList(Result) = .empty,
        threads: [Hand.hands]std.Thread = undefined,
        started: usize = 0,
        ended: usize = 0,
        /// What a new thread's `Hand` starts as.
        hand: Hand,

        pub fn open(gpa: std.mem.Allocator, hand: Hand) !*Self {
            const s = try gpa.create(Self);
            errdefer gpa.destroy(s);
            const done: sync.Bell = try .open();
            errdefer done.close();
            const quit: sync.Bell = try .open();
            errdefer quit.close();
            s.* = .{ .gpa = gpa, .done = done, .quit = quit, .gone = try .open(), .words = .init(gpa), .hand = hand };
            return s;
        }

        /// Ends the threads. One that a dead disk holds fast is left behind, and what it uses with
        /// it: closing the window must not wait for a disk.
        pub fn close(s: *Self) void {
            s.quit.ring();
            _ = @atomicRmw(u32, &s.news, .Add, 1, .release);
            _ = linux.futex_3arg(&s.news, .{ .cmd = .WAKE, .private = true }, Hand.hands);
            const until = sys.monoNs() + 500 * std.time.ns_per_ms;
            const all = while (true) {
                s.mutex.lock();
                const all = s.ended == s.started;
                s.mutex.unlock();
                const now = sys.monoNs();
                if (all or now >= until) break all;
                var fds = [1]linux.pollfd{.{ .fd = s.gone.fd, .events = linux.POLL.IN, .revents = 0 }};
                sys.poll(&fds, until - now) catch {};
            };
            for (s.threads[0..s.started]) |t| if (all) t.join() else t.detach();
            if (!all) return;
            for (s.results.items) |r| Hand.drop(r.got);
            s.results.deinit(s.gpa);
            s.wanted.deinit(s.gpa);
            s.words.deinit();
            for ([_]sync.Bell{ s.done, s.quit, s.gone }) |b| b.close();
            s.gpa.destroy(s);
        }

        /// What is wanted now, instead of what was. Work already begun goes on.
        pub fn want(s: *Self, jobs: []const Hand.Job) !void {
            var new: usize = 0;
            {
                s.mutex.lock();
                defer s.mutex.unlock();
                s.wanted.clearRetainingCapacity();
                _ = s.words.reset(.retain_capacity);
                try s.wanted.ensureTotalCapacity(s.gpa, jobs.len);
                for (jobs) |job| {
                    var mine = job;
                    mine.path = try s.words.allocator().dupeSentinel(u8, job.path, 0);
                    const taken = s.onItsWay(job.key);
                    s.wanted.appendAssumeCapacity(.{ .job = mine, .taken = taken });
                    new += @intFromBool(!taken);
                }
                if (new == 0) return;
                while (s.started < Hand.hands and s.started < s.busyCount() + new) {
                    s.threads[s.started] = try std.Thread.spawn(.{ .stack_size = 8 << 20 }, work, .{ s, s.started });
                    s.started += 1;
                }
            }
            _ = @atomicRmw(u32, &s.news, .Add, 1, .release);
            _ = linux.futex_3arg(&s.news, .{ .cmd = .WAKE, .private = true }, @intCast(@min(new, Hand.hands)));
        }

        fn busyCount(s: *const Self) usize {
            var n: usize = 0;
            for (s.busy) |b| n += @intFromBool(b != null);
            return n;
        }

        fn onItsWay(s: *const Self, key: u64) bool {
            for (s.busy) |b| if (b == key) return true;
            for (s.results.items) |r| if (r.key == key) return true;
            return false;
        }

        /// Whether this is still wanted: a long job looks now and then, and gives up when it isn't.
        pub fn wants(s: *Self, key: u64) bool {
            if (s.ending()) return false;
            s.mutex.lock();
            defer s.mutex.unlock();
            for (s.wanted.items) |w| if (w.job.key == key) return true;
            // Wanted again from now on, it is begun anew.
            for (&s.busy) |*b| if (b.* == key) {
                b.* = null;
            };
            return false;
        }

        fn ending(s: *const Self) bool {
            var fds = [1]linux.pollfd{.{ .fd = s.quit.fd, .events = linux.POLL.IN, .revents = 0 }};
            sys.poll(&fds, 0) catch {};
            return fds[0].revents != 0;
        }

        /// Hands over what came of a job.
        pub fn give(s: *Self, key: u64, got: Hand.Got) void {
            {
                s.mutex.lock();
                defer s.mutex.unlock();
                s.results.append(s.gpa, .{ .key = key, .got = got }) catch return Hand.drop(got);
            }
            s.done.ring();
        }

        /// What has come since the last time, for the window. `into` is swapped for it.
        pub fn take(s: *Self, into: *std.ArrayList(Result)) void {
            into.clearRetainingCapacity();
            _ = s.done.take();
            s.mutex.lock();
            defer s.mutex.unlock();
            std.mem.swap(std.ArrayList(Result), into, &s.results);
        }

        /// The first job nobody has taken, its path copied into `path`.
        fn next(s: *Self, n: usize, path: *[4096]u8) ?Hand.Job {
            s.mutex.lock();
            defer s.mutex.unlock();
            s.busy[n] = null;
            for (s.wanted.items) |*w| {
                if (w.taken) continue;
                w.taken = true;
                if (w.job.path.len >= path.len) continue;
                s.busy[n] = w.job.key;
                var job = w.job;
                @memcpy(path[0..job.path.len], job.path);
                path[job.path.len] = 0;
                job.path = path[0..job.path.len :0];
                return job;
            }
            return null;
        }

        fn work(s: *Self, n: usize) void {
            var hand = s.hand;
            var path: [4096]u8 = undefined;
            var resting = true;
            while (true) {
                const seen = @atomicLoad(u32, &s.news, .acquire);
                if (s.ending()) break;
                if (s.next(n, &path)) |job| {
                    hand.do(s, job);
                    resting = false;
                    continue;
                }
                var time: linux.timespec = .{ .sec = Hand.rest_after / std.time.ns_per_s, .nsec = Hand.rest_after % std.time.ns_per_s };
                const rc = linux.futex_4arg(&s.news, .{ .cmd = .WAIT, .private = true }, seen, if (resting) null else &time);
                if (linux.errno(rc) == .TIMEDOUT) {
                    hand.rest();
                    resting = true;
                }
            }
            hand.rest();
            s.mutex.lock();
            defer s.mutex.unlock();
            s.ended += 1;
            s.gone.ring();
        }
    };
}

/// Whether `path` is on a network or a FUSE filesystem, or a link in it leads to one. Goes by the
/// list of mounts, and asks only filesystems that are near: a question to one whose server has gone
/// may never be answered. When it can't tell, the answer is yes.
pub fn far(path: []const u8) bool {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    return leadsFar(arena.allocator(), mounts(arena.allocator()) orelse return true, path) catch true;
}

pub fn mounts(arena: std.mem.Allocator) ?[]const u8 {
    return trash.readWhole(arena, "/proc/self/mountinfo");
}

/// `far` with the list of `mounts`, for many paths in a row.
pub fn leadsFar(arena: std.mem.Allocator, list: []const u8, path: []const u8) !bool {
    var real: std.ArrayList(u8) = .empty;
    var rest = path;
    var links: usize = 0;
    while (true) {
        rest = std.mem.trimStart(u8, rest, "/");
        if (rest.len == 0) return false;
        const name = std.mem.sliceTo(rest, '/');
        rest = rest[name.len..];
        if (std.mem.eql(u8, name, ".")) continue;
        if (std.mem.eql(u8, name, "..")) {
            real.items.len = std.mem.findScalarLast(u8, real.items, '/') orelse 0;
            continue;
        }
        const before = real.items.len;
        try real.print(arena, "/{s}", .{name});
        if (farIn(list, real.items)) return true;
        var buf: [4096]u8 = undefined;
        const n = sys.check(linux.readlink(try arena.dupeSentinel(u8, real.items, 0), &buf, buf.len)) catch continue;
        links += 1;
        if (n == 0 or links > 40) return true;
        rest = try std.mem.concat(arena, u8, &.{ buf[0..n], rest });
        real.items.len = if (buf[0] == '/') 0 else before;
    }
}

const far_kinds = [_][]const u8{ "nfs", "nfs4", "cifs", "smb3", "smbfs", "ncpfs", "9p", "afs", "ceph", "glusterfs", "lustre", "coda", "davfs", "autofs" };

fn farIn(mountinfo: []const u8, path: []const u8) bool {
    var longest: usize = 0;
    var is_far = false;
    var lines = std.mem.tokenizeScalar(u8, mountinfo, '\n');
    while (lines.next()) |line| {
        // id parent major:minor root mountpoint options … - type source options
        const halves = std.mem.cut(u8, line, " - ") orelse continue;
        var front = std.mem.tokenizeScalar(u8, halves[0], ' ');
        for (0..4) |_| _ = front.next();
        const len = within(front.next() orelse continue, path) orelse continue;
        // The last one mounted on a place hides the others.
        if (len < longest) continue;
        longest = len;
        const kind = std.mem.sliceTo(halves[1], ' ');
        is_far = std.mem.startsWith(u8, kind, "fuse") and !std.mem.eql(u8, kind, "fusectl") or for (far_kinds) |k| {
            if (std.mem.eql(u8, kind, k)) break true;
        } else false;
    }
    return is_far;
}

/// The length of the mount point `at` (its spaces written \040) when `path` is on it.
fn within(at: []const u8, path: []const u8) ?usize {
    var i: usize = 0;
    var n: usize = 0;
    while (i < at.len) : (n += 1) {
        var c = at[i];
        i += 1;
        if (c == '\\' and i + 3 <= at.len) {
            c = std.fmt.parseUnsigned(u8, at[i..][0..3], 8) catch return null;
            i += 3;
        }
        if (n >= path.len or path[n] != c) return null;
    }
    return if (n == path.len or n == 1 or path[n] == '/') n else null;
}

test "which mounts are far" {
    const list =
        \\22 1 0:20 / / rw,relatime shared:1 - btrfs /dev/nvme0n1p3 rw
        \\23 22 0:21 / /proc rw - proc proc rw
        \\40 22 0:50 / /mnt/my\040nas rw shared:9 - nfs4 nas:/x rw
        \\41 40 8:1 / /mnt/my\040nas/usb rw - ext4 /dev/sda1 rw
        \\42 22 0:60 / /home/me/cloud rw - fuse.rclone r: rw
        \\43 22 0:61 / /mnt/twice rw - cifs //a/b rw
        \\44 22 8:2 / /mnt/twice rw - xfs /dev/sdb rw
        \\nonsense
    ;
    for ([_][]const u8{ "/mnt/my nas", "/mnt/my nas/a.png", "/home/me/cloud/x" }) |p| try std.testing.expect(farIn(list, p));
    for ([_][]const u8{ "/", "/home/me", "/home/me/cloudy", "/mnt/my nas/usb/a", "/mnt/my nas2", "/mnt/twice/a", "/mnt/my" }) |p| try std.testing.expect(!farIn(list, p));
    try std.testing.expect(!farIn("", "/a"));
    try std.testing.expect(!far("/usr"));
}

test "a link into a far mount is far" {
    var home: @import("data_tests.zig").Home = try .init();
    defer home.deinit();
    const a = home.arena.allocator();
    for ([_][]const u8{ "nas/x", "near/file" }) |f| _ = try home.file(f, "", 1);
    const links = [_][2][]const u8{
        .{ "whole", try home.at("nas") }, .{ "near/one", "../nas/x" }, .{ "chain", "near/../whole" }, .{ "loop", "loop" },
        .{ "good", "near" },              .{ "gone", "nothing" },
    };
    for (links) |l| _ = try sys.check(linux.symlinkat(try a.dupeSentinel(u8, l[1], 0), linux.AT.FDCWD, try home.at(l[0])));
    const list = try a.print("1 0 0:1 / / rw - btrfs x rw\n2 1 0:2 / {s} rw - nfs4 y rw\n", .{try home.at("nas")});
    for ([_][]const u8{ "nas", "nas/x", "whole", "whole/x", "near/one", "chain/deep/er", "loop", "nas/../near" }) |p| try std.testing.expect(try leadsFar(a, list, try home.at(p)));
    for ([_][]const u8{ "", "near/file", "good/file", "good/../near/.", "gone", "gone/x" }) |p| try std.testing.expect(!try leadsFar(a, list, try home.at(p)));
}

/// For the tests: squares numbers, some of them slowly.
const Squares = struct {
    pub const Job = struct { key: u64, path: [:0]const u8 };
    pub const Got = usize;
    pub const hands = 2;
    pub const rest_after = 30 * std.time.ns_per_ms;
    gate: ?*std.atomic.Value(bool) = null,
    rests: ?*std.atomic.Value(u32) = null,

    pub fn do(q: *Squares, s: *Away(Squares), job: Job) void {
        if (job.path.len == 13) while (!q.gate.?.load(.acquire)) {
            if (!s.wants(job.key)) return;
            sys.sleepNs(std.time.ns_per_ms);
        };
        s.give(job.key, job.path.len * job.path.len);
    }
    pub fn rest(q: *Squares) void {
        if (q.rests) |r| _ = r.fetchAdd(1, .monotonic);
    }
    pub fn drop(_: usize) void {}
};

fn waitFor(bell: sync.Bell) !void {
    var fds = [1]linux.pollfd{.{ .fd = bell.fd, .events = linux.POLL.IN, .revents = 0 }};
    try sys.poll(&fds, 10 * std.time.ns_per_s);
    if (fds[0].revents == 0) return error.TooSlow;
}

test "a slow job holds up only its own thread, and ends when it isn't wanted" {
    const gpa = std.testing.allocator;
    var gate: std.atomic.Value(bool) = .init(false);
    var rests: std.atomic.Value(u32) = .init(0);
    const s: *Away(Squares) = try .open(gpa, .{ .gate = &gate, .rests = &rests });
    defer s.close();
    var got: std.ArrayList(Away(Squares).Result) = .empty;
    defer got.deinit(gpa);
    const slow: Squares.Job = .{ .key = 1, .path = "/thirteen/abc" };
    try s.want(&.{ slow, .{ .key = 2, .path = "/ab" }, .{ .key = 3, .path = "/abcd" } });
    var sum: usize = 0;
    while (sum < 9 + 25) {
        try waitFor(s.done);
        s.take(&got);
        for (got.items) |r| sum += r.got;
    }
    try std.testing.expectEqual(34, sum);
    // Asked again while it is being done, it isn't done twice.
    try s.want(&.{slow});
    gate.store(true, .release);
    try waitFor(s.done);
    // Nor while what came of it waits to be taken.
    try s.want(&.{slow});
    sys.sleepNs(20 * std.time.ns_per_ms);
    s.take(&got);
    try std.testing.expectEqual(1, got.items.len);
    try std.testing.expectEqual(169, got.items[0].got);
    // Each thread rests once, then sleeps for good.
    sys.sleepNs(150 * std.time.ns_per_ms);
    const before = rests.load(.monotonic);
    try std.testing.expect(before >= 1 and before <= 2);
    sys.sleepNs(100 * std.time.ns_per_ms);
    try std.testing.expectEqual(before, rests.load(.monotonic));
    // One that isn't wanted any more gives nothing.
    gate.store(false, .release);
    try s.want(&.{slow});
    sys.sleepNs(10 * std.time.ns_per_ms);
    try s.want(&.{});
    sys.sleepNs(20 * std.time.ns_per_ms);
    s.take(&got);
    try std.testing.expectEqual(0, got.items.len);
    // Given up, but its thread not back yet: wanted again, it is no longer on its way.
    s.busy[0] = 7;
    try std.testing.expect(s.onItsWay(7) and !s.wants(7) and !s.onItsWay(7));
}
