//! How fast the line is. `zig build bench-line -Doptimize=safe`

const std = @import("std");
const zui = @import("zui");
const line = @import("line");
const sys = zui.os.sys;

const Said = union(enum) {
    device: struct { kind: enum { out, in }, key: u64, name: line.Name, volume: u16, muted: bool, chosen: bool },
    done,
};
const Asked = union(enum) { set: struct { key: u64, volume: u16 } };

fn per(began: u64, n: usize) u64 {
    return (sys.monoNs() - began) / n;
}

pub fn main() !void {
    const gpa = std.heap.c_allocator;
    const one: Said = .{ .device = .{ .kind = .out, .key = 51, .name = .of("Built-in Audio Analog Stereo"), .volume = 80, .muted = false, .chosen = true } };
    const n = 200_000;
    var buf: [400]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    var began = sys.monoNs();
    for (0..n) |_| {
        w.end = 0;
        try line.write(&w, one);
        std.mem.doNotOptimizeAway(w.buffered());
    }
    const said = per(began, n);
    began = sys.monoNs();
    for (0..n) |_| {
        var copy = buf;
        std.mem.doNotOptimizeAway(try line.read(Said, copy[0 .. w.end - 1]));
    }
    std.debug.print("a message of {d} bytes: written in {d} ns, read in {d} ns\n", .{ w.end, said, per(began, n) });

    var room: line.place.Room = undefined;
    try room.init();
    defer room.deinit();
    const Part = line.Server(Asked, struct {});
    var part: Part = try .init(gpa, room.env(), "bench");
    defer part.deinit();
    var ready: std.atomic.Value(bool) = .init(true);
    const thread = try std.Thread.spawn(.{}, struct {
        fn serve(p: *Part, on: *std.atomic.Value(bool), what: Said) void {
            while (on.load(.acquire)) {
                while (p.next()) |e| if (e == .asked) p.owe();
                while (p.owed()) |g| {
                    for (0..8) |_| g.say(what);
                    g.say(@as(Said, .done));
                }
                p.wait(sys.monoNs() + std.time.ns_per_s);
            }
        }
    }.serve, .{ &part, &ready, one });
    var c: line.Client(Said) = try .init(gpa, room.env(), "bench");
    defer c.deinit();
    const turns = 20_000;
    var times: [turns]u32 = undefined;
    var turn: usize = 0;
    began = sys.monoNs();
    while (turn < turns) {
        while (c.next(sys.monoNs())) |e| if (e == .said and e.said == .done) {
            if (turn < turns) times[turn] = @intCast(@min(sys.monoNs() - began, std.math.maxInt(u32)));
            turn += 1;
            began = sys.monoNs();
            _ = c.ask(Asked{ .set = .{ .key = 51, .volume = 3 } });
        };
        var fds = [_]std.os.linux.pollfd{.{ .fd = c.fd, .events = std.os.linux.POLL.IN, .revents = 0 }};
        try sys.poll(&fds, std.time.ns_per_s);
    }
    ready.store(false, .release);
    thread.join();
    std.mem.sort(u32, &times, {}, std.sort.asc(u32));
    std.debug.print("asked, and told a state of 9 lines: usually {d} µs, at worst {d} µs (99 of 100: {d} µs)\n", .{ times[turns / 2] / 1000, times[turns - 1] / 1000, times[turns * 99 / 100] / 1000 });
}
