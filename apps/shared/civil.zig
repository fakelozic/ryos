//! Days, dates and weekdays. A day is counted from 1970-01-01.

const std = @import("std");

pub const day_s = 86400;

pub const Date = struct { year: i32, month: u8, day: u8 };

/// Howard Hinnant's "days from civil" and back (public domain).
pub fn toDays(d: Date) i32 {
    const y = d.year - @intFromBool(d.month <= 2);
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const m: i32 = d.month;
    const doy = @divFloor(153 * (if (m > 2) m - 3 else m + 9) + 2, 5) + d.day - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

pub fn fromDays(days: i32) Date {
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const month: u8 = @intCast(if (mp < 10) mp + 3 else mp - 9);
    return .{ .year = yoe + era * 400 + @intFromBool(month <= 2), .month = month, .day = @intCast(doy - @divFloor(153 * mp + 2, 5) + 1) };
}

/// Monday is 0, Sunday 6.
pub fn weekday(days: i32) u3 {
    return @intCast(@mod(days + 3, 7));
}

/// The day a local time (seconds, as if it were UTC) is on.
pub fn dayOf(local: i64) i32 {
    return @intCast(@divFloor(local, day_s));
}
/// Its seconds since midnight.
pub fn secondOf(local: i64) u32 {
    return @intCast(@mod(local, day_s));
}
/// The day of the year, the first is 0.
pub fn dayOfYear(days: i32) u16 {
    return @intCast(days - toDays(.{ .year = fromDays(days).year, .month = 1, .day = 1 }));
}

pub const day_names = [7][]const u8{ "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday" };
pub const month_names = [12][]const u8{ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" };

test "every day there and back, and the week goes on" {
    var d = toDays(.{ .year = 1890, .month = 1, .day = 1 });
    const end = toDays(.{ .year = 2110, .month = 1, .day = 1 });
    var before = fromDays(d - 1);
    while (d < end) : (d += 1) {
        const c = fromDays(d);
        try std.testing.expectEqual(d, toDays(c));
        try std.testing.expect(c.day == before.day + 1 or c.day == 1);
        before = c;
    }
    try std.testing.expectEqual(@as(i32, 0), toDays(.{ .year = 1970, .month = 1, .day = 1 }));
    try std.testing.expectEqual(@as(u3, 3), weekday(0));
    // 2026-12-23 is a Wednesday, and 2028 has a 29th of February.
    try std.testing.expectEqualStrings("Wednesday", day_names[weekday(toDays(.{ .year = 2026, .month = 12, .day = 23 }))]);
    try std.testing.expectEqual(@as(u16, 59), dayOfYear(toDays(.{ .year = 2028, .month = 2, .day = 29 })));
    try std.testing.expectEqual(@as(i32, -1), dayOf(-1));
}
