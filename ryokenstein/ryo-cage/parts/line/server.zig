//! The part's side: whoever connects is a guest, is told how things are, and may ask for something.
//!
//! How things are is said in whole, not what changed: a guest that is slow hears the newest once it has read the
//! last, and never what was in between. `owe` says that there is news, `owed` who is to be told now.
//!
//! Every part answers `ping` with `pong`, so that `ryo-ask` can tell whether it lives and how fast it is.

const std = @import("std");
const zui = @import("zui");
const words = @import("words.zig");
const place = @import("place.zig");
const Wire = @import("wire.zig").Wire;
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

pub const Ping = union(enum) { ping: struct { n: u64 = 0 } };
pub const Pong = union(enum) { pong: struct { n: u64, part: []const u8, pid: u32 } };

/// More guests than there are programs that would ask.
const most_guests = 32;
/// Reads so often, then whoever serves does something else too.
const most_at_once = 64;

/// `Asked`: what a guest may say. `Mine`: what the part keeps about each guest.
pub fn Server(comptime Asked: type, comptime Mine: type) type {
    return struct {
        const Self = @This();

        gpa: Allocator,
        name: []const u8,
        listener: sys.fd_t,
        /// Readable when there is something to do.
        fd: sys.fd_t,
        guests: std.ArrayList(*Guest) = .empty,
        /// Whose lines are being read.
        now: ?*Guest = null,
        /// One that is gone, until the next look.
        left: ?*Guest = null,
        round: usize = 0,
        /// Lines nobody understood, since the start.
        refused: u64 = 0,

        pub const Guest = struct {
            wire: Wire,
            /// It doesn't know the newest yet.
            owed: bool = true,
            waits: bool = false,
            mine: Mine = .{},

            pub fn say(g: *Guest, message: anytype) void {
                g.wire.say(message);
            }
        };
        pub const Event = union(enum) {
            came: *Guest,
            asked: struct { from: *Guest, what: Asked },
            /// It is still there until the next `next`.
            went: *Guest,
        };

        pub fn init(gpa: Allocator, env: sys.Environ, name: []const u8) place.Error!Self {
            return with(gpa, name, try place.listen(env, name));
        }
        /// `listener` belongs to it from now on.
        pub fn with(gpa: Allocator, name: []const u8, listener: sys.fd_t) sys.Error!Self {
            errdefer sys.close(listener);
            const fd: sys.fd_t = @intCast(try sys.check(linux.epoll_create1(linux.EPOLL.CLOEXEC)));
            errdefer sys.close(fd);
            var event: linux.epoll_event = .{ .events = linux.EPOLL.IN, .data = .{ .ptr = 0 } };
            _ = try sys.check(linux.epoll_ctl(fd, linux.EPOLL.CTL_ADD, listener, &event));
            return .{ .gpa = gpa, .name = name, .listener = listener, .fd = fd };
        }
        pub fn deinit(s: *Self) void {
            s.bury();
            for (s.guests.items) |g| s.free(g);
            s.guests.deinit(s.gpa);
            sys.close(s.fd);
            sys.close(s.listener);
        }
        fn free(s: *Self, g: *Guest) void {
            g.wire.deinit();
            s.gpa.destroy(g);
        }
        fn bury(s: *Self) void {
            if (s.left) |g| s.free(g);
            s.left = null;
        }

        /// What happened, until there is nothing more. What was asked is valid until the next call.
        pub fn next(s: *Self) ?Event {
            s.bury();
            while (true) {
                if (s.now) |g| {
                    if (g.wire.next()) |line| {
                        if (s.pinged(g, line)) continue;
                        const what = words.read(Asked, line) catch {
                            s.refused += 1;
                            continue;
                        };
                        return .{ .asked = .{ .from = g, .what = what } };
                    }
                    s.now = null;
                    if (g.wire.closed) return s.gone(g);
                }
                var event: [1]linux.epoll_event = undefined;
                if (s.round == most_at_once or (sys.check(linux.epoll_wait(s.fd, &event, 1, 0)) catch 0) == 0) {
                    s.round = 0;
                    return null;
                }
                s.round += 1;
                if (event[0].data.ptr == 0) {
                    if (s.accept()) |g| return .{ .came = g };
                    continue;
                }
                const g: *Guest = @ptrFromInt(event[0].data.ptr);
                if (event[0].events & linux.EPOLL.OUT != 0) s.send(g);
                _ = g.wire.fill();
                s.now = g;
            }
        }

        fn pinged(s: *Self, g: *Guest, line: []u8) bool {
            if (!std.mem.startsWith(u8, line, "ping")) return false;
            const p = words.read(Ping, line) catch return false;
            g.say(Pong{ .pong = .{ .n = p.ping.n, .part = s.name, .pid = @intCast(linux.getpid()) } });
            return true;
        }
        fn accept(s: *Self) ?*Guest {
            const fd: sys.fd_t = @intCast(sys.check(linux.accept4(s.listener, null, null, linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK)) catch return null);
            if (s.guests.items.len == most_guests) {
                sys.close(fd);
                return null;
            }
            const g = s.gpa.create(Guest) catch {
                sys.close(fd);
                return null;
            };
            g.* = .{ .wire = .init(s.gpa, fd) };
            var event: linux.epoll_event = .{ .events = linux.EPOLL.IN, .data = .{ .ptr = @intFromPtr(g) } };
            _ = sys.check(linux.epoll_ctl(s.fd, linux.EPOLL.CTL_ADD, fd, &event)) catch {
                s.free(g);
                return null;
            };
            s.guests.append(s.gpa, g) catch {
                s.free(g);
                return null;
            };
            return g;
        }
        fn gone(s: *Self, g: *Guest) Event {
            _ = s.guests.swapRemove(std.mem.findScalar(*Guest, s.guests.items, g).?);
            _ = linux.epoll_ctl(s.fd, linux.EPOLL.CTL_DEL, g.wire.fd, null);
            s.left = g;
            return .{ .went = g };
        }

        /// There is news for every guest.
        pub fn owe(s: *Self) void {
            for (s.guests.items) |g| g.owed = true;
        }
        /// Who is to be told how things are: it has read all that was said before.
        pub fn owed(s: *Self) ?*Guest {
            for (s.guests.items) |g| if (g.owed and !g.wire.closed and g.wire.idle()) {
                g.owed = false;
                return g;
            };
            return null;
        }
        /// All that was said goes out. Before every wait.
        pub fn flush(s: *Self) void {
            for (s.guests.items) |g| if (!g.wire.idle()) s.send(g);
        }
        fn send(s: *Self, g: *Guest) void {
            g.wire.flush();
            const waits = !g.wire.closed and !g.wire.idle();
            if (waits == g.waits) return;
            g.waits = waits;
            var event: linux.epoll_event = .{ .events = @as(u32, linux.EPOLL.IN) | if (waits) @as(u32, linux.EPOLL.OUT) else 0, .data = .{ .ptr = @intFromPtr(g) } };
            _ = linux.epoll_ctl(s.fd, linux.EPOLL.CTL_MOD, g.wire.fd, &event);
        }

        /// For a part with nothing else to wait for: until something happens, or this time.
        pub fn wait(s: *Self, until: ?u64) void {
            s.flush();
            var fds = [_]linux.pollfd{.{ .fd = s.fd, .events = linux.POLL.IN, .revents = 0 }};
            sys.poll(&fds, if (until) |u| u -| sys.monoNs() else null) catch {};
        }
    };
}
