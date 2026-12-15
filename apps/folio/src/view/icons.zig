//! The few icons F1 draws, from design/write.html's inline SVGs (a 24-unit box). zui draws
//! straight-line contours only, and every icon here is made of straight lines, so the points are
//! the SVG paths written out.

const std = @import("std");
const zui = @import("zui");

const draw = zui.draw;

pub const Icon = enum { markdown, close, vim };

/// The SVGs' stroke width (`stroke-width: 1.7` in a 24-unit box).
const stroke = 1.7;

/// `M2 5h20v14H2z M5.5 15V9l3 3 3-3v6 m5-6v6 m-2-2 2 2 2-2`, stroked.
const markdown = [_][]const [2]f32{
    &.{ .{ 2, 5 }, .{ 22, 5 }, .{ 22, 19 }, .{ 2, 19 }, .{ 2, 5 } },
    &.{ .{ 5.5, 15 }, .{ 5.5, 9 }, .{ 8.5, 12 }, .{ 11.5, 9 }, .{ 11.5, 15 } },
    &.{ .{ 16.5, 9 }, .{ 16.5, 15 } },
    &.{ .{ 14.5, 13 }, .{ 16.5, 15 }, .{ 18.5, 13 } },
};

/// `M6 6l12 12 M18 6 6 18`, stroked.
const close = [_][]const [2]f32{
    &.{ .{ 6, 6 }, .{ 18, 18 } },
    &.{ .{ 18, 6 }, .{ 6, 18 } },
};

/// `M3 18V6l3-3v12z m4-15 10 17v-6L10 3z m14 3-3-3v10l3 5z`, filled and stroked.
const vim = [_][]const [2]f32{
    &.{ .{ 3, 18 }, .{ 3, 6 }, .{ 6, 3 }, .{ 6, 15 } },
    &.{ .{ 7, 3 }, .{ 17, 20 }, .{ 17, 14 }, .{ 10, 3 } },
    &.{ .{ 21, 6 }, .{ 18, 3 }, .{ 18, 13 }, .{ 21, 18 } },
};

/// Adds `icon` drawn in the square `rect` in `color`.
pub fn add(list: *draw.List, icon: Icon, rect: draw.Rect, color: draw.Color) error{OutOfMemory}!void {
    const k = rect.w / 24;
    switch (icon) {
        .markdown => try list.path(rect, .{ 24, 24 }, &markdown, .{ .stroke = color, .stroke_width = stroke * k }),
        .close => try list.path(rect, .{ 24, 24 }, &close, .{ .stroke = color, .stroke_width = stroke * k }),
        // Filled, and stroked like every icon of the reference (its SVGs share one stroke).
        .vim => try list.path(rect, .{ 24, 24 }, &vim, .{ .fill = color, .stroke = color, .stroke_width = stroke * k, .closed = true }),
    }
}

test "icons go into a draw list" {
    var list: draw.List = .init(std.testing.allocator);
    defer list.deinit();
    try list.element(1);
    for ([_]Icon{ .markdown, .close, .vim }) |icon| try add(&list, icon, .{ .x = 0, .y = 0, .w = 16, .h = 16 }, .white);
    try std.testing.expectEqual(@as(usize, 3), list.commands.items.len);
}
