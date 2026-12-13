//! Pictures onto the window, at any size. Two ways: `rough` (bilinear, fast enough for every
//! frame of a zoom) and `sharp` (Catmull-Rom, for the picture at rest). At 100 % both copy the
//! pixels as they are; from 4x up the pixels show as squares.

const std = @import("std");
const View = @import("view.zig").View;
const pages = std.heap.page_allocator;

/// Where pixels turn into squares.
const squares = 4;

pub const Level = struct { pixels: []const u32, w: usize, h: usize };

/// The picture and its halves, quarters and so on, so shrinking never skips pixels.
pub const Pyramid = struct {
    levels: [12]Level = undefined,
    count: usize = 0,
    solid: bool = true,

    pub fn init(pixels: []const u32, w: usize, h: usize, solid: bool) error{OutOfMemory}!Pyramid {
        var p: Pyramid = .{ .solid = solid, .count = 1 };
        errdefer p.deinit();
        p.levels[0] = .{ .pixels = pixels, .w = w, .h = h };
        while (p.count < p.levels.len) {
            const up = p.levels[p.count - 1];
            if (@max(up.w, up.h) <= 64) break;
            const nw = (up.w + 1) / 2;
            const nh = (up.h + 1) / 2;
            p.levels[p.count] = .{ .pixels = try pages.alloc(u32, nw * nh), .w = nw, .h = nh };
            p.count += 1;
        }
        p.fill();
        return p;
    }

    /// Another frame of the same size.
    pub fn set(p: *Pyramid, pixels: []const u32) void {
        p.levels[0].pixels = pixels;
        p.fill();
    }

    fn fill(p: *Pyramid) void {
        for (1..p.count) |i| halve(@constCast(p.levels[i].pixels), p.levels[i - 1]);
    }

    /// Frees the smaller ones; the picture itself is its owner's.
    pub fn deinit(p: *Pyramid) void {
        for (1..p.count) |i| pages.free(p.levels[i].pixels);
        p.count = 0;
    }

    /// The smallest level that still has `per` pixels or more for each one on the screen.
    fn pick(p: *const Pyramid, s: f64, per: f64) usize {
        var i: usize = 0;
        var have = s * per;
        while (have * 2 <= 1 and i + 1 < p.count) : (i += 1) have *= 2;
        return i;
    }
};

const lo: u32 = 0x00ff00ff;

fn halve(out: []u32, up: Level) void {
    const w = (up.w + 1) / 2;
    const h = (up.h + 1) / 2;
    for (0..h) |y| {
        const a = up.pixels[y * 2 * up.w ..][0..up.w];
        const b = up.pixels[@min(y * 2 + 1, up.h - 1) * up.w ..][0..up.w];
        const row = out[y * w ..][0..w];
        for (row[0 .. up.w / 2], 0..) |*o, x| o.* = mean(a[x * 2], a[x * 2 + 1], b[x * 2], b[x * 2 + 1]);
        if (up.w & 1 == 1) row[w - 1] = mean(a[up.w - 1], a[up.w - 1], b[up.w - 1], b[up.w - 1]);
    }
}

inline fn mean(a: u32, b: u32, c: u32, d: u32) u32 {
    const rb = (a & lo) + (b & lo) + (c & lo) + (d & lo) + 0x00020002;
    const ag = ((a >> 8) & lo) + ((b >> 8) & lo) + ((c >> 8) & lo) + ((d >> 8) & lo) + 0x00020002;
    return ((rb >> 2) & lo) | ((ag >> 2) & lo) << 8;
}

/// `a` to `b` by `f` in 0..256, each channel.
inline fn lerp(T: type, a: T, b: T, f: T, comptime eight: anytype, mask: T) T {
    const inv = (if (T == u32) @as(u32, 256) else @as(T, @splat(256))) - f;
    const rb = ((a & mask) * inv + (b & mask) * f) >> eight;
    const ag = ((a >> eight) & mask) * inv + ((b >> eight) & mask) * f;
    return (rb & mask) | (ag & ~mask);
}

const V = @Vector(8, u32);

/// A whole row from `a` to `b`.
pub fn mixRow(out: []u32, a: []const u32, b: []const u32, f: u32) void {
    var i: usize = 0;
    while (i + 8 <= out.len) : (i += 8) {
        const x: V = a[i..][0..8].*;
        const y: V = b[i..][0..8].*;
        out[i..][0..8].* = lerp(V, x, y, @splat(f), @as(@Vector(8, u5), @splat(8)), @splat(lo));
    }
    while (i < out.len) : (i += 1) out[i] = lerp(u32, a[i], b[i], f, 8, lo);
}

pub const Target = struct { pixels: []u32, w: usize, h: usize };

/// What is behind and around the picture.
pub const Ground = struct {
    /// Around it, premultiplied.
    around: u32,
    /// Seen through it: two close greys in squares this big.
    squares: usize = 10,
    grey: [2]u32 = .{ 0xff3b3b3e, 0xff444448 },
};

pub const Span = struct { from: usize, to: usize };

/// The window pixels the picture covers along one axis, on whole pixels so its edges are crisp.
fn span(origin: f64, size: f64, window: usize) Span {
    const w: f64 = @floatFromInt(window);
    var a = @round(origin);
    var b = @round(origin + size);
    // A window made for the picture can miss it by a rounded-off pixel: no hairline there.
    if (@abs(a) <= 1.5 and @abs(b - w) <= 1.5) {
        a = 0;
        b = w;
    }
    const from: usize = @trunc(std.math.clamp(a, 0, w));
    const to: usize = @trunc(std.math.clamp(@max(b, a + 1), 0, w));
    return .{ .from = from, .to = @max(from, to) };
}

pub const Quality = enum { rough, sharp };

/// True if the picture covered the whole window and can't be seen through.
pub fn paint(t: Target, p: *const Pyramid, v: View, quality: Quality, ground: Ground) error{OutOfMemory}!bool {
    const window = [2]f64{ @floatFromInt(t.w), @floatFromInt(t.h) };
    const top = p.levels[0];
    var o = v.origin(window);
    // At 100 % every picture pixel is exactly one screen pixel.
    const exact = @abs(v.s - 1) < 1e-6;
    if (exact or quality == .sharp) o = .{ @round(o[0]), @round(o[1]) };
    const sx = span(o[0], @as(f64, @floatFromInt(top.w)) * v.s, t.w);
    const sy = span(o[1], @as(f64, @floatFromInt(top.h)) * v.s, t.h);

    for (0..t.h) |y| {
        const row = t.pixels[y * t.w ..][0..t.w];
        if (y < sy.from or y >= sy.to) {
            @memset(row, ground.around);
        } else {
            @memset(row[0..sx.from], ground.around);
            @memset(row[sx.to..], ground.around);
        }
    }
    if (sx.from == sx.to or sy.from == sy.to) return false;

    if (exact or v.s >= squares) {
        try nearest(t, top, v.s, o, sx, sy);
    } else {
        // A level is a little soft by itself: at rest the better filter does that work instead.
        const i = p.pick(v.s, if (quality == .sharp) 2 else 1);
        const s = v.s * @as(f64, @floatFromInt(@as(usize, 1) << @intCast(i)));
        switch (quality) {
            .rough => try bilinear(t, p.levels[i], s, o, sx, sy),
            .sharp => try cubic(t, p.levels[i], s, o, sx, sy),
        }
    }
    if (!p.solid) for (sy.from..sy.to) |y| {
        for (t.pixels[y * t.w ..][sx.from..sx.to], sx.from..) |*px, x| {
            const left = 255 - (px.* >> 24);
            if (left == 0) continue;
            // The squares start at the picture's corner, so they move along with it.
            const g = ground.grey[((x - sx.from) / ground.squares + (y - sy.from) / ground.squares) & 1];
            const k = left + (left >> 7);
            px.* = px.* +| ((((g & lo) * k >> 8) & lo) | ((((g >> 8) & lo) * k) & ~lo));
            px.* |= 0xff000000;
        }
    };
    return sx.from == 0 and sy.from == 0 and sx.to == t.w and sy.to == t.h;
}

/// The picture pixel under the middle of window pixel `i`, kept inside the picture.
fn under(i: usize, origin: f64, s: f64, n: usize) usize {
    const at = @floor((@as(f64, @floatFromInt(i)) + 0.5 - origin) / s);
    return @trunc(std.math.clamp(at, 0, @as(f64, @floatFromInt(n - 1))));
}

fn nearest(t: Target, l: Level, s: f64, o: [2]f64, sx: Span, sy: Span) !void {
    const xs = try pages.alloc(u32, sx.to - sx.from);
    defer pages.free(xs);
    for (xs, sx.from..) |*x, i| x.* = @intCast(under(i, o[0], s, l.w));
    const run = xs.len > 0 and xs[xs.len - 1] - xs[0] == xs.len - 1;
    for (sy.from..sy.to) |y| {
        const from = l.pixels[under(y, o[1], s, l.h) * l.w ..][0..l.w];
        const out = t.pixels[y * t.w ..][sx.from..sx.to];
        if (run) @memcpy(out, from[xs[0]..][0..out.len]) else for (out, xs) |*p, x| p.* = from[x];
    }
}

/// A place between two pixels: the first one, and how far to the next in 256ths.
const Between = struct { at: u32, f: u32 };

fn betweenAt(i: usize, origin: f64, s: f64, n: usize) Between {
    const last: f64 = @floatFromInt(n - 1);
    const at = std.math.clamp((@as(f64, @floatFromInt(i)) + 0.5 - origin) / s - 0.5, 0, last);
    const whole = @min(@floor(at), @max(last - 1, 0));
    return .{ .at = @trunc(whole), .f = @trunc((at - whole) * 256) };
}

fn bilinear(t: Target, l: Level, s: f64, o: [2]f64, sx: Span, sy: Span) !void {
    const n = sx.to - sx.from;
    const xs = try pages.alloc(Between, n);
    defer pages.free(xs);
    for (xs, sx.from..) |*x, i| x.* = betweenAt(i, o[0], s, l.w);
    // The last two picture rows, already stretched along x.
    const rows = try pages.alloc(u32, n * 2);
    defer pages.free(rows);
    var have = [2]usize{ std.math.maxInt(usize), std.math.maxInt(usize) };
    for (sy.from..sy.to) |y| {
        const b = betweenAt(y, o[1], s, l.h);
        const want = [2]usize{ b.at, @min(b.at + 1, l.h - 1) };
        for (want) |r| {
            const slot = r & 1;
            if (have[slot] == r) continue;
            have[slot] = r;
            const from = l.pixels[r * l.w ..][0..l.w];
            const step = @intFromBool(l.w > 1);
            for (rows[slot * n ..][0..n], xs) |*p, x| p.* = lerp(u32, from[x.at], from[x.at + step], x.f, 8, lo);
        }
        mixRow(t.pixels[y * t.w ..][sx.from..sx.to], rows[(want[0] & 1) * n ..][0..n], rows[(want[1] & 1) * n ..][0..n], b.f);
    }
}

const F = @Vector(4, f32);
/// The most picture pixels one screen pixel takes along an axis: 4 at 100 %, 8 at 50 %, 16 at 25 %.
const most = 18;
const Taps = struct { at: u32, n: u32, w: [most]f32 };

/// Catmull-Rom weights for window pixel `i`, widened when shrinking so nothing is skipped.
fn tapsAt(i: usize, origin: f64, s: f64, n: usize) Taps {
    const wide = @max(1, 1 / s);
    const mid = (@as(f64, @floatFromInt(i)) + 0.5 - origin) / s;
    const first: i64 = @trunc(@ceil(mid - 2 * wide - 0.5));
    const past: i64 = @trunc(@floor(mid + 2 * wide - 0.5));
    const end: i64 = @intCast(n - 1);
    const at = std.math.clamp(first, 0, end);
    var t: Taps = .{ .at = @intCast(at), .n = 0, .w = @splat(0) };
    var sum: f32 = 0;
    var k = first;
    while (k <= past) : (k += 1) {
        const x: f32 = @floatCast(@abs((@as(f64, @floatFromInt(k)) + 0.5 - mid) / wide));
        const w: f32 = if (x < 1) (1.5 * x - 2.5) * x * x + 1 else if (x < 2) ((-0.5 * x + 2.5) * x - 4) * x + 2 else 0;
        // Past the edge the edge pixel goes on.
        const slot: usize = @intCast(std.math.clamp(k, 0, end) - at);
        if (slot >= most) break;
        t.w[slot] += w;
        t.n = @max(t.n, @as(u32, @intCast(slot)) + 1);
        sum += w;
    }
    for (t.w[0..t.n]) |*w| w.* /= sum;
    return t;
}

fn cubic(t: Target, l: Level, s: f64, o: [2]f64, sx: Span, sy: Span) !void {
    const n = sx.to - sx.from;
    const xs = try pages.alloc(Taps, n);
    defer pages.free(xs);
    for (xs, sx.from..) |*x, i| x.* = tapsAt(i, o[0], s, l.w);
    const ring = 32;
    const rows = try pages.alloc(F, n * ring);
    defer pages.free(rows);
    var have: [ring]usize = @splat(std.math.maxInt(usize));
    for (sy.from..sy.to) |y| {
        const ty = tapsAt(y, o[1], s, l.h);
        for (ty.at..ty.at + ty.n) |r| {
            const slot = r % ring;
            if (have[slot] == r) continue;
            have[slot] = r;
            const from = l.pixels[r * l.w ..][0..l.w];
            for (rows[slot * n ..][0..n], xs) |*p, *x| {
                var sum: F = @splat(0);
                for (from[x.at..][0..x.n], x.w[0..x.n]) |c, w| sum += unpack(c) * @as(F, @splat(w));
                p.* = sum;
            }
        }
        for (t.pixels[y * t.w ..][sx.from..sx.to], 0..) |*p, i| {
            var sum: F = @splat(0);
            for (0..ty.n) |k| sum += rows[(ty.at + k) % ring * n + i] * @as(F, @splat(ty.w[k]));
            p.* = pack(sum);
        }
    }
}

inline fn unpack(c: u32) F {
    return @floatFromInt(@as(@Vector(4, u8), @bitCast(c)));
}

inline fn pack(v: F) u32 {
    // The filter overshoots at hard edges: back into range, and no colour above its alpha.
    const a: F = @splat(std.math.clamp(v[3], 0, 255));
    const c = @min(@max(v, @as(F, @splat(0))), a) + @as(F, @splat(0.5));
    return @bitCast(@as(@Vector(4, u8), @trunc(c)));
}

const testing = std.testing;
const view_mod = @import("view.zig");

fn testPaint(w: usize, h: usize, pw: usize, ph: usize, color: u32, quality: Quality, v: ?View) !void {
    const px = try testing.allocator.alloc(u32, pw * ph);
    defer testing.allocator.free(px);
    @memset(px, color);
    var p: Pyramid = try .init(px, pw, ph, color >> 24 == 255);
    defer p.deinit();
    const out = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(out);
    @memset(out, 0x12345678);
    const pic = [2]f64{ @floatFromInt(pw), @floatFromInt(ph) };
    const win = [2]f64{ @floatFromInt(w), @floatFromInt(h) };
    const at = view_mod.clamp(v orelse view_mod.fit(pic, win), pic, win);
    _ = try paint(.{ .pixels = out, .w = w, .h = h }, &p, at, quality, .{ .around = 0x11111111 });
    for (out) |c| try testing.expect(c != 0x12345678);
    if (color >> 24 != 255) return;
    for (out) |c| if (c != 0x11111111) for (0..4) |k| {
        const d = @as(i32, @intCast((c >> @intCast(k * 8)) & 255)) - @as(i32, @intCast((color >> @intCast(k * 8)) & 255));
        try testing.expect(@abs(d) <= 1);
    };
}

test "one flat colour stays that colour at every size and odd shape" {
    for ([_]Quality{ .rough, .sharp }) |q| {
        for ([_][2]usize{ .{ 1, 1 }, .{ 1, 700 }, .{ 701, 1 }, .{ 333, 77 }, .{ 640, 480 }, .{ 99, 1001 } }) |p| {
            for ([_][2]usize{ .{ 1, 1 }, .{ 240, 160 }, .{ 101, 57 } }) |w| {
                try testPaint(w[0], w[1], p[0], p[1], 0xffc86432, q, null);
                try testPaint(w[0], w[1], p[0], p[1], 0x80402010, q, null);
                for ([_]f64{ 0.013, 0.26, 0.77, 1, 1.9, 4, 31.7 }) |s|
                    try testPaint(w[0], w[1], p[0], p[1], 0xffc86432, q, .{ .s = s, .c = .{ 3, 1e9 } });
            }
        }
    }
}

test "at 100 % the pixels are copied exactly" {
    var px: [64 * 48]u32 = undefined;
    for (&px, 0..) |*p, i| p.* = 0xff000000 | @as(u32, @truncate(i *% 2654435761)) >> 8;
    var p: Pyramid = try .init(&px, 64, 48, true);
    defer p.deinit();
    var out: [64 * 48]u32 = undefined;
    for ([_]Quality{ .rough, .sharp }) |q| {
        try testing.expect(try paint(.{ .pixels = &out, .w = 64, .h = 48 }, &p, .{ .s = 1, .c = .{ 32, 24 } }, q, .{ .around = 0 }));
        try testing.expectEqualSlices(u32, &px, &out);
    }
}

test "grey squares show through, and half of a colour over them" {
    var p: Pyramid = try .init(&.{ 0, 0x80800000 }, 2, 1, false);
    defer p.deinit();
    var out: [2]u32 = undefined;
    _ = try paint(.{ .pixels = &out, .w = 2, .h = 1 }, &p, .{ .s = 1, .c = .{ 1, 0.5 } }, .sharp, .{ .around = 0 });
    try testing.expectEqual(0xff3b3b3e, out[0]);
    try testing.expectEqual(0xff9d1d1e, out[1]);
}

test "mixing two rows hits both ends exactly" {
    var a: [19]u32 = undefined;
    var b: [19]u32 = undefined;
    for (&a, &b, 0..) |*x, *y, i| {
        x.* = @truncate(i *% 2654435761);
        y.* = ~x.*;
    }
    var out: [19]u32 = undefined;
    mixRow(&out, &a, &b, 0);
    try testing.expectEqualSlices(u32, &a, &out);
    mixRow(&out, &a, &b, 256);
    try testing.expectEqualSlices(u32, &b, &out);
}
