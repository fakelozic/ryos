//! Finding literal text: in one slice, and in a `Document` in either direction. Used by `/` and by
//! the search through a folder.
//!
//! Case: a query without a capital finds any case, one with a capital only itself ("smart case", as
//! the approved design does). Only A to Z have case here.

const std = @import("std");
const Document = @import("Document.zig");
const motion = @import("motion.zig");

pub const Query = struct {
    needle: []const u8,
    /// Any case of A to Z matches.
    fold: bool = false,
    /// Only whole words (`*`).
    whole: bool = false,

    pub fn smart(needle: []const u8) Query {
        for (needle) |c| if (std.ascii.isUpper(c)) return .{ .needle = needle };
        return .{ .needle = needle, .fold = true };
    }
};

const block = 32;
const V = @Vector(block, u8);

/// Where `q` is in `hay`, at or after `from`. An empty query is nowhere. (`whole` isn't looked at.)
pub fn find(hay: []const u8, from: usize, q: Query) ?usize {
    const n = q.needle.len;
    if (n == 0 or hay.len < n) return null;
    // Compare the first and the last byte of 32 places at once, then the rest of the few that fit
    // (Mula, "SIMD-friendly algorithms for substring searching").
    const a = lead(q, 0);
    const z = lead(q, n - 1);
    var i = from;
    while (i + n - 1 + block <= hay.len) : (i += block) {
        const first: V = hay[i..][0..block].*;
        const last: V = hay[i + n - 1 ..][0..block].*;
        const hit_a = (first | @as(V, @splat(a.mask))) == @as(V, @splat(a.byte));
        const hit_z = (last | @as(V, @splat(z.mask))) == @as(V, @splat(z.byte));
        var bits = @as(u32, @bitCast(hit_a)) & @as(u32, @bitCast(hit_z));
        while (bits != 0) : (bits &= bits - 1) {
            const at = i + @ctz(bits);
            if (same(hay[at..][0..n], q)) return at;
        }
    }
    while (i + n <= hay.len) : (i += 1) if (same(hay[i..][0..n], q)) return i;
    return null;
}

/// The last place `q` is in `hay`.
pub fn findLast(hay: []const u8, q: Query) ?usize {
    var best: ?usize = null;
    var at: usize = 0;
    while (find(hay, at, q)) |i| : (at = i + 1) best = i;
    return best;
}

fn lead(q: Query, i: usize) struct { byte: u8, mask: u8 } {
    const c = q.needle[i];
    if (q.fold and std.ascii.isAlphabetic(c)) return .{ .byte = c | 0x20, .mask = 0x20 };
    return .{ .byte = c, .mask = 0 };
}

fn same(a: []const u8, q: Query) bool {
    return if (q.fold) std.ascii.eqlIgnoreCase(a, q.needle) else std.mem.eql(u8, a, q.needle);
}

/// The first match that starts in `r`. It may end past `r`.
pub fn inDocument(doc: *const Document, q: Query, r: Document.Range) ?usize {
    const n = q.needle.len;
    if (n == 0) return null;
    var at = r.start;
    while (at < r.end) {
        const i = firstIn(doc, q, at, r.end) orelse return null;
        if (!q.whole or isWord(doc, i, n)) return i;
        at = i + 1;
    }
    return null;
}

/// The last match that starts in `r`.
pub fn inDocumentBack(doc: *const Document, q: Query, r: Document.Range) ?usize {
    const n = q.needle.len;
    if (n == 0) return null;
    const step = 64 << 10;
    var end = r.end;
    while (end > r.start) {
        const start = if (end - r.start > step) end - step else r.start;
        var best: ?usize = null;
        var at = start;
        while (inDocument(doc, q, .{ .start = at, .end = end })) |i| : (at = i + 1) best = i;
        if (best) |b| return b;
        end = start;
    }
    return null;
}

fn firstIn(doc: *const Document, q: Query, from: usize, end: usize) ?usize {
    const n = q.needle.len;
    // Matches may start before `end` and go past it.
    const parts = doc.bytes(.{ .start = from, .end = @min(doc.len(), end + n - 1) });
    if (find(parts[0], 0, q)) |i| return from + i;
    if (parts[1].len == 0) return null;
    // Across the two parts.
    const tail = @min(n - 1, parts[0].len);
    var i = parts[0].len - tail;
    next: while (i < parts[0].len) : (i += 1) {
        for (q.needle, i..) |c, j| {
            if (j >= parts[0].len + parts[1].len) break :next;
            const h = if (j < parts[0].len) parts[0][j] else parts[1][j - parts[0].len];
            const eq = if (q.fold) std.ascii.toLower(h) == std.ascii.toLower(c) else h == c;
            if (!eq) continue :next;
        }
        return from + i;
    }
    if (find(parts[1], 0, q)) |j| return from + parts[0].len + j;
    return null;
}

fn isWord(doc: *const Document, at: usize, n: usize) bool {
    if (at > 0 and wordAt(doc, doc.prevBoundary(at))) return false;
    return at + n >= doc.len() or !wordAt(doc, at + n);
}

fn wordAt(doc: *const Document, at: usize) bool {
    return motion.classOf(motion.charAt(doc, at), false) == .word;
}

const testing = std.testing;

test "find agrees with the plain search, at every place and length" {
    var prng: std.Random.DefaultPrng = .init(7);
    const rnd = prng.random();
    var hay: [300]u8 = undefined;
    var low: [300]u8 = undefined;
    for (0..3000) |_| {
        const len = rnd.uintAtMost(usize, hay.len);
        for (hay[0..len], low[0..len]) |*c, *l| {
            c.* = "abAB."[rnd.uintLessThan(usize, 5)];
            l.* = std.ascii.toLower(c.*);
        }
        var needle: [5]u8 = undefined;
        const n = rnd.intRangeAtMost(usize, 1, 5);
        for (needle[0..n]) |*c| c.* = "ab."[rnd.uintLessThan(usize, 3)];
        const from = rnd.uintAtMost(usize, len);
        const want = std.mem.findPos(u8, low[0..len], from, needle[0..n]);
        try testing.expectEqual(want, find(hay[0..len], from, .smart(needle[0..n])));
        try testing.expectEqual(std.mem.findPos(u8, hay[0..len], from, needle[0..n]), find(hay[0..len], from, .{ .needle = needle[0..n] }));
    }
}

test "in a document: across the gap, backwards, whole words" {
    var d: Document = try .init(testing.allocator, "one tone on one");
    defer d.deinit();
    // The gap inside "tone".
    try d.replace(.{ .start = 6, .end = 6 }, "x");
    try d.replace(.{ .start = 6, .end = 7 }, "");
    const all: Document.Range = .{ .start = 0, .end = d.len() };
    const q: Query = .smart("one");
    try testing.expectEqual(@as(?usize, 5), inDocument(&d, q, .{ .start = 1, .end = d.len() }));
    try testing.expectEqual(@as(?usize, 12), inDocumentBack(&d, q, all));
    try testing.expectEqual(@as(?usize, 5), inDocumentBack(&d, q, .{ .start = 0, .end = 12 }));
    var w = q;
    w.whole = true;
    try testing.expectEqual(@as(?usize, 12), inDocument(&d, w, .{ .start = 1, .end = d.len() }));
    try testing.expectEqual(@as(?usize, null), inDocument(&d, .smart("One"), all));
}
