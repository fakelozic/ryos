//! folio's core: documents, the editor's commands and the disk. No window, no fonts, no Wayland.
//! The app (src/main.zig and the rest of src/) drives it; tests drive it without a window.
//!
//! CONTRACT (F1). The `pub` names and signatures in this folder are what the app is built
//! against. The core agent owns everything inside src/core/ and may add to it freely; it must
//! not rename, remove or change the signature of anything that is `pub` today. If one must
//! change, say so in the report and leave the old one working.

const std = @import("std");

/// A text document: bytes, lines, undo, and which state is on disk.
pub const Document = @import("Document.zig");
/// Keys and typed text in, edits and requests (save, quit) out.
pub const Editor = @import("Editor.zig");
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
    _ = @import("document_test.zig");
    _ = @import("replay.zig");
    _ = @import("disk_test.zig");
    _ = @import("editor_test.zig");
}
