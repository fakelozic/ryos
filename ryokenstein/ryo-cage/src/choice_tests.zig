//! What a person chooses in Settings counts at once, for every app that is open.

const std = @import("std");
const zui = @import("zui");
const p = zui.wl.protocol;
const more = @import("more");
const testing = std.testing;
const t = @import("tests.zig");
const Desk = t.Desk;
const it = @import("input_tests.zig");
const Person = it.Person;
const go = it.go;
const wt = @import("window_tests.zig");
const key = wt.key;
const windowOf = wt.windowOf;
const expectPlace = wt.expectPlace;
const Choices = @import("choices.zig").Choices;
const Places = @import("places.zig").Places;
const Wishes = @import("wishes.zig").Wishes;
const private_file = zui.os.private_file;

const left = 0x110;

fn choose(d: *Desk, c: Choices) void {
    d.server.choose(&c, &.{}, 12);
    d.turn();
}

test "snapping can be turned off, and the keys follow a click or the mouse" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var a: Person = undefined;
    try a.init(&d, 100, 90, 300, 200, 0xff0000);
    defer a.deinit();
    var b: Person = undefined;
    try b.init(&d, 600, 90, 300, 200, 0xff00);
    defer b.deinit();
    choose(&d, .{ .snap = false, .focus = .click });
    go(&d, 650, 100);
    wt.down(&d, left);
    try b.app.sync(&d);
    try p.xdg_toplevel.move(&b.app.conn, b.win.toplevel, b.hands.seat, b.hands.press);
    try b.app.sync(&d);
    go(&d, 999, 300);
    try testing.expectEqual(null, d.server.focus.drag.?.how.move.drop);
    choose(&d, .{ .focus = .click });
    go(&d, 998, 300);
    try testing.expect(d.server.focus.drag.?.how.move.drop != null);
    go(&d, 650, 300);
    wt.up(&d, left);
    d.turn();

    const hover = struct {
        fn hover(desk: *Desk) void {
            go(desk, 150, 150);
            desk.server.focus.aim(&desk.server, desk.server.time);
            desk.server.focus.hover(&desk.server);
            desk.server.time +%= 1000;
            desk.turn();
        }
    }.hover;
    hover(&d);
    try testing.expectEqual(windowOf(&b), d.server.activeWindow().?);
    choose(&d, .{ .focus = .hover });
    hover(&d);
    try testing.expectEqual(windowOf(&a), d.server.activeWindow().?);
}

test "every app hears of another layout and of keys that repeat faster, once" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var k: Person = undefined;
    try k.init(&d, 100, 90, 300, 200, 0xff0000);
    defer k.deinit();
    choose(&d, .{ .keyboard = .{ .delay = 400, .rate = 20 } });
    try k.hands.expect(&d, "repeat20/400", .{});
    choose(&d, .{ .keyboard = .{ .delay = 400, .rate = 20 } });
    try k.hands.expect(&d, "", .{});

    // Caps Lock stays on, and a key that is held stays down.
    const caps = 58;
    wt.press(&d, &.{caps});
    wt.hold(&d, key.shift);
    try k.hands.forget(&d);
    const old = k.hands.keymap.?.size;
    d.server.focus.setKeyboard(&d.server, try .init(.{ .layout = "de" }));
    try k.hands.expect(&d, "mods1/2", .{});
    try testing.expect(k.hands.keymap.?.size != old);
    wt.let(&d, key.shift);
    // Y and Z changed their places.
    try testing.expectEqual(@as(u32, 'z'), d.server.focus.keyboard.plain(21));
    try testing.expect(!k.app.broken);
}

test "the keys for the clipboard's history are those that were chosen" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    const own = &d.server.focus.own;
    const clipboard = @import("shortcuts.zig").Action{ .panel = .clipboard };
    try testing.expectEqual(clipboard, own.find(.{ .meta = true }, 'v', 6).?);
    choose(&d, .{ .keys = .{ .clipboard = "Ctrl + Alt + H" } });
    try testing.expectEqual(clipboard, own.find(.{ .ctrl = true, .alt = true }, 'h', 6).?);
    try testing.expectEqual(null, own.find(.{ .meta = true }, 'v', 6));
    choose(&d, .{ .keys = .{ .clipboard = "" } });
    try testing.expectEqual(null, own.find(.{ .meta = true }, 'v', 6));
}

test "two clicks are a double click for as long as the person chose" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var k: Person = undefined;
    try k.init(&d, 100, 90, 300, 200, 0xff0000);
    defer k.deinit();
    const w = windowOf(&k);
    d.dress();
    try @import("scene_tests.zig").frame(&k, &d);
    choose(&d, .{ .mouse = .{ .double = 200 } });
    const at = w.place();
    go(&d, @floatFromInt(at.x0 + 60), @floatFromInt(at.y0 + 10));
    for ([_]u32{ 1000, 1300, 1450 }, [_]bool{ false, false, true }) |time, large| {
        d.server.time = time;
        d.server.focus.button(&d.server, time, left, true);
        d.server.focus.button(&d.server, time, left, false);
        d.turn();
        try testing.expectEqual(large, w.want.maximized);
    }
}

test "the pointer is white or black, at once and at every size of the screen" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    const v = &d.server;
    const middle = struct {
        fn of(s: *@import("server.zig").Server) !u32 {
            const i = try s.cursors.get(s.gpa, .arrow);
            const x: usize = @intCast(i.tip[0] + 1);
            return i.pixels[(@as(usize, @intCast(i.tip[1])) + 6) * i.width + x];
        }
    }.of;
    try testing.expectEqual(@as(u32, 0xffffffff), try middle(v));
    var version = v.focus.cursor_version;
    choose(&d, .{ .mouse = .{ .pointer = .black } });
    try testing.expectEqual(@as(u32, 0xff000000), try middle(v));
    try testing.expect(v.focus.cursor_version == version + 1);
    version = v.focus.cursor_version;
    // Another choice leaves it as it is.
    choose(&d, .{ .mouse = .{ .pointer = .black, .double = 300 } });
    try testing.expectEqual(version, v.focus.cursor_version);
    var to = v.screen.shape();
    to.scale = 240;
    try v.reshape(to);
    try testing.expectEqual(@as(u32, 0xff000000), try middle(v));
    choose(&d, .{});
    try testing.expectEqual(@as(u32, 0xffffffff), try middle(v));
}

test "a new window opens where the last one of its app was" {
    const gpa = testing.allocator;
    const dir = try private_file.testing_dir.make("ryo-last-place");
    defer private_file.testing_dir.removeTree(dir.slice()) catch {};
    const places: Places = .{ .path = try .join(&.{ dir.slice(), "places.zon" }) };
    var d: Desk = try .init(gpa, 1000, 600, 120);
    defer d.deinit();
    d.server.places = places;
    const Named = struct {
        fn open(k: *Person, desk: *Desk, app: []const u8) !void {
            k.app = try .init(desk);
            try k.hands.init(&k.app, 9);
            k.win = try .init(&k.app, desk);
            try p.xdg_toplevel.set_app_id(&k.app.conn, k.win.toplevel, app);
            k.paper = try .init(&k.app, 300, 200, t.xrgb, 0xff0000);
            try k.win.show(&k.app, desk, &k.paper);
        }
    };
    var a: Person = undefined;
    try Named.open(&a, &d, "buzz");
    try expectPlace(&a, 350, 200, 300, 200);
    windowOf(&a).x = 40;
    windowOf(&a).y = 60;
    // It fills half of the screen when it is closed: its own place counts.
    wt.press(&d, &.{ key.meta, key.left });
    try wt.follow(&a, &d);
    a.deinit();
    d.turn();
    try testing.expectEqual([2]i32{ 40, 60 }, places.of(gpa, "buzz", .{ 300, 200 }).?);
    try Named.open(&a, &d, "buzz");
    defer a.deinit();
    try expectPlace(&a, 40, 60, 300, 200);
    // A second one isn't put exactly over it, and another app goes its own way.
    var b: Person = undefined;
    try Named.open(&b, &d, "buzz");
    defer b.deinit();
    try testing.expect(windowOf(&b).x != 40);
    var c: Person = undefined;
    try Named.open(&c, &d, "folio");
    defer c.deinit();
    try testing.expect(windowOf(&c).x != 40);
    // From a screen that was larger.
    places.keep(gpa, "far", .{ 5000, -300 }, .{ 300, 200 });
    var e: Person = undefined;
    try Named.open(&e, &d, "far");
    defer e.deinit();
    try expectPlace(&e, 700, 0, 300, 200);
}

test "both files count together, and one with a mistake leaves all as it was" {
    const gpa = testing.allocator;
    const dir = try private_file.testing_dir.make("ryo-wishes");
    defer private_file.testing_dir.removeTree(dir.slice()) catch {};
    const style = try zui.os.sys.Path.join(&.{ dir.slice(), "style.zon" });
    const chosen = try zui.os.sys.Path.join(&.{ dir.slice(), "settings.zon" });
    var line: [300]u8 = undefined;
    const block = [_:null]?[*:0]const u8{(try std.fmt.bufPrintSentinel(&line, "XDG_STATE_HOME={s}", .{dir.slice()}, 0)).ptr};
    const Heard = struct {
        var count: usize = 0;
        fn say(_: []const u8) void {
            count += 1;
        }
    };
    var d: Desk = try .init(gpa, 1000, 600, 120);
    defer d.deinit();
    var w: Wishes = try .init(gpa, .{ .block = &block }, style.z(), chosen.z(), &Heard.say);
    defer w.deinit();
    w.grant(&d.server, 12);
    try testing.expectEqual(.night, d.server.scene.style.look);
    try testing.expect(d.server.places != null and !w.followsClock());

    try private_file.replace(style.slice(), ".{ .bar = .{ .height = 50 } }");
    try private_file.replace(chosen.slice(), ".{ .mode = .auto, .place = .middle, .keyboard = .{ .layout = \"us(intl)\" }, .wall = .{ .name = \"deep\" } }");
    w.stirred(0);
    w.stirred(1);
    w.grant(&d.server, 12);
    try testing.expectEqual(.day, d.server.scene.style.look);
    try testing.expectEqual(@as(i32, 50), d.server.barHeight());
    try testing.expectEqual(.deep, d.server.scene.wants.name);
    try testing.expect(d.server.places == null and w.followsClock());
    w.grant(&d.server, 23);
    try testing.expectEqual(.night, d.server.scene.style.look);
    try testing.expect(!d.server.scene.wants.look.light);

    try testing.expectEqual(0, Heard.count);
    try private_file.replace(chosen.slice(), ".{ .mode = .purple }");
    w.stirred(1);
    w.grant(&d.server, 12);
    try testing.expectEqual(.day, d.server.scene.style.look);
    try testing.expectEqual(1, Heard.count);
    // Another file in the folder: nobody hears of the same mistake again.
    w.stirred(1);
    try testing.expectEqual(1, Heard.count);
    // A layout nobody knows is said once, and the keys go on working.
    try private_file.replace(chosen.slice(), ".{ .keyboard = .{ .layout = \"klingon\" } }");
    w.stirred(1);
    w.grant(&d.server, 12);
    w.grant(&d.server, 12);
    try testing.expectEqual(2, Heard.count);
    try testing.expectEqual(@as(u32, 'q'), d.server.focus.keyboard.plain(key.q));
}

test "a display that is tried out goes back by itself, and one left over from last time doesn't count" {
    const gpa = testing.allocator;
    const dir = try private_file.testing_dir.make("ryo-trial");
    defer private_file.testing_dir.removeTree(dir.slice()) catch {};
    const chosen = try zui.os.sys.Path.join(&.{ dir.slice(), "settings.zon" });
    const none = try zui.os.sys.Path.join(&.{ dir.slice(), "style.zon" });
    const Quiet = struct {
        fn say(_: []const u8) void {}
    };
    try private_file.replace(chosen.slice(), ".{ .trial = .{ .name = \"DP-1\", .scale = 200 } }");
    var w: Wishes = try .init(gpa, undefined, none.z(), chosen.z(), &Quiet.say);
    defer w.deinit();
    const now = zui.os.sys.monoNs();
    try testing.expect(w.display("DP-1", now) == null and w.due(now) == null);

    try private_file.replace(chosen.slice(), ".{ .trial = .{ .name = \"DP-1\", .scale = 150 } }");
    w.stirred(1);
    const ends = w.due(now).?;
    try testing.expect(ends > now + 15 * std.time.ns_per_s);
    try testing.expectEqual(150, w.display("DP-1", now).?.scale);
    try testing.expectEqual(null, w.display("DP-2", now));
    // Something else is changed meanwhile: it doesn't get longer for that.
    try private_file.replace(chosen.slice(), ".{ .snap = false, .trial = .{ .name = \"DP-1\", .scale = 150 } }");
    w.stirred(1);
    try testing.expectEqual(ends, w.due(now).?);
    try testing.expect(w.display("DP-1", ends) == null and w.due(ends) == null);
}

test "windows can open at once, while the rest still moves" {
    const card = try @import("card_tests.zig").Shop.card();
    var d: Desk = try .initWith(testing.allocator, 600, 400, 120, card);
    defer d.deinit();
    d.dress();
    choose(&d, .{ .open = .instant });
    var k: Person = undefined;
    try k.init(&d, 50, 50, 200, 200, 0x00ff00);
    defer k.deinit();
    const w = windowOf(&k);
    try testing.expect(!w.dress.moving);
    wt.press(&d, &.{ key.meta, key.left });
    try wt.follow(&k, &d);
    try testing.expect(w.dress.moving);
}

test "another resolution, scale or beat counts at once, and no window is lost" {
    for ([_]bool{ false, true }) |with_card| {
        const card = if (with_card) @import("card_tests.zig").Shop.card() catch continue else null;
        var d: Desk = try .initWith(testing.allocator, 1000, 600, 120, card);
        defer d.deinit();
        var a: Person = undefined;
        try a.init(&d, 0, 0, 300, 200, 0xff0000);
        defer a.deinit();
        wt.press(&d, &.{ key.meta, key.left });
        try wt.follow(&a, &d);
        var b: Person = undefined;
        try b.init(&d, 690, 390, 300, 200, 0x00ff00);
        defer b.deinit();
        go(&d, 900, 500);
        try b.hands.forget(&d);
        const period = d.server.screen.period;

        try d.reshape(.{ .width = 800, .height = 480, .scale = 150, .mhz = 60_000 });
        try testing.expect(d.server.screen.period > period);
        try wt.follow(&a, &d);
        try testing.expectEqual([2]i32{ 320, 384 }, a.app.last_size);
        try expectPlace(&a, 0, 0, 320, 384);
        try expectPlace(&b, 340, 184, 300, 200);
        // The mouse is where the screen ends.
        try testing.expectEqual([2]f64{ 799, 479 }, d.server.pointer);
        d.turn();
        try testing.expectEqual(@as(u32, 0xff00ff00), d.at(700, 400));
        try testing.expectEqual(@as(u32, 0xffff0000), d.at(10, 470));
        try d.checkRedraw();

        // Back again, and larger. A window in the hand is let go.
        go(&d, 500, 300);
        wt.hold(&d, key.meta);
        wt.down(&d, left);
        go(&d, 520, 300);
        try testing.expect(d.server.focus.drag != null);
        try d.reshape(.{ .width = 1000, .height = 600, .scale = 120, .mhz = 144_000 });
        try testing.expect(d.server.focus.drag == null);
        wt.up(&d, left);
        wt.let(&d, key.meta);
        try wt.follow(&a, &d);
        try expectPlace(&a, 0, 0, 500, 600);
        // It was dragged, so it stays there.
        try expectPlace(&b, 356, 184, 300, 200);
        try d.checkRedraw();
        // What a small screen pushes aside comes back, also when it filled the screen meanwhile.
        windowOf(&b).x, windowOf(&b).y = .{ 690, 390 };
        const small: @import("screen.zig").Shape = .{ .width = 800, .height = 480, .scale = 150, .mhz = 60_000 };
        const large: @import("screen.zig").Shape = .{ .width = 1000, .height = 600, .scale = 120, .mhz = 144_000 };
        d.server.toggleMaximized(windowOf(&b));
        try wt.follow(&b, &d);
        try d.reshape(small);
        try wt.follow(&b, &d);
        d.server.toggleMaximized(windowOf(&b));
        try wt.follow(&b, &d);
        try expectPlace(&b, 340, 184, 300, 200);
        try d.reshape(large);
        try expectPlace(&b, 690, 390, 300, 200);
        // But one that somebody moved meanwhile stays.
        try d.reshape(small);
        try expectPlace(&b, 340, 184, 300, 200);
        go(&d, 700, 400);
        wt.hold(&d, key.meta);
        wt.down(&d, left);
        go(&d, 600, 350);
        wt.up(&d, left);
        wt.let(&d, key.meta);
        const moved = windowOf(&b).place();
        try testing.expect(moved.x0 < 340);
        try d.reshape(large);
        try expectPlace(&b, moved.x0, moved.y0, 300, 200);
        try testing.expect(!a.app.broken and !b.app.broken);
    }
}

test "a maximized window gets no larger than its app allows, and stays where it was" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var k: Person = undefined;
    try k.init(&d, 100, 90, 300, 200, 0xff0000);
    defer k.deinit();
    try p.xdg_toplevel.set_max_size(&k.app.conn, k.win.toplevel, 400, 0);
    try k.win.show(&k.app, &d, &k.paper);
    const w = windowOf(&k);
    // Its middle stays, then the screen's edge stops it.
    for ([_]i32{ 100, 690 }, [_]i32{ 50, 600 }) |from, to| {
        w.x = from;
        d.server.toggleMaximized(w);
        try wt.follow(&k, &d);
        try expectPlace(&k, to, 0, 400, 600);
        d.server.toggleMaximized(w);
        try wt.follow(&k, &d);
        try expectPlace(&k, from, 90, 300, 200);
    }
}

test "apps hear of the new screen, and which pictures are sharp on it" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    d.server.screen.modes = &.{ .{ .width = 1000, .height = 600, .mhz = 144_000, .best = true }, .{ .width = 800, .height = 480, .mhz = 60_000 } };
    var a: t.App = try .init(&d);
    defer a.deinit();
    const output = try a.bind(p.wl_output, 4);
    const sizes = try p.zxdg_output_manager_v1.get_xdg_output(&a.conn, try a.bind(p.zxdg_output_manager_v1, 3), output);
    const s = try p.wl_compositor.create_surface(&a.conn, a.compositor);
    const sharp = try p.wp_fractional_scale_manager_v1.get_fractional_scale(&a.conn, try a.bind(p.wp_fractional_scale_manager_v1, 1), s);
    try a.conn.flush();
    d.turn();
    const Heard = struct { modes: [4][3]i32 = undefined, count: usize = 0, logical: [2]i32 = .{ 0, 0 }, scale: u32 = 0, whole: i32 = 0, dones: usize = 0 };
    const listen = struct {
        fn listen(app: *t.App, out: u32, size: u32, fine: u32) !Heard {
            var h: Heard = .{};
            while (try app.conn.next()) |m| {
                if (m.id == out) if (try m.as(p.wl_output)) |e| switch (e) {
                    .mode => |x| {
                        h.modes[h.count] = .{ x.width, x.refresh, @intCast(x.flags) };
                        h.count += 1;
                    },
                    .done => h.dones += 1,
                    .scale => |x| h.whole = x.factor,
                    else => {},
                };
                if (m.id == size) if (try m.as(p.zxdg_output_v1)) |e| if (e == .logical_size) {
                    h.logical = .{ e.logical_size.width, e.logical_size.height };
                };
                if (m.id == fine) if (try m.as(p.wp_fractional_scale_v1)) |e| {
                    h.scale = e.preferred_scale.scale;
                };
            }
            return h;
        }
    }.listen;
    var h = try listen(&a, output, sizes, sharp);
    try testing.expectEqualDeep(&[_][3]i32{ .{ 800, 60_000, 0 }, .{ 1000, 144_000, 3 } }, h.modes[0..h.count]);
    try testing.expectEqual(@as(u32, 120), h.scale);
    try d.reshape(.{ .width = 800, .height = 480, .scale = 150, .mhz = 60_000 });
    d.turn();
    h = try listen(&a, output, sizes, sharp);
    try testing.expectEqualDeep(&[_][3]i32{ .{ 1000, 144_000, 2 }, .{ 800, 60_000, 1 } }, h.modes[0..h.count]);
    try testing.expectEqual([2]i32{ 640, 384 }, h.logical);
    try testing.expectEqual(@as(u32, 150), h.scale);
    try testing.expectEqual(@as(i32, 2), h.whole);
    try testing.expectEqual(1, h.dones);
}

test "an app may have our keys too while it is in use" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var k: Person = undefined;
    try k.init(&d, 100, 90, 300, 200, 0xff0000);
    defer k.deinit();
    const I = more.zwp_keyboard_shortcuts_inhibit_manager_v1;
    const all = try I.inhibit_shortcuts(&k.app.conn, try k.app.bind(I, 1), k.win.surface, k.hands.seat);
    try k.hands.forget(&d);
    wt.press(&d, &.{ key.meta, key.d });
    try k.hands.expect(&d, "down125 mods64/0 down32 up32 up125 mods0/0", .{});
    try testing.expect(!d.server.bare);
    // But never the way out of an app that hangs.
    wt.press(&d, &.{ key.meta, key.ctrl, key.esc });
    try testing.expect(d.server.focus.killing);
    wt.press(&d, &.{key.esc});
    try more.zwp_keyboard_shortcuts_inhibitor_v1.destroy(&k.app.conn, all);
    try k.app.sync(&d);
    wt.press(&d, &.{ key.meta, key.d });
    try testing.expect(d.server.bare);
    try testing.expect(!k.app.broken);
}
