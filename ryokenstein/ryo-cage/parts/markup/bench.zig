//! How fast the words of a message are read. `zig build bench-markup -Doptimize=safe`

const std = @import("std");
const zui = @import("zui");
const markup = @import("markup");
const sys = zui.os.sys;

fn per(began: u64, n: usize) u64 {
    return (sys.monoNs() - began) / n;
}

pub fn main() !void {
    var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
    defer arena.deinit();
    const piece = "<b>bold</b> and <a href=\"https://a.b/?x=1&amp;y=2\">a link</a> &lt;here&gt;, then plain words. ";
    var long: [2000]u8 = undefined;
    for (&long, 0..) |*c, i| c.* = piece[i % piece.len];
    const n = 20_000;
    var began = sys.monoNs();
    for (0..n) |_| {
        _ = arena.reset(.retain_capacity);
        std.mem.doNotOptimizeAway((try markup.read(arena.allocator(), &long, 4000)).text.ptr);
    }
    std.debug.print("a message of {d} letters with bold, links and entities read: {d} ns\n", .{ long.len, per(began, n) });
    const title = long[0..80];
    began = sys.monoNs();
    for (0..n) |_| {
        _ = arena.reset(.retain_capacity);
        std.mem.doNotOptimizeAway((try markup.plain(arena.allocator(), title, 200)).ptr);
    }
    std.debug.print("a title of {d} letters made plain: {d} ns\n", .{ title.len, per(began, n) });
}
