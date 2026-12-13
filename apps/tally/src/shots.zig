//! Draws the calculator into PNG files, without a screen: `zig build shots`.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const chrome = @import("chrome.zig");
const draw = zui.draw;
const ms = std.time.ns_per_ms;

fn typeIn(app: *app_mod.App, s: []const u8, now: u64) void {
    for (s) |c| {
        var e: zui.input.KeyEvent = .{ .key = if (c == '\n') .enter else .a, .state = .pressed };
        if (c != '\n') {
            e.text_buf[0] = c;
            e.text_len = 1;
        }
        _ = app.key(&e, now);
    }
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var fonts: zui.text.Fonts = .{};
    try @import("desktop_fonts.zig").load(&fonts, .of(init.minimal.environ), &.{ .sans, .mono });
    var cache: zui.text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    var renderer: zui.text.Renderer = .{ .fonts = &fonts, .cache = &cache };
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    const scenes = [_]struct { keys: []const u8, age: u64 = 1000, hover: ?[2]f32 = null }{
        .{ .keys = "" },
        .{ .keys = "12*8\n340+15%\n+9\n2(3+4)/sqrt(2" },
        .{ .keys = "1499*12\n-20%\n0.1+0.2\n", .hover = .{ 100, 260 } },
        .{ .keys = "sin(pi/3)*1e6\n2^64\n", .age = 90 },
        .{ .keys = "48/0\n" },
        .{ .keys = "1/3\n*2", .age = 110 },
    };
    // As the window shows it: bigger by the app's zoom, with its corners cut.
    const w: usize = @intFromFloat(@round(@as(f32, app_mod.width) * app_mod.zoom));
    const h: usize = @intFromFloat(@round(@as(f32, app_mod.height) * app_mod.zoom));
    const zoomed: draw.Scale = .{ .per120 = @intFromFloat(@round(120 * app_mod.zoom)) };
    const gap = 16;
    const all = try gpa.alloc(u32, (w + gap) * scenes.len * h);
    defer gpa.free(all);
    const wide = (w + gap) * scenes.len;
    for (all, 0..) |*p, i| p.* = if (i / wide * 3 > h * 2) 0xff2a4a3a else 0xff16302a;
    const px = try gpa.alloc(u32, w * h);
    defer gpa.free(px);
    for (scenes, 0..) |scene, i| {
        var app: app_mod.App = .{ .gpa = gpa, .fonts = &fonts, .renderer = &renderer };
        defer app.deinit();
        typeIn(&app, scene.keys, 1000 * ms);
        if (scene.hover) |at| _ = app.mouse(&.{ .surface = 1, .x = at[0], .y = at[1], .moved = true }, 1000 * ms);
        var canvas: draw.Canvas = .init(px, w, h, .argb8888, zoomed);
        app.paint(&canvas, (1000 + scene.age) * ms);
        chrome.cutCorners(px, w, h, .one, .{ @intCast(w), @intCast(h) }, &.{draw.DeviceRect.whole(w, h)});
        for (0..h) |y| for (0..w) |x| {
            const c = px[y * w + x];
            const under = all[y * wide + i * (w + gap) + x];
            const left = 255 - (c >> 24);
            var out: u32 = 0xff000000;
            for ([_]u5{ 0, 8, 16 }) |sh| out |= (((c >> sh) & 255) + ((under >> sh) & 255) * left / 255) << sh;
            all[y * wide + i * (w + gap) + x] = out;
        };
    }
    const rgba = try gpa.alloc(u8, all.len * 4);
    defer gpa.free(rgba);
    for (all, 0..) |c, i| rgba[i * 4 ..][0..4].* = .{ @truncate(c >> 16), @truncate(c >> 8), @truncate(c), 255 };
    const png = try draw.png.encode(gpa, @intCast(wide), @intCast(h), rgba);
    defer gpa.free(png);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = if (args.len > 1) args[1] else "shots.png", .data = png });
}
