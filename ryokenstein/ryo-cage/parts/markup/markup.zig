//! The words of a message, as an app sends them. Bold, italic, underlined and links are read; everything
//! else is shown as it is, and nothing in it is believed.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// How a part of the words looks. `link` counts from 1; 0 is none.
pub const Look = packed struct(u8) { bold: bool = false, italic: bool = false, under: bool = false, link: u5 = 0 };

/// Ends at `end`, and begins where the one before it ended.
pub const Run = struct { end: u16, look: Look };

pub const Words = struct {
    text: []const u8 = "",
    runs: []const Run = &.{},
    links: []const []const u8 = &.{},
};

const most_links = 16;
/// So many letters all links of a message may have together.
const most_link_bytes = 4000;
const most_runs = 128;
/// As zui ends words it had to cut.
const ellipsis = "\u{2026}";

/// Reads one text. All that is given back comes from `a`. `most`: so many bytes are kept.
pub fn read(a: Allocator, raw: []const u8, most: u16) error{OutOfMemory}!Words {
    var r: Reading = .{ .a = a, .most = most };
    var i: usize = 0;
    while (i < raw.len and !r.full) {
        switch (raw[i]) {
            '<' => if (tag(raw[i..])) |t| {
                if (try r.tagged(t)) {
                    i += t.len;
                    continue;
                }
            },
            '&' => if (entity(raw[i..])) |e| {
                try r.letter(e.code);
                i += e.len;
                continue;
            },
            else => {},
        }
        const c = one(raw[i..]);
        try r.letter(c.code);
        i += c.len;
    }
    return r.done(i < raw.len);
}

/// One line without anything in it.
pub fn plain(a: Allocator, raw: []const u8, most: u16) error{OutOfMemory}![]const u8 {
    var r: Reading = .{ .a = a, .most = most, .lines = false };
    var i: usize = 0;
    while (i < raw.len and !r.full) {
        const c = one(raw[i..]);
        try r.letter(c.code);
        i += c.len;
    }
    return (try r.done(i < raw.len)).text;
}

/// Words without marks in them, but with their lines.
pub fn shown(a: Allocator, raw: []const u8, most: u16) error{OutOfMemory}!Words {
    var r: Reading = .{ .a = a, .most = most };
    var i: usize = 0;
    while (i < raw.len and !r.full) {
        const c = one(raw[i..]);
        try r.letter(c.code);
        i += c.len;
    }
    return r.done(i < raw.len);
}

/// All of it bold: a title.
pub fn bold(a: Allocator, words: []const u8) error{OutOfMemory}!Words {
    const runs = try a.alloc(Run, 1);
    runs[0] = .{ .end = @intCast(words.len), .look = .{ .bold = true } };
    return .{ .text = words, .runs = runs };
}

pub const Letter = struct { code: u21, len: usize };

/// The next letter; a byte that belongs to none is a letter of its own.
pub fn one(s: []const u8) Letter {
    const bad: Letter = .{ .code = 0xfffd, .len = 1 };
    const len = std.unicode.utf8ByteSequenceLength(s[0]) catch return bad;
    if (len > s.len) return bad;
    return .{ .code = std.unicode.utf8Decode(s[0..len]) catch return bad, .len = len };
}

const Reading = struct {
    a: Allocator,
    most: u16,
    lines: bool = true,
    out: std.ArrayList(u8) = .empty,
    runs: std.ArrayList(Run) = .empty,
    links: std.ArrayList([]const u8) = .empty,
    link_bytes: usize = 0,
    now: Look = .{},
    /// So deep in each.
    bold: u16 = 0,
    italic: u16 = 0,
    under: u16 = 0,
    /// A space or a new line that shows once something follows.
    gap: enum { none, space, line } = .none,
    full: bool = false,

    fn letter(r: *Reading, code: u21) !void {
        switch (code) {
            '\n', 0x2028, 0x2029 => {
                r.gap = if (r.lines) .line else if (r.gap == .none) .space else r.gap;
                return;
            },
            ' ', '\t' => {
                // Spaces in a row are one: a line can't be pushed out of sight with them.
                if (r.gap == .none) r.gap = .space;
                return;
            },
            // What can't be seen, and what turns the direction of the words after it round.
            0...8, 0xb...0x1f, 0x7f...0x9f, 0x200b, 0x202a...0x202e, 0x2060...0x206f, 0xfeff, 0xfff9...0xfffb => return,
            else => {},
        }
        var b: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(code, &b) catch return;
        const gap = r.gap != .none and r.out.items.len > 0;
        if (r.out.items.len + n + @intFromBool(gap) > r.most) {
            r.full = true;
            return;
        }
        if (gap) {
            // It looks as both sides of it do: a line under words begins and ends with them.
            const was = r.runs.items[r.runs.items.len - 1].look;
            try r.put(if (r.gap == .line) "\n" else " ", .{
                .bold = was.bold and r.now.bold,
                .italic = was.italic and r.now.italic,
                .under = was.under and r.now.under,
                .link = if (was.link == r.now.link) was.link else 0,
            });
        }
        r.gap = .none;
        try r.put(b[0..n], r.now);
    }
    fn put(r: *Reading, words: []const u8, as: Look) !void {
        try r.out.appendSlice(r.a, words);
        const end: u16 = @intCast(r.out.items.len);
        const last = r.runs.items.len;
        if (last > 0 and (r.runs.items[last - 1].look == as or last == most_runs)) {
            r.runs.items[last - 1].end = end;
        } else try r.runs.append(r.a, .{ .end = end, .look = as });
    }

    /// False: it isn't one that counts here.
    fn tagged(r: *Reading, t: Tag) !bool {
        const is = std.ascii.eqlIgnoreCase;
        for ([_][]const []const u8{ &.{ "b", "strong" }, &.{ "i", "em" }, &.{"u"} }, [_]*u16{ &r.bold, &r.italic, &r.under }) |names, deep| for (names) |n| if (is(t.name, n)) {
            deep.* = if (t.close) deep.* -| 1 else deep.* +| 1;
            r.now.bold = r.bold > 0;
            r.now.italic = r.italic > 0;
            r.now.under = r.under > 0;
            return true;
        };
        if (is(t.name, "br")) {
            try r.letter('\n');
            return true;
        }
        if (is(t.name, "a")) {
            r.now.link = 0;
            if (t.close or r.links.items.len == most_links) return true;
            const to = try address(r.a, value(t.rest, "href") orelse return true) orelse return true;
            r.link_bytes += to.len;
            if (r.link_bytes > most_link_bytes) return true;
            try r.links.append(r.a, to);
            r.now.link = @intCast(r.links.items.len);
            return true;
        }
        if (is(t.name, "img")) {
            // The words that stand for it.
            var rest = value(t.rest, "alt") orelse return true;
            while (rest.len > 0) {
                const e: Letter = if (rest[0] == '&') entity(rest) orelse one(rest) else one(rest);
                try r.letter(e.code);
                rest = rest[e.len..];
            }
            return true;
        }
        return false;
    }

    fn done(r: *Reading, more: bool) !Words {
        if (r.full or more) {
            try r.out.appendSlice(r.a, ellipsis);
            if (r.runs.items.len > 0) r.runs.items[r.runs.items.len - 1].end = @intCast(r.out.items.len) else try r.runs.append(r.a, .{ .end = @intCast(r.out.items.len), .look = .{} });
        }
        return .{ .text = r.out.items, .runs = r.runs.items, .links = r.links.items };
    }
};

const Tag = struct { name: []const u8, rest: []const u8, close: bool, len: usize };

/// `<name …>` or `</name>` at the start of `s`.
fn tag(s: []const u8) ?Tag {
    var i: usize = 1;
    const close = i < s.len and s[i] == '/';
    if (close) i += 1;
    const from = i;
    while (i < s.len and std.ascii.isAlphabetic(s[i])) i += 1;
    if (i == from or i - from > 8) return null;
    const name = s[from..i];
    var quote: u8 = 0;
    const at = i;
    // A tag has an end soon, or it is none.
    while (i < @min(s.len, 4096)) : (i += 1) {
        const c = s[i];
        if (quote != 0) {
            if (c == quote) quote = 0;
        } else if (c == '"' or c == '\'') {
            quote = c;
        } else if (c == '<') {
            return null;
        } else if (c == '>') {
            if (i > at and std.mem.findScalar(u8, " \t\r\n/", s[at]) == null) return null;
            return .{ .name = name, .rest = s[at..i], .close = close, .len = i + 1 };
        }
    }
    return null;
}

/// The value of `name="…"` in a tag.
fn value(rest: []const u8, name: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (i < rest.len) {
        while (i < rest.len and !std.ascii.isAlphabetic(rest[i])) i += 1;
        const from = i;
        while (i < rest.len and (std.ascii.isAlphanumeric(rest[i]) or rest[i] == '-')) i += 1;
        const key = rest[from..i];
        while (i < rest.len and std.ascii.isWhitespace(rest[i])) i += 1;
        if (i >= rest.len or rest[i] != '=') continue;
        i += 1;
        while (i < rest.len and std.ascii.isWhitespace(rest[i])) i += 1;
        if (i >= rest.len or (rest[i] != '"' and rest[i] != '\'')) return null;
        const end = std.mem.findScalarPos(u8, rest, i + 1, rest[i]) orelse return null;
        if (std.ascii.eqlIgnoreCase(key, name)) return rest[i + 1 .. end];
        i = end + 1;
    }
    return null;
}

/// A link that may be opened: to the web, or a letter.
fn address(a: Allocator, raw: []const u8) !?[]const u8 {
    if (raw.len > 2000) return null;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) {
        if (raw[i] == '&') if (entity(raw[i..])) |e| {
            if (e.code > 0x7e) return null;
            try out.append(a, @intCast(e.code));
            i += e.len;
            continue;
        };
        try out.append(a, raw[i]);
        i += 1;
    }
    return if (opens(out.items)) out.items else null;
}

/// Whether a link may be given to the browser.
pub fn opens(link: []const u8) bool {
    if (link.len == 0 or link.len > 2000) return false;
    for (link) |c| if (c <= ' ' or c >= 0x7f or c == '"' or c == '\'' or c == '\\' or c == '`') return false;
    for ([_][]const u8{ "https://", "http://", "mailto:" }) |s| if (std.ascii.startsWithIgnoreCase(link, s) and link.len > s.len) return true;
    return false;
}

fn entity(s: []const u8) ?Letter {
    const end = std.mem.findScalar(u8, s[0..@min(s.len, 12)], ';') orelse return null;
    const name = s[1..end];
    for ([_]struct { []const u8, u21 }{ .{ "amp", '&' }, .{ "lt", '<' }, .{ "gt", '>' }, .{ "quot", '"' }, .{ "apos", '\'' }, .{ "nbsp", 0xa0 } }) |e| if (std.mem.eql(u8, name, e[0])) return .{ .code = e[1], .len = end + 1 };
    if (name.len < 2 or name[0] != '#') return null;
    const hex = name[1] == 'x' or name[1] == 'X';
    const code = std.fmt.parseInt(u21, name[if (hex) 2 else 1..], if (hex) 16 else 10) catch return null;
    if (!std.unicode.utf8ValidCodepoint(code)) return null;
    return .{ .code = code, .len = end + 1 };
}

const t_ = std.testing;

pub fn readIt(arena: *std.heap.ArenaAllocator, raw: []const u8) !Words {
    return read(arena.allocator(), raw, 200);
}

test "what counts is read, all else is shown as it is" {
    var arena: std.heap.ArenaAllocator = .init(t_.allocator);
    defer arena.deinit();
    const w = try readIt(&arena, "Hi <b>you <i>two</i></b> &amp; <u>me</u>");
    try t_.expectEqualStrings("Hi you two & me", w.text);
    const want = [_]Run{ .{ .end = 3, .look = .{} }, .{ .end = 7, .look = .{ .bold = true } }, .{ .end = 10, .look = .{ .bold = true, .italic = true } }, .{ .end = 13, .look = .{} }, .{ .end = 15, .look = .{ .under = true } } };
    try t_.expectEqualSlices(Run, &want, w.runs);
    for ([_][2][]const u8{
        .{ "a < b && c > d", "a < b && c > d" },
        .{ "<script>alert(1)</script>", "<script>alert(1)</script>" },
        .{ "&lt;b&gt;x&lt;/b&gt;", "<b>x</b>" },
        .{ "&bogus; &#65;&#x42; &#0; &#xD800;", "&bogus; AB &#xD800;" },
        .{ "one<br/>two<BR>three\n\n\n\nfour", "one\ntwo\nthree\nfour" },
        .{ "  \n a   b \t c \n", "a b c" },
        .{ "<b", "<b" },
        .{ "<bold>x</bold>", "<bold>x</bold>" },
        .{ "<img src='/etc/passwd' alt='a &lt; b'/>!", "a < b!" },
        .{ "a\u{202e}b\u{0}c\u{7}", "abc" },
        .{ "\xff\xc3", "\u{fffd}\u{fffd}" },
        .{ "</b></b><b>x", "x" },
        .{ "", "" },
    }) |c| try t_.expectEqualStrings(c[1], (try readIt(&arena, c[0])).text);
    try t_.expectEqualStrings("a b c", try plain(arena.allocator(), "a\nb\r\n c", 100));
    try t_.expectEqualStrings("<b>", try plain(arena.allocator(), "<b>", 100));
}

test "links go to the web or to a letter, and nowhere else" {
    var arena: std.heap.ArenaAllocator = .init(t_.allocator);
    defer arena.deinit();
    const w = try readIt(&arena, "see <a href=\"https://a.b/?x=1&amp;y=2\">this</a> and <a href='mailto:me@a.b'>me</a>.");
    try t_.expectEqualStrings("see this and me.", w.text);
    try t_.expectEqual(2, w.links.len);
    try t_.expectEqualStrings("https://a.b/?x=1&y=2", w.links[0]);
    try t_.expectEqual(1, w.runs[1].look.link);
    for ([_][]const u8{ "file:///etc/passwd", "javascript:alert(1)", "https://", "https://a b", "http://a\"b", "-x", "", "ryo:x", "https://a&#10;b" }) |bad| {
        const s = try std.fmt.allocPrint(arena.allocator(), "<a href='{s}'>x</a>", .{bad});
        const l = try readIt(&arena, s);
        try t_.expectEqual(0, l.links.len);
        for (l.runs) |r| try t_.expectEqual(0, r.look.link);
    }
}
