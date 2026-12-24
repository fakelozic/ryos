//! The arrow, the hand and the other pictures the mouse has. Drawn by us at the size the screen
//! needs, so they are sharp at every scale; or an app's own picture.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Width and height of what is drawn, in units, and the room around it for its line and its shadow.
const units = 24;
const room = 3;
/// The line around it.
const line = 1.0;
/// The shadow: so far down and half of that to the right, so far out, and how dark right under it.
const fall = 1.2;
const soft = 2.4;
const shade = 0.36;

/// Its body, and the line around it the other way round.
pub const Body = enum { white, black };

pub const Kind = enum { arrow, hand, open_hand, fist, text, cross, move, ew, ns, nesw, nwse, no, wait };

/// The picture for a shape's number in `wp_cursor_shape_v1`.
pub fn kindOf(shape: u32) ?Kind {
    return switch (shape) {
        1, 2, 3, 5 => .arrow, // default, context menu, help, progress
        4 => .hand,
        6 => .wait,
        7, 8 => .cross, // cell, crosshair
        9, 10 => .text,
        11, 12 => .arrow, // alias, copy
        13, 32 => .move, // move, all scroll
        14, 15 => .no,
        16 => .open_hand,
        17 => .fist,
        18, 25, 26, 30 => .ew, // e, w, ew, column
        19, 22, 27, 31 => .ns, // n, s, ns, row
        20, 24, 28 => .nesw,
        21, 23, 29 => .nwse,
        33, 34, 35, 36 => .arrow, // zoom in, zoom out, dnd ask, all resize
        else => null,
    };
}

const Point = [2]f64;

const Part = union(enum) {
    /// A line with round ends.
    line: struct { a: Point, b: Point, r: f64 },
    corners: []const Point,
    ring: struct { at: Point, r: f64, r_line: f64 },
    /// A dark line on top, such as between two fingers.
    cut: struct { a: Point, b: Point, r: f64 },
};

const Shape = struct {
    parts: []const Part,
    /// The point that clicks.
    tip: Point = .{ 12, 12 },
    /// Where its upright side is, if it has one that matters.
    side: ?f64 = null,
    /// Turned around the middle, in eighths of a circle.
    turn: f64 = 0,
};

const both_ways = [_]Part{
    .{ .line = .{ .a = .{ 6, 12 }, .b = .{ 18, 12 }, .r = 1 } },
    .{ .corners = &.{ .{ 2.5, 12 }, .{ 7, 7.8 }, .{ 7, 16.2 } } },
    .{ .corners = &.{ .{ 21.5, 12 }, .{ 17, 7.8 }, .{ 17, 16.2 } } },
};

fn shapeOf(kind: Kind) Shape {
    return switch (kind) {
        .arrow => .{ .tip = .{ 2, 2 }, .side = 2, .parts = &.{.{ .corners = &.{ .{ 2, 2 }, .{ 2, 17.4 }, .{ 5.75, 13.9 }, .{ 8.3, 19.7 }, .{ 10.9, 18.55 }, .{ 8.4, 12.9 }, .{ 13.6, 12.9 } } }} },
        .hand => .{ .tip = .{ 9.4, 2.4 }, .parts = &.{
            .{ .line = .{ .a = .{ 9.4, 4 }, .b = .{ 9.4, 15 }, .r = 1.6 } },
            .{ .line = .{ .a = .{ 12.5, 10 }, .b = .{ 12.5, 15 }, .r = 1.6 } },
            .{ .line = .{ .a = .{ 15.4, 10.7 }, .b = .{ 15.4, 15 }, .r = 1.5 } },
            .{ .line = .{ .a = .{ 18.1, 11.8 }, .b = .{ 18.1, 15.5 }, .r = 1.4 } },
            .{ .line = .{ .a = .{ 5.6, 12.6 }, .b = .{ 9.6, 17.4 }, .r = 1.5 } },
            .{ .line = .{ .a = .{ 11.6, 17.4 }, .b = .{ 15.8, 17.4 }, .r = 3.7 } },
            .{ .cut = .{ .a = .{ 11, 11 }, .b = .{ 11, 14.6 }, .r = 0.4 } },
            .{ .cut = .{ .a = .{ 14, 11.8 }, .b = .{ 14, 14.6 }, .r = 0.4 } },
            .{ .cut = .{ .a = .{ 16.8, 12.8 }, .b = .{ 16.8, 14.8 }, .r = 0.4 } },
        } },
        .open_hand => .{ .parts = &.{
            .{ .line = .{ .a = .{ 8.4, 5.6 }, .b = .{ 9, 14 }, .r = 1.5 } },
            .{ .line = .{ .a = .{ 11.6, 4 }, .b = .{ 11.7, 14 }, .r = 1.5 } },
            .{ .line = .{ .a = .{ 14.8, 4.8 }, .b = .{ 14.5, 14 }, .r = 1.5 } },
            .{ .line = .{ .a = .{ 18, 7.4 }, .b = .{ 17.2, 15 }, .r = 1.4 } },
            .{ .line = .{ .a = .{ 4.8, 12.4 }, .b = .{ 9.4, 17 }, .r = 1.5 } },
            .{ .line = .{ .a = .{ 11.6, 16.8 }, .b = .{ 15, 16.8 }, .r = 3.9 } },
            .{ .cut = .{ .a = .{ 10.1, 8 }, .b = .{ 10.3, 13 }, .r = 0.4 } },
            .{ .cut = .{ .a = .{ 13.2, 7.4 }, .b = .{ 13.1, 13 }, .r = 0.4 } },
            .{ .cut = .{ .a = .{ 16.2, 9 }, .b = .{ 15.9, 13.4 }, .r = 0.4 } },
        } },
        .fist => .{ .parts = &.{
            .{ .line = .{ .a = .{ 8.6, 10 }, .b = .{ 9, 14 }, .r = 1.6 } },
            .{ .line = .{ .a = .{ 11.6, 9.2 }, .b = .{ 11.7, 14 }, .r = 1.6 } },
            .{ .line = .{ .a = .{ 14.7, 9.5 }, .b = .{ 14.5, 14 }, .r = 1.6 } },
            .{ .line = .{ .a = .{ 17.5, 10.6 }, .b = .{ 17.2, 15 }, .r = 1.5 } },
            .{ .line = .{ .a = .{ 6.6, 13.6 }, .b = .{ 9.4, 17 }, .r = 1.6 } },
            .{ .line = .{ .a = .{ 11.6, 16.8 }, .b = .{ 15, 16.8 }, .r = 3.9 } },
            .{ .cut = .{ .a = .{ 10.1, 10.2 }, .b = .{ 10.2, 12.4 }, .r = 0.4 } },
            .{ .cut = .{ .a = .{ 13.2, 9.8 }, .b = .{ 13.1, 12.4 }, .r = 0.4 } },
            .{ .cut = .{ .a = .{ 16.1, 10.6 }, .b = .{ 16, 12.6 }, .r = 0.4 } },
        } },
        // All in the middle of a pixel, so that it is sharp at scale 1.
        .text => .{ .side = 12, .parts = &.{
            .{ .line = .{ .a = .{ 12.5, 4.5 }, .b = .{ 12.5, 19.5 }, .r = 0.5 } },
            .{ .line = .{ .a = .{ 10.5, 4.5 }, .b = .{ 14.5, 4.5 }, .r = 0.5 } },
            .{ .line = .{ .a = .{ 10.5, 19.5 }, .b = .{ 14.5, 19.5 }, .r = 0.5 } },
        } },
        .cross => .{ .parts = &.{
            .{ .line = .{ .a = .{ 12.5, 4 }, .b = .{ 12.5, 21 }, .r = 0.6 } },
            .{ .line = .{ .a = .{ 4, 12.5 }, .b = .{ 21, 12.5 }, .r = 0.6 } },
        } },
        .move => .{ .parts = &.{
            .{ .line = .{ .a = .{ 5, 12 }, .b = .{ 19, 12 }, .r = 1 } },
            .{ .line = .{ .a = .{ 12, 5 }, .b = .{ 12, 19 }, .r = 1 } },
            .{ .corners = &.{ .{ 2, 12 }, .{ 5.8, 8.8 }, .{ 5.8, 15.2 } } },
            .{ .corners = &.{ .{ 22, 12 }, .{ 18.2, 8.8 }, .{ 18.2, 15.2 } } },
            .{ .corners = &.{ .{ 12, 2 }, .{ 8.8, 5.8 }, .{ 15.2, 5.8 } } },
            .{ .corners = &.{ .{ 12, 22 }, .{ 8.8, 18.2 }, .{ 15.2, 18.2 } } },
        } },
        .ew => .{ .parts = &both_ways },
        .ns => .{ .parts = &both_ways, .turn = 2 },
        .nesw => .{ .parts = &both_ways, .turn = 1 },
        .nwse => .{ .parts = &both_ways, .turn = -1 },
        .no => .{ .parts = &.{
            .{ .ring = .{ .at = .{ 12, 12 }, .r = 7.4, .r_line = 1.1 } },
            .{ .line = .{ .a = .{ 7, 7 }, .b = .{ 17, 17 }, .r = 1.1 } },
        } },
        .wait => .{ .parts = &.{
            .{ .ring = .{ .at = .{ 12, 12 }, .r = 6.6, .r_line = 1.4 } },
            .{ .line = .{ .a = .{ 12, 12 }, .b = .{ 12, 8.4 }, .r = 0.8 } },
            .{ .line = .{ .a = .{ 12, 12 }, .b = .{ 14.4, 13.4 }, .r = 0.8 } },
        } },
    };
}

/// BGRA pixels, colours multiplied by alpha.
pub const Image = struct {
    pixels: []u32,
    width: u32,
    height: u32,
    /// The pixel that clicks.
    tip: [2]i32,

    /// `scale` in 120ths.
    pub fn draw(gpa: Allocator, kind: Kind, body: Body, scale: u32) Allocator.Error!Image {
        const shape = shapeOf(kind);
        const size = ((units + 2 * room) * scale + 119) / 120;
        const pixels = try gpa.alloc(u32, size * size);
        const per: f64 = @as(f64, @floatFromInt(scale)) / 120;
        const angle = shape.turn * std.math.pi / 4;
        const sin = @sin(angle);
        const cos = @cos(angle);
        // The line is whole pixels thick, and an upright side lies between two of them: so both are sharp.
        const thick = @max(1, @round(line * per)) / per;
        const aside = if (shape.side) |x| @round((room + x) * per) / per - x else room;
        const looks = 8;
        for (pixels, 0..) |*pixel, i| {
            var inner: u32 = 0;
            var outer: u32 = 0;
            for (0..looks * looks) |k| {
                const x = (@as(f64, @floatFromInt(i % size)) + (@as(f64, @floatFromInt(k % looks)) + 0.5) / looks) / per - aside - 12;
                const y = (@as(f64, @floatFromInt(i / size)) + (@as(f64, @floatFromInt(k / looks)) + 0.5) / looks) / per - aside - 12;
                switch (look(shape.parts, .{ x * cos - y * sin + 12, x * sin + y * cos + 12 }, thick)) {
                    .inner => inner += 1,
                    .outer => outer += 1,
                    .clear => {},
                }
            }
            const whole = looks * looks;
            const alpha: f64 = @as(f64, @floatFromInt(inner + outer)) / whole;
            const light = @as(f64, @floatFromInt(if (body == .white) inner else outer)) / whole;
            const x = (@as(f64, @floatFromInt(i % size)) + 0.5) / per - aside - fall / 2.0 - 12;
            const y = (@as(f64, @floatFromInt(i / size)) + 0.5) / per - aside - fall - 12;
            const away = @max(0, distance(shape.parts, .{ x * cos - y * sin + 12, x * sin + y * cos + 12 }) - thick);
            const under = shade * std.math.pow(f64, @max(0, 1 - away / soft), 2) * (1 - alpha);
            pixel.* = byte(alpha + under) << 24 | byte(light) * 0x010101;
        }
        return .{ .pixels = pixels, .width = size, .height = size, .tip = .{ @intFromFloat(@round((shape.tip[0] + aside) * per)), @intFromFloat(@round((shape.tip[1] + aside) * per)) } };
    }

    fn byte(v: f64) u32 {
        return @intFromFloat(@round(v * 255));
    }

    /// An app's picture of `size` units, for a screen with this scale. The caller has checked that
    /// it isn't too large.
    pub fn of(gpa: Allocator, from: []const u32, from_size: [2]u32, size: [2]i32, tip: [2]i32, scale: u32) Allocator.Error!Image {
        const w: u32 = @max(1, @as(u32, @intCast(size[0])) * scale / 120);
        const h: u32 = @max(1, @as(u32, @intCast(size[1])) * scale / 120);
        const pixels = try gpa.alloc(u32, w * h);
        // The nearest pixel: most apps draw it in the right size already.
        for (0..h) |y| for (0..w) |x| {
            pixels[y * w + x] = from[y * from_size[1] / h * from_size[0] + x * from_size[0] / w];
        };
        const per = struct {
            fn per(n: i32, s: u32) i32 {
                return @intCast(@divFloor(@as(i64, std.math.clamp(n, -4096, 4096)) * s, 120));
            }
        }.per;
        return .{ .pixels = pixels, .width = w, .height = h, .tip = .{ per(tip[0], scale), per(tip[1], scale) } };
    }

    pub fn deinit(c: *Image, gpa: Allocator) void {
        gpa.free(c.pixels);
    }
};

/// Our own pictures, each drawn when it is needed first.
pub const Theme = struct {
    scale: u32,
    body: Body = .white,
    images: std.EnumArray(Kind, ?Image) = .initFill(null),

    pub fn deinit(t: *Theme, gpa: Allocator) void {
        for (&t.images.values) |*image| if (image.*) |*i| i.deinit(gpa);
    }

    pub fn become(t: *Theme, gpa: Allocator, scale: u32, body: Body) void {
        t.deinit(gpa);
        t.* = .{ .scale = scale, .body = body };
    }

    pub fn get(t: *Theme, gpa: Allocator, kind: Kind) Allocator.Error!*const Image {
        const at = t.images.getPtr(kind);
        if (at.* == null) at.* = try .draw(gpa, kind, t.body, t.scale);
        return &at.*.?;
    }
};

fn look(parts: []const Part, at: Point, thick: f64) enum { inner, outer, clear } {
    const least = distance(parts, at);
    if (least > 0) return if (least <= thick) .outer else .clear;
    for (parts) |part| if (part == .cut and toLine(at, part.cut.a, part.cut.b) <= part.cut.r) return .outer;
    return .inner;
}

/// How far a place is from the picture; in it, less than 0.
fn distance(parts: []const Part, at: Point) f64 {
    var least: f64 = std.math.inf(f64);
    for (parts) |part| switch (part) {
        .line => |l| least = @min(least, toLine(at, l.a, l.b) - l.r),
        .corners => |c| {
            const away = toEdge(c, at);
            least = @min(least, if (inside(c, at)) -away else away);
        },
        .ring => |r| least = @min(least, @abs(std.math.hypot(at[0] - r.at[0], at[1] - r.at[1]) - r.r) - r.r_line),
        .cut => {},
    };
    return least;
}

fn inside(corners: []const Point, at: Point) bool {
    var in = false;
    var b = corners[corners.len - 1];
    for (corners) |a| {
        if ((a[1] > at[1]) != (b[1] > at[1]) and at[0] < (b[0] - a[0]) * (at[1] - a[1]) / (b[1] - a[1]) + a[0]) in = !in;
        b = a;
    }
    return in;
}

fn toEdge(corners: []const Point, at: Point) f64 {
    var least: f64 = std.math.inf(f64);
    var b = corners[corners.len - 1];
    for (corners) |a| {
        least = @min(least, toLine(at, a, b));
        b = a;
    }
    return least;
}

fn toLine(at: Point, a: Point, b: Point) f64 {
    const dx = b[0] - a[0];
    const dy = b[1] - a[1];
    const t = std.math.clamp(((at[0] - a[0]) * dx + (at[1] - a[1]) * dy) / (dx * dx + dy * dy), 0, 1);
    return std.math.hypot(at[0] - a[0] - t * dx, at[1] - a[1] - t * dy);
}

test "every picture is seen, clear at its edge, and clicks inside itself" {
    const gpa = std.testing.allocator;
    for ([_]u32{ 120, 150, 240 }) |scale| {
        var theme: Theme = .{ .scale = scale };
        defer theme.deinit(gpa);
        for (std.enums.values(Kind)) |kind| {
            const c = try theme.get(gpa, kind);
            var white: usize = 0;
            for (c.pixels) |pixel| white += @intFromBool(pixel == 0xffffffff);
            try std.testing.expect(white > 8);
            for (0..c.width) |i| {
                for ([_]usize{ i * c.width + c.width - 1, (c.width - 1) * c.width + i }) |at| try std.testing.expectEqual(@as(u32, 0), c.pixels[at]);
            }
            try std.testing.expect(c.tip[0] > 0 and c.tip[0] < c.width and c.tip[1] > 0 and c.tip[1] < c.height);
        }
        const arrow = try theme.get(gpa, .arrow);
        const px = arrow.pixels;
        const row = (room + 9) * scale / 120 * arrow.width;
        try std.testing.expectEqual(@as(u32, 0xffffffff), px[row + (room + 4) * scale / 120]);
        // Its upright side is sharp at every scale: a whole line, and right beside it all of the body.
        const side: usize = @intCast(arrow.tip[0]);
        const thick = @max(1, (scale + 60) / 120);
        for (0..thick) |i| try std.testing.expectEqual(@as(u32, 0xff000000), px[row + side - 1 - i]);
        try std.testing.expectEqual(@as(u32, 0xffffffff), px[row + side]);
        try std.testing.expect(px[row + side - 1 - thick] >> 24 < 0x60);
    }
    try std.testing.expect(kindOf(0) == null and kindOf(37) == null and kindOf(4) == .hand);
}
