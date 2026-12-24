//! Where the lines of a message's words are at one width, and what each part of them looks like.
//! Reading the words is the part `markup`.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const markup = @import("markup");
const text = zui.text;
const Look = markup.Look;
const Run = markup.Run;
const Words = markup.Words;
const one = markup.one;

// ── lines ────────────────────────────────────────────────────────────────────────────────────

pub const most_lines = 12;

/// Where the lines of some words are, at one width.
pub const Lay = struct {
    /// For what it was worked out.
    wide: f32 = -1,
    version: u32 = 0,
    most: u8 = 0,
    count: u8 = 0,
    /// There is more than the lines hold: the last one ends in "…".
    more: bool = false,
    lines: [most_lines][2]u16 = undefined,

    pub fn of(l: *Lay, fonts: *const text.Fonts, w: *const Words, size: f32, wide: f32, most: u8) *const Lay {
        if (l.wide == wide and l.most == most and l.version == kit.type_now.version) return l;
        l.* = .{ .wide = wide, .most = most, .version = kit.type_now.version };
        work(l, fonts, w, size, wide, @min(most, most_lines));
        return l;
    }

    fn work(l: *Lay, fonts: *const text.Fonts, w: *const Words, size: f32, wide: f32, most: u8) void {
        const t = w.text;
        var from: usize = 0;
        var x: f32 = 0;
        var i: usize = 0;
        while (i < t.len) {
            if (t[i] == '\n') {
                if (!l.add(from, i, most)) return l.cut(t, from);
                i += 1;
                from = i;
                x = 0;
                continue;
            }
            // The next piece that stays together, and the space after it.
            const end = pieceEnd(t, i);
            const full = measure(fonts, w, size, i, end);
            if (x + full > wide and from < i) {
                if (!l.add(from, i, most)) return l.cut(t, from);
                from = i;
                x = 0;
            }
            if (full > wide) {
                // Longer than a line on its own: it is cut where the line ends.
                const stop = cutAt(fonts, w, size, i, end, wide);
                if (stop > i and stop < end) {
                    if (!l.add(i, stop, most)) return l.cut(t, from);
                    i = stop;
                    from = i;
                    x = 0;
                    continue;
                }
            }
            x += full;
            i = end;
            if (i < t.len and t[i] == ' ') {
                x += measure(fonts, w, size, i, i + 1);
                i += 1;
            }
        }
        if (from < t.len and !l.add(from, t.len, most)) return l.cut(t, from);
    }

    /// False: there is no room for one more.
    fn add(l: *Lay, from: usize, to: usize, most: u8) bool {
        if (l.count == most) return false;
        l.lines[l.count] = .{ @intCast(from), @intCast(to) };
        l.count += 1;
        return true;
    }
    fn cut(l: *Lay, t: []const u8, from: usize) void {
        _ = from;
        l.more = true;
        if (l.count == 0) return;
        // The last line goes on past its end, for "…" to stand where it is full.
        const last = &l.lines[l.count - 1];
        last[1] = @intCast(std.mem.findScalarPos(u8, t, last[0], '\n') orelse t.len);
    }
};

/// Where a piece wider than a line is cut: every look in it has its own widths. At least one
/// letter stays on the line.
fn cutAt(fonts: *const text.Fonts, w: *const Words, size: f32, from: usize, to: usize, wide: f32) usize {
    var x: f32 = 0;
    var parts: Parts = .{ .w = w, .at = from, .to = to };
    while (parts.next()) |p| {
        const style = styleOf(p.look, size);
        const all = kit.measure(fonts, style, p.text);
        if (x + all <= wide) {
            x += all;
            continue;
        }
        var two: [2][]const u8 = undefined;
        const n = kit.wrap(fonts, style, p.text, wide - x, &two);
        const first = if (n == 2) two[0] else p.text;
        if (p.from > from and kit.measure(fonts, style, first) > wide - x) return p.from;
        return p.from + first.len;
    }
    return to;
}

fn pieceEnd(t: []const u8, from: usize) usize {
    var i = from;
    while (i < t.len and t[i] != ' ' and t[i] != '\n') {
        const c = one(t[i..]);
        i += c.len;
        // Between these a line may end anywhere.
        switch (c.code) {
            0x2e80...0x9fff, 0xac00...0xd7a3, 0xf900...0xfaff, 0xff01...0xff60, 0x20000...0x3ffff => return i,
            else => {},
        }
    }
    return i;
}

pub fn styleOf(l: Look, size: f32) text.Style {
    return kit.style(if (l.bold) .bold else if (l.italic) .italic else .text, size);
}

/// The parts of `from` to `to` that look the same, one after the other.
pub const Parts = struct {
    w: *const Words,
    at: usize,
    to: usize,
    run: usize = 0,

    pub const Part = struct { text: []const u8, look: Look, from: usize };

    pub fn next(p: *Parts) ?Part {
        if (p.at >= p.to) return null;
        while (p.run < p.w.runs.len and p.w.runs[p.run].end <= p.at) p.run += 1;
        const r: Run = if (p.run < p.w.runs.len) p.w.runs[p.run] else .{ .end = @intCast(p.w.text.len), .look = .{} };
        const end = @min(p.to, r.end);
        defer p.at = end;
        return .{ .text = p.w.text[p.at..end], .look = r.look, .from = p.at };
    }
};

fn measure(fonts: *const text.Fonts, w: *const Words, size: f32, from: usize, to: usize) f32 {
    var x: f32 = 0;
    var parts: Parts = .{ .w = w, .at = from, .to = to };
    while (parts.next()) |p| x += kit.measure(fonts, styleOf(p.look, size), p.text);
    return x;
}

const t_ = std.testing;
const readIt = markup.readIt;

test "long words are cut, and whatever comes in the runs fit the words" {
    var arena: std.heap.ArenaAllocator = .init(t_.allocator);
    defer arena.deinit();
    const long: [500]u8 = @splat('a');
    const w = try readIt(&arena, &long);
    try t_.expect(w.text.len == 203 and std.mem.endsWith(u8, w.text, "a\u{2026}"));
    const fonts = @import("fonts.zig").forTests();
    var lay: Lay = .{};
    _ = lay.of(&fonts, &w, 14, 200, 4);
    try t_.expect(lay.count == 4 and lay.more);
    var prng: std.Random.DefaultPrng = .init(4);
    const r = prng.random();
    const bits = [_][]const u8{ "<b>", "</b>", "<a href='http://x.y'>", "</a>", "<", ">", "&", "&amp;", "&#", ";", "<br>", "\n", " ", "word", "\u{65e5}\u{672c}", "\u{1f600}", "\xff", "\xe2\x82", "'", "\"", "<i>", "</i>", "=", "href", "averyveryverylongword" };
    for (0..3000) |_| {
        _ = arena.reset(.retain_capacity);
        var raw: std.ArrayList(u8) = .empty;
        for (0..r.uintLessThan(usize, 60)) |_| try raw.appendSlice(arena.allocator(), bits[r.uintLessThan(usize, bits.len)]);
        const q = try readIt(&arena, raw.items);
        try t_.expect(std.unicode.utf8ValidateSlice(q.text));
        try t_.expectEqual(q.text.len, if (q.runs.len == 0) 0 else q.runs[q.runs.len - 1].end);
        var l: Lay = .{};
        const wide: f32 = @floatFromInt(20 + r.uintLessThan(u32, 200));
        _ = l.of(&fonts, &q, 14, wide, 12);
        // Every letter is in one line, in order, and no line is too wide.
        var at: usize = 0;
        for (l.lines[0..l.count], 0..) |line, i| {
            try t_.expect(line[0] >= at and line[1] >= line[0] and line[1] <= q.text.len);
            for (q.text[at..line[0]]) |c| try t_.expect(c == '\n');
            if (!l.more or i + 1 < l.count) {
                const s = std.mem.trimEnd(u8, q.text[line[0]..line[1]], " ");
                try t_.expect(measure(&fonts, &q, 14, line[0], line[0] + s.len) <= wide + 0.6 or s.len < 8);
            }
            at = line[1];
        }
        if (!l.more) try t_.expect(at == q.text.len);
    }
}
