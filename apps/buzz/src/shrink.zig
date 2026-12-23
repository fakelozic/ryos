//! How big a picture is when it is made smaller; `zui.draw.resize` makes it.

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
