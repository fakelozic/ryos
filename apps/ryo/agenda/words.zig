//! When something is and how often it comes, as people say it.

const std = @import("std");
const shared = @import("shared");
const entry = @import("entry.zig");
const repeat = @import("repeat.zig");
const due = @import("due.zig");
const civil = shared.civil;
const when = shared.when;
const Writer = std.Io.Writer;
const day_s = civil.day_s;

/// "every day", "every 2 weeks", "every Monday and Thursday", "the last Friday of every month"
pub fn rule(w: *Writer, r: *const repeat.Rule, start: i64) Writer.Error!void {
    const day = civil.dayOf(start);
    const d = civil.fromDays(day);
    const days = r.days.all();
    const plain = r.picks.len == 0 and r.months == 0 and r.month_days.len == 0;
    switch (r.often) {
        .week => if (plain and days.len > 0) {
            var bits: u7 = 0;
            for (days) |x| bits |= @as(u7, 1) << x.day;
            if (r.every == 1) {
                if (bits == 0x7f) return w.writeAll("every day");
                if (bits == 0x1f) return w.writeAll("every weekday");
                if (bits == 0x60) return w.writeAll("every weekend");
                try w.writeAll("every ");
            } else try w.print("every {d} weeks on ", .{r.every});
            var left: u32 = @popCount(bits);
            for (civil.day_names, 0..) |n, i| if (bits >> @intCast(i) & 1 != 0) {
                try w.writeAll(n);
                left -= 1;
                if (left > 0) try w.writeAll(if (left == 1) " and " else ", ");
            };
            return;
        },
        .month => {
            const nth = if (r.picks.len == 0 and r.months == 0 and r.month_days.len == 0 and days.len == 1) days[0].nth else 0;
            if (nth != 0 and nth <= 4 and nth >= -1) {
                try w.print("the {s} {s} of ", .{ switch (nth) {
                    1 => "first",
                    2 => "second",
                    3 => "third",
                    4 => "fourth",
                    else => "last",
                }, civil.day_names[days[0].day] });
            } else if (days.len == 0 and r.months == 0 and r.month_days.len == 1 and r.month_days.all()[0] == -1) try w.writeAll("the last day of ");
        },
        .day, .year => {},
    }
    const one = switch (r.often) {
        .day => "day",
        .week => "week",
        .month => "month",
        .year => "year",
    };
    if (r.often == .week and r.every == 1 and plain) return w.print("every {s}", .{civil.day_names[civil.weekday(day)]});
    if (r.every == 1) try w.print("every {s}", .{one}) else try w.print("every {d} {s}s", .{ r.every, one });
    if (r.often == .year and plain and days.len == 0) try w.print(" on {d} {s}", .{ d.day, civil.month_names[d.month - 1] });
}

/// Of a reminder: "18:00", "Yesterday, 20:00", "Before the day ends", with how often: "21:00, every day". `under`: a day that
/// is told already, by words over it.
pub fn reminder(w: *Writer, o: *const entry.Occurrence, now: i64, under: ?i32, twelve: bool) Writer.Error!void {
    var b: [60]u8 = undefined;
    const day = civil.dayOf(o.start);
    const today = civil.dayOf(now);
    if (o.whole()) {
        try w.writeAll(if (day == today) "Before the day ends" else if (day == under) "All day" else when.day(day, today, &b));
    } else try w.writeAll(if (day == today or day == under) when.clock(civil.secondOf(o.start), twelve, &b) else when.moment(o.start, now, twelve, &b));
    try often(w, o);
}
pub fn often(w: *Writer, o: *const entry.Occurrence) Writer.Error!void {
    if (o.row.rule) |*r| {
        try w.writeAll(", ");
        try rule(w, r, o.row.at.?);
    } else if (o.row.repeats() or o.row.strange) try w.writeAll(", comes again");
}
/// Of an entry, on the day that is looked at: "11:30 to 12:00", "All day", "Until Monday".
pub fn event(w: *Writer, o: *const entry.Occurrence, day: i32, twelve: bool) Writer.Error!void {
    var a: [60]u8 = undefined;
    var b: [60]u8 = undefined;
    const first = civil.dayOf(o.start);
    // Midnight still belongs to the day before it.
    const last = civil.dayOf(@max(o.start, o.end - 1));
    if (first == last) {
        if (o.whole()) return w.writeAll("All day");
        const from = when.clock(civil.secondOf(o.start), twelve, &a);
        if (o.end == o.start) return w.writeAll(from);
        return w.print("{s} to {s}", .{ from, when.clock(civil.secondOf(o.end), twelve, &b) });
    }
    if (day == last) {
        if (o.whole()) return w.writeAll("The last day");
        return w.print("Until {s}", .{when.clock(civil.secondOf(o.end), twelve, &a)});
    }
    if (day == first and !o.whole()) return w.print("{s} until {s}", .{ when.clock(civil.secondOf(o.start), twelve, &a), when.date(last, day, &b) });
    try w.print("Until {s}", .{when.date(last, day, &b)});
}
/// "now", "in 15 minutes", "in 2 hours", "tomorrow": how long until it.
pub fn until(w: *Writer, seconds: i64) Writer.Error!void {
    const min = @divFloor(seconds + 30, 60);
    if (min <= 0) return w.writeAll("now");
    if (min < 90) return w.print("in {d} minute{s}", .{ min, if (min == 1) "" else "s" });
    const h = @divFloor(min + 30, 60);
    if (h < 36) return w.print("in {d} hour{s}", .{ h, if (h == 1) "" else "s" });
    try w.print("in {d} days", .{@divFloor(h + 12, 24)});
}

/// A line of `ryo-agenda --today`: words with a tab between them. What is read there by another program is split at the tabs,
/// so none may be in a name.
pub fn line(w: *Writer, x: *const due.Shown, home: *const shared.zone.Zone) Writer.Error!void {
    const o = &x.o;
    try w.writeAll(if (o.entry.kind == .event) "event" else if (x.missed) "missed" else "todo");
    try w.writeByte('\t');
    try tidy(w, o.row.uid);
    try w.print("\t{d}\t{d}\t{d}\t{t}\t", .{ o.at, o.moment(home), @intFromBool(o.whole()), o.row.file.?.list.look() });
    try tidy(w, o.entry.title);
    try w.writeByte('\n');
}
fn tidy(w: *Writer, s: []const u8) Writer.Error!void {
    for (s) |c| try w.writeByte(if (c < ' ') ' ' else c);
}

const t = std.testing;

test "how often, as people say it" {
    const start = @as(i64, 20820) * day_s;
    for ([_][2][]const u8{
        .{ "FREQ=DAILY", "every day" },
        .{ "FREQ=DAILY;INTERVAL=3", "every 3 days" },
        .{ "FREQ=WEEKLY", "every Saturday" },
        .{ "FREQ=WEEKLY;INTERVAL=2", "every 2 weeks" },
        .{ "FREQ=WEEKLY;BYDAY=TH,MO", "every Monday and Thursday" },
        .{ "FREQ=WEEKLY;BYDAY=MO,WE,FR;INTERVAL=2", "every 2 weeks on Monday, Wednesday and Friday" },
        .{ "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR", "every weekday" },
        .{ "FREQ=WEEKLY;BYDAY=SA,SU", "every weekend" },
        .{ "FREQ=MONTHLY", "every month" },
        .{ "FREQ=MONTHLY;BYDAY=-1FR", "the last Friday of every month" },
        .{ "FREQ=MONTHLY;BYDAY=2TU;INTERVAL=3", "the second Tuesday of every 3 months" },
        .{ "FREQ=MONTHLY;BYMONTHDAY=-1", "the last day of every month" },
        .{ "FREQ=YEARLY", "every year on 2 January" },
    }) |x| {
        var b: [200]u8 = undefined;
        var w: Writer = .fixed(&b);
        try rule(&w, &repeat.Rule.parse(x[0]).?, start);
        try t.expectEqualStrings(x[1], w.buffered());
    }
}

test "how long until it" {
    for ([_]struct { i64, []const u8 }{ .{ -5, "now" }, .{ 20, "now" }, .{ 60, "in 1 minute" }, .{ 900, "in 15 minutes" }, .{ 3600, "in 60 minutes" }, .{ 7200, "in 2 hours" }, .{ 2 * day_s, "in 2 days" } }) |x| {
        var b: [40]u8 = undefined;
        var w: Writer = .fixed(&b);
        try until(&w, x[0]);
        try t.expectEqualStrings(x[1], w.buffered());
    }
}
