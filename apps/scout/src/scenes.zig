//! The card played headless on made-up files. The tests play every scene, each frame checked
//! against a whole redraw; `zig build shots -- DIR` writes each as DIR/NAME.png, to look at without
//! opening a window.

const std = @import("std");
const zui = @import("zui");
const view_mod = @import("view.zig");
const app_mod = @import("app.zig");
const fonts_mod = @import("fonts.zig");
const Icons = @import("shared").icons.Icons;
const App = app_mod.App;
const Row = app_mod.Row;

const Harness = zui.ui.testing.Harness;
const ms = zui.motion.ms;

/// 2026-12-23, a Wednesday, seven in the morning in Berlin.
pub const morning: i64 = 1_798_006_100;
const day = 86_400;

pub const Scene = struct {
    name: []const u8,
    dark: bool = true,
    /// It is RyOS, in these colours.
    colors: ?zui.dbus.portal.Colors = null,
    floats: bool = true,
    scale: zui.draw.Scale = .one,
    run: *const fn (*Play) anyerror!void = opened,
};

pub const scenes = [_]Scene{
    .{ .name = "opened" },
    .{ .name = "opened-light", .dark = false },
    .{ .name = "opened-new", .run = nothingYet },
    .{ .name = "found", .run = found },
    .{ .name = "found-light", .dark = false, .run = found },
    // In RyOS, in Pond.
    .{ .name = "ryos", .colors = zui.dbus.look.sample(true).colors, .run = found },
    .{ .name = "ryos-light", .dark = false, .colors = zui.dbus.look.sample(false).colors, .run = found },
    .{ .name = "found-down", .run = down },
    .{ .name = "found-hover", .run = hover },
    .{ .name = "found-2x", .scale = .{ .per120 = 240 }, .run = found },
    .{ .name = "found-1.25x-light", .dark = false, .scale = .{ .per120 = 150 }, .run = down },
    .{ .name = "found-window", .floats = false, .run = found },
    .{ .name = "inside", .colors = zui.dbus.look.sample(true).colors, .run = inside },
    .{ .name = "inside-light", .dark = false, .colors = zui.dbus.look.sample(false).colors, .run = inside },
    .{ .name = "copied", .colors = zui.dbus.look.sample(true).colors, .run = copied },
    .{ .name = "nothing", .run = nothing },
    .{ .name = "nothing-light", .dark = false, .run = nothing },
    .{ .name = "first-time", .run = firstTime },
    .{ .name = "first-time-apps", .run = firstApps },
    .{ .name = "broken", .run = broken },
    .{ .name = "failed-light", .dark = false, .run = failed },
    .{ .name = "long", .run = long },
    .{ .name = "picked-words", .run = pickedWords },
    .{ .name = "rolling", .run = rolling },
};

pub const Play = struct {
    h: *Harness,
    app: *App,

    fn draw(ui: *zui.Ui, p: *Play) void {
        view_mod.view(ui, p.app);
    }
    pub fn frame(p: *Play) !void {
        _ = try p.h.frame(draw, p);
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
        p.app.key(k);
        p.h.ui.refresh();
        try p.frame();
    }
    pub fn type_(p: *Play, words: []const u8) !void {
        p.app.field.put(p.app.gpa, words);
        p.app.typed();
        p.h.ui.refresh();
        try p.frame();
    }
    /// What the engine would say.
    pub fn answer(p: *Play, rows: []const Row) !void {
        _ = p.app.question();
        p.app.answered(rows, &.{});
        p.h.ui.refresh();
        try p.frame();
    }
};

const recent = [_]Row{
    .{ .kind = .app, .title = "Folio", .path = "/usr/share/applications/folio.desktop", .icon = "accessories-text-editor" },
    .{ .kind = .file, .title = "Trip to Lisbon.md", .path = "/home/me/Notes/Trip to Lisbon.md", .time = morning - 3000 },
    .{ .kind = .folder, .title = "Pictures", .path = "/home/me/Pictures", .time = morning },
    .{ .kind = .file, .title = "invoice-2026-11.pdf", .path = "/home/me/Documents/Bills/invoice-2026-11.pdf", .time = morning - 41 * day },
};
const files = [_]Row{
    .{ .kind = .app, .title = "Photos", .path = "/usr/share/applications/photos.desktop", .icon = "multimedia-photo-viewer" },
    .{ .kind = .folder, .title = "photos", .path = "/home/me/Pictures/photos", .time = morning },
    .{ .kind = .file, .title = "photo-wall.png", .path = "/home/me/Pictures/photo-wall.png", .time = morning - 800 },
    .{ .kind = .file, .title = "Photo ideas.md", .path = "/home/me/Notes/Photo ideas.md", .time = morning - day },
    .{ .kind = .file, .title = "team photo 2025.jpg", .path = "/home/me/Pictures/2025/Summer party/team photo 2025.jpg", .time = morning - 480 * day },
    .{ .kind = .file, .title = "photo_import.py", .path = "/home/me/code/tools/photo_import.py", .time = morning - 20 * day },
    .{ .kind = .file, .title = "photobook.zip", .path = "/home/me/Downloads/photobook.zip", .time = morning - 60 * day },
    .{ .kind = .folder, .title = "old-photos", .path = "/home/me/Archive/old-photos", .time = morning - 900 * day },
    .{ .kind = .file, .title = "Photosynthesis.odt", .path = "/home/me/School/Biology/Photosynthesis.odt", .time = morning - 700 * day },
    .{ .kind = .file, .title = "photo.svg", .path = "/home/me/code/site/photo.svg", .time = morning - 3 * day },
    .{ .kind = .file, .title = "photograph.txt", .path = "/home/me/photograph.txt", .time = morning - 12 * day },
};

fn opened(p: *Play) !void {
    try p.answer(&recent);
}
fn nothingYet(p: *Play) !void {
    try p.answer(&.{});
}
pub fn found(p: *Play) !void {
    try opened(p);
    try p.type_("photo");
    try p.answer(&files);
}
/// Settings has what was looked for, and so has something that was copied.
fn inside(p: *Play) !void {
    try p.type_("mouse");
    _ = p.app.question();
    p.app.answered(&.{
        .{ .kind = .thing, .title = "Mouse", .path = "/usr/share/applications/ryo-settings.desktop#mouse", .icon = "preferences-system", .place = "Settings" },
        .{ .kind = .thing, .title = "Mouse acceleration", .path = "/usr/share/applications/ryo-settings.desktop#mouse/accelerate", .icon = "preferences-system", .place = "Settings \u{b7} Mouse" },
        .{ .kind = .thing, .title = "Shake to find the pointer", .path = "/usr/share/applications/ryo-settings.desktop#mouse/shake", .icon = "preferences-system", .place = "Settings \u{b7} Mouse" },
        .{ .kind = .file, .title = "mouse-pad-order.pdf", .path = "/home/me/Documents/Bills/mouse-pad-order.pdf", .time = morning - 41 * day },
        .{ .kind = .file, .title = "Mouse and Man.epub", .path = "/home/me/Books/Mouse and Man.epub", .time = morning - 90 * day },
    }, &copies_of);
    p.h.ui.refresh();
    try p.frame();
}
const copies_of = [_]Row{
    .{ .kind = .copied, .title = "The mouse arrives on Tuesday between 9 and 12", .path = "/copied/7", .time = morning - 600 },
    .{ .kind = .copied, .title = "mouse.zig, mouse_tests.zig", .path = "/copied/3", .time = morning - day },
};
fn copied(p: *Play) !void {
    try inside(p);
    for (0..5) |_| try p.key(.down);
}
fn down(p: *Play) !void {
    try found(p);
    for (0..3) |_| try p.key(.down);
}
fn hover(p: *Play) !void {
    try found(p);
    _ = try p.over("row2");
}
fn nothing(p: *Play) !void {
    try p.type_("qwertzuiop");
    try p.answer(&.{});
}
fn firstTime(p: *Play) !void {
    p.app.state = .first_time;
    try p.type_("photo");
    try p.answer(&.{});
}
fn firstApps(p: *Play) !void {
    p.app.state = .first_time;
    try p.type_("photo");
    try p.answer(files[0..1]);
}
fn broken(p: *Play) !void {
    p.app.state = .broken;
    try p.type_("photo");
}
fn failed(p: *Play) !void {
    try found(p);
    p.app.said = "This app couldn't be started.";
    p.h.ui.refresh();
}
const on = "a name that goes on and on ";
const very_long = on ++ on ++ on ++ on ++ on ++ on ++ on ++ on ++ ".txt";
const deep = "a folder with a long name/a folder with a long name/a folder with a long name/a folder with a long name/";
fn long(p: *Play) !void {
    try p.type_("name that goes on and on until the field is full and then some more words, still going");
    try p.answer(&.{
        .{ .kind = .file, .title = very_long, .path = "/home/me/" ++ deep ++ very_long, .time = morning - 400 * day },
        .{ .kind = .file, .title = "broken\xff\nname.txt", .path = "/home/me/br\xff/broken\xff\nname.txt", .time = -5 },
        .{ .kind = .file, .title = "写真と名前.txt", .path = "/home/me/写真/写真と名前.txt", .time = 1 << 60 },
        .{ .kind = .file, .title = "name at the top.txt", .path = "/name at the top.txt", .time = morning + 90_000 },
    });
}
fn pickedWords(p: *Play) !void {
    try found(p);
    p.app.field.pickAll();
    p.h.ui.refresh();
}
fn rolling(p: *Play) !void {
    try found(p);
    try p.key(.page_down);
    try p.key(.page_down);
    try p.wait(60);
}

pub fn play(gpa: std.mem.Allocator, scene: Scene, h: *Harness, fonts: *const zui.text.Fonts, app: *App, icons: ?*Icons) !void {
    const m: u32 = if (scene.floats) view_mod.margin else 0;
    try h.init(gpa, .{ .size = .{ view_mod.size[0] + 2 * m, view_mod.size[1] + 2 * m }, .scale = scene.scale, .fonts = fonts, .format = .argb8888 });
    errdefer h.deinit();
    app.* = .init(gpa, "/home/me");
    errdefer app.deinit();
    app.now = morning;
    app.desk = .{ .dark = scene.dark, .colors = scene.colors };
    app.floats = scene.floats;
    app.icons = icons;
    var p: Play = .{ .h = h, .app = app };
    try p.frame();
    try scene.run(&p);
    for (0..3) |_| try p.frame();
    if (icons) |i| while (i.coming > 0) {
        zui.os.sys.sleepNs(std.time.ns_per_ms);
        if (i.take()) h.ui.refresh();
        try p.frame();
    };
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const dir = if (args.len > 1) args[1] else "scout-shots";
    try std.Io.Dir.cwd().createDirPath(init.io, dir);
    // The desktop's own fonts and icons, as in the window; the tests take zui's, and no icons.
    var fonts: zui.text.Fonts = .{};
    if (fonts_mod.desktop(&fonts, .of(init.minimal.environ))) |_| {} else |_| fonts = fonts_mod.forTests();
    for (scenes) |scene| {
        var icons: ?Icons = Icons.init(gpa, .of(init.minimal.environ), "scout") catch null;
        defer if (icons) |*i| i.deinit();
        var h: Harness = undefined;
        var app: App = undefined;
        play(gpa, scene, &h, &fonts, &app, if (icons) |*i| i else null) catch |e| {
            std.debug.print("scene {s}: {t}\n", .{ scene.name, e });
            return e;
        };
        defer h.deinit();
        defer app.deinit();
        const png = try h.png(gpa);
        defer gpa.free(png);
        var b: [256]u8 = undefined;
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = try std.fmt.bufPrint(&b, "{s}/{s}.png", .{ dir, scene.name }), .data = png });
    }
}

test "every scene draws the same in pieces as whole" {
    const fonts = fonts_mod.forTests();
    for (scenes) |scene| {
        var h: Harness = undefined;
        var app: App = undefined;
        play(std.testing.allocator, scene, &h, &fonts, &app, null) catch |e| {
            std.debug.print("scene {s}: {t}\n", .{ scene.name, e });
            return e;
        };
        h.deinit();
        app.deinit();
    }
}
