//! Vim's text objects: what `iw`, `a"`, `i(` or `ip` is, from a position in a `Document`.
//! They follow Neovim's own steps (textobject.c); `zig build vim-compare` checks them.

const std = @import("std");
const Document = @import("Document.zig");
const motion = @import("motion.zig");
const Walk = motion.Walk;

pub const Kind = union(enum) {
    word: struct { big: bool },
    quote: u8,
    block: struct { open: u8, close: u8 },
    paragraph,
};

pub const Object = struct { kind: Kind, around: bool };

/// `start` to `end`. `inclusive`: the character at `end` is part of it.
pub const Found = struct {
    start: usize,
    end: usize,
    inclusive: bool = true,
    lines: bool = false,
};

/// The object at `at`, or null when there is none. `visual`: extends or replaces a selection, so an
/// end just before a line break is kept as Visual mode wants it.
pub fn find(doc: *const Document, at: usize, o: Object, count: usize, visual: bool) ?Found {
    return switch (o.kind) {
        .word => |w| word(doc, at, count, o.around, w.big),
        .quote => |q| quote(doc, at, count, o.around, q),
        .block => |b| block(doc, at, count, o.around, b.open, b.close, visual),
        .paragraph => paragraph(doc, at, count, o.around),
    };
}

/// The start of the run of one kind that `w` is in, in its line.
fn runStart(w: *Walk, big: bool) void {
    const c = w.class(big);
    while (!w.atStart()) {
        const here = w.at;
        _ = w.back();
        if (w.class(big) != c) {
            w.at = here;
            return;
        }
    }
}

fn word(doc: *const Document, at: usize, count: usize, around: bool, big: bool) ?Found {
    var w: Walk = .init(doc, at);
    runStart(&w, big);
    var f: Found = .{ .start = w.at, .end = w.at };
    const first = w;
    var white_after = false;
    if ((w.class(big) == .blank) == around) {
        if (!motion.wordEnd(&w, 1, big, true, true)) return null;
    } else {
        _ = motion.wordForward(&w, 1, big, true);
        if (w.atStart()) {
            _ = w.backChar();
        } else _ = w.back();
        white_after = around;
    }
    for (1..count) |_| {
        f.inclusive = true;
        if (w.nextChar() == .stuck) return null;
        if ((w.class(big) == .blank) == around) {
            if (!motion.wordEnd(&w, 1, big, true, true)) return null;
        } else {
            if (!motion.wordForward(&w, 1, big, true)) return null;
            // Not the line break.
            if (w.atStart()) f.inclusive = false else _ = w.back();
        }
    }
    // No blanks after it: take those before it, but not a line's indent.
    if (white_after and (w.class(big) != .blank or (w.atStart() and !f.inclusive))) {
        var s = first;
        if (!s.atStart()) {
            _ = s.back();
            runStart(&s, big);
            if (s.class(big) == .blank and !s.atStart()) f.start = s.at;
        }
    }
    f.end = w.at;
    return f;
}

fn quote(doc: *const Document, at: usize, count: usize, around: bool, q: u8) ?Found {
    const r = doc.lineRange(doc.lineOf(at));
    var start: usize = undefined;
    var end: usize = undefined;
    if (at < r.end and doc.byteAt(at) == q) {
        // On a quote: from the line's start, to tell an opening one from a closing one.
        start = r.start;
        while (true) {
            start = nextQuote(doc, start, r.end, q, false) orelse return null;
            if (start > at) return null;
            end = nextQuote(doc, start + 1, r.end, q, true) orelse return null;
            if (start <= at and at <= end) break;
            start = end + 1;
        }
    } else {
        start = prevQuote(doc, at, r.start, q) orelse
            (nextQuote(doc, at, r.end, q, false) orelse return null);
        end = nextQuote(doc, start + 1, r.end, q, true) orelse return null;
    }
    if (around) {
        const blanks = motion.blanksEnd(doc, end + 1, r.end);
        if (blanks > end + 1) {
            end = blanks - 1;
        } else while (start > r.start and motion.blankByte(doc.byteAt(start - 1))) {
            start -= 1;
        }
        return .{ .start = start, .end = end + 1, .inclusive = false };
    }
    if (count >= 2) return .{ .start = start, .end = end + 1, .inclusive = false };
    return .{ .start = start + 1, .end = end, .inclusive = false };
}

fn nextQuote(doc: *const Document, from: usize, end: usize, q: u8, escapes: bool) ?usize {
    var i = from;
    while (i < end) : (i += 1) {
        const c = doc.byteAt(i);
        if (c == q) return i;
        if (escapes and c == '\\') i += 1;
    }
    return null;
}

fn prevQuote(doc: *const Document, from: usize, start: usize, q: u8) ?usize {
    var i = from;
    while (i > start) {
        i -= 1;
        var n: usize = 0;
        while (i - n > start and doc.byteAt(i - n - 1) == '\\') n += 1;
        if (n & 1 == 1) {
            i -= n;
        } else if (doc.byteAt(i) == q) return i;
    }
    return null;
}

fn block(doc: *const Document, at: usize, count: usize, around: bool, open: u8, close: u8, visual: bool) ?Found {
    var from = at;
    if (open == '{') {
        // The indent before a block counts as in it.
        var w: Walk = .init(doc, from);
        while (w.at < motion.firstText(doc, w.r)) if (w.next() != .inside) break;
        from = w.at;
    }
    // On the opening one: this block.
    if (from < doc.len() and doc.byteAt(from) == open) from += 1;
    return blockFrom(doc, from, count, around, open, close, visual);
}

fn blockFrom(doc: *const Document, from: usize, count: usize, around: bool, open: u8, close: u8, visual: bool) ?Found {
    var start = from;
    if (motion.opening(doc, from, open, close) == null) {
        // In none: the next one (Neovim).
        for (0..count) |_| {
            if (start >= doc.len()) return null;
            start = motion.closing(doc, doc.clusterEnd(start), close, open) orelse return null;
        }
    } else for (0..count) |_| {
        start = motion.opening(doc, start, open, close) orelse return null;
    }
    return blockAt(doc, start, around, open, close, visual);
}

/// The block that `start` opens.
fn blockAt(doc: *const Document, start: usize, around: bool, open: u8, close: u8, visual: bool) ?Found {
    const end = motion.closing(doc, start + 1, open, close) orelse return null;
    if (around) return .{ .start = start, .end = end };
    var s: Walk = .init(doc, start);
    _ = s.nextChar();
    var e: Walk = .init(doc, end);
    var whole_lines = e.atStart();
    _ = e.backChar();
    // Only blanks before it: they and the line break aren't in it.
    while (motion.firstText(doc, e.r) > e.at) {
        whole_lines = true;
        if (e.backChar() != .inside) break;
    }
    if (whole_lines) {
        if (visual) {
            if (e.at < e.r.end) _ = e.next();
            return .{ .start = s.at, .end = e.at };
        }
        _ = e.nextChar();
        return .{ .start = s.at, .end = e.at, .inclusive = false };
    }
    if (s.at <= e.at) return .{ .start = s.at, .end = e.at };
    return .{ .start = s.at, .end = s.at, .inclusive = false };
}

/// Visual: the block around what is selected already (`lo` to `hi`), a bigger one than that.
pub fn outerBlock(doc: *const Document, lo: usize, hi: usize, count: usize, around: bool, open: u8, close: u8) ?Found {
    const f = blockFrom(doc, lo, count, around, open, close, true) orelse return null;
    const inside = motion.opening(doc, lo, open, close) != null;
    if (!inside or f.start < lo or f.end > hi or f.start == f.end) return f;
    var w: Walk = .init(doc, lo);
    _ = w.backChar();
    return blockAt(doc, motion.opening(doc, w.at, open, close) orelse return null, around, open, close, true);
}

/// Visual: where `count` more words take the selection's end from `at`.
pub fn moreWords(doc: *const Document, at: usize, forward: bool, around: bool, big: bool, count: usize) ?usize {
    var w: Walk = .init(doc, at);
    for (0..count) |_| {
        if (forward) {
            if (w.nextChar() == .stuck) return null;
            if ((w.class(big) == .blank) == around) {
                if (!motion.wordEnd(&w, 1, big, true, true)) return null;
            } else {
                if (!motion.wordForward(&w, 1, big, true)) return null;
                if (!w.atStart()) _ = w.back();
            }
        } else {
            if (w.backChar() == .stuck) return null;
            if (around != (w.class(big) != .blank)) {
                if (!motion.wordBack(&w, 1, big, true)) return null;
            } else {
                if (!motion.wordEndBack(&w, 1, big, true)) return null;
                _ = w.nextChar();
            }
        }
    }
    return w.at;
}

/// Visual: the line `count` more paragraphs take the selection's end to, from `from`.
pub fn moreParagraphs(doc: *const Document, from: usize, forward: bool, around: bool, count: usize) ?usize {
    const last = doc.lineCount() - 1;
    const end = if (forward) last else 0;
    var line = from;
    for (0..count) |_| {
        if (line == end) return null;
        var before: ?bool = null;
        for (0..2) |_| {
            line = if (forward) line + 1 else line - 1;
            const blank = motion.blankLine(doc, line);
            if (before == blank) {
                line = if (forward) line - 1 else line + 1;
                break;
            }
            while (line != end and motion.blankLine(doc, if (forward) line + 1 else line - 1) == blank) line = if (forward) line + 1 else line - 1;
            if (!around or line == end) break;
            before = blank;
        }
    }
    return line;
}

fn paragraph(doc: *const Document, at: usize, count: usize, around: bool) ?Found {
    const last = doc.lineCount() - 1;
    var start = doc.lineOf(at);
    const on_blank = motion.blankLine(doc, start);
    while (start > 0 and motion.blankLine(doc, start - 1) == on_blank) start -= 1;
    // `end` is one past the lines taken so far.
    var end = start;
    while (end <= last and motion.blankLine(doc, end)) end += 1;
    var left = count;
    if (!around and on_blank) left -= 1;
    while (left > 0) {
        left -= 1;
        if (end > last) return null;
        const blanks = !around and motion.blankLine(doc, end);
        if (!blanks) while (end <= last and !motion.blankLine(doc, end)) {
            end += 1;
        };
        if (left == 0 and on_blank and around) break;
        if (around or blanks) while (end <= last and motion.blankLine(doc, end)) {
            end += 1;
        };
    }
    if (around and !on_blank and !motion.blankLine(doc, end - 1)) {
        while (start > 0 and motion.blankLine(doc, start - 1)) start -= 1;
    }
    return .{ .start = doc.lineStart(start), .end = doc.lineStart(end - 1), .lines = true };
}

const testing = std.testing;

fn expectObject(text: []const u8, at: usize, o: Object, want: ?[]const u8) !void {
    var d: Document = try .init(testing.allocator, text);
    defer d.deinit();
    const f = find(&d, at, o, 1, false) orelse return testing.expectEqual(want, null);
    const end = if (f.lines) d.lineRange(d.lineOf(f.end)).end else if (f.inclusive) d.clusterEnd(f.end) else f.end;
    try testing.expectEqualStrings(want.?, d.slice(.{ .start = f.start, .end = end }));
}

test "words, quotes, brackets and paragraphs" {
    const w: Kind = .{ .word = .{ .big = false } };
    try expectObject("one two three", 5, .{ .kind = w, .around = false }, "two");
    try expectObject("one two three", 5, .{ .kind = w, .around = true }, "two ");
    try expectObject("one two", 5, .{ .kind = w, .around = true }, " two");
    try expectObject("say \"hi you\" now", 6, .{ .kind = .{ .quote = '"' }, .around = false }, "hi you");
    try expectObject("say \"hi you\" now", 0, .{ .kind = .{ .quote = '"' }, .around = true }, "\"hi you\" ");
    try expectObject("say \"hi", 5, .{ .kind = .{ .quote = '"' }, .around = false }, null);
    const b: Kind = .{ .block = .{ .open = '(', .close = ')' } };
    try expectObject("f(a, (b))", 3, .{ .kind = b, .around = false }, "a, (b)");
    try expectObject("f(a, (b))", 6, .{ .kind = b, .around = true }, "(b)");
    try expectObject("a\nb\n\nc", 0, .{ .kind = .paragraph, .around = false }, "a\nb");
    try expectObject("a\nb\n\nc", 0, .{ .kind = .paragraph, .around = true }, "a\nb\n");
}
