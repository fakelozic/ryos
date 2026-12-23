//! `#tags` in a text: `#` and a word, after a blank, an opening bracket or a quotation mark. In Markdown
//! they don't count in code, and `# ` is a heading, not a tag.
//!
//! A tag has a letter in it: "#12" is a number of something. `/` makes one under another ("#trip/food").

const std = @import("std");
const core = @import("core");
const code = @import("code.zig");

const classOf = core.motion.classOf;

/// The tags of a whole text, in order.
pub const Tags = struct {
    text: []const u8,
    markdown: bool,
    at: usize = 0,
    fence: code.Fence = .{},
    /// The line up to which `fence` went, and whether that is code.
    line: Range = .{ .start = 0, .end = 0 },
    begun: bool = false,
    in_code: bool = false,
    spans: code.Spans = .{ .text = "" },
    span: ?code.Spans.Span = null,

    pub const Range = struct {
        start: usize,
        end: usize,

        pub fn of(r: Range, text: []const u8) []const u8 {
            return text[r.start..r.end];
        }
    };

    pub fn next(t: *Tags) ?Range {
        while (std.mem.findScalarPos(u8, t.text, t.at, '#')) |i| {
            t.at = i + 1;
            const end = tagEnd(t.text, i) orelse continue;
            if (t.markdown and t.isCode(i)) continue;
            t.at = end;
            return .{ .start = i, .end = end };
        }
        t.at = t.text.len;
        return null;
    }

    fn isCode(t: *Tags, i: usize) bool {
        while (!t.begun or i >= t.line.end) {
            const start = if (t.begun) t.line.end + 1 else 0;
            const end = std.mem.findScalarPos(u8, t.text, start, '\n') orelse t.text.len;
            t.begun = true;
            t.line = .{ .start = start, .end = end };
            t.in_code = t.fence.step(t.text[start..end]);
            if (i < end) {
                t.spans = .{ .text = t.text[start..end] };
                t.span = t.spans.next();
            }
        }
        if (t.in_code) return true;
        const at = i - t.line.start;
        while (t.span) |s| {
            if (s.end > at) return s.start <= at;
            t.span = t.spans.next();
        }
        return false;
    }
};

/// Where the tag that starts with the `#` at `i` ends, or null when it isn't one: by what is around it
/// alone (`Tags` knows about code).
pub fn tagEnd(s: []const u8, i: usize) ?usize {
    if (!mayStart(s, i)) return null;
    var end = i + 1;
    var letter = false;
    while (end < s.len) {
        const c = s[end];
        if (c < 0x80) {
            if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-' and c != '/') break;
            letter = letter or std.ascii.isAlphabetic(c);
            end += 1;
            continue;
        }
        const n = std.unicode.utf8ByteSequenceLength(c) catch break;
        if (end + n > s.len) break;
        const wide = std.unicode.utf8Decode(s[end..][0..n]) catch break;
        // Signs that belong to the character before them are part of it.
        switch (classOf(wide, false)) {
            .blank, .punctuation => if (wide != 0x200d and wide != 0xfe0f) break,
            else => {},
        }
        letter = true;
        end += n;
    }
    // "#a/" and "#a-" are the tag "#a" and a sign.
    while (end > i + 1 and (s[end - 1] == '/' or s[end - 1] == '-')) end -= 1;
    return if (letter) end else null;
}

/// How far back a word is looked at for being a web address.
const most_address = 2048;

fn mayStart(s: []const u8, i: usize) bool {
    if (i == 0) return true;
    switch (s[i - 1]) {
        ' ', '\t', '\n', '\r' => return true,
        '"', '\'', '(', '[', '{', ',', ';' => {},
        // “ and ‘, and the dot people put between things: any sign that isn't ASCII, or a blank.
        0x80...0xff => {
            var start = i - 1;
            while (start > 0 and i - start < 4 and s[start] & 0xc0 == 0x80) start -= 1;
            // Of one byte `utf8Decode` says what it is, also when that is no character.
            if ((std.unicode.utf8ByteSequenceLength(s[start]) catch 0) != i - start) return false;
            const c = std.unicode.utf8Decode(s[start..i]) catch return false;
            return switch (classOf(c, false)) {
                .blank, .punctuation => true,
                else => false,
            };
        },
        else => return false,
    }
    // `[words](#heading)`: a place in the file.
    if (s[i - 1] == '(' and i >= 2 and s[i - 2] == ']') return false;
    // In a web address.
    var start = i;
    while (start > 0 and i - start < most_address and !blankByte(s[start - 1])) start -= 1;
    return std.mem.find(u8, s[start..i], "://") == null;
}

fn blankByte(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r';
}

/// The same tag: capitals don't matter.
pub fn same(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

/// `words` are a tag and nothing else, with its `#`.
pub fn isTag(words: []const u8) bool {
    return words.len > 1 and words[0] == '#' and tagEnd(words, 0) == words.len;
}

// ── Tests ──

fn expectTags(text: []const u8, markdown: bool, want: []const []const u8) !void {
    var it: Tags = .{ .text = text, .markdown = markdown };
    for (want) |w| {
        const got = it.next() orelse {
            std.debug.print("no more tags in: {s}\nwanted {s}\n", .{ text, w });
            return error.TestUnexpectedResult;
        };
        try std.testing.expectEqualStrings(w, got.of(text));
    }
    if (it.next()) |more| {
        std.debug.print("one too many in: {s}\n{s}\n", .{ text, more.of(text) });
        return error.TestUnexpectedResult;
    }
}

test "tags in Markdown, and what isn't one" {
    try expectTags("# Into the pines\n\n12 Oct 2026  \u{b7}  #travel #journal\n", true, &.{ "#travel", "#journal" });
    try expectTags("#first\n## Two\n#two-b, (#three) \"#four\" \u{201c}#five\u{201d} \u{b7}#six", true, &.{ "#first", "#two-b", "#three", "#four", "#five", "#six" });
    try expectTags("#trip/food/ #a- #12 #12a #1-2 # #- ##x a#b \\#c", true, &.{ "#trip/food", "#a", "#12a" });
    try expectTags("https://a.b/c#d [x](#head) [x](https://a.b/(#d) <https://a.b/'#d>", true, &.{});
    try expectTags("`#a` #b ``#c` #d`` #e `#f", true, &.{ "#b", "#e" });
    try expectTags("```\n#a\n```\n#b\n~~~\n#c", true, &.{"#b"});
    try expectTags("\u{e9}#a #\u{e9}t\u{e9} #\u{5c71}\u{3002} #\u{1f3d4}\u{fe0f}!", true, &.{ "#\u{e9}t\u{e9}", "#\u{5c71}", "#\u{1f3d4}\u{fe0f}" });
    try expectTags("#a\r\n#b\r\n", true, &.{ "#a", "#b" });
    try expectTags("", true, &.{});
    try expectTags("#", true, &.{});
}

test "plain text has tags but no code" {
    try expectTags("# x\n#a `#b`\n```\n#c\n", false, &.{ "#a", "#c" });
}

test "a tag alone" {
    try std.testing.expect(isTag("#film"));
    try std.testing.expect(!isTag("#"));
    try std.testing.expect(!isTag("film"));
    try std.testing.expect(!isTag("#film noir"));
    try std.testing.expect(!isTag("#film/"));
    try std.testing.expect(!isTag("#12"));
}

test "broken UTF-8 around a tag harms nothing" {
    try expectTags("\x80#a \xc3#b #\xe5\xb1 #c\xff #\xff", true, &.{"#c"});
    var prng: std.Random.DefaultPrng = .init(7);
    const r = prng.random();
    const parts = [_][]const u8{ "#", "`", "```", "\n", " ", "a", "1", "/", "-", "\\", "\xc3", "\xa9", "\xe5\xb1\xb1", "](", "://", "> ", "- ", "~~~" };
    var buf: [600]u8 = undefined;
    for (0..20_000) |_| {
        var n: usize = 0;
        while (n + 4 < buf.len and r.uintLessThan(u8, 60) != 0) {
            const p = parts[r.uintLessThan(usize, parts.len)];
            @memcpy(buf[n..][0..p.len], p);
            n += p.len;
        }
        for ([_]bool{ true, false }) |md| {
            var it: Tags = .{ .text = buf[0..n], .markdown = md };
            var last: usize = 0;
            while (it.next()) |t| {
                try std.testing.expect(t.start >= last and t.end > t.start + 1 and t.end <= n);
                try std.testing.expect(isTag(t.of(buf[0..n])));
                last = t.end;
            }
        }
    }
}
