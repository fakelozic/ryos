//! Where Vim's motions go, over a `Document`: words, brackets, paragraphs, characters in a line.
//! Pure: nothing here changes the text or remembers anything. `Editor` adds what needs memory (the
//! kept column, `;`, `n`).
//!
//! The word motions follow Neovim's own steps (textobject.c) on purpose: their edge cases (the last
//! word of a line, an empty line, the end of the file) are the behaviour, and
//! `zig build vim-compare` checks them against a real nvim.

const std = @import("std");
const Document = @import("Document.zig");

/// A position walking over the text as Vim's does: from a line's last character onto its end, and
/// from there to the next line's start.
pub const Walk = struct {
    doc: *const Document,
    line: usize,
    r: Document.Range,
    at: usize,

    pub fn init(doc: *const Document, at: usize) Walk {
        const line = doc.lineOf(at);
        return .{ .doc = doc, .line = line, .r = doc.lineRange(line), .at = at };
    }

    pub const Step = enum {
        /// Onto another character.
        inside,
        /// Onto the line's end, after its last character.
        end,
        /// Onto another line.
        line,
        /// It couldn't move: the text ends (or begins) here.
        stuck,
    };

    /// One character on.
    pub fn next(w: *Walk) Step {
        if (w.at < w.r.end) {
            w.at = @min(w.doc.clusterEnd(w.at), w.r.end);
            return if (w.at < w.r.end) .inside else .end;
        }
        if (w.line + 1 >= w.doc.lineCount()) return .stuck;
        w.toLine(w.line + 1);
        return .line;
    }

    /// One character back; from a line's start onto the end of the line before.
    pub fn back(w: *Walk) Step {
        if (w.at > w.r.start) {
            w.at = w.doc.prevBoundary(w.at);
            return .inside;
        }
        if (w.line == 0) return .stuck;
        w.toLine(w.line - 1);
        w.at = w.r.end;
        return .line;
    }

    /// `next`, but not staying on the end of a line that has characters.
    pub fn nextChar(w: *Walk) Step {
        const s = w.next();
        if (s == .end) return w.next();
        return s;
    }

    /// `back`, but not staying on the end of a line that has characters.
    pub fn backChar(w: *Walk) Step {
        const s = w.back();
        if (s == .line and w.at > w.r.start) return w.back();
        return s;
    }

    pub fn toLine(w: *Walk, line: usize) void {
        w.line = line;
        w.r = w.doc.lineRange(line);
        w.at = w.r.start;
    }

    pub fn atStart(w: *const Walk) bool {
        return w.at == w.r.start;
    }

    pub fn emptyLine(w: *const Walk) bool {
        return w.r.len() == 0;
    }

    pub fn class(w: *const Walk, big: bool) Class {
        if (w.at >= w.r.end) return .blank;
        return classOf(charAt(w.doc, w.at), big);
    }

    /// Moves while the class is `c`. True when the text ended.
    fn skip(w: *Walk, c: Class, big: bool, forward: bool) bool {
        while (w.class(big) == c) {
            if ((if (forward) w.next() else w.back()) == .stuck) return true;
        }
        return false;
    }
};

/// What kind of character it is, for words: a word is a run of one kind. Neovim's `utf_class`.
pub const Class = enum { blank, punctuation, word, hiragana, katakana, han, hangul, emoji };

pub fn classOf(c: u21, big: bool) Class {
    if (c == ' ' or c == '\t' or c == 0 or c == 0xa0 or c == 0x3000 or (c >= 0x2000 and c <= 0x200a)) return .blank;
    if (big) return .word;
    if (c < 0x80) return if (std.ascii.isAlphanumeric(@intCast(c)) or c == '_') .word else .punctuation;
    return switch (c) {
        0x80...0xa9, 0xab...0xb4, 0xb6...0xb9, 0xbb...0xbf, 0xd7, 0xf7 => .punctuation,
        0x200b...0x2070, 0x207a...0x207e, 0x208a...0x208e, 0x20a0...0x20cf => .punctuation,
        0x2100...0x214f => .word,
        0x2190...0x2bff => if (c >= 0x2600 and c <= 0x27bf) .emoji else .punctuation,
        0x3001...0x3020 => .punctuation,
        0x3040...0x309f => .hiragana,
        0x30a0...0x30ff => .katakana,
        0x3400...0x9fff, 0xf900...0xfaff, 0x20000...0x3fffd => .han,
        0xac00...0xd7a3 => .hangul,
        0xff00...0xff0f, 0xff1a...0xff20, 0xff3b...0xff40, 0xff5b...0xff65 => .punctuation,
        0x1f000...0x1faff => .emoji,
        else => .word,
    };
}

/// The character at `at` (U+FFFD for bytes that aren't UTF-8).
pub fn charAt(doc: *const Document, at: usize) u21 {
    const first = doc.byteAt(at);
    if (first < 0x80) return first;
    const n = std.unicode.utf8ByteSequenceLength(first) catch return 0xfffd;
    if (at + n > doc.len()) return 0xfffd;
    var buf: [4]u8 = undefined;
    for (buf[0..n], at..) |*b, i| b.* = doc.byteAt(i);
    return std.unicode.utf8Decode(buf[0..n]) catch 0xfffd;
}

pub fn blankByte(c: u8) bool {
    return c == ' ' or c == '\t';
}

/// Where the first character of `r` that isn't a blank is, or its end.
pub fn firstText(doc: *const Document, r: Document.Range) usize {
    return blanksEnd(doc, r.start, r.end);
}

/// Where the blanks from `from` on end, at most at `end`. A blank with a mark on it is no blank.
pub fn blanksEnd(doc: *const Document, from: usize, end: usize) usize {
    var at = from;
    while (at < end and blankByte(doc.byteAt(at))) at += 1;
    if (at == from or at == end or doc.byteAt(at) < 0x80) return at;
    return doc.floorBoundary(at);
}

/// `at` is in its line's leading blanks, or on the first character after them.
pub fn inIndent(doc: *const Document, r: Document.Range, at: usize) bool {
    return firstText(doc, r) >= at;
}

/// Nothing but blanks.
pub fn blankLine(doc: *const Document, line: usize) bool {
    const r = doc.lineRange(line);
    return firstText(doc, r) == r.end;
}

/// Each motion moves the walk and says whether it worked. One that failed may have moved anyway:
/// Vim uses that with an operator (`dw` on the last word) and drops it without one.
/// `w`. `op`: an operator waits, so the last word stops at its line's end.
pub fn wordForward(w: *Walk, count: usize, big: bool, op: bool) bool {
    var n = count;
    while (n > 0) {
        n -= 1;
        const c = w.class(big);
        const last_line = w.line + 1 == w.doc.lineCount();
        var s = w.next();
        if (s == .stuck or (s != .inside and last_line)) return false;
        if (s != .inside and op and n == 0) return true;
        if (c != .blank) while (w.class(big) == c) {
            s = w.next();
            if (s == .stuck or (s != .inside and op and n == 0)) return true;
        };
        while (w.class(big) == .blank) {
            if (w.emptyLine()) break;
            s = w.next();
            if (s == .stuck or (s != .inside and (last_line or (op and n == 0)))) return true;
        }
    }
    return true;
}

/// `b`.
pub fn wordBack(w: *Walk, count: usize, big: bool, stop_first: bool) bool {
    var stop = stop_first;
    for (0..count) |_| {
        const c = w.class(big);
        if (w.back() == .stuck) return false;
        done: {
            if (!stop or c == w.class(big) or c == .blank) {
                while (w.class(big) == .blank) {
                    if (w.atStart() and w.emptyLine()) break :done;
                    if (w.back() == .stuck) return true;
                }
                if (w.skip(w.class(big), big, false)) return true;
            }
            _ = w.next();
        }
        stop = false;
    }
    return true;
}

/// `e`. `stop_first`: at a word's end stay there (`cw`). `empty`: an empty line is a word.
pub fn wordEnd(w: *Walk, count: usize, big: bool, stop_first: bool, empty: bool) bool {
    var stop = stop_first;
    for (0..count) |_| {
        const c = w.class(big);
        if (w.next() == .stuck) return false;
        done: {
            if (c != .blank and w.class(big) == c) {
                if (w.skip(c, big, true)) return false;
            } else if (!stop or c == .blank) {
                while (w.class(big) == .blank) {
                    if (empty and w.emptyLine()) break :done;
                    if (w.next() == .stuck) return false;
                }
                if (w.skip(w.class(big), big, true)) return false;
            }
            _ = w.back();
        }
        stop = false;
    }
    return true;
}

/// `ge`. `op`: stop at the line's end when it is crossed.
pub fn wordEndBack(w: *Walk, count: usize, big: bool, op: bool) bool {
    for (0..count) |_| {
        const c = w.class(big);
        var s = w.back();
        if (s == .stuck) return false;
        if (op and s == .line) return true;
        if (c != .blank) while (w.class(big) == c) {
            s = w.back();
            if (s == .stuck or (op and s == .line)) return true;
        };
        while (w.class(big) == .blank) {
            if (w.atStart() and w.emptyLine()) break;
            s = w.back();
            if (s == .stuck or (op and s == .line)) return true;
        }
    }
    return true;
}

pub const Find = struct {
    char: u21,
    forward: bool,
    /// `t` and `T`: stop beside it.
    till: bool,
};

/// `f F t T`, and `;` and `,` (`again`: a `t` already beside its character goes on to the next).
/// Null when there aren't `count` of them in the line.
pub fn findInLine(doc: *const Document, at: usize, f: Find, count: usize, again: bool) ?usize {
    const r = doc.lineRange(doc.lineOf(at));
    var here = at;
    var beside_counts = !(again and f.till and count == 1);
    var left = count;
    var before = here;
    while (left > 0) {
        before = here;
        if (f.forward) {
            if (here >= r.end) return null;
            here = @min(doc.clusterEnd(here), r.end);
            if (here >= r.end) return null;
        } else {
            if (here <= r.start) return null;
            here = doc.prevBoundary(here);
        }
        if (charAt(doc, here) == f.char and beside_counts) left -= 1;
        beside_counts = true;
    }
    return if (f.till) before else here;
}

fn pairOf(c: u8) ?struct { other: u8, forward: bool } {
    return switch (c) {
        '(' => .{ .other = ')', .forward = true },
        '[' => .{ .other = ']', .forward = true },
        '{' => .{ .other = '}', .forward = true },
        ')' => .{ .other = '(', .forward = false },
        ']' => .{ .other = '[', .forward = false },
        '}' => .{ .other = '{', .forward = false },
        else => null,
    };
}

/// `%`: from the first bracket at or after `at` in its line to its partner.
pub fn matching(doc: *const Document, at: usize) ?usize {
    const r = doc.lineRange(doc.lineOf(at));
    // After the line's last character (Visual): from that one.
    var i = if (at == r.end and r.len() > 0) doc.prevBoundary(at) else at;
    while (i < r.end) : (i += 1) {
        const c = doc.byteAt(i);
        const p = pairOf(c) orelse continue;
        return if (p.forward) closing(doc, i + 1, c, p.other) else opening(doc, i, p.other, c);
    }
    return null;
}

/// The `close` that ends a block whose inside starts at `from`.
pub fn closing(doc: *const Document, from: usize, open: u8, close: u8) ?usize {
    var depth: usize = 0;
    const parts = doc.bytes(.{ .start = from, .end = doc.len() });
    var base = from;
    for (parts) |part| {
        var i: usize = 0;
        while (std.mem.findAnyPos(u8, part, i, &.{ open, close })) |j| : (i = j + 1) {
            if (part[j] == open) {
                depth += 1;
            } else {
                if (depth == 0) return base + j;
                depth -= 1;
            }
        }
        base += part.len;
    }
    return null;
}

/// The `open` before `before` whose block isn't closed yet there.
pub fn opening(doc: *const Document, before: usize, open: u8, close: u8) ?usize {
    var depth: usize = 0;
    var i = before;
    while (i > 0) {
        i -= 1;
        const c = doc.byteAt(i);
        if (c == close) {
            depth += 1;
        } else if (c == open) {
            if (depth == 0) return i;
            depth -= 1;
        }
    }
    return null;
}

pub const Paragraph = struct { line: usize, last_char: bool };

/// `{` and `}`: the line it goes to. `last_char`: the end of the text, so onto its last character.
pub fn paragraph(doc: *const Document, from: usize, forward: bool, count: usize) ?Paragraph {
    const last = doc.lineCount() - 1;
    var line = from;
    for (0..count) |i| {
        var text_seen = false;
        var first = true;
        while (true) : (first = false) {
            const empty = doc.lineRange(line).len() == 0;
            if (!empty) text_seen = true;
            if (!first and text_seen and empty) break;
            if (if (forward) line == last else line == 0) {
                if (i + 1 < count) return null;
                break;
            }
            if (forward) line += 1 else line -= 1;
        }
    }
    return .{ .line = line, .last_char = forward and line == last };
}

const testing = std.testing;

test "word motions stop where Vim's do" {
    var d: Document = try .init(testing.allocator, "ab cd.ef\n\n  gh\nend");
    defer d.deinit();
    const stops = [_]usize{ 0, 3, 5, 6, 9, 12, 15 };
    var w: Walk = .init(&d, 0);
    for (stops[1..]) |want| {
        try testing.expect(wordForward(&w, 1, false, false));
        try testing.expectEqual(want, w.at);
    }
    var i = stops.len - 1;
    while (i > 0) {
        i -= 1;
        try testing.expect(wordBack(&w, 1, false, false));
        try testing.expectEqual(stops[i], w.at);
    }
    try testing.expect(!wordBack(&w, 1, false, false));
}

test "finding a character, and going on past the one beside it" {
    var d: Document = try .init(testing.allocator, "a,b,c");
    defer d.deinit();
    const t: Find = .{ .char = ',', .forward = true, .till = true };
    try testing.expectEqual(@as(?usize, 0), findInLine(&d, 0, t, 1, false));
    try testing.expectEqual(@as(?usize, 2), findInLine(&d, 0, t, 1, true));
    try testing.expectEqual(@as(?usize, null), findInLine(&d, 0, t, 3, false));
    try testing.expectEqual(@as(?usize, 1), findInLine(&d, 4, .{ .char = ',', .forward = false, .till = false }, 2, false));
}

test "brackets nest" {
    var d: Document = try .init(testing.allocator, "f(a(b)c) [x");
    defer d.deinit();
    try testing.expectEqual(@as(?usize, 7), matching(&d, 0));
    try testing.expectEqual(@as(?usize, 1), matching(&d, 7));
    try testing.expectEqual(@as(?usize, 5), matching(&d, 2));
    try testing.expectEqual(@as(?usize, null), matching(&d, 9));
}
