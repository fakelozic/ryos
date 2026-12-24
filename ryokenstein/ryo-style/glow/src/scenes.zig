//! The panel played without a screen, on made-up apps and windows. The tests play every scene, each frame
//! checked against a whole redraw; `zig build shots -- DIR` writes each as DIR/NAME.png.

const std = @import("std");
const zui = @import("zui");
const look = @import("look.zig");
const prefs = @import("prefs.zig");
const hands = @import("hands.zig");
const kit = @import("kit.zig");
const view_mod = @import("view.zig");
const fault = @import("fault.zig");
const app_mod = @import("app.zig");
const fonts_mod = @import("fonts.zig");
const memory = @import("memory.zig");
const Icons = @import("pictures").icons.Icons;
const Known = @import("apps").App;
const Note = @import("notify.zig").Note;
const words_mod = @import("markup");
const tray_mod = @import("tray.zig");
const tray_part = @import("tray");
const clip_tests = @import("clip_tests.zig");
const clip_picture = @import("clip_picture.zig");
const clip_file = @import("clip_file.zig");
const clock = @import("clock.zig");
const shot_mod = @import("shot.zig");

const App = app_mod.App;
const Kind = view_mod.Kind;
const Harness = zui.ui.testing.Harness;
const ms = zui.motion.ms;
const sys = zui.os.sys;

pub const Scene = struct {
    name: []const u8,
    scale: zui.draw.Scale = .one,
    screen: [2]f32 = .{ 1920, 1080 },
    choices: prefs.Prefs = .{},
    run: *const fn (*Play) anyerror!void = rest,
};

const fine: zui.draw.Scale = .{ .per120 = 150 };
const double: zui.draw.Scale = .{ .per120 = 240 };

pub const scenes = [_]Scene{
    .{ .name = "rest" },
    .{ .name = "rest-light", .choices = .{ .mode = .light } },
    .{ .name = "rest-mint", .choices = .{ .color = .mint } },
    .{ .name = "rest-1.25x", .scale = fine, .screen = .{ 1536, 864 } },
    .{ .name = "rest-2x", .scale = double, .screen = .{ 960, 540 } },
    .{ .name = "bottom", .choices = .{ .panel = .{ .side = .bottom } } },
    .{ .name = "bottom-crowded", .screen = .{ 1280, 720 }, .choices = .{ .panel = .{ .side = .bottom } }, .run = crowded },
    .{ .name = "dock-grown", .run = dockGrown },
    .{ .name = "dock-grown-1.25x", .scale = fine, .screen = .{ 1536, 864 }, .choices = .{ .mode = .light }, .run = dockGrown },
    .{ .name = "dock-largest", .choices = .{ .panel = .{ .dock = .{ .size = 64, .grow = 100 } } }, .run = dockGrown },
    .{ .name = "dock-smallest", .choices = .{ .panel = .{ .dock = .{ .size = 28, .grow = 0 } } }, .run = dockGrown },
    .{ .name = "dock-menu", .run = dockMenu },
    .{ .name = "top", .choices = .{ .panel = .{ .side = .top } }, .run = calendar },
    .{ .name = "graph", .choices = .{ .panel = .{ .memory = .graph, .twelve = true } } },
    .{ .name = "bare", .choices = .{ .panel = .{ .memory = .off, .date = false, .seconds = false }, .spaces = .{ .on = false } } },
    .{ .name = "crowded", .screen = .{ 1280, 720 }, .run = crowded },
    .{ .name = "start", .run = launcher },
    .{ .name = "start-light", .choices = .{ .mode = .light }, .run = launcher },
    .{ .name = "start-1.25x", .scale = fine, .screen = .{ 1536, 864 }, .run = launcher },
    .{ .name = "start-all", .run = everyApp },
    .{ .name = "start-all-light", .choices = .{ .mode = .light }, .run = everyApp },
    .{ .name = "start-all-top", .choices = .{ .panel = .{ .side = .top }, .launcher = .list }, .run = everyApp },
    .{ .name = "start-list", .choices = .{ .launcher = .list }, .run = launcher },
    .{ .name = "start-found", .run = found },
    .{ .name = "start-deeds", .run = deedsFound },
    .{ .name = "start-deeds-list", .choices = .{ .launcher = .list, .mode = .light }, .run = deedsFound },
    .{ .name = "start-nothing", .run = nothing },
    .{ .name = "didnt", .run = didNot },
    .{ .name = "wifi-failed", .run = wifiFailed },
    .{ .name = "start-power", .run = power },
    .{ .name = "start-menu", .run = menu },
    .{ .name = "start-empty", .choices = .{ .favourites = &.{} }, .run = launcher },
    .{ .name = "start-down", .run = down },
    .{ .name = "drag", .run = drag },
    .{ .name = "ask", .run = ask },
    .{ .name = "ask-light", .choices = .{ .mode = .light }, .run = ask },
    .{ .name = "ask-wrong", .run = wrong },
    .{ .name = "ask-wait", .choices = .{ .mode = .light }, .run = tooMany },
    .{ .name = "root", .run = root },
    .{ .name = "root-light", .choices = .{ .mode = .light }, .run = rootWrong },
    .{ .name = "root-app", .run = rootApp },
    .{ .name = "root-wrong", .run = rootWrong },
    .{ .name = "root-none", .choices = .{ .mode = .light }, .run = rootNone },
    .{ .name = "root-long", .run = rootLong },
    .{ .name = "ask-broken", .run = askBroken },
    .{ .name = "ask-locked", .run = askLocked },
    .{ .name = "net-silent", .run = netSilent },
    .{ .name = "ask-off", .run = askOff },
    .{ .name = "ask-off-light", .choices = .{ .mode = .light, .color = .mint }, .run = askOff },
    .{ .name = "ask-busy", .run = askBusy },
    .{ .name = "ask-keys", .run = askKeys },
    .{ .name = "ask-none", .choices = .{ .mode = .light }, .run = askNone },
    .{ .name = "end", .run = ends },
    .{ .name = "end-failed", .choices = .{ .panel = .{ .side = .bottom } }, .run = endFailed },
    .{ .name = "memory", .run = memorySeen },
    .{ .name = "memory-light", .choices = .{ .mode = .light }, .run = memorySeen },
    .{ .name = "memory-mint", .choices = .{ .color = .mint }, .run = memorySeen },
    .{ .name = "calendar", .run = calendar },
    .{ .name = "calendar-light", .choices = .{ .mode = .light }, .run = calendar },
    .{ .name = "panel-menu", .run = panelMenu },
    .{ .name = "sound", .run = soundSeen },
    .{ .name = "sound-light", .choices = .{ .mode = .light, .loud = true }, .run = soundSeen },
    .{ .name = "sound-small", .screen = .{ 1280, 420 }, .run = soundSmall },
    .{ .name = "sound-off", .run = soundOff },
    .{ .name = "quick", .run = quick },
    .{ .name = "net", .run = netSeen },
    .{ .name = "net-light", .choices = .{ .mode = .light, .color = .mint }, .run = netSeen },
    .{ .name = "net-off", .run = netOff },
    .{ .name = "net-ask", .run = netAsk },
    .{ .name = "message", .run = message },
    .{ .name = "messages", .run = messages },
    .{ .name = "messages-light", .choices = .{ .mode = .light }, .run = messages },
    .{ .name = "messages-mint", .choices = .{ .color = .mint }, .run = messages },
    .{ .name = "messages-open", .run = messagesOpen },
    .{ .name = "messages-top", .choices = .{ .panel = .{ .side = .top } }, .run = messagesOpen },
    .{ .name = "messages-top-right", .choices = .{ .notify = .{ .place = .top_right } }, .run = messagesOpen },
    .{ .name = "messages-2x", .scale = double, .screen = .{ 1200, 700 }, .run = messages },
    .{ .name = "messages-1.25x", .scale = fine, .screen = .{ 1536, 864 }, .run = messagesOpen },
    .{ .name = "messages-low", .screen = .{ 1280, 420 }, .run = messagesOpen },
    .{ .name = "messages-beside", .run = messagesBeside },
    .{ .name = "messages-secret", .choices = .{ .notify = .{ .words = false } }, .run = messages },
    .{ .name = "message-rich", .run = messageRich },
    .{ .name = "message-answer", .run = messageAnswer },
    .{ .name = "bell", .run = bell },
    .{ .name = "bell-light", .choices = .{ .mode = .light }, .run = bell },
    .{ .name = "bell-mint", .choices = .{ .color = .mint }, .run = bell },
    .{ .name = "bell-open", .run = bellOpen },
    .{ .name = "bell-flat", .choices = .{ .notify = .{ .group = false, .quiet = true }, .panel = .{ .twelve = true } }, .run = bell },
    .{ .name = "bell-top", .choices = .{ .panel = .{ .side = .top } }, .run = bellOpen },
    .{ .name = "bell-full", .screen = .{ 1280, 720 }, .run = bellFull },
    .{ .name = "bell-none", .run = bellNone },
    .{ .name = "more", .run = moreSeen },
    .{ .name = "more-light", .choices = .{ .mode = .light }, .run = moreSeen },
    .{ .name = "tray-menu", .run = trayMenu },
    .{ .name = "tray-under", .run = trayUnder },
    .{ .name = "clip", .run = clip },
    .{ .name = "clip-light", .choices = .{ .mode = .light }, .run = clip },
    .{ .name = "clip-mint", .choices = .{ .color = .mint }, .run = clip },
    .{ .name = "clip-keys", .run = clipKeys },
    .{ .name = "clip-mouse", .run = clipMouse },
    .{ .name = "clip-mouse-light", .choices = .{ .mode = .light, .color = .pink }, .run = clipMouse },
    .{ .name = "clip-end", .run = clipEnd },
    .{ .name = "clip-found", .run = clipFound },
    .{ .name = "clip-nothing", .run = clipNothing },
    .{ .name = "clip-none", .run = clipNone },
    .{ .name = "clip-off", .choices = .{ .clip = .{ .on = false } }, .run = clip },
    .{ .name = "clip-kinds", .run = clipKinds },
    .{ .name = "clip-top", .choices = .{ .panel = .{ .side = .top } }, .run = clip },
    .{ .name = "clip-1.25x", .scale = fine, .screen = .{ 1536, 864 }, .run = clip },
    .{ .name = "clip-2x", .scale = double, .screen = .{ 1200, 700 }, .run = clip },
    .{ .name = "shot", .run = shotBar },
    .{ .name = "shot-light", .choices = .{ .mode = .light }, .run = shotReady },
    .{ .name = "shot-mint", .choices = .{ .color = .mint }, .run = shotReady },
    .{ .name = "shot-window", .run = shotWindow },
    .{ .name = "shot-top", .choices = .{ .panel = .{ .side = .top } }, .run = shotBar },
    .{ .name = "shot-1.25x", .scale = fine, .screen = .{ 1536, 864 }, .run = shotReady },
    .{ .name = "shot-2x", .scale = double, .screen = .{ 960, 540 }, .run = shotWindow },
    .{ .name = "shot-taken", .run = shotTaken },
    .{ .name = "shot-taken-light", .choices = .{ .mode = .light }, .run = shotTaken },
    .{ .name = "clip-low", .screen = .{ 1280, 420 }, .run = clip },
};

fn known(id: []const u8, name: []const u8, icon: []const u8) Known {
    return .{ .id = id, .name = name, .also = if (std.mem.eql(u8, id, "folio")) "folio Text Editor;stone;" else "", .icon = icon, .file = "/usr/share/applications/x.desktop", .exec = "true", .in = "", .class = "", .terminal = false, .flatpak = std.mem.eql(u8, id, "flat") };
}
pub const installed = [_]Known{
    known("org.kde.ark", "Ark", "ark"),
    known("buzz", "Buzz", "buzz"),
    known("org.kde.kate", "Editor with a long name", "kate"),
    known("firefox", "Firefox", "firefox"),
    known("flat", "Flat Pack", "no-such-icon"),
    known("folio", "Folio", "folio"),
    known("com.mitchellh.ghostty", "Ghostty", "com.mitchellh.ghostty"),
    known("gimp", "GIMP", "gimp"),
    known("glance", "Glance", "glance"),
    known("org.kde.konsole", "Konsole", "utilities-terminal"),
    known("lull", "Lull", "lull"),
    known("noon", "Noon", "noon"),
    known("org.kde.okular", "Okular", "okular"),
    known("com.obsproject.Studio", "OBS Studio", "com.obsproject.Studio"),
    known("scout", "Scout", "scout"),
    known("steam", "Steam", "steam"),
    known("systemsettings", "System Settings", "systemsettings"),
    known("tally", "Tally", "tally"),
    known("tape", "Tape", "tape"),
    known("vlc", "VLC media player", "vlc"),
    known("watchtower", "Watchtower", "watchtower"),
    known("a1", "Weather", "weather-clear"),
    known("a2", "Work notes", "knotes"),
    known("a3", "Xournal", "xournalpp"),
    known("a4", "Yakuake", "yakuake"),
    known("a5", "Zoom", "Zoom"),
    // Not shown in the menu, but known.
    known("hidden", "Hidden", "x"),
    known("slack", "Slack", "slack"),
    known("org.telegram.desktop", "Telegram", "org.telegram.desktop"),
    known("com.discordapp.Discord", "Discord", "com.discordapp.Discord"),
    known("org.kde.kdeconnect.app", "KDE Connect", "kdeconnect"),
};
/// So many of them are in the launcher.
const in_menu = 26;

/// The surfaces as the program has them, each in a harness, and one mouse over all.
pub const Play = struct {
    gpa: std.mem.Allocator,
    app: *App,
    fonts: *const zui.text.Fonts,
    scale: zui.draw.Scale,
    now: u64 = 193 * 60 * std.time.ns_per_s,
    sheets: std.enums.EnumArray(Kind, ?*One) = .initFill(null),
    /// A window lies on the dock.
    covered: bool = false,
    /// Which one has the mouse button.
    grabbed: ?*One = null,

    const One = struct { h: Harness, app: *App, kind: Kind, what: u8, place: view_mod.Place, version: u64 = 0, moved: u64 = 0 };

    fn deinit(p: *Play) void {
        for (std.enums.values(Kind)) |k| p.drop(k);
    }
    fn drop(p: *Play, k: Kind) void {
        const s = p.sheets.get(k) orelse return;
        if (p.grabbed == s) p.grabbed = null;
        s.h.deinit();
        p.gpa.destroy(s);
        p.sheets.set(k, null);
    }

    fn arrange(p: *Play) !void {
        for (std.enums.values(Kind)) |k| {
            var w = view_mod.wanted(p.app, p.fonts, k);
            if (p.sheets.get(k)) |s| if (w == null or w.?.what != s.what) p.drop(k);
            const q = &(w orelse continue);
            if (k == .bar or k == .dock) {
                q.place.size[0] = @intFromFloat(p.app.screen[0]);
                if (k == .dock or p.app.low()) q.place.at[1] = @as(i32, @intFromFloat(p.app.screen[1])) - @as(i32, @intCast(q.place.size[1]));
            }
            if (p.sheets.get(k)) |s| {
                s.place = q.place;
                try s.h.resize(q.place.size);
                continue;
            }
            const s = try p.gpa.create(One);
            errdefer p.gpa.destroy(s);
            s.* = .{ .h = undefined, .app = p.app, .kind = k, .what = q.what, .place = q.place };
            try s.h.init(p.gpa, .{ .size = q.place.size, .scale = p.scale, .fonts = p.fonts, .format = .argb8888 });
            p.sheets.set(k, s);
        }
    }
    fn draw(ui: *zui.Ui, s: *One) void {
        view_mod.view(ui, s.app, s.kind);
    }
    /// Everything that is different is drawn, until nothing is.
    pub fn frame(p: *Play) !void {
        p.app.time = p.now;
        p.app.notes.bury();
        p.app.tray.bury();
        p.app.clip.bury();
        if (p.app.pictures.went) {
            p.app.pictures.went = false;
            p.app.stir();
        }
        _ = p.app.notes.step(p.app);
        _ = p.app.dock.step(p.app);
        _ = p.app.asking();
        _ = p.app.tray.due(p.app);
        for (0..12) |_| {
            try p.arrange();
            var any = false;
            for (std.enums.values(Kind)) |k| if (p.sheets.get(k)) |s| {
                s.h.now = p.now;
                s.h.ui.setMotion(p.app.choices().motion > 0);
                if (s.version != p.app.version or k == .dock and s.moved != p.app.dock.version) s.h.ui.refresh();
                if (!s.h.ui.needsFrameAt(p.now)) continue;
                any = true;
                s.version = p.app.version;
                s.moved = p.app.dock.version;
                _ = s.h.frame(draw, s) catch |e| {
                    std.debug.print("{t}: {t}\n", .{ k, e });
                    return e;
                };
            };
            if (!any) return;
        }
        for (std.enums.values(Kind)) |k| if (p.sheets.get(k)) |s| if (s.h.ui.needs) return error.NeverStill;
    }
    pub fn wait(p: *Play, milliseconds: u64) !void {
        const end = p.now + ms(milliseconds);
        while (p.now < end) {
            p.now = @min(end, p.now + ms(16));
            try p.frame();
        }
    }

    /// The surface at a place of the screen, the uppermost, and where in it that is.
    fn at(p: *Play, x: f32, y: f32) ?*One {
        for ([_]Kind{ .capture, .ask, .menu, .pop, .deck_a, .deck_b, .deck_c, .dock, .bar }) |k| if (p.sheets.get(k)) |s| {
            const m: f32 = if (k == .bar) 0 else look.margin;
            if (view_mod.seen(p.app, k)) |part| {
                const q = in(s, x, y);
                if (part[0].contains(q[0], q[1])) return s;
                continue;
            }
            const r: zui.draw.Rect = .{ .x = @as(f32, @floatFromInt(s.place.at[0])) + m, .y = @as(f32, @floatFromInt(s.place.at[1])) + m, .w = @as(f32, @floatFromInt(s.place.size[0])) - 2 * m, .h = @as(f32, @floatFromInt(s.place.size[1])) - 2 * m };
            if (r.contains(x, y)) return s;
        };
        return null;
    }
    fn in(s: *One, x: f32, y: f32) [2]f32 {
        return .{ x - @as(f32, @floatFromInt(s.place.at[0])), y - @as(f32, @floatFromInt(s.place.at[1])) };
    }

    // The mouse, at places on the screen.
    pub fn move(p: *Play, x: f32, y: f32) !void {
        const s = p.grabbed orelse p.at(x, y);
        for (std.enums.values(Kind)) |k| if (p.sheets.get(k)) |o| if (o != s) {
            _ = o.h.send(.pointer_leave);
        };
        // What the window program says of it.
        if (p.app.desk.dock.width > 0 and p.grabbed == null) {
            const near = y >= p.app.screen[1] - if (p.app.desk.near()) @as(f32, @floatFromInt(p.app.desk.dock.reach)) else 4;
            p.app.desk.dock_is = .{ .covered = p.covered, .near = near };
        }
        const on = if (s) |o| in(o, x, y) else .{ 0, 0 };
        hands.point(p.app, if (s) |o| o.kind else null, on[0], on[1]);
        if (s) |o| {
            const q = in(o, x, y);
            o.h.now = p.now;
            o.h.move(q[0], q[1]);
        }
        try p.frame();
    }
    pub fn press(p: *Play, x: f32, y: f32) !void {
        try p.move(x, y);
        const s = p.at(x, y) orelse {
            // On something that isn't the panel's: the window program says so.
            p.app.close();
            return p.frame();
        };
        if (hands.primary(p.app, s.kind)) return p.frame();
        // It is said of the panel too, when something hangs at it.
        p.grabbed = s;
        const q = in(s, x, y);
        s.h.press(q[0], q[1]);
        try p.frame();
    }
    pub fn release(p: *Play, x: f32, y: f32) !void {
        if (p.grabbed) |s| {
            const q = in(s, x, y);
            s.h.release(q[0], q[1]);
        }
        p.grabbed = null;
        try p.frame();
    }
    pub fn secondary(p: *Play, x: f32, y: f32) !void {
        const s = p.at(x, y) orelse return;
        const q = in(s, x, y);
        hands.secondary(p.app, s.kind, q[0], q[1]);
        try p.frame();
    }
    pub fn wheel(p: *Play, x: f32, y: f32, notches: i32) !void {
        const s = p.at(x, y) orelse return;
        hands.wheel(p.app, s.kind, in(s, x, y)[0], notches * 120, 0);
        try p.frame();
    }

    /// The middle of something that can be pressed, on the screen.
    pub fn where(p: *Play, k: Kind, name: []const u8) ![2]f32 {
        const s = p.sheets.get(k) orelse return error.NotOpen;
        const c = (s.h.handle(name) catch |e| {
            std.debug.print("nothing called \"{s}\"\n", .{name});
            return e;
        }).center();
        return .{ c[0] + @as(f32, @floatFromInt(s.place.at[0])), c[1] + @as(f32, @floatFromInt(s.place.at[1])) };
    }
    pub fn whereN(p: *Play, k: Kind, name: []const u8, n: u64) ![2]f32 {
        var b: [64]u8 = undefined;
        return p.where(k, try std.fmt.bufPrint(&b, "{s}{x}", .{ name, n }));
    }
    pub fn onBar(p: *Play, id: []const u8) ![2]f32 {
        return p.whereN(p.home(), "app", kit.hash(id));
    }
    /// Where the apps are.
    fn home(p: *Play) Kind {
        return if (p.app.docked()) .dock else .bar;
    }
    pub fn ring(p: *Play) ![2]f32 {
        return p.where(p.home(), "start");
    }
    pub fn inList(p: *Play, from: app_mod.Held.From, id: []const u8) ![2]f32 {
        return p.whereN(.pop, "it", kit.hash(id) +% @backingInt(from));
    }
    pub fn click(p: *Play, c: [2]f32) !void {
        try p.press(c[0], c[1]);
        try p.release(c[0], c[1]);
    }
    pub fn key(p: *Play, k: zui.input.Key) !void {
        _ = hands.key(p.app, &.{ .key = k, .state = .pressed });
        try p.frame();
    }
    pub fn type_(p: *Play, words: []const u8) !void {
        for (words) |c| {
            var k: zui.input.KeyEvent = .{ .key = .a, .state = .pressed };
            k.text_buf[0] = c;
            k.text_len = 1;
            _ = hands.key(p.app, &k);
        }
        try p.frame();
    }
    /// From one place to another, and held there.
    pub fn carry(p: *Play, from: [2]f32, to: [2]f32) !void {
        try p.press(from[0], from[1]);
        for (1..9) |i| {
            const f = @as(f32, @floatFromInt(i)) / 8;
            p.now += ms(16);
            try p.move(from[0] + (to[0] - from[0]) * f, from[1] + (to[1] - from[1]) * f);
        }
    }
};

// ── messages ─────────────────────────────────────────────────────────────────────────────────

pub const Said = struct {
    app: []const u8 = "slack",
    title: []const u8,
    body: []const u8 = "",
    minutes: i64 = 0,
    reply: bool = true,
    actions: []const []const u8 = &.{},
    urgency: @import("notify.zig").Urgency = .normal,
    icon: []const u8 = "",
    face: bool = false,
    default: bool = false,
    sender: []const u8 = "",
    expire: i32 = -1,
    transient: bool = false,
    id: u32 = 0,
};
/// A message comes, as if the bus had brought it. Gives back its number.
pub fn say(p: *Play, s: Said) !u32 {
    const app = p.app;
    const n = try Note.make(p.gpa);
    const a = n.arena.allocator();
    const it = app.apps.find(s.app);
    n.* = .{
        .arena = n.arena,
        .id = if (s.id != 0) s.id else app.notes.newId(),
        .app = "",
        .title = .{},
        .at = app.wall - s.minutes * 60,
        .urgency = s.urgency,
        .foreign = it == null,
        .expire = s.expire,
        .transient = s.transient,
    };
    n.app = try a.dupe(u8, s.app);
    n.said = n.app;
    n.name = if (it) |q| q.name else n.app;
    n.icon = if (it) |q| q.icon else try a.dupe(u8, s.icon);
    n.title = try words_mod.bold(a, try words_mod.plain(a, s.title, 300));
    n.body = try words_mod.read(a, s.body, 2000);
    n.sender = try a.dupe(u8, s.sender);
    if (s.reply) n.reply = .{};
    if (s.default) n.default = .{ .key = "default" };
    const list = try a.alloc(@import("notify.zig").Action, s.actions.len);
    for (list, s.actions) |*o, w| o.* = .{ .key = w, .label = w };
    n.actions = list;
    if (s.face) {
        const px = app.pixels(36);
        const pixels = try a.alloc(u32, px * px);
        for (pixels, 0..) |*q, i| q.* = 0xff000000 | @as(u32, @intCast(i % px * 255 / px)) << 16 | @as(u32, @intCast(i / px * 255 / px));
        n.picture = .{ .pixels = pixels, .width = px, .height = px, .id = @import("pictures").named.newId() };
    }
    const id = n.id;
    app.notes.take(app, n);
    try p.frame();
    return id;
}
fn shotBar(p: *Play) !void {
    p.app.shots.told(p.app, .{ .way = .area });
    try p.wait(300);
}
fn shotReady(p: *Play) !void {
    try shotBar(p);
    p.app.shots.told(p.app, .{ .way = .area, .ready = true, .pointer = true });
    try p.wait(300);
}
fn shotWindow(p: *Play) !void {
    try shotBar(p);
    p.app.shots.told(p.app, .{ .way = .window, .ready = true });
    try p.wait(300);
    const c = try p.where(.capture, "close");
    try p.move(c[0], c[1]);
}
fn shotTaken(p: *Play) !void {
    const dir = try zui.os.private_file.testing_dir.make("shot-scene");
    defer zui.os.private_file.testing_dir.removeTree(dir.slice()) catch {};
    const s = &p.app.shots;
    s.folder = try .join(&.{ dir.slice(), "Pictures", "Screenshots" });
    if (s.done.fd < 0) try s.start();
    s.take(p.app, try shot_mod.sent(1280, 720, false));
    try shot_mod.settle(p.app);
    try p.wait(400);
}
fn message(p: *Play) !void {
    _ = try say(p, .{ .title = "Maya in #design", .body = "The new icons are in the folder. Can you have a look before four?" });
    try p.wait(400);
}
fn messages(p: *Play) !void {
    try message(p);
    _ = try say(p, .{ .title = "Sam", .body = "Build is green again." });
    try p.wait(100);
    _ = try say(p, .{ .title = "#general", .body = "Lunch at one, the usual place." });
    try p.wait(100);
    _ = try say(p, .{ .app = "org.telegram.desktop", .title = "Aunt Rosa", .body = "Are you coming on Friday? I need to know how much to cook." });
    try p.wait(400);
}
/// Where a message is, wherever it shows.
fn cardOf(p: *Play, id: u32) ![2]f32 {
    const i = p.app.notes.deckOf(id) orelse return error.NotShown;
    return p.whereN(([_]Kind{ .deck_a, .deck_b, .deck_c })[i], "card", id);
}
fn messagesOpen(p: *Play) !void {
    try messages(p);
    const c = try cardOf(p, 3);
    try p.move(c[0], c[1] - 20);
    try p.wait(400);
}
fn messagesBeside(p: *Play) !void {
    try p.click(try p.where(.bar, "clock"));
    try p.wait(200);
    try messages(p);
}
fn messageRich(p: *Play) !void {
    _ = try say(p, .{ .app = "tape", .title = "Saved", .body = "A film with a <b>long name</b> is in <i>Videos</i>.\nSee <a href=\"https://ziglang.org/download/\">where it is from</a> &amp; <u>more</u>.", .reply = false, .actions = &.{ "Open", "Show in folder" }, .face = true, .urgency = .critical });
    _ = try say(p, .{ .app = "some script", .title = "A title that is so long that it needs a second line, and more than even that one has room for in the end", .body = "One\nTwo\nThree\nFour\nFive\nSix lines, and then even more of them", .reply = false });
    _ = try say(p, .{ .app = "org.kde.kdeconnect.app", .title = "Phone", .reply = false });
    try p.wait(400);
}
fn messageAnswer(p: *Play) !void {
    try message(p);
    const c = try p.where(.deck_a, "field");
    try p.click(c);
    try p.type_("On my way");
}
fn older(p: *Play) !void {
    const list = [_]Said{
        .{ .title = "Maya in #design", .body = "Thanks, looks great!", .minutes = 28 * 60 },
        .{ .app = "org.telegram.desktop", .title = "Aunt Rosa", .body = "Call me when you have time.", .minutes = 26 * 60 },
        .{ .app = "com.discordapp.Discord", .title = "Kei in #zig", .body = "Has anyone tried the new build?", .minutes = 5 * 60 },
        .{ .title = "#general", .body = "The door code changes tomorrow.", .minutes = 3 * 60 },
        .{ .title = "Sam", .body = "Can you review my change today?", .minutes = 90 },
        .{ .app = "org.telegram.desktop", .title = "Ben", .body = "Got the tickets.", .minutes = 25 },
        .{ .title = "Maya in #design", .body = "Morning! I moved the clock two pixels.", .minutes = 4 },
    };
    for (list) |s| _ = try say(p, s);
    p.app.notes.leaveAll(p.app);
}
fn bell(p: *Play) !void {
    try older(p);
    _ = try say(p, .{ .title = "Maya in #design", .body = "The new icons are in the folder. Can you have a look before four?" });
    try p.click(try p.where(.bar, "bell"));
    try p.wait(400);
}
fn bellOpen(p: *Play) !void {
    try bell(p);
    try p.click(try p.whereN(.pop, "fold", kit.hash("slack")));
    try p.wait(400);
    const c = try p.whereN(.pop, "message", 5);
    try p.move(c[0], c[1]);
}
fn bellFull(p: *Play) !void {
    for (0..100) |i| {
        var b: [40]u8 = undefined;
        _ = try say(p, .{ .app = installed[i % 9].id, .title = try std.fmt.bufPrint(&b, "Message {d}", .{i}), .body = "Words that go on for more than one line, as they do so often in messages like this one.", .minutes = @intCast(100 - i) });
    }
    try p.click(try p.where(.bar, "bell"));
    try p.wheel(1000, 400, 3);
    try p.wait(400);
}
fn bellNone(p: *Play) !void {
    try p.click(try p.where(.bar, "bell"));
    try p.wait(200);
}

// ── apps in the background ───────────────────────────────────────────────────────────────────

/// The part tells them all anew: one more, or all but one.
fn told(p: *Play, more: ?tray_part.Item, less: u32) !void {
    const s = &p.app.tray;
    for (s.items.items) |i| if (i.is.number != less) try s.hear(p.app, &.{ .item = i.is });
    if (more) |m| try s.hear(p.app, &.{ .item = m });
    try s.hear(p.app, &.{ .done = {} });
}
fn item(p: *Play, id: []const u8, picture: []const u8, status: tray_mod.Status, only_menu: bool) !void {
    var number: u32 = 1;
    while (p.app.tray.find(number) != null) number += 1;
    try told(p, .{ .number = number, .app = id, .known = p.app.apps.find(id) != null, .title = id, .icon = picture, .status = status, .menu = true, .only_menu = only_menu }, 0);
}
fn background(p: *Play) !void {
    var next = p.app.choices().*;
    next.tray = .{ .keep = &.{"slack"} };
    p.app.store.set(next);
    try item(p, "slack", "slack", .active, false);
    try item(p, "com.discordapp.Discord", "com.discordapp.Discord", .active, false);
    try item(p, "org.kde.kdeconnect.app", "kdeconnect", .attention, true);
    try item(p, "a program nobody knows", "", .passive, false);
    try p.frame();
}
fn moreSeen(p: *Play) !void {
    try background(p);
    _ = try say(p, .{ .title = "Sam", .body = "Build is green again." });
    try p.click(try p.where(.bar, "more"));
    const c = try p.whereN(.pop, "background", 3);
    try p.move(c[0], c[1]);
    try p.wait(200);
}
/// Its menu comes.
fn rowsOf(p: *Play, number: u32) !void {
    for ([_]tray_mod.Row{
        .{ .id = 1, .parent = 0, .words = "Show Slack" },
        .{ .id = 2, .parent = 0, .words = "Pause notifications", .sub = true },
        .{ .id = 21, .parent = 2, .words = "For 30 minutes" },
        .{ .id = 22, .parent = 2, .words = "Until tomorrow", .mark = .on },
        .{ .id = 23, .parent = 2, .words = "Other", .off = true },
        .{ .id = 4, .parent = 0, .words = "Start with the PC", .mark = .on, .line = true },
        .{ .id = 5, .parent = 0, .words = "Updates", .off = true },
        .{ .id = 7, .parent = 0, .words = "Quit", .line = true },
    }) |r| try p.app.tray.hear(p.app, &.{ .row = r });
    try p.app.tray.hear(p.app, &.{ .menu = .{ .item = number } });
}
fn trayMenu(p: *Play) !void {
    try background(p);
    const c = try p.whereN(.bar, "kept", 1);
    try p.secondary(c[0], c[1]);
    try rowsOf(p, 1);
    try p.frame();
    const d = try p.whereN(.menu, "item", 0);
    try p.move(d[0], d[1]);
    try p.wait(200);
}
fn trayUnder(p: *Play) !void {
    try trayMenu(p);
    try p.click(try p.whereN(.menu, "item", 1));
    try p.wait(100);
}

fn rest(p: *Play) !void {
    try p.wait(300);
}
fn calendar(p: *Play) !void {
    try p.click(try p.where(.bar, "clock"));
    try p.wait(300);
}
fn memorySeen(p: *Play) !void {
    try p.click(try p.where(.bar, "memory"));
    var more: memory.More = .{ .count = 5, .processor = 23, .processor_heat = 54, .card = 61, .card_heat = 67 };
    for ([_]struct { []const u8, f32 }{ .{ "firefox", 2.4 }, .{ "steam", 1.6 }, .{ "folio", 0.31 }, .{ "some-program", 0.2 }, .{ "tape", 0.12 } }, 0..) |q, i| more.tops[i] = .{ .id = .of(q[0]), .bytes = @intFromFloat(q[1] * (1 << 30)) };
    p.app.memory.more = more;
    p.app.memory.known = true;
    p.app.stir();
    try p.wait(500);
}
fn soundSeen(p: *Play) !void {
    try p.click(try p.where(.bar, "sound"));
    p.app.sound.level = 0.4;
    p.app.stir();
    try p.wait(300);
}
fn soundSmall(p: *Play) !void {
    try soundSeen(p);
    try p.wheel(1000, 200, 2);
    try p.wait(300);
}
fn soundOff(p: *Play) !void {
    p.app.sound.now = .{};
    p.app.stir();
    try p.frame();
    try p.click(try p.where(.bar, "sound"));
}
fn quick(p: *Play) !void {
    const c = try p.where(.bar, "sound");
    try p.wheel(c[0], c[1], -3);
    try p.wait(200);
}
fn netSeen(p: *Play) !void {
    try p.click(try p.where(.bar, "net"));
    p.app.internet.heard("ipv4.dns:\n\n=\nenabled:enabled\n\n=\n :90:WPA2:Maple\n :70:WPA2:Maple Guest\n :41::Harbour Caf\u{e9}\n :12:WPA2:Studio 5\n");
    p.app.stir();
    try p.wait(300);
}
fn netOff(p: *Play) !void {
    p.app.internet.net.link = .{};
    try netSeen(p);
}
fn netAsk(p: *Play) !void {
    try netSeen(p);
    try p.click(try p.whereN(.pop, "spot", kit.hash("Maple")));
    p.app.joined("Maple", .{ .fault = .password });
    p.app.stir();
    try p.wait(100);
    try p.type_("abc");
}
fn launcher(p: *Play) !void {
    try p.click(try p.ring());
    try p.wait(300);
}
/// All apps, not only the favourites.
fn everyApp(p: *Play) !void {
    try launcher(p);
    try p.click(try p.where(.pop, "every"));
    try p.wait(400);
}
fn found(p: *Play) !void {
    try launcher(p);
    try p.type_("o");
}
fn deedsFound(p: *Play) !void {
    try launcher(p);
    try p.type_("di");
}
/// Something that was asked for didn't happen.
fn didNot(p: *Play) !void {
    p.app.tell(.info, "Couldn’t open Kate", @import("starts.zig").missing);
    p.app.tell(.moon, "Couldn’t go to sleep", "Another program is still working.");
    try p.wait(600);
}
fn wifiFailed(p: *Play) !void {
    try netSeen(p);
    p.app.internet.joined = .{ .name = .of("Maple"), .wrong = .{ .why = "It didn’t answer in time." } };
    p.app.stir();
    try p.wait(100);
}
fn nothing(p: *Play) !void {
    try launcher(p);
    try p.type_("qwertz");
}
fn power(p: *Play) !void {
    try launcher(p);
    try p.click(try p.where(.pop, "power"));
    const c = try p.whereN(.pop, "way", 1);
    try p.move(c[0], c[1]);
}
fn menu(p: *Play) !void {
    try everyApp(p);
    const c = try p.inList(.all, "org.kde.kate");
    try p.secondary(c[0], c[1]);
    const d = try p.whereN(.menu, "item", 2);
    try p.move(d[0], d[1]);
}
fn down(p: *Play) !void {
    try launcher(p);
    for (0..4) |_| try p.key(.down);
    try p.key(.right);
    try p.wait(400);
}
fn drag(p: *Play) !void {
    try everyApp(p);
    const from = try p.inList(.all, "gimp");
    try p.carry(from, .{ from[0] + 20, from[1] + 20 });
    try p.wait(300);
    const to = try p.inList(.favourites, "tally");
    try p.move(to[0], to[1]);
    try p.wait(400);
}
fn ask(p: *Play) !void {
    try menu(p);
    try p.click(try p.whereN(.menu, "item", 1));
    try p.type_("secret");
}
fn wrong(p: *Play) !void {
    try ask(p);
    try p.key(.enter);
    p.app.ask.?.refused(p.now);
    p.app.stir();
    try p.wait(600);
}
fn askFailed(p: *Play, h: fault.Heard) !void {
    p.app.ask.?.failed(h, p.now);
    p.app.stir();
    try p.wait(700);
}
fn askBroken(p: *Play) !void {
    try ask(p);
    try askFailed(p, .{});
}
fn askLocked(p: *Play) !void {
    try root(p);
    try askFailed(p, .{ .fault = .locked, .why = "Try again in 9 minutes." });
}
fn netSilent(p: *Play) !void {
    p.app.joined("Maple", .{ .fault = .password });
    try p.wait(400);
    try p.type_("abc");
    try askFailed(p, .{ .why = "It didn’t answer in time." });
}
/// A program wants something of polkit.
fn wants(p: *Play, app: []const u8, action: []const u8, words: []const u8, line: []const u8, whose: []const u8) !void {
    const a = try p.app.gpa.create(app_mod.Ask);
    a.* = .{ .what = .root, .app = .of(app), .action = .of(action), .words = .of(words), .line = .of(line), .whose = .of(whose) };
    p.app.ask = a;
    p.app.stir();
    try p.wait(400);
}
fn root(p: *Play) !void {
    try wants(p, "ryo-settings", "org.freedesktop.timedate1.set-timezone", "Authentication is required to set the system timezone.", "", "");
    try p.type_("secret");
}
fn rootApp(p: *Play) !void {
    try wants(p, "com.mitchellh.ghostty", "org.freedesktop.policykit.exec", "Authentication is needed to run `/usr/bin/id' as the super user", "/usr/bin/id", "");
}
fn rootWrong(p: *Play) !void {
    try root(p);
    p.app.ask.?.refused(p.now);
    p.app.stir();
    try p.wait(700);
}
fn rootNone(p: *Play) !void {
    try wants(p, "", "org.freedesktop.policykit.exec", "Authentication is needed to run `/usr/bin/btrfs' as the super user", "/usr/bin/btrfs subvolume snapshot / /.snapshots/today", "root");
}
/// Nothing in our list, and too long for a title.
fn rootLong(p: *Play) !void {
    try wants(p, "com.mitchellh.ghostty", "com.example.rules", "Authentication is required to change what every program on this computer may do from now on.", "", "");
}
fn tooMany(p: *Play) !void {
    try ask(p);
    for (0..5) |_| p.app.ask.?.refused(p.now);
    p.app.stir();
    try p.wait(3300);
}
fn askOff(p: *Play) !void {
    try launcher(p);
    try p.click(try p.where(.pop, "power"));
    try p.click(try p.whereN(.pop, "way", 2));
    try p.wait(200);
}
fn askKeys(p: *Play) !void {
    try askOff(p);
    try p.key(.tab);
    try p.wait(100);
}
fn askNone(p: *Play) !void {
    while (p.app.desk.windows.items.len > 0) p.app.desk.drop(p.app.desk.windows.items[0].number);
    try askOff(p);
}
fn askBusy(p: *Play) !void {
    try askOff(p);
    p.app.end.busy = .of("pacman is still working: Installing updates");
    p.app.stir();
    try p.wait(200);
}
fn ends(p: *Play) !void {
    try askOff(p);
    try p.click(try p.where(.ask, "go"));
    p.app.desk.drop(1);
    p.app.stir();
    try p.wait(1700);
}
fn endFailed(p: *Play) !void {
    try ends(p);
    p.app.end.failed = .of("It needs root.");
    p.app.stir();
    try p.wait(200);
}
fn panelMenu(p: *Play) !void {
    const c = try p.onBar("folio");
    try p.secondary(c[0], c[1]);
}
fn dockGrown(p: *Play) !void {
    _ = try say(p, .{ .title = "Maya in #design", .body = "Hello" });
    try p.wait(400);
    const c = try p.onBar("tape");
    try p.move(c[0] + 7, c[1]);
    try p.wait(300);
}
fn dockMenu(p: *Play) !void {
    try dockGrown(p);
    const c = try p.ring();
    try p.secondary(c[0], c[1]);
    try p.wait(300);
}
fn crowded(p: *Play) !void {
    for (0..14) |i| {
        var b: [16]u8 = undefined;
        try p.app.desk.take(@intCast(100 + i), 0, .{}, try std.fmt.bufPrint(&b, "Program {d}", .{i}), "x");
    }
    p.app.stir();
    try p.wait(400);
}

// ── what was copied ──────────────────────────────────────────────────────────────────────────

/// The oldest first. "shot": a picture.
fn copied(p: *Play, list: []const struct { []const u8, i64 }) !void {
    const app = p.app;
    app.clip.ready = true;
    const now = app.wall;
    defer app.wall = now;
    for (list) |q| {
        app.wall = now - q[1] * 60;
        if (!std.mem.eql(u8, q[0], "shot")) {
            try clip_tests.copy(app, q[0]);
            continue;
        }
        try shot(p, 640, 360, @intCast(q[1]));
    }
}
/// A picture of a screen, one like no other. Its preview is there at once.
fn shot(p: *Play, w: u32, h: u32, other: u32) !void {
    const app = p.app;
    const rgba = try p.gpa.alloc(u8, w * h * 4);
    defer p.gpa.free(rgba);
    for (0..h) |y| for (0..w) |x| {
        const in = x > w / 12 and x < w * 9 / 20 and y > h / 4 and y < h * 3 / 4;
        const v: u8 = @intCast(30 + (x * 40 + y * 60) / (w + h) + if (in) @as(usize, 28) else 0);
        rgba[(y * w + x) * 4 ..][0..4].* = .{ v +% @as(u8, @truncate(other)), v, v + 30, 255 };
    };
    const bytes = try zui.draw.png.encode(p.gpa, w, h, rgba);
    defer p.gpa.free(bytes);
    const seen = clip_picture.read(p.gpa, .png, bytes).?;
    defer p.gpa.free(seen.preview.?);
    app.clip.heard(app, .there);
    app.clip.made(app, app.clip.turn, try clip_tests.thing(p.gpa, .picture, bytes, .{ .kind = .preview, .bytes = seen.preview.? }));
    for (app.clip.items.items) |i| if (i.facts.what == .picture and i.preview.state == .none) {
        const size = [2]u32{ app.pixels(clip_picture.wide), app.pixels(clip_picture.high) };
        i.preview = .{ .state = .there, .w = size[0], .h = size[1], .pixels = clip_picture.drawn(p.gpa, seen.preview.?, size[0], size[1]).?, .id = @import("pictures").named.newId() };
    };
}
fn clip(p: *Play) !void {
    // As in the design.
    try copied(p, &.{
        .{ "See you on Friday then", 600 },
        .{ "git switch main", 420 },
        .{ "https://archlinux.org/packages/", 300 },
        .{ "12 eggs, flour, butter, two lemons", 240 },
        .{ "~/Pictures/Screenshots", 180 },
        .{ "Thanks, that works for me!", 150 },
        .{ "Ryzen 5, 16 GB, RTX 3060", 130 },
        .{ "#8697ff", 118 },
        .{ "shot", 96 },
        .{ "sudo pacman -Syu", 70 },
        .{ "#ff8045", 55 },
        .{ "The panel is 40 pixels high. Every app shows its own icon, and the apps grow from the middle to both sides.", 41 },
        .{ "+49 30 1234567", 26 },
        .{ "const now = std.time.nanoTimestamp();", 12 },
        .{ "https://ziglang.org/download/", 7 },
        .{ "shot", 3 },
        .{ "Meet at the north gate at 18:15", 1 },
    });
    try p.click(try p.where(.bar, "clip"));
    try p.wait(300);
}
fn clipKeys(p: *Play) !void {
    try clip(p);
    for (0..3) |_| try p.key(.down);
}
fn clipMouse(p: *Play) !void {
    try clip(p);
    const c = try p.whereN(.pop, "remove", p.app.clip.items.items[1].number);
    try p.move(c[0], c[1]);
}
fn clipEnd(p: *Play) !void {
    try clip(p);
    for (0..4) |_| try p.key(.page_down);
    try p.wait(300);
}
fn clipFound(p: *Play) !void {
    try clip(p);
    try p.type_("http");
}
fn clipNothing(p: *Play) !void {
    try clip(p);
    try p.type_("nowhere");
}
fn clipNone(p: *Play) !void {
    p.app.clip.ready = true;
    try p.click(try p.where(.bar, "clip"));
    try p.wait(300);
}
/// What the design doesn't show: files, long words, letters of all kinds, pictures of all shapes.
fn clipKinds(p: *Play) !void {
    try copied(p, &.{
        .{ "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef", 9000 },
        .{ "日本語のとても長い文章がここにありますから、二行で終わらなければなりません。それ以上は見えません。まだ続きます。", 400 },
        .{ "Привет, ΑΒΓ, naïve 😀", 200 },
        .{ "#FFFFFF", 60 },
        .{ "#000000", 59 },
    });
    try shot(p, 300, 700, 1);
    try shot(p, 40, 40, 2);
    try shot(p, 640, 400, 3);
    const app = p.app;
    app.clip.heard(app, .there);
    app.clip.made(app, app.clip.turn, try clip_tests.thing(p.gpa, .files, "file:///home/me/A%20report.pdf\r\nfile:///home/me/Photos/IMG_2041.jpg\r\nfile:///home/me/Photos/IMG_2042.jpg", null));
    // One too large for a preview.
    app.clip.heard(app, .there);
    app.clip.made(app, app.clip.turn, try clip_tests.thing(p.gpa, .picture, "\x89PNG and more", null));
    app.clip.items.items[0].facts.px = .{ 20000, 9000 };
    try p.click(try p.where(.bar, "clip"));
    try p.wait(300);
}

/// In place: the harnesses and `p` point at `app`.
pub fn begin(p: *Play, app: *App, gpa: std.mem.Allocator, scene: Scene, fonts: *const zui.text.Fonts, icons: ?*Icons) !void {
    // Without a home there is no file of settings, and nothing is written.
    const block = [_:null]?[*:0]const u8{};
    app.* = try .init(gpa, .{ .block = &block });
    errdefer app.deinit();
    app.apps.all = &installed;
    app.apps.shown = in_menu;
    app.icons = icons;
    app.screen = scene.screen;
    app.now = .{ .year = 2026, .month = 12, .day = 24, .weekday = 3, .hour = 14, .minute = 32, .second = 7 };
    app.scale = scene.scale.factor();
    // Half past two in the afternoon, wherever this PC is.
    const noon: i64 = clock.number(.{ .year = 2026, .month = 12, .day = 24 }) * 86400 + 12 * 3600;
    const here = clock.local(noon);
    app.wall = noon + (14 - @as(i64, here.hour)) * 3600 + (32 - @as(i64, here.minute)) * 60 + 7;
    app.settings_at = try .from("/usr/bin/ryo-settings");
    app.store.set(scene.choices);
    app.dress();
    const m = &app.memory;
    for (0..memory.steps) |i| {
        var b: [200]u8 = undefined;
        const x: f64 = @floatFromInt(i);
        const can: u64 = @intFromFloat((9.0 + 1.2 * @sin(x * 0.21) + 0.5 * @sin(x * 0.9)) * (1 << 20));
        m.second(try std.fmt.bufPrint(&b, "MemTotal: {d} kB\nMemFree: {d} kB\nMemAvailable: {d} kB\n", .{ 16 << 20, 2 << 20, can }));
    }
    for ([_]struct { u8, []const u8, u32 }{ .{ 0, "firefox", 1 }, .{ 0, "folio", 0 }, .{ 1, "tape", 0 }, .{ 0, "gimp", 0 }, .{ 3, "steam", 0 } }, 1..) |w, i| try app.desk.take(@intCast(i), w[0], @bitCast(w[2]), w[1], "a title");
    for ([_]@import("sound.zig").One{
        .{ .kind = .out, .key = 1, .name = .of("Headphones"), .volume = 27, .chosen = true },
        .{ .kind = .out, .key = 2, .name = .of("Speakers"), .volume = 60 },
        .{ .kind = .out, .key = 3, .name = .of("Monitor"), .volume = 100 },
        .{ .kind = .in, .key = 4, .name = .of("Headset"), .volume = 64, .chosen = true },
        .{ .kind = .in, .key = 5, .name = .of("Webcam"), .volume = 40, .muted = true },
        .{ .kind = .app, .key = 6, .name = .of("Tape"), .id = .of("tape"), .volume = 100 },
        .{ .kind = .app, .key = 7, .name = .of("A player with a long name"), .id = .of("nobody-knows"), .volume = 40, .muted = true },
    }) |o| app.sound.now.add(o);
    const n = &app.internet.net;
    n.* = .{ .link = .{ .way = .wired, .speed = 2500, .index = 2, .name = .of("enp5s0"), .here = .of("192.168.1.24"), .router = .of("192.168.1.1"), .since = 0 }, .total = .{ 8_400_000_000, 1_200_000_000 }, .rate = .{ 4.2e6, 310e3 } };
    for (&n.history, 0..) |*h, i| {
        const x: f32 = @floatFromInt(i);
        h.* = 11e6 * (0.25 + 0.2 * @sin(x / 4) + 0.12 * @sin(x * 1.9));
    }
    app.time = 193 * 60 * std.time.ns_per_s;
    p.* = .{ .gpa = gpa, .app = app, .fonts = fonts, .scale = scene.scale };
    errdefer p.deinit();
    try p.frame();
}
pub fn finish(p: *Play) void {
    p.deinit();
    p.app.deinit();
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const dir = if (args.len > 1) args[1] else "shots";
    try std.Io.Dir.cwd().createDirPath(init.io, dir);
    // The desktop's own fonts and icons; the tests take zui's, and no icons.
    const env: sys.Environ = .of(init.minimal.environ);
    var fonts: zui.text.Fonts = .{};
    // With `@large` among the names: in another font, with large words.
    const large = for (args) |a| {
        if (std.mem.eql(u8, a, "@large")) break true;
    } else false;
    const text: prefs.Prefs.Text = if (large) .{ .font = "Noto Sans", .size = .large } else .{};
    if (fonts_mod.desktop(&fonts, env, &text)) |_| {} else |_| fonts = fonts_mod.forTests();
    var icons: Icons = try .init(gpa, env);
    defer icons.deinit();
    for (scenes) |wanted| {
        if (args.len > 2 + @as(usize, @intFromBool(large))) for (args[2..]) |a| {
            if (std.mem.eql(u8, a, wanted.name)) break;
        } else continue;
        var scene = wanted;
        scene.choices.text = text;
        var app: App = undefined;
        var p: Play = undefined;
        try begin(&p, &app, gpa, scene, &fonts, &icons);
        defer finish(&p);
        app.pictures.env = env;
        scene.run(&p) catch |e| {
            std.debug.print("scene {s}: {t}\n", .{ scene.name, e });
            return e;
        };
        while (icons.coming > 0 or app.pictures.waits()) {
            sys.sleepNs(std.time.ns_per_ms);
            if (icons.take()) app.stir();
            if (app.pictures.take()) app.stir();
            try p.frame();
        }
        const png = try together(gpa, &p);
        defer gpa.free(png);
        var b: [256]u8 = undefined;
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = try std.fmt.bufPrint(&b, "{s}/{s}.png", .{ dir, scene.name }), .data = png });
    }
}

/// All surfaces over a plain ground, as a PNG.
fn together(gpa: std.mem.Allocator, p: *Play) ![]u8 {
    const whole = p.scale.bufferSize(@intFromFloat(p.app.screen[0]), @intFromFloat(p.app.screen[1]));
    const pixels = try gpa.alloc(u32, @as(usize, whole[0]) * whole[1]);
    defer gpa.free(pixels);
    var c: zui.draw.Canvas = .init(pixels, whole[0], whole[1], .argb8888, p.scale);
    c.box(.{ .x = 0, .y = 0, .w = p.app.screen[0], .h = p.app.screen[1] }, .{ .fill = p.app.pal.paper.mix(p.app.pal.light_blue, 0.12) });
    for ([_]Kind{ .bar, .dock, .deck_a, .deck_b, .deck_c, .pop, .menu, .ask, .held, .quick, .capture }) |k| if (p.sheets.get(k)) |s| {
        c.image(.{ .x = @floatFromInt(s.place.at[0]), .y = @floatFromInt(s.place.at[1]), .w = @floatFromInt(s.place.size[0]), .h = @floatFromInt(s.place.size[1]) }, 0, 2, .{ .pixels = s.h.pixels, .width = @intCast(s.h.width), .height = @intCast(s.h.height), .id = 0 }, 1);
    };
    const rgba = try zui.draw.golden.toRgba(gpa, &c);
    defer gpa.free(rgba);
    return zui.draw.png.encode(gpa, whole[0], whole[1], rgba);
}

const t = std.testing;

/// Each scene by one of several threads: they share nothing but the list.
const Players = struct {
    next: std.atomic.Value(usize) = .init(0),
    bad: std.atomic.Value(bool) = .init(false),

    fn work(all: *Players) void {
        const fonts = fonts_mod.forTests();
        while (!all.bad.load(.monotonic)) {
            const i = all.next.fetchAdd(1, .monotonic);
            if (i >= scenes.len) return;
            play(scenes[i], &fonts) catch |e| {
                std.debug.print("scene {s}: {t}\n", .{ scenes[i].name, e });
                all.bad.store(true, .monotonic);
            };
        }
    }
    fn play(scene: Scene, fonts: *const zui.text.Fonts) !void {
        var app: App = undefined;
        var p: Play = undefined;
        try begin(&p, &app, t.allocator, scene, fonts, null);
        defer finish(&p);
        try scene.run(&p);
        try p.wait(200);
    }
};
test "every scene draws the same in pieces as whole" {
    if (@import("options").skip_scenes) return error.SkipZigTest;
    var all: Players = .{};
    var threads: [4]std.Thread = undefined;
    for (&threads) |*q| q.* = try .spawn(.{ .stack_size = 16 << 20 }, Players.work, .{&all});
    for (threads) |q| q.join();
    try t.expect(!all.bad.load(.monotonic));
}

const Tried = struct {
    fonts: zui.text.Fonts,
    app: App,
    p: Play,
    name: [64]u8 = undefined,
    fn init(q: *Tried, choices: prefs.Prefs) !void {
        q.fonts = fonts_mod.forTests();
        try begin(&q.p, &q.app, t.allocator, .{ .name = "", .choices = choices }, &q.fonts, null);
    }
    fn deinit(q: *Tried) void {
        finish(&q.p);
    }
    fn did(q: *Tried, words: []const u8) !void {
        try t.expectEqualStrings(words, q.app.did.slice());
    }
    fn asked(q: *Tried, what: @TypeOf(q.app.desk.asked.what), value: u32) !void {
        try t.expectEqual(what, q.app.desk.asked.what);
        try t.expectEqual(value, q.app.desk.asked.value);
    }
};

test "the panel: apps, workspaces, the desktop" {
    var q: Tried = undefined;
    try q.init(.{ .panel = .{ .side = .bottom } });
    defer q.deinit();
    const p = &q.p;
    // Not running: it starts. In use: it goes away. Open: it comes to the front.
    try p.click(try p.onBar("buzz"));
    try q.did("start buzz");
    try p.click(try p.onBar("firefox"));
    try q.asked(.minimize, 1);
    try p.click(try p.onBar("folio"));
    try q.asked(.raise, 2);
    // What isn't kept on the panel is there while it is open.
    try p.click(try p.onBar("gimp"));
    try q.asked(.raise, 4);
    q.app.desk.drop(4);
    q.app.stir();
    try p.wait(400);
    try t.expectError(error.NotFound, p.sheets.get(.bar).?.h.handle("no"));
    try t.expect(q.app.bar.middleOf("gimp") == null);
    try p.click(try p.whereN(.bar, "space", 3));
    try q.asked(.go, 3);
    try p.click(try p.where(.bar, "desktop"));
    try q.asked(.show_desktop, 1);
    // The very corner of the screen is part of the first button.
    try p.click(.{ 0, 1079 });
    try q.asked(.go, 0);
    // All apps: the ring is beside the first app, and they open in the middle of the screen.
    const ring = try p.ring();
    try t.expectEqual(40, (try p.onBar("buzz"))[0] - ring[0]);
    try p.click(.{ ring[0], 1079 });
    try t.expectEqual(.launcher, q.app.open);
    const all = q.app.popRect();
    try t.expectEqual(q.app.screen[0] / 2, all.x + all.w / 2);
    try p.click(ring);
    try t.expectEqual(.none, q.app.open);
    // The right button's menu goes with the next click on the panel, which does nothing else. So does a
    // window, when nothing is where the click goes.
    const bare = [2]f32{ 500, 1060 };
    try t.expect(q.app.bar.at(bare[0]) == null);
    const buzz = try p.onBar("buzz");
    const did = q.app.did;
    for ([_][2]f32{ bare, buzz, try p.where(.bar, "memory") }) |at| {
        try p.secondary(at[0], at[1]);
        try t.expect(q.app.menu != null);
        try p.click(at);
        try t.expect(q.app.menu == null and q.app.open == .none);
        try p.click(try p.where(.bar, "memory"));
        try p.click(bare);
        try t.expectEqual(.none, q.app.open);
    }
    try q.did(did.slice());
    // One pop-up at a time, and a click beside it closes it.
    try p.click(try p.where(.bar, "memory"));
    try p.click(try p.where(.bar, "clock"));
    try t.expectEqual(.calendar, q.app.open);
    try p.click(try p.where(.pop, "after"));
    try t.expectEqual(1, q.app.month);
    try p.click(.{ 700, 300 });
    try t.expectEqual(.none, q.app.open);
    // Let go beside it: nothing.
    const c = try p.onBar("tally");
    const before = q.app.did;
    try p.press(c[0], c[1]);
    try p.release(c[0], c[1] - 300);
    try q.did(before.slice());
}

test "with many apps nothing on the panel lies over something else" {
    var q: Tried = undefined;
    try q.init(.{ .panel = .{ .side = .bottom } });
    defer q.deinit();
    q.app.screen = .{ 1024, 700 };
    var most: usize = 0;
    for (0..60) |i| {
        var b: [16]u8 = undefined;
        try q.app.desk.take(@intCast(100 + i), 0, .{}, try std.fmt.bufPrint(&b, "Program {d}", .{i}), "x");
        q.app.stir();
        try q.p.wait(200);
        const h = &q.p.sheets.get(.bar).?.h;
        const bar = &q.app.bar;
        const end = bar.first + @as(f32, @floatFromInt(bar.fit)) * bar.cell;
        for ([_][]const u8{ "start", "memory", "space5" }) |name| if (h.handle(name)) |n| {
            try t.expect(n.rect.right() <= bar.first);
        } else |_| {};
        try t.expect((try h.handle("clock")).rect.x >= end);
        try t.expect(bar.fit >= most);
        most = bar.fit;
        try t.expect(q.app.bar.at(end + 1) == null);
    }
    // About as many as there is room for, 22 wide each.
    const bar = &q.app.bar;
    const room = (try q.p.sheets.get(.bar).?.h.handle("clip")).rect.x - bar.first;
    try t.expect(most < 60 and room - @as(f32, @floatFromInt(most)) * bar.cell < 22 + 12);
}

test "the dock: apps, all apps above it, and its own right click" {
    var q: Tried = undefined;
    try q.init(.{});
    defer q.deinit();
    const p = &q.p;
    const d = &q.app.dock;
    try p.wait(400);
    // Not running: it starts. In use: it goes away. Open: it comes to the front. Down to the very edge.
    const buzz = try p.onBar("buzz");
    try p.click(.{ buzz[0], 1079 });
    try q.did("start buzz");
    try p.click(try p.onBar("firefox"));
    try q.asked(.minimize, 1);
    // Icons have grown by now, and each click still means the one under the mouse, up to its top.
    try p.wait(400);
    try t.expect(d.k.value(p.now) > 0.49);
    for ([_][]const u8{ "folio", "tape", "steam", "folio" }, [_]u32{ 2, 3, 5, 2 }) |id, window| {
        const at = try p.onBar(id);
        try p.move(at[0], 1050);
        try p.wait(200);
        try p.click(.{ at[0], 1080 - d.shape.top() - 15 });
        try q.asked(.raise, window);
        try t.expectEqualStrings(id, q.app.bar.at(at[0]).?);
    }
    // One that isn't kept leaves with its window, and the rest closes up around the middle.
    const wide = d.shape.w;
    q.app.desk.drop(4);
    q.app.stir();
    try p.wait(700);
    try t.expect(q.app.bar.middleOf("gimp") == null);
    try t.expectEqual(wide - d.shape.cell, d.w.value(p.now));
    try t.expectEqual(960, d.shape.x + d.shape.w / 2);
    // All apps, in the middle, above the dock. It lies still meanwhile.
    const ring = try p.ring();
    try p.click(.{ ring[0], 1079 });
    try p.wait(400);
    const all = q.app.popRect();
    try t.expect(q.app.open == .launcher and all.x + all.w / 2 == 960 and all.bottom() < 1080 - d.shape.top());
    try t.expectEqual(0, d.k.value(p.now));
    try p.click(ring);
    try t.expectEqual(.none, q.app.open);
    // The right button on an app, and beside the apps.
    const folio = try p.onBar("folio");
    try p.move(folio[0], folio[1]);
    try p.secondary(folio[0], folio[1]);
    try p.click(try p.whereN(.menu, "item", 1));
    try t.expect(!app_mod.holds(q.app.pins(), "folio"));
    const bare = [2]f32{ d.shape.x + 3, 1040 };
    try p.move(bare[0], bare[1]);
    try p.secondary(bare[0], bare[1]);
    try p.click(try p.whereN(.menu, "item", q.app.menu.?.len - 1));
    try t.expectEqual(.hidden, q.app.choices().panel.dock.show);
}

test "the dock makes way for a window, and the edge of the screen brings it back" {
    const Show = @TypeOf((prefs.Prefs{}).panel.dock.show);
    for ([_]Show{ .adaptive, .hidden, .always }) |show| {
        var q: Tried = undefined;
        try q.init(.{ .panel = .{ .dock = .{ .show = show } } });
        defer q.deinit();
        const p = &q.p;
        const d = &q.app.dock;
        // Only when it always stays does it keep windows that fill the screen off its place.
        try t.expectEqual(show == .always, d.zone(&q.app) > 0);
        p.covered = true;
        try p.move(900, 500);
        try p.wait(900);
        if (show == .always) {
            try t.expect(d.here and d.away.value(p.now) == 0);
            continue;
        }
        try t.expect(!d.seen(&q.app) and p.at(960, 1070) == null);
        // Close to it isn't enough: the very edge is.
        try p.move(960, 1060);
        try p.wait(200);
        try t.expect(!d.here);
        try p.move(960, 1079);
        try p.wait(600);
        try t.expect(d.here and d.away.value(p.now) == 0);
        const buzz = try p.onBar("buzz");
        try p.click(buzz);
        try q.did("start buzz");
        // A short slip off it does nothing; staying away does.
        try p.move(960, 700);
        try p.wait(200);
        try t.expect(d.here);
        try p.move(960, 1050);
        try p.wait(600);
        try t.expect(d.here);
        // Its menu holds it.
        try p.secondary(buzz[0], buzz[1]);
        try p.move(960, 700);
        try p.wait(900);
        try t.expect(q.app.menu != null and d.here);
        try p.key(.escape);
        try p.wait(280);
        try t.expect(!d.here);
        try p.wait(600);
        try t.expect(!d.seen(&q.app) and d.k.value(p.now) == 0);
        // Another size: it shows itself, then leaves.
        var c = q.app.choices().*;
        c.panel.dock.size = 56;
        q.app.store.set(c);
        q.app.stir();
        try p.wait(1000);
        try t.expect(d.here and d.shape.icon == 56);
        try p.wait(1200);
        try t.expect(!d.seen(&q.app));
        // The window goes: the adaptive one comes by itself.
        p.covered = false;
        try p.move(900, 500);
        try p.wait(700);
        try t.expectEqual(show == .adaptive, d.here);
    }
}

test "the dock on a small screen: smaller cells, then what has room" {
    var q: Tried = undefined;
    try q.init(.{});
    defer q.deinit();
    q.app.screen = .{ 1024, 700 };
    const d = &q.app.dock;
    for (0..60) |i| {
        var b: [16]u8 = undefined;
        try q.app.desk.take(@intCast(100 + i), 0, .{}, try std.fmt.bufPrint(&b, "Program {d}", .{i}), "x");
        if (i % 6 != 0) continue;
        q.app.stir();
        try q.p.move(300 + @as(f32, @floatFromInt(i)) * 7, 690);
        try q.p.wait(300);
        const g = d.parts(&q.app)[1];
        try t.expect(g.x >= 0 and g.right() <= 1024 and d.shape.fit * @as(usize, @intFromFloat(d.shape.cell)) < 1024);
        try t.expect(d.shape.icon <= d.shape.cell - 8);
    }
}

fn everyAgain(p: *Play) !void {
    p.app.stir();
    try p.click(try p.where(.pop, "every"));
    try p.wait(400);
}

test "the launcher: finding, keys, and closing one thing at a time" {
    var q: Tried = undefined;
    try q.init(.{});
    defer q.deinit();
    const p = &q.p;
    try launcher(p);
    const l = &q.app.launcher;
    try t.expectEqual(26, l.found.items.len);
    // Names that begin so come first, then words in them that do.
    try p.type_("st");
    try t.expectEqualStrings("steam", q.app.apps.all[l.found.items[0]].id);
    try t.expectEqualStrings("com.obsproject.Studio", q.app.apps.all[l.found.items[1]].id);
    try t.expectEqual(5, l.found.items.len);
    // Then those that begin so by another word ("stone"), and last who has the letters only inside of one.
    try t.expectEqualStrings("folio", q.app.apps.all[l.found.items[2]].id);
    try t.expectEqualStrings("systemsettings", q.app.apps.all[l.found.items[4]].id);
    try p.key(.enter);
    try q.asked(.raise, 5);
    try t.expectEqual(.none, q.app.open);
    // It opens clean again.
    try launcher(p);
    try t.expectEqual(0, l.field.text().len);
    try t.expectEqual(null, l.pick);
    // Eight favourites, a row of six and one of two; below them the line that opens all apps.
    try p.key(.down);
    try t.expectEqual(0, l.pick);
    for ([_]struct { zui.input.Key, usize }{ .{ .right, 1 }, .{ .down, 7 }, .{ .down, 8 }, .{ .down, 8 }, .{ .up, 7 }, .{ .up, 1 }, .{ .right, 2 }, .{ .down, 7 } }) |step| {
        try p.key(step[0]);
        try t.expectEqual(step[1], l.pick);
    }
    try p.key(.enter);
    try q.did("start com.mitchellh.ghostty");
    // All apps, in rows of three; the line leads back. It gets higher at once and stands where it stood.
    try launcher(p);
    const foot = l.card.bottom();
    const calm = l.card.h;
    for (0..3) |_| try p.key(.down);
    try p.key(.enter);
    try p.wait(400);
    try t.expect(l.every and l.card.h > calm + 100 and l.card.bottom() == foot);
    try p.key(.down);
    for ([_]struct { zui.input.Key, usize }{ .{ .down, 3 }, .{ .right, 4 }, .{ .page_down, 19 }, .{ .page_down, 25 }, .{ .page_down, 26 }, .{ .up, 25 }, .{ .up, 22 }, .{ .down, 25 }, .{ .down, 26 } }) |step| {
        try p.key(step[0]);
        try t.expectEqual(step[1], l.pick);
    }
    try p.key(.enter);
    try p.wait(400);
    try t.expect(!l.every and l.card.h == calm);
    // Typing finds in all apps, and nothing jumps; without words it is as before.
    try p.type_("st");
    try p.wait(300);
    try t.expectEqual(calm, l.card.h);
    for (0..2) |_| try p.key(.backspace);
    try t.expect(l.pick == null and !l.every);
    // One below the other they need more room: to the very end, and it is in sight.
    var c = q.app.choices().*;
    c.launcher = .list;
    q.app.store.set(c);
    try everyAgain(p);
    for (0..12) |_| try p.key(.page_down);
    try p.key(.up);
    try t.expectEqual(25, l.pick);
    try p.wait(400);
    try t.expectEqual(l.whole - 4 - l.area.h, l.to);
    const at = try p.inList(.all, "a5");
    try t.expect(l.area.contains(at[0], at[1]));
    try p.wheel(at[0], at[1], -100);
    try t.expectEqual(0, l.to);
    try p.click(try p.where(.pop, "every"));
    try p.wait(400);
    // Escape: the menu, what turns it off, then the launcher.
    const d = try p.inList(.favourites, "buzz");
    try p.secondary(d[0], d[1]);
    try t.expect(q.app.menu != null);
    try p.key(.escape);
    try t.expect(q.app.menu == null and q.app.open == .launcher);
    try p.click(try p.where(.pop, "power"));
    try t.expect(l.power);
    try p.key(.escape);
    try t.expect(!l.power and q.app.open == .launcher);
    try p.key(.escape);
    try t.expectEqual(.none, q.app.open);
    // Sleep and the rest: the keys walk through them, and words close it.
    try launcher(p);
    try p.click(try p.where(.pop, "power"));
    for ([_]struct { zui.input.Key, usize }{ .{ .up, 3 }, .{ .down, 0 }, .{ .down, 1 } }) |step| {
        try p.key(step[0]);
        try t.expectEqual(step[1], l.way);
    }
    try p.type_("a");
    try t.expect(!l.power);
    try p.click(try p.where(.pop, "power"));
    try p.click(try p.whereN(.pop, "way", 0));
    try q.did("end sleep");
    try t.expect(q.app.ask == null);
}

test "the start menu finds what there is to do" {
    var q: Tried = undefined;
    try q.init(.{});
    defer q.deinit();
    const p = &q.p;
    const l = &q.app.launcher;
    // One letter is only for apps.
    try launcher(p);
    try p.type_("r");
    for (0..l.found.items.len) |i| try t.expectEqual(null, l.deedAt(i));
    // It is asked first, as from the corner.
    try p.type_("est");
    try t.expectEqualStrings("Restart", l.deedAt(0).?.name());
    try p.key(.enter);
    try t.expectEqual(.restart, q.app.ask.?.what);
    try t.expectEqual(.none, q.app.open);
    q.app.answer(false);
    try p.frame();
    // With the mouse; a page of the Settings.
    try launcher(p);
    try p.type_("displ");
    try p.click(try p.whereN(.pop, "deed", kit.hash("Displays")));
    try q.did("settings screen");
    try t.expectEqual(.none, q.app.open);
    // Without the Settings there are no pages of it.
    q.app.settings_at = null;
    try launcher(p);
    try p.type_("displ");
    for (0..l.found.items.len) |i| try t.expectEqual(null, l.deedAt(i));
}

test "restart: asked first, every window may answer, and nothing is forced" {
    var q: Tried = undefined;
    try q.init(.{});
    defer q.deinit();
    const p = &q.p;
    const e = &q.app.end;
    const windows = q.app.desk.windows.items.len;
    // No is no, by the mouse and by both keys.
    q.app.power(.restart);
    try p.frame();
    try p.click(try p.where(.ask, "no"));
    try t.expect(q.app.ask == null and e.way == null);
    q.app.power(.off);
    try p.frame();
    try p.key(.escape);
    try t.expect(q.app.ask == null);
    q.app.power(.off);
    try p.frame();
    try p.type_("words mean nothing here");
    try t.expectEqual(0, q.app.ask.?.secret.len);
    try p.key(.tab);
    try p.key(.enter);
    try t.expect(q.app.ask == null and e.way == null);
    // Something must be done first: neither the key nor the mouse says yes.
    q.app.power(.restart);
    e.busy = .of("pacman isn’t done yet: x");
    q.app.stir();
    try p.frame();
    try p.key(.enter);
    try p.click(try p.where(.ask, "go"));
    try t.expect(q.app.ask != null and e.way == null);
    e.busy = .{};
    // Yes: they are asked to close, and it waits for them.
    try p.key(.enter);
    try q.asked(.close, @intCast(windows));
    try t.expect(e.way == .restart and !e.seen);
    try p.frame();
    try t.expect(p.sheets.get(.ask) == null);
    try p.wait(1600);
    try t.expect(e.seen and p.sheets.get(.ask) != null);
    // The one in use is the one that asks; when it is gone, the next comes to the front.
    try t.expectEqual(q.app.desk.active().?.number, e.front);
    q.app.desk.drop(e.front);
    try p.frame();
    try q.asked(.raise, e.front);
    // Kept open: it is all as it was.
    try p.click(try p.where(.ask, "no"));
    try t.expect(e.way == null and p.sheets.get(.ask) == null);
    try p.wait(200000);
    try t.expect(e.way == null);
    // Waited for as long as it takes, and then it goes by itself.
    q.app.power(.restart);
    try p.frame();
    try p.key(.enter);
    try p.wait(200000);
    try t.expect(e.doing != .go);
    while (q.app.desk.windows.items.len > 0) {
        try t.expect(e.doing != .go);
        q.app.desk.drop(q.app.desk.windows.items[0].number);
        try p.frame();
    }
    try q.did("end restart");
    // It can't be: that is said in the middle, with the keys, and either key puts it away.
    for ([_]zui.input.Key{ .enter, .escape }) |k| {
        e.* = .{ .way = .restart, .seen = true, .failed = .of("Access denied") };
        q.app.stir();
        try p.frame();
        const at = @import("question.zig").place(&q.app, p.fonts).?;
        try t.expect(@abs(at.x + at.w / 2 - q.app.screen[0] / 2) < 1 and at.bottom() < q.app.screen[1] * 0.7);
        try p.key(k);
        try t.expect(e.way == null and e.failed.len == 0 and p.sheets.get(.ask) == null);
    }
    // With nothing open there is nothing to wait for.
    e.* = .{};
    q.app.power(.leave);
    try p.frame();
    try p.key(.enter);
    try q.asked(.leave, 0);
}

test "what went wrong is said as it is, and only a wrong password counts" {
    var q: Tried = undefined;
    try q.init(.{});
    defer q.deinit();
    const p = &q.p;
    try ask(p);
    const a = q.app.ask.?;
    var b: [600]u8 = undefined;
    const asks = @import("question.zig");
    for (0..3) |_| for ([_]struct { fault.Heard, []const u8 }{
        .{ .{ .fault = .unchecked }, "Couldn’t check the password" },
        .{ .{ .fault = .denied }, "You can’t use sudo" },
        .{ .{ .fault = .locked, .why = "Try again in 9 minutes." }, "Account locked" },
        .{ .{}, "Couldn’t open Editor with a long name" },
    }) |c| {
        a.failed(c[0], p.now);
        try p.frame();
        const now = asks.now(&q.app, &b).?;
        try t.expectEqualStrings(c[1], now.wrong.?);
        try t.expectEqualStrings(c[0].why, now.then);
        // It still says what it is for.
        try t.expectEqualStrings("Open with sudo", now.yes.?);
        try t.expect(!now.bad and a.tries == 0 and a.until == 0 and a.secret.len == 0);
        try p.type_("x");
        try t.expect(asks.now(&q.app, &b).?.wrong == null);
    };
    q.app.answer(false);
    // A network that doesn't answer: the password stays as it is.
    q.app.joined("Maple", .{ .fault = .password });
    try p.frame();
    try p.type_("may be right");
    q.app.joined("Maple", .{ .why = "It didn’t answer in time." });
    try p.frame();
    const now = asks.now(&q.app, &b).?;
    try t.expectEqualStrings("Couldn’t connect", now.wrong.?);
    try t.expectEqualStrings("It didn’t answer in time.", now.then);
    try t.expect(!now.bad and now.ready and !q.app.ask.?.all and q.app.ask.?.secret.len == 12);
    // The program for it can't even start: "Connecting" doesn't stay for ever.
    const env = q.app.env;
    const nowhere = [_:null]?[*:0]const u8{"PATH=/nowhere"};
    q.app.env = .{ .block = &nowhere };
    q.app.live = true;
    defer {
        q.app.env = env;
        q.app.live = false;
    }
    try p.key(.enter);
    try t.expectEqual(.trying, q.app.ask.?.state);
    q.app.internet.step(&q.app, q.app.time, false);
    try t.expect(q.app.ask.?.state == .wrong and q.app.ask.?.fault == .broken);
}

test "five wrong passwords: it waits, and says how long" {
    var q: Tried = undefined;
    try q.init(.{});
    defer q.deinit();
    const p = &q.p;
    try ask(p);
    const a = q.app.ask.?;
    for (0..4) |_| {
        a.refused(p.now);
        try t.expect(a.state == .wrong and a.until == 0 and a.secret.len == 0);
        try p.type_("x");
        try t.expectEqual(.waits, a.state);
        try p.click(try p.where(.ask, "eye"));
        try t.expect(a.shown);
    }
    a.refused(p.now);
    try t.expect(a.until != 0 and !a.shown);
    try p.frame();
    try t.expectEqual(10, a.left);
    try p.type_("x");
    try p.key(.enter);
    try t.expect(a.secret.len == 0 and a.state == .wrong);
    try p.wait(4100);
    try t.expectEqual(6, a.left);
    try p.wait(6000);
    try t.expect(a.until == 0 and a.state == .waits);
    try p.type_("x");
    try t.expectEqual(1, a.secret.len);
    try p.key(.enter);
    try t.expectEqual(.trying, a.state);
}

test "the right button: favourites, the panel, sudo" {
    var q: Tried = undefined;
    try q.init(.{ .panel = .{ .side = .bottom } });
    defer q.deinit();
    const p = &q.p;
    try everyApp(p);
    const c = try p.inList(.all, "org.kde.ark");
    try p.secondary(c[0], c[1]);
    try p.click(try p.whereN(.menu, "item", 3));
    try t.expect(app_mod.holds(q.app.pins(), "org.kde.ark"));
    // It isn't a favourite because of that.
    try t.expect(!app_mod.holds(q.app.favourites(), "org.kde.ark"));
    try p.wait(200);
    _ = try p.onBar("org.kde.ark");
    try p.secondary(c[0], c[1]);
    try p.click(try p.whereN(.menu, "item", 2));
    try t.expect(app_mod.holds(q.app.favourites(), "org.kde.ark"));
    try t.expectEqual(.launcher, q.app.open);
    // A Flatpak can't have more rights: nothing happens.
    try p.wait(300);
    q.app.launcher.scrollTo(0);
    try p.type_("flat");
    const f = try p.inList(.all, "flat");
    try p.secondary(f[0], f[1]);
    try p.click(try p.whereN(.menu, "item", 1));
    try t.expect(q.app.ask == null and q.app.menu != null);
    try p.key(.escape);
    try p.key(.escape);
    // The question: without a password there is nothing to try.
    try everyApp(p);
    const g = try p.inList(.all, "gimp");
    try p.secondary(g[0], g[1]);
    try p.click(try p.whereN(.menu, "item", 1));
    try t.expect(q.app.ask != null and q.app.open == .none);
    try p.key(.enter);
    try t.expectEqual(.waits, q.app.ask.?.state);
    try p.type_("abc");
    try p.key(.backspace);
    try t.expectEqual(2, q.app.ask.?.secret.len);
    try p.click(try p.where(.ask, "go"));
    try t.expectEqual(.trying, q.app.ask.?.state);
    // Nothing more goes in meanwhile, but it can be closed.
    try p.type_("x");
    try t.expectEqual(2, q.app.ask.?.secret.len);
    try p.click(try p.where(.ask, "no"));
    try t.expect(q.app.ask == null);
    // On the panel.
    const h = try p.onBar("folio");
    try p.secondary(h[0], h[1]);
    try p.click(try p.whereN(.menu, "item", 1));
    try t.expect(!app_mod.holds(q.app.pins(), "folio"));
    try p.wait(300);
    const i = try p.onBar("folio");
    try p.secondary(i[0], i[1]);
    try p.click(try p.whereN(.menu, "item", 2));
    try q.asked(.close, 2);
    // A program nobody knows can only be closed; beside the apps there is the monitor.
    try q.app.desk.take(50, 0, .{}, "Strange", "x");
    q.app.stir();
    try p.wait(200);
    const s = try p.onBar("Strange");
    try p.secondary(s[0], s[1]);
    try t.expectEqual(1, q.app.menu.?.len);
    try p.secondary(1500, 1060);
    try p.click(try p.whereN(.menu, "item", 0));
    try q.did("start watchtower");
}

test "an app in the hand" {
    for ([_]prefs.Side{ .dock, .bottom }) |side| try inTheHand(side);
}
fn inTheHand(side: prefs.Side) !void {
    var q: Tried = undefined;
    try q.init(.{ .panel = .{ .side = side } });
    defer q.deinit();
    const p = &q.p;
    // Along the panel.
    try p.carry(try p.onBar("buzz"), try p.onBar("tally"));
    try t.expect(q.app.held != null);
    try t.expectEqualStrings("buzz", q.app.pins()[2]);
    // Nothing is kept until it is let go.
    try t.expectEqualStrings("buzz", q.app.choices().pins[0]);
    const at = try p.onBar("tape");
    try p.move(at[0], at[1]);
    try p.release(at[0], at[1]);
    try t.expect(q.app.held == null);
    try t.expectEqualStrings("buzz", q.app.choices().pins[4]);
    // What was a favourite because it was on the panel stays one.
    try t.expectEqual((prefs.Prefs{}).pins.len, q.app.favourites().len);
    // Taken back with Escape, or let go over nothing: as it was.
    try p.carry(try p.onBar("buzz"), try p.onBar("folio"));
    try p.key(.escape);
    try p.release(at[0], at[1]);
    try t.expectEqualStrings("buzz", q.app.choices().pins[4]);
    try p.wait(300);
    try p.carry(try p.onBar("buzz"), .{ 400, 300 });
    try p.release(400, 300);
    try t.expectEqualStrings("buzz", q.app.choices().pins[4]);
    // Out of all apps into the favourites, which come while something is in the hand.
    try everyApp(p);
    const n = q.app.favourites().len;
    try t.expectEqual(0, q.app.launcher.shelf.h);
    const from = try p.inList(.all, "gimp");
    try p.carry(from, .{ from[0] + 40, from[1] });
    // Something else changes the settings meanwhile: what is in the hand stays.
    var c = q.app.choices().*;
    c.panel.seconds = false;
    q.app.store.set(c);
    q.app.stir();
    try p.wait(300);
    const second = try p.inList(.favourites, q.app.favourites()[1]);
    try p.move(second[0], second[1]);
    try p.release(second[0], second[1]);
    try t.expectEqual(n + 1, q.app.favourites().len);
    try t.expectEqualStrings("gimp", q.app.favourites()[1]);
    try p.wait(400);
    try t.expectEqual(0, q.app.launcher.shelf.h);
    // Onto the panel: the launcher stays open.
    try everyAgain(p);
    try p.carry(try p.inList(.favourites, "gimp"), try p.onBar("folio"));
    const over = try p.onBar("gimp");
    try p.release(over[0], over[1]);
    try t.expect(app_mod.holds(q.app.choices().pins, "gimp"));
    try t.expect(app_mod.holds(q.app.favourites(), "gimp"));
    try t.expectEqual(.launcher, q.app.open);
    // Out of the favourites, let go beside them.
    try p.wait(300);
    try p.carry(try p.inList(.favourites, "gimp"), .{ q.app.launcher.area.x + 60, q.app.launcher.area.bottom() - 20 });
    try p.release(q.app.launcher.area.x + 60, q.app.launcher.area.bottom() - 20);
    try t.expect(!app_mod.holds(q.app.favourites(), "gimp"));
    // Its window closes while it is in the hand: it still can be let go.
    const g = try p.onBar("gimp");
    try p.carry(g, .{ 500, 400 });
    q.app.desk.drop(4);
    q.app.stir();
    try p.wait(400);
    try p.release(500, 400);
    try t.expect(q.app.held == null);
    // A small move is a click.
    try everyApp(p);
    const k = try p.inList(.all, "org.kde.ark");
    try p.press(k[0], k[1]);
    try p.move(k[0] + 3, k[1] + 3);
    try p.release(k[0] + 3, k[1] + 3);
    try q.did("start org.kde.ark");
}

test "a picture of the screen: the bar asks the window program, and nothing in it moves" {
    var q: Tried = undefined;
    try q.init(.{});
    defer q.deinit();
    const p = &q.p;
    const s = &q.app.shots;
    // What was open is in the picture, and gone afterwards.
    try launcher(p);
    s.told(p.app, .{ .way = .area });
    try p.wait(300);
    try t.expect(q.app.open == .none and p.sheets.get(.capture) != null);
    const close = try p.where(.capture, "close");
    // Over the panel, not on it.
    const bar = @import("shot_view.zig").rectOf(p.app);
    try t.expectEqual(p.app.screen[1] - p.app.dock.shape.top() - 16, bar.y + bar.h);
    const ways = try p.where(.capture, "way");
    try t.expectError(error.NotFound, p.sheets.get(.capture).?.h.handle("take"));
    try p.click(.{ ways[0] + 70, ways[1] });
    try q.asked(.capture, 3);
    s.told(p.app, .{ .way = .screen, .ready = true });
    try p.wait(300);
    try t.expectError(error.NotFound, p.sheets.get(.capture).?.h.handle("take"));
    try p.click(ways);
    try q.asked(.capture, 2);
    try p.click(try p.where(.capture, "pointer"));
    try q.asked(.pointer, 1);
    s.told(p.app, .{ .way = .area, .ready = true, .pointer = true });
    try p.wait(300);
    // The words do the same as the switch.
    try p.click(try p.where(.capture, "words"));
    try q.asked(.pointer, 0);
    try p.click(try p.where(.capture, "take"));
    try q.asked(.take, 0);
    try t.expectEqual(close, try p.where(.capture, "close"));
    try t.expectEqual(ways, try p.where(.capture, "way"));
    try p.click(close);
    try q.asked(.capture, 0);
    s.told(p.app, .{ .pointer = true });
    try p.wait(100);
    try t.expect(p.sheets.get(.capture) == null);
}

test "the message of a picture: a click opens it, the button shows where it is" {
    var q: Tried = undefined;
    try q.init(.{});
    defer q.deinit();
    const p = &q.p;
    try shotTaken(p);
    const id = q.app.notes.all.items[0].id;
    try p.click(try p.whereN(.deck_a, "card", id));
    try t.expect(std.mem.startsWith(u8, q.app.did.slice(), "open /") and std.mem.endsWith(u8, q.app.did.slice(), ".png"));
    try t.expectEqual(0, q.app.notes.all.items.len);
    try shotTaken(p);
    q.app.notes.press(p.app, q.app.notes.all.items[0], 0);
    try t.expect(std.mem.startsWith(u8, q.app.did.slice(), "show /"));
    try p.wait(200);
    try t.expect(q.app.notes.all.items.len == 0 and q.app.notes.shown == 0);
    // While nothing is to disturb there is none, and nothing is left of it.
    q.app.notes.setQuiet(p.app, true);
    try shotTaken(p);
    try t.expect(q.app.notes.all.items.len == 0 and !q.app.notes.dot);
}

test "sound: the slider, devices, apps, the wheel" {
    var q: Tried = undefined;
    try q.init(.{});
    defer q.deinit();
    const p = &q.p;
    const s = &q.app.sound;
    // The microphone's button needs no window.
    try p.click(try p.where(.bar, "mic"));
    try t.expect(q.app.open == .none and s.now.chosen(.in).?.muted);
    // The wheel: two for a notch. It shows for a moment, and not for longer.
    const c = try p.where(.bar, "sound");
    try p.wheel(c[0], c[1], -1);
    try t.expectEqual(29, s.now.chosen(.out).?.volume);
    try t.expect(p.sheets.get(.quick) != null);
    try p.wait(500);
    try p.wheel(c[0], c[1], 1);
    try p.wait(800);
    try t.expect(p.sheets.get(.quick) != null);
    try p.wait(200);
    try t.expect(p.sheets.get(.quick) == null);
    // Beside the button it is nothing.
    try p.wheel(c[0] - 40, c[1], -1);
    try t.expectEqual(27, s.now.chosen(.out).?.volume);
    try p.click(c);
    try t.expectEqual(.sound, q.app.open);
    q.app.louder(5);
    try p.frame();
    try t.expect(p.sheets.get(.quick) == null and s.now.chosen(.out).?.volume == 32);
    // The slider: to the end and past it.
    const a = try p.whereN(.pop, "volume", 8);
    try p.carry(a, .{ a[0] + 400, a[1] });
    try t.expectEqual(100, s.now.chosen(.out).?.volume);
    try p.release(a[0] - 600, a[1]);
    try t.expectEqual(0, s.now.chosen(.out).?.volume);
    try t.expectEqual(.sound_off, s.sign());
    // Another device; then the one that was chosen, again: nothing.
    try p.click(try p.whereN(.pop, "device", 2));
    try t.expectEqual(2, s.now.chosen(.out).?.key);
    s.last = null;
    try p.click(try p.whereN(.pop, "device", 2));
    try t.expectEqual(null, s.last);
    // An app that is off and gets louder is on.
    const app = @as(u64, 7) * 8 + @backingInt(@import("sound.zig").Kind.app);
    try p.click(try p.whereN(.pop, "volume", app));
    try t.expect(!s.now.find(.app, 7).?.muted and s.now.find(.app, 7).?.volume == 50);
    try p.click(try p.whereN(.pop, "mute", app));
    try t.expect(s.now.find(.app, 7).?.muted);
    // All of it goes while the window is open.
    s.now = .{};
    q.app.stir();
    try p.wait(200);
    q.app.louder(5);
    q.app.mute();
    q.app.muteMic(true);
    try p.frame();
}

test "the internet: copying, DNS, joining a network" {
    var q: Tried = undefined;
    try q.init(.{});
    defer q.deinit();
    const p = &q.p;
    const s = &q.app.internet;
    try netSeen(p);
    try p.click(try p.whereN(.pop, "address", 1));
    try t.expectEqualStrings("192.168.1.1", q.app.copy.?.slice());
    q.app.copy = null;
    const d = try p.where(.pop, "servers");
    try p.click(.{ d[0] + 120, d[1] });
    try t.expect(s.dns == .quad9 and s.asks.dns == .quad9);
    // An older look around doesn't undo it.
    s.heard("ipv4.dns:\n\n=\nenabled:enabled\n\n=\n :90:WPA2:Maple\n*:70:WPA2:Mine\n");
    try t.expectEqual(.quad9, s.dns.?);
    q.app.stir();
    try p.frame();
    // The one in use can't be joined again.
    try p.click(try p.whereN(.pop, "spot", kit.hash("Mine")));
    try t.expect(!s.asks.join);
    try p.click(try p.whereN(.pop, "spot", kit.hash("Maple")));
    try t.expect(s.asks.join and s.secret_len == 0);
    // It wants a password; a wrong one, then the right one.
    s.joining = .{};
    s.asks.join = false;
    q.app.joined("Maple", .{ .fault = .password });
    try p.frame();
    try t.expect(q.app.open == .none and q.app.ask.?.what == .wifi);
    try p.type_("wrong");
    try p.key(.enter);
    try t.expect(s.asks.join and std.mem.eql(u8, s.secret[0..s.secret_len], "wrong"));
    q.app.joined("Maple", .{ .fault = .password });
    try p.frame();
    try t.expect(q.app.ask.?.state == .wrong and q.app.ask.?.all);
    try p.type_("right one");
    try p.click(try p.where(.ask, "go"));
    q.app.joined("Maple", null);
    try p.frame();
    try t.expect(q.app.ask == null);
    // Refused for another reason: no question about a password, but it is said, also when all is to be quiet.
    q.app.notes.setQuiet(&q.app, true);
    q.app.joined("Maple", .{ .why = "It’s out of reach." });
    try t.expect(q.app.ask == null and q.app.notes.shown == 1);
    try t.expectEqualStrings("Couldn’t connect to Maple", q.app.notes.all.items[0].title.text);
    try t.expectEqualStrings("It’s out of reach.", q.app.notes.all.items[0].body.text);
    q.app.notes.setQuiet(&q.app, false);
    q.app.notes.clear(&q.app);
    // With the list in sight its row says it.
    try netSeen(p);
    q.app.joined("Maple", .{});
    try t.expect(q.app.notes.all.items.len == 0);
    // One nobody ever told us the password of: it is asked at once. One that is known is tried.
    s.heard("ipv4.dns:\n\n=\nenabled:enabled\n\n=\n :90:WPA2:New\n :80:WPA2:Known\n\n=\nKnown\n\n=\nall\n");
    q.app.stir();
    try p.frame();
    try p.click(try p.whereN(.pop, "spot", kit.hash("Known")));
    try t.expect(s.asks.join and std.mem.eql(u8, s.joining.slice(), "Known") and q.app.ask == null);
    // A second click stops it; one on another network does that instead.
    try p.click(try p.whereN(.pop, "spot", kit.hash("Known")));
    try t.expect(!s.asks.join and s.joining.len == 0);
    try p.click(try p.whereN(.pop, "spot", kit.hash("Known")));
    try p.click(try p.whereN(.pop, "spot", kit.hash("New")));
    try t.expect(!s.asks.join and s.joining.len == 0 and q.app.ask.?.what == .wifi and std.mem.eql(u8, q.app.ask.?.app.slice(), "New"));
    try p.frame();
    try p.type_("secret");
    try p.key(.enter);
    try t.expect(s.asks.join and std.mem.eql(u8, s.secret[0..s.secret_len], "secret") and std.mem.eql(u8, s.joining.slice(), "New"));
    s.drop();
    q.app.answer(false);
    // Wi-Fi off, and no cable any more.
    try netSeen(p);
    try p.click(try p.where(.pop, "wifi"));
    try t.expect(s.radio == false and s.asks.radio == false);
    s.net.link = .{};
    q.app.stir();
    try p.wait(200);
    try t.expectError(error.NotFound, p.sheets.get(.pop).?.h.handle("test"));
}

test "the clipboard: ready to type, the keys, the mouse, and closing" {
    var q: Tried = undefined;
    try q.init(.{});
    defer q.deinit();
    const p = &q.p;
    const c = &q.app.clip;
    try clip(p);
    try t.expectEqual(17, c.found.items.len);
    // The words begin as far from the left as the time ends from the right.
    const card = q.app.popRect();
    const row = (try p.sheets.get(.pop).?.h.handle(try std.fmt.bufPrint(&q.name, "copied{x}", .{c.items.items[0].number}))).rect;
    try t.expectEqual(row.x - look.margin, card.w - (row.right() - look.margin));
    // Under its button, between the background apps and the microphone.
    const at = try p.where(.bar, "clip");
    try t.expect(at[0] < (try p.where(.bar, "mic"))[0] and @abs(card.x + card.w / 2 - at[0]) <= 1);
    try p.type_("AR");
    try t.expectEqual(1, c.found.items.len);
    try p.key(.backspace);
    try p.key(.backspace);
    // Pictures are found too.
    try p.type_("screen");
    try t.expectEqual(3, c.found.items.len);
    for (0..6) |_| try p.key(.backspace);
    try t.expectEqual(null, c.pick);
    try p.key(.down);
    try t.expectEqual(0, c.pick);
    try p.key(.down);
    try p.key(.down);
    // Out of the list; the next one is picked, and it stays open.
    try p.key(.delete);
    try t.expect(c.pick == 2 and c.items.items.len == 16 and q.app.open == .clipboard);
    try t.expectEqualStrings("const now = std.time.nanoTimestamp();", c.found.items[2].words);
    try p.key(.enter);
    try t.expectEqual(.none, q.app.open);
    try q.asked(.paste, 1);
    try t.expectEqualStrings("const now = std.time.nanoTimestamp();", c.items.items[0].words);
    try t.expect(c.offered == c.items.items[0] and c.items.items[0].at == q.app.wall);
    // It opens clean again. Without a pick, Enter takes the first; Delete is for the field.
    try p.click(at);
    try t.expect(c.pick == null and c.field.text().len == 0);
    try p.type_("git");
    try p.key(.delete);
    try p.key(.enter);
    try t.expectEqualStrings("git switch main", c.items.items[0].words);
    // The mouse.
    try p.click(at);
    try p.wait(200);
    const second = c.items.items[1];
    try p.click(try p.whereN(.pop, "remove", second.number));
    try t.expect(c.items.items.len == 15 and q.app.open == .clipboard);
    const third = c.items.items[2].number;
    try p.click(try p.whereN(.pop, "copied", third));
    try t.expect(c.items.items[0].number == third and q.app.open == .none);
    // To the end, and it is in sight; the wheel goes back.
    try p.click(at);
    for (0..4) |_| try p.key(.page_down);
    try p.wait(300);
    try t.expectEqual(14, c.pick);
    try t.expect(c.scroll.most > 0 and c.scroll.to > c.scroll.most - 10);
    _ = try p.whereN(.pop, "copied", c.items.items[14].number);
    try p.wheel(card.x + 50, card.y + 200, -50);
    try t.expectEqual(0, c.scroll.to);
    // Something is copied while it is open: it comes on top, and what was picked stays picked.
    const was = c.found.items[c.pick.?];
    try copied(p, &.{.{ "new", 0 }});
    try p.frame();
    try t.expect(c.found.items[c.pick.?] == was and c.found.items[0].words.len == 3);
    try p.key(.escape);
    try t.expectEqual(.none, q.app.open);
    for (c.items.items) |i| try t.expectEqual(.none, i.preview.state);
    // Off, or without pictures.
    q.app.store.now.clip.pictures = false;
    try p.click(at);
    for (c.found.items) |i| try t.expect(i.facts.what != .picture);
    try p.key(.escape);
    q.app.store.now.clip.on = false;
    try p.click(at);
    try p.key(.enter);
    try p.key(.down);
    try t.expect(c.found.items.len == 0 and q.app.open == .clipboard);
}

test "anything in any order" {
    var random: std.Random.DefaultPrng = .init(t.random_seed);
    errdefer std.debug.print("seed {d}\n", .{t.random_seed});
    const r = random.random();
    for ([_]prefs.Prefs{ .{}, .{ .panel = .{ .side = .bottom } }, .{ .panel = .{ .side = .top }, .launcher = .list, .motion = 0 } }) |choices| {
        var q: Tried = undefined;
        try q.init(choices);
        defer q.deinit();
        const p = &q.p;
        // Whole redraws would take a minute: every scene has them.
        for (0..700) |_| {
            for (std.enums.values(Kind)) |k| if (p.sheets.get(k)) |s| {
                s.h.check_every_frame = r.uintLessThan(u8, 40) == 0;
            };
            p.now += r.uintLessThan(u64, ms(60));
            const top = q.app.choices().panel.side == .top;
            const x = r.float(f32) * 1920;
            const y = switch (r.uintLessThan(u8, 3)) {
                0 => if (top) r.float(f32) * 40 else 1040 + r.float(f32) * 40,
                1 => r.float(f32) * 1080,
                else => if (top) 40 + r.float(f32) * 600 else 1040 - r.float(f32) * 600,
            };
            const px = if (r.boolean()) x else r.float(f32) * 700;
            switch (r.uintLessThan(u8, 23)) {
                21 => {
                    p.covered = r.boolean();
                    try p.move(px, y);
                },
                22 => if (r.uintLessThan(u8, 4) == 0) {
                    var c = q.app.choices().*;
                    c.panel.dock = .{ .show = r.enumValue(@TypeOf(c.panel.dock.show)), .size = r.intRangeAtMost(u8, 28, 64), .grow = r.uintAtMost(u8, 100) };
                    q.app.store.set(c);
                    q.app.stir();
                    try p.frame();
                },
                20 => {
                    if (r.uintLessThan(u8, 6) == 0) try shot(p, 60, 40, r.uintLessThan(u8, 20)) else try copied(p, &.{.{ if (r.boolean()) &.{r.intRangeAtMost(u8, 'a', 'z')} else "Some words that are so long that they need a second line in the list, #1", 0 }});
                    q.app.stir();
                    try p.frame();
                },
                0...2 => try p.move(px, y),
                3...5 => if (p.grabbed == null) try p.press(px, y),
                6...8 => try p.release(px, y),
                9 => try p.secondary(px, y),
                10 => try p.wheel(px, y, r.intRangeAtMost(i32, -3, 3)),
                11 => try p.type_(&.{r.intRangeAtMost(u8, 'a', 'z')}),
                12 => try p.key(switch (r.uintLessThan(u8, 10)) {
                    8 => .delete,
                    0 => .up,
                    1 => .down,
                    2 => .left,
                    3 => .right,
                    4 => .page_down,
                    5 => .escape,
                    6 => .backspace,
                    7 => .page_up,
                    else => .enter,
                }),
                13 => {
                    const id = installed[r.uintLessThan(usize, in_menu + 1)].id;
                    try q.app.desk.take(r.uintLessThan(u32, 30), r.uintLessThan(u8, 6), @bitCast(r.uintLessThan(u32, 16)), id, "t");
                    q.app.stir();
                    try p.frame();
                },
                14 => {
                    q.app.desk.drop(r.uintLessThan(u32, 30));
                    q.app.stir();
                    try p.frame();
                },
                15, 16 => {
                    _ = try say(p, .{
                        .app = installed[r.uintLessThan(usize, 4)].id,
                        .title = if (r.boolean()) "A" else "A title that is so long that it needs a second line, and more than that",
                        .body = if (r.boolean()) "" else "Some <b>words</b>, <a href=\"https://x.org\">a link</a>\nand more\nand more",
                        .reply = r.boolean(),
                        .actions = if (r.boolean()) &.{} else &.{ "Open", "Show in folder" },
                        .default = r.boolean(),
                        .face = r.boolean(),
                        .transient = r.uintLessThan(u8, 5) == 0,
                        .urgency = r.enumValue(@import("notify.zig").Urgency),
                        .id = if (r.uintLessThan(u8, 5) == 0) r.intRangeAtMost(u32, 1, 9) else 0,
                    });
                    try p.frame();
                },
                17 => {
                    const all = &q.app.tray;
                    const some: ?*tray_mod.Item = if (all.items.items.len > 0) all.items.items[r.uintLessThan(usize, all.items.items.len)] else null;
                    if (some == null or r.uintLessThan(u8, 3) == 0) {
                        if (all.items.items.len < 12) try item(p, installed[r.uintLessThan(usize, 4)].id, "firefox", r.enumValue(tray_mod.Status), r.boolean());
                    } else if (r.uintLessThan(u8, 3) == 0) try told(p, null, some.?.is.number) else {
                        tray_mod.menuOf(&q.app, some.?, x, null);
                        try rowsOf(p, some.?.is.number);
                    }
                    q.app.stir();
                    try p.frame();
                },
                else => {
                    if (r.boolean()) q.app.toggle(.launcher, q.app.bar.start) else q.app.toggle(r.enumValue(app_mod.Open), 1600);
                    q.app.internet.heard("ipv4.dns:\n\n=\nenabled:enabled\n\n=\n :90:WPA2:Maple\n :41::Cafe\n");
                    try p.frame();
                },
            }
            // The bus has told and asked what was wanted.
            q.app.notes.out.clearRetainingCapacity();
            try t.expect(q.app.notes.shown <= 3 and (q.app.menu == null or q.app.menu.?.tray == 0 or q.app.tray.menu != null));
        }
        try t.expect(q.app.pins().len <= 27);
    }
}

test "what was asked for and didn't open is told, once, and only that" {
    const spawn = zui.os.spawn;
    var q: Tried = undefined;
    try q.init(.{});
    defer q.deinit();
    const app = &q.app;
    const n = &app.notes;
    const env: zui.os.sys.Environ = .{ .block = &[_:null]?[*:0]const u8{ "PATH=/usr/bin:/bin", "HOME=/" } };
    const real = app.env;
    app.env = env;
    defer app.env = real;
    app.live = true;
    defer app.live = false;
    const wait = struct {
        fn wait(a: *App) !void {
            for (0..200) |_| {
                a.reap();
                if (a.running.all.items.len == 0) return;
                zui.os.sys.sleepNs(10 * std.time.ns_per_ms);
            }
            return error.StillThere;
        }
    }.wait;
    // Not there at all: at once.
    app.run(&.{"no-such-program"});
    try t.expectEqualStrings("Couldn’t open no-such-program", n.all.items[0].title.text);
    try t.expect(n.shown == 1 and app.running.next(app.time) == null);
    // The same once more is still one message.
    app.run(&.{"no-such-program"});
    try t.expect(n.all.items.len == 1 and n.shown == 1);
    n.clear(app);
    // It ends badly at once.
    app.run(&.{ "sh", "-c", "exit 3" });
    try t.expect(app.running.next(app.time) != null);
    try wait(app);
    try t.expectEqualStrings("Couldn’t open sh", n.all.items[0].title.text);
    try t.expectEqualStrings("It ended right after it was started.", n.all.items[0].body.text);
    n.clear(app);
    // It ends well; nobody asked for it; or it ran for a while before.
    app.run(&.{ "sh", "-c", "exit 0" });
    app.started(try spawn.spawn("/bin/sh", &.{ "sh", "-c", "exit 3" }, .{ .environ = env }), "at-login");
    try wait(app);
    app.run(&.{ "sh", "-c", "sleep 0.1; exit 3" });
    app.time += 6 * std.time.ns_per_s;
    app.reap();
    // One that runs costs nothing from then on.
    try t.expect(app.running.all.items.len == 1 and app.running.next(app.time) == null);
    try wait(app);
    // Or a window of it was there.
    app.run(&.{ "sh", "-c", "sleep 0.1; exit 3" });
    app.running.all.items[0].id = .of(app.ownerOf(&app.desk.windows.items[0]));
    try wait(app);
    try t.expectEqual(0, n.all.items.len);
}

test "sleep that is refused is told, with the reason" {
    var q: Tried = undefined;
    try q.init(.{});
    defer q.deinit();
    const app = &q.app;
    const dirs = zui.os.private_file.testing_dir;
    const dir = try dirs.make("glow-sleep");
    defer dirs.removeTree(dir.slice()) catch {};
    const tool = try zui.os.sys.Path.join(&.{ dir.slice(), "systemctl" });
    var b: [4200]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&b, "PATH={s}:/usr/bin:/bin", .{dir.slice()}, 0);
    const real = app.env;
    const block = [_:null]?[*:0]const u8{path.ptr};
    app.env = .{ .block = &block };
    defer app.env = real;
    app.live = true;
    defer app.live = false;
    for ([_][3][]const u8{
        .{ "echo 'Operation inhibited by \"pacman\"' >&2; exit 1", "Couldn’t go to sleep", "Another program is still working." },
        .{ "exit 1", "Couldn’t go to sleep", "The system refused, and didn’t say why." },
        .{ "exit 0", "", "" },
    }) |c| {
        var words: [200]u8 = undefined;
        try zui.os.private_file.replace(tool.slice(), try std.fmt.bufPrint(&words, "#!/bin/sh\n{s}\n", .{c[0]}));
        _ = std.os.linux.chmod(tool.z(), 0o700);
        app.power(.sleep);
        for (0..300) |_| {
            app.end.step(app);
            if (app.end.doing == .nothing) break;
            zui.os.sys.sleepNs(10 * std.time.ns_per_ms);
        } else return error.StillThere;
        const n = app.notes.all.items;
        try t.expectEqual(@intFromBool(c[1].len > 0), n.len);
        if (n.len > 0) try t.expectEqualStrings(c[1], n[0].title.text);
        if (n.len > 0) try t.expectEqualStrings(c[2], n[0].body.text);
        app.notes.clear(app);
        try t.expect(app.ask == null and app.end.way == null);
    }
}

test "a speaker and a microphone with numbers next to each other" {
    var q: Tried = undefined;
    try q.init(.{});
    defer q.deinit();
    const s = &q.app.sound;
    s.now = .{};
    s.now.add(.{ .kind = .in, .key = 6, .chosen = true, .volume = 40 });
    s.now.add(.{ .kind = .out, .key = 7, .chosen = true, .volume = 50 });
    s.now.add(.{ .kind = .app, .key = 5, .volume = 60 });
    q.app.stir();
    try q.p.click(try q.p.where(.bar, "sound"));
    try q.p.wait(200);
    try t.expectEqual(.sound, q.app.open);
}
