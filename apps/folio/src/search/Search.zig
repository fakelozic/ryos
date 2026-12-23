//! Looks through the notes on a thread of its own: file names, texts and `#tags`.
//!
//! **What is searched.** The files folio opens in the open folder and the folders in it, not in hidden
//! ones nor through links to folders, and the files open from elsewhere. Unsaved text is searched as it is
//! on screen, in place of what the disk has (`Space`). There is no index: each question reads the
//! files again, which finds the first place in 100 MB of notes well within a tenth of a second.
//!
//! **Order.** Files whose name is what was typed, whose name begins with it, whose path has it, whose path
//! has its words in any order (`zui.find`), then the rest, each with the places in its text. When there is
//! nothing at all, names that are nearly what was typed. For a tag: that tag first, then longer ones, then the same
//! letters where they are no tag. What comes later is always added at the end, so nothing the person
//! looks at moves.
//!
//! **Another question** stops the one before it, between two files or within a few megabytes of one.
//! Answers say which question they are for; the app drops old ones.

const std = @import("std");
const zui = @import("zui");
const Kind = @import("../workspace/entries.zig").Kind;
const Worker = @import("Worker.zig");

const os = zui.os;
const sys = os.sys;

const Search = @This();

/// Hits of one question: nobody reads more, a longer word finds what isn't here.
pub const most_hits = 1000;
/// Of these in one file.
pub const most_in_file = 20;

/// What is searched, as it is when the search opens.
pub const Space = struct {
    arena: std.heap.ArenaAllocator,
    /// The open folder, from "/"; empty when there is none.
    root: []const u8 = "",
    /// Open texts: the unsaved ones, and those of files that aren't in the folder.
    open: []const Open = &.{},

    pub const Open = struct {
        /// `Tab.id`.
        tab: u32,
        /// From "/"; empty when it has no file.
        full: []const u8,
        shown: []const u8,
        kind: Kind,
        /// Null: what the disk has.
        text: ?[]const u8,
    };

    pub fn create(gpa: std.mem.Allocator) error{OutOfMemory}!*Space {
        const s = try gpa.create(Space);
        s.* = .{ .arena = .init(gpa) };
        return s;
    }

    pub fn destroy(s: *Space) void {
        const gpa = s.arena.child_allocator;
        s.arena.deinit();
        gpa.destroy(s);
    }
};

pub const Hit = struct {
    /// From "/"; empty for a text without a file.
    full: []const u8,
    shown: []const u8,
    kind: Kind,
    /// The tab with the unsaved text, or 0.
    tab: u32,
    /// Where in the text; null when only the name fits.
    place: ?Place = null,

    pub const Place = struct {
        /// In the text without its byte order mark.
        at: usize,
        len: usize,
        /// From the line's start.
        column: usize,
        /// From 0.
        line: usize,
        /// Of the whole line without its line break, to know it again.
        hash: u64,
        /// The line around the match, on one row.
        snippet: []const u8,
    };
};

/// A tag, and in how many files it is.
pub const Tag = struct { name: []const u8, files: u32 };

/// What wasn't searched.
pub const Skipped = struct {
    unreadable: u32 = 0,
    not_text: u32 = 0,
    too_big: u32 = 0,
    links: u32 = 0,
    /// There are more files than are looked at.
    files: bool = false,

    pub fn any(s: Skipped) bool {
        return !std.meta.eql(s, Skipped{});
    }
};

/// Some answers. `destroy` it.
pub const Batch = struct {
    arena: std.heap.ArenaAllocator,
    question: u32,
    hits: []const Hit = &.{},
    tags: []const Tag = &.{},
    /// No more come.
    last: bool = false,
    skipped: Skipped = .{},
    /// There is more than is shown, in all or in one file.
    more: bool = false,
    more_in_file: bool = false,
    /// There wasn't enough memory for all of it.
    failed: bool = false,

    pub fn destroy(b: *Batch) void {
        const gpa = b.arena.child_allocator;
        b.arena.deinit();
        gpa.destroy(b);
    }
};

pub const What = enum { text, tags };

pub const Question = struct {
    number: u32,
    what: What,
    words: []u8,
};

/// What the worker should do next. A newer one takes the place of one it didn't start.
pub const Next = struct {
    space: ?*Space = null,
    close: bool = false,
    question: ?Question = null,
    stop: bool = false,
};

gpa: std.mem.Allocator,
thread: ?std.Thread = null,
bell: os.sync.Bell = .{ .fd = -1 },
mutex: os.Mutex = .{},
next: Next = .{},
/// The newest question, or that nothing is asked any more.
number: u32 = 0,
/// Batches, and a wake for the loop when one comes.
batches: os.Queue(*Batch, 32) = .{},

pub fn init(gpa: std.mem.Allocator) Search {
    return .{ .gpa = gpa };
}

pub fn deinit(s: *Search) void {
    if (s.thread) |t| {
        s.mutex.lock();
        s.next.stop = true;
        s.mutex.unlock();
        _ = @atomicRmw(u32, &s.number, .Add, 1, .release);
        s.bell.ring();
        t.join();
        s.bell.close();
    }
    while (s.batches.pop()) |b| b.destroy();
    s.batches.closeWake();
    s.drop(&s.next);
    s.* = undefined;
}

fn drop(s: *Search, n: *Next) void {
    if (n.space) |it| it.destroy();
    if (n.question) |q| s.gpa.free(q.words);
    n.* = .{};
}

/// From now on `space` is searched. It is the search's from here on, also when this fails.
pub fn open(s: *Search, space: *Space) !void {
    errdefer space.destroy();
    if (s.thread == null) {
        s.bell = try .open();
        errdefer {
            s.bell.close();
            s.bell.fd = -1;
        }
        s.thread = try .spawn(.{ .stack_size = 1 << 20 }, Worker.run, .{s});
    }
    _ = @atomicRmw(u32, &s.number, .Add, 1, .release);
    s.mutex.lock();
    defer s.mutex.unlock();
    s.drop(&s.next);
    s.next.space = space;
}

/// Nothing is searched any more; what was kept for it goes.
pub fn close(s: *Search) void {
    if (s.thread == null) return;
    _ = @atomicRmw(u32, &s.number, .Add, 1, .release);
    s.mutex.lock();
    s.drop(&s.next);
    s.next.close = true;
    s.mutex.unlock();
    s.bell.ring();
    while (s.batches.pop()) |b| b.destroy();
}

/// Asks for `words`; the answers come in `take` with the number returned.
pub fn ask(s: *Search, what: What, words: []const u8) error{OutOfMemory}!u32 {
    const mine = try s.gpa.dupe(u8, words);
    const n = @atomicRmw(u32, &s.number, .Add, 1, .release) +% 1;
    s.mutex.lock();
    if (s.next.question) |old| s.gpa.free(old.words);
    s.next.question = .{ .number = n, .what = what, .words = mine };
    s.mutex.unlock();
    s.bell.ring();
    return n;
}

/// The next answers to question `n`; older ones are thrown away.
pub fn take(s: *Search, n: u32) ?*Batch {
    while (s.batches.pop()) |b| {
        if (b.question == n) return b;
        b.destroy();
    }
    return null;
}

test {
    _ = @import("search_test.zig");
}
