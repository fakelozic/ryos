//! What more than one app of RyOS does with files, once: Files and Text Editor put things in the same Trash, by the same
//! code. An app's build.zig makes a module of this file, called "shared".

/// Copying, moving and deleting, so that no file is ever lost or half there.
pub const fs = @import("fs.zig");
/// The Trash, which every other program on the computer uses too.
pub const trash = @import("trash.zig");

test {
    _ = fs;
    _ = trash;
}
