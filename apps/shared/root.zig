//! What more than one app of RyOS does, once: Files and Text Editor put things in the same Trash, and System Monitor and
//! Files draw the same light, by the same code. An app's build.zig makes a module of this file, called "shared".

/// Copying, moving and deleting, so that no file is ever lost or half there.
pub const fs = @import("fs.zig");
/// The Trash, which every other program on the computer uses too.
pub const trash = @import("trash.zig");

/// System Monitor's light: how much of something there was, as a glow that breaks into grain.
pub const light = @import("light.zig");
/// The list of files used lately that all programs share.
pub const recent = @import("recent.zig");
/// Calls to the desktop's services and the system's, for a thread that may wait.
pub const bus = @import("bus.zig");
/// The colour themes: Glow, Gruvbox, Tokyo Night and others, for any app that lets one choose.
pub const themes = @import("themes.zig");
/// The app's own icon in its title bar.
pub const logo = @import("logo.zig");
/// The corner of a window.
pub const shape = @import("shape.zig");
/// The small signs on buttons and rows.
pub const signs = @import("signs.zig");

test {
    _ = fs;
    _ = trash;
    _ = light;
    _ = bus;
    _ = recent;
    _ = logo;
    _ = signs;
    _ = themes;
}
