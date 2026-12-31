//! An app's own icon in its title bar. It is in the program itself (`packaging/APP-64.png`, made of `APP.svg`), so it is
//! there with the first picture of the window, whatever icons the desktop has.

const std = @import("std");
const zui = @import("zui");
const Image = zui.draw.canvas.Image;

/// How large it is in a bar of 36.
pub const size = 20;

pub const Logo = struct {
    gpa: std.mem.Allocator,
    whole: Image,
    /// At the size it was last shown.
    made: []u32 = &.{},

    /// `png` is a square.
    pub fn init(gpa: std.mem.Allocator, png: []const u8) zui.draw.png.DecodeError!Logo {
        var from = try zui.draw.png.decode(gpa, png);
        defer from.deinit(gpa);
        const pixels = try gpa.alloc(u32, @as(usize, from.width) * from.height);
        for (pixels, 0..) |*p, i| p.* = zui.draw.Color.pixel(.{
            .r = part(from.rgba[4 * i]),
            .g = part(from.rgba[4 * i + 1]),
            .b = part(from.rgba[4 * i + 2]),
            .a = part(from.rgba[4 * i + 3]),
        });
        return .{ .gpa = gpa, .whole = .{ .pixels = pixels, .width = from.width, .height = from.height } };
    }
    fn part(v: u8) f32 {
        return @as(f32, @floatFromInt(v)) / 255;
    }

    pub fn deinit(l: *Logo) void {
        l.gpa.free(l.whole.pixels);
        l.gpa.free(l.made);
        l.* = undefined;
    }

    /// Draws it with its corner at `x`, `y`.
    pub fn draw(l: *Logo, c: *zui.draw.Canvas, x: f32, y: f32, alpha: f32) void {
        const px: u32 = @intFromFloat(@round(size * c.scale.factor()));
        const image = l.at(px) orelse return;
        const k = c.scale.factor();
        const side = @as(f32, @floatFromInt(px)) / k;
        c.image(.{ .x = c.scale.snap(x) / k, .y = c.scale.snap(y) / k, .w = side, .h = side }, 0, 2, image, alpha);
    }

    /// The same into a list of what to draw, for a window at `scale`.
    pub fn add(l: *Logo, list: *zui.draw.List, scale: zui.draw.Scale, x: f32, y: f32, alpha: f32) error{OutOfMemory}!void {
        const k = scale.factor();
        const px: u32 = @intFromFloat(@round(size * k));
        const image = l.at(px) orelse return;
        const side = @as(f32, @floatFromInt(px)) / k;
        try list.image(.{ .rect = .{ .x = scale.snap(x) / k, .y = scale.snap(y) / k, .w = side, .h = side }, .exponent = 2, .image = image, .opacity = alpha });
    }

    /// Made for each size once, so that it is as sharp as it can be. Null: there is no memory for it.
    fn at(l: *Logo, px: u32) ?Image {
        const many = @as(usize, px) * px;
        if (many == 0) return null;
        if (l.made.len != many) {
            const new = l.gpa.alloc(u32, many) catch return null;
            zui.draw.resize.resize(l.gpa, new, px, px, l.whole, zui.draw.resize.crisp) catch {
                l.gpa.free(new);
                return null;
            };
            l.gpa.free(l.made);
            l.made = new;
        }
        return .{ .pixels = l.made, .width = px, .height = px };
    }
};

test "an icon keeps its colours, at every size, and is drawn on whole pixels" {
    const t = std.testing;
    var rgba: [16 * 16 * 4]u8 = undefined;
    for (0..256) |i| rgba[4 * i ..][0..4].* = if (i % 16 < 8) .{ 255, 128, 0, 255 } else .{ 0, 0, 255, 0 };
    const png = try zui.draw.png.encode(t.allocator, 16, 16, &rgba);
    defer t.allocator.free(png);
    var l: Logo = try .init(t.allocator, png);
    defer l.deinit();
    for ([_]u32{ 120, 180, 240, 120 }) |per120| {
        var pixels: [80 * 80]u32 = @splat(0xff000000);
        var c: zui.draw.Canvas = .init(&pixels, 80, 80, .xrgb8888, .{ .per120 = per120 });
        l.draw(&c, 3, 5, 1);
        const px = size * per120 / 120;
        const x = 3 * per120 / 120;
        const y = 5 * per120 / 120;
        try t.expectEqual(px * px, l.made.len);
        try t.expectEqual(0xffff8000, pixels[(y + 4) * 80 + x + 2]);
        try t.expectEqual(0xff000000, pixels[(y + 4) * 80 + x + px - 3]);
        try t.expectEqual(0xff000000, pixels[(y - 1) * 80 + x + 2]);
    }
    try t.expectError(error.NotPng, Logo.init(t.allocator, "no picture"));
}
