//! The programs of the desktop itself, started again whenever they end. The panel: with the screen, over a socket of
//! its own, and with it the right to see and move all windows (shell.zig). The lock: only while the screen is locked
//! and nobody holds that (lock.zig). And the one that starts the parts (../parts): it needs no window, and knows of none.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const Server = @import("server.zig").Server;

/// How long to wait before it starts again, in milliseconds: longer each time it ends early.
const waits = [_]u64{ 100, 500, 2000, 5000, 10_000 };
/// Java looks at a list of window managers it knows, and thinks that all others put a frame of their own
/// around its windows. This tells it that we don't.
pub const no_parent: spawn.Var = .{ .name = "_JAVA_AWT_WM_NONREPARENTING", .value = "1" };
/// Some apps, those built on Chromium among them, ask this which of the two to use, and take X11 if it
/// isn't told.
pub const session: spawn.Var = .{ .name = "XDG_SESSION_TYPE", .value = "wayland" };
/// One that lived this long didn't end early.
const long = 20 * std.time.ns_per_s;
/// A lock program that hasn't taken the lock after this long hangs.
const hangs = 5 * std.time.ns_per_s;

pub const Panel = struct {
    /// What it is for.
    is: enum { panel, lock, parts } = .panel,
    path: [*:0]const u8,
    environ: sys.Environ,
    /// Where other programs find us: those it starts need it.
    display: []const u8,
    /// The same for X11 apps. Null: there are none here.
    older: ?[]const u8 = null,
    running: ?struct { pid: spawn.pid_t, fd: sys.fd_t, since: u64 } = null,
    /// When to start it.
    due: ?u64 = 0,
    fails: usize = 0,
    /// The person has just come: the first panel opens what they want open from the start.
    first: bool = true,

    /// Starts it if it is time. What went wrong is told, and tried again later.
    pub fn work(q: *Panel, server: *Server, now: u64) ?anyerror {
        if (q.is == .lock) {
            if (!server.lock.alone()) return null;
            if (q.running) |r| if (now -| r.since >= hangs) spawn.signalGroup(r.pid, .KILL);
        }
        if (now < q.due orelse return null) return null;
        q.due = null;
        q.start(server, now) catch |err| {
            q.later(now);
            return err;
        };
        return null;
    }

    /// When `work` has something to do that nobody will tell us about.
    pub fn next(q: *const Panel, server: *const Server) ?u64 {
        if (q.is == .lock) {
            if (!server.lock.alone()) return null;
            // Again and again until it is gone: it was told to go, and that takes no time.
            if (q.running) |r| return r.since + hangs;
        }
        return q.due;
    }

    fn start(q: *Panel, server: *Server, now: u64) !void {
        if (q.is == .parts) return q.launch(now, null);
        const pair = try sys.socketPair();
        {
            errdefer sys.close(pair[1]);
            const c = try server.connect(pair[0]);
            if (q.is == .panel) c.is_panel = true else c.is_lock = true;
        }
        defer sys.close(pair[1]);
        try q.launch(now, pair[1]);
    }

    /// `line`: its own to us.
    fn launch(q: *Panel, now: u64, line: ?sys.fd_t) !void {
        var buf: [16]u8 = undefined;
        var own: [6]spawn.Var = undefined;
        own[0..2].* = .{ session, .{ .name = "RYO_JUST_BEGAN", .value = if (q.first) "1" else "0" } };
        var n: usize = 2;
        // The parts aren't told where windows go: libpulse would look for the older apps' server, and so start it.
        if (line) |fd| {
            own[n..][0..2].* = .{
                .{ .name = "WAYLAND_DISPLAY", .value = q.display },
                .{ .name = "WAYLAND_SOCKET", .value = std.fmt.bufPrint(&buf, "{d}", .{fd}) catch unreachable },
            };
            n += 2;
            if (q.older) |x| {
                own[n..][0..2].* = .{ .{ .name = "DISPLAY", .value = x }, no_parent };
                n += 2;
            }
        } else {
            // ryo-start ends with us, however we end: the next one of us starts one of its own.
            own[n] = .{ .name = "RYO_STARTER", .value = std.fmt.bufPrint(&buf, "{d}", .{std.os.linux.getpid()}) catch unreachable };
            n += 1;
        }
        const pid = try spawn.spawn(q.path, &.{q.path}, .{
            .environ = q.environ,
            .stdout = 1,
            .stderr = 2,
            .own_group = true,
            .remove = &.{ "DISPLAY", "WAYLAND_DISPLAY", "WAYLAND_SOCKET" },
            .set = own[0..n],
            .keep = if (line) |fd| &.{fd} else &.{},
        });
        errdefer {
            spawn.signalGroup(pid, .KILL);
            _ = spawn.wait(pid) catch {};
        }
        const fd = try spawn.exitFd(pid);
        q.running = .{ .pid = pid, .fd = fd, .since = now };
        q.first = false;
    }

    fn later(q: *Panel, now: u64) void {
        q.due = now + waits[@min(q.fails, waits.len - 1)] * std.time.ns_per_ms;
        q.fails += 1;
    }

    /// It ended. What it started lives on.
    pub fn ended(q: *Panel, now: u64) ?spawn.Exit {
        const r = q.running orelse return null;
        q.running = null;
        const exit = spawn.wait(r.pid) catch null;
        sys.close(r.fd);
        const good = if (exit) |e| e.success() else false;
        // A lock that ended well did its work, and the next one comes at once.
        if (now -| r.since > long or (q.is == .lock and good)) q.fails = 0;
        if (q.is == .lock and good) q.due = now else q.later(now);
        return exit;
    }
};

test "a panel that ends is started again, later each time" {
    const t = std.testing;
    const bin = if (spawn.runnable("/bin/true")) "/bin/true" else "/usr/bin/true";
    var server: Server = try .init(t.allocator, .{ .width = 64, .height = 64 }, .{ .layout = "us" });
    defer server.deinit();
    var q: Panel = .{ .path = bin, .environ = .empty, .display = "x" };
    var now: u64 = 1000;
    var last: u64 = 0;
    for (0..3) |i| {
        try t.expectEqual(null, q.work(&server, now));
        try t.expectEqual(i + 1, server.clients.items.len);
        try t.expect(server.clients.items[i].is_panel);
        var fds = [_]std.os.linux.pollfd{.{ .fd = q.running.?.fd, .events = std.os.linux.POLL.IN, .revents = 0 }};
        try sys.poll(&fds, 5 * std.time.ns_per_s);
        // Not started twice.
        try t.expectEqual(null, q.work(&server, now + 1 << 40));
        try t.expect(q.ended(now).?.success());
        const wait = q.due.? - now;
        try t.expect(wait > last);
        last = wait;
        try t.expectEqual(null, q.work(&server, now + wait - 1));
        try t.expect(q.running == null);
        now = q.due.?;
    }
    // The one for the parts gets no line to the windows, and doesn't hear of any.
    const files = zui.os.private_file;
    const dir = try files.testing_dir.make("ryo-parts");
    defer files.testing_dir.removeTree(dir.slice()) catch {};
    const script = try sys.Path.join(&.{ dir.slice(), "start" });
    try files.replace(script.slice(), "#!/bin/sh\nenv >\"$0.env\"\n");
    _ = try sys.check(std.os.linux.chmod(script.z(), 0o700));
    const block = [_:null]?[*:0]const u8{ "DISPLAY=:9", "WAYLAND_DISPLAY=y", "XDG_RUNTIME_DIR=/x" };
    var parts: Panel = .{ .is = .parts, .path = script.z(), .environ = .{ .block = &block }, .display = "x", .older = ":9" };
    try t.expectEqual(null, parts.work(&server, now));
    try t.expectEqual(3, server.clients.items.len);
    var fds = [_]std.os.linux.pollfd{.{ .fd = parts.running.?.fd, .events = std.os.linux.POLL.IN, .revents = 0 }};
    try sys.poll(&fds, 5 * std.time.ns_per_s);
    try t.expect(parts.ended(now).?.success());
    const told = try files.readAlloc(t.allocator, (try sys.Path.join(&.{ dir.slice(), "start.env" })).z(), 4096, null);
    defer t.allocator.free(told);
    try t.expect(std.mem.find(u8, told, "DISPLAY") == null and std.mem.find(u8, told, "XDG_RUNTIME_DIR=/x") != null);
    q.path = "/nothing/here";
    try t.expect(q.work(&server, now) != null);
    try t.expect(q.due.? > now);
    q.running = null;
}
