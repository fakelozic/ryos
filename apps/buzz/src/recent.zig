//! The files used lately, from the list GTK and KDE programs keep: ~/.local/share/recently-used.xbel.
//! Written by every app that opens one (shared/recent.zig).

const std = @import("std");
const zui = @import("zui");
const away = @import("away.zig");
const list = @import("shared").recent.list;
/// A text of XML without its marks.
pub const plain = list.plain;

const sys = zui.os.sys;

pub const Entry = struct { path: [:0]const u8, when: i64 };

const most = 200;

/// Where the list is, to watch it.
pub fn file(env: sys.Environ) ?sys.Path {
    return sys.appFolder(env, "XDG_DATA_HOME", ".local/share", "recently-used.xbel") catch null;
}

/// Newest first, only files that exist, at most 200.
pub fn read(arena: std.mem.Allocator, env: sys.Environ) error{OutOfMemory}![]Entry {
    const path = file(env) orelse return &.{};
    // The list can be megabytes long.
    var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer scratch.deinit();
    const s = scratch.allocator();
    const text = zui.os.private_file.readAlloc(s, path.z(), 16 << 20, null) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else &.{};
    const all = try list.parse(s, text);
    std.mem.sort(list.Entry, all, {}, struct {
        fn less(_: void, a: list.Entry, b: list.Entry) bool {
            return a.when > b.when;
        }
    }.less);
    const mounts = away.mounts(s) orelse return &.{};
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var out: std.ArrayList(Entry) = .empty;
    for (all) |e| {
        if (out.items.len == most) break;
        // Some programs mark files that only they are to show; folders are no files.
        if (e.hidden) continue;
        if ((try seen.getOrPut(s, e.path)).found_existing) continue;
        // Asking a server that has gone whether a file is there could take for ever.
        if (try away.leadsFar(s, mounts, e.path)) continue;
        const info = sys.stat(e.path, true) catch continue;
        if (info.kind != .file) continue;
        try out.append(arena, .{ .path = try arena.dupeSentinel(u8, e.path, 0), .when = e.when });
    }
    return out.items;
}

const testing = std.testing;
const data_tests = @import("data_tests.zig");

test "recent: newest first, only files that are there" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    const a = home.arena.allocator();
    try testing.expectEqual(0, (try read(a, home.env)).len);
    try testing.expectEqual(0, (try read(a, .empty)).len);
    for ([_][]const u8{ "a b&<%#.txt", "line\nbreak", "bad\xff", "ü", "private", "x", "folder/in" }) |f| _ = try home.file(f, "", 1);
    const p = home.path;
    const text = try a.print(
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<xbel version="1.0" xmlns:bookmark="b" xmlns:mime="m">
        \\  <bookmark href="file://{s}/a%20b&amp;%3C%25%23.txt" added="2026-01-01T00:00:00Z" modified="2026-01-05T00:00:00.5Z" visited="2026-01-09T00:00:00Z">
        \\    <info><metadata owner="x"><mime:mime-type type="text/plain"/><bookmark:applications><bookmark:application name="A > B" exec="&apos;a %u&apos;"/></bookmark:applications></metadata></info>
        \\  </bookmark>
        \\  <bookmark visited='2026-01-07T00:00:00Z' added='2026-01-02T00:00:00Z' href='file://localhost{s}/line%0Abreak'/>
        \\  <!-- <bookmark href="file://{s}/x" modified="2026-02-01T00:00:00Z"/> -->
        \\  <bookmark href="file://{s}/bad%FF" added="2026-01-03T00:00:00Z"></bookmark>
        \\  <bookmark href="file://{s}/%C3%BC" modified="when?" added="2026-01-04T00:00:00Z"></bookmark>
        \\  <bookmark href="file://{s}/&#xFC;" modified="2026-01-06T00:00:00Z"></bookmark>
        \\  <bookmark href="file://{s}/private" modified="2026-01-30T00:00:00Z"><info><metadata><bookmark:private/></metadata></info></bookmark>
        \\  <bookmark href="file://{s}/folder" modified="2026-01-30T00:00:00Z"></bookmark>
        \\  <bookmark href="file://{s}/gone" modified="2026-01-30T00:00:00Z"></bookmark>
        \\  <bookmark href="https://example.org/a" modified="2026-01-30T00:00:00Z"></bookmark>
        \\  <bookmark href="file://elsewhere/a" modified="2026-01-30T00:00:00Z"></bookmark>
        \\  <bookmark modified="2026-01-30T00:00:00Z"></bookmark>
        \\  <bookmark href="file://{s}/x" modified="2026-01-02T00:00:00Z">
    , .{ p, p, p, p, p, p, p, p, p, p });
    _ = try home.file(".local/share/recently-used.xbel", text, 1);
    const got = try read(a, home.env);
    const want = [_][]const u8{ "line\nbreak", "ü", "a b&<%#.txt", "bad\xff", "x" };
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try testing.expectEqualStrings(try home.at(w), g.path);
    try testing.expectEqual(list.seconds("2026-01-05T00:00:00Z").?, got[2].when);
    try testing.expectEqualStrings(try home.at(".local/share/recently-used.xbel"), file(home.env).?.slice());
}

test "recent: at most 200" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    const a = home.arena.allocator();
    var w: std.Io.Writer.Allocating = .init(a);
    for (0..260) |n| {
        const path = try home.file(try a.print("{d}", .{n}), "", 1);
        try w.writer.print("<bookmark href=\"file://{s}\" modified=\"2026-01-01T{d:0>2}:{d:0>2}:00Z\"/>", .{ path, n / 60, n % 60 });
    }
    _ = try home.file(".local/share/recently-used.xbel", w.written(), 1);
    const got = try read(a, home.env);
    try testing.expectEqual(200, got.len);
    try testing.expectEqualStrings(try home.at("259"), got[0].path);
    try testing.expectEqualStrings(try home.at("60"), got[199].path);
}

test "recent: an app that opens a file is named as it names itself, without .desktop" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    const a = home.arena.allocator();
    _ = try home.file("a.txt", "", 1);
    const app: @import("apps.zig").App = .{ .id = "edit.desktop", .name = "Edit", .exec = "/usr/bin/true %F", .icon = "", .kinds = "", .terminal = false };
    try testing.expect(@import("apps.zig").open(testing.allocator, home.env, &app, &.{try home.at("a.txt")}, "text/plain", null));
    const text = try zui.os.private_file.readAlloc(a, file(home.env).?.z(), 1 << 20, null);
    try testing.expect(std.mem.find(u8, text, "name=\"edit\"") != null);
}
