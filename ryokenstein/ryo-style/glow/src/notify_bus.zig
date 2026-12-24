//! The session bus: here apps leave their messages (`org.freedesktop.Notifications`, and the portal's for
//! Flatpaks) and show themselves while they are in the background (tray_bus.zig). One connection does all.
//!
//! Anybody may send anything, as fast as they like. So nothing here waits for anybody; one turn takes a few
//! thousandths of a second at most; who sends too much is told so; and what is asked twice is answered once.

const std = @import("std");
const zui = @import("zui");
const notify = @import("notify.zig");
const words = @import("notify_words.zig");
const file = @import("notify_file.zig");
const pictures = @import("notify_pictures.zig");
const who = @import("notify_who.zig");
const portal = @import("notify_portal.zig");
const looks = @import("looks_portal.zig");
const tray_bus = @import("tray_bus.zig");
const awake = @import("awake.zig");
const Tickets = @import("notify_ticket.zig").Tickets;
const app_mod = @import("app.zig");
const App = app_mod.App;
const Name = app_mod.Name;
const Note = notify.Note;
const dbus = zui.dbus;
const wire = dbus.wire;
const bus = dbus.bus;
const sys = zui.os.sys;
const linux = std.os.linux;
const eql = std.mem.eql;
const ms = std.time.ns_per_ms;
const second = std.time.ns_per_s;

pub const name = "org.freedesktop.Notifications";
pub const path = "/org/freedesktop/Notifications";
const interface = name;

/// The largest message that is read: a picture of 2048 × 2048, and some words. It is only address space
/// until something so large comes, and given back after.
const in_size = 17 << 20;
/// More than this is given back.
const in_kept = 128 << 10;
/// So long one turn lasts at most.
const turn = 4 * ms;

/// The most of a title and of the words that is kept.
pub const most_title = 300;
pub const most_body = 2000;
const most_drafts = 32;
const most_jobs = 8;
const most_senders = 48;

pub const Tag = union(enum) {
    /// Whether a name is ours.
    name: enum { notify, portal, watcher, screen, power },
    guid,
    /// Which process sent draft number …
    process: u32,
    /// Whether the sender of a job is still there.
    alive: u32,
    tray: tray_bus.Tag,
};

/// Somebody who sent something: how much more they may send now, and which app they are.
const Sender = struct {
    unique: Name = .{},
    left: f32 = 0,
    at: u64 = 0,
    /// Null: not asked yet.
    process: ?who.Process = null,
};

/// So many at once, and so many a second after that: from one sender, and from all together.
const burst = [2]f32{ 40, 120 };
const steady = [2]f32{ 8, 24 };

/// A message whose app isn't known yet.
const Draft = struct { note: *Note, number: u32, said: []const u8, hint: []const u8 };

/// Something an app is told as soon as there is a ticket for it.
const Job = struct {
    arena: std.heap.ArenaAllocator,
    number: u32,
    id: u32,
    sender: []const u8,
    app: []const u8,
    portal: ?portal.Place,
    act: notify.Action,
    go: bool,
    ticket: u32 = 0,
    until: u64,
    alive: ?bool = null,
    closing: ?notify.Reason = null,
};

pub const Bus = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    in: []align(std.heap.page_size_min) u8 = &.{},
    out: []u8 = &.{},
    scratch: []u8 = &.{},
    conn: dbus.Conn = undefined,
    works: bool = false,
    /// Without a bus: when to look for one again, and how often that was.
    again: ?u64 = 0,
    tries: u6 = 0,
    app: *App = undefined,
    tickets: ?*Tickets = null,
    pending: bus.Pending(Tag, 192) = .{},
    drafts: std.ArrayList(Draft) = .empty,
    jobs: std.ArrayList(*Job) = .empty,
    senders: [most_senders]Sender = @splat(.{}),
    all: Sender = .{},
    count: u32 = 0,
    guid: Name = .{},
    /// Which bus the messages from the disk were on.
    before: Name = .{},
    /// What programs were told of `Inhibited`.
    hushed: bool = false,
    /// And of how all looks. Null: nobody was told yet, whoever wants to know asks.
    looked: ?looks.Look = null,
    /// The window that comes to the front, unless the app does that itself.
    raise: ?struct { app: Name, at: u64, was: u32 } = null,
    tray: tray_bus.Host = .{},
    awake: awake.Awake = .{},
    server: dbus.Server = undefined,
    objects: [6]*const dbus.Object = undefined,
    mine: dbus.Object = undefined,
    ours: dbus.Object = undefined,
    watcher: dbus.Object = undefined,
    screens: [2]dbus.Object = undefined,
    power: dbus.Object = undefined,
    /// More waits than one turn takes.
    more: bool = false,
    quiet_log: bool = false,

    /// In place: it can't move afterwards.
    pub fn init(s: *Bus, gpa: std.mem.Allocator, env: sys.Environ) void {
        s.* = .{ .gpa = gpa, .env = env };
        s.mine = .{ .path = path, .interfaces = &.{&messages}, .ctx = s };
        s.ours = .{ .path = portal.path, .interfaces = &.{ &portal.interface, &looks.interface, &awake.for_portal }, .ctx = s };
        s.watcher = .{ .path = tray_bus.watcher_path, .interfaces = &.{&tray_bus.watcher}, .ctx = s };
        for (&s.screens, awake.screen_paths) |*o, at| o.* = .{ .path = at, .interfaces = &.{&awake.screen}, .ctx = s };
        s.power = .{ .path = awake.power_path, .interfaces = &.{&awake.power}, .ctx = s };
        s.objects = .{ &s.mine, &s.ours, &s.watcher, &s.screens[0], &s.screens[1], &s.power };
        s.server = .{ .objects = &s.objects };
    }

    pub fn deinit(s: *Bus) void {
        for (s.drafts.items) |d| d.note.destroy(s.gpa);
        for (s.jobs.items) |j| s.free(j);
        s.drafts.deinit(s.gpa);
        s.jobs.deinit(s.gpa);
        s.tray.deinit(s.gpa);
        s.awake.deinit(s.gpa);
        if (s.works) s.conn.close();
        s.empty();
    }
    fn empty(s: *Bus) void {
        if (s.in.len > 0) _ = linux.munmap(s.in.ptr, s.in.len);
        s.gpa.free(s.out);
        s.gpa.free(s.scratch);
        s.in = &.{};
        s.out = &.{};
        s.scratch = &.{};
    }
    fn free(s: *Bus, j: *Job) void {
        if (s.tickets) |t| t.drop(j.ticket);
        j.arena.deinit();
        s.gpa.destroy(j);
    }

    // ── the connection ───────────────────────────────────────────────────────────────────────

    /// Memory for a connection, and the connection itself over it.
    pub fn prepare(s: *Bus) !void {
        if (s.in.len == 0) {
            const got = linux.mmap(null, in_size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true }, -1, 0);
            _ = try sys.check(got);
            s.in = @as([*]align(std.heap.page_size_min) u8, @ptrFromInt(got))[0..in_size];
            s.out = try s.gpa.alloc(u8, 256 << 10);
            s.scratch = try s.gpa.alloc(u8, 64 << 10);
        }
        s.conn = .init(.{ .in = s.in, .out = s.out, .scratch = s.scratch });
    }

    fn connect(s: *Bus, now: u64) void {
        s.again = null;
        const good = if (s.prepare()) |_| (if (s.conn.connectSession(s.env)) |_| true else |_| false) else |_| false;
        if (!good) {
            s.later(now);
            return s.empty();
        }
        s.works = true;
        s.begin();
    }

    /// A few more looks, each later than the one before; then there is none.
    fn later(s: *Bus, now: u64) void {
        s.again = if (s.tries < 8) now + (@as(u64, 1) << s.tries) * second else null;
        s.tries +|= 1;
    }

    /// Says who we are. The calls wait in the buffer until the bus lets us in.
    pub fn begin(s: *Bus) void {
        const c = &s.conn;
        _ = s.pending.expectFromBus(c.call(bus.bus_name, bus.bus_path, bus.bus_name, "GetId", "", .{}), .guid);
        // Who leaves is known at once: their icon goes, and their wish for quiet.
        _ = bus.addMatch(c, .{ .sender = bus.bus_name, .interface = bus.bus_name, .member = "NameOwnerChanged" });
        _ = s.pending.expectFromBus(bus.requestName(c, name, bus.name_flags.allow_replacement), .{ .name = .notify });
        _ = s.pending.expectFromBus(bus.requestName(c, portal.name, 0), .{ .name = .portal });
        _ = s.pending.expectFromBus(bus.requestName(c, awake.screen_name, 0), .{ .name = .screen });
        _ = s.pending.expectFromBus(bus.requestName(c, awake.power_name, 0), .{ .name = .power });
        s.tray.begin(s);
    }

    fn end(s: *Bus, now: u64) void {
        s.conn.close();
        s.works = false;
        s.pending = .{};
        for (s.drafts.items) |d| d.note.destroy(s.gpa);
        s.drafts.clearRetainingCapacity();
        for (s.jobs.items) |j| s.free(j);
        s.jobs.clearRetainingCapacity();
        for (&s.senders) |*q| q.* = .{};
        s.app.notes.hushes.clearRetainingCapacity();
        s.app.notes.out.clearRetainingCapacity();
        s.awake.clear(s.gpa);
        s.tray.end(s);
        s.empty();
        s.later(now);
    }

    pub fn step(s: *Bus, app: *App, loop: *zui.surface.Loop, slot: *?usize) void {
        s.app = app;
        const now = app.time;
        if (!s.works) if (s.again) |at| {
            if (now >= at) s.connect(now) else loop.wakeAt(at);
        };
        if (s.works) {
            var got: i16 = 0;
            if (slot.*) |i| {
                got = loop.ready(i);
                loop.remove(i);
                slot.* = null;
            }
            s.conn.pump(got) catch s.end(now);
        }
        if (s.works) s.take(sys.monoNs() + turn) catch s.end(now);
        if (s.works) {
            slot.* = loop.add(s.conn.fd, s.conn.pollEvents()) catch null;
            if (s.more) loop.wakeAt(now);
        }
        if (s.due()) |at| loop.wakeAt(at);
        if (s.works) s.conn.flush() catch s.end(now);
    }

    /// Everything that came, but no longer than `until`.
    pub fn take(s: *Bus, until: u64) !void {
        s.more = false;
        const peak = s.conn.in_end;
        while (try s.conn.next()) |m| {
            s.message(&m);
            if (sys.monoNs() >= until) {
                s.more = true;
                break;
            }
        }
        // After something large its memory goes back at once.
        if (peak > in_kept and s.conn.in_end - s.conn.in_start < in_kept and !s.more) {
            const rest = s.conn.in_end - s.conn.in_start;
            std.mem.copyForwards(u8, s.in[0..rest], s.in[s.conn.in_start..s.conn.in_end]);
            s.conn.in_start = 0;
            s.conn.in_end = rest;
            _ = linux.madvise(s.in.ptr + in_kept, s.in.len - in_kept, linux.MADV.DONTNEED);
        }
    }

    pub fn message(s: *Bus, m: *const wire.Message) void {
        if (m.kind == .call) {
            if (s.awake.closes(s, m)) return;
            _ = s.server.handle(&s.conn, m);
            return;
        }
        if (bus.nameOwnerChanged(m)) |c| {
            if (c.new.len == 0) {
                if (c.name.len > 0 and c.name[0] == ':') s.left(c.name);
            }
            return s.tray.owner(s, &c);
        }
        if (m.kind == .signal) return s.tray.signal(s, m);
        const tag = s.pending.take(m) orelse return;
        s.answered(m, tag);
    }

    fn answered(s: *Bus, m: *const wire.Message, tag: Tag) void {
        const good = m.kind == .reply;
        switch (tag) {
            .name => |n| if (bus.requestNameReply(m)) |r| {
                if (n == .watcher) return s.tray.named(s, r);
                if (!r.owned() and n == .notify and !s.quiet_log) std.debug.print("ryo-panel: another program shows the messages of apps; this one waits for its turn\n", .{});
            },
            .guid => if (good and eql(u8, m.signature, "s")) {
                var r = m.body();
                s.guid = .of(r.string() catch return);
                s.tries = 0;
                // On another bus the old senders are strangers.
                if (!eql(u8, s.guid.slice(), s.before.slice())) for (s.app.notes.all.items) |n| {
                    if (n.sender.len > 0 and s.before.len > 0) n.sender = "";
                };
                s.before = s.guid;
            },
            .process => |number| {
                const k = for (s.drafts.items, 0..) |*d, i| {
                    if (d.number == number) break i;
                } else return;
                const d = s.drafts.orderedRemove(k);
                var process: ?who.Process = null;
                if (good and eql(u8, m.signature, "u")) {
                    var r = m.body();
                    process = .look(r.uint32() catch 0);
                    if (s.senderOf(d.note.sender)) |q| q.process = process;
                }
                s.finish(d, if (process) |*p| p else null);
            },
            .alive => |number| for (s.jobs.items) |j| {
                if (j.number != number) continue;
                var there = false;
                if (good and eql(u8, m.signature, "b")) {
                    var r = m.body();
                    there = r.boolean() catch false;
                }
                j.alive = there;
                return;
            },
            .tray => |t| s.tray.answered(s, m, t),
        }
    }

    /// Somebody left the bus.
    fn left(s: *Bus, unique: []const u8) void {
        for (&s.senders) |*q| if (eql(u8, q.unique.slice(), unique)) {
            q.* = .{};
        };
        s.app.notes.unhush(s.app, null, unique);
        s.awake.left(s, unique);
        s.tray.left(s, unique);
    }

    pub fn nextNumber(s: *Bus) u32 {
        s.count +%= 1;
        return s.count;
    }

    // ── who sends, and how much ──────────────────────────────────────────────────────────────

    fn senderOf(s: *Bus, unique: []const u8) ?*Sender {
        for (&s.senders) |*q| if (q.unique.len > 0 and eql(u8, q.unique.slice(), unique)) return q;
        return null;
    }
    fn meet(s: *Bus, unique: []const u8) *Sender {
        if (s.senderOf(unique)) |q| return q;
        var oldest = &s.senders[0];
        for (&s.senders) |*q| if (q.at < oldest.at) {
            oldest = q;
        };
        oldest.* = .{ .unique = .of(unique), .left = burst[0], .at = s.app.time };
        return oldest;
    }
    fn fill(q: *Sender, now: u64, k: usize) void {
        const passed = @as(f32, @floatFromInt(now -| q.at)) / second;
        q.left = @min(burst[k], if (q.at == 0) burst[k] else q.left + passed * steady[k]);
        q.at = @max(1, now);
    }
    /// Whether one more is all right now.
    pub fn may(s: *Bus, unique: []const u8) bool {
        const q = s.meet(unique);
        fill(q, s.app.time, 0);
        fill(&s.all, s.app.time, 1);
        if (q.left < 1 or s.all.left < 1) return false;
        q.left -= 1;
        s.all.left -= 1;
        return true;
    }

    // ── a message comes ──────────────────────────────────────────────────────────────────────

    fn capabilities(_: *anyopaque, call: *bus.Call) wire.Error!void {
        var w = call.reply("as");
        const a = w.beginArray(4);
        // Not "sound": who hears that leaves its own sound to us, and stays silent.
        for ([_][]const u8{ "actions", "body", "body-hyperlinks", "body-markup", "icon-static", "inhibitions", "inline-reply", "persistence" }) |c| w.string(c);
        w.endArray(a);
        _ = call.send(&w);
    }
    fn information(_: *anyopaque, call: *bus.Call) wire.Error!void {
        var w = call.reply("ssss");
        for ([_][]const u8{ "Ryokenstein", "RyOS", "1.0", "1.3" }) |c| w.string(c);
        _ = call.send(&w);
    }

    fn notifyCalled(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
        const s: *Bus = @ptrCast(@alignCast(ctx));
        const m = call.message;
        if (!s.may(m.sender)) return call.fail("org.freedesktop.Notifications.Error.ExcessNotificationGeneration", "too many messages");
        const n = Note.make(s.gpa) catch return call.fail(bus.errors.failed, "no memory");
        var hint: []const u8 = "";
        const d = s.read(n, &call.args, &hint) catch |err| {
            n.destroy(s.gpa);
            return switch (err) {
                error.OutOfMemory => call.fail(bus.errors.failed, "no memory"),
                else => |e| e,
            };
        };
        n.sender = n.arena.allocator().dupe(u8, m.sender) catch "";
        var w = call.reply("u");
        w.uint32(n.id);
        _ = call.send(&w);
        s.identify(.{ .note = n, .number = s.nextNumber(), .said = d, .hint = hint });
    }

    /// Reads what was sent into `n`. Gives back the name it gave.
    fn read(s: *Bus, n: *Note, r: *wire.Reader, hint: *[]const u8) !([]const u8) {
        const a = n.arena.allocator();
        const said = try words.plain(a, try r.string(), 80);
        const replaces = try r.uint32();
        const icon = try r.string();
        n.title = try words.bold(a, try words.plain(a, try r.string(), most_title));
        n.body = try words.read(a, try r.string(), most_body);

        const actions = try r.arrayEnd(4);
        var list: std.ArrayList(notify.Action) = .empty;
        while (r.pos < actions) {
            const key = try r.string();
            if (r.pos >= actions) break;
            const label = try r.string();
            if (key.len == 0 or key.len > 256) continue;
            const act: notify.Action = .{ .key = try a.dupe(u8, key), .label = try words.plain(a, label, 60) };
            if (eql(u8, key, "default")) n.default = act else if (eql(u8, key, "inline-reply")) n.reply = .{ .send = if (act.label.len > 0 and act.label.len <= 16 and !eql(u8, act.label, "Reply")) act.label else "Send" } else if (act.label.len > 0 and list.items.len < notify.most_actions) try list.append(a, act);
        }
        n.actions = list.items;

        var best: enum { none, old, path, data } = .none;
        const hints = try r.arrayEnd(8);
        while (r.pos < hints) {
            try r.alignTo(8);
            const key = try r.string();
            const sig = try r.variant();
            if (eql(u8, sig, "s")) {
                const v = try r.string();
                if (eql(u8, key, "desktop-entry")) {
                    if (v.len <= 256) hint.* = try a.dupe(u8, v);
                } else if (eql(u8, key, "image-path") or eql(u8, key, "image_path")) {
                    if (best != .data and v.len > 0 and v.len <= 1000) {
                        n.picture_file = try a.dupe(u8, v);
                        best = .path;
                    }
                } else if (eql(u8, key, "x-kde-reply-placeholder-text")) {
                    if (n.reply) |*q| if (v.len > 0) {
                        q.hint = try words.plain(a, v, 60);
                    };
                } else if (eql(u8, key, "x-kde-reply-submit-button-text")) {
                    if (n.reply) |*q| if (v.len > 0 and v.len <= 16) {
                        q.send = try words.plain(a, v, 16);
                    };
                }
            } else if (eql(u8, sig, "(iiibiiay)")) {
                const kind: @TypeOf(best) = if (eql(u8, key, "image-data") or eql(u8, key, "image_data")) .data else if (eql(u8, key, "icon_data")) .old else .none;
                const image = try pixelsOf(r);
                if (kind == .none or @backingInt(kind) <= @backingInt(best)) continue;
                if (s.picture(a, image)) |p| {
                    n.picture = p;
                    best = kind;
                }
            } else if (numberOf(r, sig) catch |e| return e) |v| {
                if (eql(u8, key, "urgency")) n.urgency = switch (v) {
                    0 => .low,
                    2 => .critical,
                    else => .normal,
                } else if (eql(u8, key, "transient")) n.transient = v != 0 else if (eql(u8, key, "resident")) n.resident = v != 0 else if (eql(u8, key, "value")) n.progress = true;
            } else try r.skip(sig);
        }
        if (best == .path) n.picture = null;
        n.expire = try r.int32();
        if (n.expire < -1) n.expire = -1;
        // The older way to name a picture. It is the app's own if we don't know the app (`finish`).
        if (icon.len > 0 and icon.len <= 1000) n.icon = try a.dupe(u8, icon);
        n.at = @intCast(sys.wallNs() / second);
        // Only what the same program sent before can be replaced.
        n.said = said;
        const notes = &s.app.notes;
        if (replaces != 0) {
            const free_ = if (notes.find(replaces)) |q| eql(u8, q.said, said) else for (s.drafts.items) |*q| {
                if (q.note.id == replaces) break eql(u8, q.said, said);
            } else true;
            n.id = if (free_) replaces else notes.newId();
        } else n.id = notes.newId();
        return said;
    }

    const Pixels = struct { w: i32, h: i32, stride: i32, bits: i32, channels: i32, data: []const u8 };
    fn pixelsOf(r: *wire.Reader) wire.Error!Pixels {
        try r.alignTo(8);
        const w = try r.int32();
        const h = try r.int32();
        const stride = try r.int32();
        _ = try r.boolean();
        const bits = try r.int32();
        const channels = try r.int32();
        const last = try r.arrayEnd(1);
        defer r.pos = last;
        return .{ .w = w, .h = h, .stride = stride, .bits = bits, .channels = channels, .data = r.data[r.pos..last] };
    }
    fn picture(s: *Bus, a: std.mem.Allocator, p: Pixels) ?zui.draw.canvas.Image {
        if (p.w <= 0 or p.h <= 0 or p.stride <= 0 or p.bits != 8 or p.channels < 3 or p.channels > 4) return null;
        const px = s.app.pixels(notify.picture_size);
        const got = pictures.fit(s.gpa, p.data, @intCast(p.w), @intCast(p.h), @intCast(p.stride), @intCast(p.channels), .rgba, px) orelse return null;
        // What it took to make them isn't kept with the message, only they are.
        defer s.gpa.free(got);
        return .{ .pixels = a.dupe(u32, got) catch return null, .width = px, .height = px, .id = pictures.newId() };
    }

    /// Finds out whose it is, at once or when the bus has told us.
    pub fn identify(s: *Bus, d: Draft) void {
        if (who.byHint(&s.app.apps, d.hint) != null) return s.finish(d, null);
        if (s.senderOf(d.note.sender)) |q| if (q.process) |*p| return s.finish(d, p);
        if (s.drafts.items.len >= most_drafts) return s.finish(d, null);
        s.drafts.append(s.gpa, d) catch return s.finish(d, null);
        const serial = s.conn.call(bus.bus_name, bus.bus_path, bus.bus_name, "GetConnectionUnixProcessID", "s", .{d.note.sender});
        if (!s.pending.expectFromBus(serial, .{ .process = d.number })) {
            _ = s.drafts.pop();
            s.finish(d, null);
        }
    }

    pub fn finish(s: *Bus, d: Draft, process: ?*const who.Process) void {
        const n = d.note;
        const a = n.arena.allocator();
        if (who.app(&s.app.apps, d.hint, process, d.said)) |known| {
            // Its own picture. Another one it named is what the message is about.
            const other = n.icon.len > 0 and !eql(u8, n.icon, known.icon) and !eql(u8, n.icon, known.id);
            if (other and n.picture == null and n.picture_file.len == 0) n.picture_file = n.icon;
            n.app = a.dupe(u8, known.id) catch "";
            n.name = a.dupe(u8, known.name) catch "";
            n.icon = a.dupe(u8, known.icon) catch "";
        } else {
            const given = if (d.said.len > 0) d.said else if (process) |p| (words.plain(a, p.program.slice(), 80) catch "") else "";
            n.app = if (given.len > 0) given else "unknown";
            n.name = if (given.len > 0) given else "Unknown app";
            n.foreign = true;
        }
        for ([_]*[]const u8{ &n.icon, &n.picture_file }) |f| if (std.mem.startsWith(u8, f.*, "file:")) {
            f.* = pictures.pathOf(a, f.*) orelse "";
        };
        if (n.app.len == 0) return n.destroy(s.gpa);
        s.app.pictures.renew(n.picture_file);
        s.app.notes.take(s.app, n);
    }

    fn close(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
        const s: *Bus = @ptrCast(@alignCast(ctx));
        const id = try call.args.uint32();
        s.closeId(id);
        call.ok();
    }
    pub fn closeId(s: *Bus, id: u32) void {
        for (s.drafts.items, 0..) |d, i| if (d.note.id == id) {
            s.closed(id, d.note.sender, .closed);
            d.note.destroy(s.gpa);
            _ = s.drafts.orderedRemove(i);
            return;
        };
        if (s.app.notes.find(id)) |n| s.app.notes.remove(s.app, n, .closed);
    }

    fn inhibit(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
        const s: *Bus = @ptrCast(@alignCast(ctx));
        const number_ = s.app.notes.hush(s.app, call.message.sender) orelse return call.fail(bus.errors.failed, "too many");
        var w = call.reply("u");
        w.uint32(number_);
        _ = call.send(&w);
    }
    fn uninhibit(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
        const s: *Bus = @ptrCast(@alignCast(ctx));
        s.app.notes.unhush(s.app, try call.args.uint32(), call.message.sender);
        call.ok();
    }
    fn property(ctx: *anyopaque, _: usize, w: *wire.Writer) void {
        const s: *Bus = @ptrCast(@alignCast(ctx));
        w.boolean(s.app.notes.hushed(s.app));
    }

    const messages: dbus.Interface = .{
        .name = interface,
        .methods = &.{
            .{ .name = "GetCapabilities", .out = "as", .handler = capabilities },
            .{ .name = "Notify", .in = "susssasa{sv}i", .out = "u", .handler = notifyCalled },
            .{ .name = "CloseNotification", .in = "u", .handler = close },
            .{ .name = "GetServerInformation", .out = "ssss", .handler = information },
            .{ .name = "Inhibit", .in = "ssa{sv}", .out = "u", .handler = inhibit },
            .{ .name = "UnInhibit", .in = "u", .handler = uninhibit },
        },
        .signals = &.{
            .{ .name = "NotificationClosed", .args = "uu" },
            .{ .name = "ActionInvoked", .args = "us" },
            .{ .name = "ActivationToken", .args = "us" },
            .{ .name = "NotificationReplied", .args = "us" },
        },
        .properties = &.{.{ .name = "Inhibited", .signature = "b" }},
        .get = property,
    };

    // ── what became of them ──────────────────────────────────────────────────────────────────

    fn closed(s: *Bus, id: u32, sender: []const u8, why: notify.Reason) void {
        if (sender.len == 0) return;
        var w = s.conn.signalTo(sender, path, interface, "NotificationClosed", "uu");
        w.uint32(id);
        w.uint32(@backingInt(why));
        _ = s.conn.send(&w);
    }
    fn say(s: *Bus, sender: []const u8, comptime member: []const u8, id: u32, text: []const u8) void {
        var w = s.conn.signalTo(sender, path, interface, member, "us");
        w.uint32(id);
        w.string(text);
        _ = s.conn.send(&w);
    }

    /// Tells what happened since the last time, and does what is due. When to come again.
    pub fn due(s: *Bus) ?u64 {
        const app = s.app;
        const notes = &app.notes;
        for (notes.out.items) |*o| if (s.works) s.tell(o) else switch (o.what) {
            // Nobody there to tell: at least its window comes.
            .action => |a| if (a.go) app.goTo(o.note.app),
            else => {},
        };
        notes.out.clearRetainingCapacity();
        s.awake.due(s);
        const quiet = notes.hushed(app);
        if (quiet != s.hushed) {
            s.hushed = quiet;
            if (s.works) _ = bus.propertiesChanged(&s.conn, &s.mine, &messages, &.{0}, &.{});
        }
        const look: looks.Look = .of(app);
        if (s.looked) |old| if (s.works) looks.changed(s, old, look);
        s.looked = look;
        var next: ?u64 = null;
        var i = s.jobs.items.len;
        while (i > 0) {
            i -= 1;
            const j = s.jobs.items[i];
            if (s.work(j)) {
                _ = s.jobs.orderedRemove(i);
                s.free(j);
            } else next = @min(next orelse j.until, j.until);
        }
        if (s.raise) |r| if (app.time >= r.at) {
            s.raise = null;
            // Only if nothing else came to the front since.
            const now = if (app.desk.active()) |w| w.number else 0;
            const there = if (app.desk.active()) |w| eql(u8, app.ownerOf(w), r.app.slice()) else false;
            if (!there and now == r.was) if (app.windowOf(r.app.slice())) |w| app.desk.raise(w.number);
        } else {
            next = @min(next orelse r.at, r.at);
        };
        if (s.tray.due(s)) |at| next = @min(next orelse at, at);
        return next;
    }

    fn tell(s: *Bus, o: *const notify.Out) void {
        const n = o.note;
        switch (o.what) {
            .closed => |why| {
                // First the app hears what was pressed.
                for (s.jobs.items) |j| if (j.id == n.id) {
                    j.closing = why;
                    return;
                };
                if (n.portal == null) s.closed(n.id, n.sender, why);
            },
            .reply => |text| if (n.sender.len > 0) s.say(n.sender, "NotificationReplied", n.id, text),
            .action => |a| s.begin_(n, a.act, a.go) catch {},
        }
    }

    fn begin_(s: *Bus, n: *const Note, act: notify.Action, go: bool) !void {
        if (s.jobs.items.len >= most_jobs) return;
        try s.jobs.ensureUnusedCapacity(s.gpa, 1);
        const j = try s.gpa.create(Job);
        errdefer s.gpa.destroy(j);
        j.* = .{ .arena = .init(s.gpa), .number = s.nextNumber(), .id = n.id, .sender = "", .app = "", .portal = null, .act = act, .go = go, .until = s.app.time + 300 * ms };
        errdefer j.arena.deinit();
        const a = j.arena.allocator();
        j.sender = try a.dupe(u8, n.sender);
        j.app = try a.dupe(u8, n.app);
        j.act.key = try a.dupe(u8, act.key);
        j.act.label = "";
        if (act.target == .words) j.act.target = .{ .words = try a.dupe(u8, act.target.words) };
        if (n.portal) |p| {
            j.portal = .{ .app = try a.dupe(u8, p.app), .id = try a.dupe(u8, p.id) };
            j.alive = true;
        } else {
            const serial = s.conn.call(bus.bus_name, bus.bus_path, bus.bus_name, "NameHasOwner", "s", .{j.sender});
            if (!s.pending.expectFromBus(serial, .{ .alive = j.number })) j.alive = false;
        }
        if (s.tickets) |t| j.ticket = t.ask(j.app);
        s.jobs.appendAssumeCapacity(j);
    }

    /// True: it is done.
    fn work(s: *Bus, j: *Job) bool {
        const late = s.app.time >= j.until;
        const token: ?[]const u8 = if (s.tickets) |t| t.get(j.ticket) else null;
        const alive = j.alive orelse if (late) false else return false;
        if (!alive) {
            // Its sender is gone, and with it what the message would have done.
            if (j.go) s.app.goTo(j.app);
            return true;
        }
        if (token == null and j.ticket != 0 and !late) return false;
        if (j.portal) |p| portal.invoke(&s.conn, p, j.act, token) else {
            if (token) |t| s.say(j.sender, "ActivationToken", j.id, t);
            s.say(j.sender, "ActionInvoked", j.id, j.act.key);
            if (j.closing) |why| s.closed(j.id, j.sender, why);
        }
        if (j.go) s.raise = .{ .app = .of(j.app), .at = s.app.time + 600 * ms, .was = if (s.app.desk.active()) |w| w.number else 0 };
        return true;
    }
};

/// A number of any kind, or null: it is something else, and still there.
fn numberOf(r: *wire.Reader, sig: []const u8) wire.Error!?i64 {
    if (sig.len != 1) return null;
    return switch (sig[0]) {
        'y' => try r.byte(),
        'b' => @intFromBool(try r.boolean()),
        'n' => try r.int16(),
        'q' => try r.uint16(),
        'i' => try r.int32(),
        'u' => try r.uint32(),
        'x' => try r.int64(),
        't' => std.math.lossyCast(i64, try r.uint64()),
        else => null,
    };
}
