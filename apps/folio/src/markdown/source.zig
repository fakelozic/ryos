//! How a line of Markdown looks while it is written: every sign stays, and headings, emphasis, code, links
//! and tags get their colour. Reads one line at a time, so that a key redraws one line; `Fences` knows
//! which lines are in a ``` block.

const std = @import("std");
const core = @import("core");
const blocks = @import("blocks.zig");
const code = @import("code.zig");
const inl = @import("inline.zig");
const tags = @import("tags.zig");

const Document = core.Document;

/// A longer line stays plain, as in VS Code.
pub const most_bytes = 32 << 10;

pub const Tone = enum(u3) { text, dim, amber, gold, aqua, blue, green, pink };

pub const Look = packed struct(u8) {
    tone: Tone = .text,
    style: Style = .regular,
    underline: bool = false,
    strike: bool = false,
    /// Written in JetBrains Mono, whatever the file's font is.
    mono: bool = false,

    /// In the order of a family's faces.
    pub const Style = enum(u2) { regular, bold, italic };
};

/// A stretch of a line, in bytes, that doesn't look plain.
pub const Span = struct { start: u32, end: u32, look: Look };

/// Finds the looks of lines. Reuse one: it keeps its memory.
pub const Painter = struct {
    parser: inl.Parser = .{},
    looks: std.ArrayList(Look) = .empty,
    spans: std.ArrayList(Span) = .empty,

    pub fn deinit(p: *Painter, gpa: std.mem.Allocator) void {
        p.parser.deinit(gpa);
        p.looks.deinit(gpa);
        p.spans.deinit(gpa);
        p.* = undefined;
    }

    /// The stretches of `line` that aren't plain, in order. Valid until the next call.
    pub fn line(p: *Painter, gpa: std.mem.Allocator, text: []const u8, in_code: bool) error{OutOfMemory}![]const Span {
        p.spans.clearRetainingCapacity();
        if (text.len == 0 or text.len > most_bytes) return &.{};
        if (in_code) return p.whole(gpa, text, .{ .tone = .green });
        var at: usize = 0;
        while (at < text.len and (text[at] == ' ' or text[at] == '\t')) at += 1;
        const rest = text[at..];
        if (rest.len == 0) return &.{};
        if (at <= 3) {
            const n = code.run(rest, '#');
            if (n > 0 and n <= 6 and (n == rest.len or rest[n] == ' ' or rest[n] == '\t'))
                return p.whole(gpa, text, .{ .tone = if (n == 1) .amber else .aqua, .style = .bold });
            if (blocks.isRule(rest)) return p.whole(gpa, text, .{ .tone = .dim });
        }
        if (rest[0] == '>') return p.whole(gpa, text, .{ .tone = .blue, .style = .italic });
        try p.looks.resize(gpa, text.len);
        const looks = p.looks.items;
        @memset(looks, .{});
        // `- 1. [x] `: the signs of lists.
        while (true) {
            const n = code.marker(text[at..]);
            if (n == 0) break;
            @memset(looks[at..][0..n], .{ .tone = .gold, .style = .bold });
            at += n;
            while (at < text.len and (text[at] == ' ' or text[at] == '\t')) at += 1;
            if (text.len - at < 3 or text[at] != '[' or text[at + 2] != ']') continue;
            if (text.len > at + 3 and text[at + 3] != ' ' and text[at + 3] != '\t') break;
            const tone: Tone = switch (text[at + 1]) {
                ' ' => .pink,
                'x', 'X' => .green,
                else => break,
            };
            @memset(looks[at..][0..3], .{ .tone = tone });
            at += 3;
            break;
        }
        for (try p.parser.parse(gpa, text[at..], null)) |n| {
            const all = looks[at + n.start .. at + n.end];
            switch (n.kind) {
                .emphasis => for (all) |*l| {
                    if (l.style != .bold) l.* = .{ .tone = .amber, .style = .italic, .underline = l.underline, .strike = l.strike };
                },
                .strong => for (all) |*l| {
                    l.tone = .gold;
                    l.style = .bold;
                },
                .strike => for (all) |*l| {
                    l.tone = .dim;
                    l.strike = true;
                },
                .code => for (all) |*l| {
                    l.tone = .green;
                    l.style = .regular;
                },
                .link, .image, .address => for (all) |*l| {
                    l.tone = .blue;
                    l.underline = true;
                },
                .html => for (all) |*l| {
                    l.tone = .dim;
                },
                .escape => {},
            }
        }
        var it: tags.Tags = .{ .text = text, .markdown = true };
        while (it.next()) |r| for (looks[r.start..r.end]) |*l| {
            // The sign that ends the emphasis around it isn't its.
            if (l.underline or l.tone == .green) break;
            l.tone = .pink;
        };
        var i: usize = 0;
        while (i < looks.len) {
            var j = i + 1;
            while (j < looks.len and looks[j] == looks[i]) j += 1;
            if (looks[i] != Look{}) try p.spans.append(gpa, .{ .start = @intCast(i), .end = @intCast(j), .look = looks[i] });
            i = j;
        }
        return p.spans.items;
    }

    fn whole(p: *Painter, gpa: std.mem.Allocator, text: []const u8, look: Look) error{OutOfMemory}![]const Span {
        try p.spans.append(gpa, .{ .start = 0, .end = @intCast(text.len), .look = look });
        return p.spans.items;
    }
};

/// Which lines of a document are in ``` and ~~~ blocks. Reads only as far as it is asked about, and after
/// an edit only until things are as they were.
pub const Fences = struct {
    list: std.ArrayList(Block) = .empty,
    /// The lines before this one are known.
    known: usize = 0,
    version: u64 = 0,
    scratch: std.ArrayList(u8) = .empty,
    /// How many lines were read since it was made, for tests.
    read: usize = 0,

    const Block = struct {
        start: usize,
        end: usize,
        fence: code.Fence,
        /// Its last line closes it. Otherwise it goes on, or stops where its quote does.
        closed: bool,
    };

    pub fn deinit(f: *Fences, gpa: std.mem.Allocator) void {
        f.list.deinit(gpa);
        f.scratch.deinit(gpa);
        f.* = undefined;
    }

    /// Another document.
    pub fn forget(f: *Fences) void {
        f.list.clearRetainingCapacity();
        f.known = 0;
    }

    /// Whether `line` of `doc` is in a block, or one of its fences.
    pub fn has(f: *Fences, gpa: std.mem.Allocator, doc: *const Document, line: usize) bool {
        f.sync(gpa, doc, line) catch {
            f.forget();
            return false;
        };
        const i = f.before(line + 1) orelse return false;
        return line < f.list.items[i].end;
    }

    /// The last block that starts before `line`.
    fn before(f: *const Fences, line: usize) ?usize {
        const l = f.list.items;
        var lo: usize = 0;
        var hi: usize = l.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (l[mid].start < line) lo = mid + 1 else hi = mid;
        }
        return if (lo == 0) null else lo - 1;
    }

    /// The block that is open when `line` begins.
    fn openAt(f: *const Fences, line: usize) ?usize {
        const i = f.before(line) orelse return null;
        const b = &f.list.items[i];
        return if (line < b.end or (line == b.end and !b.closed)) i else null;
    }

    fn sync(f: *Fences, gpa: std.mem.Allocator, doc: *const Document, line: usize) error{OutOfMemory}!void {
        if (f.version != doc.version) {
            if (doc.changedSince(f.version)) |c| {
                if (c.first < f.known) try f.mend(gpa, doc, c);
            } else f.forget();
            f.version = doc.version;
        }
        if (line < f.known) return;
        // On from where it stopped.
        var w = f.walk(doc, f.known);
        // A little more than asked, so that scrolling doesn't do it for each line.
        const to = @min(doc.lineCount(), line + 200);
        while (w.line < to) try w.step(gpa, &f.list);
        try w.end(gpa, &f.list);
        f.known = to;
    }

    /// Reads the changed lines again, and on until things are as they were.
    fn mend(f: *Fences, gpa: std.mem.Allocator, doc: *const Document, c: Document.Changes) error{OutOfMemory}!void {
        const open = f.openAt(c.first);
        const keep = open orelse if (f.before(c.first)) |i| i + 1 else 0;
        const old_end = moved(c.end, -c.delta);
        if (old_end >= f.known) {
            // Nothing after the change was known.
            if (open) |i| {
                f.list.items[i].end = c.first;
                f.list.items[i].closed = false;
            }
            f.list.items.len = if (open) |i| i + 1 else keep;
            f.known = c.first;
            return;
        }
        var fresh: std.ArrayList(Block) = .empty;
        defer fresh.deinit(gpa);
        const known = moved(f.known, c.delta);
        var tail = f.list.items.len;
        var w = f.walk(doc, c.first);
        while (true) : (try w.step(gpa, &fresh)) {
            if (w.line >= c.end) {
                const was = f.openAt(moved(w.line, -c.delta));
                const now = w.fence;
                if (was == null and now.char == 0) {
                    tail = if (f.before(moved(w.line, -c.delta))) |i| i + 1 else 0;
                    break;
                }
                if (was) |i| if (std.meta.eql(f.list.items[i].fence, now)) {
                    // The same block from here on.
                    const b = f.list.items[i];
                    try fresh.append(gpa, .{ .start = w.start, .end = moved(b.end, c.delta), .fence = b.fence, .closed = b.closed });
                    tail = i + 1;
                    break;
                };
            }
            if (w.line == known) {
                try w.end(gpa, &fresh);
                break;
            }
        }
        for (f.list.items[tail..]) |*b| {
            b.start = moved(b.start, c.delta);
            b.end = moved(b.end, c.delta);
        }
        try f.list.replaceRange(gpa, keep, tail - keep, fresh.items);
        f.known = known;
    }

    fn moved(line: usize, by: isize) usize {
        return @intCast(@as(isize, @intCast(line)) + by);
    }

    const Walk = struct {
        f: *Fences,
        doc: *const Document,
        line: usize,
        /// The open block and where it starts.
        fence: code.Fence = .{},
        start: usize = 0,

        fn step(w: *Walk, gpa: std.mem.Allocator, out: *std.ArrayList(Block)) error{OutOfMemory}!void {
            const line = w.line;
            w.line += 1;
            w.f.read += 1;
            const parts = w.doc.bytes(w.doc.lineRange(line));
            const old = w.fence;
            if (parts[1].len == 0 or parts[0].len == 0) {
                const s = if (parts[0].len == 0) parts[1] else parts[0];
                if (old.char == 0) {
                    // Most lines start with a letter.
                    if (s.len < 3 or std.ascii.isAlphabetic(s[0]) or s[0] >= 0x80) return;
                }
                _ = w.fence.step(s);
            } else {
                w.f.scratch.clearRetainingCapacity();
                try w.f.scratch.appendSlice(gpa, parts[0]);
                try w.f.scratch.appendSlice(gpa, parts[1]);
                _ = w.fence.step(w.f.scratch.items);
            }
            if (old.char == 0) {
                if (w.fence.char != 0) w.start = line;
                return;
            }
            if (std.meta.eql(old, w.fence)) return;
            // It ended, with this line or (a quote's) before it.
            const closed = w.fence.char == 0 and !w.leftQuote(old, line);
            try out.append(gpa, .{ .start = w.start, .end = if (closed) line + 1 else line, .fence = old, .closed = closed });
            w.start = line;
        }

        /// The line at `line` isn't in the quote any more that `old` was in.
        fn leftQuote(w: *const Walk, old: code.Fence, line: usize) bool {
            if (!old.quoted) return false;
            const r = w.doc.lineRange(line);
            var i = r.start;
            while (i < r.end) : (i += 1) switch (w.doc.byteAt(i)) {
                ' ', '\t' => {},
                else => |c| return c != '>',
            };
            return true;
        }

        /// It stops here: the open block does for now.
        fn end(w: *Walk, gpa: std.mem.Allocator, out: *std.ArrayList(Block)) error{OutOfMemory}!void {
            if (w.fence.char != 0) try out.append(gpa, .{ .start = w.start, .end = w.line, .fence = w.fence, .closed = false });
        }
    };

    /// From `line` on, in the block that is open there. When that is the last one it is taken off the list.
    fn walk(f: *Fences, doc: *const Document, line: usize) Walk {
        const i = f.openAt(line) orelse return .{ .f = f, .doc = doc, .line = line };
        const b = f.list.items[i];
        if (line == f.known) f.list.items.len = i;
        return .{ .f = f, .doc = doc, .line = line, .fence = b.fence, .start = b.start };
    }
};

// ── Tests ──

const testing = std.testing;

/// `text` with its looks: `{g:code}`, by the tone's first letter (`l` blue), a capital when bold, `/` italic, `_` underlined,
/// `-` struck out.
fn expect(text: []const u8, want: []const u8) !void {
    const gpa = testing.allocator;
    var p: Painter = .{};
    defer p.deinit(gpa);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var at: usize = 0;
    for (try p.line(gpa, text, false)) |s| {
        try out.appendSlice(gpa, text[at..s.start]);
        const sign = "tdaoqlgp"[@backingInt(s.look.tone)];
        try out.append(gpa, '{');
        try out.append(gpa, if (s.look.style == .bold) std.ascii.toUpper(sign) else sign);
        if (s.look.style == .italic) try out.append(gpa, '/');
        if (s.look.underline) try out.append(gpa, '_');
        if (s.look.strike) try out.append(gpa, '-');
        try out.append(gpa, ':');
        try out.appendSlice(gpa, text[s.start..s.end]);
        try out.append(gpa, '}');
        at = s.end;
    }
    try out.appendSlice(gpa, text[at..]);
    try testing.expectEqualStrings(want, out.items);
}

test "the looks of lines" {
    try expect("plain", "plain");
    try expect("# Title", "{A:# Title}");
    try expect("### Sub", "{Q:### Sub}");
    try expect("#tag and #no-1 #1", "{p:#tag} and {p:#no-1} #1");
    try expect("> said *so*", "{l/:> said *so*}");
    try expect("- [ ] do **it** #now", "{O:-} {p:[ ]} do {O:**it**} {p:#now}");
    try expect("  2. [x] `a` [b](c)", "  {O:2.} {g:[x]} {g:`a`} {l_:[b](c)}");
    try expect("- - x", "{O:-} {O:-} x");
    try expect("---", "{d:---}");
    try expect("*a **b** c* ~~d~~ <br>", "{a/:*a }{O:**b**}{a/: c*} {d-:~~d~~} {d:<br>}");
    try expect("**unclosed", "**unclosed");
    try expect("- [link](a#b) https://x.y/#z", "{O:-} {l_:[link](a#b)} {l_:https://x.y/#z}");
    try expect("*x #a* #b", "{a/:*x }{p/:#a}{a/:*} {p:#b}");
    try expect("", "");
}

test "code blocks stay right through any edits, and an edit reads few lines" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(21);
    const r = prng.random();
    const parts = [_][]const u8{ "a\n", "```\n", "```zig\n", "~~~\n", "> ```\n", "> x\n", "- ```\n", "\n", "````\n", "`", "~", ">", "> ~~~\n", " " };
    for (0..60) |_| {
        var doc: Document = try .init(gpa, "a\nb\n");
        defer doc.deinit();
        var f: Fences = .{};
        defer f.deinit(gpa);
        for (0..150) |_| {
            for (0..r.intRangeAtMost(usize, 1, 3)) |_| {
                const a = r.uintAtMost(usize, doc.len());
                const b = @min(doc.len(), a + if (r.boolean()) 0 else r.uintLessThan(usize, 12));
                try doc.replace(.{ .start = a, .end = b }, if (r.uintLessThan(u8, 4) == 0) "" else parts[r.uintLessThan(usize, parts.len)]);
            }
            // Asked about any lines, not always all.
            for (0..r.uintLessThan(usize, 3)) |_| {
                const line = r.uintLessThan(usize, doc.lineCount());
                try testing.expectEqual(plainly(&doc, line), f.has(gpa, &doc, line));
            }
            if (r.uintLessThan(u8, 4) == 0) for (0..doc.lineCount()) |line| try testing.expectEqual(plainly(&doc, line), f.has(gpa, &doc, line));
        }
    }
    // A long text: only what is new is read.
    var long: std.ArrayList(u8) = .empty;
    defer long.deinit(gpa);
    for (0..5000) |i| try long.appendSlice(gpa, if (i % 10 == 0) "```\n" else "line\n");
    var doc: Document = try .init(gpa, long.items);
    defer doc.deinit();
    var f: Fences = .{};
    defer f.deinit(gpa);
    try testing.expect(!f.has(gpa, &doc, 4999));
    const before = f.read;
    try doc.replace(.{ .start = 6, .end = 6 }, "x");
    try testing.expect(f.has(gpa, &doc, 5));
    try testing.expect(!f.has(gpa, &doc, 4999));
    try testing.expect(f.read < before + 5);
}

fn plainly(doc: *const Document, line: usize) bool {
    var fence: code.Fence = .{};
    var is = false;
    for (0..line + 1) |i| {
        const s = doc.copy(testing.allocator, doc.lineRange(i)) catch unreachable;
        defer testing.allocator.free(s);
        is = fence.step(s);
    }
    return is;
}
