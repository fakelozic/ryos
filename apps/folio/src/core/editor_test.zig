//! Tests for Editor: what replays can't say (effects, the parser, messages, place), a burst of
//! typing larger than zui's 4 KiB queue, and a fuzz harness that checks the cursor rules and
//! undo after every input.

const std = @import("std");
const Document = @import("Document.zig");
const Editor = @import("Editor.zig");
const Shared = @import("Shared.zig");
const input_mod = @import("input.zig");
const Input = input_mod.Input;
const Pick = @import("pick.zig").Pick;

const testing = std.testing;
const gpa = testing.allocator;

const Fixture = struct {
    doc: *Document,
    shared: *Shared,
    ed: Editor,

    fn init(start: []const u8) !Fixture {
        const d = try gpa.create(Document);
        errdefer gpa.destroy(d);
        d.* = try .init(gpa, start);
        errdefer d.deinit();
        const s = try gpa.create(Shared);
        s.* = .init(gpa);
        return .{ .doc = d, .shared = s, .ed = .init(gpa, d, s) };
    }

    fn deinit(f: *Fixture) void {
        f.ed.deinit();
        f.doc.deinit();
        gpa.destroy(f.doc);
        f.shared.deinit();
        gpa.destroy(f.shared);
    }

    fn text(f: *Fixture) []const u8 {
        return f.doc.slice(.{ .start = 0, .end = f.doc.len() });
    }
};

test "copying says so in the footer, as nothing else shows it" {
    var f: Fixture = try .init("one two\nthree\nfour\n");
    defer f.deinit();
    const e = &f.ed;
    _ = try e.input(.{ .text = "vey" });
    try testing.expectEqualStrings("Copied", e.message.text());
    _ = try e.input(.{ .text = "yy" });
    try testing.expectEqualStrings("Copied 1 line", e.message.text());
    _ = try e.input(.{ .text = "Vjy" });
    try testing.expectEqualStrings("Copied 2 lines", e.message.text());
}

test "effects: save, save and quit, quit, and none" {
    var f: Fixture = try .init("a\n");
    defer f.deinit();
    const e = &f.ed;
    try testing.expectEqual(Editor.Effect{ .save = .{} }, try e.input(.chord('s', .{ .ctrl = true })));
    _ = try e.input(.{ .text = ":w!" });
    try testing.expectEqual(Editor.Effect{ .save = .{ .force = true } }, try e.input(.named(.enter)));
    _ = try e.input(.{ .text = ":wq" });
    try testing.expectEqual(Editor.Effect{ .save = .{ .then_quit = true } }, try e.input(.named(.enter)));
    _ = try e.input(.{ .text = ":wq!" });
    try testing.expectEqual(Editor.Effect{ .save = .{ .force = true, .then_quit = true } }, try e.input(.named(.enter)));
    _ = try e.input(.{ .text = ":x" });
    try testing.expectEqual(Editor.Effect.quit, try e.input(.named(.enter)));
    _ = try e.input(.{ .text = ":q" });
    try testing.expectEqual(Editor.Effect.quit, try e.input(.named(.enter)));
    _ = try e.input(.{ .text = "x:x" });
    try testing.expectEqual(Editor.Effect{ .save = .{ .then_quit = true } }, try e.input(.named(.enter)));
    _ = try e.input(.{ .text = ":x!" });
    try testing.expectEqual(Editor.Effect{ .save = .{ .force = true, .then_quit = true } }, try e.input(.named(.enter)));
    _ = try e.input(.{ .text = ":q!" });
    try testing.expectEqual(Editor.Effect.quit, try e.input(.named(.enter)));
    // Ctrl+S in Insert; the session stays open.
    _ = try e.input(.{ .text = "i" });
    try testing.expectEqual(Editor.Effect{ .save = .{} }, try e.input(.chord('s', .{ .ctrl = true })));
    try testing.expectEqual(Editor.Mode.insert, e.mode);
    // Other chords do nothing anywhere.
    try testing.expectEqual(Editor.Effect.none, try e.input(.chord('s', .{ .ctrl = true, .alt = true })));
    _ = try e.input(.named(.escape));
    try testing.expectEqual(Editor.Effect.none, try e.input(.chord('r', .{ .super = true })));
}

test "say: messages that don't fit are cut at a character's end; wrote() says it like Vim" {
    var f: Fixture = try .init("a\nb\n");
    defer f.deinit();
    const e = &f.ed;
    var accents: [300]u8 = undefined;
    for (0..150) |i| @memcpy(accents[i * 2 ..][0..2], "é");
    e.say(.err, "{s}", .{&accents});
    try testing.expectEqual(Editor.Message.Kind.err, e.message.kind);
    try testing.expectEqual(@as(usize, 200), e.message.text().len);
    try testing.expect(std.unicode.utf8ValidateSlice(e.message.text()));
    e.say(.info, "{s}{s}", .{ "x", &accents });
    try testing.expectEqual(@as(usize, 199), e.message.text().len);
    try testing.expect(std.unicode.utf8ValidateSlice(e.message.text()));
    e.wrote("binsar.md", false, 4);
    try testing.expectEqualStrings("\"binsar.md\" 2L, 4B written", e.message.text());
    e.wrote("new.md", true, 4);
    try testing.expectEqualStrings("\"new.md\" [New] 2L, 4B written", e.message.text());
    // The next input clears it.
    _ = try e.input(.{ .text = "l" });
    try testing.expectEqual(Editor.Message.Kind.none, e.message.kind);
    try testing.expectEqualStrings("", e.message.text());
    // No final newline still counts the last line; an empty text has none.
    var g: Fixture = try .init("a\nb");
    defer g.deinit();
    g.ed.wrote("x", false, 3);
    try testing.expectEqualStrings("\"x\" 2L, 3B written", g.ed.message.text());
    var h: Fixture = try .init("");
    defer h.deinit();
    h.ed.wrote("x", false, 0);
    try testing.expectEqualStrings("\"x\" 0L, 0B written", h.ed.message.text());
}

test "place: onto a boundary, off the line's end in Normal mode, anywhere in Insert" {
    var f: Fixture = try .init("ab\r\ne\u{301}\n");
    defer f.deinit();
    const e = &f.ed;
    e.place(3); // between CR and LF
    try testing.expectEqual(@as(usize, 1), e.cursor);
    e.place(6); // inside e + U+0301
    try testing.expectEqual(@as(usize, 4), e.cursor);
    e.place(100);
    try testing.expectEqual(@as(usize, 8), e.cursor); // the empty last line
    e.want_col = 3;
    e.place(2);
    try testing.expectEqual(@as(?usize, null), e.want_col);
    try testing.expectEqual(@as(usize, 1), e.cursor);
    _ = try e.input(.{ .text = "i" });
    e.place(2);
    try testing.expectEqual(@as(usize, 2), e.cursor);
    try testing.expectEqual(@as(usize, 2), e.column());
}

test "the column is the count of characters before the cursor, whatever they are" {
    var prng: std.Random.DefaultPrng = .init(31);
    const r = prng.random();
    const parts = [_][]const u8{ "a", "plain words that go on for more than one step of the count, ", "\t", "\r", "e\u{301}", "\u{301}", "\u{65E5}", "\u{1F468}\u{200D}\u{1F469}", "\u{1F1EE}\u{1F1F3}" };
    for (0..300) |_| {
        var f: Fixture = try .init("first\n");
        defer f.deinit();
        const d = f.doc;
        for (0..r.uintLessThan(usize, 25)) |_| {
            // Anywhere, so that the gap is anywhere too.
            const at = @max(6, d.floorBoundary(r.uintAtMost(usize, d.len())));
            try d.replace(.{ .start = at, .end = at }, parts[r.uintLessThan(usize, parts.len)]);
        }
        var n: usize = 0;
        var at: usize = 6;
        while (true) : (n += 1) {
            f.ed.cursor = at;
            try testing.expectEqual(n, f.ed.column());
            if (at == d.len()) break;
            at = d.clusterEnd(at);
        }
    }
}

test "command line: what it shows, and Backspace by characters" {
    var f: Fixture = try .init("");
    defer f.deinit();
    const e = &f.ed;
    _ = try e.input(.{ .text = ":wé" });
    try testing.expectEqual(Editor.Mode.command, e.mode);
    try testing.expectEqualStrings("wé", e.commandText());
    _ = try e.input(.named(.backspace));
    try testing.expectEqualStrings("w", e.commandText());
    _ = try e.input(.named(.left)); // does nothing yet
    try testing.expectEqualStrings("w", e.commandText());
    _ = try e.input(.chord('s', .{ .ctrl = true }));
    try testing.expectEqual(Editor.Mode.command, e.mode);
    _ = try e.input(.named(.escape));
    try testing.expectEqual(Editor.Mode.normal, e.mode);
    // A new `:` starts empty.
    _ = try e.input(.{ .text = ":" });
    try testing.expectEqualStrings("", e.commandText());
}

test "typed bytes that aren't UTF-8 go in as U+FFFD" {
    var f: Fixture = try .init("");
    defer f.deinit();
    _ = try f.ed.input(.{ .text = "ia\xffb\xe2\x82" });
    try testing.expectEqualStrings("a\u{fffd}b\u{fffd}\u{fffd}", f.text());
    // In Normal mode a bad byte is no command.
    _ = try f.ed.input(.named(.escape));
    _ = try f.ed.input(.{ .text = "\xff" });
    try testing.expectEqual(Editor.Mode.normal, f.ed.mode);
}

test "a burst over 4 KiB arrives exactly once, whether in one piece or key by key" {
    // PLAN.md F1 exit: zui's typing queue holds 4,096 bytes; the editor must take a longer burst
    // however the app hands it over.
    var burst: [6000]u8 = undefined;
    var prng: std.Random.DefaultPrng = .init(0xb0257);
    var n: usize = 0;
    const r = prng.random();
    while (n < burst.len - 4) {
        const pick = r.uintLessThan(u8, 10);
        const piece: []const u8 = switch (pick) {
            0 => "é",
            1 => "日",
            2 => "\u{1F600}",
            3 => " ",
            else => &.{'a' + @as(u8, @intCast(r.uintLessThan(u8, 26)))},
        };
        @memcpy(burst[n..][0..piece.len], piece);
        n += piece.len;
    }
    const text = burst[0..n];
    for ([_]usize{ text.len, 1, 7, 4096 }) |chunk| {
        var f: Fixture = try .init("[]\n");
        defer f.deinit();
        _ = try f.ed.input(.{ .text = "a" });
        var at: usize = 0;
        while (at < text.len) {
            var end = @min(text.len, at + chunk);
            while (end < text.len and text[end] & 0xc0 == 0x80) end += 1;
            _ = try f.ed.input(.{ .text = text[at..end] });
            at = end;
        }
        _ = try f.ed.input(.named(.escape));
        const got = f.text();
        try testing.expectEqualStrings("[", got[0..1]);
        try testing.expectEqualStrings(text, got[1 .. got.len - 2]);
        try testing.expectEqualStrings("]\n", got[got.len - 2 ..]);
        // One undo step takes the whole burst back.
        _ = try f.ed.input(.{ .text = "u" });
        try testing.expectEqualStrings("[]\n", f.text());
        try testing.expect(!f.doc.dirty());
    }
}

/// Bytes handed to zui's cluster rules while `keys` run on a document of two copies of a line
/// of about `size` bytes made of `unit`, the cursor at the first line's end.
fn scannedFor(unit: []const u8, size: usize, keys: []const u8) !usize {
    const grapheme = @import("grapheme.zig");
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    for (0..2) |_| {
        for (0..size / unit.len) |_| try text.appendSlice(gpa, unit);
        try text.append(gpa, '\n');
    }
    var f: Fixture = try .init(text.items);
    defer f.deinit();
    _ = try f.ed.input(.named(.end));
    f.ed.want_col = null;
    grapheme.scanned = 0;
    for (keys) |k| _ = try f.ed.input(.{ .text = &.{k} });
    return grapheme.scanned;
}

test "long lines: j and k read a line a few times, h and x a few clusters (review C1)" {
    // A line four times as long may cost four times as much, not sixteen. Before the fix one j
    // read the line once per cluster before the cursor: 4.2 s for 16 KB of Hebrew (ReleaseSafe).
    const units = [_][]const u8{
        "abcdefgh ",
        "\u{5E9}\u{5DC}\u{5D5}\u{5DD} ", // Hebrew
        "\u{3AC}\u{3AD}\u{3AF} ", // Greek with tonos
        "\u{1F600}", // emoji
        "\u{915}\u{94D}\u{937}\u{947}\u{924}\u{94D}\u{930}", // Devanagari, no spaces
        "e\u{301}", // combining marks
        "\u{1F1EE}\u{1F1F3}", // flags
        "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", // a family: one cluster of five
    };
    for (units) |unit| {
        const small = try scannedFor(unit, 2 << 10, "jk");
        const big = try scannedFor(unit, 8 << 10, "jk");
        try testing.expect(big <= 5 * @max(small, 1));
        try testing.expect(big <= 100 * (8 << 10));
        // h and x: the clusters near the cursor, whatever the line's length. Only flags depend
        // on every flag before them (pairs are counted from the line's start), so they read the
        // line back to its start, once per key.
        const keys = "hhhhhhhhhhxxxxxxxxxx";
        const near_small = try scannedFor(unit, 2 << 10, keys);
        const near_big = try scannedFor(unit, 8 << 10, keys);
        if (std.mem.startsWith(u8, unit, "\u{1F1EE}")) {
            try testing.expect(near_big <= 5 * near_small);
        } else {
            try testing.expectEqual(near_small, near_big);
            try testing.expect(near_big <= 20_000);
        }
    }
}

test "out of memory while typing leaves a consistent editor" {
    try testing.checkAllAllocationFailures(gpa, typingUnderPressure, .{});
}

fn typingUnderPressure(a: std.mem.Allocator) !void {
    var d: Document = try .init(a, "one\r\ntwo\r\n");
    defer d.deinit();
    var shared: Shared = .init(a);
    defer shared.deinit();
    var e: Editor = .init(a, &d, &shared);
    defer e.deinit();
    const inputs = [_]Input{ .{ .text = "jA" }, .{ .text = "i" }, .{ .text = "x\xffy" }, .named(.enter), .named(.backspace), .named(.escape), .{ .text = "x:w" }, .named(.enter), .{ .text = "u" }, .{ .text = "vjdp.yyP3x" }, .{ .text = "ofoo" }, .named(.left), .{ .text = "b" }, .named(.escape), .{ .text = "2./o" }, .named(.enter), .{ .text = "ciwz" }, .named(.escape), .{ .text = "V~uJ" } };
    for (inputs) |in| {
        const before = d.version;
        _ = e.input(in) catch |err| {
            // Whatever the editor did, the document is whole and the cursor on it.
            try testing.expect(e.cursor <= d.len());
            try testing.expect(d.version >= before);
            return err;
        };
    }
}

// ── Fuzzing ──

const starts = [_][]const u8{
    "",
    "a\nb\n",
    "one\r\ntwo\r\n\r\nthree",
    "e\u{301}\u{1F468}\u{200D}\u{1F469}\n\n",
    "\xEF\xBB\xBFx\ny\r\nz",
    "\t \n",
    "    if (a[0] == 'x') {\n        f(\"a b\");\n    }\n\n\n  - one two, three\n",
    "\u{5E9}\u{5DC} a.b\n\u{1F1EE}\u{1F1F3}\u{1F1EE}\u{1F1F3}\r\n   \r\n",
};

/// Every key of Normal and Visual mode, and text for Insert, the prompts and the parser's edges.
const texts = [_][]const u8{
    "h",       "j",         "k",           "l",  "w",    "b",  "e",  "W",  "B",    "E",    "0",   "^",  "$",  "gg",  "G",  "ge", "gj",   "gk",     "gv",   "g",
    "f",       "t",         "F",           "T",  ";",    ",",  "%",  "{",  "}",    "+",    "-",   "_",  "n",  "N",   "*",  "#",  "/",    "?",      "/o\r", "?a\r",
    "d",       "c",         "y",           "dd", "cc",   "yy", "D",  "C",  "Y",    "x",    "X",   "s",  "S",  "r",   "J",  "~",  "p",    "P",      ".",    "u",
    "i",       "a",         "I",           "A",  "o",    "O",  "v",  "V",  "iw",   "aw",   "ip",  "ap", "i(", "a\"", "i'", "i{", "\"_",  "\"0",    "\"+",  "2",
    "3",       "7",         "99999999999", "z",  "zt",   "Z",  "ZZ", "m",  "q",    "Q",    ">",   "<",  "=",  "!",   ":",  ":w", ":3\r", ":noh\r", "\r",   "ab",
    "g-",      "g+",        "3g-",
    "é",
    "\u{301}", "\u{1F600}", "\u{200D}",    "\n", "\r\n", " ",  "  ", "\t", "\xff", "\x00", "ihi", ":q", "(",  ")",   "\"",
};

/// Random keys, text, clicks, pastes and switches of the Vim keys into an editor; after each, the
/// rules hold, and in the end undo leads back to the start. `pick` decides everything: the fuzzer
/// or a seeded random.
fn editorRun(pick: Pick, steps: usize) !void {
    const named = std.enums.values(input_mod.Named);
    const start = starts[pick.below(starts.len)];
    var d: Document = try .init(gpa, start);
    defer d.deinit();
    // A huge count (`99999999999O`) makes one step so big that the ones before it are dropped.
    d.history.limit = std.math.maxInt(usize);
    var shared: Shared = .init(gpa);
    defer shared.deinit();
    var e: Editor = .init(gpa, &d, &shared);
    defer e.deinit();
    e.view_rows = pick.atMost(0, 4);
    if (pick.below(4) == 0) {
        shared.vim_keys = false;
        try e.vimChanged();
    }
    // The last few inputs, printed when a rule breaks.
    var said: [12][80]u8 = @splat(@splat(0));
    var count: usize = 0;
    errdefer for (0..@min(count, said.len)) |i| {
        std.debug.print("{s}\n", .{std.mem.sliceTo(&said[(count - @min(count, said.len) + i) % said.len], 0)});
    };
    for (0..steps) |_| {
        if (pick.stop()) break;
        said[count % said.len] = @splat(0);
        const note = &said[count % said.len];
        count += 1;
        const anywhere = pick.below(d.len() + 3);
        switch (pick.below(12)) {
            0...4 => {
                const t = texts[pick.below(texts.len)];
                tell(note, "{t} {d}..{?d}: \"{f}\"", .{ e.mode, e.cursor, e.anchor, std.zig.fmtString(t) });
                try send(&e, .{ .text = t });
            },
            5...7 => |kind| {
                const mods: input_mod.Mods = .{ .ctrl = kind == 7 or pick.below(4) == 0, .shift = pick.below(5) == 0, .alt = pick.below(12) == 0 };
                const k: Input.Key = if (kind == 7) .{ .char = "acdfghrsuvwxyz["[pick.below(15)], .mods = mods } else .{ .named = named[pick.below(named.len)], .mods = mods };
                tell(note, "{t} {d}..{?d}: key {?t} '{u}' ctrl {} shift {} alt {}", .{ e.mode, e.cursor, e.anchor, k.named, @max(k.char, ' '), mods.ctrl, mods.shift, mods.alt });
                try send(&e, .{ .key = k });
            },
            8 => {
                const extend = pick.flip();
                tell(note, "{t} {d}..{?d}: click {d} {}", .{ e.mode, e.cursor, e.anchor, anywhere, extend });
                e.click(anywhere, extend);
            },
            9 => {
                tell(note, "{t} {d}..{?d}: drag {d}", .{ e.mode, e.cursor, e.anchor, anywhere });
                e.dragTo(anywhere);
            },
            10 => {
                tell(note, "{t} {d}..{?d}: double click {d}", .{ e.mode, e.cursor, e.anchor, anywhere });
                e.selectAt(anywhere, if (pick.flip()) .word else .line);
            },
            else => if (pick.below(20) == 0) {
                tell(note, "{t} {d}..{?d}: Vim keys", .{ e.mode, e.cursor, e.anchor });
                shared.vim_keys = !shared.vim_keys;
                try e.vimChanged();
            } else if (pick.below(5) == 0) {
                const f = starts[pick.below(starts.len)];
                tell(note, "{t} {d}..{?d}: the file is now \"{f}\"", .{ e.mode, e.cursor, e.anchor, std.zig.fmtString(f) });
                try e.takeFile(f);
                const now = try d.copy(gpa, .{ .start = 0, .end = d.len() });
                defer gpa.free(now);
                try testing.expectEqualStrings(if (std.mem.startsWith(u8, f, "\xEF\xBB\xBF")) f[3..] else f, now);
            } else {
                const t = texts[pick.below(texts.len)];
                tell(note, "{t} {d}..{?d}: paste \"{f}\"", .{ e.mode, e.cursor, e.anchor, std.zig.fmtString(t) });
                try e.pasted(t, .{ .how = .here });
            },
        }
        try checkRules(&e);
        // Many steps with a huge count: nothing is dropped here, so it would fill the memory.
        if (d.history.bytes > 256 << 20) break;
        const all = try d.copy(gpa, .{ .start = 0, .end = @min(d.len(), 4000) });
        defer gpa.free(all);
        if (all.len < 4000) try testing.expect(std.unicode.utf8ValidateSlice(all));
    }
    // Leave whatever mode it is, then undo everything: back to the start.
    for (0..3) |_| _ = try e.input(.named(.escape));
    while (try d.undo()) |_| {}
    const all = try d.copy(gpa, .{ .start = 0, .end = d.len() });
    defer gpa.free(all);
    const body = if (std.mem.startsWith(u8, start, "\xEF\xBB\xBF")) start[3..] else start;
    try testing.expectEqualStrings(body, all);
    while (try d.redo()) |_| {}
}

fn tell(note: *[80]u8, comptime fmt: []const u8, args: anytype) void {
    var w: std.Io.Writer = .fixed(note[0..79]);
    w.print(fmt, args) catch {};
}

/// An input, and what an app does for it: saves succeed, the clipboard holds a small text.
fn send(e: *Editor, in: Input) !void {
    var rest: ?Input = in;
    while (rest) |now| {
        const got = try e.step(now);
        rest = if (got.rest.len > 0) .{ .text = got.rest } else null;
        switch (got.effect) {
            .save => e.doc.markSaved(e.doc.state),
            .paste => |p| try e.pasted("p\r\nq", p),
            else => {},
        }
    }
}

fn checkRules(e: *const Editor) !void {
    const d = e.doc;
    try testing.expect(e.cursor <= d.len());
    try testing.expect(d.isBoundary(e.cursor));
    if (e.anchor) |a| try testing.expect(a <= d.len() and d.isBoundary(a));
    if (e.selection()) |r| try testing.expect(r.start <= r.end and r.end <= d.len() and d.isBoundary(r.start) and d.isBoundary(r.end));
    switch (e.mode) {
        .normal => {
            const r = d.lineRange(d.lineOf(e.cursor));
            try testing.expect(e.cursor < r.end or r.start == r.end);
            try testing.expect(e.anchor == null);
            try testing.expectEqual(@as(u32, 0), d.depth);
        },
        .visual, .visual_line => {
            try testing.expect(e.anchor != null);
            try testing.expectEqual(@as(u32, 0), d.depth);
        },
        // Between two undo steps, or in one.
        .insert => {
            try testing.expect(d.depth == 0 or (d.depth == 1 and e.shared.vim_keys));
            try testing.expect(e.anchor == null or e.anchor.? != e.cursor);
        },
        .command => {},
    }
    if (e.mode != .normal and !e.mode.selects()) try testing.expectEqual(0, e.pending.items.len);
    if (!e.shared.vim_keys) try testing.expect(e.mode == .insert or e.mode == .command);
    try testing.expect(e.message.len <= e.message.buf.len);
}

test "a file that changed goes in as one step to undo, and the cursor stays with its text" {
    var f: Fixture = try .init("one\ntwo\nthree\n");
    defer f.deinit();
    const e = &f.ed;
    _ = try e.input(.{ .text = "Gkl" });
    try testing.expectEqual(9, e.cursor);
    try e.takeFile("\xEF\xBB\xBFzero\none\n2\nthree\n");
    try testing.expectEqualStrings("zero\none\n2\nthree\n", f.text());
    try testing.expect(f.doc.bom);
    try testing.expectEqual('h', f.doc.byteAt(e.cursor));
    _ = try e.input(.{ .text = "u" });
    try testing.expectEqualStrings("one\ntwo\nthree\n", f.text());
    // In the part that is new, the line and the column stay.
    _ = try e.input(.{ .text = "gg0jl" });
    try e.takeFile("one\ntwelve\nthree\n");
    try testing.expectEqual(5, e.cursor);
    // The text it is: nothing to undo.
    const before = f.doc.version;
    try e.takeFile("one\ntwelve\nthree\n");
    try testing.expectEqual(before, f.doc.version);
}

test "editor: random inputs keep the cursor rules and undo back to the start" {
    var prng: std.Random.DefaultPrng = .init(0xed17);
    for (0..2000) |_| try editorRun(.{ .random = prng.random() }, 100);
}

test "fuzz: the editor's input" {
    try testing.fuzz({}, fuzzEditor, .{ .corpus = &.{ "", "\x01\x00\x00\x00\x00\x00\x00\x00\x04\x00\x00\x00\x00\x00\x00\x00" } });
}

fn fuzzEditor(_: void, smith: *testing.Smith) anyerror!void {
    try editorRun(.{ .smith = smith }, 400);
}

test "the app's own `:` commands come back with their argument, shortened as Vim shortens them" {
    var doc: Document = try .init(testing.allocator, "a\n");
    defer doc.deinit();
    var shared: Shared = .init(testing.allocator);
    defer shared.deinit();
    var e: Editor = .init(testing.allocator, &doc, &shared);
    defer e.deinit();
    const Name = Editor.Command.Name;
    for ([_]struct { []const u8, Name, bool, []const u8 }{
        .{ "bn", .next, false, "" },
        .{ "bnext", .next, false, "" },
        .{ "bp", .previous, false, "" },
        .{ "bNext", .previous, false, "" },
        .{ "qa!", .quit_all, true, "" },
        .{ "wa", .write_all, false, "" },
        .{ "xa", .write_quit_all, false, "" },
        .{ "e a b.md", .edit, false, "a b.md" },
        .{ "edit! x", .edit, true, "x" },
        .{ "new day/one.md", .new, false, "day/one.md" },
        .{ "font inter", .font, false, "inter" },
        .{ "font", .font, false, "" },
        .{ "colo  rose pine ", .theme, false, "rose pine" },
        .{ "Zen", .zen, false, "" },
        .{ "Ex", .explore, false, "" },
        .{ "help", .help, false, "" },
        .{ "se nonu", .set, false, "nonu" },
    }) |c| {
        _ = try e.input(.{ .text = ":" });
        _ = try e.input(.{ .text = c[0] });
        const got = (try e.input(.named(.enter))).command;
        try testing.expectEqual(c[1], got.name);
        try testing.expectEqual(c[2], got.force);
        try testing.expectEqualStrings(c[3], got.argument);
        try testing.expect(e.idle());
    }
    _ = try e.input(.{ .text = ":w other name.md" });
    const s = (try e.input(.named(.enter))).save;
    try testing.expectEqualStrings("other name.md", s.to.?);
    for ([_][]const u8{ ":bn x", ":qa now", ":q x" }) |line| {
        _ = try e.input(.{ .text = line });
        try testing.expectEqual(Editor.Effect.none, try e.input(.named(.enter)));
        try testing.expect(std.mem.startsWith(u8, e.message.text(), "E488"));
    }
    // Nothing that is half done counts as idle.
    for ([_][]const u8{ "d", "3", "v", ":", "i" }) |keys| {
        _ = try e.input(.{ .text = keys });
        try testing.expect(!e.idle());
        _ = try e.input(.named(.escape));
        try testing.expect(e.idle());
    }
}

test "a word put in after an indent goes there, not into the line below" {
    for ([_]bool{ true, false }) |vim_keys| {
        var f: Fixture = try .init("    a\nbbb\n");
        defer f.deinit();
        const e = &f.ed;
        f.shared.vim_keys = vim_keys;
        try e.vimChanged();
        if (vim_keys) _ = try e.input(.{ .text = "A" }) else _ = try e.input(.named(.end));
        _ = try e.input(.named(.enter));
        try testing.expectEqualStrings("    a\n    \nbbb\n", f.text());
        try e.insertWord("#sea");
        try testing.expectEqualStrings("    a\n    #sea\nbbb\n", f.text());
        try testing.expectEqual(14, e.cursor);
    }
}

test "the next match is selected right, also when an indent goes on the way" {
    var f: Fixture = try .init("    a\nxx sea\n");
    defer f.deinit();
    const e = &f.ed;
    f.shared.vim_keys = false;
    try e.vimChanged();
    try f.shared.needle.appendSlice(gpa, "sea");
    _ = try e.input(.named(.end));
    _ = try e.input(.named(.enter));
    _ = try e.input(.chord('g', .{ .ctrl = true }));
    try testing.expectEqualStrings("    a\n\nxx sea\n", f.text());
    const r = e.selection().?;
    try testing.expectEqualStrings("sea", f.doc.slice(r));
}

test "a task made on a new line keeps the indent the line got" {
    var f: Fixture = try .init("- a\n    - [ ] b\nc\n");
    defer f.deinit();
    const e = &f.ed;
    _ = try e.input(.{ .text = "jA" });
    _ = try e.input(.named(.enter));
    try testing.expectEqual(null, e.hold());
    try testing.expectEqualStrings("- a\n    - [ ] b\n    \nc\n", f.text());
    try testing.expectEqual(20, e.cursor);
}

test "a number is a line, however big, and nothing else is" {
    var f: Fixture = try .init("a\nb\nc");
    defer f.deinit();
    const e = &f.ed;
    // Vim's "one line on" isn't here, so it must not mean "line 1".
    const lines = [_]struct { []const u8, usize }{ .{ ":2", 2 }, .{ ":99999999999999999999999", 4 }, .{ ":+1", 4 }, .{ ":1_0", 4 }, .{ ":-1", 4 } };
    for (lines, 0..) |l, i| {
        _ = try e.input(.{ .text = l[0] });
        _ = try e.input(.named(.enter));
        try testing.expectEqual(l[1], e.cursor);
        try testing.expectEqual(i > 1, e.message.kind == .err);
    }
}

test "a huge count on a line with a very long indent ends" {
    const start = try gpa.alloc(u8, 1 << 20);
    defer gpa.free(start);
    @memset(start, '\t');
    start[start.len - 1] = 'a';
    var d: Document = try .init(gpa, start);
    defer d.deinit();
    var shared: Shared = .init(gpa);
    defer shared.deinit();
    var e: Editor = .init(gpa, &d, &shared);
    defer e.deinit();
    // Every line's indent goes again when the next one comes, so the text hardly grows.
    try send(&e, .{ .text = "9000000o" });
    try send(&e, .named(.escape));
    try testing.expect(std.mem.find(u8, e.message.text(), "too much") != null);
    try testing.expect(d.lineCount() > 100);
    while (try d.undo()) |_| {}
    try testing.expectEqualStrings(start, d.slice(.{ .start = 0, .end = d.len() }));
}

test "a huge count takes no more memory than a file and its undo may, and is one step to undo" {
    // Each repeated line of the first two takes the blanks of the one before away: once an edit of its own per line.
    for ([_][2][]const u8{
        .{ "  a\n", "200000Ob" }, .{ "  a\n", "200000O" },    .{ "a\n", "200000ob" }, .{ "a\n", "99999999O" },
        .{ "a\n", "99999999i" },  .{ "a b\n", "99999999ix" },
    }) |c| {
        var d: Document = try .init(gpa, c[0]);
        defer d.deinit();
        var shared: Shared = .init(gpa);
        defer shared.deinit();
        var e: Editor = .init(gpa, &d, &shared);
        defer e.deinit();
        try send(&e, .{ .text = c[1] });
        try send(&e, .named(.escape));
        try testing.expect(d.len() <= Editor.max_text + 100);
        try testing.expect(d.history.bytes < 5 * d.len() + 10_000);
        if (std.mem.startsWith(u8, c[1], "2")) try testing.expect(d.lineCount() > 200_000);
        while (try d.undo()) |_| {}
        const all = try d.copy(gpa, .{ .start = 0, .end = d.len() });
        defer gpa.free(all);
        try testing.expectEqualStrings(c[0], all);
    }
}
