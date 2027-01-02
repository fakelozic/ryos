//! A small month to choose a day in.

const std = @import("std");
const frame = @import("frame");
const shared = frame.shared;
const civil = shared.civil;
const Frame = frame.Frame;
const Rect = frame.Rect;
const style = frame.style;

pub const Month = struct {
    year: i32,
    month: u8,

    pub fn of(day: i32) Month {
        const d = civil.fromDays(day);
        return .{ .year = d.year, .month = d.month };
    }
    pub fn step(m: Month, by: i32) Month {
        const n = m.year * 12 + m.month - 1 + by;
        return .{ .year = @divFloor(n, 12), .month = @intCast(@mod(n, 12) + 1) };
    }
    pub fn first(m: Month) i32 {
        return civil.toDays(.{ .year = m.year, .month = m.month, .day = 1 });
    }
    /// The Monday its first week begins with.
    pub fn from(m: Month) i32 {
        return m.first() - civil.weekday(m.first());
    }
    pub fn has(m: Month, day: i32) bool {
        return day >= m.first() and day < m.step(1).first();
    }
    /// Over how many weeks it goes: four to six.
    pub fn weeks(m: Month) i32 {
        return @divFloor(m.step(1).first() - m.from() + 6, 7);
    }
    pub fn name(m: Month) []const u8 {
        return civil.month_names[m.month - 1];
    }
};

pub const head_high = 24;
/// Always the same height, so that nothing below it moves from one month to the next.
pub fn height(step: f32) f32 {
    return head_high + 6 * step;
}

pub const Marks = struct {
    today: i32,
    picked: ?i32 = null,
    /// Days that belong together, such as the week that is shown.
    span: ?[2]i32 = null,
    /// Days with something on them have a dot: a yes or no for each from `busy_from` on.
    busy: []const bool = &.{},
    busy_from: i32 = 0,
    /// The days of other months are left out.
    only: bool = false,
};
/// Its days in `w`, each line `step` high. Gives the one that was pressed.
pub fn days(f: *Frame, name: []const u8, m: Month, x: f32, y: f32, w: f32, step: f32, marks: Marks) ?i32 {
    const cell = w / 7;
    const pal = &f.pal;
    f.element(name, 0);
    for (0..7) |i| _ = f.put(style(.text, 11.5), civil.day_names[i][0..1], x + cell * (@as(f32, @floatFromInt(i)) + 0.5), y + 10, .middle, null, pal.sub);
    var got: ?i32 = null;
    var day = m.from();
    if (marks.span) |s| if (s[0] >= day and s[0] < day + 7 * m.weeks()) {
        const line: f32 = @floatFromInt(@divFloor(s[0] - day, 7));
        f.box(.{ .x = x, .y = y + head_high + line * step + 1, .w = w, .h = step - 2 }, .{ .radius = frame.look.round.button, .exponent = frame.look.round.curve, .fill = pal.sel });
    };
    for (0..@intCast(m.weeks())) |line| for (0..7) |i| {
        defer day += 1;
        if (marks.only and !m.has(day)) continue;
        const r: Rect = .{ .x = x + cell * @as(f32, @floatFromInt(i)), .y = y + head_high + step * @as(f32, @floatFromInt(line)), .w = cell, .h = step };
        const p = f.pressWith(name, @intCast(day), r, .{ .tab = false });
        if (p.hit) got = day;
        const cx = r.x + cell / 2;
        const mid = r.y + step / 2;
        const half = @min(cell, step) / 2 - 0.5;
        const picked = marks.picked == day;
        f.element(name, @intCast(day));
        if (picked) f.circle(cx, mid, half, pal.hot) else if (p.over) f.circle(cx, mid, half, if (p.down) pal.button else pal.over);
        const ink = if (picked) pal.hot_ink else if (day == marks.today) pal.hot else if (m.has(day)) pal.txt else pal.dim.withAlpha(0.6);
        _ = f.put(style(if (picked or day == marks.today) .strong else .text, 12.5), f.fmt("{d}", .{civil.fromDays(day).day}), cx, mid, .middle, null, ink);
        const n = day - marks.busy_from;
        if (n >= 0 and n < marks.busy.len and marks.busy[@intCast(n)]) f.circle(cx, mid + 9, 1.5, if (picked) pal.hot_ink else pal.hot);
    };
    return got;
}

test "months, and how many weeks they touch" {
    const t = std.testing;
    const jan: Month = .{ .year = 2027, .month = 1 };
    try t.expectEqual(5, jan.weeks());
    try t.expectEqual(4, (Month{ .year = 2027, .month = 2 }).weeks());
    try t.expectEqual(6, (Month{ .year = 2027, .month = 5 }).weeks());
    try t.expectEqual(Month{ .year = 2026, .month = 12 }, jan.step(-1));
    try t.expectEqual(Month{ .year = 2028, .month = 2 }, jan.step(13));
}
