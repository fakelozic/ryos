//! Tells when something in a folder changed (inotify). Only a hint: a folder that can't be watched, on a
//! network disk for one, is just not told about, and files are looked at again when they matter.

const std = @import("std");
const zui = @import("zui");

const linux = std.os.linux;
const sys = zui.os.sys;

const Watch = @This();

gpa: std.mem.Allocator,
/// Readable when something happened; null where inotify isn't to be had.
fd: ?sys.fd_t,
/// The folders watched, by inotify's number for each. Owned.
folders: std.AutoArrayHashMapUnmanaged(i32, []const u8) = .empty,

const mask = linux.IN.CREATE | linux.IN.DELETE | linux.IN.MOVED_FROM | linux.IN.MOVED_TO | linux.IN.CLOSE_WRITE | linux.IN.ONLYDIR;

pub fn init(gpa: std.mem.Allocator) Watch {
    const rc = sys.check(linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC));
    return .{ .gpa = gpa, .fd = if (rc) |fd| @intCast(fd) else |_| null };
}

pub fn deinit(w: *Watch) void {
    if (w.fd) |fd| sys.close(fd);
    for (w.folders.values()) |f| w.gpa.free(f);
    w.folders.deinit(w.gpa);
    w.* = undefined;
}

/// Watches just the folders in `wanted` (paths from "/").
pub fn set(w: *Watch, wanted: *const std.StringArrayHashMapUnmanaged(void)) void {
    const fd = w.fd orelse return;
    var i = w.folders.count();
    while (i > 0) {
        i -= 1;
        if (wanted.contains(w.folders.values()[i])) continue;
        _ = linux.inotify_rm_watch(fd, w.folders.keys()[i]);
        w.drop(i);
    }
    for (wanted.keys()) |path| if (!w.has(path)) w.add(fd, path) catch {};
}

fn has(w: *const Watch, path: []const u8) bool {
    for (w.folders.values()) |f| if (std.mem.eql(u8, f, path)) return true;
    return false;
}

fn drop(w: *Watch, i: usize) void {
    w.gpa.free(w.folders.values()[i]);
    w.folders.swapRemoveAt(i);
}

fn add(w: *Watch, fd: sys.fd_t, path: []const u8) !void {
    const p = try sys.Path.from(path);
    try w.folders.ensureUnusedCapacity(w.gpa, 1);
    const mine = try w.gpa.dupe(u8, path);
    errdefer w.gpa.free(mine);
    const wd: i32 = @intCast(try sys.check(linux.inotify_add_watch(fd, p.z(), mask)));
    // Two paths can lead to one folder: the later one is told about.
    const old = w.folders.fetchPutAssumeCapacity(wd, mine);
    if (old) |o| w.gpa.free(o.value);
}

/// Puts the folders something changed in into `out` (their paths are copied with its allocator, `gpa`).
/// When inotify lost count, that is all of them.
pub fn take(w: *Watch, gpa: std.mem.Allocator, out: *std.StringArrayHashMapUnmanaged(void)) void {
    const fd = w.fd orelse return;
    var buf: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;
    while (true) {
        const n = sys.read(fd, &buf) catch return;
        if (n == 0) return;
        var at: usize = 0;
        while (at + @sizeOf(linux.inotify_event) <= n) {
            const e: *const linux.inotify_event = @ptrCast(@alignCast(&buf[at]));
            at += @sizeOf(linux.inotify_event) + e.len;
            if (e.mask & linux.IN.Q_OVERFLOW != 0) {
                for (w.folders.values()) |f| note(gpa, out, f);
                continue;
            }
            const i = w.folders.getIndex(e.wd) orelse continue;
            note(gpa, out, w.folders.values()[i]);
            // The folder itself is gone, and its watch with it.
            if (e.mask & linux.IN.IGNORED != 0) w.drop(i);
        }
    }
}

fn note(gpa: std.mem.Allocator, out: *std.StringArrayHashMapUnmanaged(void), path: []const u8) void {
    if (out.contains(path)) return;
    const mine = gpa.dupe(u8, path) catch return;
    out.put(gpa, mine, {}) catch gpa.free(mine);
}

const testing = std.testing;

test "a change in a watched folder is told once, others not, and one that goes away is let go" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "a");
    try tmp.dir.createDirPath(io, "b");
    var buf: [4096]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const a = try std.fs.path.join(gpa, &.{ root, "a" });
    defer gpa.free(a);
    const b = try std.fs.path.join(gpa, &.{ root, "b" });
    defer gpa.free(b);

    var w: Watch = .init(gpa);
    defer w.deinit();
    if (w.fd == null) return error.SkipZigTest;
    var wanted: std.StringArrayHashMapUnmanaged(void) = .empty;
    defer wanted.deinit(gpa);
    try wanted.put(gpa, a, {});
    try wanted.put(gpa, "/nowhere at all", {});
    w.set(&wanted);
    try testing.expectEqual(1, w.folders.count());

    var out: std.StringArrayHashMapUnmanaged(void) = .empty;
    defer {
        for (out.keys()) |k| gpa.free(k);
        out.deinit(gpa);
    }
    w.take(gpa, &out);
    try testing.expectEqual(0, out.count());
    try tmp.dir.writeFile(io, .{ .sub_path = "a/x.md", .data = "x" });
    try tmp.dir.writeFile(io, .{ .sub_path = "a/y.md", .data = "x" });
    try tmp.dir.writeFile(io, .{ .sub_path = "b/x.md", .data = "x" });
    w.take(gpa, &out);
    try testing.expectEqual(1, out.count());
    try testing.expectEqualStrings(a, out.keys()[0]);

    // Another folder instead of this one.
    wanted.clearRetainingCapacity();
    try wanted.put(gpa, b, {});
    w.set(&wanted);
    try testing.expectEqualStrings(b, w.folders.values()[0]);
    try tmp.dir.deleteTree(io, "b");
    w.take(gpa, &out);
    try testing.expectEqual(2, out.count());
    try testing.expectEqual(0, w.folders.count());
    // Back again: it can be watched anew.
    try tmp.dir.createDirPath(io, "b");
    w.set(&wanted);
    try testing.expectEqual(1, w.folders.count());
}
