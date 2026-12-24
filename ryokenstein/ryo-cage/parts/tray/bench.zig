//! How long it takes from an app that says something to whoever shows it, with the real part between them and only
//! the apps and the bus pretend: `zig build bench-tray -Doptimize=safe`.

const std = @import("std");
const zui = @import("zui");
const tray = @import("tray");
const sys = zui.os.sys;

const gpa = std.heap.c_allocator;
var stage: tray.pretend.Stage = undefined;

/// Reads what was said until `what` came so often.
fn hear(c: *tray.Client, what: std.meta.Tag(tray.Said), times: usize) !tray.Item {
    var first: tray.Item = .{ .number = 0, .app = "", .known = false };
    var n: usize = 0;
    var still: usize = 0;
    while (n < times) {
        still += 1;
        while (c.next(0)) |event| if (event == .said) {
            still = 0;
            if (event.said == .item and first.number == 0) first = .{ .number = event.said.item.number, .icon_points = event.said.item.icon_points, .app = "", .known = false };
            if (event.said == what) n += 1;
        };
        if (try stage.turn()) still = 0;
        if (still > 100) return error.NothingCame;
    }
    return first;
}

fn say(what: []const u8, began: u64, rounds: u64) void {
    std.debug.print("{s}: {d} µs\n", .{ what, (sys.monoNs() - began) / rounds / 1000 });
}

pub fn main() !void {
    const s = &stage;
    try s.init();
    defer s.deinit();
    var c: tray.Client = try .init(gpa, s.env(), "tray");
    defer c.deinit();
    _ = try hear(&c, .done, 1);
    try s.register(":1.30", ":1.30");
    var item = try hear(&c, .done, 1);

    const rounds = 1000;
    var began = sys.monoNs();
    for (0..rounds) |i| {
        s.title = if (i % 2 == 0) "one" else "another";
        try s.says(":1.30", "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewTitle");
        s.now += std.time.ns_per_s;
        item = try hear(&c, .done, 1);
    }
    say("an app says something new, and it is asked, read and told", began, rounds);

    began = sys.monoNs();
    for (0..rounds) |_| {
        if (!c.ask(tray.Asked{ .picture = .{ .id = item.icon_points } })) return error.Broken;
        _ = try hear(&c, .picture, 1);
    }
    say("its picture, 22 points wide", began, rounds);

    began = sys.monoNs();
    for (0..rounds) |_| {
        if (!c.ask(tray.Asked{ .menu = .{ .item = item.number, .x = 0, .y = 0 } })) return error.Broken;
        _ = try hear(&c, .menu, 1);
        if (!c.ask(tray.Asked{ .closed = .{ .item = item.number } })) return error.Broken;
    }
    say("its menu opened and closed", began, rounds);

    // As many as there may be.
    var names: [tray.most - 1][8]u8 = undefined;
    for (&names, 0..) |*n, i| try s.register(try std.fmt.bufPrint(n, ":1.{d:0>5}", .{i + 100}), "/pretend/item");
    s.now += std.time.ns_per_s;
    while (try s.turn()) {}
    began = sys.monoNs();
    for (0..rounds) |_| {
        var late: tray.Client = try .init(gpa, s.env(), "tray");
        defer late.deinit();
        _ = try hear(&late, .done, 1);
    }
    say("somebody new comes and hears of 32 apps", began, rounds);
}
