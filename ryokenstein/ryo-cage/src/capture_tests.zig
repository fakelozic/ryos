//! A picture of the screen: the key freezes it, a person chooses, and the panel gets the pixels.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;
const testing = std.testing;
const p = zui.wl.protocol;
const D = @import("more").ryo_desk_v1;
const t = @import("tests.zig");
const Desk = t.Desk;
const input = @import("input_tests.zig");
const Person = input.Person;
const go = input.go;
const click = input.click;
const wt = @import("window_tests.zig");
const press = wt.press;
const Panel = @import("shell_tests.zig").Panel;
const Plate = @import("layer_tests.zig").Plate;
const Shop = @import("card_tests.zig").Shop;
const Card = @import("card.zig").Card;
const Rect = @import("region.zig").Rect;

const left = 0x110;
const right = 0x111;
const key = struct {
    const escape = 1;
    const tab = 15;
    const w = 17;
    const p = 25;
    const enter = 28;
    const ctrl = 29;
    const a = 30;
    const s = 31;
    const shift = 42;
    const alt = 56;
    const space = 57;
    const print = 99;
    const arrow_up = 103;
    const arrow_left = 105;
    const arrow_right = 106;
    const meta = 125;
};
const red = 0xffff0000;
const green = 0xff00ff00;
const blue = 0xff0000ff;

fn button(d: *Desk, code: u32, down: bool) void {
    d.server.focus.button(&d.server, 0, code, down);
}
fn drag(d: *Desk, from: [2]f64, to: [2]f64) void {
    go(d, from[0], from[1]);
    button(d, left, true);
    go(d, to[0], to[1]);
    button(d, left, false);
}
/// The keys that freeze the screen, and the pictures until it is.
fn freeze(d: *Desk) !void {
    press(d, &.{ key.meta, key.shift, key.s });
    d.turn();
    d.turn();
    try testing.expect(d.server.capture.on);
}

/// The picture the panel got last. The caller frees it.
fn given(q: *Panel) ![]u32 {
    const x = q.picture orelse return error.NoPicture;
    const out = try testing.allocator.alloc(u32, @as(usize, x.size[0]) * x.size[1]);
    errdefer testing.allocator.free(out);
    const bytes = std.mem.sliceAsBytes(out);
    try testing.expectEqual(bytes.len, try sys.check(linux.pread(x.fd, bytes.ptr, bytes.len, 0)));
    var one: [1]u8 = undefined;
    try testing.expectEqual(0, try sys.check(linux.pread(x.fd, &one, 1, @intCast(bytes.len))));
    return out;
}
fn expectAll(pixels: []const u32, color: u32) !void {
    for (pixels) |x| try testing.expectEqual(color, x);
}

fn areaOf(d: *Desk) Rect {
    return d.server.capture.area.?;
}

fn chooseArea(card: ?*Card) !void {
    var d: Desk = try .initWith(testing.allocator, 1000, 600, 120, card);
    defer d.deinit();
    var a: Person = undefined;
    try a.init(&d, 100, 100, 200, 200, red & 0xffffff);
    defer a.deinit();
    var q: Panel = undefined;
    try q.initAs(&d, 3);
    defer q.deinit();
    q.len = 0;
    try a.hands.forget(&d);

    try freeze(&d);
    try q.expect(&d, "way1", .{});
    // The app lost the keys, and what it draws now is not seen.
    a.paper.fill(.of(0, 0, 200, 200), green);
    try t.present(&a.app, a.win.surface, &a.paper);
    try a.app.sync(&d);
    d.turn();
    const v = &d.server;
    try testing.expect(v.focus.keys_on == null and v.focus.under == null);
    try testing.expect(d.at(150, 150) >> 16 & 0xff > 0xa0 and d.at(150, 150) & 0xff00 == 0);

    // From the lower right to the upper left: both ends are in it.
    go(&d, 249, 219);
    button(&d, left, true);
    try q.expect(&d, "way1busy", .{});
    go(&d, 150, 120);
    try q.expect(&d, "way1+busy", .{});
    button(&d, left, false);
    try q.expect(&d, "way1+", .{});
    try testing.expectEqual(Rect.of(150, 120, 100, 100), areaOf(&d));
    d.turn();
    try testing.expectEqual(@as(u32, red), d.at(200, 170));
    try testing.expect(d.at(290, 290) != red);

    press(&d, &.{key.enter});
    try q.expect(&d, "taken1:100x100 way0", .{});
    const got = try given(&q);
    defer testing.allocator.free(got);
    try expectAll(got, red);
    try testing.expect(!v.capture.on);
    d.rest();
    // The living screen is back, and the keys with it.
    try testing.expectEqual(@as(u32, green), d.at(150, 150));
    try testing.expect(v.focus.keys_on != null);
}

test "an area of the frozen screen is taken, and what happens behind it isn't seen" {
    try chooseArea(null);
}
test "an area, with the card" {
    try chooseArea(try Shop.card());
}

test "an area is moved, pulled at each side, turned over, and stays on the screen" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var q: Panel = undefined;
    try q.initAs(&d, 3);
    defer q.deinit();
    try freeze(&d);
    const c = &d.server.capture;
    const start: Rect = .of(300, 200, 200, 150);
    const Case = struct { from: [2]f64, by: [2]f64, to: Rect, kind: @import("cursor.zig").Kind };
    for ([_]Case{
        .{ .from = .{ 400, 275 }, .by = .{ 30, -20 }, .to = .of(330, 180, 200, 150), .kind = .move },
        .{ .from = .{ 400, 275 }, .by = .{ -390, 320 }, .to = .of(0, 450, 200, 150), .kind = .move },
        .{ .from = .{ 300, 200 }, .by = .{ 10, 20 }, .to = .of(310, 220, 190, 130), .kind = .nwse },
        .{ .from = .{ 499, 349 }, .by = .{ -50, 600 }, .to = .{ .x0 = 300, .y0 = 200, .x1 = 450, .y1 = 600 }, .kind = .nwse },
        .{ .from = .{ 505, 195 }, .by = .{ 5, 5 }, .to = .{ .x0 = 300, .y0 = 205, .x1 = 505, .y1 = 350 }, .kind = .nesw },
        .{ .from = .{ 296, 275 }, .by = .{ -20, 90 }, .to = .{ .x0 = 280, .y0 = 200, .x1 = 500, .y1 = 350 }, .kind = .ew },
        .{ .from = .{ 400, 352 }, .by = .{ 7, 10 }, .to = .{ .x0 = 300, .y0 = 200, .x1 = 500, .y1 = 360 }, .kind = .ns },
        // Past the other side.
        .{ .from = .{ 300, 275 }, .by = .{ 260, 0 }, .to = .{ .x0 = 500, .y0 = 200, .x1 = 560, .y1 = 350 }, .kind = .ew },
        // One pixel is the least.
        .{ .from = .{ 400, 200 }, .by = .{ 0, 150 }, .to = .{ .x0 = 300, .y0 = 350, .x1 = 500, .y1 = 351 }, .kind = .ns },
        // Beside it a new one begins.
        .{ .from = .{ 700, 500 }, .by = .{ 9, 9 }, .to = .of(700, 500, 10, 10), .kind = .cross },
    }) |x| {
        c.area = start;
        // Two presses at once would be a double click.
        d.server.time += 1000;
        go(&d, x.from[0], x.from[1]);
        try testing.expectEqual(x.kind, d.server.focus.cursor.kind);
        button(&d, left, true);
        // A hand that shakes changes nothing.
        go(&d, x.from[0] + 1, x.from[1] - 1);
        try testing.expectEqual(start, c.area.?);
        go(&d, x.from[0] + x.by[0], x.from[1] + x.by[1]);
        button(&d, left, false);
        try testing.expectEqual(x.to, c.area.?);
        d.turn();
    }
    d.server.time += 1000;
    // Escape first takes back what the hand does, then all of it.
    c.area = start;
    go(&d, 400, 275);
    button(&d, left, true);
    go(&d, 500, 300);
    press(&d, &.{key.escape});
    try testing.expectEqual(start, c.area.?);
    button(&d, left, false);
    try testing.expectEqual(start, c.area.?);
    // A click beside it, or the right button, lets go of it.
    go(&d, 900, 50);
    click(&d);
    try testing.expectEqual(null, c.area);
    press(&d, &.{key.enter});
    try testing.expect(c.on);
    c.area = start;
    button(&d, right, true);
    button(&d, right, false);
    try testing.expectEqual(null, c.area);
    press(&d, &.{key.escape});
    try testing.expect(!c.on);
    try q.app.sync(&d);
    try testing.expectEqual(null, q.picture);
    // Two clicks in it take it.
    try freeze(&d);
    c.area = start;
    go(&d, 400, 275);
    click(&d);
    d.server.time += 500;
    click(&d);
    try testing.expect(c.on);
    d.server.time += 300;
    click(&d);
    try testing.expect(!c.on);
}

test "a small area can still be moved" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var q: Panel = undefined;
    try q.initAs(&d, 3);
    defer q.deinit();
    try freeze(&d);
    d.server.capture.area = .of(300, 200, 12, 12);
    drag(&d, .{ 306, 206 }, .{ 406, 256 });
    try testing.expectEqual(Rect.of(400, 250, 12, 12), areaOf(&d));
}

test "the keys: arrows, an exact step, another size, again while held" {
    var d: Desk = try .init(testing.allocator, 1200, 600, 180);
    defer d.deinit();
    var q: Panel = undefined;
    try q.initAs(&d, 3);
    defer q.deinit();
    const v = &d.server;
    try freeze(&d);
    // Without one, something to begin with.
    press(&d, &.{key.arrow_left});
    try testing.expectEqual(Rect.of(450, 225, 300, 150), areaOf(&d));
    press(&d, &.{key.arrow_left});
    try testing.expectEqual(Rect.of(435, 225, 300, 150), areaOf(&d));
    press(&d, &.{ key.shift, key.arrow_up });
    try testing.expectEqual(Rect.of(435, 224, 300, 150), areaOf(&d));
    press(&d, &.{ key.alt, key.arrow_right });
    press(&d, &.{ key.alt, key.shift, key.arrow_up });
    try testing.expectEqual(Rect.of(435, 224, 315, 149), areaOf(&d));
    // Held: 250 ms later it goes on, 35 times a second.
    wt.hold(&d, key.arrow_right);
    try testing.expectEqual(450, areaOf(&d).x0);
    try testing.expectEqual(250, v.due(v.time).?);
    v.time += 249;
    d.turn();
    try testing.expectEqual(450, areaOf(&d).x0);
    v.time += 1;
    d.turn();
    try testing.expectEqual(465, areaOf(&d).x0);
    v.time += 28;
    d.turn();
    try testing.expectEqual(480, areaOf(&d).x0);
    wt.let(&d, key.arrow_right);
    try testing.expectEqual(null, v.due(v.time));
    // Ctrl+C takes it as Enter does.
    try q.app.sync(&d);
    q.len = 0;
    press(&d, &.{ key.ctrl, key.w });
    try testing.expect(v.capture.way == .area);
    press(&d, &.{ key.ctrl, 46 });
    try q.expect(&d, "taken1:315x149 way0", .{});
}

/// Two windows, one over the other.
fn chooseWindow(card: ?*Card) !void {
    var d: Desk = try .initWith(testing.allocator, 1000, 600, 120, card);
    defer d.deinit();
    const v = &d.server;
    var a: Person = undefined;
    try a.init(&d, 100, 100, 200, 200, red & 0xffffff);
    defer a.deinit();
    var b: Person = undefined;
    try b.init(&d, 200, 100, 200, 100, blue & 0xffffff);
    defer b.deinit();
    v.scene.style.corner.radius = 10;
    v.scene.style.shadow.strength = 0.4;
    v.changed();
    d.turn();
    var q: Panel = undefined;
    try q.initAs(&d, 3);
    defer q.deinit();
    try freeze(&d);
    try q.app.sync(&d);
    q.len = 0;
    go(&d, 120, 250);
    press(&d, &.{key.w});
    try q.expect(&d, "way2+", .{});
    try testing.expectEqual(0, v.capture.face.?);
    d.turn();
    // With the card all of it is seen, also where the other one lay.
    try testing.expectEqual(@as(u32, if (card != null) red else blue), d.at(250, 150));
    // Beside all windows the last one stays chosen, and a click takes nothing.
    go(&d, 900, 500);
    try testing.expectEqual(0, v.capture.face.?);
    click(&d);
    try testing.expect(v.capture.on);
    press(&d, &.{key.tab});
    try testing.expectEqual(1, v.capture.face.?);
    go(&d, 120, 250);
    click(&d);
    try q.expect(&d, "taken2:200x200 way0", .{});
    const got = try given(&q);
    defer testing.allocator.free(got);
    if (card != null) {
        // Alone: nothing of the other one, and round corners without a shadow in them.
        try testing.expectEqual(@as(u32, red), got[50 * 200 + 150]);
        try testing.expectEqual(@as(u32, 0), got[0]);
        try testing.expectEqual(@as(u32, 0), got[199 * 200 + 199]);
    } else try testing.expectEqual(@as(u32, blue), got[50 * 200 + 150]);
    try testing.expectEqual(@as(u32, red), got[150 * 200 + 50]);
}

test "a window is taken by a click" {
    try chooseWindow(null);
}
test "a window alone, with the card, also where another one lay over it" {
    try chooseWindow(try Shop.card());
}

test "the whole screen and the window in use, at once; nothing without a panel that knows how" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    const v = &d.server;
    var a: Person = undefined;
    try a.init(&d, 100, 100, 200, 200, red & 0xffffff);
    defer a.deinit();
    // The app hears of the key.
    press(&d, &.{key.print});
    d.turn();
    try testing.expect(!v.capture.on);
    try a.hands.expect(&d, "down99 up99", .{});
    var old: Panel = undefined;
    try old.initAs(&d, 2);
    press(&d, &.{key.print});
    try a.hands.expect(&d, "down99 up99", .{});
    old.deinit();
    d.turn();

    var q: Panel = undefined;
    try q.initAs(&d, 3);
    defer q.deinit();
    q.len = 0;
    press(&d, &.{ key.shift, key.print });
    d.turn();
    try testing.expect(!v.capture.on);
    try q.expect(&d, "taken3:1000x600", .{});
    {
        const got = try given(&q);
        defer testing.allocator.free(got);
        try testing.expectEqual(@as(u32, t.background), got[0]);
        try testing.expectEqual(@as(u32, red), got[150 * 1000 + 150]);
    }
    for ([_]u32{ key.meta, key.alt }) |held| {
        press(&d, &.{ held, key.print });
        d.turn();
        try q.expect(&d, "taken2:200x200", .{});
    }
    // Without a window it is the screen.
    v.minimize(wt.windowOf(&a));
    d.turn();
    q.len = 0;
    press(&d, &.{ key.meta, key.print });
    d.turn();
    try q.app.sync(&d);
    try testing.expect(std.mem.find(u8, q.buf[0..q.len], "taken3:1000x600") != null);
    press(&d, &.{key.print});
    d.turn();
    try testing.expect(v.capture.on);
}

test "the mouse pointer is in the picture if it is wanted, and stays wanted" {
    for ([_]?*Card{ null, try Shop.card() }) |card| {
        var d: Desk = try .initWith(testing.allocator, 1000, 600, 120, card);
        defer d.deinit();
        var q: Panel = undefined;
        try q.initAs(&d, 3);
        defer q.deinit();
        go(&d, 500, 300);
        for ([_]bool{ false, true }) |wanted| {
            q.len = 0;
            press(&d, &.{ key.shift, key.print });
            d.turn();
            try q.app.sync(&d);
            const got = try given(&q);
            defer testing.allocator.free(got);
            var other: usize = 0;
            for (got, 0..) |x, i| if (x != t.background) {
                other += 1;
                try testing.expect(@abs(@as(i32, @intCast(i % 1000)) - 510) < 24 and @abs(@as(i32, @intCast(i / 1000)) - 310) < 24);
            };
            try testing.expectEqual(wanted, other > 60);
            try D.capture_pointer(&q.app.conn, q.id, 1);
            try q.app.sync(&d);
        }
    }
}

fn withBar(card: ?*Card) !void {
    var d: Desk = try .initWith(testing.allocator, 1000, 600, 120, card);
    defer d.deinit();
    const v = &d.server;
    var a: Person = undefined;
    try a.init(&d, 100, 100, 200, 200, red & 0xffffff);
    defer a.deinit();
    var q: Panel = undefined;
    try q.initAs(&d, 3);
    defer q.deinit();
    try q.app.sync(&d);
    q.len = 0;
    const c = &q.app.conn;
    try D.capture(c, q.id, D.Way.screen);
    try q.app.sync(&d);
    d.turn();
    try q.expect(&d, "way3+", .{});
    const L = p.zwlr_layer_surface_v1;
    const shell = try q.app.bind(p.zwlr_layer_shell_v1, 3);
    var bar: Plate = try .askAs(&q.app, shell, "capture", .{ .level = 3, .size = .{ 200, 40 }, .on = L.Anchor.bottom, .color = 0xff112233 });
    try bar.draw(&q.app, &d);
    defer bar.deinit();
    // Another one of the panel's isn't seen.
    var other: Plate = try .show(&q.app, &d, shell, .{ .level = 3, .size = .{ 200, 40 }, .on = L.Anchor.top });
    defer other.deinit();
    d.turn();
    try testing.expectEqual(@as(u32, 0xff112233), d.at(500, 580));
    try testing.expectEqual(@as(u32, t.background), d.at(500, 20));
    // It is pressed like any other, and nothing is taken by that.
    go(&d, 500, 580);
    try testing.expect(v.focus.under != null);
    click(&d);
    try testing.expect(v.capture.on);
    go(&d, 500, 20);
    try testing.expect(v.focus.under == null);
    // While an area is drawn it is out of the way.
    try D.capture(c, q.id, D.Way.area);
    try q.app.sync(&d);
    go(&d, 450, 400);
    button(&d, left, true);
    go(&d, 550, 590);
    d.turn();
    try testing.expectEqual(@as(u32, t.background), d.at(500, 580));
    button(&d, left, false);
    d.turn();
    try testing.expectEqual(@as(u32, 0xff112233), d.at(500, 580));
    // Neither the shade nor the bar is in the picture.
    try q.app.sync(&d);
    q.len = 0;
    try D.take(c, q.id);
    try q.app.sync(&d);
    try q.expect(&d, "taken1:101x191 way0", .{});
    const got = try given(&q);
    defer testing.allocator.free(got);
    try expectAll(got, t.background);
    d.rest();
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(500, 20));
    t.reason_len = 0;
    try D.capture(c, q.id, 9);
    try q.app.sync(&d);
    try testing.expect(std.mem.find(u8, t.reason_buf[0..t.reason_len], "way 9") != null);
}

test "the panel's bar is seen beside the frozen screen, and nothing else is" {
    try withBar(null);
}
test "the panel's bar, with the card" {
    try withBar(try Shop.card());
}

test "an open menu is in the picture, and closes" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var a: Person = undefined;
    try a.init(&d, 100, 100, 200, 200, red & 0xffffff);
    defer a.deinit();
    var q: Panel = undefined;
    try q.initAs(&d, 3);
    defer q.deinit();
    go(&d, 150, 150);
    click(&d);
    try a.app.sync(&d);
    const menu = try a.menu(a.win.xdg, 10, 10, 60, 40);
    try p.xdg_popup.grab(&a.app.conn, menu.popup, a.hands.seat, a.hands.press);
    var paper: t.Paper = try .init(&a.app, 60, 40, t.xrgb, green & 0xffffff);
    defer paper.deinit();
    try a.showMenu(&d, menu, &paper);
    try testing.expectEqual(1, d.server.focus.menus.items.len);
    q.len = 0;
    try freeze(&d);
    try testing.expectEqual(0, d.server.focus.menus.items.len);
    press(&d, &.{ key.s, key.enter });
    try q.app.sync(&d);
    const got = try given(&q);
    defer testing.allocator.free(got);
    try testing.expectEqual(@as(u32, green), got[130 * 1000 + 120]);
}

test "it moves softly in and out, looks closely with Shift, and leaves nothing behind" {
    for ([_]?*Card{ null, try Shop.card() }) |card| for ([_]u32{ 120, 150, 240 }) |scale| {
        var d: Desk = try .initWith(testing.allocator, 1000, 600, scale, card);
        defer d.deinit();
        d.dress();
        const v = &d.server;
        var a: Person = undefined;
        try a.init(&d, 60, 60, 200, 200, red & 0xffffff);
        defer a.deinit();
        var q: Panel = undefined;
        try q.initAs(&d, 3);
        defer q.deinit();
        d.rest();
        for (0..2) |round| {
            try freeze(&d);
            try d.checkRedraw();
            drag(&d, .{ 100, 100 }, .{ 400, 300 });
            wt.hold(&d, key.shift);
            for ([_][2]f64{ .{ 400, 300 }, .{ 0, 0 }, .{ 999, 599 }, .{ 500, 10 } }) |at| {
                go(&d, at[0], at[1]);
                d.turn();
                try testing.expect(v.capture.close);
                try d.checkRedraw();
            }
            wt.let(&d, key.shift);
            try testing.expect(!v.capture.close);
            press(&d, &.{key.w});
            d.rest();
            try d.checkRedraw();
            press(&d, &.{key.s});
            d.rest();
            try d.checkRedraw();
            press(&d, &.{if (round == 0) key.escape else key.enter});
            d.turn();
            if (card != null) try testing.expect(v.capture.going != null);
            try d.checkRedraw();
            d.rest();
            try testing.expect(v.capture.shot == null and v.capture.plate == null and v.capture.faces.items.len == 0);
            press(&d, &.{ key.shift, key.print });
            d.turn();
            d.rest();
            try testing.expect(v.capture.flash == null);
        }
        // Another screen size ends it.
        try freeze(&d);
        try d.reshape(.{ .width = 800, .height = 500, .scale = scale, .mhz = 60000 });
        try testing.expect(!v.capture.on and v.capture.shot == null);
        d.turn();
        // So does the end of the panel, once somebody is done with it.
        try freeze(&d);
    };
}

test "a card that crashes ends it" {
    const card = try Shop.card();
    var d: Desk = try .initWith(testing.allocator, 1000, 600, 120, card);
    defer d.deinit();
    var q: Panel = undefined;
    try q.initAs(&d, 3);
    defer q.deinit();
    try freeze(&d);
    card.crash = true;
    d.server.changed();
    d.turn();
    try testing.expect(!d.server.capture.on and d.server.capture.shot == null);
    d.turn();
    try testing.expectEqual(@as(u32, t.background), d.at(500, 300));
}

test "without memory there is no picture, and all goes on" {
    var n: usize = 0;
    while (n < 60) : (n += 1) {
        var d: Desk = try .init(testing.allocator, 400, 300, 120);
        defer d.deinit();
        var q: Panel = undefined;
        try q.initAs(&d, 3);
        defer q.deinit();
        var failing: std.testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = n });
        d.server.capture.gpa = failing.allocator();
        press(&d, &.{ key.meta, key.shift, key.s });
        d.turn();
        drag(&d, .{ 10, 10 }, .{ 50, 50 });
        d.turn();
        press(&d, &.{key.enter});
        d.turn();
        d.server.capture.drop();
        d.server.changed();
        d.turn();
        try testing.expect(!d.server.capture.on);
        if (!failing.has_induced_failure) break;
    } else return error.TooManyAllocations;
}

test "not while a window is in the hand; the mouse gets its arrow back; another shortcut can be chosen" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    const v = &d.server;
    var a: Person = undefined;
    try a.init(&d, 100, 100, 200, 200, red & 0xffffff);
    defer a.deinit();
    var q: Panel = undefined;
    try q.initAs(&d, 3);
    defer q.deinit();
    go(&d, 150, 150);
    wt.hold(&d, key.meta);
    button(&d, left, true);
    go(&d, 200, 200);
    try testing.expect(v.focus.drag != null);
    press(&d, &.{key.print});
    // The panel can ask at any time.
    try D.capture(&q.app.conn, q.id, D.Way.area);
    try q.app.sync(&d);
    d.turn();
    try testing.expect(!v.capture.on and v.capture.wanted == null and v.focus.drag != null);
    button(&d, left, false);
    wt.let(&d, key.meta);
    d.rest();

    go(&d, 800, 500);
    try freeze(&d);
    go(&d, 801, 500);
    try testing.expectEqual(.cross, v.focus.cursor.kind);
    press(&d, &.{key.escape});
    try testing.expectEqual(.arrow, v.focus.cursor.kind);

    const Action = @import("shortcuts.zig").Action;
    const area: Action = .{ .capture = .{ .way = .area } };
    try testing.expectEqual(area, v.focus.own.find(.{ .meta = true, .shift = true }, 's', 6).?);
    v.choose(&.{ .keys = .{ .capture = "Ctrl + Alt + P" } }, &.{}, 12);
    try testing.expectEqual(area, v.focus.own.find(.{ .ctrl = true, .alt = true }, 'p', 6).?);
    try testing.expectEqual(null, v.focus.own.find(.{ .meta = true, .shift = true }, 's', 6));
    // The key that is made for it always does it.
    try testing.expectEqual(area, v.focus.own.find(.{}, 0xff61, 6).?);
}

test "another app can't put something over the frozen screen" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var a: Person = undefined;
    try a.init(&d, 100, 100, 200, 200, red & 0xffffff);
    defer a.deinit();
    var q: Panel = undefined;
    try q.initAs(&d, 3);
    defer q.deinit();
    const shell = try a.app.bind(p.zwlr_layer_shell_v1, 3);
    var bar: Plate = try .askAs(&a.app, shell, "capture", .{ .level = 3, .size = .{ 200, 40 }, .on = p.zwlr_layer_surface_v1.Anchor.bottom, .color = 0xff112233 });
    try bar.draw(&a.app, &d);
    defer bar.deinit();
    d.rest();
    try testing.expectEqual(@as(u32, 0xff112233), d.at(500, 580));
    // It is in the picture, darker than it was, and can't be pressed.
    try freeze(&d);
    d.rest();
    try testing.expect(d.at(500, 580) != 0xff112233);
    go(&d, 500, 580);
    try testing.expect(d.server.focus.under == null);
}

test "the window in use is the one with the keys, not the one in front" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    const v = &d.server;
    var a: Person = undefined;
    try a.init(&d, 100, 100, 200, 200, red & 0xffffff);
    defer a.deinit();
    var b: Person = undefined;
    try b.init(&d, 500, 100, 300, 100, green & 0xffffff);
    defer b.deinit();
    var q: Panel = undefined;
    try q.initAs(&d, 3);
    defer q.deinit();
    q.len = 0;
    v.choose(&.{ .focus = .hover }, &.{}, 12);
    go(&d, 150, 150);
    v.focus.aim(v, v.time);
    v.focus.hover(v);
    v.time +%= 1000;
    d.turn();
    try testing.expect(v.activeWindow().? == wt.windowOf(&a) and v.windows.items[v.windows.items.len - 1] == wt.windowOf(&b));
    try q.app.sync(&d);
    q.len = 0;
    press(&d, &.{ key.meta, key.print });
    d.turn();
    try q.expect(&d, "taken2:200x200", .{});
}

fn lookClosely(card: ?*Card) !void {
    var d: Desk = try .initWith(testing.allocator, 1000, 600, 120, card);
    defer d.deinit();
    const v = &d.server;
    var a: Person = undefined;
    try a.init(&d, 100, 100, 200, 200, red & 0xffffff);
    defer a.deinit();
    var q: Panel = undefined;
    try q.initAs(&d, 3);
    defer q.deinit();
    go(&d, 250, 200);
    try freeze(&d);
    d.rest();
    const spot = [2]i32{ 250 + 22 + 20, 200 + 22 + 20 };
    const far = [2]i32{ 250 + 22 + 60, 200 + 22 + 60 };
    const dark = d.at(far[0], far[1]);
    try testing.expect(d.at(spot[0], spot[1]) != red and dark != red);
    // Large and as bright as it was, also over what isn't the window.
    wt.hold(&d, key.shift);
    d.rest();
    try testing.expectEqual(@as(u32, red), d.at(spot[0], spot[1]));
    try testing.expectEqual(@as(u32, red), d.at(far[0], far[1]));
    // Not when a window is chosen, and again afterwards.
    press(&d, &.{key.w});
    d.rest();
    try testing.expect(d.at(far[0], far[1]) != red);
    press(&d, &.{key.a});
    d.rest();
    try testing.expectEqual(@as(u32, red), d.at(far[0], far[1]));
    // At the lower right corner it goes to the other side.
    go(&d, 995, 595);
    d.rest();
    try testing.expect(d.at(995 - 22 - 90, 595 - 22 - 90) == t.background);
    wt.let(&d, key.shift);
    d.rest();
    try testing.expect(d.at(995 - 22 - 90, 595 - 22 - 90) != t.background);
    try testing.expect(v.capture.on);
}

test "with Shift it shows closely what the mouse is on" {
    try lookClosely(null);
    try lookClosely(try Shop.card());
}
