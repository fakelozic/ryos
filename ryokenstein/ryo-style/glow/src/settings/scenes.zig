//! Every page without a screen: drawn into pictures to look at, and played by the tests.

const std = @import("std");
const zui = @import("zui");
const prefs = @import("../prefs.zig");
const view = @import("view.zig");
const fonts_mod = @import("fonts.zig");
const pages = @import("pages.zig");
const state = @import("state.zig");
const Settings = state.Settings;
const Id = state.Id;
const Harness = zui.ui.testing.Harness;
const screens = @import("screens.zig");
const hands = @import("hands.zig");
const Rect = zui.draw.Rect;
const Icons = @import("pictures").icons.Icons;
const sys = zui.os.sys;
const dirs = zui.os.private_file.testing_dir;
const ms = std.time.ns_per_ms;

/// Where the photos are that come with RyOS. The tests do without them.
var photos: []const u8 = "/nowhere";

/// Settings with pretend hands: nothing it does leaves its own folder.
pub const Play = struct {
    h: Harness = undefined,
    s: Settings = undefined,
    fonts: zui.text.Fonts = undefined,
    dir: sys.Path = undefined,
    words: [4][400]u8 = undefined,
    block: [5:null]?[*:0]const u8 = undefined,
    seen: u64 = 0,

    /// In place: its addresses are kept.
    pub fn init(p: *Play, gpa: std.mem.Allocator, scale: f32) !void {
        p.dir = try dirs.make("settings");
        errdefer dirs.removeTree(p.dir.slice()) catch {};
        p.block = @splat(null);
        inline for (.{ "HOME={s}", "XDG_DATA_DIRS={s}/share:{s}", "XDG_RUNTIME_DIR={s}" }, 0..) |w, i| p.block[i] = (try if (i == 1) std.fmt.bufPrintSentinel(&p.words[i], w, .{ p.dir.slice(), photos }, 0) else std.fmt.bufPrintSentinel(&p.words[i], w, .{p.dir.slice()}, 0)).ptr;
        const folder = try sys.Path.join(&.{ p.dir.slice(), "share/applications" });
        try sys.makePath(folder.slice(), 0o700);
        for (installed) |q| {
            var b: [900]u8 = undefined;
            const at = try sys.Path.join(&.{ folder.slice(), q[0] });
            try zui.os.private_file.replace(at.slice(), try std.fmt.bufPrint(&b, "[Desktop Entry]\nType=Application\nName={s}\nExec=/bin/true %U\nIcon={s}\nMimeType={s}\n{s}", .{ q[1], q[2], q[3], q[4] }));
        }
        p.fonts = fonts_mod.forTests();
        try p.h.init(gpa, .{ .size = view.start_size, .scale = .{ .per120 = @intFromFloat(120 * scale) }, .fonts = &p.fonts, .format = .argb8888, .check_every_frame = false });
        errdefer p.h.deinit();
        try p.s.init(gpa, .{ .block = &p.block });
        p.s.app.soft = true;
        p.s.app.time = p.h.now;
        try pretend(&p.s);
    }
    pub fn deinit(p: *Play) void {
        p.s.deinit();
        p.h.deinit();
        dirs.removeTree(p.dir.slice()) catch {};
    }

    /// Lets time go by until nothing moves any more.
    pub fn draw(p: *Play) !void {
        for (0..5000) |_| {
            try p.frame();
            if (p.s.pictures.making != null or p.s.pictures.adding != null) {
                sys.sleepNs(ms);
                continue;
            }
            if (p.h.ui.needs or p.s.wanted != null) continue;
            if (!p.h.ui.animating) return;
            p.h.advance(16 * ms);
        }
        // Only what is being tried never rests.
        if (p.s.dialog) |*d| if (d.ask.state == .trying) return;
        return error.NotSettled;
    }
    /// What the window's own loop does, once.
    pub fn frame(p: *Play) !void {
        const s = &p.s;
        s.tick(p.h.now);
        s.step();
        if (s.pictures.news()) |got| s.added(&got);
        if (s.app.version != p.seen) p.h.ui.refresh();
        p.seen = s.app.version;
        _ = try p.h.frame(view.build, s);
    }

    /// The other window: all wallpapers.
    pub fn walls(p: *Play, size: [2]u32) !void {
        p.s.window = .walls;
        p.s.shelf = .all;
        p.s.scroll = .{};
        p.s.focus = null;
        try p.h.resize(size);
        try p.draw();
    }
    /// Some of the person's own.
    pub fn bring(p: *Play, names: []const []const u8) !void {
        const gpa = p.s.app.gpa;
        for (names, 0..) |n, i| {
            const c = [_]u8{ @intCast(90 + i * 37 % 120), @intCast(120 + i * 71 % 100), @intCast(200 - i * 53 % 150), 255 };
            const file = try zui.draw.png.encode(gpa, 2, 1, &(c ++ c));
            defer gpa.free(file);
            var b: [200]u8 = undefined;
            const at = try sys.Path.join(&.{ p.dir.slice(), try std.fmt.bufPrint(&b, "{s}.png", .{n}) });
            try zui.os.private_file.replace(at.slice(), file);
            p.s.pictures.add(&.{at});
        }
        try p.draw();
    }

    // ── hands ────────────────────────────────────────────────────────────────────────────────

    /// Where something is that can be reached with the keys, brought into sight first.
    pub fn where(p: *Play, id: Id) !Rect {
        for (0..2) |_| for (p.s.stops.items) |q| if (q.id.eql(id)) {
            const area = p.s.scroll.area;
            if (p.s.dialog != null or p.s.viewer != null or q.id.what == .search or q.id.what == .undo or q.id.what == .add or q.r.x < area.x or (q.r.y >= area.y and q.r.bottom() <= area.bottom())) return q.r;
            p.s.scroll.wheel(&p.s.app, q.r.y - area.y - area.h / 2);
            try p.draw();
            break;
        };
        return error.NotThere;
    }
    pub fn click(p: *Play, id: Id) !void {
        const r = try p.where(id);
        try p.clickAt(r.x + r.w / 2, r.y + r.h / 2);
    }
    pub fn clickAt(p: *Play, x: f32, y: f32) !void {
        p.s.pointed = true;
        p.h.move(x, y);
        try p.draw();
        p.h.press(x, y);
        try p.draw();
        p.h.release(x, y);
        try p.draw();
    }
    pub fn press(p: *Play, k: zui.input.Key, mods: zui.input.Shortcut) !void {
        _ = p.keyDown(k, mods, .pressed);
        try p.draw();
    }
    /// A key as the seat tells of it, on a US keyboard.
    pub fn keyDown(p: *Play, k: zui.input.Key, mods: zui.input.Shortcut, how: zui.input.KeyState) hands.Wants {
        var e: zui.input.KeyEvent = .{ .key = k, .state = how, .mods = .{ .ctrl = mods.ctrl, .alt = mods.alt, .shift = mods.shift, .super = mods.super } };
        if (k.letter()) |c| {
            e.label = c;
            if (e.mods.types()) {
                e.text_buf[0] = if (mods.shift) std.ascii.toUpper(c) else c;
                e.text_len = 1;
            }
        } else if (k == .space and e.mods.types()) {
            e.text_buf[0] = ' ';
            e.text_len = 1;
        }
        return hands.key(&p.s, &e);
    }
    /// Letters one after the other, whatever keys they are on.
    pub fn write(p: *Play, words: []const u8) !void {
        for (words) |c| {
            var e: zui.input.KeyEvent = .{ .key = @fromBackingInt(500), .state = .pressed, .label = std.ascii.toLower(c), .text_len = 1 };
            e.text_buf[0] = c;
            _ = hands.key(&p.s, &e);
            try p.frame();
        }
        try p.draw();
    }
};

const web = "x-scheme-handler/http;x-scheme-handler/https;text/html;";
/// File, name, picture, kinds of files, more.
const installed = [_][5][]const u8{
    .{ "helium.desktop", "Helium", "helium", web, "Categories=WebBrowser;\n" },
    .{ "librewolf.desktop", "LibreWolf", "librewolf", web, "Categories=WebBrowser;\n" },
    .{ "com.discordapp.Discord.desktop", "Discord", "com.discordapp.Discord", "", "" },
    .{ "slack.desktop", "Slack", "slack", "", "" },
    .{ "org.telegram.desktop.desktop", "Telegram", "org.telegram.desktop", "", "" },
    .{ "com.obsproject.Studio.desktop", "OBS Studio", "com.obsproject.Studio", "", "" },
    .{ "tape.desktop", "Tape", "tape", "video/mp4;", "" },
    .{ "watchtower.desktop", "System Monitor", "watchtower", "", "" },
    .{ "folio.desktop", "Text Editor", "folio", "text/plain;", "" },
    .{ "buzz.desktop", "Files", "buzz", "inode/directory;", "" },
    .{ "glance.desktop", "Photos", "glance", "image/png;image/jpeg;", "" },
    .{ "ghostty.desktop", "Ghostty", "com.mitchellh.ghostty", "", "Categories=System;TerminalEmulator;\n" },
};

/// What the design shows: its PC, its sounds, its network.
pub fn pretend(s: *Settings) !void {
    const gpa = s.app.gpa;
    s.copies = 17;
    s.pc = .{ .ready = true, .name = .of("Studio PC"), .processor = .of("AMD Ryzen 5 7600"), .memory = .of("16 GB"), .graphics = .of("NVIDIA GeForce RTX 3060"), .storage = .of("214 GB free of 512 GB"), .kind = .of("64-bit · x86_64") };
    s.zone = .of("Europe/Lisbon");
    s.heard = .{ .notify = &.{ "slack", "org.telegram.desktop", "com.discordapp.Discord" }, .tray = &.{ "slack", "org.telegram.desktop", "com.discordapp.Discord", "com.obsproject.Studio" } };
    const n = &s.app.sound.now;
    n.add(.{ .kind = .out, .key = 1, .name = .of("Headphones"), .volume = 62, .chosen = true });
    n.add(.{ .kind = .out, .key = 2, .name = .of("Speakers"), .volume = 40 });
    n.add(.{ .kind = .in, .key = 3, .name = .of("Headset"), .volume = 70, .chosen = true });
    n.add(.{ .kind = .in, .key = 4, .name = .of("Webcam"), .volume = 50 });
    n.add(.{ .kind = .app, .key = 5, .name = .of("Tape"), .id = .of("tape"), .volume = 80 });
    n.add(.{ .kind = .app, .key = 6, .name = .of("LibreWolf"), .id = .of("librewolf"), .volume = 100 });
    n.add(.{ .kind = .app, .key = 7, .name = .of("Discord"), .id = .of("com.discordapp.Discord"), .volume = 65 });
    const i = &s.app.internet;
    i.net.link.way = .wired;
    i.net.link.speed = 2500;
    i.net.link.here = .of("192.168.1.42");
    i.net.link.router = .of("192.168.1.1");
    i.net.total = .{ 8_400_000_000, 1_200_000_000 };
    i.radio = false;
    i.dns = .auto;
    s.net = .{ .ready = true, .metered = false, .known = true };
    try s.families.hear("0\t\t0\tInter\n0\t\t0\tNoto Sans\n0\t\t0\tOpen Sans\n0\t\t0\tAdwaita Sans\n0\t100\t0\tJetBrains Mono\n0\t100\t0\tHack\n0\t100\t0\tNoto Sans Mono\n");
    s.bus.adapter = .of("/org/bluez/hci0");
    s.bus.on = true;
    s.bus.mode = .balanced;
    s.bus.fast = true;
    for ([_]struct { []const u8, []const u8, bool }{ .{ "/d/1", "Studio headphones", true }, .{ "/d/2", "MX Master 3", true }, .{ "/d/3", "Travel keyboard", false } }, 0..) |d, k| {
        s.bus.devices[k] = .{ .path = .of(d[0]), .name = .of(d[1]), .named = true, .paired = true, .connected = d[2] };
        s.bus.count = k + 1;
    }
    try s.screens.append(gpa, .{ .id = 1, .name = .of("DP-1") });
    const o = &s.screens.items[0];
    for ([_]screens.Mode{ .{ .width = 1920, .height = 1080, .rate = 144000 }, .{ .width = 1920, .height = 1080, .rate = 60000 }, .{ .width = 1280, .height = 720, .rate = 60000 } }) |m| try o.modes.append(gpa, m);
    o.now = o.modes.items[1];
    o.best = o.modes.items[0];
}
/// Networks as they are heard when the radio is on.
pub fn radio(s: *Settings) void {
    const i = &s.app.internet;
    i.radio = true;
    i.count = 0;
    for ([_]struct { []const u8, u8, bool, bool }{ .{ "Studio", 4, true, false }, .{ "Garden", 3, false, false }, .{ "Cafe guests", 2, false, true } }) |q| {
        i.spots[i.count] = .{ .name = .of(q[0]), .bars = q[1], .on = q[2], .open = q[3] };
        i.count += 1;
    }
    s.stir();
}

/// What there is between the pages.
const moments = [_]struct { []const u8, *const fn (*Play) anyerror!void }{
    .{ "found", struct {
        fn f(p: *Play) !void {
            _ = p.keyDown(.f, .{ .ctrl = true }, .pressed);
            try p.write("time");
        }
    }.f },
    .{ "nothing", struct {
        fn f(p: *Play) !void {
            _ = p.keyDown(.f, .{ .ctrl = true }, .pressed);
            try p.write("teleporter");
        }
    }.f },
    .{ "shining", struct {
        fn f(p: *Play) !void {
            _ = p.keyDown(.f, .{ .ctrl = true }, .pressed);
            try p.write("snap");
            p.s.hit(0);
        }
    }.f },
    .{ "open-list", struct {
        fn f(p: *Play) !void {
            p.s.go(.apps);
            try p.draw();
            try p.click(.{ .what = .web });
        }
    }.f },
    .{ "long-list", struct {
        fn f(p: *Play) !void {
            p.s.go(.time);
            try p.draw();
            try p.click(.{ .what = .zone });
        }
    }.f },
    .{ "keep", struct {
        fn f(p: *Play) !void {
            p.s.go(.screen);
            try p.draw();
            p.s.set(.{ .what = .scale }, .{ .pick = 1 });
        }
    }.f },
    .{ "new-keys", struct {
        fn f(p: *Play) !void {
            p.s.go(.shortcuts);
            try p.draw();
            try p.click(.{ .what = .keys, .n = 1 });
        }
    }.f },
    .{ "clip-clear", struct {
        fn f(p: *Play) !void {
            p.s.go(.clip);
            try p.draw();
            try p.click(.{ .what = .clip_clear });
        }
    }.f },
    .{ "clip-off", struct {
        fn f(p: *Play) !void {
            p.s.copies = 1;
            p.s.set(.{ .what = .clip_on }, .{ .on = false });
            p.s.go(.clip);
        }
    }.f },
    .{ "keys-pressed", struct {
        fn f(p: *Play) !void {
            p.s.go(.shortcuts);
            try p.draw();
            try p.click(.{ .what = .keys, .n = 1 });
            try p.press(.j, .{ .ctrl = true, .shift = true });
        }
    }.f },
    .{ "password", struct {
        fn f(p: *Play) !void {
            radio(&p.s);
            p.s.go(.wireless);
            p.s.app.joined("Garden", .{ .fault = .password });
            p.s.app.internet.joined = .{ .name = .of("Garden"), .wrong = .{ .fault = .password } };
            try p.draw();
            try p.write("secret");
        }
    }.f },
    .{ "password-wrong", struct {
        fn f(p: *Play) !void {
            radio(&p.s);
            p.s.go(.wireless);
            p.s.app.joined("Garden", .{ .fault = .password });
            p.s.app.internet.joined = .{ .name = .of("Garden"), .wrong = .{ .fault = .password } };
            try p.draw();
            try p.write("secret");
            try p.press(.enter, .{});
            p.s.app.internet.joined = .{ .name = .of("Garden"), .wrong = .{ .fault = .password } };
            try p.draw();
        }
    }.f },
    .{ "walls", struct {
        fn f(p: *Play) !void {
            try p.walls(@import("book.zig").largest);
        }
    }.f },
    .{
        "walls-mine",
        struct {
            fn f(p: *Play) !void {
                try p.walls(@import("book.zig").largest);
                try p.bring(&.{ "Photo 1", "Photo 2", "Photo 3", "Photo 4", "Photo 5", "Photo 6", "Beach", "Photo 7" });
                const mine = p.s.wallsNow()[1].name;
                const id: Id = .{ .what = .remove, .n = @import("../kit.zig").hash(mine.slice()) };
                p.s.set(id, .press);
                // The mouse on one of them.
                p.h.move(700, 380);
            }
        }.f,
    },
    .{ "walls-keys", struct {
        fn f(p: *Play) !void {
            try p.walls(.{ 1000, 640 });
            for (0..4) |_| try p.press(.tab, .{});
            for (0..3) |_| try p.press(.down, .{});
            try p.press(.right, .{});
        }
    }.f },
    .{ "walls-none", struct {
        fn f(p: *Play) !void {
            try p.walls(@import("book.zig").min_size);
            _ = p.keyDown(.f, .{ .ctrl = true }, .pressed);
            try p.write("teleporter");
        }
    }.f },
    .{ "wifi-on", struct {
        fn f(p: *Play) !void {
            radio(&p.s);
            p.s.go(.wireless);
        }
    }.f },
    .{ "large", struct {
        fn f(p: *Play) !void {
            p.s.go(.look);
            try p.draw();
            try p.h.resize(.{ 1920, 1080 });
            p.s.set(.{ .what = .large, .n = @import("../kit.zig").hash(p.s.wallsNow()[5].slice()) }, .press);
        }
    }.f },
    .{ "fonts", struct {
        fn f(p: *Play) !void {
            p.s.go(.type);
            try p.draw();
            try p.click(.{ .what = .font });
        }
    }.f },
    .{ "panel-icons", struct {
        fn f(p: *Play) !void {
            p.s.set(.{ .what = .side }, .{ .pick = 1 });
            p.s.go(.type);
        }
    }.f },
    .{ "snack", struct {
        fn f(p: *Play) !void {
            p.s.go(.bell);
            p.s.say("Banner muted. Check Notifications on the panel.", .{});
        }
    }.f },
    .{ "displays", struct {
        fn f(p: *Play) !void {
            const o = &p.s.screens;
            try o.append(p.s.app.gpa, .{ .id = 2, .name = .of("HDMI-A-1") });
            try o.items[1].modes.append(p.s.app.gpa, .{ .width = 1440, .height = 2560, .rate = 60000 });
            try o.append(p.s.app.gpa, .{ .id = 3, .name = .of("DP-2") });
            try o.items[2].modes.append(p.s.app.gpa, .{ .width = 3440, .height = 1440, .rate = 100000 });
            p.s.go(.screen);
        }
    }.f },
    .{ "off", struct {
        fn f(p: *Play) !void {
            p.s.set(.{ .what = .memory }, .{ .on = false });
            p.s.set(.{ .what = .date }, .{ .on = false });
            p.s.go(.panel);
        }
    }.f },
    .{ "ring", struct {
        fn f(p: *Play) !void {
            p.s.go(.look);
            try p.draw();
            for (0..7) |_| try p.press(.tab, .{});
        }
    }.f },
    .{ "ring-choice", struct {
        fn f(p: *Play) !void {
            p.s.go(.look);
            try p.draw();
            for (0..3) |_| try p.press(.tab, .{});
        }
    }.f },
    .{ "plain", struct {
        fn f(p: *Play) !void {
            for (p.s.wallsNow(), 0..) |*w, i| if (std.mem.eql(u8, w.slice(), "plain")) p.s.set(.{ .what = .wall }, .{ .pick = i });
            p.s.go(.look);
        }
    }.f },
    .{ "typing", struct {
        fn f(p: *Play) !void {
            p.s.go(.info);
            try p.draw();
            try p.click(.{ .what = .name });
            _ = p.keyDown(.left, .{ .shift = true, .ctrl = true }, .pressed);
        }
    }.f },
    .{ "narrow", struct {
        fn f(p: *Play) !void {
            try p.h.resize(view.min_size);
            p.s.go(.look);
        }
    }.f },
    .{ "w780", struct {
        fn f(p: *Play) !void {
            try p.h.resize(.{ 780, 814 });
            p.s.go(.look);
        }
    }.f },
    .{ "w740", struct {
        fn f(p: *Play) !void {
            try p.h.resize(.{ 740, 814 });
            p.s.go(.look);
        }
    }.f },
    .{ "narrow-search", struct {
        fn f(p: *Play) !void {
            try p.h.resize(.{ 640, 700 });
            p.s.go(.sound);
            try p.draw();
            _ = p.keyDown(.f, .{ .ctrl = true }, .pressed);
            try p.draw();
            try p.write("text");
        }
    }.f },
    .{ "narrow-panel", struct {
        fn f(p: *Play) !void {
            try p.h.resize(view.min_size);
            p.s.go(.panel);
        }
    }.f },
    .{ "narrow-sound", struct {
        fn f(p: *Play) !void {
            try p.h.resize(view.min_size);
            p.s.go(.sound);
        }
    }.f },
    .{ "tall", struct {
        fn f(p: *Play) !void {
            try p.h.resize(.{ 1080, 1000 });
            p.s.square = true;
            p.s.maximized = true;
            p.s.go(.wins);
        }
    }.f },
};
/// As it was before one of them.
fn after(p: *Play) !void {
    const s = &p.s;
    s.answer(false);
    s.viewer = null;
    s.wanted = null;
    s.leaving = null;
    s.window = .settings;
    while (s.pictures.all()[0].kind == .own) _ = s.pictures.remove(s.pictures.all()[0].slice()["own:".len..]);
    p.h.move(-10, -10);
    s.square = false;
    s.maximized = false;
    s.snack = .{};
    while (s.screens.items.len > 1) {
        var o = s.screens.pop().?;
        o.deinit(s.app.gpa);
    }
    s.app.internet.radio = false;
    var c = s.choices().*;
    c.panel = .{};
    c.wall = .{};
    c.clip = .{};
    s.copies = 17;
    s.app.store.set(c);
    s.dress();
    try p.h.resize(view.start_size);
    s.go(.look);
}

/// The pages into a folder, as they are and as they can be: `settings-shots DIR [name…]`. With `@large` among
/// the names: in another font, with large words.
pub fn shots(gpa: std.mem.Allocator, io: std.Io, env: sys.Environ, args: []const [:0]const u8) !void {
    const dir = if (args.len > 1) args[1] else "shots";
    try std.Io.Dir.cwd().createDirPath(io, dir);
    // The apps' own pictures; the words with the faces every PC has.
    var icons: Icons = try .init(gpa, env);
    defer icons.deinit();
    const looks = [_]struct { []const u8, prefs.Mode, prefs.Scheme, bool }{ .{ "large", .dark, .orange, true }, .{ "dark-orange", .dark, .orange, true }, .{ "light-orange", .light, .orange, true }, .{ "dark-mint", .dark, .mint, true }, .{ "light-solid", .light, .orange, false } };
    const p = try gpa.create(Play);
    defer gpa.destroy(p);
    const here = try std.Io.Dir.cwd().realPathFileAlloc(io, "../share", gpa);
    defer gpa.free(here);
    photos = here;
    const large = for (args) |a| {
        if (std.mem.eql(u8, a, "@large")) break true;
    } else false;
    for (if (large) looks[0..1] else looks[1..]) |l| {
        try p.init(gpa, 1);
        defer p.deinit();
        p.s.app.icons = &icons;
        var c = p.s.choices().*;
        c.mode = l[1];
        c.color = l[2];
        c.windows = if (l[3]) .glass else .solid;
        if (large) c.text = .{ .font = "Noto Sans", .size = .large };
        p.s.app.store.set(c);
        p.s.dress();
        // The fonts of this PC, as the window has them.
        var real: zui.text.Fonts = .{};
        if (fonts_mod.desktop(&real, env, &p.s.choices().text)) |_| {
            p.fonts = real;
        } else |_| {}
        const all = std.enums.values(pages.Page).len;
        for (0..all + moments.len) |i| {
            const word = if (i < all) @tagName(std.enums.values(pages.Page)[i]) else moments[i - all][0];
            var b: [200]u8 = undefined;
            const name = try std.fmt.bufPrint(&b, "{s}@{s}", .{ word, l[0] });
            if (args.len > 2 + @as(usize, @intFromBool(large))) for (args[2..]) |a| {
                if (std.mem.eql(u8, a, name) or std.mem.eql(u8, a, word)) break;
            } else continue;
            if (i < all) p.s.go(std.enums.values(pages.Page)[i]) else try moments[i - all][1](p);
            defer if (i >= all) after(p) catch {};
            try p.draw();
            while (icons.coming > 0) {
                sys.sleepNs(ms);
                if (icons.take()) p.s.stir();
                try p.draw();
            }
            const png = try p.h.png(gpa);
            defer gpa.free(png);
            var to: [400]u8 = undefined;
            try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&to, "{s}/{s}.png", .{ dir, name }), .data = png });
        }
    }
}

test "every page can be drawn" {
    const t = std.testing;
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try p.init(t.allocator, 1);
    defer p.deinit();
    for (std.enums.values(pages.Page)) |page| {
        p.s.go(page);
        try p.draw();
    }
}
