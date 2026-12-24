//! A file a person or another program may change at any time, and a watch on it.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

pub const File = struct {
    path: sys.Path,
    /// Readable when something happened in its folder, or -1.
    watch: sys.fd_t = -1,

    /// More than this isn't for us.
    const most = 256 << 10;

    /// `chosen`, or `name` in `~/.config/ryo`. Null: there is no such place.
    pub fn find(env: sys.Environ, chosen: ?[*:0]const u8, name: []const u8) (sys.Error || error{NameTooLong})!?File {
        var f: File = .{
            .path = if (chosen) |path|
                try sys.Path.from(std.mem.span(path))
            else folder: {
                const at = try sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "ryo") orelse return null;
                // Made now, so that a file that comes later is noticed.
                sys.makePath(at.slice(), 0o700) catch {};
                break :folder try sys.Path.join(&.{ at.slice(), name });
            },
        };
        const whole = f.path.slice();
        const cut = std.mem.findScalarLast(u8, whole, '/');
        const at = if (cut) |i| try sys.Path.from(if (i == 0) "/" else whole[0..i]) else try sys.Path.from(".");
        const fd: sys.fd_t = @intCast(sys.check(linux.inotify_init1(linux.IN.CLOEXEC | linux.IN.NONBLOCK)) catch return f);
        // The folder and not the file: many programs save by putting a new file in its place.
        _ = sys.check(linux.inotify_add_watch(fd, at.z(), linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO | linux.IN.MOVED_FROM | linux.IN.DELETE)) catch {
            sys.close(fd);
            return f;
        };
        f.watch = fd;
        return f;
    }

    pub fn close(f: *File) void {
        if (f.watch >= 0) sys.close(f.watch);
        f.watch = -1;
    }

    /// Something happened in the folder; it is worth reading again. Takes note of it.
    pub fn stirred(f: *const File) void {
        var buf: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;
        while (true) {
            const n = linux.read(f.watch, &buf, buf.len);
            if (linux.errno(n) != .SUCCESS or n == 0) return;
        }
    }

    /// What it says, or null: there is none.
    pub fn read(f: *const File, gpa: Allocator) error{ OutOfMemory, Unreadable }!?[:0]u8 {
        const text = zui.os.private_file.readAlloc(gpa, f.path.z(), most, null) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.NotFound => null,
            else => error.Unreadable,
        };
        defer gpa.free(text);
        return try gpa.dupeSentinel(u8, text, 0);
    }
};

test "a new file in the place of the old one is noticed" {
    const t = std.testing;
    const private_file = zui.os.private_file;
    const dir = try private_file.testing_dir.make("ryo-file");
    defer private_file.testing_dir.removeTree(dir.slice()) catch {};
    const path = try sys.Path.join(&.{ dir.slice(), "a.zon" });
    var f = (try File.find(undefined, path.z(), "")).?;
    defer f.close();
    try t.expectEqual(null, try f.read(t.allocator));
    try private_file.replace(path.slice(), ".{}");
    var fds = [_]linux.pollfd{.{ .fd = f.watch, .events = linux.POLL.IN, .revents = 0 }};
    try sys.poll(&fds, 0);
    try t.expect(fds[0].revents != 0);
    f.stirred();
    fds[0].revents = 0;
    try sys.poll(&fds, 0);
    try t.expectEqual(0, fds[0].revents);
    const text = (try f.read(t.allocator)).?;
    defer t.allocator.free(text);
    try t.expectEqualStrings(".{}", text);
}
