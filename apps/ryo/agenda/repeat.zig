//! "Every second Tuesday": on which days something comes again (RRULE in RFC 5545).
//!
//! All of it is counted in days of the place the entry belongs to; the time of day is the same each time, so summer time
//! changes nothing here. What needs more than days ("every 20 minutes") and two rare ways to count days (the number of the
//! week, the day of the year) are not understood: `parse` says so, and then the entry shows once.

const std = @import("std");
const civil = @import("shared").civil;
const Writer = std.Io.Writer;
const same = std.ascii.eqlIgnoreCase;

pub const Often = enum { day, week, month, year };

pub const Day = struct {
    /// Of the month or the year: the first is 1, the last -1. 0: each of them.
    nth: i8 = 0,
    /// Monday is 0.
    day: u3,
};

fn Few(comptime T: type, comptime most: usize) type {
    return struct {
        buf: [most]T = undefined,
        len: u8 = 0,
        pub fn all(f: *const @This()) []const T {
            return f.buf[0..f.len];
        }
        pub fn add(f: *@This(), it: T) bool {
            if (f.len == most) return false;
            f.buf[f.len] = it;
            f.len += 1;
            return true;
        }
    };
}

/// Until when: a day, or a moment in seconds, both as the place's clock shows them, or as UTC's does.
pub const Until = struct { at: i64, how: enum { day, there, utc } };

/// After this nobody looks, and a rule that never fits has an end.
const last_day = civil.toDays(.{ .year = 2200, .month = 1, .day = 1 });

pub const Rule = struct {
    often: Often,
    every: u32 = 1,
    /// So many times in all.
    count: ?u32 = null,
    until: ?Until = null,
    days: Few(Day, 24) = .{},
    /// Of the month; -1 is the last.
    month_days: Few(i8, 31) = .{},
    /// January is the lowest bit. 0: all.
    months: u12 = 0,
    /// Only these of each week, month or year; -1 is the last.
    picks: Few(i16, 16) = .{},
    /// The week's first day.
    week: u3 = 0,

    /// Null: it asks for something we don't know.
    pub fn parse(text: []const u8) ?Rule {
        var r: Rule = .{ .often = .day };
        var has = false;
        var it = std.mem.splitScalar(u8, text, ';');
        while (it.next()) |one| {
            if (one.len == 0) continue;
            const is = std.mem.cutScalar(u8, one, '=') orelse return null;
            const v = std.mem.trim(u8, is[1], " ");
            const n = is[0];
            if (same(n, "FREQ")) {
                has = true;
                r.often = if (same(v, "DAILY")) .day else if (same(v, "WEEKLY")) .week else if (same(v, "MONTHLY")) .month else if (same(v, "YEARLY")) .year else return null;
            } else if (same(n, "INTERVAL")) {
                r.every = std.fmt.parseInt(u32, v, 10) catch return null;
                if (r.every == 0 or r.every > 10_000) return null;
            } else if (same(n, "COUNT")) {
                r.count = std.fmt.parseInt(u32, v, 10) catch return null;
            } else if (same(n, "UNTIL")) {
                r.until = untilOf(v) orelse return null;
            } else if (same(n, "WKST")) {
                r.week = dayOf(v) orelse return null;
            } else {
                var words = std.mem.splitScalar(u8, v, ',');
                while (words.next()) |raw| {
                    const x = std.mem.trim(u8, raw, " ");
                    const fits = if (same(n, "BYDAY")) blk: {
                        if (x.len < 2) return null;
                        const nth = if (x.len == 2) 0 else std.fmt.parseInt(i8, x[0 .. x.len - 2], 10) catch return null;
                        break :blk r.days.add(.{ .nth = nth, .day = dayOf(x[x.len - 2 ..]) orelse return null });
                    } else if (same(n, "BYMONTHDAY")) blk: {
                        const d = std.fmt.parseInt(i8, x, 10) catch return null;
                        if (d == 0 or @abs(d) > 31) return null;
                        break :blk r.month_days.add(d);
                    } else if (same(n, "BYMONTH")) blk: {
                        const m = std.fmt.parseInt(u4, x, 10) catch return null;
                        if (m == 0 or m > 12) return null;
                        r.months |= @as(u12, 1) << (m - 1);
                        break :blk true;
                    } else if (same(n, "BYSETPOS")) blk: {
                        const p = std.fmt.parseInt(i16, x, 10) catch return null;
                        if (p == 0 or @abs(p) > 366) return null;
                        break :blk r.picks.add(p);
                    } else return null;
                    if (!fits) return null;
                }
            }
        }
        if (!has) return null;
        // "The second Monday" of a week or a day means nothing.
        if (r.often == .day or r.often == .week) for (r.days.all()) |d| if (d.nth != 0) return null;
        return r;
    }

    pub fn write(r: *const Rule, w: *Writer) Writer.Error!void {
        try w.print("FREQ={s}", .{switch (r.often) {
            .day => "DAILY",
            .week => "WEEKLY",
            .month => "MONTHLY",
            .year => "YEARLY",
        }});
        if (r.every != 1) try w.print(";INTERVAL={d}", .{r.every});
        if (r.months != 0) {
            var sep: []const u8 = ";BYMONTH=";
            for (0..12) |m| if (r.months >> @intCast(m) & 1 != 0) {
                try w.print("{s}{d}", .{ sep, m + 1 });
                sep = ",";
            };
        }
        for (r.month_days.all(), 0..) |d, i| try w.print("{s}{d}", .{ if (i == 0) ";BYMONTHDAY=" else ",", d });
        for (r.days.all(), 0..) |d, i| {
            try w.writeAll(if (i == 0) ";BYDAY=" else ",");
            if (d.nth != 0) try w.print("{d}", .{d.nth});
            try w.writeAll(day_words[d.day]);
        }
        for (r.picks.all(), 0..) |p, i| try w.print("{s}{d}", .{ if (i == 0) ";BYSETPOS=" else ",", p });
        if (r.week != 0) try w.print(";WKST={s}", .{day_words[r.week]});
        if (r.count) |c| try w.print(";COUNT={d}", .{c});
        if (r.until) |u| {
            const d = civil.fromDays(civil.dayOf(u.at));
            try w.print(";UNTIL={d:0>4}{d:0>2}{d:0>2}", .{ @as(u32, @intCast(@max(0, d.year))), d.month, d.day });
            const s = civil.secondOf(u.at);
            if (u.how != .day) try w.print("T{d:0>2}{d:0>2}{d:0>2}{s}", .{ s / 3600, s / 60 % 60, s % 60, if (u.how == .utc) "Z" else "" });
        }
    }

    /// The days it comes on, the first of them `start`, whatever the rule says of that day. None of them lies before
    /// `from`, if the rule doesn't count; then those before it come too, for they have to be counted.
    pub fn walk(r: *const Rule, start: i32, from: i32) Walk {
        var w: Walk = .{ .r = r, .start = start };
        const d = civil.fromDays(start);
        w.base = switch (r.often) {
            .day => start,
            .week => start - @mod(@as(i32, civil.weekday(start)) - r.week, 7),
            .month => d.year * 12 + d.month - 1,
            .year => d.year,
        };
        if (r.count == null and from > start) {
            w.began = true;
            const to = civil.fromDays(from);
            const gone = switch (r.often) {
                .day => from - start,
                .week => @divFloor(from - w.base, 7),
                .month => to.year * 12 + to.month - 1 - w.base,
                .year => to.year - w.base,
            };
            w.step = @intCast(@divFloor(gone, @as(i32, @intCast(r.every))));
            w.from = from;
        }
        return w;
    }
};

pub const Walk = struct {
    r: *const Rule,
    start: i32,
    from: i32 = std.math.minInt(i32),
    /// The day, week (its first day), month or year `start` is in.
    base: i32 = 0,
    step: u32 = 0,
    began: bool = false,
    given: u32 = 0,
    set: [372]i32 = undefined,
    len: usize = 0,
    at: usize = 0,

    /// The next day it comes on. They come in order, each once. The rule's end by a date is the caller's: only they know
    /// the hour.
    pub fn next(w: *Walk) ?i32 {
        if (w.r.count) |c| if (w.given >= c) return null;
        if (!w.began) {
            w.began = true;
            w.given = 1;
            return w.start;
        }
        while (true) {
            while (w.at < w.len) {
                const d = w.set[w.at];
                w.at += 1;
                if (d > last_day) return null;
                // The first one was given already, or came before what is asked for.
                if (d <= w.start and w.from <= w.start or d < w.from) continue;
                w.given += 1;
                return d;
            }
            if (!w.fill()) return null;
        }
    }

    /// The days of the next period. False: it is too late for another.
    fn fill(w: *Walk) bool {
        const r = w.r;
        const n: i64 = @as(i64, w.step) * r.every;
        w.step += 1;
        w.len = 0;
        w.at = 0;
        const base = @as(i64, w.base);
        switch (r.often) {
            .day => {
                const d = base + n;
                if (d > last_day) return false;
                const day: i32 = @intCast(d);
                if (w.allowed(day)) w.put(day);
            },
            .week => {
                const d = base + n * 7;
                if (d > last_day) return false;
                const first: i32 = @intCast(d);
                for (0..7) |i| {
                    const day = first + @as(i32, @intCast(i));
                    const wd = civil.weekday(day);
                    const in = if (r.days.len == 0) wd == civil.weekday(w.start) else for (r.days.all()) |x| {
                        if (x.day == wd) break true;
                    } else false;
                    if (in and w.monthFits(civil.fromDays(day).month)) w.put(day);
                }
            },
            .month => {
                const m = base + n;
                if (m > 2200 * 12) return false;
                const month: u8 = @intCast(@mod(m, 12) + 1);
                if (w.monthFits(month)) w.addMonth(@intCast(@divFloor(m, 12)), month, r.days.len == 0 and r.month_days.len == 0);
            },
            .year => {
                const y = base + n;
                if (y > 2200) return false;
                const year: i32 = @intCast(y);
                const plain = r.days.len == 0 and r.month_days.len == 0;
                if (r.months == 0 and r.days.len > 0 and r.month_days.len == 0) {
                    const from = civil.toDays(.{ .year = year, .month = 1, .day = 1 });
                    w.weekdays(from, civil.toDays(.{ .year = year + 1, .month = 1, .day = 1 }) - from);
                } else for (1..13) |i| {
                    const month: u8 = @intCast(i);
                    const in = if (r.months != 0) w.monthFits(month) else if (plain) month == civil.fromDays(w.start).month else true;
                    if (in) w.addMonth(year, month, plain);
                }
            },
        }
        std.mem.sort(i32, w.set[0..w.len], {}, std.sort.asc(i32));
        w.unique();
        if (r.picks.len > 0) w.pick();
        return true;
    }

    fn put(w: *Walk, day: i32) void {
        if (w.len == w.set.len) return;
        w.set[w.len] = day;
        w.len += 1;
    }
    fn monthFits(w: *const Walk, month: u8) bool {
        return w.r.months == 0 or w.r.months >> @intCast(month - 1) & 1 != 0;
    }
    /// For a rule that goes day by day.
    fn allowed(w: *const Walk, day: i32) bool {
        const d = civil.fromDays(day);
        if (!w.monthFits(d.month)) return false;
        if (w.r.days.len > 0) for (w.r.days.all()) |x| {
            if (x.day == civil.weekday(day)) break;
        } else return false;
        return w.r.month_days.len == 0 or w.monthDay(d);
    }
    fn monthDay(w: *const Walk, d: civil.Date) bool {
        const long = monthLength(d.year, d.month);
        return for (w.r.month_days.all()) |x| {
            if (x == d.day or long + 1 + @as(i32, x) == d.day) break true;
        } else false;
    }
    /// What a month has: the days of the month it names, on the weekdays it names. `plain`: the day of the first one; a month
    /// without a 31st is left out.
    fn addMonth(w: *Walk, year: i32, m: u8, plain: bool) void {
        const long = monthLength(year, m);
        const first = civil.toDays(.{ .year = year, .month = m, .day = 1 });
        if (plain) {
            const day = civil.fromDays(w.start).day;
            if (day <= long) w.put(first + day - 1);
            return;
        }
        if (w.r.month_days.len == 0) return w.weekdays(first, long);
        for (0..@intCast(long)) |i| {
            const day = first + @as(i32, @intCast(i));
            if (!w.monthDay(.{ .year = year, .month = m, .day = @intCast(i + 1) })) continue;
            const in = if (w.r.days.len == 0) true else for (w.r.days.all()) |x| {
                if (x.day == civil.weekday(day)) break true;
            } else false;
            if (in) w.put(day);
        }
    }
    /// Those of a month or a year that begins at `first` and is `long` days long.
    fn weekdays(w: *Walk, first: i32, long: i32) void {
        for (w.r.days.all()) |x| {
            const lead = @mod(@as(i32, x.day) - civil.weekday(first), 7);
            const many = @divFloor(long - lead + 6, 7);
            if (x.nth == 0) {
                for (0..@intCast(many)) |i| w.put(first + lead + 7 * @as(i32, @intCast(i)));
            } else {
                const i = if (x.nth > 0) @as(i32, x.nth) - 1 else many + x.nth;
                if (i >= 0 and i < many) w.put(first + lead + 7 * i);
            }
        }
    }
    fn unique(w: *Walk) void {
        var n: usize = 0;
        for (w.set[0..w.len]) |d| if (n == 0 or w.set[n - 1] != d) {
            w.set[n] = d;
            n += 1;
        };
        w.len = n;
    }
    fn pick(w: *Walk) void {
        const len: i32 = @intCast(w.len);
        var n: usize = 0;
        for (0..w.len) |i| {
            const at: i32 = @intCast(i);
            const in = for (w.r.picks.all()) |p| {
                if (p - 1 == at or len + p == at) break true;
            } else false;
            if (!in) continue;
            w.set[n] = w.set[i];
            n += 1;
        }
        w.len = n;
    }
};

pub fn monthLength(year: i32, month: u8) i32 {
    const next: civil.Date = if (month == 12) .{ .year = year + 1, .month = 1, .day = 1 } else .{ .year = year, .month = month + 1, .day = 1 };
    return civil.toDays(next) - civil.toDays(.{ .year = year, .month = month, .day = 1 });
}

const day_words = [7][]const u8{ "MO", "TU", "WE", "TH", "FR", "SA", "SU" };
fn dayOf(s: []const u8) ?u3 {
    for (day_words, 0..) |d, i| if (same(s, d)) return @intCast(i);
    return null;
}
fn untilOf(v: []const u8) ?Until {
    const day = @import("times.zig").dayIn(v) orelse return null;
    if (v.len == 8) return .{ .at = @as(i64, day) * civil.day_s, .how = .day };
    const s = @import("times.zig").secondIn(v) orelse return null;
    return .{ .at = @as(i64, day) * civil.day_s + s, .how = if (v[v.len - 1] == 'Z' or v[v.len - 1] == 'z') .utc else .there };
}

const t = std.testing;

fn dayAt(y: i32, m: u8, d: u8) i32 {
    return civil.toDays(.{ .year = y, .month = m, .day = d });
}
/// The first `most` of them, as month/day.
fn list(rule: []const u8, start: i32, from: i32, most: usize, buf: []u8) ![]const u8 {
    const r = Rule.parse(rule) orelse return error.NotUnderstood;
    var w = r.walk(start, from);
    var out: Writer = .fixed(buf);
    for (0..most) |i| {
        const d = civil.fromDays(w.next() orelse break);
        try out.print("{s}{d}/{d}", .{ if (i > 0) " " else "", d.month, d.day });
    }
    return out.buffered();
}

test "the rules people use" {
    var b: [400]u8 = undefined;
    const sat = dayAt(2027, 1, 2);
    const none = std.math.minInt(i32);
    for ([_]struct { []const u8, i32, []const u8 }{
        .{ "FREQ=DAILY", sat, "1/2 1/3 1/4 1/5 1/6 1/7" },
        .{ "FREQ=DAILY;INTERVAL=10;COUNT=3", sat, "1/2 1/12 1/22" },
        .{ "FREQ=WEEKLY", sat, "1/2 1/9 1/16 1/23 1/30 2/6" },
        .{ "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR", dayAt(2027, 1, 7), "1/7 1/8 1/11 1/12 1/13 1/14" },
        // The start isn't on one of its days, and counts all the same.
        .{ "FREQ=WEEKLY;BYDAY=MO;COUNT=3", sat, "1/2 1/4 1/11" },
        .{ "FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SU", dayAt(2027, 1, 5), "1/5 1/10 1/19 1/24 2/2 2/7" },
        // The same with weeks that begin on Sunday: the standard's own example of why it matters.
        .{ "FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SU;WKST=SU", dayAt(2027, 1, 5), "1/5 1/17 1/19 1/31 2/2 2/14" },
        .{ "FREQ=MONTHLY", dayAt(2027, 1, 31), "1/31 3/31 5/31 7/31 8/31 10/31" },
        .{ "FREQ=MONTHLY;BYMONTHDAY=-1", dayAt(2027, 1, 31), "1/31 2/28 3/31 4/30 5/31 6/30" },
        .{ "FREQ=MONTHLY;BYDAY=2TU", dayAt(2027, 1, 12), "1/12 2/9 3/9 4/13 5/11 6/8" },
        .{ "FREQ=MONTHLY;BYDAY=-1FR", dayAt(2027, 1, 29), "1/29 2/26 3/26 4/30 5/28 6/25" },
        .{ "FREQ=MONTHLY;BYDAY=FR;BYMONTHDAY=13", dayAt(2027, 8, 13), "8/13 10/13 4/13 7/13 9/13 12/13" },
        // The last day of each month that is worked on.
        .{ "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1", dayAt(2027, 1, 29), "1/29 2/26 3/31 4/30 5/31 6/30" },
        .{ "FREQ=YEARLY", dayAt(2024, 2, 29), "2/29 2/29 2/29" },
        .{ "FREQ=YEARLY;BYMONTH=3,10;BYDAY=-1SU", dayAt(2027, 3, 28), "3/28 10/31 3/26 10/29 3/25 10/28" },
        .{ "FREQ=YEARLY;BYDAY=1MO", dayAt(2027, 1, 4), "1/4 1/3 1/1" },
        .{ "FREQ=YEARLY;BYMONTHDAY=1", dayAt(2027, 1, 1), "1/1 2/1 3/1" },
        .{ "FREQ=DAILY;BYMONTH=2;BYDAY=MO", dayAt(2027, 2, 1), "2/1 2/8 2/15 2/22 2/7" },
    }) |x| {
        const is = list(x[0], x[1], none, std.mem.countScalar(u8, x[2], ' ') + 1, &b) catch |e| {
            std.debug.print("{s}\n", .{x[0]});
            return e;
        };
        t.expectEqualStrings(x[2], is) catch |e| {
            std.debug.print("{s}\n", .{x[0]});
            return e;
        };
    }
}

test "from a day far on it says the same as when every one before it was gone through" {
    const start = dayAt(2011, 5, 31);
    const rules = [_][]const u8{ "FREQ=DAILY;INTERVAL=3", "FREQ=WEEKLY;INTERVAL=3;BYDAY=MO,SA", "FREQ=MONTHLY;INTERVAL=5", "FREQ=MONTHLY;BYDAY=-2WE", "FREQ=YEARLY;INTERVAL=2;BYMONTH=2,8", "FREQ=WEEKLY;INTERVAL=4;WKST=WE;BYDAY=TU,WE,SU", "FREQ=YEARLY;BYDAY=20MO" };
    for (rules) |text| {
        const r = Rule.parse(text).?;
        for ([_]i32{ start - 9, start, start + 1, start + 40, start + 2222, start + 5001 }) |from| {
            var slow = r.walk(start, std.math.minInt(i32));
            var quick = r.walk(start, from);
            var a = slow.next().?;
            while (a < from) a = slow.next().?;
            for (0..20) |_| {
                try t.expectEqual(a, quick.next().?);
                a = slow.next().?;
            }
        }
    }
}

test "a rule that fits no day has an end, and what isn't understood is said to be so" {
    const never = Rule.parse("FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=30").?;
    var w = never.walk(dayAt(2027, 1, 1), std.math.minInt(i32));
    try t.expect(w.next() != null);
    try t.expect(w.next() == null);
    for ([_][]const u8{ "", "FREQ=HOURLY", "FREQ=DAILY;INTERVAL=0", "FREQ=DAILY;BYHOUR=3", "FREQ=YEARLY;BYWEEKNO=20", "FREQ=WEEKLY;BYDAY=2MO", "FREQ=WEEKLY;BYDAY=XX", "FREQ=DAILY;UNTIL=soon", "FREQ", "FREQ=MONTHLY;BYMONTHDAY=0", "FREQ=MONTHLY;BYMONTHDAY=99", "FREQ=DAILY;COUNT=-1", "INTERVAL=2" }) |x| try t.expect(Rule.parse(x) == null);
}

test "written and read it is the same rule" {
    for ([_][]const u8{ "FREQ=DAILY", "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,SU;WKST=SU;COUNT=4", "FREQ=MONTHLY;BYMONTHDAY=1,-1", "FREQ=YEARLY;BYMONTH=3,10;BYDAY=-1SU;UNTIL=20300101", "FREQ=MONTHLY;BYDAY=MO,TU;BYSETPOS=-1;UNTIL=20300101T120000Z" }) |x| {
        var b: [200]u8 = undefined;
        var w: Writer = .fixed(&b);
        try Rule.parse(x).?.write(&w);
        try t.expectEqualStrings(x, w.buffered());
    }
}

test "300 rules come on the days another program finds for them" {
    const times = @import("times.zig");
    var lines = std.mem.tokenizeScalar(u8, @embedFile("rules.txt"), '\n');
    while (lines.next()) |l| {
        if (l[0] == '#') continue;
        errdefer std.debug.print("{s}\n", .{l});
        var it = std.mem.splitScalar(u8, l, '|');
        const r = Rule.parse(it.next().?) orelse return error.NotUnderstood;
        const start = times.dayIn(it.next().?).?;
        var w = r.walk(start, std.math.minInt(i32));
        try t.expectEqual(start, w.next().?);
        var days = std.mem.tokenizeScalar(u8, it.next().?, ' ');
        var n: usize = 0;
        while (days.next()) |d| : (n += 1) try t.expectEqual(times.dayIn(d).?, w.next().?);
        if (n < 8) while (w.next()) |d| try t.expect(civil.fromDays(d).year > 2190);
    }
}
