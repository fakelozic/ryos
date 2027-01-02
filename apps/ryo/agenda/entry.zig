//! What a file says of an entry or a reminder: when it comes, how often, what of it is done. And each change to one,
//! written so that every other calendar program understands it.
//!
//! An entry only points into the tree it was read from (ics.zig). Who changes it changes the tree, and reads it again:
//! so what is shown is always what is kept.

const std = @import("std");
const shared = @import("shared");
const ics = @import("ics.zig");
const repeat = @import("repeat.zig");
const times = @import("times.zig");
const civil = shared.civil;
const Zone = shared.zone.Zone;
const Part = ics.Part;
const Rule = repeat.Rule;
const Where = times.Where;
const Places = times.Places;
const Allocator = std.mem.Allocator;
const same = std.ascii.eqlIgnoreCase;
const day_s = civil.day_s;

pub const Kind = enum { event, todo };

/// When to tell of it.
pub const Bell = union(enum) {
    /// Seconds after it begins, or is due. Before that: less than 0.
    from: i64,
    /// A moment.
    at: i64,
};

pub const Entry = struct {
    /// Where it is kept, if it is.
    file: ?*@import("store.zig").File = null,
    kind: Kind,
    calendar: *Part,
    part: *Part,
    uid: []const u8,
    title: []const u8,
    place: []const u8,
    notes: []const u8,
    /// Whose clock `at` is read on.
    where: Where = .here,
    /// When it begins the first time. A reminder without a day has none.
    at: ?i64 = null,
    /// How long it lasts, in seconds. A reminder: from its beginning until it is due, most often nothing.
    long: i64 = 0,
    rule: ?Rule = null,
    /// It comes again in a way we don't understand: shown once, and never written over.
    strange: bool = false,
    /// Times that fall out, and times that come besides the rule.
    gone: []const i64 = &.{},
    also: []const i64 = &.{},
    /// Of a row: which one this is instead of.
    of: ?i64 = null,
    /// Those of the row that differ from it.
    changed: []Entry = &.{},
    done: bool = false,
    /// The moment it was done.
    done_at: ?i64 = null,
    /// It was called off.
    off: bool = false,
    bells: []const Bell = &.{},
    /// Until this moment every bell of it was heard.
    heard: ?i64 = null,
    /// The moment it was last changed.
    touched: ?i64 = null,

    pub fn repeats(e: *const Entry) bool {
        return e.rule != null or e.also.len > 0;
    }
    /// It lasts whole days.
    pub fn whole(e: *const Entry) bool {
        return e.where == .day;
    }
    fn changedAt(e: *const Entry, at: i64) ?*const Entry {
        for (e.changed) |*c| if (c.of.? == at) return c;
        return null;
    }
};

/// One time it comes.
pub const Occurrence = struct {
    /// Whose words count: the whole row's, or the one that was changed alone.
    entry: *const Entry,
    row: *const Entry,
    /// Which of the row: its time there, as the rule gives it.
    at: i64,
    /// As the clock here shows it. A reminder begins and ends when it is due. A whole day ends where the next begins.
    start: i64,
    end: i64,

    pub fn whole(o: *const Occurrence) bool {
        return o.entry.whole();
    }
    pub fn done(o: *const Occurrence) bool {
        return o.entry.done;
    }
    /// The moment it starts.
    pub fn moment(o: *const Occurrence, home: *const Zone) i64 {
        return home.instant(o.start).t;
    }
    pub fn before(_: void, a: Occurrence, b: Occurrence) bool {
        if (a.start != b.start) return a.start < b.start;
        if (a.whole() != b.whole()) return a.whole();
        if (a.end != b.end) return a.end > b.end;
        return std.mem.lessThan(u8, a.entry.title, b.entry.title);
    }
};

// ── reading ──────────────────────────────────────────────────────────────────────────────────

/// The entries of a whole file. They and their lists lie in `a`, with the tree.
pub fn read(a: Allocator, places: *Places, root: *const Part) Allocator.Error![]*Entry {
    var all: std.ArrayList(*Entry) = .empty;
    for (root.parts.items) |cal| {
        if (!cal.is("VCALENDAR")) continue;
        const from = all.items.len;
        for (cal.parts.items) |p| {
            if (!p.is("VEVENT") and !p.is("VTODO")) continue;
            const e = try a.create(Entry);
            e.* = try one(a, places, cal, p);
            try all.append(a, e);
        }
        // Those that were changed alone go to their row. Without one they stand for themselves.
        var i = from;
        while (i < all.items.len) {
            const e = all.items[i];
            const row = if (e.of == null) null else for (all.items[from..]) |x| {
                if (x != e and x.of == null and x.kind == e.kind and std.mem.eql(u8, x.uid, e.uid)) break x;
            } else null;
            if (row) |r| {
                // Its time may be written for another clock than the row's.
                const line = e.part.line("RECURRENCE-ID").?;
                e.of = (timeOf(places, cal, line, line.value) orelse Time{ .at = e.of.?, .where = e.where }).on(r.where, places.home);
                const more = try a.alloc(Entry, r.changed.len + 1);
                @memcpy(more[0..r.changed.len], r.changed);
                more[r.changed.len] = e.*;
                r.changed = more;
                _ = all.orderedRemove(i);
            } else {
                e.of = null;
                i += 1;
            }
        }
    }
    return all.items;
}

const Time = struct {
    at: i64,
    where: Where,
    /// The same as another clock shows it.
    fn on(t_: Time, where: Where, home: *const Zone) i64 {
        if (where == .day) return @divFloor(t_.where.shown(t_.at, home), day_s) * day_s;
        if (std.meta.activeTag(where) == std.meta.activeTag(t_.where) and (where != .zone or where.zone == t_.where.zone)) return t_.at;
        return where.local(t_.where.moment(t_.at, home), home);
    }
};
fn timeOf(places: *Places, cal: *const Part, line: *const ics.Line, v_: []const u8) ?Time {
    const v = std.mem.trim(u8, v_, " ");
    const at = @as(i64, times.dayIn(v) orelse return null) * day_s;
    if (v.len == 8) return .{ .at = at, .where = .day };
    const there = at + (times.secondIn(v) orelse return null);
    if (v[v.len - 1] == 'Z' or v[v.len - 1] == 'z') return .{ .at = there, .where = .utc };
    return .{ .at = there, .where = if (line.param("TZID")) |n| places.where(n, cal) else .here };
}
fn timeIn(places: *Places, cal: *const Part, p: *const Part, name: []const u8) ?Time {
    const l = p.line(name) orelse return null;
    return timeOf(places, cal, l, l.value);
}

/// More than this nobody does, and adding stays far from the end of the numbers.
const longest = 4000 * day_s;

fn one(a: Allocator, places: *Places, cal: *Part, p: *Part) Allocator.Error!Entry {
    const kind: Kind = if (p.is("VTODO")) .todo else .event;
    var e: Entry = .{
        .kind = kind,
        .calendar = cal,
        .part = p,
        .uid = p.value("UID") orelse "",
        .title = std.mem.trim(u8, try p.text(a, "SUMMARY"), " \r\n\t"),
        .place = try p.text(a, "LOCATION"),
        .notes = try p.text(a, "DESCRIPTION"),
    };
    const begins = timeIn(places, cal, p, "DTSTART");
    const ends = timeIn(places, cal, p, if (kind == .todo) "DUE" else "DTEND");
    // An event without a beginning is none. A reminder may only say when it is due.
    if (begins orelse if (kind == .todo) ends else null) |s| {
        e.at = s.at;
        e.where = s.where;
        if (begins != null and ends != null) {
            const home = places.home;
            e.long = if (s.where == .day) ends.?.on(.day, home) - s.at else ends.?.where.moment(ends.?.at, home) - s.where.moment(s.at, home);
        } else if (p.value("DURATION")) |d| if (begins != null) {
            e.long = times.span(d) orelse 0;
        };
        e.long = std.math.clamp(e.long, 0, longest);
        if (kind == .event and s.where == .day) e.long = @max(day_s, @divFloor(e.long, day_s) * day_s);
    }
    if (p.value("RRULE")) |r| {
        e.rule = .parse(r);
        e.strange = e.rule == null;
    }
    e.gone = try timesOf(a, places, cal, p, "EXDATE", e.where);
    e.also = try timesOf(a, places, cal, p, "RDATE", e.where);
    if (timeIn(places, cal, p, "RECURRENCE-ID")) |t_| e.of = t_.at;
    const status = p.value("STATUS") orelse "";
    e.off = same(status, "CANCELLED");
    if (timeIn(places, cal, p, "COMPLETED")) |t_| e.done_at = t_.where.moment(t_.at, places.home);
    e.done = kind == .todo and (same(status, "COMPLETED") or e.done_at != null or std.mem.eql(u8, p.value("PERCENT-COMPLETE") orelse "", "100"));
    if (!e.done) e.done_at = null;
    if (timeIn(places, cal, p, "LAST-MODIFIED")) |t_| e.touched = t_.where.moment(t_.at, places.home);
    var bells: std.ArrayList(Bell) = .empty;
    for (p.parts.items) |x| {
        if (!x.is("VALARM")) continue;
        if (timeIn(places, cal, x, "ACKNOWLEDGED")) |h| e.heard = @max(e.heard orelse std.math.minInt(i64), h.where.moment(h.at, places.home));
        // A mail is sent by who keeps the calendar.
        if (same(x.value("ACTION") orelse "", "EMAIL")) continue;
        const l = x.line("TRIGGER") orelse continue;
        if (times.span(l.value)) |s| {
            const of_end = same(l.param("RELATED") orelse "START", "END");
            // A reminder's time is when it is due, an event's when it begins.
            const from = s + if (kind == .todo) (if (of_end) 0 else -e.long) else if (of_end) e.long else 0;
            try bells.append(a, .{ .from = std.math.clamp(from, -longest, longest) });
        } else if (timeOf(places, cal, l, l.value)) |t_| try bells.append(a, .{ .at = t_.where.moment(t_.at, places.home) });
    }
    e.bells = bells.items;
    return e;
}
fn timesOf(a: Allocator, places: *Places, cal: *const Part, p: *const Part, name: []const u8, where: Where) Allocator.Error![]const i64 {
    var out: std.ArrayList(i64) = .empty;
    for (p.lines.items) |*l| if (same(l.name, name)) {
        var it = std.mem.splitScalar(u8, l.value, ',');
        while (it.next()) |v| {
            // A span of time: where it begins is enough.
            const begin = std.mem.cutScalar(u8, v, '/');
            if (timeOf(places, cal, l, if (begin) |b| b[0] else v)) |t_| try out.append(a, t_.on(where, places.home));
        }
    };
    return out.items;
}

// ── when it comes ────────────────────────────────────────────────────────────────────────────

/// Each time the rule and the single times give, in order, those that fell out included.
const Times = struct {
    e: *const Entry,
    home: *const Zone,
    walk: ?repeat.Walk,
    /// Of what comes besides the rule, or the only one: what was given last.
    last: i64 = std.math.minInt(i64),
    ahead: ?i64 = null,
    began: bool = false,

    fn init(e: *const Entry, home: *const Zone, from: i32) Times {
        return .{ .e = e, .home = home, .walk = if (e.rule) |*r| r.walk(civil.dayOf(e.at.?), from) else null };
    }
    fn byRule(x: *Times) ?i64 {
        const e = x.e;
        const w = &(x.walk orelse {
            if (x.began) return null;
            x.began = true;
            return e.at.?;
        });
        const day = w.next() orelse return null;
        const at = @as(i64, day) * day_s + civil.secondOf(e.at.?);
        if (e.rule.?.until) |u| {
            const over = switch (u.how) {
                .day => day > civil.dayOf(u.at),
                .there => at > u.at,
                .utc => e.where.moment(at, x.home) > u.at,
            };
            if (over) return null;
        }
        return at;
    }
    fn next(x: *Times) ?i64 {
        if (x.ahead == null) x.ahead = x.byRule();
        var best = x.ahead;
        for (x.e.also) |a| if (a > x.last and (best == null or a < best.?)) {
            best = a;
        };
        const it = best orelse return null;
        if (x.ahead != null and x.ahead.? == it) x.ahead = null;
        x.last = it;
        return it;
    }
};

fn occurrence(row: *const Entry, e: *const Entry, at: i64, home: *const Zone) ?Occurrence {
    const begins = if (e == row) at else e.at orelse at;
    if (e.where == .day) {
        const from = begins + if (e.kind == .todo) e.long else 0;
        return .{ .entry = e, .row = row, .at = at, .start = from, .end = from + if (e.kind == .todo) day_s else e.long };
    }
    const moment = e.where.moment(begins, home);
    const start = home.local(moment + if (e.kind == .todo) e.long else 0);
    return .{ .entry = e, .row = row, .at = at, .start = start, .end = if (e.kind == .todo) start else home.local(moment + e.long) };
}

/// One of a row that was changed alone, such as one that is done, or `row` itself. It has no times when it has no day.
pub fn ofRow(row: *const Entry, e: *const Entry, home: *const Zone) Occurrence {
    const none: Occurrence = .{ .entry = e, .row = row, .at = 0, .start = 0, .end = 0 };
    return occurrence(row, e, e.of orelse e.at orelse return none, home) orelse none;
}

/// Every time it comes that touches `from` … `to`, as the clock here shows them. They aren't in order.
pub fn between(gpa: Allocator, e: *const Entry, home: *const Zone, from: i64, to: i64, out: *std.ArrayList(Occurrence)) Allocator.Error!void {
    if (e.at == null or e.off) return;
    const touches = struct {
        fn f(o: *const Occurrence, a: i64, b: i64) bool {
            return o.start < b and (o.end > a or o.start >= a);
        }
    }.f;
    // A clock elsewhere is up to a day ahead or behind.
    const first = civil.dayOf(from) - @as(i32, @intCast(@divFloor(e.long, day_s))) - 2;
    const last = to + 2 * day_s;
    var it: Times = .init(e, home, first);
    while (it.next()) |at| {
        if (at > last) break;
        if (std.mem.findScalar(i64, e.gone, at) != null or e.changedAt(at) != null) continue;
        const o = occurrence(e, e, at, home) orelse continue;
        if (touches(&o, from, to)) try out.append(gpa, o);
    }
    for (e.changed) |*c| {
        if (c.off) continue;
        const o = occurrence(e, c, c.of.?, home) orelse continue;
        if (touches(&o, from, to)) try out.append(gpa, o);
    }
}

/// The one of a reminder that counts at `now`: the last that came by the end of today, and when that is done the next one.
/// Of a daily one missed for a week there is one to do, not seven. Null: it has no day, or nothing is left of it.
pub fn current(e: *const Entry, home: *const Zone, now: i64) ?Occurrence {
    const first = e.at orelse return null;
    if (e.off) return null;
    if (!e.repeats()) return if (e.done) null else occurrence(e, e, first, home);
    const end = (@divFloor(now, day_s) + 1) * day_s;
    var it: Times = .init(e, home, civil.dayOf(end) - 2 - 800 - @as(i32, @intCast(@divFloor(e.long, day_s))));
    var last: ?Occurrence = null;
    while (it.next()) |at| {
        if (std.mem.findScalar(i64, e.gone, at) != null) continue;
        const o = occurrence(e, e.changedAt(at) orelse e, at, home) orelse continue;
        if (o.entry.off) continue;
        // By when it would come on its own: put off until tomorrow it is still today's.
        if (occurrence(e, e, at, home).?.start < end) {
            last = o;
            continue;
        }
        if (last) |l| if (!l.done()) return l;
        if (!o.done()) return o;
        last = null;
    }
    return if (last) |l| if (l.done()) null else l else null;
}

// ── changing ─────────────────────────────────────────────────────────────────────────────────

/// When something is, as somebody chose it here.
pub const When = struct {
    /// As the clock here shows it.
    start: i64,
    end: i64,
    whole: bool,
};
/// The place's name and clocks, for what has to stay at its hour wherever it is looked at. Null: the clock that is looked at.
pub const Fixed = struct { name: []const u8, zone: *const Zone };

/// Words that say which version this is. `now` is a moment. After each change.
pub fn touch(a: Allocator, p: *Part, now: i64) Allocator.Error!void {
    const stamp = try a.print("{f}Z", .{times.Moment{ .at = now }});
    try p.set(a, "DTSTAMP", "", stamp);
    try p.set(a, "LAST-MODIFIED", "", stamp);
    if (p.value("CREATED") == null) try p.set(a, "CREATED", "", stamp);
    const was = std.fmt.parseInt(u32, p.value("SEQUENCE") orelse "", 10) catch {
        if (p.value("SEQUENCE") == null) try p.set(a, "SEQUENCE", "", "0");
        return;
    };
    try p.set(a, "SEQUENCE", "", try a.print("{d}", .{was +| 1}));
}

/// A tree with one empty entry in it.
pub fn make(a: Allocator, kind: Kind, uid: []const u8) Allocator.Error!struct { root: *Part, part: *Part } {
    const root = try a.create(Part);
    root.* = .{};
    const cal = try root.add(a, "VCALENDAR");
    try cal.set(a, "VERSION", "", "2.0");
    try cal.set(a, "PRODID", "", "-//RyOS//Calendar//EN");
    const p = try cal.add(a, if (kind == .todo) "VTODO" else "VEVENT");
    try p.set(a, "UID", "", uid);
    return .{ .root = root, .part = p };
}

fn putTime(a: Allocator, p: *Part, name: []const u8, at: i64, whole: bool, fixed: ?Fixed) Allocator.Error!void {
    if (whole) return p.set(a, name, ";VALUE=DATE", (try a.print("{f}", .{times.Moment{ .at = at }}))[0..8]);
    const v = try a.print("{f}", .{times.Moment{ .at = at }});
    if (fixed) |x| return p.set(a, name, try a.print(";TZID={s}", .{x.name}), v);
    try p.set(a, name, "", v);
}
/// Null: no day at all, for a reminder.
pub fn setWhen(a: Allocator, cal: *Part, p: *Part, kind: Kind, when: ?When, fixed: ?Fixed) Allocator.Error!void {
    p.drop("DURATION");
    const end_name = if (kind == .todo) "DUE" else "DTEND";
    const w = when orelse {
        for ([_][]const u8{ "DTSTART", end_name, "RRULE", "EXDATE", "RDATE" }) |n| p.drop(n);
        return;
    };
    const f = if (w.whole) null else fixed;
    if (f) |x| try times.describe(a, cal, x.name, x.zone, civil.fromDays(civil.dayOf(w.start)).year);
    try putTime(a, p, "DTSTART", w.start, w.whole, f);
    try putTime(a, p, end_name, if (kind == .todo) w.start else w.end, w.whole, f);
}
pub fn setRule(a: Allocator, p: *Part, rule: ?Rule) Allocator.Error!void {
    const r = rule orelse {
        for ([_][]const u8{ "RRULE", "EXDATE", "RDATE" }) |n| p.drop(n);
        return;
    };
    var w: std.Io.Writer.Allocating = .init(a);
    r.write(&w.writer) catch return error.OutOfMemory;
    try p.set(a, "RRULE", "", w.written());
}
/// One bell, so many seconds after it begins, or none.
pub fn setBell(a: Allocator, p: *Part, from: ?i64, title: []const u8) Allocator.Error!void {
    var i = p.parts.items.len;
    while (i > 0) {
        i -= 1;
        if (p.parts.items[i].is("VALARM") and !same(p.parts.items[i].value("ACTION") orelse "", "EMAIL")) _ = p.parts.orderedRemove(i);
    }
    const s = from orelse return;
    const bell = try p.add(a, "VALARM");
    try bell.set(a, "ACTION", "", "DISPLAY");
    try bell.setText(a, "DESCRIPTION", if (title.len > 0) title else "Reminder");
    var w: std.Io.Writer.Allocating = .init(a);
    times.writeSpan(&w.writer, s) catch return error.OutOfMemory;
    try bell.set(a, "TRIGGER", "", w.written());
}
/// Nobody has to be told any more of what rang until `now`.
pub fn setHeard(a: Allocator, p: *Part, now: i64) Allocator.Error!void {
    const stamp = try a.print("{f}Z", .{times.Moment{ .at = now }});
    var any = false;
    for (p.parts.items) |x| if (x.is("VALARM")) {
        any = true;
        try x.set(a, "ACKNOWLEDGED", "", stamp);
    };
    if (any) return;
    try setBell(a, p, 0, "");
    try p.parts.items[p.parts.items.len - 1].set(a, "ACKNOWLEDGED", "", stamp);
}

/// The part that says what is so of this one only. It is made from the row's when there is none.
pub fn alone(a: Allocator, row: *const Entry, at: i64, home: *const Zone) Allocator.Error!*Part {
    if (!row.repeats()) return row.part;
    if (row.changedAt(at)) |c| return c.part;
    const p = try row.part.copy(a);
    for ([_][]const u8{ "RRULE", "EXDATE", "RDATE", "DURATION" }) |n| p.drop(n);
    try row.calendar.parts.append(a, p);
    const begin = row.part.line("DTSTART") orelse row.part.line("DUE").?;
    const utc = row.where == .utc;
    const stamp = try a.print("{f}{s}", .{ times.Moment{ .at = at }, if (utc) "Z" else "" });
    const v = if (row.whole()) stamp[0..8] else stamp;
    try p.set(a, "RECURRENCE-ID", begin.more, v);
    try p.set(a, "DTSTART", begin.more, v);
    // By its own clock, whether it stands still or jumps between the two.
    const end = if (row.whole()) at + row.long else row.where.local(row.where.moment(at, home) + row.long, home);
    const last = try a.print("{f}{s}", .{ times.Moment{ .at = end }, if (utc) "Z" else "" });
    try p.set(a, if (row.kind == .todo) "DUE" else "DTEND", begin.more, if (row.whole()) last[0..8] else last);
    return p;
}

/// So many done ones of a row are kept, and no longer than that.
const kept_done = 60;
const kept_days = 90;

pub fn setDone(a: Allocator, row: *const Entry, at: i64, on: bool, now: i64, home: *const Zone) Allocator.Error!void {
    const p = try alone(a, row, at, home);
    if (on) {
        try p.set(a, "STATUS", "", "COMPLETED");
        try p.set(a, "PERCENT-COMPLETE", "", "100");
        try p.set(a, "COMPLETED", "", try a.print("{f}Z", .{times.Moment{ .at = now }}));
    } else {
        p.set(a, "STATUS", "", "NEEDS-ACTION") catch return error.OutOfMemory;
        p.drop("PERCENT-COMPLETE");
        p.drop("COMPLETED");
    }
    try touch(a, p, now);
    if (on) try tidy(a, row, now, home);
}
/// A daily reminder would leave a few lines every day for good. The oldest go, and the row begins after them.
fn tidy(a: Allocator, row: *const Entry, now: i64, home: *const Zone) Allocator.Error!void {
    const r = row.rule orelse return;
    if (r.count != null or row.also.len > 0 or row.changed.len < kept_done) return;
    const old = now - kept_days * day_s;
    var first: i64 = std.math.maxInt(i64);
    for (row.changed) |*c| if (!c.done or row.where.moment(c.of.?, home) >= old) {
        first = @min(first, c.of.?);
    };
    if (first == std.math.maxInt(i64) or first <= row.at.?) return;
    for (row.changed) |*c| if (c.of.? < first) row.calendar.dropPart(c.part);
    const begin = row.part.line("DTSTART");
    const due = row.part.line("DUE");
    const utc: []const u8 = if (row.where == .utc) "Z" else "";
    for ([_]?*ics.Line{ begin, due }, [_]i64{ first, if (begin == null) first else first + row.long }) |line, to| if (line) |l| {
        const v = try a.print("{f}{s}", .{ times.Moment{ .at = to }, utc });
        l.value = if (row.whole()) v[0..8] else v;
    };
}

/// Only this one goes.
pub fn dropOne(a: Allocator, row: *const Entry, at: i64, now: i64) Allocator.Error!void {
    if (row.changedAt(at)) |c| row.calendar.dropPart(c.part);
    const begin = row.part.line("DTSTART") orelse row.part.line("DUE").?;
    const v = try a.print("{f}{s}", .{ times.Moment{ .at = at }, if (row.where == .utc) "Z" else "" });
    try row.part.lines.append(a, .{ .name = "EXDATE", .more = begin.more, .value = if (row.whole()) v[0..8] else v });
    try touch(a, row.part, now);
}
/// This one and all after it go. False: nothing is left then, so the whole file can go.
pub fn endBefore(a: Allocator, row: *const Entry, at: i64, now: i64, home: *const Zone) Allocator.Error!bool {
    if (at <= row.at.? or row.rule == null) return false;
    var r = row.rule.?;
    r.count = null;
    r.until = if (row.whole()) .{ .at = at - day_s, .how = .day } else .{ .at = row.where.moment(at, home) - 1, .how = .utc };
    // A row on the clock that is looked at ends by that clock too.
    if (row.where == .here) r.until = .{ .at = at - 1, .how = .there };
    for (row.changed) |*c| if (c.of.? >= at) row.calendar.dropPart(c.part);
    try setRule(a, row.part, r);
    try touch(a, row.part, now);
    return true;
}
/// The row got another time or another rule: what was said of single ones of it doesn't fit any more.
pub fn forgetSingles(row: *const Entry) void {
    for (row.changed) |*c| row.calendar.dropPart(c.part);
    row.part.drop("EXDATE");
    row.part.drop("RDATE");
}

const t = std.testing;

/// A file, its entries, and the place it is looked at from.
const Try = struct {
    arena: std.heap.ArenaAllocator,
    home: Zone,
    places: Places,
    root: *Part,
    all: []*Entry,

    fn init(x: *Try, body: []const u8, place: []const u8) !void {
        x.arena = .init(t.allocator);
        const a = x.arena.allocator();
        x.home = try Zone.named(t.allocator, place);
        x.places = .{ .gpa = t.allocator, .home = &x.home, .name = place };
        x.root = try ics.parse(a, try std.mem.concat(a, u8, &.{ "BEGIN:VCALENDAR\n", body, "\nEND:VCALENDAR\n" }));
        x.all = try read(a, &x.places, x.root);
    }
    fn deinit(x: *Try) void {
        x.places.deinit();
        x.home.deinit(t.allocator);
        x.arena.deinit();
    }
    /// What is there after it was written and read.
    fn again(x: *Try) !void {
        const a = x.arena.allocator();
        var w: std.Io.Writer.Allocating = .init(a);
        try ics.write(&w.writer, x.root);
        x.root = try ics.parse(a, w.written());
        x.all = try read(a, &x.places, x.root);
    }
    /// "2 Jan 18:00" for each time in those days, in order.
    fn expect(x: *Try, from: [3]i32, to: [3]i32, want: []const u8) !void {
        var out: std.ArrayList(Occurrence) = .empty;
        defer out.deinit(t.allocator);
        for (x.all) |e| try between(t.allocator, e, &x.home, dayAt(from), dayAt(to), &out);
        std.mem.sort(Occurrence, out.items, {}, Occurrence.before);
        var w: std.Io.Writer.Allocating = .init(x.arena.allocator());
        for (out.items, 0..) |*o, i| {
            if (i > 0) try w.writer.writeAll(", ");
            try say(&w.writer, o);
        }
        try t.expectEqualStrings(want, w.written());
    }
};
fn say(w: *std.Io.Writer, o: *const Occurrence) !void {
    var b: [40]u8 = undefined;
    try w.print("{s} {s}", .{ o.entry.title, shared.when.short(civil.dayOf(o.start), &b) });
    if (!o.whole()) try w.print(" {s}", .{shared.when.clock(civil.secondOf(o.start), false, &b)});
}
fn dayAt(d: [3]i32) i64 {
    return @as(i64, civil.toDays(.{ .year = d[0], .month = @intCast(d[1]), .day = @intCast(d[2]) })) * day_s;
}
fn at_(d: [3]i32, h: i64, m: i64) i64 {
    return dayAt(d) + h * 3600 + m * 60;
}

test "single ones, whole days, and what is written for another place's clock" {
    var x: Try = undefined;
    try x.init(
        \\BEGIN:VEVENT
        \\UID:1
        \\SUMMARY:Call
        \\DTSTART;TZID=America/New_York:20270102T090000
        \\DURATION:PT1H
        \\END:VEVENT
        \\BEGIN:VEVENT
        \\UID:2
        \\SUMMARY:Skiing
        \\DTSTART;VALUE=DATE:20270123
        \\DTEND;VALUE=DATE:20270125
        \\END:VEVENT
        \\BEGIN:VEVENT
        \\UID:3
        \\SUMMARY:Called off
        \\STATUS:CANCELLED
        \\DTSTART:20270102T100000
        \\END:VEVENT
        \\BEGIN:VEVENT
        \\UID:4
        \\SUMMARY:Utc
        \\DTSTART:20270102T233000Z
        \\DTEND:20270103T003000Z
        \\END:VEVENT
    , "Europe/Vienna");
    defer x.deinit();
    try x.expect(.{ 2027, 1, 1 }, .{ 2027, 2, 1 }, "Call 2 Jan 15:00, Utc 3 Jan 00:30, Skiing 23 Jan");
    // Its second day alone finds it too, and the day after doesn't.
    try x.expect(.{ 2027, 1, 24 }, .{ 2027, 1, 25 }, "Skiing 23 Jan");
    try x.expect(.{ 2027, 1, 25 }, .{ 2027, 1, 26 }, "");
}

test "a row keeps its hour through summer time, also one that belongs to another place" {
    var x: Try = undefined;
    try x.init(
        \\BEGIN:VEVENT
        \\UID:1
        \\SUMMARY:Here
        \\DTSTART;TZID=Europe/Vienna:20270320T090000
        \\DTEND;TZID=Europe/Vienna:20270320T100000
        \\RRULE:FREQ=WEEKLY;UNTIL=20270403T070000Z
        \\END:VEVENT
        \\BEGIN:VEVENT
        \\UID:2
        \\SUMMARY:There
        \\DTSTART;TZID=America/New_York:20270310T080000
        \\DTEND;TZID=America/New_York:20270310T083000
        \\RRULE:FREQ=WEEKLY;COUNT=4
        \\END:VEVENT
    , "Europe/Vienna");
    defer x.deinit();
    // New York changes its clocks two weeks before Vienna does.
    try x.expect(.{ 2027, 3, 1 }, .{ 2027, 5, 1 }, "There 10 Mar 14:00, There 17 Mar 13:00, Here 20 Mar 09:00, There 24 Mar 13:00, Here 27 Mar 09:00, There 31 Mar 14:00, Here 3 Apr 09:00");
}

test "of a row one fell out, one was moved, one was called off and one comes besides" {
    var x: Try = undefined;
    try x.init(
        \\BEGIN:VEVENT
        \\UID:1
        \\SUMMARY:Gym
        \\DTSTART;TZID=Europe/Vienna:20270104T180000
        \\DTEND;TZID=Europe/Vienna:20270104T190000
        \\RRULE:FREQ=DAILY;COUNT=6
        \\EXDATE;TZID=Europe/Vienna:20270105T180000
        \\RDATE;TZID=Europe/Vienna:20270120T070000
        \\END:VEVENT
        \\BEGIN:VEVENT
        \\UID:1
        \\SUMMARY:Gym late
        \\RECURRENCE-ID:20270106T170000Z
        \\DTSTART;TZID=Europe/Vienna:20270115T203000
        \\DTEND;TZID=Europe/Vienna:20270115T210000
        \\END:VEVENT
        \\BEGIN:VEVENT
        \\UID:1
        \\RECURRENCE-ID;TZID=Europe/Vienna:20270107T180000
        \\STATUS:CANCELLED
        \\DTSTART;TZID=Europe/Vienna:20270107T180000
        \\END:VEVENT
    , "Europe/Vienna");
    defer x.deinit();
    try x.expect(.{ 2027, 1, 1 }, .{ 2027, 2, 1 }, "Gym 4 Jan 18:00, Gym 8 Jan 18:00, Gym 9 Jan 18:00, Gym late 15 Jan 20:30, Gym 20 Jan 07:00");
    const a = x.arena.allocator();
    try dropOne(a, x.all[0], at_(.{ 2027, 1, 8 }, 18, 0), 0);
    try x.again();
    try x.expect(.{ 2027, 1, 1 }, .{ 2027, 1, 14 }, "Gym 4 Jan 18:00, Gym 9 Jan 18:00");
    try t.expect(try endBefore(a, x.all[0], at_(.{ 2027, 1, 9 }, 18, 0), 0, &x.home));
    try x.again();
    try x.expect(.{ 2027, 1, 1 }, .{ 2027, 1, 14 }, "Gym 4 Jan 18:00");
    try t.expect(!try endBefore(a, x.all[0], at_(.{ 2027, 1, 4 }, 18, 0), 0, &x.home));
}

const daily =
    \\BEGIN:VTODO
    \\UID:1
    \\SUMMARY:Read
    \\DTSTART:20261201T210000
    \\DUE:20261201T210000
    \\RRULE:FREQ=DAILY
    \\END:VTODO
;

test "of a reminder that comes each day one counts: today's, and once that is done tomorrow's" {
    var x: Try = undefined;
    try x.init(daily, "Europe/Vienna");
    defer x.deinit();
    const a = x.arena.allocator();
    const now = at_(.{ 2027, 1, 2 }, 10, 0);
    const today = current(x.all[0], &x.home, now).?;
    try t.expectEqual(at_(.{ 2027, 1, 2 }, 21, 0), today.start);
    try setDone(a, x.all[0], today.at, true, x.home.instant(now).t, &x.home);
    try x.again();
    try t.expectEqual(1, x.all[0].changed.len);
    try t.expectEqual(x.home.instant(now).t, x.all[0].changed[0].done_at.?);
    const next = current(x.all[0], &x.home, now).?;
    try t.expectEqual(at_(.{ 2027, 1, 3 }, 21, 0), next.start);
    // Not done after all.
    try setDone(a, x.all[0], today.at, false, 0, &x.home);
    try x.again();
    try t.expectEqual(today.start, current(x.all[0], &x.home, now).?.start);
    // Put off until tomorrow morning it is that one, and the one missed yesterday doesn't come back.
    const p = try alone(a, x.all[0], today.at, &x.home);
    try setWhen(a, x.all[0].calendar, p, .todo, .{ .start = at_(.{ 2027, 1, 3 }, 9, 0), .end = 0, .whole = false }, null);
    try x.again();
    try t.expectEqual(at_(.{ 2027, 1, 3 }, 9, 0), current(x.all[0], &x.home, now).?.start);
    try x.expect(.{ 2027, 1, 2 }, .{ 2027, 1, 4 }, "Read 3 Jan 09:00, Read 3 Jan 21:00");
}

test "what was done long ago of a daily reminder doesn't fill its file" {
    var x: Try = undefined;
    try x.init(daily, "Europe/Vienna");
    defer x.deinit();
    for (0..200) |i| {
        const now = at_(.{ 2026, 12, 1 }, 21, 30) + @as(i64, @intCast(i)) * day_s;
        const o = current(x.all[0], &x.home, now).?;
        try t.expectEqual(now - 1800, o.start);
        try setDone(x.arena.allocator(), x.all[0], o.at, true, x.home.instant(now).t, &x.home);
        if (i % 20 == 19) try x.again() else x.all = try read(x.arena.allocator(), &x.places, x.root);
    }
    try t.expect(x.all[0].changed.len <= kept_days + 1);
    // It goes on as if nothing had happened.
    try x.expect(.{ 2027, 6, 18 }, .{ 2027, 6, 21 }, "Read 18 Jun 21:00, Read 19 Jun 21:00, Read 20 Jun 21:00");
}

test "one that is made here is read again as it was meant, in another place too" {
    var x: Try = undefined;
    try x.init("", "Europe/Vienna");
    defer x.deinit();
    const a = x.arena.allocator();
    const made = try make(a, .event, "abc");
    try made.part.setText(a, "SUMMARY", "Workshop, second part");
    const cal = made.root.parts.items[0];
    try setWhen(a, cal, made.part, .event, .{ .start = at_(.{ 2027, 7, 6 }, 10, 0), .end = at_(.{ 2027, 7, 6 }, 12, 0), .whole = false }, .{ .name = "Europe/Vienna", .zone = &x.home });
    try setBell(a, made.part, -900, "Workshop");
    try touch(a, made.part, 1);
    x.root = made.root;
    try x.again();
    const e = x.all[0];
    try t.expectEqualStrings("Workshop, second part", e.title);
    try t.expectEqual(2 * 3600, e.long);
    try t.expectEqual(-900, e.bells[0].from);
    try t.expectEqualStrings("0", e.part.value("SEQUENCE").?);
    var away = try Zone.named(t.allocator, "Asia/Kolkata");
    defer away.deinit(t.allocator);
    try t.expectEqual(at_(.{ 2027, 7, 6 }, 13, 30), occurrence(e, e, e.at.?, &away).?.start);
    // Heard: nothing more to tell.
    try setHeard(a, e.part, 500);
    try x.again();
    try t.expectEqual(500, x.all[0].heard.?);
    // A whole day, and no longer.
    try setWhen(a, x.all[0].calendar, x.all[0].part, .event, .{ .start = dayAt(.{ 2027, 7, 6 }), .end = dayAt(.{ 2027, 7, 7 }), .whole = true }, null);
    try x.again();
    try t.expect(x.all[0].whole() and x.all[0].long == day_s);
}

test "a reminder from elsewhere: only due, due after it begins, done in three ways, without a day" {
    var x: Try = undefined;
    try x.init(
        \\BEGIN:VTODO
        \\UID:1
        \\SUMMARY:Only due
        \\DUE;VALUE=DATE:20270105
        \\RRULE:FREQ=WEEKLY
        \\BEGIN:VALARM
        \\TRIGGER:PT9H
        \\END:VALARM
        \\END:VTODO
        \\BEGIN:VTODO
        \\UID:2
        \\SUMMARY:Later
        \\DTSTART:20270105T080000
        \\DUE:20270107T170000
        \\BEGIN:VALARM
        \\ACTION:DISPLAY
        \\TRIGGER;RELATED=END:-PT1H
        \\END:VALARM
        \\BEGIN:VALARM
        \\ACTION:EMAIL
        \\TRIGGER:-PT2H
        \\END:VALARM
        \\END:VTODO
        \\BEGIN:VTODO
        \\UID:3
        \\SUMMARY:Any day
        \\END:VTODO
        \\BEGIN:VTODO
        \\UID:4
        \\PERCENT-COMPLETE:100
        \\END:VTODO
        \\BEGIN:VTODO
        \\UID:5
        \\STATUS:COMPLETED
        \\DUE:20270105T080000
        \\END:VTODO
    , "Europe/Vienna");
    defer x.deinit();
    const now = at_(.{ 2027, 1, 5 }, 10, 0);
    try t.expectEqual(dayAt(.{ 2027, 1, 5 }), current(x.all[0], &x.home, now).?.start);
    try t.expectEqual(9 * 3600, x.all[0].bells[0].from);
    try t.expectEqual(at_(.{ 2027, 1, 7 }, 17, 0), current(x.all[1], &x.home, now).?.start);
    try t.expectEqual(1, x.all[1].bells.len);
    try t.expectEqual(-3600, x.all[1].bells[0].from);
    try t.expect(x.all[2].at == null and current(x.all[2], &x.home, now) == null and !x.all[2].done);
    try t.expect(x.all[3].done and x.all[4].done and current(x.all[4], &x.home, now) == null);
}

test "nonsense in every place of an entry is no entry's end" {
    var prng: std.Random.DefaultPrng = .init(3);
    const r = prng.random();
    const names = [_][]const u8{ "DTSTART", "DTEND", "DUE", "DURATION", "RRULE", "EXDATE", "RDATE", "RECURRENCE-ID", "STATUS", "COMPLETED", "TRIGGER", "UID", "SEQUENCE" };
    const values = [_][]const u8{ "", "20270102", "20270102T180000", "20270102T180000Z", "99991231T235959Z", "00000101", "P1D", "-P9999W", "PT0S", "FREQ=DAILY", "FREQ=WEEKLY;BYDAY=MO;COUNT=0", "FREQ=YEARLY;UNTIL=20000101", "FREQ=SECONDLY", "1", "-", "20270102,20270103T000000,x", "20270102T180000Z/PT1H" };
    const mores = [_][]const u8{ "", ";VALUE=DATE", ";TZID=Europe/Vienna", ";TZID=No/Where", ";TZID=" };
    for (0..1500) |_| {
        var body: std.ArrayList(u8) = .empty;
        defer body.deinit(t.allocator);
        for (0..1 + r.uintLessThan(usize, 3)) |_| {
            const todo = r.boolean();
            try body.appendSlice(t.allocator, if (todo) "BEGIN:VTODO\n" else "BEGIN:VEVENT\n");
            for (0..r.uintLessThan(usize, 9)) |_| try body.print(t.allocator, "{s}{s}:{s}\n", .{ names[r.uintLessThan(usize, names.len)], mores[r.uintLessThan(usize, mores.len)], values[r.uintLessThan(usize, values.len)] });
            try body.appendSlice(t.allocator, if (todo) "END:VTODO\n" else "END:VEVENT\n");
        }
        var x: Try = undefined;
        try x.init(body.items, "Europe/Vienna");
        defer x.deinit();
        const now = at_(.{ 2027, 1, 2 }, 12, 0);
        var out: std.ArrayList(Occurrence) = .empty;
        defer out.deinit(t.allocator);
        for (x.all) |e| {
            try between(t.allocator, e, &x.home, now - 40 * day_s, now + 40 * day_s, &out);
            if (current(e, &x.home, now)) |o| try setDone(x.arena.allocator(), e, o.at, true, now, &x.home);
        }
        try x.again();
    }
}
