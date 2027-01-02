//! When `ryo-agenda` has to be started next, and until when everything has been told.

const std = @import("std");
const zui = @import("zui");
const shared = @import("shared");
const due = @import("due.zig");
const store_mod = @import("store.zig");
const sys = zui.os.sys;
const private_file = zui.os.private_file;
const rouse = shared.rouse;
const Writer = std.Io.Writer;
const Store = store_mod.Store;

const Files = rouse.Rouse("ryo-agenda", "ryo-agenda.service");

/// What is overdue rings this long after the plan was made: systemd needs a time that is still to come, and the program that
/// made the plan may be the one it starts again.
const soon = 3;
/// With nothing to ring nobody writes down how far everything was told. Once in a while it is, so that a calendar that
/// comes from elsewhere doesn't ring for all of last month.
const old = shared.civil.day_s;

pub const Told = struct {
    path: ?sys.Path,

    pub fn of(env: sys.Environ) Told {
        return .{ .path = sys.appFolder(env, "XDG_STATE_HOME", ".local/state", "ryo-agenda/told") catch null };
    }
    /// The moment up to which everything was told. Never later than now: the clock may have been set back.
    pub fn read(t_: *const Told, now: i64) i64 {
        var b: [32]u8 = undefined;
        const p = t_.path orelse return now;
        const got = private_file.read(p.z(), &b) catch return now;
        return @min(now, std.fmt.parseInt(i64, std.mem.trim(u8, got, " \n"), 10) catch now);
    }
    pub fn write(t_: *const Told, until: i64) void {
        const p = t_.path orelse return;
        var b: [32]u8 = undefined;
        sys.makePath(p.parent().?, 0o700) catch {};
        private_file.replaceQuick(p.slice(), std.fmt.bufPrint(&b, "{d}\n", .{until}) catch unreachable) catch |e| std.log.warn("can't write down what was told: {t}", .{e});
    }
};

/// The timer for the next thing that rings, or nothing.
pub fn timerText(w: *Writer, next: ?i64, now: i64) Writer.Error!void {
    const at = next orelse return;
    try w.writeAll("[Unit]\nDescription=Reminders and entries of the calendar (written by ryo-agenda)\n" ++ rouse.no_limit ++ "\n[Timer]\n");
    try rouse.moment(w, 1000 * if (at > now) at else now + soon);
    try w.writeAll(rouse.exact ++ rouse.install);
}

/// Has systemd start `program` when something rings next.
pub fn set(gpa: std.mem.Allocator, env: sys.Environ, s: *const Store, program: []const u8, now: i64) !void {
    const told: Told = .of(env);
    const until = told.read(now);
    const next = try due.next(gpa, s, until);
    if ((next == null or next.? > now) and now - until > old or (told.path != null and sys.versionAt(told.path.?.z()) == .absent)) told.write(now);
    var timer: [1024]u8 = undefined;
    var service: [8 << 10]u8 = undefined;
    var tw: Writer = .fixed(&timer);
    var sw: Writer = .fixed(&service);
    try timerText(&tw, next, now);
    try rouse.serviceText(&sw, "Tells of reminders and entries of the calendar (written by ryo-agenda)", program, "--ring");
    const files: Files = .init(env);
    const command = try files.put(gpa, tw.buffered(), sw.buffered()) orelse return;
    const sh = "/bin/sh";
    const ended = zui.os.spawn.wait(try zui.os.spawn.spawn(sh, &.{ sh, "-c", command }, .{ .environ = env })) catch null;
    if (ended != null and ended.?.success()) return;
    files.forget();
    if (next != null) return error.NoTimer;
}

const t = std.testing;

test "the timer is for what rings next, and what is overdue rings at once" {
    var b: [1024]u8 = undefined;
    var w: Writer = .fixed(&b);
    try timerText(&w, 1_800_000_090, 1_800_000_000);
    try t.expect(std.mem.find(u8, w.buffered(), "OnCalendar=2027-01-15 08:01:30.000 UTC\n") != null);
    w = .fixed(&b);
    try timerText(&w, 1_700_000_000, 1_800_000_000);
    try t.expect(std.mem.find(u8, w.buffered(), "OnCalendar=2027-01-15 08:00:03.000 UTC\n") != null);
    w = .fixed(&b);
    try timerText(&w, null, 1_800_000_000);
    try t.expectEqual(0, w.end);
}

test "what was told is kept, and a clock that was set back doesn't silence anything" {
    var room: store_mod.testing.Room = undefined;
    try room.init();
    defer room.deinit();
    const told: Told = .of(room.env());
    try t.expectEqual(500, told.read(500));
    told.write(400);
    try t.expectEqual(400, told.read(500));
    try t.expectEqual(300, told.read(300));
}
