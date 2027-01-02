//! How an app's window came to its end, and whether that is a fault. At each log-out the desktop goes away under every open
//! window. That is nobody's fault, and the log of what broke (Crashes) must not fill with it.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;

/// So long the desktop may take to be gone altogether once it has hung up. One that is still there then, hung up on
/// this app alone, and that is a fault.
const patience = 300 * std.time.ns_per_ms;
const slice = 10 * std.time.ns_per_ms;

/// For the end of `main`: `try shared.ended.by("buzz", env, loop.run(&m))`. Only a fault comes back as an error.
pub fn by(app: []const u8, env: sys.Environ, ran: anytype) !void {
    ran catch |e| {
        if (!gone(env, e)) return e;
        var buf: [100]u8 = undefined;
        note(env, std.fmt.bufPrint(&buf, "{s}: the desktop closed\n", .{app}) catch return);
    };
}

/// Whether a window ended with `e` because there is no desktop any more.
pub fn gone(env: sys.Environ, e: anyerror) bool {
    switch (e) {
        error.Closed, error.ConnectionResetByPeer, error.BrokenPipe => {},
        else => return false,
    }
    const until = sys.monoNs() + patience;
    while (there(env)) {
        if (sys.monoNs() >= until) return false;
        sys.sleepNs(slice);
    }
    return true;
}

/// Whether somebody still listens where windows are made.
fn there(env: sys.Environ) bool {
    const name = env.get("WAYLAND_DISPLAY") orelse return false;
    const path = (if (name.len > 0 and name[0] == '/') sys.Path.from(name) else sys.Path.join(&.{ env.folder("XDG_RUNTIME_DIR") orelse return false, name })) catch return false;
    var at: linux.sockaddr.un = .{ .path = @splat(0) };
    if (path.slice().len >= at.path.len) return false;
    @memcpy(at.path[0..path.slice().len], path.slice());
    const fd: sys.fd_t = @intCast(sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0)) catch return false);
    defer sys.close(fd);
    return switch (linux.errno(linux.connect(fd, @ptrCast(&at), @sizeOf(linux.sockaddr.un)))) {
        // Full, but somebody is there.
        .SUCCESS, .AGAIN => true,
        else => false,
    };
}

/// A line that is no complaint. The log is told so: what nobody marked counts as a fault (`ryo-faults`).
pub fn note(env: sys.Environ, line: []const u8) void {
    var buf: [4500]u8 = undefined;
    sys.writeAll(2, marked(toLog(env, 2), line, &buf)) catch {};
}

/// `line` as the log wants it when it isn't a complaint: systemd takes a number in front of it as how bad it is, 5 is "normal".
pub fn marked(log: bool, line: []const u8, buf: []u8) []const u8 {
    return if (log) std.fmt.bufPrint(buf, "<5>{s}", .{line}) catch line else line;
}

/// Whether what goes to `fd` comes into the system's log, and not before somebody at a terminal: systemd says which file that is.
pub fn toLog(env: sys.Environ, fd: sys.fd_t) bool {
    const device, const file = std.mem.cutScalar(u8, env.get("JOURNAL_STREAM") orelse return false, ':') orelse return false;
    var s: linux.Statx = undefined;
    _ = sys.check(linux.statx(fd, "", linux.AT.EMPTY_PATH, .{ .INO = true }, &s)) catch return false;
    const dev = std.fmt.parseInt(u64, device, 10) catch return false;
    const ino = std.fmt.parseInt(u64, file, 10) catch return false;
    return ino == s.ino and dev == number(s.dev_major, s.dev_minor);
}
/// How glibc puts the two halves of a device's number together.
fn number(major: u64, minor: u64) u64 {
    return (major & 0xfff) << 8 | (major & ~@as(u64, 0xfff)) << 32 | minor & 0xff | (minor & ~@as(u64, 0xff)) << 12;
}

const t = std.testing;

test "the desktop that went away is no fault, and one that hung up on us alone is" {
    const testing_dir = zui.os.private_file.testing_dir;
    const dir = try testing_dir.make("ryo-ended");
    defer testing_dir.removeTree(dir.slice()) catch {};
    var line: [300]u8 = undefined;
    const block = [_:null]?[*:0]const u8{ (try std.fmt.bufPrintSentinel(&line, "XDG_RUNTIME_DIR={s}", .{dir.slice()}, 0)).ptr, "WAYLAND_DISPLAY=ryo-9" };
    const env: sys.Environ = .{ .block = &block };
    try by("app", env, @as(anyerror!void, {}));
    try t.expect(gone(env, error.Closed) and gone(env, error.ConnectionResetByPeer));
    // Anything else is always one.
    try t.expect(!gone(env, error.Protocol));
    try t.expectError(error.OutOfMemory, by("app", env, @as(anyerror!void, error.OutOfMemory)));

    var at: linux.sockaddr.un = .{ .path = @splat(0) };
    const path = try sys.Path.join(&.{ dir.slice(), "ryo-9" });
    @memcpy(at.path[0..path.slice().len], path.slice());
    const fd: sys.fd_t = @intCast(try sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0)));
    defer sys.close(fd);
    _ = try sys.check(linux.bind(fd, @ptrCast(&at), @sizeOf(linux.sockaddr.un)));
    _ = try sys.check(linux.listen(fd, 8));
    try t.expect(!gone(env, error.Closed));
    try t.expectError(error.Closed, by("app", env, @as(anyerror!void, error.Closed)));
    // It closes a moment later than its windows.
    const slow = try std.Thread.spawn(.{ .stack_size = 1 << 20 }, struct {
        fn stop(s: sys.fd_t) void {
            sys.sleepNs(50 * std.time.ns_per_ms);
            _ = linux.shutdown(s, linux.SHUT.RDWR);
        }
    }.stop, .{fd});
    defer slow.join();
    try t.expect(gone(env, error.Closed));
}

test "only the system's log is told that a line is no complaint" {
    const pair = try sys.socketPair();
    defer for (pair) |fd| sys.close(fd);
    var s: linux.Statx = undefined;
    _ = try sys.check(linux.statx(pair[0], "", linux.AT.EMPTY_PATH, .{ .INO = true }, &s));
    var line: [80]u8 = undefined;
    const block = [_:null]?[*:0]const u8{(try std.fmt.bufPrintSentinel(&line, "JOURNAL_STREAM={d}:{d}", .{ number(s.dev_major, s.dev_minor), s.ino }, 0)).ptr};
    const env: sys.Environ = .{ .block = &block };
    try t.expect(toLog(env, pair[0]));
    // A pipe or a terminal in its place, and no systemd at all.
    try t.expect(!toLog(env, pair[1]));
    const none = [_:null]?[*:0]const u8{"HOME=/"};
    try t.expect(!toLog(.{ .block = &none }, pair[0]));
    const odd = [_:null]?[*:0]const u8{"JOURNAL_STREAM=8:x"};
    try t.expect(!toLog(.{ .block = &odd }, pair[0]));
    var buf: [40]u8 = undefined;
    try t.expectEqualStrings("<5>app: done\n", marked(true, "app: done\n", &buf));
    try t.expectEqualStrings("app: done\n", marked(false, "app: done\n", &buf));
}
