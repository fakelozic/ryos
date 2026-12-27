//! What the panel shows of the clock beside the calendar, for `noon --next`: the cities somebody chose, the next alarm
//! and a timer that runs. A line for each, its parts between tabs:
//!
//!     city   SECONDS-FROM-UTC   NAME
//!     alarm  SECONDS-SINCE-1970 NAME
//!     timer  SECONDS-SINCE-1970
//!
//! It only reads. Who never opened the clock chose nothing, and gets nothing.

const std = @import("std");
const zui = @import("zui");
const state_mod = @import("state.zig");
const cities = @import("cities.zig");
const Zone = @import("zone.zig").Zone;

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
    if (s.timer.end > now * 1000) try w.print("timer\t{d}\n", .{@divFloor(s.timer.end + 999, 1000)});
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
    try t.expectEqualStrings("city\t32400\tTokyo\ncity\t-18000\tNew York\nalarm\t1798126200\tTeanow\ntimer\t1798113631\n", w.buffered());
}
