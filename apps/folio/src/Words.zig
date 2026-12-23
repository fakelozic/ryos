//! How many words a document has, counted line by line: after an edit only the lines it touched are
//! counted again. A big text is counted in slices between frames, so it never holds up a key.

const std = @import("std");
const core = @import("core");

const Document = core.Document;
const Words = @This();

/// How many bytes one slice looks at: well under half a millisecond.
const slice_bytes = 128 << 10;

/// The words in each line.
lines: std.ArrayList(u32) = .empty,
total: usize = 0,
/// The document's version `lines` is about.
version: u64 = 0,
/// Lines still to be counted.
from: usize = 0,
to: usize = 0,
/// How far the first of those was counted, and what was found so far.
at: usize = 0,
found: u32 = 0,
last: Last = .other,
/// Nothing was counted yet.
fresh: bool = true,

/// What the last character was: a `joint` is a ' or - right after a letter, which a letter can go on from.
const Last = enum { letter, joint, other };

pub fn deinit(w: *Words, gpa: std.mem.Allocator) void {
    w.lines.deinit(gpa);
    w.* = undefined;
}

/// Counts for at most a slice. True when there is more to do.
pub fn step(w: *Words, gpa: std.mem.Allocator, doc: *const Document) error{OutOfMemory}!bool {
    try w.follow(gpa, doc);
    var left: usize = slice_bytes;
    while (w.from < w.to) {
        const r = doc.lineRange(w.from);
        const start = r.start + w.at;
        var end = @min(r.end, start + left);
        // Not in the middle of a character.
        while (end < r.end and end > start and doc.byteAt(end) & 0xc0 == 0x80) end -= 1;
        for (doc.bytes(.{ .start = start, .end = end })) |part| w.take(part);
        w.at += end - start;
        if (end < r.end) return true;
        w.total = w.total - w.lines.items[w.from] + w.found;
        w.lines.items[w.from] = w.found;
        w.from += 1;
        w.begin();
        // Empty lines take time too.
        left -|= end - start + 16;
        if (left == 0) break;
    }
    if (w.from < w.to) return true;
    w.fresh = false;
    return false;
}

/// The words of all of it, or null while they are counted for the first time.
pub fn count(w: *const Words) ?usize {
    return if (w.fresh) null else w.total;
}

fn begin(w: *Words) void {
    w.at = 0;
    w.found = 0;
    w.last = .other;
}

/// Makes the lines those of `doc` now, and notes which to count.
fn follow(w: *Words, gpa: std.mem.Allocator, doc: *const Document) error{OutOfMemory}!void {
    const items = &w.lines.items;
    if (items.len > 0 and w.version == doc.version) return;
    const lines = doc.lineCount();
    const c = (if (items.len > 0) doc.changedSince(w.version) else null) orelse {
        w.lines.clearRetainingCapacity();
        try w.lines.appendNTimes(gpa, 0, lines);
        w.total = 0;
        w.from = 0;
        w.to = lines;
        w.version = doc.version;
        return w.begin();
    };
    const old_end: usize = @intCast(@as(isize, @intCast(c.end)) - c.delta);
    // What was counted for the changed lines stays until they are counted again, so that the number
    // doesn't jump while someone types.
    if (c.end > old_end) {
        @memset(try w.lines.addManyAt(gpa, old_end, c.end - old_end), 0);
    } else if (c.end < old_end) {
        for (items.*[c.end..old_end]) |n| w.total -= n;
        w.lines.replaceRangeAssumeCapacity(c.end, old_end - c.end, &.{});
    }
    w.version = doc.version;
    std.debug.assert(items.len == lines);
    if (w.from == w.to) {
        w.from = c.first;
        w.to = c.end;
        return w.begin();
    }
    const move = struct {
        fn f(i: usize, by: isize) usize {
            return @intCast(@as(isize, @intCast(i)) + by);
        }
    }.f;
    if (w.from >= c.first) {
        w.from = c.first;
        w.begin();
    }
    w.to = if (w.to >= old_end) @max(move(w.to, c.delta), c.end) else @max(w.to, c.end);
}

fn take(w: *Words, bytes: []const u8) void {
    var i: usize = 0;
    while (i < bytes.len) {
        const c = bytes[i];
        if (c < 0x80) {
            i += 1;
            w.char(ascii[c]);
            continue;
        }
        const n = @min(std.unicode.utf8ByteSequenceLength(c) catch 1, bytes.len - i);
        const code: u21 = std.unicode.utf8Decode(bytes[i..][0..n]) catch 0xfffd;
        i += n;
        switch (code) {
            // Accents belong to the letter before them.
            0x300...0x36f => {},
            0x2019 => w.char(.joint),
            0xaa, 0xb5, 0xba => w.char(.letter),
            0x80...0xa9, 0xab...0xb4, 0xb6...0xb9, 0xbb...0xbf, 0xd7, 0xf7, 0x2000...0x2018, 0x201a...0x2bff, 0x3000...0x3004, 0x3008...0x3020, 0xfe00...0xfe4f, 0xff00...0xff0f, 0xfffd, 0x1f000...0x1faff => w.char(.other),
            else => w.char(.letter),
        }
    }
}

inline fn char(w: *Words, c: Last) void {
    switch (c) {
        .letter => {
            w.found += @intFromBool(w.last == .other);
            w.last = .letter;
        },
        .joint => w.last = if (w.last == .letter) .joint else .other,
        .other => w.last = .other,
    }
}

const ascii: [128]Last = t: {
    var t: [128]Last = @splat(.other);
    for (0..128) |c| {
        if (std.ascii.isAlphanumeric(c)) t[c] = .letter;
    }
    t['\''] = .joint;
    t['-'] = .joint;
    break :t t;
};

const testing = std.testing;

fn expectCount(want: usize, text: []const u8) !void {
    var doc: Document = try .init(testing.allocator, text);
    defer doc.deinit();
    var w: Words = .{};
    defer w.deinit(testing.allocator);
    try testing.expect(!try w.step(testing.allocator, &doc));
    try testing.expectEqual(want, w.count().?);
}

test "words as the design counts them" {
    try expectCount(0, "");
    try expectCount(0, " - ' \n# *\n");
    try expectCount(2, "It's well-known");
    try expectCount(2, "It\u{2019}s well--");
    try expectCount(2, "a--b");
    try expectCount(3, "one two\nthree");
    try expectCount(4, "caf\u{e9} cafe\u{301} na\u{ef}ve \u{44f}");
    try expectCount(1, "\u{1f600} 35mm \u{2014}");
}

test "after any edits the count is that of counting afresh, also while a big text is still being counted" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(11);
    const random = prng.random();
    for (0..20) |round| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);
        const pieces = [_][]const u8{ "word ", "it's", "\n", "-", "\u{e9}", "x", " ", "\n\n" };
        const size: usize = if (round % 4 == 0) 300_000 else 200;
        while (text.items.len < size) try text.appendSlice(gpa, pieces[random.uintLessThan(usize, pieces.len)]);
        var doc: Document = try .init(gpa, text.items);
        defer doc.deinit();
        var w: Words = .{};
        defer w.deinit(gpa);
        for (0..60) |_| {
            if (random.boolean()) _ = try w.step(gpa, &doc);
            for (0..random.uintAtMost(usize, 3)) |_| {
                const a = doc.floorBoundary(random.uintAtMost(usize, doc.len()));
                const b = doc.floorBoundary(@min(doc.len(), a + random.uintAtMost(usize, 30)));
                try doc.replace(.{ .start = @min(a, b), .end = @max(a, b) }, pieces[random.uintLessThan(usize, pieces.len)]);
            }
        }
        while (try w.step(gpa, &doc)) {}
        const now = try doc.copy(gpa, .{ .start = 0, .end = doc.len() });
        defer gpa.free(now);
        try expectSame(now, w.count().?);
    }
}

fn expectSame(text: []const u8, got: usize) !void {
    var w: Words = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    var want: usize = 0;
    while (lines.next()) |line| {
        w.begin();
        w.take(line);
        want += w.found;
    }
    try testing.expectEqual(want, got);
}
