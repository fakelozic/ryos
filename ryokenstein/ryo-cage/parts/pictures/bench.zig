//! How fast pictures are read, written and found. `zig build bench-pictures -Doptimize=safe`

const std = @import("std");
const zui = @import("zui");
const pictures = @import("pictures");
const sys = zui.os.sys;

fn per(began: u64, n: usize) u64 {
    return (sys.monoNs() - began) / n;
}

/// Plain grounds, slopes and a little noise, as in an icon or on a screen.
fn draw(rgba: []u8, w: usize) void {
    var random: std.Random.DefaultPrng = .init(7);
    const r = random.random();
    for (0..rgba.len / 4) |i| rgba[i * 4 ..][0..4].* = switch (i % w / 64 % 3) {
        0 => .{ 30, 31, 32, 255 },
        1 => .{ @truncate(i % w), @truncate(i / w), @truncate(i), 255 },
        else => .{ r.int(u8) & 7, 90, 120, 255 },
    };
}

pub fn main() !void {
    const gpa = std.heap.c_allocator;

    const icon = try gpa.alloc(u8, 256 * 256 * 4);
    defer gpa.free(icon);
    draw(icon, 256);
    const data = try zui.draw.png.encode(gpa, 256, 256, icon);
    defer gpa.free(data);
    var small: [40 * 40]u32 = undefined;
    var n: usize = 200;
    var began = sys.monoNs();
    for (0..n) |_| {
        var p = try pictures.png.decode(gpa, data);
        defer p.deinit(gpa);
        try pictures.icons.shrink(gpa, p.rgba, p.width, p.height, 40, &small);
        std.mem.doNotOptimizeAway(&small);
    }
    std.debug.print("a PNG of 256 px read and made 40 px: {d} µs\n", .{per(began, n) / 1000});

    const screen = try gpa.alloc(u8, 1920 * 1080 * 4);
    defer gpa.free(screen);
    draw(screen, 1920);
    n = 20;
    began = sys.monoNs();
    for (0..n) |_| {
        const bytes = try pictures.write.encode(gpa, gpa, 1920, 1080, screen, true);
        std.mem.doNotOptimizeAway(bytes.ptr);
        gpa.free(bytes);
    }
    const ns = per(began, n);
    std.debug.print("a screen of 1920x1080 written as PNG: {d} ms, {d} MB/s\n", .{ ns / std.time.ns_per_ms, screen.len * 1000 / ns });

    const dirs = zui.os.private_file.testing_dir;
    const dir = try dirs.make("ryo-bench-theme");
    defer dirs.removeTree(dir.slice()) catch {};
    const apps = try sys.Path.join(&.{ dir.slice(), "Made/48x48/apps" });
    try sys.makePath(apps.slice(), 0o700);
    try zui.os.private_file.replace((try sys.Path.join(&.{ dir.slice(), "Made/index.theme" })).slice(), "[Icon Theme]\nName=Made\nDirectories=48x48/apps\n[48x48/apps]\nSize=48\nContext=Applications\n");
    for (0..2000) |i| {
        var name: [32]u8 = undefined;
        try zui.os.private_file.replaceQuick((try sys.Path.join(&.{ apps.slice(), try std.fmt.bufPrint(&name, "made-{d}.png", .{i}) })).slice(), "x");
    }
    var lookup: pictures.theme.Lookup = .init(gpa, .{ .dirs = &.{dir.slice()} }, "Made");
    defer lookup.deinit();
    n = 20_000;
    began = sys.monoNs();
    for (0..n) |_| std.mem.doNotOptimizeAway(lookup.find("made-1234", 48) orelse return error.NotFound);
    std.debug.print("an icon found in a theme of 2000: {d} ns\n", .{per(began, n)});
}
