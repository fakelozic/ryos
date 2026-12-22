//! Numbers and times as people say them.

const std = @import("std");
const Metric = @import("model.zig").Metric;
const print = std.fmt.bufPrint;

/// An app's own number: "3.4%", "820 MB".
pub fn amount(m: Metric, v: f32, buf: []u8) []const u8 {
    return switch (m) {
        .cpu, .gpu => if (v < 0.05) "0%" else if (v < 9.95) print(buf, "{d:.1}%", .{v}) catch "" else print(buf, "{d:.0}%", .{v}) catch "",
        .mem => if (v < 0.9995) print(buf, "{d} MB", .{@as(u32, @intFromFloat(@round(v * 1024)))}) catch "" else print(buf, "{d:.1} GB", .{v}) catch "",
        .disk, .net => if (v < 0.005 or (m == .disk and v < 0.05)) "0" else speed(v, buf),
    };
}

/// The whole PC's: steadier.
pub fn whole(m: Metric, v: f32, buf: []u8) []const u8 {
    return switch (m) {
        .cpu, .gpu => print(buf, "{d:.0}%", .{v}) catch "",
        .mem => print(buf, "{d:.1} GB", .{v}) catch "",
        .disk, .net => speed(v, buf),
    };
}

fn speed(v: f32, buf: []u8) []const u8 {
    if (v >= 999.5) return print(buf, "{d:.1} GB/s", .{v / 1000}) catch "";
    if (v >= 99.95) return print(buf, "{d:.0} MB/s", .{v}) catch "";
    if (v < 0.095 and v >= 0.005) return print(buf, "{d:.2} MB/s", .{v}) catch "";
    return print(buf, "{d:.1} MB/s", .{v}) catch "";
}

/// "1 process", "2 processes".
pub fn many(n: u64, comptime word: []const u8, buf: []u8) []const u8 {
    const plural = comptime if (std.mem.endsWith(u8, word, "s")) word ++ "es" else word ++ "s";
    return print(buf, "{d} {s}", .{ n, if (n == 1) word else plural }) catch "";
}

pub fn ago(secs: i64, buf: []u8) []const u8 {
    const s: u64 = @intCast(@max(1, secs));
    if (s < 60) return many(s, "second", buf);
    if (s < 3600) return many(s / 60, "minute", buf);
    if (s < 48 * 3600) return many(s / 3600, "hour", buf);
    return many(s / 86400, "day", buf);
}

/// How far back a second in the picture is.
pub fn back(secs: u64, buf: []u8) []const u8 {
    if (secs == 0) return "Now";
    var b: [32]u8 = undefined;
    if (secs < 60) return print(buf, "{s} ago", .{many(secs, "second", &b)}) catch "";
    if (secs == 60) return "1 minute ago";
    return print(buf, "1 minute {s} ago", .{many(secs - 60, "second", &b)}) catch "";
}

const Tm = extern struct { sec: c_int, min: c_int, hour: c_int, mday: c_int, mon: c_int, year: c_int, wday: c_int, yday: c_int, isdst: c_int, gmtoff: c_long, zone: ?[*:0]const u8 };
extern "c" fn localtime_r(*const c_long, *Tm) ?*Tm;
extern "c" fn setlocale(c_int, [*:0]const u8) ?[*:0]const u8;
extern "c" fn nl_langinfo(c_int) [*:0]const u8;

/// Whether the desktop's language says 3:05 PM and not 15:05.
pub fn twelveHours() bool {
    _ = setlocale(2, ""); // LC_TIME
    const f = std.mem.span(nl_langinfo(0x2002A)); // T_FMT
    for ([_][]const u8{ "%r", "%I", "%l", "%p" }) |x| if (std.mem.find(u8, f, x) != null) return true;
    return false;
}

/// "3:05 PM" today, "Mon 3:05 PM" this week, "12 Dec" before.
pub fn clock(t: i64, now: i64, twelve: bool, buf: []u8) []const u8 {
    var a: Tm = undefined;
    var b: Tm = undefined;
    const tl: c_long = t;
    const nl: c_long = now;
    if (localtime_r(&tl, &a) == null or localtime_r(&nl, &b) == null) return "";
    return clockOf(&a, a.yday == b.yday and a.year == b.year, now - t < 6 * 86400, twelve, buf);
}

fn clockOf(a: *const Tm, today: bool, week: bool, twelve: bool, buf: []u8) []const u8 {
    const days = [_][]const u8{ "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };
    const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
    if (!today and !week) return print(buf, "{d} {s}", .{ @as(u32, @intCast(a.mday)), months[@intCast(a.mon)] }) catch "";
    const day = if (today) "" else days[@intCast(a.wday)];
    const gap = if (today) "" else " ";
    const h: u32 = @intCast(a.hour);
    const min: u32 = @intCast(a.min);
    if (!twelve) return print(buf, "{s}{s}{d}:{d:0>2}", .{ day, gap, h, min }) catch "";
    return print(buf, "{s}{s}{d}:{d:0>2} {s}", .{ day, gap, if (h % 12 == 0) 12 else h % 12, min, if (h < 12) "AM" else "PM" }) catch "";
}

test "numbers as people say them" {
    var b: [64]u8 = undefined;
    const eq = std.testing.expectEqualStrings;
    try eq("0%", amount(.cpu, 0.04, &b));
    try eq("3.4%", amount(.cpu, 3.42, &b));
    try eq("10%", amount(.cpu, 9.96, &b));
    try eq("820 MB", amount(.mem, 820.0 / 1024.0, &b));
    try eq("1.0 GB", amount(.mem, 0.9999, &b));
    try eq("0", amount(.disk, 0.01, &b));
    try eq("0.02 MB/s", amount(.net, 0.02, &b));
    try eq("51.4 MB/s", amount(.disk, 51.42, &b));
    try eq("512 MB/s", whole(.disk, 512.3, &b));
    try eq("1.2 GB/s", whole(.disk, 1234, &b));
    try eq("0.0 MB/s", whole(.net, 0, &b));
    try eq("1 process", many(1, "process", &b));
    try eq("12 processes", many(12, "process", &b));
    try eq("3 hours", ago(3 * 3600 + 100, &b));
    try eq("1 minute 5 seconds ago", back(65, &b));
    var t: Tm = undefined;
    t.hour = 0;
    t.min = 5;
    t.wday = 1;
    t.mday = 12;
    t.mon = 11;
    try eq("12:05 AM", clockOf(&t, true, true, true, &b));
    try eq("Mon 0:05", clockOf(&t, false, true, false, &b));
    try eq("12 Dec", clockOf(&t, false, false, false, &b));
}
