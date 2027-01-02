//! What Linux only shows to the administrator: which files and connections other users' processes
//! have, what they do with the disk, and the processor's power use. Watchtower starts itself a
//! second time for it, with `pkexec`: the desktop asks for the password, Watchtower never sees it.
//!
//! That second one has no window and only reads. Before it reads anything it gives up being root
//! and keeps two rights: to look into other processes, and to open files for reading. It ends when
//! the window does.
//!
//! There are two lines between them, which work side by side: the second one's output is for the
//! look at everything once a second (this file), its input for what the window "Inspect" shows of a
//! few processes (`detail.serve`).

const std = @import("std");
const zui = @import("zui");
const facts = @import("facts.zig");
const net = @import("net.zig");
const detail = @import("detail.zig");
const sys = zui.os.sys;
const linux = std.os.linux;
const spawn = zui.os.spawn;

/// The word that makes `watchtower` this and not a window.
pub const word = "--keeper";
const hello = "watchtower keeper 1\n";
const nan = std.math.nan(f32);

const Head = extern struct {
    /// Watts of the whole processor since the last look; NaN when it doesn't say.
    watts: f32 = nan,
    count: u32 = 0,
};

/// What there is about one process.
pub const Row = extern struct {
    pid: u32,
    /// Open files, or -1.
    fds: i32 = -1,
    /// When it started, as Linux counts: with the pid, no other process.
    start: u64,
    /// Bytes from and to disks since it started.
    read: u64 = 0,
    wrote: u64 = 0,
    /// Bytes over the network since the last look.
    down: u64 = 0,
    up: u64 = 0,
};
const most_rows = 16 << 10;

// ── the one with the rights ─────────────────────────────────────────────────────────────────

/// The whole life of the second Watchtower. Gives back its exit code.
pub fn main(gpa: std.mem.Allocator, env: sys.Environ) u8 {
    const for_ = std.fmt.parseInt(u32, env.get("PKEXEC_UID") orelse "", 10) catch linux.getuid();
    if (linux.geteuid() == 0) giveUp() catch return 1;
    // It ends with the other one: without a window there is nobody to ask.
    const near = std.Thread.spawn(.{ .stack_size = 512 << 10 }, detail.serve, .{ gpa, 0, facts.Roots{} }) catch return 1;
    near.detach();
    serve(gpa, 1, for_, .{}) catch return 1;
    return 0;
}

/// Root no more: nobody, with the two rights to read. All of it works or none of it counts.
fn giveUp() !void {
    const nobody = 65534;
    const rights = 1 << linux.CAP.DAC_READ_SEARCH | 1 << linux.CAP.SYS_PTRACE;
    _ = try sys.check(linux.prctl(@backingInt(linux.PR.SET_KEEPCAPS), 1, 0, 0, 0));
    _ = try sys.check(linux.setgroups(0, &[0]linux.gid_t{}));
    _ = try sys.check(linux.setresgid(nobody, nobody, nobody));
    _ = try sys.check(linux.setresuid(nobody, nobody, nobody));
    // std's header has its second number too wide.
    const Header = extern struct { version: u32 = 0x20080522, pid: i32 = 0 };
    const Data = extern struct { effective: u32 = 0, permitted: u32 = 0, inheritable: u32 = 0 };
    const data = [2]Data{ .{ .effective = rights, .permitted = rights }, .{} };
    _ = try sys.check(linux.syscall2(.capset, @intFromPtr(&Header{}), @intFromPtr(&data)));
    _ = try sys.check(linux.prctl(@backingInt(linux.PR.SET_NO_NEW_PRIVS), 1, 0, 0, 0));
    if (linux.geteuid() != nobody or linux.getuid() != nobody) return error.StillRoot;
    // Nor back again.
    if (sys.check(linux.setresuid(0, 0, 0))) |_| return error.StillRoot else |_| {}
}

/// Where this Watchtower is, in `buf`. A newer one may have been installed since this window opened: that
/// one is started then, and its greeting says whether they still understand each other.
pub fn program(buf: *[4096]u8) ![]const u8 {
    const n = try sys.check(linux.readlink("/proc/self/exe", buf, buf.len));
    return std.mem.cutSuffix(u8, buf[0..n], " (deleted)") orelse buf[0..n];
}

/// How this Watchtower is started a second time; the words in `a`.
pub fn command(a: std.mem.Allocator) ![]const [*:0]const u8 {
    var buf: [4096]u8 = undefined;
    const path = try program(&buf);
    return a.dupe([*:0]const u8, &.{ "/usr/bin/pkexec", "--disable-internal-agent", try a.dupeSentinel(u8, path, 0), word });
}

/// Answers until the other end is closed. Each question is one byte.
fn serve(gpa: std.mem.Allocator, fd: sys.fd_t, for_: u32, roots: facts.Roots) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var sockets: net.Sockets = .{ .gpa = gpa };
    defer sockets.deinit();
    var power: Power = .{};
    try sys.writeAll(fd, hello);
    while (true) {
        var ask: [1]u8 = undefined;
        const n = sys.read(fd, &ask) catch |e| if (e == error.Interrupted) continue else return e;
        if (n == 0) return;
        if (ask[0] != 'l') return error.Unknown;
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        const rows = try look(a, for_, roots, &sockets);
        const head: Head = .{ .watts = power.step(roots, sys.monoNs()), .count = @intCast(rows.len) };
        try sys.writeAll(fd, std.mem.asBytes(&head));
        try sys.writeAll(fd, std.mem.sliceAsBytes(rows));
    }
}

/// Every process that user `for_` can't look into.
fn look(a: std.mem.Allocator, for_: u32, roots: facts.Roots, sockets: *net.Sockets) ![]Row {
    var rows: std.ArrayList(Row) = .empty;
    var pids: std.ArrayList(u32) = .empty;
    var dir = facts.Folder.at(roots.proc) orelse return error.NoProc;
    defer dir.close();
    var buf: [4096]u8 = undefined;
    while (dir.next()) |name| {
        const pid = std.fmt.parseInt(u32, name, 10) catch continue;
        // The folder is its user's; root's when the program is closed to everybody.
        if (ownerOf(roots, pid) == for_) continue;
        const st = facts.slurp(&buf, "{s}/{d}/stat", .{ roots.proc, pid }) orelse continue;
        const start = startOf(st) orelse continue;
        var r: Row = .{ .pid = pid, .start = start };
        // Without a disk and without files it is Linux's own thread.
        if (facts.slurp(&buf, "{s}/{d}/io", .{ roots.proc, pid })) |t| {
            r.read = facts.field(t, "read_bytes:");
            r.wrote = facts.field(t, "write_bytes:") -| facts.field(t, "cancelled_write_bytes:");
        } else continue;
        var path: [256]u8 = undefined;
        if (facts.Folder.at(std.fmt.bufPrint(&path, "{s}/{d}/fd", .{ roots.proc, pid }) catch continue)) |f| {
            var d = f;
            defer d.close();
            r.fds = 0;
            while (d.next()) |_| r.fds += 1;
        }
        try rows.append(a, r);
        try pids.append(a, pid);
        if (rows.items.len == most_rows) break;
    }
    if (try sockets.step(pids.items, a)) |uses| for (uses) |u| {
        const i = std.mem.findScalar(u32, pids.items, u.pid) orelse continue;
        rows.items[i].down = u.down;
        rows.items[i].up = u.up;
    };
    return rows.items;
}

fn ownerOf(roots: facts.Roots, pid: u32) ?u32 {
    var path: [256]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&path, "{s}/{d}", .{ roots.proc, pid }, 0) catch return null;
    var st: linux.Statx = undefined;
    _ = sys.check(linux.statx(linux.AT.FDCWD, p, 0, .{ .UID = true }, &st)) catch return null;
    return st.uid;
}

/// The 22nd word of /proc/PID/stat; the second, its name, may hold anything.
fn startOf(st: []const u8) ?u64 {
    const end = std.mem.findScalarLast(u8, st, ')') orelse return null;
    var w = std.mem.tokenizeAny(u8, st[end + 1 ..], " \n");
    // Linux's own threads say so in the ninth.
    for (0..6) |_| _ = w.next();
    const flags = std.fmt.parseInt(u64, w.next() orelse return null, 10) catch return null;
    if (flags & 0x200000 != 0) return null;
    for (0..12) |_| _ = w.next();
    return std.fmt.parseInt(u64, w.next() orelse return null, 10) catch null;
}

/// The processor counts the energy it has used, and starts again from 0 now and then.
const Power = struct {
    was: [8]u64 = @splat(0),
    at: u64 = 0,

    fn step(p: *Power, roots: facts.Roots, now: u64) f32 {
        var used: u64 = 0;
        var any = false;
        for (&p.was, 0..) |*was, i| {
            const dir = "{s}/class/powercap/intel-rapl:{d}/";
            var b: [32]u8 = undefined;
            const kind = facts.line(&b, dir ++ "name", .{ roots.sys, i }) orelse break;
            if (!std.mem.startsWith(u8, kind, "package")) continue;
            const v = facts.number(u64, dir ++ "energy_uj", .{ roots.sys, i }) orelse continue;
            any = true;
            used +|= if (v >= was.*) v - was.* else v +| ((facts.number(u64, dir ++ "max_energy_range_uj", .{ roots.sys, i }) orelse was.*) -| was.*);
            was.* = v;
        }
        const from = p.at;
        p.at = now;
        if (!any or from == 0 or now <= from) return nan;
        return @floatCast(@as(f64, @floatFromInt(used)) * 1000 / @as(f64, @floatFromInt(now - from)));
    }
};

// ── the window's end ────────────────────────────────────────────────────────────────────────

pub const State = enum(u8) {
    /// Nobody asked for it.
    off,
    /// The desktop is asking for the password.
    asking,
    on,
    /// No password was given, or the wrong one.
    refused,
    /// There is nothing here to ask for one with.
    missing,
};

pub const Keeper = struct {
    gpa: std.mem.Allocator,
    /// The window reads it.
    state: std.atomic.Value(State) = .init(.off),
    /// The window sets it.
    wanted: std.atomic.Value(bool) = .init(false),
    pid: spawn.pid_t = 0,
    line: sys.fd_t = -1,
    /// The line for "Inspect"; `near` has it from the greeting on, until somebody takes it.
    second: sys.fd_t = -1,
    near: std.atomic.Value(sys.fd_t) = .init(-1),
    greeted: bool = false,
    /// Those that were let go and may not have ended yet; 0 is a free place.
    leaving: [8]spawn.pid_t = @splat(0),
    /// A question is out, since then.
    asked: bool = false,
    asked_at: u64 = 0,
    got: std.ArrayList(u8) = .empty,
    rows: std.AutoHashMapUnmanaged(u32, Row) = .empty,
    watts: f32 = nan,
    /// Counts the answers.
    round: u64 = 0,

    /// Starts it when it is wanted: `argv` is the command, for the tests to have another.
    pub fn begin(k: *Keeper, env: sys.Environ, argv: []const [*:0]const u8) void {
        if (!k.wanted.swap(false, .acq_rel)) return;
        if (k.pid != 0) return;
        k.open(env, argv) catch {
            k.end();
            k.state.store(.missing, .release);
            return;
        };
        k.state.store(.asking, .release);
    }

    fn open(k: *Keeper, env: sys.Environ, argv: []const [*:0]const u8) !void {
        const theirs, k.line = try pair();
        defer sys.close(theirs);
        const near, k.second = try pair();
        defer sys.close(near);
        k.pid = try spawn.spawn(argv[0], argv, .{ .environ = env, .stdin = near, .stdout = theirs, .stderr = 2 });
    }

    /// The line for "Inspect", once for each helper; whoever takes it closes it.
    pub fn takeNear(k: *Keeper) ?sys.fd_t {
        const fd = k.near.swap(-1, .acq_rel);
        return if (fd >= 0) fd else null;
    }

    /// Closing the line ends it. Asking for a password it is only told to stop.
    pub fn end(k: *Keeper) void {
        for ([_]*sys.fd_t{ &k.line, &k.second }) |fd| {
            if (fd.* >= 0) sys.close(fd.*);
            fd.* = -1;
        }
        if (k.takeNear()) |fd| sys.close(fd);
        if (k.pid != 0) {
            if (!k.greeted) _ = linux.kill(k.pid, .TERM);
            k.reap();
            // With all of them stuck the ninth is left to Linux.
            if (std.mem.findScalar(spawn.pid_t, &k.leaving, 0)) |i| k.leaving[i] = k.pid;
            k.reap();
        }
        k.pid = 0;
        k.greeted = false;
        k.asked = false;
        k.got.clearRetainingCapacity();
        k.rows.clearRetainingCapacity();
        k.watts = nan;
    }

    fn reap(k: *Keeper) void {
        for (&k.leaving) |*pid| if (pid.* != 0) {
            if (spawn.tryWait(pid.*) catch null) |_| pid.* = 0;
        };
    }

    pub fn deinit(k: *Keeper) void {
        k.end();
        k.got.deinit(k.gpa);
        k.rows.deinit(k.gpa);
    }

    /// Asks for the next look: the answer is made while the rest is read.
    pub fn ask(k: *Keeper) void {
        k.reap();
        if (k.pid == 0) return;
        if (!k.greeted) {
            k.fill(hello.len, 0) catch |e| return if (e != error.OutOfMemory) k.fell();
            if (k.got.items.len < hello.len) return;
            if (!std.mem.eql(u8, k.got.items, hello)) return k.fell();
            k.got.clearRetainingCapacity();
            k.greeted = true;
            k.near.store(k.second, .release);
            k.second = -1;
            k.state.store(.on, .release);
        }
        if (k.asked) return;
        // To a line whose other end has died this would end Watchtower as well.
        const sent = sys.check(linux.sendto(k.line, "l", 1, linux.MSG.NOSIGNAL, null, 0)) catch 0;
        if (sent != 1) return k.fell();
        k.asked = true;
        k.asked_at = sys.monoNs();
    }

    /// So long an answer never takes: the helper is stuck. It is let go, and can be asked for again.
    const stuck_after = 15 * std.time.ns_per_s;

    /// Takes the answer, waiting `most_ns` for it at the longest. What came late comes next time.
    pub fn answer(k: *Keeper, most_ns: u64) error{OutOfMemory}!bool {
        if (!k.asked) return false;
        const now = sys.monoNs();
        const until = now + most_ns;
        if (!try k.came(@sizeOf(Head), until, now)) return false;
        const head = std.mem.bytesToValue(Head, k.got.items[0..@sizeOf(Head)]);
        if (head.count > most_rows) {
            k.fell();
            return false;
        }
        const all = @sizeOf(Head) + head.count * @sizeOf(Row);
        if (!try k.came(all, until, now)) return false;
        try k.rows.ensureTotalCapacity(k.gpa, head.count);
        k.asked = false;
        k.round += 1;
        k.watts = head.watts;
        k.rows.clearRetainingCapacity();
        for (0..head.count) |i| {
            const r = std.mem.bytesToValue(Row, k.got.items[@sizeOf(Head) + i * @sizeOf(Row) ..][0..@sizeOf(Row)]);
            k.rows.putAssumeCapacity(r.pid, r);
        }
        k.got.clearRetainingCapacity();
        return true;
    }

    /// Are there `want` bytes? If not they come later, or it has let go of the helper.
    fn came(k: *Keeper, want: usize, until: u64, now: u64) error{OutOfMemory}!bool {
        k.fill(want, until) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            k.fell();
            return false;
        };
        if (k.got.items.len >= want) return true;
        if (now -| k.asked_at > stuck_after) k.fell();
        return false;
    }

    /// What is known of a process, if it is that one.
    pub fn row(k: *const Keeper, pid: u32, start: u64) ?Row {
        const r = k.rows.get(pid) orelse return null;
        return if (r.start == start) r else null;
    }

    /// Reads until there are `want` bytes, or it is `until`.
    fn fill(k: *Keeper, want: usize, until: u64) !void {
        while (k.got.items.len < want) {
            try k.got.ensureTotalCapacity(k.gpa, want);
            const have = k.got.items.len;
            const n = sys.read(k.line, k.got.allocatedSlice()[have..want]) catch |e| switch (e) {
                error.WouldBlock => {
                    const now = sys.monoNs();
                    if (now >= until) return;
                    var fds = [_]linux.pollfd{.{ .fd = k.line, .events = linux.POLL.IN, .revents = 0 }};
                    sys.poll(&fds, until - now) catch {};
                    continue;
                },
                error.Interrupted => continue,
                else => return e,
            };
            if (n == 0) return error.Ended;
            k.got.items.len = have + n;
        }
    }

    /// It is gone: before it said hello that was the password.
    fn fell(k: *Keeper) void {
        const state: State = if (k.greeted) .off else .refused;
        k.end();
        k.state.store(state, .release);
    }
};

/// A line, both ways: the helper's end and ours, which never waits.
fn pair() ![2]sys.fd_t {
    var ends: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &ends));
    errdefer for (ends) |fd| sys.close(fd);
    _ = try sys.check(linux.fcntl(ends[1], linux.F.SETFL, @as(u32, @bitCast(linux.O{ .NONBLOCK = true }))));
    return ends;
}

const testing = std.testing;

fn write(fd: sys.fd_t, comptime f: []const u8, args: anytype) !void {
    var b: [1024]u8 = undefined;
    try sys.writeAll(fd, try std.fmt.bufPrint(&b, f, args));
}

test "the start of a process, whatever its name is" {
    try testing.expectEqual(@as(?u64, 5150), startOf("7 (a) S (b) S 1 7 7 0 -1 4194304 1 2 3 4 5 6 7 8 20 0 3 0 5150 99 1"));
    try testing.expectEqual(null, startOf("8 (kworker) I 2 0 0 0 -1 2129984 0 0 0 0 0 0 0 0 20 0 1 0 12 0 0"));
    try testing.expectEqual(null, startOf("8 (cut"));
    try testing.expectEqual(null, startOf(""));
}

/// The two ends in one process, with nobody's password.
const Pair = struct {
    k: Keeper = .{ .gpa = testing.allocator },
    out: sys.fd_t = -1,
    thread: ?std.Thread = null,

    fn open(p: *Pair) !void {
        p.out, p.k.line = try pair();
        // Any number that is no child: there is nothing to wait for.
        p.k.pid = std.math.maxInt(i32);
    }
    fn close(p: *Pair) void {
        p.k.greeted = true;
        p.k.deinit();
        if (p.thread) |t| t.join();
        sys.close(p.out);
    }
};

test "a look over the line: who is left out, what is told, and the end" {
    var p: Pair = .{};
    try p.open();
    defer p.close();
    // For a user nobody is: everything there is comes, this test too.
    p.thread = try std.Thread.spawn(.{}, struct {
        fn run(fd: sys.fd_t) void {
            serve(testing.allocator, fd, 4_000_000_000, .{}) catch {};
        }
    }.run, .{p.out});
    const me = linux.getpid();
    while (!p.k.asked) {
        p.k.ask();
        sys.sleepNs(std.time.ns_per_ms);
    }
    try testing.expectEqual(State.on, p.k.state.load(.acquire));
    try testing.expect(try p.k.answer(5 * std.time.ns_per_s));
    const r = p.k.rows.get(@intCast(me)).?;
    try testing.expect(r.fds > 3);
    try testing.expectEqual(r, p.k.row(@intCast(me), r.start).?);
    try testing.expectEqual(null, p.k.row(@intCast(me), r.start + 1));
    p.k.ask();
    try testing.expect(try p.k.answer(5 * std.time.ns_per_s));
    try testing.expectEqual(@as(u64, 2), p.k.round);
    // Without a question there is no answer.
    try testing.expect(!try p.k.answer(0));
}

test "its own processes are left out, and so is what can't be read" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var sockets: net.Sockets = .{ .gpa = testing.allocator };
    defer sockets.deinit();
    const rows = try look(arena.allocator(), linux.getuid(), .{}, &sockets);
    for (rows) |r| try testing.expect(r.pid != linux.getpid());
}

test "an answer that comes in pieces, a late one, and rubbish" {
    var p: Pair = .{};
    try p.open();
    defer p.close();
    try write(p.out, "watchtower ", .{});
    p.k.ask();
    try testing.expect(!p.k.greeted);
    try write(p.out, "keeper 1\n", .{});
    p.k.ask();
    try testing.expect(p.k.greeted and p.k.asked);
    try testing.expect(!try p.k.answer(std.time.ns_per_ms));
    const head: Head = .{ .watts = 12.5, .count = 1 };
    const row: Row = .{ .pid = 9, .start = 77, .read = 5 };
    try sys.writeAll(p.out, std.mem.asBytes(&head));
    try sys.writeAll(p.out, std.mem.asBytes(&row)[0..10]);
    try testing.expect(!try p.k.answer(std.time.ns_per_ms));
    // Not asked twice.
    p.k.ask();
    try sys.writeAll(p.out, std.mem.asBytes(&row)[10..]);
    try testing.expect(try p.k.answer(std.time.ns_per_ms));
    try testing.expectEqual(@as(f32, 12.5), p.k.watts);
    try testing.expectEqual(@as(u64, 5), p.k.row(9, 77).?.read);

    // More than there can be: it is let go, and its rows with it.
    p.k.ask();
    try sys.writeAll(p.out, std.mem.asBytes(&Head{ .count = most_rows + 1 }));
    try testing.expect(!try p.k.answer(std.time.ns_per_ms));
    try testing.expectEqual(State.off, p.k.state.load(.acquire));
    try testing.expectEqual(null, p.k.row(9, 77));
}

test "a helper that is stuck in the middle of an answer is let go" {
    var p: Pair = .{};
    try p.open();
    defer p.close();
    try write(p.out, hello, .{});
    p.k.ask();
    try sys.writeAll(p.out, std.mem.asBytes(&Head{ .count = 2 }));
    try testing.expect(!try p.k.answer(std.time.ns_per_ms));
    try testing.expectEqual(State.on, p.k.state.load(.acquire));
    p.k.asked_at -|= 20 * std.time.ns_per_s;
    try testing.expect(!try p.k.answer(std.time.ns_per_ms));
    try testing.expectEqual(State.off, p.k.state.load(.acquire));
}

test "no memory for an answer: the next one comes whole" {
    var p: Pair = .{};
    try p.open();
    defer p.close();
    try write(p.out, hello, .{});
    p.k.ask();
    // So many that there must be more room for the answer, and then for what is kept of it.
    var rows: [200]Row = undefined;
    for (&rows, 9..) |*r, pid| r.* = .{ .pid = @intCast(pid), .start = 77, .read = 5 };
    try sys.writeAll(p.out, std.mem.asBytes(&Head{ .count = rows.len }));
    try sys.writeAll(p.out, std.mem.sliceAsBytes(&rows));
    for (0..2) |at| {
        var failing: std.testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = at, .resize_fail_index = 0 });
        p.k.gpa = failing.allocator();
        try testing.expectError(error.OutOfMemory, p.k.answer(std.time.ns_per_ms));
    }
    p.k.gpa = testing.allocator;
    try testing.expectEqual(State.on, p.k.state.load(.acquire));
    try testing.expect(try p.k.answer(std.time.ns_per_ms));
    try testing.expectEqual(@as(u64, 5), p.k.row(9, 77).?.read);
}

test "the helper dies: only the numbers go" {
    const env: sys.Environ = .{ .block = &.{} };
    var k: Keeper = .{ .gpa = testing.allocator };
    defer k.deinit();
    k.wanted.store(true, .release);
    k.begin(env, &.{ "/usr/bin/sh", "-c", "echo watchtower keeper 1; head -c1 <&1 >/dev/null" });
    var was_on = false;
    for (0..400) |_| {
        k.ask();
        if (k.state.load(.acquire) == .on) was_on = true;
        if (was_on and k.pid == 0) break;
        // Asked again although it is gone.
        k.asked = false;
        sys.sleepNs(5 * std.time.ns_per_ms);
    }
    try testing.expect(was_on);
    try testing.expectEqual(State.off, k.state.load(.acquire));
    try testing.expectEqual(@as(spawn.pid_t, 0), k.pid);
}

test "no password, no helper, and a wrong greeting" {
    const env: sys.Environ = .{ .block = &.{} };
    const Try = struct { []const [*:0]const u8, State };
    for ([_]Try{
        // As pkexec ends when the window is closed.
        .{ &.{ "/usr/bin/sh", "-c", "exit 126" }, .refused },
        .{ &.{ "/usr/bin/sh", "-c", "echo watchtower keeper 9; sleep 1" }, .refused },
        .{ &.{"/nowhere/pkexec"}, .missing },
    }) |t| {
        var k: Keeper = .{ .gpa = testing.allocator };
        defer k.deinit();
        k.begin(env, t[0]);
        try testing.expectEqual(State.off, k.state.load(.acquire));
        k.wanted.store(true, .release);
        k.begin(env, t[0]);
        for (0..400) |_| {
            if (k.state.load(.acquire) != .asking) break;
            k.ask();
            sys.sleepNs(5 * std.time.ns_per_ms);
        }
        try testing.expectEqual(t[1], k.state.load(.acquire));
        try testing.expectEqual(@as(spawn.pid_t, 0), k.pid);
        for (0..400) |_| {
            k.reap();
            if (std.mem.allEqual(spawn.pid_t, &k.leaving, 0)) break;
            sys.sleepNs(5 * std.time.ns_per_ms);
        }
        try testing.expect(std.mem.allEqual(spawn.pid_t, &k.leaving, 0));
    }
}

test "the power the processor used, over its counter's end" {
    var root = testing.tmpDir(.{});
    defer root.cleanup();
    const io = testing.io;
    try root.dir.createDirPath(io, "class/powercap/intel-rapl:0");
    var buf: [512]u8 = undefined;
    const path = buf[0..try root.dir.realPath(io, &buf)];
    const put = struct {
        fn put(d: std.Io.Dir, name: []const u8, v: []const u8) !void {
            var b: [64]u8 = undefined;
            try d.writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&b, "class/powercap/intel-rapl:0/{s}", .{name}), .data = v });
        }
    }.put;
    try put(root.dir, "name", "package-0\n");
    try put(root.dir, "max_energy_range_uj", "100000000\n");
    try put(root.dir, "energy_uj", "90000000\n");
    var p: Power = .{};
    const s = std.time.ns_per_s;
    try testing.expect(std.math.isNan(p.step(.{ .sys = path }, s)));
    try put(root.dir, "energy_uj", "20000000\n");
    try testing.expectApproxEqAbs(@as(f32, 15), p.step(.{ .sys = path }, 3 * s), 0.001);
    var none: Power = .{};
    _ = none.step(.{ .sys = "/nowhere" }, s);
    try testing.expect(std.math.isNan(none.step(.{ .sys = "/nowhere" }, 2 * s)));
}
