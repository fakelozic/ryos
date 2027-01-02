//! ryo-reminders: what is to be done, and when.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const app_mod = @import("app.zig");

pub const std_options = frame.std_options;
pub const id = "ryo-reminders";

pub fn main(init: std.process.Init.Minimal) !void {
    if (try frame.run.told(init.args, id, @import("version").version, "Usage: ryo-reminders\nWhat is to be done, and when. The program ryo-agenda tells what is due as text, and rings.\n")) return;
    const gpa = std.heap.c_allocator;
    const env: zui.os.sys.Environ = .of(init.environ);
    var app: app_mod.App = try .init(gpa, env);
    defer app.deinit();
    var f: frame.Frame = .init(gpa, app_mod.name, app_mod.rail);
    defer f.deinit();
    try frame.run.run(app_mod.App, gpa, env, &app, &f, .{ .id = id, .name = app_mod.name, .logo = @embedFile("logo"), .size = app_mod.size });
}

test {
    _ = @import("scenes.zig");
}
