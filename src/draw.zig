//! CPU drawing into a wl_shm buffer: G2 (superellipse) rounded boxes and text.
//!
//! Pixels are ARGB8888 as Wayland means it: one little-endian u32 per pixel, 0xAARRGGBB,
//! premultiplied by alpha. Everything blends source-over.

const std = @import("std");
const font = @import("font.zig");

/// The corner's superellipse exponent. 2 is a plain circle (G1); 5 is the smooth G2 curve the
/// tape and T3 corners use: curvature starts at zero where the straight edge ends.
/// The Settings app's corner shape changes it (src/settings.zig, `cornerExponent`).
pub const g2_exponent = 5;
pub var corner_exponent: u8 = g2_exponent;

/// A colour as people write it: straight (not premultiplied) channels, 0 to 1.
pub const Color = struct {
    r: f32,
    g: f32,
    b: f32,
    a: f32 = 1,

    pub fn rgba(r: u8, g: u8, b: u8, a: f32) Color {
        return .{ .r = @as(f32, @floatFromInt(r)) / 255, .g = @as(f32, @floatFromInt(g)) / 255, .b = @as(f32, @floatFromInt(b)) / 255, .a = a };
    }
};

/// A box in pixels.
pub const Box = struct { x: f32, y: f32, w: f32, h: f32 };

/// Whether the point is inside a G2 box: straight edges, superellipse corners of radius `r`.
pub fn inside(box: Box, r: f32, x: f32, y: f32) bool {
    const lx = x - box.x;
    const ly = y - box.y;
    if (lx < 0 or ly < 0 or lx > box.w or ly > box.h) return false;
    const radius = @min(r, box.w / 2, box.h / 2);
    if (radius <= 0) return true;
    const dx = @max(radius - lx, lx - (box.w - radius), 0);
    const dy = @max(radius - ly, ly - (box.h - radius), 0);
    if (dx == 0 or dy == 0) return true;
    const u = dx / radius;
    const v = dy / radius;
    return pow(u) + pow(v) <= 1;
}

fn pow(x: f32) f32 {
    return switch (corner_exponent) {
        2 => x * x,
        4 => (x * x) * (x * x),
        5 => (x * x) * (x * x) * x,
        else => std.math.pow(f32, x, @floatFromInt(corner_exponent)),
    };
}

/// How much of pixel (px, py) the box covers, 0 to 1, from 4x4 samples near the edge.
pub fn coverage(box: Box, r: f32, px: usize, py: usize) f32 {
    const x: f32 = @floatFromInt(px);
    const y: f32 = @floatFromInt(py);
    const radius = @min(r, box.w / 2, box.h / 2);
    // Far from every corner and fully within the edges: no sampling needed.
    const in_x = x >= box.x and x + 1 <= box.x + box.w;
    const in_y = y >= box.y and y + 1 <= box.y + box.h;
    if (in_x and in_y) {
        const mid_x = x >= box.x + radius and x + 1 <= box.x + box.w - radius;
        const mid_y = y >= box.y + radius and y + 1 <= box.y + box.h - radius;
        if (mid_x or mid_y) return 1;
    }
    if (x + 1 < box.x or y + 1 < box.y or x > box.x + box.w or y > box.y + box.h) return 0;
    var hits: f32 = 0;
    for (0..4) |j| for (0..4) |i| {
        const sx = x + (@as(f32, @floatFromInt(i)) + 0.5) / 4;
        const sy = y + (@as(f32, @floatFromInt(j)) + 0.5) / 4;
        if (inside(box, radius, sx, sy)) hits += 1;
    };
    return hits / 16;
}

/// A rectangle of whole pixels, end exclusive.
pub const Span = struct { x0: usize, y0: usize, x1: usize, y1: usize };

pub const Canvas = struct {
    pixels: []u32,
    width: usize,
    height: usize,
    /// Scratch for text: a coverage mask and the rasterizer's accumulator, sized to the canvas.
    mask: []f32,
    acc: []f32,

    pub fn clear(c: *Canvas) void {
        @memset(c.pixels, 0);
    }

    /// Blends `color` over pixel (x, y), scaled by `cover` (0 to 1).
    pub fn blend(c: *Canvas, x: usize, y: usize, color: Color, cover: f32) void {
        const a = color.a * cover;
        if (a <= 0) return;
        const dst = &c.pixels[y * c.width + x];
        const d = dst.*;
        const keep = 1 - a;
        const da: f32 = @floatFromInt(d >> 24);
        const dr: f32 = @floatFromInt((d >> 16) & 0xff);
        const dg: f32 = @floatFromInt((d >> 8) & 0xff);
        const db: f32 = @floatFromInt(d & 0xff);
        const oa = a * 255 + da * keep;
        const or_ = color.r * a * 255 + dr * keep;
        const og = color.g * a * 255 + dg * keep;
        const ob = color.b * a * 255 + db * keep;
        dst.* = (byte(oa) << 24) | (byte(or_) << 16) | (byte(og) << 8) | byte(ob);
    }

    /// The pixels of `b` that are on the canvas: x0 <= x1 and y0 <= y1 always, empty when `b`
    /// is off the canvas (a pop-up drawn before its new, bigger size arrives).
    pub fn clip(c: *const Canvas, b: Box) Span {
        const w: f32 = @floatFromInt(c.width);
        const h: f32 = @floatFromInt(c.height);
        const x1: usize = @intFromFloat(std.math.clamp(@ceil(b.x + b.w), 0, w));
        const y1: usize = @intFromFloat(std.math.clamp(@ceil(b.y + b.h), 0, h));
        return .{
            .x0 = @min(@as(usize, @intFromFloat(std.math.clamp(@floor(b.x), 0, w))), x1),
            .y0 = @min(@as(usize, @intFromFloat(std.math.clamp(@floor(b.y), 0, h))), y1),
            .x1 = x1,
            .y1 = y1,
        };
    }

    /// Fills the circle (or ellipse) inscribed in `b`, anti-aliased by distance to its edge.
    pub fn circle(c: *Canvas, b: Box, fill: Color) void {
        const rx = b.w / 2;
        const ry = b.h / 2;
        const cx = b.x + rx;
        const cy = b.y + ry;
        const area = c.clip(b);
        const x0 = area.x0;
        const y0 = area.y0;
        const x1 = area.x1;
        const y1 = area.y1;
        const r = @min(rx, ry);
        for (y0..y1) |y| for (x0..x1) |x| {
            const dx = (@as(f32, @floatFromInt(x)) + 0.5 - cx) / rx * r;
            const dy = (@as(f32, @floatFromInt(y)) + 0.5 - cy) / ry * r;
            const cover = std.math.clamp(r + 0.5 - @sqrt(dx * dx + dy * dy), 0, 1);
            if (cover > 0) c.blend(x, y, fill, cover);
        };
    }

    /// Fills a G2 box. `border`, when set, draws a `line`-wide inner edge in that colour.
    pub fn box(c: *Canvas, b: Box, r: f32, fill: Color, border: ?Color, line: f32) void {
        const area = c.clip(b);
        const x0 = area.x0;
        const y0 = area.y0;
        const x1 = area.x1;
        const y1 = area.y1;
        const inner: Box = .{ .x = b.x + line, .y = b.y + line, .w = b.w - 2 * line, .h = b.h - 2 * line };
        for (y0..y1) |y| for (x0..x1) |x| {
            const outer = coverage(b, r, x, y);
            if (outer <= 0) continue;
            if (border) |edge| {
                const in = coverage(inner, @max(r - line, 0), x, y);
                c.blend(x, y, fill, in);
                c.blend(x, y, edge, outer - in);
            } else c.blend(x, y, fill, outer);
        };
    }

    /// Draws `text` with its baseline's left end at (x, baseline), `size` pixels per em.
    /// Returns the pen's end x.
    pub fn text(c: *Canvas, face: *const font.Font, str: []const u8, x: f32, baseline: f32, size: f32, color: Color) f32 {
        const scale = size / face.units_per_em;
        const top: usize = @intFromFloat(@max(@floor(baseline - size * 1.1), 0));
        const bottom: usize = @min(@as(usize, @intFromFloat(@max(@ceil(baseline + size * 0.35), 0))), c.height);
        if (bottom <= top) return x;
        const h = bottom - top;
        // Rasterize only the text's own columns (plus a little for overhangs), not the whole row.
        const width = font.textWidth(face, str, scale);
        const left: usize = @intFromFloat(std.math.clamp(@floor(x - size * 0.25), 0, @as(f32, @floatFromInt(c.width))));
        const right: usize = @intFromFloat(std.math.clamp(@ceil(x + width + size * 0.25), 0, @as(f32, @floatFromInt(c.width))));
        if (right <= left) return x + width;
        const w = right - left;
        const mask = c.mask[0 .. w * h];
        @memset(mask, 0);
        const origin_x = x - @as(f32, @floatFromInt(left));
        const end = font.drawText(face, mask, c.acc, w, h, str, origin_x, baseline - @as(f32, @floatFromInt(top)), scale, null) catch return x;
        for (0..h) |row| for (0..w) |col| {
            const m = mask[row * w + col];
            if (m > 0) c.blend(left + col, top + row, color, m);
        };
        return end + @as(f32, @floatFromInt(left));
    }
};

fn byte(v: f32) u32 {
    return @intFromFloat(std.math.clamp(@round(v), 0, 255));
}

test "a G2 corner is fuller than a circle's but stays inside the square" {
    const b: Box = .{ .x = 0, .y = 0, .w = 100, .h = 100 };
    // On the diagonal, 30% into the radius from the corner: outside a circle (G1), inside G2.
    const r: f32 = 40;
    const d = r - r * 0.75;
    try std.testing.expect(inside(b, r, d, d));
    try std.testing.expect((r - d) * (r - d) * 2 > r * r);
    // The very corner is always cut.
    try std.testing.expect(!inside(b, r, 0.5, 0.5));
    // Mid-edge is in, outside the box is out.
    try std.testing.expect(inside(b, r, 50, 0.1));
    try std.testing.expect(!inside(b, r, 50, -0.1));
}

test "a G1 corner is a circle arc" {
    const keep = corner_exponent;
    defer corner_exponent = keep;
    corner_exponent = 2;
    const b: Box = .{ .x = 0, .y = 0, .w = 100, .h = 100 };
    // 30% into the radius on the diagonal: G2 has it, a circle doesn't.
    try std.testing.expect(!inside(b, 40, 10, 10));
    // Just inside the arc on the diagonal.
    const d = 40.0 - 40.0 / @sqrt(2.0) + 0.5;
    try std.testing.expect(inside(b, 40, d, d));
}

test "coverage is full inside, empty outside and partial on the curve" {
    const b: Box = .{ .x = 2, .y = 2, .w = 50, .h = 30 };
    try std.testing.expectEqual(@as(f32, 1), coverage(b, 10, 25, 15));
    try std.testing.expectEqual(@as(f32, 0), coverage(b, 10, 0, 0));
    const edge = coverage(b, 10, 3, 3);
    try std.testing.expect(edge > 0 and edge < 1);
}

test "blending is premultiplied source-over" {
    var px = [_]u32{0xff000000};
    var c: Canvas = .{ .pixels = &px, .width = 1, .height = 1, .mask = &.{}, .acc = &.{} };
    c.blend(0, 0, .{ .r = 1, .g = 1, .b = 1, .a = 0.5 }, 1);
    try std.testing.expectEqual(@as(u32, 0xff808080), px[0]);
    // Onto nothing: alpha 0.5 and colour premultiplied by it.
    px[0] = 0;
    c.blend(0, 0, .{ .r = 1, .g = 0, .b = 0, .a = 0.5 }, 1);
    try std.testing.expectEqual(@as(u32, 0x80800000), px[0]);
}

test "boxes off the canvas draw nothing and don't trip" {
    var px: [8 * 8]u32 = @splat(0);
    var c: Canvas = .{ .pixels = &px, .width = 8, .height = 8, .mask = &.{}, .acc = &.{} };
    c.box(.{ .x = 2, .y = 20, .w = 4, .h = 4 }, 1, .{ .r = 1, .g = 1, .b = 1 }, null, 0);
    c.circle(.{ .x = -30, .y = 2, .w = 4, .h = 4 }, .{ .r = 1, .g = 1, .b = 1 });
    c.box(.{ .x = 12, .y = 12, .w = 4, .h = 4 }, 1, .{ .r = 1, .g = 1, .b = 1 }, .{ .r = 1, .g = 0, .b = 0 }, 1);
    for (px) |v| try std.testing.expectEqual(@as(u32, 0), v);
}
