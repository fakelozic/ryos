//! Buzz's colours, dark and light. Which of the two, and in RyOS the colours of what is picked and of
//! the light, are the desktop's to say (`zui.dbus.look`).

const std = @import("std");
const zui = @import("zui");
const Color = zui.draw.Color;
const glow = zui.draw.glow;

pub const Palette = struct {
    /// Dark letters on a light window.
    light: bool,
    /// The files, the bar and the foot.
    canvas: Color,
    /// The side and the preview.
    rail: Color,
    /// What lies on the light.
    solid: Color,
    /// Between the parts of the window.
    line: Color,
    /// Round a menu and a field, and the short upright lines between buttons.
    edge: Color,
    /// Under the headings: fainter than `line`.
    fine: Color,
    ink: Color,
    label: Color,
    secondary: Color,
    faint: Color,
    /// Under the pointer.
    hover: Color,
    /// Pressed, or switched on.
    button: Color,
    /// The orange: the line in front of what is picked, the place shown, what goes on.
    hot: Color,
    /// Letters on it.
    hot_ink: Color,
    /// Behind what is picked, and the place shown.
    picked: Color,
    /// Bars that say how much.
    cool: Color,
    popup: Color,
    shadow: Color,

    /// The edge of what lies over the window, as see-through as the rest of it: one pixel at every
    /// scale, lit from above.
    pub fn raised(c: *const Palette, a: f32) zui.draw.Border {
        // On a light one the shadow already hides half of what is faint.
        var b: zui.draw.Border = .lit(c.popup, if (c.light) 0.6 else 0.4);
        b.color.a *= a;
        b.bottom.?.a *= a;
        return b;
    }
    /// Over a picture's outermost pixels: keeps it apart from a background of its own colour.
    pub fn outline(c: *const Palette) zui.draw.Border {
        return .{ .width = zui.draw.Border.hairline, .color = c.ink.withAlpha(0.14) };
    }
};

/// The Glow look's, as in Tally and Watchtower. Grey words are a step clearer than there in the dark: here
/// they are most of what is read.
pub const dark: Palette = palette(&glow.dark, dark_own);
pub const light: Palette = palette(&glow.light, light_own);

const dark_own: Own = .{
    .rail = .hex(0x1d2123),
    .secondary = .hex(0xb5bcc1),
    .faint = .hex(0xaab1b6),
    .button = alpha(0xffffff, 0x18),
    .shadow = alpha(0x050508, 0x52),
};

const light_own: Own = .{
    .rail = .hex(0xe9eced),
    .secondary = .hex(0x535a60),
    .faint = .hex(0x5b6369),
    .button = alpha(0x14181a, 0x16),
    .shadow = alpha(0x14181a, 0x24),
    .light = true,
};

/// What Buzz has besides the Glow look's own.
const Own = struct { rail: Color, secondary: Color, faint: Color, button: Color, shadow: Color, light: bool = false };

fn palette(c: *const glow.Colors, own: Own) Palette {
    return .{
        .light = own.light,
        .canvas = c.bg,
        .rail = own.rail,
        .solid = c.flat,
        .line = c.hair.withAlpha(0.8),
        .edge = c.hair,
        .fine = c.hair.withAlpha(0.5),
        .ink = c.ink,
        .label = c.txt,
        .secondary = own.secondary,
        .faint = own.faint,
        .hover = c.fade,
        .button = own.button,
        .hot = c.hot,
        .hot_ink = c.hot_ink,
        .picked = c.sel,
        .cool = c.cool,
        .popup = c.pop,
        .shadow = own.shadow,
    };
}

fn alpha(rgb: u24, a: u8) Color {
    return .hexAlpha(rgb, @as(f32, @floatFromInt(a)) / 255);
}

/// What the desktop asks for: dark or light, whether anything may move, and in RyOS its own colours.
pub const Look = zui.dbus.look.Look;

/// The desktop's colours, or the soft blue where it has none.
pub fn accent(l: Look) glow.Accent {
    return if (l.colors) |c| .from(c) else glow.softBlue(l.dark);
}

pub fn colors(l: Look) Palette {
    return if (l.dark) palette(&glow.with(true, accent(l)), dark_own) else palette(&glow.with(false, accent(l)), light_own);
}

test "the colours are dark or light, and the desktop's own where it has some" {
    const eq = std.testing.expectEqual;
    for ([_]bool{ true, false }) |is_dark| {
        // A desktop with no colours of its own: the soft blue, and nothing else is different.
        const c = colors(.{ .dark = is_dark });
        try eq(Color.hex(glow.softBlue(is_dark).hot), c.hot);
        try eq(c.hot, c.cool);
        const was = if (is_dark) dark else light;
        try eq(was.canvas, c.canvas);
        try eq(was.rail, c.rail);
    }
    const pond: zui.dbus.portal.Colors = .{ .hot = 0x112233, .hot_ink = 0xffffff, .cool = 0x445566, .blue = 1, .deep = 2, .warm = 3 };
    const own = colors(.{ .dark = false, .colors = pond });
    try eq(Color.hex(0x112233), own.hot);
    try eq(Color.hex(0x445566), own.cool);
    // The window itself keeps its grey.
    try eq(light.canvas, own.canvas);
    try eq(light.rail, own.rail);
}
