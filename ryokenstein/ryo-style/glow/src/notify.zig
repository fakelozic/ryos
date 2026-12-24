//! The messages of apps: which there are, which show for a moment at the edge of the screen (in decks, one
//! for each app), and what happens to them. The bus brings them (notify_bus.zig) and hears what became of
//! them; notify_view.zig draws them. Every app can send anything, so everything here has a limit.

const std = @import("std");
const zui = @import("zui");
const look = @import("look.zig");
const words_mod = @import("notify_words.zig");
const markup = @import("markup");
const file = @import("notify_file.zig");
const app_mod = @import("app.zig");
const App = app_mod.App;
const Name = app_mod.Name;
const Track = zui.motion.Track;
const Rect = zui.draw.Rect;
const Allocator = std.mem.Allocator;
const Image = zui.draw.canvas.Image;
const sys = zui.os.sys;
const second = std.time.ns_per_s;
const ms = std.time.ns_per_ms;

/// So many are kept. The app with the most loses its oldest first.
pub const most = 100;
pub const most_actions = 8;
/// So many decks show at once, and so many older ones in an open deck.
pub const most_decks = 3;
pub const most_older = 4;
const most_groups = 128;
const never = std.math.maxInt(u64);

/// The picture a message is about is so large.
pub const picture_size = 36;

pub const Urgency = enum { low, normal, critical };

/// What an action is called with, for apps in a Flatpak.
pub const Target = union(enum) { none, words: []const u8, number: struct { sig: u8, bits: u64 } };
pub const Action = struct { key: []const u8, label: []const u8 = "", target: Target = .none };
pub const Reply = struct { hint: []const u8 = "Reply", send: []const u8 = "Send" };

pub const Note = struct {
    /// All its words are in here.
    arena: std.heap.ArenaAllocator,
    id: u32 = 0,
    /// The app it is from: the name of its .desktop file, or what it calls itself.
    app: []const u8 = "",
    name: []const u8 = "",
    /// What its sender called itself.
    said: []const u8 = "",
    /// The app's own picture. `foreign`: only a name or a file the sender told us.
    icon: []const u8 = "",
    foreign: bool = false,
    title: markup.Words = .{},
    body: markup.Words = .{},
    /// What it is about: a face, a cover. Either the picture itself, or the name of a file.
    picture: ?Image = null,
    picture_file: []const u8 = "",
    /// A click on it. Null: it only brings the app to the front.
    default: ?Action = null,
    actions: []const Action = &.{},
    reply: ?Reply = null,
    urgency: Urgency = .normal,
    transient: bool = false,
    /// It stays after something of it was pressed.
    resident: bool = false,
    /// It tells how far something is: news of it don't show again.
    progress: bool = false,
    /// So long it wants to be shown, in thousandths of a second. -1: as we like. 0: until it is closed.
    expire: i32 = -1,
    /// Seconds since 1970.
    at: i64 = 0,
    /// Who sent it on the bus, for as long as they are there.
    sender: []const u8 = "",
    /// It came through the portal: the app, and its own name for this one.
    portal: ?@import("notify_portal.zig").Place = null,
    /// It is ours: the sign in place of an app's picture, and the file it is about. A click opens that.
    sign: ?@import("signs.zig").Name = null,
    file: [:0]const u8 = "",
    /// It wants to be in the list only.
    listed: bool = false,
    /// The app wasn't looked at since.
    unread: bool = true,
    /// Where its lines are: title and words, at the edge of the screen and in the list.
    lays: [4]words_mod.Lay = @splat(.{}),

    pub fn make(gpa: Allocator) error{OutOfMemory}!*Note {
        const n = try gpa.create(Note);
        n.* = .{ .arena = .init(gpa) };
        return n;
    }
    pub fn destroy(n: *Note, gpa: Allocator) void {
        n.arena.deinit();
        gpa.destroy(n);
    }
};

/// Why one is gone, as the protocol counts.
pub const Reason = enum(u32) { expired = 1, dismissed = 2, closed = 3 };

/// For the bus to tell.
pub const Out = struct {
    note: *const Note,
    what: union(enum) {
        closed: Reason,
        /// A button of it, or the message itself. `go`: then its window should come to the front.
        action: struct { act: Action, go: bool },
        reply: []const u8,
    },
};

/// The messages of one app that show at the edge of the screen, the newest in front.
pub const Deck = struct {
    /// Each one that comes is another. 0: none is here.
    number: u8 = 0,
    app: Name = .{},
    /// The oldest first.
    ids: [32]u32 = undefined,
    len: usize = 0,
    /// When it leaves, and how long it stays after the mouse has left it.
    until: u64 = never,
    /// How far it is from the edge.
    y: Track = .{},
    set: bool = false,
    /// 1: moved aside, on its way in.
    aside: Track = .{ .target = 1, .from = 1 },
    /// 1: the older ones show.
    open: Track = .{},
    /// 1: the newest is on its way to its place.
    fresh: Track = .{},
    field: zui.Field = .{},
    /// What is seen of it on its surface, and the card in front.
    seen: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    front: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },

    pub fn has(d: *const Deck, id: u32) bool {
        return std.mem.findScalar(u32, d.ids[0..d.len], id) != null;
    }
};

/// Whether an app's messages are all shown in the list.
pub const Group = struct { app: Name, open: bool = false, fold: Track = .{} };

/// An app that wants no messages shown, a film for example.
pub const Hush = struct { number: u32, sender: Name };

pub const Notes = struct {
    gpa: Allocator,
    /// The newest first.
    all: std.ArrayList(*Note) = .empty,
    /// Gone, but still in the last picture (`bury`).
    dead: std.ArrayList(*Note) = .empty,
    out: std.ArrayList(Out) = .empty,
    next: u32 = 1,
    decks: [most_decks]Deck = @splat(.{}),
    /// The decks from the panel on: the newest first.
    order: [most_decks]u8 = undefined,
    shown: usize = 0,
    numbers: u8 = 0,
    /// The deck the mouse is over, and the one whose field has the keys.
    over: ?u8 = null,
    typing: ?u8 = null,
    /// Something came since the list was open.
    dot: bool = false,
    groups: std.ArrayList(Group) = .empty,
    hushes: std.ArrayList(Hush) = .empty,
    /// The apps that ever sent one.
    heard: std.ArrayList([]const u8) = .empty,
    /// When the list on the disk is written next.
    save_at: ?u64 = null,
    heard_new: bool = false,
    quiet: Track = .{},
    grouped: Track = .{},
    scroll: @import("kit.zig").Scroll = .{},
    /// Where the list is on its surface, while it is open.
    card: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },

    pub fn deinit(s: *Notes) void {
        for (s.all.items) |n| n.destroy(s.gpa);
        for (s.dead.items) |n| n.destroy(s.gpa);
        for (&s.decks) |*d| d.field.deinit(s.gpa);
        for (s.heard.items) |h| s.gpa.free(h);
        s.all.deinit(s.gpa);
        s.dead.deinit(s.gpa);
        s.out.deinit(s.gpa);
        s.groups.deinit(s.gpa);
        s.hushes.deinit(s.gpa);
        s.heard.deinit(s.gpa);
    }

    /// Those that are gone are let go of. Only between two pictures, and when the bus has told it all.
    pub fn bury(s: *Notes) void {
        if (s.out.items.len > 0) return;
        for (s.dead.items) |n| n.destroy(s.gpa);
        s.dead.clearRetainingCapacity();
    }

    pub fn find(s: *const Notes, id: u32) ?*Note {
        for (s.all.items) |n| if (n.id == id) return n;
        return null;
    }
    pub fn newId(s: *Notes) u32 {
        while (true) {
            const id = s.next;
            s.next = if (s.next == std.math.maxInt(u32)) 1 else s.next + 1;
            if (s.find(id) == null) return id;
        }
    }

    /// Do not disturb: because somebody chose it, or because an app asked for it.
    pub fn hushed(s: *const Notes, app: *const App) bool {
        return app.choices().notify.quiet or s.hushes.items.len > 0;
    }
    pub fn setQuiet(s: *Notes, app: *App, on: bool) void {
        if (!on) s.hushes.clearRetainingCapacity();
        var next = app.choices().*;
        next.notify.quiet = on;
        app.store.set(next);
        app.stir();
    }

    pub fn unreadOf(s: *const Notes, id: []const u8) usize {
        var n: usize = 0;
        for (s.all.items) |q| n += @intFromBool(q.unread and std.mem.eql(u8, q.app, id));
        return n;
    }

    /// The window in use is another one: what its app sent was seen.
    pub fn looked(s: *Notes, app: *const App) void {
        const w = app.desk.active() orelse return;
        if (s.all.items.len == 0) return;
        const id = app.ownerOf(w);
        for (s.all.items) |n| if (n.unread and std.mem.eql(u8, n.app, id)) {
            n.unread = false;
            s.save(app.time);
        };
    }

    fn save(s: *Notes, now: u64) void {
        if (s.save_at == null) s.save_at = now + file.rest;
    }

    // ── coming ───────────────────────────────────────────────────────────────────────────────

    /// One came, and is ours from here on. With the number of one that is there, it takes its place.
    pub fn take(s: *Notes, app: *App, n: *Note) void {
        s.accept(app, n) catch n.destroy(s.gpa);
        app.stir();
    }

    fn accept(s: *Notes, app: *App, n: *Note) error{OutOfMemory}!void {
        try s.all.ensureUnusedCapacity(s.gpa, 1);
        try s.dead.ensureUnusedCapacity(s.gpa, 2 + s.all.items.len);
        try s.hear(n.app);
        const p = &app.choices().notify;
        const at_work = if (app.desk.active()) |w| std.mem.eql(u8, app.ownerOf(w), n.app) else false;
        n.unread = !at_work;
        const old: ?usize = for (s.all.items, 0..) |q, i| {
            if (q.id == n.id) break i;
        } else null;
        const was: ?u8 = s.deckOf(n.id);
        var again = true;
        if (old) |i| {
            const q = s.all.orderedRemove(i);
            // The same words once more, or how far something is: that isn't worth a look.
            again = !n.progress and !(std.mem.eql(u8, q.title.text, n.title.text) and std.mem.eql(u8, q.body.text, n.body.text));
            if (!again) n.unread = q.unread;
            s.dead.appendAssumeCapacity(q);
        }
        s.all.insertAssumeCapacity(0, n);
        while (s.all.items.len > most) s.remove(app, s.surplus(), .expired);
        s.save(app.time);
        // What is only for the moment isn't in the list afterwards.
        if (app.open != .bell and again and !n.transient) s.dot = true;

        if (was) |i| {
            s.time(app, i, n);
            return;
        }
        const muted = app_mod.holds(p.muted, n.app);
        const covered = app.desk.covered() and n.urgency != .critical;
        if (s.hushed(app) or muted or covered or app.open == .bell or n.listed or !again) {
            if (n.transient) s.remove(app, n, .expired);
            return;
        }
        s.show(app, n);
    }

    /// The oldest one of the app that has the most.
    fn surplus(s: *const Notes) *Note {
        var best: *Note = s.all.items[s.all.items.len - 1];
        var count: usize = 0;
        for (s.all.items) |n| {
            var c: usize = 0;
            var last = n;
            for (s.all.items) |q| if (std.mem.eql(u8, q.app, n.app)) {
                c += 1;
                last = q;
            };
            if (c >= count) {
                count = c;
                best = last;
            }
        }
        return best;
    }

    fn hear(s: *Notes, id: []const u8) error{OutOfMemory}!void {
        if (id.len == 0 or id.len > 200 or s.heard.items.len >= file.most_heard or app_mod.holds(s.heard.items, id)) return;
        const mine = try s.gpa.dupe(u8, id);
        errdefer s.gpa.free(mine);
        try s.heard.append(s.gpa, mine);
        s.heard_new = true;
    }

    // ── at the edge of the screen ────────────────────────────────────────────────────────────

    fn show(s: *Notes, app: *App, n: *Note) void {
        const grouped = app.choices().notify.group;
        const have: ?u8 = if (!grouped) null else for (s.order[0..s.shown]) |i| {
            const d = &s.decks[i];
            // Somebody is answering there: a new one doesn't push that away.
            if (std.mem.eql(u8, d.app.slice(), n.app) and d.field.text().len == 0 and s.typing != i) break i;
        } else null;
        if (have) |i| {
            const d = &s.decks[i];
            if (d.len == d.ids.len) {
                std.mem.copyForwards(u32, d.ids[0 .. d.len - 1], d.ids[1..d.len]);
                d.len -= 1;
            }
            d.ids[d.len] = n.id;
            d.len += 1;
            d.fresh = .{ .target = 1, .from = 1 };
            d.set = true;
            return s.time(app, i, n);
        }
        if (s.shown == most_decks) s.leave(app, s.order[s.shown - 1], .expired);
        const i: u8 = for (&s.decks, 0..) |*d, k| {
            if (d.number == 0) break @intCast(k);
        } else return;
        s.numbers = if (s.numbers == 255) 1 else s.numbers + 1;
        const d = &s.decks[i];
        const field = d.field;
        d.* = .{ .number = s.numbers, .app = .of(n.app), .field = field };
        d.field.set(s.gpa, "", 0);
        d.ids[0] = n.id;
        d.len = 1;
        std.mem.copyBackwards(u8, s.order[1 .. s.shown + 1], s.order[0..s.shown]);
        s.order[0] = i;
        s.shown += 1;
        s.time(app, i, n);
    }

    /// How long it is there from now on.
    fn time(s: *Notes, app: *App, i: u8, n: *const Note) void {
        const d = &s.decks[i];
        if (s.over == i or s.typing == i) return;
        d.until = if (s.stays(d)) never else app.time + if (n.expire > 0) std.math.clamp(@as(u64, @intCast(n.expire)), 1000, 60_000) * ms else @as(u64, app.choices().notify.stay) * second;
    }
    /// One of them wants to be seen until somebody did something.
    fn stays(s: *const Notes, d: *const Deck) bool {
        for (d.ids[0..d.len]) |id| if (s.find(id)) |n| if (n.urgency == .critical or n.expire == 0) return true;
        return false;
    }

    pub fn deckOf(s: *const Notes, id: u32) ?u8 {
        for (s.order[0..s.shown]) |i| if (s.decks[i].has(id)) return i;
        return null;
    }
    /// The one with the number a surface was made for.
    pub fn deck(s: *Notes, i: usize) ?*Deck {
        return if (i < most_decks and s.decks[i].number != 0) &s.decks[i] else null;
    }

    /// The mouse is over this deck now, or over none.
    pub fn point(s: *Notes, app: *App, i: ?u8) void {
        if (s.over == i) return;
        const before = s.over;
        s.over = i;
        if (before) |b| if (s.typing != b) s.linger(app, b);
        if (i) |k| if (s.deck(k)) |d| {
            d.until = never;
        };
        app.stir();
    }
    /// The mouse or the keys left it: it goes soon.
    fn linger(s: *Notes, app: *App, i: u8) void {
        const d = s.deck(i) orelse return;
        d.until = if (s.stays(d)) never else app.time + 2500 * ms;
    }

    /// Which field has the keys.
    pub fn type_(s: *Notes, app: *App, i: ?u8) void {
        if (s.typing == i) return;
        const before = s.typing;
        s.typing = i;
        if (before) |b| if (s.over != b) s.linger(app, b);
        if (i) |k| if (s.deck(k)) |d| {
            d.until = never;
        };
        app.stir();
    }

    /// A deck leaves. Its messages stay in the list, but not those that were only for the moment.
    pub fn leave(s: *Notes, app: *App, i: u8, why: Reason) void {
        const d = s.deck(i) orelse return;
        const k = std.mem.findScalar(u8, s.order[0..s.shown], i).?;
        std.mem.copyForwards(u8, s.order[k .. s.shown - 1], s.order[k + 1 .. s.shown]);
        s.shown -= 1;
        d.number = 0;
        if (s.over == i) s.over = null;
        if (s.typing == i) s.typing = null;
        const ids = d.ids;
        const len = d.len;
        d.len = 0;
        for (ids[0..len]) |id| if (s.find(id)) |n| if (n.transient) s.remove(app, n, why);
        app.stir();
    }
    pub fn leaveAll(s: *Notes, app: *App) void {
        while (s.shown > 0) s.leave(app, s.order[0], .expired);
    }

    /// What time does. When to come again, or null.
    pub fn step(s: *Notes, app: *App) ?u64 {
        var next: u64 = never;
        var k: usize = 0;
        while (k < s.shown) {
            const d = &s.decks[s.order[k]];
            if (d.until <= app.time) {
                s.leave(app, s.order[k], .expired);
                continue;
            }
            next = @min(next, d.until);
            k += 1;
        }
        if (s.save_at) |at| next = @min(next, at);
        return if (next == never) null else next;
    }

    // ── going ────────────────────────────────────────────────────────────────────────────────

    /// One goes from everywhere, and its sender hears why.
    pub fn remove(s: *Notes, app: *App, n: *Note, why: Reason) void {
        s.tell(.{ .note = n, .what = .{ .closed = why } });
        s.forget(app, n);
    }
    fn forget(s: *Notes, app: *App, n: *Note) void {
        const i = std.mem.findScalar(*Note, s.all.items, n) orelse return;
        _ = s.all.orderedRemove(i);
        // Room for it was made when it came.
        s.dead.append(s.gpa, n) catch {};
        if (s.deckOf(n.id)) |k| {
            const d = &s.decks[k];
            const at = std.mem.findScalar(u32, d.ids[0..d.len], n.id).?;
            std.mem.copyForwards(u32, d.ids[at .. d.len - 1], d.ids[at + 1 .. d.len]);
            d.len -= 1;
            if (d.len == 0) s.leave(app, k, .expired);
        }
        if (s.all.items.len == 0) s.dot = false;
        s.save(app.time);
        app.stir();
    }
    pub fn removeApp(s: *Notes, app: *App, id: []const u8) void {
        const name: Name = .of(id);
        var i = s.all.items.len;
        while (i > 0) {
            i -= 1;
            if (i < s.all.items.len and std.mem.eql(u8, s.all.items[i].app, name.slice())) s.remove(app, s.all.items[i], .dismissed);
        }
    }
    pub fn clear(s: *Notes, app: *App) void {
        while (s.all.items.len > 0) s.remove(app, s.all.items[s.all.items.len - 1], .dismissed);
    }

    fn tell(s: *Notes, o: Out) void {
        if (o.note.sender.len == 0 and o.note.portal == null and o.what == .closed) return;
        s.out.append(s.gpa, o) catch {};
    }

    /// A click on it: what it is about comes to the front. `with`: so do all others of its deck go.
    pub fn go(s: *Notes, app: *App, n: *Note, with: ?u8) void {
        const id: Name = .of(n.app);
        const tells = n.default != null and (n.sender.len > 0 or n.portal != null);
        if (tells) s.tell(.{ .note = n, .what = .{ .action = .{ .act = n.default.?, .go = true } } });
        app.close();
        const file_: ?sys.Path = if (n.file.len > 0) sys.Path.from(n.file) catch null else null;
        if (with) |i| if (s.deck(i)) |d| {
            const ids = d.ids;
            const len = d.len;
            for (ids[0..len]) |o| if (o != n.id) if (s.find(o)) |q| s.remove(app, q, .dismissed);
        };
        if (!n.resident) s.remove(app, n, .dismissed) else if (with) |i| s.leave(app, i, .dismissed);
        for (s.all.items) |q| if (std.mem.eql(u8, q.app, id.slice())) {
            q.unread = false;
        };
        if (file_) |*f| return app.openFile(f);
        // The app brings its window itself. If it doesn't, we do (notify_bus.zig).
        if (!tells and (app.has(id.slice()) or app.apps.find(id.slice()) != null)) app.goTo(id.slice());
        app.note("message", id.slice());
    }

    /// One of its buttons.
    pub fn press(s: *Notes, app: *App, n: *Note, i: usize) void {
        if (i >= n.actions.len) return;
        if (n.file.len > 0) {
            app.showFile(n.file);
            return s.answered(app, n);
        }
        s.tell(.{ .note = n, .what = .{ .action = .{ .act = n.actions[i], .go = false } } });
        s.answered(app, n);
    }
    /// What is in the field goes to the one who wrote.
    pub fn send(s: *Notes, app: *App, i: u8) void {
        const d = s.deck(i) orelse return;
        if (d.len == 0) return;
        const n = s.find(d.ids[d.len - 1]) orelse return;
        const words = std.mem.trim(u8, d.field.text(), " \t\n");
        if (n.reply == null or words.len == 0) return;
        const mine = n.arena.allocator().dupe(u8, words) catch return;
        s.tell(.{ .note = n, .what = .{ .reply = mine } });
        d.field.set(s.gpa, "", 0);
        s.type_(app, null);
        app.note("reply", mine);
        s.answered(app, n);
    }
    fn answered(s: *Notes, app: *App, n: *Note) void {
        const with = s.deckOf(n.id);
        n.unread = false;
        if (!n.resident) s.remove(app, n, .dismissed);
        if (with) |i| s.leave(app, i, .dismissed);
    }

    // ── the list ─────────────────────────────────────────────────────────────────────────────

    pub fn opened(s: *Notes, app: *App) void {
        s.leaveAll(app);
        s.dot = false;
        s.scroll = .{};
        s.groups.clearRetainingCapacity();
        s.save(app.time);
    }

    pub fn group(s: *Notes, id: []const u8) ?*Group {
        for (s.groups.items) |*g| if (std.mem.eql(u8, g.app.slice(), id)) return g;
        if (s.groups.items.len == most_groups) return null;
        s.groups.append(s.gpa, .{ .app = .of(id) }) catch return null;
        return &s.groups.items[s.groups.items.len - 1];
    }

    // ── asking for quiet ─────────────────────────────────────────────────────────────────────

    /// Null: too many already.
    pub fn hush(s: *Notes, app: *App, sender: []const u8) ?u32 {
        if (s.hushes.items.len == 32) return null;
        var number: u32 = 1;
        for (s.hushes.items) |h| number = @max(number, h.number +| 1);
        s.hushes.append(s.gpa, .{ .number = number, .sender = .of(sender) }) catch return null;
        app.stir();
        return number;
    }
    pub fn unhush(s: *Notes, app: *App, number: ?u32, sender: []const u8) void {
        var i = s.hushes.items.len;
        while (i > 0) {
            i -= 1;
            const h = &s.hushes.items[i];
            if (std.mem.eql(u8, h.sender.slice(), sender) and (number == null or number.? == h.number)) {
                _ = s.hushes.orderedRemove(i);
                app.stir();
            }
        }
    }
};
