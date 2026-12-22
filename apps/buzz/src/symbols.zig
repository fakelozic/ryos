//! The small symbols on buttons and menu lines, stroked: SVG path data on a 24 × 24 field, made into
//! points while compiling.
//!
//! They are shown 16 pixels wide, so a line that is to be sharp without scaling lies in the middle
//! of one of those: at 1.5 × n + 0.75 (2.25, 3.75, … 21.75). None of these is the middle of the
//! field, so an arrow's stem stands half a pixel left of it. Corners have a radius of 2.25.

const std = @import("std");
const zui = @import("zui");
const draw = zui.draw;

/// A window's or a screen's outline, for the symbols that are one.
const frame = "M4.5 3.75h15a2.25 2.25 0 0 1 2.25 2.25v12a2.25 2.25 0 0 1-2.25 2.25h-15a2.25 2.25 0 0 1-2.25-2.25V6a2.25 2.25 0 0 1 2.25-2.25";
const folder = "M2.25 18V6a2.25 2.25 0 0 1 2.25-2.25h4.3q1.2 0 1.9.9l1.6 2.1h7.2a2.25 2.25 0 0 1 2.25 2.25v9a2.25 2.25 0 0 1-2.25 2.25h-15a2.25 2.25 0 0 1-2.25-2.25";
/// The sheet in front, and what shows of the one behind it.
const sheets = "M10.5 8.25H18a2.25 2.25 0 0 1 2.25 2.25V18a2.25 2.25 0 0 1-2.25 2.25h-7.5a2.25 2.25 0 0 1-2.25-2.25v-7.5a2.25 2.25 0 0 1 2.25-2.25M15.75 8.25V6a2.25 2.25 0 0 0-2.25-2.25H6a2.25 2.25 0 0 0-2.25 2.25v7.5a2.25 2.25 0 0 0 2.25 2.25h2.25";

const outlines = .{
    .back = "M15 5l-7 7 7 7",
    .forward = "M9 5l7 7-7 7",
    .up = "M5.25 10.5l6-6 6 6M11.25 4.5v15",
    .down = "M5.25 13.5l6 6 6-6M11.25 19.5v-15",
    .expand = "M5 9l7 7 7-7",
    .close = "M6 6l12 12M18 6L6 18",
    .sidebar = frame ++ "M8.25 3.75v16.5",
    .search = "M17.25 10.5a6.75 6.75 0 1 1-13.5 0 6.75 6.75 0 1 1 13.5 0M15.5 15.5l5.5 5.5",
    .folder = folder,
    .new_folder = folder ++ "M8.25 14.25h6m-3-3v6",
    .list = "M8.25 3.75h12M8.25 11.25h12M8.25 18.75h12M3.75 3.75h.1M3.75 11.25h.1M3.75 18.75h.1",
    .grid = "M3.75 3.75h6v6h-6zM14.25 3.75h6v6h-6zM3.75 14.25h6v6h-6zM14.25 14.25h6v6h-6z",
    .home = "M2.25 11.25L12 3l9.75 8.25M5.25 9v9a2.25 2.25 0 0 0 2.25 2.25h9a2.25 2.25 0 0 0 2.25-2.25V9M9.75 20.25v-6h4.5v6",
    .recent = "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 6.8V12l3.3 2.1",
    .star = "M12 2.5l3 6.1 6.8 1-4.9 4.8 1.1 6.7-6-3.2-6 3.2 1.1-6.7-4.9-4.8 6.8-1z",
    .desktop = "M4.5 3.75h15a2.25 2.25 0 0 1 2.25 2.25v7.5a2.25 2.25 0 0 1-2.25 2.25h-15a2.25 2.25 0 0 1-2.25-2.25V6a2.25 2.25 0 0 1 2.25-2.25M12 15.75v4.5M8.25 20.25h7.5",
    .documents = "M12.75 2.25H7.5a2.25 2.25 0 0 0-2.25 2.25v15a2.25 2.25 0 0 0 2.25 2.25h9a2.25 2.25 0 0 0 2.25-2.25V8.25zM12.75 2.25v6h6M9.4 12.75h5.2M9.4 17.25h5.2",
    .downloads = "M11.25 3v11.6M6 9.75L11.25 15l5.25-5.25M2.25 15.75V18a2.25 2.25 0 0 0 2.25 2.25H18a2.25 2.25 0 0 0 2.25-2.25v-2.25",
    .pictures = "M6 3.75h12a2.25 2.25 0 0 1 2.25 2.25v12a2.25 2.25 0 0 1-2.25 2.25H6a2.25 2.25 0 0 1-2.25-2.25V6a2.25 2.25 0 0 1 2.25-2.25M3.75 16.5l4.5-4.5 4.5 4.5 3-3 4.5 4.5M16.4 8.25a.65.65 0 1 1-1.3 0 .65.65 0 1 1 1.3 0",
    .music = "M8.25 18a3 3 0 1 1-6 0 3 3 0 1 1 6 0V5.25l12-2.25v12.75a3 3 0 1 1-6 0 3 3 0 1 1 6 0",
    .videos = frame ++ "M9.75 8.25l6 3.75-6 3.75z",
    .code = "M7 7l-5 5 5 5M17 7l5 5-5 5M14 4l-4 16",
    .trash = "M3 6.75h18M8.25 6.75V4.5a2.25 2.25 0 0 1 2.25-2.25h3a2.25 2.25 0 0 1 2.25 2.25v2.25M5.25 6.75V19.5a2.25 2.25 0 0 0 2.25 2.25h9a2.25 2.25 0 0 0 2.25-2.25V6.75M9.75 11.25v6M14.25 11.25v6",
    .disk = "M2.25 11.25l2.8-6q.7-1.5 2.3-1.5h9.3q1.6 0 2.3 1.5l2.8 6V18a2.25 2.25 0 0 1-2.25 2.25h-15a2.25 2.25 0 0 1-2.25-2.25zM2.25 11.25h19.5M6.75 15.75h.1M9.75 15.75h.1",
    .copy = sheets,
    .paste = "M8.25 3.75H7.5a2.25 2.25 0 0 0-2.25 2.25v13.5a2.25 2.25 0 0 0 2.25 2.25h9a2.25 2.25 0 0 0 2.25-2.25V6a2.25 2.25 0 0 0-2.25-2.25h-.75M8.25 2.25h7.5v4.5h-7.5zM9.4 12.75h5.2M9.4 17.25h2.6",
    .edit = "M3.75 20.25l1-4.3L16 4.7q1.4-1.4 2.85 0l.45.45q1.4 1.45 0 2.85L8.05 19.25zM13.5 20.25h6.75",
    .show = "M2 12Q12-3 22 12 12 27 2 12M15 12a3 3 0 1 1-6 0 3 3 0 1 1 6 0",
    .restore = "M3.75 5.25v6h6M3.75 11.25a8.3 8.3 0 1 1 2 7",
    .check = "M4 12l5 5L20 6",
    .sort = "M3.75 5.25h9M3.75 11.25h6M3.75 17.25h3M17.25 5.25v13.5M13.5 15l3.75 3.75L21 15",
    .more = "M5 12h.01M12 12h.01M19 12h.01",
    .cut = "M6 9a3 3 0 1 0 0-6 3 3 0 1 0 0 6M6 21a3 3 0 1 0 0-6 3 3 0 1 0 0 6M8.5 7.8L20 19M8.5 16.2L20 5",
    .terminal = frame ++ "M6.75 9l3 3-3 3M12.75 15.75h4.5",
    .window = frame ++ "M2.25 8.25h19.5",
    .copy_path = sheets ++ "M12.6 17l3.3-5.5",
    .info = "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 11.2v5.4M12 7.6l.01.01",
    .person = "M16 7.5a4 4 0 1 1-8 0 4 4 0 1 1 8 0M4 21q0-7 8-7q8 0 8 7",
    .people = "M12.5 8a3.5 3.5 0 1 1-7 0 3.5 3.5 0 1 1 7 0M2 20q0-6.5 7-6.5q7 0 7 6.5M16 4.8a3.5 3.5 0 0 1 0 6.4M18.5 14.4q3.5 1.4 3.5 5.6",
    .globe = "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M3 12h18M12 3q-8 9 0 18 8-9 0-18",
    .link = "M7 17L17.25 6.75M8.25 6.75h9v9",
    .outside = "M13.5 3.75h6.75v6.75M20.25 3.75l-9 9M18.75 14.25V18a2.25 2.25 0 0 1-2.25 2.25H6a2.25 2.25 0 0 1-2.25-2.25V7.5a2.25 2.25 0 0 1 2.25-2.25h3.75",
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
    /// Which points are on an upright line, and which on a level one.
    straight: [most][2]bool = @splat(@splat(false)),

    fn add(o: *Outline, p: [2]f32) void {
        o.points[o.count] = p;
        o.count += 1;
    }
    /// A straight line from the last point.
    fn line(o: *Outline, p: [2]f32) void {
        const from = o.points[o.count - 1];
        o.add(p);
        for (0..2) |i| if (from[i] == p[i] and from[1 - i] != p[1 - i]) {
            o.straight[o.count - 2][i] = true;
            o.straight[o.count - 1][i] = true;
        };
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

/// Draws symbol `n` in the square `box`, from the nearest whole pixel on.
pub fn stroke(canvas: *draw.Canvas, n: Name, box: draw.Rect, color: draw.Color) void {
    const o = table.getPtrConst(n);
    const width: f32 = switch (n) {
        .more => 3.6,
        .link => 3.2,
        else => 1.75,
    };
    const s = canvas.scale;
    const r: draw.Rect = .{ .x = s.snap(box.x) / s.factor(), .y = s.snap(box.y) / s.factor(), .w = box.w, .h = box.h };
    var points = o.points;
    sharpen(points[0..o.count], o.straight[0..o.count], width, r.w * s.factor() / field);
    canvas.stroke(r, .{ field, field }, points[0..o.count], o.ends[0..o.strokes], false, width * r.w / field, color);
}

/// The arrow of something that opens: down at 0, up at 1, and on its way between them.
pub fn chevron(canvas: *draw.Canvas, box: draw.Rect, up: f32, color: draw.Color) void {
    const by = 3.5 * (1 - 2 * up);
    const points = [_][2]f32{ .{ 5, 12.5 - by }, .{ 12, 12.5 + by }, .{ 19, 12.5 - by } };
    canvas.stroke(box, .{ field, field }, &points, &.{3}, false, 1.75 * box.w / field, color);
}

/// Moves straight lines `width` thick to the nearest whole pixels, of which there are `k` to one of
/// the field: in the middle of one, or between two where they are about two wide.
fn sharpen(points: [][2]f32, straight: []const [2]bool, width: f32, k: f32) void {
    const middle: f32 = if (@mod(@round(width * k), 2) == 1) 0.5 else 0;
    for (points, straight) |*p, is| for (p, is) |*v, yes| {
        if (yes) v.* = (@round(v.* * k - middle) + middle) / k;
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
            o.line(at);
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
                    o.line(at);
                },
                'h' => {
                    at[0] = by[0] + first;
                    o.line(at);
                },
                'v' => {
                    at[1] = by[1] + first;
                    o.line(at);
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

test "straight lines lie on whole pixels where a symbol is 16 wide" {
    for (std.enums.values(Name)) |n| {
        const o = table.getPtrConst(n);
        for (o.points[0..o.count], o.straight[0..o.count]) |p, is| for (p, is) |v, yes| {
            // The clock's hand, the screen's foot and three dots are in the middle.
            if (yes and v != 12) try std.testing.expectApproxEqAbs(0.5, @mod(v * 16 / field, 1), 0.001);
        };
    }
}

test "straight lines are moved to whole pixels at other scales, and nothing else is" {
    for (std.enums.values(Name)) |n| for ([_]f32{ 14, 16, 20, 24, 28, 32 }) |size| {
        const o = table.getPtrConst(n);
        var points = o.points;
        const k = size / field;
        sharpen(points[0..o.count], o.straight[0..o.count], 1.75, k);
        const middle: f32 = if (size < 21) 0.5 else 0;
        for (points[0..o.count], o.points[0..o.count], o.straight[0..o.count]) |p, was, is| for (p, was, is) |v, old, yes| {
            if (!yes) try std.testing.expectEqual(old, v) else {
                const at = v * k - middle;
                try std.testing.expectApproxEqAbs(@round(at), at, 0.001);
                try std.testing.expect(@abs(v - old) * k <= 0.501);
            }
        };
        // Drawn as they are where they are right already.
        if (size == 32) for (points[0..o.count], o.points[0..o.count]) |p, was| for (p, was) |v, old| if (old != 12) try std.testing.expectApproxEqAbs(old, v, 0.001);
    };
}
