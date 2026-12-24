//! The locked screen: every way somebody could see or reach the desktop, one test each. And a lock program that dies,
//! hangs, breaks the rules or isn't ours. Like tests.zig: real messages, no clock and no desktop.

const std = @import("std");
const zui = @import("zui");
const p = zui.wl.protocol;
const more = @import("more");
const testing = std.testing;
const t = @import("tests.zig");
const Desk = t.Desk;
const App = t.App;
const Paper = t.Paper;
const it = @import("input_tests.zig");
const Person = it.Person;
const Hands = it.Hands;
const go = it.go;
const click = it.click;
const wt = @import("window_tests.zig");
const key = wt.key;
const press = wt.press;
const Panel = @import("shell_tests.zig").Panel;
const Shop = @import("card_tests.zig").Shop;
const Card = @import("card.zig").Card;
const spawn = zui.os.spawn;
const sys = zui.os.sys;
const linux = std.os.linux;
const patience = @import("lock.zig").patience;

const Manager = p.ext_session_lock_manager_v1;
const L = p.ext_session_lock_v1;
const S = p.ext_session_lock_surface_v1;

const red = 0xffff0000;
const blue = 0xff0000ff;
/// What stands there without a program.
const ground = 0xff0b0c10;
const letter = 30;
const louder = 115;

/// A program that locks the screen.
const Guard = struct {
    app: App,
    hands: Hands,
    manager: u32,
    id: u32 = 0,
    surface: u32 = 0,
    plate: u32 = 0,
    paper: ?Paper = null,

    /// `ours`: the desktop started it.
    fn init(g: *Guard, d: *Desk, ours: bool) !void {
        g.* = .{ .app = try .init(d), .hands = undefined, .manager = undefined };
        g.app.client.is_lock = ours;
        try g.hands.init(&g.app, 9);
        g.manager = try g.app.bind(Manager, 1);
        try g.hands.forget(d);
    }
    /// Nothing is said to the desktop first: it dies.
    fn deinit(g: *Guard) void {
        if (g.paper) |*x| x.deinit();
        g.hands.deinit();
        g.app.deinit();
    }
    fn die(g: *Guard, d: *Desk) void {
        g.deinit();
        d.turn();
    }

    fn ask(g: *Guard, d: *Desk) !void {
        g.id = try Manager.lock(&g.app.conn, g.manager);
        try g.app.sync(d);
    }
    fn hang(g: *Guard) !void {
        g.surface = try p.wl_compositor.create_surface(&g.app.conn, g.app.compositor);
        g.plate = try L.get_lock_surface(&g.app.conn, g.id, g.surface, g.app.output);
    }
    /// Answers the size it was told, with a picture of it.
    fn draw(g: *Guard, d: *Desk, color: u32) !void {
        const a = &g.app;
        try a.sync(d);
        const told = a.layers.fetchRemove(g.plate) orelse return error.NoConfigure;
        try S.ack_configure(&a.conn, g.plate, told.value.serial);
        if (g.paper) |*x| x.deinit();
        g.paper = null;
        g.paper = try .init(a, told.value.size[0], told.value.size[1], t.argb, color);
        try t.present(a, g.surface, &g.paper.?);
        try a.sync(d);
    }
    /// All of it: asked, covered and heard so.
    fn lock(g: *Guard, d: *Desk, color: u32) !void {
        try g.ask(d);
        try g.hang();
        try g.draw(d, color);
        try g.app.sync(d);
        try testing.expectEqual([2]usize{ 1, 0 }, g.app.locks);
        try testing.expect(!g.app.broken);
    }
    fn open(g: *Guard, d: *Desk) !void {
        try L.unlock_and_destroy(&g.app.conn, g.id);
        try g.app.sync(d);
    }
};

/// Every pixel of the screen is this, but for the mouse pointer: it is drawn by the monitor, not here.
fn expectAll(d: *Desk, color: u32) !void {
    const s = &d.server.screen;
    const pixels = if (s.card) |card| try card.read(testing.allocator) else try testing.allocator.dupe(u32, s.painter.pixels);
    defer testing.allocator.free(pixels);
    for (pixels, 0..) |x, i| if (x != color) {
        std.debug.print("pixel {d}, {d}: {x} instead of {x}\n", .{ i % s.width, i / s.width, x, color });
        return error.TestUnexpectedResult;
    };
}

fn pass(d: *Desk, ms: u32) void {
    d.server.time +%= ms;
    d.turn();
}

/// A desk with a red window over all of it.
const Room = struct {
    d: Desk,
    a: Person,

    fn init(r: *Room, card: ?*Card) !void {
        r.d = try .initWith(testing.allocator, 200, 100, 120, card);
        errdefer r.d.deinit();
        go(&r.d, 50, 50);
        try r.a.init(&r.d, 0, 0, 200, 100, red & 0xffffff);
        try r.a.hands.forget(&r.d);
    }
    fn deinit(r: *Room) void {
        r.a.deinit();
        r.d.deinit();
    }
};

test "the program hears \"locked\" only once its picture is on the screen, and opens it again" {
    for ([_]bool{ false, true }) |with| {
        var r: Room = undefined;
        try r.init(if (with) try Shop.card() else null);
        defer r.deinit();
        const d = &r.d;
        var g: Guard = undefined;
        try g.init(d, false);
        defer g.deinit();
        try g.ask(d);
        // Nothing to cover it with yet: the desktop still stands there, but nobody can reach it.
        try testing.expect(d.server.lock.on and !d.server.lock.covered);
        try testing.expectEqual([2]usize{ 0, 0 }, g.app.locks);
        try expectAll(d, red);
        try r.a.hands.expect(d, "off{d} . nokeys{d}", .{ r.a.win.surface, r.a.win.surface });
        try g.hang();
        try g.app.sync(d);
        try testing.expectEqual([2]i32{ 200, 100 }, g.app.layers.get(g.plate).?.size);

        // Drawn, but not on the screen: not a word yet.
        const a = &g.app;
        const told = a.layers.fetchRemove(g.plate).?.value;
        try S.ack_configure(&a.conn, g.plate, told.serial);
        g.paper = try .init(a, 200, 100, t.argb, blue);
        try t.present(a, g.surface, &g.paper.?);
        try a.conn.flush();
        for (0..8) |_| {
            _ = a.client.work();
            _ = d.server.settle(true);
        }
        if (d.server.screen.card) |card| if (card.fence) |fence| @import("sync.zig").wait(fence, std.time.ns_per_s);
        try a.listen();
        try testing.expect(d.server.lock.covered and !d.server.lock.safe);
        try testing.expectEqual([2]usize{ 0, 0 }, a.locks);
        try a.sync(d);
        try a.sync(d);
        try testing.expectEqual([2]usize{ 1, 0 }, a.locks);
        try expectAll(d, blue);
        try d.checkRedraw();

        try g.hands.forget(d);
        press(d, &.{letter});
        try g.hands.expect(d, "down30 up30", .{});
        try g.open(d);
        try testing.expect(!d.server.lock.on and !a.broken);
        try expectAll(d, red);
        try r.a.app.sync(d);
        try testing.expect(d.server.focus.keys_on.?.id == r.a.win.surface);
        try d.checkRedraw();
        press(d, &.{letter});
        d.turn();
        try testing.expectEqual([2]usize{ 1, 0 }, a.locks);
        try testing.expectEqualStrings("", t.reason_buf[0..t.reason_len]);
    }
}

test "without a picture in time a plain ground covers the desktop" {
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    var g: Guard = undefined;
    try g.init(d, false);
    defer g.deinit();
    try g.ask(d);
    try testing.expectEqual(@as(?u32, patience), d.server.lock.due(d.server.time));
    try testing.expectEqual(@as(?u32, patience), d.server.due(d.server.time));
    pass(d, patience - 1);
    try expectAll(d, red);
    pass(d, 1);
    try testing.expectEqual(null, d.server.lock.due(d.server.time));
    try expectAll(d, ground);
    try g.app.sync(d);
    try testing.expectEqual([2]usize{ 1, 0 }, g.app.locks);
    // What the desktop does now isn't seen, and no picture is made for it.
    r.a.paper.fill(.of(0, 0, 200, 100), 0x00ff00);
    try t.present(&r.a.app, r.a.win.surface, &r.a.paper);
    try r.a.app.sync(d);
    try expectAll(d, ground);
    // The picture comes late, and is seen.
    try g.hang();
    try g.draw(d, blue);
    try expectAll(d, blue);
    // It is half seen through: the ground is behind it, not the desktop.
    g.paper.?.fill(.of(0, 0, 200, 100), 0);
    try t.present(&g.app, g.surface, &g.paper.?);
    try g.app.sync(d);
    try expectAll(d, ground);
    // Its surface goes while it is locked: the ground again.
    try S.destroy(&g.app.conn, g.plate);
    try p.wl_surface.destroy(&g.app.conn, g.surface);
    try g.app.sync(d);
    try expectAll(d, ground);
    try testing.expect(!g.app.broken and d.server.lock.on);
}

test "a program that dies leaves the screen locked, at every step" {
    const When = enum { asked, hung, drawn, locked, over };
    for (std.enums.values(When)) |when| for ([_]bool{ false, true }) |ours| {
        var r: Room = undefined;
        try r.init(null);
        defer r.deinit();
        const d = &r.d;
        const l = &d.server.lock;
        l.own_program = ours;
        if (ours) try testing.expect(l.want(&d.server));
        var g: Guard = undefined;
        try g.init(d, ours);
        if (when == .over) {
            try g.lock(d, blue);
            try L.unlock_and_destroy(&g.app.conn, g.id);
            try g.app.conn.flush();
            // It said so, and ended before anybody read that.
            g.die(d);
            try testing.expect(!l.on);
            try expectAll(d, red);
            continue;
        }
        try g.ask(d);
        if (when != .asked) try g.hang();
        switch (when) {
            .drawn => {
                try g.app.sync(d);
                const told = g.app.layers.fetchRemove(g.plate).?.value;
                try S.ack_configure(&g.app.conn, g.plate, told.serial);
                g.paper = try .init(&g.app, 200, 100, t.argb, blue);
                try t.present(&g.app, g.surface, &g.paper.?);
                try g.app.conn.flush();
            },
            .locked => {
                try g.draw(d, blue);
                try expectAll(d, blue);
            },
            else => {},
        }
        g.die(d);
        try testing.expect(l.on and l.holder == null and l.window == null);
        try testing.expectEqual(ours, l.alone());
        pass(d, patience);
        d.turn();
        try expectAll(d, ground);
        try r.a.hands.forget(d);
        press(d, &.{letter});
        click(d);
        try r.a.hands.expect(d, "", .{});

        // Without a program of ours any other may take over. With one, only that.
        var other: Guard = undefined;
        try other.init(d, false);
        defer other.deinit();
        try other.ask(d);
        try other.app.sync(d);
        try testing.expectEqual([2]usize{ @intFromBool(!ours), @intFromBool(ours) }, other.app.locks);
        if (ours) {
            try testing.expect(l.alone());
            var next: Guard = undefined;
            try next.init(d, true);
            defer next.deinit();
            try next.lock(d, blue);
            try expectAll(d, blue);
            try next.open(d);
        } else try other.open(d);
        try testing.expect(!l.on);
        try expectAll(d, red);
    };
}

test "the mouse reaches nothing but the lock, and what was held is let go" {
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    // A window in the hand, and a menu that is open.
    wt.hold(d, key.meta);
    wt.down(d, 0x110);
    go(d, 70, 50);
    try testing.expect(d.server.focus.drag != null);
    var g: Guard = undefined;
    try g.init(d, false);
    defer g.deinit();
    try g.lock(d, blue);
    try testing.expect(d.server.focus.drag == null);
    const place = wt.windowOf(&r.a).place();
    wt.up(d, 0x110);
    wt.let(d, key.meta);
    try r.a.hands.forget(d);
    try g.hands.forget(d);
    go(d, 20, 20);
    click(d);
    d.server.focus.scroll(0, .{ .source = .wheel, .axes = .{ null, .{ .value = 15, .v120 = 120 } } });
    go(d, 199, 99);
    wt.hold(d, key.meta);
    wt.down(d, 0x110);
    go(d, 100, 20);
    wt.up(d, 0x110);
    wt.let(d, key.meta);
    try r.a.hands.expect(d, "", .{});
    try testing.expectEqual(place, wt.windowOf(&r.a).place());
    try g.hands.forget(d);
    click(d);
    try g.app.sync(d);
    try testing.expect(std.mem.find(u8, g.hands.buf[0..g.hands.len], "press") != null);
}

test "our own keys do nothing while it is locked, but for the volume" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    const v = &d.server;
    var q: Panel = undefined;
    try q.initAs(&d, 5);
    defer q.deinit();
    var a: Person = undefined;
    try a.init(&d, 0, 0, 100, 60, 0);
    defer a.deinit();
    var b: Person = undefined;
    try b.init(&d, 50, 20, 100, 60, 0);
    defer b.deinit();
    var g: Guard = undefined;
    try g.init(&d, false);
    defer g.deinit();
    try g.lock(&d, blue);
    const top = v.activeWindow().?;
    const places = .{ wt.windowOf(&a).place(), wt.windowOf(&b).place() };
    const desk = v.desk;
    try q.app.sync(&d);
    q.len = 0;
    // The app menu, Alt+Tab, close, all windows away, half the screen, another workspace, everything at once.
    press(&d, &.{key.meta});
    press(&d, &.{ key.alt, key.tab });
    press(&d, &.{ key.alt, key.f4 });
    press(&d, &.{ key.meta, key.q });
    press(&d, &.{ key.meta, key.d });
    press(&d, &.{ key.meta, key.left });
    press(&d, &.{ key.meta, key.three });
    press(&d, &.{ key.ctrl, key.alt, key.right });
    for (1..127) |code| for ([_][]const u32{ &.{}, &.{key.meta}, &.{ key.meta, key.shift }, &.{key.alt}, &.{ key.ctrl, key.alt } }) |with| {
        var all: [3]u32 = undefined;
        @memcpy(all[0..with.len], with);
        all[with.len] = @intCast(code);
        if (std.mem.findScalar(u32, with, @intCast(code)) != null) continue;
        // The volume is asked below, and the button on the computer isn't about the desktop.
        if (code >= 113 and code <= 116) continue;
        press(&d, all[0 .. with.len + 1]);
        try g.hands.forget(&d);
    };
    d.rest();
    try q.expect(&d, "", .{});
    try testing.expect(v.activeWindow().? == top and v.desk == desk and v.focus.walking == null and !v.focus.killing);
    try testing.expect(!v.capture.on and v.lock.on);
    try testing.expectEqual(places[0], wt.windowOf(&a).place());
    try testing.expectEqual(places[1], wt.windowOf(&b).place());
    try testing.expectEqual(@as(usize, 0), a.app.closes + b.app.closes);
    press(&d, &.{louder});
    try q.app.sync(&d);
    try testing.expect(std.mem.startsWith(u8, q.buf[0..q.len], "key"));
    // The letters went to the lock, those with Alt too: they belong to its field.
    try g.app.sync(&d);
    try testing.expect(!g.app.broken);
    try expectAll(&d, blue);
}

test "a new window, a menu, a dialog or a panel comes up behind the lock" {
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    var g: Guard = undefined;
    try g.init(d, false);
    defer g.deinit();
    try g.lock(d, blue);
    var b: Person = undefined;
    b.app = try .init(d);
    try b.hands.init(&b.app, 9);
    b.win = try .init(&b.app, d);
    b.paper = try .init(&b.app, 60, 40, t.xrgb, 0x00ff00);
    try b.win.show(&b.app, d, &b.paper);
    defer b.deinit();
    try p.xdg_toplevel.set_fullscreen(&b.app.conn, b.win.toplevel, 0);
    try b.app.sync(d);
    // A layer over everything, which wants all keys.
    const over = @import("layer_tests.zig").Plate;
    const shell = try b.app.bind(p.zwlr_layer_shell_v1, 3);
    var plate: over = try .show(&b.app, d, shell, .{ .level = p.zwlr_layer_shell_v1.Layer.overlay, .size = .{ 200, 100 }, .keys = true });
    defer plate.deinit();
    d.rest();
    try expectAll(d, blue);
    try testing.expect(d.server.focus.keys_on.?.id == g.surface and d.server.focus.keys_on.?.client == g.app.client);
    try b.hands.forget(d);
    press(d, &.{letter});
    click(d);
    try b.hands.expect(d, "", .{});
    try g.open(d);
    d.rest();
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(199, 0));
    try testing.expect(d.server.focus.keys_on.?.client == b.app.client);
}

test "what was copied stays with the desktop" {
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    press(d, &.{letter});
    try r.a.app.sync(d);
    const source = try it.copy(&r.a);
    try r.a.hands.forget(d);
    var g: Guard = undefined;
    try g.init(d, false);
    defer g.deinit();
    try g.lock(d, blue);
    press(d, &.{letter});
    try g.app.sync(d);
    try testing.expectEqual(@as(u32, 0), g.hands.offer);
    try testing.expect(std.mem.find(u8, g.hands.buf[0..g.hands.len], "paste") == null);
    // Nor can it put something there.
    try g.hands.forget(d);
    const own = try p.wl_data_device_manager.create_data_source(&g.app.conn, g.hands.manager);
    try p.wl_data_source.offer(&g.app.conn, own, "text/plain");
    try p.wl_data_device.set_selection(&g.app.conn, g.hands.device, own, g.hands.press);
    try g.hands.expect(d, "cancelled", .{});
    try g.open(d);
    try r.a.app.sync(d);
    try testing.expect(r.a.hands.offer != 0 and source != 0);
}

test "no picture of the desktop is taken while it is locked" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    const v = &d.server;
    var q: Panel = undefined;
    try q.initAs(&d, 5);
    defer q.deinit();
    var a: Person = undefined;
    try a.init(&d, 0, 0, 200, 100, red);
    defer a.deinit();
    const D = more.ryo_desk_v1;
    // One is being taken when it locks.
    try D.capture(&q.app.conn, q.id, D.Way.area);
    try q.app.sync(&d);
    try testing.expect(v.capture.on);
    var g: Guard = undefined;
    try g.init(&d, false);
    defer g.deinit();
    try g.lock(&d, blue);
    try testing.expect(!v.capture.on);
    q.len = 0;
    for ([_]u32{ D.Way.area, D.Way.window, D.Way.screen }) |way| {
        try D.capture(&q.app.conn, q.id, way);
        try D.take(&q.app.conn, q.id);
        try q.app.sync(&d);
        d.rest();
        try testing.expect(!v.capture.on and q.picture == null);
    }
    try expectAll(&d, blue);
    // Nor does the panel end the desktop: what comes after it may be open.
    try D.leave(&q.app.conn, q.id);
    try q.app.sync(&d);
    try testing.expect(!v.leaving);
    try g.open(&d);
    try D.leave(&q.app.conn, q.id);
    try q.app.sync(&d);
    try testing.expect(v.leaving);
}

test "another size, scale or a lost card: the lock covers all of it" {
    for ([_]bool{ false, true }) |with| {
        var r: Room = undefined;
        try r.init(if (with) try Shop.card() else null);
        defer r.deinit();
        const d = &r.d;
        var g: Guard = undefined;
        try g.init(d, false);
        defer g.deinit();
        try g.lock(d, blue);
        try d.reshape(.{ .width = 320, .height = 240, .scale = 120, .mhz = 60_000 });
        d.turn();
        // Its old picture is too small: beside it is the ground, never the desktop.
        try testing.expectEqual(@as(u32, blue), d.at(10, 10));
        try testing.expectEqual(@as(u32, ground), d.at(300, 200));
        try testing.expectEqual(@as(u32, ground), d.at(250, 10));
        try g.draw(d, blue);
        try testing.expect(!g.app.broken);
        try expectAll(d, blue);
        try d.reshape(.{ .width = 160, .height = 120, .scale = 120, .mhz = 60_000 });
        try g.draw(d, blue);
        try expectAll(d, blue);
        if (d.server.screen.card) |card| {
            card.spoil();
            d.server.scene.crashed(&d.server);
            d.server.changed();
            d.turn();
            try expectAll(d, blue);
        }
        try testing.expect(d.server.lock.on and !g.app.broken);
    }
}

test "locked and at once asleep: the first picture afterwards is the locked one" {
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    const v = &d.server;
    v.lock.own_program = true;
    try testing.expect(v.lock.want(v));
    v.rest.sleeps(v);
    d.turn();
    // Nobody sees anything, so it is safe to sleep, with no program there yet.
    try testing.expect(v.lock.safe and v.lock.covered);
    const drawn = v.pictures;
    pass(d, 5 * 60 * 60 * 1000);
    try testing.expectEqual(drawn, v.pictures);
    v.rest.wakes(v);
    d.turn();
    try testing.expect(v.pictures > drawn);
    try expectAll(d, ground);
    var g: Guard = undefined;
    try g.init(d, true);
    defer g.deinit();
    try g.lock(d, blue);
    try expectAll(d, blue);

    // The same from another text screen, and with the monitor off.
    try g.open(d);
    try expectAll(d, red);
    v.rest.elsewhere = true;
    try testing.expect(v.lock.want(v));
    d.turn();
    try testing.expect(v.lock.safe);
    v.rest.elsewhere = false;
    v.changed();
    d.turn();
    try expectAll(d, ground);
}

test "a film keeps the screen on, but not behind the lock" {
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    const c = &r.a.app.conn;
    const inhibit = try r.a.app.bind(more.zwp_idle_inhibit_manager_v1, 1);
    _ = try more.zwp_idle_inhibit_manager_v1.create_inhibitor(c, inhibit, r.a.win.surface);
    d.server.rest.wants = .{ .dark = 1, .sleep = 0 };
    try r.a.app.sync(d);
    pass(d, 10 * 60_000);
    try testing.expect(d.server.rest.state == .awake);
    var g: Guard = undefined;
    try g.init(d, false);
    defer g.deinit();
    try g.lock(d, blue);
    pass(d, 61_000);
    pass(d, 6_000);
    try testing.expect(d.server.rest.dark());
}

test "the login service lets the person in, and the program hears that it is over" {
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    const l = &d.server.lock;
    // Nothing to open.
    l.open(&d.server);
    // No program of ours: the desktop doesn't lock itself, for nobody could open it.
    try testing.expect(!l.want(&d.server) and !l.on);
    var g: Guard = undefined;
    try g.init(d, false);
    defer g.deinit();
    try g.lock(d, blue);
    l.open(&d.server);
    try g.app.sync(d);
    try testing.expectEqual([2]usize{ 1, 1 }, g.app.locks);
    try testing.expect(!l.on);
    try expectAll(d, red);
    // It locks again, by somebody else. What the first one says has no weight any more.
    var h: Guard = undefined;
    try h.init(d, false);
    defer h.deinit();
    try h.lock(d, 0xff00ff00);
    try g.open(d);
    try testing.expect(!g.app.broken and l.on);
    try expectAll(d, 0xff00ff00);

    // One that hasn't heard "locked" yet is refused.
    try h.open(d);
    var k: Guard = undefined;
    try k.init(d, false);
    defer k.deinit();
    try k.ask(d);
    l.open(&d.server);
    try k.app.sync(d);
    try testing.expectEqual([2]usize{ 0, 1 }, k.app.locks);
    try L.destroy(&k.app.conn, k.id);
    try k.app.sync(d);
    try testing.expect(!k.app.broken and !l.on);
}

test "one lock at a time, and it may be taken back before it counts" {
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    const l = &d.server.lock;
    var g: Guard = undefined;
    try g.init(d, false);
    defer g.deinit();
    var h: Guard = undefined;
    try h.init(d, false);
    defer h.deinit();
    try g.ask(d);
    try h.ask(d);
    try testing.expectEqual([2]usize{ 0, 1 }, h.app.locks);
    // The refused one hangs up a picture: nobody sees it.
    try h.hang();
    try h.draw(d, 0xff00ff00);
    try testing.expect(!l.covered and l.window == null);
    try L.destroy(&g.app.conn, g.id);
    try g.app.sync(d);
    try testing.expect(!l.on and !g.app.broken);
    try expectAll(d, red);
    // But not if the desktop itself is to be locked.
    l.own_program = true;
    try testing.expect(l.want(&d.server));
    var own: Guard = undefined;
    try own.init(d, true);
    defer own.deinit();
    try own.ask(d);
    try own.hang();
    try own.app.sync(d);
    // Its picture is there, and in the same breath it gives the lock back: that picture is nobody's.
    const told = own.app.layers.fetchRemove(own.plate).?.value;
    try S.ack_configure(&own.app.conn, own.plate, told.serial);
    own.paper = try .init(&own.app, 200, 100, t.argb, blue);
    try t.present(&own.app, own.surface, &own.paper.?);
    try L.destroy(&own.app.conn, own.id);
    try own.app.sync(d);
    try testing.expect(l.on and l.alone() and l.window == null);
    pass(d, patience);
    try expectAll(d, ground);
    l.open(&d.server);
    // Ours comes only when it is called: by itself it locks nothing.
    var early: Guard = undefined;
    try early.init(d, true);
    defer early.deinit();
    try early.ask(d);
    try testing.expectEqual([2]usize{ 0, 1 }, early.app.locks);
    try testing.expect(!l.on);
}

test "a lock program that breaks a rule is cut off, and that opens nothing" {
    const Bad = enum { destroys, opens_early, twice, has_role, has_picture, no_ack, old_serial, no_picture, first_without, wrong_size };
    for (std.enums.values(Bad)) |bad| {
        var r: Room = undefined;
        try r.init(null);
        defer r.deinit();
        const d = &r.d;
        var g: Guard = undefined;
        try g.init(d, false);
        defer g.deinit();
        const c = &g.app.conn;
        const first = switch (bad) {
            .destroys, .no_picture => false,
            else => true,
        };
        if (first) try g.ask(d) else try g.lock(d, blue);
        const want: []const u8 = switch (bad) {
            .destroys => w: {
                try L.destroy(c, g.id);
                break :w "only unlock_and_destroy";
            },
            .opens_early => w: {
                try L.unlock_and_destroy(c, g.id);
                break :w "never locked";
            },
            .twice => w: {
                try g.hang();
                try g.hang();
                break :w "has a lock surface already";
            },
            .has_role => w: {
                const s = try p.wl_compositor.create_surface(c, g.app.compositor);
                _ = try p.xdg_wm_base.get_xdg_surface(c, g.app.shell, s);
                _ = try L.get_lock_surface(c, g.id, s, g.app.output);
                break :w "already is something else";
            },
            .has_picture => w: {
                const s = try p.wl_compositor.create_surface(c, g.app.compositor);
                g.paper = try .init(&g.app, 10, 10, t.argb, 0);
                try t.present(&g.app, s, &g.paper.?);
                _ = try L.get_lock_surface(c, g.id, s, g.app.output);
                break :w "already has a picture";
            },
            .no_ack => w: {
                try g.hang();
                g.paper = try .init(&g.app, 200, 100, t.argb, 0);
                try t.present(&g.app, g.surface, &g.paper.?);
                break :w "before the first configure was acked";
            },
            .old_serial => w: {
                try g.hang();
                try S.ack_configure(c, g.plate, 987654);
                break :w "was never sent";
            },
            .no_picture => w: {
                try p.wl_surface.attach(c, g.surface, 0, 0, 0);
                try p.wl_surface.commit(c, g.surface);
                break :w "without a picture";
            },
            .first_without => w: {
                try g.hang();
                try g.app.sync(d);
                try S.ack_configure(c, g.plate, g.app.layers.get(g.plate).?.serial);
                try p.wl_surface.commit(c, g.surface);
                break :w "without a picture";
            },
            .wrong_size => w: {
                try g.hang();
                try g.app.sync(d);
                try S.ack_configure(c, g.plate, g.app.layers.get(g.plate).?.serial);
                g.paper = try .init(&g.app, 199, 100, t.argb, 0);
                try t.present(&g.app, g.surface, &g.paper.?);
                break :w "a picture of 199x100";
            },
        };
        try g.app.sync(d);
        d.turn();
        errdefer std.debug.print("{t}: \"{s}\"\n", .{ bad, t.reason_buf[0..t.reason_len] });
        try testing.expect(std.mem.find(u8, t.reason_buf[0..t.reason_len], want) != null);
        try testing.expect(d.server.lock.on and d.server.lock.holder == null);
        pass(d, patience);
        d.turn();
        try expectAll(d, ground);
    }
}

test "our own program is started only while it is locked, killed when it hangs, and started again" {
    const now_ns = std.time.ns_per_s;
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    const v = &d.server;
    // A program that is there and does nothing.
    var dir = testing.tmpDir(.{});
    defer dir.cleanup();
    const file: sys.fd_t = @intCast(try sys.check(linux.openat(dir.dir.handle, "guard", .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o700)));
    try sys.writeAll(file, "#!/bin/sh\nexec sleep 100\n");
    sys.close(file);
    var link: [64]u8 = undefined;
    var buf: [600]u8 = undefined;
    const len = try sys.check(linux.readlink(try std.fmt.bufPrintSentinel(&link, "/proc/self/fd/{d}", .{dir.dir.handle}, 0), &buf, 500));
    @memcpy(buf[len..][0..7], "/guard\x00");
    var q: @import("panel.zig").Panel = .{ .is = .lock, .path = buf[0 .. len + 6 :0], .environ = .empty, .display = "x" };
    v.lock.own_program = true;
    var now: u64 = 100 * now_ns;
    try testing.expectEqual(null, q.work(v, now));
    try testing.expect(q.running == null and q.next(v) == null);
    try testing.expect(v.lock.want(v));
    try testing.expectEqual(null, q.work(v, now));
    const c = v.clients.items[v.clients.items.len - 1];
    try testing.expect(q.running != null and c.is_lock and !c.is_panel);
    try testing.expectEqual(@as(?u64, now + 5 * now_ns), q.next(v));
    now += 5 * now_ns - 1;
    try testing.expectEqual(null, q.work(v, now));
    var fds = [_]linux.pollfd{.{ .fd = q.running.?.fd, .events = linux.POLL.IN, .revents = 0 }};
    try sys.poll(&fds, 20 * std.time.ns_per_ms);
    try testing.expect(fds[0].revents == 0);
    now += 1;
    try testing.expectEqual(null, q.work(v, now));
    try sys.poll(&fds, 5 * now_ns);
    try testing.expect(fds[0].revents != 0);
    const exit = q.ended(now).?;
    try testing.expect(!exit.success());
    // Again, a moment later.
    const again = q.next(v).?;
    try testing.expect(again > now and again <= now + now_ns);
    try testing.expectEqual(null, q.work(v, again));
    try testing.expect(q.running != null);
    spawn.signalGroup(q.running.?.pid, .KILL);
    fds[0].fd = q.running.?.fd;
    try sys.poll(&fds, 5 * now_ns);
    _ = q.ended(again);
    // Opened: nobody is started any more.
    v.lock.open(v);
    try testing.expect(q.next(v) == null);
    try testing.expectEqual(null, q.work(v, again + 60 * now_ns));
    try testing.expect(q.running == null);
}

test "it locks by itself: before sleep, and some minutes after it went dark" {
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    const v = &d.server;
    const l = &v.lock;
    const rest = &v.rest;
    rest.wants = .{ .dark = 1, .sleep = 0 };
    l.wants = .{ .dark = 5 };
    // Without a program that opens it again nothing locks by itself.
    pass(d, 60 * 60_000);
    pass(d, 1);
    try testing.expect(rest.dark() and !l.on);
    try testing.expectEqual(null, rest.due(v));
    rest.sleeps(v);
    try testing.expect(!l.on);
    rest.wakes(v);
    d.turn();

    l.own_program = true;
    pass(d, 65_000);
    try testing.expect(rest.dark() and !l.on);
    try testing.expectEqual(@as(?u32, 5 * 60_000), rest.due(v));
    pass(d, 5 * 60_000 - 1);
    try testing.expect(!l.on);
    // Back in time: nobody has to say who they are.
    rest.stir(v);
    d.turn();
    try testing.expect(!l.on);
    try expectAll(d, red);
    pass(d, 65_000);
    pass(d, 5 * 60_000);
    try testing.expect(l.on and l.covered and l.safe);
    try testing.expectEqual(null, rest.due(v));
    rest.stir(v);
    d.turn();
    try expectAll(d, ground);
    l.open(v);

    // Asked for while it is dark, and somebody comes in the same moment.
    rest.stir(v);
    d.turn();
    l.wants = .{ .dark = null };
    pass(d, 65_000);
    try testing.expect(rest.dark() and l.want(v));
    rest.stir(v);
    d.turn();
    try expectAll(d, ground);
    l.open(v);

    // Never means never, at once means at once.
    l.wants = .{ .dark = null };
    pass(d, 65_000);
    pass(d, 600 * 60_000);
    try testing.expect(rest.dark() and !l.on);
    rest.stir(v);
    d.turn();
    l.wants = .{ .dark = 0 };
    pass(d, 65_000);
    try testing.expect(l.on and l.safe);
    l.open(v);
    rest.stir(v);
    d.turn();

    // It sleeps and is awake again before we drew anything: the first picture is a locked one all the same.
    rest.wants = .{ .dark = 0, .sleep = 0 };
    try expectAll(d, red);
    v.changed();
    rest.sleeps(v);
    rest.wakes(v);
    d.turn();
    try testing.expect(l.on);
    try expectAll(d, ground);
    l.open(v);
    // Also if it had been asked for a moment before.
    try testing.expect(l.want(v) and !l.covered);
    l.wants.sleep = false;
    rest.sleeps(v);
    rest.wakes(v);
    d.turn();
    try expectAll(d, ground);
    l.open(v);
    // Whoever doesn't want that before sleep isn't asked.
    rest.sleeps(v);
    rest.wakes(v);
    d.turn();
    try testing.expect(!l.on);
    try expectAll(d, red);
}

test "Super and L" {
    var r: Room = undefined;
    try r.init(null);
    defer r.deinit();
    const d = &r.d;
    const v = &d.server;
    const l_key = 38;
    try r.a.hands.forget(d);
    // Nothing here locks: the app gets the key.
    press(d, &.{ key.meta, l_key });
    try r.a.app.sync(d);
    try testing.expect(!v.lock.on and std.mem.find(u8, r.a.hands.buf[0..r.a.hands.len], "down38") != null);
    v.lock.own_program = true;
    press(d, &.{l_key});
    try testing.expect(!v.lock.on);
    press(d, &.{ key.meta, l_key });
    try testing.expect(v.lock.on);
    v.lock.open(v);
    v.choose(&.{ .keys = .{ .lock = "Ctrl + Alt + L" }, .lock = .{ .dark = 15, .sleep = false } }, &.{}, 12);
    try testing.expect(v.lock.wants.dark.? == 15 and !v.lock.wants.sleep);
    press(d, &.{ key.meta, l_key });
    try testing.expect(!v.lock.on);
    press(d, &.{ key.ctrl, key.alt, l_key });
    try testing.expect(v.lock.on);
    // What was chosen outlives the lock.
    v.lock.open(v);
    try testing.expect(v.lock.wants.dark.? == 15 and v.lock.own_program);
}

/// Every pixel is this, give or take one of each colour.
fn expectNear(d: *Desk, color: u32) !void {
    const s = &d.server.screen;
    const pixels = if (s.card) |card| try card.read(testing.allocator) else try testing.allocator.dupe(u32, s.painter.pixels);
    defer testing.allocator.free(pixels);
    for (pixels) |x| for ([_]u5{ 0, 8, 16 }) |shift| {
        const off = @as(i32, @intCast(x >> shift & 255)) - @as(i32, @intCast(color >> shift & 255));
        if (@abs(off) > 1) {
            std.debug.print("{x} instead of {x}\n", .{ x, color });
            return error.TestUnexpectedResult;
        }
    };
}

test "its light: two pictures below it, and only a word says how much of the upper one is seen" {
    const O = more.wp_alpha_modifier_surface_v1;
    for ([_]bool{ false, true }) |with| {
        var r: Room = undefined;
        try r.init(if (with) try Shop.card() else null);
        defer r.deinit();
        const d = &r.d;
        var g: Guard = undefined;
        try g.init(d, false);
        defer g.deinit();
        const a = &g.app;
        try g.ask(d);
        try g.hang();
        var papers: [2]Paper = undefined;
        var parts: [2]u32 = undefined;
        for (&papers, &parts, [_]u32{ 0xff200040, 0xffe08000 }) |*paper, *s, color| {
            s.* = try p.wl_compositor.create_surface(&a.conn, a.compositor);
            const part = try p.wl_subcompositor.get_subsurface(&a.conn, a.subcompositor, s.*, g.surface);
            try p.wl_subsurface.place_below(&a.conn, part, g.surface);
            try p.wl_subsurface.set_desync(&a.conn, part);
            paper.* = try .init(a, 200, 100, t.argb, color);
            try t.present(a, s.*, paper);
        }
        defer for (&papers) |*x| x.deinit();
        // The second was put right below the lock surface, so it is the upper of the two.
        const manager = try a.bind(more.wp_alpha_modifier_v1, 1);
        const light = try more.wp_alpha_modifier_v1.get_surface(&a.conn, manager, parts[1]);
        try O.set_multiplier(&a.conn, light, 0);
        try p.wl_surface.commit(&a.conn, parts[1]);
        try g.draw(d, 0);
        try a.sync(d);
        try testing.expectEqual([2]usize{ 1, 0 }, a.locks);
        try expectNear(d, 0xff200040);
        for ([_]struct { u32, u32 }{ .{ 0x80000000, 0xff804020 }, .{ 0x40000000, 0xff502030 }, .{ 0xffffffff, 0xffe08000 } }) |c| {
            const before = d.server.shown_count;
            try O.set_multiplier(&a.conn, light, c[0]);
            try a.sync(d);
            // Said, but it counts with the next commit.
            try testing.expectEqual(before, d.server.shown_count);
            try p.wl_surface.commit(&a.conn, parts[1]);
            try a.sync(d);
            try expectNear(d, c[1]);
            try d.checkRedraw();
        }
        // Without the word it is whole again.
        try O.set_multiplier(&a.conn, light, 0x40000000);
        try p.wl_surface.commit(&a.conn, parts[1]);
        try O.destroy(&a.conn, light);
        try a.sync(d);
        try expectNear(d, 0xff502030);
        try p.wl_surface.commit(&a.conn, parts[1]);
        try a.sync(d);
        try expectNear(d, 0xffe08000);
        // One each, and none for a surface that is gone.
        const again = try more.wp_alpha_modifier_v1.get_surface(&a.conn, manager, parts[1]);
        try p.wl_surface.destroy(&a.conn, parts[1]);
        try a.sync(d);
        try expectNear(d, 0xff200040);
        try testing.expect(!a.broken);
        try O.set_multiplier(&a.conn, again, 5);
        try a.sync(d);
        try testing.expect(std.mem.find(u8, t.reason_buf[0..t.reason_len], "wl_surface is gone") != null);
        try testing.expect(d.server.lock.on);
    }
}

/// Pictures go by, seven thousandths of a second each.
fn frames(d: *Desk, n: usize) void {
    for (0..n) |_| {
        d.server.time +%= 7;
        d.turn();
    }
}

test "opened, its picture fades from the desktop, which is there at once" {
    var r: Room = undefined;
    try r.init(try Shop.card());
    defer r.deinit();
    const d = &r.d;
    const s = &d.server.scene;
    s.style.motion.on = true;
    const middle = [2]i32{ 100, 50 };
    {
        var g: Guard = undefined;
        try g.init(d, false);
        defer g.deinit();
        try g.lock(d, blue);
        try expectAll(d, blue);
        try g.open(d);
        try testing.expect(!d.server.lock.on and s.ghosts.items.len == 1);
        // The hand and the keys find the desktop already.
        try testing.expect(d.server.pick(middle[0], middle[1]).?.surface.client == r.a.app.client);
        press(d, &.{letter});
        try r.a.app.sync(d);
        try testing.expect(std.mem.find(u8, r.a.hands.buf[0..r.a.hands.len], "down30") != null);
        // Less of it with each picture, the same everywhere.
        var last: u32 = 0xff;
        for (0..6) |_| {
            frames(d, 5);
            const now = d.at(middle[0], middle[1]);
            try testing.expect(now & 0xff < last and now >> 16 & 0xff > 0);
            last = now & 0xff;
            try expectAll(d, now);
        }
        d.rest();
        frames(d, 60);
        try testing.expect(s.ghosts.items.len == 0 and !s.moving);
        try expectAll(d, red);
        try d.checkRedraw();
    }
    // Locked again on the way: nothing of the desktop shines through.
    {
        var g: Guard = undefined;
        try g.init(d, false);
        defer g.deinit();
        try g.lock(d, blue);
        try g.open(d);
        frames(d, 8);
        try testing.expect(d.at(middle[0], middle[1]) != red);
        try testing.expect(s.ghosts.items.len == 1);
        var h: Guard = undefined;
        try h.init(d, false);
        defer h.deinit();
        try h.lock(d, 0xff00ff00);
        try expectAll(d, 0xff00ff00);
        // Nobody sees a dark screen, so there is nothing to fade.
        s.ghosts.items[0].shot.deinit();
        s.ghosts.clearRetainingCapacity();
        d.server.rest.state = .dark;
        try testing.expect(d.server.rest.dark());
        try h.open(d);
        try testing.expectEqual(@as(usize, 0), s.ghosts.items.len);
    }
}
