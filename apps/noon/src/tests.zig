//! The window pressed and typed in, as a person would.

const std = @import("std");
const zui = @import("zui");
const scenes = @import("scenes.zig");
const app_mod = @import("app.zig");
const state_mod = @import("state.zig");
const fonts_mod = @import("fonts.zig");

const t = std.testing;
const Play = scenes.Play;
const ms = zui.motion.ms;

const Window = struct {
    h: zui.ui.testing.Harness,
    app: app_mod.App,
    fonts: zui.text.Fonts,

    fn open(w: *Window, scene: scenes.Scene) !Play {
        w.fonts = fonts_mod.forTests();
        try scenes.play(t.allocator, scene, &w.h, &w.fonts, &w.app);
        return .{ .h = &w.h, .app = &w.app };
    }
    fn deinit(w: *Window) void {
        w.h.deinit();
        w.app.deinit();
    }
};

fn alarms(p: *Play) []const @import("alarm.zig").Alarm {
    return p.app.state().alarms.all();
}

/// Clicks `name` with the number `n` after it.
fn click(p: *Play, name: []const u8, n: u64) !void {
    var b: [40]u8 = undefined;
    try p.click(try std.fmt.bufPrint(&b, "{s}{x}", .{ name, n }));
}
/// A press and a release at a place, whatever is there.
fn poke(p: *Play, x: f32, y: f32) !void {
    p.h.move(x, y);
    try p.frame();
    p.h.press(x, y);
    try p.frame();
    p.h.release(x, y);
    try p.frame();
    try p.frame();
}

test "an alarm is made, named, given days, switched and deleted" {
    var w: Window = undefined;
    var p = try w.open(.{ .name = "", .page = .alarms, .empty = true });
    defer w.deinit();
    try t.expectEqual(0, alarms(&p).len);
    try p.click("new0");
    try t.expectEqual(1, alarms(&p).len);
    try t.expect(p.app.rings_changed);
    const id = alarms(&p)[0].id;
    try p.type_("645p");
    try t.expectEqual(18, alarms(&p)[0].hour);
    try t.expectEqual(45, alarms(&p)[0].min);
    // Up turns the picked part; a second press on the half does too.
    try p.key(.up);
    try t.expectEqual(6, alarms(&p)[0].hour);
    try click(&p, "half", id);
    try t.expectEqual(18, alarms(&p)[0].hour);
    try click(&p, "min", id);
    try p.key(.down);
    try t.expectEqual(44, alarms(&p)[0].min);
    try click(&p, "name", id);
    try p.type_("Swim");
    try t.expectEqualStrings("Swim", alarms(&p)[0].name.slice());
    try click(&p, "day", 1);
    try click(&p, "day", 6);
    try click(&p, "day", 1);
    try t.expectEqual(0b1000000, alarms(&p)[0].days);
    p.app.rings_changed = false;
    try p.click("done0");
    try t.expect(p.app.edit == null);
    try click(&p, "switch", id);
    try t.expect(!alarms(&p)[0].on);
    try t.expect(p.app.rings_changed);
    try p.wait(300);
    try t.expect(p.app.next() == null);
    // Its time opens it as "Change" does, and closes it again.
    try click(&p, "time", id);
    try t.expect(p.app.edit != null);
    try click(&p, "time", id);
    try t.expect(p.app.edit == null);
    try click(&p, "change", id);
    // Whoever sets a time wants it to ring.
    try p.type_("7");
    try t.expect(alarms(&p)[0].on);
    try p.click("delete0");
    try t.expectEqual(0, alarms(&p).len);
    try t.expect(p.app.edit == null);
}

test "the list is full at last, and a new alarm is always in sight" {
    var w: Window = undefined;
    var p = try w.open(.{ .name = "", .page = .alarms, .empty = true, .size = .{ 480, 420 } });
    defer w.deinit();
    for (0..state_mod.max_alarms) |i| {
        p.scrollTo(0);
        try p.frame();
        try p.click("new0");
        try t.expectEqual(i + 1, alarms(&p).len);
        // The window draws again at once while something asks for it.
        while (p.h.ui.needs) try p.frame();
        _ = try p.h.handle("done0");
    }
    try p.key(.escape);
    p.scrollTo(0);
    try p.frame();
    // The button is off now.
    try t.expectError(error.NotFound, p.h.handle("new0"));
    try t.expectEqual(state_mod.max_alarms, alarms(&p).len);
}

test "a page glides with the wheel and the keys, stands under a menu, and rests" {
    var w: Window = undefined;
    var p = try w.open(.{ .name = "", .page = .alarms, .size = .{ 480, 420 } });
    defer w.deinit();
    for (0..6) |_| {
        p.scrollTo(0);
        try p.frame();
        try p.click("new0");
        while (p.h.ui.needs) try p.frame();
    }
    const s = p.app.scrolls.getPtr(.alarms);
    // A new one is in sight.
    try t.expect(s.most > 300);
    try t.expectApproxEqAbs(s.most, s.offset, 0.5);
    // Closed, it takes less room.
    try p.key(.escape);
    while (p.h.ui.needs) try p.frame();
    try t.expectApproxEqAbs(s.most, s.offset, 0.5);
    const end = s.offset;
    p.h.move(200, 200);
    p.h.wheel(-1);
    try p.wait(30);
    try t.expect(s.offset < end and s.offset > end - 60);
    try p.wait(500);
    try t.expectApproxEqAbs(end - 60, s.offset, 1);
    try p.key(.home);
    try p.wait(600);
    try t.expectEqual(0, s.offset);
    try p.key(.page_down);
    try p.wait(600);
    try t.expectEqual(300, s.offset);
    try p.click("Options");
    p.h.move(200, 300);
    p.h.wheel(-2);
    try p.wait(500);
    try t.expectEqual(300, s.offset);
    try t.expect(!p.h.ui.animating);
}

test "cities are found, added by key and by pointer, and removed" {
    var w: Window = undefined;
    var p = try w.open(.{ .name = "" });
    defer w.deinit();
    const before = p.app.places.items.len;
    try p.click("add0");
    try p.type_("berlin");
    try p.key(.enter);
    try t.expectEqual(before + 1, p.app.places.items.len);
    try t.expectEqualStrings("Berlin", p.app.places.items[before].city.name);
    try t.expect(p.app.menu == null);
    // It isn't offered twice.
    try p.click("add0");
    try p.type_("berlin");
    for (p.app.found[0..p.app.found_n]) |c| try t.expect(!std.mem.eql(u8, c.name, "Berlin") or c.id != 2950159);
    try p.key(.escape);
    try p.click("add0");
    try p.click("found1");
    try t.expectEqual(before + 2, p.app.places.items.len);
    try click(&p, "remove", p.app.places.items[before].city.id);
    try t.expectEqual(before + 1, p.app.places.items.len);
}

/// A key as the keyboard gives it, `letters` being what it types.
fn press(p: *Play, key: zui.input.Key, letters: []const u8, mods: zui.input.Mods) !void {
    var k: zui.input.KeyEvent = .{ .key = key, .state = .pressed, .mods = mods };
    @memcpy(k.text_buf[0..letters.len], letters);
    k.text_len = @intCast(letters.len);
    p.app.fieldKey(p.app.field().?, &k);
    p.h.ui.refresh();
    try p.frame();
}

test "keys in the city's field: what is found follows what is typed, erased and undone" {
    var w: Window = undefined;
    var p = try w.open(.{ .name = "" });
    defer w.deinit();
    try p.click("add0");
    const f = p.app.field().?;
    const offered = p.app.found[0].id;
    try p.type_("sao paulo");
    try t.expectEqualStrings("São Paulo", p.app.found[0].name);
    try press(&p, .backspace, "", .{ .ctrl = true });
    try t.expectEqualStrings("sao ", f.text());
    try press(&p, .z, "", .{ .ctrl = true });
    try t.expectEqualStrings("sao paulo", f.text());
    try press(&p, .a, "", .{ .ctrl = true });
    try press(&p, .p, "p", .{});
    try t.expectEqualStrings("p", f.text());
    // Moving and selecting leaves the picked city picked.
    try p.key(.down);
    try press(&p, .left, "", .{});
    try press(&p, .right, "", .{ .shift = true });
    try t.expectEqualStrings("p", f.picked());
    try press(&p, .home, "", .{});
    try press(&p, .end, "", .{});
    try t.expectEqual(1, p.app.pick);
    // Something else is found: the first of it.
    try press(&p, .home, "", .{});
    try press(&p, .delete, "", .{});
    try t.expectEqual(0, p.app.pick);
    try t.expectEqual(offered, p.app.found[0].id);
    // Only blanks and signs are nothing typed.
    try press(&p, .minus, "-", .{});
    try t.expectEqual(offered, p.app.found[0].id);
    try press(&p, .q, "q", .{});
    try press(&p, .q, "qqq", .{});
    try t.expectEqual(0, p.app.found_n);
}

test "a press in a field puts the caret between whole letters" {
    var w: Window = undefined;
    var p = try w.open(.{ .name = "" });
    defer w.deinit();
    try p.click("add0");
    const f = p.app.field().?;
    // Each of these is one letter to a person.
    const letters = [_][]const u8{ "a", "e\u{301}", "\u{1f469}\u{200d}\u{1f469}\u{200d}\u{1f467}", "ö", "b" };
    var ends: [letters.len + 1]usize = undefined;
    ends[0] = 0;
    for (letters, 0..) |l, i| {
        try p.type_(l);
        ends[i + 1] = f.text().len;
    }
    const box = (try p.h.handle("city field")).rect;
    var seen: usize = 0;
    var x = box.x + 20;
    while (x < box.right() - 4) : (x += 1) {
        p.h.move(x, box.y + 17);
        p.h.press(x, box.y + 17);
        try p.frame();
        p.h.release(x, box.y + 17);
        try p.frame();
        // Never back, and never past one that wasn't reached.
        if (f.caret != ends[seen]) seen += 1;
        try t.expectEqual(ends[seen], f.caret);
        try t.expectEqual(0, f.picked().len);
    }
    try t.expectEqual(letters.len, seen);
}

test "a press beside a menu closes it and does nothing else" {
    var w: Window = undefined;
    var p = try w.open(.{ .name = "" });
    defer w.deinit();
    const before = p.app.places.items.len;
    const x = (try p.h.handle("remove4e4185")).center();
    try p.click("Options");
    try t.expect(p.app.menu == .options);
    try poke(&p, x[0] - 300, x[1]);
    try t.expect(p.app.menu == null);
    try t.expectEqual(before, p.app.places.items.len);
    // An option leaves it open, to try the others.
    try p.click("Options");
    try p.click("option3");
    try t.expect(!p.app.isDark());
    try t.expect(p.app.state().warm == .blue);
    try p.click("option7");
    try t.expect(p.app.state().warm == .pink);
    try p.click("optionb");
    try t.expect(!p.app.twelve());
    try t.expect(p.app.menu == .options);
    try p.click("option1");
    try t.expect(p.app.isDark());
}

test "the chosen options have a line in front, and no words move when another is chosen" {
    var w: Window = undefined;
    var p = try w.open(.{ .name = "" });
    defer w.deinit();
    try p.click("Options");
    const rows = [_]u8{ 1, 2, 3, 5, 6, 7, 9, 10, 11 };
    var first: [rows.len][2]f32 = undefined;
    // Each pick, and the three that are chosen after it.
    const picks = [_]struct { u8, [3]u8 }{
        .{ 1, .{ 1, 5, 9 } }, .{ 2, .{ 2, 5, 9 } },   .{ 3, .{ 3, 5, 9 } },
        .{ 7, .{ 3, 7, 9 } }, .{ 11, .{ 3, 7, 11 } }, .{ 10, .{ 3, 7, 10 } },
    };
    for (picks, 0..) |pick, turn| {
        try click(&p, "option", pick[0]);
        for (rows, &first) |n, *at| {
            var b: [40]u8 = undefined;
            const r = (try p.h.handle(try std.fmt.bufPrint(&b, "option{x}", .{n}))).rect;
            var text: ?[2]f32 = null;
            var line = false;
            for (p.h.ui.list.commands.items) |c| switch (c) {
                .text => |x| if (x.x > r.x and x.x < r.right() and x.baseline > r.y and x.baseline < r.bottom()) {
                    // The page's own words lie under the menu; the menu's come last.
                    text = .{ x.x, x.baseline };
                },
                .box => |x| line = line or (x.rect.x == r.x and x.rect.w == 2 and x.rect.y - r.y == r.bottom() - x.rect.bottom()),
                else => {},
            };
            if (turn == 0) at.* = text.?;
            try t.expectEqual(at.*, text.?);
            try t.expectEqual(std.mem.findScalar(u8, &pick[1], n) != null, line);
        }
    }
}

test "the timer: started, paused, given a minute, begun anew, and what it says once time is up" {
    var w: Window = undefined;
    var p = try w.open(.{ .name = "", .page = .timer });
    defer w.deinit();
    const timer = &p.app.store.state.timer;
    try p.click("length5");
    try t.expectEqual(300_000, timer.left);
    try p.click("more0");
    try t.expectEqual(360_000, timer.all);
    try p.click("go0");
    try t.expect(timer.end != 0 and p.app.rings_changed);
    p.h.advance(ms(60_000));
    try p.frame();
    try p.click("less0");
    try t.expect(timer.leftAt(p.app.wall) <= 240_000 and timer.leftAt(p.app.wall) > 239_000);
    try p.click("go0");
    try t.expect(timer.end == 0);
    try p.click("over0");
    try t.expectEqual(360_000, timer.left);
    try p.click("go0");
    p.h.advance(ms(360_001));
    try p.frame();
    try t.expect(timer.due(p.app.wall));
    // Nothing left to start over or to take away.
    try t.expectError(error.NotFound, p.h.handle("over0"));
    try t.expectError(error.NotFound, p.h.handle("less0"));
    try p.click("more0");
    try t.expect(!timer.due(p.app.wall) and timer.leftAt(p.app.wall) > 59_000);
    p.h.advance(ms(60_001));
    try p.frame();
    try p.click("go0");
    try t.expect(timer.end == 0);
    try t.expectEqual(360_000, timer.left);
    // Up to the longest there is, and no further.
    for (0..1500) |_| p.app.stepTimer(true);
    try t.expectEqual(state_mod.Timer.most, timer.all);
    for (0..1500) |_| p.app.stepTimer(false);
    try t.expectEqual(60_000, timer.all);
}

test "the stopwatch keeps its place when it stands, and laps add up" {
    var w: Window = undefined;
    var p = try w.open(.{ .name = "", .page = .stopwatch });
    defer w.deinit();
    const watch = &p.app.store.state.watch;
    try p.key(.space);
    p.h.advance(ms(5_000));
    try p.frame();
    try p.key(.lap);
    p.h.advance(ms(7_000));
    try p.frame();
    try p.click("lap0");
    try t.expectEqual(2, watch.laps.len);
    try p.click("go0");
    const stands = watch.at(p.app.wall);
    p.h.advance(ms(90_000));
    try p.frame();
    try t.expectEqual(stands, watch.at(p.app.wall));
    var sum: i64 = 0;
    for (watch.laps.all()) |l| sum += l;
    try t.expect(sum <= stands and sum > 11_900);
    // Standing, it doesn't draw.
    try p.wait(100);
    try t.expect(!p.h.ui.animating);
    try p.click("lap0");
    try t.expectEqual(0, watch.at(p.app.wall));
    try t.expectEqual(0, watch.laps.len);
}

test "pressing and typing at random breaks nothing, and the file keeps what is there" {
    var w: Window = undefined;
    var p = try w.open(.{ .name = "", .size = .{ 560, 520 } });
    defer w.deinit();
    var prng: std.Random.DefaultPrng = .init(0x6e6f6f6e);
    const r = prng.random();
    const typed = [_][]const u8{ "7", "0", "12", "a", "p", ":", "san", "Ü", "東", " ", "x" };
    for (0..1200) |i| {
        switch (r.uintLessThan(u32, 16)) {
            0...7 => try poke(&p, r.float(f32) * 700 - 20, r.float(f32) * 560 - 20),
            8, 9 => try p.key(r.enumValue(app_mod.Key)),
            10 => try p.type_(typed[r.uintLessThan(usize, typed.len)]),
            11 => {
                p.h.move(r.float(f32) * 560, r.float(f32) * 520);
                if (r.boolean()) p.h.wheel((r.float(f32) - 0.4) * 15) else p.h.swipe((r.float(f32) - 0.4) * 900);
                if (r.boolean()) p.h.lift();
                try p.frame();
            },
            12 => {
                p.h.advance(ms(r.uintLessThan(u64, 400_000)));
                try p.frame();
            },
            13 => {
                // A drag from one place to another.
                p.h.move(r.float(f32) * 560, r.float(f32) * 520);
                p.h.press(r.float(f32) * 560, r.float(f32) * 520);
                try p.frame();
                for (0..3) |_| {
                    p.h.move(r.float(f32) * 560, r.float(f32) * 520);
                    try p.frame();
                }
                p.h.release(1, 1);
                try p.frame();
            },
            14 => p.app.goTo(r.enumValue(app_mod.Page)),
            else => if (i % 8 == 0) {
                try p.h.resize(.{ 480 + r.uintLessThan(u32, 300), 420 + r.uintLessThan(u32, 200) });
                try p.frame();
            },
        }
        if (p.app.edit) |e| try t.expect(p.app.store.state.alarm(e.id) != null);
        try t.expect(p.app.places.items.len == p.app.state().cities.len);
        if (i % 50 != 0) continue;
        var out: std.Io.Writer.Allocating = .init(t.allocator);
        defer out.deinit();
        try p.app.state().write(&out.writer);
        var again: std.Io.Writer.Allocating = .init(t.allocator);
        defer again.deinit();
        try state_mod.State.parse(out.written()).write(&again.writer);
        try t.expectEqualStrings(out.written(), again.written());
    }
}
