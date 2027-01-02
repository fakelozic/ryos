//! An entry as somebody changes it in a window, and how that is written. Of a row it is always clear which are meant: only
//! this one, or all of them.

const std = @import("std");
const shared = @import("shared");
const entry = @import("entry.zig");
const due = @import("due.zig");
const repeat = @import("repeat.zig");
const store_mod = @import("store.zig");
const civil = shared.civil;
const Allocator = std.mem.Allocator;
const Entry = entry.Entry;
const Store = store_mod.Store;
const Rule = repeat.Rule;
const day_s = civil.day_s;
const Error = due.Error;

/// Which of a row.
pub const Scope = enum { one, all, following };

/// What is to be. Null is what nobody touched: it stays as it is in the file, letter by letter.
pub const Draft = struct {
    kind: entry.Kind,
    title: ?[]const u8 = null,
    place: ?[]const u8 = null,
    notes: ?[]const u8 = null,
    when: ?union(enum) { never, at: entry.When } = null,
    rule: ?union(enum) { once, rule: Rule } = null,
    /// Seconds after it begins; none for no message.
    bell: ?union(enum) { none, from: i64 } = null,
    /// Another list.
    list: ?[]const u8 = null,
};

/// A message comes with a reminder at its time. For an entry of the calendar somebody says when.
fn todoBell(whole: bool) i64 {
    return if (whole) due.bell_whole else due.bell_timed;
}

/// A new one. `d.title` is there.
pub fn make(s: *Store, l: *store_mod.List, d: *const Draft, now: i64) Error!*Entry {
    const new = try s.make(l, d.kind);
    errdefer s.drop(new.file);
    const a = new.file.arena.allocator();
    try write(s, a, new.calendar, new.part, d);
    try entry.touch(a, new.part, now);
    try s.save(new.file);
    return new.file.entries[0];
}
fn write(s: *const Store, a: Allocator, calendar: anytype, p: anytype, d: *const Draft) Error!void {
    for ([_]?[]const u8{ d.title, d.place, d.notes }, [_][]const u8{ "SUMMARY", "LOCATION", "DESCRIPTION" }) |words, name| if (words) |w| try p.setText(a, name, w);
    if (d.when) |w| switch (w) {
        .never => try entry.setWhen(a, calendar, p, d.kind, null, null),
        // A reminder keeps its hour wherever one is, a meeting its place's.
        .at => |x| try entry.setWhen(a, calendar, p, d.kind, x, if (d.kind == .event) s.fixed() else null),
    };
    if (d.rule) |r| try entry.setRule(a, p, if (r == .rule) r.rule else null);
    const title = d.title orelse "";
    if (d.kind == .todo) {
        if (d.when) |w| try entry.setBell(a, p, if (w == .at) todoBell(w.at.whole) else null, title);
    } else if (d.bell) |b| try entry.setBell(a, p, if (b == .from) b.from else null, title);
}

/// Changes one. Of a row `.one` is that at `at` alone. Another rule or another list is always for all of it.
pub fn change(s: *Store, uid: []const u8, at: i64, scope: Scope, d: *const Draft, now: i64) Error!void {
    const e = s.find(uid) orelse return error.Gone;
    const f = e.file.?;
    const a = f.arena.allocator();
    const row = e.repeats() or e.strange;
    if (scope == .one and e.repeats() and d.rule == null) {
        try write(s, a, e.calendar, try part(a, e, at, s, now), d);
    } else {
        var all = d.*;
        if (row) if (d.when) |w| if (w == .at) {
            all.when = .{ .at = moved(s, e, at, w.at) orelse return error.Gone };
            // "Every Monday" put on a Tuesday is every Tuesday from then on.
            if (d.rule == null) if (e.rule) |r| if (civil.weekday(civil.dayOf(all.when.?.at.start)) != civil.weekday(civil.dayOf(e.at.?)) and r.days.len == 1 and r.days.all()[0].nth == 0) {
                var new = r;
                new.days = .{};
                all.rule = .{ .rule = new };
            };
        };
        if (row and (d.when != null or d.rule != null)) entry.forgetSingles(e);
        try write(s, a, e.calendar, e.part, &all);
        try entry.touch(a, e.part, now);
    }
    try s.save(f);
    if (d.list) |id| if (!std.mem.eql(u8, id, f.list.id)) {
        _ = try s.move(f, s.list(id) orelse return error.Gone);
    };
}
fn part(a: Allocator, e: *const Entry, at: i64, s: *const Store, now: i64) Error!@TypeOf(e.part) {
    const p = try entry.alone(a, e, at, s.home());
    try entry.touch(a, p, now);
    return p;
}
/// The one at `at` gets that time: when the first of the row is then.
fn moved(s: *const Store, e: *const Entry, at: i64, to: entry.When) ?entry.When {
    const first = e.at orelse return null;
    const was = e.where.shown(at, s.home());
    const long = to.end - to.start;
    if (at == first) return to;
    // By the day: an hour more or less because the clocks were changed in between isn't meant.
    const days = civil.dayOf(to.start) - civil.dayOf(was);
    const start = (@as(i64, civil.dayOf(e.where.shown(first, s.home())) + days)) * day_s + civil.secondOf(to.start);
    return .{ .start = start, .end = start + long, .whole = to.whole };
}

/// Throws it away. What else is in the same file stays.
pub fn remove(s: *Store, uid: []const u8, at: i64, scope: Scope, now: i64) Error!void {
    const e = s.find(uid) orelse return error.Gone;
    const f = e.file.?;
    const a = f.arena.allocator();
    if (e.repeats()) switch (scope) {
        .one => {
            try entry.dropOne(a, e, at, now);
            return s.save(f);
        },
        .following => if (try entry.endBefore(a, e, at, now, s.home())) return s.save(f),
        .all => {},
    };
    if (f.entries.len == 1) return s.remove(f);
    for (e.changed) |*c| e.calendar.dropPart(c.part);
    e.calendar.dropPart(e.part);
    return s.save(f);
}

const t = std.testing;
const Room = store_mod.testing.Room;
const day0 = @as(i64, 20820) * day_s;
const hour = 3600;

const Try = struct {
    room: Room,
    s: Store,
    fn init(x: *Try) !void {
        try x.room.init();
        x.s = try .open(t.allocator, x.room.env());
        x.s.here.zone.deinit(t.allocator);
        x.s.here.zone = try shared.zone.Zone.named(t.allocator, "Europe/Vienna");
        x.s.here.places.name = "Europe/Vienna";
    }
    fn deinit(x: *Try) void {
        x.s.deinit();
        x.room.deinit();
    }
    fn expect(x: *Try, from: i64, days: i64, want: []const u8) !void {
        var all: std.ArrayList(entry.Occurrence) = .empty;
        defer all.deinit(t.allocator);
        var it = x.s.all();
        while (it.next()) |e| try entry.between(t.allocator, e, x.s.home(), from, from + days * day_s, &all);
        std.mem.sort(entry.Occurrence, all.items, {}, entry.Occurrence.before);
        var b: [600]u8 = undefined;
        var w: std.Io.Writer = .fixed(&b);
        for (all.items, 0..) |*o, i| {
            var c: [60]u8 = undefined;
            if (i > 0) try w.writeAll(", ");
            try w.print("{s} {s}", .{ o.entry.title, shared.when.short(civil.dayOf(o.start), &c) });
            if (!o.whole()) try w.print(" {s}", .{shared.when.clock(civil.secondOf(o.start), false, &c)});
        }
        try t.expectEqualStrings(want, w.buffered());
    }
};

test "a row: one of them, all of them, and from one on" {
    var x: Try = undefined;
    try x.init();
    defer x.deinit();
    const s = &x.s;
    // Monday, 4 January, 18:00, every Monday.
    const mon = day0 + 2 * day_s + 18 * hour;
    const e = try make(s, s.lists.items[0], &.{ .kind = .event, .title = "Swim", .when = .{ .at = .{ .start = mon, .end = mon + hour, .whole = false } }, .rule = .{ .rule = .{ .often = .week } }, .bell = .{ .from = -900 } }, day0);
    var id: [64]u8 = undefined;
    const uid = id[0..e.uid.len];
    @memcpy(uid, e.uid);
    try t.expectEqual(-900, e.bells[0].from);
    try x.expect(day0, 28, "Swim 4 Jan 18:00, Swim 11 Jan 18:00, Swim 18 Jan 18:00, Swim 25 Jan 18:00");
    // The second an hour later, and under another name.
    const second = mon + 7 * day_s;
    try change(s, uid, second, .one, &.{ .kind = .event, .title = "Race", .when = .{ .at = .{ .start = second + hour, .end = second + 2 * hour, .whole = false } } }, day0);
    try x.expect(day0, 28, "Swim 4 Jan 18:00, Race 11 Jan 19:00, Swim 18 Jan 18:00, Swim 25 Jan 18:00");
    // Only the words of all: the one that differs stays.
    try change(s, uid, mon, .all, &.{ .kind = .event, .place = "Pool" }, day0);
    try x.expect(day0, 14, "Swim 4 Jan 18:00, Race 11 Jan 19:00");
    // The third is put on a Tuesday, for all: the row moves by a day.
    const third = mon + 14 * day_s;
    try change(s, uid, third, .all, &.{ .kind = .event, .when = .{ .at = .{ .start = third + day_s + hour, .end = third + day_s + 2 * hour, .whole = false } } }, day0);
    try x.expect(day0, 28, "Swim 5 Jan 19:00, Swim 12 Jan 19:00, Swim 19 Jan 19:00, Swim 26 Jan 19:00");
    try remove(s, uid, mon + day_s + hour + 7 * day_s, .one, day0);
    try x.expect(day0, 28, "Swim 5 Jan 19:00, Swim 19 Jan 19:00, Swim 26 Jan 19:00");
    try remove(s, uid, mon + day_s + hour + 21 * day_s, .following, day0);
    try x.expect(day0, 60, "Swim 5 Jan 19:00, Swim 19 Jan 19:00");
    // In summer it is still at seven there.
    s.begin();
    try remove(s, uid, mon + day_s + hour, .following, day0);
    try x.expect(day0, 60, "");
    try t.expectError(error.Gone, remove(s, uid, mon, .all, day0));
    try s.undo();
    try x.expect(day0, 60, "Swim 5 Jan 19:00, Swim 19 Jan 19:00");
}

test "every Monday put on a Tuesday is every Tuesday, and a weekday row stays one" {
    var x: Try = undefined;
    try x.init();
    defer x.deinit();
    const s = &x.s;
    const mon = day0 + 2 * day_s;
    var e = try make(s, s.lists.items[0], &.{ .kind = .event, .title = "A", .when = .{ .at = .{ .start = mon, .end = mon + day_s, .whole = true } }, .rule = .{ .rule = Rule.parse("FREQ=WEEKLY;BYDAY=MO").? } }, day0);
    try change(s, e.uid, mon, .all, &.{ .kind = .event, .when = .{ .at = .{ .start = mon + day_s, .end = mon + 2 * day_s, .whole = true } } }, day0);
    try x.expect(day0, 14, "A 5 Jan, A 12 Jan");
    e = s.lists.items[0].files.items[0].entries[0];
    try change(s, e.uid, e.at.?, .all, &.{ .kind = .event, .rule = .{ .rule = Rule.parse("FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR").? } }, day0);
    try x.expect(day0, 9, "A 5 Jan, A 6 Jan, A 7 Jan, A 8 Jan");
}

test "a reminder gets and loses its day, goes to another list, and what else is in its file stays" {
    var x: Try = undefined;
    try x.init();
    defer x.deinit();
    const s = &x.s;
    const home = try s.newList("Home", null);
    var e = try make(s, s.list("mine") orelse s.lists.items[0], &.{ .kind = .todo, .title = "Milk" }, day0);
    try t.expectEqual(null, e.at);
    try change(s, e.uid, 0, .all, &.{ .kind = .todo, .when = .{ .at = .{ .start = day0, .end = day0 + day_s, .whole = true } }, .list = home.id }, day0);
    e = home.files.items[0].entries[0];
    try t.expectEqual(due.bell_whole, e.bells[0].from);
    try change(s, e.uid, e.at.?, .all, &.{ .kind = .todo, .when = .never, .title = "Milk, 2" }, day0);
    e = home.files.items[0].entries[0];
    try t.expect(e.at == null and e.bells.len == 0);
    try t.expectEqualStrings("Milk, 2", e.title);
    try x.room.put("home/two.ics", "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:1\nSUMMARY:One\nDTSTART;VALUE=DATE:20270102\nEND:VEVENT\nBEGIN:VEVENT\nUID:2\nSUMMARY:Two\nDTSTART;VALUE=DATE:20270102\nEND:VEVENT\nEND:VCALENDAR\n");
    _ = try s.refresh();
    try remove(s, "1", day0, .all, day0);
    try x.expect(day0, 1, "Two 2 Jan");
}
