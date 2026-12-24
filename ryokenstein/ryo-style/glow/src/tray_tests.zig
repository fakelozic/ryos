//! Apps in the background, from the bus to what somebody sees and presses, and back: the real part is between them,
//! and only the apps, the bus and the hands are pretend.

const std = @import("std");
const zui = @import("zui");
const part = @import("tray");
const scenes = @import("scenes.zig");
const fonts_mod = @import("fonts.zig");
const prefs = @import("prefs.zig");
const App = @import("app.zig").App;
const t = std.testing;
const ms = std.time.ns_per_ms;

const Stage = struct {
    fonts: zui.text.Fonts,
    app: App,
    p: scenes.Play,
    /// The apps, the bus and the part.
    there: part.pretend.Stage,
    line: part.Client,

    fn init(choices: prefs.Prefs) !*Stage {
        const s = try t.allocator.create(Stage);
        errdefer t.allocator.destroy(s);
        s.fonts = fonts_mod.forTests();
        try scenes.begin(&s.p, &s.app, t.allocator, .{ .name = "", .choices = choices }, &s.fonts, null);
        errdefer scenes.finish(&s.p);
        try s.there.init();
        errdefer s.there.deinit();
        s.line = try .init(t.allocator, s.there.env(), "tray");
        s.app.tray.line = &s.line;
        try s.turn();
        return s;
    }
    fn deinit(s: *Stage) void {
        s.line.deinit();
        s.app.tray.line = null;
        s.there.deinit();
        scenes.finish(&s.p);
        t.allocator.destroy(s);
    }
    /// Everybody does what there is to do, until all are still.
    fn turn(s: *Stage) !void {
        var still: usize = 0;
        while (still < 2) {
            still += 1;
            s.there.now = s.p.now;
            s.app.time = s.p.now;
            if (try s.there.turn()) still = 0;
            s.app.tray.take(&s.app);
            _ = s.app.tray.due(&s.app);
            try s.p.frame();
        }
    }
    fn wait(s: *Stage, far: u64) !void {
        try s.p.wait(far);
        try s.turn();
    }
    fn click(s: *Stage, c: [2]f32) !void {
        try s.p.click(c);
        try s.turn();
    }
};

test "coming, their click, their menu, going" {
    const s = try Stage.init(.{ .panel = .{ .side = .bottom }, .tray = .{ .keep = &.{"slack"} } });
    defer s.deinit();
    const p = &s.p;
    const tray = &s.app.tray;
    const there = &s.there;
    try there.register(":1.30", ":1.30");
    try there.register(":1.31", "/pretend/item");
    there.fake.setOwner("org.kde.StatusNotifierItem-12-1", ":1.32");
    try there.register(":1.99", "org.kde.StatusNotifierItem-12-1");
    try there.register(":1.33", "/pretend/old");
    try s.turn();
    try t.expectEqual(4, tray.items.items.len);
    try t.expectEqualStrings("slack", tray.items.items[0].is.app);
    // Its picture, as large as the panel needs it, and once for all who look the same.
    const px = s.app.pixels(22);
    const one = tray.image(tray.items.items[0].is.icon_points).?;
    try t.expect(one.width == px and one.pixels.len == px * px and tray.points.items.len == 1);
    try t.expectEqual(1, tray.count(&s.app, true));
    try t.expectEqual(3, tray.count(&s.app, false));
    there.told.clearRetainingCapacity();
    // Left, middle, and the wheel.
    const number = tray.items.items[0].is.number;
    const slack = try p.whereN(.bar, "kept", number);
    const middle: i32 = @intFromFloat(@round(s.app.bar.middleOfTray(&s.app, number)));
    try s.click(slack);
    var buf: [200]u8 = undefined;
    try there.expect(try std.fmt.bufPrint(&buf, ":1.30 Activate {d} 1080\n", .{middle}));
    @import("hands.zig").middle(&s.app, .bar, slack[0], 10);
    try s.turn();
    try there.expect(try std.fmt.bufPrint(&buf, ":1.30 SecondaryActivate {d} 1080\n", .{@as(i32, @intFromFloat(@round(slack[0])))}));
    try p.wheel(slack[0], slack[1], -1);
    try s.turn();
    try there.expect(":1.30 Scroll 120 vertical\n");
    // Its menu, one row deep and back, then a row.
    try p.secondary(slack[0], slack[1]);
    try s.turn();
    try t.expect(s.app.menu != null and tray.menu != null);
    there.told.clearRetainingCapacity();
    try s.click(try p.whereN(.menu, "item", 1));
    try there.expect(":1.30 Event /pretend/menu 2 opened\n:1.30 AboutToShow /pretend/menu 2\n");
    try t.expect(tray.menu.?.deep == 1 and s.app.menu != null);
    try p.key(.escape);
    try t.expect(tray.menu.?.deep == 0 and s.app.menu != null);
    try s.click(try p.whereN(.menu, "item", 1));
    there.told.clearRetainingCapacity();
    try s.click(try p.whereN(.menu, "item", 1));
    try there.expect(":1.30 Event /pretend/menu 3 clicked\n:1.30 Event /pretend/menu 0 closed\n");
    try t.expect(s.app.menu == null and tray.menu == null);
    // The same one again while it is open: it is still open then.
    try p.secondary(slack[0], slack[1]);
    try s.turn();
    try p.secondary(slack[0], slack[1]);
    try s.turn();
    try t.expect(s.app.menu != null and tray.menu != null and there.part.open != null);
    try p.key(.escape);
    try s.turn();
    try t.expect(there.part.open == null);
    // Behind the arrow; one that knows no click opens its menu.
    try s.click(try p.where(.bar, "more"));
    try p.wait(100);
    try s.click(try p.whereN(.pop, "background", tray.items.items[1].is.number));
    try t.expect(s.app.menu != null and s.app.menu.?.tray == tray.items.items[1].is.number);
    // It ends while its menu is open.
    try there.leaves(":1.31");
    try s.turn();
    try t.expect(s.app.menu == null and tray.menu == null and tray.items.items.len == 3);
    try there.leaves("org.kde.StatusNotifierItem-12-1");
    try there.leaves(":1.33");
    try s.wait(200);
    try t.expect(tray.items.items.len == 1 and s.app.open == .none);
    try t.expect(std.meta.isError(p.sheets.get(.bar).?.h.handle("more")));
}

test "an app takes its open menu away, and nothing empty is left on the screen" {
    const s = try Stage.init(.{ .tray = .{ .keep = &.{"slack"} } });
    defer s.deinit();
    try s.there.register(":1.30", ":1.30");
    try s.turn();
    const c = try s.p.whereN(.bar, "kept", s.app.tray.items.items[0].is.number);
    try s.p.secondary(c[0], c[1]);
    try s.turn();
    try t.expect(s.app.menu != null and s.app.tray.menu != null);
    s.there.menu = "";
    try s.there.says(":1.30", "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewIcon");
    try s.wait(200);
    try t.expect(s.app.menu == null and s.app.tray.menu == null and s.app.tray.items.items.len == 1);
}

test "a menu that comes too late doesn't open" {
    const s = try Stage.init(.{ .tray = .{ .keep = &.{"slack"} } });
    defer s.deinit();
    try s.there.register(":1.30", ":1.30");
    try s.turn();
    const number = s.app.tray.items.items[0].is.number;
    @import("tray.zig").menuOf(&s.app, s.app.tray.items.items[0], 5, null);
    s.p.now += 2100 * ms;
    try s.turn();
    try t.expect(s.app.menu == null and s.app.tray.menu == null and s.app.tray.wanted == null);
    // And the app knows.
    try t.expect(s.there.part.open == null and s.app.tray.find(number) != null);
}

test "the part breaks: nothing moves on the panel, and all works again" {
    const s = try Stage.init(.{ .tray = .{ .keep = &.{"slack"} } });
    defer s.deinit();
    const tray = &s.app.tray;
    try s.there.register(":1.30", ":1.30");
    try s.there.register(":1.31", "/pretend/item");
    try s.wait(1000);
    const number = tray.items.items[0].is.number;
    const slack = try s.p.whereN(.bar, "kept", number);
    try s.p.secondary(slack[0], slack[1]);
    try s.turn();
    try t.expect(s.app.menu != null);
    s.there.stop();
    s.app.tray.take(&s.app);
    // Its icons stay, its menu doesn't.
    try t.expect(tray.items.items.len == 2 and s.app.menu == null and tray.menu == null);
    s.p.now += 900 * ms;
    s.there.now = s.p.now;
    try s.there.begins();
    var seen: usize = 2;
    for (0..60) |_| {
        _ = try s.there.turn();
        s.p.now += 10 * ms;
        s.app.time = s.p.now;
        s.there.now = s.p.now;
        tray.take(&s.app);
        seen = @min(seen, tray.items.items.len);
    }
    try t.expect(seen == 2 and tray.until == null and tray.items.items[0].is.number == number);
    try s.turn();
    s.there.told.clearRetainingCapacity();
    try s.click(try s.p.whereN(.bar, "kept", number));
    try t.expect(std.mem.startsWith(u8, s.there.told.items, ":1.30 Activate "));
    // It breaks for good.
    s.there.stop();
    tray.take(&s.app);
    try s.p.wait(2900);
    s.app.time = s.p.now;
    tray.take(&s.app);
    try t.expectEqual(2, tray.items.items.len);
    try s.p.wait(200);
    s.app.time = s.p.now;
    tray.take(&s.app);
    try t.expect(tray.items.items.len == 0 and tray.points.items.len == 0);
    try s.p.frame();
    try s.there.start();
}
