//! Which hour of the day it is here.

const std = @import("std");
const zui = @import("zui");

const Tm = extern struct { sec: c_int, min: c_int, hour: c_int, mday: c_int, mon: c_int, year: c_int, wday: c_int, yday: c_int, isdst: c_int, gmtoff: c_long, zone: ?[*:0]const u8 };
extern "c" fn localtime_r(t: *const i64, out: *Tm) ?*Tm;
extern "c" fn time(out: ?*i64) i64;
extern "c" fn tzset() void;

/// `left`: so many seconds until the next hour begins.
pub fn now() struct { hour: u5, left: u32 } {
    // This computer may have gone to another country.
    tzset();
    const seconds = time(null);
    var out: Tm = undefined;
    const got = localtime_r(&seconds, &out) orelse return .{ .hour = 12, .left = 3600 };
    return .{ .hour = @intCast(std.math.clamp(got.hour, 0, 23)), .left = @intCast(3600 - std.math.clamp(got.min * 60 + got.sec, 0, 3599)) };
}
