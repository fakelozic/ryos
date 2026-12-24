//! The part between pretend apps and real guests.

const std = @import("std");
const line = @import("line");
const tray = @import("tray.zig");
const kept = @import("kept.zig");
const host = @import("host.zig");
const Stage = tray.pretend.Stage;
const Asked = tray.Asked;
const t = std.testing;
const eql = std.mem.eql;

/// Somebody who shows them.
const Guest = struct {
    client: tray.Client,
    arena: std.heap.ArenaAllocator = .init(t.allocator),
    coming: std.ArrayList(tray.Item) = .empty,
    items: []const tray.Item = &.{},
    rounds: usize = 0,
    rows: std.ArrayList(tray.Row) = .empty,
    menu: ?u32 = null,
    menus: usize = 0,
    only_menu: ?u32 = null,
    picture: ?struct { id: u64, px: u16, points: ?[]u32 } = null,

    fn init(s: *Stage) !Guest {
        return .{ .client = try .init(t.allocator, s.env(), "tray") };
    }
    fn deinit(g: *Guest) void {
        g.client.deinit();
        g.arena.deinit();
    }
    /// Everybody has said and heard everything.
    fn hear(g: *Guest, s: *Stage) !void {
        const a = g.arena.allocator();
        // Twice: the part may have said something in its last turn.
        var still: usize = 0;
        while (still < 2) {
            still += 1;
            while (g.client.next(0)) |event| {
                still = 0;
                switch (event) {
                    .began, .ended => {},
                    .said => |said| switch (said) {
                        .item => |i| {
                            var own = i;
                            inline for (.{ "app", "title", "folder", "icon", "alert", "over" }) |n| @field(own, n) = try a.dupe(u8, @field(i, n));
                            try g.coming.append(a, own);
                        },
                        .done => {
                            g.items = try g.coming.toOwnedSlice(a);
                            g.rounds += 1;
                        },
                        .row => |r| {
                            var own = r;
                            own.words = try a.dupe(u8, r.words);
                            if (g.menu != null) g.rows.clearRetainingCapacity();
                            g.menu = null;
                            try g.rows.append(a, own);
                        },
                        .menu => |m| {
                            // No rows came with it.
                            if (g.menu != null) g.rows.clearRetainingCapacity();
                            g.menu = m.item;
                            g.menus += 1;
                        },
                        .only_menu => |m| g.only_menu = m.item,
                        .picture => |q| g.picture = .{ .id = q.id, .px = q.px, .points = tray.pointsOf(a, q.px, q.points) },
                    },
                }
            }
            if (try s.turn()) still = 0;
        }
    }
    fn ask(g: *Guest, s: *Stage, asked: Asked) !void {
        try t.expect(g.client.ask(asked));
        try g.hear(s);
    }
};

test "apps come and go, and whoever asks knows them" {
    const s = try t.allocator.create(Stage);
    defer t.allocator.destroy(s);
    try s.init();
    defer s.deinit();
    var g: Guest = try .init(s);
    defer g.deinit();
    try g.hear(s);
    try t.expect(g.rounds == 1 and g.items.len == 0);
    // By its own name, by a path, by a name on the bus; and twice is once.
    try s.register(":1.30", ":1.30");
    try s.register(":1.30", ":1.30");
    try s.register(":1.31", "/pretend/item");
    s.fake.setOwner("org.kde.StatusNotifierItem-12-1", ":1.32");
    try s.register(":1.99", "org.kde.StatusNotifierItem-12-1");
    // Only under its other name.
    try s.register(":1.33", "/pretend/old");
    try g.hear(s);
    try t.expectEqual(4, g.items.len);
    const slack = g.items[0];
    try t.expect(slack.known and slack.menu and !slack.only_menu and slack.icon_points != 0 and slack.status == .active);
    try t.expectEqualStrings("slack", slack.app);
    try t.expectEqualStrings("A pretend app", slack.title);
    try t.expect(!g.items[1].known);
    try t.expectEqualStrings("pretend", g.items[1].app);
    // They look the same, so their pictures are the same one.
    try t.expectEqual(slack.icon_points, g.items[3].icon_points);

    // Somebody who comes later hears the same.
    var late: Guest = try .init(s);
    try late.hear(s);
    try t.expect(late.items.len == 4 and late.items[0].number == slack.number and late.rounds == 1);
    late.deinit();

    // Its picture, in the size that was asked for.
    try g.ask(s, .{ .picture = .{ .id = slack.icon_points } });
    try t.expect(g.picture.?.id == slack.icon_points and g.picture.?.px == 22);
    try t.expectEqual(0xff18141e, g.picture.?.points.?[22 * 11 + 11]);
    s.told.clearRetainingCapacity();
    try g.ask(s, .{ .size = .{ .item = 40, .row = 20 } });
    try s.expect("");
    try s.wait(100);
    try g.hear(s);
    try t.expect(g.items[0].icon_points != slack.icon_points);
    try g.ask(s, .{ .picture = .{ .id = g.items[0].icon_points } });
    try t.expectEqual(40, g.picture.?.px);
    try t.expectEqual(0xff30141e, g.picture.?.points.?[40 * 20 + 20]);
    // The old one isn't there any more, and nonsense is none.
    try g.ask(s, .{ .picture = .{ .id = slack.icon_points } });
    try t.expect(g.picture.?.px == 0 and g.picture.?.points == null);

    // It says something else, twice at once: it is asked once, and not too soon.
    try s.wait(100);
    s.told.clearRetainingCapacity();
    s.title = "Two are waiting";
    try s.says(":1.30", "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewTitle");
    try s.says(":1.30", "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewTitle");
    try s.expect(":1.30 GetAll org.kde.StatusNotifierItem\n");
    try s.wait(100);
    try s.expect(":1.30 GetAll org.kde.StatusNotifierItem\n");
    try g.hear(s);
    try t.expectEqualStrings("Two are waiting", g.items[0].title);
    try t.expectEqualStrings("A pretend app", g.items[1].title);
    // Nothing new is no news.
    const rounds = g.rounds;
    try s.says(":1.30", "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewIcon");
    try s.wait(100);
    try g.hear(s);
    try t.expectEqual(rounds, g.rounds);

    try s.leaves(":1.31");
    try s.leaves("org.kde.StatusNotifierItem-12-1");
    try g.hear(s);
    try t.expect(g.items.len == 2 and g.items[0].number == slack.number);
    // One that never says anything is never seen, and too many are too many.
    for (0..60) |i| {
        var b: [40]u8 = undefined;
        var c: [20]u8 = undefined;
        try s.register(try std.fmt.bufPrint(&c, ":1.{d}", .{100 + i / 12}), try std.fmt.bufPrint(&b, "/pretend/{d}/dead", .{i}));
    }
    try g.hear(s);
    try t.expect(s.part.items.items.len == tray.most and g.items.len == 2);
    // The list of installed apps is kept only while new ones come.
    try t.expect(s.part.apps != null);
    try s.wait(5000);
    try t.expect(s.part.apps == null);
}

test "what somebody does with one goes to the app" {
    const s = try t.allocator.create(Stage);
    defer t.allocator.destroy(s);
    try s.init();
    defer s.deinit();
    var g: Guest = try .init(s);
    defer g.deinit();
    try s.register(":1.30", ":1.30");
    try s.register(":1.31", "/pretend/item");
    try g.hear(s);
    const one = g.items[0].number;
    const two = g.items[1].number;
    s.told.clearRetainingCapacity();
    try g.ask(s, .{ .activate = .{ .item = one, .x = 12, .y = 1080, .token = "a ticket" } });
    try s.expect(":1.30 ProvideXdgActivationToken a ticket\n:1.30 Activate 12 1080\n");
    try t.expectEqual(null, g.only_menu);
    try g.ask(s, .{ .secondary = .{ .item = one, .x = 1, .y = 2, .token = null } });
    try g.ask(s, .{ .scroll = .{ .item = one, .by = -120 } });
    try s.expect(":1.30 SecondaryActivate 1 2\n:1.30 Scroll -120 vertical\n");
    // One that knows no click.
    try g.ask(s, .{ .activate = .{ .item = two, .x = 0, .y = 0, .token = null } });
    try t.expectEqual(two, g.only_menu.?);
    s.told.clearRetainingCapacity();

    // Its menu: rows, one deeper, and a choice.
    try g.ask(s, .{ .menu = .{ .item = one, .x = 0, .y = 0 } });
    try s.expect(":1.30 Event /pretend/menu 0 opened\n:1.30 AboutToShow /pretend/menu 0\n:1.30 GetLayout /pretend/menu 0 -1\n");
    try t.expect(g.menu.? == one and g.rows.items.len == 3 and g.menus == 1);
    try t.expectEqualDeep(tray.Row{ .id = 1, .parent = 0, .words = "Show" }, g.rows.items[0]);
    try t.expectEqualDeep(tray.Row{ .id = 2, .parent = 0, .words = "More", .sub = true }, g.rows.items[1]);
    try t.expectEqualDeep(tray.Row{ .id = 3, .parent = 2, .words = "Deep" }, g.rows.items[2]);
    try g.ask(s, .{ .under = .{ .item = one, .row = 2 } });
    try s.expect(":1.30 Event /pretend/menu 2 opened\n:1.30 AboutToShow /pretend/menu 2\n");
    // The app changes it meanwhile.
    s.longer = true;
    try s.says(":1.30", "/pretend/menu", "com.canonical.dbusmenu", "LayoutUpdated");
    try s.wait(100);
    try g.hear(s);
    try s.expect(":1.30 GetLayout /pretend/menu 0 -1\n");
    try t.expect(g.menus == 2 and g.rows.items.len == 4);
    // Another guest's word doesn't close it.
    var other: Guest = try .init(s);
    try other.hear(s);
    try other.ask(s, .{ .closed = .{ .item = one } });
    try s.expect("");
    try g.ask(s, .{ .choose = .{ .item = one, .row = 3, .token = "b" } });
    try g.ask(s, .{ .closed = .{ .item = one } });
    try s.expect(":1.30 ProvideXdgActivationToken b\n:1.30 Event /pretend/menu 3 clicked\n:1.30 Event /pretend/menu 0 closed\n");
    // Closed is closed: what the app says of it now is nothing to anybody.
    try s.says(":1.30", "/pretend/menu", "com.canonical.dbusmenu", "LayoutUpdated");
    try s.wait(200);
    try s.expect("");

    // Opening another one closes the first, and so does leaving.
    try other.ask(s, .{ .menu = .{ .item = one, .x = 0, .y = 0 } });
    s.told.clearRetainingCapacity();
    try other.ask(s, .{ .menu = .{ .item = two, .x = 0, .y = 0 } });
    try t.expect(std.mem.startsWith(u8, s.told.items, ":1.30 Event /pretend/menu 0 closed\n:1.31 Event /pretend/menu 0 opened\n"));
    try t.expectEqual(two, other.menu.?);
    s.told.clearRetainingCapacity();
    other.deinit();
    while (try s.turn()) {}
    try s.expect(":1.31 Event /pretend/menu 0 closed\n");
    // The app ends while its menu is open; and then nobody is asked.
    try g.ask(s, .{ .menu = .{ .item = two, .x = 0, .y = 0 } });
    try s.leaves(":1.31");
    s.told.clearRetainingCapacity();
    for ([_]Asked{ .{ .activate = .{ .item = two, .x = 0, .y = 0, .token = null } }, .{ .under = .{ .item = two, .row = 2 } }, .{ .closed = .{ .item = two } }, .{ .menu = .{ .item = 5, .x = 0, .y = 0 } } }) |asked| try g.ask(s, asked);
    try s.expect("");
    try t.expect(s.part.open == null and g.items.len == 1);
}

test "they are there again after the part began anew, under the same numbers" {
    const s = try t.allocator.create(Stage);
    defer t.allocator.destroy(s);
    try s.init();
    defer s.deinit();
    try s.register(":1.30", ":1.30");
    try s.register(":1.31", "/pretend/item");
    // The file isn't written with every one that comes.
    try s.wait(1000);
    var g: Guest = try .init(s);
    defer g.deinit();
    try g.hear(s);
    const before = [2]u32{ g.items[0].number, g.items[1].number };
    s.stop();
    try s.start();
    try t.expectEqual(2, s.part.items.items.len);
    var h: Guest = try .init(s);
    defer h.deinit();
    try h.hear(s);
    try t.expect(h.items.len == 2 and h.items[0].number == before[0] and h.items[1].number == before[1]);
    try t.expectEqualStrings("slack", h.items[0].app);
    // On another bus the same names are others.
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqual(2, kept.itemsOn(a, s.env(), s.part.guid.slice()).len);
    try t.expectEqual(0, kept.itemsOn(a, s.env(), "another").len);

    // The bus lets go of us: they are asked again once it is back, and nobody forgets them.
    s.fake.stop(&s.part.link.conn);
    s.part.lost();
    try h.hear(s);
    try t.expectEqual(0, s.part.items.items.len);
    try t.expectEqual(0, h.items.len);
    try t.expectEqual(2, kept.itemsOn(a, s.env(), s.part.guid.slice()).len);
}

test "every app that ever was here is known, also from before" {
    const s = try t.allocator.create(Stage);
    defer t.allocator.destroy(s);
    try s.init();
    defer s.deinit();
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    s.stop();
    const files = @import("zui").os.private_file;
    const sys = @import("zui").os.sys;
    const state = try sys.Path.join(&.{ s.room.dir.slice(), "state/ryo" });
    try sys.makePath(state.slice(), 0o700);
    // The panel kept them, when it did this.
    try files.replace((try sys.Path.join(&.{ state.slice(), "heard.zon" })).slice(), ".{ .notify = .{\"x\"}, .tray = .{ \"steam\", \"slack\" } }");
    try s.start();
    try s.register(":1.30", ":1.30");
    try t.expectEqual(2, kept.heardBefore(a, s.env()).len);
    try s.register(":1.31", "/pretend/item");
    const all = kept.heardBefore(a, s.env());
    try t.expectEqual(3, all.len);
    for ([_][]const u8{ "steam", "slack", "pretend" }, all) |x, y| try t.expectEqualStrings(x, y);
    // One that nobody can read is as none.
    try files.replace((try sys.Path.join(&.{ state.slice(), "tray.zon" })).slice(), ".{ .heard = 7");
    try t.expectEqual(2, kept.heardBefore(a, s.env()).len);
    s.stop();
    try s.start();
}

test "one that registers all the time is told to stop, and nobody waits for it" {
    const s = try t.allocator.create(Stage);
    defer t.allocator.destroy(s);
    try s.init();
    defer s.deinit();
    var b: [40]u8 = undefined;
    var refused: usize = 0;
    for (0..100) |i| refused += @intFromBool((try s.call(":1.50", host.watcher_name, "RegisterStatusNotifierItem", "s", .{try std.fmt.bufPrint(&b, "/pretend/{d}/dead", .{i})})).kind == .failure);
    // Eight of one, and no more; and forty are too many at once, whatever they are.
    try t.expectEqual(92, refused);
    try t.expectEqual(8, s.part.items.items.len);
    const m = try s.call(":1.51", "org.freedesktop.DBus.Properties", "Get", "ss", .{ @as([]const u8, host.watcher_name), @as([]const u8, "IsStatusNotifierHostRegistered") });
    var r = m.body();
    try t.expectEqualStrings("b", try r.variant());
    try t.expect(try r.boolean());
}

const watch = host.watcher_name;

test "what isn't a place on the bus is refused, whoever says so" {
    const s = try t.allocator.create(Stage);
    defer t.allocator.destroy(s);
    try s.init();
    defer s.deinit();
    for ([_][]const u8{ ":1.5 x", ":1", ":", ":1234", ":1.", ":1..2", ":1.5\n", ":1.5/a b", ":1.5//" }) |given|
        try t.expectEqual(.failure, (try s.call(":1.50", watch, "RegisterStatusNotifierItem", "s", .{given})).kind);
    try t.expectEqual(0, s.part.items.items.len);
    try s.register(":1.30", ":1.30");
    s.stop();
    // From a file too, and then the good ones in it still count.
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const good = kept.itemsOn(arena.allocator(), s.env(), s.part.guid.slice());
    try t.expectEqual(1, good.len);
    try kept.keepItems(t.allocator, s.env(), s.part.guid.slice(), &.{ .{ ":1.5 x", "/a", "" }, good[0] });
    try s.start();
    var g: Guest = try .init(s);
    defer g.deinit();
    try g.hear(s);
    try s.wait(5000);
    try g.hear(s);
    try t.expect(g.items.len == 1 and s.part.items.items.len == 1);
}

test "places others take and never use are there for an app that comes" {
    const s = try t.allocator.create(Stage);
    defer t.allocator.destroy(s);
    try s.init();
    defer s.deinit();
    var g: Guest = try .init(s);
    defer g.deinit();
    var b: [60]u8 = undefined;
    var from: [20]u8 = undefined;
    // Four take eight each, and one of them under the name of the app that comes.
    for (0..4) |k| for (0..8) |i| {
        const given = try std.fmt.bufPrint(&b, "{s}/pretend/{d}/{d}/dead", .{ if (k == 0) ":1.30" else "", k, i });
        try t.expectEqual(.reply, (try s.call(try std.fmt.bufPrint(&from, ":1.6{d}", .{k}), watch, "RegisterStatusNotifierItem", "s", .{given})).kind);
    };
    try t.expectEqual(tray.most, s.part.items.items.len);
    try s.register(":1.30", ":1.30");
    try g.hear(s);
    try t.expectEqual(1, g.items.len);
    // And they don't have them for ever.
    for (0..8) |_| try s.wait(10_100);
    try t.expectEqual(1, s.part.items.items.len);
}

test "clicks on an app that hangs cost the others nothing" {
    const s = try t.allocator.create(Stage);
    defer t.allocator.destroy(s);
    try s.init();
    defer s.deinit();
    var g: Guest = try .init(s);
    defer g.deinit();
    try s.register(":1.30", ":1.30");
    try s.register(":1.31", ":1.31");
    try g.hear(s);
    const hung = g.items[0].number;
    try g.ask(s, .{ .menu = .{ .item = hung, .x = 0, .y = 0 } });
    s.mute = true;
    for (0..200) |i| {
        try t.expect(g.client.ask(Asked{ .activate = .{ .item = hung, .x = 0, .y = 0, .token = null } }));
        try t.expect(g.client.ask(Asked{ .under = .{ .item = hung, .row = @intCast(i) } }));
        try g.hear(s);
    }
    try t.expect(s.part.pending.len() < 10);
    s.mute = false;
    s.title = "Still here";
    try s.says(":1.31", "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewTitle");
    try s.wait(1000);
    try g.hear(s);
    try t.expect(eql(u8, g.items[1].title, s.title) and !eql(u8, g.items[0].title, s.title));
}

test "an app takes its menu away, or puts it elsewhere, while it opens and while it is open" {
    const s = try t.allocator.create(Stage);
    defer t.allocator.destroy(s);
    try s.init();
    defer s.deinit();
    var g: Guest = try .init(s);
    defer g.deinit();
    try s.register(":1.30", ":1.30");
    try g.hear(s);
    const open: Asked = .{ .menu = .{ .item = g.items[0].number, .x = 0, .y = 0 } };
    for ([_]bool{ true, false }) |before_it_came| {
        s.menu = "/pretend/menu";
        try s.says(":1.30", "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewIcon");
        try s.wait(1000);
        try g.hear(s);
        const had = g.menus;
        if (before_it_came) try t.expect(g.client.ask(open)) else {
            try g.ask(s, open);
            try t.expect(g.menus == had + 1 and g.rows.items.len == 3);
        }
        s.menu = "";
        s.told.clearRetainingCapacity();
        for (0..3) |_| {
            try s.says(":1.30", "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewIcon");
            try s.says(":1.30", "/pretend/menu", "com.canonical.dbusmenu", "LayoutUpdated");
            try s.wait(1000);
        }
        try g.hear(s);
        // It has no rows any more, so it is closed, and nobody asks for them nowhere.
        try t.expect(g.menu != null and g.rows.items.len == 0 and s.part.open == null);
        try t.expect(!g.items[0].menu);
        try g.ask(s, open);
        try t.expect(std.mem.endsWith(u8, s.told.items, ":1.30 ContextMenu 0 0\n"));
    }
    // To another place: it is asked for there.
    s.menu = "/pretend/menu";
    try s.says(":1.30", "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewIcon");
    try s.wait(1000);
    try g.hear(s);
    try g.ask(s, open);
    s.menu = "/pretend/other";
    s.longer = true;
    s.told.clearRetainingCapacity();
    try s.says(":1.30", "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewIcon");
    try s.wait(1000);
    try g.hear(s);
    try t.expect(g.rows.items.len == 4 and std.mem.endsWith(u8, s.told.items, ":1.30 GetLayout /pretend/other 0 -1\n"));
}

test "an answer that never comes is asked for again" {
    const s = try t.allocator.create(Stage);
    defer t.allocator.destroy(s);
    try s.init();
    defer s.deinit();
    var g: Guest = try .init(s);
    defer g.deinit();
    try s.register(":1.30", ":1.30");
    try g.hear(s);
    const open: Asked = .{ .menu = .{ .item = g.items[0].number, .x = 0, .y = 0 } };
    s.mute = true;
    try s.says(":1.30", "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewTitle");
    try s.wait(1000);
    try g.ask(s, open);
    s.mute = false;
    s.title = "Awake again";
    try s.says(":1.30", "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewTitle");
    try s.wait(8000);
    try g.ask(s, open);
    try t.expect(g.menus == 0 and !eql(u8, g.items[0].title, s.title));
    try s.wait(3000);
    try g.hear(s);
    try t.expectEqualStrings(s.title, g.items[0].title);
    // What was given up isn't waited for: only the two answers about its menu are.
    try t.expectEqual(2, s.part.pending.len());
    try g.ask(s, open);
    try t.expect(g.menus == 1 and g.rows.items.len == 3);
    // The same for a menu that is open.
    s.mute = true;
    try s.says(":1.30", "/pretend/menu", "com.canonical.dbusmenu", "LayoutUpdated");
    try s.wait(1000);
    s.mute = false;
    s.longer = true;
    try s.says(":1.30", "/pretend/menu", "com.canonical.dbusmenu", "LayoutUpdated");
    try s.wait(1000);
    try g.hear(s);
    try t.expectEqual(3, g.rows.items.len);
    try s.wait(10_000);
    try g.hear(s);
    try t.expectEqual(4, g.rows.items.len);
    // What was given up isn't waited for.
    try t.expect(s.part.pending.len() <= 1);
}

test "nobody answers for another app" {
    const s = try t.allocator.create(Stage);
    defer t.allocator.destroy(s);
    try s.init();
    defer s.deinit();
    var g: Guest = try .init(s);
    defer g.deinit();
    try s.register(":1.30", ":1.30");
    try g.hear(s);
    try t.expectEqual(0, s.part.pending.len());
    s.mute = true;
    try s.says(":1.30", "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewTitle");
    try s.wait(1000);
    try s.forge("Type your password here");
    try g.hear(s);
    try t.expectEqualStrings(s.title, g.items[0].title);
    // The app itself is asked once more.
    s.mute = false;
    s.title = "The right one";
    try s.wait(1000);
    try g.hear(s);
    try t.expectEqualStrings(s.title, g.items[0].title);
}

test "one that hasn't said who it is can't be clicked on, and the bus may break" {
    const s = try t.allocator.create(Stage);
    defer t.allocator.destroy(s);
    try s.init();
    defer s.deinit();
    var g: Guest = try .init(s);
    defer g.deinit();
    try s.register(":1.31", "/pretend/dead");
    try g.hear(s);
    const silent = s.part.items.items[0].number;
    s.told.clearRetainingCapacity();
    for ([_]Asked{ .{ .menu = .{ .item = silent, .x = 0, .y = 0 } }, .{ .activate = .{ .item = silent, .x = 0, .y = 0, .token = null } }, .{ .scroll = .{ .item = silent, .by = 1 } } }) |q| try g.ask(s, q);
    try s.expect("");
    // Those that are there are written down, and asked for again when the bus is back.
    try s.register(":1.30", ":1.30");
    // Written, and long enough ago that it would be again.
    for (0..2) |_| try s.wait(2000);
    try s.cut();
    try s.wait(2000);
    try g.hear(s);
    try t.expectEqual(1, g.items.len);
}

test "random bytes in what apps say of themselves" {
    const s = try t.allocator.create(Stage);
    defer t.allocator.destroy(s);
    try s.init();
    defer s.deinit();
    s.side = 20;
    var g: Guest = try .init(s);
    defer g.deinit();
    try s.register(":1.30", ":1.30");
    try g.hear(s);
    var menus: usize = 0;
    // Each from the beginning: what is spoiled once may stay so for long.
    for (0..12) |n| {
        const seed = @as(u64, t.random_seed) + n;
        errdefer std.debug.print("seed {d}\n", .{seed});
        var random: std.Random.DefaultPrng = .init(seed);
        s.spoils = random.random();
        g.menus = 0;
        for (0..60) |i| {
            try s.says(":1.30", "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewIcon");
            try s.says(":1.30", "/pretend/menu", "com.canonical.dbusmenu", "LayoutUpdated");
            try s.wait(100);
            if (g.items.len > 0) {
                if (i % 5 == 0) try g.ask(s, .{ .menu = .{ .item = g.items[0].number, .x = 0, .y = 0 } });
                try g.ask(s, .{ .picture = .{ .id = g.items[0].icon_points } });
            } else try g.hear(s);
            s.told.clearRetainingCapacity();
        }
        menus += g.menus;
        // Now it says things right, and all of it is right again.
        s.spoils = null;
        try s.says(":1.30", "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewIcon");
        try s.wait(1000);
        try g.hear(s);
        try t.expectEqual(1, g.items.len);
        try t.expectEqualStrings(s.title, g.items[0].title);
        try t.expect(g.items[0].menu and g.items[0].icon_points != 0);
        try g.ask(s, .{ .closed = .{ .item = g.items[0].number } });
        try g.ask(s, .{ .menu = .{ .item = g.items[0].number, .x = 0, .y = 0 } });
        try t.expect(g.rows.items.len == 3 and eql(u8, g.rows.items[0].words, "Show"));
    }
    // Most of them were good enough to be seen.
    try t.expect(menus > 60);
}

test "guests hear nothing before those from last time have spoken, but not for ever" {
    const s = try t.allocator.create(Stage);
    defer t.allocator.destroy(s);
    try s.init();
    defer s.deinit();
    try s.register(":1.30", ":1.30");
    try s.register(":1.31", "/pretend/dead");
    try s.wait(1000);
    s.stop();
    try s.start();
    var g: Guest = try .init(s);
    defer g.deinit();
    try g.hear(s);
    try t.expectEqual(0, g.rounds);
    try s.wait(1000);
    try g.hear(s);
    try t.expect(g.rounds == 1 and g.items.len == 1);
}
