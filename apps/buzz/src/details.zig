//! Words for the preview column: what kind of file it is, how a text begins, how full a disk is.

const std = @import("std");
const zui = @import("zui");
const far = @import("away.zig").far;
const recent = @import("recent.zig");
const trash = @import("shared").trash;

const sys = zui.os.sys;
const linux = std.os.linux;

/// The folders programs keep shared data in, the first one counting most. `main` sets the user's own.
pub var data: []const []const u8 = &.{ "/usr/local/share", "/usr/share" };

/// The last kind asked for: it is asked for in every frame. For the window's thread only.
var last: struct { mime: [128]u8 = undefined, mime_len: usize = 0, words: [128]u8 = undefined, words_len: usize = 0 } = .{};

/// "PNG image", "Folder", "PDF document": from shared-mime-info, else a short built-in list, else "File".
pub fn kind(buf: []u8, mime: ?[]const u8, folder: bool) []const u8 {
    if (folder) return cut(buf, "Folder");
    const m = mime orelse return cut(buf, "File");
    if (m.len == 0 or m.len > last.mime.len) return cut(buf, usual(m));
    if (!std.mem.eql(u8, m, last.mime[0..last.mime_len])) {
        const words = described(&last.words, m) orelse cut(&last.words, usual(m));
        last.words_len = words.len;
        @memcpy(last.mime[0..m.len], m);
        last.mime_len = m.len;
    }
    return cut(buf, last.words[0..last.words_len]);
}

/// As much of `words` as `buf` holds, in whole letters.
fn cut(buf: []u8, words: []const u8) []const u8 {
    var n = @min(buf.len, words.len);
    while (n > 0 and n < words.len and words[n] & 0xc0 == 0x80) n -= 1;
    @memcpy(buf[0..n], words[0..n]);
    return buf[0..n];
}

fn usual(mime: []const u8) []const u8 {
    const list = [_][2][]const u8{ .{ "application/pdf", "PDF document" }, .{ "application/zip", "Zip archive" }, .{ "image/", "Image" }, .{ "video/", "Video" }, .{ "audio/", "Sound" }, .{ "text/", "Text" }, .{ "font/", "Font" } };
    for (list) |l| if (std.mem.startsWith(u8, mime, l[0])) return l[1];
    return "File";
}

/// The comment in TYPE/SUB.xml, in English, its first letter a capital.
fn described(buf: []u8, mime: []const u8) ?[]const u8 {
    if (std.mem.findScalar(u8, mime, '/') == null or mime[0] == '/' or std.mem.find(u8, mime, "..") != null) return null;
    for (data) |dir| {
        var path_buf: [4096]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&path_buf, "{s}/mime/{s}.xml", .{ dir, mime }, 0) catch continue;
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const text = zui.os.private_file.readAlloc(arena.allocator(), path, 1 << 20, null) catch continue;
        // The ones in other languages say so inside the tag.
        const words = std.mem.sliceTo((std.mem.cut(u8, text, "<comment>") orelse continue)[1], '<');
        const clean = std.mem.trim(u8, recent.plain(arena.allocator(), words) catch continue, " \t\r\n");
        if (clean.len == 0 or !std.unicode.utf8ValidateSlice(clean)) continue;
        const out = cut(buf, clean);
        buf[0] = std.ascii.toUpper(buf[0]);
        return out;
    }
    return null;
}

/// The start of a text file as valid UTF-8, or null when it isn't text. Reads at most `buf.len` bytes.
pub fn opening(path: [:0]const u8, buf: []u8) ?[]const u8 {
    if (far(path)) return null;
    // Opening a device could do more than open it.
    if ((sys.stat(path, true) catch return null).kind != .file) return null;
    const fd = sys.open(path, .{ .NONBLOCK = true, .NOCTTY = true }, 0) catch return null;
    defer sys.close(fd);
    var n: usize = 0;
    while (n < buf.len) {
        const got = sys.read(fd, buf[n..]) catch return null;
        if (got == 0) break;
        n += got;
    }
    return textOf(buf[0..n], n == buf.len);
}

/// `bytes` if they are text. `more`: they may end in the middle of a letter.
fn textOf(bytes: []const u8, more: bool) ?[]const u8 {
    var s = std.mem.cutPrefix(u8, bytes, "\u{feff}") orelse bytes;
    if (more) for (1..@as(usize, @min(s.len, 3)) + 1) |back| {
        const c = s[s.len - back];
        if (c & 0xc0 == 0x80) continue;
        if ((std.unicode.utf8ByteSequenceLength(c) catch return null) > back) s = s[0 .. s.len - back];
        break;
    };
    for (s) |c| if (c < 0x20 and std.mem.findScalar(u8, "\t\n\r\x0c\x1b", c) == null) return null;
    return if (std.unicode.utf8ValidateSlice(s)) s else null;
}

pub const Space = struct { free: u64, total: u64 };

/// What is free for the user on the disk that `path` is on, and what there is in all.
pub fn space(path: [:0]const u8) ?Space {
    return if (far(path)) null else spaceOf(path);
}
/// The same of a place that may take its time, for a thread that has it.
pub fn spaceOf(path: [:0]const u8) ?Space {
    // struct statfs on 64-bit Linux.
    const Info = extern struct { type: i64, block: i64, blocks: u64, free: u64, available: u64, files: u64, files_free: u64, id: [2]i32, name: i64, fragment: i64, flags: i64, spare: [4]i64 };
    comptime std.debug.assert(@sizeOf(Info) == 120);
    var i: Info = undefined;
    _ = sys.check(linux.syscall2(.statfs, @intFromPtr(path.ptr), @intFromPtr(&i))) catch return null;
    const unit: u64 = @intCast(if (i.fragment > 0) i.fragment else i.block);
    if (i.blocks == 0) return null;
    return .{ .free = i.available *| unit, .total = i.blocks *| unit };
}

const testing = std.testing;
const data_tests = @import("data_tests.zig");

test "details: kinds" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    const was = data;
    defer data = was;
    defer last = .{};
    var buf: [64]u8 = undefined;
    _ = try home.file("one/mime/image/png.xml", "<mime-type><comment xml:lang=\"de\">PNG-Bild</comment>\n<comment>PNG image</comment></mime-type>", 1);
    _ = try home.file("two/mime/image/png.xml", "<comment>another</comment>", 1);
    _ = try home.file("two/mime/text/x-a+b.xml", "<comment>\n a &amp; b &lt;c&gt; </comment>", 1);
    _ = try home.file("two/mime/text/x-odd.xml", "<comment>übung</comment>", 1);
    _ = try home.file("two/mime/image/bad.xml", "<comment>\xff</comment>", 1);
    _ = try home.file("two/mime/image/cut.xml", "<comment", 1);
    data = &.{ try home.at("none"), try home.at("one"), try home.at("two") };
    const cases = [_][2][]const u8{
        .{ "image/png", "PNG image" },        .{ "text/x-a+b", "A & b <c>" },
        .{ "text/x-odd", "übung" },
        .{ "image/bad", "Image" },            .{ "image/cut", "Image" },
        .{ "video/none", "Video" },           .{ "application/pdf", "PDF document" },
        .{ "../two/mime/image/png", "File" }, .{ "", "File" },
        .{ "nonsense", "File" },
    };
    for (0..2) |_| for (cases) |c| try testing.expectEqualStrings(c[1], kind(&buf, c[0], false));
    try testing.expectEqualStrings("Folder", kind(&buf, "inode/directory", true));
    try testing.expectEqualStrings("File", kind(&buf, null, false));
    try testing.expectEqualStrings("File", kind(&buf, &@as([5000]u8, @splat('a')), false));
    try testing.expectEqualStrings("PNG", kind(buf[0..3], "image/png", false));
    try testing.expectEqualStrings("", kind(buf[0..1], "text/x-odd", false));
}

test "details: how a text begins" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    var buf: [16]u8 = undefined;
    const cases = [_]struct { []const u8, ?[]const u8 }{
        .{ "short", "short" },
        .{ "", "" },
        .{ "\u{feff}marked\r\n\tx", "marked\r\n\tx" },
        .{ "0123456789abcdefghij", "0123456789abcdef" },
        .{ "0123456789abcdeü", "0123456789abcde" },
        .{ "0123456789abcd€x", "0123456789abcd" },
        .{ "0123456789abc€", "0123456789abc€" },
        .{ "0123456789abc😀", "0123456789abc" },
        .{ "0123456789abcde\xff", null },
        .{ "nul\x00", null },
        .{ "latin\xfc", null },
        // Cut off in the file itself: not by us.
        .{ "x\xc3", null },
        .{ "\x7fELF\x02\x01", null },
    };
    for (cases) |c| {
        const got = opening(try home.file("t", c[0], 1), &buf);
        if (c[1]) |want| try testing.expectEqualStrings(want, got orelse return error.TestUnexpectedResult) else try testing.expectEqual(null, got);
    }
    try testing.expectEqual(null, opening(home.path, &buf));
    try testing.expectEqual(null, opening(try home.at("gone"), &buf));
    const pipe = try home.at("pipe");
    _ = try sys.check(linux.mknodat(linux.AT.FDCWD, pipe, linux.S.IFIFO | 0o600, 0));
    try testing.expectEqual(null, opening(pipe, &buf));
}

test "details: room on a disk" {
    const s = space("/").?;
    try testing.expect(s.total > 1 << 20 and s.free <= s.total);
    try testing.expectEqual(null, space("/proc"));
    try testing.expectEqual(null, space("/nonexistent"));
}
