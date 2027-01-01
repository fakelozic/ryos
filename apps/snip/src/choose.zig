//! Choosing what of the frozen screen becomes the picture: an area, one window, all of it, or the colour of one pixel. Here
//! is what hand and keys do to that; nothing in here knows of Wayland or draws.
//!
//! The ways are GNOME's. How an area is drawn, pulled, moved and looked at closely is KDE's.
//!
//! All places are in pixels of the screen: a picture is cut between them.

const std = @import("std");
const zui = @import("zui");
const Key = zui.input.Key;

pub const Way = enum { area, window, screen, colour };

/// Pixels from `x0` up to, but not with, `x1`.
pub const Area = struct {
    x0: i32 = 0,
    y0: i32 = 0,
    x1: i32 = 0,
    y1: i32 = 0,

    pub fn of(x: i32, y: i32, w: i32, h: i32) Area {
        return .{ .x0 = x, .y0 = y, .x1 = x +| w, .y1 = y +| h };
    }
    pub fn width(r: Area) i32 {
        return r.x1 - r.x0;
    }
    pub fn height(r: Area) i32 {
        return r.y1 - r.y0;
    }
    pub fn empty(r: Area) bool {
        return r.x1 <= r.x0 or r.y1 <= r.y0;
    }
    pub fn holds(r: Area, p: [2]i32) bool {
        return p[0] >= r.x0 and p[0] < r.x1 and p[1] >= r.y0 and p[1] < r.y1;
    }
    pub fn meet(a: Area, b: Area) Area {
        const r: Area = .{ .x0 = @max(a.x0, b.x0), .y0 = @max(a.y0, b.y0), .x1 = @min(a.x1, b.x1), .y1 = @min(a.y1, b.y1) };
        return if (r.empty()) .{} else r;
    }
    fn moved(r: Area, x: i32, y: i32) Area {
        return .{ .x0 = r.x0 + x, .y0 = r.y0 + y, .x1 = r.x1 + x, .y1 = r.y1 + y };
    }
};

/// The sides of an area that are held.
pub const Sides = packed struct {
    left: bool = false,
    right: bool = false,
    top: bool = false,
    bottom: bool = false,

    pub const none: Sides = .{};
    /// All of it moves.
    pub const all: Sides = .{ .left = true, .right = true, .top = true, .bottom = true };
};

pub const Window = struct { number: u32, place: Area, round: bool = false, in_use: bool = false };

/// What a press or a key came to.
pub const Did = enum { nothing, something, take, leave };

/// So near a corner or an edge takes it, in units.
const near_corner = 11;
const near_edge = 7;
/// A hand that clicks may shake so far.
const shake = 3;
/// How far the arrow keys go.
const step = 10;
/// Two clicks within this are one that takes it.
const twice = 400 * std.time.ns_per_ms;

pub const Choose = struct {
    way: Way = .area,
    size: [2]i32 = .{ 0, 0 },
    /// Pixels to a unit.
    per: f32 = 1,
    /// From the back to the front.
    windows: []const Window = &.{},

    area: ?Area = null,
    drag: ?Drag = null,
    /// The window that would be taken: its place in `windows`.
    window: ?usize = null,
    clicked: ?struct { at: u64, spot: [2]i32 } = null,
    /// Shift shows closely what the mouse is on.
    close: bool = false,
    /// The pixel that is meant: the one under the mouse, until the arrow keys go on from there.
    spot: [2]i32 = .{ 0, 0 },

    const Drag = struct { sides: Sides, from: [2]i32, start: ?Area, moved: bool = false };

    pub fn px(c: *const Choose, units: f32) i32 {
        return @max(1, @as(i32, @intFromFloat(@round(units * c.per))));
    }
    pub fn whole(c: *const Choose) Area {
        return .of(0, 0, c.size[0], c.size[1]);
    }

    /// What would be taken now.
    pub fn chosen(c: *const Choose) ?Area {
        return switch (c.way) {
            .area => c.area,
            .window => if (c.window) |i| c.windows[i].place.meet(c.whole()) else null,
            .screen => c.whole(),
            .colour => .of(c.spot[0], c.spot[1], 1, 1),
        };
    }

    /// The moment is there: the window in use is the first choice.
    pub fn begin(c: *Choose, way: Way) void {
        c.window = for (c.windows, 0..) |w, i| {
            if (w.in_use) break i;
        } else null;
        c.way = way;
    }
    /// Goes over to another way.
    pub fn go(c: *Choose, way: Way) void {
        if (c.way == way or c.drag != null) return;
        c.way = way;
        if (way == .window) c.window = c.windowAt(c.spot) orelse c.window orelse if (c.windows.len > 0) c.windows.len - 1 else null;
    }

    pub fn windowAt(c: *const Choose, p: [2]i32) ?usize {
        var i = c.windows.len;
        while (i > 0) {
            i -= 1;
            if (c.windows[i].place.holds(p)) return i;
        }
        return null;
    }

    /// The sides that a press there would take, all of them to move it, or none.
    pub fn gripAt(c: *const Choose, p: [2]i32) Sides {
        const r = c.area orelse return .none;
        const corner = c.px(near_corner);
        const edge = c.px(near_edge);
        // The inside of a small one stays free, so that it can still be moved.
        const in = [2]i32{ @divFloor(r.width(), 4), @divFloor(r.height(), 4) };
        for ([_]i32{ corner, edge }, [_]bool{ true, false }) |far, both| {
            const left = p[0] >= r.x0 - far and p[0] <= r.x0 + @min(far, in[0]);
            const right = p[0] >= r.x1 - 1 - @min(far, in[0]) and p[0] <= r.x1 - 1 + far;
            const top = p[1] >= r.y0 - far and p[1] <= r.y0 + @min(far, in[1]);
            const bottom = p[1] >= r.y1 - 1 - @min(far, in[1]) and p[1] <= r.y1 - 1 + far;
            const g: Sides = .{ .left = left and !right, .right = right, .top = top and !bottom, .bottom = bottom };
            if ((left or right) and (top or bottom)) return g;
            if (!both and ((left or right) and p[1] >= r.y0 and p[1] < r.y1 or (top or bottom) and p[0] >= r.x0 and p[0] < r.x1)) return g;
        }
        return if (r.holds(p)) .all else .none;
    }

    pub fn cursor(c: *const Choose, p: [2]i32) zui.input.cursor.Shape {
        if (c.way == .colour) return .crosshair;
        if (c.way != .area) return .pointer;
        const g = if (c.drag) |d| d.sides else c.gripAt(p);
        if (g == Sides.none) return .crosshair;
        if (g == Sides.all) return .move;
        return if (!g.top and !g.bottom) .ew_resize else if (!g.left and !g.right) .ns_resize else if (g.top == g.left) .nwse_resize else .nesw_resize;
    }

    /// The mouse went there. `beside`: it is on none of our bars. True: something looks different.
    pub fn moved(c: *Choose, p: [2]i32, beside: bool) bool {
        const other = !std.meta.eql(c.spot, p);
        c.spot = p;
        const d = if (c.drag) |*d| d else {
            if (c.way == .window and beside) if (c.windowAt(p)) |i| if (c.window != i) {
                c.window = i;
                return true;
            };
            return other and (c.close or c.way == .colour);
        };
        const by = [2]i32{ p[0] - d.from[0], p[1] - d.from[1] };
        if (!d.moved and @max(@abs(by[0]), @abs(by[1])) < @as(u32, @intCast(c.px(shake)))) return false;
        d.moved = true;
        const start = d.start orelse Area{};
        const new = if (d.sides == Sides.none) between(d.from, p) else if (d.sides == Sides.all) c.inside(start.moved(by[0], by[1])) else c.pulled(start, d.sides, by);
        if (c.area != null and std.meta.eql(c.area.?, new)) return c.close;
        c.area = new;
        return true;
    }

    /// All pixels from the one to the other.
    fn between(a: [2]i32, b: [2]i32) Area {
        return .{ .x0 = @min(a[0], b[0]), .y0 = @min(a[1], b[1]), .x1 = @max(a[0], b[0]) + 1, .y1 = @max(a[1], b[1]) + 1 };
    }
    /// Pushed back onto the screen.
    fn inside(c: *const Choose, r: Area) Area {
        return r.moved(@max(0, -r.x0) + @min(0, c.size[0] - r.x1), @max(0, -r.y0) + @min(0, c.size[1] - r.y1));
    }
    fn pulled(c: *const Choose, r: Area, sides: Sides, by: [2]i32) Area {
        const x = along(r.x0, r.x1, sides.left, sides.right, by[0], c.size[0]);
        const y = along(r.y0, r.y1, sides.top, sides.bottom, by[1], c.size[1]);
        return .{ .x0 = x[0], .y0 = y[0], .x1 = x[1], .y1 = y[1] };
    }
    /// One side goes, and may go past the other one.
    fn along(from: i32, to: i32, first: bool, last: bool, by: i32, size: i32) [2]i32 {
        if (!first and !last) return .{ from, to };
        const stays = if (first) to else from;
        const goes = std.math.clamp((if (first) from else to) + by, 0, size);
        if (goes == stays) return if (stays == size) .{ size - 1, size } else .{ stays, stays + 1 };
        return .{ @min(stays, goes), @max(stays, goes) };
    }

    pub fn press(c: *Choose, now: u64) Did {
        const p = c.spot;
        const last = c.clicked;
        c.clicked = null;
        switch (c.way) {
            .area => {
                if (c.drag != null) return .nothing;
                const sides = c.gripAt(p);
                if (sides == Sides.all) {
                    const far: u32 = @intCast(c.px(5));
                    if (last) |l| if (now -| l.at < twice and @abs(p[0] - l.spot[0]) <= far and @abs(p[1] - l.spot[1]) <= far) return .take;
                    c.clicked = .{ .at = now, .spot = p };
                }
                c.drag = .{ .sides = sides, .from = p, .start = c.area };
                return .something;
            },
            .window => {
                c.window = c.windowAt(p) orelse return .nothing;
                return .take;
            },
            .screen, .colour => return .take,
        }
    }
    pub fn release(c: *Choose) void {
        const d = c.drag orelse return;
        c.drag = null;
        // A click beside the area lets go of it.
        if (!d.moved and d.sides == Sides.none) c.area = null;
    }
    pub fn secondary(c: *Choose) Did {
        // There is no bar with a cross to end it.
        if (c.way == .colour) return .leave;
        if (c.way != .area or c.drag != null or c.area == null) return .nothing;
        c.area = null;
        return .something;
    }
    /// Only what the hand is doing is taken back. False: it does nothing.
    pub fn undo(c: *Choose) bool {
        const d = c.drag orelse return false;
        c.drag = null;
        c.area = d.start;
        return true;
    }

    pub fn arrow(c: *Choose, k: Key, shift: bool, alt: bool) void {
        if (c.drag != null) return;
        if (c.way == .window) return c.next(k == .left or k == .up);
        const far = if (shift) 1 else c.px(step);
        const by: [2]i32 = switch (k) {
            .left => .{ -far, 0 },
            .right => .{ far, 0 },
            .up => .{ 0, -far },
            else => .{ 0, far },
        };
        if (c.way == .colour) {
            for (&c.spot, by, c.size) |*s, b, most| s.* = std.math.clamp(s.* + b, 0, @max(0, most - 1));
            return;
        }
        if (c.way != .area) return;
        const r = c.area orelse {
            // For those without a mouse: something to begin with.
            const w = @max(1, @divFloor(c.size[0], 4));
            const h = @max(1, @divFloor(c.size[1], 4));
            c.area = .of(@divFloor(c.size[0] - w, 2), @divFloor(c.size[1] - h, 2), w, h);
            return;
        };
        c.area = if (alt) .of(r.x0, r.y0, std.math.clamp(r.width() + by[0], 1, c.size[0] - r.x0), std.math.clamp(r.height() + by[1], 1, c.size[1] - r.y0)) else c.inside(r.moved(by[0], by[1]));
    }
    /// From the front to the back.
    pub fn next(c: *Choose, back: bool) void {
        const n = c.windows.len;
        if (c.way != .window or n == 0) return;
        const now = c.window orelse 0;
        c.window = if (back) (now + 1) % n else (now + n - 1) % n;
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────

const t = std.testing;

fn sample() Choose {
    return .{ .size = .{ 1000, 600 } };
}
fn dragged(c: *Choose, from: [2]i32, to: [2]i32) void {
    _ = c.moved(from, true);
    _ = c.press(0);
    _ = c.moved(to, true);
    c.release();
}

test "an area is drawn from any corner, and is exactly the pixels from the one to the other" {
    for ([_][2][2]i32{ .{ .{ 10, 20 }, .{ 109, 69 } }, .{ .{ 109, 69 }, .{ 10, 20 } }, .{ .{ 109, 20 }, .{ 10, 69 } } }) |x| {
        var c = sample();
        dragged(&c, x[0], x[1]);
        try t.expectEqual(Area{ .x0 = 10, .y0 = 20, .x1 = 110, .y1 = 70 }, c.area.?);
        try t.expect(c.drag == null);
    }
}

test "edges and corners are pulled, past the other side too, and never off the screen" {
    var c = sample();
    c.area = .of(100, 100, 200, 200);
    dragged(&c, .{ 100, 200 }, .{ 50, 250 });
    try t.expectEqual(Area.of(50, 100, 250, 200), c.area.?);
    dragged(&c, .{ 299, 299 }, .{ 2000, 2000 });
    try t.expectEqual(Area{ .x0 = 50, .y0 = 100, .x1 = 1000, .y1 = 600 }, c.area.?);
    // The right side over to the left of the left one.
    dragged(&c, .{ 999, 300 }, .{ 20, 300 });
    try t.expectEqual(@as(i32, 50), c.area.?.x1);
    try t.expectEqual(@as(i32, 21), c.area.?.x0);
    // Never nothing.
    c.area = .of(100, 100, 50, 50);
    dragged(&c, .{ 149, 125 }, .{ 99, 125 });
    try t.expectEqual(@as(i32, 1), c.area.?.width());
    c.area = .of(900, 500, 100, 100);
    dragged(&c, .{ 900, 550 }, .{ 1000, 550 });
    try t.expectEqual(Area{ .x0 = 999, .y0 = 500, .x1 = 1000, .y1 = 600 }, c.area.?);
}

test "the whole area moves and stays on the screen, a click beside it lets go, and the hand is taken back" {
    var c = sample();
    c.area = .of(100, 100, 200, 200);
    dragged(&c, .{ 200, 200 }, .{ 900, 100 });
    try t.expectEqual(Area.of(800, 0, 200, 200), c.area.?);
    _ = c.moved(.{ 850, 50 }, true);
    _ = c.press(0);
    _ = c.moved(.{ 500, 400 }, true);
    try t.expect(c.undo() and !c.undo());
    try t.expectEqual(Area.of(800, 0, 200, 200), c.area.?);
    // A shaking hand is a click.
    dragged(&c, .{ 300, 400 }, .{ 301, 401 });
    try t.expectEqual(null, c.area);
    _ = c.press(0);
    _ = c.moved(.{ 500, 500 }, true);
    try t.expect(c.undo());
    try t.expectEqual(null, c.area);
}

test "two clicks in it take it, slow ones or ones far from each other don't" {
    var c = sample();
    c.area = .of(100, 100, 200, 200);
    _ = c.moved(.{ 200, 200 }, true);
    for ([_]struct { u64, i32, Did }{ .{ 300, 2, .take }, .{ 500, 0, .something }, .{ 100, 30, .something } }) |x| {
        c.clicked = null;
        try t.expectEqual(.something, c.press(std.time.ns_per_s));
        c.release();
        _ = c.moved(.{ 200 + x[1], 200 }, true);
        try t.expectEqual(x[2], c.press(std.time.ns_per_s + x[0] * std.time.ns_per_ms));
        c.release();
        _ = c.moved(.{ 200, 200 }, true);
    }
}

test "the window in front is taken, Tab goes through them, and beside all of them nothing is" {
    var c = sample();
    c.windows = &.{ .{ .number = 7, .place = .of(0, 0, 500, 500) }, .{ .number = 8, .place = .of(400, 400, 700, 300), .in_use = true }, .{ .number = 9, .place = .of(450, 450, 20, 20) } };
    c.begin(.window);
    try t.expectEqual(@as(?usize, 1), c.window);
    _ = c.moved(.{ 455, 455 }, true);
    try t.expectEqual(@as(?usize, 2), c.window);
    // Over our bar the choice stays.
    _ = c.moved(.{ 10, 10 }, false);
    try t.expectEqual(@as(?usize, 2), c.window);
    c.next(false);
    try t.expectEqual(@as(?usize, 1), c.window);
    c.next(true);
    c.next(true);
    try t.expectEqual(@as(?usize, 0), c.window);
    c.window = 1;
    // What of it is off the screen isn't there.
    try t.expectEqual(Area{ .x0 = 400, .y0 = 400, .x1 = 1000, .y1 = 600 }, c.chosen().?);
    _ = c.moved(.{ 900, 20 }, true);
    try t.expectEqual(.nothing, c.press(0));
    c.windows = &.{};
    c.begin(.window);
    try t.expectEqual(null, c.chosen());
    c.next(true);
}

test "the arrow keys make an area, move it, change its size, and go from pixel to pixel for a colour" {
    var c = sample();
    c.arrow(.left, false, false);
    try t.expectEqual(Area.of(375, 225, 250, 150), c.area.?);
    c.arrow(.left, false, false);
    c.arrow(.up, true, false);
    try t.expectEqual(Area.of(365, 224, 250, 150), c.area.?);
    c.arrow(.right, false, true);
    try t.expectEqual(Area.of(365, 224, 260, 150), c.area.?);
    for (0..200) |_| c.arrow(.down, false, true);
    for (0..200) |_| c.arrow(.up, false, true);
    try t.expectEqual(@as(i32, 1), c.area.?.height());
    c.go(.colour);
    c.spot = .{ 5, 5 };
    c.arrow(.left, false, false);
    c.arrow(.down, true, false);
    try t.expectEqual([2]i32{ 0, 6 }, c.spot);
    try t.expectEqual(.leave, c.secondary());
}
