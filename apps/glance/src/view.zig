//! Where the picture is in the window: how big, and which point of it sits in the middle.
//! All in device pixels, so 1 is one picture pixel on one screen pixel.

const std = @import("std");

pub const Size = [2]f64;

/// The closest zoom: one picture pixel as a 32-pixel square.
pub const closest = 32;

pub const View = struct {
    /// Screen pixels per picture pixel.
    s: f64 = 1,
    /// The picture's point in the middle of the window.
    c: [2]f64 = .{ 0, 0 },

    /// The picture's top-left corner in the window.
    pub fn origin(v: View, window: Size) [2]f64 {
        return .{ window[0] / 2 - v.c[0] * v.s, window[1] / 2 - v.c[1] * v.s };
    }
};

/// The whole picture in the window; small ones keep their size.
pub fn fit(picture: Size, window: Size) View {
    const s = @min(1, window[0] / picture[0], window[1] / picture[1]);
    return .{ .s = s, .c = .{ picture[0] / 2, picture[1] / 2 } };
}

/// Centred along an axis it fits in, and never pulled past its edge along one it doesn't.
pub fn clamp(v: View, picture: Size, window: Size) View {
    var out = v;
    for (0..2) |i| {
        const half = window[i] / 2 / v.s;
        out.c[i] = if (picture[i] <= half * 2) picture[i] / 2 else std.math.clamp(v.c[i], half, picture[i] - half);
    }
    return out;
}

/// Zooms to `s` with the picture's point under `at` (from the window's middle) staying there.
pub fn zoomAt(v: View, s: f64, at: [2]f64) View {
    return .{ .s = s, .c = .{ v.c[0] + at[0] / v.s - at[0] / s, v.c[1] + at[1] / v.s - at[1] / s } };
}

/// The next step of a zoom by `k`, stopping at 100 % rather than passing it.
pub fn step(s: f64, k: f64, least: f64) f64 {
    const to = std.math.clamp(s * k, least, closest);
    if ((s < 0.999 and to > 1) or (s > 1.001 and to < 1)) return 1;
    return to;
}

/// The way from `a` to `b`: the size grows evenly to the eye, around the one point that a
/// straight zoom between the two would keep still.
pub fn between(a: View, b: View, t: f64) View {
    if (t >= 1) return b;
    if (t <= 0) return a;
    const d = 1 / a.s - 1 / b.s;
    if (@abs(d) < 1e-9) return .{ .s = b.s, .c = .{ a.c[0] + (b.c[0] - a.c[0]) * t, a.c[1] + (b.c[1] - a.c[1]) * t } };
    const s = a.s * std.math.pow(f64, b.s / a.s, t);
    var out: View = .{ .s = s };
    for (0..2) |i| out.c[i] = a.c[i] + (b.c[i] - a.c[i]) / d * (1 / a.s - 1 / s);
    return out;
}

const expect = std.testing.expect;
const near = std.testing.expectApproxEqAbs;

test "fit shrinks, never enlarges" {
    try near(0.5, fit(.{ 2000, 1000 }, .{ 1000, 1000 }).s, 1e-12);
    try near(1, fit(.{ 20, 10 }, .{ 1000, 1000 }).s, 1e-12);
}

test "the point under the pointer stays there, all the way through the zoom" {
    const a: View = .{ .s = 0.5, .c = .{ 1000, 500 } };
    const at = [2]f64{ 130, -70 };
    const b = zoomAt(a, 2, at);
    const point = a.c[0] + at[0] / a.s;
    for (0..11) |i| {
        const v = between(a, b, @as(f64, @floatFromInt(i)) / 10);
        try near(point, v.c[0] + at[0] / v.s, 1e-6);
    }
    try near(b.c[1], between(a, b, 0.999999).c[1], 1e-2);
}

test "clamp centres what fits and stops at the edges" {
    const v = clamp(.{ .s = 2, .c = .{ 0, 90 } }, .{ 100, 1000 }, .{ 400, 400 });
    try near(50, v.c[0], 1e-9);
    try near(100, v.c[1], 1e-9);
}

test "zoom steps stop at 100 %" {
    try near(1, step(0.9, 1.25, 0.1), 1e-12);
    try near(1, step(1.1, 0.8, 0.1), 1e-12);
    try near(1.25, step(1, 1.25, 0.1), 1e-12);
    try near(0.3, step(0.31, 0.8, 0.3), 1e-12);
}
