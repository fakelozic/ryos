//! The folders the user has pinned: they stand at the side here, in the app menu of RyOS, and in the windows for opening
//! and saving of other apps. All of them keep one list, gtk-3.0/bookmarks in the config folder: an address and maybe a
//! name in each line. What we can't show, a server's folder say, stays in the file as it is.

const std = @import("std");
const zui = @import("zui");
const apps = @import("apps.zig");

const sys = zui.os.sys;
const private_file = zui.os.private_file;

pub const Pin = struct { path: [:0]const u8, name: []const u8 };

pub const Pinned = struct {
    gpa: std.mem.Allocator,
    place: ?sys.Path,
    /// The lines of the file. `pin` is null for one that is no folder of this computer.
    lines: std.ArrayList(Line) = .empty,
    arena: std.heap.ArenaAllocator,
    /// Which version of the file `lines` is.
    seen: sys.Version = .unknown,

    const Line = struct { text: []const u8, pin: ?Pin };

    pub fn init(gpa: std.mem.Allocator, env: sys.Environ) Pinned {
        const folder = sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "gtk-3.0") catch null;
        var s: Pinned = .{ .gpa = gpa, .arena = .init(gpa), .place = if (folder) |f| sys.Path.join(&.{ f.slice(), "bookmarks" }) catch null else null };
        _ = s.reload();
        return s;
    }

    pub fn deinit(s: *Pinned) void {
        s.arena.deinit();
    }

    fn clear(s: *Pinned) void {
        s.lines = .empty;
        _ = s.arena.reset(.retain_capacity);
    }

    pub fn has(s: *const Pinned, path: []const u8) bool {
        return s.find(path) != null;
    }

    fn find(s: *const Pinned, path: []const u8) ?usize {
        for (s.lines.items, 0..) |l, i| if (l.pin) |p| if (std.mem.eql(u8, p.path, path)) return i;
        return null;
    }

    pub fn set(s: *Pinned, path: []const u8, on: bool) void {
        _ = s.reload();
        if (s.find(path)) |i| {
            if (on) return;
            _ = s.lines.orderedRemove(i);
        } else {
            if (!on) return;
            const a = s.arena.allocator();
            s.add(apps.uri(a, path) catch return) catch return;
        }
        s.save();
    }

    /// Pins the folder at `path`, or moves it, so that it stands before the one at `next`, or last.
    pub fn put(s: *Pinned, path: []const u8, next: ?[]const u8) void {
        _ = s.reload();
        if (next) |n| if (std.mem.eql(u8, n, path)) return;
        const a = s.arena.allocator();
        if (s.find(path)) |i| s.lines.append(a, s.lines.orderedRemove(i)) catch return else {
            const n = s.lines.items.len;
            s.add(apps.uri(a, path) catch return) catch return;
            if (s.lines.items.len == n) return;
        }
        if (next) |n| if (s.find(n)) |i| {
            const last = s.lines.pop().?;
            s.lines.insertAssumeCapacity(i, last);
        };
        s.save();
    }

    fn add(s: *Pinned, text: []const u8) !void {
        const a = s.arena.allocator();
        const end = std.mem.findScalar(u8, text, ' ') orelse text.len;
        const path = try apps.fromUri(a, text[0..end]);
        const pin: ?Pin = if (path) |long| blk: {
            const p = if (long.len > 1 and long[long.len - 1] == '/') try a.dupeSentinel(u8, std.mem.trimEnd(u8, long, "/"), 0) else long;
            if (p.len == 0) break :blk null;
            // Twice is once: the other line would bring it back when it is unpinned.
            if (s.has(p)) return;
            const name = std.mem.trim(u8, text[end..], " \t\r");
            break :blk .{ .path = p, .name = if (name.len > 0 and std.unicode.utf8ValidateSlice(name)) name else std.fs.path.basenamePosix(p) };
        } else null;
        try s.lines.append(a, .{ .text = text, .pin = pin });
    }

    /// Files moved or renamed something: a folder that is pinned stays pinned, and keeps its place.
    pub fn moved(s: *Pinned, from: []const u8, to: []const u8) void {
        if (std.mem.eql(u8, from, to)) return;
        _ = s.reload();
        const a = s.arena.allocator();
        var changed = false;
        var i: usize = 0;
        while (i < s.lines.items.len) : (i += 1) {
            const l = &s.lines.items[i];
            const p = l.pin orelse continue;
            const inside = std.mem.cutPrefix(u8, p.path, from) orelse continue;
            if (inside.len > 0 and inside[0] != '/') continue;
            const new = std.mem.concatWithSentinel(a, u8, &.{ to, inside }, 0) catch return;
            const own = !std.mem.eql(u8, p.name, std.fs.path.basenamePosix(p.path));
            const address = apps.uri(a, new) catch return;
            const text = if (own) a.print("{s} {s}", .{ address, p.name }) catch return else address;
            const twin = s.find(new);
            l.* = .{ .text = text, .pin = .{ .path = new, .name = if (own) p.name else std.fs.path.basenamePosix(new) } };
            changed = true;
            // What was there before is gone now.
            if (twin) |t| if (t != i) {
                _ = s.lines.orderedRemove(t);
                if (t < i) i -= 1;
            };
        }
        if (changed) s.save();
    }

    /// In their order; may name missing folders.
    pub fn all(s: *const Pinned, a: std.mem.Allocator) ![]const Pin {
        var out: std.ArrayList(Pin) = .empty;
        for (s.lines.items) |l| if (l.pin) |p| try out.append(a, .{ .path = try a.dupeSentinel(u8, p.path, 0), .name = try a.dupe(u8, p.name) });
        return out.items;
    }

    /// Reads the list again if somebody else has changed it. True if so.
    pub fn reload(s: *Pinned) bool {
        const place = s.place orelse return false;
        if (s.seen.same(sys.versionAt(place.z()))) return false;
        const text = private_file.readAlloc(s.gpa, place.z(), 1 << 20, &s.seen) catch |err| {
            // No list any more: nothing is pinned. One that can't be read is no reason to forget them.
            if (err != error.NotFound) return false;
            const some = s.lines.items.len > 0;
            s.clear();
            return some;
        };
        defer s.gpa.free(text);
        s.clear();
        const mine = s.arena.allocator().dupe(u8, text) catch return true;
        var lines = std.mem.tokenizeScalar(u8, mine, '\n');
        while (lines.next()) |line| s.add(line) catch return true;
        return true;
    }

    fn save(s: *Pinned) void {
        const place = s.place orelse return;
        // Never over something that couldn't be read.
        if (s.seen == .unknown) return;
        var out: std.Io.Writer.Allocating = .init(s.gpa);
        defer out.deinit();
        for (s.lines.items) |l| out.writer.print("{s}\n", .{l.text}) catch return;
        sys.makePath(place.parent().?, 0o700) catch {};
        private_file.replaceSeen(place.slice(), out.written(), &s.seen) catch {};
    }
};

const testing = std.testing;
const data_tests = @import("data_tests.zig");

fn shows(s: *const Pinned, want: []const []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const have = try s.all(arena.allocator());
    try testing.expectEqual(want.len, have.len);
    for (want, have) |w, p| try testing.expectEqualStrings(w, p.path);
}

test "pinned: other apps' list, and what we can't show stays in it" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    const path = try home.file(".config/gtk-3.0/bookmarks", "file:///a/Music\nsftp://server/x Far away\nfile:///a/B%20C My own name\nfile:///a/Music\nrubbish\n", 1);
    var s: Pinned = .init(testing.allocator, home.env);
    defer s.deinit();
    try shows(&s, &.{ "/a/Music", "/a/B C" });
    try testing.expectEqualStrings("My own name", s.lines.items[2].pin.?.name);
    s.set("/a/ü d", true);
    s.set("/a/Music", false);
    s.moved("/a", "/b");
    try shows(&s, &.{ "/b/B C", "/b/ü d" });
    var buf: [400]u8 = undefined;
    try testing.expectEqualStrings("sftp://server/x Far away\nfile:///b/B%20C My own name\nrubbish\nfile:///b/%C3%BC%20d\n", try private_file.read(path, &buf));
}

test "pinned: put between two others, and what isn't ours stays where it was" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    const path = try home.file(".config/gtk-3.0/bookmarks", "file:///a\nsftp://x\nfile:///b B's\n", 1);
    var s: Pinned = .init(testing.allocator, home.env);
    defer s.deinit();
    s.put("/c", "/b");
    try shows(&s, &.{ "/a", "/c", "/b" });
    s.put("/b", "/a");
    s.put("/a", null);
    s.put("/c", "/c");
    s.put("/d", "/not there");
    var buf: [400]u8 = undefined;
    try testing.expectEqualStrings("file:///b B's\nsftp://x\nfile:///c\nfile:///a\nfile:///d\n", try private_file.read(path, &buf));
}

test "pinned: kept whatever the names, and two windows don't undo each other" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    var s: Pinned = .init(testing.allocator, home.env);
    defer s.deinit();
    const odd = [_][]const u8{ "/a b/100% #1", "/line\nbreak\r", "/ü", "/ x" };
    for (odd) |p| {
        s.set(p, true);
        s.set(p, true);
    }
    try shows(&s, &odd);
    var other: Pinned = .init(testing.allocator, home.env);
    defer other.deinit();
    try shows(&other, &odd);
    other.set("/other", true);
    s.set("/ü", false);
    try shows(&s, &.{ odd[0], odd[1], odd[3], "/other" });
    try testing.expect(other.reload() and !other.reload());
    try shows(&other, &.{ odd[0], odd[1], odd[3], "/other" });
    // Onto the place of another: one is left.
    s.moved("/other", "/ x");
    try shows(&s, &.{ odd[0], odd[1], "/ x" });
}
