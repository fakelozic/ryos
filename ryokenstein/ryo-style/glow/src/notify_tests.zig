//! Messages and background apps, from an app on the bus to what somebody sees and presses, and back. The
//! bus is a pretend one, and so are the hands.

const std = @import("std");
const zui = @import("zui");
const scenes = @import("scenes.zig");
const kit = @import("kit.zig");
const notify = @import("notify.zig");
const file = @import("notify_file.zig");
const portal = @import("notify_portal.zig");
const tray_bus = @import("tray_bus.zig");
const tray_menu = @import("tray_menu.zig");
const fonts_mod = @import("fonts.zig");
const prefs = @import("prefs.zig");
const look = @import("look.zig");
const App = @import("app.zig").App;
const bus_mod = @import("notify_bus.zig");
const Bus = bus_mod.Bus;
const wire = zui.dbus.wire;
const FakeBus = zui.dbus.testing.FakeBus;
const sys = zui.os.sys;
const second = std.time.ns_per_s;
const t = std.testing;
const eql = std.mem.eql;

const Stage = struct {
    fonts: zui.text.Fonts,
    app: App,
    p: scenes.Play,
    bus: Bus,
    fake: FakeBus,
    /// What apps were told, one line each.
    told: std.ArrayList(u8),
    /// The last answer to a call, and its error.
    answer: [4096]u8,
    answer_len: usize,
    turns: u32,
    /// Only every so many turns are drawn, in a flood.
    draws: u32,

    fn init(choices: prefs.Prefs) !*Stage {
        const s = try t.allocator.create(Stage);
        errdefer t.allocator.destroy(s);
        s.fonts = fonts_mod.forTests();
        s.told = .empty;
        s.answer_len = 0;
        s.turns = 0;
        s.draws = 1;
        try scenes.begin(&s.p, &s.app, t.allocator, .{ .name = "", .choices = choices }, &s.fonts, null);
        errdefer scenes.finish(&s.p);
        s.bus.init(t.allocator, s.app.env);
        s.bus.app = &s.app;
        s.bus.quiet_log = true;
        try s.bus.prepare();
        s.fake = .{};
        try s.fake.start(&s.bus.conn, .{ .in = s.bus.in, .out = s.bus.out, .scratch = s.bus.scratch });
        s.bus.works = true;
        s.bus.begin();
        try s.turn();
        return s;
    }
    fn deinit(s: *Stage) void {
        s.fake.stop(&s.bus.conn);
        s.bus.works = false;
        s.bus.deinit();
        scenes.finish(&s.p);
        s.told.deinit(t.allocator);
        t.allocator.destroy(s);
    }

    /// Everybody does what there is to do, until all are still.
    fn turn(s: *Stage) !void {
        s.turns += 1;
        s.app.time = s.p.now;
        for (0..20) |_| {
            var still = true;
            while (try s.fake.pending()) {
                still = false;
                const m = try s.fake.receive();
                if (eql(u8, m.member, "GetConnectionUnixProcessID")) s.fake.failWith(&m, "org.freedesktop.DBus.Error.UnixProcessIdUnknown", "no") else if (!s.fake.serveBus(&m)) try s.heard(&m);
            }
            var fds = [_]std.os.linux.pollfd{s.bus.conn.pollfd()};
            try sys.poll(&fds, 0);
            if (fds[0].revents != 0) still = false;
            try s.bus.conn.pump(fds[0].revents);
            try s.bus.take(sys.monoNs() + second);
            if (s.turns % s.draws == 0) try s.p.frame();
            _ = s.bus.due();
            try s.bus.conn.flush();
            if (still and !try s.fake.pending()) return;
        }
    }
    /// A long time in which nothing moves: few pictures of it.
    fn rest(s: *Stage, ms: u64) !void {
        for (0..ms / 500) |_| {
            s.p.now += 500 * std.time.ns_per_ms;
            try s.p.frame();
        }
        try s.p.wait(200);
    }
    fn wait(s: *Stage, ms: u64) !void {
        try s.p.wait(ms);
        try s.turn();
    }

    /// The app hears something.
    fn heard(s: *Stage, m: *const wire.Message) !void {
        const g = t.allocator;
        if (m.kind == .reply or m.kind == .failure) {
            s.answer_len = @min(m.data.len, s.answer.len);
            @memcpy(s.answer[0..s.answer_len], m.data[0..s.answer_len]);
            return;
        }
        if (m.kind == .signal and m.destination.len == 0 and !eql(u8, m.path, portal.path)) return;
        try s.told.print(g, "{s} {s}", .{ m.destination, m.member });
        if (m.kind == .call and std.mem.startsWith(u8, m.path, "/pretend")) try s.told.print(g, " {s}", .{m.path});
        var r = m.body();
        var sig = m.signature;
        while (sig.len > 0) {
            const n = wire.singleLength(sig);
            if (n != 1) break;
            switch (sig[0]) {
                's', 'o' => try s.told.print(g, " {s}", .{try r.string()}),
                'u' => try s.told.print(g, " {d}", .{try r.uint32()}),
                'i' => try s.told.print(g, " {d}", .{try r.int32()}),
                else => break,
            }
            sig = sig[1..];
        }
        try s.told.append(g, '\n');
        if (m.kind == .call) try s.app_(m);
    }
    /// What the pretend apps in the background answer.
    fn app_(s: *Stage, m: *const wire.Message) !void {
        if (!m.wantsReply()) return;
        const f = &s.fake;
        if (eql(u8, m.member, "GetAll")) {
            if (std.mem.endsWith(u8, m.path, "/dead")) return;
            var r = m.body();
            const which = try r.string();
            if (std.mem.endsWith(u8, m.path, "/old") != std.mem.startsWith(u8, which, "org.freedesktop")) return f.failFrom(m.destination, m, "org.freedesktop.DBus.Error.InvalidArgs", "not that one");
            var w = f.replyFrom(m.destination, m, "a{sv}");
            const a = w.beginArray(8);
            w.entry("Id", "s", @as([]const u8, if (eql(u8, m.destination, ":1.30")) "slack" else "pretend"));
            w.entry("Title", "s", @as([]const u8, "A pretend app"));
            w.entry("Status", "s", @as([]const u8, "Active"));
            w.entry("ItemIsMenu", "b", false);
            w.entry("Menu", "o", @as([]const u8, "/pretend/menu"));
            w.beginStruct();
            w.string("IconPixmap");
            w.variant("a(iiay)");
            const list = w.beginArray(8);
            for ([_]i32{ 16, 24, 48 }) |side| {
                w.beginStruct();
                w.int32(side);
                w.int32(side);
                const bytes = w.beginArray(1);
                for (0..@intCast(side * side)) |_| w.raw(&.{ 255, @intCast(side), 20, 30 });
                w.endArray(bytes);
            }
            w.endArray(list);
            w.endArray(a);
            return f.send(&w);
        }
        if (eql(u8, m.member, "GetLayout")) {
            var w = f.replyFrom(m.destination, m, "u(ia{sv}av)");
            w.uint32(1);
            const F = struct {
                fn one(q: *wire.Writer) void {
                    tray_menu.put(q, 1, &.{.{ "label", .{ .s = "_Show" } }}, &.{});
                }
                fn two(q: *wire.Writer) void {
                    tray_menu.put(q, 2, &.{ .{ "label", .{ .s = "More" } }, .{ "children-display", .{ .s = "submenu" } } }, &.{three});
                }
                fn three(q: *wire.Writer) void {
                    tray_menu.put(q, 3, &.{.{ "label", .{ .s = "Deep" } }}, &.{});
                }
            };
            tray_menu.put(&w, 0, &.{}, &.{ F.one, F.two });
            return f.send(&w);
        }
        if (eql(u8, m.member, "Activate") and eql(u8, m.destination, ":1.31")) return f.failFrom(m.destination, m, "org.freedesktop.DBus.Error.UnknownMethod", "none");
        if (eql(u8, m.member, "AboutToShow")) {
            var w = f.replyFrom(m.destination, m, "b");
            w.boolean(false);
            return f.send(&w);
        }
        var w = f.replyFrom(m.destination, m, "");
        f.send(&w);
    }
    fn expect(s: *Stage, words: []const u8) !void {
        try t.expectEqualStrings(words, s.told.items);
        s.told.clearRetainingCapacity();
    }
    fn reply(s: *Stage) !wire.Message {
        return wire.parse(s.answer[0..s.answer_len]);
    }

    const Sent = struct {
        from: []const u8 = ":1.20",
        name: []const u8 = "Pretend",
        replaces: u32 = 0,
        icon: []const u8 = "",
        title: []const u8 = "Hello",
        body: []const u8 = "",
        actions: []const []const u8 = &.{},
        hint: []const u8 = "",
        urgency: ?u8 = null,
        transient: bool = false,
        resident: bool = false,
        expire: i32 = -1,
        picture: ?[6]i32 = null,
        picture_bytes: usize = 0,
    };
    /// An app sends one. Gives back the number it gets, or an error.
    fn send(s: *Stage, q: Sent) !u32 {
        try s.post(q);
        try s.turn();
        const m = try s.reply();
        if (m.kind == .failure) return error.Refused;
        var r = m.body();
        return r.uint32();
    }
    fn post(s: *Stage, q: Sent) !void {
        var serial: u32 = 0;
        var w = s.fake.callFrom(q.from, bus_mod.path, bus_mod.name, "Notify", "susssasa{sv}i", &serial);
        w.string(q.name);
        w.uint32(q.replaces);
        w.string(q.icon);
        w.string(q.title);
        w.string(q.body);
        const a = w.beginArray(4);
        for (q.actions) |x| w.string(x);
        w.endArray(a);
        const h = w.beginArray(8);
        if (q.hint.len > 0) w.entry("desktop-entry", "s", q.hint);
        if (q.urgency) |u| w.entry("urgency", "y", u);
        if (q.transient) w.entry("transient", "b", true);
        if (q.resident) w.entry("resident", "b", true);
        if (q.picture) |i| {
            w.beginStruct();
            w.string("image-data");
            w.variant("(iiibiiay)");
            w.beginStruct();
            for (i[0..3]) |v| w.int32(v);
            w.boolean(i[3] != 0);
            for (i[4..6]) |v| w.int32(v);
            const bytes = w.beginArray(1);
            for (0..q.picture_bytes) |k| w.byte(@truncate(k));
            w.endArray(bytes);
        }
        w.endArray(h);
        w.int32(q.expire);
        s.fake.send(&w);
    }
    fn call(s: *Stage, from: []const u8, path: []const u8, interface: []const u8, member: []const u8, comptime signature: []const u8, args: anytype) !wire.Message {
        var serial: u32 = 0;
        var w = s.fake.callFrom(from, path, interface, member, signature, &serial);
        inline for (0..args.len) |k| w.value(signature[k .. k + 1], args[k]);
        // What only some calls carry at the end: hints, always none here.
        if (comptime std.mem.endsWith(u8, signature, "a{sv}")) w.endArray(w.beginArray(8));
        s.fake.send(&w);
        s.answer_len = 0;
        try s.turn();
        return s.reply();
    }
    fn leaves(s: *Stage, unique: []const u8) !void {
        var w = s.fake.signal("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameOwnerChanged", "sss");
        w.string(unique);
        w.string(unique);
        w.string("");
        s.fake.send(&w);
        try s.turn();
    }
    fn card(s: *Stage, id: u32) ![2]f32 {
        const i = s.app.notes.deckOf(id) orelse return error.NotShown;
        return s.p.whereN(kinds[i], "card", id);
    }
    fn click(s: *Stage, c: [2]f32) !void {
        try s.p.click(c);
        try s.turn();
    }
};
const kinds = [_]@import("view.zig").Kind{ .deck_a, .deck_b, .deck_c };

test "a message comes, is shown, is clicked at, and its app hears of it" {
    const s = try Stage.init(.{});
    defer s.deinit();
    const n = &s.app.notes;
    const got = try s.call(":1.20", bus_mod.path, bus_mod.name, "GetServerInformation", "", .{});
    try t.expectEqualStrings("ssss", got.signature);
    const a = try s.send(.{ .title = "One", .body = "<b>two</b> & 3", .hint = "slack", .actions = &.{ "default", "Open", "later", "Later" } });
    try t.expect(a > 0 and n.all.items.len == 1);
    try t.expectEqualStrings("Slack", n.find(a).?.name);
    try t.expectEqualStrings("two & 3", n.find(a).?.body.text);
    try t.expectEqual(1, n.unreadOf("slack"));
    try s.wait(400);
    // A button of it.
    try s.click(try s.p.whereN(.deck_a, "action", 1));
    try s.expect(":1.20 ActionInvoked 1 later\n:1.20 NotificationClosed 1 2\n");
    try t.expect(n.all.items.len == 0 and n.shown == 0);
    // The message itself. Its app brings its window; if not, we do.
    const b = try s.send(.{ .hint = "firefox", .actions = &.{ "default", "" } });
    try s.wait(300);
    try s.click(try s.card(b));
    try s.expect(":1.20 ActionInvoked 2 default\n:1.20 NotificationClosed 2 2\n");
    try t.expect(s.app.desk.asked.what != .raise);
    try s.wait(700);
    // That one is in front already.
    try t.expect(s.app.desk.asked.what != .raise);
    const c = try s.send(.{ .hint = "folio", .actions = &.{ "default", "" } });
    try s.wait(300);
    try s.click(try s.card(c));
    try s.wait(700);
    try t.expectEqual(.raise, s.app.desk.asked.what);
    s.told.clearRetainingCapacity();
    // Without anything of its own a click only brings the window.
    s.app.desk.asked = .{};
    const d = try s.send(.{ .hint = "folio.desktop" });
    try s.wait(300);
    try s.click(try s.card(d));
    try s.expect(":1.20 NotificationClosed 4 2\n");
    try t.expectEqual(.raise, s.app.desk.asked.what);
    // One that stays after a button.
    const e = try s.send(.{ .resident = true, .actions = &.{ "x", "Next" } });
    try s.wait(300);
    try s.click(try s.p.whereN(kinds[n.deckOf(e).?], "action", 1));
    try s.expect(":1.20 ActionInvoked 5 x\n");
    try t.expect(n.find(e) != null);
}

test "taking the place of another, being closed, and running out" {
    const s = try Stage.init(.{});
    defer s.deinit();
    const n = &s.app.notes;
    const a = try s.send(.{ .title = "10 %" });
    try t.expectEqual(a, try s.send(.{ .title = "20 %", .replaces = a }));
    try t.expect(n.all.items.len == 1 and n.shown == 1);
    try t.expectEqualStrings("20 %", n.find(a).?.title.text);
    // Another program can't write over it.
    try t.expect(a != try s.send(.{ .name = "Other", .replaces = a }));
    try t.expectEqual(2, n.all.items.len);
    // One that is gone by its number: the number stays.
    n.clear(&s.app);
    try s.turn();
    s.told.clearRetainingCapacity();
    try t.expectEqual(77, try s.send(.{ .replaces = 77 }));
    _ = try s.call(":1.20", bus_mod.path, bus_mod.name, "CloseNotification", "u", .{@as(u32, 77)});
    try s.expect(":1.20 NotificationClosed 77 3\n");
    try t.expect(n.all.items.len == 0 and n.shown == 0);
    // Its time is over: it is in the list, and the app isn't told that it is gone. One for the moment is.
    const b = try s.send(.{ .title = "stays" });
    const c = try s.send(.{ .name = "Other", .transient = true, .expire = 1500 });
    try s.wait(1700);
    try t.expect(n.find(c) == null and n.shown == 1);
    try s.rest(5000);
    try s.turn();
    try t.expect(n.find(b) != null and n.shown == 0);
    var buf: [60]u8 = undefined;
    try s.expect(try std.fmt.bufPrint(&buf, ":1.20 NotificationClosed {d} 1\n", .{c}));
    // Urgent ones, and those that ask for it, wait for somebody.
    _ = try s.send(.{ .title = "Fire", .urgency = 2 });
    _ = try s.send(.{ .name = "Other", .expire = 0 });
    try s.rest(12_000);
    try t.expectEqual(2, n.shown);
}

test "an answer from the edge of the screen" {
    const s = try Stage.init(.{});
    defer s.deinit();
    const p = &s.p;
    const n = &s.app.notes;
    const a = try s.send(.{ .hint = "slack", .title = "Sam", .actions = &.{ "default", "", "inline-reply", "Reply" } });
    try s.wait(300);
    // It has no keys before somebody wants to write.
    try p.type_("no");
    try t.expectEqual(0, n.deck(n.deckOf(a).?).?.field.text().len);
    const k = kinds[n.deckOf(a).?];
    try s.click(try p.where(k, "field"));
    try p.type_("On my way ");
    // While somebody writes it stays, and a new one of the same app gets a place of its own.
    try p.move(300, 300);
    try s.rest(9000);
    try t.expect(n.deckOf(a) != null);
    const b = try s.send(.{ .hint = "slack", .title = "Maya" });
    try t.expect(n.deckOf(a) != n.deckOf(b));
    try p.key(.enter);
    try s.turn();
    try s.expect(":1.20 NotificationReplied 1 On my way\n:1.20 NotificationClosed 1 2\n");
    try t.expect(n.find(a) == null and n.find(b) != null and n.typing == null);
    // Escape leaves the field and nothing else; an empty answer isn't sent.
    const c = try s.send(.{ .hint = "tape", .actions = &.{ "inline-reply", "" } });
    try s.wait(300);
    try s.click(try p.where(kinds[n.deckOf(c).?], "field"));
    try t.expect(n.typing != null);
    try p.key(.enter);
    try t.expect(n.find(c) != null);
    try p.key(.escape);
    try t.expect(n.typing == null and n.deckOf(c) != null);
}

test "messages of one app lie on a pile that opens under the mouse" {
    // At the panel's side, or where the user wants them.
    for ([_]struct { prefs.Side, @TypeOf((prefs.Prefs{}).notify.place), bool, f32 }{
        .{ .dock, null, false, look.gap + look.thin },
        .{ .dock, .bottom_right, true, look.gap },
        .{ .bottom, null, true, look.gap + look.high },
        .{ .bottom, .top_right, false, look.gap },
        .{ .top, null, false, look.gap + look.high },
        .{ .top, .bottom_right, true, look.gap },
    }) |q| {
        const choices: prefs.Prefs = .{ .panel = .{ .side = q[0] }, .notify = .{ .place = q[1] } };
        const low = q[2];
        const edge = q[3];
        const s = try Stage.init(choices);
        defer s.deinit();
        const p = &s.p;
        const n = &s.app.notes;
        for ([_][]const u8{ "One", "Two", "Three" }) |w| {
            _ = try s.send(.{ .hint = "slack", .title = w, .actions = &.{ "inline-reply", "" } });
            try p.wait(50);
        }
        try p.wait(300);
        try t.expect(n.shown == 1 and n.decks[0].len == 3);
        const d = &n.decks[0];
        const shut = d.seen.h;
        const at = try s.card(3);
        try p.move(at[0], at[1]);
        try p.wait(300);
        try t.expect(d.seen.h > shut + 100);
        const box = s.p.sheets.get(.deck_a).?.place;
        const far = if (low) s.app.screen[1] - @as(f32, @floatFromInt(box.at[1] + @as(i32, @intCast(box.size[1])))) else @as(f32, @floatFromInt(box.at[1]));
        try t.expectEqual(edge, far + look.margin);
        // The newest stays where it was.
        try t.expectEqual(at, try s.card(3));
        // It doesn't run out while the mouse is there.
        try s.rest(15_000);
        try t.expectEqual(1, n.shown);
        try p.move(300, 300);
        try p.wait(300);
        try t.expectEqual(shut, d.seen.h);
        try p.wait(1900);
        try t.expectEqual(1, n.shown);
        try p.wait(400);
        try t.expectEqual(0, n.shown);
        try t.expectEqual(3, n.all.items.len);
        // Another app has a place of its own, and the newest is at the edge.
        const a = try s.send(.{ .hint = "slack" });
        const b = try s.send(.{ .hint = "org.telegram.desktop" });
        try p.wait(300);
        const ya = (try s.card(a))[1];
        const yb = (try s.card(b))[1];
        try t.expect(if (low) yb > ya else yb < ya);
        // Never more than three.
        _ = try s.send(.{ .hint = "tape" });
        _ = try s.send(.{ .hint = "lull" });
        try p.frame();
        try t.expect(n.shown == 3 and n.deckOf(a) == null);
        // The cross only takes it off the screen.
        try p.wait(300);
        const c = n.order[0];
        try s.click(try p.where(kinds[c], "bye"));
        try t.expect(n.shown == 2 and n.all.items.len == 7);
        // The bell takes them all.
        try s.click(try p.where(.bar, "bell"));
        try t.expect(n.shown == 0 and !n.dot);
        _ = try s.send(.{ .hint = "slack" });
        try t.expect(n.shown == 0 and !n.dot and n.all.items.len == 8);
    }
}

test "the list: groups, one open, none, one gone, all gone" {
    const s = try Stage.init(.{ .panel = .{ .side = .bottom } });
    defer s.deinit();
    const p = &s.p;
    const n = &s.app.notes;
    for ([_][]const u8{ "slack", "org.telegram.desktop", "slack", "slack", "com.discordapp.Discord", "slack" }) |id| _ = try s.send(.{ .hint = id, .title = "x", .body = "y" });
    try s.click(try p.where(.bar, "bell"));
    try p.wait(300);
    const shut = n.card.h;
    const slack = kit.hash("slack");
    try t.expectError(error.NotFound, p.sheets.get(.pop).?.h.handle("message3"));
    try p.click(try p.whereN(.pop, "fold", slack));
    try p.wait(300);
    try t.expect(n.card.h > shut + 100);
    _ = try p.whereN(.pop, "message", 3);
    try p.click(try p.whereN(.pop, "fold", slack));
    try p.wait(300);
    try t.expectEqual(shut, n.card.h);
    // Without groups there are only rows.
    try p.click(try p.where(.pop, "grouped"));
    try p.wait(300);
    try t.expect(!s.app.choices().notify.group);
    for (1..7) |i| _ = try p.whereN(.pop, "message", i);
    try s.click(try p.whereN(.pop, "remove", 2));
    try t.expect(n.find(2) == null and s.app.open == .bell);
    try p.click(try p.where(.pop, "grouped"));
    try p.wait(300);
    try s.click(try p.whereN(.pop, "remove all", slack));
    try t.expectEqual(1, n.all.items.len);
    // A click on one goes to its app, and closes the list.
    try s.click(try p.whereN(.pop, "message", 5));
    try t.expect(s.app.open == .none and n.all.items.len == 0);
    try t.expect(std.mem.startsWith(u8, s.app.did.slice(), "message com.discordapp"));
    _ = try s.send(.{ .hint = "slack" });
    try s.click(try p.where(.bar, "bell"));
    s.told.clearRetainingCapacity();
    try s.click(try p.where(.pop, "clear"));
    try s.expect(":1.20 NotificationClosed 7 2\n");
    try p.key(.escape);
    try t.expectEqual(.none, s.app.open);
    // The gear.
    try p.click(try p.where(.bar, "bell"));
    try p.click(try p.where(.pop, "settings"));
    try t.expectEqualStrings("settings bell", s.app.did.slice());
    try p.secondary(500, 1060);
    try p.click(try p.whereN(.menu, "item", 1));
    try t.expectEqualStrings("settings panel", s.app.did.slice());
}

test "quiet: chosen, asked for, for one app, and under a film" {
    const s = try Stage.init(.{ .notify = .{ .muted = &.{"tape"} } });
    defer s.deinit();
    const n = &s.app.notes;
    _ = try s.send(.{ .hint = "tape" });
    try t.expect(n.shown == 0 and n.all.items.len == 1 and n.dot);
    // An app that shows a film.
    const m = try s.call(":1.40", bus_mod.path, bus_mod.name, "Inhibit", "ssa{sv}", .{ @as([]const u8, "vlc"), @as([]const u8, "a film") });
    var r = m.body();
    const number = try r.uint32();
    _ = try s.send(.{ .hint = "slack" });
    try t.expectEqual(0, n.shown);
    // Somebody else can't end that.
    _ = try s.call(":1.41", bus_mod.path, bus_mod.name, "UnInhibit", "u", .{number});
    try t.expect(n.hushed(&s.app));
    try s.leaves(":1.40");
    try t.expect(!n.hushed(&s.app));
    try s.click(try s.p.where(.bar, "bell"));
    try s.click(try s.p.where(.pop, "quiet"));
    try t.expect(s.app.choices().notify.quiet and n.hushed(&s.app));
    try s.click(try s.p.where(.pop, "quiet"));
    try s.p.key(.escape);
    // Something fills the screen: only what is urgent shows.
    try s.app.desk.take(9, 0, @bitCast(@as(u32, 1 | 8)), "vlc", "film");
    if (s.app.desk.covered()) {
        _ = try s.send(.{ .hint = "slack" });
        try t.expectEqual(0, n.shown);
        _ = try s.send(.{ .hint = "slack", .urgency = 2 });
        try t.expectEqual(1, n.shown);
    } else return error.NotCovered;
}

test "messages through the portal" {
    const s = try Stage.init(.{});
    defer s.deinit();
    const n = &s.app.notes;
    // An app that has a name on the bus is asked itself, for any other the portal hears of it.
    for ([_][3][]const u8{
        .{ "com.discordapp.Discord", "Discord", "com.discordapp.Discord ActivateAction open\n" },
        .{ "slack", "Slack", " ActionInvoked slack mine app.open\n" },
    }) |c| {
        var serial: u32 = 0;
        var w = s.fake.callFrom(":1.50", portal.path, "org.freedesktop.impl.portal.Notification", "AddNotification", "ssa{sv}", &serial);
        w.string(c[0]);
        w.string("mine");
        const a = w.beginArray(8);
        w.entry("title", "s", @as([]const u8, "Hello"));
        w.entry("body", "s", @as([]const u8, "a <b>b"));
        w.entry("default-action", "s", @as([]const u8, "app.open"));
        w.entry("default-action-target", "s", @as([]const u8, "here"));
        w.endArray(a);
        s.fake.send(&w);
        try s.turn();
        try t.expectEqual(1, n.all.items.len);
        const q = n.all.items[0];
        try t.expectEqualStrings(c[1], q.name);
        // Here nothing is a mark.
        try t.expectEqualStrings("a <b>b", q.body.text);
        try s.wait(300);
        try s.click(try s.card(q.id));
        try s.expect(c[2]);
        // It takes back one that wasn't clicked.
        w = s.fake.callFrom(":1.50", portal.path, "org.freedesktop.impl.portal.Notification", "AddNotification", "ssa{sv}", &serial);
        w.string(c[0]);
        w.string("mine");
        w.endArray(w.beginArray(8));
        s.fake.send(&w);
        try s.turn();
        try t.expectEqual(1, n.all.items.len);
        _ = try s.call(":1.50", portal.path, "org.freedesktop.impl.portal.Notification", "RemoveNotification", "ss", .{ c[0], @as([]const u8, "mine") });
        try t.expectEqual(0, n.all.items.len);
        s.told.clearRetainingCapacity();
    }
}

test "apps hear whether it is dark or light" {
    const s = try Stage.init(.{});
    defer s.deinit();
    const its = "org.freedesktop.impl.portal.Settings";
    const space = "org.freedesktop.appearance";
    var m = try s.call(":1.50", portal.path, its, "Read", "ss", .{ @as([]const u8, space), @as([]const u8, "color-scheme") });
    var r = m.body();
    try t.expectEqualStrings("u", try r.variant());
    try t.expectEqual(1, try r.uint32());
    m = try s.call(":1.50", portal.path, its, "Read", "ss", .{ @as([]const u8, "org.kde"), @as([]const u8, "color-scheme") });
    try t.expectEqual(.failure, m.kind);
    for ([_][]const []const u8{ &.{}, &.{"org.freedesktop.*"}, &.{ "org.kde", space }, &.{"org.kde"} }, [_]bool{ true, true, true, false }) |spaces, known| {
        var serial: u32 = 0;
        var w = s.fake.callFrom(":1.50", portal.path, its, "ReadAll", "as", &serial);
        w.value("as", spaces);
        s.fake.send(&w);
        try s.turn();
        m = try s.reply();
        r = m.body();
        try t.expectEqual(known, try r.arrayEnd(8) > r.pos);
    }
    s.told.clearRetainingCapacity();
    // Another colour is no news about dark and light.
    var c = s.app.choices().*;
    c.color = .mint;
    s.app.store.now = c;
    s.app.dress();
    try s.turn();
    try s.expect(" SettingChanged org.freedesktop.appearance accent-color\n");
    c.mode = .light;
    s.app.store.now = c;
    s.app.dress();
    s.told.clearRetainingCapacity();
    try s.turn();
    try t.expect(std.mem.startsWith(u8, s.told.items, " SettingChanged org.freedesktop.appearance color-scheme\n"));
    // Fonts, by the names GNOME gave them.
    const gnome = "org.gnome.desktop.interface";
    m = try s.call(":1.50", portal.path, its, "Read", "ss", .{ @as([]const u8, gnome), @as([]const u8, "font-name") });
    r = m.body();
    try t.expectEqualStrings("s", try r.variant());
    try t.expectEqualStrings("Inter 11", try r.string());
    // Each lies in its own drawer.
    m = try s.call(":1.50", portal.path, its, "Read", "ss", .{ @as([]const u8, space), @as([]const u8, "font-name") });
    try t.expectEqual(.failure, m.kind);
    c.text = .{ .mono = "Hack", .size = .large };
    s.app.store.now = c;
    s.app.dress();
    defer @import("kit.zig").setLarger(1);
    s.told.clearRetainingCapacity();
    try s.turn();
    try s.expect(" SettingChanged org.gnome.desktop.interface monospace-font-name\n SettingChanged org.gnome.desktop.interface text-scaling-factor\n");
    m = try s.call(":1.50", portal.path, its, "Read", "ss", .{ @as([]const u8, gnome), @as([]const u8, "text-scaling-factor") });
    r = m.body();
    try t.expectEqualStrings("d", try r.variant());
    try t.expectApproxEqAbs(1.1429, try r.double(), 0.001);
    s.told.clearRetainingCapacity();
    try s.turn();
    try t.expectEqualStrings("", s.told.items);
}

test "a flood, and things that make no sense" {
    const s = try Stage.init(.{});
    defer s.deinit();
    const n = &s.app.notes;
    var refused: usize = 0;
    s.draws = 50;
    for (0..400) |i| {
        if (s.send(.{ .title = "again", .from = if (i % 4 == 0) ":1.21" else ":1.20" })) |_| {} else |_| refused += 1;
    }
    try t.expect(refused > 300 and n.all.items.len < 100);
    // It is over, and they may send again.
    try s.rest(2000);
    _ = try s.send(.{ .title = "fine" });
    try s.rest(20_000);
    s.draws = 1;
    // Never more than are kept, and the app with the most loses.
    const one = try s.send(.{ .from = ":1.60", .name = "Quiet one" });
    s.draws = 50;
    for (0..130) |_| {
        s.p.now += 150 * std.time.ns_per_ms;
        _ = try s.send(.{});
    }
    s.draws = 1;
    try t.expect(n.all.items.len == notify.most and n.find(one) != null);
    // Pictures that lie about themselves.
    try s.rest(20_000);
    for ([_]struct { [6]i32, usize, bool }{
        .{ .{ 4, 4, 16, 1, 8, 4 }, 64, true },
        .{ .{ 4, 4, 12, 0, 8, 3 }, 48, true },
        .{ .{ 4, 4, 16, 1, 8, 4 }, 10, false },
        .{ .{ 0, 4, 16, 1, 8, 4 }, 64, false },
        .{ .{ -4, -4, -16, 1, 8, 4 }, 64, false },
        .{ .{ std.math.maxInt(i32), std.math.maxInt(i32), std.math.maxInt(i32), 1, 8, 4 }, 64, false },
        .{ .{ 4, 4, 1, 1, 8, 4 }, 64, false },
        .{ .{ 4, 4, 16, 1, 16, 4 }, 64, false },
        .{ .{ 4, 4, 16, 1, 8, 9 }, 64, false },
        .{ .{ 1, 1000, 4, 1, 8, 4 }, 4000, true },
    }) |c| {
        const id = try s.send(.{ .picture = c[0], .picture_bytes = c[1] });
        try t.expectEqual(c[2], n.find(id).?.picture != null);
        try s.p.wait(200);
    }
    // The wrong kinds of things.
    const m = try s.call(":1.20", bus_mod.path, bus_mod.name, "Notify", "s", .{@as([]const u8, "x")});
    try t.expectEqualStrings("org.freedesktop.DBus.Error.InvalidArgs", m.error_name);
    // Long, empty and broken words.
    const long: [20_000]u8 = @splat('w');
    try s.rest(5000);
    for ([_]Stage.Sent{ .{ .title = &long, .body = &long, .name = &long }, .{ .title = "", .body = "", .name = "" }, .{ .title = "\n\n", .body = "<<<<b>&&&#x;&#99999999;</a></b>" }, .{ .hint = "../../etc/passwd", .icon = "../../x", .actions = &.{ "a", "b", "c" } }, .{ .icon = "file:///%zz%", .actions = &.{""} } }) |q| {
        _ = try s.send(q);
        try s.p.wait(300);
    }
    try s.click(try s.p.where(.bar, "bell"));
    try s.wait(300);
}

test "random bytes in a message of the right kind" {
    const s = try Stage.init(.{});
    defer s.deinit();
    var random: std.Random.DefaultPrng = .init(t.random_seed);
    errdefer std.debug.print("seed {d}\n", .{t.random_seed});
    const r = random.random();
    s.draws = 50;
    for (0..1500) |i| {
        // A good message with a few bytes changed. The library may refuse it, we may, but nothing breaks.
        var serial: u32 = 0;
        const which = i % 3;
        var w = if (which == 0) s.fake.callFrom(":1.20", bus_mod.path, bus_mod.name, "Notify", "susssasa{sv}i", &serial) else if (which == 1) s.fake.callFrom(":1.20", tray_bus.watcher_path, tray_bus.watcher_name, "RegisterStatusNotifierItem", "s", &serial) else s.fake.callFrom(":1.20", portal.path, "org.freedesktop.impl.portal.Notification", "AddNotification", "ssa{sv}", &serial);
        const start = w.len;
        if (which == 0) {
            w.string("Pretend");
            w.uint32(0);
            w.string("icon");
            w.string("title");
            w.string("some <b>words</b> &amp; more");
            const a = w.beginArray(4);
            w.string("default");
            w.string("Open");
            w.endArray(a);
        }
        if (which == 1) w.string("/some/path") else {
            if (which == 2) {
                w.string("slack");
                w.string("id");
            }
            const h = w.beginArray(8);
            w.entry("urgency", "y", @as(u8, 1));
            w.entry("title", "s", @as([]const u8, "words"));
            w.entry("image-path", "s", @as([]const u8, "x"));
            w.endArray(h);
            if (which == 0) w.int32(-1);
        }
        for (0..r.uintLessThan(usize, 4)) |_| w.buf[start + r.uintLessThan(usize, w.len - start)] = r.int(u8);
        // The whole of it is checked when it is read; a broken one ends the connection. So only those that
        // are whole are sent.
        wire.finish(&w);
        const m = wire.parse(w.buf[0..w.len]) catch continue;
        var body = m.body();
        if (body.skip(m.signature)) |_| {} else |_| continue;
        try s.fake.writeAll(w.buf[0..w.len]);
        s.p.now += 60 * std.time.ns_per_ms;
        try s.turn();
    }
    s.draws = 1;
    try s.turn();
    s.told.clearRetainingCapacity();
}

test "background apps: coming, their click, their menu, going" {
    const s = try Stage.init(.{ .panel = .{ .side = .bottom }, .tray = .{ .keep = &.{"slack"} } });
    defer s.deinit();
    const p = &s.p;
    const tray = &s.app.tray;
    const watcher = struct {
        fn register(q: *Stage, from: []const u8, what: []const u8) !void {
            _ = try q.call(from, tray_bus.watcher_path, tray_bus.watcher_name, "RegisterStatusNotifierItem", "s", .{what});
        }
    };
    var m = try s.call(":1.30", tray_bus.watcher_path, "org.freedesktop.DBus.Properties", "Get", "ss", .{ @as([]const u8, tray_bus.watcher_name), @as([]const u8, "IsStatusNotifierHostRegistered") });
    var r = m.body();
    try t.expectEqualStrings("b", try r.variant());
    try t.expect(try r.boolean());
    // By its own name, by a path, by a name on the bus; and twice is once.
    try watcher.register(s, ":1.30", ":1.30");
    try watcher.register(s, ":1.30", ":1.30");
    try watcher.register(s, ":1.31", "/pretend/item");
    s.fake.setOwner("org.kde.StatusNotifierItem-12-1", ":1.32");
    try watcher.register(s, ":1.99", "org.kde.StatusNotifierItem-12-1");
    // Only under its other name.
    try watcher.register(s, ":1.33", "/pretend/old");
    try t.expectEqual(4, tray.items.items.len);
    try t.expectEqualStrings("slack", tray.items.items[0].app.slice());
    try t.expect(tray.items.items[0].facts.?.usual.image != null);
    try t.expectEqualStrings(":1.32", tray.items.items[2].owner.slice());
    try t.expect(tray.items.items[3].facts != null);
    try t.expectEqual(1, tray.count(&s.app, true));
    try t.expectEqual(3, tray.count(&s.app, false));
    s.told.clearRetainingCapacity();
    // Left, middle, and the wheel.
    const slack = try p.whereN(.bar, "kept", tray.items.items[0].number);
    const middle: i32 = @intFromFloat(@round(s.app.bar.middleOfTray(&s.app, tray.items.items[0].number)));
    try s.click(slack);
    var buf: [200]u8 = undefined;
    try s.expect(try std.fmt.bufPrint(&buf, ":1.30 Activate {d} 1080\n", .{middle}));
    @import("hands.zig").middle(&s.app, .bar, slack[0], 10);
    try s.turn();
    try s.expect(try std.fmt.bufPrint(&buf, ":1.30 SecondaryActivate {d} 1080\n", .{@as(i32, @intFromFloat(@round(slack[0])))}));
    try p.wheel(slack[0], slack[1], -1);
    try s.turn();
    try s.expect(":1.30 Scroll 120 vertical\n");
    // Its menu, one row deep and back, then a row.
    try p.secondary(slack[0], slack[1]);
    try s.turn();
    try t.expect(s.app.menu != null and tray.menu != null);
    s.told.clearRetainingCapacity();
    try s.click(try p.whereN(.menu, "item", 1));
    try s.expect(":1.30 Event /pretend/menu 2 opened\n:1.30 AboutToShow /pretend/menu 2\n");
    try t.expect(tray.menu.?.deep == 1 and s.app.menu != null);
    try p.key(.escape);
    try t.expect(tray.menu.?.deep == 0 and s.app.menu != null);
    try s.click(try p.whereN(.menu, "item", 1));
    s.told.clearRetainingCapacity();
    try s.click(try p.whereN(.menu, "item", 1));
    try s.expect(":1.30 Event /pretend/menu 3 clicked\n:1.30 Event /pretend/menu 0 closed\n");
    try t.expect(s.app.menu == null and tray.menu == null);
    // Behind the arrow; one that knows no click opens its menu.
    try s.click(try p.where(.bar, "more"));
    try p.wait(100);
    try s.click(try p.whereN(.pop, "background", tray.items.items[1].number));
    try t.expect(s.app.menu != null and s.app.menu.?.tray == tray.items.items[1].number);
    // It ends while its menu is open.
    try s.leaves(":1.31");
    try t.expect(s.app.menu == null and tray.menu == null and tray.items.items.len == 3);
    try s.leaves("org.kde.StatusNotifierItem-12-1");
    try s.leaves(":1.33");
    try p.wait(200);
    try t.expect(tray.items.items.len == 1 and s.app.open == .none);
    try t.expect(std.meta.isError(p.sheets.get(.bar).?.h.handle("more")));
    // One that never says anything is never seen, and too many are too many.
    for (0..60) |i| {
        var b: [40]u8 = undefined;
        var c: [20]u8 = undefined;
        try watcher.register(s, try std.fmt.bufPrint(&c, ":1.{d}", .{100 + i / 12}), try std.fmt.bufPrint(&b, "/pretend/{d}/dead", .{i}));
    }
    try t.expect(tray.items.items.len <= 32 and tray.count(&s.app, false) == 0);
}

test "apps in the background are there again after a restart" {
    const dirs = zui.os.private_file.testing_dir;
    const dir = try dirs.make("ryo-items");
    defer dirs.removeTree(dir.slice()) catch {};
    var b: [4200]u8 = undefined;
    const run = try std.fmt.bufPrintSentinel(&b, "XDG_RUNTIME_DIR={s}", .{dir.slice()}, 0);
    const block = [_:null]?[*:0]const u8{run.ptr};
    const s = try Stage.init(.{});
    defer s.deinit();
    s.app.env = .{ .block = &block };
    const tray = &s.app.tray;
    _ = try s.call(":1.30", tray_bus.watcher_path, tray_bus.watcher_name, "RegisterStatusNotifierItem", "s", .{@as([]const u8, ":1.30")});
    _ = try s.call(":1.31", tray_bus.watcher_path, tray_bus.watcher_name, "RegisterStatusNotifierItem", "s", .{@as([]const u8, "/pretend/item")});
    const guid = s.bus.guid.slice();
    try t.expect(guid.len > 0 and tray.items.items.len == 2);
    file.step(&s.app, guid, false);
    // As after the bus let go of us: nobody tells us again who is there.
    s.bus.tray.end(&s.bus);
    file.step(&s.app, guid, true);
    try t.expectEqual(0, tray.items.items.len);
    s.bus.tray.named(&s.bus, .primary_owner);
    try s.turn();
    try t.expect(tray.items.items.len == 2 and tray.items.items[1].facts != null);
    try t.expectEqualStrings(":1.31/pretend/item", try std.fmt.bufPrint(b[4000..], "{s}{s}", .{ tray.items.items[1].owner.slice(), tray.items.items[1].path.slice() }));
    // On another bus the same names are others.
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try t.expectEqual(0, file.itemsOn(&s.app, arena.allocator(), "another").len);
}

test "the list is there again after a restart" {
    const dirs = zui.os.private_file.testing_dir;
    const dir = try dirs.make("ryo-notes");
    defer dirs.removeTree(dir.slice()) catch {};
    var b: [4200]u8 = undefined;
    const state = try std.fmt.bufPrintSentinel(&b, "XDG_STATE_HOME={s}", .{dir.slice()}, 0);
    const block = [_:null]?[*:0]const u8{state.ptr};
    {
        const s = try Stage.init(.{});
        defer s.deinit();
        s.app.env = .{ .block = &block };
        _ = try s.send(.{ .hint = "slack", .title = "One", .body = "<b>a</b> <a href=\"https://x.org\">b</a>", .actions = &.{ "default", "" } });
        _ = try s.send(.{ .title = "Two" });
        _ = try s.send(.{ .title = "Gone", .transient = true });
        // Not at once: the disk is spared.
        file.step(&s.app, "a", false);
        try t.expectError(error.NotFound, sys.open(try pathIn(dir, "ryo/notifications.zon"), .{}, 0));
        file.step(&s.app, "a", true);
    }
    const s = try Stage.init(.{});
    defer s.deinit();
    s.app.env = .{ .block = &block };
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("a", file.load(&s.app, arena.allocator()));
    const n = &s.app.notes;
    try t.expectEqual(2, n.all.items.len);
    try t.expectEqualStrings("Two", n.all.items[0].title.text);
    const one = n.all.items[1];
    try t.expect(eql(u8, one.name, "Slack") and one.body.runs.len == 3 and eql(u8, one.body.links[0], "https://x.org") and one.default != null and n.dot);
    try t.expect(eql(u8, n.heard.items[0], "slack") and n.next == 4);
    try s.click(try s.p.where(.bar, "bell"));
    try s.wait(200);
    // A file somebody wrote by hand.
    for ([_][]const u8{ "", ".{", ".{ .notes = .{ .{ .id = 1, .app = \"x\", .body = \"ab\", .runs = .{ .{ 9, 1 } } } } }", ".{ .notes = .{ .{ .id = 5, .app = \"x\", .links = .{ \"file:///x\" } } } }" }) |bad| {
        try zui.os.private_file.replace((try sys.Path.join(&.{ dir.slice(), "ryo/notifications.zon" })).slice(), bad);
        n.clear(&s.app);
        _ = file.load(&s.app, arena.allocator());
        for (n.all.items) |q| try t.expect(q.id != 1 and q.id != 5);
    }
}
fn pathIn(dir: sys.Path, leaf: []const u8) ![*:0]const u8 {
    const S = struct {
        var kept: sys.Path = .{};
    };
    S.kept = try sys.Path.join(&.{ dir.slice(), leaf });
    return S.kept.z();
}

test "apps keep the screen on or the computer awake, until they take it back or leave" {
    const awake = @import("awake.zig");
    const s = try Stage.init(.{});
    defer s.deinit();
    const it = &s.app.desk.asked;
    const film: []const u8 = "a film";
    var numbers: [2]u32 = undefined;
    for ([_][]const u8{ ":1.60", ":1.61" }, awake.screen_paths, &numbers) |who_, path, *n| {
        const m = try s.call(who_, path, awake.screen_name, "Inhibit", "ss", .{ film, film });
        var r = m.body();
        n.* = try r.uint32();
        try t.expect(n.* != 0 and it.what == .keep_awake and it.value == 1);
    }
    try t.expect(numbers[0] != numbers[1]);
    // Music too: said once, together.
    _ = try s.call(":1.62", awake.power_path, awake.power.name, "Inhibit", "ss", .{ film, film });
    try t.expectEqual(3, it.value);
    // Nobody ends what another one asked for.
    it.* = .{};
    _ = try s.call(":1.61", awake.screen_paths[0], awake.screen_name, "UnInhibit", "u", .{numbers[0]});
    try t.expect(it.what == .none);
    _ = try s.call(":1.60", awake.screen_paths[0], awake.screen_name, "UnInhibit", "u", .{numbers[0]});
    // The other film still plays.
    try t.expect(it.what == .none);
    try s.leaves(":1.61");
    try t.expect(it.what == .keep_awake and it.value == 2);
    var m = try s.call(":1.60", awake.power_path, awake.power.name, "HasInhibit", "", .{});
    var r = m.body();
    try t.expect(try r.boolean());
    try s.leaves(":1.62");
    try t.expectEqual(0, it.value);
    // "Somebody is there": the clock starts again, and nothing stays.
    it.* = .{};
    _ = try s.call(":1.60", awake.screen_paths[0], awake.screen_name, "SimulateUserActivity", "", .{});
    try t.expect(it.what == .keep_awake and it.value == 0 and it.all == 1);
    it.* = .{};
    try s.turn();
    try t.expect(it.what == .none);

    // A Flatpak: the portal asks for it, and closes it again.
    const its = "org.freedesktop.impl.portal.Inhibit";
    const handle = "/org/freedesktop/portal/desktop/request/1_70/t";
    for ([_]u32{ 8, 4, 3 }, [_]u32{ 1, 2, 0 }) |flags, want| {
        var serial: u32 = 0;
        var w = s.fake.callFrom(":1.50", portal.path, its, "Inhibit", "ossua{sv}", &serial);
        w.string(handle);
        w.string("org.videolan.VLC");
        w.string("");
        w.uint32(flags);
        w.endArray(w.beginArray(8));
        s.fake.send(&w);
        try s.turn();
        try t.expectEqual(.reply, (try s.reply()).kind);
        try t.expectEqual(want, it.value);
        // Only the portal itself.
        m = try s.call(":1.51", handle, "org.freedesktop.impl.portal.Request", "Close", "", .{});
        try t.expect(m.kind == .failure and it.value == want);
        if (want == 0) {
            try t.expectEqual(0, s.bus.awake.all.items.len);
            break;
        }
        m = try s.call(":1.50", handle, "org.freedesktop.impl.portal.Request", "Close", "", .{});
        try t.expect(m.kind == .reply and it.value == 0);
    }
    // GTK's apps want to hear when somebody logs out.
    const theirs = "/org/freedesktop/portal/desktop/session/1_70/g";
    for ([_][]const u8{ ":1.50", ":1.51" }) |from| {
        var serial: u32 = 0;
        var w = s.fake.callFrom(from, portal.path, its, "CreateMonitor", "ooss", &serial);
        w.string(handle);
        w.string(theirs);
        w.string("com.mitchellh.ghostty");
        w.string("");
        s.fake.send(&w);
        try s.turn();
        m = try s.reply();
        var said = m.body();
        try t.expect(m.kind == .reply and try said.uint32() == 0);
    }
    s.told.clearRetainingCapacity();
    s.app.end.way = .leave;
    try s.turn();
    s.app.end.way = null;
    try s.turn();
    try t.expectEqualStrings(":1.50 StateChanged " ++ theirs ++ "\n:1.51 StateChanged " ++ theirs ++ "\n" ++ ":1.50 StateChanged " ++ theirs ++ "\n:1.51 StateChanged " ++ theirs ++ "\n", s.told.items);
    m = try s.call(":1.49", theirs, "org.freedesktop.impl.portal.Session", "Close", "", .{});
    try t.expect(m.kind == .failure and s.bus.awake.listeners.items.len == 2);
    m = try s.call(":1.50", theirs, "org.freedesktop.impl.portal.Session", "Close", "", .{});
    try t.expect(m.kind == .reply and s.bus.awake.listeners.items.len == 1);
    s.bus.awake.left(&s.bus, ":1.51");
    try t.expect(s.bus.awake.listeners.items.len == 0);
    // Nobody can ask for ever more.
    for (0..80) |_| _ = try s.call(":1.60", awake.screen_paths[0], awake.screen_name, "Inhibit", "ss", .{ film, film });
    try t.expect(s.bus.awake.all.items.len == 64);
}
