//! Numbers and times as people say them.

const std = @import("std");
const Metric = @import("model.zig").Metric;
const print = std.fmt.bufPrint;

/// "3.4%", "820 MB", "120 KB/s"; "—" for what isn't known.
pub fn amount(m: Metric, v: f32, buf: []u8) []const u8 {
    if (std.math.isNan(v)) return "—";
    return switch (m) {
        .cpu, .gpu => if (v < 0.05) "0%" else if (v < 9.95) print(buf, "{d:.1}%", .{v}) catch "" else print(buf, "{d:.0}%", .{v}) catch "",
        .mem => if (v * 1024 < 999.5) print(buf, "{d:.0} MB", .{v * 1024}) catch "" else if (v < 999.5) print(buf, "{d:.1} GB", .{v}) catch "" else print(buf, "{d:.1} TB", .{v / 1024}) catch "",
        .disk, .net => speed(v, buf),
    };
}

fn speed(v: f32, buf: []u8) []const u8 {
    if (v < 0.0005) return "0 KB/s";
    if (v < 0.9995) return print(buf, "{d:.0} KB/s", .{v * 1000}) catch "";
    if (v < 99.95) return print(buf, "{d:.1} MB/s", .{v}) catch "";
    if (v < 999.5) return print(buf, "{d:.0} MB/s", .{v}) catch "";
    return print(buf, "{d:.1} GB/s", .{v / 1000}) catch "";
}

/// A round number for the picture's side: "100%", "16 GB", "2.5 MB/s".
pub fn mark(m: Metric, v: f32, buf: []u8) []const u8 {
    const unit = switch (m) {
        .cpu, .gpu => "%",
        .mem => " GB",
        .disk, .net => if (v < 1) " KB/s" else if (v < 1000) " MB/s" else " GB/s",
    };
    const n = switch (m) {
        .cpu, .gpu, .mem => v,
        .disk, .net => if (v < 1) v * 1000 else if (v < 1000) v else v / 1000,
    };
    return if (n == @round(n)) print(buf, "{d:.0}{s}", .{ n, unit }) catch "" else print(buf, "{d:.1}{s}", .{ n, unit }) catch "";
}

/// "1,234,567".
pub fn whole(n: u64, buf: []u8) []const u8 {
    var b: [24]u8 = undefined;
    const d = print(&b, "{d}", .{n}) catch return "";
    var w: std.Io.Writer = .fixed(buf);
    for (d, 0..) |c, i| {
        if (i > 0 and (d.len - i) % 3 == 0) w.writeByte(',') catch return "";
        w.writeByte(c) catch return "";
    }
    return w.buffered();
}

/// "1 process", "2 processes".
pub fn many(n: u64, comptime word: []const u8, buf: []u8) []const u8 {
    const plural = comptime if (std.mem.endsWith(u8, word, "s") or std.mem.endsWith(u8, word, "ch")) word ++ "es" else word ++ "s";
    return print(buf, "{d} {s}", .{ n, if (n == 1) word else plural }) catch "";
}

pub fn ago(secs: i64, buf: []u8) []const u8 {
    const s: u64 = @intCast(@max(1, secs));
    if (s < 60) return many(s, "second", buf);
    if (s < 3600) return many(s / 60, "minute", buf);
    if (s < 48 * 3600) return many(s / 3600, "hour", buf);
    return many(s / 86400, "day", buf);
}

/// How far back, short: "45s", "2m", "1m 30s", "1h".
pub fn back(secs: u64, buf: []u8) []const u8 {
    if (secs < 60) return print(buf, "{d}s", .{secs}) catch "";
    if (secs % 3600 == 0) return print(buf, "{d}h", .{secs / 3600}) catch "";
    if (secs % 60 == 0) return print(buf, "{d}m", .{secs / 60}) catch "";
    return print(buf, "{d}m {d}s", .{ secs / 60, secs % 60 }) catch "";
}

/// How long something has lasted: "45 s", "12 min", "8 h 16 min", "3 days 4 h".
pub fn span(secs: u64, buf: []u8) []const u8 {
    const m = secs / 60;
    const h = m / 60;
    if (secs < 60) return print(buf, "{d} s", .{secs}) catch "";
    if (h == 0) return print(buf, "{d} min", .{m}) catch "";
    if (h < 24) return print(buf, "{d} h {d} min", .{ h, m % 60 }) catch "";
    return print(buf, "{d} {s} {d} h", .{ h / 24, if (h < 48) "day" else "days", h % 24 }) catch "";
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

/// "3:05:09 PM", or "15:05:09".
pub fn second(t: i64, twelve: bool, buf: []u8) []const u8 {
    var a: Tm = undefined;
    const l: c_long = t;
    if (localtime_r(&l, &a) == null) return "";
    const h: u32 = @intCast(a.hour);
    const min: u32 = @intCast(a.min);
    const sec: u32 = @intCast(a.sec);
    if (!twelve) return print(buf, "{d}:{d:0>2}:{d:0>2}", .{ h, min, sec }) catch "";
    return print(buf, "{d}:{d:0>2}:{d:0>2} {s}", .{ if (h % 12 == 0) 12 else h % 12, min, sec, if (h < 12) "AM" else "PM" }) catch "";
}

/// For a file: "2026-12-23 04:15:09"; in its name: "2026-12-23-0415".
pub fn stamp(t: i64, how: enum { full, file }, buf: []u8) []const u8 {
    var a: Tm = undefined;
    const l: c_long = t;
    if (localtime_r(&l, &a) == null) return "";
    const year: u32 = @intCast(@max(0, a.year + 1900));
    const n: [5]u32 = .{ @intCast(a.mon + 1), @intCast(a.mday), @intCast(a.hour), @intCast(a.min), @intCast(a.sec) };
    return switch (how) {
        .full => print(buf, "{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}", .{ year, n[0], n[1], n[2], n[3], n[4] }),
        .file => print(buf, "{d:0>4}-{d:0>2}-{d:0>2}-{d:0>2}{d:0>2}", .{ year, n[0], n[1], n[2], n[3] }),
    } catch "";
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
    try eq("1.0 GB", amount(.mem, 1002.0 / 1024.0, &b));
    try eq("—", amount(.mem, std.math.nan(f32), &b));
    try eq("0 KB/s", amount(.disk, 0.0004, &b));
    try eq("20 KB/s", amount(.net, 0.02, &b));
    try eq("1.0 MB/s", amount(.net, 0.9996, &b));
    try eq("51.4 MB/s", amount(.disk, 51.42, &b));
    try eq("512 MB/s", amount(.disk, 512.3, &b));
    try eq("1.2 GB/s", amount(.disk, 1234, &b));
    try eq("2.5 MB/s", mark(.net, 2.5, &b));
    try eq("500 KB/s", mark(.net, 0.5, &b));
    try eq("16 GB", mark(.mem, 16, &b));
    try eq("999", whole(999, &b));
    try eq("1,024", whole(1024, &b));
    try eq("12,345,678", whole(12345678, &b));
    try eq("1 process", many(1, "process", &b));
    try eq("12 processes", many(12, "process", &b));
    try eq("3 hours", ago(3 * 3600 + 100, &b));
    try eq("1m 5s", back(65, &b));
    try eq("1h", back(3600, &b));
    try eq("45s", back(45, &b));
    try eq("59 s", span(59, &b));
    try eq("8 h 16 min", span(29793, &b));
    try eq("1 day 0 h", span(86400, &b));
    try eq("3 days 4 h", span(76 * 3600 + 59, &b));
    try std.testing.expectEqual(@as(usize, 19), stamp(1_800_000_000, .full, &b).len);
    try std.testing.expect(std.mem.startsWith(u8, stamp(1_800_000_000, .file, &b), "2027-01-15-"));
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
