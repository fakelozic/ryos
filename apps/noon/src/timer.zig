//! The third page: a ramp of light that runs out.

const std = @import("std");
const zui = @import("zui");
const look = @import("look.zig");
const words = @import("words.zig");
const glow = @import("glow.zig");
const civil = @import("civil.zig");
const view_mod = @import("view.zig");

const Body = view_mod.Body;
const Rect = zui.draw.Rect;
const put = look.put;
const style = look.style;

const lengths = [_]i64{ 1, 5, 10, 15, 25, 45, 60 };

pub fn view(b: *Body) void {
    const ui = b.ui;
    const app = b.app;
    const pal = b.pal;
    const t = &app.state().timer;
    const left = t.leftAt(app.wall);
    const going = t.end != 0;
    const fresh = !going and t.left == t.span and t.span == t.all;
    const up = t.due(app.wall);

    var b1: [16]u8 = undefined;
    var b2: [16]u8 = undefined;
    var b3: [48]u8 = undefined;
    const go = b.button("go", if (up) "Stop" else if (going) "Pause" else "Start", b.right, b.y + 15, .{ .solid = true, .wide = 74 });
    if (go.hit) if (up) app.resetTimer() else app.startTimer();
    if (b.button("over", "Start over", go.left - 8, b.y + 15, .{ .off = fresh or up }).hit) app.resetTimer();
    const small = if (up) "Time is up" else if (going) blk: {
        const m = civil.secondOf(app.home.local(@divFloor(t.end, 1000))) / 60;
        break :blk std.fmt.bufPrint(&b3, "Rings at {s}", .{words.clock(m / 60, m % 60, app.twelve(), &b2)}) catch "";
    } else if (fresh) "Ready" else "Paused";
    b.digits(words.left(left, &b1), "", small, false);

    b.y += 6;
    const steps = 60;
    var pic: glow.Picture = .{ .width = 0, .height = 0, .scale = 1, .light = false, .steps = steps, .base = 34 };
    for (0..steps) |i| {
        const at = (@as(f32, @floatFromInt(i)) + 0.5) / steps;
        pic.all[i] = 0.24 + 0.62 * at;
        pic.one[i] = pic.all[i] * @max(0, at - 0.35) * 1.05;
    }
    const part = @as(f32, @floatFromInt(left)) / @as(f32, @floatFromInt(t.span));
    // It goes back a pixel at a time.
    const across = (b.right - b.x) * ui.info.scale.factor();
    const pixels = @round(part * across);
    if (part < 1) pic.until = pixels / across;
    _ = b.picture(&pic, 206);
    if (going and !up) {
        // Again when the digits change or the light is a pixel shorter, whichever is first.
        const digit = @mod(left - 1, 1000) + 1;
        const pixel = left - @as(i64, @trunc(@max(0, pixels - 0.5) / across * @as(f32, @floatFromInt(t.span))));
        const wait: u64 = @intCast(std.math.clamp(@min(digit, pixel), 1, 1000));
        ui.request(.{ .at = ui.time() + wait * std.time.ns_per_ms });
    }

    b.y += 10;
    const room = b.right - b.x;
    const in_row: usize = if (room < 7 * 66 + 6 * 6) 4 else 7;
    const n: f32 = @floatFromInt(in_row);
    const w = (room - 6 * (n - 1)) / n;
    for (lengths, 0..) |m, i| {
        const r: Rect = .{ .x = b.x + (w + 6) * @as(f32, @floatFromInt(i % in_row)), .y = b.y + 42 * @as(f32, @floatFromInt(i / in_row)), .w = w, .h = 36 };
        const h = b.touch("length", @intCast(m), r);
        if (h.hit) app.setTimer(m * 60_000);
        const on = t.all == m * 60_000;
        look.elementN(ui, "length", @intCast(m));
        look.box(ui, r, .{ .radius = 8, .fill = if (on) (if (h.over) pal.ink.withAlpha(0.9) else pal.ink) else if (h.held) pal.track else if (h.over) pal.elev else pal.flat });
        _ = put(ui, style(.text, 12.5), words.length(m * 60_000, &b1), r.x + w / 2, r.y + 18, .middle, null, if (on) pal.bg else if (h.over) pal.ink else pal.txt);
    }
    b.y += 42 * @as(f32, @floatFromInt((lengths.len + in_row - 1) / in_row)) - 6 + 18;

    b.rule("another", 0, false);
    const mid = b.y + 27;
    const more = b.button("more", "+", b.right, mid, .{ .wide = 38 });
    if (more.hit) app.stepTimer(true);
    const less = b.button("less", "−", more.left - 8, mid, .{ .wide = 38, .off = up });
    if (less.hit) app.stepTimer(false);
    look.element(ui, "another words");
    _ = put(ui, style(.medium, 13.5), if (up) "Not done yet?" else if (fresh) "Another length" else "Change what is left", b.x, mid - 9, .left, less.left - 16 - b.x, pal.ink);
    _ = put(ui, style(.text, 12), if (up) "Add one minute" else "One minute more or less", b.x, mid + 9.5, .left, less.left - 16 - b.x, pal.sub);
    b.y += 54;
}
