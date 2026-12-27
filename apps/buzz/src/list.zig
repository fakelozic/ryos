//! What is in a folder, in the trash or in a list of files from all over (recent, starred), ready
//! to show: read, sorted, sifted.

const std = @import("std");
const Question = @import("zui").find.Question;
const fs = @import("shared").fs;
const trash_mod = @import("shared").trash;
const Types = @import("types.zig").Types;

const linux = std.os.linux;
const cwd = linux.AT.FDCWD;

/// The paths that stand for the trash, the files used last and the starred ones.
pub const trash_path = "trash:";
pub const recent_path = "recent:";
pub const starred_path = "starred:";

/// Whether `path` is one of those: nothing can be put in it.
pub fn isVirtual(path: []const u8) bool {
    return std.mem.endsWith(u8, path, ":") and path[0] != '/';
}

pub const Item = struct {
    /// Its real name, and that name as it can be written on screen.
    name: [:0]const u8,
    shown: []const u8,
    folder: bool,
    link: bool,
    /// An ordinary file: one that can be looked into.
    plain: bool,
    /// May be run.
    runs: bool,
    size: u64,
    /// Seconds since 1970; in the trash, when it was thrown away (local time), and in recent, when
    /// it was last used.
    when: i64,
    /// When it was last written.
    mtime: i64,
    kind: ?[]const u8,
    picked: bool = false,
    /// Among the rows now, not hidden and not left out by what is looked for.
    listed: bool = false,
    /// In the trash: which one, and where it was.
    ref: ?trash_mod.Ref = null,
    from: [:0]const u8 = "",
    /// In recent and starred: where it really is.
    full: ?[:0]const u8 = null,
    /// A folder in an archive: how many things are in it.
    inside: ?u32 = null,
    /// Found in a folder below the one shown: which, as seen from there.
    under: []const u8 = "",

    /// Whether both are the same thing on the disk, in two readings of the same folder.
    pub fn same(i: *const Item, o: *const Item) bool {
        if (i.full) |f| return std.mem.eql(u8, f, o.full orelse return false);
        if (!std.mem.eql(u8, i.name, o.name)) return false;
        return i.ref == null or o.ref != null and std.mem.eql(u8, i.ref.?.name, o.ref.?.name);
    }
};

/// By name from A, by size from the largest, by age from the newest; or `back`wards.
pub const Sort = struct {
    key: Key = .name,
    back: bool = false,

    pub const Key = enum { name, size, when };
};

/// The sorts of files one can ask for.
pub const Kind = enum {
    any,
    folders,
    pictures,
    videos,
    music,
    documents,
    archives,

    pub fn words(k: Kind) []const u8 {
        return switch (k) {
            .any => "Any kind",
            .folders => "Folders",
            .pictures => "Pictures",
            .videos => "Videos",
            .music => "Music",
            .documents => "Documents",
            .archives => "Archives",
        };
    }

    pub fn has(k: Kind, i: *const Item) bool {
        if (k == .any) return true;
        if (i.folder or k == .folders) return i.folder and k == .folders;
        const kind = i.kind orelse return false;
        const main = std.mem.sliceTo(kind, '/');
        return switch (k) {
            .any, .folders => unreachable,
            .pictures => std.mem.eql(u8, main, "image"),
            .videos => std.mem.eql(u8, main, "video"),
            .music => std.mem.eql(u8, main, "audio"),
            .documents => std.mem.eql(u8, main, "text") or among(kind, &.{ "pdf", "document", "msword", "ms-excel", "ms-powerpoint", "spreadsheet", "presentation", "epub", "rtf", "postscript", "djvu" }),
            .archives => among(kind, &.{ "zip", "tar", "compress", "7z", "rar", "archive", "gzip", "xz", "zstd", "cd-image", "raw-disk-image", "x-deb", "x-rpm" }) and !among(kind, &.{ "document", "epub" }),
        };
    }
    fn among(kind: []const u8, parts: []const []const u8) bool {
        const rest = std.mem.cutPrefix(u8, kind, "application/") orelse return false;
        for (parts) |p| if (std.mem.find(u8, rest, p) != null) return true;
        return false;
    }
};

/// What is typed to find names. A word with a dot before it is an ending: ".iso" finds linux.iso, and not "visor".
pub const Wanted = struct {
    question: Question,
    dotted: [4][]const u8 = undefined,
    n: usize = 0,

    /// `typed` must live as long as this.
    pub fn init(typed: []const u8) Wanted {
        var w: Wanted = .{ .question = undefined };
        var buf: [512]u8 = undefined;
        var len: usize = 0;
        var it = std.mem.tokenizeScalar(u8, typed, ' ');
        while (it.next()) |word_| {
            const word = std.mem.trimStart(u8, word_, "*");
            if (word.len > 1 and word[0] == '.' and w.n < w.dotted.len) {
                w.dotted[w.n] = word;
                w.n += 1;
            } else if (len + word.len + 1 <= buf.len) {
                @memcpy(buf[len..][0..word.len], word);
                buf[len + word.len] = ' ';
                len += word.len + 1;
            }
        }
        w.question = .init(buf[0..len]);
        return w;
    }
    pub fn fits(w: *const Wanted, name: []const u8) bool {
        for (w.dotted[0..w.n]) |d| if (std.ascii.findIgnoreCase(name, d) == null) return false;
        return w.question.fits(&.{name});
    }
    fn begins(w: *const Wanted, name: []const u8) bool {
        return w.question.begins(name);
    }
};

pub const Listing = struct {
    arena: std.heap.ArenaAllocator,
    path: []const u8,
    items: []Item = &.{},
    /// When something was last put in the folder or taken out.
    mtime: i64 = 0,
    err: ?fs.Error = null,

    pub fn deinit(l: *Listing) void {
        l.arena.deinit();
    }
    pub fn isTrash(l: *const Listing) bool {
        return std.mem.eql(u8, l.path, trash_path);
    }
};

/// A name that is not proper UTF-8 gets � where it isn't; line breaks become spaces.
pub fn showable(a: std.mem.Allocator, name: []const u8) ![]const u8 {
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
                .plain = t.info.is(linux.S.IFREG),
                .runs = false,
                .size = t.info.size,
                .when = t.when,
                .mtime = t.info.mtime.sec,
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
        if (fs.infoAt(fd, "", linux.AT.EMPTY_PATH)) |i| l.mtime = i.mtime.sec else |_| {}
        var names: fs.Names = .{ .fd = fd };
        while (names.next() catch |err| {
            l.err = err;
            return l;
        }) |e| {
            // Copies under way.
            if (std.mem.startsWith(u8, e.name, ".buzz-") and std.mem.endsWith(u8, e.name, ".part")) continue;
            try items.append(a, try item(a, types, fd, e.name) orelse continue);
        }
    }
    l.items = items.items;
    return l;
}

/// `name` in the folder `dir`; null when it has gone.
fn item(a: std.mem.Allocator, types: *const Types, dir: linux.fd_t, name_in: [:0]const u8) !?Item {
    const own = fs.info(dir, name_in) catch return null;
    const link = own.is(linux.S.IFLNK);
    const i = if (link) fs.infoAt(dir, name_in, 0) catch own else own;
    const name = try a.dupeSentinel(u8, name_in, 0);
    const plain = i.is(linux.S.IFREG);
    return .{
        .name = name,
        .shown = try showable(a, name),
        .folder = i.isDir(),
        .link = link,
        .plain = plain,
        .runs = plain and i.mode & 0o100 != 0,
        .size = if (plain) i.size else 0,
        .when = i.mtime.sec,
        .mtime = i.mtime.sec,
        .kind = types.of(name),
    };
}

/// The file or folder at `path`, for a list of files from all over; null when it has gone.
pub fn itemAt(a: std.mem.Allocator, types: *const Types, path: [:0]const u8) !?Item {
    var i = try item(a, types, cwd, path) orelse return null;
    i.full = try a.dupeSentinel(u8, path, 0);
    i.name = i.full.?[i.full.?.len - fs.baseName(path).len ..];
    i.shown = try showable(a, i.name);
    i.kind = types.of(i.name);
    return i;
}

/// One file of a list, and when it was last used if the list says.
pub const Entry = struct { path: [:0]const u8, when: ?i64 = null };

/// The files of `entries` that still exist, as the folder `path` (`recent_path`, `starred_path`).
pub fn gather(gpa: std.mem.Allocator, path: []const u8, types: *const Types, entries: []const Entry) !Listing {
    var l: Listing = .{ .arena = .init(gpa), .path = "" };
    errdefer l.arena.deinit();
    const a = l.arena.allocator();
    l.path = try a.dupe(u8, path);
    var items: std.ArrayList(Item) = .empty;
    for (entries) |e| {
        var i = try itemAt(a, types, e.path) orelse continue;
        i.when = e.when orelse i.when;
        try items.append(a, i);
    }
    l.items = items.items;
    return l;
}

/// The folders in `path`, in order: what stands beside the one being shown. Only a link is looked
/// up on the disk, so a large folder costs little.
pub fn folders(a: std.mem.Allocator, path: []const u8, hidden: bool) error{OutOfMemory}![]const [:0]const u8 {
    var out: std.ArrayList([:0]const u8) = .empty;
    const fd = fs.openDir(cwd, try a.dupeSentinel(u8, path, 0), true) catch return &.{};
    defer fs.close(fd);
    var names: fs.Names = .{ .fd = fd };
    while (names.next() catch null) |e| {
        if (!hidden and e.name[0] == '.') continue;
        const folder = switch (e.type) {
            linux.DT.DIR => true,
            linux.DT.LNK, linux.DT.UNKNOWN => if (fs.infoAt(fd, e.name, 0)) |i| i.isDir() else |_| false,
            else => false,
        };
        if (folder) try out.append(a, try a.dupeSentinel(u8, e.name, 0));
    }
    std.mem.sort([:0]const u8, out.items, {}, struct {
        fn less(_: void, x: [:0]const u8, y: [:0]const u8) bool {
            return before(x, y);
        }
    }.less);
    return out.items;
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

/// The items to show, in order: folders first, then by `sort`; the ones that begin with what is
/// looked for before the ones that only have it somewhere.
pub fn arrange(gpa: std.mem.Allocator, out: *std.ArrayList(u32), items: []const Item, find: []const u8, kind: Kind, sort: Sort, hidden: bool) !void {
    out.clearRetainingCapacity();
    var others: std.ArrayList(u32) = .empty;
    defer others.deinit(gpa);
    // Those from below come after: by name as they were found, the nearest first, so that no row moves while more come.
    var below: std.ArrayList(u32) = .empty;
    defer below.deinit(gpa);
    const wanted: Wanted = .init(find);
    const all = hidden or std.mem.startsWith(u8, std.mem.trimStart(u8, find, " "), ".");
    for (items, 0..) |i, n| {
        if (!all and i.ref == null and i.name[0] == '.') continue;
        // Without the mistakes `zui.find` can forgive: among many files something is always one letter away.
        if (!wanted.fits(i.shown) or !kind.has(&i)) continue;
        try (if (i.under.len > 0) &below else if (wanted.begins(i.shown)) out else &others).append(gpa, @intCast(n));
    }
    const by: By = .{ .items = items, .sort = sort };
    std.mem.sort(u32, out.items, by, By.less);
    std.mem.sort(u32, others.items, by, By.less);
    if (sort.key != .name or sort.back) std.mem.sort(u32, below.items, by, By.less);
    try out.appendSlice(gpa, others.items);
    try out.appendSlice(gpa, below.items);
}

const By = struct {
    items: []const Item,
    sort: Sort,
    fn less(by: @This(), x: u32, y: u32) bool {
        const a = &by.items[x];
        const b = &by.items[y];
        if (a.folder != b.folder) return a.folder;
        return if (by.sort.back) by.first(b, a) else by.first(a, b);
    }
    fn first(by: @This(), a: *const Item, b: *const Item) bool {
        switch (by.sort.key) {
            .name => {},
            .size => if (a.size != b.size and !a.folder) return a.size > b.size,
            .when => if (a.when != b.when) return a.when > b.when,
        }
        // Without their endings first: "notes.txt" before "notes (2).txt".
        const x_stem = a.shown[0..if (a.folder) a.shown.len else fs.stemEnd(a.shown)];
        const y_stem = b.shown[0..if (b.folder) b.shown.len else fs.stemEnd(b.shown)];
        if (!std.mem.eql(u8, x_stem, y_stem)) return before(x_stem, y_stem);
        return before(a.shown, b.shown);
    }
};

/// "248 KB", "4.2 MB", "31.2 MB"
pub fn size(buf: []u8, n: u64) []const u8 {
    const units = [_][]const u8{ "B", "KB", "MB", "GB", "TB", "PB" };
    if (n < 1000) return std.fmt.bufPrint(buf, "{d} B", .{n}) catch "";
    var v: f64 = @floatFromInt(n);
    var u: usize = 0;
    while (v >= 999.5 and u + 1 < units.len) : (u += 1) v /= 1000;
    return (if (v < 9.95 or u > 1) std.fmt.bufPrint(buf, "{d:.1} {s}", .{ v, units[u] }) else std.fmt.bufPrint(buf, "{d:.0} {s}", .{ v, units[u] })) catch "";
}

const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
/// "Today, 14:05", "Yesterday, 10:30", "3 Dec 2026".
pub fn date(buf: []u8, t: trash_mod.Tm, now: trash_mod.Tm) []const u8 {
    const day = struct {
        fn of(x: trash_mod.Tm) i64 {
            return trash_mod.dayNumber(x.year + 1900, x.mon + 1, x.mday);
        }
    }.of;
    const ago = day(now) - day(t);
    if (ago == 0 or ago == 1) return std.fmt.bufPrint(buf, "{s}, {d:0>2}:{d:0>2}", .{ if (ago == 0) "Today" else "Yesterday", @as(u32, @intCast(t.hour)), @as(u32, @intCast(t.min)) }) catch "";
    return std.fmt.bufPrint(buf, "{d} {s} {d}", .{ @as(u32, @intCast(t.mday)), months[@intCast(@mod(t.mon, 12))], t.year + 1900 }) catch "";
}

const testing = std.testing;

test "order" {
    const right = [_][]const u8{ "a", "B", "c", "File 2", "file 10", "file 10b", "part", "part 007", "part 8", "Übung", "übungen", "ß" };
    for (right[0..9], 0..) |x, i| for (right[0..9], 0..) |y, j| try testing.expectEqual(i < j, before(x, y));
    try testing.expect(before("Übung", "übungen") and !before("übungen", "Übung"));
}

test "sizes and dates" {
    var b: [32]u8 = undefined;
    for ([_]struct { u64, []const u8 }{ .{ 0, "0 B" }, .{ 999, "999 B" }, .{ 1000, "1.0 KB" }, .{ 999_999, "1.0 MB" }, .{ 4_200_000, "4.2 MB" }, .{ 73_400_000_000, "73.4 GB" } }) |c| try testing.expectEqualStrings(c[1], size(&b, c[0]));
    const now = std.mem.zeroInit(trash_mod.Tm, .{ .year = 126, .mon = 11, .mday = 13, .wday = 0, .hour = 9 });
    const T = struct { c_int, c_int, c_int, c_int, []const u8 };
    for ([_]T{ .{ 126, 11, 13, 0, "Today, 00:00" }, .{ 126, 11, 12, 6, "Yesterday, 00:00" }, .{ 126, 11, 8, 2, "8 Dec 2026" }, .{ 125, 1, 1, 0, "1 Feb 2025" }, .{ 127, 0, 1, 0, "1 Jan 2027" } }) |c|
        try testing.expectEqualStrings(c[4], date(&b, std.mem.zeroInit(trash_mod.Tm, .{ .year = c[0], .mon = c[1], .mday = c[2], .wday = c[3] }), now));
}

test "each way of sorting, and back; folders stay first" {
    const T = struct {
        fn thing(name: [:0]const u8, folder: bool, bytes: u64, when: i64) Item {
            return .{ .name = name, .shown = name, .folder = folder, .link = false, .plain = !folder, .runs = false, .size = bytes, .when = when, .mtime = when, .kind = null };
        }
    };
    const items = [_]Item{ T.thing("b", false, 5, 30), T.thing("a", false, 7, 10), T.thing("z", true, 0, 20), T.thing("c", false, 5, 20), T.thing("y", true, 0, 5) };
    var out: std.ArrayList(u32) = .empty;
    defer out.deinit(testing.allocator);
    const Case = struct { Sort, []const u8 };
    for ([_]Case{
        .{ .{}, "yzabc" },               .{ .{ .back = true }, "zycba" },
        .{ .{ .key = .size }, "yzabc" }, .{ .{ .key = .size, .back = true }, "zycba" },
        .{ .{ .key = .when }, "zybca" }, .{ .{ .key = .when, .back = true }, "yzacb" },
    }) |c| {
        try arrange(testing.allocator, &out, &items, "", .any, c[0], false);
        var got: [5]u8 = undefined;
        for (&got, out.items) |*g, o| g.* = items[o].name[0];
        try testing.expectEqualStrings(c[1], &got);
    }
}

test "what a name has to have to be found" {
    const Fit = enum { no, begins, has };
    const Case = struct { []const u8, []const u8, Fit };
    for ([_]Case{
        .{ "Österreich Reise.txt", "ös rei", .begins },
        .{ "abc", "abd", .no },
        .{ "x", "", .begins },
        .{ "x", " -", .begins },
        .{ "École.txt", "ecole", .begins },
        .{ "E\u{301}cole.txt", "ECOLE", .begins },
        .{ "Wi-Fi codes.txt", "wifi", .begins },
        .{ "São Paulo.jpg", "sao  paulo", .begins },
        .{ "Trip to Lisbon.md", "lisbon trip", .has },
        .{ "Trip to Lisbon.md", "trip lisbon", .begins },
        .{ "report_final.pdf", "pdf", .has },
        .{ "report_final.pdf", "- report", .begins },
        // No mistakes: many files are one letter away from another.
        .{ "Bluetooth.txt", "blutooth", .no },
        .{ "report.pdf", "reprot", .no },
        .{ "Messages.txt", "msg", .no },
        .{ "photo 2.jpg", "photo 3", .no },
    }) |c| {
        const q: Question = .init(c[1]);
        const got: Fit = if (!q.fits(&.{c[0]})) .no else if (q.begins(c[0])) .begins else .has;
        try testing.expectEqual(c[2], got);
    }
}

test "what begins with the first word comes first, also with a space or a second word" {
    var items: [4]Item = undefined;
    for (&items, [_][:0]const u8{ "meeting notes.txt", "big report may 2026.pdf", "notes.txt", "report 3 may 2026.pdf" }) |*i, n|
        i.* = .{ .name = n, .shown = n, .folder = false, .link = false, .plain = true, .runs = false, .size = 1, .when = 1, .mtime = 1, .kind = null };
    var out: std.ArrayList(u32) = .empty;
    defer out.deinit(testing.allocator);
    for ([_]struct { []const u8, u32, usize }{ .{ "notes", 2, 2 }, .{ "notes ", 2, 2 }, .{ " Notes", 2, 2 }, .{ "report 2026", 3, 2 }, .{ "2026 report", 1, 2 }, .{ "may", 1, 2 } }) |c| {
        try arrange(testing.allocator, &out, &items, c[0], .any, .{}, false);
        try testing.expectEqual(c[2], out.items.len);
        try testing.expectEqual(c[1], out.items[0]);
    }
}
