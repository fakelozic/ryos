//! `zig build vim-compare -- [SEED] [CASES]`: random keys from the supported set, in Folio's editor and
//! in a real `nvim`, compared on text, cursor, mode, selection and register. A difference is made as
//! short as it gets and printed. `-- TEXT KEYS` runs one case, and prints it either way.
//! `-- record FILE SEED CASES` writes what nvim did as a replay: tests/replay/nvim-*.replay are made so.
//!
//! What Folio keeps different on purpose (Editor.zig lists it) is set the same in tests/nvim/run.lua,
//! or not generated here. What is left is about one case in ten thousand, mostly the column that Up
//! and Down keep after an unusual row of commands.

const std = @import("std");
const Document = @import("Document.zig");
const Editor = @import("Editor.zig");
const Shared = @import("Shared.zig");
const replay = @import("replay.zig");
const Input = @import("input.zig").Input;

const Allocator = std.mem.Allocator;

/// `keys` is whole commands, each a list of keys.
const Case = struct { text: []const u8, keys: []const []const []const u8 };

const Result = struct {
    text: []const u8,
    row: usize,
    column: usize,
    mode: enum { n, v, V },
    register: []const u8,
    lines: bool,
    anchor_row: usize = 0,
    anchor_column: usize = 0,

    fn eql(a: Result, b: Result) bool {
        return std.mem.eql(u8, a.text, b.text) and a.row == b.row and a.column == b.column and a.mode == b.mode and
            std.mem.eql(u8, a.register, b.register) and (a.lines == b.lines or a.register.len == 0) and
            (a.mode == .n or (a.anchor_row == b.anchor_row and a.anchor_column == b.anchor_column));
    }

    pub fn format(r: Result, w: *std.Io.Writer) !void {
        try w.print("\"{f}\" {d}:{d} {t} register {s}\"{f}\"", .{
            std.zig.fmtString(r.text),     r.row, r.column, r.mode, if (r.lines) "lines " else "",
            std.zig.fmtString(r.register),
        });
        if (r.mode != .n) try w.print(" from {d}:{d}", .{ r.anchor_row, r.anchor_column });
    }
};

/// With `WHY` set: how often each line of `inFolio` said that there is nothing to compare.
var why: [2000]u32 = @splat(0);

fn skip(at: std.lang.SourceLocation) ?Result {
    why[at.line] += 1;
    return null;
}

/// The case in Folio's editor. `crlf`: the same text with CR LF line ends must come to the same.
/// Null: the keys went where the two differ on purpose, so there is nothing to compare.
fn inFolio(gpa: Allocator, arena: Allocator, c: Case, crlf: bool) !?Result {
    const start = if (crlf) try std.mem.replaceOwned(u8, arena, c.text, "\n", "\r\n") else c.text;
    var d: Document = try .init(gpa, start);
    defer d.deinit();
    var shared: Shared = .init(gpa);
    defer shared.deinit();
    var e: Editor = .init(gpa, &d, &shared);
    defer e.deinit();
    _ = try e.input(.{ .text = "ia" });
    _ = try e.input(.named(.escape));
    _ = try e.input(.{ .text = "u0" });
    try shared.yanked.text.appendSlice(gpa, "R-r");
    var empty_step = false;
    var odd_typing = false;
    for (c.keys) |command| {
        const version = d.version;
        const cursor = e.cursor;
        if (std.mem.findScalar(u8, "cCsSiIaAoO", command[0][0]) != null) odd_typing = false;
        const kept = shared.register(0).text.items.ptr;
        for (command, 0..) |k, nth| {
            // U takes back a whole line in Vim; Ctrl+U and Ctrl+D scroll, and a selection goes along.
            if (e.mode == .normal and e.pending.items.len == 0 and k[0] == 'U') return skip(@src());
            if (e.mode.selects() and (std.mem.eql(u8, k, "<C-u>") or std.mem.eql(u8, k, "<C-d>"))) return skip(@src());
            // Ctrl+R types a register, and these search for the selection.
            if (e.mode == .insert and std.mem.eql(u8, k, "<C-r>")) return skip(@src());
            if (e.mode.selects() and (k[0] == '*' or k[0] == '#')) return skip(@src());
            // In Vim a deletion of nothing is a step to undo.
            const in_time = e.pending.items.len > 0 and e.pending.items[e.pending.items.len - 1].char == 'g' and (k[0] == '-' or k[0] == '+');
            if (empty_step and (k[0] == 'u' or in_time or std.mem.eql(u8, k, "<C-r>"))) return skip(@src());
            // Visual I and A: here at the selection's ends.
            if (e.mode.selects() and std.mem.findScalar(u8, "IA", k[0]) != null and (e.pending.items.len == 0 or std.ascii.isDigit(@truncate(e.pending.items[e.pending.items.len - 1].char))) and (k[0] == 'I' or k[0] == 'A')) return skip(@src());
            // Neovim tells a text that was emptied from one that began empty.
            if (e.mode != .insert and d.len() == 0 and std.mem.findScalar(u8, "dcyvVpPDCSsxXYr", k[0]) != null) return skip(@src());
            // A character replaced by a line break: here it is one, there a CR.
            if (e.mode.selects() and std.mem.eql(u8, k, "<Enter>") and e.pending.items.len > 0) return skip(@src());
            // The column a line opened with o keeps for Up and Down.
            if (e.mode == .insert and (command[0][0] == 'o' or command[0][0] == 'O' or command[@min(1, command.len - 1)][0] == 'o' or command[@min(1, command.len - 1)][0] == 'O') and
                (std.mem.eql(u8, k, "<Up>") or std.mem.eql(u8, k, "<Down>"))) return skip(@src());
            const object_key = e.mode.selects() and e.pending.items.len > 0 and
                (e.pending.items[e.pending.items.len - 1].char == 'i' or e.pending.items[e.pending.items.len - 1].char == 'a');
            // Quotes with something selected already.
            if (object_key and e.anchor.? != e.cursor and std.mem.findScalar(u8, "\"'`", k[0]) != null) return skip(@src());
            if (std.mem.eql(u8, k, "<Del>") and e.pending.items.len > 0) return skip(@src());
            // A count and then an arrow: the cursor ends somewhere else in Neovim.
            if (e.mode == .insert and std.ascii.isDigit(command[0][0]) and isMove(k)) return skip(@src());
            // Escape after half a command only drops that.
            if (e.mode.selects() and e.pending.items.len > 0 and std.mem.eql(u8, k, "<Esc>")) return skip(@src());
            // `dv`: an operator told to take characters.
            if ((k[0] == 'v' or k[0] == 'V') and e.pending.items.len > 0 and e.mode == .normal) return skip(@src());
            // Repeating a command that took whole lines of a stretch of characters: Neovim forgets that.
            if (k[0] == '.' and e.mode == .normal) if (shared.repeat) |rep| {
                if (rep.selected != null and rep.command.what == .operate and rep.command.what.operate.target == .selected_lines) return skip(@src());
            };
            // Where Ctrl+W and Ctrl+U stop after the cursor moved.
            if (e.mode == .insert and k.len > 3 and (std.mem.eql(u8, k, "<C-w>") or std.mem.eql(u8, k, "<C-u>"))) for (command[0..nth]) |b| {
                if (isMove(b) or std.mem.eql(u8, b, "<C-w>") or std.mem.eql(u8, b, "<C-u>") or std.mem.eql(u8, b, "<Del>") or std.mem.eql(u8, b, "<BS>") or std.mem.eql(u8, b, "<Enter>") or std.ascii.isDigit(b[0])) return skip(@src());
            };
            // One blank left of an indent stays there.
            if (e.mode == .insert and std.mem.eql(u8, k, "<BS>") and e.auto_indent != null and e.column() == 2) return skip(@src());
            // Neovim's window keys.
            if (e.mode != .insert and std.mem.eql(u8, k, "<C-w>")) return skip(@src());
            // Nothing to put: Vim puts that.
            if ((k[0] == 'p' or k[0] == 'P') and e.mode != .insert and shared.register(0).text.items.len == 0) return skip(@src());
            // The columns after ip in Visual line mode.
            if (object_key and k[0] == 'p' and e.mode == .visual_line) return skip(@src());
            // Neovim looks for a block ahead of some selections and not of others.
            if (object_key and e.anchor.? != e.cursor and std.mem.findScalar(u8, "wWp", k[0]) == null) return skip(@src());
            const before = .{ e.cursor, e.anchor };
            if (k[0] == '.' and e.mode == .normal and shared.repeat != null and shared.repeat.?.selected != null) return skip(@src());
            // A repeat with moves in it, or with deleting.
            if (k[0] == '.' and e.mode == .normal and odd_typing) return skip(@src());
            if (e.mode == .insert and (isMove(k) or std.mem.eql(u8, k, "<Del>") or std.mem.eql(u8, k, "<C-w>") or std.mem.eql(u8, k, "<C-u>"))) odd_typing = true;
            _ = try e.input(try inputOf(k));
            // A change that couldn't be: Neovim runs what was typed for it as commands.
            if (e.mode == .normal and d.version == version and e.pending.items.len == 0) for (command) |b| {
                if (b.len == 1 and std.mem.findScalar(u8, "cCsS", b[0]) != null and !std.mem.eql(u8, k, "<Esc>")) return skip(@src());
                if (!std.ascii.isDigit(b[0])) break;
            };
            if (object_key and e.pending.items.len == 0 and e.cursor == before[0] and std.meta.eql(e.anchor, before[1])) return skip(@src());
        }
        // Joining the last line with a count moves Neovim's cursor.
        if (d.version == version and command[command.len - 1][0] == 'J') return skip(@src());
        // A repeat that can't be done: Vim runs what was typed as commands.
        if (d.version == version and command[command.len - 1][0] == '.') return skip(@src());
        if (d.version == version) {
            for (command) |k| if (std.mem.eql(u8, k, "<Del>") or std.mem.findScalar(u8, "XxdDrpPJ~uUcCsS", k[0]) != null) {
                empty_step = true;
            };
            // An object that isn't there takes Vim's cursor with it.
            if (e.cursor == cursor and command.len > 2 and shared.register(0).text.items.ptr == kept and std.mem.findScalar(u8, "dcyvV01234", command[0][0]) != null) for (command[1 .. command.len - 1], command[2..]) |k, next| {
                if ((k[0] == 'i' or k[0] == 'a') and std.mem.findScalar(u8, "wWp", next[0]) != null) return skip(@src());
            };
        }
    }
    if (e.pending.items.len > 0) return skip(@src());
    if (e.mode == .insert or e.mode == .command) _ = try e.input(.named(.escape));
    const text = try d.copy(arena, .{ .start = 0, .end = d.len() });
    const row = d.lineOf(e.cursor);
    const a = e.anchor orelse 0;
    const last = if (shared.last == .yanked) &shared.yanked else &shared.deleted;
    return .{
        .text = if (crlf) try std.mem.replaceOwned(u8, arena, text, "\r\n", "\n") else text,
        .row = row,
        .column = e.cursor - d.lineStart(row),
        .mode = switch (e.mode) {
            .visual => .v,
            .visual_line => .V,
            else => .n,
        },
        .register = try arena.dupe(u8, last.text.items),
        .lines = last.lines,
        .anchor_row = d.lineOf(a),
        .anchor_column = a - d.lineStart(d.lineOf(a)),
    };
}

fn isMove(k: []const u8) bool {
    inline for (.{ "<Left>", "<Right>", "<Up>", "<Down>", "<Home>", "<End>" }) |m| if (std.mem.eql(u8, k, m)) return true;
    return false;
}

fn inputOf(k: []const u8) !Input {
    if (std.mem.eql(u8, k, "<lt>")) return .{ .text = "<" };
    if (std.mem.eql(u8, k, "<Space>")) return .{ .text = " " };
    if (k.len > 2 and k[0] == '<' and k[k.len - 1] == '>') return .{ .key = replay.keyNamed(k[1 .. k.len - 1]) orelse return error.BadKey };
    return .{ .text = k };
}

const Runner = struct {
    gpa: Allocator,
    arena: Allocator,
    io: std.Io,
    script: []const u8,
    dir: []const u8,

    /// Every case, a few hundred in one nvim. Null where nvim itself never came back.
    fn inNvim(r: *Runner, cases: []const Case) ![]?Result {
        const results = try r.arena.alloc(?Result, cases.len);
        var at: usize = 0;
        while (at < cases.len) {
            const end = @min(cases.len, at + 500);
            try r.batch(cases[at..end], results[at..end]);
            at = end;
        }
        return results;
    }

    fn batch(r: *Runner, cases: []const Case, results: []?Result) !void {
        if (try r.once(cases, results)) return;
        if (cases.len == 1) {
            results[0] = null;
            return;
        }
        const half = cases.len / 2;
        try r.batch(cases[0..half], results[0..half]);
        try r.batch(cases[half..], results[half..]);
    }

    fn once(r: *Runner, cases: []const Case, results: []?Result) !bool {
        const in = try std.fs.path.join(r.arena, &.{ r.dir, "cases" });
        const out = try std.fs.path.join(r.arena, &.{ r.dir, "results" });
        var all: std.Io.Writer.Allocating = .init(r.gpa);
        defer all.deinit();
        for (cases) |c| {
            try all.writer.print("{x} ", .{c.text});
            for (c.keys) |command| for (command) |k| try all.writer.print("{x}", .{k});
            try all.writer.writeByte('\n');
        }
        try std.Io.Dir.cwd().writeFile(r.io, .{ .sub_path = in, .data = all.written() });
        const got = try std.process.run(r.gpa, r.io, .{
            .argv = &.{ "timeout", "-s", "KILL", "3", "nvim", "--clean", "--cmd", "let loaded_matchit=1", "-l", r.script, in, out },
        });
        defer r.gpa.free(got.stdout);
        defer r.gpa.free(got.stderr);
        if (got.term != .exited or got.term.exited != 0) return false;
        const data = try std.Io.Dir.cwd().readFileAlloc(r.io, out, r.arena, .unlimited);
        var lines = std.mem.splitScalar(u8, data, '\n');
        for (results) |*slot| {
            var f = std.mem.splitScalar(u8, lines.next() orelse return error.Nvim, ' ');
            var res: Result = undefined;
            res.text = try unhex(r.arena, f.next().?);
            res.row = try std.fmt.parseInt(usize, f.next().?, 10);
            res.column = try std.fmt.parseInt(usize, f.next().?, 10);
            const mode = f.next().?;
            res.mode = if (mode[0] == 'v') .v else if (mode[0] == 'V') .V else .n;
            res.register = try unhex(r.arena, f.next().?);
            res.lines = f.next().?[0] == 'V';
            res.anchor_row = try std.fmt.parseInt(usize, f.next().?, 10);
            res.anchor_column = try std.fmt.parseInt(usize, f.next().?, 10);
            slot.* = res;
        }
        return true;
    }

    fn record(r: *Runner, path: []const u8, seed: u64, count: usize) !void {
        var prng: std.Random.DefaultPrng = .init(seed);
        const cases = try r.arena.alloc(Case, count);
        for (cases) |*c| c.* = try generate(r.arena, prng.random());
        var all: std.Io.Writer.Allocating = .init(r.gpa);
        defer all.deinit();
        const w = &all.writer;
        try w.print("# What a real nvim did with random keys: zig build vim-compare -- record FILE {d} {d}\n", .{ seed, count });
        for (cases, try r.inNvim(cases)) |c, res| {
            const n = res orelse continue;
            const f = try inFolio(r.gpa, r.arena, c, false) orelse continue;
            if (!n.eql(f)) continue;
            // `u` and Ctrl+R find an undone step at first, as in the comparison.
            try w.print("\nnew\nstart \"{f}\"\ninput ia <Esc> u0\nregister \"R-r\"\ninput", .{std.zig.fmtString(c.text)});
            for (c.keys) |command| {
                try w.writeAll(" ");
                for (command) |k| {
                    const in = try inputOf(k);
                    if (in == .key) try w.writeAll(k) else try w.print("\"{f}\"", .{std.zig.fmtString(in.text)});
                }
            }
            var at = n.column;
            var lines = std.mem.splitScalar(u8, n.text, '\n');
            for (0..n.row) |_| at += lines.next().?.len + 1;
            try w.print("\ninput <Esc>\nexpect text \"{f}\"\n", .{std.zig.fmtString(n.text)});
            // Escape out of Visual may take the cursor off a line's end.
            if (n.mode == .n) try w.print("expect cursor {d}\n", .{at});
            try w.print("expect register \"{f}\"\n", .{std.zig.fmtString(n.register)});
        }
        try std.Io.Dir.cwd().writeFile(r.io, .{ .sub_path = path, .data = all.written() });
    }

    /// The shortest case that still differs, and both its results.
    fn shrink(r: *Runner, first: Case) !struct { Case, Result, Result } {
        var c = first;
        while (true) {
            var tries: std.ArrayList(Case) = .empty;
            for (0..c.keys.len) |i| {
                const keys = try std.mem.concat(r.arena, []const []const u8, &.{ c.keys[0..i], c.keys[i + 1 ..] });
                try tries.append(r.arena, .{ .text = c.text, .keys = keys });
            }
            var at: usize = 0;
            while (std.mem.findScalarPos(u8, c.text, at, '\n')) |i| : (at = i + 1) {
                try tries.append(r.arena, .{ .text = c.text[i + 1 ..], .keys = c.keys });
                try tries.append(r.arena, .{ .text = c.text[0..i], .keys = c.keys });
            }
            const got: []?Result = if (tries.items.len > 0) try r.inNvim(tries.items) else &.{};
            for (tries.items, got) |t, res| {
                const n = res orelse continue;
                const f = try inFolio(r.gpa, r.arena, t, false) orelse continue;
                if (!n.eql(f)) {
                    c = t;
                    break;
                }
            } else {
                const n = try r.inNvim(&.{c});
                return .{ c, n[0].?, (try inFolio(r.gpa, r.arena, c, false)).? };
            }
        }
    }
};

fn unhex(arena: Allocator, s: []const u8) ![]u8 {
    const body = s[0 .. s.len - 1];
    return std.fmt.hexToBytes(try arena.alloc(u8, body.len / 2), body);
}

fn printKeys(keys: []const []const []const u8) void {
    for (keys, 0..) |command, i| {
        if (i > 0) std.debug.print(" ", .{});
        for (command) |k| std.debug.print("{s}", .{k});
    }
}

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 3) return error.Usage;
    var r: Runner = .{ .gpa = init.gpa, .arena = arena, .io = init.io, .script = args[1], .dir = args[2] };
    try std.Io.Dir.cwd().createDirPath(init.io, r.dir);
    if (args.len == 7 and std.mem.eql(u8, args[3], "record")) {
        try r.record(args[4], try std.fmt.parseInt(u64, args[5], 10), try std.fmt.parseInt(usize, args[6], 10));
        return 0;
    }
    const seed = if (args.len > 3) std.fmt.parseInt(u64, args[3], 10) catch null else @as(?u64, 1);
    if (seed == null) {
        const c: Case = .{
            .text = try std.zig.string_literal.parseAlloc(arena, try std.fmt.allocPrint(arena, "\"{s}\"", .{args[3]})),
            .keys = &.{try splitKeys(arena, args[4])},
        };
        const n = (try r.inNvim(&.{c}))[0] orelse return error.NvimIsStuck;
        const f = try inFolio(init.gpa, arena, c, false) orelse {
            std.debug.print("These two differ here on purpose\n", .{});
            return 0;
        };
        std.debug.print("nvim   {f}\nfolio  {f}\n", .{ n, f });
        return @intFromBool(!n.eql(f));
    }
    const count = if (args.len > 4) try std.fmt.parseInt(usize, args[4], 10) else 20_000;
    var prng: std.Random.DefaultPrng = .init(seed.?);
    const cases = try arena.alloc(Case, count);
    for (cases) |*c| c.* = try generate(arena, prng.random());
    const want = try r.inNvim(cases);
    var bad: usize = 0;
    var keys: usize = 0;
    var skipped: usize = 0;
    for (cases, want) |c, res| {
        keys += c.keys.len;
        const n = res orelse {
            skipped += 1;
            continue;
        };
        const f = try inFolio(init.gpa, arena, c, false) orelse {
            skipped += 1;
            continue;
        };
        const g = (try inFolio(init.gpa, arena, c, true)).?;
        if (n.eql(f) and n.text.len == g.text.len and std.mem.eql(u8, n.text, g.text) and std.mem.eql(u8, n.register, g.register)) continue;
        // Alone it is the same: something of the case before stayed in that Neovim.
        const alone = (try r.inNvim(&.{c}))[0] orelse continue;
        if (n.eql(f) == false and alone.eql(f)) continue;
        bad += 1;
        if (bad > 12) continue;
        if (n.eql(f)) {
            std.debug.print("\nonly with CR LF: \"{f}\" keys ", .{std.zig.fmtString(c.text)});
            printKeys(c.keys);
            std.debug.print("\n  lf   {f}\n  crlf {f}\n", .{ f, g });
            continue;
        }
        const s, const sn, const sf = try r.shrink(c);
        std.debug.print("\n\"{f}\"  keys  ", .{std.zig.fmtString(s.text)});
        printKeys(s.keys);
        std.debug.print("\n  nvim   {f}\n  folio  {f}\n", .{ sn, sf });
    }
    std.debug.print("seed {d}: {d} cases, {d} commands, {d} not compared, {d} differ from nvim\n", .{ seed.?, count, keys, skipped, bad });
    if (init.environ_map.get("WHY") != null) for (why, 0..) |n, l| if (n > 0) std.debug.print("  line {d}: {d}\n", .{ l, n });
    return @intFromBool(bad > 0);
}

fn splitKeys(arena: Allocator, s: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const end = if (s[i] == '<') std.mem.findScalarPos(u8, s, i, '>').? + 1 else i + (std.unicode.utf8ByteSequenceLength(s[i]) catch 1);
        try out.append(arena, s[i..end]);
        i = end;
    }
    return out.items;
}

// ── Making cases ──

const words = [_][]const u8{ "one", "two", "ab", "a", "x1", "foo_bar", "(b c)", "\"q r\"", "'s'", "[k]", "{m}", ".", ",", "--", "a.b", "<t>", "`c`", ")", "(", "The", "é", "don't" };

fn generate(arena: Allocator, r: std.Random) !Case {
    var text: std.ArrayList(u8) = .empty;
    const lines = r.intRangeAtMost(usize, 1, 7);
    for (0..lines) |i| {
        if (i > 0) try text.append(arena, '\n');
        if (r.uintLessThan(u8, 5) == 0) {
            if (r.uintLessThan(u8, 3) == 0) try text.appendSlice(arena, "  ");
            continue;
        }
        if (r.uintLessThan(u8, 4) == 0) try text.appendSlice(arena, ([_][]const u8{ " ", "  ", "    " })[r.uintLessThan(usize, 3)]);
        const n = r.intRangeAtMost(usize, 1, 5);
        for (0..n) |k| {
            if (k > 0) try text.appendSlice(arena, ([_][]const u8{ " ", " ", " ", "", "  " })[r.uintLessThan(usize, 5)]);
            try text.appendSlice(arena, words[r.uintLessThan(usize, words.len)]);
        }
        if (r.uintLessThan(u8, 6) == 0) try text.append(arena, ' ');
    }
    const commands = try arena.alloc([]const []const u8, r.intRangeAtMost(usize, 1, 9));
    for (commands) |*c| {
        var keys: std.ArrayList([]const u8) = .empty;
        var g: Generator = .{ .arena = arena, .r = r, .keys = &keys };
        try g.command();
        c.* = keys.items;
    }
    return .{ .text = text.items, .keys = commands };
}

const Generator = struct {
    arena: Allocator,
    r: std.Random,
    keys: *std.ArrayList([]const u8),

    fn add(g: *Generator, k: []const u8) !void {
        try g.keys.append(g.arena, k);
    }

    fn of(g: *Generator, comptime all: []const []const u8) ![]const u8 {
        return all[g.r.uintLessThan(usize, all.len)];
    }

    fn chance(g: *Generator, one_in: u8) bool {
        return g.r.uintLessThan(u8, one_in) == 0;
    }

    fn count(g: *Generator) !void {
        if (!g.chance(4)) return;
        try g.add(try g.of(&.{ "2", "3", "4", "2", "1" }));
        if (g.chance(20)) try g.add("0");
    }

    fn motionKeys(g: *Generator) !void {
        switch (g.r.uintLessThan(u8, 14)) {
            0...6 => try g.add(try g.of(&.{ "h", "j", "k", "l", "w", "b", "e", "W", "B", "E", "0", "^", "$", "w", "b", "e", "j", "k", "l" })),
            7 => {
                try g.add("g");
                try g.add(try g.of(&.{ "g", "e", "E" }));
            },
            8 => {
                try g.add(try g.of(&.{ "f", "F", "t", "T" }));
                try g.add(try g.of(&.{ "a", "o", "e", "<Space>", ".", "b", "é" }));
            },
            9 => try g.add(try g.of(&.{ ";", "," })),
            10 => try g.add(try g.of(&.{ "{", "}", "%" })),
            11 => try g.add(try g.of(&.{ "G", "+", "-", "_", "<Enter>", "<Space>", "<BS>" })),
            12 => try g.add(try g.of(&.{ "n", "N", "*", "#" })),
            else => try g.add(try g.of(&.{ "<Left>", "<Right>", "<Up>", "<Down>", "<Home>", "<End>" })),
        }
    }

    fn objectKeys(g: *Generator) !void {
        try g.add(try g.of(&.{ "i", "a" }));
        try g.add(try g.of(&.{ "w", "W", "\"", "'", "`", "(", ")", "b", "[", "]", "{", "B", "<lt>", ">", "p", "w", "p" }));
    }

    fn typing(g: *Generator) !void {
        const n = g.r.uintAtMost(usize, 4);
        for (0..n) |_| try g.add(try g.of(&.{ "x", "y", "Z", "<Space>", "<Enter>", "<BS>", "<Del>", "é", "é", ".", "<C-w>", "<C-u>", "<Left>", "<Right>", "<Up>", "<Down>", "<Home>", "<End>", "w", "2" }));
        try g.add("<Esc>");
    }

    fn command(g: *Generator) !void {
        switch (g.r.uintLessThan(u8, 24)) {
            0...6 => {
                try g.count();
                try g.motionKeys();
            },
            7...11 => {
                try g.count();
                const op = try g.of(&.{ "d", "c", "y", "d" });
                try g.add(op);
                if (g.chance(3)) try g.count();
                switch (g.r.uintLessThan(u8, 6)) {
                    0 => try g.add(op),
                    1, 2 => try g.objectKeys(),
                    else => try g.motionKeys(),
                }
                if (op[0] == 'c') try g.typing();
            },
            12, 13 => {
                // Not before Delete: in Vim that takes a digit of the count away.
                if (g.chance(8)) return g.add("<Del>");
                try g.count();
                try g.add(try g.of(&.{ "x", "X", "D", "Y", "J", "~", "x" }));
            },
            14 => {
                try g.count();
                try g.add(try g.of(&.{ "s", "S", "C" }));
                try g.typing();
            },
            15, 16 => {
                try g.count();
                try g.add(try g.of(&.{ "i", "a", "I", "A", "o", "O" }));
                try g.typing();
            },
            17, 18 => {
                try g.count();
                try g.add(try g.of(&.{ "p", "P" }));
            },
            19 => {
                try g.count();
                if (g.chance(3)) {
                    try g.add("g");
                    try g.add(try g.of(&.{ "-", "+", "-" }));
                } else try g.add(try g.of(&.{ ".", "u", "<C-r>", ".", "u" }));
            },
            20 => {
                try g.count();
                try g.add("r");
                try g.add(try g.of(&.{ "Q", "é", "<Space>", "<Enter>" }));
            },
            21 => {
                try g.add(try g.of(&.{ "/", "?" }));
                for (try g.of(&.{ "a", "one", "two", "o", "T", "nope" })) |c| try g.add(try g.arena.dupe(u8, &.{c}));
                try g.add("<Enter>");
            },
            else => {
                try g.add(try g.of(&.{ "v", "V" }));
                const n = g.r.uintAtMost(usize, 3);
                for (0..n) |_| {
                    if (g.chance(4)) try g.objectKeys() else {
                        try g.count();
                        try g.motionKeys();
                    }
                }
                switch (g.r.uintLessThan(u8, 12)) {
                    0, 1 => try g.add("d"),
                    2 => try g.add("y"),
                    3 => {
                        try g.add("c");
                        try g.typing();
                    },
                    4 => try g.add(try g.of(&.{ "p", "P" })),
                    5 => {
                        try g.add("r");
                        try g.add("Q");
                    },
                    6 => try g.add(try g.of(&.{ "J", "~", "u", "U", "D", "Y", "X", "O" })),
                    7 => try g.add("o"),
                    8 => try g.add(try g.of(&.{ "v", "V" })),
                    9 => {
                        try g.add("<Esc>");
                        if (g.chance(2)) {
                            try g.add("g");
                            try g.add("v");
                        }
                    },
                    else => {},
                }
            },
        }
    }
};
