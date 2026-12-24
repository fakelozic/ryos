//! Finding, reading and writing pictures, without showing them.

/// An icon's file by its name, as the icon themes say.
pub const theme = @import("icon_theme.zig");
/// The apps' own pictures, drawn at the size asked for.
pub const icons = @import("icons.zig");
/// Pictures that apps name in messages: a file, or a name.
pub const named = @import("named.zig");
/// Writes a picture as a PNG, quickly.
pub const write = @import("write.zig");
/// Reads every kind of PNG there is.
pub const png = @import("png.zig");

test {
    _ = theme;
    _ = icons;
    _ = named;
    _ = write;
    _ = png;
}
