//! Starts the parts when they are asked for, and again when they break.
//!
//! It holds the socket of every part itself, all the time, and hands it to the part it starts. So whoever asks
//! while a part isn't there yet, or is being started again, just waits in line, and nothing asked is lost.
//! While a part runs, its socket isn't looked at here: the part lets its guests in itself.
//!
//! One thread, one `poll`. With nothing to do it sleeps until something happens.

const std = @import("std");
const zui = @import("zui");
const line = @import("line");
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

pub const words = @import("words.zig");

pub const Part = struct {
    /// Its program is ryo-NAME, and its socket has this name.
    name: []const u8,
    /// `always`: started at once, and again when it ends, without anybody asking.
    when: enum { asked, always } = .asked,
};

/// No list of parts is longer.
pub const most = 32;
/// The name of its own socket.
pub const own = "start";

pub const Options = struct {
    /// Where faults are told.
    log: sys.fd_t = 2,
    /// The parts' stdout and stderr. Null: nowhere.
    out: ?sys.fd_t = 1,
    errors: ?sys.fd_t = 2,
    /// How long until a part that broke is started again, in milliseconds: longer each time it ends early.
    waits: []const u64 = &.{ 100, 500, 2000, 5000, 10_000 },
    /// One that lived this long didn't end early.
    long: u64 = 20_000,
    /// How long a part has to end after it was told, before it is killed.
    grace: u64 = 2000,
};

const ms = std.time.ns_per_ms;

const Kept = struct {
    part: Part,
    /// Null: somebody else listens at its name, and it is left alone.
    listener: ?sys.fd_t = null,
    running: ?struct { pid: spawn.pid_t, exit: sys.fd_t, since: u64 } = null,
    /// Not before then.
    due: ?u64 = null,
    /// `due` is the wait after a fault.
    held: bool = false,
    fails: usize = 0,
    starts: u32 = 0,
    last: ?line.Name = null,
    /// That it can't be started was said.
    said: bool = false,
    /// It was told to end so that it can begin anew.
    again: bool = false,
    kill_at: ?u64 = null,
};

const Server = line.Server(words.Asked, struct {});

pub const Start = struct {
    env: sys.Environ,
    /// Where the parts' programs are.
    dir: sys.Path,
    options: Options,
    server: Server,
    kept: [most]Kept,
    len: usize,
    /// The guests don't know the newest yet.
    news: bool,
    /// How often it went to sleep.
    polls: u64,

    /// It stays where it is from then on. `Taken`: another one runs already.
    pub fn init(s: *Start, gpa: Allocator, env: sys.Environ, dir: []const u8, parts: []const Part, options: Options) !void {
        if (parts.len > most) return error.TooManyParts;
        const path = try sys.Path.from(dir);
        // Its own socket first: whoever doesn't get it touches nothing else.
        const listener = try line.place.open(env, own);
        errdefer remove(env, own);
        s.* = .{ .env = env, .dir = path, .options = options, .server = try .with(gpa, own, listener), .kept = undefined, .len = parts.len, .news = false, .polls = 0 };
        for (parts, s.kept[0..parts.len]) |part, *k| {
            k.* = .{ .part = part };
            if (part.when == .always) k.due = 0;
            k.listener = s.open(k);
            if (k.listener == null) s.later(k, sys.monoNs());
        }
    }

    /// Ends every part, and removes the sockets it made.
    pub fn deinit(s: *Start) void {
        const all = s.kept[0..s.len];
        for (all) |*k| if (k.running) |r| signal(r.pid, .TERM);
        const end = sys.monoNs() + s.options.grace * ms;
        while (true) {
            var fds: [most]linux.pollfd = undefined;
            var n: usize = 0;
            for (all) |*k| if (k.running) |r| {
                if (ready(r.exit)) {
                    _ = collect(k);
                } else {
                    fds[n] = .{ .fd = r.exit, .events = linux.POLL.IN, .revents = 0 };
                    n += 1;
                }
            };
            const now = sys.monoNs();
            if (n == 0 or now >= end) break;
            sys.poll(fds[0..n], end - now) catch break;
        }
        for (all) |*k| if (k.running) |r| {
            signal(r.pid, .KILL);
            _ = collect(k);
        };
        for (all) |*k| if (k.listener) |l| {
            remove(s.env, k.part.name);
            sys.close(l);
        };
        s.server.deinit();
        remove(s.env, own);
    }

    /// Until `stop` gets readable.
    pub fn run(s: *Start, stop: sys.fd_t) sys.Error!void {
        while (true) {
            s.work(sys.monoNs());
            if (try s.wait(sys.monoNs(), stop)) return;
        }
    }

    /// Does all there is to do at this time. Never waits.
    pub fn work(s: *Start, now: u64) void {
        while (s.server.next()) |event| switch (event) {
            .asked => |a| switch (a.what) {
                .restart => |r| s.restart(r.name.slice(), now),
            },
            .came, .went => {},
        };
        for (s.kept[0..s.len]) |*k| {
            if (k.running) |r| {
                if (ready(r.exit)) {
                    s.ended(k, now);
                } else if (k.kill_at) |at| if (now >= at) {
                    k.kill_at = null;
                    signal(r.pid, .KILL);
                };
            }
            if (k.running != null) continue;
            if (k.due) |at| {
                if (now < at) continue;
                if (k.listener == null) {
                    k.listener = s.open(k) orelse {
                        s.later(k, now);
                        continue;
                    };
                    k.fails = 0;
                }
                k.due = null;
                k.held = false;
                s.news = true;
                if (k.part.when == .always) s.begin(k, now);
            }
            if (k.running == null and k.due == null and k.part.when == .asked) {
                if (k.listener) |l| if (ready(l)) s.begin(k, now);
            }
        }
        s.tell();
    }

    /// Sleeps until there is something to do. True: `more` is readable.
    pub fn wait(s: *Start, now: u64, more: sys.fd_t) sys.Error!bool {
        var fds: [most + 2]linux.pollfd = undefined;
        fds[0] = .{ .fd = more, .events = linux.POLL.IN, .revents = 0 };
        fds[1] = .{ .fd = s.server.fd, .events = linux.POLL.IN, .revents = 0 };
        var until: ?u64 = null;
        for (s.kept[0..s.len], fds[2..][0..s.len]) |*k, *p| {
            // The kernel skips -1.
            var fd: sys.fd_t = -1;
            var at: ?u64 = null;
            if (k.running) |r| {
                fd = r.exit;
                at = k.kill_at;
            } else {
                at = k.due;
                if (at == null and k.part.when == .asked) fd = k.listener orelse -1;
            }
            p.* = .{ .fd = fd, .events = linux.POLL.IN, .revents = 0 };
            if (at) |a| until = @min(a, until orelse a);
        }
        s.server.flush();
        s.polls += 1;
        try sys.poll(fds[0 .. s.len + 2], if (until) |u| u -| now else null);
        return fds[0].revents != 0;
    }

    /// Null: not now. It is tried again, less and less often.
    fn open(s: *Start, k: *Kept) ?sys.fd_t {
        const fd = line.place.open(s.env, k.part.name) catch |err| {
            if (!k.said) s.log("{s} is left alone for now: {s}", .{ k.part.name, if (err == error.Taken) "somebody else listens there" else sys.describe(err) });
            k.said = true;
            k.last = .of("no socket");
            return null;
        };
        k.said = false;
        return fd;
    }

    fn restart(s: *Start, name: []const u8, now: u64) void {
        for (s.kept[0..s.len]) |*k| {
            if (!std.mem.eql(u8, k.part.name, name)) continue;
            if (k.listener == null) k.listener = s.open(k) orelse return;
            if (k.running) |r| {
                if (k.again) return;
                k.again = true;
                k.kill_at = now + s.options.grace * ms;
                signal(r.pid, .TERM);
            } else {
                k.fails = 0;
                s.begin(k, now);
            }
            return;
        }
    }

    fn begin(s: *Start, k: *Kept, now: u64) void {
        const listener = k.listener orelse return;
        k.due = null;
        k.held = false;
        s.news = true;
        s.launch(k, listener, now) catch |err| {
            if (!k.said) s.log("{s} can't be started: {s}", .{ k.part.name, if (err == error.NotStarted) @tagName(sys.last) else sys.describe(err) });
            k.said = true;
            k.last = .of("not started");
            s.later(k, now);
        };
    }

    fn launch(s: *Start, k: *Kept, listener: sys.fd_t, now: u64) !void {
        var buf: [300]u8 = undefined;
        const program = try std.fmt.bufPrint(&buf, "ryo-{s}", .{k.part.name});
        const path = try sys.Path.join(&.{ s.dir.slice(), program });
        var number: [16]u8 = undefined;
        const pid = try spawn.spawn(path.z(), &.{path.z()}, .{
            .environ = s.env,
            .stdout = s.options.out,
            .stderr = s.options.errors,
            // A Ctrl+C meant for us doesn't reach it: it is told to end by us.
            .own_group = true,
            .set = &.{.{ .name = line.place.given, .value = std.fmt.bufPrint(&number, "{d}", .{listener}) catch unreachable }},
            .keep = &.{listener},
        });
        errdefer {
            signal(pid, .KILL);
            _ = spawn.wait(pid) catch {};
        }
        const exit = try spawn.exitFd(pid);
        k.running = .{ .pid = pid, .exit = exit, .since = now };
        k.starts +|= 1;
        k.said = false;
    }

    fn later(s: *Start, k: *Kept, now: u64) void {
        const waits = s.options.waits;
        k.due = now + waits[@min(k.fails, waits.len - 1)] * ms;
        k.held = true;
        k.fails += 1;
    }

    fn ended(s: *Start, k: *Kept, now: u64) void {
        const since = k.running.?.since;
        const exit = collect(k);
        k.kill_at = null;
        s.news = true;
        var buf: [32]u8 = undefined;
        const how = describe(&buf, exit);
        k.last = .of(how);
        if (now -| since >= s.options.long * ms) k.fails = 0;
        if (k.again) {
            k.again = false;
            k.fails = 0;
            return s.begin(k, now);
        }
        const clean = if (exit) |e| e.success() else false;
        if (!clean) s.log("{s} ended: {s}", .{ k.part.name, how });
        // To end by itself with nothing left to do is no fault. With somebody still at the door it is one,
        // or it would be started over and over for them.
        if (clean and k.part.when == .asked and !(if (k.listener) |l| ready(l) else false)) {
            k.due = now + s.options.waits[0] * ms;
        } else s.later(k, now);
    }

    /// Every guest that can hear it is told how things are.
    fn tell(s: *Start) void {
        if (s.news) s.server.owe();
        s.news = false;
        while (s.server.owed()) |g| {
            for (s.kept[0..s.len]) |*k| g.say(words.Said{ .part = .{
                .name = .of(k.part.name),
                .state = if (k.running != null) .runs else if (k.held) .waits else .rests,
                .pid = if (k.running) |r| @intCast(r.pid) else 0,
                .starts = k.starts,
                .last = k.last,
            } });
            g.say(@as(words.Said, .done));
        }
        s.server.flush();
    }

    fn log(s: *const Start, comptime format: []const u8, args: anytype) void {
        var buf: [400]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "ryo-start: " ++ format ++ "\n", args) catch return;
        // A pipe that nobody empties would hold us, and with us every part.
        var fds = [_]linux.pollfd{.{ .fd = s.options.log, .events = linux.POLL.OUT, .revents = 0 }};
        sys.poll(&fds, 0) catch return;
        if (fds[0].revents & linux.POLL.OUT == 0) return;
        sys.writeAll(s.options.log, text) catch {};
    }
};

/// Started by the compositor, it ends with that, also when that was killed. False: it is gone already.
pub fn staysWith(env: sys.Environ) bool {
    const starter = std.fmt.parseInt(linux.pid_t, env.get("RYO_STARTER") orelse return true, 10) catch return true;
    _ = linux.prctl(@backingInt(linux.PR.SET_PDEATHSIG), @backingInt(linux.SIG.TERM), 0, 0, 0);
    return linux.getppid() == starter;
}

/// To it and to all it started.
fn signal(pid: spawn.pid_t, sig: linux.SIG) void {
    spawn.signalGroup(pid, sig);
    // Also if it left its group.
    _ = linux.kill(pid, sig);
}

/// Takes what is left of a part that ended.
fn collect(k: *Kept) ?spawn.Exit {
    const r = k.running.?;
    k.running = null;
    // What it started goes with it. Its number is nobody else's until we have waited for it.
    spawn.signalGroup(r.pid, .KILL);
    const exit = spawn.wait(r.pid) catch null;
    sys.close(r.exit);
    return exit;
}

fn describe(buf: []u8, exit: ?spawn.Exit) []const u8 {
    const e = exit orelse return "unknown";
    return switch (e) {
        .code => |c| std.fmt.bufPrint(buf, "exit code {d}", .{c}) catch unreachable,
        .signal => |n| if (std.enums.tagName(linux.SIG, @fromBackingInt(@intCast(n)))) |name|
            std.fmt.bufPrint(buf, "signal {s}", .{name}) catch unreachable
        else
            std.fmt.bufPrint(buf, "signal {d}", .{n}) catch unreachable,
    };
}

fn ready(fd: sys.fd_t) bool {
    var fds = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    sys.poll(&fds, 0) catch return false;
    return fds[0].revents != 0;
}

fn remove(env: sys.Environ, name: []const u8) void {
    const dir = line.place.folder(env) catch return;
    const path = sys.Path.join(&.{ dir.slice(), name }) catch return;
    sys.removeIfThere(path.z()) catch {};
}

test {
    _ = words;
    _ = @import("tests.zig");
}
