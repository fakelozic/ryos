//! What our small apps have in common: one window (run.zig), what lies round and on a page (frame.zig), colours and
//! letters (look.zig), and how they are tried without a window (play.zig).

const std = @import("std");
pub const Frame = @import("frame.zig").Frame;
pub const look = @import("look.zig");
pub const play = @import("play.zig");
pub const Play = play.Play;
pub const run = @import("run.zig");
pub const Waits = run.Waits;
pub const Job = @import("job.zig").Job;
pub const shared = @import("shared");
pub const Item = @import("frame.zig").Item;
pub const Press = @import("frame.zig").Press;
pub const Sign = @import("frame.zig").Sign;
pub const Tone = look.Tone;
pub const Face = look.Face;
pub const style = look.style;
pub const Scroll = @import("zui").ui.scroll.Scroll;
pub const Field = @import("zui").text.Field;
pub const Rect = @import("zui").draw.Rect;
pub const Color = @import("zui").draw.Color;

/// For each app's main file: a program of ours ends at once when it breaks, and the system's log says where.
pub const std_options: std.Options = .{ .enable_segfault_handler = false, .allow_stack_tracing = false, .signal_stack_size = @import("zui").os.signal_stack_size };

test {
    _ = look;
    _ = @import("frame.zig");
    _ = @import("job.zig");
    _ = @import("opening.zig");
    _ = @import("tests.zig");
}
