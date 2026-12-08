//! Local time, from glibc (it reads /etc/localtime and TZ the way every other program does).

const std = @import("std");
const sys = @import("sys.zig");

const Tm = extern struct {
    sec: c_int,
    min: c_int,
    hour: c_int,
    mday: c_int,
    mon: c_int,
    year: c_int,
    wday: c_int,
    yday: c_int,
    isdst: c_int,
    gmtoff: c_long,
    zone: ?[*:0]const u8,
};

extern "c" fn localtime_r(t: *const i64, out: *Tm) ?*Tm;

const days = [_][]const u8{ "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };
const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };

pub const Local = struct {
    tm: Tm,

    /// "Mon 8 Dec"
    pub fn date(l: *const Local, buf: []u8) []const u8 {
        const wday: usize = @intCast(std.math.clamp(l.tm.wday, 0, 6));
        const mon: usize = @intCast(std.math.clamp(l.tm.mon, 0, 11));
        return std.fmt.bufPrint(buf, "{s} {d} {s}", .{ days[wday], l.tm.mday, months[mon] }) catch "";
    }

    /// "16:04" (the lock screen)
    pub fn hourMinute(l: *const Local, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2}", .{ @as(u32, @intCast(l.tm.hour)), @as(u32, @intCast(l.tm.min)) }) catch "";
    }

    /// "Monday, 8 December" (the lock screen)
    pub fn longDate(l: *const Local, buf: []u8) []const u8 {
        const wday: usize = @intCast(std.math.clamp(l.tm.wday, 0, 6));
        const mon: usize = @intCast(std.math.clamp(l.tm.mon, 0, 11));
        return std.fmt.bufPrint(buf, "{s}, {d} {s}", .{ long_days[wday], l.tm.mday, long_months[mon] }) catch "";
    }

    /// "16:04:09"
    pub fn time(l: *const Local, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2}:{d:0>2}", .{
            @as(u32, @intCast(l.tm.hour)), @as(u32, @intCast(l.tm.min)), @as(u32, @intCast(l.tm.sec)),
        }) catch "";
    }
};

const long_days = [_][]const u8{ "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" };
const long_months = [_][]const u8{ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" };

pub fn now() Local {
    const t: i64 = @intCast(sys.wallNs() / std.time.ns_per_s);
    return at(t);
}

pub fn at(t: i64) Local {
    var tm: Tm = std.mem.zeroes(Tm);
    _ = localtime_r(&t, &tm);
    return .{ .tm = tm };
}

test "local time formats as the panel shows it" {
    const l: Local = .{ .tm = .{ .sec = 9, .min = 4, .hour = 16, .mday = 8, .mon = 11, .year = 126, .wday = 1, .yday = 341, .isdst = 0, .gmtoff = 0, .zone = null } };
    var a: [32]u8 = undefined;
    var b: [32]u8 = undefined;
    try std.testing.expectEqualStrings("Mon 8 Dec", l.date(&a));
    try std.testing.expectEqualStrings("16:04:09", l.time(&b));
    try std.testing.expectEqualStrings("16:04", l.hourMinute(&b));
    try std.testing.expectEqualStrings("Monday, 8 December", l.longDate(&a));
}
