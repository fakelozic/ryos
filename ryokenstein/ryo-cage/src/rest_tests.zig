//! Nobody is there: the screen gets dark, goes off, and the computer sleeps. The clock is ours, so it takes no time.

const std = @import("std");
const zui = @import("zui");
const testing = std.testing;
const p = zui.wl.protocol;
const more = @import("more");
const D = more.ryo_desk_v1;
const t = @import("tests.zig");
const Desk = t.Desk;
const Person = @import("input_tests.zig").Person;
const Panel = @import("shell_tests.zig").Panel;
const shortcuts = @import("shortcuts.zig");

const left = 0x110;
const letter = 30;
const power = 116;
const zzz = 142;
const red = 0xffff0000;

fn pass(d: *Desk, ms: u32) void {
    d.server.time +%= ms;
    d.turn();
}
fn minutes(d: *Desk, n: u32) void {
    pass(d, n * 60_000);
}
/// The hand moves the mouse, as `real.zig` tells it.
fn push(d: *Desk, by: f64) void {
    d.server.movePointer(d.server.time, .{ by, 0 });
}
fn tap(d: *Desk, code: u32) void {
    const v = &d.server;
    v.focus.key(v, v.time, code, true);
    v.focus.key(v, v.time, code, false);
}

test "the picture gets dark, the monitor goes off, and a hand brings all back" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var a: Person = undefined;
    try a.init(&d, 0, 0, 400, 300, red & 0xffffff);
    defer a.deinit();
    const r = &d.server.rest;
    r.wants = .{ .dark = 1, .sleep = 0 };
    push(&d, 1);
    pass(&d, 59_999);
    try testing.expect(r.state == .awake and d.at(50, 50) == red);
    try testing.expectEqual(@as(?u32, 1), r.due(&d.server));
    pass(&d, 1);
    try testing.expect(r.state == .dimming);
    try testing.expectEqual(@as(?u32, 5000), r.due(&d.server));
    pass(&d, 2500);
    const half = d.at(50, 50) >> 16 & 0xff;
    try testing.expect(half > 0x70 and half < 0x90);
    try d.checkRedraw();
    // Someone says "I'm here", and the key does what it always does.
    try a.hands.forget(&d);
    tap(&d, letter);
    try testing.expect(r.state == .awake);
    d.turn();
    try testing.expectEqual(@as(u32, red), d.at(50, 50));
    try a.hands.expect(&d, "down30 up30", .{});

    minutes(&d, 1);
    try testing.expect(r.state == .dimming);
    pass(&d, 5000);
    try testing.expect(r.dark());
    // Nothing is drawn now, whatever an app does, and nothing is due.
    const drawn = d.server.pictures;
    d.server.changed();
    d.turn();
    try testing.expectEqual(drawn, d.server.pictures);
    try testing.expectEqual(@as(?u32, null), r.due(&d.server));

    // A table that shakes isn't a person.
    push(&d, 5);
    pass(&d, 1000);
    push(&d, 5);
    pass(&d, 100);
    push(&d, -5);
    try testing.expect(r.dark());
    pass(&d, 100);
    push(&d, 5);
    try testing.expect(!r.dark());
    d.turn();
    try testing.expect(d.server.pictures > drawn);
    try testing.expectEqual(@as(u32, red), d.at(50, 50));
}

test "what is pressed in the dark only wakes the screen" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var a: Person = undefined;
    try a.init(&d, 0, 0, 400, 300, red & 0xffffff);
    defer a.deinit();
    const v = &d.server;
    v.rest.wants = .{ .dark = 1, .sleep = 0 };
    @import("input_tests.zig").go(&d, 50, 50);
    try a.hands.forget(&d);
    for ([_]u32{ letter, left }) |code| {
        minutes(&d, 2);
        try testing.expect(v.rest.dark());
        const drawn = v.pictures;
        if (code == left) v.focus.button(v, v.time, code, true) else v.focus.key(v, v.time, code, true);
        try testing.expect(!v.rest.dark());
        pass(&d, 50);
        try testing.expect(v.pictures > drawn);
        if (code == left) v.focus.button(v, v.time, code, false) else v.focus.key(v, v.time, code, false);
        try a.hands.expect(&d, "", .{});
        // The next one counts again.
        if (code == left) @import("input_tests.zig").click(&d) else tap(&d, code);
        try a.hands.expect(&d, "{s}", .{if (code == left) "press110 . release110 ." else "down30 up30"});
    }
    minutes(&d, 2);
    v.scroll(v.time, .{ .source = .wheel, .axes = .{ null, .{ .value = 15, .v120 = 120 } } });
    try testing.expect(!v.rest.dark());
    try a.hands.expect(&d, "", .{});
}

test "a film keeps the screen on while its window is in sight" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var a: Person = undefined;
    try a.init(&d, 0, 0, 200, 200, red & 0xffffff);
    defer a.deinit();
    const v = &d.server;
    const r = &v.rest;
    r.wants = .{ .dark = 1, .sleep = 2 };
    const c = &a.app.conn;
    const M = more.zwp_idle_inhibit_manager_v1;
    const manager = try a.app.bind(M, 1);
    const film = try M.create_inhibitor(c, manager, a.win.surface);
    try a.app.sync(&d);
    minutes(&d, 30);
    try testing.expect(r.state == .awake and !r.sleep);
    try testing.expectEqual(@as(?u32, null), r.due(v));
    // It ends: from now on time counts.
    try more.zwp_idle_inhibitor_v1.destroy(c, film);
    try a.app.sync(&d);
    pass(&d, 59_000);
    try testing.expect(r.state == .awake);
    pass(&d, 7_000);
    try testing.expect(r.dark() and !r.sleep);

    // One that begins by itself brings the screen back. Put away, it counts for nothing.
    _ = try M.create_inhibitor(c, manager, a.win.surface);
    try a.app.sync(&d);
    try testing.expect(r.state == .awake);
    try p.xdg_toplevel.set_minimized(c, a.win.toplevel);
    try a.app.sync(&d);
    minutes(&d, 1);
    try testing.expect(r.state == .dimming);
    // And one whose surface is gone too.
    push(&d, 20);
    v.windows.items[0].minimized = false;
    try p.xdg_toplevel.destroy(c, a.win.toplevel);
    try p.xdg_surface.destroy(c, a.win.xdg);
    try p.wl_surface.destroy(c, a.win.surface);
    try a.app.sync(&d);
    minutes(&d, 1);
    try testing.expect(r.state == .dimming);
}

test "the computer sleeps later, music keeps it awake, and a no is asked again" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var q: Panel = undefined;
    try q.initAs(&d, 4);
    defer q.deinit();
    q.len = 0;
    const v = &d.server;
    const r = &v.rest;
    r.wants = .{ .dark = 1, .sleep = 3 };
    push(&d, 1);
    try D.keep_awake(&q.app.conn, q.id, D.Awake.computer);
    try q.app.sync(&d);
    minutes(&d, 10);
    try testing.expect(r.dark() and !r.sleep);
    try D.keep_awake(&q.app.conn, q.id, 0);
    try q.app.sync(&d);
    minutes(&d, 2);
    try testing.expect(!r.sleep);
    try testing.expectEqual(@as(?u32, 60_000), r.due(v));
    minutes(&d, 1);
    try testing.expect(r.sleep);
    r.sleep = false;
    try testing.expectEqual(@as(?u32, 60_000), r.due(v));
    pass(&d, 59_000);
    try testing.expect(!r.sleep);
    pass(&d, 1_000);
    try testing.expect(r.sleep);
    // It counts from when somebody was there last.
    r.sleep = false;
    push(&d, 20);
    minutes(&d, 2);
    push(&d, 20);
    minutes(&d, 2);
    try testing.expect(!r.sleep);
    minutes(&d, 1);
    try testing.expect(r.sleep);

    // The panel ended with its word: that ends too.
    push(&d, 20);
    r.sleep = false;
    try D.keep_awake(&q.app.conn, q.id, D.Awake.screen);
    try q.app.sync(&d);
    minutes(&d, 5);
    try testing.expect(r.state == .awake);
    q.app.client.conn.ended = true;
    d.turn();
    minutes(&d, 5);
    try testing.expect(r.dark() and r.sleep);

    // Never means never. And someone at another text screen isn't sent to sleep.
    push(&d, 20);
    r.* = .{ .wants = .{ .dark = 0, .sleep = 0 }, .keepers = r.keepers, .watches = r.watches };
    minutes(&d, 1000);
    try testing.expect(r.state == .awake and !r.sleep and r.due(v) == null);
    r.wants = .{ .dark = 1, .sleep = 1 };
    r.elsewhere = true;
    minutes(&d, 5);
    try testing.expect(r.state == .awake and !r.sleep and r.due(v) == null);
}

test "around sleep: keys are let go, nothing is heard, and the panel learns of the morning" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var a: Person = undefined;
    try a.init(&d, 0, 0, 200, 200, red & 0xffffff);
    defer a.deinit();
    var q: Panel = undefined;
    try q.initAs(&d, 4);
    defer q.deinit();
    q.len = 0;
    const v = &d.server;
    const r = &v.rest;
    r.wants = .{ .dark = 1, .sleep = 0 };
    // Keys held, and a screenshot half done.
    for ([_]u32{ 125, 42, 31 }) |code| v.focus.key(v, v.time, code, true);
    for ([_]u32{ 31, 42, 125 }) |code| v.focus.key(v, v.time, code, false);
    d.turn();
    d.turn();
    try testing.expect(v.capture.on);
    v.focus.key(v, v.time, letter, true);
    try a.hands.forget(&d);
    r.sleeps(v);
    d.turn();
    try testing.expect(r.dark() and !v.capture.on and v.focus.down_count == 0);
    // The key that wakes the computer, and a mouse that was pushed.
    v.focus.key(v, v.time, letter, false);
    tap(&d, letter);
    push(&d, 100);
    v.focus.button(v, v.time, left, true);
    try testing.expect(r.dark());
    minutes(&d, 60);
    try testing.expect(r.dark() and !r.sleep);
    r.wakes(v);
    try testing.expect(r.state == .awake and r.quiet == 0);
    d.turn();
    try testing.expect(r.state == .awake and !r.sleep);
    try q.expect(&d, "way1 way0 woke", .{});
    v.focus.button(v, v.time, left, false);
    try a.app.sync(&d);
    const heard = a.hands.buf[0..a.hands.len];
    try testing.expect(std.mem.indexOf(u8, heard, "press") == null and std.mem.indexOf(u8, heard, "down30") == null);
    // It hears keys again.
    a.hands.len = 0;
    tap(&d, letter);
    try a.app.sync(&d);
    try testing.expect(std.mem.indexOf(u8, a.hands.buf[0..a.hands.len], "down30 up30") != null);
}

test "the button on the computer does what was chosen, but not right after it woke it" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    const v = &d.server;
    const r = &v.rest;
    tap(&d, power);
    try testing.expect(r.sleep and !r.off);
    r.sleeps(v);
    try testing.expect(!r.sleep);
    r.wakes(v);
    pass(&d, 1000);
    tap(&d, power);
    try testing.expect(!r.sleep);
    pass(&d, 1001);
    tap(&d, power);
    try testing.expect(r.sleep);
    r.sleep = false;
    r.wants.button = .off;
    tap(&d, power);
    try testing.expect(r.off and !r.sleep);
    r.off = false;
    r.wants.button = .nothing;
    tap(&d, power);
    try testing.expect(!r.off and !r.sleep);
    // The key for sleep is for sleep.
    tap(&d, zzz);
    try testing.expect(r.sleep);
}

test "a chat learns when nobody is there" {
    var d: Desk = try .init(testing.allocator, 400, 300, 120);
    defer d.deinit();
    var a: Person = undefined;
    try a.init(&d, 0, 0, 200, 200, red & 0xffffff);
    defer a.deinit();
    const v = &d.server;
    v.rest.wants = .{ .dark = 0, .sleep = 0 };
    const c = &a.app.conn;
    const N = more.ext_idle_notifier_v1;
    const notifier = try a.app.bind(N, 2);
    // It says so only from the time it asked on.
    minutes(&d, 3);
    const one = try N.get_idle_notification(c, notifier, 60_000, a.hands.seat);
    const two = try N.get_input_idle_notification(c, notifier, 120_000, a.hands.seat);
    v.rest.kept = .{ .screen = false };
    try a.hands.forget(&d);
    try testing.expectEqual(@as(?u32, 60_000), v.rest.due(v));
    pass(&d, 59_999);
    try a.hands.expect(&d, "", .{});
    pass(&d, 1);
    try a.hands.expect(&d, "idled{d}", .{one});
    // A film counts for the first, not for the second.
    v.rest.kept.screen = true;
    pass(&d, 1);
    try a.hands.expect(&d, "resumed{d}", .{one});
    minutes(&d, 1);
    try a.hands.expect(&d, "idled{d}", .{two});
    // The film may play for hours; nothing is due.
    try testing.expectEqual(@as(?u32, null), v.rest.due(v));
    push(&d, 1);
    try a.app.sync(&d);
    try testing.expect(std.mem.indexOf(u8, a.hands.buf[0..a.hands.len], "resumed") != null);
    a.hands.len = 0;
    v.rest.kept.screen = false;
    try more.ext_idle_notification_v1.destroy(c, one);
    try a.app.sync(&d);
    minutes(&d, 1);
    try a.hands.expect(&d, "", .{});
    minutes(&d, 1);
    try a.hands.expect(&d, "idled{d}", .{two});
}
