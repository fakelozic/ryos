//! How apps in the background are found and spoken to. They tell the watcher (`org.kde.StatusNotifierWatcher`)
//! that they are there; we are the watcher. What each says of itself is asked for anew when it tells that
//! something changed: one question at a time, and not too often. Guests (words.zig) hear of all that, and what they
//! ask for goes to the app.

const std = @import("std");
const zui = @import("zui");
const line = @import("line");
const words = @import("words.zig");
const facts_mod = @import("facts.zig");
const menu_mod = @import("menu.zig");
const kept = @import("kept.zig");
const markup = @import("markup");
const Link = @import("bus").Link;
const Crowd = @import("bus").Crowd;
const Apps = @import("apps").Apps;
const who = @import("apps").who;
const Facts = facts_mod.Facts;
const dbus = zui.dbus;
const wire = dbus.wire;
const bus = dbus.bus;
const sys = zui.os.sys;
const eql = std.mem.eql;
const Allocator = std.mem.Allocator;
const ms = std.time.ns_per_ms;
const second = std.time.ns_per_s;

pub const watcher_name = "org.kde.StatusNotifierWatcher";
pub const watcher_path = "/StatusNotifierWatcher";
const item_path = "/StatusNotifierItem";
const menu_interface = "com.canonical.dbusmenu";
/// The same thing has two names.
const item_interface = [2][]const u8{ "org.kde.StatusNotifierItem", "org.freedesktop.StatusNotifierItem" };

/// The largest message that is read: a few pictures of 1024 × 1024. It is only address space until then.
const sizes: dbus.conn.Sizes = .{ .in = 17 << 20, .out = 64 << 10, .scratch = 64 << 10 };
/// So long one turn listens to the bus at most.
const turn_most = 4 * ms;
const most_each = 8;
/// So often one is asked what it is.
const most_tries = 6;
/// Between two questions to the same app.
const pause = 100 * ms;
/// An answer that hasn't come by then won't: it is asked for again when there is news.
const patience: u64 = 10 * second;
/// The list of apps is let go when nobody new has come for this long.
const apps_rest = 5 * second;

const Tag = union(enum) {
    guid,
    ours,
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

/// Somebody told us a name, and we want to know who that is.
const New = struct { number: u32, service: line.Name, path: line.Name };

pub const Item = struct {
    number: u32,
    /// Its place on the bus.
    owner: line.Name,
    path: line.Name,
    /// The name it gave for itself on the bus, if that is another one.
    service: line.Name,
    /// Who told us of it, on the bus: nearly always the app itself.
    from: line.Name,
    /// The app: the name of its .desktop file, or what it calls itself.
    app: line.Name = .{},
    known: bool = false,
    facts: ?Facts = null,
    /// Null: not known, or not yet (`met`).
    process: ?who.Process = null,
    met: bool = false,
    asked: bool = false,
    /// It says something else now.
    stale: bool = false,
    at: u64 = 0,
    older: bool = false,
    tries: u8 = 0,
    /// Who clicked on it last.
    by: ?*Guest = null,

    fn seen(i: *const Item) bool {
        return i.facts != null and i.app.len > 0;
    }
    fn interface(i: *const Item) []const u8 {
        return item_interface[@intFromBool(i.older)];
    }
};

/// The menu that is open.
const Open = struct {
    item: u32,
    by: *Guest,
    rows: ?menu_mod.Rows = null,
    /// It was asked for, and hasn't come.
    asked: bool = false,
    /// The app has another one now.
    stale: bool = false,
    at: u64 = 0,
    /// The guest doesn't know the newest rows yet.
    news: bool = false,
};

const Mine = struct { item_px: u16 = 22, row_px: u16 = 16 };
const Server = line.Server(words.Asked, Mine);
const Guest = Server.Guest;

/// Whether this is a place on the bus, such as ":1.42". The bus hangs up on who sends to something else, and what an
/// app gives for its place is anything it likes.
fn isUnique(name: []const u8) bool {
    if (name.len < 4 or name.len > 255 or name[0] != ':') return false;
    var parts: usize = 0;
    var it = std.mem.splitScalar(u8, name[1..], '.');
    while (it.next()) |part| : (parts += 1) {
        if (part.len == 0) return false;
        for (part) |c| if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') return false;
    }
    return parts >= 2;
}

pub const Part = struct {
    gpa: Allocator,
    env: sys.Environ,
    server: Server,
    link: Link,
    crowd: Crowd(struct {}) = .{},
    pending: bus.Pending(Tag, 192) = .{},
    now: u64 = 0,
    guid: line.Name = .{},
    ours: bool = false,
    /// Just begun: until then guests are told nothing, for those who were here before haven't said yet what they
    /// are. A shell would take their icons away for a moment.
    quiet: ?u64 = null,
    /// The bus has said whether we are the watcher.
    named: bool = false,
    items: std.ArrayList(*Item) = .empty,
    new: [8]?New = @splat(null),
    count: u32 = 0,
    open: ?Open = null,
    /// Whose menu we hear news of.
    hears: line.Name = .{},
    apps: ?Apps = null,
    apps_until: u64 = 0,
    /// Every app that ever was here.
    heard: std.ArrayList([]const u8) = .empty,
    /// One came or went, which isn't in the file yet; and when that may be written again.
    moved: bool = false,
    moved_at: u64 = 0,
    mine: dbus.Object = undefined,
    objects: [1]*const dbus.Object = undefined,

    /// In place: it can't move afterwards.
    pub fn init(p: *Part, gpa: Allocator, env: sys.Environ) line.place.Error!void {
        p.* = .{ .gpa = gpa, .env = env, .server = try .init(gpa, env, "tray"), .link = .{ .gpa = gpa, .env = env, .sizes = sizes } };
        p.mine = .{ .path = watcher_path, .interfaces = &.{&watcher}, .ctx = p };
        p.objects = .{&p.mine};
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        for (kept.heardBefore(arena.allocator(), env)) |id| _ = p.learn(id);
    }
    pub fn deinit(p: *Part) void {
        if (p.moved) p.keep();
        if (p.open) |*o| if (o.rows) |*r| r.deinit();
        for (p.items.items) |i| p.free(i);
        p.items.deinit(p.gpa);
        for (p.heard.items) |h| p.gpa.free(h);
        p.heard.deinit(p.gpa);
        if (p.apps) |*a| a.deinit();
        p.link.deinit();
        p.server.deinit();
    }
    fn free(p: *Part, i: *Item) void {
        if (i.facts) |*f| f.deinit();
        p.gpa.destroy(i);
    }

    /// Everything there is to do, and then a wait for more.
    pub fn turn(p: *Part) void {
        const next = p.work(sys.monoNs());
        p.link.wait(p.server.fd, next) catch p.lost();
    }
    /// All of it but the wait. When to come again though nothing happens.
    pub fn work(p: *Part, now: u64) ?u64 {
        p.now = now;
        if (p.link.found(now)) p.begin();
        if (p.link.works) p.take(sys.monoNs() + turn_most) catch p.lost();
        while (p.server.next()) |e| switch (e) {
            .came => {},
            .went => |g| p.went(g),
            .asked => |a| p.does(a.from, &a.what),
        };
        if (p.quiet) |until| if (now >= until or p.named and p.all()) {
            p.quiet = null;
        };
        var next = p.due();
        if (p.quiet) |until| next = @min(next orelse until, until) else p.tell();
        p.server.flush();
        return next;
    }

    /// Whether each one has said what it is.
    fn all(p: *const Part) bool {
        for (p.items.items) |i| if (!i.seen()) return false;
        return true;
    }

    // ── the bus ──────────────────────────────────────────────────────────────────────────────

    /// Says who we are. The calls wait in the buffer until the bus lets us in.
    pub fn begin(p: *Part) void {
        const c = &p.link.conn;
        _ = p.pending.expectFromBus(c.call(bus.bus_name, bus.bus_path, bus.bus_name, "GetId", "", .{}), .guid);
        _ = bus.addMatch(c, .{ .sender = bus.bus_name, .interface = bus.bus_name, .member = "NameOwnerChanged" });
        _ = p.pending.expectFromBus(bus.requestName(c, watcher_name, 0), .ours);
        for (item_interface) |i| _ = bus.addMatch(c, .{ .interface = i });
        p.named = false;
        p.quiet = p.now + second;
    }
    pub fn lost(p: *Part) void {
        p.link.lost(p.now);
        while (p.items.items.len > 0) p.remove(p.items.items[0]);
        p.dropMenu();
        // It may be only us who left: then they are asked again.
        p.moved = false;
        p.ours = false;
        p.quiet = null;
        p.pending = .{};
        p.crowd = .{};
        p.new = @splat(null);
        p.hears = .{};
    }
    pub fn take(p: *Part, until: u64) !void {
        while (try p.link.next(until)) |m| p.message(&m);
    }

    fn message(p: *Part, m: *const wire.Message) void {
        if (m.kind == .call) {
            const s: dbus.Server = .{ .objects = &p.objects };
            _ = s.handle(&p.link.conn, m);
            return;
        }
        if (bus.nameOwnerChanged(m)) |c| {
            if (c.new.len == 0) p.left(c.name);
            return;
        }
        if (m.kind == .signal) return p.signal(m);
        const tag = p.pending.take(m) orelse return;
        p.answered(m, tag);
    }

    /// We are the watcher now.
    fn watch(p: *Part) void {
        if (p.ours) return;
        p.ours = true;
        // Apps that were here before us show themselves now.
        const c = &p.link.conn;
        var w = c.signal(watcher_path, watcher_name, "StatusNotifierHostRegistered", "");
        _ = c.send(&w);
        // Not all do: those that were on this bus when we ended are asked.
        var arena: std.heap.ArenaAllocator = .init(p.gpa);
        defer arena.deinit();
        for (kept.itemsOn(arena.allocator(), p.env, p.guid.slice())) |o| _ = p.add(o[0], o[0], o[1], o[2]);
    }

    /// Somebody left the bus, or gave up a name; what they had here goes with them.
    fn left(p: *Part, name: []const u8) void {
        if (name.len == 0) return;
        const unique = name[0] == ':';
        var k = p.items.items.len;
        while (k > 0) {
            k -= 1;
            const i = p.items.items[k];
            if (eql(u8, if (unique) i.owner.slice() else i.service.slice(), name)) p.gone(i);
        }
        if (!unique) return;
        p.crowd.left(name);
        if (eql(u8, p.hears.slice(), name)) p.unhear();
    }
    fn gone(p: *Part, i: *Item) void {
        p.said("StatusNotifierItemUnregistered", i);
        p.remove(i);
    }
    fn remove(p: *Part, i: *Item) void {
        if (p.open) |o| if (o.item == i.number) p.dropMenu();
        _ = p.items.orderedRemove(std.mem.findScalar(*Item, p.items.items, i).?);
        p.moved = true;
        if (i.seen()) p.server.owe();
        p.free(i);
    }

    fn signal(p: *Part, m: *const wire.Message) void {
        if (bus.fromBus(m)) {
            if (m.is(bus.bus_name, "NameAcquired") and eql(u8, m.signature, "s")) {
                var r = m.body();
                if (eql(u8, r.string() catch return, watcher_name)) p.watch();
            }
            return;
        }
        if (eql(u8, m.interface, menu_interface)) {
            if (eql(u8, m.sender, p.hears.slice())) if (p.open) |*o| {
                o.stale = true;
            };
            return;
        }
        if (!eql(u8, m.interface, item_interface[0]) and !eql(u8, m.interface, item_interface[1])) return;
        for (p.items.items) |i| {
            if (eql(u8, i.owner.slice(), m.sender) and eql(u8, i.path.slice(), m.path)) i.stale = true;
        }
    }

    // ── one comes ────────────────────────────────────────────────────────────────────────────

    fn find(p: *const Part, number: u32) ?*Item {
        for (p.items.items) |i| if (i.number == number) return i;
        return null;
    }

    /// Told by `from`: there is one at this place. False: it has no room here, or that is no place.
    fn add(p: *Part, from: []const u8, owner: []const u8, path: []const u8, service: []const u8) bool {
        if (!isUnique(owner) or path.len > 255 or service.len > 255 or !wire.validPath(path)) return false;
        const number = numberOf(owner, path);
        if (p.find(number)) |i| {
            i.stale = true;
            return true;
        }
        // Counted by who says so, or somebody fills an app's places with what it hasn't got.
        var each: usize = 0;
        for (p.items.items) |i| each += @intFromBool(eql(u8, i.from.slice(), from));
        if (each >= most_each) return false;
        // The one that has been silent for longest makes room.
        if (p.items.items.len >= words.most) for (p.items.items) |i| {
            if (i.facts == null) break p.gone(i);
        } else return false;
        const i = p.gpa.create(Item) catch return false;
        i.* = .{ .number = number, .owner = .of(owner), .path = .of(path), .service = .of(service), .from = .of(from) };
        p.items.append(p.gpa, i) catch {
            p.gpa.destroy(i);
            return false;
        };
        p.moved = true;
        const pid = p.link.conn.call(bus.bus_name, bus.bus_path, bus.bus_name, "GetConnectionUnixProcessID", "s", .{from});
        if (!p.pending.expectFromBus(pid, .{ .process = number })) i.met = true;
        p.ask(i);
        p.said("StatusNotifierItemRegistered", i);
        return true;
    }

    fn ask(p: *Part, i: *Item) void {
        i.stale = false;
        i.at = p.now + pause;
        if (i.asked) p.pending.forget(.{ .facts = i.number });
        const serial = p.link.conn.call(i.owner.slice(), i.path.slice(), bus.properties_interface, "GetAll", "s", .{i.interface()});
        i.asked = p.pending.expect(serial, .{ .facts = i.number });
        i.stale = !i.asked;
    }

    /// Tells the bus that one came or went.
    fn said(p: *Part, comptime member: []const u8, i: *const Item) void {
        const c = &p.link.conn;
        var w = c.signal(watcher_path, watcher_name, member, "s");
        var buf: [520]u8 = undefined;
        w.string(std.fmt.bufPrint(&buf, "{s}{s}", .{ i.owner.slice(), i.path.slice() }) catch return);
        _ = c.send(&w);
    }

    fn answered(p: *Part, m: *const wire.Message, tag: Tag) void {
        const good = m.kind == .reply;
        switch (tag) {
            .guid => if (good and eql(u8, m.signature, "s")) {
                var r = m.body();
                p.guid = .of(r.string() catch return);
                p.link.welcomed();
            },
            .ours => {
                p.named = true;
                if (bus.requestNameReply(m)) |r| if (r.owned()) p.watch();
            },
            .owner => |number| for (&p.new) |*q| if (q.*) |n| if (n.number == number) {
                q.* = null;
                if (!good or !eql(u8, m.signature, "s")) return;
                var r = m.body();
                const owner = r.string() catch return;
                _ = p.add(owner, owner, n.path.slice(), n.service.slice());
                return;
            },
            .process => |number| {
                const i = p.find(number) orelse return;
                i.met = true;
                if (good and eql(u8, m.signature, "u")) {
                    var r = m.body();
                    i.process = .look(r.uint32() catch 0);
                }
                p.meet(i);
            },
            .facts => |number| {
                const i = p.find(number) orelse return;
                i.asked = false;
                // Somebody else answers for it: the app itself is asked again.
                if (!bus.fromBus(m) and !eql(u8, m.sender, i.owner.slice())) {
                    i.stale = true;
                    return;
                }
                if (good) if (facts_mod.read(p.gpa, m, p.wanted("item_px"))) |new| {
                    var f = new;
                    if (!f.empty()) {
                        i.tries = 0;
                        var moved = false;
                        if (i.facts) |*was| {
                            if (was.same(&f)) return f.deinit();
                            moved = !eql(u8, was.menu, f.menu);
                            was.deinit();
                        }
                        i.facts = f;
                        if (moved) p.menuMoved(i);
                        if (i.seen()) p.server.owe() else p.meet(i);
                        return;
                    }
                    f.deinit();
                } else |_| {};
                if (i.facts != null) return;
                // Its other name; or it isn't ready yet. After a few times nobody is there.
                i.tries += 1;
                if (i.tries == most_tries) return p.gone(i);
                i.older = !i.older;
                i.stale = true;
                i.at = p.now + if (i.older) 0 else @as(u64, 500 * ms);
            },
            .layout => |number| if (p.open) |*o| if (o.item == number and o.asked) {
                o.asked = false;
                const i = p.find(number) orelse return;
                if (!bus.fromBus(m) and !eql(u8, m.sender, i.owner.slice())) {
                    o.stale = true;
                    return;
                }
                if (!good) return;
                const rows = menu_mod.read(p.gpa, m, p.wanted("row_px")) catch return;
                if (o.rows) |*r| r.deinit();
                o.rows = rows;
                o.news = true;
            },
            .about => |number| if (good and eql(u8, m.signature, "b")) {
                var r = m.body();
                if (r.boolean() catch false) if (p.open) |*o| if (o.item == number) {
                    o.stale = true;
                };
            },
            // Some know only their menu.
            .pressed => |number| if (!good) if (p.find(number)) |i| if (i.by) |g| {
                if (i.facts.?.menu.len > 0) g.say(words.Said{ .only_menu = .{ .item = number } });
            },
        }
    }

    /// Which app it is, once it has said what it is called and the bus has said who it is.
    fn meet(p: *Part, i: *Item) void {
        const f = &(i.facts orelse return);
        if (!i.met or i.app.len > 0) return;
        const process: ?*const who.Process = if (i.process) |*q| q else null;
        p.apps_until = p.now + apps_rest;
        if (p.apps == null) p.apps = Apps.init(p.gpa, p.env) catch null;
        const known = if (p.apps) |*apps| who.app(apps, f.id, process, if (f.title.len > 0) f.title else f.id) else null;
        if (known) |k| {
            i.app = .of(k.id);
            i.known = true;
        } else for ([_][]const u8{ f.id, f.title, if (process) |q| q.program.slice() else "", "unknown" }) |n| if (n.len > 0) {
            i.app = .of(n);
            break;
        };
        if (p.learn(i.app.slice())) kept.keepHeard(p.gpa, p.env, p.heard.items) catch {};
        p.server.owe();
    }
    /// True: it is a new one.
    fn learn(p: *Part, id: []const u8) bool {
        if (id.len == 0 or id.len > 200 or p.heard.items.len >= kept.most_heard) return false;
        for (p.heard.items) |h| if (eql(u8, h, id)) return false;
        const own = p.gpa.dupe(u8, id) catch return false;
        p.heard.append(p.gpa, own) catch {
            p.gpa.free(own);
            return false;
        };
        return true;
    }
    /// It is for the next time we begin, and only as good as the disk.
    fn keep(p: *Part) void {
        p.moved = false;
        p.moved_at = p.now + second;
        var list: [words.most]kept.Place = undefined;
        for (p.items.items, list[0..p.items.items.len]) |i, *o| o.* = .{ i.owner.slice(), i.path.slice(), i.service.slice() };
        kept.keepItems(p.gpa, p.env, p.guid.slice(), list[0..p.items.items.len]) catch {};
    }

    // ── the guests ───────────────────────────────────────────────────────────────────────────

    /// As large as the one who wants the most.
    fn wanted(p: *const Part, comptime which: []const u8) u16 {
        var px: u16 = 0;
        for (p.server.guests.items) |g| px = @max(px, @field(g.mine, which));
        return if (px == 0) @field(Mine{}, which) else px;
    }

    fn went(p: *Part, g: *Guest) void {
        for (p.items.items) |i| if (i.by == g) {
            i.by = null;
        };
        if (p.open) |o| if (o.by == g) p.close();
    }

    fn does(p: *Part, g: *Guest, what: *const words.Asked) void {
        switch (what.*) {
            .size => |s| {
                const was = p.wanted("item_px");
                g.mine = .{ .item_px = std.math.clamp(s.item, 1, words.most_px), .row_px = std.math.clamp(s.row, 1, words.most_px) };
                if (p.wanted("item_px") != was) for (p.items.items) |i| {
                    i.stale = true;
                };
                return;
            },
            .picture => |q| return p.picture(g, q.id),
            else => {},
        }
        const number = switch (what.*) {
            .size, .picture => unreachable,
            inline else => |q| q.item,
        };
        const i = p.find(number) orelse return;
        if (!i.seen() or !p.link.works) return;
        switch (what.*) {
            .size, .picture => unreachable,
            .activate => |c| {
                p.allow(i, c.token);
                i.by = g;
                const serial = p.link.conn.call(i.owner.slice(), i.path.slice(), i.interface(), "Activate", "ii", .{ c.x, c.y });
                // One that hangs would fill the list of those we wait for with its clicks.
                p.pending.forget(.{ .pressed = number });
                _ = p.pending.expect(serial, .{ .pressed = number });
            },
            .secondary => |c| {
                p.allow(i, c.token);
                p.post(i, "SecondaryActivate", "ii", .{ c.x, c.y });
            },
            .scroll => |c| p.post(i, "Scroll", "is", .{ c.by, "vertical" }),
            // One without a menu draws its own, if it can.
            .menu => |c| if (i.facts.?.menu.len > 0) p.openMenu(g, i) else p.post(i, "ContextMenu", "ii", .{ c.x, c.y }),
            .under => |c| {
                p.event(i, c.row, "opened");
                p.about(i, c.row);
            },
            .choose => |c| {
                p.allow(i, c.token);
                p.event(i, c.row, "clicked");
            },
            .closed => if (p.open) |o| if (o.item == number and o.by == g) p.close(),
        }
    }

    /// Those who don't know the newest hear it.
    fn tell(p: *Part) void {
        while (p.server.owed()) |g| {
            for (p.items.items) |i| if (i.seen()) {
                const f = &i.facts.?;
                g.say(words.Said{ .item = .{
                    .number = i.number,
                    .app = i.app.slice(),
                    .known = i.known,
                    .title = f.name(),
                    .status = f.status,
                    .menu = f.menu.len > 0,
                    .only_menu = f.only_menu,
                    .folder = f.folder,
                    .icon = f.usual.name,
                    .icon_points = f.usual.number,
                    .alert = f.alert.name,
                    .alert_points = f.alert.number,
                    .over = f.over.name,
                    .over_points = f.over.number,
                } });
            };
            g.say(words.Said{ .done = {} });
        }
        const o = if (p.open) |*o| o else return;
        // A slow one hears the newest once it has read the last.
        if (!o.news or !o.by.wire.idle()) return;
        o.news = false;
        for (o.rows.?.list) |*r| o.by.say(words.Said{ .row = r.row });
        o.by.say(words.Said{ .menu = .{ .item = o.item } });
    }

    fn picture(p: *Part, g: *Guest, number: u64) void {
        const points: []const u32 = found: {
            if (number == 0) break :found &.{};
            for (p.items.items) |i| if (i.facts) |*f| if (f.picture(number)) |q| break :found q;
            if (p.open) |*o| if (o.rows) |*r| if (r.picture(number)) |q| break :found q;
            break :found &.{};
        };
        const encoder = std.base64.standard.Encoder;
        const bytes = std.mem.sliceAsBytes(points);
        const text = p.gpa.alloc(u8, encoder.calcSize(bytes.len)) catch return;
        defer p.gpa.free(text);
        g.say(words.Said{ .picture = .{ .id = number, .px = @intCast(std.math.sqrt(points.len)), .points = encoder.encode(text, bytes) } });
    }

    // ── what is said to an app ───────────────────────────────────────────────────────────────

    /// Its window may come to the front.
    fn allow(p: *Part, i: *const Item, token: ?[]const u8) void {
        if (token) |t| p.post(i, "ProvideXdgActivationToken", "s", .{t});
    }

    fn openMenu(p: *Part, g: *Guest, i: *const Item) void {
        if (p.open) |*o| {
            // It is on its way.
            if (o.item == i.number and o.by == g and o.asked and p.now < o.at + patience) return;
            p.close();
        }
        p.open = .{ .item = i.number, .by = g };
        p.hear(i);
        p.event(i, 0, "opened");
        p.about(i, 0);
        p.layout(i);
    }
    fn close(p: *Part) void {
        if (p.find(p.open.?.item)) |i| p.event(i, 0, "closed");
        p.unhear();
        p.dropMenu();
    }
    fn dropMenu(p: *Part) void {
        const o = if (p.open) |*o| o else return;
        if (o.rows) |*r| r.deinit();
        p.open = null;
    }
    /// Its menu is somewhere else now, or gone. The open one always has a place: a question to nowhere would cost us the bus.
    fn menuMoved(p: *Part, i: *const Item) void {
        const o = if (p.open) |*o| o else return;
        if (o.item != i.number) return;
        o.stale = true;
        if (i.facts.?.menu.len > 0) return;
        // One without rows is none.
        o.by.say(words.Said{ .menu = .{ .item = i.number } });
        p.unhear();
        p.dropMenu();
    }
    /// Lets it make its rows, if it does that only now.
    fn about(p: *Part, i: *const Item, id: i32) void {
        if (i.facts.?.menu.len == 0) return;
        const serial = p.link.conn.call(i.owner.slice(), i.facts.?.menu, menu_interface, "AboutToShow", "i", .{id});
        const before = p.pending.len();
        p.pending.forget(.{ .about = i.number });
        // The one before might have said yes.
        if (p.pending.len() < before) if (p.open) |*o| if (o.item == i.number) {
            o.stale = true;
        };
        _ = p.pending.expect(serial, .{ .about = i.number });
    }
    fn layout(p: *Part, i: *const Item) void {
        const o = &p.open.?;
        o.stale = false;
        o.at = p.now + pause;
        p.pending.forget(.{ .layout = i.number });
        const serial = p.link.conn.call(i.owner.slice(), i.facts.?.menu, menu_interface, "GetLayout", "iias", .{ @as(i32, 0), @as(i32, -1), &[_][]const u8{} });
        o.asked = p.pending.expect(serial, .{ .layout = i.number });
        o.stale = !o.asked;
    }
    fn event(p: *Part, i: *const Item, id: i32, what: []const u8) void {
        const at = i.facts.?.menu;
        if (at.len == 0) return;
        const c = &p.link.conn;
        var w = c.writer();
        wire.begin(&w, .call, wire.no_reply, c.nextSerial(), .{ .destination = i.owner.slice(), .path = at, .interface = menu_interface, .member = "Event", .signature = "isvu" });
        w.int32(id);
        w.string(what);
        w.variant("i");
        w.int32(0);
        w.uint32(@truncate(p.now / ms));
        _ = c.send(&w);
    }
    /// For what needs no answer.
    fn post(p: *Part, i: *const Item, member: []const u8, comptime signature: []const u8, args: anytype) void {
        const c = &p.link.conn;
        var w = c.writer();
        wire.begin(&w, .call, wire.no_reply, c.nextSerial(), .{ .destination = i.owner.slice(), .path = i.path.slice(), .interface = i.interface(), .member = member, .signature = signature });
        inline for (signature, 0..) |_, k| w.value(signature[k .. k + 1], args[k]);
        _ = c.send(&w);
    }

    /// News of a menu matter only while it is open.
    fn hear(p: *Part, i: *const Item) void {
        if (eql(u8, p.hears.slice(), i.owner.slice())) return;
        p.unhear();
        p.hears = i.owner;
        _ = bus.addMatch(&p.link.conn, .{ .interface = menu_interface, .sender = i.owner.slice() });
    }
    fn unhear(p: *Part) void {
        if (p.hears.len == 0) return;
        if (p.link.works) _ = bus.removeMatch(&p.link.conn, .{ .interface = menu_interface, .sender = p.hears.slice() });
        p.hears = .{};
    }

    /// What is due by now. When to come again.
    fn due(p: *Part) ?u64 {
        var next: ?u64 = null;
        const soon = struct {
            fn soon(n: *?u64, at: u64) void {
                n.* = @min(n.* orelse at, at);
            }
        }.soon;
        if (p.apps) |*a| if (p.now >= p.apps_until) {
            a.deinit();
            p.apps = null;
        } else soon(&next, p.apps_until);
        if (!p.link.works) return next;
        // One that comes and goes all the time is written once a second.
        if (p.moved and p.guid.len > 0) if (p.now >= p.moved_at) p.keep() else soon(&next, p.moved_at);
        var k = p.items.items.len;
        while (k > 0) {
            k -= 1;
            const i = p.items.items[k];
            const silent = i.asked and i.facts == null;
            if (!i.stale and !silent) continue;
            const at = i.at + if (i.asked) patience else 0;
            if (p.now < at) {
                soon(&next, at);
                continue;
            }
            // One that never said what it is hasn't got its place for ever.
            i.tries += @intFromBool(silent);
            if (i.tries == most_tries) p.gone(i) else p.ask(i);
        }
        if (p.open) |*o| if (o.stale) {
            const at = o.at + if (o.asked) patience else 0;
            if (p.now >= at) p.layout(p.find(o.item).?) else soon(&next, at);
        };
        return next;
    }

    // ── what apps ask of us ──────────────────────────────────────────────────────────────────

    fn register(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
        const p: *Part = @ptrCast(@alignCast(ctx));
        const given = try call.args.string();
        const sender = call.message.sender;
        if (!p.crowd.may(sender, p.now)) return call.fail(bus.errors.failed, "too many");
        if (p.place(sender, given)) call.ok() else call.fail(bus.errors.failed, "no place on the bus, or too many");
    }
    fn place(p: *Part, sender: []const u8, given: []const u8) bool {
        if (given.len == 0) return p.add(sender, sender, item_path, "");
        if (given[0] == '/') return p.add(sender, sender, given, "");
        const at = std.mem.findScalar(u8, given, '/') orelse given.len;
        const service = given[0..at];
        const path = if (at < given.len) given[at..] else item_path;
        if (service.len > 255 or path.len > 255) return false;
        if (service[0] == ':') return p.add(sender, service, path, "");
        for (&p.new) |*q| if (q.* == null) {
            p.count +%= 1;
            if (p.pending.expectFromBus(bus.getNameOwner(&p.link.conn, service), .{ .owner = p.count })) q.* = .{ .number = p.count, .service = .of(service), .path = .of(path) };
            return q.* != null;
        };
        return false;
    }
    fn host(_: *anyopaque, call: *bus.Call) wire.Error!void {
        // Another one that shows them, beside us. That is all right.
        call.ok();
    }
    fn get(ctx: *anyopaque, index: usize, w: *wire.Writer) void {
        const p: *Part = @ptrCast(@alignCast(ctx));
        switch (index) {
            0 => {
                const a = w.beginArray(4);
                for (p.items.items) |i| {
                    var buf: [520]u8 = undefined;
                    w.string(std.fmt.bufPrint(&buf, "{s}{s}", .{ i.owner.slice(), i.path.slice() }) catch continue);
                }
                w.endArray(a);
            },
            1 => w.boolean(true),
            else => w.int32(0),
        }
    }

    const watcher: dbus.Interface = .{
        .name = watcher_name,
        .methods = &.{
            .{ .name = "RegisterStatusNotifierItem", .in = "s", .handler = register },
            .{ .name = "RegisterStatusNotifierHost", .in = "s", .handler = host },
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
        .get = get,
    };
};

/// By its place on the bus, so that it is the same after we begin anew.
fn numberOf(owner: []const u8, path: []const u8) u32 {
    var h: std.hash.Wyhash = .init(0);
    h.update(owner);
    h.update(path);
    return @truncate(h.final());
}
