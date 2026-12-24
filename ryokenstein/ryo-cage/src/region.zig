//! Rectangles and sets of them. A `Region` is a list of rectangles that never overlap, so adding
//! up areas and drawing each part once are both simple.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A rectangle from (x0, y0) up to, not including, (x1, y1).
pub const Rect = struct {
    x0: i32 = 0,
    y0: i32 = 0,
    x1: i32 = 0,
    y1: i32 = 0,

    /// From a corner and a size. A side past the range is cut, never wrapped: apps send any number.
    pub fn of(x: i32, y: i32, w: i32, h: i32) Rect {
        return .{ .x0 = x, .y0 = y, .x1 = x +| @max(w, 0), .y1 = y +| @max(h, 0) };
    }

    pub fn empty(r: Rect) bool {
        return r.x1 <= r.x0 or r.y1 <= r.y0;
    }

    pub fn width(r: Rect) i32 {
        return r.x1 -| r.x0;
    }

    pub fn height(r: Rect) i32 {
        return r.y1 -| r.y0;
    }

    pub fn intersect(a: Rect, b: Rect) Rect {
        const r: Rect = .{ .x0 = @max(a.x0, b.x0), .y0 = @max(a.y0, b.y0), .x1 = @min(a.x1, b.x1), .y1 = @min(a.y1, b.y1) };
        return if (r.empty()) .{} else r;
    }

    /// The smallest rectangle around both.
    pub fn around(a: Rect, b: Rect) Rect {
        if (a.empty()) return b;
        if (b.empty()) return a;
        return .{ .x0 = @min(a.x0, b.x0), .y0 = @min(a.y0, b.y0), .x1 = @max(a.x1, b.x1), .y1 = @max(a.y1, b.y1) };
    }

    pub fn has(r: Rect, x: i32, y: i32) bool {
        return x >= r.x0 and x < r.x1 and y >= r.y0 and y < r.y1;
    }

    pub fn covers(a: Rect, b: Rect) bool {
        return b.empty() or (a.x0 <= b.x0 and a.y0 <= b.y0 and a.x1 >= b.x1 and a.y1 >= b.y1);
    }

    pub fn moved(r: Rect, dx: i32, dy: i32) Rect {
        return .{ .x0 = r.x0 +| dx, .y0 = r.y0 +| dy, .x1 = r.x1 +| dx, .y1 = r.y1 +| dy };
    }

    pub fn area(r: Rect) u64 {
        if (r.empty()) return 0;
        return @as(u64, @intCast(@as(i64, r.x1) - r.x0)) * @as(u64, @intCast(@as(i64, r.y1) - r.y0));
    }
};

pub const Region = struct {
    list: std.ArrayList(Rect) = .empty,

    /// The most rectangles one region keeps. An app that sends more gets an error or a rougher
    /// region, so it can't make the whole desktop slow.
    pub const max_rects = 1024;

    pub fn deinit(g: *Region, gpa: Allocator) void {
        g.list.deinit(gpa);
        g.* = .{};
    }

    pub fn rects(g: *const Region) []const Rect {
        return g.list.items;
    }

    pub fn empty(g: *const Region) bool {
        return g.list.items.len == 0;
    }

    pub fn clear(g: *Region) void {
        g.list.clearRetainingCapacity();
    }

    pub fn add(g: *Region, gpa: Allocator, r: Rect) Allocator.Error!void {
        if (r.empty()) return;
        for (g.list.items) |have| if (have.covers(r)) return;
        // Room first, so running out of memory never leaves a region with holes.
        try g.list.ensureUnusedCapacity(gpa, 1 + 3 * g.list.items.len);
        g.cut(r);
        g.list.appendAssumeCapacity(r);
    }

    pub fn subtract(g: *Region, gpa: Allocator, r: Rect) Allocator.Error!void {
        if (r.empty() or g.empty()) return;
        try g.list.ensureUnusedCapacity(gpa, 3 * g.list.items.len);
        g.cut(r);
    }

    /// Takes `r` out. Each rectangle it touches leaves at most four pieces around it.
    fn cut(g: *Region, r: Rect) void {
        var i = g.list.items.len;
        while (i > 0) {
            i -= 1;
            const have = g.list.items[i];
            const hit = have.intersect(r);
            if (hit.empty()) continue;
            _ = g.list.swapRemove(i);
            const pieces = [4]Rect{
                .{ .x0 = have.x0, .y0 = have.y0, .x1 = have.x1, .y1 = hit.y0 },
                .{ .x0 = have.x0, .y0 = hit.y1, .x1 = have.x1, .y1 = have.y1 },
                .{ .x0 = have.x0, .y0 = hit.y0, .x1 = hit.x0, .y1 = hit.y1 },
                .{ .x0 = hit.x1, .y0 = hit.y0, .x1 = have.x1, .y1 = hit.y1 },
            };
            for (pieces) |p| if (!p.empty()) g.list.appendAssumeCapacity(p);
        }
    }

    /// The smallest rectangle around all of it.
    pub fn bounds(g: *const Region) Rect {
        var all: Rect = .{};
        for (g.list.items) |r| all = all.around(r);
        return all;
    }

    /// Many small parts cost more than one larger one. Only for "what must be drawn again", where
    /// too much is safe.
    pub fn roughen(g: *Region, most: usize) void {
        if (g.list.items.len <= most) return;
        g.list.items[0] = g.bounds();
        g.list.items.len = 1;
    }

    /// The same where too much is wrong: only the largest parts are kept.
    pub fn thin(g: *Region, most: usize) void {
        if (g.list.items.len <= most) return;
        std.mem.sort(Rect, g.list.items, {}, struct {
            fn larger(_: void, a: Rect, b: Rect) bool {
                return a.area() > b.area();
            }
        }.larger);
        g.list.items.len = most;
    }

    pub fn has(g: *const Region, x: i32, y: i32) bool {
        for (g.list.items) |r| if (r.has(x, y)) return true;
        return false;
    }

    pub fn copyFrom(g: *Region, gpa: Allocator, other: *const Region) Allocator.Error!void {
        g.clear();
        try g.list.appendSlice(gpa, other.list.items);
    }
};

test "a region matches a plain grid of dots, whatever is added and taken" {
    const gpa = std.testing.allocator;
    var random = std.Random.DefaultPrng.init(7);
    const rnd = random.random();
    for (0..200) |_| {
        var grid: [32][32]bool = @splat(@splat(false));
        var g: Region = .{};
        defer g.deinit(gpa);
        for (0..20) |_| {
            const r: Rect = .of(rnd.intRangeAtMost(i32, -4, 30), rnd.intRangeAtMost(i32, -4, 30), rnd.intRangeAtMost(i32, 0, 20), rnd.intRangeAtMost(i32, 0, 20));
            const on = rnd.boolean();
            if (on) try g.add(gpa, r) else try g.subtract(gpa, r);
            for (&grid, 0..) |*row, y| for (row, 0..) |*dot, x| {
                if (r.has(@intCast(x), @intCast(y))) dot.* = on;
            };
        }
        for (g.rects(), 0..) |a, i| for (g.rects()[i + 1 ..]) |b| try std.testing.expect(a.intersect(b).empty());
        for (grid, 0..) |row, y| for (row, 0..) |dot, x| try std.testing.expectEqual(dot, g.has(@intCast(x), @intCast(y)));
    }
}

test "huge and negative sizes are cut, not wrapped" {
    const big = std.math.maxInt(i32);
    try std.testing.expect(Rect.of(5, 5, -3, 10).empty());
    try std.testing.expectEqual(big, Rect.of(big - 1, 0, big, 1).x1);
    try std.testing.expect(Rect.of(-big, -big, big, big).area() > 0);
}
