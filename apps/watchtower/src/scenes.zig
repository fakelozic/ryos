//! The window played headless with made-up apps. The tests play every scene; `zig build shots --
//! DIR` writes each as DIR/NAME.png, to look at without opening a window.

const std = @import("std");
const zui = @import("zui");
const view_mod = @import("view.zig");
const read = @import("read.zig");
const fonts_mod = @import("fonts.zig");
const Metric = @import("model.zig").Metric;
const App = view_mod.App;

const Harness = zui.ui.testing.Harness;
const ms = zui.motion.ms;

const Part = struct { []const u8, []const u8, f32, i64 };
const Made = struct { name: []const u8, kind: read.Kind = .app, v: read.Values, parts: []const Part };

/// Nobody's real apps: processor, memory, graphics, disk, internet when calm; then each process
/// with what it does, its share, and the minutes since it started.
const made = [_]Made{
    .{ .name = "The desktop", .kind = .desktop, .v = .{ 2.2, 0.9, 3, 0, 0 }, .parts = &.{ .{ "desktop-shell", "Panel, wallpaper", 5, 318 }, .{ "window-manager", "Draws windows", 4, 318 }, .{ "old-app-support", "Runs older apps", 1, 317 } } },
    .{ .name = "Background work", .kind = .background, .v = .{ 1.1, 0.7, 0, 0.4, 0 }, .parts = &.{ .{ "system", "Starts everything", 2, 320 }, .{ "sound", "All sound", 3, 318 }, .{ "network", "Keeps you online", 1.4, 319 }, .{ "file-search", "Finds files", 4, 317 } } },
    .{ .name = "Web browser", .v = .{ 5, 2.6, 4, 0.3, 0 }, .parts = &.{ .{ "web-browser", "", 5, 131 }, .{ "web-graphics", "Draws pages", 2, 131 }, .{ "web-tab", "One website", 4, 58 }, .{ "web-tab", "One website", 2.6, 130 }, .{ "web-tab", "One website", 1.5, 86 }, .{ "web-tab", "One website", 0.7, 12 }, .{ "web-addon", "Add-ons", 0.8, 131 } } },
    .{ .name = "Code editor", .v = .{ 3, 1.1, 1, 0.2, 0 }, .parts = &.{ .{ "code-editor", "", 4, 188 }, .{ "code-hints-with-a-very-long-name", "Small helper", 3, 187 }, .{ "code-search", "Small helper", 0.7, 187 } } },
    .{ .name = "Films", .v = .{ 1.6, 0.09, 2, 0.1, 0 }, .parts = &.{.{ "films", "", 3, 41 }} },
    .{ .name = "Notes", .v = .{ 0.6, 0.01, 0, 0, 0 }, .parts = &.{.{ "notes", "", 2, 296 }} },
    .{ .name = "Photos", .v = .{ 0.1, 0.24, 0, 0, 0 }, .parts = &.{ .{ "photos", "", 1, 8 }, .{ "photos-reader", "Small helper", 1, 8 } } },
    .{ .name = "Calculator", .v = .{ 0, 0.004, 0, 0, 0 }, .parts = &.{.{ "calculator", "", 1, 2000 }} },
    .{ .name = "Weather", .v = .{ 0, 0.03, 0, 0, 0 }, .parts = &.{.{ "weather", "", 1, 9000 }} },
};
/// The made-up now: a Tuesday afternoon.
const clock: i64 = 1_800_000_000;

const Mood = enum { calm, busy, full, no_gpu };

/// Second `n` of a made-up day.
fn sample(out: *read.Sample, mood: Mood, n: u64, without: ?u32) !void {
    _ = out.arena.reset(.retain_capacity);
    out.* = .{ .arena = out.arena };
    const a = out.arena.allocator();
    var random: std.Random.DefaultPrng = .init(n);
    const r = random.random();
    out.memory = 15.4;
    out.degrees = if (mood == .busy) 71 else 49;
    out.gpu = mood != .no_gpu;
    out.gpu_shares = out.gpu;
    const t: f32 = @floatFromInt(n);
    var apps: std.ArrayList(read.App) = .empty;
    var procs: std.ArrayList(read.Proc) = .empty;
    var pid: u32 = 900;
    for (made, 0..) |m, i| {
        var v = m.v;
        for (&v, 0..) |*x, k| {
            if (k == 1) continue;
            x.* *= 0.75 + 0.5 * r.float(f32);
        }
        const web = i == 2;
        const code = i == 3;
        const bump = @exp(-std.math.pow(f32, (t - 32) / 8, 2));
        if (mood == .busy and code) {
            const ramp = std.math.pow(f32, std.math.clamp((t - 48) / 20, 0, 1), 1.4);
            v[0] *= 1 + 17 * ramp;
            v[3] *= 1 + 14 * ramp;
        }
        if (mood == .busy and web) v[0] *= 1 + 5.2 * bump;
        if (mood != .busy and web) v[0] *= 1 + 1.1 * bump;
        if (mood == .full and web) v[1] = 9.4 + t * 0.012;
        if (mood == .full and code) v[1] = 2.2;
        if (without == @as(u32, @intCast(i))) {
            pid += 1000;
            continue;
        }
        var all: f32 = 0;
        for (m.parts) |p| all += p[2];
        const parent = pid + 7;
        for (m.parts, 0..) |p, k| {
            var pv: read.Values = undefined;
            for (&pv, v) |*o, x| o.* = x * p[2] / all;
            pid += 7;
            try procs.append(a, .{ .id = @as(u64, pid) << 22, .pid = pid, .parent = if (k == 0) 1 else parent, .app = @intCast(apps.items.len), .name = p[0], .words = p[1], .started = clock - p[3] * 60, .no_io = m.kind != .app and k == 0, .wrapper = false, .v = pv });
        }
        pid += 1000;
        try apps.append(a, .{ .id = 1 << 63 | @as(u64, i + 1), .name = m.name, .icon = "", .kind = m.kind, .v = v, .parts = @intCast(m.parts.len) });
        for (&out.total, v) |*o, x| o.* += x;
    }
    out.total[4] = 1.2 * r.float(f32);
    out.apps = apps.items;
    out.procs = procs.items;
}

pub const Scene = struct {
    name: []const u8,
    mood: Mood = .calm,
    dark: bool = false,
    size: [2]u32 = view_mod.start_size,
    scale: zui.draw.Scale = .one,
    seconds: u64 = 70,
    run: *const fn (*Play) anyerror!void = idle,
};

pub const scenes = [_]Scene{
    .{ .name = "calm-light" },
    .{ .name = "calm-dark", .dark = true },
    .{ .name = "busy-light", .mood = .busy },
    .{ .name = "busy-dark", .mood = .busy, .dark = true },
    .{ .name = "full-memory", .mood = .full, .run = memory },
    .{ .name = "hover", .mood = .busy, .run = hover },
    .{ .name = "hover-dark-left", .mood = .busy, .dark = true, .run = hoverLeft },
    .{ .name = "open-picked", .mood = .busy, .run = openPicked },
    .{ .name = "all-processes", .mood = .busy, .dark = true, .run = everyProcess },
    .{ .name = "ask", .run = ask },
    .{ .name = "ask-force", .dark = true, .run = askForce },
    .{ .name = "disk", .mood = .busy, .run = disk },
    .{ .name = "internet", .run = internet },
    .{ .name = "no-graphics-card", .mood = .no_gpu, .run = graphics },
    .{ .name = "first-look", .seconds = 0 },
    .{ .name = "after-9-seconds", .seconds = 9, .dark = true },
    .{ .name = "small", .size = view_mod.min_size, .mood = .busy, .run = openPicked },
    .{ .name = "wide", .size = .{ 1240, 1000 }, .mood = .busy },
    .{ .name = "scale-1.25", .scale = .{ .per120 = 150 }, .mood = .busy },
    .{ .name = "scale-2", .scale = .whole(2), .mood = .busy, .dark = true },
};

pub const Play = struct {
    h: *Harness,
    app: *App,
    out: read.Sample,
    mood: Mood,
    n: u64 = 0,
    without: ?u32 = null,

    fn draw(ui: *zui.Ui, p: *Play) void {
        view_mod.view(ui, p.app);
    }
    pub fn frame(p: *Play) !void {
        _ = try p.h.frame(draw, p);
    }
    /// One second goes by: its numbers, the slide, and the rest.
    pub fn second(p: *Play) !void {
        p.n += 1;
        try sample(&p.out, p.mood, p.n, p.without);
        try p.app.take(&p.out, p.h.now);
        p.h.ui.refresh();
        try p.frame();
        p.h.advance(ms(1000));
        try p.frame();
    }
    pub fn click(p: *Play, x: f32, y: f32) !void {
        p.h.move(x, y);
        try p.frame();
        p.h.press(x, y);
        try p.frame();
        p.h.release(x, y);
        try p.frame();
        try p.frame();
    }
    /// The middle of the row of `name`.
    pub fn row(p: *Play, name: []const u8) !f32 {
        for (p.app.rows.items, 0..) |r, i| {
            if (std.mem.eql(u8, r.item.name, name)) return p.app.list.y + @as(f32, @floatFromInt(i)) * 42 + 20 - p.app.scroll;
        }
        return error.NoSuchRow;
    }
};

fn idle(_: *Play) !void {}
fn memory(p: *Play) !void {
    try p.click(200, 420);
    p.h.move(5, 5);
}
fn disk(p: *Play) !void {
    try p.click(22 + 143 * 3 + 30, 420);
    p.h.move(5, 5);
}
fn internet(p: *Play) !void {
    try p.click(22 + 143 * 4 + 30, 420);
    p.h.move(5, 5);
}
fn graphics(p: *Play) !void {
    try p.click(22 + 143 * 2 + 30, 420);
    p.h.move(5, 5);
}
fn hover(p: *Play) !void {
    p.h.move(420, 200);
    try p.frame();
    try p.second();
    try p.second();
}
fn hoverLeft(p: *Play) !void {
    p.h.move(700, 200);
    try p.frame();
}
fn openPicked(p: *Play) !void {
    try p.click(32, try p.row("Web browser"));
    try p.click(200, try p.row("web-graphics"));
    p.h.move(300, try p.row("web-addon"));
}
fn everyProcess(p: *Play) !void {
    try p.click(190, 535);
    try p.click(300, try p.row("films"));
}
fn ask(p: *Play) !void {
    try p.click(300, try p.row("Films"));
    p.app.key(.close);
}
fn askForce(p: *Play) !void {
    try p.click(300, try p.row("Web browser"));
    const W: f32 = @floatFromInt(p.h.size[0]);
    try p.click(W - 50, @as(f32, @floatFromInt(p.h.size[1])) - 32);
}

pub fn play(p: *Play, gpa: std.mem.Allocator, scene: Scene, h: *Harness, fonts: *const zui.text.Fonts, app: *App) !void {
    try h.init(gpa, .{ .size = scene.size, .scale = scene.scale, .fonts = fonts, .format = .argb8888 });
    errdefer h.deinit();
    app.* = .init(gpa);
    errdefer app.deinit();
    app.dark = scene.dark;
    app.clock = clock;
    app.twelve = true;
    p.* = .{ .h = h, .app = app, .out = .{ .arena = .init(gpa) }, .mood = scene.mood };
    errdefer p.out.arena.deinit();
    try p.frame();
    for (0..scene.seconds) |_| try p.second();
    try scene.run(p);
    try p.frame();
    try p.frame();
}

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.c_allocator;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const dir = if (args.len > 1) args[1] else "shots";
    try std.Io.Dir.cwd().createDirPath(io, dir);
    var fonts: zui.text.Fonts = .{};
    if (fonts_mod.desktop(&fonts, .of(init.minimal.environ))) |_| {} else |_| fonts = fonts_mod.forTests();
    var chrome: zui.surface.Chrome = .{};
    for (scenes) |scene| {
        // Names after DIR: only those.
        if (args.len > 2) for (args[2..]) |n| {
            if (std.mem.eql(u8, n, scene.name)) break;
        } else continue;
        var h: Harness = undefined;
        var app: App = undefined;
        var p: Play = undefined;
        play(&p, gpa, scene, &h, &fonts, &app) catch |e| {
            std.debug.print("scene {s}: {t}\n", .{ scene.name, e });
            return e;
        };
        defer h.deinit();
        defer app.deinit();
        defer p.out.arena.deinit();
        chrome.cutCorners(h.pixels, h.width, h.height, scene.scale, h.size, &.{zui.draw.DeviceRect.whole(h.width, h.height)});
        const png = try h.png(gpa);
        defer gpa.free(png);
        var name: [128]u8 = undefined;
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name, "{s}/{s}.png", .{ dir, scene.name }), .data = png });
    }
    // What a picture costs.
    var painter: @import("glow.zig").Painter = .{ .gpa = gpa };
    var pic: @import("glow.zig").Picture = .{ .width = 760, .height = 262, .scale = 1, .dark = false, .all = @splat(0.4), .one = @splat(0.2) };
    try painter.paint(&pic);
    const t0 = zui.os.sys.monoNs();
    for (0..100) |i| {
        pic.shift = @floatFromInt(i % 12);
        try painter.paint(&pic);
    }
    std.debug.print("a picture takes {d} us\n", .{(zui.os.sys.monoNs() - t0) / 100_000});
}

const testing = std.testing;

const Rig = struct {
    h: Harness = undefined,
    app: App = undefined,
    p: Play = undefined,
    fonts: zui.text.Fonts = undefined,

    fn start(r: *Rig, scene: Scene) !void {
        r.fonts = fonts_mod.forTests();
        try play(&r.p, testing.allocator, scene, &r.h, &r.fonts, &r.app);
    }
    fn deinit(r: *Rig) void {
        r.h.deinit();
        r.app.deinit();
        r.p.out.arena.deinit();
    }
    fn picked(r: *Rig) []const u8 {
        return (r.app.model.byId(r.app.picked orelse return "") orelse return "?").name;
    }
};

test "every scene plays, and each frame is what a whole redraw would give" {
    for (scenes) |s| {
        var r: Rig = .{};
        var scene = s;
        scene.seconds = @min(scene.seconds, 12);
        r.start(scene) catch |e| {
            std.debug.print("scene {s}: {t}\n", .{ s.name, e });
            return e;
        };
        defer r.deinit();
        try r.h.expectFullRedraw();
    }
}

test "pointing at the picture holds it still, and it goes on after" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .mood = .busy });
    defer r.deinit();
    r.h.move(400, 200);
    try r.p.frame();
    const paints = r.app.paints;
    const held = r.app.held.?;
    for (0..5) |_| try r.p.second();
    try testing.expectEqual(held, r.app.held.?);
    try testing.expectEqual(paints, r.app.paints);
    // A minute on it has to move: what it showed first is forgotten.
    for (0..80) |_| try r.p.second();
    try testing.expect(r.app.model.now - r.app.held.? <= 66);
    r.h.move(400, 700);
    try r.p.frame();
    try testing.expectEqual(@as(?u64, null), r.app.held);
}

test "a second is painted a few times while it slides, then not at all" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 20 });
    defer r.deinit();
    const before = r.app.paints;
    r.p.n += 1;
    try sample(&r.p.out, .calm, r.p.n, null);
    try r.app.take(&r.p.out, r.h.now);
    r.h.ui.refresh();
    try r.p.frame();
    var frames: usize = 0;
    // As the window's loop does: a frame when one is due.
    while (r.h.ui.deadline()) |t| : (frames += 1) {
        if (frames > 40) return error.NeverRests;
        if (t > r.h.now) r.h.advance(t - r.h.now);
        try r.p.frame();
        if (!r.h.ui.needs and r.h.ui.deadline() == null) break;
    }
    const n = r.app.paints - before;
    try testing.expect(n >= 5 and n <= 14);
    // It has come to rest where the next second starts from.
    r.h.advance(ms(300));
    try r.p.frame();
    try testing.expectEqual(before + n, r.app.paints);
}

test "a click picks, another lets go; folding away a picked process picks its app" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    try r.p.click(300, try r.p.row("Films"));
    try testing.expectEqualStrings("Films", r.picked());
    try r.p.click(300, try r.p.row("Films"));
    try testing.expectEqualStrings("", r.picked());
    try r.p.click(32, try r.p.row("Web browser"));
    try testing.expectEqualStrings("", r.picked());
    try r.p.click(300, try r.p.row("web-graphics"));
    try testing.expectEqualStrings("web-graphics", r.picked());
    try r.p.click(32, try r.p.row("Web browser"));
    try testing.expectEqualStrings("Web browser", r.picked());
    try testing.expectError(error.NoSuchRow, r.p.row("web-graphics"));
}

test "the keyboard does all of it, and brings the picked row into sight" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8, .size = view_mod.min_size });
    defer r.deinit();
    for (0..9) |_| r.app.key(.down);
    try r.p.frame();
    try r.p.frame();
    try testing.expectEqual(r.app.rows.items[8].item.id, r.app.picked.?);
    const y = r.app.list.y + 8 * 42 - r.app.scroll;
    try testing.expect(y >= r.app.list.y and y + 40 <= r.app.list.bottom());
    for (0..9) |_| r.app.key(.up);
    r.app.key(.right);
    try testing.expect(r.app.rows.items[1].sub);
    r.app.key(.down);
    r.app.key(.left);
    try testing.expectEqual(r.app.rows.items[0].item.id, r.app.picked.?);
    r.app.key(.left);
    try testing.expect(!r.app.rows.items[1].sub);
    // Switching keeps the picked process, inside its app.
    r.app.key(.view);
    r.app.key(.down);
    const p = r.app.picked.?;
    r.app.key(.view);
    try testing.expectEqual(p, r.app.picked.?);
    try r.p.frame();
}

test "closing asks first, a double click isn't an answer, and the desktop can't be closed" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    const y = @as(f32, @floatFromInt(r.h.size[1])) - 32;
    const right = @as(f32, @floatFromInt(r.h.size[0])) - 50;
    try r.p.click(300, try r.p.row("Films"));
    try r.p.click(right, y);
    try testing.expectEqual(@as(?bool, true), r.app.ask);
    try r.p.click(right, y);
    try testing.expectEqual(@as(?view_mod.End, null), r.app.end);
    r.h.advance(ms(600));
    try r.p.click(right, y);
    const e = r.app.end.?;
    try testing.expect(e.force and e.id == r.app.picked.?);
    // It ends: the row goes, and the foot says so.
    r.app.end = null;
    r.p.without = 4;
    try r.p.second();
    try testing.expectEqualStrings("Films has closed.", r.app.note);
    try testing.expectError(error.NoSuchRow, r.p.row("Films"));
    try testing.expectEqual(@as(?u64, null), r.app.picked);

    r.app.picked = 1 << 63 | 1;
    r.app.key(.close);
    try testing.expectEqual(@as(?bool, null), r.app.ask);
}

test "rows don't move under the pointer" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .mood = .busy, .seconds = 44 });
    defer r.deinit();
    r.h.move(300, try r.p.row("Photos"));
    try r.p.frame();
    var before: [16]u64 = undefined;
    const n = r.app.rows.items.len;
    for (r.app.rows.items, before[0..n]) |x, *b| b.* = x.item.id;
    for (0..20) |_| try r.p.second();
    for (r.app.rows.items, before[0..n]) |x, b| try testing.expectEqual(b, x.item.id);
}
