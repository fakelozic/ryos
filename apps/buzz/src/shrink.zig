//! Making a picture smaller by area: every pixel is the mean of all that it covers, so that nothing
//! thin gets lost, whatever the size.

const std = @import("std");

/// How big `w`×`h` is when its longest side is `side` at most.
pub fn fit(w: u32, h: u32, side: u32) [2]u32 {
    return if (@max(w, h) <= side) .{ w, h } else scaled(w, h, side);
}

/// How big it is when its longest side is `side`, whether that is less or more.
pub fn scaled(w: u32, h: u32, side: u32) [2]u32 {
    const long = @max(w, h);
    const other: u32 = @intCast((@as(u64, @min(w, h)) * side + long / 2) / long);
    return if (w > h) .{ side, @max(other, 1) } else .{ @max(other, 1), side };
}

const Sum = @Vector(4, f32);

/// The pixels of a row or a column that one new pixel covers: `from..to`, the first and the last of
/// them only in part.
const Span = struct {
    from: u32,
    to: u32,
    first: f32,
    last: f32,

    fn of(i: usize, new: usize, old: usize) Span {
        const from = i * old;
        const to = from + old;
        return .{
            .from = @intCast(from / new),
            .to = @intCast(std.math.divCeil(usize, to, new) catch unreachable),
            .first = 1 - @as(f32, @floatFromInt(from % new)) / @as(f32, @floatFromInt(new)),
            .last = if (to % new == 0) 1 else @as(f32, @floatFromInt(to % new)) / @as(f32, @floatFromInt(new)),
        };
    }
    fn weight(s: Span, at: usize) f32 {
        return if (at == s.from) s.first else if (at + 1 == s.to) s.last else 1;
    }
};

/// Fills `to` (`tw`×`th`) from the premultiplied `from` (`fw`×`fh`), which is no smaller.
pub fn shrink(gpa: std.mem.Allocator, to: []u32, tw: usize, th: usize, from: []const u32, fw: usize, fh: usize) error{OutOfMemory}!void {
    std.debug.assert(tw > 0 and th > 0 and tw <= fw and th <= fh);
    const spans = try gpa.alloc(Span, tw);
    defer gpa.free(spans);
    for (spans, 0..) |*s, x| s.* = .of(x, tw, fw);
    const sums = try gpa.alloc(Sum, tw);
    defer gpa.free(sums);
    const each = @as(f32, @floatFromInt(tw)) / @as(f32, @floatFromInt(fw)) * @as(f32, @floatFromInt(th)) / @as(f32, @floatFromInt(fh));
    for (0..th) |y| {
        const down: Span = .of(y, th, fh);
        @memset(sums, @splat(0));
        for (down.from..down.to) |fy| {
            const row = from[fy * fw ..][0..fw];
            const weight: Sum = @splat(down.weight(fy));
            for (sums, spans) |*sum, s| {
                var part = parts(row[s.from]) * @as(Sum, @splat(s.first));
                if (s.to - s.from > 1) {
                    for (row[s.from + 1 .. s.to - 1]) |p| part += parts(p);
                    part += parts(row[s.to - 1]) * @as(Sum, @splat(s.last));
                }
                sum.* += part * weight;
            }
        }
        for (to[y * tw ..][0..tw], sums) |*p, sum| {
            const mean: @Vector(4, u8) = @trunc(@min(sum * @as(Sum, @splat(each)) + @as(Sum, @splat(0.5)), @as(Sum, @splat(255))));
            p.* = @bitCast(mean);
        }
    }
}

fn parts(p: u32) Sum {
    return @floatFromInt(@as(@Vector(4, u8), @bitCast(p)));
}

test "sizes" {
    const T = [2]u32;
    try std.testing.expectEqual(T{ 100, 50 }, fit(100, 50, 100));
    try std.testing.expectEqual(T{ 256, 171 }, fit(6000, 4000, 256));
    try std.testing.expectEqual(T{ 171, 256 }, fit(4000, 6000, 256));
    try std.testing.expectEqual(T{ 24, 1 }, fit(100_000, 1, 24));
    try std.testing.expectEqual(T{ 8, 8 }, fit(9, 9, 8));
    try std.testing.expectEqual(T{ 614, 235 }, scaled(5640, 2160, 614));
    try std.testing.expectEqual(T{ 40, 80 }, scaled(10, 20, 80));
}

test "shrinking keeps the mean, the edges and what is thin" {
    const gpa = std.testing.allocator;
    var rnd = std.Random.DefaultPrng.init(3);
    // Every size against the plain sum over the area, exactly.
    for (0..200) |_| {
        const fw = rnd.random().intRangeAtMost(usize, 1, 40);
        const fh = rnd.random().intRangeAtMost(usize, 1, 40);
        const tw = rnd.random().intRangeAtMost(usize, 1, fw);
        const th = rnd.random().intRangeAtMost(usize, 1, fh);
        const from = try gpa.alloc(u32, fw * fh);
        defer gpa.free(from);
        for (from) |*p| {
            const a = rnd.random().int(u8);
            p.* = @as(u32, a) << 24 | @as(u32, rnd.random().uintAtMost(u8, a)) << 16 | @as(u32, a / 2) << 8 | rnd.random().uintAtMost(u8, a);
        }
        const to = try gpa.alloc(u32, tw * th);
        defer gpa.free(to);
        try shrink(gpa, to, tw, th, from, fw, fh);
        for (0..th) |y| for (0..tw) |x| {
            var sum: [4]u64 = @splat(0);
            for (0..fh) |fy| for (0..fw) |fx| {
                const wide = @min((x + 1) * fw, (fx + 1) * tw) -| @max(x * fw, fx * tw);
                const tall = @min((y + 1) * fh, (fy + 1) * th) -| @max(y * fh, fy * th);
                for (&sum, @as([4]u8, @bitCast(from[fy * fw + fx]))) |*s, c| s.* += c * wide * tall;
            };
            const got: [4]u8 = @bitCast(to[y * tw + x]);
            for (sum, got) |s, c| try std.testing.expect(@abs(@as(f64, @floatFromInt(s)) / @as(f64, @floatFromInt(fw * fh)) - @as(f64, @floatFromInt(c))) < 0.51);
            // Still premultiplied.
            for (got[0..3]) |c| try std.testing.expect(c <= got[3]);
        };
    }
}
