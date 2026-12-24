//! The line to the panel: what it hears of windows and keys, and what it may do.

const std = @import("std");
const zui = @import("zui");
const p = zui.wl.protocol;
const more = @import("more");
const D = more.ryo_desk_v1;
const testing = std.testing;
const t = @import("tests.zig");
const Desk = t.Desk;
const App = t.App;
const Person = @import("input_tests.zig").Person;
const go = @import("input_tests.zig").go;
const click = @import("input_tests.zig").click;
const Plate = @import("layer_tests.zig").Plate;
const wt = @import("window_tests.zig");
const key = wt.key;
const windowOf = wt.windowOf;
const space = 57;
const v_key = 47;
const louder = 115;
const mute = 113;

/// A panel that writes down what it hears.
pub const Panel = struct {
    app: App,
    id: u32,
    buf: [1024]u8 = undefined,
    len: usize = 0,
    /// The picture of the screen it was given.
    picture: ?struct { fd: zui.os.sys.fd_t, size: [2]u32 } = null,

    fn init(q: *Panel, d: *Desk) !void {
        return q.initAs(d, 1);
    }

    pub fn initAs(q: *Panel, d: *Desk, version: u32) !void {
        q.* = .{ .app = try .init(d), .id = undefined };
        q.app.client.is_panel = true;
        q.id = try q.app.bind(D, version);
        q.app.panel = q;
        try q.app.sync(d);
    }

    pub fn deinit(q: *Panel) void {
        if (q.picture) |x| zui.os.sys.close(x.fd);
        q.app.deinit();
    }

    pub fn hear(q: *Panel, m: zui.wl.Message) !void {
        const e = try m.as(D) orelse return;
        q.len += (switch (e) {
            .desks => |x| try std.fmt.bufPrint(q.buf[q.len..], "desks:{d}/{d}{s} ", .{ x.current, x.count, if (x.bare != 0) "bare" else "" }),
            .window => |x| try std.fmt.bufPrint(q.buf[q.len..], "{d}@{d}:{d}:{s}:{s} ", .{ x.window, x.desk, x.state, x.app, x.title }),
            .gone => |x| try std.fmt.bufPrint(q.buf[q.len..], "gone{d} ", .{x.window}),
            .done => try std.fmt.bufPrint(q.buf[q.len..], ". ", .{}),
            .key => |x| try std.fmt.bufPrint(q.buf[q.len..], "{s}{d} ", .{ if (x.down != 0) "key" else "up", x.press }),
            .elsewhere => try std.fmt.bufPrint(q.buf[q.len..], "elsewhere ", .{}),
            .woke => try std.fmt.bufPrint(q.buf[q.len..], "woke ", .{}),
            .dock => |x| try std.fmt.bufPrint(q.buf[q.len..], "dock{s}{s} ", .{ if (x.covered != 0) "+" else "-", if (x.near != 0) "near" else "" }),
            .emptied => try std.fmt.bufPrint(q.buf[q.len..], "emptied ", .{}),
            .capture => |x| try std.fmt.bufPrint(q.buf[q.len..], "way{d}{s}{s}{s} ", .{ x.way, if (x.ready != 0) "+" else "", if (x.busy != 0) "busy" else "", if (x.pointer != 0) "arrow" else "" }),
            .captured => |x| taken: {
                if (q.picture) |old| zui.os.sys.close(old.fd);
                q.picture = .{ .fd = @backingInt(x.picture), .size = .{ x.width, x.height } };
                break :taken try std.fmt.bufPrint(q.buf[q.len..], "taken{d}:{d}x{d} ", .{ x.way, x.width, x.height });
            },
        }).len;
    }

    pub fn expect(q: *Panel, d: *Desk, comptime fmt: []const u8, args: anytype) !void {
        try q.app.sync(d);
        var buf: [1024]u8 = undefined;
        const heard = std.mem.trimEnd(u8, q.buf[0..q.len], " ");
        q.len = 0;
        try testing.expectEqualStrings(try std.fmt.bufPrint(&buf, fmt, args), heard);
        try testing.expect(!q.app.broken);
    }
};

test "a panel hears of every window once, and may move them" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    const v = &d.server;
    var a: Person = undefined;
    try a.init(&d, 10, 10, 200, 100, 0xff0000);
    defer a.deinit();
    try p.xdg_toplevel.set_app_id(&a.app.conn, a.win.toplevel, "one");
    try a.app.sync(&d);
    var q: Panel = undefined;
    try q.init(&d);
    defer q.deinit();
    const na = windowOf(&a).number;
    try q.expect(&d, "desks:0/6 {d}@0:1:one: .", .{na});
    try q.expect(&d, "", .{});

    var b: Person = undefined;
    try b.init(&d, 300, 10, 200, 100, 0x00ff00);
    const nb = windowOf(&b).number;
    try q.expect(&d, "{d}@0:0:one: {d}@0:1:: .", .{ na, nb });
    // A title that changes twice in a turn is told once, and only if it is another one.
    const c = &a.app.conn;
    for ([_][]const u8{ "x", "y" }) |title| try p.xdg_toplevel.set_title(c, a.win.toplevel, title);
    try a.app.sync(&d);
    try q.expect(&d, "{d}@0:0:one:y .", .{na});

    const s = &q.app.conn;
    try D.raise(s, q.id, na);
    try q.expect(&d, "{d}@0:0:: {d}@0:1:one:y .", .{ nb, na });
    try D.minimize(s, q.id, na);
    try q.expect(&d, "{d}@0:1:: {d}@0:2:one:y .", .{ nb, na });
    try testing.expect(windowOf(&a).minimized);
    try D.move_to(s, q.id, nb, 2);
    try q.expect(&d, "{d}@2:0:: .", .{nb});
    try D.go(s, q.id, 2);
    try q.expect(&d, "desks:2/6 {d}@2:1:: .", .{nb});
    // To what isn't there, or no window of that number.
    try D.go(s, q.id, 6);
    try D.go(s, q.id, 4_000_000_000);
    try D.raise(s, q.id, 12345);
    try D.move_to(s, q.id, nb, 300);
    try q.expect(&d, "", .{});
    // Fewer workspaces: the window and the person move to the last one.
    try D.set_count(s, q.id, 2);
    try q.expect(&d, "desks:1/2 {d}@1:1:: .", .{nb});
    try D.show_desktop(s, q.id, 1);
    try D.show_desktop(s, q.id, 1);
    try q.expect(&d, "desks:1/2bare {d}@1:0:: .", .{nb});
    try testing.expect(v.bare);
    try D.show_desktop(s, q.id, 0);
    try q.expect(&d, "desks:1/2 {d}@1:1:: .", .{nb});
    try D.close(s, q.id, nb);
    try q.expect(&d, "", .{});
    try b.app.sync(&d);
    try testing.expectEqual(@as(usize, 1), b.app.closes);
    b.deinit();
    d.turn();
    try q.expect(&d, "gone{d} .", .{nb});
    // One that came and went in the same turn: never heard of, so it doesn't go either.
    try b.init(&d, 300, 10, 200, 100, 0x00ff00);
    try q.app.sync(&d);
    windowOf(&b).told = null;
    q.len = 0;
    b.deinit();
    d.turn();
    try q.expect(&d, "", .{});
    try D.raise(s, q.id, na);
    try q.expect(&d, "desks:0/2 {d}@0:1:one:y .", .{na});
    try p.xdg_toplevel.set_maximized(c, a.win.toplevel);
    try a.app.sync(&d);
    try q.expect(&d, "{d}@0:5:one:y .", .{na});
    try p.xdg_toplevel.set_fullscreen(c, a.win.toplevel, 0);
    try a.app.sync(&d);
    try q.expect(&d, "{d}@0:13:one:y .", .{na});
}

test "the panel counts a dialog to the app of its window, whoever shows it" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    var a: Person = undefined;
    try a.init(&d, 10, 10, 200, 100, 0xff0000);
    defer a.deinit();
    try p.xdg_toplevel.set_app_id(&a.app.conn, a.win.toplevel, "browser");
    _ = try more.zxdg_exporter_v2.export_toplevel(&a.app.conn, try a.app.bind(more.zxdg_exporter_v2, 1), a.win.surface);
    try a.app.sync(&d);
    var b: Person = undefined;
    try b.init(&d, 300, 10, 200, 100, 0x00ff00);
    defer b.deinit();
    try p.xdg_toplevel.set_app_id(&b.app.conn, b.win.toplevel, "files");
    try b.app.sync(&d);
    var q: Panel = undefined;
    try q.init(&d);
    defer q.deinit();
    const na = windowOf(&a).number;
    const nb = windowOf(&b).number;
    try q.expect(&d, "desks:0/6 {d}@0:0:browser: {d}@0:1:files: .", .{ na, nb });
    const taken = try more.zxdg_importer_v2.import_toplevel(&b.app.conn, try b.app.bind(more.zxdg_importer_v2, 1), &a.app.word);
    try more.zxdg_imported_v2.set_parent_of(&b.app.conn, taken, b.win.surface);
    try b.app.sync(&d);
    try q.expect(&d, "{d}@0:17:browser: .", .{nb});
    try p.xdg_toplevel.set_app_id(&a.app.conn, a.win.toplevel, "two");
    try a.app.sync(&d);
    try q.expect(&d, "{d}@0:0:two: {d}@0:17:two: .", .{ na, nb });
    try more.zxdg_imported_v2.destroy(&b.app.conn, taken);
    try b.app.sync(&d);
    try q.expect(&d, "{d}@0:1:files: .", .{nb});
}

test "the keys of the desktop go to the panel, and to the app if there is none" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var a: Person = undefined;
    try a.init(&d, 10, 10, 200, 100, 0xff0000);
    defer a.deinit();
    wt.press(&d, &.{ key.meta, space });
    try a.hands.expect(&d, "down125 mods64/0 down57 up57 up125 mods0/0", .{});
    var q: Panel = undefined;
    try q.init(&d);
    defer q.deinit();
    q.len = 0;
    wt.press(&d, &.{ key.meta, space });
    try a.hands.expect(&d, "down125 mods64/0 up125 mods0/0", .{});
    try q.expect(&d, "key1", .{});
    wt.press(&d, &.{ key.meta, v_key });
    try q.expect(&d, "key2", .{});
    wt.press(&d, &.{louder});
    try q.expect(&d, "key4 up4", .{});
    // Only the volume is held.
    wt.press(&d, &.{mute});
    try q.expect(&d, "key6", .{});
    // The Windows key alone, and only alone.
    wt.press(&d, &.{key.meta});
    try q.expect(&d, "key0", .{});
    wt.press(&d, &.{ key.meta, key.shift });
    wt.press(&d, &.{ key.shift, key.meta });
    try q.expect(&d, "", .{});
    wt.hold(&d, key.meta);
    click(&d);
    wt.let(&d, key.meta);
    wt.hold(&d, key.meta);
    d.server.focus.scroll(0, .{ .source = .wheel });
    wt.let(&d, key.meta);
    // Held for long.
    wt.hold(&d, key.meta);
    d.server.time += 700;
    wt.let(&d, key.meta);
    try q.expect(&d, "elsewhere", .{});
    wt.press(&d, &.{key.meta});
    try q.expect(&d, "key0", .{});
}

test "the panel hears of a press on anything else" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var a: Person = undefined;
    try a.init(&d, 10, 10, 200, 100, 0xff0000);
    defer a.deinit();
    var q: Panel = undefined;
    try q.init(&d);
    defer q.deinit();
    const shell = try q.app.bind(p.zwlr_layer_shell_v1, 3);
    var bar: Plate = try .show(&q.app, &d, shell, .{ .size = .{ 0, 40 }, .on = 14, .zone = 40 });
    defer bar.deinit();
    q.len = 0;
    go(&d, 100, 290);
    click(&d);
    try q.expect(&d, "", .{});
    go(&d, 50, 50);
    click(&d);
    try q.expect(&d, "elsewhere", .{});
    go(&d, 350, 200);
    click(&d);
    try q.expect(&d, "elsewhere", .{});
}

test "only the panel gets the line, once" {
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    {
        var a: App = try .init(&d);
        defer a.deinit();
        _ = try a.bind(D, 1);
        try a.sync(&d);
        try testing.expect(std.mem.find(u8, t.reason_buf[0..t.reason_len], "no global") != null);
        try testing.expectEqual(@as(usize, 0), d.server.clients.items.len);
    }
    var a: Person = undefined;
    try a.init(&d, 10, 10, 40, 30, 0xff0000);
    defer a.deinit();
    const n = windowOf(&a).number;
    var q: Panel = undefined;
    try q.init(&d);
    {
        var other: App = try .init(&d);
        defer other.deinit();
        other.client.is_panel = true;
        _ = try other.bind(D, 1);
        try other.sync(&d);
        try testing.expect(std.mem.find(u8, t.reason_buf[0..t.reason_len], "a panel already") != null);
    }
    try testing.expect(d.server.shell != null);
    // It ends, and the next one is told all again.
    q.deinit();
    d.turn();
    try testing.expect(d.server.shell == null);
    var again: Panel = undefined;
    try again.init(&d);
    defer again.deinit();
    try again.expect(&d, "desks:0/6 {d}@0:1:: .", .{n});
    try testing.expect(!d.server.leaving);
    try D.leave(&again.app.conn, again.id);
    try again.app.sync(&d);
    try testing.expect(d.server.leaving);
    try D.set_count(&again.app.conn, again.id, 11);
    try again.app.sync(&d);
    try testing.expect(std.mem.find(u8, t.reason_buf[0..t.reason_len], "11 workspaces") != null);
}

test "the panel hears when a window lies on its dock, and when the mouse wants it" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    const v = &d.server;
    var q: Panel = undefined;
    try q.initAs(&d, 5);
    defer q.deinit();
    q.len = 0;
    go(&d, 500, 300);
    try q.expect(&d, "", .{});
    // 200 wide in the middle, 64 high and 8 above the edge.
    const s = &q.app.conn;
    try D.dock(s, q.id, 400, 200, 72, 100, 80);
    try q.expect(&d, "dock- .", .{});
    try q.expect(&d, "", .{});
    var a: Person = undefined;
    try a.init(&d, 390, 400, 200, 100, 0xff0000);
    defer a.deinit();
    const w = windowOf(&a);
    const n = w.number;
    try q.expect(&d, "{d}@0:1:: .", .{n});
    // One unit over it, beside it, and just not.
    const high = w.place().height();
    const Spot = struct { x: i32, y: i32, on: bool };
    var before = false;
    for ([_]Spot{ .{ .x = 390, .y = 528 - high, .on = false }, .{ .x = 390, .y = 529 - high, .on = true }, .{ .x = 200, .y = 500, .on = false }, .{ .x = 201, .y = 500, .on = true }, .{ .x = 600, .y = 500, .on = false } }) |at| {
        w.x = at.x;
        w.y = at.y;
        v.changed();
        d.turn();
        if (at.on == before) try q.expect(&d, "", .{}) else try q.expect(&d, "dock{s} .", .{if (at.on) "+" else "-"});
        before = at.on;
    }
    w.x = 390;
    d.turn();
    try q.expect(&d, "dock+ .", .{});
    // Out of sight, or on another workspace, it is in nobody's way.
    try D.show_desktop(s, q.id, 1);
    try q.expect(&d, "desks:0/6bare {d}@0:0:: dock- .", .{n});
    try D.show_desktop(s, q.id, 0);
    try q.expect(&d, "desks:0/6 {d}@0:1:: dock+ .", .{n});

    // The mouse: called at the very edge, near until it is 100 away.
    go(&d, 20, 595);
    try q.expect(&d, "", .{});
    go(&d, 20, 596);
    try q.expect(&d, "dock+near .", .{});
    go(&d, 20, 500);
    try q.expect(&d, "", .{});
    // Something in the hand changes nothing.
    d.server.focus.button(v, v.time, 0x110, true);
    go(&d, 20, 300);
    try q.expect(&d, "elsewhere", .{});
    d.server.focus.button(v, v.time, 0x110, false);
    try q.expect(&d, "dock+ .", .{});
    go(&d, 20, 599);
    try q.expect(&d, "dock+near .", .{});
    // Moving it doesn't forget that.
    try D.dock(s, q.id, 0, 10, 72, 100, 80);
    try q.expect(&d, "dock-near .", .{});
    try D.dock(s, q.id, 400, 200, 72, 100, 80);
    try q.expect(&d, "dock+near .", .{});
    // Over a film nobody calls it.
    try p.xdg_toplevel.set_fullscreen(&a.app.conn, a.win.toplevel, 0);
    try wt.follow(&a, &d);
    try q.expect(&d, "{d}@0:9:: . dock+ .", .{n});
    go(&d, 20, 300);
    go(&d, 20, 599);
    try q.expect(&d, "", .{});
    // None any more.
    try D.dock(s, q.id, 0, 0, 0, 0, 0);
    try q.app.sync(&d);
    try p.xdg_toplevel.unset_fullscreen(&a.app.conn, a.win.toplevel);
    try wt.follow(&a, &d);
    try q.expect(&d, "{d}@0:1:: .", .{n});
    // Whatever it says, nothing breaks.
    for ([_]i32{ std.math.minInt(i32), std.math.maxInt(i32) }) |x| {
        try D.dock(s, q.id, x, std.math.maxInt(u32), std.math.maxInt(u32), std.math.maxInt(u32), std.math.maxInt(u32));
        try q.app.sync(&d);
        _ = v.yard();
    }
}

test "new windows stay off the dock, those that fill the screen don't" {
    var d: Desk = try .init(testing.allocator, 1000, 600, 120);
    defer d.deinit();
    const v = &d.server;
    var q: Panel = undefined;
    try q.initAs(&d, 5);
    defer q.deinit();
    try D.dock(&q.app.conn, q.id, 400, 200, 72, 100, 80);
    try q.app.sync(&d);
    try testing.expectEqual(@as(i32, 600), v.work().y1);
    try testing.expectEqual(@as(i32, 520), v.yard().y1);
    var a: Person = undefined;
    try a.init(&d, 10, 10, 200, 100, 0xff0000);
    defer a.deinit();
    const w = windowOf(&a);
    const low = v.placeFor(w, .{ 300, 500 });
    try testing.expect(low[1] >= 0 and low[1] + 500 <= 520);
    // Too tall for that: from the top, as far as it goes.
    try testing.expectEqual(@as(i32, 0), v.placeFor(w, .{ 300, 560 })[1]);
    try p.xdg_toplevel.set_maximized(&a.app.conn, a.win.toplevel);
    try a.app.sync(&d);
    try testing.expectEqual(@as(i32, 600), v.placeOf(w).y1);
}
