//! The tests of everything that is found out about files away from the window's thread, and a folder
//! for them to play in.

const std = @import("std");
const zui = @import("zui");
const fs = @import("shared").fs;

const sys = zui.os.sys;
const linux = std.os.linux;
const testing = std.testing;
const gpa = testing.allocator;
const cwd = linux.AT.FDCWD;

test {
    _ = @import("away.zig");
    _ = @import("shrink.zig");
    _ = @import("helper.zig");
    _ = @import("thumbs_tests.zig");
    _ = @import("counts.zig");
    _ = @import("recent.zig");
    _ = @import("starred.zig");
    _ = @import("pinned.zig");
    _ = @import("details.zig");
}

/// A home of its own, on the disk the project is on.
pub const Home = struct {
    arena: std.heap.ArenaAllocator,
    path: [:0]const u8,
    env: sys.Environ,

    pub fn init() !Home {
        var h: Home = .{ .arena = .init(gpa), .path = undefined, .env = undefined };
        const a = h.arena.allocator();
        var n: u64 = undefined;
        _ = linux.getrandom(std.mem.asBytes(&n), 8, 0);
        var here: [4096]u8 = undefined;
        h.path = try a.printSentinel("{s}/.zig-cache/buzz-data-{x}", .{ try sys.currentFolder(&here), n }, 0);
        try sys.makePath(h.path, 0o755);
        const block = try a.allocSentinel(?[*:0]const u8, 1, null);
        block[0] = (try a.printSentinel("HOME={s}", .{h.path}, 0)).ptr;
        h.env = .{ .block = block };
        return h;
    }

    pub fn deinit(h: *Home) void {
        var p: fs.Progress = .{};
        var t: fs.Trouble = .{};
        var w: fs.Work = .{ .progress = &p, .trouble = &t, .buffer = &.{} };
        fs.erase(&w, cwd, h.path) catch {};
        h.arena.deinit();
    }

    pub fn at(h: *Home, rel: []const u8) ![:0]const u8 {
        return h.arena.allocator().printSentinel("{s}/{s}", .{ h.path, rel }, 0);
    }

    /// Writes a file, last changed at `mtime`, in folders made as needed.
    pub fn file(h: *Home, rel: []const u8, data: []const u8, mtime: i64) ![:0]const u8 {
        const path = try h.at(rel);
        try sys.makePath(fs.parentPath(path).?, 0o755);
        const fd = try sys.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644);
        defer sys.close(fd);
        try sys.writeAll(fd, data);
        const time: linux.timespec = .{ .sec = mtime, .nsec = 0 };
        _ = try sys.check(linux.futimens(fd, &.{ time, time }));
        return path;
    }
};

/// Waits until `fd` can be read.
pub fn ready(fd: sys.fd_t, ms: u64) !bool {
    var fds = [1]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    try sys.poll(&fds, ms * std.time.ns_per_ms);
    return fds[0].revents != 0;
}

/// How many descriptors this process has open.
pub fn openFiles() !usize {
    const fd = try sys.open("/proc/self/fd", .{ .DIRECTORY = true }, 0);
    defer sys.close(fd);
    var names: fs.Names = .{ .fd = fd };
    var n: usize = 0;
    while (try names.next()) |_| n += 1;
    return n;
}
