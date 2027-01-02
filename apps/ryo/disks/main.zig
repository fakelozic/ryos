//! ryo-disks: the disks of this computer, and what can be done to them.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const app_mod = @import("app.zig");
const disks = @import("disks.zig");

pub const std_options = frame.std_options;

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.c_allocator;
    const env: zui.os.sys.Environ = .of(init.environ);
    var args = init.args.iterate();
    _ = args.skip();
    if (args.next()) |a| if (std.mem.eql(u8, a, "--list")) return list(gpa, env);
    if (try frame.run.told(init.args, app_mod.id, @import("version").version, "Usage: ryo-disks [--list]\nShows the disks of this computer, checks, erases and writes on them. --list writes them as text, and changes nothing.\n")) return;
    var app: app_mod.App = .init(gpa, env);
    defer app.deinit();
    var f: frame.Frame = .init(gpa, app_mod.name, app_mod.rail);
    defer f.deinit();
    try frame.run.run(app_mod.App, gpa, env, &app, &f, .{ .id = app_mod.id, .name = app_mod.name, .logo = @embedFile("logo"), .size = app_mod.size, .icons = true });
}

fn list(gpa: std.mem.Allocator, env: zui.os.sys.Environ) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var bus: frame.shared.bus.Bus = .{ .gpa = gpa, .env = env, .which = .system };
    defer bus.close();
    const there = frame.shared.udisks.system(a, &bus) catch {
        try zui.os.sys.writeAll(2, "ryo-disks: the disk service (udisks) doesn't answer\n");
        return error.NoService;
    };
    var out: std.Io.Writer.Allocating = .init(a);
    try write(&out.writer, try disks.of(a, &there, .{ .lives = @import("watch.zig").Watch.lives(a, &bus, &there) catch &.{} }));
    try zui.os.sys.writeAll(1, out.written());
}
pub fn write(w: *std.Io.Writer, all: []const disks.Disk) !void {
    var b: [2][16]u8 = undefined;
    const amount = frame.shared.amount;
    for (all) |*d| {
        try w.print("{s} {s}, {s}, {s}{s}{s}", .{ d.device, d.name, d.kind.words(), amount.disk(&b[0], d.size), if (d.leaves) ", plugged in" else "", if (d.system) ", the system runs from it" else "" });
        if (d.health.how != .unknown) try w.print(", {t}", .{d.health.how});
        if (d.health.used_up) |u| try w.print(", {d} % used up", .{u});
        if (d.health.heat) |h| try w.print(", {d:.0} °C", .{h});
        if (d.health.written) |x| try w.print(", {s} written", .{amount.disk(&b[0], x)});
        try w.writeAll("\n");
        for (d.parts) |*p| {
            try w.print("  {s}, {t}, {s}", .{ p.name, p.what, amount.disk(&b[0], p.size) });
            if (p.format.len > 0) try w.print(", {s}", .{p.format});
            if (p.used) |u| try w.print(", {s} of {s} used", .{ amount.disk(&b[0], u), amount.disk(&b[1], p.room) });
            if (p.path) |x| try w.print(", at {s}", .{x});
            try w.writeAll("\n");
        }
    }
}

test {
    _ = disks;
    _ = @import("raw.zig");
    _ = @import("scenes.zig");
    _ = @import("tests.zig");
}
