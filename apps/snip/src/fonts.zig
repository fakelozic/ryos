//! The faces: the desktop's own text font, in three weights.

const zui = @import("zui");
const text = zui.text;

pub const Face = enum(u8) {
    text = 0,
    medium,
    /// What is written on a picture, and numbers.
    bold,

    pub fn id(f: Face) text.FaceId {
        return @backingInt(f);
    }
};

const weights = [_]u16{ 400, 500, 600 };
const roles = [_]text.desktop.Role{
    .{ .kind = .sans, .weight = weights[0] },
    .{ .kind = .sans, .weight = weights[1] },
    .{ .kind = .sans, .weight = weights[2] },
};

pub fn desktop(fonts: *text.Fonts, env: zui.os.sys.Environ) text.desktop.Error!text.desktop.Loaded {
    return text.desktop.load(fonts, env, &roles, text.desktop.limit_ns);
}

/// zui's own Inter, the same everywhere, for the tests.
pub fn forTests() text.Fonts {
    var f: text.Fonts = .{};
    for (weights) |w| _ = f.addVariable(zui.ui.fonts.inter_variable, &.{ .wght(@floatFromInt(w)), .opsz(14) }) catch unreachable;
    return f;
}
