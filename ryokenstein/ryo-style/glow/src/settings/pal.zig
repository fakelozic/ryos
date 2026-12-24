//! The colours only Settings has, beside those in ../look.zig: its rows, its links, and its one pane of
//! glass, or the two solid grounds.

const std = @import("std");
const zui = @import("zui");
const look = @import("../look.zig");
const prefs = @import("../prefs.zig");
const Color = zui.draw.Color;

/// Along the top, above everything.
pub const head = 36;
/// How wide the list at the left is.
pub const rail = 252;
/// Where a page begins and ends across. All rows lie between.
pub const left = 290;
pub const right = 1041;
/// The corners of what lies in a page: a row's ground, a button, a picture.
pub const button = 5;
pub const card = 7;

pub const Tint = struct {
    /// What a row is called.
    key: Color,
    link: Color,
    /// Lines, and round what can be pressed.
    rule: Color,
    /// Where one types, on the glass.
    well: Color = undefined,
    /// What is chosen in the list, and between choices.
    press: Color,
    plate: Color,
    content: Color,
    sidebar: Color,
    page: Color,
    /// Over the glass, at the list and at the page.
    thin: Color,
    thick: Color,
    film: look.Film,
    /// The window's own edge: above, and at the sides.
    lip: Color,
    rim: Color,
    /// Where the list ends, on solid grounds.
    shade: Color,

    pub fn of(light: bool, scheme: prefs.Scheme) Tint {
        var t: Tint = if (light) .{
            .key = .hex(0x262935),
            .link = .hex(0x3049bd),
            .rule = over(0x152137, 0x1c),
            .press = over(0x0e1423, 0x1a),
            .plate = .hex(0xffffff),
            .content = .hex(0xfbfbfe),
            .sidebar = .hex(0xf6f8fd),
            .page = .hex(0xfbfcff),
            .thin = .rgba(236, 240, 251, 0.8),
            .thick = .rgba(251, 252, 255, 0.88),
            .film = .{ .blur = 84, .saturation = 1.8, .brightness = 1.05, .least = 0.3 },
            .lip = .hex(0xffffff),
            .rim = over(0xffffff, 0xa6),
            .shade = .rgba(30, 41, 99, 0.018),
        } else .{
            .key = .hex(0xe6e7ef),
            .link = .hex(0xa4b5ff),
            .rule = over(0xffffff, 0x14),
            .press = over(0xffffff, 0x18),
            .plate = over(0xffffff, 0x18),
            .content = .hex(0x101116),
            .sidebar = .hex(0x13151b),
            .page = .hex(0x111318),
            .thin = .rgba(26, 29, 42, 0.5),
            .thick = .rgba(17, 19, 27, 0.74),
            .film = .{ .blur = 84, .saturation = 1.9, .brightness = 0.72, .most = 0.6 },
            .lip = over(0xffffff, 0x24),
            .rim = over(0xffffff, 0x12),
            .shade = .rgba(2, 3, 12, 0.07),
        };
        t.well = if (light) over(0xffffff, 0x8c) else over(0, 0x33);
        if (scheme != .mint) return t;
        if (light) {
            t.key = .hex(0x22362d);
            t.link = .hex(0x007a55);
            t.rule = over(0x0a3525, 0x1c);
            t.press = over(0x0a3525, 0x1a);
            t.content = .hex(0xf8fdfa);
            t.sidebar = .hex(0xf4faf7);
            t.page = .hex(0xfafefc);
            t.thin = .rgba(230, 243, 236, 0.8);
            t.thick = .rgba(250, 254, 252, 0.88);
        } else {
            t.key = .hex(0xe6e9e7);
            t.link = .hex(0x6fdcb0);
            t.content = .hex(0x101211);
            t.sidebar = .hex(0x131615);
            t.page = .hex(0x111312);
            t.thin = .rgba(27, 31, 29, 0.55);
            t.thick = .rgba(17, 20, 19, 0.76);
        }
        return t;
    }
};

fn over(c: u24, a: u8) Color {
    return .hexAlpha(c, @as(f32, @floatFromInt(a)) / 255);
}

test "all words of a page can be read" {
    const contrast = zui.draw.color.contrast;
    for ([_]bool{ false, true }) |light| for (std.enums.values(prefs.Scheme)) |s| {
        const t: Tint = .of(light, s);
        const p: look.Pal = .of(light, s);
        for ([_]Color{ t.page, t.sidebar }) |ground| {
            for ([_]Color{ t.key, p.txt, p.sub }) |c| try std.testing.expect(contrast(c, ground) > 5.5);
            for ([_]Color{ t.link, p.dim }) |c| try std.testing.expect(contrast(c, ground) >= 4.5);
        }
        // Glass over the worst wallpaper: a black one under the light design, a white one under the dark one.
        const worst = (if (light) t.film.least else t.film.most) * t.film.brightness;
        for ([_]Color{ t.thin, t.thick }) |tint| {
            const seen = (Color{ .r = worst, .g = worst, .b = worst, .a = 1 }).mix(tint.withAlpha(1), tint.a);
            try std.testing.expect(contrast(t.key, seen) > 7 and contrast(p.sub, seen) > 4);
        }
    };
}
