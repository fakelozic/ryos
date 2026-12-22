//! The picture: a soft glow that breaks into fine grain. Its height is everything together, the
//! warm colour low in it is the one app you look at, and a thin white line steps once a second (or
//! more, when it shows more than a minute). It is painted here into pixels of its own, only when it
//! has changed. The shape and the colours are the design's (`watchtower-1.1.html`, "paint").

const std = @import("std");
const Warm = @import("look.zig").Warm;

/// The most steps across.
pub const most = 128;
/// Room under the picture for the words and above it, logical pixels.
pub const base = 43;
pub const top = 33;

const n = 8;
const V = @Vector(n, f32);
const U = @Vector(n, u32);

pub const Picture = struct {
    width: u32,
    height: u32,
    scale: f32,
    light: bool,
    warm: Warm = .orange,
    /// Room at its sides, logical pixels: it fades out there.
    side: f32 = 38,
    /// How many steps there are.
    steps: u32 = 60,
    /// 0 to 1 for each step, the oldest first: everything together, and the one app.
    all: [most]f32 = @splat(0),
    one: [most]f32 = @splat(0),
    /// How many of the first steps there is nothing known about.
    blank: u32 = 0,
    /// How far the picture still has to slide left, device pixels.
    shift: f32 = 0,
};

const Ink = struct { paper: [3]f32, blue: [3]f32, deep: [3]f32, dark: f32, low: f32 };

const light_ink: Ink = .{ .paper = .{ 241, 243, 248 }, .blue = .{ 38, 57, 215 }, .deep = .{ 13, 15, 62 }, .dark = 0.9, .low = 0.56 };
const dark_ink: Ink = .{ .paper = .{ 16, 17, 22 }, .blue = .{ 56, 75, 255 }, .deep = .{ 18, 13, 70 }, .dark = 0.64, .low = 0.22 };

fn warmInk(pic: *const Picture) [3]f32 {
    return switch (pic.warm) {
        .orange => .{ 255, 84, 30 },
        .pink => if (pic.light) .{ 246, 32, 124 } else .{ 255, 56, 143 },
    };
}

/// What each column of pixels needs.
const Columns = struct {
    all: []f32,
    one: []f32,
    /// 1 / how far it fades above the line, and below the floor.
    rise: []f32,
    fall: []f32,
    /// Weaker at the sides and where little happens.
    edge: []f32,
    /// 1 / how softly the warm colour ends.
    blur: []f32,
    warm: []f32,
    middle: []f32,
    seam: []f32,
    deep: []f32,
    low: []f32,
};
const parts = @typeInfo(Columns).@"struct".field_names.len;

pub const Painter = struct {
    gpa: std.mem.Allocator,
    pixels: []u32 = &.{},
    columns: []align(64) f32 = &.{},

    pub fn deinit(p: *Painter) void {
        p.gpa.free(p.pixels);
        p.gpa.free(p.columns);
    }

    /// Paints into `pixels`, `width` × `height` of them, every one solid.
    pub fn paint(p: *Painter, pic: *const Picture) error{OutOfMemory}!void {
        const w = pic.width;
        const h = pic.height;
        if (w == 0 or h == 0 or pic.steps == 0) return;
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
        var c: Columns = undefined;
        inline for (@typeInfo(Columns).@"struct".field_names, 0..) |name, i| @field(c, name) = p.columns[i * stride ..][0..stride];

        // Everything from here on is in logical pixels, but for the places in `pixels`.
        const d = pic.scale;
        const wide = @as(f32, @floatFromInt(w)) / d;
        const span = @max(1, @as(f32, @floatFromInt(h)) / d - base - top);
        const step = (wide - 2 * pic.side) / @as(f32, @floatFromInt(pic.steps));
        const ink: *const Ink = if (pic.light) &light_ink else &dark_ink;
        // Before the first second there is nothing, not a glow of nothing.
        const from_x = pic.side + @as(f32, @floatFromInt(pic.blank)) * step + pic.shift / d - 18;
        var highest: f32 = 0;
        for (0..stride) |px| {
            const x = @as(f32, @floatFromInt(px)) / d;
            const a, const b = soft(pic, (x - pic.side - pic.shift / d) / step - 0.5, step, span);
            const rise = 16 + 22 * @min(1, a / span * 1.7);
            highest = @max(highest, a + rise * 1.95);
            c.all[px] = a;
            c.one[px] = b;
            c.rise[px] = 1 / rise;
            c.fall[px] = 1 / (36 + @min(57, a * 0.58));
            c.edge[px] = unit((x - 3) / (pic.side + wide * 0.08)) * unit((wide - 3 - x) / (pic.side + 5)) * (0.72 + 0.28 * @min(1, a / 48));
            if (pic.blank > 0) c.edge[px] *= smooth((x - from_x) / 30);
            c.blur[px] = 1 / (5.5 + @min(6, b * 0.1));
            c.warm[px] = @min(1, b / 8);
            c.middle[px] = (a + b) * 0.49;
            c.seam[px] = 1 / (12 + 0.34 * @abs(a - b));
            c.deep[px] = @min(1, a / 62) * ink.dark;
            c.low[px] = 1 / (b * 0.6 + 7);
        }

        const warm = warmInk(pic);
        const paper = pack3(ink.paper);
        const one: V = @splat(1);
        const nil: V = @splat(0);
        for (0..h) |py| {
            const row = p.pixels[py * w ..][0..w];
            const down = @as(f32, @floatFromInt(py)) / d;
            const here = span + top - down;
            if (here > highest or here < -25) {
                @memset(row, paper);
                continue;
            }
            const y: V = @splat(here);
            const reach: V = @splat(here + 25);
            // It has faded before the picture's top edge.
            const roof: V = @splat(@min(1, down / 24));
            var x: usize = 0;
            while (x < w) : (x += n) {
                const a: V = c.all[x..][0..n].*;
                const b: V = c.one[x..][0..n].*;
                const over = @max(nil, (y - a) * @as(V, c.rise[x..][0..n].*));
                // The empty sky over a low part, as over the highest one.
                if (@reduce(.And, over > @as(V, @splat(1.95)))) {
                    @memset(row[x..@min(w, x + n)], paper);
                    continue;
                }
                const f = @sqrt(@min(one, reach * @as(V, c.fall[x..][0..n].*)));
                var alpha = roof * @as(V, c.edge[x..][0..n].*) * exp(over * over * @as(V, @splat(-1.45))) * f * @sqrt(f);
                alpha = alpha * alpha * (@as(V, @splat(3)) - alpha - alpha);
                const grain = noise(@intCast(x), @intCast(py));
                var g = @as(V, @splat(0.42)) * alpha + @as(V, @splat(0.58)) * clamp01((alpha * @as(V, @splat(1.42)) - grain) * @as(V, @splat(1.0 / 0.42)));
                g = @select(f32, g < @as(V, @splat(0.002)), nil, g);

                const mix = @as(V, c.warm[x..][0..n].*) / (one + exp((y - b) * @as(V, c.blur[x..][0..n].*)));
                const away = (y - @as(V, c.middle[x..][0..n].*)) * @as(V, c.seam[x..][0..n].*);
                const mid = exp(-away * away) * @as(V, c.deep[x..][0..n].*);
                const high = @min(one, over) * @as(V, @splat(0.36));
                const low = clamp01(one - y * @as(V, c.low[x..][0..n].*)) * @as(V, @splat(ink.low));
                const pale = high + low * mix;
                const jitter = (grain - @as(V, @splat(0.5))) * @as(V, @splat(39));
                var out: U = @splat(0xff);
                inline for (0..3) |k| {
                    const blue: V = @splat(ink.blue[k]);
                    var v = blue + (@as(V, @splat(warm[k])) - blue) * mix;
                    v += (@as(V, @splat(ink.deep[k])) - v) * mid;
                    v += (@as(V, @splat(255)) - v) * pale + jitter;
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
        p.line(pic, span, step);
    }

    /// The crisp line: a step for each value, and a little light under where each begins.
    fn line(p: *Painter, pic: *const Picture, span: f32, step: f32) void {
        const d = pic.scale;
        const floor = (span + top) * d;
        const x0 = pic.side * d;
        const x1 = @as(f32, @floatFromInt(pic.width)) - pic.side * d;
        const half_ = 0.825 * d;
        const steps: f32 = @floatFromInt(pic.steps);
        var before: ?f32 = null;
        for (0..pic.steps) |i| {
            if (i < pic.blank) continue;
            const v = @min(1, pic.all[i]) * span;
            const y = floor - v * d;
            const at: f32 = @floatFromInt(i);
            const strong = 0.16 + 0.84 * unit(at / (steps * 0.13));
            const from = x0 + at * step * d + pic.shift;
            const to = from + step * d + if (i + 1 == pic.steps) step * d else 0;
            if (from >= x0 - 0.5 and from <= x1) {
                const long = @min(65, v + 9) * d;
                for (0..@intFromFloat(long)) |k| {
                    const kf: f32 = @floatFromInt(k);
                    p.fill(from, y + kf, from + @max(1, 0.85 * d), y + kf + 1, 0.325 * strong * (1 - kf / long), pic);
                }
                if (before) |q| if (@abs(q - y) > 2 * half_) p.fill(from - half_, @min(q, y) + half_, from + half_, @max(q, y) - half_, strong, pic);
            }
            const l = @max(x0, from - if (before != null) half_ else 0);
            const r = @min(x1, to + half_);
            if (r > l) p.fill(l, y - half_, r, y + half_, strong, pic);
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

/// Where the line is, from the picture's top, in logical pixels.
pub fn lineY(height: f32, part: f32) f32 {
    return height - base - @min(1, part) * (height - base - top);
}

/// Both values round step `j`, softened over their neighbours.
fn soft(pic: *const Picture, j: f32, step: f32, span: f32) [2]f32 {
    const width = 1 / @max(13, step * 0.5);
    const near = @round(j);
    var sum: [2]f32 = .{ 0, 0 };
    var all: f32 = 0;
    var r = near - 9;
    while (r <= near + 9) : (r += 1) {
        const far = (r - j) * step * width;
        if (@abs(far) > 3.2) continue;
        const q = @exp(-0.5 * far * far);
        const k: usize = @intFromFloat(std.math.clamp(r, 0, @as(f32, @floatFromInt(pic.steps - 1))));
        sum[0] += q * @min(1, pic.all[k]);
        sum[1] += q * @min(1, pic.one[k]);
        all += q;
    }
    return .{ sum[0] / all * span, sum[1] / all * span };
}

fn unit(v: f32) f32 {
    return std.math.clamp(v, 0, 1);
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

test "every size and every number of steps paints, and the paper is kept where nothing happens" {
    var p: Painter = .{ .gpa = testing.allocator };
    defer p.deinit();
    for ([_][3]u32{ .{ 980, 280, 60 }, .{ 641, 262, 100 }, .{ 1520, 524, 120 }, .{ 57, 90, 2 }, .{ 200, 150, 1 } }, 0..) |s, i| {
        const pic: Picture = .{ .width = s[0], .height = s[1], .scale = if (i == 2) 2 else 1, .light = i % 2 == 0, .side = 18, .steps = s[2], .all = @splat(1), .one = @splat(0.4), .shift = 5, .blank = s[2] / 3 };
        try p.paint(&pic);
        const paper: u32 = if (pic.light) 0xfff1f3f8 else 0xff101116;
        for (p.pixels) |v| try testing.expectEqual(@as(u32, 0xff), v >> 24);
        try testing.expectEqual(paper, p.pixels[0]);
        try testing.expectEqual(paper, p.pixels[p.pixels.len - 1]);
    }
}
