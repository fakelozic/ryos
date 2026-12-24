//! The part with a pretend sound server behind it, and real guests.

const std = @import("std");
const line = @import("line");
const sound = @import("sound.zig");
const Wish = @import("pulse.zig").Wish;
const t = std.testing;

/// Grants what is wished for when it is told to.
const Mixer = struct {
    now: sound.State = .{},
    version: u32 = 0,
    sent: u32 = 0,
    heard: u32 = 0,
    listening: bool = false,
    level: f32 = 0,
    levels: u32 = 0,
    also: i32 = -1,
    wishes: std.ArrayList(Wish) = .empty,

    pub fn wish(m: *Mixer, w: Wish) u32 {
        m.wishes.append(t.allocator, w) catch unreachable;
        m.sent += 1;
        return m.sent;
    }
    pub fn turn(m: *Mixer) void {
        for (m.wishes.items) |w| {
            const o = (if (w.key) |k| m.now.find(w.kind, k) else m.now.chosen(w.kind)) orelse continue;
            switch (w.what) {
                .volume => |v| o.volume = v,
                .muted => |on| o.muted = on,
                .choose => for (m.now.slice()) |*q| if (q.kind == w.kind) {
                    q.chosen = q == o;
                },
            }
        }
        m.wishes.clearRetainingCapacity();
        m.heard = m.sent;
        m.version += 1;
    }
};

/// What a shell makes of it.
const Guest = struct {
    client: sound.Client,
    coming: sound.State = .{},
    now: sound.State = .{},
    heard: u32 = 0,
    rounds: usize = 0,
    levels: usize = 0,

    fn hear(g: *Guest) void {
        while (g.client.next(0)) |event| switch (event) {
            .began, .ended => {},
            .said => |s| switch (s) {
                .one => |o| g.coming.add(o),
                .done => |d| {
                    g.now = g.coming;
                    g.coming = .{};
                    g.heard = d.heard;
                    g.rounds += 1;
                },
                .level => g.levels += 1,
            },
        };
    }
};

test "guests hear how loud it is, change it, and know when their wish is in it" {
    var room: line.place.Room = undefined;
    try room.init();
    defer room.deinit();
    var m: Mixer = .{};
    defer m.wishes.deinit(t.allocator);
    m.now.add(.{ .kind = .out, .key = 7, .name = .of("Speakers"), .volume = 40, .chosen = true });
    m.now.add(.{ .kind = .in, .key = 9, .name = .of("Headset"), .volume = 10 });
    var part: sound.Part(Mixer) = try .init(t.allocator, room.env(), &m);
    defer part.deinit();
    var a: Guest = .{ .client = try .init(t.allocator, room.env(), "sound") };
    defer a.client.deinit();
    var b: Guest = .{ .client = try .init(t.allocator, room.env(), "sound") };
    a.hear();
    b.hear();
    part.serve();
    a.hear();
    try t.expect(a.rounds == 1 and a.now.count == 2 and a.now.chosen(.out).?.volume == 40);
    try t.expectEqualStrings("Headset", a.now.find(.in, 9).?.name.slice());

    // The wish is on its way: news that come before it is granted don't count for the one who wished.
    try t.expect(a.client.ask(sound.Asked{ .volume = .{ .key = null, .to = 55, .n = 1 } }));
    part.serve();
    m.version += 1;
    part.serve();
    a.hear();
    b.hear();
    try t.expect(a.rounds == 2 and a.heard == 0 and a.now.chosen(.out).?.volume == 40 and b.heard == 0);
    m.turn();
    part.serve();
    a.hear();
    b.hear();
    try t.expect(a.heard == 1 and a.now.chosen(.out).?.volume == 55 and b.now.chosen(.out).?.volume == 55);
    // Never louder than the server should be asked for.
    _ = b.client.ask(sound.Asked{ .volume = .{ .key = 7, .to = 9999, .n = 1 } });
    _ = b.client.ask(sound.Asked{ .mute = .{ .kind = .in, .key = 9, .on = true, .n = 2 } });
    part.turn();
    part.serve();
    b.hear();
    try t.expect(b.heard == 2 and b.now.find(.out, 7).?.volume == 150 and b.now.find(.in, 9).?.muted);

    // Only who listens hears the microphone, and nobody's listening ends it, also when they just go.
    try t.expect(!m.listening);
    _ = b.client.ask(sound.Asked{ .listen = .{ .on = true } });
    part.serve();
    try t.expect(m.listening);
    m.levels += 1;
    part.serve();
    a.hear();
    b.hear();
    try t.expect(a.levels == 0 and b.levels == 1);
    b.client.deinit();
    part.serve();
    try t.expect(!m.listening);
}
