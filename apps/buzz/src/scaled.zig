//! Pictures at the size they are drawn, kept while they are shown: scaling one costs many times
//! what copying it does, and every redraw shows all of them.

const std = @import("std");
const zui = @import("zui");

const Image = zui.draw.canvas.Image;

pub const Scaled = struct {
    gpa: std.mem.Allocator,
    all: std.ArrayList(Kept) = .empty,

    const Kept = struct { of: [*]const u32, id: u64, image: Image, drawn: bool };

    pub fn deinit(s: *Scaled) void {
        for (s.all.items) |k| s.gpa.free(k.image.pixels);
        s.all.deinit(s.gpa);
    }

    /// `image` as `w` × `h` pixels; null when there is no memory for it.
    pub fn get(s: *Scaled, image: Image, w: u32, h: u32) ?Image {
        if (image.width == w and image.height == h) return image;
        for (s.all.items) |*k| if (k.of == image.pixels.ptr and k.id == image.id and k.image.width == w and k.image.height == h) {
            k.drawn = true;
            return k.image;
        };
        const pixels = s.gpa.alloc(u32, @as(usize, w) * h) catch return null;
        scale(pixels, w, image, h);
        const new: Image = .{ .pixels = pixels, .width = w, .height = h };
        s.all.append(s.gpa, .{ .of = image.pixels.ptr, .id = image.id, .image = new, .drawn = true }) catch {
            s.gpa.free(pixels);
            return null;
        };
        return new;
    }

    /// After drawing: what wasn't shown this time goes.
    pub fn end(s: *Scaled) void {
        var n = s.all.items.len;
        while (n > 0) {
            n -= 1;
            const k = &s.all.items[n];
            if (!k.drawn) s.gpa.free(s.all.swapRemove(n).image.pixels) else k.drawn = false;
        }
    }
};

/// Where a pixel of the new size falls in the old one: between `at` and `next`, `part` 256ths on.
const Between = struct { at: u32, next: u32, part: u32 };

fn between(n: usize, new: u32, old: u32) Between {
    // In 256ths of an old pixel, middle to middle.
    const mid = @as(i64, @intCast(((2 * @as(u64, n) + 1) * old * 128 + new / 2) / new)) - 128;
    const x: u32 = @intCast(std.math.clamp(mid, 0, @as(i64, old - 1) * 256));
    return .{ .at = x / 256, .next = @min(x / 256 + 1, old - 1), .part = x % 256 };
}

/// Smoothly, as zui's `Canvas.image`.
fn scale(out: []u32, w: u32, image: Image, h: u32) void {
    const Four = @Vector(4, u32);
    const stride = if (image.stride == 0) image.width else image.stride;
    for (0..h) |y| {
        const v = between(y, h, image.height);
        const above = image.pixels[v.at * stride ..][0..image.width];
        const below = image.pixels[v.next * stride ..][0..image.width];
        const down: Four = @splat(v.part);
        for (out[y * w ..][0..w], 0..) |*to, x| {
            const s = between(x, w, image.width);
            const right: Four = @splat(s.part);
            const whole: Four = @splat(256);
            const top = split(above[s.at]) *% (whole -% right) +% split(above[s.next]) *% right;
            const bottom = split(below[s.at]) *% (whole -% right) +% split(below[s.next]) *% right;
            const mixed = (top *% (whole -% down) +% bottom *% down +% @as(Four, @splat(1 << 15))) >> @splat(16);
            to.* = @bitCast(@as(@Vector(4, u8), @truncate(mixed)));
        }
    }
}

fn split(pixel: u32) @Vector(4, u32) {
    return @as(@Vector(4, u8), @bitCast(pixel));
}

test "scaled as the canvas scales, once, and let go when no longer shown" {
    const gpa = std.testing.allocator;
    var random: std.Random.DefaultPrng = .init(7);
    var from: [40 * 31]u32 = undefined;
    for (&from) |*p| p.* = 0xff000000 | @as(u32, random.random().int(u24));
    var s: Scaled = .{ .gpa = gpa };
    defer s.deinit();
    // Part of a larger picture, made smaller and larger.
    const image: Image = .{ .pixels = from[41..], .width = 36, .height = 29, .stride = 40 };
    for ([_][2]u32{ .{ 23, 17 }, .{ 36, 11 }, .{ 90, 77 }, .{ 1, 1 } }) |size| {
        const w, const h = size;
        const theirs = try gpa.alloc(u32, w * h);
        defer gpa.free(theirs);
        @memset(theirs, 0);
        var canvas: zui.draw.Canvas = .init(theirs, w, h, .argb8888, .whole(1));
        canvas.image(.{ .w = @floatFromInt(w), .h = @floatFromInt(h) }, 0, 2, image, 1);
        const ours = s.get(image, w, h).?;
        for (ours.pixels, theirs) |a, b| for (@as([4]u8, @bitCast(a)), @as([4]u8, @bitCast(b))) |x, y| try std.testing.expect(@max(x, y) - @min(x, y) <= 2);
        try std.testing.expectEqual(ours.pixels.ptr, s.get(image, w, h).?.pixels.ptr);
    }
    try std.testing.expectEqual(image.pixels.ptr, s.get(image, 36, 29).?.pixels.ptr);
    try std.testing.expectEqual(4, s.all.items.len);
    s.end();
    _ = s.get(image, 90, 77);
    s.end();
    try std.testing.expectEqual(1, s.all.items.len);
    s.end();
    try std.testing.expectEqual(0, s.all.items.len);
}
