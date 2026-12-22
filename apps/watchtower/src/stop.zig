//! Closing an app or a process: asked nicely (SIGTERM), or stopped at once (SIGKILL).

const std = @import("std");
const zui = @import("zui");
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
        if (q.alive and q.pid == p.parent) break q;
    } else return true;
    return by.app != p.app or (by.wrapper and !std.mem.eql(u8, p.name, "xdg-dbus-proxy"));
}

/// Tells one process, if it is still the one it was.
pub fn tell(p: *const Item, force: bool) sys.Error!void {
    const fd: linux.fd_t = @intCast(sys.check(linux.pidfd_open(@intCast(p.pid), 0)) catch return error.NotFound);
    defer sys.close(fd);
    // The number may be another process's by now: the descriptor holds on to one, and its start
    // says which.
    var path: [40]u8 = undefined;
    const st = sys.open(std.fmt.bufPrintSentinel(&path, "/proc/{d}/stat", .{p.pid}, 0) catch unreachable, .{ .CLOEXEC = true }, 0) catch return error.NotFound;
    defer sys.close(st);
    var buf: [1024]u8 = undefined;
    const n = try sys.read(st, &buf);
    const id = @import("read.zig").idOf(p.pid, buf[0..n]) orelse return error.NotFound;
    if (id != p.id) return error.NotFound;
    _ = try sys.check(linux.pidfd_send_signal(fd, if (force) .KILL else .TERM, null, 0));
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
