//! Starts an app at a certain time while it is closed: systemd does, which runs for every person anyway. It gets a timer,
//! and the service that timer starts. Nothing of the app stays in memory until then, and with nothing to wait for there is no
//! timer either.

const std = @import("std");
const zui = @import("zui");
const civil = @import("civil.zig");
const sys = zui.os.sys;
const private_file = zui.os.private_file;
const Writer = std.Io.Writer;

/// What a timer needs besides its times to be as exact as it can be: systemd's own idea is within a minute. After the PC
/// was off it starts once, to tell what was missed, and when the clock or the time zone is set it starts too.
pub const exact = "AccuracySec=20ms\nPersistent=true\nOnClockChange=yes\nOnTimezoneChange=yes\n";
/// It waits for the desktop, and not only for the login: what it starts opens a window or asks the desktop something, and
/// whoever asks before that brings up the portal, which then knows no desktop until the next login.
const session = "graphical-session.target";
pub const install = "\n[Install]\nWantedBy=" ++ session ++ "\n";
/// Without this line systemd refuses the sixth change within ten seconds, and nothing rings.
pub const no_limit = "StartLimitIntervalSec=0\n";

/// A moment in milliseconds since 1970, as a line of a timer.
pub fn moment(w: *Writer, ms: i64) Writer.Error!void {
    const t = @divFloor(ms, 1000);
    const d = civil.fromDays(civil.dayOf(t));
    const s = civil.secondOf(t);
    try w.print("OnCalendar={d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}.{d:0>3} UTC\n", .{ @as(u32, @intCast(d.year)), d.month, d.day, s / 3600, s / 60 % 60, s % 60, @as(u32, @intCast(@mod(ms, 1000))) });
}

/// The service: `program`, a whole path, with these words after it.
pub fn serviceText(w: *Writer, what: []const u8, program: []const u8, words: []const u8) Writer.Error!void {
    try w.print("[Unit]\nDescription={s}\n" ++ no_limit ++ "\n[Service]\nType=exec\nExecStart=\"", .{what});
    for (program) |c| switch (c) {
        // What systemd would take for something else.
        '%', '$' => try w.writeAll(&.{ c, c }),
        '"', '\\' => try w.writeAll(&.{ '\\', c }),
        else => try w.writeByte(c),
    };
    try w.print("\" {s}\n", .{words});
}

/// The files `name.timer` and `service`, which is `name.service`, or `name@.service` where the timer says which of them.
pub fn Rouse(comptime name: []const u8, comptime service: []const u8) type {
    return struct {
        const Self = @This();
        /// systemd's folder for this person, or null: there is no home.
        folder: ?sys.Path,

        const timer = name ++ ".timer";
        const wants = session ++ ".wants";
        /// Where it hung until January 2027.
        const before = "timers.target.wants";
        /// For /bin/sh. They end with 0 when systemd did it.
        pub const start_it = "systemctl --user daemon-reload && systemctl --user restart " ++ timer ++ " && systemctl --user is-active --quiet " ++ timer;
        pub const stop_it = "systemctl --user stop " ++ timer ++ "; systemctl --user daemon-reload";

        pub fn init(env: sys.Environ) Self {
            return .{ .folder = sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "systemd/user") catch null };
        }

        /// Writes what is different. The command that tells systemd, or null when all is as it was. An empty `timer_text`:
        /// there is nothing to wait for.
        pub fn put(r: *const Self, gpa: std.mem.Allocator, timer_text: []const u8, service_text: []const u8) !?[:0]const u8 {
            const f = &(r.folder orelse return error.NoHome);
            const at = try sys.Path.join(&.{ f.slice(), timer });
            const beside = try sys.Path.join(&.{ f.slice(), wants });
            const link = try sys.Path.join(&.{ beside.slice(), timer });
            const run = try sys.Path.join(&.{ f.slice(), service });
            try sys.removeIfThere((try sys.Path.join(&.{ f.slice(), before, timer })).z());
            const is: ?[]u8 = private_file.readAlloc(gpa, at.z(), 1 << 20, null) catch null;
            defer if (is) |b| gpa.free(b);
            if (timer_text.len == 0) {
                if (is == null) return null;
                for ([_]*const sys.Path{ &link, &at, &run }) |p| try sys.removeIfThere(p.z());
                return stop_it;
            }
            const was: ?[]u8 = private_file.readAlloc(gpa, run.z(), 1 << 16, null) catch null;
            defer if (was) |b| gpa.free(b);
            const same = is != null and was != null and std.mem.eql(u8, is.?, timer_text) and std.mem.eql(u8, was.?, service_text);
            if (same and sys.versionAt(link.z()) == .file) return null;
            try sys.makePath(beside.slice(), 0o755);
            try private_file.replaceQuick(run.slice(), service_text);
            try private_file.replaceQuick(at.slice(), timer_text);
            try sys.removeIfThere(link.z());
            _ = try sys.check(std.os.linux.symlink("../" ++ timer, link.z()));
            return start_it;
        }
        /// systemd didn't take it. Nothing half done is left for the next time to find in order.
        pub fn forget(r: *const Self) void {
            const f = &(r.folder orelse return);
            for ([_][]const u8{ timer, wants ++ "/" ++ timer }) |n| if (sys.Path.join(&.{ f.slice(), n })) |p| sys.removeIfThere(p.z()) catch {} else |_| {};
        }
    };
}

test "a moment and a program as systemd reads them" {
    var b: [600]u8 = undefined;
    var w: Writer = .fixed(&b);
    try moment(&w, 1_800_000_090_500);
    try std.testing.expectEqualStrings("OnCalendar=2027-01-15 08:01:30.500 UTC\n", w.buffered());
    w = .fixed(&b);
    try serviceText(&w, "Rings", "/home/a 100%/\"x\"/noon", "--ring");
    try std.testing.expect(std.mem.endsWith(u8, w.buffered(), "ExecStart=\"/home/a 100%%/\\\"x\\\"/noon\" --ring\n"));
}
