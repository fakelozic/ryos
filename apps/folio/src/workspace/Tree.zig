//! The files of the open folder, as the sidebar shows them: folders first, hidden ones and files folio
//! can't open left out. A folder is read when it is opened, never before, so a big or endless one costs
//! nothing until someone looks into it. `rows` is what is shown, top to bottom.

const std = @import("std");
const zui = @import("zui");
const entries = @import("entries.zig");

const linux = std.os.linux;
const sys = zui.os.sys;
const Kind = entries.Kind;

const Tree = @This();

/// More than this in one folder aren't shown.
const most = 100_000;

pub const Folder = struct {
    /// From the root ("journal/2026"); "" for the root itself. Owned.
    path: []const u8,
    open: bool = true,
    /// Holds the names and `items`.
    arena: std.heap.ArenaAllocator.State = .init,
    items: []Item = &.{},
    /// Why it couldn't be read.
    problem: ?anyerror = null,
};

pub const Item = struct {
    name: []const u8,
    /// Null for a folder.
    kind: ?Kind,
    /// A folder that was opened once.
    folder: ?*Folder = null,
};

pub const Row = struct {
    folder: *Folder,
    index: u32,
    depth: u16,

    pub fn item(r: Row) *Item {
        return &r.folder.items[r.index];
    }
};

gpa: std.mem.Allocator,
/// The open folder's own path, from "/". Owned.
root: []const u8,
top: *Folder,
rows: std.ArrayList(Row) = .empty,
/// Changes whenever `rows` does.
version: u32 = 0,

pub fn init(gpa: std.mem.Allocator, root: []const u8) error{OutOfMemory}!Tree {
    const path = try gpa.dupe(u8, root);
    errdefer gpa.free(path);
    var t: Tree = .{ .gpa = gpa, .root = path, .top = try gpa.create(Folder) };
    t.top.* = .{ .path = &.{} };
    errdefer {
        t.freeFolder(t.top);
        t.rows.deinit(gpa);
    }
    try t.read(t.top);
    try t.lay();
    return t;
}

pub fn deinit(t: *Tree) void {
    t.freeFolder(t.top);
    t.rows.deinit(t.gpa);
    t.gpa.free(t.root);
    t.* = undefined;
}

fn freeFolder(t: *Tree, f: *Folder) void {
    for (f.items) |i| if (i.folder) |sub| t.freeFolder(sub);
    f.arena.promote(t.gpa).deinit();
    t.gpa.free(f.path);
    t.gpa.destroy(f);
}

/// `sub` in the open folder, from "/".
pub fn full(t: *const Tree, sub: []const u8) error{NameTooLong}!sys.Path {
    if (sub.len == 0) return .from(t.root);
    return .join(&.{ if (t.root.len == 1) "" else t.root, sub });
}

/// `path` (from "/") as seen from the open folder, or null when it isn't in it.
pub fn inside(t: *const Tree, path: []const u8) ?[]const u8 {
    return within(t.root, path);
}

pub fn within(root: []const u8, path: []const u8) ?[]const u8 {
    if (root.len <= 1) return if (path.len > 1) path[1..] else null;
    if (path.len < root.len + 2 or path[root.len] != '/' or !std.mem.startsWith(u8, path, root)) return null;
    return path[root.len + 1 ..];
}

/// Reads a folder again. What was open in it stays open. On an error of the disk it is empty and says so.
fn read(t: *Tree, f: *Folder) error{OutOfMemory}!void {
    var arena: std.heap.ArenaAllocator = .init(t.gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    var items: std.ArrayList(Item) = .empty;
    var problem: ?anyerror = null;
    if (t.full(f.path)) |path| {
        if (entries.Entries.open(path.z(), true)) |opened| {
            var it = opened;
            defer it.close();
            while (it.next()) |e| {
                if (e.name[0] == '.' or items.items.len == most) continue;
                const kind = entries.kindOf(e.name);
                const is: sys.Kind = switch (e.type) {
                    linux.DT.REG => .file,
                    linux.DT.DIR => .directory,
                    // What a link leads to.
                    linux.DT.LNK, linux.DT.UNKNOWN => leadsTo(it.fd, e.name),
                    else => .other,
                };
                switch (is) {
                    .directory => try items.append(a, .{ .name = try a.dupe(u8, e.name), .kind = null }),
                    .file => if (kind) |k| try items.append(a, .{ .name = try a.dupe(u8, e.name), .kind = k }),
                    else => {},
                }
            }
            if (it.failed) problem = error.InputOutput;
        } else |err| problem = err;
    } else |err| problem = err;
    std.mem.sortUnstable(Item, items.items, {}, itemBefore);
    // The folders that were looked into stay as they were.
    for (f.items) |*old| if (old.folder) |sub| {
        if (find(items.items, old.name, true)) |new| {
            new.folder = sub;
            old.folder = null;
        }
    };
    for (f.items) |old| if (old.folder) |sub| t.freeFolder(sub);
    f.arena.promote(t.gpa).deinit();
    f.items = items.items;
    f.arena = arena.state;
    f.problem = problem;
}

fn leadsTo(dir: sys.fd_t, name: [*:0]const u8) sys.Kind {
    var st: linux.Statx = undefined;
    _ = sys.check(linux.statx(dir, name, 0, .{ .TYPE = true }, &st)) catch return .other;
    return switch (st.mode & linux.S.IFMT) {
        linux.S.IFREG => .file,
        linux.S.IFDIR => .directory,
        else => .other,
    };
}

fn itemBefore(_: void, a: Item, b: Item) bool {
    if ((a.kind == null) != (b.kind == null)) return a.kind == null;
    return entries.before(a.name, b.name);
}

fn find(items: []Item, name: []const u8, folder: bool) ?*Item {
    var lo: usize = 0;
    var hi = items.len;
    const wanted: Item = .{ .name = name, .kind = if (folder) null else .plain };
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (itemBefore({}, items[mid], wanted)) lo = mid + 1 else hi = mid;
    }
    if (lo < items.len and std.mem.eql(u8, items[lo].name, name)) return &items[lo];
    return null;
}

/// Works out the rows again.
fn lay(t: *Tree) error{OutOfMemory}!void {
    t.version +%= 1;
    t.rows.clearRetainingCapacity();
    try t.layFolder(t.top, 0);
}

fn layFolder(t: *Tree, f: *Folder, depth: u16) error{OutOfMemory}!void {
    try t.rows.ensureUnusedCapacity(t.gpa, f.items.len);
    for (f.items, 0..) |i, n| {
        try t.rows.append(t.gpa, .{ .folder = f, .index = @intCast(n), .depth = depth });
        if (i.folder) |sub| if (sub.open) try t.layFolder(sub, depth +| 1);
    }
}

/// Opens or closes the folder in row `i`.
pub fn toggle(t: *Tree, i: usize) error{OutOfMemory}!void {
    const row = t.rows.items[i];
    const item = row.item();
    if (item.kind != null) return;
    if (item.folder) |f| {
        f.open = !f.open;
        if (f.open) try t.read(f);
    } else _ = try t.enter(row.folder, item);
    try t.lay();
}

/// Looks into a folder for the first time.
fn enter(t: *Tree, in: *Folder, item: *Item) error{OutOfMemory}!*Folder {
    const path = if (in.path.len == 0) try t.gpa.dupe(u8, item.name) else try std.fmt.allocPrint(t.gpa, "{s}/{s}", .{ in.path, item.name });
    errdefer t.gpa.free(path);
    const f = try t.gpa.create(Folder);
    errdefer t.gpa.destroy(f);
    f.* = .{ .path = path };
    try t.read(f);
    item.folder = f;
    return f;
}

/// Opens folder `path` (from the root) and all it is in. False when it isn't there.
pub fn open(t: *Tree, path: []const u8) error{OutOfMemory}!bool {
    var f = t.top;
    var parts = std.mem.tokenizeScalar(u8, path, '/');
    var changed = false;
    defer if (changed) t.lay() catch {};
    while (parts.next()) |name| {
        const item = find(f.items, name, true) orelse return false;
        if (item.folder) |sub| {
            if (!sub.open) {
                sub.open = true;
                try t.read(sub);
                changed = true;
            }
            f = sub;
        } else {
            f = try t.enter(f, item);
            changed = true;
        }
    }
    return true;
}

/// The folder at `path`, when it was looked into.
fn at(t: *Tree, path: []const u8) ?*Folder {
    var f = t.top;
    var parts = std.mem.tokenizeScalar(u8, path, '/');
    while (parts.next()) |name| f = (find(f.items, name, true) orelse return null).folder orelse return null;
    return f;
}

/// Reads folder `path` again, if it is open. True when the rows may have changed.
pub fn refresh(t: *Tree, path: []const u8) error{OutOfMemory}!bool {
    const f = t.at(path) orelse return false;
    if (!f.open) return false;
    const before = shape(f);
    try t.read(f);
    // The rows are the same ones then: a click on one that is on its way still means it.
    if (shape(f) == before) return false;
    try t.lay();
    return true;
}

fn shape(f: *const Folder) u64 {
    var h: std.hash.Wyhash = .init(f.items.len);
    for (f.items) |i| {
        h.update(i.name);
        h.update(&.{ 0, if (i.kind) |k| @as(u8, @backingInt(k)) + 1 else 0 });
    }
    if (f.problem) |err| h.update(@errorName(err));
    return h.final();
}

/// The row of file `path` (from the root), when it is shown.
pub fn rowOf(t: *const Tree, path: []const u8) ?usize {
    const slash = std.mem.findScalarLast(u8, path, '/');
    const folder = if (slash) |s| path[0..s] else "";
    const name = if (slash) |s| path[s + 1 ..] else path;
    for (t.rows.items, 0..) |r, i| {
        if (std.mem.eql(u8, r.item().name, name) and std.mem.eql(u8, r.folder.path, folder)) return i;
    }
    return null;
}

/// The path of what is in row `i`, from the root.
pub fn pathOf(t: *const Tree, i: usize, buf: []u8) []const u8 {
    const r = t.rows.items[i];
    if (r.folder.path.len == 0) return r.item().name;
    return std.fmt.bufPrint(buf, "{s}/{s}", .{ r.folder.path, r.item().name }) catch "";
}

/// The open folders' paths, for the session and for watching.
pub fn openFolders(t: *const Tree, gpa: std.mem.Allocator, out: *std.ArrayList([]const u8)) error{OutOfMemory}!void {
    try collect(t.top, gpa, out);
}

fn collect(f: *const Folder, gpa: std.mem.Allocator, out: *std.ArrayList([]const u8)) error{OutOfMemory}!void {
    for (f.items) |i| if (i.folder) |sub| if (sub.open) {
        try out.append(gpa, sub.path);
        try collect(sub, gpa, out);
    };
}

const testing = std.testing;

/// A folder on the disk and a tree of it.
const Fixture = struct {
    tmp: testing.TmpDir,
    tree: Tree,

    fn init(files: []const []const u8) !Fixture {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        for (files) |f| {
            if (std.fs.path.dirname(f)) |d| try tmp.dir.createDirPath(testing.io, d);
            if (f[f.len - 1] != '/') try tmp.dir.writeFile(testing.io, .{ .sub_path = f, .data = "x" });
        }
        var buf: [4096]u8 = undefined;
        const root = buf[0..try tmp.dir.realPath(testing.io, &buf)];
        return .{ .tmp = tmp, .tree = try .init(testing.allocator, root) };
    }

    fn deinit(f: *Fixture) void {
        f.tree.deinit();
        f.tmp.cleanup();
    }

    fn expect(f: *Fixture, want: []const u8) !void {
        var got: std.ArrayList(u8) = .empty;
        defer got.deinit(testing.allocator);
        for (f.tree.rows.items) |r| {
            try got.appendNTimes(testing.allocator, '.', r.depth);
            try got.appendSlice(testing.allocator, r.item().name);
            if (r.item().kind == null) try got.append(testing.allocator, '/');
            try got.append(testing.allocator, ' ');
        }
        try testing.expectEqualStrings(want, std.mem.trimEnd(u8, got.items, " "));
    }
};

test "folders first, notes only, nothing hidden; what is open stays open when it is read again" {
    var f: Fixture = try .init(&.{ "todo.md", "journal/deep/a.md", "journal/b.txt", "Ideas/x.md", "pic.png", ".git/a.md", ".hidden.md" });
    defer f.deinit();
    try f.expect("Ideas/ journal/ todo.md");
    try f.tree.toggle(1);
    try f.expect("Ideas/ journal/ .deep/ .b.txt todo.md");
    try testing.expect(try f.tree.open("journal/deep"));
    try f.expect("Ideas/ journal/ .deep/ ..a.md .b.txt todo.md");
    try testing.expectEqual(3, f.tree.rowOf("journal/deep/a.md").?);
    var buf: [100]u8 = undefined;
    try testing.expectEqualStrings("journal/deep/a.md", f.tree.pathOf(3, &buf));

    try f.tmp.dir.writeFile(testing.io, .{ .sub_path = "journal/new.md", .data = "" });
    try testing.expect(try f.tree.refresh("journal"));
    try f.expect("Ideas/ journal/ .deep/ ..a.md .b.txt .new.md todo.md");
    // Closed and opened again: what was open in it still is.
    try f.tree.toggle(1);
    try f.expect("Ideas/ journal/ todo.md");
    try f.tree.toggle(1);
    try f.expect("Ideas/ journal/ .deep/ ..a.md .b.txt .new.md todo.md");
    // A folder that went is gone with all it held.
    try f.tmp.dir.deleteTree(testing.io, "journal/deep");
    try testing.expect(try f.tree.refresh("journal"));
    try f.expect("Ideas/ journal/ .b.txt .new.md todo.md");
    try testing.expect(!try f.tree.open("journal/deep"));
    try testing.expect(!try f.tree.refresh("journal/deep"));
}

test "a circle of links is only as deep as someone opens it, and a folder that can't be read says so" {
    var f: Fixture = try .init(&.{ "a/n.md", "shut/n.md" });
    defer f.deinit();
    try f.tmp.dir.symLink(testing.io, "../a", "a/again", .{ .is_directory = true });
    try f.tmp.dir.symLink(testing.io, "nowhere.md", "a/broken.md", .{});
    try f.tmp.dir.symLink(testing.io, "n.md", "a/link.md", .{});
    try testing.expect(try f.tree.open("a/again/again"));
    try f.expect("a/ .again/ ..again/ ...again/ ...link.md ...n.md ..link.md ..n.md .link.md .n.md shut/");
    try testing.expectEqualStrings("a/again/again", f.tree.rows.items[3].folder.path);
    if (linux.geteuid() == 0) return;
    const shut = try f.tmp.dir.openDir(testing.io, "shut", .{ .iterate = true });
    defer shut.close(testing.io);
    try shut.setPermissions(testing.io, @fromBackingInt(0));
    defer shut.setPermissions(testing.io, @fromBackingInt(0o755)) catch {};
    try testing.expect(try f.tree.open("shut"));
    const folder = f.tree.at("shut").?;
    try testing.expect(folder.problem != null);
    try testing.expectEqual(0, folder.items.len);
}

test "paths inside a folder" {
    try testing.expectEqualStrings("a/b.md", within("/n", "/n/a/b.md").?);
    try testing.expectEqualStrings("n/a.md", within("/", "/n/a.md").?);
    try testing.expect(within("/n", "/n") == null);
    try testing.expect(within("/n", "/n/") == null);
    try testing.expect(within("/n", "/note/a.md") == null);
    try testing.expect(within("/n", "/m/a.md") == null);
}

test "out of memory at any moment leaves a tree that can be used and freed" {
    var f: Fixture = try .init(&.{ "a/b/c.md", "a/d.md", "e.md" });
    defer f.deinit();
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(gpa: std.mem.Allocator, root: []const u8) !void {
            var t: Tree = try .init(gpa, root);
            defer t.deinit();
            _ = try t.open("a/b");
            _ = try t.refresh("a");
            try t.toggle(0);
        }
    }.run, .{f.tree.root});
}
