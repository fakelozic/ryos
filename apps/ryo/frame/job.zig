//! Another program that does something for us beside everything else: it is started, what it says is
//! gathered, and one day it has ended. The same as in the desktop (ryo-style/glow/src/job.zig in Ryokenstein).

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const linux = std.os.linux;

/// More than any of them has to say.
const most = 256 << 10;

pub const Job = struct {
    pid: spawn.pid_t = 0,
    fd: sys.fd_t = -1,
    said: std.ArrayList(u8) = .empty,

    pub fn runs(j: *const Job) bool {
        return j.fd >= 0;
    }

    /// The program is looked for where programs are, unless it is a whole path. `input`: what it is told, a password for example. False: it can't be started.
    pub fn start(j: *Job, env: sys.Environ, argv: []const [*:0]const u8, input: []const u8) bool {
        return j.startWith(env, argv, input, &.{}, &.{});
    }
    /// The same, with these in its environment too, and files it gets from us at the same numbers.
    pub fn startWith(j: *Job, env: sys.Environ, argv: []const [*:0]const u8, input: []const u8, set: []const spawn.Var, keep: []const sys.fd_t) bool {
        std.debug.assert(!j.runs());
        j.said.clearRetainingCapacity();
        const name = std.mem.span(argv[0]);
        const path = if (std.mem.findScalar(u8, name, '/') != null) sys.Path.from(name) catch return false else spawn.onPath(env, name) orelse return false;
        const pair = sys.socketPair() catch return false;
        defer sys.close(pair[1]);
        j.pid = spawn.spawn(path.z(), argv, .{ .environ = env, .stdin = pair[1], .stdout = pair[1], .stderr = 2, .own_session = true, .set = set, .keep = keep }) catch {
            sys.close(pair[0]);
            return false;
        };
        sys.writeAll(pair[0], input) catch {};
        _ = linux.shutdown(pair[0], linux.SHUT.WR);
        sys.setNonblocking(pair[0], true) catch {};
        j.fd = pair[0];
        return true;
    }

    /// Null: it isn't done yet. Then whether it went well; `said` holds what it said.
    pub fn step(j: *Job, gpa: std.mem.Allocator) ?bool {
        if (!j.runs()) return null;
        var buf: [4096]u8 = undefined;
        while (true) {
            const rc = linux.read(j.fd, &buf, buf.len);
            switch (linux.errno(rc)) {
                .SUCCESS => {},
                .INTR => continue,
                .AGAIN => return null,
                else => break,
            }
            if (rc == 0) break;
            if (j.said.items.len + rc > most) continue;
            j.said.appendSlice(gpa, buf[0..rc]) catch {};
        }
        // It has closed its end; it ends with that, or soon after.
        sys.close(j.fd);
        j.fd = -1;
        const end = spawn.wait(j.pid) catch return false;
        return end.success();
    }

    /// It goes on alone: what it says isn't heard any more.
    pub fn leave(j: *Job) void {
        if (j.runs()) sys.close(j.fd);
        j.fd = -1;
    }
    /// It isn't needed any more.
    pub fn stop(j: *Job) void {
        if (!j.runs()) return;
        spawn.signalGroup(j.pid, .KILL);
        sys.close(j.fd);
        j.fd = -1;
        _ = spawn.wait(j.pid) catch {};
    }
    pub fn deinit(j: *Job, gpa: std.mem.Allocator) void {
        j.stop();
        j.said.deinit(gpa);
    }
};

test "what it says, how it ends, and one that is stopped" {
    const t = std.testing;
    const env: sys.Environ = .{ .block = &[_:null]?[*:0]const u8{"PATH=/usr/bin:/bin"} };
    var j: Job = .{};
    defer j.deinit(t.allocator);
    try t.expect(!j.start(env, &.{"no-such-program"}, ""));
    try t.expect(j.start(env, &.{ "sh", "-c", "read -r a; echo \"<$a>\"; exit 3" }, "word\n"));
    const good = while (true) {
        if (j.step(t.allocator)) |g| break g;
        sys.sleepNs(std.time.ns_per_ms);
    };
    try t.expect(!good);
    try t.expectEqualStrings("<word>\n", j.said.items);
    try t.expect(j.start(env, &.{ "sleep", "100" }, ""));
    try t.expectEqual(null, j.step(t.allocator));
    j.stop();
    try t.expect(!j.runs());
}
