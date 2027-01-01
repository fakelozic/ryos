//! Everything the clock knows, in one file that the window and the ringing program share:
//! ~/.local/share/noon/clock, a `name=value` a line. Whoever changes something takes the lock,
//! reads the file anew if the other has written it, changes that and writes it again. Without the
//! lock nothing is written: the change waits, and is put into what the other wrote meanwhile.

const std = @import("std");
const zui = @import("zui");
const alarm_mod = @import("alarm.zig");
const Warm = @import("look.zig").Warm;

const sys = zui.os.sys;
const linux = std.os.linux;
const Alarm = alarm_mod.Alarm;
const Name = alarm_mod.Name;

pub const file_name = "clock";
const most_bytes = 64 << 10;

/// A list with room for so many, kept in place.
pub fn Few(comptime T: type, comptime room: usize) type {
    return struct {
        buf: [room]T = undefined,
        len: usize = 0,

        const Self = @This();

        pub fn items(f: *Self) []T {
            return f.buf[0..f.len];
        }
        pub fn all(f: *const Self) []const T {
            return f.buf[0..f.len];
        }
        /// False when there is no more room.
        pub fn add(f: *Self, v: T) bool {
            if (f.len == room) return false;
            f.buf[f.len] = v;
            f.len += 1;
            return true;
        }
        pub fn remove(f: *Self, i: usize) void {
            std.mem.copyForwards(T, f.buf[i .. f.len - 1], f.buf[i + 1 .. f.len]);
            f.len -= 1;
        }
    };
}

/// Counts down. All in milliseconds; `end` is a moment since 1970.
pub const Timer = struct {
    /// The length picked.
    all: i64 = 25 * 60_000,
    /// The length of this run: 5 minutes more make it another one.
    span: i64 = 25 * 60_000,
    /// What is left while it stands still.
    left: i64 = 25 * 60_000,
    /// When it rings, or 0 while it stands still.
    end: i64 = 0,

    pub const most = 24 * 3_600_000 - 60_000;

    pub fn leftAt(t: *const Timer, now: i64) i64 {
        return if (t.end != 0) std.math.clamp(t.end - now, 0, t.span) else t.left;
    }
    pub fn set(t: *Timer, ms: i64) void {
        const v = std.math.clamp(ms, 1000, most);
        t.* = .{ .all = v, .span = v, .left = v };
    }
    pub fn start(t: *Timer, now: i64) void {
        if (t.end == 0) t.end = now + t.left;
    }
    pub fn pause(t: *Timer, now: i64) void {
        t.left = @max(1, t.leftAt(now));
        t.end = 0;
    }
    pub fn reset(t: *Timer) void {
        t.set(t.all);
    }
    pub fn more(t: *Timer, now: i64) void {
        t.span = 5 * 60_000;
        t.left = t.span;
        t.end = now + t.span;
    }
    /// A minute more or less: of its length, or of what is left once it has been started.
    pub fn step(t: *Timer, now: i64, up: bool) void {
        const by: i64 = if (up) 60_000 else -60_000;
        if (!t.begun()) return t.set(@max(60_000, t.all + by));
        const left = std.math.clamp(t.leftAt(now) + by, 1000, most);
        t.span = @max(t.span, left);
        t.left = left;
        if (t.end != 0) t.end = now + left;
    }
    /// It runs, or stands still in the middle.
    pub fn begun(t: *const Timer) bool {
        return t.end != 0 or t.left != t.span or t.span != t.all;
    }
    pub fn due(t: *const Timer, now: i64) bool {
        return t.end != 0 and t.end <= now;
    }
};

pub const max_laps = 500;

pub const Watch = struct {
    /// When it was started, or 0.
    since: i64 = 0,
    /// What ran before that.
    sum: i64 = 0,
    laps: Few(i64, max_laps) = .{},

    pub fn at(w: *const Watch, now: i64) i64 {
        return w.sum + if (w.since != 0) @max(0, now - w.since) else 0;
    }
    pub fn start(w: *Watch, now: i64) void {
        if (w.since == 0) w.since = now;
    }
    pub fn stop(w: *Watch, now: i64) void {
        w.sum = w.at(now);
        w.since = 0;
    }
    /// How long the round that is on has been.
    pub fn round(w: *const Watch, now: i64) i64 {
        var v = w.at(now);
        for (w.laps.all()) |l| v -= l;
        return @max(0, v);
    }
    pub fn lap(w: *Watch, now: i64) void {
        _ = w.laps.add(w.round(now));
    }
    pub fn reset(w: *Watch) void {
        w.* = .{};
    }
};

pub const max_alarms = 50;
pub const max_cities = 40;

pub const State = struct {
    warm: Warm = .blue,
    /// Dark or light whatever the desktop is, or null: as the desktop.
    dark: ?bool = null,
    /// 3:05 PM or 15:05, or null: as the desktop's language.
    twelve: ?bool = null,
    /// Whether an alarm may wake the PC.
    wake: bool = true,
    /// The numbers GeoNames gives them. London, New York, Tokyo, San Francisco to begin with.
    cities: Few(u32, max_cities) = start: {
        var f: Few(u32, max_cities) = .{ .buf = @splat(0), .len = 4 };
        f.buf[0..4].* = .{ 2643743, 5128581, 1850147, 5391959 };
        break :start f;
    },
    alarms: Few(Alarm, max_alarms) = .{},
    timer: Timer = .{},
    watch: Watch = .{},
    /// Which start of the PC this was written in, and how far the clock was from the time since
    /// then, in milliseconds. If that is another one later, the clock was set.
    boot: u64 = 0,
    ahead: i64 = 0,

    pub fn alarm(s: *State, id: u32) ?*Alarm {
        for (s.alarms.items()) |*a| if (a.id == id) return a;
        return null;
    }
    fn find(s: *const State, id: u32) ?*const Alarm {
        for (s.alarms.all()) |*a| if (a.id == id) return a;
        return null;
    }

    /// `theirs` with what was changed from `base` to `mine`: both began with `base`.
    fn merged(base: *const State, mine: *const State, theirs: *const State) State {
        var s = theirs.*;
        inline for (.{ "warm", "dark", "twelve", "wake", "timer" }) |f| {
            if (!std.meta.eql(@field(mine, f), @field(base, f))) @field(s, f) = @field(mine, f);
        }
        if (!std.mem.eql(u32, mine.cities.all(), base.cities.all())) s.cities = mine.cities;
        const w = &mine.watch;
        if (w.since != base.watch.since or w.sum != base.watch.sum or !std.mem.eql(i64, w.laps.all(), base.watch.laps.all())) s.watch = w.*;
        for (base.alarms.all()) |*b| {
            if (mine.find(b.id) != null) continue;
            for (s.alarms.all(), 0..) |*a, i| if (a.id == b.id) {
                s.alarms.remove(i);
                break;
            };
        }
        for (mine.alarms.all()) |*m| {
            const b = base.find(m.id) orelse {
                var new = m.*;
                if (s.find(new.id) != null) new.id = s.freeId();
                _ = s.alarms.add(new);
                continue;
            };
            // The other deleted it: it stays deleted.
            const a = s.alarm(m.id) orelse continue;
            inline for (@typeInfo(Alarm).@"struct".field_names) |f| {
                if (!std.meta.eql(@field(m, f), @field(b, f))) @field(a, f) = @field(m, f);
            }
        }
        return s;
    }

    pub fn freeId(s: *State) u32 {
        var id: u32 = 1;
        while (s.alarm(id) != null) id += 1;
        return id;
    }

    /// Moves what was written down by the old clock to the new one: a timer has as long to go as
    /// before, and a stopwatch has been going as long.
    pub fn mend(s: *State, boot: u64, ahead: i64) void {
        const same = s.boot == boot and boot != 0;
        const by = ahead -| s.ahead;
        // The clock is put right in small steps all day. They add up until they count.
        if (same and @abs(by) < 2000) return;
        s.boot = boot;
        s.ahead = ahead;
        if (!same) return;
        if (s.timer.end != 0) s.timer.end = @max(1, s.timer.end +| by);
        if (s.watch.since != 0) s.watch.since = @max(1, s.watch.since +| by);
        const sec = @divFloor(by, 1000);
        for (s.alarms.items()) |*a| {
            if (a.done != 0) a.done = @max(0, a.done +| sec);
            if (a.snooze != 0) a.snooze = @max(1, a.snooze +| sec);
        }
    }

    pub fn write(s: *const State, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("colours={t}\nlook={s}\nhours={s}\nwake={s}\ncities=", .{
            s.warm,
            if (s.dark) |d| (if (d) "dark" else "light") else "desktop",
            if (s.twelve) |t| (if (t) "12" else "24") else "desktop",
            if (s.wake) "yes" else "no",
        });
        for (s.cities.all(), 0..) |c, i| try w.print("{s}{d}", .{ if (i == 0) "" else ",", c });
        try w.writeByte('\n');
        // alarm=id time days on date done snooze missed name
        for (s.alarms.all()) |*a| {
            try w.print("alarm={d} {d}:{d:0>2} ", .{ a.id, a.hour, a.min });
            for (0..7) |d| try w.writeByte(if (a.days >> @intCast(d) & 1 != 0) "MTWTFSS"[d] else '-');
            try w.print(" {s} {d} {d} {d} {d} {s}\n", .{ if (a.on) "on" else "off", a.date, a.done, a.snooze, a.missed, a.name.slice() });
        }
        const t = &s.timer;
        try w.print("timer={d} {d} {d} {d}\n", .{ t.all, t.span, t.left, t.end });
        try w.print("stopwatch={d} {d}", .{ s.watch.since, s.watch.sum });
        for (s.watch.laps.all()) |l| try w.print(" {d}", .{l});
        try w.writeByte('\n');
        if (s.boot != 0) try w.print("boot={x} {d}\n", .{ s.boot, s.ahead });
    }

    /// What can't be read is left as it is without it.
    pub fn parse(text: []const u8) State {
        var s: State = .{};
        var lines = std.mem.tokenizeAny(u8, text, "\r\n");
        while (lines.next()) |l| {
            const k, const v = std.mem.cutScalar(u8, l, '=') orelse continue;
            const is = struct {
                fn is(a: []const u8, b: []const u8) bool {
                    return std.mem.eql(u8, a, b);
                }
            }.is;
            // Until 27 December 2026 this was "colour", and orange was there without anybody choosing it.
            if (is(k, "colour") and is(v, "pink")) s.warm = .pink;
            if (is(k, "colours")) s.warm = std.meta.stringToEnum(Warm, v) orelse s.warm;
            if (is(k, "look")) s.dark = if (is(v, "dark")) true else if (is(v, "light")) false else null;
            if (is(k, "hours")) s.twelve = if (is(v, "12")) true else if (is(v, "24")) false else null;
            if (is(k, "wake")) s.wake = !is(v, "no");
            if (is(k, "cities")) {
                s.cities.len = 0;
                var it = std.mem.tokenizeScalar(u8, v, ',');
                while (it.next()) |c| {
                    const id = std.fmt.parseInt(u32, c, 10) catch continue;
                    if (std.mem.findScalar(u32, s.cities.all(), id) == null) _ = s.cities.add(id);
                }
            }
            if (is(k, "alarm")) if (parseAlarm(v)) |a| {
                if (s.alarm(a.id) == null) _ = s.alarms.add(a);
            };
            if (is(k, "timer")) if (numbers(4, v)) |n| {
                const t: Timer = .{ .all = n[0], .span = n[1], .left = n[2], .end = n[3] };
                if (t.all >= 1000 and t.all <= Timer.most and t.span >= 1000 and t.span <= Timer.most and t.left > 0 and t.left <= t.span and t.end >= 0 and t.end < far * 1000) s.timer = t;
            };
            if (is(k, "boot")) if (std.mem.cutScalar(u8, v, ' ')) |c| {
                const ahead = std.fmt.parseInt(i64, c[1], 10) catch 0;
                if (@abs(ahead) < far * 1000) {
                    s.ahead = ahead;
                    s.boot = std.fmt.parseInt(u64, c[0], 16) catch 0;
                }
            };
            if (is(k, "stopwatch")) {
                var it = std.mem.tokenizeScalar(u8, v, ' ');
                var w: Watch = .{};
                var i: usize = 0;
                const good = while (it.next()) |x| : (i += 1) {
                    const n = std.fmt.parseInt(i64, x, 10) catch break false;
                    if (n < 0 or n > far * 1000) break false;
                    switch (i) {
                        0 => w.since = n,
                        1 => w.sum = n,
                        else => _ = w.laps.add(n),
                    }
                } else i >= 2;
                if (good) s.watch = w;
            }
        }
        return s;
    }

    /// No moment is later: the year 5138, in seconds.
    const far = 100_000_000_000;

    fn numbers(comptime n: usize, v: []const u8) ?[n]i64 {
        var out: [n]i64 = undefined;
        var it = std.mem.tokenizeScalar(u8, v, ' ');
        for (&out) |*o| o.* = std.fmt.parseInt(i64, it.next() orelse return null, 10) catch return null;
        return out;
    }

    fn parseAlarm(v: []const u8) ?Alarm {
        var it = std.mem.splitScalar(u8, v, ' ');
        var a: Alarm = .{ .id = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null, .hour = 0, .min = 0 };
        const h, const m = std.mem.cutScalar(u8, it.next() orelse return null, ':') orelse return null;
        a.hour = std.fmt.parseInt(u8, h, 10) catch return null;
        a.min = std.fmt.parseInt(u8, m, 10) catch return null;
        if (a.hour > 23 or a.min > 59) return null;
        const days = it.next() orelse return null;
        if (days.len != 7) return null;
        for (days, 0..) |d, i| if (d != '-') {
            a.days |= @as(u7, 1) << @intCast(i);
        };
        a.on = std.mem.eql(u8, it.next() orelse return null, "on");
        a.date = std.fmt.parseInt(i32, it.next() orelse return null, 10) catch return null;
        if (a.date < 0 or a.date > far / 86400) return null;
        for ([_]*i64{ &a.done, &a.snooze, &a.missed }) |p| {
            p.* = std.fmt.parseInt(i64, it.next() orelse return null, 10) catch return null;
            if (p.* < 0 or p.* > far) return null;
        }
        a.name = .from(it.rest());
        return a;
    }
};

/// The file, and what was last read from it.
pub const Store = struct {
    gpa: std.mem.Allocator,
    /// Its folder, or null: nothing is kept.
    folder: ?sys.Path = null,
    state: State = .{},
    /// What the file held when it was last read or written. `state` is that and what couldn't be
    /// saved yet.
    base: State = .{},
    seen: sys.Version = .absent,
    lock: sys.fd_t = -1,
    /// The other has the lock, and didn't let go of it in time.
    busy: bool = false,
    /// So long it waits for the lock. The other holds it until the disk has the file, which a busy
    /// disk can take its time for. The window stands still meanwhile.
    patience_ms: u32 = 200,
    /// Tells when the other program has written the file.
    notify: sys.fd_t = -1,
    /// The last change couldn't be written. It is kept here, and only here, until a later one is.
    failed: bool = false,
    /// There is a file, and it couldn't be read. It is never written over.
    unread: bool = false,
    /// Such a file was put aside, as "clock.unread".
    aside: bool = false,
    boot: u64 = 0,

    pub fn init(gpa: std.mem.Allocator, folder: ?sys.Path) Store {
        var s: Store = .{ .gpa = gpa, .folder = folder };
        if (s.folder) |*f| {
            sys.makePath(f.slice(), 0o700) catch {};
            s.boot = thisBoot();
        }
        _ = s.refresh();
        return s;
    }
    pub fn deinit(s: *Store) void {
        // The last chance for what isn't saved.
        if (s.failed) {
            s.patience_ms = @max(s.patience_ms, 3000);
            _ = s.begin();
            s.commit();
        }
        s.quiet();
    }
    fn quiet(s: *Store) void {
        if (s.notify >= 0) sys.close(s.notify);
        s.notify = -1;
    }

    /// Has `notify` tell when the file changes.
    pub fn listen(s: *Store) void {
        const f = &(s.folder orelse return);
        const fd = sys.check(linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC)) catch return;
        s.notify = @intCast(fd);
        _ = sys.check(linux.inotify_add_watch(s.notify, f.z(), linux.IN.MOVED_TO | linux.IN.CLOSE_WRITE | linux.IN.ONLYDIR)) catch s.quiet();
    }
    /// Something happened in the folder. True if the file is another one now.
    pub fn heard(s: *Store) bool {
        var buf: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;
        while ((sys.read(s.notify, &buf) catch 0) > 0) {}
        return s.refresh();
    }

    fn path(s: *const Store, name: []const u8) ?sys.Path {
        const f = &(s.folder orelse return null);
        return sys.Path.join(&.{ f.slice(), name }) catch null;
    }

    /// Reads the file again if it isn't the one last seen. True if it was read.
    pub fn refresh(s: *Store) bool {
        const p = s.path(file_name) orelse return false;
        const now = sys.versionAt(p.z());
        if (now.same(s.seen)) return false;
        var seen: sys.Version = .absent;
        const bytes = zui.os.private_file.readAlloc(s.gpa, p.z(), most_bytes, &seen) catch |err| {
            s.unread = err != error.NotFound;
            return false;
        };
        defer s.gpa.free(bytes);
        const mine = s.state;
        const base = s.base;
        s.base = .parse(bytes);
        s.state = s.base;
        s.seen = seen;
        s.unread = false;
        s.mend();
        if (s.failed) {
            var was: [2]State = .{ base, mine };
            for (&was) |*w| s.mendOne(w);
            s.state = .merged(&was[0], &was[1], &s.base);
        }
        return true;
    }
    fn mend(s: *Store) void {
        s.mendOne(&s.state);
        s.mendOne(&s.base);
    }
    fn mendOne(s: *const Store, state: *State) void {
        if (s.boot != 0) state.mend(s.boot, @intCast(@divFloor(@as(i128, sys.wallNs()) - bootNs(), std.time.ns_per_ms)));
    }

    /// Before a change: nobody else changes the file until `commit`, and `state` is what is in it,
    /// with what couldn't be saved before.
    pub fn begin(s: *Store) *State {
        std.debug.assert(s.lock < 0);
        s.busy = false;
        // Somebody may have deleted the folder meanwhile.
        if (s.folder) |*f| if (sys.versionAt(f.z()) == .absent) sys.makePath(f.slice(), 0o700) catch {};
        if (s.path("lock")) |p| if (zui.os.private_file.forLock(p.z())) |fd| {
            s.lock = fd;
            const until = sys.monoNs() + @as(u64, s.patience_ms) * std.time.ns_per_ms;
            // Where files can't be locked it does without.
            while (!(sys.tryLock(fd) catch true)) {
                if (sys.monoNs() >= until) {
                    s.busy = true;
                    break;
                }
                sys.sleepNs(std.time.ns_per_ms);
            }
        } else |_| {};
        _ = s.refresh();
        s.mend();
        return &s.state;
    }
    /// Gives a file that can't be read another name, so what is in it isn't lost.
    fn putAside(s: *Store) bool {
        const from = s.path(file_name) orelse return true;
        var b: [32]u8 = undefined;
        for (1..100) |i| {
            const to = s.path(if (i == 1) file_name ++ ".unread" else std.fmt.bufPrint(&b, file_name ++ ".unread-{d}", .{i}) catch return false) orelse return false;
            if (sys.versionAt(to.z()) != .absent) continue;
            sys.rename(from.z(), to.z()) catch return false;
            s.unread = false;
            s.aside = true;
            return true;
        }
        return false;
    }
    pub fn commit(s: *Store) void {
        defer if (s.lock >= 0) {
            sys.close(s.lock);
            s.lock = -1;
        };
        const p = s.path(file_name) orelse return;
        var w: std.Io.Writer.Allocating = .init(s.gpa);
        defer w.deinit();
        s.state.write(&w.writer) catch {
            s.failed = true;
            return;
        };
        if (s.busy) {
            // The other may be writing right now, and one of the two would be lost.
            var had: std.Io.Writer.Allocating = .init(s.gpa);
            defer had.deinit();
            const same = if (s.base.write(&had.writer)) |_| std.mem.eql(u8, w.written(), had.written()) else |_| false;
            s.failed = !same;
            return;
        }
        if (s.unread and !s.putAside()) {
            s.failed = true;
            return;
        }
        // If it can't be written, `seen` stays what it was: the old file isn't read again over
        // the change.
        var seen: sys.Version = .unknown;
        s.failed = if (zui.os.private_file.replaceSeen(p.slice(), w.written(), &seen)) |_| false else |_| true;
        if (!s.failed) {
            s.seen = seen;
            s.base = s.state;
        }
    }
};

/// How long the PC has been on, with the time it slept.
fn bootNs() i128 {
    var t: linux.timespec = undefined;
    _ = linux.clock_gettime(.BOOTTIME, &t);
    return @as(i128, t.sec) * std.time.ns_per_s + t.nsec;
}
/// A number for this start of the PC, or 0.
fn thisBoot() u64 {
    var b: [64]u8 = undefined;
    const id = zui.os.private_file.read("/proc/sys/kernel/random/boot_id", &b) catch return 0;
    return std.hash.Wyhash.hash(0, id) | 1;
}

const testing = std.testing;
const testing_dir = zui.os.private_file.testing_dir;

fn full() State {
    var s: State = .{ .warm = .pink, .dark = false, .twelve = true, .wake = false };
    s.cities.len = 0;
    for (0..max_cities) |i| _ = s.cities.add(@intCast(9_000_000 + i));
    for (0..max_alarms) |i| _ = s.alarms.add(.{ .id = @intCast(i + 1), .hour = @intCast(i % 24), .min = @intCast(i), .days = @intCast(i), .on = i % 3 == 0, .date = 20_000, .done = 1_800_000_000, .snooze = if (i == 4) 1_800_000_600 else 0, .missed = 7, .name = .from(if (i == 2) "" else "Up = now, ö  ") });
    s.timer = .{ .all = 60_000, .span = 300_000, .left = 5, .end = 1_800_000_000_123 };
    s.watch = .{ .since = 1_800_000_000_123, .sum = 55 };
    for (0..max_laps) |i| _ = s.watch.laps.add(@intCast(i * 1_000_000));
    return s;
}

test "all of it survives being written and read, and fits" {
    for ([_]State{ .{}, full() }) |s| {
        var w: std.Io.Writer.Allocating = .init(testing.allocator);
        defer w.deinit();
        try s.write(&w.writer);
        try testing.expect(w.written().len < most_bytes);
        const back: State = .parse(w.written());
        var again: std.Io.Writer.Allocating = .init(testing.allocator);
        defer again.deinit();
        try back.write(&again.writer);
        try testing.expectEqualStrings(w.written(), again.written());
        try testing.expectEqual(s.alarms.len, back.alarms.len);
        try testing.expectEqual(s.timer, back.timer);
        try testing.expectEqualSlices(u32, s.cities.all(), back.cities.all());
    }
    try testing.expectEqualStrings("Up = now, ö  ", full().alarms.buf[0].name.slice());
}

test "rubbish is left out" {
    const s: State = .parse(
        \\colour=green
        \\cities=1,x,,1,2
        \\alarm=1 24:00 ------- on 0 0 0 0 x
        \\alarm=2 7:5 MTWTFSS on 0 0 0 0
        \\alarm=2 8:05 MTWTFSS on 0 0 0 0 the same one
        \\alarm=3 7:00 ---- on 0 0 0 0 x
        \\alarm=
        \\alarm=4 7:00 ------- on 0 -5 0 0 x
        \\timer=0 0 0 0
        \\timer=99999999999999 60000 1 0
        \\stopwatch=5
        \\stopwatch=1 2 x
        \\=
        \\nothing
    );
    try testing.expectEqual(Warm.blue, s.warm);
    try testing.expectEqualSlices(u32, &.{ 1, 2 }, s.cities.all());
    try testing.expectEqual(@as(usize, 1), s.alarms.len);
    try testing.expectEqual(@as(u8, 5), s.alarms.buf[0].min);
    try testing.expectEqual(Timer{}, s.timer);
    try testing.expectEqual(@as(i64, 0), s.watch.since);
    try testing.expectEqual(@as(usize, 4), State.parse("").cities.len);
    // Someone took them all away.
    try testing.expectEqual(@as(usize, 0), State.parse("cities=\n").cities.len);
}

test "rubbish of any kind never does harm" {
    var random: std.Random.DefaultPrng = .init(3);
    const r = random.random();
    var w: std.Io.Writer.Allocating = .init(testing.allocator);
    defer w.deinit();
    try full().write(&w.writer);
    const good = w.written();
    const b = try testing.allocator.dupe(u8, good);
    defer testing.allocator.free(b);
    for (0..400) |_| {
        @memcpy(b, good);
        for (0..r.uintLessThan(usize, 40) + 1) |_| b[r.uintLessThan(usize, b.len)] = "0123456789- =\n:x\xff"[r.uintLessThan(usize, 17)];
        const s: State = .parse(b[0..r.uintLessThan(usize, b.len)]);
        _ = s.timer.leftAt(1_800_000_000_000);
        _ = s.watch.round(1_800_000_000_000);
        for (s.alarms.all()) |*a| {
            _ = a.next(&.utc, 1_800_000_000);
            _ = a.due(&.utc, 1_800_000_000);
        }
    }
}

test "two programs change the file in turn, and neither loses the other's change" {
    const dir = try testing_dir.make("noon-state");
    defer testing_dir.removeTree(dir.slice()) catch {};
    var a: Store = .init(testing.allocator, dir);
    defer a.deinit();
    var b: Store = .init(testing.allocator, dir);
    defer b.deinit();
    b.listen();
    a.begin().wake = false;
    a.commit();
    try testing.expect(!a.failed);
    // b didn't look yet, and still keeps it.
    b.begin().warm = .pink;
    b.commit();
    try testing.expect(a.refresh());
    try testing.expect(!a.state.wake and a.state.warm == .pink);
    try testing.expect(!a.refresh());
    // Its own write is nothing new; the other's is.
    try testing.expect(!b.heard());
    a.begin().wake = true;
    a.commit();
    try testing.expect(b.heard());
    try testing.expect(b.state.wake);
    // Without a folder it works, and keeps nothing.
    var none: Store = .init(testing.allocator, null);
    none.begin().wake = false;
    none.commit();
    try testing.expect(!none.state.wake and !none.failed);
}

test "a file that can't be read is put aside and not written over" {
    const dir = try testing_dir.make("noon-unread");
    defer testing_dir.removeTree(dir.slice()) catch {};
    const p = try sys.Path.join(&.{ dir.slice(), file_name });
    const big = try testing.allocator.alloc(u8, most_bytes + 1);
    defer testing.allocator.free(big);
    @memset(big, 'x');
    for (0..2) |_| {
        try zui.os.private_file.replaceQuick(p.slice(), big);
        var a: Store = .init(testing.allocator, dir);
        defer a.deinit();
        try testing.expect(a.unread and !a.aside);
        a.begin().wake = false;
        a.commit();
        try testing.expect(!a.failed and a.aside and !a.unread);
        try testing.expect(!a.refresh());
    }
    for ([_][]const u8{ "clock.unread", "clock.unread-2" }) |name| {
        const kept = try zui.os.private_file.readAlloc(testing.allocator, (try sys.Path.join(&.{ dir.slice(), name })).z(), big.len, null);
        defer testing.allocator.free(kept);
        try testing.expectEqualStrings(big, kept);
    }
}

test "what can't be saved is kept until it can" {
    const dir = try testing_dir.make("noon-full");
    defer testing_dir.removeTree(dir.slice()) catch {};
    var a: Store = .init(testing.allocator, dir);
    defer a.deinit();
    a.begin().wake = false;
    a.commit();
    // Nobody may write there.
    _ = linux.chmod(dir.z(), 0o500);
    a.begin().warm = .pink;
    a.commit();
    if (!a.failed) return error.SkipZigTest; // root may
    try testing.expect(a.begin().warm == .pink);
    a.commit();
    _ = linux.chmod(dir.z(), 0o700);
    _ = a.begin();
    a.commit();
    try testing.expect(!a.failed);
    var b: Store = .init(testing.allocator, dir);
    defer b.deinit();
    try testing.expect(b.state.warm == .pink and !b.state.wake);
}

test "a clock that is set moves what runs, and nothing else does" {
    var s: State = .{};
    const now = 1_800_000_000_000;
    s.mend(7, 5000);
    s.timer.set(300_000);
    s.timer.start(now);
    s.watch.start(now - 10_000);
    _ = s.alarms.add(.{ .id = 1, .hour = 7, .min = 0, .days = 1, .done = 1_800_000_000, .snooze = 1_800_000_600 });
    // An hour back.
    s.mend(7, 5000 - 3_600_000);
    const then = now - 3_600_000;
    try testing.expectEqual(@as(i64, 300_000), s.timer.leftAt(then));
    try testing.expectEqual(@as(i64, 10_000), s.watch.at(then));
    try testing.expectEqual(@as(i64, 1_800_000_000 - 3600), s.alarms.buf[0].done);
    try testing.expectEqual(@as(i64, 1_800_000_600 - 3600), s.alarms.buf[0].snooze);
    // Small steps count once they add up; after the PC was started anew nothing can be told.
    const end = s.timer.end;
    s.mend(7, 5000 - 3_600_000 + 1500);
    try testing.expectEqual(end, s.timer.end);
    s.mend(7, 5000 - 3_600_000 + 3000);
    try testing.expectEqual(end + 3000, s.timer.end);
    s.mend(9, 77);
    try testing.expectEqual(end + 3000, s.timer.end);
    try testing.expectEqual(@as(i64, 77), s.ahead);
}

test "timer and stopwatch: stopping, going on, and never below nothing" {
    var t: Timer = .{};
    t.set(60_000);
    t.start(1000);
    try testing.expectEqual(@as(i64, 50_000), t.leftAt(11_000));
    t.pause(11_000);
    try testing.expectEqual(@as(i64, 50_000), t.leftAt(99_000));
    t.start(20_000);
    try testing.expect(!t.due(69_999) and t.due(70_000));
    try testing.expectEqual(@as(i64, 0), t.leftAt(80_000));
    t.more(80_000);
    try testing.expectEqual(@as(i64, 300_000), t.leftAt(80_000));
    t.reset();
    try testing.expectEqual(Timer{ .all = 60_000, .span = 60_000, .left = 60_000 }, t);
    t.set(-5);
    try testing.expectEqual(@as(i64, 1000), t.all);

    var w: Watch = .{};
    w.start(1000);
    w.lap(3000);
    w.stop(4000);
    try testing.expectEqual(@as(i64, 3000), w.at(9000));
    w.start(10_000);
    try testing.expectEqual(@as(i64, 2000), w.round(11_000));
    w.lap(11_000);
    try testing.expectEqualSlices(i64, &.{ 2000, 2000 }, w.laps.all());
    // Someone set the PC's clock back.
    try testing.expectEqual(@as(i64, 3000), w.at(5));
}

test "a change made while the other has the file waits, and both are kept" {
    const dir = try testing_dir.make("noon-busy");
    defer testing_dir.removeTree(dir.slice()) catch {};
    var a: Store = .init(testing.allocator, dir);
    defer a.deinit();
    var b: Store = .init(testing.allocator, dir);
    defer b.deinit();
    for ([_]*Store{ &a, &b }) |s| s.patience_ms = 5;
    {
        const s = a.begin();
        s.timer.set(60_000);
        for (1..5) |i| _ = s.alarms.add(.{ .id = @intCast(i), .hour = 7, .min = @intCast(i), .days = 1, .name = .from("Up") });
        a.commit();
    }
    // a is writing: an alarm rang and was stopped, and another one was deleted.
    {
        const s = a.begin();
        s.alarm(1).?.done = 50;
        s.alarm(1).?.on = false;
        s.alarms.remove(3);
        s.timer.start(5000);
    }
    {
        const s = b.begin();
        s.warm = .pink;
        s.alarm(1).?.name = .from("Later");
        s.alarm(4).?.min = 40;
        s.alarms.remove(1);
        _ = s.alarms.add(.{ .id = 5, .hour = 9, .min = 0, .days = 2, .name = .from("New") });
        b.commit();
        try testing.expect(b.failed and b.busy);
        // Looking changes nothing, and is no reason to say that something isn't saved.
        var c: Store = .init(testing.allocator, dir);
        defer c.deinit();
        c.patience_ms = 5;
        _ = c.begin();
        c.commit();
        try testing.expect(c.busy and !c.failed);
    }
    a.commit();
    try testing.expect(!a.failed);
    // What the other wrote comes in without what waits going out.
    try testing.expect(b.refresh() and b.failed);
    try testing.expect(b.state.warm == .pink and b.state.timer.end != 0);
    _ = b.begin();
    b.commit();
    try testing.expect(!b.failed and !b.busy);
    try testing.expect(a.refresh());
    const s = &a.state;
    try testing.expect(s.warm == .pink and s.timer.end != 0);
    try testing.expectEqual(3, s.alarms.len);
    try testing.expectEqualStrings("Later", s.alarm(1).?.name.slice());
    try testing.expect(s.alarm(1).?.done == 50 and !s.alarm(1).?.on);
    try testing.expect(s.alarm(2) == null and s.alarm(3) != null and s.alarm(4) == null);
    try testing.expectEqualStrings("New", s.alarm(5).?.name.slice());
}

test "what is still waiting is saved at the end" {
    const dir = try testing_dir.make("noon-end");
    defer testing_dir.removeTree(dir.slice()) catch {};
    var a: Store = .init(testing.allocator, dir);
    defer a.deinit();
    {
        var b: Store = .init(testing.allocator, dir);
        defer b.deinit();
        b.patience_ms = 5;
        a.begin().wake = false;
        b.begin().warm = .pink;
        b.commit();
        try testing.expect(b.failed);
        a.commit();
    }
    try testing.expect(a.refresh());
    try testing.expect(a.state.warm == .pink and !a.state.wake);
}

test "two programs that change the file all the time lose nothing" {
    const dir = try testing_dir.make("noon-both");
    defer testing_dir.removeTree(dir.slice()) catch {};
    const each = 60;
    const work = struct {
        fn f(d: sys.Path, first: u32) void {
            var s: Store = .init(std.heap.page_allocator, d);
            defer s.deinit();
            // Less than a write takes: often it has to wait for the next one.
            s.patience_ms = 1;
            for (0..each) |i| {
                const st = s.begin();
                if (first == 0) st.warm = if (i % 2 == 0) .pink else .orange else st.wake = i % 2 == 0;
                if (i < 20) _ = st.alarms.add(.{ .id = first + @as(u32, @intCast(i)) + 1, .hour = 1, .min = 1, .days = 1 }) else if (i < 40) {
                    if (st.alarm(first + @as(u32, @intCast(i)) - 19)) |a| a.min = 30;
                }
                s.commit();
            }
        }
    }.f;
    const t = try std.Thread.spawn(.{}, work, .{ dir, 0 });
    work(dir, 100);
    t.join();
    var s: Store = .init(testing.allocator, dir);
    defer s.deinit();
    try testing.expectEqual(40, s.state.alarms.len);
    for (s.state.alarms.all()) |*a| try testing.expectEqual(30, a.min);
    try testing.expect(s.state.warm == .orange and !s.state.wake);
}
