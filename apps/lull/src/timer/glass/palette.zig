//! Every colour of the glass, in both looks.

const theme = @import("../theme.zig");
const Look = theme.Look;
const Accent = @import("zui").draw.glow.Accent;
const Phase = @import("../timer.zig").Phase;

/// An sRGB colour with an opacity.
pub const Colour = struct {
    rgb: [3]f32,
    alpha: f32,

    pub fn init(hex: u24, alpha: f32) Colour {
        return .{
            .rgb = .{
                @as(f32, @floatFromInt(hex >> 16)) / 255.0,
                @as(f32, @floatFromInt((hex >> 8) & 0xff)) / 255.0,
                @as(f32, @floatFromInt(hex & 0xff)) / 255.0,
            },
            .alpha = alpha,
        };
    }
};

/// One look, ready to paint.
pub const Palette = struct {
    body: Colour,
    text: Colour,
    /// The thin dark line around smoked text, which keeps it readable on a white page.
    outline: ?Colour,
    border: Colour,
    border_width: f32,
    accent: Colour,
};

const ink: u24 = 0x181b1d;
const pale: u24 = 0xf3f5f6;

/// The colours for a state: the window's (window/look.zig), a focus orange and a break blue, or RyOS's own. Without
/// blur the body is nearly solid, so the time still reads.
pub fn palette(look: Look, own: ?Accent, phase: Phase, paused: bool, frosted: bool) Palette {
    const smoked = look == .smoked;
    const accent: u24 = if (paused)
        (if (smoked) 0xcdd2d5 else 0x5b6369)
    else
        theme.phases(look, own)[@intFromBool(phase == .rest)];
    return if (smoked) .{
        .body = .init(ink, if (frosted) 0.50 else 0.88),
        .text = .init(pale, 1.0),
        .outline = .init(ink, 1.0),
        .border = .init(pale, 0.22),
        .border_width = 1.0,
        .accent = .init(accent, 1.0),
    } else .{
        .body = .init(0xf2f4f5, if (frosted) 0.45 else 0.88),
        .text = .init(0x1a1e20, 1.0),
        .outline = null,
        .border = .init(0xffffff, 0.24),
        .border_width = 1.0,
        .accent = .init(accent, 1.0),
    };
}
