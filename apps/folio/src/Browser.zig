//! Opening a file or a folder by its path: a line to type the path in, and under it what is in the
//! folder typed so far. It works the same on every desktop, and with the keyboard alone.
//!
//! The line holds a path; what comes after its last "/" narrows the list. Enter on a folder goes into it,
//! on a file opens it. For a folder the first row is "Open this folder".

const std = @import("std");
const zui = @import("zui");
const Field = @import("Field.zig");
const entries = @import("workspace/entries.zig");
const Shell = @import("view/Shell.zig");

const linux = std.os.linux;
const sys = zui.os.sys;

const Browser = @This();

pub const For = enum { file, folder };

/// More than this in one folder aren't listed: typing finds the rest.
const most = 20_000;

gpa: std.mem.Allocator,
what: For,
field: Field = .{},
/// "~" stands for it.
home: []const u8,
/// The folder `all` is of; empty before the first look.
folder: []const u8 = "",
arena: std.heap.ArenaAllocator,
all: std.ArrayList(Item) = .empty,
problem: ?anyerror = null,
/// What is listed.
rows: std.ArrayList(Shell.Over.Line) = .empty,
picked: usize = 0,
first: usize = 0,
/// How much of a line a touchpad scrolled on.
scrolled: f32 = 0,

const Item = struct { name: []const u8, kind: ?entries.Kind };

/// What picking a row means.
pub const Choice = union(enum) {
    /// It went into a folder: go on.
    none,
    /// Full paths, valid until the browser changes.
    file: []const u8,
    folder: []const u8,
};

/// Starts in `folder` (from "/").
pub fn init(gpa: std.mem.Allocator, what: For, home: []const u8, folder: []const u8) error{OutOfMemory}!Browser {
    var b: Browser = .{ .gpa = gpa, .what = what, .home = home, .arena = .init(gpa) };
    errdefer b.deinit();
    try b.enter(folder);
    return b;
}

pub fn deinit(b: *Browser) void {
    b.field.deinit(b.gpa);
    b.rows.deinit(b.gpa);
    b.all.deinit(b.gpa);
    b.arena.deinit();
    b.gpa.free(b.folder);
    b.* = undefined;
}

/// Puts `folder` in the line.
fn enter(b: *Browser, folder: []const u8) error{OutOfMemory}!void {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(b.gpa);
    if (shorten(b.home, folder)) |rest| {
        try buf.append(b.gpa, '~');
        try buf.appendSlice(b.gpa, rest);
    } else try buf.appendSlice(b.gpa, folder);
    if (!std.mem.endsWith(u8, buf.items, "/")) try buf.append(b.gpa, '/');
    try b.field.set(b.gpa, buf.items);
    try b.changed();
}

/// `path` after the home folder, or null when it isn't in it.
pub fn shorten(home: []const u8, path: []const u8) ?[]const u8 {
    if (home.len <= 1 or !std.mem.startsWith(u8, path, home)) return null;
    if (path.len > home.len and path[home.len] != '/') return null;
    return path[home.len..];
}

/// `words` as a path from "/": "~" is the home folder, and anything else is seen from `from`.
pub fn resolve(gpa: std.mem.Allocator, home: []const u8, from: []const u8, words: []const u8) error{OutOfMemory}![]u8 {
    if (home.len > 0 and std.mem.startsWith(u8, words, "~") and (words.len == 1 or words[1] == '/')) {
        return std.fs.path.resolvePosix(gpa, &.{ home, std.mem.trimStart(u8, words[1..], "/") });
    }
    return std.fs.path.resolvePosix(gpa, &.{ from, words });
}

/// The line changed: lists what fits it.
pub fn changed(b: *Browser) error{OutOfMemory}!void {
    const line = b.field.text.items;
    const slash = if (std.mem.findScalarLast(u8, line, '/')) |s| s + 1 else 0;
    const folder = try resolve(b.gpa, b.home, "/", line[0..slash]);
    if (b.folder.len > 0 and std.mem.eql(u8, folder, b.folder)) b.gpa.free(folder) else {
        b.gpa.free(b.folder);
        b.folder = folder;
        try b.read();
    }
    try b.narrow(line[slash..]);
}

fn read(b: *Browser) error{OutOfMemory}!void {
    b.all.clearRetainingCapacity();
    b.rows.clearRetainingCapacity();
    _ = b.arena.reset(.retain_capacity);
    b.problem = null;
    const a = b.arena.allocator();
    const path = sys.Path.from(b.folder) catch |err| {
        b.problem = err;
        return;
    };
    var it = entries.Entries.open(path.z(), true) catch |err| {
        b.problem = err;
        return;
    };
    defer it.close();
    while (it.next()) |e| {
        if (b.all.items.len == most) break;
        const is: sys.Kind = switch (e.type) {
            linux.DT.REG => .file,
            linux.DT.DIR => .directory,
            linux.DT.LNK, linux.DT.UNKNOWN => is: {
                var st: linux.Statx = undefined;
                _ = sys.check(linux.statx(it.fd, e.name, 0, .{ .TYPE = true }, &st)) catch break :is .other;
                break :is switch (st.mode & linux.S.IFMT) {
                    linux.S.IFREG => .file,
                    linux.S.IFDIR => .directory,
                    else => .other,
                };
            },
            else => .other,
        };
        const kind: ?entries.Kind = switch (is) {
            .directory => null,
            .file => if (b.what == .file) entries.kindOf(e.name) orelse continue else continue,
            else => continue,
        };
        try b.all.append(b.gpa, .{ .name = try a.dupe(u8, e.name), .kind = kind });
    }
    std.mem.sortUnstable(Item, b.all.items, {}, struct {
        fn less(_: void, x: Item, y: Item) bool {
            if ((x.kind == null) != (y.kind == null)) return x.kind == null;
            return entries.before(x.name, y.name);
        }
    }.less);
}

/// Lists the entries that begin with `words`, then those that hold them. Hidden ones only when the words
/// begin with a dot.
fn narrow(b: *Browser, words: []const u8) error{OutOfMemory}!void {
    b.rows.clearRetainingCapacity();
    b.picked = 0;
    b.first = 0;
    if (b.problem != null) return;
    if (b.what == .folder and words.len == 0) try b.rows.append(b.gpa, .{ .icon = .check, .name = "Open this folder" });
    const up = words.len == 0 and b.folder.len > 1;
    if (up) try b.rows.append(b.gpa, .{ .icon = .opened, .name = ".." });
    for ([_]bool{ true, false }) |begins| for (b.all.items) |i| {
        if (i.name[0] == '.' and (words.len == 0 or words[0] != '.')) continue;
        const where = std.ascii.findIgnoreCase(i.name, words) orelse continue;
        if ((where == 0) != begins) continue;
        try b.rows.append(b.gpa, .{
            .icon = if (i.kind) |k| (if (k == .markdown) .markdown else .plain) else .folder,
            .name = i.name,
        });
    };
    // Not "..": Enter shouldn't go back where one came from.
    if (up and b.what == .file and b.rows.items.len > 1) b.picked = 1;
}

/// What there is to say when nothing is listed.
pub fn note(b: *const Browser) []const u8 {
    if (b.problem) |err| return switch (err) {
        error.NotFound => "There is no such folder",
        else => "That folder can't be read",
    };
    return if (b.rows.items.len == 0) "No matches" else "";
}

/// Moves the picked row, keeping it among the `room` in view.
pub fn move(b: *Browser, by: isize, room: usize) void {
    const n = b.rows.items.len;
    if (n == 0) return;
    const last: isize = @intCast(n - 1);
    const to = @as(isize, @intCast(b.picked)) + by;
    b.picked = @intCast(std.math.clamp(to, 0, last));
    if (b.picked < b.first) b.first = b.picked;
    if (b.picked >= b.first + room) b.first = b.picked + 1 - room;
}

/// Does what row `i` says.
pub fn choose(b: *Browser, i: usize) error{OutOfMemory}!Choice {
    if (i >= b.rows.items.len) return .none;
    const row = b.rows.items[i];
    if (row.icon == .check) return .{ .folder = b.folder };
    const path = if (row.icon == .opened)
        try b.arena.allocator().dupe(u8, std.fs.path.dirname(b.folder) orelse "/")
    else
        try std.fs.path.join(b.arena.allocator(), &.{ b.folder, row.name });
    if (row.icon == .markdown or row.icon == .plain) return .{ .file = path };
    try b.enter(path);
    return .none;
}

const testing = std.testing;

test "typing a path narrows, folders open, and a file is chosen by keyboard alone" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const u8{ "home/notes/journal", "home/notes/ideas", "home/.config" }) |d| try tmp.dir.createDirPath(io, d);
    for ([_][]const u8{ "home/notes/todo.md", "home/notes/pic.png", "home/notes/scratch.txt", "home/notes/journal/one.md" }) |f| try tmp.dir.writeFile(io, .{ .sub_path = f, .data = "" });
    var buf: [4096]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const home = try std.fs.path.join(gpa, &.{ root, "home" });
    defer gpa.free(home);

    var b: Browser = try .init(gpa, .file, home, home);
    defer b.deinit();
    try testing.expectEqualStrings("~/", b.field.text.items);
    try testing.expectEqual(2, b.rows.items.len);
    try testing.expectEqualStrings("notes", b.rows.items[b.picked].name);
    try testing.expect(try b.choose(b.picked) == .none);
    try testing.expectEqualStrings("~/notes/", b.field.text.items);
    // "..", ideas, journal, scratch.txt, todo.md
    try testing.expectEqual(5, b.rows.items.len);
    try b.field.insert(gpa, "TO");
    try b.changed();
    try testing.expectEqual(1, b.rows.items.len);
    const file = (try b.choose(0)).file;
    try testing.expect(std.mem.endsWith(u8, file, "/home/notes/todo.md"));
    try b.field.insert(gpa, "zz");
    try b.changed();
    try testing.expectEqualStrings("No matches", b.note());
    try b.field.set(gpa, "~/nowhere/x");
    try b.changed();
    try testing.expectEqualStrings("There is no such folder", b.note());
    // A leading dot shows hidden ones.
    try b.field.set(gpa, "~/.c");
    try b.changed();
    try testing.expectEqualStrings(".config", b.rows.items[0].name);

    var f: Browser = try .init(gpa, .folder, "", home);
    defer f.deinit();
    f.move(2, 10);
    try testing.expectEqualStrings("notes", f.rows.items[2].name);
    try testing.expect(try f.choose(2) == .none);
    try testing.expectEqual(4, f.rows.items.len);
    const folder = (try f.choose(f.picked)).folder;
    try testing.expect(std.mem.endsWith(u8, folder, "/home/notes"));
    // Up and back.
    try testing.expect(try f.choose(1) == .none);
    try testing.expectEqualStrings(home, f.folder);
}

test "paths as people type them" {
    const gpa = testing.allocator;
    for ([_][4][]const u8{
        .{ "/h/me", "/n", "a/b.md", "/n/a/b.md" },
        .{ "/h/me", "/n", "~/x.md", "/h/me/x.md" },
        .{ "/h/me", "/n", "~", "/h/me" },
        .{ "/h/me", "/n", "~x.md", "/n/~x.md" },
        .{ "", "/n", "~/x.md", "/n/~/x.md" },
        .{ "/h/me", "/n", "/etc//x/../y.md", "/etc/y.md" },
        .{ "/h/me", "/n", "../up.md", "/up.md" },
    }) |c| {
        const got = try resolve(gpa, c[0], c[1], c[2]);
        defer gpa.free(got);
        try testing.expectEqualStrings(c[3], got);
    }
    try testing.expectEqualStrings("/a", shorten("/h/me", "/h/me/a").?);
    try testing.expectEqualStrings("", shorten("/h/me", "/h/me").?);
    try testing.expect(shorten("/h/me", "/h/men") == null);
}
