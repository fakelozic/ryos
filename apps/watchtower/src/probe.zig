//! Not part of the app: `zig build probe` prints what the reader sees, to check it against other
//! tools; `zig build probe -- FILE.png [KEYS…]` draws the window with it, without opening one
//! (the picture shows what really runs on this PC: keep it to yourself); `zig build probe --
//! stop NAME` or `start NAME` does it to a service of the person's own session; `zig build probe --
//! csv FILE` writes what "Export activity as CSV" would, `csv-made-up FILE` that of nasty names;
//! `zig build probe -- recorder` looks in the recorder's way and in the window's, side by side.

const std = @import("std");
const zui = @import("zui");
const read = @import("read.zig");
const model_mod = @import("model.zig");
const view = @import("view.zig");
const app_mod = @import("app.zig");
const words = @import("words.zig");
const detail = @import("detail.zig");
const units = @import("units.zig");
const fonts_mod = @import("fonts.zig");
const Icons = @import("icons.zig").Icons;
const sys = zui.os.sys;

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.c_allocator;
    const env: sys.Environ = .of(init.minimal.environ);
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var s: read.Sampler = try .init(gpa, .{ .folders = try .fromEnv(init.arena.allocator(), env), .home = env.folder("HOME") orelse "/", .desktop = try @import("facts.zig").desktop(env, init.arena.allocator()) });
    defer s.deinit();
    var out: read.Sample = .{ .arena = .init(gpa) };
    if (args.len == 2 and std.mem.eql(u8, args[1], "hardware")) return hardware(gpa, init.arena.allocator(), env, &s, &out);
    if (args.len == 2 and std.mem.eql(u8, args[1], "recorder")) return both(gpa, &s, &out);
    if (args.len == 3) for ([_][]const u8{ "stop", "start" }) |w| if (std.mem.eql(u8, args[1], w)) return order(gpa, env, args[2], w.len == 5);
    if (args.len == 3 and std.mem.eql(u8, args[1], "csv")) return export_(init.io, gpa, &s, &out, args[2], false);
    if (args.len == 3 and std.mem.eql(u8, args[1], "csv-made-up")) return export_(init.io, gpa, &s, &out, args[2], true);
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
    std.debug.print("{s} | {s} | {s} | {s} | {s}; most {d:.0} C {d:.1} GHz {d:.0} W; siblings {any}\n", .{ c.host, c.system, c.kernel, c.board, c.desktop, c.heat_most, c.clock_most, c.watts_most, c.siblings });
    for (out.disks) |d| std.debug.print("{s} read {d:.2} wrote {d:.2}\n", .{ d.name, d.read, d.wrote });
    for (m.apps.items) |a| std.debug.print("{s:<24} {d:>3} {s:<8} {t} cpu {d:.2} mem {d:.3} gpu {d:.1} disk {d:.2} net {d:.4} threads {d:.0} swap {d:.2} fds {d}\n", .{ a.name, a.parts, a.user, a.state, a.v[0], a.v[1], a.v[2], a.v[3], a.v[4], a.v[7], a.extra.swap, a.extra.fds });
}

/// The two ways to look at the PC have to say the same, or the graphs have a step where they join.
fn both(gpa: std.mem.Allocator, s: *read.Sampler, out: *read.Sample) !void {
    var o = s.options;
    o.small = true;
    var small: read.Sampler = try .init(gpa, o);
    defer small.deinit();
    var short: read.Sample = .{ .arena = .init(gpa) };
    defer short.arena.deinit();
    for (0..32) |i| {
        const from = sys.monoNs();
        try small.brief(&short, from);
        const half = sys.monoNs();
        try s.take(out, half);
        std.debug.print("{d}: {d} us, {d} us\n", .{ i, (half - from) / 1000, (sys.monoNs() - half) / 1000 });
        if (i % 10 == 1) {
            for (std.enums.values(model_mod.Fact), short.facts, out.facts) |f, x, y| std.debug.print("  {t} {d:.3} {d:.3}\n", .{ f, x, y });
            for (short.apps) |x| {
                const y = for (out.apps) |*y| {
                    if (std.mem.eql(u8, x.name, y.name)) break y;
                } else null;
                std.debug.print("  {s:<30} cpu {d:.2} {d:.2} mem {d:.3} {d:.3}{s}\n", .{ x.name, x.v[0], if (y) |a| a.v[0] else std.math.nan(f32), x.v[1], if (y) |a| a.v[1] else std.math.nan(f32), if (x.of != 0) " (part)" else "" });
            }
            for (out.apps) |y| for (short.apps) |x| {
                if (std.mem.eql(u8, x.name, y.name)) break;
            } else std.debug.print("  only the window has {s}: cpu {d:.2} mem {d:.3}, {d} parts{s}\n", .{ y.name, y.v[0], y.v[1], y.parts, if (y.of != 0) " (part)" else "" });
        }
        sys.sleepNs(std.time.ns_per_s - (sys.monoNs() - from));
    }
}

fn export_(io: std.Io, gpa: std.mem.Allocator, s: *read.Sampler, out: *read.Sample, path: []const u8, made_up: bool) !void {
    var app: app_mod.App = try .init(gpa);
    defer app.deinit();
    s.extras.store(true, .monotonic);
    for (0..2) |_| {
        try s.take(out, sys.monoNs());
        if (made_up) {
            const a = out.arena.allocator();
            const names_ = [_][]const u8{ "=1+1", "a \"quoted\", name", "two\nlines\r\nand one", "+2", "-3", "@four", "\xffbroken", "Grün 🙂", "'five" };
            out.apps = out.apps[0..1];
            out.procs = try a.alloc(read.Proc, names_.len);
            for (out.procs, names_, 1..) |*p, n, i| p.* = .{ .id = i, .pid = @intCast(i), .parent = 0, .app = 0, .name = n, .cmd = n, .user = "sam", .started = 1_800_000_000, .nice = -5, .v = @splat(1.25) };
        }
        try app.take(out, sys.monoNs());
        sys.sleepNs(std.time.ns_per_s);
    }
    var w: std.Io.Writer.Allocating = .init(gpa);
    defer w.deinit();
    const t = sys.monoNs();
    try @import("csv.zig").write(&app, &w.writer, gpa);
    std.debug.print("{d} us, {d} bytes, {d} processes\n", .{ (sys.monoNs() - t) / 1000, w.written().len, app.model.procs.items.len });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = w.written() });
}

/// The way the button on "Services" goes. Never the PC's own services: no password is asked for.
fn order(gpa: std.mem.Allocator, env: sys.Environ, name: []const u8, start: bool) !void {
    var system: units.Bus = .{ .gpa = gpa, .env = env, .which = .system };
    defer system.close();
    var u: units.Units = .init(gpa, env, &system);
    defer u.deinit();
    var d: units.Doer = try .init(gpa, env);
    defer d.deinit();
    const t = sys.monoNs();
    if (!d.begin(units.Order.of(&.{ .name = name, .state = .running, .mine = true }, start) orelse return error.NameTooLong)) return error.Busy;
    const came = while (true) : (sys.sleepNs(std.time.ns_per_ms)) if (d.take()) |o| break o;
    std.debug.print("{d} ms: {t}\n", .{ (sys.monoNs() - t) / std.time.ns_per_ms, came });
    for (0..4) |_| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const state = for (try u.list(arena.allocator())) |s| {
            if (s.mine and std.mem.eql(u8, s.name, name)) break @tagName(s.state);
        } else "not named";
        std.debug.print("{d} ms: {s}\n", .{ (sys.monoNs() - t) / std.time.ns_per_ms, state });
        sys.sleepNs(300 * std.time.ns_per_ms);
    }
}

/// What the pages "Hardware", "Services" and "Startup" would be told.
fn hardware(gpa: std.mem.Allocator, a: std.mem.Allocator, env: sys.Environ, s: *read.Sampler, out: *read.Sample) !void {
    try s.take(out, sys.monoNs());
    var pids: std.ArrayList(u32) = .empty;
    for (out.procs) |p| try pids.append(a, p.pid);
    const folders: @import("autostart.zig").Folders = try .fromEnv(a, env);
    var w: detail.Worker = try .init(gpa, .{});
    defer w.deinit();
    w.env = env;
    w.startup = &folders;
    var old: detail.Look = .{ .arena = .init(gpa) };
    var new: detail.Look = .{ .arena = .init(gpa) };
    for ([_]detail.Part{ .pc, .cpu, .mem, .gpu, .disk, .net, .services, .startup }) |part| {
        old.clear();
        for (0..2) |i| {
            const t = sys.monoNs();
            if (i == 0) try w.want(.{ .key = @as(u64, @backingInt(part)) + 1, .pids = pids.items, .part = part });
            while (!w.take(&new)) sys.sleepNs(std.time.ns_per_ms);
            std.debug.print("{t} {d}: {d} ms\n", .{ part, i, (sys.monoNs() - t) / std.time.ns_per_ms });
            if (i == 1) try detail.follow(&old.detail, &new.detail, gpa);
            std.mem.swap(detail.Look, &old, &new);
        }
        const d = &old.detail;
        const h = &d.hard;
        inline for (@typeInfo(@TypeOf(h.*)).@"struct".field_names) |name| switch (@TypeOf(@field(h, name))) {
            []const u8 => if (@field(h, name).len > 0) std.debug.print("  {s} {s}\n", .{ name, @field(h, name) }),
            @import("board.zig").Count => if (@field(h, name).sum) |n| std.debug.print("  {s} {d}, {d:.1} a second\n", .{ name, n, @field(h, name).each }),
            f32 => if (!std.math.isNan(@field(h, name))) std.debug.print("  {s} {d:.2}\n", .{ name, @field(h, name) }),
            u32, i32, u64 => if (@field(h, name) != 0) std.debug.print("  {s} {d}\n", .{ name, @field(h, name) }),
            else => {},
        };
        std.debug.print("  load {any} link {any} {any} dropped {any} errors {any} refused {any}\n", .{ h.load, h.link, h.link_most, h.dropped, h.errors, d.refused });
        for (h.systems) |x| std.debug.print("  {s} {s} {d:.1} of {d:.1} on {s}\n", .{ x.at, x.kind, x.used, x.all, x.drive });
        for (h.drives) |x| std.debug.print("  {s} {s} {d:.0} GB {d:.0} of {d:.0} C {any} {s} busy {d:.0} latency {d:.2}\n", .{ x.name, x.model, x.size, x.heat, x.heat_most, x.health, x.scheduler, x.busy.each, x.latency });
        for (h.held) |x| std.debug.print("  {d} holds {d:.3} GB\n", .{ x.pid, x.much });
        if (part == .pc) std.debug.print("  {any} moved {any}\n", .{ d.about, h.moved });
        for (h.talks) |x| std.debug.print("  {d} {s} x{d} udp {}\n", .{ x.pid, x.remote, x.times, x.udp });
        for (d.services) |x| std.debug.print("  {s}{s} | {s} | {t}{s}\n", .{ if (x.mine) "~" else "", x.name, x.words, x.state, if (x.needed()) " needed" else "" });
        for (d.startup) |x| std.debug.print("  {s} {s} {s} {}\n", .{ x.file, x.name, x.icon, x.on });
        if (d.boot > 0) std.debug.print("  boot {d} ms\n", .{d.boot});
    }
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
    app.desk.dark = true;
    app.twelve = @import("shared").when.twelveHours(gpa, env, @import("shared").when.hurry);
    for (0..12) |_| {
        try s.take(out, sys.monoNs());
        try app.take(out, h.now);
        sys.sleepNs(500 * std.time.ns_per_ms);
        h.advance(std.time.ns_per_s);
    }
    for (keys) |k| if (std.meta.stringToEnum(app_mod.Page, k)) |x| app.goTo(x) else if (std.meta.stringToEnum(app_mod.Key, k)) |x| app.key(x) else if (std.meta.stringToEnum(model_mod.Metric, k)) |x| app.setMetric(x) else if (std.meta.stringToEnum(app_mod.Mode, k)) |x| app.setMode(x);
    // What the page reads for itself, twice: some numbers take two looks.
    const folders: @import("autostart.zig").Folders = try .fromEnv(gpa, env);
    var w: detail.Worker = try .init(gpa, .{});
    defer w.deinit();
    w.env = env;
    w.startup = &folders;
    var fresh: detail.Look = .{ .arena = .init(gpa) };
    defer fresh.arena.deinit();
    if (app.wants()) |ask| for (0..2) |_| {
        try w.want(ask);
        while (!w.take(&fresh)) sys.sleepNs(std.time.ns_per_ms);
        app.learn(&fresh);
    };
    for (0..60) |_| {
        h.ui.refresh();
        _ = try h.frame(build, &app);
        h.advance(20 * std.time.ns_per_ms);
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try h.png(gpa) });
}
