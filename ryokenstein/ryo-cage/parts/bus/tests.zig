const std = @import("std");
const zui = @import("zui");
const bus = @import("bus.zig");
const dbus = zui.dbus;
const sys = zui.os.sys;
const t = std.testing;

const second = std.time.ns_per_s;
const far = std.math.maxInt(u64);

/// An environment in which nobody listens.
fn nowhere(block: *const [1:null]?[*:0]const u8) sys.Environ {
    return .{ .block = block };
}
const none = [_:null]?[*:0]const u8{"DBUS_SESSION_BUS_ADDRESS=unix:path=/nowhere/at/all"};

test "without a bus it is looked for later and later, and then no more" {
    var l: bus.Link = .{ .gpa = t.allocator, .env = nowhere(&none), .sizes = .{ .in = 1 << 20, .out = 4096, .scratch = 4096 } };
    defer l.deinit();
    var now: u64 = 50 * second;
    for (0..8) |i| {
        try t.expect(!l.found(now));
        try t.expectEqual(now + (@as(u64, 1) << @intCast(i)) * second, l.again.?);
        // Not before, and nothing is held in the meantime.
        try t.expect(!l.found(l.again.? - 1) and l.tries == i + 1 and l.in.len == 0);
        now = l.again.?;
    }
    try t.expect(!l.found(now) and l.again == null);
    try t.expect(!l.found(far) and l.tries == 9);
    // One that let us in is looked for again.
    l.welcomed();
    l.lost(now);
    try t.expectEqual(now + second, l.again.?);
}

const Pair = struct {
    l: bus.Link,
    fake: dbus.testing.FakeBus,

    fn init(p: *Pair) !void {
        p.* = .{ .l = .{ .gpa = t.allocator, .env = .empty, .sizes = .{ .in = 8 << 20, .out = 4096, .scratch = 4096 } }, .fake = .{} };
        try p.l.prepare();
        try p.fake.start(&p.l.conn, .{ .in = p.l.in, .out = p.l.out, .scratch = p.l.scratch });
        p.l.works = true;
        p.l.again = null;
        // It is told its own name first.
        try t.expectEqualStrings("NameAcquired", (try p.l.next(far)).?.member);
    }
    fn deinit(p: *Pair) void {
        p.fake.stop(&p.l.conn);
        p.l.works = false;
        p.l.deinit();
    }
};

test "what came is read, no longer than allowed, and the rest is not forgotten" {
    const p = try t.allocator.create(Pair);
    defer t.allocator.destroy(p);
    try p.init();
    defer p.deinit();
    const quiet = try sys.eventFd();
    defer sys.close(quiet);
    for (0..3) |_| {
        var w = p.fake.signal(":1.9", "/x", "org.x", "News", "");
        p.fake.send(&w);
    }
    try p.l.wait(quiet, sys.monoNs() + second);
    try t.expectEqualStrings("News", (try p.l.next(far)).?.member);
    // The turn is over.
    try t.expectEqual(null, try p.l.next(0));
    try t.expect(p.l.more);
    // So the next wait doesn't sleep, though nothing new comes.
    const before = sys.monoNs();
    try p.l.wait(quiet, null);
    try t.expect(sys.monoNs() - before < second);
    try t.expect((try p.l.next(far)) != null and (try p.l.next(far)) != null);
    try t.expectEqual(null, try p.l.next(far));
    try t.expect(!p.l.more);
    // Somebody else wakes it too.
    sys.wake(quiet);
    try p.l.wait(quiet, null);
}

fn resident(memory: []align(std.heap.page_size_min) u8) usize {
    var pages: [4096]u8 = undefined;
    const n = memory.len / std.heap.pageSize();
    if (std.os.linux.errno(std.os.linux.mincore(memory.ptr, memory.len, &pages)) != .SUCCESS) return std.math.maxInt(usize);
    var there: usize = 0;
    for (pages[0..n]) |q| there += q & 1;
    return there * std.heap.pageSize();
}

test "the memory of a large message goes back" {
    const p = try t.allocator.create(Pair);
    defer t.allocator.destroy(p);
    try p.init();
    defer p.deinit();
    const quiet = try sys.eventFd();
    defer sys.close(quiet);
    // Larger than the socket takes at once, so it comes in pieces.
    const large = try t.allocator.alloc(u8, 3 << 20);
    defer t.allocator.free(large);
    @memset(large, 'a');
    const room = try t.allocator.alloc(u8, 4 << 20);
    defer t.allocator.free(room);
    var w: dbus.Writer = .{ .buf = room };
    dbus.wire.begin(&w, .signal, 0, 9, .{ .path = "/x", .interface = "org.x", .member = "Large", .sender = ":1.9", .signature = "s" });
    w.string(large);
    dbus.wire.finish(&w);
    const thread = try std.Thread.spawn(.{}, struct {
        fn go(fd: sys.fd_t, bytes: []const u8) void {
            var at: usize = 0;
            while (at < bytes.len) at += sys.write(fd, bytes[at..]) catch |err| switch (err) {
                error.WouldBlock => {
                    sys.sleepNs(std.time.ns_per_ms);
                    continue;
                },
                else => return,
            };
        }
    }.go, .{ p.fake.fd, room[0..w.len] });
    defer thread.join();
    // It may still be writing, and would for ever.
    errdefer _ = std.os.linux.shutdown(p.fake.fd, std.os.linux.SHUT.RDWR);
    const m = while (true) {
        if (try p.l.next(far)) |m| break m;
        try p.l.wait(quiet, sys.monoNs() + second);
    };
    try t.expectEqualStrings("Large", m.member);
    try t.expect(resident(p.l.in) >= 3 << 20);
    try t.expectEqual(null, try p.l.next(far));
    try t.expect(resident(p.l.in) <= 256 << 10);
    // And it still works.
    var s = p.fake.signal(":1.9", "/x", "org.x", "After", "");
    p.fake.send(&s);
    try p.l.wait(quiet, sys.monoNs() + second);
    try t.expectEqualStrings("After", (try p.l.next(far)).?.member);
}

test "a bus that hangs up is lost" {
    const p = try t.allocator.create(Pair);
    defer t.allocator.destroy(p);
    try p.init();
    defer p.deinit();
    const quiet = try sys.eventFd();
    defer sys.close(quiet);
    _ = std.os.linux.shutdown(p.fake.fd, std.os.linux.SHUT.RDWR);
    try t.expectError(error.Closed, p.l.wait(quiet, sys.monoNs() + second));
    p.l.lost(5 * second);
    try t.expect(!p.l.works and p.l.again.? == 6 * second);
}

test "so many at once, so many a second, and one doesn't use up everybody's" {
    var c: bus.Crowd(struct { n: u8 = 0 }) = .{};
    const now = 90 * second;
    for (0..40) |_| try t.expect(c.may(":1.1", now));
    try t.expect(!c.may(":1.1", now));
    try t.expect(c.may(":1.2", now));
    // An eighth of a second is one more.
    try t.expect(c.may(":1.1", now + second / 8) and !c.may(":1.1", now + second / 8));
    c.find(":1.2").?.known.n = 7;
    c.left(":1.2");
    try t.expectEqual(null, c.find(":1.2"));
    // All together have their measure too: three times one's.
    var all: bus.Crowd(struct {}) = .{};
    var name: [20]u8 = undefined;
    var n: usize = 0;
    for (0..400) |i| n += @intFromBool(all.may(try std.fmt.bufPrint(&name, ":1.{d}", .{i}), now));
    try t.expectEqual(120 + 40, n);
    // Five that never stop leave room for one that asks once.
    var busy: bus.Crowd(struct {}) = .{};
    for (0..10_000) |i| {
        const at = now + i * second / 1000;
        _ = busy.may(try std.fmt.bufPrint(&name, ":2.{d}", .{i % 5}), at);
        if (i % 1000 == 999) try t.expect(busy.may(try std.fmt.bufPrint(&name, ":3.{d}", .{i}), at));
    }
}
