//! Reads a folder that may take its time, a phone's, one of another computer or one in an archive, on a thread of its own: the window goes
//! on meanwhile, and shows the folder once it is here.

const std = @import("std");
const zui = @import("zui");
const archive = @import("archive.zig");
const details = @import("details.zig");
const fs = @import("shared").fs;
const list = @import("list.zig");
const Space = @import("extras.zig").Space;
const Types = @import("types.zig").Types;

const linux = std.os.linux;
const sys = zui.os.sys;

/// How a folder comes to be shown.
pub const How = enum {
    new,
    /// As `new`, but one doesn't go back to where one was.
    history,
    back,
    forward,
    /// It is shown already, and is read again.
    same,
};

/// One reading. The window and the thread both hold it, and whoever lets go last frees it.
pub const Fetch = struct {
    /// Not the window's: a thread may end after it.
    const gpa = std.heap.smp_allocator;

    path: [:0]const u8,
    how: How,
    since: u64,
    /// The name that is picked once it is here.
    pick: []const u8 = "",
    /// An eventfd: it is done.
    wake: linux.fd_t,
    refs: std.atomic.Value(u32) = .init(2),
    done: std.atomic.Value(bool) = .init(false),
    listing: ?list.Listing = null,
    /// Where the folder has gone: the nearest one above that is still there.
    above: ?[]const u8 = null,
    /// It was asked for once more meanwhile: what is read now may be from before.
    stale: bool = false,
    space: ?Space = null,
    /// The folder is in an archive, whose file is so much of `path`; and what is in that, once it is read.
    file: usize = 0,
    sort: archive.Sort = .no,
    index: ?*archive.Index = null,
    stop: std.atomic.Value(bool) = .init(false),

    pub fn begin(path: []const u8, how: How, spot: ?archive.Spot, sort: archive.Sort, now: u64, wake: linux.fd_t) !*Fetch {
        const f = try gpa.create(Fetch);
        errdefer gpa.destroy(f);
        f.* = .{ .path = try gpa.dupeSentinel(u8, path, 0), .how = how, .since = now, .wake = wake, .file = if (spot) |s| s.file.len else 0, .sort = sort };
        errdefer gpa.free(f.path);
        const t = try std.Thread.spawn(.{ .stack_size = 8 << 20 }, run, .{f});
        t.detach();
        return f;
    }
    /// The window no longer needs it.
    pub fn end(f: *Fetch) void {
        gpa.free(f.pick);
        f.pick = "";
        f.stop.store(true, .monotonic);
        f.release();
    }
    fn release(f: *Fetch) void {
        if (f.refs.fetchSub(1, .acq_rel) > 1) return;
        if (f.listing) |*l| l.deinit();
        if (f.index) |x| x.release();
        gpa.free(f.path);
        gpa.destroy(f);
    }
    pub fn setPick(f: *Fetch, name: []const u8) void {
        gpa.free(f.pick);
        f.pick = gpa.dupe(u8, name) catch "";
    }

    fn run(f: *Fetch) void {
        defer f.release();
        // What kinds the files are the window finds out: what it knows of them may be gone before this thread is.
        const nothing: Types = .{ .arena = .init(gpa) };
        if (f.sort != .no) f.unpack(&nothing) else {
            f.listing = list.read(gpa, f.path, &nothing, undefined) catch null;
            if (f.listing) |*l| if (l.err) |e| if (e == error.NotFound) {
                f.above = f.nearest();
            };
            f.space = details.spaceOf(f.path);
        }
        f.done.store(true, .release);
        // Nobody else is there to be woken once the window let go of it.
        if (f.refs.load(.acquire) == 2) sys.wake(f.wake);
    }

    fn unpack(f: *Fetch, types: *const Types) void {
        const file = f.path[0..f.file];
        if (archive.Index.load(file, f.sort, &f.stop)) |x| {
            f.index = x;
            f.listing = x.listing(gpa, types, std.mem.trimStart(u8, f.path[f.file..], "/")) catch null;
        } else |err| f.listing = .{ .arena = .init(gpa), .path = f.path, .err = err };
        const l = if (f.listing) |*l| l else return;
        // What was shown of it has gone: its top is still there, or the folder it lay in.
        if (l.err != null) f.above = if (f.index != null) file else f.nearest();
    }
    fn nearest(f: *const Fetch) ?[]const u8 {
        var at: []const u8 = f.path;
        while (fs.parentPath(at)) |up| {
            const z = std.posix.toPosixPath(up) catch return null;
            if (fs.infoAt(linux.AT.FDCWD, &z, 0)) |_| return up else |_| at = up;
        }
        return null;
    }

    /// The archive it is in; the caller has it then.
    pub fn takeIndex(f: *Fetch) ?*archive.Index {
        defer f.index = null;
        return f.index;
    }
    /// What was read, once it is done; the caller has it then.
    pub fn take(f: *Fetch, types: *const Types) list.Listing {
        var l = f.listing orelse list.Listing{ .arena = .init(gpa), .path = f.path, .err = error.OutOfMemory };
        if (f.listing == null) l.path = l.arena.allocator().dupe(u8, f.path) catch "";
        f.listing = null;
        // One that failed was given no words of its own.
        if (l.path.ptr == f.path.ptr) l.path = l.arena.allocator().dupe(u8, f.path) catch "";
        for (l.items) |*i| i.kind = types.of(i.name);
        return l;
    }
};
