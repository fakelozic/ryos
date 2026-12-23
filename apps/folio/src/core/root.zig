//! folio's core: documents, the editor's commands and the disk. No window, no fonts, no Wayland.
//! The app (src/main.zig and the rest of src/) drives it; tests drive it without a window.
//!
//! Everything here is plain data and functions; an app gives it a `Document`, one `Shared` for all its
//! editors, and carries out the `Editor.Effect`s it gets back.

const std = @import("std");

/// A text document: bytes, lines, undo, and which state is on disk.
pub const Document = @import("Document.zig");
/// Keys and typed text in, edits and requests (save, quit) out.
pub const Editor = @import("Editor.zig");
/// What all open editors share: registers, the last search, the last change, Vim on or off.
pub const Shared = @import("Shared.zig");
/// Vim's keys read as commands.
pub const vim = @import("vim.zig");
/// Where motions go.
pub const motion = @import("motion.zig");
/// Vim's text objects.
pub const object = @import("object.zig");
/// Finding literal text.
pub const search = @import("search.zig");
/// What the app passes to `Editor.input`.
pub const input = @import("input.zig");
/// Reading and safely writing files.
pub const disk = @import("disk.zig");
/// Grapheme cluster boundaries over the document's two pieces.
pub const grapheme = @import("grapheme.zig");
/// Plain-text scripts of inputs and expected results, run over an `Editor` (tests/replay/).
pub const replay = @import("replay.zig");

pub const Input = input.Input;

test {
    std.testing.refAllDecls(@This());
    _ = @import("grapheme.zig");
    _ = @import("vim.zig");
    _ = @import("motion.zig");
    _ = @import("object.zig");
    _ = @import("search.zig");
    _ = @import("document_test.zig");
    _ = @import("replay.zig");
    _ = @import("disk_test.zig");
    _ = @import("editor_test.zig");
}
