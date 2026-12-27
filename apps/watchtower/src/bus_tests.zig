//! The line to the bus in `shared`, tried on the made-up systemd.

const std = @import("std");
const sys = @import("zui").os.sys;
const bus = @import("shared").bus;

const Bus = bus.Bus;
const Call = bus.Call;
const testing = std.testing;
const Systemd = @import("fake.zig").Systemd;

test "a no is a no with its name, an answer that never comes ends the line, and the next call makes a new one" {
    const s = try Systemd.start(testing.allocator, "SYSTEM");
    defer s.deinit();
    s.finish = 7;
    try s.play();
    const env = [_:null]?[*:0]const u8{s.variable()};
    var b: Bus = .{ .gpa = testing.allocator, .env = .{ .block = &env }, .which = .system, .patience = 300 * std.time.ns_per_ms };
    defer b.close();
    const what: Call = .{ .to = "x.y", .path = "/x", .interface = "x.y", .member = "Do" };
    try testing.expectEqualStrings("o", (try b.call(what, "", .{})).signature);
    s.answer.store(.denied, .release);
    try testing.expectError(error.Refused, b.call(what, "", .{}));
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.AccessDenied", b.why);
    s.answer.store(.mute, .release);
    const from = sys.monoNs();
    try testing.expectError(error.NoBus, b.call(what, "", .{}));
    const took = sys.monoNs() - from;
    try testing.expect(took >= 300 * std.time.ns_per_ms and took < 2 * std.time.ns_per_s);
    s.answer.store(.yes, .release);
    var r = b.property("x.y", "/x", "x.y", "Finish", "t").?;
    try testing.expectEqual(@as(u64, 7), try r.uint64());
    try testing.expectEqualStrings("", b.why);
    // Of another type than expected it is nothing.
    try testing.expect(b.property("x.y", "/x", "x.y", "Finish", "s") == null);
}

test "without a bus nothing waits, and it isn't looked for each time" {
    const env = [_:null]?[*:0]const u8{"DBUS_SYSTEM_BUS_ADDRESS=unix:abstract=watchtower-nobody-here"};
    var b: Bus = .{ .gpa = testing.allocator, .env = .{ .block = &env }, .which = .system };
    defer b.close();
    for (0..2) |_| try testing.expectError(error.NoBus, b.call(.{ .to = "x.y", .path = "/x", .interface = "x.y", .member = "Do" }, "", .{}));
    try testing.expect(b.failed != 0);
}

test "a bus that takes the line and says nothing holds nobody back who is stopped" {
    const s = try Systemd.start(testing.allocator, "SYSTEM");
    defer s.deinit();
    const env = [_:null]?[*:0]const u8{s.variable()};
    var stop: std.atomic.Value(bool) = .init(true);
    var b: Bus = .{ .gpa = testing.allocator, .env = .{ .block = &env }, .which = .system, .stop = &stop };
    defer b.close();
    const from = sys.monoNs();
    try testing.expectError(error.NoBus, b.call(.{ .to = "x.y", .path = "/x", .interface = "x.y", .member = "Do" }, "", .{}));
    try testing.expect(sys.monoNs() - from < 2 * std.time.ns_per_s);
}
