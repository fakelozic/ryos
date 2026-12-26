//! Changes who may do what with files, and can put everything back as it was.

const std = @import("std");
const zui = @import("zui");
const fs = @import("shared").fs;
const rights = @import("rights.zig");

const linux = std.os.linux;
const cwd = linux.AT.FDCWD;

/// Gives `name` in `dir` the permissions `mode`. A symlink has none and is refused.
pub fn set(dir: linux.fd_t, name: [*:0]const u8, mode: u16) fs.Error!void {
    const rc = linux.fchmodat2(dir, name, mode, linux.AT.SYMLINK_NOFOLLOW);
    if (linux.errno(rc) != .NOSYS) return void_(fs.ok(rc));
    // Linux before 6.6. The caller has looked that it is no symlink.
    return void_(fs.ok(linux.fchmodat(dir, name, mode)));
}
fn void_(rc: fs.Error!usize) fs.Error!void {
    _ = try rc;
}

/// What a file or folder inside a folder gets when that folder's permissions are applied to
/// everything in it: the same, but a file can be run only if it could be before.
pub fn within(of: u16, was: u16, folder: bool) u16 {
    const x: u16 = if (folder or rights.runs(was)) 0o777 else 0o666;
    return (was & 0o7000) | (of & x);
}

/// Gives everything inside a folder that folder's permissions, on a thread of its own, or puts it
/// all back. Symlinks and other disks are left alone.
pub const Inside = struct {
    arena: std.heap.ArenaAllocator,
    path: [:0]const u8,
    mode: u16,
    bell: zui.os.sync.Bell,
    /// What was changed, in that order.
    was: std.ArrayList(Was) = .empty,
    /// How many so far, and how many couldn't be.
    count: std.atomic.Value(usize) = .init(0),
    failed: std.atomic.Value(usize) = .init(0),
    busy: std.atomic.Value(bool) = .init(true),
    thread: ?std.Thread = null,
    undone: bool = false,

    pub const Was = struct { path: [:0]const u8, mode: u16 };

    pub fn start(j: *Inside, back: bool) !void {
        j.wait();
        j.busy.store(true, .release);
        if (back) j.undone = true;
        j.count.store(0, .monotonic);
        j.failed.store(0, .monotonic);
        errdefer j.busy.store(false, .release);
        j.thread = try std.Thread.spawn(.{ .stack_size = 8 << 20 }, work, .{ j, back });
    }
    pub fn wait(j: *Inside) void {
        if (j.thread) |t| t.join();
        j.thread = null;
    }
    pub fn deinit(j: *Inside) void {
        j.wait();
        j.arena.deinit();
    }

    fn work(j: *Inside, back: bool) void {
        if (back) j.putBack() else j.change();
        j.busy.store(false, .release);
        j.bell.ring();
    }
    fn change(j: *Inside) void {
        const top = fs.info(cwd, j.path) catch return j.miss();
        j.into(cwd, j.path, j.path, top.mnt, 0);
    }
    fn miss(j: *Inside) void {
        _ = j.failed.fetchAdd(1, .monotonic);
    }

    fn into(j: *Inside, dir: linux.fd_t, name: [:0]const u8, path: []const u8, mount: u64, deep: usize) void {
        if (deep > 200) return j.miss();
        const fd = fs.openDir(dir, name, false) catch return j.miss();
        defer fs.close(fd);
        var names: fs.Names = .{ .fd = fd };
        while (names.next() catch null) |e| {
            const i = fs.info(fd, e.name) catch continue;
            if (i.is(linux.S.IFLNK) or i.mnt != mount) continue;
            const new = within(j.mode, i.mode & 0o7777, i.isDir());
            const own = fs.joinPath(j.arena.allocator(), path, e.name) catch return j.miss();
            // One that will be closed to us is gone into before that.
            const closes = new & 0o500 != 0o500;
            if (i.isDir() and closes) j.into(fd, e.name, own, mount, deep + 1);
            j.one(fd, e.name, own, i.mode & 0o7777, new);
            if (i.isDir() and !closes) j.into(fd, e.name, own, mount, deep + 1);
        }
    }
    fn one(j: *Inside, dir: linux.fd_t, name: [:0]const u8, path: [:0]const u8, was: u16, new: u16) void {
        if (was == new) return;
        // Remembered first: what can't be put back isn't changed.
        j.was.append(j.arena.allocator(), .{ .path = path, .mode = was }) catch return j.miss();
        set(dir, name, new) catch {
            _ = j.was.pop();
            return j.miss();
        };
        _ = j.count.fetchAdd(1, .monotonic);
        j.bell.ring();
    }
    /// The last first, so that a folder is open while what is in it is put back.
    fn putBack(j: *Inside) void {
        var n = j.was.items.len;
        while (n > 0) {
            n -= 1;
            const w = j.was.items[n];
            if (set(cwd, w.path, w.mode)) |_| {
                _ = j.count.fetchAdd(1, .monotonic);
            } else |_| j.miss();
            j.bell.ring();
        }
    }
};

const testing = std.testing;

fn modeAt(path: [:0]const u8) !u16 {
    return (try fs.info(cwd, path)).mode & 0o7777;
}

test "modes: everything inside, and back again" {
    var home: @import("data_tests.zig").Home = try .init();
    defer home.deinit();
    const bell: zui.os.sync.Bell = try .open();
    defer bell.close();
    const names = [_][]const u8{ "d/plain", "d/runs", "d/in/deep", "d/in/shut/last" };
    for (names) |n| _ = try home.file(n, "x", 1);
    const outside = try home.file("outside", "x", 1);
    _ = try fs.ok(linux.symlinkat("../outside", cwd, try home.at("d/link")));
    const all = [_]struct { []const u8, u16 }{ .{ "d/plain", 0o644 }, .{ "d/runs", 0o755 }, .{ "d/in/deep", 0o600 }, .{ "d/in/shut/last", 0o644 }, .{ "d/in/shut", 0o2755 }, .{ "d/in", 0o755 }, .{ "outside", 0o644 } };
    // To each kind of mode: closed to us, readable by us alone, and open to all.
    for ([_]u16{ 0o000, 0o700, 0o777, 0o600 }) |mode| {
        for (all) |x| try set(cwd, try home.at(x[0]), x[1]);
        var j: Inside = .{ .arena = .init(testing.allocator), .path = try home.at("d"), .mode = mode, .bell = bell };
        defer j.deinit();
        try j.start(false);
        j.wait();
        try testing.expectEqual(0, j.failed.load(.monotonic));
        try testing.expect(!j.busy.load(.acquire) and bell.take());
        try testing.expectEqual(mode, try modeAt(try home.at("d/in")));
        try testing.expectEqual(mode & 0o666, try modeAt(try home.at("d/plain")));
        try testing.expectEqual(mode, try modeAt(try home.at("d/runs")));
        // Closed ones are opened for a look at what is in them.
        try set(cwd, try home.at("d/in"), 0o700);
        try testing.expectEqual(mode & 0o666, try modeAt(try home.at("d/in/deep")));
        try testing.expectEqual(0o2000 | mode, try modeAt(try home.at("d/in/shut")));
        try set(cwd, try home.at("d/in/shut"), 0o700);
        try testing.expectEqual(mode & 0o666, try modeAt(try home.at("d/in/shut/last")));
        try set(cwd, try home.at("d/in/shut"), 0o2000 | mode);
        try set(cwd, try home.at("d/in"), mode);
        try j.start(true);
        j.wait();
        try testing.expectEqual(0, j.failed.load(.monotonic));
        for (all) |x| try testing.expectEqual(x[1], try modeAt(try home.at(x[0])));
    }
    // A symlink itself is never changed, nor what it leads to.
    try testing.expect(std.meta.isError(set(cwd, try home.at("d/link"), 0o777)));
    try testing.expectEqual(0o644, try modeAt(outside));
    try testing.expectEqual(0o4755, within(0o777 & 0o755, 0o4711, false));
}
