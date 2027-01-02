//! What is due: what rings and when, what the top bar shows under the clock, and what a person does with it there.

const std = @import("std");
const zui = @import("zui");
const shared = @import("shared");
const entry = @import("entry.zig");
const store_mod = @import("store.zig");
const say = @import("say.zig");
const civil = shared.civil;
const Entry = entry.Entry;
const Occurrence = entry.Occurrence;
const Store = store_mod.Store;
const Allocator = std.mem.Allocator;
const day_s = civil.day_s;

/// A reminder with an hour rings at that hour, one for a day at nine in the morning.
pub const bell_timed: i64 = 0;
pub const bell_whole: i64 = 9 * 3600;
/// So long after its time a reminder counts as missed. Before that somebody may just be doing it.
pub const grace = 10 * 60;

/// Its time has passed and nobody did it. `now`: as the clock here shows it.
pub fn missed(o: *const Occurrence, now: i64) bool {
    return o.entry.kind == .todo and !o.done() and now >= if (o.whole()) o.start + day_s else o.start + grace;
}

// ── ringing ──────────────────────────────────────────────────────────────────────────────────

pub const Ring = struct { o: Occurrence, moment: i64 };

/// How far before and after an entry its bells can be.
fn reach(e: *const Entry) ?[2]i64 {
    var low: i64 = std.math.maxInt(i64);
    var high: i64 = std.math.minInt(i64);
    for (e.bells) |b| switch (b) {
        .from => |s| {
            low = @min(low, s);
            high = @max(high, s);
        },
        .at => {},
    };
    for (e.changed) |*c| if (reach(c)) |r| {
        low = @min(low, r[0]);
        high = @max(high, r[1]);
    };
    return if (low > high) null else .{ low, high };
}
/// Bells until this moment don't ring: they were heard, or the entry was made when their time had passed. Who writes down
/// last week's visit to the dentist needs no message about it.
fn quiet(e: *const Entry) i64 {
    return @max(e.heard orelse std.math.minInt(i64), if (e.touched) |x| x - 1 else std.math.minInt(i64));
}
/// Every bell of `e` after `from` and not after `to`, both moments. Of a reminder that comes again only the last: three days
/// away it is there once.
fn bellsOf(gpa: Allocator, e: *const Entry, home: *const shared.zone.Zone, from: i64, to: i64, times: *std.ArrayList(Occurrence), out: *std.ArrayList(Ring)) Allocator.Error!void {
    if (e.at == null or e.off or (e.done and !e.repeats())) return;
    const began = out.items.len;
    for (e.bells) |b| if (b == .at and b.at > from and b.at <= to and b.at > quiet(e)) {
        times.clearRetainingCapacity();
        try entry.between(gpa, e, home, home.local(b.at) - 1, home.local(b.at) + 400 * day_s, times);
        std.mem.sort(Occurrence, times.items, {}, Occurrence.before);
        if (times.items.len > 0) try out.append(gpa, .{ .o = times.items[0], .moment = b.at });
    };
    if (reach(e)) |r| {
        times.clearRetainingCapacity();
        try entry.between(gpa, e, home, home.local(from) - r[1] - day_s, home.local(to) - r[0] + day_s, times);
        for (times.items) |o| {
            if (o.done()) continue;
            const before = quiet(o.entry);
            const begins = o.moment(home);
            for (o.entry.bells) |b| switch (b) {
                .from => |s| if (begins + s > from and begins + s <= to and begins + s > before) try out.append(gpa, .{ .o = o, .moment = begins + s }),
                .at => {},
            };
        }
    }
    if (e.kind == .event or out.items.len < began + 2) return;
    var last = out.items[began];
    for (out.items[began..]) |x| if (x.moment > last.moment) {
        last = x;
    };
    out.items.len = began;
    out.appendAssumeCapacity(last);
}
/// What rings after `from` and not after `to`, the first first.
pub fn rings(gpa: Allocator, s: *const Store, from: i64, to: i64) Allocator.Error![]Ring {
    var out: std.ArrayList(Ring) = .empty;
    errdefer out.deinit(gpa);
    var times: std.ArrayList(Occurrence) = .empty;
    defer times.deinit(gpa);
    var it = s.all();
    while (it.next()) |e| try bellsOf(gpa, e, s.home(), from, to, &times, &out);
    std.mem.sort(Ring, out.items, {}, struct {
        fn f(_: void, a: Ring, b: Ring) bool {
            return if (a.moment != b.moment) a.moment < b.moment else Occurrence.before({}, a.o, b.o);
        }
    }.f);
    return out.toOwnedSlice(gpa);
}
/// So far ahead is looked. When nothing rings until then, it is looked again at that time.
const farthest = 60 * day_s;

/// The next moment something rings after `from`, or has to be looked again. Null: nothing will ever ring.
pub fn next(gpa: Allocator, s: *const Store, from: i64) Allocator.Error!?i64 {
    var any = false;
    var it = s.all();
    while (it.next()) |e| if (e.bells.len > 0 and !e.off and (!e.done or e.repeats())) {
        any = true;
    };
    if (!any) return null;
    // A daily one has an answer in the first days, and then the others needn't be gone through for months.
    var span: i64 = 2 * day_s;
    while (true) : (span = @min(farthest, span * 6)) {
        const found = try rings(gpa, s, from, from + span);
        defer gpa.free(found);
        if (found.len > 0) {
            // Of a daily reminder `rings` keeps the last, and the first is asked for.
            var first = found[0].moment;
            while (true) {
                const earlier = try rings(gpa, s, from, first - 1);
                defer gpa.free(earlier);
                if (earlier.len == 0) break;
                first = earlier[0].moment;
            }
            return first;
        }
        if (span == farthest) return from + farthest;
    }
}

// ── under the clock ──────────────────────────────────────────────────────────────────────────

pub const Shown = struct { o: Occurrence, missed: bool };

/// What was missed and nobody put away, and what of today is still to come.
pub fn bar(gpa: Allocator, s: *const Store, now: i64) Allocator.Error![]Shown {
    var out: std.ArrayList(Shown) = .empty;
    errdefer out.deinit(gpa);
    var times: std.ArrayList(Occurrence) = .empty;
    defer times.deinit(gpa);
    const home = s.home();
    const here = home.local(now);
    const today = @divFloor(here, day_s) * day_s;
    var it = s.all();
    while (it.next()) |e| switch (e.kind) {
        .todo => {
            const o = entry.current(e, home, here) orelse continue;
            if (o.start >= today + day_s) continue;
            const late = missed(&o, here);
            if (o.entry.heard orelse e.heard) |h| if (h >= o.moment(home)) continue;
            try out.append(gpa, .{ .o = o, .missed = late });
        },
        .event => {
            times.clearRetainingCapacity();
            try entry.between(gpa, e, home, here, today + day_s, &times);
            for (times.items) |o| if (o.end > here or o.start >= here) try out.append(gpa, .{ .o = o, .missed = false });
        },
    };
    std.mem.sort(Shown, out.items, {}, struct {
        fn f(_: void, a: Shown, b: Shown) bool {
            return if (a.missed != b.missed) a.missed else Occurrence.before({}, a.o, b.o);
        }
    }.f);
    return out.toOwnedSlice(gpa);
}

/// When `all`, which `bar` gave at `now`, would be another by itself: who shows it asks again then, and not before.
pub fn until(s: *const Store, all: []const Shown, now: i64) i64 {
    const home = s.home();
    const here = home.local(now);
    var then = (@divFloor(here, day_s) + 1) * day_s;
    for (all) |*x| {
        const o = &x.o;
        const over = if (x.missed or o.whole()) continue else if (o.entry.kind == .todo) o.start + grace else @max(o.end, o.start + 1);
        if (over > here) then = @min(then, over);
    }
    return @max(home.instant(then).t, now + 1);
}

// ── what is done with one ────────────────────────────────────────────────────────────────────

pub const Later = enum {
    ten_minutes,
    evening,
    tomorrow,
    week,

    /// When that is, for something that was to be at `start`. A whole day stays one where that makes sense.
    pub fn of(l: Later, start: i64, whole: bool, now: i64) entry.When {
        const today = @divFloor(now, day_s) * day_s;
        const at = @mod(start, day_s);
        const to: i64 = switch (l) {
            // To the minute, and never less than ten.
            .ten_minutes => @divFloor(now + 600 + 59, 60) * 60,
            .evening => if (now < today + 19 * 3600) today + 19 * 3600 else today + 21 * 3600,
            .tomorrow => today + day_s + at,
            .week => today + 7 * day_s + at,
        };
        const still = whole and (l == .tomorrow or l == .week);
        return .{ .start = to, .end = to + @as(i64, if (still) day_s else 0), .whole = still };
    }
};

/// Nothing by that name: somebody else took it away meanwhile.
pub const Error = store_mod.Error || error{Gone};

fn fileOf(s: *Store, uid: []const u8) Error!struct { *Entry, *store_mod.File, Allocator } {
    const e = s.find(uid) orelse return error.Gone;
    const f = e.file.?;
    return .{ e, f, f.arena.allocator() };
}
fn is(e: *const Entry, at: i64) bool {
    return e.repeats() or e.at == null or e.at.? == at;
}

pub fn done(s: *Store, uid: []const u8, at: i64, on: bool, now: i64) Error!void {
    const e, const f, const a = try fileOf(s, uid);
    if (!is(e, at)) return error.Gone;
    try entry.setDone(a, e, at, on, now, s.home());
    try s.save(f);
}
pub fn later(s: *Store, uid: []const u8, at: i64, how: Later, now: i64) Error!void {
    const e, const f, const a = try fileOf(s, uid);
    const is_now = for (e.changed) |*c| {
        if (c.of.? == at) break c;
    } else e;
    const from = (is_now.at orelse return error.Gone) + if (e.kind == .todo) is_now.long else 0;
    try put(s, e, f, a, at, how.of(is_now.where.shown(from, s.home()), is_now.whole(), s.home().local(now)), now);
}
/// A reminder gets another time, this one of its row only.
pub fn put(s: *Store, e: *const Entry, f: *store_mod.File, a: Allocator, at: i64, when: entry.When, now: i64) Error!void {
    const p = try entry.alone(a, e, at, s.home());
    try entry.setWhen(a, e.calendar, p, .todo, when, null);
    try entry.setBell(a, p, if (when.whole) bell_whole else bell_timed, e.title);
    try entry.touch(a, p, now);
    try s.save(f);
}
/// It is no longer shown under the clock, and doesn't ring. It isn't done.
pub fn hide(s: *Store, uid: []const u8, at: i64, now: i64) Error!void {
    const e, const f, const a = try fileOf(s, uid);
    const one = for (e.changed) |*c| {
        if (c.of.? == at) break c;
    } else e;
    var heard = now;
    // One that is still to come today must not come back at its hour.
    if (entry.current(e, s.home(), s.home().local(now))) |o| {
        const begins = o.moment(s.home());
        heard = @max(heard, begins);
        for (one.bells) |b| switch (b) {
            .from => |x| heard = @max(heard, begins + x),
            .at => {},
        };
    }
    try entry.setHeard(a, one.part, heard);
    try entry.touch(a, one.part, now);
    try s.save(f);
}
/// A new reminder out of what somebody said.
pub fn add(s: *Store, l: *store_mod.List, what: *const say.Said, now: i64) Error!*Entry {
    const new = try s.make(l, .todo);
    errdefer s.drop(new.file);
    const a = new.file.arena.allocator();
    try new.part.setText(a, "SUMMARY", what.title());
    if (what.start()) |at| {
        const whole = what.time == null;
        try entry.setWhen(a, new.calendar, new.part, .todo, .{ .start = at, .end = at, .whole = whole }, null);
        try entry.setBell(a, new.part, if (whole) bell_whole else bell_timed, what.title());
        if (what.rule) |r| try entry.setRule(a, new.part, r);
    }
    try entry.touch(a, new.part, now);
    try s.save(new.file);
    return new.file.entries[0];
}

const t = std.testing;
const Room = store_mod.testing.Room;

/// Lists in a folder of their own, in a place whose clock shows what UTC's does.
const Try = struct {
    room: Room,
    s: Store,
    fn init(x: *Try, files: []const [2][]const u8) !void {
        try x.room.init();
        for (files) |f| try x.room.put(f[0], try std.fmt.bufPrint(&buf, "BEGIN:VCALENDAR\n{s}\nEND:VCALENDAR\n", .{f[1]}));
        x.s = try .open(t.allocator, x.room.env());
        x.s.here.zone.deinit(t.allocator);
        _ = try x.s.refresh();
    }
    var buf: [4000]u8 = undefined;
    fn deinit(x: *Try) void {
        x.s.deinit();
        x.room.deinit();
    }
    fn expectRings(x: *Try, from: i64, to: i64, want: []const u8) !void {
        const r = try rings(t.allocator, &x.s, from, to);
        defer t.allocator.free(r);
        var b: [600]u8 = undefined;
        var w: std.Io.Writer = .fixed(&b);
        for (r, 0..) |x_, i| {
            var c: [60]u8 = undefined;
            try w.print("{s}{s} {s}", .{ if (i > 0) ", " else "", x_.o.entry.title, shared.when.moment(x_.moment, start_, false, &c) });
        }
        try t.expectEqualStrings(want, w.buffered());
    }
    fn expectUntil(x: *Try, now: i64, want: i64) !void {
        const r = try bar(t.allocator, &x.s, now);
        defer t.allocator.free(r);
        try t.expectEqual(want, until(&x.s, r, now));
    }
    fn expectBar(x: *Try, now: i64, want: []const u8) !void {
        const r = try bar(t.allocator, &x.s, now);
        defer t.allocator.free(r);
        var b: [600]u8 = undefined;
        var w: std.Io.Writer = .fixed(&b);
        for (r, 0..) |x_, i| try w.print("{s}{s}{s}", .{ if (i > 0) ", " else "", x_.o.entry.title, if (x_.missed) "!" else "" });
        try t.expectEqualStrings(want, w.buffered());
    }
};
/// Saturday, 2 January 2027, at midnight.
const start_ = @as(i64, 20820) * day_s;
fn hour(h: i64) i64 {
    return start_ + h * 3600;
}
const some = [_][2][]const u8{
    .{ "mine/a.ics", "BEGIN:VTODO\nUID:a\nSUMMARY:Milk\nDUE:20270102T180000\nBEGIN:VALARM\nTRIGGER:PT0S\nEND:VALARM\nEND:VTODO" },
    .{ "mine/b.ics", "BEGIN:VTODO\nUID:b\nSUMMARY:Bins\nDUE:20270101T200000\nBEGIN:VALARM\nTRIGGER:PT0S\nEND:VALARM\nEND:VTODO" },
    .{ "mine/c.ics", "BEGIN:VTODO\nUID:c\nSUMMARY:Read\nDTSTART:20261201T210000\nDUE:20261201T210000\nRRULE:FREQ=DAILY\nBEGIN:VALARM\nTRIGGER:PT0S\nEND:VALARM\nEND:VTODO" },
    .{ "work/d.ics", "BEGIN:VEVENT\nUID:d\nSUMMARY:Call\nDTSTART:20270102T113000Z\nDTEND:20270102T120000Z\nBEGIN:VALARM\nTRIGGER:-PT15M\nEND:VALARM\nBEGIN:VALARM\nTRIGGER;VALUE=DATE-TIME:20270101T090000Z\nEND:VALARM\nEND:VEVENT" },
    .{ "work/e.ics", "BEGIN:VEVENT\nUID:e\nSUMMARY:Fair\nDTSTART;VALUE=DATE:20270101\nDTEND;VALUE=DATE:20270104\nEND:VEVENT" },
    .{ "work/f.ics", "BEGIN:VTODO\nUID:f\nSUMMARY:Offer\nDUE;VALUE=DATE:20270102\nEND:VTODO" },
    .{ "work/g.ics", "BEGIN:VTODO\nUID:g\nSUMMARY:Some day\nEND:VTODO" },
};

test "what rings, and when something rings next" {
    var x: Try = undefined;
    try x.init(&some);
    defer x.deinit();
    try x.expectRings(hour(0), hour(24), "Call Today, 11:15, Milk Today, 18:00, Read Today, 21:00");
    // Exactly at its time, and then not again.
    try x.expectRings(hour(17), hour(18), "Milk Today, 18:00");
    try x.expectRings(hour(18), hour(19), "");
    // A week away: what comes each day is told once.
    try x.expectRings(hour(-24 * 7), hour(0), "Call Yesterday, 09:00, Bins Yesterday, 20:00, Read Yesterday, 21:00");
    try t.expectEqual(hour(0) + 11 * 3600 + 900, (try next(t.allocator, &x.s, hour(0))).?);
    try t.expectEqual(hour(18), (try next(t.allocator, &x.s, hour(12))).?);
    try t.expectEqual(hour(21), (try next(t.allocator, &x.s, hour(18))).?);
    try t.expectEqual(hour(45), (try next(t.allocator, &x.s, hour(21))).?);
}

test "under the clock: missed first, then what is left of today, and what is done with it" {
    var x: Try = undefined;
    try x.init(&some);
    defer x.deinit();
    const s = &x.s;
    try x.expectBar(hour(10), "Bins!, Fair, Offer, Call, Milk, Read");
    // While it goes on it is there, and not after.
    try x.expectBar(hour(11) + 2000, "Bins!, Fair, Offer, Call, Milk, Read");
    try x.expectBar(hour(12), "Bins!, Fair, Offer, Milk, Read");
    try x.expectBar(hour(18) + 60, "Bins!, Fair, Offer, Milk, Read");
    try x.expectBar(hour(18) + grace, "Bins!, Milk!, Fair, Offer, Read");
    // And when that is: the call is over, the milk counts as missed, the day ends.
    try x.expectUntil(hour(10), hour(12));
    try x.expectUntil(hour(12), hour(18) + grace);
    try x.expectUntil(hour(22), hour(24));
    const now = hour(18) + grace;
    try hide(s, "b", s.find("b").?.at.?, now);
    try x.expectBar(now, "Milk!, Fair, Offer, Read");
    try later(s, "a", s.find("a").?.at.?, .ten_minutes, now);
    try x.expectBar(now, "Fair, Offer, Milk, Read");
    try x.expectRings(now, hour(19), "Milk Today, 18:20");
    try done(s, "c", hour(21), true, now);
    try x.expectBar(now, "Fair, Offer, Milk");
    // It is tomorrow's then.
    try x.expectBar(hour(30), "Offer!, Milk!, Fair, Read");
    try later(s, "f", s.find("f").?.at.?, .tomorrow, hour(30));
    try t.expect(s.find("f").?.whole());
    try t.expectEqual(hour(48), s.find("f").?.at.?);
    try t.expectError(error.Gone, done(s, "nobody", 0, true, now));
    // One that changed meanwhile isn't ticked off by who saw the old one.
    try t.expectError(error.Gone, done(s, "a", hour(18), true, now));
    // One of a row that comes later today is put away, and doesn't ring.
    try hide(s, "c", hour(45), hour(30));
    try x.expectBar(hour(30), "Milk!, Fair");
    try x.expectRings(hour(30), hour(47), "");
}

test "a new one out of what was said rings when it should" {
    var x: Try = undefined;
    try x.init(&.{});
    defer x.deinit();
    const s = &x.s;
    try t.expectEqual(null, try next(t.allocator, s, hour(0)));
    const said = say.parse("call grandma tomorrow at 5", hour(14));
    const e = try add(s, s.lists.items[0], &said, hour(14));
    try t.expectEqualStrings("call grandma", e.title);
    try t.expectEqual(hour(41), (try next(t.allocator, s, hour(14))).?);
    _ = try add(s, s.lists.items[0], &say.parse("bins every sunday", hour(14)), hour(14));
    try t.expectEqual(hour(33), (try next(t.allocator, s, hour(14))).?);
    _ = try add(s, s.lists.items[0], &say.parse("milk", hour(14)), hour(14));
    try x.expectRings(hour(14), hour(48), "bins Tomorrow, 09:00, call grandma Tomorrow, 17:00");
}

test "who writes down what is over gets no message about it" {
    var x: Try = undefined;
    try x.init(&.{
        .{ "x/a.ics", "BEGIN:VEVENT\nUID:a\nSUMMARY:Dentist\nLAST-MODIFIED:20270102T120000Z\nDTSTART:20270101T100000\nDTEND:20270101T110000\nBEGIN:VALARM\nTRIGGER:-PT15M\nEND:VALARM\nEND:VEVENT" },
        .{ "x/b.ics", "BEGIN:VEVENT\nUID:b\nSUMMARY:Lunch\nLAST-MODIFIED:20270102T120000Z\nDTSTART:20270102T121500\nDTEND:20270102T130000\nBEGIN:VALARM\nTRIGGER:-PT15M\nEND:VALARM\nEND:VEVENT" },
    });
    defer x.deinit();
    const noon = @as(i64, 20820) * day_s + 12 * 3600;
    const all = try rings(t.allocator, &x.s, noon - 7 * day_s, noon);
    defer t.allocator.free(all);
    try t.expectEqual(1, all.len);
    try t.expectEqualStrings("Lunch", all[0].o.entry.title);
}
