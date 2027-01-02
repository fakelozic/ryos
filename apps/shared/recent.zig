//! Writes down that a file was opened, in the list all programs of a Linux desktop share (recent_list.zig). Files shows it under
//! Recent, and the desktop in the menu of an app's icon.

const std = @import("std");
const zui = @import("zui");
pub const list = @import("recent_list.zig");
const sys = zui.os.sys;
const files = zui.os.private_file;

const most_text = 16 << 20;

/// The program that opens it: its .desktop file's name without the ending, and the line that starts it.
pub const App = struct { id: []const u8, exec: []const u8 };

/// Where the list is.
pub fn where(env: sys.Environ) ?sys.Path {
    return sys.appFolder(env, "XDG_DATA_HOME", ".local/share", "recently-used.xbel") catch null;
}

/// `paths`: from / on. `kind`: what they are, "text/plain". It is no trouble if it can't be written down: the file is open.
pub fn add(gpa: std.mem.Allocator, env: sys.Environ, app: App, paths: []const []const u8, kind: []const u8) void {
    write(gpa, env, app, paths, kind) catch {};
}
fn write(gpa: std.mem.Allocator, env: sys.Environ, app: App, paths: []const []const u8, kind: []const u8) !void {
    const at = where(env) orelse return;
    if (!wanted(env)) return;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const before = files.readAlloc(a, at.z(), most_text, null) catch |err| switch (err) {
        error.NotFound => "",
        // There is one that can't be read: it isn't ours to throw away.
        else => return err,
    };
    var words = std.mem.tokenizeScalar(u8, app.exec, ' ');
    const exec = std.fs.path.basename(std.mem.trim(u8, words.next() orelse app.id, "\""));
    var text = before;
    // Many at once are seldom meant one by one.
    for (paths[0..@min(paths.len, 20)]) |p| if (try list.with(a, text, .{ .path = p, .kind = kind, .app = app.id, .exec = if (std.mem.eql(u8, exec, "flatpak")) app.exec[0 .. std.mem.find(u8, app.exec, " @@") orelse app.exec.len] else exec, .when = @intCast(sys.wallNs() / std.time.ns_per_us) })) |next| {
        text = next;
    };
    if (text.ptr == before.ptr) return;
    if (at.parent()) |folder| try sys.makePath(folder, 0o700);
    try files.replace(at.slice(), text);
}

/// Whether a person wants that at all. It is said where KDE has it, `UseRecent` in `kdeglobals`: what is in their own file counts
/// before what the desktop says. RyOS writes the same (Settings › Privacy).
fn wanted(env: sys.Environ) bool {
    const name = "kdeglobals";
    if (sys.appFolder(env, "XDG_CONFIG_HOME", ".config", name) catch null) |at| if (said(at)) |yes| return yes;
    var dirs = std.mem.tokenizeScalar(u8, env.get("XDG_CONFIG_DIRS") orelse "/etc/xdg", ':');
    while (dirs.next()) |dir| if (sys.Path.join(&.{ dir, name })) |at| {
        if (said(at)) |yes| return yes;
    } else |_| {};
    return true;
}
/// Null: nothing is said about it there.
fn said(at: sys.Path) ?bool {
    var buf: [64 << 10]u8 = undefined;
    const text = files.read(at.z(), &buf) catch return null;
    var here = false;
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        if (line[0] == '[') {
            here = std.mem.eql(u8, std.mem.trimEnd(u8, line, " \t"), "[RecentDocuments]");
        } else if (here) {
            const key, const value = std.mem.cutScalar(u8, line, '=') orelse continue;
            if (std.mem.eql(u8, std.mem.trim(u8, key, " \t"), "UseRecent")) return !std.ascii.eqlIgnoreCase(std.mem.trim(u8, value, " \t"), "false");
        }
    }
    return null;
}

test {
    _ = list;
}

test "who doesn't want it isn't written down, and their own word counts before the desktop's" {
    const t = std.testing;
    const dir = try files.testing_dir.make("ryos-recent-wanted");
    defer files.testing_dir.removeTree(dir.slice()) catch {};
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const block = [_:null]?[*:0]const u8{
        (try a.printSentinel("XDG_DATA_HOME={s}/data", .{dir.slice()}, 0)).ptr,
        (try a.printSentinel("XDG_CONFIG_HOME={s}/mine", .{dir.slice()}, 0)).ptr,
        (try a.printSentinel("XDG_CONFIG_DIRS={s}/looks:/etc/xdg", .{dir.slice()}, 0)).ptr,
    };
    const env: sys.Environ = .{ .block = &block };
    const app: App = .{ .id = "folio", .exec = "folio" };
    const off = "[General]\nUseRecent=true\n\n[RecentDocuments]\nUseRecent=false\n";
    const looks, const mine = .{ try sys.Path.join(&.{ dir.slice(), "looks" }), try sys.Path.join(&.{ dir.slice(), "mine" }) };
    for ([_]sys.Path{ looks, mine }) |folder| try sys.makePath(folder.slice(), 0o700);
    try files.replace((try sys.Path.join(&.{ looks.slice(), "kdeglobals" })).slice(), off);
    add(t.allocator, env, app, &.{"/h/a.txt"}, "text/plain");
    try t.expectError(error.NotFound, sys.stat(where(env).?.z(), true));
    try files.replace((try sys.Path.join(&.{ mine.slice(), "kdeglobals" })).slice(), "[RecentDocuments]\nUseRecent=true\n");
    add(t.allocator, env, app, &.{"/h/a.txt"}, "text/plain");
    _ = try sys.stat(where(env).?.z(), true);
}

test "a file that was opened is in the list, and a list that can't be read stays" {
    const t = std.testing;
    const dir = try files.testing_dir.make("ryos-recent");
    defer files.testing_dir.removeTree(dir.slice()) catch {};
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const block = [_:null]?[*:0]const u8{(try a.printSentinel("XDG_DATA_HOME={s}/new", .{dir.slice()}, 0)).ptr};
    const env: sys.Environ = .{ .block = &block };
    add(t.allocator, env, .{ .id = "folio", .exec = "/usr/bin/folio %F" }, &.{ "/h/a.txt", "/h/b.txt" }, "text/plain");
    add(t.allocator, env, .{ .id = "org.x.Y", .exec = "flatpak run org.x.Y @@u %u @@" }, &.{"/h/a.txt"}, "text/plain");
    const at = where(env).?;
    const all = try list.parse(a, try files.readAlloc(a, at.z(), most_text, null));
    try t.expectEqual(2, all.len);
    try t.expectEqualStrings("/h/a.txt", all[1].path);
    try t.expectEqual(2, all[1].by.len);
    try t.expectEqualStrings("'folio %u'", all[1].by[0].exec);
    try t.expectEqualStrings("'flatpak run org.x.Y %u'", all[1].by[1].exec);
    try files.replace(at.slice(), "something else");
    add(t.allocator, env, .{ .id = "folio", .exec = "folio" }, &.{"/h/c.txt"}, "text/plain");
    try t.expectEqualStrings("something else", try files.readAlloc(a, at.z(), most_text, null));
}
