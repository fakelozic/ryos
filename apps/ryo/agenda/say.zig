//! "call grandma tomorrow at 5": what somebody typed, taken apart into what it is, when it is and how often. What was
//! understood is shown while they type, so they see at once when it was meant otherwise.
//!
//! Words that say when are taken out where they stand, and what is left is the title. A word is only taken when it can't be
//! meant otherwise: "may" is a month beside a number, and "5" alone stays a 5.

const std = @import("std");
const shared = @import("shared");
const repeat = @import("repeat.zig");
const civil = shared.civil;
const day_s = civil.day_s;
const same = std.ascii.eqlIgnoreCase;

pub const Said = struct {
    title_buf: [512]u8 = undefined,
    title_len: usize = 0,
    /// The day, if one was said or follows from what was.
    day: ?i32 = null,
    /// Seconds after midnight. Without it the whole day is meant.
    time: ?u32 = null,
    /// How long, in seconds, when that was said.
    long: ?u32 = null,
    rule: ?repeat.Rule = null,

    pub fn title(s: *const Said) []const u8 {
        return s.title_buf[0..s.title_len];
    }
    /// As the clock here shows it. Null: no day was said.
    pub fn start(s: *const Said) ?i64 {
        return @as(i64, s.day orelse return null) * day_s + (s.time orelse 0);
    }
};

const Hour = struct { h: u32, m: u32 = 0, sure: bool = false };

const Parser = struct {
    words: [64][]const u8 = undefined,
    used: [64]bool = @splat(false),
    len: usize = 0,
    today: i32,
    now: u32,
    out: Said = .{},
    hour: ?Hour = null,
    /// "tonight", "in the morning": which half of the day, and the hour when none is said.
    part: ?struct { from: u32, late: bool } = null,
    weekday: ?u3 = null,

    fn word(p: *const Parser, i: usize) []const u8 {
        return if (i < p.len and !p.used[i]) p.words[i] else "";
    }
    fn is(p: *const Parser, i: usize, what: []const u8) bool {
        return same(p.word(i), what);
    }
    fn take(p: *Parser, from: usize, n: usize) usize {
        for (from..from + n) |i| p.used[i] = true;
        return n;
    }

    /// What begins at the word `i`. Gives how many words it was: 0 is none.
    fn at(p: *Parser, i: usize) usize {
        return p.repeats(i) orelse p.days(i) orelse p.hours(i) orelse 0;
    }

    fn repeats(p: *Parser, i: usize) ?usize {
        if (p.out.rule != null) return null;
        for ([_]struct { []const u8, repeat.Often }{ .{ "daily", .day }, .{ "weekly", .week }, .{ "monthly", .month }, .{ "yearly", .year } }) |x| if (p.is(i, x[0])) {
            p.out.rule = .{ .often = x[1] };
            return p.take(i, 1);
        };
        if (!p.is(i, "every") and !p.is(i, "each")) return null;
        var n: usize = 1;
        var rule: repeat.Rule = .{ .often = .day };
        if (p.is(i + 1, "other") or p.is(i + 1, "second")) {
            rule.every = 2;
            n = 2;
        } else if (number(p.word(i + 1))) |k| {
            if (k == 0 or k > 999) return null;
            rule.every = k;
            n = 2;
        }
        const w = p.word(i + n);
        if (unit(w)) |u| {
            rule.often = switch (u) {
                .minute, .hour => return null,
                .day => .day,
                .week => .week,
                .month => .month,
                .year => .year,
            };
            p.out.rule = rule;
            return p.take(i, n + 1);
        }
        if (same(w, "weekday") or same(w, "workday")) {
            rule.often = .week;
            for (0..5) |d| _ = rule.days.add(.{ .day = @intCast(d) });
            p.out.rule = rule;
            return p.take(i, n + 1);
        }
        if (same(w, "weekend")) {
            rule.often = .week;
            _ = rule.days.add(.{ .day = 5 });
            _ = rule.days.add(.{ .day = 6 });
            p.out.rule = rule;
            return p.take(i, n + 1);
        }
        for ([_]struct { []const u8, u32 }{ .{ "morning", 9 }, .{ "evening", 19 }, .{ "night", 21 } }) |x| if (same(w, x[0]) and n == 1) {
            p.part = .{ .from = x[1] * 3600, .late = x[1] > 12 };
            p.out.rule = rule;
            return p.take(i, 2);
        };
        // "every monday and thursday", "every mon, wed, fri"
        rule.often = .week;
        var last = n;
        while (true) {
            const d = weekdayOf(p.word(i + n)) orelse break;
            _ = rule.days.add(.{ .day = d });
            n += 1;
            last = n;
            if (p.is(i + n, "and") or p.is(i + n, "&")) n += 1;
        }
        if (rule.days.len == 0) return null;
        p.out.rule = rule;
        return p.take(i, last);
    }

    fn days(p: *Parser, i: usize) ?usize {
        if (p.out.day != null or p.weekday != null) return null;
        // "on friday", "by friday", "this friday", "due tomorrow"
        var from = i;
        for ([_][]const u8{ "on", "by", "due", "until" }) |w| if (p.is(from, w)) {
            from += 1;
            break;
        };
        const before = from - i;
        const w = p.word(from);
        for ([_]struct { []const u8, i32 }{ .{ "today", 0 }, .{ "tomorrow", 1 }, .{ "tmr", 1 }, .{ "tmrw", 1 } }) |x| if (same(w, x[0])) {
            p.out.day = p.today + x[1];
            return p.take(i, before + 1);
        };
        if (same(w, "tonight")) {
            p.out.day = p.today;
            p.part = .{ .from = 20 * 3600, .late = true };
            return p.take(i, before + 1);
        }
        if (before == 0 and same(w, "in")) if (p.ahead(from + 1)) |n| return p.take(i, n + 1);
        const next = same(w, "next");
        const named = from + @intFromBool(next or same(w, "this"));
        if (weekdayOf(p.word(named))) |d| {
            // "sun", "sat" and "wed" are words too: alone they have to be written as a day is.
            const short = p.word(named).len < 4;
            if (!short or named > i or (std.ascii.isUpper(p.word(named)[0]) and i > 0)) {
                p.weekday = d;
                if (next) p.weekAfter(d);
                return p.take(i, named - i + 1);
            }
        }
        if (next) if (unit(p.word(from + 1))) |u| {
            p.out.day = switch (u) {
                .week => p.today + 7 - civil.weekday(p.today),
                .month => later(p.today, 1),
                .year => later(p.today, 12),
                else => return null,
            };
            return p.take(i, before + 2);
        };
        return if (p.date(from)) |n| p.take(i, before + n) else null;
    }
    /// "next friday" is the one of the week after this one.
    fn weekAfter(p: *Parser, d: u3) void {
        p.out.day = p.today - civil.weekday(p.today) + 7 + @as(i32, d);
        p.weekday = null;
    }

    /// "in 10 minutes", "in an hour", "in 2 weeks"
    fn ahead(p: *Parser, i: usize) ?usize {
        var n = number(p.word(i));
        var k: usize = 1;
        if (p.is(i, "a") or p.is(i, "an")) n = 1;
        if (p.is(i, "half") and p.is(i + 1, "an") and p.is(i + 2, "hour")) {
            p.soon(1800);
            return 3;
        }
        var amount = n orelse return null;
        if (amount > 1000) return null;
        const u = unit(p.word(i + 1)) orelse return null;
        k += 1;
        switch (u) {
            .minute => p.soon(amount * 60),
            .hour => {
                amount *= 3600;
                p.soon(amount);
            },
            .day => p.out.day = p.today + @as(i32, @intCast(amount)),
            .week => p.out.day = p.today + 7 * @as(i32, @intCast(amount)),
            .month => p.out.day = later(p.today, amount),
            .year => p.out.day = later(p.today, 12 * amount),
        }
        return k;
    }
    fn soon(p: *Parser, seconds: u32) void {
        // To the next whole minute: nobody means 17:03:27.
        const at_ = (p.now + seconds + 59) / 60 * 60;
        p.out.day = p.today + @as(i32, @intCast(at_ / day_s));
        p.out.time = at_ % day_s;
    }

    /// "5 january", "january 5th 2028", "5.1.", "5.1.2028", "2028-01-05", "the 5th"
    fn date(p: *Parser, i: usize) ?usize {
        const w = p.word(i);
        if (w.len == 0) return null;
        if (monthOf(w)) |m| if (ordinal(p.word(i + 1))) |d| return p.put(d, m, p.yearAt(i + 2), 2);
        if (ordinal(w)) |d| {
            const of = @intFromBool(p.is(i + 1, "of"));
            if (monthOf(p.word(i + 1 + of))) |m| return p.put(d, m, p.yearAt(i + 2 + of), 2 + @as(usize, of));
        }
        if (same(w, "the") and p.word(i + 1).len > 2) if (ordinal(p.word(i + 1))) |d| {
            const now = civil.fromDays(p.today);
            var m: i32 = now.month;
            // The next month that has one.
            if (d <= now.day) m += 1;
            while (m < now.month + 13) : (m += 1) {
                const year = now.year + @divFloor(m - 1, 12);
                const month: u8 = @intCast(@mod(m - 1, 12) + 1);
                if (d > repeat.monthLength(year, month)) continue;
                p.out.day = civil.toDays(.{ .year = year, .month = month, .day = d });
                return 2;
            }
        };
        if (std.mem.countScalar(u8, w, '.') == 2) {
            var it = std.mem.splitScalar(u8, w, '.');
            const d = std.fmt.parseInt(u8, it.next().?, 10) catch return null;
            const m = std.fmt.parseInt(u8, it.next().?, 10) catch return null;
            const y = it.next().?;
            if (y.len != 0 and y.len != 2 and y.len != 4) return null;
            const year: ?i32 = if (y.len == 0) null else std.fmt.parseInt(i32, y, 10) catch return null;
            return p.put(d, m, if (year) |x| .{ if (x < 100) x + 2000 else x, 0 } else null, 1);
        }
        if (w.len == 10 and w[4] == '-' and w[7] == '-') {
            const y = std.fmt.parseInt(i32, w[0..4], 10) catch return null;
            const m = std.fmt.parseInt(u8, w[5..7], 10) catch return null;
            return p.put(std.fmt.parseInt(u8, w[8..], 10) catch return null, m, .{ y, 0 }, 1);
        }
        return null;
    }
    fn yearAt(p: *const Parser, i: usize) ?struct { i32, usize } {
        const w = p.word(i);
        if (w.len != 4) return null;
        const y = std.fmt.parseInt(i32, w, 10) catch return null;
        return if (y >= 1990 and y < 2200) .{ y, 1 } else null;
    }
    /// Without a year it is the next time there is such a day.
    fn put(p: *Parser, d: u8, m: u8, year: ?struct { i32, usize }, n: usize) ?usize {
        if (m < 1 or m > 12 or d < 1) return null;
        if (year) |y| {
            if (y[0] < 1900 or y[0] > 2199 or d > repeat.monthLength(y[0], m)) return null;
            p.out.day = civil.toDays(.{ .year = y[0], .month = m, .day = d });
            return n + y[1];
        }
        var y = civil.fromDays(p.today).year;
        for (0..9) |_| {
            if (d <= repeat.monthLength(y, m)) {
                const day = civil.toDays(.{ .year = y, .month = m, .day = d });
                if (day >= p.today) {
                    p.out.day = day;
                    return n;
                }
            }
            y += 1;
        }
        return null;
    }

    fn hours(p: *Parser, i: usize) ?usize {
        // "for 2 hours", "for 45 minutes"
        if (p.is(i, "for") and p.out.long == null) {
            const n = if (p.is(i + 1, "an") or p.is(i + 1, "a")) 1 else number(p.word(i + 1)) orelse return null;
            const u = unit(p.word(i + 2)) orelse return null;
            if (n == 0 or n > 1000) return null;
            p.out.long = n * @as(u32, switch (u) {
                .minute => 60,
                .hour => 3600,
                .day => day_s,
                else => return null,
            });
            return p.take(i, 3);
        }
        // "in the morning", "this evening", "at night"
        const lead: usize = if (p.is(i, "in") and p.is(i + 1, "the")) 2 else if (p.is(i, "this") or p.is(i, "at")) 1 else 0;
        for ([_]struct { []const u8, u32, bool, bool }{ .{ "morning", 9, false, true }, .{ "noon", 12, true, true }, .{ "midday", 12, true, true }, .{ "afternoon", 15, true, true }, .{ "evening", 19, true, true }, .{ "night", 21, true, false } }) |x| if (p.is(i + lead, x[0]) and p.part == null) {
            // "tomorrow morning" has no word before it, but a day.
            if (lead == 0 and !x[3]) continue;
            if (lead == 0 and i > 0 and !p.used[i - 1]) if (!same(x[0], "noon") and !same(x[0], "midday")) continue;
            if (lead == 0 and i == 0 and p.len > 1) continue;
            p.part = .{ .from = x[1] * 3600, .late = x[2] };
            return p.take(i, lead + 1);
        };
        if (p.hour != null) return null;
        const after = p.is(i, "at") or p.is(i, "from") or p.is(i, "by") or p.is(i, "@");
        const k = i + @intFromBool(after);
        const first = clockOf(p.word(k)) orelse return null;
        var n: usize = k - i + 1;
        var h = first[0];
        // "10:30 pm" too: two digits before the sign aren't always what a clock of 24 hours shows.
        if (half(p.word(k + 1))) |late| {
            if (with(h, late)) |x| h = x else if (h.h < 13) return null;
            n += 1;
        }
        var firm = h.sure or first[1] or after;
        // "11:30-12", "11:30 to 12:00", "9 - 10"
        var end: ?Hour = first[2];
        if (end == null and (p.is(i + n, "to") or p.is(i + n, "-") or p.is(i + n, "until") or p.is(i + n, "–"))) if (clockOf(p.word(i + n + 1))) |e| if (e[2] == null) {
            end = e[0];
            firm = firm or e[1];
            n += 2;
            if (half(p.word(i + n))) |late| {
                if (with(end.?, late)) |x| end = x else if (end.?.h < 13) return null;
                firm = true;
                n += 1;
            }
        };
        // "5" alone, and "5 to 6", may be anything.
        if (!firm) return null;
        p.hour = h;
        if (end) |e| {
            // "2 to 4pm": both are in the afternoon.
            if (e.sure and !h.sure and h.h < 12 and e.h >= 12 and h.h + 12 <= e.h) p.hour = .{ .h = h.h + 12, .m = h.m, .sure = true };
            const a = p.hour.?.h * 60 + p.hour.?.m;
            var b = e.h * 60 + e.m;
            while (b <= a) b += 12 * 60;
            p.out.long = (b - a) * 60;
        }
        return p.take(i, n);
    }

    fn finish(p: *Parser) void {
        const out = &p.out;
        if (p.hour) |h| {
            var t_ = h.h * 3600 + h.m * 60;
            if (!h.sure and h.h < 12) {
                if (p.part) |x| {
                    // "at 8 in the evening", "tonight at 1" is after midnight and stays.
                    if (x.late and h.h > 2) t_ += 12 * 3600;
                } else if (h.h < 7 or (h.h == 0)) {
                    // Nobody has a date at five in the morning without saying so.
                    t_ += 12 * 3600;
                } else if (out.day != null and out.day.? == p.today and t_ <= p.now) t_ += 12 * 3600;
            }
            out.time = t_ % day_s;
        } else if (out.time == null) if (p.part) |x| {
            out.time = x.from;
        };
        if (p.weekday) |d| {
            const ahead_ = @mod(@as(i32, d) - civil.weekday(p.today), 7);
            // "friday" said on a Friday is the next one, if its hour has passed or none is said.
            const over = ahead_ == 0 and (if (out.time) |x| x <= p.now else true);
            out.day = p.today + if (over) 7 else ahead_;
        }
        if (out.rule) |*r| if (out.day == null) {
            // The first day it comes on from now.
            const from = p.today + @intFromBool(out.time != null and out.time.? <= p.now);
            var day = from;
            if (r.days.len > 0) while (true) : (day += 1) {
                const fits = for (r.days.all()) |x| {
                    if (x.day == civil.weekday(day)) break true;
                } else false;
                if (fits) break;
            };
            out.day = day;
        };
        // An hour without a day is the next time the clock shows it.
        if (out.day == null) if (out.time) |x| {
            out.day = p.today + @intFromBool(x <= p.now);
        };
    }
};

/// `now`: as the clock here shows it.
pub fn parse(text: []const u8, now: i64) Said {
    var p: Parser = .{ .today = civil.dayOf(now), .now = civil.secondOf(now) };
    var it = std.mem.tokenizeAny(u8, text, " \t\r\n");
    while (it.next()) |w| {
        if (p.len == p.words.len) break;
        p.words[p.len] = w;
        p.len += 1;
    }
    // What only doesn't fit the end: "milk, tomorrow, at 5."
    var bare: [64][]const u8 = undefined;
    @memcpy(bare[0..p.len], p.words[0..p.len]);
    for (p.words[0..p.len]) |*w| {
        const cut = std.mem.trimEnd(u8, w.*, ",;!");
        if (cut.len > 0) w.* = cut;
    }
    var i: usize = 0;
    while (i < p.len) {
        const n = if (p.used[i]) 1 else p.at(i);
        i += @max(1, n);
    }
    p.finish();
    const out = &p.out;
    for (bare[0..p.len], 0..) |w, k| {
        if (p.used[k]) continue;
        // A word that only led to what was taken: "milk on", "milk -".
        const gap: usize = @intFromBool(out.title_len > 0);
        if (out.title_len + gap + w.len > out.title_buf.len) break;
        if (gap == 1) out.title_buf[out.title_len] = ' ';
        @memcpy(out.title_buf[out.title_len + gap ..][0..w.len], w);
        out.title_len += gap + w.len;
    }
    // What is beyond the words we look at belongs to it too.
    const more = std.mem.trim(u8, it.rest(), " \t\r\n");
    if (more.len > 0 and out.title_len + 1 + more.len <= out.title_buf.len) {
        out.title_buf[out.title_len] = ' ';
        @memcpy(out.title_buf[out.title_len + 1 ..][0..more.len], more);
        out.title_len += 1 + more.len;
    }
    out.title_len = std.mem.trimEnd(u8, out.title(), " ,;-").len;
    // Nothing but a time: then that is what was meant to be written down.
    if (out.title_len == 0 and text.len > 0) {
        const all = std.mem.trim(u8, text, " \t\r\n");
        var n = @min(all.len, out.title_buf.len);
        // No letter is cut in two.
        while (n > 0 and n < all.len and all[n] & 0xc0 == 0x80) n -= 1;
        var whole: Said = .{};
        @memcpy(whole.title_buf[0..n], all[0..n]);
        whole.title_len = n;
        return whole;
    }
    return p.out;
}

const Unit = enum { minute, hour, day, week, month, year };
fn unit(w: []const u8) ?Unit {
    const s = if (w.len > 2 and (w[w.len - 1] == 's' or w[w.len - 1] == 'S')) w[0 .. w.len - 1] else w;
    for ([_]struct { []const u8, Unit }{ .{ "minute", .minute }, .{ "min", .minute }, .{ "hour", .hour }, .{ "hr", .hour }, .{ "h", .hour }, .{ "day", .day }, .{ "week", .week }, .{ "month", .month }, .{ "year", .year } }) |x| if (same(s, x[0])) return x[1];
    return null;
}
fn number(w: []const u8) ?u32 {
    for ([_][]const u8{ "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve" }, 1..) |n, i| if (same(w, n)) return @intCast(i);
    if (w.len == 0 or w.len > 4) return null;
    for (w) |c| if (!std.ascii.isDigit(c)) return null;
    return std.fmt.parseInt(u32, w, 10) catch null;
}
/// "5", "5th", "22nd"
fn ordinal(w: []const u8) ?u8 {
    var s = w;
    for ([_][]const u8{ "st", "nd", "rd", "th", "." }) |x| if (std.ascii.endsWithIgnoreCase(s, x)) {
        s = s[0 .. s.len - x.len];
        break;
    };
    if (s.len == 0 or s.len > 2) return null;
    for (s) |c| if (!std.ascii.isDigit(c)) return null;
    const d = std.fmt.parseInt(u8, s, 10) catch return null;
    return if (d >= 1 and d <= 31) d else null;
}
fn weekdayOf(w: []const u8) ?u3 {
    for (civil.day_names, 0..) |n, i| {
        if (same(w, n) or same(w, n[0..3])) return @intCast(i);
        // "thurs", "tues", and "mondays"
        if (w.len > 3 and w.len < n.len and std.ascii.startsWithIgnoreCase(n, w) and w.len <= 5) return @intCast(i);
        if (w.len == n.len + 1 and same(w[0..n.len], n) and (w[n.len] == 's')) return @intCast(i);
    }
    return null;
}
fn monthOf(w: []const u8) ?u8 {
    for (civil.month_names, 1..) |n, i| if (same(w, n) or same(w, n[0..3])) return @intCast(i);
    return if (same(w, "sept")) 9 else null;
}
/// So many months on, on the same day or the last there is.
fn later(day: i32, months: u32) i32 {
    const d = civil.fromDays(day);
    const m = d.year * 12 + d.month - 1 + @as(i32, @intCast(months));
    const year = @divFloor(m, 12);
    const month: u8 = @intCast(@mod(m, 12) + 1);
    return civil.toDays(.{ .year = year, .month = month, .day = @intCast(@min(d.day, repeat.monthLength(year, month))) });
}

/// "am" and "pm". True is the afternoon.
fn half(w: []const u8) ?bool {
    if (same(w, "am") or same(w, "a.m.")) return false;
    if (same(w, "pm") or same(w, "p.m.")) return true;
    return null;
}
fn with(h: Hour, late: bool) ?Hour {
    if (h.h < 1 or h.h > 12) return null;
    return .{ .h = h.h % 12 + @as(u32, if (late) 12 else 0), .m = h.m, .sure = true };
}
/// An hour, whether it can only be one, and the one it goes to: "17:00", "5pm", "5.30pm", "5", "9-10:30".
fn clockOf(w: []const u8) ?struct { Hour, bool, ?Hour } {
    if (w.len == 0) return null;
    if (same(w, "noon") or same(w, "midday")) return .{ .{ .h = 12, .sure = true }, true, null };
    if (same(w, "midnight")) return .{ .{ .h = 0, .sure = true }, true, null };
    const dash = std.mem.findScalar(u8, w, '-') orelse {
        const one = hourOf(w) orelse return null;
        return .{ one[0], one[1], null };
    };
    const a = hourOf(w[0..dash]) orelse return null;
    const b = hourOf(w[dash + 1 ..]) orelse return null;
    // "1-2" may be anything.
    return .{ a[0], a[1] or b[1], b[0] };
}
fn hourOf(w_: []const u8) ?struct { Hour, bool } {
    var w = w_;
    var late: ?bool = null;
    for ([_]struct { []const u8, bool }{ .{ "am", false }, .{ "pm", true } }) |x| if (w.len > 2 and std.ascii.endsWithIgnoreCase(w, x[0])) {
        late = x[1];
        w = w[0 .. w.len - 2];
    };
    const sign = std.mem.findAny(u8, w, if (late != null) ":." else ":");
    const hs = if (sign) |s| w[0..s] else w;
    if (hs.len == 0 or hs.len > 2) return null;
    for (hs) |c| if (!std.ascii.isDigit(c)) return null;
    var h: Hour = .{ .h = std.fmt.parseInt(u32, hs, 10) catch return null };
    if (sign) |s| {
        const ms = w[s + 1 ..];
        if (ms.len != 2 or !std.ascii.isDigit(ms[0]) or !std.ascii.isDigit(ms[1])) return null;
        h.m = std.fmt.parseInt(u32, ms, 10) catch return null;
        // "08:15" and "17:00" are what the clock shows. "5:30" may be either half of the day.
        h.sure = hs.len == 2 or h.h == 0;
    }
    if (h.h > 23 or h.m > 59) return null;
    if (h.h > 12) h.sure = true;
    if (late) |x| h = with(h, x) orelse return null;
    return .{ h, sign != null or late != null };
}

const t = std.testing;

/// Said on Saturday, 2 January 2027, at 14:10.
const now_ = @as(i64, civil.toDays(.{ .year = 2027, .month = 1, .day = 2 })) * day_s + 14 * 3600 + 600;

fn expect(text: []const u8, want: []const u8) !void {
    errdefer std.debug.print("\"{s}\"\n", .{text});
    const s = parse(text, now_);
    var b: [800]u8 = undefined;
    var w: std.Io.Writer = .fixed(&b);
    try w.writeAll(s.title());
    try w.writeAll(" |");
    var c: [40]u8 = undefined;
    if (s.day) |d| try w.print(" {s} {s}", .{ civil.day_names[civil.weekday(d)][0..3], shared.when.date(d, civil.dayOf(now_), &c) });
    if (s.time) |x| try w.print(" {s}", .{shared.when.clock(x, false, &c)});
    if (s.long) |x| try w.print(" {d} min", .{x / 60});
    if (s.rule) |*r| {
        try w.writeByte(' ');
        try r.write(&w);
    }
    try t.expectEqualStrings(want, w.buffered());
}

test "as people say it" {
    try expect("call grandma tomorrow at 5", "call grandma | Sun 3 January 17:00");
    try expect("buy milk", "buy milk |");
    try expect("Buy milk at 18:00", "Buy milk | Sat 2 January 18:00");
    try expect("film at 10:30 pm", "film | Sat 2 January 22:30");
    try expect("wake up tomorrow at 12:05 AM", "wake up | Sun 3 January 00:05");
    try expect("buy milk at 6", "buy milk | Sat 2 January 18:00");
    try expect("take the bins out tonight", "take the bins out | Sat 2 January 20:00");
    try expect("tonight at 8 take the bins out", "take the bins out | Sat 2 January 20:00");
    try expect("water the plants every saturday at 9", "water the plants | Sat 9 January 09:00 FREQ=WEEKLY;BYDAY=SA");
    try expect("read two chapters every day at 21:00", "read two chapters | Sat 2 January 21:00 FREQ=DAILY");
    try expect("pay the rent on 5 january", "pay the rent | Tue 5 January");
    try expect("pay the rent january 1st", "pay the rent | Sat 1 January 2028");
    try expect("gym every mon, wed and fri at 7:30", "gym | Mon 4 January 07:30 FREQ=WEEKLY;BYDAY=MO,WE,FR");
    try expect("stand up every weekday at 9:15am", "stand up | Mon 4 January 09:15 FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR");
    try expect("call back in 10 minutes", "call back | Sat 2 January 14:20");
    try expect("in half an hour check the oven", "check the oven | Sat 2 January 14:40");
    try expect("renew passport in 3 months", "renew passport | Fri 2 April");
    try expect("lunch next sunday", "lunch | Sun 10 January");
    try expect("dentist friday 8:15", "dentist | Fri 8 January 08:15");
    try expect("lunch with Mia next friday noon", "lunch with Mia | Fri 8 January 12:00");
    try expect("party saturday", "party | Sat 9 January");
    try expect("party saturday at 20:00", "party | Sat 2 January 20:00");
    try expect("call with Mia 11:30 to 12:00 tomorrow", "call with Mia | Sun 3 January 11:30 30 min");
    try expect("workshop wednesday 10-12:30", "workshop | Wed 6 January 10:00 150 min");
    try expect("workshop wednesday 2 to 4pm", "workshop | Wed 6 January 14:00 120 min");
    try expect("workshop wednesday from 2 to 4pm", "workshop | Wed 6 January 14:00 120 min");
    try expect("swim tomorrow at 6pm for 45 minutes", "swim | Sun 3 January 18:00 45 min");
    try expect("tax 31.3.", "tax | Wed 31 March");
    try expect("tax 31.3.28", "tax | Fri 31 March 2028");
    try expect("exam 2027-06-14 at 9", "exam | Mon 14 June 09:00");
    try expect("rent the 1st", "rent | Mon 1 February");
    try expect("tomorrow morning feed the cat", "feed the cat | Sun 3 January 09:00");
    try expect("feed the cat in the evening", "feed the cat | Sat 2 January 19:00");
    try expect("breakfast at 8 in the morning", "breakfast | Sun 3 January 08:00");
    try expect("change filter every 3 months", "change filter | Sat 2 January FREQ=MONTHLY;INTERVAL=3");
    try expect("birthday of Noah yearly 9 january", "birthday of Noah | Sat 9 January FREQ=YEARLY");
    try expect("backup every other day at 11pm", "backup | Sat 2 January 23:00 FREQ=DAILY;INTERVAL=2");
    try expect("medicine every morning", "medicine | Sun 3 January 09:00 FREQ=DAILY");
}

test "what isn't meant as a time stays in the title" {
    try expect("read 5 pages", "read 5 pages |");
    try expect("see what may come", "see what may come |");
    try expect("sit in the sun", "sit in the sun |");
    try expect("Sun cream", "Sun cream |");
    try expect("buy the morning paper", "buy the morning paper |");
    try expect("morning run tomorrow", "morning run | Sun 3 January");
    try expect("call 555-1234", "call 555-1234 |");
    try expect("version 1.2.3 notes", "version 1.2.3 notes |");
    try expect("score 3-2", "score 3-2 |");
    try expect("every cloud has a silver lining", "every cloud has a silver lining |");
    try expect("wait for the bus", "wait for the bus |");
    try expect("meet at the station", "meet at the station |");
    try expect("tomorrow", "tomorrow |");
    try expect("", " |");
    try expect("   ", " |");
    try expect("milk, eggs, tomorrow.", "milk, eggs, tomorrow. |");
    try expect("milk, eggs, tomorrow, at 5", "milk, eggs | Sun 3 January 17:00");
    try expect("30.2. nothing", "30.2. nothing |");
}

test "whatever is typed, it ends, and no letter is lost that wasn't understood" {
    var prng: std.Random.DefaultPrng = .init(11);
    const r = prng.random();
    const bits = [_][]const u8{ "at", "5", "every", "in", "the", "31", "of", "february", "tomorrow", "mon", "and", "10-12", "12am", "0:00", "24:00", "pm", "for", "99999", "hours", "next", "week", "29", "feb", "ä", "\xff", ",", "-", "to", "until", "on", "1.1.", "0.0.0", "2028-02-30", "second", "month", "night", "this" };
    for (0..30_000) |_| {
        var b: [600]u8 = undefined;
        var w: std.Io.Writer = .fixed(&b);
        for (0..r.uintLessThan(usize, 12)) |_| try w.print("{s} ", .{bits[r.uintLessThan(usize, bits.len)]});
        const s = parse(w.buffered(), now_);
        if (s.time) |x| try t.expect(x < day_s and s.day != null);
        if (s.day) |d| try t.expect(d > 0);
        if (std.mem.find(u8, w.buffered(), "ä") != null) try t.expect(std.mem.find(u8, s.title(), "ä") != null);
    }
    const long: [3000]u8 = @splat('x');
    try t.expectEqual(512, parse(&long, now_).title_len);
}
