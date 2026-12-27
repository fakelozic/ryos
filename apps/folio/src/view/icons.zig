//! The icons of Text Editor: which of the signs it shares with Files (shared/signs.zig) each one is.

const std = @import("std");
const zui = @import("zui");
const signs = @import("shared").signs;

const draw = zui.draw;

pub const Icon = enum {
    folder,
    opened,
    open,
    search,
    new,
    help,
    panel,
    plus,
    close,
    right,
    down,
    /// `down` the other way up: the font button's.
    up,
    more,
    markdown,
    plain,
    sun,
    moon,
    zen,
    check,

    fn sign(i: Icon) signs.Name {
        return switch (i) {
            .open => .opened,
            .new => .new_file,
            .panel => .sidebar,
            .right => .forward,
            .down => .expand,
            .up => .collapse,
            .plain => .documents,
            inline else => |same| @field(signs.Name, @tagName(same)),
        };
    }
};

/// Adds `icon` drawn in the square `rect` in `color`.
pub fn add(list: *draw.List, icon: Icon, rect: draw.Rect, color: draw.Color) error{OutOfMemory}!void {
    // The list doesn't know the screen it is for. At 1 the lines are as clear as they get everywhere.
    try signs.add(list, icon.sign(), rect, color, 1);
}

test "every icon goes into a draw list" {
    var list: draw.List = .init(std.testing.allocator);
    defer list.deinit();
    try list.element(1);
    for (std.enums.values(Icon)) |icon| try add(&list, icon, .{ .x = 0, .y = 0, .w = 16, .h = 16 }, .white);
    try std.testing.expect(list.commands.items.len > std.enums.values(Icon).len);
}
