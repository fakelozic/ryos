//! A week by the hour: what lasts the day above, the hours below, each entry as high as it is long.

const std = @import("std");
const frame = @import("frame");
const planner = @import("planner");
const agenda = @import("agenda");
const days_mod = @import("days.zig");
const app_mod = @import("app.zig");
const shared = frame.shared;
const civil = shared.civil;
const when = shared.when;
const Frame = frame.Frame;
const Rect = frame.Rect;
const Occurrence = agenda.entry.Occurrence;
const style = frame.style;
const round = frame.look.round;
const day_s = civil.day_s;

pub const hour_high = 44;
const hours_wide = 48;
const head = 44;
const chip = 22;
/// What is shorter is drawn as high as this, so that its name can be read.
const shortest = 20 * 60;
/// New ones begin and end at a quarter of an hour.
const quarter = 15 * 60;
/// Above the first hour that is shown when the window opens.
const morning = 7.5 * hour_high;
const most_above = 3;
/// The room for words below which a name keeps to one line.
const narrow = 64;

pub const Did = union(enum) { open: Occurrence, new: struct { start: i64, long: ?i64 }, day: i32 };

pub const Week = struct {
    scroll: frame.Scroll = .{},
    /// The morning is in sight when it is opened.
    began: bool = false,
    /// What is being drawn over the hours, in seconds of the week.
    drag: ?[2]i64 = null,
    /// Where the hours begin in the window.
    hours_at: f32 = 0,

    pub fn view(w: *Week, d: *const planner.Desk, days: *const days_mod.Days, f: *Frame, monday: i32, today: i32) ?Did {
        const r = f.page;
        const pal = &f.pal;
        const mem = f.arena.allocator();
        const cw = (r.w - hours_wide) / 7;
        const left = r.x + hours_wide;
        var did: ?Did = null;
        // The days, and what lasts them.
        var upper: [7][]*const Occurrence = undefined;
        var lower: [7][]*const Occurrence = undefined;
        var above: usize = 0;
        for (&upper, &lower, 0..) |*u, *l, i| {
            const here = days.on(monday + @as(i32, @intCast(i)), mem);
            var n: usize = 0;
            while (n < here.len and days_mod.upper(here[n])) n += 1;
            u.* = here[0..n];
            l.* = here[n..];
            above = @max(above, n);
        }
        const rows = @min(above, most_above);
        const upper_high: f32 = if (rows == 0) 0 else @as(f32, @floatFromInt(rows)) * chip + 6;
        for (0..7) |i| {
            const day = monday + @as(i32, @intCast(i));
            const n: u64 = @intCast(day);
            const c: Rect = .{ .x = left + cw * @as(f32, @floatFromInt(i)), .y = r.y, .w = cw, .h = head };
            const p = f.pressWith("week day", n, c, .{ .tab = false });
            if (p.hit) did = .{ .day = day };
            f.element("week day", n);
            const cx = c.x + cw / 2;
            _ = f.put(style(.text, 12), civil.day_names[i][0..3], cx, r.y + 13, .middle, cw, if (day == today) pal.hot else pal.sub);
            _ = f.put(style(.strong, 14.5), f.fmt("{d}", .{civil.fromDays(day).day}), cx, r.y + 31, .middle, cw, if (day == today) pal.hot else pal.ink);
            const shown = if (upper[i].len > rows) rows -| 1 else upper[i].len;
            for (upper[i][0..shown], 0..) |o, k| {
                const b: Rect = .{ .x = c.x + 3, .y = r.y + head + 3 + chip * @as(f32, @floatFromInt(k)), .w = cw - 6, .h = chip - 2 };
                const q = f.pressWith("above", n * 64 + k, b, .{ .tab = false });
                app_mod.chipOf(f, "above", n * 64 + k, o, b, q);
                if (q.hit) did = .{ .open = o.* };
            }
            if (upper[i].len > shown) {
                f.element("more above", n);
                _ = f.put(style(.text, 12), f.fmt("{d} more", .{upper[i].len - shown}), c.x + 10, r.y + head + 3 + chip * @as(f32, @floatFromInt(shown)) + 10, .left, cw - 14, pal.sub);
            }
        }
        f.element("week head", 0);
        f.hair(r.x, r.y + head, r.w);
        if (rows > 0) f.hair(r.x, r.y + head + upper_high, r.w);

        // The hours.
        const area: Rect = .{ .x = r.x, .y = r.y + head + upper_high, .w = r.w, .h = r.h - head - upper_high };
        const high = 24 * hour_high + 1;
        if (!w.began) {
            w.scroll.limit(high - area.h);
            w.scroll.jump(morning);
            w.began = true;
        }
        f.scrollBegin("hours", &w.scroll, area, high);
        const top = area.y - w.scroll.offset;
        w.hours_at = top;
        // The ground, on which a new one is drawn.
        const field: Rect = .{ .x = left, .y = area.y, .w = r.right() - left, .h = area.h };
        const ground = f.ui.handle("hours ground", field);
        while (f.ui.dragged(ground)) |g| {
            const col = std.math.clamp(@floor((g.x - left) / cw), 0, 6);
            const at = @as(i64, @intFromFloat(col)) * day_s + @as(i64, @intFromFloat(std.math.clamp((g.y - top) / hour_high, 0, 24) * 3600));
            switch (g.phase) {
                .grab => {
                    f.editing = null;
                    f.by_key = false;
                    w.drag = .{ at, at };
                },
                .move => if (w.drag) |*x| {
                    // Along the day it began on.
                    const from = @divFloor(x[0], day_s) * day_s;
                    x[1] = std.math.clamp(from + @mod(at, day_s) + if (at > x[0] and @mod(at, day_s) == 0) @as(i64, day_s) else 0, from, from + day_s);
                },
                .release => if (w.drag) |x| {
                    const week = @as(i64, monday) * day_s;
                    const s = span(x);
                    did = .{ .new = if (pulled(x)) .{ .start = week + s[0], .long = s[1] - s[0] } else .{ .start = week + @divFloor(x[0], 2 * quarter) * 2 * quarter, .long = null } };
                    w.drag = null;
                },
                .cancel => w.drag = null,
            }
            f.ui.refresh();
        }
        for (0..24) |h| {
            const y = top + hour_high * @as(f32, @floatFromInt(h));
            if (h == 0 or y < area.y - 10 or y > area.bottom() + 10) continue;
            f.element("hour", h);
            f.hair(left, y, r.right() - left);
            var b: [20]u8 = undefined;
            const s: u32 = @intCast(h * 3600);
            const words = if (d.twelve) std.fmt.bufPrint(&b, "{d} {s}", .{ if (h % 12 == 0) 12 else h % 12, if (h < 12) "AM" else "PM" }) catch "" else when.clock(s, false, &b);
            _ = f.put(style(.text, 11.5), words, left - 8, y, .right, hours_wide - 8, pal.sub);
        }
        for (0..7) |i| {
            f.element("week line", i);
            f.upright(left + cw * @as(f32, @floatFromInt(i)), area.y, area.h);
        }
        for (lower, 0..) |all, i| {
            const day = monday + @as(i32, @intCast(i));
            const columns = mem.alloc(days_mod.Column, all.len) catch break;
            days_mod.beside(all, shortest, columns);
            for (all, columns, 0..) |o, c, k| {
                const from = @as(i64, day) * day_s;
                // What goes over midnight is on both days.
                const a = @max(o.start, from) - from;
                const b = @min(@max(o.end, o.start + shortest), from + day_s) - from;
                const room = cw - 5;
                const wide = room / @as(f32, @floatFromInt(c.of));
                const box: Rect = .{ .x = left + cw * @as(f32, @floatFromInt(i)) + 2 + wide * @as(f32, @floatFromInt(c.at)), .y = top + yOf(a), .w = wide * @as(f32, @floatFromInt(c.wide)) - 1, .h = yOf(b) - yOf(a) - 1 };
                if (block(f, d, @as(u64, @intCast(day)) * 256 + k, o, box)) did = .{ .open = o.* };
            }
        }
        if (w.drag) |x| if (pulled(x)) {
            const s = span(x);
            const col: f32 = @floatFromInt(@divFloor(x[0], day_s));
            const a = @mod(s[0], day_s);
            f.element("new", 0);
            const b: Rect = .{ .x = left + cw * col + 2, .y = top + yOf(a), .w = cw - 6, .h = yOf(s[1] - s[0]) - 1 };
            f.box(b, .{ .radius = round.small, .exponent = round.curve, .fill = pal.hot.withAlpha(0.22), .border = .{ .width = 1, .color = pal.hot } });
            var p: [20]u8 = undefined;
            var q: [20]u8 = undefined;
            _ = f.put(style(.medium, 12), f.fmt("{s} to {s}", .{ when.clock(civil.secondOf(a), d.twelve, &p), when.clock(civil.secondOf(s[1]), d.twelve, &q) }), b.x + 8, b.y + 10, .left, b.w - 10, pal.ink);
        };
        // Now.
        if (today >= monday and today < monday + 7) {
            const x = left + cw * @as(f32, @floatFromInt(today - monday));
            const y = top + yOf(civil.secondOf(d.now(f)));
            f.element("now", 0);
            f.box(.{ .x = x, .y = f.snap(y) - 0.5, .w = cw, .h = 1.5 }, .{ .fill = pal.hot });
            f.circle(x, y, 3.5, pal.hot);
        }
        f.scrollEnd("hours", &w.scroll, area, high);
        return did;
    }
};
fn yOf(second: i64) f32 {
    return @as(f32, @floatFromInt(second)) / 3600 * hour_high;
}
fn pulled(x: [2]i64) bool {
    return @abs(x[1] - x[0]) >= quarter / 2;
}
/// From one quarter of an hour to another, whichever way it was drawn.
fn span(x: [2]i64) [2]i64 {
    const a = @divFloor(@min(x[0], x[1]), quarter) * quarter;
    const b = @divFloor(@max(x[0], x[1]) + quarter - 1, quarter) * quarter;
    return .{ a, @max(b, a + quarter) };
}

/// True: it was pressed.
fn block(f: *Frame, d: *const planner.Desk, n: u64, o: *const Occurrence, b: Rect) bool {
    const pal = &f.pal;
    const p = f.pressWith("block", n, b, .{ .tab = false });
    if (o.entry.kind == .todo) {
        app_mod.chipOf(f, "block", n, o, .{ .x = b.x, .y = b.y, .w = b.w, .h = chip - 2 }, p);
        return p.hit;
    }
    const tone = planner.toneOf(o.row.file.?.list).on(pal);
    f.element("block", n);
    f.box(b, .{ .radius = round.small, .exponent = round.curve, .fill = app_mod.groundOf(f, tone) });
    if (p.over) f.box(b, .{ .radius = round.small, .exponent = round.curve, .fill = if (p.down) pal.button else pal.over });
    f.box(.{ .x = b.x + 3, .y = b.y + 3, .w = 3, .h = b.h - 6 }, .{ .radius = 1.5, .fill = tone });
    f.clip(b);
    defer f.unclip();
    const x = b.x + 11;
    const room = b.w - 14;
    const title = style(.medium, 12.5);
    const words = if (o.entry.title.len > 0) o.entry.title else "No title";
    // One line has its middle in a low one.
    const first = if (b.h < 24) b.y + b.h / 2 else b.y + 12;
    // In a narrow one a name isn't broken into pieces, and dots would be all there is: it goes as far as it goes.
    if (room < narrow) {
        _ = f.put(title, words, x, first, .left, null, pal.ink);
        return p.hit;
    }
    const may: usize = @intFromFloat(std.math.clamp(@floor((b.h - 18) / 15), 1, 4));
    const lines = f.wrapped(title, words, x, first, room, 15, may, pal.ink);
    const y = first + 15 * lines;
    if (y + 7 > b.bottom()) return p.hit;
    var out: [120]u8 = undefined;
    var w: std.Io.Writer = .fixed(&out);
    agenda.words.event(&w, o, civil.dayOf(o.start), d.twelve) catch {};
    _ = f.put(style(.text, 11.5), w.buffered(), x, y, .left, room, pal.sub);
    if (o.entry.place.len > 0 and y + 22 <= b.bottom()) _ = f.put(style(.text, 11.5), o.entry.place, x, y + 15, .left, room, pal.sub);
    return p.hit;
}
