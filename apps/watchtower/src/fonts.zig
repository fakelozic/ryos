//! The faces: the desktop's own text font, its display cut for the big numbers, and its monospace
//! font for command lines and paths.

const zui = @import("zui");
const text = zui.text;

pub const Face = enum(u8) {
    text = 0,
    medium,
    strong,
    display,
    title,
    mono,

    pub fn id(f: Face) text.FaceId {
        return @backingInt(f);
    }
};

const weights = [_]u16{ 400, 480, 550, 540, 620 };

const roles = [_]text.desktop.Role{
    .{ .kind = .sans, .weight = weights[0] },
    .{ .kind = .sans, .weight = weights[1] },
    .{ .kind = .sans, .weight = weights[2] },
    .{ .kind = .sans, .weight = weights[3], .display = true },
    .{ .kind = .sans, .weight = weights[4], .display = true },
    .{ .kind = .mono },
};

pub fn desktop(fonts: *text.Fonts, env: zui.os.sys.Environ) text.desktop.Error!text.desktop.Loaded {
    return text.desktop.load(fonts, env, &roles, text.desktop.limit_ns);
}

/// zui's own Inter, the same everywhere, for the tests: for the monospace one too.
pub fn forTests() text.Fonts {
    var f: text.Fonts = .{};
    for (weights, 0..) |w, i| {
        _ = f.addVariable(zui.ui.fonts.inter_variable, &.{ .wght(@floatFromInt(w)), .opsz(if (i >= 3) 32 else 14) }) catch unreachable;
    }
    _ = f.addVariable(zui.ui.fonts.inter_variable, &.{ .wght(400), .opsz(14) }) catch unreachable;
    return f;
}
