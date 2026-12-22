//! The faces: the desktop's own text font, and its display cut for the big words.

const zui = @import("zui");
const text = zui.text;

pub const Face = enum(u8) {
    text = 0,
    medium,
    strong,
    display,

    pub fn id(f: Face) text.FaceId {
        return @backingInt(f);
    }
};

const roles = [_]text.desktop.Role{
    .{ .kind = .sans, .weight = 400 },
    .{ .kind = .sans, .weight = 500 },
    .{ .kind = .sans, .weight = 600 },
    .{ .kind = .sans, .weight = 500, .display = true },
};

pub fn desktop(fonts: *text.Fonts, env: zui.os.sys.Environ) text.desktop.Error!text.desktop.Loaded {
    return text.desktop.load(fonts, env, &roles, text.desktop.limit_ns);
}

/// zui's own Inter, the same everywhere, for the tests.
pub fn forTests() text.Fonts {
    var f: text.Fonts = .{};
    for ([_]f32{ 400, 500, 600, 500 }, 0..) |w, i| {
        _ = f.addVariable(zui.ui.fonts.inter_variable, &.{ .wght(w), .opsz(if (i == 3) 32 else 14) }) catch unreachable;
    }
    return f;
}
