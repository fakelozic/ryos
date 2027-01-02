//! Times as people say them.

const std = @import("std");
const civil = @import("shared").civil;
const print = std.fmt.bufPrint;

extern "c" fn setlocale(c_int, [*:0]const u8) ?[*:0]const u8;
extern "c" fn nl_langinfo(c_int) [*:0]const u8;

/// Whether the desktop's language says 3:05 PM and not 15:05.
pub fn twelveHours() bool {
    _ = setlocale(2, ""); // LC_TIME
    const f = std.mem.span(nl_langinfo(0x2002A)); // T_FMT
    for ([_][]const u8{ "%r", "%I", "%l", "%p" }) |x| if (std.mem.find(u8, f, x) != null) return true;
    return false;
}

/// "7:05", and "15:05" where the day has 24 hours.
pub fn hm(h: u32, m: u32, twelve: bool, buf: []u8) []const u8 {
    if (twelve) return print(buf, "{d}:{d:0>2}", .{ if (h % 12 == 0) 12 else h % 12, m }) catch "";
    return print(buf, "{d:0>2}:{d:0>2}", .{ h, m }) catch "";
}
/// What follows it: "AM", or nothing.
pub fn half(h: u32, twelve: bool) []const u8 {
    return if (!twelve) "" else if (h < 12) "AM" else "PM";
}
/// Both: "7:05 AM".
pub fn clock(h: u32, m: u32, twelve: bool, buf: []u8) []const u8 {
    var b: [8]u8 = undefined;
    const t = hm(h, m, twelve, &b);
    return if (twelve) print(buf, "{s} {s}", .{ t, half(h, twelve) }) catch "" else print(buf, "{s}", .{t}) catch "";
}
/// An hour on the line under the picture: "Midnight", "6 AM", "18:00".
pub fn hour(h: u32, twelve: bool, buf: []u8) []const u8 {
    if (h % 24 == 0) return "Midnight";
    if (h == 12) return "Noon";
    if (twelve) return print(buf, "{d} {s}", .{ h % 12, half(h, true) }) catch "";
    return print(buf, "{d}:00", .{h}) catch "";
}

/// How far another place's clocks are from yours: "5½ hours behind".
pub fn apart(min: i32, buf: []u8) []const u8 {
    if (min == 0) return "Same time as you";
    const way = if (min > 0) "ahead" else "behind";
    const a = @abs(min);
    const h = a / 60;
    const m = a % 60;
    if (m == 0) return print(buf, "{d} hour{s} {s}", .{ h, if (h == 1) "" else "s", way }) catch "";
    if (m == 30) {
        if (h == 0) return print(buf, "½ hour {s}", .{way}) catch "";
        return print(buf, "{d}½ hours {s}", .{ h, way }) catch "";
    }
    if (h == 0) return print(buf, "{d} min {s}", .{ m, way }) catch "";
    return print(buf, "{d} h {d} min {s}", .{ h, m, way }) catch "";
}

/// "2 days 3 h", "23 h 52 min", "5 min".
pub fn span(min: i64, buf: []u8) []const u8 {
    const m: u64 = @intCast(@max(0, min));
    const d = m / 1440;
    const h = m / 60 % 24;
    if (d > 0) {
        const s = if (d == 1) "" else "s";
        if (h == 0) return print(buf, "{d} day{s}", .{ d, s }) catch "";
        return print(buf, "{d} day{s} {d} h", .{ d, s, h }) catch "";
    }
    if (h == 0) return print(buf, "{d} min", .{m}) catch "";
    if (m % 60 == 0) return print(buf, "{d} h", .{h}) catch "";
    return print(buf, "{d} h {d} min", .{ h, m % 60 }) catch "";
}

/// "Monday to Friday", "Sat, Sun"; `once` when there is none.
pub fn days(set: u7, once: []const u8, buf: []u8) []const u8 {
    switch (set) {
        0 => return once,
        0b1111111 => return "Every day",
        0b0011111 => return "Monday to Friday",
        0b1100000 => return "Saturday and Sunday",
        else => {},
    }
    var w: std.Io.Writer = .fixed(buf);
    for (civil.day_names, 0..) |n, i| if (set >> @intCast(i) & 1 != 0) {
        const all = @popCount(set) == 1;
        w.print("{s}{s}", .{ if (w.end == 0) "" else ", ", if (all) n else n[0..3] }) catch return "";
    };
    return w.buffered();
}

/// "Wednesday, December 23"
pub fn date(day: i32, buf: []u8) []const u8 {
    const d = civil.fromDays(day);
    return print(buf, "{s}, {s} {d}", .{ civil.day_names[civil.weekday(day)], civil.month_names[d.month - 1], d.day }) catch "";
}

/// What a timer has left: "25:00", "1:05:09". A second that has begun counts whole.
pub fn left(ms: i64, buf: []u8) []const u8 {
    const s: u64 = @intCast(@divFloor(@max(0, ms) + 999, 1000));
    return digits(s, buf);
}
fn digits(s: u64, buf: []u8) []const u8 {
    if (s >= 3600) return print(buf, "{d}:{d:0>2}:{d:0>2}", .{ s / 3600, s / 60 % 60, s % 60 }) catch "";
    return print(buf, "{d}:{d:0>2}", .{ s / 60, s % 60 }) catch "";
}
/// A stopwatch's: "1:05", and what follows it, ".09".
pub fn passed(ms: i64, buf: []u8) []const u8 {
    return digits(@intCast(@divFloor(@max(0, ms), 1000)), buf);
}
pub fn hundredths(ms: i64, buf: []u8) []const u8 {
    return print(buf, ".{d:0>2}", .{@as(u64, @intCast(@divFloor(@mod(@max(0, ms), 1000), 10)))}) catch "";
}

/// A timer's length in words: "25 min", "1 hour".
pub fn length(ms: i64, buf: []u8) []const u8 {
    const s: u64 = @intCast(@divFloor(@max(0, ms), 1000));
    if (s % 3600 == 0 and s > 0) return print(buf, "{d} hour{s}", .{ s / 3600, if (s == 3600) "" else "s" }) catch "";
    if (s % 60 == 0) return if (s < 3600) print(buf, "{d} min", .{s / 60}) catch "" else span(@intCast(s / 60), buf);
    return digits(s, buf);
}

test "as people say them" {
    var b: [80]u8 = undefined;
    const eq = std.testing.expectEqualStrings;
    try eq("12:05 AM", clock(0, 5, true, &b));
    try eq("12:00 PM", clock(12, 0, true, &b));
    try eq("00:05", clock(0, 5, false, &b));
    try eq("6 AM", hour(6, true, &b));
    try eq("18:00", hour(18, false, &b));
    try eq("Midnight", hour(24, false, &b));
    try eq("5½ hours behind", apart(-330, &b));
    try eq("1 hour ahead", apart(60, &b));
    try eq("½ hour ahead", apart(30, &b));
    try eq("5 h 45 min ahead", apart(345, &b));
    try eq("Same time as you", apart(0, &b));
    try eq("23 h 52 min", span(1432, &b));
    try eq("1 day", span(1440, &b));
    try eq("2 days 3 h", span(3065, &b));
    try eq("0 min", span(-4, &b));
    try eq("Mon, Wed, Sun", days(0b1000101, "Once", &b));
    try eq("Tuesday", days(0b0000010, "Once", &b));
    try eq("Once", days(0, "Once", &b));
    try eq("Wednesday, December 23", date(civil.toDays(.{ .year = 2026, .month = 12, .day = 23 }), &b));
    try eq("25:00", left(25 * 60_000, &b));
    try eq("0:01", left(1, &b));
    try eq("0:00", left(0, &b));
    try eq("1:05:09", left(3_909_000, &b));
    try eq("0:59", passed(59_999, &b));
    try eq(".99", hundredths(59_999, &b));
    try eq("1 hour", length(3_600_000, &b));
    try eq("1 h 5 min", length(65 * 60_000, &b));
    try eq("1:30", length(90_000, &b));
}
