//! The small preview of a copied picture. It is as wide as a row of the list: a picture that is wide fills it
//! and loses something above and below, any other is seen whole. It is made once, twice as fine as it is
//! seen, and kept as a PNG beside the picture.

const std = @import("std");
const zui = @import("zui");
const png = @import("pictures").png;
const file = @import("clip_file.zig");
const load = zui.os.load;
const Allocator = std.mem.Allocator;

/// In units, and what is kept is twice that.
pub const wide = 322;
pub const high = 84;

/// No screen is larger, not even three beside each other.
const most_side = 16384;
/// So many dots are read. Each takes four bytes while that lasts.
const most_dots = 40 << 20;

const jpeg = load.Library(struct {
    tjInitDecompress: *const fn () callconv(.c) ?*anyopaque,
    tjDestroy: *const fn (*anyopaque) callconv(.c) c_int,
    tjDecompressHeader3: *const fn (*anyopaque, [*]const u8, c_ulong, *c_int, *c_int, *c_int, *c_int) callconv(.c) c_int,
    tjDecompress2: *const fn (*anyopaque, [*]const u8, c_ulong, [*]u8, c_int, c_int, c_int, c_int, c_int) callconv(.c) c_int,
}, "libturbojpeg.so.0");

pub const Read = struct {
    /// Its dots.
    px: [2]u32,
    /// A PNG, from the allocator. Null: the picture is good, but too large to be read here.
    preview: ?[]u8,
};

/// Looks at a picture an app gave. Null: it is none, or broken.
pub fn read(gpa: Allocator, kind: file.Kind, data: []const u8) ?Read {
    // What is needed for a moment goes back to the system at once.
    const pages = std.heap.page_allocator;
    const px = sizeOf(kind, data) orelse return null;
    if (px[0] == 0 or px[1] == 0) return null;
    if (px[0] > most_side or px[1] > most_side or @as(u64, px[0]) * px[1] > most_dots) return .{ .px = px, .preview = null };
    var part = px;
    const rgba = switch (kind) {
        .png => (png.decodeUpTo(pages, data, most_side) catch |e| return if (e == error.Corrupt) null else .{ .px = px, .preview = null }).rgba,
        else => photo(pages, data, &part) orelse return null,
    };
    defer pages.free(rgba);
    return .{ .px = px, .preview = small(gpa, rgba, part) catch null };
}

pub fn small(gpa: Allocator, rgba: []const u8, px: [2]u32) ![]u8 {
    const out = try gpa.alloc(u32, 2 * wide * 2 * high);
    defer gpa.free(out);
    fit(rgba, px[0], px[1], out, 2 * wide, 2 * high, 2);
    const straight = std.mem.sliceAsBytes(out);
    for (out) |*v| {
        const p = v.*;
        const a = p >> 24;
        var o: [4]u8 = .{ 0, 0, 0, @intCast(a) };
        if (a > 0) for (o[0..3], [_]u5{ 16, 8, 0 }) |*c, by| {
            c.* = @intCast(@min(255, ((p >> by & 0xff) * 255 + a / 2) / a));
        };
        v.* = @bitCast(o);
    }
    return zui.draw.png.encode(gpa, 2 * wide, 2 * high, straight);
}

/// The preview as it is drawn, `w` × `h` dots with the colours in front of the see-through part taken in.
pub fn drawn(gpa: Allocator, preview: []const u8, w: u32, h: u32) ?[]u32 {
    var p = png.decode(gpa, preview) catch return null;
    defer p.deinit(gpa);
    if (p.width != 2 * wide or p.height != 2 * high) return null;
    const out = gpa.alloc(u32, @as(usize, w) * h) catch return null;
    fit(p.rgba, p.width, p.height, out, w, h, std.math.inf(f32));
    return out;
}

fn sizeOf(kind: file.Kind, data: []const u8) ?[2]u32 {
    switch (kind) {
        .png => {
            if (data.len < 33 or !std.mem.eql(u8, data[0..8], "\x89PNG\r\n\x1a\n") or !std.mem.eql(u8, data[12..16], "IHDR")) return null;
            return .{ std.mem.readInt(u32, data[16..20], .big), std.mem.readInt(u32, data[20..24], .big) };
        },
        .jpeg => {
            if (!std.mem.startsWith(u8, data, "\xff\xd8\xff")) return null;
            const j = jpeg.get() catch return null;
            const h = j.tjInitDecompress() orelse return null;
            defer _ = j.tjDestroy(h);
            var got: [4]c_int = undefined;
            if (j.tjDecompressHeader3(h, data.ptr, data.len, &got[0], &got[1], &got[2], &got[3]) != 0 or got[0] <= 0 or got[1] <= 0) return null;
            return .{ @intCast(got[0]), @intCast(got[1]) };
        },
        else => return null,
    }
}

/// `px`: its dots, and then those it was read with: a photo can be read at a half, a quarter or an eighth.
fn photo(gpa: Allocator, data: []const u8, px: *[2]u32) ?[]u8 {
    const j = jpeg.get() catch return null;
    const h = j.tjInitDecompress() orelse return null;
    defer _ = j.tjDestroy(h);
    var part: u32 = 1;
    while (part < 8 and px[0] / (part * 2) >= 4 * wide and px[1] / (part * 2) >= 4 * high) part *= 2;
    px.* = .{ (px[0] + part - 1) / part, (px[1] + part - 1) / part };
    const rgba = gpa.alloc(u8, @as(usize, px[0]) * px[1] * 4) catch return null;
    const as_rgba = 7;
    if (j.tjDecompress2(h, data.ptr, data.len, rgba.ptr, @intCast(px[0]), @intCast(px[0] * 4), @intCast(px[1]), as_rgba, 0) != 0) {
        gpa.free(rgba);
        return null;
    }
    return rgba;
}

/// Puts straight RGBA into `ow` × `oh`, in the middle, each dot the average of what it covers. It fills the
/// room if at least two fifths of it are still seen then, or else it is all there. Never made more than
/// `most` times larger.
pub fn fit(rgba: []const u8, w: u32, h: u32, out: []u32, ow: u32, oh: u32, most: f32) void {
    @memset(out, 0);
    const size = [2]f32{ @floatFromInt(w), @floatFromInt(h) };
    const room = [2]f32{ @floatFromInt(ow), @floatFromInt(oh) };
    const fill = @max(room[0] / size[0], room[1] / size[1]);
    const whole = @min(room[0] / size[0], room[1] / size[1]);
    const by = @min(most, if (fill <= most and whole / fill > 0.39) fill else whole);
    const step = 1 / by;
    const left = @round((room[0] - size[0] * by) / 2);
    const top = @round((room[1] - size[1] * by) / 2);
    for (0..oh) |y| {
        const y0 = std.math.clamp((@as(f32, @floatFromInt(y)) - top) * step, 0, size[1]);
        const y1 = std.math.clamp((@as(f32, @floatFromInt(y)) - top + 1) * step, 0, size[1]);
        if (y1 <= y0) continue;
        for (0..ow) |x| {
            const x0 = std.math.clamp((@as(f32, @floatFromInt(x)) - left) * step, 0, size[0]);
            const x1 = std.math.clamp((@as(f32, @floatFromInt(x)) - left + 1) * step, 0, size[0]);
            if (x1 <= x0) continue;
            var sum: @Vector(4, f32) = @splat(0);
            var j: usize = @intFromFloat(y0);
            while (j < h and @as(f32, @floatFromInt(j)) < y1) : (j += 1) {
                const jf: f32 = @floatFromInt(j);
                const down = @min(y1, jf + 1) - @max(y0, jf);
                var i: usize = @intFromFloat(x0);
                while (i < w and @as(f32, @floatFromInt(i)) < x1) : (i += 1) {
                    const f: f32 = @floatFromInt(i);
                    const p = rgba[(j * w + i) * 4 ..][0..4];
                    const a = @as(f32, @floatFromInt(p[3])) * down * (@min(x1, f + 1) - @max(x0, f)) / 255;
                    sum += @as(@Vector(4, f32), .{ @floatFromInt(p[0]), @floatFromInt(p[1]), @floatFromInt(p[2]), 255 }) * @as(@Vector(4, f32), @splat(a));
                }
            }
            // By what it covers, so that an edge between two dots doesn't fade.
            const v: @Vector(4, u32) = @intFromFloat(@min(@as(@Vector(4, f32), @splat(255)), sum / @as(@Vector(4, f32), @splat((x1 - x0) * (y1 - y0))) + @as(@Vector(4, f32), @splat(0.5))));
            out[y * ow + x] = v[3] << 24 | @min(v[0], v[3]) << 16 | @min(v[1], v[3]) << 8 | @min(v[2], v[3]);
        }
    }
}

const t = std.testing;

/// A picture for tests: red on the left, blue on the right, green in the uppermost and lowest tenth.
pub fn made(gpa: Allocator, w: u32, h: u32) ![]u8 {
    const b = try gpa.alloc(u8, @as(usize, w) * h * 4);
    defer gpa.free(b);
    for (0..h) |y| for (0..w) |x| {
        const edge = y * 10 < h or (h - 1 - y) * 10 < h;
        b[(y * w + x) * 4 ..][0..4].* = if (edge) .{ 0, 255, 0, 255 } else if (x * 2 < w) .{ 255, 0, 0, 255 } else .{ 0, 0, 255, 255 };
    };
    return zui.draw.png.encode(gpa, w, h, b);
}

test "a wide picture fills the preview, a tall one is all there, and a small one isn't blown up" {
    const gpa = t.allocator;
    const Case = struct { w: u32, h: u32, corner: u32, middle: ?[2]u32, top: u32 };
    const red = 0xffff0000;
    const blue = 0xff0000ff;
    const green = 0xff00ff00;
    // `corner`: the first dot; `top`: the uppermost in the middle; `middle`: left and right of the middle.
    for ([_]Case{
        .{ .w = 1920, .h = 1080, .corner = red, .middle = .{ red, blue }, .top = blue },
        .{ .w = 300, .h = 900, .corner = 0, .middle = .{ red, blue }, .top = green },
        .{ .w = 16, .h = 16, .corner = 0, .middle = .{ red, blue }, .top = 0 },
        .{ .w = 5000, .h = 40, .corner = 0, .middle = null, .top = 0 },
    }) |c| {
        const data = try made(gpa, c.w, c.h);
        defer gpa.free(data);
        const got = read(gpa, .png, data).?;
        defer gpa.free(got.preview.?);
        try t.expectEqual([2]u32{ c.w, c.h }, got.px);
        for ([_]u32{ 1, 2 }) |scale| {
            const w = wide * scale;
            const h = high * scale;
            const p = drawn(gpa, got.preview.?, w, h).?;
            defer gpa.free(p);
            try t.expectEqual(c.corner, p[0]);
            try t.expectEqual(c.top, p[w / 2 + 1]);
            // A line so thin is mixed with its edges.
            const middle = c.middle orelse continue;
            try t.expectEqual(middle[0], p[h / 2 * w + w / 2 - 2]);
            try t.expectEqual(middle[1], p[h / 2 * w + w / 2 + 2]);
        }
    }
}

test "what is no picture, or only half of one, is none" {
    const gpa = t.allocator;
    const data = try made(gpa, 200, 100);
    defer gpa.free(data);
    try t.expectEqual(null, read(gpa, .png, data[0 .. data.len / 2]));
    try t.expectEqual(null, read(gpa, .png, data[0..30]));
    try t.expectEqual(null, read(gpa, .png, ""));
    try t.expectEqual(null, read(gpa, .png, "hello, this is no picture at all, only words"));
    try t.expectEqual(null, read(gpa, .jpeg, data));
    try t.expectEqual(null, read(gpa, .jpeg, "\xff\xd8\xff and nothing"));
    // One too large to be read is still a picture.
    const large = try gpa.dupe(u8, data);
    defer gpa.free(large);
    std.mem.writeInt(u32, large[16..20], 60000, .big);
    const got = read(gpa, .png, large).?;
    try t.expect(got.preview == null and got.px[0] == 60000);
    var random: std.Random.DefaultPrng = .init(t.random_seed);
    const r = random.random();
    for (0..200) |_| {
        const c = try gpa.dupe(u8, data);
        defer gpa.free(c);
        for (0..r.intRangeAtMost(usize, 1, 5)) |_| c[r.uintLessThan(usize, c.len)] = r.int(u8);
        if (read(gpa, .png, c)) |q| if (q.preview) |b| gpa.free(b);
    }
}
