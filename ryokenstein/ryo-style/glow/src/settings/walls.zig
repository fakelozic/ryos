//! The wallpapers that are ours: painted, not files. The window program paints the one that is chosen,
//! Settings all of them, small. This file needs nothing but the standard library, so both can use it.

const std = @import("std");

pub const Name = enum {
    afterglow,
    horizon,
    fold,
    glow,
    dawn,
    side,
    two,
    deep,
    plain,

    /// For people.
    pub fn title(name: Name) []const u8 {
        return switch (name) {
            .afterglow => "Afterglow",
            .horizon => "Horizon",
            .fold => "Fold",
            .glow => "Glow",
            .dawn => "Dawn",
            .side => "Side light",
            .two => "Two lights",
            .deep => "Deep",
            .plain => "Solid colour",
        };
    }
    pub fn of(words: []const u8) ?Name {
        return std.meta.stringToEnum(Name, words);
    }
};

pub const Look = struct {
    light: bool = false,
    /// As `Scheme` in prefs.zig, in that order.
    scheme: enum { orange, pink, mint } = .orange,
    /// The colour of `plain`.
    plain: u24 = 0x222634,
};

/// The colours a wallpaper takes from the design: they change with it. The others are its own.
const Ink = union(enum) { warm, warm_half, blue, deep, paper, clear, own: u24 };
const Stop = struct { f32, Ink };

/// As in CSS, in hundredths of the picture: how far it reaches, and where its middle is.
const Layer = union(enum) {
    round: struct { [2]f32, [2]f32, []const Stop },
    /// Which way it goes, in degrees: 180 is down.
    straight: struct { f32, []const Stop },
    flat: Ink,
};

fn own(c: u24) Ink {
    return .{ .own = c };
}

/// The uppermost first. The light rests at the edge of the desktop, away from the work.
const lights = struct {
    const afterglow_day_mint = [_]Layer{
        .{ .round = .{ .{ 44, 32 }, .{ 17, 105 }, &.{ .{ 0, .warm }, .{ 94, .clear } } } },
        .{ .round = .{ .{ 79, 58 }, .{ 39, 115 }, &.{ .{ 10, own(0x3fc49a) }, .{ 45, own(0x8adfc0) }, .{ 98, .clear } } } },
        .{ .straight = .{ 160, &.{ .{ 0, own(0xf6fcf9) }, .{ 100, own(0xc4ecdb) } } } },
    };
    const afterglow_day = [_]Layer{
        .{ .round = .{ .{ 44, 32 }, .{ 17, 105 }, &.{ .{ 0, .warm }, .{ 94, .clear } } } },
        .{ .round = .{ .{ 79, 58 }, .{ 39, 115 }, &.{ .{ 10, own(0x7767ed) }, .{ 45, own(0x708fff) }, .{ 98, .clear } } } },
        .{ .straight = .{ 160, &.{ .{ 0, own(0xfaf8ff) }, .{ 100, own(0xb9cfff) } } } },
    };
    const afterglow_mint = [_]Layer{
        .{ .round = .{ .{ 43, 26 }, .{ 21, 106 }, &.{ .{ 0, own(0xd8ffe9) }, .{ 33, .warm }, .{ 87, .clear } } } },
        .{ .round = .{ .{ 65, 43 }, .{ 35, 113 }, &.{ .{ 8, own(0x46cf9d) }, .{ 41, own(0x117a57) }, .{ 74, .clear } } } },
        .{ .round = .{ .{ 78, 58 }, .{ 51, 117 }, &.{ .{ 10, own(0x4fe0a4) }, .{ 48, own(0x0f8f66) }, .{ 69, own(0x063427) }, .{ 92, .clear } } } },
        .{ .round = .{ .{ 65, 51 }, .{ 84, 130 }, &.{ .{ 22, own(0x0c7a72) }, .{ 99, .clear } } } },
        .{ .straight = .{ 160, &.{ .{ 23, own(0x0a0c0b) }, .{ 75, own(0x0c100e) }, .{ 100, own(0x0c1a15) } } } },
    };
    const afterglow = [_]Layer{
        .{ .round = .{ .{ 43, 26 }, .{ 21, 106 }, &.{ .{ 0, own(0xffdb9a) }, .{ 33, .warm }, .{ 87, .clear } } } },
        .{ .round = .{ .{ 65, 43 }, .{ 35, 113 }, &.{ .{ 8, own(0xe66b9d) }, .{ 41, own(0x7e42b8) }, .{ 74, .clear } } } },
        .{ .round = .{ .{ 78, 58 }, .{ 51, 117 }, &.{ .{ 10, own(0x83acff) }, .{ 48, own(0x394df0) }, .{ 69, own(0x1a1b74) }, .{ 92, .clear } } } },
        .{ .round = .{ .{ 65, 51 }, .{ 84, 130 }, &.{ .{ 22, own(0x433ddf) }, .{ 99, .clear } } } },
        .{ .straight = .{ 160, &.{ .{ 23, own(0x090b14) }, .{ 75, own(0x0f0f27) }, .{ 100, own(0x121342) } } } },
    };
    const glow = [_]Layer{
        .{ .round = .{ .{ 47, 39 }, .{ 24, 104 }, &.{ .{ 0, .warm }, .{ 45, .warm_half }, .{ 72, .clear } } } },
        .{ .round = .{ .{ 78, 74 }, .{ 34, 112 }, &.{ .{ 0, .blue }, .{ 52, .deep }, .{ 88, .clear } } } },
        .{ .flat = .paper },
    };
    const dawn = [_]Layer{
        .{ .round = .{ .{ 70, 34 }, .{ 50, 106 }, &.{ .{ 0, .warm }, .{ 78, .clear } } } },
        .{ .round = .{ .{ 110, 80 }, .{ 50, 116 }, &.{ .{ 0, .blue }, .{ 52, .deep }, .{ 86, .clear } } } },
        .{ .flat = .paper },
    };
    const side = [_]Layer{
        .{ .round = .{ .{ 26, 62 }, .{ 102, 78 }, &.{ .{ 0, .warm }, .{ 80, .clear } } } },
        .{ .round = .{ .{ 58, 110 }, .{ 106, 74 }, &.{ .{ 0, .blue }, .{ 54, .deep }, .{ 88, .clear } } } },
        .{ .flat = .paper },
    };
    const two = [_]Layer{
        .{ .round = .{ .{ 44, 46 }, .{ 2, 104 }, &.{ .{ 0, .warm }, .{ 78, .clear } } } },
        .{ .round = .{ .{ 60, 72 }, .{ 98, -6 }, &.{ .{ 0, .blue }, .{ 54, .deep }, .{ 90, .clear } } } },
        .{ .flat = .paper },
    };
    const deep = [_]Layer{
        .{ .round = .{ .{ 90, 90 }, .{ 50, 120 }, &.{ .{ 0, .blue }, .{ 58, .deep }, .{ 92, .clear } } } },
        .{ .flat = .paper },
    };
};
fn layersOf(name: Name, look: *const Look) []const Layer {
    const mint = look.scheme == .mint;
    return switch (name) {
        .afterglow => if (look.light) (if (mint) &lights.afterglow_day_mint else &lights.afterglow_day) else if (mint) &lights.afterglow_mint else &lights.afterglow,
        inline .glow, .dawn, .side, .two, .deep => |k| &@field(lights, @tagName(k)),
        .plain, .horizon, .fold => unreachable,
    };
}

/// Red, green, blue and how much of it, all multiplied with that, up to 255.
fn colorOf(ink: Ink, look: *const Look) [4]f32 {
    const l = look.light;
    const mint = look.scheme == .mint;
    const c: u24 = switch (ink) {
        .clear => return @splat(0),
        .own => |c| c,
        .warm, .warm_half => if (mint) (if (l) 0x12c98a else 0x6ff5bd) else if (look.scheme == .pink) (if (l) 0xf6207c else 0xff388f) else 0xff541e,
        .blue => if (mint) (if (l) 0x4cc79c else 0x0f9c6d) else if (l) 0x4a5cff else 0x384bff,
        .deep => if (mint) (if (l) 0xaee6d0 else 0x04241b) else if (l) 0xaab6ff else 0x120d46,
        .paper => paperOf(look),
    };
    const p = parts(c);
    const a: f32 = if (ink == .warm_half) 0.5 else 1;
    return .{ p[0] * a, p[1] * a, p[2] * a, a };
}
fn paperOf(look: *const Look) u24 {
    return if (look.scheme == .mint) (if (look.light) 0xe4f0ea else 0x0c0e0d) else if (look.light) 0xe9ecf5 else 0x0c0d13;
}
fn parts(c: u24) [3]f32 {
    return .{ @floatFromInt(c >> 16), @floatFromInt(c >> 8 & 0xff), @floatFromInt(c & 0xff) };
}

/// Paints `width` × `height` solid pixels.
pub fn paint(pixels: []u32, width: u32, height: u32, name: Name, look: *const Look) void {
    std.debug.assert(pixels.len >= @as(usize, width) * height);
    switch (name) {
        .plain => @memset(pixels[0 .. @as(usize, width) * height], 0xff000000 | @as(u32, look.plain)),
        .horizon => horizon(pixels, width, height, look),
        .fold => fold(pixels, width, height),
        else => light(pixels, width, height, layersOf(name, look), look),
    }
}

const n = 8;
const V = @Vector(n, f32);
const U = @Vector(n, u32);
const I = @Vector(n, i32);

fn s(v: f32) V {
    return @splat(v);
}

// ── lights over each other ───────────────────────────────────────────────────────────────────

const fineness = 1024;
/// The colours from a layer's beginning to its end.
const Ramp = [fineness + 1][4]f32;

fn rampOf(stops: []const Stop, look: *const Look, out: *Ramp) void {
    for (out, 0..) |*o, i| {
        const at = @as(f32, @floatFromInt(i)) * (100.0 / @as(f32, fineness));
        var k: usize = 0;
        while (k + 1 < stops.len and at > stops[k + 1][0]) k += 1;
        const a = colorOf(stops[k][1], look);
        if (k + 1 == stops.len or at <= stops[k][0]) {
            o.* = a;
            continue;
        }
        const b = colorOf(stops[k + 1][1], look);
        const f = (at - stops[k][0]) / (stops[k + 1][0] - stops[k][0]);
        for (o, a, b) |*v, x, y| v.* = x + (y - x) * f;
    }
}

fn light(pixels: []u32, width: u32, height: u32, layers: []const Layer, look: *const Look) void {
    const w: f32 = @floatFromInt(width);
    const h: f32 = @floatFromInt(height);
    const most = 5;
    var ramps: [most]Ramp = undefined;
    for (layers, ramps[0..layers.len]) |layer, *r| switch (layer) {
        .round => |g| rampOf(g[2], look, r),
        .straight => |g| rampOf(g[1], look, r),
        .flat => |c| @memset(r, colorOf(c, look)),
    };
    const steps: V = @floatFromInt(std.simd.iota(i32, n));
    for (0..height) |py| {
        const y = @as(f32, @floatFromInt(py)) + 0.5;
        const row = pixels[py * width ..][0..width];
        var px: usize = 0;
        while (px < width) : (px += n) {
            const x = s(@as(f32, @floatFromInt(px)) + 0.5) + steps;
            const many = @min(n, width - px);
            var sum: [n][3]f32 = @splat(@splat(0));
            var i = layers.len;
            while (i > 0) {
                i -= 1;
                const at: V = switch (layers[i]) {
                    .round => |g| at: {
                        const dx = (x - s(g[1][0] / 100 * w)) / s(g[0][0] / 100 * w);
                        const dy = (y - g[1][1] / 100 * h) / (g[0][1] / 100 * h);
                        break :at @sqrt(dx * dx + s(dy * dy));
                    },
                    .straight => |g| at: {
                        const angle = g[0] * std.math.pi / 180;
                        const way = [2]f32{ @sin(angle), -@cos(angle) };
                        const long = @abs(w * way[0]) + @abs(h * way[1]);
                        break :at ((x - s(w / 2)) * s(way[0]) + s((y - h / 2) * way[1])) / s(long) + s(0.5);
                    },
                    .flat => s(0),
                };
                const place: [n]u32 = @as(U, @intCast(@as(I, @intFromFloat(@min(s(fineness), @max(s(0), at * s(fineness) + s(0.5)))))));
                for (0..many) |k| {
                    const c = &ramps[i][place[k]];
                    for (&sum[k], c[0..3]) |*o, v| o.* = o.* * (1 - c[3]) + v;
                }
            }
            // A soft light would show steps: a little noise, less than anybody sees, hides them.
            const grain: [n]f32 = noise(@intCast(px), @intCast(py));
            for (0..many) |k| row[px + k] = pack(sum[k], grain[k]);
        }
    }
}

fn pack(c: [3]f32, grain: f32) u32 {
    var out: u32 = 0xff;
    for (c) |v| out = out << 8 | @as(u32, @intFromFloat(std.math.clamp(v + grain, 0, 255)));
    return out;
}

// ── cloth ────────────────────────────────────────────────────────────────────────────────────

const Cloth = struct {
    /// Its upper edge: a curve from the left to the right. Below it, all is cloth.
    edge: [4][2]f32,
    /// Where its colours begin and end, in parts of its own width and height.
    from: [2]f32,
    to: [2]f32,
    stops: []const Stop,
};
const sea = [_]Stop{ .{ 0, own(0x080f25) }, .{ 42, own(0x131940) }, .{ 66, own(0x443994) }, .{ 100, own(0x080d24) } };
const cloths = [_]Cloth{
    .{ .edge = .{ .{ 0, 0 }, .{ 533, 0 }, .{ 1067, 0 }, .{ 1600, 0 } }, .from = .{ 0, 0 }, .to = .{ 0.75, 1 }, .stops = &sea },
    .{ .edge = .{ .{ -50, 180 }, .{ 650, 780 }, .{ 870, 58 }, .{ 1700, 0 } }, .from = .{ 0.05, 0.1 }, .to = .{ 0.86, 0.58 }, .stops = &.{ .{ 0, own(0x232465) }, .{ 35, own(0x5654d5) }, .{ 61, own(0xae96fd) }, .{ 79, own(0xf4c2c1) }, .{ 100, own(0xff8556) } } },
    .{ .edge = .{ .{ -50, 205 }, .{ 650, 783 }, .{ 910, 80 }, .{ 1700, 240 } }, .from = .{ 0.1, 0.23 }, .to = .{ 0.8, 0.73 }, .stops = &.{ .{ 0, own(0x0c153a) }, .{ 40, own(0x232882) }, .{ 74, own(0x6767fb) }, .{ 100, own(0xdfb9f8) } } },
    .{ .edge = .{ .{ -50, 215 }, .{ 670, 808 }, .{ 805, 202 }, .{ 1700, 450 } }, .from = .{ 0.3, 1 }, .to = .{ 0.85, 0.12 }, .stops = &.{ .{ 0, own(0x080c26) }, .{ 45, own(0x151c57) }, .{ 75, own(0x3c4adc) }, .{ 100, own(0x707fff) } } },
    .{ .edge = .{ .{ -50, 245 }, .{ 700, 835 }, .{ 740, 337 }, .{ 1700, 730 } }, .from = .{ 0, 0 }, .to = .{ 0.75, 1 }, .stops = &sea },
};
/// The picture they were drawn in. The screen is filled with it, what doesn't fit is cut.
const cloth_size = [2]f32{ 1600, 960 };
const cloth_end = 1050;

fn bezier(p: *const [4][2]f32, at: f32, k: usize) f32 {
    const u = 1 - at;
    return u * u * u * p[0][k] + 3 * u * u * at * p[1][k] + 3 * u * at * at * p[2][k] + at * at * at * p[3][k];
}
/// How high the edge is over `x`, and how steep.
fn edgeAt(c: *const Cloth, x: f32) [2]f32 {
    var low: f32 = 0;
    var top: f32 = 1;
    for (0..20) |_| {
        const mid = (low + top) / 2;
        if (bezier(&c.edge, mid, 0) < x) low = mid else top = mid;
    }
    const at = (low + top) / 2;
    const d = 0.001;
    const a = [2]f32{ @max(0, at - d), @min(1, at + d) };
    return .{ bezier(&c.edge, at, 1), (bezier(&c.edge, a[1], 1) - bezier(&c.edge, a[0], 1)) / (bezier(&c.edge, a[1], 0) - bezier(&c.edge, a[0], 0)) };
}

fn fold(pixels: []u32, width: u32, height: u32) void {
    const w: f32 = @floatFromInt(width);
    const h: f32 = @floatFromInt(height);
    const k = @max(w / cloth_size[0], h / cloth_size[1]);
    var ramps: [cloths.len]Ramp = undefined;
    var tops: [cloths.len]f32 = undefined;
    for (&cloths, &ramps, &tops) |*c, *r, *top| {
        rampOf(c.stops, &.{}, r);
        top.* = c.edge[0][1];
        for (0..257) |i| top.* = @min(top.*, bezier(&c.edge, @as(f32, @floatFromInt(i)) / 256, 1));
    }
    for (0..width) |px| {
        const x = (@as(f32, @floatFromInt(px)) + 0.5 - w / 2) / k + cloth_size[0] / 2;
        var edges: [cloths.len][2]f32 = undefined;
        for (&cloths, &edges) |*c, *e| {
            const at = edgeAt(c, x);
            e.* = .{ at[0], k / @sqrt(1 + at[1] * at[1]) };
        }
        edges[0] = .{ -1e6, 1 };
        for (0..height) |py| {
            const y = (@as(f32, @floatFromInt(py)) + 0.5 - h / 2) / k + cloth_size[1] / 2;
            var sum: [3]f32 = @splat(0);
            for (&cloths, &edges, &ramps, tops, 0..) |*c, e, *r, top, i| {
                const much = std.math.clamp((y - e[0]) * e[1] + 0.5, 0, 1);
                if (much == 0) continue;
                const left: f32 = if (i == 0) 0 else -50;
                const wide: f32 = if (i == 0) 1600 else 1750;
                const high: f32 = if (i == 0) 960 else cloth_end - top;
                const p = [2]f32{ (x - left) / wide - c.from[0], (y - top) / high - c.from[1] };
                const d = [2]f32{ c.to[0] - c.from[0], c.to[1] - c.from[1] };
                const at = (p[0] * d[0] + p[1] * d[1]) / (d[0] * d[0] + d[1] * d[1]);
                const color = &r[@intFromFloat(std.math.clamp(at, 0, 1) * fineness + 0.5)];
                for (&sum, color[0..3]) |*o, v| o.* += (v - o.*) * much;
            }
            pixels[py * width + px] = pack(sum, noise(@intCast(px), @intCast(py))[0]);
        }
    }
}

// ── Watchtower's light ───────────────────────────────────────────────────────────────────────

/// A wide soft arc from blue to a warm ember, that breaks into fine grain. The first wallpaper of
/// ryo-cage, whose code this is.
fn horizon(pixels: []u32, width: u32, height: u32, look: *const Look) void {
    const w: f32 = @floatFromInt(width);
    const h: f32 = @floatFromInt(height);
    const day = look.light;
    const mint = look.scheme == .mint;
    const paper = parts(if (mint) (if (day) 0xf4fbf7 else 0x101211) else if (day) 0xf1f3f8 else 0x101116);
    const cool = parts(if (mint) (if (day) 0x0a8760 else 0x149e70) else if (day) 0x2639d7 else 0x384bff);
    const deep = parts(if (mint) (if (day) 0x043e2e else 0x053025) else if (day) 0x0d0f3e else 0x120d46);
    const hot = parts(if (mint) (if (day) 0x3cd698 else 0x84ffcc) else if (look.scheme == .pink) (if (day) 0xf6207c else 0xff388f) else 0xff541e);
    const strong: f32 = if (day) 0.96 else 1;
    const steps: V = @floatFromInt(std.simd.iota(i32, n));
    for (0..height) |py| {
        const y = s((@as(f32, @floatFromInt(py)) + 0.5) / h);
        const row = pixels[py * width ..][0..width];
        var px: usize = 0;
        while (px < width) : (px += n) {
            const x = (s(@as(f32, @floatFromInt(px)) + 0.5) + steps) / s(w);
            // Low at the left, higher towards the right, with a slow swell.
            const u = x - s(0.66);
            const top = s(0.80) - s(0.36) * exp(-u * u * s(5.2)) + s(0.035) * swell(x * s(1.7) + s(0.2));
            const above = (top - y) / s(0.235);
            const below = @max(s(0), y - top);
            const sky = exp(-(@max(s(0), above) * @max(s(0), above)) * s(1.9));
            const floor = clamp(s(1) - below * s(0.16));
            const ends = smooth(clamp((x + s(0.10)) / s(0.55))) * smooth(clamp((s(1.18) - x) / s(0.34)));
            const raw = sky * floor * ends;
            const alpha = raw * raw * (s(3) - raw - raw) * s(strong);

            // Warm where it is deepest, blue above, and a dark seam between them.
            const v = x - s(0.70);
            const heart = s(0.30) * exp(-v * v * s(9.5));
            const d = (below - (s(0.52) - heart)) / s(0.085);
            const warm = clamp(s(1) / (s(1) + exp(-d)));
            const seam = exp(-(d + s(1.7)) * (d + s(1.7)) * s(0.16)) * s(if (day) 0.55 else 0.72);
            const pale = clamp(above) * s(if (day) 0.30 else 0.16);

            const grain = noise(@intCast(px), @intCast(py));
            // Dense light is whole, thin light falls apart into dots.
            const thin = clamp((alpha * s(1.42) - grain) / s(0.42));
            const much = s(0.42) * alpha + s(0.58) * thin * clamp(alpha * s(1.25));
            const jitter = (grain - s(0.5)) * s(if (day) 20 else 26) * much;
            var out: U = @splat(0xff);
            inline for (0..3) |k| {
                var c = s(cool[k]) + (s(hot[k]) - s(cool[k])) * warm;
                c += (s(deep[k]) - c) * seam;
                c += (s(255) - c) * pale;
                const page = s(paper[k]);
                const fits = @min(s(255), @max(s(0), page + (c - page) * much + jitter + s(0.5)));
                out = out << @splat(8) | @as(U, @intCast(@as(I, @intFromFloat(fits))));
            }
            const left = width - px;
            if (left >= n) row[px..][0..n].* = out else for (row[px..], 0..) |*pixel, i| {
                pixel.* = @as([n]u32, out)[i];
            }
        }
    }
}

fn clamp(v: V) V {
    return @min(s(1), @max(s(0), v));
}
fn smooth(v: V) V {
    return v * v * (s(3) - v - v);
}
/// A slow wave, from -1 to 1, one for each whole number.
fn swell(v: V) V {
    const half = (v - @floor(v)) * s(2) - s(1);
    return s(4) * half * (s(1) - @abs(half));
}
fn exp(v: V) V {
    const x = @max(s(-80), @min(s(80), v)) * s(std.math.log2e);
    const whole = @floor(x);
    const part = x - whole;
    const p = s(1) + part * (s(0.695556) + part * (s(0.226173) + part * s(0.0781455)));
    const bits: U = @intCast(@as(I, @intFromFloat(whole)) + @as(I, @splat(127)));
    return p * @as(V, @bitCast(bits << @splat(23)));
}
/// From 0 to 1, a different one for each pixel, and always the same one.
fn noise(x: u32, y: u32) V {
    const steps: U = std.simd.iota(u32, n);
    var v = (@as(U, @splat(x)) +% steps) *% @as(U, @splat(0x9e3779b1)) +% @as(U, @splat(y *% 0x85ebca77));
    v ^= v >> @splat(15);
    v *%= @splat(0x2c1b3c6d);
    v ^= v >> @splat(12);
    v *%= @splat(0x297a2d39);
    v ^= v >> @splat(15);
    return @as(V, @floatFromInt(@as(I, @intCast(v >> @splat(8))))) * s(1.0 / 16777216.0);
}

const t = std.testing;

test "every one is solid at any width, and each design has its own" {
    const gpa = t.allocator;
    for (std.enums.values(Name)) |name| for ([_]u32{ 1, 7, 8, 333 }) |w| {
        const pixels = try gpa.alloc(u32, w * 90);
        defer gpa.free(pixels);
        var seen: [4]u64 = undefined;
        for ([_]Look{ .{}, .{ .light = true }, .{ .scheme = .mint }, .{ .scheme = .pink } }, &seen) |look, *print| {
            @memset(pixels, 0);
            paint(pixels, w, 90, name, &look);
            for (pixels) |p| try t.expectEqual(@as(u32, 0xff), p >> 24);
            print.* = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(pixels));
        }
        if (w == 333 and name != .plain and name != .fold) {
            try t.expect(seen[0] != seen[1] and seen[0] != seen[2]);
            if (name != .deep) try t.expect(seen[0] != seen[3]);
        }
    };
}

test "colours lie where the design has them" {
    const w = 482;
    var pixels: [w * 236]u32 = undefined;
    const day: Look = .{ .light = true };
    const mint: Look = .{ .scheme = .mint };
    // Read from the design's own pictures of this size.
    const places = [3][2]u32{ .{ 100, 225 }, .{ 240, 150 }, .{ 440, 60 } };
    for ([_]struct { Name, Look, [3]u24 }{
        .{ .afterglow, .{}, .{ 0xec5233, 0x0d0d20, 0x0c0d1f } },
        .{ .afterglow, .{ .light = true, .scheme = .mint }, .{ 0x36cf9a, 0xccefe0, 0xdbf3e8 } },
        .{ .glow, .{ .scheme = .pink }, .{ 0xc83592, 0x0f0d2f, 0x0c0d13 } },
        .{ .dawn, day, .{ 0xb484b3, 0xc2cbfb, 0xe9ecf5 } },
        .{ .side, mint, .{ 0x0c0e0d, 0x0c0e0d, 0x042b20 } },
        .{ .two, day, .{ 0xf2af9f, 0xe9ecf5, 0x9aa7ff } },
        .{ .deep, .{}, .{ 0x1c1e78, 0x110d3f, 0x0c0d13 } },
        .{ .fold, .{}, .{ 0x332e77, 0x24245e, 0x5253d5 } },
        .{ .plain, .{ .plain = 0x123456 }, @splat(0x123456) },
    }) |c| {
        paint(&pixels, w, 236, c[0], &c[1]);
        for (places, c[2]) |p, want| for (parts(want), parts(@truncate(pixels[p[1] * w + p[0]]))) |x, y| try t.expectApproxEqAbs(x, y, 2);
    }
}
