//! The time and the month, for people.

const std = @import("std");
const sys = @import("zui").os.sys;
const linux = std.os.linux;

pub const Local = struct {
    year: i32,
    /// 1 to 12.
    month: u8,
    day: u8,
    /// Monday is 0.
    weekday: u8,
    hour: u8,
    minute: u8,
    second: u8,

    pub fn sameDay(a: Local, b: Local) bool {
        return a.year == b.year and a.month == b.month and a.day == b.day;
    }
};

const Tm = extern struct { sec: c_int, min: c_int, hour: c_int, mday: c_int, mon: c_int, year: c_int, wday: c_int, yday: c_int, isdst: c_int, gmtoff: c_long, zone: ?[*:0]const u8 };
extern "c" fn localtime_r(t: *const i64, out: *Tm) ?*Tm;
extern "c" fn tzset() void;

/// Looks again where this PC is, in case that changed.
pub fn settle() void {
    tzset();
}

/// Hears at once when this PC gets another time zone: a file is put in the place of another.
pub const Moved = struct {
    /// -1: nobody tells us, and the next minute looks.
    fd: sys.fd_t = -1,

    pub fn init(folder: [*:0]const u8) Moved {
        const fd: sys.fd_t = @intCast(sys.check(linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC)) catch return .{});
        _ = sys.check(linux.inotify_add_watch(fd, folder, linux.IN.MOVED_TO | linux.IN.CREATE | linux.IN.ONLYDIR)) catch {
            sys.close(fd);
            return .{};
        };
        return .{ .fd = fd };
    }
    pub fn deinit(m: *Moved) void {
        if (m.fd >= 0) sys.close(m.fd);
    }
    pub fn take(m: *Moved) bool {
        if (m.fd < 0) return false;
        var any = false;
        var buf: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;
        while (true) {
            const n = sys.read(m.fd, &buf) catch 0;
            if (n == 0) return any;
            var i: usize = 0;
            while (i < n) {
                const e: *const linux.inotify_event = @ptrCast(@alignCast(&buf[i]));
                if (e.getName()) |name| any = any or std.mem.eql(u8, name, "localtime");
                i += @sizeOf(linux.inotify_event) + e.len;
            }
        }
    }
};

pub fn local(seconds: i64) Local {
    var out: Tm = undefined;
    const got = localtime_r(&seconds, &out) orelse return .{ .year = 1970, .month = 1, .day = 1, .weekday = 3, .hour = 0, .minute = 0, .second = 0 };
    return .{
        .year = got.year + 1900,
        .month = @intCast(got.mon + 1),
        .day = @intCast(got.mday),
        .weekday = @intCast(@mod(got.wday + 6, 7)),
        .hour = @intCast(got.hour),
        .minute = @intCast(got.min),
        .second = @intCast(got.sec),
    };
}

pub const months = [_][]const u8{ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" };
pub const weekdays = [_][]const u8{ "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" };

pub const long_weekdays = [_][]const u8{ "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday" };

pub const Day = struct { year: i32, month: u8, day: u8 };

pub fn daysIn(year: i32, month: u8) u8 {
    return switch (month) {
        2 => if (@mod(year, 4) == 0 and (@mod(year, 100) != 0 or @mod(year, 400) == 0)) 29 else 28,
        4, 6, 9, 11 => 30,
        else => 31,
    };
}

/// Days since 1 January 1970.
pub fn number(d: Day) i64 {
    // Years that begin in March, so the odd day of a leap year comes last.
    const y: i64 = @as(i64, d.year) - @intFromBool(d.month <= 2);
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const m: i64 = d.month;
    const doy = @divFloor(153 * (if (m > 2) m - 3 else m + 9) + 2, 5) + d.day - 1;
    return era * 146097 + yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy - 719468;
}

/// `by` months from `year`, `month`.
pub fn monthFrom(year: i32, month: u8, by: i32) struct { i32, u8 } {
    const all = @as(i64, year) * 12 + month - 1 + by;
    return .{ @intCast(@divFloor(all, 12)), @intCast(@mod(all, 12) + 1) };
}

/// The six weeks a month lies in, the first from a Monday on.
pub fn weeks(year: i32, month: u8) [42]Day {
    const lead: i32 = @intCast(@mod(number(.{ .year = year, .month = month, .day = 1 }) + 3, 7));
    const before = monthFrom(year, month, -1);
    const after = monthFrom(year, month, 1);
    const last = daysIn(before[0], before[1]);
    const long = daysIn(year, month);
    var out: [42]Day = undefined;
    for (&out, 0..) |*o, i| {
        const d = @as(i32, @intCast(i)) - lead + 1;
        o.* = if (d < 1) .{ .year = before[0], .month = before[1], .day = @intCast(last + d) } else if (d > long) .{ .year = after[0], .month = after[1], .day = @intCast(d - long) } else .{ .year = year, .month = month, .day = @intCast(d) };
    }
    return out;
}

test "months lie in their weeks" {
    const t = std.testing;
    const dec = weeks(2026, 12);
    // 1 December 2026 is a Tuesday.
    try t.expectEqual(Day{ .year = 2026, .month = 11, .day = 30 }, dec[0]);
    try t.expectEqual(Day{ .year = 2026, .month = 12, .day = 1 }, dec[1]);
    try t.expectEqual(Day{ .year = 2027, .month = 1, .day = 10 }, dec[41]);
    // February 2021 begins on a Monday and has four whole weeks; 2028 is a leap year.
    const feb = weeks(2021, 2);
    try t.expectEqual(Day{ .year = 2021, .month = 2, .day = 1 }, feb[0]);
    try t.expectEqual(Day{ .year = 2021, .month = 3, .day = 1 }, feb[28]);
    try t.expectEqual(29, daysIn(2028, 2));
    try t.expectEqual(28, daysIn(2100, 2));
    try t.expectEqual(.{ 2025, 11 }, monthFrom(2026, 1, -2));
    try t.expectEqual(.{ 2027, 1 }, monthFrom(2026, 12, 1));
    try t.expectEqual(0, number(.{ .year = 1970, .month = 1, .day = 1 }));
    try t.expectEqual(20_811, number(.{ .year = 2026, .month = 12, .day = 24 }));
}

test "another time zone is heard of at once, and nothing else in that folder" {
    const files = @import("zui").os.private_file;
    const dir = try files.testing_dir.make("ryo-zone");
    defer files.testing_dir.removeTree(dir.slice()) catch {};
    var m: Moved = .init(dir.z());
    defer m.deinit();
    try std.testing.expect(!m.take());
    // As systemd does it: a link beside it, which takes its place.
    const new = try sys.Path.join(&.{ dir.slice(), ".#localtime12" });
    const place = try sys.Path.join(&.{ dir.slice(), "localtime" });
    _ = try sys.check(linux.symlink("/usr/share/zoneinfo/Europe/Lisbon", new.z()));
    try std.testing.expect(!m.take());
    _ = try sys.check(linux.rename(new.z(), place.z()));
    try std.testing.expect(m.take());
    try std.testing.expect(!m.take());
    var none: Moved = .init("/not/there");
    try std.testing.expect(none.fd < 0 and !none.take());
}
