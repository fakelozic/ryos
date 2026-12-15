//! The window without a title bar: it asks the compositor for none, cuts its own round corners, keeps
//! the blur behind that shape, and resizes from its edges. The same file is in buzz, glance and
//! tally until zui has a window frame (zui NEXT_PLAN, M2).

const std = @import("std");
const zui = @import("zui");

const draw = zui.draw;
const surface = zui.surface;
const Shape = zui.input.Shape;
const Edge = zui.wl.protocol.xdg_toplevel.ResizeEdge;

/// How far along each side the corner's curve reaches, in logical pixels: Folio's window corner,
/// radius 10 at exponent 2^1.25, which the user's apps share. Nothing round near a corner of
/// tally's is concentric with it: the history column and the display meet the top and left
/// edges flat; the = key is a circle of radius 24, 19.5 px from the right and 14.5 from the
/// bottom, in either mode at that mode's width (Science keys in a window as narrow as Basic's
/// shrink it to radius 13.5, 16 and 25 px in); and under the pointer in Science, Deg (or Rad)
/// lights a pill of radius 6, 12 px from the left and the bottom. This curve leaves the square
/// corner by 2.5 px at 45° (the old 26 at exponent 5 by 3.4), and comes no nearer to anything
/// tally draws than the window's sides do (`scenes.cornerRoom`, tested).
pub const radius: f32 = 10;
/// The corners' superellipse exponent, 2^1.25 (CSS `superellipse(1.25)`), Folio's: rounder than
/// zui's G2 exponent 5, and still above 2, so the curve meets the sides without a jump in
/// curvature. Folio chose it so the band round its tab's corner (radius 5 at exponent 2.93) stays
/// even: a curve parallel to a superellipse a few pixels out is rounder than the superellipse.
/// Nothing in tally, buzz or glance is concentric with it. Their content keeps its own corners
/// (tally's round keys, buzz's and glance's boxes at exponent 5, glance's caption path), so here
/// it is only the corner the apps share.
pub const exponent: f32 = 2.3784142;
/// How far in from a side a press resizes the window.
const side: f32 = 5;
/// How far along the sides a corner's grip reaches, where the curve is.
const corner: f32 = 20;
/// How far the curve leaves the square corner at 45°, along each side: radius × (1 − 2^(−1/exponent)),
/// 2.53 px.
pub const depth: f32 = radius * (1 - std.math.pow(f32, 2, -1 / exponent));
comptime {
    // The corner's grip covers the whole curve, and the edge's grip is thicker than the curve is
    // deep, so a press on the first pixels drawn at 45° still resizes.
    std.debug.assert(corner >= radius);
    std.debug.assert(side > depth);
}
/// The faint outline that keeps the window apart from what is behind it, since there is no frame
/// or compositor shadow.
const outline: draw.Color = draw.Color.white.withAlpha(0.09);

/// What a window without a title bar passes to `Toplevel.init`.
pub const decorations: surface.toplevel.Decorations = .client;

/// Whether the corners are cut: only while the window floats. Maximized, tiled or full screen it
/// meets the screen's edges, and square corners belong there.
pub fn rounded(t: *const surface.Toplevel) bool {
    return t.states.floating();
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

/// What a region was last sent for: the window's logical size, whether it floated (its corners
/// cut), the scale it was drawn at in 120ths (the regions follow its device pixels), and, for the
/// opaque region, whether the app drew it opaque at all.
pub const Shown = struct { size: [2]u32 = .{ 0, 0 }, round: bool = false, scale: u32 = 0, solid: bool = false };

/// Asks for blur behind the window's drawn shape only (`blurRegion`), so its cut corners stay
/// clear. Call it on every update: it sends nothing while the size, states and scale stay the
/// same, and says when they changed, so the whole window is drawn again (its corners came or went).
pub fn blur(t: *surface.Toplevel, last: *Shown) !bool {
    const now = shownOf(t, false) orelse return false;
    if (std.meta.eql(now, last.*)) return false;
    last.* = now;
    var region: Region = undefined;
    var rects: [region_max][4]i32 = undefined;
    try t.setBlur(rectsOf(blurRegion(now.size, .{ .per120 = now.scale }, now.round, &region), &rects));
    return true;
}

/// Tells the compositor what of the window is opaque, when the app drew all of it opaque
/// (`solid`): all of it while it is maximized, tiled or full screen, and while it floats only the
/// logical pixels the corners leave wholly drawn (`opaqueRegion`). A compositor may skip what lies
/// under an opaque region, and would show black through a cut corner. Call it on every update
/// and whenever `solid` may have changed: it sends nothing while nothing changed.
pub fn markOpaque(t: *surface.Toplevel, last: *Shown, solid: bool) !void {
    const now = shownOf(t, solid) orelse return;
    if (std.meta.eql(now, last.*)) return;
    const was = last.solid;
    last.* = now;
    if (!solid) {
        if (was) try t.surface.setOpaqueRegion(null);
        return;
    }
    var region: Region = undefined;
    var rects: [region_max][4]i32 = undefined;
    try t.surface.setOpaqueRegion(rectsOf(opaqueRegion(now.size, .{ .per120 = now.scale }, now.round, &region), &rects));
}

fn shownOf(t: *const surface.Toplevel, solid: bool) ?Shown {
    const size = t.size();
    if (size[0] == 0 or size[1] == 0) return null;
    return .{ .size = size, .round = rounded(t), .scale = t.surface.wanted().per120, .solid = solid };
}

/// The regions are worked out pixel by pixel `rim` logical rows and columns in from each
/// corner: the curve reaches `radius` in, and one more takes a device pixel that straddles it.
/// Past that every device pixel is drawn whole.
const rim: i64 = @as(i64, @intFromFloat(@ceil(radius))) + 1;
/// The most rectangles a region takes: one per row of the two corner bands, one between them.
pub const region_max: usize = 2 * rim + 1;
/// A region's rectangles, in whole logical pixels.
pub const Region = [region_max]draw.DeviceRect;

/// Where to ask for blur behind a window of logical `size` drawn at `scale`, as rectangles of
/// whole logical pixels: all of it when it doesn't float (`round` false). Wayland regions are
/// whole logical pixels and the drawn curve isn't, so each row of a corner ends where the fewest
/// device pixels go wrong: at the whole-pixel edge with the least Σ (blurred ? 1 − coverage :
/// coverage) over the device pixels whose centres lie in that row, `coverage` being how much of
/// the pixel the window draws once its corners are cut (`coverAt`). A tie takes less blur. A
/// device pixel counts as blurred when its centre lies in the region, as when a compositor rounds
/// the scaled region to device pixels. Every device pixel lies in one row, and each row's ends
/// are free, so these edges also give the least sum over the whole window. The answer depends on
/// the scale: send it again when the scale changes (`blur` does).
pub fn blurRegion(size: [2]u32, scale: draw.Scale, round: bool, out: *Region) []draw.DeviceRect {
    return regionOf(size, scale, round, out, .blur);
}

/// The window's opaque part, for an app that draws every pixel opaque: all of it when it doesn't
/// float, and while it floats every logical pixel all of whose device pixels the corners leave
/// wholly drawn. A device pixel that the logical pixel only partly overlaps counts too, so a
/// compositor that rounds the region outwards never takes a cut pixel for an opaque one.
pub fn opaqueRegion(size: [2]u32, scale: draw.Scale, round: bool, out: *Region) []draw.DeviceRect {
    return regionOf(size, scale, round, out, .solid);
}

/// The window's shape on its buffer at `scale`, as `cutCorners` cuts it.
pub fn shapeAt(size: [2]u32, scale: draw.Scale) draw.canvas.Shape {
    const box: draw.Rect = .{ .w = @floatFromInt(size[0]), .h = @floatFromInt(size[1]) };
    return draw.canvas.Shape.init(box.snap(scale), scale.px(radius), exponent);
}

/// How much of device pixel (`x`, `y`) the window draws once its corners are cut: 1 inside, 0
/// outside, between on the curve. The same sum as `cut`'s.
pub fn coverAt(shape: *const draw.canvas.Shape, x: i64, y: i64) f32 {
    const d = shape.distance(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5);
    return std.math.clamp(0.5 - d, 0, 1);
}

const Kind = enum { blur, solid };

fn regionOf(size: [2]u32, scale: draw.Scale, round: bool, out: *Region, kind: Kind) []draw.DeviceRect {
    const w: i64 = size[0];
    const h: i64 = size[1];
    if (w == 0 or h == 0) return out[0..0];
    if (!round) {
        out[0] = .{ .x0 = 0, .y0 = 0, .x1 = @intCast(w), .y1 = @intCast(h) };
        return out[0..1];
    }
    const shape = shapeAt(size, scale);
    const buffer = scale.bufferSize(size[0], size[1]);
    const rows = @min(rim, @divFloor(h, 2));
    const cols = @min(rim, @divFloor(w, 2));
    const per: i64 = scale.per120;
    var n: usize = 0;
    var y: i64 = 0;
    while (y < h) {
        if (y >= rows and y < h - rows) {
            n = put(out, n, .{ .x0 = 0, .y0 = @intCast(rows), .x1 = @intCast(w), .y1 = @intCast(h - rows) });
            y = h - rows;
            continue;
        }
        const x0 = rowEnd(&shape, per, buffer, y, 0, cols, true, kind);
        const x1 = rowEnd(&shape, per, buffer, y, w - cols, w, false, kind);
        if (x1 > x0) n = put(out, n, .{ .x0 = @intCast(x0), .y0 = @intCast(y), .x1 = @intCast(x1), .y1 = @intCast(y + 1) });
        y += 1;
    }
    return out[0..n];
}

/// Adds row `r` to the region, joined to the one above when they line up.
fn put(out: *Region, n: usize, r: draw.DeviceRect) usize {
    if (n > 0 and out[n - 1].x0 == r.x0 and out[n - 1].x1 == r.x1 and out[n - 1].y1 == r.y0) {
        out[n - 1].y1 = r.y1;
        return n;
    }
    out[n] = r;
    return n + 1;
}

/// Row `y`'s end within logical columns [`c0`, `c1`), at the `left` side or the right.
fn rowEnd(shape: *const draw.canvas.Shape, per: i64, buffer: [2]u32, y: i64, c0: i64, c1: i64, left: bool, kind: Kind) i64 {
    switch (kind) {
        .blur => {
            const ys = within(centred(y, y + 1, per), buffer[1]);
            const xs = within(centred(c0, c1, per), buffer[0]);
            // From the least blur to the most; only a smaller sum moves the edge.
            var best: i64 = if (left) c1 else c0;
            var least = std.math.inf(f64);
            var i: i64 = 0;
            while (i <= c1 - c0) : (i += 1) {
                const e = if (left) c1 - i else c0 + i;
                var sum: f64 = 0;
                var dy = ys[0];
                while (dy < ys[1]) : (dy += 1) {
                    var dx = xs[0];
                    while (dx < xs[1]) : (dx += 1) {
                        const c: f64 = coverAt(shape, dx, dy);
                        // Pixel dx's centre is (2 dx + 1) / 2 device px, e × per / 120 is the edge.
                        const blurred = if (left) (2 * dx + 1) * 60 >= e * per else (2 * dx + 1) * 60 < e * per;
                        sum += if (blurred) 1 - c else c;
                    }
                }
                if (sum < least) {
                    least = sum;
                    best = e;
                }
            }
            return best;
        },
        .solid => {
            const ys = within(touched(y, y + 1, per), buffer[1]);
            // From the inside out, while every device pixel the next logical pixel touches is
            // wholly drawn.
            var e: i64 = if (left) c1 else c0;
            while (if (left) e > c0 else e < c1) {
                const c = if (left) e - 1 else e;
                const xs = within(touched(c, c + 1, per), buffer[0]);
                if (!whole(shape, xs, ys)) break;
                e = if (left) e - 1 else e + 1;
            }
            return e;
        },
    }
}

/// Whether the window draws every device pixel in columns `xs` and rows `ys` whole.
fn whole(shape: *const draw.canvas.Shape, xs: [2]i64, ys: [2]i64) bool {
    var dy = ys[0];
    while (dy < ys[1]) : (dy += 1) {
        var dx = xs[0];
        while (dx < xs[1]) : (dx += 1) if (coverAt(shape, dx, dy) < 1) return false;
    }
    return true;
}

/// The device pixels whose centres lie in logical [`a`, `b`) at `per` 120ths, as [first, end):
/// pixel i's centre is at (2i + 1) × 60 / `per` logical.
fn centred(a: i64, b: i64, per: i64) [2]i64 {
    return .{ divCeil(a * per - 60, 120), divCeil(b * per - 60, 120) };
}

/// The device pixels that logical [`a`, `b`) overlaps at all, as [first, end).
fn touched(a: i64, b: i64, per: i64) [2]i64 {
    return .{ @divFloor(a * per, 120), divCeil(b * per, 120) };
}

/// `span` cut to the buffer's [0, `len`).
fn within(span: [2]i64, len: u32) [2]i64 {
    const end: i64 = len;
    return .{ std.math.clamp(span[0], 0, end), std.math.clamp(span[1], 0, end) };
}

fn divCeil(a: i64, b: i64) i64 {
    return -@divFloor(-a, b);
}

/// A region's rectangles as `wl_region` takes them: x, y, width, height.
fn rectsOf(region: []const draw.DeviceRect, out: *[region_max][4]i32) []const [4]i32 {
    for (region, out[0..region.len]) |r, *o| o.* = .{ r.x0, r.y0, @intCast(r.width()), @intCast(r.height()) };
    return out[0..region.len];
}

/// The nearest distance from a point to `window`'s edge round one corner, in device pixels, and
/// negative when the corner cuts the point off. The point is (`u`, `v`) in the corner's own frame:
/// how far in it is from the corner's left or right side, and from its top or bottom. Up to f64
/// rounding: the curve's nearest point is found among samples, then narrowed down between its
/// neighbours.
pub fn clearance(window: draw.canvas.Shape, u: f64, v: f64) f64 {
    const R: f64 = window.r;
    const E: f64 = window.e;
    const cut_off = u < R and v < R and std.math.pow(f64, (R - u) / R, E) + std.math.pow(f64, (R - v) / R, E) > 1;
    return if (cut_off) -nearest(R, E, u, v) else nearest(R, E, u, v);
}

fn nearest(R: f64, E: f64, u: f64, v: f64) f64 {
    // The two sides, where they run straight: from R along each.
    const sides = @min(std.math.hypot(u, @max(R - v, 0)), std.math.hypot(@max(R - u, 0), v));
    if (!(R > 0)) return sides;
    const on = struct {
        /// How far the curve's point at angle `t` is from (`pu`, `pv`).
        fn far(r: f64, e: f64, pu: f64, pv: f64, t: f64) f64 {
            const x = r - r * std.math.pow(f64, @max(@cos(t), 0), 2 / e);
            const y = r - r * std.math.pow(f64, @max(@sin(t), 0), 2 / e);
            return std.math.hypot(pu - x, pv - y);
        }
    }.far;
    const steps = 256;
    const step = std.math.pi / 2.0 / @as(f64, steps);
    var near: usize = 0;
    var least = std.math.inf(f64);
    for (0..steps + 1) |i| {
        const d = on(R, E, u, v, step * @as(f64, @floatFromInt(i)));
        if (d < least) {
            least = d;
            near = i;
        }
    }
    // Golden-section search between the nearest sample's neighbours.
    var a = step * @as(f64, @floatFromInt(near -| 1));
    var b = step * @as(f64, @floatFromInt(@min(near + 1, steps)));
    const g: f64 = (@sqrt(5.0) - 1) / 2.0;
    for (0..80) |_| {
        const m1 = b - g * (b - a);
        const m2 = a + g * (b - a);
        if (on(R, E, u, v, m1) < on(R, E, u, v, m2)) b = m2 else a = m1;
    }
    return @min(sides, least, on(R, E, u, v, (a + b) / 2));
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
/// two sides, and nowhere narrower or wider than they are. (Folio's `platform/chrome.zig`.)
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

    /// How far the band strays from even: the diagonal from the mean of the sides, or the band
    /// past either side, whichever is more.
    pub fn uneven(b: Band) f32 {
        const mean = (b.side_x + b.side_y) / 2;
        return @max(@abs(b.diagonal - mean), @min(b.side_x, b.side_y) - b.least, b.most - @max(b.side_x, b.side_y));
    }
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

// ── the regions (the same tests in tally, buzz and glance) ───────────────────────────────────

/// The scales the regions are tested at, in 120ths: 1, 1.25, 1.5, 2 and 2.5.
const region_scales = [_]u32{ 120, 150, 180, 240, 300 };
/// Window sizes for them: small ones whose corners meet, odd ones, a usual one.
const region_sizes = [_][2]u32{ .{ 24, 21 }, .{ 61, 37 }, .{ 64, 48 }, .{ 300, 201 }, .{ 641, 427 } };

/// Row `y` of a region, as [x0, x1); [0, 0) when the region leaves it out.
fn rowIn(region: []const draw.DeviceRect, y: i64) [2]i64 {
    for (region) |r| if (r.y0 <= y and y < r.y1) return .{ r.x0, r.x1 };
    return .{ 0, 0 };
}

/// The long way round, for row `y` with [`ends`) blurred: Σ (blurred ? 1 − coverage : coverage)
/// over every device pixel of the buffer whose centre lies in that row, and how many are blurred.
fn rowCost(size: [2]u32, per: u32, y: i64, ends: [2]i64) struct { sum: f64, blurred: usize } {
    const scale: draw.Scale = .{ .per120 = per };
    const shape = shapeAt(size, scale);
    const buffer = scale.bufferSize(size[0], size[1]);
    const p: i64 = per;
    var sum: f64 = 0;
    var blurred: usize = 0;
    // The device rows near the logical row (each tested below), and every column.
    const first: usize = @intCast(@max(@divFloor(y * p, 120) - 1, 0));
    const end: usize = @intCast(std.math.clamp(@divFloor((y + 1) * p, 120) + 2, 0, buffer[1]));
    for (first..end) |row| for (0..buffer[0]) |col| {
        const dy: i64 = @intCast(row);
        const dx: i64 = @intCast(col);
        // A pixel's centre is (2d + 1) / 2 device px; logical n is n × p / 120 device px.
        const cy = (2 * dy + 1) * 60;
        const cx = (2 * dx + 1) * 60;
        if (cy < y * p or cy >= (y + 1) * p or cx >= @as(i64, size[0]) * p) continue;
        const c: f64 = coverAt(&shape, dx, dy);
        if (cx >= ends[0] * p and cx < ends[1] * p) {
            sum += 1 - c;
            blurred += 1;
        } else sum += c;
    };
    return .{ .sum = sum, .blurred = blurred };
}

test "the blur region is the least wrong fit in whole logical pixels at 1, 1.25, 1.5, 2 and 2.5" {
    for (region_sizes) |size| for (region_scales) |per| {
        var region: Region = undefined;
        const got = blurRegion(size, .{ .per120 = per }, true, &region);
        const w: i64 = size[0];
        const h: i64 = size[1];
        var y: i64 = 0;
        while (y < h) : (y += 1) {
            const ends = rowIn(got, y);
            const here = rowCost(size, per, y, ends);
            if (y >= rim and y < h - rim) {
                // Clear of the corners every pixel is drawn whole, and blurred.
                try std.testing.expectEqual([2]i64{ 0, w }, ends);
                try std.testing.expectEqual(@as(f64, 0), here.sum);
                if (y > 2 * rim and y < h - 2 * rim) y = h - 2 * rim;
                continue;
            }
            // Every other left end, and every other right end: none is less wrong, and none as
            // wrong blurs less.
            // (In a wide window, the ends within 3 × `rim` of a side: further in, every pixel
            // is drawn whole, and leaving it out can only cost more.)
            var e: i64 = 0;
            while (e <= w) : (e += 1) for ([2][2]i64{ .{ e, ends[1] }, .{ ends[0], e } }) |other| {
                if (w > 8 * rim and e > 3 * rim and e < w - 3 * rim) continue;
                if (std.meta.eql(other, ends) or other[1] < other[0]) continue;
                const there = rowCost(size, per, y, other);
                const ok = there.sum > here.sum or (there.sum == here.sum and there.blurred >= here.blurred);
                if (!ok) std.debug.print("{d}x{d} at {d}/120, row {d}: {any} costs {d} ({d} blurred), {any} costs {d} ({d})\n", .{ w, h, per, y, ends, here.sum, here.blurred, other, there.sum, there.blurred });
                try std.testing.expect(ok);
            };
        }
    };
}

test "the opaque region holds only pixels drawn whole, and all of them it can" {
    for (region_sizes) |size| for (region_scales) |per| {
        const scale: draw.Scale = .{ .per120 = per };
        var region: Region = undefined;
        const got = opaqueRegion(size, scale, true, &region);
        const shape = shapeAt(size, scale);
        const buffer = scale.bufferSize(size[0], size[1]);
        const p: i64 = per;
        // Whether every device pixel that logical [x0, x1) × [y0, y1) overlaps is drawn whole.
        const Check = struct {
            fn whole(s: *const draw.canvas.Shape, b: [2]u32, q: i64, x0: i64, y0: i64, x1: i64, y1: i64) bool {
                for (0..b[1]) |row| for (0..b[0]) |col| {
                    const dy: i64 = @intCast(row);
                    const dx: i64 = @intCast(col);
                    const over = dx * 120 < x1 * q and (dx + 1) * 120 > x0 * q and dy * 120 < y1 * q and (dy + 1) * 120 > y0 * q;
                    if (over and coverAt(s, dx, dy) < 1) return false;
                };
                return true;
            }
        };
        for (got) |r| try std.testing.expect(Check.whole(&shape, buffer, p, r.x0, r.y0, r.x1, r.y1));
        // The logical pixel past each end of a row touches a pixel drawn only in part.
        const w: i64 = size[0];
        const h: i64 = size[1];
        var y: i64 = 0;
        while (y < h) : (y += 1) {
            const ends = rowIn(got, y);
            if (ends[1] <= ends[0]) {
                // A row left out: none of its pixels is drawn whole... at least the middle one.
                try std.testing.expect(!Check.whole(&shape, buffer, p, @divFloor(w, 2), y, @divFloor(w, 2) + 1, y + 1));
                continue;
            }
            if (ends[0] > 0) try std.testing.expect(!Check.whole(&shape, buffer, p, ends[0] - 1, y, ends[0], y + 1));
            if (ends[1] < w) try std.testing.expect(!Check.whole(&shape, buffer, p, ends[1], y, ends[1] + 1, y + 1));
        }
        // And on the window as `cutCorners` draws it: opaque where the region is, clear where
        // `coverAt` says nothing is drawn.
        const pixels = try std.testing.allocator.alloc(u32, buffer[0] * buffer[1]);
        defer std.testing.allocator.free(pixels);
        @memset(pixels, 0xff204060);
        cutCorners(pixels, buffer[0], buffer[1], scale, size, &.{draw.DeviceRect.whole(buffer[0], buffer[1])});
        for (0..buffer[1]) |row| for (0..buffer[0]) |col| {
            const dy: i64 = @intCast(row);
            const dx: i64 = @intCast(col);
            const alpha = pixels[row * buffer[0] + col] >> 24;
            for (got) |r| if (dx * 120 < r.x1 * p and (dx + 1) * 120 > r.x0 * p and dy * 120 < r.y1 * p and (dy + 1) * 120 > r.y0 * p)
                try std.testing.expectEqual(@as(u32, 255), alpha);
            if (coverAt(&shape, dx, dy) == 0) try std.testing.expectEqual(@as(u32, 0), alpha);
        };
    };
}

test "maximized, tiled and full screen, both regions are the whole window" {
    var t: surface.Toplevel = undefined;
    t.min_size = null;
    t.max_size = null;
    for ([_]surface.toplevel.States{ .{ .maximized = true }, .{ .tiled = true }, .{ .fullscreen = true }, .{} }) |states| {
        t.states = states;
        for ([_][2]u32{ .{ 641, 427 }, .{ 61, 37 } }) |size| for (region_scales) |per| {
            const whole_window = [1]draw.DeviceRect{.{ .x0 = 0, .y0 = 0, .x1 = @intCast(size[0]), .y1 = @intCast(size[1]) }};
            var a: Region = undefined;
            var b: Region = undefined;
            const blurred = blurRegion(size, .{ .per120 = per }, rounded(&t), &a);
            const solid = opaqueRegion(size, .{ .per120 = per }, rounded(&t), &b);
            if (states.floating()) {
                // Floating, the corners are cut out of both.
                try std.testing.expect(blurred.len > 1 and solid.len > 1);
                try std.testing.expect(blurred[0].x0 > 0 and solid[0].x0 > 0);
            } else {
                try std.testing.expectEqualDeep(@as([]const draw.DeviceRect, &whole_window), blurred);
                try std.testing.expectEqualDeep(@as([]const draw.DeviceRect, &whole_window), solid);
            }
        };
    }
}

test "the corner is 2.53 px deep at 45°, and the edge's grip is deeper" {
    try std.testing.expectApproxEqAbs(@as(f32, 2.528), depth, 1e-3);
    // Where the curve crosses the diagonal, measured with the window's own shape.
    const window = shapeAt(.{ 100, 100 }, .one);
    try std.testing.expectApproxEqAbs(@as(f32, 0), window.distance(depth, depth), 1e-4);
    try std.testing.expect(side > depth);
}

test "clearance finds the nearest point of the window's edge" {
    for ([_]draw.Scale{ .one, .{ .per120 = 150 }, .whole(2) }) |scale| {
        const window = shapeAt(.{ 300, 200 }, scale);
        const R: f64 = window.r;
        const E: f64 = window.e;
        for ([_][2]f64{ .{ 3, 3 }, .{ 12, 11 }, .{ 2, 30 }, .{ 25, 1.5 }, .{ 6, 9 }, .{ 40, 40 }, .{ 0.5, 0.5 }, .{ 1, 2 } }) |p| {
            // Against a dense walk along the curve and the sides.
            var best = @min(std.math.hypot(p[0], @max(R - p[1], 0)), std.math.hypot(@max(R - p[0], 0), p[1]));
            for (0..200_001) |i| {
                const t = std.math.pi / 2.0 * @as(f64, @floatFromInt(i)) / 200_000;
                const x = R - R * std.math.pow(f64, @max(@cos(t), 0), 2 / E);
                const y = R - R * std.math.pow(f64, @max(@sin(t), 0), 2 / E);
                best = @min(best, std.math.hypot(p[0] - x, p[1] - y));
            }
            // Negative where the corner cuts the point off (none of these lies near the curve).
            const off = window.distance(@floatCast(window.cx - window.hw + p[0]), @floatCast(window.cy - window.hh + p[1])) > 0;
            try std.testing.expectApproxEqAbs(if (off) -best else best, clearance(window, p[0], p[1]), 1e-6);
        }
    }
}
