//! What it sounds like: for an alarm the sound of RyOS (clip.zig), or else, as for a timer, a few soft bells made here
//! note by note. They begin quietly and come closer. Played on a thread of its own, with what every desktop has for sound.

const std = @import("std");
const zui = @import("zui");
const pulse = @import("pulse.zig");
const Clip = @import("clip.zig").Clip;
const level = @import("level.zig");

const sys = zui.os.sys;
const rate = pulse.rate;

pub const Tune = enum { alarm, timer };

const Note = struct { beat: f32, key: f32, loud: f32 = 1, side: f32 = 0 };

/// Eight beats up and down a pentatonic scale, twice, and a rest. `key` counts half tones from A4.
const morning = [_]Note{
    .{ .beat = 0, .key = -9, .loud = 0.55, .side = -0.3 },  .{ .beat = 0, .key = 3 },
    .{ .beat = 1, .key = 7, .side = 0.2 },                  .{ .beat = 2, .key = 10, .side = -0.2 },
    .{ .beat = 3, .key = 7, .loud = 0.7, .side = 0.3 },     .{ .beat = 4, .key = -5, .loud = 0.55, .side = 0.3 },
    .{ .beat = 4, .key = 12, .side = -0.1 },                .{ .beat = 5.5, .key = 10, .loud = 0.8, .side = 0.2 },
    .{ .beat = 7, .key = 7, .loud = 0.7, .side = -0.2 },    .{ .beat = 8, .key = -12, .loud = 0.55, .side = -0.3 },
    .{ .beat = 8, .key = 5 },                               .{ .beat = 9, .key = 7, .side = 0.2 },
    .{ .beat = 10, .key = 12, .side = -0.2 },               .{ .beat = 11, .key = 15, .loud = 0.9, .side = 0.1 },
    .{ .beat = 12, .key = -7, .loud = 0.55, .side = 0.3 },  .{ .beat = 12, .key = 14, .loud = 0.8 },
    .{ .beat = 13.5, .key = 10, .loud = 0.7, .side = 0.2 },
};
/// Three rising bells.
const ready = [_]Note{
    .{ .beat = 0, .key = 7, .side = -0.2 },              .{ .beat = 1, .key = 12 },              .{ .beat = 2, .key = 14, .side = 0.2 },
    .{ .beat = 4, .key = 7, .loud = 0.8, .side = -0.2 }, .{ .beat = 5, .key = 12, .loud = 0.8 }, .{ .beat = 6, .key = 14, .loud = 0.8, .side = 0.2 },
};

/// Makes the tune, on and on.
pub const Player = struct {
    notes: []const Note,
    /// Frames in a beat, and in one round of the tune.
    beat: f32,
    round: usize,
    /// How long until it is as loud as it gets, in seconds.
    rise: f32,
    /// As loud as it gets, of what it was made with.
    top: f32 = 1,
    at: usize = 0,
    /// Instead of the notes: a sound that goes round and round.
    clip: ?Clip = null,
    voices: [24]Voice = @splat(.{}),

    const Voice = struct {
        /// Each partial turns its own number round: a cosine without the cosine.
        re: [3]f32 = @splat(0),
        im: [3]f32 = @splat(0),
        turn: [3][2]f32 = @splat(.{ 1, 0 }),
        fade: [3]f32 = @splat(0),
        left: f32 = 0,
        right: f32 = 0,
        /// Frames since it was struck: the first few come up softly, or it clicks.
        age: u32 = 0,

        /// How loud its first partial still is.
        fn strength(v: *const Voice) f32 {
            return v.re[0] * v.re[0] + v.im[0] * v.im[0];
        }
    };
    const attack = 200;

    pub fn init(tune: Tune) Player {
        return switch (tune) {
            .alarm => .{ .notes = &morning, .beat = 0.36 * rate, .round = @trunc(16 * 0.36 * rate), .rise = 25 },
            .timer => .{ .notes = &ready, .beat = 0.17 * rate, .round = @trunc(14 * 0.17 * rate), .rise = 5 },
        };
    }

    fn strike(p: *Player, n: *const Note) void {
        var v: *Voice = &p.voices[0];
        for (&p.voices) |*o| if (o.strength() < v.strength()) {
            v = o;
        };
        const hz = 440 * @exp2(n.key / 12);
        // A bar of wood and metal: its overtones lie four and nearly ten times higher, and die soon.
        const higher = [3]f32{ 1, 4, 9.8 };
        const loud = [3]f32{ 1, 0.22, 0.05 };
        const lives = [3]f32{ 0.9, 0.24, 0.07 };
        v.age = 0;
        for (0..3) |i| {
            const a = std.math.tau * hz * higher[i] / rate;
            v.turn[i] = .{ @cos(a), @sin(a) };
            // Higher notes don't ring as long.
            v.fade[i] = @exp(-1 / (lives[i] * rate * @min(1.6, @sqrt(440 / hz))));
            v.re[i] = 0;
            v.im[i] = if (hz * higher[i] < 15_000) 0.17 * n.loud * loud[i] else 0;
        }
        v.left = @sqrt(0.5 * (1 - n.side)) * 1.41;
        v.right = @sqrt(0.5 * (1 + n.side)) * 1.41;
    }

    /// The next frames: left and right in turn.
    pub fn fill(p: *Player, out: []f32) void {
        if (p.clip) |*c| return p.wind(c, out);
        for (0..out.len / 2) |i| {
            const here = p.at % p.round;
            for (p.notes) |*n| if (here == @as(usize, @trunc(n.beat * p.beat))) p.strike(n);
            var l: f32 = 0;
            var r: f32 = 0;
            for (&p.voices) |*v| {
                if (v.strength() < 1e-9) continue;
                var s: f32 = 0;
                for (&v.re, &v.im, v.turn, v.fade) |*re, *im, t, f| {
                    const x = (re.* * t[0] - im.* * t[1]) * f;
                    im.* = (re.* * t[1] + im.* * t[0]) * f;
                    re.* = x;
                    s += x;
                }
                if (v.age < attack) {
                    s *= @as(f32, @floatFromInt(v.age)) / attack;
                    v.age += 1;
                }
                l += s * v.left;
                r += s * v.right;
            }
            const g = p.loudness();
            out[i * 2] = std.math.clamp(l * g, -1, 1);
            out[i * 2 + 1] = std.math.clamp(r * g, -1, 1);
            p.at += 1;
        }
    }
    /// The next frames of the clip. Only it begins again and again: how loud it is goes on.
    fn wind(p: *Player, c: *const Clip, out: []f32) void {
        for (0..out.len / 2) |i| {
            const g = p.near();
            const f = c.frame(p.at % c.len());
            out[i * 2] = f[0] * g;
            out[i * 2 + 1] = f[1] * g;
            p.at += 1;
        }
    }
    fn loudness(p: *const Player) f32 {
        return 1.6 * p.near();
    }
    /// It begins at a tenth, and comes closer as the ear hears it.
    fn near(p: *const Player) f32 {
        const t = @min(1, @as(f32, @floatFromInt(p.at)) / rate / p.rise);
        return p.top * std.math.pow(f32, 0.1, 1 - t);
    }
};

/// Plays until it is told to stop. Tries again every two seconds while there is nothing to play on.
pub const Sound = struct {
    thread: ?std.Thread = null,
    stopping: std.atomic.Value(bool) = .init(false),
    /// Sound comes out, or at least was taken.
    plays: std.atomic.Value(bool) = .init(false),
    wake: sys.fd_t = -1,
    tune: Tune = .alarm,
    env: sys.Environ = undefined,

    /// `s` stays where it is until `stop`.
    pub fn start(s: *Sound, env: sys.Environ, tune: Tune) void {
        s.stop();
        s.tune = tune;
        s.env = env;
        s.stopping.store(false, .release);
        s.wake = sys.eventFd() catch return;
        s.thread = std.Thread.spawn(.{ .stack_size = 1 << 20 }, run, .{s}) catch null;
    }
    pub fn stop(s: *Sound) void {
        s.stopping.store(true, .release);
        if (s.wake >= 0) sys.wake(s.wake);
        if (s.thread) |t| t.join();
        s.thread = null;
        if (s.wake >= 0) sys.close(s.wake);
        s.wake = -1;
        s.plays.store(false, .release);
    }

    fn run(s: *Sound) void {
        var p: Player = .init(s.tune);
        const gpa = std.heap.c_allocator;
        p.top = level.find(gpa, s.env);
        if (s.tune == .alarm) p.clip = Clip.find(gpa, s.env);
        defer if (p.clip) |*c| c.deinit(gpa);
        while (!s.stopping.load(.acquire)) {
            s.play(&p) catch {};
            s.plays.store(false, .release);
            var fds = [_]std.os.linux.pollfd{.{ .fd = s.wake, .events = std.os.linux.POLL.IN, .revents = 0 }};
            sys.poll(&fds, 2 * std.time.ns_per_s) catch {};
        }
    }
    fn play(s: *Sound, p: *Player) pulse.Error!void {
        const out = try pulse.Output.connect(if (s.tune == .alarm) "Alarm" else "Timer", rate / 10, rate / 40, s.wake, 3 * std.time.ns_per_s);
        defer out.destroy();
        s.plays.store(true, .release);
        var buf: [1024]f32 = undefined;
        while (!s.stopping.load(.acquire)) {
            var room = try out.writable();
            while (room > 0) {
                const n: usize = @min(room, buf.len / 2);
                p.fill(buf[0 .. n * 2]);
                try out.write(buf[0 .. n * 2]);
                room -= n;
            }
            try out.wait(200 * std.time.ns_per_ms);
        }
    }
};

const testing = std.testing;

test "the tunes are heard, get louder, never break up, and go round" {
    var buf: [rate / 10 * 2]f32 = undefined;
    for (std.enums.values(Tune)) |t| {
        var p: Player = .init(t);
        var first: f32 = 0;
        var most: f32 = 0;
        var jump: f32 = 0;
        var last: [2]f32 = .{ 0, 0 };
        const seconds: usize = 40;
        for (0..seconds * 10) |k| {
            p.fill(&buf);
            for (buf, 0..) |v, i| {
                try testing.expect(std.math.isFinite(v));
                if (k < 10) first = @max(first, @abs(v));
                most = @max(most, @abs(v));
                jump = @max(jump, @abs(v - last[i % 2]));
                last[i % 2] = v;
            }
        }
        try testing.expect(first > 0.01 and first < 0.2);
        try testing.expect(most > 0.35 and most < 0.98);
        // No clicks.
        try testing.expect(jump < 0.2);
    }
}

test "the recorded alarm goes round, and gets louder all the while" {
    const file = comptime @import("clip.zig").testFile(&.{ 32767, -32768, 16384, 0, 8192, 8192 });
    var p: Player = .init(.alarm);
    p.clip = .{ .file = undefined, .frames = file[56..] };
    var one: [2]f32 = undefined;
    p.fill(&one);
    try testing.expectApproxEqAbs(0.1, one[0], 0.001);
    try testing.expectApproxEqAbs(-0.1, one[1], 0.001);
    var two: [4]f32 = undefined;
    p.fill(&two);
    try testing.expectApproxEqAbs(0.05, two[0], 0.001);
    try testing.expectApproxEqAbs(0.025, two[3], 0.001);
    // The first frame again, later and louder; half way through the 25 seconds at the root of a tenth.
    p.at = rate * 25 / 2;
    try testing.expectEqual(0, p.at % 3);
    p.fill(&one);
    try testing.expectApproxEqAbs(@sqrt(0.1), one[0], 0.001);
    p.at = rate * 25;
    var most: f32 = 0;
    for (0..1000) |_| {
        p.fill(&two);
        for (two) |v| most = @max(most, @abs(v));
    }
    // As it was recorded, and no louder.
    try testing.expectEqual(1, most);
    // Or as loud as somebody wants it.
    p.top = 0.125;
    p.at = rate * 27;
    p.fill(&one);
    try testing.expectApproxEqAbs(0.125, one[0], 0.0001);
}

test "without a sound server it gives up quietly, and stops at once" {
    var s: Sound = .{};
    s.stop();
    var from = sys.monoNs();
    // Not this PC's: a test makes no noise.
    const c = struct {
        extern "c" fn setenv([*:0]const u8, [*:0]const u8, c_int) c_int;
    };
    _ = c.setenv("PULSE_SERVER", "unix:/nowhere", 1);
    s.start(.{ .block = &.{null} }, .alarm);
    sys.sleepNs(50 * std.time.ns_per_ms);
    try testing.expect(!s.plays.load(.acquire));
    from = sys.monoNs();
    s.stop();
    try testing.expect(sys.monoNs() - from < 500 * std.time.ns_per_ms);
}
