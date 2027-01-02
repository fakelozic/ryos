//! ryo-crashes: what broke, and when.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const app_mod = @import("app.zig");

pub const std_options = frame.std_options;
pub const id = "ryo-crashes";

pub fn main(init: std.process.Init.Minimal) !void {
    if (try frame.run.told(init.args, id, @import("version").version, "Usage: ryo-crashes\nShows what broke in the last month. The program ryo-faults tells the same as text.\n")) return;
    const gpa = std.heap.c_allocator;
    const env: zui.os.sys.Environ = .of(init.environ);
    var app: app_mod.App = .init(gpa, env);
    defer app.deinit();
    var f: frame.Frame = .init(gpa, app_mod.name, app_mod.rail);
    defer f.deinit();
    try frame.run.run(app_mod.App, gpa, env, &app, &f, .{ .id = id, .name = app_mod.name, .logo = @embedFile("logo"), .size = app_mod.size, .icons = true });
}

test {
    _ = @import("faults.zig");
    _ = @import("scenes.zig");
}
