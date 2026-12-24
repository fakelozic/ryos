//! Whether what should sit in the middle of something does, measured in the pixels drawn: each
//! key's label in its circle, each mode switch label in its place, and the top row's heading
//! and look button swatch on the row's middle. The ink is found against
//! the colour around it: a pixel counts when it is at least half as far from that colour as the
//! farthest one, which puts an edge within half a device pixel. At scale 2 that is a quarter of
//! a logical pixel.

const std = @import("std");
const zui = @import("zui");
const screen = @import("screen.zig");
const scenes = @import("scenes.zig");
const fonts_mod = @import("fonts.zig");
const label_mod = @import("label.zig");

const Harness = zui.ui.testing.Harness;
const Rect = zui.draw.Rect;

/// How far a label's ink middle is from where it should be, in logical pixels (+x right, +y
/// down). Across, that is its place's middle. Down, it is where `label.place` puts the ink:
/// digits and capitals share a baseline, so "7" and "AC" are centred by their cap band.
pub const Off = struct { name: []const u8, dx: f32, dy: f32 };

/// Where `label`'s ink middle should be, down from its place's middle.
fn expectedDy(fonts: *const zui.text.Fonts, l: label_mod.Label) f32 {
    const t = switch (l) {
        .text => |t| t,
        .back => return 0,
    };
    const p = label_mod.place(fonts, t.style, t.words);
    const ink = zui.text.ink(fonts, t.style, t.words) orelse return 0;
    return p.baseline + (ink.top + ink.bottom) / 2;
}

fn channels(px: u32) [3]i32 {
    return .{ @intCast(px >> 16 & 0xff), @intCast(px >> 8 & 0xff), @intCast(px & 0xff) };
}

fn distance(a: u32, b: u32) i32 {
    const x = channels(a);
    const y = channels(b);
    var d: i32 = 0;
    for (x, y) |p, q| d = @max(d, @as(i32, @intCast(@abs(p - q))));
    return d;
}

/// The middle of the ink in `r` (logical; with `round`, only the disc inside it, cut to 0.85 of
/// its radius to keep the circle's own edge out), against the pixel at `plain` (logical).
pub fn inkMiddle(h: *const Harness, r: Rect, round: bool, plain: [2]f32) ?[2]f32 {
    const k = h.scale.factor();
    const bg = h.pixel(@intFromFloat(plain[0] * k), @intFromFloat(plain[1] * k));
    const x0: usize = @intFromFloat(@max(@floor(r.x * k), 0));
    const y0: usize = @intFromFloat(@max(@floor(r.y * k), 0));
    const x1: usize = @min(@as(usize, @intFromFloat(@ceil(r.right() * k))), h.width);
    const y1: usize = @min(@as(usize, @intFromFloat(@ceil(r.bottom() * k))), h.height);
    const cx = (r.x + r.w / 2) * k;
    const cy = (r.y + r.h / 2) * k;
    const reach = 0.85 * r.w / 2 * k;
    const Inside = struct {
        fn at(x: usize, y: usize, c: [2]f32, far: f32, disc: bool) bool {
            if (!disc) return true;
            const dx = @as(f32, @floatFromInt(x)) + 0.5 - c[0];
            const dy = @as(f32, @floatFromInt(y)) + 0.5 - c[1];
            return dx * dx + dy * dy <= far * far;
        }
    };
    var most: i32 = 0;
    for (y0..y1) |y| for (x0..x1) |x| {
        if (Inside.at(x, y, .{ cx, cy }, reach, round)) most = @max(most, distance(h.pixel(x, y), bg));
    };
    if (most < 40) return null;
    var box: ?[4]usize = null;
    for (y0..y1) |y| for (x0..x1) |x| {
        if (!Inside.at(x, y, .{ cx, cy }, reach, round)) continue;
        if (distance(h.pixel(x, y), bg) * 2 < most) continue;
        if (box) |*b| {
            b[0] = @min(b[0], x);
            b[1] = @min(b[1], y);
            b[2] = @max(b[2], x + 1);
            b[3] = @max(b[3], y + 1);
        } else box = .{ x, y, x + 1, y + 1 };
    };
    const b = box orelse return null;
    return .{
        @as(f32, @floatFromInt(b[0] + b[2])) / 2 / k,
        @as(f32, @floatFromInt(b[1] + b[3])) / 2 / k,
    };
}

/// Every shown key's label, the mode switch's labels, and the top row (HISTORY down only: it
/// starts at the left), measured in the harness's last frame.
pub fn measure(h: *const Harness, app: *const screen.App, out: []Off) []Off {
    const g = app.geo.?;
    const fonts = h.ui.fonts;
    var n: usize = 0;
    for (screen.keys, 0..) |key, i| {
        if (!g.shows(i) or n == out.len) continue;
        // The circle as it shows, its edges on whole device pixels: at 1× a 48 px circle at
        // x = 219.5 is drawn from 220.
        const f = g.face(i).snapped(h.scale);
        const plain = .{ f.x + f.w / 2 - 0.72 * f.w / 2, f.y + f.h / 2 };
        const m = inkMiddle(h, f, true, plain) orelse continue;
        const l = screen.labelOf(i, app.saved.settings.look, g.d);
        const want = expectedDy(fonts, l);
        // ⌫ is centred by its weight: its box sits that much left (`label.tag_lean`).
        const want_x: f32 = switch (l) {
            .back => |size| -label_mod.tag_lean * size / 24,
            .text => 0,
        };
        out[n] = .{ .name = if (key.back) "⌫" else key.words, .dx = m[0] - (f.x + f.w / 2) - want_x, .dy = m[1] - (f.y + f.h / 2) - want };
        n += 1;
    }
    for (app.switch_rects[1..], [2][]const u8{ "Basic", "Science" }) |r, name| {
        if (n == out.len or r.w == 0) continue;
        const m = inkMiddle(h, r, false, .{ r.x + 3, r.y + r.h / 2 }) orelse continue;
        out[n] = .{ .name = name, .dx = m[0] - (r.x + r.w / 2), .dy = m[1] - g.head_mid };
        n += 1;
    }
    // HISTORY is all capitals, so its ink is its cap band (O and S overshoot both ways).
    const head: Rect = .{ .x = g.tape.x + 12, .y = g.head_mid - 10, .w = g.look_btn.x - 4 - (g.tape.x + 12), .h = 20 };
    if (n < out.len) if (inkMiddle(h, head, false, .{ g.tape.x + 4, g.head_mid })) |m| {
        out[n] = .{ .name = "HISTORY", .dx = 0, .dy = m[1] - g.head_mid };
        n += 1;
    };
    const b = g.look_btn;
    if (n < out.len) if (inkMiddle(h, b, false, .{ b.x + 1, b.y + 1 })) |m| {
        out[n] = .{ .name = "swatch", .dx = m[0] - (b.x + b.w / 2), .dy = m[1] - g.head_mid };
        n += 1;
    };
    return out[0..n];
}

/// Plays the scenes that show every key in both looks at scale 2, and prints how far each label
/// is from its middle (all of them with `all`, else only those past `limit`). Returns the
/// largest offset.
pub fn report(gpa: std.mem.Allocator, fonts: *const zui.text.Fonts, all: bool, limit: f32, scale: zui.draw.Scale) !f32 {
    var worst: f32 = 0;
    const which = [_]scenes.Scene{
        .{ .name = "basic quiet dark", .scale = scale },
        .{ .name = "basic dot dark", .look = .dot, .scale = scale },
        .{ .name = "basic glow dark", .look = .glow, .scale = scale },
        .{ .name = "science quiet light", .keys = .science, .dark = false, .scale = scale },
        .{ .name = "science dot light", .keys = .science, .look = .dot, .dark = false, .scale = scale },
    };
    for (which) |scene| {
        var h: Harness = undefined;
        var app: screen.App = undefined;
        try scenes.play(gpa, scene, &h, fonts, &app);
        defer h.deinit();
        defer app.deinit();
        var buf: [64]Off = undefined;
        for (measure(&h, &app, &buf)) |o| {
            const far = @max(@abs(o.dx), @abs(o.dy));
            worst = @max(worst, far);
            if (all or far > limit) std.debug.print("{s:<22} {s:<8} dx {d:>6.2}  dy {d:>6.2}\n", .{ scene.name, o.name, o.dx, o.dy });
        }
    }
    return worst;
}

/// How far off a label may be: a device pixel, half a logical one at scale 2. The ink's edges are
/// found to half a device pixel on each side, and zui draws letters a whole number of pixels tall
/// (`text.Grid`), so a label's middle can be up to half a pixel from its outline's: Glow's "."
/// is the furthest. At 100 % that puts more labels in the middle than before, not fewer.
pub const tolerance = 0.5;

test "every key's label, switch label and the top row sit where they should, to the pixels drawn" {
    const fonts = fonts_mod.forTests();
    const worst = try report(std.testing.allocator, &fonts, false, tolerance, .whole(2));
    try std.testing.expect(worst <= tolerance);
}
