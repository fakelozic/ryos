//! What is in a folder, or in the trash, ready to show: read, sorted, sifted.

const std = @import("std");
const fs = @import("fs.zig");
const trash_mod = @import("trash.zig");
const Types = @import("types.zig").Types;

const linux = std.os.linux;
const cwd = linux.AT.FDCWD;

/// The path that stands for the trash.
pub const trash_path = "trash:";

pub const Item = struct {
    /// Its real name, and that name as it can be written on screen.
    name: [:0]const u8,
    shown: []const u8,
    folder: bool,
    link: bool,
    /// May be run.
    runs: bool,
    size: u64,
    /// Seconds since 1970; in the trash, when it was thrown away (local time).
    when: i64,
    kind: ?[]const u8,
    picked: bool = false,
    /// In the trash: which one, and where it was.
    ref: ?trash_mod.Ref = null,
    from: [:0]const u8 = "",
};

pub const Sort = enum { name, newest, largest };

pub const Listing = struct {
    arena: std.heap.ArenaAllocator,
    path: []const u8,
    items: []Item = &.{},
    err: ?fs.Error = null,

    pub fn deinit(l: *Listing) void {
        l.arena.deinit();
    }
    pub fn isTrash(l: *const Listing) bool {
        return std.mem.eql(u8, l.path, trash_path);
    }
};

/// A name that is not proper UTF-8 gets � where it isn't; line breaks become spaces.
fn showable(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    const clean = for (name) |c| {
        if (c < 0x20 or c == 0x7f) break false;
    } else std.unicode.utf8ValidateSlice(name);
    if (clean) return name;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < name.len) {
        const n = std.unicode.utf8ByteSequenceLength(name[i]) catch 0;
        if (n == 0 or i + n > name.len or !std.unicode.utf8ValidateSlice(name[i..][0..n])) {
            try out.appendSlice(a, "\u{fffd}");
            i += 1;
        } else {
            if (n == 1 and (name[i] < 0x20 or name[i] == 0x7f)) try out.append(a, ' ') else try out.appendSlice(a, name[i..][0..n]);
            i += n;
        }
    }
    return out.items;
}

pub fn read(gpa: std.mem.Allocator, path: []const u8, types: *const Types, trash: *const trash_mod.Trash) !Listing {
    var l: Listing = .{ .arena = .init(gpa), .path = "" };
    errdefer l.arena.deinit();
    const a = l.arena.allocator();
    l.path = try a.dupe(u8, path);
    var items: std.ArrayList(Item) = .empty;
    if (l.isTrash()) {
        const all = try trash.list();
        defer {
            for (all) |i| i.free(gpa);
            gpa.free(all);
        }
        for (all) |t| {
            const name = try a.dupeSentinel(u8, fs.baseName(t.path), 0);
            try items.append(a, .{
                .name = name,
                .shown = try showable(a, name),
                .folder = t.info.isDir(),
                .link = t.info.is(linux.S.IFLNK),
                .runs = false,
                .size = t.info.size,
                .when = t.when,
                .kind = types.of(name),
                .ref = try t.ref.dupe(a),
                .from = try a.dupeSentinel(u8, t.path, 0),
            });
        }
    } else {
        const z = try a.dupeSentinel(u8, path, 0);
        const fd = fs.openDir(cwd, z, true) catch |err| {
            l.err = err;
            return l;
        };
        defer fs.close(fd);
        var names: fs.Names = .{ .fd = fd };
        while (names.next() catch |err| {
            l.err = err;
            return l;
        }) |e| {
            // Copies under way.
            if (std.mem.startsWith(u8, e.name, ".buzz-") and std.mem.endsWith(u8, e.name, ".part")) continue;
            const own = fs.info(fd, e.name) catch continue;
            const link = own.is(linux.S.IFLNK);
            const i = if (link) fs.infoAt(fd, e.name, 0) catch own else own;
            const name = try a.dupeSentinel(u8, e.name, 0);
            try items.append(a, .{
                .name = name,
                .shown = try showable(a, name),
                .folder = i.isDir(),
                .link = link,
                .runs = i.is(linux.S.IFREG) and i.mode & 0o100 != 0,
                .size = if (i.is(linux.S.IFREG)) i.size else 0,
                .when = i.mtime.sec,
                .kind = types.of(name),
            });
        }
    }
    l.items = items.items;
    return l;
}

/// Letters by their small form, so that ö and Ö are one (Latin, Greek and Cyrillic).
fn fold(c: u21) u21 {
    return switch (c) {
        'A'...'Z', 0xc0...0xd6, 0xd8...0xde, 0x391...0x3a9, 0x410...0x42f => c + 32,
        0x100...0x12f, 0x14a...0x177 => c | 1,
        0x400...0x40f => c + 80,
        else => c,
    };
}

const Letters = struct {
    s: []const u8,
    i: usize = 0,
    fn next(l: *Letters) ?u21 {
        if (l.i >= l.s.len) return null;
        const n = std.unicode.utf8ByteSequenceLength(l.s[l.i]) catch 1;
        defer l.i += n;
        if (l.i + n > l.s.len) return 0xfffd;
        return fold(std.unicode.utf8Decode(l.s[l.i..][0..n]) catch 0xfffd);
    }
};

/// The way a person would put names in order: "part 2" before "part 10".
pub fn before(a: []const u8, b: []const u8) bool {
    var x: Letters = .{ .s = a };
    var y: Letters = .{ .s = b };
    while (true) {
        if (x.i < a.len and y.i < b.len and std.ascii.isDigit(a[x.i]) and std.ascii.isDigit(b[y.i])) {
            const n = number(a, &x.i);
            const m = number(b, &y.i);
            if (n.len != m.len) return n.len < m.len;
            switch (std.mem.order(u8, n, m)) {
                .eq => continue,
                else => |o| return o == .lt,
            }
        }
        const c = x.next() orelse return if (y.i < b.len) true else std.mem.lessThan(u8, a, b);
        const d = y.next() orelse return false;
        if (c != d) return c < d;
    }
}

fn number(s: []const u8, i: *usize) []const u8 {
    var from = i.*;
    while (i.* < s.len and std.ascii.isDigit(s[i.*])) i.* += 1;
    while (from + 1 < i.* and s[from] == '0') from += 1;
    return s[from..i.*];
}

/// Whether every word of `find` is somewhere in `name`.
pub fn fits(name: []const u8, find: []const u8) bool {
    var words = std.mem.tokenizeScalar(u8, find, ' ');
    while (words.next()) |w| if (at(name, w) == null) return false;
    return true;
}

fn at(name: []const u8, word: []const u8) ?usize {
    var start: Letters = .{ .s = name };
    while (true) {
        const here = start.i;
        var x: Letters = .{ .s = name, .i = here };
        var y: Letters = .{ .s = word };
        while (y.next()) |c| {
            if ((x.next() orelse return null) != c) break;
        } else return here;
        _ = start.next() orelse return null;
    }
}

/// The items to show, in order: folders first, then by `sort`; the ones that begin with what is
/// looked for before the ones that only have it somewhere.
pub fn arrange(gpa: std.mem.Allocator, out: *std.ArrayList(u32), items: []const Item, find: []const u8, sort: Sort, hidden: bool) !void {
    out.clearRetainingCapacity();
    for (items, 0..) |i, n| {
        if (!hidden and i.ref == null and i.name[0] == '.' and !(find.len > 0 and find[0] == '.')) continue;
        if (fits(i.shown, find)) try out.append(gpa, @intCast(n));
    }
    const By = struct {
        items: []const Item,
        find: []const u8,
        sort: Sort,
        fn less(by: @This(), x: u32, y: u32) bool {
            const a = by.items[x];
            const b = by.items[y];
            if (by.find.len > 0) {
                const p = at(a.shown, by.find) == 0;
                const q = at(b.shown, by.find) == 0;
                if (p != q) return p;
            }
            if (by.sort != .newest and a.folder != b.folder) return a.folder;
            switch (by.sort) {
                .name => {},
                .newest => if (a.when != b.when) return a.when > b.when,
                .largest => if (a.size != b.size and !a.folder) return a.size > b.size,
            }
            // Without their endings first: "notes.txt" before "notes (2).txt".
            const x_stem = a.shown[0..if (a.folder) a.shown.len else fs.stemEnd(a.shown)];
            const y_stem = b.shown[0..if (b.folder) b.shown.len else fs.stemEnd(b.shown)];
            if (!std.mem.eql(u8, x_stem, y_stem)) return before(x_stem, y_stem);
            return before(a.shown, b.shown);
        }
    };
    std.mem.sort(u32, out.items, By{ .items = items, .find = find, .sort = sort }, By.less);
}

/// "4.2 MB"
pub fn size(buf: []u8, n: u64) []const u8 {
    const units = [_][]const u8{ "B", "KB", "MB", "GB", "TB", "PB" };
    if (n < 1000) return std.fmt.bufPrint(buf, "{d} B", .{n}) catch "";
    var v: f64 = @floatFromInt(n);
    var u: usize = 0;
    while (v >= 999.5 and u + 1 < units.len) : (u += 1) v /= 1000;
    return (if (v < 9.95) std.fmt.bufPrint(buf, "{d:.1} {s}", .{ v, units[u] }) else std.fmt.bufPrint(buf, "{d:.0} {s}", .{ v, units[u] })) catch "";
}

const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
const weekdays = [_][]const u8{ "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" };

/// "14:05" today, "Yesterday", "Monday", "3 Dec", "Dec 2024".
pub fn date(buf: []u8, t: trash_mod.Tm, now: trash_mod.Tm) []const u8 {
    const day = struct {
        fn of(x: trash_mod.Tm) i64 {
            return trash_mod.dayNumber(x.year + 1900, x.mon + 1, x.mday);
        }
    }.of;
    const ago = day(now) - day(t);
    if (ago == 0) return std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2}", .{ @as(u32, @intCast(t.hour)), @as(u32, @intCast(t.min)) }) catch "";
    if (ago == 1) return "Yesterday";
    if (ago > 1 and ago < 7) return weekdays[@intCast(@mod(t.wday, 7))];
    const month = months[@intCast(@mod(t.mon, 12))];
    if (ago > 0 and (t.year == now.year or ago < 180)) return std.fmt.bufPrint(buf, "{d} {s}", .{ @as(u32, @intCast(t.mday)), month }) catch "";
    return std.fmt.bufPrint(buf, "{s} {d}", .{ month, t.year + 1900 }) catch "";
}

const testing = std.testing;

test "order" {
    const right = [_][]const u8{ "a", "B", "c", "File 2", "file 10", "file 10b", "part", "part 007", "part 8", "Übung", "übungen", "ß" };
    for (right[0..9], 0..) |x, i| for (right[0..9], 0..) |y, j| try testing.expectEqual(i < j, before(x, y));
    try testing.expect(before("Übung", "übungen") and !before("übungen", "Übung"));
    try testing.expect(fits("Österreich Reise.txt", "ös rei") and !fits("abc", "abd") and fits("x", ""));
}

test "sizes and dates" {
    var b: [32]u8 = undefined;
    for ([_]struct { u64, []const u8 }{ .{ 0, "0 B" }, .{ 999, "999 B" }, .{ 1000, "1.0 KB" }, .{ 999_999, "1.0 MB" }, .{ 4_200_000, "4.2 MB" }, .{ 73_400_000_000, "73 GB" } }) |c| try testing.expectEqualStrings(c[1], size(&b, c[0]));
    const now = std.mem.zeroInit(trash_mod.Tm, .{ .year = 126, .mon = 11, .mday = 13, .wday = 0, .hour = 9 });
    const T = struct { c_int, c_int, c_int, c_int, []const u8 };
    for ([_]T{ .{ 126, 11, 13, 0, "00:00" }, .{ 126, 11, 12, 6, "Yesterday" }, .{ 126, 11, 8, 2, "Tuesday" }, .{ 126, 10, 3, 2, "3 Nov" }, .{ 125, 1, 1, 0, "Feb 2025" }, .{ 127, 0, 1, 0, "Jan 2027" } }) |c|
        try testing.expectEqualStrings(c[4], date(&b, std.mem.zeroInit(trash_mod.Tm, .{ .year = c[0], .mon = c[1], .mday = c[2], .wday = c[3] }), now));
}
