//! Sound, as a part of its own: `words` is what it says and can be asked, `Client` how a shell asks. The program
//! (main.zig) is a `Part` with the sound server (pulse.zig) behind it.

const std = @import("std");
const zui = @import("zui");
const line = @import("line");
const words = @import("words.zig");
const sys = zui.os.sys;

pub const Pulse = @import("pulse.zig").Pulse;
pub const Wish = @import("pulse.zig").Wish;
pub const Alsa = @import("alsa.zig").Alsa;
pub const Kind = words.Kind;
pub const One = words.One;
pub const State = words.State;
pub const Said = words.Said;
pub const Asked = words.Asked;
pub const most = words.most;
pub const Client = line.Client(Said);

/// Between the guests and what knows of sound.
pub fn Part(comptime Mixer: type) type {
    return struct {
        const Self = @This();

        server: line.Server(Asked, Mine),
        mixer: *Mixer,
        told: u32 = 0,
        levels: u32 = 0,

        const Mine = struct {
            listens: bool = false,
            /// Its last wish: its own number, and ours.
            n: u32 = 0,
            at: u32 = 0,
        };

        pub fn init(gpa: std.mem.Allocator, env: sys.Environ, mixer: *Mixer) line.place.Error!Self {
            const p: Self = .{ .server = try .init(gpa, env, "sound"), .mixer = mixer };
            mixer.also = p.server.fd;
            return p;
        }
        pub fn deinit(p: *Self) void {
            p.server.deinit();
        }

        /// One turn: what was asked, what is new, and then a wait for more.
        pub fn turn(p: *Self) void {
            p.serve();
            p.mixer.turn();
        }
        pub fn serve(p: *Self) void {
            const m = p.mixer;
            while (p.server.next()) |event| switch (event) {
                .came => {},
                .went => p.hearing(),
                .asked => |a| p.asked(&a.from.mine, &a.what),
            };
            if (p.told != m.version) {
                p.told = m.version;
                p.server.owe();
            }
            while (p.server.owed()) |g| {
                for (m.now.slice()) |o| g.say(Said{ .one = o });
                // Told in whole though a wish of its isn't in it yet: it knows by the number.
                const all = @as(i32, @bitCast(m.heard -% g.mine.at)) >= 0;
                g.say(Said{ .done = .{ .heard = if (all) g.mine.n else g.mine.n -% 1 } });
            }
            if (p.levels != m.levels) {
                p.levels = m.levels;
                // One that is slow misses some, and that is all.
                for (p.server.guests.items) |g| if (g.mine.listens and g.wire.idle()) g.say(Said{ .level = .{ .value = m.level } });
            }
            p.server.flush();
        }
        fn asked(p: *Self, mine: *Mine, what: *const Asked) void {
            const wish: Wish, const n = switch (what.*) {
                .volume => |v| .{ .{ .kind = v.kind, .key = v.key, .what = .{ .volume = @min(v.to, 150) } }, v.n },
                .mute => |v| .{ .{ .kind = v.kind, .key = v.key, .what = .{ .muted = v.on } }, v.n },
                .choose => |v| .{ .{ .kind = v.kind, .key = v.key, .what = .choose }, v.n },
                .listen => |l| {
                    mine.listens = l.on;
                    return p.hearing();
                },
            };
            mine.n = n;
            mine.at = p.mixer.wish(wish);
        }
        /// The microphone is listened to only while somebody wants to know.
        fn hearing(p: *Self) void {
            p.mixer.listening = for (p.server.guests.items) |g| {
                if (g.mine.listens) break true;
            } else false;
        }
    };
}

test {
    _ = words;
    _ = @import("pulse.zig");
    _ = @import("alsa.zig");
    _ = @import("tests.zig");
}
