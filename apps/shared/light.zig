//! The picture: a soft glow that breaks into fine grain. Its height is everything together, the
//! warm colour low in it is the one app you look at, and a thin white line steps once a second (or
//! more, when it shows more than a minute). It is painted here into pixels of its own, only when it
//! has changed: once a second its smooth colours are worked out (`Painter.field`), and for each
//! pixel it then slides only the grain goes on again. The shape and the colours are the design's
//! (`watchtower-1.1.html`, "paint"). The small ones on "Overview" and "Hardware" are the same, finer.

const std = @import("std");
const zui = @import("zui");
const draw = zui.draw;
const Color = draw.Color;

/// What a person can choose away from RyOS: only the soft blue RyOS begins with, or a warm colour beside a strong one.
pub const Warm = enum { blue, orange, pink };

/// What the window is coloured with: blue and one of the two, or what RyOS itself is coloured with.
pub const Tint = union(enum) {
    orange,
    pink,
    own: draw.glow.Accent,

    /// `own`: the desktop's colours, where it has some.
    pub fn of(warm: Warm, own: ?draw.glow.Accent, is_dark: bool) Tint {
        if (own) |a| return .{ .own = a };
        return switch (warm) {
            .blue => .{ .own = draw.glow.softBlue(is_dark) },
            .orange => .orange,
            .pink => .pink,
        };
    }
    /// Another one for each, for what is kept of a picture.
    pub fn key(t: Tint) u32 {
        return switch (t) {
            .orange => 0,
            .pink => 1,
            .own => |a| @truncate(std.hash.Wyhash.hash(3, std.mem.asBytes(&[_]u32{ a.hot, a.cool, a.blue, a.deep, a.warm })) | 2),
        };
    }
};

/// The most steps across.
pub const most = 128;
/// Room under the big picture for the words and above it, logical pixels.
pub const base = 43;
pub const top = 33;

/// Pixels at a time.
pub const n = 8;
const V = @Vector(n, f32);
const U = @Vector(n, u32);

pub const Picture = struct {
    width: u32,
    height: u32,
    scale: f32,
    light: bool,
    tint: Tint = .orange,
    /// Room at its sides, logical pixels: it fades out there.
    side: f32 = 38,
    /// How many steps there are.
    steps: u32 = 60,
    /// 0 to 1 for each step, the oldest first: everything together, and the one app. NaN in `all` for a
    /// step that nothing is known about, but for the first ones (`blank`).
    all: [most]f32 = @splat(0),
    one: [most]f32 = @splat(0),
    /// How many of the first steps there is nothing known about.
    blank: u32 = 0,
    /// How far the picture still has to slide left, whole device pixels.
    shift: f32 = 0,
    /// Room under it and above it.
    base: f32 = base,
    top: f32 = top,
    /// All that is soft in it is so much smaller: less than 1 for a low one.
    fine: f32 = 1,
    /// What it lies on; null: the window's paper.
    paper: ?Color = null,
    /// It hangs down from the top, and is paler: the lower of two that share their middle.
    hangs: bool = false,
};

const Ink = struct { paper: [3]f32, blue: [3]f32, deep: [3]f32, dark: f32, low: f32 };

/// What it lies on where nothing else is said: the window of System Monitor, whose colours these are.
pub fn windowPaper(light: bool) [3]f32 {
    return if (light) .{ 0xf2, 0xf4, 0xf5 } else .{ 0x18, 0x1b, 0x1d };
}

const light_ink: Ink = .{ .paper = windowPaper(true), .blue = .{ 38, 57, 215 }, .deep = .{ 13, 15, 62 }, .dark = 0.9, .low = 0.56 };
const dark_ink: Ink = .{ .paper = windowPaper(false), .blue = .{ 56, 75, 255 }, .deep = .{ 18, 13, 70 }, .dark = 0.64, .low = 0.22 };

fn inkOf(pic: *const Picture) Ink {
    var ink = if (pic.light) light_ink else dark_ink;
    if (pic.paper) |c| ink.paper = .{ @round(c.r * 255), @round(c.g * 255), @round(c.b * 255) };
    if (pic.tint == .own) {
        ink.blue = channels(pic.tint.own.blue);
        ink.deep = channels(pic.tint.own.deep);
        // As far from the other one as the violet is from the blue.
        if (pic.hangs) for (&ink.blue) |*c| {
            c.* += (if (pic.light) @as(f32, 90) - c.* else 255 - c.*) * 0.3;
        };
    } else if (pic.hangs) ink.blue = if (pic.light) .{ 120, 112, 214 } else .{ 128, 118, 232 };
    return ink;
}

fn warmInk(pic: *const Picture) [3]f32 {
    return switch (pic.tint) {
        .orange => .{ 255, 84, 30 },
        .pink => if (pic.light) .{ 246, 32, 124 } else .{ 255, 56, 143 },
        .own => |a| channels(a.warm),
    };
}

fn channels(c: u24) [3]f32 {
    return .{ @floatFromInt(c >> 16), @floatFromInt(c >> 8 & 0xff), @floatFromInt(c & 0xff) };
}

/// What each column of the field needs.
const Columns = struct {
    all: []f32,
    one: []f32,
    /// 1 / how far it fades above the line, and below the floor.
    rise: []f32,
    fall: []f32,
    /// Weaker where little happens.
    weak: []f32,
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
    /// The picture without its grain and before it fades out at the sides: colours in the lower
    /// three bytes, how much of them in the top one. It moves as the picture slides, so it begins
    /// `reach` pixels further left.
    field: []u32 = &.{},
    /// What `field` shows (`fieldOf`), and its row length.
    shows: ?u64 = null,
    wide: usize = 0,

    pub fn deinit(p: *Painter) void {
        p.gpa.free(p.pixels);
        p.gpa.free(p.columns);
        p.gpa.free(p.field);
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
        const d = pic.scale;
        const across = @as(f32, @floatFromInt(w)) / d;
        const span = @max(1, @as(f32, @floatFromInt(h)) / d - pic.base - pic.top);
        const step = stepOf(across, pic.side, @floatFromInt(pic.steps));
        // It slides by one step at most.
        const reach: usize = @intFromFloat(@max(0, @ceil(step * d)) + 1);
        const shift: usize = @min(reach, @as(usize, @intFromFloat(@max(0, @round(pic.shift)))));
        try p.fieldOf(pic, reach, step, span);

        // How much is left at the sides, which don't move.
        const stride = std.mem.alignForward(usize, w, n);
        const sides = p.columns[0..stride];
        for (sides, 0..) |*side, px| {
            const x = @as(f32, @floatFromInt(px)) / d;
            side.* = unit((x - 3) / (pic.side + across * 0.08)) * unit((across - 3 - x) / (pic.side + 5)) * (1.0 / 255.0);
        }
        const ink = inkOf(pic);
        const paper = pack3(ink.paper);
        const nil: V = @splat(0);
        for (0..h) |py| {
            const row = p.pixels[(if (pic.hangs) h - 1 - py else py) * w ..][0..w];
            const under = p.field[py * p.wide + reach - shift ..][0..stride];
            var x: usize = 0;
            while (x < w) : (x += n) {
                const f: U = under[x..][0..n].*;
                const much: V = @floatFromInt(@as(@Vector(n, i32), @bitCast(f >> @splat(24))));
                const left = w - x;
                if (@reduce(.Or, f) >> 24 == 0) {
                    @memset(row[x..][0..@min(n, left)], paper);
                    continue;
                }
                var alpha = much * @as(V, sides[x..][0..n].*);
                alpha = alpha * alpha * (@as(V, @splat(3)) - alpha - alpha);
                const grain = noise(@intCast(x), @intCast(py));
                var g = @as(V, @splat(0.42)) * alpha + @as(V, @splat(0.58)) * clamp01((alpha * @as(V, @splat(1.42)) - grain) * @as(V, @splat(1.0 / 0.42)));
                g = @select(f32, g < @as(V, @splat(0.002)), nil, g);
                const jitter = (grain - @as(V, @splat(0.5))) * @as(V, @splat(39)) * g;
                var out: U = @splat(0xff);
                inline for (.{ 16, 8, 0 }, 0..) |at, k| {
                    const v: V = @floatFromInt(@as(@Vector(n, i32), @bitCast(f >> @splat(at) & @as(U, @splat(255)))));
                    const page: V = @splat(ink.paper[k]);
                    out = (out << @splat(8)) | bytes(page + jitter + (v - page) * g);
                }
                if (left >= n) row[x..][0..n].* = out else for (0..left) |i| {
                    row[x + i] = @as([n]u32, out)[i];
                }
            }
        }
        // Two that share their middle have that for a line.
        if (!pic.hangs) p.line(pic, span, step);
    }

    /// Works out `field`, unless it shows these numbers already.
    fn fieldOf(p: *Painter, pic: *const Picture, reach: usize, step_: f32, span_: f32) error{OutOfMemory}!void {
        const w: usize = pic.width;
        const h: usize = pic.height;
        var hash: std.hash.Wyhash = .init(2);
        hash.update(std.mem.asBytes(&pic.all));
        hash.update(std.mem.asBytes(&pic.one));
        hash.update(std.mem.asBytes(&[_]u32{ pic.width, pic.height, pic.blank, pic.steps, @bitCast(pic.side), @bitCast(pic.scale), @intFromBool(pic.light), pic.tint.key(), @bitCast(pic.base), @bitCast(pic.top), @bitCast(pic.fine), @intFromBool(pic.hangs) }));
        const shows = hash.final();
        if (p.shows == shows) return;
        p.shows = null;
        // Room to read whole vectors from any place it slides to.
        p.wide = std.mem.alignForward(usize, reach + w, n) + n;
        if (p.field.len != p.wide * h) {
            p.gpa.free(p.field);
            p.field = &.{};
            p.field = try p.gpa.alloc(u32, p.wide * h);
        }
        const stride = p.wide;
        if (p.columns.len != stride * parts) {
            p.gpa.free(p.columns);
            p.columns = &.{};
            p.columns = try p.gpa.alignedAlloc(f32, .@"64", stride * parts);
        }
        var c: Columns = undefined;
        inline for (@typeInfo(Columns).@"struct".field_names, 0..) |name, i| @field(c, name) = p.columns[i * stride ..][0..stride];

        // Everything from here on is in logical pixels, smaller ones in a finer picture, but for the
        // places in `field`.
        const d = pic.scale * pic.fine;
        const step = step_ / pic.fine;
        const span = span_ / pic.fine;
        const side = pic.side / pic.fine;
        const ink = inkOf(pic);
        // Before the first second there is nothing, not a glow of nothing.
        const from_x = side + @as(f32, @floatFromInt(pic.blank)) * step - 18;
        const gaps = for (pic.all[@min(pic.blank, pic.steps)..pic.steps]) |v| {
            if (std.math.isNan(v)) break true;
        } else false;
        var highest: f32 = 0;
        for (0..stride) |at| {
            const x = (@as(f32, @floatFromInt(at)) - @as(f32, @floatFromInt(reach))) / d;
            const a, const b = soft(pic, (x - side) / step - 0.5, step, span);
            const rise = 16 + 22 * @min(1, a / span * 1.7);
            highest = @max(highest, a + rise * 1.95);
            c.all[at] = a;
            c.one[at] = b;
            c.rise[at] = 1 / rise;
            c.fall[at] = 1 / (36 + @min(57, a * 0.58));
            c.weak[at] = 0.72 + 0.28 * @min(1, a / 48);
            if (pic.blank > 0) c.weak[at] *= smooth((x - from_x) / 30);
            if (gaps) c.weak[at] *= smooth((fromGap(pic, (x - side) / step) * step + 18) / 30);
            c.blur[at] = 1 / (5.5 + @min(6, b * 0.1));
            c.warm[at] = @min(1, b / 8);
            c.middle[at] = (a + b) * 0.49;
            c.seam[at] = 1 / (12 + 0.34 * @abs(a - b));
            c.deep[at] = @min(1, a / 62) * ink.dark;
            c.low[at] = 1 / (b * 0.6 + 7);
        }

        const warm = warmInk(pic);
        const one: V = @splat(1);
        const nil: V = @splat(0);
        for (0..h) |py| {
            const row = p.field[py * stride ..][0..stride];
            const down = @as(f32, @floatFromInt(py)) / d;
            const here = span + pic.top / pic.fine - down;
            if (here > highest or here < -25) {
                @memset(row, 0);
                continue;
            }
            const y: V = @splat(here);
            // It fades into the room under it, where there is some.
            const reaches: V = @splat(if (pic.base > 0) here + 25 else 1000);
            // It has faded before the picture's top edge.
            const roof: V = @splat(@min(1, down / 24));
            var x: usize = 0;
            while (x < stride) : (x += n) {
                const a: V = c.all[x..][0..n].*;
                const b: V = c.one[x..][0..n].*;
                const over = @max(nil, (y - a) * @as(V, c.rise[x..][0..n].*));
                // The empty sky over a low part, as over the highest one.
                if (@reduce(.And, over > @as(V, @splat(1.95)))) {
                    row[x..][0..n].* = @splat(0);
                    continue;
                }
                const f = @sqrt(@min(one, reaches * @as(V, c.fall[x..][0..n].*)));
                const alpha = roof * @as(V, c.weak[x..][0..n].*) * exp(over * over * @as(V, @splat(-1.45))) * f * @sqrt(f);

                const mix = @as(V, c.warm[x..][0..n].*) / (one + exp((y - b) * @as(V, c.blur[x..][0..n].*)));
                const away = (y - @as(V, c.middle[x..][0..n].*)) * @as(V, c.seam[x..][0..n].*);
                const mid = exp(-away * away) * @as(V, c.deep[x..][0..n].*);
                const high = @min(one, over) * @as(V, @splat(0.36));
                const low = clamp01(one - y * @as(V, c.low[x..][0..n].*)) * @as(V, @splat(ink.low));
                const pale = high + low * mix;
                var out = bytes(alpha * @as(V, @splat(255)));
                inline for (0..3) |k| {
                    const blue: V = @splat(ink.blue[k]);
                    var v = blue + (@as(V, @splat(warm[k])) - blue) * mix;
                    v += (@as(V, @splat(ink.deep[k])) - v) * mid;
                    v += (@as(V, @splat(255)) - v) * pale;
                    out = (out << @splat(8)) | bytes(v);
                }
                row[x..][0..n].* = out;
            }
        }
        p.shows = shows;
    }

    /// The crisp line: a step for each value, and a little light under where each begins.
    fn line(p: *Painter, pic: *const Picture, span: f32, step: f32) void {
        const d = pic.scale;
        const floor = (span + pic.top) * d;
        const x0 = pic.side * d;
        const x1 = @as(f32, @floatFromInt(pic.width)) - pic.side * d;
        const half_ = 0.825 * d;
        const steps: f32 = @floatFromInt(pic.steps);
        var before: ?f32 = null;
        for (0..pic.steps) |i| {
            if (i < pic.blank) continue;
            if (std.math.isNan(pic.all[i])) {
                before = null;
                continue;
            }
            const v = @min(1, pic.all[i]) * span;
            const y = floor - v * d;
            const at: f32 = @floatFromInt(i);
            const strong = 0.16 + 0.84 * unit(at / (steps * 0.13));
            const from = x0 + at * step * d + pic.shift;
            const to = from + step * d + if (i + 1 == pic.steps) step * d else 0;
            if (from >= x0 - 0.5 and from <= x1) {
                const long = @min(65, v + 9) * pic.fine * d;
                p.tail(from, from + @max(1, 0.85 * d), y, long, 0.325 * strong, pic);
                if (before) |q| if (@abs(q - y) > 2 * half_) p.fill(from - half_, @min(q, y) + half_, from + half_, @max(q, y) - half_, strong, pic);
            }
            const l = @max(x0, from - if (before != null) half_ else 0);
            const r = @min(x1, to + half_);
            if (r > l) p.fill(l, y - half_, r, y + half_, strong, pic);
            before = y;
        }
    }

    /// White hanging down from a step, weaker further down.
    fn tail(p: *Painter, l: f32, r: f32, t: f32, long: f32, alpha: f32, pic: *const Picture) void {
        const wf: f32 = @floatFromInt(pic.width);
        const hf: f32 = @floatFromInt(pic.height);
        const x0: usize = @intFromFloat(std.math.clamp(@floor(l), 0, wf));
        const x1: usize = @intFromFloat(std.math.clamp(@ceil(r), 0, wf));
        const y0: usize = @intFromFloat(std.math.clamp(@floor(t), 0, hf));
        const y1: usize = @intFromFloat(std.math.clamp(@ceil(t + long), 0, hf));
        for (x0..x1) |x| {
            const xf: f32 = @floatFromInt(x);
            const strongest = alpha * unit(@min(r, xf + 1) - @max(l, xf)) * 256;
            for (y0..y1) |y| {
                const down = @as(f32, @floatFromInt(y)) - t;
                const there = unit(1 + down) * unit(1 - @max(0, down) / long);
                const to = &p.pixels[y * pic.width + x];
                to.* = whiter(to.*, @intFromFloat(strongest * there + 0.5));
            }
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
            for (p.pixels[y * pic.width ..][x0..x1], x0..) |*to, x| {
                const xf: f32 = @floatFromInt(x);
                const k = @min(r, xf + 1) - @max(l, xf);
                const a: u32 = @intFromFloat(alpha * unit(k * down) * 256 + 0.5);
                to.* = whiter(to.*, a);
            }
        }
    }
};

/// How wide a step is, logical pixels: never nothing, however narrow the window.
pub fn stepOf(across: f32, side: f32, steps: f32) f32 {
    return @max(0.01, across - 2 * side) / steps;
}

/// Where the line of the big picture is, from its top, in logical pixels.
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
        if (std.math.isNan(pic.all[k])) continue;
        sum[0] += q * @min(1, pic.all[k]);
        sum[1] += q * @min(1, pic.one[k]);
        all += q;
    }
    return if (all > 0) .{ sum[0] / all * span, sum[1] / all * span } else .{ 0, 0 };
}

/// How many steps `at` is away from the nearest one that nothing is known about, after the first ones;
/// below 0 within such ones: how far in.
fn fromGap(pic: *const Picture, at: f32) f32 {
    var least = std.math.inf(f32);
    var i = pic.blank;
    while (i < pic.steps) : (i += 1) {
        if (!std.math.isNan(pic.all[i])) continue;
        const l: f32 = @floatFromInt(i);
        while (i < pic.steps and std.math.isNan(pic.all[i])) i += 1;
        // One at the end goes on beyond it.
        const r: f32 = if (i == pic.steps) std.math.inf(f32) else @floatFromInt(i);
        least = @min(least, if (at < l) l - at else if (at > r) at - r else @max(l - at, at - r));
    }
    return least;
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

/// A colour with `a` of 256 parts of white over it.
fn whiter(c: u32, a: u32) u32 {
    // Red and blue in one number, green in another.
    const rb = c & 0xff00ff;
    const g = c >> 8 & 0xff;
    return 0xff000000 | (rb + ((0xff00ff - rb) * a + 0x800080 >> 8 & 0xff00ff)) | (g + ((0xff - g) * a + 0x80 >> 8)) << 8;
}

/// Rounded, 0 to 255.
fn bytes(v: V) U {
    // They fit by then, so the check that they do is left out: it costs more than the rest.
    @setRuntimeSafety(false);
    const fits = @min(@as(V, @splat(255)), @max(@as(V, @splat(0)), v + @as(V, @splat(0.5))));
    return @bitCast(@as(@Vector(n, i32), @intFromFloat(fits)));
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
pub fn noise(x: u32, y: u32) V {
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
        const paper: u32 = pack3(windowPaper(pic.light));
        for (p.pixels) |v| try testing.expectEqual(@as(u32, 0xff), v >> 24);
        try testing.expectEqual(paper, p.pixels[0]);
        try testing.expectEqual(paper, p.pixels[p.pixels.len - 1]);
    }
}

test "while it slides, the kept colours give what painting it anew gives" {
    var kept: Painter = .{ .gpa = testing.allocator };
    defer kept.deinit();
    var pic: Picture = .{ .width = 611, .height = 240, .scale = 1.25, .light = false, .steps = 60, .blank = 9 };
    for (&pic.all, &pic.one, 0..) |*a, *o, i| {
        a.* = 0.5 + 0.4 * @sin(@as(f32, @floatFromInt(i)) * 0.7);
        o.* = a.* * 0.6;
    }
    for (0..3) |second| {
        pic.all[second * 7] = 0.9;
        var field: ?[]const u32 = null;
        for ([_]f32{ 10, 6, 3, 1, 0 }) |shift| {
            pic.shift = shift;
            try kept.paint(&pic);
            if (field) |f| try testing.expectEqual(f.ptr, kept.field.ptr);
            field = kept.field;
            var anew: Painter = .{ .gpa = testing.allocator };
            defer anew.deinit();
            try anew.paint(&pic);
            try testing.expectEqualSlices(u32, anew.pixels, kept.pixels);
        }
    }
}

test "where nothing is known there is paper, and a little away from there all is as ever" {
    var with: Painter = .{ .gpa = testing.allocator };
    defer with.deinit();
    var without: Painter = .{ .gpa = testing.allocator };
    defer without.deinit();
    var pic: Picture = .{ .width = 676, .height = 200, .scale = 1, .light = false, .steps = 60, .all = @splat(0.6), .one = @splat(0.3) };
    try without.paint(&pic);
    // Ten seconds in the middle, and the last three.
    for (pic.all[25..35]) |*v| v.* = std.math.nan(f32);
    for (pic.all[57..60]) |*v| v.* = std.math.nan(f32);
    try with.paint(&pic);
    const paper = pack3(windowPaper(false));
    const w = pic.width;
    // A step is ten wide, and the first one begins at 38.
    for (0..pic.height) |y| for (0..w) |x| {
        const v = with.pixels[y * w + x];
        const nothing = (x > 38 + 270 and x < 38 + 330) or x > w - 38;
        if (!nothing and x >= 38 + 150 and (x <= 38 + 450 or x >= 38 + 470)) continue;
        // But for the last bit, which is rounded.
        const want = if (nothing) paper else without.pixels[y * w + x];
        for (std.mem.toBytes(want), std.mem.toBytes(v)) |a, b| try testing.expect(@max(a, b) - @min(a, b) <= 1);
    };
    // Seconds known and not known by turns: nothing falls over.
    for (pic.all[0..60], 0..) |*v, i| if (i % 2 == 1) {
        v.* = std.math.nan(f32);
    };
    try with.paint(&pic);
}

test "a small one on another paper, and one that hangs is the same turned over" {
    var up: Painter = .{ .gpa = testing.allocator };
    defer up.deinit();
    var down: Painter = .{ .gpa = testing.allocator };
    defer down.deinit();
    const flat: Color = .hex(0x202427);
    var pic: Picture = .{ .width = 301, .height = 74, .scale = 1.25, .light = false, .side = 3, .base = 8, .top = 6, .fine = 0.45, .paper = flat, .all = @splat(0.3) };
    try up.paint(&pic);
    var lit: usize = 0;
    for (up.pixels) |v| lit += @intFromBool(v != flat.pixel());
    try testing.expect(lit > up.pixels.len / 8);
    try testing.expectEqual(flat.pixel(), up.pixels[0]);
    // The first row of the one that hangs is the last of one that stands.
    pic.hangs = true;
    try down.paint(&pic);
    const w = pic.width;
    var rows: [2]usize = .{ 0, 0 };
    for (0..pic.height) |y| for (0..w) |x| {
        if (down.pixels[y * w + x] == flat.pixel()) continue;
        rows[@intFromBool(y >= pic.height / 2)] += 1;
    };
    try testing.expect(rows[0] > 2 * rows[1]);
}

test "white over a colour: none, all, and within a step between" {
    for ([_]u32{ 0xff000000, 0xffffffff, 0xff12f07c }) |c| {
        try testing.expectEqual(c, whiter(c, 0));
        try testing.expectEqual(0xffffffff, whiter(c, 256));
        for (0..257) |a| for ([_]u5{ 0, 8, 16 }) |at| {
            const v: f32 = @floatFromInt(c >> at & 255);
            const want = v + (255 - v) * @as(f32, @floatFromInt(a)) / 256;
            try testing.expectApproxEqAbs(want, @as(f32, @floatFromInt(whiter(c, @intCast(a)) >> at & 255)), 0.51);
        };
    }
}
