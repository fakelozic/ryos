//! The card typed in and clicked, as a person would.

const std = @import("std");
const zui = @import("zui");
const scenes = @import("scenes.zig");
const app_mod = @import("app.zig");
const fonts_mod = @import("fonts.zig");
const Row = app_mod.Row;
const copies = @import("copies.zig");
const dbus = zui.dbus;

const t = std.testing;

const Window = struct {
    h: zui.ui.testing.Harness,
    app: app_mod.App,
    fonts: zui.text.Fonts,

    fn open(w: *Window, run: *const fn (*scenes.Play) anyerror!void) !scenes.Play {
        w.fonts = fonts_mod.forTests();
        try scenes.play(t.allocator, .{ .name = "", .run = run }, &w.h, &w.fonts, &w.app, null);
        return .{ .h = &w.h, .app = &w.app };
    }
    fn deinit(w: *Window) void {
        w.h.deinit();
        w.app.deinit();
    }
};
fn nothing(_: *scenes.Play) !void {}

fn many(comptime n: usize) [n]Row {
    var out: [n]Row = undefined;
    for (&out, 0..) |*r, i| r.* = .{ .kind = .file, .title = std.fmt.comptimePrint("file{d}", .{i}), .path = std.fmt.comptimePrint("/home/me/file{d}", .{i}) };
    return out;
}
const forty = many(40);

test "Enter before the answer waits for it, and typing on takes it back" {
    var w: Window = undefined;
    var p = try w.open(nothing);
    defer w.deinit();
    try p.answer(forty[0..3]);
    try p.type_("f");
    try p.key(.enter);
    try t.expect(p.app.want == null);
    try p.answer(forty[5..9]);
    try t.expectEqualStrings(forty[5].path, p.app.want.?.path());
    p.app.want = null;
    try p.type_("i");
    try p.key(.show);
    try p.type_("l");
    try p.answer(forty[0..3]);
    try t.expect(p.app.want == null);
    // Nothing found: nothing opens.
    try p.type_("x");
    try p.key(.enter);
    try p.answer(&.{});
    try p.key(.enter);
    try p.key(.up);
    try p.key(.page_down);
    try t.expect(p.app.want == null);
}

test "the picked row goes round, stays in sight, and stays the same file when names are read again" {
    var w: Window = undefined;
    var p = try w.open(nothing);
    defer w.deinit();
    try p.answer(&forty);
    try p.key(.up);
    try t.expectEqual(39, p.app.pick);
    try t.expectEqual(32, p.app.first);
    try p.key(.down);
    try t.expectEqual(0, p.app.first);
    for (0..9) |_| try p.key(.down);
    try t.expectEqual(9, p.app.pick);
    try t.expectEqual(2, p.app.first);
    p.app.again();
    try p.answer(forty[4..]);
    try t.expectEqualStrings("file9", p.app.rows[p.app.pick].title);
    try t.expect(p.app.pick >= p.app.first and p.app.pick < p.app.first + app_mod.shown);
    // It is gone: the first one, then.
    p.app.again();
    try p.answer(forty[20..]);
    try t.expectEqual(0, p.app.pick);
    try p.key(.enter);
    try t.expectEqualStrings(forty[20].path, p.app.want.?.path());
}

test "a click opens what is under it, unless something else came there meanwhile" {
    var w: Window = undefined;
    var p = try w.open(nothing);
    defer w.deinit();
    try p.answer(&forty);
    try p.click("row3");
    try t.expectEqualStrings(forty[3].path, p.app.want.?.path());
    p.app.want = null;
    const c = try p.over("row2");
    p.h.press(c[0], c[1]);
    try p.frame();
    p.app.again();
    try p.answer(forty[10..]);
    p.h.release(c[0], c[1]);
    try p.frame();
    try t.expect(p.app.want == null);
    // Pressed, and let go somewhere else.
    p.h.press(c[0], c[1]);
    try p.frame();
    p.h.move(c[0], c[1] + 100);
    p.h.release(c[0], c[1] + 100);
    try p.frame();
    try t.expect(p.app.want == null);
}

test "the wheel moves the rows and stops at both ends" {
    var w: Window = undefined;
    var p = try w.open(nothing);
    defer w.deinit();
    try p.answer(&forty);
    try t.expect(!p.app.wheel(-3));
    try t.expect(p.app.wheel(3));
    try t.expect(p.app.wheel(3000));
    try t.expectEqual(32, p.app.first);
    try t.expect(!p.app.wheel(1));
    p.h.ui.refresh();
    try p.wait(600);
    try p.click("row27");
    try t.expectEqualStrings(forty[39].path, p.app.want.?.path());
}

test "keys in the field: another word is asked for, a moved caret asks for nothing" {
    var w: Window = undefined;
    var p = try w.open(nothing);
    defer w.deinit();
    const f = &p.app.field;
    const press = struct {
        fn press(a: *app_mod.App, key: zui.input.Key, letters: []const u8, mods: zui.input.Mods) bool {
            var k: zui.input.KeyEvent = .{ .key = key, .state = .pressed, .mods = mods };
            @memcpy(k.text_buf[0..letters.len], letters);
            k.text_len = @intCast(letters.len);
            return a.fieldKey(&k);
        }
    }.press;
    for ("my trip") |c| try t.expect(press(p.app, .m, &.{c}, .{}));
    try t.expect(press(p.app, .backspace, "", .{ .ctrl = true }));
    try t.expectEqualStrings("my ", f.text());
    try t.expect(press(p.app, .z, "", .{ .ctrl = true }));
    try t.expectEqualStrings("my trip", f.text());
    try t.expect(press(p.app, .z, "", .{ .ctrl = true, .shift = true }));
    try t.expectEqualStrings("my ", f.text());
    for ([_]zui.input.Key{ .home, .end, .left, .right }) |k| try t.expect(!press(p.app, k, "", .{}));
    try t.expect(!press(p.app, .left, "", .{ .ctrl = true, .shift = true }));
    try t.expectEqualStrings("my ", f.picked());
    try t.expect(!press(p.app, .a, "", .{ .ctrl = true }));
    try t.expect(press(p.app, .delete, "", .{}));
    try t.expectEqualStrings("", f.text());
    // Nothing left to take away.
    try t.expect(!press(p.app, .backspace, "", .{}));
}

test "the pointer in the field goes by whole letters, and picks up to one" {
    var w: Window = undefined;
    var p = try w.open(nothing);
    defer w.deinit();
    // Each of these is one letter to a person.
    const letters = [_][]const u8{ "a", "e\u{301}", "\u{1f469}\u{200d}\u{1f469}\u{200d}\u{1f467}", "ö", "b" };
    var ends: [letters.len + 1]usize = undefined;
    ends[0] = 0;
    for (letters, 0..) |l, i| {
        try p.type_(l);
        ends[i + 1] = p.app.field.text().len;
    }
    const box = (try p.h.handle("field")).rect;
    const y = box.y + box.h / 2;
    var x = box.x + 30;
    p.h.press(x, y);
    try p.frame();
    try t.expectEqual(0, p.app.field.caret);
    var seen: usize = 0;
    while (x < box.x + 300) : (x += 1) {
        p.h.move(x, y);
        try p.frame();
        // Never back, and never past one that wasn't reached.
        if (p.app.field.caret != ends[seen]) seen += 1;
        try t.expectEqual(ends[seen], p.app.field.caret);
        try t.expectEqual(ends[seen], p.app.field.picked().len);
    }
    try t.expectEqual(letters.len, seen);
    p.h.release(x, y);
    try p.frame();
    try t.expectEqualStrings(p.app.field.text(), p.app.field.picked());
}

test "what was picked opens, whatever answer comes before it does" {
    for ([_][]const app_mod.Row{ forty[0..1], &.{}, forty[7..20], &.{ forty[2], forty[1], forty[0] } }) |later| {
        for ([_]bool{ true, false }) |by_key| {
            var a = app_mod.App.init(t.allocator, "/home/me");
            defer a.deinit();
            // Rows that are gone from memory with the next answer, as the engine's are.
            const path = try t.allocator.dupe(u8, forty[1].path);
            var rows = forty[0..3].*;
            rows[1].path = path;
            _ = a.question();
            a.answered(&rows, &.{});
            a.again();
            _ = a.question();
            if (by_key) {
                a.key(.down);
                a.key(.enter);
            } else a.clicked(1, .show);
            @memset(path, 0xaa);
            t.allocator.free(path);
            a.answered(later, &.{});
            try t.expectEqualStrings(forty[1].path, a.want.?.path());
            try t.expectEqual(forty[1].kind, a.want.?.kind);
            try t.expectEqual(@as(app_mod.How, if (by_key) .open else .show), a.want.?.how);
        }
    }
}

fn titles(rows: []const Row, buf: []u8) []const u8 {
    var n: usize = 0;
    for (rows) |r| {
        @memcpy(buf[n..][0..r.title.len], r.title);
        buf[n + r.title.len] = ' ';
        n += r.title.len + 1;
    }
    return buf[0..n];
}

test "what was copied stands below the first few, in sight, and never takes the place of the picked row" {
    var w: Window = undefined;
    var p = try w.open(nothing);
    defer w.deinit();
    const a = p.app;
    const two = [_]Row{ .{ .kind = .copied, .path = "/copied/1", .title = "c1" }, .{ .kind = .copied, .path = "/copied/2", .title = "c2" } };
    const apps = [_]Row{ .{ .kind = .app, .path = "/a", .title = "a" }, .{ .kind = .thing, .path = "/b", .title = "b" } };
    var b: [800]u8 = undefined;
    a.answered(forty[0..5], &two);
    try t.expectEqualStrings("file0 file1 file2 c1 c2 file3 file4 ", titles(a.rows, &b));
    a.answered(&(apps ++ forty[0..5].*), &two);
    try t.expectEqualStrings("a b file0 file1 file2 c1 c2 file3 file4 ", titles(a.rows, &b));
    a.answered(&(apps ++ apps ++ apps ++ apps), &two);
    try t.expectEqualStrings("a b a b a b c1 c2 a b ", titles(a.rows, &b));
    a.answered(forty[0..1], two[0..1]);
    try t.expectEqualStrings("file0 c1 ", titles(a.rows, &b));
    a.answered(&.{}, &two);
    try t.expectEqualStrings("c1 c2 ", titles(a.rows, &b));
    a.answered(&forty, &two);
    try t.expectEqual(42, a.rows.len);
    // It comes after all else, and the one that was picked stays picked.
    a.answered(&forty, &.{});
    for (0..4) |_| try p.key(.down);
    a.late(&two);
    try t.expectEqualStrings("file4", a.rows[a.pick].title);
    a.late(&.{});
    try t.expectEqualStrings("file4", a.rows[a.pick].title);
    // Enter on it asks for it, by its number.
    a.late(&two);
    a.pick = 3;
    a.current = true;
    try p.key(.enter);
    try t.expectEqual(.copied, a.want.?.kind);
    try t.expectEqualStrings("/copied/1", a.want.?.path());
}

/// Whoever keeps what was copied, pretended.
const Keeper = struct {
    fake: dbus.testing.FakeBus = .{},
    c: copies.Copies,

    fn start(k: *Keeper) !void {
        k.* = .{ .c = .init(t.allocator, .{ .block = &.{} }) };
        const b = try dbus.conn.Buffers.alloc(t.allocator, .{ .in = 32 << 10, .out = 32 << 10, .scratch = 16 << 10 });
        try k.fake.start(&k.c.conn, b);
        k.c.buffers = b;
    }
    fn stop(k: *Keeper) void {
        if (k.fake.fd >= 0) zui.os.sys.close(k.fake.fd);
        k.c.deinit();
    }
    fn hear(k: *Keeper, member: []const u8) !zui.dbus.wire.Message {
        try k.c.conn.flush();
        const m = try k.fake.receive();
        try t.expect(m.is(copies.interface, member));
        // Nobody is started for this.
        try t.expectEqual(2, m.flags & 2);
        return m;
    }
    fn ids(k: *Keeper, m: *const zui.dbus.wire.Message, all: []const []const u8) !void {
        var w = k.fake.replyFrom(":1.9", m, "as");
        const a = w.beginArray(4);
        for (all) |id| w.string(id);
        w.endArray(a);
        k.fake.send(&w);
    }
    fn words(k: *Keeper, m: *const zui.dbus.wire.Message, n: usize) !void {
        var w = k.fake.replyFrom(":1.9", m, "aa{sv}");
        const a = w.beginArray(4);
        for (0..n) |i| {
            const one = w.beginArray(8);
            w.entry("id", "s", if (i == 0) @as([]const u8, "12") else "5");
            w.entry("description", "s", @as([]const u8, "unused"));
            w.entry("name", "s", if (i == 0) @as([]const u8, "the red mouse") else "mouse");
            w.entry("x-time", "x", @as(i64, 77));
            w.endArray(one);
        }
        w.endArray(a);
        k.fake.send(&w);
    }
    fn take(k: *Keeper) !bool {
        var fds = [_]std.os.linux.pollfd{k.c.conn.pollfd()};
        try zui.os.sys.poll(&fds, std.time.ns_per_s);
        return k.c.take(fds[0].revents);
    }
};

test "what was copied is asked for by its words, and pasted by its number" {
    var k: Keeper = undefined;
    try k.start();
    defer k.stop();
    k.c.ask("m");
    try t.expect(!k.c.waits());
    k.c.ask("red  mouse ");
    var m = try k.hear("GetInitialResultSet");
    var r = m.body();
    const end = try r.arrayEnd(4);
    try t.expectEqualStrings("red", try r.string());
    try t.expectEqualStrings("mouse", try r.string());
    try t.expectEqual(end, r.pos);
    try k.ids(&m, &.{ "12", "5", "4" });
    try t.expect(!try k.take() and k.c.waits());
    m = try k.hear("GetResultMetas");
    try k.words(&m, 2);
    try t.expect(try k.take() and !k.c.waits());
    try t.expectEqual(2, k.c.rows.len);
    try t.expectEqualStrings("/copied/12", k.c.rows[0].path);
    try t.expectEqualStrings("the red mouse", k.c.rows[0].title);
    try t.expectEqual(77, k.c.rows[0].time);

    // Typed on before the answer: the old one counts no more.
    k.c.ask("mou");
    m = try k.hear("GetInitialResultSet");
    k.c.ask("mouth");
    try k.ids(&m, &.{"12"});
    try t.expect(!try k.take() and k.c.waits());
    m = try k.hear("GetInitialResultSet");
    try k.ids(&m, &.{});
    try t.expect(try k.take());
    try t.expectEqual(0, k.c.rows.len);

    try t.expect(k.c.choose("/copied/12"));
    m = try k.hear("ActivateResult");
    r = m.body();
    try t.expectEqualStrings("12", try r.string());
}

test "nobody keeps what was copied, or says nonsense, or goes: Search goes on without" {
    for (0..3) |how| {
        var k: Keeper = undefined;
        try k.start();
        defer k.stop();
        k.c.ask("mouse");
        const m = try k.hear("GetInitialResultSet");
        switch (how) {
            0 => k.fake.failWith(&m, dbus.bus.errors.service_unknown, "no"),
            1 => {
                var w = k.fake.replyFrom(":1.9", &m, "u");
                w.uint32(3);
                k.fake.send(&w);
            },
            else => {
                zui.os.sys.close(k.fake.fd);
                k.fake.fd = -1;
            },
        }
        try t.expect(try k.take());
        try t.expect(k.c.off and !k.c.waits() and k.c.fd() == null);
        k.c.ask("mouse again");
        try t.expect(!k.c.waits() and k.c.rows.len == 0);
        try t.expect(!k.c.choose("/copied/12"));
    }
}
