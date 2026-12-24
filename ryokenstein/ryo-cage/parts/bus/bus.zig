//! A part's place on the session bus, where anybody may send anything, as fast as they like: `Link` connects, again
//! too, and reads what came a little at a time; `Crowd` counts who sends too much.

const std = @import("std");
const zui = @import("zui");
const dbus = zui.dbus;
const wire = dbus.wire;
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

const second = std.time.ns_per_s;

pub const Link = struct {
    gpa: Allocator,
    env: sys.Environ,
    /// `in` is the largest message that is read. It is only address space until something so large comes, and
    /// given back after.
    sizes: dbus.conn.Sizes,
    conn: dbus.Conn = undefined,
    works: bool = false,
    /// More waits than one turn took.
    more: bool = false,
    /// Without a bus: when to look for one again, and how often that was.
    again: ?u64 = 0,
    tries: u6 = 0,
    in: []align(std.heap.page_size_min) u8 = &.{},
    out: []u8 = &.{},
    scratch: []u8 = &.{},

    /// More than this of `in` is given back.
    const kept = 128 << 10;

    pub fn deinit(l: *Link) void {
        if (l.works) l.conn.close();
        l.empty();
    }
    fn empty(l: *Link) void {
        if (l.in.len > 0) _ = linux.munmap(l.in.ptr, l.in.len);
        l.gpa.free(l.out);
        l.gpa.free(l.scratch);
        l.in = &.{};
        l.out = &.{};
        l.scratch = &.{};
    }

    /// Memory for a connection, and the connection itself over it. For tests, which bring a bus of their own.
    pub fn prepare(l: *Link) (sys.Error || Allocator.Error)!void {
        if (l.in.len == 0) {
            const got = linux.mmap(null, l.sizes.in, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true }, -1, 0);
            _ = try sys.check(got);
            l.in = @as([*]align(std.heap.page_size_min) u8, @ptrFromInt(got))[0..l.sizes.in];
            l.out = try l.gpa.alloc(u8, l.sizes.out);
            l.scratch = try l.gpa.alloc(u8, l.sizes.scratch);
        }
        l.conn = .init(.{ .in = l.in, .out = l.out, .scratch = l.scratch });
    }

    /// Looks for the bus if it is time to. True: it was just found, and names can be asked for. Such calls wait in
    /// the buffer until the bus lets us in.
    pub fn found(l: *Link, now: u64) bool {
        if (l.works or now < l.again orelse return false) return false;
        l.again = null;
        const good = if (l.prepare()) |_| (if (l.conn.connectSession(l.env)) |_| true else |_| false) else |_| false;
        if (!good) {
            l.later(now);
            l.empty();
        }
        l.works = good;
        return good;
    }
    /// The bus let us in: should it break, it is looked for at once, as if it was the first time.
    pub fn welcomed(l: *Link) void {
        l.tries = 0;
    }
    /// It is gone. A few more looks, each later than the one before; then there is none.
    pub fn lost(l: *Link, now: u64) void {
        if (l.works) l.conn.close();
        l.works = false;
        l.more = false;
        l.empty();
        l.later(now);
    }
    fn later(l: *Link, now: u64) void {
        l.again = if (l.tries < 8) now + (@as(u64, 1) << @intCast(l.tries)) * second else null;
        l.tries +|= 1;
    }

    /// The next message, until this time or until there is none. It is valid until the next call.
    pub fn next(l: *Link, until: u64) dbus.conn.Error!?wire.Message {
        const c = &l.conn;
        const peak = c.in_end;
        l.more = false;
        if (sys.monoNs() >= until) {
            l.more = c.in_end > c.in_start;
            return null;
        }
        if (try c.next()) |m| return m;
        // After something large its memory goes back at once.
        if (peak > kept and c.in_end - c.in_start < kept) {
            const rest = c.in_end - c.in_start;
            std.mem.copyForwards(u8, l.in[0..rest], l.in[c.in_start..c.in_end]);
            c.in_start = 0;
            c.in_end = rest;
            _ = linux.madvise(l.in.ptr + kept, l.in.len - kept, linux.MADV.DONTNEED);
        }
        return null;
    }

    /// Sends what waits, sleeps until the bus or `also` has something, or until this time, and takes in what
    /// came from the bus. An error: the bus is gone.
    pub fn wait(l: *Link, also: sys.fd_t, until: ?u64) dbus.conn.Error!void {
        if (l.works) try l.conn.flush();
        var fds = [_]linux.pollfd{
            .{ .fd = also, .events = linux.POLL.IN, .revents = 0 },
            if (l.works) l.conn.pollfd() else .{ .fd = -1, .events = 0, .revents = 0 },
        };
        var at = until;
        if (l.again) |a| at = @min(a, at orelse a);
        const left: ?u64 = if (l.more) 0 else if (at) |a| a -| sys.monoNs() else null;
        sys.poll(&fds, left) catch return;
        if (l.works) try l.conn.pump(fds[1].revents);
    }
};

/// Who sends, and how much more they may send now. `Known`: what is remembered about each.
pub fn Crowd(comptime Known: type) type {
    return struct {
        const Self = @This();

        ones: [48]One = @splat(.{}),
        all: Room = .{},
        /// For those who have hardly said anything, when the others leave no room.
        firsts: Room = .{},

        pub const One = struct {
            unique: Unique = .{},
            room: Room = .{},
            calls: u8 = 0,
            known: Known = .{},
        };

        /// So many at once, and so many a second after that: from one sender, and from all together.
        const each: Room.Size = .{ .burst = 40, .steady = 8 };
        const together: Room.Size = .{ .burst = 120, .steady = 24 };
        const newly: Room.Size = .{ .burst = 40, .steady = 8 };
        const few = 4;

        pub fn find(s: *Self, unique: []const u8) ?*One {
            for (&s.ones) |*q| if (q.unique.len > 0 and std.mem.eql(u8, q.unique.slice(), unique)) return q;
            return null;
        }
        /// Whether one more is all right now.
        pub fn may(s: *Self, unique: []const u8, now: u64) bool {
            const q = s.find(unique) orelse new: {
                var oldest = &s.ones[0];
                for (&s.ones) |*q| if (q.room.at < oldest.room.at) {
                    oldest = q;
                };
                oldest.* = .{ .unique = .of(unique) };
                break :new oldest;
            };
            const mine = q.room.fill(each, now);
            if (mine < 1) return false;
            var from = &s.all;
            if (s.all.fill(together, now) < 1) {
                if (q.calls >= few or s.firsts.fill(newly, now) < 1) return false;
                from = &s.firsts;
            }
            q.calls +|= 1;
            q.room.left -= 1;
            from.left -= 1;
            return true;
        }
        /// Somebody left the bus.
        pub fn left(s: *Self, unique: []const u8) void {
            if (s.find(unique)) |q| q.* = .{};
        }
    };
}

/// A name on the bus is never longer.
const Unique = struct {
    buf: [255]u8 = undefined,
    len: u8 = 0,

    fn of(name: []const u8) Unique {
        var u: Unique = .{ .len = @intCast(@min(name.len, 255)) };
        @memcpy(u.buf[0..u.len], name[0..u.len]);
        return u;
    }
    pub fn slice(u: *const Unique) []const u8 {
        return u.buf[0..u.len];
    }
};

const Room = struct {
    left: f32 = 0,
    /// 0: never.
    at: u64 = 0,

    const Size = struct { burst: f32, steady: f32 };

    fn fill(r: *Room, size: Size, now: u64) f32 {
        const passed = @as(f32, @floatFromInt(now -| r.at)) / second;
        r.left = if (r.at == 0) size.burst else @min(size.burst, r.left + passed * size.steady);
        r.at = @max(1, now);
        return r.left;
    }
};

test {
    _ = @import("tests.zig");
}
