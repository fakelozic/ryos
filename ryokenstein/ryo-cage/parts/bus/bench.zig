//! How long a message from the bus takes to be read, and a sender to be counted: `zig build bench-bus -Doptimize=safe`.

const std = @import("std");
const zui = @import("zui");
const bus = @import("bus");
const dbus = zui.dbus;
const sys = zui.os.sys;

const rounds = 200;
const each = 200;

pub fn main() !void {
    const gpa = std.heap.c_allocator;
    const fake = try gpa.create(dbus.testing.FakeBus);
    defer gpa.destroy(fake);
    fake.* = .{};
    var l: bus.Link = .{ .gpa = gpa, .env = .empty, .sizes = .{ .in = 4 << 20, .out = 4096, .scratch = 4096 } };
    try l.prepare();
    try fake.start(&l.conn, .{ .in = l.in, .out = l.out, .scratch = l.scratch });
    l.works = true;
    l.again = null;
    defer l.deinit();
    defer fake.stop(&l.conn);
    const quiet = try sys.eventFd();
    defer sys.close(quiet);

    var took: u64 = 0;
    var crowd: bus.Crowd(struct {}) = .{};
    var read: u32 = 0;
    for (0..rounds) |_| {
        for (0..each) |i| {
            var w = fake.signal(":1.9", "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewIcon", "s");
            w.string(if (i % 2 == 0) "one" else "another");
            fake.send(&w);
        }
        const began = sys.monoNs();
        try l.wait(quiet, 0);
        while (try l.next(began + std.time.ns_per_s)) |_| read += 1;
        took += sys.monoNs() - began;
    }
    std.debug.print("{d} messages read: {d} ns each\n", .{ read, took / read });

    var names: [100][8]u8 = undefined;
    for (&names, 0..) |*n, i| _ = try std.fmt.bufPrint(n, ":1.{d:0>5}", .{i});
    const began = sys.monoNs();
    var good: u32 = 0;
    for (0..100_000) |i| good += @intFromBool(crowd.may(&names[i % names.len], began + i * 1000));
    std.debug.print("a sender counted among a hundred: {d} ns ({d} were let in)\n", .{ (sys.monoNs() - began) / 100_000, good });
}
