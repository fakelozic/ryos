//! What the panel hears of the clipboard and may do with it, and that nobody else can. `input_tests.zig`
//! has copying and pasting between apps.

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
const Source = @import("share.zig").Source;
const Person = @import("input_tests.zig").Person;
const Hands = @import("input_tests.zig").Hands;
const copy = @import("input_tests.zig").copy;
const go = @import("input_tests.zig").go;
const click = @import("input_tests.zig").click;
const Plate = @import("layer_tests.zig").Plate;
const wt = @import("window_tests.zig");
const windowOf = wt.windowOf;

const M = more.ext_data_control_manager_v1;
const D = more.ext_data_control_device_v1;
const S = more.ext_data_control_source_v1;
const O = more.ext_data_control_offer_v1;
const Line = more.ryo_desk_v1;

/// The panel's clipboard, and what it heard, as text.
pub const Keeper = struct {
    app: App,
    line: u32,
    seat: u32,
    manager: u32,
    device: u32,
    offer: u32 = 0,
    buf: [1024]u8 = undefined,
    len: usize = 0,

    /// In place.
    fn init(k: *Keeper, d: *Desk) !void {
        k.* = .{ .app = try .init(d), .line = undefined, .seat = undefined, .manager = undefined, .device = undefined };
        k.app.client.is_panel = true;
        k.app.keeper = k;
        k.line = try k.app.bind(Line, 2);
        k.seat = try k.app.bind(p.wl_seat, 9);
        k.manager = try k.app.bind(M, 1);
        k.device = try M.get_data_device(&k.app.conn, k.manager, k.seat);
        try k.app.sync(d);
    }
    fn deinit(k: *Keeper) void {
        k.app.deinit();
    }

    fn say(k: *Keeper, comptime fmt: []const u8, args: anytype) void {
        k.len += (std.fmt.bufPrint(k.buf[k.len..], fmt ++ " ", args) catch unreachable).len;
    }
    pub fn hear(k: *Keeper, m: wl.Message) !void {
        if (try m.as(D)) |e| switch (e) {
            .data_offer => |x| k.offer = x.id,
            .selection => |x| {
                try testing.expect(x.id == 0 or x.id == k.offer);
                k.offer = x.id;
                k.say("{s}", .{if (x.id == 0) "nothing" else "there"});
            },
            .primary_selection => k.say("marked!", .{}),
            .finished => k.say("finished", .{}),
        };
        if (try m.as(O)) |e| k.say("{s}", .{e.offer.mime_type});
        if (try m.as(S)) |e| switch (e) {
            .send => |x| {
                k.say("send-{s}", .{x.mime_type});
                try sys.writeAll(@backingInt(x.fd), "kept");
                sys.close(@backingInt(x.fd));
            },
            .cancelled => k.say("cancelled", .{}),
        };
        if (try m.as(Line)) |e| if (e == .emptied) k.say("emptied", .{});
    }
    fn expect(k: *Keeper, d: *Desk, want: []const u8) !void {
        try k.app.sync(d);
        const heard = std.mem.trimEnd(u8, k.buf[0..k.len], " ");
        k.len = 0;
        try testing.expectEqualStrings(want, heard);
        try testing.expect(!k.app.broken);
    }
    fn put(k: *Keeper, kinds: []const []const u8) !u32 {
        const s = try M.create_data_source(&k.app.conn, k.manager);
        for (kinds) |kind| try S.offer(&k.app.conn, s, kind);
        try D.set_selection(&k.app.conn, k.device, s);
        return s;
    }
};

fn pipe() ![2]sys.fd_t {
    var ends: [2]sys.fd_t = undefined;
    _ = try sys.check(std.os.linux.pipe2(&ends, .{ .CLOEXEC = true, .NONBLOCK = true }));
    return ends;
}
fn expectRead(fd: sys.fd_t, want: []const u8) !void {
    defer sys.close(fd);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings(want, buf[0..try sys.read(fd, &buf)]);
    try testing.expectEqual(@as(usize, 0), try sys.read(fd, &buf));
}

test "only the panel is offered the line to the clipboard" {
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    const client = @import("client.zig");
    // An app is never told of it, by the list of what there is.
    {
        var a: App = try .init(&d);
        defer a.deinit();
        for (client.globals) |g| {
            const secret = std.mem.find(u8, g[0].name, "data_control") != null or g[0] == &Line.interface;
            if (secret) try testing.expect(!client.offeredTo(a.client, g[0]));
        }
        // And knowing its number doesn't help: that ends the app.
        _ = try a.bind(M, 1);
        try a.sync(&d);
        try testing.expect(std.mem.find(u8, t.reason_buf[0..t.reason_len], "no global") != null);
        try testing.expectEqual(@as(usize, 0), d.server.clients.items.len);
    }
    // What an app hears of the registry, word for word.
    {
        var a: App = try .init(&d);
        defer a.deinit();
        var seen: usize = 0;
        try a.conn.flush();
        d.turn();
        while (try a.conn.next()) |m| if (try m.as(p.wl_registry)) |e| {
            if (e != .global) continue;
            seen += 1;
            try testing.expect(std.mem.find(u8, e.global.interface, "data_control") == null);
            try testing.expect(std.mem.find(u8, e.global.interface, "ryo_desk") == null);
        };
        try testing.expect(seen > 10);
    }
}

test "the panel hears of every copy, may read it at any time, and never hears of marked text" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    go(&d, 199, 99);
    var a: Person = undefined;
    try a.init(&d, 0, 0, 60, 40, 0);
    var ended = false;
    defer if (!ended) a.deinit();
    var k: Keeper = undefined;
    try k.init(&d);
    defer k.deinit();
    try k.expect(&d, "nothing");
    _ = try copy(&a);
    try a.hands.forget(&d);
    try k.expect(&d, "text/plain text/html there");
    // Without having the keyboard.
    try testing.expect(d.server.focus.keyClient() == a.app.client);
    const ends = try pipe();
    try O.receive(&k.app.conn, k.offer, "text/html", @fromBackingInt(ends[1]));
    try k.expect(&d, "");
    try a.hands.expect(&d, "send-text/html", .{});
    try expectRead(ends[0], "hello");
    const not = try pipe();
    try O.receive(&k.app.conn, k.offer, "image/png", @fromBackingInt(not[1]));
    try k.expect(&d, "");
    try expectRead(not[0], "");
    // The mark.
    const marks = try a.app.bind(more.zwp_primary_selection_device_manager_v1, 1);
    const marked = try more.zwp_primary_selection_device_manager_v1.create_source(&a.app.conn, marks);
    try more.zwp_primary_selection_source_v1.offer(&a.app.conn, marked, "secret");
    try more.zwp_primary_selection_device_v1.set_selection(&a.app.conn, try more.zwp_primary_selection_device_manager_v1.get_device(&a.app.conn, marks, a.hands.seat), marked, 0);
    try a.hands.forget(&d);
    try testing.expect(d.server.marked.source != null);
    try k.expect(&d, "");
    // It can't change it either.
    const mine = try M.create_data_source(&k.app.conn, k.manager);
    try D.set_primary_selection(&k.app.conn, k.device, mine);
    try D.set_primary_selection(&k.app.conn, k.device, 0);
    try k.expect(&d, "");
    try testing.expectEqualStrings("secret", d.server.marked.source.?.kinds.items[0]);
    // An app that empties it says so; one that ends doesn't.
    try p.wl_data_device.set_selection(&a.app.conn, a.hands.device, 0, 0);
    try a.hands.forget(&d);
    try k.expect(&d, "emptied nothing");
    // Of an empty one nothing more is said.
    try p.wl_data_device.set_selection(&a.app.conn, a.hands.device, 0, 0);
    try a.hands.forget(&d);
    try k.expect(&d, "nothing");
    _ = try copy(&a);
    try a.hands.forget(&d);
    try k.expect(&d, "text/plain text/html there");
    a.deinit();
    ended = true;
    d.turn();
    try k.expect(&d, "nothing");
    // An offer that is left over is harmless.
    const late = try pipe();
    try O.receive(&k.app.conn, k.offer, "text/plain", @fromBackingInt(late[1]));
    try k.app.sync(&d);
    try testing.expect(d.server.clients.items.len == 0 or late[0] >= 0);
    sys.close(late[0]);
}

test "what the panel kept is pasted as any other, until something else is copied or the panel ends" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    go(&d, 199, 99);
    var a: Person = undefined;
    try a.init(&d, 0, 0, 60, 40, 0);
    defer a.deinit();
    var k: Keeper = undefined;
    try k.init(&d);
    var ended = false;
    defer if (!ended) k.deinit();
    k.len = 0;
    const s = try copy(&a);
    try a.hands.forget(&d);
    try k.expect(&d, "text/plain text/html there");
    // It has no window and no keys, and still puts it there.
    const kept = try k.put(&.{ "text/plain", "own" });
    try k.expect(&d, "text/plain own there");
    try a.hands.expect(&d, "cancelled text/plain own paste", .{});
    const ends = try pipe();
    try p.wl_data_offer.receive(&a.app.conn, a.hands.offer, "text/plain", @fromBackingInt(ends[1]));
    try a.hands.expect(&d, "", .{});
    try k.expect(&d, "send-text/plain");
    try expectRead(ends[0], "kept");
    // The app lets go of its own old one: that changes nothing.
    try p.wl_data_source.destroy(&a.app.conn, s);
    try a.hands.expect(&d, "", .{});
    try k.expect(&d, "");
    _ = try copy(&a);
    try a.hands.expect(&d, "text/plain text/html paste", .{});
    try k.expect(&d, "cancelled text/plain text/html there");
    try S.destroy(&k.app.conn, kept);
    try k.expect(&d, "");
    _ = try k.put(&.{"last"});
    try k.expect(&d, "last there");
    // The panel ends, and what it had with it.
    k.deinit();
    ended = true;
    a.hands.len = 0;
    try a.hands.expect(&d, "cancelled last paste paste-nothing", .{});
    try testing.expect(d.server.clipboard.source == null);
    try testing.expectEqual(@as(usize, 1), d.server.clients.items.len);
}

test "what the panel puts back never takes the place of a newer copy" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    go(&d, 199, 99);
    var a: Person = undefined;
    try a.init(&d, 0, 0, 60, 40, 0);
    defer a.deinit();
    var k: Keeper = undefined;
    try k.init(&d);
    defer k.deinit();
    k.len = 0;
    const s = try copy(&a);
    try a.hands.forget(&d);
    try k.expect(&d, "text/plain text/html there");
    // As Chromium does it: the old one goes, and the new one comes, before anybody could answer.
    try p.wl_data_source.destroy(&a.app.conn, s);
    try a.hands.forget(&d);
    _ = try copy(&a);
    try a.hands.forget(&d);
    try Line.filling(&k.app.conn, k.line);
    _ = try k.put(&.{"old"});
    try k.expect(&d, "nothing text/plain text/html there cancelled");
    try a.hands.expect(&d, "", .{});
    try testing.expect(d.server.clipboard.source.?.from == .app);
    // That was said of one only: what a person picks counts.
    _ = try k.put(&.{"picked"});
    try k.expect(&d, "picked there");
    try a.hands.expect(&d, "cancelled picked paste", .{});
    // Its own may be replaced, and an empty one filled.
    try Line.filling(&k.app.conn, k.line);
    _ = try k.put(&.{"next"});
    try k.expect(&d, "cancelled next there");
    try D.set_selection(&k.app.conn, k.device, 0);
    try Line.filling(&k.app.conn, k.line);
    _ = try k.put(&.{"last"});
    try k.app.sync(&d);
    try testing.expectEqualStrings("last", d.server.clipboard.source.?.kinds.items[0]);
}

test "a source of the panel is used once, and doesn't change afterwards" {
    for (0..2) |which| {
        var d: Desk = try .init(testing.allocator, 100, 80, 120);
        defer d.deinit();
        var k: Keeper = undefined;
        try k.init(&d);
        defer k.deinit();
        const s = try k.put(&.{"a"});
        if (which == 0) try S.offer(&k.app.conn, s, "b") else try D.set_selection(&k.app.conn, k.device, s);
        try k.app.sync(&d);
        try testing.expect(std.mem.find(u8, t.reason_buf[0..t.reason_len], if (which == 0) "already" else "before") != null);
        try testing.expectEqual(@as(usize, 0), d.server.clients.items.len);
    }
}

test "somebody who doesn't speak Wayland copies, is asked, and is told that it is over" {
    var d: Desk = try .init(testing.allocator, 200, 100, 120);
    defer d.deinit();
    const v = &d.server;
    go(&d, 199, 99);
    var a: Person = undefined;
    try a.init(&d, 0, 0, 60, 40, 0);
    defer a.deinit();
    try a.hands.forget(&d);
    const Foreign = struct {
        asked: usize = 0,
        over: usize = 0,
        fn ask(data: *anyopaque, kind: []const u8, fd: sys.fd_t) void {
            const f: *@This() = @ptrCast(@alignCast(data));
            f.asked += 1;
            sys.writeAll(fd, kind) catch {};
            sys.close(fd);
        }
        fn cancel(data: *anyopaque) void {
            const f: *@This() = @ptrCast(@alignCast(data));
            f.over += 1;
        }
    };
    var f: Foreign = .{};
    const s = try Source.create(testing.allocator, .{ .other = .{ .data = &f, .ask = Foreign.ask, .cancel = Foreign.cancel } }, .copied);
    try s.add("text/plain");
    v.clipboard.set(v, s);
    try a.hands.expect(&d, "text/plain paste", .{});
    const ends = try pipe();
    try p.wl_data_offer.receive(&a.app.conn, a.hands.offer, "text/plain", @fromBackingInt(ends[1]));
    try a.hands.expect(&d, "", .{});
    try expectRead(ends[0], "text/plain");
    _ = try copy(&a);
    try a.hands.forget(&d);
    try testing.expectEqual(Foreign{ .asked = 1, .over = 1 }, f);
    v.clipboard.gone(v, s);
    s.unref();
}

/// The app hears that it has the keyboard, answers, and the moment it needs is over.
fn rested(d: *Desk, a: *Person) !void {
    for (0..2) |_| try a.app.sync(d);
    d.server.time += 25;
    d.turn();
}

test "the app in use gets the keys for pasting, once, after what was picked" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    const v = &d.server;
    go(&d, 399, 299);
    var a: Person = undefined;
    try a.init(&d, 0, 0, 60, 40, 0);
    defer a.deinit();
    var b: Person = undefined;
    try b.init(&d, 100, 0, 60, 40, 0);
    defer b.deinit();
    var k: Keeper = undefined;
    try k.init(&d);
    defer k.deinit();
    const shell = try k.app.bind(p.zwlr_layer_shell_v1, 3);
    const nb = windowOf(&b).number;
    const Pick = struct {
        /// The pop-up opens, something is picked in it, and it closes.
        fn pick(q: *Keeper, desk: *Desk, layers: u32, window: u32, how: u32) !void {
            var pop: Plate = try .show(&q.app, desk, layers, .{ .size = .{ 50, 50 }, .on = 0, .keys = true });
            defer pop.deinit();
            try testing.expect(desk.server.focus.keyClient() == q.app.client);
            _ = try q.put(&.{"kept"});
            try Line.paste(&q.app.conn, q.line, window, how);
            // While it is open nothing is pressed.
            try q.app.sync(desk);
            try testing.expectEqual(desk.server.in_use.?.number == window, desk.server.focus.pasting != null);
            try pop.close(&q.app, desk);
        }
    };
    try b.hands.forget(&d);
    try a.hands.forget(&d);
    try Pick.pick(&k, &d, shell, nb, Line.How.usual);
    const w = b.win.surface;
    try b.hands.expect(&d, "nokeys{d} kept paste keys{d}:0 mods0/0", .{ w, w });
    try rested(&d, &b);
    try b.hands.expect(&d, "down29 mods4/0 down47 up47 up29 mods0/0", .{});
    try a.hands.expect(&d, "", .{});
    // Once.
    d.turn();
    try b.hands.expect(&d, "", .{});
    try Pick.pick(&k, &d, shell, nb, Line.How.terminal);
    try b.hands.expect(&d, "nokeys{d} kept paste keys{d}:0 mods0/0", .{ w, w });
    try rested(&d, &b);
    try b.hands.expect(&d, "down29 mods4/0 down42 mods5/0 down47 up47 up42 mods4/0 up29 mods0/0", .{});
    // The keys a hand holds are as they were.
    try testing.expectEqual(@as(usize, 0), v.focus.down_count);

    // Not to a window that isn't in use, nor to one that is gone, nor too late.
    try Pick.pick(&k, &d, shell, windowOf(&a).number, Line.How.usual);
    try b.hands.expect(&d, "nokeys{d} kept paste keys{d}:0 mods0/0", .{ w, w });
    try a.hands.expect(&d, "", .{});
    try testing.expect(v.focus.pasting == null);
    try Line.paste(&k.app.conn, k.line, 9999, 0);
    try k.app.sync(&d);
    try testing.expect(v.focus.pasting == null);
    // Shift is held: it waits until that is let go.
    wt.hold(&d, wt.key.shift);
    try b.hands.forget(&d);
    try Line.paste(&k.app.conn, k.line, nb, 0);
    try k.app.sync(&d);
    try b.hands.expect(&d, "", .{});
    wt.let(&d, wt.key.shift);
    try b.hands.expect(&d, "up42 mods0/0", .{});
    try rested(&d, &b);
    try b.hands.expect(&d, "down29 mods4/0 down47 up47 up29 mods0/0", .{});
    // An app that is busy gets them once it answers, not a moment before; another's answer isn't its own.
    b.app.answers = false;
    try Line.paste(&k.app.conn, k.line, nb, 0);
    try k.app.sync(&d);
    try rested(&d, &b);
    try b.hands.expect(&d, "", .{});
    try testing.expectEqual(null, v.focus.due(v.time));
    try p.xdg_wm_base.pong(&a.app.conn, a.app.shell, b.app.pinged);
    try p.xdg_wm_base.pong(&b.app.conn, b.app.shell, b.app.pinged +% 1);
    try a.app.sync(&d);
    try b.app.sync(&d);
    try testing.expectEqual(null, v.focus.due(v.time));
    try p.xdg_wm_base.pong(&b.app.conn, b.app.shell, b.app.pinged);
    try b.app.sync(&d);
    try testing.expectEqual(25, v.focus.due(v.time));
    // The panel takes the keyboard once more meanwhile: nothing turns in circles, and it is asked again.
    b.app.answers = true;
    {
        var pop: Plate = try .show(&k.app, &d, shell, .{ .size = .{ 50, 50 }, .on = 0, .keys = true });
        defer pop.deinit();
        v.time += 25;
        d.turn();
        try testing.expectEqual(null, v.focus.due(v.time));
        try b.hands.expect(&d, "nokeys{d}", .{w});
        try pop.close(&k.app, &d);
    }
    try b.hands.forget(&d);
    try rested(&d, &b);
    try b.hands.expect(&d, "down29 mods4/0 down47 up47 up29 mods0/0", .{});
    // Somebody types on, or clicks, or it takes too long: it is forgotten.
    for (0..3) |how| {
        wt.hold(&d, wt.key.shift);
        try Line.paste(&k.app.conn, k.line, nb, 0);
        try k.app.sync(&d);
        try testing.expect(v.focus.pasting != null);
        switch (how) {
            0 => wt.press(&d, &.{30}),
            1 => click(&d),
            else => v.time += 1100,
        }
        wt.let(&d, wt.key.shift);
        try b.hands.forget(&d);
        d.turn();
        try testing.expect(v.focus.pasting == null);
        v.raise(windowOf(&b));
        try b.hands.expect(&d, "", .{});
    }
    // Its window ends meanwhile.
    wt.hold(&d, wt.key.shift);
    try Line.paste(&k.app.conn, k.line, nb, 0);
    try k.app.sync(&d);
    v.focus.forgetWindow(windowOf(&b));
    try testing.expect(v.focus.pasting == null);
    wt.let(&d, wt.key.shift);
}
