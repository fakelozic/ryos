//! Runs a small helper program (wpctl, nmcli) and reads what it prints. The shell waits for it,
//! so only for quick commands, and never longer than the timeout: then it is killed.

const std = @import("std");
const sys = @import("sys.zig");
const linux = sys.linux;

/// Finds `name` on $PATH. An absolute path is taken as it is.
fn which(name: []const u8, out: *sys.Path) bool {
    if (name.len > 0 and name[0] == '/') {
        out.* = sys.Path.from(name) catch return false;
        return true;
    }
    var dirs = std.mem.splitScalar(u8, sys.getenv("PATH") orelse "/usr/bin:/bin", ':');
    while (dirs.next()) |d| {
        if (d.len == 0) continue;
        const path = sys.Path.join(&.{ d, name }) catch continue;
        if (linux.access(path.z(), linux.X_OK) == 0) {
            out.* = path;
            return true;
        }
    }
    return false;
}

/// Runs `argv` (argv[0] looked up on $PATH) and returns its output, cut to `out`. Null if it
/// couldn't start, failed, or took longer than `timeout_ns`.
pub fn capture(argv: []const []const u8, out: []u8, timeout_ns: u64) ?[]const u8 {
    if (argv.len == 0 or argv.len > 15) return null;
    var exe: sys.Path = undefined;
    if (!which(argv[0], &exe)) return null;
    // Copies of the arguments, NUL-terminated, made before forking.
    var storage: [1024]u8 = undefined;
    var used: usize = 0;
    var ptrs: [16:null]?[*:0]const u8 = @splat(null);
    for (argv, 0..) |a, i| {
        if (used + a.len + 1 > storage.len) return null;
        @memcpy(storage[used..][0..a.len], a);
        storage[used + a.len] = 0;
        ptrs[i] = @ptrCast(&storage[used]);
        used += a.len + 1;
    }

    var pipe: [2]sys.fd_t = undefined;
    _ = sys.check(linux.pipe2(&pipe, .{ .CLOEXEC = true })) catch return null;
    const pid_raw = linux.fork();
    if (linux.errno(pid_raw) != .SUCCESS) {
        sys.close(pipe[0]);
        sys.close(pipe[1]);
        return null;
    }
    const pid: linux.pid_t = @intCast(pid_raw);
    if (pid == 0) {
        // The child: output into the pipe, nothing in, errors nowhere. Only system calls here.
        const devnull: linux.fd_t = @intCast(linux.open("/dev/null", .{ .ACCMODE = .RDWR }, 0));
        _ = linux.dup2(devnull, 0);
        _ = linux.dup2(pipe[1], 1);
        _ = linux.dup2(devnull, 2);
        _ = linux.execve(exe.z(), &ptrs, @ptrCast(sys.environ.ptr));
        linux.exit(127);
    }
    sys.close(pipe[1]);
    defer sys.close(pipe[0]);

    const deadline = sys.monoNs() + timeout_ns;
    var len: usize = 0;
    var timed_out = false;
    while (true) {
        const now = sys.monoNs();
        if (now >= deadline) {
            timed_out = true;
            break;
        }
        var fds = [_]linux.pollfd{.{ .fd = pipe[0], .events = linux.POLL.IN, .revents = 0 }};
        sys.poll(&fds, deadline - now) catch break;
        if (fds[0].revents == 0) continue;
        var scratch: [512]u8 = undefined;
        const target = if (len < out.len) out[len..] else scratch[0..];
        const n = sys.read(pipe[0], target) catch |err| switch (err) {
            error.Interrupted => continue,
            else => break,
        };
        if (n == 0) break;
        if (len < out.len) len += n;
    }
    if (timed_out) _ = linux.kill(pid, .KILL);
    var status: i32 = 0;
    while (true) {
        const rc = linux.wait4(pid, &status, 0, null);
        if (linux.errno(rc) != .INTR) break;
    }
    if (timed_out) return null;
    // Exited normally with 0.
    const st: u32 = @bitCast(status);
    if (st & 0x7f != 0 or (st >> 8) & 0xff != 0) return null;
    return out[0..len];
}

test "a command's output comes back, a failing one gives null" {
    var buf: [64]u8 = undefined;
    const got = capture(&.{ "printf", "hi %s", "there" }, &buf, std.time.ns_per_s) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("hi there", got);
    try std.testing.expect(capture(&.{"false"}, &buf, std.time.ns_per_s) == null);
    try std.testing.expect(capture(&.{"/no/such/program"}, &buf, std.time.ns_per_s) == null);
    // Killed at the timeout.
    try std.testing.expect(capture(&.{ "sleep", "5" }, &buf, 100 * std.time.ns_per_ms) == null);
}
