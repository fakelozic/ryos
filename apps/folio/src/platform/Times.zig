//! With `FOLIO_TRACE`: how long the window's work for a frame takes, from the wake for its input to the
//! commit (PLAN §6). Counted in steps of 20 µs, so it costs nothing that would be measured too.

const std = @import("std");

const Times = @This();

const step = 20 * std.time.ns_per_us;

counts: [1000]u32 = @splat(0),
n: u32 = 0,
max: u64 = 0,
/// When the pass that is running began (monotonic ns); 0 between passes.
began: u64 = 0,

pub fn wake(t: *Times, now: u64) void {
    if (t.began == 0) t.began = now;
}

pub fn done(t: *Times, now: u64) void {
    if (t.began == 0) return;
    const took = now -| t.began;
    t.counts[@intCast(@min(took / step, t.counts.len - 1))] += 1;
    t.n += 1;
    t.max = @max(t.max, took);
}

/// The time, in ms, that a `q`th of them (0.95) were done in.
pub fn within(t: *const Times, q: f64) f64 {
    const want: u64 = @intFromFloat(@ceil(q * @as(f64, @floatFromInt(t.n))));
    var seen: u64 = 0;
    for (t.counts, 1..) |c, i| {
        seen += c;
        if (seen >= want) return @min(ms(i * step), ms(t.max));
    }
    return ms(t.max);
}

fn ms(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1e6;
}

test "the time most frames were done in" {
    var t: Times = .{};
    try std.testing.expectEqual(0, t.within(0.95));
    for (1..101) |i| {
        t.wake(1000);
        t.wake(5000);
        t.done(1000 + i * 100 * std.time.ns_per_us);
        t.began = 0;
    }
    t.done(1);
    try std.testing.expectEqual(100, t.n);
    try std.testing.expectApproxEqAbs(5, t.within(0.5), 0.03);
    try std.testing.expectApproxEqAbs(9.5, t.within(0.95), 0.03);
    try std.testing.expectApproxEqAbs(10, t.within(1), 0.001);
}
