//! The small symbols, stroked: SVG path data on a 24 × 24 field from the design, made into points
//! while compiling.

const std = @import("std");
const zui = @import("zui");
const draw = zui.draw;

const outlines = .{
    .sun = "M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.5 1.5m11 11L19 19M5 19l1.5-1.5m11-11L19 5 M17 12a5 5 0 1 1-10 0 5 5 0 1 1 10 0",
    .moon = "M20.8 14A9 9 0 0 1 10 3.2 9 9 0 1 0 20.8 14Z",
    .more = "M5 12h.1M12 12h.1M19 12h.1",
    .down = "m6 9 6 6 6-6",
    .right = "m9 6 6 6-6 6",
    .left = "m15 6-6 6 6 6",
    .close = "m6 6 12 12M6 18 18 6",
    .arrow = "M12 4v16m-6-6 6 6 6-6",
    .up = "M12 20V4m-6 6 6-6 6 6",
    .lock = "M5 11h14v10H5zM8 11V7a4 4 0 0 1 8 0v4M12 15v2",
    .check = "m4 12 5 5L20 6",
    .pause = "M8 5v14m8-14v14",
    .play = "m6 4 13 8-13 8Z",
    .search = "M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0m-2 5 6 6",
    .sliders = "M3 7h5m4 0h9M3 17h10m4 0h4M8 5h4v4H8zM13 15h4v4h-4z",
    .cpu = "M5 5h14v14H5zM9 9h6v6H9zM9 2v3m6-3v3M9 19v3m6-3v3M2 9h3m-3 6h3m14-6h3m-3 6h3",
    .mem = "M2 6h20v11H2zM6 10v3m4-3v3m4-3v3m4-3v3M5 17v2m4-2v2m6-2v2m4-2v2",
    .gpu = "M2 5h20v13H2zM7 18v2m3-2v2M13 11.5a3.5 3.5 0 1 1-7 0 3.5 3.5 0 1 1 7 0M17 10h1m-1 3h1",
    .disk = "M2 14l4-9h12l4 9v5H2zM2 14h20M6 16.5h.25m3 0h.25",
    .net = "M2 8a16 16 0 0 1 20 0M5 12a11 11 0 0 1 14 0m-11 4a6 6 0 0 1 8 0M12 20h.1",
    .inspect = "M20 12a8 8 0 1 1-16 0 8 8 0 1 1 16 0M12 2v4m0 12v4M2 12h4m12 0h4m-10 0h.1",
    .info = "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 10.3v6.8m0-10.25v.05",
    .line = "M1 17h6V9h6v4h5V6h5",
    .tree = "M4 4h5v5H4zM6 9v9h8m0-3h6v6h-6zM6 12h5l3-5m0-3h6v6h-6z",
    .download = "M12 3v12m-5-5 5 5 5-5M4 16v4h16v-4",
    .reset = "M3 11a9 9 0 1 1 2 7M3 4v7h7",
    .keyboard = "M2 5h20v14H2zM6 10h.1m4 0h.1m4 0h.1m4 0h.1M8 14h8",
    .user = "M16 8a4 4 0 1 1-8 0 4 4 0 1 1 8 0M4 20a8 6 0 0 1 16 0",
    .jump = "M6 18 18 6M7 6h11v11",
    .pin = "M8 3h8l-1 7 4 4H5l4-4zM12 14v7",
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

/// Draws symbol `n` in the square `box`, from the nearest whole pixel on. `heavy` for one that has
/// to be seen beside small words.
pub fn add(list: *draw.List, s: draw.Scale, n: Name, box: draw.Rect, color: draw.Color, heavy: bool) error{OutOfMemory}!void {
    const o = table.getPtrConst(n);
    const width: f32 = switch (n) {
        .more => 3.7,
        .pause => 3,
        else => if (heavy) 2.4 else 1.7,
    };
    var r: draw.Rect = .{ .x = s.snap(box.x) / s.factor(), .y = s.snap(box.y) / s.factor(), .w = box.w, .h = box.h };
    var points = o.points;
    if (n == .info) {
        // The ring goes where the "i" is sharp, in the middle of a pixel: moved alone, the "i" would
        // stand beside the ring's middle. Capitals and digits have theirs in the middle of one too.
        r.x = onMiddle(s, box.x + box.w / 2) - box.w / 2;
        r.y = onMiddle(s, box.y + box.h / 2) - box.h / 2;
    } else sharpen(points[0..o.count], o.straight[0..o.count], width, r.w * s.factor() / field);
    var contours: [16][]const [2]f32 = undefined;
    var from: usize = 0;
    for (o.ends[0..o.strokes], contours[0..o.strokes]) |end, *c| {
        c.* = points[from..end];
        from = end;
    }
    try list.path(r, .{ field, field }, contours[0..o.strokes], .{ .stroke = color, .stroke_width = width * r.w / field });
}

/// The middle of the device pixel that `at` is in.
fn onMiddle(s: draw.Scale, at: f32) f32 {
    return (@floor(at * s.factor()) + 0.5) / s.factor();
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

test "the i stands in the middle of its ring, at any place and scale" {
    const Canvas = draw.Canvas;
    const n = 64;
    for ([_]u32{ 120, 150, 180, 240 }) |per| for ([_]f32{ 14, 15 }) |size| for ([_]f32{ 8, 8.3, 8.5, 8.8 }) |at| {
        const s: draw.Scale = .{ .per120 = per };
        var l: draw.List = .init(std.testing.allocator);
        defer l.deinit();
        try add(&l, s, .info, .{ .x = at, .y = at, .w = size, .h = size }, .white, false);
        var pixels: [n * n]u32 = @splat(0);
        var c: Canvas = .init(&pixels, n, n, .argb8888, s);
        var text: u8 = 0;
        draw.replay(&c, &l, &.{.whole(n, n)}, .{ .text = .{ .ctx = &text, .drawRun = noText } });
        // Left and right are alike, about the pixel the "i" is in.
        const middle: usize = @intFromFloat(@floor((at + size / 2) * s.factor()));
        for (0..n) |y| for (1..13) |d| {
            const a: i32 = @intCast(pixels[y * n + middle - d] >> 24);
            const b: i32 = @intCast(pixels[y * n + middle + d] >> 24);
            try std.testing.expect(@abs(a - b) <= 3);
        };
        try std.testing.expect(pixels[middle * n + middle] >> 24 > 150);
    };
}

fn noText(_: *anyopaque, _: *draw.Canvas, _: *const draw.list.Text, _: []const u8) void {}
