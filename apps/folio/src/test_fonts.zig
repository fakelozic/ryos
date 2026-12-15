//! JetBrains Mono, embedded for tests and shots only, so they look the same on every machine.
//! Nothing in the app proper imports this file, so the font bytes stay out of the binary.
//! The licence is assets/fonts/OFL-JetBrainsMono.txt.

const zui = @import("zui");

pub const regular = @embedFile("jetbrains_regular");
pub const bold = @embedFile("jetbrains_bold");

/// Face 0 regular, face 1 bold, as the app loads them.
pub fn fonts() zui.text.Fonts {
    var f: zui.text.Fonts = .{};
    _ = f.add(regular) catch unreachable;
    _ = f.add(bold) catch unreachable;
    return f;
}
