//! Tells of what is due, and does what is answered. The message stays until somebody does something about it; when the
//! reminder is done or moved elsewhere meanwhile, it goes by itself.

const std = @import("std");
const zui = @import("zui");
const shared = @import("shared");
const entry = @import("entry.zig");
const due = @import("due.zig");
const words = @import("words.zig");
const store_mod = @import("store.zig");
const civil = shared.civil;
const dbus = zui.dbus;
const Store = store_mod.Store;
const Allocator = std.mem.Allocator;

pub const service = "org.freedesktop.Notifications";
const path = "/org/freedesktop/Notifications";

/// More that came while the computer was off are told in one message.
const most_late = 3;

/// Whether somebody shows messages, or can be started to do it. Both are asked: one of the two buses there are answers that
/// it can't start who is running already.
pub fn isThere(c: *dbus.Conn) !bool {
    const bus = dbus.conn.bus_name;
    const at = dbus.conn.bus_path;
    const m = try c.waitReply(c.call(bus, at, bus, "NameHasOwner", "s", .{service}) orelse return error.Closed, answer_ns);
    if (m.kind == .reply) {
        var body = m.body();
        if (try body.boolean()) return true;
    }
    return (try c.waitReply(c.call(bus, at, bus, "StartServiceByName", "su", .{ service, @as(u32, 0) }) orelse return error.Closed, answer_ns)).kind == .reply;
}
/// A program that has to start first may take this long.
const answer_ns = 10 * std.time.ns_per_s;
/// Waits for somebody to come. False: nobody did.
pub fn comes(c: *dbus.Conn, patience: u64) !bool {
    const until = zui.os.sys.monoNs() + patience;
    while (true) {
        while (try c.next()) |m| if (dbus.bus.nameOwnerChanged(&m)) |n| if (std.mem.eql(u8, n.name, service) and n.new.len > 0) return true;
        const now = zui.os.sys.monoNs();
        if (now >= until) return false;
        try c.flush();
        var fds = [_]std.os.linux.pollfd{c.pollfd()};
        try zui.os.sys.poll(&fds, until - now);
        try c.pump(fds[0].revents);
    }
}

/// A program to be opened, and the word that lets it come to the front.
pub const Open = struct { program: enum { calendar, reminders }, day: i32, token: []const u8 };

pub const Ringer = struct {
    gpa: Allocator,
    s: *Store,
    c: *dbus.Conn,
    twelve: bool,
    posted: std.ArrayList(Posted) = .empty,
    token_buf: [200]u8 = undefined,
    token: []const u8 = "",
    /// What somebody pressed wants to be opened.
    open: ?Open = null,
    /// Something was done: what rings next may be another.
    changed: bool = false,

    /// `uid` empty: the one message about many.
    const Posted = struct { serial: u32, id: u32 = 0, uid: []const u8, at: i64, start: i64, kind: entry.Kind };

    pub fn deinit(r: *Ringer) void {
        for (r.posted.items) |p| r.gpa.free(p.uid);
        r.posted.deinit(r.gpa);
    }
    /// Asks to hear what is pressed. Before the first message.
    pub fn listen(r: *Ringer) bool {
        return dbus.bus.addMatch(r.c, .{ .sender = service, .interface = service }) != null and
            dbus.bus.addMatch(r.c, .{ .sender = dbus.conn.bus_name, .member = "NameOwnerChanged", .arg0 = service }) != null;
    }

    /// `now`: a moment.
    pub fn tell(r: *Ringer, all: []const due.Ring, now: i64) Allocator.Error!void {
        var late: usize = 0;
        for (all) |x| late += @intFromBool(x.moment < now - due.grace);
        if (late > most_late) try r.many(all, late);
        for (all) |*x| if (late <= most_late or x.moment >= now - due.grace) try r.one(x, now);
    }
    fn one(r: *Ringer, x: *const due.Ring, now: i64) Allocator.Error!void {
        const o = &x.o;
        const home = r.s.home();
        const here = home.local(now);
        var b: [400]u8 = undefined;
        var w: std.Io.Writer = .fixed(&b);
        var c: [60]u8 = undefined;
        const begins = o.moment(home);
        const today = civil.dayOf(here);
        switch (o.entry.kind) {
            .todo => if (o.whole()) {
                w.writeAll(shared.when.day(civil.dayOf(o.start), today, &c)) catch {};
            } else if (@abs(now - begins) < 60) {
                w.print("Now, {s}", .{shared.when.clock(civil.secondOf(o.start), r.twelve, &c)}) catch {};
            } else w.writeAll(shared.when.moment(o.start, here, r.twelve, &c)) catch {},
            .event => {
                w.writeAll(if (o.whole()) shared.when.day(civil.dayOf(o.start), today, &c) else if (civil.dayOf(o.start) == today) shared.when.clock(civil.secondOf(o.start), r.twelve, &c) else shared.when.moment(o.start, here, r.twelve, &c)) catch {};
                if (!o.whole() and begins > now) {
                    w.writeAll(", ") catch {};
                    words.until(&w, begins - now) catch {};
                }
                // A server may read signs of its own in the words below the title.
                if (o.entry.place.len > 0) {
                    w.writeByte('\n') catch {};
                    plain(&w, o.entry.place[0..@min(o.entry.place.len, 120)]) catch {};
                }
            },
        }
        const title = if (o.entry.title.len > 0) o.entry.title else if (o.entry.kind == .todo) "Reminder" else "No title";
        const buttons: []const []const u8 = switch (o.entry.kind) {
            .todo => &.{ "default", "Open", "later", "In 10 minutes", "tomorrow", "Tomorrow", "done", "Done" },
            .event => &.{ "default", "Open" },
        };
        try r.post(o.entry.kind, title[0..cut(title, 200)], w.buffered(), buttons, o);
    }
    fn many(r: *Ringer, all: []const due.Ring, late: usize) Allocator.Error!void {
        var t_: [60]u8 = undefined;
        const title = std.fmt.bufPrint(&t_, "{d} reminders while the computer was off", .{late}) catch unreachable;
        var b: [600]u8 = undefined;
        var w: std.Io.Writer = .fixed(&b);
        for (all[0..@min(all.len, 6)], 0..) |*x, i| {
            if (i > 0) w.writeByte('\n') catch break;
            plain(&w, x.o.entry.title[0..cut(x.o.entry.title, 60)]) catch break;
        }
        try r.post(.todo, title, w.buffered(), &.{ "default", "Open" }, null);
    }
    fn post(r: *Ringer, kind: entry.Kind, title: []const u8, body: []const u8, buttons: []const []const u8, o: ?*const entry.Occurrence) Allocator.Error!void {
        var serial: u32 = 0;
        var w = r.c.beginCall(service, path, service, "Notify", "susssasa{sv}i", &serial);
        w.string(if (kind == .todo) "Reminders" else "Calendar");
        w.uint32(0);
        const id = if (kind == .todo) "ryo-reminders" else "ryo-calendar";
        for ([_][]const u8{ id, title, body }) |s| w.string(s);
        w.value("as", buttons);
        const hints = w.beginArray(8);
        w.entry("desktop-entry", "s", id);
        w.endArray(hints);
        // Until somebody does something about it.
        w.int32(0);
        if (!r.c.send(&w)) return;
        const uid = try r.gpa.dupe(u8, if (o) |x| x.row.uid else "");
        errdefer r.gpa.free(uid);
        try r.posted.append(r.gpa, .{ .serial = serial, .uid = uid, .at = if (o) |x| x.at else 0, .start = if (o) |x| x.start else 0, .kind = kind });
    }

    /// Whether a message is still there.
    pub fn waits(r: *const Ringer) bool {
        return r.posted.items.len > 0;
    }
    fn forget(r: *Ringer, i: usize) void {
        r.gpa.free(r.posted.items[i].uid);
        _ = r.posted.swapRemove(i);
    }

    pub fn hear(r: *Ringer, m: *const dbus.wire.Message, now: i64) Allocator.Error!void {
        if (m.kind == .reply or m.kind == .failure) {
            for (r.posted.items, 0..) |*p, i| if (p.id == 0 and p.serial == m.reply_serial) {
                if (m.kind == .reply and std.mem.eql(u8, m.signature, "u")) {
                    var body = m.body();
                    p.id = body.uint32() catch 0;
                }
                // It wasn't shown.
                if (p.id == 0) r.forget(i);
                return;
            };
            return;
        }
        // Who shows them is gone, and they with it.
        if (dbus.bus.nameOwnerChanged(m)) |n| if (std.mem.eql(u8, n.name, service)) {
            while (r.posted.items.len > 0) r.forget(0);
            return;
        };
        if (m.kind != .signal) return;
        var body = m.body();
        if (m.is(service, "NotificationClosed") and std.mem.eql(u8, m.signature, "uu")) {
            const id = body.uint32() catch return;
            if (r.at(id)) |i| r.forget(i);
        } else if (m.is(service, "ActivationToken") and std.mem.eql(u8, m.signature, "us")) {
            if (r.at(body.uint32() catch return) == null) return;
            const t_ = body.string() catch return;
            if (t_.len > r.token_buf.len) return;
            @memcpy(r.token_buf[0..t_.len], t_);
            r.token = r.token_buf[0..t_.len];
        } else if (m.is(service, "ActionInvoked") and std.mem.eql(u8, m.signature, "us")) {
            const i = r.at(body.uint32() catch return) orelse return;
            const what = body.string() catch return;
            const p = r.posted.items[i];
            r.changed = true;
            if (std.mem.eql(u8, what, "default")) {
                r.open = .{ .program = if (p.kind == .todo) .reminders else .calendar, .day = civil.dayOf(p.start), .token = r.token };
            } else (if (std.mem.eql(u8, what, "done"))
                due.done(r.s, p.uid, p.at, true, now)
            else if (std.mem.eql(u8, what, "later"))
                due.later(r.s, p.uid, p.at, .ten_minutes, now)
            else
                due.later(r.s, p.uid, p.at, .tomorrow, now)) catch |e| std.log.err("a reminder can't be changed: {t}", .{e});
            // Most take it away by themselves then.
            r.take(i);
        }
    }
    fn at(r: *const Ringer, id: u32) ?usize {
        for (r.posted.items, 0..) |*p, i| if (p.id == id and id != 0) return i;
        return null;
    }
    fn take(r: *Ringer, i: usize) void {
        _ = r.c.call(service, path, service, "CloseNotification", "u", .{r.posted.items[i].id});
        r.forget(i);
    }

    /// The lists changed: what was done or moved elsewhere needs no message any more.
    pub fn look(r: *Ringer, now: i64) void {
        var i = r.posted.items.len;
        while (i > 0) {
            i -= 1;
            const p = &r.posted.items[i];
            // Its number isn't known yet, or it is about many.
            if (p.id == 0 or p.uid.len == 0) continue;
            const still = if (r.s.find(p.uid)) |e| switch (e.kind) {
                .todo => if (entry.current(e, r.s.home(), r.s.home().local(now))) |o| o.at == p.at and o.start == p.start and !o.done() else false,
                .event => !e.off,
            } else false;
            if (!still) r.take(i);
        }
    }
};

/// How much of it is at most `most` long, whole letters only.
fn cut(s: []const u8, most: usize) usize {
    if (s.len <= most) return s.len;
    var n = most;
    while (n > 0 and s[n] & 0xc0 == 0x80) n -= 1;
    return n;
}
/// In the words below the title `<` and `&` begin something.
fn plain(w: *std.Io.Writer, s: []const u8) std.Io.Writer.Error!void {
    for (s) |c| switch (c) {
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '&' => try w.writeAll("&amp;"),
        '\n', '\r' => try w.writeAll(" "),
        else => try w.writeByte(c),
    };
}

const t = std.testing;

/// Who shows messages, as the test plays it.
const Try = struct {
    room: store_mod.testing.Room,
    s: Store,
    c: dbus.Conn,
    buffers: dbus.conn.Buffers,
    bus: *dbus.testing.FakeBus,
    r: Ringer,

    fn init(x: *Try, files: []const [2][]const u8) !void {
        try x.room.init();
        for (files) |f| try x.room.put(f[0], f[1]);
        x.s = try .open(t.allocator, x.room.env());
        x.s.here.zone.deinit(t.allocator);
        _ = try x.s.refresh();
        x.buffers = try dbus.conn.Buffers.alloc(t.allocator, .{ .in = 16 << 10, .out = 16 << 10, .scratch = 16 << 10 });
        x.bus = try t.allocator.create(dbus.testing.FakeBus);
        x.bus.* = .{};
        try x.bus.start(&x.c, x.buffers);
        x.r = .{ .gpa = t.allocator, .s = &x.s, .c = &x.c, .twelve = false };
    }
    fn deinit(x: *Try) void {
        x.r.deinit();
        x.bus.stop(&x.c);
        t.allocator.destroy(x.bus);
        x.buffers.free(t.allocator);
        x.s.deinit();
        x.room.deinit();
    }
    /// The next message that is to be shown: its title and words. It gets this number.
    fn shown(x: *Try, id: u32, title: []const u8, body: []const u8) !void {
        const m = try x.next("Notify");
        var b = m.body();
        _ = try b.string();
        _ = try b.uint32();
        _ = try b.string();
        try t.expectEqualStrings(title, try b.string());
        try t.expectEqualStrings(body, try b.string());
        var w = x.bus.reply(&m, "u");
        w.uint32(id);
        x.bus.send(&w);
        try x.go(0);
    }
    fn next(x: *Try, member: []const u8) !dbus.wire.Message {
        try x.c.flush();
        while (true) {
            const m = try x.bus.receive();
            if (x.bus.serveBus(&m)) continue;
            try t.expectEqualStrings(member, m.member);
            return m;
        }
    }
    fn closed(x: *Try, id: u32) !void {
        const m = try x.next("CloseNotification");
        var b = m.body();
        try t.expectEqual(id, try b.uint32());
    }
    fn press(x: *Try, id: u32, what: []const u8, now: i64) !void {
        var w = x.bus.signal(":1.5", path, service, "ActionInvoked", "us");
        w.uint32(id);
        w.string(what);
        x.bus.send(&w);
        try x.go(now);
    }
    fn go(x: *Try, now: i64) !void {
        try x.bus.settle(&x.c);
        while (try x.c.next()) |m| try x.r.hear(&m, now);
    }
    fn ring(x: *Try, from: i64, to: i64) !void {
        const all = try due.rings(t.allocator, &x.s, from, to);
        defer t.allocator.free(all);
        try x.r.tell(all, to);
    }
};
const day0 = @as(i64, 20820) * civil.day_s;
fn todo(comptime uid: []const u8, comptime title: []const u8, comptime at: []const u8) [2][]const u8 {
    return .{ "mine/" ++ uid ++ ".ics", "BEGIN:VCALENDAR\nBEGIN:VTODO\nUID:" ++ uid ++ "\nSUMMARY:" ++ title ++ "\nDUE" ++ at ++ "\nBEGIN:VALARM\nTRIGGER:PT0S\nEND:VALARM\nEND:VTODO\nEND:VCALENDAR\n" };
}

test "a reminder comes with its time, and each answer does what it says" {
    var x: Try = undefined;
    try x.init(&.{ todo("a", "Buy milk", ":20270102T180000"), todo("b", "Bins", ":20270102T180000"), todo("c", "Call", ":20270102T180000"), .{ "work/d.ics", "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:d\nSUMMARY:Dentist\nLOCATION:Room <2> & 3\nDTSTART:20270102T181500Z\nDTEND:20270102T190000Z\nBEGIN:VALARM\nTRIGGER:-PT15M\nEND:VALARM\nEND:VEVENT\nEND:VCALENDAR\n" } });
    defer x.deinit();
    const now = day0 + 18 * 3600;
    try x.ring(now - 60, now);
    try x.shown(1, "Bins", "Now, 18:00");
    try x.shown(2, "Buy milk", "Now, 18:00");
    try x.shown(3, "Call", "Now, 18:00");
    try x.shown(4, "Dentist", "18:15, in 15 minutes\nRoom &lt;2&gt; &amp; 3");
    try x.press(2, "done", now);
    try x.closed(2);
    try t.expect(x.s.find("a").?.done and x.r.changed);
    try x.press(1, "later", now);
    try x.closed(1);
    try t.expectEqual(now + 600, x.s.find("b").?.at.?);
    try x.press(4, "default", now);
    try x.closed(4);
    try t.expect(x.r.open.?.program == .calendar and x.r.open.?.day == 20820);
    // A number that isn't ours, and nonsense.
    try x.press(77, "done", now);
    try x.press(3, "tomorrow", now);
    try x.closed(3);
    try t.expectEqual(now + civil.day_s, x.s.find("c").?.at.?);
    try t.expect(!x.r.waits());
}

test "what was done elsewhere needs no message any more, and what nobody shows isn't waited for" {
    var x: Try = undefined;
    try x.init(&.{ todo("a", "Buy milk", ":20270102T180000"), todo("b", "Bins", ":20270102T180000") });
    defer x.deinit();
    const now = day0 + 18 * 3600;
    try x.ring(now - 60, now);
    try x.shown(1, "Bins", "Now, 18:00");
    try x.shown(2, "Buy milk", "Now, 18:00");
    try due.done(&x.s, "b", now, true, now);
    x.r.look(now);
    try x.closed(1);
    try t.expect(x.r.waits());
    // Put away by who was asked: it stays a reminder.
    var w = x.bus.signal(":1.5", path, service, "NotificationClosed", "uu");
    w.uint32(2);
    w.uint32(2);
    x.bus.send(&w);
    try x.go(now);
    try t.expect(!x.r.waits() and !x.s.find("a").?.done);
    try x.ring(now - 60, now);
    const m = try x.next("Notify");
    x.bus.failWith(&m, "org.freedesktop.DBus.Error.ServiceUnknown", "nobody");
    try x.go(now);
    try t.expect(!x.r.waits());
}

test "after a week away many are told in one message" {
    var x: Try = undefined;
    try x.init(&.{ todo("a", "One", ":20261229T180000"), todo("b", "Two", ":20261230T180000"), todo("c", "Three", ";VALUE=DATE:20261231"), todo("d", "Four", ":20270101T180000"), todo("e", "Five", ":20270102T180000") });
    defer x.deinit();
    const now = day0 + 18 * 3600;
    try x.ring(now - 7 * civil.day_s, now);
    try x.shown(1, "4 reminders while the computer was off", "One\nTwo\nThree\nFour\nFive");
    try x.shown(2, "Five", "Now, 18:00");
    try x.press(1, "default", now);
    try t.expect(x.r.open.?.program == .reminders);
}
