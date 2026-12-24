//! How apps in the background are found and spoken to. They tell the watcher (`org.kde.StatusNotifierWatcher`)
//! that they are there; we are the watcher, and we show them. What each says of itself is asked for anew
//! when it tells that something changed: one question at a time, and not too often.

const std = @import("std");
const zui = @import("zui");
const words = @import("notify_words.zig");
const pictures = @import("notify_pictures.zig");
const who = @import("notify_who.zig");
const tray = @import("tray.zig");
const tray_menu = @import("tray_menu.zig");
const file = @import("notify_file.zig");
const Bus = @import("notify_bus.zig").Bus;
const app_mod = @import("app.zig");
const Name = app_mod.Name;
const Item = tray.Item;
const dbus = zui.dbus;
const wire = dbus.wire;
const bus = dbus.bus;
const eql = std.mem.eql;
const ms = std.time.ns_per_ms;

pub const watcher_name = "org.kde.StatusNotifierWatcher";
pub const watcher_path = "/StatusNotifierWatcher";
const item_path = "/StatusNotifierItem";
const menu_interface = "com.canonical.dbusmenu";
/// The same thing has two names.
const item_interface = [2][]const u8{ "org.kde.StatusNotifierItem", "org.freedesktop.StatusNotifierItem" };

const most_each = 8;
/// Between two questions to the same app.
const pause = 100 * ms;
/// A menu that comes later than this isn't wanted any more.
const patience = 2000 * ms;

pub const Tag = union(enum) {
    /// Who has the name of a new one.
    owner: u32,
    /// Of an item: its process, what it says of itself, its menu, whether that is another one now, and
    /// whether it could do what a click means.
    process: u32,
    facts: u32,
    layout: u32,
    about: u32,
    pressed: u32,
};

/// A click that waits for its ticket.
const Click = struct { ask: tray.Ask, ticket: u32, until: u64, closes: bool = false };
/// Somebody told us a name, and we want to know who that is.
const New = struct { number: u32, service: Name, path: Name };

pub const Host = struct {
    ours: bool = false,
    new: [8]?New = @splat(null),
    clicks: [4]?Click = @splat(null),
    /// The menu that was asked for, and where it opens.
    opening: ?struct { item: u32, x: f32, y: ?f32, at: u64 } = null,
    /// Whose menu we have asked for and not got.
    asked: ?u32 = null,
    stale: bool = false,
    at: u64 = 0,
    /// Whose menu we hear news of.
    hears: Name = .{},

    pub fn deinit(_: *Host, _: std.mem.Allocator) void {}

    pub fn begin(_: *Host, b: *Bus) void {
        const c = &b.conn;
        _ = b.pending.expectFromBus(bus.requestName(c, watcher_name, 0), .{ .name = .watcher });
        for (item_interface) |i| _ = bus.addMatch(c, .{ .interface = i });
    }

    pub fn end(h: *Host, b: *Bus) void {
        const s = &b.app.tray;
        while (s.items.items.len > 0) s.remove(b.app, s.items.items[0]);
        // It may be only us who left: then they are asked again.
        s.moved = false;
        s.asks.clearRetainingCapacity();
        h.* = .{};
    }

    pub fn named(h: *Host, b: *Bus, r: bus.RequestNameReply) void {
        if (r.owned()) h.watch(b);
    }
    fn watch(h: *Host, b: *Bus) void {
        if (h.ours) return;
        h.ours = true;
        // Apps that were here before us show themselves now.
        var w = b.conn.signal(watcher_path, watcher_name, "StatusNotifierHostRegistered", "");
        _ = b.conn.send(&w);
        // Not all do: those that were on this bus when we ended are asked.
        var arena: std.heap.ArenaAllocator = .init(b.gpa);
        defer arena.deinit();
        for (file.itemsOn(b.app, arena.allocator(), b.guid.slice())) |o| add(b, o[0], o[1], o[2]);
    }

    pub fn owner(_: *Host, b: *Bus, c: *const bus.NameOwnerChanged) void {
        if (c.new.len > 0 or c.name.len == 0 or c.name[0] == ':') return;
        const s = &b.app.tray;
        var i = s.items.items.len;
        while (i > 0) {
            i -= 1;
            if (eql(u8, s.items.items[i].service.slice(), c.name)) gone(b, s.items.items[i]);
        }
    }
    /// Somebody left the bus, and their icons go with them.
    pub fn left(h: *Host, b: *Bus, unique: []const u8) void {
        const s = &b.app.tray;
        var i = s.items.items.len;
        while (i > 0) {
            i -= 1;
            if (eql(u8, s.items.items[i].owner.slice(), unique)) gone(b, s.items.items[i]);
        }
        if (eql(u8, h.hears.slice(), unique)) h.unhear(b);
    }
    fn gone(b: *Bus, i: *Item) void {
        said(b, "StatusNotifierItemUnregistered", i);
        const h = &b.tray;
        if (h.asked == i.number) h.asked = null;
        if (h.opening) |o| if (o.item == i.number) {
            h.opening = null;
        };
        b.app.tray.remove(b.app, i);
    }

    pub fn signal(h: *Host, b: *Bus, m: *const wire.Message) void {
        if (bus.fromBus(m)) {
            if (m.is(bus.bus_name, "NameAcquired") and eql(u8, m.signature, "s")) {
                var r = m.body();
                if (eql(u8, r.string() catch return, watcher_name)) h.watch(b);
            }
            return;
        }
        const from = m.interface;
        if (eql(u8, from, menu_interface)) {
            if (eql(u8, m.sender, h.hears.slice())) h.stale = true;
            return;
        }
        if (!eql(u8, from, item_interface[0]) and !eql(u8, from, item_interface[1])) return;
        for (b.app.tray.items.items) |i| {
            if (eql(u8, i.owner.slice(), m.sender) and eql(u8, i.path.slice(), m.path)) i.stale = true;
        }
    }

    // ── one comes ────────────────────────────────────────────────────────────────────────────

    fn add(b: *Bus, from: []const u8, path: []const u8, service: []const u8) void {
        const s = &b.app.tray;
        if (from.len > 255 or path.len > 255 or !wire.validPath(path)) return;
        var each: usize = 0;
        for (s.items.items) |i| if (eql(u8, i.owner.slice(), from)) {
            if (eql(u8, i.path.slice(), path)) {
                i.stale = true;
                return;
            }
            each += 1;
        };
        if (each >= most_each or s.items.items.len >= tray.most) return;
        const i = s.gpa.create(Item) catch return;
        i.* = .{ .number = b.nextNumber(), .owner = .of(from), .path = .of(path), .service = .of(service) };
        s.items.append(s.gpa, i) catch return s.gpa.destroy(i);
        s.moved = true;
        const pid = b.conn.call(bus.bus_name, bus.bus_path, bus.bus_name, "GetConnectionUnixProcessID", "s", .{from});
        if (!b.pending.expectFromBus(pid, .{ .tray = .{ .process = i.number } })) i.met = true;
        ask(b, i);
        said(b, "StatusNotifierItemRegistered", i);
    }

    fn ask(b: *Bus, i: *Item) void {
        i.stale = false;
        i.at = b.app.time + pause;
        const serial = b.conn.call(i.owner.slice(), i.path.slice(), bus.properties_interface, "GetAll", "s", .{item_interface[@intFromBool(i.older)]});
        i.asked = b.pending.expect(serial, .{ .tray = .{ .facts = i.number } });
    }

    fn said(b: *Bus, comptime member: []const u8, i: *const Item) void {
        var w = b.conn.signal(watcher_path, watcher_name, member, "s");
        var buf: [520]u8 = undefined;
        w.string(std.fmt.bufPrint(&buf, "{s}{s}", .{ i.owner.slice(), i.path.slice() }) catch return);
        _ = b.conn.send(&w);
    }

    pub fn answered(h: *Host, b: *Bus, m: *const wire.Message, tag: Tag) void {
        const s = &b.app.tray;
        const good = m.kind == .reply;
        switch (tag) {
            .owner => |number| for (&h.new) |*q| if (q.*) |n| if (n.number == number) {
                q.* = null;
                if (!good or !eql(u8, m.signature, "s")) return;
                var r = m.body();
                return add(b, r.string() catch return, n.path.slice(), n.service.slice());
            },
            .process => |number| {
                const i = s.find(number) orelse return;
                i.met = true;
                if (good and eql(u8, m.signature, "u")) {
                    var r = m.body();
                    i.process = .look(r.uint32() catch 0);
                }
                meet(b, i);
            },
            .facts => |number| {
                const i = s.find(number) orelse return;
                i.asked = false;
                if (!bus.fromBus(m) and !eql(u8, m.sender, i.owner.slice())) return;
                if (good) if (read(b, m)) |facts| {
                    var f = facts;
                    // Nothing to see, nothing to know.
                    if (f.id.len > 0 or f.title.len > 0 or f.usual.name.len > 0 or f.usual.image != null) {
                        i.tries = 0;
                        if (i.facts) |*was| if (was.same(&f)) return f.free(s.gpa);
                        s.tell(b.app, i, f);
                        return meet(b, i);
                    }
                    f.free(s.gpa);
                } else |_| {};
                if (i.facts != null) return;
                // Its other name; or it isn't ready yet. After a few times nobody is there.
                i.tries += 1;
                if (i.tries == 6) return gone(b, i);
                i.older = !i.older;
                i.stale = true;
                i.at = b.app.time + if (i.older) 0 else @as(u64, 500 * ms);
            },
            .layout => |number| {
                if (h.asked != number) return;
                h.asked = null;
                const i = s.find(number) orelse return;
                if (!good or !eql(u8, m.sender, i.owner.slice())) return;
                const wanted = if (h.opening) |o| o.item == number else false;
                const there = if (s.menu) |*o| o.item == number else false;
                if (!wanted and !there) return;
                const rows = tray_menu.read(s.gpa, m, b.app.pixels(16)) catch return;
                if (!wanted) return s.show(b.app, number, rows);
                const o = h.opening.?;
                h.opening = null;
                if (b.app.time > o.at + patience or b.app.ask != null or b.app.held != null or rows.at(0, 0) == null) {
                    var r = rows;
                    return r.deinit();
                }
                s.show(b.app, number, rows);
                b.app.menuOfTray(i, o.x, o.y);
                h.hear(b, i);
            },
            .about => |number| if (good and eql(u8, m.signature, "b")) {
                var r = m.body();
                if (r.boolean() catch false) if (s.menu) |*o| if (o.item == number) {
                    h.stale = true;
                };
            },
            // Some know only their menu.
            .pressed => |number| if (!good) if (s.find(number)) |i| {
                if (i.facts != null and i.facts.?.menu.len > 0 and h.opening == null) h.open(b, i, b.app.bar.middleOfTray(b.app, i.number), null);
            },
        }
    }

    /// Which app it is, once it has said what it is called and the bus has said who it is.
    fn meet(b: *Bus, i: *Item) void {
        const app = b.app;
        const f = &(i.facts orelse return);
        if (!i.met or i.app.len > 0) return;
        const process: ?*const who.Process = if (i.process) |*p| p else null;
        if (who.app(&app.apps, f.id, process, if (f.title.len > 0) f.title else f.id)) |known| {
            i.app = .of(known.id);
            i.known = true;
        } else for ([_][]const u8{ f.id, f.title, if (process) |p| p.program.slice() else "", "unknown" }) |n| if (n.len > 0) {
            i.app = .of(n);
            break;
        };
        app.tray.learn(i.app.slice());
        app.stir();
    }

    // ── what somebody does with one ──────────────────────────────────────────────────────────

    /// Does what is asked and due. When to come again.
    pub fn due(h: *Host, b: *Bus) ?u64 {
        const app = b.app;
        const s = &app.tray;
        s.tidy(app);
        for (s.asks.items) |a| if (b.works) h.do(b, a);
        s.asks.clearRetainingCapacity();
        if (!b.works) return null;
        var next: ?u64 = null;
        for (&h.clicks) |*q| if (q.*) |*c| {
            if (h.click(b, c)) {
                if (b.tickets) |t| t.drop(c.ticket);
                q.* = null;
            } else next = @min(next orelse c.until, c.until);
        };
        for (s.items.items) |i| if (i.stale and !i.asked) {
            if (app.time >= i.at) ask(b, i) else next = @min(next orelse i.at, i.at);
        };
        if (h.stale) if (s.menu) |*o| {
            if (h.asked == null) {
                if (app.time >= h.at) h.layout(b, s.find(o.item).?) else next = @min(next orelse h.at, h.at);
            }
        } else {
            h.stale = false;
        };
        return next;
    }

    fn do(h: *Host, b: *Bus, a: tray.Ask) void {
        const i = b.app.tray.find(a.item) orelse return;
        const f = &(i.facts orelse return);
        switch (a.what) {
            .activate, .secondary, .row => {
                const q = for (&h.clicks) |*q| {
                    if (q.* == null) break q;
                } else return;
                q.* = .{ .ask = a, .ticket = if (b.tickets) |t| t.ask(i.app.slice()) else 0, .until = b.app.time + 300 * ms };
            },
            .menu => if (f.menu.len > 0) h.open(b, i, a.x, a.y) else {
                // It draws its own, if it can.
                const c = toC(b, a);
                post(b, i, item_interface[@intFromBool(i.older)], i.path.slice(), "ContextMenu", "ii", .{ c[0], c[1] });
            },
            .scroll => |by| post(b, i, item_interface[@intFromBool(i.older)], i.path.slice(), "Scroll", "is", .{ by, "vertical" }),
            .under => |id| {
                event(b, i, id, "opened");
                h.about(b, i, id);
            },
            .closed => {
                h.unhear(b);
                // It hears which row it was first.
                for (&h.clicks) |*q| if (q.*) |*c| if (c.ask.item == a.item and c.ask.what == .row) {
                    c.closes = true;
                    return;
                };
                event(b, i, 0, "closed");
            },
        }
    }

    /// True: it is done.
    fn click(_: *Host, b: *Bus, c: *const Click) bool {
        const i = b.app.tray.find(c.ask.item) orelse return true;
        const token: ?[]const u8 = if (b.tickets) |t| t.get(c.ticket) else null;
        if (token == null and c.ticket != 0 and b.app.time < c.until) return false;
        const of = item_interface[@intFromBool(i.older)];
        if (token) |t| post(b, i, of, i.path.slice(), "ProvideXdgActivationToken", "s", .{t});
        const at = toC(b, c.ask);
        switch (c.ask.what) {
            .activate => {
                const serial = b.conn.call(i.owner.slice(), i.path.slice(), of, "Activate", "ii", .{ at[0], at[1] });
                _ = b.pending.expect(serial, .{ .tray = .{ .pressed = i.number } });
            },
            .secondary => post(b, i, of, i.path.slice(), "SecondaryActivate", "ii", .{ at[0], at[1] }),
            .row => |id| {
                event(b, i, id, "clicked");
                if (c.closes) event(b, i, 0, "closed");
            },
            else => unreachable,
        }
        return true;
    }
    /// Where on the screen it was.
    fn toC(b: *const Bus, a: tray.Ask) [2]i32 {
        const panel: f32 = if (b.app.low()) b.app.screen[1] else 0;
        return .{ std.math.lossyCast(i32, @round(a.x)), std.math.lossyCast(i32, @round(a.y orelse panel)) };
    }

    fn open(h: *Host, b: *Bus, i: *Item, x: f32, y: ?f32) void {
        h.opening = .{ .item = i.number, .x = x, .y = y, .at = b.app.time };
        if (h.asked == i.number) return;
        event(b, i, 0, "opened");
        h.about(b, i, 0);
        h.layout(b, i);
    }
    /// Lets it make its rows, if it does that only now.
    fn about(_: *Host, b: *Bus, i: *const Item, id: i32) void {
        const f = &(i.facts orelse return);
        const serial = b.conn.call(i.owner.slice(), f.menu, menu_interface, "AboutToShow", "i", .{id});
        _ = b.pending.expect(serial, .{ .tray = .{ .about = i.number } });
    }
    fn layout(h: *Host, b: *Bus, i: *const Item) void {
        h.stale = false;
        h.at = b.app.time + pause;
        const f = &(i.facts orelse return);
        const serial = b.conn.call(i.owner.slice(), f.menu, menu_interface, "GetLayout", "iias", .{ @as(i32, 0), @as(i32, -1), &[_][]const u8{} });
        if (b.pending.expect(serial, .{ .tray = .{ .layout = i.number } })) h.asked = i.number;
    }
    fn event(b: *Bus, i: *const Item, id: i32, what: []const u8) void {
        const f = &(i.facts orelse return);
        if (f.menu.len == 0) return;
        const c = &b.conn;
        var w = c.writer();
        wire.begin(&w, .call, wire.no_reply, c.nextSerial(), .{ .destination = i.owner.slice(), .path = f.menu, .interface = menu_interface, .member = "Event", .signature = "isvu" });
        w.int32(id);
        w.string(what);
        w.variant("i");
        w.int32(0);
        w.uint32(@truncate(b.app.time / ms));
        _ = c.send(&w);
    }

    /// News of a menu matter only while it is open.
    fn hear(h: *Host, b: *Bus, i: *const Item) void {
        if (eql(u8, h.hears.slice(), i.owner.slice())) return;
        h.unhear(b);
        h.hears = i.owner;
        _ = bus.addMatch(&b.conn, .{ .interface = menu_interface, .sender = i.owner.slice() });
    }
    fn unhear(h: *Host, b: *Bus) void {
        if (h.hears.len == 0) return;
        _ = bus.removeMatch(&b.conn, .{ .interface = menu_interface, .sender = h.hears.slice() });
        h.hears = .{};
    }

    // ── what apps ask of us ──────────────────────────────────────────────────────────────────

    fn register(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
        const b: *Bus = @ptrCast(@alignCast(ctx));
        const given = try call.args.string();
        const sender = call.message.sender;
        if (!b.may(sender)) return call.fail(bus.errors.failed, "too many");
        call.ok();
        if (given.len == 0) return add(b, sender, item_path, "");
        if (given[0] == '/') return add(b, sender, given, "");
        const at = std.mem.findScalar(u8, given, '/') orelse given.len;
        const service = given[0..at];
        const path = if (at < given.len) given[at..] else item_path;
        if (service.len > 255 or path.len > 255) return;
        if (service[0] == ':') return add(b, service, path, "");
        for (&b.tray.new) |*q| if (q.* == null) {
            const number = b.nextNumber();
            if (b.pending.expectFromBus(bus.getNameOwner(&b.conn, service), .{ .tray = .{ .owner = number } })) q.* = .{ .number = number, .service = .of(service), .path = .of(path) };
            return;
        };
    }
    fn host(_: *anyopaque, call: *bus.Call) wire.Error!void {
        // Another one that shows them, beside us. That is all right.
        call.ok();
    }
    fn get(ctx: *anyopaque, index: usize, w: *wire.Writer) void {
        const b: *Bus = @ptrCast(@alignCast(ctx));
        switch (index) {
            0 => {
                const a = w.beginArray(4);
                for (b.app.tray.items.items) |i| {
                    var buf: [520]u8 = undefined;
                    w.string(std.fmt.bufPrint(&buf, "{s}{s}", .{ i.owner.slice(), i.path.slice() }) catch continue);
                }
                w.endArray(a);
            },
            1 => w.boolean(true),
            else => w.int32(0),
        }
    }
};

/// For what needs no answer.
fn post(b: *Bus, i: *const Item, interface: []const u8, path: []const u8, member: []const u8, comptime signature: []const u8, args: anytype) void {
    const c = &b.conn;
    var w = c.writer();
    wire.begin(&w, .call, wire.no_reply, c.nextSerial(), .{ .destination = i.owner.slice(), .path = path, .interface = interface, .member = member, .signature = signature });
    inline for (signature, 0..) |_, k| w.value(signature[k .. k + 1], args[k]);
    _ = c.send(&w);
}

pub const watcher: dbus.Interface = .{
    .name = watcher_name,
    .methods = &.{
        .{ .name = "RegisterStatusNotifierItem", .in = "s", .handler = Host.register },
        .{ .name = "RegisterStatusNotifierHost", .in = "s", .handler = Host.host },
    },
    .signals = &.{
        .{ .name = "StatusNotifierItemRegistered", .args = "s" },
        .{ .name = "StatusNotifierItemUnregistered", .args = "s" },
        .{ .name = "StatusNotifierHostRegistered" },
        .{ .name = "StatusNotifierHostUnregistered" },
    },
    .properties = &.{
        .{ .name = "RegisteredStatusNotifierItems", .signature = "as" },
        .{ .name = "IsStatusNotifierHostRegistered", .signature = "b" },
        .{ .name = "ProtocolVersion", .signature = "i" },
    },
    .get = Host.get,
};

/// What an item says of itself.
fn read(b: *Bus, m: *const wire.Message) !tray.Facts {
    if (!eql(u8, m.signature, "a{sv}")) return error.BadMessage;
    const gpa = b.gpa;
    var f: tray.Facts = .{ .arena = .init(gpa) };
    errdefer f.free(gpa);
    const a = f.arena.allocator();
    const px = b.app.pixels(tray.icon);
    var r = m.body();
    const end = try r.arrayEnd(8);
    while (r.pos < end) {
        try r.alignTo(8);
        const key = try r.string();
        const sig = try r.variant();
        if (eql(u8, sig, "s")) {
            const v = try r.string();
            if (eql(u8, key, "Id")) f.id = try words.plain(a, v, 120) else if (eql(u8, key, "Title")) f.title = try words.plain(a, v, 120) else if (eql(u8, key, "Status")) {
                f.status = if (eql(u8, v, "Passive")) .passive else if (eql(u8, v, "NeedsAttention")) .attention else .active;
            } else if (v.len <= 1024) {
                if (eql(u8, key, "IconName")) f.usual.name = try a.dupe(u8, v) else if (eql(u8, key, "AttentionIconName")) f.attention.name = try a.dupe(u8, v) else if (eql(u8, key, "OverlayIconName")) f.overlay.name = try a.dupe(u8, v) else if (eql(u8, key, "IconThemePath")) f.folder = try a.dupe(u8, v);
            }
        } else if (eql(u8, sig, "o")) {
            const v = try r.objectPath();
            if (eql(u8, key, "Menu") and v.len > 1 and v.len <= 255 and !eql(u8, v, "/NO_DBUSMENU")) f.menu = try a.dupe(u8, v);
        } else if (eql(u8, sig, "b")) {
            const v = try r.boolean();
            if (eql(u8, key, "ItemIsMenu")) f.only_menu = v;
        } else if (eql(u8, sig, "a(iiay)")) {
            const which: ?*tray.Picture = if (eql(u8, key, "IconPixmap")) &f.usual else if (eql(u8, key, "AttentionIconPixmap")) &f.attention else if (eql(u8, key, "OverlayIconPixmap")) &f.overlay else null;
            const best = try pixmap(&r, px);
            if (which) |p| if (p.image == null) if (best) |q| {
                const got = pictures.fit(gpa, q.data, q.w, q.h, q.w * 4, 4, .argb, px) orelse continue;
                p.image = .{ .pixels = got, .width = px, .height = px, .id = pictures.newId() };
            };
        } else if (eql(u8, sig, "(sa(iiay)ss)") and eql(u8, key, "ToolTip")) {
            try r.alignTo(8);
            _ = try r.string();
            try r.skip("a(iiay)");
            f.tip = try words.plain(a, try r.string(), 120);
            _ = try r.string();
        } else try r.skip(sig);
    }
    return f;
}

const Pixmap = struct { w: u32, h: u32, data: []const u8 };
/// The smallest that is large enough, or else the largest.
fn pixmap(r: *wire.Reader, px: u32) wire.Error!?Pixmap {
    var best: ?Pixmap = null;
    const end = try r.arrayEnd(8);
    while (r.pos < end) {
        try r.alignTo(8);
        const w = try r.int32();
        const h = try r.int32();
        const last = try r.arrayEnd(1);
        const data = r.data[r.pos..last];
        r.pos = last;
        if (w <= 0 or h <= 0 or w > 1024 or h > 1024 or data.len < @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4) continue;
        const q: Pixmap = .{ .w = @intCast(w), .h = @intCast(h), .data = data };
        const b = best orelse {
            best = q;
            continue;
        };
        const mine = @max(q.w, q.h);
        const its = @max(b.w, b.h);
        if (if (its >= px) mine >= px and mine < its else mine > its) best = q;
    }
    return best;
}
