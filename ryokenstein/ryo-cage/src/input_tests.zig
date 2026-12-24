//! The mouse, the keys, menus, and copy and paste, as apps see them. Like tests.zig: real messages
//! through a socket pair, no devices and no desktop.

const std = @import("std");
const zui = @import("zui");
const wl = zui.wl;
const p = wl.protocol;
const more = @import("more");
const sys = zui.os.sys;
const testing = std.testing;
const t = @import("tests.zig");
const Desk = t.Desk;
const App = t.App;
const Win = t.Win;
const Paper = t.Paper;
const background = t.background;

const left = 0x110;
const key_a = 30;
const key_shift = 42;

/// An app's mouse, keyboard and clipboard, and what it heard from them, as text.
pub const Hands = struct {
    app: *App,
    seat: u32,
    pointer: u32,
    keyboard: u32,
    manager: u32,
    device: u32,
    shapes: u32,
    activation: u32,
    buf: [8192]u8 = undefined,
    len: usize = 0,
    /// The serial of the last enter, and of the last press.
    enter: u32 = 0,
    press: u32 = 0,
    /// What can be pasted, or 0.
    offer: u32 = 0,
    /// The same for the marked text.
    marked: u32 = 0,
    keymap: ?struct { fd: sys.fd_t, size: u32 } = null,
    token_buf: [64]u8 = undefined,
    token: []const u8 = "",

    /// `version` of the seat. The app must listen before `h` ends.
    pub fn init(h: *Hands, a: *App, version: u32) !void {
        const registry: u32 = 2;
        var ids: [4]u32 = undefined;
        inline for (.{ p.wl_seat, p.wp_cursor_shape_manager_v1, p.wl_data_device_manager, p.xdg_activation_v1 }, .{ version, 1, 3, 1 }, .{ 11, 12, 13, 10 }, &ids) |I, v, name, *id| {
            id.* = try a.conn.create(&I.interface, v);
            try a.conn.send(registry, 0, .{ @as(u32, name), @as([]const u8, I.name), @as(u32, v), id.* });
        }
        const pointer = try p.wl_seat.get_pointer(&a.conn, ids[0]);
        h.* = .{
            .app = a,
            .seat = ids[0],
            .pointer = pointer,
            .keyboard = try p.wl_seat.get_keyboard(&a.conn, ids[0]),
            .manager = ids[2],
            .device = try p.wl_data_device_manager.get_data_device(&a.conn, ids[2], ids[0]),
            .shapes = try p.wp_cursor_shape_manager_v1.get_pointer(&a.conn, ids[1], pointer),
            .activation = ids[3],
        };
        a.hands = h;
    }

    pub fn deinit(h: *Hands) void {
        if (h.keymap) |k| sys.close(k.fd);
        h.app.hands = null;
    }

    fn say(h: *Hands, comptime fmt: []const u8, args: anytype) void {
        h.len += (std.fmt.bufPrint(h.buf[h.len..], fmt ++ " ", args) catch unreachable).len;
    }

    pub fn hear(h: *Hands, m: wl.Message) !void {
        if (try m.as(p.wl_pointer)) |e| switch (e) {
            .enter => |x| {
                h.enter = x.serial;
                h.say("on{d}:{d},{d}", .{ x.surface, x.surface_x.toFloat(), x.surface_y.toFloat() });
            },
            .leave => |x| h.say("off{d}", .{x.surface}),
            .motion => |x| h.say("to:{d},{d}", .{ x.surface_x.toFloat(), x.surface_y.toFloat() }),
            .button => |x| {
                if (x.state == 1) h.press = x.serial;
                h.say("{s}{x}", .{ if (x.state == 1) "press" else "release", x.button });
            },
            .axis => |x| h.say("axis{d}:{d}", .{ x.axis, x.value.toFloat() }),
            .frame => h.say(".", .{}),
            .axis_source => |x| h.say("source{d}", .{x.axis_source}),
            .axis_stop => |x| h.say("stop{d}", .{x.axis}),
            .axis_discrete => |x| h.say("notch{d}:{d}", .{ x.axis, x.discrete }),
            .axis_value120 => |x| h.say("v120{d}:{d}", .{ x.axis, x.value120 }),
            .axis_relative_direction => |x| h.say("turned{d}:{d}", .{ x.axis, x.direction }),
            .warp => {},
        };
        if (try m.as(p.wl_keyboard)) |e| switch (e) {
            .keymap => |x| {
                if (h.keymap) |k| sys.close(k.fd);
                h.keymap = .{ .fd = @backingInt(x.fd), .size = x.size };
            },
            .enter => |x| h.say("keys{d}:{d}", .{ x.surface, x.keys.bytes.len / 4 }),
            .leave => |x| h.say("nokeys{d}", .{x.surface}),
            .key => |x| {
                if (x.state == 1) h.press = x.serial;
                h.say("{s}{d}", .{ if (x.state == 1) "down" else "up", x.key });
            },
            .modifiers => |x| h.say("mods{d}/{d}", .{ x.mods_depressed, x.mods_locked }),
            .repeat_info => |x| h.say("repeat{d}/{d}", .{ x.rate, x.delay }),
        };
        if (try m.as(p.wl_data_device)) |e| switch (e) {
            .data_offer => |x| h.offer = x.id,
            .selection => |x| {
                h.offer = x.id;
                h.say("paste{s}", .{if (x.id == 0) "-nothing" else ""});
            },
            else => h.say("drag", .{}),
        };
        if (try m.as(p.wl_data_offer)) |e| if (e == .offer) h.say("{s}", .{e.offer.mime_type});
        if (try m.as(p.wl_data_source)) |e| switch (e) {
            .send => |x| {
                h.say("send-{s}", .{x.mime_type});
                try sys.writeAll(@backingInt(x.fd), "hello");
                sys.close(@backingInt(x.fd));
            },
            .cancelled => h.say("cancelled", .{}),
            else => {},
        };
        if (try m.as(more.zwp_primary_selection_device_v1)) |e| switch (e) {
            .data_offer => |x| h.marked = x.offer,
            .selection => |x| {
                h.marked = x.id;
                h.say("marked{s}", .{if (x.id == 0) "-nothing" else ""});
            },
        };
        if (try m.as(more.zwp_primary_selection_offer_v1)) |e| h.say("{s}", .{e.offer.mime_type});
        if (try m.as(more.zwp_primary_selection_source_v1)) |e| switch (e) {
            .send => |x| {
                h.say("send-{s}", .{x.mime_type});
                try sys.writeAll(@backingInt(x.fd), "marks");
                sys.close(@backingInt(x.fd));
            },
            .cancelled => h.say("unmarked", .{}),
        };
        if (try m.as(more.zwp_relative_pointer_v1)) |e| h.say("by:{d},{d}", .{ e.relative_motion.dx.toFloat(), e.relative_motion.dy_unaccel.toFloat() });
        if (try m.as(more.ext_idle_notification_v1)) |e| h.say("{s}{d}", .{ @tagName(e), m.id });
        if (try m.as(more.zwp_locked_pointer_v1)) |e| h.say("{s}", .{@tagName(e)});
        if (try m.as(more.zwp_confined_pointer_v1)) |e| h.say("{s}", .{@tagName(e)});
        if (try m.as(p.xdg_popup)) |e| switch (e) {
            .configure => |x| h.say("menu{d}:{d},{d},{d}x{d}", .{ m.id, x.x, x.y, x.width, x.height }),
            .popup_done => h.say("close{d}", .{m.id}),
            .repositioned => |x| h.say("moved{d}", .{x.token}),
        };
        if (try m.as(p.xdg_activation_token_v1)) |e| {
            @memcpy(h.token_buf[0..e.done.token.len], e.done.token);
            h.token = h.token_buf[0..e.done.token.len];
        }
    }

    /// Lets the server work, and checks what the app heard since the last time.
    pub fn expect(h: *Hands, d: *Desk, comptime fmt: []const u8, args: anytype) !void {
        try h.app.sync(d);
        var buf: [1024]u8 = undefined;
        const heard = std.mem.trimEnd(u8, h.buf[0..h.len], " ");
        h.len = 0;
        try testing.expectEqualStrings(try std.fmt.bufPrint(&buf, fmt, args), heard);
        try testing.expect(!h.app.broken);
    }

    pub fn forget(h: *Hands, d: *Desk) !void {
        try h.app.sync(d);
        h.len = 0;
    }
};

/// Puts the mouse at a place on a screen of scale 1.
pub fn go(d: *Desk, x: f64, y: f64) void {
    d.server.setPointer(0, .{ x, y });
}

pub fn click(d: *Desk) void {
    d.server.focus.button(&d.server, 0, left, true);
    d.server.focus.button(&d.server, 0, left, false);
}

/// An app with hands and one window.
pub const Person = struct {
    app: App,
    hands: Hands,
    win: Win,
    paper: Paper,

    /// The window goes to (x, y).
    pub fn init(k: *Person, d: *Desk, x: i32, y: i32, w: i32, h: i32, color: u32) !void {
        k.app = try .init(d);
        try k.hands.init(&k.app, 9);
        k.win = try .init(&k.app, d);
        k.paper = try .init(&k.app, w, h, t.xrgb, color);
        try k.win.show(&k.app, d, &k.paper);
        const window = d.server.activeWindow().?;
        window.x = x;
        window.y = y;
        d.server.changed();
        d.turn();
        try k.hands.forget(d);
    }

    pub fn deinit(k: *Person) void {
        k.hands.deinit();
        k.app.deinit();
        k.paper.deinit();
    }

    pub const Menu = struct { surface: u32, xdg: u32, popup: u32 };

    /// Asks for a menu below the 10 by 10 at (x, y) of a window. It isn't shown yet.
    pub fn menu(k: *Person, parent: u32, x: i32, y: i32, w: i32, h: i32) !Menu {
        const c = &k.app.conn;
        const rules = try k.rulesFor(x, y, w, h);
        const s = try p.wl_compositor.create_surface(c, k.app.compositor);
        const xdg = try p.xdg_wm_base.get_xdg_surface(c, k.app.shell, s);
        const popup = try p.xdg_surface.get_popup(c, xdg, parent, rules);
        try p.xdg_positioner.destroy(c, rules);
        return .{ .surface = s, .xdg = xdg, .popup = popup };
    }

    fn rulesFor(k: *Person, x: i32, y: i32, w: i32, h: i32) !u32 {
        const P = p.xdg_positioner;
        const c = &k.app.conn;
        const rules = try p.xdg_wm_base.create_positioner(c, k.app.shell);
        try P.set_size(c, rules, w, h);
        try P.set_anchor_rect(c, rules, x, y, 10, 10);
        try P.set_anchor(c, rules, P.Anchor.bottom_left);
        try P.set_gravity(c, rules, P.Gravity.bottom_right);
        try P.set_constraint_adjustment(c, rules, P.ConstraintAdjustment.slide_x | P.ConstraintAdjustment.flip_y);
        return rules;
    }

    /// The first commit, the ack and the picture.
    pub fn showMenu(k: *Person, d: *Desk, m: Menu, paper: *const Paper) !void {
        try p.wl_surface.commit(&k.app.conn, m.surface);
        try k.app.sync(d);
        const got = k.app.serial.fetchRemove(m.xdg) orelse return error.NoConfigure;
        try p.xdg_surface.ack_configure(&k.app.conn, m.xdg, got.value);
        try t.present(&k.app, m.surface, paper);
        try k.app.sync(d);
    }
};

test "the mouse is on the surface under it, and stays with it while a button is down" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    go(&d, 190, 90);
    var k: Person = undefined;
    try k.init(&d, 20, 10, 60, 40, 0);
    defer k.deinit();
    const s = k.win.surface;
    const h = &k.hands;
    go(&d, 30, 15);
    try h.expect(&d, "on{d}:10,5 .", .{s});
    go(&d, 31.5, 15);
    // Nothing new: nothing said.
    go(&d, 31.5, 15);
    try h.expect(&d, "to:11.5,5 .", .{});
    d.server.focus.button(&d.server, 0, left, true);
    go(&d, 120, 15);
    try h.expect(&d, "press110 . to:100,5 .", .{});
    d.server.focus.button(&d.server, 0, left, false);
    try h.expect(&d, "release110 . off{d} .", .{s});
    // A window that comes under a mouse that rests.
    const w = d.server.activeWindow().?;
    w.x = 100;
    try h.expect(&d, "on{d}:20,5 .", .{s});
    // A part above the window has it instead, and a part that lets the mouse through hasn't.
    const c = &k.app.conn;
    const part = try p.wl_compositor.create_surface(c, k.app.compositor);
    _ = try p.wl_subcompositor.get_subsurface(c, k.app.subcompositor, part, s);
    try t.present(&k.app, part, &k.paper);
    try p.wl_surface.commit(c, s);
    try h.expect(&d, "off{d} . on{d}:20,5 .", .{ s, part });
    try p.wl_surface.set_input_region(c, part, try p.wl_compositor.create_region(c, k.app.compositor));
    try p.wl_surface.commit(c, part);
    try p.wl_surface.commit(c, s);
    try h.expect(&d, "off{d} . on{d}:20,5 .", .{ part, s });
    // An app that gets a second pointer hears where it is.
    _ = try p.wl_seat.get_pointer(c, h.seat);
    try h.expect(&d, "on{d}:20,5 .", .{s});
    // The window ends with the button down; nothing is left behind.
    d.server.focus.button(&d.server, 0, left, true);
    try p.xdg_toplevel.destroy(c, k.win.toplevel);
    try p.xdg_surface.destroy(c, k.win.xdg);
    try p.wl_surface.destroy(c, s);
    try k.app.sync(&d);
    try testing.expect(d.server.focus.under == null and d.server.focus.keys_on == null);
    d.server.focus.button(&d.server, 0, left, false);
    try testing.expectEqualStrings("", t.reason_buf[0..t.reason_len]);
}

test "a click brings a window to the front, and the keys go with it" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    go(&d, 190, 90);
    var a: Person = undefined;
    try a.init(&d, 0, 0, 60, 40, 0x00ff0000);
    defer a.deinit();
    const f = &d.server.focus;
    const v = &d.server;
    f.key(v, 0, key_a, true);
    // One that went up without going down: its press was for us.
    f.key(v, 0, 14, false);
    try a.hands.expect(&d, "down30", .{});
    var b: Person = undefined;
    try b.init(&d, 30, 20, 60, 40, 0x000000ff);
    defer b.deinit();
    try a.hands.expect(&d, "nokeys{d}", .{a.win.surface});
    // The key is still down, but the new window never heard the press: it learns so.
    try testing.expectEqual(@as(usize, 1), f.down_count);
    f.key(v, 0, key_a, false);
    f.key(v, 0, key_shift, true);
    f.key(v, 0, key_a, true);
    // The same key of a second keyboard changes nothing.
    f.key(v, 0, key_a, true);
    try b.hands.expect(&d, "up30 down42 mods1/0 down30", .{});
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(40, 30));

    go(&d, 40, 30);
    try b.hands.expect(&d, "on{d}:10,10 .", .{b.win.surface});
    go(&d, 10, 10);
    click(&d);
    try a.hands.expect(&d, "on{d}:10,10 . press110 . release110 . paste-nothing keys{d}:2 mods1/0", .{ a.win.surface, a.win.surface });
    try b.hands.expect(&d, "off{d} . nokeys{d}", .{ b.win.surface, b.win.surface });
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(40, 30));
    // A click and a key right after it, read in one go: the key is for the clicked window.
    f.key(v, 0, key_shift, false);
    f.key(v, 0, key_a, false);
    try a.hands.forget(&d);
    try b.hands.forget(&d);
    go(&d, 85, 50);
    click(&d);
    f.key(v, 0, key_a, true);
    try b.hands.expect(&d, "on{d}:55,30 . press110 . release110 . paste-nothing keys{d}:0 mods0/0 down30", .{ b.win.surface, b.win.surface });
    f.key(v, 0, key_a, false);
    go(&d, 10, 10);
    click(&d);
    f.key(v, 0, key_shift, true);
    f.key(v, 0, key_a, true);
    try a.app.sync(&d);
    // Another text screen comes up: everything is let go.
    f.button(v, 0, left, true);
    try a.hands.forget(&d);
    f.letGo(v, 0);
    try testing.expect(f.down_count == 0 and f.button_count == 0);
    try a.app.sync(&d);
    const heard = a.hands.buf[0..a.hands.len];
    for ([_][]const u8{ "up42", "up30", "mods0/0", "release110" }) |word| try testing.expect(std.mem.find(u8, heard, word) != null);
}

fn mapRead(fd: sys.fd_t, len: usize) ![]align(std.heap.page_size_min) u8 {
    const linux = std.os.linux;
    const addr = try sys.check(linux.mmap(null, len, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0));
    return @as([*]align(std.heap.page_size_min) u8, @ptrFromInt(addr))[0..len];
}

test "an app gets the keyboard's layout as a file it can't change" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    var h: Hands = undefined;
    try h.init(&a, 9);
    defer h.deinit();
    try h.expect(&d, "repeat35/250", .{});
    const k = h.keymap.?;
    const text = try mapRead(k.fd, k.size);
    defer sys.unmap(text);
    try testing.expect(std.mem.startsWith(u8, text, "xkb_keymap") and text[k.size - 1] == 0);
    try testing.expectError(error.Failed, sys.writeAll(k.fd, "x"));
}

test "many files at once reach the app, each with its own message" {
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    // One packet carries at most 28: these need three.
    const count = 60;
    const seat = try a.bind(p.wl_seat, 9);
    for (0..count) |_| _ = try p.wl_seat.get_keyboard(&a.conn, seat);
    try a.conn.flush();
    d.turn();
    try testing.expectEqual(@as(usize, 1), d.server.clients.items.len);
    var got: usize = 0;
    while (try a.conn.next()) |m| if (try m.as(p.wl_keyboard)) |e| switch (e) {
        .keymap => |k| {
            defer sys.close(@backingInt(k.fd));
            const memory = try mapRead(@backingInt(k.fd), k.size);
            defer sys.unmap(memory);
            try testing.expect(std.mem.startsWith(u8, memory, "xkb_keymap"));
            got += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, count), got);
}

test "wheels and fingers scroll, and old apps get whole notches" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    var k: Person = undefined;
    try k.init(&d, 0, 0, 200, 100, 0);
    defer k.deinit();
    var old: Hands = undefined;
    const f = &d.server.focus;
    f.scroll(0, .{ .source = .wheel, .axes = .{ null, .{ .value = 15, .v120 = 120 } } });
    try k.hands.expect(&d, "source0 turned0:0 v1200:120 axis0:15 .", .{});
    f.scroll(0, .{ .source = .finger, .axes = .{ .{ .value = -2.5, .inverted = true }, .{ .value = 4, .inverted = true } } });
    f.scroll(0, .{ .source = .finger, .axes = .{ .{ .value = 0 }, .{ .value = 0 } } });
    try k.hands.expect(&d, "source1 turned1:1 axis1:-2.5 turned0:1 axis0:4 . source1 stop1 stop0 .", .{});
    k.hands.deinit();
    try p.wl_pointer.release(&k.app.conn, k.hands.pointer);
    try old.init(&k.app, 5);
    defer old.deinit();
    k.hands = old;
    k.app.hands = &old;
    try old.forget(&d);
    // Two half notches.
    f.scroll(0, .{ .source = .wheel, .axes = .{ null, .{ .value = 7.5, .v120 = 60 } } });
    try old.expect(&d, "source0 axis0:7.5 .", .{});
    f.scroll(0, .{ .source = .wheel, .axes = .{ null, .{ .value = 7.5, .v120 = 60 } } });
    try old.expect(&d, "source0 notch0:1 axis0:7.5 .", .{});
}

test "a menu opens where the app says, has the keys, and a click beside it closes it" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    go(&d, 199, 99);
    var other: Person = undefined;
    try other.init(&d, 140, 0, 60, 100, 0x000000ff);
    defer other.deinit();
    var k: Person = undefined;
    try k.init(&d, 20, 10, 80, 40, 0x00ff0000);
    defer k.deinit();
    const h = &k.hands;
    const c = &k.app.conn;
    var green: Paper = try .init(&k.app, 30, 40, t.xrgb, 0x0000ff00);
    defer green.deinit();

    // Without a click before, a menu that wants to be alone is closed at once.
    var m = try k.menu(k.win.xdg, 10, 5, 30, 40);
    try p.xdg_popup.grab(c, m.popup, h.seat, 0);
    try h.expect(&d, "close{d}", .{m.popup});
    try p.xdg_popup.destroy(c, m.popup);
    try p.xdg_surface.destroy(c, m.xdg);
    try p.wl_surface.destroy(c, m.surface);

    go(&d, 35, 20);
    click(&d);
    try h.forget(&d);
    m = try k.menu(k.win.xdg, 10, 5, 30, 40);
    try p.xdg_popup.grab(c, m.popup, h.seat, h.press);
    try k.showMenu(&d, m, &green);
    try h.expect(&d, "nokeys{d} keys{d}:0 mods0/0 menu{d}:10,15,30x40", .{ k.win.surface, m.surface, m.popup });
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(31, 60));
    go(&d, 40, 30);
    try h.expect(&d, "off{d} . on{d}:10,5 .", .{ k.win.surface, m.surface });
    const deeper = try k.menu(m.xdg, 20, 5, 30, 40);
    try p.xdg_popup.grab(c, deeper.popup, h.seat, h.press);
    try k.showMenu(&d, deeper, &green);
    try h.expect(&d, "nokeys{d} keys{d}:0 mods0/0 menu{d}:20,15,30x40", .{ m.surface, deeper.surface, deeper.popup });
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(79, 79));
    try d.checkRedraw();

    // The other window hears nothing of the mouse, and the click only closes the menus.
    try other.hands.forget(&d);
    go(&d, 170, 50);
    click(&d);
    try h.expect(&d, "off{d} . close{d} close{d} nokeys{d} keys{d}:0 mods0/0", .{ m.surface, deeper.popup, m.popup, deeper.surface, k.win.surface });
    // Drawing in a closed menu doesn't bring it back.
    try t.present(&k.app, m.surface, &green);
    try h.expect(&d, "", .{});
    try testing.expectEqual(@as(u32, background), d.at(31, 60));
    try testing.expectEqual(@as(u32, background), d.at(79, 79));
    try testing.expect(d.server.activeWindow().?.surface.client == k.app.client);
    try other.hands.expect(&d, "on{d}:30,50 .", .{other.win.surface});
    for ([_]Person.Menu{ deeper, m }) |menu| {
        try p.xdg_popup.destroy(c, menu.popup);
        try p.xdg_surface.destroy(c, menu.xdg);
        try p.wl_surface.destroy(c, menu.surface);
    }
    try k.app.sync(&d);

    // A menu that takes nothing (a hint) moves with its window, and when its app asks.
    m = try k.menu(k.win.xdg, 0, 0, 30, 40);
    try k.showMenu(&d, m, &green);
    try h.expect(&d, "menu{d}:0,10,30x40", .{m.popup});
    try p.xdg_popup.reposition(c, m.popup, try k.rulesFor(40, 0, 30, 40), 7);
    try h.expect(&d, "moved7 menu{d}:40,10,30x40", .{m.popup});
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(21, 55));
    try p.xdg_surface.ack_configure(c, m.xdg, k.app.serial.fetchRemove(m.xdg).?.value);
    try p.wl_surface.commit(c, m.surface);
    d.server.activeWindow().?.x = 0;
    try k.app.sync(&d);
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(41, 55));
    try testing.expectEqual(@as(u32, background), d.at(39, 55));
    try d.checkRedraw();
    // The window hides: its menu goes first.
    try p.wl_surface.attach(c, k.win.surface, 0, 0, 0);
    try p.wl_surface.commit(c, k.win.surface);
    try k.app.sync(&d);
    try testing.expect(std.mem.find(u8, h.buf[0..h.len], "close") != null);
    try testing.expectEqual(@as(u32, background), d.at(41, 55));
    try d.checkRedraw();
    try testing.expectEqualStrings("", t.reason_buf[0..t.reason_len]);
}

pub fn copy(k: *Person) !u32 {
    const c = &k.app.conn;
    const source = try p.wl_data_device_manager.create_data_source(c, k.hands.manager);
    try p.wl_data_source.offer(c, source, "text/plain");
    try p.wl_data_source.offer(c, source, "text/html");
    try p.wl_data_device.set_selection(c, k.hands.device, source, k.hands.press);
    return source;
}

/// Asks for what can be pasted. The other end of the pipe.
fn paste(k: *Person, offer: u32, kind: []const u8) !sys.fd_t {
    var ends: [2]sys.fd_t = undefined;
    _ = try sys.check(std.os.linux.pipe2(&ends, .{ .CLOEXEC = true, .NONBLOCK = true }));
    try p.wl_data_offer.receive(&k.app.conn, offer, kind, @fromBackingInt(ends[1]));
    return ends[0];
}

fn expectRead(fd: sys.fd_t, want: []const u8) !void {
    defer sys.close(fd);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings(want, buf[0..try sys.read(fd, &buf)]);
    // Nobody keeps the other end open.
    try testing.expectEqual(@as(usize, 0), try sys.read(fd, &buf));
}

test "copy in one app, paste in another, and only in the one in use" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    go(&d, 199, 99);
    var a: Person = undefined;
    try a.init(&d, 0, 0, 60, 40, 0);
    defer a.deinit();
    var b: Person = undefined;
    try b.init(&d, 100, 0, 60, 40, 0);
    var ended = false;
    defer if (!ended) b.deinit();
    try a.hands.forget(&d);
    // The app behind can't push its own.
    _ = try copy(&a);
    try a.hands.expect(&d, "cancelled", .{});
    const first = try copy(&b);
    try b.hands.expect(&d, "text/plain text/html paste", .{});
    // Copying again: the app hears that the old one is done.
    const second = try copy(&b);
    try b.hands.expect(&d, "cancelled text/plain text/html paste", .{});
    // The same thing twice, as Firefox does: it is still there.
    try p.wl_data_device.set_selection(&b.app.conn, b.hands.device, second, 0);
    try b.hands.expect(&d, "text/plain text/html paste", .{});
    try p.wl_data_source.destroy(&b.app.conn, first);
    const stale = b.hands.offer;

    go(&d, 10, 10);
    click(&d);
    try a.app.sync(&d);
    try testing.expect(std.mem.find(u8, a.hands.buf[0..a.hands.len], "text/plain text/html paste keys") != null);
    a.hands.len = 0;
    try b.hands.forget(&d);
    const good = try paste(&a, a.hands.offer, "text/plain");
    try a.hands.expect(&d, "", .{});
    try b.hands.expect(&d, "send-text/plain", .{});
    try expectRead(good, "hello");
    // A kind that isn't there, and an app that isn't in use.
    const unknown = try paste(&a, a.hands.offer, "image/png");
    const behind = try paste(&b, stale, "text/plain");
    try a.hands.expect(&d, "", .{});
    try b.hands.expect(&d, "", .{});
    try expectRead(unknown, "");
    try expectRead(behind, "");
    try p.wl_data_offer.destroy(&b.app.conn, stale);
    // Dragging to other apps isn't there yet: called off at once.
    const drag = try p.wl_data_device_manager.create_data_source(&a.app.conn, a.hands.manager);
    try p.wl_data_device.start_drag(&a.app.conn, a.hands.device, drag, a.win.surface, 0, a.hands.press);
    try a.hands.expect(&d, "cancelled", .{});
    // The app that copied ends, and its data with it. The offer stays harmless.
    const left_over = a.hands.offer;
    b.deinit();
    ended = true;
    try a.hands.expect(&d, "paste-nothing", .{});
    const nobody = try paste(&a, left_over, "text/plain");
    try a.hands.expect(&d, "", .{});
    try expectRead(nobody, "");
    try testing.expectEqualStrings("closed", t.reason_buf[0..t.reason_len]);
}

test "an app's cursor: a shape, a picture of its own, or none, and only while the mouse is on it" {
    var d: Desk = try .init(testing.allocator, 200, 100, 240);
    defer d.deinit();
    const v = &d.server;
    go(&d, 199, 99);
    var k: Person = undefined;
    try k.init(&d, 0, 0, 40, 40, 0);
    defer k.deinit();
    const c = &k.app.conn;
    const h = &k.hands;
    const S = p.wp_cursor_shape_device_v1;
    // Not on it.
    try S.set_shape(c, h.shapes, 0, 4);
    try k.app.sync(&d);
    try testing.expect(v.focus.cursor.kind == .arrow);
    go(&d, 20, 20);
    try h.expect(&d, "on{d}:10,10 .", .{k.win.surface});
    try S.set_shape(c, h.shapes, h.enter - 1, 4);
    try k.app.sync(&d);
    try testing.expect(v.focus.cursor.kind == .arrow);
    var version = v.focus.cursor_version;
    try S.set_shape(c, h.shapes, h.enter, 4);
    try k.app.sync(&d);
    try testing.expect(v.focus.cursor.kind == .hand and v.focus.cursor_version == version + 1);
    try testing.expectEqual(@as(u32, 48), (try v.cursorImage()).?.width);

    // Its own, drawn for scale 2, and drawn again.
    const s = try p.wl_compositor.create_surface(c, k.app.compositor);
    var paper: Paper = try .init(&k.app, 16, 8, t.argb, 0xffff0000);
    defer paper.deinit();
    try p.wl_surface.set_buffer_scale(c, s, 2);
    try t.present(&k.app, s, &paper);
    try p.wl_pointer.set_cursor(c, h.pointer, h.enter, s, 3, 2);
    _ = try p.wl_surface.frame(c, s);
    try p.wl_surface.commit(c, s);
    const frames = k.app.frames;
    try k.app.sync(&d);
    try testing.expectEqual(frames + 1, k.app.frames);
    const image = (try v.cursorImage()).?;
    try testing.expectEqual([2]u32{ 16, 8 }, .{ image.width, image.height });
    try testing.expectEqual([2]i32{ 6, 4 }, image.tip);
    try testing.expectEqual(@as(u32, 0xffff0000), image.pixels[5]);
    version = v.focus.cursor_version;
    paper.fill(.of(0, 0, 16, 8), 0xff0000ff);
    try t.present(&k.app, s, &paper);
    try k.app.sync(&d);
    try testing.expect(v.focus.cursor_version > version);
    try testing.expectEqual(@as(u32, 0xff0000ff), (try v.cursorImage()).?.pixels[5]);

    try p.wl_pointer.set_cursor(c, h.pointer, h.enter, 0, 0, 0);
    try k.app.sync(&d);
    try testing.expect(try v.cursorImage() == null);
    // Beside the window the arrow is back.
    go(&d, 150, 20);
    try k.app.sync(&d);
    try testing.expect(v.focus.cursor.kind == .arrow);
    // An app that ends while its cursor is shown.
    go(&d, 20, 20);
    try k.app.sync(&d);
    try p.wl_pointer.set_cursor(c, h.pointer, h.enter, s, 0, 0);
    try k.app.sync(&d);
    try testing.expect(v.focus.cursor == .surface);
    try p.wl_surface.destroy(c, s);
    try k.app.sync(&d);
    try testing.expect(v.focus.cursor.kind == .arrow);
}

test "a window is dragged by its title" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    var k: Person = undefined;
    try k.init(&d, 20, 10, 60, 40, 0x00ff0000);
    defer k.deinit();
    const s = k.win.surface;
    const h = &k.hands;
    // Without a button down there is nothing to hold it with.
    go(&d, 30, 15);
    try p.xdg_toplevel.move(&k.app.conn, k.win.toplevel, h.seat, 0);
    try h.expect(&d, "on{d}:10,5 .", .{s});
    d.server.focus.button(&d.server, 0, left, true);
    try h.expect(&d, "press110 .", .{});
    try p.xdg_toplevel.move(&k.app.conn, k.win.toplevel, h.seat, h.press);
    try h.expect(&d, "off{d} .", .{s});
    go(&d, 90, 65);
    d.turn();
    try testing.expectEqual([2]i32{ 80, 60 }, .{ d.server.activeWindow().?.x, d.server.activeWindow().?.y });
    try testing.expectEqual(@as(u32, 0xffff0000), d.at(81, 61));
    try testing.expectEqual(@as(u32, background), d.at(21, 11));
    try testing.expect(d.server.screen.pace.resting());
    try d.checkRedraw();
    d.server.focus.button(&d.server, 0, left, false);
    try h.expect(&d, "on{d}:10,5 .", .{s});
    go(&d, 91, 65);
    try h.expect(&d, "to:11,5 .", .{});
    try testing.expectEqual(@as(i32, 80), d.server.activeWindow().?.x);
}

test "an app brings another one's window to the front with a ticket, once" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    var a: Person = undefined;
    try a.init(&d, 0, 0, 60, 40, 0);
    defer a.deinit();
    var b: Person = undefined;
    try b.init(&d, 0, 0, 60, 40, 0);
    defer b.deinit();
    const V = p.xdg_activation_v1;
    // The app behind gets a ticket too, but it is worth nothing.
    for ([_]struct { *Person, bool }{ .{ &a, false }, .{ &b, true } }) |case| {
        const asker, const good = case;
        const ask = try V.get_activation_token(&asker.app.conn, asker.hands.activation);
        try p.xdg_activation_token_v1.commit(&asker.app.conn, ask);
        try asker.app.sync(&d);
        try testing.expect(asker.hands.token.len > 20);
        try V.activate(&a.app.conn, a.hands.activation, asker.hands.token, a.win.surface);
        try a.app.sync(&d);
        try testing.expectEqual(good, d.server.activeWindow().?.surface.client == a.app.client);
    }
    try V.activate(&b.app.conn, b.hands.activation, b.hands.token, b.win.surface);
    try b.app.sync(&d);
    try testing.expect(d.server.activeWindow().?.surface.client == a.app.client);
}

test "broken rules of menus, cursors and copying are told" {
    const Case = struct { []const u8, *const fn (*Person) anyerror!void };
    const cases = [_]Case{
        .{ "no size or no rectangle", struct {
            fn f(k: *Person) !void {
                const c = &k.app.conn;
                const s = try p.wl_compositor.create_surface(c, k.app.compositor);
                const xdg = try p.xdg_wm_base.get_xdg_surface(c, k.app.shell, s);
                _ = try p.xdg_surface.get_popup(c, xdg, k.win.xdg, try p.xdg_wm_base.create_positioner(c, k.app.shell));
            }
        }.f },
        .{ "a menu without a window", struct {
            fn f(k: *Person) !void {
                _ = try k.menu(0, 0, 0, 10, 10);
            }
        }.f },
        .{ "a size of 0x5", struct {
            fn f(k: *Person) !void {
                _ = try k.menu(k.win.xdg, 0, 0, 0, 5);
            }
        }.f },
        .{ "too many menus", struct {
            fn f(k: *Person) !void {
                var parent = k.win.xdg;
                for (0..20) |_| parent = (try k.menu(parent, 0, 0, 10, 10)).xdg;
            }
        }.f },
        .{ "already is something else", struct {
            fn f(k: *Person) !void {
                try p.wl_pointer.set_cursor(&k.app.conn, k.hands.pointer, 0, k.win.surface, 0, 0);
            }
        }.f },
        .{ "shape 99", struct {
            fn f(k: *Person) !void {
                try p.wp_cursor_shape_device_v1.set_shape(&k.app.conn, k.hands.shapes, 0, 99);
            }
        }.f },
        .{ "no touch screen", struct {
            fn f(k: *Person) !void {
                _ = try p.wl_seat.get_touch(&k.app.conn, k.hands.seat);
            }
        }.f },
    };
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    for (cases) |case| {
        var k: Person = undefined;
        try k.init(&d, 0, 0, 60, 40, 0);
        defer k.deinit();
        t.reason_len = 0;
        try case[1](&k);
        try k.app.sync(&d);
        testing.expect(std.mem.find(u8, t.reason_buf[0..t.reason_len], case[0]) != null) catch |err| {
            std.debug.print("wanted \"{s}\", got \"{s}\"\n", .{ case[0], t.reason_buf[0..t.reason_len] });
            return err;
        };
        try testing.expectEqual(@as(usize, 0), d.server.clients.items.len);
    }
}

const Holds = more.zwp_pointer_constraints_v1;
const Locked = more.zwp_locked_pointer_v1;
const Confined = more.zwp_confined_pointer_v1;
const once = Holds.Lifetime.oneshot;
const always = Holds.Lifetime.persistent;

/// How far the hand moved, as `real.zig` tells it.
fn move(d: *Desk, x: f64, y: f64) void {
    d.server.movePointer(1500, .{ x, y });
}

test "a game holds the mouse still and hears how far the hand moves" {
    var d: Desk = try .init(testing.allocator, 400, 200, 240);
    defer d.deinit();
    // 200 by 100 units; the window is at 20, 10.
    d.server.setPointer(0, .{ 380, 180 });
    var k: Person = undefined;
    try k.init(&d, 20, 10, 60, 40, 0);
    defer k.deinit();
    const c = &k.app.conn;
    const h = &k.hands;
    const s = k.win.surface;
    const holds = try k.app.bind(Holds, 1);
    _ = try more.zwp_relative_pointer_manager_v1.get_relative_pointer(c, try k.app.bind(more.zwp_relative_pointer_manager_v1, 1), h.pointer);
    // Asked for while the mouse is elsewhere: nothing yet, and the mouse is free.
    const lock = try Holds.lock_pointer(c, holds, s, h.pointer, 0, always);
    try h.expect(&d, "", .{});
    move(&d, -140, -70);
    try testing.expectEqual([2]f64{ 100, 40 }, d.server.pointer);
    try h.expect(&d, "on{d}:30,10 . locked", .{s});
    move(&d, 5, -3.5);
    move(&d, 1000, 0);
    try testing.expectEqual([2]f64{ 100, 40 }, d.server.pointer);
    // Nor does a tablet, or the pointer of a virtual machine.
    d.server.placePointer(1500, .{ 0.9, 0.9 });
    try testing.expectEqual([2]f64{ 100, 40 }, d.server.pointer);
    // Buttons and the wheel work as ever.
    d.server.focus.button(&d.server, 0, left, true);
    d.server.focus.button(&d.server, 0, left, false);
    try h.expect(&d, "by:5,-3.5 . by:1000,0 . press110 . release110 .", .{});

    // Another window comes to the front: the mouse is free. The first one gets it back by a click.
    var b: Person = undefined;
    try b.init(&d, 100, 10, 60, 40, 0);
    defer b.deinit();
    try h.expect(&d, "nokeys{d} unlocked", .{s});
    move(&d, 1, 0);
    try testing.expectEqual([2]f64{ 102, 40 }, d.server.pointer);
    try h.expect(&d, "by:1,0 to:31,10 .", .{});
    click(&d);
    try h.expect(&d, "press110 . release110 . paste-nothing keys{d}:0 mods0/0 locked", .{s});

    // Given up: the cursor goes where the game showed its own.
    try Locked.set_cursor_position_hint(c, lock, .fromFloat(7), .fromFloat(8));
    try p.wl_surface.commit(c, s);
    try Locked.destroy(c, lock);
    try h.expect(&d, "to:7,8 .", .{});
    try testing.expectEqual([2]f64{ 54, 36 }, d.server.pointer);
    move(&d, 1, 1);
    try testing.expectEqual([2]f64{ 56, 38 }, d.server.pointer);
    try h.expect(&d, "by:1,1 to:8,9 .", .{});

    // A place outside of the window is no place to go.
    const second = try Holds.lock_pointer(c, holds, s, h.pointer, 0, always);
    try Locked.set_cursor_position_hint(c, second, .fromFloat(-7), .fromFloat(8));
    try p.wl_surface.commit(c, s);
    try h.expect(&d, "locked", .{});
    try Locked.destroy(c, second);
    try h.expect(&d, "", .{});
    try testing.expectEqual([2]f64{ 56, 38 }, d.server.pointer);
    try testing.expectEqualStrings("", t.reason_buf[0..t.reason_len]);
}

test "a mouse kept inside a part of the window, and one that is held only once" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    go(&d, 25, 15);
    var k: Person = undefined;
    try k.init(&d, 20, 10, 60, 40, 0);
    defer k.deinit();
    const c = &k.app.conn;
    const h = &k.hands;
    const s = k.win.surface;
    const holds = try k.app.bind(Holds, 1);
    const region = try p.wl_compositor.create_region(c, k.app.compositor);
    try p.wl_region.add(c, region, 10, 10, 20, 10);
    const inside = try Holds.confine_pointer(c, holds, s, h.pointer, region, once);
    // The mouse isn't in that part, and it isn't pulled in.
    try h.expect(&d, "", .{});
    move(&d, 10, 7);
    try testing.expectEqual([2]f64{ 35, 22 }, d.server.pointer);
    try h.expect(&d, "to:15,12 . confined", .{});
    move(&d, 100, 0);
    const x = d.server.pointer[0];
    try testing.expect(x < 50 and x > 49.9);
    move(&d, -100, -100);
    try testing.expectEqual([2]f64{ 30, 20 }, d.server.pointer);
    // A new part counts from the next commit on. The mouse is outside of it: over, for good.
    try h.forget(&d);
    const other = try p.wl_compositor.create_region(c, k.app.compositor);
    try p.wl_region.add(c, other, 0, 0, 5, 5);
    try Confined.set_region(c, inside, other);
    try h.expect(&d, "", .{});
    try p.wl_surface.commit(c, s);
    try h.expect(&d, "unconfined", .{});
    move(&d, -8, -8);
    try h.expect(&d, "to:2,2 .", .{});
    try Confined.set_region(c, inside, 0);
    try p.wl_surface.commit(c, s);
    try h.expect(&d, "", .{});
    try Confined.destroy(c, inside);

    // The whole window, but for where it lets the mouse through.
    try p.wl_surface.set_input_region(c, s, region);
    try p.wl_surface.commit(c, s);
    go(&d, 35, 25);
    const whole = try Holds.confine_pointer(c, holds, s, h.pointer, 0, always);
    try h.forget(&d);
    move(&d, 0, 100);
    try testing.expect(d.server.pointer[1] < 30 and d.server.pointer[1] > 29.9);
    // Two parts: it goes to the nearer one.
    const two = try p.wl_compositor.create_region(c, k.app.compositor);
    try p.wl_region.add(c, two, 12, 10, 4, 10);
    try p.wl_region.add(c, two, 24, 10, 4, 10);
    try p.wl_region.add(c, two, 40, 0, 10, 40);
    try Confined.set_region(c, whole, two);
    try p.wl_surface.commit(c, s);
    go(&d, 33, 25);
    try k.app.sync(&d);
    // From 13: 17 is nearer to 16 than to 24.
    move(&d, 4, 0);
    try testing.expect(d.server.pointer[0] < 36 and d.server.pointer[0] > 35.9);
    move(&d, 7, 0);
    try testing.expectEqual(@as(f64, 44), d.server.pointer[0]);
    // Another text screen comes up, and we are back.
    d.server.focus.letGo(&d.server, 0);
    // The window ends while it holds the mouse; its hold is an empty shell.
    try p.xdg_toplevel.destroy(c, k.win.toplevel);
    try p.xdg_surface.destroy(c, k.win.xdg);
    try p.wl_surface.destroy(c, s);
    try k.app.sync(&d);
    try testing.expect(d.server.focus.holding == null);
    try Confined.set_region(c, whole, region);
    try Confined.destroy(c, whole);
    move(&d, 0, 5);
    try testing.expectEqual(@as(f64, 30), d.server.pointer[1]);
    try k.app.sync(&d);
    try testing.expectEqualStrings("", t.reason_buf[0..t.reason_len]);
}

test "an app that ends lets go of the mouse, and one surface has one hold" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    go(&d, 30, 30);
    var k: Person = undefined;
    try k.init(&d, 20, 10, 60, 40, 0);
    const holds = try k.app.bind(Holds, 1);
    _ = try Holds.lock_pointer(&k.app.conn, holds, k.win.surface, k.hands.pointer, 0, always);
    try k.hands.expect(&d, "locked", .{});
    move(&d, 9, 9);
    try testing.expectEqual([2]f64{ 30, 30 }, d.server.pointer);
    _ = try Holds.confine_pointer(&k.app.conn, holds, k.win.surface, k.hands.pointer, 0, always);
    try k.app.sync(&d);
    try testing.expect(std.mem.find(u8, t.reason_buf[0..t.reason_len], "holds the mouse already") != null);
    k.deinit();
    d.turn();
    try testing.expect(d.server.focus.holding == null and d.server.clients.items.len == 0);
    move(&d, 9, 9);
    try testing.expectEqual([2]f64{ 39, 39 }, d.server.pointer);
}

test "apps learn when exactly a picture was seen, or that it never was" {
    const P = more.wp_presentation;
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const c = &a.conn;
    const w: Win = try .init(&a, &d);
    const times = try a.bind(P, 2);
    var paper: Paper = try .init(&a, 40, 30, t.xrgb, 0);
    defer paper.deinit();
    const s = w.surface;
    try d.server.windows.ensureUnusedCapacity(testing.allocator, 1);
    // Two commits before one picture: the first was never seen.
    const first = try P.feedback(c, times, s);
    try t.present(&a, s, &paper);
    const second = try P.feedback(c, times, s);
    const third = try P.feedback(c, times, s);
    try t.present(&a, s, &paper);
    // One that never gets a commit is told so at the end.
    const fourth = try P.feedback(c, times, s);
    try c.flush();
    d.now = 5 * std.time.ns_per_s;
    d.turn();
    try p.wl_surface.destroy(c, try p.wl_compositor.create_surface(c, a.compositor));
    try c.flush();
    d.turn();
    var clock: ?u32 = null;
    var seen: usize = 0;
    var never: usize = 0;
    while (try c.next()) |m| {
        if (try m.as(P)) |e| clock = e.clock_id.clk_id;
        if (try m.as(more.wp_presentation_feedback)) |e| switch (e) {
            .presented => |x| {
                try testing.expect(m.id == second or m.id == third);
                try testing.expectEqual(@as(u32, 5), x.tv_sec_lo);
                try testing.expectEqual(@as(u32, 7_000_000), x.tv_nsec);
                try testing.expectEqual(@as(u32, 6_944_444), x.refresh);
                try testing.expect(x.seq_lo > 0);
                seen += 1;
            },
            .discarded => {
                try testing.expectEqual(first, m.id);
                never += 1;
            },
            .sync_output => {},
        };
    }
    try testing.expectEqual(@as(?u32, 1), clock);
    try testing.expectEqual(@as(usize, 2), seen);
    try testing.expectEqual(@as(usize, 1), never);
    try testing.expect(c.interfaceOf(fourth) != null);
    // It goes with its surface.
    try p.xdg_toplevel.destroy(c, w.toplevel);
    try p.xdg_surface.destroy(c, w.xdg);
    try p.wl_surface.destroy(c, s);
    try c.flush();
    d.turn();
    while (try c.next()) |m| if (try m.as(more.wp_presentation_feedback)) |e| {
        try testing.expect(m.id == fourth and e == .discarded);
        never += 1;
    };
    try testing.expectEqual(@as(usize, 2), never);
}

test "marked text goes to the other app beside what was copied" {
    const M = more.zwp_primary_selection_device_manager_v1;
    const Device = more.zwp_primary_selection_device_v1;
    const Source = more.zwp_primary_selection_source_v1;
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    go(&d, 190, 90);
    var a: Person = undefined;
    try a.init(&d, 0, 0, 60, 40, 0);
    defer a.deinit();
    const ca = &a.app.conn;
    const ma = try a.app.bind(M, 1);
    const da = try M.get_device(ca, ma, a.hands.seat);
    try a.hands.expect(&d, "marked-nothing", .{});
    // Both at once: a copy and a mark are two things.
    const copied = try p.wl_data_device_manager.create_data_source(ca, a.hands.manager);
    try p.wl_data_source.offer(ca, copied, "text/copy");
    try p.wl_data_device.set_selection(ca, a.hands.device, copied, 0);
    const mark = try M.create_source(ca, ma);
    try Source.offer(ca, mark, "text/plain");
    try Source.offer(ca, mark, "UTF8_STRING");
    try Device.set_selection(ca, da, mark, 0);
    try a.hands.expect(&d, "text/copy paste text/plain UTF8_STRING marked", .{});

    var b: Person = undefined;
    try b.init(&d, 100, 10, 60, 40, 0);
    defer b.deinit();
    const cb = &b.app.conn;
    const mb = try b.app.bind(M, 1);
    const db = try M.get_device(cb, mb, b.hands.seat);
    try b.hands.expect(&d, "text/plain UTF8_STRING marked", .{});
    var pipe: [2]i32 = undefined;
    var pipe_two: [2]i32 = undefined;
    _ = try sys.check(std.os.linux.pipe2(&pipe, .{ .CLOEXEC = true }));
    defer sys.close(pipe[0]);
    try more.zwp_primary_selection_offer_v1.receive(cb, b.hands.marked, "text/plain", @fromBackingInt(pipe[1]));
    try b.app.sync(&d);
    try a.hands.expect(&d, "nokeys{d} send-text/plain", .{a.win.surface});
    var buf: [16]u8 = undefined;
    try testing.expectEqualStrings("marks", buf[0..try sys.read(pipe[0], &buf)]);
    // An app without the keys can't take the mark over.
    const late = try M.create_source(ca, ma);
    try Device.set_selection(ca, da, late, 0);
    try a.hands.expect(&d, "unmarked", .{});
    // The other one marks something. The copy stays.
    const next = try M.create_source(cb, mb);
    try Source.offer(cb, next, "text/plain");
    try Device.set_selection(cb, db, next, 0);
    try b.hands.expect(&d, "text/plain marked", .{});
    try a.hands.expect(&d, "unmarked", .{});
    try testing.expect(d.server.clipboard.source != null);
    // The first one is used again: it learns what is marked now.
    go(&d, 10, 10);
    click(&d);
    try a.app.sync(&d);
    try testing.expect(std.mem.find(u8, a.hands.buf[0..a.hands.len], "text/copy paste text/plain marked keys") != null);
    // An app without the keys can't read it either.
    _ = try sys.check(std.os.linux.pipe2(&pipe_two, .{ .CLOEXEC = true }));
    defer sys.close(pipe_two[0]);
    try b.hands.forget(&d);
    try more.zwp_primary_selection_offer_v1.receive(cb, b.hands.marked, "text/plain", @fromBackingInt(pipe_two[1]));
    try b.hands.expect(&d, "", .{});
    try testing.expectEqual(@as(usize, 0), try sys.read(pipe_two[0], &buf));
    try Source.destroy(cb, next);
    try b.hands.forget(&d);
    a.hands.len = 0;
    try a.hands.expect(&d, "marked-nothing", .{});
    try Device.destroy(cb, db);
    try testing.expectEqualStrings("", t.reason_buf[0..t.reason_len]);
}
