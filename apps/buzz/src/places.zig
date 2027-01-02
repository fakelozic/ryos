//! What the side pane lists: home and the folders in it the desktop has names for, the files used
//! last and the starred ones, the trash, and the disks.

const std = @import("std");
const fs = @import("shared").fs;
const list = @import("list.zig");
const Pin = @import("pinned.zig").Pin;
const trash_mod = @import("shared").trash;
const Group = @import("layout.zig").Group;
const Symbol = @import("shared").signs.Name;
const Drive = @import("drives.zig").Drive;

const linux = std.os.linux;

pub const Place = struct {
    name: []const u8,
    path: []const u8,
    symbol: Symbol,
    group: Group,
    /// The names of its icon where it is a folder among others.
    icon: []const []const u8 = &.{},
    /// And in the side pane, where it is something else there.
    looks: []const []const u8 = &.{},
    /// Its disk and number there: the same folder by another path is the same place.
    id: ?Id = null,
    /// How it is remembered as hidden; null: it always shows.
    own: ?Own = null,
    /// The drive it is. One that isn't open has its address as `path`.
    drive: ?Drive = null,
};

const hard: []const []const u8 = &.{ "drive-harddisk", "drive-harddisk-system" };

/// The places that can be hidden.
pub const Own = enum { recent, starred, desktop, documents, downloads, pictures, music, videos };
pub const Hidden = std.EnumSet(Own);

pub const Id = struct { dev: u64, ino: u64 };

/// The most places there can be; more disks than this are left out.
pub const most = 48;
/// And so many of them are pinned ones.
const most_pins = 16;

/// Which folder `path` really is; null when there is none.
pub fn idOf(path: []const u8) ?Id {
    var buf: [linux.PATH_MAX]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{path}, 0) catch return null;
    const i = fs.infoAt(linux.AT.FDCWD, z, 0) catch return null;
    return if (i.isDir()) .{ .dev = i.dev, .ino = i.ino } else null;
}

/// The place that has this very path. No disk is asked.
pub fn named(places: []const Place, path: []const u8) ?usize {
    for (places, 0..) |p, i| if (std.mem.eql(u8, p.path, path)) return i;
    return null;
}
/// The place that is the folder `path`.
pub fn find(places: []const Place, path: []const u8) ?usize {
    if (named(places, path)) |i| return i;
    if (list.isVirtual(path)) return null;
    const id = idOf(path) orelse return null;
    for (places, 0..) |p, i| if (p.id) |o| if (std.meta.eql(o, id)) return i;
    return null;
}

/// All of them, for the person whose home and config folder these are. `mounts` are the folders
/// disks are mounted on, `drives` those the disk service knows, `pins` the folders that are pinned. Those `hidden` are
/// left out.
pub fn all(a: std.mem.Allocator, home: []const u8, config: []const u8, mounts: []const [:0]const u8, drives: []const Drive, pins: []const Pin, hidden: Hidden) error{OutOfMemory}![]const Place {
    var out: std.ArrayList(Place) = .empty;
    try out.append(a, .{ .name = "Home", .path = home, .symbol = .home, .group = .mine, .icon = &.{ "user-home", "folder-home", "folder" }, .id = idOf(home) });
    if (!hidden.contains(.recent)) try out.append(a, .{ .name = "Recent", .path = list.recent_path, .symbol = .recent, .group = .mine, .looks = &.{ "folder-recent", "document-open-recent" }, .own = .recent });
    if (!hidden.contains(.starred)) try out.append(a, .{ .name = "Starred", .path = list.starred_path, .symbol = .star, .group = .mine, .looks = &.{ "folder-favorites", "folder-starred", "starred" }, .own = .starred });
    const above = out.items.len;
    const Known = struct { []const u8, []const u8, Symbol, []const []const u8, Own };
    const known = [_]Known{
        .{ "DESKTOP", "Desktop", .desktop, &.{ "user-desktop", "folder" }, .desktop },
        .{ "DOCUMENTS", "Documents", .documents, &.{ "folder-documents", "folder" }, .documents },
        .{ "DOWNLOAD", "Downloads", .downloads, &.{ "folder-download", "folder" }, .downloads },
        .{ "PICTURES", "Pictures", .pictures, &.{ "folder-pictures", "folder" }, .pictures },
        .{ "MUSIC", "Music", .music, &.{ "folder-music", "folder" }, .music },
        .{ "VIDEOS", "Videos", .videos, &.{ "folder-videos", "folder" }, .videos },
    };
    const own = trash_mod.readWhole(a, try a.printSentinel("{s}/user-dirs.dirs", .{config}, 0)) orelse "";
    for (known) |k| {
        var path: []const u8 = try a.print("{s}/{s}", .{ home, k[1] });
        var lines = std.mem.tokenizeScalar(u8, own, '\n');
        while (lines.next()) |line| {
            const rest = std.mem.cutPrefix(u8, line, try a.print("XDG_{s}_DIR=\"", .{k[0]})) orelse continue;
            const value = std.mem.sliceTo(rest, '"');
            if (std.mem.cutPrefix(u8, value, "$HOME")) |r| path = try a.print("{s}{s}", .{ home, r }) else if (value.len > 0 and value[0] == '/') path = value;
        }
        if (!hidden.contains(k[4])) try add(a, &out, std.mem.trimEnd(u8, path, "/"), k[2], .folders, k[3], k[4]);
    }
    // One that has a place already needs no second one.
    var pinned: std.ArrayList(Place) = .empty;
    for (pins) |p| {
        if (pinned.items.len == most_pins) break;
        const n = out.items.len;
        try add(a, &out, p.path, .folder, .pinned, &.{"folder"}, null);
        if (out.items.len == n) continue;
        var one = out.pop().?;
        one.name = p.name;
        const twice = for (pinned.items) |q| {
            if (std.meta.eql(q.id, one.id)) break true;
        } else false;
        if (!twice) try pinned.append(a, one);
    }
    try out.insertSlice(a, above, pinned.items);
    try out.append(a, .{ .name = "Trash", .path = list.trash_path, .symbol = .trash, .group = .work, .looks = &.{"user-trash"} });
    for (drives) |*d| if (out.items.len + 1 < most) {
        const symbol: Symbol, const looks: []const []const u8 = switch (d.kind) {
            .usb => .{ .usb, &.{ "drive-removable-media-usb", "drive-removable-media", "drive-harddisk" } },
            .card => .{ .card, &.{ "media-flash-sd-mmc", "media-flash", "drive-removable-media" } },
            .disc => .{ .disc, &.{ "media-optical", "drive-optical" } },
            .disk => .{ .disk, hard },
            .phone => .{ .phone, &.{ "phone", "smartphone" } },
        };
        const path = d.path orelse try d.address(a);
        try out.append(a, .{ .name = d.name, .path = path, .symbol = symbol, .group = .disks, .icon = &.{"folder"}, .looks = looks, .id = if (d.path != null and d.kind != .phone) idOf(path) else null, .drive = d.* });
    };
    // The others: what somebody mounted by hand.
    for (mounts) |m| if (out.items.len + 1 < most) for ([_][]const u8{ "/run/media/", "/media/", "/mnt/" }) |p| if (std.mem.startsWith(u8, m, p)) {
        const n = out.items.len;
        try add(a, &out, m, .disk, .disks, &.{"folder"}, null);
        for (out.items[n..]) |*x| x.looks = hard;
    };
    try out.append(a, .{ .name = "Local Disk", .path = "/", .symbol = .disk, .group = .disks, .looks = hard, .id = idOf("/") });
    return out.items;
}

/// Adds the folder `path` if there is one that isn't a place already.
fn add(a: std.mem.Allocator, out: *std.ArrayList(Place), path: []const u8, symbol: Symbol, group: Group, icon: []const []const u8, own: ?Own) !void {
    const id = idOf(path) orelse return;
    for (out.items) |p| if (std.mem.eql(u8, p.path, path) or p.id != null and std.meta.eql(p.id.?, id)) return;
    try out.append(a, .{ .name = fs.baseName(path), .path = path, .symbol = symbol, .group = group, .icon = icon, .id = id, .own = own });
}
