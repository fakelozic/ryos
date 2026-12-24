//! One end of a line: what came and isn't read yet, and what was said and hasn't gone out yet. It never waits.

const std = @import("std");
const zui = @import("zui");
const words = @import("words.zig");
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

/// No message is longer.
pub const most_line = 64 << 10;
/// Who lets so much lie unread is let go of.
pub const most_unread = 1 << 20;
/// Memory above this is given back once it is empty.
const kept = 16 << 10;
const piece = 4 << 10;

pub const Wire = struct {
    gpa: Allocator,
    fd: sys.fd_t,
    in: std.ArrayList(u8) = .empty,
    /// Where the next message begins, and as far as was already looked for its end.
    at: usize = 0,
    seen: usize = 0,
    out: std.Io.Writer.Allocating,
    sent: usize = 0,
    /// The other side is gone, or isn't one to talk to.
    closed: bool = false,

    /// `fd` never waits, and is closed with it.
    pub fn init(gpa: Allocator, fd: sys.fd_t) Wire {
        return .{ .gpa = gpa, .fd = fd, .out = .init(gpa) };
    }
    pub fn deinit(w: *Wire) void {
        sys.close(w.fd);
        w.in.deinit(w.gpa);
        w.out.deinit();
        w.* = undefined;
    }

    // ── hearing ──────────────────────────────────────────────────────────────────────────────

    /// Reads once. What was handed out by `next` isn't valid any more. True: there may be more.
    pub fn fill(w: *Wire) bool {
        if (w.closed) return false;
        w.settle();
        const room = w.in.addManyAsSlice(w.gpa, piece) catch {
            w.close();
            return false;
        };
        const got = while (true) break sys.check(linux.recvfrom(w.fd, room.ptr, room.len, linux.MSG.DONTWAIT, null, null)) catch |err| switch (err) {
            error.Interrupted => continue,
            error.WouldBlock => {
                w.in.shrinkRetainingCapacity(w.in.items.len - piece);
                return false;
            },
            else => 0,
        };
        w.in.shrinkRetainingCapacity(w.in.items.len - piece + got);
        // What it said before it went still counts.
        if (got == 0) w.closed = true;
        return got == piece;
    }
    /// What was read goes, and the rest moves to the front.
    fn settle(w: *Wire) void {
        if (w.at == 0) return;
        const left = w.in.items.len - w.at;
        std.mem.copyForwards(u8, w.in.items[0..left], w.in.items[w.at..]);
        w.in.shrinkRetainingCapacity(left);
        if (left == 0 and w.in.capacity > kept) w.in.clearAndFree(w.gpa);
        w.seen = 0;
        w.at = 0;
    }
    /// The next whole line, without its end. It may be written over, and is there until the next `fill`.
    pub fn next(w: *Wire) ?[]u8 {
        const all = w.in.items;
        const end = std.mem.findScalarPos(u8, all, w.seen, '\n') orelse {
            w.seen = all.len;
            if (all.len - w.at > most_line) w.close();
            return null;
        };
        defer {
            w.at = end + 1;
            w.seen = end + 1;
        }
        return all[w.at..end];
    }

    // ── saying ───────────────────────────────────────────────────────────────────────────────

    /// It goes out with `flush`. False: it doesn't, for nobody is there, or it is longer than anybody would hear.
    pub fn say(w: *Wire, message: anytype) bool {
        if (w.closed) return false;
        const before = w.out.writer.end;
        words.write(&w.out.writer, message) catch {
            w.close();
            return false;
        };
        if (w.out.writer.end - before > most_line) {
            w.out.writer.end = before;
            return false;
        }
        if (w.unread() > most_unread) w.close();
        return !w.closed;
    }
    /// As much was said and isn't out of our hands.
    pub fn unread(w: *const Wire) usize {
        return w.out.writer.end - w.sent;
    }
    /// All that was said is out of our hands.
    pub fn idle(w: *const Wire) bool {
        return w.unread() == 0;
    }
    /// Sends as much as the other side takes now.
    pub fn flush(w: *Wire) void {
        while (!w.closed and !w.idle()) {
            const rest = w.out.written()[w.sent..];
            w.sent += sys.check(linux.sendto(w.fd, rest.ptr, rest.len, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, null, 0)) catch |err| switch (err) {
                error.Interrupted => continue,
                error.WouldBlock => return w.tidy(),
                else => return w.close(),
            };
        }
        w.sent = 0;
        if (w.out.writer.buffer.len > kept) {
            w.out.deinit();
            w.out = .init(w.gpa);
        } else w.out.clearRetainingCapacity();
    }
    /// What went out goes, also when there is always a little more to say. Never more is moved than went out since the last time.
    fn tidy(w: *Wire) void {
        const left = w.unread();
        if (w.sent < kept or w.sent < left) return;
        const all = w.out.writer.buffer;
        @memcpy(all[0..left], all[w.sent..][0..left]);
        w.out.writer.end = left;
        w.sent = 0;
    }

    /// Both sides see it: whoever waits for this line wakes.
    pub fn close(w: *Wire) void {
        w.closed = true;
        _ = linux.shutdown(w.fd, linux.SHUT.RDWR);
    }
};

const Trial = union(enum) { word: struct { text: []const u8 }, end };

fn pair() ![2]Wire {
    const fds = try sys.socketPair();
    return .{ .init(std.testing.allocator, fds[0]), .init(std.testing.allocator, fds[1]) };
}

test "lines arrive whole, however they were cut on the way" {
    const t = std.testing;
    var ends = try pair();
    defer for (&ends) |*e| e.deinit();
    const from, const to = .{ &ends[0], &ends[1] };
    try t.expectEqual(null, to.next());
    _ = to.fill();
    try t.expect(!to.closed);
    // More than one piece, more than one at a time, and one in halves.
    const long: [piece + 100]u8 = @splat('x');
    for (0..3) |_| _ = from.say(Trial{ .word = .{ .text = &long } });
    _ = from.say(@as(Trial, .end));
    from.flush();
    try t.expect(from.idle());
    try sys.writeAll(from.fd, "wo");
    var whole: usize = 0;
    var ended = false;
    for (0..8) |_| {
        _ = to.fill();
        while (to.next()) |line| switch (try words.read(Trial, line)) {
            .word => |w| {
                try t.expectEqualStrings(&long, w.text);
                try t.expect(!ended);
                whole += 1;
            },
            .end => ended = true,
        };
    }
    try t.expect(whole == 3 and ended);
    try sys.writeAll(from.fd, "rd text=now\n");
    _ = to.fill();
    try t.expectEqualStrings("now", (try words.read(Trial, to.next().?)).word.text);
    try t.expectEqual(null, to.next());
    // The room for a large one isn't kept.
    const large: [3 * kept]u8 = @splat('y');
    _ = from.say(Trial{ .word = .{ .text = &large } });
    from.flush();
    while (to.fill()) try t.expectEqual(null, to.next());
    try t.expectEqualStrings(&large, (try words.read(Trial, to.next().?)).word.text);
    try t.expect(to.in.capacity > kept and to.next() == null);
    _ = to.fill();
    try t.expect(to.in.capacity <= kept);
}

test "one that doesn't read is let go of, and one that never ends its line too" {
    const t = std.testing;
    var ends = try pair();
    defer for (&ends) |*e| e.deinit();
    const long: [60 << 10]u8 = @splat('x');
    var said: usize = 0;
    while (!ends[0].closed) : (said += 1) {
        _ = ends[0].say(Trial{ .word = .{ .text = &long } });
        ends[0].flush();
        try t.expect(said < 60);
    }
    try t.expect(said >= most_unread / long.len);
    var more = try pair();
    defer for (&more) |*e| e.deinit();
    var sent: usize = 0;
    while (!more[1].closed) {
        try t.expect(sent < most_line + 2 * long.len);
        sent += sys.write(more[0].fd, long[0..piece]) catch 0;
        _ = more[1].fill();
        try t.expectEqual(null, more[1].next());
    }
    try t.expect(sent > most_line);
    // The first one sees that nobody listens.
    _ = more[0].say(@as(Trial, .end));
    more[0].flush();
    try t.expect(more[0].closed);
}

test "what was said last is heard, though its speaker is gone" {
    const t = std.testing;
    const fds = try sys.socketPair();
    var from: Wire = .init(t.allocator, fds[0]);
    var to: Wire = .init(t.allocator, fds[1]);
    defer to.deinit();
    _ = from.say(@as(Trial, .end));
    from.flush();
    from.deinit();
    _ = to.fill();
    try t.expect(try words.read(Trial, to.next().?) == .end);
    try t.expect(!to.closed);
    _ = to.fill();
    try t.expect(to.closed and to.next() == null);
}

test "one that is always a little behind costs what it is behind, and hears all in order" {
    const t = std.testing;
    var ends = try pair();
    defer for (&ends) |*e| e.deinit();
    const from, const to = .{ &ends[0], &ends[1] };
    const Count = union(enum) { n: struct { at: u32, text: []const u8 } };
    const text: [1000]u8 = @splat('x');
    var said: u32 = 0;
    var heard: u32 = 0;
    var most: usize = 0;
    while (said < 20_000) {
        while (from.unread() < 100 << 10) : (said += 1) {
            try t.expect(from.say(Count{ .n = .{ .at = said, .text = &text } }));
            from.flush();
        }
        _ = to.fill();
        while (to.next()) |line| : (heard += 1) try t.expectEqual(heard, (try words.read(Count, line)).n.at);
        from.flush();
        most = @max(most, from.out.writer.buffer.len);
    }
    try t.expect(heard > 15_000 and most < 1 << 20);
}

test "a message nobody would hear is left out, and the others are heard" {
    const t = std.testing;
    var ends = try pair();
    defer for (&ends) |*e| e.deinit();
    const from, const to = .{ &ends[0], &ends[1] };
    const long: [most_line]u8 = @splat('x');
    try t.expect(from.say(@as(Trial, .end)));
    try t.expect(!from.say(Trial{ .word = .{ .text = &long } }));
    // The longest there is.
    try t.expect(from.say(Trial{ .word = .{ .text = long[0 .. most_line - "word text=\n".len] } }));
    try t.expect(from.say(@as(Trial, .end)));
    var heard: usize = 0;
    for (0..40) |_| {
        from.flush();
        _ = to.fill();
        while (to.next()) |_| heard += 1;
    }
    try t.expect(heard == 3 and !to.closed);
}
