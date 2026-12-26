//! The picture on every page: a soft light that breaks into fine grain, blue with one warm colour
//! low in it, and a thin white line of steps on top. It is Watchtower's (its `src/glow.zig`), which
//! slides; this one stands still, and may fade out where a timer has got to. Its smooth colours
//! (`Painter.field`) are worked out only when its shape changes.

const std = @import("std");
const Tint = @import("look.zig").Tint;
const Pal = @import("look.zig").Pal;

/// The most steps across.
pub const most = 128;
const n = 8;
const V = @Vector(n, f32);
const U = @Vector(n, u32);

pub const Picture = struct {
    width: u32,
    height: u32,
    scale: f32,
    light: bool,
    tint: Tint = .orange,
    /// Room at its sides, logical pixels: it fades out there, unless it is `full`.
    side: f32 = 30,
    full: bool = false,
    /// Room under it for words and above it.
    base: f32 = 42,
    top: f32 = 24,
    /// The white line.
    line: bool = true,
    /// How many steps there are.
    steps: u32 = 60,
    /// 0 to 1 for each step, the oldest first: everything together, and the one app.
    all: [most]f32 = @splat(0),
    one: [most]f32 = @splat(0),
    /// It ends there, 0 to 1 across, and is gone after it. Null: it goes all the way.
    until: ?f32 = null,
};

const Ink = struct { paper: [3]f32, blue: [3]f32, deep: [3]f32, dark: f32, low: f32 };

/// What it lies on: the window itself.
fn windowPaper(light: bool) [3]f32 {
    const c = Pal.of(light, .orange).bg;
    return .{ @round(c.r * 255), @round(c.g * 255), @round(c.b * 255) };
}

const light_ink: Ink = .{ .paper = windowPaper(true), .blue = .{ 38, 57, 215 }, .deep = .{ 13, 15, 62 }, .dark = 0.9, .low = 0.56 };
const dark_ink: Ink = .{ .paper = windowPaper(false), .blue = .{ 56, 75, 255 }, .deep = .{ 18, 13, 70 }, .dark = 0.64, .low = 0.22 };

fn inkOf(pic: *const Picture) Ink {
    var ink = if (pic.light) light_ink else dark_ink;
    if (pic.tint == .own) {
        ink.blue = channels(pic.tint.own.blue);
        ink.deep = channels(pic.tint.own.deep);
    }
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
    /// The picture without its grain and before it fades out: colours in the lower three bytes,
    /// how much of them in the top one.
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
        const step = (across - 2 * pic.side) / @as(f32, @floatFromInt(pic.steps));
        try p.fieldOf(pic, step, span);

        // How much is left at the sides, and where it ends.
        const stride = std.mem.alignForward(usize, w, n);
        const sides = p.columns[0..stride];
        for (sides, 0..) |*side, px| {
            const x = @as(f32, @floatFromInt(px)) / d;
            const edge = if (pic.full) 1 else unit((x - 3) / (pic.side + across * 0.04)) * unit((across - 3 - x) / (pic.side + across * 0.02));
            const gone = if (pic.until) |u| if (u <= 0) 0 else 1 / (1 + @exp(@min(60, ((x - pic.side) / (across - 2 * pic.side) - u - 0.004) * 130))) else 1;
            side.* = edge * gone * (1.0 / 255.0);
        }
        const ink = inkOf(pic);
        const paper = pack3(ink.paper);
        const nil: V = @splat(0);
        for (0..h) |py| {
            const row = p.pixels[py * w ..][0..w];
            const under = p.field[py * p.wide ..][0..stride];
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
        if (pic.line) p.steps(pic, span, step);
    }

    /// Works out `field`, unless it shows these numbers already.
    fn fieldOf(p: *Painter, pic: *const Picture, step: f32, span: f32) error{OutOfMemory}!void {
        const w: usize = pic.width;
        const h: usize = pic.height;
        var hash: std.hash.Wyhash = .init(2);
        hash.update(std.mem.asBytes(&pic.all));
        hash.update(std.mem.asBytes(&pic.one));
        hash.update(std.mem.asBytes(&[_]u32{ pic.width, pic.height, pic.steps, @bitCast(pic.side), @bitCast(pic.base), @bitCast(pic.top), @bitCast(pic.scale), @intFromBool(pic.light), pic.tint.key() }));
        const shows = hash.final();
        if (p.shows == shows) return;
        p.shows = null;
        p.wide = std.mem.alignForward(usize, w, n);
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

        // Everything from here on is in logical pixels, but for the places in `field`.
        const d = pic.scale;
        const ink = inkOf(pic);
        var highest: f32 = 0;
        for (0..stride) |at| {
            const x = @as(f32, @floatFromInt(at)) / d;
            const a, const b = soft(pic, (x - pic.side) / step - 0.5, step, span);
            const rise = 16 + 22 * @min(1, a / span * 1.7);
            highest = @max(highest, a + rise * 1.95);
            c.all[at] = a;
            c.one[at] = b;
            c.rise[at] = 1 / rise;
            c.fall[at] = 1 / (36 + @min(57, a * 0.58));
            c.weak[at] = 0.72 + 0.28 * @min(1, a / 48);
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
            const here = span + pic.top - down;
            if (here > highest or here < -25) {
                @memset(row, 0);
                continue;
            }
            const y: V = @splat(here);
            const reaches: V = @splat(here + 25);
            // It has faded before the picture's top edge.
            const roof: V = @splat(@min(1, down / 18));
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

    /// The crisp line: a step for each value.
    fn steps(p: *Painter, pic: *const Picture, span: f32, step: f32) void {
        const d = pic.scale;
        const floor = (span + pic.top) * d;
        const x0 = pic.side * d;
        const all = @as(f32, @floatFromInt(pic.steps)) * step * d;
        const end = x0 + all * @min(1, pic.until orelse 1);
        const half = 0.8 * d;
        var before: ?f32 = null;
        for (0..pic.steps) |i| {
            const from = x0 + @as(f32, @floatFromInt(i)) * step * d;
            if (from >= end) break;
            // In the middle of a pixel, so it is as crisp everywhere.
            const y = @floor(floor - @min(1, pic.all[i]) * span * d) + 0.5;
            const x = @round(from);
            if (before) |q| if (@abs(q - y) > 2 * half) p.fill(x - half, @min(q, y) + half, x + half, @max(q, y) - half, 1, pic);
            p.fill(if (before != null) x - half else x, y - half, @min(end, @round(from + step * d) + half), y + half, 1, pic);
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
            for (p.pixels[y * pic.width ..][x0..x1], x0..) |*to, x| {
                const xf: f32 = @floatFromInt(x);
                const k = @min(r, xf + 1) - @max(l, xf);
                const a: u32 = @intFromFloat(alpha * unit(k * down) * 256 + 0.5);
                to.* = whiter(to.*, a);
            }
        }
    }
};

/// Where the line is, from the picture's top, in logical pixels.
pub fn lineY(pic: *const Picture, height: f32, part: f32) f32 {
    return height - pic.base - @min(1, part) * (height - pic.base - pic.top);
}

/// Both values round step `j`, softened over their neighbours: each step counts with as much of a
/// bell curve as lies over it, so a few wide ones are as soft as many narrow ones.
fn soft(pic: *const Picture, j: f32, step: f32, span: f32) [2]f32 {
    const width = 1 / std.math.clamp(step * 0.5, 13, 17);
    const near = @round(j);
    var sum: [2]f32 = .{ 0, 0 };
    var all: f32 = 0;
    var r = near - 9;
    var before = bell((r - 0.5 - j) * step * width);
    while (r <= near + 9) : (r += 1) {
        const after = bell((r + 0.5 - j) * step * width);
        const q = after - before;
        before = after;
        const k: usize = @intFromFloat(std.math.clamp(r, 0, @as(f32, @floatFromInt(pic.steps - 1))));
        sum[0] += q * @min(1, pic.all[k]);
        sum[1] += q * @min(1, pic.one[k]);
        all += q;
    }
    return .{ sum[0] / all * span, sum[1] / all * span };
}

/// How much of a bell curve lies left of `x`, to about a hundredth.
fn bell(x: f32) f32 {
    return 1 / (1 + @exp(@min(80, -1.702 * x)));
}

fn unit(v: f32) f32 {
    return std.math.clamp(v, 0, 1);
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
        const pic: Picture = .{ .width = s[0], .height = s[1], .scale = if (i == 2) 2 else 1, .light = i % 2 == 0, .side = 18, .steps = s[2], .all = @splat(1), .one = @splat(0.4), .until = if (i == 1) 0.4 else null };
        try p.paint(&pic);
        const paper: u32 = pack3(windowPaper(pic.light));
        for (p.pixels) |v| try testing.expectEqual(@as(u32, 0xff), v >> 24);
        try testing.expectEqual(paper, p.pixels[0]);
        try testing.expectEqual(paper, p.pixels[p.pixels.len - 1]);
    }
}

test "a timer runs out: the kept colours give what painting it anew gives, and past its end there is nothing" {
    var kept: Painter = .{ .gpa = testing.allocator };
    defer kept.deinit();
    var pic: Picture = .{ .width = 611, .height = 200, .scale = 1.25, .light = false, .steps = 60 };
    for (&pic.all, &pic.one, 0..) |*a, *o, i| {
        a.* = 0.24 + 0.62 * @as(f32, @floatFromInt(@min(i, 59))) / 60;
        o.* = a.* * 0.6;
    }
    for ([_]f32{ 1, 0.7, 0.31, 0.05, 0 }) |u| {
        pic.until = u;
        try kept.paint(&pic);
        const field = kept.field;
        try kept.paint(&pic);
        try testing.expectEqual(field.ptr, kept.field.ptr);
        var anew: Painter = .{ .gpa = testing.allocator };
        defer anew.deinit();
        try anew.paint(&pic);
        try testing.expectEqualSlices(u32, anew.pixels, kept.pixels);
        const x: usize = @trunc(37.5 + 536 * (u + 0.1));
        if (u < 0.9) for (0..200) |y| for (kept.pixels[y * 611 ..][x..611]) |v| try testing.expectEqual(pack3(windowPaper(false)), v);
    }
}

test "a few wide steps are soft too: every column has a height between its neighbours" {
    for ([_]u32{ 1, 2, 3, 5, 24, 60, most }) |count| {
        var pic: Picture = .{ .width = 0, .height = 0, .scale = 1, .light = false, .steps = count };
        for (&pic.all, &pic.one, 0..) |*a, *o, i| {
            a.* = if (i % 2 == 0) 0.3 else 0.8;
            o.* = a.* / 2;
        }
        const step = 640 / @as(f32, @floatFromInt(count));
        var last: ?f32 = null;
        for (0..701) |x| {
            const a, const b = soft(&pic, (@as(f32, @floatFromInt(x)) - 30) / step - 0.5, step, 100);
            try testing.expect(a > 29.9 and a < 80.1);
            try testing.expectApproxEqAbs(a / 2, b, 0.01);
            // Never a jump.
            if (last) |l| try testing.expect(@abs(a - l) < 2);
            last = a;
        }
    }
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
