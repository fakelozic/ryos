//! The editor: modes, the cursor, Vim commands and the `:` line, over one `Document`.
//! It never touches the disk or the window: `input` returns an `Effect` the app carries out.
//!
//! F1 keys (PLAN.md §5 has the full list for F2):
//!   Normal   h j k l, arrows, Home, End, Page Up/Down, i, a, x (and Delete), u, Ctrl+R,
//!            Ctrl+S, :
//!   Insert   typed text, Enter, Tab, Backspace, Delete, arrows, Home, End, Ctrl+S, Escape
//!   `:`      w, w!, q, q!, wq, wq!, x, x! (and their long names), with Vim's messages
//!
//! Normal-mode keys go through a small parser (`parse`) that turns the keys pressed so far into
//! a command, asks for more keys, or rejects them. F1's commands are all one key long; F2 adds
//! counts, operators and motions to the parser, and partial commands stay out of the document.
//!
//! Cursor rules, as Vim has them: the cursor sits on a grapheme boundary, never between CR and
//! LF. In Normal mode it sits on a character, never past a line's last one (unless the line is
//! empty). Up and down keep the column they started from (`want_col`); a left or right key that
//! can't move leaves it alone. An Insert session (from `i` or `a` to Escape) is one undo step.
//!
//! Known differences from Vim (checked against Neovim 0.13):
//!   - The column up and down keep counts characters (grapheme clusters), not screen columns: a
//!     tab is one, as the font is proportional. On "\tab" over "abcdef", `jlllk` lands on `b`
//!     where Neovim lands on `a`.
//!   - After an undo the cursor goes to where the change was, which can be a column further
//!     right than Vim puts it (`a<Enter>Z<Esc>u`).

const std = @import("std");
const Document = @import("Document.zig");
const input_mod = @import("input.zig");
const Input = input_mod.Input;
const Key = Input.Key;

const Editor = @This();

pub const Mode = enum { normal, insert, command };

/// What the app must do after an input. The editor has already done everything else.
pub const Effect = union(enum) {
    none,
    /// Write the document (`:w`, `:w!`, `:wq`, `:x`, Ctrl+S). `force` is `!`: write even when the
    /// disk changed or a safe replace isn't possible. `then_quit` for `:wq` and `:x`: quit only if
    /// the write succeeds.
    save: struct { force: bool = false, then_quit: bool = false },
    /// Close the window (`:q` on a clean document, `:q!`, `:x` on a clean one). A `:q` on a dirty
    /// document never gets here: the editor refuses it with a message, as Vim does.
    quit,
};

pub const Message = struct {
    pub const Kind = enum { none, info, err };
    kind: Kind = .none,
    buf: [200]u8 = undefined,
    len: u8 = 0,

    pub fn text(m: *const Message) []const u8 {
        return m.buf[0..m.len];
    }
};

/// A Normal-mode command, once its keys are all in.
pub const Command = enum {
    left,
    right,
    up,
    down,
    line_start,
    line_end,
    page_up,
    page_down,
    insert,
    append,
    delete_char,
    undo,
    redo,
    save,
    command_line,
    /// Escape: drops the keys pressed so far.
    cancel,
};

/// Keys pressed in Normal mode that don't make a command yet. Always empty in F1.
pub const Pending = struct {
    keys: [8]Key = undefined,
    len: u8 = 0,

    pub fn slice(p: *const Pending) []const Key {
        return p.keys[0..p.len];
    }
};

/// What the keys so far are.
pub const Parse = union(enum) {
    /// A whole command.
    command: Command,
    /// The start of one: wait for the next key.
    more,
    /// Not a command: drop them (Vim beeps).
    invalid,
};

gpa: std.mem.Allocator,
doc: *Document,
mode: Mode = .normal,
/// Byte offset of the cursor. In Normal mode it sits on a character, never past a line's last
/// one (unless the line is empty).
cursor: usize = 0,
/// The column (in graphemes) up and down try to keep; null: the cursor's own. `maxInt` after
/// End: the end of every line.
want_col: ?usize = null,
/// The `:` line being typed (without the `:`).
command: std.ArrayList(u8) = .empty,
/// What the status bar shows until the next input.
message: Message = .{},
/// Rows the view shows; Page Up/Down and Ctrl+D/U move by it. The app keeps it current.
view_rows: usize = 20,
/// Normal-mode keys waiting for the rest of a command.
pending: Pending = .{},

pub fn init(gpa: std.mem.Allocator, doc: *Document) Editor {
    return .{ .gpa = gpa, .doc = doc };
}

pub fn deinit(e: *Editor) void {
    e.command.deinit(e.gpa);
    e.* = undefined;
}

/// One key or piece of typed text. Text is read one character at a time in the mode each
/// character finds, so a fast `ihello` inserts "hello" and `:w` fills the `:` line.
pub fn input(e: *Editor, in: Input) !Effect {
    e.message.kind = .none;
    e.message.len = 0;
    switch (in) {
        .key => |k| return e.key(k),
        .text => |t| {
            var effect: Effect = .none;
            var at: usize = 0;
            while (at < t.len) {
                switch (e.mode) {
                    // Everything up to the next mode change goes in as one edit.
                    .insert => {
                        try e.typeText(t[at..]);
                        at = t.len;
                    },
                    .command => {
                        try e.command.appendSlice(e.gpa, t[at..]);
                        at = t.len;
                    },
                    .normal => {
                        const n = std.unicode.utf8ByteSequenceLength(t[at]) catch 1;
                        const end = @min(t.len, at + n);
                        const c = std.unicode.utf8Decode(t[at..end]) catch 0xfffd;
                        at = end;
                        const got = try e.key(.{ .char = c });
                        if (got != .none) effect = got;
                    },
                }
            }
            return effect;
        },
    }
}

/// Puts the cursor at `offset` (a click). It is moved onto a grapheme boundary, and in Normal
/// mode off a line's end.
pub fn place(e: *Editor, offset: usize) void {
    e.cursor = e.doc.floorBoundary(@min(offset, e.doc.len()));
    e.want_col = null;
    e.settle();
}

/// The app reports a save's outcome here, so the status bar can say it. Too long a message is
/// cut at a character's end.
pub fn say(e: *Editor, kind: Message.Kind, comptime fmt: []const u8, args: anytype) void {
    var w: std.Io.Writer = .fixed(&e.message.buf);
    w.print(fmt, args) catch {};
    var n = w.buffered().len;
    // Not in the middle of a character.
    if (n == e.message.buf.len) {
        var start = n;
        while (start > 0 and e.message.buf[start - 1] & 0xc0 == 0x80) start -= 1;
        if (start > 0) {
            const lead = e.message.buf[start - 1];
            const want = std.unicode.utf8ByteSequenceLength(lead) catch 1;
            if (want > n - (start - 1)) n = start - 1;
        }
    }
    e.message.len = @intCast(n);
    e.message.kind = kind;
}

/// Vim's line after a write: `"binsar.md" 23L, 602B written` (`[New]` for a new file).
pub fn wrote(e: *Editor, name: []const u8, new_file: bool, size: u64) void {
    const n = e.doc.len();
    const lines = if (n == 0) 0 else e.doc.lineCount() - @intFromBool(e.doc.byteAt(n - 1) == '\n');
    e.say(.info, "\"{s}\" {s}{d}L, {d}B written", .{ name, if (new_file) "[New] " else "", lines, size });
}

/// What the `:` line shows, after the `:`.
pub fn commandText(e: *const Editor) []const u8 {
    return e.command.items;
}

/// The column (in graphemes from the line's start) of the cursor. One pass over the line: each
/// step starts from the boundary the last one found (`Document.clusterEnd`).
pub fn column(e: *const Editor) usize {
    const r = e.doc.lineRange(e.doc.lineOf(e.cursor));
    var at = r.start;
    var n: usize = 0;
    while (at < e.cursor) : (n += 1) at = e.doc.clusterEnd(at);
    return n;
}

/// What `keys` (pressed in Normal mode, in order) are. F2 grows this into counts, operators
/// and motions; nothing reaches the document until it says `command`.
pub fn parse(keys: []const Key) Parse {
    std.debug.assert(keys.len > 0);
    if (keys.len > 1) return .invalid;
    const k = keys[0];
    if (k.named) |n| return switch (n) {
        .left => .{ .command = .left },
        .right => .{ .command = .right },
        .up => .{ .command = .up },
        .down => .{ .command = .down },
        .home => .{ .command = .line_start },
        .end => .{ .command = .line_end },
        .page_up => .{ .command = .page_up },
        .page_down => .{ .command = .page_down },
        .delete => .{ .command = .delete_char },
        .escape => .{ .command = .cancel },
        else => .invalid,
    };
    const m = k.mods;
    if (m.alt or m.super) return .invalid;
    if (m.ctrl) return switch (k.char) {
        'r' => .{ .command = .redo },
        's' => .{ .command = .save },
        else => .invalid,
    };
    return switch (k.char) {
        'h' => .{ .command = .left },
        'l' => .{ .command = .right },
        'j' => .{ .command = .down },
        'k' => .{ .command = .up },
        'i' => .{ .command = .insert },
        'a' => .{ .command = .append },
        'x' => .{ .command = .delete_char },
        'u' => .{ .command = .undo },
        ':' => .{ .command = .command_line },
        else => .invalid,
    };
}

fn key(e: *Editor, k: Key) !Effect {
    return switch (e.mode) {
        .normal => e.normalKey(k),
        .insert => e.insertKey(k),
        .command => e.commandKey(k),
    };
}

fn normalKey(e: *Editor, k: Key) !Effect {
    if (e.pending.len == e.pending.keys.len) e.pending.len = 0;
    e.pending.keys[e.pending.len] = k;
    e.pending.len += 1;
    switch (parse(e.pending.slice())) {
        .more => return .none,
        .invalid => {
            e.pending.len = 0;
            return .none;
        },
        .command => |c| {
            e.pending.len = 0;
            return e.run(c);
        },
    }
}

fn run(e: *Editor, c: Command) !Effect {
    switch (c) {
        .left => e.left(),
        .right => e.right(),
        .up => e.vertical(-1, false),
        .down => e.vertical(1, false),
        .page_up => e.vertical(-@as(isize, @intCast(@max(e.view_rows, 1))), true),
        .page_down => e.vertical(@intCast(@max(e.view_rows, 1)), true),
        .line_start => e.lineStart(),
        .line_end => e.lineEnd(),
        .insert => e.startInsert(),
        .append => {
            const r = e.line();
            if (e.cursor < r.end) e.cursor = e.doc.clusterEnd(e.cursor);
            e.startInsert();
        },
        .delete_char => {
            const r = e.line();
            if (e.cursor < r.end) {
                const to = @min(e.doc.clusterEnd(e.cursor), r.end);
                try e.doc.replace(.{ .start = e.cursor, .end = to }, "");
                e.cursor = e.doc.floorBoundary(e.cursor);
                e.settle();
            }
            e.want_col = null;
        },
        .undo => if (try e.doc.undo()) |at| e.place(at) else e.say(.info, "Already at oldest change", .{}),
        .redo => if (try e.doc.redo()) |at| e.place(at) else e.say(.info, "Already at newest change", .{}),
        .save => return .{ .save = .{} },
        .command_line => {
            e.mode = .command;
            e.command.clearRetainingCapacity();
        },
        .cancel => {},
    }
    return .none;
}

fn startInsert(e: *Editor) void {
    e.mode = .insert;
    e.doc.begin(e.cursor);
    e.want_col = null;
}

fn insertKey(e: *Editor, k: Key) !Effect {
    const n = k.named orelse {
        if (k.mods.ctrl and !k.mods.alt and !k.mods.super and k.char == 's') return .{ .save = .{} };
        return .none;
    };
    switch (n) {
        .escape => {
            try e.doc.commit();
            e.mode = .normal;
            if (e.cursor > e.line().start) e.cursor = e.doc.prevBoundary(e.cursor);
            e.want_col = null;
            e.settle();
        },
        .enter => try e.typeText(if (e.doc.line_ending == .crlf) "\r\n" else "\n"),
        .tab => try e.typeText("\t"),
        .backspace => if (e.cursor > 0) {
            const from = e.doc.prevBoundary(e.cursor);
            try e.doc.replace(.{ .start = from, .end = e.cursor }, "");
            e.cursor = e.doc.floorBoundary(from);
            e.want_col = null;
        },
        .delete => if (e.cursor < e.doc.len()) {
            const to = e.doc.clusterEnd(e.cursor);
            try e.doc.replace(.{ .start = e.cursor, .end = to }, "");
            e.cursor = e.doc.floorBoundary(e.cursor);
            e.want_col = null;
        },
        .left => e.left(),
        .right => e.right(),
        .up => e.vertical(-1, false),
        .down => e.vertical(1, false),
        .page_up => e.vertical(-@as(isize, @intCast(@max(e.view_rows, 1))), true),
        .page_down => e.vertical(@intCast(@max(e.view_rows, 1)), true),
        .home => e.lineStart(),
        .end => e.lineEnd(),
    }
    return .none;
}

/// Inserts typed text at the cursor and puts the cursor after it. Bytes that aren't UTF-8 go
/// in as U+FFFD, so the document stays valid.
fn typeText(e: *Editor, t: []const u8) !void {
    var fixed: std.ArrayList(u8) = .empty;
    defer fixed.deinit(e.gpa);
    const text = if (std.unicode.utf8ValidateSlice(t)) t else blk: {
        var at: usize = 0;
        while (at < t.len) {
            const n = std.unicode.utf8ByteSequenceLength(t[at]) catch 0;
            const whole = n > 0 and at + n <= t.len and
                if (std.unicode.utf8Decode(t[at..][0..n])) |_| true else |_| false;
            if (whole) {
                try fixed.appendSlice(e.gpa, t[at..][0..n]);
                at += n;
            } else {
                try fixed.appendSlice(e.gpa, "\u{fffd}");
                at += 1;
            }
        }
        break :blk fixed.items;
    };
    if (text.len == 0) return;
    try e.doc.replace(.{ .start = e.cursor, .end = e.cursor }, text);
    // Text that joins what follows (a mark before a mark) puts the cursor after the cluster.
    e.cursor = e.doc.ceilBoundary(e.cursor + text.len);
    e.want_col = null;
}

fn commandKey(e: *Editor, k: Key) !Effect {
    const n = k.named orelse return .none;
    switch (n) {
        .escape => e.mode = .normal,
        .backspace => if (e.command.items.len == 0) {
            e.mode = .normal;
        } else {
            // One character, not one byte.
            var i = e.command.items.len - 1;
            while (i > 0 and e.command.items[i] & 0xc0 == 0x80) i -= 1;
            e.command.shrinkRetainingCapacity(i);
        },
        .enter => {
            e.mode = .normal;
            return e.execute(e.command.items);
        },
        else => {},
    }
    return .none;
}

/// Runs a `:` command line (without the `:`).
fn execute(e: *Editor, typed: []const u8) Effect {
    const cmd = std.mem.trimStart(u8, std.mem.trim(u8, typed, " \t"), ": \t");
    if (cmd.len == 0) return .none;
    var name_end: usize = 0;
    while (name_end < cmd.len and std.ascii.isAlphabetic(cmd[name_end])) name_end += 1;
    const name = cmd[0..name_end];
    const bang = name_end < cmd.len and cmd[name_end] == '!';
    const rest = std.mem.trim(u8, cmd[name_end + @intFromBool(bang) ..], " \t");

    const Ex = enum { write, quit, wq, xit };
    const ex: Ex = if (abbrev(name, "w", "write"))
        .write
    else if (abbrev(name, "q", "quit"))
        .quit
    else if (std.mem.eql(u8, name, "wq"))
        .wq
    else if (abbrev(name, "x", "xit") or abbrev(name, "exi", "exit"))
        .xit
    else {
        e.say(.err, "E492: Not an editor command: {s}", .{cmd});
        return .none;
    };
    if (rest.len > 0) {
        if (ex == .quit) {
            e.say(.err, "E488: Trailing characters: {s}", .{rest});
        } else {
            e.say(.err, "Writing to another file isn't supported yet: {s}", .{rest});
        }
        return .none;
    }
    switch (ex) {
        .write => return .{ .save = .{ .force = bang } },
        .wq => return .{ .save = .{ .force = bang, .then_quit = true } },
        .xit => return if (e.doc.dirty()) .{ .save = .{ .force = bang, .then_quit = true } } else .quit,
        .quit => {
            if (bang or !e.doc.dirty()) return .quit;
            e.say(.err, "E37: No write since last change (add ! to override)", .{});
            return .none;
        },
    }
}

/// `name` is `full` or a shortening of it at least as long as `short` (`:wri` for `:write`).
fn abbrev(name: []const u8, short: []const u8, full: []const u8) bool {
    return name.len >= short.len and name.len <= full.len and std.mem.startsWith(u8, full, name);
}

fn line(e: *const Editor) Document.Range {
    return e.doc.lineRange(e.doc.lineOf(e.cursor));
}

/// Left and right forget the column up and down keep only when they move: an `h` at a line's
/// start or an `l` at its end does nothing at all (Vim; tests/replay/wantcol-*).
fn left(e: *Editor) void {
    if (e.cursor > e.line().start) {
        e.cursor = e.doc.prevBoundary(e.cursor);
        e.want_col = null;
    }
}

fn right(e: *Editor) void {
    const r = e.line();
    if (e.cursor < r.end) {
        const next = e.doc.clusterEnd(e.cursor);
        // In Normal mode not onto the line's end.
        if (e.mode != .normal or next < r.end) {
            e.cursor = next;
            e.want_col = null;
        }
    }
}

fn lineStart(e: *Editor) void {
    e.cursor = e.line().start;
    e.want_col = null;
}

fn lineEnd(e: *Editor) void {
    e.cursor = e.line().end;
    e.settle();
    e.want_col = std.math.maxInt(usize);
}

/// Up or down `by` lines, keeping the wanted column. Past the first or last line: a page key
/// stops there, j and k don't move at all (Vim).
fn vertical(e: *Editor, by: isize, clamp: bool) void {
    const here: isize = @intCast(e.doc.lineOf(e.cursor));
    const last: isize = @intCast(e.doc.lineCount() - 1);
    var target = here + by;
    if (target < 0 or target > last) {
        if (!clamp) return;
        target = std.math.clamp(target, 0, last);
    }
    const col = e.want_col orelse e.column();
    const r = e.doc.lineRange(@intCast(target));
    var at = r.start;
    var n: usize = 0;
    while (n < col and at < r.end) : (n += 1) at = e.doc.clusterEnd(at);
    e.cursor = at;
    e.settle();
    e.want_col = col;
}

/// In Normal mode, off the end of a non-empty line.
fn settle(e: *Editor) void {
    if (e.mode != .normal) return;
    const r = e.line();
    if (e.cursor >= r.end and r.end > r.start) e.cursor = e.doc.prevBoundary(r.end);
}

test "skeleton: type, leave Insert, refuse :q when dirty" {
    var d: Document = try .init(std.testing.allocator, "ab\ncd\n");
    defer d.deinit();
    var e: Editor = .init(std.testing.allocator, &d);
    defer e.deinit();
    _ = try e.input(.{ .text = "ji" });
    _ = try e.input(.{ .text = "X" });
    _ = try e.input(.named(.escape));
    try std.testing.expectEqualStrings("Xcd", d.slice(d.lineRange(1)));
    _ = try e.input(.{ .text = ":q" });
    try std.testing.expectEqual(Effect.none, try e.input(.named(.enter)));
    try std.testing.expectEqual(Message.Kind.err, e.message.kind);
}
