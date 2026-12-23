//! A key's label: its text, or the ⌫ icon. The phone calculator's (zroid-tools/apps/calculator/
//! src/label.zig) without the glow masks: on the PC every key is a circle, and its press light
//! runs out inside it.

const std = @import("std");
const zui = @import("zui");
const draw = zui.draw;
const text = zui.text;

pub const Label = union(enum) {
    text: struct { words: []const u8, style: text.Style },
    /// The ⌫ icon, this big (its 24-unit view box drawn into a square this wide).
    back: f32,
};

/// The ⌫ outline (a tag with rounded corners) in a 24-unit box: the prototype's SVG path
/// `M9 5h10a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H9l-6-7z`, its arcs as short chords.
const tag = blk: {
    var pts: [3 + 2 * 5]([2]f32) = undefined;
    var n = 0;
    pts[n] = .{ 9, 5 };
    n += 1;
    // The top right corner, centre (19, 7), from straight up round to the right.
    for (0..5) |i| {
        const a = -std.math.pi / 2.0 + std.math.pi / 2.0 * @as(f32, @floatFromInt(i)) / 4.0;
        pts[n] = .{ 19 + 2 * @cos(a), 7 + 2 * @sin(a) };
        n += 1;
    }
    // The bottom right corner, centre (19, 17).
    for (0..5) |i| {
        const a = std.math.pi / 2.0 * @as(f32, @floatFromInt(i)) / 4.0;
        pts[n] = .{ 19 + 2 * @cos(a), 17 + 2 * @sin(a) };
        n += 1;
    }
    pts[n] = .{ 9, 19 };
    n += 1;
    pts[n] = .{ 3, 12 };
    n += 1;
    break :blk pts;
};
/// How far right of its box's middle the tag's weight is, in its 24 units: the middle of the
/// area it encloses (its centroid, x 13.34). The point on the left is thin and the body with
/// the ✕ is on the right, so centred by its box (x 3 to 21) it looked 1.2 px to the right in a
/// 48 px key. It is drawn this much to the left.
pub const tag_lean = blk: {
    @setEvalBranchQuota(10_000);
    var area: f32 = 0;
    var mx: f32 = 0;
    for (tag, 0..) |a, i| {
        const b = tag[(i + 1) % tag.len];
        const c = a[0] * b[1] - b[0] * a[1];
        area += c;
        mx += (a[0] + b[0]) * c;
    }
    break :blk mx / (3 * area) - 12;
};

const cross_a = [_][2]f32{ .{ 11.5, 9.5 }, .{ 16.5, 14.5 } };
const cross_b = [_][2]f32{ .{ 16.5, 9.5 }, .{ 11.5, 14.5 } };

/// Where a text label goes, relative to the middle of its place: where its line starts, where
/// its baseline is, and how wide it is (`place`).
pub const Placed = struct { x: f32, baseline: f32, width: f32 };

/// What a label is centred by, down the page.
const Band = enum {
    /// Symbols (+ × = ÷ % ( ) . √ ±) and lowercase words ("sin", "log", "π", "x²"): their own
    /// ink, all of it. "=" and "+" sit on the maths axis, not on the letters' middle. A word's
    /// ascenders and superscripts count: centred by its x-height body alone, "sin", "mod" and
    /// "x²" looked high in their circles.
    ink,
    /// Digits, capitals, "!" or "/" in it: baseline to cap height, so every digit shares one
    /// baseline and "AC" sits as the digits do.
    cap,
};

fn bandOf(words: []const u8) Band {
    var it = (std.unicode.Utf8View.init(words) catch return .ink).iterator();
    while (it.nextCodepoint()) |c| switch (c) {
        '0'...'9', 'A'...'Z', '!', '/' => return .cap,
        else => {},
    };
    return .ink;
}

/// Where `words` goes to sit in the middle of a place: across by its ink, down by its band.
pub fn place(fonts: *const text.Fonts, s: text.Style, words: []const u8) Placed {
    const face = fonts.get(s.face);
    const width = text.measure(fonts, s, words);
    // Nothing drawn (spaces): the line box in the middle.
    const ink = text.ink(fonts, s, words) orelse
        return .{ .x = -width / 2, .baseline = face.ascent(s.size) - face.lineHeight(s.size) / 2, .width = width };
    const band: [2]f32 = switch (bandOf(words)) {
        .ink => .{ ink.top, ink.bottom },
        .cap => .{ topOf(fonts, s, "H"), 0 },
    };
    return .{ .x = -(ink.left + ink.right) / 2, .baseline = -(band[0] + band[1]) / 2, .width = width };
}

/// How far above the baseline `glyph`'s ink reaches (negative: up), as the font draws it.
fn topOf(fonts: *const text.Fonts, s: text.Style, glyph: []const u8) f32 {
    const ink = text.ink(fonts, s, glyph) orelse return 0;
    return ink.top;
}

/// Labels already placed: measuring ink walks the glyphs' outlines, so each label is placed
/// once per face and size, not in every frame it is drawn. `words` must outlive the cache (the
/// keys' labels are constants).
pub const Cache = struct {
    entries: [64]Entry = undefined,
    len: usize = 0,

    const Entry = struct { words: []const u8, face: text.FaceId, size: f32, placed: Placed };

    pub fn get(c: *Cache, fonts: *const text.Fonts, s: text.Style, words: []const u8) Placed {
        for (c.entries[0..c.len]) |e| {
            if (e.face == s.face and e.size == s.size and std.mem.eql(u8, e.words, words)) return e.placed;
        }
        const placed = place(fonts, s, words);
        // Full (the window was resized through many sizes): start again.
        if (c.len == c.entries.len) c.len = 0;
        c.entries[c.len] = .{ .words = words, .face = s.face, .size = s.size, .placed = placed };
        c.len += 1;
        return placed;
    }
};

/// Adds `label` to `list`, in the middle of `cell` (`place`); the icon as a square.
pub fn add(list: *draw.List, fonts: *const text.Fonts, cache: *Cache, label: Label, cell: draw.Rect, color: draw.Color) error{OutOfMemory}!void {
    const cx = cell.x + cell.w / 2;
    const cy = cell.y + cell.h / 2;
    switch (label) {
        .text => |t| {
            const face = fonts.get(t.style.face);
            const p = cache.get(fonts, t.style, t.words);
            const top = cy + p.baseline - face.ascent(t.style.size);
            _ = try text.render.addMeasured(list, fonts, t.style, cx + p.x, top, color, t.words, p.width, null);
        },
        .back => |size| {
            // Centred by its weight, not its box (`tag_lean`).
            const box: draw.Rect = .{ .x = cx - size / 2 - tag_lean * size / 24, .y = cy - size / 2, .w = size, .h = size };
            const style: draw.list.PathStyle = .{ .stroke = color, .stroke_width = 1.6 * size / 24, .closed = true, .sharp = 0.5 };
            try list.path(box, .{ 24, 24 }, &.{&tag}, style);
            var open = style;
            open.closed = false;
            try list.path(box, .{ 24, 24 }, &.{ &cross_a, &cross_b }, open);
        },
    }
}

test "the ⌫ tag's weight is right of its box's middle by its centroid" {
    // The shoelace centroid of the outline, worked out by hand: x 13.34 in the 24-unit box.
    try std.testing.expectApproxEqAbs(@as(f32, 1.34), tag_lean, 0.01);
}

test "labels take the band their letters fill" {
    try std.testing.expectEqual(Band.cap, bandOf("7"));
    try std.testing.expectEqual(Band.cap, bandOf("AC"));
    try std.testing.expectEqual(Band.cap, bandOf("1/x"));
    try std.testing.expectEqual(Band.cap, bandOf("n!"));
    try std.testing.expectEqual(Band.ink, bandOf("cos"));
    try std.testing.expectEqual(Band.ink, bandOf("log"));
    try std.testing.expectEqual(Band.ink, bandOf("x²"));
    try std.testing.expectEqual(Band.ink, bandOf("π"));
    try std.testing.expectEqual(Band.ink, bandOf("÷"));
    try std.testing.expectEqual(Band.ink, bandOf("( )"));
    try std.testing.expectEqual(Band.ink, bandOf("."));
}
