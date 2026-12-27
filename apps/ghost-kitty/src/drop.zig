//! Files dropped on the window, as a shell reads them: their paths, with a space after each.

const std = @import("std");

/// Writes the paths of `uris` (one address on each line, "#" begins a remark). What isn't a file here is written
/// as the address it is.
pub fn write(w: *std.Io.Writer, uris: []const u8) std.Io.Writer.Error!void {
    var lines = std.mem.tokenizeAny(u8, uris, "\r\n");
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        try quote(w, pathOf(&buf, line) orelse line);
        try w.writeByte(' ');
    }
}

/// The path of a file's address: "file:///a%20b", also with this computer's name before the path.
fn pathOf(buf: []u8, uri: []const u8) ?[]const u8 {
    const rest = std.mem.cutPrefix(u8, uri, "file:") orelse return null;
    const path = if (std.mem.cutPrefix(u8, rest, "//")) |r| r[std.mem.findScalar(u8, r, '/') orelse return null ..] else rest;
    if (path.len == 0 or path[0] != '/' or path.len > buf.len) return null;
    return std.Uri.percentDecodeBackwards(buf, path);
}

/// `word` as a shell takes it for one word and nothing else, whatever is in it.
fn quote(w: *std.Io.Writer, word: []const u8) std.Io.Writer.Error!void {
    const plain = for (word) |c| {
        if (!std.ascii.isAlphanumeric(c) and c < 0x80 and std.mem.findScalar(u8, "/._-+,:@%", c) == null) break false;
    } else word.len > 0;
    if (plain) return w.writeAll(word);
    try w.writeByte('\'');
    for (word) |c| if (c == '\'') try w.writeAll("'\\''") else try w.writeByte(c);
    try w.writeByte('\'');
}

test "dropped files are written so that a shell reads each as one word" {
    const cases = [_][2][]const u8{
        .{ "file:///home/me/a.txt\r\n", "/home/me/a.txt " },
        .{ "# a remark\nfile:///a%20b\nfile://pc/c\n", "'/a b' /c " },
        .{ "file:/it's%24(rm)", "'/it'\\''s$(rm)' " },
        .{ "file:///gr%C3%BC%C3%9Fe/%E0%A4%85", "/gr\u{fc}\u{df}e/\u{905} " },
        .{ "https://ziglang.org/?a=1&b=2", "'https://ziglang.org/?a=1&b=2' " },
        .{ "file://", "file:// " },
        .{ "file:///100%25%2", "/100%%2 " },
        .{ "\r\n\r\n", "" },
    };
    for (cases) |c| {
        var buf: [256]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        try write(&w, c[0]);
        try std.testing.expectEqualStrings(c[1], w.buffered());
    }
}
