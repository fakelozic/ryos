//! What more than one app of RyOS does, once: Files and Text Editor put things in the same Trash, and System Monitor and
//! Files draw the same light, by the same code. An app's build.zig makes a module of this file, called "shared".

/// Copying, moving and deleting, so that no file is ever lost or half there.
pub const fs = @import("fs.zig");
/// The Trash, which every other program on the computer uses too.
pub const trash = @import("trash.zig");

/// System Monitor's light: how much of something there was, as a glow that breaks into grain.
pub const light = @import("light.zig");
/// The list of files used lately that all programs share.
pub const readings = @import("readings.zig");
pub const recent = @import("recent.zig");
/// Calls to the desktop's services and the system's, for a thread that may wait.
pub const bus = @import("bus.zig");
/// The system's disk service: what disks there are, opening them and letting go of them.
pub const udisks = @import("udisks.zig");
/// A file the person chooses, in the desktop's own window.
pub const choose = @import("choose.zig");
/// How much fits on a disk, in words, and how full one is.
pub const amount = @import("amount.zig");
/// How an app's window came to its end, and whether that is a fault.
pub const ended = @import("ended.zig");
/// The colour themes: Glow, Gruvbox, Tokyo Night and others, for any app that lets one choose.
pub const themes = @import("themes.zig");
/// The app's own icon in its title bar.
pub const logo = @import("logo.zig");
/// Days and dates, and how clocks are set in a place.
pub const civil = @import("civil.zig");
pub const zone = @import("zone.zig");
/// Times as people say them.
pub const when = @import("when.zig");
/// Starting an app at a certain time while it is closed.
pub const rouse = @import("rouse.zig");
/// One message in one line of text, as the desktop's parts talk (ryo-cage/parts/line in Ryokenstein, the same file).
pub const line_words = @import("line_words.zig");
/// The corner of a window.
pub const shape = @import("shape.zig");
/// Apps' icons, and those of folders and files, drawn beside the window.
pub const icons = @import("icons.zig");
/// Apps' names and icons, by their `.desktop` files.
pub const entries = @import("entries.zig");
/// Which file an icon's name means, by the desktop's theme.
pub const icon_theme = @import("icon_theme.zig");
/// What kind a file is, by its name.
pub const types = @import("types.zig");
/// The small signs on buttons and rows.
pub const signs = @import("signs.zig");

test {
    _ = fs;
    _ = trash;
    _ = light;
    _ = bus;
    _ = udisks;
    _ = amount;
    _ = choose;
    _ = ended;
    _ = readings;
    _ = recent;
    _ = logo;
    _ = signs;
    _ = civil;
    _ = zone;
    _ = when;
    _ = rouse;
    _ = line_words;
    _ = icons;
    _ = icon_theme;
    _ = entries;
    _ = types;
    _ = themes;
}
