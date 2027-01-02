//! Opens another program from ours, such as a page of Settings. The desktop gives a token first, so that its window comes
//! to the front even if the program is open already; the window that was in use may pass that on, and nobody else.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const spawn = zui.os.spawn;

/// So long the desktop may take with the token. After that the program is started without.
const patience = 150 * std.time.ns_per_ms;
/// More than one started each second for a minute.
const most = 64;

pub const Opening = struct {
    env: sys.Environ,
    /// Started without it at this time.
    until: ?u64 = null,
    words: [8][]const u8 = undefined,
    count: usize = 0,
    buf: [4096]u8 = undefined,
    /// Who ended is asked now and then: Linux keeps its number until then.
    running: [most]spawn.pid_t = undefined,
    alive: usize = 0,

    /// True: ask for a token now.
    pub fn want(o: *Opening, argv: []const []const u8, now: u64) bool {
        // Two quick clicks are one.
        if (o.until != null or argv.len == 0 or argv.len > o.words.len) return false;
        var at: usize = 0;
        for (argv, 0..) |w, i| {
            if (at + w.len + 1 > o.buf.len) return false;
            @memcpy(o.buf[at..][0..w.len], w);
            o.buf[at + w.len] = 0;
            o.words[i] = o.buf[at..][0..w.len];
            at += w.len + 1;
        }
        o.count = argv.len;
        o.until = now + patience;
        return true;
    }

    /// The time is over. What couldn't be started is told.
    pub fn late(o: *Opening, now: u64) ?[]const u8 {
        o.reap();
        return if (now >= (o.until orelse return null)) o.start("") else null;
    }

    /// With the token. Gives the program's name if it isn't there.
    pub fn start(o: *Opening, token: []const u8) ?[]const u8 {
        if (o.until == null) return null;
        o.until = null;
        const name = o.words[0];
        var argv: [8][*:0]const u8 = undefined;
        for (o.words[0..o.count], 0..) |w, i| argv[i] = w.ptr[0..w.len :0].ptr;
        const path = (if (std.mem.findScalar(u8, name, '/') != null) sys.Path.from(name) catch null else spawn.onPath(o.env, name)) orelse return name;
        const gone = [_][]const u8{ "XDG_ACTIVATION_TOKEN", "DESKTOP_STARTUP_ID" };
        const vars = [_]spawn.Var{.{ .name = "XDG_ACTIVATION_TOKEN", .value = token }};
        const pid = spawn.spawn(path.z(), argv[0..o.count], .{ .environ = o.env, .stderr = 2, .own_session = true, .remove = &gone, .set = if (token.len > 0) &vars else &.{} }) catch return name;
        o.reap();
        if (o.alive < most) {
            o.running[o.alive] = pid;
            o.alive += 1;
        }
        return null;
    }

    fn reap(o: *Opening) void {
        var i: usize = 0;
        while (i < o.alive) {
            // One that can’t be asked for isn’t ours any more.
            const runs = if (spawn.tryWait(o.running[i])) |end| end == null else |_| false;
            if (runs) {
                i += 1;
                continue;
            }
            o.alive -= 1;
            o.running[i] = o.running[o.alive];
        }
    }
};

test "a program gets the token, without one it starts a moment later, and one that isn't there is named" {
    const t = std.testing;
    const files = zui.os.private_file;
    const dir = try files.testing_dir.make("ryo-opening");
    defer files.testing_dir.removeTree(dir.slice()) catch {};
    const tool = try sys.Path.join(&.{ dir.slice(), "tool" });
    try files.replace(tool.slice(), "#!/bin/sh\necho \"$1:$XDG_ACTIVATION_TOKEN\" >> \"${0%/*}/said\"\n");
    _ = try sys.check(std.os.linux.chmod(tool.z(), 0o700));
    var line: [300]u8 = undefined;
    const block = [_:null]?[*:0]const u8{ (try std.fmt.bufPrintSentinel(&line, "PATH={s}:/usr/bin:/bin", .{dir.slice()}, 0)).ptr, "XDG_ACTIVATION_TOKEN=old" };
    var o: Opening = .{ .env = .{ .block = &block } };
    try t.expect(o.want(&.{ "tool", "privacy" }, 0));
    try t.expect(!o.want(&.{ "tool", "again" }, 1));
    try t.expectEqual(null, o.late(patience - 1));
    try t.expectEqual(null, o.start("abc"));
    _ = try spawn.wait(o.running[0]);
    o.reap();
    try t.expectEqual(0, o.alive);
    try t.expect(o.want(&.{ "tool", "a b" }, 0));
    try t.expectEqual(null, o.late(patience));
    _ = try spawn.wait(o.running[0]);
    // The token comes after all: nothing is started twice.
    try t.expectEqual(null, o.start("late"));
    const said = try files.readAlloc(t.allocator, (try sys.Path.join(&.{ dir.slice(), "said" })).z(), 100, null);
    defer t.allocator.free(said);
    try t.expectEqualStrings("privacy:abc\na b:\n", said);
    try t.expect(o.want(&.{"ryo-nothing"}, 0));
    try t.expectEqualStrings("ryo-nothing", o.late(patience).?);
}
