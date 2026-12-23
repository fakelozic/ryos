//! The app's fonts, for tests, shots and the bench.

const zui = @import("zui");

pub fn fonts() zui.text.Fonts {
    return @import("view/fonts.zig").load();
}
