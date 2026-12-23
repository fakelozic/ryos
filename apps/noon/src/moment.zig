//! Wakes a program at a time on the PC's clock, not after so long: a PC that slept until then, or
//! whose clock was set, wakes it as well.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;

pub const Moment = struct {
    fd: sys.fd_t = -1,
    at: ?i64 = null,

    /// Never a time that comes: only a clock that is set wakes it then.
    const never = 1 << 36;

    pub fn init() Moment {
        const fd = sys.check(linux.timerfd_create(.REALTIME, .{ .CLOEXEC = true, .NONBLOCK = true })) catch return .{};
        var m: Moment = .{ .fd = @intCast(fd) };
        m.set(never * 1000);
        return m;
    }
    pub fn deinit(m: *Moment) void {
        if (m.fd >= 0) sys.close(m.fd);
        m.fd = -1;
    }
    /// `fd` can be read at `ms` (since 1970), or when the clock is set.
    pub fn arm(m: *Moment, ms: ?i64) void {
        const to = ms orelse never * 1000;
        if (m.at != to) m.set(to);
    }
    /// Whether the time came or the clock was set. It has to be armed again then.
    pub fn heard(m: *Moment) bool {
        if (m.fd < 0) return false;
        var buf: [8]u8 = undefined;
        // A clock that was set shows as an error of its own.
        if (linux.errno(linux.read(m.fd, &buf, buf.len)) == .AGAIN) return false;
        m.at = null;
        m.arm(null);
        return true;
    }
    fn set(m: *Moment, ms: i64) void {
        if (m.fd < 0) return;
        m.at = ms;
        const t = @max(1, ms);
        const spec: linux.itimerspec = .{ .it_interval = .{ .sec = 0, .nsec = 0 }, .it_value = .{ .sec = @intCast(@divFloor(t, 1000)), .nsec = @intCast(@mod(t, 1000) * 1_000_000) } };
        _ = linux.timerfd_settime(m.fd, .{ .ABSTIME = true, .CANCEL_ON_SET = true }, &spec, null);
    }
};

test "it wakes at a time on the clock, once" {
    var m: Moment = .init();
    defer m.deinit();
    if (m.fd < 0) return error.SkipZigTest;
    const ready = struct {
        fn f(x: *const Moment, ns: u64) !bool {
            var fds = [_]linux.pollfd{.{ .fd = x.fd, .events = linux.POLL.IN, .revents = 0 }};
            try sys.poll(&fds, ns);
            return fds[0].revents != 0;
        }
    }.f;
    try std.testing.expect(!try ready(&m, 0));
    const at: i64 = @intCast(sys.wallNs() / std.time.ns_per_ms + 30);
    m.arm(at);
    try std.testing.expect(try ready(&m, 2 * std.time.ns_per_s));
    try std.testing.expect(sys.wallNs() / std.time.ns_per_ms >= at);
    try std.testing.expect(m.heard());
    try std.testing.expect(!m.heard());
    try std.testing.expect(!try ready(&m, 20 * std.time.ns_per_ms));
}
