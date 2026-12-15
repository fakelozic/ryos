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

const std = @import("std");
const zui = @import("zui");

const text = zui.text;

/// The reference's `tabSize`.
pub const tab_size = 2;

/// One grapheme cluster of the line.
pub const Stop = struct {
    /// Where it starts, in bytes from the line's start.
    at: u32,
    /// Where it starts on the unwrapped line, in logical pixels.
    x: f32,
    /// How wide it is.
    w: f32,
    kind: Kind,

    pub const Kind = enum { glyph, space, tab };
};

/// One row of a wrapped line: the stops `first` up to (not including) `end`.
pub const Row = struct {
    first: u32,
    end: u32,
};

/// A line laid out. Reuse one: `layout` keeps its memory.
pub const LineLayout = struct {
    stops: std.ArrayList(Stop) = .empty,
    rows: std.ArrayList(Row) = .empty,
    /// The line's length in bytes.
    len: u32 = 0,
    /// The unwrapped width.
    end_x: f32 = 0,
    /// The width of a space (an empty line's cursor, and the end of a line, are this wide).
    space_w: f32 = 0,
    /// Glyph starts of the segment being placed (scratch).
    placed: std.ArrayList(Placed) = .empty,

    const Placed = struct { at: u32, x: f32 };

    pub fn deinit(l: *LineLayout, gpa: std.mem.Allocator) void {
        l.stops.deinit(gpa);
        l.rows.deinit(gpa);
        l.placed.deinit(gpa);
        l.* = undefined;
    }

    /// Lays out `bytes` (one line, without its line ending) in `style`, wrapped at `width`.
    pub fn layout(l: *LineLayout, gpa: std.mem.Allocator, fonts: *const text.Fonts, style: text.Style, bytes: []const u8, width: f32) error{OutOfMemory}!void {
        l.stops.clearRetainingCapacity();
        l.rows.clearRetainingCapacity();
        l.len = @intCast(bytes.len);
        l.space_w = text.measure(fonts, style, " ");
        const tab_w = l.space_w * tab_size;
        var x: f32 = 0;
        var seg_start: usize = 0;
        while (seg_start <= bytes.len) {
            const seg_end = std.mem.findScalarPos(u8, bytes, seg_start, '\t') orelse bytes.len;
            if (seg_end > seg_start) x = try l.segment(gpa, fonts, style, bytes, seg_start, seg_end, x);
            if (seg_end == bytes.len) break;
            // CSS tab-size: the next stop, or the one after when less than half a space is left.
            var w = (@floor(x / tab_w) + 1) * tab_w - x;
            if (w < l.space_w / 2) w += tab_w;
            try l.stops.append(gpa, .{ .at = @intCast(seg_end), .x = x, .w = w, .kind = .tab });
            x += w;
            seg_start = seg_end + 1;
        }
        l.end_x = x;
        try l.wrap(gpa, width);
    }

    /// Places the clusters of `bytes[start..end]` (no tabs) from `x0`; returns where it ends.
    fn segment(l: *LineLayout, gpa: std.mem.Allocator, fonts: *const text.Fonts, style: text.Style, bytes: []const u8, start: usize, end: usize, x0: f32) error{OutOfMemory}!f32 {
        const seg = bytes[start..end];
        l.placed.clearRetainingCapacity();
        var pen: text.Pen = .init(fonts, style, seg);
        while (pen.next()) |p| try l.placed.append(gpa, .{ .at = @intCast(p.char.start), .x = p.x });
        const total = pen.x;
        var g: usize = 0;
        var at: usize = 0;
        while (at < seg.len) {
            const next = clusterEnd(seg, at);
            // The first glyph of this cluster, and the first of the next one.
            while (g < l.placed.items.len and l.placed.items[g].at < at) g += 1;
            const cx = if (g < l.placed.items.len) l.placed.items[g].x else total;
            var h = g;
            while (h < l.placed.items.len and l.placed.items[h].at < next) h += 1;
            const nx = if (h < l.placed.items.len) l.placed.items[h].x else total;
            const space = next == at + 1 and seg[at] == ' ';
            try l.stops.append(gpa, .{ .at = @intCast(start + at), .x = x0 + cx, .w = @max(nx - cx, 0), .kind = if (space) .space else .glyph });
            at = next;
        }
        return x0 + total;
    }

    fn wrap(l: *LineLayout, gpa: std.mem.Allocator, width: f32) error{OutOfMemory}!void {
        const stops = l.stops.items;
        const n: u32 = @intCast(stops.len);
        var first: u32 = 0;
        while (true) {
            if (first >= n) {
                // An empty line, or nothing after the last break: one (empty) row.
                if (l.rows.items.len == 0) try l.rows.append(gpa, .{ .first = n, .end = n });
                return;
            }
            const x0 = stops[first].x;
            var i = first;
            var fits_to = n;
            while (i < n) : (i += 1) {
                const s = stops[i];
                // Spaces hang past the edge; anything else that pokes out starts a new row.
                if (s.kind != .space and s.x + s.w - x0 > width + 0.01) {
                    fits_to = i;
                    break;
                }
            }
            if (fits_to == n) {
                try l.rows.append(gpa, .{ .first = first, .end = n });
                return;
            }
            // Break after the last run of spaces before the cluster that didn't fit.
            var brk = fits_to;
            while (brk > first + 1 and !(stops[brk - 1].kind == .space and stops[brk].kind != .space)) brk -= 1;
            if (!(brk > first and stops[brk - 1].kind == .space and stops[brk].kind != .space)) {
                // One word wider than the row: break between clusters, at least one per row.
                brk = @max(fits_to, first + 1);
            }
            try l.rows.append(gpa, .{ .first = first, .end = brk });
            first = brk;
        }
    }

    /// Where row `r` starts and ends, in bytes from the line's start.
    pub fn rowBytes(l: *const LineLayout, r: Row) [2]u32 {
        const s = l.stops.items;
        const start = if (r.first < s.len) s[r.first].at else l.len;
        const end = if (r.end < s.len) s[r.end].at else l.len;
        return .{ start, end };
    }

    /// Where row `r` starts on the unwrapped line.
    pub fn rowX(l: *const LineLayout, r: Row) f32 {
        return if (r.first < l.stops.items.len) l.stops.items[r.first].x else l.end_x;
    }

    /// The row byte `at` (from the line's start) is drawn in. A boundary between two rows belongs
    /// to the row it starts; the line's end belongs to the last row.
    pub fn rowOf(l: *const LineLayout, at: u32) usize {
        const rows = l.rows.items;
        for (rows, 0..) |r, i| {
            const b = l.rowBytes(r);
            if (at < b[1] or i == rows.len - 1) return i;
        }
        return 0;
    }

    /// The cell the cursor at byte `at` covers in its row: x from the row's start, and the width
    /// of the cluster there (a space's width at the end of the line).
    pub fn caret(l: *const LineLayout, at: u32) struct { row: usize, x: f32, w: f32 } {
        const ri = l.rowOf(at);
        const r = l.rows.items[ri];
        const x0 = l.rowX(r);
        for (l.stops.items[r.first..r.end]) |s| {
            if (s.at >= at) {
                // A tab is drawn as a block one space wide at its start, as CodeMirror does.
                const w = if (s.kind == .tab) l.space_w else s.w;
                return .{ .row = ri, .x = s.x - x0, .w = if (w > 0) w else l.space_w };
            }
        }
        const end_x = if (r.end < l.stops.items.len) l.stops.items[r.end].x else l.end_x;
        return .{ .row = ri, .x = end_x - x0, .w = l.space_w };
    }

    /// The byte (from the line's start) a click at `x` (from the row's start) in row `ri` lands
    /// on: the boundary nearest to it. Past the end of a row that wraps, the start of its last
    /// cluster (so the cursor stays in the row clicked); past the line's end, the end.
    pub fn hit(l: *const LineLayout, ri: usize, x: f32) u32 {
        const r = l.rows.items[ri];
        const x0 = l.rowX(r);
        const stops = l.stops.items[r.first..r.end];
        for (stops) |s| {
            const left = s.x - x0;
            if (x < left + s.w / 2) return s.at;
        }
        if (ri + 1 < l.rows.items.len and stops.len > 0) return stops[stops.len - 1].at;
        return l.rowBytes(r)[1];
    }

    /// How many clusters come before byte `at`: the status bar's column, less one.
    pub fn column(l: *const LineLayout, at: u32) usize {
        var n: usize = 0;
        for (l.stops.items) |s| {
            if (s.at >= at) break;
            n += 1;
        }
        return n;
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

test "clusters: ASCII, an accent that combines, a flag, CR LF" {
    try std.testing.expectEqual(@as(usize, 1), clusterEnd("ab", 0));
    try std.testing.expectEqual(@as(usize, 3), clusterEnd("e\u{301}x", 0));
    const flag = "\u{1F1EE}\u{1F1F3}!";
    try std.testing.expectEqual(@as(usize, 8), clusterEnd(flag, 0));
    try std.testing.expectEqual(@as(usize, 2), clusterEnd("\r\n", 0));
}

test "a line wraps after spaces, keeps hanging spaces on the row, and breaks a long word" {
    const gpa = std.testing.allocator;
    const fonts = test_fonts.fonts();
    const style: text.Style = .{ .size = 10 };
    var l: LineLayout = .{};
    defer l.deinit(gpa);
    const cell = text.measure(&fonts, style, "a");
    // Ten cells wide: "aaaa bbbb cccc" breaks after "bbbb ".
    try l.layout(gpa, &fonts, style, "aaaa bbbb cccc", cell * 10);
    try std.testing.expectEqual(@as(usize, 2), l.rows.items.len);
    try std.testing.expectEqual([2]u32{ 0, 10 }, l.rowBytes(l.rows.items[0]));
    try std.testing.expectEqual([2]u32{ 10, 14 }, l.rowBytes(l.rows.items[1]));
    // The second row starts at x = 0 of its own.
    try std.testing.expectEqual(@as(f32, 0), l.caret(10).x);
    try std.testing.expectEqual(@as(usize, 1), l.caret(10).row);
    // A word longer than a row breaks between clusters.
    try l.layout(gpa, &fonts, style, "abcdefghijklmnop", cell * 10);
    try std.testing.expectEqual(@as(usize, 2), l.rows.items.len);
    try std.testing.expectEqual([2]u32{ 0, 10 }, l.rowBytes(l.rows.items[0]));
    // Spaces at the edge hang instead of wrapping.
    try l.layout(gpa, &fonts, style, "aaaaaaaaaa     b", cell * 10);
    try std.testing.expectEqual([2]u32{ 0, 15 }, l.rowBytes(l.rows.items[0]));
}

test "an empty line has one row, and its cursor is a space wide" {
    const gpa = std.testing.allocator;
    const fonts = test_fonts.fonts();
    var l: LineLayout = .{};
    defer l.deinit(gpa);
    try l.layout(gpa, &fonts, .{ .size = 14 }, "", 100);
    try std.testing.expectEqual(@as(usize, 1), l.rows.items.len);
    const c = l.caret(0);
    try std.testing.expectEqual(@as(f32, 0), c.x);
    try std.testing.expect(c.w > 7 and c.w < 9);
    try std.testing.expectEqual(@as(u32, 0), l.hit(0, 50));
}

test "tabs reach the next stop of two spaces, and clicks land on the nearest boundary" {
    const gpa = std.testing.allocator;
    const fonts = test_fonts.fonts();
    const style: text.Style = .{ .size = 10 };
    var l: LineLayout = .{};
    defer l.deinit(gpa);
    const sp = text.measure(&fonts, style, " ");
    try l.layout(gpa, &fonts, style, "a\tb", 1000);
    // "a" ends at 1 space; the tab goes on to 2.
    try std.testing.expectApproxEqAbs(sp, l.stops.items[1].w, 0.001);
    try std.testing.expectApproxEqAbs(2 * sp, l.stops.items[2].x, 0.001);
    try std.testing.expectEqual(@as(u32, 0), l.hit(0, 0.2 * sp));
    try std.testing.expectEqual(@as(u32, 1), l.hit(0, 0.6 * sp));
    try std.testing.expectEqual(@as(u32, 3), l.hit(0, 50 * sp));
    try std.testing.expectEqual(@as(usize, 2), l.column(2));
}

test "an accented letter is one stop, so the cursor never splits it" {
    const gpa = std.testing.allocator;
    const fonts = test_fonts.fonts();
    var l: LineLayout = .{};
    defer l.deinit(gpa);
    try l.layout(gpa, &fonts, .{ .size = 10 }, "ae\u{301}b", 1000);
    try std.testing.expectEqual(@as(usize, 3), l.stops.items.len);
    try std.testing.expectEqual(@as(u32, 1), l.stops.items[1].at);
    try std.testing.expectEqual(@as(u32, 4), l.stops.items[2].at);
}
