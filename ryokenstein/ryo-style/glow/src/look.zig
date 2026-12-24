//! The design's colours and sizes, as they were settled on 2026-12-24.

const std = @import("std");
const zui = @import("zui");
const Color = zui.draw.Color;
const prefs = @import("prefs.zig");

/// The panel is so high, and its buttons.
pub const high = 40;
/// With a dock it is a thin bar.
pub const thin = 32;
pub const button = 32;
/// What opens from it keeps so far away, from it and from the screen's edges.
pub const gap = 8;
/// Around what opens: room for its shadow.
pub const margin = 56;
/// Every surface's corners, and those of all that lies in one.
pub const round = 8;
pub const inner = 4;
/// The corners' shape, as every window has it.
pub const exponent = 2.3784142;

/// What the window program does behind glass.
/// What the window program does behind glass. Nothing below is darker than `least` or brighter than `most` in it: a
/// white window behind the dark menu would be a bright patch, however soft.
pub const Film = struct { blur: f32, saturation: f32, brightness: f32, least: f32 = 0, most: f32 = 1 };

pub const Pal = struct {
    light: bool,
    paper: Color,
    bar: Color,
    pop: Color,
    ink: Color,
    txt: Color,
    sub: Color,
    dim: Color,
    /// Over anything: a line, what is chosen, what the mouse is on, a field.
    hair: Color,
    on: Color,
    over: Color,
    flat: Color,
    hot: Color,
    hot_ink: Color,
    cool: Color,
    track: Color,
    good: Color,
    shade: Color,
    /// Messages that lie under another one, the upper first, and their edge. Light on light they are told apart by a
    /// darker tone; in the dark the edge does it.
    sheets: [2]Color = undefined,
    sheet_edge: Color = undefined,
    /// Over what glass shows.
    glass: Color,
    film: Film,
    /// So much of `bar` lies over the glass of the panel and the dock. The light ones need more, or they
    /// turn grey over a dark picture.
    bar_tint: f32,
    /// Around what is open.
    haze: Color,
    light_blue: Color,
    light_deep: Color,
    light_warm: Color,

    pub fn of(light: bool, scheme: prefs.Scheme) Pal {
        var p: Pal = if (light) .{
            .light = true,
            .paper = .hex(0xe9ecf5),
            .bar = .hex(0xf7f8fc),
            .pop = .hex(0xfafbfe),
            .ink = .hex(0x151720),
            .txt = .hex(0x353945),
            .sub = .hex(0x525a6d),
            .dim = .hex(0x606879),
            .hair = over(0x101632, 0x21),
            .on = over(0x101632, 0x1f),
            .over = over(0x101632, 0x0f),
            .flat = over(0x101632, 0x0b),
            .hot = .hex(0xbb3d0e),
            .hot_ink = .hex(0xffffff),
            .cool = .hex(0x364ddc),
            .track = .hex(0xc4cbd9),
            .good = .hex(0x007657),
            .shade = over(0x101632, 0x38),
            .glass = .rgba(248, 250, 255, 0.8),
            .film = .{ .blur = 110, .saturation = 1.9, .brightness = 1.04, .least = 0.6 },
            .bar_tint = 0.86,
            .haze = .rgba(16, 22, 50, 0.1),
            .light_blue = .rgba(38, 57, 215, 1),
            .light_deep = .rgba(13, 15, 62, 1),
            .light_warm = .rgba(255, 84, 30, 1),
        } else .{
            .light = false,
            .paper = .hex(0x0c0d13),
            .bar = .hex(0x101116),
            .pop = .hex(0x15171e),
            .ink = .hex(0xf4f5fb),
            .txt = .hex(0xd0d2dd),
            .sub = .hex(0xa6aaba),
            .dim = .hex(0x868b9f),
            .hair = over(0xffffff, 0x17),
            .on = over(0xffffff, 0x21),
            .over = over(0xffffff, 0x12),
            .flat = over(0xffffff, 0x0c),
            .hot = .hex(0xff8045),
            .hot_ink = .hex(0x16100c),
            .cool = .hex(0x8697ff),
            .track = .hex(0x3b3f4e),
            .good = .hex(0x62d5ac),
            .shade = over(0, 0x88),
            .glass = .rgba(31, 34, 47, 0.64),
            .film = .{ .blur = 110, .saturation = 2, .brightness = 0.75, .most = 0.38 },
            .bar_tint = 0.58,
            .haze = .rgba(4, 5, 14, 0.24),
            .light_blue = .rgba(56, 75, 255, 1),
            .light_deep = .rgba(18, 13, 70, 1),
            .light_warm = .rgba(255, 84, 30, 1),
        };
        switch (scheme) {
            .orange => {},
            .pink => {
                p.hot = if (light) .hex(0xdb146d) else .hex(0xff55a3);
                p.light_warm = if (light) .rgba(246, 32, 124, 1) else .rgba(255, 56, 143, 1);
            },
            .mint => if (light) {
                p.paper = .hex(0xe4f0ea);
                p.bar = .hex(0xf4fbf7);
                p.pop = .hex(0xf8fdfa);
                p.ink = .hex(0x10201a);
                p.txt = .hex(0x2e4038);
                p.sub = .hex(0x4a5f55);
                p.dim = .hex(0x5e7368);
                p.hair = over(0x0a3525, 0x21);
                p.on = over(0x0a3525, 0x1f);
                p.over = over(0x0a3525, 0x0f);
                p.flat = over(0x0a3525, 0x0b);
                p.hot = .hex(0x007a55);
                p.cool = .hex(0x0c776c);
                p.track = .hex(0xbccfc5);
                p.good = .hex(0x007a55);
                p.shade = over(0x0a3525, 0x38);
                p.glass = .rgba(247, 252, 249, 0.8);
                p.light_blue = .rgba(10, 135, 96, 1);
                p.light_deep = .rgba(4, 62, 46, 1);
                p.light_warm = .rgba(60, 214, 152, 1);
            } else {
                p.paper = .hex(0x0c0e0d);
                p.bar = .hex(0x101211);
                p.pop = .hex(0x161817);
                p.ink = .hex(0xf4f6f5);
                p.txt = .hex(0xd0d4d2);
                p.sub = .hex(0xa6acaa);
                p.dim = .hex(0x868d8a);
                p.hot = .hex(0x4fe0a4);
                p.hot_ink = .hex(0x04140d);
                p.cool = .hex(0x5ccbb6);
                p.track = .hex(0x3c413f);
                p.glass = .rgba(32, 36, 34, 0.64);
                p.light_blue = .rgba(20, 158, 112, 1);
                p.light_deep = .rgba(5, 48, 37, 1);
                p.light_warm = .rgba(132, 255, 204, 1);
            },
        }
        p.sheets = if (light) .{ p.pop.mix(p.ink, 0.09), p.pop.mix(p.ink, 0.15) } else .{ p.pop, p.pop };
        p.sheet_edge = if (light) p.ink.withAlpha(0.17) else p.hair;
        return p;
    }
};

fn over(c: u24, a: u8) Color {
    return .hexAlpha(c, @as(f32, @floatFromInt(a)) / 255);
}

/// The panel's own glass, and the dock's.
pub fn barFilm(light: bool) Film {
    return .{ .blur = 28, .saturation = 1.35, .brightness = 1, .least = if (light) 0.4 else 0 };
}
/// Around what is open the desktop gets out of focus: so soft right beside it, and nothing so far away.
pub const haze_blur = 3;
pub const haze_reach = 260;
pub const haze_far = 1600;

/// The way everything here moves: quick away, soft arrival. The curve (.2, .8, .2, 1).
pub const settle: zui.motion.Curve = .{ .custom = .{ .value = settled, .slope = slope } };

fn bezier(a: f64, b: f64, u: f64) f64 {
    const v = 1 - u;
    return 3 * v * v * u * a + 3 * v * u * u * b + u * u * u;
}
fn along(t: f64) f64 {
    var low: f64 = 0;
    var top: f64 = 1;
    for (0..30) |_| {
        const mid = (low + top) / 2;
        if (bezier(0.2, 0.2, mid) < t) low = mid else top = mid;
    }
    return (low + top) / 2;
}
fn settled(t: f64) f64 {
    return bezier(0.8, 1, along(t));
}
fn slope(t: f64) f64 {
    const h = 1e-4;
    return (settled(@min(1, t + h)) - settled(@max(0, t - h))) / (@min(1, t + h) - @max(0, t - h));
}

test "the curve is the design's" {
    const t = std.testing;
    // Worked out apart from this: cubic-bezier(.2,.8,.2,1).
    for ([_][2]f64{ .{ 0.1, 0.3967 }, .{ 0.25, 0.7673 }, .{ 0.5, 0.9461 }, .{ 0.75, 0.9911 } }) |c| try t.expectApproxEqAbs(c[1], settle.at(c[0]), 0.0002);
    try t.expect(settle.at(1) == 1 and settle.at(0) == 0);
}

test "all words can be read" {
    const contrast = zui.draw.color.contrast;
    for ([_]bool{ false, true }) |light| for (std.enums.values(prefs.Scheme)) |s| {
        const p: Pal = .of(light, s);
        for ([_]Color{ p.bar, p.pop }) |ground| {
            for ([_]Color{ p.ink, p.txt, p.sub }) |c| try std.testing.expect(contrast(c, ground) > 5.5);
            for ([_]Color{ p.dim, p.hot }) |c| try std.testing.expect(contrast(c, ground) >= 4.5);
        }
        try std.testing.expect(contrast(p.hot_ink, p.hot) >= 4.5);
        // Glass over the worst there can be behind it: black for the light design, white for the dark one.
        const worst = (if (light) p.film.least else p.film.most) * p.film.brightness;
        const behind: Color = .{ .r = worst, .g = worst, .b = worst, .a = 1 };
        const seen = behind.mix(p.glass.withAlpha(1), p.glass.a);
        try std.testing.expect(contrast(p.ink, seen) > 7);
        try std.testing.expect(contrast(p.txt, seen) > 6 and contrast(p.sub, seen) > 4.5);
        // The light panel over a black picture. (The dark one over a white picture is as the design has it.)
        const w = barFilm(light).least;
        if (light) try std.testing.expect(contrast(p.sub, (Color{ .r = w, .g = w, .b = w, .a = 1 }).mix(p.bar, p.bar_tint)) > 4.5);
    };
}
