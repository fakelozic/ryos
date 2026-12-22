//! The Glow look's light: blue that rises behind the keys, orange low in it, both breaking into
//! fine grain. The grain, the inks and how they meet are Watchtower's (its `src/glow.zig`, the
//! picture on its first page); the shape here stands still. It is painted into pixels of its own,
//! clear where there is no light, and only again when the scale, the mode or a wider window asks.

const std = @import("std");

const n = 8;
const V = @Vector(n, f32);
const U = @Vector(n, u32);

pub const Picture = struct {
    /// Device pixels.
    width: u32,
    height: u32,
    /// Device pixels for a logical one.
    scale: f32,
    dark: bool,
    /// How big the shape is: 1 behind the keys, less in a small picture of it.
    size: f32 = 1,

    /// How tall the light needs it to be, logical pixels, at size 1.
    pub const tall = 232;
};

const Ink = struct { blue: [3]f32, deep: [3]f32, warm: [3]f32, dark: f32, low: f32 };
const light_ink: Ink = .{ .blue = .{ 38, 57, 215 }, .deep = .{ 13, 15, 62 }, .warm = .{ 255, 84, 30 }, .dark = 0.0, .low = 0.56 };
const dark_ink: Ink = .{ .blue = .{ 56, 75, 255 }, .deep = .{ 18, 13, 70 }, .warm = .{ 255, 84, 30 }, .dark = 0.64, .low = 0.22 };

/// How high the blue and the orange reach at `u` from the right edge, logical pixels at size 1.
fn heights(u: f32) [2]f32 {
    const right = @exp(-u * u / (2 * 120 * 120));
    const wave = 13 * @sin(u / 41 + 0.6) + 8 * @sin(u / 23 + 2.1);
    const blue = 62 + 74 * right + wave;
    const hill = (u - 205) / 88;
    const far = (u - 520) / 120;
    const orange = 12 + 58 * @exp(-hill * hill) + 40 * @exp(-far * far) + 5 * @sin(u / 29);
    return .{ blue, orange };
}

pub const Painter = struct {
    gpa: std.mem.Allocator,
    pixels: []u32 = &.{},
    /// What is painted, and a number that is new each time.
    now: ?Picture = null,
    id: u64 = 0,

    pub fn deinit(p: *Painter) void {
        p.forget();
    }
    /// Gives the pixels back: the look isn't shown.
    pub fn forget(p: *Painter) void {
        p.gpa.free(p.pixels);
        p.pixels = &.{};
        p.now = null;
    }

    /// Paints `pic` unless it is there: premultiplied, the shape at the right and the bottom.
    pub fn want(p: *Painter, pic: Picture) error{OutOfMemory}!void {
        if (p.now) |x| if (std.meta.eql(x, pic)) return;
        const w: usize = pic.width;
        const h: usize = pic.height;
        if (p.pixels.len != w * h) {
            p.forget();
            p.pixels = try p.gpa.alloc(u32, w * h);
        }
        p.now = pic;
        p.id += 1;

        // From here on in the shape's own units.
        const unit = 1 / (pic.scale * pic.size);
        const ink: *const Ink = if (pic.dark) &dark_ink else &light_ink;
        const one: V = @splat(1);
        const nil: V = @splat(0);
        const steps: V = std.simd.iota(f32, n);
        var x: usize = 0;
        while (x < w) : (x += n) {
            // A step of eight pixels shares its heights: they change slowly.
            const u = (@as(f32, @floatFromInt(w - @min(w, x))) - n / 2) * unit;
            const a, const b = heights(u);
            const a1, const b1 = heights(u - n * unit);
            const along = (steps + @as(V, @splat(0.5 - n / 2))) * @as(V, @splat(1.0 / @as(f32, n)));
            const all = @as(V, @splat(a)) + @as(V, @splat(a1 - a)) * along;
            const low = @as(V, @splat(b)) + @as(V, @splat(b1 - b)) * along;
            const rise = 1 / (24 + 22 * @min(1, a / 110));
            const seam = 1 / (12 + 0.34 * @abs(a - b));
            const left = @min(n, w - x);
            for (0..h) |py| {
                const row = p.pixels[py * w + x ..];
                const y: V = @splat((@as(f32, @floatFromInt(h - py)) - 0.5) * unit);
                const over = @max(nil, (y - all) * @as(V, @splat(rise)));
                if (@reduce(.And, over > @as(V, @splat(1.95)))) {
                    @memset(row[0..left], 0);
                    continue;
                }
                // It has faded before the picture's top edge.
                const roof: f32 = @min(1, (@as(f32, @floatFromInt(py)) + 0.5) * unit / 24);
                var alpha = @as(V, @splat(roof)) * exp(over * over * @as(V, @splat(-1.45)));
                alpha = alpha * alpha * (@as(V, @splat(3)) - alpha - alpha);
                // Counted from the right, as the shape: it stands still in a window made wider.
                const grain = noise(@as(u32, @intCast(x)) -% pic.width, @as(u32, @intCast(py)) -% pic.height);
                var g = @as(V, @splat(0.42)) * alpha + @as(V, @splat(0.58)) * clamp01((alpha * @as(V, @splat(1.42)) - grain) * @as(V, @splat(1.0 / 0.42)));
                g = @select(f32, g < @as(V, @splat(0.002)), nil, g);

                const mix = clamp01(low * @as(V, @splat(0.125))) / (one + exp((y - low) * @as(V, @splat(1.0 / 11.0))));
                const away = (y - (all + low) * @as(V, @splat(0.49))) * @as(V, @splat(seam));
                const mid = exp(-away * away) * @as(V, @splat(ink.dark));
                const pale = @min(one, over) * @as(V, @splat(0.36)) + clamp01(one - y / (low * @as(V, @splat(0.6)) + @as(V, @splat(7)))) * @as(V, @splat(ink.low)) * mix;
                const jitter = (grain - @as(V, @splat(0.5))) * @as(V, @splat(39));
                var out: U = @intFromFloat(g * @as(V, @splat(255)) + @as(V, @splat(0.5)));
                inline for (0..3) |k| {
                    const blue: V = @splat(ink.blue[k]);
                    var v = blue + (@as(V, @splat(ink.warm[k])) - blue) * mix;
                    v += (@as(V, @splat(ink.deep[k])) - v) * mid;
                    v += (@as(V, @splat(255)) - v) * pale + jitter;
                    v = @min(@as(V, @splat(255)), @max(nil, v)) * g;
                    out = (out << @splat(8)) | @as(U, @intFromFloat(v + @as(V, @splat(0.5))));
                }
                const pixels: [n]u32 = out;
                @memcpy(row[0..left], pixels[0..left]);
            }
        }
    }
};

fn clamp01(v: V) V {
    return @min(@as(V, @splat(1)), @max(@as(V, @splat(0)), v));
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

/// The grain at eight pixels from (x, y), 0 to 1: always the same there.
fn noise(x: u32, y: u32) V {
    var v = (@as(U, @splat(x)) +% std.simd.iota(u32, n)) *% @as(U, @splat(0x9e3779b1)) +% @as(U, @splat(y *% 0x85ebca77));
    v ^= v >> @splat(15);
    v *%= @splat(0x2c1b3c6d);
    v ^= v >> @splat(12);
    v *%= @splat(0x297a2d39);
    v ^= v >> @splat(15);
    return @as(V, @floatFromInt(@as(@Vector(n, i32), @intCast(v >> @splat(8))))) * @as(V, @splat(1.0 / 16777216.0));
}

const testing = std.testing;

test "painted once, clear at its top, premultiplied, and the same at the right however wide" {
    var p: Painter = .{ .gpa = testing.allocator };
    defer p.deinit();
    var q: Painter = .{ .gpa = testing.allocator };
    defer q.deinit();
    for ([_]bool{ true, false }) |dark| for ([_]f32{ 1, 1.25, 2 }) |scale| {
        const h: u32 = @intFromFloat(@ceil(Picture.tall * scale));
        try p.want(.{ .width = 256, .height = h, .scale = scale, .dark = dark });
        const id = p.id;
        try p.want(.{ .width = 256, .height = h, .scale = scale, .dark = dark });
        try testing.expectEqual(id, p.id);
        try q.want(.{ .width = 520, .height = h, .scale = scale, .dark = dark });
        for (p.pixels[0..256]) |x| try testing.expectEqual(@as(u32, 0), x);
        var lit: usize = 0;
        for (p.pixels) |x| {
            const a = x >> 24;
            lit += @intFromBool(a > 0);
            for ([_]u5{ 16, 8, 0 }) |s| try testing.expect(x >> s & 255 <= a);
        }
        try testing.expect(lit > p.pixels.len / 4);
        for (0..h) |y| try testing.expectEqualSlices(u32, p.pixels[y * 256 ..][0..256], q.pixels[y * 520 + 264 ..][0..256]);
    };
    // An odd width, and a small picture of it.
    try p.want(.{ .width = 109, .height = 86, .scale = 1, .dark = true, .size = 0.37 });
    try testing.expectEqual(@as(usize, 109 * 86), p.pixels.len);
    p.forget();
    try testing.expectEqual(@as(usize, 0), p.pixels.len);
}
