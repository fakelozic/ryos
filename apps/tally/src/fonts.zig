//! Tally's faces: the desktop's own fonts (KDE's `font=` and `fixed=`, Inter and JetBrains Mono
//! here) at the weights the design uses, as the phone calculator's `fonts.zig` names them. Big
//! numbers take the family's display cut when it has one (Inter Display), as the phone takes
//! Inter's display optical size. The tests take zui's own Inter, the same on every machine.

const zui = @import("zui");
const text = zui.text;
const desktop_fonts = @import("desktop_fonts.zig");

/// Where each face is in the fonts.
pub const Face = enum(u8) {
    /// Text, 400: history rows, the card, the column's foot.
    text = 0,
    /// Text, 600: headings, Clear.
    strong,
    /// Display, 300: Quiet's keys.
    light,
    /// Display, 400: the sum, the answer line, Dot's operators.
    display,
    /// Text, 500: the history's answers, Undo.
    medium,
    /// The monospace font: Dot's digits, sum, answer and history.
    mono,

    pub fn id(f: Face) text.FaceId {
        return @intFromEnum(f);
    }
};

const roles = [_]desktop_fonts.Role{
    .{ .kind = .sans, .weight = 400 },
    .{ .kind = .sans, .weight = 600 },
    .{ .kind = .sans, .weight = 300, .display = true },
    .{ .kind = .sans, .weight = 400, .display = true },
    .{ .kind = .sans, .weight = 500 },
    .{ .kind = .mono },
};

/// Every face from the desktop's fonts, in `Face`'s order.
pub fn desktop(fonts: *text.Fonts, env: zui.os.sys.Environ) !void {
    try desktop_fonts.loadRoles(fonts, env, &roles);
}

/// Every face from zui's Inter (the mono one too: zui ships no monospace font), for the tests.
pub fn forTests() text.Fonts {
    var f: text.Fonts = .{};
    const inter = zui.ui.fonts.inter_variable;
    const weights = [_]f32{ 400, 600, 300, 400, 500, 400 };
    for (weights, 0..) |w, i| {
        const opsz: f32 = if (i == 2 or i == 3) 32 else 14;
        _ = f.addVariable(inter, &.{ .wght(w), .opsz(opsz) }) catch unreachable;
    }
    return f;
}
