//! Draws a theme's CSS-gradient wallpaper (theme.Layer) the way a browser does: colours are
//! mixed premultiplied (so `transparent` fades instead of going grey), layers stack with the
//! first on top, and a faint dither keeps the long dark gradients from banding.

const std = @import("std");
const theme = @import("theme.zig");
const draw = @import("draw.zig");

const Rgba = [4]f32; // premultiplied, 0..1

fn premul(c: [4]u8) Rgba {
    const a = @as(f32, @floatFromInt(c[3])) / 255;
    return .{ @as(f32, @floatFromInt(c[0])) / 255 * a, @as(f32, @floatFromInt(c[1])) / 255 * a, @as(f32, @floatFromInt(c[2])) / 255 * a, a };
}

fn mix(a: Rgba, b: Rgba, t: f32) Rgba {
    return .{ a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t };
}

fn over(top: Rgba, under: Rgba) Rgba {
    const k = 1 - top[3];
    return .{ top[0] + under[0] * k, top[1] + under[1] * k, top[2] + under[2] * k, top[3] + under[3] * k };
}

/// Stop positions with CSS's rules: first defaults to 0, last to 1, gaps spread evenly, and
/// none goes before an earlier one.
fn positions(stops: []const theme.Stop, out: []f32) void {
    const n = stops.len;
    for (stops, 0..) |s, i| out[i] = s.at orelse std.math.nan(f32);
    if (std.math.isNan(out[0])) out[0] = 0;
    if (std.math.isNan(out[n - 1])) out[n - 1] = 1;
    var i: usize = 1;
    while (i < n) : (i += 1) {
        if (!std.math.isNan(out[i])) {
            out[i] = @max(out[i], out[i - 1]);
            continue;
        }
        var j = i;
        while (std.math.isNan(out[j])) j += 1;
        const from = out[i - 1];
        const to = @max(out[j], from);
        const steps: f32 = @floatFromInt(j - i + 1);
        for (i..j) |k| out[k] = from + (to - from) * @as(f32, @floatFromInt(k - i + 1)) / steps;
        i = j;
    }
}

fn sample(stops: []const theme.Stop, at: []const f32, t: f32) Rgba {
    if (t <= at[0]) return premul(stops[0].color);
    for (1..stops.len) |i| {
        if (t <= at[i]) {
            const span = at[i] - at[i - 1];
            const f = if (span <= 0) 1 else (t - at[i - 1]) / span;
            return mix(premul(stops[i - 1].color), premul(stops[i].color), f);
        }
    }
    return premul(stops[stops.len - 1].color);
}

const Prepared = struct {
    layer: theme.Layer,
    at: [8]f32 = undefined,
    /// Radial radii in pixels, and the centre.
    rx: f32 = 0,
    ry: f32 = 0,
    cx: f32 = 0,
    cy: f32 = 0,
    /// Linear: direction and length.
    dx: f32 = 0,
    dy: f32 = 0,
    len: f32 = 1,
};

fn prepare(layer: theme.Layer, w: f32, h: f32) Prepared {
    var p: Prepared = .{ .layer = layer };
    switch (layer) {
        .solid => {},
        .linear => |l| {
            positions(l.stops, &p.at);
            const a = l.angle * std.math.pi / 180;
            p.dx = @sin(a);
            p.dy = -@cos(a);
            p.len = @abs(w * p.dx) + @abs(h * p.dy);
            p.cx = w / 2;
            p.cy = h / 2;
        },
        .radial => |r| {
            positions(r.stops, &p.at);
            p.cx = r.at[0] * w;
            p.cy = r.at[1] * h;
            const far_x = @max(p.cx, w - p.cx);
            const far_y = @max(p.cy, h - p.cy);
            switch (r.size) {
                .circle => {
                    const d = @sqrt(far_x * far_x + far_y * far_y);
                    p.rx = d;
                    p.ry = d;
                },
                .ellipse => {
                    // Shaped like the farthest sides, scaled to pass through the farthest corner.
                    p.rx = far_x * std.math.sqrt2;
                    p.ry = far_y * std.math.sqrt2;
                },
                .radii => |rr| {
                    p.rx = rr[0] * w;
                    p.ry = rr[1] * h;
                },
            }
        },
        .rays => |r| {
            p.cx = r.at[0] * w;
            p.cy = r.at[1] * h;
        },
        .rings => |r| {
            p.cx = r.at[0] * w;
            p.cy = r.at[1] * h;
        },
    }
    return p;
}

fn layerAt(p: *const Prepared, x: f32, y: f32) Rgba {
    switch (p.layer) {
        .solid => |c| return premul(c),
        .linear => |l| {
            const t = ((x - p.cx) * p.dx + (y - p.cy) * p.dy) / p.len + 0.5;
            return sample(l.stops, p.at[0..l.stops.len], t);
        },
        .radial => |r| {
            const u = (x - p.cx) / p.rx;
            const v = (y - p.cy) / p.ry;
            return sample(r.stops, p.at[0..r.stops.len], @sqrt(u * u + v * v));
        },
        .rays => |r| {
            const dx = x - p.cx;
            const dy = y - p.cy;
            const dist = @sqrt(dx * dx + dy * dy);
            if (dist < 1) return .{ 0, 0, 0, 0 };
            const deg = std.math.atan2(dy, dx) * 180 / std.math.pi;
            const phase = @mod(deg, r.period_deg);
            // Distance in pixels from the ray's centre line, against its (widening) half width.
            const off_deg = @abs(phase - r.width_deg / 2);
            const off_px = dist * @sin(@min(off_deg, r.period_deg - off_deg) * std.math.pi / 180);
            const half = @max(dist * r.width_deg * std.math.pi / 180 / 2, 0.5);
            const cover = std.math.clamp(half + 0.5 - off_px, 0, 1);
            const c = premul(r.color);
            return .{ c[0] * cover, c[1] * cover, c[2] * cover, c[3] * cover };
        },
        .rings => |r| {
            const dx = x - p.cx;
            const dy = y - p.cy;
            const dist = @sqrt(dx * dx + dy * dy);
            // Each ring sits at the end of its period, `width_px` wide.
            const phase = @mod(dist, r.period_px);
            const mid = r.period_px - r.width_px / 2;
            const off = @min(@abs(phase - mid), @abs(phase + r.period_px - mid));
            const cover = std.math.clamp(r.width_px / 2 + 0.5 - off, 0, 1);
            const c = premul(r.color);
            return .{ c[0] * cover, c[1] * cover, c[2] * cover, c[3] * cover };
        },
    }
}

/// Fills the canvas with the layers (first on top) over `base`.
pub fn render(canvas: *draw.Canvas, layers: []const theme.Layer, base: [3]u8) void {
    const w: f32 = @floatFromInt(canvas.width);
    const h: f32 = @floatFromInt(canvas.height);
    var prepared: [8]Prepared = undefined;
    const n = @min(layers.len, prepared.len);
    for (layers[0..n], 0..) |l, i| prepared[i] = prepare(l, w, h);
    const bottom = premul(.{ base[0], base[1], base[2], 255 });
    for (0..canvas.height) |yi| {
        const y: f32 = @as(f32, @floatFromInt(yi)) + 0.5;
        for (0..canvas.width) |xi| {
            const x: f32 = @as(f32, @floatFromInt(xi)) + 0.5;
            var acc = bottom;
            var i = n;
            while (i > 0) {
                i -= 1;
                acc = over(layerAt(&prepared[i], x, y), acc);
            }
            // Dither: under half a step of noise, enough to break up bands.
            const noise = (hash(@intCast(xi), @intCast(yi)) - 0.5) / 255;
            canvas.pixels[yi * canvas.width + xi] = 0xff000000 | (byte(acc[0] + noise) << 16) | (byte(acc[1] + noise) << 8) | byte(acc[2] + noise);
        }
    }
}

fn byte(v: f32) u32 {
    return @intFromFloat(std.math.clamp(@round(v * 255), 0, 255));
}

fn hash(x: u32, y: u32) f32 {
    var h = x *% 0x9e3779b1 ^ y *% 0x85ebca77;
    h ^= h >> 15;
    h *%= 0x2c1b3c6d;
    h ^= h >> 12;
    return @as(f32, @floatFromInt(h & 0xffff)) / 65535;
}

test "stop positions follow CSS: ends default, gaps spread, never backwards" {
    var at: [8]f32 = undefined;
    positions(&.{ .{ .color = .{ 0, 0, 0, 0 } }, .{ .color = .{ 0, 0, 0, 0 }, .at = 0.6 }, .{ .color = .{ 0, 0, 0, 0 } } }, &at);
    try std.testing.expectEqualSlices(f32, &.{ 0, 0.6, 1 }, at[0..3]);
    positions(&.{ .{ .color = .{ 0, 0, 0, 0 } }, .{ .color = .{ 0, 0, 0, 0 } }, .{ .color = .{ 0, 0, 0, 0 } }, .{ .color = .{ 0, 0, 0, 0 }, .at = 0.9 } }, &at);
    try std.testing.expectApproxEqAbs(@as(f32, 0.3), at[1], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.6), at[2], 1e-6);
    positions(&.{ .{ .color = .{ 0, 0, 0, 0 }, .at = 0.5 }, .{ .color = .{ 0, 0, 0, 0 }, .at = 0.2 } }, &at);
    try std.testing.expectEqual(@as(f32, 0.5), at[1]);
}

test "a transparent stop fades the colour out instead of towards grey" {
    const red = premul(.{ 255, 0, 0, 255 });
    const halfway = mix(red, premul(.{ 0, 0, 0, 0 }), 0.5);
    // Premultiplied: half the alpha and half the red, which un-premultiplies to pure red.
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), halfway[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), halfway[3], 1e-6);
}

test "every theme's wallpaper renders without a hole" {
    var px: [64 * 36]u32 = undefined;
    var c: draw.Canvas = .{ .pixels = &px, .width = 64, .height = 36, .mask = &.{}, .acc = &.{} };
    for (theme.all) |t| switch (t.wall) {
        .image => {},
        .layers => |layers| {
            @memset(&px, 0);
            render(&c, layers, t.base);
            for (px) |v| try std.testing.expect(v >> 24 == 0xff);
        },
    };
}
