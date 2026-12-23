//! Grapheme cluster boundaries in text that may sit in two pieces (a gap buffer).
//!
//! zui decides what a cluster is: `zui.text.graphemePrefix` runs UAX #29 with zui's Unicode 18
//! tables. This file only picks where to start asking, so each question reads a few bytes:
//!
//!   - Some places are boundaries whatever comes before them: the start and end of the text,
//!     after a control character (but not between CR and LF), before one, between two
//!     "plain" characters (`plain`), and between any two characters whose break no earlier
//!     text can change (`decided`). Call them safe. The cluster rules start fresh there.
//!   - From a safe place, `graphemePrefix` gives the last boundary at or before a point.
//!   - The next boundary after a point is the smallest growing prefix that has one past it.
//!   - Any boundary is a safe start for what comes after it (`after`), so walking a line
//!     cluster by cluster is one pass.
//!
//! Every function takes the text as `src`, anything with `len() usize`, `byteAt(usize) u8`,
//! `bytes(Range) [2][]const u8` and a `gpa` field (`Document`, or `Flat` in tests). Offsets
//! in a run of invalid UTF-8 count each bad byte as one character, as `zui.text.layout.Chars` does.

const std = @import("std");
const builtin = @import("builtin");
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
    return nextFrom(src, p, floor(src, p));
}

/// The end of the cluster that starts at `p`: `next`, for a `p` that is a boundary (a cursor,
/// a line's start, the end of the cluster before). It asks from `p` itself, never from further
/// back, so walking a line cluster by cluster reads each byte a few times, not once per cluster
/// before it.
///
/// A boundary is as good a start as the text's: what UAX #29 carries from one character to the
/// next (zui's `Breaker`: after a conjunct linker, an emoji and its joiner, half a flag) is set
/// afresh by the first character after a boundary. It keeps the old value only for characters
/// that never start a cluster (extend, joiner), and the second half of a flag never starts one.
/// The test "boundaries match zui's" checks it.
pub fn after(src: anytype, p: usize) usize {
    const n = src.len();
    if (p + 1 >= n) return n;
    if (known(src, p + 1) == true) return p + 1;
    return nextFrom(src, p, p);
}

/// The first boundary after `p`, asking from the boundary `s` (at or before `p`).
fn nextFrom(src: anytype, p: usize, s: usize) usize {
    const n = src.len();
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
    return decided(before, at);
}

/// Whether a cluster ends between the characters `a` and `b` whatever comes before `a`, or
/// null when that depends on it. The rules (zui's `Breaker`) carry three things past a character:
/// after a conjunct linker (GB9c), after an emoji and its joiner (GB11), after half a flag (GB12,
/// GB13). Only `b`'s kind decides which of them counts, and each context below sets one of them
/// (or none) before `a`. (An emoji and its joiner matter only to the character just after the
/// joiner, so for a joiner `a` the context is the emoji alone.) If every context gives the same
/// answer, no text before `a` can change it. So a space, a Hebrew or accented Greek letter, or an emoji followed by another is decided;
/// a vowel sign followed by a consonant may join (GB9c), and isn't.
fn decided(a: u21, b: u21) ?bool {
    const contexts = [_][]const u8{
        "", // nothing carried, as after a control character
        "\u{915}\u{94D}", // a consonant and a conjunct linker (virama)
        "\u{1F600}", // an emoji (with `a` a joiner, the emoji sequence GB11 continues)
        "\u{1F1E6}", // half a flag
    };
    var answer: ?bool = null;
    for (contexts) |ctx| {
        var buf: [16]u8 = undefined;
        @memcpy(buf[0..ctx.len], ctx);
        var n = ctx.len;
        n += std.unicode.utf8Encode(a, buf[n..]) catch return null;
        const cut = n;
        n += std.unicode.utf8Encode(b, buf[n..]) catch return null;
        if (builtin.is_test) scanned += n;
        const ends = zui.text.graphemePrefix(buf[0..n], cut).len == cut;
        if (answer) |first| {
            if (first != ends) return null;
        } else answer = ends;
    }
    return answer;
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

/// In tests, the bytes handed to `graphemePrefix` so far: a cursor walk that reads a line
/// once per cluster shows up here as work that grows with the square of the line.
pub var scanned: usize = 0;

/// The last boundary at or before `p`, asking from the boundary `s`; null without memory.
fn lastWithin(src: anytype, s: usize, p: usize, scratch: *Scratch) ?usize {
    // The character at `p` decides the break before it, so it must be whole in the window.
    const end = @min(src.len(), p + 4);
    const w = scratch.window(src, s, end) orelse return null;
    if (builtin.is_test) scanned += w.len;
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
    gpa: std.mem.Allocator = if (builtin.is_test) std.testing.allocator else .failing,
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
            if (truth[p]) {
                try testing.expectEqual(want_next, next(src, p));
                try testing.expectEqual(want_next, after(src, p));
            }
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

test "a decided break is the same after any text" {
    // Characters of every kind UAX #29 has, and contexts of up to two of them before the pair.
    const chars = [_]u21{
        'a',    ' ',    '\t',   '\r',    '\n',    0xe9,    0x301,   0x5e9,  0x5b8,  0x3ac,
        0x1f00, 0x410,  0x915,  0x94d,   0x93f,   0x93e,   0x947,   0x93c,  0x9cd,  0xd4d,
        0x200d, 0x200c, 0xfe0f, 0x1f600, 0x1f3fd, 0x1f1e6, 0x1f1e7, 0x600,  0x1100, 0x1161,
        0x11a8, 0xac00, 0xac01, 0x4e00,  0xe33,   0xe01,   0x1f468, 0x2764, 0xa9,   0x0d4e,
        0x1b44, 0x1039, 0x17d2, 0xa953,  0x11f42, 0xe0061, 0x3099,  0x20e3, 0x23,   0x0f0b,
    };
    var buf: [32]u8 = undefined;
    for (chars) |a| for (chars) |b| {
        const d = decided(a, b) orelse continue;
        // Every context of zero, one or two characters from the list.
        var i: usize = 0;
        while (i <= chars.len * chars.len + chars.len) : (i += 1) {
            var n: usize = 0;
            if (i > 0 and i <= chars.len) {
                n += try std.unicode.utf8Encode(chars[i - 1], buf[n..]);
            } else if (i > chars.len) {
                const k = i - chars.len - 1;
                n += try std.unicode.utf8Encode(chars[k / chars.len], buf[n..]);
                n += try std.unicode.utf8Encode(chars[k % chars.len], buf[n..]);
            }
            n += try std.unicode.utf8Encode(a, buf[n..]);
            const cut = n;
            n += try std.unicode.utf8Encode(b, buf[n..]);
            try testing.expectEqual(d, zui.text.graphemePrefix(buf[0..n], cut).len == cut);
        }
    };
    // The scripts the review found slow are decided, so the cursor never walks far for them.
    try testing.expectEqual(@as(?bool, true), decided(0x5e9, ' ')); // Hebrew
    try testing.expectEqual(@as(?bool, true), decided(' ', 0x5e9));
    try testing.expectEqual(@as(?bool, true), decided(0x5e9, 0x5dc));
    try testing.expectEqual(@as(?bool, true), decided(0x3ac, 0x3ad)); // Greek with tonos
    try testing.expectEqual(@as(?bool, true), decided(0x1f600, 0x1f600)); // two emoji
    try testing.expectEqual(@as(?bool, false), decided(0xe9, 0x301)); // a mark joins
    // And those that depend on what came before aren't.
    try testing.expectEqual(@as(?bool, null), decided(0x1f1e6, 0x1f1e7)); // half a flag, or a whole one
    try testing.expectEqual(@as(?bool, null), decided(0x200d, 0x1f600)); // a joiner after an emoji, or not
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
