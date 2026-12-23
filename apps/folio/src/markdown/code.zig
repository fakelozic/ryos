//! Which part of a Markdown source is code: fenced blocks, a line at a time, and `code` in a line.
//! In code nothing else counts: no tags, no emphasis, no links.

const std = @import("std");

/// Follows ``` and ~~~ blocks down a source. Unlike a full Markdown parser it doesn't know which list a
/// line belongs to: a fence may be indented as far as one likes.
pub const Fence = struct {
    /// The character of the open block; 0 outside of one.
    char: u8 = 0,
    len: u32 = 0,
    /// It is in a `>` quote, and ends with it.
    quoted: bool = false,

    /// Goes past `line` (without its line break). True when it is code or a fence itself.
    pub fn step(f: *Fence, line: []const u8) bool {
        if (f.char != 0) {
            const rest = unquoted(line);
            if (f.quoted and rest.ptr == line.ptr) {
                f.* = .{};
                return f.step(line);
            }
            // Outside a quote a `>` is code like the rest.
            const it = std.mem.trimStart(u8, if (f.quoted) rest else line, " \t");
            const n = run(it, f.char);
            if (n >= f.len and blank(it[n..])) f.* = .{};
            return true;
        }
        const rest = unquoted(line);
        const it = afterMarker(std.mem.trimStart(u8, rest, " \t"));
        const n = opens(it);
        if (n == 0) return false;
        f.* = .{ .char = it[0], .len = @intCast(@min(n, std.math.maxInt(u32))), .quoted = rest.ptr != line.ptr };
        return true;
    }
};

/// How long the fence is that opens a block at the start of `s`; 0 when none does.
pub fn opens(s: []const u8) usize {
    if (s.len < 3 or (s[0] != '`' and s[0] != '~')) return 0;
    const n = run(s, s[0]);
    if (n < 3) return 0;
    // What follows ``` can't have a ` in it: that is `code` in a line.
    if (s[0] == '`' and std.mem.findScalar(u8, s[n..], '`') != null) return 0;
    return n;
}

pub fn run(s: []const u8, c: u8) usize {
    var n: usize = 0;
    while (n < s.len and s[n] == c) n += 1;
    return n;
}

pub fn blank(s: []const u8) bool {
    for (s) |c| if (c != ' ' and c != '\t' and c != '\r') return false;
    return true;
}

/// `line` after the `>`s it starts with; the same slice when there are none.
fn unquoted(line: []const u8) []const u8 {
    var rest = line;
    while (true) {
        const t = std.mem.trimStart(u8, rest, " \t");
        if (t.len == 0 or t[0] != '>') return rest;
        rest = t[1..];
    }
}

/// `s` after a list marker, if it starts with one.
fn afterMarker(s: []const u8) []const u8 {
    const n = marker(s);
    return if (n == 0) s else std.mem.trimStart(u8, s[n..], " \t");
}

/// How long the list marker is that `s` starts with (`-`, `*`, `+`, `1.`, `1)`), without the space it
/// needs after it; 0 when there is none.
pub fn marker(s: []const u8) usize {
    var n: usize = 0;
    while (n < s.len and n < 9 and std.ascii.isDigit(s[n])) n += 1;
    if (n >= s.len) return 0;
    const c = s[n];
    const is = if (n == 0) c == '-' or c == '*' or c == '+' else c == '.' or c == ')';
    if (!is) return 0;
    n += 1;
    return if (n == s.len or s[n] == ' ' or s[n] == '\t') n else 0;
}

/// The `code` in a text, one after the other: from a run of ` to the next one as long. A run nothing
/// closes is text. Takes time in proportion to the text, whatever is in it.
pub const Spans = struct {
    text: []const u8,
    at: usize = 0,
    /// No run this long comes after where one was looked for. The last is for all longer ones.
    none: [64]bool = @splat(false),

    /// With its backticks.
    pub const Span = struct { start: usize, end: usize, ticks: usize };

    pub fn next(s: *Spans) ?Span {
        while (std.mem.findScalarPos(u8, s.text, s.at, '`')) |i| {
            const n = run(s.text[i..], '`');
            if (escaped(s.text, i)) {
                // The first one is a plain character.
                s.at = i + 1;
                continue;
            }
            s.at = i + n;
            const k = @min(n, s.none.len) - 1;
            if (s.none[k]) continue;
            var j = s.at;
            while (std.mem.findScalarPos(u8, s.text, j, '`')) |c| {
                const m = run(s.text[c..], '`');
                j = c + m;
                if (m == n) {
                    s.at = j;
                    return .{ .start = i, .end = j, .ticks = n };
                }
            }
            s.none[k] = true;
        }
        s.at = s.text.len;
        return null;
    }
};

/// Where the HTML tag ends whose name ends at `from`, or null when it isn't a whole one.
pub fn tagEnd(s: []const u8, from: usize, closes: bool) ?usize {
    var i = from;
    while (true) {
        const gap = i;
        i = pastBlanks(s, i);
        if (i >= s.len) return null;
        if (s[i] == '>') return i + 1;
        if (closes) return null;
        if (s[i] == '/') return if (i + 1 < s.len and s[i + 1] == '>') i + 2 else null;
        if (i == gap) return null;
        if (!std.ascii.isAlphabetic(s[i]) and s[i] != '_' and s[i] != ':') return null;
        while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or std.mem.findScalar(u8, "_.:-", s[i]) != null)) i += 1;
        var v = pastBlanks(s, i);
        if (v >= s.len or s[v] != '=') continue;
        v = pastBlanks(s, v + 1);
        if (v >= s.len) return null;
        if (s[v] == '"' or s[v] == '\'') {
            i = (std.mem.findScalarPos(u8, s, v + 1, s[v]) orelse return null) + 1;
        } else {
            i = v;
            while (i < s.len and std.mem.findScalar(u8, " \t\r\n\"'=<>`", s[i]) == null) i += 1;
            if (i == v) return null;
        }
    }
}

fn pastBlanks(s: []const u8, from: usize) usize {
    var i = from;
    while (i < s.len and std.mem.findScalar(u8, " \t\r\n", s[i]) != null) i += 1;
    return i;
}

/// The character at `i` has a backslash before it that isn't one itself.
pub fn escaped(s: []const u8, i: usize) bool {
    var n: usize = 0;
    while (n < i and s[i - 1 - n] == '\\') n += 1;
    return n % 2 == 1;
}

// ── Tests ──

fn expectFences(lines: []const []const u8, code: []const u8) !void {
    var f: Fence = .{};
    for (lines, code, 0..) |line, want, i| {
        std.testing.expectEqual(want == 'c', f.step(line)) catch |err| {
            std.debug.print("line {d}: {s}\n", .{ i, line });
            return err;
        };
    }
}

test "fenced blocks, also in lists and quotes, and what looks like one but isn't" {
    try expectFences(&.{ "a", "```zig", "# no", "", "```", "b" }, "-cccc-");
    // Longer closes shorter, not the other way; the other character doesn't close.
    try expectFences(&.{ "````", "```", "~~~~", "`````  ", "a" }, "cccc-");
    try expectFences(&.{ "~~~ `x`", "```", "~~~", "a" }, "ccc-");
    // With words after it a fence closes nothing.
    try expectFences(&.{ "```", "``` x", "```\r", "a" }, "ccc-");
    try expectFences(&.{ "```a```", "x", "``", "x" }, "----");
    try expectFences(&.{ "- ```", "  x", "  ```", "a" }, "ccc-");
    try expectFences(&.{ "12) ~~~", "x", "    ~~~", "a" }, "ccc-");
    // A quote takes its block with it.
    try expectFences(&.{ "> ```", "> x", "a", "> > ~~~", "> x", ">> ~~~", "a" }, "cc-ccc-");
    try expectFences(&.{ "```", "> ```", "```", "a" }, "ccc-");
    // Open to the end.
    try expectFences(&.{ "```", "", "x" }, "ccc");
}

test "code in a line" {
    const cases = [_]struct { []const u8, []const []const u8 }{
        .{ "a `b` c ``d`e`` `", &.{ "`b`", "``d`e``" } },
        .{ "`a", &.{} },
        .{ "\\`a` b`", &.{"` b`"} },
        .{ "\\\\`a`", &.{"`a`"} },
        .{ "``` `` ` `` ```", &.{"``` `` ` `` ```"} },
        .{ "``a` `b`", &.{"` `"} },
        .{ "", &.{} },
    };
    for (cases) |c| {
        var s: Spans = .{ .text = c[0] };
        for (c[1]) |want| {
            const got = s.next().?;
            try std.testing.expectEqualStrings(want, c[0][got.start..got.end]);
        }
        try std.testing.expect(s.next() == null);
    }
}
