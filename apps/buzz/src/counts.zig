//! How many things are in a folder, counted away from the window's thread, for what is on screen.

const std = @import("std");
const zui = @import("zui");
const Away = @import("away.zig").Away;
const far = @import("away.zig").far;
const fs = @import("shared").fs;

const sys = zui.os.sys;

pub const Counts = struct {
    /// Readable when a count has arrived: put it in the loop, then call `take`.
    fd: sys.fd_t,
    gpa: std.mem.Allocator,
    away: *Away(Hand),
    /// By folder, its age and `hidden`. No number: it can't be read, or isn't to be.
    known: std.AutoHashMapUnmanaged(u64, ?u32) = .empty,
    /// Asked for in this frame and not there. Its paths live in `words`.
    asked: std.ArrayList(Hand.Job) = .empty,
    words: std.heap.ArenaAllocator,
    waiting: bool = false,
    results: std.ArrayList(Away(Hand).Result) = .empty,

    /// Cheap: no thread yet.
    pub fn init(gpa: std.mem.Allocator, env: sys.Environ) !Counts {
        _ = env;
        const away: *Away(Hand) = try .open(gpa, .{});
        return .{ .fd = away.done.fd, .gpa = gpa, .away = away, .words = .init(gpa) };
    }

    pub fn deinit(c: *Counts) void {
        c.away.close();
        c.known.deinit(c.gpa);
        c.asked.deinit(c.gpa);
        c.words.deinit();
        c.results.deinit(c.gpa);
    }

    /// Call before and after drawing. What wasn't asked for between them is no longer counted.
    pub fn begin(c: *Counts) void {
        c.asked.clearRetainingCapacity();
        _ = c.words.reset(.retain_capacity);
    }

    pub fn end(c: *Counts) void {
        if (c.asked.items.len == 0 and !c.waiting) return;
        c.waiting = c.asked.items.len > 0;
        c.away.want(c.asked.items) catch {};
    }

    /// How many things are in the folder `path`, or null: not known yet, or it can't be. Never waits.
    pub fn get(c: *Counts, path: [:0]const u8, mtime: i64, hidden: bool) ?u32 {
        var h: std.hash.Wyhash = .init(@intFromBool(hidden));
        h.update(std.mem.asBytes(&mtime));
        h.update(path);
        const key = h.final();
        if (c.known.get(key)) |n| return n;
        const mine = c.words.allocator().dupeSentinel(u8, path, 0) catch return null;
        c.asked.append(c.gpa, .{ .key = key, .path = mine, .hidden = hidden }) catch {};
        return null;
    }

    /// After `fd` was readable. True when something new can be drawn.
    pub fn take(c: *Counts) bool {
        c.away.take(&c.results);
        // What is on screen is soon counted again.
        if (c.known.count() > 20_000) c.known.clearRetainingCapacity();
        var new = false;
        for (c.results.items) |r| {
            c.known.put(c.gpa, r.key, r.got) catch continue;
            new = new or r.got != null;
        }
        return new;
    }
};

const Hand = struct {
    pub const Job = struct { key: u64, path: [:0]const u8, hidden: bool };
    pub const Got = ?u32;
    /// A huge folder, or one on a dead disk, holds up only one of them.
    pub const hands = 4;
    pub const rest_after = 10 * std.time.ns_per_s;

    pub fn rest(_: *Hand) void {}
    pub fn drop(_: ?u32) void {}

    pub fn do(_: *Hand, away: *Away(Hand), job: Job) void {
        // As Nautilus does by default: over a network every folder would be a question to the server.
        if (far(job.path)) return away.give(job.key, null);
        const fd = fs.openDir(std.os.linux.AT.FDCWD, job.path, true) catch return away.give(job.key, null);
        defer fs.close(fd);
        var names: fs.Names = .{ .fd = fd };
        var n: u32 = 0;
        var seen: usize = 0;
        while (names.next() catch return away.give(job.key, null)) |e| {
            seen += 1;
            if (seen % 4096 == 0 and !away.wants(job.key)) return;
            if (!job.hidden and e.name[0] == '.') continue;
            // Copies under way.
            if (std.mem.startsWith(u8, e.name, ".buzz-") and std.mem.endsWith(u8, e.name, ".part")) continue;
            n +|= 1;
        }
        away.give(job.key, n);
    }
};

const testing = std.testing;
const data_tests = @import("data_tests.zig");
const linux = std.os.linux;

/// Draws frames until nothing more comes, and gives what the last one got.
fn count(c: *Counts, path: [:0]const u8, mtime: i64, hidden: bool) !?u32 {
    while (true) {
        c.begin();
        const got = c.get(path, mtime, hidden);
        const waits = c.asked.items.len > 0;
        c.end();
        if (!waits) return got;
        if (!try data_tests.ready(c.fd, 10_000)) return error.TooSlow;
        _ = c.take();
    }
}

test "counts: what is counted, and what is remembered" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    const before = try data_tests.openFiles();
    var c: Counts = try .init(testing.allocator, home.env);
    for ([_][]const u8{ "in/a", "in/b c%#", "in/line\nbreak", "in/\xff\xfe", "in/.hidden", "in/.buzz-0123.part", "in/.buzz-x", "in/folder/deeper" }) |f| _ = try home.file(f, "", 1);
    const in = try home.at("in");
    try testing.expectEqual(5, try count(&c, in, 7, false));
    try testing.expectEqual(7, try count(&c, in, 7, true));
    // The same age: not looked at again. Another: counted anew.
    _ = try home.file("in/new", "", 1);
    try testing.expectEqual(5, try count(&c, in, 7, false));
    try testing.expectEqual(6, try count(&c, in, 8, false));
    // Empty, gone, not a folder, forbidden.
    const empty = try home.at("empty");
    try sys.makePath(empty, 0o755);
    try testing.expectEqual(0, try count(&c, empty, 1, true));
    try testing.expectEqual(null, try count(&c, try home.at("gone"), 1, true));
    try testing.expectEqual(null, try count(&c, try home.at("in/a"), 1, true));
    _ = try sys.check(linux.fchmodat(linux.AT.FDCWD, empty, 0));
    try testing.expectEqual(null, try count(&c, empty, 2, true));
    _ = try sys.check(linux.fchmodat(linux.AT.FDCWD, empty, 0o755));
    c.deinit();
    try testing.expectEqual(before, try data_tests.openFiles());
}

test "counts: a big folder that left the screen is given up" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    const a = home.arena.allocator();
    for (0..5000) |n| _ = try home.file(try a.print("big/{d}", .{n}), "", 1);
    const away: *Away(Hand) = try .open(testing.allocator, .{});
    defer away.close();
    var hand: Hand = .{};
    hand.do(away, .{ .key = 1, .path = try home.at("big"), .hidden = false });
    try testing.expectEqual(0, away.results.items.len);
    // A small one is done before anyone asks.
    hand.do(away, .{ .key = 2, .path = home.path, .hidden = false });
    try testing.expectEqual(1, away.results.items[0].got);
}

test "counts: many at once, and the ones that left the screen are let go" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    var c: Counts = try .init(testing.allocator, home.env);
    defer c.deinit();
    const a = home.arena.allocator();
    var paths: [40][:0]const u8 = undefined;
    for (&paths, 0..) |*p, i| {
        for (0..i) |n| _ = try home.file(try a.print("many/{d}/{d}", .{ i, n }), "", 1);
        p.* = try home.at(try a.print("many/{d}", .{i}));
        try sys.makePath(p.*, 0o755);
    }
    // Scrolled past: only the last frame's count.
    for (0..30) |from| {
        c.begin();
        for (paths[from..][0..10]) |p| _ = c.get(p, 1, false);
        c.end();
    }
    var there: usize = 0;
    while (there < 10) {
        if (!try data_tests.ready(c.fd, 10_000)) return error.TooSlow;
        _ = c.take();
        c.begin();
        there = 0;
        for (paths[29..39], 29..) |p, i| if (c.get(p, 1, false)) |n| {
            try testing.expectEqual(i, n);
            there += 1;
        };
        c.end();
    }
    // The last count can be there a moment before the word of it. Then nothing goes on.
    if (try data_tests.ready(c.fd, 50)) _ = c.take();
    try testing.expect(!try data_tests.ready(c.fd, 50));
}
