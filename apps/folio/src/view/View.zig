//! The text of the file in front: line numbers, the active line, soft-wrapped rows, the cursor, and the
//! `:` line under it. Shell.zig draws the rest of the window.
//!
//! **What is kept.** Each line's layout (`layout.LineLayout`) is cached until the document says
//! the line changed (`Document.changedSince`), so moving the cursor or scrolling lays out nothing
//! new. The scroll position is an anchor (a line and where its top is on screen), so nothing
//! above the screen is ever measured.
//!
//! **What is redrawn.** `paint` adds every visible row as an element keyed by its line and row.
//! zui's damage tracker compares each element with the last frame's, so a caret move redraws the
//! two rows it touched and the status bar's position, and an unchanged frame redraws nothing.
//!
//! Clicks use `hit`, which walks the same rows and stops that `paint` draws, from the place on
//! screen: the layout of the last frame presented (`presented`), not one a key has moved since
//! and no frame has shown yet (PLAN §2 "Native event and render path" 1, review A10). VS Code's
//! mouse targets come from its last render data the same way.

const std = @import("std");
const zui = @import("zui");
const core = @import("core");
const layout = @import("layout.zig");
const metrics = @import("metrics.zig");
const theme_mod = @import("theme.zig");
const lettering = @import("lettering.zig");
const Family = @import("fonts.zig").Family;
const source = @import("../markdown/source.zig");

const draw = zui.draw;
const text = zui.text;
const Rect = draw.Rect;
const Color = draw.Color;
const Document = core.Document;
const Editor = core.Editor;
const LineLayout = layout.LineLayout;

const View = @This();

/// What is drawn.
pub const Scene = struct {
    doc: *const Document,
    ed: *const Editor,
    /// Something over the text has the keyboard: the cursor is hidden, as the reference does.
    covered: bool = false,
    /// A place that was just found, marked for a moment.
    found: ?Document.Range = null,
};

/// The faces `fonts` must hold: regular, then bold.
pub const face_regular: text.FaceId = 0;
pub const face_bold: text.FaceId = 1;

gpa: std.mem.Allocator,
fonts: *const text.Fonts,
/// What the text is written in. Line numbers and the `:` line are always JetBrains Mono.
family: Family = .jb,
/// The text is Markdown: its signs have looks.
markdown: bool = false,
fences: source.Fences = .{},
painter: source.Painter = .{},
theme: *const theme_mod.Theme = &theme_mod.gruvbox,
m: metrics.Metrics = metrics.Metrics.forSize(0, 0, .{}),
gutter: metrics.Gutter = .{ .width = 0, .numbers_right = 0 },
/// It was told its size. Before, nothing is laid out (a long line takes a while), and nothing scrolls.
sized: bool = false,
/// The first line on screen, and where its top is, in pixels from the editor's top. Only line
/// 0 can sit below the top (by its padding, `pad_top`).
top_line: usize = 0,
/// Starts past any padding, so the first `settle` puts line 0 at its padding.
top_y: f32 = std.math.inf(f32),
/// Where the view was when `paint` last drew it, and where it was in the last frame presented:
/// the one clicks use (see the top of the file). Their anchors move with edits as `top_line` does.
painted: ?Placed = null,
shown: ?Placed = null,
/// Laid-out lines by line number, valid for `version` and `wrap_w`.
cache: std.AutoHashMapUnmanaged(usize, *LineLayout) = .empty,
/// Layouts no line uses, kept for reuse (they keep their memory; a long line's are freed).
spare: std.ArrayList(*LineLayout) = .empty,
/// What laying out a line needs only while it runs, shared by all.
layout_scratch: layout.Scratch = .{},
version: u64 = 0,
wrap_w: f32 = 0,
/// How many digits the line numbers were sized for.
digits: usize = 0,
/// A line's bytes when the document holds them in two pieces.
scratch: std.ArrayList(u8) = .empty,
/// What `lineLayout` gives when memory runs out.
fallback: LineLayout = .{},
/// Lines laid out since the view was made: tests check that cursor moves and scrolling add none.
laid_out: u64 = 0,

/// What a click needs of a frame: the scroll anchor and the sizes.
pub const Placed = struct {
    top_line: usize,
    top_y: f32,
    m: metrics.Metrics,
    gutter: metrics.Gutter,
};

pub fn init(gpa: std.mem.Allocator, fonts: *const text.Fonts) View {
    return .{ .gpa = gpa, .fonts = fonts };
}

pub fn deinit(v: *View) void {
    var it = v.cache.valueIterator();
    while (it.next()) |l| v.freeLayout(l.*);
    v.cache.deinit(v.gpa);
    for (v.spare.items) |l| v.freeLayout(l);
    v.spare.deinit(v.gpa);
    v.scratch.deinit(v.gpa);
    v.layout_scratch.deinit(v.gpa);
    v.fences.deinit(v.gpa);
    v.painter.deinit(v.gpa);
    v.* = undefined;
}

fn freeLayout(v: *View, l: *LineLayout) void {
    l.deinit(v.gpa);
    v.gpa.destroy(l);
}

/// A layout no line uses any more: kept for reuse, unless it was a long line's (megabytes).
fn retire(v: *View, l: *LineLayout) void {
    if (l.pieces.items.len > 1) return v.freeLayout(l);
    v.spare.append(v.gpa, l) catch v.freeLayout(l);
}

fn docStyle(v: *const View) text.Style {
    return .{ .face = v.family.face(.regular), .size = v.m.doc };
}

/// Sets the window's logical size and what is shown in it. Wrapping and the sizes follow it.
pub fn resize(v: *View, doc: *const Document, cursor: usize, width: f32, height: f32, parts: metrics.Parts) void {
    const first = !v.sized;
    const kept = if (first) null else v.keep(doc, cursor);
    v.sized = true;
    v.m = .forSize(width, height, parts);
    v.digits = 0;
    // The font's size may be another: nothing laid out holds.
    v.staleAll();
    v.sync(doc);
    if (!first) v.keepAt(doc, kept);
}

/// Changes what the text is written in. The same text stays in the same place.
pub fn setFamily(v: *View, doc: *const Document, cursor: usize, family: Family) void {
    if (family == v.family) return;
    if (!v.sized) {
        v.family = family;
        return;
    }
    const kept = v.keep(doc, cursor);
    v.family = family;
    v.staleAll();
    v.sync(doc);
    v.keepAt(doc, kept);
}

/// Reads the text as Markdown, or not (its file got another name).
pub fn setMarkdown(v: *View, doc: *const Document, cursor: usize, markdown: bool) void {
    if (markdown == v.markdown) return;
    if (!v.sized) {
        v.markdown = markdown;
        return;
    }
    const kept = v.keep(doc, cursor);
    v.markdown = markdown;
    v.staleAll();
    v.sync(doc);
    v.keepAt(doc, kept);
}

/// Shows another document, from where it was left: `at` is what `place` gave then.
pub fn show(v: *View, doc: *const Document, family: Family, markdown: bool, at: Anchor) void {
    v.forgetAll();
    v.fences.forget();
    v.fences.version = doc.version;
    v.family = family;
    v.markdown = markdown;
    v.version = doc.version;
    v.top_line = at.line;
    v.top_y = at.y;
    v.painted = null;
    v.shown = null;
    v.sync(doc);
}

/// Where the text is scrolled to, for `show`.
pub fn scrolled(v: *const View) Anchor {
    return .{ .line = v.top_line, .y = v.top_y };
}

/// A place in the text and how far down it is on screen.
pub const Kept = struct { at: usize, y: f32 };

/// What should stay where it is when the text is laid out anew: the cursor when it is in view, else the
/// first row. Null at the very top, which stays the top.
fn keep(v: *View, doc: *const Document, cursor: usize) ?Kept {
    if (v.version != doc.version or v.m.width == 0) return null;
    if (v.top_line == 0 and v.top_y >= v.m.pad_top) return null;
    if (v.rowTop(doc, cursor)) |y| return .{ .at = cursor, .y = y };
    const l = v.lineLayout(doc, v.top_line);
    var row: usize = 0;
    var y = v.top_y;
    while (y < 0 and row + 1 < l.rows.items.len) : (row += 1) y += v.m.line_h;
    return .{ .at = doc.lineStart(v.top_line) + l.rowBytes(l.rows.items[row])[0], .y = y };
}

/// What the reading view should show in the same place: the cursor when it is in view, else the first row.
/// Null at the very top.
pub fn passage(v: *View, doc: *const Document, cursor: usize) ?Kept {
    return v.keep(doc, cursor);
}

/// Scrolls so that the row with `at.at` is `at.y` down, or to the top.
pub fn showAt(v: *View, doc: *const Document, at: ?Kept) void {
    if (at == null) {
        v.top_line = 0;
        v.top_y = std.math.inf(f32);
    }
    v.keepAt(doc, at);
}

/// How far down the row with `offset` is in the editor, when all of it is in view.
pub fn rowTop(v: *View, doc: *const Document, offset: usize) ?f32 {
    const line = doc.lineOf(offset);
    if (line < v.top_line) return null;
    var y = v.top_y;
    var l = v.top_line;
    while (l < line) : (l += 1) {
        y += v.lineHeight(doc, l);
        if (y > v.m.editorHeight()) return null;
    }
    const row = v.lineLayout(doc, line).caret(@intCast(offset - doc.lineStart(line))).row;
    y += @as(f32, @floatFromInt(row)) * v.m.line_h;
    return if (y >= 0 and y + v.m.line_h <= v.m.editorHeight()) y else null;
}

fn keepAt(v: *View, doc: *const Document, kept: ?Kept) void {
    const k = kept orelse {
        if (v.top_line == 0) v.top_y = std.math.inf(f32);
        return v.settle(doc);
    };
    const line = doc.lineOf(k.at);
    const row: f32 = @floatFromInt(v.lineLayout(doc, line).caret(@intCast(k.at - doc.lineStart(line))).row);
    v.top_line = line;
    v.top_y = k.y - row * v.m.line_h;
    v.settle(doc);
}

fn staleAll(v: *View) void {
    var it = v.cache.valueIterator();
    while (it.next()) |l| l.*.stale = true;
}

/// Catches up with the document: forgets the layouts of lines that changed, moves the others to
/// their new numbers, and sizes the gutter for the line count. Call it before anything else
/// after the document may have changed.
pub fn sync(v: *View, doc: *const Document) void {
    const digits = digitCount(doc.lineCount());
    if (digits != v.digits) {
        v.digits = digits;
        var buf: [24]u8 = undefined;
        const widest = buf[0..digits];
        @memset(widest, '9');
        const w = text.measure(v.fonts, .{ .face = face_regular, .size = v.m.num_size }, widest);
        v.gutter = v.m.gutter(w);
    }
    if (doc.version != v.version) {
        if (doc.changedSince(v.version)) |c| v.shift(c) else v.forgetAll();
    }
    const wrap_w = @max(v.m.main_w - v.gutter.width - v.m.pad_right, 1);
    if (wrap_w != v.wrap_w) {
        v.wrap_w = wrap_w;
        // Glyph positions don't depend on the width: every line keeps them and wraps again.
        v.staleAll();
    }
    v.version = doc.version;
    // The anchor's line may be gone.
    const last = doc.lineCount() - 1;
    if (v.top_line > last) {
        v.top_line = last;
        v.top_y = 0;
    }
    for ([_]*?Placed{ &v.painted, &v.shown }) |slot| if (slot.*) |*pl| if (pl.top_line > last) {
        pl.top_line = last;
        pl.top_y = 0;
    };
    if (v.sized) v.settle(doc);
}

fn forgetAll(v: *View) void {
    var it = v.cache.valueIterator();
    while (it.next()) |l| v.retire(l.*);
    v.cache.clearRetainingCapacity();
}

/// Applies `Document.Changes`: lines before `first` keep their layout, lines from `end - delta`
/// on move by `delta`, the ones between are gone (or, when no line came or went, marked stale:
/// laid out again when next asked for, keeping the pieces of a long line that didn't change).
/// The anchor moves with its line.
fn shift(v: *View, c: Document.Changes) void {
    const old_end: usize = @intCast(@as(isize, @intCast(c.end)) - c.delta);
    if (c.delta == 0 and c.end - c.first <= v.cache.count()) {
        // Typing within lines: nothing moves, so the map stays as it is (review F1-final 5:
        // rebuilding it made each key cost more the more lines had been seen).
        for (c.first..c.end) |line| if (v.cache.get(line)) |l| {
            l.stale = true;
        };
        return;
    }
    var moved: std.ArrayList(struct { line: usize, l: *LineLayout }) = .empty;
    defer moved.deinit(v.gpa);
    var it = v.cache.iterator();
    while (it.next()) |e| {
        const line = e.key_ptr.*;
        if (line < c.first) continue;
        if (line >= old_end) {
            moved.append(v.gpa, .{ .line = @intCast(@as(isize, @intCast(line)) + c.delta), .l = e.value_ptr.* }) catch {
                v.freeLayout(e.value_ptr.*);
                continue;
            };
        } else v.retire(e.value_ptr.*);
    }
    // Take out everything at or after `first`, then put back the ones that moved.
    var rest: std.AutoHashMapUnmanaged(usize, *LineLayout) = .empty;
    var all = v.cache.iterator();
    while (all.next()) |e| if (e.key_ptr.* < c.first) rest.put(v.gpa, e.key_ptr.*, e.value_ptr.*) catch v.freeLayout(e.value_ptr.*);
    for (moved.items) |e| rest.put(v.gpa, e.line, e.l) catch v.freeLayout(e.l);
    v.cache.deinit(v.gpa);
    v.cache = rest;
    v.top_line = anchorAfter(v.top_line, c, old_end);
    if (v.painted) |*pl| pl.top_line = anchorAfter(pl.top_line, c, old_end);
    if (v.shown) |*pl| pl.top_line = anchorAfter(pl.top_line, c, old_end);
}

/// Where anchor line `line` is after change `c`: past it, shifted with the lines; inside it, kept
/// in what is left.
fn anchorAfter(line: usize, c: Document.Changes, old_end: usize) usize {
    if (line >= old_end) return @intCast(@as(isize, @intCast(line)) + c.delta);
    if (line >= c.first) return @min(line, c.end -| 1);
    return line;
}

/// The frame `paint` last drew was presented: clicks go by it from now on.
pub fn presented(v: *View) void {
    v.shown = v.painted;
}

/// Puts the layout on screen in place, for hit tests; `back` puts the live one back. Nothing
/// that scrolls may run in between. With no frame presented yet, the live one is all there is.
/// Lines keep their live wrapping: after a resize no frame has shown, wrapped rows follow the
/// new width (a resize is drawn at once, review A9, so that lasts one frame at most).
pub fn onScreen(v: *View) Placed {
    const live = v.place();
    if (v.shown) |pl| v.put(pl);
    return live;
}

pub fn back(v: *View, live: Placed) void {
    v.put(live);
}

fn place(v: *const View) Placed {
    return .{ .top_line = v.top_line, .top_y = v.top_y, .m = v.m, .gutter = v.gutter };
}

fn put(v: *View, pl: Placed) void {
    v.top_line = pl.top_line;
    v.top_y = pl.top_y;
    v.m = pl.m;
    v.gutter = pl.gutter;
}

/// The bytes of line `line`, in one piece.
fn lineBytes(v: *View, doc: *const Document, line: usize) []const u8 {
    const parts = doc.bytes(doc.lineRange(line));
    if (parts[1].len == 0) return parts[0];
    v.scratch.clearRetainingCapacity();
    v.scratch.appendSlice(v.gpa, parts[0]) catch return parts[0];
    v.scratch.appendSlice(v.gpa, parts[1]) catch return parts[0];
    return v.scratch.items;
}

/// Line `line` laid out (cached). Out of memory gives an empty line, so drawing goes on.
pub fn lineLayout(v: *View, doc: *const Document, line: usize) *const LineLayout {
    if (!v.sized) return v.emptyLayout();
    const cached = v.cache.get(line);
    // An edit far above can begin or end the code this line is in.
    const in_code = v.markdown and v.fences.has(v.gpa, doc, line);
    if (cached) |l| if (!l.stale and l.in_code == in_code) return l;
    const l = cached orelse v.spare.pop() orelse blk: {
        const fresh = v.gpa.create(LineLayout) catch return v.emptyLayout();
        fresh.* = .{};
        break :blk fresh;
    };
    const bytes = v.lineBytes(doc, line);
    const spans: []const source.Span = if (v.markdown) v.painter.line(v.gpa, bytes, in_code) catch &.{} else &.{};
    l.layout(v.gpa, v.fonts, v.docStyle(), bytes, spans, v.wrap_w, &v.layout_scratch) catch {
        if (cached != null) _ = v.cache.remove(line);
        v.retire(l);
        return v.emptyLayout();
    };
    l.stale = false;
    l.in_code = in_code;
    v.laid_out += 1;
    if (cached == null) v.cache.put(v.gpa, line, l) catch {
        v.retire(l);
        return v.emptyLayout();
    };
    return l;
}

/// What a line that couldn't be laid out (no memory) shows: one empty row.
var empty_pieces = [1]layout.Piece{.{}};
var empty_rows = [1]layout.Row{.{ .piece = 0, .first = 0, .end = 0 }};

fn emptyLayout(v: *View) *const LineLayout {
    v.fallback.pieces.items = &empty_pieces;
    v.fallback.rows.items = &empty_rows;
    return &v.fallback;
}

fn lineHeight(v: *View, doc: *const Document, line: usize) f32 {
    return @as(f32, @floatFromInt(v.lineLayout(doc, line).rows.items.len)) * v.m.line_h;
}

/// The editor's text area, under the top bar and over the status bar.
pub fn editorRect(v: *const View) Rect {
    return .{ .x = v.m.main_x, .y = v.m.editorTop(), .w = v.m.main_w, .h = v.m.editorHeight() };
}

/// How many whole rows the editor shows (`Editor.view_rows`).
pub fn rowsShown(v: *const View) usize {
    return @intFromFloat(@max(@floor(v.m.editorHeight() / v.m.line_h), 1));
}

// ── Scrolling ──

/// Scrolls by `dy` pixels (positive: the text moves up, towards the end).
pub fn scrollBy(v: *View, doc: *const Document, dy: f32) void {
    v.top_y -= dy;
    v.settle(doc);
}

/// Puts the anchor on the line whose top is nearest above the editor's top, then keeps it within
/// the document: line 0 no lower than its padding, the end no higher than the reference lets it
/// (the last line's bottom, plus `pad_bottom`, at the editor's bottom).
fn settle(v: *View, doc: *const Document) void {
    v.normalize(doc);
    // No line is lower than a row: with more of them left than fit, the end is out of reach. Measuring it there
    // would look for the ``` of the whole file.
    if (v.top_line + v.rowsShown() + 2 < doc.lineCount()) return;
    const limit = v.lowest(doc);
    if (v.top_line > limit.line or (v.top_line == limit.line and v.top_y < limit.y)) {
        v.top_line = limit.line;
        v.top_y = limit.y;
    }
}

pub const Anchor = struct {
    line: usize = 0,
    /// The top of an unread document is at its padding (`settle`).
    y: f32 = std.math.inf(f32),
};

fn normalize(v: *View, doc: *const Document) void {
    const count = doc.lineCount();
    while (true) {
        const h = v.lineHeight(doc, v.top_line);
        if (v.top_y + h <= 0 and v.top_line + 1 < count) {
            v.top_y += h;
            v.top_line += 1;
        } else if (v.top_y > 0 and v.top_line > 0) {
            v.top_line -= 1;
            v.top_y -= v.lineHeight(doc, v.top_line);
        } else break;
    }
    if (v.top_line == 0 and v.top_y > v.m.pad_top) v.top_y = v.m.pad_top;
}

/// The anchor scrolled as far as it goes: walking up from the end until the rows fill the
/// editor above the bottom padding.
fn lowest(v: *View, doc: *const Document) Anchor {
    var line = doc.lineCount() - 1;
    var y = v.m.editorHeight() - v.m.pad_bottom - v.lineHeight(doc, line);
    while (y > 0 and line > 0) {
        line -= 1;
        y -= v.lineHeight(doc, line);
    }
    // The whole document fits: it doesn't scroll.
    if (line == 0 and y > v.m.pad_top) return .{ .line = 0, .y = v.m.pad_top };
    return .{ .line = line, .y = y };
}

/// Scrolls as little as needed to show the row the cursor is on.
pub fn reveal(v: *View, doc: *const Document, cursor: usize) void {
    if (!v.sized) return;
    const line = doc.lineOf(cursor);
    const at: u32 = @intCast(cursor - doc.lineRange(line).start);
    const row: f32 = @floatFromInt(v.lineLayout(doc, line).caret(at).row);
    const shown = v.m.editorHeight();
    const lh = v.m.line_h;
    if (line < v.top_line) {
        v.top_line = line;
        v.top_y = -row * lh;
        if (line == 0 and row == 0) v.top_y = v.m.pad_top;
        return v.settle(doc);
    }
    // The cursor row's top, walking down from the anchor (stopping once past the bottom).
    var y = v.top_y;
    var l = v.top_line;
    while (l < line and y < shown) : (l += 1) y += v.lineHeight(doc, l);
    const top = y + row * lh;
    if (l == line and top < 0) {
        v.top_y -= top;
        if (line == 0 and row == 0) v.top_y = @max(v.top_y, v.m.pad_top);
    } else if (l < line or top + lh > shown) {
        v.top_line = line;
        v.top_y = shown - (row + 1) * lh;
    } else return;
    v.settle(doc);
}

/// Scrolls the row the cursor is on to the top, the middle or the bottom (`zt`, `zz`, `zb`).
pub fn placeRow(v: *View, doc: *const Document, cursor: usize, where: core.vim.PlaceRow) void {
    if (!v.sized) return;
    const line = doc.lineOf(cursor);
    const row: f32 = @floatFromInt(v.lineLayout(doc, line).caret(@intCast(cursor - doc.lineStart(line))).row);
    const spare = @max(v.m.editorHeight() - v.m.line_h, 0);
    v.top_line = line;
    v.top_y = switch (where) {
        .top => 0,
        .middle => @round(spare / 2),
        .bottom => spare,
    } - row * v.m.line_h;
    v.settle(doc);
}

// ── Moving by rows ──

/// `by` rows from `at`, as near `x` as there is text (null: where `at` is, which is then kept in
/// it). Stops at the first and the last row.
pub fn rowMove(v: *View, doc: *const Document, at: usize, by: isize, x: *?f32) usize {
    var line = doc.lineOf(at);
    var l = v.lineLayout(doc, line);
    const c = l.caret(@intCast(at - doc.lineStart(line)));
    if (x.* == null) x.* = c.x;
    var row = c.row;
    var left = @abs(by);
    while (left > 0) {
        if (by > 0) {
            const below = l.rows.items.len - 1 - row;
            if (left <= below) {
                row += left;
                break;
            }
            if (line + 1 == doc.lineCount()) {
                if (left == @abs(by) and below == 0) return at;
                row += below;
                break;
            }
            left -= below + 1;
            line += 1;
            l = v.lineLayout(doc, line);
            row = 0;
        } else {
            if (left <= row) {
                row -= left;
                break;
            }
            if (line == 0) {
                if (left == @abs(by) and row == 0) return at;
                row = 0;
                break;
            }
            left -= row + 1;
            line -= 1;
            l = v.lineLayout(doc, line);
            row = l.rows.items.len - 1;
        }
    }
    return doc.floorBoundary(doc.lineStart(line) + l.hit(row, x.*.?));
}

/// The first or the last place in the row `at` is in. At the end of a row that goes on in the next
/// one that is before its last character (a space, mostly): the place after it is the next row's.
pub fn rowEdge(v: *View, doc: *const Document, at: usize, end: bool) usize {
    const line = doc.lineOf(at);
    const start = doc.lineStart(line);
    const l = v.lineLayout(doc, line);
    const row = l.rowOf(@intCast(at - start));
    if (!end) return start + l.rowBytes(l.rows.items[row])[0];
    return start + l.hit(row, std.math.inf(f32));
}

// ── Clicks ──

/// The document offset a click at window point (`x`, `y`) puts the cursor at: the nearest
/// boundary in the row under it. Above the first line is its first row; below the last line
/// its last row.
pub fn hit(v: *View, doc: *const Document, x: f32, y: f32) usize {
    var line_y = v.m.editorTop() + v.top_y;
    var line = v.top_line;
    const count = doc.lineCount();
    if (y < line_y) {
        const l = v.lineLayout(doc, line);
        return doc.lineRange(line).start + l.hit(0, x - v.textX());
    }
    while (true) : (line += 1) {
        const l = v.lineLayout(doc, line);
        const h = @as(f32, @floatFromInt(l.rows.items.len)) * v.m.line_h;
        if (y < line_y + h or line + 1 == count) {
            const r: usize = @intFromFloat(std.math.clamp(@floor((y - line_y) / v.m.line_h), 0, @as(f32, @floatFromInt(l.rows.items.len - 1))));
            return doc.lineRange(line).start + l.hit(r, x - v.textX());
        }
        line_y += h;
    }
}

/// Where the text starts, from the window's left.
pub fn textX(v: *const View) f32 {
    return v.m.main_x + v.gutter.width;
}

// ── Drawing ──

/// The `:` line's element. Rows use `rowKey`, the rest of the window Shell's keys, all under it.
const command_key: u64 = (1 << 63) - 1;

fn rowKey(line: usize, row: usize) u64 {
    return (1 << 63) | (@as(u64, line) << 16) | @min(row, 0xffff);
}

/// Adds the text to `list`, over a background that is there already.
pub fn paint(v: *View, list: *draw.List, s: Scene) error{OutOfMemory}!void {
    // Scrolling through a long file lays out every line it passes: past this many, start again
    // with only what is on screen (and the end, for `lowest`).
    if (v.cache.count() > max_cached) v.forgetAll();
    try v.paintRows(list, s);
    if (s.ed.mode == .command) try v.paintCommand(list, s.ed);
    v.painted = v.place();
}

fn paintRows(v: *View, list: *draw.List, s: Scene) !void {
    const m = &v.m;
    const t = v.theme;
    const doc = s.doc;
    const area = v.editorRect();
    const cursor_line = doc.lineOf(s.ed.cursor);
    const doc_style = v.docStyle();
    const num_style: text.Style = .{ .size = m.num_size };
    const num_h = metrics.lineHeight(m.num_size, 1.56);
    var line = v.top_line;
    var y = area.y + v.top_y;
    while (line < doc.lineCount() and y < area.bottom()) : (line += 1) {
        const l = v.lineLayout(doc, line);
        const start = doc.lineRange(line).start;
        const bytes = v.lineBytes(doc, line);
        const active = line == cursor_line;
        for (l.rows.items, 0..) |row, ri| {
            defer y += m.line_h;
            if (y + m.line_h <= area.y) continue;
            if (y >= area.bottom()) break;
            try list.element(rowKey(line, ri));
            try list.pushClip(area);
            const box: Rect = .{ .x = area.x, .y = y, .w = area.w, .h = m.line_h };
            if (active) try list.box(box, .{ .fill = t.current }, null);
            try v.paintMarks(list, s, start, l, row, ri, y);
            if (ri == 0 and m.parts.numbers and !m.parts.focus) {
                var buf: [24]u8 = undefined;
                const num = std.fmt.bufPrint(&buf, "{d}", .{line + 1}) catch unreachable;
                const w = text.measure(v.fonts, num_style, num);
                _ = try text.render.addMeasured(list, v.fonts, num_style, area.x + v.gutter.numbers_right - w, lettering.top(v.fonts, face_regular, m.num_size, y, num_h), if (active) t.accent else t.dim, num, w, null);
            }
            const base = lettering.baseline(v.fonts, doc_style, y, m.line_h);
            try lettering.addRow(list, v.fonts, t, l, bytes, row, v.textX(), base);
            // The `:` line and dialogs take the keyboard: the reference hides the cursor then.
            if (active and !s.covered and s.ed.mode != .command) {
                const at: u32 = @intCast(s.ed.cursor - start);
                const c = l.caret(at);
                if (c.row == ri) {
                    const cx = v.textX() + c.x;
                    if (s.ed.mode == .insert) {
                        try list.box(.{ .x = cx, .y = y, .w = 2, .h = m.line_h }, .{ .fill = t.text }, null);
                    } else {
                        const block: Rect = .{ .x = cx, .y = y, .w = c.w, .h = m.line_h };
                        try list.box(block, .{ .fill = t.blockOver(t.current) }, null);
                        // The letter under the block.
                        const end = if (at < bytes.len) layout.clusterEnd(bytes, at) else at;
                        if (end > at and bytes[at] != '\t') {
                            try list.pushClip(block);
                            const look = l.lookAt(at).look;
                            const style = layout.faceOf(doc_style, look);
                            _ = try text.addText(list, v.fonts, style, cx, base - v.fonts.get(style.face).ascent(m.doc), t.letterUnder(t.tone(look.tone)), bytes[at..end], null);
                            try list.popClip();
                        }
                    }
                }
            }
            try list.popClip();
        }
    }
}

/// What is marked behind row `ri` of the line at `start`: the matches of the last search, the one
/// being typed for, and the selection.
fn paintMarks(v: *View, list: *draw.List, s: Scene, start: usize, l: *const LineLayout, row: layout.Row, ri: usize, y: f32) !void {
    const t = v.theme;
    const bytes = l.rowBytes(row);
    const from = start + bytes[0];
    const to = start + bytes[1];
    const last = ri + 1 == l.rows.items.len;
    if (s.ed.shared.marked) if (s.ed.shared.query()) |q| {
        // One that began in a row above can reach into this one.
        var at = @max(start, from -| (q.needle.len - 1));
        while (core.search.inDocument(s.doc, q, .{ .start = at, .end = to })) |i| {
            const end = i + q.needle.len;
            if (end > from) try v.mark(list, l, row, i -| start, end - start, y, t.amber.withAlpha(match_alpha));
            at = end;
        }
    };
    for ([_]?Document.Range{ s.ed.preview, s.found }) |it| if (it) |p| if (p.start < to and p.end > from) {
        try v.mark(list, l, row, p.start -| start, p.end - start, y, t.amber.withAlpha(preview_alpha));
    };
    const r = s.ed.selection() orelse return;
    const lines = s.ed.mode == .visual_line or (s.ed.mode == .command and s.ed.before_prompt == .visual_line);
    if (lines) {
        // Whole lines are marked over the full width, empty ones too.
        if (r.start > start + l.len or r.end < start) return;
        return v.markBox(list, 0, v.wrap_w, y, t.blue.withAlpha(selection_alpha));
    }
    if (r.start > to or r.end <= from or r.start == r.end) return;
    if (r.start == to and !last) return;
    const x0 = l.xIn(row, @intCast(r.start -| start));
    var x1 = l.xIn(row, @intCast(@min(r.end, to) - start));
    // The line break is in it: show that, also on an empty line.
    if (last and r.end > to) x1 += 0.4 * v.m.doc;
    try v.markBox(list, x0, @min(x1, v.wrap_w + 0.4 * v.m.doc), y, t.blue.withAlpha(selection_alpha));
}

/// The reference's selection: blue at 26%.
const selection_alpha: f32 = 0.26;
const match_alpha: f32 = 0.24;
const preview_alpha: f32 = 0.5;

fn mark(v: *View, list: *draw.List, l: *const LineLayout, row: layout.Row, from: usize, to: usize, y: f32, color: Color) !void {
    const x0 = l.xIn(row, @intCast(from));
    const x1 = l.xIn(row, @intCast(@min(to, l.len)));
    if (x1 > x0) try v.markBox(list, x0, x1, y, color);
}

/// A box behind the text from `x0` to `x1` (from the text's left edge). It leaves the row's first and
/// last pixel free, so the boxes of two rows never touch.
fn markBox(v: *View, list: *draw.List, x0: f32, x1: f32, y: f32, color: Color) !void {
    try list.box(.{ .x = v.textX() + x0, .y = y + 1, .w = x1 - x0, .h = v.m.line_h - 2 }, .{ .radius = 2, .fill = color }, null);
}

fn paintCommand(v: *View, list: *draw.List, ed: *const Editor) !void {
    const m = &v.m;
    const t = v.theme;
    const h = m.cmdHeight();
    const y = m.footerTop() - h;
    try list.element(command_key);
    try list.box(.{ .x = m.main_x, .y = y, .w = m.main_w, .h = h }, .{ .fill = t.side }, null);
    try list.box(.{ .x = m.main_x, .y = y, .w = m.main_w, .h = 1 }, .{ .fill = t.line }, null);
    const top = lettering.top(v.fonts, face_regular, m.doc, y + 1 + m.cmd_pad_v, m.line_h);
    const style: text.Style = .{ .face = face_regular, .size = m.doc };
    const sign = switch (ed.prompt) {
        .ex => ":",
        .forward => "/",
        .back => "?",
    };
    const left = m.main_x + m.cmd_pad_h;
    const sign_w = try text.addText(list, v.fonts, style, left, top, t.text, sign, null);
    const x = left + sign_w;
    const room = @max(m.main_x + m.main_w - x - m.cmd_pad_h, 1);
    // The end of a long one stays in view: that is where typing goes on.
    const w = text.measure(v.fonts, style, ed.command.items);
    const over = @max(w - room, 0);
    try list.pushClip(.{ .x = x, .y = y, .w = room + 1, .h = h });
    _ = try text.render.addMeasured(list, v.fonts, style, x - over, top, t.text, ed.command.items, w, null);
    // The input's caret.
    try list.box(.{ .x = x + w - over, .y = y + 1 + m.cmd_pad_v + (m.line_h - m.doc * 1.2) / 2, .w = 1, .h = m.doc * 1.2 }, .{ .fill = t.text }, null);
    try list.popClip();
}

/// The most line layouts kept (see `paint`).
const max_cached = 4096;

fn digitCount(n: usize) usize {
    var d: usize = 1;
    var x = n;
    while (x >= 10) : (x /= 10) d += 1;
    return d;
}

// ── Tests ──

const test_fonts = @import("../test_fonts.zig");

/// `s` `n` times (Zig 0.17 has no `**` on arrays).
fn repeat(comptime s: []const u8, comptime n: usize) *const [s.len * n]u8 {
    comptime {
        var out: [s.len * n]u8 = undefined;
        for (0..n) |i| @memcpy(out[i * s.len ..][0..s.len], s);
        const final = out;
        return &final;
    }
}

const Fixture = struct {
    fonts: text.Fonts,
    doc: Document,
    shared: core.Shared,
    ed: Editor,
    view: View,

    fn init(f: *Fixture, bytes: []const u8, w: f32, h: f32) !void {
        const gpa = std.testing.allocator;
        f.fonts = test_fonts.fonts();
        f.doc = try .init(gpa, bytes);
        f.shared = .init(gpa);
        f.ed = .init(gpa, &f.doc, &f.shared);
        f.view = .init(gpa, &f.fonts);
        f.view.resize(&f.doc, 0, w, h, .{});
    }

    fn deinit(f: *Fixture) void {
        f.view.deinit();
        f.ed.deinit();
        f.shared.deinit();
        f.doc.deinit();
    }

    fn scene(f: *const Fixture) Scene {
        return .{ .doc = &f.doc, .ed = &f.ed };
    }
};

test "a click on the second row of a wrapped line lands in that row, by the drawn layout" {
    var f: Fixture = undefined;
    try f.init(comptime "short\n" ++ repeat("word ", 60) ++ "\nend", 728, 500);
    defer f.deinit();
    const l = f.view.lineLayout(&f.doc, 1);
    try std.testing.expect(l.rows.items.len >= 2);
    const second = l.rowBytes(l.rows.items[1]);
    const line_top = f.view.m.editorTop() + f.view.top_y + f.view.m.line_h;
    // The middle of the row's third cluster.
    const p = l.pieceOf(l.rows.items[1]);
    const i = l.rows.items[1].first + 2;
    const s = p.stops.items[i];
    const x = f.view.gutter.width + s.x - l.rowX(l.rows.items[1]) + p.width(i) * 0.4;
    const at = f.view.hit(&f.doc, x, line_top + f.view.m.line_h * 1.5);
    try std.testing.expectEqual(f.doc.lineRange(1).start + second[0] + 2, at);
    // Past the end of the first row: its last cluster, not the next row's first.
    const end = f.view.hit(&f.doc, f.view.m.width - 2, line_top + 2);
    try std.testing.expect(end < f.doc.lineRange(1).start + second[0]);
    // Below everything: the last line.
    try std.testing.expectEqual(f.doc.len(), f.view.hit(&f.doc, 9999, 9999));
}

test "scrolling lays out nothing twice, keeps the anchor in range, and doesn't pass the end" {
    var f: Fixture = undefined;
    try f.init(comptime repeat("line\n", 300), 920, 724);
    defer f.deinit();
    f.view.scrollBy(&f.doc, 1000);
    try std.testing.expect(f.view.top_line > 0);
    try std.testing.expect(f.view.top_y <= 0);
    const before = f.view.laid_out;
    f.view.scrollBy(&f.doc, -1000);
    f.view.scrollBy(&f.doc, 1000);
    try std.testing.expectEqual(before, f.view.laid_out);
    // Far past the end: the last line's bottom plus the padding sits at the editor's bottom.
    f.view.scrollBy(&f.doc, 1e7);
    const last = f.doc.lineCount() - 1;
    var y = f.view.top_y;
    var line = f.view.top_line;
    while (line < last) : (line += 1) y += f.view.m.line_h;
    try std.testing.expectApproxEqAbs(f.view.m.editorHeight() - f.view.m.pad_bottom, y + f.view.m.line_h, 0.01);
    // And back past the start: line 0 at its padding.
    f.view.scrollBy(&f.doc, -1e7);
    try std.testing.expectEqual(@as(usize, 0), f.view.top_line);
    try std.testing.expectEqual(f.view.m.pad_top, f.view.top_y);
}

test "the end of a long file is only looked at near it, and is where it always was" {
    var f: Fixture = undefined;
    try f.init(comptime repeat("one\n" ++ repeat("words ", 40) ++ "\n\n", 400), 600, 300);
    defer f.deinit();
    f.view.setMarkdown(&f.doc, 0, true);
    _ = f.view.lineLayout(&f.doc, 0);
    try std.testing.expect(f.view.fences.read < 400);
    var prng: std.Random.DefaultPrng = .init(5);
    const r = prng.random();
    for (0..600) |i| {
        if (i % 50 == 0) f.view.resize(&f.doc, 0, 300 + r.float(f32) * 900, 60 + r.float(f32) * 900, .{});
        f.view.scrollBy(&f.doc, (r.float(f32) - 0.4) * 4000);
        const end = f.view.lowest(&f.doc);
        try std.testing.expect(f.view.top_line < end.line or (f.view.top_line == end.line and f.view.top_y >= end.y));
    }
}

test "a short document doesn't scroll" {
    var f: Fixture = undefined;
    try f.init("one\ntwo\n", 920, 724);
    defer f.deinit();
    f.view.scrollBy(&f.doc, 50);
    try std.testing.expectEqual(@as(usize, 0), f.view.top_line);
    try std.testing.expectEqual(f.view.m.pad_top, f.view.top_y);
}

test "reveal brings a cursor below the screen up to the bottom row, and one above to the top" {
    var f: Fixture = undefined;
    try f.init(comptime repeat("line\n", 300), 920, 724);
    defer f.deinit();
    const far = f.doc.lineRange(100).start;
    f.view.reveal(&f.doc, far);
    // Line 100's bottom is at the editor's bottom.
    var y = f.view.top_y;
    var line = f.view.top_line;
    while (line < 100) : (line += 1) y += f.view.m.line_h;
    try std.testing.expectApproxEqAbs(f.view.m.editorHeight(), y + f.view.m.line_h, 0.01);
    f.view.reveal(&f.doc, f.doc.lineRange(50).start);
    try std.testing.expectEqual(@as(usize, 50), f.view.top_line);
    try std.testing.expectEqual(@as(f32, 0), f.view.top_y);
    // Already shown: nothing moves.
    f.view.reveal(&f.doc, f.doc.lineRange(55).start);
    try std.testing.expectEqual(@as(usize, 50), f.view.top_line);
}

test "an edit lays out only the line it changed; the lines after it keep their layouts" {
    var f: Fixture = undefined;
    try f.init("a\nb\nc\nd\n", 920, 724);
    defer f.deinit();
    var list: draw.List = .init(std.testing.allocator);
    defer list.deinit();
    list.reset();
    try f.view.paint(&list, f.scene());
    const before = f.view.laid_out;
    const map = f.view.cache.metadata;
    const d_layout = f.view.cache.get(3).?;
    try f.doc.replace(.{ .start = 2, .end = 2 }, "x");
    f.view.sync(&f.doc);
    // Typing within a line keeps the map as it is: no rebuild per key (review F1-final 5).
    try std.testing.expectEqual(map, f.view.cache.metadata);
    try std.testing.expectEqual(d_layout, f.view.cache.get(3).?);
    list.reset();
    try f.view.paint(&list, f.scene());
    try std.testing.expectEqual(before + 1, f.view.laid_out);
    // An inserted line: the core counts it and the line it split as changed; "c" and "d" keep
    // their layouts under their new numbers.
    try f.doc.replace(.{ .start = 0, .end = 0 }, "new\n");
    f.view.sync(&f.doc);
    list.reset();
    try f.view.paint(&list, f.scene());
    try std.testing.expectEqual(before + 3, f.view.laid_out);
}

test "typing in a long line lays out only the piece it is in; the line keeps its layout (review F1-final 3)" {
    // "top", then 96,000 bytes of words of 1 to 9 letters on one line, then "end".
    const gpa = std.testing.allocator;
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try bytes.appendSlice(gpa, "top\n");
    var prng: std.Random.DefaultPrng = .init(7);
    while (bytes.items.len < 4 + 96_000) {
        for (0..prng.random().intRangeAtMost(usize, 1, 9)) |_| try bytes.append(gpa, 'a' + prng.random().uintLessThan(u8, 26));
        try bytes.append(gpa, ' ');
    }
    const long = bytes.items.len - 4;
    try bytes.appendSlice(gpa, "\nend");
    var f: Fixture = undefined;
    try f.init(bytes.items, 920, 724);
    defer f.deinit();
    var list: draw.List = .init(std.testing.allocator);
    defer list.deinit();
    list.reset();
    try f.view.paint(&list, f.scene());
    const l = f.view.cache.get(1).?;
    try std.testing.expect(l.pieces.items.len > 2);
    const at = f.doc.lineRange(1).start + 50_000;
    try f.doc.replace(.{ .start = at, .end = at }, "x");
    f.view.sync(&f.doc);
    list.reset();
    try f.view.paint(&list, f.scene());
    const again = f.view.lineLayout(&f.doc, 1);
    try std.testing.expectEqual(@as(*const LineLayout, l), again);
    try std.testing.expect(again.laid >= 1 and again.laid <= 3);
    try std.testing.expectEqual(long + 1, again.len);
}

test "a resize wraps every line again at the new width, without laying out its glyphs again" {
    var f: Fixture = undefined;
    try f.init(comptime "short\n" ++ repeat("word ", 60) ++ "\nend", 920, 724);
    defer f.deinit();
    var list: draw.List = .init(std.testing.allocator);
    defer list.deinit();
    list.reset();
    try f.view.paint(&list, f.scene());
    const wide = f.view.lineLayout(&f.doc, 1).rows.items.len;
    // Narrower, at the same font size.
    f.view.resize(&f.doc, 0, 700, 724, .{});
    list.reset();
    try f.view.paint(&list, f.scene());
    const l = f.view.lineLayout(&f.doc, 1);
    try std.testing.expect(l.rows.items.len > wide);
    try std.testing.expectEqual(@as(usize, 0), l.laid);
    // As a fresh layout at that width.
    var fresh: LineLayout = .{};
    defer fresh.deinit(std.testing.allocator);
    var scratch: layout.Scratch = .{};
    defer scratch.deinit(std.testing.allocator);
    try fresh.layout(std.testing.allocator, &f.fonts, f.view.docStyle(), f.view.lineBytes(&f.doc, 1), &.{}, f.view.wrap_w, &scratch);
    try std.testing.expectEqualSlices(layout.Row, fresh.rows.items, l.rows.items);
}

test "text sits on the baselines Chromium gives the reference (review A15)" {
    var fonts = test_fonts.fonts();
    const ascent = fonts.get(face_regular).ascent(14);
    // 920 wide: line 1's box at 47.47, 21.84 px lines in 1/64 px. The reference's ink puts the
    // baselines at 62 and, 18 lines down, 455 (Folio had 63 and 457).
    const lh = metrics.lineHeight(14, 1.56);
    const top: f32 = 3038.0 / 64.0;
    try std.testing.expectEqual(@as(f32, 62), lettering.top(&fonts, face_regular, 14, top, lh) + ascent);
    try std.testing.expectEqual(@as(f32, 455), lettering.top(&fonts, face_regular, 14, top + 18 * lh, lh) + ascent);
    // The controls' font can be any: their words stand by their capitals. 8.7 px tall at 12 px, on 22, their
    // middle is that of a 26 px button at 5.
    for ([_]text.FaceId{ face_regular, @import("fonts.zig").controls }) |face|
        try std.testing.expectEqual(@as(f32, 22), lettering.inButton(&fonts, face, 12, 5, 26) + fonts.get(face).ascent(12));
    // 1280 wide: line 5's box at 151.48 (54.92 + 4 lines of 1545/64), 15.488 px text: 168.
    const a15 = fonts.get(face_regular).ascent(15.488);
    const lh15 = metrics.lineHeight(15.488, 1.56);
    const top15 = metrics.layoutUnit(42.24) + metrics.layoutUnit(0.82 * 15.488) + 4 * lh15;
    try std.testing.expectEqual(@as(f32, 168), lettering.top(&fonts, face_regular, 15.488, top15, lh15) + a15);
}

test "Blink's rule: the descent is rounded before the half-leading is floored (review A15)" {
    var fonts = test_fonts.fonts();
    // 15 px JetBrains Mono: ascent 15.3 -> 15, descent 4.5 -> 5. In a 23.75 px line the
    // half-leading is (23.75 - 20) / 2 = 1.875 -> 1, so the baseline is 16; with the descent
    // left at 4.5 it would be (23.75 - 19.5) / 2 = 2.125 -> 2, and 17.
    const ascent = fonts.get(face_regular).ascent(15);
    try std.testing.expectEqual(@as(f32, 16), lettering.top(&fonts, face_regular, 15, 0, 23.75) + ascent);
}
