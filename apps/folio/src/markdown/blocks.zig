//! A Markdown text as blocks: headings, paragraphs, code, lists, quotes and tables, as CommonMark reads
//! them, with GitHub's tables and task boxes.
//!
//! Nothing is copied. A `Block` is a list of `Line`s, places in the source, so whatever is shown knows
//! where it came from: going from the reading view to the text and back stays at the same passage, and a
//! task box can be ticked in place.

const std = @import("std");
const code = @import("code.zig");

pub const none = std.math.maxInt(u32);

/// A stretch of one source line, without what belongs to the blocks around it (`> `, indent).
pub const Line = struct {
    start: u32,
    end: u32,
    /// Blanks to put before it: what is left of a tab.
    pad: u8 = 0,
};

pub const Block = struct {
    kind: Kind,
    /// Of a heading, 1 to 6.
    level: u8 = 0,
    /// Of `Doc.lines`.
    first: u32,
    end: u32,
    /// The innermost quote or list item it is in, or `none`.
    parent: u32,
    /// Where it stands in the source.
    from: u32,
    to: u32,

    pub const Kind = enum { paragraph, heading, code, html, rule, table };
};

/// A quote or a list item.
pub const Holder = struct {
    kind: enum { quote, item },
    parent: u32,
    /// Of an item: which of `Doc.lists` it is in, and its number there from 0.
    list: u32 = none,
    index: u32 = 0,
    /// Of an item: how far its text stands in, in columns.
    indent: u32 = 0,
    task: Task = .none,
    /// Where its `[ ]` is.
    box: u32 = 0,
    from: u32,

    pub const Task = enum { none, open, done };
};

pub const List = struct {
    /// Of a numbered one.
    first: ?u32,
    sign: u8,
    /// There are blank lines between its items, or within one.
    loose: bool = false,
    count: u32 = 0,
};

/// `[label]: address` somewhere in the text.
pub const Address = struct { start: u32, end: u32 };

pub const Doc = struct {
    blocks: std.ArrayList(Block) = .empty,
    lines: std.ArrayList(Line) = .empty,
    holders: std.ArrayList(Holder) = .empty,
    lists: std.ArrayList(List) = .empty,
    /// By `keyOf` the label.
    addresses: std.AutoHashMapUnmanaged(u64, Address) = .empty,

    pub fn deinit(d: *Doc, gpa: std.mem.Allocator) void {
        d.blocks.deinit(gpa);
        d.lines.deinit(gpa);
        d.holders.deinit(gpa);
        d.lists.deinit(gpa);
        d.addresses.deinit(gpa);
        d.* = undefined;
    }

    fn clear(d: *Doc) void {
        d.blocks.clearRetainingCapacity();
        d.lines.clearRetainingCapacity();
        d.holders.clearRetainingCapacity();
        d.lists.clearRetainingCapacity();
        d.addresses.clearRetainingCapacity();
    }

    pub fn linesOf(d: *const Doc, b: *const Block) []const Line {
        return d.lines.items[b.first..b.end];
    }

    /// Reads `text`. Its lines may end in "\r\n".
    pub fn parse(d: *Doc, gpa: std.mem.Allocator, text: []const u8) error{OutOfMemory}!void {
        d.clear();
        if (text.len >= none) return;
        var p: Parser = .{ .gpa = gpa, .d = d, .text = text };
        defer p.stack.deinit(gpa);
        var at: usize = 0;
        while (at < text.len) {
            const end = std.mem.findScalarPos(u8, text, at, '\n') orelse text.len;
            const stop = if (end > at and text[end - 1] == '\r') end - 1 else end;
            try p.line(@intCast(at), @intCast(stop));
            at = end + 1;
        }
        try p.closeLeaf();
    }

    /// Where `[words][label]` goes.
    pub fn addressOf(d: *const Doc, label: []const u8) ?Address {
        return d.addresses.get(keyOf(label) orelse return null);
    }
};

/// The deepest quotes and lists are nested; what is deeper is text of the last.
const most_deep = 64;

/// The same label: capitals and how many blanks there are don't matter. Null for one with nothing in it.
fn keyOf(label: []const u8) ?u64 {
    var h: std.hash.Wyhash = .init(1);
    var any = false;
    var blank = false;
    for (label) |c| {
        if (c == ' ' or c == '\t' or c == '\n' or c == '\r') {
            blank = true;
            continue;
        }
        if (blank and any) h.update(" ");
        blank = false;
        any = true;
        h.update(&.{std.ascii.toLower(c)});
    }
    return if (any) h.final() else null;
}

const Leaf = enum { none, paragraph, fence, indented, html, table };

const Parser = struct {
    gpa: std.mem.Allocator,
    d: *Doc,
    text: []const u8,
    /// The open holders, from the outermost.
    stack: std.ArrayList(Open) = .empty,
    /// The list that goes on at the top level when the next block is an item of its kind.
    list: u32 = none,
    leaf: Leaf = .none,
    /// Of the open leaf.
    block: u32 = 0,
    fence_char: u8 = 0,
    fence_len: usize = 0,
    fence_indent: usize = 0,
    /// How the open HTML block ends: 1 to 7 as in the specification.
    html: u8 = 0,
    cells: usize = 0,
    /// The line before was blank, and in it no quote deeper than this many holders.
    blank: ?usize = null,

    // The line being read.
    at: u32 = 0,
    stop: u32 = 0,
    col: usize = 0,
    /// Part of the tab at `at` is taken already.
    partial: bool = false,
    word: u32 = 0,
    word_col: usize = 0,

    const Open = struct {
        holder: u32,
        /// The list that goes on in it.
        list: u32 = none,
        /// It has something in it.
        filled: bool = false,
    };

    fn look(p: *Parser) void {
        var i = p.at;
        var c = p.col;
        while (i < p.stop) : (i += 1) switch (p.text[i]) {
            ' ' => c += 1,
            '\t' => c += 4 - c % 4,
            else => break,
        };
        p.word = i;
        p.word_col = c;
    }

    fn indent(p: *const Parser) usize {
        return p.word_col - p.col;
    }

    fn empty(p: *const Parser) bool {
        return p.word == p.stop;
    }

    fn toWord(p: *Parser) void {
        p.at = p.word;
        p.col = p.word_col;
        p.partial = false;
    }

    /// Goes on by `n` columns of blanks.
    fn skipCols(p: *Parser, n: usize) void {
        var left = n;
        while (left > 0 and p.at < p.stop) {
            if (p.text[p.at] == '\t') {
                const to_tab = 4 - p.col % 4;
                p.partial = to_tab > left;
                const by = @min(left, to_tab);
                p.col += by;
                if (!p.partial) p.at += 1;
                left -= by;
            } else {
                p.partial = false;
                p.at += 1;
                p.col += 1;
                left -= 1;
            }
        }
    }

    fn atBlank(p: *const Parser) bool {
        return p.at < p.stop and (p.text[p.at] == ' ' or p.text[p.at] == '\t');
    }

    fn line(p: *Parser, start: u32, stop: u32) error{OutOfMemory}!void {
        p.at = start;
        p.stop = stop;
        p.col = 0;
        p.partial = false;
        // Which of the open holders go on.
        var kept: usize = 0;
        var quotes: usize = 0;
        while (kept < p.stack.items.len) : (kept += 1) {
            const o = &p.stack.items[kept];
            const h = &p.d.holders.items[o.holder];
            p.look();
            switch (h.kind) {
                .quote => {
                    if (p.indent() > 3 or p.empty() or p.text[p.word] != '>') break;
                    p.toWord();
                    p.skipCols(1);
                    if (p.atBlank()) p.skipCols(1);
                    quotes = kept + 1;
                },
                .item => if (p.empty()) {
                    if (!o.filled) break;
                    p.toWord();
                } else if (p.indent() >= h.indent) {
                    p.skipCols(h.indent);
                } else break,
            }
        }
        p.look();
        const all = kept == p.stack.items.len;
        if (all) switch (p.leaf) {
            .fence => {
                if (p.indent() <= 3 and !p.empty()) {
                    const rest = p.text[p.word..p.stop];
                    const n = code.run(rest, p.fence_char);
                    if (n >= p.fence_len and code.blank(rest[n..])) {
                        p.d.blocks.items[p.block].to = p.stop;
                        p.leaf = .none;
                        return;
                    }
                }
                var i = p.fence_indent;
                while (i > 0 and p.atBlank()) : (i -= 1) p.skipCols(1);
                return p.add();
            },
            .html => if (p.html < 6 or !p.empty()) {
                try p.add();
                if (htmlEnds(p.html, p.text[p.at..p.stop])) p.leaf = .none;
                return;
            },
            else => {},
        };

        // New holders and blocks.
        var in_text = p.leaf == .paragraph;
        var fresh = false;
        while (true) {
            p.look();
            if (p.empty()) break;
            const lazy = in_text and !fresh;
            if (p.indent() > 3) {
                if (lazy) break;
                try p.closeTo(kept, fresh);
                if (p.leaf != .indented) {
                    try p.begin(.code, .indented);
                }
                p.skipCols(4);
                try p.add();
                p.blank = null;
                return;
            }
            const rest = p.text[p.word..p.stop];
            switch (rest[0]) {
                '>' => if (kept < most_deep) {
                    try p.closeTo(kept, fresh);
                    p.toWord();
                    const from = p.at;
                    p.skipCols(1);
                    if (p.atBlank()) p.skipCols(1);
                    try p.open(.{ .kind = .quote, .parent = p.parent(), .from = from });
                    kept += 1;
                    fresh = true;
                    in_text = false;
                    continue;
                },
                '#' => {
                    const n = code.run(rest, '#');
                    if (n <= 6 and (n == rest.len or rest[n] == ' ' or rest[n] == '\t')) {
                        try p.closeTo(kept, fresh);
                        p.toWord();
                        try p.begin(.heading, .none);
                        const b = p.last();
                        b.level = @intCast(n);
                        var s = p.at + @as(u32, @intCast(n));
                        var e = p.stop;
                        while (s < e and isBlank(p.text[s])) s += 1;
                        while (e > s and isBlank(p.text[e - 1])) e -= 1;
                        // The signs that may close it.
                        var t = e;
                        while (t > s and p.text[t - 1] == '#') t -= 1;
                        if (t == s) e = s else if (t < e and isBlank(p.text[t - 1])) {
                            e = t;
                            while (e > s and isBlank(p.text[e - 1])) e -= 1;
                        }
                        try p.put(.{ .start = s, .end = e });
                        p.blank = null;
                        return;
                    }
                },
                '`', '~' => {
                    const n = code.opens(rest);
                    if (n > 0) {
                        try p.closeTo(kept, fresh);
                        const by = p.indent();
                        p.toWord();
                        try p.begin(.code, .fence);
                        p.fence_char = rest[0];
                        p.fence_len = n;
                        p.fence_indent = by;
                        p.last().to = p.stop;
                        p.blank = null;
                        return;
                    }
                },
                '<' => {
                    const which = htmlOpens(rest, lazy);
                    if (which > 0) {
                        try p.closeTo(kept, fresh);
                        try p.begin(.html, .html);
                        p.html = which;
                        try p.add();
                        if (htmlEnds(which, rest)) p.leaf = .none;
                        p.blank = null;
                        return;
                    }
                },
                else => {},
            }
            if (lazy and all) if (underline(rest)) |level| {
                // It isn't one under what only names addresses.
                try p.takeAddresses();
                if (p.leaf == .paragraph) {
                    const b = &p.d.blocks.items[p.block];
                    b.kind = .heading;
                    b.level = level;
                    b.to = p.stop;
                    p.trim(b);
                    p.leaf = .none;
                    p.blank = null;
                    return;
                }
                in_text = false;
                continue;
            };
            if (isRule(rest)) {
                try p.closeTo(kept, fresh);
                p.toWord();
                try p.begin(.rule, .none);
                p.last().to = p.stop;
                p.blank = null;
                return;
            }
            if (kept < most_deep) if (try p.item(kept, fresh, lazy and all)) {
                kept += 1;
                fresh = true;
                in_text = false;
                continue;
            };
            break;
        }

        // Text, then.
        if (p.empty()) {
            if (all or fresh) {
                switch (p.leaf) {
                    .paragraph, .table, .html => try p.closeLeaf(),
                    .indented => try p.add(),
                    else => {},
                }
            } else if (kept < p.stack.items.len) {
                // A quote without its sign ends; an item goes on.
                try p.closeTo(kept, false);
            }
            p.blank = if (p.leaf == .fence) null else quotes;
            // The line an item began on is no blank line in it.
            if (fresh) p.blank = null;
            return;
        }
        if (in_text and !fresh) {
            if (all and p.leaf == .paragraph) {
                if (try p.beginTable()) return;
            }
            // Also one that goes on without the signs of what it is in.
            p.toWord();
            return p.add();
        }
        if (all and !fresh and p.leaf == .table) {
            p.toWord();
            return p.add();
        }
        try p.closeTo(kept, fresh);
        p.toWord();
        try p.begin(.paragraph, .paragraph);
        try p.add();
        p.blank = null;
    }

    fn isBlank(c: u8) bool {
        return c == ' ' or c == '\t';
    }

    fn parent(p: *const Parser) u32 {
        return if (p.stack.items.len == 0) none else p.stack.items[p.stack.items.len - 1].holder;
    }

    fn last(p: *Parser) *Block {
        return &p.d.blocks.items[p.d.blocks.items.len - 1];
    }

    /// Ends the open leaf and the holders after the first `kept`. `fresh`: they were made on this line.
    fn closeTo(p: *Parser, kept: usize, fresh: bool) error{OutOfMemory}!void {
        if (fresh) return;
        // An open leaf that goes on: the same code, further.
        if (kept == p.stack.items.len and p.leaf == .indented and p.indent() > 3) return;
        try p.closeLeaf();
        p.stack.shrinkRetainingCapacity(kept);
    }

    /// Whether the blank line before separates two things in the innermost open holder.
    fn apart(p: *const Parser) bool {
        const q = p.blank orelse return false;
        return q <= p.stack.items.len;
    }

    /// Something new begins in the innermost open holder.
    fn child(p: *Parser, list: u32) void {
        if (p.stack.items.len == 0) {
            p.list = list;
            return;
        }
        const o = &p.stack.items[p.stack.items.len - 1];
        const h = &p.d.holders.items[o.holder];
        if (h.kind == .item and o.filled and p.apart() and (list == none or list != o.list)) p.d.lists.items[h.list].loose = true;
        o.filled = true;
        o.list = list;
    }

    fn begin(p: *Parser, kind: Block.Kind, leaf: Leaf) error{OutOfMemory}!void {
        p.child(none);
        const n: u32 = @intCast(p.d.lines.items.len);
        try p.d.blocks.append(p.gpa, .{ .kind = kind, .first = n, .end = n, .parent = p.parent(), .from = p.word, .to = p.word });
        p.block = @intCast(p.d.blocks.items.len - 1);
        p.leaf = leaf;
    }

    fn open(p: *Parser, h: Holder) error{OutOfMemory}!void {
        p.child(h.list);
        try p.stack.ensureUnusedCapacity(p.gpa, 1);
        try p.d.holders.append(p.gpa, h);
        p.stack.appendAssumeCapacity(.{ .holder = @intCast(p.d.holders.items.len - 1) });
        p.blank = null;
    }

    /// The rest of the line goes to the open leaf.
    fn add(p: *Parser) error{OutOfMemory}!void {
        var l: Line = .{ .start = p.at, .end = p.stop };
        if (p.partial) {
            l.start += 1;
            l.pad = @intCast(4 - p.col % 4);
        }
        try p.put(l);
    }

    fn put(p: *Parser, l: Line) error{OutOfMemory}!void {
        try p.d.lines.append(p.gpa, l);
        const b = &p.d.blocks.items[p.block];
        b.end = @intCast(p.d.lines.items.len);
        b.from = @min(b.from, l.start);
        b.to = @max(b.to, p.stop);
    }

    fn trim(p: *Parser, b: *const Block) void {
        if (b.end == b.first) return;
        const l = &p.d.lines.items[b.end - 1];
        while (l.end > l.start and isBlank(p.text[l.end - 1])) l.end -= 1;
    }

    fn closeLeaf(p: *Parser) error{OutOfMemory}!void {
        switch (p.leaf) {
            .paragraph => {
                try p.takeAddresses();
                if (p.leaf == .paragraph) {
                    const b = &p.d.blocks.items[p.block];
                    p.trim(b);
                    p.takeBox(b);
                }
            },
            .indented => {
                // Blank lines at its end aren't its.
                const b = &p.d.blocks.items[p.block];
                while (b.end > b.first) {
                    const l = p.d.lines.items[b.end - 1];
                    if (!code.blank(p.text[l.start..l.end])) break;
                    b.end -= 1;
                }
                if (b.end > b.first) b.to = p.d.lines.items[b.end - 1].end;
                p.d.lines.shrinkRetainingCapacity(b.end);
            },
            else => {},
        }
        p.leaf = .none;
    }

    /// `[ ]` at the start of an item.
    fn takeBox(p: *Parser, b: *const Block) void {
        if (b.parent == none or b.first == b.end) return;
        const h = &p.d.holders.items[b.parent];
        if (h.kind != .item or h.task != .none or b.first == 0 and p.block != 0) return;
        // Only the first thing in it.
        if (p.block > 0 and p.isIn(p.d.blocks.items[p.block - 1].parent, b.parent)) return;
        const l = &p.d.lines.items[b.first];
        const s = p.text[l.start..l.end];
        if (s.len < 4 or s[0] != '[' or s[2] != ']' or !isBlank(s[3])) return;
        h.task = switch (s[1]) {
            ' ' => .open,
            'x', 'X' => .done,
            else => return,
        };
        h.box = l.start;
        l.start += 4;
    }

    fn isIn(p: *const Parser, holder: u32, which: u32) bool {
        var h = holder;
        while (h != none and h >= which) : (h = p.d.holders.items[h].parent) if (h == which) return true;
        return false;
    }

    /// A list item's sign at the start of the line's text.
    fn item(p: *Parser, kept: usize, fresh: bool, in_text: bool) error{OutOfMemory}!bool {
        const rest = p.text[p.word..p.stop];
        const n = code.marker(rest);
        if (n == 0) return false;
        const sign = rest[n - 1];
        const number: ?u32 = if (n > 1) std.fmt.parseInt(u32, rest[0 .. n - 1], 10) catch return false else null;
        const bare = code.blank(rest[n..]);
        // Within a paragraph only one that clearly is a list's first.
        if (in_text and (bare or (number orelse 1) != 1)) return false;
        const by = p.indent();
        try p.closeTo(kept, fresh);
        p.toWord();
        const from = p.at;
        p.at += @intCast(n);
        p.col += n;
        // Its text begins after the blanks, unless those are the indent of code.
        p.look();
        const blanks = p.word_col - p.col;
        var in: usize = undefined;
        if (bare) {
            in = by + n + 1;
            p.toWord();
        } else if (blanks >= 5) {
            in = by + n + 1;
            p.skipCols(1);
        } else {
            in = by + n + blanks;
            p.skipCols(blanks);
        }
        // The list it goes on with, or a new one.
        const old = if (p.stack.items.len == 0) p.list else p.stack.items[p.stack.items.len - 1].list;
        var list = old;
        if (old == none or p.d.lists.items[old].sign != sign or (p.d.lists.items[old].first == null) != (number == null)) {
            list = @intCast(p.d.lists.items.len);
            try p.d.lists.append(p.gpa, .{ .first = number, .sign = sign });
        } else if (p.apart()) p.d.lists.items[old].loose = true;
        const l = &p.d.lists.items[list];
        const index = l.count;
        l.count += 1;
        try p.open(.{ .kind = .item, .parent = p.parent(), .list = list, .index = index, .indent = @intCast(in), .from = from });
        return true;
    }

    /// Takes `[label]: address "title"` lines off the start of the open paragraph.
    fn takeAddresses(p: *Parser) error{OutOfMemory}!void {
        const b = &p.d.blocks.items[p.block];
        while (b.first < b.end) {
            const l = p.d.lines.items[b.first];
            if (l.start >= l.end or p.text[l.start] != '[') return;
            const n = try p.address(b) orelse return;
            b.first += n;
            if (b.first < b.end) b.from = p.d.lines.items[b.first].start;
        }
        if (b.first == b.end) {
            // Nothing is left of it.
            _ = p.d.blocks.pop();
            p.leaf = .none;
        }
    }

    /// How many lines the address at the start of `b` takes, or null when there is none.
    fn address(p: *Parser, b: *const Block) error{OutOfMemory}!?u32 {
        const all = p.d.lines.items[b.first..b.end];
        var r: Reader = .{ .text = p.text, .lines = all };
        _ = r.next();
        const label_start = r.place();
        while (true) switch (r.next() orelse return null) {
            '[' => return null,
            ']' => break,
            '\\' => _ = r.next(),
            else => if (r.count > 1000) return null,
        };
        const label = p.text[label_start .. r.place() - 1];
        const key = keyOf(label) orelse return null;
        if (r.next() != ':') return null;
        r.blanks(1);
        const start = r.place();
        var end = start;
        if (r.peek() == '<') {
            _ = r.next();
            while (true) switch (r.next() orelse return null) {
                '>' => break,
                '\n', '<' => return null,
                '\\' => _ = r.next(),
                else => {},
            };
            end = r.place();
        } else {
            while (r.peek()) |c| {
                if (c <= ' ') break;
                _ = r.next();
            }
            end = r.place();
            if (end == start) return null;
        }
        const angle = p.text[start] == '<';
        const its: Address = if (angle) .{ .start = start + 1, .end = end - 1 } else .{ .start = start, .end = end };
        // The title, and then nothing.
        const after = r;
        var gap = false;
        while (r.peek()) |c| {
            if (c != ' ' and c != '\t') break;
            gap = true;
            _ = r.next();
        }
        const ends = r.peek() == null or r.peek() == '\n';
        var taken: ?u32 = if (ends) r.index + 1 else null;
        var t = after;
        t.blanks(1);
        if (t.peek()) |q| if ((gap or ends) and (q == '"' or q == '\'' or q == '(')) {
            const close: u8 = if (q == '(') ')' else q;
            _ = t.next();
            const closed = while (t.next()) |c| {
                if (c == '\\') _ = t.next() else if (c == close) break true;
            } else false;
            if (closed) {
                while (t.peek()) |c| if (c == ' ' or c == '\t') {
                    _ = t.next();
                } else break;
                if (t.peek() == null or t.peek() == '\n') taken = t.index + 1;
            }
        };
        const n = taken orelse return null;
        const slot = try p.d.addresses.getOrPut(p.gpa, key);
        // The first one counts.
        if (!slot.found_existing) slot.value_ptr.* = its;
        return n;
    }

    /// The line says how the columns under the paragraph's last line stand: that is a table's head.
    fn beginTable(p: *Parser) error{OutOfMemory}!bool {
        if (p.indent() > 3) return false;
        const n = columns(p.text[p.word..p.stop]) orelse return false;
        const b = &p.d.blocks.items[p.block];
        if (b.end == b.first) return false;
        const head = p.d.lines.items[b.end - 1];
        const words = p.text[head.start..head.end];
        if (std.mem.findScalar(u8, words, '|') == null and n == 1) return false;
        if (Cells.count(words) != n) return false;
        if (b.end - b.first > 1) {
            // What stood before it is a paragraph of its own.
            b.end -= 1;
            b.to = p.d.lines.items[b.end - 1].end;
            p.d.lines.items.len -= 1;
            try p.closeLeaf();
            p.word = head.start;
            try p.begin(.table, .table);
            try p.d.lines.append(p.gpa, head);
        } else {
            b.kind = .table;
            p.leaf = .table;
        }
        p.look();
        p.toWord();
        try p.add();
        p.cells = n;
        return true;
    }
};

/// Reads the lines of a paragraph as one text.
const Reader = struct {
    text: []const u8,
    lines: []const Line,
    index: u32 = 0,
    at: u32 = 0,
    count: usize = 0,

    fn peek(r: *const Reader) ?u8 {
        if (r.index >= r.lines.len) return null;
        const l = r.lines[r.index];
        if (l.start + r.at < l.end) return r.text[l.start + r.at];
        return if (r.index + 1 < r.lines.len) '\n' else null;
    }

    fn next(r: *Reader) ?u8 {
        const c = r.peek() orelse return null;
        const l = r.lines[r.index];
        if (l.start + r.at < l.end) r.at += 1 else {
            r.index += 1;
            r.at = 0;
        }
        r.count += 1;
        return c;
    }

    /// Where it is in the source.
    fn place(r: *const Reader) u32 {
        return r.lines[r.index].start + r.at;
    }

    /// Goes past blanks and at most `breaks` line breaks.
    fn blanks(r: *Reader, breaks: usize) void {
        var left = breaks;
        while (r.peek()) |c| {
            if (c == '\n') {
                if (left == 0) return;
                left -= 1;
            } else if (c != ' ' and c != '\t') return;
            _ = r.next();
        }
    }
};

/// `===` or `---` under a paragraph makes it a heading.
fn underline(s: []const u8) ?u8 {
    if (s[0] != '=' and s[0] != '-') return null;
    const n = code.run(s, s[0]);
    if (!code.blank(s[n..])) return null;
    return if (s[0] == '=') 1 else 2;
}

/// `---`, `* * *` and the like. `s` starts with no blank.
pub fn isRule(s: []const u8) bool {
    if (s.len < 3 or (s[0] != '-' and s[0] != '*' and s[0] != '_')) return false;
    var n: usize = 0;
    for (s) |c| if (c == s[0]) {
        n += 1;
    } else if (c != ' ' and c != '\t') return false;
    return n >= 3;
}

/// How many columns `| --- | :-: |` says there are, or null when the line isn't that.
fn columns(s: []const u8) ?usize {
    if (std.mem.findScalar(u8, s, '-') == null) return null;
    var n: usize = 0;
    var it: Cells = .{ .line = s };
    while (it.next()) |c| {
        var w = s[c[0]..c[1]];
        if (w.len > 0 and w[0] == ':') w = w[1..];
        if (w.len > 0 and w[w.len - 1] == ':') w = w[0 .. w.len - 1];
        if (w.len == 0 or code.run(w, '-') != w.len) return null;
        n += 1;
    }
    return if (n == 0) null else n;
}

/// How a column of a table stands.
pub const Align = enum { left, center, right };

/// Of column `i`, by the table's second line.
pub fn alignOf(line: []const u8, i: usize) Align {
    var it: Cells = .{ .line = line };
    var n: usize = 0;
    while (it.next()) |c| : (n += 1) if (n == i) {
        const w = line[c[0]..c[1]];
        if (w.len == 0 or w[w.len - 1] != ':') return .left;
        return if (w[0] == ':') .center else .right;
    };
    return .left;
}

/// The cells of a table's line, without the blanks around them, as places in it.
pub const Cells = struct {
    line: []const u8,
    at: usize = 0,
    begun: bool = false,

    pub fn next(c: *Cells) ?[2]usize {
        if (!c.begun) {
            c.begun = true;
            c.line = std.mem.trimEnd(u8, c.line, " \t\r");
            while (c.at < c.line.len and (c.line[c.at] == ' ' or c.line[c.at] == '\t')) c.at += 1;
            if (c.at < c.line.len and c.line[c.at] == '|') c.at += 1;
        }
        if (c.at >= c.line.len) return null;
        var i = c.at;
        while (i < c.line.len) : (i += 1) {
            if (c.line[i] == '\\') i += 1 else if (c.line[i] == '|') break;
        }
        i = @min(i, c.line.len);
        var a = c.at;
        var b = i;
        c.at = i + 1;
        while (a < b and (c.line[a] == ' ' or c.line[a] == '\t')) a += 1;
        while (b > a and (c.line[b - 1] == ' ' or c.line[b - 1] == '\t')) b -= 1;
        return .{ a, b };
    }

    fn count(line: []const u8) usize {
        var it: Cells = .{ .line = line };
        var n: usize = 0;
        while (it.next() != null) n += 1;
        return n;
    }
};

const raw_names = [_][]const u8{ "pre", "script", "style", "textarea" };
const html_names = [_][]const u8{
    "address", "article", "aside",    "base",  "basefont", "blockquote", "body",       "caption", "center", "col",    "colgroup", "dd",       "details",
    "dialog",  "dir",     "div",      "dl",    "dt",       "fieldset",   "figcaption", "figure",  "footer", "form",   "frame",    "frameset", "h1",
    "h2",      "h3",      "h4",       "h5",    "h6",       "head",       "header",     "hr",      "html",   "iframe", "legend",   "li",       "link",
    "main",    "menu",    "menuitem", "nav",   "noframes", "ol",         "optgroup",   "option",  "p",      "param",  "search",   "section",  "summary",
    "table",   "tbody",   "td",       "tfoot", "th",       "thead",      "title",      "tr",      "track",  "ul",
};

/// Which kind of HTML block begins with `s` (1 to 7), or 0. The last can't end a paragraph.
fn htmlOpens(s: []const u8, in_text: bool) u8 {
    if (s.len < 2) return 0;
    if (std.mem.startsWith(u8, s, "<!--")) return 2;
    if (std.mem.startsWith(u8, s, "<?")) return 3;
    if (std.mem.startsWith(u8, s, "<![CDATA[")) return 5;
    if (s[1] == '!') return if (s.len > 2 and std.ascii.isAlphabetic(s[2])) 4 else 0;
    const closes = s[1] == '/';
    const start: usize = if (closes) 2 else 1;
    var end = start;
    while (end < s.len and (std.ascii.isAlphanumeric(s[end]) or (s[end] == '-' and end > start))) end += 1;
    const name = s[start..end];
    if (name.len == 0 or !std.ascii.isAlphabetic(name[0])) return 0;
    const after: u8 = if (end < s.len) s[end] else '\n';
    const apart = after == ' ' or after == '\t' or after == '\n' or after == '>';
    if (!closes and apart) for (raw_names) |n| if (std.ascii.eqlIgnoreCase(n, name)) return 1;
    if (apart or std.mem.startsWith(u8, s[end..], "/>")) for (html_names) |n| if (std.ascii.eqlIgnoreCase(n, name)) return 6;
    if (in_text) return 0;
    const e = tagEnd(s, end, closes) orelse return 0;
    return if (code.blank(s[e..])) 7 else 0;
}

/// Where the tag ends whose name ends at `from`, or null when it isn't a whole one.
fn tagEnd(s: []const u8, from: usize, closes: bool) ?usize {
    var i = from;
    while (true) {
        const gap = i;
        while (i < s.len and (s[i] == ' ' or s[i] == '\t')) i += 1;
        if (i >= s.len) return null;
        if (s[i] == '>') return i + 1;
        if (closes) return null;
        if (s[i] == '/') return if (i + 1 < s.len and s[i + 1] == '>') i + 2 else null;
        if (i == gap) return null;
        if (!std.ascii.isAlphabetic(s[i]) and s[i] != '_' and s[i] != ':') return null;
        while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or std.mem.findScalar(u8, "_.:-", s[i]) != null)) i += 1;
        var v = i;
        while (v < s.len and (s[v] == ' ' or s[v] == '\t')) v += 1;
        if (v >= s.len or s[v] != '=') continue;
        v += 1;
        while (v < s.len and (s[v] == ' ' or s[v] == '\t')) v += 1;
        if (v >= s.len) return null;
        if (s[v] == '"' or s[v] == '\'') {
            i = (std.mem.findScalarPos(u8, s, v + 1, s[v]) orelse return null) + 1;
        } else {
            i = v;
            while (i < s.len and std.mem.findScalar(u8, " \t\"'=<>`", s[i]) == null) i += 1;
            if (i == v) return null;
        }
    }
}

/// Whether the HTML block of kind `which` ends with line `s`. (6 and 7 end at a blank line.)
fn htmlEnds(which: u8, s: []const u8) bool {
    return switch (which) {
        1 => for (raw_names) |n| {
            var buf: [16]u8 = undefined;
            const want = std.fmt.bufPrint(&buf, "</{s}>", .{n}) catch unreachable;
            if (std.ascii.findIgnoreCase(s, want) != null) break true;
        } else false,
        2 => std.mem.find(u8, s, "-->") != null,
        3 => std.mem.find(u8, s, "?>") != null,
        4 => std.mem.findScalar(u8, s, '>') != null,
        5 => std.mem.find(u8, s, "]]>") != null,
        else => false,
    };
}

// ── Tests ──

const testing = std.testing;

/// The blocks, one a line: what holds it ("> ", "- ", "2. ", "[x] "), its kind and its text with "/" for a line
/// break.
fn expect(text: []const u8, want: []const u8) !void {
    const gpa = testing.allocator;
    var d: Doc = .{};
    defer d.deinit(gpa);
    try d.parse(gpa, text);
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const w = &out.writer;
    for (d.blocks.items) |*b| {
        var path: [most_deep]u32 = undefined;
        var n: usize = 0;
        var h = b.parent;
        while (h != none) : (h = d.holders.items[h].parent) {
            path[n] = h;
            n += 1;
        }
        while (n > 0) {
            n -= 1;
            const it = d.holders.items[path[n]];
            if (it.kind == .quote) {
                try w.writeAll("> ");
                continue;
            }
            const l = d.lists.items[it.list];
            if (l.first) |f| try w.print("{d}{c}", .{ f + it.index, l.sign }) else try w.writeByte(l.sign);
            try w.writeAll(if (l.loose) "_" else " ");
            switch (it.task) {
                .none => {},
                .open => try w.writeAll("[ ] "),
                .done => try w.writeAll("[x] "),
            }
        }
        try w.print("{t}", .{b.kind});
        if (b.level > 0) try w.print("{d}", .{b.level});
        for (d.linesOf(b), 0..) |l, i| {
            try w.writeAll(if (i == 0) ": " else "/");
            try w.splatByteAll('.', l.pad);
            try w.writeAll(text[l.start..l.end]);
        }
        try w.writeByte('\n');
    }
    testing.expectEqualStrings(want, out.written()) catch |err| {
        std.debug.print("for:\n{s}\n", .{text});
        return err;
    };
}

test "headings, paragraphs, rules and code" {
    try expect("# One #\n\ntwo\nthree  \n###### Six\n####### no\n#no\n", "heading1: One\nparagraph: two/three\nheading6: Six\nparagraph: ####### no/#no\n");
    try expect("One\n===\nTwo\nmore\n---\n---\n***\n", "heading1: One\nheading2: Two/more\nrule\nrule\n");
    try expect("```zig\n# no\n\n  x\n```\n~~~\nopen\n", "code: # no//  x\ncode: open\n");
    try expect("    a\n\n      b\n\nc\n    d\n", "code: a//  b\nparagraph: c/d\n");
    try expect("\ta\r\n\tb\r\n", "code: a/b\n");
    try expect("", "");
    try expect("#\n", "heading1: \n");
}

test "lists: their numbers, what is in them, and tight or not" {
    try expect("- a\n- b\n  c\n    - d\n\ne\n", "- paragraph: a\n- paragraph: b/c\n- - paragraph: d\nparagraph: e\n");
    try expect("- a\n\n- b\n", "-_paragraph: a\n-_paragraph: b\n");
    try expect("- a\n\n  b\n- c\n", "-_paragraph: a\n-_paragraph: b\n-_paragraph: c\n");
    try expect("3) a\n4) b\n1. c\n", "3) paragraph: a\n4) paragraph: b\n1. paragraph: c\n");
    try expect("- a\n+ b\n", "- paragraph: a\n+ paragraph: b\n");
    try expect("- ```\n  x\n\n  y\n  ```\n- b\n", "- code: x//y\n- paragraph: b\n");
    try expect("- [ ] do\n- [x] done\n- [X]no\n- [y] no\n", "- [ ] paragraph: do\n- [x] paragraph: done\n- paragraph: [X]no\n- paragraph: [y] no\n");
    try expect("text\n- list\n2. not\n", "paragraph: text\n- paragraph: list\n2. paragraph: not\n");
    try expect("- a\n  - b\n\n    c\n- d\n", "- paragraph: a\n- -_paragraph: b\n- -_paragraph: c\n- paragraph: d\n");
    try expect("-\n  a\n-\n\n  b\n", "- paragraph: a\nparagraph: b\n");
}

test "quotes, and lines that go on without their signs" {
    try expect("> a\nb\n> c\n\nd\n", "> paragraph: a/b/c\nparagraph: d\n");
    try expect("> - a\nb\n>\n> > c\n", "> - paragraph: a/b\n> > paragraph: c\n");
    try expect("> ```\n> x\ny\n", "> code: x\nparagraph: y\n");
    try expect("- a\n  > b\n  >\n- c\n", "- paragraph: a\n- > paragraph: b\n- paragraph: c\n");
}

test "tables, HTML and addresses" {
    try expect("| a | b |\n|---|:-:|\n| 1 | 2 |\n3\n\nx\n", "table: | a | b |/|---|:-:|/| 1 | 2 |/3\nparagraph: x\n");
    try expect("text\na | b\n-|-\n", "paragraph: text\ntable: a | b/-|-\n");
    try expect("a | b\n-\n", "heading2: a | b\n");
    try expect("<div>\n*a*\n\n*b*\n<b>x</b>\n", "html: <div>/*a*\nparagraph: *b*/<b>x</b>\n");
    try expect("<!-- a\n\nb -->\nc\n", "html: <!-- a//b -->\nparagraph: c\n");
    try expect("[a]: b.md\n[c]:\n  <d e> 'title'\ntext\n[x]: y z\n", "paragraph: text/[x]: y z\n");
    const gpa = testing.allocator;
    var d: Doc = .{};
    defer d.deinit(gpa);
    const text = "[A  b]: one\n[a b]: two\n";
    try d.parse(gpa, text);
    const a = d.addressOf("a\nB").?;
    try testing.expectEqualStrings("one", text[a.start..a.end]);
    try testing.expect(d.addressOf("c") == null);
}

test "any text at all: blocks lie in it, in order" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(5);
    const r = prng.random();
    const parts = [_][]const u8{ "- ", "1. ", "> ", ">", "#", " ", "  ", "    ", "\t", "\n", "\n", "\n\n", "```", "~~~", "a", "b c", "---", "===", "|", "|-|-|", "[a]: ", "[ ] ", "[x] ", "<div>", "<!--", "-->", "\r\n", "\"", "\\", "* ", "+", "\xc3\xa9", "\xff" };
    var d: Doc = .{};
    defer d.deinit(gpa);
    var buf: [600]u8 = undefined;
    for (0..30_000) |_| {
        var n: usize = 0;
        while (n + 8 < buf.len and r.uintLessThan(u8, 50) != 0) {
            const s = parts[r.uintLessThan(usize, parts.len)];
            @memcpy(buf[n..][0..s.len], s);
            n += s.len;
        }
        try d.parse(gpa, buf[0..n]);
        var at: u32 = 0;
        for (d.blocks.items) |*b| {
            try testing.expect(b.from <= b.to and b.to <= n and b.from >= at);
            at = b.from;
            for (d.linesOf(b)) |l| {
                try testing.expect(l.start <= l.end and l.end <= n and l.start >= at and l.pad < 4);
                try testing.expect(std.mem.findScalar(u8, buf[l.start..l.end], '\n') == null);
                at = l.end;
            }
        }
    }
}
