//! One open file: its text, its editor and where it is on the disk. The app keeps one per tab; the
//! view draws the one in front.

const std = @import("std");
const core = @import("core");
const Recovery = @import("Recovery.zig");

const Tab = @This();

gpa: std.mem.Allocator,
/// The file as given, owned.
path: []u8,
/// The same from the root, owned; empty when the folder it is in isn't known. Recovery copies go by it.
full: []u8,
/// Its last part ("binsar.md").
name: []const u8,
/// Its folder and name ("journal/binsar.md"), for the status bar.
label: []const u8,
doc: core.Document,
ed: core.Editor,
/// What the file was when read or last written; null while it doesn't exist yet.
identity: ?core.disk.Identity,
/// The copy of its unsaved text.
copy: Recovery.Slot = .{},

/// Opens a document holding `bytes` (a whole file, copied) in place. `identity` is null for a file
/// that doesn't exist yet. `folder` is what `path` is relative to.
pub fn init(t: *Tab, gpa: std.mem.Allocator, shared: *core.Shared, folder: []const u8, path: []const u8, bytes: []const u8, identity: ?core.disk.Identity) !void {
    const owned = try gpa.dupe(u8, path);
    errdefer gpa.free(owned);
    const full = if (folder.len > 0 or std.mem.startsWith(u8, path, "/"))
        try std.fs.path.resolvePosix(gpa, &.{ folder, path })
    else
        try gpa.dupe(u8, "");
    errdefer gpa.free(full);
    t.* = .{
        .gpa = gpa,
        .path = owned,
        .full = full,
        .name = baseName(owned),
        .label = labelOf(owned),
        .doc = try .init(gpa, bytes),
        .ed = undefined,
        .identity = identity,
    };
    t.ed = .init(gpa, &t.doc, shared);
}

pub fn deinit(t: *Tab) void {
    t.ed.deinit();
    t.doc.deinit();
    t.gpa.free(t.path);
    t.gpa.free(t.full);
    t.* = undefined;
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
