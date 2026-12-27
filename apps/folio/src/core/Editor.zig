//! The editor: modes, the cursor, the selection, Vim commands and the `:` line, over one `Document`.
//! It never touches the disk, the clipboard or the window: `input` returns an `Effect` the app
//! carries out.
//!
//! Keys (vim.zig reads them, this file does them):
//!   Normal   motions h j k l w b e ge W B E gE 0 ^ $ gg G f F t T ; , % { } + - _ gj gk n N * #
//!            d c y with a motion, an object (iw aw iW aW, quotes, brackets, ip ap) or doubled;
//!            x X s S D C Y r J ~ p P . u Ctrl+R, counts, the registers "" "0 "_ "+ "*
//!            i I a A o O v V gv / ? : zt zz zb Ctrl+D Ctrl+U Ctrl+F, Page Up/Down
//!   Visual   the motions, d x c s y p P r J ~ o, objects, v V, Escape
//!   Insert   text, Enter, Tab, Backspace, Delete, arrows, Home, End, Ctrl+W, Ctrl+U
//!   Always   Ctrl+C X V A S Z, Shift and Ctrl with the arrows, as other programs have them
//! With the Vim keys off (`Shared.vim_keys`) it is always in Insert, with the usual selection.
//!
//! Cursor rules, as Vim has them: the cursor sits on a grapheme boundary, never between CR and
//! LF. In Normal mode it sits on a character, never past a line's last one (unless the line is
//! empty). Up and down keep the column they started from (`want_col`); a left or right key that
//! can't move leaves it alone.
//!
//! Undo: an operator, a paste or an Insert session is one step. Moving the cursor in Insert starts
//! a new one (Vim). With the Vim keys off a step is about a word (VS Code).
//!
//! Kept differences from Neovim (`zig build vim-compare` checks the rest against it):
//!   - A text that ends with a line break shows the empty line after it, and the cursor can go there
//!     (VS Code, Kate and the approved design). Vim hides that line.
//!   - The column up and down keep counts characters, not screen columns: a tab is one, as the font
//!     is proportional.
//!   - One character is what is seen as one (a letter with its accents, a flag): x, r and l take it whole.
//!   - `/` looks for plain text, not a pattern, in any case unless it holds a capital.
//!   - `%` and bracket objects count every bracket, also those in quotes or after a backslash.
//!   - A new line gets the blanks of the line before exactly as they are ('copyindent').
//!   - `c` and `d` keep one register between them, `y` another; there are no others but `"_`, and
//!     `"+` and `"*`, which are both the clipboard.
//!   - Ctrl+V pastes and Ctrl+A selects everything. There is no block selection.
//!   - Delete after a count is x that many times; in Vim it takes a digit of the count away.
//!   - `.` after a Visual command takes as much as that did, whatever the count before it.
//!   - Ctrl+W and Ctrl+U stop once where typing began; after moving in Insert that can be elsewhere.
//!   - An object that isn't there leaves the cursor where it is.
//!   - Visual I and A insert before and after what is selected.
//!   - A command that deleted nothing is no step to undo.
//!   - What a count or `.` repeats after moving or deleting backwards in Insert, and what Ctrl+W and
//!     Ctrl+U take after another of them, can differ (compare_main.zig names each).

const std = @import("std");
const Document = @import("Document.zig");
const Shared = @import("Shared.zig");
const input_mod = @import("input.zig");
const vim = @import("vim.zig");
const motion = @import("motion.zig");
const object = @import("object.zig");
const search = @import("search.zig");
const disk = @import("disk.zig");
const Input = input_mod.Input;
const Key = Input.Key;
const Range = Document.Range;

const Editor = @This();

pub const Mode = enum {
    normal,
    insert,
    /// Typing after `:`, `/` or `?` (`prompt`).
    command,
    visual,
    visual_line,

    pub fn selects(m: Mode) bool {
        return m == .visual or m == .visual_line;
    }
};

/// What the app must do after an input. The editor has already done everything else.
pub const Effect = union(enum) {
    none,
    /// Write the document (`:w`, `:w!`, `:wq`, `:x`, Ctrl+S). `force` is `!`: write even when the
    /// disk changed or a safe replace isn't possible. `then_quit` for `:wq` and `:x`: quit only if
    /// the write succeeds.
    /// `to`: the file named (`:w other.md`).
    save: struct { force: bool = false, then_quit: bool = false, to: ?[]const u8 = null },
    /// Close the file (`:q` on a clean document, `:q!`, `:x` on a clean one). A `:q` on a dirty
    /// document never gets here: the editor refuses it with a message, as Vim does.
    quit,
    /// One of the app's own commands. Its argument is valid until the next input.
    command: Command,
    /// Put this text in the clipboard. Valid until the next input.
    copy: []const u8,
    /// Read the clipboard and give its text to `pasted` with this.
    paste: Paste,
};

/// A `:` command that isn't about this document alone.
pub const Command = struct {
    name: Name,
    /// Given with a `!`.
    force: bool = false,
    argument: []const u8 = "",

    pub const Name = enum {
        write_all,
        quit_all,
        write_quit_all,
        edit,
        new,
        next,
        previous,
        rename,
        trash,
        @"export",
        font,
        theme,
        zen,
        explore,
        files,
        tag,
        help,
        set,
    };
};

pub const Paste = struct {
    how: enum { here, before, after },
    count: u32 = 1,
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

pub const Prompt = enum { ex, forward, back };

/// How the app moves by the rows it shows, for `gj`, `gk` and, with the Vim keys off, the arrows,
/// Home and End. Without it a row is a line.
pub const Rows = struct {
    ctx: *anyopaque,
    /// `by` rows from `at`, near `x` (null: `at`'s own, which it then sets). Stops at the ends.
    move: *const fn (ctx: *anyopaque, at: usize, by: isize, x: *?f32) usize,
    /// The first or last place of `at`'s row.
    edge: *const fn (ctx: *anyopaque, at: usize, end: bool) usize,
};

/// Where the app should put the cursor's row (`zt`, `zz`, `zb`). The app clears it.
pub const PlaceRow = vim.PlaceRow;

/// A line and a byte in it: edits elsewhere in the line above don't move it.
const Spot = struct { line: usize, byte: usize };

/// What one undo step does with the Vim keys off.
const Edits = enum { text, back, forward };

/// Longer texts couldn't be opened again.
pub const max_text = disk.max_bytes;

gpa: std.mem.Allocator,
doc: *Document,
shared: *Shared,
mode: Mode = .normal,
/// Byte offset of the cursor.
cursor: usize = 0,
/// The other end of the selection, in the Visual modes and in Insert. In Insert the text between it
/// and the cursor is selected; in Visual the character at the later end is too.
anchor: ?usize = null,
/// The column (in graphemes) up and down try to keep; null: the cursor's own. `maxInt` after
/// End: the end of every line.
want_col: ?usize = null,
/// The same for `Rows.move`.
want_x: ?f32 = null,
/// What the `:` line is for.
prompt: Prompt = .ex,
/// The `:` line being typed (without the `:`).
command: std.ArrayList(u8) = .empty,
/// What the search being typed finds so far: the app shows it.
preview: ?Range = null,
/// What the status bar shows until the next input.
message: Message = .{},
/// Rows the view shows; Page Up/Down and Ctrl+D/U move by it. The app keeps it current.
view_rows: usize = 20,
rows: ?Rows = null,
place_row: ?PlaceRow = null,
/// Keys waiting for the rest of a command.
pending: std.ArrayList(Key) = .empty,

/// What `input` returns once the command is done.
effect: Effect = .none,
/// The operator a `/` line is for.
search_op: ?struct { op: vim.Op, count: u32, register: u8 } = null,
search_count: u32 = 1,
/// The mode the `/` line goes back to.
before_prompt: Mode = .normal,
/// Where the cursor was when Visual began.
visual_from: usize = 0,
/// The last Visual selection, for `gv`.
last_visual: ?struct { mode: Mode, anchor: Spot, cursor: Spot } = null,
/// The command that began this Insert session, for `.`; null while it is being repeated.
insert_command: ?Shared.Repeat = null,
insert_count: u32 = 1,
/// Where the session began: Ctrl+W stops there once.
insert_start: Spot = .{ .line = 0, .byte = 0 },
/// Something was typed since Insert began.
typed_some: bool = false,
/// The cursor moved in Insert: the next edit is a new undo step and a new thing to repeat.
moved: bool = false,
/// Blanks a new line got by itself, up to here. They go again if nothing is typed after them.
auto_indent: ?usize = null,
/// Something happened in Insert that `.` can't do again (a click, a paste).
lost: bool = false,
replaying: bool = false,
/// The last undo step made with the Vim keys off, which the next key may go on with.
joinable: ?struct { version: u64, cursor: usize, kind: Edits } = null,

pub fn init(gpa: std.mem.Allocator, doc: *Document, shared: *Shared) Editor {
    return .{ .gpa = gpa, .doc = doc, .shared = shared, .mode = if (shared.vim_keys) .normal else .insert };
}

pub fn deinit(e: *Editor) void {
    e.command.deinit(e.gpa);
    e.pending.deinit(e.gpa);
    e.* = undefined;
}

/// Escape would do nothing here: there is nothing to cancel, end or let go of.
pub fn idle(e: *const Editor) bool {
    return switch (e.mode) {
        .normal => e.pending.items.len == 0,
        .insert => !e.shared.vim_keys and e.anchor == null and !e.shared.marked,
        .visual, .visual_line, .command => false,
    };
}

/// One key or piece of typed text. Text is read one character at a time in the mode each
/// character finds, so a fast `ihello` inserts "hello" and `:w` fills the `:` line. A text that has
/// more than one effect returns the last: use `step` to carry each out before the next.
pub fn input(e: *Editor, in: Input) !Effect {
    var effect: Effect = .none;
    var left = in;
    while (true) {
        const s = try e.step(left);
        if (s.effect != .none) effect = s.effect;
        if (s.rest.len == 0) return effect;
        left = .{ .text = s.rest };
    }
}

pub const Step = struct { effect: Effect, rest: []const u8 };

/// As much of `in` as goes before an effect. `rest`: the text still to give it.
pub fn step(e: *Editor, in: Input) !Step {
    e.message.kind = .none;
    e.message.len = 0;
    e.effect = .none;
    switch (in) {
        .key => |k| {
            try e.key(k);
            return .{ .effect = e.effect, .rest = "" };
        },
        .text => |t| {
            var at: usize = 0;
            while (at < t.len and e.effect == .none) switch (e.mode) {
                // Everything up to the next mode change goes in as one edit.
                .insert => {
                    try e.typed(t[at..]);
                    at = t.len;
                },
                .command => {
                    try e.command.appendSlice(e.gpa, t[at..]);
                    at = t.len;
                    e.lookAhead();
                },
                .normal, .visual, .visual_line => {
                    const n = std.unicode.utf8ByteSequenceLength(t[at]) catch 1;
                    const end = @min(t.len, at + n);
                    const c = std.unicode.utf8Decode(t[at..end]) catch 0xfffd;
                    at = end;
                    try e.key(.{ .char = c });
                },
            };
            return .{ .effect = e.effect, .rest = t[at..] };
        },
    }
}

/// Puts `file` (a whole file, as from the disk) in place of the text, as one step to undo: a file that
/// changed, or a recovery copy. Only what differs is replaced, so the cursor stays with its text.
/// On error nothing changed.
pub fn takeFile(e: *Editor, file: []const u8) !void {
    const d = e.doc;
    e.pending.clearRetainingCapacity();
    if (e.mode == .command) e.closePrompt();
    if (e.mode.selects()) e.endVisual();
    e.anchor = null;
    e.breakInsert();
    defer {
        e.forget();
        e.settle();
        e.keepWhole();
    }
    const bom = std.mem.startsWith(u8, file, "\xEF\xBB\xBF");
    const new = if (bom) file[3..] else file;
    const n = @min(d.len(), new.len);
    var same: usize = 0;
    while (same < n and d.byteAt(same) == new[same]) same += 1;
    var tail: usize = 0;
    while (tail < n - same and d.byteAt(d.len() - 1 - tail) == new[new.len - 1 - tail]) tail += 1;
    const from = d.len() - tail;
    const at = e.spot(e.cursor);
    d.begin(e.cursor);
    {
        defer d.commit() catch unreachable;
        try d.replace(.{ .start = same, .end = from }, new[same .. new.len - tail]);
        d.setBom(bom);
    }
    if (e.cursor >= from) {
        e.cursor = e.cursor - from + (new.len - tail);
    } else if (e.cursor > same) e.cursor = e.atSpot(at);
}

/// Turns the Vim keys on or off for this document (after `Shared.vim_keys` changed).
pub fn vimChanged(e: *Editor) !void {
    e.pending.clearRetainingCapacity();
    if (e.mode == .command) e.closePrompt();
    if (e.shared.vim_keys) {
        e.anchor = null;
        e.joinable = null;
        e.mode = .normal;
        e.settle();
    } else {
        if (e.mode == .insert) try e.finishInsert();
        e.anchor = null;
        e.mode = .insert;
    }
    e.forget();
}

// ── The mouse ──

/// Puts the cursor at `offset` (a click). It is moved onto a grapheme boundary, and in Normal
/// mode off a line's end. Ends a selection and closes the `:` line. `extend`: Shift was held, so select up to there.
pub fn place(e: *Editor, offset: usize) void {
    e.click(offset, false);
}

pub fn click(e: *Editor, offset: usize, extend: bool) void {
    e.pending.clearRetainingCapacity();
    if (extend) return e.dragTo(offset);
    if (e.mode == .command) e.closePrompt();
    if (e.mode.selects()) e.endVisual();
    e.anchor = null;
    e.cursor = e.leaveFor(offset);
    e.forget();
    e.settle();
}

/// Ends the undo step typing was in, as the mouse takes the cursor away. An indent that goes with it
/// moves `offset`: returns where that is now, on a boundary.
fn leaveFor(e: *Editor, offset: usize) usize {
    const before = e.doc.len();
    e.breakInsert();
    const gone = before - e.doc.len();
    const to = if (offset > e.cursor) @max(e.cursor, offset -| gone) else offset;
    return e.doc.floorBoundary(@min(to, e.doc.len()));
}

/// Selects from where the press was to `offset`.
pub fn dragTo(e: *Editor, offset: usize) void {
    if (e.mode == .command) e.closePrompt();
    var to = e.doc.floorBoundary(@min(offset, e.doc.len()));
    if (e.anchor == null) {
        if (to == e.cursor) return;
        to = e.leaveFor(offset);
        if (to == e.cursor) return;
        e.anchor = e.cursor;
        e.visual_from = e.cursor;
        if (e.mode == .normal) e.mode = .visual;
    }
    e.cursor = to;
    e.dropEmpty();
    e.forget();
}

/// In Insert a selection of nothing is none: an edit wouldn't know to end it.
fn dropEmpty(e: *Editor) void {
    if (e.mode == .insert and e.anchor == e.cursor) e.anchor = null;
}

/// What a double and a triple click select, and a drag after them.
pub const Unit = enum { word, line };

/// Selects the word at `offset` (a double click) or its line (a triple one).
pub fn selectAt(e: *Editor, offset: usize, what: Unit) void {
    const in_prompt = e.mode == .command;
    const before = e.doc.len();
    e.click(offset, false);
    // Where the press was, also past a line's end (Normal mode takes the cursor off that).
    const at = if (in_prompt or before != e.doc.len()) e.cursor else e.doc.floorBoundary(@min(offset, before));
    e.visual_from = e.cursor;
    const u = e.unitAt(at, what);
    if (what == .line) {
        e.anchor = u.start;
        if (e.mode == .normal) e.mode = .visual_line else e.cursor = u.end;
        e.dropEmpty();
        return;
    }
    if (u.start == u.end) return;
    e.anchor = u.start;
    if (e.mode == .normal) {
        e.mode = .visual;
        e.cursor = e.doc.prevBoundary(u.end);
    } else e.cursor = u.end;
}

/// The word at `at`, or its line with the break. The word is the run of one kind of characters there; at a line's
/// end, the one before. An empty line has none.
fn unitAt(e: *const Editor, at: usize, what: Unit) Range {
    const l = e.doc.lineOf(at);
    const r = e.doc.lineRange(l);
    if (what == .line) return .{ .start = r.start, .end = if (l + 1 < e.doc.lineCount()) e.doc.lineStart(l + 1) else r.end };
    var from = at;
    if (from == r.end and from > r.start) from = e.doc.prevBoundary(from);
    const none: Range = .{ .start = at, .end = at };
    if (from == r.end) return none;
    const f = object.find(e.doc, from, .{ .kind = .{ .word = .{ .big = false } }, .around = false }, 1, false) orelse return none;
    return .{ .start = f.start, .end = @min(e.doc.clusterEnd(f.end), r.end) };
}

/// Selects from `first`, the word or line a double or triple click selected, to the one at `offset`, both whole.
/// `first` stays selected on either side.
pub fn dragUnits(e: *Editor, first: Range, offset: usize, what: Unit) void {
    if (e.mode == .command) e.closePrompt();
    const at = e.doc.floorBoundary(@min(offset, e.doc.len()));
    const u = e.unitAt(at, what);
    const back = u.start < first.start;
    const lo = @min(u.start, first.start);
    const hi = @max(u.end, first.end);
    if (e.mode == .normal) {
        e.mode = if (what == .line) .visual_line else .visual;
        e.visual_from = lo;
    }
    defer e.forget();
    if (e.mode == .visual_line) {
        // Lines are whole wherever the cursor is in them.
        e.anchor = first.start;
        e.cursor = at;
        return;
    }
    // In Visual the last character is selected too, so the far end is on it.
    const last = if (e.mode == .insert or hi == lo) hi else e.doc.prevBoundary(hi);
    e.anchor = if (back) last else lo;
    e.cursor = if (back) lo else last;
    e.dropEmpty();
}

/// The selected bytes. In Visual the last character is in it, and a line break the cursor is on.
pub fn selection(e: *const Editor) ?Range {
    const mode = if (e.mode == .command) e.before_prompt else e.mode;
    const a = e.anchor orelse return null;
    const lo = @min(a, e.cursor);
    const hi = @max(a, e.cursor);
    switch (mode) {
        .insert => return if (lo == hi) null else .{ .start = lo, .end = hi },
        .visual => return .{ .start = lo, .end = e.doc.clusterEnd(hi) },
        .visual_line => return .{
            .start = e.doc.lineStart(e.doc.lineOf(lo)),
            .end = e.doc.lineRange(e.doc.lineOf(hi)).end,
        },
        .normal, .command => return null,
    }
}

// ── What it says ──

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
            const first = e.message.buf[start - 1];
            const want = std.unicode.utf8ByteSequenceLength(first) catch 1;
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
    return e.columnOf(e.cursor);
}

fn columnOf(e: *const Editor, offset: usize) usize {
    var at = e.doc.lineStart(e.doc.lineOf(offset));
    var n: usize = 0;
    while (at < offset) : (n += 1) {
        // Letter after letter of ASCII, each a character of its own: a line can be megabytes long, and the
        // status bar asks this for every frame. The last one could have an accent after it.
        const plain = e.doc.asciiRun(.{ .start = at, .end = offset });
        if (plain > 1) {
            at += plain - 1;
            n += plain - 1;
        }
        at = e.doc.clusterEnd(at);
    }
    return n;
}

// ── Keys ──

/// The cursor and the anchor onto the starts of characters: a change beside them can have made two
/// characters one (an accent typed before another).
fn keepWhole(e: *Editor) void {
    const d = e.doc;
    e.cursor = d.floorBoundary(@min(e.cursor, d.len()));
    if (e.anchor) |a| e.anchor = d.floorBoundary(@min(a, d.len()));
    e.dropEmpty();
}

fn key(e: *Editor, k: Key) !void {
    defer e.keepWhole();
    switch (e.mode) {
        .normal, .visual, .visual_line => try e.commandKeys(k),
        .insert => try e.insertKey(k),
        .command => try e.promptKey(k),
    }
}

fn moves(k: Key) bool {
    return if (k.named) |n| switch (n) {
        .left, .right, .up, .down, .home, .end, .page_up, .page_down => true,
        else => false,
    } else false;
}

fn commandKeys(e: *Editor, pressed: Key) !void {
    var k = pressed;
    if (k.mods.shift and moves(k)) {
        // Shift and an arrow select, as everywhere else.
        k.mods.shift = false;
        if (e.mode == .normal and e.pending.items.len == 0) e.startVisual(.visual);
    }
    // Longer than any command can get, so it holds a count of nothing but digits.
    if (e.pending.items.len > 64) e.pending.clearRetainingCapacity();
    try e.pending.append(e.gpa, k);
    switch (vim.parse(e.pending.items, e.mode.selects())) {
        .more => {},
        .invalid => e.pending.clearRetainingCapacity(),
        .command => |c| {
            const had_keys = e.pending.items.len > 1;
            e.pending.clearRetainingCapacity();
            if (c.what == .cancel and had_keys) return;
            try e.run(c);
        },
    }
}

fn run(e: *Editor, c: vim.Command) !void {
    const n: usize = @max(c.count, 1);
    switch (c.what) {
        .cancel => if (e.mode.selects()) {
            const at = e.cursor;
            e.endVisual();
            e.settle();
            if (e.cursor != at) e.forget();
        },
        .motion => |m| {
            const w = e.go(m, c.count, null) orelse return;
            e.arrive(w);
        },
        .page => |p| {
            const by: usize = if (p.half) @max(e.view_rows / 2, 1) else @max(e.view_rows, 1);
            e.vertical(if (p.down) @intCast(by * n) else -@as(isize, @intCast(by * n)), true);
        },
        .place_row => |p| e.place_row = p,
        .operate => |o| try e.operate(c, o.op, o.target),
        .insert => |at| try e.insertAt(at, c),
        .replace => |char| try e.replaceChars(char, c),
        .join => try e.join(c),
        .change_case => |to| try e.changeCase(to, c),
        .put => |p| try e.put(p.after, c),
        .in_time => |t| try e.inTime(if (t.back) -@as(i64, @intCast(n)) else @intCast(n)),
        .undo, .redo => for (0..n) |_| if (!try e.undoOne(c.what == .undo)) break,
        .repeat => try e.again(c.count),
        .visual => |v| {
            const to: Mode = if (v.lines) .visual_line else .visual;
            if (e.mode == to) {
                // Even one past the line's end stays the column for Up and Down.
                if (e.want_col == null) e.want_col = e.column();
                e.endVisual();
                e.settle();
            } else if (e.mode.selects()) {
                e.mode = to;
            } else {
                e.startVisual(to);
                if (c.count > 1) {
                    if (v.lines) e.vertical(@intCast(n - 1), true) else for (1..n) |_| {
                        const r = e.line();
                        if (e.cursor < r.end) e.cursor = @min(e.doc.clusterEnd(e.cursor), r.end);
                    }
                }
            }
        },
        .reselect => if (e.last_visual) |v| {
            if (e.mode.selects()) e.endVisual() else e.visual_from = e.cursor;
            e.mode = v.mode;
            e.anchor = e.atSpot(v.anchor);
            e.cursor = e.atSpot(v.cursor);
            e.forget();
        },
        .other_end => {
            std.mem.swap(usize, &e.cursor, &e.anchor.?);
            e.forget();
        },
        .select => |o| e.selectObject(o, n),
        .search => |s| {
            e.openPrompt(if (s.forward) .forward else .back);
            e.search_count = @max(c.count, 1);
            e.search_op = if (s.op) |op| .{ .op = op, .count = c.count, .register = c.register } else null;
        },
        .save => e.effect = .{ .save = .{} },
        .command_line => e.openPrompt(.ex),
        .save_and_quit => e.effect = if (e.doc.dirty()) .{ .save = .{ .then_quit = true } } else .quit,
        .quit_anyway => e.effect = .quit,
        .copy => if (e.mode.selects()) try e.operate(.{ .register = '+', .what = c.what }, .yank, .selection),
        .cut => if (e.mode.selects()) try e.operate(.{ .register = '+', .what = c.what }, .delete, .selection),
        .paste => e.effect = .{ .paste = .{ .how = .here } },
        .select_all => e.selectAll(),
    }
}

/// Puts the cursor where a motion went.
fn arrive(e: *Editor, w: Went) void {
    e.cursor = w.at;
    switch (w.want) {
        .keep => {},
        .forget => e.forget(),
        .end => {
            e.want_col = std.math.maxInt(usize);
            e.want_x = null;
        },
    }
    e.settle();
}

fn startVisual(e: *Editor, mode: Mode) void {
    e.mode = mode;
    e.anchor = e.cursor;
    e.visual_from = e.cursor;
}

fn spot(e: *const Editor, at: usize) Spot {
    const l = e.doc.lineOf(at);
    return .{ .line = l, .byte = at - e.doc.lineStart(l) };
}

fn atSpot(e: *const Editor, s: Spot) usize {
    const r = e.doc.lineRange(@min(s.line, e.doc.lineCount() - 1));
    return e.doc.floorBoundary(@min(r.start + s.byte, r.end));
}

fn endVisual(e: *Editor) void {
    e.last_visual = .{ .mode = e.mode, .anchor = e.spot(e.anchor.?), .cursor = e.spot(e.cursor) };
    e.mode = .normal;
    e.anchor = null;
}

fn selectAll(e: *Editor) void {
    if (e.mode == .normal or e.mode.selects()) e.mode = .visual_line;
    e.breakInsert();
    e.anchor = 0;
    e.cursor = e.doc.len();
    e.dropEmpty();
    e.forget();
}

// ── Motions ──

const Went = struct {
    at: usize,
    /// Whole lines, for an operator.
    lines: bool = false,
    /// The character at the later end is part of it, for an operator.
    inclusive: bool = false,
    /// Vim's rules for where a stretch ends don't apply.
    exact: bool = false,
    want: enum { forget, keep, end } = .forget,
};

/// Where `m` goes from the cursor. Null: nowhere, and an operator waiting for it is dropped.
fn go(e: *Editor, m: vim.Motion, count: u32, op: ?vim.Op) ?Went {
    const d = e.doc;
    const n: usize = @max(count, 1);
    const r = e.line();
    const here = d.lineOf(e.cursor);
    const last = d.lineCount() - 1;
    switch (m) {
        .left => {
            var at = e.cursor;
            for (0..n) |_| {
                if (at == r.start) break;
                at = d.prevBoundary(at);
            }
            if (at == e.cursor and op == null) return null;
            return .{ .at = at };
        },
        .right => {
            var at = e.cursor;
            const beyond = op != null or e.mode != .normal;
            for (0..n) |_| {
                if (at == r.end) break;
                const next = @min(d.clusterEnd(at), r.end);
                if (next == r.end and !beyond) break;
                at = next;
            }
            if (at == e.cursor and op == null) return null;
            return .{ .at = at };
        },
        .back, .space => {
            var w: motion.Walk = .init(d, e.cursor);
            // Taking a line break away counts as one; just passing it doesn't.
            const stops = e.mode.selects() or op == .delete or op == .change or (op != null and m == .space);
            for (0..n) |_| {
                var s = if (m == .back) w.back() else w.next();
                if (!stops and !w.emptyLine()) {
                    if (m == .back and s == .line) s = w.back();
                    if (m == .space and s == .end) s = w.next();
                }
                if (s == .stuck) break;
            }
            if (op == null and w.at == w.r.end and e.mode == .normal and w.r.len() > 0) w.at = d.prevBoundary(w.at);
            if (w.at == e.cursor and op == null) return null;
            return .{ .at = w.at, .exact = m == .back and (op == .delete or op == .change) and d.lineRange(d.lineOf(w.at)).len() > 0 };
        },
        .up, .down => {
            if (if (m == .up) here == 0 else here == last) return null;
            const to = if (m == .up) here -| n else @min(last, here +| n);
            return .{ .at = e.inColumn(to), .lines = true, .want = .keep };
        },
        .row_down, .row_up => {
            const rows = e.rows orelse return e.go(if (m == .row_up) .up else .down, count, op);
            const by: isize = @intCast(@min(n, 1 << 30));
            const at = rows.move(rows.ctx, e.cursor, if (m == .row_up) -by else by, &e.want_x);
            if (at == e.cursor) return null;
            return .{ .at = at, .want = .keep };
        },
        .word => |w| return e.wordMotion(w.big, false, n, op),
        .word_end => |w| return e.wordMotion(w.big, true, n, op),
        .word_back => |b| {
            var w: motion.Walk = .init(d, e.cursor);
            if (!motion.wordBack(&w, n, b.big, false) and op != null) {
                e.cursor = w.at;
                return null;
            }
            return .{ .at = w.at };
        },
        .word_end_back => |b| {
            var w: motion.Walk = .init(d, e.cursor);
            if (!motion.wordEndBack(&w, n, b.big, false) and op != null) {
                e.cursor = w.at;
                return null;
            }
            return .{ .at = w.at, .inclusive = true };
        },
        .line_start => return .{ .at = r.start },
        .first_text => return .{ .at = e.firstText(here) },
        .line_end => {
            if (n > 1 and here == last) {
                e.want_col = std.math.maxInt(usize);
                return null;
            }
            const to = d.lineRange(@min(last, here +| (n - 1)));
            const on_last = if (e.mode.selects() or to.len() == 0) to.end else d.prevBoundary(to.end);
            return .{ .at = on_last, .inclusive = true, .want = .end };
        },
        .first_line, .last_line => {
            const to = if (count > 0) @min(last, count - 1) else if (m == .first_line) 0 else last;
            return .{ .at = e.inColumn(to), .lines = true, .want = .keep };
        },
        .match => {
            if (count > 0) {
                if (count > 100) return null;
                const to = (d.lineCount() * count + 99) / 100;
                return .{ .at = e.inColumn(@min(last, @max(to, 1) - 1)), .lines = true, .want = .keep };
            }
            return .{ .at = motion.matching(d, e.cursor) orelse return null, .inclusive = true };
        },
        .find => |f| {
            e.shared.find = f;
            return .{ .at = motion.findInLine(d, e.cursor, f, n, false) orelse return null, .inclusive = f.forward };
        },
        .find_again => |a| {
            var f = e.shared.find orelse return null;
            if (a.reverse) f.forward = !f.forward;
            return .{ .at = motion.findInLine(d, e.cursor, f, n, true) orelse return null, .inclusive = f.forward };
        },
        .paragraph => |p| {
            const to = motion.paragraph(d, here, p.forward, n) orelse return null;
            const tr = d.lineRange(to.line);
            if (to.last_char and tr.len() > 0) return .{ .at = d.prevBoundary(tr.end), .inclusive = true };
            return .{ .at = tr.start };
        },
        .next_line => {
            if (here == last) return null;
            return .{ .at = e.firstText(@min(last, here +| n)), .lines = true };
        },
        .previous_line => {
            if (here == 0) return null;
            return .{ .at = e.firstText(here -| n), .lines = true };
        },
        .this_line => {
            if (n > 1 and here == last) return null;
            return .{ .at = e.firstText(@min(last, here +| (n - 1))), .lines = true };
        },
        .search_typed => |s| {
            const at = e.searchFrom(e.cursor, s.forward, n) orelse return null;
            return .{ .at = at };
        },
        .search_next => |s| {
            if (e.shared.query() == null) {
                e.say(.err, "Nothing was searched for yet", .{});
                e.forget();
                return null;
            }
            e.shared.marked = true;
            const at = e.searchFrom(e.cursor, e.shared.forward != s.reverse, n) orelse {
                e.forget();
                return null;
            };
            return .{ .at = at };
        },
        .search_word => |s| {
            const w = e.wordHere() orelse return null;
            const text = d.copy(e.gpa, w) catch return null;
            defer e.gpa.free(text);
            e.shared.needle.clearRetainingCapacity();
            e.shared.needle.appendSlice(e.shared.gpa, text) catch return null;
            e.shared.whole_word = motion.classOf(motion.charAt(d, w.start), false) == .word;
            e.shared.forward = s.forward;
            e.shared.marked = true;
            const at = e.searchFrom(w.start, s.forward, n) orelse return null;
            return .{ .at = at };
        },
    }
}

fn wordMotion(e: *Editor, big: bool, to_end: bool, n: usize, op: ?vim.Op) ?Went {
    const from = e.cursor;
    var w: motion.Walk = .init(e.doc, from);
    var inclusive = to_end;
    var end = to_end;
    var stay = false;
    // `cw` on a word is `ce`, but one that is on its word's last character stays there.
    if (!to_end and op == .change and w.class(false) != .blank) {
        inclusive = true;
        end = true;
        stay = true;
    }
    const ok = if (end) motion.wordEnd(&w, n, big, stay, false) else motion.wordForward(&w, n, big, op != null);
    _ = ok;
    // Not on the line's end, unless it never moved.
    if (w.at > from and w.at == w.r.end and w.at > w.r.start and !e.mode.selects()) {
        w.at = e.doc.prevBoundary(w.at);
        inclusive = true;
    }
    return .{ .at = w.at, .inclusive = inclusive };
}

/// The word under the cursor, else the next one in the line, else the signs there are (`*`).
fn wordHere(e: *Editor) ?Range {
    const d = e.doc;
    const r = e.line();
    var at = e.cursor;
    while (at < r.end and !e.isWord(at)) at = d.clusterEnd(at);
    if (at >= r.end) {
        at = e.cursor;
        at = motion.blanksEnd(d, at, r.end);
        if (at >= r.end) return null;
    }
    const class = motion.classOf(motion.charAt(d, at), false);
    var end = at;
    while (at > r.start and motion.classOf(motion.charAt(d, d.prevBoundary(at)), false) == class) at = d.prevBoundary(at);
    while (end < r.end and motion.classOf(motion.charAt(d, end), false) == class) end = @min(d.clusterEnd(end), r.end);
    return .{ .start = at, .end = end };
}

fn isWord(e: *const Editor, at: usize) bool {
    if (at >= e.doc.len()) return false;
    return motion.classOf(motion.charAt(e.doc, at), false) == .word;
}

fn firstText(e: *const Editor, n: usize) usize {
    const r = e.doc.lineRange(n);
    const at = motion.firstText(e.doc, r);
    // Nothing but blanks: on the last of them.
    return if (at == r.end and r.len() > 0 and e.mode != .insert) e.doc.prevBoundary(at) else at;
}

/// The place in line `n` in the wanted column.
fn inColumn(e: *Editor, n: usize) usize {
    if (e.want_col == null) e.want_col = e.column();
    const want = e.want_col.?;
    const r = e.doc.lineRange(n);
    if (want >= r.len()) return if (e.mode == .normal and r.len() > 0) e.doc.prevBoundary(r.end) else r.end;
    var at = r.start;
    for (0..want) |_| {
        if (at >= r.end) break;
        at = e.doc.clusterEnd(at);
    }
    at = @min(at, r.end);
    return if (at == r.end and r.len() > 0 and e.mode == .normal) e.doc.prevBoundary(r.end) else at;
}

/// Up or down `by` lines, keeping the wanted column. Past the first or last line: a page key
/// stops there, j and k don't move at all (Vim).
fn vertical(e: *Editor, by: isize, clamp: bool) void {
    const here: isize = @intCast(e.doc.lineOf(e.cursor));
    const last: isize = @intCast(e.doc.lineCount() - 1);
    var target = here +| by;
    if (target < 0 or target > last) {
        if (!clamp) return;
        target = std.math.clamp(target, 0, last);
    }
    e.cursor = e.inColumn(@intCast(target));
    e.want_x = null;
}

fn line(e: *const Editor) Range {
    return e.doc.lineRange(e.doc.lineOf(e.cursor));
}

/// In Normal mode, off the end of a non-empty line.
fn settle(e: *Editor) void {
    if (e.mode != .normal) return;
    const r = e.line();
    if (e.cursor >= r.end and r.end > r.start) e.cursor = e.doc.prevBoundary(r.end);
}

fn forget(e: *Editor) void {
    e.want_col = null;
    e.want_x = null;
}

// ── Search ──

/// The `n`th match from `from`, going round the end of the text. Says so when it did, or found none.
fn searchFrom(e: *Editor, from: usize, forward: bool, n: usize) ?usize {
    const q = e.shared.query() orelse return null;
    var at = from;
    var round = false;
    // Every match is passed at most once more than there are.
    for (0..n) |i| {
        const got = searchOnce(e.doc, q, at, forward) orelse {
            e.say(.err, "Not found: {s}", .{q.needle});
            return null;
        };
        if (if (forward) got <= at else got >= at) {
            round = true;
            // It comes back to the start: skip whole rounds of a huge count.
            if (i > 10_000) break;
        }
        at = got;
    }
    if (round) e.say(.info, "{s}", .{if (forward) "Search went on from the top" else "Search went on from the end"});
    return e.doc.floorBoundary(at);
}

fn searchOnce(d: *const Document, q: search.Query, at: usize, forward: bool) ?usize {
    const end = d.len();
    if (forward) {
        const next = if (at < end) d.clusterEnd(at) else end;
        return search.inDocument(d, q, .{ .start = next, .end = end }) orelse
            search.inDocument(d, q, .{ .start = 0, .end = next });
    }
    return search.inDocumentBack(d, q, .{ .start = 0, .end = at }) orelse
        search.inDocumentBack(d, q, .{ .start = at, .end = end });
}

/// How far a search looks on each key while it is typed. Enter looks through everything.
const look_ahead = 8 << 20;

/// Shows the first match of what is typed so far.
fn lookAhead(e: *Editor) void {
    e.preview = null;
    if (e.prompt == .ex or e.command.items.len == 0) return;
    const q: search.Query = .smart(e.command.items);
    const end = e.doc.len();
    const at = if (e.prompt == .forward) blk: {
        const next = if (e.cursor < end) e.doc.clusterEnd(e.cursor) else end;
        break :blk search.inDocument(e.doc, q, .{ .start = next, .end = @min(end, next + look_ahead) }) orelse
            search.inDocument(e.doc, q, .{ .start = 0, .end = @min(next, look_ahead) });
    } else search.inDocumentBack(e.doc, q, .{ .start = e.cursor -| look_ahead, .end = e.cursor }) orelse
        search.inDocumentBack(e.doc, q, .{ .start = @max(e.cursor, end -| look_ahead), .end = end });
    if (at) |a| e.preview = .{ .start = a, .end = a + q.needle.len };
}

// ── Operators ──

/// What an operator works on. `end` is after its last byte. `lines`: whole lines, from the first
/// one's start to the last one's end, without its line break.
const Span = struct {
    start: usize,
    end: usize,
    lines: bool,
    /// Characters that Vim's rules made lines: then the cursor goes to the line's first text.
    adjusted: bool = false,
    /// It takes the character at its end, though there may be none (`C` on an empty line).
    inclusive: bool = false,
};

fn linesSpan(e: *const Editor, a: usize, b: usize) Span {
    return .{ .start = e.doc.lineStart(@min(a, b)), .end = e.doc.lineRange(@max(a, b)).end, .lines = true };
}

fn operate(e: *Editor, c: vim.Command, op: vim.Op, target: vim.Target) !void {
    const d = e.doc;
    const from = e.cursor;
    var extent: ?Shared.Extent = null;
    var went = from;
    var top = from;
    const want = e.want_col;
    const span: Span = switch (target) {
        .lines => blk: {
            const here = d.lineOf(from);
            const last = d.lineCount() - 1;
            if (c.count > 1 and here == last) return;
            break :blk e.linesSpan(here, @min(last, here +| (@max(c.count, 1) - 1)));
        },
        .motion => |m| blk: {
            const w = e.go(m, c.count, op) orelse return e.settle();
            went = w.at;
            if (w.lines) break :blk e.linesSpan(d.lineOf(from), d.lineOf(w.at));
            break :blk e.charSpan(op, from, w.at, w.inclusive, w.exact);
        },
        .object => |o| blk: {
            const f = object.find(d, from, o, @max(c.count, 1), false) orelse return e.forget();
            if (f.lines) break :blk e.linesSpan(d.lineOf(f.start), d.lineOf(f.end));
            break :blk e.charSpan(op, f.start, f.end, f.inclusive, false);
        },
        .selection, .selected_lines => blk: {
            extent = e.extentNow();
            if (target == .selected_lines) e.mode = .visual_line;
            top = e.selectionTop();
            break :blk e.takeSelection();
        },
    };
    // Counted only where it is used: that reads the line from its start.
    const column_before = if (op == .delete and span.lines and want == null) e.columnOf(from) else 0;
    if (op != .yank) e.remember(.{ .command = c, .selected = extent });
    // Undoing it puts the cursor back where it was, for a selection where that began.
    const undo_to = if (extent != null) @min(e.visual_from, d.len()) else from;
    switch (op) {
        .yank => {
            try e.keep(span, .yank, c.register);
            if (c.register != '_') e.sayCopied();
            // To the start of what was taken; whole lines keep the column.
            switch (target) {
                .lines => {},
                .motion => if (d.lineOf(span.start) != d.lineOf(from) or !span.lines) {
                    e.cursor = if (span.lines) @min(from, went) else span.start;
                },
                .object => e.cursor = span.start,
                .selection, .selected_lines => e.cursor = top,
            }
            e.forget();
            e.settle();
        },
        .delete => {
            if (span.start == span.end and (!span.lines or d.len() == 0)) {
                e.cursor = span.start;
                e.forget();
                e.settle();
                return;
            }
            try e.keep(span, .delete, c.register);
            d.begin(undo_to);
            defer d.commit() catch unreachable;
            if (span.lines) {
                // The column stays ('nostartofline').
                e.want_col = want orelse column_before;
                try e.removeLines(span);
                if (span.adjusted) e.cursor = e.firstText(d.lineOf(e.cursor));
            } else {
                try d.replace(.{ .start = span.start, .end = span.end }, "");
                e.cursor = d.floorBoundary(span.start);
            }
            e.forget();
            e.settle();
        },
        .change => {
            if (span.start != span.end or span.lines or span.inclusive) try e.keep(span, .delete, c.register);
            var start = span.start;
            // Whole lines leave one, with its indent.
            if (span.lines) start = motion.firstText(d, d.lineRange(d.lineOf(span.start)));
            e.cursor = start;
            e.startInsert(.{ .command = c, .selected = extent }, 1, undo_to);
            if (span.end > start) try d.replace(.{ .start = start, .end = span.end }, "");
            e.cursor = d.floorBoundary(start);
            e.insert_start = e.spot(e.cursor);
            if (span.lines and start > span.start) {
                e.auto_indent = start;
                e.want_col = e.column();
            }
        },
    }
}

/// Vim's rules for a stretch of characters (`:help exclusive-linewise`).
fn charSpan(e: *const Editor, op: vim.Op, a: usize, b: usize, inclusive: bool, exact: bool) Span {
    const d = e.doc;
    const start = @min(a, b);
    var end = @max(a, b);
    const first = d.lineOf(start);
    var last = d.lineOf(end);
    const r = d.lineRange(first);
    if (inclusive) {
        end = @min(d.clusterEnd(end), d.lineRange(last).end);
    } else if (!exact and last > first and end == d.lineStart(last)) {
        // It ends at a line's start: that line isn't in it. One that starts in the indent is lines.
        last -= 1;
        if (motion.inIndent(d, r, start)) {
            var whole = e.linesSpan(first, last);
            whole.adjusted = true;
            return whole;
        }
        end = d.lineRange(last).end;
    }
    if (op == .delete and last > first and motion.inIndent(d, r, start)) {
        // Nothing would be left of the first and the last line but blanks.
        const tail: Range = .{ .start = end, .end = d.lineRange(last).end };
        if (motion.firstText(d, tail) == tail.end) return e.linesSpan(first, last);
    }
    return .{ .start = start, .end = @max(start, end), .lines = false, .inclusive = inclusive };
}

/// Where the cursor goes after a command that keeps what was selected: to its start. Of whole lines
/// that is the first one's start, but a cursor in the first one stays (Neovim).
fn selectionTop(e: *const Editor) usize {
    const a = e.anchor.?;
    if (e.mode == .visual or (e.cursor < a and e.doc.lineOf(e.cursor) < e.doc.lineOf(a))) return @min(a, e.cursor);
    return e.doc.lineStart(e.doc.lineOf(@min(a, e.cursor)));
}

/// The selection as a span; Visual mode is over.
fn takeSelection(e: *Editor) Span {
    const d = e.doc;
    const a = e.anchor.?;
    const lo = @min(a, e.cursor);
    const hi = @max(a, e.cursor);
    const lines = e.mode == .visual_line;
    e.endVisual();
    e.cursor = lo;
    if (lines) return e.linesSpan(d.lineOf(lo), d.lineOf(hi));
    return .{ .start = lo, .end = d.clusterEnd(hi), .lines = false };
}

fn extentNow(e: *const Editor) Shared.Extent {
    const d = e.doc;
    const lo = @min(e.anchor.?, e.cursor);
    const hi = @max(e.anchor.?, e.cursor);
    const first = d.lineOf(lo);
    const last = d.lineOf(hi);
    var chars: usize = 1;
    var at = if (first == last) lo else d.lineStart(last);
    while (at < hi) : (chars += 1) at = d.clusterEnd(at);
    return .{
        .whole_lines = e.mode == .visual_line,
        .lines = last - first,
        .chars = chars,
        .to_end = hi == d.lineRange(last).end and e.want_col == std.math.maxInt(usize),
    };
}

/// Selects as much from the cursor as `x` says.
fn selectExtent(e: *Editor, x: Shared.Extent) void {
    const d = e.doc;
    const first = d.lineOf(e.cursor);
    const last = @min(d.lineCount() - 1, first + x.lines);
    e.anchor = e.cursor;
    e.visual_from = e.cursor;
    e.mode = if (x.whole_lines) .visual_line else .visual;
    const r = d.lineRange(last);
    var at = if (x.lines == 0) e.cursor else r.start;
    for (1..@max(x.chars, 1)) |_| {
        if (at >= r.end) break;
        at = @min(d.clusterEnd(at), r.end);
    }
    e.cursor = if (x.to_end) r.end else at;
    if (e.cursor < e.anchor.?) e.cursor = e.anchor.?;
}

fn removeLines(e: *Editor, span: Span) !void {
    const d = e.doc;
    const first = d.lineOf(span.start);
    const last = d.lineOf(span.end);
    if (last + 1 < d.lineCount()) {
        try d.replace(.{ .start = span.start, .end = d.lineStart(last + 1) }, "");
    } else {
        // The last line: its line break is the one before it.
        const from = if (first > 0) d.lineRange(first - 1).end else 0;
        try d.replace(.{ .start = from, .end = d.len() }, "");
    }
    e.cursor = e.inColumn(@min(first, d.lineCount() - 1));
}

/// Puts the text of `span` in a register, and in the clipboard for `"+`.
fn keep(e: *Editor, span: Span, how: enum { yank, delete }, name: u8) !void {
    if (name == '_') return;
    const s = e.shared;
    const reg = if (how == .yank) &s.yanked else &s.deleted;
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(s.gpa);
    try text.ensureTotalCapacityPrecise(s.gpa, span.end - span.start + 1);
    for (e.doc.bytes(.{ .start = span.start, .end = span.end })) |part| text.appendSliceAssumeCapacity(part);
    text.items.len = unixLines(text.items);
    if (span.lines) text.appendAssumeCapacity('\n');
    reg.text.deinit(s.gpa);
    reg.* = .{ .text = text, .lines = span.lines };
    s.last = if (how == .yank) .yanked else .deleted;
    if (name == '+' or name == '*') e.effect = .{ .copy = reg.text.items };
}

/// Nothing in the text changes when it is copied, so the footer says that it worked.
fn sayCopied(e: *Editor) void {
    const reg = &e.shared.yanked;
    if (!reg.lines) return e.say(.info, "Copied", .{});
    const n = std.mem.countScalar(u8, reg.text.items, '\n');
    e.say(.info, "Copied {d} line{s}", .{ n, if (n == 1) "" else "s" });
}

/// Turns CR LF into LF in place. Returns the new length.
fn unixLines(b: []u8) usize {
    var n: usize = std.mem.find(u8, b, "\r\n") orelse return b.len;
    for (b[n..], n..) |c, i| {
        if (c == '\r' and i + 1 < b.len and b[i + 1] == '\n') continue;
        b[n] = c;
        n += 1;
    }
    return n;
}

fn remember(e: *Editor, r: Shared.Repeat) void {
    if (e.replaying) return;
    e.shared.repeat = r;
    e.shared.typed.clear();
}

/// `.`
fn again(e: *Editor, count: u32) error{OutOfMemory}!void {
    var r = e.shared.repeat orelse return;
    if (count > 0) {
        r.command.count = count;
        e.shared.repeat.?.command.count = count;
    }
    e.replaying = true;
    defer e.replaying = false;
    if (r.selected) |x| {
        e.selectExtent(x);
    }
    try e.run(r.command);
    if (e.mode == .insert) {
        try e.play();
        try e.finishInsert();
    }
}

fn selectObject(e: *Editor, o: object.Object, n: usize) void {
    const d = e.doc;
    const a = e.anchor.?;
    if (a != e.cursor) switch (o.kind) {
        // On from the selection's end, away from where it began.
        .word => |w| {
            const at = object.moreWords(d, e.cursor, e.cursor > a, o.around, w.big, n) orelse return;
            e.cursor = at;
            e.mode = .visual;
            return e.forget();
        },
        .paragraph => if (d.lineOf(a) != d.lineOf(e.cursor)) {
            const l = object.moreParagraphs(d, d.lineOf(e.cursor), e.cursor > a, o.around, n) orelse return;
            e.cursor = d.lineStart(l);
            return e.forget();
        },
        .block => |b| {
            const f = object.outerBlock(d, @min(a, e.cursor), @max(a, e.cursor), n, o.around, b.open, b.close) orelse return;
            return e.selectFound(f);
        },
        .quote => {},
    };
    e.selectFound(object.find(d, e.cursor, o, n, true) orelse return);
}

fn selectFound(e: *Editor, f: object.Found) void {
    if (f.lines) {
        // The anchor keeps its column.
        const l = e.spot(f.start).line;
        e.anchor = e.atSpot(.{ .line = l, .byte = e.spot(e.anchor.?).byte });
    } else e.anchor = f.start;
    e.mode = if (f.lines) .visual_line else .visual;
    e.cursor = if (f.inclusive or f.end == f.start) f.end else e.doc.prevBoundary(f.end);
    e.forget();
}

// ── Single commands ──

fn replaceChars(e: *Editor, char: u21, c: vim.Command) !void {
    const d = e.doc;
    var buf: [4]u8 = undefined;
    const bytes = buf[0 .. std.unicode.utf8Encode(char, &buf) catch return];
    if (e.mode.selects()) {
        const extent = e.extentNow();
        const undo_to = @min(e.visual_from, d.len());
        const span = e.takeSelection();
        e.remember(.{ .command = c, .selected = extent });
        // Every character but the line breaks.
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(e.gpa);
        var it = d.clusters(.{ .start = span.start, .end = span.end });
        while (it.next()) |g| {
            const b = d.byteAt(g.end - 1);
            if (b == '\n') try out.appendSlice(e.gpa, d.slice(g)) else try out.appendSlice(e.gpa, bytes);
        }
        if (!e.fits(out.items.len)) return;
        d.begin(undo_to);
        defer d.commit() catch unreachable;
        try d.replace(.{ .start = span.start, .end = span.end }, out.items);
        e.cursor = span.start;
        e.forget();
        e.settle();
        return;
    }
    const r = e.line();
    const n: usize = @max(c.count, 1);
    var end = e.cursor;
    for (0..n) |_| {
        if (end >= r.end) return;
        end = @min(d.clusterEnd(end), r.end);
    }
    e.remember(.{ .command = c });
    if (char == '\n') {
        d.begin(e.cursor);
        defer d.commit() catch unreachable;
        const from = e.cursor;
        const indent = try d.copy(e.gpa, .{ .start = r.start, .end = @min(from, motion.firstText(d, r)) });
        defer e.gpa.free(indent);
        // The blanks after it go, as with Enter.
        end = motion.blanksEnd(d, end, r.end);
        try d.replace(.{ .start = from, .end = end }, e.newline());
        const start = from + e.newline().len;
        if (r.end > end) try d.replace(.{ .start = start, .end = start }, indent);
        // As after Enter and Escape: one back.
        e.cursor = if (r.end > end and indent.len > 0) d.prevBoundary(start + indent.len) else start;
        e.forget();
        e.settle();
        return;
    }
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(e.gpa);
    for (0..n) |_| try out.appendSlice(e.gpa, bytes);
    if (!e.fits(out.items.len)) return;
    const from = e.cursor;
    try d.replace(.{ .start = from, .end = end }, out.items);
    e.cursor = d.floorBoundary(from + out.items.len - bytes.len);
    e.forget();
}

fn newline(e: *const Editor) []const u8 {
    return if (e.doc.line_ending == .crlf) "\r\n" else "\n";
}

fn join(e: *Editor, c: vim.Command) !void {
    const d = e.doc;
    const last = d.lineCount() - 1;
    var first = d.lineOf(e.cursor);
    const undo_to = if (e.mode.selects()) @min(e.visual_from, d.len()) else e.cursor;
    var end: usize = undefined;
    var extent: ?Shared.Extent = null;
    if (e.mode.selects()) {
        extent = e.extentNow();
        end = d.lineOf(@max(e.anchor.?, e.cursor));
        const cursor = e.cursor;
        first = d.lineOf(e.takeSelection().start);
        if (first == last) {
            // Nothing to join to: the cursor stays, but not on the line break.
            e.cursor = cursor;
            e.forget();
            return e.settle();
        }
        end = @max(end, first + 1);
    } else {
        if (first == last or (c.count <= 2 and first + 1 > last)) return;
        end = @min(last, first + @max(c.count, 2) - 1);
    }
    e.remember(.{ .command = c, .selected = extent });
    // Built once and put in at once, so joining a whole file isn't a move per line.
    const from = d.lineRange(first).end;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(e.gpa);
    var at_join = from;
    // The character before the join; 0 when there is none yet.
    var before: u8 = if (from > d.lineStart(first)) d.byteAt(from - 1) else 0;
    var any = from > d.lineStart(first);
    for (first + 1..end + 1) |i| {
        const r = d.lineRange(i);
        const text: Range = .{ .start = motion.firstText(d, r), .end = r.end };
        at_join = from + out.items.len;
        if (text.len() > 0 and d.byteAt(text.start) != ')' and any and before != ' ' and before != '\t') try out.append(e.gpa, ' ');
        for (d.bytes(text)) |part| try out.appendSlice(e.gpa, part);
        before = if (text.len() > 0) d.byteAt(text.end - 1) else 0;
        if (text.len() > 0 or out.items.len > 0) any = true;
    }
    d.begin(undo_to);
    defer d.commit() catch unreachable;
    try d.replace(.{ .start = from, .end = d.lineRange(end).end }, out.items);
    e.cursor = d.floorBoundary(at_join);
    e.forget();
    e.settle();
}

/// `~`, and Visual `u` and `U`: A to Z and the accented letters of Latin-1.
fn changeCase(e: *Editor, to: vim.Case, c: vim.Command) !void {
    const d = e.doc;
    var r: Range = undefined;
    var undo_to = e.cursor;
    var top: usize = 0;
    const selecting = e.mode.selects();
    if (selecting) {
        const extent = e.extentNow();
        undo_to = @min(e.visual_from, d.len());
        top = e.selectionTop();
        const span = e.takeSelection();
        r = .{ .start = span.start, .end = span.end };
        e.remember(.{ .command = c, .selected = extent });
    } else {
        const l = e.line();
        r = .{ .start = e.cursor, .end = e.cursor };
        if (l.len() == 0) return;
        for (0..@max(c.count, 1)) |_| {
            if (r.end >= l.end) break;
            r.end = @min(d.clusterEnd(r.end), l.end);
        }
        e.remember(.{ .command = c });
    }
    const text = try d.copy(e.gpa, r);
    defer e.gpa.free(text);
    for (text, 0..) |*b, i| {
        // The accented ones are 0xc3 and then 0x80-0x9e or 0xa0-0xbe, but for × and ÷.
        const accented = i > 0 and text[i - 1] == 0xc3 and b.* & 0x1f != 0x17 and b.* & 0x1f != 0x1f;
        if (!std.ascii.isAlphabetic(b.*) and !accented) continue;
        const flipped = to == .other or (b.* & 0x20 != 0) != (to == .lower);
        if (flipped) b.* ^= 0x20;
    }
    d.begin(undo_to);
    defer d.commit() catch unreachable;
    try d.replace(r, text);
    e.cursor = if (selecting) top else r.end;
    e.forget();
    e.settle();
}

/// Room for `more` bytes in a file that can be opened again. Says so when there isn't.
fn fits(e: *Editor, more: usize) bool {
    if (e.doc.len() +| more <= max_text) return true;
    e.say(.err, "That is more than one file can hold", .{});
    return false;
}

/// `text` with this document's line breaks, `n` times.
fn forDocument(e: *Editor, text: []const u8, n: usize) !?[]u8 {
    const crlf = e.doc.line_ending == .crlf;
    const breaks = if (crlf) std.mem.countScalar(u8, text, '\n') else 0;
    const one = text.len + breaks;
    if (!e.fits(one *| n)) return null;
    const out = try e.gpa.alloc(u8, one * n);
    var i: usize = 0;
    for (text) |c| {
        if (c == '\n' and crlf) {
            out[i] = '\r';
            i += 1;
        }
        out[i] = c;
        i += 1;
    }
    for (1..n) |k| @memcpy(out[k * one ..][0..one], out[0..one]);
    return out;
}

fn put(e: *Editor, after: bool, c: vim.Command) !void {
    if (c.register == '+' or c.register == '*') {
        e.effect = .{ .paste = .{ .how = if (after) .after else .before, .count = @max(c.count, 1) } };
        return;
    }
    if (c.register == '_') return;
    const reg = e.shared.register(c.register);
    if (!e.mode.selects()) e.remember(.{ .command = c });
    if (reg.text.items.len == 0) {
        e.say(.err, "Nothing to paste", .{});
        return;
    }
    const text = try e.gpa.dupe(u8, reg.text.items);
    defer e.gpa.free(text);
    try e.putText(text, reg.lines, after, @max(c.count, 1), c);
}

fn putText(e: *Editor, text: []const u8, lines: bool, after: bool, n: usize, c: vim.Command) !void {
    const d = e.doc;
    // In place of lines, each copy of other text is a line of its own.
    const own_lines = e.mode == .visual_line and !lines;
    const one = if (own_lines) try std.mem.concat(e.gpa, u8, &.{ text, "\n" }) else text;
    defer if (own_lines) e.gpa.free(one);
    const made = try e.forDocument(one, n) orelse return;
    defer e.gpa.free(made);
    const nl = e.newline().len;
    if (e.mode.selects()) {
        const extent = e.extentNow();
        const undo_to = @min(e.visual_from, d.len());
        const span = e.takeSelection();
        e.remember(.{ .command = c, .selected = extent });
        if (after and (span.lines or span.end > span.start)) try e.keep(span, .delete, 0);
        d.begin(undo_to);
        defer d.commit() catch unreachable;
        if (span.lines) {
            try d.replace(.{ .start = span.start, .end = span.end }, made[0 .. made.len - nl]);
            e.cursor = e.firstText(d.lineOf(span.start));
        } else if (lines) {
            try d.replace(.{ .start = span.start, .end = span.end }, e.newline());
            try d.replace(.{ .start = span.start + nl, .end = span.start + nl }, made);
            e.cursor = e.firstText(d.lineOf(span.start) + 1);
        } else {
            try d.replace(.{ .start = span.start, .end = span.end }, made);
            e.cursorAfterPut(span.start, made);
        }
        e.forget();
        e.settle();
        return;
    }
    const here = d.lineOf(e.cursor);
    d.begin(e.cursor);
    defer d.commit() catch unreachable;
    if (lines) {
        if (!after) {
            const at = d.lineStart(here);
            try d.replace(.{ .start = at, .end = at }, made);
            e.cursor = e.firstText(here);
        } else if (here + 1 < d.lineCount()) {
            const at = d.lineStart(here + 1);
            try d.replace(.{ .start = at, .end = at }, made);
            e.cursor = e.firstText(here + 1);
        } else {
            // After the last line: the line break goes before instead.
            const at = d.len();
            try d.replace(.{ .start = at, .end = at }, e.newline());
            try d.replace(.{ .start = d.len(), .end = d.len() }, made[0 .. made.len - nl]);
            e.cursor = e.firstText(here + 1);
        }
    } else {
        const r = d.lineRange(here);
        const at = if (after and e.cursor < r.end) @min(d.clusterEnd(e.cursor), r.end) else e.cursor;
        try d.replace(.{ .start = at, .end = at }, made);
        e.cursorAfterPut(at, made);
    }
    e.forget();
    e.settle();
}

/// On the last character of a piece of one line, on the first of a longer one.
fn cursorAfterPut(e: *Editor, at: usize, text: []const u8) void {
    if (std.mem.findScalar(u8, text, '\n') != null or text.len == 0) {
        e.cursor = e.doc.floorBoundary(at);
    } else e.cursor = e.doc.prevBoundary(at + text.len);
}

/// The clipboard's text, asked for by an `Effect.paste`. All of it goes in, or none and it says why.
pub fn pasted(e: *Editor, raw: []const u8, p: Paste) !void {
    e.message.kind = .none;
    e.message.len = 0;
    e.effect = .none;
    const text = try clean(e.gpa, raw);
    defer e.gpa.free(text);
    if (text.len == 0) return;
    defer e.keepWhole();
    if (p.how == .here or e.mode == .insert or e.mode == .command) return e.pasteHere(text);
    // As Neovim takes text from other programs: with a line break at its end it is lines.
    try e.putText(text, text[text.len - 1] == '\n', p.how == .after, p.count, .{
        .count = p.count,
        .register = '+',
        .what = .{ .put = .{ .after = p.how == .after } },
    });
}

/// At the cursor, or in place of the selection: a step of its own to undo.
fn pasteHere(e: *Editor, text: []const u8) !void {
    const d = e.doc;
    if (e.mode == .command) {
        // One line.
        const end = std.mem.findScalar(u8, text, '\n') orelse text.len;
        try e.command.appendSlice(e.gpa, text[0..end]);
        e.lookAhead();
        return;
    }
    if (e.mode.selects()) {
        const lines = text[text.len - 1] == '\n';
        return e.putText(text, lines, false, 1, .{ .what = .{ .put = .{ .after = false } } });
    }
    const made = try e.forDocument(text, 1) orelse return;
    defer e.gpa.free(made);
    e.breakInsert();
    d.begin(e.cursor);
    {
        defer d.commit() catch unreachable;
        const r = e.selection() orelse Range{ .start = e.cursor, .end = e.cursor };
        try d.replace(r, made);
        e.anchor = null;
        e.auto_indent = null;
        e.cursor = d.ceilBoundary(r.start + made.len);
    }
    e.insert_start = e.spot(e.cursor);
    e.forget();
    e.settle();
}

/// Ends what is half typed, so that places in the text hold until `rewrite`. Returns the selection.
pub fn hold(e: *Editor) ?Range {
    e.message.kind = .none;
    e.message.len = 0;
    e.effect = .none;
    if (e.mode == .command) e.closePrompt();
    e.pending.clearRetainingCapacity();
    const r = e.selection();
    if (r == null) {
        // What is put in goes after an indent, as if typed.
        e.auto_indent = null;
        e.breakInsert();
    }
    e.keepWhole();
    return r;
}

/// `[start, end)` becomes `with`.
pub const Rewrite = struct { start: usize, end: usize, with: []const u8 };

/// Carries out `edits` (in order, none inside another) as one step to undo. The cursor and the selection stay
/// on the text they are on; Visual mode ends, as after any command.
pub fn rewrite(e: *Editor, edits: []const Rewrite) !void {
    if (edits.len == 0) return;
    defer e.keepWhole();
    const d = e.doc;
    if (e.mode.selects()) {
        e.cursor = @min(e.cursor, e.anchor.?);
        e.endVisual();
    }
    var cursor = e.cursor;
    var anchor = e.anchor;
    d.begin(e.cursor);
    {
        defer d.commit() catch unreachable;
        var i = edits.len;
        while (i > 0) {
            i -= 1;
            const x = edits[i];
            try d.replace(.{ .start = x.start, .end = x.end }, x.with);
            // The far end of a selection stays before what is put in after it.
            const far = anchor != null and cursor > anchor.?;
            cursor = carried(cursor, x, !far);
            if (anchor) |*a| a.* = carried(a.*, x, far);
        }
    }
    e.cursor = d.floorBoundary(@min(cursor, d.len()));
    e.anchor = if (anchor) |a| d.floorBoundary(@min(a, d.len())) else null;
    e.auto_indent = null;
    e.insert_start = e.spot(e.cursor);
    e.forget();
    e.settle();
}

/// Where place `at` is after edit `x`. `over`: what is put in right there comes before it.
fn carried(at: usize, x: Rewrite, over: bool) usize {
    if (at < x.start or (at == x.start and !over)) return at;
    if (at < x.end) return x.start + x.with.len;
    return at - (x.end - x.start) + x.with.len;
}

/// Puts `word` in the text as a word of its own, a step of its own to undo: where the cursor is, in Normal after
/// the word it is on, and after a selection.
pub fn insertWord(e: *Editor, word: []const u8) !void {
    e.message.kind = .none;
    e.message.len = 0;
    e.effect = .none;
    if (e.mode == .command) e.closePrompt();
    defer e.keepWhole();
    const d = e.doc;
    // It goes after an indent, as if typed.
    e.auto_indent = null;
    var at = e.cursor;
    if (e.selection()) |r| {
        // Whole lines end with their line break.
        at = if (r.end > r.start and d.byteAt(r.end - 1) == '\n') d.lineRange(d.lineOf(r.end - 1)).end else r.end;
        if (e.mode.selects()) e.endVisual();
    } else if (e.mode == .normal) {
        const end = d.lineRange(d.lineOf(at)).end;
        while (at < end and !motion.blankByte(d.byteAt(at))) at += 1;
    }
    e.breakInsert();
    at = d.ceilBoundary(@min(at, d.len()));
    const own = d.lineRange(d.lineOf(at));
    at = @min(at, own.end);
    const before = at > own.start and !motion.blankByte(d.byteAt(at - 1));
    const behind = at < own.end and !motion.blankByte(d.byteAt(at));
    const made = try std.mem.concat(e.gpa, u8, &.{ if (before) " " else "", word, if (behind) " " else "" });
    defer e.gpa.free(made);
    d.begin(e.cursor);
    {
        defer d.commit() catch unreachable;
        try d.replace(.{ .start = at, .end = at }, made);
        e.anchor = null;
        e.auto_indent = null;
        const end = at + @intFromBool(before) + word.len;
        e.cursor = if (e.mode == .normal) d.floorBoundary(end -| 1) else d.ceilBoundary(end);
    }
    e.insert_start = e.spot(e.cursor);
    e.forget();
    e.settle();
}

/// `raw` as text a document can hold: UTF-8, `\n` line ends, no NUL (a file with one can't be opened
/// again). What it can't hold becomes U+FFFD.
fn clean(gpa: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, raw.len);
    var i: usize = 0;
    while (i < raw.len) {
        // Plain runs in one go.
        var end = i;
        while (end < raw.len and raw[end] < 0x80 and raw[end] != 0 and raw[end] != '\r') end += 1;
        if (end > i) {
            try out.appendSlice(gpa, raw[i..end]);
            i = end;
            continue;
        }
        if (raw[i] == '\r') {
            try out.append(gpa, '\n');
            i += if (i + 1 < raw.len and raw[i + 1] == '\n') 2 else 1;
            continue;
        }
        const n = std.unicode.utf8ByteSequenceLength(raw[i]) catch 0;
        const whole = raw[i] != 0 and n > 0 and i + n <= raw.len and
            if (std.unicode.utf8Decode(raw[i..][0..n])) |_| true else |_| false;
        if (whole) {
            try out.appendSlice(gpa, raw[i..][0..n]);
            i += n;
        } else {
            try out.appendSlice(gpa, "\u{fffd}");
            i += 1;
        }
    }
    return out.toOwnedSlice(gpa);
}

// ── Undo ──

/// One step. False when there was none.
fn undoOne(e: *Editor, back: bool) !bool {
    const d = e.doc;
    const inserting = d.depth > 0;
    if (inserting) try d.commit();
    e.joinable = null;
    e.auto_indent = null;
    const had = if (back) d.canUndo() else d.canRedo();
    if (!had) {
        if (inserting) d.begin(e.cursor);
        e.atEnd(back);
        return false;
    }
    // Where the cursor was before the change, as a line and a place in it.
    var saved: usize = undefined;
    var line_no: usize = undefined;
    var in_line: usize = undefined;
    if (back) {
        saved = (try d.undo()).?;
        line_no = d.lineOf(saved);
        in_line = saved - d.lineStart(line_no);
    } else {
        saved = @min(d.redoCursor().?, d.len());
        line_no = d.lineOf(saved);
        in_line = saved - d.lineStart(line_no);
        // The column is the one before the text changes under the cursor. (A change in the cursor's own
        // line doesn't need it, and finding it reads the line.)
        if (e.want_col == null and d.lineOf(@min(d.redoStart().?, d.len())) != line_no) e.want_col = e.column();
        _ = try d.redo();
        e.cursor = d.floorBoundary(@min(e.cursor, d.len()));
    }
    if (e.mode.selects()) e.endVisual();
    e.anchor = null;
    // Vim: to that place when it is in or beside what changed, else to the first changed line.
    const changed = d.changedSince(d.version - 1).?;
    const last = d.lineCount() - 1;
    if (back or (line_no + 1 >= changed.first and line_no <= @max(changed.end, 1) and line_no <= last)) {
        const r = d.lineRange(line_no);
        e.cursor = d.floorBoundary(@min(r.start + in_line, r.end));
        e.forget();
    } else e.cursor = e.inColumn(@min(changed.first, last));
    e.settle();
    if (inserting) {
        d.begin(e.cursor);
        e.moved = true;
    }
    return true;
}

/// Vim's `g-` and `g+`: to the state made `n` steps later, or earlier below 0, whatever branch it is on.
fn inTime(e: *Editor, n: i64) !void {
    const h = &e.doc.history;
    const way = h.aim(h.inTime(n)).?;
    // Unlike `u`, these keep the column Up and Down go in (Vim).
    const col = e.want_col orelse e.column();
    defer e.want_col = col;
    // Already there: it says so.
    if (way.back + way.on == 0) return e.atEnd(n < 0);
    for (0..way.back) |_| _ = try e.undoOne(true);
    for (0..way.on) |_| {
        e.want_col = col;
        _ = try e.undoOne(false);
    }
}

/// There is nothing to undo or to redo.
fn atEnd(e: *Editor, back: bool) void {
    e.forget();
    e.say(.info, "{s}", .{if (back) "Already at oldest change" else "Already at newest change"});
}

// ── Insert ──

fn insertAt(e: *Editor, at: vim.InsertAt, c: vim.Command) !void {
    const d = e.doc;
    const count = @max(c.count, 1);
    var repeat: Shared.Repeat = .{ .command = c };
    const from = e.cursor;
    if (e.mode.selects()) {
        // Visual `I` and `A`: before and after what is selected.
        repeat.selected = e.extentNow();
        const last = d.lineRange(d.lineOf(@max(e.anchor.?, e.cursor)));
        const span = e.takeSelection();
        e.cursor = if (at == .first_text) span.start else @min(span.end, last.end);
        return e.startInsert(repeat, count, from);
    }
    const r = e.line();
    switch (at) {
        .here => {},
        .first_text => e.cursor = motion.firstText(d, r),
        .after => if (e.cursor < r.end) {
            e.cursor = @min(d.clusterEnd(e.cursor), r.end);
        },
        .line_end => e.cursor = r.end,
        .below, .above => {
            // Up and down from the new line still know the column.
            const want = e.want_col;
            e.startInsert(repeat, count, from);
            try e.openLine(at == .below);
            e.want_col = if (e.auto_indent != null) e.column() else want;
            return;
        },
    }
    e.startInsert(repeat, count, from);
}

/// A new line below or above, with the same indent.
fn openLine(e: *Editor, below: bool) !void {
    const d = e.doc;
    const r = e.line();
    const nl = e.newline();
    const indent = try d.copy(e.gpa, .{ .start = r.start, .end = motion.firstText(d, r) });
    defer e.gpa.free(indent);
    if (below) {
        try d.replace(.{ .start = r.end, .end = r.end }, nl);
        try d.replace(.{ .start = r.end + nl.len, .end = r.end + nl.len }, indent);
        e.cursor = r.end + nl.len + indent.len;
    } else {
        try d.replace(.{ .start = r.start, .end = r.start }, indent);
        try d.replace(.{ .start = r.start + indent.len, .end = r.start + indent.len }, nl);
        e.cursor = r.start + indent.len;
    }
    e.insert_start = e.spot(e.cursor - indent.len);
    e.auto_indent = if (indent.len > 0) e.cursor else null;
}

/// `undo_to`: where undoing it puts the cursor.
fn startInsert(e: *Editor, repeat: Shared.Repeat, count: u32, undo_to: usize) void {
    e.mode = .insert;
    e.anchor = null;
    e.doc.begin(undo_to);
    e.forget();
    e.moved = false;
    e.typed_some = false;
    e.lost = false;
    e.auto_indent = null;
    e.insert_start = e.spot(e.cursor);
    e.insert_count = count;
    e.insert_command = if (e.replaying) null else repeat;
    if (!e.replaying) e.shared.typing.clear();
}

/// Out of Insert: a count types it all again, then the cursor goes back onto a character.
fn finishInsert(e: *Editor) !void {
    const d = e.doc;
    const s = e.shared;
    if (d.depth == 0) d.begin(e.cursor);
    if (e.insert_command) |r| {
        s.repeat = r;
        std.mem.swap(Shared.Typing, &s.typed, &s.typing);
        s.typing.clear();
    }
    const was = e.replaying;
    const count = e.insert_count;
    e.insert_command = null;
    e.insert_count = 1;
    e.replaying = true;
    defer e.replaying = was;
    // On an error the session still ends, with what was typed in it.
    defer {
        const before = e.cursor;
        e.dropIndentNow();
        if (e.cursor == before) e.forget();
        d.commit() catch unreachable;
        e.mode = .normal;
        e.anchor = null;
        if (e.cursor > e.line().start) {
            e.cursor = d.prevBoundary(e.cursor);
            e.forget();
        }
        e.settle();
    }
    if (count > 1 and !e.moved) {
        const opens = if (s.repeat) |r| switch (r.command.what) {
            .insert => |at| at == .below or at == .above,
            else => false,
        } else false;
        var one = s.typed.bytes.items.len + @intFromBool(opens);
        var breaks = opens;
        for (s.typed.keys.items) |k| {
            one += @intFromBool(k == .enter or k == .tab);
            breaks = breaks or k == .enter;
        }
        if (!e.fits(one *| count)) return;
        var work: usize = 0;
        for (1..count) |_| {
            const version = d.version;
            if (opens) try e.edit(.enter);
            try e.play();
            // No round after one that did nothing does anything.
            if (d.version == version) break;
            // A new line copies the indent of the one before, also when it is a megabyte and goes again.
            if (breaks) work += e.cursor - e.line().start;
            // Past the end of what a file holds, or of what undo may keep, however little each round adds.
            if (d.len() > max_text or d.openCost() > d.history.limit or work > 8 * max_text) {
                e.say(.err, "That is too much: it was not repeated as often as asked", .{});
                break;
            }
        }
    }
}

/// Takes the blanks a new line got by itself away again: nothing was typed after them.
fn dropIndentNow(e: *Editor) void {
    const at = e.auto_indent orelse return;
    e.auto_indent = null;
    const r = e.line();
    if (at != e.cursor or e.cursor != r.end) return;
    var from = r.end;
    while (from > r.start and motion.blankByte(e.doc.byteAt(from - 1))) from -= 1;
    // It only takes bytes away; when there is no memory for even that, they stay.
    const own = e.doc.depth == 0;
    if (own) if (e.doc.reopen()) {} else return;
    if (e.doc.replace(.{ .start = from, .end = r.end }, "")) {
        e.cursor = from;
    } else |_| {}
    if (own) e.doc.commit() catch unreachable;
}

/// The cursor moves in Insert: what is typed next is another change (Vim).
fn breakInsert(e: *Editor) void {
    if (e.mode != .insert) return;
    e.joinable = null;
    e.dropIndentNow();
    e.endStep();
    e.lost = true;
}

fn endStep(e: *Editor) void {
    if (e.doc.depth == 0) return;
    // One with nothing in it goes on: undoing it later puts the cursor where Insert began.
    // Repeating is one step, moves and all.
    if (!e.doc.openIsEmpty() and !e.replaying) e.doc.commit() catch unreachable;
    e.moved = true;
}

/// Before an edit in Insert: opens the undo step it belongs to.
fn openStep(e: *Editor, kind: Edits, text: []const u8, whole: bool) void {
    const d = e.doc;
    if (e.shared.vim_keys) {
        if (e.moved) {
            e.moved = false;
            e.insert_count = 1;
            // Ctrl+W and Ctrl+U stop where typing goes on now; not when it went right (Vim).
            const here = e.spot(e.cursor);
            if (here.byte <= e.insert_start.byte or (!whole and !e.typed_some)) e.insert_start = here;
            if (e.lost and e.insert_command != null) {
                e.insert_command = .{ .command = .{ .what = .{ .insert = .here } } };
                e.shared.typing.clear();
            }
            e.lost = false;
        }
        // Neovim's own mapping of Ctrl+W and Ctrl+U: what they take is a step of its own.
        if (whole and d.depth > 0 and !d.openIsEmpty()) d.commit() catch unreachable;
        if (d.depth == 0) d.begin(e.cursor);
        e.typed_some = true;
        return;
    }
    // Another key of the same kind goes on with the last step, up to the next word.
    if (e.joinable) |j| if (j.version == d.version and j.cursor == e.cursor and j.kind == kind and e.anchor == null) {
        const word = kind != .text or text.len == 0 or motion.blankByte(text[0]) or e.cursor == 0 or
            !(motion.blankByte(d.byteAt(e.cursor - 1)) or d.byteAt(e.cursor - 1) == '\n');
        if (word and d.reopen()) return;
    };
    d.begin(e.cursor);
}

fn closeStep(e: *Editor, kind: Edits) void {
    if (e.shared.vim_keys) return;
    if (e.doc.depth == 0) return;
    e.doc.commit() catch unreachable;
    e.joinable = .{ .version = e.doc.version, .cursor = e.cursor, .kind = kind };
}

/// Typed text: in place of the selection, or at the cursor.
fn typed(e: *Editor, t: []const u8) !void {
    const text = if (std.unicode.utf8ValidateSlice(t) and std.mem.findScalar(u8, t, 0) == null) t else try clean(e.gpa, t);
    defer if (text.ptr != t.ptr) e.gpa.free(text);
    if (text.len == 0) return;
    if (!e.fits(text.len)) return;
    e.openStep(.text, text, false);
    defer e.closeStep(.text);
    if (e.insert_command != null) try e.shared.typing.addText(e.shared.gpa, text);
    try e.typeText(text);
}

fn typeText(e: *Editor, text: []const u8) !void {
    const r = e.selection() orelse Range{ .start = e.cursor, .end = e.cursor };
    try e.doc.replace(r, text);
    e.anchor = null;
    e.auto_indent = null;
    // Text that joins what follows (a mark before a mark) puts the cursor after the cluster.
    e.cursor = e.doc.ceilBoundary(r.start + text.len);
    e.forget();
}

/// Does what `s.typed` says once more.
fn play(e: *Editor) !void {
    const t = &e.shared.typed;
    var at: usize = 0;
    for (t.keys.items) |k| switch (k) {
        .text => |n| {
            if (!e.fits(n)) return;
            if (e.doc.depth == 0) e.doc.begin(e.cursor);
            try e.typeText(t.bytes.items[at..][0..n]);
            at += n;
        },
        .move => |m| e.moveInInsert(m.named.?, m.mods),
        else => {
            if (e.doc.depth == 0) e.doc.begin(e.cursor);
            try e.edit(k);
        },
    };
}

/// One key that edits in Insert.
fn editKey(e: *Editor, k: Shared.Typed) !void {
    const kind: Edits = switch (k) {
        .backspace, .word_back, .line_back => .back,
        .delete => .forward,
        else => .text,
    };
    // Enter ends a step with the Vim keys off.
    if (k == .enter) e.joinable = null;
    e.openStep(kind, "", k == .word_back or k == .line_back);
    defer e.closeStep(kind);
    try e.shared.typing.keys.ensureUnusedCapacity(e.shared.gpa, 1);
    const before = e.doc.version;
    try e.edit(k);
    // One that did nothing isn't done again either.
    if (e.insert_command != null and e.doc.version != before) e.shared.typing.keys.appendAssumeCapacity(k);
}

fn edit(e: *Editor, k: Shared.Typed) !void {
    const d = e.doc;
    if (e.selection()) |r| if (k != .enter and k != .tab) {
        try d.replace(r, "");
        e.anchor = null;
        e.cursor = d.floorBoundary(r.start);
        e.forget();
        return;
    };
    switch (k) {
        .text, .move => unreachable,
        .tab => try e.typeText("\t"),
        .enter => {
            if (e.selection()) |s| {
                try d.replace(s, "");
                e.anchor = null;
                e.cursor = d.floorBoundary(s.start);
            }
            const r = e.line();
            const indent = try d.copy(e.gpa, .{ .start = r.start, .end = @min(e.cursor, motion.firstText(d, r)) });
            defer e.gpa.free(indent);
            const nl = e.newline();
            if (!e.fits(indent.len + nl.len)) return;
            var from = e.cursor;
            var to = e.cursor;
            // Blanks after the cursor go, and an indent nothing was typed after.
            to = motion.blanksEnd(d, to, r.end);
            if (e.auto_indent == e.cursor) from -= indent.len;
            e.auto_indent = null;
            try d.replace(.{ .start = from, .end = to }, nl);
            try d.replace(.{ .start = from + nl.len, .end = from + nl.len }, indent);
            e.cursor = from + nl.len + indent.len;
            if (indent.len > 0) e.auto_indent = e.cursor;
            e.forget();
            // The column after an indent stays the one for Up and Down, even when the indent goes (Vim).
            if (indent.len > 0) e.want_col = indent.len;
        },
        .backspace, .word_back, .line_back => {
            if (e.cursor == 0) return;
            const from = switch (k) {
                .word_back => e.wordBefore(),
                .line_back => blk: {
                    const r = e.line();
                    if (e.cursor == r.start) break :blk d.prevBoundary(e.cursor);
                    // The indent stays.
                    const text = motion.firstText(d, r);
                    const from = if (text < e.cursor) text else r.start;
                    break :blk @max(from, e.insertStop());
                },
                else => d.prevBoundary(e.cursor),
            };
            const in_indent = k == .backspace and e.auto_indent == e.cursor and from > e.line().start;
            try d.replace(.{ .start = from, .end = e.cursor }, "");
            e.cursor = d.floorBoundary(from);
            // What is left of an indent still goes with it.
            e.auto_indent = if (in_indent) e.cursor else null;
            if (k != .backspace) {
                const here = e.spot(e.cursor);
                if (here.line != e.insert_start.line or here.byte < e.insert_start.byte) e.insert_start = here;
            }
            e.forget();
        },
        .delete => {
            e.auto_indent = null;
            if (e.cursor >= d.len()) return;
            const to = d.clusterEnd(e.cursor);
            try d.replace(.{ .start = e.cursor, .end = to }, "");
            e.auto_indent = null;
            e.cursor = d.floorBoundary(e.cursor);
            e.forget();
        },
    }
}

/// Where Insert began, when that is before the cursor in its line: Ctrl+W and Ctrl+U stop there.
fn insertStop(e: *const Editor) usize {
    const here = e.spot(e.cursor);
    if (!e.shared.vim_keys or e.insert_start.line != here.line or e.insert_start.byte >= here.byte) return 0;
    // The text there may have changed since: never inside a character.
    return e.doc.floorBoundary(e.cursor - here.byte + e.insert_start.byte);
}

/// Where Ctrl+W deletes back to.
fn wordBefore(e: *Editor) usize {
    const d = e.doc;
    const r = e.line();
    if (e.cursor == r.start) return d.prevBoundary(e.cursor);
    var at = e.cursor;
    const stop = @max(r.start, e.insertStop());
    while (at > stop and motion.blankByte(d.byteAt(at - 1))) at -= 1;
    if (at == stop) return at;
    const c = motion.classOf(motion.charAt(d, d.prevBoundary(at)), false);
    while (at > stop) {
        const p = d.prevBoundary(at);
        if (motion.classOf(motion.charAt(d, p), false) != c) break;
        at = p;
    }
    return at;
}

fn insertKey(e: *Editor, k: Key) !void {
    const ctrl = k.mods.ctrl;
    if (k.mods.alt or k.mods.super) return;
    const n = k.named orelse {
        if (!ctrl) return;
        switch (k.char) {
            's' => e.effect = .{ .save = .{} },
            'c' => if (e.selection()) |r| try e.copyRange(r) else if (e.shared.vim_keys) try e.finishInsert(),
            'x' => if (e.selection()) |r| {
                try e.copyRange(r);
                try e.editKey(.delete);
            },
            'v' => e.effect = .{ .paste = .{ .how = .here } },
            'a' => e.selectAll(),
            'z' => _ = try e.undoOne(!k.mods.shift),
            'y' => _ = try e.undoOne(false),
            'w' => if (e.shared.vim_keys) try e.editKey(.word_back),
            'u' => if (e.shared.vim_keys) try e.editKey(.line_back),
            'h' => if (e.shared.vim_keys) try e.editKey(.backspace),
            '[' => if (e.shared.vim_keys) try e.finishInsert(),
            'f' => if (!e.shared.vim_keys) e.openPrompt(.forward),
            'g' => if (!e.shared.vim_keys) {
                // First, as an indent that goes moves what is after it.
                e.breakInsert();
                if (e.go(.{ .search_next = .{ .reverse = k.mods.shift } }, 1, null)) |w| e.showFound(w.at);
            },
            else => {},
        }
        return;
    };
    switch (n) {
        .escape => if (e.shared.vim_keys) try e.finishInsert() else {
            e.anchor = null;
            e.shared.marked = false;
        },
        .enter => try e.editKey(.enter),
        .tab => try e.editKey(.tab),
        .backspace => try e.editKey(if (ctrl) .word_back else .backspace),
        .delete => if (ctrl and e.selection() == null) {
            // To the next word, at least one character.
            const w = e.wordMove(true);
            if (w == e.cursor) return;
            e.anchor = e.cursor;
            e.cursor = w;
            try e.editKey(.delete);
        } else try e.editKey(.delete),
        .f1 => {},
        else => {
            const before = e.cursor;
            const want = e.want_col;
            if (e.insert_command != null) try e.shared.typing.keys.ensureUnusedCapacity(e.shared.gpa, 1);
            e.moveInInsert(n, k.mods);
            if (e.insert_command != null and (e.cursor != before or e.want_col != want)) e.shared.typing.keys.appendAssumeCapacity(.{ .move = k });
        },
    }
}

fn copyRange(e: *Editor, r: Range) !void {
    try e.keep(.{ .start = r.start, .end = r.end, .lines = false }, .yank, '+');
}

/// Selects a match found with the Vim keys off, so it is seen and typing replaces it.
fn showFound(e: *Editor, at: usize) void {
    e.breakInsert();
    e.anchor = at;
    e.cursor = e.doc.ceilBoundary(@min(at + e.shared.needle.items.len, e.doc.len()));
    e.forget();
}

/// Ctrl and an arrow: the start of a word (Kate).
fn wordMove(e: *Editor, forward: bool) usize {
    var w: motion.Walk = .init(e.doc, e.cursor);
    _ = if (forward) motion.wordForward(&w, 1, false, false) else motion.wordBack(&w, 1, false, false);
    return w.at;
}

fn moveInInsert(e: *Editor, n: input_mod.Named, mods: input_mod.Mods) void {
    const d = e.doc;
    const sel = e.selection();
    if (e.shared.vim_keys and !mods.shift and !mods.ctrl and sel == null) {
        // One that can't move is nothing at all.
        const r = e.line();
        const here = d.lineOf(e.cursor);
        if (switch (n) {
            .left => e.cursor == r.start,
            .right => e.cursor == r.end,
            .up, .page_up => here == 0,
            .down, .page_down => here + 1 == d.lineCount(),
            else => false,
        }) return;
    }
    e.joinable = null;
    if (e.want_col == null and (n == .up or n == .down or n == .page_up or n == .page_down)) e.want_col = e.column();
    switch (n) {
        // Within the line its indent stays (Vim).
        .left, .right, .home, .end => e.auto_indent = null,
        else => e.dropIndentNow(),
    }
    e.endStep();
    defer e.dropEmpty();
    if (mods.shift) {
        if (e.anchor == null) e.anchor = e.cursor;
    } else {
        e.anchor = null;
        // Left and right leave a selection at its edge.
        if (sel) |s| if (!mods.ctrl and (n == .left or n == .right)) {
            e.cursor = if (n == .left) s.start else s.end;
            e.forget();
            return;
        };
    }
    const r = e.line();
    const by_rows = !e.shared.vim_keys and e.rows != null;
    switch (n) {
        .left => {
            if (mods.ctrl) {
                e.cursor = e.wordMove(false);
            } else if (e.cursor > r.start or (!e.shared.vim_keys and e.cursor > 0)) {
                e.cursor = d.prevBoundary(e.cursor);
            } else return;
            e.forget();
        },
        .right => {
            if (mods.ctrl) {
                e.cursor = e.wordMove(true);
            } else if (e.cursor < r.end or (!e.shared.vim_keys and e.cursor < d.len())) {
                e.cursor = d.clusterEnd(e.cursor);
            } else return;
            e.forget();
        },
        .up, .down, .page_up, .page_down => {
            const page: isize = @intCast(@max(e.view_rows, 1));
            const by: isize = switch (n) {
                .up => -1,
                .down => 1,
                .page_up => -page,
                else => page,
            };
            if (by_rows) {
                const rows = e.rows.?;
                const at = rows.move(rows.ctx, e.cursor, by, &e.want_x);
                // From the first row up, and the last one down, to the text's end (VS Code).
                e.cursor = if (at != e.cursor) at else if (by < 0) 0 else d.len();
                e.want_col = null;
            } else e.vertical(by, n == .page_up or n == .page_down);
        },
        .home => {
            e.cursor = if (mods.ctrl) 0 else if (by_rows) e.rows.?.edge(e.rows.?.ctx, e.cursor, false) else r.start;
            e.forget();
        },
        .end => {
            e.cursor = if (mods.ctrl) d.len() else if (by_rows) e.rows.?.edge(e.rows.?.ctx, e.cursor, true) else r.end;
            e.forget();
            if (!mods.ctrl and !by_rows) e.want_col = std.math.maxInt(usize);
        },
        else => unreachable,
    }
}

// ── The `:` and `/` line ──

fn openPrompt(e: *Editor, p: Prompt) void {
    if (p == .ex and e.mode.selects()) {
        e.endVisual();
        e.settle();
    }
    if (e.mode == .insert) e.breakInsert();
    e.before_prompt = e.mode;
    e.mode = .command;
    e.prompt = p;
    e.search_op = null;
    e.search_count = 1;
    e.preview = null;
    e.command.clearRetainingCapacity();
}

/// Closes the line. Nothing it showed stays.
fn closePrompt(e: *Editor) void {
    e.mode = e.before_prompt;
    e.preview = null;
}

fn promptKey(e: *Editor, k: Key) !void {
    const n = k.named orelse {
        if (k.mods.alt or k.mods.super or !k.mods.ctrl) return;
        switch (k.char) {
            'c', '[' => e.closePrompt(),
            'v' => e.effect = .{ .paste = .{ .how = .here } },
            'u' => {
                e.command.clearRetainingCapacity();
                e.lookAhead();
            },
            'w' => {
                var i = e.command.items.len;
                while (i > 0 and e.command.items[i - 1] == ' ') i -= 1;
                while (i > 0 and e.command.items[i - 1] != ' ') i -= 1;
                e.command.shrinkRetainingCapacity(i);
                e.lookAhead();
            },
            else => {},
        }
        return;
    };
    switch (n) {
        .escape => e.closePrompt(),
        .backspace => if (e.command.items.len == 0) {
            e.closePrompt();
        } else {
            // One character, not one byte.
            var i = e.command.items.len - 1;
            while (i > 0 and e.command.items[i] & 0xc0 == 0x80) i -= 1;
            e.command.shrinkRetainingCapacity(i);
            e.lookAhead();
        },
        .enter => {
            const p = e.prompt;
            e.closePrompt();
            if (p == .ex) e.effect = e.execute(e.command.items) else try e.searchTyped(p == .forward);
        },
        else => {},
    }
}

fn searchTyped(e: *Editor, forward: bool) !void {
    const s = e.shared;
    if (e.command.items.len > 0) {
        s.needle.clearRetainingCapacity();
        try s.needle.appendSlice(s.gpa, e.command.items);
        s.whole_word = false;
    }
    if (s.needle.items.len == 0) return;
    s.forward = forward;
    s.marked = true;
    const m: vim.Motion = .{ .search_typed = .{ .forward = forward } };
    if (e.search_op) |op| {
        e.search_op = null;
        return e.operate(.{
            .count = op.count,
            .register = op.register,
            .what = .{ .operate = .{ .op = op.op, .target = .{ .motion = m } } },
        }, op.op, .{ .motion = m });
    }
    const count = e.search_count;
    e.search_count = 1;
    const w = e.go(m, count, null) orelse return e.forget();
    if (e.mode == .insert) e.showFound(w.at) else e.arrive(w);
}

/// Runs a `:` command line (without the `:`).
fn execute(e: *Editor, typed_line: []const u8) Effect {
    const cmd = std.mem.trimStart(u8, std.mem.trim(u8, typed_line, " \t"), ": \t");
    if (cmd.len == 0) return .none;
    if (std.mem.findNone(u8, cmd, "0123456789") == null) {
        // `:12` goes to line 12, one past the end to the last.
        const n = std.fmt.parseInt(usize, cmd, 10) catch std.math.maxInt(usize);
        e.cursor = e.firstText(@min(@max(n, 1), e.doc.lineCount()) - 1);
        e.forget();
        return .none;
    }
    var name_end: usize = 0;
    while (name_end < cmd.len and std.ascii.isAlphabetic(cmd[name_end])) name_end += 1;
    const name = cmd[0..name_end];
    const bang = name_end < cmd.len and cmd[name_end] == '!';
    const rest = std.mem.trim(u8, cmd[name_end + @intFromBool(bang) ..], " \t");

    for (app_commands) |c| if (abbrev(name, c.short, c.full)) {
        if (rest.len > 0 and !c.takes) {
            e.say(.err, "E488: Trailing characters: {s}", .{rest});
            return .none;
        }
        return .{ .command = .{ .name = c.name, .force = bang, .argument = rest } };
    };
    const Ex = enum { write, quit, wq, xit, unmark };
    const ex: Ex = if (abbrev(name, "w", "write"))
        .write
    else if (abbrev(name, "q", "quit") or abbrev(name, "bd", "bdelete") or abbrev(name, "clo", "close"))
        .quit
    else if (std.mem.eql(u8, name, "wq"))
        .wq
    else if (abbrev(name, "x", "xit") or abbrev(name, "exi", "exit"))
        .xit
    else if (abbrev(name, "noh", "nohlsearch"))
        .unmark
    else {
        e.say(.err, "E492: Not an editor command: {s}", .{cmd});
        return .none;
    };
    if (rest.len > 0) {
        if (ex == .quit or ex == .unmark) {
            e.say(.err, "E488: Trailing characters: {s}", .{rest});
            return .none;
        }
        return .{ .save = .{ .force = bang, .then_quit = ex != .write, .to = rest } };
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
        .unmark => {
            e.shared.marked = false;
            return .none;
        },
    }
}

/// The app's own commands. Vim's names where it has them, else the ones of the approved design.
const app_commands = [_]struct { short: []const u8, full: []const u8, name: Command.Name, takes: bool = false }{
    .{ .short = "wa", .full = "wall", .name = .write_all },
    .{ .short = "qa", .full = "qall", .name = .quit_all },
    .{ .short = "wqa", .full = "wqall", .name = .write_quit_all },
    .{ .short = "xa", .full = "xall", .name = .write_quit_all },
    .{ .short = "e", .full = "edit", .name = .edit, .takes = true },
    .{ .short = "new", .full = "new", .name = .new, .takes = true },
    .{ .short = "ene", .full = "enew", .name = .new },
    .{ .short = "tabnew", .full = "tabnew", .name = .new, .takes = true },
    .{ .short = "bn", .full = "bnext", .name = .next },
    .{ .short = "bp", .full = "bprevious", .name = .previous },
    .{ .short = "bN", .full = "bNext", .name = .previous },
    .{ .short = "rename", .full = "rename", .name = .rename, .takes = true },
    .{ .short = "trash", .full = "trash", .name = .trash },
    .{ .short = "export", .full = "export", .name = .@"export", .takes = true },
    .{ .short = "font", .full = "font", .name = .font, .takes = true },
    .{ .short = "colo", .full = "colorscheme", .name = .theme, .takes = true },
    .{ .short = "Z", .full = "Zen", .name = .zen },
    .{ .short = "Ex", .full = "Explore", .name = .explore },
    .{ .short = "Files", .full = "Files", .name = .files },
    .{ .short = "ta", .full = "tag", .name = .tag, .takes = true },
    .{ .short = "h", .full = "help", .name = .help },
    .{ .short = "se", .full = "set", .name = .set, .takes = true },
};

/// `name` is `full` or a shortening of it at least as long as `short` (`:wri` for `:write`).
fn abbrev(name: []const u8, short: []const u8, full: []const u8) bool {
    return name.len >= short.len and name.len <= full.len and std.mem.startsWith(u8, full, name);
}
