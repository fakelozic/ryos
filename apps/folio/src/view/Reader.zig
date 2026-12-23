//! A file as it is meant to be read: Markdown with its signs gone, plain text as it is. It only looks at
//! the text; nothing here can change a byte of it.
//!
//! **Units.** A file is a row of `Unit`s: a paragraph, a heading, a line of code, a row of a table. Only
//! those on screen are laid out, and the place on screen is a unit and how far down it is, as in View.zig.
//!
//! **Where things come from.** What a unit shows knows its place in the source (`Laid.map`), so going to
//! the source and back stays at the same passage.
//!
//! HTML and images are shown as they are written, and nothing is ever loaded.

const std = @import("std");
const zui = @import("zui");
const core = @import("core");
const blocks = @import("../markdown/blocks.zig");
const entity = @import("../markdown/entity.zig");
const inl = @import("../markdown/inline.zig");
const source = @import("../markdown/source.zig");
const Family = @import("fonts.zig").Family;
const layout = @import("layout.zig");
const lettering = @import("lettering.zig");
const metrics = @import("metrics.zig");
const Theme = @import("theme.zig").Theme;
const icons = @import("icons.zig");
const View = @import("View.zig");

const draw = zui.draw;
const text = zui.text;
const Rect = draw.Rect;
const Document = core.Document;
const LineLayout = layout.LineLayout;
const Look = source.Look;

const Reader = @This();
const none = blocks.none;

/// A part of the file that is laid out on its own.
pub const Unit = struct {
    /// Of `Doc.blocks`; `none`: an item with nothing in it, or a line of a plain file.
    block: u32,
    /// Of the block: a line of code, a row of a table.
    line: u32 = 0,
    parent: u32 = none,
    /// How many quotes and items had begun before it: those after are begun by it, and it has their signs.
    opened: u32 = 0,
};

/// A place in what is shown: a byte of a unit's text.
pub const Pos = struct {
    unit: u32,
    at: u32,

    fn before(a: Pos, b: Pos) bool {
        return a.unit < b.unit or (a.unit == b.unit and a.at < b.at);
    }
};

/// Where the file is scrolled to.
pub const Anchor = struct { unit: u32 = 0, y: f32 = std.math.inf(f32) };

/// A place in the source and how far down it is on screen.
pub const Place = struct { at: usize, y: f32 };

pub const LinkRef = struct { unit: u32, index: u32 };

const Link = struct {
    start: u32,
    end: u32,
    /// Where it goes, owned.
    to: []u8,
};

/// `text[at..]` came from `src` on in the source.
const Map = struct { at: u32, src: u32 };

/// A stretch of a unit that wraps on its own.
const Flow = struct {
    start: u32,
    end: u32,
    x: f32,
    y: f32,
    l: LineLayout = .{},
};

/// A unit laid out.
const Laid = struct {
    text: std.ArrayList(u8) = .empty,
    spans: std.ArrayList(source.Span) = .empty,
    map: std.ArrayList(Map) = .empty,
    links: std.ArrayList(Link) = .empty,
    /// One under the other, or a table's cells side by side.
    flows: std.ArrayList(Flow) = .empty,
    /// Space above it, then its own height.
    above: f32 = 0,
    height: f32 = 0,
    /// From the column's left edge.
    left: f32 = 0,
    size: f32 = 0,
    row_h: f32 = 0,

    fn deinit(l: *Laid, gpa: std.mem.Allocator) void {
        l.text.deinit(gpa);
        l.spans.deinit(gpa);
        l.map.deinit(gpa);
        for (l.links.items) |k| gpa.free(k.to);
        l.links.deinit(gpa);
        for (l.flows.items) |*f| f.l.deinit(gpa);
        l.flows.deinit(gpa);
        l.* = undefined;
    }

    pub fn whole(l: *const Laid) f32 {
        return l.above + l.height;
    }

    /// The flow place `at` is in.
    fn flowOf(l: *const Laid, at: u32) ?*const Flow {
        for (l.flows.items) |*f| if (at <= f.end) return f;
        return if (l.flows.items.len == 0) null else &l.flows.items[l.flows.items.len - 1];
    }

    /// Where the source of place `at` is. Past the end it can be past the source's.
    fn sourceOf(l: *const Laid, at: u32) ?u32 {
        const m = l.map.items;
        var lo: usize = 0;
        var hi: usize = m.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (m[mid].at <= at) lo = mid + 1 else hi = mid;
        }
        if (lo == 0) return null;
        const src = m[lo - 1].src + (at - m[lo - 1].at);
        return if (lo < m.len) @min(src, m[lo].src) else src;
    }

    /// The place that shows byte `src` of the source, or the nearest before it.
    fn placeOf(l: *const Laid, src: usize) u32 {
        const m = l.map.items;
        var lo: usize = 0;
        var hi: usize = m.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (m[mid].src <= src) lo = mid + 1 else hi = mid;
        }
        if (lo == 0) return 0;
        const end = if (lo < m.len) m[lo].at else @as(u32, @intCast(l.text.items.len));
        return @intCast(@min(m[lo - 1].at + (src - m[lo - 1].src), end));
    }
};

/// What the layouts were made for: with another, none holds.
const Made = struct { family: Family = .jb, size: f32 = 0, width: f32 = 0 };

gpa: std.mem.Allocator,
fonts: *const text.Fonts,
/// What `units` were made from.
tab: u32 = 0,
version: u64 = 0,
markdown: bool = false,
doc: ?*Document = null,
parsed: blocks.Doc = .{},
units: std.ArrayList(Unit) = .empty,
made: Made = .{},
/// How high the part of the window with the text is.
area_h: f32 = 0,
cache: std.AutoHashMapUnmanaged(u32, *Laid) = .empty,
/// Of tables, by block.
columns: std.AutoHashMapUnmanaged(u32, []f32) = .empty,
top: Anchor = .{},
painted: ?Anchor = null,
/// `place` of then. When the text changed under it, the units can't tell any more.
last: ?Place = null,
shown: ?Anchor = null,
/// What is marked, from where it began to where it is now.
marked: ?[2]Pos = null,
/// What the last press marked, and what a drag from it goes by.
grab: [2]Pos = undefined,
grabbed: Grabbed = .letter,
/// The link Tab went to.
focus: ?LinkRef = null,
/// The source of the last place clicked.
clicked: ?usize = null,
/// It was scrolled, or something in it clicked, since it was opened.
moved: bool = false,

// What laying out needs while it runs.
parser: inl.Parser = .{},
joined: std.ArrayList(u8) = .empty,
starts: std.ArrayList(Map) = .empty,
flow_spans: std.ArrayList(source.Span) = .empty,
scratch: layout.Scratch = .{},
fallback: Laid = .{ .height = 20 },

pub fn init(gpa: std.mem.Allocator, fonts: *const text.Fonts) Reader {
    return .{ .gpa = gpa, .fonts = fonts };
}

pub fn deinit(r: *Reader) void {
    r.forget();
    r.parsed.deinit(r.gpa);
    r.units.deinit(r.gpa);
    r.cache.deinit(r.gpa);
    r.columns.deinit(r.gpa);
    r.parser.deinit(r.gpa);
    r.joined.deinit(r.gpa);
    r.starts.deinit(r.gpa);
    r.flow_spans.deinit(r.gpa);
    r.scratch.deinit(r.gpa);
    r.* = undefined;
}

/// Frees what a file needed, when nothing is read any more.
pub fn close(r: *Reader) void {
    const keep = .{ r.gpa, r.fonts };
    r.deinit();
    r.* = .init(keep[0], keep[1]);
}

fn forget(r: *Reader) void {
    var it = r.cache.valueIterator();
    while (it.next()) |l| {
        l.*.deinit(r.gpa);
        r.gpa.destroy(l.*);
    }
    r.cache.clearRetainingCapacity();
    var c = r.columns.valueIterator();
    while (c.next()) |w| r.gpa.free(w.*);
    r.columns.clearRetainingCapacity();
}

// ── The file ──

/// Gets ready to show `doc`, tab `tab`'s text, as `view` is set up. Call it before anything else. The
/// place on screen stays where it is in the text.
pub fn sync(r: *Reader, view: *const View, doc: *Document, tab: u32, markdown: bool) void {
    const made: Made = .{ .family = view.family, .size = view.m.doc, .width = r.column(view).w };
    const high = view.m.editorHeight();
    const same = r.doc != null and r.tab == tab and r.version == doc.version and r.markdown == markdown;
    if (same and std.meta.eql(made, r.made)) {
        r.doc = doc;
        if (r.area_h != high) {
            r.area_h = high;
            r.settle();
        }
        return;
    }
    const kept = if (r.doc != null and r.tab == tab and r.markdown == markdown and r.made.width > 0)
        (if (same) r.place() else r.last)
    else
        null;
    r.forget();
    r.area_h = high;
    r.made = made;
    r.doc = doc;
    if (!same) {
        r.tab = tab;
        r.version = doc.version;
        r.markdown = markdown;
        r.marked = null;
        r.focus = null;
        r.clicked = null;
        r.painted = null;
        r.last = null;
        r.shown = null;
        r.read() catch {
            // Not even the memory for its parts: as plain text it needs none.
            r.markdown = false;
            r.units.clearRetainingCapacity();
        };
    }
    if (kept) |k| r.show(k) else {
        if (!same) r.top = .{};
        r.settle();
    }
}

fn bytes(r: *const Reader) []const u8 {
    const d = r.doc.?;
    return d.slice(.{ .start = 0, .end = d.len() });
}

fn read(r: *Reader) error{OutOfMemory}!void {
    r.units.clearRetainingCapacity();
    if (!r.markdown) return;
    const all = r.bytes();
    try r.parsed.parse(r.gpa, all);
    const d = &r.parsed;
    var opened: u32 = 0;
    for (d.blocks.items, 0..) |*b, i| {
        opened = try r.addEmpty(opened, b.from, b.parent);
        const n: u32 = switch (b.kind) {
            .code, .html => @max(b.end - b.first, 1),
            // Without the line that says how the columns stand.
            .table => b.end - b.first - 1,
            else => 1,
        };
        const all_opened: u32 = r.openedBy(b.from);
        for (0..n) |k| {
            const line: u32 = @intCast(if (b.kind == .table and k > 0) k + 1 else k);
            try r.units.append(r.gpa, .{ .block = @intCast(i), .line = line, .parent = b.parent, .opened = if (k == 0) opened else all_opened });
        }
        opened = all_opened;
    }
    _ = try r.addEmpty(opened, none, none);
    if (r.units.items.len == 0) try r.units.append(r.gpa, .{ .block = none });
}

/// How many holders begin at or before `from`.
fn openedBy(r: *const Reader, from: u32) u32 {
    const h = r.parsed.holders.items;
    var lo: usize = 0;
    var hi: usize = h.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (h[mid].from <= from) lo = mid + 1 else hi = mid;
    }
    return @intCast(lo);
}

/// Items with nothing in them, which begin before `from` and don't hold it (`parent`), get a unit too.
fn addEmpty(r: *Reader, opened: u32, from: u32, parent: u32) error{OutOfMemory}!u32 {
    const holders = r.parsed.holders.items;
    var first = opened;
    var i = opened;
    while (i < holders.len and holders[i].from <= from) : (i += 1) {
        const holds = r.isIn(parent, i) or (i + 1 < holders.len and holders[i + 1].parent == i);
        if (holds or holders[i].kind == .quote) continue;
        try r.units.append(r.gpa, .{ .block = none, .parent = i, .opened = first });
        first = i + 1;
    }
    return first;
}

/// Whether holder `which` is `holder` or around it.
fn isIn(r: *const Reader, holder: u32, which: u32) bool {
    var h = holder;
    while (h != none and h >= which) : (h = r.parsed.holders.items[h].parent) if (h == which) return true;
    return false;
}

pub fn count(r: *const Reader) u32 {
    return @intCast(if (r.markdown) r.units.items.len else r.doc.?.lineCount());
}

fn unit(r: *const Reader, i: u32) Unit {
    return if (r.markdown) r.units.items[i] else .{ .block = none, .line = i };
}

fn blockOf(r: *const Reader, u: Unit) ?*const blocks.Block {
    return if (u.block == none) null else &r.parsed.blocks.items[u.block];
}

/// Where unit `i` begins in the source.
fn begins(r: *const Reader, i: u32) usize {
    const u = r.unit(i);
    if (!r.markdown) return r.doc.?.lineStart(i);
    const b = r.blockOf(u) orelse return if (u.parent == none) 0 else r.parsed.holders.items[u.parent].from;
    const lines = r.parsed.linesOf(b);
    return if (u.line == 0 or u.line >= lines.len) b.from else lines[u.line].start;
}

/// The unit byte `at` of the source is in, or the last before it.
fn unitAt(r: *const Reader, at: usize) u32 {
    var lo: u32 = 0;
    var hi: u32 = r.count();
    while (hi - lo > 1) {
        const mid = lo + (hi - lo) / 2;
        if (r.begins(mid) <= at) lo = mid else hi = mid;
    }
    return lo;
}

// ── Sizes, as design/write.html has them ──

/// The column the text is in: `padding: 1em 7% 8em`, no wider than 76 characters.
pub fn column(r: *const Reader, view: *const View) Rect {
    const area = view.editorRect();
    const pad = area.w * 0.07;
    const most = 76 * text.measure(r.fonts, .{ .face = view.family.face(.regular), .size = view.m.doc }, "0");
    const w = @max(@min(area.w - 2 * pad, most), 1);
    return .{ .x = area.x + (area.w - w) / 2, .y = area.y, .w = w, .h = area.h };
}

const line_height = 1.8;
const item_indent = 40;
const bar_w = 2;
/// A task's box, and the space after it.
const box_w = 13;

fn sizeOf(b: ?*const blocks.Block) f32 {
    const it = b orelse return 1;
    return if (it.kind != .heading) 1 else switch (it.level) {
        1 => 1.3,
        2 => 1.1,
        // The design has h3 bigger than h2 (a browser's own size); here none is.
        else => 1,
    };
}

/// The space CSS keeps above and below a block, in em.
fn margin(r: *const Reader, u: Unit) f32 {
    const b = r.blockOf(u) orelse return if (r.markdown) 0 else 1;
    return switch (b.kind) {
        .paragraph => if (r.tight(b.parent)) 0 else 1,
        .heading => switch (b.level) {
            1 => 0.67 * 1.3,
            2 => 0.83 * 1.1,
            else => 1,
        },
        .rule => 0.5,
        else => 1,
    };
}

fn tight(r: *const Reader, holder: u32) bool {
    if (holder == none) return false;
    const h = &r.parsed.holders.items[holder];
    return h.kind == .item and !r.parsed.lists.items[h.list].loose;
}

/// The space above or below holder `i`: a quote's, or its list's when it is the first or last item.
fn holderMargin(r: *const Reader, i: u32, side: enum { above, below }) f32 {
    const h = &r.parsed.holders.items[i];
    if (h.kind == .quote) return 1;
    const edge = if (side == .above) h.index == 0 else h.index + 1 == r.parsed.lists.items[h.list].count;
    if (!edge) return 0;
    // A list in a list has none.
    var up = h.parent;
    while (up != none) : (up = r.parsed.holders.items[up].parent) if (r.parsed.holders.items[up].kind == .item) return 0;
    return 1;
}

/// The space above unit `i`: margins that meet become one, the larger.
fn above(r: *const Reader, i: u32) f32 {
    const u = r.unit(i);
    if (i == 0) return @max(r.upper(u), @as(f32, if (r.markdown) 0 else 1));
    if (!r.markdown) return 0;
    const p = r.unit(i - 1);
    if (p.block == u.block and u.block != none) return 0;
    var most = r.upper(u);
    most = @max(most, r.margin(p));
    var h = p.parent;
    while (h != none and !r.isIn(u.parent, h)) : (h = r.parsed.holders.items[h].parent) most = @max(most, r.holderMargin(h, .below));
    return most;
}

fn upper(r: *const Reader, u: Unit) f32 {
    var most = r.margin(u);
    var h = u.parent;
    while (h != none and h >= u.opened) : (h = r.parsed.holders.items[h].parent) most = @max(most, r.holderMargin(h, .above));
    return most;
}

/// How far in holder `h`'s text stands.
fn indentOf(r: *const Reader, h: u32) f32 {
    var x: f32 = 0;
    var up = h;
    while (up != none) : (up = r.parsed.holders.items[up].parent) x += switch (r.parsed.holders.items[up].kind) {
        .quote => bar_w + r.made.size,
        .item => item_indent,
    };
    // Deep down there is still room for words.
    return @min(x, @max(r.made.width - 8 * r.made.size, 0));
}

// ── Laying out ──

/// Past this many, start again with what is on screen.
const max_cached = 1024;

fn laid(r: *Reader, i: u32) *const Laid {
    if (r.cache.get(i)) |l| return l;
    const l = r.gpa.create(Laid) catch return &r.fallback;
    l.* = .{};
    r.lay(l, i) catch {
        l.deinit(r.gpa);
        r.gpa.destroy(l);
        r.fallback.height = r.made.size * line_height;
        return &r.fallback;
    };
    r.cache.put(r.gpa, i, l) catch {
        l.deinit(r.gpa);
        r.gpa.destroy(l);
        return &r.fallback;
    };
    return l;
}

fn lay(r: *Reader, l: *Laid, i: u32) error{OutOfMemory}!void {
    const u = r.unit(i);
    const b = r.blockOf(u);
    const em = r.made.size;
    l.above = r.above(i) * em + if (i == 0) em else 0;
    l.size = em * sizeOf(b);
    l.row_h = metrics.lineHeight(l.size, line_height);
    l.left = r.indentOf(u.parent);
    const all = r.bytes();
    if (!r.markdown) {
        const range = r.doc.?.lineRange(i);
        try r.put(l, all[range.start..range.end], @intCast(range.start), .{});
        return r.flowAll(l, 0);
    }
    const it = b orelse {
        const task = r.lead(u);
        return r.flowAll(l, task);
    };
    const lines = r.parsed.linesOf(it);
    switch (it.kind) {
        .rule => l.height = 1,
        .code, .html => {
            const look: Look = if (it.kind == .code) .{ .tone = .green, .mono = true } else .{};
            if (u.line < lines.len) {
                const n = lines[u.line];
                for (0..n.pad) |_| try r.put(l, " ", n.start, look);
                try r.put(l, all[n.start..n.end], n.start, look);
            }
            try r.flowAll(l, 0);
        },
        .paragraph, .heading => {
            try r.join(lines);
            const base: Look = if (it.kind == .heading)
                .{ .style = .bold, .tone = if (it.level == 1) .amber else if (it.level <= 3) .aqua else .text }
            else if (r.quoted(it.parent)) .{ .style = .italic, .tone = .blue } else .{};
            try r.words(l, base, false);
            try r.flowAll(l, r.lead(u));
        },
        .table => try r.layCells(l, u, it),
    }
}

/// How far the text of an item's first unit stands in for its box.
fn lead(r: *const Reader, u: Unit) f32 {
    if (u.parent == none or u.parent < u.opened) return 0;
    if (r.parsed.holders.items[u.parent].task == .none) return 0;
    return box_w + text.measure(r.fonts, .{ .face = r.made.family.face(.regular), .size = r.made.size }, " ");
}

fn quoted(r: *const Reader, holder: u32) bool {
    var h = holder;
    while (h != none) : (h = r.parsed.holders.items[h].parent) if (r.parsed.holders.items[h].kind == .quote) return true;
    return false;
}

/// Puts the unit's text in rows, `in` from its left; it goes on under itself at every line break in it.
fn flowAll(r: *Reader, l: *Laid, in: f32) error{OutOfMemory}!void {
    var at: usize = 0;
    var y: f32 = 0;
    while (true) {
        const end = std.mem.findScalarPos(u8, l.text.items, at, '\n') orelse l.text.items.len;
        y += try r.addFlow(l, @intCast(at), @intCast(end), in, y, r.made.width - l.left - in);
        if (end == l.text.items.len) break;
        at = end + 1;
    }
    l.height = y;
}

/// Lays out `text[start..end]` of the unit. Returns how high it is.
fn addFlow(r: *Reader, l: *Laid, start: u32, end: u32, x: f32, y: f32, width: f32) error{OutOfMemory}!f32 {
    r.flow_spans.clearRetainingCapacity();
    var lo: usize = 0;
    var hi: usize = l.spans.items.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (l.spans.items[mid].end <= start) lo = mid + 1 else hi = mid;
    }
    for (l.spans.items[lo..]) |s| {
        if (s.start >= end) break;
        try r.flow_spans.append(r.gpa, .{ .start = @max(s.start, start) - start, .end = @min(s.end, end) - start, .look = s.look });
    }
    try l.flows.ensureUnusedCapacity(r.gpa, 1);
    var f: Flow = .{ .start = start, .end = end, .x = x, .y = y };
    errdefer f.l.deinit(r.gpa);
    try f.l.layout(r.gpa, r.fonts, .{ .face = r.made.family.face(.regular), .size = l.size }, l.text.items[start..end], r.flow_spans.items, @max(width, 1), &r.scratch);
    l.flows.appendAssumeCapacity(f);
    return @as(f32, @floatFromInt(f.l.rows.items.len)) * l.row_h;
}

// ── Tables ──

const cell_pad = 0.7;
/// A wider table is shown as it is written.
const most_columns = 32;
/// The rows a table's columns are sized by.
const rows_measured = 400;

fn layCells(r: *Reader, l: *Laid, u: Unit, b: *const blocks.Block) error{OutOfMemory}!void {
    const em = r.made.size;
    const lines = r.parsed.linesOf(b);
    const row = lines[u.line];
    const all = r.bytes();
    const widths = try r.columnsOf(u.block, b, r.made.width - l.left);
    if (widths.len == 0) {
        try r.put(l, all[row.start..row.end], row.start, .{});
        return r.flowAll(l, 0);
    }
    const how = all[lines[1].start..lines[1].end];
    var it: blocks.Cells = .{ .line = all[row.start..row.end] };
    var x: f32 = 0;
    const pad = cell_pad * em;
    for (widths, 0..) |w, k| {
        const start: u32 = @intCast(l.text.items.len);
        const place_in: u32 = if (it.next()) |c| c: {
            try r.cell(l, row.start + @as(u32, @intCast(c[0])), all[row.start + c[0] .. row.start + c[1]], u.line == 0);
            break :c row.start + @as(u32, @intCast(c[1]));
        } else row.end;
        const end: u32 = @intCast(l.text.items.len);
        const room = w - 2 * pad;
        const h = try r.addFlow(l, start, end, x + pad, 0.25 * em, room);
        l.height = @max(l.height, h + 0.5 * em + 1);
        // At the right or in the middle, when it is one row.
        const f = &l.flows.items[l.flows.items.len - 1];
        if (f.l.rows.items.len == 1) {
            const free = @max(room - f.l.pieces.items[0].end_x, 0);
            f.x += switch (blocks.alignOf(how, k)) {
                .left => 0,
                .center => free / 2,
                .right => free,
            };
        }
        if (k + 1 < widths.len) try r.put(l, "\t", place_in, .{});
        x += w;
    }
}

fn cell(r: *Reader, l: *Laid, src: u32, s: []const u8, head: bool) error{OutOfMemory}!void {
    r.joined.clearRetainingCapacity();
    r.starts.clearRetainingCapacity();
    try r.joined.appendSlice(r.gpa, s);
    try r.starts.append(r.gpa, .{ .at = 0, .src = src });
    try r.words(l, if (head) .{ .style = .bold } else .{}, true);
}

/// The widths of a table's columns: what their words need, less when that is more than there is.
fn columnsOf(r: *Reader, index: u32, b: *const blocks.Block, room: f32) error{OutOfMemory}![]const f32 {
    if (r.columns.get(index)) |w| return w;
    const lines = r.parsed.linesOf(b);
    const all = r.bytes();
    var need: [most_columns]f32 = @splat(0);
    var n: usize = 0;
    var tmp: Laid = .{ .size = r.made.size, .row_h = 1 };
    defer tmp.deinit(r.gpa);
    for (lines[0..@min(lines.len, rows_measured)], 0..) |line, i| {
        if (i == 1) continue;
        var it: blocks.Cells = .{ .line = all[line.start..line.end] };
        var k: usize = 0;
        while (it.next()) |c| : (k += 1) {
            if (i > 0 and k == n) break;
            if (k == most_columns) break;
            tmp.text.clearRetainingCapacity();
            tmp.spans.clearRetainingCapacity();
            tmp.map.clearRetainingCapacity();
            for (tmp.links.items) |x| r.gpa.free(x.to);
            tmp.links.clearRetainingCapacity();
            for (tmp.flows.items) |*f| f.l.deinit(r.gpa);
            tmp.flows.clearRetainingCapacity();
            try r.cell(&tmp, 0, all[line.start + c[0] .. line.start + c[1]], i == 0);
            _ = try r.addFlow(&tmp, 0, @intCast(tmp.text.items.len), 0, 0, 1e9);
            for (tmp.flows.items[0].l.pieces.items) |*p| need[k] = @max(need[k], p.end_x);
        }
        if (i == 0) {
            if (k == most_columns and it.next() != null) k = 0;
            n = k;
            if (n == 0) break;
        }
    }
    const pad = 2 * cell_pad * r.made.size + 1;
    var sum: f32 = 0;
    for (need[0..n]) |*w| {
        w.* = @ceil(w.* + pad);
        sum += w.*;
    }
    if (sum > room and n > 0) {
        // Those that need less than their share keep it; the others share the rest.
        var left = room;
        var open: f32 = @floatFromInt(n);
        var fixed: [most_columns]bool = @splat(false);
        var again = true;
        while (again and open > 0) {
            again = false;
            const share = left / open;
            for (need[0..n], fixed[0..n]) |w, *f| if (!f.* and w <= share) {
                f.* = true;
                left -= w;
                open -= 1;
                again = true;
                break;
            };
        }
        for (need[0..n], fixed[0..n]) |*w, f| if (!f) {
            w.* = @max(@floor(left / open), pad + r.made.size);
        };
    }
    const mine = try r.gpa.dupe(f32, need[0..n]);
    errdefer r.gpa.free(mine);
    try r.columns.put(r.gpa, index, mine);
    return mine;
}

// ── Words ──

/// Puts a paragraph's lines in one text, for the parser.
fn join(r: *Reader, lines: []const blocks.Line) error{OutOfMemory}!void {
    r.joined.clearRetainingCapacity();
    r.starts.clearRetainingCapacity();
    const all = r.bytes();
    for (lines, 0..) |line, i| {
        if (i > 0) try r.joined.append(r.gpa, '\n');
        try r.starts.append(r.gpa, .{ .at = @intCast(r.joined.items.len), .src = line.start });
        try r.joined.appendSlice(r.gpa, all[line.start..line.end]);
    }
}

/// Where byte `at` of `joined` is in the source. Asked in order, mostly.
fn sourceAt(r: *const Reader, at: usize) u32 {
    const s = r.starts.items;
    var lo: usize = 0;
    var hi: usize = s.len;
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (s[mid].at <= at) lo = mid else hi = mid;
    }
    return s[lo].src + @as(u32, @intCast(at - s[lo].at));
}

fn has(ctx: *const anyopaque, label: []const u8) bool {
    const d: *const blocks.Doc = @ptrCast(@alignCast(ctx));
    return d.addressOf(label) != null;
}

/// Adds what `joined` shows to the unit.
fn words(r: *Reader, l: *Laid, base: Look, in_table: bool) error{OutOfMemory}!void {
    const s = r.joined.items;
    const nodes = try r.parser.parse(r.gpa, s, .{ .ctx = &r.parsed, .has = has });
    const Open = struct { n: *const inl.Node, look: Look, link: ?u32 };
    // Deeper ones look like the last.
    var stack: [32]Open = undefined;
    var depth: usize = 0;
    var at: usize = 0;
    const first: u32 = @intCast(l.text.items.len);
    var i: usize = 0;
    while (true) {
        const next = if (i < nodes.len) &nodes[i] else null;
        // What ends before the next begins.
        while (depth > 0 and (next == null or stack[depth - 1].n.end <= next.?.start)) {
            const top_of = stack[depth - 1];
            try r.plain(l, s, at, @max(at, top_of.n.in_end), top_of.look, first);
            at = @max(at, top_of.n.end);
            if (top_of.link) |k| l.links.items[k].end = @intCast(l.text.items.len);
            depth -= 1;
        }
        const look = if (depth > 0) stack[depth - 1].look else base;
        const n = next orelse {
            try r.plain(l, s, at, s.len, look, first);
            break;
        };
        i += 1;
        try r.plain(l, s, at, @max(at, n.start), look, first);
        at = @max(at, n.start);
        switch (n.kind) {
            .escape => {
                try r.put(l, n.inner(s), r.sourceAt(n.in_start), look);
                at = n.end;
            },
            .code => {
                var c: Look = .{ .tone = .green, .mono = true, .underline = look.underline, .strike = look.strike };
                if (look.style == .bold) c.style = .bold;
                try r.codeWords(l, s, n.in_start, n.in_end, c, in_table);
                at = n.end;
            },
            .html, .image => {
                try r.codeWords(l, s, n.start, n.end, look, false);
                at = n.end;
                // What is in an image is part of how it is written.
                while (i < nodes.len and nodes[i].start < n.end) i += 1;
            },
            .address => {
                const mail = std.mem.findScalar(u8, n.address(s), ':') == null;
                const to = try std.mem.concat(r.gpa, u8, &.{ if (mail) "mailto:" else "", n.address(s) });
                const k = l.links.items.len;
                {
                    errdefer r.gpa.free(to);
                    try l.links.append(r.gpa, .{ .start = @intCast(l.text.items.len), .end = 0, .to = to });
                }
                try r.put(l, n.inner(s), r.sourceAt(n.in_start), linked(look));
                l.links.items[k].end = @intCast(l.text.items.len);
                at = n.end;
            },
            .emphasis, .strong, .strike, .link => {
                var in = look;
                var link: ?u32 = null;
                switch (n.kind) {
                    .emphasis => {
                        in.tone = .amber;
                        if (in.style != .bold) in.style = .italic;
                    },
                    .strong => {
                        in.tone = .gold;
                        in.style = .bold;
                    },
                    .strike => in.strike = true,
                    else => {
                        in = linked(look);
                        link = @intCast(l.links.items.len);
                        const to = try r.addressOf(n, s);
                        errdefer r.gpa.free(to);
                        try l.links.append(r.gpa, .{ .start = @intCast(l.text.items.len), .end = @intCast(l.text.items.len), .to = to });
                    },
                }
                at = n.in_start;
                if (depth == stack.len) {
                    if (link) |k| l.links.items[k].end = l.links.items[k].start;
                    continue;
                }
                stack[depth] = .{ .n = n, .look = in, .link = link };
                depth += 1;
            },
        }
    }
    // Blanks at the end don't show.
    while (l.text.items.len > first and l.text.items[l.text.items.len - 1] == ' ') {
        const end: u32 = @intCast(l.text.items.len - 1);
        l.text.items.len = end;
        while (l.map.items.len > 0 and l.map.items[l.map.items.len - 1].at >= end and end > 0) l.map.items.len -= 1;
        while (l.spans.items.len > 0 and l.spans.items[l.spans.items.len - 1].end > end) {
            const s_last = &l.spans.items[l.spans.items.len - 1];
            s_last.end = end;
            if (s_last.start >= end) l.spans.items.len -= 1;
        }
        for (l.links.items) |*k| {
            k.end = @min(k.end, end);
            k.start = @min(k.start, end);
        }
    }
}

fn linked(look: Look) Look {
    var l = look;
    l.tone = .blue;
    l.underline = true;
    return l;
}

/// Where a link goes, without the escapes it is written with. Owned.
fn addressOf(r: *Reader, n: *const inl.Node, s: []const u8) error{OutOfMemory}![]u8 {
    const raw = if (n.reference) a: {
        const a = r.parsed.addressOf(n.address(s)) orelse break :a "";
        break :a r.bytes()[a.start..a.end];
    } else n.address(s);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(r.gpa);
    var i: usize = 0;
    while (i < raw.len) {
        if (raw[i] == '\\' and i + 1 < raw.len and std.ascii.isPunctuation(raw[i + 1])) i += 1 else if (raw[i] == '&') if (entity.at(raw[i..])) |e| {
            try out.appendSlice(r.gpa, e.text());
            i += e.len;
            continue;
        };
        try out.append(r.gpa, raw[i]);
        i += 1;
    }
    return out.toOwnedSlice(r.gpa);
}

/// `code`, a tag or an image: every character counts, but a line break is a blank.
fn codeWords(r: *Reader, l: *Laid, s: []const u8, start: usize, end: usize, look: Look, in_table: bool) error{OutOfMemory}!void {
    var i = start;
    while (i < end) {
        const stop = if (in_table) std.mem.findAnyPos(u8, s[0..end], i, "\n\\") orelse end else std.mem.findScalarPos(u8, s[0..end], i, '\n') orelse end;
        if (stop > i) try r.put(l, s[i..stop], r.sourceAt(i), look);
        i = stop;
        if (i == end) break;
        if (s[i] == '\n') {
            try r.put(l, " ", r.sourceAt(i), look);
        } else if (i + 1 < end and s[i + 1] == '|') {
            // The \ was only for the table.
        } else try r.put(l, "\\", r.sourceAt(i), look);
        i += 1;
    }
}

/// Text: blanks and line breaks are one blank, two blanks or a \ before a line break break it here too.
/// The unit's part of it begins at `first`.
fn plain(r: *Reader, l: *Laid, s: []const u8, start: usize, end: usize, look: Look, first: u32) error{OutOfMemory}!void {
    var i = start;
    while (i < end) {
        const stop = std.mem.findAnyPos(u8, s[0..end], i, " \t\n\\&") orelse end;
        if (stop > i) try r.put(l, s[i..stop], r.sourceAt(i), look);
        i = stop;
        if (i == end) return;
        switch (s[i]) {
            '&' => if (entity.at(s[i..end])) |e| {
                try r.put(l, e.text(), r.sourceAt(i), look);
                i += e.len;
            } else {
                try r.put(l, "&", r.sourceAt(i), look);
                i += 1;
            },
            '\\' => {
                if (i + 1 < s.len and s[i + 1] == '\n') try r.put(l, "\n", r.sourceAt(i), look) else try r.put(l, "\\", r.sourceAt(i), look);
                i += 1;
            },
            else => {
                const at = i;
                var spaces: usize = 0;
                var broken = false;
                while (i < end and (s[i] == ' ' or s[i] == '\t' or s[i] == '\n')) : (i += 1) {
                    if (s[i] == '\n') broken = true;
                    if (!broken) spaces = if (s[i] == ' ') spaces + 1 else 0;
                }
                const t = l.text.items;
                if (t.len == first or t[t.len - 1] == '\n' or t[t.len - 1] == ' ') continue;
                try r.put(l, if (broken and spaces >= 2) "\n" else " ", r.sourceAt(at), look);
            },
        }
    }
}

/// Adds `s`, which is at `src` in the source.
fn put(r: *Reader, l: *Laid, s: []const u8, src: u32, look: Look) error{OutOfMemory}!void {
    if (s.len == 0) return;
    const at: u32 = @intCast(l.text.items.len);
    try l.text.appendSlice(r.gpa, s);
    const m = l.map.items;
    if (m.len == 0 or m[m.len - 1].src + (at - m[m.len - 1].at) != src) try l.map.append(r.gpa, .{ .at = at, .src = src });
    if (look == Look{}) return;
    const end: u32 = @intCast(l.text.items.len);
    const spans = l.spans.items;
    if (spans.len > 0 and spans[spans.len - 1].end == at and spans[spans.len - 1].look == look) {
        spans[spans.len - 1].end = end;
    } else try l.spans.append(r.gpa, .{ .start = at, .end = end, .look = look });
}

// ── Scrolling ──

/// Scrolls by `dy` pixels (positive: towards the end). False when it can't.
pub fn scrollBy(r: *Reader, dy: f32) bool {
    const was = r.top;
    r.top.y -= dy;
    r.settle();
    if (std.meta.eql(was, r.top)) return false;
    r.moved = true;
    return true;
}

/// To the start or the end.
pub fn scrollTo(r: *Reader, end: bool) bool {
    const was = r.top;
    r.top = if (end) .{ .unit = r.count() - 1, .y = -std.math.inf(f32) } else .{};
    r.settle();
    if (std.meta.eql(was, r.top)) return false;
    r.moved = true;
    return true;
}

fn settle(r: *Reader) void {
    if (r.cache.count() > max_cached) r.forgetFar();
    const n = r.count();
    r.top.unit = @min(r.top.unit, n - 1);
    if (r.top.y == -std.math.inf(f32)) {
        r.top = r.lowest();
        return;
    }
    while (true) {
        const h = r.laid(r.top.unit).whole();
        if (r.top.y + h <= 0 and r.top.unit + 1 < n) {
            r.top.y += h;
            r.top.unit += 1;
        } else if (r.top.y > 0 and r.top.unit > 0) {
            r.top.unit -= 1;
            r.top.y -= r.laid(r.top.unit).whole();
        } else break;
    }
    if (r.top.unit == 0 and r.top.y > 0) r.top.y = 0;
    const limit = r.lowest();
    if (r.top.unit > limit.unit or (r.top.unit == limit.unit and r.top.y < limit.y)) r.top = limit;
}

/// As far as it scrolls: the last unit's end and some space (`8em`) at the bottom.
fn lowest(r: *Reader) Anchor {
    var i = r.count() - 1;
    var y = r.area_h - 8 * r.made.size - r.laid(i).whole();
    while (y > 0 and i > 0) {
        i -= 1;
        y -= r.laid(i).whole();
    }
    if (i == 0 and y > 0) return .{ .unit = 0, .y = 0 };
    return .{ .unit = i, .y = y };
}

fn forgetFar(r: *Reader) void {
    var it = r.cache.valueIterator();
    while (it.next()) |l| {
        l.*.deinit(r.gpa);
        r.gpa.destroy(l.*);
    }
    r.cache.clearRetainingCapacity();
}

/// The place on screen: the first row that is whole. Null at the very top.
pub fn place(r: *Reader) ?Place {
    if (r.top.unit == 0 and r.top.y >= 0) return null;
    var i = r.top.unit;
    var y = r.top.y;
    while (y < r.area_h) : (i += 1) {
        const l = r.laid(i);
        for (l.flows.items) |*f| {
            const top = y + l.above + f.y;
            const row: usize = if (top >= 0) 0 else @intFromFloat(@ceil(-top / l.row_h - 0.01));
            if (row >= f.l.rows.items.len) continue;
            const at = f.start + f.l.rowBytes(f.l.rows.items[row])[0];
            return .{ .at = @min(l.sourceOf(at) orelse r.begins(i), r.doc.?.len()), .y = top + @as(f32, @floatFromInt(row)) * l.row_h };
        }
        if (l.flows.items.len == 0 and y + l.above >= 0) return .{ .at = r.begins(i), .y = y + l.above };
        y += l.whole();
        if (i + 1 == r.count()) break;
    }
    return .{ .at = r.begins(r.top.unit), .y = r.top.y + r.laid(r.top.unit).above };
}

/// Scrolls so that what shows byte `p.at` of the source is `p.y` down.
pub fn show(r: *Reader, p: Place) void {
    const i = r.unitAt(p.at);
    const l = r.laid(i);
    r.last = p;
    r.top = .{ .unit = i, .y = p.y - l.above - rowTop(l, l.placeOf(p.at)) };
    r.settle();
}

/// How far down in the unit (without the space above it) the row with place `at` is.
fn rowTop(l: *const Laid, at: u32) f32 {
    const f = l.flowOf(at) orelse return 0;
    return f.y + @as(f32, @floatFromInt(f.l.rowOf(at -| f.start))) * l.row_h;
}

/// Scrolls as little as needed to show place `at`.
fn reveal(r: *Reader, at: Pos) void {
    const l = r.laid(at.unit);
    const y = r.topOf(at.unit);
    const down = rowTop(l, at.at);
    if (y) |t| {
        const row = t + l.above + down;
        if (row >= 0 and row + l.row_h <= r.area_h) return;
        if (row < 0) {
            _ = r.scrollBy(row - l.row_h);
            return;
        }
        _ = r.scrollBy(row + 2 * l.row_h - r.area_h);
        return;
    }
    r.top = .{ .unit = at.unit, .y = r.area_h / 3 - l.above - down };
    r.moved = true;
    r.settle();
}

/// Where unit `i` begins on screen, when it is near.
fn topOf(r: *Reader, i: u32) ?f32 {
    if (i < r.top.unit) return null;
    var y = r.top.y;
    var k = r.top.unit;
    while (k < i) : (k += 1) {
        y += r.laid(k).whole();
        if (y > r.area_h) return null;
    }
    return y;
}

/// The frame `paint` last drew was presented: clicks go by it from now on.
pub fn presented(r: *Reader) void {
    r.shown = r.painted;
}

// ── Clicks ──

const Spot = struct { unit: u32, l: *const Laid, y: f32 };

/// The unit at `y` from the top of the text, by the frame on screen.
fn unitUnder(r: *Reader, y: f32) Spot {
    const a = r.shown orelse r.top;
    var i = @min(a.unit, r.count() - 1);
    var at = a.y;
    while (true) : (i += 1) {
        const l = r.laid(i);
        if (y < at + l.whole() or i + 1 == r.count()) return .{ .unit = i, .l = l, .y = at + l.above };
        at += l.whole();
    }
}

/// The place nearest to window point (`x`, `y`).
pub fn hit(r: *Reader, view: *const View, x: f32, y: f32) Pos {
    const c = r.column(view);
    const s = r.unitUnder(y - c.y);
    const f = flowUnder(s.l, x - c.x - s.l.left, y - c.y - s.y) orelse return .{ .unit = s.unit, .at = 0 };
    const row = rowUnder(s.l, f, y - c.y - s.y);
    return .{ .unit = s.unit, .at = f.start + f.l.hit(row, x - c.x - s.l.left - f.x) };
}

fn flowUnder(l: *const Laid, x: f32, y: f32) ?*const Flow {
    var best: ?*const Flow = null;
    for (l.flows.items) |*f| {
        // Cells beside one another: the last that begins before it.
        if (best) |b| if (f.y == b.y) {
            if (x >= f.x - cell_pad * l.size) best = f;
            continue;
        };
        if (best == null or y >= f.y) best = f;
    }
    return best;
}

fn rowUnder(l: *const Laid, f: *const Flow, y: f32) usize {
    const n: f32 = @floatFromInt(f.l.rows.items.len);
    return @intFromFloat(std.math.clamp(@floor((y - f.y) / l.row_h), 0, n - 1));
}

/// The link at window point (`x`, `y`).
pub fn linkAt(r: *Reader, view: *const View, x: f32, y: f32) ?LinkRef {
    const c = r.column(view);
    const s = r.unitUnder(y - c.y);
    if (s.l.links.items.len == 0) return null;
    const down = y - c.y - s.y;
    const f = flowUnder(s.l, x - c.x - s.l.left, down) orelse return null;
    const over = x - c.x - s.l.left - f.x;
    const row = f.l.rows.items[rowUnder(s.l, f, down)];
    if (down < f.y or down >= f.y + @as(f32, @floatFromInt(f.l.rows.items.len)) * s.l.row_h) return null;
    const b = f.l.rowBytes(row);
    for (s.l.links.items, 0..) |k, i| {
        if (k.end <= f.start + b[0] or k.start >= f.start + b[1]) continue;
        const x0 = f.l.xIn(row, k.start -| f.start);
        const x1 = f.l.xIn(row, @min(k.end - f.start, b[1]));
        if (over >= x0 and over < x1) return .{ .unit = s.unit, .index = @intCast(i) };
    }
    return null;
}

/// Where a link goes. Valid until something else is laid out.
pub fn linkTo(r: *Reader, k: LinkRef) []const u8 {
    if (k.unit >= r.count()) return "";
    const l = r.laid(k.unit);
    return if (k.index < l.links.items.len) l.links.items[k.index].to else "";
}

/// Goes to the next link, or the one before, and shows it. From what is on screen when there is none yet.
pub fn stepLink(r: *Reader, back: bool) void {
    const n = r.count();
    var i = r.top.unit;
    if (r.focus) |f| {
        const l = r.laid(f.unit);
        if (if (back) f.index > 0 else f.index + 1 < l.links.items.len) {
            r.focus = .{ .unit = f.unit, .index = if (back) f.index - 1 else f.index + 1 };
            return r.reveal(.{ .unit = f.unit, .at = l.links.items[r.focus.?.index].start });
        }
        i = f.unit;
        if (back) i = if (i == 0) n - 1 else i - 1 else i = if (i + 1 == n) 0 else i + 1;
    }
    // Once around, but not for ever in a big text without any.
    for (0..@min(n, 20_000)) |_| {
        if (r.mayLink(i)) {
            const l = r.laid(i);
            if (l.links.items.len > 0) {
                const k: u32 = if (back) @intCast(l.links.items.len - 1) else 0;
                r.focus = .{ .unit = i, .index = k };
                return r.reveal(.{ .unit = i, .at = l.links.items[k].start });
            }
        }
        if (back) i = if (i == 0) n - 1 else i - 1 else i = if (i + 1 == n) 0 else i + 1;
        if (r.cache.count() > max_cached) r.forgetFar();
    }
}

/// Without laying it out: whether unit `i` can have a link in it.
fn mayLink(r: *const Reader, i: u32) bool {
    const b = r.blockOf(r.unit(i)) orelse return false;
    if (b.kind != .paragraph and b.kind != .heading and b.kind != .table) return false;
    return std.mem.findAny(u8, r.bytes()[b.from..b.to], "]<:") != null;
}

/// Goes to the heading a link's `#name` means. False when there is none.
pub fn toHeading(r: *Reader, name: []const u8) bool {
    if (!r.markdown) return false;
    if (name.len == 0) return r.scrollTo(false) or true;
    var buf: [256]u8 = undefined;
    for (r.units.items, 0..) |u, i| {
        const b = r.blockOf(u) orelse continue;
        if (b.kind != .heading) continue;
        if (r.cache.count() > max_cached) r.forgetFar();
        const l = r.laid(@intCast(i));
        if (!std.mem.eql(u8, slug(l.text.items, &buf), name)) continue;
        r.top = .{ .unit = @intCast(i), .y = 0 };
        r.moved = true;
        r.settle();
        return true;
    }
    return false;
}

/// The name of a heading in links, as GitHub makes it: small letters, no signs, `-` for blanks.
fn slug(s: []const u8, buf: *[256]u8) []const u8 {
    var n: usize = 0;
    for (s) |c| {
        if (n == buf.len) break;
        const out = if (c == ' ') '-' else if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c >= 0x80) std.ascii.toLower(c) else continue;
        buf[n] = out;
        n += 1;
    }
    return buf[0..n];
}

// ── What is marked ──

const Grabbed = enum { letter, word, unit };

/// A press at `at`: `count` times, or `on` from where the mark began.
pub fn press(r: *Reader, at: Pos, times: u8, on: bool) void {
    r.focus = null;
    r.clicked = @min(r.laid(at.unit).sourceOf(at.at) orelse r.begins(at.unit), r.doc.?.len());
    r.moved = true;
    if (on and r.marked != null) {
        r.grab = .{ r.marked.?[0], r.marked.?[0] };
        r.grabbed = .letter;
        r.marked.?[1] = at;
        return;
    }
    r.grabbed = switch (times) {
        0, 1 => .letter,
        2 => .word,
        else => .unit,
    };
    r.grab = r.around(at, r.grabbed);
    r.marked = r.grab;
}

/// The word at `at`, or everything in its unit.
fn around(r: *Reader, at: Pos, what: Grabbed) [2]Pos {
    if (what == .letter) return .{ at, at };
    const t = r.laid(at.unit).text.items;
    const w: [2]u32 = if (what == .word) wordAt(t, at.at) else .{ 0, @intCast(t.len) };
    return .{ .{ .unit = at.unit, .at = w[0] }, .{ .unit = at.unit, .at = w[1] } };
}

/// The pointer was dragged to `at`: after a double click word by word, after a triple one unit by unit. What was
/// clicked stays marked.
pub fn dragTo(r: *Reader, at: Pos) bool {
    if (r.marked == null) return false;
    const to = r.around(at, r.grabbed);
    const new: [2]Pos = if (to[0].before(r.grab[0])) .{ r.grab[1], to[0] } else .{ r.grab[0], if (to[1].before(r.grab[1])) r.grab[1] else to[1] };
    if (std.meta.eql(r.marked.?, new)) return false;
    r.marked = new;
    return true;
}

pub fn markAll(r: *Reader) void {
    const last = r.count() - 1;
    r.marked = .{ .{ .unit = 0, .at = 0 }, .{ .unit = last, .at = @intCast(r.laid(last).text.items.len) } };
    // A button that is still down goes on from here: what it pressed may be of a text that is gone.
    r.grab = r.marked.?;
    r.grabbed = .letter;
}

/// What is marked, in order; null when that is nothing.
pub fn selection(r: *const Reader) ?[2]Pos {
    const m = r.marked orelse return null;
    if (std.meta.eql(m[0], m[1])) return null;
    return if (m[0].before(m[1])) m else .{ m[1], m[0] };
}

fn wordAt(t: []const u8, at: u32) [2]u32 {
    const flat: struct {
        t: []const u8,
        fn class(f: @This(), i: usize) u8 {
            const c = f.t[i];
            return if (c == '\n' or c == '\t') 3 else if (c == ' ') 0 else if (c >= 0x80 or std.ascii.isAlphanumeric(c) or c == '_') 1 else 2;
        }
    } = .{ .t = t };
    if (t.len == 0) return .{ 0, 0 };
    const i = @min(at, t.len - 1);
    const c = flat.class(i);
    var a: usize = i;
    var b: usize = i + 1;
    if (c == 3) return .{ @intCast(a), @intCast(a) };
    while (a > 0 and flat.class(a - 1) == c) a -= 1;
    while (b < t.len and flat.class(b) == c) b += 1;
    return .{ @intCast(a), @intCast(b) };
}

/// The marked text as it is read, owned. The signs of lists are in it; what makes words bold isn't.
pub fn copy(r: *Reader) error{OutOfMemory}!?[]u8 {
    const m = r.selection() orelse return null;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(r.gpa);
    var i = m[0].unit;
    while (i <= m[1].unit) : (i += 1) {
        if (r.cache.count() > max_cached) r.forgetFar();
        const u = r.unit(i);
        if (i > m[0].unit) {
            const p = r.unit(i - 1);
            const together = !r.markdown or (p.block == u.block and u.block != none) or r.above(i) == 0;
            try out.appendSlice(r.gpa, if (together) "\n" else "\n\n");
        }
        const l = r.laid(i);
        const t = l.text.items;
        const a = if (i == m[0].unit) @min(m[0].at, t.len) else 0;
        const b = if (i == m[1].unit) @min(m[1].at, t.len) else t.len;
        if (a == 0 and (b > 0 or t.len == 0) and u.parent != none and u.parent >= u.opened) {
            const h = &r.parsed.holders.items[u.parent];
            if (h.kind == .item) {
                var up = h.parent;
                while (up != none) : (up = r.parsed.holders.items[up].parent) if (r.parsed.holders.items[up].kind == .item) try out.appendSlice(r.gpa, "  ");
                const list = &r.parsed.lists.items[h.list];
                if (list.first) |n| try out.print(r.gpa, "{d}. ", .{@as(u64, n) + h.index}) else try out.appendSlice(r.gpa, "- ");
                if (h.task != .none) try out.appendSlice(r.gpa, if (h.task == .done) "[x] " else "[ ] ");
            }
        }
        if (b > a) try out.appendSlice(r.gpa, t[a..b]);
    }
    return try out.toOwnedSlice(r.gpa);
}

// ── Drawing ──

/// Rows have keys of their own, beside the editor's (View.rowKey) and Shell's.
fn rowKey(i: u32, row: usize) u64 {
    return (3 << 62) | (@as(u64, i) << 20) | @min(row, (1 << 20) - 1);
}

const selection_alpha: f32 = 0.26;

/// Adds the text to `list`, over a background that is there already.
pub fn paint(r: *Reader, view: *const View, list: *draw.List) error{OutOfMemory}!void {
    const c = r.column(view);
    var y = c.y + r.top.y;
    var i = r.top.unit;
    const n = r.count();
    while (i < n and y < c.bottom()) : (i += 1) {
        const l = r.laid(i);
        try r.paintUnit(view, list, c, i, l, y);
        y += l.whole();
    }
    r.painted = r.top;
    r.last = r.place();
}

fn paintUnit(r: *Reader, view: *const View, list: *draw.List, c: Rect, i: u32, l: *const Laid, unit_y: f32) !void {
    const t = view.theme;
    const area = view.editorRect();
    const u = r.unit(i);
    const b = r.blockOf(u);
    const y0 = unit_y + l.above;
    const x0 = c.x + l.left;
    const cells = b != null and b.?.kind == .table;
    if (l.flows.items.len == 0) {
        // A rule.
        try list.element(rowKey(i, 0));
        try list.pushClip(area);
        try r.paintBars(list, t, u, i, c.x, unit_y, y0, y0 + l.height);
        try list.box(.{ .x = x0, .y = @round(y0), .w = @max(r.made.width - l.left, 1), .h = 1 }, .{ .fill = t.line }, null);
        try list.popClip();
        return;
    }
    const marked = r.markIn(i, l);
    var k: usize = 0;
    for (l.flows.items) |*f| {
        const rows = f.l.rows.items;
        const top = y0 + f.y;
        // Straight to the first row in view.
        const skip: usize = if (cells or top >= area.y) 0 else @min(@as(usize, @intFromFloat(@floor((area.y - top) / l.row_h))), rows.len);
        const line = l.text.items[f.start..f.end];
        for (rows[skip..], skip..) |row, ri| {
            const y = top + @as(f32, @floatFromInt(ri)) * l.row_h;
            if (y >= area.bottom() and !(cells and k == 0)) break;
            const first = k + ri == 0;
            try list.element(rowKey(i, k + ri));
            try list.pushClip(area);
            if (first) {
                try r.paintBars(list, t, u, i, c.x, unit_y, y0, if (cells) y0 + l.height else y + l.row_h);
                try r.paintSigns(list, view, u, c.x, y);
                if (cells) try list.box(.{ .x = x0, .y = @round(y0 + l.height - 1), .w = r.tableWidth(u.block), .h = 1 }, .{ .fill = if (u.line == 0) t.dim else t.line }, null);
            } else if (!cells) try r.paintBars(list, t, u, i, c.x, y, y, y + l.row_h);
            const x = x0 + f.x;
            const in = f.l.rowBytes(row);
            const from_at = f.start + in[0];
            const to_at = f.start + in[1];
            if (r.focus) |foc| if (foc.unit == i and foc.index < l.links.items.len) {
                const link = l.links.items[foc.index];
                try mark(list, f, row, x, y, l.row_h, link.start, link.end, from_at, to_at, t.sel, 0);
            };
            if (marked) |m| {
                const last = ri + 1 == rows.len and (m[1] > f.end or m[2] != 0);
                try mark(list, f, row, x, y, l.row_h, m[0], m[1], from_at, to_at, t.blue.withAlpha(selection_alpha), if (last and m[1] >= to_at) 0.4 * l.size else 0);
            }
            try lettering.addRow(list, r.fonts, t, &f.l, line, row, x, lettering.baseline(r.fonts, f.l.style, y, l.row_h));
            try list.popClip();
        }
        k += rows.len;
    }
}

/// What of unit `i` is marked, and whether the mark goes on in the next.
fn markIn(r: *const Reader, i: u32, l: *const Laid) ?[3]u32 {
    const m = r.selection() orelse return null;
    if (i < m[0].unit or i > m[1].unit) return null;
    const a = if (i == m[0].unit) m[0].at else 0;
    const b = if (i == m[1].unit) m[1].at else @as(u32, @intCast(l.text.items.len));
    return .{ a, b, @intFromBool(i < m[1].unit) };
}

/// A box behind `a` to `b` in a row holding `from_at` to `to_at`. It leaves the row's first and last pixel
/// free, so those of two rows never touch.
fn mark(list: *draw.List, f: *const Flow, row: layout.Row, x: f32, y: f32, h: f32, a: u32, b: u32, from_at: u32, to_at: u32, color: draw.Color, more: f32) !void {
    if (b < from_at or a > to_at or (a == to_at and more == 0)) return;
    const x0 = f.l.xIn(row, @max(a, from_at) - f.start);
    const x1 = f.l.xIn(row, @min(b, to_at) - f.start) + more;
    if (x1 > x0) try list.box(.{ .x = x + x0, .y = y + 1, .w = x1 - x0, .h = h - 2 }, .{ .radius = 2, .fill = color }, null);
}

/// The lines beside quotes, from `y0` to `y1`; from `gap` when the quote was there above it too.
fn paintBars(r: *const Reader, list: *draw.List, t: *const Theme, u: Unit, i: u32, x: f32, gap: f32, y0: f32, y1: f32) !void {
    const before = if (i > 0 and r.markdown) r.unit(i - 1).parent else none;
    var h = u.parent;
    while (h != none) : (h = r.parsed.holders.items[h].parent) {
        if (r.parsed.holders.items[h].kind != .quote) continue;
        const top = @round(if (r.isIn(before, h)) gap else y0);
        try list.box(.{ .x = @round(x + r.indentOf(r.parsed.holders.items[h].parent)), .y = top, .w = bar_w, .h = @round(y1) - top }, .{ .fill = t.blue }, null);
    }
}

/// The bullets, numbers and boxes of the items that begin with unit `u`, whose first row is at `y`.
fn paintSigns(r: *const Reader, list: *draw.List, view: *const View, u: Unit, x: f32, y: f32) !void {
    const t = view.theme;
    const em = r.made.size;
    const row_h = metrics.lineHeight(em, line_height);
    const style: text.Style = .{ .face = r.made.family.face(.regular), .size = em };
    const base = lettering.baseline(r.fonts, style, y, row_h);
    var h = u.parent;
    while (h != none and h >= u.opened) : (h = r.parsed.holders.items[h].parent) {
        const it = &r.parsed.holders.items[h];
        if (it.kind != .item) continue;
        const left = x + r.indentOf(h);
        const l = &r.parsed.lists.items[it.list];
        if (l.first) |first| {
            var buf: [24]u8 = undefined;
            const s = std.fmt.bufPrint(&buf, "{d}{c} ", .{ @as(u64, first) + it.index, l.sign }) catch unreachable;
            const w = text.measure(r.fonts, style, s);
            _ = try text.render.addMeasured(list, r.fonts, style, left - w, base - r.fonts.get(style.face).ascent(em), t.text, s, w, null);
        } else {
            var deep: usize = 0;
            var up = it.parent;
            while (up != none) : (up = r.parsed.holders.items[up].parent) deep += @intFromBool(r.parsed.holders.items[up].kind == .item);
            const d = @round(em * 0.32);
            const dot: Rect = .{ .x = @round(left - 7 - d - 5), .y = @round(base - em * 0.31 - d / 2), .w = d, .h = d };
            try list.box(dot, switch (deep) {
                0 => .{ .radius = d / 2, .exponent = draw.circle_exponent, .fill = t.text },
                1 => .{ .radius = d / 2, .exponent = draw.circle_exponent, .border = .{ .width = 1, .color = t.text } },
                else => .{ .fill = t.text },
            }, null);
        }
        if (it.task != .none and h == u.parent) {
            const box: Rect = .{ .x = @round(left), .y = @round(base - box_w), .w = box_w, .h = box_w };
            const done = it.task == .done;
            try list.box(box, .{ .radius = 2.5, .fill = if (done) t.dim else t.current, .border = .{ .width = 1, .color = t.dim } }, null);
            if (done) try icons.add(list, .check, .{ .x = box.x + 1.5, .y = box.y + 1.5, .w = box_w - 3, .h = box_w - 3 }, t.bg);
        }
    }
}

fn tableWidth(r: *const Reader, block: u32) f32 {
    var sum: f32 = 0;
    for (r.columns.get(block) orelse return r.made.width) |w| sum += w;
    return sum;
}
