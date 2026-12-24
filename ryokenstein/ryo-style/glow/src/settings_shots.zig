//! Draws the pages of Settings into a folder (settings/scenes.zig): `zig build settings-shots -- DIR [name…]`.

const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    try @import("settings/scenes.zig").shots(init.gpa, init.io, .of(init.minimal.environ), args);
}
