//! What the panel shows of the clock beside the calendar, for `noon --next`: the cities somebody chose, the next alarm
//! and a timer that runs or was paused. A line for each, its parts between tabs:
//!
//!     city   SECONDS-FROM-UTC   NAME
//!     alarm  SECONDS-SINCE-1970 NAME
//!     timer  SECONDS-SINCE-1970 MILLISECONDS-BEFORE-THAT
//!     paused SECONDS-LEFT
//!
//! Who never opened the clock chose nothing, and gets nothing. What the panel does with the timer it says as
//! `noon --timer WORD`: the clock itself changes it, as if one had pressed it in its window.

const std = @import("std");
const zui = @import("zui");
const state_mod = @import("state.zig");
const cities = @import("cities.zig");
const Zone = @import("shared").zone.Zone;

const sys = zui.os.sys;
const Writer = std.Io.Writer;

pub fn write(gpa: std.mem.Allocator, folder: ?sys.Path, home: *const Zone, now: i64, w: *Writer) Writer.Error!void {
    const f = folder orelse return;
    const path = sys.Path.join(&.{ f.slice(), state_mod.file_name }) catch return;
    const bytes = zui.os.private_file.readAlloc(gpa, path.z(), 64 << 10, null) catch return;
    defer gpa.free(bytes);
    const s: state_mod.State = .parse(bytes);
    for (s.cities.all()) |id| {
        const c = cities.byId(id) orelse continue;
        var z = Zone.named(gpa, c.zone) catch continue;
        defer z.deinit(gpa);
        try w.print("city\t{d}\t{s}\n", .{ z.offsetAt(now), c.name });
    }
    var first: ?struct { at: i64, name: []const u8 } = null;
    for (s.alarms.all()) |*a| {
        const at = a.next(home, now) orelse continue;
        if (first == null or at < first.?.at) first = .{ .at = at, .name = a.name.slice() };
    }
    if (first) |a| try w.print("alarm\t{d}\t{s}\n", .{ a.at, a.name });
    // To the millisecond: two clocks side by side have to change at the same moment.
    if (s.timer.end > now * 1000) {
        const up = @divFloor(s.timer.end + 999, 1000);
        try w.print("timer\t{d}\t{d}\n", .{ up, up * 1000 - s.timer.end });
    }
    if (s.timer.end == 0 and s.timer.begun()) try w.print("paused\t{d}\n", .{@divFloor(s.timer.left + 999, 1000)});
}

pub const Word = enum { pause, go, more, stop };

/// False: it couldn't be saved.
pub fn timer(store: *state_mod.Store, word: Word, now: i64) bool {
    const t = &store.begin().timer;
    // One that is over, or was never begun, isn't the panel's: it rings, or waits in the window.
    if (t.begun() and !t.due(now)) switch (word) {
        .pause => if (t.end != 0) t.pause(now),
        .go => t.start(now),
        .more => t.step(now, true),
        .stop => t.reset(),
    };
    store.commit();
    return !store.failed;
}

test "the panel hears of the cities, the next alarm and a timer, and of nothing where nobody chose anything" {
    const t = std.testing;
    const dir = try zui.os.private_file.testing_dir.make("noon-soon");
    defer zui.os.private_file.testing_dir.removeTree(dir.slice()) catch {};
    var buf: [1000]u8 = undefined;
    var w: Writer = .fixed(&buf);
    try write(t.allocator, null, &.utc, 0, &w);
    try write(t.allocator, dir, &.utc, 0, &w);
    try t.expectEqualStrings("", w.buffered());
    // 24 December 2026, 12:00 UTC. The first alarm is off, and the third comes before the second.
    const now = 1798113600;
    var store: state_mod.Store = .init(t.allocator, dir);
    defer store.deinit();
    _ = store.begin();
    store.state.cities.len = 2;
    store.state.cities.buf[0..2].* = .{ 1850147, 5128581 };
    for ([_]struct { u8, bool, []const u8 }{ .{ 13, false, "Off" }, .{ 18, true, "Late" }, .{ 15, true, "Tea\tnow" } }, 1..) |a, id| {
        _ = store.state.alarms.add(.{ .id = @intCast(id), .hour = a[0], .min = 30, .days = 0x7f, .on = a[1], .name = .from(a[2]) });
    }
    store.state.timer = .{ .all = 60_000, .span = 60_000, .left = 60_000, .end = now * 1000 + 30_500 };
    store.commit();
    try write(t.allocator, dir, &.utc, now, &w);
    try t.expectEqualStrings("city\t32400\tTokyo\ncity\t-18000\tNew York\nalarm\t1798126200\tTeanow\ntimer\t1798113631\t500\n", w.buffered());
}

test "the panel pauses a timer, lets it go on, gives it a minute more, and ends it" {
    const t = std.testing;
    const dir = try zui.os.private_file.testing_dir.make("noon-hand");
    defer zui.os.private_file.testing_dir.removeTree(dir.slice()) catch {};
    const now = 1_798_113_600_000;
    var store: state_mod.Store = .init(t.allocator, dir);
    defer store.deinit();
    store.begin().timer.set(5 * 60_000);
    store.commit();
    var buf: [200]u8 = undefined;
    const Said = struct {
        fn expect(folder: sys.Path, at: i64, b: []u8, words: []const u8) !void {
            var w: Writer = .fixed(b);
            try write(std.testing.allocator, folder, &.utc, @divFloor(at, 1000), &w);
            // The cities one begins with come first.
            var got: []const u8 = w.buffered();
            while (std.mem.startsWith(u8, got, "city")) got = got[std.mem.findScalar(u8, got, '\n').? + 1 ..];
            try std.testing.expectEqualStrings(words, got);
        }
    };
    // One that was never begun isn't begun from there.
    for ([_]Word{ .go, .pause, .more, .stop }) |word| try t.expect(timer(&store, word, now));
    try t.expect(!store.state.timer.begun() and store.state.timer.all == 5 * 60_000);
    try Said.expect(dir, now, &buf, "");
    store.begin().timer.start(now);
    store.commit();
    try Said.expect(dir, now, &buf, "timer\t1798113900\t0\n");
    // The other program did that: this one has to read it again.
    var panel: state_mod.Store = .init(t.allocator, dir);
    defer panel.deinit();
    try t.expect(timer(&panel, .pause, now + 60_500));
    try Said.expect(dir, now, &buf, "paused\t240\n");
    try t.expect(timer(&panel, .pause, now + 90_000));
    try Said.expect(dir, now, &buf, "paused\t240\n");
    try t.expect(timer(&panel, .more, now + 90_000));
    try Said.expect(dir, now, &buf, "paused\t300\n");
    try t.expect(timer(&panel, .go, now + 100_000));
    try Said.expect(dir, now, &buf, "timer\t1798114000\t500\n");
    try t.expect(timer(&panel, .more, now + 110_000));
    try Said.expect(dir, now, &buf, "timer\t1798114060\t500\n");
    // It is over and rings: nothing is changed under it.
    try t.expect(timer(&panel, .stop, now + 500_000));
    try t.expect(panel.state.timer.due(now + 500_000));
    try t.expect(timer(&panel, .stop, now + 120_000));
    try Said.expect(dir, now, &buf, "");
    try t.expect(panel.state.timer.all == 5 * 60_000 and panel.state.timer.left == 5 * 60_000);
}
