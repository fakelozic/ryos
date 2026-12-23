//! Places and days in words.

const std = @import("std");

const Tm = extern struct { sec: c_int, min: c_int, hour: c_int, day: c_int, month: c_int, year: c_int, weekday: c_int, yearday: c_int, dst: c_int, offset: c_long, zone: ?[*:0]const u8 };
extern "c" fn localtime_r(*const i64, *Tm) ?*Tm;

const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };

/// "Today", "Yesterday", "12 Nov", "12 Nov 2024".
pub fn day(at: i64, now: i64, buf: []u8) []const u8 {
    // Nobody knows when.
    if (at <= 0) return "";
    var a: Tm = undefined;
    var n: Tm = undefined;
    if (localtime_r(&at, &a) == null or localtime_r(&now, &n) == null) return "";
    return dayOf(&a, &n, @divFloor(at + a.offset, 86_400), @divFloor(now + n.offset, 86_400), buf);
}
fn dayOf(a: *const Tm, n: *const Tm, then: i64, today: i64, buf: []u8) []const u8 {
    if (then == today) return "Today";
    if (then == today - 1) return "Yesterday";
    const month = months[std.math.lossyCast(usize, a.month) % 12];
    return (if (a.year == n.year) std.fmt.bufPrint(buf, "{d} {s}", .{ a.day, month }) else std.fmt.bufPrint(buf, "{d} {s} {d}", .{ a.day, month, @as(i64, a.year) + 1900 })) catch "";
}

/// The folder a path is in, "~" for the home folder.
pub fn folderOf(path: []const u8, home: []const u8, buf: []u8) []const u8 {
    const in = path[0 .. std.mem.findScalarLast(u8, path, '/') orelse 0];
    if (in.len == 0) return "/";
    if (home.len > 1 and std.mem.startsWith(u8, in, home) and (in.len == home.len or in[home.len] == '/'))
        return std.fmt.bufPrint(buf, "~{s}", .{in[home.len..]}) catch in;
    return in;
}

/// What can be drawn of a name that may be any bytes.
pub fn readable(s: []const u8, buf: []u8) []const u8 {
    if (std.unicode.utf8ValidateSlice(s) and std.mem.findAny(u8, s, "\n\r\t") == null) return s;
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        const all = s[i..@min(s.len, i + len)];
        const good = std.unicode.utf8ValidateSlice(all) and !(all.len == 1 and all[0] < ' ');
        const put = if (good) all else "\u{fffd}";
        i += if (good) all.len else 1;
        if (n + put.len > buf.len) break;
        @memcpy(buf[n..][0..put.len], put);
        n += put.len;
    }
    return buf[0..n];
}

/// Where one of the typed words is in `title` from `from` on: the first, and of two the longer.
pub fn found(title: []const u8, typed: []const u8, from: usize) ?[2]usize {
    var best: ?[2]usize = null;
    var it = std.mem.tokenizeAny(u8, typed, " \t/");
    while (it.next()) |w| {
        const at = std.ascii.findIgnoreCasePos(title, from, w) orelse continue;
        if (best == null or at < best.?[0] or (at == best.?[0] and at + w.len > best.?[1])) best = .{ at, at + w.len };
    }
    return best;
}

const testing = std.testing;

test "days, places and names in words" {
    var b: [64]u8 = undefined;
    const now: Tm = std.mem.zeroInit(Tm, .{ .year = 126, .month = 11, .day = 23 });
    const then: Tm = std.mem.zeroInit(Tm, .{ .year = 126, .month = 10, .day = 3 });
    const old: Tm = std.mem.zeroInit(Tm, .{ .year = 124, .month = 0, .day = 31 });
    try testing.expectEqualStrings("Today", dayOf(&now, &now, 9, 9, &b));
    try testing.expectEqualStrings("Yesterday", dayOf(&now, &now, 8, 9, &b));
    try testing.expectEqualStrings("3 Nov", dayOf(&then, &now, 1, 90, &b));
    try testing.expectEqualStrings("31 Jan 2024", dayOf(&old, &now, 1, 900, &b));
    try testing.expectEqualStrings("Today", day(1_798_006_100, 1_798_006_100, &b));
    try testing.expectEqualStrings("~", folderOf("/home/me/a", "/home/me", &b));
    try testing.expectEqualStrings("~/x", folderOf("/home/me/x/a", "/home/me", &b));
    try testing.expectEqualStrings("/home/meme", folderOf("/home/meme/a", "/home/me", &b));
    try testing.expectEqualStrings("/", folderOf("/a", "/home/me", &b));
    try testing.expectEqualStrings("a b", readable("a b", &b));
    try testing.expectEqualStrings("a\u{fffd}ö\u{fffd}", readable("a\nö\xc3", &b));
    try testing.expectEqual([2]usize{ 0, 4 }, found("Noon notes", "not noon", 0).?);
    try testing.expectEqual([2]usize{ 5, 8 }, found("Noon notes", "not noon", 4).?);
    try testing.expectEqual(null, found("Noon", "x", 0));
    try testing.expectEqual(null, found("Noon", "", 0));
}
