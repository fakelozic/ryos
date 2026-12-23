//! Making words bold, italic or code and back, and ticking tasks: which signs to put in and take out of a
//! line.

const std = @import("std");
const code = @import("code.zig");
const inl = @import("inline.zig");

pub const Kind = enum { bold, italic, code };

/// `[start, end)` of the text becomes `with`, which lives for ever.
pub const Edit = struct { start: usize, end: usize, with: []const u8 };

pub const Range = struct { start: usize, end: usize };

/// What of `line` a selection from `a` to `b` means: without the signs of quotes, lists and headings, and
/// without blanks at its ends. Null when nothing is left.
pub fn wordsIn(line: []const u8, a: usize, b: usize) ?Range {
    var start = @max(a, contentStart(line));
    var end = @min(b, line.len);
    while (start < end and blankByte(line[start])) start += 1;
    while (end > start and blankByte(line[end - 1])) end -= 1;
    return if (start < end) .{ .start = start, .end = end } else null;
}

/// The word at `at`, or the one that ends there. Null between blanks.
pub fn wordAt(line: []const u8, at: usize) ?Range {
    var start = @min(at, line.len);
    var end = start;
    while (start > 0 and !blankByte(line[start - 1])) start -= 1;
    while (end < line.len and !blankByte(line[end])) end += 1;
    start = @max(start, contentStart(line));
    if (start >= end) return null;
    // The comma after a word isn't its.
    var s = start;
    var e = end;
    while (s < e and std.ascii.isPunctuation(line[s])) s += 1;
    while (e > s and std.ascii.isPunctuation(line[e - 1])) e -= 1;
    return if (s < e) .{ .start = s, .end = e } else null;
}

fn blankByte(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r';
}

fn contentStart(line: []const u8) usize {
    var at = skip(line, 0);
    while (at < line.len and line[at] == '>') at = skip(line, at + 1);
    while (true) {
        const n = code.marker(line[at..]);
        if (n == 0) break;
        at = skip(line, at + n);
        if (boxAt(line, at) != null) at = skip(line, at + 3);
    }
    const n = code.run(line[at..], '#');
    if (n > 0 and n <= 6 and at + n < line.len and blankByte(line[at + n])) at = skip(line, at + n);
    return at;
}

fn skip(line: []const u8, from: usize) usize {
    var at = from;
    while (at < line.len and blankByte(line[at])) at += 1;
    return at;
}

/// The character in the box at `at`, or null when there is none.
fn boxAt(line: []const u8, at: usize) ?u8 {
    if (line.len < at + 3 or line[at] != '[' or line[at + 2] != ']') return null;
    if (line.len > at + 3 and !blankByte(line[at + 3])) return null;
    return switch (line[at + 1]) {
        ' ', 'x', 'X' => line[at + 1],
        else => null,
    };
}

fn isKind(n: *const inl.Node, kind: Kind) bool {
    return switch (kind) {
        .bold => n.kind == .strong,
        .italic => n.kind == .emphasis,
        .code => n.kind == .code,
    };
}

/// Whether the words at `r` are that already. `nodes` are the line's.
pub fn is(nodes: []const inl.Node, r: Range, kind: Kind) bool {
    return around(nodes, r, kind) != null;
}

fn around(nodes: []const inl.Node, r: Range, kind: Kind) ?*const inl.Node {
    var i = nodes.len;
    while (i > 0) {
        i -= 1;
        if (isKind(&nodes[i], kind) and nodes[i].start <= r.start and r.end <= nodes[i].end) return &nodes[i];
    }
    return null;
}

/// Takes the signs away that make the words at `r` that. Adds the edits, moved by `base`, in order.
pub fn off(gpa: std.mem.Allocator, out: *std.ArrayList(Edit), nodes: []const inl.Node, r: Range, kind: Kind, base: usize) error{OutOfMemory}!void {
    const n = around(nodes, r, kind) orelse return;
    try out.append(gpa, .{ .start = base + n.start, .end = base + n.in_start, .with = "" });
    try out.append(gpa, .{ .start = base + n.in_end, .end = base + n.end, .with = "" });
}

/// Makes the words at `r` that; parts of them that are it already become one with the rest.
pub fn on(gpa: std.mem.Allocator, out: *std.ArrayList(Edit), line: []const u8, nodes: []const inl.Node, r: Range, kind: Kind, base: usize) error{OutOfMemory}!void {
    var start = r.start;
    var end = r.end;
    // One that sticks out makes it longer, which can reach another.
    for (0..nodes.len + 1) |_| {
        const was = .{ start, end };
        for (nodes) |*n| if (isKind(n, kind) and n.start < end and n.end > start) {
            start = @min(start, n.start);
            end = @max(end, n.end);
        };
        if (was[0] == start and was[1] == end) break;
    }
    const first = out.items.len;
    try out.append(gpa, .{ .start = base + start, .end = base + start, .with = "" });
    var most: usize = 0;
    var at = start;
    for (nodes) |*n| if (isKind(n, kind) and n.start >= start and n.end <= end) {
        try out.append(gpa, .{ .start = base + n.start, .end = base + n.in_start, .with = "" });
        try out.append(gpa, .{ .start = base + n.in_end, .end = base + n.end, .with = "" });
        most = @max(most, longest(line[@min(at, n.start)..n.start]));
        most = @max(most, longest(line[n.in_start..n.in_end]));
        at = n.end;
    };
    most = @max(most, longest(line[@min(at, end)..end]));
    // `a ` b` needs longer signs than what is in it, and blanks beside them.
    const n = @min(most + 1, ticks.len);
    const signs: [2][]const u8 = switch (kind) {
        .bold => .{ "**", "**" },
        .italic => .{ "*", "*" },
        .code => if (most == 0) .{ "`", "`" } else .{ (ticks ++ " ")[ticks.len - n ..], (" " ++ ticks)[0 .. n + 1] },
    };
    out.items[first].with = signs[0];
    try out.append(gpa, .{ .start = base + end, .end = base + end, .with = signs[1] });
    // What nests ends in another order than it starts.
    std.mem.sort(Edit, out.items[first + 1 .. out.items.len - 1], {}, struct {
        fn less(_: void, a: Edit, b: Edit) bool {
            return a.start < b.start;
        }
    }.less);
}

const ticks = "````````````````";

fn longest(s: []const u8) usize {
    var most: usize = 0;
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, s, i, '`')) |k| {
        const n = code.run(s[k..], '`');
        most = @max(most, n);
        i = k + n;
    }
    return most;
}

pub const Task = enum { none, open, done };

/// What task a line is.
pub fn taskOf(line: []const u8) Task {
    const at = taskAt(line) orelse return .none;
    return if (line[at + 1] == ' ') .open else .done;
}

fn listAt(line: []const u8) usize {
    var at = skip(line, 0);
    while (at < line.len and line[at] == '>') at = skip(line, at + 1);
    return at;
}

fn taskAt(line: []const u8) ?usize {
    var at = listAt(line);
    while (true) {
        const n = code.marker(line[at..]);
        if (n == 0) return null;
        at = skip(line, at + n);
        if (boxAt(line, at) != null) return at;
    }
}

/// The edit that makes a line an open or a finished task.
pub fn task(line: []const u8, done: bool, base: usize) Edit {
    if (taskAt(line)) |at| return .{ .start = base + at + 1, .end = base + at + 2, .with = if (done) "x" else " " };
    var at = listAt(line);
    const n = code.marker(line[at..]);
    if (n == 0) return .{ .start = base + at, .end = base + at, .with = if (done) "- [x] " else "- [ ] " };
    at += n;
    const blank = at < line.len;
    if (blank) at += 1;
    return .{ .start = base + at, .end = base + at, .with = if (blank) if (done) "[x] " else "[ ] " else if (done) " [x] " else " [ ] " };
}

// ── Tests ──

const testing = std.testing;

fn apply(gpa: std.mem.Allocator, line: []const u8, edits: []const Edit) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var at: usize = 0;
    for (edits) |e| {
        try testing.expect(e.start >= at and e.end >= e.start and e.end <= line.len);
        try out.appendSlice(gpa, line[at..e.start]);
        try out.appendSlice(gpa, e.with);
        at = e.end;
    }
    try out.appendSlice(gpa, line[at..]);
    return out.toOwnedSlice(gpa);
}

/// Does it on what is between the two `|` of `text` (or on the word at the only one). Returns the line after.
fn shown(text: []const u8, kind: Kind) ![]u8 {
    const gpa = testing.allocator;
    const a = std.mem.findScalar(u8, text, '|').?;
    const b = std.mem.findScalarPos(u8, text, a + 1, '|');
    const line = try std.mem.concat(gpa, u8, &.{ text[0..a], text[a + 1 .. b orelse text.len], if (b) |i| text[i + 1 ..] else "" });
    defer gpa.free(line);
    const r = (if (b) |i| wordsIn(line, a, i - 1) else wordAt(line, a)) orelse return error.NoWords;
    var p: inl.Parser = .{};
    defer p.deinit(gpa);
    const nodes = try p.parse(gpa, line, null);
    var out: std.ArrayList(Edit) = .empty;
    defer out.deinit(gpa);
    if (is(nodes, r, kind)) try off(gpa, &out, nodes, r, kind, 0) else try on(gpa, &out, line, nodes, r, kind, 0);
    return apply(gpa, line, out.items);
}

fn expect(text: []const u8, kind: Kind, want: []const u8) !void {
    const got = try shown(text, kind);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

test "words made bold, italic and code, and back" {
    try expect("a wo|rd, b", .bold, "a **word**, b");
    try expect("a **wo|rd**, b", .bold, "a word, b");
    try expect("a |two words |b", .italic, "a *two words* b");
    try expect("a |*two words*| b", .italic, "a two words b");
    try expect("a *t|wo* b", .bold, "a ***two*** b");
    try expect("a ***t|wo*** b", .bold, "a *two* b");
    try expect("a ***t|wo*** b", .italic, "a **two** b");
    try expect("|- [ ] pack the bag|", .bold, "- [ ] **pack the bag**");
    try expect("|## Title|", .italic, "## *Title*");
    try expect("|> said| so", .code, "> `said` so");
    try expect("|a **b** c| d", .bold, "**a b c** d");
    try expect("x **a |b** c| d", .bold, "x **a b c** d");
    try expect("|a ` b|", .code, "`` a ` b ``");
    try expect("|a `b` c|", .code, "`a b c`");
    try expect("`` a ` b| ``", .code, "a ` b");
    try expect("na|\u{ef}ve", .bold, "**na\u{ef}ve**");
    try testing.expectError(error.NoWords, shown("a  |  b", .bold));
    try testing.expectError(error.NoWords, shown("- |  |", .bold));
}

test "no word is lost, whatever is in the line" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(3);
    const r = prng.random();
    const parts = [_][]const u8{ "a", "bc", " ", "`", "``", "**", "*", "_", ".", "- ", "[ ] ", "> ", "\u{e9}", "[x](y)" };
    var p: inl.Parser = .{};
    defer p.deinit(gpa);
    for (0..20_000) |_| {
        var buf: [80]u8 = undefined;
        var n: usize = 0;
        for (0..r.uintLessThan(usize, 12)) |_| {
            const s = parts[r.uintLessThan(usize, parts.len)];
            @memcpy(buf[n..][0..s.len], s);
            n += s.len;
        }
        const line = buf[0..n];
        const a = r.uintAtMost(usize, n);
        const words = wordsIn(line, a, r.intRangeAtMost(usize, a, n)) orelse continue;
        for (std.enums.values(Kind)) |kind| {
            const nodes = try p.parse(gpa, line, null);
            var out: std.ArrayList(Edit) = .empty;
            defer out.deinit(gpa);
            const was = is(nodes, words, kind);
            if (was) try off(gpa, &out, nodes, words, kind, 0) else try on(gpa, &out, line, nodes, words, kind, 0);
            try testing.expect(out.items.len >= 2);
            const got = try apply(gpa, line, out.items);
            defer gpa.free(got);
            // Only signs came or went.
            var left: std.ArrayList(u8) = .empty;
            defer left.deinit(gpa);
            for (line) |c| if (std.mem.findScalar(u8, "*_` ", c) == null) try left.append(gpa, c);
            var k: usize = 0;
            for (got) |c| if (std.mem.findScalar(u8, "*_` ", c) == null) {
                try testing.expect(k < left.items.len and left.items[k] == c);
                k += 1;
            };
            try testing.expectEqual(left.items.len, k);
        }
    }
}

test "tasks" {
    const cases = [_][3][]const u8{
        .{ "- [ ] a", "- [x] a", "- [ ] a" },
        .{ "- [X] a", "- [x] a", "- [ ] a" },
        .{ "  - a", "  - [x] a", "  - [ ] a" },
        .{ "a", "- [x] a", "- [ ] a" },
        .{ "", "- [x] ", "- [ ] " },
        .{ "> 1. a", "> 1. [x] a", "> 1. [ ] a" },
        .{ "-", "- [x] ", "- [ ] " },
    };
    for (cases) |c| for ([_]bool{ true, false }, c[1..]) |to, want| {
        const got = try apply(testing.allocator, c[0], &.{task(c[0], to, 0)});
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(want, got);
        try testing.expectEqual(if (to) Task.done else .open, taskOf(got));
    };
    try testing.expectEqual(Task.none, taskOf("[ ] a"));
}
