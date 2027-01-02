//! ryo-calendar: what is on, and when.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const agenda = @import("agenda");
const app_mod = @import("app.zig");

pub const std_options = frame.std_options;
pub const id = "ryo-calendar";

const usage = "Usage: ryo-calendar [--day YYYYMMDD] [FILE]\nWhat is on, by week, month and year. FILE, such as invitation.ics, is added after a question.\n";

pub fn main(init: std.process.Init.Minimal) !void {
    if (try frame.run.told(init.args, id, @import("version").version, usage)) return;
    const gpa = std.heap.c_allocator;
    const env: zui.os.sys.Environ = .of(init.environ);
    var app: app_mod.App = try .init(gpa, env, frame.run.wall());
    defer app.deinit();
    var args = init.args.iterate();
    _ = args.skip();
    while (args.next()) |a| {
        if (std.mem.eql(u8, a, "--day")) {
            app.show(agenda.times.dayIn(args.next() orelse "") orelse return wrong());
        } else if (std.mem.startsWith(u8, a, "--")) return wrong() else app.bring(a);
    }
    var f: frame.Frame = .init(gpa, app_mod.name, app_mod.rail);
    defer f.deinit();
    try frame.run.run(app_mod.App, gpa, env, &app, &f, .{ .id = id, .name = app_mod.name, .logo = @embedFile("logo"), .size = app_mod.size });
}
fn wrong() !void {
    try zui.os.sys.writeAll(2, usage);
    std.process.exit(2);
}

test {
    _ = @import("scenes.zig");
}
