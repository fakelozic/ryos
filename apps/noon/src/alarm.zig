//! An alarm, and when it rings.

const std = @import("std");
const civil = @import("shared").civil;
const Zone = @import("shared").zone.Zone;

/// Later than this it doesn't ring any more: the PC was off or asleep, and it is only told.
pub const late_s = 30 * 60;
pub const snooze_s = 10 * 60;
/// Answered so far in the future: the PC's clock was ahead then, and has been put right.
const ahead_s = 60;

/// A short text kept in place.
pub const Name = struct {
    pub const most = 60;

    buf: [most]u8 = @splat(0),
    len: u8 = 0,

    /// As much of `s` as fits, whole letters, and nothing that isn't one.
    pub fn from(s: []const u8) Name {
        var n: Name = .{};
        var i: usize = 0;
        while (i < s.len) {
            const len = std.unicode.utf8ByteSequenceLength(s[i]) catch {
                i += 1;
                continue;
            };
            const letter = s[i..@min(s.len, i + len)];
            i += letter.len;
            if (letter.len < len or !std.unicode.utf8ValidateSlice(letter)) continue;
            if (letter.len == 1 and std.ascii.isControl(letter[0])) continue;
            if (n.len + letter.len > most) break;
            @memcpy(n.buf[n.len..][0..letter.len], letter);
            n.len += @intCast(letter.len);
        }
        return n;
    }
    pub fn slice(n: *const Name) []const u8 {
        return n.buf[0..n.len];
    }
};

pub const Alarm = struct {
    id: u32,
    hour: u8,
    min: u8,
    /// Bit 0 is Monday. None: it rings once, on `date`.
    days: u7 = 0,
    date: i32 = 0,
    on: bool = true,
    /// Everything up to here was answered: rung and stopped, or not wanted.
    done: i64 = 0,
    /// When it rings again after "Snooze", or 0.
    snooze: i64 = 0,
    /// When it should have rung last while the PC couldn't, or 0. For the page to tell.
    missed: i64 = 0,
    name: Name = .{},

    fn on_(a: *const Alarm, zone: *const Zone, day: i32) Zone.Instant {
        return zone.instant(@as(i64, day) * civil.day_s + @as(i64, a.hour) * 3600 + @as(i64, a.min) * 60);
    }
    fn wants(a: *const Alarm, day: i32) bool {
        return a.days >> civil.weekday(day) & 1 != 0;
    }

    /// When it rings next after `now`, snoozed or not, or null.
    pub fn next(a: *const Alarm, zone: *const Zone, now: i64) ?i64 {
        const usual = if (a.regular(zone, now)) |i| i.t else null;
        if (!a.on or a.snooze <= now) return usual;
        return @min(a.snooze, usual orelse a.snooze);
    }

    /// The same without what "Snooze" adds.
    pub fn regular(a: *const Alarm, zone: *const Zone, now: i64) ?Zone.Instant {
        if (!a.on) return null;
        if (a.days == 0) {
            const i = a.on_(zone, a.date);
            return if (i.t > now) i else null;
        }
        const today = civil.dayOf(zone.local(now));
        for (0..9) |k| {
            const day = today + @as(i32, @intCast(k));
            if (!a.wants(day)) continue;
            const i = a.on_(zone, day);
            if (i.t > now) return i;
        }
        return null;
    }

    /// The last time it should have rung up to `now` and nobody has answered, or null.
    pub fn due(a: *const Alarm, zone: *const Zone, now: i64) ?i64 {
        if (!a.on) return null;
        if (a.snooze != 0) return if (a.snooze <= now) a.snooze else a.usualDue(zone, now);
        return a.usualDue(zone, now);
    }
    /// What a clock that was ahead wrote doesn't silence what comes now.
    fn answered(a: *const Alarm, now: i64) i64 {
        return if (a.done > now + ahead_s) now - 2 * 60 else a.done;
    }
    fn usualDue(a: *const Alarm, zone: *const Zone, now: i64) ?i64 {
        const done = a.answered(now);
        if (a.days == 0) {
            const t = a.on_(zone, a.date).t;
            return if (t <= now and t > done) t else null;
        }
        const today = civil.dayOf(zone.local(now));
        for (0..9) |k| {
            const day = today - @as(i32, @intCast(k));
            if (!a.wants(day)) continue;
            const t = a.on_(zone, day).t;
            if (t > now) continue;
            return if (t > done) t else null;
        }
        return null;
    }

    /// Its time, its days or its switch was changed at `now`: what was before doesn't count, and
    /// one that rings once does so the next time its time comes.
    pub fn renew(a: *Alarm, zone: *const Zone, now: i64) void {
        a.done = now;
        a.snooze = 0;
        a.missed = 0;
        a.date = 0;
        if (a.days != 0) return;
        const today = civil.dayOf(zone.local(now));
        a.date = if (a.on_(zone, today).t > now) today else today + 1;
    }

    /// It was stopped, or came too late.
    pub fn stop(a: *Alarm, now: i64) void {
        a.done = now;
        a.snooze = 0;
        if (a.days == 0) a.on = false;
    }
    pub fn sleepOn(a: *Alarm, now: i64) void {
        a.done = now;
        a.snooze = now + snooze_s;
    }
};

const testing = std.testing;

fn when(y: i32, m: u8, d: u8, h: i64, min: i64) i64 {
    return @as(i64, civil.toDays(.{ .year = y, .month = m, .day = d })) * civil.day_s + h * 3600 + min * 60;
}

test "every day of the week, once, and over a year's end" {
    const z: Zone = .utc;
    // Wednesday noon.
    const now = when(2026, 12, 23, 12, 0);
    var a: Alarm = .{ .id = 1, .hour = 7, .min = 0, .days = 0b0011111, .done = now };
    try testing.expectEqual(when(2026, 12, 24, 7, 0), a.next(&z, now).?);
    try testing.expectEqual(when(2026, 12, 28, 7, 0), a.next(&z, when(2026, 12, 25, 7, 0)).?);
    try testing.expectEqual(when(2027, 1, 1, 7, 0), a.next(&z, when(2026, 12, 31, 23, 59)).?);
    // The same weekday a week on.
    a.days = 0b0000100;
    try testing.expectEqual(when(2026, 12, 30, 7, 0), a.next(&z, now).?);
    a.hour = 12;
    try testing.expectEqual(when(2026, 12, 30, 12, 0), a.next(&z, now).?);
    a.days = 0;
    a.renew(&z, now);
    try testing.expectEqual(when(2026, 12, 24, 12, 0), a.next(&z, now).?);
    a.min = 1;
    a.renew(&z, now);
    try testing.expectEqual(now + 60, a.next(&z, now).?);
    a.on = false;
    try testing.expect(a.next(&z, now) == null);
}

test "due until it is answered, and only the last time" {
    const z: Zone = .utc;
    const set = when(2026, 12, 20, 12, 0);
    var a: Alarm = .{ .id = 1, .hour = 7, .min = 0, .days = 0b1111111, .done = set };
    try testing.expect(a.due(&z, when(2026, 12, 21, 6, 59)) == null);
    try testing.expectEqual(when(2026, 12, 21, 7, 0), a.due(&z, when(2026, 12, 21, 7, 0)).?);
    // Two days without the PC.
    const now = when(2026, 12, 23, 9, 0);
    try testing.expectEqual(when(2026, 12, 23, 7, 0), a.due(&z, now).?);
    a.sleepOn(now);
    try testing.expect(a.due(&z, now + 599) == null);
    try testing.expectEqual(now + 600, a.next(&z, now).?);
    try testing.expectEqual(now + 600, a.due(&z, now + 605).?);
    a.stop(now + 605);
    try testing.expect(a.on and a.due(&z, now + 700) == null);
    try testing.expectEqual(when(2026, 12, 24, 7, 0), a.next(&z, now + 700).?);
    // Once: it goes off after it was stopped, and not by snoozing.
    a.days = 0;
    a.renew(&z, now);
    const t = when(2026, 12, 24, 7, 0);
    try testing.expectEqual(t, a.due(&z, t + 1).?);
    a.sleepOn(t + 5);
    try testing.expectEqual(t + 605, a.next(&z, t + 5).?);
    a.stop(t + 610);
    try testing.expect(!a.on);
}

test "a clock that was hours ahead when it was answered doesn't silence it" {
    const z: Zone = .utc;
    const seven = when(2026, 12, 23, 7, 0);
    var a: Alarm = .{ .id = 1, .hour = 7, .min = 0, .days = 0b1111111, .done = seven + 5 * 3600 };
    try testing.expect(a.due(&z, seven - 1) == null);
    try testing.expectEqual(seven, a.due(&z, seven + 1).?);
    a.stop(seven + 20);
    try testing.expect(a.due(&z, seven + 21) == null);
    // A clock put back by some seconds doesn't make it ring twice.
    try testing.expect(a.due(&z, seven + 5) == null);
}

test "a night whose clocks jump over it, and one that has it twice" {
    const gpa = testing.allocator;
    var z = Zone.named(gpa, "America/New_York") catch return error.SkipZigTest;
    defer z.deinit(gpa);
    // Saturday, 7th of March 2026, noon there.
    var now = when(2026, 3, 7, 17, 0);
    var a: Alarm = .{ .id = 1, .hour = 2, .min = 30, .days = 0b1111111, .done = now };
    const i = a.regular(&z, now).?;
    try testing.expect(i.skipped);
    try testing.expectEqual(when(2026, 3, 8, 3, 30), z.local(i.t));
    try testing.expectEqual(i.t, a.due(&z, i.t).?);
    a.stop(i.t);
    try testing.expectEqual(when(2026, 3, 9, 2, 30), z.local(a.next(&z, i.t).?));
    // In autumn it rings the first time and not an hour later again.
    now = when(2026, 10, 31, 16, 0);
    a = .{ .id = 1, .hour = 1, .min = 30, .days = 0b1111111, .done = now };
    const first = a.next(&z, now).?;
    try testing.expectEqual(when(2026, 11, 1, 5, 30), first);
    a.stop(first + 20);
    try testing.expect(a.due(&z, first + 3600) == null);
    try testing.expectEqual(when(2026, 11, 2, 6, 30), a.next(&z, first + 20).?);
}

test "a name is cut between letters and has none that aren't" {
    try testing.expectEqualStrings("Wake up", Name.from("Wake\n up\xff").slice());
    var many: [80]u8 = undefined;
    for (0..40) |i| many[i * 2 ..][0..2].* = "ö".*;
    try testing.expectEqual(@as(usize, 60), Name.from(&many).slice().len);
    // The last one would need two bytes, and there is room for one.
    many[0] = 'a';
    many[1] = 'b';
    many[2] = 'c';
    std.mem.copyForwards(u8, many[3..79], many[4..80]);
    try testing.expectEqual(@as(usize, 59), Name.from(many[0..79]).slice().len);
}
