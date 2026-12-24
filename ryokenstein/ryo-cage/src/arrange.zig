//! Where windows go: free places that may overlap, halves and quarters of the screen, and what a
//! drag to an edge means. The rules are KDE's. Only numbers in here, no windows: another way to
//! arrange them can stand beside this one.

const std = @import("std");
const Rect = @import("region.zig").Rect;

/// Sides of a rectangle. As a tile: which half or quarter of the screen.
pub const Edges = packed struct(u4) {
    left: bool = false,
    right: bool = false,
    top: bool = false,
    bottom: bool = false,

    pub fn none(e: Edges) bool {
        return @as(u4, @bitCast(e)) == 0;
    }

    pub fn all(e: Edges) bool {
        return ~@as(u4, @bitCast(e)) == 0;
    }

    pub fn with(a: Edges, b: Edges) Edges {
        return @bitCast(@as(u4, @bitCast(a)) | @as(u4, @bitCast(b)));
    }

    pub fn without(a: Edges, b: Edges) Edges {
        return @bitCast(@as(u4, @bitCast(a)) & ~@as(u4, @bitCast(b)));
    }

    fn across(e: Edges) Edges {
        return .{ .left = e.right, .right = e.left, .top = e.bottom, .bottom = e.top };
    }

    /// The sides of a tile that lie on the screen's edge.
    pub fn outer(tile: Edges) Edges {
        return .{
            .left = !tile.right,
            .right = !tile.left,
            .top = !tile.bottom,
            .bottom = !tile.top,
        };
    }
};

/// Where the halves meet, as parts of the screen: across, down.
pub const Split = [2]f64;
pub const even: Split = .{ 0.5, 0.5 };
/// No half gets smaller than this part of the screen.
const least_part = 0.15;

/// The place of a half or a quarter.
pub fn zone(tile: Edges, area: Rect, split: Split) Rect {
    const x = area.x0 + part(area.width(), split[0]);
    const y = area.y0 + part(area.height(), split[1]);
    return .{
        .x0 = if (tile.right) x else area.x0,
        .y0 = if (tile.bottom) y else area.y0,
        .x1 = if (tile.left) x else area.x1,
        .y1 = if (tile.top) y else area.y1,
    };
}

fn part(of: i32, share: f64) i32 {
    return @intFromFloat(@round(@as(f64, @floatFromInt(of)) * share));
}

/// What a tile becomes when a key asks for one side more. A half goes to the other side, or becomes
/// a quarter; a quarter grows to a half when asked for the side it isn't on.
pub fn combine(tile: Edges, side: Edges) Edges {
    const across = tile.left or tile.right;
    const down = tile.top or tile.bottom;
    const other = side.across();
    if (across != down) return tile.without(other).with(side);
    const opposite = @as(u4, @bitCast(tile)) & @as(u4, @bitCast(other)) != 0;
    return if (opposite) tile.without(other) else tile.with(side);
}

pub const Drop = union(enum) { maximize, tile: Edges };

/// What it means to let go of a dragged window with the mouse at (x, y). Null: it stays there.
pub fn dropAt(x: f64, y: f64, area: Rect) ?Drop {
    const x0: f64 = @floatFromInt(area.x0);
    const x1: f64 = @floatFromInt(area.x1);
    const y0: f64 = @floatFromInt(area.y0);
    const y1: f64 = @floatFromInt(area.y1);
    var tile: Edges = .{};
    if (x <= x0 + 20) tile.left = true else if (x >= x1 - 20) tile.right = true;
    if (tile.none()) return if (y <= y0 + 5) .maximize else null;
    const corner = (y1 - y0) / 4;
    if (y <= y0 + corner) tile.top = true else if (y >= y1 - corner) tile.bottom = true;
    return .{ .tile = tile };
}

/// Smallest and largest, 0 for "any".
pub const Limits = struct {
    min: [2]i32 = .{ 0, 0 },
    max: [2]i32 = .{ 0, 0 },

    pub fn fixed(l: Limits) bool {
        return l.max[0] != 0 and l.max[1] != 0 and l.max[0] <= l.min[0] and l.max[1] <= l.min[1];
    }

    pub fn clamp(l: Limits, wh: [2]i32) [2]i32 {
        var out: [2]i32 = undefined;
        for (&out, wh, l.min, l.max, [2]i32{ 80, 40 }) |*o, v, min, max, least| {
            // Even an app that allows less must stay large enough to be caught again.
            o.* = @max(if (max > 0) @min(v, max) else v, min, if (max > 0) @min(least, max) else least);
        }
        return out;
    }
};

/// A maximized window: all of the area, but no larger than its app allows. Then it stays where it was
/// from left to right, or goes into the middle, and starts at the top.
pub fn fill(area: Rect, max: [2]i32, was: ?Rect) Rect {
    const w = if (max[0] > 0) @min(max[0], area.width()) else area.width();
    const h = if (max[1] > 0) @min(max[1], area.height()) else area.height();
    const x = if (was) |r| r.x0 +| @divFloor(r.width() - w, 2) else area.x0 + @divFloor(area.width() - w, 2);
    return .of(std.math.clamp(x, area.x0, area.x1 - w), area.y0, w, h);
}

/// A window pulled at some of its sides. `limits` are for the whole window, title bar and all.
pub fn pull(from: Rect, sides: Edges, by: [2]i32, limits: Limits) Rect {
    const dx = if (sides.left) 0 -| by[0] else if (sides.right) by[0] else 0;
    const dy = if (sides.top) 0 -| by[1] else if (sides.bottom) by[1] else 0;
    const wh = limits.clamp(.{ from.width() +| dx, from.height() +| dy });
    return stay(from, sides, wh);
}

/// `from` with another size: the sides opposite the pulled ones stay where they are.
pub fn stay(from: Rect, sides: Edges, wh: [2]i32) Rect {
    const x = if (sides.left) from.x1 -| wh[0] else from.x0;
    const y = if (sides.top) from.y1 -| wh[1] else from.y0;
    return .of(x, y, wh[0], wh[1]);
}

/// Where the halves meet after the inner side of a tile was pulled to (x, y).
pub fn resplit(split: Split, tile: Edges, sides: Edges, at: [2]f64, area: Rect) Split {
    var out = split;
    const w: f64 = @floatFromInt(@max(1, area.width()));
    const h: f64 = @floatFromInt(@max(1, area.height()));
    if ((tile.left and sides.right) or (tile.right and sides.left)) out[0] = (at[0] - @as(f64, @floatFromInt(area.x0))) / w;
    if ((tile.top and sides.bottom) or (tile.bottom and sides.top)) out[1] = (at[1] - @as(f64, @floatFromInt(area.y0))) / h;
    for (&out) |*v| v.* = std.math.clamp(v.*, least_part, 1 - least_part);
    return out;
}

/// Whether the pulled sides are all where this tile meets another one.
pub fn meets(tile: Edges, sides: Edges) bool {
    return !tile.none() and !sides.none() and @as(u4, @bitCast(sides)) & @as(u4, @bitCast(tile.outer())) == 0;
}

/// So near, a dragged window sticks to the screen's edge or to another window.
const sticky = 10;

/// Where a window dragged to `r` really goes.
pub fn stick(r: Rect, area: Rect, others: []const Rect) [2]i32 {
    var x: Best = .{ .at = r.x0 };
    var y: Best = .{ .at = r.y0 };
    x.offer(area.x0, r.x0);
    x.offer(area.x1 -| r.width(), r.x0);
    y.offer(area.y0, r.y0);
    y.offer(area.y1 -| r.height(), r.y0);
    for (others) |o| {
        // Only one that is beside it, not somewhere far above or below.
        if (r.y0 < o.y1 +| sticky and o.y0 < r.y1 +| sticky) {
            x.offer(o.x1, r.x0);
            x.offer(o.x0 -| r.width(), r.x0);
        }
        if (r.x0 < o.x1 +| sticky and o.x0 < r.x1 +| sticky) {
            y.offer(o.y1, r.y0);
            y.offer(o.y0 -| r.height(), r.y0);
        }
    }
    return .{ x.at, y.at };
}

const Best = struct {
    at: i32,
    away: u32 = sticky + 1,

    fn offer(b: *Best, to: i32, from: i32) void {
        const away = @abs(to -| from);
        if (away < b.away) b.* = .{ .at = to, .away = away };
    }
};

/// A dragged window always leaves something to catch it by.
pub fn reachable(r: Rect, area: Rect) [2]i32 {
    const w = @min(100, r.width());
    const h = @min(30, r.height());
    return .{
        std.math.clamp(r.x0, area.x0 -| r.width() +| w, @max(area.x0 -| r.width() +| w, area.x1 -| w)),
        std.math.clamp(r.y0, area.y0 -| r.height() +| h, @max(area.y0 -| r.height() +| h, area.y1 -| h)),
    };
}

/// Which sides a press at (x, y) in a window of this size means, for the whole-window grip.
pub fn gripAt(x: f64, y: f64, wh: [2]i32) Edges {
    const w: f64 = @floatFromInt(wh[0]);
    const h: f64 = @floatFromInt(wh[1]);
    var e: Edges = .{ .left = x < w / 3, .right = x >= w * 2 / 3, .top = y < h / 3, .bottom = y >= h * 2 / 3 };
    if (e.none()) {
        e.left = x < w / 2;
        e.right = !e.left;
    }
    return e;
}

/// Which sides a press just outside of a window of this size means, at most `reach` away. Near a
/// corner it is both.
pub fn edgeAt(x: f64, y: f64, wh: [2]i32, reach: i32) Edges {
    const w: f64 = @floatFromInt(wh[0]);
    const h: f64 = @floatFromInt(wh[1]);
    const far: f64 = @floatFromInt(reach);
    if (x < -far or y < -far or x >= w + far or y >= h + far) return .{};
    if (x >= 0 and y >= 0 and x < w and y < h) return .{};
    const near = far * 2.5;
    return .{
        .left = x < @min(near, w / 3),
        .right = x >= w - @min(near, w / 3),
        .top = y < @min(near, h / 3),
        .bottom = y >= h - @min(near, h / 3),
    };
}

const t = std.testing;
const left: Edges = .{ .left = true };
const right: Edges = .{ .right = true };
const top: Edges = .{ .top = true };
const bottom: Edges = .{ .bottom = true };

test "halves and quarters share the screen without a gap" {
    const area: Rect = .of(0, 10, 1001, 601);
    for ([_]Split{ even, .{ 0.3, 0.71 } }) |split| {
        var sum: u64 = 0;
        for ([_]Edges{ left.with(top), left.with(bottom), right.with(top), right.with(bottom) }) |q| sum += zone(q, area, split).area();
        try t.expectEqual(area.area(), sum);
        try t.expectEqual(zone(left, area, split).x1, zone(right, area, split).x0);
        try t.expectEqual(zone(top, area, split).y1, zone(bottom, area, split).y0);
        try t.expectEqual(area.height(), zone(left, area, split).height());
    }
    try t.expectEqual(area, zone(.{}, area, even));
}

test "keys go from half to half, to a quarter and back, as in KDE" {
    try t.expectEqual(left, combine(.{}, left));
    try t.expectEqual(left, combine(left, left));
    try t.expectEqual(right, combine(left, right));
    try t.expectEqual(left.with(top), combine(left, top));
    try t.expectEqual(top, combine(left.with(top), right));
    try t.expectEqual(left, combine(left.with(top), bottom));
    try t.expectEqual(bottom, combine(top, bottom));
    try t.expectEqual(left.with(top), combine(left.with(top), left));
}

test "the screen's edges snap where KDE's do" {
    const area: Rect = .of(0, 0, 1920, 1080);
    try t.expectEqual(null, dropAt(900, 500, area));
    try t.expectEqual(Drop.maximize, dropAt(900, 5, area).?);
    try t.expectEqual(null, dropAt(900, 6, area));
    try t.expectEqual(left, dropAt(20, 500, area).?.tile);
    try t.expectEqual(null, dropAt(21, 500, area));
    try t.expectEqual(right, dropAt(1919, 500, area).?.tile);
    try t.expectEqual(left.with(top), dropAt(0, 270, area).?.tile);
    try t.expectEqual(right.with(bottom), dropAt(1919, 1079, area).?.tile);
    // The bottom alone does nothing.
    try t.expectEqual(null, dropAt(900, 1079, area));
}

test "pulling a side moves only that side, and stops at the app's limits" {
    const from: Rect = .of(100, 100, 400, 300);
    try t.expectEqual(Rect.of(100, 100, 450, 300), pull(from, right, .{ 50, 70 }, .{}));
    try t.expectEqual(Rect.of(130, 100, 370, 300), pull(from, left, .{ 30, 70 }, .{}));
    try t.expectEqual(Rect.of(300, 300, 200, 100), pull(from, left.with(top), .{ 1000, 1000 }, .{ .min = .{ 200, 100 } }));
    try t.expectEqual(Rect.of(100, 100, 500, 310), pull(from, right.with(bottom), .{ 1000, 10 }, .{ .max = .{ 500, 0 } }));
    try t.expectEqual(@as(i32, 80), pull(from, right, .{ -5000, 0 }, .{}).width());
    try t.expect((Limits{ .min = .{ 50, 50 }, .max = .{ 50, 50 } }).fixed());
    try t.expect(!(Limits{ .max = .{ 50, 0 } }).fixed());
}

test "two halves share the line between them" {
    const area: Rect = .of(0, 0, 1000, 500);
    try t.expect(meets(left, right) and meets(left.with(top), right.with(bottom)) and !meets(left, left) and !meets(left, right.with(bottom)) and !meets(.{}, right));
    try t.expectEqual(Split{ 0.7, 0.5 }, resplit(even, left, right, .{ 700, 9 }, area));
    try t.expectEqual(Split{ 0.7, 0.5 }, resplit(even, right, left, .{ 700, 9 }, area));
    try t.expectEqual(Split{ 0.5, least_part }, resplit(even, top, bottom, .{ 700, 0 }, area));
}

test "a dragged window sticks to edges and neighbours, and can't get lost" {
    const area: Rect = .of(0, 0, 1000, 600);
    try t.expectEqual([2]i32{ 0, 0 }, stick(.of(7, -9, 200, 100), area, &.{}));
    try t.expectEqual([2]i32{ 800, 500 }, stick(.of(805, 492, 200, 100), area, &.{}));
    try t.expectEqual([2]i32{ 11, 300 }, stick(.of(11, 300, 200, 100), area, &.{}));
    const other: Rect = .of(400, 200, 100, 100);
    try t.expectEqual([2]i32{ 500, 250 }, stick(.of(508, 250, 200, 100), area, &.{other}));
    // Far below it, it doesn't.
    try t.expectEqual([2]i32{ 508, 450 }, stick(.of(508, 450, 200, 100), area, &.{other}));
    try t.expectEqual([2]i32{ -100, 570 }, reachable(.of(-5000, 5000, 200, 100), area));
    try t.expectEqual([2]i32{ 900, -70 }, reachable(.of(5000, -5000, 200, 100), area));
}

test "a window is gripped at the side nearest to the mouse" {
    try t.expectEqual(left.with(top), gripAt(10, 10, .{ 300, 300 }));
    try t.expectEqual(right, gripAt(290, 150, .{ 300, 300 }));
    try t.expectEqual(bottom, gripAt(150, 290, .{ 300, 300 }));
    try t.expectEqual(left, gripAt(140, 150, .{ 300, 300 }));
}

test "a window is pulled at its edge from just outside" {
    try t.expect(edgeAt(150, 150, .{ 300, 300 }, 8).none());
    try t.expect(edgeAt(-9, 150, .{ 300, 300 }, 8).none());
    try t.expectEqual(left, edgeAt(-8, 150, .{ 300, 300 }, 8));
    try t.expectEqual(right, edgeAt(300, 150, .{ 300, 300 }, 8));
    try t.expectEqual(left.with(top), edgeAt(-3, 12, .{ 300, 300 }, 8));
    try t.expectEqual(bottom, edgeAt(150, 307, .{ 300, 300 }, 8));
    try t.expectEqual(right.with(bottom), edgeAt(290, 305, .{ 300, 300 }, 8));
}
