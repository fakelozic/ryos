//! The icons of design/write.html: its inline SVG paths, as written there, turned into straight lines
//! at compile time (zui draws straight-line contours only).

const std = @import("std");
const zui = @import("zui");

const draw = zui.draw;

pub const Icon = enum {
    folder,
    opened,
    open,
    search,
    new,
    help,
    panel,
    plus,
    close,
    right,
    down,
    /// `down` the other way up: the font button's.
    up,
    more,
    markdown,
    plain,
    sun,
    moon,
    zen,
    check,
};

/// The box the SVGs are drawn in.
const box: f32 = 24;
/// Their `stroke-width`, and that of the three dots.
const stroke = 1.7;
const stroke_more = 3.6;

fn source(comptime icon: Icon) []const u8 {
    return switch (icon) {
        .folder => "M2 6q0-2 2-2h5l2 3h9q2 0 2 2v9q0 2-2 2H4q-2 0-2-2z",
        .opened => "M2 18V6q0-2 2-2h5l2 3h8q2 0 2 2M2 19l3-9h18l-3 9z",
        .open => "M3 17V6h7l2 2h7M2 20l4-9h17l-4 9z",
        .search => "M16 16l5 5M18 10.5a7.5 7.5 0 1 1-15 0 7.5 7.5 0 1 1 15 0",
        .new => "M13 3H5v18h14v-9M18 2v7M14.5 5.5h7",
        .help => "M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0 M9 9a3 3 0 1 1 4 2.8Q12 12 12 14M12 17v.3",
        .panel => "M3 5h18v14H3zM9 5v14",
        .plus => "M12 5v14M5 12h14",
        .close => "M6 6l12 12M18 6 6 18",
        .right => "M9 6l6 6-6 6",
        .down => "M6 9l6 6 6-6",
        .up => "M6 15l6-6 6 6",
        .more => "M4 12h.5M12 12h.5M20 12h.5",
        .markdown => "M2 5h20v14H2zM5.5 15V9l3 3 3-3v6m5-6v6m-2-2 2 2 2-2",
        .plain => "M5 2h9l5 5v15H5zM14 2v6h5M8.5 12h7M8.5 16h5",
        .sun => "M17 12a5 5 0 1 1-10 0 5 5 0 1 1 10 0 M12 1v2M12 21v2M1 12h2M21 12h2M4 4l1.5 1.5M18.5 18.5 20 20M4 20l1.5-1.5M18.5 5.5 20 4",
        .moon => "M21.5 14A10 10 0 0 1 10 2.5a10 10 0 1 0 11.5 11.5Z",
        .zen => "M9 4H4v5m0 6v5h5m6 0h5v-5m0-6V4h-5",
        .check => "M5 12l4 4L19 6",
    };
}

/// Adds `icon` drawn in the square `rect` in `color`.
pub fn add(list: *draw.List, icon: Icon, rect: draw.Rect, color: draw.Color) error{OutOfMemory}!void {
    switch (icon) {
        inline else => |i| {
            const shape = comptime parse(source(i));
            const k = rect.w / box;
            const width: f32 = if (i == .more) stroke_more else stroke;
            try list.path(rect, .{ box, box }, &shape, .{
                .fill = .transparent,
                .stroke = color,
                .stroke_width = width * k,
                // Its straight lines on whole pixels.
                .sharp = switch (i) {
                    // Nothing in these is straight: they would only get fainter.
                    .search, .help, .close, .right, .down, .up, .moon, .check => 0.5,
                    else => 1,
                },
            });
        },
    }
}

const Point = [2]f32;

/// How many contours `d` has.
fn contours(comptime d: []const u8) usize {
    var n: usize = 0;
    for (d) |c| n += @intFromBool(c == 'M' or c == 'm');
    return n;
}

/// An SVG path's contours as lines. It knows what the icons use: m, l, h, v, q, a and z.
fn parse(comptime d: []const u8) [contours(d)][]const Point {
    @setEvalBranchQuota(200_000);
    comptime {
        var out: [contours(d)][]const Point = undefined;
        var count: usize = 0;
        var points: []const Point = &.{};
        var at: Point = .{ 0, 0 };
        var first: Point = .{ 0, 0 };
        var command: u8 = 0;
        var i: usize = 0;
        while (skip(d, &i)) {
            if (std.ascii.isAlphabetic(d[i])) {
                command = d[i];
                i += 1;
                if (std.ascii.toLower(command) == 'z') {
                    points = points ++ &[_]Point{first};
                    at = first;
                    continue;
                }
            }
            const relative = std.ascii.isLower(command);
            const base: Point = if (relative) at else .{ 0, 0 };
            switch (std.ascii.toLower(command)) {
                'm' => {
                    if (points.len > 0) {
                        out[count] = points;
                        count += 1;
                    }
                    at = .{ base[0] + number(d, &i), base[1] + number(d, &i) };
                    first = at;
                    points = &.{at};
                    // More numbers after a move are lines.
                    command = if (relative) 'l' else 'L';
                },
                'l' => at = .{ base[0] + number(d, &i), base[1] + number(d, &i) },
                'h' => at[0] = base[0] + number(d, &i),
                'v' => at[1] = base[1] + number(d, &i),
                'q' => {
                    const c: Point = .{ base[0] + number(d, &i), base[1] + number(d, &i) };
                    const to: Point = .{ base[0] + number(d, &i), base[1] + number(d, &i) };
                    const steps = 6;
                    for (1..steps) |n| {
                        const t: f32 = @as(f32, n) / steps;
                        const u = 1 - t;
                        points = points ++ &[_]Point{.{ u * u * at[0] + 2 * u * t * c[0] + t * t * to[0], u * u * at[1] + 2 * u * t * c[1] + t * t * to[1] }};
                    }
                    at = to;
                },
                'a' => {
                    const r = number(d, &i);
                    _ = number(d, &i);
                    _ = number(d, &i);
                    const large = number(d, &i) != 0;
                    const sweep = number(d, &i) != 0;
                    const to: Point = .{ base[0] + number(d, &i), base[1] + number(d, &i) };
                    points = points ++ arc(at, to, r, large, sweep);
                    at = to;
                },
                else => @compileError("an SVG command the icons don't use"),
            }
            if (std.ascii.toLower(command) != 'm' and !(points.len == 1 and at[0] == points[0][0] and at[1] == points[0][1])) points = points ++ &[_]Point{at};
        }
        out[count] = points;
        const done = out;
        return done;
    }
}

/// The points between `from` and `to` on a circle of radius `r`.
fn arc(comptime from: Point, comptime to: Point, comptime r_given: f32, comptime large: bool, comptime sweep: bool) []const Point {
    const dx = to[0] - from[0];
    const dy = to[1] - from[1];
    const half = @sqrt(dx * dx + dy * dy) / 2;
    const r = @max(r_given, half);
    const off = @sqrt(@max(r * r - half * half, 0));
    const side: f32 = if (large == sweep) -1 else 1;
    // The centre, on the line across the middle of the two.
    const cx = (from[0] + to[0]) / 2 + side * off * dy / (2 * half) * -1;
    const cy = (from[1] + to[1]) / 2 + side * off * dx / (2 * half);
    const a0 = std.math.atan2(from[1] - cy, from[0] - cx);
    var turn = std.math.atan2(to[1] - cy, to[0] - cx) - a0;
    if (sweep and turn < 0) turn += std.math.tau;
    if (!sweep and turn > 0) turn -= std.math.tau;
    const steps: comptime_int = @max(@as(comptime_int, @ceil(@abs(turn) / 0.26)), 2);
    var out: []const Point = &.{};
    for (1..steps) |n| {
        const a = a0 + turn * @as(f32, n) / steps;
        out = out ++ &[_]Point{.{ cx + r * @cos(a), cy + r * @sin(a) }};
    }
    return out;
}

/// Past blanks and commas; false at the end.
fn skip(comptime d: []const u8, comptime i: *usize) bool {
    while (i.* < d.len and (d[i.*] == ' ' or d[i.*] == ',')) i.* += 1;
    return i.* < d.len;
}

fn number(comptime d: []const u8, comptime i: *usize) f32 {
    _ = skip(d, i);
    const start = i.*;
    if (d[i.*] == '-') i.* += 1;
    var dot = false;
    while (i.* < d.len and (std.ascii.isDigit(d[i.*]) or (d[i.*] == '.' and !dot))) : (i.* += 1) {
        if (d[i.*] == '.') dot = true;
    }
    const text = d[start..i.*];
    var value: f32 = 0;
    var scale: f32 = 1;
    var after = false;
    for (text) |c| switch (c) {
        '-' => {},
        '.' => after = true,
        else => {
            value = value * 10 + @as(f32, c - '0');
            if (after) scale *= 10;
        },
    };
    return (if (text[0] == '-') -value else value) / scale;
}

test "the SVG paths become the lines they draw" {
    const expectEqual = std.testing.expectEqual;
    const md = comptime parse(source(.markdown));
    try expectEqual(4, md.len);
    try expectEqual(5, md[0].len);
    try expectEqual(Point{ 2, 19 }, md[0][3]);
    try expectEqual(md[0][0], md[0][4]);
    try expectEqual(Point{ 11.5, 15 }, md[1][4]);
    try expectEqual(Point{ 16.5, 9 }, md[2][0]);
    try expectEqual(Point{ 18.5, 13 }, md[3][2]);
    // "M18 6 6 18": the second pair is a line.
    const x = comptime parse(source(.close));
    try expectEqual(Point{ 6, 18 }, x[1][1]);
    // A circle's points are all as far from its middle.
    const lens = (comptime parse(source(.search)))[1];
    try std.testing.expect(lens.len > 20);
    for (lens) |p| try std.testing.expectApproxEqAbs(@as(f32, 7.5), std.math.hypot(p[0] - 10.5, p[1] - 10.5), 0.01);
    try expectEqual(Point{ 18, 10.5 }, lens[lens.len - 1]);
}

test "every icon stays in its box and goes into a draw list" {
    var list: draw.List = .init(std.testing.allocator);
    defer list.deinit();
    try list.element(1);
    inline for (comptime std.enums.values(Icon)) |icon| {
        try add(&list, icon, .{ .x = 0, .y = 0, .w = 16, .h = 16 }, .white);
        for (comptime parse(source(icon))) |c| for (c) |p| {
            try std.testing.expect(p[0] >= 0 and p[0] <= box and p[1] >= 0 and p[1] <= box);
        };
    }
    try std.testing.expectEqual(std.enums.values(Icon).len, list.commands.items.len);
}
