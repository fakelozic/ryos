//! One source line laid out for the screen: where each grapheme cluster sits, and how the line
//! wraps into rows at the editor's width. Drawing, the cursor, clicks and the status bar's column
//! all read the same `LineLayout`, so they always agree.
//!
//! Positions come from zui's `text.Pen` (the font's advances and kerning), never from a column
//! count times a cell width: proportional fonts are coming (PLAN.md §3).
//!
//! Wrapping follows the reference's CodeMirror (`white-space: pre-wrap; word-wrap: break-word`):
//! a row breaks after a run of spaces, spaces at a row's end hang past the edge instead of
//! wrapping, and a word wider than the row breaks between clusters. A tab reaches the next
//! multiple of `tab_size` spaces, counted from the line's start (CodeMirror counts columns the
//! same way, and the reference sets `tabSize: 2`).
//!
//! **Long lines** (review F1-final 3). A line of up to `piece_max` bytes is one piece, laid out
//! as above. A longer one is cut into pieces of `piece_min` to `piece_max` bytes, at word starts
//! the text itself picks (content-defined cuts, as rsync and backup tools cut files), so an edit
//! moves only the cuts near it. Each piece keeps its layout and a hash of its bytes; laying the
//! line out again lays out only the pieces whose bytes changed, and an edit in a 10 MB line costs
//! about what one in a 32 KB line does. A piece starts a new row, and its tab stops count from
//! its start: the only difference a long line shows.

const std = @import("std");
const zui = @import("zui");
const core = @import("core");
const source = @import("../markdown/source.zig");
const Family = @import("fonts.zig").Family;

const text = zui.text;

/// The reference's `tabSize`.
pub const tab_size = 2;
/// A line this long or shorter is one piece.
pub const piece_max = 32 << 10;
/// The shortest piece a long line is cut into (its last may be shorter).
pub const piece_min = 8 << 10;

/// One grapheme cluster of a piece: 8 bytes, as a 10 MB line has 10 million of them. Its width
/// is up to the next stop (`Piece.width`).
pub const Stop = packed struct(u64) {
    /// Where it starts, in bytes from the piece's start.
    at: u30,
    kind: Kind,
    /// Where it starts on the piece unwrapped, in logical pixels.
    x: f32,

    pub const Kind = enum(u2) { glyph, space, tab };
};

/// One row of a wrapped line: stops `first` up to (not including) `end` of piece `piece`.
pub const Row = struct {
    piece: u32,
    first: u32,
    end: u32,
};

/// Glyph starts of the segment being placed.
pub const Placed = struct { at: u32, x: f32 };

/// Memory a layout uses only while it runs: one for every line (the view keeps it).
pub const Scratch = struct {
    placed: std.ArrayList(Placed) = .empty,
    cuts: std.ArrayList(Cut) = .empty,
    /// How many cuts the last layout looked for (the others it took from the layout before).
    looked: usize = 0,

    const Cut = struct { end: u32, hash: u64, seen: u32 };

    pub fn deinit(s: *Scratch, gpa: std.mem.Allocator) void {
        s.placed.deinit(gpa);
        s.cuts.deinit(gpa);
        s.* = undefined;
    }
};

/// A stretch of a line, laid out on its own: x counts from its start, and its rows break inside it.
pub const Piece = struct {
    /// Where it starts and how long it is, in bytes of the line.
    start: u32 = 0,
    len: u32 = 0,
    /// Its bytes' hash, to know it again after an edit elsewhere in the line.
    hash: u64 = 0,
    /// How far from its start `cutAfter` read to find its end: the bytes its cut depends on.
    seen: u32 = 0,
    stops: std.ArrayList(Stop) = .empty,
    /// Its rows, as stops `[0]` to `[1]`.
    rows: std.ArrayList([2]u32) = .empty,
    /// Its unwrapped width.
    end_x: f32 = 0,
    /// How many clusters the pieces before it have.
    clusters_before: u32 = 0,

    fn deinit(p: *Piece, gpa: std.mem.Allocator) void {
        p.stops.deinit(gpa);
        p.rows.deinit(gpa);
    }

    /// Where stop `i` starts; past the last, the piece's end.
    pub fn xAt(p: *const Piece, i: usize) f32 {
        return if (i < p.stops.items.len) p.stops.items[i].x else p.end_x;
    }

    /// How wide stop `i` is: up to the next.
    pub fn width(p: *const Piece, i: usize) f32 {
        return @max(p.xAt(i + 1) - p.stops.items[i].x, 0);
    }

    /// Where stop `i` starts in bytes from the piece's start; past the last, its end.
    fn atOf(p: *const Piece, i: usize) u32 {
        return if (i < p.stops.items.len) p.stops.items[i].at else p.len;
    }

    /// Lays out `bytes` (the piece's) wrapped at `wrap_w`.
    /// Where one of `spans` begins or ends in another face, the letters after it are measured in that.
    fn layout(p: *Piece, gpa: std.mem.Allocator, fonts: *const text.Fonts, style: text.Style, bytes: []const u8, spans: []const source.Span, wrap_w: f32, space_w: f32, placed: *std.ArrayList(Placed)) error{OutOfMemory}!void {
        if (bytes.len > std.math.maxInt(u30)) return error.OutOfMemory;
        p.stops.clearRetainingCapacity();
        p.rows.clearRetainingCapacity();
        const tab_w = space_w * tab_size;
        var x: f32 = 0;
        var seg_start: usize = 0;
        while (seg_start <= bytes.len) {
            const seg_end = std.mem.findScalarPos(u8, bytes, seg_start, '\t') orelse bytes.len;
            var at = seg_start;
            while (at < seg_end) {
                const r = runAt(spans, at);
                const end = @min(r.end, seg_end);
                x = try p.segment(gpa, fonts, faceOf(style, r.look), bytes, at, end, x, placed);
                at = end;
            }
            if (seg_end == bytes.len) break;
            // CSS tab-size: the next stop, or the one after when less than half a space is left.
            var w = (@floor(x / tab_w) + 1) * tab_w - x;
            if (w < space_w / 2) w += tab_w;
            try p.stops.append(gpa, .{ .at = @intCast(seg_end), .x = x, .kind = .tab });
            x += w;
            seg_start = seg_end + 1;
        }
        p.end_x = x;
        try p.wrap(gpa, wrap_w);
    }

    /// Places the clusters of `bytes[start..end]` (no tabs) from `x0`; returns where it ends.
    fn segment(p: *Piece, gpa: std.mem.Allocator, fonts: *const text.Fonts, style: text.Style, bytes: []const u8, start: usize, end: usize, x0: f32, placed: *std.ArrayList(Placed)) error{OutOfMemory}!f32 {
        const seg = bytes[start..end];
        placed.clearRetainingCapacity();
        var pen: text.Pen = .init(fonts, style, seg);
        while (pen.next()) |g| try placed.append(gpa, .{ .at = @intCast(g.char.start), .x = g.x });
        const glyphs = placed.items;
        const total = pen.x;
        var g: usize = 0;
        var at: usize = 0;
        while (at < seg.len) {
            const next = clusterEnd(seg, at);
            // The cluster's first glyph.
            while (g < glyphs.len and glyphs[g].at < at) g += 1;
            const cx = if (g < glyphs.len) glyphs[g].x else total;
            const space = next == at + 1 and seg[at] == ' ';
            try p.stops.append(gpa, .{ .at = @intCast(start + at), .x = x0 + cx, .kind = if (space) .space else .glyph });
            at = next;
        }
        return x0 + total;
    }

    fn wrap(p: *Piece, gpa: std.mem.Allocator, wrap_w: f32) error{OutOfMemory}!void {
        const stops = p.stops.items;
        const n: u32 = @intCast(stops.len);
        var first: u32 = 0;
        while (true) {
            if (first >= n) {
                // An empty piece, or nothing after the last break: one (empty) row.
                if (p.rows.items.len == 0) try p.rows.append(gpa, .{ n, n });
                return;
            }
            const x0 = stops[first].x;
            var i = first;
            var fits_to = n;
            while (i < n) : (i += 1) {
                const s = stops[i];
                // Spaces hang past the edge; anything else that pokes out starts a new row.
                if (s.kind != .space and @max(p.xAt(i + 1), s.x) - x0 > wrap_w + 0.01) {
                    fits_to = i;
                    break;
                }
            }
            if (fits_to == n) {
                try p.rows.append(gpa, .{ first, n });
                return;
            }
            // Break after the last run of spaces before the cluster that didn't fit.
            var brk = fits_to;
            while (brk > first + 1 and !(stops[brk - 1].kind == .space and stops[brk].kind != .space)) brk -= 1;
            if (!(brk > first and stops[brk - 1].kind == .space and stops[brk].kind != .space)) {
                // One word wider than the row: break between clusters, at least one per row.
                brk = @max(fits_to, first + 1);
            }
            try p.rows.append(gpa, .{ first, brk });
            first = brk;
        }
    }
};

/// A line laid out. Reuse one: `layout` keeps its memory, and the pieces whose bytes are the same.
pub const LineLayout = struct {
    pieces: std.ArrayList(Piece) = .empty,
    /// Every piece's rows, in order.
    rows: std.ArrayList(Row) = .empty,
    /// The line's length in bytes.
    len: u32 = 0,
    /// The width of a space (an empty line's cursor, and the end of a line, are this wide).
    space_w: f32 = 0,
    /// What the pieces were laid out with: one is used again only with the same.
    fonts: ?*const text.Fonts = null,
    style: text.Style = .{},
    wrap_w: f32 = -1,
    /// Pieces of the last layout that didn't match, while `layout` runs (kept for the memory).
    unused: std.ArrayList(Piece) = .empty,
    /// The parts of the line that don't look plain. Only a line of one piece has any.
    spans: std.ArrayList(source.Span) = .empty,
    /// The line was laid out as code.
    in_code: bool = false,
    /// The view's mark: the line changed since this was laid out.
    stale: bool = false,
    /// How many pieces the last `layout` laid out; it kept the others.
    laid: usize = 0,

    pub fn deinit(l: *LineLayout, gpa: std.mem.Allocator) void {
        for (l.pieces.items) |*p| p.deinit(gpa);
        for (l.unused.items) |*p| p.deinit(gpa);
        l.pieces.deinit(gpa);
        l.unused.deinit(gpa);
        l.rows.deinit(gpa);
        l.spans.deinit(gpa);
        l.* = undefined;
    }

    /// Lays out `bytes` (one line, without its line ending) in `style`, wrapped at `width`. The
    /// pieces of the last layout with the same bytes (and style) keep their glyphs; they are only
    /// wrapped again if `width` changed.
    /// On error `l` holds nothing usable until the next `layout`, and keeps nothing for reuse.
    pub fn layout(l: *LineLayout, gpa: std.mem.Allocator, fonts: *const text.Fonts, style: text.Style, bytes: []const u8, spans: []const source.Span, width: f32, scratch: *Scratch) error{OutOfMemory}!void {
        errdefer {
            l.spans.clearRetainingCapacity();
            for (l.pieces.items) |*p| p.deinit(gpa);
            l.pieces.clearRetainingCapacity();
            l.rows.clearRetainingCapacity();
            l.len = 0;
            l.wrap_w = -1;
        }
        if (bytes.len > std.math.maxInt(u32)) return error.OutOfMemory;
        scratch.looked = try cut(gpa, bytes, &scratch.cuts, l.pieces.items, l.len);
        const cuts = scratch.cuts.items;
        const space_w = text.measure(fonts, style, " ");
        // A line of several pieces is plain (`source.most_bytes`).
        const looks = if (cuts.len == 1) spans else &.{};
        const same = l.fonts == fonts and std.meta.eql(l.style, style) and l.space_w == space_w and sameSpans(l.spans.items, looks);
        if (!same) {
            l.spans.clearRetainingCapacity();
            try l.spans.ensureUnusedCapacity(gpa, looks.len);
            for (looks) |s| {
                // A letter with its accents is one thing, and looks as it starts.
                const start: u32 = @intCast(ceilCluster(gpa, bytes, s.start));
                const end: u32 = @intCast(ceilCluster(gpa, bytes, s.end));
                if (start < end) l.spans.appendAssumeCapacity(.{ .start = start, .end = end, .look = s.look });
            }
        }
        const rewrap = l.wrap_w != width;

        // The pieces that match, from the start and from the end.
        const old = l.pieces.items.len;
        var pre: usize = 0;
        var suf: usize = 0;
        if (same) {
            while (pre < cuts.len and pre < old and l.matches(pre, cuts, pre)) pre += 1;
            while (suf < cuts.len - pre and suf < old - pre and l.matches(old - 1 - suf, cuts, cuts.len - 1 - suf)) suf += 1;
        }
        const old_mid = old - pre - suf;
        const new_mid = cuts.len - pre - suf;
        l.laid = new_mid;
        try l.pieces.ensureTotalCapacity(gpa, cuts.len);
        try l.unused.ensureUnusedCapacity(gpa, old_mid);
        // Nothing fails from here until the new pieces are laid out: the ones between go to
        // `unused`, the ones after move to their new places, and the gap is filled from `unused`.
        l.unused.appendSliceAssumeCapacity(l.pieces.items[pre..][0..old_mid]);
        const tail = l.pieces.items[old - suf .. old];
        l.pieces.items.len = @max(old, cuts.len);
        @memmove(l.pieces.items[pre + new_mid ..][0..suf], tail);
        l.pieces.items.len = cuts.len;
        for (l.pieces.items[pre..][0..new_mid]) |*p| p.* = l.unused.pop() orelse .{};
        defer {
            for (l.unused.items) |*p| p.deinit(gpa);
            l.unused.clearRetainingCapacity();
        }

        var start: u32 = 0;
        var clusters: u32 = 0;
        var row_count: usize = 0;
        for (l.pieces.items, cuts, 0..) |*p, c, i| {
            if (i >= pre and i < pre + new_mid) {
                try p.layout(gpa, fonts, style, bytes[start..c.end], l.spans.items, width, space_w, &scratch.placed);
                p.hash = c.hash;
            } else if (rewrap) {
                p.rows.clearRetainingCapacity();
                try p.wrap(gpa, width);
            }
            p.seen = c.seen;
            p.start = start;
            p.len = c.end - start;
            p.clusters_before = clusters;
            clusters += @intCast(p.stops.items.len);
            row_count += p.rows.items.len;
            start = c.end;
        }
        l.rows.clearRetainingCapacity();
        try l.rows.ensureTotalCapacity(gpa, row_count);
        for (l.pieces.items, 0..) |*p, i| {
            for (p.rows.items) |r| l.rows.appendAssumeCapacity(.{ .piece = @intCast(i), .first = r[0], .end = r[1] });
        }
        l.len = @intCast(bytes.len);
        l.space_w = space_w;
        l.fonts = fonts;
        l.style = style;
        l.wrap_w = width;
    }

    /// How the line looks at byte `at`, and up to where.
    pub fn lookAt(l: *const LineLayout, at: usize) Run {
        return runAt(l.spans.items, at);
    }

    fn matches(l: *const LineLayout, i: usize, cuts: []const Scratch.Cut, j: usize) bool {
        const p = &l.pieces.items[i];
        const len = cuts[j].end - (if (j == 0) 0 else cuts[j - 1].end);
        return p.len == len and p.hash == cuts[j].hash;
    }

    /// The piece row `r` is in.
    pub fn pieceOf(l: *const LineLayout, r: Row) *const Piece {
        return &l.pieces.items[r.piece];
    }

    /// Where row `r` starts and ends, in bytes from the line's start.
    pub fn rowBytes(l: *const LineLayout, r: Row) [2]u32 {
        const p = l.pieceOf(r);
        return .{ p.start + p.atOf(r.first), p.start + p.atOf(r.end) };
    }

    /// Where row `r` starts on its piece unwrapped.
    pub fn rowX(l: *const LineLayout, r: Row) f32 {
        return l.pieceOf(r).xAt(r.first);
    }

    /// The row byte `at` (from the line's start) is drawn in. A boundary between two rows belongs
    /// to the row it starts; the line's end belongs to the last row.
    pub fn rowOf(l: *const LineLayout, at: u32) usize {
        const rows = l.rows.items;
        // The first row that ends after `at`, or the last.
        var lo: usize = 0;
        var hi: usize = rows.len - 1;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (at < l.rowBytes(rows[mid])[1]) hi = mid else lo = mid + 1;
        }
        return lo;
    }

    /// The cell the cursor at byte `at` covers in its row: x from the row's start, and the width
    /// of the cluster there (a space's width at the end of the line).
    pub fn caret(l: *const LineLayout, at: u32) struct { row: usize, x: f32, w: f32 } {
        const ri = l.rowOf(at);
        const r = l.rows.items[ri];
        const p = l.pieceOf(r);
        const x0 = p.xAt(r.first);
        const local = at -| p.start;
        for (p.stops.items[r.first..r.end], r.first..) |s, i| {
            if (s.at >= local) {
                // A tab is drawn as a block one space wide at its start, as CodeMirror does.
                const w = if (s.kind == .tab) l.space_w else p.width(i);
                return .{ .row = ri, .x = s.x - x0, .w = if (w > 0) w else l.space_w };
            }
        }
        return .{ .row = ri, .x = p.xAt(r.end) - x0, .w = l.space_w };
    }

    /// Where byte `at` is drawn in row `r`, from the row's start: 0 before the row, its width past it.
    pub fn xIn(l: *const LineLayout, r: Row, at: u32) f32 {
        const p = l.pieceOf(r);
        if (at < p.start) return 0;
        const local = at - p.start;
        const stops = p.stops.items[r.first..r.end];
        var a: usize = 0;
        var b: usize = stops.len;
        while (a < b) {
            const mid = (a + b) / 2;
            if (stops[mid].at < local) a = mid + 1 else b = mid;
        }
        return p.xAt(r.first + a) - p.xAt(r.first);
    }

    /// The byte (from the line's start) a click at `x` (from the row's start) in row `ri` lands
    /// on: the boundary nearest to it. Past the end of a row that wraps, the start of its last
    /// cluster (so the cursor stays in the row clicked); past the line's end, the end.
    pub fn hit(l: *const LineLayout, ri: usize, x: f32) u32 {
        const r = l.rows.items[ri];
        const p = l.pieceOf(r);
        const x0 = p.xAt(r.first);
        const stops = p.stops.items[r.first..r.end];
        for (stops, r.first..) |s, i| {
            const left = s.x - x0;
            if (x < left + p.width(i) / 2) return p.start + s.at;
        }
        if (ri + 1 < l.rows.items.len and stops.len > 0) return p.start + stops[stops.len - 1].at;
        return l.rowBytes(r)[1];
    }

    /// How many clusters come before byte `at`: the status bar's column, less one.
    pub fn column(l: *const LineLayout, at: u32) usize {
        const ps = l.pieces.items;
        // The last piece starting at or before `at`.
        var lo: usize = 0;
        var hi: usize = ps.len;
        while (hi - lo > 1) {
            const mid = (lo + hi) / 2;
            if (ps[mid].start <= at) lo = mid else hi = mid;
        }
        const p = &ps[lo];
        const local = at -| p.start;
        // Then its stops before `local`.
        var a: usize = 0;
        var b: usize = p.stops.items.len;
        while (a < b) {
            const mid = (a + b) / 2;
            if (p.stops.items[mid].at < local) a = mid + 1 else b = mid;
        }
        return p.clusters_before + a;
    }
};

pub const Run = struct { look: source.Look, end: usize };

fn runAt(spans: []const source.Span, at: usize) Run {
    // The first that ends after `at`.
    var lo: usize = 0;
    var hi: usize = spans.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (spans[mid].end <= at) lo = mid + 1 else hi = mid;
    }
    if (lo == spans.len) return .{ .look = .{}, .end = std.math.maxInt(usize) };
    const s = spans[lo];
    return if (s.start <= at) .{ .look = s.look, .end = s.end } else .{ .look = .{}, .end = s.start };
}

/// `style` in the face `look` is written in: a family's faces follow one another.
pub fn faceOf(style: text.Style, look: source.Look) text.Style {
    var s = style;
    s.face = (if (look.mono) Family.jb.face(.regular) else s.face) + @backingInt(look.style);
    return s;
}

fn sameSpans(a: []const source.Span, b: []const source.Span) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.meta.eql(x, y)) return false;
    return true;
}

/// `at`, or where the cluster it is inside of ends.
fn ceilCluster(gpa: std.mem.Allocator, bytes: []const u8, at: usize) usize {
    if (at == 0 or at >= bytes.len) return @min(at, bytes.len);
    if (bytes[at - 1] < 0x80 and bytes[at] < 0x80) return at;
    const flat: core.grapheme.Flat = .{ .gpa = gpa, .text = bytes };
    return if (core.grapheme.isBoundary(flat, at)) at else core.grapheme.next(flat, core.grapheme.floor(flat, at));
}

/// Where a line's pieces end, with their bytes' hashes: one piece up to `piece_max` bytes, else
/// pieces cut by `cutAfter`. `old` are the pieces of the line's last layout (`old_len` bytes):
/// their cuts are used again where the bytes they were picked from are unchanged (known by the
/// hashes), so only the cuts near an edit are looked for again. Returns how many it looked for.
fn cut(gpa: std.mem.Allocator, bytes: []const u8, cuts: *std.ArrayList(Scratch.Cut), old: []const Piece, old_len: u32) error{OutOfMemory}!usize {
    const hash = std.hash.Wyhash.hash;
    cuts.clearRetainingCapacity();
    const delta: i64 = @as(i64, @intCast(bytes.len)) - old_len;
    // The old pieces whose bytes are the same, from the start and (moved by `delta`) from the end.
    var pre: usize = 0;
    while (pre < old.len) : (pre += 1) {
        const o = old[pre];
        if (o.start + o.len > bytes.len or hash(0, bytes[o.start..][0..o.len]) != o.hash) break;
    }
    var suf: usize = 0;
    while (suf < old.len - pre) : (suf += 1) {
        const o = old[old.len - 1 - suf];
        const at = @as(i64, o.start) + delta;
        if (at < 0 or hash(0, bytes[@intCast(at)..][0..o.len]) != o.hash) break;
    }
    // Bytes before this are as they were.
    const same_to: usize = if (pre < old.len) old[pre].start else old_len;
    // The old cuts that read only those bytes, made under the same rule (more than a piece left).
    var p: usize = 0;
    for (old[0..pre], 0..) |o, k| {
        if (k + 1 == old.len or o.seen == never or o.start + @as(usize, o.seen) > same_to or bytes.len - o.start <= piece_max) break;
        try cuts.append(gpa, .{ .end = o.start + o.len, .hash = o.hash, .seen = o.seen });
        p = o.start + o.len;
    }
    const tail = old[old.len - suf ..];
    var looked: usize = 0;
    while (true) {
        // Back in step with the old cuts: the rest are theirs, moved.
        if (startOf(tail, @as(i64, @intCast(p)) - delta)) |j| {
            try cuts.ensureUnusedCapacity(gpa, tail.len - j);
            for (tail[j..]) |o| cuts.appendAssumeCapacity(.{ .end = @intCast(@as(i64, o.start + o.len) + delta), .hash = o.hash, .seen = o.seen });
            return looked;
        }
        if (bytes.len - p <= piece_max) break;
        looked += 1;
        const c = cutAfter(bytes, p);
        if (c.at >= bytes.len) break;
        try cuts.append(gpa, .{ .end = @intCast(c.at), .hash = hash(0, bytes[p..c.at]), .seen = if (c.seen) |e| @intCast(e - p) else never });
        p = c.at;
    }
    try cuts.append(gpa, .{ .end = @intCast(bytes.len), .hash = hash(0, bytes[p..]), .seen = never });
    return looked;
}

/// `Piece.seen` of a cut never used again: the last piece's, and one found by walking clusters.
const never = std.math.maxInt(u32);

/// The piece of `pieces` that starts at `at`.
fn startOf(pieces: []const Piece, at: i64) ?usize {
    var lo: usize = 0;
    var hi: usize = pieces.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (pieces[mid].start < at) lo = mid + 1 else hi = mid;
    }
    return if (lo < pieces.len and pieces[lo].start == at) lo else null;
}

/// Where the piece that starts at `p` ends: between `piece_min` and `piece_max` bytes on, at a
/// word start the text picks by a hash of the 8 bytes before it, so the cuts after an edit fall
/// where they did. The first word start whose hash is below 1 in 1024 of the range wins;
/// failing that, the one with the lowest hash (the first, on a tie), which a nearby edit
/// rarely changes either (the last word start in range would move with every edit before it,
/// and so would every cut after it). With no word start at all, places between two ASCII
/// letters (never one cluster but CR LF), by the same rule; else cluster boundaries, found by
/// walking the clusters.
fn cutAfter(bytes: []const u8, p: usize) struct { at: usize, seen: ?usize } {
    const lo = p + piece_min;
    const hi = @min(p + piece_max, bytes.len - 1);
    var best: Best = .{};
    var i = lo;
    while (i <= hi) : (i += 1) {
        if (bytes[i - 1] == ' ' and bytes[i] > ' ' and bytes[i] < 0x80) if (best.take(bytes, i)) return .{ .at = i, .seen = i + 1 };
    }
    if (best.at) |c| return .{ .at = c, .seen = hi + 1 };
    i = lo;
    while (i <= hi) : (i += 1) {
        if (bytes[i - 1] < 0x80 and bytes[i - 1] != '\r' and bytes[i] < 0x80) if (best.take(bytes, i)) return .{ .at = i, .seen = hi + 1 };
    }
    if (best.at) |c| return .{ .at = c, .seen = hi + 1 };
    // Walking clusters reads past where it stops: such a cut is never used again (null).
    var q = p;
    while (q < lo) q = clusterEnd(bytes, q);
    while (q <= hi) {
        if (best.take(bytes, q)) return .{ .at = q, .seen = null };
        q = clusterEnd(bytes, q);
    }
    return .{ .at = best.at orelse q, .seen = null };
}

/// The candidate cut with the lowest hash so far.
const Best = struct {
    at: ?usize = null,
    rank: u64 = std.math.maxInt(u64),

    /// Considers a cut at `i`; true when its hash is low enough to take at once.
    fn take(b: *Best, bytes: []const u8, i: usize) bool {
        const w = std.mem.readInt(u64, bytes[i - 8 ..][0..8], .little);
        const rank = w *% 0x9E3779B97F4A7C15;
        if (rank < 1 << 54) return true;
        if (rank < b.rank) {
            b.at = i;
            b.rank = rank;
        }
        return false;
    }
};

/// Where the grapheme cluster that starts at `at` ends. zui has no public cluster iterator yet
/// (a request in the F1 report); `text.graphemePrefix` answers "the longest whole-cluster prefix
/// within n bytes", so the first n it returns whole is the cluster's end.
pub fn clusterEnd(bytes: []const u8, at: usize) usize {
    if (at >= bytes.len) return bytes.len;
    // Two ASCII bytes are never one cluster, except CR LF.
    if (at + 1 == bytes.len) return bytes.len;
    if (bytes[at] < 0x80 and bytes[at + 1] < 0x80 and bytes[at] != '\r') return at + 1;
    const rest = bytes[at..];
    var size: usize = 1;
    while (size < rest.len) : (size += 1) {
        // Only whole code points can end a cluster.
        if (rest[size] & 0xc0 == 0x80) continue;
        if (text.graphemePrefix(rest, size).len == size) return at + size;
    }
    return bytes.len;
}

const test_fonts = @import("../test_fonts.zig");

/// A layout with its own scratch, for tests.
const Laid = struct {
    l: LineLayout = .{},
    scratch: Scratch = .{},

    fn deinit(t: *Laid) void {
        t.l.deinit(std.testing.allocator);
        t.scratch.deinit(std.testing.allocator);
    }

    fn layout(t: *Laid, fonts: *const text.Fonts, style: text.Style, bytes: []const u8, width: f32) !void {
        try t.l.layout(std.testing.allocator, fonts, style, bytes, &.{}, width, &t.scratch);
    }
};

test "clusters: ASCII, an accent that combines, a flag, CR LF" {
    try std.testing.expectEqual(@as(usize, 1), clusterEnd("ab", 0));
    try std.testing.expectEqual(@as(usize, 3), clusterEnd("e\u{301}x", 0));
    const flag = "\u{1F1EE}\u{1F1F3}!";
    try std.testing.expectEqual(@as(usize, 8), clusterEnd(flag, 0));
    try std.testing.expectEqual(@as(usize, 2), clusterEnd("\r\n", 0));
}

test "a line wraps after spaces, keeps hanging spaces on the row, and breaks a long word" {
    const fonts = test_fonts.fonts();
    const style: text.Style = .{ .size = 10 };
    var t: Laid = .{};
    defer t.deinit();
    const l = &t.l;
    const cell = text.measure(&fonts, style, "a");
    // Ten cells wide: "aaaa bbbb cccc" breaks after "bbbb ".
    try t.layout(&fonts, style, "aaaa bbbb cccc", cell * 10);
    try std.testing.expectEqual(@as(usize, 2), l.rows.items.len);
    try std.testing.expectEqual([2]u32{ 0, 10 }, l.rowBytes(l.rows.items[0]));
    try std.testing.expectEqual([2]u32{ 10, 14 }, l.rowBytes(l.rows.items[1]));
    // The second row starts at x = 0 of its own.
    try std.testing.expectEqual(@as(f32, 0), l.caret(10).x);
    try std.testing.expectEqual(@as(usize, 1), l.caret(10).row);
    // A word longer than a row breaks between clusters.
    try t.layout(&fonts, style, "abcdefghijklmnop", cell * 10);
    try std.testing.expectEqual(@as(usize, 2), l.rows.items.len);
    try std.testing.expectEqual([2]u32{ 0, 10 }, l.rowBytes(l.rows.items[0]));
    // Spaces at the edge hang instead of wrapping.
    try t.layout(&fonts, style, "aaaaaaaaaa     b", cell * 10);
    try std.testing.expectEqual([2]u32{ 0, 15 }, l.rowBytes(l.rows.items[0]));
}

test "an empty line has one row, and its cursor is a space wide" {
    const fonts = test_fonts.fonts();
    var t: Laid = .{};
    defer t.deinit();
    const l = &t.l;
    try t.layout(&fonts, .{ .size = 14 }, "", 100);
    try std.testing.expectEqual(@as(usize, 1), l.rows.items.len);
    const c = l.caret(0);
    try std.testing.expectEqual(@as(f32, 0), c.x);
    try std.testing.expect(c.w > 7 and c.w < 9);
    try std.testing.expectEqual(@as(u32, 0), l.hit(0, 50));
}

test "tabs reach the next stop of two spaces, and clicks land on the nearest boundary" {
    const fonts = test_fonts.fonts();
    const style: text.Style = .{ .size = 10 };
    var t: Laid = .{};
    defer t.deinit();
    const l = &t.l;
    const sp = text.measure(&fonts, style, " ");
    try t.layout(&fonts, style, "a\tb", 1000);
    // "a" ends at 1 space; the tab goes on to 2.
    try std.testing.expectApproxEqAbs(sp, l.pieces.items[0].width(1), 0.001);
    try std.testing.expectApproxEqAbs(2 * sp, l.pieces.items[0].stops.items[2].x, 0.001);
    try std.testing.expectEqual(@as(u32, 0), l.hit(0, 0.2 * sp));
    try std.testing.expectEqual(@as(u32, 1), l.hit(0, 0.6 * sp));
    try std.testing.expectEqual(@as(u32, 3), l.hit(0, 50 * sp));
    try std.testing.expectEqual(@as(usize, 2), l.column(2));
}

test "an accented letter is one stop, so the cursor never splits it" {
    const fonts = test_fonts.fonts();
    var t: Laid = .{};
    defer t.deinit();
    const l = &t.l;
    try t.layout(&fonts, .{ .size = 10 }, "ae\u{301}b", 1000);
    const stops = l.pieces.items[0].stops.items;
    try std.testing.expectEqual(@as(usize, 3), stops.len);
    try std.testing.expectEqual(@as(u30, 1), stops[1].at);
    try std.testing.expectEqual(@as(u30, 4), stops[2].at);
}

/// Words of 1 to 9 letters between single spaces, `n` bytes.
fn prose(gpa: std.mem.Allocator, seed: u64, n: usize) ![]u8 {
    var prng: std.Random.DefaultPrng = .init(seed);
    const r = prng.random();
    const out = try gpa.alloc(u8, n);
    var i: usize = 0;
    while (i < n) {
        const w = r.intRangeAtMost(usize, 1, 9);
        for (0..w) |_| {
            if (i == n) break;
            out[i] = 'a' + r.uintLessThan(u8, 26);
            i += 1;
        }
        if (i < n) out[i] = ' ';
        i += 1;
    }
    return out;
}

/// `got` is laid out exactly as a fresh layout of the same bytes.
fn expectSameLayout(want: *const LineLayout, got: *const LineLayout) !void {
    try std.testing.expectEqual(want.len, got.len);
    try std.testing.expectEqual(want.pieces.items.len, got.pieces.items.len);
    for (want.pieces.items, got.pieces.items) |*a, *b| {
        try std.testing.expectEqual(a.start, b.start);
        try std.testing.expectEqual(a.len, b.len);
        try std.testing.expectEqual(a.hash, b.hash);
        try std.testing.expectEqual(a.seen, b.seen);
        try std.testing.expectEqual(a.end_x, b.end_x);
        try std.testing.expectEqual(a.clusters_before, b.clusters_before);
        try std.testing.expectEqualSlices(Stop, a.stops.items, b.stops.items);
        try std.testing.expectEqualSlices([2]u32, a.rows.items, b.rows.items);
    }
    try std.testing.expectEqualSlices(Row, want.rows.items, got.rows.items);
}

test "a long line is cut into pieces of 8 to 32 KiB at word starts; rows break there; cursor, clicks and column agree (review F1-final 3)" {
    const gpa = std.testing.allocator;
    const fonts = test_fonts.fonts();
    const style: text.Style = .{ .size = 10 };
    const bytes = try prose(gpa, 1, 200_000);
    defer gpa.free(bytes);
    var t: Laid = .{};
    defer t.deinit();
    const l = &t.l;
    try t.layout(&fonts, style, bytes, 600);
    try std.testing.expect(l.pieces.items.len >= 200_000 / piece_max);
    for (l.pieces.items, 0..) |p, i| {
        try std.testing.expect(p.len <= piece_max);
        if (i + 1 < l.pieces.items.len) try std.testing.expect(p.len >= piece_min);
        if (i > 0) try std.testing.expect(bytes[p.start - 1] == ' ' and bytes[p.start] != ' ');
        // A piece starts a row.
        try std.testing.expectEqual([2]u32{ 0, p.rows.items[0][1] }, p.rows.items[0]);
    }
    // The rows cover the line, in order.
    var at: u32 = 0;
    for (l.rows.items) |r| {
        const b = l.rowBytes(r);
        try std.testing.expectEqual(at, b[0]);
        try std.testing.expect(b[1] > b[0]);
        at = b[1];
    }
    try std.testing.expectEqual(l.len, at);
    // Every 997th byte: its row, a click on it, and its column (one byte, one cluster).
    var i: u32 = 0;
    while (i < bytes.len) : (i += 997) {
        const c = l.caret(i);
        try std.testing.expectEqual(l.rowOf(i), c.row);
        const b = l.rowBytes(l.rows.items[c.row]);
        try std.testing.expect(b[0] <= i and i < b[1]);
        try std.testing.expectEqual(i, l.hit(c.row, c.x + 0.1));
        try std.testing.expectEqual(@as(usize, i), l.column(i));
    }
    try std.testing.expectEqual(@as(usize, bytes.len), l.column(l.len));
    // And at every piece's start, and the byte before it.
    for (l.pieces.items) |p| {
        try std.testing.expectEqual(@as(usize, p.start), l.column(p.start));
        if (p.start > 0) try std.testing.expectEqual(@as(usize, p.start - 1), l.column(p.start - 1));
    }
    try std.testing.expectEqual(l.rows.items.len - 1, l.caret(l.len).row);
}

test "an edit in a long line lays out only the pieces near it, and gives what a fresh layout does (review F1-final 3)" {
    const gpa = std.testing.allocator;
    const fonts = test_fonts.fonts();
    const style: text.Style = .{ .size = 10 };
    const start = try prose(gpa, 2, 150_000);
    defer gpa.free(start);
    var line: std.ArrayList(u8) = .empty;
    defer line.deinit(gpa);
    try line.appendSlice(gpa, start);
    var inc: Laid = .{};
    defer inc.deinit();
    try inc.layout(&fonts, style, line.items, 600);
    const big = try prose(gpa, 3, 50_000);
    defer gpa.free(big);
    var prng: std.Random.DefaultPrng = .init(4);
    const r = prng.random();
    var at_cut: usize = 0;
    var at_cut_edits: usize = 0;
    for (0..60) |round| {
        // Half at random, half on a cut or the bytes it was picked by.
        const ps = inc.l.pieces.items;
        const at = if (round % 2 == 0 or ps.len < 2)
            r.uintLessThan(usize, line.items.len)
        else
            ps[1 + r.uintLessThan(usize, ps.len - 1)].start + r.intRangeAtMost(usize, 0, 11) - 9;
        const small = round % 6 != 5;
        switch (round % 6) {
            0, 1 => try line.insertSlice(gpa, at, "word "),
            2 => try line.insert(gpa, at, '\t'),
            3 => line.replaceRangeAssumeCapacity(at, @min(3, line.items.len - at), ""),
            4 => line.items[at] = 'z',
            // A paste or a cut of 50 KB.
            else => if (round % 12 == 5)
                try line.insertSlice(gpa, at, big)
            else
                line.replaceRangeAssumeCapacity(at, @min(big.len, line.items.len - at), ""),
        }
        try inc.layout(&fonts, style, line.items, 600);
        if (small and round % 2 == 0) {
            try std.testing.expect(inc.l.laid <= 2);
            // The cuts after the edit come from the last layout: a few looked for, not all.
            try std.testing.expect(inc.scratch.looked <= 3);
        }
        if (small and round % 2 == 1) {
            // On a cut, a few: a new cut there can move the next ones until they fall in step.
            try std.testing.expect(inc.l.laid <= 8);
            at_cut += inc.l.laid;
            at_cut_edits += 1;
        }
        var fresh: Laid = .{};
        defer fresh.deinit();
        try fresh.layout(&fonts, style, line.items, 600);
        try expectSameLayout(&fresh.l, &inc.l);
    }
    try std.testing.expect(at_cut <= 3 * at_cut_edits);
    // Another width only wraps again; another style lays out everything again.
    try inc.layout(&fonts, style, line.items, 500);
    try std.testing.expectEqual(@as(usize, 0), inc.l.laid);
    var narrow: Laid = .{};
    defer narrow.deinit();
    try narrow.layout(&fonts, style, line.items, 500);
    try expectSameLayout(&narrow.l, &inc.l);
    try inc.layout(&fonts, .{ .size = 11 }, line.items, 500);
    try std.testing.expectEqual(inc.l.pieces.items.len, inc.l.laid);
    // The same bytes again: nothing.
    try inc.layout(&fonts, .{ .size = 11 }, line.items, 500);
    try std.testing.expectEqual(@as(usize, 0), inc.l.laid);
}

test "an old cut is used again only if the bytes it was picked from are unchanged, and more than a piece follows it (review F1-final 3)" {
    const gpa = std.testing.allocator;
    const fonts = test_fonts.fonts();
    const style: text.Style = .{ .size = 10 };
    const start = try prose(gpa, 6, 200_000);
    defer gpa.free(start);
    var line: std.ArrayList(u8) = .empty;
    defer line.deinit(gpa);
    var t: Laid = .{};
    defer t.deinit();
    var fresh: Laid = .{};
    defer fresh.deinit();

    // A tab put right after a cut: its own bytes are unchanged, but the place after it is no
    // longer a word start, so the cut must be looked for again.
    try line.appendSlice(gpa, start);
    try t.layout(&fonts, style, line.items, 600);
    const ps = t.l.pieces.items;
    var k: usize = 0;
    while (k + 1 < ps.len and ps[k].seen != ps[k].len + 1) k += 1;
    try std.testing.expect(k + 1 < ps.len);
    try line.insert(gpa, ps[k].start + ps[k].len, '\t');
    try t.layout(&fonts, style, line.items, 600);
    try fresh.layout(&fonts, style, line.items, 600);
    try expectSameLayout(&fresh.l, &t.l);

    // Two short pieces, then the line cut off after them: now no more than a piece follows the
    // first's start, so it is the last piece, cut no more.
    line.clearRetainingCapacity();
    try line.appendSlice(gpa, start);
    try t.layout(&fonts, style, line.items, 600);
    const qs = t.l.pieces.items;
    k = 0;
    while (k + 2 < qs.len and !(qs[k].seen == qs[k].len + 1 and qs[k].len + qs[k + 1].len <= piece_max)) k += 1;
    try std.testing.expect(k + 2 < qs.len);
    line.shrinkRetainingCapacity(qs[k + 2].start);
    try t.layout(&fonts, style, line.items, 600);
    try fresh.layout(&fonts, style, line.items, 600);
    try expectSameLayout(&fresh.l, &t.l);
}

test "a long line without spaces or ASCII is cut between clusters (review F1-final 3)" {
    const gpa = std.testing.allocator;
    const fonts = test_fonts.fonts();
    var line: std.ArrayList(u8) = .empty;
    defer line.deinit(gpa);
    // Accented letters (two code points, one cluster) and CJK, no spaces.
    for (0..30_000) |i| try line.appendSlice(gpa, if (i % 3 == 0) "e\u{301}" else "\u{65E5}");
    var t: Laid = .{};
    defer t.deinit();
    try t.layout(&fonts, .{ .size = 10 }, line.items, 600);
    try std.testing.expect(t.l.pieces.items.len > 1);
    // Every piece starts where a cluster does.
    var b: usize = 0;
    for (t.l.pieces.items) |p| {
        while (b < p.start) b = clusterEnd(line.items, b);
        try std.testing.expectEqual(@as(usize, p.start), b);
    }
    var fresh: Laid = .{};
    defer fresh.deinit();
    try line.insertSlice(gpa, 1000, "\u{65E5}");
    try t.layout(&fonts, .{ .size = 10 }, line.items, 600);
    try fresh.layout(&fonts, .{ .size = 10 }, line.items, 600);
    try expectSameLayout(&fresh.l, &t.l);
}

test "out of memory while laying out a long line again: it says so, and the next layout is right" {
    const fonts = test_fonts.fonts();
    const style: text.Style = .{ .size = 10 };
    const bytes = try prose(std.testing.allocator, 5, 100_000);
    defer std.testing.allocator.free(bytes);
    var fail_at: usize = 0;
    while (true) : (fail_at += 1) {
        var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{ .fail_index = fail_at });
        const gpa = failing.allocator();
        var l: LineLayout = .{};
        defer l.deinit(gpa);
        var scratch: Scratch = .{};
        defer scratch.deinit(gpa);
        l.layout(gpa, &fonts, style, bytes, &.{}, 600, &scratch) catch {};
        const was = bytes[50_000];
        bytes[50_000] = 'q';
        defer bytes[50_000] = was;
        const second = l.layout(gpa, &fonts, style, bytes, &.{}, 600, &scratch);
        if (!failing.has_induced_failure) {
            try second;
            break;
        }
        second catch {};
        // With memory back, it lays out right.
        failing.fail_index = std.math.maxInt(usize);
        try l.layout(gpa, &fonts, style, bytes, &.{}, 600, &scratch);
        var fresh: Laid = .{};
        defer fresh.deinit();
        try fresh.layout(&fonts, style, bytes, 600);
        try expectSameLayout(&fresh.l, &l);
    }
}
