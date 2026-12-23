//! What time it is somewhere: Linux's own time zone files (TZif, RFC 8536), read without glibc,
//! which knows only one zone at a time. A file's list of changes ends somewhere; from there on the
//! rule in its last line holds ("GMT0BST,M3.5.0/1,M10.5.0").

const std = @import("std");
const zui = @import("zui");
const civil = @import("civil.zig");
const sys = zui.os.sys;

pub const folder = "/usr/share/zoneinfo/";
/// This PC's own.
pub const home_path = "/etc/localtime";

/// The biggest file read. The biggest there is has under 4 KB.
const most = 64 << 10;

pub const Zone = struct {
    /// The file. The rest points into it.
    bytes: []const u8 = &.{},
    /// When its time changed: 8 bytes each.
    changes: []const u8 = &.{},
    /// Which of `kinds` holds from there on.
    index: []const u8 = &.{},
    /// 6 bytes each: how far from UTC, whether it is summer time, its short name.
    kinds: []const u8 = &.{},
    rule: ?Rule = null,

    /// UTC: what a PC has that says nothing.
    pub const utc: Zone = .{};

    pub fn deinit(z: *Zone, gpa: std.mem.Allocator) void {
        gpa.free(z.bytes);
        z.* = .utc;
    }

    /// The zone called "Europe/London".
    pub fn named(gpa: std.mem.Allocator, name: []const u8) !Zone {
        // A name never leaves the folder.
        if (name.len == 0 or name[0] == '/' or std.mem.find(u8, name, "..") != null) return error.NoSuchZone;
        const p = try sys.Path.join(&.{ folder, name });
        return at(gpa, p.slice());
    }

    pub fn at(gpa: std.mem.Allocator, path: []const u8) !Zone {
        const p: sys.Path = try .from(path);
        const bytes = try zui.os.private_file.readAlloc(gpa, p.z(), most, null);
        errdefer gpa.free(bytes);
        return parse(bytes);
    }

    /// Takes `bytes` over when it succeeds.
    pub fn parse(bytes: []const u8) error{BadZone}!Zone {
        var h = try Head.read(bytes);
        var from: usize = Head.size;
        var wide: usize = 4;
        if (h.version >= '2') {
            // The first part is for programs that know only 32 bits.
            from += h.length(4);
            if (from > bytes.len) return error.BadZone;
            h = try Head.read(bytes[from..]);
            from += Head.size;
            wide = 8;
        }
        // Every zone file of today has both parts.
        if (wide != 8 or bytes.len < from + h.length(8) or h.kinds == 0) return error.BadZone;
        var z: Zone = .{ .bytes = bytes };
        z.changes = bytes[from..][0 .. h.changes * 8];
        z.index = bytes[from + h.changes * 8 ..][0..h.changes];
        z.kinds = bytes[from + h.changes * 9 ..][0 .. h.kinds * 6];
        for (z.index) |i| if (i >= h.kinds) return error.BadZone;
        for (0..h.kinds) |i| if (@abs(z.offsetOf(i)) > 26 * 3600) return error.BadZone;
        const rest = bytes[from + h.length(8) ..];
        if (rest.len > 2 and rest[0] == '\n') if (std.mem.findScalar(u8, rest[1..], '\n')) |n| {
            z.rule = Rule.parse(rest[1..][0..n]);
        };
        return z;
    }

    fn changeAt(z: *const Zone, i: usize) i64 {
        return std.mem.readInt(i64, z.changes[i * 8 ..][0..8], .big);
    }
    fn offsetOf(z: *const Zone, kind: usize) i32 {
        return std.mem.readInt(i32, z.kinds[kind * 6 ..][0..4], .big);
    }

    /// How many seconds it is ahead of UTC at `t`.
    pub fn offsetAt(z: *const Zone, t: i64) i32 {
        const n = z.index.len;
        if (n == 0 or t >= z.changeAt(n - 1)) {
            if (z.rule) |*r| return r.offsetAt(t);
            if (n > 0) return z.offsetOf(z.index[n - 1]);
            return if (z.kinds.len > 0) z.offsetOf(0) else 0;
        }
        if (t < z.changeAt(0)) return z.offsetOf(0);
        var low: usize = 0;
        var high: usize = n;
        while (high - low > 1) {
            const mid = (low + high) / 2;
            if (z.changeAt(mid) <= t) low = mid else high = mid;
        }
        return z.offsetOf(z.index[low]);
    }

    /// The time on its clocks at `t`, in seconds as if it were UTC.
    pub fn local(z: *const Zone, t: i64) i64 {
        return t + z.offsetAt(t);
    }

    pub const Instant = struct {
        t: i64,
        /// Its clocks never show this time: they jump over it. `t` is as long after the jump.
        skipped: bool = false,
    };

    /// When its clocks show `there`: the first time, if they do twice.
    pub fn instant(z: *const Zone, there: i64) Instant {
        const before = z.offsetAt(there - civil.day_s);
        const after = z.offsetAt(there + civil.day_s);
        const a = there - before;
        const b = there - after;
        const ok_a = z.offsetAt(a) == before;
        const ok_b = z.offsetAt(b) == after;
        if (ok_a and ok_b) return .{ .t = @min(a, b) };
        if (ok_a) return .{ .t = a };
        if (ok_b) return .{ .t = b };
        return .{ .t = a, .skipped = true };
    }
};

const Head = struct {
    version: u8,
    is_utc: usize,
    is_std: usize,
    leaps: usize,
    changes: usize,
    kinds: usize,
    letters: usize,

    const size = 44;

    fn read(b: []const u8) error{BadZone}!Head {
        if (b.len < size or !std.mem.eql(u8, b[0..4], "TZif")) return error.BadZone;
        var n: [6]usize = undefined;
        for (&n, 0..) |*v, i| {
            v.* = std.mem.readInt(u32, b[20 + 4 * i ..][0..4], .big);
            if (v.* > most) return error.BadZone;
        }
        return .{ .version = b[4], .is_utc = n[0], .is_std = n[1], .leaps = n[2], .changes = n[3], .kinds = n[4], .letters = n[5] };
    }
    fn length(h: *const Head, wide: usize) usize {
        return h.changes * (wide + 1) + h.kinds * 6 + h.letters + h.leaps * (wide + 4) + h.is_std + h.is_utc;
    }
};

/// The rule for the years a file doesn't list, as POSIX writes it in TZ.
pub const Rule = struct {
    usual: i32,
    summer: ?struct { offset: i32, from: Day, to: Day } = null,

    const Day = struct {
        kind: enum { month, julian, zero },
        a: u16,
        week: u8 = 0,
        weekday: u8 = 0,
        /// Seconds after midnight, on the clocks as they were before.
        time: i32 = 2 * 3600,

        /// When it is in `year`, in seconds as if it were UTC.
        fn in(d: Day, year: i32) i64 {
            const first = civil.toDays(.{ .year = year, .month = 1, .day = 1 });
            const day: i32 = switch (d.kind) {
                .zero => first + d.a,
                // Counted from 1, and never the 29th of February.
                .julian => first + d.a - 1 + @intFromBool(d.a >= 60 and civil.toDays(.{ .year = year, .month = 3, .day = 1 }) - first == 60),
                .month => blk: {
                    const month: u8 = @intCast(d.a);
                    const start = civil.toDays(.{ .year = year, .month = month, .day = 1 });
                    const next = if (month == 12) civil.toDays(.{ .year = year + 1, .month = 1, .day = 1 }) else civil.toDays(.{ .year = year, .month = month + 1, .day = 1 });
                    // Sunday is 0 there.
                    const want: i32 = @mod(@as(i32, d.weekday) + 6, 7);
                    var x = start + @mod(want - @as(i32, civil.weekday(start)), 7) + 7 * (@as(i32, d.week) - 1);
                    while (x >= next) x -= 7;
                    break :blk x;
                },
            };
            return @as(i64, day) * civil.day_s + d.time;
        }
    };

    fn offsetAt(r: *const Rule, t: i64) i32 {
        const s = r.summer orelse return r.usual;
        const year = civil.fromDays(civil.dayOf(t + r.usual)).year;
        const from = s.from.in(year) - r.usual;
        const to = s.to.in(year) - s.offset;
        const on = if (from < to) t >= from and t < to else !(t >= to and t < from);
        return if (on) s.offset else r.usual;
    }

    /// Null for what isn't one.
    pub fn parse(text: []const u8) ?Rule {
        var p: Parser = .{ .s = text };
        if (!p.name()) return null;
        // Hours to the west of London count up.
        var r: Rule = .{ .usual = -(p.time() orelse return null) };
        if (p.done()) return r;
        if (!p.name()) return null;
        var offset = r.usual + 3600;
        if (!p.at(',')) {
            offset = -(p.time() orelse return null);
        }
        if (!p.eat(',')) return null;
        const from = p.day() orelse return null;
        if (!p.eat(',')) return null;
        const to = p.day() orelse return null;
        if (!p.done()) return null;
        r.summer = .{ .offset = offset, .from = from, .to = to };
        return r;
    }

    const Parser = struct {
        s: []const u8,

        fn done(p: *const Parser) bool {
            return p.s.len == 0;
        }
        fn at(p: *const Parser, c: u8) bool {
            return p.s.len > 0 and p.s[0] == c;
        }
        fn eat(p: *Parser, c: u8) bool {
            if (!p.at(c)) return false;
            p.s = p.s[1..];
            return true;
        }
        fn name(p: *Parser) bool {
            var n: usize = 0;
            if (p.at('<')) {
                n = (std.mem.findScalar(u8, p.s, '>') orelse return false) + 1;
            } else while (n < p.s.len and std.ascii.isAlphabetic(p.s[n])) n += 1;
            p.s = p.s[n..];
            return n >= 3;
        }
        fn number(p: *Parser) ?u16 {
            var n: usize = 0;
            while (n < p.s.len and n < 3 and std.ascii.isDigit(p.s[n])) n += 1;
            defer p.s = p.s[n..];
            return std.fmt.parseInt(u16, p.s[0..n], 10) catch null;
        }
        /// "-5:30": hours, and minutes and seconds if they are there.
        fn time(p: *Parser) ?i32 {
            const minus = p.eat('-');
            if (!minus) _ = p.eat('+');
            var v: i32 = @as(i32, p.number() orelse return null) * 3600;
            if (p.eat(':')) v += @as(i32, p.number() orelse return null) * 60;
            if (p.eat(':')) v += p.number() orelse return null;
            return if (minus) -v else v;
        }
        fn day(p: *Parser) ?Day {
            var d: Day = undefined;
            if (p.eat('M')) {
                const month = p.number() orelse return null;
                if (!p.eat('.')) return null;
                const week = p.number() orelse return null;
                if (!p.eat('.')) return null;
                const wd = p.number() orelse return null;
                if (month < 1 or month > 12 or week < 1 or week > 5 or wd > 6) return null;
                d = .{ .kind = .month, .a = month, .week = @intCast(week), .weekday = @intCast(wd) };
            } else {
                const julian = p.eat('J');
                const n = p.number() orelse return null;
                if (n > 365 or (julian and n < 1)) return null;
                d = .{ .kind = if (julian) .julian else .zero, .a = n };
            }
            if (p.eat('/')) d.time = p.time() orelse return null;
            return d;
        }
    };
};

const testing = std.testing;

test "rules: north, south, Ireland's way round, days by number, and rubbish" {
    const at = struct {
        fn f(y: i32, m: u8, d: u8, h: i64) i64 {
            return @as(i64, civil.toDays(.{ .year = y, .month = m, .day = d })) * civil.day_s + h * 3600;
        }
    }.f;
    const london = Rule.parse("GMT0BST,M3.5.0/1,M10.5.0").?;
    try testing.expectEqual(@as(i32, 0), london.offsetAt(at(2040, 3, 25, 0)));
    try testing.expectEqual(@as(i32, 3600), london.offsetAt(at(2040, 3, 25, 1)));
    try testing.expectEqual(@as(i32, 3600), london.offsetAt(at(2040, 10, 28, 0)));
    try testing.expectEqual(@as(i32, 0), london.offsetAt(at(2040, 10, 28, 1)));
    const sydney = Rule.parse("AEST-10AEDT,M10.1.0,M4.1.0/3").?;
    try testing.expectEqual(@as(i32, 11 * 3600), sydney.offsetAt(at(2040, 1, 1, 0)));
    try testing.expectEqual(@as(i32, 10 * 3600), sydney.offsetAt(at(2040, 7, 1, 0)));
    const dublin = Rule.parse("IST-1GMT0,M10.5.0,M3.5.0/1").?;
    try testing.expectEqual(@as(i32, 0), dublin.offsetAt(at(2040, 1, 1, 0)));
    try testing.expectEqual(@as(i32, 3600), dublin.offsetAt(at(2040, 7, 1, 0)));
    try testing.expectEqual(@as(i32, 19800), Rule.parse("IST-5:30").?.offsetAt(0));
    try testing.expectEqual(@as(i32, -10800), Rule.parse("<-03>3").?.offsetAt(0));
    const j = Rule.parse("AAA0BBB,J60/0,300/0").?;
    try testing.expectEqual(@as(i32, 0), j.offsetAt(at(2040, 2, 29, 12)));
    try testing.expectEqual(@as(i32, 3600), j.offsetAt(at(2040, 3, 1, 0)));
    for ([_][]const u8{ "", "X", "GMT", "GMT0BST", "GMT0BST,M3.5.0", "GMT0BST,M13.1.0,M1.1.0", "GMT0BST,M3.5.0,M10.5.0x", "<GMT0" }) |bad| try testing.expect(Rule.parse(bad) == null);
}

test "a file that isn't one, or is cut short, is refused" {
    try testing.expectError(error.BadZone, Zone.parse(""));
    try testing.expectError(error.BadZone, Zone.parse(&@as([200]u8, @splat('T'))));
    const gpa = testing.allocator;
    var z = Zone.named(gpa, "Europe/London") catch return error.SkipZigTest;
    defer z.deinit(gpa);
    for (0..z.bytes.len) |n| {
        // Never a crash; the last line may be missing.
        var cut = Zone.parse(z.bytes[0..n]) catch continue;
        _ = cut.offsetAt(1_800_000_000);
    }
    try testing.expectError(error.NoSuchZone, Zone.named(gpa, "../../etc/passwd"));
}

test "a time that is skipped, and one that comes twice" {
    const gpa = testing.allocator;
    var z = Zone.named(gpa, "America/New_York") catch return error.SkipZigTest;
    defer z.deinit(gpa);
    const day = struct {
        fn f(y: i32, m: u8, d: u8, h: i64, min: i64) i64 {
            return @as(i64, civil.toDays(.{ .year = y, .month = m, .day = d })) * civil.day_s + h * 3600 + min * 60;
        }
    }.f;
    // 2:30 never is on the 8th of March 2026: half an hour after the jump it is 3:30.
    const gone = z.instant(day(2026, 3, 8, 2, 30));
    try testing.expect(gone.skipped);
    try testing.expectEqual(day(2026, 3, 8, 3, 30), z.local(gone.t));
    // 1:30 comes twice on the 1st of November: summer time's is first.
    const twice = z.instant(day(2026, 11, 1, 1, 30));
    try testing.expect(!twice.skipped);
    try testing.expectEqual(day(2026, 11, 1, 5, 30), twice.t);
    try testing.expectEqual(day(2026, 7, 1, 11, 0), z.instant(day(2026, 7, 1, 7, 0)).t);
    const nothing: Zone = .utc;
    try testing.expectEqual(@as(i64, 1234567), nothing.instant(1234567).t);
}
