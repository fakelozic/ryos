//! Replays: plain-text scripts that type into an `Editor` and check what comes out.
//!
//! A script is lines of `word arguments`. Blank lines and lines starting with `#` are skipped.
//!
//!   new                       a new case: everything before it is forgotten
//!   start "one\r\ntwo\n"      the file's bytes, as a Zig string literal (several lines join)
//!   start-file ../x/a.md      the file's bytes, read from a path beside the script (main only)
//!   rows 5                    the view's rows, for Page Up/Down
//!   input i "two words" <Esc> what the app sends, in order (below)
//!   vim off                   the Vim keys off (or on)
//!   clipboard "..."           what another program copied
//!   register "..."            what was yanked before
//!   click 5                   a click at byte 5; also drag, double-click, triple-click
//!   fail-save                 the next save fails, as a full disk would
//!   expect bytes "..."        the bytes a save would write (BOM included)
//!   expect text "..."         the document's text (no BOM)
//!   expect bytes-file ../a.md the bytes a save would write are that file's (main only)
//!   expect line 3 "..."       line 3's text (from 1), without its line ending
//!   expect cursor 12          the cursor's byte offset
//!   expect pos 2:3            the cursor's line and grapheme column, both from 1
//!   expect mode normal        normal, insert, command, visual or visual_line
//!   expect selection "..."    the selected text, or none
//!   expect register "..."     what p would put (line breaks as \n)
//!   expect clipboard "..."    what was copied last
//!   expect dirty true         the document differs from the last save
//!   expect message err        the message kind: none, info or err
//!   expect message-text "E37: No write since last change (add ! to override)"
//!   expect saves 1            successful saves so far
//!   expect quit true          the editor asked to quit
//!   expect lines 3            the document's line count
//!
//! Inputs: a bare word or a quoted string is typed text (`ihello` is `i`, then "hello" in Insert
//! mode); `<Esc>`, `<Enter>`, `<BS>`, `<Del>`, `<Tab>`, `<Left>`, `<Right>`, `<Up>`, `<Down>`,
//! `<Home>`, `<End>`, `<PageUp>` and `<PageDown>` are named keys; `<C-r>`, `<A-x>`, `<C-S-s>`,
//! `<S-Left>` are chords.
//!
//! The runner stands in for the app: a save effect marks the document's state saved (or fails,
//! after `fail-save`, leaving it dirty) and a quit effect sets `quit`. Each script runs twice:
//! as written, and with every piece of text sent one character at a time, as slow typing would
//! send it. Both runs must pass.

const std = @import("std");
const Document = @import("Document.zig");
const Editor = @import("Editor.zig");
const Shared = @import("Shared.zig");
const input = @import("input.zig");

pub const Error = error{ BadScript, OutOfMemory };

/// How a script's text is sent.
pub const Split = enum { as_written, per_character };

/// Reads a `start-file` path (relative to the script). Null: `start-file` is refused.
pub const Files = struct {
    ctx: *anyopaque,
    read: *const fn (ctx: *anyopaque, gpa: std.mem.Allocator, path: []const u8) anyerror![]u8,
};

/// Runs `script`. Returns true when every `expect` held; what failed, and where, goes to `out`.
/// A script that can't be read is `error.BadScript`, also explained in `out`.
pub fn run(gpa: std.mem.Allocator, script: []const u8, split: Split, files: ?Files, out: *std.Io.Writer) Error!bool {
    var r: Runner = .{ .gpa = gpa, .out = out, .split = split, .files = files };
    defer r.deinit();
    var lines = std.mem.splitScalar(u8, script, '\n');
    var no: usize = 0;
    while (lines.next()) |raw| {
        no += 1;
        r.line_no = no;
        const l = std.mem.trim(u8, raw, " \t\r");
        if (l.len == 0 or l[0] == '#') continue;
        r.step(l) catch |err| switch (err) {
            error.BadScript => return error.BadScript,
            error.OutOfMemory => return error.OutOfMemory,
            error.Mismatch => r.failed = true,
        };
    }
    return !r.failed;
}

/// Runs `script` both ways (`Split`). True when both pass.
pub fn runBoth(gpa: std.mem.Allocator, script: []const u8, files: ?Files, out: *std.Io.Writer) Error!bool {
    const a = try run(gpa, script, .as_written, files, out);
    const b = try run(gpa, script, .per_character, files, out);
    return a and b;
}

const Runner = struct {
    gpa: std.mem.Allocator,
    out: *std.Io.Writer,
    split: Split,
    files: ?Files,
    line_no: usize = 0,
    failed: bool = false,
    start: std.ArrayList(u8) = .empty,
    doc: ?*Document = null,
    editor: ?Editor = null,
    shared: ?*Shared = null,
    clipboard: std.ArrayList(u8) = .empty,
    rows: usize = 20,
    fail_next_save: bool = false,
    saves: usize = 0,
    quit: bool = false,

    const StepError = Error || error{Mismatch};

    fn deinit(r: *Runner) void {
        if (r.editor) |*e| e.deinit();
        if (r.doc) |d| {
            d.deinit();
            r.gpa.destroy(d);
        }
        if (r.shared) |s| {
            s.deinit();
            r.gpa.destroy(s);
        }
        r.clipboard.deinit(r.gpa);
        r.start.deinit(r.gpa);
    }

    fn bad(r: *Runner, comptime fmt: []const u8, args: anytype) Error {
        r.out.print("line {d}: " ++ fmt ++ "\n", .{r.line_no} ++ args) catch {};
        return error.BadScript;
    }

    fn mismatch(r: *Runner, comptime fmt: []const u8, args: anytype) error{Mismatch} {
        r.out.print("line {d} ({s}): " ++ fmt ++ "\n", .{ r.line_no, @tagName(r.split) } ++ args) catch {};
        return error.Mismatch;
    }

    fn step(r: *Runner, l: []const u8) StepError!void {
        const word_end = std.mem.findAny(u8, l, " \t") orelse l.len;
        const word = l[0..word_end];
        const rest = std.mem.trim(u8, l[word_end..], " \t");
        if (std.mem.eql(u8, word, "new")) {
            const fresh: Runner = .{ .gpa = r.gpa, .out = r.out, .split = r.split, .files = r.files, .line_no = r.line_no, .failed = r.failed };
            r.deinit();
            r.* = fresh;
        } else if (std.mem.eql(u8, word, "start")) {
            if (r.doc != null) return r.bad("start after input", .{});
            const s = try r.string(rest);
            defer r.gpa.free(s);
            try r.start.appendSlice(r.gpa, s);
        } else if (std.mem.eql(u8, word, "start-file")) {
            if (r.doc != null) return r.bad("start-file after input", .{});
            const f = r.files orelse return r.bad("start-file needs files (run it with `zig build replay`)", .{});
            const s = f.read(f.ctx, r.gpa, rest) catch |err| return r.bad("can't read {s}: {t}", .{ rest, err });
            defer r.gpa.free(s);
            try r.start.appendSlice(r.gpa, s);
        } else if (std.mem.eql(u8, word, "rows")) {
            r.rows = std.fmt.parseInt(usize, rest, 10) catch return r.bad("rows: not a number: {s}", .{rest});
            if (r.editor) |*e| e.view_rows = r.rows;
        } else if (std.mem.eql(u8, word, "fail-save")) {
            r.fail_next_save = true;
        } else if (std.mem.eql(u8, word, "vim")) {
            const s = try r.sharedState();
            s.vim_keys = std.mem.eql(u8, rest, "on");
            if (!s.vim_keys and !std.mem.eql(u8, rest, "off")) return r.bad("vim: on or off", .{});
            if (r.editor) |*e| try e.vimChanged();
        } else if (std.mem.eql(u8, word, "clipboard")) {
            const s = try r.string(rest);
            defer r.gpa.free(s);
            r.clipboard.clearRetainingCapacity();
            try r.clipboard.appendSlice(r.gpa, s);
        } else if (std.mem.eql(u8, word, "register")) {
            const s = try r.string(rest);
            defer r.gpa.free(s);
            const yanked = &(try r.sharedState()).yanked.text;
            yanked.clearRetainingCapacity();
            try yanked.appendSlice(r.gpa, s);
        } else if (std.mem.eql(u8, word, "click") or std.mem.eql(u8, word, "drag") or std.mem.eql(u8, word, "double-click") or std.mem.eql(u8, word, "triple-click")) {
            const e = try r.ed();
            const at = std.fmt.parseInt(usize, rest, 10) catch return r.bad("{s}: not a number: {s}", .{ word, rest });
            switch (word[1]) {
                'l' => e.click(at, false),
                'r' => if (word[0] == 'd') e.dragTo(at) else e.selectAt(at, .line),
                else => e.selectAt(at, .word),
            }
        } else if (std.mem.eql(u8, word, "input")) {
            try r.inputs(rest);
        } else if (std.mem.eql(u8, word, "expect")) {
            try r.expect(rest);
        } else return r.bad("unknown line: {s}", .{word});
    }

    fn ed(r: *Runner) Error!*Editor {
        if (r.editor == null) {
            const sh = try r.sharedState();
            const d = try r.gpa.create(Document);
            errdefer r.gpa.destroy(d);
            d.* = try .init(r.gpa, r.start.items);
            // From here on `r` frees it.
            r.doc = d;
            r.editor = .init(r.gpa, d, sh);
            r.editor.?.view_rows = r.rows;
        }
        return &r.editor.?;
    }

    fn sharedState(r: *Runner) Error!*Shared {
        if (r.shared == null) {
            const s = try r.gpa.create(Shared);
            s.* = .init(r.gpa);
            r.shared = s;
        }
        return r.shared.?;
    }

    fn string(r: *Runner, s: []const u8) Error![]u8 {
        if (s.len < 2 or s[0] != '"' or s[s.len - 1] != '"') return r.bad("expected a \"string\": {s}", .{s});
        return std.zig.string_literal.parseAlloc(r.gpa, s) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => r.bad("bad string literal: {s}", .{s}),
        };
    }

    fn inputs(r: *Runner, s: []const u8) StepError!void {
        const e = try r.ed();
        var at: usize = 0;
        while (true) {
            while (at < s.len and (s[at] == ' ' or s[at] == '\t')) at += 1;
            if (at >= s.len) break;
            if (s[at] == '"') {
                // To the closing quote, past escaped ones.
                var end = at + 1;
                while (end < s.len and s[end] != '"') : (end += 1) {
                    if (s[end] == '\\') end += 1;
                }
                if (end >= s.len) return r.bad("unclosed string", .{});
                const t = try r.string(s[at .. end + 1]);
                defer r.gpa.free(t);
                try r.typeText(e, t);
                at = end + 1;
            } else if (s[at] == '<') {
                const end = std.mem.findScalarPos(u8, s, at, '>') orelse return r.bad("unclosed <key>", .{});
                const k = keyNamed(s[at + 1 .. end]) orelse return r.bad("unknown key <{s}>", .{s[at + 1 .. end]});
                try r.send(e, .{ .key = k });
                at = end + 1;
            } else {
                var end = at;
                while (end < s.len and s[end] != ' ' and s[end] != '\t' and s[end] != '<' and s[end] != '"') end += 1;
                try r.typeText(e, s[at..end]);
                at = end;
            }
        }
    }

    fn typeText(r: *Runner, e: *Editor, t: []const u8) StepError!void {
        if (r.split == .as_written) return r.send(e, .{ .text = t });
        var at: usize = 0;
        while (at < t.len) {
            const n = @min(t.len - at, std.unicode.utf8ByteSequenceLength(t[at]) catch 1);
            try r.send(e, .{ .text = t[at..][0..n] });
            at += n;
        }
    }

    fn send(r: *Runner, e: *Editor, in: input.Input) StepError!void {
        var left = in;
        while (true) {
            const s = try e.step(left);
            try r.carryOut(e, s.effect);
            if (s.rest.len == 0) return;
            left = .{ .text = s.rest };
        }
    }

    fn carryOut(r: *Runner, e: *Editor, effect: Editor.Effect) StepError!void {
        switch (effect) {
            .none => {},
            .quit => r.quit = true,
            // The app's: nothing here has more than one file.
            .command => {},
            .copy => |t| {
                r.clipboard.clearRetainingCapacity();
                try r.clipboard.appendSlice(r.gpa, t);
            },
            .paste => |p| try e.pasted(r.clipboard.items, p),
            .save => |s| {
                if (s.to != null) return e.say(.err, "There is one file here", .{});
                if (r.fail_next_save) {
                    r.fail_next_save = false;
                    e.say(.err, "The disk is full", .{});
                    return;
                }
                e.doc.markSaved(e.doc.state);
                r.saves += 1;
                e.wrote("replay", false, e.doc.len() + @as(usize, if (e.doc.bom) 3 else 0));
                if (s.then_quit) r.quit = true;
            },
        }
    }

    fn expect(r: *Runner, s: []const u8) StepError!void {
        const e = try r.ed();
        const d = e.doc;
        const word_end = std.mem.findAny(u8, s, " \t") orelse s.len;
        const what = s[0..word_end];
        const want = std.mem.trim(u8, s[word_end..], " \t");
        if (std.mem.eql(u8, what, "text") or std.mem.eql(u8, what, "bytes")) {
            const w = try r.string(want);
            defer r.gpa.free(w);
            var got: std.ArrayList(u8) = .empty;
            defer got.deinit(r.gpa);
            if (what[0] == 'b' and d.bom) try got.appendSlice(r.gpa, "\xEF\xBB\xBF");
            for (d.bytes(.{ .start = 0, .end = d.len() })) |part| try got.appendSlice(r.gpa, part);
            if (!std.mem.eql(u8, w, got.items)) return r.mismatch("{s}: want \"{f}\", got \"{f}\"", .{ what, std.zig.fmtString(w), std.zig.fmtString(got.items) });
        } else if (std.mem.eql(u8, what, "bytes-file")) {
            const f = r.files orelse return r.bad("bytes-file needs files (run it with `zig build replay`)", .{});
            const w = f.read(f.ctx, r.gpa, want) catch |err| return r.bad("can't read {s}: {t}", .{ want, err });
            defer r.gpa.free(w);
            var got: std.ArrayList(u8) = .empty;
            defer got.deinit(r.gpa);
            if (d.bom) try got.appendSlice(r.gpa, "\xEF\xBB\xBF");
            for (d.bytes(.{ .start = 0, .end = d.len() })) |part| try got.appendSlice(r.gpa, part);
            if (!std.mem.eql(u8, w, got.items)) return r.mismatch("bytes differ from {s}: got \"{f}\"", .{ want, std.zig.fmtString(got.items) });
        } else if (std.mem.eql(u8, what, "line")) {
            const n_s, const t_s = std.mem.cutScalar(u8, want, ' ') orelse return r.bad("line: want N \"text\"", .{});
            const n = std.fmt.parseInt(usize, n_s, 10) catch return r.bad("line: bad number", .{});
            if (n == 0 or n > d.lineCount()) return r.mismatch("line {d}: the document has {d} lines", .{ n, d.lineCount() });
            const w = try r.string(std.mem.trim(u8, t_s, " \t"));
            defer r.gpa.free(w);
            const got = try d.copy(r.gpa, d.lineRange(n - 1));
            defer r.gpa.free(got);
            if (!std.mem.eql(u8, w, got)) return r.mismatch("line {d}: want \"{f}\", got \"{f}\"", .{ n, std.zig.fmtString(w), std.zig.fmtString(got) });
        } else if (std.mem.eql(u8, what, "cursor")) {
            const w = std.fmt.parseInt(usize, want, 10) catch return r.bad("cursor: not a number", .{});
            if (w != e.cursor) return r.mismatch("cursor: want {d}, got {d}", .{ w, e.cursor });
        } else if (std.mem.eql(u8, what, "pos")) {
            const l_s, const c_s = std.mem.cutScalar(u8, want, ':') orelse return r.bad("pos: want line:column", .{});
            const wl = std.fmt.parseInt(usize, l_s, 10) catch return r.bad("pos: bad line", .{});
            const wc = std.fmt.parseInt(usize, c_s, 10) catch return r.bad("pos: bad column", .{});
            const gl = d.lineOf(e.cursor) + 1;
            const gc = e.column() + 1;
            if (wl != gl or wc != gc) return r.mismatch("pos: want {d}:{d}, got {d}:{d}", .{ wl, wc, gl, gc });
        } else if (std.mem.eql(u8, what, "selection")) {
            // `none`, or the selected text.
            const got = if (e.selection()) |sel| try d.copy(r.gpa, sel) else null;
            defer if (got) |g| r.gpa.free(g);
            if (std.mem.eql(u8, want, "none")) {
                if (got) |g| return r.mismatch("selection: want none, got \"{f}\"", .{std.zig.fmtString(g)});
                return;
            }
            const w = try r.string(want);
            defer r.gpa.free(w);
            const g = got orelse return r.mismatch("selection: there is none", .{});
            if (!std.mem.eql(u8, w, g)) return r.mismatch("selection: want \"{f}\", got \"{f}\"", .{ std.zig.fmtString(w), std.zig.fmtString(g) });
        } else if (std.mem.eql(u8, what, "register") or std.mem.eql(u8, what, "clipboard")) {
            const w = try r.string(want);
            defer r.gpa.free(w);
            const g = if (what[0] == 'c') r.clipboard.items else e.shared.register(0).text.items;
            if (!std.mem.eql(u8, w, g)) return r.mismatch("{s}: want \"{f}\", got \"{f}\"", .{ what, std.zig.fmtString(w), std.zig.fmtString(g) });
        } else if (std.mem.eql(u8, what, "mode")) {
            const w = std.meta.stringToEnum(Editor.Mode, want) orelse return r.bad("mode: unknown {s}", .{want});
            if (w != e.mode) return r.mismatch("mode: want {t}, got {t}", .{ w, e.mode });
        } else if (std.mem.eql(u8, what, "dirty") or std.mem.eql(u8, what, "quit")) {
            const w = if (std.mem.eql(u8, want, "true")) true else if (std.mem.eql(u8, want, "false")) false else return r.bad("{s}: true or false", .{what});
            const got = if (what[0] == 'd') d.dirty() else r.quit;
            if (w != got) return r.mismatch("{s}: want {}, got {}", .{ what, w, got });
        } else if (std.mem.eql(u8, what, "message")) {
            const w = std.meta.stringToEnum(Editor.Message.Kind, want) orelse return r.bad("message: none, info or err", .{});
            if (w != e.message.kind) return r.mismatch("message: want {t}, got {t} \"{s}\"", .{ w, e.message.kind, e.message.text() });
        } else if (std.mem.eql(u8, what, "message-text")) {
            const w = try r.string(want);
            defer r.gpa.free(w);
            if (!std.mem.eql(u8, w, e.message.text())) return r.mismatch("message-text: want \"{s}\", got \"{s}\"", .{ w, e.message.text() });
        } else if (std.mem.eql(u8, what, "saves") or std.mem.eql(u8, what, "lines")) {
            const w = std.fmt.parseInt(usize, want, 10) catch return r.bad("{s}: not a number", .{what});
            const got = if (what[0] == 's') r.saves else d.lineCount();
            if (w != got) return r.mismatch("{s}: want {d}, got {d}", .{ what, w, got });
        } else return r.bad("unknown expect: {s}", .{what});
    }
};

/// `Esc`, `C-r` or `S-Left`, as scripts write keys between `<` and `>`.
pub fn keyNamed(name: []const u8) ?input.Input.Key {
    const names = .{
        .{ "Esc", .escape },         .{ "Enter", .enter }, .{ "BS", .backspace }, .{ "Del", .delete },
        .{ "Tab", .tab },            .{ "Left", .left },   .{ "Right", .right },  .{ "Up", .up },
        .{ "Down", .down },          .{ "Home", .home },   .{ "End", .end },      .{ "PageUp", .page_up },
        .{ "PageDown", .page_down },
    };
    // Also after S-, C- and A-, below.
    // Chords: C- (Ctrl), A- (Alt), S- (Shift), D- (Super), then one character.
    var mods: input.Mods = .{};
    var rest = name;
    while (rest.len > 2 and rest[1] == '-') : (rest = rest[2..]) switch (rest[0]) {
        'C' => mods.ctrl = true,
        'A' => mods.alt = true,
        'S' => mods.shift = true,
        'D' => mods.super = true,
        else => return null,
    };
    inline for (names) |n| if (std.mem.eql(u8, rest, n[0])) return .{ .named = n[1], .mods = mods };
    if (!mods.ctrl and !mods.alt and !mods.super) return null;
    const c = std.unicode.utf8Decode(rest) catch return null;
    return .{ .char = c, .mods = mods };
}

const testing = std.testing;

fn expectRun(script: []const u8, want: bool) !void {
    var buf: [2048]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    const got = try runBoth(testing.allocator, script, null, &w);
    if (got != want) {
        std.debug.print("replay output:\n{s}\n", .{w.buffered()});
        return error.TestUnexpectedResult;
    }
}

test "a replay that holds passes, and one that doesn't fails, both ways" {
    const good =
        \\start "ab\r\ncd\r\n"
        \\input j A <Esc>
        \\expect text "ab\r\ncd\r\n"
        \\input ix<Esc>
        \\expect text "ab\r\ncxd\r\n"
        \\expect pos 2:2
        \\expect dirty true
        \\input :w<Enter>
        \\expect saves 1
        \\expect dirty false
        \\expect message info
        \\expect message-text "\"replay\" 2L, 9B written"
    ;
    try expectRun(good, true);
    try expectRun("start \"a\"\nexpect text \"b\"", false);
    try expectRun("start \"a\"\nexpect cursor 1", false);
}

test "a replay that runs out of memory stops, and frees everything once" {
    const once = struct {
        fn run_(gpa: std.mem.Allocator) !void {
            var buf: [256]u8 = undefined;
            var w: std.Io.Writer = .fixed(&buf);
            _ = try run(gpa, "start \"a\"\nclick 0\nexpect text \"a\"", .as_written, null, &w);
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, once.run_, .{});
}

test "bad scripts are refused with the line that is wrong" {
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    const bads = [_][]const u8{
        "nonsense", "start a",   "input <Nope>", "input \"open",       "expect mode sideways", "expect what 1",
        "rows x",   "input <C-", "start-file x", "expect dirty maybe", "input x\nstart \"y\"",
    };
    for (bads) |s| {
        w.end = 0;
        try testing.expectError(error.BadScript, run(testing.allocator, s, .as_written, null, &w));
        try testing.expect(std.mem.startsWith(u8, w.buffered(), "line "));
    }
}

test "named keys and chords" {
    try testing.expectEqual(input.Input.Key{ .named = .page_down }, keyNamed("PageDown").?);
    try testing.expectEqual(input.Input.Key{ .char = 'r', .mods = .{ .ctrl = true } }, keyNamed("C-r").?);
    try testing.expectEqual(input.Input.Key{ .char = 's', .mods = .{ .ctrl = true, .shift = true } }, keyNamed("C-S-s").?);
    try testing.expectEqual(@as(?input.Input.Key, null), keyNamed("S-x"));
    try testing.expectEqual(@as(?input.Input.Key, null), keyNamed("Q-x"));
}
