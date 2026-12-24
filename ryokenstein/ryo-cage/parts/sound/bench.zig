//! How long a turn of the part takes, and what the program needs. `zig build bench-sound -Doptimize=safe`
//! With `-- live` the real sound server is asked too; nothing is changed.

const std = @import("std");
const zui = @import("zui");
const line = @import("line");
const sound = @import("sound");
const sys = zui.os.sys;

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.c_allocator;
    var room: line.place.Room = undefined;
    try room.init();
    defer room.deinit();
    var state: sound.State = .{};
    for (0..8) |i| state.add(.{ .kind = if (i < 3) .out else .app, .key = i, .name = .of("Built-in Audio"), .id = .of("firefox"), .volume = 40, .chosen = i == 0 });
    var still: struct {
        now: sound.State,
        version: u32 = 0,
        heard: u32 = 0,
        listening: bool = false,
        level: f32 = 0,
        levels: u32 = 0,
        also: sys.fd_t = -1,
        pub fn wish(_: *@This(), _: sound.Wish) u32 {
            return 0;
        }
        pub fn turn(_: *@This()) void {}
    } = .{ .now = state };
    var part: sound.Part(@TypeOf(still)) = try .init(gpa, room.env(), &still);
    defer part.deinit();
    var c: sound.Client = try .init(gpa, room.env(), "sound");
    defer c.deinit();
    const n = 20_000;
    var heard: usize = 0;
    var began = sys.monoNs();
    while (heard < n) {
        while (c.next(0)) |e| if (e == .said and e.said == .done) {
            heard += 1;
        };
        still.version += 1;
        part.serve();
    }
    std.debug.print("news of 8 things said and heard: {d} µs\n", .{(sys.monoNs() - began) / n / 1000});

    var args = init.args.iterate();
    _ = args.next();
    if (!std.mem.eql(u8, args.next() orelse "", "live")) return;
    var pulse: sound.Pulse = .init();
    defer pulse.deinit();
    began = sys.monoNs();
    while (pulse.version == 0 and sys.monoNs() - began < std.time.ns_per_s) pulse.turn();
    if (pulse.version == 0) return std.debug.print("no sound server here\n", .{});
    std.debug.print("the sound server told {d} things after {d} µs\n", .{ pulse.now.count, (sys.monoNs() - began) / 1000 });
}
