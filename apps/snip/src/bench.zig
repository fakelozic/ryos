//! How long the pictures take while an area is pulled over the whole screen, and how much of it is painted for each:
//! `zig build bench -Doptimize=safe`. A screen with 144 pictures a second leaves 6.9 ms, and the window program needs some of it.

const std = @import("std");
const zui = @import("zui");
const scenes = @import("scenes.zig");
const view_mod = @import("view.zig");
const Play = scenes.Play;
const sys = zui.os.sys;

fn draw(ui: *zui.Ui, p: *Play) void {
    p.app.dirty = false;
    view_mod.view(ui, p.app);
}

fn pulls(name: []const u8, p: *Play) anyerror!void {
    var times: [288]u64 = undefined;
    var parts: [288]u64 = undefined;
    p.hand.press(p.app, &p.h.ui, 60, 60, p.h.now);
    // The dark comes first.
    try p.move(64, 64);
    for (&times, &parts, 0..) |*time, *part, i| {
        // There and back, a second each.
        const far: f32 = @floatFromInt(if (i < 144) i + 1 else 288 - i);
        p.h.now += std.time.ns_per_s / 144;
        p.hand.move(p.app, &p.h.ui, 60 + far * 8, 60 + far * 4.9, p.h.now);
        p.h.ui.refresh();
        const from = sys.monoNs();
        const out = try p.h.frame(draw, p);
        time.* = sys.monoNs() - from;
        part.* = 0;
        for (out.damage.items()) |r| part.* += r.area();
    }
    std.mem.sort(u64, &times, {}, std.sort.asc(u64));
    std.mem.sort(u64, &parts, {}, std.sort.asc(u64));
    std.debug.print("{s}: usual {d:.2} ms, 95 of 100 under {d:.2}, worst {d:.2}; painted: usual {d} of {d} pixels, 95 of 100 under {d}\n", .{
        name, ms(times[144]), ms(times[273]), ms(times[287]), parts[144], p.h.pixels.len, parts[273],
    });
}
fn ms(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_ms;
}

pub fn main() !void {
    for ([_]u32{ 120, 225, 324 }) |scale| {
        const s: scenes.Scene = .{ .name = "pull", .scale = scale, .run = struct {
            fn f(_: *Play) !void {}
        }.f };
        var b: [32]u8 = undefined;
        try scenes.play(std.heap.c_allocator, &s, false, try std.fmt.bufPrint(&b, "{d} x {d}", .{ scenes.units[0] * scale / 120, scenes.units[1] * scale / 120 }), pulls);
    }
}
