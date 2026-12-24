//! Whole-program tests: real apps' messages (sent with zui's own client code) through a socket pair
//! into a `Server`, and a look at the pixels that come out. No threads, no clock, no desktop.

const std = @import("std");
const zui = @import("zui");
const wl = zui.wl;
const p = wl.protocol;
const sys = zui.os.sys;
const linux = std.os.linux;
const testing = std.testing;
const Server = @import("server.zig").Server;
const Client = @import("client.zig").Client;
const Surface = @import("surface.zig").Surface;
const Rect = @import("region.zig").Rect;
const toPixels = @import("paint.zig").toPixels;
const Card = @import("card.zig").Card;
const Painter = @import("paint.zig").Painter;
const more = @import("more");
const globals = @import("client.zig").globals;
const offered = @import("client.zig").offered;
const Hands = @import("input_tests.zig").Hands;
const Plate = @import("layer_tests.zig").Plate;
const sync = @import("sync.zig");
const fuzz_rounds = @import("build_options").fuzz_rounds;
const seed = @import("build_options").seed;

pub const background = 0xff101010;

/// A server and a beat, without a clock.
pub const Desk = struct {
    server: Server,
    now: u64 = 0,

    pub fn init(gpa: std.mem.Allocator, w: u32, h: u32, scale: u32) !Desk {
        return .initWith(gpa, w, h, scale, null);
    }

    /// `card` draws, if there is one. It has no canvases before and after.
    pub fn initWith(gpa: std.mem.Allocator, w: u32, h: u32, scale: u32, card: ?*Card) !Desk {
        reason_len = 0;
        if (card) |it| try it.makeCanvases(2, w, h, null);
        errdefer if (card) |it| it.dropCanvases();
        var d: Desk = .{ .server = try .init(gpa, .{ .width = w, .height = h, .scale = scale, .background = background, .card = card }, .{ .layout = "us" }) };
        d.server.log = note;
        d.server.focus.follow_after = null;
        // Only the windows, at their place at once. The tests of the scene switch it on.
        d.server.scene.with_wall = false;
        // Nor does it get dark by itself.
        d.server.rest.wants = .{ .dark = 0, .sleep = 0 };
        d.server.scene.style.motion.on = false;
        d.server.scene.style.shadow = .{ .strength = 0, .line = false };
        d.server.scene.style.corner.radius = 0;
        return d;
    }

    pub fn deinit(d: *Desk) void {
        const card = d.server.screen.card;
        d.server.deinit();
        const it = card orelse return;
        std.debug.assert(it.shots == 0);
        for (it.leaving.items) |l| sync.wait(l.fence, std.time.ns_per_s);
        it.settle();
        it.dropCanvases();
    }

    /// The screen gets another size, scale or beat, as `main` does it.
    pub fn reshape(d: *Desk, to: @import("screen.zig").Shape) !void {
        if (d.server.screen.card) |card| {
            card.quiet();
            card.dropCanvases();
            try card.makeCanvases(2, to.width, to.height, null);
        }
        try d.server.reshape(to);
    }

    /// One turn, and the picture it made is shown.
    pub fn turn(d: *Desk) void {
        for (0..64) |_| {
            var busy = false;
            for (d.server.clients.items) |c| busy = c.work() or busy;
            _ = d.server.settle(true);
            if (!busy) break;
        }
        if (d.server.failed) |err| if (err != error.OutOfMemory) std.debug.panic("no picture: {s}", .{@errorName(err)});
        // The card isn't ours alone, so nobody knows how long it takes. The tests don't care.
        if (d.server.screen.card) |card| if (card.fence) |fence| sync.wait(fence, std.time.ns_per_s);
        d.now += 7_000_000;
        d.server.shown(d.now);
        d.server.scene.now = d.now;
        _ = d.server.settle(true);
    }

    /// Everything switched on that a person sees.
    pub fn dress(d: *Desk) void {
        d.server.scene.with_wall = true;
        d.server.scene.style = .{};
        d.server.changed();
    }

    /// Until nothing moves.
    pub fn rest(d: *Desk) void {
        for (0..1000) |_| {
            // An app that never draws what it was asked for is waited for by the clock.
            d.server.time +%= 7;
            d.turn();
            if (!d.server.scene.moving) return;
        }
        std.debug.panic("it never rests", .{});
    }

    pub fn at(d: *Desk, x: usize, y: usize) u32 {
        const i = y * d.server.screen.width + x;
        const card = d.server.screen.card orelse return d.server.screen.painter.pixels[i];
        const pixels = card.read(testing.allocator) catch @panic("can't read the card");
        defer testing.allocator.free(pixels);
        return pixels[i];
    }

    /// What is on the screen. The caller frees it.
    fn copy(d: *Desk) ![]u32 {
        if (d.server.screen.card) |card| return card.read(testing.allocator);
        return testing.allocator.dupe(u32, d.server.screen.painter.pixels);
    }

    /// The same windows, drawn by the processor. The caller frees them.
    fn byProcessor(d: *Desk) ![]u32 {
        const s = &d.server.screen;
        var painter: Painter = try .init(testing.allocator, s.width, s.height, s.scale, background, true);
        defer painter.deinit();
        // The desktop's pixels are let go once the card has them.
        d.server.scene.wall.is = null;
        try d.server.scene.collect(&d.server, painter.begin());
        try painter.paint();
        return testing.allocator.dupe(u32, painter.pixels);
    }

    /// Drawing only what changed must have given what drawing everything gives.
    pub fn checkRedraw(d: *Desk) !void {
        // What waits to be drawn isn't on the screen yet, such as one that was frozen just now.
        _ = d.server.screen.pace.shown();
        _ = d.server.settle(true);
        const before = try d.copy();
        defer testing.allocator.free(before);
        d.server.screen.painter.stale = true;
        if (d.server.screen.card) |card| card.spoil();
        d.server.changed();
        _ = d.server.screen.pace.shown();
        _ = d.server.settle(true);
        _ = d.server.screen.pace.shown();
        const pixels = try d.copy();
        defer testing.allocator.free(pixels);
        for (before, pixels, 0..) |a, b, i| if (a != b) {
            std.debug.print("pixel {d}, {d}: {x} in parts, {x} at once\n", .{ i % d.server.screen.width, i / d.server.screen.width, a, b });
            return error.TestUnexpectedResult;
        };
    }

    /// The card must have drawn what the processor draws, but for `most` steps of a colour.
    pub fn checkCard(d: *Desk, most: u32) !void {
        const card = try d.copy();
        defer testing.allocator.free(card);
        const processor = try d.byProcessor();
        defer testing.allocator.free(processor);
        for (card, processor, 0..) |a, b, i| for ([_]u5{ 0, 8, 16 }) |shift| {
            const x = a >> shift & 0xff;
            const y = b >> shift & 0xff;
            worst = @max(worst, @max(x, y) - @min(x, y));
            if (@max(x, y) - @min(x, y) <= most) continue;
            std.debug.print("pixel {d}, {d}: {x} by the card, {x} by the processor\n", .{ i % d.server.screen.width, i / d.server.screen.width, a, b });
            for (d.server.screen.painter.list.items.items) |e| if (e.look.rect.has(@intCast(i % d.server.screen.width), @intCast(i / d.server.screen.width)))
                std.debug.print("  {d} {any} exact {} solid {} clip {any} op {d} src {any} pic {any}\n", .{ e.key, e.look.rect, e.exact, e.look.solid, e.look.clip, e.look.opacity, e.look.source, e.look.picture });
            return error.TestUnexpectedResult;
        };
    }

    pub var worst: u32 = 0;
};

pub var reason_buf: [200]u8 = undefined;
pub var reason_len: usize = 0;

fn note(reason: []const u8) void {
    reason_len = reason.len;
    @memcpy(reason_buf[0..reason.len], reason);
}

/// An app under test.
pub const App = struct {
    conn: wl.Conn,
    client: *Client,
    compositor: u32 = 0,
    subcompositor: u32 = 0,
    shm: u32 = 0,
    output: u32 = 0,
    shell: u32 = 0,
    viewporter: u32 = 0,
    /// Serials of `xdg_surface.configure` not acked yet, by surface id.
    serial: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    last_size: [2]i32 = .{ 0, 0 },
    last_states: usize = 0,
    /// Which states, as bits.
    states: u32 = 0,
    closes: usize = 0,
    frames: usize = 0,
    /// The last question whether it is still there, and whether it answers those.
    pinged: u32 = 0,
    answers: bool = true,
    releases: usize = 0,
    enters: usize = 0,
    /// What its layers were told and didn't answer yet, by their id.
    layers: std.AutoHashMapUnmanaged(u32, Told) = .empty,
    /// What its lock of the screen heard: "locked" and "finished".
    locks: [2]usize = .{ 0, 0 },
    bounds: [2]i32 = .{ 0, 0 },
    /// Whether it was told that glass works here.
    can_frost: ?bool = null,
    can_blur: ?bool = null,
    /// The server sent something that makes no sense.
    broken: bool = false,
    /// The last word for one of its windows, and how many words of others ended.
    word: [32]u8 = @splat(0),
    ended_words: usize = 0,
    /// Its mouse, keyboard and clipboard, if it wants them (input_tests.zig).
    hands: ?*Hands = null,
    /// Its line as the panel (shell_tests.zig).
    panel: ?*@import("shell_tests.zig").Panel = null,
    /// Its line to the clipboard as the panel (share_tests.zig).
    keeper: ?*@import("share_tests.zig").Keeper = null,

    const Told = struct { serial: u32, size: [2]i32 };

    pub fn init(d: *Desk) !App {
        const pair = try sys.socketPair();
        var a: App = .{ .conn = try .fromFd(pair[0], .client), .client = try d.server.connect(pair[1]) };
        const registry = try p.wl_display.get_registry(&a.conn, 1);
        inline for (.{ p.wl_compositor, p.wl_subcompositor, p.wl_shm, p.wl_output, p.xdg_wm_base, p.wp_viewporter }, .{ 6, 1, 1, 4, 6, 1 }, .{ 1, 2, 3, 4, 5, 7 }, .{ "compositor", "subcompositor", "shm", "output", "shell", "viewporter" }) |I, version, name, field| {
            const id = try a.conn.create(&I.interface, version);
            try a.conn.send(registry, 0, .{ @as(u32, name), @as([]const u8, I.name), @as(u32, version), id });
            @field(a, field) = id;
        }
        return a;
    }

    /// One of the server's other globals.
    pub fn bind(a: *App, comptime I: type, version: u32) !u32 {
        const name = for (globals, 1..) |g, name| {
            if (g[0] == &I.interface) break name;
        } else unreachable;
        const id = try a.conn.create(&I.interface, version);
        // 2 is the registry.
        try a.conn.send(@as(u32, 2), 0, .{ @as(u32, @intCast(name)), @as([]const u8, I.name), version, id });
        return id;
    }

    pub fn deinit(a: *App) void {
        a.serial.deinit(testing.allocator);
        a.layers.deinit(testing.allocator);
        a.conn.deinit();
    }

    /// Sends, lets the server work, and reads the answers.
    pub fn sync(a: *App, d: *Desk) !void {
        a.conn.flush() catch {};
        d.turn();
        try a.listen();
    }

    pub fn listen(a: *App) !void {
        while (true) {
            const m = (a.conn.next() catch |err| {
                a.broken = err == error.BadMessage;
                return;
            }) orelse break;
            if (a.hands) |h| try h.hear(m);
            if (a.panel) |q| try q.hear(m);
            if (a.keeper) |k| try k.hear(m);
            if (try m.as(p.xdg_surface)) |e| try a.serial.put(testing.allocator, m.id, e.configure.serial);
            if (try m.as(p.zwlr_layer_surface_v1)) |e| switch (e) {
                .configure => |c| try a.layers.put(testing.allocator, m.id, .{ .serial = c.serial, .size = .{ @intCast(c.width), @intCast(c.height) } }),
                .closed => a.closes += 1,
            };
            if (try m.as(p.ext_session_lock_surface_v1)) |e| try a.layers.put(testing.allocator, m.id, .{ .serial = e.configure.serial, .size = .{ @intCast(e.configure.width), @intCast(e.configure.height) } });
            if (try m.as(p.ext_session_lock_v1)) |e| a.locks[@backingInt(std.meta.activeTag(e))] += 1;
            if (try m.as(more.ryo_frost_manager_v1)) |e| a.can_frost = e.can.on != 0;
            if (try m.as(p.ext_background_effect_manager_v1)) |e| a.can_blur = e.capabilities.flags & 1 != 0;
            if (try m.as(p.wl_callback)) |_| {
                a.frames += 1;
            }
            if (try m.as(p.wl_buffer)) |_| a.releases += 1;
            if (try m.as(more.zxdg_exported_v2)) |e| a.word = e.handle.handle[0..32].*;
            if (try m.as(more.zxdg_imported_v2)) |_| a.ended_words += 1;
            if (try m.as(p.xdg_wm_base)) |e| {
                a.pinged = e.ping.serial;
                if (a.answers) try p.xdg_wm_base.pong(&a.conn, m.id, e.ping.serial);
            }
            if (try m.as(p.wl_surface)) |e| if (e == .enter) {
                a.enters += 1;
            };
            if (try m.as(p.xdg_toplevel)) |e| switch (e) {
                .configure => |c| {
                    a.last_size = .{ c.width, c.height };
                    a.last_states = c.states.bytes.len / 4;
                    a.states = 0;
                    for (0..a.last_states) |i| a.states |= @as(u32, 1) << @intCast(std.mem.readInt(u32, c.states.bytes[i * 4 ..][0..4], .little));
                },
                .configure_bounds => |b| a.bounds = .{ b.width, b.height },
                .close => a.closes += 1,
                else => {},
            };
        }
    }
};

/// A picture an app draws in.
pub const Paper = struct {
    fd: sys.fd_t,
    memory: []align(std.heap.page_size_min) u8,
    buffer: u32,
    w: i32,
    h: i32,

    pub fn init(a: *App, w: i32, h: i32, format: u32, color: u32) !Paper {
        const size: usize = @intCast(w * h * 4);
        const fd = try sys.sharedMemory("paper", size);
        const memory = try sys.mapShared(fd, size);
        const dup: sys.fd_t = @intCast(try sys.check(linux.dup(fd)));
        const pool = try p.wl_shm.create_pool(&a.conn, a.shm, @fromBackingInt(dup), @intCast(size));
        const buffer = try p.wl_shm_pool.create_buffer(&a.conn, pool, 0, w, h, w * 4, format);
        try p.wl_shm_pool.destroy(&a.conn, pool);
        var paper: Paper = .{ .fd = fd, .memory = memory, .buffer = buffer, .w = w, .h = h };
        paper.fill(.of(0, 0, w, h), color);
        return paper;
    }

    pub fn deinit(q: *Paper) void {
        sys.unmap(q.memory);
        sys.close(q.fd);
    }

    pub fn pixels(q: *Paper) []u32 {
        return @ptrCast(q.memory);
    }

    pub fn fill(q: *Paper, r: Rect, color: u32) void {
        const cut = r.intersect(.of(0, 0, q.w, q.h));
        var y = cut.y0;
        while (y < cut.y1) : (y += 1) {
            const row: usize = @intCast(y * q.w);
            @memset(q.pixels()[row + @as(usize, @intCast(cut.x0)) .. row + @as(usize, @intCast(cut.x1))], color);
        }
    }
};

pub const Win = struct {
    surface: u32,
    xdg: u32,
    toplevel: u32,

    pub fn init(a: *App, d: *Desk) !Win {
        const s = try p.wl_compositor.create_surface(&a.conn, a.compositor);
        const xdg = try p.xdg_wm_base.get_xdg_surface(&a.conn, a.shell, s);
        const w: Win = .{ .surface = s, .xdg = xdg, .toplevel = try p.xdg_surface.get_toplevel(&a.conn, xdg) };
        try p.wl_surface.commit(&a.conn, s);
        try a.sync(d);
        try w.ack(a);
        return w;
    }

    pub fn ack(w: Win, a: *App) !void {
        const got = a.serial.fetchRemove(w.xdg) orelse return error.NoConfigure;
        try p.xdg_surface.ack_configure(&a.conn, w.xdg, got.value);
    }

    pub fn show(w: Win, a: *App, d: *Desk, paper: *const Paper) !void {
        try present(a, w.surface, paper);
        try a.sync(d);
    }
};

pub fn present(a: *App, surface: u32, paper: *const Paper) !void {
    try p.wl_surface.attach(&a.conn, surface, paper.buffer, 0, 0);
    try p.wl_surface.damage_buffer(&a.conn, surface, 0, 0, paper.w, paper.h);
    try p.wl_surface.commit(&a.conn, surface);
}

pub const argb = p.wl_shm.Format.argb8888;
pub const xrgb = p.wl_shm.Format.xrgb8888;

test "a window appears in the middle, with its own pixels, and goes away" {
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const w: Win = try .init(&a, &d);
    try testing.expectEqual([2]i32{ 100, 80 }, a.bounds);
    var paper: Paper = try .init(&a, 40, 20, argb, 0x80800000);
    defer paper.deinit();
    paper.pixels()[0] = 0xff00ff00;
    _ = try p.wl_surface.frame(&a.conn, w.surface);
    try w.show(&a, &d, &paper);
    try testing.expectEqual(@as(usize, 1), a.frames);
    try testing.expectEqual(@as(usize, 1), a.releases);
    try testing.expectEqual(@as(usize, 1), a.enters);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(30, 30));
    try testing.expectEqual(@as(u32, 0xff880808), d.at(31, 30));
    try testing.expectEqual(@as(u32, background), d.at(29, 30));
    try testing.expectEqual(@as(u32, background), d.at(70, 30));
    // It is the active one: a configure with one state.
    try testing.expectEqual(@as(usize, 1), a.last_states);
    try testing.expectEqual([2]i32{ 40, 20 }, a.last_size);
    try testing.expect(d.server.screen.pace.resting());

    // Only what the app names is taken over.
    paper.fill(.of(0, 0, 40, 20), 0xff0000ff);
    try p.wl_surface.attach(&a.conn, w.surface, paper.buffer, 0, 0);
    try p.wl_surface.damage(&a.conn, w.surface, 5, 5, 2, 2);
    try p.wl_surface.commit(&a.conn, w.surface);
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(35, 35));
    try testing.expectEqual(@as(u32, 0xff880808), d.at(37, 35));

    try p.wl_surface.attach(&a.conn, w.surface, 0, 0, 0);
    try p.wl_surface.commit(&a.conn, w.surface);
    try a.sync(&d);
    try testing.expectEqual(@as(u32, background), d.at(35, 35));
    try testing.expectEqual(@as(usize, 0), d.server.windows.items.len);

    // And again, from the start.
    try p.wl_surface.commit(&a.conn, w.surface);
    try a.sync(&d);
    try w.ack(&a);
    try w.show(&a, &d, &paper);
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(35, 35));
    try testing.expectEqual(@as(usize, 0), reason_len);
}

test "changes named in units reach the right pixels at scale 2" {
    var d: Desk = try .init(testing.allocator, 100, 80, 240);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const w: Win = try .init(&a, &d);
    var paper: Paper = try .init(&a, 100, 80, xrgb, 0x00ff0000);
    defer paper.deinit();
    try p.wl_surface.set_buffer_scale(&a.conn, w.surface, 2);
    try w.show(&a, &d, &paper);
    paper.fill(.of(60, 50, 4, 4), 0x000000ff);
    try p.wl_surface.attach(&a.conn, w.surface, paper.buffer, 0, 0);
    try p.wl_surface.damage(&a.conn, w.surface, 30, 25, 2, 2);
    try p.wl_surface.commit(&a.conn, w.surface);
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(60, 50));
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(63, 53));
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(64, 53));
}

test "a destroyed buffer is still shown, and its number is free for something else" {
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const w: Win = try .init(&a, &d);
    var paper: Paper = try .init(&a, 100, 80, xrgb, 0x00ff0000);
    defer paper.deinit();
    try p.wl_surface.attach(&a.conn, w.surface, paper.buffer, 0, 0);
    try p.wl_buffer.destroy(&a.conn, paper.buffer);
    try a.sync(&d);
    // Fill every free number, so the buffer's is among them.
    for (0..20) |_| _ = try p.wl_compositor.create_region(&a.conn, a.compositor);
    try testing.expect(a.conn.interfaceOf(paper.buffer) == &p.wl_region.interface);
    try p.wl_surface.damage_buffer(&a.conn, w.surface, 0, 0, 100, 80);
    try p.wl_surface.commit(&a.conn, w.surface);
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(5, 5));
    try testing.expect(!a.broken and a.releases == 0);
}

test "an app that hangs up leaves nothing behind, and the others stay" {
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    var b: App = try .init(&d);
    const wa: Win = try .init(&a, &d);
    var red: Paper = try .init(&a, 100, 80, xrgb, 0x00ff0000);
    defer red.deinit();
    try wa.show(&a, &d, &red);
    const wb: Win = try .init(&b, &d);
    var blue: Paper = try .init(&b, 100, 80, xrgb, 0x000000ff);
    defer blue.deinit();
    try wb.show(&b, &d, &blue);
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(5, 5));
    b.deinit();
    d.turn();
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(5, 5));
    try testing.expectEqual(@as(usize, 1), d.server.clients.items.len);
}

test "parts move with their window, above and below it, and in step" {
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const w: Win = try .init(&a, &d);
    var base: Paper = try .init(&a, 100, 80, xrgb, 0x00202020);
    defer base.deinit();
    var red: Paper = try .init(&a, 10, 10, xrgb, 0x00ff0000);
    defer red.deinit();
    var blue: Paper = try .init(&a, 10, 10, xrgb, 0x000000ff);
    defer blue.deinit();

    const s = try p.wl_compositor.create_surface(&a.conn, a.compositor);
    const part = try p.wl_subcompositor.get_subsurface(&a.conn, a.subcompositor, s, w.surface);
    try p.wl_subsurface.set_position(&a.conn, part, 20, 30);
    try present(&a, s, &red);
    try w.show(&a, &d, &base);
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(20, 30));
    try testing.expectEqual(@as(u32, 0xff202020), d.at(30, 40));

    // In step: nothing until the window commits, then both the place and the picture.
    try p.wl_subsurface.set_position(&a.conn, part, 50, 30);
    try present(&a, s, &blue);
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(20, 30));
    try testing.expectEqual(@as(u32, 0xff202020), d.at(50, 30));
    try p.wl_surface.commit(&a.conn, w.surface);
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xff202020), d.at(20, 30));
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(50, 30));

    // On its own: at once.
    try p.wl_subsurface.set_desync(&a.conn, part);
    try present(&a, s, &red);
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(50, 30));

    // Below the window: hidden by it.
    try p.wl_subsurface.place_below(&a.conn, part, w.surface);
    try p.wl_surface.commit(&a.conn, w.surface);
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xff202020), d.at(50, 30));
    try p.wl_subsurface.place_above(&a.conn, part, w.surface);
    try p.wl_surface.commit(&a.conn, w.surface);
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(50, 30));
    try p.wl_subsurface.destroy(&a.conn, part);
    try a.sync(&d);
    try testing.expectEqual(@as(u32, 0xff202020), d.at(50, 30));
    try testing.expectEqual(@as(usize, 0), reason_len);
}

test "a title bar beside the window's own picture is part of the window" {
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const w: Win = try .init(&a, &d);
    var base: Paper = try .init(&a, 40, 20, xrgb, 0x00202020);
    defer base.deinit();
    var title: Paper = try .init(&a, 40, 10, xrgb, 0x00ff0000);
    defer title.deinit();
    var shadow: Paper = try .init(&a, 60, 50, argb, 0x01000000);
    defer shadow.deinit();
    var parts: [2]u32 = undefined;
    for ([_]*Paper{ &shadow, &title }, [_][2]i32{ .{ -10, -20 }, .{ 0, -10 } }, &parts) |paper, at, *id| {
        const s = try p.wl_compositor.create_surface(&a.conn, a.compositor);
        id.* = s;
        const part = try p.wl_subcompositor.get_subsurface(&a.conn, a.subcompositor, s, w.surface);
        try p.wl_subsurface.set_position(&a.conn, part, at[0], at[1]);
        try present(&a, s, paper);
    }
    // More than there is, below.
    try p.xdg_surface.set_window_geometry(&a.conn, w.xdg, 0, -10, 40, 400);
    try w.show(&a, &d, &base);
    // The shadow ends 10 below the picture: 40x40 in all, in the middle of 100x80.
    const window = d.server.windows.items[0];
    try testing.expectEqual(Rect.of(30, 20, 40, 40), window.place());
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(30, 20));
    try testing.expectEqual(@as(u32, 0xff202020), d.at(30, 30));
    // It isn't worked out again until the app names another, even when the shadow goes.
    try p.wl_surface.attach(&a.conn, parts[0], 0, 0, 0);
    try p.wl_surface.commit(&a.conn, parts[0]);
    var small: Paper = try .init(&a, 30, 20, xrgb, 0x00202020);
    defer small.deinit();
    try w.show(&a, &d, &small);
    try testing.expectEqual(Rect.of(30, 20, 40, 40), window.place());
    try p.xdg_surface.set_window_geometry(&a.conn, w.xdg, 0, -10, 30, 30);
    try w.show(&a, &d, &small);
    try testing.expectEqual(Rect.of(30, 20, 30, 30), window.place());
}

test "a window without a word about its size is all of its parts" {
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const w: Win = try .init(&a, &d);
    var base: Paper = try .init(&a, 40, 20, xrgb, 0x00202020);
    defer base.deinit();
    var title: Paper = try .init(&a, 50, 10, xrgb, 0x00ff0000);
    defer title.deinit();
    const s = try p.wl_compositor.create_surface(&a.conn, a.compositor);
    const part = try p.wl_subcompositor.get_subsurface(&a.conn, a.subcompositor, s, w.surface);
    try p.wl_subsurface.set_position(&a.conn, part, 0, -10);
    try present(&a, s, &title);
    try w.show(&a, &d, &base);
    try testing.expectEqual(Rect.of(25, 25, 50, 30), d.server.windows.items[0].place());
}

test "a turned picture comes out upright, all eight ways" {
    // The surface is 3 wide and 2 high, its units numbered 1 to 6 by row. Each case lists the
    // picture (by row) an app would hand over, following the protocol's words: 1 is "turned 90
    // degrees counter-clockwise", 4 is "flipped around a vertical axis", 5 to 7 are flipped and
    // then turned.
    const cases = [8][]const u32{
        &.{ 1, 2, 3, 4, 5, 6 },
        &.{ 3, 6, 2, 5, 1, 4 },
        &.{ 6, 5, 4, 3, 2, 1 },
        &.{ 4, 1, 5, 2, 6, 3 },
        &.{ 3, 2, 1, 6, 5, 4 },
        &.{ 1, 4, 2, 5, 3, 6 },
        &.{ 4, 5, 6, 1, 2, 3 },
        &.{ 6, 3, 5, 2, 4, 1 },
    };
    for (cases, 0..) |picture, transform| {
        var d: Desk = try .init(testing.allocator, 3, 2, 120);
        defer d.deinit();
        var a: App = try .init(&d);
        defer a.deinit();
        const w: Win = try .init(&a, &d);
        var paper: Paper = if (transform % 2 == 0) try .init(&a, 3, 2, xrgb, 0) else try .init(&a, 2, 3, xrgb, 0);
        defer paper.deinit();
        for (paper.pixels(), picture) |*pixel, n| pixel.* = n * 0x10;
        try p.wl_surface.set_buffer_transform(&a.conn, w.surface, @intCast(transform));
        try w.show(&a, &d, &paper);
        for (0..6) |i| testing.expectEqual(0xff000000 | @as(u32, @intCast(i + 1)) * 0x10, d.at(i % 3, i / 3)) catch |err| {
            std.debug.print("transform {d}, unit {d}\n", .{ transform, i });
            return err;
        };
    }
}

test "full screen and back to the old place" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const w: Win = try .init(&a, &d);
    var small: Paper = try .init(&a, 40, 20, xrgb, 0x00ff0000);
    defer small.deinit();
    var large: Paper = try .init(&a, 200, 100, xrgb, 0x0000ff00);
    defer large.deinit();
    try w.show(&a, &d, &small);
    try p.xdg_toplevel.set_fullscreen(&a.conn, w.toplevel, 0);
    try a.sync(&d);
    try testing.expectEqual([2]i32{ 200, 100 }, a.last_size);
    try testing.expectEqual(@as(usize, 2), a.last_states);
    try w.ack(&a);
    try w.show(&a, &d, &large);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(0, 0));
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(199, 99));
    try p.xdg_toplevel.unset_fullscreen(&a.conn, w.toplevel);
    try a.sync(&d);
    try testing.expectEqual([2]i32{ 40, 20 }, a.last_size);
    try w.ack(&a);
    try w.show(&a, &d, &small);
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(80, 40));
    try testing.expectEqual(@as(u32, background), d.at(79, 40));
    try testing.expectEqual(@as(usize, 0), reason_len);
}

test "broken rules are told and cut off, nothing else suffers" {
    const Case = struct { []const u8, *const fn (*App, *Desk) anyerror!void };
    const cases = [_]Case{
        .{ "before the first configure", struct {
            fn f(a: *App, _: *Desk) !void {
                const s = try p.wl_compositor.create_surface(&a.conn, a.compositor);
                const xdg = try p.xdg_wm_base.get_xdg_surface(&a.conn, a.shell, s);
                _ = try p.xdg_surface.get_toplevel(&a.conn, xdg);
                var paper: Paper = try .init(a, 4, 4, xrgb, 0);
                defer paper.deinit();
                try present(a, s, &paper);
            }
        }.f },
        .{ "was never sent", struct {
            fn f(a: *App, d: *Desk) !void {
                const w: Win = try .init(a, d);
                try p.xdg_surface.ack_configure(&a.conn, w.xdg, 999999);
            }
        }.f },
        .{ "file in memory", struct {
            fn f(a: *App, _: *Desk) !void {
                const pipe = try sys.socketPair();
                sys.close(pipe[1]);
                _ = try p.wl_shm.create_pool(&a.conn, a.shm, @fromBackingInt(pipe[0]), 4096);
            }
        }.f },
        .{
            "smaller than the pool",
            struct {
                // A file that shrinks after the buffer was made: with a mapping this would be SIGBUS.
                fn f(a: *App, d: *Desk) !void {
                    const w: Win = try .init(a, d);
                    var paper: Paper = try .init(a, 64, 64, xrgb, 0);
                    defer paper.deinit();
                    _ = try sys.check(linux.ftruncate(paper.fd, 100));
                    try present(a, w.surface, &paper);
                }
            }.f,
        },
        .{ "with stride", struct {
            fn f(a: *App, _: *Desk) !void {
                const pool = try p.wl_shm.create_pool(&a.conn, a.shm, @fromBackingInt(try sys.sharedMemory("x", 4096)), 4096);
                _ = try p.wl_shm_pool.create_buffer(&a.conn, pool, 0, 64, 64, 256, xrgb);
            }
        }.f },
        .{ "part of itself", struct {
            fn f(a: *App, _: *Desk) !void {
                const s = try p.wl_compositor.create_surface(&a.conn, a.compositor);
                const t = try p.wl_compositor.create_surface(&a.conn, a.compositor);
                _ = try p.wl_subcompositor.get_subsurface(&a.conn, a.subcompositor, s, t);
                _ = try p.wl_subcompositor.get_subsurface(&a.conn, a.subcompositor, t, s);
            }
        }.f },
        .{
            "bad arguments",
            struct {
                // A region where a surface belongs.
                fn f(a: *App, _: *Desk) !void {
                    const g = try p.wl_compositor.create_region(&a.conn, a.compositor);
                    _ = try p.xdg_wm_base.get_xdg_surface(&a.conn, a.shell, g);
                }
            }.f,
        },
        .{ "out of memory", struct {
            fn f(a: *App, d: *Desk) !void {
                const w: Win = try .init(a, d);
                const size = 16384 * 16384 * 4 - 4096;
                const pool = try p.wl_shm.create_pool(&a.conn, a.shm, @fromBackingInt(try sys.sharedMemory("x", size)), size);
                const b = try p.wl_shm_pool.create_buffer(&a.conn, pool, 0, 16384, 16000, 65536, xrgb);
                try p.wl_surface.attach(&a.conn, w.surface, b, 0, 0);
                try p.wl_surface.commit(&a.conn, w.surface);
            }
        }.f },
    };
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    var good: App = try .init(&d);
    defer good.deinit();
    const w: Win = try .init(&good, &d);
    var paper: Paper = try .init(&good, 100, 80, xrgb, 0x00ff0000);
    defer paper.deinit();
    try w.show(&good, &d, &paper);
    for (cases) |case| {
        var a: App = try .init(&d);
        defer a.deinit();
        reason_len = 0;
        try case[1](&a, &d);
        try a.sync(&d);
        testing.expect(std.mem.find(u8, reason_buf[0..reason_len], case[0]) != null) catch |err| {
            std.debug.print("wanted \"{s}\", got \"{s}\"\n", .{ case[0], reason_buf[0..reason_len] });
            return err;
        };
        try testing.expectEqual(@as(usize, 1), d.server.clients.items.len);
        try testing.expectEqual(@as(u32, 0xffff0000), d.at(5, 5));
    }
}

/// A surface of the random scene: its picture and how it is set up.
const Actor = struct {
    app: *App,
    surface: u32,
    xdg: ?Win = null,
    part: ?u32 = null,
    viewport: u32,
    paper: ?Paper = null,
    plain: bool = true,

    fn change(k: *Actor, rnd: std.Random) !void {
        const c = &k.app.conn;
        switch (rnd.uintLessThan(u32, 12)) {
            0...4 => if (k.paper) |*paper| {
                // Draw something somewhere and name just that.
                const r: Rect = .of(rnd.intRangeLessThan(i32, 0, paper.w), rnd.intRangeLessThan(i32, 0, paper.h), rnd.intRangeAtMost(i32, 1, 20), rnd.intRangeAtMost(i32, 1, 20));
                paper.fill(r, color(rnd));
                try p.wl_surface.attach(c, k.surface, paper.buffer, 0, 0);
                if (k.plain and rnd.boolean()) {
                    try p.wl_surface.damage(c, k.surface, r.x0, r.y0, r.width(), r.height());
                } else try p.wl_surface.damage_buffer(c, k.surface, r.x0, r.y0, r.width(), r.height());
            },
            5, 6 => {
                if (k.paper) |*old| {
                    try p.wl_buffer.destroy(c, old.buffer);
                    old.deinit();
                }
                k.paper = null;
                try p.wp_viewport.set_source(c, k.viewport, .fromFloat(-1), .fromFloat(-1), .fromFloat(-1), .fromFloat(-1));
                // Even sizes, so a scale of 2 is allowed.
                var w = rnd.intRangeAtMost(i32, 1, 40) * 2;
                var h = rnd.intRangeAtMost(i32, 1, 30) * 2;
                if (rnd.boolean()) {
                    // Pixel for pixel, as an app that knows the scale draws.
                    try p.wp_viewport.set_destination(c, k.viewport, w, h);
                    try p.wl_surface.set_buffer_scale(c, k.surface, 1);
                    try p.wl_surface.set_buffer_transform(c, k.surface, 0);
                    w = toPixels(w, k.app.client.server.screen.scale);
                    h = toPixels(h, k.app.client.server.screen.scale);
                    k.plain = false;
                }
                k.paper = try .init(k.app, w, h, if (rnd.boolean()) argb else xrgb, color(rnd));
                try p.wl_surface.attach(c, k.surface, k.paper.?.buffer, 0, 0);
                try p.wl_surface.damage_buffer(c, k.surface, 0, 0, w, h);
            },
            7 => if (rnd.boolean()) {
                try p.wp_viewport.set_destination(c, k.viewport, rnd.intRangeAtMost(i32, 1, 90), rnd.intRangeAtMost(i32, 1, 70));
                k.plain = false;
                if (k.paper) |paper| if (rnd.boolean()) {
                    // A part of the picture that fits however it is turned.
                    const most = @as(f64, @floatFromInt(@min(paper.w, paper.h))) / 4;
                    const part = struct {
                        fn part(r: std.Random, least: f64, top: f64) wl.Fixed {
                            return .fromFloat(least + r.float(f64) * (top - least));
                        }
                    }.part;
                    if (most >= 1) try p.wp_viewport.set_source(c, k.viewport, part(rnd, 0, most), part(rnd, 0, most), part(rnd, 0.5, most), part(rnd, 0.5, most));
                };
            } else {
                try p.wp_viewport.set_source(c, k.viewport, .fromFloat(-1), .fromFloat(-1), .fromFloat(-1), .fromFloat(-1));
                try p.wp_viewport.set_destination(c, k.viewport, -1, -1);
                k.plain = false;
            },
            8 => if (k.part) |part| try p.wl_subsurface.set_position(c, part, rnd.intRangeAtMost(i32, -30, 60), rnd.intRangeAtMost(i32, -30, 60)),
            9 => {
                try p.wl_surface.set_buffer_transform(c, k.surface, rnd.intRangeAtMost(i32, 0, 7));
                k.plain = false;
            },
            10 => {
                const even = if (k.paper) |paper| @mod(paper.w | paper.h, 2) == 0 else true;
                try p.wl_surface.set_buffer_scale(c, k.surface, if (even) rnd.intRangeAtMost(i32, 1, 2) else 1);
                k.plain = false;
            },
            else => {
                // A solid part, true or not: a lie may look wrong, but always the same.
                const g = try p.wl_compositor.create_region(c, k.app.compositor);
                try p.wl_region.add(c, g, rnd.intRangeAtMost(i32, -5, 30), rnd.intRangeAtMost(i32, -5, 30), rnd.intRangeAtMost(i32, 1, 50), rnd.intRangeAtMost(i32, 1, 50));
                try p.wl_surface.set_opaque_region(c, k.surface, g);
                try p.wl_region.destroy(c, g);
            },
        }
    }

    fn color(rnd: std.Random) u32 {
        return switch (rnd.uintLessThan(u32, 4)) {
            0 => 0,
            1 => 0x40302010,
            else => rnd.int(u32) | 0xff000000,
        };
    }
};

test "drawing only what changed gives the same picture as drawing it all" {
    try randomScenes(null, @max(8, fuzz_rounds / 25));
}

/// With a card, it must also give what the processor gives.
pub fn randomScenes(card: ?*Card, rounds: usize) !void {
    var random = std.Random.DefaultPrng.init(seed);
    const rnd = random.random();
    for (0..rounds) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        const scale = ([_]u32{ 120, 150, 180, 240, 200, 90 })[rnd.uintLessThan(usize, 6)];
        var d: Desk = try .initWith(testing.allocator, 160, 120, scale, card);
        defer d.deinit();
        var apps: [2]App = undefined;
        for (&apps) |*a| a.* = try .init(&d);
        defer for (&apps) |*a| a.deinit();
        var actors: [7]Actor = undefined;
        for (&actors, 0..) |*k, i| {
            const a = &apps[i % 2];
            // Three windows, and four parts, some of them parts of parts.
            const win: ?Win = if (i < 3) try .init(a, &d) else null;
            const s = if (win) |w| w.surface else try p.wl_compositor.create_surface(&a.conn, a.compositor);
            const parent = if (i < 3) 0 else if (i < 5) i - 2 else i - 2;
            const part: ?u32 = if (i < 3) null else try p.wl_subcompositor.get_subsurface(&a.conn, a.subcompositor, s, actors[parent].surface);
            if (part != null and rnd.boolean()) try p.wl_subsurface.set_desync(&a.conn, part.?);
            k.* = .{ .app = a, .surface = s, .xdg = win, .part = part, .viewport = try p.wp_viewporter.get_viewport(&a.conn, a.viewporter, s) };
            k.paper = try .init(a, 40, 30, argb, 0xff000000 | rnd.int(u32));
            try present(a, s, &k.paper.?);
        }
        defer for (&actors) |*k| if (k.paper) |*paper| paper.deinit();
        for (0..60) |_| {
            for (0..rnd.intRangeAtMost(usize, 1, 5)) |_| {
                const k = &actors[rnd.uintLessThan(usize, actors.len)];
                try k.change(rnd);
                if (rnd.uintLessThan(u32, 4) != 0) try p.wl_surface.commit(&k.app.conn, k.surface);
            }
            if (rnd.uintLessThan(u32, 8) == 0) {
                // Another window comes to the top.
                const list = d.server.windows.items;
                if (list.len > 1) std.mem.swap(@TypeOf(list[0]), &list[rnd.uintLessThan(usize, list.len)], &list[list.len - 1]);
                d.server.changed();
            }
            for (&apps) |*a| try a.sync(&d);
            try testing.expectEqualStrings("", reason_buf[0..reason_len]);
            if (card != null) try d.checkCard(3);
            try d.checkRedraw();
        }
    }
}

test "naming the solid parts saves work and changes nothing" {
    for ([_]u32{ 120, 150, 240 }) |scale| for ([_]bool{ true, false }) |exact| {
        var seen: [2][120 * 80]u32 = undefined;
        for (&seen, [_]bool{ false, true }) |*pixels, named| {
            var d: Desk = try .init(testing.allocator, 120, 80, scale);
            defer d.deinit();
            var a: App = try .init(&d);
            defer a.deinit();
            const under: Win = try .init(&a, &d);
            var white: Paper = try .init(&a, 60, 40, xrgb, 0xffffff);
            defer white.deinit();
            try under.show(&a, &d, &white);
            const w: Win = try .init(&a, &d);
            const viewport = try p.wp_viewporter.get_viewport(&a.conn, a.viewporter, w.surface);
            try p.wp_viewport.set_destination(&a.conn, viewport, 20, 11);
            const size: [2]i32 = if (exact) .{ toPixels(20, scale), toPixels(11, scale) } else .{ 10, 9 };
            // The left half is solid, the right half a quarter.
            var paper: Paper = try .init(&a, size[0], size[1], argb, 0x40004000);
            defer paper.deinit();
            paper.fill(.of(0, 0, @divTrunc(size[0], 2), size[1]), 0xff300030);
            if (named) {
                const g = try p.wl_compositor.create_region(&a.conn, a.compositor);
                try p.wl_region.add(&a.conn, g, 0, 0, 10, 11);
                try p.wl_surface.set_opaque_region(&a.conn, w.surface, g);
            }
            try w.show(&a, &d, &paper);
            @memcpy(pixels, d.server.screen.painter.pixels);
        }
        try testing.expectEqualSlices(u32, &seen[0], &seen[1]);
    };
}

/// Values that sit at the edges of what the checks allow.
fn odd(rnd: std.Random) u32 {
    return switch (rnd.uintLessThan(u32, 8)) {
        0 => 0,
        1 => @bitCast(-rnd.intRangeAtMost(i32, 1, 40)),
        2 => std.math.maxInt(i32),
        3 => @bitCast(@as(i32, std.math.minInt(i32))),
        4 => @as(u32, 1) << rnd.int(u5),
        5 => rnd.uintLessThan(u32, 40),
        else => rnd.int(u32),
    };
}

/// A random request that has the right form, so it gets past `Connection`. Most also make sense:
/// one mistake ends an app, and then nothing deeper is reached.
fn scribble(rnd: std.Random, c: *Client, out: *std.ArrayList(u8), fds: *std.ArrayList(sys.fd_t)) !void {
    const gpa = testing.allocator;
    const objects = c.conn.objects.items;
    const wild = rnd.uintLessThan(u32, 60) == 0;
    // First a kind of object, then one of that kind: otherwise a few kinds get all the messages.
    const kinds = [_]type{ p.wl_surface, p.wl_surface, p.wl_surface, p.wl_surface, p.wl_compositor, p.wl_shm, p.wl_shm_pool, p.wl_shm_pool, p.wl_buffer, p.wl_region, p.wl_region, p.wl_registry, p.wl_display, p.wl_subcompositor, p.wl_subsurface, p.wl_subsurface, p.wl_output, p.xdg_wm_base, p.xdg_positioner, p.xdg_surface, p.xdg_surface, p.xdg_toplevel, p.xdg_popup, p.zxdg_decoration_manager_v1, p.zxdg_toplevel_decoration_v1, p.wp_viewporter, p.wp_viewport, p.wp_viewport, p.wp_fractional_scale_manager_v1, p.wp_fractional_scale_v1, p.zxdg_output_manager_v1, p.zxdg_output_v1, p.xdg_activation_v1, p.xdg_activation_token_v1, p.xdg_positioner, p.xdg_popup, p.wl_seat, p.wl_pointer, p.wl_pointer, p.wl_keyboard, p.wp_cursor_shape_manager_v1, p.wp_cursor_shape_device_v1, p.wl_data_device_manager, p.wl_data_source, p.wl_data_source, p.wl_data_device, p.wl_data_device, p.wl_data_offer, more.zwp_primary_selection_device_manager_v1, more.zwp_primary_selection_source_v1, more.zwp_primary_selection_device_v1, more.zwp_primary_selection_offer_v1, more.zwp_pointer_constraints_v1, more.zwp_locked_pointer_v1, more.zwp_confined_pointer_v1, more.zwp_relative_pointer_manager_v1, more.zwp_relative_pointer_v1, more.wp_presentation, more.zwp_linux_dmabuf_v1, more.zwp_linux_buffer_params_v1, more.zwp_linux_buffer_params_v1, more.zwp_linux_buffer_params_v1, more.wp_linux_drm_syncobj_manager_v1, more.wp_linux_drm_syncobj_timeline_v1, more.wp_linux_drm_syncobj_surface_v1, more.wp_linux_drm_syncobj_surface_v1, p.zwlr_layer_shell_v1, p.zwlr_layer_surface_v1, p.zwlr_layer_surface_v1, more.ryo_frost_manager_v1, more.ryo_frost_v1, more.ryo_frost_v1, more.ryo_desk_v1, more.ext_data_control_manager_v1, more.ext_data_control_source_v1, more.ext_data_control_source_v1, more.ext_data_control_device_v1, more.ext_data_control_offer_v1, more.zwp_keyboard_shortcuts_inhibit_manager_v1, more.zwp_keyboard_shortcuts_inhibitor_v1, more.ext_idle_notifier_v1, more.ext_idle_notification_v1, more.zwp_idle_inhibit_manager_v1, more.zwp_idle_inhibitor_v1, more.zxdg_exporter_v2, more.zxdg_exported_v2, more.zxdg_importer_v2, more.zxdg_imported_v2, more.zxdg_imported_v2, more.wp_content_type_manager_v1, more.wp_content_type_v1, more.wp_alpha_modifier_v1, more.wp_alpha_modifier_surface_v1, p.ext_background_effect_manager_v1, p.ext_background_effect_surface_v1 };
    const which = rnd.uintLessThan(usize, kinds.len);
    const interface = inline for (kinds, 0..) |I, i| {
        if (i == which) break &I.interface;
    } else unreachable;
    const own = interface == &p.wl_data_offer.interface or interface == &more.zwp_primary_selection_offer_v1.interface or interface == &more.ext_data_control_offer_v1.interface;
    const at_id = pick(rnd, if (own) c.conn.own.items else objects, interface) orelse return;
    const o = if (own) c.conn.own.items[at_id] else objects[at_id];
    const id = if (own) at_id + wl.server_start else at_id;
    if (interface.requests.len == 0) return;
    const opcode = rnd.uintLessThan(usize, interface.requests.len);
    const info = &interface.requests[opcode];
    if (info.since > o.version) return;
    // Destroying too eagerly leaves nothing to play with.
    if (info.destructor and rnd.uintLessThan(u32, 12) != 0) return;
    const at = out.items.len;
    try out.appendNTimes(gpa, 0, 8);
    const bind = interface == &p.wl_registry.interface;
    const name = rnd.uintLessThan(usize, globals.len);
    if (bind and !wild and (!@import("client.zig").offeredTo(c, globals[name][0]) or (globals[name][0] == &more.ryo_desk_v1.interface and c.server.shell != null))) return out.shrinkRetainingCapacity(at);
    const side = rnd.intRangeAtMost(u32, 1, 32) * 2;
    var kind_at: usize = 0;
    for (info.signature) |letter| {
        if (std.ascii.isDigit(letter) or letter == '?') continue;
        const wants = if (kind_at < info.types.len) info.types[kind_at] else null;
        defer kind_at += 1;
        const word: u32 = switch (letter) {
            'i', 'u' => if (wild)
                odd(rnd)
            else if (bind)
                (if (kind_at == 0) @as(u32, @intCast(name + 1)) else globals[name][1])
            else if (std.mem.eql(u8, info.name, "create_buffer"))
                ([_]u32{ 0, 0, side, 32, side * 4, rnd.uintLessThan(u32, 2) })[kind_at]
            else if (std.mem.eql(u8, info.name, "create_pool") or std.mem.eql(u8, info.name, "resize"))
                1 << 14
            else if (std.mem.eql(u8, info.name, "attach") or std.mem.eql(u8, info.name, "offset"))
                0
            else if (std.mem.eql(u8, info.name, "set_buffer_transform"))
                rnd.uintLessThan(u32, 8)
            else if ((std.mem.eql(u8, info.name, "set_cursor") or std.mem.eql(u8, info.name, "set_shape")) and kind_at == 0)
                c.server.focus.enter_serial
            else if (std.mem.eql(u8, info.name, "set_shape"))
                rnd.intRangeAtMost(u32, 1, 36)
            else if (o.interface == &p.zwlr_layer_surface_v1.interface and !std.mem.eql(u8, info.name, "ack_configure"))
                (if (std.mem.eql(u8, info.name, "set_layer")) rnd.uintLessThan(u32, 4) else if (std.mem.eql(u8, info.name, "set_anchor")) rnd.uintLessThan(u32, 16) else if (std.mem.eql(u8, info.name, "set_keyboard_interactivity")) rnd.uintLessThan(u32, 3) else if (letter == 'i') @bitCast(rnd.intRangeAtMost(i32, -10, 60)) else rnd.uintLessThan(u32, 100))
            else if (std.mem.eql(u8, info.name, "set_count"))
                rnd.intRangeAtMost(u32, 1, 10)
            else if (interface == &more.ryo_desk_v1.interface and kind_at == 0 and c.server.windows.items.len > 0)
                c.server.windows.items[rnd.uintLessThan(usize, c.server.windows.items.len)].number
            else if (std.mem.eql(u8, info.name, "set_glass"))
                rnd.uintLessThan(u32, 2)
            else if (interface == &p.zwlr_layer_shell_v1.interface)
                rnd.uintLessThan(u32, 4)
            else if (std.mem.eql(u8, info.name, "set_anchor") or std.mem.eql(u8, info.name, "set_gravity"))
                rnd.uintLessThan(u32, 9)
            else if (interface == &more.zwp_linux_buffer_params_v1.interface and some_planes != null) blk: {
                const planes = &some_planes.?;
                const modifier = planes.modifier;
                const words: []const u32 = if (std.mem.eql(u8, info.name, "add"))
                    &.{ 0, 0, planes.offsets[0], planes.strides[0], @truncate(modifier >> 32), @truncate(modifier) }
                else if (std.mem.eql(u8, info.name, "create")) &.{ planes.width, planes.height, planes.fourcc, 0 } else &.{ 0, planes.width, planes.height, planes.fourcc, 0 };
                break :blk words[kind_at];
            } else if (std.mem.eql(u8, info.name, "set_acquire_point"))
                if (kind_at == 1) 0 else rnd.intRangeAtMost(u32, 1, 9)
            else if (std.mem.eql(u8, info.name, "set_release_point"))
                if (kind_at == 1) 0 else rnd.intRangeAtMost(u32, 10, 60)
            else if (std.mem.eql(u8, info.name, "lock_pointer") or std.mem.eql(u8, info.name, "confine_pointer"))
                rnd.intRangeAtMost(u32, 1, 2)
            else if (std.mem.eql(u8, info.name, "set_buffer_scale"))
                rnd.intRangeAtMost(u32, 1, 2)
            else if (std.mem.eql(u8, info.name, "resize") and o.interface == &p.xdg_toplevel.interface)
                rnd.intRangeAtMost(u32, 1, 10)
            else if (std.mem.eql(u8, info.name, "ack_configure")) blk: {
                if (o.data != .surface) break :blk 0;
                const sent = o.data.surface.window.?.sent.items;
                if (sent.len == 0) return out.shrinkRetainingCapacity(at);
                break :blk sent[rnd.uintLessThan(usize, sent.len)].goal.serial;
            } else rnd.intRangeAtMost(u32, 1, 60),
            'f' => if (wild) odd(rnd) else if (std.mem.eql(u8, info.name, "set_bounds")) (if (kind_at == 0) rnd.uintLessThan(u32, 100) else rnd.intRangeAtMost(u32, 130, 400)) else if (interface == &more.ryo_frost_v1.interface) rnd.uintLessThan(u32, 40 * 256) + 256 else rnd.intRangeAtMost(u32, 1, 6) * 256,
            'n' => blk: {
                for (objects[2..], 2..) |have, i| if (have.interface == null) break :blk @intCast(i);
                break :blk @intCast(objects.len);
            },
            'o' => blk: {
                const none = std.mem.eql(u8, info.name, "attach") or std.mem.eql(u8, info.name, "set_cursor") or std.mem.eql(u8, info.name, "set_selection");
                if (none and rnd.uintLessThan(u32, 8) == 0) break :blk 0;
                break :blk pick(rnd, objects, wants orelse return out.shrinkRetainingCapacity(at)) orelse {
                    if (wild) break :blk 0;
                    return out.shrinkRetainingCapacity(at);
                };
            },
            's' => {
                const lent = c.server.lent.items;
                const text = if (bind) globals[name][0].name else if (std.mem.eql(u8, info.name, "import_toplevel") and lent.len > 0) &lent[rnd.uintLessThan(usize, lent.len)].word else "abc";
                var len: [4]u8 = undefined;
                std.mem.writeInt(u32, &len, @intCast(text.len + 1), .little);
                try out.appendSlice(gpa, &len);
                try out.appendSlice(gpa, text);
                try out.appendNTimes(gpa, 0, 4 - text.len % 4);
                continue;
            },
            'h' => {
                const real: sys.fd_t = if (std.mem.eql(u8, info.name, "add")) (if (some_planes) |planes| planes.fds[0] else -1) else if (std.mem.eql(u8, info.name, "import_timeline")) some_timeline else -1;
                try fds.append(gpa, if (real >= 0 and !wild) sync.dup(real).? else try sys.sharedMemory("fuzz", 1 << 14));
                continue;
            },
            else => unreachable,
        };
        var four: [4]u8 = undefined;
        std.mem.writeInt(u32, &four, word, .little);
        try out.appendSlice(gpa, &four);
    }
    if (!wild and !sensible(c, o, info.name, out.items[at + 8 ..])) return out.shrinkRetainingCapacity(at);
    std.mem.writeInt(u32, out.items[at..][0..4], id, .little);
    std.mem.writeInt(u32, out.items[at + 4 ..][0..4], @intCast((out.items.len - at) << 16 | opcode), .little);
}

/// Whether an app that knows the rules could send this.
fn sensible(c: *Client, o: @import("wire.zig").Object, name: []const u8, body: []const u8) bool {
    const Of = struct {
        fn surface(client: *Client, bytes: []const u8, i: usize) ?*Surface {
            const other = client.conn.get(std.mem.readInt(u32, bytes[i * 4 ..][0..4], .little)) orelse return null;
            return if (other.data == .surface) other.data.surface else null;
        }
    };
    const is = struct {
        fn is(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
    }.is;
    if (is(name, "get_subsurface")) {
        const s = Of.surface(c, body, 1) orelse return false;
        const parent = Of.surface(c, body, 2) orelse return false;
        return s.part == null and (s.role == .none or s.role == .part) and !parent.within(s);
    }
    if (is(name, "place_above") or is(name, "place_below")) {
        const other = Of.surface(c, body, 0) orelse return false;
        if (o.data != .surface) return true;
        const parent = o.data.surface.part.?.parent orelse return true;
        return other != o.data.surface and (other == parent or (other.part != null and other.part.?.parent == parent));
    }
    if (o.interface == &more.wp_linux_drm_syncobj_manager_v1.interface and is(name, "get_surface")) return (Of.surface(c, body, 1) orelse return false).sync_id == 0;
    if (is(name, "lock_pointer") or is(name, "confine_pointer")) return (Of.surface(c, body, 1) orelse return false).hold == null;
    if (is(name, "set_acquire_point") or is(name, "set_release_point")) return o.data == .surface;
    if (is(name, "commit") and o.interface == &p.wl_surface.interface and o.data == .surface and o.data.surface.sync_id != 0) {
        const pending = &o.data.surface.pending;
        const from_card = pending.picture == .buffer and pending.picture.buffer.from == .card;
        return if (from_card) pending.acquire != null and pending.release != null else pending.picture != .buffer and pending.acquire == null and pending.release == null;
    }
    if (o.data == .params and some_planes != null) {
        if (is(name, "add")) return o.data.params.planes.count == 0 and !o.data.params.used;
        if (!is(name, "destroy")) return o.data.params.planes.count == 1 and !o.data.params.used;
    }
    if (o.interface == &more.ext_data_control_source_v1.interface and is(name, "offer")) return !o.data.source.used;
    if (o.interface == &more.ext_data_control_device_v1.interface and is(name, "set_selection")) return !(c.conn.get(std.mem.readInt(u32, body[0..4], .little)) orelse return true).data.source.used;
    if (is(name, "export_toplevel") or is(name, "set_parent_of")) {
        const s = Of.surface(c, body, if (is(name, "export_toplevel")) 1 else 0) orelse return false;
        return s.window != null and s.window.?.kind == .window;
    }
    if (is(name, "inhibit_shortcuts")) return (Of.surface(c, body, 1) orelse return false).all_keys_id == 0;
    if (is(name, "get_background_effect")) return (Of.surface(c, body, 1) orelse return false).effect_id == 0;
    if (is(name, "set_blur_region")) return o.data == .surface;
    if (is(name, "get_surface_content_type")) return (Of.surface(c, body, 1) orelse return false).content_id == 0;
    if (is(name, "get_surface") and o.interface == &more.wp_alpha_modifier_v1.interface) return (Of.surface(c, body, 1) orelse return false).opacity_id == 0;
    if (is(name, "set_multiplier")) return o.data == .surface;
    if (is(name, "get_frost")) return (Of.surface(c, body, 1) orelse return false).frost_id == 0;
    if (is(name, "get_viewport")) return (Of.surface(c, body, 1) orelse return false).viewport_id == 0;
    if (is(name, "get_fractional_scale")) return (Of.surface(c, body, 1) orelse return false).fractional_id == 0;
    if (is(name, "get_toplevel_decoration")) return (Of.surface(c, body, 1) orelse return false).window.?.decoration_id == 0;
    if (is(name, "get_layer_surface")) {
        const s = Of.surface(c, body, 1) orelse return false;
        return s.xdg_id == 0 and s.window == null and (s.role == .none or s.role == .layer) and s.picture == null and s.pending.picture != .buffer;
    }
    if (is(name, "commit") and o.interface == &p.wl_surface.interface and o.data == .surface) if (o.data.surface.window) |w| if (w.kind == .layer) {
        return w.layer.next.complete() and (w.answered or o.data.surface.pending.picture != .buffer);
    };
    if (is(name, "get_xdg_surface")) {
        const s = Of.surface(c, body, 1) orelse return false;
        return s.xdg_id == 0 and s.role != .part and s.picture == null and s.pending.picture != .buffer;
    }
    if (o.interface == &p.xdg_surface.interface and o.data == .surface) {
        const s = o.data.surface;
        if (is(name, "get_toplevel")) return s.window.?.toplevel_id == 0 and s.role != .popup;
        if (is(name, "get_popup")) {
            const parent = Of.surface(c, body, 1) orelse return false;
            const rules = c.conn.get(std.mem.readInt(u32, body[8..12], .little)).?.data.positioner;
            var deep: usize = 0;
            var at: ?*@import("window.zig").Window = parent.window;
            while (at) |w| : (at = w.parent) deep += 1;
            return s.window.?.toplevel_id == 0 and s.role != .window and parent.window.?.kind != .none and rules.complete() and deep < 16;
        }
        if (is(name, "destroy")) return s.window.?.toplevel_id == 0;
        return s.window.?.kind != .none;
    }
    if (is(name, "grab") and o.data == .surface) return !o.data.surface.window.?.shown;
    if (is(name, "reposition")) return c.conn.get(std.mem.readInt(u32, body[0..4], .little)).?.data.positioner.complete();
    if (is(name, "get_touch")) return false;
    if (is(name, "resize") and o.interface == &p.xdg_toplevel.interface) {
        const side = std.mem.readInt(u32, body[8..12], .little);
        return side < 11 and side & 3 != 3 and side != 0;
    }
    if (is(name, "set_parent") and o.data == .surface) {
        const up = Of.surface(c, body, 0) orelse return true;
        return !up.window.?.isUnder(o.data.surface.window.?);
    }
    if (is(name, "set_cursor")) {
        const s = Of.surface(c, body, 1) orelse return true;
        return s.xdg_id == 0 and (s.role == .none or s.role == .cursor);
    }
    return true;
}

/// One of the objects of a kind, each as likely.
fn pick(rnd: std.Random, objects: []const @import("wire.zig").Object, interface: *const wl.Interface) ?u32 {
    var found: ?u32 = null;
    var count: usize = 0;
    for (objects, 0..) |o, i| if (o.interface == interface) {
        count += 1;
        if (rnd.uintLessThan(usize, count) == 0) found = @intCast(i);
    };
    return found;
}

/// Sends raw bytes and descriptors.
fn post(fd: sys.fd_t, bytes: []const u8, fds: []const sys.fd_t) void {
    const head = @sizeOf(linux.cmsghdr);
    var control: [head + 32 * 4]u8 align(@alignOf(linux.cmsghdr)) = @splat(0);
    const header: linux.cmsghdr = .{ .len = head + fds.len * 4, .level = linux.SOL.SOCKET, .type = linux.SCM.RIGHTS };
    @memcpy(control[0..head], std.mem.asBytes(&header));
    @memcpy(control[head..][0 .. fds.len * 4], std.mem.sliceAsBytes(fds));
    const iov = [_]std.posix.iovec_const{.{ .base = bytes.ptr, .len = bytes.len }};
    const msg: linux.msghdr_const = .{
        .name = null,
        .namelen = 0,
        .iov = &iov,
        .iovlen = 1,
        .control = if (fds.len > 0) &control else null,
        .controllen = if (fds.len > 0) @intCast(std.mem.alignForward(usize, header.len, 8)) else 0,
        .flags = 0,
    };
    _ = linux.sendmsg(fd, &msg, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT);
    for (fds) |one| sys.close(one);
}

/// How many descriptors this process has open, of the first thousand.
fn openCount() usize {
    var count: usize = 0;
    for (0..1000) |fd| {
        if (linux.errno(linux.fcntl(@intCast(fd), linux.F.GETFD, 0)) == .SUCCESS) count += 1;
    }
    return count;
}

/// Gives the app a mouse, a keyboard, a copy and an open menu.
fn equip(a: *App, d: *Desk, window: Win, picture: *const Paper) !void {
    var h: Hands = undefined;
    try h.init(a, 9);
    a.hands = null;
    const c = &a.conn;
    const source = try p.wl_data_device_manager.create_data_source(c, h.manager);
    try p.wl_data_source.offer(c, source, "abc");
    try p.wl_data_device.set_selection(c, h.device, source, 0);
    const marks = try a.bind(more.zwp_primary_selection_device_manager_v1, 1);
    const marked = try more.zwp_primary_selection_device_manager_v1.create_source(c, marks);
    try more.zwp_primary_selection_source_v1.offer(c, marked, "abc");
    try more.zwp_primary_selection_device_v1.set_selection(c, try more.zwp_primary_selection_device_manager_v1.get_device(c, marks, h.seat), marked, 0);
    _ = try more.zwp_relative_pointer_manager_v1.get_relative_pointer(c, try a.bind(more.zwp_relative_pointer_manager_v1, 1), h.pointer);
    const holds = try a.bind(more.zwp_pointer_constraints_v1, 1);
    _ = try more.zwp_pointer_constraints_v1.lock_pointer(c, holds, window.surface, h.pointer, 0, more.zwp_pointer_constraints_v1.Lifetime.persistent);
    _ = try more.wp_presentation.feedback(c, try a.bind(more.wp_presentation, 2), window.surface);
    if (offered(&d.server, &more.zwp_linux_dmabuf_v1.interface)) {
        const m = try a.bind(more.zwp_linux_dmabuf_v1, 5);
        _ = try more.zwp_linux_dmabuf_v1.create_params(c, m);
        _ = try more.zwp_linux_dmabuf_v1.create_params(c, m);
    }
    if (offered(&d.server, &more.wp_linux_drm_syncobj_manager_v1.interface) and some_timeline >= 0) {
        const m = try a.bind(more.wp_linux_drm_syncobj_manager_v1, 1);
        _ = try more.wp_linux_drm_syncobj_manager_v1.import_timeline(c, m, @fromBackingInt(sync.dup(some_timeline).?));
        _ = try more.wp_linux_drm_syncobj_manager_v1.get_surface(c, m, window.surface);
    }
    const rules = try p.xdg_wm_base.create_positioner(c, a.shell);
    try p.xdg_positioner.set_size(c, rules, 32, 32);
    try p.xdg_positioner.set_anchor_rect(c, rules, 5, 5, 10, 10);
    const s = try p.wl_compositor.create_surface(c, a.compositor);
    const xdg = try p.xdg_wm_base.get_xdg_surface(c, a.shell, s);
    _ = try p.xdg_surface.get_popup(c, xdg, window.xdg, rules);
    try p.wl_surface.commit(c, s);
    try a.sync(d);
    try p.xdg_surface.ack_configure(c, xdg, (a.serial.fetchRemove(xdg) orelse return error.NoConfigure).value);
    try present(a, s, picture);
    try a.sync(d);
    const layers = try a.bind(p.zwlr_layer_shell_v1, 3);
    var plate: Plate = try .show(a, d, layers, .{ .size = .{ 0, 20 }, .on = 14, .zone = 20 });
    plate.deinit();
    const glasses = try a.bind(more.ryo_frost_manager_v1, 1);
    for ([_]u32{ plate.surface, window.surface }, [_]u32{ 0, 1 }) |on, from| {
        const g = try more.ryo_frost_manager_v1.get_frost(c, glasses, on);
        try more.ryo_frost_v1.set_shape(c, g, 0, 0, 30, 20, .fromFloat(5), .fromFloat(2.4));
        try more.ryo_frost_v1.set_glass(c, g, .fromFloat(8), .fromFloat(2), .fromFloat(0.6), from);
        try p.wl_surface.commit(c, on);
    }
    try a.sync(d);
}

/// What must hold at every moment.
pub fn checkWindows(d: *Desk) !void {
    const v = &d.server;
    if (v.in_use) |w| try testing.expect(v.visible(w));
    for (v.windows.items) |w| {
        try testing.expect(w.shown);
        try testing.expect(w.active == (v.in_use == w));
        // Dialogs are on the same workspace as their window.
        if (w.over) |up| if (up.shown) try testing.expectEqual(up.desk, w.desk);
        if (w.by) |i| try testing.expect(w.over != null and i.from != null and i.from.?.surface == w.over.?.surface);
        const r = w.place();
        // The app names its size, so only the corner is ours.
        if (w.goal.mode == .maximized) try testing.expect(r.y0 == v.work().y0 and (r.x0 == v.work().x0 or (w.limits.max[0] != 0 and r.x0 > v.work().x0)));
    }
    for (v.layers.items, 0..) |w, i| {
        try testing.expect(w.kind == .layer and w.started and !w.active);
        if (i > 0) try testing.expect(@backingInt(v.layers.items[i - 1].layer.state.level) <= @backingInt(w.layer.state.level));
    }
    const free = v.work();
    try testing.expect(free.width() * 2 >= v.screen.logical().width() and free.height() * 2 >= v.screen.logical().height());
    try testing.expect(v.desk < v.desks);
    for (v.windows.items) |w| try testing.expect(w.desk < v.desks);
    if (v.focus.follow) |to| try testing.expect(to.window.shown);
    if (v.focus.walking) |w| {
        try testing.expect(w.at < w.count);
        for (w.windows[0..w.count]) |x| try testing.expect(std.mem.findScalar(*@import("window.zig").Window, v.windows.items, x) != null);
    }
}

/// Something a hand does. Some places are outside of the screen.
fn fiddle(rnd: std.Random, d: *Desk) void {
    const v = &d.server;
    const f = &v.focus;
    switch (rnd.uintLessThan(u32, 12)) {
        0...4 => v.setPointer(0, .{ rnd.float(f64) * 180 - 10, rnd.float(f64) * 140 - 10 }),
        5, 6 => {
            // The app that must live until the end isn't ended by hand (Meta+Ctrl+Escape and a click).
            const at = v.pointerUnits();
            if (f.killing) if (v.under(at[0], at[1])) |what| if (what == .ours or what.app.surface.client == v.clients.items[0]) return;
            f.button(v, 0, 0x110 + rnd.uintLessThan(u32, 2), true);
        },
        7, 8 => f.button(v, 0, 0x110 + rnd.uintLessThan(u32, 2), false),
        // The Windows key, Alt, Shift and Ctrl more often: with them the others mean something for us.
        9 => f.key(v, 0, switch (rnd.uintLessThan(u32, 4)) {
            0 => rnd.uintLessThan(u32, 90),
            1 => ([_]u32{ 125, 56, 42, 29 })[rnd.uintLessThan(usize, 4)],
            else => ([_]u32{ 1, 2, 3, 4, 7, 14, 15, 16, 32, 33, 41, 62, 103, 104, 105, 106, 108, 109 })[rnd.uintLessThan(usize, 18)],
        }, rnd.uintLessThan(u32, 3) > 0),
        10 => f.scroll(0, .{ .source = if (rnd.boolean()) .wheel else .finger, .axes = .{ null, .{ .value = rnd.float(f64) * 1e3 - 500, .v120 = rnd.intRangeAtMost(i32, -400, 400) } } }),
        11 => switch (rnd.uintLessThan(u32, 12)) {
            0 => v.rest.quiet += 61_000,
            1 => v.rest.sleeps(v),
            2...6 => v.rest.wakes(v),
            7 => v.rest.wants.dark = rnd.uintLessThan(u16, 2),
            else => {},
        },
        else => if (rnd.uintLessThan(u32, 10) == 0) f.letGo(v, 0),
    }
}

test "no message can break the window program" {
    try anyMessage(null, fuzz_rounds, false);
    try anyMessage(null, fuzz_rounds / 3, true);
}

/// A picture in the card and a timeline that random messages may use.
pub var some_planes: ?@import("card.zig").Planes = null;
pub var some_timeline: sys.fd_t = -1;

/// `full`: with the desktop, title bars, shadows and motion.
pub fn anyMessage(card: ?*Card, rounds: usize, full: bool) !void {
    const gpa = testing.allocator;
    var random = std.Random.DefaultPrng.init(seed);
    const rnd = random.random();
    var d: Desk = try .initWith(gpa, 160, 120, 150, card);
    defer d.deinit();
    var good: App = try .init(&d);
    defer good.deinit();
    d.server.focus.follow_after = 50;
    if (full) d.dress();
    const w: Win = try .init(&good, &d);
    var paper: Paper = try .init(&good, 160, 120, xrgb, 0);
    defer paper.deinit();
    try w.show(&good, &d, &paper);

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var fds: std.ArrayList(sys.fd_t) = .empty;
    defer fds.deinit(gpa);
    var trash: [4096]u8 = undefined;
    var sent: usize = 0;
    const open_before = openCount();
    for (0..rounds) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try good.listen();
        // Each starts as a decent app with two windows, one on the screen, and a part.
        var a: App = try .init(&d);
        defer a.deinit();
        const client = a.client;
        // Every other one is the panel.
        if (round % 2 == 0) {
            client.is_panel = true;
            _ = try a.bind(more.ryo_desk_v1, 5);
            const manager = try a.bind(more.ext_data_control_manager_v1, 1);
            _ = try more.ext_data_control_manager_v1.get_data_device(&a.conn, manager, try a.bind(p.wl_seat, 9));
            for (0..3) |_| _ = try more.ext_data_control_manager_v1.create_data_source(&a.conn, manager);
        }
        const first: Win = try .init(&a, &d);
        _ = try Win.init(&a, &d);
        var picture: Paper = try .init(&a, 32, 32, argb, rnd.int(u32));
        defer picture.deinit();
        const s = try p.wl_compositor.create_surface(&a.conn, a.compositor);
        _ = try p.wl_subcompositor.get_subsurface(&a.conn, a.subcompositor, s, first.surface);
        _ = try p.wp_viewporter.get_viewport(&a.conn, a.viewporter, s);
        try present(&a, s, &picture);
        try first.show(&a, &d, &picture);
        try equip(&a, &d, first, &picture);
        for (0..300) |_| {
            if (rnd.uintLessThan(u32, 3) == 0) fiddle(rnd, &d);
            d.server.time +%= rnd.uintLessThan(u32, 40);
            if (std.mem.findScalar(*Client, d.server.clients.items, client) == null) break;
            out.clearRetainingCapacity();
            fds.clearRetainingCapacity();
            try scribble(rnd, client, &out, &fds);
            if (out.items.len == 0) {
                for (fds.items) |fd| sys.close(fd);
                continue;
            }
            sent += 1;
            // Sometimes a byte goes wrong on the way.
            if (rnd.uintLessThan(u32, 200) == 0) out.items[rnd.uintLessThan(usize, out.items.len)] = rnd.int(u8);
            post(a.conn.fd, out.items, fds.items);
            if (rnd.uintLessThan(u32, 4) == 0) {
                d.turn();
                try checkWindows(&d);
                while (linux.errno(linux.read(a.conn.fd, &trash, trash.len)) == .SUCCESS) {
                    if (std.mem.findScalar(*Client, d.server.clients.items, client) == null) break;
                }
                if (rnd.uintLessThan(u32, 8) == 0) try d.checkRedraw();
            } else _ = client.work();
        }
    }
    d.turn();
    for (d.server.clients.items) |c| if (c != good.client) {
        c.conn.ended = true;
    };
    _ = d.server.settle(true);
    // No descriptor stayed open. A fence of the card may have been open before, and be closed by now.
    try testing.expect(openCount() <= open_before);
    // The good app never noticed.
    try testing.expectEqual(@as(usize, 1), d.server.clients.items.len);
    paper.fill(.of(0, 0, 160, 120), 0x0000ff00);
    try w.show(&good, &d, &paper);
    // Wherever the hand left it: back into sight, at its old place.
    d.server.focus.letGo(&d.server, 0);
    // Nor a frozen screen, nor a dark one.
    d.server.capture.end(&d.server);
    d.server.capture.drop();
    d.server.rest.wants.dark = 0;
    d.server.rest.wakes(&d.server);
    const window = good.client.server.windows.items[0];
    window.want = .{};
    window.x = 0;
    window.y = 0;
    d.server.raise(window);
    d.rest();
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(100, 60));
    try d.checkRedraw();
    try testing.expect(sent > rounds * 30);
}

test "running out of memory anywhere is survived" {
    try noMemory(null, false);
    try noMemory(null, true);
}

pub fn noMemory(card: ?*Card, full: bool) !void {
    var fail_at: usize = 0;
    var finished = false;
    while (!finished) : (fail_at += 1) {
        // What the card has came from its own allocator.
        const gpa = if (card) |it| it.gpa else testing.allocator;
        var failing = testing.FailingAllocator.init(gpa, .{});
        var d: Desk = try .initWith(failing.allocator(), 160, 120, 120, card);
        defer d.deinit();
        if (card) |it| it.gpa = failing.allocator();
        defer if (card) |it| {
            it.gpa = gpa;
        };
        if (full) d.dress();
        failing.fail_index = failing.alloc_index + fail_at;
        story(&d) catch {};
        // From here on there is memory again: the next app must work.
        finished = !failing.has_induced_failure;
        failing.fail_index = std.math.maxInt(usize);
        failing.resize_fail_index = std.math.maxInt(usize);
        var a: App = try .init(&d);
        defer a.deinit();
        const w: Win = try .init(&a, &d);
        var paper: Paper = try .init(&a, 160, 120, xrgb, 0x000000ff);
        defer paper.deinit();
        try w.show(&a, &d, &paper);
        d.rest();
        try testing.expectEqual(@as(u32, 0xff0000ff), d.at(80, 60));
    }
    try testing.expect(fail_at > 20);
}

fn story(d: *Desk) !void {
    var a: App = try .init(d);
    defer a.deinit();
    const w: Win = try .init(&a, d);
    var paper: Paper = try .init(&a, 40, 30, argb, 0x80808080);
    defer paper.deinit();
    const s = try p.wl_compositor.create_surface(&a.conn, a.compositor);
    const part = try p.wl_subcompositor.get_subsurface(&a.conn, a.subcompositor, s, w.surface);
    const g = try p.wl_compositor.create_region(&a.conn, a.compositor);
    try p.wl_region.add(&a.conn, g, 1, 1, 10, 10);
    try p.wl_region.subtract(&a.conn, g, 3, 3, 2, 2);
    try p.wl_surface.set_opaque_region(&a.conn, s, g);
    try p.wl_surface.set_input_region(&a.conn, s, g);
    try p.xdg_toplevel.set_title(&a.conn, w.toplevel, "a story");
    _ = try p.wl_surface.frame(&a.conn, s);
    try present(&a, s, &paper);
    _ = try p.wl_surface.frame(&a.conn, w.surface);
    try w.show(&a, d, &paper);
    try p.wl_subsurface.set_desync(&a.conn, part);
    try present(&a, s, &paper);
    try p.xdg_toplevel.set_maximized(&a.conn, w.toplevel);
    try a.sync(d);
    // A new size, which waits for the part that covers all of it.
    var larger: Paper = try .init(&a, 50, 40, argb, 0x80808080);
    defer larger.deinit();
    try p.xdg_surface.set_window_geometry(&a.conn, w.xdg, 0, 0, 50, 40);
    try w.show(&a, d, &larger);
    _ = try p.wl_surface.frame(&a.conn, s);
    try p.wl_surface.commit(&a.conn, s);
    try a.sync(d);
    try present(&a, s, &larger);
    try a.sync(d);
    try p.wl_subsurface.destroy(&a.conn, part);
    try p.wl_surface.destroy(&a.conn, s);
    try a.sync(d);
    const v = &d.server;
    v.setPointer(0, .{ 80, 60 });
    v.focus.button(v, 0, 0x110, true);
    try equip(&a, d, w, &paper);
    _ = try v.cursorImage();
    v.focus.button(v, 0, 0x110, false);
    v.focus.key(v, 0, 30, true);
    v.focus.key(v, 0, 30, false);
    try a.sync(d);
    // It is the panel too, and keeps what was copied.
    a.client.is_panel = true;
    const manager = try a.bind(more.ext_data_control_manager_v1, 1);
    const watch = try more.ext_data_control_manager_v1.get_data_device(&a.conn, manager, try a.bind(p.wl_seat, 9));
    const kept = try more.ext_data_control_manager_v1.create_data_source(&a.conn, manager);
    try more.ext_data_control_source_v1.offer(&a.conn, kept, "text/plain");
    try more.ext_data_control_device_v1.set_selection(&a.conn, watch, kept);
    try a.sync(d);
}

test "an app that never reads is cut off, and one that floods waits its turn" {
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    const pair = try sys.socketPair();
    defer sys.close(pair[0]);
    const c = try d.server.connect(pair[1]);
    // A sync asks for two answers of 12 bytes each.
    var ask: [300][3]u32 = @splat(.{ 1, 12 << 16, 2 });
    var turns: usize = 0;
    while (d.server.clients.items.len > 0) : (turns += 1) {
        try testing.expect(turns < 100_000);
        _ = linux.sendmsg(pair[0], &.{ .name = null, .namelen = 0, .iov = &.{.{ .base = @ptrCast(&ask), .len = @sizeOf(@TypeOf(ask)) }}, .iovlen = 1, .control = null, .controllen = 0, .flags = 0 }, linux.MSG.DONTWAIT | linux.MSG.NOSIGNAL);
        _ = c.work();
        _ = d.server.settle(true);
    }
    try testing.expectEqualStrings("doesn't read its messages", reason_buf[0..reason_len]);
}

test "the cursor stays on the screen, and a picture waits until it may be drawn" {
    var d: Desk = try .init(testing.allocator, 200, 100, 240);
    defer d.deinit();
    const v = &d.server;
    try testing.expect(v.screen.pace.resting());
    // In units: this screen has two pixels for each.
    v.movePointer(0, .{ 5, -3 });
    try testing.expectEqual([2]f64{ 110, 44 }, v.pointer);
    try testing.expect(!v.settle(false) and v.screen.pace.wanted);
    try testing.expect(v.settle(true) and !v.settle(true));
    v.shown(1);
    v.movePointer(0, .{ -1e9, 1e9 });
    try testing.expectEqual([2]f64{ 0, 99 }, v.pointer);
    try testing.expect(v.settle(true));
    v.shown(2);
    // Pushing against the edge changes nothing, nor does less than a pixel.
    v.movePointer(0, .{ -5, 0.2 });
    v.movePointer(0, .{ 0.3, 0 });
    try testing.expect(v.screen.pace.resting());
    v.placePointer(0, .{ 1, 0.5 });
    try testing.expectEqual([2]f64{ 199, 50 }, v.pointer);
}
