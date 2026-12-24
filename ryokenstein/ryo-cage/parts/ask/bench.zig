//! How long one table takes: `zig build bench-ask -Doptimize=safe`. With a ryo-start of its own, six parts
//! running, and everything read from /proc.

const std = @import("std");
const zui = @import("zui");
const line = @import("line");
const start = @import("start");
const ask = @import("ask");
const sys = zui.os.sys;

const names = [_][]const u8{ "a", "b", "c", "d", "e", "f" };

pub fn main() !void {
    var room: line.place.Room = undefined;
    try room.init();
    defer room.deinit();
    var parts: [names.len]start.Part = undefined;
    for (names, &parts) |name, *part| {
        part.* = .{ .name = name, .when = .always };
        var file: [8]u8 = undefined;
        const path = try sys.Path.join(&.{ room.dir.slice(), try std.fmt.bufPrint(&file, "ryo-{s}", .{name}) });
        const fd = try sys.open(path.z(), .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o700);
        defer sys.close(fd);
        try sys.writeAll(fd, "#!/bin/sh\nexec /usr/bin/sleep 30\n");
    }
    var all: start.Start = undefined;
    try all.init(std.heap.c_allocator, room.env(), room.dir.slice(), &parts, .{});
    defer all.deinit();
    const stop = try sys.eventFd();
    defer sys.close(stop);
    const thread = try std.Thread.spawn(.{}, struct {
        fn go(s: *start.Start, fd: sys.fd_t) void {
            s.run(fd) catch {};
        }
    }.go, .{ &all, stop });
    defer {
        sys.wake(stop);
        thread.join();
    }
    sys.sleepNs(200 * std.time.ns_per_ms);

    var buf: [2000]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    var times: [200]u64 = undefined;
    for (&times) |*took| {
        w.end = 0;
        const began = sys.monoNs();
        try ask.table(std.heap.c_allocator, room.env(), &w, std.time.ns_per_s);
        took.* = sys.monoNs() - began;
    }
    const got = ask.Times.of(&times);
    std.debug.print("{s}one table of {d} parts: usually {d} µs, 99 of 100 within {d} µs, at worst {d} µs\n", .{ w.buffered(), names.len, got.usually / 1000, got.most / 1000, got.worst / 1000 });
}
