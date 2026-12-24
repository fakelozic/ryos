//! ryo-sound: how loud everything is, for whoever asks.

const std = @import("std");
const zui = @import("zui");
const sound = @import("sound");

pub const std_options: std.Options = .{ .signal_stack_size = zui.os.signal_stack_size };

pub fn main(init: std.process.Init.Minimal) !void {
    var pulse: sound.Pulse = .init();
    defer pulse.deinit();
    var part: sound.Part(sound.Pulse) = try .init(std.heap.c_allocator, .of(init.environ), &pulse);
    defer part.deinit();
    while (true) part.turn();
}
