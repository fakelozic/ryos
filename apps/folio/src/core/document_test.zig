//! Tests for Document: each public function, a model test against a flat byte array, and a
//! fuzz harness. The model is the obvious implementation: one array, lines found by scanning,
//! undo as a snapshot of every state there was.

const std = @import("std");
const zui = @import("zui");
const Document = @import("Document.zig");
const grapheme = @import("grapheme.zig");
const Pick = @import("pick.zig").Pick;

const testing = std.testing;
const gpa = testing.allocator;

fn text(d: *const Document) ![]u8 {
    return d.copy(gpa, .{ .start = 0, .end = d.len() });
}

fn expectText(d: *const Document, want: []const u8) !void {
    const got = try text(d);
    defer gpa.free(got);
    try testing.expectEqualStrings(want, got);
}

/// The lines of `t` as the document must report them.
fn expectLines(d: *const Document, t: []const u8) !void {
    var want_count: usize = 1;
    for (t) |c| if (c == '\n') {
        want_count += 1;
    };
    try testing.expectEqual(want_count, d.lineCount());
    var start: usize = 0;
    var line: usize = 0;
    while (true) : (line += 1) {
        const nl = std.mem.findScalarPos(u8, t, start, '\n');
        var end = nl orelse t.len;
        if (nl != null and end > start and t[end - 1] == '\r') end -= 1;
        const r = d.lineRange(line);
        try testing.expectEqual(start, r.start);
        try testing.expectEqual(end, r.end);
        try testing.expectEqual(start, d.lineStart(line));
        try testing.expectEqual(line, d.lineOf(start));
        try testing.expectEqual(line, d.lineOf(end));
        if (nl == null) break;
        start = nl.? + 1;
    }
}

test "init: BOM, line endings, lines" {
    {
        var d: Document = try .init(gpa, "\xEF\xBB\xBFone\r\ntwo\r\n");
        defer d.deinit();
        try testing.expect(d.bom);
        try testing.expectEqual(Document.LineEnding.crlf, d.line_ending);
        try expectText(&d, "one\r\ntwo\r\n");
        try expectLines(&d, "one\r\ntwo\r\n");
        try testing.expect(!d.dirty());
    }
    {
        // Mixed: two LF, one CRLF, so Enter types LF.
        var d: Document = try .init(gpa, "a\nb\r\nc\n");
        defer d.deinit();
        try testing.expect(!d.bom);
        try testing.expectEqual(Document.LineEnding.lf, d.line_ending);
        try expectLines(&d, "a\nb\r\nc\n");
    }
    {
        var d: Document = try .init(gpa, "");
        defer d.deinit();
        try testing.expectEqual(@as(usize, 0), d.len());
        try testing.expectEqual(@as(usize, 1), d.lineCount());
        try testing.expectEqual(Document.Range{ .start = 0, .end = 0 }, d.lineRange(0));
        try testing.expectEqual(@as(usize, 0), d.nextBoundary(0));
        try testing.expectEqual(@as(usize, 0), d.prevBoundary(0));
    }
    {
        // A lone CR is not a line ending; a BOM only counts at the very start.
        var d: Document = try .init(gpa, "a\rb\xEF\xBB\xBF");
        defer d.deinit();
        try testing.expect(!d.bom);
        try testing.expectEqual(@as(usize, 1), d.lineCount());
        try testing.expectEqual(@as(usize, 6), d.lineRange(0).end);
    }
}

test "bytes come in at most two pieces around the gap, and byteAt agrees" {
    var d: Document = try .init(gpa, "hello world");
    defer d.deinit();
    try d.replace(.{ .start = 5, .end = 5 }, ",");
    // The gap is now after the comma.
    const parts = d.bytes(.{ .start = 2, .end = 9 });
    try testing.expectEqualStrings("llo,", parts[0]);
    try testing.expectEqualStrings(" wo", parts[1]);
    const one = d.bytes(.{ .start = 7, .end = 9 });
    try testing.expectEqualStrings("wo", one[0]);
    try testing.expectEqual(@as(usize, 0), one[1].len);
    const all = try text(&d);
    defer gpa.free(all);
    for (all, 0..) |c, i| try testing.expectEqual(c, d.byteAt(i));
    const c = try d.copy(gpa, .{ .start = 3, .end = 8 });
    defer gpa.free(c);
    try testing.expectEqualStrings("lo, w", c);
}

test "slice: one piece for drawing, the gap moved out of the way, nothing else changed" {
    var d: Document = try .init(gpa, "one\ntwo\nthree\n");
    defer d.deinit();
    try d.replace(.{ .start = 6, .end = 6 }, "X"); // the gap now sits inside line 1
    const v = d.version;
    const state = d.state;
    try testing.expectEqualStrings("twXo", d.slice(d.lineRange(1)));
    try testing.expectEqualStrings("one\ntwXo\nthree\n", d.slice(.{ .start = 0, .end = d.len() }));
    try testing.expectEqualStrings("", d.slice(.{ .start = 3, .end = 3 }));
    try testing.expectEqual(v, d.version);
    try testing.expectEqual(state, d.state);
    try expectLines(&d, "one\ntwXo\nthree\n");
    // Editing after a slice still works where the gap went.
    try d.replace(.{ .start = 0, .end = 1 }, "O");
    try expectText(&d, "One\ntwXo\nthree\n");
}

test "state, saved state and dirty: undo back to the saved text is clean" {
    var d: Document = try .init(gpa, "abc");
    defer d.deinit();
    try testing.expect(!d.canUndo() and !d.canRedo());
    try testing.expectEqual(@as(?usize, null), try d.undo());
    try testing.expectEqual(@as(?usize, null), try d.redo());
    try d.replace(.{ .start = 1, .end = 2 }, "X");
    try testing.expect(d.dirty());
    const edited = d.state;
    d.markSaved(edited);
    try testing.expect(!d.dirty());
    try testing.expectEqual(@as(?usize, 1), try d.undo());
    try testing.expect(d.dirty());
    try testing.expectEqual(@as(u64, 0), d.state);
    try testing.expectEqual(@as(?usize, 1), try d.redo());
    try testing.expect(!d.dirty());
    try testing.expectEqual(edited, d.state);
    // A new edit after undo makes a new state, never an old one.
    _ = try d.undo();
    try d.replace(.{ .start = 0, .end = 0 }, "Y");
    try testing.expect(d.state != edited and d.state != 0);
    try testing.expect(!d.canRedo());
    // Saved state null: never clean.
    d.saved_state = null;
    try testing.expect(d.dirty());
}

test "an empty replace changes nothing" {
    var d: Document = try .init(gpa, "abc");
    defer d.deinit();
    const v = d.version;
    try d.replace(.{ .start = 1, .end = 1 }, "");
    try testing.expectEqual(v, d.version);
    try testing.expect(!d.dirty() and !d.canUndo());
}

test "groups: begin/commit undo as one, nest, and an empty group leaves no step" {
    var d: Document = try .init(gpa, "one\n");
    defer d.deinit();
    d.begin(3);
    try d.replace(.{ .start = 3, .end = 3 }, "!");
    d.begin(0);
    try d.replace(.{ .start = 0, .end = 1 }, "O");
    try d.commit();
    try d.replace(.{ .start = 4, .end = 4 }, "?");
    try d.commit();
    try expectText(&d, "One!?\n");
    try testing.expectEqual(@as(?usize, 3), try d.undo());
    try expectText(&d, "one\n");
    try testing.expect(!d.canUndo());
    d.begin(0);
    try d.commit();
    try testing.expect(!d.canUndo());
    try testing.expectEqual(@as(?usize, 3), try d.redo());
    try expectText(&d, "One!?\n");
}

test "typing, backspace and delete inside a group join into one edit" {
    var d: Document = try .init(gpa, "ab\ncd");
    defer d.deinit();
    d.begin(2);
    for ("xyz", 0..) |c, i| try d.replace(.{ .start = 2 + i, .end = 2 + i }, &.{c});
    try d.replace(.{ .start = 4, .end = 5 }, ""); // backspace z
    try d.replace(.{ .start = 1, .end = 4 }, ""); // backspace y, x and b
    try d.replace(.{ .start = 1, .end = 2 }, ""); // delete the line ending
    try d.replace(.{ .start = 1, .end = 1 }, "-");
    try d.commit();
    try expectText(&d, "a-cd");
    try testing.expectEqual(@as(usize, 1), d.history.entry(0).step.edits.items.len);
    _ = try d.undo();
    try expectText(&d, "ab\ncd");
    try expectLines(&d, "ab\ncd");
    _ = try d.redo();
    try expectText(&d, "a-cd");
}

test "changes within what the last edit put in are part of it" {
    var d: Document = try .init(gpa, "one two");
    defer d.deinit();
    d.begin(4);
    try d.replace(.{ .start = 4, .end = 7 }, "\n  ");
    try d.replace(.{ .start = 5, .end = 7 }, "\n  x");
    try d.replace(.{ .start = 5, .end = 5 }, "ab");
    try d.replace(.{ .start = 4, .end = 5 }, "");
    try testing.expectEqual(@as(usize, 0), d.history.count());
    try testing.expectEqual(@as(usize, 1), d.open.?.edits.items.len);
    try d.commit();
    try testing.expectEqualStrings("one ab\n  x", d.slice(.{ .start = 0, .end = d.len() }));
    _ = try d.undo();
    try testing.expectEqualStrings("one two", d.slice(.{ .start = 0, .end = d.len() }));
    _ = try d.redo();
    try testing.expectEqualStrings("one ab\n  x", d.slice(.{ .start = 0, .end = d.len() }));
}

test "Backspace past where typing began, with the gap moved inside by drawing (review C6)" {
    var d: Document = try .init(gpa, "abcdefgh");
    defer d.deinit();
    d.begin(6);
    try d.replace(.{ .start = 6, .end = 6 }, "X");
    try d.replace(.{ .start = 7, .end = 7 }, "Y");
    // Drawing a line moves the gap: here into "bcdef", which the Backspace below removes.
    _ = d.slice(.{ .start = 7, .end = 10 });
    _ = d.slice(.{ .start = 5, .end = 10 });
    const parts = d.bytes(.{ .start = 1, .end = 6 });
    try testing.expect(parts[0].len > 0 and parts[1].len > 0);
    try d.replace(.{ .start = 1, .end = 8 }, "");
    try d.commit();
    try expectText(&d, "agh");
    try testing.expectEqualStrings("bcdef", d.history.entry(0).step.edits.items[0].removed.items);
    _ = try d.undo();
    try expectText(&d, "abcdefgh");
    _ = try d.redo();
    try expectText(&d, "agh");
}

test "lines follow edits that add and remove line endings, CRLF included" {
    var d: Document = try .init(gpa, "a\r\nb\r\nc");
    defer d.deinit();
    try d.replace(.{ .start = 1, .end = 3 }, ""); // join a and b, CRLF as one
    try expectLines(&d, "ab\r\nc");
    try d.replace(.{ .start = 2, .end = 2 }, "\r\nx\ny\r\n");
    try expectLines(&d, "ab\r\nx\ny\r\n\r\nc");
    try d.replace(.{ .start = 0, .end = 11 }, "");
    try expectLines(&d, "c");
    _ = try d.undo();
    _ = try d.undo();
    _ = try d.undo();
    try expectLines(&d, "a\r\nb\r\nc");
}

test "changedSince: the first changed line, the end, the shift" {
    var d: Document = try .init(gpa, "0\n1\n2\n3\n4\n");
    defer d.deinit();
    const v0 = d.version;
    try testing.expectEqual(Document.Changes{ .first = 6, .end = 6, .delta = 0 }, d.changedSince(v0).?);
    try d.replace(.{ .start = 4, .end = 5 }, "two\nmore"); // line 2 becomes two lines
    try testing.expectEqual(Document.Changes{ .first = 2, .end = 4, .delta = 1 }, d.changedSince(v0).?);
    const v1 = d.version;
    try d.replace(.{ .start = 0, .end = 2 }, ""); // remove line 0
    try testing.expectEqual(Document.Changes{ .first = 0, .end = 1, .delta = -1 }, d.changedSince(v1).?);
    try testing.expectEqual(Document.Changes{ .first = 0, .end = 3, .delta = 0 }, d.changedSince(v0).?);
    try testing.expectEqual(@as(?Document.Changes, null), d.changedSince(d.version + 1));
    for (0..70) |_| try d.replace(.{ .start = 0, .end = 0 }, "x");
    try testing.expectEqual(@as(?Document.Changes, null), d.changedSince(v0));
    try testing.expect(d.changedSince(d.version - 64) != null);
}

test "boundaries: never inside CR LF, a combining sequence or an emoji sequence" {
    const t = "e\u{301}\r\n\u{1F468}\u{200D}\u{1F469}x";
    var d: Document = try .init(gpa, t);
    defer d.deinit();
    try testing.expectEqual(@as(usize, 3), d.nextBoundary(0));
    try testing.expectEqual(@as(usize, 5), d.nextBoundary(3));
    try testing.expectEqual(@as(usize, 16), d.nextBoundary(5));
    try testing.expectEqual(@as(usize, 17), d.nextBoundary(16));
    try testing.expectEqual(@as(usize, 17), d.nextBoundary(17));
    try testing.expectEqual(@as(usize, 5), d.prevBoundary(16));
    try testing.expectEqual(@as(usize, 3), d.prevBoundary(5));
    try testing.expectEqual(@as(usize, 0), d.prevBoundary(3));
    try testing.expect(!d.isBoundary(4) and !d.isBoundary(1) and !d.isBoundary(9));
    try testing.expectEqual(@as(usize, 3), d.floorBoundary(4));
    try testing.expectEqual(@as(usize, 5), d.ceilBoundary(4));
    try testing.expectEqual(@as(usize, 5), d.ceilBoundary(5));
    var it = d.clusters(.{ .start = 0, .end = d.len() });
    const want = [_]Document.Range{ .{ .start = 0, .end = 3 }, .{ .start = 3, .end = 5 }, .{ .start = 5, .end = 16 }, .{ .start = 16, .end = 17 } };
    for (want) |w| try testing.expectEqual(w, it.next().?);
    try testing.expectEqual(@as(?Document.Range, null), it.next());
}

test "out of memory: every failing allocation leaves the document as it was" {
    try testing.checkAllAllocationFailures(gpa, editsUnderPressure, .{});
}

fn editsUnderPressure(a: std.mem.Allocator) !void {
    var d: Document = try .init(a, "first line\r\nsecond\r\n");
    defer d.deinit();
    const big = "0123456789\n";
    var long: [6000]u8 = undefined;
    @memset(&long, 'z');
    const steps = [_]struct { Document.Range, []const u8 }{
        .{ .{ .start = 0, .end = 0 }, big },
        .{ .{ .start = 3, .end = 3 }, &long },
        .{ .{ .start = 2, .end = 30 }, "\n\n" },
    };
    for (steps) |s| {
        const before = try text(&d);
        defer gpa.free(before);
        const lines = d.lineCount();
        const state = d.state;
        d.replace(s[0], s[1]) catch |err| {
            try expectText(&d, before);
            try testing.expectEqual(lines, d.lineCount());
            try testing.expectEqual(state, d.state);
            return err;
        };
    }
    for (0..3) |_| {
        const before = try text(&d);
        defer gpa.free(before);
        _ = d.undo() catch |err| {
            try expectText(&d, before);
            return err;
        };
    }
    _ = try d.redo();
}

// ── The model ──

const Model = struct {
    arena: std.heap.ArenaAllocator = .init(gpa),
    text: std.ArrayList(u8) = .empty,
    state: u64 = 0,
    next_state: u64 = 1,
    /// Every state an undo step ended in, by its `Id`; the first is the start.
    all: std.ArrayList(Snap) = .empty,
    here: usize = 0,

    /// `next`: where redo goes; 0 is nowhere.
    const Snap = struct { text: []const u8, state: u64, parent: usize, next: usize = 0 };

    fn init() !Model {
        var m: Model = .{};
        try m.all.append(gpa, .{ .text = "", .state = 0, .parent = 0 });
        return m;
    }

    fn deinit(m: *Model) void {
        m.arena.deinit();
        m.all.deinit(gpa);
        m.text.deinit(gpa);
    }

    fn replace(m: *Model, r: Document.Range, with: []const u8) !void {
        if (r.len() == 0 and with.len == 0) return;
        try m.text.replaceRange(gpa, r.start, r.len(), with);
        m.state = m.next_state;
        m.next_state += 1;
    }

    /// The undo step ends.
    fn commit(m: *Model) !void {
        if (m.state == m.all.items[m.here].state) return;
        const id = m.all.items.len;
        try m.all.append(gpa, .{ .text = try m.arena.allocator().dupe(u8, m.text.items), .state = m.state, .parent = m.here });
        m.all.items[m.here].next = id;
        m.here = id;
    }

    fn go(m: *Model, to: usize) !void {
        m.here = to;
        m.state = m.all.items[to].state;
        m.text.clearRetainingCapacity();
        try m.text.appendSlice(gpa, m.all.items[to].text);
    }

    /// Redo leads to `to` from every state on the way there.
    fn aim(m: *Model, to: usize) void {
        var at = to;
        while (!m.above(at)) : (at = m.all.items[at].parent) m.all.items[m.all.items[at].parent].next = at;
    }

    /// Undo comes past `id`.
    fn above(m: *const Model, id: usize) bool {
        var at = m.here;
        while (at > id) at = m.all.items[at].parent;
        return at == id;
    }
};

/// To any state, as `g-` and `g+` go.
fn goTo(d: *Document, id: zui.text.undo.Id) !bool {
    const way = d.history.aim(id) orelse return false;
    for (0..way.back) |_| try testing.expect(try d.undo() != null);
    for (0..way.on) |_| try testing.expect(try d.redo() != null);
    return true;
}

/// A typing session in one group, as Insert mode makes them: type, backspace, delete forward,
/// and now and then a jump, so every way `record` joins edits gets used.
fn session(pick: Pick, d: *Document, model: *Model, pieces: []const []const u8) !void {
    var p = pick.atMost(0, model.text.items.len);
    d.begin(p);
    const steps = pick.atMost(1, 8);
    for (0..steps) |_| {
        const n = model.text.items.len;
        const r: Document.Range, const with: []const u8 = switch (pick.below(5)) {
            0, 1 => .{ .{ .start = p, .end = p }, pieces[pick.below(pieces.len)] },
            2 => blk: {
                const k = @min(p, pick.atMost(1, 4));
                break :blk .{ .{ .start = p - k, .end = p }, "" };
            },
            3 => .{ .{ .start = p, .end = @min(n, p + pick.atMost(1, 3)) }, "" },
            else => {
                p = pick.atMost(0, n);
                continue;
            },
        };
        try d.replace(r, with);
        try model.replace(r, with);
        p = r.start + with.len;
    }
    try d.commit();
    try model.commit();
}

/// Random edits, undo and redo on a Document and on the model; after each, the same bytes,
/// lines, state and boundaries. `pick` decides everything: the fuzzer or a seeded random.
fn modelRun(pick: Pick, ops: usize, check_every: usize, history_limit: usize) !void {
    const pieces = [_][]const u8{ "a", "bc", "\n", "\r\n", "\r", "é", "\u{301}", "\u{1F600}", "\u{200D}", "日本", "line\nline\n", "\t", "  " };
    var model: Model = try .init();
    defer model.deinit();
    var d: Document = try .init(gpa, "");
    defer d.deinit();
    d.history.limit = history_limit;
    const forgets = history_limit < Document.history_limit_default;
    var versions: [8]struct { v: u64, t: []u8 } = undefined;
    var nv: usize = 0;
    defer for (versions[0..nv]) |x| gpa.free(x.t);

    var with_buf: [512]u8 = undefined;
    for (0..ops) |i| {
        if (pick.stop()) break;
        const kind = pick.below(12);
        const n = model.text.items.len;
        switch (kind) {
            0 => try session(pick, &d, &model, &pieces),
            1...5 => {
                var a = pick.atMost(0, n);
                // Longer cuts once the text grows, so it stays short enough for the boundary oracle.
                var b = pick.atMost(0, @min(n, a + @as(usize, if (n > 300) 64 else 8)));
                if (b < a) std.mem.swap(usize, &a, &b);
                var wl: usize = 0;
                // Now and then a paste, so texts grow past a few lines.
                const count = if (pick.below(8) == 0) 60 else pick.below(4);
                for (0..count) |_| {
                    const p = pieces[pick.below(pieces.len)];
                    if (wl + p.len > with_buf.len) break;
                    @memcpy(with_buf[wl..][0..p.len], p);
                    wl += p.len;
                }
                const r: Document.Range = .{ .start = a, .end = b };
                const grouped = pick.below(3) == 0;
                if (grouped) d.begin(a);
                try d.replace(r, with_buf[0..wl]);
                if (grouped) try d.commit();
                try model.replace(r, with_buf[0..wl]);
                try model.commit();
            },
            6, 7 => {
                // Over its limit the document forgets the oldest steps: then it ends sooner.
                const end = if (forgets) @backingInt(d.history.start) else 0;
                const got = try d.undo();
                try testing.expectEqual(model.here != end, got != null);
                if (got != null) try model.go(model.all.items[model.here].parent);
            },
            8 => {
                const got = try d.redo();
                const next = model.all.items[model.here].next;
                if (!forgets) try testing.expectEqual(next != 0, got != null);
                if (got != null) try model.go(next);
            },
            9 => {
                const id = pick.below(model.all.items.len);
                const got = try goTo(&d, @fromBackingInt(@as(u64, id)));
                try testing.expect(got or forgets);
                if (got) {
                    model.aim(id);
                    try model.go(id);
                }
            },
            10 => {
                const by = @as(i64, @intCast(pick.below(9))) - 4;
                const to = d.history.inTime(by);
                const id: usize = @intCast(@backingInt(to));
                if (!forgets) try testing.expectEqual(std.math.clamp(@as(i64, @intCast(model.here)) + by, 0, @as(i64, @intCast(model.all.items.len - 1))), @as(i64, @intCast(id)));
                try testing.expect(try goTo(&d, to));
                model.aim(id);
                try model.go(id);
            },
            else => {
                // Remember this version, to check changedSince later.
                if (nv == versions.len) {
                    gpa.free(versions[0].t);
                    std.mem.copyForwards(@TypeOf(versions[0]), versions[0 .. nv - 1], versions[1..nv]);
                    nv -= 1;
                }
                versions[nv] = .{ .v = d.version, .t = try gpa.dupe(u8, model.text.items) };
                nv += 1;
            },
        }
        try testing.expectEqual(model.here, @as(usize, @intCast(@backingInt(d.history.current()))));
        try testing.expectEqual(model.state, d.state);
        try testing.expectEqual(model.text.items.len, d.len());
        try checkHistory(&d);
        if (i % check_every == 0) try checkAll(&d, model.text.items, versions[0..nv]);
    }
    try checkAll(&d, model.text.items, versions[0..nv]);
}

/// History counts what its groups hold, and is under the limit unless one step is all of it.
fn checkHistory(d: *const Document) !void {
    var sum: usize = 0;
    for (0..d.history.count()) |i| sum += d.history.entry(i).step.measure();
    try testing.expectEqual(sum, d.history.bytes);
    try testing.expect(d.history.bytes <= d.history.limit or d.history.count() <= 1);
}

fn checkAll(d: *const Document, t: []const u8, versions: anytype) !void {
    try expectText(d, t);
    try expectLines(d, t);
    // Boundaries against zui's, read from the whole text.
    if (t.len <= 200) {
        const truth = try grapheme.oracle(gpa, t);
        defer gpa.free(truth);
        for (truth, 0..) |b, p| {
            try testing.expectEqual(b, d.isBoundary(p));
            if (b and p < t.len) {
                var q = p + 1;
                while (!truth[q]) q += 1;
                try testing.expectEqual(q, d.nextBoundary(p));
                try testing.expectEqual(p, d.prevBoundary(q));
            }
        }
    }
    // Lines outside a changed span are the same as in the remembered version.
    for (versions) |old| {
        const c = d.changedSince(old.v) orelse continue;
        const now_lines = try splitLines(t);
        defer gpa.free(now_lines);
        const old_lines = try splitLines(old.t);
        defer gpa.free(old_lines);
        try testing.expectEqual(@as(isize, @intCast(now_lines.len)) - @as(isize, @intCast(old_lines.len)), c.delta);
        for (0..@min(c.first, now_lines.len)) |i| try testing.expectEqualStrings(old_lines[i], now_lines[i]);
        var i = c.end;
        while (i < now_lines.len) : (i += 1) {
            const j: usize = @intCast(@as(isize, @intCast(i)) - c.delta);
            try testing.expectEqualStrings(old_lines[j], now_lines[i]);
        }
    }
}

/// Each line with its ending, so a changed ending counts as a changed line.
fn splitLines(t: []const u8) ![][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    errdefer out.deinit(gpa);
    var start: usize = 0;
    while (std.mem.findScalarPos(u8, t, start, '\n')) |nl| {
        try out.append(gpa, t[start .. nl + 1]);
        start = nl + 1;
    }
    try out.append(gpa, t[start..]);
    return out.toOwnedSlice(gpa);
}

test "model: 12,000 random edits, undos and redos agree with a flat array" {
    var prng: std.Random.DefaultPrng = .init(0xf0110);
    try modelRun(.{ .random = prng.random() }, 12_000, 7, Document.history_limit_default);
}

test "model: over a small history limit, the oldest steps go and the rest still undo right (review F1-final 4)" {
    var prng: std.Random.DefaultPrng = .init(0x11417);
    try modelRun(.{ .random = prng.random() }, 6_000, 13, 4096);
}

test "history over its limit: the oldest steps go in a batch; one step bigger than the limit stays (review F1-final 4)" {
    var d: Document = try .init(gpa, "");
    defer d.deinit();
    d.history.limit = 4096;
    for (0..200) |i| try d.replace(.{ .start = d.len(), .end = d.len() }, if (i % 2 == 0) "word " else "\n");
    try checkHistory(&d);
    const kept = d.history.count();
    try testing.expect(kept > 1 and kept < 200);
    // Undo goes back as far as is kept, no further.
    var undone: usize = 0;
    while (try d.undo()) |_| undone += 1;
    try testing.expectEqual(kept, undone);
    try testing.expect(d.len() > 0);
    while (try d.redo()) |_| {}
    try testing.expectEqual(@as(usize, 600), d.len());
    // A paste bigger than the whole limit: it alone stays, and undoes.
    const big = try gpa.alloc(u8, 10_000);
    defer gpa.free(big);
    @memset(big, 'x');
    try d.replace(.{ .start = 0, .end = 0 }, big);
    try checkHistory(&d);
    try testing.expectEqual(@as(usize, 1), d.history.count());
    try testing.expect(d.history.bytes > d.history.limit);
    _ = try d.undo();
    try testing.expectEqual(@as(usize, 600), d.len());
    // The next edit is a branch beside it, and the paste is what goes.
    try d.replace(.{ .start = 0, .end = 0 }, "a");
    try checkHistory(&d);
    try testing.expect(d.history.bytes <= d.history.limit);
}

test "model: many short runs from different seeds" {
    var prng: std.Random.DefaultPrng = .init(0xd0c);
    for (0..60) |_| try modelRun(.{ .random = prng.random() }, 150, 1, Document.history_limit_default);
}

test "fuzz: the document against the model" {
    try testing.fuzz({}, fuzzDocument, .{ .corpus = &.{ "", "\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09" } });
}

fn fuzzDocument(_: void, smith: *testing.Smith) anyerror!void {
    try modelRun(.{ .smith = smith }, 300, 1, if (smith.value(bool)) 1024 else Document.history_limit_default);
}

test "a big file: typing and far jumps stay fast and right" {
    // 10 MiB of short lines. Rescanning per edit would take many seconds here; the gap buffer
    // and the line index move only what lies between the old and the new edit point.
    const line = "the quick brown fox jumps over the lazy dog\n";
    const n = (10 << 20) / line.len;
    const big = try gpa.alloc(u8, n * line.len);
    defer gpa.free(big);
    for (0..n) |i| @memcpy(big[i * line.len ..][0..line.len], line);
    var d: Document = try .init(gpa, big);
    defer d.deinit();
    try testing.expectEqual(n + 1, d.lineCount());
    const io = testing.io;
    const t0 = std.Io.Timestamp.now(io, .awake);
    // Typing in the middle: 5,000 keys and Enters, then as many backspaces.
    const mid = d.lineStart(n / 2) + 5;
    for (0..5000) |i| {
        const at = mid + i;
        try d.replace(.{ .start = at, .end = at }, if (i % 50 == 49) "\n" else "x");
    }
    for (0..5000) |i| {
        const at = mid + 5000 - i;
        try d.replace(.{ .start = at - 1, .end = at }, "");
    }
    const typing = t0.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds;
    // Far jumps: each moves the gap up to 10 MiB.
    for (0..100) |i| {
        const at = d.lineStart((i * 7919) % (n - 1)) + 3;
        try d.replace(.{ .start = at, .end = at }, "\n");
        try d.replace(.{ .start = at, .end = at + 1 }, "");
    }
    try testing.expectEqual(n + 1, d.lineCount());
    try testing.expectEqual(@as(usize, n * line.len), d.len());
    try testing.expectEqual((n / 2) * line.len, d.lineStart(n / 2));
    try testing.expectEqual((n - 1) * line.len, d.lineStart(n - 1));
    // 10,000 edits: a full rescan each would be ~100 GB of reading. Generous for Debug.
    try testing.expect(typing < 2 * std.time.ns_per_s);
}
