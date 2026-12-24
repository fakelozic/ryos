//! ryo-tray: which apps go on in the background, for whoever asks.

const std = @import("std");
const zui = @import("zui");
const tray = @import("tray");

pub const std_options: std.Options = .{ .signal_stack_size = zui.os.signal_stack_size };

var part: tray.Part = undefined;

pub fn main(init: std.process.Init.Minimal) !void {
    try part.init(std.heap.c_allocator, .of(init.environ));
    while (true) part.turn();
}
