//! The small symbols on buttons and menu lines, stroked, so they are sharp at every size. The
//! outlines are SVG path data on a 24 × 24 field (the design's, design/navigation.html), made into
//! points while compiling.

const std = @import("std");
const zui = @import("zui");
const draw = zui.draw;

const outlines = .{
    .back = "M15 5l-7 7 7 7",
    .forward = "M9 5l7 7-7 7",
    .up = "M5 11l7-7 7 7M12 4v16",
    .down = "M5 13l7 7 7-7M12 20V4",
    .expand = "M5 9l7 7 7-7",
    .close = "M6 6l12 12M18 6L6 18",
    .sidebar = "M4 3.8h16q1 0 1 1v14.4q0 1-1 1H4q-1 0-1-1V4.8q0-1 1-1M9.5 4v16",
    .search = "M17.5 10.5a7 7 0 1 1-14 0 7 7 0 1 1 14 0M16 16l5 5",
    .folder = "M2.7 6q0-1.5 1.5-1.5h5.3l2.6 3h7.5q1.7 0 1.7 1.7v8.9q0 1.5-1.5 1.5H4.2q-1.5 0-1.5-1.5Z",
    .new_folder = "M11.5 19H4q-1.5 0-1.5-1.5V6q0-1.5 1.5-1.5h5.4l2.7 3H20q1.5 0 1.5 1.5v2M14 16h8m-4-4v8",
    .list = "M8 5h13M8 12h13M8 19h13M3 5h.6M3 12h.6M3 19h.6",
    .grid = "M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z",
    .home = "M2.5 10.6L12 3l9.5 7.6M5 9v11h5v-6h4v6h5V9",
    .recent = "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 6.8V12l3.3 2.1",
    .star = "M12 2.5l3 6.1 6.8 1-4.9 4.8 1.1 6.7-6-3.2-6 3.2 1.1-6.7-4.9-4.8 6.8-1z",
    .desktop = "M4 4h16q1.5 0 1.5 1.5v10q0 1.5-1.5 1.5H4q-1.5 0-1.5-1.5v-10Q2.5 4 4 4M12 17v3.5M8 20.5h8",
    .documents = "M6 2.5h8l5 5V20q0 1.5-1.5 1.5h-11Q5 21.5 5 20V4q0-1.5 1-1.5M13.5 3v5H19M9 12h6M9 16h6",
    .downloads = "M12 2.5v12m-5-5 5 5 5-5M3.5 15v3.5q0 1.5 1.5 1.5h14q1.5 0 1.5-1.5V15",
    .pictures = "M5 3.5h14a1.5 1.5 0 0 1 1.5 1.5v14a1.5 1.5 0 0 1-1.5 1.5H5A1.5 1.5 0 0 1 3.5 19V5A1.5 1.5 0 0 1 5 3.5M3.5 17l5.2-5.5 4 4 3.5-3.5 4.3 4.5M16.5 8a1.3 1.3 0 1 1-2.6 0 1.3 1.3 0 1 1 2.6 0",
    .music = "M9 17.4a3 2.5 0 1 1-6 0 3 2.5 0 1 1 6 0V6l11-2.5v11.4a3 2.5 0 1 1-6 0 3 2.5 0 1 1 6 0M9 10l11-2.5",
    .videos = "M4 4h16q1 0 1 1v14q0 1-1 1H4q-1 0-1-1V5q0-1 1-1M10 8.5l5 3.5-5 3.5z",
    .code = "M7 7l-5 5 5 5M17 7l5 5-5 5M14 4l-4 16",
    .trash = "M3.5 6.5h17M9 6V3h6v3M6 7l1 13q0 1 1 1h8q1 0 1-1l1-13M10 10.5v6M14 10.5v6",
    .disk = "M3 13l2-8h14l2 8M4 13h16q1 0 1 1v5q0 1-1 1H4q-1 0-1-1v-5q0-1 1-1M6.5 16.5h.3M10 16.5h.3",
    .copy = "M8.5 8.5h12v12h-12zM15.5 5V3.5h-12v12H5",
    .paste = "M8 5H5v16h14V5h-3M8 3h8v4H8zM9 12h6M9 16h4",
    .edit = "M4 16l12-12 4 4-12 12-5 1zM13 7l4 4",
    .show = "M2 12Q12-3 22 12 12 27 2 12M15 12a3 3 0 1 1-6 0 3 3 0 1 1 6 0",
    .restore = "M4 5v6h6M4 11a8.3 8.3 0 1 1 2 7",
    .check = "M4 12l5 5L20 6",
    .sort = "M3 6h11M3 12h8M3 18h5M17.5 5V19M14 15.5l3.5 3.5 3.5-3.5",
    .more = "M5 12h.01M12 12h.01M19 12h.01",
    // Not in the design, drawn to match.
    .cut = "M6 9a3 3 0 1 0 0-6 3 3 0 1 0 0 6M6 21a3 3 0 1 0 0-6 3 3 0 1 0 0 6M8.5 7.8L20 19M8.5 16.2L20 5",
    .terminal = "M4 4h16q1 0 1 1v14q0 1-1 1H4q-1 0-1-1V5q0-1 1-1M7 9l3 3-3 3M12.5 15.5h4.5",
    .window = "M4 4h16q1 0 1 1v14q0 1-1 1H4q-1 0-1-1V5q0-1 1-1M3 9h18",
    .link = "M4 20l6-16M14 20l6-16",
    .outside = "M13.5 4H20v6.5M20 4l-9 9M18 14v5q0 1-1 1H5q-1 0-1-1V7q0-1 1-1h5",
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
    @setEvalBranchQuota(400_000);
    var t: std.EnumArray(Name, Outline) = .initUndefined();
    for (std.enums.values(Name)) |n| t.set(n, trace(@field(outlines, @tagName(n))));
    break :made t;
};

/// Draws symbol `n` in the square `r`.
pub fn stroke(canvas: *draw.Canvas, n: Name, r: draw.Rect, color: draw.Color) void {
    const o = table.getPtrConst(n);
    const width: f32 = if (n == .more) 3.6 else 1.75;
    canvas.stroke(r, .{ field, field }, o.points[0..o.count], o.ends[0..o.strokes], false, width * r.w / field, color);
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
                    _ = r.number(); // no outline here has a turned ellipse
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

test "every symbol is short enough for the quick stroke, and stays on its field" {
    for (std.enums.values(Name)) |n| {
        const o = table.getPtrConst(n);
        // More than 64 segments and zui strokes it the slow way.
        try std.testing.expect(o.count - o.strokes <= 64);
        for (o.points[0..o.count]) |p| for (p) |v| try std.testing.expect(v > 0 and v < field);
    }
}
