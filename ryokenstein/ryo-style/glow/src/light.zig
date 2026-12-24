//! The design's light: blue with the warm colour low in it, breaking into fine grain, clear where there is
//! none, and one crisp white line of steps on top. From the prototype's `glow.js`.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const App = @import("app.zig").App;
const Rect = zui.draw.Rect;
const Color = zui.draw.Color;

pub const Options = struct { base: f32, top: f32, side: f32 };

pub const Painter = struct {
    pixels: []u32 = &.{},
    shows: u64 = 0,

    pub fn deinit(p: *Painter, gpa: std.mem.Allocator) void {
        gpa.free(p.pixels);
    }
};

fn grain(x: u32, y: u32) f32 {
    var v = x *% 0x9e3779b1 +% y *% 0x85ebca77;
    v ^= v >> 15;
    v *%= 0x2c1b3c6d;
    v ^= v >> 12;
    v *%= 0x297a2d39;
    v ^= v >> 15;
    return @as(f32, @floatFromInt(v >> 8)) / 16777216;
}

/// `all`: how high the light reaches, 0 to 1, for each step. The warm part is less than half of it.
pub fn draw(ui: *zui.Ui, app: *App, painter: *Painter, name: []const u8, r: Rect, all: []const f32, o: Options) void {
    const d = ui.info.scale.factor();
    const on = r.snap(ui.info.scale);
    const w: usize = on.width();
    const h: usize = on.height();
    if (w == 0 or h == 0) return;
    const pal = &app.pal;
    var print: std.hash.Wyhash = .init(3);
    print.update(std.mem.sliceAsBytes(all));
    print.update(std.mem.asBytes(&[_]f32{ d, @floatFromInt(w), @floatFromInt(h), o.base, o.top, o.side }));
    print.update(std.mem.asBytes(&[_]u32{ pal.light_blue.pixel(), pal.light_deep.pixel(), pal.light_warm.pixel(), @intFromBool(pal.light) }));
    const shows = print.final() | 1;
    if (shows != painter.shows) {
        if (painter.pixels.len != w * h) {
            app.gpa.free(painter.pixels);
            painter.pixels = &.{};
            painter.pixels = app.gpa.alloc(u32, w * h) catch |e| return ui.fail(e);
        }
        paint(painter.pixels, w, h, d, all, o, pal);
        painter.shows = shows;
    }
    kit.element(ui, name);
    ui.list.image(.{ .rect = r, .image = .{ .pixels = painter.pixels, .width = @intCast(w), .height = @intCast(h), .id = shows } }) catch |e| ui.fail(e);
}

fn rgb(c: Color) [3]f32 {
    return .{ c.r * 255, c.g * 255, c.b * 255 };
}

fn paint(out: []u32, w: usize, h: usize, d: f32, all: []const f32, o: Options, pal: anytype) void {
    const wide = @as(f32, @floatFromInt(w)) / d;
    const span = @as(f32, @floatFromInt(h)) / d - o.base - o.top;
    const n: f32 = @floatFromInt(all.len);
    const blue = rgb(pal.light_blue);
    const deep = rgb(pal.light_deep);
    const warm = rgb(pal.light_warm);
    const dark: f32 = if (pal.light) 0.9 else 0.64;
    const low: f32 = if (pal.light) 0.56 else 0.22;
    @memset(out, 0);
    for (0..w) |px| {
        const x = @as(f32, @floatFromInt(px)) / d;
        const t = std.math.clamp((x - o.side) / (wide - 2 * o.side), 0, 1);
        const v = @max(0, all[@min(all.len - 1, @as(usize, @intFromFloat(t * n)))]);
        const a = v * span;
        const b = v * 0.42 * span;
        const rise = 16 + 22 * @min(1, a / span * 1.7);
        const edge = std.math.clamp((x - 3) / (o.side + wide * 0.04), 0, 1) * std.math.clamp((wide - 3 - x) / (o.side + wide * 0.02), 0, 1);
        const weak = 0.72 + 0.28 * @min(1, a / 48);
        for (0..h) |py| {
            const down = @as(f32, @floatFromInt(py)) / d;
            const y = span + o.top - down;
            if (y < -25) break;
            const over = @max(0, (y - a) / rise);
            if (over > 1.95) continue;
            const f = @sqrt(@min(1, (y + 25) / (36 + @min(57, a * 0.58))));
            var al = @min(1, down / 18) * weak * @exp(-1.45 * over * over) * f * @sqrt(f) * edge;
            al = al * al * (3 - 2 * al);
            if (al < 0.003) continue;
            const g = grain(@intCast(px), @intCast(py));
            const q = 0.42 * al + 0.58 * std.math.clamp((al * 1.42 - g) / 0.42, 0, 1);
            const m = @min(1, b / 8) / (1 + @exp((y - b) / (5.5 + @min(6, b * 0.1))));
            const off = (y - (a + b) * 0.49) / (12 + 0.34 * @abs(a - b));
            const middle = @exp(-off * off) * @min(1, a / 62) * dark;
            const pale = @min(1, over) * 0.36 + @max(0, 1 - y / (b * 0.6 + 7)) * low * m;
            var pixel: u32 = @intFromFloat(q * 255 + 0.5);
            for (0..3) |k| {
                var c = blue[k] + (warm[k] - blue[k]) * m;
                c += (deep[k] - c) * middle;
                c += (255 - c) * pale;
                pixel = pixel << 8 | @as(u32, @intFromFloat(std.math.clamp(c + (g - 0.5) * 39, 0, 255) * q + 0.5));
            }
            out[py * w + px] = pixel;
        }
    }
    line(out, w, h, d, all, o, span, wide);
}

/// One white line, a step for each value. Its level parts lie on the middles of pixels, so they are crisp.
fn line(out: []u32, w: usize, h: usize, d: f32, all: []const f32, o: Options, span: f32, wide: f32) void {
    const half = 0.8 * d;
    const step = (wide - 2 * o.side) / @as(f32, @floatFromInt(all.len));
    var before: ?f32 = null;
    for (all, 0..) |v, i| {
        const x0 = (o.side + step * @as(f32, @floatFromInt(i))) * d;
        const x1 = (o.side + step * @as(f32, @floatFromInt(i + 1))) * d;
        const y = @floor(std.math.clamp(span + o.top - v * span, 1, span + o.top) * d) + 0.5;
        // The upright part ends at the level ones' edges, and they meet at its middle.
        const up = before != null and before.? != y;
        stroke(out, w, h, x0 + if (up) half else 0, x1 + if (i + 1 < all.len and all[i + 1] != v) -half else 0, y - half, y + half);
        if (up) stroke(out, w, h, x0 - half, x0 + half, @min(before.?, y) - half, @max(before.?, y) + half);
        before = y;
    }
}
/// White over the pixels, as much as it covers of each.
fn stroke(out: []u32, w: usize, h: usize, x0: f32, x1: f32, y0: f32, y1: f32) void {
    if (x1 <= x0 or y1 <= y0) return;
    const right = @min(w, @as(usize, @intFromFloat(@ceil(@max(0, x1)))));
    const low = @min(h, @as(usize, @intFromFloat(@ceil(@max(0, y1)))));
    for (@intFromFloat(@max(0, y0))..low) |y| {
        const tall = covered(y, y0, y1);
        for (@intFromFloat(@max(0, x0))..right) |x| {
            const a: u32 = @intFromFloat(@round(tall * covered(x, x0, x1) * 256));
            const p = &out[y * w + x];
            var pixel: u32 = 0;
            for ([_]u5{ 24, 16, 8, 0 }) |k| {
                const was = p.* >> k & 0xff;
                pixel |= (was + ((255 - was) * a >> 8)) << k;
            }
            p.* = pixel;
        }
    }
}
fn covered(at: usize, from: f32, to: f32) f32 {
    const p: f32 = @floatFromInt(at);
    return std.math.clamp(@min(p + 1, to) - @max(p, from), 0, 1);
}
