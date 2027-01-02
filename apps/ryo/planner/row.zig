//! One entry in a list: a reminder with its ring, or what is in the calendar with the line of its colour.

const std = @import("std");
const frame = @import("frame");
const agenda = @import("agenda");
const desk = @import("desk.zig");
const shared = frame.shared;
const civil = shared.civil;
const Frame = frame.Frame;
const Rect = frame.Rect;
const style = frame.style;
const Occurrence = agenda.entry.Occurrence;

pub const high = 52;
const title = style(.text, 14);
const more = style(.text, 12.5);
/// Where its words begin.
const inset = 42;

pub const Did = struct {
    open: bool = false,
    done: bool = false,
    later: bool = false,
    list: bool = false,
    /// Where a menu for it opens.
    at: [2]f32 = .{ 0, 0 },
};
pub const Show = struct {
    /// Something without a day: `o`'s times mean nothing.
    day: bool = true,
    /// The signs for later and for another list, which come with the pointer.
    signs: bool = true,
    /// The day it is looked at from. Null: it says its own.
    from: ?i32 = null,
    /// The day is told too: nothing else says it.
    dated: bool = false,
};

/// `n` is another for each row.
pub fn draw(f: *Frame, d: *const desk.Desk, n: u64, o: *const Occurrence, r: Rect, show: Show) Did {
    const pal = &f.pal;
    var did: Did = .{};
    const todo = o.entry.kind == .todo;
    // With the keyboard on it Space ticks it off, as Enter opens it.
    if (todo and f.by_key and f.focus == Frame.idOf("entry", n) and f.keyHere(.space)) did.done = true;
    var p = f.press("entry", n, r);
    did.open = p.hit;
    const mid = r.y + r.h / 2;
    var end = r.right() - 12;
    const ring: Rect = .{ .x = r.x + 6, .y = r.y + 4, .w = 32, .h = 32 };
    const on_ring: frame.Press = if (todo) f.pressWith("ring", n, ring, .{ .tab = false }) else .{};
    did.done = did.done or on_ring.hit;
    var on_later: frame.Press = .{};
    var on_list: frame.Press = .{};
    const signs = show.signs and todo and !o.done() and !desk.listOf(o.row).fixed;
    const list_at: Rect = .{ .x = r.right() - 8 - 30, .y = mid - 15, .w = 30, .h = 30 };
    const later_at: Rect = .{ .x = list_at.x - 32, .y = mid - 15, .w = 30, .h = 30 };
    if (signs) {
        if (show.day) on_later = f.pressWith("later", n, later_at, .{ .tab = false });
        on_list = f.pressWith("to list", n, list_at, .{ .tab = false });
        did.later = on_later.hit;
        did.list = on_list.hit;
        const b = if (did.later) later_at else list_at;
        did.at = .{ b.x, b.bottom() + 4 };
    }
    p.over = p.over or on_ring.over or on_later.over or on_list.over;
    f.element("entry", n);
    f.row(r, false, .{ .over = p.over, .down = p.down, .ring = p.ring });
    if (signs and (p.over or p.ring)) {
        end = (if (show.day) later_at.x else list_at.x) - 6;
        for ([_]Rect{ later_at, list_at }, [_]frame.Press{ on_later, on_list }, [_]frame.Sign{ .recent, .list }, 0..) |b, q, sign, i| {
            if (i == 0 and !show.day) continue;
            if (q.over) f.box(b, .{ .radius = frame.look.round.button, .exponent = frame.look.round.curve, .fill = if (q.down) pal.button else pal.over });
            f.sign(sign, b.x + b.w / 2, mid, 16, if (q.over) pal.ink else pal.sub);
        }
    }
    const tone = desk.toneOf(desk.listOf(o.row)).on(pal);
    const x = r.x + inset;
    const room = end - x;
    const up = r.y + 17;
    const low = r.y + 35;
    if (todo) {
        const cx = ring.x + ring.w / 2 - 1;
        f.tick(cx, up + 1, o.done(), if (on_ring.over) tone.mix(pal.ink, 0.25) else tone);
    } else f.box(.{ .x = r.x + 19, .y = r.y + 9, .w = 4, .h = r.h - 18 }, .{ .radius = 2, .fill = tone });
    const gone = o.done();
    const words = if (o.entry.title.len > 0) o.entry.title else "No title";
    const w = f.put(title, words, x, up, .left, room, if (gone) pal.dim else pal.ink);
    if (gone) f.box(.{ .x = x, .y = f.snap(up), .w = w, .h = f.thin() }, .{ .fill = pal.dim });
    if (!show.day) {
        if (o.entry.notes.len > 0) _ = f.put(more, firstLine(o.entry.notes), x, low, .left, room, pal.sub);
        return did;
    }
    var buf: [400]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buf);
    const now = d.now(f);
    if (show.dated and !todo) {
        var c: [60]u8 = undefined;
        out.print("{s}, ", .{shared.when.day(civil.dayOf(o.start), civil.dayOf(now), &c)}) catch {};
    }
    (if (todo) agenda.words.reminder(&out, o, now, show.from, d.twelve) else agenda.words.event(&out, o, show.from orelse civil.dayOf(o.start), d.twelve)) catch {};
    if (!todo and o.entry.place.len > 0) out.print(", {s}", .{o.entry.place[0..cut(o.entry.place, 120)]}) catch {};
    var wx = x;
    if (todo) {
        const sign: frame.Sign = if (o.row.repeats() or o.row.strange) .repeat else if (o.whole()) .sun else .recent;
        f.sign(sign, x + 6.5, low, 13, pal.sub);
        wx += 19;
    }
    _ = f.put(more, out.buffered(), wx, low, .left, end - wx, if (agenda.due.missed(o, now)) pal.warn else pal.sub);
    return did;
}
pub fn firstLine(s: []const u8) []const u8 {
    return if (std.mem.findScalar(u8, s, '\n')) |i| s[0..i] else s;
}
fn cut(s: []const u8, most: usize) usize {
    var n = @min(s.len, most);
    while (n > 0 and n < s.len and s[n] & 0xc0 == 0x80) n -= 1;
    return n;
}
