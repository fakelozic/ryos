//! Not part of the app: `zig build probe` prints what the reader sees, to check it against other
//! tools; `zig build probe -- FILE.png [KEYS…]` draws the window with it, without opening one
//! (the picture shows what really runs on this PC: keep it to yourself).

const std = @import("std");
const zui = @import("zui");
const read = @import("read.zig");
const names = @import("names.zig");
const view = @import("view.zig");
const words = @import("words.zig");
const fonts_mod = @import("fonts.zig");
const Icons = @import("icons.zig").Icons;
const sys = zui.os.sys;

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.c_allocator;
    const env: sys.Environ = .of(init.minimal.environ);
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var s: read.Sampler = try .init(gpa, .{ .folders = try .fromEnv(init.arena.allocator(), env) });
    defer s.deinit();
    var out: read.Sample = .{ .arena = .init(gpa) };
    if (args.len > 1) return draw(init.io, gpa, env, &s, &out, args[1], args[2..]);
    for (0..6) |i| {
        const t = sys.monoNs();
        try s.take(&out, t);
        std.debug.print("{d}: {d} us, {d} processes, cpu {d:.1} mem {d:.2}/{d:.1} gpu {d:.0} disk {d:.2} net {d:.3}, {?d:.0} C, card {} shares {}\n", .{ i, (sys.monoNs() - t) / 1000, out.procs.len, out.total[0], out.total[1], out.memory, out.total[2], out.total[3], out.total[4], out.degrees, out.gpu, out.gpu_shares });
        sys.sleepNs(std.time.ns_per_s);
    }
    for (out.apps) |a| std.debug.print("{s:<24} {d:>3}  cpu {d:.2} mem {d:.3} gpu {d:.1} disk {d:.2}  {s}\n", .{ a.name, a.parts, a.v[0], a.v[1], a.v[2], a.v[3], a.icon });
}

fn build(ui: *zui.Ui, app: *view.App) void {
    view.view(ui, app);
}

fn draw(io: std.Io, gpa: std.mem.Allocator, env: sys.Environ, s: *read.Sampler, out: *read.Sample, path: []const u8, keys: []const [:0]const u8) !void {
    var fonts: zui.text.Fonts = .{};
    _ = try fonts_mod.desktop(&fonts, env);
    var h: zui.ui.testing.Harness = undefined;
    try h.init(gpa, .{ .size = view.start_size, .fonts = &fonts, .format = .argb8888 });
    var app: view.App = .init(gpa);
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
    for (keys) |k| if (std.meta.stringToEnum(view.Key, k)) |x| app.key(x) else if (std.meta.stringToEnum(@import("model.zig").Metric, k)) |m| app.setMetric(m);
    for (0..40) |_| {
        h.ui.refresh();
        _ = try h.frame(build, &app);
        h.advance(20 * std.time.ns_per_ms);
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try h.png(gpa) });
}
