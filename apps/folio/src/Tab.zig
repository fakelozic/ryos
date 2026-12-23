//! One open file: its text, its editor, where it is on the disk and how it is shown. The app keeps one per
//! tab; the view draws the one in front.

const std = @import("std");
const core = @import("core");
const Recovery = @import("Recovery.zig");
const Words = @import("Words.zig");
const View = @import("view/View.zig");
const Reader = @import("view/Reader.zig");
const Family = @import("view/fonts.zig").Family;
const entries = @import("workspace/entries.zig");

const Tab = @This();

/// What a text without a file is called.
pub const unnamed = "untitled";

gpa: std.mem.Allocator,
/// Never another tab's, also after this one is closed.
id: u32,
/// The file as given, owned; empty for a text that has no file yet.
path: []u8,
/// The same from the root, owned; empty when there is no file, or the folder it is in isn't known.
full: []u8,
/// Its last part ("binsar.md").
name: []const u8,
/// What the status bar calls it ("journal/binsar.md"), owned.
label: []u8,
kind: entries.Kind,
doc: core.Document,
ed: core.Editor,
/// What the file was when read or last written; null while it doesn't exist.
identity: ?core.disk.Identity,
/// While the file doesn't exist: the text's state when that was seen. If the file comes, it may only
/// take the place of a text nobody changed since.
absent: u64 = 0,
/// The text isn't read yet: a tab of last time that nobody looked at so far.
asleep: bool = false,
/// The copy of its unsaved text.
copy: Recovery.Slot = .{},
words: Words = .{},
/// Where it was scrolled to when another tab came in front.
scrolled: View.Anchor = .{},
family: Family = .jb,
/// It is shown to be read, not to be written.
reading: bool = false,
/// Where it was read when another tab came in front, and whether it was scrolled since it was opened to be read.
read_at: ?Reader.Place = null,
read_moved: bool = false,
/// Someone else changed the file while there were changes here, and the person was told.
told_changed: bool = false,
/// Its changes aren't wanted: asked while closing.
unwanted: bool = false,

/// Opens a document holding `bytes` (a whole file, copied) in place. `identity` is null for a file
/// that doesn't exist yet. `folder` is what `path` is relative to.
pub fn init(t: *Tab, gpa: std.mem.Allocator, id: u32, shared: *core.Shared, folder: []const u8, path: []const u8, bytes: []const u8, identity: ?core.disk.Identity) !void {
    t.* = .{
        .gpa = gpa,
        .id = id,
        .path = &.{},
        .full = &.{},
        .name = unnamed,
        .label = &.{},
        .kind = .markdown,
        .doc = try .init(gpa, bytes),
        .ed = undefined,
        .identity = identity,
    };
    errdefer t.doc.deinit();
    try t.setPath(folder, path);
    t.ed = .init(gpa, &t.doc, shared);
    t.absent = t.doc.state;
}

pub fn deinit(t: *Tab) void {
    t.ed.deinit();
    t.doc.deinit();
    t.words.deinit(t.gpa);
    t.gpa.free(t.path);
    t.gpa.free(t.full);
    t.gpa.free(t.label);
    t.* = undefined;
}

/// Reads the file into a tab that slept.
pub fn wake(t: *Tab, bytes: []const u8, identity: core.disk.Identity) !void {
    std.debug.assert(t.asleep);
    const doc: core.Document = try .init(t.gpa, bytes);
    t.doc.deinit();
    t.doc = doc;
    t.words.deinit(t.gpa);
    t.words = .{};
    t.identity = identity;
    t.asleep = false;
}

/// The file has this name from now on.
pub fn setPath(t: *Tab, folder: []const u8, path: []const u8) error{OutOfMemory}!void {
    const owned = try t.gpa.dupe(u8, path);
    errdefer t.gpa.free(owned);
    const full = if (path.len > 0 and (folder.len > 0 or path[0] == '/'))
        try std.fs.path.resolvePosix(t.gpa, &.{ folder, path })
    else
        try t.gpa.dupe(u8, "");
    errdefer t.gpa.free(full);
    const label = try t.gpa.dupe(u8, if (path.len == 0) unnamed else labelOf(path));
    t.gpa.free(t.path);
    t.gpa.free(t.full);
    t.gpa.free(t.label);
    t.path = owned;
    t.full = full;
    t.label = label;
    t.name = if (path.len == 0) unnamed else baseName(owned);
    t.kind = if (path.len == 0) .markdown else entries.kindOf(t.name) orelse .plain;
}

pub fn setLabel(t: *Tab, words: []const u8) error{OutOfMemory}!void {
    const mine = try t.gpa.dupe(u8, words);
    t.gpa.free(t.label);
    t.label = mine;
}

/// An empty text nobody wrote in: opening a file takes its place.
pub fn blank(t: *const Tab) bool {
    return t.path.len == 0 and t.doc.len() == 0 and !t.doc.dirty() and !t.doc.canUndo();
}

fn baseName(path: []const u8) []const u8 {
    const trimmed = std.mem.trimEnd(u8, path, "/");
    const slash = std.mem.findScalarLast(u8, trimmed, '/') orelse return trimmed;
    return trimmed[slash + 1 ..];
}

/// The file's folder and name, as the reference's status bar shows it ("journal/binsar.md").
fn labelOf(path: []const u8) []const u8 {
    const trimmed = std.mem.trimEnd(u8, path, "/");
    const slash = std.mem.findScalarLast(u8, trimmed, '/') orelse return trimmed;
    const parent = std.mem.findScalarLast(u8, trimmed[0..slash], '/') orelse {
        // "./x.md": the folder is "." and says nothing.
        if (std.mem.eql(u8, trimmed[0..slash], ".")) return trimmed[slash + 1 ..];
        return trimmed;
    };
    if (std.mem.eql(u8, trimmed[parent + 1 .. slash], ".")) return trimmed[slash + 1 ..];
    return trimmed[parent + 1 ..];
}

const testing = std.testing;

test "names: the tab shows the file, the status bar its folder too" {
    try testing.expectEqualStrings("binsar.md", baseName("./fixtures/journal/binsar.md"));
    try testing.expectEqualStrings("journal/binsar.md", labelOf("./fixtures/journal/binsar.md"));
    try testing.expectEqualStrings("binsar.md", labelOf("./binsar.md"));
    try testing.expectEqualStrings("binsar.md", labelOf("binsar.md"));
    try testing.expectEqualStrings("journal/binsar.md", labelOf("journal/binsar.md"));
}
