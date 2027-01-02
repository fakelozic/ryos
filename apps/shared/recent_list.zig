//! The list of files used lately that the programs of a Linux desktop share: ~/.local/share/recently-used.xbel, in XML. Read, and
//! written the way GTK does. What others wrote in it stays as it is, to the letter.
//!
//! The very same file is in ryos (apps/shared/recent_list.zig) and in ryokenstein (ryo-cage/parts/recent/list.zig): any app on any
//! Linux could use it, so its place is zui. AFTER ZUI 0.5.0: put it there, and take both away.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A program that used the file.
pub const By = struct {
    name: []const u8,
    /// How it is started, as it says itself: "'gedit %u'".
    exec: []const u8,
    /// Seconds since 1970.
    when: i64,
};
pub const Entry = struct {
    path: [:0]const u8,
    /// When it was used last, in seconds since 1970.
    when: i64,
    by: []const By = &.{},
    /// A folder, or only for the programs it names.
    hidden: bool = false,
    /// Where it is in the text.
    from: usize,
    to: usize,
};

/// Every file of this computer in the text, in its order. Takes what it can of a damaged one.
pub fn parse(arena: Allocator, text: []const u8) error{OutOfMemory}![]Entry {
    var out: std.ArrayList(Entry) = .empty;
    var by: std.ArrayList(By) = .empty;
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
        var who: [2][]const u8 = .{ "", "" };
        var times: [3]?i64 = @splat(null);
        while (tag.next()) |a| {
            const key, const value = a;
            if (std.mem.eql(u8, key, "href")) href = value;
            if (std.mem.eql(u8, key, "type")) kind = value;
            for ([_][]const u8{ "name", "exec" }, &who) |k, *w| if (std.mem.eql(u8, key, k)) {
                w.* = value;
            };
            // Which time counts: `modified`, as in GTK, which orders by it. The others stand in.
            for ([_][]const u8{ "modified", "visited", "added" }, &times) |k, *t| if (std.mem.eql(u8, key, k)) {
                t.* = seconds(value);
            };
        }
        at = start + tag.at;
        const starts = std.mem.eql(u8, name, "bookmark");
        const ends = std.mem.eql(u8, name, "/bookmark");
        if (starts or ends) {
            if (now) |*e| {
                e.to = if (ends) @min(text.len, at + 1) else start;
                e.by = try by.toOwnedSlice(arena);
                try out.append(arena, e.*);
            }
            now = null;
            by.clearRetainingCapacity();
        }
        if (starts) if (try pathOf(arena, try plain(arena, href orelse continue))) |path| {
            now = .{ .path = path, .when = times[0] orelse times[1] orelse times[2] orelse 0, .from = start, .to = text.len };
        };
        if (now) |*e| {
            if (std.mem.eql(u8, name, "bookmark:application")) try by.append(arena, .{ .name = try plain(arena, who[0]), .exec = try plain(arena, who[1]), .when = times[0] orelse e.when });
            if (std.mem.eql(u8, name, "bookmark:private") or (std.mem.eql(u8, name, "mime:mime-type") and std.mem.eql(u8, kind, "inode/directory"))) e.hidden = true;
        }
    }
    if (now) |*e| {
        e.by = try by.toOwnedSlice(arena);
        try out.append(arena, e.*);
    }
    return out.items;
}

/// One that is to be written down.
pub const Use = struct {
    path: []const u8,
    /// What kind of file it is: "text/plain".
    kind: []const u8 = "application/octet-stream",
    /// The program: its .desktop file's name without the ending, and what starts it, without the file.
    app: []const u8,
    exec: []const u8,
    /// In microseconds since 1970.
    when: i64,
};
/// One without files.
pub const head =
    \\<?xml version="1.0" encoding="UTF-8"?>
    \\<xbel version="1.0"
    \\      xmlns:bookmark="http://www.freedesktop.org/standards/desktop-bookmarks"
    \\      xmlns:mime="http://www.freedesktop.org/standards/shared-mime-info"
    \\>
    \\</xbel>
    \\
;
/// No more than this, or the oldest go.
pub const most = 500;
/// One program said the same a moment ago, and the other one that took part in it says it too: this is no news.
const moment = 10;

/// The text with one more in it, or with that one as the newest. Null: nothing is to be changed, because it is there, or
/// because this is no such list, and then it isn't touched.
pub fn with(arena: Allocator, text_or_none: []const u8, use: Use) error{OutOfMemory}!?[]const u8 {
    const text = if (std.mem.trim(u8, text_or_none, " \t\r\n").len == 0) head else text_or_none;
    const close = std.mem.findLast(u8, text, "</xbel>") orelse return null;
    if (use.path.len == 0 or use.path[0] != '/' or use.app.len == 0) return null;
    const all = try parse(arena, text);
    var b: [3][40]u8 = undefined;
    const time = stamp(&b[0], use.when);
    var w: std.Io.Writer.Allocating = .init(arena);
    const out = &w.writer;
    const old = for (all) |*e| {
        if (std.mem.eql(u8, e.path, use.path)) break e;
    } else null;
    if (old) |e| if (!e.hidden) for (e.by) |q| if (std.mem.eql(u8, q.name, use.app) and @abs(@divFloor(use.when, std.time.us_per_s) - q.when) < moment) return null;
    // Of those that others used too, who they were.
    const block = if (old) |e| text[e.from..@min(e.to, close)] else "";
    // The oldest goes, if there is no room for another one.
    const oldest = if (old == null and all.len >= most) oldest: {
        var least = &all[0];
        for (all) |*e| if (e.when < least.when) {
            least = e;
        };
        break :oldest least;
    } else null;
    const gone = old orelse oldest;
    const line = if (gone) |e| std.mem.trimEnd(u8, text[0..e.from], " \t").len else close;
    (write: {
        const before = std.mem.trimEnd(u8, text[0..line], " \t");
        out.writeAll(before) catch |e| break :write e;
        if (gone) |e| {
            const to = @min(e.to, close);
            const after = text[to..close];
            // With its line.
            out.writeAll(if (std.mem.startsWith(u8, after, "\n")) after[1..] else after) catch |x| break :write x;
        }
        if (w.written().len > 0 and w.written()[w.written().len - 1] != '\n') out.writeByte('\n') catch |e| break :write e;
        out.writeAll("  <bookmark href=\"file://") catch |e| break :write e;
        escape(out, use.path) catch |e| break :write e;
        // When it came into the list stays.
        out.print("\" added=\"{s}\" modified=\"{s}\" visited=\"{s}\">\n    <info>\n      <metadata owner=\"http://freedesktop.org\">\n        <mime:mime-type type=\"", .{ valueOf(block, "added") orelse time, time, time }) catch |e| break :write e;
        mark(out, use.kind) catch |e| break :write e;
        out.writeAll("\"/>\n") catch |e| break :write e;
        if (partOf(block, "<bookmark:groups>", "</bookmark:groups>")) |g| out.print("        {s}\n", .{g}) catch |e| break :write e;
        out.writeAll("        <bookmark:applications>\n") catch |e| break :write e;
        var count: u32 = 1;
        var at: usize = 0;
        while (std.mem.findPos(u8, block, at, "<bookmark:application ")) |i| {
            var tag: Tag = .{ .text = block[i..], .at = "<bookmark:application".len };
            var name: []const u8 = "";
            var times: u32 = 1;
            while (tag.next()) |q| {
                if (std.mem.eql(u8, q[0], "name")) name = plain(arena, q[1]) catch "";
                if (std.mem.eql(u8, q[0], "count")) times = std.fmt.parseInt(u32, q[1], 10) catch 1;
            }
            at = @min(block.len, i + tag.at + 1);
            if (std.mem.eql(u8, name, use.app)) count = times +| 1 else if (std.mem.endsWith(u8, block[i..at], "/>")) out.print("          {s}\n", .{block[i..at]}) catch |e| break :write e;
        }
        out.writeAll("          <bookmark:application name=\"") catch |e| break :write e;
        mark(out, use.app) catch |e| break :write e;
        out.writeAll("\" exec=\"&apos;") catch |e| break :write e;
        mark(out, use.exec) catch |e| break :write e;
        out.print(" %u&apos;\" modified=\"{s}\" count=\"{d}\"/>\n        </bookmark:applications>\n      </metadata>\n    </info>\n  </bookmark>\n", .{ time, count }) catch |e| break :write e;
        out.writeAll(text[close..]) catch |e| break :write e;
    }) catch return error.OutOfMemory;
    return w.written();
}
/// An attribute of the first tag in `block`, as it is written there.
fn valueOf(block: []const u8, key: []const u8) ?[]const u8 {
    if (block.len == 0) return null;
    var tag: Tag = .{ .text = block, .at = 1 };
    _ = tag.word();
    while (tag.next()) |a| if (std.mem.eql(u8, a[0], key) and seconds(a[1]) != null) return a[1];
    return null;
}
fn partOf(text: []const u8, from: []const u8, to: []const u8) ?[]const u8 {
    const a = std.mem.find(u8, text, from) orelse return null;
    const b = std.mem.findPos(u8, text, a, to) orelse return null;
    return text[a .. b + to.len];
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
pub fn plain(arena: Allocator, s: []const u8) error{OutOfMemory}![]const u8 {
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
/// The other way round. Nothing in it can end the quotes it stands in.
fn mark(w: *std.Io.Writer, s: []const u8) std.Io.Writer.Error!void {
    for (s) |c| switch (c) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '"' => try w.writeAll("&quot;"),
        '\'' => try w.writeAll("&apos;"),
        0...31, 127 => try w.writeByte(' '),
        else => try w.writeByte(c),
    };
}

/// A path from an address such as file:///home/me/a%20b, or null when it isn't a file here.
fn pathOf(a: Allocator, s: []const u8) error{OutOfMemory}!?[:0]const u8 {
    var rest = std.mem.cutPrefix(u8, s, "file://") orelse return null;
    // file://host/path: only this computer's.
    if (!std.mem.startsWith(u8, rest, "/")) {
        rest = std.mem.cutPrefix(u8, rest, "localhost") orelse return null;
        if (!std.mem.startsWith(u8, rest, "/")) return null;
    }
    const out = try a.allocSentinel(u8, rest.len, 0);
    var n: usize = 0;
    var i: usize = 0;
    while (i < rest.len) : (n += 1) {
        out[n] = rest[i];
        i += 1;
        if (rest[i - 1] == '%' and i + 2 <= rest.len) if (std.fmt.parseInt(u8, rest[i..][0..2], 16)) |c| {
            out[n] = c;
            i += 2;
        } else |_| {};
        if (out[n] == 0) return null;
    }
    out[n] = 0;
    return out[0..n :0];
}
/// A path as in an address: letters, digits and a few signs stay, the rest becomes %20.
fn escape(w: *std.Io.Writer, path: []const u8) std.Io.Writer.Error!void {
    for (path) |c| {
        if (std.ascii.isAlphanumeric(c) or std.mem.findScalar(u8, "/-_.!~*()", c) != null) try w.writeByte(c) else try w.print("%{X:0>2}", .{c});
    }
}

/// "2026-12-13T03:53:42.825000Z" as seconds since 1970. Without a zone it counts as UTC.
pub fn seconds(s: []const u8) ?i64 {
    if (s.len < 19 or s[4] != '-' or s[7] != '-' or s[13] != ':' or s[16] != ':') return null;
    var n: [6]i64 = undefined;
    for (&n, [_][2]usize{ .{ 0, 4 }, .{ 5, 7 }, .{ 8, 10 }, .{ 11, 13 }, .{ 14, 16 }, .{ 17, 19 } }) |*x, r| x.* = std.fmt.parseUnsigned(u16, s[r[0]..r[1]], 10) catch return null;
    if (n[1] < 1 or n[1] > 12 or n[2] < 1 or n[2] > 31) return null;
    var t = dayOf(n[0], n[1], n[2]) * 86400 + n[3] * 3600 + n[4] * 60 + n[5];
    const zone = std.mem.trimStart(u8, s[19..], ".0123456789");
    if (zone.len >= 5 and (zone[0] == '+' or zone[0] == '-')) {
        const hours = std.fmt.parseUnsigned(i64, zone[1..3], 10) catch return null;
        const minutes = std.fmt.parseUnsigned(i64, zone[zone.len - 2 ..], 10) catch return null;
        const ahead = hours * 3600 + minutes * 60;
        t -= if (zone[0] == '+') ahead else -ahead;
    }
    return t;
}
/// So many days after the first of January 1970.
fn dayOf(year: i64, m: i64, d: i64) i64 {
    const y = if (m <= 2) year - 1 else year;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const doy = @divFloor(153 * (if (m > 2) m - 3 else m + 9) + 2, 5) + d - 1;
    return era * 146097 + yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy - 719468;
}
fn stamp(buf: []u8, us: i64) []const u8 {
    const t: u64 = @intCast(std.math.clamp(us, 0, 253402300799 * std.time.us_per_s));
    const e: std.time.epoch.EpochSeconds = .{ .secs = t / std.time.us_per_s };
    const day = e.getEpochDay().calculateYearDay();
    const m = day.calculateMonthDay();
    const c = e.getDaySeconds();
    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>6}Z", .{ day.year, m.month.numeric(), @as(u32, m.day_index) + 1, c.getHoursIntoDay(), c.getMinutesIntoHour(), c.getSecondsIntoMinute(), t % std.time.us_per_s }) catch unreachable;
}

const testing = std.testing;

test "times, both ways" {
    try testing.expectEqual(0, seconds("1970-01-01T00:00:00Z").?);
    try testing.expectEqual(1_234_567_890, seconds("2009-02-13T23:31:30.123456Z").?);
    try testing.expectEqual(1_234_567_890, seconds("2009-02-14T01:01:30+01:30").?);
    try testing.expectEqual(1_234_567_890, seconds("2009-02-13T18:31:30-0500").?);
    for ([_][]const u8{ "", "yesterday", "2009-13-13T23:31:30Z", "2009-02-13 23h31m30", "+009-02-13T23:31:30Z", "2009-02-13T23:31:30+x" }) |s| if (seconds(s)) |t| try testing.expectEqual(1_234_567_890, t);
    var b: [40]u8 = undefined;
    try testing.expectEqualStrings("2009-02-13T23:31:30.000007Z", stamp(&b, 1_234_567_890_000_007));
}

const sample =
    \\<?xml version="1.0" encoding="UTF-8"?>
    \\<xbel version="1.0" xmlns:bookmark="b" xmlns:mime="m">
    \\  <bookmark href="file:///h/a%20b&amp;%3C.txt" added="2026-01-01T00:00:00Z" modified="2026-01-05T00:00:00.5Z" visited="2026-01-09T00:00:00Z">
    \\    <info><metadata owner="x"><mime:mime-type type="text/plain"/><bookmark:groups><bookmark:group>G</bookmark:group></bookmark:groups><bookmark:applications><bookmark:application name="A &gt; B" exec="&apos;a %u&apos;" modified="2026-01-05T00:00:00Z" count="3"/></bookmark:applications></metadata></info>
    \\  </bookmark>
    \\  <bookmark href="https://example.org/a" modified="2026-01-30T00:00:00Z"></bookmark>
    \\  <!-- <bookmark href="file:///h/x" modified="2026-02-01T00:00:00Z"/> -->
    \\  <bookmark href="file:///h/private" modified="2026-01-30T00:00:00Z"><info><metadata><bookmark:private/></metadata></info></bookmark>
    \\</xbel>
    \\
;

test "one is added, used again by another program, and what others wrote stays" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const at = seconds("2026-03-01T00:00:00Z").? * std.time.us_per_s;
    // A list that isn't there yet.
    const first = (try with(a, "", .{ .path = "/h/ü \"1\".txt", .kind = "text/plain", .app = "folio", .exec = "folio", .when = at })).?;
    const one = try parse(a, first);
    try testing.expectEqual(1, one.len);
    try testing.expectEqualStrings("/h/ü \"1\".txt", one[0].path);
    try testing.expectEqualStrings("folio", one[0].by[0].name);
    try testing.expectEqualStrings("'folio %u'", one[0].by[0].exec);
    try testing.expectEqual(@divExact(at, std.time.us_per_s), one[0].when);
    // The same again a moment later is no news; later it is.
    const again: Use = .{ .path = "/h/ü \"1\".txt", .app = "folio", .exec = "folio", .when = at + 3 * std.time.us_per_s };
    try testing.expectEqual(null, try with(a, first, again));
    var later = again;
    later.when += std.time.us_per_hour;
    const second = (try with(a, first, later)).?;
    try testing.expectEqual(1, (try parse(a, second)).len);
    try testing.expect(std.mem.find(u8, second, "count=\"2\"") != null);

    const next = (try with(a, sample, .{ .path = "/h/a b&<.txt", .kind = "text/plain", .app = "folio", .exec = "folio", .when = at })).?;
    const all = try parse(a, next);
    try testing.expectEqual(2, all.len);
    const e = all[1];
    try testing.expectEqualStrings("/h/a b&<.txt", e.path);
    try testing.expectEqual(2, e.by.len);
    try testing.expectEqualStrings("A > B", e.by[0].name);
    for ([_][]const u8{ "added=\"2026-01-01T00:00:00Z\"", "<bookmark:group>G</bookmark:group>", "count=\"3\"", "https://example.org/a", "<!-- <bookmark", "<bookmark:private/>", "xmlns:bookmark=\"b\"" }) |words| try testing.expectEqual(1, std.mem.count(u8, next, words));
    // All but the one that moved is there to the letter.
    try testing.expect(std.mem.startsWith(u8, next, sample[0..std.mem.find(u8, sample, "  <bookmark ").?]));
    try testing.expect(std.mem.endsWith(u8, next, "  </bookmark>\n</xbel>\n"));
    // What is no such list isn't touched.
    for ([_][]const u8{ "words", "<xbel>", "{}" }) |bad| try testing.expectEqual(null, try with(a, bad, again));
}

test "the oldest goes when there are too many" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w: std.Io.Writer.Allocating = .init(a);
    try w.writer.writeAll("<xbel>\n");
    for (0..most) |n| try w.writer.print("  <bookmark href=\"file:///{d}\" modified=\"2026-01-{d:0>2}T{d:0>2}:{d:0>2}:00Z\"></bookmark>\n", .{ n, 2 + (n + 7) % most / 1440, (n + 7) % most / 60 % 24, (n + 7) % most % 60 });
    try w.writer.writeAll("</xbel>");
    const next = (try with(a, w.written(), .{ .path = "/new", .app = "a", .exec = "a", .when = std.time.us_per_week * 3000 })).?;
    const all = try parse(a, next);
    try testing.expectEqual(most, all.len);
    try testing.expectEqualStrings("/new", all[most - 1].path);
    for (all) |e| try testing.expect(!std.mem.eql(u8, e.path, "/493"));
}

test "a damaged one gives what it can, and is never made worse" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rnd = std.Random.DefaultPrng.init(9);
    for (0..sample.len) |n| {
        _ = arena.reset(.retain_capacity);
        _ = try parse(a, sample[0..n]);
    }
    for (0..20_000) |_| {
        _ = arena.reset(.retain_capacity);
        const bad = try a.dupe(u8, sample);
        for (0..rnd.random().uintAtMost(usize, 8)) |_| {
            const signs = "<>\"'&;=/ -![x";
            bad[rnd.random().uintLessThan(usize, bad.len)] = if (rnd.random().boolean()) signs[rnd.random().uintLessThan(usize, signs.len)] else rnd.random().int(u8);
        }
        for (try parse(a, bad)) |e| try testing.expect(e.path.len > 0 and e.path[0] == '/' and std.mem.findScalar(u8, e.path, 0) == null and e.from < e.to and e.to <= bad.len);
        const next = try with(a, bad, .{ .path = "/h/new", .app = "a", .exec = "a", .when = 5 }) orelse continue;
        const last = std.mem.findLast(u8, next, "</xbel>").?;
        try testing.expect(std.mem.endsWith(u8, next[0..last], "</bookmark>\n"));
    }
}
