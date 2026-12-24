//! Settings' faces: those of the panel, in the weights the design uses here, and the monospace one for the
//! page about words.

const zui = @import("zui");
const Text = @import("../prefs.zig").Prefs.Text;
const Families = @import("../fonts.zig").Families;
const text = zui.text;

/// In the order of `Face` in ../fonts.zig: text, medium, bold; then the monospace one.
const weights = [_]u16{ 400, 480, 600 };
pub const mono: text.FaceId = weights.len;

pub fn desktop(fonts: *text.Fonts, env: zui.os.sys.Environ, chosen: *const Text) text.desktop.Error!text.desktop.Loaded {
    var f: Families = .{};
    f.init(chosen);
    const roles = [_]text.desktop.Role{
        .{ .weight = weights[0], .families = &f.sans },
        .{ .weight = weights[1], .families = &f.sans },
        .{ .weight = weights[2], .families = &f.sans },
        .{ .kind = .mono, .weight = 400, .families = &f.mono },
    };
    return text.desktop.load(fonts, env, &roles, text.desktop.limit_ns);
}

/// zui's own fonts, the same everywhere, for the tests.
pub fn forTests() text.Fonts {
    var f: text.Fonts = .{};
    for (weights) |w| _ = f.addVariable(zui.ui.fonts.inter_variable, &.{ .wght(@floatFromInt(w)), .opsz(14) }) catch unreachable;
    _ = f.addVariable(zui.ui.fonts.inter_variable, &.{.wght(400)}) catch unreachable;
    return f;
}
