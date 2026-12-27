//! Hangs a window on one of another app: the window for choosing a file belongs to the browser that asked for it, stays in
//! front of it and goes with it (`xdg_foreign_unstable_v2`). The app names its window with a word, "wayland:WORD".

const std = @import("std");
const zui = @import("zui");
const p = @import("foreign");

const surface = zui.surface;

/// The word in what the app said of its window. Null: it has none, or is one of X11's, which we can't hang on.
fn word(said: []const u8, buf: *[256]u8) ?[:0]const u8 {
    const w = std.mem.cutPrefix(u8, said, "wayland:") orelse return null;
    if (w.len == 0 or std.mem.findScalar(u8, w, 0) != null) return null;
    return std.fmt.bufPrintSentinel(buf, "{s}", .{w}, 0) catch null;
}

/// It lasts as long as the connection. Without the desktop's help, or once that window is gone, `w` stands alone.
pub fn hang(d: *surface.Display, w: *const surface.Toplevel, said: []const u8) !void {
    var buf: [256]u8 = undefined;
    const it = word(said, &buf) orelse return;
    const importer = try d.bindRange(p.zxdg_importer_v2, 1, 1) orelse return;
    const theirs = try p.zxdg_importer_v2.import_toplevel(&d.conn, importer, it);
    try p.zxdg_imported_v2.set_parent_of(&d.conn, theirs, w.surface.id);
}

test "only a window of Wayland has a word" {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("ab12", word("wayland:ab12", &buf).?);
    for ([_][]const u8{ "", "x11:4a00007", "wayland:", "wayland:a\x00b", "wayland:" ++ @as([257]u8, @splat('x')) }) |s| try std.testing.expectEqual(null, word(s, &buf));
}
