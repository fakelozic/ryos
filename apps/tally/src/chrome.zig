//! The window without a title bar: it asks the compositor for none, cuts its own G2 corners, keeps
//! the blur behind that shape, and resizes from its edges. The same file is in buzz, glance and
//! tally until zui has a window frame (zui NEXT_PLAN, M2).

const std = @import("std");
const zui = @import("zui");

const draw = zui.draw;
const surface = zui.surface;
const Shape = zui.input.Shape;
const Edge = zui.wl.protocol.xdg_toplevel.ResizeEdge;

/// How far along each side the corner's curve reaches, in logical pixels. With zui's exponent 5
/// the curvature grows from zero where the side ends: a continuous (G2) corner like Apple's, not a
/// circular arc. Such a curve leaves the square corner by only 13% of this at the diagonal, so 26
/// bends about as far as a 12 px circle.
pub const radius: f32 = 26;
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
    const got = draw.canvas.shapeRegion(box, radius, draw.g2_exponent, &rows);
    var rects: [96][4]i32 = undefined;
    for (got, rects[0..got.len]) |r, *out| out.* = .{ r.x0, r.y0, @intCast(r.width()), @intCast(r.height()) };
    try t.setBlur(rects[0..got.len]);
    return true;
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
    const shape = canvas.shapeOf(box, radius, draw.g2_exponent);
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
    for (redraw) |r| {
        const area = r.meet(draw.DeviceRect.whole(width, height));
        if (area.isEmpty()) continue;
        for (corners) |c| cut(pixels, width, &shape, area.meet(c));
        canvas.clip = area;
        canvas.box(box, .{ .radius = radius, .border = .{ .width = 1, .color = outline } });
    }
}

/// Scales each pixel of `r` by how much of it lies inside `shape`: 0 outside, a fraction on the
/// curve. Premultiplied pixels, so all four channels scale together.
fn cut(pixels: []u32, stride: usize, shape: *const draw.canvas.Shape, r: draw.DeviceRect) void {
    if (r.isEmpty()) return;
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            const d = shape.distance(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5);
            const cover = std.math.clamp(0.5 - d, 0, 1);
            if (cover >= 1) continue;
            const i = @as(usize, @intCast(y)) * stride + @as(usize, @intCast(x));
            pixels[i] = fade(pixels[i], cover);
        }
    }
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
