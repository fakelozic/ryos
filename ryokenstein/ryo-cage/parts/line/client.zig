//! The side that asks: the shell, Settings, `ryo-ask`. It connects by itself, again too, and never waits: a part
//! that is slow, broken or not there costs its own news and nothing else.

const std = @import("std");
const zui = @import("zui");
const words = @import("words.zig");
const place = @import("place.zig");
const Wire = @import("wire.zig").Wire;
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

/// How long until it is tried again, in milliseconds. With ryo-parts there (start/) it works the first time, also
/// while the part itself is only starting.
const waits = [_]u64{ 50, 200, 1000, 5000, 30_000 };
/// Reads so often, then the rest of the program has its turn.
const most_at_once = 64;
/// A line that lasted so long was a good one, and when it breaks the part is called again soon.
const good = std.time.ns_per_s;

/// `Said`: what the part may say.
pub fn Client(comptime Said: type) type {
    return struct {
        const Self = @This();

        gpa: Allocator,
        env: sys.Environ,
        name: []const u8,
        /// Always the same one, whether there is a line or not, for the loop: readable when there is news.
        fd: sys.fd_t,
        wire: ?Wire = null,
        writing: bool = false,
        due: u64 = 0,
        /// When the line began.
        since: u64 = 0,
        fails: usize = 0,
        round: usize = 0,

        pub const Event = union(enum) {
            /// There is a line, and a new part at its end: what it should know is to be said now.
            began,
            said: Said,
            /// Nothing that was said counts any more.
            ended,
        };

        pub fn init(gpa: Allocator, env: sys.Environ, name: []const u8) sys.Error!Self {
            return .{ .gpa = gpa, .env = env, .name = name, .fd = @intCast(try sys.check(linux.epoll_create1(linux.EPOLL.CLOEXEC))) };
        }
        pub fn deinit(c: *Self) void {
            if (c.wire) |*w| w.deinit();
            sys.close(c.fd);
        }

        /// What happened, until there is nothing more. What was said is valid until the next call.
        pub fn next(c: *Self, now: u64) ?Event {
            if (c.wire == null) {
                if (now < c.due or !c.call(now)) return null;
                return .began;
            }
            const w = &c.wire.?;
            while (true) {
                if (w.next()) |line| {
                    // Said by a newer part, or not to us.
                    return .{ .said = words.read(Said, line) catch continue };
                }
                if (w.closed) {
                    c.drop(now);
                    return .ended;
                }
                if (c.round == most_at_once) break;
                c.round += 1;
                // What came is looked at first, and then whether there is more.
                if (!w.fill()) c.round = most_at_once;
            }
            c.round = 0;
            c.flush();
            return null;
        }
        /// When `next` is to be asked though nothing came.
        pub fn deadline(c: *const Self) ?u64 {
            return if (c.wire == null) c.due else null;
        }

        fn call(c: *Self, now: u64) bool {
            c.due = now + waits[@min(c.fails, waits.len - 1)] * std.time.ns_per_ms;
            c.fails += 1;
            const fd = place.call(c.env, c.name) catch return false;
            var event: linux.epoll_event = .{ .events = linux.EPOLL.IN, .data = .{ .fd = fd } };
            _ = sys.check(linux.epoll_ctl(c.fd, linux.EPOLL.CTL_ADD, fd, &event)) catch {
                sys.close(fd);
                return false;
            };
            c.wire = .init(c.gpa, fd);
            c.writing = false;
            c.since = now;
            return true;
        }
        fn drop(c: *Self, now: u64) void {
            const w = &c.wire.?;
            _ = linux.epoll_ctl(c.fd, linux.EPOLL.CTL_DEL, w.fd, null);
            w.deinit();
            c.wire = null;
            c.round = 0;
            if (now -| c.since >= good) {
                c.fails = 0;
                c.due = 0;
            }
            c.due = @max(c.due, now + waits[0] * std.time.ns_per_ms);
        }

        /// False: nobody hears it.
        pub fn ask(c: *Self, asked: anytype) bool {
            const w = &(c.wire orelse return false);
            const said = w.say(asked);
            c.flush();
            return said and !w.closed;
        }
        fn flush(c: *Self) void {
            const w = &c.wire.?;
            w.flush();
            const writing = !w.closed and !w.idle();
            if (writing == c.writing) return;
            c.writing = writing;
            var event: linux.epoll_event = .{ .events = @as(u32, linux.EPOLL.IN) | if (writing) @as(u32, linux.EPOLL.OUT) else 0, .data = .{ .fd = w.fd } };
            _ = linux.epoll_ctl(c.fd, linux.EPOLL.CTL_MOD, w.fd, &event);
        }
    };
}
