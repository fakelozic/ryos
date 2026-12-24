//! The title bars, the desktop, the windows to choose from, and how it all moves. With the clock in
//! the test's hands, so each moment of a motion can be looked at.

const std = @import("std");
const zui = @import("zui");
const p = zui.wl.protocol;
const testing = std.testing;
const build_options = @import("build_options");
const t = @import("tests.zig");
const Desk = t.Desk;
const App = t.App;
const Win = t.Win;
const Paper = t.Paper;
const Person = @import("input_tests.zig").Person;
const go = @import("input_tests.zig").go;
const wt = @import("window_tests.zig");
const key = wt.key;
const press = wt.press;
const follow = wt.follow;
const windowOf = wt.windowOf;
const Shop = @import("card_tests.zig").Shop;
const Card = @import("card.zig").Card;
const Rect = @import("region.zig").Rect;
const trim = @import("trim.zig");
const Window = @import("window.zig").Window;
const Choices = @import("choices.zig").Choices;
const scene_mod = @import("scene.zig");

const left = 0x110;
const Deco = p.zxdg_toplevel_decoration_v1;

/// A screen with everything switched on.
fn lively(w: u32, h: u32, scale: u32, card: ?*Card) !Desk {
    var d: Desk = try .initWith(testing.allocator, w, h, scale, card);
    d.dress();
    return d;
}

/// Time goes by, picture by picture. Says how many were drawn.
fn wait(d: *Desk, millis: u64) usize {
    var drawn: usize = 0;
    const until = d.now + millis * std.time.ns_per_ms;
    while (d.now < until) {
        d.now += 7 * std.time.ns_per_ms;
        d.server.scene.now = d.now;
        d.server.time = @truncate(d.now / std.time.ns_per_ms);
        if (d.server.settle(true)) drawn += 1;
        d.server.shown(d.now);
    }
    return drawn;
}

/// The app wants a title bar from us, and gets one.
pub fn frame(k: *Person, d: *Desk) !void {
    const manager = try k.app.bind(p.zxdg_decoration_manager_v1, 1);
    const deco = try p.zxdg_decoration_manager_v1.get_toplevel_decoration(&k.app.conn, manager, k.win.toplevel);
    try Deco.set_mode(&k.app.conn, deco, Deco.Mode.server_side);
    try p.xdg_toplevel.set_title(&k.app.conn, k.win.toplevel, "A window");
    try follow(k, d);
}

/// All is at its place, nothing moves, and nobody draws for nothing.
fn expectRest(d: *Desk) !void {
    _ = wait(d, 3000);
    try testing.expectEqual(@as(usize, 0), wait(d, 100));
    try testing.expect(d.server.screen.pace.resting() and !d.server.scene.moving);
    try testing.expectEqual(@as(usize, 0), d.server.scene.ghosts.items.len);
    if (d.server.screen.card) |card| try testing.expectEqual(d.server.scene.faces.items.len, card.shots);
}

/// The brightness of a pixel's green, which windows in these tests have and the desktop hardly.
fn green(d: *Desk, x: usize, y: usize) u32 {
    return d.at(x, y) >> 8 & 0xff;
}

fn middleOf(k: *const Person, b: trim.Button) [2]f64 {
    const w = windowOf(k);
    const r = w.place();
    const at = trim.buttonAt(b, r.width(), w.bar(), true).?;
    return .{ @floatFromInt(r.x0 + at.x0 + @divFloor(at.width(), 2)), @floatFromInt(r.y0 + at.y0 + @divFloor(at.height(), 2)) };
}

test "the buttons of a title bar do what they say, if let go on them" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var k: Person = undefined;
    try k.init(&d, 100, 90, 300, 200, 0x00ff00);
    defer k.deinit();
    try frame(&k, &d);
    const w = windowOf(&k);
    try testing.expectEqual(Rect.of(100, 90, 300, 234), w.place());
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(200, 90 + 34));
    try testing.expect(d.at(200, 90 + 33) != 0xff00ff00);

    // A new title is seen at once.
    try testing.expect(d.server.screen.pace.resting());
    try p.xdg_toplevel.set_title(&k.app.conn, k.win.toplevel, "Another name");
    try k.app.conn.flush();
    _ = k.app.client.work();
    try testing.expect(!d.server.screen.pace.resting());
    d.turn();

    // Lit while the mouse is on it.
    const close = middleOf(&k, .close);
    const dark = d.at(@intFromFloat(close[0] - 8), @intFromFloat(close[1]));
    go(&d, close[0], close[1]);
    d.turn();
    try testing.expect(d.at(@intFromFloat(close[0] - 8), @intFromFloat(close[1])) != dark);
    // Not while a click means something else.
    press(&d, &.{ key.meta, key.ctrl, key.esc });
    go(&d, close[0], close[1] + 1);
    d.turn();
    try testing.expectEqual(dark, d.at(@intFromFloat(close[0] - 8), @intFromFloat(close[1])));
    press(&d, &.{key.esc});
    go(&d, close[0], close[1]);
    // Pressed here and let go elsewhere means nothing, and the window doesn't move.
    wt.down(&d, left);
    go(&d, 500, 500);
    wt.up(&d, left);
    try k.app.sync(&d);
    try testing.expectEqual(@as(usize, 0), k.app.closes);
    try testing.expectEqual(@as(u32, dark), d.at(@intFromFloat(close[0] - 8), @intFromFloat(close[1])));
    try testing.expectEqual(Rect.of(100, 90, 300, 234), w.place());
    go(&d, close[0], close[1]);
    wt.down(&d, left);
    wt.up(&d, left);
    try k.app.sync(&d);
    try testing.expectEqual(@as(usize, 1), k.app.closes);

    const grow = middleOf(&k, .maximize);
    go(&d, grow[0], grow[1]);
    wt.down(&d, left);
    wt.up(&d, left);
    try follow(&k, &d);
    try testing.expectEqual(Rect.of(0, 0, 1000, 600), w.place());
    // The same button brings it back.
    const back = middleOf(&k, .maximize);
    go(&d, back[0], back[1]);
    wt.down(&d, left);
    wt.up(&d, left);
    try follow(&k, &d);
    try testing.expectEqual(Rect.of(100, 90, 300, 234), w.place());

    const down = middleOf(&k, .minimize);
    go(&d, down[0], down[1]);
    wt.down(&d, left);
    wt.up(&d, left);
    try k.app.sync(&d);
    try testing.expect(w.minimized and d.server.focus.ours == null);
    // The app never heard of the mouse in all that.
    try k.hands.forget(&d);
}

test "a title bar moves its window, and twice quickly fills the screen" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var k: Person = undefined;
    try k.init(&d, 100, 90, 300, 200, 0x00ff00);
    defer k.deinit();
    try frame(&k, &d);
    const w = windowOf(&k);
    go(&d, 150, 100);
    wt.down(&d, left);
    go(&d, 200, 130);
    wt.up(&d, left);
    try k.app.sync(&d);
    try testing.expectEqual(Rect.of(150, 120, 300, 234), w.place());
    // That was a pull and no click: a click now is the first one.
    _ = wait(&d, 500);
    for (0..2) |i| {
        try testing.expect(!w.want.maximized);
        wt.down(&d, left);
        wt.up(&d, left);
        if (i == 0) _ = wait(&d, 100);
    }
    try testing.expect(w.want.maximized);
    try follow(&k, &d);
    // Too slow, or too far away: two clicks.
    go(&d, 150, 10);
    _ = wait(&d, 1000);
    for (0..2) |_| {
        d.server.focus.button(&d.server, d.server.time, left, true);
        d.server.focus.button(&d.server, d.server.time, left, false);
        _ = wait(&d, 500);
    }
    d.server.focus.button(&d.server, d.server.time, left, true);
    d.server.focus.button(&d.server, d.server.time, left, false);
    go(&d, 180, 10);
    d.server.focus.button(&d.server, d.server.time, left, true);
    d.server.focus.button(&d.server, d.server.time, left, false);
    try testing.expect(w.want.maximized);
}

test "the edge just outside a window with our title bar is pulled" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var k: Person = undefined;
    try k.init(&d, 100, 90, 300, 200, 0x00ff00);
    defer k.deinit();
    try frame(&k, &d);
    const w = windowOf(&k);
    go(&d, 404, 200);
    d.turn();
    try testing.expect(d.server.focus.cursor.kind == .ew);
    go(&d, 403, 326);
    d.turn();
    try testing.expect(d.server.focus.cursor.kind == .nwse);
    wt.down(&d, left);
    go(&d, 423, 336);
    try follow(&k, &d);
    wt.up(&d, left);
    try follow(&k, &d);
    try testing.expectEqual(Rect.of(100, 90, 320, 244), w.place());
    go(&d, 500, 500);
    d.turn();
    try testing.expect(d.server.focus.cursor.kind == .arrow);
    // One that fills the screen has no such edge, and the app has its own cursor inside.
    press(&d, &.{ key.meta, key.f });
    try follow(&k, &d);
    go(&d, 999, 300);
    d.turn();
    try testing.expect(d.server.focus.ours == null);
}

test "a window opens and closes softly, and then nothing is left to do" {
    const card = try Shop.card();
    var d = try lively(400, 300, 120, card);
    defer d.deinit();
    try expectRest(&d);
    const empty = d.at(200, 150);
    var a: App = try .init(&d);
    defer a.deinit();
    const w: Win = try .init(&a, &d);
    var paper: Paper = try .init(&a, 200, 100, t.xrgb, 0x00ff00);
    defer paper.deinit();
    try w.show(&a, &d, &paper);
    // Half there: between the desktop and the window.
    _ = wait(&d, 35);
    try testing.expect(d.server.scene.moving);
    const some = green(&d, 200, 150);
    try testing.expect(some > (empty >> 8 & 0xff) + 20 and some < 250);
    // It starts a little smaller.
    try testing.expect(green(&d, 101, 150) < some / 2);
    // The mouse finds it at its real place from the start.
    try testing.expect(d.server.pick(101, 150) != null);
    try expectRest(&d);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(100, 150));
    try d.checkCard(2);

    // Its picture goes, and what it looked like stays a moment.
    try p.wl_surface.attach(&a.conn, w.surface, 0, 0, 0);
    try p.wl_surface.commit(&a.conn, w.surface);
    try a.sync(&d);
    try testing.expectEqual(@as(usize, 1), d.server.scene.ghosts.items.len);
    try testing.expect(d.server.pick(200, 150) == null);
    _ = wait(&d, 40);
    const less = green(&d, 200, 150);
    try testing.expect(less > (empty >> 8 & 0xff) + 20 and less < 250);
    try expectRest(&d);
    try testing.expectEqual(empty, d.at(200, 150));
}

test "an app that ends takes its windows away softly, the parts it lost just before too" {
    const card = try Shop.card();
    var d = try lively(400, 300, 120, card);
    defer d.deinit();
    {
        var a: App = try .init(&d);
        defer a.deinit();
        const w: Win = try .init(&a, &d);
        var black: Paper = try .init(&a, 200, 100, t.xrgb, 0);
        defer black.deinit();
        // Like Firefox: all that is seen is in a part of the window.
        const s = try p.wl_compositor.create_surface(&a.conn, a.compositor);
        const part = try p.wl_subcompositor.get_subsurface(&a.conn, a.subcompositor, s, w.surface);
        var paper: Paper = try .init(&a, 200, 100, t.xrgb, 0x00ff00);
        defer paper.deinit();
        try t.present(&a, s, &paper);
        try w.show(&a, &d, &black);
        try expectRest(&d);
        try testing.expectEqual(@as(u32, 0xff00ff00), d.at(200, 150));
        try p.wl_subsurface.destroy(&a.conn, part);
        try p.wl_surface.destroy(&a.conn, s);
        try p.xdg_toplevel.destroy(&a.conn, w.toplevel);
        try a.conn.flush();
    }
    d.turn();
    _ = wait(&d, 14);
    try testing.expectEqual(@as(usize, 1), d.server.scene.ghosts.items.len);
    try testing.expect(green(&d, 200, 150) > 100);
    try expectRest(&d);

    // One that just ends, without a word: once is enough.
    var k: Person = undefined;
    try k.init(&d, 50, 50, 200, 200, 0x00ff00);
    try expectRest(&d);
    k.deinit();
    d.turn();
    _ = wait(&d, 14);
    try testing.expectEqual(@as(usize, 1), d.server.scene.ghosts.items.len);
    try expectRest(&d);
}

test "a window goes to its new place in steps, and the old picture fades into the new" {
    const card = try Shop.card();
    var d = try lively(1000, 600, 120, card);
    defer d.deinit();
    var k: Person = undefined;
    try k.init(&d, 300, 200, 300, 200, 0x00ff00);
    defer k.deinit();
    try expectRest(&d);
    press(&d, &.{ key.meta, key.f });
    // Until the app has drawn it large, all stays.
    try k.app.sync(&d);
    _ = wait(&d, 30);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(300, 300));
    try testing.expect(green(&d, 296, 300) < 120);
    try k.win.ack(&k.app);
    k.paper.deinit();
    k.paper = try .init(&k.app, 1000, 600, t.xrgb, 0x00ff00);
    try k.win.show(&k.app, &d, &k.paper);
    var least: u32 = 255;
    var last: usize = 300;
    while (d.server.scene.moving) {
        _ = wait(&d, 7);
        least = @min(least, green(&d, 450, 300));
        var x: usize = 0;
        while (green(&d, x, 300) < 200 and x < 450) x += 1;
        // It never goes back.
        try testing.expect(x <= last);
        last = x;
    }
    try testing.expect(least > 120);
    try testing.expectEqual(@as(usize, 0), last);
    try expectRest(&d);
    try d.checkCard(2);

    press(&d, &.{ key.meta, key.f });
    try follow(&k, &d);
    try testing.expect(d.server.scene.moving);
    try expectRest(&d);

    // In the hand nothing lags behind.
    wt.hold(&d, key.meta);
    go(&d, 450, 300);
    wt.down(&d, left);
    go(&d, 500, 320);
    d.turn();
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(362, 232));
    try testing.expect(green(&d, 345, 230) < 150);
    // Escape sends it back, softly.
    press(&d, &.{key.esc});
    d.turn();
    _ = wait(&d, 7);
    try testing.expect(d.server.scene.moving);
    wt.up(&d, left);
    wt.let(&d, key.meta);
    try expectRest(&d);
    try testing.expectEqual(Rect.of(300, 200, 300, 200), windowOf(&k).place());

    // An app that never draws the new size: what was kept for it goes after a while.
    press(&d, &.{ key.meta, key.f });
    try k.app.sync(&d);
    _ = wait(&d, 500);
    try testing.expectEqual(@as(usize, 1), card.shots);
    try expectRest(&d);
}

test "minimizing, the bare desktop and back" {
    const card = try Shop.card();
    var d = try lively(600, 400, 120, card);
    defer d.deinit();
    var one: Person = undefined;
    try one.init(&d, 50, 50, 200, 200, 0x00ff00);
    defer one.deinit();
    var two: Person = undefined;
    try two.init(&d, 300, 50, 200, 200, 0x00ff00);
    defer two.deinit();
    try expectRest(&d);
    d.server.minimize(windowOf(&two));
    _ = wait(&d, 30);
    try testing.expectEqual(@as(usize, 1), d.server.scene.ghosts.items.len);
    try testing.expect(green(&d, 400, 150) > 100);
    // Back before it is gone.
    d.server.raise(windowOf(&two));
    try expectRest(&d);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(312, 62));
    press(&d, &.{ key.meta, key.d });
    _ = wait(&d, 30);
    try testing.expectEqual(@as(usize, 2), d.server.scene.ghosts.items.len);
    try expectRest(&d);
    try testing.expect(green(&d, 100, 100) < 150);
    press(&d, &.{ key.meta, key.d });
    try expectRest(&d);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(100, 100));
    try d.checkCard(2);
    // One that fades on this workspace isn't seen on another.
    d.server.goTo(1);
    try expectRest(&d);
    const bare = d.at(400, 150);
    d.server.goTo(0);
    try expectRest(&d);
    try testing.expect(d.at(400, 150) != bare);
    d.server.minimize(windowOf(&two));
    d.server.goTo(1);
    _ = wait(&d, 14);
    try testing.expectEqual(@as(usize, 1), d.server.scene.ghosts.items.len);
    try testing.expectEqual(bare, d.at(400, 150));
}

test "many windows at once: some fade, and the card isn't filled with them" {
    const card = try Shop.card();
    var d = try lively(400, 300, 120, card);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    var paper: Paper = try .init(&a, 40, 40, t.xrgb, 0x00ff00);
    defer paper.deinit();
    for (0..20) |_| {
        const w: Win = try .init(&a, &d);
        try w.show(&a, &d, &paper);
    }
    try expectRest(&d);
    press(&d, &.{ key.meta, key.d });
    try testing.expectEqual(@as(usize, 12), d.server.scene.ghosts.items.len);
    try expectRest(&d);
}

test "the place a window will snap to is shown under it" {
    for ([_]bool{ true, false }) |moves| {
        const card: ?*Card = if (moves) try Shop.card() else null;
        var d = try lively(1000, 600, 120, card);
        defer d.deinit();
        d.server.scene.with_wall = false;
        d.server.scene.style.motion.on = moves;
        var k: Person = undefined;
        try k.init(&d, 300, 200, 300, 200, 0x00ff00);
        defer k.deinit();
        _ = wait(&d, 1000);
        wt.hold(&d, key.meta);
        go(&d, 310, 210);
        wt.down(&d, left);
        go(&d, 5, 300);
        d.turn();
        // It opens where it belongs, and doesn't fly in from somewhere.
        _ = wait(&d, 7);
        try testing.expect(d.server.scene.zone.at(d.now)[2] > 440);
        _ = wait(&d, 1000);
        // The left half, a little brighter than the desktop, with a bright edge. The window is above.
        const inside = d.at(480, 500);
        try testing.expect(inside != t.background and inside & 0xff > 0x20 and inside & 0xff < 0x60);
        try testing.expect(d.at(250, 594 - 1) & 0xff > 0x90);
        try testing.expectEqual(@as(u32, t.background), d.at(600, 500));
        try testing.expectEqual(@as(u32, 0xff00ff00), d.at(100, 400));
        go(&d, 500, 300);
        d.turn();
        _ = wait(&d, 1000);
        try testing.expectEqual(@as(u32, t.background), d.at(470, 590));
        wt.up(&d, left);
        wt.let(&d, key.meta);
        try expectRest(&d);
    }
}

test "the window in use has a line in the cool colour, and it goes over from one to the next" {
    for ([_]bool{ true, false }) |with_card| {
        const card: ?*Card = if (with_card) try Shop.card() else null;
        var d = try lively(1000, 600, 120, card);
        defer d.deinit();
        d.server.scene.with_wall = false;
        var a: Person = undefined;
        try a.init(&d, 100, 100, 200, 200, 0x00ff00);
        defer a.deinit();
        var b: Person = undefined;
        try b.init(&d, 500, 100, 200, 200, 0x00ff00);
        defer b.deinit();
        try expectRest(&d);
        const blue = struct {
            fn at(desk: *Desk, x: usize, y: usize) i32 {
                const c = desk.at(x, y);
                return @as(i32, @intCast(c & 0xff)) - @as(i32, @intCast(c >> 16 & 0xff));
            }
        }.at;
        // All around it, just outside, and one pixel wide.
        for ([_][2]usize{ .{ 499, 200 }, .{ 700, 200 }, .{ 600, 99 }, .{ 600, 300 } }) |at| try testing.expect(blue(&d, at[0], at[1]) > 50);
        try testing.expect(blue(&d, 498, 200) < 20 and blue(&d, 99, 200) < 20);
        try testing.expectEqual(@as(u32, 0xff00ff00), d.at(500, 200));
        // The other one has a fine line too: a little brighter than what is around it.
        try testing.expect(green(&d, 99, 200) > green(&d, 96, 200));
        const strong = blue(&d, 499, 200);
        d.server.use(windowOf(&a));
        _ = wait(&d, 42);
        try testing.expect(blue(&d, 499, 200) < strong and blue(&d, 499, 200) > 20 and blue(&d, 99, 200) > 20);
        try expectRest(&d);
        try testing.expect(blue(&d, 99, 200) == strong and blue(&d, 499, 200) < 20);
    }
}

test "a half has its line only where the next one begins, and nothing of the app is seen beside it" {
    for ([_]bool{ true, false }) |with_card| {
        const card: ?*Card = if (with_card) try Shop.card() else null;
        var d = try lively(1000, 600, 120, card);
        defer d.deinit();
        d.server.scene.with_wall = false;
        var k: Person = undefined;
        try k.init(&d, 100, 100, 300, 200, 0x00ff00);
        defer k.deinit();
        wt.press(&d, &.{ key.meta, key.left });
        // The app draws a line around its page: 502 by 602, of which 500 by 600 count.
        try k.app.sync(&d);
        try k.win.ack(&k.app);
        k.paper.deinit();
        k.paper = try .init(&k.app, 502, 602, t.xrgb, 0x00ff00);
        try p.xdg_surface.set_window_geometry(&k.app.conn, k.win.xdg, 1, 1, 500, 600);
        try k.win.show(&k.app, &d, &k.paper);
        try expectRest(&d);
        try wt.expectPlace(&k, 0, 0, 500, 600);
        try testing.expectEqual(@as(u32, t.background), d.at(500, 300));
        try testing.expect(d.at(499, 300) & 0xff > 0x60 and d.at(498, 300) == 0xff00ff00);
        for ([_][2]usize{ .{ 0, 300 }, .{ 250, 0 }, .{ 250, 599 }, .{ 0, 599 } }) |at| try testing.expectEqual(@as(u32, 0xff00ff00), d.at(at[0], at[1]));
        // A quarter has two lines, and they meet.
        wt.press(&d, &.{ key.meta, key.up });
        try wt.follow(&k, &d);
        try p.xdg_surface.set_window_geometry(&k.app.conn, k.win.xdg, 0, 0, 500, 300);
        try k.win.show(&k.app, &d, &k.paper);
        try expectRest(&d);
        const line = d.at(499, 100);
        try testing.expect(line & 0xff > 0x60);
        for ([_][2]usize{ .{ 499, 299 }, .{ 200, 299 }, .{ 0, 299 } }) |at| try testing.expectEqual(line, d.at(at[0], at[1]));
        try testing.expectEqual(@as(u32, 0xff00ff00), d.at(498, 298));
    }
}

test "the windows to choose from appear after a moment, and can be clicked" {
    for ([_]bool{ true, false }) |with_card| {
        const card: ?*Card = if (with_card) try Shop.card() else null;
        var d = try lively(1000, 600, 120, card);
        defer d.deinit();
        var all: [3]Person = undefined;
        for (&all, 0..) |*k, i| try k.init(&d, 50 + 60 * @as(i32, @intCast(i)), 40, 300, 200, 0x00ff00);
        defer for (&all) |*k| k.deinit();
        try expectRest(&d);
        const s = &d.server.scene;
        // Quickly to the last one: nothing is shown.
        press(&d, &.{ key.alt, key.tab });
        _ = wait(&d, 7);
        try testing.expect(s.chooser == null and d.server.in_use == windowOf(&all[1]));
        wt.hold(&d, key.alt);
        press(&d, &.{key.tab});
        _ = wait(&d, 70);
        try testing.expect(s.chooser == null);
        _ = wait(&d, 40);
        try testing.expect(s.chooser != null);
        try testing.expectEqual(@as(usize, if (with_card) 3 else 0), s.faces.items.len);
        _ = wait(&d, 1000);
        try testing.expectEqual(@as(usize, 0), wait(&d, 100));
        // The pictures are the windows'.
        const face = s.cards.picture(2).moved(s.cards.panel.x0, s.cards.panel.y0);
        const x: usize = @intCast(face.x0 + @divFloor(face.width(), 2));
        const y: usize = @intCast(face.y0 + @divFloor(face.height(), 2));
        try testing.expectEqual(@as(u32, 0xff00ff00), d.at(x, y));
        // All of the window and nothing of its shadow.
        try testing.expectEqual(@as(u32, 0xff00ff00), d.at(@intCast(face.x0 + 4), y));
        // Its corners are round.
        try testing.expect(d.at(@intCast(face.x0), @intCast(face.y0)) != 0xff00ff00);
        // A new title is seen at once, and the same one again is no news.
        {
            const k = &all[0];
            for ([_]usize{ 1, 0 }) |pictures| {
                try p.xdg_toplevel.set_title(&k.app.conn, k.win.toplevel, "Another name");
                try k.app.conn.flush();
                _ = k.app.client.work();
                try testing.expectEqual(pictures, wait(&d, 100));
            }
        }
        // Whoever draws anew is seen anew.
        {
            const third = d.server.focus.walking.?.windows[2];
            const k = for (&all) |*k| {
                if (windowOf(k) == third) break k;
            } else unreachable;
            k.paper.fill(.of(0, 0, 300, 200), 0x00ffff);
            try k.win.show(&k.app, &d, &k.paper);
            _ = wait(&d, 14);
            try testing.expectEqual(@as(u32, 0xff00ffff), d.at(x, y));
        }
        // It is there twice now, large and small. Where it was is drawn anew when it goes elsewhere.
        for (&all) |*k| windowOf(k).y += 250;
        d.server.changed();
        _ = wait(&d, 1000);
        try d.checkRedraw();
        const want = d.server.focus.walking.?.windows[2];
        go(&d, @floatFromInt(x), @floatFromInt(y));
        wt.down(&d, left);
        wt.up(&d, left);
        try testing.expect(d.server.in_use == want and d.server.focus.walking == null);
        wt.let(&d, key.alt);
        try expectRest(&d);
        try testing.expectEqual(@as(usize, 0), s.faces.items.len);
    }
}

test "a window that ends while it could be chosen" {
    const card = try Shop.card();
    var d = try lively(1000, 600, 120, card);
    defer d.deinit();
    var all: [3]Person = undefined;
    for (&all, 0..) |*k, i| try k.init(&d, 50 + 60 * @as(i32, @intCast(i)), 40, 300, 200, 0x00ff00);
    defer for (all[0..2]) |*k| k.deinit();
    try expectRest(&d);
    wt.hold(&d, key.alt);
    press(&d, &.{key.tab});
    _ = wait(&d, 200);
    try testing.expectEqual(@as(usize, 3), d.server.scene.faces.items.len);
    all[2].deinit();
    d.turn();
    try testing.expectEqual(@as(usize, 2), d.server.scene.faces.items.len);
    try testing.expectEqual(@as(usize, 2), d.server.focus.walking.?.count);
    _ = wait(&d, 1000);
    // Another size needs another small picture, and the old one goes.
    all[0].paper.deinit();
    all[0].paper = try .init(&all[0].app, 200, 200, t.xrgb, 0x00ff00);
    try all[0].win.show(&all[0].app, &d, &all[0].paper);
    _ = wait(&d, 1000);
    try testing.expectEqual(@as(usize, 2), card.shots);
    // The panel has a place less.
    try testing.expectEqual(@as(usize, 2), d.server.scene.cards.count);
    wt.let(&d, key.alt);
    try expectRest(&d);
}

test "a card that crashes while things move" {
    const card = try Shop.card();
    var d = try lively(600, 400, 120, card);
    defer d.deinit();
    var one: Person = undefined;
    try one.init(&d, 50, 50, 200, 200, 0x00ff00);
    defer one.deinit();
    try expectRest(&d);
    press(&d, &.{ key.meta, key.f });
    try follow(&one, &d);
    var two: Person = undefined;
    try two.init(&d, 300, 50, 200, 200, 0x00ff00);
    defer two.deinit();
    d.server.minimize(windowOf(&two));
    _ = wait(&d, 14);
    try testing.expect(card.shots > 0);
    card.crash = true;
    d.server.changed();
    _ = wait(&d, 14);
    try testing.expect(!card.crash and d.server.failed == null);
    try expectRest(&d);
    // The desktop's pixels were let go once the card had them; they are painted again.
    try d.checkCard(2);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(599, 399));
}

test "another design is put on at once, and all of it" {
    const card = try Shop.card();
    var d = try lively(600, 400, 150, card);
    defer d.deinit();
    var k: Person = undefined;
    try k.init(&d, 50, 50, 200, 200, 0x00ff00);
    defer k.deinit();
    try frame(&k, &d);
    try expectRest(&d);
    try d.checkCard(3);
    const corner = d.at(1, 1);
    const w = windowOf(&k);
    const before = w.place();
    const beside = d.at(55, 200);
    d.server.wear(&.{ .shadow = .{ .strength = 1 } });
    try expectRest(&d);
    try testing.expect(d.at(55, 200) != beside);
    d.server.choose(&.{ .mode = .light }, &.{ .bar = .{ .height = 50 } }, 0);
    try follow(&k, &d);
    try expectRest(&d);
    try testing.expect(corner != d.at(1, 1) and d.at(1, 1) & 0xff > 0xe0);
    try testing.expectEqual(before.height() + 16, w.place().height());
    try testing.expectEqual(@as(u32, 0xffffffff), d.at(70, 70));
    try d.checkCard(3);
}

test "the words on a title bar have the size that was chosen" {
    var d: Desk = try .init(testing.allocator, 600, 400, 150);
    defer d.deinit();
    var k: Person = undefined;
    try k.init(&d, 50, 50, 300, 200, 0x00ff00);
    defer k.deinit();
    try frame(&k, &d);
    try p.xdg_toplevel.set_title(&k.app.conn, k.win.toplevel, "HHHH");
    try k.app.sync(&d);
    d.turn();
    const wide = struct {
        /// From the first to the last pixel of the title.
        fn wide(w: *Window) u32 {
            const pic = &w.dress.bar.?.picture;
            const row = pic.pixels[pic.width * (pic.height / 2) ..][0 .. pic.width * 2 / 3];
            var from: u32 = 0;
            while (from < row.len and row[from] == row[0]) from += 1;
            var to: u32 = @intCast(row.len);
            while (to > from and row[to - 1] == row[0]) to -= 1;
            return to - from;
        }
    }.wide;
    const w = windowOf(&k);
    const normal = wide(w);
    try testing.expect(normal > 30);
    for ([_]struct { Choices.Text, f32 }{ .{ .{ .size = .large }, 16.0 / 14.0 }, .{ .{ .size = .small }, 13.0 / 14.0 }, .{ .{}, 1 } }) |x| {
        d.server.choose(&.{ .text = x[0] }, &.{}, 0);
        d.turn();
        try testing.expectApproxEqAbs(@as(f32, @floatFromInt(normal)) * x[1], @as(f32, @floatFromInt(wide(w))), 2);
    }
    // The same again: nothing is drawn.
    const version = d.server.scene.version;
    d.server.choose(&.{}, &.{}, 0);
    try testing.expectEqual(version, d.server.scene.version);
}

test "pretend hands do what the script says, and then rest" {
    const act = @import("act.zig");
    const gpa = testing.allocator;
    var d: Desk = try .init(gpa, 400, 300, 120);
    defer d.deinit();
    var line: usize = 0;
    var s: act.Script = try .read(gpa, try gpa.dupe(u8, "0 move 10 10\n0.1 glide 110 210 0.2\n0.5 picture /x\n"), &line);
    defer s.deinit(gpa);
    const ms = std.time.ns_per_ms;
    try testing.expectEqual(null, s.work(&d.server, 0));
    try testing.expectEqual([2]f64{ 10, 10 }, d.server.pointerUnits());
    try testing.expectEqual(null, s.work(&d.server, 100 * ms));
    try testing.expectEqual(null, s.work(&d.server, 200 * ms));
    try testing.expectEqual([2]f64{ 60, 110 }, d.server.pointerUnits());
    try testing.expectEqual(@as(?u64, 207 * ms), s.due(200 * ms, 7 * ms));
    try testing.expectEqual(null, s.work(&d.server, 310 * ms));
    try testing.expectEqual([2]f64{ 110, 210 }, d.server.pointerUnits());
    // There: nothing to do until the next line.
    try testing.expectEqual(@as(?u64, 500 * ms), s.due(310 * ms, 7 * ms));
    try testing.expectEqualStrings("/x", s.work(&d.server, 500 * ms).?);
    try s.keep(gpa, &d.server, "/x");
    try testing.expectEqual(d.at(3, 3), s.shots.items[0].pixels[3 * 400 + 3]);
    try testing.expectEqual(null, s.due(500 * ms, 7 * ms));
}

test "whatever a person does, it ends at rest with the right picture" {
    const card = try Shop.card();
    try anything(card, @max(3, build_options.fuzz_rounds / 60));
}

fn anything(card: *Card, rounds: usize) !void {
    var random = std.Random.DefaultPrng.init(build_options.seed);
    const rnd = random.random();
    for (0..rounds) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        const scale = ([_]u32{ 120, 150, 180 })[rnd.uintLessThan(usize, 3)];
        var d = try lively(500, 360, scale, card);
        defer d.deinit();
        d.server.scene.with_wall = rnd.boolean();
        var people: [3]Person = undefined;
        for (&people, 0..) |*k, i| {
            try k.init(&d, @intCast(20 + 40 * i), @intCast(10 + 30 * i), rnd.intRangeAtMost(i32, 20, 300), rnd.intRangeAtMost(i32, 20, 200), rnd.int(u24));
            if (rnd.boolean()) try frame(k, &d);
        }
        defer for (&people) |*k| k.deinit();
        const keys = [_]u32{ key.meta, key.alt, key.shift, key.ctrl, key.tab, key.up, key.down, key.left, key.right, key.f, key.d, key.esc, key.backspace, key.page_down, key.one, key.three };
        for (0..150) |_| {
            switch (rnd.uintLessThan(u32, 12)) {
                0, 1, 2 => {
                    const k = keys[rnd.uintLessThan(usize, keys.len)];
                    if (rnd.uintLessThan(u32, 3) != 0) wt.hold(&d, k) else wt.let(&d, k);
                },
                3, 4, 5 => go(&d, rnd.float(f64) * 500, rnd.float(f64) * 360),
                6 => wt.down(&d, left),
                7 => wt.up(&d, left),
                8 => _ = wait(&d, rnd.intRangeAtMost(u64, 1, 300)),
                9 => switch (rnd.uintLessThan(u32, 20)) {
                    0, 1 => {
                        card.crash = true;
                        d.server.changed();
                    },
                    2, 3 => try d.reshape(.{
                        .width = rnd.intRangeAtMost(u32, 200, 600),
                        .height = rnd.intRangeAtMost(u32, 150, 400),
                        .scale = ([_]u32{ 120, 150, 180, 240 })[rnd.uintLessThan(usize, 4)],
                        .mhz = rnd.intRangeAtMost(u32, 30_000, 240_000),
                    }),
                    4, 5 => d.server.choose(&.{
                        .mode = if (rnd.boolean()) .light else .dark,
                        .color = .mint,
                        .open = if (rnd.boolean()) .smooth else .instant,
                        .motion = rnd.uintLessThan(u16, 300),
                        .snap = rnd.boolean(),
                        .wall = .{ .name = if (rnd.boolean()) "deep" else "plain" },
                    }, &.{}, 0),
                    else => {},
                },
                10 => {
                    const k = &people[rnd.uintLessThan(usize, 3)];
                    const w = windowOf(k);
                    switch (rnd.uintLessThan(u32, 4)) {
                        0 => if (w.shown) d.server.minimize(w),
                        1 => d.server.raise(w),
                        2 => if (w.shown) d.server.toggleMaximized(w),
                        else => if (w.shown) d.server.sendTo(w, rnd.uintLessThan(u8, 3)),
                    }
                },
                else => {
                    const k = &people[rnd.uintLessThan(usize, 3)];
                    try k.app.sync(&d);
                    // It may not have been asked for anything.
                    if (k.app.serial.contains(k.win.xdg)) follow(k, &d) catch |err| if (err != error.NoConfigure) return err;
                },
            }
            // Nobody is ended by hand here: the three are needed until the end.
            if (d.server.focus.killing) {
                wt.let(&d, key.esc);
                press(&d, &.{key.esc});
            }
            _ = d.server.settle(rnd.boolean());
            try t.checkWindows(&d);
            try testing.expect(d.server.failed == null);
        }
        d.server.focus.letGo(&d.server, 0);
        for (&people) |*k| for (0..3) |_| {
            try k.app.sync(&d);
            if (k.app.serial.contains(k.win.xdg)) try follow(k, &d);
        };
        d.server.scene.style.motion.on = true;
        try expectRest(&d);
        try d.checkCard(3);
        try d.checkRedraw();
    }
}
