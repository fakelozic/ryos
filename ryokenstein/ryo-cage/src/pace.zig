//! When a screen draws. A screen is always in one of four states, so "drew twice", "forgot to
//! draw" and "draws although nothing changed" can't happen by accident:
//!
//!   resting            nothing to do, no timer
//!   wanted             something changed; the picture is made at the end of this turn
//!   on its way         a picture was handed over and isn't on the screen yet
//!   on its way, again  as above, and something changed since: draw again once it is shown
//!
//! After a rest it draws at once. No clock and no screen in here: the tests need neither.

const std = @import("std");

pub const Pace = struct {
    wanted: bool = false,
    on_its_way: bool = false,

    /// Something changed, or an app waits to hear that a picture was shown.
    pub fn want(p: *Pace) void {
        p.wanted = true;
    }

    /// Whether to draw now. A true answer counts as drawn.
    pub fn draw(p: *Pace) bool {
        if (!p.wanted or p.on_its_way) return false;
        p.* = .{ .on_its_way = true };
        return true;
    }

    /// The picture is on the screen. True if one was on its way.
    pub fn shown(p: *Pace) bool {
        defer p.on_its_way = false;
        return p.on_its_way;
    }

    pub fn resting(p: Pace) bool {
        return !p.wanted and !p.on_its_way;
    }
};

/// The next moment the screen shows a picture: the first multiple of `period` after `now`, counted
/// from `start`.
pub fn nextShow(start: u64, period: u64, now: u64) u64 {
    if (now < start) return start;
    return start + ((now - start) / period + 1) * period;
}

test "a rested screen draws at once, a busy one once per showing" {
    var p: Pace = .{};
    try std.testing.expect(p.resting() and !p.draw());
    p.want();
    try std.testing.expect(p.draw());
    try std.testing.expect(!p.draw());
    p.want();
    p.want();
    try std.testing.expect(!p.draw());
    try std.testing.expect(p.shown());
    try std.testing.expect(p.draw());
    try std.testing.expect(p.shown());
    try std.testing.expect(p.resting());
    try std.testing.expect(!p.shown());
}

test "the next showing is always later, and at most one period away" {
    try std.testing.expectEqual(@as(u64, 110), nextShow(100, 10, 100));
    try std.testing.expectEqual(@as(u64, 110), nextShow(100, 10, 109));
    try std.testing.expectEqual(@as(u64, 120), nextShow(100, 10, 110));
    try std.testing.expectEqual(@as(u64, 100), nextShow(100, 10, 3));
}

/// When to start on a picture. As late as is safe: then it holds the newest keys, mouse and app
/// pictures. How long a picture takes and how much room it needs is learned. After a rest it starts
/// at once: nothing is newer than the key just pressed.
pub const Late = struct {
    period: u64,
    /// When the last picture was shown, or 0.
    shown: u64 = 0,
    /// The dearest picture of this group of `group`, and of the group before.
    dearest: [2]u64 = .{ 0, 0 },
    in_group: usize = 0,
    /// What pictures cost these days: an average that follows in about eight pictures.
    usual: u64 = 0,
    /// What the present one costs, with the card's part.
    took: u64 = 0,
    /// Room for the card and for surprises. Goes up at once after a miss, and slowly down again to
    /// `floor`, which remembers for a minute or so what was too little.
    margin: u64 = 2 * ms,
    floor: u64 = least,
    /// The beat the present picture is meant for, or 0 if nobody can know.
    aim: u64 = 0,
    /// Whether it took far longer than the ones before: then the room wasn't at fault.
    surprise: bool = false,
    /// When work on the present picture began, and what the ones before cost at most.
    from: u64 = 0,
    before: u64 = 0,
    late: u64 = 0,

    const ms = std.time.ns_per_ms;
    const least = ms;
    const group = 128;

    pub fn cost(l: *const Late) u64 {
        return @max(l.dearest[0], l.dearest[1]);
    }

    /// The time to start drawing: `now` for at once.
    pub fn start(l: *const Late, now: u64) u64 {
        if (l.shown == 0 or now > l.shown + l.period * 3 / 2) return now;
        // One dear picture is no reason to start right after the beat for two seconds: what an app
        // sends a moment later would wait for the next one. If all of them are dear, it is.
        const most = @max(l.period * 3 / 4, l.usual + l.margin);
        return @max(now, l.shown + l.period -| @min(l.cost() + l.margin, most));
    }

    /// A picture was drawn and handed over, from `from` to `now`.
    pub fn drawn(l: *Late, from: u64, now: u64) void {
        const took = now - from;
        const before = l.cost();
        l.from = from;
        l.before = before;
        // Its own clock drifts from ours, so after a long rest nobody knows.
        const rested = l.shown == 0 or now > l.shown + 64 * l.period;
        l.aim = if (rested) 0 else nextShow(l.shown, l.period, from + before + l.margin / 2);
        l.surprise = took > before + l.margin / 2;
        if (l.in_group == group) {
            // One after the other: `.{ 0, l.dearest[0] }` would write the 0 before it reads.
            l.dearest[1] = l.dearest[0];
            l.dearest[0] = 0;
            l.in_group = 0;
        }
        l.in_group += 1;
        l.dearest[0] = @max(l.dearest[0], took);
        l.took = took;
    }

    /// The card draws on its own after that. This is when it was done.
    pub fn finished(l: *Late, at: u64) void {
        const took = at -| l.from;
        if (l.from == 0) return;
        l.took = @max(l.took, took);
        if (took <= l.dearest[0]) return;
        l.dearest[0] = took;
        if (took > l.before + l.margin / 2) l.surprise = true;
    }

    /// The card showed it at `at`.
    pub fn seen(l: *Late, at: u64) void {
        const missed = l.aim != 0 and at > l.aim + l.period / 2;
        if (missed) l.late += 1;
        if (missed and !l.surprise) {
            l.floor = @max(least, @min(l.margin + ms / 4, l.period / 2));
            l.margin = @min(l.margin + ms / 2, l.period / 2);
        } else {
            // A quarter of a millisecond in 8192 pictures: about once a minute it tries less.
            l.floor = @max(least, l.floor - ms / 4 / 8192);
            l.margin -= (l.margin -| l.floor) / 256;
        }
        l.usual = l.usual - l.usual / 8 + l.took / 8;
        l.shown = at;
        l.aim = 0;
    }
};

test "it starts late, leaves more room after a miss, and starts at once after a rest" {
    const ms = std.time.ns_per_ms;
    var l: Late = .{ .period = 10 * ms, .margin = Late.least };
    try std.testing.expectEqual(@as(u64, 7), l.start(7));
    l.seen(100 * ms);
    // Nothing learned yet, so only the room.
    try std.testing.expectEqual(@as(u64, 109 * ms), l.start(101 * ms));
    l.drawn(109 * ms, 109 * ms + ms / 4);
    try std.testing.expectEqual(@as(u64, 110 * ms), l.aim);
    l.seen(120 * ms);
    try std.testing.expectEqual(@as(u64, 1), l.late);
    try std.testing.expectEqual(@as(u64, 130 * ms - ms / 4 - 3 * ms / 2), l.start(121 * ms));
    // Long ago: now.
    try std.testing.expectEqual(@as(u64, 500 * ms), l.start(500 * ms));
    // One that takes longer than a beat isn't the room's fault, and the next waits a little all the same.
    const room = l.margin;
    l.drawn(500 * ms, 515 * ms);
    l.seen(520 * ms);
    try std.testing.expect(l.margin <= room);
    try std.testing.expectEqual(@as(u64, 520 * ms + 10 * ms / 4), l.start(521 * ms));
    // If all of them are dear, the next starts at once.
    var dear = l;
    for (0..30) |_| {
        dear.drawn(dear.shown, dear.shown + 9 * ms);
        dear.seen(dear.shown + dear.period);
    }
    try std.testing.expectEqual(dear.shown + 1, dear.start(dear.shown + 1));
    // Two groups later the slow one is forgotten.
    for (0..2 * Late.group) |_| {
        l.drawn(l.shown, l.shown + ms);
        l.seen(l.shown + l.period);
    }
    try std.testing.expectEqual(@as(u64, ms), l.cost());
}

test "it learns how much room a card needs, and then misses almost nothing" {
    const ms = std.time.ns_per_ms;
    var random = std.Random.DefaultPrng.init(1);
    const rnd = random.random();
    for ([_]u64{ 200, 800, 1800, 3000 }) |need_us| for ([_]u64{ 16_666_667, 6_944_444 }) |period| {
        const need = need_us * 1000;
        var l: Late = .{ .period = period };
        l.seen(ms);
        var wait: u64 = 0;
        const rounds = 100_000;
        for (0..rounds) |_| {
            const begin = l.start(l.shown + 100_000);
            const took = rnd.intRangeAtMost(u64, ms, 2 * ms);
            l.drawn(begin, begin + took);
            const at = nextShow(l.shown, l.period, begin + took + need);
            l.seen(at);
            wait += at - begin;
        }
        // At most one in three thousand, and drawing starts no earlier than it must.
        try std.testing.expect(l.late <= rounds / 2000);
        try std.testing.expect(wait / rounds < 2 * ms + @max(need, ms) + ms);
    };
}

test "the card's own time counts too, and a slow one is no reason for more room" {
    const ms = std.time.ns_per_ms;
    var l: Late = .{ .period = 10 * ms };
    l.finished(50 * ms);
    try std.testing.expectEqual(@as(u64, 0), l.cost());
    l.seen(100 * ms);
    l.drawn(105 * ms, 106 * ms);
    // An older fence says nothing.
    l.finished(100 * ms);
    try std.testing.expectEqual(@as(u64, ms), l.cost());
    l.finished(112 * ms);
    try std.testing.expectEqual(@as(u64, 7 * ms), l.cost());
    const room = l.margin;
    l.seen(120 * ms);
    try std.testing.expect(l.margin <= room);
    try std.testing.expectEqual(@as(u64, 7 * ms / 8), l.usual);
}
