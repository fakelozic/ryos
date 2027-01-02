//! Who starts the ringing while the window is closed: systemd, which runs for every user anyway.
//! It gets one timer with a line for each time something rings, and starts `noon --ring` then,
//! even from sleep. With nothing to ring there is no timer. Nothing of ours stays in memory.

const std = @import("std");
const zui = @import("zui");
const civil = @import("shared").civil;
const state_mod = @import("state.zig");
const Zone = @import("shared").zone.Zone;

const sys = zui.os.sys;
const spawn = zui.os.spawn;
const State = state_mod.State;
const Writer = std.Io.Writer;

const timer_name = "noon.timer";
const service_name = "noon.service";

/// The timer's file, or nothing when nothing will ring. `now` in milliseconds.
pub fn timerText(w: *Writer, s: *const State, zone: *const Zone, now: i64) Writer.Error!void {
    var any = false;
    const sec = @divFloor(now, 1000);
    // Without the limit systemd refuses the sixth change within ten seconds, and nothing rings.
    const top = "[Unit]\nDescription=Alarms and timers of the clock (written by noon)\nStartLimitIntervalSec=0\n\n[Timer]\n";
    for (s.alarms.all()) |*a| {
        const next = a.regular(zone, sec);
        const again = a.on and a.snooze > sec;
        if (next == null and !again) continue;
        if (!any) try w.writeAll(top);
        any = true;
        if (next) |i| {
            try w.writeAll("OnCalendar=");
            if (a.days == 0) {
                const d = civil.fromDays(a.date);
                try w.print("{d:0>4}-{d:0>2}-{d:0>2}", .{ @as(u32, @intCast(d.year)), d.month, d.day });
            } else {
                if (a.days != 0b1111111) {
                    var first = true;
                    for (civil.day_names, 0..) |n, k| if (a.days >> @intCast(k) & 1 != 0) {
                        if (!first) try w.writeByte(',');
                        first = false;
                        try w.writeAll(n[0..3]);
                    };
                    try w.writeByte(' ');
                }
                try w.writeAll("*-*-*");
            }
            try w.print(" {d:0>2}:{d:0>2}:00\n", .{ a.hour, a.min });
            // systemd leaves out a time the clocks jump over. It rings all the same.
            if (i.skipped) try moment(w, i.t * 1000);
        }
        if (again) try moment(w, a.snooze * 1000);
    }
    if (s.timer.end > now) {
        if (!any) try w.writeAll(top);
        any = true;
        try moment(w, s.timer.end);
    }
    if (!any) return;
    // As exact as it can be: systemd's own idea is within a minute. After the PC was off it starts
    // once, to tell what was missed.
    // When the clock or the time zone is set it starts too, and moves what runs.
    try w.writeAll("AccuracySec=20ms\nPersistent=true\nOnClockChange=yes\nOnTimezoneChange=yes\n");
    if (s.wake) try w.writeAll("WakeSystem=true\n");
    try w.writeAll("\n[Install]\nWantedBy=timers.target\n");
}

fn moment(w: *Writer, ms: i64) Writer.Error!void {
    const t = @divFloor(ms, 1000);
    const d = civil.fromDays(civil.dayOf(t));
    const s = civil.secondOf(t);
    try w.print("OnCalendar={d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}.{d:0>3} UTC\n", .{ @as(u32, @intCast(d.year)), d.month, d.day, s / 3600, s / 60 % 60, s % 60, @as(u32, @intCast(@mod(ms, 1000))) });
}

pub fn serviceText(w: *Writer, program: []const u8) Writer.Error!void {
    try w.writeAll("[Unit]\nDescription=Rings for the clock's alarms and timers (written by noon)\nStartLimitIntervalSec=0\n\n[Service]\nType=exec\nExecStart=\"");
    for (program) |c| switch (c) {
        // What systemd would take for something else.
        '%', '$' => try w.writeAll(&.{ c, c }),
        '"', '\\' => try w.writeAll(&.{ '\\', c }),
        else => try w.writeByte(c),
    };
    try w.writeAll("\" --ring\n");
}

const start_it = "systemctl --user daemon-reload && systemctl --user restart noon.timer && systemctl --user is-active --quiet noon.timer";
const stop_it = "systemctl --user stop noon.timer; systemctl --user daemon-reload";

/// Writes the files when they aren't what they should be, and has systemd read them.
pub const Schedule = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    /// systemd's folder for this user, or null: there is no home.
    folder: ?sys.Path,
    program: []const u8,
    /// `systemctl`, while it runs, and what tells when it has ended.
    child: ?spawn.pid_t = null,
    child_fd: sys.fd_t = -1,
    /// Something changed meanwhile.
    again: bool = false,
    /// systemd did what it was told. Without it alarms ring only while the window is open.
    works: bool = true,
    /// It couldn't with waking the PC: without it, then.
    no_wake: bool = false,
    /// What `child` was started for.
    asked_wake: bool = false,

    pub fn init(gpa: std.mem.Allocator, env: sys.Environ, program: []const u8) Schedule {
        return .{ .gpa = gpa, .env = env, .program = program, .folder = folderOf(env) };
    }
    fn folderOf(env: sys.Environ) ?sys.Path {
        return sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "systemd/user") catch null;
    }
    pub fn deinit(s: *Schedule) void {
        if (s.child_fd >= 0) sys.close(s.child_fd);
        s.child_fd = -1;
    }

    /// Makes systemd know what `state` wants. It goes on in the background: `reap` when `child_fd`
    /// says so.
    pub fn update(s: *Schedule, state: *const State, zone: *const Zone, now: i64) void {
        if (s.child != null) {
            s.again = true;
            return;
        }
        s.again = false;
        const command = s.write(state, zone, now) catch {
            s.works = false;
            return;
        } orelse {
            // As it was left when it last went well.
            s.works = true;
            return;
        };
        const sh = "/bin/sh";
        s.child = spawn.spawn(sh, &.{ sh, "-c", command }, .{ .environ = s.env }) catch {
            s.works = false;
            return;
        };
        s.child_fd = spawn.exitFd(s.child.?) catch -1;
        // Nothing to wait with: then wait here.
        if (s.child_fd < 0) s.ended(spawn.wait(s.child.?) catch null);
    }

    /// `child_fd` can be read. True when `update` has to be called again.
    pub fn reap(s: *Schedule) bool {
        const pid = s.child orelse return s.again;
        const exit = (spawn.tryWait(pid) catch null) orelse return false;
        s.ended(exit);
        return s.again;
    }
    /// The same, waiting for it.
    pub fn finish(s: *Schedule, state: *const State, zone: *const Zone, now: i64) void {
        for (0..3) |_| {
            if (s.child) |pid| s.ended(spawn.wait(pid) catch null);
            if (!s.again) return;
            s.update(state, zone, now);
        }
    }

    fn ended(s: *Schedule, exit: ?spawn.Exit) void {
        if (s.child_fd >= 0) sys.close(s.child_fd);
        s.child_fd = -1;
        s.child = null;
        const good = exit != null and exit.?.success();
        if (!good and s.asked_wake and !s.no_wake) {
            // Perhaps this systemd may not wake the PC.
            s.no_wake = true;
            s.again = true;
            return;
        }
        s.works = good;
        // Nothing half done is left for the next time to find in order.
        if (!good) s.forget();
    }
    fn forget(s: *Schedule) void {
        const f = &(s.folder orelse return);
        for ([_][]const u8{ timer_name, "timers.target.wants/" ++ timer_name }) |n| if (sys.Path.join(&.{ f.slice(), n })) |p| sys.removeIfThere(p.z()) catch {} else |_| {};
    }

    /// Writes what is different. The command that tells systemd, or null when all is as it was.
    fn write(s: *Schedule, state: *const State, zone: *const Zone, now: i64) !?[:0]const u8 {
        const f = &(s.folder orelse return error.NoHome);
        var want: Writer.Allocating = .init(s.gpa);
        defer want.deinit();
        var mine = state.*;
        if (s.no_wake) mine.wake = false;
        try timerText(&want.writer, &mine, zone, now);
        s.asked_wake = mine.wake;
        const timer = try sys.Path.join(&.{ f.slice(), timer_name });
        const wants = try sys.Path.join(&.{ f.slice(), "timers.target.wants" });
        const link = try sys.Path.join(&.{ wants.slice(), timer_name });
        const service = try sys.Path.join(&.{ f.slice(), service_name });
        const is: ?[]u8 = zui.os.private_file.readAlloc(s.gpa, timer.z(), 1 << 20, null) catch null;
        defer if (is) |b| s.gpa.free(b);
        if (want.written().len == 0) {
            if (is == null) return null;
            try sys.removeIfThere(link.z());
            try sys.removeIfThere(timer.z());
            try sys.removeIfThere(service.z());
            return stop_it;
        }
        var run: Writer.Allocating = .init(s.gpa);
        defer run.deinit();
        try serviceText(&run.writer, s.program);
        const was: ?[]u8 = zui.os.private_file.readAlloc(s.gpa, service.z(), 1 << 16, null) catch null;
        defer if (was) |b| s.gpa.free(b);
        const same = is != null and was != null and std.mem.eql(u8, is.?, want.written()) and std.mem.eql(u8, was.?, run.written());
        if (same and (sys.versionAt(link.z()) == .file)) return null;
        try sys.makePath(wants.slice(), 0o755);
        try zui.os.private_file.replaceQuick(service.slice(), run.written());
        try zui.os.private_file.replaceQuick(timer.slice(), want.written());
        try sys.removeIfThere(link.z());
        _ = try sys.check(std.os.linux.symlink("../" ++ timer_name, link.z()));
        return start_it;
    }
};

const testing = std.testing;
const testing_dir = zui.os.private_file.testing_dir;

fn texts(s: *const State, zone: *const Zone, now: i64, buf: []u8) []const u8 {
    var w: Writer = .fixed(buf);
    timerText(&w, s, zone, now) catch unreachable;
    return w.buffered();
}

test "a line for everything that rings, and no timer for nothing" {
    var b: [4096]u8 = undefined;
    var s: State = .{};
    const z: Zone = .utc;
    // 2027-01-15 08:00:00 UTC, a Friday.
    const now = 1_800_000_000_000;
    try testing.expectEqualStrings("", texts(&s, &z, now, &b));
    _ = s.alarms.add(.{ .id = 1, .hour = 7, .min = 5, .days = 0b0011111 });
    _ = s.alarms.add(.{ .id = 2, .hour = 9, .min = 30, .days = 0b1111111 });
    _ = s.alarms.add(.{ .id = 3, .hour = 9, .min = 30, .days = 0b1111111, .on = false, .snooze = 1_800_000_900 });
    _ = s.alarms.add(.{ .id = 4, .hour = 22, .min = 0 });
    s.alarms.buf[3].renew(&z, 1_800_000_000);
    _ = s.alarms.add(.{ .id = 5, .hour = 7, .min = 55, .date = 20468, .snooze = 1_800_000_300 });
    s.timer.set(90_500);
    s.timer.start(now);
    try testing.expectEqualStrings(
        \\[Unit]
        \\Description=Alarms and timers of the clock (written by noon)
        \\StartLimitIntervalSec=0
        \\
        \\[Timer]
        \\OnCalendar=Mon,Tue,Wed,Thu,Fri *-*-* 07:05:00
        \\OnCalendar=*-*-* 09:30:00
        \\OnCalendar=2027-01-15 22:00:00
        \\OnCalendar=2027-01-15 08:05:00.000 UTC
        \\OnCalendar=2027-01-15 08:01:30.500 UTC
        \\AccuracySec=20ms
        \\Persistent=true
        \\OnClockChange=yes
        \\OnTimezoneChange=yes
        \\WakeSystem=true
        \\
        \\[Install]
        \\WantedBy=timers.target
        \\
    , texts(&s, &z, now, &b));
    s = .{ .wake = false };
    s.timer.start(now);
    try testing.expect(std.mem.find(u8, texts(&s, &z, now, &b), "Wake") == null);
    var w: Writer = .fixed(&b);
    try serviceText(&w, "/home/a 100%/\"x\"/noon");
    try testing.expect(std.mem.endsWith(u8, w.buffered(), "ExecStart=\"/home/a 100%%/\\\"x\\\"/noon\" --ring\n"));
}

test "the files come, change and go, and systemd is told each time once" {
    const dir = try testing_dir.make("noon-units");
    defer testing_dir.removeTree(dir.slice()) catch {};
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // A systemctl that writes down what it is asked, and fails when told to.
    try sys.makePath((try sys.Path.join(&.{ dir.slice(), "bin" })).slice(), 0o700);
    const fake = try sys.Path.join(&.{ dir.slice(), "bin/systemctl" });
    const tool = struct {
        fn put(path: *const sys.Path, folder: []const u8, al: std.mem.Allocator, extra: []const u8) !void {
            try zui.os.private_file.replaceQuick(path.slice(), try al.print("#!/bin/sh\necho \"$2\" >> {s}/asked\n{s}\n", .{ folder, extra }));
            _ = try sys.check(std.os.linux.fchmodat(std.os.linux.AT.FDCWD, path.z(), 0o700));
        }
    };
    try tool.put(&fake, dir.slice(), a, "");
    const env = [_:null]?[*:0]const u8{
        (try a.printSentinel("XDG_CONFIG_HOME={s}", .{dir.slice()}, 0)).ptr,
        (try a.printSentinel("PATH={s}/bin:/usr/bin:/bin", .{dir.slice()}, 0)).ptr,
    };
    const asked = try sys.Path.join(&.{ dir.slice(), "asked" });
    const Log = struct {
        fn take(path: *const sys.Path, al: std.mem.Allocator) ![]const u8 {
            const t = zui.os.private_file.readAlloc(al, path.z(), 4096, null) catch return "";
            try sys.removeIfThere(path.z());
            return t;
        }
    };
    var s: Schedule = .init(gpa, .{ .block = &env }, "/somewhere/noon");
    defer s.deinit();
    var state: State = .{};
    const z: Zone = .utc;
    const now = 1_800_000_000_000;
    s.update(&state, &z, now);
    s.finish(&state, &z, now);
    try testing.expectEqualStrings("", try Log.take(&asked, a));

    _ = state.alarms.add(.{ .id = 1, .hour = 7, .min = 5, .days = 0b1111111 });
    s.update(&state, &z, now);
    // Meanwhile another one, twice: told once more.
    state.alarms.buf[0].min = 6;
    s.update(&state, &z, now);
    s.update(&state, &z, now);
    s.finish(&state, &z, now);
    try testing.expect(s.works);
    const once = "daemon-reload\nrestart\nis-active\n";
    try testing.expectEqualStrings(once ++ once, try Log.take(&asked, a));
    const link = try sys.Path.join(&.{ dir.slice(), "systemd/user/timers.target.wants/noon.timer" });
    const read = try zui.os.private_file.readAlloc(a, link.z(), 4096, null);
    try testing.expect(std.mem.find(u8, read, "07:06:00") != null);
    s.update(&state, &z, now);
    try testing.expect(s.child == null);

    // One that may not wake the PC gets it without.
    try tool.put(&fake, dir.slice(), a, "[ \"$2\" != is-active ] || ! grep -q Wake \"$XDG_CONFIG_HOME/systemd/user/noon.timer\"");
    state.alarms.buf[0].min = 7;
    s.update(&state, &z, now);
    s.finish(&state, &z, now);
    try testing.expect(s.works and s.no_wake);
    try testing.expectEqualStrings(once ++ once, try Log.take(&asked, a));
    try testing.expect(sys.versionAt(link.z()) == .file);

    // One that isn't there at all: it says so, and leaves nothing behind.
    try tool.put(&fake, dir.slice(), a, "exit 1");
    state.alarms.buf[0].min = 8;
    s.update(&state, &z, now);
    s.finish(&state, &z, now);
    try testing.expect(!s.works);
    try testing.expect(sys.versionAt(link.z()) == .absent);

    try tool.put(&fake, dir.slice(), a, "");
    s.update(&state, &z, now);
    s.finish(&state, &z, now);
    try testing.expect(s.works);
    _ = try Log.take(&asked, a);
    state.alarms.buf[0].on = false;
    s.update(&state, &z, now);
    s.finish(&state, &z, now);
    try testing.expectEqualStrings("stop\ndaemon-reload\n", try Log.take(&asked, a));
    try testing.expect(sys.versionAt((try sys.Path.join(&.{ dir.slice(), "systemd/user/noon.service" })).z()) == .absent);
}
