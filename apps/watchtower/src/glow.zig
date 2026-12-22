//! The picture of the last minute: a soft glow that breaks into fine grain. Its height is
//! everything together, the pink low in it is the one app you look at, and a thin white line
//! steps once a second. It is painted here into pixels of its own, only when it has changed.

const std = @import("std");

/// Seconds across.
pub const seconds = 60;
/// Room under the picture for the words, above it, and at its sides: logical pixels.
pub const base = 46;
pub const top = 18;
pub const side = 28;

const n = 8;
const V = @Vector(n, f32);
const U = @Vector(n, u32);

pub const Picture = struct {
    width: u32,
    height: u32,
    scale: f32,
    dark: bool,
    /// 0 to 1 for each second, the oldest first: everything together, and the one app.
    all: [seconds]f32,
    one: [seconds]f32,
    /// How many of the first seconds there is nothing known about.
    blank: u32 = 0,
    /// How far the picture still has to slide left, device pixels.
    shift: f32 = 0,
};

const Ink = struct { paper: [3]f32, blue: [3]f32, pale: [3]f32, core: [3]f32, fire: [3]f32, peach: [3]f32, low: f32, deep: f32 };

const light_ink: Ink = .{
    .paper = .{ 238, 240, 244 },
    .blue = .{ 38, 58, 214 },
    .pale = .{ 132, 146, 240 },
    .core = .{ 12, 16, 52 },
    .fire = .{ 246, 38, 134 },
    .peach = .{ 255, 178, 206 },
    .low = 0.95,
    .deep = 0.86,
};
const dark_ink: Ink = .{
    .paper = .{ 17, 19, 25 },
    .blue = .{ 72, 88, 255 },
    .pale = .{ 58, 66, 170 },
    .core = .{ 24, 18, 74 },
    .fire = .{ 255, 56, 148 },
    .peach = .{ 206, 70, 150 },
    .low = 0.6,
    .deep = 0.55,
};

pub const Painter = struct {
    gpa: std.mem.Allocator,
    pixels: []u32 = &.{},
    /// What each column needs, one after the other.
    columns: []align(64) f32 = &.{},

    const parts = 10;

    pub fn deinit(p: *Painter) void {
        p.gpa.free(p.pixels);
        p.gpa.free(p.columns);
    }

    /// Paints into `pixels`, `width` × `height` of them, every one solid.
    pub fn paint(p: *Painter, pic: *const Picture) error{OutOfMemory}!void {
        const w = pic.width;
        const h = pic.height;
        if (w == 0 or h == 0) return;
        if (p.pixels.len != w * h) {
            p.gpa.free(p.pixels);
            p.pixels = &.{};
            p.pixels = try p.gpa.alloc(u32, w * h);
        }
        const stride = std.mem.alignForward(usize, w, n);
        if (p.columns.len != stride * parts) {
            p.gpa.free(p.columns);
            p.columns = &.{};
            p.columns = try p.gpa.alignedAlloc(f32, .@"64", stride * parts);
        }
        const d = pic.scale;
        const col = struct {
            all: []f32,
            one: []f32,
            /// 1 / how far it fades above.
            rise: []f32,
            /// Where it starts to thin out under the line, as 1 / its length.
            under: []f32,
            /// Weaker at the sides and where little happens.
            edge: []f32,
            pink: []f32,
            middle: []f32,
            seam: []f32,
            deep: []f32,
            low: []f32,
        };
        var c: col = undefined;
        inline for (@typeInfo(col).@"struct".field_names, 0..) |name, i| @field(c, name) = p.columns[i * stride ..][0..stride];

        const wf: f32 = @floatFromInt(w);
        const span = @as(f32, @floatFromInt(h)) - (base + top) * d;
        const x0 = side * d;
        const x1 = wf - side * d;
        const step = (x1 - x0) / seconds;
        const slide = pic.shift / step;
        const raw_all = c.rise;
        const raw_one = c.under;
        for (0..stride) |x| {
            const at = (@as(f32, @floatFromInt(x)) + 0.5 - x0) / step - slide;
            const i: usize = @intFromFloat(std.math.clamp(@floor(at), 0, seconds - 1));
            raw_all[x] = @min(1, pic.all[i]) * span;
            raw_one[x] = @min(1, pic.one[i]) * span;
        }
        blur(raw_all, c.all, 13 * d);
        blur(raw_one, c.one, 15 * d);
        const ink: *const Ink = if (pic.dark) &dark_ink else &light_ink;
        // In a low picture the glow is tighter.
        const v_d = d * std.math.clamp(span / (198 * d), 0.4, 1);
        const up = 30 * v_d;
        const down = 20 * v_d;
        var highest: f32 = 0;
        // Before the first second there is nothing, not a glow of nothing.
        const from_x = x0 + @as(f32, @floatFromInt(pic.blank)) * step + pic.shift - 18 * d;
        for (0..stride) |x| {
            const xf = @as(f32, @floatFromInt(x)) + 0.5;
            const t = c.all[x];
            const s = c.one[x];
            const part = t / span;
            // It has faded before the picture's top edge.
            const rise = @min(up * (0.55 + 0.75 * @min(1, part * 1.4)), (span + top * d - t) / 1.6);
            highest = @max(highest, t + rise * 2.4);
            c.rise[x] = 1 / rise;
            c.under[x] = 1 / (down + t * 0.42 + 14 * v_d);
            c.edge[x] = smooth((xf - x0 * 0.35) / (wf * 0.2)) * smooth((wf - 4 * d - xf) / (40 * d)) * (0.62 + 0.38 * @min(1, part * 2.2));
            if (pic.blank > 0) c.edge[x] *= smooth((xf - from_x) / (30 * d));
            c.pink[x] = @min(1, 0.25 + s / (9 * d));
            c.middle[x] = (s + t) * 0.5;
            c.seam[x] = 1 / (15 * v_d + 0.3 * @abs(t - s));
            c.deep[x] = @min(1, part * 1.7) * ink.deep;
            c.low[x] = 1 / (s * 0.6 + 12 * v_d);
        }

        const paper = pack3(ink.paper);
        const steep: V = @splat(1 / (15 * v_d * 0.55));
        const one: V = @splat(1);
        const nil: V = @splat(0);
        const base_px = base * d;
        for (0..h) |y| {
            const row = p.pixels[y * w ..][0..w];
            const up_here = @as(f32, @floatFromInt(h)) - base_px - @as(f32, @floatFromInt(y));
            if (up_here > highest or up_here < -down) {
                @memset(row, paper);
                continue;
            }
            const at: V = @splat(up_here);
            const reach: V = @splat(up_here + down);
            var x: usize = 0;
            while (x < w) : (x += n) {
                const t: V = c.all[x..][0..n].*;
                const s: V = c.one[x..][0..n].*;
                const rise: V = c.rise[x..][0..n].*;
                const over = @max(nil, (at - t) * rise);
                const f = @min(one, reach * @as(V, c.under[x..][0..n].*));
                const a = exp(over * over * @as(V, @splat(-1.25))) * f * f * (@as(V, @splat(3)) - f - f) * @as(V, c.edge[x..][0..n].*);
                const grain = noise(@intCast(x), @intCast(y));
                // Thin glow is a few whole grains, not a faint veil.
                const soft: V = @splat(0.38);
                var g = clamp01((a * @as(V, @splat(1.38)) - grain) / soft);
                g = g * @as(V, @splat(0.62)) + a * soft;
                g = @select(f32, a < @as(V, @splat(0.004)), nil, g);

                const pink = one / (one + exp((at - s) * steep)) * @as(V, c.pink[x..][0..n].*);
                const away = (at - @as(V, c.middle[x..][0..n].*)) * @as(V, c.seam[x..][0..n].*);
                const deep = exp(-away * away) * @as(V, c.deep[x..][0..n].*);
                const low = clamp01(one - at * @as(V, c.low[x..][0..n].*)) * @as(V, @splat(ink.low));
                const high = @min(one, over);
                const jitter = (grain - @as(V, @splat(0.5))) * @as(V, @splat(34)) * g;
                var out: U = @splat(0xff);
                inline for (0..3) |k| {
                    const fire: V = @splat(ink.fire[k]);
                    const blue: V = @splat(ink.blue[k]);
                    const warm = fire + (@as(V, @splat(ink.peach[k])) - fire) * low;
                    const cold = blue + (@as(V, @splat(ink.pale[k])) - blue) * high;
                    var v = cold + (warm - cold) * pink;
                    v += (@as(V, @splat(ink.core[k])) - v) * deep;
                    v += jitter;
                    const page: V = @splat(ink.paper[k]);
                    v = page + (v - page) * g;
                    const byte: U = @intFromFloat(@min(@as(V, @splat(255)), @max(nil, v + @as(V, @splat(0.5)))));
                    out = (out << @splat(8)) | byte;
                }
                const left = w - x;
                if (left >= n) row[x..][0..n].* = out else for (0..left) |i| {
                    row[x + i] = @as([n]u32, out)[i];
                }
            }
        }
        p.line(pic, span, x0, x1, step);
    }

    /// The crisp line: a step each second, and a little light under it.
    fn line(p: *Painter, pic: *const Picture, span: f32, x0: f32, x1: f32, step: f32) void {
        const d = pic.scale;
        const floor = @as(f32, @floatFromInt(pic.height)) - base * d;
        const thick = 1.6 * d;
        var before: ?f32 = null;
        for (0..seconds) |i| {
            if (i < pic.blank) continue;
            const v = @min(1, pic.all[i]);
            const y = floor - v * span;
            const strong = @min(1, (@as(f32, @floatFromInt(i)) + 0.8) / 16);
            const from = x0 + @as(f32, @floatFromInt(i)) * step + pic.shift;
            const to = from + step + if (i == seconds - 1) step else 0;
            const a = @max(x0, from);
            const b = @min(x1, to);
            if (from >= x0 and from <= x1) {
                const sheen = 0.34 * strong * @min(1, v * 2);
                const long: usize = @intFromFloat(46 * d);
                for (0..long) |k| {
                    const kf: f32 = @floatFromInt(k);
                    p.fill(from, y + kf, from + @max(1, 0.75 * d), y + kf + 1, sheen * (1 - kf / (46 * d)), pic);
                }
                if (before) |q| {
                    const half = thick / 2;
                    if (@abs(q - y) > thick) p.fill(from - half, @min(q, y) + half, from + half, @max(q, y) - half, strong, pic);
                }
            }
            if (b > a) p.fill(a - if (from >= x0 and before != null) thick / 2 else 0, y - thick / 2, @min(x1, b + thick / 2), y + thick / 2, strong, pic);
            before = y;
        }
    }

    /// White over a box, its edges between pixels too.
    fn fill(p: *Painter, l: f32, t: f32, r: f32, b: f32, alpha: f32, pic: *const Picture) void {
        const wf: f32 = @floatFromInt(pic.width);
        const hf: f32 = @floatFromInt(pic.height);
        const x0: usize = @intFromFloat(std.math.clamp(@floor(l), 0, wf));
        const x1: usize = @intFromFloat(std.math.clamp(@ceil(r), 0, wf));
        const y0: usize = @intFromFloat(std.math.clamp(@floor(t), 0, hf));
        const y1: usize = @intFromFloat(std.math.clamp(@ceil(b), 0, hf));
        for (y0..y1) |y| {
            const yf: f32 = @floatFromInt(y);
            const down = @min(b, yf + 1) - @max(t, yf);
            for (x0..x1) |x| {
                const xf: f32 = @floatFromInt(x);
                const k = @min(r, xf + 1) - @max(l, xf);
                const a = alpha * std.math.clamp(k * down, 0, 1);
                const to = &p.pixels[y * pic.width + x];
                var out: u32 = 0xff;
                inline for (.{ 16, 8, 0 }) |s| {
                    const v: f32 = @floatFromInt(to.* >> s & 255);
                    out = out << 8 | @as(u32, @intFromFloat(v + (255 - v) * a + 0.5));
                }
                to.* = out;
            }
        }
    }
};

/// Where the line is at `second` (0 the oldest), from the picture's top, in logical pixels.
pub fn lineY(height: f32, part: f32) f32 {
    return height - base - @min(1, part) * (height - base - top);
}

fn blur(from: []const f32, to: []f32, sigma: f32) void {
    var kernel: [256]f32 = undefined;
    const r: usize = @min(kernel.len / 2 - 1, @as(usize, @intFromFloat(@ceil(sigma * 2.4))));
    var sum: f32 = 0;
    for (0..2 * r + 1) |i| {
        const x = @as(f32, @floatFromInt(i)) - @as(f32, @floatFromInt(r));
        kernel[i] = @exp(-x * x / (2 * sigma * sigma));
        sum += kernel[i];
    }
    for (kernel[0 .. 2 * r + 1]) |*k| k.* /= sum;
    for (to, 0..) |*o, x| {
        var v: f32 = 0;
        for (kernel[0 .. 2 * r + 1], 0..) |k, i| v += k * from[@min(from.len - 1, (x + i) -| r)];
        o.* = v;
    }
}

fn smooth(v: f32) f32 {
    const x = std.math.clamp(v, 0, 1);
    return x * x * (3 - 2 * x);
}

fn clamp01(v: V) V {
    return @min(@as(V, @splat(1)), @max(@as(V, @splat(0)), v));
}

fn pack3(c: [3]f32) u32 {
    var out: u32 = 0xff;
    for (c) |v| out = out << 8 | @as(u32, @intFromFloat(v));
    return out;
}

/// e^v, to about a thousandth: colours need no more.
fn exp(v: V) V {
    const x = @max(@as(V, @splat(-80)), @min(@as(V, @splat(80)), v)) * @as(V, @splat(std.math.log2e));
    const whole = @floor(x);
    const part = x - whole;
    const p = @as(V, @splat(1)) + part * (@as(V, @splat(0.695556)) + part * (@as(V, @splat(0.226173)) + part * @as(V, @splat(0.0781455))));
    const bits: U = @intCast(@as(@Vector(n, i32), @intFromFloat(whole)) + @as(@Vector(n, i32), @splat(127)));
    return p * @as(V, @bitCast(bits << @splat(23)));
}

/// The grain at eight pixels from (x, y), 0 to 1: always the same there, so it stands still while
/// the glow slides under it.
fn noise(x: u32, y: u32) V {
    const steps: U = std.simd.iota(u32, n);
    var v = (@as(U, @splat(x)) + steps) *% @as(U, @splat(0x9e3779b1)) +% @as(U, @splat(y *% 0x85ebca77));
    v ^= v >> @splat(15);
    v *%= @splat(0x2c1b3c6d);
    v ^= v >> @splat(12);
    v *%= @splat(0x297a2d39);
    v ^= v >> @splat(15);
    return @as(V, @floatFromInt(@as(@Vector(n, i32), @intCast(v >> @splat(8))))) * @as(V, @splat(1.0 / 16777216.0));
}

const testing = std.testing;

test "e to the power of, close enough for colour" {
    for ([_]f32{ -20, -3.3, -1, -0.2, 0, 0.7, 5 }) |x| {
        const got = @as([n]f32, exp(@splat(x)))[0];
        try testing.expectApproxEqRel(@exp(x), got, 0.002);
    }
}

test "grain is even and stands still" {
    var sum: f32 = 0;
    var count: f32 = 0;
    for (0..64) |y| {
        var x: u32 = 0;
        while (x < 512) : (x += n) {
            const v = noise(x, @intCast(y));
            try testing.expect(@reduce(.Min, v) >= 0 and @reduce(.Max, v) < 1);
            sum += @reduce(.Add, v);
            count += n;
        }
    }
    try testing.expectApproxEqAbs(@as(f32, 0.5), sum / count, 0.01);
}

test "every size paints, and the paper is kept where nothing happens" {
    var p: Painter = .{ .gpa = testing.allocator };
    defer p.deinit();
    var pic: Picture = .{ .width = 1, .height = 1, .scale = 1, .dark = false, .all = @splat(1), .one = @splat(0.4) };
    for ([_][3]u32{ .{ 760, 262, 1 }, .{ 641, 262, 1 }, .{ 1520, 524, 2 }, .{ 57, 70, 1 } }) |s| {
        pic.width = s[0];
        pic.height = s[1];
        pic.scale = @floatFromInt(s[2]);
        pic.shift = 5;
        try p.paint(&pic);
        for (p.pixels) |v| try testing.expectEqual(@as(u32, 0xff), v >> 24);
        try testing.expectEqual(@as(u32, 0xffeef0f4), p.pixels[0]);
        try testing.expectEqual(@as(u32, 0xffeef0f4), p.pixels[p.pixels.len - 1]);
    }
}
