//! ryo-sound.alsa: the same job as ryo-sound, for a computer without a sound server.

const std = @import("std");
const zui = @import("zui");
const sound = @import("sound");

pub const std_options: std.Options = .{ .signal_stack_size = zui.os.signal_stack_size };

pub fn main(init: std.process.Init.Minimal) !void {
    var cards: sound.Alsa = .init();
    defer cards.deinit();
    var part: sound.Part(sound.Alsa) = try .init(std.heap.c_allocator, .of(init.environ), &cards);
    defer part.deinit();
    while (true) part.turn();
}
