//! The window played headless at its designed sizes (Basic 464 × 437, Science 657 × 437, at
//! scale 1, and some at 2): each
//! scene sets the app up, does what it does, and stops at an instant. The tests play them all
//! with every frame checked against a whole redraw; `zig build shots -- DIR` writes each last
//! frame as DIR/NAME.png, corners cut as on the desktop, to look at without opening a window.
//! `zig build shots -- --corners DIR` writes a few of them at 1×, 1.25× and 2× as
//! DIR/NAME@S.png, for the window's corners, and prints how near the window's edge the drawing
//! comes at each corner (`cornerRoom`).

const std = @import("std");
const zui = @import("zui");
const screen = @import("screen.zig");
const history = @import("history.zig");
const engine = @import("engine.zig");
const theme = @import("theme.zig");
const Chrome = zui.surface.Chrome;
const corner = zui.draw.corner;
const Corner = corner.Corner;
const fonts_mod = @import("fonts.zig");

const Harness = zui.ui.testing.Harness;
const ms = zui.motion.ms;

fn pond(dark: bool) zui.draw.glow.Accent {
    return .from(zui.dbus.look.sample(dark).colors.?);
}

pub const Scene = struct {
    name: []const u8,
    look: theme.Look = .quiet,
    dark: bool = true,
    /// It is RyOS, in these colours.
    own: ?zui.draw.glow.Accent = null,
    keys: history.Keys = .basic,
    /// Null: the mode's designed size.
    size: ?[2]u32 = null,
    scale: zui.draw.Scale = .one,
    /// No history and no sum.
    empty: bool = false,
    run: *const fn (*Play) anyerror!void = idle,
};

pub const scenes = [_]Scene{
    .{ .name = "quiet-dark" },
    .{ .name = "quiet-light", .dark = false },
    // In RyOS, in Pond.
    .{ .name = "ryos", .look = .glow, .own = pond(true) },
    .{ .name = "ryos-light", .look = .glow, .dark = false, .own = pond(false) },
    .{ .name = "ryos-science-light", .look = .glow, .keys = .science, .dark = false, .own = pond(false) },
    .{ .name = "dot-dark", .look = .dot },
    .{ .name = "dot-light", .look = .dot, .dark = false },
    .{ .name = "science-quiet-dark", .keys = .science },
    .{ .name = "science-quiet-light", .keys = .science, .dark = false },
    .{ .name = "science-dot-dark", .keys = .science, .look = .dot },
    .{ .name = "science-dot-light", .keys = .science, .look = .dot, .dark = false },
    .{ .name = "quiet-empty", .empty = true },
    .{ .name = "dot-empty-light", .look = .dot, .dark = false, .empty = true },
    .{ .name = "quiet-hover", .run = hoverKey },
    .{ .name = "quiet-press", .run = pressSeven },
    .{ .name = "dot-press", .look = .dot, .run = pressSeven },
    .{ .name = "dot-press-equals-light", .look = .dot, .dark = false, .run = pressEquals },
    .{ .name = "quiet-equals", .run = equalsMid },
    .{ .name = "quiet-answer", .run = equalsDone },
    .{ .name = "dot-answer", .look = .dot, .run = equalsDone },
    .{ .name = "science-press", .keys = .science, .run = pressSin },
    .{ .name = "science-answer", .keys = .science, .run = science },
    .{ .name = "quiet-error", .run = divideByZero },
    .{ .name = "science-typing", .keys = .science, .run = typing },
    .{ .name = "quiet-switch-hover", .run = hoverSwitch },
    .{ .name = "quiet-switching", .run = switchMid },
    .{ .name = "dot-switching-early", .look = .dot, .run = switchEarly },
    .{ .name = "dot-switching-late", .look = .dot, .run = switchLate },
    .{ .name = "science-closing", .keys = .science, .run = switchBack },
    .{ .name = "quiet-card", .run = openCard },
    .{ .name = "dot-card-light", .look = .dot, .dark = false, .run = openCard },
    .{ .name = "science-card", .keys = .science, .run = openCard },
    .{ .name = "quiet-wipe", .run = clearMid },
    .{ .name = "quiet-undo", .run = clearDone },
    .{ .name = "dot-wipe", .look = .dot, .run = clearMid },
    .{ .name = "dot-undo", .look = .dot, .run = clearDone },
    .{ .name = "dot-undone", .look = .dot, .run = undone },
    .{ .name = "quiet-scrolled", .run = scrolled },
    .{ .name = "quiet-long-sum", .run = longSum },
    .{ .name = "dot-long-sum-light", .look = .dot, .dark = false, .run = longSum },
    .{ .name = "quiet-small", .size = screen.minFor(.basic) },
    .{ .name = "science-small", .keys = .science, .size = screen.minFor(.science) },
    .{ .name = "dot-wide-light", .look = .dot, .dark = false, .size = .{ 980, 620 } },
    .{ .name = "science-wide", .keys = .science, .size = .{ 1280, 760 } },
    .{ .name = "quiet-scale2", .scale = .{ .per120 = 240 } },
    .{ .name = "science-dot-scale2", .keys = .science, .look = .dot, .scale = .{ .per120 = 240 } },
    .{ .name = "science-quiet-light-scale2", .keys = .science, .dark = false, .scale = .{ .per120 = 240 } },
    .{ .name = "card-scale2", .look = .dot, .scale = .{ .per120 = 240 }, .run = openCard },
    .{ .name = "undo-scale2", .scale = .{ .per120 = 240 }, .run = clearDone },
    .{ .name = "science-hover-foot-scale2", .keys = .science, .dark = false, .scale = .{ .per120 = 240 }, .run = hoverClear },
    .{ .name = "glow-dark", .look = .glow },
    .{ .name = "glow-light", .look = .glow, .dark = false },
    .{ .name = "science-glow-dark", .keys = .science, .look = .glow },
    .{ .name = "science-glow-light", .keys = .science, .look = .glow, .dark = false },
    .{ .name = "glow-press", .look = .glow, .run = pressSeven },
    .{ .name = "glow-press-equals", .look = .glow, .run = pressEquals },
    .{ .name = "glow-answer-light", .look = .glow, .dark = false, .run = equalsDone },
    .{ .name = "glow-switching-early", .look = .glow, .run = switchEarly },
    .{ .name = "glow-card", .look = .glow, .run = openCard },
    .{ .name = "glow-card-light", .look = .glow, .dark = false, .run = openCard },
    .{ .name = "glow-wipe", .look = .glow, .run = clearMid },
    .{ .name = "glow-undo", .look = .glow, .run = clearDone },
    .{ .name = "glow-undo-light", .look = .glow, .dark = false, .run = clearDone },
    .{ .name = "glow-rows", .look = .glow, .run = manyRows },
    .{ .name = "glow-rows-back", .look = .glow, .run = rowsBack },
    .{ .name = "glow-rows-back-light", .look = .glow, .dark = false, .run = rowsBack },
    .{ .name = "glow-empty", .look = .glow, .empty = true },
    .{ .name = "glow-small", .look = .glow, .size = screen.minFor(.basic) },
    .{ .name = "glow-wide", .look = .glow, .size = .{ 980, 620 } },
    .{ .name = "glow-scale-1.25", .look = .glow, .scale = .{ .per120 = 150 } },
    .{ .name = "glow-card-scale2", .look = .glow, .scale = .{ .per120 = 240 }, .run = openCard },
    .{ .name = "quiet-copy-hint", .run = hoverAnswer },
    .{ .name = "dot-copied", .look = .dot, .run = copiedAnswer },
    .{ .name = "quiet-copied-light", .dark = false, .run = copiedAnswer },
};

/// One scene being played.
pub const Play = struct {
    h: *Harness,
    app: *screen.App,
    env: screen.Env,
    size: [2]u32,

    fn view(ui: *zui.Ui, p: *Play) void {
        screen.view(ui, p.app, p.env);
    }

    /// One frame. A width the view asks for (the keys changing mode) the window takes, and the
    /// view is built again at it, as the app's loop does with a floating window.
    pub fn frame(p: *Play) !void {
        _ = try p.h.frame(view, p);
        if (p.app.width_asked) |w| {
            p.app.width_asked = null;
            try p.h.resize(.{ @intFromFloat(@round(w)), p.h.size[1] });
            _ = try p.h.frame(view, p);
        }
    }

    /// Frames until nothing moves. While the keys change mode, the window takes each frame's
    /// width (`frame`), 16 ms apart.
    pub fn settle(p: *Play) !void {
        var n: usize = 0;
        while (p.app.widen_base != null) : (n += 1) {
            if (n == 1000) return error.NotSettled;
            p.h.advance(ms(16));
            try p.frame();
        }
        _ = try p.h.settle(view, p);
    }

    /// Runs frames 8 ms apart for `t` ms.
    pub fn wait(p: *Play, t: u64) !void {
        var gone: u64 = 0;
        while (gone < t) : (gone += 8) {
            p.h.advance(ms(8));
            try p.frame();
        }
    }

    /// The person drags the window's edge to width `w`: the window takes it (the compositor's
    /// size stands while they drag), and a frame 8 ms on is built at it.
    pub fn edge(p: *Play, w: u32) !void {
        try p.h.resize(.{ w, p.h.size[1] });
        p.h.advance(ms(8));
        _ = try p.h.frame(view, p);
        try std.testing.expectEqual(@as(?f32, null), p.app.width_asked);
    }

    pub fn geo(p: *Play) screen.Geo {
        return p.app.geo.?;
    }

    /// Clicks key `i` (the order in `screen.keys`) in its middle.
    pub fn key(p: *Play, i: usize) !void {
        const c = p.geo().face(i);
        try p.tap(c.x + c.w / 2, c.y + c.h / 2);
    }

    /// Clicks at (x, y).
    pub fn tap(p: *Play, x: f32, y: f32) !void {
        p.h.move(x, y);
        p.h.press(x, y);
        try p.frame();
        p.h.release(x, y);
        try p.frame();
    }

    /// Types `words` on the keyboard.
    pub fn type_(p: *Play, words: []const u8) !void {
        p.app.paste(words, p.h.ui.time());
        try p.frame();
    }
};

fn idle(_: *Play) !void {}

/// AC, then 7 × 8 typed and worked out, settled: the answer 56 on show.
fn answered(p: *Play) !void {
    try p.key(0);
    try p.type_("7*8=");
    try p.settle();
}

/// The middle of the answer.
fn answerMid(p: *Play) [2]f32 {
    const r = p.app.answer_rect.?;
    return .{ r.x + r.w / 2, r.y + r.h / 2 };
}

/// The pointer on the answer: "Click to copy" under it.
fn hoverAnswer(p: *Play) !void {
    try answered(p);
    const at = answerMid(p);
    p.h.move(at[0], at[1]);
    try p.frame();
    try p.settle();
}

/// What the window does when the view asks for a copy (`Main.copy`): the clipboard takes it.
fn windowCopies(p: *Play) !void {
    if (!p.app.copy_asked) return;
    p.app.copy_asked = false;
    p.app.copied = true;
    try p.frame();
}

/// A click on the answer, 300 ms on: "Copied" under it.
fn copiedAnswer(p: *Play) !void {
    try hoverAnswer(p);
    const at = answerMid(p);
    try p.tap(at[0], at[1]);
    try windowCopies(p);
    try p.wait(300);
}

const k7 = 4;
const k_eq = 19;
/// The first science key (sin).
const sci = screen.key_count - 15;

fn hoverKey(p: *Play) !void {
    const c = p.geo().face(k7);
    p.h.move(c.x + c.w / 2, c.y + c.h / 2);
    try p.frame();
    try p.settle();
}

fn pressSeven(p: *Play) !void {
    const c = p.geo().face(k7);
    p.h.move(c.x + c.w * 0.3, c.y + c.h * 0.4);
    p.h.press(c.x + c.w * 0.3, c.y + c.h * 0.4);
    try p.frame();
    try p.wait(90);
}

fn pressSin(p: *Play) !void {
    const c = p.geo().face(sci);
    p.h.move(c.x + c.w * 0.5, c.y + c.h * 0.5);
    p.h.press(c.x + c.w * 0.5, c.y + c.h * 0.5);
    try p.frame();
    try p.wait(70);
}

fn hoverSwitch(p: *Play) !void {
    const r = p.app.geo.?;
    p.h.move(r.main.x + 16 + 80, 24);
    try p.frame();
    try p.settle();
}

/// Science clicked in the switch, 100 ms on: the pill on its way (the window would be resizing).
fn switchMid(p: *Play) !void {
    const r = p.app.geo.?;
    try p.tap(r.main.x + 16 + 80, 24);
    try p.wait(100);
}

fn switchEarly(p: *Play) !void {
    const r = p.app.geo.?;
    try p.tap(r.main.x + 16 + 80, 24);
    try p.wait(40);
}

fn switchLate(p: *Play) !void {
    const r = p.app.geo.?;
    try p.tap(r.main.x + 16 + 80, 24);
    try p.wait(160);
}

/// From Science, Basic clicked: the science keys on their way out.
fn switchBack(p: *Play) !void {
    const r = p.app.geo.?;
    try p.tap(r.main.x + 16 + 25, 24);
    try p.wait(80);
}

fn pressEquals(p: *Play) !void {
    const c = p.geo().face(k_eq);
    p.h.move(c.x + c.w * 0.6, c.y + c.h * 0.6);
    p.h.press(c.x + c.w * 0.6, c.y + c.h * 0.6);
    try p.frame();
    try p.wait(60);
}

fn equalsMid(p: *Play) !void {
    try p.key(k_eq);
    try p.wait(110);
}

fn equalsDone(p: *Play) !void {
    try p.key(k_eq);
    try p.settle();
}

fn science(p: *Play) !void {
    // AC, then √2 × sin 30 with the keys.
    try p.key(0); // AC
    try p.key(sci + 5); // √
    try p.key(13); // 2
    try p.key(7); // ×
    try p.key(sci); // sin
    try p.key(14); // 3
    try p.key(16); // 0
    try p.settle();
}

fn divideByZero(p: *Play) !void {
    try p.key(0);
    try p.type_("7/0");
    try p.key(k_eq);
    try p.settle();
}

fn typing(p: *Play) !void {
    try p.key(0);
    try p.type_("2^10+sqrt(81)+co");
    try p.settle();
}

fn openCard(p: *Play) !void {
    const b = p.geo().look_btn;
    try p.tap(b.x + b.w / 2, b.y + b.h / 2);
    try p.settle();
}

fn hoverClear(p: *Play) !void {
    const f = p.geo().foot;
    p.h.move(f.right() - 20, f.y + 8 + 13);
    try p.frame();
    try p.settle();
}

fn clear(p: *Play) !void {
    const f = p.geo().foot;
    try p.tap(f.right() - 20, f.y + 8 + 13);
}

fn clearMid(p: *Play) !void {
    try clear(p);
    try p.wait(390);
}

fn clearDone(p: *Play) !void {
    try clear(p);
    try p.wait(1200);
}

fn undone(p: *Play) !void {
    try clearDone(p);
    const b = p.app.undo_btn orelse return error.NoUndo;
    try p.tap(b.x + b.w / 2, b.y + b.h / 2);
    try p.wait(1000);
}

fn scrolled(p: *Play) !void {
    const g = p.geo();
    for (0..30) |i| try p.app.hist.add("3×7", 21 + @as(f64, @floatFromInt(i)), history.nowMs() - 100_000 * @as(i64, @intCast(30 - i)));
    _ = p.app.wheel(g.list.x + 10, g.list.y + 10, 160);
    try p.frame();
}

/// Twelve sums one after the other, as they are worked out: some go on with the last answer.
fn manyRows(p: *Play) !void {
    p.app.hist.clear();
    p.app.opened = history.nowMs();
    try p.key(0);
    for ([_][]const u8{ "90+90=", "60+60=", "60+3=", "60+30=", "+90=", "1499*12=", "-20%=", "12*8=", "7/2=", "340+15%=", "2^10=", "99+1=" }) |sum| {
        try p.type_(sum);
        try p.wait(400);
    }
}
fn rowsBack(p: *Play) !void {
    try manyRows(p);
    const d = p.geo().disp;
    _ = p.app.wheel(d.x + 20, d.y + 60, -48);
    try p.frame();
}

/// Twenty ones added up, too long for the display at its smallest: cut at its left edge, the
/// end in sight.
fn longSum(p: *Play) !void {
    try p.key(0);
    try p.type_("1+1+1+1+1+1+1+1+1+1+1+1+1+1+1+1+1+1+1+1");
    try p.settle();
}

/// AC, then 2 + 3 =, Clear, 4 + 5 =, and Undo.
fn sumAfterClear(p: *Play) !void {
    try p.key(0);
    try p.type_("2+3=");
    try clear(p);
    try p.wait(100);
    try p.type_("4+5=");
    try p.wait(100);
    const b = p.app.undo_btn orelse return error.NoUndo;
    try p.tap(b.x + b.w / 2, b.y + b.h / 2);
    try p.wait(1000);
}

/// Sums over three days, as the prototype seeds them, and a sum being typed.
fn seed(app: *screen.App) !void {
    const now = history.nowMs();
    const day = 86_400_000;
    const sums = [_]struct { []const u8, f64, i64 }{
        .{ "2,400÷3", 800, now - 3 * day },
        .{ "1,499×12", 17988, now - day - 3_000_000 },
        .{ "17,988−20%", 14390.4, now - day - 2_900_000 },
        .{ "√2×sin(30", 0.70710678118654752, now - 900_000 },
        .{ "12×8", 96, now - 400_000 },
        .{ "340+15%", 391, now - 300_000 },
    };
    for (sums) |s| try app.hist.add(s[0], s[1], s[2]);
    _ = engine.typeKeys(&app.saved.calc, "12*8+3");
}

/// Plays `scene` up to its last frame (deinit `h` and `app` after).
pub fn play(gpa: std.mem.Allocator, scene: Scene, h: *Harness, fonts: *const zui.text.Fonts, app: *screen.App) !void {
    try h.init(gpa, .{ .size = scene.size orelse screen.sizeFor(scene.keys), .scale = scene.scale, .fonts = fonts, .format = .argb8888 });
    errdefer h.deinit();
    app.* = .init(gpa);
    errdefer app.deinit();
    if (!scene.empty) try seed(app);
    app.saved.settings.look = scene.look;
    app.saved.settings.keys = scene.keys;
    var p: Play = .{ .h = h, .app = app, .env = .{ .dark = scene.dark, .own = scene.own }, .size = scene.size orelse screen.sizeFor(scene.keys) };
    try p.frame();
    try scene.run(&p);
    try p.frame();
}

/// Writes every scene's last frame to the folder named first (default `tally-shots`).
pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    // `--centre`: how far every label is from its middle, with the desktop's fonts.
    if (args.len > 1 and std.mem.eql(u8, args[1], "--centre")) {
        var fonts: zui.text.Fonts = .{};
        if (fonts_mod.desktop(&fonts, .of(init.minimal.environ))) |_| {} else |_| fonts = fonts_mod.forTests();
        for ([_]u32{ 1, 2 }) |k| {
            std.debug.print("at {d}x:\n", .{k});
            const worst = try @import("centre.zig").report(gpa, &fonts, true, 0, .whole(k));
            std.debug.print("worst offset at {d}x {d:.2} px\n", .{ k, worst });
        }
        return;
    }
    const corners_only = args.len > 1 and std.mem.eql(u8, args[1], "--corners");
    const dir = if (corners_only) (if (args.len > 2) args[2] else "tally-corners") else if (args.len > 1) args[1] else "tally-shots";
    try std.Io.Dir.cwd().createDirPath(io, dir);
    // The pictures take the desktop's fonts, as the window does (Dot's digits in its monospace
    // font); the tests take zui's Inter.
    var fonts: zui.text.Fonts = .{};
    if (fonts_mod.desktop(&fonts, .of(init.minimal.environ))) |_| {} else |_| fonts = fonts_mod.forTests();
    var chrome: Chrome = .{};
    if (corners_only) return corners(gpa, io, dir, &fonts);
    for (scenes) |scene| {
        var h: Harness = undefined;
        var app: screen.App = undefined;
        play(gpa, scene, &h, &fonts, &app) catch |e| {
            std.debug.print("scene {s}: {t}\n", .{ scene.name, e });
            return e;
        };
        defer h.deinit();
        defer app.deinit();
        chrome.cutCorners(h.pixels, h.width, h.height, scene.scale, h.size, &.{zui.draw.DeviceRect.whole(h.width, h.height)});
        const png = try h.png(gpa);
        defer gpa.free(png);
        var name: [128]u8 = undefined;
        const path = try std.fmt.bufPrint(&name, "{s}/{s}.png", .{ dir, scene.name });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = png });
    }
}

/// `--corners DIR`: a few scenes as the window floats, at 1×, 1.25× and 2×, written as
/// DIR/NAME@S.png with the corners cut (clear outside them), to look at the corners; and how near
/// the window's edge what is drawn comes at each corner (`cornerRoom`).
fn corners(gpa: std.mem.Allocator, io: std.Io, dir: []const u8, fonts: *const zui.text.Fonts) !void {
    const names = [_][]const u8{ "dot-light", "quiet-dark", "science-dot-light" };
    const scales = [_]struct { scale: zui.draw.Scale, name: []const u8 }{
        .{ .scale = .one, .name = "1x" },
        .{ .scale = .{ .per120 = 150 }, .name = "1.25x" },
        .{ .scale = .whole(2), .name = "2x" },
    };
    var chrome: Chrome = .{};
    std.debug.print("window corner: radius {d}, exponent {d:.4}\n", .{ chrome.radius, chrome.exponent });
    for (scenes) |base| for (names) |want| {
        if (!std.mem.eql(u8, base.name, want)) continue;
        for (scales) |sc| {
            var scene = base;
            scene.scale = sc.scale;
            var h: Harness = undefined;
            var app: screen.App = undefined;
            try play(gpa, scene, &h, fonts, &app);
            defer h.deinit();
            defer app.deinit();
            // Measured before the corners are cut: the cut would count as drawn.
            const room = cornerRoom(h.pixels, h.width, h.height, chrome.shapeAt(h.size, sc.scale));
            chrome.cutCorners(h.pixels, h.width, h.height, sc.scale, h.size, &.{zui.draw.DeviceRect.whole(h.width, h.height)});
            const png = try h.png(gpa);
            defer gpa.free(png);
            var name: [160]u8 = undefined;
            try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name, "{s}/{s}@{s}.png", .{ dir, scene.name, sc.name }), .data = png });
            for (room.corners, 0..) |c, i| std.debug.print("{s: <18} @{s: <5} {t: <12}: nearest drawn {d:.2} in from the sides, {d:.2} from the edge; least room past the sides' {d:.3} device px\n", .{ scene.name, sc.name, @as(Corner, @fromBackingInt(@intCast(i))), c.side, c.edge, c.margin });
        }
    };
}

/// What is drawn near one of the window's corners: how far in from the window's straight sides
/// the nearest of it is, how near the window's rounded edge it comes, and the least room it has
/// past the room the sides leave it (each drawn pixel's distance to the rounded edge less its
/// distance to the sides; below 0 where the corner comes nearer to it than the sides do). In
/// device pixels; infinite when nothing is drawn near.
pub const Room = struct { side: f64, edge: f64, margin: f64 };

/// `Room` at each corner (`Corner` order) of an uncut frame, `width` × `height` device
/// pixels, for a window of device shape `window`. A pixel is drawn when it differs from the
/// pixels at both of the window's edges level with it, along its row and its column: the
/// background there, whichever area it lies in (the history column's or the keys'). Each counts
/// at its centre.
pub fn cornerRoom(pixels: []const u32, width: usize, height: usize, window: zui.draw.canvas.Shape) struct { corners: [4]Room } {
    var out: [4]Room = undefined;
    const R: f64 = window.r;
    // Only within 4.5 R of a corner can the curve come nearer to a point than the sides do (it
    // lies in the R × R square: the point would need hypot(u − R, v − R) < min(u, v)). Past that,
    // 64 logical px for the report.
    const look: usize = @intFromFloat(@max(@ceil(4.5 * R) + 2, 64 * R / (Chrome{}).radius));
    for (&out, 0..) |*room, k| {
        const at: Corner = @fromBackingInt(@intCast(k));
        const left = at == .top_left or at == .bottom_left;
        const top = at == .top_left or at == .top_right;
        const edge_x = if (left) 0 else width - 1;
        const edge_y = if (top) 0 else height - 1;
        room.* = .{ .side = std.math.inf(f64), .edge = std.math.inf(f64), .margin = std.math.inf(f64) };
        for (0..@min(look, height / 2)) |j| for (0..@min(look, width / 2)) |i| {
            const x = if (left) i else width - 1 - i;
            const y = if (top) j else height - 1 - j;
            const p = pixels[y * width + x];
            if (!drawn(p, pixels[y * width + edge_x]) or !drawn(p, pixels[edge_y * width + x])) continue;
            const px = @as(f64, @floatFromInt(x)) + 0.5;
            const py = @as(f64, @floatFromInt(y)) + 0.5;
            const u = if (left) px - (window.cx - window.hw) else (window.cx + window.hw) - px;
            const v = if (top) py - (window.cy - window.hh) else (window.cy + window.hh) - py;
            const side = @min(u, v);
            room.side = @min(room.side, side);
            if (std.math.hypot(@max(u - R, 0), @max(v - R, 0)) >= side) {
                room.edge = @min(room.edge, side);
                continue;
            }
            const edge = corner.clearance(window, u, v);
            room.edge = @min(room.edge, edge);
            room.margin = @min(room.margin, edge - side);
        };
    }
    return .{ .corners = out };
}

/// Whether `p` is drawn over `back`: a channel more than 8 levels (3 %) off.
fn drawn(p: u32, back: u32) bool {
    var sh: u5 = 0;
    while (true) : (sh += 8) {
        const a: i32 = @intCast(p >> sh & 0xff);
        const b: i32 = @intCast(back >> sh & 0xff);
        if (@abs(a - b) > 8) return true;
        if (sh == 24) return false;
    }
}

fn hoverDeg(p: *Play) !void {
    const f = p.geo().foot;
    p.h.move(f.x + 10, f.y + 8 + 13);
    try p.frame();
    try p.settle();
}

test "the window's corner is the house corner, and comes no nearer to what tally draws than the sides do" {
    // Folio's corner, zui's default.
    const chrome: Chrome = .{};
    try std.testing.expectEqual(@as(f32, 10), chrome.radius);
    try std.testing.expectApproxEqAbs(std.math.pow(f32, 2, 1.25), chrome.exponent, 1e-5);
    // What is drawn nearest each corner: HISTORY at the top left, the last sums at the top right,
    // the foot (Deg, lit under the pointer) and the oldest sums at the bottom left, the = key at
    // the bottom right. In Basic and Science, at their sizes, at the least and wide.
    const fonts = fonts_mod.forTests();
    const plays = [_]Scene{
        .{ .name = "basic", .look = .dot, .dark = false },
        .{ .name = "science", .keys = .science, .look = .dot, .dark = false, .run = hoverDeg },
        .{ .name = "basic-least", .size = screen.minFor(.basic) },
        .{ .name = "science-least", .keys = .science, .size = screen.minFor(.science) },
        .{ .name = "science-at-basic-width", .keys = .science, .size = screen.sizeFor(.basic) },
        .{ .name = "science-wide", .keys = .science, .size = .{ 1280, 760 } },
    };
    // Something is drawn near every corner in some of them, else this would test nothing there
    // (a wide window's last sums sit low, far from the top right).
    var seen: [4]bool = @splat(false);
    for (plays) |base| for ([_]zui.draw.Scale{ .one, .{ .per120 = 150 }, .whole(2) }) |scale| {
        var scene = base;
        scene.scale = scale;
        var h: Harness = undefined;
        var app: screen.App = undefined;
        try play(std.testing.allocator, scene, &h, &fonts, &app);
        defer h.deinit();
        defer app.deinit();
        const room = cornerRoom(h.pixels, h.width, h.height, chrome.shapeAt(h.size, scale));
        for (room.corners, 0..) |c, i| {
            if (c.side < 64 * scale.factor()) seen[i] = true;
            // Up to f64 rounding, the curve leaves at least the room the sides do.
            const ok = c.margin >= -1e-6;
            if (!ok) std.debug.print("{s} at {d}, {t}: {any}\n", .{ scene.name, scale.factor(), @as(Corner, @fromBackingInt(@intCast(i))), c });
            try std.testing.expect(ok);
        }
    };
    try std.testing.expectEqual(@as([4]bool, @splat(true)), seen);
}

test "every scene draws the same in pieces as whole" {
    const fonts = fonts_mod.forTests();
    for (scenes) |scene| {
        var h: Harness = undefined;
        var app: screen.App = undefined;
        play(std.testing.allocator, scene, &h, &fonts, &app) catch |e| {
            std.debug.print("scene {s}: {t}\n", .{ scene.name, e });
            return e;
        };
        h.deinit();
        app.deinit();
    }
}

test "a click on = moves the sum into the history and keeps it" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t", .run = equalsDone }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    const items = app.hist.items();
    try std.testing.expectEqualStrings("12×8+3", items[items.len - 1].sum);
    try std.testing.expectEqual(@as(f64, 99), items[items.len - 1].value);
    try std.testing.expect(app.saved.calc.done);
}

test "Clear empties the history, and Undo brings it all back" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t", .run = clearDone }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    try std.testing.expectEqual(@as(usize, 0), app.hist.items().len);
    try std.testing.expectEqual(@as(usize, 6), app.undo.items().len);
}

test "Undo after Clear puts the cleared sums back before the ones worked out since" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t", .run = sumAfterClear }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    const items = app.hist.items();
    // The six seeded, then 2 + 3, then 4 + 5.
    try std.testing.expectEqual(@as(usize, 8), items.len);
    try std.testing.expectEqualStrings("2,400÷3", items[0].sum);
    try std.testing.expectEqual(@as(f64, 5), items[6].value);
    try std.testing.expectEqual(@as(f64, 9), items[7].value);
    try std.testing.expectEqual(@as(usize, 0), app.undo.items().len);
}

test "a long sum stays out of the history column" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t", .run = longSum }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    // The column's pixels are the same as with nothing typed.
    const g = app.geo.?;
    const with = try std.testing.allocator.dupe(u32, h.pixels);
    defer std.testing.allocator.free(with);
    app.saved.calc = .{};
    var p: Play = .{ .h = &h, .app = &app, .env = .{}, .size = screen.sizeFor(.basic) };
    try p.frame();
    try p.settle();
    // (The display did change.)
    try std.testing.expect(!std.mem.eql(u32, h.pixels, with));
    const col: usize = @intFromFloat(g.tape.w);
    for (0..h.height) |y| {
        const row = y * h.width;
        try std.testing.expectEqualSlices(u32, h.pixels[row..][0..col], with[row..][0..col]);
    }
}

test "the Look button opens its card and closes it again" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t", .run = openCard }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    try std.testing.expect(app.card_open);
    var p: Play = .{ .h = &h, .app = &app, .env = .{}, .size = screen.sizeFor(.basic) };
    const b = p.geo().look_btn;
    try p.tap(b.x + b.w / 2, b.y + b.h / 2);
    try std.testing.expect(!app.card_open);
    try p.settle();
    try p.tap(b.x + b.w / 2, b.y + b.h / 2);
    try std.testing.expect(app.card_open);
}

test "each look can be picked on the card, also a third while two still fade, and Glow's light comes and goes" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t", .run = openCard }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    var p: Play = .{ .h = &h, .app = &app, .env = .{}, .size = screen.sizeFor(.basic) };
    try p.settle();
    try std.testing.expectEqual(@as(usize, 0), app.light.pixels.len);
    h.check_every_frame = true;
    for ([_]theme.Look{ .dot, .glow, .quiet, .glow }) |look| {
        const t = app.tiles[@backingInt(look)];
        try p.tap(t.x + t.w / 2, t.y + t.h / 2);
        try std.testing.expectEqual(look, app.saved.settings.look);
        // The next is picked before this one is all there.
        h.advance(ms(60));
        try p.frame();
    }
    try p.settle();
    try std.testing.expectEqual(theme.palette(.glow, true).bg.premultiplied().pixel(), app.bg.premultiplied().pixel());
    try std.testing.expect(app.light.pixels.len > 0);
    // The desktop turns light: painted anew in the other inks, once.
    const id = app.light.id;
    p.env.dark = false;
    h.ui.refresh();
    try p.frame();
    try p.settle();
    try std.testing.expectEqual(theme.palette(.glow, false).bg.premultiplied().pixel(), app.bg.premultiplied().pixel());
    try std.testing.expect(app.light.id != id);
    // The science keys bring the window wider; the light isn't painted for every width on the way.
    app.setKeys(.science);
    var paintings: u32 = 0;
    var last = app.light.id;
    for (0..40) |_| {
        try p.frame();
        paintings += @intFromBool(app.light.id != last);
        last = app.light.id;
        h.advance(ms(10));
    }
    try std.testing.expect(paintings <= 2);
    const t = app.tiles[@backingInt(theme.Look.quiet)];
    try p.tap(t.x + t.w / 2, t.y + t.h / 2);
    try p.settle();
    try std.testing.expectEqual(theme.palette(.quiet, false).bg.premultiplied().pixel(), app.bg.premultiplied().pixel());
    try std.testing.expectEqual(@as(usize, 0), app.light.pixels.len);
}

test "AC drops the letters typed towards a name" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t", .keys = .science }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    var p: Play = .{ .h = &h, .app = &app, .env = .{}, .size = screen.sizeFor(.science) };
    try p.type_("2+si");
    try std.testing.expectEqual(@as(u8, 2), app.word_len);
    try p.key(0); // AC
    try std.testing.expectEqual(@as(u8, 0), app.word_len);
    try p.type_("n30=");
    try std.testing.expectEqual(@as(?f64, 30), app.saved.calc.value());
    // ⌫ takes a letter back; another key puts in the name the letters make.
    try p.key(0);
    try p.type_("pi");
    try std.testing.expectEqual(@as(u8, 0), app.word_len); // "pi" goes in at once
    try p.type_("+e");
    try std.testing.expectEqual(@as(u8, 1), app.word_len); // "e" may become "exp"
    try p.key(15); // +
    try p.key(13); // 2
    try p.type_("=");
    try std.testing.expectApproxEqRel(std.math.pi + std.math.e + 2, app.saved.calc.value().?, 1e-11);
    try p.key(0);
    try p.type_("ta");
    try p.key(18); // ⌫
    try std.testing.expectEqual(@as(u8, 1), app.word_len);
}

test "a long paste goes in whole, and = at its end works it out" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t" }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    var p: Play = .{ .h = &h, .app = &app, .env = .{}, .size = screen.sizeFor(.basic) };
    try p.key(0);
    var buf: [72]u8 = undefined;
    for (0..36) |i| {
        buf[2 * i] = '1';
        buf[2 * i + 1] = if (i == 35) '=' else '+';
    }
    try p.type_(&buf);
    try std.testing.expect(app.saved.calc.done);
    try std.testing.expectEqual(@as(?f64, 36), app.saved.calc.value());
}

test "pasted numbers in the e form go in whole, and a copied answer pastes back the same" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t" }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    var p: Play = .{ .h = &h, .app = &app, .env = .{}, .size = screen.sizeFor(.basic) };
    for ([_]struct { []const u8, f64 }{
        .{ "1e3=", 1000 },
        .{ "2.5E-3*2=", 0.005 },
        .{ "-1e+2+.5e1=", -95 },
        .{ "2e=", 2 * std.math.e }, // an e with no exponent is Euler's
        .{ "2exp(1)=", 2 * std.math.e },
    }) |case| {
        try p.key(0);
        try p.type_(case[0]);
        try std.testing.expectApproxEqRel(case[1], app.saved.calc.value().?, 1e-11);
    }
    for ([_][]const u8{ "10^300=", "10^-300=", "170!=", "2^-1074=", "1/3=" }) |sum| {
        try p.key(0);
        try p.type_(sum);
        const want = app.saved.calc.value().?;
        var cb: [engine.max_text]u8 = undefined;
        const copied = app.copyText(&cb).?;
        var again: [engine.max_text + 1]u8 = undefined;
        @memcpy(again[0..copied.len], copied);
        again[copied.len] = '=';
        try p.key(0);
        try p.type_(again[0 .. copied.len + 1]);
        try std.testing.expectEqual(want, app.saved.calc.value().?);
    }
}

test "a click on the answer copies it: the line under says how, then Copied, then goes" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t" }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    var p: Play = .{ .h = &h, .app = &app, .env = .{}, .size = screen.sizeFor(.basic) };
    // While the sum is typed there is no answer to click: the line under it is its preview.
    try p.key(0);
    try p.type_("7*8");
    try std.testing.expect(app.answer_rect == null);
    try std.testing.expectEqual(screen.Note.none, app.note);
    try answered(&p);
    const rect = app.answer_rect.?;
    try std.testing.expectEqual(screen.Note.none, app.note);
    // The pointer on it: how to copy it, and the answer stays where it was.
    const at = answerMid(&p);
    h.move(at[0], at[1]);
    try p.frame();
    try std.testing.expectEqual(screen.Note.hint, app.note);
    try std.testing.expectEqual(rect, app.answer_rect.?);
    // A click asks the window for a copy: the number on screen, nothing pressed, no move.
    const before = app.hist.items().len;
    try p.tap(at[0], at[1]);
    try std.testing.expect(app.copy_asked);
    try std.testing.expect(!app.move_asked);
    try std.testing.expectEqual(before, app.hist.items().len);
    var cb: [engine.max_text]u8 = undefined;
    try std.testing.expectEqualStrings("56", app.copyText(&cb).?);
    try windowCopies(&p);
    try std.testing.expectEqual(screen.Note.copied, app.note);
    try std.testing.expectEqual(rect, app.answer_rect.?);
    // It stays 1.5 s, fades, and the hint comes back while the pointer is still there.
    try p.wait(1400);
    try std.testing.expectEqual(screen.Note.copied, app.note);
    try p.wait(400);
    try std.testing.expectEqual(screen.Note.hint, app.note);
    // Off the answer: nothing.
    h.move(at[0], rect.y - 40);
    try p.frame();
    try std.testing.expectEqual(screen.Note.none, app.note);
}

test "a press off the answer's own letters copies nothing; Copied goes with its answer" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t" }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    var p: Play = .{ .h = &h, .app = &app, .env = .{}, .size = screen.sizeFor(.basic) };
    try answered(&p);
    const r = app.answer_rect.?;
    const disp = p.geo().disp;
    // "56" is short and at the right: the display's left part of its line is empty.
    try std.testing.expect(r.x > disp.x + 100);
    // On its line well left of it, and under it on the empty line.
    try p.tap(disp.x + 40, r.y + r.h / 2);
    try p.tap(r.x + r.w / 2, r.bottom() + 8);
    try std.testing.expect(!app.copy_asked);
    // Copied (Ctrl+C), then a key: the answer goes, and so does "Copied", even after = again.
    app.copied = true;
    try p.frame();
    try std.testing.expectEqual(screen.Note.copied, app.note);
    try p.type_("1");
    try std.testing.expectEqual(screen.Note.none, app.note);
    try std.testing.expect(app.copied_at == null);
    // (Looked at 100 ms on: "Copied" would still be up then; after `settle` it would be gone.)
    try p.type_("=");
    try p.wait(100);
    try std.testing.expectEqual(screen.Note.none, app.note);
    // Ctrl+C while a sum is typed: its preview stays, and = later says nothing about it.
    try p.type_("2+2");
    app.copied = true;
    try p.frame();
    try std.testing.expectEqual(screen.Note.none, app.note);
    try p.type_("=");
    try p.wait(100);
    try std.testing.expectEqual(screen.Note.none, app.note);
}

test "the wheel goes back through the last sums, to the first one and no farther, and a new sum is in sight again" {
    var h: Harness = undefined;
    var fonts = fonts_mod.forTests();
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t", .empty = true, .run = manyRows }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    var p: Play = .{ .h = &h, .app = &app, .env = .{}, .size = screen.sizeFor(.basic) };
    const d = p.geo().disp;
    const x = d.x + 20;
    const y = d.y + 60;
    // The newest is the lowest: down has nowhere to go.
    try std.testing.expect(app.rows_max > 0 and !app.wheel(x, y, 48));
    // Over the keys nothing scrolls.
    try std.testing.expect(!app.wheel(x, p.geo().grid.y + 10, -48));
    try std.testing.expect(app.wheel(x, y, -1e6));
    try p.frame();
    try std.testing.expectEqual(app.rows_max, app.rows_scroll);
    try std.testing.expectEqual(0, app.list_scroll);
    try std.testing.expect(!app.wheel(x, y, -48));
    // The first one is whole at the top, under the title bar: a click puts its answer in.
    try p.key(0);
    try p.tap(d.right() - 10, zui.ui.WindowButtons.bar + 8);
    try std.testing.expectEqual(180, app.saved.calc.value().?);
    try p.type_("+1=");
    try p.settle();
    try std.testing.expectEqual(0, app.rows_scroll);
}

test "the wheel stops at the ends without asking for a frame" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t", .empty = true }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    var p: Play = .{ .h = &h, .app = &app, .env = .{}, .size = screen.sizeFor(.basic) };
    const l = p.geo().list;
    // Three sums fit: nothing to scroll.
    for (0..3) |i| try app.hist.add("2+2", 4 + @as(f64, @floatFromInt(i)), history.nowMs());
    try p.frame();
    try std.testing.expectEqual(@as(f32, 0), app.list_max);
    try std.testing.expect(!app.wheel(l.x + 10, l.y + 10, 48));
    try std.testing.expect(!app.wheel(l.x + 10, l.y + 10, -48));
    for (0..30) |i| try app.hist.add("3×7", 21 + @as(f64, @floatFromInt(i)), history.nowMs());
    try p.frame();
    try std.testing.expect(app.wheel(l.x + 10, l.y + 10, 1e6));
    try std.testing.expectEqual(app.list_max, app.list_scroll);
    try std.testing.expect(!app.wheel(l.x + 10, l.y + 10, 48));
    try std.testing.expect(app.wheel(l.x + 10, l.y + 10, -48));
}

test "the switch picks Science and asks the window to widen; Basic hides the science keys again" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t", .run = switchMid }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    try std.testing.expectEqual(history.Keys.science, app.saved.settings.keys);
    // Part of the way: the window has widened some, the keys keep their size, and the science
    // keys are on their way in (not for clicking yet).
    const basic_w = screen.sizeFor(.basic)[0];
    const science_w = screen.sizeFor(.science)[0];
    var g = app.geo.?;
    try std.testing.expect(h.size[0] > basic_w and h.size[0] < science_w);
    try std.testing.expect(g.sci > 0 and g.sci < 1);
    try std.testing.expect(g.shows(sci));
    try std.testing.expectEqual(@as(f32, 48), g.d);
    var p: Play = .{ .h = &h, .app = &app, .env = .{}, .size = h.size };
    try p.settle();
    // There: Science's width, and the keys all their size.
    g = app.geo.?;
    try std.testing.expectEqual(science_w, h.size[0]);
    try std.testing.expectEqual(@as(f32, 1), g.sci);
    try std.testing.expectEqual(@as(f32, 48), g.d);
    try std.testing.expectEqual(@as(?f32, null), app.widen_base);
    // And back: narrower each frame, down to Basic's width, the science keys gone.
    app.setKeys(.basic);
    var last = h.size[0];
    var frames: usize = 0;
    while (frames < 100) : (frames += 1) {
        p.h.advance(ms(16));
        try p.frame();
        try std.testing.expect(h.size[0] <= last);
        try std.testing.expectEqual(@as(f32, 48), app.geo.?.d);
        last = h.size[0];
        if (app.widen_base == null) break;
    }
    try std.testing.expect(frames > 8);
    try std.testing.expectEqual(basic_w, h.size[0]);
    try std.testing.expect(!app.geo.?.shows(sci));
}

test "the window widens from the width it had: a wide Basic window grows by the science keys" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t", .size = .{ 900, 500 } }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    var p: Play = .{ .h = &h, .app = &app, .env = .{}, .size = h.size };
    app.setKeys(.science);
    try p.frame();
    try p.settle();
    try std.testing.expectEqual(@as(u32, 900 + @as(u32, @intFromFloat(screen.Geo.science_extra))), h.size[0]);
    try std.testing.expectEqual(@as(u32, 500), h.size[1]);
    app.setKeys(.basic);
    try p.frame();
    try p.settle();
    try std.testing.expectEqual(@as(u32, 900), h.size[0]);
}

test "dragging the window wide enough opens the science keys, and too narrow closes them" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t" }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    var p: Play = .{ .h = &h, .app = &app, .env = .{}, .size = h.size };
    const eq_right = p.geo().cell(k_eq).right() - @as(f32, @floatFromInt(h.size[0]));

    // Where they would just fit, not yet: an edge held there doesn't flicker them.
    try p.edge(screen.science_fits);
    try std.testing.expectEqual(history.Keys.basic, app.saved.settings.keys);
    // A little wider, they come, and the window keeps the width the hand gave it.
    try p.edge(screen.science_opens);
    try std.testing.expectEqual(history.Keys.science, app.saved.settings.keys);
    try p.settle();
    try std.testing.expectEqual(screen.science_opens, h.size[0]);
    var g = p.geo();
    try std.testing.expectEqual(@as(f32, 1), g.sci);
    try std.testing.expectEqual(@as(f32, 48), g.d);
    try std.testing.expect(!g.going);

    // Back to where they just fit, they stay.
    try p.edge(screen.science_fits);
    try std.testing.expectEqual(history.Keys.science, app.saved.settings.keys);
    // Narrower, they go, sliding out at the left while the rest keep their size and place.
    const narrow = screen.science_fits - 60;
    try p.edge(narrow);
    try std.testing.expectEqual(history.Keys.basic, app.saved.settings.keys);
    var frames: usize = 0;
    while (p.geo().sci > 0) : (frames += 1) {
        if (frames == 100) return error.NotSettled;
        g = p.geo();
        try std.testing.expect(g.going);
        try std.testing.expectEqual(@as(f32, 48), g.d);
        try std.testing.expectEqual(eq_right, g.cell(k_eq).right() - @as(f32, @floatFromInt(h.size[0])));
        h.advance(ms(16));
        try p.frame();
    }
    try std.testing.expect(frames > 8);
    try std.testing.expectEqual(narrow, h.size[0]);
    try std.testing.expect(!p.geo().shows(sci));
    try std.testing.expectEqual(@as(?f32, null), app.widen_base);
}

test "only a width crossing the line opens them: a wide Basic window made wider stays Basic" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t", .size = .{ 900, 500 } }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    var p: Play = .{ .h = &h, .app = &app, .env = .{}, .size = h.size };
    try p.edge(1000);
    try std.testing.expectEqual(history.Keys.basic, app.saved.settings.keys);
    // Made too narrow and wide again (back from maximised, say), they open.
    try p.edge(screen.sizeFor(.basic)[0]);
    try p.edge(1000);
    try std.testing.expectEqual(history.Keys.science, app.saved.settings.keys);
    try p.settle();
    try std.testing.expectEqual(@as(u32, 1000), h.size[0]);
}

test "the keys a click brings don't count as the window crossing the line" {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    var app: screen.App = undefined;
    try play(std.testing.allocator, .{ .name = "t" }, &h, &fonts, &app);
    defer h.deinit();
    defer app.deinit();
    var p: Play = .{ .h = &h, .app = &app, .env = .{}, .size = h.size };
    app.setKeys(.science);
    try p.frame();
    try p.settle();
    try std.testing.expectEqual(screen.sizeFor(.science)[0], h.size[0]);
    app.setKeys(.basic);
    try p.frame();
    try p.settle();
    try std.testing.expectEqual(history.Keys.basic, app.saved.settings.keys);
    try std.testing.expectEqual(screen.sizeFor(.basic)[0], h.size[0]);
}
