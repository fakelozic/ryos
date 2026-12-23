//! A text document: its bytes, its lines, edits grouped for undo, and which state is on disk.
//!
//! Offsets are bytes from the start of the text (after any BOM). A line's range leaves out its
//! line ending (`\n`, or `\r\n`). Edits land on grapheme boundaries; the document doesn't
//! enforce that, the editor does, using `nextBoundary`/`prevBoundary`.
//!
//! Inside (PLAN.md §3, "Text, layout and fonts"):
//!   - The bytes are a gap buffer: one allocation with a hole at the last edit. Typing moves
//!     nothing but the bytes between the old and the new edit point.
//!   - Line starts are kept the same way: starts before the hole are offsets from the text's
//!     start, those after it offsets from its end. An edit changes only the starts it touches;
//!     nothing is rescanned.
//!   - Undo keeps each edit's removed and inserted bytes, grouped (`begin`/`commit`). Typing
//!     inside a group extends one edit instead of adding one per key.
//!   - Every change is logged by version, so a view can ask which lines changed (`changedSince`).
//!   - Every fallible step (memory) runs before the text changes: an error leaves the document
//!     as it was.

const std = @import("std");
const grapheme = @import("grapheme.zig");

const Document = @This();

pub const Range = grapheme.Range;

pub const LineEnding = enum { lf, crlf };

/// One edit as undo keeps it: `removed` was at `start`, `inserted` bytes replaced it.
const Edit = struct {
    start: usize,
    removed: std.ArrayList(u8) = .empty,
    inserted: std.ArrayList(u8) = .empty,

    fn deinit(e: *Edit, gpa: std.mem.Allocator) void {
        e.removed.deinit(gpa);
        e.inserted.deinit(gpa);
    }
};
const Group = struct {
    edits: std.ArrayList(Edit) = .empty,
    before: u64,
    after: u64,
    cursor: usize,
    /// `bom` before and after it: undoing brings back what the file had.
    bom: [2]bool,
    /// The memory it holds, counted when it is committed (it doesn't change after).
    cost: usize = 0,

    fn measure(g: *const Group) usize {
        var n: usize = @sizeOf(Group) + g.edits.capacity * @sizeOf(Edit);
        for (g.edits.items) |*e| n += e.removed.capacity + e.inserted.capacity;
        return n;
    }
};

/// How much memory undo and redo history may hold before the oldest steps go, as Emacs's
/// `undo-strong-limit` does (review F1-final 4). A day of writing holds about 1 MB, so it is
/// for huge pastes and replacements. The newest step always stays, however big.
pub const history_limit_default: usize = 64 << 20;

/// Which lines changed between two versions: lines before `first` are as they were, and line
/// `i >= end` is the line that was `i - delta`. Lines `first` to `end` are new or changed.
/// Nothing changed: `first == end == lineCount()` and `delta == 0`.
pub const Changes = struct {
    first: usize,
    end: usize,
    delta: isize,

    /// `a` then `b` (whose numbers are after `a`) as one.
    fn then(a: Changes, b: Changes) Changes {
        const a_end: isize = @as(isize, @intCast(a.end)) + b.delta;
        return .{
            .first = @min(a.first, b.first),
            .end = @max(b.end, @as(usize, @intCast(@max(a_end, 0)))),
            .delta = a.delta + b.delta,
        };
    }
};

/// How many past changes `changedSince` can answer for.
const log_len = 64;

gpa: std.mem.Allocator,
/// The gap buffer: text is `buf[0..gap_start] ++ buf[gap_end..]`.
buf: []u8 = &.{},
gap_start: usize = 0,
gap_end: usize = 0,
/// Line starts with a hole like `buf`'s: `ls[0..ls_start]` are offsets from the text's start,
/// `ls[ls_end..]` offsets from its end. There is always at least one line (starting at 0).
ls: []usize = &.{},
ls_start: usize = 0,
ls_end: usize = 0,
/// Which content this is. Each new edit makes a new state; undo and redo return to earlier ones,
/// so a document undone back to what is on disk is clean again.
state: u64 = 0,
/// Counts every change, undo and redo included; never goes back. For caches.
version: u64 = 0,
/// The state that is on disk, or null when none is (a new file, or the disk one was replaced).
saved_state: ?u64 = 0,
/// What Enter inserts: the file's own line ending (the most common one when they're mixed).
line_ending: LineEnding = .lf,
/// The file began with a UTF-8 byte order mark. It isn't part of the text; saving puts it back.
bom: bool = false,
undo_stack: std.ArrayList(Group) = .empty,
redo_stack: std.ArrayList(Group) = .empty,
/// What the groups in both stacks hold (their `cost`s).
history_bytes: usize = 0,
history_limit: usize = history_limit_default,
/// Nesting of `begin`/`commit`; edits made while > 0 join `open`.
depth: u32 = 0,
open: ?Group = null,
next_state: u64 = 1,
/// The last `log_len` changes; entry `v % log_len` made version `v`.
log: [log_len]Changes = undefined,

/// A document holding a copy of `file` (a whole file as read from disk).
pub fn init(gpa: std.mem.Allocator, file: []const u8) !Document {
    var d: Document = .{ .gpa = gpa };
    errdefer d.deinit();
    var body = file;
    if (std.mem.startsWith(u8, body, "\xEF\xBB\xBF")) {
        d.bom = true;
        body = body[3..];
    }
    const gap = 4096 + body.len / 16;
    d.buf = try gpa.alloc(u8, body.len + gap);
    @memcpy(d.buf[0..body.len], body);
    d.gap_start = body.len;
    d.gap_end = d.buf.len;

    const lf = std.mem.countScalar(u8, body, '\n');
    const crlf = std.mem.count(u8, body, "\r\n");
    d.line_ending = if (crlf * 2 > lf) .crlf else .lf;
    d.ls = try gpa.alloc(usize, lf + 1 + 256);
    d.ls[0] = 0;
    var n: usize = 1;
    var at: usize = 0;
    while (std.mem.findScalarPos(u8, body, at, '\n')) |i| : (n += 1) {
        d.ls[n] = i + 1;
        at = i + 1;
    }
    d.ls_start = n;
    d.ls_end = d.ls.len;
    return d;
}

pub fn deinit(d: *Document) void {
    for (d.undo_stack.items) |*g| freeGroup(d.gpa, g);
    for (d.redo_stack.items) |*g| freeGroup(d.gpa, g);
    if (d.open) |*g| freeGroup(d.gpa, g);
    d.undo_stack.deinit(d.gpa);
    d.redo_stack.deinit(d.gpa);
    d.gpa.free(d.buf);
    d.gpa.free(d.ls);
    d.* = undefined;
}

/// Bytes of text (without the BOM).
pub fn len(d: *const Document) usize {
    return d.buf.len - (d.gap_end - d.gap_start);
}

/// Lines; an empty document and a text ending in a line ending both end with an empty line.
pub fn lineCount(d: *const Document) usize {
    return d.ls.len - (d.ls_end - d.ls_start);
}

/// Where line `line` starts.
pub fn lineStart(d: *const Document, line: usize) usize {
    if (line < d.ls_start) return d.ls[line];
    return d.len() - d.ls[line + (d.ls_end - d.ls_start)];
}

/// Line `line`'s text, without its line ending.
pub fn lineRange(d: *const Document, line: usize) Range {
    const start = d.lineStart(line);
    if (line + 1 >= d.lineCount()) return .{ .start = start, .end = d.len() };
    var end = d.lineStart(line + 1) - 1;
    if (end > start and d.byteAt(end - 1) == '\r') end -= 1;
    return .{ .start = start, .end = end };
}

/// The line `offset` is on (an offset at a line's end belongs to that line).
pub fn lineOf(d: *const Document, offset: usize) usize {
    var lo: usize = 0;
    var hi: usize = d.lineCount();
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (d.lineStart(mid) <= offset) lo = mid else hi = mid;
    }
    return lo;
}

/// The bytes in `r`, as at most two pieces (a gap buffer has two); join them to read across.
pub fn bytes(d: *const Document, r: Range) [2][]const u8 {
    std.debug.assert(r.start <= r.end and r.end <= d.len());
    const gap = d.gap_end - d.gap_start;
    if (r.end <= d.gap_start) return .{ d.buf[r.start..r.end], &.{} };
    if (r.start >= d.gap_start) return .{ d.buf[r.start + gap .. r.end + gap], &.{} };
    return .{ d.buf[r.start..d.gap_start], d.buf[d.gap_end .. r.end + gap] };
}

/// The bytes in `r` in one piece, for drawing. Moves the gap out of `r` (to its nearer side)
/// when it is inside, which changes no content and no version. The slice stays valid until
/// the next edit, undo, redo or `slice`.
pub fn slice(d: *Document, r: Range) []const u8 {
    std.debug.assert(r.start <= r.end and r.end <= d.len());
    if (r.start < d.gap_start and d.gap_start < r.end) {
        if (d.gap_start - r.start <= r.end - d.gap_start) d.moveGap(r.start) else d.moveGap(r.end);
    }
    return d.bytes(r)[0];
}

/// A copy of the bytes in `r`, owned by the caller.
pub fn copy(d: *const Document, gpa: std.mem.Allocator, r: Range) ![]u8 {
    const parts = d.bytes(r);
    return std.mem.concat(gpa, u8, &parts);
}

pub fn byteAt(d: *const Document, offset: usize) u8 {
    return if (offset < d.gap_start) d.buf[offset] else d.buf[offset + (d.gap_end - d.gap_start)];
}

/// Opens an undo group: every edit until the matching `commit` undoes as one. `cursor` is where
/// the cursor goes back to when the group is undone. Groups nest; only the outermost counts.
pub fn begin(d: *Document, cursor: usize) void {
    if (d.depth == 0) d.open = .{ .before = d.state, .after = d.state, .cursor = cursor, .bom = .{ d.bom, d.bom } };
    d.depth += 1;
}

/// Whether the file has a byte mark, as a part of the open group. Without edits in the group it can't be
/// undone, and the text counts as changed.
pub fn setBom(d: *Document, bom: bool) void {
    std.debug.assert(d.depth > 0);
    if (d.bom == bom) return;
    d.bom = bom;
    if (d.open.?.edits.items.len == 0) d.markLost();
}

/// Closes the group `begin` opened. A group with no edits leaves no undo step.
pub fn commit(d: *Document) !void {
    std.debug.assert(d.depth > 0);
    d.depth -= 1;
    if (d.depth > 0) return;
    var g = d.open.?;
    d.open = null;
    if (g.edits.items.len == 0) {
        g.edits.deinit(d.gpa);
        return;
    }
    g.bom[1] = d.bom;
    // `replace` made room for it.
    g.cost = g.measure();
    d.undo_stack.appendAssumeCapacity(g);
    d.history_bytes += g.cost;
    if (d.history_bytes > d.history_limit) d.forgetOldest();
}

/// Drops the oldest undo steps until history is down to three quarters of the limit: in a
/// batch, so a long session over the limit moves the stack once per many steps, not each time.
fn forgetOldest(d: *Document) void {
    const goal = d.history_limit / 4 * 3;
    const groups = d.undo_stack.items;
    var n: usize = 0;
    // The redo stack is empty here (a new edit cleared it), so this is all of history.
    while (n + 1 < groups.len and d.history_bytes > goal) : (n += 1) {
        d.history_bytes -= groups[n].cost;
        freeGroup(d.gpa, &groups[n]);
    }
    d.undo_stack.replaceRangeAssumeCapacity(0, n, &.{});
}

/// The memory the edits of the open group take, without their texts.
pub fn openCost(d: *const Document) usize {
    return if (d.open) |g| g.edits.items.len * @sizeOf(Edit) else 0;
}

/// Replaces the bytes in `r` with `with`. Outside a group it is a group of its own. On error
/// nothing changed.
pub fn replace(d: *Document, r: Range, with: []const u8) !void {
    std.debug.assert(r.start <= r.end and r.end <= d.len());
    if (r.len() == 0 and with.len == 0) return;
    const own = d.depth == 0;
    if (own) d.begin(r.start);
    defer if (own) d.commit() catch unreachable;
    // Everything that can fail, before anything changes.
    try d.undo_stack.ensureUnusedCapacity(d.gpa, 1);
    try d.reserve(with.len, std.mem.countScalar(u8, with, '\n'));
    try d.record(r, with);

    for (d.redo_stack.items) |*g| {
        d.history_bytes -= g.cost;
        freeGroup(d.gpa, g);
    }
    d.redo_stack.clearRetainingCapacity();
    const changes = d.apply(r.start, r.len(), with);
    d.state = d.next_state;
    d.next_state += 1;
    d.open.?.after = d.state;
    d.logChange(changes);
}

/// Undoes the last group. Returns where the cursor goes, or null when there's nothing to undo.
pub fn undo(d: *Document) !?usize {
    std.debug.assert(d.depth == 0);
    const last = d.undo_stack.items.len;
    if (last == 0) return null;
    const g = &d.undo_stack.items[last - 1];
    try d.redo_stack.ensureUnusedCapacity(d.gpa, 1);
    try d.reserveFor(g, .undo);
    var changes: ?Changes = null;
    var i = g.edits.items.len;
    while (i > 0) {
        i -= 1;
        const e = &g.edits.items[i];
        const c = d.apply(e.start, e.inserted.items.len, e.removed.items);
        changes = if (changes) |a| a.then(c) else c;
    }
    d.state = g.before;
    d.bom = g.bom[0];
    d.logChange(changes.?);
    const cursor = g.cursor;
    d.redo_stack.appendAssumeCapacity(d.undo_stack.pop().?);
    return @min(cursor, d.len());
}

/// Redoes the last undone group. Returns where the cursor goes (where its first edit was), or
/// null when there's nothing to redo.
pub fn redo(d: *Document) !?usize {
    std.debug.assert(d.depth == 0);
    const last = d.redo_stack.items.len;
    if (last == 0) return null;
    const g = &d.redo_stack.items[last - 1];
    try d.undo_stack.ensureUnusedCapacity(d.gpa, 1);
    try d.reserveFor(g, .redo);
    var changes: ?Changes = null;
    for (g.edits.items) |*e| {
        const c = d.apply(e.start, e.removed.items.len, e.inserted.items);
        changes = if (changes) |a| a.then(c) else c;
    }
    // Where the change began, as Vim has it.
    const at = g.edits.items[0].start;
    d.state = g.after;
    d.bom = g.bom[1];
    d.logChange(changes.?);
    d.undo_stack.appendAssumeCapacity(d.redo_stack.pop().?);
    return @min(at, d.len());
}

/// The document differs from what is on disk.
pub fn dirty(d: *const Document) bool {
    return d.saved_state != d.state;
}

/// State `state` is now on disk (the app calls this after a save that wrote exactly it).
pub fn markSaved(d: *Document, state: u64) void {
    d.saved_state = state;
}

/// No text of this document is on disk any more: it counts as changed until it is saved.
pub fn markLost(d: *Document) void {
    d.saved_state = null;
}

/// Opens the last undo step again, so the next edits join it. Its end is `commit`, as after `begin`.
/// False (and nothing is open) when there is none to go on with: something was undone, or the step
/// isn't what made this content.
pub fn reopen(d: *Document) bool {
    if (d.depth > 0 or d.redo_stack.items.len > 0) return false;
    const n = d.undo_stack.items.len;
    if (n == 0 or d.undo_stack.items[n - 1].after != d.state) return false;
    var g = d.undo_stack.pop().?;
    d.history_bytes -= g.cost;
    g.cost = 0;
    d.open = g;
    d.depth = 1;
    return true;
}

/// An undo step is open and nothing was done in it yet.
pub fn openIsEmpty(d: *const Document) bool {
    return if (d.open) |g| g.edits.items.len == 0 else false;
}

/// Where the cursor was before the change `redo` would make again.
pub fn redoCursor(d: *const Document) ?usize {
    const n = d.redo_stack.items.len;
    return if (n == 0) null else d.redo_stack.items[n - 1].cursor;
}

/// Where the change `redo` would make again begins.
pub fn redoStart(d: *const Document) ?usize {
    const n = d.redo_stack.items.len;
    return if (n == 0) null else d.redo_stack.items[n - 1].edits.items[0].start;
}

/// Undo groups that `undo` can still take back.
pub fn canUndo(d: *const Document) bool {
    return d.undo_stack.items.len > 0;
}

/// Undone groups that `redo` can bring back.
pub fn canRedo(d: *const Document) bool {
    return d.redo_stack.items.len > 0;
}

/// Which lines changed since `version` (a value of `version` the caller kept). Null when that
/// is too long ago to tell (more than 64 changes, or a version this document never had): then
/// treat every line as changed.
pub fn changedSince(d: *const Document, version: u64) ?Changes {
    if (version > d.version) return null;
    if (version == d.version) return .{ .first = d.lineCount(), .end = d.lineCount(), .delta = 0 };
    if (d.version - version > log_len) return null;
    var c = d.log[(version + 1) % log_len];
    var v = version + 2;
    while (v <= d.version) : (v += 1) c = c.then(d.log[v % log_len]);
    return c;
}

/// The next grapheme boundary after `offset` (or the end).
pub fn nextBoundary(d: *const Document, offset: usize) usize {
    return grapheme.next(d, offset);
}

/// The end of the grapheme cluster that starts at `offset`, which must be a boundary (the
/// cursor, a line's start, the end of the cluster before): `nextBoundary` without looking back,
/// so walking a line cluster by cluster is one pass over it.
pub fn clusterEnd(d: *const Document, offset: usize) usize {
    return grapheme.after(d, offset);
}

/// The grapheme boundary before `offset` (or 0).
pub fn prevBoundary(d: *const Document, offset: usize) usize {
    return grapheme.prev(d, offset);
}

/// The last grapheme boundary at or before `offset`: where a click at `offset` puts a cursor.
pub fn floorBoundary(d: *const Document, offset: usize) usize {
    return grapheme.floor(d, offset);
}

/// The first grapheme boundary at or after `offset`.
pub fn ceilBoundary(d: *const Document, offset: usize) usize {
    const f = grapheme.floor(d, offset);
    return if (f >= offset) f else grapheme.next(d, f);
}

/// Whether a cursor may sit at `offset`: never inside a character, a cluster or a CR LF.
pub fn isBoundary(d: *const Document, offset: usize) bool {
    return grapheme.isBoundary(d, offset);
}

/// How many ASCII bytes `r` begins with, or at least that many when it is in two pieces.
pub fn asciiRun(d: *const Document, r: Range) usize {
    const piece = d.bytes(r)[0];
    const n = 32;
    var i: usize = 0;
    while (i + n <= piece.len) : (i += n) {
        const v: @Vector(n, u8) = piece[i..][0..n].*;
        if (@reduce(.Or, v) >= 0x80) break;
    }
    while (i < piece.len and piece[i] < 0x80) i += 1;
    return i;
}

/// The grapheme clusters of `r` in order, each as its byte range. `r` starts on a boundary.
pub fn clusters(d: *const Document, r: Range) Clusters {
    return .{ .doc = d, .at = r.start, .end = r.end };
}

pub const Clusters = struct {
    doc: *const Document,
    at: usize,
    end: usize,

    pub fn next(it: *Clusters) ?Range {
        if (it.at >= it.end) return null;
        const start = it.at;
        it.at = @min(it.doc.clusterEnd(start), it.end);
        return .{ .start = start, .end = it.at };
    }
};

// ── Inside ──

/// Room for `bytes_in` more bytes and `lines_in` more line starts.
fn reserve(d: *Document, bytes_in: usize, lines_in: usize) !void {
    if (d.gap_end - d.gap_start < bytes_in) {
        const n = d.len();
        const cap = n + bytes_in + 4096 + n / 2;
        const new = try d.gpa.alloc(u8, cap);
        const tail = d.buf.len - d.gap_end;
        @memcpy(new[0..d.gap_start], d.buf[0..d.gap_start]);
        @memcpy(new[cap - tail ..], d.buf[d.gap_end..]);
        d.gpa.free(d.buf);
        d.buf = new;
        d.gap_end = cap - tail;
    }
    if (d.ls_end - d.ls_start < lines_in) {
        const n = d.lineCount();
        const cap = n + lines_in + 256 + n / 2;
        const new = try d.gpa.alloc(usize, cap);
        const tail = d.ls.len - d.ls_end;
        @memcpy(new[0..d.ls_start], d.ls[0..d.ls_start]);
        @memcpy(new[cap - tail ..], d.ls[d.ls_end..]);
        d.gpa.free(d.ls);
        d.ls = new;
        d.ls_end = cap - tail;
    }
}

/// Room for every step of undoing or redoing `g`.
fn reserveFor(d: *Document, g: *const Group, way: enum { undo, redo }) !void {
    var b: usize = 0;
    var l: usize = 0;
    for (g.edits.items) |*e| {
        const put = if (way == .undo) e.removed.items else e.inserted.items;
        b += put.len;
        l += std.mem.countScalar(u8, put, '\n');
    }
    try d.reserve(b, l);
}

/// Moving more than this for each change of an edit would cost more than another edit.
const near = 256;

/// Adds the edit to the open group, joining it to the last one when they touch.
fn record(d: *Document, r: Range, with: []const u8) !void {
    const g = &d.open.?;
    if (g.edits.items.len > 0) {
        const e = &g.edits.items[g.edits.items.len - 1];
        const e_end = e.start + e.inserted.items.len;
        if (r.len() == 0 and r.start == e_end) {
            // Typing on.
            try e.inserted.appendSlice(d.gpa, with);
            return;
        }
        if (with.len == 0 and r.end == e_end and r.start >= e.start) {
            // Backspace over what this edit typed.
            e.inserted.shrinkRetainingCapacity(r.start - e.start);
            return;
        }
        if (with.len == 0 and r.end == e_end and r.start < e.start) {
            // Backspace past where it began.
            const before = e.start - r.start;
            try e.removed.ensureUnusedCapacity(d.gpa, before);
            const parts = d.bytes(.{ .start = r.start, .end = e.start });
            e.removed.insertSliceAssumeCapacity(0, parts[1]);
            e.removed.insertSliceAssumeCapacity(0, parts[0]);
            e.inserted.clearRetainingCapacity();
            e.start = r.start;
            return;
        }
        if (r.start >= e.start and r.end <= e_end and e_end - r.end <= near) {
            // Within what this edit put in, at its end: that is what it put in then. `9999O` between indented lines
            // would keep an edit for every line.
            try e.inserted.replaceRange(d.gpa, r.start - e.start, r.len(), with);
            return;
        }
        if (with.len == 0 and r.start == e_end) {
            // Delete forward from its end.
            try e.removed.ensureUnusedCapacity(d.gpa, r.len());
            for (d.bytes(r)) |part| e.removed.appendSliceAssumeCapacity(part);
            return;
        }
    }
    try g.edits.ensureUnusedCapacity(d.gpa, 1);
    var e: Edit = .{ .start = r.start };
    errdefer e.deinit(d.gpa);
    try e.removed.ensureTotalCapacityPrecise(d.gpa, r.len());
    for (d.bytes(r)) |part| e.removed.appendSliceAssumeCapacity(part);
    try e.inserted.appendSlice(d.gpa, with);
    g.edits.appendAssumeCapacity(e);
}

/// Puts `with` in place of `old_len` bytes at `start`. Room was reserved: this can't fail.
fn apply(d: *Document, start: usize, old_len: usize, with: []const u8) Changes {
    const first = d.lineOf(start);
    // Lines after `first` go behind the hole, kept from the end, so they move with it for free.
    d.moveLineGap(first + 1);
    // Drop the starts of lines whose line ending is removed.
    const n = d.len();
    var gone: usize = 0;
    while (d.ls_end < d.ls.len and n - d.ls[d.ls_end] <= start + old_len) {
        d.ls_end += 1;
        gone += 1;
    }
    d.moveGap(start);
    d.gap_end += old_len;
    @memcpy(d.buf[d.gap_start..][0..with.len], with);
    d.gap_start += with.len;
    var added: usize = 0;
    for (with, 0..) |c, i| if (c == '\n') {
        d.ls[d.ls_start] = start + i + 1;
        d.ls_start += 1;
        added += 1;
    };
    return .{ .first = first, .end = first + added + 1, .delta = @as(isize, @intCast(added)) - @as(isize, @intCast(gone)) };
}

fn moveGap(d: *Document, to: usize) void {
    if (to < d.gap_start) {
        const n = d.gap_start - to;
        @memmove(d.buf[d.gap_end - n .. d.gap_end], d.buf[to..d.gap_start]);
        d.gap_start = to;
        d.gap_end -= n;
    } else if (to > d.gap_start) {
        const n = to - d.gap_start;
        @memmove(d.buf[d.gap_start..][0..n], d.buf[d.gap_end..][0..n]);
        d.gap_start += n;
        d.gap_end += n;
    }
}

/// Moves the hole in the line starts so that `to` starts come before it.
fn moveLineGap(d: *Document, to: usize) void {
    const n = d.len();
    while (d.ls_start > to) {
        d.ls_start -= 1;
        d.ls_end -= 1;
        d.ls[d.ls_end] = n - d.ls[d.ls_start];
    }
    while (d.ls_start < to) {
        d.ls[d.ls_start] = n - d.ls[d.ls_end];
        d.ls_start += 1;
        d.ls_end += 1;
    }
}

/// One change (an edit, an undo or a redo) makes one version.
fn logChange(d: *Document, c: Changes) void {
    d.version += 1;
    d.log[d.version % log_len] = c;
}

fn freeGroup(gpa: std.mem.Allocator, g: *Group) void {
    for (g.edits.items) |*e| e.deinit(gpa);
    g.edits.deinit(gpa);
}

test "skeleton: edit, undo back to clean, redo" {
    var d: Document = try .init(std.testing.allocator, "one\r\ntwo\r\n");
    defer d.deinit();
    try std.testing.expectEqual(LineEnding.crlf, d.line_ending);
    try std.testing.expectEqual(@as(usize, 3), d.lineCount());
    try std.testing.expectEqualStrings("two", d.bytes(d.lineRange(1))[0]);
    try d.replace(.{ .start = 3, .end = 3 }, "!");
    try std.testing.expect(d.dirty());
    _ = try d.undo();
    try std.testing.expect(!d.dirty());
    _ = try d.redo();
    try std.testing.expectEqualStrings("one!", d.bytes(d.lineRange(0))[0]);
}
