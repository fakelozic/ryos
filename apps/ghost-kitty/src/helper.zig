//! Reads what a program prints while the window still works out the piece before it: with a lot to read that
//! takes a fifth less time (measured 2026-12-27). It is a second thread, and there is only one for all tabs. It
//! comes when a program prints a lot, and goes when that is over (`stop`): at rest there is none.

const std = @import("std");
const zui = @import("zui");

const sys = zui.os.sys;
const linux = std.os.linux;
const Counter = zui.os.sync.Counter;

/// The most in one piece.
pub const most = 64 << 10;
/// While there is nothing to read it looks this often whether the window waits for what there is.
const look_ns = 50 * std.time.ns_per_us;

pub const Helper = struct {
    shared: ?*Shared = null,
    thread: std.Thread = undefined,
    /// The tab it reads for; 0: none.
    tab: u64 = 0,

    /// Reads for `tab` from now on, whose program is at `fd`. Without room for a thread nothing happens: the
    /// tab goes on by itself.
    pub fn start(h: *Helper, tab: u64, fd: sys.fd_t) void {
        const s = h.shared orelse new: {
            const s = std.heap.page_allocator.create(Shared) catch return;
            // Its two pieces stay as they are: not touched before they are needed.
            s.asked = .{};
            s.done = .{};
            s.waited = .init(false);
            s.quit = false;
            s.which = 0;
            h.thread = std.Thread.spawn(.{ .stack_size = 512 << 10 }, Shared.run, .{s}) catch return std.heap.page_allocator.destroy(s);
            h.shared = s;
            break :new s;
        };
        h.tab = tab;
        s.fd = fd;
        s.asked.add();
    }

    /// The next piece, which stays until the next call. An empty one: there is none now, and it no longer reads
    /// for the tab.
    pub fn next(h: *Helper) []const u8 {
        const s = h.shared.?;
        s.finish();
        const piece = s.pieces[s.which][0..s.len];
        if (piece.len == 0 or s.ended) {
            h.tab = 0;
        } else {
            s.which ^= 1;
            s.asked.add();
        }
        return piece;
    }

    /// Leaves `tab` alone, whose program is about to be closed.
    pub fn leave(h: *Helper, tab: u64) void {
        if (tab == 0 or h.tab != tab) return;
        h.shared.?.finish();
        h.tab = 0;
    }

    /// Ends the thread, unless it reads for a tab.
    pub fn stop(h: *Helper) void {
        const s = h.shared orelse return;
        if (h.tab != 0) return;
        s.quit = true;
        s.asked.add();
        h.thread.join();
        std.heap.page_allocator.destroy(s);
        h.shared = null;
    }
};

/// What both threads see. It is the helper's between `asked` and `done`, the window's otherwise.
const Shared = struct {
    pieces: [2][most]u8,
    /// Which of them is being filled, or was filled last.
    which: u1,
    len: usize,
    /// There is nothing more to come: the program is gone.
    ended: bool,
    fd: sys.fd_t,
    quit: bool,
    asked: Counter,
    done: Counter,
    /// The window waits: whatever there is will do.
    waited: std.atomic.Value(bool),

    fn finish(s: *Shared) void {
        s.waited.store(true, .release);
        s.done.waitFor(s.asked.get());
        s.waited.store(false, .release);
    }

    fn run(s: *Shared) void {
        var turn: u32 = 0;
        while (true) {
            turn +%= 1;
            s.asked.waitFor(turn);
            if (s.quit) return;
            s.fill();
            s.done.add();
        }
    }

    fn fill(s: *Shared) void {
        const piece = &s.pieces[s.which];
        s.len = 0;
        s.ended = false;
        while (s.len < piece.len) {
            const n = sys.read(s.fd, piece[s.len..]) catch |err| switch (err) {
                error.WouldBlock => {
                    if (s.waited.load(.acquire)) return;
                    var p = [_]linux.pollfd{.{ .fd = s.fd, .events = linux.POLL.IN, .revents = 0 }};
                    sys.poll(&p, look_ns) catch {};
                    continue;
                },
                else => 0,
            };
            if (n == 0) {
                s.ended = true;
                return;
            }
            s.len += n;
        }
    }
};

test "all of it arrives, in order" {
    var fds: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.pipe2(&fds, .{ .CLOEXEC = true }));
    defer sys.close(fds[0]);
    try sys.setNonblocking(fds[0], true);
    const total = 3_000_000;
    const Program = struct {
        fn run(fd: sys.fd_t) void {
            var random: std.Random.DefaultPrng = .init(7);
            var piece: [9000]u8 = undefined;
            var at: usize = 0;
            while (at < total) {
                const n = @min(random.random().uintLessThan(usize, piece.len) + 1, total - at);
                for (piece[0..n], at..) |*b, i| b.* = byte(i);
                sys.writeAll(fd, piece[0..n]) catch return;
                at += n;
                if (n % 50 == 0) sys.sleepNs(100_000);
            }
            sys.close(fd);
        }
        fn byte(i: usize) u8 {
            return @truncate(i *% 31 +% (i >> 8));
        }
    };
    const program = try std.Thread.spawn(.{ .stack_size = 512 << 10 }, Program.run, .{fds[1]});
    defer program.join();
    var h: Helper = .{};
    var at: usize = 0;
    while (at < total) {
        if (h.tab == 0) h.start(5, fds[0]);
        for (h.next()) |b| {
            try std.testing.expectEqual(Program.byte(at), b);
            at += 1;
        }
    }
    h.leave(5);
    h.stop();
    try std.testing.expect(h.shared == null);
}

test "a tab that is closed is left alone at once, and an ended helper can begin again" {
    var h: Helper = .{};
    h.leave(0);
    h.stop();
    for (0..3) |_| {
        var fds: [2]sys.fd_t = undefined;
        _ = try sys.check(linux.pipe2(&fds, .{ .CLOEXEC = true }));
        try sys.setNonblocking(fds[0], true);
        h.start(1, fds[0]);
        // It has work, so it stays.
        h.stop();
        try std.testing.expect(h.shared != null);
        h.leave(2);
        try std.testing.expectEqual(1, h.tab);
        h.leave(1);
        sys.close(fds[0]);
        sys.close(fds[1]);
        h.stop();
        try std.testing.expect(h.shared == null);
    }
}
