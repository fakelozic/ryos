//! Files and folders the user has starred: Buzz's own list, ~/.local/share/buzz/starred, one path a
//! line, the oldest first. In a path, %, line breaks and the like are written %0A.

const std = @import("std");
const zui = @import("zui");
const trash = @import("shared").trash;

const sys = zui.os.sys;
const private_file = zui.os.private_file;

pub const Starred = struct {
    gpa: std.mem.Allocator,
    place: ?sys.Path,
    list: std.ArrayList([:0]const u8) = .empty,
    /// Which version of the file `list` is.
    seen: sys.Version = .unknown,

    pub fn init(gpa: std.mem.Allocator, env: sys.Environ) Starred {
        const folder = sys.appFolder(env, "XDG_DATA_HOME", ".local/share", "buzz") catch null;
        var s: Starred = .{ .gpa = gpa, .place = if (folder) |f| sys.Path.join(&.{ f.slice(), "starred" }) catch null else null };
        s.reload();
        return s;
    }

    pub fn deinit(s: *Starred) void {
        s.clear();
        s.list.deinit(s.gpa);
    }

    fn clear(s: *Starred) void {
        for (s.list.items) |p| s.gpa.free(p);
        s.list.clearRetainingCapacity();
    }

    pub fn has(s: *const Starred, path: []const u8) bool {
        return s.find(path) != null;
    }

    fn find(s: *const Starred, path: []const u8) ?usize {
        for (s.list.items, 0..) |p, i| if (std.mem.eql(u8, p, path)) return i;
        return null;
    }

    pub fn set(s: *Starred, path: []const u8, on: bool) void {
        s.reload();
        if (s.find(path)) |i| {
            if (on) return;
            s.gpa.free(s.list.orderedRemove(i));
        } else {
            if (!on) return;
            s.add(path) catch return;
        }
        s.save();
    }

    fn add(s: *Starred, path: []const u8) !void {
        const mine = try s.gpa.dupeSentinel(u8, path, 0);
        errdefer s.gpa.free(mine);
        try s.list.append(s.gpa, mine);
    }

    /// Buzz moved or renamed something: what it is and what is in it stay starred.
    pub fn moved(s: *Starred, from: []const u8, to: []const u8) void {
        if (std.mem.eql(u8, from, to)) return;
        s.reload();
        var changed = false;
        var i: usize = 0;
        while (i < s.list.items.len) {
            const old = s.list.items[i];
            const inside = std.mem.cutPrefix(u8, old, from) orelse {
                i += 1;
                continue;
            };
            if (inside.len > 0 and inside[0] != '/') {
                i += 1;
                continue;
            }
            const new = std.mem.concatWithSentinel(s.gpa, u8, &.{ to, inside }, 0) catch return;
            changed = true;
            // What was there before and had a star too is gone now.
            if (s.find(new)) |twin| {
                s.gpa.free(new);
                s.gpa.free(s.list.orderedRemove(i));
                if (twin > i) i = 0;
                continue;
            }
            s.gpa.free(old);
            s.list.items[i] = new;
            i += 1;
        }
        if (changed) s.save();
    }

    /// Oldest first; may name missing files.
    pub fn paths(s: *const Starred) []const [:0]const u8 {
        return s.list.items;
    }

    /// Reads the list again if another window has changed it.
    pub fn reload(s: *Starred) void {
        const place = s.place orelse return;
        if (s.seen.same(sys.versionAt(place.z()))) return;
        const text = private_file.readAlloc(s.gpa, place.z(), 16 << 20, &s.seen) catch |err| {
            // No list any more: no stars. One that can't be read is no reason to forget them.
            if (err == error.NotFound) s.clear();
            return;
        };
        defer s.gpa.free(text);
        s.clear();
        var lines = std.mem.tokenizeScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const path = trash.unescape(s.gpa, line) catch return;
            defer s.gpa.free(path);
            if (path[0] != '/' or std.mem.findScalar(u8, path, 0) != null or s.has(path)) continue;
            s.add(path) catch return;
        }
    }

    fn save(s: *Starred) void {
        const place = s.place orelse return;
        var out: std.Io.Writer.Allocating = .init(s.gpa);
        defer out.deinit();
        for (s.list.items) |path| {
            for (path) |c| (if (c < 0x20 or c == '%' or c == 0x7f) out.writer.print("%{X:0>2}", .{c}) else out.writer.writeByte(c)) catch return;
            out.writer.writeByte('\n') catch return;
        }
        sys.makePath(place.parent().?, 0o700) catch {};
        private_file.replaceSeen(place.slice(), out.written(), &s.seen) catch {};
    }

    /// Where the list is, to watch it.
    pub fn file(s: *const Starred) ?sys.Path {
        return s.place;
    }
};

const testing = std.testing;
const data_tests = @import("data_tests.zig");

fn shows(s: *const Starred, want: []const []const u8) !void {
    try testing.expectEqual(want.len, s.paths().len);
    for (want, s.paths()) |w, p| try testing.expectEqualStrings(w, p);
}

test "starred: kept, in order, whatever the names" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    var s: Starred = .init(testing.allocator, home.env);
    defer s.deinit();
    try testing.expectEqualStrings(try home.at(".local/share/buzz/starred"), s.file().?.slice());
    const odd = [_][]const u8{ "/a b/100%25 #1", "/line\nbreak\r", "/\xff\xfe", "/ü", "/ " };
    for (odd) |p| {
        try testing.expect(!s.has(p));
        s.set(p, true);
        s.set(p, true);
        try testing.expect(s.has(p));
    }
    try shows(&s, &odd);
    var other: Starred = .init(testing.allocator, home.env);
    defer other.deinit();
    try shows(&other, &odd);
    // Two windows change it in turn: neither loses what the other did.
    other.set("/from the other", true);
    s.set("/ü", false);
    s.set("/not there", false);
    try shows(&s, &.{ odd[0], odd[1], odd[2], odd[4], "/from the other" });
    other.reload();
    try shows(&other, s.paths());
    try testing.expectEqual(0o600, (try sys.stat(s.file().?.z(), true)).mode & 0o777);
}

test "starred: what is moved stays starred" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    var s: Starred = .init(testing.allocator, home.env);
    defer s.deinit();
    for ([_][]const u8{ "/d", "/d/x", "/d/sub/y", "/dd", "/e/x", "/z" }) |p| s.set(p, true);
    s.moved("/d", "/e");
    try shows(&s, &.{ "/e", "/e/sub/y", "/dd", "/e/x", "/z" });
    s.moved("/z", "/e/sub/y");
    s.moved("/nothing", "/else");
    s.moved("/dd", "/dd");
    // Into a folder of its own name.
    s.moved("/dd", "/dd/dd");
    try shows(&s, &.{ "/e", "/e/sub/y", "/dd/dd", "/e/x" });
    var other: Starred = .init(testing.allocator, home.env);
    defer other.deinit();
    try shows(&other, s.paths());
}

test "starred: damaged, gone, and nowhere to keep it" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    const path = try home.file(".local/share/buzz/starred", "/a\n\nrelative\n/a\n/nul%00\n/b%zz%\n%2Fc\n/last", 1);
    var s: Starred = .init(testing.allocator, home.env);
    defer s.deinit();
    try shows(&s, &.{ "/a", "/b%zz%", "/c", "/last" });
    try sys.unlink(path);
    s.reload();
    try shows(&s, &.{});
    // The folder can't be written to: it counts for this window at least.
    const folder = try home.at(".local/share/buzz");
    _ = try sys.check(std.os.linux.fchmodat(std.os.linux.AT.FDCWD, folder, 0o500));
    defer _ = std.os.linux.fchmodat(std.os.linux.AT.FDCWD, folder, 0o700);
    s.set("/x", true);
    try testing.expect(s.has("/x"));
    var none: Starred = .init(testing.allocator, .empty);
    defer none.deinit();
    none.set("/x", true);
    try testing.expect(none.has("/x") and none.file() == null);
}
