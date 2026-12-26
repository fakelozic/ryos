//! The files used lately, from the list GTK and KDE programs keep: ~/.local/share/recently-used.xbel.
//! Only read, never written.

const std = @import("std");
const zui = @import("zui");
const apps = @import("apps.zig");
const away = @import("away.zig");
const trash = @import("shared").trash;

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
    const all = try parse(s, text);
    std.mem.sort(Entry, all, {}, struct {
        fn less(_: void, a: Entry, b: Entry) bool {
            return a.when > b.when;
        }
    }.less);
    const mounts = away.mounts(s) orelse return &.{};
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var out: std.ArrayList(Entry) = .empty;
    for (all) |e| {
        if (out.items.len == most) break;
        if ((try seen.getOrPut(s, e.path)).found_existing) continue;
        // Asking a server that has gone whether a file is there could take for ever.
        if (try away.leadsFar(s, mounts, e.path)) continue;
        const info = sys.stat(e.path, true) catch continue;
        if (info.kind != .file) continue;
        try out.append(arena, .{ .path = try arena.dupeSentinel(u8, e.path, 0), .when = e.when });
    }
    return out.items;
}

/// Every local file in the text, in its order. Takes what it can of a damaged one.
fn parse(arena: std.mem.Allocator, text: []const u8) error{OutOfMemory}![]Entry {
    var out: std.ArrayList(Entry) = .empty;
    var now: ?Entry = null;
    var at: usize = 0;
    while (std.mem.findScalarPos(u8, text, at, '<')) |start| {
        const rest = text[start..];
        if (std.mem.startsWith(u8, rest, "<!--")) {
            at = std.mem.findPos(u8, text, start, "-->") orelse break;
            continue;
        }
        if (std.mem.startsWith(u8, rest, "<![CDATA[")) {
            at = std.mem.findPos(u8, text, start, "]]>") orelse break;
            continue;
        }
        var tag: Tag = .{ .text = rest, .at = 1 };
        const name = std.mem.trimEnd(u8, tag.word(), "/");
        // Attributes first: a > inside one doesn't end the tag.
        var href: ?[]const u8 = null;
        var kind: []const u8 = "";
        var times: [3]?i64 = @splat(null);
        while (tag.next()) |a| {
            const key, const value = a;
            if (std.mem.eql(u8, key, "href")) href = value;
            if (std.mem.eql(u8, key, "type")) kind = value;
            // Which time counts: `modified`, as in GTK, which orders by it. The others stand in.
            for ([_][]const u8{ "modified", "visited", "added" }, &times) |k, *t| if (std.mem.eql(u8, key, k)) {
                t.* = seconds(value);
            };
        }
        at = start + tag.at;
        const starts = std.mem.eql(u8, name, "bookmark");
        if (starts or std.mem.eql(u8, name, "/bookmark")) {
            if (now) |e| try out.append(arena, e);
            now = null;
        }
        if (starts) if (try apps.fromUri(arena, try plain(arena, href orelse continue))) |path| {
            now = .{ .path = path, .when = times[0] orelse times[1] orelse times[2] orelse 0 };
        };
        // Some programs mark files that only they are to show; folders are no files.
        if (std.mem.eql(u8, name, "bookmark:private") or (std.mem.eql(u8, name, "mime:mime-type") and std.mem.eql(u8, kind, "inode/directory"))) now = null;
    }
    if (now) |e| try out.append(arena, e);
    return out.items;
}

const Tag = struct {
    text: []const u8,
    at: usize,

    /// Up to a space, `=`, `>` or `<`.
    fn word(t: *Tag) []const u8 {
        const from = t.at;
        while (t.at < t.text.len and std.mem.findScalar(u8, " \t\r\n=><", t.text[t.at]) == null) t.at += 1;
        return t.text[from..t.at];
    }

    /// The next attribute and its value as written, or null where the tag ends.
    fn next(t: *Tag) ?[2][]const u8 {
        while (true) {
            while (t.at < t.text.len and std.mem.findScalar(u8, " \t\r\n=", t.text[t.at]) != null) t.at += 1;
            const key = t.word();
            if (t.at >= t.text.len or t.text[t.at] == '>' or t.text[t.at] == '<') return null;
            while (t.at < t.text.len and std.mem.findScalar(u8, " \t\r\n=", t.text[t.at]) != null) t.at += 1;
            if (t.at >= t.text.len) return null;
            const quote = t.text[t.at];
            if (quote != '"' and quote != '\'') {
                if (key.len == 0) t.at += 1;
                continue;
            }
            const from = t.at + 1;
            const to = std.mem.findScalarPos(u8, t.text, from, quote) orelse {
                t.at = t.text.len;
                return null;
            };
            t.at = to + 1;
            return .{ key, t.text[from..to] };
        }
    }
};

/// `s` with its entities (&amp; &#38; &#x26;) written out.
pub fn plain(arena: std.mem.Allocator, s: []const u8) error{OutOfMemory}![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var rest = s;
    while (std.mem.findScalar(u8, rest, '&')) |i| {
        try out.appendSlice(arena, rest[0..i]);
        rest = rest[i..];
        const semi = std.mem.findScalar(u8, rest[0..@min(rest.len, 12)], ';') orelse 0;
        var buf: [4]u8 = undefined;
        const letter = if (semi > 1) entity(rest[1..semi], &buf) else null;
        try out.appendSlice(arena, letter orelse "&");
        rest = rest[if (letter != null) semi + 1 else 1..];
    }
    try out.appendSlice(arena, rest);
    return out.items;
}

fn entity(name: []const u8, buf: *[4]u8) ?[]const u8 {
    const named = [_][2][]const u8{ .{ "amp", "&" }, .{ "lt", "<" }, .{ "gt", ">" }, .{ "quot", "\"" }, .{ "apos", "'" } };
    for (named) |n| if (std.mem.eql(u8, name, n[0])) return n[1];
    const number = std.mem.cutPrefix(u8, name, "#") orelse return null;
    const c = if (std.mem.cutPrefix(u8, number, "x")) |hex| std.fmt.parseUnsigned(u21, hex, 16) else std.fmt.parseUnsigned(u21, number, 10);
    const len = std.unicode.utf8Encode(c catch return null, buf) catch return null;
    return buf[0..len];
}

/// "2026-12-13T03:53:42.825000Z" as seconds since 1970. Without a zone it counts as UTC.
fn seconds(s: []const u8) ?i64 {
    if (s.len < 19 or s[4] != '-' or s[7] != '-' or s[13] != ':' or s[16] != ':') return null;
    var n: [6]i64 = undefined;
    for (&n, [_][2]usize{ .{ 0, 4 }, .{ 5, 7 }, .{ 8, 10 }, .{ 11, 13 }, .{ 14, 16 }, .{ 17, 19 } }) |*x, r| x.* = std.fmt.parseUnsigned(u16, s[r[0]..r[1]], 10) catch return null;
    if (n[1] < 1 or n[1] > 12 or n[2] < 1 or n[2] > 31) return null;
    var t = trash.dayNumber(n[0], n[1], n[2]) * 86400 + n[3] * 3600 + n[4] * 60 + n[5];
    const zone = std.mem.trimStart(u8, s[19..], ".0123456789");
    if (zone.len >= 5 and (zone[0] == '+' or zone[0] == '-')) {
        const hours = std.fmt.parseUnsigned(i64, zone[1..3], 10) catch return null;
        const minutes = std.fmt.parseUnsigned(i64, zone[zone.len - 2 ..], 10) catch return null;
        const ahead = hours * 3600 + minutes * 60;
        t -= if (zone[0] == '+') ahead else -ahead;
    }
    return t;
}

const testing = std.testing;
const data_tests = @import("data_tests.zig");

test "recent: times" {
    try testing.expectEqual(0, seconds("1970-01-01T00:00:00Z").?);
    try testing.expectEqual(1_234_567_890, seconds("2009-02-13T23:31:30.123456Z").?);
    try testing.expectEqual(1_234_567_890, seconds("2009-02-14T01:01:30+01:30").?);
    try testing.expectEqual(1_234_567_890, seconds("2009-02-13T18:31:30-0500").?);
    for ([_][]const u8{ "", "yesterday", "2009-13-13T23:31:30Z", "2009-02-13 23h31m30", "+009-02-13T23:31:30Z", "2009-02-13T23:31:30+x" }) |s| if (seconds(s)) |t| try testing.expectEqual(1_234_567_890, t);
}

test "recent: newest first, only files that are there" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    const a = home.arena.allocator();
    try testing.expectEqual(0, (try read(a, home.env)).len);
    try testing.expectEqual(0, (try read(a, .empty)).len);
    for ([_][]const u8{ "a b&<%#.txt", "line\nbreak", "bad\xff", "ü", "private", "x", "folder/in" }) |f| _ = try home.file(f, "", 1);
    const p = home.path;
    const list = try a.print(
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
    _ = try home.file(".local/share/recently-used.xbel", list, 1);
    const got = try read(a, home.env);
    const want = [_][]const u8{ "line\nbreak", "ü", "a b&<%#.txt", "bad\xff", "x" };
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try testing.expectEqualStrings(try home.at(w), g.path);
    try testing.expectEqual(seconds("2026-01-05T00:00:00Z").?, got[2].when);
    try testing.expectEqualStrings(try home.at(".local/share/recently-used.xbel"), file(home.env).?.slice());

    // Cut off anywhere, or with bytes changed: something, and no crash.
    var rnd = std.Random.DefaultPrng.init(9);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (0..list.len) |n| {
        _ = arena.reset(.retain_capacity);
        _ = try parse(arena.allocator(), list[0..n]);
    }
    for (0..20_000) |_| {
        _ = arena.reset(.retain_capacity);
        const bad = try arena.allocator().dupe(u8, list);
        for (0..rnd.random().uintAtMost(usize, 8)) |_| {
            const signs = "<>\"'&;=/ -![x";
            bad[rnd.random().uintLessThan(usize, bad.len)] = if (rnd.random().boolean()) signs[rnd.random().uintLessThan(usize, signs.len)] else rnd.random().int(u8);
        }
        for (try parse(arena.allocator(), bad)) |e| try testing.expect(e.path.len > 0 and e.path[0] == '/' and std.mem.findScalar(u8, e.path, 0) == null);
    }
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
