//! How fast a wallpaper is painted. `zig build bench-walls -Doptimize=safe`

const std = @import("std");
const zui = @import("zui");
const walls = @import("walls");
const sys = zui.os.sys;

pub fn main() !void {
    const gpa = std.heap.c_allocator;
    const pixels = try gpa.alloc(u32, 1920 * 1080);
    defer gpa.free(pixels);
    const n = 20;
    const began = sys.monoNs();
    for (0..n) |_| {
        walls.paint(pixels, 1920, 1080, .afterglow, &.{});
        std.mem.doNotOptimizeAway(pixels.ptr);
    }
    std.debug.print("a wallpaper of 1920x1080 painted: {d} ms\n", .{(sys.monoNs() - began) / n / std.time.ns_per_ms});
}
