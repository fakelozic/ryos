//! `zig build shots -- DIR`: the window as it floats, without a screen, at 1×, 1.25× and 2×, as
//! DIR/NAME@S.png with its corners cut (clear outside them), to look at the corners. `picture` is
//! a picture filling the window, `caption` the same with the caption at the bottom left (narrow
//! enough to be drawn as a path, and `caption-wide` wide enough to be drawn as a box). The
//! picture is made up here, so it is the same everywhere; the fonts are the desktop's.

const std = @import("std");
const zui = @import("zui");
const glance = @import("main.zig");

const draw = zui.draw;
const text = zui.text;

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const dir = if (args.len > 1) args[1] else "glance-shots";
    try std.Io.Dir.cwd().createDirPath(io, dir);
    var fonts: text.Fonts = .{};
    _ = try text.desktop.load(&fonts, .of(init.minimal.environ), &.{ .{}, .{ .kind = .mono } }, text.desktop.limit_ns);
    var cache: text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    var renderer: text.Renderer = .{ .fonts = &fonts, .cache = &cache };

    const size = [2]u32{ 640, 427 };
    const logical = [2]f32{ @floatFromInt(size[0]), @floatFromInt(size[1]) };
    const scales = [_]struct { scale: draw.Scale, name: []const u8 }{
        .{ .scale = .one, .name = "1x" },
        .{ .scale = .{ .per120 = 150 }, .name = "1.25x" },
        .{ .scale = .whole(2), .name = "2x" },
    };
    const shots = [_]struct { name: []const u8, caption: ?[]const u8 }{
        .{ .name = "picture", .caption = null },
        .{ .name = "caption", .caption = "harbour.jpg" },
        .{ .name = "caption-wide", .caption = "the harbour at dusk, from the old lighthouse steps.jpg" },
    };
    var chrome: zui.surface.Chrome = .{};
    std.debug.print("window corner: radius {d}, exponent {d:.4}\n", .{ chrome.radius, chrome.exponent });
    for (shots) |shot| for (scales) |sc| {
        const dev = sc.scale.bufferSize(size[0], size[1]);
        const w: usize = dev[0];
        const h: usize = dev[1];
        const px = try gpa.alloc(u32, w * h);
        defer gpa.free(px);
        picture(px, w, h);
        var canvas: draw.Canvas = .init(px, w, h, .argb8888, sc.scale);
        if (shot.caption != null) glance.ownPlate(&canvas, .{ .width = logical[0] }, 1, .maximize, true, false);
        if (shot.caption) |name| glance.captionPlate(&canvas, &renderer, &fonts, logical, name, "3/12  6000\u{d7}4000", 1);
        chrome.cutCorners(px, w, h, sc.scale, size, &.{draw.DeviceRect.whole(w, h)});
        const rgba = try draw.golden.toRgba(gpa, &canvas);
        defer gpa.free(rgba);
        const png = try draw.png.encode(gpa, @intCast(w), @intCast(h), rgba);
        defer gpa.free(png);
        var buf: [256]u8 = undefined;
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/{s}@{s}.png", .{ dir, shot.name, sc.name }), .data = png });
        if (shot.caption != null) {
            // The band round the caption's bottom-left corner, for the path and the box it is
            // drawn as (`main.captionPlate`), in device px (`main.captionGap`).
            for ([_]bool{ true, false }) |path| {
                const g = glance.captionGap(size, sc.scale, path);
                std.debug.print("{s: <12} @{s: <5} caption {s: <4}: sides {d:.2}, {d:.2}  nearest {d:.2}  at 45° {d:.2} device px\n", .{ shot.name, sc.name, if (path) "path" else "box", g.side_x, g.side_y, g.least, g.diagonal });
            }
        }
    };
}

/// A made-up picture filling the buffer: an evening sky over water, with light stripes so the
/// corners' curves show against both.
fn picture(px: []u32, w: usize, h: usize) void {
    for (0..h) |y| for (0..w) |x| {
        const fy = @as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(h));
        const fx = @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(w));
        const sky = fy < 0.62;
        const t = if (sky) fy / 0.62 else (fy - 0.62) / 0.38;
        var r: f32 = if (sky) 70 + 170 * t else 120 - 40 * t;
        var g: f32 = if (sky) 90 + 60 * t else 150 - 40 * t;
        var b: f32 = if (sky) 160 - 40 * t else 160 - 40 * t;
        const stripe = @mod(fx * 9 + fy * 3, 1) < 0.08;
        if (stripe) {
            r = @min(255, r + 40);
            g = @min(255, g + 40);
            b = @min(255, b + 40);
        }
        px[y * w + x] = 0xff000000 | @as(u32, @intFromFloat(r)) << 16 | @as(u32, @intFromFloat(g)) << 8 | @as(u32, @intFromFloat(b));
    };
}
