//! A window whose page is a part that commits on its own, as Firefox does it: frame and page must
//! count together, and an app that doesn't play along must not be waited for.

const std = @import("std");
const zui = @import("zui");
const p = zui.wl.protocol;
const more = @import("more");
const testing = std.testing;
const build_options = @import("build_options");
const t = @import("tests.zig");
const Desk = t.Desk;
const Paper = t.Paper;
const Person = @import("input_tests.zig").Person;
const go = @import("input_tests.zig").go;
const wt = @import("window_tests.zig");
const key = wt.key;
const windowOf = wt.windowOf;
const expectPlace = wt.expectPlace;
const Shop = @import("card_tests.zig").Shop;
const Card = @import("card.zig").Card;
const Rect = @import("region.zig").Rect;

const green = 0x00ff00;
const blue = 0x0000ff;
const right = 0x111;

/// A window with a black frame, and a page over all of it.
const Browser = struct {
    k: Person,
    page: u32,
    part: u32,
    viewport: u32,
    paper: ?Paper = null,

    fn init(b: *Browser, d: *Desk, x: i32, y: i32, w: i32, h: i32) !void {
        try b.k.init(d, x, y, w, h, 0);
        const a = &b.k.app;
        b.paper = null;
        b.page = try p.wl_compositor.create_surface(&a.conn, a.compositor);
        b.part = try p.wl_subcompositor.get_subsurface(&a.conn, a.subcompositor, b.page, b.k.win.surface);
        b.viewport = try p.wp_viewporter.get_viewport(&a.conn, a.viewporter, b.page);
        try p.wl_subsurface.set_desync(&a.conn, b.part);
        try b.frame(w, h);
        try b.draw(w, h, green);
        try a.sync(d);
    }

    fn deinit(b: *Browser) void {
        if (b.paper) |*it| it.deinit();
        b.k.deinit();
    }

    /// The window's own picture and size.
    fn frame(b: *Browser, w: i32, h: i32) !void {
        const k = &b.k;
        k.paper.deinit();
        k.paper = try .init(&k.app, w, h, t.xrgb, 0);
        try p.xdg_surface.set_window_geometry(&k.app.conn, k.win.xdg, 0, 0, w, h);
        try t.present(&k.app, k.win.surface, &k.paper);
    }

    /// The page, drawn for this size.
    fn draw(b: *Browser, w: i32, h: i32, color: u32) !void {
        if (b.paper) |*it| it.deinit();
        b.paper = try .init(&b.k.app, w, h, t.xrgb, color);
        try p.wp_viewport.set_destination(&b.k.app.conn, b.viewport, w, h);
        try t.present(&b.k.app, b.page, &b.paper.?);
    }

    /// The same page once more, and only this part of it is new.
    fn touch(b: *Browser, r: Rect) !void {
        const conn = &b.k.app.conn;
        try p.wl_surface.attach(conn, b.page, b.paper.?.buffer, 0, 0);
        try p.wl_surface.damage_buffer(conn, b.page, r.x0, r.y0, r.width(), r.height());
        try p.wl_surface.commit(conn, b.page);
    }

    /// Somebody pulls at the right lower corner, and the app has heard of it.
    fn pull(b: *Browser, d: *Desk, x: f64, y: f64) !void {
        const a = &b.k.app;
        wt.hold(d, key.meta);
        go(d, x, y);
        wt.down(d, right);
        try a.sync(d);
        // The line between two halves stays where it is until the hand moves: nothing to tell yet.
        b.k.win.ack(a) catch |err| if (err != error.NoConfigure) return err;
        try p.wl_surface.commit(&a.conn, b.k.win.surface);
        try a.sync(d);
    }

    /// The page calls this much of itself solid from its next commit on.
    fn solid(b: *Browser, w: i32, h: i32) !void {
        const a = &b.k.app;
        const all = try p.wl_compositor.create_region(&a.conn, a.compositor);
        try p.wl_region.add(&a.conn, all, 0, 0, w, h);
        try p.wl_surface.set_opaque_region(&a.conn, b.page, all);
        try p.wl_region.destroy(&a.conn, all);
    }

    /// The old page, stretched to this size. The app asks when to go on.
    fn stretch(b: *Browser, w: i32, h: i32) !void {
        const conn = &b.k.app.conn;
        try p.wp_viewport.set_destination(conn, b.viewport, w, h);
        _ = try p.wl_surface.frame(conn, b.page);
        try p.wl_surface.commit(conn, b.page);
    }
};

/// Time goes by, picture by picture.
fn wait(d: *Desk, millis: u64) void {
    const until = d.now + millis * std.time.ns_per_ms;
    while (d.now < until) {
        d.now += 5 * std.time.ns_per_ms;
        d.server.scene.now = d.now;
        d.server.time = @truncate(d.now / std.time.ns_per_ms);
        _ = d.server.settle(true);
        d.server.shown(d.now);
    }
}

test "a window's new size counts together with its page" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var b: Browser = undefined;
    try b.init(&d, 100, 80, 100, 80);
    defer b.deinit();
    const a = &b.k.app;
    try expectPlace(&b.k, 100, 80, 100, 80);
    try testing.expectEqual(null, d.server.due(0));

    try b.frame(200, 150);
    // One more that says nothing about the size.
    try p.wl_surface.commit(&a.conn, b.k.win.surface);
    try a.sync(&d);
    try expectPlace(&b.k, 100, 80, 100, 80);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(199, 159));
    try testing.expectEqual(@as(u32, t.background), d.at(200, 100));
    // The old page in the new size isn't it yet. The app hears of the next picture all the same.
    const heard = a.frames;
    try b.stretch(200, 150);
    try a.sync(&d);
    try expectPlace(&b.k, 100, 80, 100, 80);
    try testing.expectEqual(@as(u32, t.background), d.at(200, 100));
    try testing.expectEqual(heard + 1, a.frames);
    // Nor is a new picture that is still as large as the old one.
    try t.present(a, b.page, &b.paper.?);
    try a.sync(&d);
    try expectPlace(&b.k, 100, 80, 100, 80);
    try b.draw(200, 150, blue);
    try a.sync(&d);
    try expectPlace(&b.k, 100, 80, 200, 150);
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(299, 229));
    try testing.expect(windowOf(&b.k).pair == null);
    try d.checkRedraw();

    // The page was first: nothing to wait for.
    try b.draw(100, 80, green);
    try a.sync(&d);
    try b.frame(100, 80);
    try a.sync(&d);
    try expectPlace(&b.k, 100, 80, 100, 80);

    // Another size while it waits: the page must fit the last one.
    try b.frame(120, 100);
    try b.frame(140, 100);
    try b.draw(120, 100, blue);
    try a.sync(&d);
    try expectPlace(&b.k, 100, 80, 100, 80);
    try b.draw(140, 100, blue);
    try a.sync(&d);
    try expectPlace(&b.k, 100, 80, 140, 100);
    // But if the page fitted the one before, that one counts first.
    try b.frame(120, 100);
    try b.draw(120, 100, blue);
    try b.frame(160, 100);
    try a.sync(&d);
    try expectPlace(&b.k, 100, 80, 120, 100);
    try b.draw(160, 100, blue);
    try a.sync(&d);
    try expectPlace(&b.k, 100, 80, 160, 100);
    // What the page did in step with its window comes before what it did later.
    try p.wl_subsurface.set_sync(&a.conn, b.part);
    try b.draw(30, 30, green);
    try p.wl_subsurface.set_desync(&a.conn, b.part);
    try p.wl_subsurface.set_sync(&a.conn, b.part);
    try b.draw(160, 100, green);
    try b.frame(160, 100);
    try p.wl_subsurface.set_desync(&a.conn, b.part);
    try a.sync(&d);
    try b.frame(120, 90);
    try p.wl_subsurface.set_sync(&a.conn, b.part);
    try b.draw(30, 30, blue);
    try p.wl_surface.commit(&a.conn, b.k.win.surface);
    try p.wl_subsurface.set_desync(&a.conn, b.part);
    try b.draw(120, 90, green);
    try a.sync(&d);
    try expectPlace(&b.k, 100, 80, 120, 90);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(219, 169));
    try testing.expect(!a.broken);
}

test "a page that never fits is waited for only so long" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var b: Browser = undefined;
    try b.init(&d, 100, 80, 100, 80);
    defer b.deinit();
    const a = &b.k.app;
    const v = &d.server;
    v.time = std.math.maxInt(u32) - 20;
    try b.frame(200, 150);
    try a.sync(&d);
    // The clock starts again from 0 meanwhile.
    try testing.expectEqual(@as(?u32, 150), v.due(v.time));
    v.time +%= 149;
    d.turn();
    try expectPlace(&b.k, 100, 80, 100, 80);
    try testing.expectEqual(@as(?u32, 1), v.due(v.time));
    v.time +%= 1;
    try testing.expectEqual(@as(?u32, 0), v.due(v.time));
    try testing.expectEqual(@as(?u32, 0), v.due(v.time +% 5));
    d.turn();
    try expectPlace(&b.k, 100, 80, 200, 150);
    try testing.expectEqual(@as(u32, 0xff000000), d.at(250, 200));
    try testing.expectEqual(null, v.due(v.time));
}

test "while a window waits for its page, either may end or hide" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    for (0..7) |how| {
        errdefer std.debug.print("way {d}\n", .{how});
        var b: Browser = undefined;
        try b.init(&d, 100, 80, 100, 80);
        const a = &b.k.app;
        const conn = &a.conn;
        try b.frame(200, 150);
        try b.stretch(200, 150);
        try a.sync(&d);
        try expectPlace(&b.k, 100, 80, 100, 80);
        const w = windowOf(&b.k);
        switch (how) {
            0 => try p.wl_subsurface.destroy(conn, b.part),
            1 => {
                try p.wl_surface.attach(conn, b.page, 0, 0, 0);
                try p.wl_surface.commit(conn, b.page);
            },
            2 => {
                try p.wl_subsurface.destroy(conn, b.part);
                try p.wl_surface.destroy(conn, b.page);
            },
            3 => {
                try p.wl_surface.attach(conn, b.k.win.surface, 0, 0, 0);
                try p.wl_surface.commit(conn, b.k.win.surface);
            },
            // In step from now on, so it can't come before the window.
            4 => try p.wl_subsurface.set_sync(conn, b.part),
            // The whole app.
            5 => {},
            else => try p.xdg_toplevel.destroy(conn, b.k.win.toplevel),
        }
        if (how != 5) try a.sync(&d);
        if (how < 3) try expectPlace(&b.k, 100, 80, 200, 150);
        if (how == 3) try testing.expect(!w.shown and w.pair == null);
        if (how == 4) {
            // Nobody woke up right on time.
            d.server.time +%= 170;
            d.turn();
            try expectPlace(&b.k, 100, 80, 200, 150);
        }
        try testing.expect(!a.broken);
        b.deinit();
        d.turn();
        try testing.expectEqual(@as(usize, 0), d.server.clients.items.len);
    }
}

test "only a page that covers its window is waited for" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var b: Browser = undefined;
    try b.init(&d, 100, 80, 100, 80);
    defer b.deinit();
    const a = &b.k.app;
    // A film in a corner of it.
    try b.draw(50, 40, blue);
    try b.frame(200, 150);
    try a.sync(&d);
    try expectPlace(&b.k, 100, 80, 200, 150);
    // In step with its window: it comes with it.
    try b.draw(200, 150, blue);
    try p.wl_subsurface.set_sync(&a.conn, b.part);
    try b.frame(100, 80);
    try a.sync(&d);
    try expectPlace(&b.k, 100, 80, 100, 80);
}

test "on a finer screen a page has more pixels, and fits all the same" {
    var d: Desk = try .init(testing.allocator, 500, 400, 150);
    defer d.deinit();
    var b: Browser = undefined;
    try b.init(&d, 40, 40, 100, 80);
    defer b.deinit();
    const a = &b.k.app;
    try b.frame(120, 80);
    try a.sync(&d);
    try expectPlace(&b.k, 40, 40, 100, 80);
    b.paper.?.deinit();
    b.paper = try .init(a, 150, 100, t.xrgb, blue);
    try p.wp_viewport.set_destination(&a.conn, b.viewport, 120, 80);
    try t.present(a, b.page, &b.paper.?);
    try a.sync(&d);
    try expectPlace(&b.k, 40, 40, 120, 80);
    // And one that was drawn so is found again.
    try b.frame(100, 80);
    try a.sync(&d);
    try expectPlace(&b.k, 40, 40, 120, 80);
}

test "in the hand a window is as large as its page, whatever its frame says" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var b: Browser = undefined;
    try b.init(&d, 100, 80, 100, 80);
    defer b.deinit();
    const a = &b.k.app;
    const w = windowOf(&b.k);
    try b.pull(&d, 190, 150);
    go(&d, 210, 160);
    try a.sync(&d);
    try testing.expectEqual([2]i32{ 120, 90 }, a.last_size);
    try b.k.win.ack(a);
    // The frame is first, and black where the page isn't yet: nobody sees that.
    try b.frame(120, 90);
    try a.sync(&d);
    try testing.expect(w.leads != null and w.pair == null);
    try expectPlace(&b.k, 100, 80, 100, 80);
    // The old page in the new size isn't seen either.
    try b.stretch(120, 90);
    try a.sync(&d);
    try testing.expect(w.pair != null);
    try expectPlace(&b.k, 100, 80, 100, 80);
    // The app goes on to another size before it drew this one.
    try b.draw(130, 90, blue);
    try a.sync(&d);
    try testing.expect(w.pair == null);
    try expectPlace(&b.k, 100, 80, 130, 90);
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(229, 169));
    try d.checkRedraw();
    // One that only ever stretches is waited for a little.
    try b.stretch(140, 90);
    try a.sync(&d);
    try testing.expectEqual(@as(?u32, 150), d.server.due(d.server.time));
    d.server.time +%= 150;
    d.turn();
    try expectPlace(&b.k, 100, 80, 140, 90);
    // Nor is it waited for again as long as it keeps its size.
    try b.stretch(140, 90);
    try a.sync(&d);
    try testing.expect(w.pair == null);

    // Let go, the two have a moment to meet.
    try b.frame(160, 100);
    try a.sync(&d);
    try expectPlace(&b.k, 100, 80, 140, 90);
    wt.up(&d, right);
    wt.let(&d, key.meta);
    try a.sync(&d);
    try testing.expect(w.leads != null);
    try b.draw(160, 100, blue);
    try a.sync(&d);
    try testing.expect(w.leads == null);
    try expectPlace(&b.k, 100, 80, 160, 100);

    // They never do: then the frame says what the window is.
    try b.pull(&d, 250, 170);
    go(&d, 255, 175);
    try a.sync(&d);
    try b.frame(100, 80);
    try a.sync(&d);
    try testing.expect(w.leads != null);
    wt.up(&d, right);
    wt.let(&d, key.meta);
    try a.sync(&d);
    try testing.expect(d.server.due(d.server.time).? <= 300);
    // Nobody looks at the clock on the very millisecond.
    d.server.time +%= 317;
    d.turn();
    try testing.expect(w.leads == null);
    try expectPlace(&b.k, 100, 80, 100, 80);
}

test "in the hand a page is as large as what it has painted" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var b: Browser = undefined;
    try b.init(&d, 100, 80, 100, 80);
    defer b.deinit();
    const a = &b.k.app;
    try b.solid(100, 80);
    try b.touch(.of(0, 0, 100, 80));
    try a.sync(&d);
    // At the left upper corner, so the right lower one stays where it is.
    try b.pull(&d, 105, 85);
    go(&d, 85, 75);
    try a.sync(&d);
    try testing.expectEqual([2]i32{ 120, 90 }, a.last_size);
    try b.k.win.ack(a);
    // The page is larger already, but what it painted isn't.
    try b.draw(120, 90, blue);
    try a.sync(&d);
    try expectPlace(&b.k, 100, 80, 100, 80);
    // It says so a moment before it shows it: that isn't it yet.
    try b.solid(120, 90);
    try p.wl_surface.commit(&a.conn, b.page);
    try a.sync(&d);
    try expectPlace(&b.k, 100, 80, 100, 80);
    try b.touch(.of(0, 0, 120, 90));
    try a.sync(&d);
    try expectPlace(&b.k, 80, 70, 120, 90);
    // Its page goes, and with it all that it said.
    try p.wl_surface.attach(&a.conn, b.page, 0, 0, 0);
    try p.wl_surface.commit(&a.conn, b.page);
    try a.sync(&d);
    try testing.expect(windowOf(&b.k).leads == null);
    wt.up(&d, right);
    wt.let(&d, key.meta);
    try a.sync(&d);
    try testing.expect(!a.broken);
}

test "a page may go while the window follows it" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    for (0..5) |how| {
        errdefer std.debug.print("way {d}\n", .{how});
        var b: Browser = undefined;
        try b.init(&d, 100, 80, 100, 80);
        const a = &b.k.app;
        const conn = &a.conn;
        try b.pull(&d, 190, 150);
        go(&d, 210, 160);
        try a.sync(&d);
        try b.k.win.ack(a);
        try b.frame(120, 90);
        try a.sync(&d);
        const w = windowOf(&b.k);
        try testing.expect(w.leads != null);
        switch (how) {
            0 => try p.wl_subsurface.destroy(conn, b.part),
            1 => {
                try p.wl_subsurface.destroy(conn, b.part);
                try p.wl_surface.destroy(conn, b.page);
            },
            2 => try p.wl_surface.destroy(conn, b.page),
            3 => {
                try p.wl_surface.attach(conn, b.k.win.surface, 0, 0, 0);
                try p.wl_surface.commit(conn, b.k.win.surface);
            },
            // The whole app.
            else => {},
        }
        if (how != 4) {
            try a.sync(&d);
            try testing.expect(w.leads == null and !a.broken);
            if (how < 3) try expectPlace(&b.k, 100, 80, 120, 90);
        }
        wt.up(&d, right);
        wt.let(&d, key.meta);
        b.deinit();
        d.turn();
        try testing.expectEqual(@as(usize, 0), d.server.clients.items.len);
    }
}

test "a half that is pulled stays at the screen's edge, however slow its page is" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var b: Browser = undefined;
    try b.init(&d, 100, 80, 100, 80);
    defer b.deinit();
    const a = &b.k.app;
    wt.press(&d, &.{ key.meta, key.right });
    try a.sync(&d);
    try b.k.win.ack(a);
    try b.frame(500, 600);
    try b.draw(500, 600, green);
    try a.sync(&d);
    try expectPlace(&b.k, 500, 0, 500, 600);
    try b.pull(&d, 505, 300);
    go(&d, 405, 300);
    try a.sync(&d);
    try testing.expectEqual([2]i32{ 600, 600 }, a.last_size);
    try b.k.win.ack(a);
    try b.frame(600, 600);
    try a.sync(&d);
    try expectPlace(&b.k, 500, 0, 500, 600);
    try b.draw(560, 600, blue);
    try a.sync(&d);
    try expectPlace(&b.k, 440, 0, 560, 600);
    try b.draw(600, 600, blue);
    try a.sync(&d);
    try expectPlace(&b.k, 400, 0, 600, 600);
    wt.up(&d, right);
    wt.let(&d, key.meta);
    try a.sync(&d);
    try expectPlace(&b.k, 400, 0, 600, 600);
}

test "a window in the hand is asked for one size in each picture" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var b: Browser = undefined;
    try b.init(&d, 100, 80, 100, 80);
    defer b.deinit();
    const a = &b.k.app;
    try b.pull(&d, 190, 150);
    const w = windowOf(&b.k);
    var picture = w.asked_in;
    var asked: usize = 0;
    for (0..40) |i| {
        // The hand is much faster than the screen.
        d.server.time +%= 1;
        const was = w.sent.items.len;
        d.server.setPointer(d.server.time, .{ 190 + @as(f64, @floatFromInt(i + 1)), 150 });
        _ = d.server.settle(i % 4 == 3);
        const new = w.sent.items.len - was;
        try testing.expect(new <= 1);
        if (new == 1) {
            asked += 1;
            if (asked > 1) try testing.expect(w.asked_in > picture);
            picture = w.asked_in;
        }
        d.server.shown(d.now);
        // It answers at once, still in the same picture.
        try a.listen();
        if (a.serial.contains(b.k.win.xdg)) try b.k.win.ack(a);
        try a.conn.flush();
        for (d.server.clients.items) |c| _ = c.work();
    }
    try testing.expect(asked >= 8);
    // One that doesn't answer isn't asked on and on.
    const before = w.sent.items.len;
    for (0..20) |i| {
        d.server.time +%= 4;
        go(&d, 240 + @as(f64, @floatFromInt(i)), 150);
        d.turn();
    }
    try testing.expect(w.sent.items.len <= before + 1);
    d.server.time +%= 100;
    d.turn();
    try testing.expect(w.sent.items.len <= before + 2);
    wt.up(&d, right);
    wt.let(&d, key.meta);
}

test "a page may have its new size before its window has" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var b: Browser = undefined;
    try b.init(&d, 100, 80, 100, 80);
    defer b.deinit();
    const a = &b.k.app;
    wt.press(&d, &.{ key.meta, key.f });
    try a.sync(&d);
    try testing.expectEqual([2]i32{ 400, 300 }, a.last_size);
    try b.k.win.ack(a);
    // As Firefox does it: the old page is stretched first, and the window says its size later.
    try b.stretch(400, 300);
    try a.sync(&d);
    try testing.expect(windowOf(&b.k).pair != null);
    try expectPlace(&b.k, 100, 80, 100, 80);
    try testing.expectEqual(@as(u32, t.background), d.at(205, 100));
    try b.draw(400, 300, blue);
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(150, 100));
    try b.frame(400, 300);
    try a.sync(&d);
    try expectPlace(&b.k, 0, 0, 400, 300);
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(215, 165));
    d.turn();
    // A size nobody asked for is the app's own affair.
    try b.draw(60, 50, green);
    try a.sync(&d);
    try testing.expect(windowOf(&b.k).pair == null);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(30, 30));
}

test "a window sets out at once, with what it draws now" {
    const card = try Shop.card();
    var d: Desk = try .initWith(testing.allocator, 1000, 600, 120, card);
    defer d.deinit();
    d.dress();
    d.server.scene.with_wall = false;
    var b: Browser = undefined;
    try b.init(&d, 300, 200, 300, 200);
    defer b.deinit();
    const a = &b.k.app;
    wait(&d, 1000);
    wt.press(&d, &.{ key.meta, key.f });
    try a.sync(&d);
    // It still draws in its old size: that is what melts away later, not what was there before.
    try b.draw(300, 200, 0x00c000);
    try a.sync(&d);
    wait(&d, 10);
    try b.k.win.ack(a);
    try b.frame(1000, 600);
    try b.draw(1000, 600, 0xff0000);
    try a.sync(&d);
    try expectPlace(&b.k, 0, 0, 1000, 600);
    var left: usize = 300;
    var red: u32 = 0;
    for (0..12) |i| {
        wait(&d, 5);
        const now = d.at(450, 300);
        // Only the last picture in the old size and the new one, and ever more of that.
        try testing.expect(now & 0xff == 0 and now >> 24 == 0xff);
        try testing.expect(now >> 16 & 0xff >= red);
        red = now >> 16 & 0xff;
        if (i == 0) try testing.expect(now >> 8 & 0xff > 0x60 and now >> 8 & 0xff <= 0xc0);
        var x: usize = 0;
        while (d.at(x, 300) == t.background) x += 1;
        try testing.expect(x <= left);
        left = x;
    }
    // It is stretched a lot, so it is gone long before the window is there.
    try testing.expect(red > 0xf0);
    wait(&d, 1000);
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(450, 300));
    try testing.expect(!d.server.scene.moving);
    try testing.expectEqual(@as(usize, 0), card.shots);
}

test "a film grows until it fills the screen, and shrinks back to its window" {
    const card = try Shop.card();
    var d: Desk = try .initWith(testing.allocator, 1000, 600, 120, card);
    defer d.deinit();
    d.dress();
    d.server.scene.with_wall = false;
    var b: Browser = undefined;
    try b.init(&d, 300, 200, 300, 200);
    defer b.deinit();
    const a = &b.k.app;
    const w = windowOf(&b.k);
    const kind = try more.wp_content_type_manager_v1.get_surface_content_type(&a.conn, try a.bind(more.wp_content_type_manager_v1, 1), b.k.win.surface);
    try more.wp_content_type_v1.set_content_type(&a.conn, kind, 2);
    try a.sync(&d);
    // It counts from the next picture on.
    try testing.expect(w.surface.content == .none);
    try b.frame(300, 200);
    try a.sync(&d);
    try testing.expect(w.surface.content == .video);
    wait(&d, 1000);
    for ([_][2]i32{ .{ 1000, 600 }, .{ 300, 200 } }) |size| {
        w.become(.{ .fullscreen = !w.want.fullscreen }, null);
        d.turn();
        try a.sync(&d);
        try b.k.win.ack(a);
        try b.frame(size[0], size[1]);
        try b.draw(size[0], size[1], blue);
        try a.sync(&d);
        try testing.expect(w.dress.swap == null and w.dress.moving);
        const from = w.dress.place.at(d.server.scene.now)[2];
        wait(&d, 60);
        const on_way = w.dress.place.at(d.server.scene.now)[2];
        // Every picture on the way is between the two.
        if (size[0] == 1000) try testing.expect(on_way > from and on_way < 1000) else try testing.expect(on_way < from and on_way > 300);
        wait(&d, 1000);
        try testing.expect(!w.dress.moving and !d.server.scene.moving);
        try testing.expectEqual(@as(usize, 0), card.shots);
    }
    // Without the word it is a page again.
    try more.wp_content_type_v1.destroy(&a.conn, kind);
    try b.frame(300, 200);
    try a.sync(&d);
    try testing.expect(w.surface.content == .none and w.surface.content_id == 0);
}

test "the screen is filled once the page is quiet, and until then what was there stays in its place, nearly as it was" {
    const card = try Shop.card();
    var d: Desk = try .initWith(testing.allocator, 1000, 600, 120, card);
    defer d.deinit();
    d.dress();
    d.server.scene.with_wall = false;
    var b: Browser = undefined;
    try b.init(&d, 300, 200, 300, 200);
    defer b.deinit();
    const a = &b.k.app;
    const w = windowOf(&b.k);
    wait(&d, 1000);
    for (0..2) |round| {
        const old = [2]u32{ if (round == 0) 0xff00ff00 else 0xff0000ff, if (round == 0) t.background else 0xff0000ff };
        w.become(.{ .fullscreen = !w.want.fullscreen }, null);
        d.turn();
        try a.sync(&d);
        try b.k.win.ack(a);
        const size: [2]i32 = if (round == 0) .{ 1000, 600 } else .{ 300, 200 };
        try b.frame(size[0], size[1]);
        var some: [2]u32 = @splat(if (round == 0) 0x10 else 0);
        // In steps, as big sites do: each draws another part of the page.
        try b.draw(size[0], size[1], 0xff0000);
        try a.sync(&d);
        for ([_]Rect{ .of(0, 0, size[0], @divTrunc(size[1], 2)), .of(0, 0, size[0], size[1]) }) |r| {
            wait(&d, 50);
            try b.touch(r);
            try a.sync(&d);
            // Nothing moves and nothing is stretched. The new one comes in only a little, but more with each picture.
            for (old, &some, [_][2]usize{ .{ 450, 300 }, .{ 50, 50 } }) |was, *red, at| {
                const now = d.at(at[0], at[1]);
                try testing.expect(now >> 16 & 0xff > red.* and now >> 16 & 0xff < 0x70);
                red.* = now >> 16 & 0xff;
                const shift: u5 = if (was & 0xff00 > was << 8 & 0xff00) 8 else 0;
                try testing.expect(now >> shift & 0xff >= (was >> shift & 0xff) * 6 / 10);
            }
            // A panel stays away until it is over.
            try testing.expectEqual(@as(usize, 0), d.server.topAt());
        }
        // A film goes on, and a word that comes in is small: that is quiet.
        for (0..3) |i| {
            wait(&d, 20);
            try b.touch(.of(0, 0, size[0], size[1]));
            try b.touch(.of(10, 10 + @as(i32, @intCast(i)) * 20, 50, 20));
            try a.sync(&d);
        }
        try testing.expect(w.dress.swap.?.open);
        wait(&d, 30);
        const now = d.at(450, 300);
        try testing.expect(now >> 16 & 0xff > 0x10 and now & 0xffff > 0x10);
        // Only one of the two is seen through: the sum is always a whole one.
        try testing.expectApproxEqAbs(@as(f32, 255), @as(f32, @floatFromInt((now >> 16 & 0xff) + (now >> 8 & 0xff) + (now & 0xff))), 4);
        wait(&d, 1000);
        try testing.expect(w.dress.swap == null and !d.server.scene.moving);
        try testing.expectEqual(@as(usize, 0), card.shots);
        try testing.expectEqual(@as(u32, 0xffff0000), d.at(450, 300));
        try b.draw(size[0], size[1], if (round == 0) blue else green);
        try a.sync(&d);
        wait(&d, 100);
    }
    try expectPlace(&b.k, 300, 200, 300, 200);

    // There and back at once: what was seen all the time stays, not what never was.
    for ([_]u32{ blue, 0xff0000 }, [_][2]i32{ .{ 1000, 600 }, .{ 300, 200 } }) |color, size| {
        w.become(.{ .fullscreen = !w.want.fullscreen }, null);
        d.turn();
        try a.sync(&d);
        try b.k.win.ack(a);
        try b.frame(size[0], size[1]);
        try b.draw(size[0], size[1], color);
        try a.sync(&d);
        wait(&d, 10);
        try testing.expect(!w.dress.swap.?.open);
        try testing.expect(greenOf(&d, 450, 300) > 0xe8);
        try testing.expect(d.at(50, 50) & 0xff < 0x30);
    }
    wait(&d, 1000);
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(450, 300));

    // One that is never quiet, asked again in the middle, and gone in the middle.
    w.become(.{ .fullscreen = !w.want.fullscreen }, null);
    d.turn();
    try a.sync(&d);
    try b.k.win.ack(a);
    try b.frame(1000, 600);
    try b.draw(1000, 600, blue);
    try a.sync(&d);
    for (0..40) |i| {
        wait(&d, 10);
        try b.touch(if (i % 2 == 0) .of(0, 0, 1000, 300) else .of(0, 300, 1000, 300));
        try a.sync(&d);
        if (w.dress.swap.?.open) break;
    } else return error.NeverDone;
    w.become(.{ .fullscreen = !w.want.fullscreen }, null);
    d.turn();
    try a.sync(&d);
    try b.k.win.ack(a);
    try b.frame(300, 200);
    try b.draw(300, 200, green);
    try a.sync(&d);
    try testing.expect(w.dress.swap != null);
    d.server.minimize(w);
    wait(&d, 1000);
    try testing.expectEqual(@as(usize, 0), card.shots);
}

fn greenOf(d: *Desk, x: usize, y: usize) u32 {
    return d.at(x, y) >> 8 & 0xff;
}

test "an app that is slow stays as it is in the hand: nothing is stretched or made up" {
    const card = try Shop.card();
    var d: Desk = try .initWith(testing.allocator, 1000, 600, 120, card);
    defer d.deinit();
    d.dress();
    d.server.scene.with_wall = false;
    var b: Browser = undefined;
    try b.init(&d, 300, 200, 300, 200);
    defer b.deinit();
    const a = &b.k.app;
    wait(&d, 1000);
    try b.pull(&d, 590, 300);
    for ([_]i32{ 5, 90, -100 }) |by| {
        go(&d, 590 + @as(f64, @floatFromInt(by)), 300);
        try a.sync(&d);
        wait(&d, 10);
        try expectPlace(&b.k, 300, 200, 300, 200);
        try testing.expectEqual(@as(u32, 0xff00ff00), d.at(598, 300));
        try testing.expect(d.at(602, 300) != 0xff00ff00);
        try testing.expectEqual(@as(usize, 0), card.shots);
    }
    wt.up(&d, right);
    wt.let(&d, key.meta);
}

test "an app that is only as large as whole letters allow keeps its own size" {
    const card = try Shop.card();
    var d: Desk = try .initWith(testing.allocator, 1000, 600, 120, card);
    defer d.deinit();
    d.dress();
    d.server.scene.with_wall = false;
    var k: Person = undefined;
    try k.init(&d, 300, 200, 300, 200, green);
    defer k.deinit();
    wait(&d, 1000);
    // At the left upper corner, so what stays is the right lower one.
    wt.hold(&d, key.meta);
    go(&d, 310, 210);
    wt.down(&d, right);
    try k.app.sync(&d);
    try k.win.ack(&k.app);
    try p.wl_surface.commit(&k.app.conn, k.win.surface);
    try k.app.sync(&d);
    go(&d, 297, 197);
    try k.app.sync(&d);
    try testing.expectEqual([2]i32{ 313, 213 }, k.app.last_size);
    wait(&d, 10);
    try k.win.ack(&k.app);
    k.paper.deinit();
    k.paper = try .init(&k.app, 310, 213, t.xrgb, green);
    try p.xdg_surface.set_window_geometry(&k.app.conn, k.win.xdg, 0, 0, 310, 213);
    try t.present(&k.app, k.win.surface, &k.paper);
    try k.app.sync(&d);
    wait(&d, 10);
    try expectPlace(&k, 290, 187, 310, 213);
    try testing.expect(d.at(289, 300) != 0xff00ff00);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(291, 300));
    wt.up(&d, right);
    wt.let(&d, key.meta);
}

test "only the part that an app names is new, also when it shows a part of its picture" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var k: Person = undefined;
    try k.init(&d, 0, 0, 100, 100, green);
    defer k.deinit();
    const conn = &k.app.conn;
    const s = k.win.surface;
    const view = try p.wp_viewporter.get_viewport(conn, k.app.viewporter, s);
    k.paper.deinit();
    k.paper = try .init(&k.app, 300, 300, t.xrgb, green);
    // Each unit is two of its pixels, from (20, 40) on.
    try p.wp_viewport.set_source(conn, view, .fromInt(20), .fromInt(40), .fromInt(200), .fromInt(200));
    try p.wp_viewport.set_destination(conn, view, 100, 100);
    try t.present(&k.app, s, &k.paper);
    try k.app.sync(&d);
    wait(&d, 20);
    const w = windowOf(&k);
    try testing.expect(w.surface.fresh.empty());
    const pixels = std.mem.bytesAsSlice(u32, k.paper.memory);
    for (0..300) |y| for (0..300) |x| {
        if (x >= 40 and x < 60 and y >= 100 and y < 140) pixels[y * 300 + x] = blue;
    };
    try p.wl_surface.attach(conn, s, k.paper.buffer, 0, 0);
    try p.wl_surface.damage(conn, s, 10, 30, 10, 20);
    try p.wl_surface.commit(conn, s);
    try k.app.conn.flush();
    // Without drawing.
    for (d.server.clients.items) |c| _ = c.work();
    const box = w.surface.freshBox();
    try testing.expect(box.covers(.of(10, 30, 10, 20)) and Rect.of(8, 28, 14, 24).covers(box));
    wait(&d, 20);
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(10, 30));
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(19, 49));
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(22, 49));
    // Another part of its picture from now on: all of it is new, whatever the app names.
    @memset(pixels, 0xff0000);
    try p.wl_surface.attach(conn, s, k.paper.buffer, 0, 0);
    try p.wp_viewport.set_source(conn, view, .fromInt(0), .fromInt(0), .fromInt(200), .fromInt(200));
    try p.wl_surface.damage(conn, s, 0, 0, 1, 1);
    try p.wl_surface.commit(conn, s);
    try k.app.sync(&d);
    wait(&d, 20);
    for ([_]usize{ 0, 50, 99 }) |i| try testing.expectEqual(@as(u32, 0xffff0000), d.at(i, i));
}

test "a shadow stays a shadow, whatever the app calls solid" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var k: Person = undefined;
    try k.init(&d, 0, 0, 100, 100, green);
    defer k.deinit();
    const conn = &k.app.conn;
    k.paper.deinit();
    k.paper = try .init(&k.app, 100, 100, t.argb, 0);
    const pixels = std.mem.bytesAsSlice(u32, k.paper.memory);
    for (0..100) |y| for (0..100) |x| {
        pixels[y * 100 + x] = if (x >= 20 and x < 80 and y >= 20 and y < 80) 0xff00ff00 else 0;
    };
    try p.xdg_surface.set_window_geometry(conn, k.win.xdg, 20, 20, 60, 60);
    const all = try p.wl_compositor.create_region(conn, k.app.compositor);
    try p.wl_region.add(conn, all, 0, 0, 100, 100);
    try p.wl_surface.set_opaque_region(conn, k.win.surface, all);
    try t.present(&k.app, k.win.surface, &k.paper);
    try k.app.sync(&d);
    wait(&d, 20);
    const place = windowOf(&k).place();
    const x: usize = @intCast(place.x0);
    const y: usize = @intCast(place.y0);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(x, y));
    try testing.expectEqual(@as(u32, t.background), d.at(x + 65, y + 30));
}

test "a window that gets its old size back in somebody's hand stays under the hand" {
    const card = try Shop.card();
    var d: Desk = try .initWith(testing.allocator, 1000, 600, 120, card);
    defer d.deinit();
    d.dress();
    d.server.scene.with_wall = false;
    var b: Browser = undefined;
    try b.init(&d, 300, 200, 300, 200);
    defer b.deinit();
    const a = &b.k.app;
    const w = windowOf(&b.k);
    wait(&d, 1000);
    wt.press(&d, &.{ key.meta, key.up });
    try a.sync(&d);
    try b.k.win.ack(a);
    try b.frame(1000, 600);
    try b.draw(1000, 600, blue);
    try a.sync(&d);
    wait(&d, 1000);
    wt.hold(&d, key.meta);
    go(&d, 500, 10);
    wt.down(&d, 0x110);
    go(&d, 500, 200);
    try a.sync(&d);
    try testing.expectEqual(.normal, w.want.mode());
    try b.k.win.ack(a);
    try b.frame(300, 200);
    try b.draw(300, 200, 0xff0000);
    try a.sync(&d);
    // Its size changes softly, with what it was, and the hand holds it all the time.
    for (0..12) |i| {
        go(&d, 500 + @as(f64, @floatFromInt(10 * i)), 200);
        wait(&d, 8);
        const at = w.dress.place.at(d.now);
        try testing.expectApproxEqAbs(@as(f64, @floatFromInt(500 + 10 * i)), at[0] + at[2] / 2, 3);
        const now = d.at(500 + 10 * i, 205);
        try testing.expect(now >> 8 & 0xff == 0 and (now & 0xff) + (now >> 16 & 0xff) > 0xf0);
    }
    wait(&d, 1000);
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(610, 205));
    wt.up(&d, 0x110);
    wt.let(&d, key.meta);
}

test "whatever a browser does, frame and page end up together" {
    try anything(null, build_options.fuzz_rounds / 10);
    try anything(try Shop.card(), build_options.fuzz_rounds / 10);
}

fn anything(card: ?*Card, rounds: usize) !void {
    var random = std.Random.DefaultPrng.init(build_options.seed);
    const rnd = random.random();
    for (0..rounds) |round| {
        errdefer std.debug.print("round {d}, card {}\n", .{ round, card != null });
        var d: Desk = try .initWith(testing.allocator, 200, 150, 120, card);
        defer d.deinit();
        if (rnd.boolean()) d.dress();
        d.server.scene.with_wall = false;
        d.server.time = rnd.int(u32);
        var b: Browser = undefined;
        try b.init(&d, 50, 40, 60, 40);
        defer b.deinit();
        const a = &b.k.app;
        const conn = &a.conn;
        var size = [2]i32{ 60, 40 };
        var in_step = false;
        var held = false;
        for (0..60) |_| {
            switch (rnd.uintLessThan(u32, 18)) {
                0...2 => {
                    size = .{ rnd.intRangeAtMost(i32, 10, 150), rnd.intRangeAtMost(i32, 10, 120) };
                    try b.frame(size[0], size[1]);
                },
                3...5 => try b.draw(size[0], size[1], if (rnd.boolean()) green else blue),
                6 => try b.stretch(size[0], size[1]),
                7 => try b.draw(rnd.intRangeAtMost(i32, 1, 150), rnd.intRangeAtMost(i32, 1, 120), blue),
                8 => {
                    in_step = !in_step;
                    if (in_step) try p.wl_subsurface.set_sync(conn, b.part) else try p.wl_subsurface.set_desync(conn, b.part);
                },
                9 => if (rnd.uintLessThan(u32, 4) == 0) {
                    try p.wl_surface.attach(conn, b.page, 0, 0, 0);
                    try p.wl_surface.commit(conn, b.page);
                },
                10 => wt.press(&d, &.{ key.meta, key.f }),
                16 => {
                    const w = windowOf(&b.k);
                    w.become(.{ .maximized = w.want.maximized, .fullscreen = !w.want.fullscreen }, null);
                },
                17 => try b.solid(rnd.intRangeAtMost(i32, 0, 150), size[1]),
                11 => try p.wl_surface.commit(conn, b.k.win.surface),
                12 => {
                    if (a.serial.contains(b.k.win.xdg)) try b.k.win.ack(a);
                },
                13, 14 => {
                    // Somebody pulls at it, on and on, or lets go.
                    if (!held) {
                        wt.hold(&d, key.meta);
                        go(&d, 100, 75);
                        wt.down(&d, right);
                    }
                    held = true;
                    go(&d, @floatFromInt(rnd.uintLessThan(u32, 200)), @floatFromInt(rnd.uintLessThan(u32, 150)));
                    if (rnd.uintLessThan(u32, 4) == 0) {
                        wt.up(&d, right);
                        wt.let(&d, key.meta);
                        held = false;
                    }
                },
                else => {
                    try p.wl_subsurface.destroy(conn, b.part);
                    b.part = try p.wl_subcompositor.get_subsurface(conn, a.subcompositor, b.page, b.k.win.surface);
                    in_step = true;
                },
            }
            d.server.time +%= rnd.uintLessThan(u32, 60);
            if (rnd.boolean()) try a.sync(&d);
        }
        if (held) {
            wt.up(&d, right);
            wt.let(&d, key.meta);
        }
        try p.wl_subsurface.set_desync(conn, b.part);
        try b.frame(100, 90);
        try b.draw(100, 90, green);
        try a.sync(&d);
        // So long an edge waits for its app after somebody let go.
        d.server.time +%= 1100;
        d.rest();
        const w = windowOf(&b.k);
        try testing.expect(w.pair == null and w.shown and !a.broken);
        try testing.expectEqual([2]i32{ 100, 90 }, w.size);
        try testing.expectEqual(@as(usize, 0), d.server.in_line.items.len);
        const r: Rect = w.place();
        try testing.expectEqual(@as(u32, 0xff00ff00), d.at(@intCast(std.math.clamp(r.x0 + 50, 0, 199)), @intCast(std.math.clamp(r.y0 + 45, 0, 149))));
        try d.checkRedraw();
    }
}
