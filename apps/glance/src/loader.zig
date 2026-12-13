//! Decodes pictures on a thread of its own, so the window never waits: the one asked for first,
//! then one more ahead of time.

const std = @import("std");
const zui = @import("zui");
const decode = @import("decode.zig");
const Pyramid = @import("paint.zig").Pyramid;

const sync = zui.os.sync;

/// Bigger ones are decoded only when they are wanted: 64 MB is enough to keep just in case.
const ahead_pixels = 13_000_000;

/// A decoded picture with its smaller copies.
pub const Loaded = struct {
    picture: decode.Picture,
    pyramid: Pyramid,

    pub fn open(path: [:0]const u8, limit: u64) decode.Error!Loaded {
        var picture = try decode.open(path, limit);
        errdefer picture.deinit();
        return .{ .picture = picture, .pyramid = try .init(picture.frames[0].pixels, picture.width, picture.height, picture.solid) };
    }

    pub fn deinit(l: *Loaded) void {
        l.pyramid.deinit();
        l.picture.deinit();
    }

    pub fn turn(l: *Loaded) decode.Error!void {
        try l.picture.turn();
        const next: Pyramid = try .init(l.picture.frames[0].pixels, l.picture.width, l.picture.height, l.picture.solid);
        l.pyramid.deinit();
        l.pyramid = next;
    }

    pub fn size(l: *const Loaded) [2]f64 {
        return .{ @floatFromInt(l.picture.width), @floatFromInt(l.picture.height) };
    }
};

pub const Result = struct { index: usize, loaded: decode.Error!Loaded };

pub const Loader = struct {
    paths: []const [:0]const u8,
    mutex: sync.Mutex = .{},
    work: sync.Bell,
    /// Rings when there is something to `take`.
    done: sync.Bell,
    want: ?usize = null,
    ahead: ?usize = null,
    busy: ?usize = null,
    results: [4]Result = undefined,
    count: usize = 0,
    running: bool = false,

    pub fn init(paths: []const [:0]const u8) !Loader {
        return .{ .paths = paths, .work = try .open(), .done = try .open() };
    }

    /// Asks for `want` now and `ahead` after it, instead of whatever was asked before.
    pub fn ask(l: *Loader, want: ?usize, ahead: ?usize) !void {
        {
            l.mutex.lock();
            defer l.mutex.unlock();
            l.want = if (want != null and l.onItsWay(want.?)) null else want;
            l.ahead = if (ahead != null and l.onItsWay(ahead.?)) null else ahead;
        }
        if (!l.running) {
            const t = try std.Thread.spawn(.{ .stack_size = 1 << 20 }, run, .{l});
            t.detach();
            l.running = true;
        }
        l.work.ring();
    }

    fn onItsWay(l: *const Loader, index: usize) bool {
        if (l.busy == index) return true;
        for (l.results[0..l.count]) |r| if (r.index == index) return true;
        return false;
    }

    pub fn take(l: *Loader) ?Result {
        l.mutex.lock();
        defer l.mutex.unlock();
        if (l.count == 0) return null;
        const first = l.results[0];
        l.count -= 1;
        for (0..l.count) |i| l.results[i] = l.results[i + 1];
        // The thread may be waiting for room.
        l.work.ring();
        return first;
    }

    fn next(l: *Loader) ?struct { usize, u64 } {
        l.mutex.lock();
        defer l.mutex.unlock();
        if (l.count == l.results.len) return null;
        const index = l.want orelse l.ahead orelse return null;
        const limit: u64 = if (l.want != null) decode.max_pixels else ahead_pixels;
        if (l.want != null) l.want = null else l.ahead = null;
        // One that may turn out too big isn't on its way yet.
        l.busy = if (limit == ahead_pixels) null else index;
        return .{ index, limit };
    }

    fn run(l: *Loader) void {
        while (true) {
            const index, const limit = l.next() orelse {
                l.work.wait() catch return;
                continue;
            };
            const loaded = Loaded.open(l.paths[index], limit);
            if (limit == ahead_pixels) if (loaded) |_| {} else |_| continue;
            l.mutex.lock();
            l.results[l.count] = .{ .index = index, .loaded = loaded };
            l.count += 1;
            l.busy = null;
            l.mutex.unlock();
            l.done.ring();
        }
    }
};
