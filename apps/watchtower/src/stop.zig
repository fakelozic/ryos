//! Closing an app or a process: asked nicely (SIGTERM), or stopped at once (SIGKILL). Holding it
//! still (SIGSTOP), letting it go on, and its priority.

const std = @import("std");
const zui = @import("zui");
const facts = @import("facts.zig");
const model = @import("model.zig");
const sys = zui.os.sys;
const linux = std.os.linux;
const Item = model.Item;

/// The processes to tell. Asked nicely, an app's first ones: they close the rest themselves.
/// Stopped, all of them.
pub fn targets(m: *const model.Model, item: *const Item, force: bool, a: std.mem.Allocator) error{OutOfMemory}![]*Item {
    var out: std.ArrayList(*Item) = .empty;
    if (item.app != null) {
        if (item.alive) try out.append(a, @constCast(item));
        return out.items;
    }
    for (m.procs.items) |p| {
        if (p.alive and p.app == item and (force or leads(m, p))) try out.append(a, p);
    }
    return out.items;
}

/// Nothing else of its app started it. What only wraps another (bubblewrap, round Flatpak's apps)
/// wouldn't pass the word on: what it started leads.
pub fn leads(m: *const model.Model, p: *const Item) bool {
    if (p.wrapper) return false;
    const by = for (m.procs.items) |q| {
        if (q.alive and q.pid == p.now.parent) break q;
    } else return true;
    return by.app != p.app or (by.wrapper and !std.mem.eql(u8, p.now.name, "xdg-dbus-proxy"));
}

/// Tells one process, if it is still the one it was.
pub fn tell(p: *const Item, force: bool) sys.Error!void {
    return send(p, if (force) .KILL else .TERM);
}

fn send(p: *const Item, sig: linux.SIG) sys.Error!void {
    const fd = try grab(p);
    defer sys.close(fd);
    _ = try sys.check(linux.pidfd_send_signal(fd, sig, null, 0));
}

/// A descriptor that holds on to the process. The number may be another's by now: the start says
/// which.
fn grab(p: *const Item) sys.Error!linux.fd_t {
    const fd: linux.fd_t = @intCast(sys.check(linux.pidfd_open(@intCast(p.pid), 0)) catch return error.NotFound);
    errdefer sys.close(fd);
    try same(p);
    return fd;
}

fn same(p: *const Item) sys.Error!void {
    var path: [40]u8 = undefined;
    const st = sys.open(std.fmt.bufPrintSentinel(&path, "/proc/{d}/stat", .{p.pid}, 0) catch unreachable, .{ .CLOEXEC = true }, 0) catch return error.NotFound;
    defer sys.close(st);
    var buf: [1024]u8 = undefined;
    const n = try sys.read(st, &buf);
    const id = @import("read.zig").idOf(p.pid, buf[0..n]) orelse return error.NotFound;
    if (id != p.id) return error.NotFound;
}

/// What can be done to a process that goes on living.
pub const Change = union(enum) { pause, wake, nice: i8 };

/// How many did it, and how many Linux kept from us.
pub const Done = struct { did: u32 = 0, refused: u32 = 0 };

/// Does it to a process, or to all of an app's; never to Watchtower itself, which couldn't wake up
/// again.
pub fn change(m: *const model.Model, item: *const Item, what: Change, a: std.mem.Allocator) error{OutOfMemory}!Done {
    var done: Done = .{};
    for (try targets(m, item, true, a)) |p| {
        if (what != .nice and p.pid == linux.getpid()) continue;
        const did = switch (what) {
            .pause => send(p, .STOP),
            .wake => send(p, .CONT),
            .nice => |n| setNice(p, n),
        };
        if (did) |_| done.did += 1 else |e| done.refused += @intFromBool(e != error.NotFound);
    }
    return done;
}

/// Linux keeps this for each thread. The ones that are as the first follow it; one that chose
/// something of its own keeps that.
fn setNice(p: *const Item, nice: i8) sys.Error!void {
    const fd = try grab(p);
    defer sys.close(fd);
    const was = try niceOf(p.pid);
    try setOne(p.pid, nice);
    var path: [40]u8 = undefined;
    if (facts.Folder.at(std.fmt.bufPrint(&path, "/proc/{d}/task", .{p.pid}) catch unreachable)) |opened| {
        var dir = opened;
        defer dir.close();
        while (dir.next()) |name| {
            const id = std.fmt.parseInt(u32, name, 10) catch continue;
            if (id != p.pid and (niceOf(id) catch continue) == was) setOne(id, nice) catch {};
        }
    }
    // No descriptor can be named here, only a number: it was still the same one after, too.
    try same(p);
}

/// Linux gives 20 less it: 1 to 40.
fn niceOf(id: u32) sys.Error!i8 {
    return 20 - @as(i8, @intCast(try sys.check(linux.syscall2(.getpriority, 0, id))));
}
fn setOne(id: u32, nice: i8) sys.Error!void {
    _ = try sys.check(linux.syscall3(.setpriority, 0, id, @bitCast(@as(isize, nice))));
}

test "an app is closed by its first process, a boxed one by what is in the box" {
    var m: model.Model = try .init(std.testing.allocator);
    defer m.deinit();
    const app = try m.add(&m.apps, .{ .id = 1, .name = "Notes" });
    _ = try m.add(&m.procs, .{ .id = 2, .name = "bwrap", .pid = 10, .parent = 1, .app = app, .wrapper = true });
    _ = try m.add(&m.procs, .{ .id = 3, .name = "xdg-dbus-proxy", .pid = 11, .parent = 10, .app = app });
    _ = try m.add(&m.procs, .{ .id = 4, .name = "notes", .pid = 12, .parent = 10, .app = app });
    _ = try m.add(&m.procs, .{ .id = 5, .name = "notes-page", .pid = 13, .parent = 12, .app = app });
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const nice = try targets(&m, app, false, arena.allocator());
    try std.testing.expectEqual(@as(usize, 1), nice.len);
    try std.testing.expectEqual(@as(u32, 12), nice[0].pid);
    try std.testing.expectEqual(@as(usize, 4), (try targets(&m, app, true, arena.allocator())).len);
}

test "a process is told, and never another that has its number" {
    const pid = try zui.os.spawn.spawn("/usr/bin/sleep", &.{ "sleep", "30" }, .{ .environ = .{ .block = &.{} } });
    var buf: [1024]u8 = undefined;
    var path: [40]u8 = undefined;
    const stat = try zui.os.private_file.read(try std.fmt.bufPrintSentinel(&path, "/proc/{d}/stat", .{pid}, 0), &buf);
    const id = @import("read.zig").idOf(@intCast(pid), stat).?;
    // The same number, started at another time.
    try std.testing.expectError(error.NotFound, tell(&.{ .id = id + (1 << 22), .name = "sleep", .pid = @intCast(pid) }, true));
    try std.testing.expectEqual(null, try zui.os.spawn.tryWait(pid));
    try tell(&.{ .id = id, .name = "sleep", .pid = @intCast(pid) }, false);
    _ = try zui.os.spawn.wait(pid);
    try std.testing.expectError(error.NotFound, tell(&.{ .id = id, .name = "sleep", .pid = @intCast(pid) }, false));
}

fn stateOf(pid: u32) !u8 {
    var buf: [1024]u8 = undefined;
    const t = facts.slurp(&buf, "/proc/{d}/stat", .{pid}) orelse return error.Gone;
    return t[std.mem.findScalarLast(u8, t, ')').? + 2];
}

fn itself(pid: u32) !Item {
    var buf: [1024]u8 = undefined;
    const t = facts.slurp(&buf, "/proc/{d}/stat", .{pid}) orelse return error.Gone;
    return .{ .id = @import("read.zig").idOf(pid, t).?, .name = "sleep", .pid = pid };
}

test "an app is held still, goes on, and goes slower; Watchtower itself isn't held" {
    const spawn = zui.os.spawn;
    var m: model.Model = try .init(std.testing.allocator);
    defer m.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const app = try m.add(&m.apps, .{ .id = 1, .name = "Made up" });
    var pids: [2]linux.pid_t = undefined;
    for (&pids) |*p| p.* = try spawn.spawn("/usr/bin/sleep", &.{ "sleep", "30" }, .{ .environ = .{ .block = &.{} } });
    defer for (pids) |p| {
        spawn.kill(p);
        _ = spawn.wait(p) catch {};
    };
    for (pids ++ .{linux.getpid()}) |p| {
        var i = try itself(@intCast(p));
        i.app = app;
        _ = try m.add(&m.procs, i);
    }
    const a = arena.allocator();
    try std.testing.expectEqual(Done{ .did = 2 }, try change(&m, app, .pause, a));
    for (pids) |p| {
        for (0..100) |_| if (try stateOf(@intCast(p)) != 'T') sys.sleepNs(std.time.ns_per_ms);
        try std.testing.expectEqual('T', try stateOf(@intCast(p)));
    }
    try std.testing.expectEqual(Done{ .did = 2 }, try change(&m, app, .wake, a));
    for (pids) |p| {
        for (0..100) |_| if (try stateOf(@intCast(p)) == 'T') sys.sleepNs(std.time.ns_per_ms);
        try std.testing.expect(try stateOf(@intCast(p)) != 'T');
    }
    // One of them, by itself.
    const one = m.procs.items[0];
    const was = try niceOf(one.pid);
    try std.testing.expectEqual(Done{ .did = 1 }, try change(&m, one, .{ .nice = 19 }, a));
    try std.testing.expectEqual(@as(i8, 19), try niceOf(one.pid));
    try std.testing.expectEqual(was, try niceOf(m.procs.items[1].pid));
    // Back up isn't allowed without admin rights, unless the limit says so.
    var limit: linux.rlimit = undefined;
    _ = linux.getrlimit(.NICE, &limit);
    if (linux.geteuid() != 0 and limit.cur == 0) try std.testing.expectEqual(Done{ .refused = 1 }, try change(&m, one, .{ .nice = 0 }, a));
    // Another that has its number is left alone.
    one.id += 1 << 22;
    try std.testing.expectEqual(Done{}, try change(&m, one, .pause, a));
    try std.testing.expectError(error.NotFound, setNice(one, 19));
}

test "a priority is for all threads, but not those that chose their own" {
    const T = struct {
        fn run(id: *std.atomic.Value(u32), stop: *std.atomic.Value(bool), nice: ?i8) void {
            if (nice) |n| setOne(@intCast(linux.gettid()), n) catch {};
            id.store(@intCast(linux.gettid()), .release);
            while (!stop.load(.acquire)) sys.sleepNs(std.time.ns_per_ms);
        }
    };
    // From where the tests run: Linux only lets it go lower.
    const from = try niceOf(@intCast(linux.getpid()));
    if (from > 16) return error.SkipZigTest;
    // In a child: this test's own priority couldn't come back.
    const child: i32 = @bitCast(@as(u32, @truncate(linux.fork())));
    if (child == 0) {
        var stop: std.atomic.Value(bool) = .init(false);
        var ids: [2]std.atomic.Value(u32) = @splat(.init(0));
        for (&ids, [_]?i8{ null, from + 3 }) |*id, n| _ = std.Thread.spawn(.{}, T.run, .{ id, &stop, n }) catch linux.exit_group(9);
        for (&ids) |*id| while (id.load(.acquire) == 0) sys.sleepNs(std.time.ns_per_ms);
        const me = itself(@intCast(linux.getpid())) catch linux.exit_group(8);
        setNice(&me, from + 2) catch linux.exit_group(7);
        const good = (niceOf(me.pid) catch 0) == from + 2 and (niceOf(ids[0].load(.acquire)) catch 0) == from + 2 and (niceOf(ids[1].load(.acquire)) catch 0) == from + 3;
        linux.exit_group(if (good) 0 else 1);
    }
    try std.testing.expect((try zui.os.spawn.wait(child)).success());
}
