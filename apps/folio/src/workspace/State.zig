//! What folio remembers between runs, in its own folder and never in the notes: the theme and the other
//! settings, and for each folder that was opened its tabs, its open folders, and each file's font and
//! place.
//!
//! `$XDG_STATE_HOME/folio/settings` is one file for every window. A change is made to what it holds at
//! that moment, so two windows don't undo each other's. `folders/<hash>` is one file for each folder.
//!
//! Both are plain lines, replaced whole, with a sum at the end. One that is missing, cut short or odd
//! counts as empty: nothing here is worth stopping for.

const std = @import("std");
const zui = @import("zui");
const theme = @import("../view/theme.zig");
const Family = @import("../view/fonts.zig").Family;
const escape = @import("escape.zig");
const Ending = @import("entries.zig").Ending;

const sys = zui.os.sys;
const private_file = zui.os.private_file;

const State = @This();

const settings_magic = "folio settings 1";
const folder_magic = "folio folder 1";
/// The most files a folder's font and place are kept for: the ones used last.
const most_files = 5000;
const most_bytes = 4 << 20;

gpa: std.mem.Allocator,
/// Where all this is; null when there is no home to keep it in.
base: ?sys.Path,
settings: Settings = .{},

pub const Settings = struct {
    /// In `theme.all`. Null as long as nobody chose one.
    theme: ?u8 = null,
    vim: bool = true,
    numbers: bool = true,
    files: bool = true,
    /// The folder opened last. Owned by the `State`.
    folder: []const u8 = "",
    new_notes: NewNotes = .last,
    /// What the note saved last under a new name ends with.
    last_ending: Ending = .md,

    /// How the name of a new note ends when nobody says it.
    pub const NewNotes = enum { last, md, txt };

    pub fn ending(s: *const Settings) Ending {
        return switch (s.new_notes) {
            .last => s.last_ending,
            .md => .md,
            .txt => .txt,
        };
    }
};

/// Where someone was in a file, and what it is shown in.
pub const Look = struct {
    font: Family = .jb,
    cursor: usize = 0,
    /// The first line shown.
    top: usize = 0,
};

/// A folder's memory.
pub const Folder = struct {
    arena: std.heap.ArenaAllocator,
    /// Tabs left to right: from the folder, or from "/" when a file isn't in it.
    tabs: std.ArrayList([]const u8) = .empty,
    front: usize = 0,
    /// A text without a name was in front, not one of the tabs.
    unnamed_front: bool = false,
    /// The folders open in the tree, outer before inner.
    open: std.ArrayList([]const u8) = .empty,
    /// The one used last is last.
    files: std.StringArrayHashMapUnmanaged(Look) = .empty,
    /// The ones looked at in this window.
    used: std.StringArrayHashMapUnmanaged(void) = .empty,

    pub fn init(gpa: std.mem.Allocator) Folder {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(f: *Folder) void {
        f.arena.deinit();
        f.* = undefined;
    }

    pub fn look(f: *const Folder, path: []const u8) Look {
        return f.files.get(path) orelse .{};
    }

    /// Remembers `path`'s look, as the one used last.
    pub fn put(f: *Folder, path: []const u8, l: Look) error{OutOfMemory}!void {
        const a = f.arena.allocator();
        if (f.files.fetchOrderedRemove(path)) |old| return f.files.put(a, old.key, l);
        if (f.files.count() >= most_files) f.files.orderedRemoveAt(0);
        try f.files.put(a, try a.dupe(u8, path), l);
    }

    /// `put` for a file looked at in this window.
    pub fn remember(f: *Folder, path: []const u8, l: Look) error{OutOfMemory}!void {
        try f.put(path, l);
        const key = f.files.keys()[f.files.count() - 1];
        try f.used.put(f.arena.allocator(), key, {});
    }

    /// `from` is called `to` now.
    pub fn renamed(f: *Folder, from: []const u8, to: []const u8) error{OutOfMemory}!void {
        const old = f.files.fetchOrderedRemove(from) orelse return;
        try f.remember(to, old.value);
    }
};

/// The tabs and open folders of a window, as they are written down.
pub const Session = struct {
    tabs: []const []const u8,
    /// In `tabs`; as many as there are for a text without a name.
    front: usize,
    open: []const []const u8,
};

pub fn init(gpa: std.mem.Allocator, env: sys.Environ) State {
    var s: State = .{ .gpa = gpa, .base = sys.appFolder(env, "XDG_STATE_HOME", ".local/state", "folio") catch null };
    s.settings = s.read() catch .{};
    return s;
}

pub fn deinit(s: *State) void {
    s.gpa.free(s.settings.folder);
    s.* = undefined;
}

fn file(s: *const State, name: []const u8) !sys.Path {
    const base = s.base orelse return error.NoFolder;
    return .join(&.{ base.slice(), name });
}

fn read(s: *State) !Settings {
    const all = try private_file.readAlloc(s.gpa, (try s.file("settings")).z(), most_bytes, null);
    defer s.gpa.free(all);
    return parseSettings(s.gpa, all);
}

/// Changes one setting, here and in the file. The other ones there may be another window's: they stay.
pub fn set(s: *State, comptime field: std.meta.FieldEnum(Settings), value: @FieldType(Settings, @tagName(field))) void {
    if (field == .folder) {
        const mine = s.gpa.dupe(u8, value) catch return;
        s.gpa.free(s.settings.folder);
        s.settings.folder = mine;
    } else @field(s.settings, @tagName(field)) = value;
    s.write(field) catch {};
}

fn write(s: *State, comptime field: std.meta.FieldEnum(Settings)) !void {
    const now: Settings = s.read() catch .{};
    defer s.gpa.free(now.folder);
    var there = now;
    @field(there, @tagName(field)) = @field(s.settings, @tagName(field));
    var out: std.Io.Writer.Allocating = .init(s.gpa);
    defer out.deinit();
    const w = &out.writer;
    const yes = [2][]const u8{ "no", "yes" };
    try w.print("{s}\n", .{settings_magic});
    if (there.theme) |i| try w.print("theme {s}\n", .{theme.all[i].id});
    try w.print("vim {s}\nnumbers {s}\nfiles {s}\nnew-notes {s}\nending {s}\n", .{
        yes[@intFromBool(there.vim)],
        yes[@intFromBool(there.numbers)],
        yes[@intFromBool(there.files)],
        @tagName(there.new_notes),
        @tagName(there.last_ending),
    });
    if (there.folder.len > 0) try w.print("folder {f}\n", .{escape.Escaped{ .bytes = there.folder }});
    try s.finish(&out, "settings");
}

/// Ends a file with its sum and puts it in place.
fn finish(s: *State, out: *std.Io.Writer.Allocating, name: []const u8) !void {
    try out.writer.print("sum {x}\n", .{sum(out.written())});
    const path = try s.file(name);
    try sys.makePath(path.parent().?, 0o700);
    try private_file.replaceQuick(path.slice(), out.written());
}

fn sum(bytes: []const u8) u64 {
    return std.hash.Wyhash.hash(0, bytes);
}

/// The lines of a file that is whole and begins with `magic`.
fn linesOf(all: []const u8, magic: []const u8) error{Damaged}!std.mem.SplitIterator(u8, .scalar) {
    if (all.len == 0 or all[all.len - 1] != '\n') return error.Damaged;
    const last = if (std.mem.findScalarLast(u8, all[0 .. all.len - 1], '\n')) |nl| nl + 1 else 0;
    const words = all[last .. all.len - 1];
    if (!std.mem.startsWith(u8, words, "sum ")) return error.Damaged;
    if ((std.fmt.parseInt(u64, words[4..], 16) catch return error.Damaged) != sum(all[0..last])) return error.Damaged;
    var lines = std.mem.splitScalar(u8, all[0..last -| 1], '\n');
    if (!std.mem.eql(u8, lines.first(), magic)) return error.Damaged;
    return lines;
}

/// The settings in `all`. `folder` is from `gpa`. A line it doesn't know is passed over.
pub fn parseSettings(gpa: std.mem.Allocator, all: []const u8) error{ OutOfMemory, Damaged }!Settings {
    var lines = try linesOf(all, settings_magic);
    var s: Settings = .{};
    errdefer gpa.free(s.folder);
    while (lines.next()) |line| {
        const name, const value = std.mem.cutScalar(u8, line, ' ') orelse continue;
        if (std.mem.eql(u8, name, "theme")) {
            for (theme.all, 0..) |t, i| if (std.mem.eql(u8, t.id, value)) {
                s.theme = @intCast(i);
            };
        } else if (std.mem.eql(u8, name, "vim")) {
            s.vim = !std.mem.eql(u8, value, "no");
        } else if (std.mem.eql(u8, name, "numbers")) {
            s.numbers = !std.mem.eql(u8, value, "no");
        } else if (std.mem.eql(u8, name, "files")) {
            s.files = !std.mem.eql(u8, value, "no");
        } else if (std.mem.eql(u8, name, "new-notes")) {
            s.new_notes = std.meta.stringToEnum(Settings.NewNotes, value) orelse .last;
        } else if (std.mem.eql(u8, name, "ending")) {
            s.last_ending = std.meta.stringToEnum(Ending, value) orelse .md;
        } else if (std.mem.eql(u8, name, "folder")) {
            const got = try escape.unescape(gpa, value);
            gpa.free(s.folder);
            s.folder = got;
        }
    }
    return s;
}

/// The name of the file that remembers folder `root`.
fn folderFile(root: []const u8, buf: *[32]u8) []const u8 {
    return std.fmt.bufPrint(buf, "folders/{x:0>16}", .{std.hash.Wyhash.hash(1, root)}) catch unreachable;
}

/// What is remembered of folder `root`; empty when nothing is.
pub fn folder(s: *State, root: []const u8) error{OutOfMemory}!Folder {
    var buf: [32]u8 = undefined;
    const path = s.file(folderFile(root, &buf)) catch return .init(s.gpa);
    const all = private_file.readAlloc(s.gpa, path.z(), most_bytes, null) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else .init(s.gpa);
    defer s.gpa.free(all);
    return parseFolder(s.gpa, all, root) catch |err| if (err == error.OutOfMemory) error.OutOfMemory else .init(s.gpa);
}

pub fn parseFolder(gpa: std.mem.Allocator, all: []const u8, root: []const u8) error{ OutOfMemory, Damaged }!Folder {
    var lines = try linesOf(all, folder_magic);
    var f: Folder = .init(gpa);
    errdefer f.deinit();
    const a = f.arena.allocator();
    // The name of the file is only a hash: it must be this folder's.
    const first = lines.next() orelse return error.Damaged;
    if (!std.mem.startsWith(u8, first, "root ") or !std.mem.eql(u8, try escape.unescape(a, first[5..]), root)) return error.Damaged;
    while (lines.next()) |line| {
        const name, const value = std.mem.cutScalar(u8, line, ' ') orelse continue;
        if (std.mem.eql(u8, name, "tab")) {
            try f.tabs.append(a, try escape.unescape(a, value));
        } else if (std.mem.eql(u8, name, "open")) {
            try f.open.append(a, try escape.unescape(a, value));
        } else if (std.mem.eql(u8, name, "front")) {
            f.front = std.fmt.parseInt(usize, value, 10) catch 0;
        } else if (std.mem.eql(u8, name, "file")) {
            var words = std.mem.splitScalar(u8, value, ' ');
            const font = Family.from(words.first()) orelse .jb;
            const cursor = std.fmt.parseInt(usize, words.next() orelse "", 10) catch continue;
            const top = std.fmt.parseInt(usize, words.next() orelse "", 10) catch continue;
            try f.put(try escape.unescape(a, words.rest()), .{ .font = font, .cursor = cursor, .top = top });
        }
    }
    if (f.front >= f.tabs.items.len) {
        f.unnamed_front = true;
        f.front = 0;
    }
    return f;
}

/// Remembers `f`'s files as folder `root`'s. What another window has remembered of files not looked at
/// here stays, and without a `session` so do the tabs.
pub fn putFolder(s: *State, root: []const u8, f: *const Folder, session: ?Session) void {
    s.writeFolder(root, f, session) catch {};
}

fn writeFolder(s: *State, root: []const u8, f: *const Folder, session: ?Session) !void {
    if (s.base == null) return;
    var there = try s.folder(root);
    defer there.deinit();
    for (f.files.keys(), f.files.values()) |path, l| {
        if (f.used.contains(path) or !there.files.contains(path)) try there.put(path, l);
    }
    const now: Session = session orelse .{ .tabs = there.tabs.items, .front = if (there.unnamed_front) there.tabs.items.len else there.front, .open = there.open.items };
    var out: std.Io.Writer.Allocating = .init(s.gpa);
    defer out.deinit();
    const w = &out.writer;
    try w.print("{s}\nroot {f}\nfront {d}\n", .{ folder_magic, escape.Escaped{ .bytes = root }, now.front });
    for (now.tabs) |t| try w.print("tab {f}\n", .{escape.Escaped{ .bytes = t }});
    for (now.open) |o| try w.print("open {f}\n", .{escape.Escaped{ .bytes = o }});
    for (there.files.keys(), there.files.values()) |path, l| {
        try w.print("file {t} {d} {d} {f}\n", .{ l.font, l.cursor, l.top, escape.Escaped{ .bytes = path } });
    }
    var buf: [32]u8 = undefined;
    try s.finish(&out, folderFile(root, &buf));
}

const testing = std.testing;

/// A state folder of its own.
const Fixture = struct {
    tmp: testing.TmpDir,
    buf: [4200]u8 = undefined,
    block: [1:null]?[*:0]const u8 = undefined,

    fn init(f: *Fixture) !void {
        f.tmp = testing.tmpDir(.{});
        var path: [4096]u8 = undefined;
        const n = try f.tmp.dir.realPath(testing.io, &path);
        f.block = .{try std.fmt.bufPrintSentinel(&f.buf, "XDG_STATE_HOME={s}", .{path[0..n]}, 0)};
    }

    fn state(f: *Fixture) State {
        return .init(testing.allocator, .{ .block = &f.block });
    }
};

test "settings come back, and two windows don't undo each other's" {
    var f: Fixture = .{ .tmp = undefined };
    try f.init();
    defer f.tmp.cleanup();
    var a = f.state();
    defer a.deinit();
    try testing.expectEqual(Settings{}, a.settings);
    var b = f.state();
    defer b.deinit();
    a.set(.theme, 5);
    a.set(.folder, "/notes/new\nline % é");
    b.set(.vim, false);
    b.set(.numbers, false);
    a.set(.new_notes, .md);
    b.set(.last_ending, .txt);
    var c = f.state();
    defer c.deinit();
    try testing.expectEqual(5, c.settings.theme);
    try testing.expect(!c.settings.vim and !c.settings.numbers and c.settings.files);
    try testing.expect(c.settings.new_notes == .md and c.settings.last_ending == .txt and c.settings.ending() == .md);
    try testing.expectEqualStrings("/notes/new\nline % é", c.settings.folder);
}

test "a folder's tabs, open folders, fonts and places come back; another window's files stay" {
    var f: Fixture = .{ .tmp = undefined };
    try f.init();
    defer f.tmp.cleanup();
    var s = f.state();
    defer s.deinit();
    {
        var mine = try s.folder("/n");
        defer mine.deinit();
        try mine.remember("a/notes.md", .{ .font = .inter, .cursor = 12, .top = 3 });
        try mine.remember("b/notes.md", .{ .font = .ubuntu });
        s.putFolder("/n", &mine, .{ .tabs = &.{ "a/notes.md", "b/notes.md", "/else where.txt" }, .front = 1, .open = &.{ "a", "a/b" } });
    }
    var other = try s.folder("/n");
    defer other.deinit();
    try testing.expectEqual(3, other.tabs.items.len);
    try testing.expectEqualStrings("/else where.txt", other.tabs.items[2]);
    try testing.expectEqual(1, other.front);
    try testing.expectEqualStrings("a/b", other.open.items[1]);
    try testing.expectEqual(Look{ .font = .inter, .cursor = 12, .top = 3 }, other.look("a/notes.md"));
    try testing.expectEqual(Family.ubuntu, other.look("b/notes.md").font);
    try testing.expectEqual(Look{}, other.look("c.md"));
    // This one only used b; meanwhile the first window moves on in a.
    {
        var first = try s.folder("/n");
        defer first.deinit();
        try first.remember("a/notes.md", .{ .font = .geist, .cursor = 99 });
        s.putFolder("/n", &first, null);
    }
    try other.remember("b/notes.md", .{ .font = .jb, .cursor = 1 });
    s.putFolder("/n", &other, null);
    var last = try s.folder("/n");
    defer last.deinit();
    try testing.expectEqual(99, last.look("a/notes.md").cursor);
    try testing.expectEqual(1, last.look("b/notes.md").cursor);
    try testing.expectEqual(3, last.tabs.items.len);
    // Another folder knows nothing of it.
    var none = try s.folder("/m");
    defer none.deinit();
    try testing.expectEqual(0, none.tabs.items.len);
}

test "a damaged or cut file counts as empty, and never as something else" {
    const gpa = testing.allocator;
    var f: Fixture = .{ .tmp = undefined };
    try f.init();
    defer f.tmp.cleanup();
    var s = f.state();
    defer s.deinit();
    s.set(.theme, 2);
    s.set(.folder, "/some/where");
    const whole = try f.tmp.dir.readFileAlloc(testing.io, "folio/settings", gpa, .limited(1000));
    defer gpa.free(whole);
    for (0..whole.len) |n| try testing.expectError(error.Damaged, parseSettings(gpa, whole[0..n]));
    for (0..whole.len) |n| {
        whole[n] ^= 1;
        defer whole[n] ^= 1;
        if (parseSettings(gpa, whole)) |got| {
            // Only a digit of the sum in capitals would do.
            gpa.free(got.folder);
            return error.TestUnexpectedResult;
        } else |err| try testing.expectEqual(error.Damaged, err);
    }
    const good = try parseSettings(gpa, whole);
    gpa.free(good.folder);
}

test "without a home nothing is kept, and nothing fails" {
    var s: State = .init(testing.allocator, .empty);
    defer s.deinit();
    s.set(.theme, 3);
    try testing.expectEqual(3, s.settings.theme);
    var f = try s.folder("/n");
    defer f.deinit();
    s.putFolder("/n", &f, null);
}
