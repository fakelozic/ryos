//! Layers: a panel at an edge, its pop-ups, a lock over everything. Like tests.zig: real messages,
//! no clock and no desktop.

const std = @import("std");
const zui = @import("zui");
const p = zui.wl.protocol;
const testing = std.testing;
const t = @import("tests.zig");
const Desk = t.Desk;
const App = t.App;
const Paper = t.Paper;
const Person = @import("input_tests.zig").Person;
const go = @import("input_tests.zig").go;
const click = @import("input_tests.zig").click;
const wt = @import("window_tests.zig");
const key = wt.key;
const press = wt.press;
const follow = wt.follow;
const windowOf = wt.windowOf;
const Shop = @import("card_tests.zig").Shop;
const Card = @import("card.zig").Card;
const Rect = @import("region.zig").Rect;
const Window = @import("window.zig").Window;

const L = p.zwlr_layer_surface_v1;
const A = L.Anchor;
const Level = p.zwlr_layer_shell_v1.Layer;

/// A layer of an app. Its picture is as large as it was told.
pub const Plate = struct {
    surface: u32,
    id: u32,
    paper: ?Paper = null,
    color: u32,

    pub const What = struct {
        level: u32 = Level.top,
        size: [2]u32 = .{ 0, 0 },
        on: u32 = 0,
        zone: i32 = 0,
        margin: [4]i32 = @splat(0),
        keys: bool = false,
        color: u32 = 0xff0000ff,
    };

    /// Asks for one. It has no size and no picture yet.
    pub fn ask(a: *App, shell: u32, what: What) !Plate {
        return askAs(a, shell, "test", what);
    }

    pub fn askAs(a: *App, shell: u32, name: []const u8, what: What) !Plate {
        const c = &a.conn;
        const s = try p.wl_compositor.create_surface(c, a.compositor);
        const id = try p.zwlr_layer_shell_v1.get_layer_surface(c, shell, s, 0, what.level, name);
        const q: Plate = .{ .surface = s, .id = id, .color = what.color };
        try q.set(a, what);
        try p.wl_surface.commit(c, s);
        return q;
    }

    pub fn set(q: *const Plate, a: *App, what: What) !void {
        const c = &a.conn;
        try L.set_size(c, q.id, what.size[0], what.size[1]);
        try L.set_anchor(c, q.id, what.on);
        try L.set_exclusive_zone(c, q.id, what.zone);
        try L.set_margin(c, q.id, what.margin[0], what.margin[1], what.margin[2], what.margin[3]);
        try L.set_keyboard_interactivity(c, q.id, @intFromBool(what.keys));
    }

    /// Answers the size it was told, with a picture of it.
    pub fn draw(q: *Plate, a: *App, d: *Desk) !void {
        try a.sync(d);
        const told = a.layers.fetchRemove(q.id) orelse return error.NoConfigure;
        try L.ack_configure(&a.conn, q.id, told.value.serial);
        if (q.paper) |*old| old.deinit();
        q.paper = null;
        q.paper = try .init(a, told.value.size[0], told.value.size[1], t.argb, q.color);
        try t.present(a, q.surface, &q.paper.?);
        try a.sync(d);
        try testing.expect(!a.broken);
    }

    pub fn show(a: *App, d: *Desk, shell: u32, what: What) !Plate {
        var q = try ask(a, shell, what);
        try q.draw(a, d);
        return q;
    }

    pub fn close(q: *Plate, a: *App, d: *Desk) !void {
        try L.destroy(&a.conn, q.id);
        try p.wl_surface.destroy(&a.conn, q.surface);
        try a.sync(d);
        q.deinit();
    }

    pub fn deinit(q: *Plate) void {
        if (q.paper) |*x| x.deinit();
        q.paper = null;
    }

    pub fn window(q: *const Plate, a: *const App) *Window {
        return a.client.conn.get(q.id).?.data.surface.window.?;
    }
};

const panel: Plate.What = .{ .size = .{ 0, 40 }, .on = A.left | A.right | A.bottom, .zone = 40 };

/// A desk with a panel of 40 units at the bottom, and a window.
const Room = struct {
    d: Desk,
    a: App,
    shell: u32,
    bar: Plate,
    k: Person,

    fn init(r: *Room, card: ?*Card) !void {
        r.d = try .initWith(testing.allocator, 1000, 600, 120, card);
        r.a = try .init(&r.d);
        r.shell = try r.a.bind(p.zwlr_layer_shell_v1, 3);
        r.bar = try .show(&r.a, &r.d, r.shell, panel);
        try r.k.init(&r.d, 100, 100, 300, 200, 0x00ff00);
    }

    fn deinit(r: *Room) void {
        r.k.deinit();
        r.bar.deinit();
        r.a.deinit();
        r.d.deinit();
    }
};

test "a panel takes its edge, and windows fill what is left" {
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    try testing.expectEqual(Rect.of(0, 560, 1000, 40), r.bar.window(&r.a).place());
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(500, 560));
    try testing.expectEqual(@as(u32, t.background), d.at(500, 559));
    try testing.expectEqual(Rect.of(0, 0, 1000, 560), d.server.work());

    try p.xdg_toplevel.set_maximized(&r.k.app.conn, r.k.win.toplevel);
    try follow(&r.k, d);
    try wt.expectPlace(&r.k, 0, 0, 1000, 560);

    // It moves to the top: the window follows, without being asked again.
    try r.bar.set(&r.a, .{ .size = .{ 0, 30 }, .on = A.left | A.right | A.top, .zone = 30 });
    try p.wl_surface.commit(&r.a.conn, r.bar.surface);
    try r.bar.draw(&r.a, d);
    try testing.expectEqual(Rect.of(0, 0, 1000, 30), r.bar.window(&r.a).place());
    try follow(&r.k, d);
    try wt.expectPlace(&r.k, 0, 30, 1000, 570);

    // Halves too.
    try p.xdg_toplevel.unset_maximized(&r.k.app.conn, r.k.win.toplevel);
    try follow(&r.k, d);
    press(d, &.{ key.meta, key.left });
    try follow(&r.k, d);
    try wt.expectPlace(&r.k, 0, 30, 500, 570);
    try d.checkRedraw();

    // Without the panel they get everything.
    try r.bar.close(&r.a, d);
    try testing.expectEqual(Rect.of(0, 0, 1000, 600), d.server.work());
    try follow(&r.k, d);
    try wt.expectPlace(&r.k, 0, 0, 500, 600);
    try d.checkRedraw();
}

test "a pop-up hangs above the panel, and no layer takes the whole screen away" {
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    var pop: Plate = try .show(&r.a, d, r.shell, .{ .size = .{ 200, 100 }, .on = A.right | A.bottom, .margin = .{ 0, 8, 8, 0 }, .color = 0xffff00ff });
    try testing.expectEqual(Rect.of(792, 452, 200, 100), pop.window(&r.a).place());
    try testing.expectEqual(@as(u32, 0xffff00ff), d.at(800, 460));
    // It takes no room.
    try testing.expectEqual(Rect.of(0, 0, 1000, 560), d.server.work());
    // A second panel comes later: the pop-up makes room, though it was there first.
    var second: Plate = try .show(&r.a, d, r.shell, .{ .size = .{ 0, 20 }, .on = A.left | A.right | A.bottom, .zone = 20 });
    try testing.expectEqual(Rect.of(0, 540, 1000, 20), second.window(&r.a).place());
    try testing.expectEqual(Rect.of(792, 432, 200, 100), pop.window(&r.a).place());
    try second.close(&r.a, d);
    try testing.expectEqual(Rect.of(792, 452, 200, 100), pop.window(&r.a).place());
    // From edge to edge of what is free, and of the whole screen.
    var free: Plate = try .show(&r.a, d, r.shell, .{ .on = A.left | A.right | A.top | A.bottom, .color = 0xff777777 });
    try testing.expectEqual(Rect.of(0, 0, 1000, 560), free.window(&r.a).place());
    var all: Plate = try .show(&r.a, d, r.shell, .{ .level = Level.background, .on = A.left | A.right | A.top | A.bottom, .zone = -1, .color = 0xff333333 });
    try testing.expectEqual(Rect.of(0, 0, 1000, 600), all.window(&r.a).place());
    try free.close(&r.a, d);
    // The desktop picture lies below the window.
    try testing.expectEqual(@as(u32, 0xff333333), d.at(50, 50));
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(150, 150));

    var greedy: Plate = try .show(&r.a, d, r.shell, .{ .size = .{ 0, 100 }, .on = A.left | A.right | A.top, .zone = 5000 });
    try testing.expectEqual(Rect.of(0, 0, 1000, 560), d.server.work());
    try greedy.close(&r.a, d);
    try all.close(&r.a, d);
    try pop.close(&r.a, d);
    try testing.expectEqual(@as(usize, 1), d.server.layers.items.len);
    try d.checkRedraw();
}

test "clicks go to what lies on top" {
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    const v = &d.server;
    // The window hangs half behind the panel.
    windowOf(&r.k).y = 500;
    v.changed();
    d.turn();
    const bar = r.bar.window(&r.a).surface;
    const win = windowOf(&r.k).surface;
    try testing.expectEqual(win, v.pick(150, 550).?.surface);
    try testing.expectEqual(bar, v.pick(150, 570).?.surface);
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(150, 570));

    var below: Plate = try .show(&r.a, d, r.shell, .{ .level = Level.bottom, .size = .{ 300, 300 }, .on = A.left | A.top, .margin = .{ 200, 0, 0, 100 }, .color = 0xff333333 });
    try testing.expectEqual(win, v.pick(150, 510).?.surface);
    try testing.expectEqual(below.window(&r.a).surface, v.pick(150, 450).?.surface);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(150, 510));
    // A click on a layer leaves the window in use.
    go(d, 150, 570);
    click(d);
    d.turn();
    try testing.expectEqual(@as(?*Window, windowOf(&r.k)), v.activeWindow());
    // Changes of level count with the commit.
    try L.set_layer(&r.a.conn, below.id, Level.overlay);
    try r.a.sync(d);
    try testing.expectEqual(win, v.pick(150, 495 + 10).?.surface);
    try p.wl_surface.commit(&r.a.conn, below.surface);
    try r.a.sync(d);
    try testing.expectEqual(below.window(&r.a).surface, v.pick(150, 490).?.surface);
    try testing.expectEqual(@as(u32, 0xff333333), d.at(150, 490));
    try d.checkRedraw();
    try below.close(&r.a, d);
}

test "a film hides the panel, but nothing that lies over everything" {
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    var note: Plate = try .show(&r.a, d, r.shell, .{ .level = Level.overlay, .size = .{ 100, 50 }, .on = A.right | A.top, .color = 0xffff00ff });
    try p.xdg_toplevel.set_fullscreen(&r.k.app.conn, r.k.win.toplevel, 0);
    try follow(&r.k, d);
    try wt.expectPlace(&r.k, 0, 0, 1000, 600);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(500, 580));
    try testing.expectEqual(@as(u32, 0xffff00ff), d.at(950, 20));
    try testing.expectEqual(windowOf(&r.k).surface, d.server.pick(500, 580).?.surface);
    try testing.expectEqual(note.window(&r.a).surface, d.server.pick(950, 20).?.surface);
    // Another window in front of the film: the panel is back.
    var other: Person = undefined;
    try other.init(d, 300, 300, 100, 100, 0xff0000);
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(500, 580));
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(500, 500));
    try d.checkRedraw();
    other.deinit();
    d.turn();
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(500, 580));
    try note.close(&r.a, d);
}

test "a layer that wants the keys has them, and then the window again" {
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    const v = &d.server;
    try testing.expectEqual(@as(?*@import("surface.zig").Surface, windowOf(&r.k).surface), v.focus.keys_on);
    var pop: Plate = try .show(&r.a, d, r.shell, .{ .size = .{ 200, 100 }, .on = A.bottom, .keys = true });
    try testing.expectEqual(@as(?*@import("surface.zig").Surface, pop.window(&r.a).surface), v.focus.keys_on);
    // The window stays the one in use, and says so in its title bar.
    try testing.expect(windowOf(&r.k).active);
    // One below the windows gets none.
    var under: Plate = try .show(&r.a, d, r.shell, .{ .level = Level.bottom, .size = .{ 200, 100 }, .keys = true });
    try testing.expectEqual(@as(?*@import("surface.zig").Surface, pop.window(&r.a).surface), v.focus.keys_on);
    // A newer one of a lower level doesn't take them away.
    var lock: Plate = try .show(&r.a, d, r.shell, .{ .level = Level.overlay, .size = .{ 200, 100 }, .keys = true });
    var late: Plate = try .show(&r.a, d, r.shell, .{ .size = .{ 200, 100 }, .keys = true });
    try testing.expectEqual(@as(?*@import("surface.zig").Surface, lock.window(&r.a).surface), v.focus.keys_on);
    try lock.close(&r.a, d);
    try testing.expectEqual(@as(?*@import("surface.zig").Surface, late.window(&r.a).surface), v.focus.keys_on);
    try late.close(&r.a, d);
    try pop.close(&r.a, d);
    try testing.expectEqual(@as(?*@import("surface.zig").Surface, windowOf(&r.k).surface), v.focus.keys_on);
    try under.close(&r.a, d);
}

test "a layer hides without a picture and comes again" {
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    const c = &r.a.conn;
    try p.wl_surface.attach(c, r.bar.surface, 0, 0, 0);
    try p.wl_surface.commit(c, r.bar.surface);
    try r.a.sync(d);
    try testing.expectEqual(@as(usize, 0), d.server.layers.items.len);
    try testing.expectEqual(Rect.of(0, 0, 1000, 600), d.server.work());
    try testing.expectEqual(@as(u32, t.background), d.at(500, 580));
    try p.wl_surface.commit(c, r.bar.surface);
    try r.bar.draw(&r.a, d);
    try testing.expectEqual(Rect.of(0, 0, 1000, 560), d.server.work());
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(500, 580));
    // Its program dies.
    r.bar.deinit();
    r.a.deinit();
    d.turn();
    try testing.expectEqual(@as(usize, 0), d.server.layers.items.len);
    try testing.expectEqual(Rect.of(0, 0, 1000, 600), d.server.work());
    r.a = try .init(d);
}

test "layers that break the rules are told" {
    const Case = struct { []const u8, *const fn (*App, u32, *Desk) anyerror!void };
    const cases = [_]Case{
        .{ "already is something else", struct {
            fn f(a: *App, shell: u32, d: *Desk) !void {
                const w: t.Win = try .init(a, d);
                _ = try p.zwlr_layer_shell_v1.get_layer_surface(&a.conn, shell, w.surface, 0, 2, "x");
            }
        }.f },
        .{ "already has a picture", struct {
            fn f(a: *App, shell: u32, _: *Desk) !void {
                const s = try p.wl_compositor.create_surface(&a.conn, a.compositor);
                var paper: Paper = try .init(a, 4, 4, t.xrgb, 0);
                defer paper.deinit();
                try t.present(a, s, &paper);
                _ = try p.zwlr_layer_shell_v1.get_layer_surface(&a.conn, shell, s, 0, 2, "x");
            }
        }.f },
        .{ "layer 4", struct {
            fn f(a: *App, shell: u32, _: *Desk) !void {
                _ = try Plate.ask(a, shell, .{ .level = 4, .size = .{ 10, 10 } });
            }
        }.f },
        .{ "hangs on one edge only", struct {
            fn f(a: *App, shell: u32, _: *Desk) !void {
                _ = try Plate.ask(a, shell, .{ .size = .{ 0, 10 }, .on = A.left });
            }
        }.f },
        .{ "anchor 16", struct {
            fn f(a: *App, shell: u32, _: *Desk) !void {
                _ = try Plate.ask(a, shell, .{ .size = .{ 10, 10 }, .on = 16 });
            }
        }.f },
        .{ "before the first configure", struct {
            fn f(a: *App, shell: u32, _: *Desk) !void {
                const q = try Plate.ask(a, shell, .{ .size = .{ 10, 10 } });
                var paper: Paper = try .init(a, 4, 4, t.xrgb, 0);
                defer paper.deinit();
                try t.present(a, q.surface, &paper);
            }
        }.f },
        .{ "was never sent", struct {
            fn f(a: *App, shell: u32, d: *Desk) !void {
                const q = try Plate.ask(a, shell, .{ .size = .{ 10, 10 } });
                try a.sync(d);
                try L.ack_configure(&a.conn, q.id, 999999);
            }
        }.f },
        .{ "interactivity 7", struct {
            fn f(a: *App, shell: u32, _: *Desk) !void {
                const q = try Plate.ask(a, shell, .{ .size = .{ 10, 10 } });
                try L.set_keyboard_interactivity(&a.conn, q.id, 7);
            }
        }.f },
        .{ "a size of", struct {
            fn f(a: *App, shell: u32, _: *Desk) !void {
                _ = try Plate.ask(a, shell, .{ .size = .{ 1 << 31, 10 } });
            }
        }.f },
    };
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    for (cases) |case| {
        var a: App = try .init(&d);
        defer a.deinit();
        const shell = try a.bind(p.zwlr_layer_shell_v1, 3);
        t.reason_len = 0;
        try case[1](&a, shell, &d);
        try a.sync(&d);
        testing.expect(std.mem.find(u8, t.reason_buf[0..t.reason_len], case[0]) != null) catch |err| {
            std.debug.print("wanted \"{s}\", got \"{s}\"\n", .{ case[0], t.reason_buf[0..t.reason_len] });
            return err;
        };
        try testing.expectEqual(@as(usize, 0), d.server.clients.items.len);
        try testing.expectEqual(@as(usize, 0), d.server.layers.items.len);
    }
}

/// Time goes by, picture by picture.
fn wait(d: *Desk, millis: u64) void {
    const until = d.now + millis * std.time.ns_per_ms;
    while (d.now < until) {
        d.now += 7 * std.time.ns_per_ms;
        d.server.scene.now = d.now;
        d.server.time = @truncate(d.now / std.time.ns_per_ms);
        _ = d.server.settle(true);
        d.server.shown(d.now);
    }
}

fn motion(card: *Card) !void {
    var r: Room = undefined;
    try r.init(card);
    defer r.deinit();
    const d = &r.d;
    d.dress();
    d.rest();
    try d.checkRedraw();
    try d.checkCard(3);
    const bare = d.at(850, 500);
    var pop: Plate = try .show(&r.a, d, r.shell, .{ .size = .{ 200, 100 }, .on = A.right | A.bottom, .margin = .{ 0, 8, 8, 0 }, .color = 0xffff00ff });
    // On its way: neither gone nor there.
    wait(d, 30);
    const half = d.at(850, 500);
    try testing.expect(half != bare and half != 0xffff00ff);
    try testing.expect(d.server.scene.moving);
    d.rest();
    try testing.expectEqual(@as(u32, 0xffff00ff), d.at(850, 500));
    try testing.expectEqual(Rect.of(792, 452, 200, 100), pop.window(&r.a).place());
    try d.checkRedraw();
    try d.checkCard(3);
    try pop.close(&r.a, d);
    // It is gone for the hand, and still goes for the eye.
    try testing.expectEqual(@as(usize, 1), d.server.scene.ghosts.items.len);
    wait(d, 30);
    const leaving = d.at(850, 500);
    try testing.expect(leaving != bare and leaving != 0xffff00ff);
    d.rest();
    wait(d, 300);
    try testing.expectEqual(@as(usize, 0), d.server.scene.ghosts.items.len);
    try testing.expectEqual(bare, d.at(850, 500));
    // One over the panel goes over the panel.
    const under = d.at(500, 590);
    pop = try .show(&r.a, d, r.shell, .{ .level = Level.overlay, .size = .{ 200, 100 }, .on = A.bottom, .margin = .{ 0, 0, -40, 0 }, .color = 0xffff00ff });
    d.rest();
    try testing.expectEqual(@as(u32, 0xffff00ff), d.at(500, 580));
    try pop.close(&r.a, d);
    wait(d, 30);
    try testing.expect(d.at(500, 580) != under and d.at(500, 580) != 0xffff00ff);
    d.rest();
    try testing.expectEqual(under, d.at(500, 580));
    // Opened and closed at once, over and over.
    for (0..12) |_| {
        pop = try .show(&r.a, d, r.shell, .{ .size = .{ 200, 100 }, .on = A.right | A.bottom });
        wait(d, 20);
        try pop.close(&r.a, d);
    }
    d.rest();
    wait(d, 300);
    try testing.expectEqual(@as(usize, 0), d.server.scene.ghosts.items.len);
    try d.checkRedraw();
    try r.bar.close(&r.a, d);
    try testing.expectEqual(@as(usize, 0), d.server.scene.ghosts.items.len);
    r.bar = try .show(&r.a, d, r.shell, panel);
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(500, 562));
}

test "pop-ups come and go softly, the panel is just there" {
    try motion(try Shop.card());
}
