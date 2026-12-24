//! Drawing with the graphics card, and the pictures apps hand over inside it. By default the "card"
//! is Mesa's, which draws with the processor: enough for our own drawing. The rest needs a real one:
//! `-Dcard=/dev/dri/renderD128`. Nothing appears on the desktop either way.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;
const p = zui.wl.protocol;
const more = @import("more");
const testing = std.testing;
const t = @import("tests.zig");
const Desk = t.Desk;
const App = t.App;
const Win = t.Win;
const Paper = t.Paper;
const Surface = @import("surface.zig").Surface;
const card_mod = @import("card.zig");
const Card = card_mod.Card;
const gl = @import("gl.zig").gl;
const drm = @import("drm.zig");
const sync = @import("sync.zig");
const Rect = @import("region.zig").Rect;
const build_options = @import("build_options");
const path = build_options.card;

const Dmabuf = more.zwp_linux_dmabuf_v1;
const Params = more.zwp_linux_buffer_params_v1;
const Syncs = more.wp_linux_drm_syncobj_manager_v1;
const Synced = more.wp_linux_drm_syncobj_surface_v1;

fn start(card: *Card) !void {
    const gpa = Shop.memory.allocator();
    if (path.len > 0) return card.open(gpa, path[0..path.len] ++ "");
    card.init(gpa, .{ .fd = -1 }) catch |err| {
        // A PC without Mesa.
        return if (err == error.NoDriver) error.SkipZigTest else err;
    };
}

/// The tests' own card, opened once: starting one is slow.
pub const Shop = struct {
    /// The tests' allocator is a new one for each test; these stay.
    var memory: std.heap.SafeAllocator = .init(std.heap.page_allocator, .{});

    var ours: ?Card = null;
    /// The one of the app: it draws the pictures it hands over.
    var theirs: ?Card = null;

    pub fn card() !*Card {
        if (ours == null) {
            ours = @as(Card, undefined);
            errdefer ours = null;
            try start(&ours.?);
        }
        ours.?.use();
        return &ours.?;
    }

    /// Only with a real card.
    fn app() !*Card {
        if (path.len == 0) return error.SkipZigTest;
        if (theirs == null) {
            theirs = @as(Card, undefined);
            errdefer theirs = null;
            try start(&theirs.?);
        }
        return &theirs.?;
    }

    pub fn close() void {
        inline for (.{ &ours, &theirs }) |it| {
            if (it.*) |*c| {
                c.use();
                c.deinit();
            }
            it.* = null;
        }
    }

    pub fn leaks() usize {
        return memory.deinit();
    }
};

/// Two pictures an app drew in the card.
const Photos = struct {
    card: *Card,

    fn init(w: u32, h: u32) !Photos {
        const card = try Shop.app();
        card.use();
        defer Shop.ours.?.use();
        try card.makeCanvases(2, w, h, null);
        return .{ .card = card };
    }

    fn deinit(s: Photos) void {
        s.card.use();
        s.card.dropCanvases();
        Shop.ours.?.use();
    }

    fn planes(s: Photos, i: usize) *card_mod.Planes {
        return &s.card.canvases[i].planes;
    }

    /// Fills a part, counted from the top, and waits until it is done.
    fn fill(s: Photos, i: usize, r: Rect, color: u32) void {
        s.card.use();
        defer Shop.ours.?.use();
        const f = &s.card.f;
        f.glBindFramebuffer(gl.framebuffer, s.card.canvases[i].framebuffer);
        f.glEnable(gl.scissor_test);
        f.glScissor(r.x0, r.y0, r.width(), r.height());
        const part = struct {
            fn part(c: u32, shift: u5) f32 {
                return @as(f32, @floatFromInt(c >> shift & 0xff)) / 255;
            }
        }.part;
        f.glClearColor(part(color, 16), part(color, 8), part(color, 0), 1);
        f.glClear(gl.color_buffer);
        f.glDisable(gl.scissor_test);
        f.glFinish();
    }

    /// Describes one to the server.
    fn describe(s: Photos, a: *App, dmabuf: u32, i: usize) !u32 {
        const params = try Dmabuf.create_params(&a.conn, dmabuf);
        const q = s.planes(i);
        for (0..q.count) |n| {
            try Params.add(&a.conn, params, @fromBackingInt(sync.dup(q.fds[n]).?), @intCast(n), q.offsets[n], q.strides[n], @truncate(q.modifier >> 32), @truncate(q.modifier));
        }
        return params;
    }

    fn buffer(s: Photos, a: *App, dmabuf: u32, i: usize) !u32 {
        const q = s.planes(i);
        const params = try s.describe(a, dmabuf, i);
        const id = try Params.create_immed(&a.conn, params, @intCast(q.width), @intCast(q.height), q.fourcc, 0);
        try Params.destroy(&a.conn, params);
        return id;
    }
};

fn attach(a: *App, surface: u32, buffer: u32) !void {
    try p.wl_surface.attach(&a.conn, surface, buffer, 0, 0);
    try p.wl_surface.damage_buffer(&a.conn, surface, 0, 0, 1 << 20, 1 << 20);
}

fn serverSurface(a: *App, id: u32) *Surface {
    return a.client.conn.get(id).?.data.surface;
}

test "the card draws what the processor draws, also in parts" {
    const card = try Shop.card();
    Desk.worst = 0;
    try t.randomScenes(card, @max(4, build_options.fuzz_rounds / 50));
}

test "the first look: solid, clear and scaled pictures" {
    const card = try Shop.card();
    for ([_]u32{ 120, 150, 240 }) |scale| {
        var d: Desk = try .initWith(testing.allocator, 200, 160, scale, card);
        defer d.deinit();
        var a: App = try .init(&d);
        defer a.deinit();
        const w: Win = try .init(&a, &d);
        var paper: Paper = try .init(&a, 40, 30, t.argb, 0x80402000);
        defer paper.deinit();
        for (paper.pixels(), 0..) |*pixel, i| if (i % 3 == 0) {
            pixel.* = 0xff000000 | @as(u32, @intCast(i * 0x01371d % 0xffffff));
        };
        try w.show(&a, &d, &paper);
        try d.checkCard(2);
        if (scale == 120) try testing.expectEqual(paper.pixels()[0], d.at(80, 65));
        // A second picture, partly the same.
        paper.fill(.of(3, 4, 10, 10), 0xff00ffff);
        try p.wl_surface.attach(&a.conn, w.surface, paper.buffer, 0, 0);
        try p.wl_surface.damage_buffer(&a.conn, w.surface, 3, 4, 10, 10);
        try p.wl_surface.commit(&a.conn, w.surface);
        try a.sync(&d);
        try d.checkCard(2);
        try d.checkRedraw();
    }
}

test "every window has four round corners, also one that rounds only some itself" {
    const card = try Shop.card();
    for ([_]u32{ 120, 150, 240 }) |scale| {
        var d: Desk = try .initWith(testing.allocator, 300, 260, scale, card);
        defer d.deinit();
        const style = &d.server.scene.style;
        style.corner = .{ .radius = 10, .exponent = 2 };
        var a: App = try .init(&d);
        defer a.deinit();
        // White, and around it a shadow of the app's own, 20 wide. Its left upper corner is cut already.
        const w: Win = try .init(&a, &d);
        try p.xdg_surface.set_window_geometry(&a.conn, w.xdg, 20, 20, 100, 80);
        var paper: Paper = try .init(&a, 140, 120, t.argb, 0x40000000);
        defer paper.deinit();
        paper.fill(.of(20, 20, 100, 80), 0xffffffff);
        for (0..4) |i| paper.fill(.of(20, 20 + @as(i32, @intCast(i)), 4 - @as(i32, @intCast(i)), 1), 0x40000000);
        try w.show(&a, &d, &paper);
        const r = d.server.windows.items[0].place();
        const x0: usize = @intCast(r.x0);
        const y0: usize = @intCast(r.y0);
        // Stretched, neighbours mix.
        if (scale == 120) {
            // What the app drew around itself isn't seen: shadows are ours, and this design has none.
            try testing.expectEqual(@as(u32, t.background), d.at(x0 - 2, y0 + 40));
            for ([_][2]usize{ .{ x0, y0 }, .{ x0 + 99, y0 }, .{ x0, y0 + 79 }, .{ x0 + 99, y0 + 79 } }) |at| {
                try testing.expectEqual(@as(u32, t.background), d.at(at[0], at[1]));
            }
            for ([_][2]usize{ .{ x0 + 50, y0 }, .{ x0, y0 + 40 }, .{ x0 + 99, y0 + 40 }, .{ x0 + 50, y0 + 79 }, .{ x0 + 5, y0 + 5 } }) |at| {
                try testing.expectEqual(@as(u32, 0xffffffff), d.at(at[0], at[1]));
            }
        }
        try d.checkCard(2);
        try d.checkRedraw();
        // Without a shadow, tiny, and seen through.
        for ([_]struct { [2]i32, u32, u32 }{ .{ .{ 60, 50 }, t.xrgb, 0x0000ff00 }, .{ .{ 7, 5 }, t.xrgb, 0x0000ff00 }, .{ .{ 40, 9 }, t.argb, 0x80008000 } }) |kind| {
            const one: Win = try .init(&a, &d);
            var other: Paper = try .init(&a, kind[0][0], kind[0][1], kind[1], kind[2]);
            defer other.deinit();
            try one.show(&a, &d, &other);
            try d.checkCard(2);
            try d.checkRedraw();
        }
    }
}

test "nothing beside the chosen part of a picture bleeds in" {
    const card = try Shop.card();
    var d: Desk = try .initWith(testing.allocator, 100, 80, 120, card);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const w: Win = try .init(&a, &d);
    var paper: Paper = try .init(&a, 30, 30, t.xrgb, 0x00ff0000);
    defer paper.deinit();
    paper.fill(.of(10, 10, 10, 10), 0x000000ff);
    const view = try p.wp_viewporter.get_viewport(&a.conn, a.viewporter, w.surface);
    try p.wp_viewport.set_source(&a.conn, view, .fromFloat(10), .fromFloat(10), .fromFloat(10), .fromFloat(10));
    try p.wp_viewport.set_destination(&a.conn, view, 100, 80);
    try w.show(&a, &d, &paper);
    for ([_][2]usize{ .{ 0, 40 }, .{ 99, 40 }, .{ 50, 0 }, .{ 50, 79 }, .{ 0, 0 }, .{ 99, 79 } }) |at| {
        try testing.expectEqual(@as(u32, 0xff0000ff), d.at(at[0], at[1]));
    }
}

test "a card that crashed starts again, and nothing is lost" {
    const card = try Shop.card();
    var d: Desk = try .initWith(testing.allocator, 100, 80, 120, card);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const w: Win = try .init(&a, &d);
    var paper: Paper = try .init(&a, 40, 30, t.xrgb, 0x00ff0000);
    defer paper.deinit();
    try w.show(&a, &d, &paper);
    const before = card.generation;
    card.crash = true;
    paper.fill(.of(0, 0, 10, 10), 0x0000ff00);
    try w.show(&a, &d, &paper);
    try testing.expectEqual(before + 1, card.generation);
    try testing.expectEqualStrings("the graphics card crashed and was started again", t.reason_buf[0..t.reason_len]);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(31, 26));
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(45, 40));
    try d.checkRedraw();
    try d.checkCard(0);
}

test "a cursor drawn into the picture leaves no trace" {
    const card = try Shop.card();
    var d: Desk = try .initWith(testing.allocator, 100, 80, 120, card);
    defer d.deinit();
    defer card.draws_cursor = false;
    var a: App = try .init(&d);
    defer a.deinit();
    const w: Win = try .init(&a, &d);
    var paper: Paper = try .init(&a, 60, 50, t.xrgb, 0x00203040);
    defer paper.deinit();
    try w.show(&a, &d, &paper);
    card.draws_cursor = true;
    const image = (try d.server.cursorImage()).?;
    // One pixel of it that is solid.
    const at = for (image.pixels, 0..) |pixel, i| {
        if (pixel >> 24 == 0xff) break [2]i32{ @as(i32, @intCast(i % image.width)) - image.tip[0], @as(i32, @intCast(i / image.width)) - image.tip[1] };
    } else unreachable;
    const color = for (image.pixels) |pixel| {
        if (pixel >> 24 == 0xff) break pixel;
    } else unreachable;
    for ([_][2]f64{ .{ 40, 40 }, .{ 45, 41 }, .{ 99, 79 }, .{ 0, 0 }, .{ 50, 30 } }) |to| {
        d.server.setPointer(0, to);
        d.server.changed();
        d.turn();
        const x = @as(i32, @intFromFloat(to[0])) + at[0];
        const y = @as(i32, @intFromFloat(to[1])) + at[1];
        if (x >= 0 and y >= 0 and x < 100 and y < 80) try testing.expectEqual(color, d.at(@intCast(x), @intCast(y)));
    }
    card.draws_cursor = false;
    d.server.changed();
    d.turn();
    d.server.changed();
    d.turn();
    try d.checkCard(0);
}

test "no message can break the window program while the card draws" {
    const card = try Shop.card();
    if (path.len > 0) {
        const photos: Photos = try .init(32, 32);
        defer photos.deinit();
        const line: Line = try .init(card);
        defer line.deinit();
        line.reach(6);
        t.some_planes = photos.planes(0).*;
        t.some_timeline = line.fd;
        defer {
            t.some_planes = null;
            t.some_timeline = -1;
        }
        return t.anyMessage(card, build_options.fuzz_rounds / 2, true);
    }
    try t.anyMessage(card, build_options.fuzz_rounds / 4, true);
}

test "running out of memory is survived while the card draws" {
    try t.noMemory(try Shop.card(), true);
}

test "a picture in the card is shown without a copy, and given back after its last use" {
    const card = try Shop.card();
    const photos: Photos = try .init(64, 48);
    defer photos.deinit();
    photos.fill(0, .of(0, 0, 64, 48), 0xff0000);
    photos.fill(0, .of(0, 0, 8, 8), 0x00ff00);
    photos.fill(1, .of(0, 0, 64, 48), 0x0000ff);
    var d: Desk = try .initWith(testing.allocator, 100, 80, 120, card);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const dmabuf = try a.bind(Dmabuf, 3);
    const w: Win = try .init(&a, &d);
    const both = [2]u32{ try photos.buffer(&a, dmabuf, 0), try photos.buffer(&a, dmabuf, 1) };
    try attach(&a, w.surface, both[0]);
    try p.wl_surface.commit(&a.conn, w.surface);
    try a.sync(&d);
    try testing.expectEqualStrings("", t.reason_buf[0..t.reason_len]);
    // The right way up, in the right place.
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(18, 16));
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(25, 23));
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(26, 23));
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(81, 63));
    try testing.expectEqual(@as(u32, t.background), d.at(82, 63));
    // Shown, so still ours.
    try testing.expectEqual(@as(usize, 0), a.releases);
    try testing.expectEqual(@as(usize, 0), a.client.pixels);

    // The card is slow: the app must not get the old one back yet.
    const slow = try sys.eventFd();
    defer sys.close(slow);
    if (card.fence) |fd| sys.close(fd);
    card.fence = sync.dup(slow);
    try attach(&a, w.surface, both[1]);
    try p.wl_surface.commit(&a.conn, w.surface);
    try a.conn.flush();
    _ = a.client.work();
    _ = d.server.settle(false);
    try a.listen();
    try testing.expectEqual(@as(usize, 0), a.releases);
    try testing.expectEqual(@as(usize, 1), card.leaving.items.len);
    try sys.writeAll(slow, std.mem.asBytes(&@as(u64, 1)));
    _ = d.server.settle(false);
    try a.listen();
    try testing.expectEqual(@as(usize, 1), a.releases);
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(18, 16));
    _ = d.server.settle(true);

    // The same buffer again, with something new in it. Only what is named counts as new.
    photos.fill(1, .of(0, 0, 64, 48), 0x00ffff);
    try p.wl_surface.attach(&a.conn, w.surface, both[1], 0, 0);
    try p.wl_surface.damage_buffer(&a.conn, w.surface, 0, 0, 10, 48);
    try p.wl_surface.commit(&a.conn, w.surface);
    try a.conn.flush();
    _ = a.client.work();
    try testing.expect(d.server.settle(true));
    try testing.expectEqualSlices(Rect, &.{.of(18, 16, 10, 48)}, d.server.screen.painter.damage.rects());
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xff00ffff), d.at(20, 40));
    // Still in use: attached twice, given back never.
    try testing.expectEqual(@as(usize, 1), a.releases);

    // On two surfaces at once: back only when both let go.
    const s = try p.wl_compositor.create_surface(&a.conn, a.compositor);
    const part = try p.wl_subcompositor.get_subsurface(&a.conn, a.subcompositor, s, w.surface);
    try p.wl_subsurface.set_desync(&a.conn, part);
    try attach(&a, s, both[1]);
    try p.wl_surface.commit(&a.conn, s);
    try attach(&a, w.surface, both[0]);
    try p.wl_surface.commit(&a.conn, w.surface);
    try a.sync(&d);
    try testing.expectEqual(@as(usize, 1), a.releases);
    try testing.expectEqual(@as(u32, 0xff00ffff), d.at(18, 16));
    try p.wl_surface.attach(&a.conn, s, 0, 0, 0);
    try p.wl_surface.commit(&a.conn, s);
    try a.sync(&d);
    try a.sync(&d);
    try testing.expectEqual(@as(usize, 2), a.releases);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(18, 16));

    // Destroyed while it is shown: it stays, also after a crash of the card.
    try p.wl_buffer.destroy(&a.conn, both[0]);
    card.crash = true;
    d.server.changed();
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(18, 16));
    try d.checkRedraw();
    try testing.expectEqual(@as(usize, 2), a.releases);
    try testing.expect(!a.broken);
}

test "an app's own cursor may come from the card" {
    const card = try Shop.card();
    const photos: Photos = try .init(64, 64);
    defer photos.deinit();
    photos.fill(0, .of(0, 0, 64, 64), 0x102030);
    photos.fill(0, .of(0, 0, 64, 1), 0xff0000);
    var d: Desk = try .initWith(testing.allocator, 200, 100, 120, card);
    defer d.deinit();
    const i = @import("input_tests.zig");
    i.go(&d, 30, 30);
    var k: i.Person = undefined;
    try k.init(&d, 0, 0, 100, 80, 0);
    defer k.deinit();
    const c = &k.app.conn;
    const dmabuf = try k.app.bind(Dmabuf, 3);
    const s = try p.wl_compositor.create_surface(c, k.app.compositor);
    try p.wl_pointer.set_cursor(c, k.hands.pointer, k.hands.enter, s, 3, 4);
    try attach(&k.app, s, try photos.buffer(&k.app, dmabuf, 0));
    try p.wl_surface.commit(c, s);
    try k.app.sync(&d);
    const image = (try d.server.cursorImage()).?;
    try testing.expectEqual([2]u32{ 64, 64 }, .{ image.width, image.height });
    try testing.expectEqual(@as(u32, 0xffff0000), image.pixels[5]);
    try testing.expectEqual(@as(u32, 0xff102030), image.pixels[64 + 5]);
}

/// A timeline of an app.
const Line = struct {
    card: sys.fd_t,
    handle: u32,
    fd: sys.fd_t,

    fn init(card: *Card) !Line {
        var made: sync.Create = .{};
        try drm.call(card.fd, sync.request.create, &made);
        var out: sync.Handle = .{ .handle = made.handle };
        try drm.call(card.fd, sync.request.export_fd, &out);
        return .{ .card = card.fd, .handle = made.handle, .fd = out.fd };
    }

    fn deinit(l: Line) void {
        var q: sync.Create = .{ .handle = l.handle };
        drm.call(l.card, sync.request.destroy, &q) catch {};
        sys.close(l.fd);
    }

    fn reach(l: Line, point: u64) void {
        var h = l.handle;
        var to = point;
        var q: sync.Points = .{ .handles = @intFromPtr(&h), .points = @intFromPtr(&to) };
        drm.call(l.card, sync.request.signal, &q) catch unreachable;
    }

    /// Whether it is at `point` by now.
    fn at(l: Line, point: u64) !bool {
        const fd = try sys.eventFd();
        defer sys.close(fd);
        var q: sync.EventFd = .{ .handle = l.handle, .point = point, .fd = fd };
        try drm.call(l.card, sync.request.event_fd, &q);
        return sync.done(fd);
    }
};

test "a picture that isn't finished waits, and what came after it too" {
    const card = try Shop.card();
    const photos: Photos = try .init(100, 80);
    defer photos.deinit();
    photos.fill(0, .of(0, 0, 100, 80), 0xff0000);
    photos.fill(1, .of(0, 0, 100, 80), 0x0000ff);
    const line: Line = try .init(card);
    defer line.deinit();
    var d: Desk = try .initWith(testing.allocator, 100, 80, 120, card);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const c = &a.conn;
    const dmabuf = try a.bind(Dmabuf, 4);
    const syncs = try a.bind(Syncs, 1);
    const w: Win = try .init(&a, &d);
    const both = [2]u32{ try photos.buffer(&a, dmabuf, 0), try photos.buffer(&a, dmabuf, 1) };
    const timeline = try Syncs.import_timeline(c, syncs, @fromBackingInt(sync.dup(line.fd).?));
    const points = try Syncs.get_surface(c, syncs, w.surface);
    const show = struct {
        fn show(app: *App, win: Win, buffer: u32, on: u32, with: u32, acquire: u32) !void {
            try attach(app, win.surface, buffer);
            try Synced.set_acquire_point(&app.conn, on, with, 0, acquire);
            try Synced.set_release_point(&app.conn, on, with, 0, acquire + 1);
            _ = try p.wl_surface.frame(&app.conn, win.surface);
            try p.wl_surface.commit(&app.conn, win.surface);
        }
    }.show;
    try show(&a, w, both[0], points, timeline, 1);
    try a.sync(&d);
    // Nothing yet, not even the window.
    try testing.expectEqual(@as(usize, 0), d.server.windows.items.len);
    try testing.expectEqual(@as(usize, 1), d.server.in_line.items.len);
    try testing.expect(!sync.done(d.server.in_line.items[0].waitsFor().?));
    var fds: std.ArrayList(std.os.linux.pollfd) = .empty;
    defer fds.deinit(testing.allocator);
    try testing.expect(!try d.server.waitsFor(testing.allocator, &fds));
    try testing.expectEqual(@as(usize, 1), fds.items.len);
    line.reach(1);
    // Finished before anyone slept: then nothing would wake the loop, so it may not sleep.
    fds.clearRetainingCapacity();
    try testing.expect(try d.server.waitsFor(testing.allocator, &fds));
    try testing.expectEqual(@as(usize, 0), fds.items.len);
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(5, 5));
    try testing.expectEqual(@as(usize, 1), a.frames);
    try testing.expectEqual(@as(usize, 0), d.server.in_line.items.len);

    // Two in line. A title in between is told at once: it isn't part of a commit.
    try show(&a, w, both[1], points, timeline, 3);
    try show(&a, w, both[0], points, timeline, 5);
    // One without a picture waits its turn all the same.
    _ = try p.wl_surface.frame(c, w.surface);
    try p.wl_surface.commit(c, w.surface);
    try a.sync(&d);
    try testing.expectEqual(@as(usize, 1), a.frames);
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(5, 5));
    // The second alone may not overtake: a timeline can be done at 5 only after 3.
    try testing.expect(!try line.at(2));
    line.reach(3);
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(5, 5));
    try testing.expectEqual(@as(usize, 2), a.frames);
    // Point 2 is where the app reads that its first picture is free.
    try a.sync(&d);
    try testing.expectEqual(@as(usize, 1), d.server.in_line.items.len);

    // The window goes away while one still waits.
    try p.xdg_toplevel.destroy(c, w.toplevel);
    try p.xdg_surface.destroy(c, w.xdg);
    try a.sync(&d);
    try testing.expectEqual(@as(usize, 0), d.server.in_line.items.len);
    try testing.expectEqualStrings("", t.reason_buf[0..t.reason_len]);

    // An app that ends with one in line.
    var b: App = try .init(&d);
    const other: Win = try .init(&b, &d);
    const more_syncs = try b.bind(Syncs, 1);
    const theirs = try photos.buffer(&b, try b.bind(Dmabuf, 3), 0);
    try show(&b, other, theirs, try Syncs.get_surface(&b.conn, more_syncs, other.surface), try Syncs.import_timeline(&b.conn, more_syncs, @fromBackingInt(sync.dup(line.fd).?)), 50);
    try b.sync(&d);
    try testing.expectEqual(@as(usize, 1), d.server.in_line.items.len);
    b.deinit();
    d.turn();
    try testing.expectEqual(@as(usize, 0), d.server.in_line.items.len);
}

test "a window waits for a page that the card still draws, but not for ever" {
    const card = try Shop.card();
    const photos: Photos = try .init(100, 80);
    defer photos.deinit();
    photos.fill(0, .of(0, 0, 100, 80), 0xff0000);
    photos.fill(1, .of(0, 0, 100, 80), 0x0000ff);
    const line: Line = try .init(card);
    defer line.deinit();
    for ([_]bool{ true, false }) |in_time| {
        var d: Desk = try .initWith(testing.allocator, 200, 160, 120, card);
        defer d.deinit();
        var a: App = try .init(&d);
        defer a.deinit();
        const c = &a.conn;
        const w: Win = try .init(&a, &d);
        var small: t.Paper = try .init(&a, 60, 50, t.xrgb, 0x00ff00);
        defer small.deinit();
        var large: t.Paper = try .init(&a, 100, 80, t.xrgb, 0);
        defer large.deinit();
        const page = try p.wl_compositor.create_surface(c, a.compositor);
        const part = try p.wl_subcompositor.get_subsurface(c, a.subcompositor, page, w.surface);
        try p.wl_subsurface.set_desync(c, part);
        try t.present(&a, page, &small);
        try w.show(&a, &d, &small);
        const window = d.server.windows.items[0];
        try testing.expectEqual([2]i32{ 60, 50 }, window.size);

        const syncs = try a.bind(Syncs, 1);
        const timeline = try Syncs.import_timeline(c, syncs, @fromBackingInt(sync.dup(line.fd).?));
        const points = try Syncs.get_surface(c, syncs, page);
        const first: u32 = if (in_time) 1 else 11;
        try p.xdg_surface.set_window_geometry(c, w.xdg, 0, 0, 100, 80);
        try w.show(&a, &d, &large);
        try attach(&a, page, try photos.buffer(&a, try a.bind(Dmabuf, 3), 0));
        try Synced.set_acquire_point(c, points, timeline, 0, first);
        try Synced.set_release_point(c, points, timeline, 0, first + 1);
        try p.wl_surface.commit(c, page);
        try a.sync(&d);
        try testing.expectEqual([2]i32{ 60, 50 }, window.size);
        var fds: std.ArrayList(std.os.linux.pollfd) = .empty;
        defer fds.deinit(testing.allocator);
        try testing.expect(!try d.server.waitsFor(testing.allocator, &fds));
        try testing.expectEqual(@as(usize, 1), fds.items.len);
        if (in_time) {
            line.reach(first);
            fds.clearRetainingCapacity();
            try testing.expect(try d.server.waitsFor(testing.allocator, &fds));
        } else d.server.time +%= 150;
        try a.sync(&d);
        try testing.expectEqual([2]i32{ 100, 80 }, window.size);
        // Too late: the window goes on without its page, which comes when it is finished.
        if (!in_time) {
            try testing.expectEqual(@as(usize, 1), d.server.in_line.items.len);
            line.reach(first);
            try a.sync(&d);
        }
        const r = window.place();
        try testing.expectEqual(@as(u32, 0xffff0000), d.at(@intCast(r.x0 + 90), @intCast(r.y0 + 70)));
        try testing.expect(!a.broken);
    }
}

test "the timeline says when a picture is free, and not before" {
    const card = try Shop.card();
    const photos: Photos = try .init(100, 80);
    defer photos.deinit();
    const line: Line = try .init(card);
    defer line.deinit();
    var d: Desk = try .initWith(testing.allocator, 100, 80, 120, card);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const c = &a.conn;
    const dmabuf = try a.bind(Dmabuf, 3);
    const syncs = try a.bind(Syncs, 1);
    const w: Win = try .init(&a, &d);
    const timeline = try Syncs.import_timeline(c, syncs, @fromBackingInt(sync.dup(line.fd).?));
    const points = try Syncs.get_surface(c, syncs, w.surface);
    // Points set before stay good without it.
    line.reach(1);
    for (0..4) |i| {
        try attach(&a, w.surface, try photos.buffer(&a, dmabuf, i % 2));
        try Synced.set_acquire_point(c, points, timeline, 0, 1);
        try Synced.set_release_point(c, points, timeline, 0, @intCast(10 + i));
        if (i == 3) try Syncs.destroy(c, syncs);
        try p.wl_surface.commit(c, w.surface);
        try a.sync(&d);
        try testing.expectEqual(i > 0, try line.at(@intCast(10 + i -| 1)));
        try testing.expect(!try line.at(@intCast(10 + i)));
    }
    try more.wp_linux_drm_syncobj_timeline_v1.destroy(c, timeline);
    try p.wl_surface.attach(c, w.surface, 0, 0, 0);
    try p.wl_surface.commit(c, w.surface);
    try a.sync(&d);
    try testing.expect(try line.at(13));
    try testing.expectEqualStrings("", t.reason_buf[0..t.reason_len]);
}

test "an app that says nothing about it is waited for all the same" {
    const card = try Shop.card();
    const photos: Photos = try .init(100, 80);
    defer photos.deinit();
    photos.fill(0, .of(0, 0, 100, 80), 0xff0000);
    var d: Desk = try .initWith(testing.allocator, 100, 80, 120, card);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const w: Win = try .init(&a, &d);
    const buffer = try photos.buffer(&a, try a.bind(Dmabuf, 3), 0);
    try a.sync(&d);
    // The file of its picture also tells when the drawing is done. This one stands in for it.
    const slow = try sys.eventFd();
    defer sys.close(slow);
    const planes = &a.client.conn.get(buffer).?.data.buffer.from.card.planes;
    sys.close(planes.fds[0]);
    planes.fds[0] = sync.dup(slow).?;
    // A part in step with its window: both wait.
    const s = try p.wl_compositor.create_surface(&a.conn, a.compositor);
    _ = try p.wl_subcompositor.get_subsurface(&a.conn, a.subcompositor, s, w.surface);
    try attach(&a, s, buffer);
    try p.wl_surface.commit(&a.conn, s);
    var paper: Paper = try .init(&a, 100, 80, t.xrgb, 0x0000ff00);
    defer paper.deinit();
    try w.show(&a, &d, &paper);
    try testing.expectEqual(@as(u32, t.background), d.at(5, 5));
    // The app's memory was copied, so it has that back already.
    try testing.expectEqual(@as(usize, 1), a.releases);
    try sys.writeAll(slow, std.mem.asBytes(&@as(u64, 1)));
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(5, 5));
}

test "which pictures the card takes is told in every version" {
    const card = try Shop.card();
    _ = try Shop.app();
    var d: Desk = try .initWith(testing.allocator, 100, 80, 120, card);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const c = &a.conn;
    const Feedback = more.zwp_linux_dmabuf_feedback_v1;
    const old = try a.bind(Dmabuf, 3);
    const new = try a.bind(Dmabuf, 5);
    const feedback = try Dmabuf.get_default_feedback(c, new);
    const s = try p.wl_compositor.create_surface(c, a.compositor);
    _ = try Dmabuf.get_surface_feedback(c, new, s);
    try c.flush();
    d.turn();
    var modifiers: usize = 0;
    var indices: usize = 0;
    var dones: usize = 0;
    while (try c.next()) |m| {
        if (try m.as(Dmabuf)) |e| {
            try testing.expectEqual(old, m.id);
            if (e == .modifier) {
                const x = card.formats.items[modifiers];
                try testing.expectEqual(x.fourcc, e.modifier.format);
                try testing.expectEqual(x.modifier, @as(u64, e.modifier.modifier_hi) << 32 | e.modifier.modifier_lo);
                modifiers += 1;
            }
        }
        if (try m.as(Feedback)) |e| switch (e) {
            .format_table => |x| {
                const fd = @backingInt(x.fd);
                defer sys.close(fd);
                try testing.expectEqual(card.formats.items.len * 16, x.size);
                var last: [16]u8 = undefined;
                try testing.expectEqual(@as(usize, 16), linux.pread(fd, &last, 16, x.size - 16));
                const want = card.formats.items[card.formats.items.len - 1];
                try testing.expectEqual(want.fourcc, std.mem.readInt(u32, last[0..4], .native));
                try testing.expectEqual(want.modifier, std.mem.readInt(u64, last[8..16], .native));
                // Nobody can change it for the others.
                try testing.expect(linux.errno(linux.ftruncate(fd, 0)) != .SUCCESS);
                try testing.expect(linux.errno(linux.pwrite(fd, &last, 16, 0)) != .SUCCESS);
            },
            inline .main_device, .tranche_target_device => |x| try testing.expectEqualSlices(u8, std.mem.asBytes(&card.number), x.device.bytes),
            .tranche_formats => |x| if (m.id == feedback) {
                indices += x.indices.bytes.len / 2;
            },
            .done => dones += 1,
            else => {},
        };
    }
    try testing.expectEqual(card.formats.items.len, modifiers);
    try testing.expectEqual(card.formats.items.len, indices);
    try testing.expectEqual(@as(usize, 2), dones);
}

test "a picture made on request comes with a number of ours, or a no" {
    const card = try Shop.card();
    const photos: Photos = try .init(64, 48);
    defer photos.deinit();
    photos.fill(0, .of(0, 0, 64, 48), 0xff0000);
    var d: Desk = try .initWith(testing.allocator, 100, 80, 120, card);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const w: Win = try .init(&a, &d);
    const dmabuf = try a.bind(Dmabuf, 3);
    const params = try photos.describe(&a, dmabuf, 0);
    try Params.create(&a.conn, params, 64, 48, photos.planes(0).fourcc, 0);
    // Upside down: refused politely.
    const second = try photos.describe(&a, dmabuf, 0);
    try Params.create(&a.conn, second, 64, 48, photos.planes(0).fourcc, Params.Flags.y_invert);
    // Not a picture at all.
    const third = try Dmabuf.create_params(&a.conn, dmabuf);
    const q = photos.planes(0);
    try Params.add(&a.conn, third, @fromBackingInt(try sys.sharedMemory("x", 1 << 16)), 0, 0, q.strides[0], @truncate(q.modifier >> 32), @truncate(q.modifier));
    try Params.create(&a.conn, third, 64, 48, q.fourcc, 0);
    try a.conn.flush();
    d.turn();
    var made: u32 = 0;
    var refused: usize = 0;
    while (try a.conn.next()) |m| if (try m.as(Params)) |e| switch (e) {
        .created => |x| made = x.buffer,
        .failed => refused += 1,
    };
    try testing.expectEqual(@as(usize, 2), refused);
    try testing.expect(made >= zui.wl.server_start);
    try attach(&a, w.surface, made);
    try p.wl_surface.commit(&a.conn, w.surface);
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(50, 40));
    try testing.expectEqualStrings("", t.reason_buf[0..t.reason_len]);
}

test "broken rules of pictures in the card" {
    const card = try Shop.card();
    const photos: Photos = try .init(64, 48);
    defer photos.deinit();
    const S = struct {
        var them: Photos = undefined;
        var q: *card_mod.Planes = undefined;

        fn add(a: *App, params: u32, plane: u32, modifier: u64) !void {
            try Params.add(&a.conn, params, @fromBackingInt(sync.dup(q.fds[0]).?), plane, q.offsets[0], q.strides[0], @truncate(modifier >> 32), @truncate(modifier));
        }

        /// A window, its points and a timeline.
        fn points(a: *App, d: *Desk) !struct { Win, u32, u32 } {
            const w: Win = try .init(a, d);
            const syncs = try a.bind(Syncs, 1);
            const line: Line = try .init(d.server.screen.card.?);
            defer line.deinit();
            return .{ w, try Syncs.get_surface(&a.conn, syncs, w.surface), try Syncs.import_timeline(&a.conn, syncs, @fromBackingInt(sync.dup(line.fd).?)) };
        }
    };
    S.them = photos;
    S.q = photos.planes(0);
    const Case = struct { []const u8, *const fn (a: *App, d: *Desk, dmabuf: u32) anyerror!void };
    const cases = [_]Case{
        .{ "plane 4", struct {
            fn f(a: *App, _: *Desk, m: u32) !void {
                try S.add(a, try Dmabuf.create_params(&a.conn, m), 4, S.q.modifier);
            }
        }.f },
        .{ "second time", struct {
            fn f(a: *App, _: *Desk, m: u32) !void {
                const params = try Dmabuf.create_params(&a.conn, m);
                try S.add(a, params, 0, S.q.modifier);
                try S.add(a, params, 0, S.q.modifier);
            }
        }.f },
        .{ "different modifiers", struct {
            fn f(a: *App, _: *Desk, m: u32) !void {
                const params = try Dmabuf.create_params(&a.conn, m);
                try S.add(a, params, 0, S.q.modifier);
                try S.add(a, params, 1, S.q.modifier ^ 1);
            }
        }.f },
        .{ "became a buffer already", struct {
            fn f(a: *App, _: *Desk, m: u32) !void {
                const params = try S.them.describe(a, m, 0);
                _ = try Params.create_immed(&a.conn, params, 64, 48, S.q.fourcc, 0);
                _ = try Params.create_immed(&a.conn, params, 64, 48, S.q.fourcc, 0);
            }
        }.f },
        .{ "no planes", struct {
            fn f(a: *App, _: *Desk, m: u32) !void {
                try Params.create(&a.conn, try Dmabuf.create_params(&a.conn, m), 64, 48, S.q.fourcc, 0);
            }
        }.f },
        .{ "plane is missing", struct {
            fn f(a: *App, _: *Desk, m: u32) !void {
                const params = try Dmabuf.create_params(&a.conn, m);
                try S.add(a, params, 1, S.q.modifier);
                try Params.create(&a.conn, params, 64, 48, S.q.fourcc, 0);
            }
        }.f },
        .{ "a picture of 0x48", struct {
            fn f(a: *App, _: *Desk, m: u32) !void {
                try Params.create(&a.conn, try S.them.describe(a, m, 0), 0, 48, S.q.fourcc, 0);
            }
        }.f },
        .{ "isn't known", struct {
            fn f(a: *App, _: *Desk, m: u32) !void {
                try Params.create(&a.conn, try S.them.describe(a, m, 0), 64, 48, 0x20202020, 0);
            }
        }.f },
        .{ "doesn't come with modifier", struct {
            fn f(a: *App, _: *Desk, m: u32) !void {
                const params = try Dmabuf.create_params(&a.conn, m);
                try S.add(a, params, 0, 0x1234567890);
                try Params.create(&a.conn, params, 64, 48, S.q.fourcc, 0);
            }
        }.f },
        .{ "ends at", struct {
            fn f(a: *App, _: *Desk, m: u32) !void {
                const params = try Dmabuf.create_params(&a.conn, m);
                try Params.add(&a.conn, params, @fromBackingInt(sync.dup(S.q.fds[0]).?), 0, 1 << 30, S.q.strides[0], @truncate(S.q.modifier >> 32), @truncate(S.q.modifier));
                try Params.create(&a.conn, params, 64, 48, S.q.fourcc, 0);
            }
        }.f },
        .{ "can't use this picture", struct {
            fn f(a: *App, _: *Desk, m: u32) !void {
                const params = try Dmabuf.create_params(&a.conn, m);
                try Params.add(&a.conn, params, @fromBackingInt(try sys.sharedMemory("x", 1 << 16)), 0, 0, S.q.strides[0], @truncate(S.q.modifier >> 32), @truncate(S.q.modifier));
                _ = try Params.create_immed(&a.conn, params, 64, 48, S.q.fourcc, 0);
            }
        }.f },
        .{ "no timeline", struct {
            fn f(a: *App, _: *Desk, _: u32) !void {
                _ = try Syncs.import_timeline(&a.conn, try a.bind(Syncs, 1), @fromBackingInt(try sys.sharedMemory("x", 4096)));
            }
        }.f },
        .{ "has one already", struct {
            fn f(a: *App, _: *Desk, _: u32) !void {
                const syncs = try a.bind(Syncs, 1);
                const s = try p.wl_compositor.create_surface(&a.conn, a.compositor);
                _ = try Syncs.get_surface(&a.conn, syncs, s);
                _ = try Syncs.get_surface(&a.conn, syncs, s);
            }
        }.f },
        .{ "its surface is gone", struct {
            fn f(a: *App, d: *Desk, _: u32) !void {
                const w, const points, const line = try S.points(a, d);
                try p.xdg_toplevel.destroy(&a.conn, w.toplevel);
                try p.xdg_surface.destroy(&a.conn, w.xdg);
                try p.wl_surface.destroy(&a.conn, w.surface);
                try Synced.set_acquire_point(&a.conn, points, line, 0, 1);
            }
        }.f },
        .{ "and no picture", struct {
            fn f(a: *App, d: *Desk, _: u32) !void {
                const w, const points, const line = try S.points(a, d);
                try Synced.set_acquire_point(&a.conn, points, line, 0, 1);
                try p.wl_surface.commit(&a.conn, w.surface);
            }
        }.f },
        .{ "when the picture is finished", struct {
            fn f(a: *App, d: *Desk, m: u32) !void {
                const w, _, _ = try S.points(a, d);
                try attach(a, w.surface, try S.them.buffer(a, m, 0));
                try p.wl_surface.commit(&a.conn, w.surface);
            }
        }.f },
        .{ "where to tell", struct {
            fn f(a: *App, d: *Desk, m: u32) !void {
                const w, const points, const line = try S.points(a, d);
                try attach(a, w.surface, try S.them.buffer(a, m, 0));
                try Synced.set_acquire_point(&a.conn, points, line, 0, 1);
                try p.wl_surface.commit(&a.conn, w.surface);
            }
        }.f },
        .{ "free at 1, finished only at 1", struct {
            fn f(a: *App, d: *Desk, m: u32) !void {
                const w, const points, const line = try S.points(a, d);
                try attach(a, w.surface, try S.them.buffer(a, m, 0));
                try Synced.set_acquire_point(&a.conn, points, line, 0, 1);
                try Synced.set_release_point(&a.conn, points, line, 0, 1);
                try p.wl_surface.commit(&a.conn, w.surface);
            }
        }.f },
        .{ "pictures in the card", struct {
            fn f(a: *App, d: *Desk, _: u32) !void {
                const w, const points, const line = try S.points(a, d);
                var paper: Paper = try .init(a, 64, 48, t.xrgb, 0);
                defer paper.deinit();
                try Synced.set_acquire_point(&a.conn, points, line, 0, 1);
                try Synced.set_release_point(&a.conn, points, line, 0, 2);
                try t.present(a, w.surface, &paper);
            }
        }.f },
    };
    var d: Desk = try .initWith(testing.allocator, 100, 80, 120, card);
    defer d.deinit();
    for (cases) |case| {
        var a: App = try .init(&d);
        defer a.deinit();
        t.reason_len = 0;
        try case[1](&a, &d, try a.bind(Dmabuf, 3));
        try a.sync(&d);
        testing.expect(std.mem.find(u8, t.reason_buf[0..t.reason_len], case[0]) != null) catch |err| {
            std.debug.print("wanted \"{s}\", got \"{s}\"\n", .{ case[0], t.reason_buf[0..t.reason_len] });
            return err;
        };
        try testing.expectEqual(@as(usize, 0), d.server.clients.items.len);
    }
}
