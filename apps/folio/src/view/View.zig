//! The writing view of design/write.html, drawn into a zui draw list: the top bar with the file's
//! tab, the editor (line numbers, the active line, soft-wrapped rows, the cursor), the `:` line,
//! the status bar, and the close prompt over a shade.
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
const icons = @import("icons.zig");

const draw = zui.draw;
const text = zui.text;
const Rect = draw.Rect;
const Color = draw.Color;
const Document = core.Document;
const Editor = core.Editor;
const LineLayout = layout.LineLayout;

const View = @This();

/// A question over everything else, with three answers.
pub const Prompt = struct {
    title: []const u8,
    /// In the order shown. Each is also picked by its first letter.
    labels: *const [3][]const u8,
    picked: Choice,
};

/// Do it, don't, or leave things as they are (Escape).
pub const Choice = enum { yes, no, cancel };

/// What the view shows besides the document.
pub const Scene = struct {
    doc: *const Document,
    ed: *const Editor,
    /// The tab's name ("binsar.md").
    name: []const u8,
    /// The status bar's name for the file: its folder and name ("journal/binsar.md").
    label: []const u8,
    /// The question, when one is up.
    prompt: ?Prompt = null,
};

/// The faces `fonts` must hold: regular, then bold.
pub const face_regular: text.FaceId = 0;
pub const face_bold: text.FaceId = 1;

gpa: std.mem.Allocator,
fonts: *const text.Fonts,
/// The font's family as the status bar names it.
font_name: []const u8,
theme: *const theme_mod.Theme = &theme_mod.gruvbox,
m: metrics.Metrics = metrics.Metrics.forSize(0, 0),
gutter: metrics.Gutter = .{ .width = 0, .numbers_right = 0 },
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

/// What a click needs of a frame: the scroll anchor, the sizes, and whether the close prompt was
/// up in it.
pub const Placed = struct {
    top_line: usize,
    top_y: f32,
    m: metrics.Metrics,
    gutter: metrics.Gutter,
    prompt: bool,
};

pub fn init(gpa: std.mem.Allocator, fonts: *const text.Fonts, font_name: []const u8) View {
    return .{ .gpa = gpa, .fonts = fonts, .font_name = font_name };
}

pub fn deinit(v: *View) void {
    var it = v.cache.valueIterator();
    while (it.next()) |l| v.freeLayout(l.*);
    v.cache.deinit(v.gpa);
    for (v.spare.items) |l| v.freeLayout(l);
    v.spare.deinit(v.gpa);
    v.scratch.deinit(v.gpa);
    v.layout_scratch.deinit(v.gpa);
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
    return .{ .face = face_regular, .size = v.m.doc };
}

/// Sets the window's logical size. Wrapping and the sizes follow it.
pub fn resize(v: *View, doc: *const Document, width: f32, height: f32) void {
    // At the very top, the top stays at the padding of the new size.
    if (v.top_line == 0 and v.top_y >= v.m.pad_top) v.top_y = std.math.inf(f32);
    v.m = .forSize(width, height);
    v.digits = 0;
    v.sync(doc);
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
    const wrap_w = @max(v.m.width - v.gutter.width - v.m.pad_right, 1);
    if (wrap_w != v.wrap_w) {
        v.wrap_w = wrap_w;
        // Glyph positions don't depend on the width: every line keeps them and wraps again.
        var it = v.cache.valueIterator();
        while (it.next()) |l| l.*.stale = true;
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
    v.settle(doc);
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
    var keep: std.AutoHashMapUnmanaged(usize, *LineLayout) = .empty;
    var all = v.cache.iterator();
    while (all.next()) |e| if (e.key_ptr.* < c.first) keep.put(v.gpa, e.key_ptr.*, e.value_ptr.*) catch v.freeLayout(e.value_ptr.*);
    for (moved.items) |e| keep.put(v.gpa, e.line, e.l) catch v.freeLayout(e.l);
    v.cache.deinit(v.gpa);
    v.cache = keep;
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
    const live = v.place(false);
    if (v.shown) |pl| v.put(pl);
    return live;
}

pub fn back(v: *View, live: Placed) void {
    v.put(live);
}

/// Whether the frame on screen shows the close prompt, as far as a prompt that is up goes: with
/// no frame presented yet, yes.
pub fn promptShown(v: *const View) bool {
    return if (v.shown) |pl| pl.prompt else true;
}

/// Whether the frame on screen shows the close prompt (no frame yet: no).
pub fn promptOnScreen(v: *const View) bool {
    return if (v.shown) |pl| pl.prompt else false;
}

fn place(v: *const View, prompt: bool) Placed {
    return .{ .top_line = v.top_line, .top_y = v.top_y, .m = v.m, .gutter = v.gutter, .prompt = prompt };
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
    const cached = v.cache.get(line);
    if (cached) |l| if (!l.stale) return l;
    const l = cached orelse v.spare.pop() orelse blk: {
        const fresh = v.gpa.create(LineLayout) catch return v.emptyLayout();
        fresh.* = .{};
        break :blk fresh;
    };
    const bytes = v.lineBytes(doc, line);
    l.layout(v.gpa, v.fonts, v.docStyle(), bytes, v.wrap_w, &v.layout_scratch) catch {
        if (cached != null) _ = v.cache.remove(line);
        v.retire(l);
        return v.emptyLayout();
    };
    l.stale = false;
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
    return .{ .x = 0, .y = v.m.editorTop(), .w = v.m.width, .h = v.m.editorHeight() };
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
    const limit = v.lowest(doc);
    if (v.top_line > limit.line or (v.top_line == limit.line and v.top_y < limit.y)) {
        v.top_line = limit.line;
        v.top_y = limit.y;
    }
}

const Anchor = struct { line: usize, y: f32 };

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
        return doc.lineRange(line).start + l.hit(0, x - v.gutter.width);
    }
    while (true) : (line += 1) {
        const l = v.lineLayout(doc, line);
        const h = @as(f32, @floatFromInt(l.rows.items.len)) * v.m.line_h;
        if (y < line_y + h or line + 1 == count) {
            const r: usize = @intFromFloat(std.math.clamp(@floor((y - line_y) / v.m.line_h), 0, @as(f32, @floatFromInt(l.rows.items.len - 1))));
            return doc.lineRange(line).start + l.hit(r, x - v.gutter.width);
        }
        line_y += h;
    }
}

/// Which of the close prompt's answers is at window point (`x`, `y`), if any.
pub fn promptAt(v: *const View, x: f32, y: f32) ?Choice {
    const g = v.promptGeometry();
    for (0..3) |i| if (g.button(i).contains(x, y)) return @fromBackingInt(@intCast(i));
    return null;
}

/// Whether window point (`x`, `y`) is on the tab's close button.
pub fn onTabClose(v: *const View, name: []const u8, x: f32, y: f32) bool {
    return v.tabGeometry(name).close.contains(x, y);
}

/// Whether window point (`x`, `y`) is on the top bar's empty part, where a press drags the window.
pub fn onBar(v: *const View, name: []const u8, x: f32, y: f32) bool {
    return y < v.m.bar_h and !v.tabGeometry(name).tab.contains(x, y);
}

// ── Drawing ──

/// Element keys (rows use `rowKey`).
const Key = enum(u64) { back = 1, bar, tab, badge, file, right, command, shade, prompt };

fn rowKey(line: usize, row: usize) u64 {
    return (1 << 63) | (@as(u64, line) << 16) | @min(row, 0xffff);
}

/// Where text of face `face` at `size` starts (the top of its ascent) to sit in a CSS line box
/// `h` high at `y`, placed as Chromium places it (review A15): the font's ascent and descent each
/// rounded to whole pixels, the half-leading floored to a whole pixel, and the baseline drawn on
/// the nearest pixel row (Skia snaps text vertically). `h` is in Blink's layout units, as
/// `metrics.lineHeight` gives it. The reference's rows, measured at 920 px, all agree with this
/// model, and Folio's were 1 px low (2 px on some lines) with the unrounded metrics.
fn centredTop(v: *const View, face: text.FaceId, size: f32, y: f32, h: f32) f32 {
    const f = v.fonts.get(face);
    const ascent = f.ascent(size);
    const a = @round(ascent);
    const d = @round(f.lineHeight(size) - ascent);
    const half = @floor((h - (a + d)) / 2);
    return @floor(y + half + a + 0.5) - ascent;
}

/// Where text goes in one of the reference's buttons (`#app button`: inline-flex, its items
/// centred, `line-height: 1.3`) whose box is `h` high at `y`: the line box, 1.3 of the font size,
/// is centred in the box, then the text is put in it as `centredTop` puts it (review A15). The
/// tab's name sat 1 px low when centred on the whole box: at 12 px the line box (15.59) is
/// shorter than the font (16), so Blink's floored half-leading is -1.
fn buttonTop(v: *const View, face: text.FaceId, size: f32, y: f32, h: f32) f32 {
    const line = metrics.lineHeight(size, 1.3);
    return v.centredTop(face, size, y + metrics.layoutUnit((metrics.layoutUnit(h) - line) / 2), line);
}

/// Fills `list` with the whole view.
pub fn paint(v: *View, list: *draw.List, s: Scene) error{OutOfMemory}!void {
    // Scrolling through a long file lays out every line it passes: past this many, start again
    // with only what is on screen (and the end, for `lowest`).
    if (v.cache.count() > max_cached) v.forgetAll();
    const m = &v.m;
    const t = v.theme;
    list.reset();
    try list.element(@backingInt(Key.back));
    try list.box(.{ .x = 0, .y = 0, .w = m.width, .h = m.bar_h }, .{ .fill = t.strip }, null);
    try list.box(v.editorRect(), .{ .fill = t.bg }, null);
    try list.box(.{ .x = 0, .y = m.footerTop(), .w = m.width, .h = m.footer_h }, .{ .fill = t.strip }, null);

    try v.paintTab(list, s.name);
    try v.paintRows(list, s);
    if (s.ed.mode == .command) try v.paintCommand(list, s.ed);
    try v.paintStatus(list, s);
    if (s.prompt) |*p| try v.paintPrompt(list, p);
    v.painted = v.place(s.prompt != null);
}

const TabGeometry = struct { tab: Rect, icon: Rect, name_x: f32, close: Rect };

fn tabGeometry(v: *const View, name: []const u8) TabGeometry {
    const m = &v.m;
    const name_w = text.measure(v.fonts, .{ .size = m.small }, name);
    const x = m.inset;
    const y: f32 = 5;
    const icon_y = y + (m.slot - m.tab_icon) / 2;
    const icon: Rect = .{ .x = x + m.tab_pad, .y = icon_y, .w = m.tab_icon, .h = m.tab_icon };
    const name_x = icon.right() + m.tab_gap_in;
    const close: Rect = .{ .x = name_x + name_w + m.tab_gap, .y = icon_y, .w = m.tab_icon, .h = m.tab_icon };
    return .{
        .tab = .{ .x = x, .y = y, .w = close.right() + m.tab_pad - x, .h = m.slot },
        .icon = icon,
        .name_x = name_x,
        .close = close,
    };
}

fn paintTab(v: *View, list: *draw.List, name: []const u8) !void {
    const m = &v.m;
    const t = v.theme;
    const g = v.tabGeometry(name);
    try list.element(@backingInt(Key.tab));
    try list.box(g.tab, .{ .radius = m.tab_radius, .exponent = curve_exponent, .fill = t.current }, null);
    try icons.add(list, .markdown, g.icon, t.accent);
    const style: text.Style = .{ .size = m.small };
    _ = try text.addText(list, v.fonts, style, g.name_x, v.buttonTop(face_regular, m.small, g.tab.y, g.tab.h), t.text, name, null);
    try icons.add(list, .close, g.close, t.text);
}

/// The reference's `--curve`, CSS `corner-shape: superellipse(1.55)`: the exponent 2^1.55. It
/// shapes the tab and the mode badge (and in the reference every other button).
pub const curve_exponent: f32 = 2.9282032;
/// The mode badge's corners: `--curve` too (`#mode` is in the reference's `corner-shape` list).
/// Sharing the tab's curve lets the window's corner run parallel to both (`chrome.radius`).
pub const badge_exponent: f32 = curve_exponent;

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
            const box: Rect = .{ .x = 0, .y = y, .w = m.width, .h = m.line_h };
            if (active) try list.box(box, .{ .fill = t.current }, null);
            try v.paintMarks(list, s, start, l, row, ri, y);
            if (ri == 0) {
                var buf: [24]u8 = undefined;
                const num = std.fmt.bufPrint(&buf, "{d}", .{line + 1}) catch unreachable;
                const w = text.measure(v.fonts, num_style, num);
                _ = try text.render.addMeasured(list, v.fonts, num_style, v.gutter.numbers_right - w, v.centredTop(face_regular, m.num_size, y, num_h), if (active) t.accent else t.dim, num, w, null);
            }
            const top = v.centredTop(face_regular, m.doc, y, m.line_h);
            const x0 = v.gutter.width - l.rowX(row);
            const p = l.pieceOf(row);
            try v.addRun(list, p, bytes[p.start..][0..p.len], row.first, row.end, x0, top, t.text);
            // The `:` line and the prompt take the keyboard: the reference hides the cursor then.
            if (active and s.prompt == null and s.ed.mode != .command) {
                const at: u32 = @intCast(s.ed.cursor - start);
                const c = l.caret(at);
                if (c.row == ri) {
                    const cx = v.gutter.width + c.x;
                    if (s.ed.mode == .insert) {
                        try list.box(.{ .x = cx, .y = y, .w = 2, .h = m.line_h }, .{ .fill = t.text }, null);
                    } else {
                        const block: Rect = .{ .x = cx, .y = y, .w = c.w, .h = m.line_h };
                        try list.box(block, .{ .fill = t.blockOver(t.current) }, null);
                        // The letter under the block, as the difference blend shows it.
                        const end = if (at < bytes.len) layout.clusterEnd(bytes, at) else at;
                        if (end > at and bytes[at] != '\t') {
                            try list.pushClip(block);
                            _ = try text.addText(list, v.fonts, doc_style, cx, top, t.blockOver(t.text), bytes[at..end], null);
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
    if (s.ed.preview) |p| if (p.start < to and p.end > from) {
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
    try list.box(.{ .x = v.gutter.width + x0, .y = y + 1, .w = x1 - x0, .h = v.m.line_h - 2 }, .{ .radius = 2, .fill = color }, null);
}

/// Draws stops `first` to `end` of piece `p` (a row; `bytes` are the piece's), as runs between
/// tabs, shifted by `x0`.
fn addRun(v: *View, list: *draw.List, p: *const layout.Piece, bytes: []const u8, first: u32, end: u32, x0: f32, top: f32, color: Color) !void {
    const stops = p.stops.items;
    var i = first;
    while (i < end) {
        if (stops[i].kind == .tab) {
            i += 1;
            continue;
        }
        var j = i;
        while (j < end and stops[j].kind != .tab) j += 1;
        const from = stops[i].at;
        const to = if (j < stops.len) stops[j].at else @as(u32, @intCast(bytes.len));
        const right = p.xAt(j);
        _ = try text.render.addMeasured(list, v.fonts, v.docStyle(), x0 + stops[i].x, top, color, bytes[from..to], right - stops[i].x, null);
        i = j;
    }
}

fn paintCommand(v: *View, list: *draw.List, ed: *const Editor) !void {
    const m = &v.m;
    const t = v.theme;
    const h = m.cmdHeight();
    const y = m.footerTop() - h;
    try list.element(@backingInt(Key.command));
    try list.box(.{ .x = 0, .y = y, .w = m.width, .h = h }, .{ .fill = t.side }, null);
    try list.box(.{ .x = 0, .y = y, .w = m.width, .h = 1 }, .{ .fill = t.line }, null);
    const top = v.centredTop(face_regular, m.doc, y + 1 + m.cmd_pad_v, m.line_h);
    const style = v.docStyle();
    const sign = switch (ed.prompt) {
        .ex => ":",
        .forward => "/",
        .back => "?",
    };
    const sign_w = try text.addText(list, v.fonts, style, m.cmd_pad_h, top, t.text, sign, null);
    const x = m.cmd_pad_h + sign_w;
    const room = @max(m.width - x - m.cmd_pad_h, 1);
    // The end of a long one stays in view: that is where typing goes on.
    const w = text.measure(v.fonts, style, ed.command.items);
    const over = @max(w - room, 0);
    try list.pushClip(.{ .x = x, .y = y, .w = room + 1, .h = h });
    _ = try text.render.addMeasured(list, v.fonts, style, x - over, top, t.text, ed.command.items, w, null);
    // The input's caret.
    try list.box(.{ .x = x + w - over, .y = y + 1 + m.cmd_pad_v + (m.line_h - m.doc * 1.2) / 2, .w = 1, .h = m.doc * 1.2 }, .{ .fill = t.text }, null);
    try list.popClip();
}

const BadgeGeometry = struct { badge: Rect, icon: Rect, name: []const u8, name_x: f32, name_w: f32 };

/// The status bar's mode badge: `1.75em` high, centred in the bar, `--inset` from the left;
/// padded `.76em` each side, then the icon (`1.26em`), a gap (`.55em`) and the mode's name.
fn badgeGeometry(v: *const View, mode: Editor.Mode, vim_keys: bool) BadgeGeometry {
    const m = &v.m;
    const name = if (!vim_keys) "EDIT" else switch (mode) {
        .normal => "NORMAL",
        .insert => "INSERT",
        .command => "COMMAND",
        .visual => "VISUAL",
        .visual_line => "VISUAL LINE",
    };
    const bh = m.badgeH();
    const pad = 0.76 * m.foot;
    // The Vim sign only while the Vim keys are on.
    const icon = if (vim_keys) 1.26 * m.foot else 0;
    const gap = if (vim_keys) 0.55 * m.foot else 0;
    const name_w = text.measure(v.fonts, .{ .face = face_bold, .size = m.foot }, name);
    const badge: Rect = .{ .x = m.inset, .y = m.footerTop() + (m.footer_h - bh) / 2, .w = 2 * pad + icon + gap + name_w, .h = bh };
    return .{
        .badge = badge,
        .icon = .{ .x = badge.x + pad, .y = badge.y + (bh - icon) / 2, .w = icon, .h = icon },
        .name = name,
        .name_x = badge.x + pad + icon + gap,
        .name_w = name_w,
    };
}

/// The file's tab in the top bar, as drawn (before snapping).
pub fn tabRect(v: *const View, name: []const u8) Rect {
    return v.tabGeometry(name).tab;
}

/// The mode badge in the status bar, as drawn (before snapping).
pub fn badgeRect(v: *const View, mode: Editor.Mode, vim_keys: bool) Rect {
    return v.badgeGeometry(mode, vim_keys).badge;
}

fn paintStatus(v: *View, list: *draw.List, s: Scene) !void {
    const m = &v.m;
    const t = v.theme;
    const ed = s.ed;
    const y = m.footerTop();
    const foot: text.Style = .{ .size = m.foot };
    const bold: text.Style = .{ .face = face_bold, .size = m.foot };

    // The mode badge.
    const vim_keys = ed.shared.vim_keys;
    const g = v.badgeGeometry(ed.mode, vim_keys);
    const badge = g.badge;
    try list.element(@backingInt(Key.badge));
    try list.box(badge, .{ .radius = m.badge_radius, .exponent = badge_exponent, .fill = t.badgeFor(if (!vim_keys) .edit else switch (ed.mode) {
        .insert => .insert,
        .visual, .visual_line => .visual,
        .normal, .command => .edit,
    }) }, null);
    if (vim_keys) try icons.add(list, .vim, g.icon, t.on);
    _ = try text.render.addMeasured(list, v.fonts, bold, g.name_x, v.buttonTop(face_bold, m.foot, badge.y, badge.h), t.on, g.name, g.name_w, null);

    // The position and font on the right, laid out first so the left side can stop short of them.
    const doc = s.doc;
    const line = doc.lineOf(ed.cursor);
    const l = v.lineLayout(doc, line);
    const col = l.column(@intCast(ed.cursor - doc.lineRange(line).start));
    var buf: [48]u8 = undefined;
    const pos = std.fmt.bufPrint(&buf, "{d}:{d}", .{ line + 1, col + 1 }) catch unreachable;
    const pos_w = text.measure(v.fonts, bold, pos);
    const font_w = text.measure(v.fonts, foot, v.font_name);
    const pos_x = m.width - m.inset - pos_w;
    const font_x = pos_x - m.foot_gap - font_w;
    try list.element(@backingInt(Key.right));
    _ = try text.render.addMeasured(list, v.fonts, foot, font_x, v.buttonTop(face_regular, m.foot, y, m.footer_h), t.muted, v.font_name, font_w, null);
    _ = try text.render.addMeasured(list, v.fonts, bold, pos_x, v.centredTop(face_bold, m.foot, y, m.footer_h), t.text, pos, pos_w, null);

    // The file, whether it changed, and the editor's message.
    try list.element(@backingInt(Key.file));
    const top = v.centredTop(face_regular, m.foot, y, m.footer_h);
    const most = font_x - m.foot_gap;
    var x = badge.right() + m.foot_gap - 0.35 * m.foot;
    x += try text.addText(list, v.fonts, foot, x, top, t.text, s.label, @max(most - x, 0));
    if (doc.dirty()) x += try text.addText(list, v.fonts, foot, x, top, t.muted, " [+]", @max(most - x, 0));
    const msg = ed.message.text();
    if (ed.message.kind != .none and msg.len > 0) {
        x += m.foot_gap;
        const color = if (ed.message.kind == .err) t.red else t.aqua;
        _ = try text.addText(list, v.fonts, foot, x, top, color, msg, @max(most - x, 0));
    }
}

pub const PromptGeometry = struct {
    box: Rect,
    title_top: f32,
    first: f32,
    button_h: f32,
    pad: f32,

    pub fn button(g: PromptGeometry, i: usize) Rect {
        return .{ .x = g.box.x + g.pad, .y = g.first + @as(f32, @floatFromInt(i)) * g.button_h, .w = g.box.w - 2 * g.pad, .h = g.button_h };
    }
};

/// The reference's `#dialog`: `min(94%, 555px)` wide, 14% from the top, centred, 6 px padding;
/// a line of text (`p`, 1em margin) and buttons padded `.48em .9em`.
pub fn promptGeometry(v: *const View) PromptGeometry {
    const m = &v.m;
    const w = @min(0.94 * m.width, 555);
    const em = m.small;
    const pad: f32 = 6;
    const text_h = 1.3 * em;
    const button_h = 2 * 0.48 * em + text_h;
    const h = 2 * pad + (em + text_h + em) + 3 * button_h;
    const box: Rect = .{ .x = @round((m.width - w) / 2), .y = @round(0.14 * m.height), .w = w, .h = h };
    return .{ .box = box, .title_top = box.y + pad + em, .first = box.y + pad + 2 * em + text_h, .button_h = button_h, .pad = pad };
}

fn paintPrompt(v: *View, list: *draw.List, p: *const Prompt) !void {
    const m = &v.m;
    const t = v.theme;
    const g = v.promptGeometry();
    const style: text.Style = .{ .size = m.small };
    const em = m.small;
    try list.element(@backingInt(Key.shade));
    try list.box(.{ .x = 0, .y = 0, .w = m.width, .h = m.height }, .{ .fill = Color.black.withAlpha(shade_alpha) }, null);
    try list.element(@backingInt(Key.prompt));
    // `#dialog` is in the reference's `corner-shape: var(--curve)` list; its buttons aren't (only
    // `#popup button` is), so they keep round corners. The shadow follows the box's shape.
    try list.box(g.box, .{
        .radius = 9,
        .exponent = curve_exponent,
        .fill = t.side,
        .border = .{ .width = 1, .color = t.dialogBorder() },
    }, .{ .dy = 8, .blur = 24, .color = Color.black.withAlpha(shade_alpha) });
    _ = try text.addText(list, v.fonts, style, g.box.x + g.pad + em, g.title_top, t.muted, p.title, g.box.w - 2 * (g.pad + em));
    const hint_style: text.Style = .{ .size = 0.93 * em };
    for (p.labels, 0..) |label, i| {
        const r = g.button(i);
        const selected = @backingInt(p.picked) == i;
        var hint_buf: [8]u8 = undefined;
        const hint = std.fmt.bufPrint(&hint_buf, "{c}{s}", .{ std.ascii.toLower(label[0]), if (i == 2) "  Esc" else "" }) catch unreachable;
        if (selected) try list.box(r, .{ .radius = 4, .exponent = draw.circle_exponent, .fill = t.sel }, null);
        const top = v.buttonTop(face_regular, em, r.y, r.h);
        _ = try text.addText(list, v.fonts, style, r.x + 0.9 * em, top, if (selected) t.accent else t.text, label, null);
        const hw = text.measure(v.fonts, hint_style, hint);
        _ = try text.render.addMeasured(list, v.fonts, hint_style, r.right() - 0.9 * em - hw, v.buttonTop(face_regular, 0.93 * em, r.y, r.h), t.muted, hint, hw, null);
    }
}

/// The most line layouts kept (see `paint`).
const max_cached = 4096;

/// The reference's `#0005`: black at 0x55 of 0xff.
const shade_alpha: f32 = 85.0 / 255.0;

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
        f.view = .init(gpa, &f.fonts, "JetBrains Mono");
        f.view.resize(&f.doc, w, h);
    }

    fn deinit(f: *Fixture) void {
        f.view.deinit();
        f.ed.deinit();
        f.shared.deinit();
        f.doc.deinit();
    }

    fn scene(f: *const Fixture) Scene {
        return .{ .doc = &f.doc, .ed = &f.ed, .name = "binsar.md", .label = "journal/binsar.md" };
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
    try f.view.paint(&list, f.scene());
    const before = f.view.laid_out;
    const map = f.view.cache.metadata;
    const d_layout = f.view.cache.get(3).?;
    try f.doc.replace(.{ .start = 2, .end = 2 }, "x");
    f.view.sync(&f.doc);
    // Typing within a line keeps the map as it is: no rebuild per key (review F1-final 5).
    try std.testing.expectEqual(map, f.view.cache.metadata);
    try std.testing.expectEqual(d_layout, f.view.cache.get(3).?);
    try f.view.paint(&list, f.scene());
    try std.testing.expectEqual(before + 1, f.view.laid_out);
    // An inserted line: the core counts it and the line it split as changed; "c" and "d" keep
    // their layouts under their new numbers.
    try f.doc.replace(.{ .start = 0, .end = 0 }, "new\n");
    f.view.sync(&f.doc);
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
    try f.view.paint(&list, f.scene());
    const l = f.view.cache.get(1).?;
    try std.testing.expect(l.pieces.items.len > 2);
    const at = f.doc.lineRange(1).start + 50_000;
    try f.doc.replace(.{ .start = at, .end = at }, "x");
    f.view.sync(&f.doc);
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
    try f.view.paint(&list, f.scene());
    const wide = f.view.lineLayout(&f.doc, 1).rows.items.len;
    // Narrower, at the same font size (it steps down below 800).
    f.view.resize(&f.doc, 820, 724);
    try f.view.paint(&list, f.scene());
    const l = f.view.lineLayout(&f.doc, 1);
    try std.testing.expect(l.rows.items.len > wide);
    try std.testing.expectEqual(@as(usize, 0), l.laid);
    // As a fresh layout at that width.
    var fresh: LineLayout = .{};
    defer fresh.deinit(std.testing.allocator);
    var scratch: layout.Scratch = .{};
    defer scratch.deinit(std.testing.allocator);
    try fresh.layout(std.testing.allocator, &f.fonts, f.view.docStyle(), f.view.lineBytes(&f.doc, 1), f.view.wrap_w, &scratch);
    try std.testing.expectEqualSlices(layout.Row, fresh.rows.items, l.rows.items);
}

test "a cursor move redraws only the rows it left and entered and the status bar's position" {
    var f: Fixture = undefined;
    try f.init("one\ntwo\nthree\nfour\nfive\n", 920, 724);
    defer f.deinit();
    const gpa = std.testing.allocator;
    var list: draw.List = .init(gpa);
    defer list.deinit();
    var damage: draw.Damage = .init(gpa);
    defer damage.deinit();
    const scale: draw.Scale = .whole(1);
    try f.view.paint(&list, f.scene());
    _ = try damage.compute(&list, scale, 920, 724);
    // Nothing changed: nothing to redraw.
    try f.view.paint(&list, f.scene());
    try std.testing.expect((try damage.compute(&list, scale, 920, 724)).isEmpty());
    // Down one line.
    _ = try f.ed.input(.{ .text = "j" });
    try f.view.paint(&list, f.scene());
    const region = try damage.compute(&list, scale, 920, 724);
    const b = region.bounds();
    const row_top: i32 = @intFromFloat(@floor(f.view.m.editorTop() + f.view.top_y));
    const lh = f.view.m.line_h;
    // The two rows, and the footer: nothing from rows three to five. The tracker pads each
    // element's bounds by a few pixels for antialiasing and ink.
    const slack = 4;
    for (region.items()) |r| {
        const in_rows = r.y0 >= row_top - slack and r.y1 <= row_top + @as(i32, @intFromFloat(@ceil(2 * lh))) + slack;
        const in_footer = r.y0 >= @as(i32, @intFromFloat(@floor(f.view.m.footerTop())));
        if (!(in_rows or in_footer)) std.debug.print("damaged {any}, rows from {d}\n", .{ r, row_top });
        try std.testing.expect(in_rows or in_footer);
    }
    try std.testing.expect(b.y1 > @as(i32, @intFromFloat(f.view.m.footerTop())));
}

test "text sits on the baselines Chromium gives the reference (review A15)" {
    var fonts = test_fonts.fonts();
    var v: View = .{ .gpa = std.testing.allocator, .fonts = &fonts, .font_name = "JetBrains Mono" };
    defer v.deinit();
    const ascent = fonts.get(face_regular).ascent(14);
    // 920 wide: line 1's box at 47.47, 21.84 px lines in 1/64 px. The reference's ink puts the
    // baselines at 62 and, 18 lines down, 455 (Folio had 63 and 457).
    const lh = metrics.lineHeight(14, 1.56);
    const top: f32 = 3038.0 / 64.0;
    try std.testing.expectEqual(@as(f32, 62), v.centredTop(face_regular, 14, top, lh) + ascent);
    try std.testing.expectEqual(@as(f32, 455), v.centredTop(face_regular, 14, top + 18 * lh, lh) + ascent);
    // The tab's 12 px name in its 26 px button at 5: baseline 21 (Folio had 22).
    const a12 = fonts.get(face_regular).ascent(12);
    try std.testing.expectEqual(@as(f32, 21), v.buttonTop(face_regular, 12, 5, 26) + a12);
    // 1280 wide: line 5's box at 151.48 (54.92 + 4 lines of 1545/64), 15.488 px text: 168.
    const a15 = fonts.get(face_regular).ascent(15.488);
    const lh15 = metrics.lineHeight(15.488, 1.56);
    const top15 = metrics.layoutUnit(42.24) + metrics.layoutUnit(0.82 * 15.488) + 4 * lh15;
    try std.testing.expectEqual(@as(f32, 168), v.centredTop(face_regular, 15.488, top15, lh15) + a15);
}

test "Blink's rule: the descent is rounded before the half-leading is floored (review A15)" {
    var fonts = test_fonts.fonts();
    var v: View = .{ .gpa = std.testing.allocator, .fonts = &fonts, .font_name = "JetBrains Mono" };
    defer v.deinit();
    // 15 px JetBrains Mono: ascent 15.3 -> 15, descent 4.5 -> 5. In a 23.75 px line the
    // half-leading is (23.75 - 20) / 2 = 1.875 -> 1, so the baseline is 16; with the descent
    // left at 4.5 it would be (23.75 - 19.5) / 2 = 2.125 -> 2, and 17.
    const ascent = fonts.get(face_regular).ascent(15);
    try std.testing.expectEqual(@as(f32, 16), v.centredTop(face_regular, 15, 0, 23.75) + ascent);
}

test "the tab's name is drawn on the rows the reference's is: 12 to 20 at 920 wide (review A15)" {
    var f: Fixture = undefined;
    try f.init("abc\n", 920, 724);
    defer f.deinit();
    const gpa = std.testing.allocator;
    var list: draw.List = .init(gpa);
    defer list.deinit();
    try f.view.paint(&list, f.scene());
    var cache: text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    var renderer: text.Renderer = .{ .fonts = f.view.fonts, .cache = &cache };
    const w = 920;
    const h = 724;
    const pixels = try gpa.alloc(u32, w * h);
    defer gpa.free(pixels);
    @memset(pixels, 0);
    var canvas: draw.Canvas = .init(pixels, w, h, .argb8888, .whole(1));
    draw.replay(&canvas, &list, &.{draw.DeviceRect.whole(w, h)}, .{ .text = renderer.textRenderer() });
    // The name's columns; rows with a bright pixel (the text is light on a dark tab).
    const g = f.view.tabGeometry("binsar.md");
    const x0: usize = @intFromFloat(@ceil(g.name_x));
    const x1: usize = x0 + 60;
    var first: ?usize = null;
    var last: usize = 0;
    for (0..40) |y| {
        for (x0..x1) |x| {
            const px = pixels[y * w + x];
            const bright = @max(px >> 16 & 0xff, px >> 8 & 0xff, px & 0xff);
            if (bright > 150) {
                if (first == null) first = y;
                last = y;
                break;
            }
        }
    }
    try std.testing.expectEqual(@as(?usize, 12), first);
    try std.testing.expectEqual(@as(usize, 20), last);
}

test "the close prompt has the reference's --curve corners; its buttons stay round (review A16)" {
    var f: Fixture = undefined;
    try f.init("abc\n", 920, 724);
    defer f.deinit();
    var list: draw.List = .init(std.testing.allocator);
    defer list.deinit();
    var scene = f.scene();
    scene.prompt = .{ .title = "Save changes to binsar.md?", .labels = &.{ "Save", "Discard", "Cancel" }, .picked = .no };
    try f.view.paint(&list, scene);
    const g = f.view.promptGeometry();
    var dialog: ?draw.canvas.BoxStyle = null;
    var selected: ?draw.canvas.BoxStyle = null;
    for (list.commands.items) |c| switch (c) {
        .box => |b| {
            if (std.meta.eql(b.rect, g.box)) {
                dialog = b.style;
                // The shadow is drawn from the same box, so it takes the same corners.
                try std.testing.expect(b.shadow != null);
            }
            if (std.meta.eql(b.rect, g.button(1))) selected = b.style;
        },
        else => {},
    };
    try std.testing.expectEqual(@as(f32, 9), dialog.?.radius);
    try std.testing.expectEqual(curve_exponent, dialog.?.exponent);
    try std.testing.expectEqual(@as(f32, 4), selected.?.radius);
    try std.testing.expectEqual(draw.circle_exponent, selected.?.exponent);
}
