//! The window played headless with made-up apps. The tests play every scene; `zig build shots --
//! DIR` writes each as DIR/NAME.png, to look at without opening a window.

const std = @import("std");
const zui = @import("zui");
const view_mod = @import("view.zig");
const app_mod = @import("app.zig");
const read = @import("read.zig");
const model_mod = @import("model.zig");
const glow = @import("glow.zig");
const fonts_mod = @import("fonts.zig");
const App = app_mod.App;

const Harness = zui.ui.testing.Harness;
const ms = zui.motion.ms;
const nan = std.math.nan(f32);

const Part = struct { []const u8, []const u8, f32, i64 };
const Made = struct {
    name: []const u8,
    kind: read.Kind = .app,
    /// Processor, memory, graphics, disk, internet when calm.
    v: [5]f32,
    /// Each process with what it does, its share, and the minutes since it started.
    parts: []const Part,
};

/// Nobody's real apps.
const made = [_]Made{
    .{ .name = "Desktop", .kind = .desktop, .v = .{ 2.2, 0.9, 3, 0, 0 }, .parts = &.{ .{ "desktop-shell", "Panel, wallpaper", 5, 318 }, .{ "window-manager", "Draws windows", 4, 318 }, .{ "old-app-support", "Runs older apps", 1, 317 } } },
    .{ .name = "System services", .kind = .background, .v = .{ 1.1, 0.7, 0, 0.4, 0.01 }, .parts = &.{ .{ "system", "Starts everything", 2, 320 }, .{ "sound", "All sound", 3, 318 }, .{ "network", "Keeps you online", 1.4, 319 }, .{ "file-search", "Finds files", 4, 317 } } },
    .{ .name = "Web browser", .v = .{ 5, 2.6, 4, 0.3, 1.4 }, .parts = &.{ .{ "web-browser", "", 5, 131 }, .{ "web-graphics", "Draws pages", 2, 131 }, .{ "web-tab", "One website", 4, 58 }, .{ "web-tab", "One website", 2.6, 130 }, .{ "web-tab", "One website", 1.5, 86 }, .{ "web-tab", "One website", 0.7, 12 }, .{ "web-addon", "Add-ons", 0.8, 131 } } },
    .{ .name = "Code editor", .v = .{ 3, 1.1, 1, 0.2, 0.02 }, .parts = &.{ .{ "code-editor", "", 4, 188 }, .{ "code-hints-with-a-very-long-name", "Small helper", 3, 187 }, .{ "code-search", "Small helper", 0.7, 187 } } },
    .{ .name = "Films", .v = .{ 1.6, 0.09, 2, 0.1, 0.4 }, .parts = &.{.{ "films", "", 3, 41 }} },
    .{ .name = "Notes", .v = .{ 0.6, 0.01, 0, 0, 0 }, .parts = &.{.{ "notes", "", 2, 296 }} },
    .{ .name = "Photos", .v = .{ 0.1, 0.24, 0, 0, 0 }, .parts = &.{ .{ "photos", "", 1, 8 }, .{ "photos-reader", "Small helper", 1, 8 } } },
    .{ .name = "Calculator", .v = .{ 0, 0.004, 0, 0, 0 }, .parts = &.{.{ "calculator", "", 1, 2000 }} },
    .{ .name = "Weather", .v = .{ 0, 0.03, 0, 0, 0.001 }, .parts = &.{.{ "weather", "", 1, 9000 }} },
    .{ .name = "Music", .v = .{ 0.4, 0.12, 0, 0.02, 0.06 }, .parts = &.{ .{ "music", "", 3, 75 }, .{ "music-cover", "Small helper", 1, 75 } } },
    .{ .name = "Terminal", .v = .{ 0.3, 0.08, 0.2, 0, 0 }, .parts = &.{ .{ "terminal", "", 3, 210 }, .{ "shell", "Command line", 1, 210 } } },
};
/// The made-up now: a Friday morning.
const clock: i64 = 1_800_000_000;

const Mood = enum { calm, busy, full, no_gpu };

/// Second `n` of a made-up day.
fn sample(out: *read.Sample, mood: Mood, n: u64, without: ?u32) !void {
    _ = out.arena.reset(.retain_capacity);
    out.* = .{ .arena = out.arena };
    const a = out.arena.allocator();
    var random: std.Random.DefaultPrng = .init(n);
    const r = random.random();
    const has_gpu = mood != .no_gpu;
    out.wall = clock - 4000 + @as(i64, @intCast(n));
    out.gpu_shares = has_gpu;
    out.net_shares = true;
    out.machine = .{ .cpu = "Ryzen 5 7600", .cores = 6, .threads = 12, .memory = 15.4, .installed = 16, .memory_kind = "DDR5", .memory_speed = 5600, .slots = 2, .slots_used = 2, .swap = 8, .gpu = if (has_gpu) "Radeon RX 7700" else "", .vram = if (has_gpu) 12 else 0, .disk = "Made-up SSD 1 TB", .disk_dev = "nvme0n1", .free = 412, .net = "Ethernet", .link = "eth0" };
    out.pressure = .{ .{ .some = .{ 1.12, 0.84, 0.31 }, .full = .{ 0, 0, 0 } }, .{ .some = .{ 0, 0.02, 0.01 }, .full = .{ 0, 0.01, 0 } }, .{ .some = .{ 12.4, 4.18, 1.02 }, .full = .{ 3.5, 1.4, 0.4 } } };
    const t: f32 = @floatFromInt(n);
    var apps: std.ArrayList(read.App) = .empty;
    var procs: std.ArrayList(read.Proc) = .empty;
    var pid: u32 = 900;
    var sum: [5]f32 = @splat(0);
    var threads: f32 = 0;
    for (made, 0..) |m, i| {
        var v = m.v;
        for (&v, 0..) |*x, k| {
            if (k == 1) continue;
            x.* *= 0.75 + 0.5 * r.float(f32);
        }
        if (!has_gpu) v[2] = nan;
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
        var whole: read.Values = @splat(0);
        const app_no: u32 = @intCast(apps.items.len);
        for (m.parts, 0..) |p, k| {
            var pv: read.Values = @splat(0);
            const part = p[2] / all;
            for (pv[0..5], v) |*o, x| o.* = x * part;
            pv[5] = pv[3] * 0.7;
            pv[6] = pv[4] * 0.9;
            pv[7] = @round(2 + 30 * part);
            for (&whole, pv) |*o, x| o.* += x;
            threads += pv[7];
            pid += 7;
            const root = m.kind != .app and k == 0;
            if (root) for ([_]usize{ 3, 5, 4, 6 }) |q| {
                pv[q] = nan;
            };
            try procs.append(a, .{ .id = @as(u64, pid) << 22, .pid = pid, .parent = if (k == 0) 1 else parent, .app = app_no, .name = p[0], .cmd = p[0], .words = p[1], .user = if (root) "root" else "sam", .group = "app.slice", .started = clock - p[3] * 60, .state = if (k == 0 and pv[0] > 1) .running else .sleeping, .foreign = root, .v = pv, .extra = .{ .known = true, .rss = pv[1] * 1.3, .swap = 0, .fds = 24 } });
        }
        pid += 1000;
        try apps.append(a, .{ .id = 1 << 63 | @as(u64, i + 1), .name = m.name, .icon = "", .kind = m.kind, .v = whole, .parts = @intCast(m.parts.len) });
        for (&sum, v) |*o, x| o.* += x;
    }
    for (0..5) |k| out.facts[k] = sum[k];
    out.fact(.net).* += 0.2 * r.float(f32);
    if (!has_gpu) out.fact(.gpu).* = nan;
    out.fact(.read).* = sum[3] * 0.7;
    out.fact(.down).* = sum[4] * 0.9;
    out.fact(.clock).* = if (mood == .busy) 4.6 else 1.4;
    out.fact(.heat).* = if (mood == .busy) 71 else 49;
    out.fact(.swap).* = 0.2;
    out.fact(.vram).* = if (has_gpu) 2.1 else nan;
    out.fact(.gpu_heat).* = if (has_gpu) 46 else nan;
    out.fact(.watts).* = if (has_gpu) 31 else nan;
    out.fact(.stall_cpu).* = 1.12;
    out.fact(.stall_mem).* = 0;
    out.fact(.stall_io).* = 12.4;
    out.apps = apps.items;
    out.procs = procs.items;
}

pub const Scene = struct {
    name: []const u8,
    mood: Mood = .busy,
    dark: bool = true,
    size: [2]u32 = view_mod.start_size,
    scale: zui.draw.Scale = .one,
    seconds: u64 = 70,
    run: *const fn (*Play) anyerror!void = idle,
};

pub const scenes = [_]Scene{
    .{ .name = "activity" },
    .{ .name = "light", .dark = false },
    .{ .name = "calm-light", .dark = false, .mood = .calm },
    .{ .name = "pink-tree", .run = pinkTree },
    .{ .name = "full-memory", .mood = .full, .dark = false, .run = memory },
    .{ .name = "hover", .run = hover },
    .{ .name = "hover-left", .dark = false, .run = hoverLeft },
    .{ .name = "pin", .run = pin },
    .{ .name = "open-picked", .run = openPicked },
    .{ .name = "processes", .dark = false, .run = everyProcess },
    .{ .name = "sorted", .run = sorted },
    .{ .name = "search", .run = search },
    .{ .name = "no-match", .dark = false, .run = noMatch },
    .{ .name = "many-columns", .run = manyColumns },
    .{ .name = "ask", .dark = false, .run = ask },
    .{ .name = "ask-force", .run = askForce },
    .{ .name = "menu-range", .run = menuRange },
    .{ .name = "menu-columns", .run = menuColumns },
    .{ .name = "menu-more", .dark = false, .run = menuMore },
    .{ .name = "menu-colours", .run = menuColours },
    .{ .name = "menu-row", .run = menuRow },
    .{ .name = "pressure", .run = pressure },
    .{ .name = "users", .dark = false, .run = users },
    .{ .name = "help", .run = help },
    .{ .name = "disk", .run = disk },
    .{ .name = "network", .dark = false, .run = network },
    .{ .name = "no-graphics-card", .mood = .no_gpu, .run = graphics },
    .{ .name = "hour", .seconds = 1900, .run = hour },
    .{ .name = "first-look", .seconds = 0 },
    .{ .name = "after-9-seconds", .seconds = 9 },
    .{ .name = "small", .size = view_mod.min_size, .run = openPicked },
    .{ .name = "wide", .size = .{ 1500, 1000 }, .dark = false },
    .{ .name = "scale-1.25", .scale = .{ .per120 = 150 } },
    .{ .name = "scale-2", .scale = .whole(2), .dark = false },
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
    /// One second's numbers, nothing drawn.
    pub fn quick(p: *Play) !void {
        p.n += 1;
        try sample(&p.out, p.mood, p.n, p.without);
        try p.app.take(&p.out, p.h.now);
        p.h.ui.refresh();
    }
    /// One second goes by: its numbers, the slide, and the rest.
    pub fn second(p: *Play) !void {
        try p.quick();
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
    /// The wheel, until the row of `name` is in sight.
    pub fn find(p: *Play, name: []const u8) !void {
        p.h.ui.refresh();
        try p.frame();
        const l = p.app.list;
        const y = try p.row(name);
        if (y > l.y + 20 and y < l.bottom() - 20) return;
        _ = p.app.wheel(l.x + 50, l.y + 5, 0, y - l.y - l.h / 2);
        p.h.ui.refresh();
        try p.frame();
    }
    /// Well after the last click: not a double one.
    pub fn pick(p: *Play, name: []const u8) !void {
        p.h.advance(ms(700));
        try p.find(name);
        try p.click(300, try p.row(name));
    }
    pub fn fold(p: *Play, name: []const u8) !void {
        try p.find(name);
        try p.click(view_mod.edgeOf(p.width()) + 4, try p.row(name));
    }
    pub fn width(p: *Play) f32 {
        return @floatFromInt(p.h.size[0]);
    }
    /// The middle of the row of `name`.
    pub fn row(p: *Play, name: []const u8) !f32 {
        for (p.app.rows.items, 0..) |r, i| {
            if (std.mem.eql(u8, r.item.name, name)) return p.app.list.y + (@as(f32, @floatFromInt(i)) + 0.5) * p.app.row_height - p.app.scroll;
        }
        return error.NoSuchRow;
    }
    /// The middle of the row of tools over the list.
    pub fn tools(p: *Play) f32 {
        return p.app.list.y - 37 - 26;
    }
    pub fn type_(p: *Play, words: []const u8) !void {
        p.app.key(.find);
        p.app.query.set(p.app.gpa, words, words.len);
        p.app.query.mark = p.app.query.caret;
        p.app.queryChanged();
        p.h.ui.refresh();
        try p.frame();
    }
};

fn away(p: *Play) void {
    p.h.move(5, 70);
}
fn idle(p: *Play) !void {
    away(p);
}
fn metric(p: *Play, n: f32) !void {
    const y = p.app.list.y - 260 + 90;
    try p.click(p.width() / 5 * (n + 0.5), y);
    away(p);
}
fn memory(p: *Play) !void {
    try metric(p, 1);
}
fn graphics(p: *Play) !void {
    try metric(p, 2);
}
fn disk(p: *Play) !void {
    try metric(p, 3);
}
fn network(p: *Play) !void {
    try metric(p, 4);
}
fn hover(p: *Play) !void {
    p.h.move(420, 250);
    try p.frame();
    try p.second();
    try p.second();
}
fn hoverLeft(p: *Play) !void {
    p.h.move(860, 250);
    try p.frame();
}
fn pin(p: *Play) !void {
    try p.click(500, 250);
    away(p);
}
fn pinkTree(p: *Play) !void {
    p.app.setWarm(.pink);
    p.app.setMode(.tree);
    away(p);
}
fn openPicked(p: *Play) !void {
    try p.fold("Web browser");
    try p.pick("web-graphics");
    p.h.move(300, try p.row("web-addon"));
}
fn everyProcess(p: *Play) !void {
    try p.click(view_mod.edgeOf(p.width()) + 90, p.tools());
    try p.pick("films");
}
fn sorted(p: *Play) !void {
    p.app.sortBy(.name);
    away(p);
}
fn search(p: *Play) !void {
    try p.type_("web");
    away(p);
}
fn noMatch(p: *Play) !void {
    try p.type_("cpu>90 zebra");
    away(p);
}
fn manyColumns(p: *Play) !void {
    p.app.chosen = .full;
    p.app.settings.compact = true;
    p.app.across = 300;
    away(p);
}
fn ask(p: *Play) !void {
    try p.pick("Films");
    p.app.key(.delete);
    away(p);
}
fn askForce(p: *Play) !void {
    try p.pick("Web browser");
    p.app.askTo(true);
    away(p);
}
fn menuRange(p: *Play) !void {
    p.app.menu = .range;
    p.h.move(850, 200);
}
fn menuColumns(p: *Play) !void {
    p.app.menu = .columns;
    away(p);
}
fn menuMore(p: *Play) !void {
    try p.click(p.width() - view_mod.edgeOf(p.width()) + 5 - 15, 28);
}
fn menuColours(p: *Play) !void {
    p.app.menu = .style;
    away(p);
}
fn menuRow(p: *Play) !void {
    p.app.right = .{ 300, try p.row("Films") };
    away(p);
}
fn pressure(p: *Play) !void {
    p.app.show(.pressure);
    away(p);
}
fn users(p: *Play) !void {
    p.app.show(.users);
    away(p);
}
fn help(p: *Play) !void {
    p.app.show(.help);
    away(p);
}
fn hour(p: *Play) !void {
    p.app.setRange(.hour);
    away(p);
}

pub fn play(p: *Play, gpa: std.mem.Allocator, scene: Scene, h: *Harness, fonts: *const zui.text.Fonts, app: *App) !void {
    try h.init(gpa, .{ .size = scene.size, .scale = scene.scale, .fonts = fonts, .format = .argb8888 });
    errdefer h.deinit();
    app.* = try .init(gpa);
    errdefer app.deinit();
    app.dark = scene.dark;
    app.clock = clock;
    app.twelve = true;
    p.* = .{ .h = h, .app = app, .out = .{ .arena = .init(gpa) }, .mood = scene.mood };
    errdefer p.out.arena.deinit();
    try p.frame();
    for (0..scene.seconds) |i| if (i + 70 < scene.seconds) try p.quick() else try p.second();
    try scene.run(p);
    p.h.ui.refresh();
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
    const env: zui.os.sys.Environ = .of(init.minimal.environ);
    if (fonts_mod.desktop(&fonts, env)) |_| {} else |_| fonts = fonts_mod.forTests();
    var icons: @import("icons.zig").Icons = try .init(gpa, env);
    defer icons.deinit();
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
        // For its own icon in the corner.
        app.icons = &icons;
        h.ui.refresh();
        try p.frame();
        chrome.cutCorners(h.pixels, h.width, h.height, scene.scale, h.size, &.{zui.draw.DeviceRect.whole(h.width, h.height)});
        const png = try h.png(gpa);
        defer gpa.free(png);
        var name: [128]u8 = undefined;
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name, "{s}/{s}.png", .{ dir, scene.name }), .data = png });
    }
    // What a picture costs.
    var painter: glow.Painter = .{ .gpa = gpa };
    defer painter.deinit();
    var pic: glow.Picture = .{ .width = 980, .height = 280, .scale = 1, .light = false, .warm = .orange, .side = 38, .steps = 60, .blank = 0, .shift = 0 };
    pic.all = @splat(0.4);
    pic.one = @splat(0.2);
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
        return (r.app.item() orelse return "").name;
    }
    fn first(r: *Rig) []const u8 {
        return r.app.rows.items[0].item.name;
    }
};

/// Every scene plays, and each frame is what a whole redraw would give. In four parts: they run
/// side by side.
fn playAll(part: usize) !void {
    for (scenes, 0..) |s, i| {
        if (i % 4 != part) continue;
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
test "every scene plays, and redraws only what changed" {
    var threads: [4]std.Thread = undefined;
    var bad: [4]?anyerror = @splat(null);
    for (&threads, &bad, 0..) |*t, *b, i| t.* = try std.Thread.spawn(.{}, struct {
        fn run(part: usize, out: *?anyerror) void {
            playAll(part) catch |e| {
                out.* = e;
            };
        }
    }.run, .{ i, b });
    for (threads) |t| t.join();
    for (bad) |b| if (b) |e| return e;
}

test "pointing at the picture holds it still, and it goes on after" {
    var r: Rig = .{};
    try r.start(.{ .name = "t" });
    defer r.deinit();
    r.h.move(400, 250);
    try r.p.frame();
    const paints = r.app.paints;
    const held = r.app.held.?;
    for (0..5) |_| try r.p.second();
    try testing.expectEqual(held, r.app.held.?);
    try testing.expectEqual(paints, r.app.paints);
    r.h.move(400, 60);
    try r.p.frame();
    try r.p.frame();
    try testing.expectEqual(@as(?u64, null), r.app.held);
    try testing.expect(r.app.paints > paints);
}

test "a second is painted a few times while it slides, then not at all" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 20 });
    defer r.deinit();
    const before = r.app.paints;
    try r.p.quick();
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
    try testing.expect(n >= 5 and n <= 20);
    // It has come to rest where the next second starts from.
    r.h.advance(ms(300));
    try r.p.frame();
    try testing.expectEqual(before + n, r.app.paints);
}

test "a click on the picture shows that second, everywhere, until it goes live again" {
    var r: Rig = .{};
    try r.start(.{ .name = "t" });
    defer r.deinit();
    try testing.expectEqualStrings("Code editor", r.first());
    try pin(&r.p);
    const t = r.app.pin.?;
    try testing.expect(t > 35 and t < 45);
    // The browser was busy then, the editor wasn't yet.
    try testing.expectEqualStrings("Web browser", r.first());
    try testing.expectEqualStrings("Web browser", r.app.who().?.name);
    // Time goes on; what is shown doesn't.
    for (0..3) |_| try r.p.second();
    try testing.expectEqual(t, r.app.pin.?);
    try testing.expectEqualStrings("Web browser", r.first());
    r.app.key(.left);
    try testing.expectEqual(t - 1, r.app.pin.?);
    // Nothing of a second gone by can be ended.
    try r.p.pick("Films");
    r.app.key(.delete);
    try testing.expectEqual(@as(?app_mod.Dialog, null), r.app.dialog);
    r.app.key(.escape);
    try testing.expectEqual(@as(?u64, null), r.app.pin);
    try testing.expectEqualStrings("Code editor", r.first());
    // Its peak is a press away.
    r.app.pinAt(r.app.trace().peak_at);
    try testing.expectApproxEqAbs(r.app.trace().peak, r.app.model.total(.cpu, r.app.at()), 0.001);
}

test "a pause in the first minute stays on its second" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 12 });
    defer r.deinit();
    r.app.key(.space);
    for (0..3) |_| try r.p.second();
    try testing.expectEqual(@as(?u64, 12), r.app.pin);
    try testing.expectEqual(@as(?u64, 12), r.app.held);
}

test "a click picks, another lets go; folding away a picked process picks its app" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    try r.p.pick("Films");
    try testing.expectEqualStrings("Films", r.picked());
    try r.p.pick("Films");
    try testing.expectEqualStrings("", r.picked());
    try r.p.fold("Web browser");
    try testing.expectEqualStrings("", r.picked());
    try r.p.pick("web-graphics");
    try testing.expectEqualStrings("web-graphics", r.picked());
    try r.p.fold("Web browser");
    try testing.expectEqualStrings("Web browser", r.picked());
    try testing.expectError(error.NoSuchRow, r.p.row("web-graphics"));
}

test "the keyboard does all of it, and brings the picked row into sight" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8, .size = view_mod.min_size });
    defer r.deinit();
    for (0..9) |_| r.app.key(.down);
    r.h.ui.refresh();
    try r.p.frame();
    try testing.expectEqual(r.app.rows.items[8].item.id, r.app.picked.?);
    const y = r.app.list.y + 8 * r.app.row_height - r.app.scroll;
    try testing.expect(y >= r.app.list.y - 0.5 and y + r.app.row_height <= r.app.list.bottom() + 0.5);
    for (0..9) |_| r.app.key(.up);
    try testing.expectEqual(@as(usize, 11), r.app.rows.items.len);
    r.app.key(.right);
    try testing.expect(r.app.rows.items.len > 11 and r.app.rows.items[1].depth == 1);
    r.app.key(.down);
    r.app.key(.left);
    try testing.expectEqual(r.app.rows.items[0].item.id, r.app.picked.?);
    r.app.key(.left);
    try testing.expectEqual(@as(usize, 11), r.app.rows.items.len);
    // Another view keeps the picked process, inside its app.
    r.app.setMode(.processes);
    try r.p.type_("web-addon");
    r.app.key(.end);
    r.app.clearQuery();
    const p = r.app.picked.?;
    r.app.setMode(.apps);
    try testing.expectEqual(p, r.app.picked.?);
    for (r.app.rows.items) |x| {
        if (x.item.id == p) break;
    } else return error.NotShown;
    // An app's only process has no row of its own there: the app is picked.
    r.app.setMode(.processes);
    r.app.key(.end);
    r.app.setMode(.apps);
    try testing.expect(r.app.item().?.app == null);
}

test "closing asks first, a double click isn't an answer, and the desktop can't be closed" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    const H: f32 = @floatFromInt(r.h.size[1]);
    try r.p.pick("Films");
    try r.p.click(r.p.width() - 38 - 70, H - 23);
    const d = r.app.dialog.?.end;
    try testing.expect(!d.force and d.id == r.app.picked.?);
    // The answer's button, too soon and then not.
    const x = (r.p.width() + 420) / 2 - 22 - 20;
    const y = @round((H - 152) * 0.42) + 152 - 38;
    try r.p.click(x, y);
    try testing.expectEqual(@as(?app_mod.End, null), r.app.end);
    r.h.advance(ms(600));
    try r.p.click(x, y);
    try testing.expectEqual(d.id, r.app.end.?.id);
    // It ends: the row goes, and a note says so.
    r.app.end = null;
    r.p.without = 4;
    try r.p.second();
    try testing.expectEqualStrings("Films has closed", r.app.note);
    try testing.expectError(error.NoSuchRow, r.p.row("Films"));
    try testing.expectEqual(@as(?u64, null), r.app.picked);
    // It can still be looked at in the past.
    r.app.pinAt(r.app.model.now - 1);
    _ = try r.p.row("Films");
    r.app.pinAt(null);

    // Of the background work only the person's own, one at a time.
    r.app.setMode(.processes);
    for ([_][]const u8{ "sound", "system", "desktop-shell" }, 0..) |n, i| {
        try r.p.pick(n);
        try testing.expectEqual(i == 0, r.app.closable(r.app.item().?));
    }
    r.app.setMode(.apps);
    try r.p.pick("Desktop");
    r.app.key(.delete);
    try testing.expectEqual(@as(?app_mod.Dialog, null), r.app.dialog);
}

test "one that doesn't close is said to be open still" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    try r.p.pick("Notes");
    r.app.askTo(false);
    r.app.yes();
    for (0..6) |_| try r.p.second();
    try testing.expectEqualStrings("Notes is still open. Force stop ends it at once.", r.app.note);
}

test "rows don't move under the pointer" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 44 });
    defer r.deinit();
    r.h.move(300, try r.p.row("Films"));
    try r.p.frame();
    var before: [16]u64 = undefined;
    const n = r.app.rows.items.len;
    for (r.app.rows.items, before[0..n]) |x, *b| b.* = x.item.id;
    for (0..20) |_| try r.p.second();
    for (r.app.rows.items, before[0..n]) |x, b| try testing.expectEqual(b, x.item.id);
}

test "the search finds apps by what is in them, and by numbers" {
    var r: Rig = .{};
    try r.start(.{ .name = "t" });
    defer r.deinit();
    try r.p.type_("web-graph");
    // The app it is in stands over it, unfolded.
    try testing.expectEqual(@as(usize, 2), r.app.rows.items.len);
    try testing.expectEqualStrings("Web browser", r.first());
    try r.p.type_("cpu>20");
    try testing.expectEqualStrings("Code editor", r.first());
    r.app.setMode(.processes);
    try r.p.type_("user:root");
    try testing.expectEqual(@as(usize, 2), r.app.rows.items.len);
    r.app.setMode(.tree);
    try r.p.type_("web-addon");
    // The way to it from the first process shows.
    try testing.expectEqual(@as(usize, 2), r.app.rows.items.len);
    try testing.expectEqualStrings("web-browser", r.first());
    r.app.key(.escape);
    try testing.expectEqual(@as(usize, 0), r.app.query.words.items.len);
    try testing.expect(!r.app.typing);
}

test "a press on a column sorts by it, again turns it round, and it can be put back" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    const y = r.app.list.y - 19;
    try r.p.click(60, y);
    try testing.expectEqualStrings("Calculator", r.first());
    try r.p.click(60, y);
    try testing.expectEqualStrings("Web browser", r.first());
    r.app.setMetric(.mem);
    try testing.expectEqualStrings("Web browser", r.first());
}

test "the menus: a press beside one only closes it, and the columns stay to pick more" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    try r.p.click(r.p.width() - 60, 93);
    try testing.expect(r.app.menu.? == .range);
    // The third range.
    try r.p.click(r.p.width() - 120, 113 + 5 + 27 + 33 * 2.5);
    try testing.expectEqual(app_mod.Range.quarter, r.app.range);
    try testing.expect(r.app.menu == null);

    try r.p.click(r.p.width() - 38 - 15, r.p.tools());
    try testing.expect(r.app.menu.? == .columns);
    const m = r.app.menu_rect;
    // The first column: PID.
    try r.p.click(m.x + 60, m.y + 5 + 33 + 11 + 27 + 16);
    try testing.expect(r.app.menu != null);
    try testing.expect(!r.app.chosen.?.contains(.pid));
    // A row under the pointer isn't picked by the press that closes the menu.
    try r.p.click(300, try r.p.row("Films"));
    try testing.expect(r.app.menu == null and r.app.picked == null);
    // The right button on it does both.
    r.app.right = .{ 300, try r.p.row("Films") };
    r.h.ui.refresh();
    try r.p.frame();
    try testing.expectEqualStrings("Films", r.picked());
    try testing.expect(r.app.menu.? == .row);
}
