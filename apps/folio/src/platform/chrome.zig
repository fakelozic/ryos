//! The window without a title bar: it asks the compositor for none, cuts its own round corners, keeps
//! the blur behind that shape, and resizes from its edges. Copied from ryos's tally (the same file
//! is in buzz, glance and tally) until zui has a window frame (zui NEXT_PLAN, M2).

const std = @import("std");
const zui = @import("zui");

const draw = zui.draw;
const surface = zui.surface;
const Shape = zui.input.Shape;
const Edge = zui.wl.protocol.xdg_toplevel.ResizeEdge;

/// How far along each side the corner's curve reaches, in logical pixels.
///
/// The corners are concentric with the tab (top left) and the mode badge (bottom left) just
/// inside them: outer radius = inner radius + inset, so the band between the two curves keeps
/// its width all the way round. Both are the reference's `--curve` (exponent 2^1.55 ≈ 2.93),
/// radius 5 and 4, 6 px from the left, the tab 5 px from the top and the badge 4.3 to 6.4 px from
/// the bottom (it is centred in a bar whose height follows the width). That asks for 5 + 5.5 =
/// 10.5 at the tab and about 4 + 5.5 = 9.5 at the badge; zui's shapes have one radius for all
/// four corners, so 10.
pub const radius: f32 = 10;
/// The corners' superellipse exponent, 2^1.25 (CSS `superellipse(1.25)`). The curve parallel to a
/// superellipse, a few pixels out, is rounder than the superellipse itself, so the window's
/// exponent is lower than the inner one; still above 2, so the curve meets the sides without a
/// jump in curvature (G2). Measured by `band` (the test below) at 1×, sides 6 and 5 px: the band
/// is 5.58 px at 45° round the tab (mean of the sides 5.5), 5.40 round the badge at 920 wide
/// (mean 5.56). The old 26 px at exponent 5 pinched both to 4.48 and 4.64.
pub const exponent: f32 = 2.3784142;
/// How far in from a side a press resizes the window.
const side: f32 = 5;
/// How far along the sides a corner's grip reaches, where the curve is.
const corner: f32 = 20;
/// The faint outline that keeps the window apart from what is behind it, since there is no frame
/// or compositor shadow.
const outline: draw.Color = draw.Color.white.withAlpha(0.09);

/// What a window without a title bar passes to `Toplevel.init`.
pub const decorations: surface.toplevel.Decorations = .client;

/// Whether the corners are cut: only while the window floats. Maximized, tiled or full screen it
/// meets the screen's edges, and square corners belong there. Never on RyOS, which rounds every window
/// and draws its edge itself.
pub fn rounded(t: *const surface.Toplevel) bool {
    return surface.Chrome.rounded(t);
}

/// The `xdg_toplevel.ResizeEdge` a press at (`x`, `y`), in logical window pixels, would resize
/// from, or 0 for none.
pub fn edgeAt(t: *const surface.Toplevel, x: f32, y: f32) u32 {
    if (!t.states.floating()) return 0;
    if (t.min_size != null and t.max_size != null and std.meta.eql(t.min_size.?, t.max_size.?)) return 0;
    const size = t.size();
    const w: f32 = @floatFromInt(size[0]);
    const h: f32 = @floatFromInt(size[1]);
    const left = x < side;
    const right = x >= w - side;
    const top = y < side;
    const bottom = y >= h - side;
    const near_left = x < corner;
    const near_right = x >= w - corner;
    const near_top = y < corner;
    const near_bottom = y >= h - corner;
    if ((top and near_left) or (left and near_top)) return Edge.top_left;
    if ((top and near_right) or (right and near_top)) return Edge.top_right;
    if ((bottom and near_left) or (left and near_bottom)) return Edge.bottom_left;
    if ((bottom and near_right) or (right and near_bottom)) return Edge.bottom_right;
    if (top) return Edge.top;
    if (bottom) return Edge.bottom;
    if (left) return Edge.left;
    if (right) return Edge.right;
    return 0;
}

/// The cursor over `edge`, or null for none (the app's own cursor).
pub fn cursor(edge: u32) ?Shape {
    return switch (edge) {
        Edge.top => .n_resize,
        Edge.bottom => .s_resize,
        Edge.left => .w_resize,
        Edge.right => .e_resize,
        Edge.top_left => .nw_resize,
        Edge.top_right => .ne_resize,
        Edge.bottom_left => .sw_resize,
        Edge.bottom_right => .se_resize,
        else => null,
    };
}

/// The size and roundness the blur was last asked for.
pub const Shown = struct { size: [2]u32 = .{ 0, 0 }, round: bool = false };

/// Asks for blur behind the window's shape only, so its cut corners stay clear. Call it on every
/// update: it sends nothing while the size and states stay the same, and says when they changed,
/// so the whole window is drawn again (its corners came or went).
pub fn blur(t: *surface.Toplevel, last: *Shown) !bool {
    const size = t.size();
    const round = rounded(t);
    if (size[0] == 0 or size[1] == 0) return false;
    if (std.meta.eql(size, last.size) and round == last.round) return false;
    last.* = .{ .size = size, .round = round };
    if (!round) {
        try t.setBlur(&.{.{ 0, 0, @intCast(size[0]), @intCast(size[1]) }});
        return true;
    }
    var rows: [96]draw.DeviceRect = undefined;
    const box: draw.Rect = .{ .x = 0, .y = 0, .w = @floatFromInt(size[0]), .h = @floatFromInt(size[1]) };
    const got = draw.canvas.shapeRegion(box, radius, exponent, &rows);
    var rects: [96][4]i32 = undefined;
    for (got, rects[0..got.len]) |r, *out| out.* = .{ r.x0, r.y0, @intCast(r.width()), @intCast(r.height()) };
    try t.setBlur(rects[0..got.len]);
    return true;
}

/// What `finish` paints over, which stays where it is when the text scrolls (`Surface.damageChange`).
pub fn edges(t: *const surface.Toplevel) draw.Edges {
    if (!rounded(t)) return .{};
    const scale = t.surface.wanted();
    return .{
        .corner = @intFromFloat(@ceil(scale.px(radius)) + 1),
        .line = @intFromFloat(@ceil(scale.line(1))),
    };
}

/// After the app has painted: clears what lies outside the corners, smooths the curve, and draws
/// the outline. Only inside `redraw`, the pixels painted this frame, so none is cut twice.
/// `scale` is the window's own scale (not an app's zoom).
pub fn finish(t: *const surface.Toplevel, pixels: []u32, width: usize, height: usize, scale: draw.Scale, redraw: []const draw.DeviceRect) void {
    if (rounded(t)) cutCorners(pixels, width, height, scale, t.size(), redraw);
}

/// `finish` for a window of logical `size` that floats, without the window (pictures of the app).
pub fn cutCorners(pixels: []u32, width: usize, height: usize, scale: draw.Scale, size: [2]u32, redraw: []const draw.DeviceRect) void {
    const box: draw.Rect = .{ .x = 0, .y = 0, .w = @floatFromInt(size[0]), .h = @floatFromInt(size[1]) };
    var canvas: draw.Canvas = .init(pixels, width, height, .argb8888, scale);
    const shape = canvas.shapeOf(box, radius, exponent);
    // A corner's curve stays within its radius of both sides.
    const reach: i32 = @intFromFloat(@ceil(scale.px(radius)) + 1);
    const w: i32 = @intCast(width);
    const h: i32 = @intCast(height);
    const corners = [4]draw.DeviceRect{
        .{ .x0 = 0, .y0 = 0, .x1 = reach, .y1 = reach },
        .{ .x0 = w - reach, .y0 = 0, .x1 = w, .y1 = reach },
        .{ .x0 = 0, .y0 = h - reach, .x1 = reach, .y1 = h },
        .{ .x0 = w - reach, .y0 = h - reach, .x1 = w, .y1 = h },
    };
    const table = corner_table.get(&shape, reach);
    for (redraw) |r| {
        const area = r.meet(draw.DeviceRect.whole(width, height));
        if (area.isEmpty()) continue;
        for (corners) |c| cut(pixels, width, &shape, area.meet(c), table);
        canvas.clip = area;
        canvas.box(box, .{ .radius = radius, .exponent = exponent, .border = .{ .width = 1, .color = outline } });
    }
}

/// A window corner, for `band`.
pub const Corner = enum { top_left, top_right, bottom_left, bottom_right };

/// The band between the window's edge and a box drawn just inside one of its corners, in device
/// pixels. Concentric corners keep it the same width all the way round: `diagonal` between the
/// two sides, and nowhere narrower or wider than they are.
pub const Band = struct {
    /// From the window's left (or right) edge to the box's.
    side_x: f32,
    /// From the window's top (or bottom) edge to the box's.
    side_y: f32,
    /// From the box's corner curve where it faces the window's corner at 45°, out along that
    /// normal to the window's edge.
    diagonal: f32,
    /// The narrowest and the widest the band is along the box's corner curve, each measured out
    /// along the curve's normal.
    least: f32,
    most: f32,
};

/// Measures the band between `window`'s edge and `inner`'s at corner `at`: both are device
/// shapes (`Canvas.shapeOf`), whose edge is where `distance` is 0, the curve drawn half covered.
pub fn band(window: draw.canvas.Shape, inner: draw.canvas.Shape, at: Corner) Band {
    const left = at == .top_left or at == .bottom_left;
    const top = at == .top_left or at == .top_right;
    // Work in the corner's own frame: u and v count inward from the window's two edges.
    const side_x: f64 = if (left) (inner.cx - inner.hw) - (window.cx - window.hw) else (window.cx + window.hw) - (inner.cx + inner.hw);
    const side_y: f64 = if (top) (inner.cy - inner.hh) - (window.cy - window.hh) else (window.cy + window.hh) - (inner.cy + inner.hh);
    const r: f64 = inner.r;
    const e: f64 = inner.e;
    const steps = 90;
    var least: f64 = std.math.inf(f64);
    var most: f64 = 0;
    var diagonal: f64 = 0;
    for (0..steps + 1) |i| {
        const t = std.math.pi / 2.0 * @as(f64, @floatFromInt(i)) / steps;
        // A point on the box's corner curve, measured from the curve's centre (qx, qy >= 0)...
        const qx = r * std.math.pow(f64, @max(@cos(t), 0), 2 / e);
        const qy = r * std.math.pow(f64, @max(@sin(t), 0), 2 / e);
        // ...and its outward normal, the gradient of (qx/r)^e + (qy/r)^e, towards the corner.
        var nx = std.math.pow(f64, qx / r, e - 1);
        var ny = std.math.pow(f64, qy / r, e - 1);
        if (i == steps / 2) {
            nx = 1;
            ny = 1;
        }
        const len = @sqrt(nx * nx + ny * ny);
        const gap = outTo(window, side_x + r - qx, side_y + r - qy, -nx / len, -ny / len);
        least = @min(least, gap);
        most = @max(most, gap);
        if (i == steps / 2) diagonal = gap;
    }
    return .{
        .side_x = @floatCast(side_x),
        .side_y = @floatCast(side_y),
        .diagonal = @floatCast(diagonal),
        .least = @floatCast(least),
        .most = @floatCast(most),
    };
}

/// How far from (`u`, `v`), inside `window`'s corner frame, the ray along (`dx`, `dy`) (a unit
/// vector pointing out) meets the window's edge.
fn outTo(window: draw.canvas.Shape, u: f64, v: f64, dx: f64, dy: f64) f64 {
    const R: f64 = window.r;
    const E: f64 = window.e;
    const inside = struct {
        fn at(rr: f64, ee: f64, x: f64, y: f64) bool {
            if (x < 0 or y < 0) return false;
            if (x >= rr or y >= rr) return true;
            return std.math.pow(f64, (rr - x) / rr, ee) + std.math.pow(f64, (rr - y) / rr, ee) <= 1;
        }
    }.at;
    var lo: f64 = 0;
    var hi: f64 = u + v + 1;
    for (0..80) |_| {
        const mid = (lo + hi) / 2;
        if (inside(R, E, u + mid * dx, v + mid * dy)) lo = mid else hi = mid;
    }
    return (lo + hi) / 2;
}

/// What `cut` does to each pixel of the top-left corner square, kept while the shape stays the
/// same: the other three corners are its mirror images. Mirrored about the shape's centre, a
/// pixel's distance is the same float (`|px - cx|` of whole and half numbers is exact).
const CornerTable = struct {
    const size = 128;
    const keep: u16 = 0xffff;
    shape: ?draw.canvas.Shape = null,
    reach: i32 = 0,
    /// `fade`'s factor (0 clears), or `keep` for a pixel wholly inside.
    k: [size * size]u16 = undefined,

    fn get(t: *CornerTable, shape: *const draw.canvas.Shape, reach: i32) ?*const CornerTable {
        if (reach > size or reach <= 0) return null;
        // The mirror of the top-left corner must be a whole pixel away: 2 * cx and 2 * cy whole.
        if (@floor(2 * shape.cx) != 2 * shape.cx or @floor(2 * shape.cy) != 2 * shape.cy) return null;
        if (@floor(shape.cx - shape.hw) != shape.cx - shape.hw or @floor(shape.cy - shape.hh) != shape.cy - shape.hh) return null;
        if (t.shape) |s| if (std.meta.eql(s, shape.*) and t.reach == reach) return t;
        const x0: i32 = @intFromFloat(shape.cx - shape.hw);
        const y0: i32 = @intFromFloat(shape.cy - shape.hh);
        for (0..@intCast(reach)) |j| for (0..@intCast(reach)) |i| {
            const x = x0 + @as(i32, @intCast(i));
            const y = y0 + @as(i32, @intCast(j));
            const d = shape.distance(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5);
            const cover = std.math.clamp(0.5 - d, 0, 1);
            t.k[j * size + i] = if (cover >= 1) keep else if (cover <= 0) 0 else @intFromFloat(@round(cover * 256));
        };
        t.shape = shape.*;
        t.reach = reach;
        return t;
    }

    /// The factor for pixel (`x`, `y`), or null when its mirror lies outside the table.
    fn at(t: *const CornerTable, x: i32, y: i32) ?u16 {
        const s = t.shape.?;
        const x0: i32 = @intFromFloat(s.cx - s.hw);
        const y0: i32 = @intFromFloat(s.cy - s.hh);
        const mx: i32 = @intFromFloat(2 * s.cx);
        const my: i32 = @intFromFloat(2 * s.cy);
        // Pixel x mirrors to 2cx - 1 - x.
        const fx = if (@as(f32, @floatFromInt(x)) + 0.5 < s.cx) x else mx - 1 - x;
        const fy = if (@as(f32, @floatFromInt(y)) + 0.5 < s.cy) y else my - 1 - y;
        const i = fx - x0;
        const j = fy - y0;
        if (i < 0 or j < 0 or i >= t.reach or j >= t.reach) return null;
        return t.k[@as(usize, @intCast(j)) * size + @as(usize, @intCast(i))];
    }
};

var corner_table: CornerTable = .{};

/// Scales each pixel of `r` by how much of it lies inside `shape`: 0 outside, a fraction on the
/// curve. Premultiplied pixels, so all four channels scale together.
fn cut(pixels: []u32, stride: usize, shape: *const draw.canvas.Shape, r: draw.DeviceRect, table: ?*const CornerTable) void {
    if (r.isEmpty()) return;
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            const i = @as(usize, @intCast(y)) * stride + @as(usize, @intCast(x));
            if (table) |t| if (t.at(x, y)) |k| {
                if (k != CornerTable.keep) pixels[i] = scaleBy(pixels[i], k);
                continue;
            };
            const d = shape.distance(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5);
            const cover = std.math.clamp(0.5 - d, 0, 1);
            if (cover >= 1) continue;
            pixels[i] = fade(pixels[i], cover);
        }
    }
}

/// `fade` with its factor already worked out (0 clears).
fn scaleBy(px: u32, k: u32) u32 {
    if (k == 0) return 0;
    const rb = ((px & 0x00ff00ff) * k >> 8) & 0x00ff00ff;
    const ag = ((px >> 8 & 0x00ff00ff) * k) & 0xff00ff00;
    return rb | ag;
}

fn fade(px: u32, cover: f32) u32 {
    if (cover <= 0) return 0;
    const k: u32 = @intFromFloat(@round(cover * 256));
    const rb = ((px & 0x00ff00ff) * k >> 8) & 0x00ff00ff;
    const ag = ((px >> 8 & 0x00ff00ff) * k) & 0xff00ff00;
    return rb | ag;
}

test "fade keeps a pixel whole at full cover and clears it at none" {
    try std.testing.expectEqual(@as(u32, 0x80402010), fade(0x80402010, 1));
    try std.testing.expectEqual(@as(u32, 0), fade(0xffffffff, 0));
    try std.testing.expectEqual(@as(u32, 0x7f7f7f7f), fade(0xfefefefe, 0.5));
}

test "the edges resize, the inside doesn't" {
    var t: surface.Toplevel = undefined;
    t.states = .{};
    t.min_size = null;
    t.max_size = null;
    t.surface.size = .{ 300, 200 };
    try std.testing.expectEqual(Edge.top_left, edgeAt(&t, 1, 1));
    try std.testing.expectEqual(Edge.top_left, edgeAt(&t, 12, 2));
    try std.testing.expectEqual(Edge.top, edgeAt(&t, 150, 2));
    try std.testing.expectEqual(Edge.bottom_right, edgeAt(&t, 298, 190));
    try std.testing.expectEqual(Edge.right, edgeAt(&t, 297, 100));
    try std.testing.expectEqual(@as(u32, 0), edgeAt(&t, 150, 100));
    t.states.maximized = true;
    try std.testing.expectEqual(@as(u32, 0), edgeAt(&t, 1, 1));
}

const BandCase = struct { width: f32, height: f32, scale: draw.Scale };

/// The app whose corners are measured: the panel's button is in the top left one, under the pointer so
/// that its box shows, and the mode in the bottom left.
const Corners = struct {
    fonts: @import("zui").text.Fonts,
    app: App,
    list: draw.List,

    const App = @import("../App.zig");
    const Shell = @import("../view/Shell.zig");

    fn init(c: *Corners) !void {
        const gpa = std.testing.allocator;
        c.fonts = @import("../test_fonts.zig").fonts();
        try c.app.init(gpa, std.testing.io, std.Io.Dir.cwd(), "", "x\n", null, &c.fonts);
        c.list = .init(gpa);
    }

    fn deinit(c: *Corners) void {
        c.list.deinit();
        c.app.deinit();
    }

    /// The bands at a window `w` by `h`, drawn at `scale`.
    fn bands(c: *Corners, w: f32, h: f32, scale: draw.Scale) ![2]Band {
        if (c.app.size[0] != w or c.app.size[1] != h) {
            c.app.resize(w, h);
            try c.app.paint(&c.list);
            c.app.presented();
        }
        const m = &c.app.view.m;
        const window = draw.canvas.Shape.init((draw.Rect{ .w = w, .h = h }).snap(scale), scale.px(radius), exponent);
        const panel = draw.canvas.Shape.init(c.app.shell.rectOf(.panel).?.snap(scale), scale.px(m.tab_radius), Shell.curve);
        const mode = draw.canvas.Shape.init(c.app.shell.rectOf(.mode).?.snap(scale), scale.px(m.badge_radius), Shell.curve);
        return .{ band(window, panel, .top_left), band(window, mode, .bottom_left) };
    }
};

test "the window's corner keeps an even band around the first button and the mode" {
    var c: Corners = undefined;
    try c.init();
    defer c.deinit();
    const scales = [_]draw.Scale{ .one, .{ .per120 = 150 }, .whole(2) };
    // The reference's three widths: the band's middle is the mean of its sides, within half a
    // device pixel.
    for ([_][2]f32{ .{ 1280, 800 }, .{ 920, 724 }, .{ 728, 724 } }) |size| for (scales) |scale| {
        for (try c.bands(size[0], size[1], scale)) |b| {
            const mean = (b.side_x + b.side_y) / 2;
            if (@abs(b.diagonal - mean) > 0.5) std.debug.print("{d}x{d} at {d}: {any}\n", .{ size[0], size[1], scale.factor(), b });
            try std.testing.expect(@abs(b.diagonal - mean) <= 0.5);
            try std.testing.expect(b.least >= @min(b.side_x, b.side_y) - 0.5);
            try std.testing.expect(b.most <= @max(b.side_x, b.side_y) + 0.5);
        }
    };
    // Every width: the band never gets narrower or wider than its two sides by more than half a
    // device pixel. (The badge's bottom gap moves between 4.3 and 6.4 px as the bars' sizes
    // follow the width, so only the ends of that range are tested against the mean above.)
    var w: f32 = 600;
    while (w <= 2000) : (w += 7) for (scales) |scale| {
        for (try c.bands(w, 700, scale)) |b| {
            if (!(b.least >= @min(b.side_x, b.side_y) - 0.5 and b.most <= @max(b.side_x, b.side_y) + 0.5))
                std.debug.print("{d} wide at {d}: {any}\n", .{ w, scale.factor(), b });
            try std.testing.expect(b.least >= @min(b.side_x, b.side_y) - 0.5);
            try std.testing.expect(b.most <= @max(b.side_x, b.side_y) + 0.5);
        }
    };
}
