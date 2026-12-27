//! Looks for a name in all the folders below one, on a thread of its own: the nearest ones come first, as they are found.

const std = @import("std");
const zui = @import("zui");
const away = @import("away.zig");
const fs = @import("shared").fs;
const list = @import("list.zig");
const Types = @import("types.zig").Types;

const linux = std.os.linux;
const sys = zui.os.sys;
const ms = std.time.ns_per_ms;

/// Nobody reads more: then better words help.
pub const most = 1000;
/// While they still type, no folder is opened yet.
const wait_ns = 120 * ms;
/// What was found is told at most this often.
const tell_ns = 60 * ms;

pub const What = struct { text: []const u8, kind: list.Kind = .any, hidden: bool = false };

/// How many threads are looking.
var alive: std.atomic.Value(u32) = .init(0);
/// Waits until those that were ended have stopped, which takes them a moment, or half a second for a disk that doesn't
/// answer: what they read by, the types, may go then.
pub fn settle() void {
    for (0..500) |_| {
        if (alive.load(.acquire) == 0) return;
        sys.sleepNs(ms);
    }
}

/// One search. The window and the thread both hold it, and whoever lets go last frees it.
pub const Search = struct {
    /// Not the window's: a thread may end after it.
    const gpa = std.heap.smp_allocator;

    arena: std.heap.ArenaAllocator,
    types: *const Types,
    path: [:0]const u8,
    what: What,
    /// An eventfd: something was found, or the search is over.
    wake: linux.fd_t,
    refs: std.atomic.Value(u32) = .init(2),
    off: std.atomic.Value(bool) = .init(false),

    mutex: zui.os.Mutex = .{},
    items: std.ArrayList(list.Item) = .empty,
    done: bool = false,

    pub fn begin(types: *const Types, path: []const u8, what: What, wake: linux.fd_t) !*Search {
        const s = try gpa.create(Search);
        errdefer gpa.destroy(s);
        s.* = .{ .arena = .init(gpa), .types = types, .path = undefined, .what = what, .wake = wake };
        errdefer s.arena.deinit();
        s.path = try s.arena.allocator().dupeSentinel(u8, path, 0);
        s.what.text = try s.arena.allocator().dupe(u8, what.text);
        _ = alive.fetchAdd(1, .monotonic);
        errdefer _ = alive.fetchSub(1, .release);
        const t = try std.Thread.spawn(.{ .stack_size = 8 << 20 }, run, .{s});
        t.detach();
        return s;
    }
    /// The window no longer wants it.
    pub fn end(s: *Search) void {
        s.off.store(true, .monotonic);
        s.release();
    }
    fn release(s: *Search) void {
        if (s.refs.fetchSub(1, .acq_rel) > 1) return;
        s.items.deinit(gpa);
        s.arena.deinit();
        gpa.destroy(s);
    }

    /// Adds what was found since `from` to `out`. Its words live as long as the search.
    pub fn take(s: *Search, to: std.mem.Allocator, from: usize, out: *std.ArrayList(list.Item)) !void {
        s.mutex.lock();
        defer s.mutex.unlock();
        try out.appendSlice(to, s.items.items[@min(from, s.items.items.len)..]);
    }
    pub fn over(s: *Search) bool {
        s.mutex.lock();
        defer s.mutex.unlock();
        return s.done;
    }

    /// What we ourselves moved is still found, where it is now. True if it was here.
    pub fn moved(s: *Search, from: []const u8, to: []const u8) bool {
        s.mutex.lock();
        defer s.mutex.unlock();
        const a = s.arena.allocator();
        var any = false;
        for (s.items.items) |*i| {
            const rest = std.mem.cutPrefix(u8, i.full.?, from) orelse continue;
            if (rest.len > 0 and rest[0] != '/') continue;
            const full = std.mem.concatWithSentinel(a, u8, &.{ to, rest }, 0) catch return any;
            i.* = (list.itemAt(a, s.types, full) catch return any) orelse continue;
            i.under = s.below(full);
            any = true;
        }
        return any;
    }
    /// The folder `full` is in, as seen from where the search began.
    fn below(s: *const Search, full: []const u8) []const u8 {
        const in = fs.parentPath(full) orelse return "";
        const rest = std.mem.cutPrefix(u8, in, s.path) orelse return in;
        return std.mem.trimStart(u8, rest, "/");
    }

    fn run(s: *Search) void {
        defer _ = alive.fetchSub(1, .release);
        defer s.release();
        for (0..wait_ns / (10 * ms)) |_| if (!s.off.load(.monotonic)) sys.sleepNs(10 * ms);
        if (!s.off.load(.monotonic)) s.walk() catch {};
        s.mutex.lock();
        s.done = true;
        s.mutex.unlock();
        if (!s.off.load(.monotonic)) sys.wake(s.wake);
    }

    fn walk(s: *Search) !void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const wanted: list.Wanted = .init(s.what.text);
        // Folder by folder, the nearest first.
        var folders: std.ArrayList([:0]const u8) = .empty;
        try folders.append(a, s.path);
        var device: ?u64 = null;
        var next: usize = 0;
        var told: u64 = 0;
        var found: usize = 0;
        var seen: usize = 0;
        while (next < folders.items.len) : (next += 1) {
            const path = folders.items[next];
            const fd = fs.openDir(linux.AT.FDCWD, path, false) catch continue;
            defer fs.close(fd);
            // Another disk is looked through as well, but neither the kernel's own files nor another computer.
            const dev = (fs.infoAt(fd, "", linux.AT.EMPTY_PATH) catch continue).dev;
            if (device == null) device = dev;
            if (dev != device.? and (madeUp(path) or away.far(path))) continue;
            var names: fs.Names = .{ .fd = fd };
            while (names.next() catch null) |e| {
                seen += 1;
                if (seen % 256 == 0 and s.off.load(.monotonic)) return;
                if (e.name[0] == '.' and !s.what.hidden) continue;
                const full = try fs.joinPath(a, path, e.name);
                const folder = e.type == linux.DT.DIR or e.type == linux.DT.UNKNOWN and if (fs.info(fd, e.name)) |i| i.isDir() else |_| false;
                if (folder) try folders.append(a, full);
                // The window has those of the first folder already.
                if (next == 0 or !wanted.fits(e.name)) continue;
                const keep = s.arena.allocator();
                s.mutex.lock();
                defer s.mutex.unlock();
                var i = try list.itemAt(keep, s.types, full) orelse continue;
                if (!s.what.kind.has(&i)) continue;
                i.under = s.below(i.full.?);
                try s.items.append(gpa, i);
                found += 1;
                if (found == most) return;
            }
            const now = sys.monoNs();
            if (found > 0 and now - told > tell_ns) {
                told = now;
                if (s.off.load(.monotonic)) return;
                sys.wake(s.wake);
            }
        }
    }
};

/// The folders the kernel makes up: millions of names, and none of them a file of anybody's.
fn madeUp(path: []const u8) bool {
    for ([_][]const u8{ "/proc", "/sys", "/dev", "/run" }) |p| if (fs.isIn(path, p)) return !fs.isIn(path, "/run/media");
    return false;
}

const testing = std.testing;
const data_tests = @import("data_tests.zig");

fn finish(s: *Search) !void {
    for (0..5000) |_| {
        if (s.over()) return;
        sys.sleepNs(ms);
    }
    return error.TooSlow;
}

test "seek: finds names below a folder, the nearest first, and says where" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    for ([_][]const u8{ "a/b/c/deep.iso", "mint/linux.iso", "here.iso", "mint/visor.txt", ".cache/x.iso", "mint/.hidden.iso", "iso/readme", "song.ISO/x" }) |f| _ = try home.file(f, "12345", 1);
    try linkTo(&home, "loop", "..");
    var types: Types = .load(testing.allocator, &.{"/usr/share"});
    defer types.deinit();
    defer settle();
    const wake = try sys.eventFd();
    defer fs.close(wake);
    const path = std.mem.trimEnd(u8, try home.at(""), "/");
    const Case = struct { What, []const u8 };
    for ([_]Case{
        .{ .{ .text = ".iso" }, "mint:linux.iso|a/b/c:deep.iso|" },
        .{ .{ .text = "read" }, "iso:readme|" },
        .{ .{ .text = ".iso", .hidden = true }, "mint:linux.iso|mint:.hidden.iso|.cache:x.iso|a/b/c:deep.iso|" },
        .{ .{ .text = "", .kind = .documents }, "mint:visor.txt|" },
        .{ .{ .text = "nothing like it" }, "" },
    }) |c| {
        const s = try Search.begin(&types, path, c[0], wake);
        defer s.end();
        try finish(s);
        var got: std.ArrayList(list.Item) = .empty;
        defer got.deinit(testing.allocator);
        try s.take(testing.allocator, 0, &got);
        // Folders of one depth come as the disk has them.
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var it = std.mem.tokenizeScalar(u8, c[1], '|');
        var n: usize = 0;
        while (it.next()) |want| : (n += 1) {
            for (got.items) |i| {
                if (std.mem.eql(u8, want, try arena.allocator().print("{s}:{s}", .{ i.under, i.shown }))) break;
            } else {
                std.debug.print("no {s}\n", .{want});
                return error.Missing;
            }
        }
        try testing.expectEqual(n, got.items.len);
        if (std.mem.eql(u8, c[0].text, ".iso") and !c[0].hidden) try testing.expectEqualStrings("mint", got.items[0].under);
    }
}

test "seek: one that is no longer wanted stops, and what moved is found where it is" {
    var home: data_tests.Home = try .init();
    defer home.deinit();
    _ = try home.file("in/one.txt", "1", 1);
    _ = try home.file("in/sub/two.txt", "1", 1);
    _ = try home.file("other/three.txt", "1", 1);
    var types: Types = .load(testing.allocator, &.{});
    defer types.deinit();
    defer settle();
    const wake = try sys.eventFd();
    defer fs.close(wake);
    const path = std.mem.trimEnd(u8, try home.at(""), "/");
    for (0..20) |_| (try Search.begin(&types, path, .{ .text = "t" }, wake)).end();
    const s = try Search.begin(&types, path, .{ .text = "two" }, wake);
    defer s.end();
    try finish(s);
    const from = try home.at("in/sub");
    const to = try home.at("other/sub");
    try testing.expectEqual(0, linux.rename(from, to));
    try testing.expect(s.moved(from, to) and !s.moved(from, to));
    try testing.expectEqualStrings("other/sub", s.items.items[0].under);
}

fn linkTo(home: *data_tests.Home, name: []const u8, to: [*:0]const u8) !void {
    _ = try fs.ok(linux.symlinkat(to, linux.AT.FDCWD, try home.at(name)));
}
