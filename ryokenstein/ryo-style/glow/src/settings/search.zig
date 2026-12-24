//! The search: every row of every page by its name, by the words it is also known by, by what can be chosen
//! in it, and by its page. Only when nothing else is found, a small mistake in a word is
//! forgiven, and after that a word that fits nowhere, as long as at least half of them do.

const std = @import("std");
const pages = @import("pages.zig");
const state = @import("state.zig");
const Settings = state.Settings;
const Row = pages.Row;
const Allocator = std.mem.Allocator;

pub const Hit = struct {
    page: pages.Page,
    row: Row,
    rank: i32,
    /// The row is grey, or isn't there: this switch wakes it.
    owner: ?struct { id: state.Id, label: []const u8 } = null,
};

/// Words that say nothing about which row is meant.
const empty = [_][]const u8{ "turn", "off", "on", "change", "set", "the", "my", "please" };

pub fn find(s: *Settings, a: Allocator, typed: []const u8) ![]const Hit {
    const query = try clean(a, typed);
    if (query.len == 0) return &.{};
    var terms: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, query, ' ');
    while (it.next()) |w| if (!pages.has(&empty, w)) try terms.append(a, w);
    if (terms.items.len == 0) {
        it.reset();
        while (it.next()) |w| try terms.append(a, w);
    }
    var hits: std.ArrayList(Hit) = .empty;
    for (std.enums.values(How)) |how| {
        for (std.enums.values(pages.Page)) |page| {
            if (!pages.there(s, page)) continue;
            const groups = try pages.of(s, a, page);
            for (groups) |g| for (g.rows, 0..) |r, i| {
                if (r.kind == .head or r.kind == .note or r.label.len == 0) continue;
                const rank = try score(a, page, &r, query, terms.items, how) orelse continue;
                try hits.append(a, .{ .page = page, .row = r, .rank = rank, .owner = if (r.off or r.gone) ownerOf(groups, g.rows, i) else null });
            };
        }
        if (hits.items.len > 0) break;
    }
    // The best first; those as good as each other stay in the order of the pages.
    std.mem.sort(Hit, hits.items, {}, struct {
        fn less(_: void, x: Hit, y: Hit) bool {
            return x.rank > y.rank;
        }
    }.less);
    return hits.items;
}

/// The one it hangs under, or the first switch of the page.
fn ownerOf(groups: []const pages.Group, rows: []const Row, at: usize) @FieldType(Hit, "owner") {
    if (rows[at].sub) {
        var i = at;
        while (i > 0) {
            i -= 1;
            if (!rows[i].sub) return .{ .id = rows[i].id, .label = rows[i].label };
        }
    }
    for (groups) |g| for (g.rows) |r| if (r.kind == .toggle) return .{ .id = r.id, .label = r.label };
    return null;
}

const How = enum { exact, mistakes, most };

fn score(a: Allocator, page: pages.Page, r: *const Row, query: []const u8, terms: []const []const u8, how: How) !?i32 {
    const label = try clean(a, r.alone());
    var more: std.ArrayList(u8) = .empty;
    try more.print(a, "{s} {s} {s} ", .{ r.words, r.help, pages.title(page) });
    switch (r.kind) {
        .choice => |c| for (c.names) |n| try more.print(a, "{s} ", .{n}),
        // A list of hundreds says nothing about its row. Whoever types a town still finds the time zone.
        .select => |c| for (c.names) |n| try more.print(a, "{s} ", .{n}),
        .value => |v| try more.appendSlice(a, v),
        else => {},
    }
    const tags = try clean(a, more.items);
    const all = try a.print("{s} {s}", .{ label, tags });
    const joined = try a.dupe(u8, all);
    var n: usize = 0;
    for (all) |c| if (c != ' ') {
        joined[n] = c;
        n += 1;
    };
    var rank: i32 = if (std.mem.eql(u8, label, query)) 90 else 0;
    if (r.kind == .jump) rank -= 1;
    var missed: usize = 0;
    for (terms) |w| {
        const has = struct {
            fn has(x: []const u8, y: []const u8) bool {
                return std.mem.find(u8, x, y) != null;
            }
        }.has;
        rank += if (std.mem.startsWith(u8, label, w)) 12 else if (has(label, w)) 8 else if (has(tags, w)) 5 else if (has(joined[0..n], w)) 3 else if (how != .exact and anyNear(all, w)) 1 else if (how == .most) miss: {
            missed += 1;
            break :miss 0;
        } else return null;
    }
    if (missed * 2 > terms.len) return null;
    return rank;
}

fn anyNear(all: []const u8, w: []const u8) bool {
    var it = std.mem.splitScalar(u8, all, ' ');
    while (it.next()) |x| if (near(w, x)) return true;
    return false;
}
/// One letter too many, too few, wrong, or two in the wrong order.
fn near(a: []const u8, b: []const u8) bool {
    if (a.len < 4 or @max(a.len, b.len) - @min(a.len, b.len) > 1) return false;
    if (a.len > b.len) return b.len >= 4 and near(b, a);
    var i: usize = 0;
    while (i < a.len and a[i] == b[i]) i += 1;
    if (i == a.len) return true;
    if (std.mem.eql(u8, a[i + @intFromBool(a.len == b.len) ..], b[i + 1 ..])) return true;
    return i + 1 < a.len and i + 1 < b.len and a[i] == b[i + 1] and a[i + 1] == b[i] and std.mem.eql(u8, a[i + 2 ..], b[i + 2 ..]);
}

/// Small letters and numbers, one space between words; letters with marks lose them.
fn clean(a: Allocator, words: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < words.len) {
        const len = std.unicode.utf8ByteSequenceLength(words[i]) catch 1;
        const one = words[i..@min(words.len, i + len)];
        i += one.len;
        const c: u8 = if (one.len == 1) std.ascii.toLower(one[0]) else plain(std.unicode.utf8Decode(one) catch 0);
        if (std.ascii.isAlphanumeric(c)) {
            try out.append(a, c);
        } else if (one.len == 1 or c == ' ') if (out.items.len > 0 and out.items[out.items.len - 1] != ' ') try out.append(a, ' ');
    }
    return std.mem.trim(u8, out.items, " ");
}
/// The letter under the marks, for those of Latin-1. Something else divides words.
fn plain(c: u21) u8 {
    return switch (c) {
        0xc0...0xc5, 0xe0...0xe5 => 'a',
        0xc7, 0xe7 => 'c',
        0xc8...0xcb, 0xe8...0xeb => 'e',
        0xcc...0xcf, 0xec...0xef => 'i',
        0xd1, 0xf1 => 'n',
        0xd2...0xd6, 0xd8, 0xf2...0xf6, 0xf8 => 'o',
        0xd9...0xdc, 0xf9...0xfc => 'u',
        0x300...0x36f => 0,
        else => ' ',
    };
}

test "words are cleaned, and small mistakes forgiven" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("wi fi", try clean(a, "  Wi-Fi! "));
    try t.expectEqualStrings("1920 1080", try clean(a, "1920 × 1080"));
    try t.expectEqualStrings("uber", try clean(a, "Über"));
    for ([_]struct { []const u8, []const u8, bool }{ .{ "wallpaper", "walpaper", true }, .{ "keybaord", "keyboard", true }, .{ "sund", "sound", true }, .{ "mousee", "mouse", true }, .{ "abc", "abd", false }, .{ "panel", "paper", false }, .{ "mint", "mind", true }, .{ "wifi", "wifi", true } }) |c| {
        errdefer std.debug.print("{s} {s}\n", .{ c[0], c[1] });
        try t.expectEqual(c[2], near(c[0], c[1]));
    }
}
