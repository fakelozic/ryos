//! The searching thread's side of `Search.zig`: what files there are, and the places in them.

const std = @import("std");
const zui = @import("zui");
const core = @import("core");
const Search = @import("Search.zig");
const entries = @import("../workspace/entries.zig");
const Tree = @import("../workspace/Tree.zig");
const tags = @import("../markdown/tags.zig");

const linux = std.os.linux;
const sys = zui.os.sys;
const Kind = entries.Kind;
const Batch = Search.Batch;
const Hit = Search.Hit;
const Question = Search.Question;
const Skipped = Search.Skipped;
const Space = Search.Space;
const Tag = Search.Tag;
const most_hits = Search.most_hits;
const most_in_file = Search.most_in_file;

const Worker = @This();

/// Files in the folder. More aren't looked at, and that is said.
const most_files = 200_000;
/// How much of a line is shown.
const most_snippet = 200;
/// How much text is searched before looking whether that is still wanted.
const slice = 4 << 20;
/// Hits are shown at least this often while there are more.
const flush_ns = 8 * std.time.ns_per_ms;

const File = struct {
    /// From the root, or how an open text is called.
    shown: []const u8,
    kind: Kind,
    /// Of `Space.open`, or null for a file of the folder.
    open: ?u32 = null,
    /// What was found when it was read the first time.
    state: enum { unknown, good, bad } = .unknown,
};

const Counted = struct { name: []const u8, files: u32, last: u32 };

s: *Search,
gpa: std.mem.Allocator,
space: ?*Space = null,
/// The files, once a question needed them.
catalog: ?[]File = null,
/// Of the folders. Those of files are counted into it when they are first read.
skipped: Skipped = .{},
/// The tags of all of them, once they were asked for, by their small letters.
counted: ?std.StringArrayHashMapUnmanaged(Counted) = null,
buf: std.ArrayList(u8) = .empty,
arena: std.heap.ArenaAllocator,

fn forget(w: *Worker) void {
    w.catalog = null;
    w.counted = null;
    w.skipped = .{};
    _ = w.arena.reset(.free_all);
    w.buf.clearAndFree(w.gpa);
    if (w.space) |s| s.destroy();
    w.space = null;
}

pub fn run(s: *Search) void {
    var w: Worker = .{ .s = s, .gpa = s.gpa, .arena = .init(s.gpa) };
    defer {
        w.forget();
        w.arena.deinit();
    }
    while (true) {
        s.mutex.lock();
        const n = s.next;
        s.next = .{};
        s.mutex.unlock();
        if (n.space != null or n.close or n.stop) {
            w.forget();
            w.space = n.space;
        }
        if (n.question) |q| {
            defer s.gpa.free(q.words);
            if (!n.stop) w.answer(q);
        }
        if (n.stop) return;
        if (n.space == null and n.question == null and !n.close) s.bell.wait() catch return;
    }
}

const Stop = error{ Stopped, OutOfMemory };

/// Where the hits of one question go.
const Out = struct {
    w: *Worker,
    question: u32,
    batch: ?*Batch = null,
    hits: std.ArrayList(Hit) = .empty,
    total: usize = 0,
    more: bool = false,
    more_in_file: bool = false,
    flushed: u64,

    fn arena(o: *Out) error{OutOfMemory}!std.mem.Allocator {
        if (o.batch == null) {
            const b = try o.w.gpa.create(Batch);
            b.* = .{ .arena = .init(o.w.gpa), .question = o.question };
            o.batch = b;
        }
        return o.batch.?.arena.allocator();
    }

    fn add(o: *Out, hit: Hit) Stop!void {
        try o.hits.append(try o.arena(), hit);
        o.total += 1;
        if (o.hits.items.len >= 128) try o.send(false);
    }

    fn full(o: *Out) bool {
        if (o.total < most_hits) return false;
        o.more = true;
        return true;
    }

    /// Between two files.
    fn pause(o: *Out) Stop!void {
        try o.w.check(o.question);
        if (o.hits.items.len > 0 and sys.monoNs() - o.flushed > flush_ns) try o.send(false);
    }

    fn send(o: *Out, last: bool) Stop!void {
        _ = try o.arena();
        const b = o.batch.?;
        b.hits = o.hits.items;
        b.last = last;
        b.more = o.more;
        b.more_in_file = o.more_in_file;
        b.skipped = o.w.skipped;
        while (!o.w.s.batches.push(b)) {
            try o.w.check(o.question);
            sys.sleepNs(std.time.ns_per_ms);
        }
        o.batch = null;
        o.hits = .empty;
        o.flushed = sys.monoNs();
    }

    fn deinit(o: *Out) void {
        if (o.batch) |b| b.destroy();
    }
};

fn check(w: *Worker, question: u32) error{Stopped}!void {
    if (@atomicLoad(u32, &w.s.number, .acquire) != question) return error.Stopped;
}

fn answer(w: *Worker, q: Question) void {
    var out: Out = .{ .w = w, .question = q.number, .flushed = sys.monoNs() };
    defer out.deinit();
    w.find(q, &out) catch |err| switch (err) {
        error.Stopped => {},
        error.OutOfMemory => {
            out.deinit();
            out.batch = null;
            out.hits = .empty;
            const b = w.gpa.create(Batch) catch return;
            b.* = .{ .arena = .init(w.gpa), .question = q.number, .last = true, .failed = true };
            while (!w.s.batches.push(b)) {
                w.check(q.number) catch return b.destroy();
                sys.sleepNs(std.time.ns_per_ms);
            }
        },
    };
}

fn find(w: *Worker, q: Question, out: *Out) Stop!void {
    const files = try w.allFiles(q.number);
    switch (q.what) {
        .tags => try w.listTags(files, q, out),
        .text => if (q.words.len == 0) {
            for (files) |*f| {
                if (out.full()) break;
                try out.add(try w.named(f, out));
            }
        } else if (std.mem.eql(u8, q.words, "#") or tags.isTag(q.words)) {
            try w.findTag(files, q, out);
        } else try w.findText(files, q, out),
    }
    try out.send(true);
}

fn named(w: *Worker, f: *const File, out: *Out) error{OutOfMemory}!Hit {
    const a = try out.arena();
    const its = if (f.open) |i| w.space.?.open[i] else null;
    return .{
        .full = if (its) |o| try a.dupe(u8, o.full) else try std.fs.path.join(a, &.{ w.space.?.root, f.shown }),
        .shown = try a.dupe(u8, f.shown),
        .kind = f.kind,
        .tab = if (its) |o| (if (o.text != null) o.tab else 0) else 0,
    };
}

/// The files there are to search.
fn allFiles(w: *Worker, question: u32) Stop![]File {
    if (w.catalog) |c| return c;
    const space = w.space orelse return &.{};
    _ = w.arena.reset(.retain_capacity);
    w.skipped = .{};
    const a = w.arena.allocator();
    var all: std.ArrayList(File) = .empty;
    // Texts from elsewhere first: they are open.
    var inside: std.StringHashMapUnmanaged(u32) = .empty;
    for (space.open, 0..) |o, i| {
        if (within(space.root, o.full)) |sub| {
            if (o.text != null) try inside.put(a, sub, @intCast(i));
        } else try all.append(a, .{ .shown = o.shown, .kind = o.kind, .open = @intCast(i) });
    }
    const first = all.items.len;
    if (space.root.len > 0) try w.walk(space.root, a, &all, question);
    for (all.items[first..]) |*f| if (inside.fetchRemove(f.shown)) |kv| {
        f.open = kv.value;
    };
    // Unsaved, and not on the disk: a new file, or one that was deleted.
    var rest = inside.valueIterator();
    while (rest.next()) |i| {
        const o = space.open[i.*];
        try all.append(a, .{ .shown = o.shown, .kind = o.kind, .open = i.* });
    }
    std.mem.sortUnstable(File, all.items[first..], {}, struct {
        fn less(_: void, x: File, y: File) bool {
            return entries.before(x.shown, y.shown);
        }
    }.less);
    w.catalog = all.items;
    return all.items;
}

/// `path` as seen from `root`, or null when it isn't in it.
fn within(root: []const u8, path: []const u8) ?[]const u8 {
    return if (root.len == 0) null else Tree.within(root, path);
}

fn walk(w: *Worker, root: []const u8, a: std.mem.Allocator, all: *std.ArrayList(File), question: u32) Stop!void {
    var folders: std.ArrayList([]const u8) = .empty;
    try folders.append(a, "");
    var n: usize = 0;
    while (folders.pop()) |folder| {
        try w.check(question);
        const path = sys.Path.join(&.{ if (root.len == 1) "" else root, folder }) catch {
            w.skipped.unreadable += 1;
            continue;
        };
        var it = entries.Entries.open(if (path.slice().len == 0) "/" else path.z(), folder.len == 0) catch |err| {
            // Gone since its folder was read: then there is nothing to say about it.
            if (err != error.NotFound) w.skipped.unreadable += 1;
            continue;
        };
        defer it.close();
        while (it.next()) |e| {
            if (e.name[0] == '.') continue;
            const kind = entries.kindOf(e.name);
            const is = sys.entryKind(it.fd, e.name, e.type);
            const sub = switch (is) {
                .directory => true,
                .file => false,
                .link => link: {
                    var st: linux.Statx = undefined;
                    _ = sys.check(linux.statx(it.fd, e.name, 0, .{ .TYPE = true }, &st)) catch continue;
                    switch (st.mode & linux.S.IFMT) {
                        linux.S.IFREG => break :link false,
                        linux.S.IFDIR => w.skipped.links += 1,
                        else => {},
                    }
                    continue;
                },
                else => continue,
            };
            if (!sub and kind == null) continue;
            const shown = if (folder.len == 0) try a.dupe(u8, e.name) else try std.fmt.allocPrint(a, "{s}/{s}", .{ folder, e.name });
            if (sub) {
                try folders.append(a, shown);
                continue;
            }
            if (n == most_files) {
                w.skipped.files = true;
                return;
            }
            n += 1;
            if (n % 1024 == 0) try w.check(question);
            try all.append(a, .{ .shown = shown, .kind = kind.? });
        }
        if (it.failed) w.skipped.unreadable += 1;
    }
}

/// The text of `f`, or null when it has none one can search. Valid until the next call.
fn read(w: *Worker, f: *File, question: u32) Stop!?[]const u8 {
    if (f.open) |i| if (w.space.?.open[i].text) |t| return t;
    if (f.state == .bad) return null;
    const bytes = w.load(f, question) catch |err| {
        switch (err) {
            error.Stopped => return error.Stopped,
            error.OutOfMemory => return error.OutOfMemory,
            error.NotFound => {},
            error.TooBig => w.skipped.too_big += 1,
            else => w.skipped.unreadable += 1,
        }
        f.state = .bad;
        return null;
    };
    if (f.state == .unknown) {
        f.state = if (std.mem.findScalar(u8, bytes, 0) == null and std.unicode.utf8ValidateSlice(bytes)) .good else .bad;
        if (f.state == .bad) {
            w.skipped.not_text += 1;
            return null;
        }
    }
    return if (std.mem.startsWith(u8, bytes, "\xEF\xBB\xBF")) bytes[3..] else bytes;
}

fn load(w: *Worker, f: *const File, question: u32) ![]const u8 {
    const space = w.space.?;
    const path = if (f.open) |i| try sys.Path.from(space.open[i].full) else try sys.Path.join(&.{ if (space.root.len == 1) "" else space.root, f.shown });
    // Not waiting for the other side, should it be a pipe by now.
    const fd = try sys.open(path.z(), .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .NOCTTY = true }, 0);
    defer sys.close(fd);
    const st = try sys.fstat(fd);
    if (st.kind != .file) return error.NotAFile;
    if (st.size > core.disk.max_bytes) return error.TooBig;
    w.buf.clearRetainingCapacity();
    // One more than it has, to see its end.
    try w.buf.ensureTotalCapacity(w.gpa, @as(usize, @intCast(st.size)) + 1);
    while (true) {
        if (w.buf.items.len > core.disk.max_bytes) return error.TooBig;
        const room = w.buf.unusedCapacitySlice();
        const n = try sys.read(fd, room[0..@min(room.len, slice)]);
        if (n == 0) return w.buf.items;
        w.buf.items.len += n;
        if (w.buf.items.len == w.buf.capacity) try w.buf.ensureUnusedCapacity(w.gpa, 64 << 10);
        if (n == slice) try w.check(question);
    }
}

/// 0: its name is `words`, with or without its ending. 1: it begins with them. 2: they are in its path.
fn rankOf(shown: []const u8, words: []const u8) ?u8 {
    const name = std.fs.path.basename(shown);
    if (std.ascii.eqlIgnoreCase(name, words) or std.ascii.eqlIgnoreCase(name[0 .. name.len - std.fs.path.extension(name).len], words)) return 0;
    if (std.ascii.startsWithIgnoreCase(name, words)) return 1;
    return if (core.search.find(shown, 0, .{ .needle = words, .fold = true }) != null) 2 else null;
}

/// The files that fit by their names, best first: those with the words as they stand, then those with each
/// word somewhere in the name or the folders' names, accents or not. `slips` forgives typing mistakes in these.
fn byName(w: *Worker, a: std.mem.Allocator, all: []const File, q: Question, slips: bool) Stop![]const u32 {
    // "C#", "#tag" and "[ ]" are meant as they stand: without their signs they fit far too much.
    const as_is = for (q.words) |c| {
        if (c < 0x80 and !std.ascii.isAlphanumeric(c) and std.mem.findScalar(u8, " \t-_./,'", c) == null) break true;
    } else false;
    const question: zui.find.Question = .init(if (as_is) "" else q.words);
    const Fit = struct {
        file: u32,
        points: u32,
        fn better(_: void, x: @This(), y: @This()) bool {
            return x.points > y.points;
        }
    };
    var fits: std.ArrayList(Fit) = .empty;
    for (all, 0..) |f, i| {
        if (i % 1024 == 0) try w.check(q.number);
        const points = if (rankOf(f.shown, q.words)) |rank|
            @as(u32, std.math.maxInt(u32)) - rank
        else if (!question.empty())
            question.score(&.{ std.fs.path.stem(f.shown), std.fs.path.dirname(f.shown) orelse "" }, .{ .slips = slips, .shorter = false })
        else
            0;
        if (points > 0) try fits.append(a, .{ .file = @intCast(i), .points = points });
    }
    // Stable: what fits as well stays in the order of the folder.
    std.mem.sort(Fit, fits.items, {}, Fit.better);
    const out = try a.alloc(u32, fits.items.len);
    for (fits.items, out) |f, *o| o.* = f.file;
    return out;
}

fn findText(w: *Worker, all: []File, q: Question, out: *Out) Stop!void {
    var scratch: std.heap.ArenaAllocator = .init(w.gpa);
    defer scratch.deinit();
    const a = scratch.allocator();
    const first = try w.byName(a, all, q, false);
    var done: std.bit_set.DynamicBitSetUnmanaged = try .initEmpty(a, all.len);
    for (first) |i| {
        if (out.full()) return;
        done.set(i);
        if (!try w.textHits(&all[i], q, out)) try out.add(try w.named(&all[i], out));
        try out.pause();
    }
    for (all, 0..) |*f, i| {
        if (done.isSet(i)) continue;
        if (out.full()) return;
        _ = try w.textHits(f, q, out);
        try out.pause();
    }
    // Nowhere: names that are nearly it.
    if (out.total == 0) for (try w.byName(a, all, q, true)) |i| {
        if (out.full()) return;
        try out.add(try w.named(&all[i], out));
    };
}

/// Adds the places in one file. False when there are none.
fn textHits(w: *Worker, f: *File, q: Question, out: *Out) Stop!bool {
    const text = try w.read(f, q.number) orelse return false;
    const query: core.search.Query = .{ .needle = q.words, .fold = true };
    var lines: Lines = .{ .text = text };
    var n: usize = 0;
    var at: usize = 0;
    while (try w.nextMatch(text, at, query, q.number)) |i| {
        if (n == most_in_file) {
            out.more_in_file = true;
            break;
        }
        if (n > 0 and out.full()) break;
        const line = lines.of(i);
        var hit = try w.named(f, out);
        hit.place = try place(try out.arena(), text, line, i, q.words.len);
        try out.add(hit);
        n += 1;
        // One row for a line.
        at = line.end + 1;
    }
    return n > 0;
}

/// Where `query` is at or after `from`, looking now and then whether that is still wanted.
fn nextMatch(w: *Worker, text: []const u8, from: usize, query: core.search.Query, question: u32) error{Stopped}!?usize {
    var at = from;
    while (at < text.len) {
        const end = @min(text.len, at + slice + query.needle.len - 1);
        if (core.search.find(text[at..end], 0, query)) |i| return at + i;
        if (end == text.len) return null;
        at += slice;
        try w.check(question);
    }
    return null;
}

/// Lines by a place in them, going down a text.
const Lines = struct {
    text: []const u8,
    start: usize = 0,
    number: usize = 0,

    const Line = struct { start: usize, end: usize, number: usize };

    fn of(l: *Lines, at: usize) Line {
        l.number += std.mem.countScalar(u8, l.text[l.start..at], '\n');
        if (std.mem.findScalarLast(u8, l.text[l.start..at], '\n')) |i| l.start += i + 1;
        const end = std.mem.findScalarPos(u8, l.text, at, '\n') orelse l.text.len;
        return .{ .start = l.start, .end = end, .number = l.number };
    }
};

fn place(a: std.mem.Allocator, text: []const u8, line: Lines.Line, at: usize, len: usize) error{OutOfMemory}!Hit.Place {
    var all = text[line.start..line.end];
    // As `Document.lineRange` has it.
    if (line.end < text.len and std.mem.endsWith(u8, all, "\r")) all = all[0 .. all.len - 1];
    return .{
        .at = at,
        .len = len,
        .column = at - line.start,
        .line = line.number,
        .hash = core.disk.hash(&.{all}),
        .snippet = try snippet(a, all, at - line.start),
    };
}

/// `line` around `at` for a list's row: without the blanks at its ends, and in a long line from a few words before
/// the match on.
fn snippet(a: std.mem.Allocator, line: []const u8, at: usize) error{OutOfMemory}![]const u8 {
    const blanks = " \t\r";
    var start = @min(line.len - std.mem.trimStart(u8, line, blanks).len, at);
    const cut = at - start > 48;
    if (cut) {
        start = floor(line, at - 24);
        // From a word on, when one begins soon.
        if (std.mem.findAnyPos(u8, line[0..at], start, blanks)) |i| start = i + 1;
    }
    const end = floor(line, @min(line.len, start + most_snippet));
    const words = std.mem.trimEnd(u8, line[start..end], blanks);
    const out = try a.alloc(u8, words.len + if (cut) "\u{2026}".len else 0);
    if (cut) @memcpy(out[0.."\u{2026}".len], "\u{2026}");
    const body = out[out.len - words.len ..];
    for (words, body) |c, *o| o.* = if (c < ' ' or c == 0x7f) ' ' else c;
    return out;
}

/// `i`, or the start of the character it is in.
fn floor(s: []const u8, i: usize) usize {
    if (i >= s.len) return s.len;
    var at = i;
    while (at > 0 and i - at < 3 and s[at] & 0xc0 == 0x80) at -= 1;
    return at;
}

fn findTag(w: *Worker, all: []File, q: Question, out: *Out) Stop!void {
    var scratch: std.heap.ArenaAllocator = .init(w.gpa);
    defer scratch.deinit();
    const a = scratch.allocator();
    // Longer tags, and what is no tag, wait until every one that is exactly this is there.
    var longer: std.ArrayList(Hit) = .empty;
    var letters: std.ArrayList(Hit) = .empty;
    for (all) |*f| {
        if (out.full()) return;
        const text = try w.read(f, q.number) orelse continue;
        var it: tags.Tags = .{ .text = text, .markdown = f.kind == .markdown };
        var lines: Lines = .{ .text = text };
        var last_line: ?usize = null;
        var n: usize = 0;
        while (it.next()) |t| {
            const name = t.of(text);
            if (!std.ascii.startsWithIgnoreCase(name, q.words)) continue;
            const exact = name.len == q.words.len;
            const line = lines.of(t.start);
            // One row for a line and rank.
            if (exact and last_line == line.number) continue;
            if (n == most_in_file) {
                out.more_in_file = true;
                break;
            }
            n += 1;
            if (exact) {
                last_line = line.number;
                var hit = try w.named(f, out);
                hit.place = try place(try out.arena(), text, line, t.start, name.len);
                try out.add(hit);
            } else if (longer.items.len < most_hits) try longer.append(a, try w.held(a, f, text, line, t.start, name.len));
        }
        if (q.words.len > 1 and letters.items.len < most_hits) {
            // The same letters in code, in an address, within a word.
            const query: core.search.Query = .{ .needle = q.words, .fold = true };
            it = .{ .text = text, .markdown = f.kind == .markdown };
            var tag = it.next();
            var where: Lines = .{ .text = text };
            var at: usize = 0;
            var m: usize = 0;
            while (try w.nextMatch(text, at, query, q.number)) |i| : (at = i + 1) {
                while (tag) |t| : (tag = it.next()) if (t.end > i) break;
                if (tag) |t| if (t.start <= i) continue;
                if (m == most_in_file) break;
                m += 1;
                try letters.append(a, try w.held(a, f, text, where.of(i), i, q.words.len));
            }
        }
        try out.pause();
    }
    if (q.words.len > 1) for (try w.byName(a, all, q, false)) |i| {
        if (out.full()) return;
        try out.add(try w.named(&all[i], out));
    };
    for ([_][]const Hit{ longer.items, letters.items }) |held_hits| for (held_hits) |h| {
        if (out.full()) return;
        const to = try out.arena();
        var hit = h;
        hit.full = try to.dupe(u8, h.full);
        hit.shown = try to.dupe(u8, h.shown);
        hit.place.?.snippet = try to.dupe(u8, h.place.?.snippet);
        try out.add(hit);
    };
}

/// A hit for later, in `a`.
fn held(w: *Worker, a: std.mem.Allocator, f: *const File, text: []const u8, line: Lines.Line, at: usize, len: usize) error{OutOfMemory}!Hit {
    const space = w.space.?;
    const its = if (f.open) |i| space.open[i] else null;
    return .{
        .full = if (its) |o| o.full else try std.fs.path.join(a, &.{ space.root, f.shown }),
        .shown = f.shown,
        .kind = f.kind,
        .tab = if (its) |o| (if (o.text != null) o.tab else 0) else 0,
        .place = try place(a, text, line, at, len),
    };
}

/// The tags there are, those that are or begin with the words first, and the most used first.
fn listTags(w: *Worker, all: []File, q: Question, out: *Out) Stop!void {
    if (w.counted == null) {
        var counted: std.StringArrayHashMapUnmanaged(Counted) = .empty;
        const a = w.arena.allocator();
        for (all, 1..) |*f, number| {
            try w.check(q.number);
            const text = try w.read(f, q.number) orelse continue;
            var it: tags.Tags = .{ .text = text, .markdown = f.kind == .markdown };
            while (it.next()) |t| {
                const name = t.of(text);
                var small_buf: [128]u8 = undefined;
                if (name.len > small_buf.len) continue;
                const small = std.ascii.lowerString(&small_buf, name);
                const got = try counted.getOrPut(a, small);
                if (!got.found_existing) {
                    got.key_ptr.* = "";
                    errdefer _ = counted.pop();
                    got.key_ptr.* = try a.dupe(u8, small);
                    got.value_ptr.* = .{ .name = try a.dupe(u8, name), .files = 0, .last = 0 };
                }
                if (got.value_ptr.last == number) continue;
                got.value_ptr.last = @intCast(number);
                got.value_ptr.files += 1;
            }
        }
        w.counted = counted;
    }
    const to = try out.arena();
    var list: std.ArrayList(Tag) = .empty;
    const words = std.mem.trimStart(u8, q.words, "#");
    for ([_]u8{ 0, 1, 2 }) |rank| {
        const from = list.items.len;
        for (w.counted.?.values()) |c| {
            const i = if (words.len == 0) 0 else core.search.find(c.name[1..], 0, .{ .needle = words, .fold = true }) orelse continue;
            const its: u8 = if (i > 0) 2 else if (c.name.len - 1 == words.len) 0 else 1;
            if (its != rank) continue;
            try list.append(to, .{ .name = c.name, .files = c.files });
        }
        std.mem.sortUnstable(Tag, list.items[from..], {}, struct {
            fn less(_: void, x: Tag, y: Tag) bool {
                return if (x.files != y.files) x.files > y.files else entries.before(x.name, y.name);
            }
        }.less);
    }
    if (list.items.len > most_hits) {
        list.shrinkRetainingCapacity(most_hits);
        out.more = true;
    }
    for (list.items) |*t| t.name = try to.dupe(u8, t.name);
    out.batch.?.tags = list.items;
}
