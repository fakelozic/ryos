//! An app that never rests: a box goes back and forth, one picture per beat. For measuring.

const std = @import("std");
const zui = @import("zui");

pub const std_options: std.Options = .{ .signal_stack_size = zui.os.signal_stack_size };

const State = struct {
    at: zui.motion.Track = .{ .tolerance = .pixels },
    to: f32 = 440,
};

pub fn main(init: std.process.Init) !void {
    var state: State = .{};
    try zui.run(init, State, &state, .{ .app_id = "ryo.spin", .title = "Spin", .size = .{ 600, 300 }, .view = view });
}

fn view(ui: *zui.Ui, s: *State) void {
    const area = ui.place(600, 300);
    var x = ui.animate(&s.at, s.to);
    // Turn round before it comes to rest.
    if (@abs(x - s.to) < 20) {
        s.to = 440 - s.to;
        x = ui.animate(&s.at, s.to);
    }
    ui.list.box(.{ .x = area.x + x + 10, .y = 80, .w = 120, .h = 120 }, .{ .radius = 24, .fill = .hex(0xf08a3c) }, null) catch |e| ui.fail(e);
}
