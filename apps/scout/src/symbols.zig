//! The small symbols, stroked: SVG path data on a 24 × 24 field from the design, made into points
//! while compiling.

const std = @import("std");
const zui = @import("zui");
const draw = zui.draw;

const outlines = .{
    .search = "M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0m-2 5 6 6",
    .app = "M5 7q0-2 2-2h10q2 0 2 2v10q0 2-2 2H7q-2 0-2-2z",
    .folder = "M3 7.500q0-2 2-2h4.500l2 2.500H19q2 0 2 2v7q0 2-2 2H5q-2 0-2-2z",
    .copied = "M8 5H7q-2 0-2 2v12q0 2 2 2h10q2 0 2-2V7q0-2-2-2h-1M10 3h4q1.500 0 1.500 1.500V7h-7V4.500Q8.500 3 10 3zM9 12h6M9 16h4",
    .file = "M6 5q0-2 2-2h6l5 5v11q0 2-2 2H8q-2 0-2-2zM14 3v5h5",
};

pub const Name = std.meta.FieldEnum(@TypeOf(outlines));

const field = 24;
const most = 128;

/// Where the pen has been: the points, and where each stroke of the pen ends in them.
const Outline = struct {
    points: [most][2]f32 = undefined,
    count: u32 = 0,
    ends: [16]u32 = undefined,
    strokes: u32 = 0,

    fn add(o: *Outline, p: [2]f32) void {
        o.points[o.count] = p;
        o.count += 1;
    }
    fn lift(o: *Outline) void {
        if (o.count == (if (o.strokes == 0) 0 else o.ends[o.strokes - 1])) return;
        o.ends[o.strokes] = o.count;
        o.strokes += 1;
    }
};

const table = made: {
    @setEvalBranchQuota(1_000_000);
    var t: std.EnumArray(Name, Outline) = .initUndefined();
    for (std.enums.values(Name)) |n| t.set(n, trace(@field(outlines, @tagName(n))));
    break :made t;
};

/// Draws symbol `n` in the square `box`, from the nearest whole pixel on. `heavy` for one that has
/// to be seen beside small words.
pub fn add(list: *draw.List, s: draw.Scale, n: Name, box: draw.Rect, color: draw.Color, heavy: bool) error{OutOfMemory}!void {
    const o = table.getPtrConst(n);
    const width: f32 = if (heavy) 2.4 else 1.7;
    const r: draw.Rect = .{ .x = s.snap(box.x) / s.factor(), .y = s.snap(box.y) / s.factor(), .w = box.w, .h = box.h };
    var contours: [16][]const [2]f32 = undefined;
    var from: usize = 0;
    for (o.ends[0..o.strokes], contours[0..o.strokes]) |end, *c| {
        c.* = o.points[from..end];
        from = end;
    }
    try list.path(r, .{ field, field }, contours[0..o.strokes], .{ .stroke = color, .stroke_width = width * r.w / field, .sharp = sharpness(n, width * r.w / field * s.factor()) });
}

/// Straight lines a whole number of pixels thick have no grey beside them. Halfway there where that
/// would take more than a fifth of them, and they would look thin beside the words. Round and slanted
/// ones have grey beside them whatever they are, and would only get fainter.
fn sharpness(n: Name, thick: f32) f32 {
    return switch (n) {
        .search => 0.5,
        else => if (@max(1, @round(thick)) < 0.8 * thick) 0.75 else 1,
    };
}

const Reader = struct {
    s: []const u8,
    i: usize = 0,

    /// The next number, or null where a letter comes next.
    fn number(r: *Reader) ?f32 {
        while (r.i < r.s.len and (r.s[r.i] == ' ' or r.s[r.i] == ',')) r.i += 1;
        const from = r.i;
        var dot = false;
        while (r.i < r.s.len) : (r.i += 1) switch (r.s[r.i]) {
            '0'...'9' => {},
            '-' => if (r.i != from) break,
            '.' => if (dot) break else {
                dot = true;
            },
            else => break,
        };
        return if (r.i == from) null else std.fmt.parseFloat(f32, r.s[from..r.i]) catch unreachable;
    }
};

/// The points of SVG path data; the commands M L H V Q A Z, in both cases.
fn trace(d: []const u8) Outline {
    var o: Outline = .{};
    var r: Reader = .{ .s = d };
    var at: [2]f32 = .{ 0, 0 };
    var start = at;
    while (r.i < d.len) {
        var c = d[r.i];
        r.i += 1;
        if (c == 'z' or c == 'Z') {
            at = start;
            o.add(at);
            o.lift();
            continue;
        }
        while (r.number()) |first| {
            const by: [2]f32 = if (std.ascii.isLower(c)) at else .{ 0, 0 };
            switch (std.ascii.toLower(c)) {
                'm' => {
                    o.lift();
                    at = .{ by[0] + first, by[1] + r.number().? };
                    start = at;
                    o.add(at);
                    c -= 1; // more numbers are lines
                },
                'l' => {
                    at = .{ by[0] + first, by[1] + r.number().? };
                    o.add(at);
                },
                'h' => {
                    at[0] = by[0] + first;
                    o.add(at);
                },
                'v' => {
                    at[1] = by[1] + first;
                    o.add(at);
                },
                'q' => {
                    const mid: [2]f32 = .{ by[0] + first, by[1] + r.number().? };
                    const to: [2]f32 = .{ by[0] + r.number().?, by[1] + r.number().? };
                    const steps: u32 = @trunc(@min(12, 3 + @sqrt((to[0] - at[0]) * (to[0] - at[0]) + (to[1] - at[1]) * (to[1] - at[1])) / 2));
                    for (1..steps + 1) |i| {
                        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
                        const u = 1 - t;
                        o.add(.{ u * u * at[0] + 2 * u * t * mid[0] + t * t * to[0], u * u * at[1] + 2 * u * t * mid[1] + t * t * to[1] });
                    }
                    at = to;
                },
                'a' => {
                    const radii: [2]f32 = .{ first, r.number().? };
                    _ = r.number(); // none here is turned
                    const large = r.number().? != 0;
                    const sweep = r.number().? != 0;
                    const to: [2]f32 = .{ by[0] + r.number().?, by[1] + r.number().? };
                    arc(&o, at, to, radii, large, sweep);
                    at = to;
                },
                else => unreachable,
            }
        }
    }
    o.lift();
    return o;
}

/// An SVG arc from `a` to `b` (its appendix on implementing them, without the turn).
fn arc(o: *Outline, a: [2]f32, b: [2]f32, radii: [2]f32, large: bool, sweep: bool) void {
    const hx = (a[0] - b[0]) / 2 / radii[0];
    const hy = (a[1] - b[1]) / 2 / radii[1];
    const half = hx * hx + hy * hy;
    // Radii too small to reach grow until they do.
    const grow = @sqrt(@max(1, half));
    const rx = radii[0] * grow;
    const ry = radii[1] * grow;
    const x = hx / grow;
    const y = hy / grow;
    const k = @sqrt(@max(0, 1 / (x * x + y * y) - 1)) * @as(f32, if (large == sweep) -1 else 1);
    const from = std.math.atan2(y - -k * x, x - k * y);
    const to = std.math.atan2(-y - -k * x, -x - k * y);
    var turn = to - from;
    if (sweep and turn < 0) turn += std.math.tau;
    if (!sweep and turn > 0) turn -= std.math.tau;
    const cx = k * y * rx + (a[0] + b[0]) / 2;
    const cy = -k * x * ry + (a[1] + b[1]) / 2;
    const steps: u32 = @trunc(@max(3, @ceil(@abs(turn) / std.math.tau * (8 + 1.6 * rx))));
    for (1..steps) |i| {
        const t = from + turn * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
        o.add(.{ cx + rx * @cos(t), cy + ry * @sin(t) });
    }
    o.add(b);
}

test "a symbol's outline is what its path says" {
    const o = trace("M1 1h2m-1.5.5v.5-1M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0z");
    try std.testing.expectEqual(3, o.strokes);
    try std.testing.expectEqualSlices([2]f32, &.{ .{ 1, 1 }, .{ 3, 1 }, .{ 1.5, 1.5 }, .{ 1.5, 2 }, .{ 1.5, 1 } }, o.points[0..5]);
    // Every point of the circle is on it, and it goes all the way round.
    var top: f32 = 24;
    var low: f32 = 0;
    for (o.points[o.ends[1]..o.count]) |p| {
        try std.testing.expectApproxEqAbs(9, std.math.hypot(p[0] - 12, p[1] - 12), 0.001);
        top = @min(top, p[1]);
        low = @max(low, p[1]);
    }
    try std.testing.expect(top < 3.2 and low > 20.8);
}

test "every symbol stays on its field" {
    for (std.enums.values(Name)) |n| {
        const o = table.getPtrConst(n);
        try std.testing.expect(o.count > 1);
        for (o.points[0..o.count]) |p| for (p) |v| try std.testing.expect(v > 0 and v < field);
    }
}
