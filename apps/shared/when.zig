//! Times as people say them: "Today, 14:02", "28 December".

const std = @import("std");
const zui = @import("zui");
const civil = @import("civil.zig");
const Bus = @import("bus.zig").Bus;
const portal = zui.dbus.portal;
const print = std.fmt.bufPrint;

extern "c" fn setlocale(c_int, [*:0]const u8) ?[*:0]const u8;
extern "c" fn nl_langinfo(c_int) [*:0]const u8;

/// A window doesn't come later than this for it.
pub const hurry = zui.dbus.look.limit_ns;
/// Right after the login whoever answers is only being started, which took 0.4 seconds in a virtual machine.
pub const no_hurry = 10 * std.time.ns_per_s;

/// Whether times are said as 3:05 PM and not as 15:05: as chosen in the desktop's settings, or else as its language has it.
/// Asks the desktop and waits for it, so once: `hurry` before there is a window, `no_hurry` where nobody looks yet.
/// AFTER ZUI 0.5.0: `zui.dbus.look.Follow` has the line to the desktop open already, and would hear it when it changes.
pub fn twelveHours(gpa: std.mem.Allocator, env: zui.os.Environ, patience: u64) bool {
    return asChosen(gpa, env, patience) orelse asLanguage();
}

/// RyOS and GNOME say what was chosen. KDE has it in its language.
fn asChosen(gpa: std.mem.Allocator, env: zui.os.Environ, patience: u64) ?bool {
    var bus: Bus = .{ .gpa = gpa, .env = env, .which = .session, .patience = patience };
    defer bus.close();
    const m = bus.call(.{ .to = portal.portal_name, .path = portal.portal_path, .interface = portal.settings_interface, .member = "ReadOne" }, "ss", .{ @as([]const u8, "org.gnome.desktop.interface"), @as([]const u8, "clock-format") }) catch return null;
    var r = m.body();
    if (!std.mem.eql(u8, r.variant() catch return null, "s")) return null;
    return chosen(r.string() catch return null);
}
fn chosen(word: []const u8) ?bool {
    return if (std.mem.eql(u8, word, "12h")) true else if (std.mem.eql(u8, word, "24h")) false else null;
}

fn asLanguage() bool {
    const lc_time = 2;
    const t_fmt = 0x2002A;
    _ = setlocale(lc_time, "");
    const f = std.mem.span(nl_langinfo(t_fmt));
    for ([_][]const u8{ "%r", "%I", "%l", "%p" }) |x| if (std.mem.find(u8, f, x) != null) return true;
    return false;
}

/// "7:05 AM", and "07:05" where the day has 24 hours. `second` is of the day.
pub fn clock(second: u32, twelve: bool, buf: []u8) []const u8 {
    const h = second / 3600 % 24;
    const m = second / 60 % 60;
    if (twelve) return print(buf, "{d}:{d:0>2} {s}", .{ if (h % 12 == 0) 12 else h % 12, m, if (h < 12) "AM" else "PM" }) catch "";
    return print(buf, "{d:0>2}:{d:0>2}", .{ h, m }) catch "";
}

/// "Today", "Tomorrow", "Tuesday" in the days around `today`, "28 December" beyond, with the year when it is another.
pub fn day(it: i32, today: i32, buf: []u8) []const u8 {
    return switch (it - today) {
        -1 => "Yesterday",
        0 => "Today",
        1 => "Tomorrow",
        2...6 => civil.day_names[civil.weekday(it)],
        else => date(it, today, buf),
    };
}
/// "28 December", and "28 December 2025" when that is half a year away or more and in another year.
pub fn date(it: i32, today: i32, buf: []u8) []const u8 {
    const d = civil.fromDays(it);
    const name = civil.month_names[d.month - 1];
    if (d.year == civil.fromDays(today).year or @abs(it - today) < 183) return print(buf, "{d} {s}", .{ d.day, name }) catch "";
    return print(buf, "{d} {s} {d}", .{ d.day, name, d.year }) catch "";
}
/// "28 Dec"
pub fn short(it: i32, buf: []u8) []const u8 {
    const d = civil.fromDays(it);
    return print(buf, "{d} {s}", .{ d.day, civil.month_names[d.month - 1][0..3] }) catch "";
}
/// "Today, 14:02". Both are seconds as if the place's clock were UTC's (`Zone.local`).
pub fn moment(it: i64, now: i64, twelve: bool, buf: []u8) []const u8 {
    var a: [40]u8 = undefined;
    var b: [12]u8 = undefined;
    return print(buf, "{s}, {s}", .{ day(civil.dayOf(it), civil.dayOf(now), &a), clock(civil.secondOf(it), twelve, &b) }) catch "";
}
/// "Today, 14:02", and only "28 December" when it isn't near: the hour of a day long gone helps nobody.
pub fn about(it: i64, now: i64, twelve: bool, buf: []u8) []const u8 {
    const a = civil.dayOf(it);
    const b = civil.dayOf(now);
    return if (@abs(a - b) <= 1) moment(it, now, twelve, buf) else day(a, b, buf);
}
/// "once", "twice", "5 times"
pub fn times(n: u64, buf: []u8) []const u8 {
    return switch (n) {
        1 => "once",
        2 => "twice",
        else => print(buf, "{d} times", .{n}) catch "",
    };
}

test "as people say them" {
    var b: [60]u8 = undefined;
    const eq = std.testing.expectEqualStrings;
    const today = civil.toDays(.{ .year = 2027, .month = 1, .day = 2 });
    try eq("00:05", clock(300, false, &b));
    try eq("12:05 AM", clock(300, true, &b));
    try eq("3:30 PM", clock(15 * 3600 + 1800, true, &b));
    try eq("Today", day(today, today, &b));
    try eq("Tomorrow", day(today + 1, today, &b));
    try eq("Friday", day(today + 6, today, &b));
    try eq("9 January", day(today + 7, today, &b));
    try eq("31 December", day(today - 2, today, &b));
    try eq("2 May 2026", day(today - 245, today, &b));
    try eq("28 Dec", short(today - 5, &b));
    const now = @as(i64, today) * civil.day_s + 50_000;
    try eq("Yesterday, 13:53", moment(now - civil.day_s, now, false, &b));
    try eq("31 December", about(now - 2 * civil.day_s, now, false, &b));
    try eq("Today, 13:53", about(now, now, false, &b));
    try eq("twice", times(2, &b));
    try eq("3 times", times(3, &b));
}

test "the desktop's word for how times are said, and no answer where there is no desktop" {
    try std.testing.expectEqual(true, chosen("12h"));
    try std.testing.expectEqual(false, chosen("24h"));
    try std.testing.expectEqual(null, chosen("locale-default"));
    const none = [_:null]?[*:0]const u8{"DBUS_SESSION_BUS_ADDRESS=unix:path=/nowhere"};
    try std.testing.expectEqual(null, asChosen(std.testing.allocator, .{ .block = &none }, hurry));
}
