//! The fourth page: each lap is a step, as high as the lap was long.

const std = @import("std");
const zui = @import("zui");
const look = @import("look.zig");
const words = @import("words.zig");
const glow = @import("glow.zig");
const view_mod = @import("view.zig");
const state_mod = @import("state.zig");

const Body = view_mod.Body;
const put = look.put;
const style = look.style;

pub fn view(b: *Body) void {
    const ui = b.ui;
    const app = b.app;
    const pal = b.pal;
    const w = &app.state().watch;
    const at = w.at(app.wall);
    const going = w.since != 0;
    const laps = w.laps.all();

    var b1: [16]u8 = undefined;
    var b2: [16]u8 = undefined;
    var b3: [32]u8 = undefined;
    const go = b.button("go", if (going) "Stop" else "Start", b.right, b.y + 15, .{ .solid = true, .wide = 74 });
    if (go.hit) app.startWatch();
    const idle = !going and at == 0;
    if (b.button("lap", if (going or idle) "Lap" else "Reset", go.left - 8, b.y + 15, .{ .wide = 74, .off = idle or (going and laps.len == state_mod.max_laps) }).hit) app.lap();
    const small = if (laps.len > 0) std.fmt.bufPrint(&b3, "{d} lap{s}", .{ laps.len, if (laps.len == 1) "" else "s" }) catch "" else if (idle) "Ready" else "Press Lap to mark a round.";
    // Out of sight it stands still.
    if (going and b.shows(73)) ui.request(.frame);
    b.digits(words.passed(at, &b1), words.hundredths(at, &b2), small, true);

    var low: i64 = std.math.maxInt(i64);
    var most: i64 = 0;
    for (laps) |l| {
        low = @min(low, l);
        most = @max(most, l);
    }
    b.y += 6;
    // The last ones, when there are more than fit.
    const shown = laps[laps.len -| 60..];
    var pic: glow.Picture = .{ .width = 0, .height = 0, .scale = 1, .light = false, .steps = @intCast(@max(1, shown.len)), .base = 34 };
    if (shown.len == 0) pic.all[0] = 0.12;
    for (shown, 0..) |l, i| {
        const part = if (most == low) 0.6 else @as(f32, @floatFromInt(l - low)) / @as(f32, @floatFromInt(most - low));
        pic.all[i] = 0.3 + 0.46 * part;
        pic.one[i] = @max(0, pic.all[i] - 0.42) * 1.2;
    }
    _ = b.picture(&pic, 206);

    b.y += 10;
    var i = laps.len;
    while (i > 0) {
        i -= 1;
        defer b.y += 40;
        if (!b.shows(40)) continue;
        const mid = b.y + 20;
        b.rule("lap", i, i + 1 == laps.len);
        const name = std.fmt.bufPrint(&b3, "Lap {d}", .{i + 1}) catch "";
        const wide = put(ui, style(.medium, 13.5), name, b.x, mid, .left, null, pal.ink);
        const l = laps[i];
        if (laps.len > 2 and most > low and (l == low or l == most)) _ = put(ui, style(.text, 12), if (l == low) "Fastest" else "Slowest", b.x + wide + 10, mid, .left, null, if (l == low) pal.good else pal.sub);
        const small_w = put(ui, style(.medium, 11), words.hundredths(l, &b2), b.right, mid + 1.2, .right, null, pal.sub);
        _ = put(ui, style(.medium, 15), words.passed(l, &b1), b.right - small_w, mid, .right, null, pal.ink);
    }
}
