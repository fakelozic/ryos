//! Sentences with keys in them: words flow from line to line, and a key is drawn as a key. What is written how stands in tips.zig.

const std = @import("std");
const frame = @import("frame");
const Keys = @import("keys.zig").Keys;
const Frame = frame.Frame;
const Rect = frame.Rect;
const Color = frame.Color;
const style = frame.style;
const round = frame.look.round;
const Text = @import("zui").text.Style;

/// One word, or one key. Words that belong together without a blank, such as a key and the comma after it, stay on one line.
const Piece = struct {
    words: []const u8,
    kind: enum { plain, strong, key } = .plain,
    /// A new line may begin here.
    free: bool,
    /// What is between it and the one before.
    gap: enum { none, blank, keys } = .none,
};

/// More than the longest tip has, and than any shortcut.
const Pieces = struct {
    all: [160]Piece = undefined,
    len: usize = 0,
    /// A blank was read: the next word may stand on a new line.
    waits: bool = false,

    fn add(p: *Pieces, x: Piece) void {
        if (p.len == p.all.len or x.words.len == 0) return;
        p.all[p.len] = x;
        p.len += 1;
    }
    /// `between`: what stands before the first word.
    fn words(p: *Pieces, text: []const u8, kind: @FieldType(Piece, "kind")) void {
        var rest = text;
        while (rest.len > 0) {
            const at = std.mem.findNone(u8, rest, " ") orelse return p.blank();
            if (at > 0) p.blank();
            const end = std.mem.findScalarPos(u8, rest, at, ' ') orelse rest.len;
            p.add(.{ .words = rest[at..end], .kind = kind, .free = p.waits, .gap = if (p.waits) .blank else .none });
            p.waits = false;
            rest = rest[end..];
        }
    }
    /// "Super + Shift + S", "Super + ← or →". Empty: a person has taken the keys away.
    fn keys(p: *Pieces, text: []const u8) void {
        if (text.len == 0) return p.words("(no keys yet)", .plain);
        var parts = std.mem.splitSequence(u8, text, " + ");
        var first = true;
        while (parts.next()) |part| {
            var ways = std.mem.splitSequence(u8, part, " or ");
            var n: usize = 0;
            while (ways.next()) |w| : (n += 1) {
                if (n > 0) p.add(.{ .words = "or", .free = false, .gap = .blank });
                p.add(.{ .words = w, .kind = .key, .free = first and p.waits, .gap = if (n > 0 or (first and p.waits)) .blank else if (first) .none else .keys });
                first = false;
            }
        }
        p.waits = false;
    }
    fn blank(p: *Pieces) void {
        p.waits = p.len > 0;
    }

    fn read(p: *Pieces, text: []const u8, known: *const Keys) void {
        var rest = text;
        var strong = false;
        while (std.mem.findAny(u8, rest, "*{[")) |at| {
            p.words(rest[0..at], if (strong) .strong else .plain);
            const sign = rest[at];
            rest = rest[at + 1 ..];
            if (sign == '*') {
                strong = !strong;
                continue;
            }
            const in, rest = std.mem.cutScalar(u8, rest, if (sign == '{') '}' else ']') orelse return;
            if (sign == '[') p.keys(in) else if (known.of(in)) |k| p.keys(k) else p.words("its shortcut", .plain);
        }
        p.words(rest, if (strong) .strong else .plain);
    }
};

/// How high a key is beside letters of this size.
pub fn keyHigh(size: f32) f32 {
    return @round(size * 1.45);
}
fn keySize(size: f32) f32 {
    return size * 0.81;
}

pub const Style = struct { size: f32, step: f32, color: Color };

/// Draws it, its first line's middle at `mid`, or only measures (`draw` false). Gives how many lines it takes.
pub fn flow(f: *Frame, text: []const u8, known: *const Keys, x: f32, mid: f32, room: f32, s: Style, draw: bool) f32 {
    var p: Pieces = .{};
    p.read(text, known);
    return lay(f, p.all[0..p.len], x, mid, room, s, draw);
}
/// Only keys, their right end at `right`.
pub fn keysTo(f: *Frame, text: []const u8, right: f32, mid: f32, size: f32, c: Color) f32 {
    var p: Pieces = .{};
    p.keys(text);
    var w: f32 = 0;
    for (p.all[0..p.len], 0..) |*i, n| w += (if (n > 0) gapOf(f, i, size) else 0) + wideOf(f, i, size);
    _ = lay(f, p.all[0..p.len], right - w, mid, w + 1, .{ .size = size, .step = 0, .color = c }, true);
    return w;
}
fn lay(f: *Frame, all: []const Piece, x: f32, mid: f32, room: f32, s: Style, draw: bool) f32 {
    var at: f32 = 0;
    var line: f32 = 0;
    for (all, 0..) |*i, n| {
        var gap = if (at > 0) gapOf(f, i, s.size) else 0;
        if (i.free and at > 0) {
            // All that stays with it has to have room.
            var w = gap + wideOf(f, i, s.size);
            for (all[n + 1 ..]) |*j| {
                if (j.free) break;
                w += gapOf(f, j, s.size) + wideOf(f, j, s.size);
            }
            if (at + w > room) {
                at = 0;
                gap = 0;
                line += 1;
            }
        }
        at += gap;
        if (draw) paint(f, i, x + at, mid + line * s.step, s);
        at += wideOf(f, i, s.size);
    }
    return line + 1;
}
fn faceOf(i: *const Piece, size: f32) Text {
    return switch (i.kind) {
        .plain => style(.text, size),
        .strong => style(.strong, size),
        .key => style(.strong, keySize(size)),
    };
}
fn gapOf(f: *Frame, i: *const Piece, size: f32) f32 {
    return switch (i.gap) {
        .none => if (i.kind == .key) 0 else 1,
        .blank => f.wide(style(.text, size), " ") + @as(f32, if (i.kind == .key) 1 else 0),
        .keys => 4,
    };
}
fn wideOf(f: *Frame, i: *const Piece, size: f32) f32 {
    const w = f.wide(faceOf(i, size), i.words);
    return if (i.kind == .key) @max(keyHigh(size), @ceil(w) + size) else w;
}
fn paint(f: *Frame, i: *const Piece, x: f32, mid: f32, s: Style) void {
    const face = faceOf(i, s.size);
    if (i.kind != .key) {
        _ = f.put(face, i.words, x, mid, .left, null, if (i.kind == .strong) f.pal.ink else s.color);
        return;
    }
    // It stands a little above the paper: its lower edge is thicker.
    const high = keyHigh(s.size);
    const r: Rect = .{ .x = f.snap(x), .y = f.snap(mid - high / 2), .w = wideOf(f, i, s.size), .h = high };
    const edge = f.thin();
    f.box(.{ .x = r.x, .y = r.y + edge, .w = r.w, .h = r.h }, .{ .radius = round.small, .exponent = round.curve, .fill = f.pal.line });
    f.box(r, .{ .radius = round.small, .exponent = round.curve, .fill = f.pal.pop, .border = .{ .width = edge, .color = f.pal.line } });
    _ = f.put(face, i.words, r.x + r.w / 2, r.y + r.h / 2, .middle, null, f.pal.ink);
}

const t = std.testing;
fn expectPieces(text: []const u8, known: *const Keys, want: []const u8) !void {
    var p: Pieces = .{};
    p.read(text, known);
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    for (p.all[0..p.len], 0..) |i, n| {
        if (n > 0) try out.writer.writeAll(if (i.free) " | " else if (i.gap == .none) "" else "_");
        switch (i.kind) {
            .plain => try out.writer.writeAll(i.words),
            .strong => try out.writer.print("*{s}*", .{i.words}),
            .key => try out.writer.print("[{s}]", .{i.words}),
        }
    }
    try t.expectEqualStrings(want, out.written());
}
test "a comma stays at its key, the keys of a shortcut stay together, and one without keys says so" {
    var k: Keys = .{};
    var said = "key id=half of=windows title=Half keys=\"Super + ← or →\"\nkey id=lock title=Lock keys=\"\"\ndone\n".*;
    try t.expect(k.hear(&said));
    try expectPieces("Press [Ctrl + Z], and *all is* well.", &k, "Press | [Ctrl]_[Z], | and | *all* | *is* | well.");
    try expectPieces("With {half}.", &k, "With | [Super]_[←]_or_[→].");
    try expectPieces("{lock} {nobody} *a*.", &k, "(no | keys | yet) | its | shortcut | *a*.");
    try expectPieces("", &k, "");
}
