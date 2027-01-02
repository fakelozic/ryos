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

/// A program and its arguments, held here: what was pressed in one picture is done after the next ones.
pub const Words = struct {
    /// Each ends with a 0.
    buf: [4096]u8 = undefined,
    len: usize = 0,

    const most_words = 8;

    /// More than there is room for is nothing at all.
    pub fn set(w: *Words, argv: []const []const u8) void {
        w.len = 0;
        if (argv.len > most_words) return;
        var at: usize = 0;
        for (argv) |x| {
            if (at + x.len + 1 > w.buf.len) return;
            @memcpy(w.buf[at..][0..x.len], x);
            w.buf[at + x.len] = 0;
            at += x.len + 1;
        }
        w.len = at;
    }
    /// The one at `n`.
    pub fn word(w: *const Words, n: usize) ?[:0]const u8 {
        var left = w.buf[0..w.len];
        var i: usize = 0;
        while (std.mem.findScalar(u8, left, 0)) |end| : (i += 1) {
            if (i == n) return left[0..end :0];
            left = left[end + 1 ..];
        }
        return null;
    }
};

pub const Opening = struct {
    env: sys.Environ,
    /// Started without it at this time.
    until: ?u64 = null,
    words: Words = .{},
    /// Who ended is asked now and then: Linux keeps its number until then.
    running: [most]spawn.pid_t = undefined,
    alive: usize = 0,

    /// True: ask for a token now.
    pub fn want(o: *Opening, words: *const Words, now: u64) bool {
        // Two quick clicks are one.
        if (o.until != null or words.len == 0) return false;
        o.words = words.*;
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
        var argv: [Words.most_words][*:0]const u8 = undefined;
        var n: usize = 0;
        while (o.words.word(n)) |w| : (n += 1) argv[n] = w.ptr;
        const name = o.words.word(0).?;
        const path = (if (std.mem.findScalar(u8, name, '/') != null) sys.Path.from(name) catch null else spawn.onPath(o.env, name)) orelse return name;
        const gone = [_][]const u8{ "XDG_ACTIVATION_TOKEN", "DESKTOP_STARTUP_ID" };
        const vars = [_]spawn.Var{.{ .name = "XDG_ACTIVATION_TOKEN", .value = token }};
        const pid = spawn.spawn(path.z(), argv[0..n], .{ .environ = o.env, .stderr = 2, .own_session = true, .remove = &gone, .set = if (token.len > 0) &vars else &.{} }) catch return name;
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
    const W = struct {
        fn of(argv: []const []const u8) Words {
            var w: Words = .{};
            w.set(argv);
            return w;
        }
    };
    var o: Opening = .{ .env = .{ .block = &block } };
    try t.expect(o.want(&W.of(&.{ "tool", "privacy" }), 0));
    try t.expect(!o.want(&W.of(&.{ "tool", "again" }), 1));
    try t.expectEqual(null, o.late(patience - 1));
    try t.expectEqual(null, o.start("abc"));
    _ = try spawn.wait(o.running[0]);
    o.reap();
    try t.expectEqual(0, o.alive);
    try t.expect(o.want(&W.of(&.{ "tool", "a b" }), 0));
    try t.expectEqual(null, o.late(patience));
    _ = try spawn.wait(o.running[0]);
    // The token comes after all: nothing is started twice.
    try t.expectEqual(null, o.start("late"));
    const said = try files.readAlloc(t.allocator, (try sys.Path.join(&.{ dir.slice(), "said" })).z(), 100, null);
    defer t.allocator.free(said);
    try t.expectEqualStrings("privacy:abc\na b:\n", said);
    try t.expect(o.want(&W.of(&.{"ryo-nothing"}), 0));
    try t.expectEqualStrings("ryo-nothing", o.late(patience).?);
}

test "the words are kept as they were, and too many of them are none" {
    const t = std.testing;
    var b = "shorts".*;
    var w: Words = .{};
    w.set(&.{ "ryo-settings", &b, "" });
    @memset(&b, 'x');
    try t.expectEqualStrings("ryo-settings", w.word(0).?);
    try t.expectEqualStrings("shorts", w.word(1).?);
    try t.expectEqualStrings("", w.word(2).?);
    try t.expectEqual(null, w.word(3));
    w.set(&@as([9][]const u8, @splat("a")));
    try t.expectEqual(null, w.word(0));
    w.set(&.{ "a", &@as([4096]u8, @splat('a')) });
    try t.expectEqual(null, w.word(0));
}
