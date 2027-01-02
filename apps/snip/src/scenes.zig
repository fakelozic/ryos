//! The tool without a desktop: a made-up screen, a hand and keys. `zig build shots -- DIR` writes each scene as DIR/NAME.png,
//! to look at without opening a window; the tests play all of them, each picture checked against one drawn whole.

const std = @import("std");
const zui = @import("zui");
const choose = @import("choose.zig");
const fonts_mod = @import("fonts.zig");
const ink = @import("ink.zig");
const look = @import("look.zig");
const moment_mod = @import("moment.zig");
const page_mod = @import("page.zig");
const view_mod = @import("view.zig");
const App = @import("app.zig").App;
const Hand = @import("hand.zig").Hand;
const Moment = moment_mod.Moment;
const Color = zui.draw.Color;
const Harness = zui.ui.testing.Harness;
const Key = zui.input.Key;
const sys = zui.os.sys;

pub const Scene = struct {
    name: []const u8,
    dark: bool = true,
    /// It is RyOS, in Pond.
    ryos: bool = true,
    scale: u32 = 120,
    /// A saved picture of this size instead of the screen.
    page: ?[2]u32 = null,
    way: choose.Way = .area,
    run: *const fn (*Play) anyerror!void,
};

pub const scenes = [_]Scene{
    .{ .name = "begin", .run = nothing },
    .{ .name = "begin-light", .dark = false, .run = nothing },
    .{ .name = "area", .run = area },
    .{ .name = "area-1.25x", .scale = 150, .run = area },
    .{ .name = "area-close", .run = close },
    .{ .name = "pulled", .run = pulled },
    .{ .name = "drawn", .run = drawn },
    .{ .name = "drawn-light", .dark = false, .run = drawn },
    .{ .name = "drawn-2x", .scale = 240, .run = drawn },
    .{ .name = "drawn-elsewhere", .ryos = false, .run = drawn },
    .{ .name = "ring", .run = ring },
    .{ .name = "typing", .run = typing },
    .{ .name = "tool-name", .run = toolName },
    .{ .name = "lost", .run = lost },
    .{ .name = "window", .way = .window, .run = window },
    .{ .name = "screen", .way = .screen, .run = nothing },
    .{ .name = "colour", .way = .colour, .run = colour },
    .{ .name = "page", .page = .{ 900, 500 }, .run = onPage },
    .{ .name = "page-light", .dark = false, .page = .{ 900, 500 }, .run = onPage },
    .{ .name = "page-large", .page = .{ 3000, 2400 }, .run = onPage },
};

pub const units = [2]u32{ 1280, 800 };

pub const Play = struct {
    gpa: std.mem.Allocator,
    h: *Harness,
    app: *App,
    hand: Hand = .{},

    fn draw(ui: *zui.Ui, p: *Play) void {
        p.app.dirty = false;
        view_mod.view(ui, p.app);
    }
    /// Builds and draws what is new, until nothing moves and no name waits to appear.
    pub fn look(p: *Play) !void {
        if (p.app.dirty) p.h.ui.refresh();
        _ = try p.h.frame(draw, p);
        while (true) {
            _ = try p.h.settle(draw, p);
            if (!p.app.dirty) break;
            p.h.ui.refresh();
        }
        p.app.time = p.h.now;
    }
    pub fn move(p: *Play, x: f32, y: f32) !void {
        p.hand.move(p.app, &p.h.ui, x, y, p.h.now);
        try p.look();
    }
    pub fn click(p: *Play, x: f32, y: f32) !void {
        p.hand.press(p.app, &p.h.ui, x, y, p.h.now);
        try p.look();
        p.hand.release(p.app, &p.h.ui, x, y, p.h.now);
        try p.look();
    }
    pub fn right(p: *Play, x: f32, y: f32) !void {
        p.hand.right(p.app, &p.h.ui, x, y, p.h.now);
        try p.look();
    }
    /// From the first place over all others.
    pub fn drag(p: *Play, places: []const [2]f32) !void {
        p.hand.press(p.app, &p.h.ui, places[0][0], places[0][1], p.h.now);
        for (places[1..]) |q| try p.move(q[0], q[1]);
        const last = places[places.len - 1];
        p.hand.release(p.app, &p.h.ui, last[0], last[1], p.h.now);
        try p.look();
    }
    pub fn keyOf(p: *Play, key: Key, mods: zui.input.Mods, words: []const u8) @TypeOf(p.app.key(undefined)) {
        var k: zui.input.KeyEvent = .{ .key = key, .state = .pressed, .mods = mods };
        @memcpy(k.text_buf[0..words.len], words);
        k.text_len = @intCast(words.len);
        return p.app.key(&k);
    }
    pub fn press(p: *Play, key: Key) !void {
        _ = p.keyOf(key, .{}, "");
        try p.look();
    }
    pub fn types(p: *Play, words: []const u8) !void {
        for (words) |*c| _ = p.keyOf(if (c.* == ' ') .space else .a, .{}, c[0..1]);
        try p.look();
    }
};

// ── a made-up screen ─────────────────────────────────────────────────────────────────────────

/// Memory as the window program hands it over, filled by `fill`.
fn picture(width: u32, height: u32) !struct { moment_mod.Picture, sys.fd_t } {
    const fd = try sys.sharedMemory("snip", @as(usize, width) * height * 4);
    errdefer sys.close(fd);
    const own = try sys.check(std.os.linux.dup(fd));
    return .{ try moment_mod.Picture.of(@intCast(own), width, height), fd };
}
fn put(fd: sys.fd_t, pixels: []const u32) !void {
    const bytes = std.mem.sliceAsBytes(pixels);
    const m = try sys.mapShared(fd, bytes.len);
    defer sys.unmap(m);
    @memcpy(m[0..bytes.len], bytes);
}

const desk = [_]choose.Window{
    .{ .number = 1, .place = .of(60, 70, 620, 430), .round = true },
    .{ .number = 2, .place = .of(470, 200, 640, 400), .round = true, .in_use = true },
};

/// Wallpaper and two windows, painted by zui itself.
fn paint(gpa: std.mem.Allocator, fonts: *const zui.text.Fonts, width: u32, height: u32, per: f32, windows: []const choose.Window, alone: ?usize) ![]u32 {
    const px = try gpa.alloc(u32, @as(usize, width) * height);
    errdefer gpa.free(px);
    @memset(px, 0);
    var cache: zui.text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    var renderer: zui.text.Renderer = .{ .fonts = fonts, .cache = &cache };
    var l: zui.draw.List = .init(gpa);
    defer l.deinit();
    const w: f32 = @floatFromInt(width);
    const h: f32 = @floatFromInt(height);
    if (alone == null) for (0..40) |i| {
        const at = @as(f32, @floatFromInt(i)) / 40;
        try l.box(.{ .x = 0, .y = @floor(at * h), .w = w, .h = @ceil(h / 40) + 1 }, .{ .fill = Color.hex(0x2f5f6b).mix(.hex(0xe0a06a), at) }, null);
    };
    for (windows, 0..) |q, i| {
        if (alone != null and alone.? != i) continue;
        const o = [2]f32{ if (alone == null) @as(f32, @floatFromInt(q.place.x0)) * per else 0, if (alone == null) @as(f32, @floatFromInt(q.place.y0)) * per else 0 };
        const r: zui.draw.Rect = .{ .x = o[0], .y = o[1], .w = @as(f32, @floatFromInt(q.place.width())) * per, .h = @as(f32, @floatFromInt(q.place.height())) * per };
        try l.box(r, .{ .radius = 12 * per, .exponent = look.exponent, .fill = if (i == 0) .hex(0xfafbfc) else .hex(0x22262a) }, null);
        for (0..9) |line| {
            const words = [_][]const u8{ "Meeting on Tuesday", "The password is swordfish", "Call the garage before noon", "Ferry leaves at 8:40", "Invoice 2044, paid" };
            _ = try zui.text.render.addText(&l, fonts, .{ .face = fonts_mod.Face.text.id(), .size = 15 * per }, r.x + 28 * per, r.y + (54 + 36 * @as(f32, @floatFromInt(line))) * per, if (i == 0) .hex(0x22282c) else .hex(0xdfe3e6), words[line % words.len], null);
        }
    }
    var c: zui.draw.Canvas = .init(px, width, height, .argb8888, .one);
    zui.draw.replayAll(&c, &l, .{ .background = .transparent, .text = renderer.textRenderer() });
    return px;
}

pub fn momentOf(gpa: std.mem.Allocator, fonts: *const zui.text.Fonts, per120: u32, faces: bool) !Moment {
    var m: Moment = .{ .gpa = gpa };
    errdefer m.deinit();
    const per = @as(f32, @floatFromInt(per120)) / 120;
    m.per120 = per120;
    m.width = units[0] * per120 / 120;
    m.height = units[1] * per120 / 120;
    const all = try paint(gpa, fonts, m.width, m.height, per, &desk, null);
    defer gpa.free(all);
    const got = try picture(m.width, m.height);
    defer sys.close(got[1]);
    try put(got[1], all);
    m.screen = got[0];
    const s: i32 = @intCast(per120);
    m.room = .of(0, 0, @intCast(m.width), @as(i32, @intCast(m.height)) - @divFloor(48 * s, 120));
    for (desk, 0..) |q, i| {
        var w = q;
        const p = q.place;
        w.place = .{ .x0 = @divFloor(p.x0 * s, 120), .y0 = @divFloor(p.y0 * s, 120), .x1 = @divFloor(p.x1 * s, 120), .y1 = @divFloor(p.y1 * s, 120) };
        try m.add(w);
        if (!faces) continue;
        const own = try paint(gpa, fonts, @intCast(w.place.width()), @intCast(w.place.height()), per, &desk, i);
        defer gpa.free(own);
        const f = try picture(@intCast(w.place.width()), @intCast(w.place.height()));
        defer sys.close(f[1]);
        try put(f[1], own);
        m.faces.items[i] = .{ .here = f[0] };
    }
    var arrow: [12 * 12]u32 = @splat(0);
    for (0..12) |y| for (0..y + 1) |x| {
        arrow[y * 12 + x] = 0xffffffff;
    };
    const a = try picture(12, 12);
    defer sys.close(a[1]);
    try put(a[1], &arrow);
    m.pointer = .{ .place = .of(300, 300, 12, 12), .picture = a[0] };
    return m;
}

/// Plays one: `then` sees it at its end.
pub fn play(gpa: std.mem.Allocator, s: *const Scene, check: bool, context: anytype, then: fn (@TypeOf(context), *Play) anyerror!void) !void {
    const fonts = fonts_mod.forTests();
    var h: Harness = undefined;
    try h.init(gpa, .{ .format = if (s.page == null) .argb8888 else .xrgb8888, .size = units, .scale = .{ .per120 = s.scale }, .fonts = &fonts, .check_every_frame = check });
    defer h.deinit();
    var app: App = .init(gpa, &fonts);
    defer app.deinit();
    app.pal = .of(if (s.ryos) zui.dbus.look.sample(s.dark) else .{ .dark = s.dark });
    app.time = h.now;
    var m: ?Moment = null;
    defer if (m) |*q| q.deinit();
    var page: page_mod.Page = undefined;
    defer if (s.page != null) gpa.free(page.pixels);
    if (s.page) |size| {
        const px = try paint(gpa, &fonts, size[0], size[1], @as(f32, @floatFromInt(size[1])) / 620, &desk, null);
        page = .{ .gpa = gpa, .path = try .from("/x.png"), .pixels = px, .ground = .{ .pixels = px, .width = size[0], .height = size[1] }, .done = .{ .fd = -1 } };
        app.open(&page);
    } else {
        m = try momentOf(gpa, &fonts, s.scale, true);
        app.freeze(&m.?, s.way);
    }
    app.sized(.{ units[0], units[1] }, @as(f32, @floatFromInt(s.scale)) / 120);
    var p: Play = .{ .gpa = gpa, .h = &h, .app = &app };
    try p.look();
    try s.run(&p);
    try p.look();
    try then(context, &p);
}

// ── the scenes ───────────────────────────────────────────────────────────────────────────────

fn nothing(_: *Play) !void {}
pub fn area(p: *Play) !void {
    try p.drag(&.{ .{ 300, 160 }, .{ 500, 300 }, .{ 860, 470 } });
}
fn close(p: *Play) !void {
    try area(p);
    _ = p.keyOf(.left_shift, .{ .shift = true }, "");
    try p.move(520, 262);
}
fn pulled(p: *Play) !void {
    try p.move(200, 200);
    p.hand.press(p.app, &p.h.ui, 200, 200, p.h.now);
    try p.move(640, 500);
}
fn window(p: *Play) !void {
    try p.move(120, 120);
}
fn colour(p: *Play) !void {
    try p.move(600, 400);
}
pub fn drawn(p: *Play) !void {
    try area(p);
    try p.press(.b);
    try p.drag(&.{ .{ 490, 246 }, .{ 656, 280 } });
    try p.press(.a);
    try p.drag(&.{ .{ 800, 420 }, .{ 668, 268 } });
    try p.press(.n);
    try p.click(330, 190);
    try p.click(330, 230);
    try p.press(.h);
    try p.drag(&.{ .{ 578, 290 }, .{ 704, 314 } });
    try p.press(.m);
    try p.drag(&.{ .{ 498, 337 }, .{ 600, 339 }, .{ 690, 337 } });
    try p.press(.p);
    try p.drag(&.{ .{ 320, 400 }, .{ 350, 370 }, .{ 380, 410 }, .{ 420, 375 } });
    try p.press(.escape);
    try p.press(.t);
    try p.click(330, 300);
    try p.types("Look here");
    try p.press(.enter);
    try p.press(.b);
    try p.move(1000, 700);
}
fn ring(p: *Play) !void {
    try drawn(p);
    try p.right(560, 400);
    try p.move(560, 356);
}
fn typing(p: *Play) !void {
    try area(p);
    try p.press(.t);
    try p.click(420, 300);
    try p.types("Half a word");
}
fn toolName(p: *Play) !void {
    try area(p);
    const r = p.app.sketch.row(p.app);
    try p.move(r.x + 22, r.y + 20);
}
fn lost(p: *Play) !void {
    try drawn(p);
    for (0..3) |_| try p.press(.escape);
}
fn onPage(p: *Play) !void {
    const r = p.app.sketch.place();
    try p.press(.a);
    try p.drag(&.{ .{ r.x + r.w * 0.3, r.y + r.h * 0.7 }, .{ r.x + r.w * 0.6, r.y + r.h * 0.4 } });
}

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.c_allocator;
    var args = init.args.iterate();
    _ = args.skip();
    const dir = args.next() orelse return error.NoFolder;
    const only = args.next();
    try sys.makePath(dir, 0o755);
    for (&scenes) |*s| {
        if (only) |o| if (std.mem.find(u8, s.name, o) == null) continue;
        const To = struct { dir: []const u8, name: []const u8 };
        try play(gpa, s, false, To{ .dir = dir, .name = s.name }, struct {
            fn f(to: To, p: *Play) anyerror!void {
                var b: [4096]u8 = undefined;
                // The window program shows the screen below it.
                if (p.app.moment) |m| for (p.h.pixels, m.screen.?.pixels()) |*over, below| {
                    var both = [1]u32{below};
                    zui.draw.canvas.overRow(.argb8888, &both, over[0..1]);
                    over.* = both[0];
                };
                const png = try p.h.png(p.gpa);
                defer p.gpa.free(png);
                try zui.os.private_file.replace(try std.fmt.bufPrint(&b, "{s}/{s}.png", .{ to.dir, to.name }), png);
            }
        }.f);
    }
}
