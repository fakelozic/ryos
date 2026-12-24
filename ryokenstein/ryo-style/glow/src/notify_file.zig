//! What is kept on the disk: the list of messages, so that it survives a restart, and which apps ever sent
//! one or were in the background, for Settings. Both are only for this account, and written rarely.

const std = @import("std");
const zui = @import("zui");
const words_mod = @import("notify_words.zig");
const notify = @import("notify.zig");
const tray = @import("tray.zig");
const App = @import("app.zig").App;
const Notes = notify.Notes;
const Note = notify.Note;
const sys = zui.os.sys;
const private_file = zui.os.private_file;
const Allocator = std.mem.Allocator;

/// So long after the first change it is written, with all that changed since.
pub const rest = 20 * std.time.ns_per_s;
pub const most_heard = 64;
/// More than the most that is ever written.
const most_bytes = 4 << 20;

const Kept = struct {
    /// Which bus the senders were on: on another one they are strangers.
    bus: []const u8 = "",
    next: u32 = 1,
    dot: bool = false,
    notes: []const One = &.{},

    const One = struct {
        id: u32 = 0,
        app: []const u8 = "",
        name: []const u8 = "",
        said: []const u8 = "",
        icon: []const u8 = "",
        foreign: bool = false,
        title: []const u8 = "",
        body: []const u8 = "",
        runs: []const [2]u16 = &.{},
        links: []const []const u8 = &.{},
        default: ?[]const u8 = null,
        target: ?[]const u8 = null,
        at: i64 = 0,
        unread: bool = false,
        sender: []const u8 = "",
        portal: ?[2][]const u8 = null,
    };
};
/// Whoever is in the background, where they are on the bus: owner, path, and the name they gave.
const Items = struct { bus: []const u8 = "", items: []const [3][]const u8 = &.{} };
const Heard = struct { notify: []const []const u8 = &.{}, tray: []const []const u8 = &.{} };

fn pathOf(env: sys.Environ, leaf: []const u8) ?sys.Path {
    const folder = (sys.appFolder(env, "XDG_STATE_HOME", ".local/state", "ryo") catch return null) orelse return null;
    return sys.Path.join(&.{ folder.slice(), leaf }) catch null;
}

fn write(env: sys.Environ, gpa: Allocator, leaf: []const u8, what: anytype) !void {
    const path = pathOf(env, leaf) orelse return;
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    std.zon.stringify.serialize(what, .{ .whitespace = false }, &out.writer) catch return error.OutOfMemory;
    try sys.makePath(path.parent().?, 0o700);
    try private_file.replaceQuick(path.slice(), out.written());
}

/// It is only for as long as the session, and never on the disk.
fn sessionPath(env: sys.Environ) ?sys.Path {
    return sys.Path.join(&.{ env.folder("XDG_RUNTIME_DIR") orelse return null, "ryo-tray.zon" }) catch null;
}
fn keepItems(app: *App, bus: []const u8) !void {
    const path = sessionPath(app.env) orelse return;
    var list: [tray.most][3][]const u8 = undefined;
    const items = app.tray.items.items;
    for (items, list[0..items.len]) |i, *o| o.* = .{ i.owner.slice(), i.path.slice(), i.service.slice() };
    var out: std.Io.Writer.Allocating = .init(app.gpa);
    defer out.deinit();
    std.zon.stringify.serialize(Items{ .bus = bus, .items = list[0..items.len] }, .{ .whitespace = false }, &out.writer) catch return error.OutOfMemory;
    try private_file.replaceQuick(path.slice(), out.written());
}
/// Those that were there when we ended, if it was on this bus.
pub fn itemsOn(app: *App, a: Allocator, bus: []const u8) []const [3][]const u8 {
    const path = sessionPath(app.env) orelse return &.{};
    const k = readAt(app, a, path, Items) orelse return &.{};
    return if (bus.len > 0 and std.mem.eql(u8, k.bus, bus)) k.items[0..@min(k.items.len, tray.most)] else &.{};
}

/// Writes what is due. `all`: everything, because we end.
pub fn step(app: *App, bus: []const u8, all: bool) void {
    const s = &app.notes;
    if (s.save_at) |at| if (all or app.time >= at) {
        s.save_at = null;
        save(app, bus) catch {};
    };
    // One that comes and goes all the time is written once a second.
    if (app.tray.moved and bus.len > 0 and (all or app.time >= app.tray.moved_at)) {
        app.tray.moved = false;
        app.tray.moved_at = app.time + std.time.ns_per_s;
        keepItems(app, bus) catch {};
    }
    if (s.heard_new or app.tray.heard_new) {
        s.heard_new = false;
        app.tray.heard_new = false;
        write(app.env, app.gpa, "heard.zon", Heard{ .notify = s.heard.items, .tray = app.tray.heard.items }) catch {};
    }
}

fn save(app: *App, bus: []const u8) !void {
    const s = &app.notes;
    var arena: std.heap.ArenaAllocator = .init(app.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var list: std.ArrayList(Kept.One) = .empty;
    for (s.all.items) |n| {
        // What was only for the moment is gone when we come back.
        if (n.transient) continue;
        const runs = try a.alloc([2]u16, n.body.runs.len);
        for (runs, n.body.runs) |*r, q| r.* = .{ q.end, @as(u8, @bitCast(q.look)) };
        const act: ?notify.Action = if (n.default) |d| (if (d.target == .number) null else d) else null;
        try list.append(a, .{
            .id = n.id,
            .app = n.app,
            .name = n.name,
            .said = n.said,
            .icon = n.icon,
            .foreign = n.foreign,
            .title = n.title.text,
            .body = n.body.text,
            .runs = runs,
            .links = n.body.links,
            .default = if (act) |d| d.key else null,
            .target = if (act) |d| (if (d.target == .words) d.target.words else null) else null,
            .at = n.at,
            .unread = n.unread,
            .sender = n.sender,
            .portal = if (n.portal) |p| .{ p.app, p.id } else null,
        });
    }
    try write(app.env, app.gpa, "notifications.zon", Kept{ .bus = bus, .next = s.next, .dot = s.dot, .notes = list.items });
}

/// What was there the last time. Gives back which bus it was on; from `a`.
pub fn load(app: *App, a: Allocator) []const u8 {
    if (read(app, a, "heard.zon", Heard)) |h| {
        for ([_][]const []const u8{ h.notify, h.tray }, [_]*std.ArrayList([]const u8){ &app.notes.heard, &app.tray.heard }) |from, to| for (from[0..@min(from.len, most_heard)]) |id| {
            if (id.len == 0 or id.len > 200) continue;
            const mine = app.gpa.dupe(u8, id) catch return "";
            to.append(app.gpa, mine) catch {
                app.gpa.free(mine);
                return "";
            };
        };
    }
    const k = read(app, a, "notifications.zon", Kept) orelse return "";
    const s = &app.notes;
    for (k.notes[0..@min(k.notes.len, notify.most)]) |o| {
        const n = Note.make(app.gpa) catch return "";
        fill(n, o, k.bus.len > 0) catch {
            n.destroy(app.gpa);
            continue;
        };
        if (s.find(n.id) != null) {
            n.destroy(app.gpa);
            continue;
        }
        s.all.append(app.gpa, n) catch {
            n.destroy(app.gpa);
            return "";
        };
    }
    s.next = @max(1, k.next);
    s.dot = k.dot and s.all.items.len > 0;
    return k.bus;
}

fn read(app: *App, a: Allocator, leaf: []const u8, comptime T: type) ?T {
    return readAt(app, a, pathOf(app.env, leaf) orelse return null, T);
}
fn readAt(app: *App, a: Allocator, path: sys.Path, comptime T: type) ?T {
    const bytes = private_file.readAlloc(a, path.z(), most_bytes, null) catch return null;
    const source = a.dupeSentinel(u8, bytes, 0) catch return null;
    @setEvalBranchQuota(4000);
    var wrong: std.zon.parse.Diagnostics = undefined;
    // A file nobody can read is as none.
    return std.zon.parse.fromSlice(T, .{ .gpa = app.gpa, .arena = a, .source = source, .diagnostics = &wrong }) catch null;
}

fn fill(n: *Note, o: Kept.One, known_bus: bool) !void {
    const a = n.arena.allocator();
    if (o.id == 0 or o.app.len == 0 or o.app.len > 256 or o.title.len > 1000 or o.body.len > 8000 or o.links.len > 31) return error.Bad;
    for ([_][]const u8{ o.app, o.name, o.title, o.body }) |w| if (!std.unicode.utf8ValidateSlice(w)) return error.Bad;
    const runs = try a.alloc(words_mod.Run, o.runs.len);
    var end: u16 = 0;
    for (runs, o.runs) |*r, q| {
        if (q[0] < end or q[0] > o.body.len or q[1] > 255) return error.Bad;
        end = q[0];
        r.* = .{ .end = q[0], .look = @bitCast(@as(u8, @intCast(q[1]))) };
        if (r.look.link > o.links.len) return error.Bad;
    }
    const links = try a.alloc([]const u8, o.links.len);
    for (links, o.links) |*l, q| {
        if (!words_mod.opens(q)) return error.Bad;
        l.* = try a.dupe(u8, q);
    }
    n.id = o.id;
    n.app = try a.dupe(u8, o.app);
    n.name = try a.dupe(u8, o.name);
    n.said = try a.dupe(u8, o.said);
    n.icon = try a.dupe(u8, o.icon);
    n.foreign = o.foreign;
    n.title = try words_mod.bold(a, try a.dupe(u8, o.title));
    n.body = .{ .text = try a.dupe(u8, o.body), .runs = runs, .links = links };
    if (o.default) |d| n.default = .{ .key = try a.dupe(u8, d), .target = if (o.target) |t| .{ .words = try a.dupe(u8, t) } else .none };
    n.at = o.at;
    n.unread = o.unread;
    if (known_bus) n.sender = try a.dupe(u8, o.sender);
    if (o.portal) |p| n.portal = .{ .app = try a.dupe(u8, p[0]), .id = try a.dupe(u8, p[1]) };
}
