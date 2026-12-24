//! "Is it finished yet?", between programs that draw with the graphics card.
//!
//! The card works on its own: an app hands over a picture that the card is still drawing. Two
//! things of the kernel tell when it is done. A *fence* is a file that becomes readable once a
//! piece of work is finished. A *timeline* is a counter that apps share with us: the app says "wait
//! until it reaches 7 before you use this picture, and set it to 8 when you no longer need it".
//! NVIDIA's driver knows no other way.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const drm = @import("drm.zig");

pub const request = struct {
    pub const create = linux.IOCTL.IOWR('d', 0xbf, Create);
    pub const destroy = linux.IOCTL.IOWR('d', 0xc0, Create);
    pub const export_fd = linux.IOCTL.IOWR('d', 0xc1, Handle);
    pub const import_fd = linux.IOCTL.IOWR('d', 0xc2, Handle);
    pub const transfer = linux.IOCTL.IOWR('d', 0xcc, Transfer);
    pub const signal = linux.IOCTL.IOWR('d', 0xcd, Points);
    pub const event_fd = linux.IOCTL.IOWR('d', 0xcf, EventFd);
    pub const file_info = linux.IOCTL.IOWR('>', 4, FileInfo);
};

pub const Create = extern struct { handle: u32 = 0, flags: u32 = 0 };
pub const Handle = extern struct { handle: u32 = 0, flags: u32 = 0, fd: i32 = -1, pad: u32 = 0, point: u64 = 0 };
pub const Transfer = extern struct { from: u32, to: u32, from_point: u64 = 0, to_point: u64 = 0, flags: u32 = 0, pad: u32 = 0 };
pub const Points = extern struct { handles: u64, points: u64, count: u32 = 1, flags: u32 = 0 };
pub const EventFd = extern struct { handle: u32, flags: u32 = 0, point: u64, fd: i32, pad: u32 = 0 };
pub const FileInfo = extern struct { name: [32]u8 = @splat(0), status: i32 = 0, flags: u32 = 0, count: u32 = 0, pad: u32 = 0, fences: u64 = 0 };
pub const FenceInfo = extern struct { name: [32]u8 = @splat(0), driver: [32]u8 = @splat(0), status: i32 = 0, flags: u32 = 0, at: u64 = 0 };
/// In `Handle.flags`: the file is a fence, not a timeline.
pub const fence_file = 1;

/// Whether a fence is finished, or a shared picture is drawn. A broken one counts as finished:
/// waiting for it would never end.
pub fn done(fd: sys.fd_t) bool {
    var fds = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    sys.poll(&fds, 0) catch return true;
    return fds[0].revents != 0;
}

/// Waits for a fence, at most so many nanoseconds.
pub fn wait(fd: sys.fd_t, most: u64) void {
    var fds = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    const until = sys.monoNs() + most;
    while (fds[0].revents == 0) {
        const now = sys.monoNs();
        if (now >= until) return;
        sys.poll(&fds, until - now) catch return;
    }
}

/// When a fence was finished, in nanoseconds of the monotonic clock. Null: it isn't, or nobody
/// knows.
pub fn doneAt(fd: sys.fd_t) ?u64 {
    var fences: [4]FenceInfo = @splat(.{});
    var info: FileInfo = .{ .count = fences.len, .fences = @intFromPtr(&fences) };
    drm.call(fd, request.file_info, &info) catch return null;
    if (info.status != 1) return null;
    var at: u64 = 0;
    for (fences[0..@min(info.count, fences.len)]) |f| at = @max(at, f.at);
    return if (at == 0) null else at;
}

pub fn dup(fd: sys.fd_t) ?sys.fd_t {
    const dupfd_cloexec = 1030;
    return @intCast(sys.check(linux.fcntl(fd, dupfd_cloexec, 0)) catch return null);
}

/// Whether the kernel and this card's driver can tell us when a timeline reaches a point.
pub fn works(card: sys.fd_t) bool {
    const t = Timeline.create(card) catch return false;
    defer t.drop(card);
    const fd = eventAt(card, t.handle, 1) catch return false;
    defer sys.close(fd);
    if (done(fd)) return false;
    raise(card, t.handle, 1);
    wait(fd, 100 * std.time.ns_per_ms);
    return done(fd);
}

/// A file that is readable once the timeline is at `point`.
fn eventAt(card: sys.fd_t, handle: u32, point: u64) !sys.fd_t {
    const fd = try sys.eventFd();
    errdefer sys.close(fd);
    var q: EventFd = .{ .handle = handle, .point = point, .fd = fd };
    try drm.call(card, request.event_fd, &q);
    return fd;
}

fn raise(card: sys.fd_t, handle: u32, point: u64) void {
    var h = handle;
    var at = point;
    var q: Points = .{ .handles = @intFromPtr(&h), .points = @intFromPtr(&at) };
    drm.call(card, request.signal, &q) catch {};
}

/// An app's counter.
pub const Timeline = struct {
    gpa: Allocator,
    card: sys.fd_t,
    handle: u32,
    refs: usize = 1,

    const Own = struct {
        handle: u32,

        fn drop(o: Own, card: sys.fd_t) void {
            var q: Create = .{ .handle = o.handle };
            drm.call(card, request.destroy, &q) catch {};
        }
    };

    fn create(card: sys.fd_t) !Own {
        var q: Create = .{};
        try drm.call(card, request.create, &q);
        return .{ .handle = q.handle };
    }

    /// Doesn't take the descriptor.
    pub fn import(gpa: Allocator, card: sys.fd_t, fd: sys.fd_t) !*Timeline {
        var q: Handle = .{ .fd = fd };
        try drm.call(card, request.import_fd, &q);
        const own: Own = .{ .handle = q.handle };
        errdefer own.drop(card);
        const t = try gpa.create(Timeline);
        t.* = .{ .gpa = gpa, .card = card, .handle = q.handle };
        return t;
    }

    pub fn unref(t: *Timeline) void {
        t.refs -= 1;
        if (t.refs > 0) return;
        (Own{ .handle = t.handle }).drop(t.card);
        t.gpa.destroy(t);
    }
};

/// A place on a timeline. It holds the timeline.
pub const Point = struct {
    timeline: *Timeline,
    at: u64,

    pub fn init(timeline: *Timeline, at: u64) Point {
        timeline.refs += 1;
        return .{ .timeline = timeline, .at = at };
    }

    pub fn deinit(p: Point) void {
        p.timeline.unref();
    }

    /// A file that is readable once the timeline got there. The caller closes it.
    pub fn event(p: Point) !sys.fd_t {
        return eventAt(p.timeline.card, p.timeline.handle, p.at);
    }

    /// We are here: at once, or as soon as `fence` is finished.
    pub fn reach(p: Point, fence: ?sys.fd_t) void {
        const t = p.timeline;
        if (fence) |fd| if (!done(fd)) {
            // Hang the fence itself into the timeline, so nobody has to wake up for it.
            if (Timeline.create(t.card)) |own| {
                defer own.drop(t.card);
                var q: Handle = .{ .handle = own.handle, .flags = fence_file, .fd = fd };
                if (drm.call(t.card, request.import_fd, &q)) {
                    var move: Transfer = .{ .from = own.handle, .to = t.handle, .to_point = p.at };
                    if (drm.call(t.card, request.transfer, &move)) return else |_| {}
                } else |_| {}
            } else |_| {}
            wait(fd, std.time.ns_per_s);
        };
        raise(t.card, t.handle, p.at);
    }
};
