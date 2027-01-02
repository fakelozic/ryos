//! The colours and letters of our apps: the greys and the accent come from the desktop (`zui.dbus.look`), nothing else has
//! a colour of its own but what an app shows (a calendar's, a part of a disk's).

const std = @import("std");
const zui = @import("zui");
const text = zui.text;
const draw = zui.draw;
const Color = draw.Color;
const glow = draw.glow;
const Look = zui.dbus.look.Look;

pub const Face = enum(u8) {
    text = 0,
    medium,
    strong,
    mono,

    pub fn id(f: Face) text.FaceId {
        return @backingInt(f);
    }
};
const weights = [_]u16{ 400, 500, 600 };
const roles = [_]text.desktop.Role{
    .{ .kind = .sans, .weight = weights[0] },
    .{ .kind = .sans, .weight = weights[1] },
    .{ .kind = .sans, .weight = weights[2] },
    .{ .kind = .mono },
};

/// The desktop's own fonts.
pub fn fontsOf(fonts: *text.Fonts, env: zui.os.sys.Environ) text.desktop.Error!text.desktop.Loaded {
    return text.desktop.load(fonts, env, &roles, text.desktop.limit_ns);
}
/// zui's own Inter, the same everywhere, for the tests.
pub fn fontsForTests() text.Fonts {
    var f: text.Fonts = .{};
    for (weights ++ .{400}) |w| _ = f.addVariable(zui.ui.fonts.inter_variable, &.{ .wght(@floatFromInt(w)), .opsz(14) }) catch unreachable;
    return f;
}

/// Letters a little closer than the font has them, as in the drawings.
const tight = -0.01;
pub fn style(face: Face, size: f32) text.Style {
    return .{ .face = face.id(), .size = size, .spacing = tight * size, .tabular = true };
}

/// The corners: of what lies in a window, and of what lies over it.
pub const round = struct {
    /// How a corner bends: 2 is a part of a circle, 3.3 is Apple's curve.
    pub const curve = 3.3;
    pub const small = 4;
    pub const button = 5;
    pub const card = 9;
    pub const menu = 11;
};

pub const Pal = struct {
    light: bool,
    /// The window, and the list at its left.
    bg: Color,
    rail: Color,
    /// A card, and what lies over the window.
    flat: Color,
    pop: Color,
    line: Color,
    /// Titles, text, what explains, and the quietest that is still read.
    ink: Color,
    txt: Color,
    sub: Color,
    dim: Color,
    /// Under the pointer, and a button.
    over: Color,
    button: Color,
    /// What is chosen: the line in front of it, letters on that colour, and what lies behind it.
    hot: Color,
    hot_ink: Color,
    sel: Color,
    track: Color,
    good: Color,
    warn: Color,
    bad: Color,

    pub fn of(l: Look) Pal {
        const c = glow.with(l.dark, if (l.colors) |own| .from(own) else glow.softBlue(l.dark));
        return .{
            .light = !l.dark,
            .bg = c.bg,
            .rail = .hex(if (l.dark) 0x1d2123 else 0xe9eced),
            .flat = c.flat,
            .pop = c.pop,
            .line = c.hair,
            .ink = c.ink,
            .txt = c.txt,
            .sub = c.sub,
            .dim = c.dim,
            .over = c.fade,
            .button = if (l.dark) .hexAlpha(0xffffff, 0.094) else .hexAlpha(0x14181a, 0.086),
            .hot = c.hot,
            .hot_ink = c.hot_ink,
            .sel = c.hot.withAlpha(0.11),
            .track = c.track,
            .good = c.good,
            .warn = .hex(if (l.dark) 0xffa95a else 0xa35200),
            .bad = c.bad,
        };
    }
    /// The red button that can't be taken back, the same by day and by night: white letters are read on it.
    pub const danger = Color.hex(0xc8433c);

    /// The edge of what lies over the window: one pixel at every scale, lit from above.
    pub fn edge(p: *const Pal) draw.Border {
        // On a light one the shadow already hides half of what is faint.
        return .lit(p.pop, if (p.light) 0.6 else 0.4);
    }
};

/// Colours for things that lie side by side and have to be told apart, such as calendars and parts of a disk.
pub const Tone = enum {
    blue,
    green,
    orange,
    pink,
    violet,
    grey,

    pub fn on(t: Tone, p: *const Pal) Color {
        return switch (t) {
            .blue => if (p.light) .hex(0x2a659b) else .hex(0x8dbde6),
            .green => if (p.light) .hex(0x2f7a3c) else .hex(0x9ad29c),
            .orange => if (p.light) .hex(0xa65a10) else .hex(0xf0b37a),
            .pink => if (p.light) .hex(0xa83a6a) else .hex(0xe7a0bd),
            .violet => if (p.light) .hex(0x6a4fa3) else .hex(0xbba8ee),
            .grey => if (p.light) .hex(0x6b7379) else .hex(0x979fa5),
        };
    }
};

test "words can be read on everything they lie on, by day and by night" {
    for ([_]bool{ true, false }) |dark| {
        const p: Pal = .of(.{ .dark = dark });
        for ([_]Color{ p.bg, p.rail, p.flat, p.pop }) |under| {
            for ([_]Color{ p.ink, p.txt, p.sub, p.dim, p.hot, p.warn, p.bad }) |c| try std.testing.expect(contrast(c, under) >= 4.5);
            for (std.enums.values(Tone)) |t| try std.testing.expect(contrast(t.on(&p), under) >= 3);
        }
        try std.testing.expect(contrast(p.hot_ink, p.hot) >= 4.5);
        try std.testing.expect(contrast(.hex(0xffffff), Pal.danger) >= 4.5);
    }
}
fn contrast(a: Color, b: Color) f32 {
    const x = light(a);
    const y = light(b);
    return (@max(x, y) + 0.05) / (@min(x, y) + 0.05);
}
fn light(c: Color) f32 {
    const lin = struct {
        fn lin(v: f32) f32 {
            return if (v <= 0.04045) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
        }
    }.lin;
    return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b);
}
