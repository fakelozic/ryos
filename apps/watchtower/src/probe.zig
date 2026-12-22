//! Not part of the app: `zig build probe` prints what the reader sees, to check it against other
//! tools; `zig build probe -- FILE.png [KEYS…]` draws the window with it, without opening one
//! (the picture shows what really runs on this PC: keep it to yourself).

const std = @import("std");
const zui = @import("zui");
const read = @import("read.zig");
const model_mod = @import("model.zig");
const view = @import("view.zig");
const app_mod = @import("app.zig");
const words = @import("words.zig");
const fonts_mod = @import("fonts.zig");
const Icons = @import("icons.zig").Icons;
const sys = zui.os.sys;

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.c_allocator;
    const env: sys.Environ = .of(init.minimal.environ);
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var s: read.Sampler = try .init(gpa, .{ .folders = try .fromEnv(init.arena.allocator(), env), .home = env.folder("HOME") orelse "/" });
    defer s.deinit();
    var out: read.Sample = .{ .arena = .init(gpa) };
    if (args.len > 1) return draw(init.io, gpa, env, &s, &out, args[1], args[2..]);
    s.extras.store(true, .monotonic);
    var m: model_mod.Model = try .init(gpa);
    defer m.deinit();
    for (0..6) |i| {
        const t = sys.monoNs();
        try s.take(&out, t);
        std.debug.print("{d}: {d} us, {d} processes\n   ", .{ i, (sys.monoNs() - t) / 1000, out.procs.len });
        try m.take(&out);
        for (std.enums.values(model_mod.Fact)) |f| std.debug.print(" {t} {d:.2}", .{ f, out.facts[@backingInt(f)] });
        std.debug.print("\n", .{});
        sys.sleepNs(std.time.ns_per_s);
    }
    const c = out.machine;
    std.debug.print("{s} {d}/{d}; {d:.1} of {d:.0} GB {s} {d}, {d} of {d} slots; {s} {d:.0} GB; {s} {s}, {d:.0} GB free; {s} {s}\n", .{ c.cpu, c.cores, c.threads, c.memory, c.installed, c.memory_kind, c.memory_speed, c.slots_used, c.slots, c.gpu, c.vram, c.disk, c.disk_dev, c.free, c.net, c.link });
    for (m.apps.items) |a| std.debug.print("{s:<24} {d:>3} {s:<8} {t} cpu {d:.2} mem {d:.3} gpu {d:.1} disk {d:.2} net {d:.4} threads {d:.0} swap {d:.2} fds {d}\n", .{ a.name, a.parts, a.user, a.state, a.v[0], a.v[1], a.v[2], a.v[3], a.v[4], a.v[7], a.extra.swap, a.extra.fds });
}

fn build(ui: *zui.Ui, app: *app_mod.App) void {
    view.view(ui, app);
}

fn draw(io: std.Io, gpa: std.mem.Allocator, env: sys.Environ, s: *read.Sampler, out: *read.Sample, path: []const u8, keys: []const [:0]const u8) !void {
    var fonts: zui.text.Fonts = .{};
    _ = try fonts_mod.desktop(&fonts, env);
    var h: zui.ui.testing.Harness = undefined;
    try h.init(gpa, .{ .size = view.start_size, .fonts = &fonts, .format = .argb8888 });
    var app: app_mod.App = try .init(gpa);
    var icons: Icons = try .init(gpa, env);
    app.icons = &icons;
    app.dark = true;
    app.twelve = words.twelveHours();
    for (0..12) |_| {
        try s.take(out, sys.monoNs());
        try app.take(out, h.now);
        sys.sleepNs(500 * std.time.ns_per_ms);
        h.advance(std.time.ns_per_s);
    }
    for (keys) |k| if (std.meta.stringToEnum(app_mod.Key, k)) |x| app.key(x) else if (std.meta.stringToEnum(model_mod.Metric, k)) |x| app.setMetric(x) else if (std.meta.stringToEnum(app_mod.Mode, k)) |x| app.setMode(x);
    for (0..60) |_| {
        h.ui.refresh();
        _ = try h.frame(build, &app);
        h.advance(20 * std.time.ns_per_ms);
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try h.png(gpa) });
}
