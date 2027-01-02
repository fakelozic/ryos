//! Days and hours as calendar files write them, and the places whose clocks they are meant for.

const std = @import("std");
const shared = @import("shared");
const ics = @import("ics.zig");
const repeat = @import("repeat.zig");
const civil = shared.civil;
const Zone = shared.zone.Zone;
const Writer = std.Io.Writer;
const Allocator = std.mem.Allocator;

/// "20270102" of "20270102T180000Z".
pub fn dayIn(v: []const u8) ?i32 {
    if (v.len < 8) return null;
    for (v[0..8]) |c| if (!std.ascii.isDigit(c)) return null;
    const year = std.fmt.parseInt(i32, v[0..4], 10) catch return null;
    const month = std.fmt.parseInt(u8, v[4..6], 10) catch return null;
    const day = std.fmt.parseInt(u8, v[6..8], 10) catch return null;
    if (month < 1 or month > 12 or day < 1 or day > repeat.monthLength(year, month)) return null;
    return civil.toDays(.{ .year = year, .month = month, .day = day });
}
/// "T180000" of it, in seconds since midnight.
pub fn secondIn(v: []const u8) ?u32 {
    if (v.len < 15 or (v[8] != 'T' and v[8] != 't')) return null;
    for (v[9..15]) |c| if (!std.ascii.isDigit(c)) return null;
    const h = std.fmt.parseInt(u32, v[9..11], 10) catch return null;
    const m = std.fmt.parseInt(u32, v[11..13], 10) catch return null;
    // A leap second is the last one of its minute.
    const s = @min(59, std.fmt.parseInt(u32, v[13..15], 10) catch return null);
    return if (h < 24 and m < 60) h * 3600 + m * 60 + s else null;
}
pub fn writeDay(w: *Writer, day: i32) Writer.Error!void {
    const d = civil.fromDays(day);
    try w.print("{d:0>4}{d:0>2}{d:0>2}", .{ @as(u32, @intCast(std.math.clamp(d.year, 0, 9999))), d.month, d.day });
}
pub fn writeMoment(w: *Writer, at: i64) Writer.Error!void {
    try writeDay(w, civil.dayOf(at));
    const s = civil.secondOf(at);
    try w.print("T{d:0>2}{d:0>2}{d:0>2}", .{ s / 3600, s / 60 % 60, s % 60 });
}

/// "P1DT2H30M" and "-PT15M", in seconds.
pub fn span(text: []const u8) ?i64 {
    var v = std.mem.trim(u8, text, " ");
    const minus = v.len > 0 and v[0] == '-';
    if (v.len > 0 and (v[0] == '-' or v[0] == '+')) v = v[1..];
    if (v.len < 2 or (v[0] != 'P' and v[0] != 'p')) return null;
    var sum: i64 = 0;
    var n: ?i64 = null;
    for (v[1..]) |c| switch (c) {
        '0'...'9' => {
            n = (n orelse 0) * 10 + (c - '0');
            if (n.? > 1 << 32) return null;
        },
        'T', 't' => if (n != null) return null,
        else => {
            const one: i64 = switch (std.ascii.toUpper(c)) {
                'W' => 7 * civil.day_s,
                'D' => civil.day_s,
                'H' => 3600,
                'M' => 60,
                'S' => 1,
                else => return null,
            };
            sum += one * (n orelse return null);
            n = null;
        },
    };
    return if (n != null) null else if (minus) -sum else sum;
}
pub fn writeSpan(w: *Writer, seconds: i64) Writer.Error!void {
    const s = @abs(seconds);
    try w.writeAll(if (seconds < 0) "-P" else "P");
    if (s % civil.day_s == 0 and s > 0) return w.print("{d}D", .{s / civil.day_s});
    if (s >= civil.day_s) try w.print("{d}D", .{s / civil.day_s});
    try w.writeByte('T');
    const rest = s % civil.day_s;
    if (rest >= 3600) try w.print("{d}H", .{rest / 3600});
    if (rest % 3600 >= 60) try w.print("{d}M", .{rest % 3600 / 60});
    if (rest % 60 > 0 or s == 0) try w.print("{d}S", .{rest % 60});
}

/// Whose clock a time is read on.
pub const Where = union(enum) {
    /// A whole day, which is the same day everywhere.
    day,
    /// The clock that is looked at: eight in the morning is eight wherever one wakes up.
    here,
    utc,
    /// A place the computer knows.
    zone: *const Zone,
    /// One the file describes itself.
    told: *const ics.Part,

    /// The moment a clock there shows `at`, in seconds since 1970. For a day and `here` it depends on `home`.
    pub fn moment(w: Where, at: i64, home: *const Zone) i64 {
        return switch (w) {
            .day, .here => home.instant(at).t,
            .utc => at,
            .zone => |z| z.instant(at).t,
            .told => |p| at - offsetIn(p, at),
        };
    }
    /// What the clock at `home` shows then. A whole day stays itself.
    pub fn shown(w: Where, at: i64, home: *const Zone) i64 {
        return switch (w) {
            .day, .here => at,
            else => home.local(w.moment(at, home)),
        };
    }
    /// The other way: what the clock there shows at a moment.
    pub fn local(w: Where, moment_: i64, home: *const Zone) i64 {
        return switch (w) {
            .day, .here => home.local(moment_),
            .utc => moment_,
            .zone => |z| z.local(moment_),
            // Its clock a day away is never more than an hour or two wrong.
            .told => |p| moment_ + offsetIn(p, moment_ + offsetIn(p, moment_)),
        };
    }
};

/// How far a place is from UTC that a file describes by itself, by when its clocks were last changed before `at`. For those
/// whose name the computer doesn't know: Outlook calls Vienna "W. Europe Standard Time".
fn offsetIn(zone: *const ics.Part, at: i64) i64 {
    var last: i64 = std.math.minInt(i64);
    var is: ?i64 = null;
    // Before the first change what it was changed from counts.
    var first: i64 = std.math.maxInt(i64);
    var before: i64 = 0;
    for (zone.parts.items) |p| {
        const to = offsetOf(p.value("TZOFFSETTO") orelse continue) orelse continue;
        const v = p.value("DTSTART") orelse continue;
        const start = @as(i64, dayIn(v) orelse continue) * civil.day_s + (secondIn(v) orelse 0);
        if (start < first) {
            first = start;
            before = offsetOf(p.value("TZOFFSETFROM") orelse "") orelse to;
        }
        const on = lastBefore(p, start, at) orelse continue;
        if (on > last) {
            last = on;
            is = to;
        }
    }
    return is orelse before;
}
fn lastBefore(p: *const ics.Part, start: i64, at: i64) ?i64 {
    if (start > at) return null;
    var best = start;
    for (p.lines.items) |*l| if (std.ascii.eqlIgnoreCase(l.name, "RDATE")) {
        var it = std.mem.splitScalar(u8, l.value, ',');
        while (it.next()) |v| {
            const on = @as(i64, dayIn(v) orelse continue) * civil.day_s + (secondIn(v) orelse 0);
            if (on <= at) best = @max(best, on);
        }
    };
    const rule = repeat.Rule.parse(p.value("RRULE") orelse return best) orelse return best;
    const second = civil.secondOf(start);
    // They change each year: two years before is soon enough.
    var w = rule.walk(civil.dayOf(start), civil.dayOf(at) - 800);
    while (w.next()) |day| {
        const on = @as(i64, day) * civil.day_s + second;
        if (on > at) break;
        if (rule.until) |u| if (on > u.at + civil.day_s) break;
        best = @max(best, on);
    }
    return best;
}
/// "+0530"
fn offsetOf(text: []const u8) ?i64 {
    const v = std.mem.trim(u8, text, " ");
    if (v.len < 5 or (v[0] != '+' and v[0] != '-')) return null;
    for (v[1..]) |c| if (!std.ascii.isDigit(c)) return null;
    const h = std.fmt.parseInt(i64, v[1..3], 10) catch return null;
    const m = std.fmt.parseInt(i64, v[3..5], 10) catch return null;
    const s = if (v.len >= 7) std.fmt.parseInt(i64, v[5..7], 10) catch return null else 0;
    if (h > 26) return null;
    const sum = h * 3600 + m * 60 + s;
    return if (v[0] == '-') -sum else sum;
}

/// The places files speak of, each read once. Nothing that was given out moves, until `deinit`.
pub const Places = struct {
    gpa: Allocator,
    home: *const Zone,
    /// What the place here is called, such as "Europe/Vienna". Empty: nobody knows, and then entries are made without one.
    name: []const u8 = "",
    known: std.array_hash_map.String(?*Zone) = .empty,

    pub fn deinit(p: *Places) void {
        for (p.known.keys(), p.known.values()) |k, v| {
            p.gpa.free(k);
            if (v) |z| {
                z.deinit(p.gpa);
                p.gpa.destroy(z);
            }
        }
        p.known.deinit(p.gpa);
    }

    /// `calendar` may describe it.
    pub fn where(p: *Places, name: []const u8, calendar: *const ics.Part) Where {
        if (p.find(name)) |z| return .{ .zone = z };
        for (calendar.parts.items) |x| if (x.is("VTIMEZONE")) if (x.value("TZID")) |n| if (std.mem.eql(u8, n, name)) return .{ .told = x };
        return .here;
    }
    fn find(p: *Places, name: []const u8) ?*const Zone {
        if (p.known.get(name)) |z| return z;
        const z = p.read(name);
        const key = p.gpa.dupe(u8, name) catch return null;
        p.known.put(p.gpa, key, z) catch p.gpa.free(key);
        return z;
    }
    fn read(p: *Places, name: []const u8) ?*Zone {
        const it = p.gpa.create(Zone) catch return null;
        // Some put their own name before it: "/freeassociation.sourceforge.net/Europe/Vienna".
        var rest = std.mem.trim(u8, name, "/ ");
        while (true) {
            if (Zone.named(p.gpa, rest)) |z| {
                it.* = z;
                return it;
            } else |_| {}
            const cut = std.mem.cutScalar(u8, rest, '/') orelse break;
            rest = cut[1];
        }
        p.gpa.destroy(it);
        return null;
    }
};

/// What the place here is called: what /etc/localtime leads to.
pub fn hereName(buf: []u8) []const u8 {
    const linux = std.os.linux;
    const n = zui.os.sys.check(linux.readlink(shared.zone.home_path, buf.ptr, buf.len)) catch return "";
    const path = buf[0..n];
    const at = std.mem.find(u8, path, "zoneinfo/") orelse return "";
    return path[at + "zoneinfo/".len ..];
}
const zui = @import("zui");

/// Describes a place to programs that don't know its name, as the standard wants it. Only how its clocks go now, which is
/// right for everything from today on.
pub fn describe(a: Allocator, calendar: *ics.Part, name: []const u8, zone: *const Zone, year: i32) Allocator.Error!void {
    for (calendar.parts.items) |x| if (x.is("VTIMEZONE")) if (x.value("TZID")) |n| if (std.mem.eql(u8, n, name)) return;
    const it = try a.create(ics.Part);
    it.* = .{ .name = "VTIMEZONE" };
    // It has to stand before what speaks of it.
    try calendar.parts.insert(a, 0, it);
    try it.set(a, "TZID", "", name);
    const first = civil.toDays(.{ .year = year, .month = 1, .day = 1 });
    // The two changes of this year, found by looking at each day's noon.
    var any = false;
    var day = first;
    var was = zone.offsetAt(@as(i64, day) * civil.day_s);
    while (day < first + 365) : (day += 1) {
        const then = @as(i64, day + 1) * civil.day_s;
        const is = zone.offsetAt(then);
        if (is == was) continue;
        defer was = is;
        any = true;
        var low = then - civil.day_s;
        var high = then;
        while (high - low > 1) {
            const mid = @divFloor(low + high, 2);
            if (zone.offsetAt(mid) == was) low = mid else high = mid;
        }
        const on = high + was;
        const d = civil.fromDays(civil.dayOf(on));
        const p = try it.add(a, if (is > was) "DAYLIGHT" else "STANDARD");
        try p.set(a, "DTSTART", "", try a.print("{f}", .{Moment{ .at = on }}));
        // The last one of its month, or the first, the second: as the rules of all places say it.
        const last = d.day + 7 > repeat.monthLength(d.year, d.month);
        try p.set(a, "RRULE", "", try a.print("FREQ=YEARLY;BYMONTH={d};BYDAY={d}{s}", .{ d.month, if (last) @as(i32, -1) else @divFloor(@as(i32, d.day) - 1, 7) + 1, ([7][]const u8{ "MO", "TU", "WE", "TH", "FR", "SA", "SU" })[civil.weekday(civil.dayOf(on))] }));
        try p.set(a, "TZOFFSETFROM", "", try offset(a, was));
        try p.set(a, "TZOFFSETTO", "", try offset(a, is));
    }
    if (any) return;
    const p = try it.add(a, "STANDARD");
    try p.set(a, "DTSTART", "", "19700101T000000");
    try p.set(a, "TZOFFSETFROM", "", try offset(a, was));
    try p.set(a, "TZOFFSETTO", "", try offset(a, was));
}
pub const Moment = struct {
    at: i64,
    pub fn format(m: Moment, w: *Writer) Writer.Error!void {
        try writeMoment(w, m.at);
    }
};
fn offset(a: Allocator, s: i32) Allocator.Error![]const u8 {
    const n = @abs(s);
    return a.print("{s}{d:0>2}{d:0>2}", .{ if (s < 0) "-" else "+", n / 3600, n / 60 % 60 });
}

const t = std.testing;
const day_s = civil.day_s;

test "days, hours and spans, and what is none" {
    try t.expectEqual(civil.toDays(.{ .year = 2027, .month = 1, .day = 2 }), dayIn("20270102T180000Z").?);
    try t.expectEqual(18 * 3600 + 5, secondIn("20270102T180005").?);
    for ([_][]const u8{ "", "2027", "20271301", "20270230", "2027-1-2", "20270100" }) |x| try t.expect(dayIn(x) == null);
    for ([_][]const u8{ "20270102", "20270102T2500", "20270102T250000", "20270102 120000", "20270102T12:000" }) |x| try t.expect(secondIn(x) == null);
    for ([_]struct { []const u8, i64 }{ .{ "-PT15M", -900 }, .{ "P1D", day_s }, .{ "P1DT2H30M", day_s + 9000 }, .{ "P2D", 2 * day_s }, .{ "PT0S", 0 }, .{ "PT1M5S", 65 }, .{ "-P1DT1S", -day_s - 1 } }) |x| {
        try t.expectEqual(x[1], span(x[0]).?);
        var b: [40]u8 = undefined;
        var w: Writer = .fixed(&b);
        try writeSpan(&w, x[1]);
        try t.expectEqualStrings(x[0], w.buffered());
    }
    try t.expectEqual(14 * day_s, span("P2W").?);
    for ([_][]const u8{ "", "P", "15M", "PT15", "PTM", "PT1X", "P99999999999D" }) |x| try t.expect(span(x) == null);
}

const outlook =
    \\BEGIN:VCALENDAR
    \\BEGIN:VTIMEZONE
    \\TZID:W. Europe Standard Time
    \\BEGIN:STANDARD
    \\DTSTART:16010101T030000
    \\TZOFFSETFROM:+0200
    \\TZOFFSETTO:+0100
    \\RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=10
    \\END:STANDARD
    \\BEGIN:DAYLIGHT
    \\DTSTART:16010101T020000
    \\TZOFFSETFROM:+0100
    \\TZOFFSETTO:+0200
    \\RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=3
    \\END:DAYLIGHT
    \\END:VTIMEZONE
    \\END:VCALENDAR
;

test "a place the computer knows and one only the file tells of say the same, all year" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const home: Zone = .utc;
    var p: Places = .{ .gpa = t.allocator, .home = &home };
    defer p.deinit();
    const cal = (try ics.parse(a, outlook)).parts.items[0];
    const known = p.where("/citadel.org/20210210_1/Europe/Vienna", cal);
    const told = p.where("W. Europe Standard Time", cal);
    try t.expect(known == .zone and told == .told);
    try t.expect(p.where("Nowhere/Here", cal) == .here);
    // Every five hours of two years: at no time are they apart.
    var at: i64 = @as(i64, civil.toDays(.{ .year = 2027, .month = 1, .day = 1 })) * day_s;
    const end = at + 730 * day_s;
    while (at < end) : (at += 5 * 3600) {
        try t.expectEqual(known.moment(at, &home), told.moment(at, &home));
        const m = known.moment(at, &home);
        try t.expectEqual(known.local(m, &home), told.local(m, &home));
    }
}

test "how this place is described is understood by who doesn't know its name" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const home: Zone = .utc;
    for ([_][]const u8{ "Europe/Vienna", "America/New_York", "Australia/Sydney", "Asia/Kolkata", "UTC" }) |name| {
        var z = try Zone.named(t.allocator, name);
        defer z.deinit(t.allocator);
        var cal: ics.Part = .{ .name = "VCALENDAR" };
        try describe(a, &cal, name, &z, 2027);
        try describe(a, &cal, name, &z, 2027);
        try t.expectEqual(1, cal.parts.items.len);
        const told: Where = .{ .told = cal.parts.items[0] };
        var at: i64 = @as(i64, civil.toDays(.{ .year = 2027, .month = 6, .day = 1 })) * day_s;
        const end = at + 900 * day_s;
        while (at < end) : (at += 7 * 3600) try t.expectEqual((Where{ .zone = &z }).moment(at, &home), told.moment(at, &home));
    }
}
