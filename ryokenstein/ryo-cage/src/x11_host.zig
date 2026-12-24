//! Starts Xwayland, the X11 server for older apps, the moment one of them wants it.
//!
//! Its door is ours: a socket at the place where X11 apps look, with the number in `DISPLAY`. Until
//! somebody knocks there is nothing but that socket. Then Xwayland gets it, with two lines to us: one as
//! an app of ours, one for its window manager. It ends by itself a while after the last app has left,
//! and the door is ours again.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const Server = @import("server.zig").Server;
const Manager = @import("x11_wm.zig").Manager;

/// So many seconds after the last app it ends.
const stays = "60";
/// One that lived less failed. It is started again only later each time, in seconds.
const early = 5 * std.time.ns_per_s;
const waits = [_]u64{ 1, 5, 30, 120 };
/// The numbers that are tried.
const most = 64;

const root_folder = "/tmp";
const inner_folder = ".X11-unix";

pub const Host = struct {
    path: sys.Path,
    environ: sys.Environ,
    number: u32,
    door: sys.fd_t,
    /// The same name where Linux looks first. Nobody is there: apps go on to the door. But nobody else can
    /// be there either, and take what is meant for us.
    guard: sys.fd_t,
    door_path: sys.Path,
    lock_path: sys.Path,
    name_buf: [8]u8 = undefined,
    name_len: usize,
    running: ?struct { pid: spawn.pid_t, fd: sys.fd_t, since: u64 } = null,
    fails: usize = 0,
    /// Nobody is let in before that.
    closed_until: u64 = 0,

    /// Null: there is no Xwayland here, or no place for its door. Then there are no X11 apps.
    pub fn open(env: sys.Environ) ?Host {
        return openAt(env, root_folder);
    }

    /// The tests have a folder of their own.
    pub fn openAt(env: sys.Environ, folder: []const u8) ?Host {
        const path = spawn.onPath(env, "Xwayland") orelse return null;
        const inner = sys.Path.join(&.{ folder, inner_folder }) catch return null;
        // Everybody has their doors in it, and nobody can take away another's.
        if (linux.errno(linux.mkdir(inner.z(), 0o700)) == .SUCCESS) _ = linux.chmod(inner.z(), 0o1777);
        const stat = sys.stat(inner.z(), false) catch return null;
        if (stat.kind != .directory) return null;
        for (0..most) |n| {
            var h: Host = .{ .path = path, .environ = env, .number = @intCast(n), .door = -1, .guard = -1, .door_path = undefined, .lock_path = undefined, .name_len = 0 };
            h.name_len = (std.fmt.bufPrint(&h.name_buf, ":{d}", .{n}) catch unreachable).len;
            var buf: [32]u8 = undefined;
            h.lock_path = sys.Path.join(&.{ folder, std.fmt.bufPrint(&buf, ".X{d}-lock", .{n}) catch unreachable }) catch return null;
            h.door_path = sys.Path.join(&.{ inner.slice(), std.fmt.bufPrint(&buf, "X{d}", .{n}) catch unreachable }) catch return null;
            if (!lock(&h.lock_path)) continue;
            h.listen() catch {
                sys.removeIfThere(h.lock_path.z()) catch {};
                continue;
            };
            return h;
        }
        return null;
    }

    /// Notes our number in the file that says the name is taken. One whose program is gone is free.
    fn lock(path: *const sys.Path) bool {
        for (0..2) |_| {
            const fd = sys.open(path.z(), .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, 0o444) catch {
                const old = sys.open(path.z(), .{ .ACCMODE = .RDONLY, .NOFOLLOW = true, .NONBLOCK = true, .CLOEXEC = true }, 0) catch return false;
                defer sys.close(old);
                var buf: [16]u8 = undefined;
                const n = sys.read(old, &buf) catch return false;
                const pid = std.fmt.parseInt(linux.pid_t, std.mem.trim(u8, buf[0..n], " \n"), 10) catch return false;
                if (pid <= 0 or linux.errno(linux.kill(pid, @fromBackingInt(0))) != .SRCH) return false;
                sys.unlink(path.z()) catch return false;
                continue;
            };
            defer sys.close(fd);
            var buf: [16]u8 = undefined;
            sys.writeAll(fd, std.fmt.bufPrint(&buf, "{d: >10}\n", .{linux.getpid()}) catch unreachable) catch return false;
            return true;
        }
        return false;
    }

    fn listen(h: *Host) !void {
        const kind = linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK;
        const addr = try sys.unixAddress(h.door_path.slice());
        var hidden: linux.sockaddr.un = .{ .path = @splat(0) };
        const at = h.door_path.slice();
        if (at.len + 1 > hidden.path.len) return error.NameTooLong;
        @memcpy(hidden.path[1..][0..at.len], at);
        const guard: sys.fd_t = @intCast(try sys.check(linux.socket(linux.AF.UNIX, kind, 0)));
        errdefer sys.close(guard);
        _ = try sys.check(linux.bind(guard, @ptrCast(&hidden), @intCast(@offsetOf(linux.sockaddr.un, "path") + 1 + at.len)));
        const door: sys.fd_t = @intCast(try sys.check(linux.socket(linux.AF.UNIX, kind, 0)));
        errdefer sys.close(door);
        // The lock is ours, so a door that is still there is a dead one.
        try sys.removeIfThere(h.door_path.z());
        _ = try sys.check(linux.bind(door, @ptrCast(&addr), @sizeOf(linux.sockaddr.un)));
        errdefer sys.unlink(h.door_path.z()) catch {};
        // Only for this person.
        _ = try sys.check(linux.chmod(h.door_path.z(), 0o600));
        _ = try sys.check(linux.listen(door, 128));
        h.guard = guard;
        h.door = door;
    }

    /// What apps find in `DISPLAY`.
    pub fn name(h: *const Host) []const u8 {
        return h.name_buf[0..h.name_len];
    }

    pub fn close(h: *Host, v: *Server) void {
        if (h.running) |r| {
            _ = linux.kill(r.pid, .TERM);
            var fds = [_]linux.pollfd{.{ .fd = r.fd, .events = linux.POLL.IN, .revents = 0 }};
            sys.poll(&fds, std.time.ns_per_s) catch {};
            if (fds[0].revents == 0) _ = linux.kill(r.pid, .KILL);
            _ = spawn.wait(r.pid) catch {};
            sys.close(r.fd);
            h.running = null;
        }
        if (v.x11) |m| m.destroy();
        sys.close(h.door);
        sys.close(h.guard);
        sys.removeIfThere(h.door_path.z()) catch {};
        sys.removeIfThere(h.lock_path.z()) catch {};
    }

    /// What to wait for: the door, the end of Xwayland, and its line.
    pub fn polls(h: *const Host, v: *const Server) [3]linux.pollfd {
        const m = v.x11;
        return .{
            .{ .fd = if (h.running == null) h.door else -1, .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = if (h.running) |r| r.fd else -1, .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = if (m) |it| (if (it.conn.ended) -1 else it.conn.fd) else -1, .events = linux.POLL.IN | if (m != null and m.?.conn.waiting()) linux.POLL.OUT else @as(i16, 0), .revents = 0 },
        };
    }

    /// Does what `polls` found. True: there is more to read at once. `news`: something went wrong.
    pub fn work(h: *Host, v: *Server, fds: *const [3]linux.pollfd, now: u64, news: *?[]const u8) bool {
        if (fds[1].revents != 0) if (h.ended(v, now)) |what| {
            news.* = what;
        };
        if (fds[0].revents != 0 and h.running == null) {
            if (now < h.closed_until) h.sendAway() else h.start(v, now) catch |err| {
                news.* = @errorName(err);
                h.failed(now);
            };
        }
        const m = v.x11 orelse return false;
        const more = m.work();
        // It broke our line, and ends by itself. Or we did: then it is of no use.
        if (m.conn.ended) if (h.running) |r| {
            _ = linux.kill(r.pid, if (m.conn.reason.len == 0) .TERM else .KILL);
        };
        return more;
    }

    fn start(h: *Host, v: *Server, now: u64) !void {
        const app = try sys.socketPair();
        defer sys.close(app[1]);
        const client = try v.connect(app[0]);
        errdefer client.conn.ended = true;
        const line = sys.socketPair() catch |err| return err;
        defer sys.close(line[1]);
        const m: *Manager = try .create(v, client, line[0]);
        errdefer m.destroy();
        var numbers: [3][8:0]u8 = undefined;
        for (&numbers, [_]sys.fd_t{ app[1], h.door, line[1] }) |*to, fd| _ = std.fmt.bufPrintSentinel(to, "{d}", .{fd}, 0) catch unreachable;
        var display: [8:0]u8 = undefined;
        _ = std.fmt.bufPrintSentinel(&display, "{s}", .{h.name()}, 0) catch unreachable;
        const pid = try spawn.spawn(h.path.z(), &.{ "Xwayland", &display, "-rootless", "-terminate", stays, "-listenfd", &numbers[1], "-wm", &numbers[2] }, .{
            .environ = h.environ,
            .stderr = 2,
            .own_group = true,
            .remove = &.{ "DISPLAY", "WAYLAND_DISPLAY" },
            .set = &.{.{ .name = "WAYLAND_SOCKET", .value = std.mem.sliceTo(&numbers[0], 0) }},
            .keep = &.{ app[1], h.door, line[1] },
        });
        const fd = spawn.exitFd(pid) catch |err| {
            _ = linux.kill(pid, .KILL);
            _ = spawn.wait(pid) catch {};
            return err;
        };
        h.running = .{ .pid = pid, .fd = fd, .since = now };
    }

    /// It is gone, and its windows with it. What to say about that, if it wasn't by its own wish.
    fn ended(h: *Host, v: *Server, now: u64) ?[]const u8 {
        const r = h.running orelse return null;
        h.running = null;
        const exit = spawn.wait(r.pid) catch null;
        sys.close(r.fd);
        var reason: []const u8 = "";
        if (v.x11) |m| {
            // Its pictures were the last to be seen of them.
            _ = m.work();
            reason = m.conn.reason;
            m.destroy();
        }
        const well = if (exit) |e| e.success() else false;
        if (well) {
            h.fails = 0;
            return null;
        }
        if (now -| r.since < early) h.failed(now) else h.fails = 0;
        return if (reason.len > 0) reason else "it crashed";
    }

    fn failed(h: *Host, now: u64) void {
        h.closed_until = now + waits[@min(h.fails, waits.len - 1)] * std.time.ns_per_s;
        h.fails += 1;
        h.sendAway();
    }

    /// Those who knock now find nobody, instead of waiting for ever.
    fn sendAway(h: *Host) void {
        while (true) sys.close(@intCast(sys.check(linux.accept4(h.door, null, null, linux.SOCK.CLOEXEC)) catch return));
    }
};
