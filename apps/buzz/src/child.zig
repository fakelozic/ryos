//! Other programs that Files asks for something, and waits for on a thread of its own.

const std = @import("std");
const zui = @import("zui");

const linux = std.os.linux;
const spawn = zui.os.spawn;
const sys = zui.os.sys;
const ms = std.time.ns_per_ms;

/// Told of what the program writes, as it comes. False: it is to be ended.
pub const Hear = struct {
    ctx: *anyopaque,
    /// Called at least every 100 ms, with nothing when there is nothing new.
    hear: *const fn (ctx: *anyopaque, new: []const u8) bool,
};

/// What a program writes, if it is there and ends well. One that takes longer than ten seconds, or
/// says too much, is ended; so is one that `stop` ends.
pub fn output(a: std.mem.Allocator, env: sys.Environ, stop: ?*const std.atomic.Value(bool), name: []const u8, args: []const [:0]const u8) ![]const u8 {
    var said: Said = .{ .a = a, .until = sys.monoNs() + 10 * std.time.ns_per_s, .stop = stop };
    try run(env, name, args, .{ .ctx = &said, .hear = Said.hear });
    return said.out.items;
}
const Said = struct {
    a: std.mem.Allocator,
    out: std.ArrayList(u8) = .empty,
    until: u64,
    stop: ?*const std.atomic.Value(bool),

    fn hear(ctx: *anyopaque, new: []const u8) bool {
        const s: *Said = @ptrCast(@alignCast(ctx));
        if (s.stop) |x| if (x.load(.monotonic)) return false;
        s.out.appendSlice(s.a, new) catch return false;
        return s.out.items.len < 1 << 20 and sys.monoNs() < s.until;
    }
};

/// Runs a program to its end, in English. An error: it isn't there, `h` ended it, or it says that it failed.
pub fn run(env: sys.Environ, name: []const u8, args: []const [:0]const u8, h: Hear) !void {
    const path = spawn.onPath(env, name) orelse return error.NotFound;
    var argv: [16][*:0]const u8 = undefined;
    argv[0] = path.z();
    for (args, argv[1..][0..args.len]) |x, *y| y.* = x;
    var ends: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.pipe2(&ends, .{ .CLOEXEC = true }));
    defer sys.close(ends[0]);
    const pid = pid: {
        defer sys.close(ends[1]);
        break :pid try spawn.spawn(path.z(), argv[0 .. args.len + 1], .{ .environ = env, .stdout = ends[1], .set = &.{.{ .name = "LC_ALL", .value = "C.UTF-8" }} });
    };
    var buf: [4096]u8 = undefined;
    const whole = while (true) {
        var fds = [_]linux.pollfd{.{ .fd = ends[0], .events = linux.POLL.IN, .revents = 0 }};
        sys.poll(&fds, 100 * ms) catch break false;
        const n = if (fds[0].revents == 0) 0 else sys.read(ends[0], &buf) catch break false;
        if (n == 0 and fds[0].revents != 0) break true;
        if (!h.hear(h.ctx, buf[0..n])) break false;
    };
    if (!whole) spawn.kill(pid);
    const exit = try spawn.wait(pid);
    if (!whole or !exit.success()) return error.Failed;
}
