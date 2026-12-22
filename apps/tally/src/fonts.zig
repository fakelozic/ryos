//! Tally's faces: the desktop's own fonts (KDE's `font=` and `fixed=`, Inter and JetBrains Mono
//! here) at the weights the design uses, as the phone calculator's `fonts.zig` names them. Big
//! numbers take the family's display cut when it has one (Inter Display), as the phone takes
//! Inter's display optical size. The tests take zui's own Inter, the same on every machine.

const zui = @import("zui");
const text = zui.text;

/// Where each face is in the fonts.
pub const Face = enum(u8) {
    /// Text, 500: history rows, the card, the column's foot.
    text = 0,
    /// Text, 700: headings, Clear.
    strong,
    /// Display, 400: Quiet's keys.
    light,
    /// Display, 500: the sum, the answer line, Dot's operators.
    display,
    /// Text, 600: the history's answers, Undo.
    medium,
    /// The monospace font, 500: Dot's digits, sum, answer and history.
    mono,

    pub fn id(f: Face) text.FaceId {
        return @intFromEnum(f);
    }
};

/// One step heavier than the design's 300–600 (2026-12-14): thin strokes lose contrast on a
/// dark background, and dark themes should avoid weights under 400.
const roles = [_]text.desktop.Role{
    .{ .kind = .sans, .weight = 500 },
    .{ .kind = .sans, .weight = 700 },
    .{ .kind = .sans, .weight = 400, .display = true },
    .{ .kind = .sans, .weight = 500, .display = true },
    .{ .kind = .sans, .weight = 600 },
    .{ .kind = .mono, .weight = 500 },
};

/// Every face from the desktop's fonts, in `Face`'s order.
pub fn desktop(fonts: *text.Fonts, env: zui.os.sys.Environ) text.desktop.Error!text.desktop.Loaded {
    return text.desktop.load(fonts, env, &roles, text.desktop.limit_ns);
}

/// Every face from zui's Inter (the mono one too: zui ships no monospace font), for the tests.
pub fn forTests() text.Fonts {
    var f: text.Fonts = .{};
    const inter = zui.ui.fonts.inter_variable;
    const weights = [_]f32{ 500, 700, 400, 500, 600, 500 };
    for (weights, 0..) |w, i| {
        const opsz: f32 = if (i == 2 or i == 3) 32 else 14;
        _ = f.addVariable(inter, &.{ .wght(w), .opsz(opsz) }) catch unreachable;
    }
    return f;
}
