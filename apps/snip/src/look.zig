//! Colours and sizes: those of RyOS's panel, since the tools lie over the same screen. On another desktop they are the same
//! with the soft blue all our apps have there.

const std = @import("std");
const zui = @import("zui");
const Color = zui.draw.Color;

/// The corners of a bar, and of what lies in one.
pub const round = 11;
pub const inner = 5;
/// The corners of a window in RyOS.
pub const window_round = 12;
/// Apple's curve, as every window of RyOS has it.
pub const exponent = 3.3;
/// How softly a bar lies on the picture.
pub const shadow = .{ .blur = 14, .down = 3 };
/// How long something moves, in milliseconds.
pub const motion = 130;

/// A curve that begins quickly and comes to rest softly.
pub const settle: zui.motion.Curve = .ease_out;

pub const Pal = struct {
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
    /// A switch that is off.
    off: Color,
    shade: Color,
    /// Around what lies over something else.
    edge: Color,

    pub fn of(look: zui.dbus.look.Look) Pal {
        const blue = zui.draw.glow.softBlue(look.dark);
        const hot: Color = .hex(if (look.colors) |c| c.hot else blue.hot);
        const hot_ink: Color = .hex(if (look.colors) |c| c.hot_ink else blue.hot_ink);
        const cool: Color = .hex(if (look.colors) |c| c.cool else blue.cool);
        return if (!look.dark) .{
            .pop = .hex(0xfbfcfd),
            .ink = .hex(0x1a1e20),
            .txt = .hex(0x353b3f),
            .sub = .hex(0x535a60),
            .dim = .hex(0x636b71),
            .hair = .hexAlpha(0x1a1e20, 0.12),
            .on = .hexAlpha(0x1a1e20, 0.12),
            .over = .hexAlpha(0x1a1e20, 0.06),
            .flat = .hexAlpha(0x1a1e20, 0.045),
            .hot = hot,
            .hot_ink = hot_ink,
            .cool = cool,
            .off = .hex(0x858d93),
            .shade = .hexAlpha(0x0d1216, 0.24),
            .edge = .hexAlpha(0x1a1e20, 0.2),
        } else .{
            .pop = .hex(0x202427),
            .ink = .hex(0xebedee),
            .txt = .hex(0xcdd2d5),
            .sub = .hex(0xa6adb2),
            .dim = .hex(0x8f979d),
            .hair = .hexAlpha(0xffffff, 0.09),
            .on = .hexAlpha(0xffffff, 0.125),
            .over = .hexAlpha(0xffffff, 0.067),
            .flat = .hexAlpha(0xffffff, 0.047),
            .hot = hot,
            .hot_ink = hot_ink,
            .cool = cool,
            .off = .hex(0x585f65),
            .shade = .hexAlpha(0x000000, 0.47),
            .edge = .hexAlpha(0xffffff, 0.13),
        };
    }
};
