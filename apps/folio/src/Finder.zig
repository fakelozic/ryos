//! Finding a file, a phrase or a `#tag` in all notes, and picking a tag to put in the text: a line to type
//! in and what the search (`search/Search.zig`) finds, while it still finds more.
//!
//! The rows of the question before stay until the first answer to the new one is here, so the list
//! doesn't flicker while one types. Enter meanwhile waits for that answer: it never opens what was found for
//! other words.

const std = @import("std");
const zui = @import("zui");
const core = @import("core");
const Field = @import("Field.zig");
const Rows = @import("Rows.zig");
const Search = @import("search/Search.zig");
const tags = @import("markdown/tags.zig");
const Shell = @import("view/Shell.zig");

const Finder = @This();

/// How long a search takes before it is worth saying that it does.
const slow_ns: u64 = 200 * std.time.ns_per_ms;

pub const For = enum { notes, tag };

gpa: std.mem.Allocator,
what: For,
field: Field = .{},
rows: Rows = .{},
/// What `rows` say: of each its hit or its tag. Their texts are in `batches`.
hits: std.ArrayList(Search.Hit) = .empty,
names: std.ArrayList([]const u8) = .empty,
batches: std.ArrayList(*Search.Batch) = .empty,
/// Of the rows' own words.
arena: std.heap.ArenaAllocator,
/// The question asked last, and whether `rows` are still those of one before it.
question: u32 = 0,
old: bool = true,
done: bool = false,
/// When it was asked; it is told once that it takes long.
since: u64 = 0,
slow: bool = false,
/// Enter was pressed before there was anything to open.
enter: bool = false,
foot_buf: [200]u8 = undefined,
foot_len: usize = 0,

pub fn init(gpa: std.mem.Allocator, what: For) Finder {
    return .{ .gpa = gpa, .what = what, .arena = .init(gpa) };
}

pub fn deinit(f: *Finder) void {
    f.clear();
    f.field.deinit(f.gpa);
    f.rows.deinit(f.gpa);
    f.hits.deinit(f.gpa);
    f.names.deinit(f.gpa);
    f.batches.deinit(f.gpa);
    f.arena.deinit();
    f.* = undefined;
}

fn clear(f: *Finder) void {
    f.rows.clear();
    f.hits.clearRetainingCapacity();
    f.names.clearRetainingCapacity();
    for (f.batches.items) |b| b.destroy();
    f.batches.clearRetainingCapacity();
    _ = f.arena.reset(.retain_capacity);
    f.foot_len = 0;
}

/// What is asked for.
pub fn words(f: *const Finder) []const u8 {
    return std.mem.trim(u8, f.field.text.items, " \t");
}

/// Asks for what the line says now.
pub fn ask(f: *Finder, search: *Search, now: u64) error{OutOfMemory}!void {
    f.question = try search.ask(if (f.what == .notes) .text else .tags, f.words());
    f.old = true;
    f.done = false;
    f.since = now;
    f.slow = false;
    f.enter = false;
}

/// Takes the answers that are there. True when there is something else to show.
pub fn update(f: *Finder, search: *Search) error{OutOfMemory}!bool {
    var any = false;
    while (search.take(f.question)) |b| {
        any = true;
        if (f.old) f.clear();
        f.old = false;
        f.batches.append(f.gpa, b) catch |err| {
            b.destroy();
            return err;
        };
        try f.put(b);
    }
    return any;
}

fn put(f: *Finder, b: *const Search.Batch) error{OutOfMemory}!void {
    const a = f.arena.allocator();
    for (b.hits) |h| {
        try f.hits.ensureUnusedCapacity(f.gpa, 1);
        try f.rows.items.append(f.gpa, .{
            .icon = if (h.kind == .markdown) .markdown else .plain,
            .name = h.shown,
            .more = if (h.place) |p| p.snippet else "",
            .hint = if (h.place) |p| try std.fmt.allocPrint(a, "L{d}", .{p.line + 1}) else "",
        });
        f.hits.appendAssumeCapacity(h);
    }
    for (b.tags) |t| {
        try f.names.ensureUnusedCapacity(f.gpa, 1);
        try f.rows.items.append(f.gpa, .{
            .name = t.name,
            .hint = if (t.files == 1) "1 note" else try std.fmt.allocPrint(a, "{d} notes", .{t.files}),
        });
        f.names.appendAssumeCapacity(t.name);
    }
    if (!b.last) return;
    f.done = true;
    if (f.what == .tag) if (try f.newTag(a)) |name| {
        for (f.names.items) |n| {
            if (tags.same(n, name)) break;
        } else {
            try f.names.ensureUnusedCapacity(f.gpa, 1);
            try f.rows.items.append(f.gpa, .{ .name = name, .hint = "new" });
            f.names.appendAssumeCapacity(name);
        }
    };
    var w: std.Io.Writer = .fixed(&f.foot_buf);
    writeFoot(&w, b) catch {};
    f.foot_len = w.end;
}

/// The tag the line says, or null when it isn't one.
fn newTag(f: *const Finder, a: std.mem.Allocator) error{OutOfMemory}!?[]const u8 {
    const it = f.words();
    if (it.len == 0) return null;
    const name = if (it[0] == '#') try a.dupe(u8, it) else try std.fmt.allocPrint(a, "#{s}", .{it});
    return if (tags.isTag(name)) name else null;
}

/// What the person should know about what isn't listed.
pub fn foot(f: *const Finder) []const u8 {
    return std.mem.trimEnd(u8, f.foot_buf[0..f.foot_len], " ");
}

fn writeFoot(w: *std.Io.Writer, b: *const Search.Batch) !void {
    if (b.failed) return w.writeAll("There isn't enough memory to search");
    if (b.more) {
        try w.print("The first {d} are listed. ", .{Search.most_hits});
    } else if (b.more_in_file) try w.print("The first {d} of a file are listed. ", .{Search.most_in_file});
    const s = b.skipped;
    if (!s.any()) return;
    try w.writeAll("Not searched: ");
    var first = true;
    const parts = [_]struct { u32, []const u8, []const u8 }{
        .{ s.unreadable, "unreadable", "unreadable" },
        .{ s.not_text, "not text", "not text" },
        .{ s.too_big, "too big", "too big" },
        .{ s.links, "linked folder", "linked folders" },
    };
    for (parts) |p| if (p[0] > 0) {
        if (!first) try w.writeAll(", ");
        first = false;
        try w.print("{d} {s}", .{ p[0], if (p[0] == 1) p[1] else p[2] });
    };
    if (s.files) try w.writeAll(if (first) "some, there are too many files" else ", and there are too many files");
}

/// Above the rows, while there are none.
pub fn note(f: *const Finder) []const u8 {
    if (f.rows.items.items.len > 0) return "";
    if (!f.done or f.old) return if (f.slow) "Searching\u{2026}" else "";
    if (f.what == .tag and f.words().len == 0) return "There are no tags yet: type a new one";
    // Every note is listed when nothing is asked.
    if (f.what == .notes and f.words().len == 0) return "There are no notes here yet";
    return "No matches";
}

/// When to look again whether it takes long, or null.
pub fn due(f: *Finder, now: u64) struct { at: ?u64, changed: bool } {
    if (f.done or f.slow) return .{ .at = null, .changed = false };
    if (now < f.since + slow_ns) return .{ .at = f.since + slow_ns, .changed = false };
    f.slow = true;
    return .{ .at = null, .changed = true };
}

/// Where a hit is in the text of its file as it is now.
pub const Found = struct { start: usize, end: usize };

/// Finds the place again that was hit: the same line where it was, else the nearest one that is the same, else
/// the words where they were. Null when it isn't there any more.
pub fn locate(doc: *const core.Document, p: *const Search.Hit.Place, asked: []const u8) ?Found {
    if (p.line < doc.lineCount()) if (at(doc, p, p.line)) |f| return f;
    var by: usize = 1;
    while (by <= p.line or p.line + by < doc.lineCount()) : (by += 1) {
        if (by <= p.line and p.line - by < doc.lineCount()) if (at(doc, p, p.line - by)) |f| return f;
        if (p.line + by < doc.lineCount()) if (at(doc, p, p.line + by)) |f| return f;
    }
    // The line was edited, but what was looked for is still there.
    if (asked.len == 0 or p.at >= doc.len()) return null;
    const start = core.search.inDocument(doc, .{ .needle = asked, .fold = true }, .{ .start = p.at, .end = p.at + 1 }) orelse return null;
    return .{ .start = start, .end = start + asked.len };
}

fn at(doc: *const core.Document, p: *const Search.Hit.Place, line: usize) ?Found {
    const r = doc.lineRange(line);
    if (p.column + p.len > r.end - r.start) return null;
    const parts = doc.bytes(r);
    if (core.disk.hash(&parts) != p.hash) return null;
    return .{ .start = r.start + p.column, .end = r.start + p.column + p.len };
}
