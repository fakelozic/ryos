//! Draws the file manager into shots.png, without a screen: `zig build shots`.

const std = @import("std");
const zui = @import("zui");
const bench = @import("bench.zig");
const chrome = @import("chrome.zig");
const zoom_mod = @import("zoom.zig");
const draw = zui.draw;

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const path = if (args.len > 1) args[1] else init.environ_map.get("HOME").?;
    const w: usize = 660;
    const h: usize = 420;
    const wide = w * 2 + 16;
    const tall = h * 5 + 64;
    const all = try gpa.alloc(u32, wide * tall);
    defer gpa.free(all);
    for (all, 0..) |*p, i| p.* = if ((i % wide) * 5 > (i / wide) * 7) 0xff2a4a3a else 0xff16302a;
    // The last two: the list at 150 % and at 67 % (Ctrl with + and -).
    for (0..10) |n| {
        const zoom: f32 = switch (n) {
            8 => 1.5,
            9 => 0.67,
            else => 1,
        };
        var b: bench.Bench = undefined;
        try b.init(gpa, path, &.{"/usr/share/icons"}, init.environ_map.get("HOME").?);
        defer b.deinit();
        b.app.size = .{ @as(f32, @floatFromInt(w)) / zoom, @as(f32, @floatFromInt(h)) / zoom };
        b.app.now = 1 << 40;
        switch (n) {
            1 => {
                b.move(200, 100);
                b.press(0x110, 200, 100);
                b.app.mods = .{ .shift = true };
                b.press(0x110, 200, 190);
                b.app.mods = .{};
            },
            2 => {
                b.press(0x111, 260, 130);
                _ = b.app.fileMenu(&.{ "Text Editor", "Image Viewer" }, .{ 260, 130 });
                b.move(300, 160);
            },
            3 => b.press(0x110, 20, 20),
            4 => b.write("do"),
            5 => {
                b.press(0x110, 200, 100);
                b.key(.f2, false);
                b.app.say("{s} is in the trash", .{"holiday.jpg"}, true);
            },
            6, 7 => {
                var c: @import("app.zig").Choose = .{ .kind = if (n == 6) .save else .open, .accept = if (n == 6) "Save" else "Open", .typing = n == 6, .filters = &.{.{ .name = "Pictures", .kinds = &.{"image/*"} }} };
                c.name.set(gpa, "19693.jpg", 5);
                b.app.choosing = c;
                b.app.go(b.app.listing.path, .same);
            },
            else => {},
        }
        const px = try gpa.alloc(u32, w * h);
        defer gpa.free(px);
        var canvas: draw.Canvas = .init(px, w, h, .argb8888, zoom_mod.scaled(.one, zoom));
        b.app.paint(&canvas, b.app.now + 1000 * std.time.ns_per_ms);
        // As the window shows it, with its corners cut.
        chrome.cutCorners(px, w, h, .one, .{ w, h }, &.{draw.DeviceRect.whole(w, h)});
        const ox = (n % 2) * (w + 16);
        const oy = (n / 2) * (h + 16);
        for (0..h) |y| for (0..w) |x| {
            const c = px[y * w + x];
            const o = &all[(oy + y) * wide + ox + x];
            const left = 255 - (c >> 24);
            var out: u32 = 0xff000000;
            for ([_]u5{ 0, 8, 16 }) |sh| out |= (((c >> sh) & 255) + ((o.* >> sh) & 255) * left / 255) << sh;
            o.* = out;
        };
    }
    const rgba = try gpa.alloc(u8, all.len * 4);
    defer gpa.free(rgba);
    for (all, 0..) |c, i| rgba[i * 4 ..][0..4].* = .{ @truncate(c >> 16), @truncate(c >> 8), @truncate(c), 255 };
    const png = try draw.png.encode(gpa, wide, tall, rgba);
    defer gpa.free(png);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = "shots.png", .data = png });
}
