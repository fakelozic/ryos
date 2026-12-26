//! What kind of file a name says it is, from the system's shared-mime-info lists, and the names
//! its icon may have.

const std = @import("std");
const trash = @import("shared").trash;

const Map = std.StringHashMapUnmanaged([]const u8);

pub const Types = struct {
    arena: std.heap.ArenaAllocator,
    /// ".tar.gz" to its type; in small letters.
    endings: Map = .empty,
    /// Endings whose case matters (".C" is C++).
    exact: Map = .empty,
    /// Whole names: "makefile".
    names: Map = .empty,
    icons: Map = .empty,
    /// "text/x-csrc text/plain", one line each.
    parents: []const u8 = "",
    aliases: []const u8 = "",

    /// `data` are the folders programs keep shared data in (/usr/share), the first one counting most.
    pub fn load(gpa: std.mem.Allocator, data: []const []const u8) Types {
        var t: Types = .{ .arena = .init(gpa) };
        const a = t.arena.allocator();
        for (data) |dir| {
            if (read(a, dir, "globs2")) |text| t.globs(a, text) catch {};
            if (read(a, dir, "generic-icons")) |text| {
                var lines = std.mem.tokenizeScalar(u8, text, '\n');
                while (lines.next()) |line| if (std.mem.cutScalar(u8, line, ':')) |kv| {
                    const e = t.icons.getOrPut(a, kv[0]) catch break;
                    if (!e.found_existing) e.value_ptr.* = kv[1];
                };
            }
            if (t.parents.len == 0) t.parents = read(a, dir, "subclasses") orelse "";
            if (t.aliases.len == 0) t.aliases = read(a, dir, "aliases") orelse "";
        }
        return t;
    }

    fn read(a: std.mem.Allocator, dir: []const u8, name: []const u8) ?[]const u8 {
        const path = a.printSentinel("{s}/mime/{s}", .{ dir, name }, 0) catch return null;
        return trash.readWhole(a, path);
    }

    pub fn deinit(t: *Types) void {
        t.arena.deinit();
    }

    /// Lines of "50:text/x-python:*.py", heaviest first.
    fn globs(t: *Types, a: std.mem.Allocator, text: []const u8) !void {
        var lines = std.mem.tokenizeScalar(u8, text, '\n');
        while (lines.next()) |line| {
            if (line[0] == '#') continue;
            var parts = std.mem.splitScalar(u8, line, ':');
            _ = parts.next();
            const kind = parts.next() orelse continue;
            const glob = parts.next() orelse continue;
            const exact = if (parts.next()) |f| std.mem.eql(u8, f, "cs") else false;
            const ending = glob.len > 1 and glob[0] == '*';
            const rest = if (ending) glob[1..] else glob;
            if (std.mem.findAny(u8, rest, "*?[") != null) continue;
            const map = if (!ending) &t.names else if (exact) &t.exact else &t.endings;
            const key = if (exact) rest else try std.ascii.allocLowerString(a, rest);
            const e = try map.getOrPut(a, key);
            if (!e.found_existing) e.value_ptr.* = kind;
        }
    }

    /// What `name` says it is.
    pub fn of(t: *const Types, name: []const u8) ?[]const u8 {
        var buf: [256]u8 = undefined;
        if (name.len > buf.len or name.len == 0) return null;
        const low = std.ascii.lowerString(&buf, name);
        if (t.names.get(low)) |k| return k;
        // The longest ending wins: .tar.gz before .gz.
        var i: usize = 1;
        while (i < name.len) : (i += 1) {
            if (name[i] != '.') continue;
            if (t.exact.get(name[i..])) |k| return k;
            if (t.endings.get(low[i..])) |k| return k;
        }
        if (name[name.len - 1] == '~') return t.endings.get("~");
        return null;
    }

    /// The type `kind` is a sort of, or null: text/x-python is text/x-executable and text/plain.
    pub fn parent(t: *const Types, kind: []const u8, nth: usize) ?[]const u8 {
        var left = nth;
        var lines = std.mem.tokenizeScalar(u8, t.parents, '\n');
        while (lines.next()) |line| if (std.mem.cutScalar(u8, line, ' ')) |kv| if (std.mem.eql(u8, kv[0], kind)) {
            if (left == 0) return kv[1];
            left -= 1;
        };
        // All text is text, whatever else it is.
        if (left == 0 and std.mem.startsWith(u8, kind, "text/") and !std.mem.eql(u8, kind, "text/plain") and nth == 0) return "text/plain";
        return null;
    }

    /// `kind` by its proper name: image/jpg is image/jpeg.
    pub fn proper(t: *const Types, kind: []const u8) []const u8 {
        var lines = std.mem.tokenizeScalar(u8, t.aliases, '\n');
        while (lines.next()) |line| if (std.mem.cutScalar(u8, line, ' ')) |kv| if (std.mem.eql(u8, kv[0], kind)) return kv[1];
        return kind;
    }

    /// The names its icon may go by, the closest first.
    pub fn iconNames(t: *const Types, kind: []const u8, buf: *[256]u8) [4][]const u8 {
        var out: [4][]const u8 = .{ "text-x-generic", "", "", "" };
        if (kind.len > 200) return out;
        const own = buf[0..kind.len];
        @memcpy(own, kind);
        std.mem.replaceScalar(u8, own, '/', '-');
        const media = std.mem.sliceTo(kind, '/');
        const wide = std.fmt.bufPrint(buf[kind.len..], "{s}-x-generic", .{media}) catch return out;
        out = .{ own, t.icons.get(kind) orelse "", wide, "text-x-generic" };
        return out;
    }
};

test "kinds and icons" {
    var t: Types = .load(std.testing.allocator, &.{"/usr/share"});
    defer t.deinit();
    if (t.endings.count() == 0) return error.SkipZigTest;
    const cases = [_][2][]const u8{
        .{ "a.PNG", "image/png" },               .{ "x.tar.gz", "application/x-compressed-tar" }, .{ "Makefile", "text/x-makefile" },
        .{ "movie.2024.mkv", "video/matroska" }, .{ "notes.txt", "text/plain" },                  .{ "a.py", "text/x-python" },
        .{ "song.flac", "audio/flac" },          .{ "main.C", "text/x-c++src" },                  .{ "main.c", "text/x-csrc" },
        .{ "paper.pdf", "application/pdf" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], t.of(c[0]) orelse "?");
    try std.testing.expectEqual(null, t.of("no ending"));
    try std.testing.expectEqual(null, t.of(".bashrc"));
    try std.testing.expectEqualStrings("text/plain", t.parent("text/x-log", 0).?);
    var buf: [256]u8 = undefined;
    const names = t.iconNames("application/pdf", &buf);
    try std.testing.expectEqualStrings("application-pdf", names[0]);
    try std.testing.expectEqualStrings("x-office-document", names[1]);
}
