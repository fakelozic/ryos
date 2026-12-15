//! Grapheme cluster boundaries in text that may sit in two pieces (a gap buffer).
//!
//! zui decides what a cluster is: `zui.text.graphemePrefix` runs UAX #29 with zui's Unicode 18
//! tables. This file only picks where to start asking, so each question reads a few bytes:
//!
//!   - Some places are boundaries whatever comes before them: the start and end of the text,
//!     after a control character (but not between CR and LF), before one, and between two
//!     "plain" characters (`plain`). Call them safe. The cluster rules start fresh there.
//!   - From a safe place, `graphemePrefix` gives the last boundary at or before a point.
//!   - The next boundary after a point is the smallest growing prefix that has one past it.
//!
//! Every function takes the text as `src`, anything with `len() usize`, `byteAt(usize) u8`,
//! `bytes(Range) [2][]const u8` and a `gpa` field (`Document`, or `Flat` in tests). Offsets
//! in a run of invalid UTF-8 count each bad byte as one character, as `zui.text.layout.Chars` does.

const std = @import("std");
const zui = @import("zui");

/// Bytes `start` to `end` of a text.
pub const Range = struct {
    start: usize,
    end: usize,

    pub fn len(r: Range) usize {
        return r.end - r.start;
    }
};

/// The last boundary at or before `p` (`p` itself when it is one). Past the end: the end.
pub fn floor(src: anytype, p: usize) usize {
    const n = src.len();
    if (p >= n) return n;
    if (known(src, p) == true) return p;
    var s = p;
    while (s > 0) {
        s -= 1;
        if (known(src, s) == true) break;
    }
    var scratch: Scratch = .{ .gpa = src.gpa };
    defer scratch.deinit();
    return lastWithin(src, s, p, &scratch) orelse s;
}

/// The first boundary after `p`, or the end.
pub fn next(src: anytype, p: usize) usize {
    const n = src.len();
    if (p + 1 >= n) return n;
    if (known(src, p + 1) == true) return p + 1;
    const s = floor(src, p);
    var scratch: Scratch = .{ .gpa = src.gpa };
    defer scratch.deinit();
    // f(m) = the last boundary at or before s + m. Find the smallest m with f(m) > p: then
    // s + m is the boundary. First grow m until f(m) passes p, then halve the gap.
    var lo: usize = p - s;
    var hi: usize = undefined;
    var step: usize = 1;
    while (true) : (step *|= 2) {
        const m = lo +| step;
        if (s +| m >= n) {
            hi = n - s;
            break;
        }
        const f = lastWithin(src, s, s + m, &scratch) orelse return fallback(src, p);
        if (f > p) {
            hi = m;
            break;
        }
        lo = m;
    }
    while (hi - lo > 1) {
        const mid = lo + (hi - lo) / 2;
        const f = lastWithin(src, s, s + mid, &scratch) orelse return fallback(src, p);
        if (f > p) hi = mid else lo = mid;
    }
    return s + hi;
}

/// The last boundary before `p`, or 0.
pub fn prev(src: anytype, p: usize) usize {
    if (p == 0) return 0;
    return floor(src, @min(p, src.len() + 1) - 1);
}

/// Whether a cursor may sit at `p`.
pub fn isBoundary(src: anytype, p: usize) bool {
    return p <= src.len() and floor(src, p) == p;
}

/// Whether a boundary at `p` is certain from its neighbours alone (true), certainly absent
/// (false, between CR and LF), or can't be told without what comes before (null).
pub fn known(src: anytype, p: usize) ?bool {
    const n = src.len();
    if (p == 0 or p >= n) return true;
    const a = src.byteAt(p - 1);
    const b = src.byteAt(p);
    if (a == '\r' and b == '\n') return false; // GB3
    if (control(a) or control(b)) return true; // GB4, GB5
    if (a < 0x80 and b < 0x80) return true; // two printable ASCII characters
    const before = charBefore(src, p) orelse return null;
    const at = charAt(src, p) orelse return null;
    if (plain(before) and plain(at)) return true;
    return null;
}

/// Characters after which, and before which, a cluster always ends when the other side is
/// plain too. Each is Grapheme_Cluster_Break Other (or a whole Hangul syllable), not
/// Extended_Pictographic, not Prepend and not an Indic conjunct consonant, so no rule in UAX #29
/// joins two of them, and the rules carry nothing past them. The test "plain characters" checks
/// every one against zui.
pub fn plain(c: u21) bool {
    return switch (c) {
        0x20...0x7e, // printable ASCII
        0xc0...0x24f, // Latin-1 letters, Latin Extended-A and B
        0x391...0x3a9,
        0x3b1...0x3c9, // Greek letters
        0x410...0x44f, // basic Cyrillic letters
        0x3041...0x3096, // Hiragana
        0x30a1...0x30fa, // Katakana
        0x4e00...0x9fff, // CJK Unified Ideographs
        0xac00...0xd7a3, // Hangul syllables
        => true,
        else => false,
    };
}

fn control(b: u8) bool {
    return b < 0x20 or b == 0x7f;
}

/// The character that ends at `p`, if the bytes before it are one valid UTF-8 sequence.
fn charBefore(src: anytype, p: usize) ?u21 {
    var q = p;
    var k: usize = 0;
    while (q > 0 and k < 4) : (k += 1) {
        q -= 1;
        const b = src.byteAt(q);
        if (b & 0xc0 == 0x80) continue;
        const len = std.unicode.utf8ByteSequenceLength(b) catch return null;
        if (q + len != p) return null;
        return decode(src, q, len);
    }
    return null;
}

/// The character that starts at `p`, if it is a valid UTF-8 sequence.
fn charAt(src: anytype, p: usize) ?u21 {
    const len = std.unicode.utf8ByteSequenceLength(src.byteAt(p)) catch return null;
    if (p + len > src.len()) return null;
    return decode(src, p, len);
}

fn decode(src: anytype, at: usize, len: usize) ?u21 {
    var buf: [4]u8 = undefined;
    for (buf[0..len], 0..) |*b, i| b.* = src.byteAt(at + i);
    return std.unicode.utf8Decode(buf[0..len]) catch null;
}

/// The last boundary at or before `p`, asking from the boundary `s`; null without memory.
fn lastWithin(src: anytype, s: usize, p: usize, scratch: *Scratch) ?usize {
    // The character at `p` decides the break before it, so it must be whole in the window.
    const end = @min(src.len(), p + 4);
    const w = scratch.window(src, s, end) orelse return null;
    return s + zui.text.graphemePrefix(w, p - s).len;
}

/// Without memory for a window (a cluster over a kilobyte that straddles the gap): one
/// character on. Never inside a character, but maybe inside a cluster.
fn fallback(src: anytype, p: usize) usize {
    const len = std.unicode.utf8ByteSequenceLength(src.byteAt(p)) catch 1;
    return @min(src.len(), p + len);
}

/// Contiguous bytes for `graphemePrefix`: straight from the text when they are one piece,
/// copied otherwise (to the stack when small).
const Scratch = struct {
    gpa: std.mem.Allocator,
    stack: [1024]u8 = undefined,
    heap: []u8 = &.{},

    fn window(sc: *Scratch, src: anytype, lo: usize, hi: usize) ?[]const u8 {
        const parts = src.bytes(.{ .start = lo, .end = hi });
        if (parts[1].len == 0) return parts[0];
        const n = parts[0].len + parts[1].len;
        const dest = if (n <= sc.stack.len) sc.stack[0..n] else blk: {
            if (sc.heap.len < n) {
                sc.gpa.free(sc.heap);
                sc.heap = &.{};
                sc.heap = sc.gpa.alloc(u8, n) catch return null;
            }
            break :blk sc.heap[0..n];
        };
        @memcpy(dest[0..parts[0].len], parts[0]);
        @memcpy(dest[parts[0].len..], parts[1]);
        return dest;
    }

    fn deinit(sc: *Scratch) void {
        sc.gpa.free(sc.heap);
    }
};

/// A text in one piece, or in two around a gap, for tests.
pub const Flat = struct {
    gpa: std.mem.Allocator = std.testing.allocator,
    text: []const u8,
    /// Where the text is cut in two, to test windows across a gap.
    cut: ?usize = null,

    pub fn len(f: Flat) usize {
        return f.text.len;
    }
    pub fn byteAt(f: Flat, i: usize) u8 {
        return f.text[i];
    }
    pub fn bytes(f: Flat, r: Range) [2][]const u8 {
        const c = f.cut orelse return .{ f.text[r.start..r.end], &.{} };
        if (r.end <= c or r.start >= c) return .{ f.text[r.start..r.end], &.{} };
        return .{ f.text[r.start..c], f.text[c..r.end] };
    }
};

/// Every boundary of `text`, the slow and obvious way: one `graphemePrefix` per byte from 0.
pub fn oracle(gpa: std.mem.Allocator, text: []const u8) ![]bool {
    const out = try gpa.alloc(bool, text.len + 1);
    for (out, 0..) |*b, i| b.* = zui.text.graphemePrefix(text, i).len == i;
    return out;
}

const testing = std.testing;

fn expectAgrees(text: []const u8) !void {
    const gpa = testing.allocator;
    const truth = try oracle(gpa, text);
    defer gpa.free(truth);
    var cuts: [4]?usize = .{ null, 0, text.len / 2, text.len };
    if (text.len > 3) cuts[3] = text.len - 3;
    for (cuts) |cut| {
        const src: Flat = .{ .text = text, .cut = cut };
        var p: usize = 0;
        while (p <= text.len) : (p += 1) {
            try testing.expectEqual(truth[p], isBoundary(src, p));
            var want_next = @min(p + 1, text.len);
            while (want_next < text.len and !truth[want_next]) want_next += 1;
            if (truth[p]) try testing.expectEqual(want_next, next(src, p));
            var want_floor = @min(p, text.len);
            while (!truth[want_floor]) want_floor -= 1;
            try testing.expectEqual(want_floor, floor(src, p));
            if (p > 0) {
                var want_prev = @min(p, text.len + 1) - 1;
                while (!truth[want_prev]) want_prev -= 1;
                try testing.expectEqual(want_prev, prev(src, p));
            }
        }
    }
}

test "boundaries match zui's on hard text" {
    try expectAgrees("");
    try expectAgrees("a");
    try expectAgrees("ab\r\ncd\n\r\r\n\n");
    try expectAgrees("e\u{301}\u{302}x"); // combining marks
    try expectAgrees("\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}!"); // family: one cluster
    try expectAgrees("\u{1F1EE}\u{1F1F3}\u{1F1EF}\u{1F1F5}\u{1F1EB}"); // two flags and half
    try expectAgrees("\u{600}1\u{600}\u{600}a"); // prepend
    try expectAgrees("\u{915}\u{94D}\u{937}\u{93F}"); // Devanagari conjunct
    try expectAgrees("\u{1100}\u{1161}\u{11A8}\u{AC00}\u{11A8}"); // Hangul jamo
    try expectAgrees("\xff\xc3a\xe2\x82\u{301}\xf0\x9f"); // invalid UTF-8
    try expectAgrees("日本語のテキスト、한국어 텍스트");
    try expectAgrees("\u{1F44D}\u{1F3FD}\u{FE0F}\t\u{301}"); // skin tone, selector, mark after a tab
    try expectAgrees("a\u{200D}\u{1F600}\u{200D}\u{200D}\u{1F600}");
}

test "boundaries match zui's on random text" {
    const pieces = [_][]const u8{ "a", "Z", " ", "\n", "\r", "\r\n", "\t", "é", "e\u{301}", "\u{301}", "\u{200D}", "\u{1F600}", "\u{1F1EE}", "\u{600}", "\u{915}", "\u{94D}", "日", "\u{AC00}", "\u{11A8}", "\u{1100}", "\xff", "\xe2\x82", "\u{FE0F}", "\u{1F3FD}" };
    var prng: std.Random.DefaultPrng = .init(0x5eed);
    const r = prng.random();
    var buf: [64]u8 = undefined;
    for (0..400) |_| {
        var len: usize = 0;
        while (true) {
            const p = pieces[r.uintLessThan(usize, pieces.len)];
            if (len + p.len > buf.len or r.uintLessThan(u8, 12) == 0) break;
            @memcpy(buf[len..][0..p.len], p);
            len += p.len;
        }
        try expectAgrees(buf[0..len]);
    }
}

test "plain characters: a boundary between any two, whatever came before" {
    const contexts = [_][]const u8{ "", "\u{600}", "\u{1F600}\u{200D}", "\u{1F1EE}", "\u{915}\u{94D}", "\u{1100}", "\u{AC00}", "x\u{301}" };
    const partners = [_]u21{ 'a', 0xe9, 0x4e00, 0xac00, 0xac01, 0x3b1 };
    var buf: [32]u8 = undefined;
    var c: u21 = 0;
    while (c <= 0xd7a3) : (c += 1) {
        if (!plain(c)) continue;
        for (contexts) |ctx| for (partners) |other| {
            // ctx + c + other: a boundary before `other`; ctx + other + c: one before `c`.
            for ([2][2]u21{ .{ c, other }, .{ other, c } }) |pair| {
                var n: usize = 0;
                @memcpy(buf[0..ctx.len], ctx);
                n += ctx.len;
                n += try std.unicode.utf8Encode(pair[0], buf[n..]);
                const cut = n;
                n += try std.unicode.utf8Encode(pair[1], buf[n..]);
                try testing.expectEqual(cut, zui.text.graphemePrefix(buf[0..n], cut).len);
            }
        };
    }
}

test "a window across the gap longer than the stack copy" {
    // One cluster of 1 + 800 combining marks (1601 bytes), with the gap in its middle.
    const gpa = testing.allocator;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    try text.appendSlice(gpa, "ab");
    for (0..800) |_| try text.appendSlice(gpa, "\u{301}");
    try text.appendSlice(gpa, "c");
    const src: Flat = .{ .text = text.items, .cut = 900 };
    try testing.expectEqual(text.items.len - 1, next(src, 1));
    try testing.expectEqual(@as(usize, 1), prev(src, text.items.len - 1));
    try testing.expectEqual(@as(usize, 1), floor(src, 1000));
    // Without memory for the copy, `next` still moves by one whole character.
    var failing: std.testing.FailingAllocator = .init(gpa, .{ .fail_index = 0 });
    const poor: Flat = .{ .gpa = failing.allocator(), .text = text.items, .cut = 900 };
    try testing.expectEqual(@as(usize, 2), next(poor, 1));
}
