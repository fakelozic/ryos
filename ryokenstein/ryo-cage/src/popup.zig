//! Where a menu goes. The app describes it (an `xdg_positioner`): a rectangle in its window, on
//! which side of it the menu opens, and what may be done when it doesn't fit on the screen: open
//! to the other side, move along, or get smaller.

const std = @import("std");
const p = @import("zui").wl.protocol;
const Rect = @import("region.zig").Rect;

pub const Positioner = struct {
    size: [2]i32 = .{ 0, 0 },
    /// x, y, width, height in the parent window; the size may be 0.
    anchor_rect: ?[4]i32 = null,
    /// The side or corner of the rectangle the menu starts at, and the way it opens from there:
    /// -1, 0 or 1 for each axis.
    anchor: [2]i2 = .{ 0, 0 },
    gravity: [2]i2 = .{ 0, 0 },
    adjust: u32 = 0,
    offset: [2]i32 = .{ 0, 0 },

    pub fn complete(r: *const Positioner) bool {
        return r.size[0] > 0 and r.size[1] > 0 and r.anchor_rect != null;
    }

    /// The menu's place. `room` is what it should stay inside. Both count from the parent window's
    /// corner.
    pub fn place(r: *const Positioner, room: Rect) Rect {
        const A = p.xdg_positioner.ConstraintAdjustment;
        const a = r.anchor_rect.?;
        const x = axis(a[0], a[2], r.anchor[0], r.gravity[0], r.offset[0], r.size[0], room.x0, room.x1, .{
            .flip = r.adjust & A.flip_x != 0,
            .slide = r.adjust & A.slide_x != 0,
            .resize = r.adjust & A.resize_x != 0,
        });
        const y = axis(a[1], a[3], r.anchor[1], r.gravity[1], r.offset[1], r.size[1], room.y0, room.y1, .{
            .flip = r.adjust & A.flip_y != 0,
            .slide = r.adjust & A.slide_y != 0,
            .resize = r.adjust & A.resize_y != 0,
        });
        // Any window is far smaller than this, and sums stay whole.
        const far = 1 << 20;
        return .of(std.math.clamp(x[0], -far, far), std.math.clamp(y[0], -far, far), @min(x[1], far), @min(y[1], far));
    }
};

/// The protocol's side or corner as two directions, or null for a number it doesn't have.
pub fn directions(value: u32) ?[2]i2 {
    const A = p.xdg_positioner.Anchor;
    return switch (value) {
        A.none => .{ 0, 0 },
        A.top => .{ 0, -1 },
        A.bottom => .{ 0, 1 },
        A.left => .{ -1, 0 },
        A.right => .{ 1, 0 },
        A.top_left => .{ -1, -1 },
        A.bottom_left => .{ -1, 1 },
        A.top_right => .{ 1, -1 },
        A.bottom_right => .{ 1, 1 },
        else => null,
    };
}

const May = struct { flip: bool, slide: bool, resize: bool };

/// One axis: where it starts, and how long it is.
fn axis(from: i32, len: i32, anchor: i2, gravity: i2, offset: i32, size: i32, lo: i32, hi: i32, may: May) [2]i32 {
    var at = start(from, len, anchor, gravity, offset, size);
    if (at >= lo and at +| size <= hi) return .{ at, size };
    if (may.flip) {
        const other = start(from, len, -anchor, -gravity, 0 -| offset, size);
        if (other >= lo and other +| size <= hi) return .{ other, size };
    }
    if (may.slide) {
        // Too long for the room: the end it opens from stays visible.
        at = if (size > hi -| lo) (if (gravity < 0) hi -| size else lo) else std.math.clamp(at, lo, hi - size);
        if (at >= lo and at +| size <= hi) return .{ at, size };
    }
    if (may.resize) {
        const a = @max(at, lo);
        const b = @min(at +| size, hi);
        if (b > a) return .{ a, b - a };
    }
    return .{ at, size };
}

fn start(from: i32, len: i32, anchor: i2, gravity: i2, offset: i32, size: i32) i32 {
    const edge = switch (anchor) {
        -1 => from,
        0 => from +| @divFloor(len, 2),
        else => from +| len,
    };
    return offset +| switch (gravity) {
        -1 => edge -| size,
        0 => edge -| @divFloor(size, 2),
        else => edge,
    };
}

test "a menu opens below its button, or above it, or moves along, or shrinks" {
    const A = p.xdg_positioner.ConstraintAdjustment;
    const expect = std.testing.expectEqual;
    var r: Positioner = .{ .size = .{ 100, 60 }, .anchor_rect = .{ 10, 20, 40, 10 }, .anchor = .{ -1, 1 }, .gravity = .{ 1, 1 }, .offset = .{ 0, 4 } };
    try expect(Rect.of(10, 34, 100, 60), r.place(.of(0, 0, 200, 200)));
    // No room below: without permission it stays.
    const low: Rect = .of(-50, -100, 200, 150);
    try expect(Rect.of(10, 34, 100, 60), r.place(low));
    r.adjust = A.flip_y | A.slide_x | A.slide_y;
    try expect(Rect.of(10, -44, 100, 60), r.place(low));
    // No room above either: it moves up as far as it must.
    try expect(Rect.of(10, -10, 100, 60), r.place(.of(-50, -20, 200, 70)));
    // Too far right.
    try expect(Rect.of(-10, 34, 100, 60), r.place(.of(-50, 0, 140, 200)));
    r.adjust = A.resize_y;
    try expect(Rect.of(10, 34, 100, 16), r.place(low));
    // Longer than all the room.
    r.adjust = A.slide_y | A.resize_y;
    r.size[1] = 500;
    try expect(Rect.of(10, 0, 100, 200), r.place(.of(0, 0, 200, 200)));
}

test "no numbers an app can send overflow" {
    var random = std.Random.DefaultPrng.init(3);
    const rnd = random.random();
    for (0..20_000) |_| {
        const n = struct {
            fn n(q: std.Random) i32 {
                return switch (q.uintLessThan(u8, 4)) {
                    0 => std.math.minInt(i32),
                    1 => std.math.maxInt(i32),
                    else => q.intRangeAtMost(i32, -100, 100),
                };
            }
        }.n;
        const r: Positioner = .{
            .size = .{ @max(1, n(rnd)), @max(1, n(rnd)) },
            .anchor_rect = .{ n(rnd), n(rnd), @max(0, n(rnd)), @max(0, n(rnd)) },
            .anchor = directions(rnd.uintLessThan(u32, 9)).?,
            .gravity = directions(rnd.uintLessThan(u32, 9)).?,
            .adjust = rnd.uintLessThan(u32, 64),
            .offset = .{ n(rnd), n(rnd) },
        };
        const at = r.place(.of(n(rnd), n(rnd), 200, 100));
        try std.testing.expect(!at.empty());
    }
}
