//! ryo-info: what is in this computer and what runs on it.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const app_mod = @import("app.zig");

pub const std_options = frame.std_options;

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.c_allocator;
    const env: zui.os.sys.Environ = .of(init.environ);
    var args = init.args.iterate();
    _ = args.skip();
    if (args.next()) |a| {
        const cards = std.mem.eql(u8, a, "--cards");
        if (cards or std.mem.eql(u8, a, "--report")) {
            var out: std.Io.Writer.Allocating = .init(gpa);
            if (cards) try @import("vulkan.zig").write(&out.writer, gpa) else {
                var b: @import("book.zig").Book = .{ .gpa = gpa, .env = env };
                b.askCards(gpa) catch {};
                b.readAll();
                try @import("book.zig").report(&b, &out.writer);
            }
            return zui.os.sys.writeAll(1, out.written());
        }
    }
    if (try frame.run.told(init.args, app_mod.id, @import("version").version, "Usage: ryo-info [--report]\nShows what is in this computer. --report writes it as text, without serial numbers.\n")) return;
    var app: app_mod.App = .init(gpa, env);
    defer app.deinit();
    var f: frame.Frame = .init(gpa, app_mod.name, app_mod.rail);
    defer f.deinit();
    try frame.run.run(app_mod.App, gpa, env, &app, &f, .{ .id = app_mod.id, .name = app_mod.name, .logo = @embedFile("logo"), .size = app_mod.size, .icons = true });
}

test {
    _ = @import("book.zig");
    _ = @import("edid.zig");
    _ = @import("vulkan.zig");
    _ = @import("displays.zig");
    _ = @import("bluetooth.zig");
    _ = @import("scenes.zig");
}
