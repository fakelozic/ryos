//! Emphasis, `code`, links and the rest within a line or a paragraph of Markdown, as CommonMark reads
//! them, with GitHub's ~~struck out~~ text and bare web addresses.
//!
//! The result is a list of `Node`s over the text's own bytes: nothing is copied, and what isn't Markdown
//! is simply in no node. Raw HTML and images are nodes too, so that nothing inside them counts as something
//! else; Folio shows them as they are written.
//!
//! **Any text is read in time that grows with its length**, also one made to be slow: a search for something
//! that isn't there is remembered, and links have a longest length.

const std = @import("std");
const core = @import("core");
const code = @import("code.zig");

const classOf = core.motion.classOf;

pub const Kind = enum { emphasis, strong, strike, code, link, image, address, html, escape };

pub const Node = struct {
    kind: Kind,
    /// All of it.
    start: u32,
    end: u32,
    /// What is inside its signs.
    in_start: u32,
    in_end: u32,
    /// Where a link goes; for a reference its label.
    to: [2]u32 = .{ 0, 0 },
    /// `to` is the label of a link whose address stands elsewhere.
    reference: bool = false,

    pub fn inner(n: *const Node, text: []const u8) []const u8 {
        return text[n.in_start..n.in_end];
    }

    pub fn address(n: *const Node, text: []const u8) []const u8 {
        return text[n.to[0]..n.to[1]];
    }
};

/// The longest address or title of a link.
const most_link = 4096;

/// Knows whether a link's label has its address somewhere. Null: `[words][label]` is only text.
pub const Labels = struct {
    ctx: *const anyopaque,
    has: *const fn (ctx: *const anyopaque, label: []const u8) bool,
};

const Run = struct {
    /// Where what is left of it starts, and how much that is.
    at: u32,
    len: u32,
    /// How long it was.
    whole: u32,
    char: u8,
    opens: bool,
    closes: bool,
    /// The live runs beside it, or `none`.
    prev: u32,
    next: u32,
};
const none = std.math.maxInt(u32);

const Bracket = struct {
    at: u32,
    image: bool,
    active: bool = true,
    /// The last run before it.
    run: u32,
    node: u32,
};

/// Reuse one: it keeps its memory.
pub const Parser = struct {
    nodes: std.ArrayList(Node) = .empty,
    runs: std.ArrayList(Run) = .empty,
    brackets: std.ArrayList(Bracket) = .empty,
    /// The first so many can't begin a link any more.
    done: usize = 0,
    /// The first and the last run that still can pair.
    first: u32 = none,
    last: u32 = none,

    pub fn deinit(p: *Parser, gpa: std.mem.Allocator) void {
        p.nodes.deinit(gpa);
        p.runs.deinit(gpa);
        p.brackets.deinit(gpa);
        p.* = undefined;
    }

    /// The nodes of `text`, in order of their starts, an outer one before those in it. Valid until the
    /// next call.
    pub fn parse(p: *Parser, gpa: std.mem.Allocator, text: []const u8, labels: ?Labels) error{OutOfMemory}![]const Node {
        p.nodes.clearRetainingCapacity();
        p.runs.clearRetainingCapacity();
        p.brackets.clearRetainingCapacity();
        p.done = 0;
        p.first = none;
        p.last = none;
        if (text.len > std.math.maxInt(u32) - 1) return &.{};
        var ticks: code.Spans = .{ .text = text };
        var tick: ?code.Spans.Span = null;
        var missing: Missing = .{};
        var i: usize = 0;
        while (std.mem.findAnyPos(u8, text, i, "\\`*_~[]!<h")) |at| {
            i = at + 1;
            switch (text[at]) {
                '\\' => if (i < text.len and (std.ascii.isPunctuation(text[i]))) {
                    try p.add(gpa, .escape, at, at + 2, at + 1, at + 2);
                    i = at + 2;
                },
                '`' => {
                    while (tick == null or tick.?.start < at) {
                        // Also when one found before began in what turned out to be a tag or an address.
                        ticks.at = at;
                        tick = ticks.next() orelse break;
                    }
                    const s = if (tick) |s| s else {
                        i = at + code.run(text[at..], '`');
                        continue;
                    };
                    if (s.start != at) {
                        i = at + code.run(text[at..], '`');
                        continue;
                    }
                    var a = s.start + s.ticks;
                    var b = s.end - s.ticks;
                    // One space (or line end, no tab) at both ends is for ` beside them.
                    if (b - a > 2 and spaceAt(text, a) and spaceAt(text, b - 1) and std.mem.findNone(u8, text[a..b], " \r\n") != null) {
                        a += 1;
                        b -= 1;
                    }
                    try p.add(gpa, .code, at, s.end, a, b);
                    i = s.end;
                },
                '*', '_', '~' => |c| i = try p.addRun(gpa, text, at, c),
                '!' => if (i < text.len and text[i] == '[') {
                    try p.brackets.append(gpa, .{ .at = @intCast(at), .image = true, .run = p.last, .node = @intCast(p.nodes.items.len) });
                    i += 1;
                },
                '[' => try p.brackets.append(gpa, .{ .at = @intCast(at), .image = false, .run = p.last, .node = @intCast(p.nodes.items.len) }),
                ']' => i = try p.close(gpa, text, at, labels),
                '<' => {
                    if (addressEnd(text, at)) |end| {
                        try p.add(gpa, .address, at, end, at + 1, end - 1);
                        p.nodes.items[p.nodes.items.len - 1].to = .{ @intCast(at + 1), @intCast(end - 1) };
                        i = end;
                    } else if (htmlEnd(text, at, &missing)) |end| {
                        try p.add(gpa, .html, at, end, at, end);
                        i = end;
                    }
                },
                'h' => if (bareEnd(text, at)) |end| {
                    try p.add(gpa, .address, at, end, at, end);
                    p.nodes.items[p.nodes.items.len - 1].to = .{ @intCast(at), @intCast(end) };
                    i = end;
                },
                else => unreachable,
            }
        }
        try p.pair(gpa, none);
        std.mem.sort(Node, p.nodes.items, {}, struct {
            fn less(_: void, a: Node, b: Node) bool {
                return if (a.start != b.start) a.start < b.start else a.end > b.end;
            }
        }.less);
        return p.nodes.items;
    }

    fn add(p: *Parser, gpa: std.mem.Allocator, kind: Kind, start: usize, end: usize, in_start: usize, in_end: usize) error{OutOfMemory}!void {
        try p.nodes.append(gpa, .{ .kind = kind, .start = @intCast(start), .end = @intCast(end), .in_start = @intCast(in_start), .in_end = @intCast(in_end) });
    }

    fn addRun(p: *Parser, gpa: std.mem.Allocator, text: []const u8, at: usize, c: u8) error{OutOfMemory}!usize {
        const n = code.run(text[at..], c);
        const end = at + n;
        if (c == '~' and n > 2) return end;
        const before = sideOf(text, at, .before);
        const after = sideOf(text, end, .after);
        const left = after != .blank and (after != .sign or before != .word);
        const right = before != .blank and (before != .sign or after != .word);
        const mine: u32 = @intCast(p.runs.items.len);
        try p.runs.append(gpa, .{
            .at = @intCast(at),
            .len = @intCast(n),
            .whole = @intCast(n),
            .char = c,
            // Within a word _ is part of it: "snake_case".
            .opens = left and (c != '_' or !right or before == .sign),
            .closes = right and (c != '_' or !left or after == .sign),
            .prev = p.last,
            .next = none,
        });
        if (p.last != none) p.runs.items[p.last].next = mine else p.first = mine;
        p.last = mine;
        return end;
    }

    /// Pairs the runs after run `bottom` and forgets them.
    fn pair(p: *Parser, gpa: std.mem.Allocator, bottom: u32) error{OutOfMemory}!void {
        const runs = p.runs.items;
        // Below these no run can open for a closing one of the kind: by character, by whether it could open too,
        // and by its length mod 3 (the rule that keeps `**a*b**` together).
        var floors: [3][2][3]u32 = @splat(@splat(@splat(none)));
        var c = if (bottom == none) p.first else runs[bottom].next;
        while (c != none) {
            const closer = &runs[c];
            if (!closer.closes) {
                c = closer.next;
                continue;
            }
            const which: usize = switch (closer.char) {
                '*' => 0,
                '_' => 1,
                else => 2,
            };
            const lowest = &floors[which][@intFromBool(closer.opens)][closer.whole % 3];
            var o = closer.prev;
            const found = while (o != bottom and o != none and (lowest.* == none or o > lowest.*)) : (o = runs[o].prev) {
                const opener = &runs[o];
                if (opener.char != closer.char or !opener.opens) continue;
                if (closer.char == '~') {
                    if (opener.len == closer.len) break o;
                    continue;
                }
                const odd = (opener.closes or closer.opens) and (opener.whole + closer.whole) % 3 == 0 and
                    (opener.whole % 3 != 0 or closer.whole % 3 != 0);
                if (!odd) break o;
            } else null;
            const f = found orelse {
                lowest.* = closer.prev;
                const next = closer.next;
                if (!closer.opens) p.unlink(c);
                c = next;
                continue;
            };
            const opener = &runs[f];
            const n: u32 = if (closer.char == '~') closer.len else if (opener.len >= 2 and closer.len >= 2) 2 else 1;
            const start = opener.at + opener.len - n;
            const kind: Kind = if (closer.char == '~') .strike else if (n == 2) .strong else .emphasis;
            try p.add(gpa, kind, start, closer.at + n, start + n, closer.at);
            // What lies between can't pair any more.
            opener.next = c;
            closer.prev = f;
            opener.len -= n;
            closer.at += n;
            closer.len -= n;
            if (opener.len == 0) p.unlink(f);
            if (closer.len == 0) {
                const next = closer.next;
                p.unlink(c);
                c = next;
            }
        }
        // The rest is text.
        p.last = bottom;
        if (bottom != none) runs[bottom].next = none else p.first = none;
    }

    fn unlink(p: *Parser, i: u32) void {
        const r = p.runs.items[i];
        if (r.prev != none) p.runs.items[r.prev].next = r.next else p.first = r.next;
        if (r.next != none) p.runs.items[r.next].prev = r.prev;
    }

    /// A `]` at `at`: a link or an image if it closes one. Returns where to go on.
    fn close(p: *Parser, gpa: std.mem.Allocator, text: []const u8, at: usize, labels: ?Labels) error{OutOfMemory}!usize {
        const b = p.brackets.pop() orelse return at + 1;
        p.done = @min(p.done, p.brackets.items.len);
        if (!b.active) return at + 1;
        const in: usize = b.at + @as(usize, if (b.image) 2 else 1);
        var node: Node = .{ .kind = if (b.image) .image else .link, .start = b.at, .end = 0, .in_start = @intCast(in), .in_end = @intCast(at) };
        if (linkTail(text, at + 1)) |t| {
            node.end = @intCast(t.end);
            node.to = .{ @intCast(t.to[0]), @intCast(t.to[1]) };
        } else if (labels) |l| {
            node.reference = true;
            node.end = @intCast(at + 1);
            node.to = .{ node.in_start, node.in_end };
            if (labelEnd(text, at + 1)) |e| {
                node.end = @intCast(e + 1);
                if (e > at + 2) node.to = .{ @intCast(at + 2), @intCast(e) };
            }
            if (node.to[1] - node.to[0] > 999 or node.to[0] == node.to[1] or !l.has(l.ctx, node.address(text))) return at + 1;
        } else return at + 1;
        // What is emphasised inside stays inside.
        if (p.last != b.run) try p.pair(gpa, b.run);
        if (b.image) {
            // Shown as written: nothing in it counts.
            p.nodes.shrinkRetainingCapacity(b.node);
            node.in_start = node.start;
            node.in_end = node.end;
        } else {
            // No links in links.
            for (p.brackets.items[p.done..]) |*o| if (!o.image) {
                o.active = false;
            };
            p.done = p.brackets.items.len;
        }
        try p.nodes.append(gpa, node);
        return node.end;
    }
};

fn blankAt(text: []const u8, i: usize) bool {
    return text[i] == ' ' or text[i] == '\n' or text[i] == '\r' or text[i] == '\t';
}

/// A space or a line end. A tab and a \r by itself are text here.
fn spaceAt(text: []const u8, i: usize) bool {
    return text[i] == ' ' or text[i] == '\n' or (text[i] == '\r' and i + 1 < text.len and text[i + 1] == '\n');
}

const Side = enum { blank, sign, word };

/// What stands before or after place `i`, for whether a run of * there opens or closes.
fn sideOf(text: []const u8, i: usize, which: enum { before, after }) Side {
    var c: u21 = undefined;
    switch (which) {
        .before => {
            if (i == 0) return .blank;
            var start = i - 1;
            while (start > 0 and i - start < 4 and text[start] & 0xc0 == 0x80) start -= 1;
            c = decode(text[start..i]);
        },
        .after => {
            if (i >= text.len) return .blank;
            const n = std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
            c = decode(text[i..@min(text.len, i + n)]);
        },
    }
    if (c < 0x80) {
        const b: u8 = @intCast(c);
        return if (b <= ' ') .blank else if (std.ascii.isAlphanumeric(b)) .word else .sign;
    }
    return switch (classOf(c, false)) {
        .blank => .blank,
        .punctuation => .sign,
        else => .word,
    };
}

fn decode(s: []const u8) u21 {
    if ((std.unicode.utf8ByteSequenceLength(s[0]) catch 0) != s.len) return 0xfffd;
    return std.unicode.utf8Decode(s) catch 0xfffd;
}

/// Where the `]` is that closes the label starting with `[` at `at`, or null when there is none.
fn labelEnd(text: []const u8, at: usize) ?usize {
    if (at >= text.len or text[at] != '[') return null;
    var i = at + 1;
    while (i < @min(text.len, at + 1000)) : (i += 1) switch (text[i]) {
        ']' => return i,
        '[' => return null,
        '\\' => i += 1,
        else => {},
    };
    return null;
}

const Tail = struct { end: usize, to: [2]usize };

/// `(address "title")` at `from`, or null.
fn linkTail(text: []const u8, from: usize) ?Tail {
    if (from >= text.len or text[from] != '(') return null;
    const most = @min(text.len, from + most_link);
    var i = skipBlanks(text, from + 1, most);
    if (i >= most) return null;
    var to: [2]usize = undefined;
    if (text[i] == '<') {
        const start = i + 1;
        i = start;
        while (i < most and text[i] != '>') : (i += 1) switch (text[i]) {
            '\n', '<' => return null,
            '\\' => if (i + 1 < most) {
                i += 1;
            },
            else => {},
        };
        if (i >= most) return null;
        to = .{ start, i };
        i += 1;
    } else {
        const start = i;
        var depth: usize = 0;
        while (i < most) : (i += 1) switch (text[i]) {
            0...' ', 0x7f => break,
            '\\' => if (i + 1 < most and std.ascii.isPunctuation(text[i + 1])) {
                i += 1;
            },
            '(' => {
                depth += 1;
                if (depth > 32) return null;
            },
            ')' => {
                if (depth == 0) break;
                depth -= 1;
            },
            else => {},
        };
        if (depth != 0) return null;
        to = .{ start, @min(i, most) };
    }
    if (i >= most) return null;
    const after = skipBlanks(text, i, most);
    if (after >= most) return null;
    if (text[after] == ')') return .{ .end = after + 1, .to = to };
    if (after == i) return null;
    const quote: u8 = switch (text[after]) {
        '"' => '"',
        '\'' => '\'',
        '(' => ')',
        else => return null,
    };
    i = after + 1;
    while (i < most and text[i] != quote) i += if (text[i] == '\\') 2 else 1;
    if (i >= most) return null;
    i = skipBlanks(text, i + 1, most);
    return if (i < most and text[i] == ')') .{ .end = i + 1, .to = to } else null;
}

fn skipBlanks(text: []const u8, from: usize, most: usize) usize {
    var i = from;
    while (i < most and blankAt(text, i)) i += 1;
    return i;
}

/// `<scheme:...>` or `<name@place>` at `at`.
fn addressEnd(text: []const u8, at: usize) ?usize {
    var i = at + 1;
    const most = @min(text.len, at + most_link);
    var scheme = false;
    var mail = false;
    while (i < most) : (i += 1) switch (text[i]) {
        '>' => return if ((scheme or mail) and i > at + 3) i + 1 else null,
        ':' => {
            if (!scheme and !mail) {
                const s = text[at + 1 .. i];
                if (s.len < 2 or s.len > 32 or !std.ascii.isAlphabetic(s[0])) return null;
                for (s) |c| if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '.' and c != '-') return null;
                scheme = true;
            } else if (mail) return null;
        },
        '@' => if (!scheme) {
            if (mail or i == at + 1) return null;
            mail = true;
        },
        0...' ', '<', 0x7f => return null,
        else => |c| if (!scheme and !std.ascii.isAlphanumeric(c) and std.mem.findScalar(u8, ".!#$%&'*+/=?^_`{|}~-", c) == null) return null,
    };
    return null;
}

/// What doesn't come any more in the text, so that it isn't looked for again and again.
const Missing = struct {
    comment: bool = false,
    question: bool = false,
    angle: bool = false,
    data: bool = false,

    fn find(m: *Missing, comptime what: std.meta.FieldEnum(Missing), text: []const u8, from: usize, sign: []const u8) ?usize {
        if (@field(m, @tagName(what))) return null;
        const at = std.mem.findPos(u8, text, @min(from, text.len), sign) orelse {
            @field(m, @tagName(what)) = true;
            return null;
        };
        return at + sign.len;
    }
};

/// An HTML tag, comment or the like at `at`.
fn htmlEnd(text: []const u8, at: usize, missing: *Missing) ?usize {
    if (at + 2 >= text.len) return null;
    const rest = text[at..];
    if (std.mem.startsWith(u8, rest, "<!--")) {
        // The shortest ones: `<!-->` and `<!--->`.
        for ([_][]const u8{ ">", "->" }) |s| if (std.mem.startsWith(u8, rest[4..], s)) return at + 4 + s.len;
        return missing.find(.comment, text, at + 4, "-->");
    }
    if (std.mem.startsWith(u8, rest, "<![CDATA[")) return missing.find(.data, text, at + 9, "]]>");
    if (rest[1] == '?') return missing.find(.question, text, at + 2, "?>");
    if (rest[1] == '!') return if (std.ascii.isAlphabetic(rest[2])) missing.find(.angle, text, at + 2, ">") else null;
    const closes = rest[1] == '/';
    const name = at + @as(usize, if (closes) 2 else 1);
    if (!std.ascii.isAlphabetic(text[name])) return null;
    var i = name;
    while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '-')) i += 1;
    return code.tagEnd(text[0..@min(text.len, at + most_link)], i, closes);
}

/// A bare `http://` or `https://` address at `at`, without the signs that end the sentence.
fn bareEnd(text: []const u8, at: usize) ?usize {
    const rest = text[at..];
    const head: usize = if (std.mem.startsWith(u8, rest, "https://")) 8 else if (std.mem.startsWith(u8, rest, "http://")) 7 else return null;
    if (at > 0 and (std.ascii.isAlphanumeric(text[at - 1]) or text[at - 1] >= 0x80)) return null;
    var end = at + head;
    const most = @min(text.len, at + most_link);
    var open: usize = 0;
    while (end < most) : (end += 1) switch (text[end]) {
        0...' ', '<', '`', 0x7f => break,
        '(' => open += 1,
        // The one that closes a bracket opened before the address.
        ')' => {
            if (open == 0) break;
            open -= 1;
        },
        else => {},
    };
    while (end > at + head and std.mem.findScalar(u8, ".,;:!?\"'*_~[]", text[end - 1]) != null) end -= 1;
    return if (end > at + head) end else null;
}

// ── Tests ──

const testing = std.testing;

/// `text` with its nodes as brackets: {e emphasis {s strong {~ struck {c code {l link {i image {a address {h html {\ escape.
fn shown(gpa: std.mem.Allocator, text: []const u8, labels: ?Labels) ![]u8 {
    var p: Parser = .{};
    defer p.deinit(gpa);
    const nodes = try p.parse(gpa, text, labels);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try write(gpa, &out, text, nodes, 0, text.len);
    return out.toOwnedSlice(gpa);
}

fn write(gpa: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8, nodes: []const Node, from: usize, to: usize) !void {
    var at = from;
    var i: usize = 0;
    while (i < nodes.len) {
        const n = nodes[i];
        var j = i + 1;
        while (j < nodes.len and nodes[j].start < n.end) j += 1;
        try out.appendSlice(gpa, text[at..n.start]);
        try out.append(gpa, '{');
        try out.append(gpa, "es~cliah\\"[@backingInt(n.kind)]);
        try out.append(gpa, ':');
        try write(gpa, out, text, nodes[i + 1 .. j], n.in_start, n.in_end);
        if (n.kind == .link) {
            try out.append(gpa, '|');
            try out.appendSlice(gpa, n.address(text));
        }
        try out.append(gpa, '}');
        at = n.end;
        i = j;
    }
    try out.appendSlice(gpa, text[at..to]);
}

fn expect(text: []const u8, want: []const u8) !void {
    const got = try shown(testing.allocator, text, null);
    defer testing.allocator.free(got);
    testing.expectEqualStrings(want, got) catch |err| {
        std.debug.print("for: {s}\n", .{text});
        return err;
    };
}

test "emphasis as CommonMark pairs it" {
    try expect("a *b* **c** ***d*** _e_ __f__", "a {e:b} {s:c} {e:{s:d}} {e:e} {s:f}");
    try expect("a * b * c, 2*3*4 snake_case_name", "a * b * c, 2{e:3}4 snake_case_name");
    try expect("**bold *both* bold**", "{s:bold {e:both} bold}");
    try expect("*foo**bar**baz*", "{e:foo{s:bar}baz}");
    try expect("*foo**bar*", "{e:foo**bar}");
    try expect("**foo*bar**", "{s:foo*bar}");
    try expect("*foo *bar**", "{e:foo {e:bar}}");
    try expect("***foo* bar**", "{s:{e:foo} bar}");
    try expect("**unclosed *a*", "**unclosed {e:a}");
    try expect("*a **b* c**", "{e:a {e:{e:b} c}}");
    try expect("**a**b, a**\"b\"**c", "{s:a}b, a**\"b\"**c");
    try expect("*(*a*)*", "{e:({e:a})}");
    try expect("____", "____");
    try expect("*a\nb*", "{e:a\nb}");
    try expect("~~gone~~ ~one~ ~~~no~~~ ~~a~", "{~:gone} {~:one} ~~~no~~~ ~~a~");
}

test "code and escapes keep their signs to themselves" {
    try expect("`*a*` *`b*`*", "{c:*a*} {e:{c:b*}}");
    try expect("\\*a\\* \\`b` \\a \\\\", "{\\:*}a{\\:*} {\\:`}b` \\a {\\:\\}");
    try expect("`` a`b `` ` `` `", "{c:a`b} {c:``}");
    try expect("*a `b* c`", "*a {c:b* c}");
    // A tab is code, and belongs to it.
    try expect("`\ta ` ` a ` ` \t `", "{c:\ta } {c:a} {c:\t}");
    try expect("`\ra ` ` a\r`", "{c:\ra } {c: a\r}");
}

test "links, images and addresses" {
    try expect("[a](b.md) ![pic](x.png) [c](<d e.md> \"title\")", "{l:a|b.md} {i:![pic](x.png)} {l:c|d e.md}");
    try expect("[*a* b](c) *[d*](e)", "{l:{e:a} b|c} *{l:d*|e}");
    try expect("[a [b](c) d](e)", "[a {l:b|c} d](e)");
    try expect("[a](b(c)d) [a](b c) [a] (b) [a]()", "{l:a|b(c)d} [a](b c) [a] (b) {l:a|}");
    try expect("[![a](b)](c)", "{l:{i:![a](b)}|c}");
    try expect("<https://a.b/c> <me@here.org> <b>x</b> <!-- *a* --> a < b > c", "{a:https://a.b/c} {a:me@here.org} {h:<b>}x{h:</b>} {h:<!-- *a* -->} a < b > c");
    try expect("see https://a.b/c_d_e. (http://x.y/z) xhttp://no", "see {a:https://a.b/c_d_e}. ({a:http://x.y/z}) xhttp://no");
    try expect("<a href=\"*x*\">*y*</a>", "{h:<a href=\"*x*\">}{e:y}{h:</a>}");
}

test "references, when the label is known" {
    const L = struct {
        fn has(_: *const anyopaque, label: []const u8) bool {
            return std.ascii.eqlIgnoreCase(label, "one");
        }
    };
    var nothing: u8 = 0;
    const got = try shown(testing.allocator, "[a][one] [One][] [one] [two] [b][two]", .{ .ctx = &nothing, .has = L.has });
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("{l:a|one} {l:One|One} {l:one|one} [two] [b][two]", got);
}

/// Whether the nodes are in the text, in order, and nest.
fn check(text: []const u8, nodes: []const Node) !void {
    var ends: [64]u32 = undefined;
    var depth: usize = 0;
    var last: u32 = 0;
    for (nodes) |n| {
        try testing.expect(n.start < n.end and n.end <= text.len and n.start >= last);
        try testing.expect(n.start <= n.in_start and n.in_start <= n.in_end and n.in_end <= n.end);
        try testing.expect(n.to[0] <= n.to[1] and n.to[1] <= text.len);
        last = n.start;
        while (depth > 0 and ends[depth - 1] <= n.start) depth -= 1;
        if (depth > 0) try testing.expect(n.end <= ends[depth - 1]);
        if (depth == ends.len) return;
        ends[depth] = n.end;
        depth += 1;
    }
}

test "whatever is typed, the nodes lie in the text and in one another" {
    var prng: std.Random.DefaultPrng = .init(11);
    const r = prng.random();
    const parts = [_][]const u8{ "*", "**", "***", "_", "__", "~", "~~", "`", "``", "[", "]", "](", "![", ")", "(", "<", ">", "\\", "a", "b c", " ", "\n", "\"", "http://x", "https://a.b", "\xc3\xa9", "\xc3", "<b>", "</b>", "<!--", "-->", "<a@b.c>", ":", "." };
    var p: Parser = .{};
    defer p.deinit(testing.allocator);
    var buf: [400]u8 = undefined;
    for (0..30_000) |_| {
        var n: usize = 0;
        while (n + 12 < buf.len and r.uintLessThan(u8, 40) != 0) {
            const s = parts[r.uintLessThan(usize, parts.len)];
            @memcpy(buf[n..][0..s.len], s);
            n += s.len;
        }
        check(buf[0..n], try p.parse(testing.allocator, buf[0..n], null)) catch |err| {
            std.debug.print("text: {f}\n", .{std.zig.fmtString(buf[0..n])});
            return err;
        };
    }
}

fn known(_: *const anyopaque, _: []const u8) bool {
    return true;
}

test "texts made to be slow aren't" {
    const zui = @import("zui");
    var p: Parser = .{};
    defer p.deinit(testing.allocator);
    const all = try testing.allocator.alloc(u8, 200_000);
    defer testing.allocator.free(all);
    for ([_][]const u8{ "*a ", "**a", "a**b", "*a_ ", "[", "[a](", "](", "![", "`a``b```", "<a ", "<!--", "<a \"", "[a](b \"", "[a](<", "~~a ", "_a*", "https://", "\\", "<", "[a", "[]", "*[", "[a][", "![[a]", "[a][a" }) |s| {
        for (all, 0..) |*c, i| c.* = s[i % s.len];
        const before = zui.os.sys.monoNs();
        _ = try p.parse(testing.allocator, all, null);
        _ = try p.parse(testing.allocator, all, .{ .ctx = &p, .has = known });
        const took = zui.os.sys.monoNs() - before;
        // It takes a few ms; a quadratic one minutes.
        if (took > 3 * std.time.ns_per_s) {
            std.debug.print("{s}: {d} ms\n", .{ s, took / std.time.ns_per_ms });
            return error.TooSlow;
        }
    }
}
