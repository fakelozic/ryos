//! ryo-tips: what RyOS can do that isn't seen at once.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const app_mod = @import("app.zig");

pub const std_options = frame.std_options;

pub fn main(init: std.process.Init.Minimal) !void {
    if (try frame.run.told(init.args, app_mod.id, @import("version").version, "Usage: ryo-tips\nShows what RyOS can do, one thing at a time.\n")) return;
    const gpa = std.heap.c_allocator;
    const env: zui.os.sys.Environ = .of(init.environ);
    var app: app_mod.App = .init(gpa, env);
    defer app.deinit();
    var f: frame.Frame = .init(gpa, app_mod.name, app_mod.rail);
    defer f.deinit();
    try frame.run.run(app_mod.App, gpa, env, &app, &f, .{ .id = app_mod.id, .name = app_mod.name, .logo = @embedFile("logo"), .size = app_mod.size, .icons = true });
}

test {
    _ = @import("tips.zig");
    _ = @import("keys.zig");
    _ = @import("flow.zig");
    _ = @import("scenes.zig");
}
