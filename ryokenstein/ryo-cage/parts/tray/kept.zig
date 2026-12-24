//! What outlives the program: who is in the background, for as long as the session, and which apps ever were, for
//! Settings.

const std = @import("std");
const zui = @import("zui");
const line = @import("line");
const words = @import("words.zig");
const sys = zui.os.sys;
const private_file = zui.os.private_file;
const Allocator = std.mem.Allocator;

pub const most_heard = 64;
const most_bytes = 256 << 10;

/// Whoever is in the background, where they are on the bus: owner, path, and the name they gave.
pub const Place = [3][]const u8;
const Items = struct { bus: []const u8 = "", items: []const Place = &.{} };
const Heard = struct { heard: []const []const u8 = &.{} };
/// Where the panel kept them when it did this itself.
const Before = struct { tray: []const []const u8 = &.{} };

fn itemsPath(env: sys.Environ) ?sys.Path {
    const folder = line.place.folder(env) catch return null;
    return sys.Path.join(&.{ folder.slice(), "tray.zon" }) catch null;
}
fn statePath(env: sys.Environ, leaf: []const u8) ?sys.Path {
    const folder = (sys.appFolder(env, "XDG_STATE_HOME", ".local/state", "ryo") catch return null) orelse return null;
    return sys.Path.join(&.{ folder.slice(), leaf }) catch null;
}

fn write(gpa: Allocator, path: sys.Path, what: anytype) !void {
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    std.zon.stringify.serialize(what, .{ .whitespace = false }, &out.writer) catch return error.OutOfMemory;
    try sys.makePath(path.parent().?, 0o700);
    try private_file.replaceQuick(path.slice(), out.written());
}
fn read(comptime T: type, a: Allocator, path: ?sys.Path) ?T {
    const bytes = private_file.readAlloc(a, (path orelse return null).z(), most_bytes, null) catch return null;
    const source = a.dupeSentinel(u8, bytes, 0) catch return null;
    @setEvalBranchQuota(4000);
    var wrong: std.zon.parse.Diagnostics = undefined;
    // A file nobody can read is as none.
    return std.zon.parse.fromSlice(T, .{ .gpa = a, .arena = a, .source = source, .diagnostics = &wrong, .ignore_unknown_fields = true }) catch null;
}

pub fn keepItems(gpa: Allocator, env: sys.Environ, bus: []const u8, items: []const Place) !void {
    try write(gpa, itemsPath(env) orelse return, Items{ .bus = bus, .items = items });
}
/// Those that were there when we ended, if it was on this bus: on another one the same names are others.
pub fn itemsOn(a: Allocator, env: sys.Environ, bus: []const u8) []const Place {
    const k = read(Items, a, itemsPath(env)) orelse return &.{};
    return if (bus.len > 0 and std.mem.eql(u8, k.bus, bus)) k.items[0..@min(k.items.len, words.most)] else &.{};
}

pub fn keepHeard(gpa: Allocator, env: sys.Environ, heard: []const []const u8) !void {
    try write(gpa, statePath(env, "tray.zon") orelse return, Heard{ .heard = heard });
}
pub fn heardBefore(a: Allocator, env: sys.Environ) []const []const u8 {
    const all = if (read(Heard, a, statePath(env, "tray.zon"))) |h| h.heard else if (read(Before, a, statePath(env, "heard.zon"))) |b| b.tray else return &.{};
    return all[0..@min(all.len, most_heard)];
}
