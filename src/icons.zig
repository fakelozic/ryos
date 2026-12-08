//! The panel's line icons, the prototype's own SVG paths (Lucide style: 24-unit box, 2-unit
//! round-capped strokes) turned into polylines, drawn with a distance field: each pixel's
//! coverage comes from its distance to the nearest segment, so caps and joins come out round.

const std = @import("std");
const draw = @import("draw.zig");

const Pt = [2]f32;

/// Up to this many points per icon, across all its strokes.
const max_points = 160;

const Path = struct {
    pts: [max_points]Pt = undefined,
    /// Where each stroke ends (exclusive), into `pts`.
    ends: [8]usize = undefined,
    n: usize = 0,
    strokes: usize = 0,

    fn moveTo(p: *Path, at: Pt) void {
        if (p.n > 0) p.close();
        p.pts[p.n] = at;
        p.n += 1;
    }
    fn lineTo(p: *Path, at: Pt) void {
        p.pts[p.n] = at;
        p.n += 1;
    }
    fn close(p: *Path) void {
        if (p.strokes > 0 and p.ends[p.strokes - 1] == p.n) return;
        p.ends[p.strokes] = p.n;
        p.strokes += 1;
    }
    /// An arc around `c` of radius `r` from angle a0 to a1 (radians, y down).
    fn arc(p: *Path, c: Pt, r: f32, a0: f32, a1: f32, steps: usize) void {
        for (1..steps + 1) |i| {
            const t = a0 + (a1 - a0) * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
            p.lineTo(.{ c[0] + r * @cos(t), c[1] + r * @sin(t) });
        }
    }
    fn cubic(p: *Path, c1: Pt, c2: Pt, to: Pt, steps: usize) void {
        const from = p.pts[p.n - 1];
        for (1..steps + 1) |i| {
            const t: f32 = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
            const u = 1 - t;
            const a = u * u * u;
            const b = 3 * u * u * t;
            const c = 3 * u * t * t;
            const d = t * t * t;
            p.lineTo(.{ a * from[0] + b * c1[0] + c * c2[0] + d * to[0], a * from[1] + b * c1[1] + c * c2[1] + d * to[1] });
        }
    }
};

pub const Icon = enum { wifi, sound, bell, sound_off, wired, offline };

fn build(icon: Icon) Path {
    var p: Path = .{};
    const pi = std.math.pi;
    switch (icon) {
        .wifi => {
            // M5 12.55 a11 11 0 0 1 14 0: centre (12, 21.04).
            const big: Pt = .{ 12, 12.55 + @sqrt(121.0 - 49.0) };
            const a_big = std.math.atan2(12.55 - big[1], 5 - big[0]);
            p.moveTo(.{ 5, 12.55 });
            // Over the top, to (19, 12.55): the mirror angle.
            p.arc(big, 11, a_big, -pi - a_big, 24);
            // M8.5 16.4 a6 6 0 0 1 7 0: centre (12, 21.27).
            const small: Pt = .{ 12, 16.4 + @sqrt(36.0 - 12.25) };
            const a_small = std.math.atan2(16.4 - small[1], 8.5 - small[0]);
            p.moveTo(.{ 8.5, 16.4 });
            p.arc(small, 6, a_small, -pi - a_small, 16);
            // The dot: M12 20 h.01.
            p.moveTo(.{ 12, 20 });
            p.lineTo(.{ 12.01, 20 });
        },
        .sound, .sound_off => {
            // M11 5 6 9H2v6h4l5 4z
            p.moveTo(.{ 11, 5 });
            p.lineTo(.{ 6, 9 });
            p.lineTo(.{ 2, 9 });
            p.lineTo(.{ 2, 15 });
            p.lineTo(.{ 6, 15 });
            p.lineTo(.{ 11, 19 });
            p.lineTo(.{ 11, 5 });
            if (icon == .sound_off) {
                // Lucide volume-x: m22 9-6 6, m16 9 6 6.
                p.moveTo(.{ 22, 9 });
                p.lineTo(.{ 16, 15 });
                p.moveTo(.{ 16, 9 });
                p.lineTo(.{ 22, 15 });
                p.close();
                return p;
            }
            // M15.5 8.5a5 5 0 0 1 0 7: centre (11.93, 12).
            const c: Pt = .{ 15.5 - @sqrt(25.0 - 12.25), 12 };
            const a0 = std.math.atan2(8.5 - c[1], 15.5 - c[0]);
            p.moveTo(.{ 15.5, 8.5 });
            p.arc(c, 5, a0, -a0, 16);
        },
        .bell => {
            // M6 8a6 6 0 0 1 12 0c0 7 3 9 3 9H3s3-2 3-9
            p.moveTo(.{ 6, 8 });
            p.arc(.{ 12, 8 }, 6, pi, 2 * pi, 20);
            p.cubic(.{ 18, 15 }, .{ 21, 17 }, .{ 21, 17 }, 12);
            p.lineTo(.{ 3, 17 });
            p.cubic(.{ 3, 17 }, .{ 6, 15 }, .{ 6, 8 }, 12);
            // M10.3 21a1.94 1.94 0 0 0 3.4 0: a small cup under the bell.
            const h = @sqrt(1.94 * 1.94 - 1.7 * 1.7);
            const c: Pt = .{ 12, 21 - h };
            const a0 = std.math.atan2(21 - c[1], 10.3 - c[0]);
            p.moveTo(.{ 10.3, 21 });
            p.arc(c, 1.94, a0, pi - a0, 8);
        },
        .wired => {
            // Lucide ethernet-port: a socket, m15 20 3-3h2a2 2 0 0 0 2-2V6a2 2 0 0 0-2-2H4
            // a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h2l3 3z, and four pins M6 8v1 M10 8v1 M14 8v1 M18 8v1.
            p.moveTo(.{ 15, 20 });
            p.lineTo(.{ 18, 17 });
            p.lineTo(.{ 20, 17 });
            p.arc(.{ 20, 15 }, 2, pi / 2.0, 0, 6);
            p.lineTo(.{ 22, 6 });
            p.arc(.{ 20, 6 }, 2, 0, -pi / 2.0, 6);
            p.lineTo(.{ 4, 4 });
            p.arc(.{ 4, 6 }, 2, -pi / 2.0, -pi, 6);
            p.lineTo(.{ 2, 15 });
            p.arc(.{ 4, 15 }, 2, pi, pi / 2.0, 6);
            p.lineTo(.{ 6, 17 });
            p.lineTo(.{ 9, 20 });
            p.lineTo(.{ 15, 20 });
            for ([_]f32{ 6, 10, 14, 18 }) |x| {
                p.moveTo(.{ x, 8 });
                p.lineTo(.{ x, 9 });
            }
        },
        .offline => {
            // The Wi-Fi waves with a slash through them (Lucide wifi-off, simplified).
            const big: Pt = .{ 12, 12.55 + @sqrt(121.0 - 49.0) };
            const a_big = std.math.atan2(12.55 - big[1], 5 - big[0]);
            p.moveTo(.{ 5, 12.55 });
            p.arc(big, 11, a_big, -pi - a_big, 24);
            const small: Pt = .{ 12, 16.4 + @sqrt(36.0 - 12.25) };
            const a_small = std.math.atan2(16.4 - small[1], 8.5 - small[0]);
            p.moveTo(.{ 8.5, 16.4 });
            p.arc(small, 6, a_small, -pi - a_small, 16);
            p.moveTo(.{ 12, 20 });
            p.lineTo(.{ 12.01, 20 });
            p.moveTo(.{ 2, 2 });
            p.lineTo(.{ 22, 22 });
        },
    }
    p.close();
    return p;
}

/// Draws `icon` in a `size`-pixel square at (x, y), the stroke `size / 12` wide (2 of 24).
pub fn stroke(canvas: *draw.Canvas, icon: Icon, x: f32, y: f32, size: f32, color: draw.Color) void {
    const path = build(icon);
    const k = size / 24;
    const half = 1.0 * k; // stroke-width 2, halved
    const area = canvas.clip(.{ .x = x, .y = y, .w = size + 1, .h = size + 1 });
    for (area.y0..area.y1) |py| for (area.x0..area.x1) |px| {
        // Pixel centre, in icon units.
        const q: Pt = .{ (@as(f32, @floatFromInt(px)) + 0.5 - x) / k, (@as(f32, @floatFromInt(py)) + 0.5 - y) / k };
        var best: f32 = std.math.inf(f32);
        var start: usize = 0;
        for (path.ends[0..path.strokes]) |end| {
            if (end - start == 1) {
                best = @min(best, dist(q, path.pts[start], path.pts[start]));
            } else for (start + 1..end) |i| {
                best = @min(best, dist(q, path.pts[i - 1], path.pts[i]));
            }
            start = end;
        }
        const d = best * k;
        const cover = std.math.clamp(half + 0.5 - d, 0, 1);
        if (cover > 0) canvas.blend(px, py, color, cover);
    };
}

fn dist(q: Pt, a: Pt, b: Pt) f32 {
    const abx = b[0] - a[0];
    const aby = b[1] - a[1];
    const len2 = abx * abx + aby * aby;
    const t = if (len2 == 0) 0 else std.math.clamp(((q[0] - a[0]) * abx + (q[1] - a[1]) * aby) / len2, 0, 1);
    const dx = q[0] - (a[0] + t * abx);
    const dy = q[1] - (a[1] + t * aby);
    return @sqrt(dx * dx + dy * dy);
}

test "icons stay inside their box and draw something" {
    var px: [30 * 30]u32 = @splat(0);
    var c: draw.Canvas = .{ .pixels = &px, .width = 30, .height = 30, .mask = &.{}, .acc = &.{} };
    inline for (.{ Icon.wifi, Icon.sound, Icon.bell, Icon.sound_off, Icon.wired, Icon.offline }) |icon| {
        @memset(&px, 0);
        stroke(&c, icon, 0, 0, 24, .{ .r = 1, .g = 1, .b = 1 });
        var ink: usize = 0;
        for (px) |v| if (v != 0) {
            ink += 1;
        };
        try std.testing.expect(ink > 20 and ink < 400);
    }
}
