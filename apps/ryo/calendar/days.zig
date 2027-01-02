//! Which entries lie on which day, as far as they are shown.

const std = @import("std");
const frame = @import("frame");
const agenda = @import("agenda");
const Kept = @import("kept.zig").Kept;
const civil = frame.shared.civil;
const entry = agenda.entry;
const Occurrence = entry.Occurrence;
const day_s = civil.day_s;

pub const Days = struct {
    arena: std.heap.ArenaAllocator,
    from: i32 = 0,
    to: i32 = 0,
    all: []Occurrence = &.{},
    made_of: struct { version: u32 = 0, kept: u32 = 0, today: i32 = 0 } = .{},

    /// Every one that touches `from` … `to`, the day `to` not among them. Only looked up when something is another.
    pub fn look(d: *Days, s: *const agenda.store.Store, kept: *const Kept, changes: u32, from: i32, to: i32, today: i32) !void {
        const key: @TypeOf(d.made_of) = .{ .version = s.version, .kept = changes, .today = today };
        if (d.from == from and d.to == to and std.meta.eql(key, d.made_of)) return;
        _ = d.arena.reset(.retain_capacity);
        const mem = d.arena.allocator();
        d.from = from;
        d.to = to;
        d.made_of = key;
        d.all = &.{};
        var found: std.ArrayList(Occurrence) = .empty;
        const home = s.home();
        for (s.lists.items) |l| if (kept.shows(l.id)) for (l.files.items) |f| for (f.entries) |e| {
            if (e.kind == .todo and !kept.reminders) continue;
            const before = found.items.len;
            try entry.between(mem, e, home, @as(i64, from) * day_s, @as(i64, to) * day_s, &found);
            if (e.kind != .todo or !e.repeats()) continue;
            // Of a reminder that comes again and wasn't done for weeks there is one to do, not one each week.
            const now = entry.current(e, home, @as(i64, today) * day_s);
            var i = before;
            while (i < found.items.len) {
                const o = &found.items[i];
                if (o.done() or now == null or o.at >= now.?.at) i += 1 else _ = found.swapRemove(i);
            }
        };
        std.mem.sort(Occurrence, found.items, {}, before_);
        d.all = found.items;
    }
    /// Those with whole days first, for they have no hour: they stand above the others on each of their days.
    fn before_(_: void, a: Occurrence, b: Occurrence) bool {
        if (upper(&a) != upper(&b)) return upper(&a);
        return Occurrence.before({}, a, b);
    }
    pub fn on(d: *const Days, day: i32, mem: std.mem.Allocator) []*const Occurrence {
        var out: std.ArrayList(*const Occurrence) = .empty;
        for (d.all) |*o| if (lies(o, day)) out.append(mem, o) catch break;
        return out.items;
    }
};
pub fn lies(o: *const Occurrence, day: i32) bool {
    return civil.dayOf(o.start) <= day and lastOf(o) >= day;
}
/// Midnight still belongs to the day before it.
pub fn lastOf(o: *const Occurrence) i32 {
    return civil.dayOf(@max(o.start, o.end - 1));
}
/// It is a day's, or several days', and not some hours of one.
pub fn upper(o: *const Occurrence) bool {
    return o.whole() or o.end - o.start >= day_s;
}

/// The place of one among those at the same time: from the column `at` on, `wide` of `of` columns.
pub const Column = struct { at: u16, of: u16, wide: u16 = 1 };
/// Where each of `all`, the hours of one day in order, lies beside those at the same time: in which of how many columns.
pub fn beside(all: []const *const Occurrence, shortest: i64, out: []Column) void {
    var i: usize = 0;
    while (i < all.len) {
        // A bunch: each touches one before it.
        var ends: [32]i64 = undefined;
        var used: u16 = 0;
        var last: i64 = std.math.minInt(i64);
        var n = i;
        while (n < all.len and (n == i or all[n].start < last)) : (n += 1) {
            const end = @max(all[n].end, all[n].start + shortest);
            last = @max(last, end);
            const c: u16 = for (ends[0..used], 0..) |e, k| {
                if (e <= all[n].start) break @intCast(k);
            } else blk: {
                if (used < ends.len) used += 1;
                break :blk used - 1;
            };
            ends[c] = end;
            out[n].at = c;
        }
        for (out[i..n], all[i..n]) |*o, it| {
            // It reaches as far to the right as nothing else is there at its time.
            var free = used;
            for (out[i..n], all[i..n]) |x, other| {
                if (x.at > o.at and other.start < @max(it.end, it.start + shortest) and it.start < @max(other.end, other.start + shortest)) free = @min(free, x.at);
            }
            o.of = used;
            o.wide = free - o.at;
        }
        i = n;
    }
}

test "those at the same time lie beside each other, and the next again has the whole width" {
    const e: entry.Entry = .{ .kind = .event, .calendar = undefined, .part = undefined, .uid = "", .title = "", .place = "", .notes = "" };
    const at = struct {
        fn at(a: i64, b: i64) Occurrence {
            return .{ .entry = &e, .row = &e, .at = 0, .start = a * 60, .end = b * 60 };
        }
    }.at;
    const all = [_]Occurrence{ at(0, 60), at(30, 90), at(60, 120), at(120, 150), at(200, 200), at(201, 230) };
    var refs: [all.len]*const Occurrence = undefined;
    for (&refs, &all) |*r, *o| r.* = o;
    var out: [all.len]Column = undefined;
    // Beside three at once a fourth that only meets the first has the room of two.
    const more = [_]Occurrence{ at(0, 120), at(0, 30), at(0, 15), at(60, 90) };
    for (refs[0..4], &more) |*r, *o| r.* = o;
    beside(refs[0..4], 20 * 60, out[0..4]);
    try std.testing.expectEqualSlices(Column, &.{ .{ .at = 0, .of = 3 }, .{ .at = 1, .of = 3 }, .{ .at = 2, .of = 3 }, .{ .at = 1, .of = 3, .wide = 2 } }, out[0..4]);
    for (&refs, &all) |*r, *o| r.* = o;
    beside(&refs, 20 * 60, &out);
    try std.testing.expectEqualSlices(Column, &.{ .{ .at = 0, .of = 2 }, .{ .at = 1, .of = 2 }, .{ .at = 0, .of = 2 }, .{ .at = 0, .of = 1 }, .{ .at = 0, .of = 2 }, .{ .at = 1, .of = 2 } }, &out);
}
