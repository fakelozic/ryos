//! The window and the card played headless on a made-up morning in Berlin. The tests play every
//! scene, each frame checked against a whole redraw; `zig build shots -- DIR` writes each as
//! DIR/NAME.png, to look at without opening a window.

const std = @import("std");
const zui = @import("zui");
const view_mod = @import("view.zig");
const app_mod = @import("app.zig");
const state_mod = @import("state.zig");
const card_mod = @import("card.zig");
const fonts_mod = @import("fonts.zig");
const Zone = @import("shared").zone.Zone;
const App = app_mod.App;
const Card = card_mod.Card;

const Harness = zui.ui.testing.Harness;
const ms = zui.motion.ms;

/// 2026-12-23 07:08:20 in Berlin, a Wednesday.
const morning: i64 = 1_798_006_100_000;

pub const Scene = struct {
    name: []const u8,
    page: app_mod.Page = .world,
    dark: bool = true,
    pink: bool = false,
    /// It is RyOS, in these colours.
    colors: ?zui.dbus.portal.Colors = null,
    twelve: bool = true,
    /// Nothing in it yet.
    empty: bool = false,
    size: [2]u32 = view_mod.start_size,
    scale: zui.draw.Scale = .one,
    run: *const fn (*Play) anyerror!void = idle,
};

pub const scenes = [_]Scene{
    .{ .name = "world" },
    .{ .name = "world-light", .dark = false },
    // In RyOS, in Pond.
    .{ .name = "ryos", .colors = zui.dbus.look.sample(true).colors },
    .{ .name = "ryos-light", .dark = false, .colors = zui.dbus.look.sample(false).colors },
    .{ .name = "ryos-options-light", .dark = false, .colors = zui.dbus.look.sample(false).colors, .run = optionsRyos },
    .{ .name = "world-pink-24", .pink = true, .twelve = false },
    .{ .name = "world-later", .run = later },
    .{ .name = "world-earlier-light", .dark = false, .run = earlier },
    .{ .name = "world-hover", .run = hoverCity },
    .{ .name = "world-many", .run = manyCities },
    .{ .name = "world-none", .run = noCities },
    .{ .name = "world-small", .size = view_mod.min_size },
    .{ .name = "world-wide", .size = .{ 1240, 800 } },
    .{ .name = "world-2x", .scale = .{ .per120 = 240 } },
    .{ .name = "world-1.25x-light", .dark = false, .scale = .{ .per120 = 150 } },
    .{ .name = "city", .run = openCity },
    .{ .name = "city-found", .run = findCity },
    .{ .name = "city-none-light", .dark = false, .run = findNothing },
    .{ .name = "options", .run = options },
    .{ .name = "options-light", .dark = false, .run = options },
    .{ .name = "options-pink", .pink = true, .run = options },
    .{ .name = "options-pink-light", .pink = true, .dark = false, .run = options },
    .{ .name = "options-on-1.25x", .scale = .{ .per120 = 150 }, .run = optionsOn },
    .{ .name = "alarms", .page = .alarms },
    .{ .name = "alarms-light", .page = .alarms, .dark = false },
    .{ .name = "alarms-24", .page = .alarms, .twelve = false },
    .{ .name = "alarms-empty", .page = .alarms, .empty = true },
    .{ .name = "alarms-edit", .page = .alarms, .run = edit },
    .{ .name = "alarms-edit-name", .page = .alarms, .dark = false, .run = editName },
    .{ .name = "alarms-new", .page = .alarms, .run = newAlarm },
    .{ .name = "alarms-edit-small", .page = .alarms, .size = .{ 520, 620 }, .run = edit },
    .{ .name = "alarms-switching", .page = .alarms, .run = switching },
    .{ .name = "alarms-told", .page = .alarms, .run = told },
    .{ .name = "alarms-alone", .page = .alarms, .run = alone },
    .{ .name = "alarms-close", .page = .alarms, .run = close },
    .{ .name = "alarms-unsaved", .page = .alarms, .size = .{ 520, 620 }, .run = unsaved },
    .{ .name = "alarms-aside-light", .page = .alarms, .dark = false, .run = aside },
    .{ .name = "alarms-2x", .page = .alarms, .scale = .{ .per120 = 240 }, .run = edit },
    .{ .name = "timer", .page = .timer },
    .{ .name = "timer-light", .page = .timer, .dark = false },
    .{ .name = "timer-going", .page = .timer, .run = timerGoing },
    .{ .name = "timer-paused-light", .page = .timer, .dark = false, .run = timerPaused },
    .{ .name = "timer-up", .page = .timer, .run = timerUp },
    .{ .name = "timer-small", .page = .timer, .size = view_mod.min_size, .run = timerGoing },
    .{ .name = "stopwatch", .page = .stopwatch },
    .{ .name = "stopwatch-going", .page = .stopwatch, .run = watchGoing },
    .{ .name = "stopwatch-laps", .page = .stopwatch, .run = laps },
    .{ .name = "stopwatch-laps-light", .page = .stopwatch, .dark = false, .run = laps },
    .{ .name = "stopwatch-many", .page = .stopwatch, .run = manyLaps },
    .{ .name = "stopwatch-1.25x", .page = .stopwatch, .scale = .{ .per120 = 150 }, .run = laps },
};

pub const Play = struct {
    h: *Harness,
    app: *App,

    fn draw(ui: *zui.Ui, p: *Play) void {
        view_mod.view(ui, p.app);
    }
    pub fn frame(p: *Play) !void {
        p.app.wall = morning + @as(i64, @intCast(p.h.now / std.time.ns_per_ms)) - 1000;
        _ = try p.h.frame(draw, p);
    }
    /// The page is so far down at once.
    pub fn scrollTo(p: *Play, place: f32) void {
        p.app.scrolls.getPtr(p.app.page).jump(place);
        p.h.ui.refresh();
    }
    /// Frames for so long, as a screen would ask for them.
    pub fn wait(p: *Play, milliseconds: u64) !void {
        const end = p.h.now + ms(milliseconds);
        while (p.h.now < end) {
            const next = if (p.h.ui.needs) p.h.now else if (p.h.ui.animating) p.h.now + ms(16) else p.h.ui.deadline() orelse end;
            p.h.now = @min(end, @max(next, p.h.now + ms(1)));
            try p.frame();
        }
    }
    /// The pointer goes to the middle of `name`, as it is on the screen.
    pub fn over(p: *Play, name: []const u8) ![2]f32 {
        const c = (p.h.handle(name) catch |e| {
            std.debug.print("nothing called \"{s}\"\n", .{name});
            return e;
        }).center();
        p.h.move(c[0], c[1]);
        try p.frame();
        return c;
    }
    pub fn click(p: *Play, name: []const u8) !void {
        const c = try p.over(name);
        p.h.press(c[0], c[1]);
        try p.frame();
        p.h.release(c[0], c[1]);
        try p.frame();
        try p.frame();
    }
    pub fn key(p: *Play, k: app_mod.Key) !void {
        _ = p.app.key(k);
        p.h.ui.refresh();
        try p.frame();
    }
    /// Typed into whatever takes it.
    pub fn type_(p: *Play, words: []const u8) !void {
        if (p.app.field()) |f| {
            f.put(p.app.gpa, words);
            p.app.fieldTyped();
        } else for (0..words.len) |i| _ = p.app.type_(words[i..][0..1]);
        p.h.ui.refresh();
        try p.frame();
        try p.frame();
    }
};

fn idle(_: *Play) !void {}
fn slideTo(p: *Play, part: f32) !void {
    const n = try p.h.handle("other time");
    const c = n.center();
    p.h.move(c[0], c[1]);
    p.h.press(c[0], c[1]);
    try p.frame();
    const wide: f32 = @floatFromInt(p.h.size[0]);
    for (1..9) |i| {
        p.h.move(c[0] + (part * wide * 0.75) * @as(f32, @floatFromInt(i)) / 8, c[1] + 3);
        try p.frame();
    }
    p.h.release(c[0] + part * wide * 0.75, c[1]);
    try p.frame();
}
fn later(p: *Play) !void {
    try slideTo(p, 0.23);
}
fn earlier(p: *Play) !void {
    try slideTo(p, -0.4);
}
fn hoverCity(p: *Play) !void {
    _ = try p.over("remove4e4185"); // New York
}
fn manyCities(p: *Play) !void {
    const s = p.app.begin();
    for ([_]u32{ 2147714, 292223, 2950159, 3448439, 1880252, 2988507, 184745, 1835848 }) |c| _ = s.cities.add(c);
    p.app.end(false);
    p.h.ui.refresh();
    try p.frame();
    try p.frame();
    p.scrollTo(300);
}
fn noCities(p: *Play) !void {
    while (p.app.places.items.len > 0) {
        var b: [24]u8 = undefined;
        try p.click(try std.fmt.bufPrint(&b, "remove{x}", .{p.app.places.items[0].city.id}));
    }
}
fn openCity(p: *Play) !void {
    try p.click("add0");
}
fn findCity(p: *Play) !void {
    try openCity(p);
    try p.type_("san");
    try p.key(.down);
}
fn findNothing(p: *Play) !void {
    try openCity(p);
    try p.type_("nowhere at all");
}
fn options(p: *Play) !void {
    try p.click("Options");
    _ = try p.over("option2");
}
/// In RyOS the first eight, about the look, aren't there.
fn optionsRyos(p: *Play) !void {
    try p.click("Options");
    _ = try p.over("option9");
}
/// The pointer on the one that is chosen.
fn optionsOn(p: *Play) !void {
    try p.click("Options");
    _ = try p.over("option1");
}
fn edit(p: *Play) !void {
    try p.click("change1");
    try p.type_("7");
}
fn editName(p: *Play) !void {
    try p.click("time2");
    try p.click("name2");
}
fn newAlarm(p: *Play) !void {
    try p.click("new0");
    try p.type_("645a");
    try p.click("day0");
    try p.click("day2");
}
fn switching(p: *Play) !void {
    try p.click("switch3");
    try p.wait(60);
}
fn told(p: *Play) !void {
    const s = p.app.begin();
    s.alarms.buf[0].snooze = p.app.now() + 540;
    s.alarms.buf[1].missed = p.app.now() - 80_000;
    p.app.end(true);
    p.app.can_wake = false;
}
fn alone(p: *Play) !void {
    p.app.rings_closed = false;
}
fn close(p: *Play) !void {
    try p.click("new0");
    try p.type_("505");
}
fn unsaved(p: *Play) !void {
    p.app.store.failed = true;
    p.h.ui.refresh();
}
fn aside(p: *Play) !void {
    p.app.store.aside = true;
    p.h.ui.refresh();
}
fn timerGoing(p: *Play) !void {
    try p.click("lengtha"); // 10 minutes
    try p.click("go0");
    try p.h.resize(p.h.size);
    p.h.advance(ms(187_000));
    try p.frame();
    try p.wait(2100);
}
fn timerPaused(p: *Play) !void {
    try timerGoing(p);
    try p.click("go0");
    try p.click("less0");
}
fn timerUp(p: *Play) !void {
    try timerGoing(p);
    p.h.advance(ms(500_000));
}
fn watchGoing(p: *Play) !void {
    try p.click("go0");
    try p.wait(400);
    p.h.advance(ms(4300));
}
fn laps(p: *Play) !void {
    try p.click("go0");
    for ([_]u64{ 42_180, 39_870, 47_020, 40_510, 44_300 }) |l| {
        p.h.advance(ms(l));
        try p.frame();
        try p.click("lap0");
    }
    p.h.advance(ms(12_340));
}
fn manyLaps(p: *Play) !void {
    try p.click("go0");
    for (0..75) |i| {
        p.h.advance(ms(61_000 + (i * 7919) % 23_000));
        p.app.wall = morning + @as(i64, @intCast(p.h.now / std.time.ns_per_ms)) - 1000;
        p.app.lap();
    }
    p.h.ui.refresh();
    try p.frame();
    try p.frame();
    p.scrollTo(500);
}

fn seed(app: *App) void {
    const s = app.begin();
    const alarm = @import("alarm.zig");
    for ([_]alarm.Alarm{
        .{ .id = 1, .hour = 7, .min = 0, .days = 0b0011111, .name = .from("Wake up") },
        .{ .id = 2, .hour = 9, .min = 30, .days = 0b1100000, .name = .from("Weekend") },
        .{ .id = 3, .hour = 22, .min = 45, .days = 0b1111111, .on = false, .name = .from("Go to bed") },
    }) |a| {
        var x = a;
        x.done = app.now();
        _ = s.alarms.add(x);
    }
    app.end(false);
}

pub fn play(gpa: std.mem.Allocator, scene: Scene, h: *Harness, fonts: *const zui.text.Fonts, app: *App) !void {
    try h.init(gpa, .{ .size = scene.size, .scale = scene.scale, .fonts = fonts, .format = .argb8888 });
    errdefer h.deinit();
    app.* = .init(gpa, null);
    errdefer app.deinit();
    app.wall = morning;
    app.desk = .{ .dark = scene.dark, .colors = scene.colors };
    app.ours = scene.colors != null;
    app.desk_twelve = scene.twelve;
    app.home = try .named(gpa, "Europe/Berlin");
    app.home_at = .{ 52.5, 13.4 };
    if (!scene.empty) seed(app);
    if (scene.pink) {
        app.begin().warm = .pink;
        app.end(false);
    }
    app.rings_changed = false;
    app.goTo(scene.page);
    var p: Play = .{ .h = h, .app = app };
    try p.frame();
    try scene.run(&p);
    for (0..3) |_| try p.frame();
}

const cards = [_]struct { name: []const u8, card: Card, scale: zui.draw.Scale = .one, over: []const u8 = "" }{
    .{ .name = "card-alarm", .card = .{ .painter = undefined, .big = "7:00 AM", .name = "Wake up", .small = "One more is waiting.", .later = "Snooze 10 minutes" }, .over = "later" },
    .{ .name = "card-timer-light", .card = .{ .painter = undefined, .light = true, .big = "Time is up", .name = "25 min timer", .later = "5 more minutes" } },
    .{ .name = "card-24-2x", .card = .{ .painter = undefined, .big = "07:00", .name = "Wake up", .later = "Snooze 10 minutes", .tint = .pink }, .scale = .{ .per120 = 240 } },
    .{ .name = "card-missed", .card = .{ .painter = undefined, .big = "7:00 AM", .name = "Wake up, and a name that is as long as a name may ever be", .small = "You missed it: the PC was off or asleep.", .stop = "OK" }, .over = "stop" },
    .{ .name = "card-window", .card = .{ .painter = undefined, .big = "7:00 AM", .name = "", .floats = false, .later = "Snooze 10 minutes" } },
};

fn drawCard(gpa: std.mem.Allocator, i: usize, h: *Harness, fonts: *const zui.text.Fonts, c: *Card) !void {
    c.* = cards[i].card;
    c.painter = .{ .gpa = gpa };
    const m: u32 = if (c.floats) card_mod.margin else 0;
    try h.init(gpa, .{ .size = .{ card_mod.size[0] + 2 * m, card_mod.size[1] + 2 * m }, .scale = cards[i].scale, .fonts = fonts, .format = .argb8888 });
    errdefer h.deinit();
    _ = try h.frame(Card.view, c);
    if (cards[i].over.len > 0) {
        const at = (try h.handle(cards[i].over)).center();
        h.move(at[0], at[1]);
        _ = try h.frame(Card.view, c);
        _ = try h.frame(Card.view, c);
    }
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const dir = if (args.len > 1) args[1] else "noon-shots";
    try std.Io.Dir.cwd().createDirPath(init.io, dir);
    // The desktop's own fonts, as in the window; the tests take zui's.
    var fonts: zui.text.Fonts = .{};
    if (fonts_mod.desktop(&fonts, .of(init.minimal.environ))) |_| {} else |_| fonts = fonts_mod.forTests();
    var chrome: zui.surface.Chrome = .{};
    for (scenes) |scene| {
        var h: Harness = undefined;
        var app: App = undefined;
        play(gpa, scene, &h, &fonts, &app) catch |e| {
            std.debug.print("scene {s}: {t}\n", .{ scene.name, e });
            return e;
        };
        defer h.deinit();
        defer app.deinit();
        chrome.cutCorners(h.pixels, h.width, h.height, scene.scale, h.size, &.{zui.draw.DeviceRect.whole(h.width, h.height)});
        try save(init.io, gpa, dir, scene.name, &h);
    }
    for (cards, 0..) |c, i| {
        var h: Harness = undefined;
        var card: Card = undefined;
        try drawCard(gpa, i, &h, &fonts, &card);
        defer h.deinit();
        defer card.deinit();
        try save(init.io, gpa, dir, c.name, &h);
    }
}
fn save(io: std.Io, gpa: std.mem.Allocator, dir: []const u8, name: []const u8, h: *Harness) !void {
    const png = try h.png(gpa);
    defer gpa.free(png);
    var b: [256]u8 = undefined;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&b, "{s}/{s}.png", .{ dir, name }), .data = png });
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────

const testing = std.testing;

test "every scene draws the same in pieces as whole" {
    const fonts = fonts_mod.forTests();
    for (scenes) |scene| {
        var h: Harness = undefined;
        var app: App = undefined;
        play(testing.allocator, scene, &h, &fonts, &app) catch |e| {
            std.debug.print("scene {s}: {t}\n", .{ scene.name, e });
            return e;
        };
        h.deinit();
        app.deinit();
    }
    for (0..cards.len) |i| {
        var h: Harness = undefined;
        var card: Card = undefined;
        try drawCard(testing.allocator, i, &h, &fonts, &card);
        h.deinit();
        card.deinit();
    }
}
