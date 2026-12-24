//! Windows: what `xdg_surface` and `xdg_toplevel` add to a surface.
//!
//! An app first says "I want a window", we answer with a size and a state (a "configure"), the app
//! says it got that (an "ack") and then draws. A picture before the first ack is a broken rule. A
//! window that takes its picture away starts again from the beginning.
//!
//! A menu (popup) is a window that belongs to another one and moves with it. The app says where
//! it should be (popup.zig); we may close it at any time (`dismiss`).

const std = @import("std");
const zui = @import("zui");
const p = zui.wl.protocol;
const Allocator = std.mem.Allocator;
const Rect = @import("region.zig").Rect;
const Surface = @import("surface.zig").Surface;
const foreign = @import("foreign.zig");
const Positioner = @import("popup.zig").Positioner;
const paint = @import("paint.zig");
const Hit = @import("focus.zig").Hit;
const Server = @import("server.zig").Server;
const arrange = @import("arrange.zig");
const Edges = arrange.Edges;
const trim = @import("trim.zig");
const layer_mod = @import("layer.zig");
const Lock = @import("lock.zig").Lock;
const server_mod = @import("server.zig");
const Dress = @import("scene.zig").Dress;
const Pair = @import("pair.zig").Pair;
const XWin = @import("x11_wm.zig").XWin;

pub const Mode = enum { normal, tiled, maximized, fullscreen };

/// What the person or the app wants a window to be.
pub const Want = struct {
    fullscreen: bool = false,
    maximized: bool = false,
    /// A half or a quarter of the screen.
    tile: Edges = .{},

    pub fn mode(w: Want) Mode {
        return if (w.fullscreen) .fullscreen else if (w.maximized) .maximized else if (!w.tile.none()) .tiled else .normal;
    }
};

/// What an app was told to become.
pub const Goal = struct {
    serial: u32 = 0,
    mode: Mode = .normal,
    /// The place it is meant for, with its title bar. A normal window goes where it is; of its place
    /// only the size counts.
    place: Rect = .{},
    /// It is pulled at these sides, so the others stay where they are.
    pulled: Edges = .{},
    /// It has a title bar of ours.
    framed: bool = false,
    /// Of an X11 window: the size of the picture that belongs to it.
    pixels: [2]i32 = .{ 0, 0 },
};

pub const Window = struct {
    surface: *Surface,
    /// `loose`: an X11 menu, which lies where its app puts it.
    kind: enum { none, window, popup, layer, lock, loose } = .none,
    /// What X11 knows of it, if it is an X11 app's.
    xwin: ?*XWin = null,
    toplevel_id: u32 = 0,
    decoration_id: u32 = 0,
    title: []u8 = &.{},
    app_id: []u8 = &.{},

    /// The part of the surface that counts as the window; shadows are outside. Null: all of it.
    frame: ?Rect = null,
    /// That, cut to what the window and its parts were then.
    fitted: ?Rect = null,
    next_frame: ?Rect = null,

    next_limits: arrange.Limits = .{},
    limits: arrange.Limits = .{},

    want: Want = .{},
    /// Pulled to this place, title bar and all, until the app has drawn it.
    pulled: ?struct { place: Rect, sides: Edges } = null,
    /// The app wants its title bar from us.
    wants_frame: bool = false,
    /// It is the one in use.
    active: bool = false,
    minimized: bool = false,
    /// Its workspace.
    desk: u8 = 0,
    /// When it was used last, in no unit.
    used: u64 = 0,
    /// By this it hangs on a window of another app.
    by: ?*foreign.Taken = null,
    /// The window it is a dialog of.
    over: ?*Window = null,

    /// Something the app must hear about changed.
    news: bool = false,
    /// The app did its first commit, so it may be configured.
    started: bool = false,
    /// It answered a configure, so it may show a picture.
    answered: bool = false,
    sent: std.ArrayList(Sent) = .empty,
    /// When it was asked for a size last.
    asked_at: ?u32 = null,
    /// And during which picture on the screen.
    asked_in: u64 = 0,
    /// The last goal it answered, and the one its picture is drawn for.
    agreed: Goal = .{},
    goal: Goal = .{},

    /// It is on the screen, with its corner here.
    shown: bool = false,
    x: i32 = 0,
    y: i32 = 0,
    /// It has a place of its own. One that starts out filling the screen has none yet.
    placed: bool = false,
    /// Its size at the last commit, without our title bar.
    size: [2]i32 = .{ 0, 0 },
    /// Where it was, and how large, before it filled the screen or a part of it.
    before: ?Rect = null,
    /// A smaller screen pushed it from here to there. When there is room again, it goes back, unless
    /// somebody moved it since.
    pushed: ?struct { from: [2]i32, to: [2]i32 } = null,

    /// It and its page wait for each other.
    pair: ?Pair = null,
    /// While somebody pulls at it: its page. The window is as large as that is, whatever its frame says,
    /// because the two are never at the same size then: a browser's page is a picture behind.
    leads: ?*Surface = null,
    /// Whether that calls all of itself solid, across and down. Then what it calls solid is what it has drawn:
    /// a browser's page may have its new size a picture before it has drawn anything there.
    leads_solid: [2]bool = @splat(false),
    /// When it was last pulled at with that.
    led_at: u32 = 0,

    /// For the panel: a number of its own, and what it heard last.
    number: u32,
    told: ?@import("shell.zig").Told = null,

    /// What it wears, and how it moves.
    dress: Dress = .{},

    /// Only for a layer: where it hangs.
    layer: layer_mod.Layer = .{},
    /// Only on a locked screen: its `ext_session_lock_v1`, or 0 once that is gone, and whether it ever had a picture.
    lock_id: u32 = 0,
    lock_seen: bool = false,

    /// Its open menus, from the bottom to the top.
    menus: std.ArrayList(*Window) = .empty,
    // The rest is for menus only.
    /// Null once that window is gone: it is never shown again.
    parent: ?*Window = null,
    rules: Positioner = .{},
    /// The app asked to put it elsewhere, and named the answer.
    token: ?u32 = null,
    /// Its place, from the parent window's corner: as answered, and as shown.
    agreed_spot: Rect = .{},
    spot: Rect = .{},
    /// We closed it. The app will destroy it.
    closed: bool = false,

    /// What one commit of the surface means for the window. It may count later than it was sent.
    pub const Commit = struct { frame: ?Rect, limits: arrange.Limits, agreed: Goal, spot: Rect, layer: layer_mod.State };

    const Sent = struct { goal: Goal, spot: Rect = .{} };
    /// The most menus opened from one another.
    const max_nested = 16;
    /// Configures an app may leave without an answer.
    const max_sent = 256;
    /// An app that is pulled larger gets this long, in milliseconds, before it is asked again.
    const patience = 100;
    /// Let go, a window waits so long until its frame and its page have the same size.
    const patience_to_meet = 300;
    /// So far outside of a window its edge can be pulled, in units.
    const reach = 8;
    /// The same for a half or a quarter that has no frame of ours: what the next one has at its edge must stay in reach.
    const seam = 5;

    pub fn create(s: *Surface) Allocator.Error!*Window {
        const w = try s.client.gpa().create(Window);
        const server = s.client.server;
        server.numbers +%= 1;
        w.* = .{ .surface = s, .number = server.numbers };
        s.window = w;
        return w;
    }

    pub fn destroy(w: *Window) void {
        const gpa = w.surface.client.gpa();
        const server = w.surface.client.server;
        w.surface.dropWaiting();
        w.reset();
        if (w.xwin) |x| x.lost();
        w.leaveParent();
        const conn = &w.surface.client.conn;
        conn.setData(w.toplevel_id, .none);
        conn.setData(w.decoration_id, .none);
        gpa.free(w.title);
        gpa.free(w.app_id);
        w.menus.deinit(gpa);
        w.sent.deinit(gpa);
        w.dress.deinit(server.gpa);
        w.surface.window = null;
        gpa.destroy(w);
    }

    /// Back to the beginning: not shown, nothing agreed.
    pub fn reset(w: *Window) void {
        const server = w.surface.client.server;
        w.dropPair();
        if (w.kind == .window or w.kind == .layer) server.scene.vanish(server, w, .closed);
        // From the newest on, as apps expect.
        while (w.menus.items.len > 0) {
            const menu = w.menus.items[w.menus.items.len - 1];
            menu.dismiss();
            menu.leaveParent();
        }
        server.focus.dropMenu(w);
        server.focus.forgetWindow(w);
        // Its dialogs belong to the window it belonged to.
        if (w.kind == .window) server.orphan(w);
        foreign.leave(w);
        if (w.shown and w.kind == .window) server.hide(w);
        if (w.shown and w.kind == .popup) server.changed();
        if (w.kind == .layer) server.dropLayer(w);
        if (w.kind == .loose) server.dropLoose(w);
        if (w.kind == .lock) server.lock.drop(server, w);
        w.shown = false;
        w.started = false;
        w.answered = false;
        w.news = false;
        w.sent.clearRetainingCapacity();
        w.want = .{};
        w.pulled = null;
        w.leads = null;
        w.asked_at = null;
        w.minimized = false;
        w.over = null;
        w.by = null;
        w.agreed = .{};
        w.goal = .{};
        w.limits = .{};
        w.next_limits = .{};
        w.placed = false;
        w.size = .{ 0, 0 };
        w.before = null;
        w.frame = null;
        w.fitted = null;
        w.next_frame = null;
        w.layer.told = null;
    }

    // ── menus ────────────────────────────────────────────────────────────────────────────────

    /// Makes it a menu of `parent`. False: menus nest too deep.
    pub fn joinParent(w: *Window, parent: *Window, rules: Positioner) Allocator.Error!bool {
        var n: usize = 0;
        var at: ?*Window = parent;
        while (at) |now| : (at = now.parent) n += 1;
        if (n > max_nested) return false;
        try parent.menus.append(w.surface.client.gpa(), w);
        w.parent = parent;
        w.rules = rules;
        w.kind = .popup;
        w.closed = false;
        w.token = null;
        return true;
    }

    pub fn leaveParent(w: *Window) void {
        const parent = w.parent orelse return;
        w.parent = null;
        if (std.mem.findScalar(*Window, parent.menus.items, w)) |i| _ = parent.menus.orderedRemove(i);
    }

    /// Closes a menu, and first those opened from it.
    pub fn dismiss(w: *Window) void {
        var i = w.menus.items.len;
        while (i > 0) {
            i -= 1;
            w.menus.items[i].dismiss();
        }
        const server = w.surface.client.server;
        server.focus.dropMenu(w);
        if (w.closed) return;
        w.closed = true;
        w.surface.client.conn.send(p.xdg_popup, w.toplevel_id, .{ .popup_done = .{} });
        if (w.shown) server.changed();
        w.shown = false;
    }

    /// The app must hear about a change: a configure goes out at the end of the turn.
    pub fn tell(w: *Window) void {
        w.news = true;
        w.surface.client.news = true;
    }

    /// Changes what it should be. `back` is where it returns to later; null: where it is now.
    pub fn become(w: *Window, to: Want, back: ?Rect) void {
        // An app that asks gets an answer, also when nothing changes.
        w.tell();
        if (std.meta.eql(w.want, to)) return;
        if (w.want.mode() == .normal and w.before == null and w.placed) w.before = back orelse w.place();
        if (to.mode() == .normal) if (back) |b| {
            w.before = b;
        };
        const server = w.surface.client.server;
        if (w.want.mode() != to.mode() or w.want.mode() == .tiled) server.scene.before(server, w);
        // The button for that has another sign now, also when the app is slow.
        if (w.shown and w.want.maximized != to.maximized) server.changed();
        w.want = to;
        w.pulled = null;
        w.leads = null;
        w.cutFrame();
    }

    /// Whether its size may change.
    pub fn resizable(w: *const Window) bool {
        return !w.limits.fixed();
    }

    /// The limits of its app, with the title bar added.
    pub fn outerLimits(w: *const Window) arrange.Limits {
        var l = w.limits;
        l.min[1] +|= w.bar();
        if (l.max[1] != 0) l.max[1] +|= w.bar();
        return l;
    }

    /// The height of our title bar on it.
    pub fn bar(w: *const Window) i32 {
        return barOf(w.goal, w.surface.client.server);
    }

    fn barOf(g: Goal, server: *const Server) i32 {
        return if (g.framed and g.mode != .fullscreen) server.barHeight() else 0;
    }

    /// Whether it is `other` or one of its dialogs.
    pub fn isUnder(w: *const Window, other: *const Window) bool {
        var at: ?*const Window = w;
        while (at) |now| : (at = now.over) if (now == other) return true;
        return false;
    }

    /// The window its dialogs, and theirs, hang on.
    pub fn root(w: *Window) *Window {
        var at = w;
        while (at.over) |up| at = up;
        return at;
    }

    pub fn setText(w: *Window, which: enum { title, app_id }, text: []const u8) Allocator.Error!void {
        const gpa = w.surface.client.gpa();
        const copy = try gpa.dupe(u8, text);
        const at = if (which == .title) &w.title else &w.app_id;
        const same = std.mem.eql(u8, at.*, text);
        gpa.free(at.*);
        at.* = copy;
        // Its title bar shows it, and the windows to choose from.
        const server = w.surface.client.server;
        if (!same and w.shown and (w.bar() > 0 or server.focus.choosing() != null)) server.changed();
    }

    /// The window without its shadow, in the surface's units.
    pub fn inner(w: *const Window) Rect {
        if (w.surface.picture == null) return .{};
        if (w.kind == .layer or w.kind == .lock) {
            const size = w.surface.size().?;
            return .of(0, 0, size[0], size[1]);
        }
        return w.fitted orelse w.surface.around();
    }

    /// The window with our title bar, but without its shadow, on the screen.
    pub fn place(w: *const Window) Rect {
        const in = w.inner();
        const at = w.corner();
        const b = w.bar();
        return .of(at[0], at[1] -| b, in.width(), in.height() +| b);
    }

    /// Where the app's own part begins.
    fn corner(w: *const Window) [2]i32 {
        if (w.kind != .popup) return .{ w.x, w.y +| w.bar() };
        const from: [2]i32 = if (w.parent) |parent| parent.corner() else .{ 0, 0 };
        return .{ from[0] +| w.spot.x0, from[1] +| w.spot.y0 };
    }

    /// Where the surface's own corner is on the screen.
    pub fn origin(w: *const Window) [2]i32 {
        const in = w.inner();
        const at = w.corner();
        return .{ at[0] -| in.x0, at[1] -| in.y0 };
    }

    /// Adds it to what is drawn, from the bottom to the top, but not its menus.
    pub fn collectOwn(w: *Window, list: *paint.List) Allocator.Error!void {
        if (w.xwin) |x| return x.collect(w, list);
        const at = w.origin();
        try w.surface.collect(list, at[0], at[1]);
    }

    pub fn drawn(w: *Window) void {
        w.surface.drawn();
        for (w.menus.items) |menu| if (menu.shown) menu.drawn();
    }

    /// Which of its surfaces is at (x, y) on the screen.
    pub fn pick(w: *Window, x: f64, y: f64) ?Hit {
        var i = w.menus.items.len;
        while (i > 0) {
            i -= 1;
            if (w.menus.items[i].shown) if (w.menus.items[i].pick(x, y)) |hit| return hit;
        }
        // Beside a half there is the next one, not the shadow that this app may think is there.
        if (w.kind == .window and w.goal.mode == .tiled and !trim.holds(w.place(), x, y)) return null;
        const at = w.origin();
        return w.surface.pick(x - @as(f64, @floatFromInt(at[0])), y - @as(f64, @floatFromInt(at[1])));
    }

    /// Which part we draw of it is at (x, y) on the screen: its title bar, or the edge around it.
    pub fn pickOurs(w: *Window, x: f64, y: f64) ?server_mod.Ours {
        const high = w.bar();
        const framed = high > 0;
        if (!framed and (w.kind != .window or w.goal.mode != .tiled)) return null;
        const r = w.place();
        const at = [2]f64{ x - @as(f64, @floatFromInt(r.x0)), y - @as(f64, @floatFromInt(r.y0)) };
        const size = [2]i32{ r.width(), r.height() };
        if (trim.holds(.of(0, 0, size[0], high), at[0], at[1])) {
            if (trim.pickButton(at[0], at[1], size[0], high, w.resizable())) |b| return .{ .window = w, .part = .{ .button = b } };
            return .{ .window = w, .part = .bar };
        }
        // Just outside it can be pulled, but for the sides that lie at the screen's edge.
        if (!w.resizable() or w.goal.mode == .maximized) return null;
        var sides = arrange.edgeAt(at[0], at[1], size, if (framed) reach else seam);
        if (w.goal.mode == .tiled) sides = sides.without(w.want.tile.outer());
        if (sides.none()) return null;
        return .{ .window = w, .part = .{ .side = sides } };
    }

    // ── the talk about sizes ─────────────────────────────────────────────────────────────────

    /// Sends what the app must know, all at once. Called at the end of a turn.
    pub fn configure(w: *Window) Allocator.Error!void {
        if (!w.news or !w.started or w.kind == .none or w.kind == .loose) return;
        // It hears the next thing once it has answered the last.
        if (w.xwin) |x| if (x.waits()) return;
        w.news = false;
        if (w.kind == .popup) return w.configureMenu();
        if (w.kind == .layer) return layer_mod.configure(w);
        if (w.kind == .lock) return Lock.configure(w);
        const client = w.surface.client;
        const server = client.server;
        const conn = &client.conn;
        // The mouse is faster than any app. One size for each picture on the screen: then a browser's page
        // and its frame have the same one, and both come in the same picture. An app that is slow to
        // answer isn't asked again before that.
        if (w.pulled != null and server.focus.pulls(w)) if (w.asked_at) |t| {
            if ((w.asked_in == server.pictures or w.sent.items.len > 0) and server.time -% t < patience) {
                server.focus.ask_again = t +% patience;
                return w.tell();
            }
        };
        const mode = w.want.mode();
        var goal: Goal = .{ .serial = server.nextSerial(), .mode = mode, .framed = w.wants_frame, .place = server.placeOf(w) };
        if (mode == .normal) {
            if (w.pulled) |q| goal.pulled = q.sides;
            // A title bar that comes or goes leaves the app's own part as large as it was.
            if (!goal.place.empty() and goal.framed != w.goal.framed) goal.place.y1 +|= if (goal.framed) server.barHeight() else -server.barHeight();
        }
        if (w.xwin) |x| return x.become(goal);
        try w.noteSent(.{ .goal = goal });
        w.asked_at = server.time;
        w.asked_in = server.pictures;

        const S = p.xdg_toplevel.State;
        const version = if (conn.get(w.toplevel_id)) |o| o.version else 1;
        // All four sides: at each lies the screen's edge or the next window. Told of fewer, Firefox has round corners
        // at the bottom and nothing behind them, and GTK draws a line around it. We see to it that the inner sides
        // can be pulled (`pickOurs`).
        const half = mode == .tiled;
        const all = [_]struct { bool, u32, u32 }{
            .{ w.active, S.activated, 1 },
            .{ w.want.maximized, S.maximized, 1 },
            .{ w.want.fullscreen, S.fullscreen, 1 },
            .{ server.focus.pulls(w), S.resizing, 1 },
            .{ half, S.tiled_left, 2 },
            .{ half, S.tiled_right, 2 },
            .{ half, S.tiled_top, 2 },
            .{ half, S.tiled_bottom, 2 },
            .{ w.shown and !server.visible(w), S.suspended, 6 },
        };
        var states: [all.len]u32 = undefined;
        var n: usize = 0;
        for (all) |state| if (state[0] and version >= state[2]) {
            states[n] = std.mem.nativeToLittle(u32, state[1]);
            n += 1;
        };
        // 0 by 0: as large as the app likes.
        const size: [2]i32 = if (goal.place.empty()) .{ 0, 0 } else .{ goal.place.width(), @max(1, goal.place.height() - barOf(goal, server)) };
        if (!w.answered) {
            const work = server.work();
            conn.send(p.xdg_toplevel, w.toplevel_id, .{ .configure_bounds = .{ .width = work.width(), .height = work.height() - barOf(goal, server) } });
        }
        conn.send(p.xdg_toplevel, w.toplevel_id, .{ .configure = .{ .width = size[0], .height = size[1], .states = .{ .bytes = std.mem.sliceAsBytes(states[0..n]) } } });
        const D = p.zxdg_toplevel_decoration_v1;
        if (w.decoration_id != 0) conn.send(D, w.decoration_id, .{ .configure = .{ .mode = if (w.wants_frame) D.Mode.server_side else D.Mode.client_side } });
        const serial = goal.serial;
        conn.send(p.xdg_surface, w.surface.xdg_id, .{ .configure = .{ .serial = serial } });
    }

    pub fn noteSent(w: *Window, sent: Sent) Allocator.Error!void {
        if (w.sent.items.len == max_sent) _ = w.sent.orderedRemove(0);
        try w.sent.append(w.surface.client.gpa(), sent);
    }

    /// It has the size of this goal already: that counts at once.
    pub fn agree(w: *Window, goal: Goal) void {
        w.agreed = goal;
        // So it does for pictures of that size which wait for the card.
        var later = false;
        for (w.surface.waiting.items) |*ch| if (ch.window) |*what| if (std.meta.eql(what.agreed.pixels, goal.pixels)) {
            what.agreed = goal;
            later = true;
        };
        if (!w.shown or later) return;
        w.fit(goal);
        w.surface.client.server.changed();
    }

    /// The screen's scale changed, and with it how large its picture is in units.
    pub fn reframe(w: *Window) void {
        w.frame = w.next_frame orelse w.frame;
        w.cutFrame();
        if (w.shown) w.fit(w.agreed);
    }

    fn configureMenu(w: *Window) Allocator.Error!void {
        const parent = w.parent orelse return;
        const client = w.surface.client;
        const at = parent.corner();
        const room = client.server.roomFor(w);
        const spot = w.rules.place(.of(room.x0 -| at[0], room.y0 -| at[1], room.width(), room.height()));
        const serial = client.server.nextSerial();
        try w.noteSent(.{ .goal = .{ .serial = serial }, .spot = spot });
        if (w.token) |token| client.conn.send(p.xdg_popup, w.toplevel_id, .{ .repositioned = .{ .token = token } });
        w.token = null;
        client.conn.send(p.xdg_popup, w.toplevel_id, .{ .configure = .{ .x = spot.x0, .y = spot.y0, .width = spot.width(), .height = spot.height() } });
        client.conn.send(p.xdg_surface, w.surface.xdg_id, .{ .configure = .{ .serial = serial } });
    }

    /// False for a serial that was never sent.
    pub fn ack(w: *Window, serial: u32) bool {
        for (w.sent.items, 0..) |sent, i| if (sent.goal.serial == serial) {
            w.agreed = sent.goal;
            w.agreed_spot = sent.spot;
            w.answered = true;
            w.sent.replaceRangeAssumeCapacity(0, i + 1, &.{});
            return true;
        };
        return false;
    }

    // ── the window and its page ──────────────────────────────────────────────────────────────

    /// What they waited for came, or took too long: both count now, the page first.
    pub fn letPairGo(w: *Window) void {
        var pair = w.pair orelse return;
        w.pair = null;
        const c = w.surface.client;
        defer pair.inside.deinit(c);
        defer pair.frame.deinit(c);
        for ([_]*Surface{ pair.page, w.surface }, [_]*@TypeOf(pair.frame){ &pair.inside, &pair.frame }) |s, ch| if (if (s == w.surface) w.leads == null else pair.spoke) s.line(ch) catch |err| switch (err) {
            error.OutOfMemory => c.conn.outOfMemory(),
            error.Failed => unreachable, // Only reading an app's memory fails, and that is done.
        };
    }

    /// Before a commit of it or of its page: from now on the page leads, if somebody pulls at the window.
    pub fn follow(w: *Window) void {
        if (w.leads != null or w.pair != null or !w.surface.client.server.focus.pulls(w)) return;
        const page = Pair.pageIn(w) orelse return;
        const in = w.inner();
        if (page.part.?.x != in.x0 or page.part.?.y != in.y0) return;
        w.leads = page;
        w.leads_solid = .{ page.painted.x0 <= 0 and page.painted.x1 == in.width(), page.painted.y0 <= 0 and page.painted.y1 == in.height() };
        w.led_at = w.surface.client.server.time;
    }

    /// Its page has a new picture, or is gone.
    pub fn pageCame(w: *Window) void {
        w.cutFrame();
        w.fit(w.agreed);
    }

    /// How long its frame and its page may still differ, in milliseconds. Null: they don't have to meet.
    pub fn meetsIn(w: *Window, time: u32) ?u32 {
        if (w.leads == null) return null;
        if (w.surface.client.server.focus.pulls(w)) {
            w.led_at = time;
            return null;
        }
        const left = w.led_at +% patience_to_meet -% time;
        if (left == 0 or left > 1 << 31) return 0;
        const f = w.frame orelse return 0;
        return if (w.leads.?.picture == null or std.meta.eql(f, w.inner())) 0 else left;
    }

    /// Its frame says again how large it is.
    pub fn meet(w: *Window) void {
        w.leads = null;
        w.pageCame();
        w.surface.client.server.changed();
    }

    /// What counts as the window, cut to what there is now.
    fn cutFrame(w: *Window) void {
        if (w.kind != .window or w.surface.picture == null) return;
        if (w.leads) |page| if (page.size()) |size| {
            const wide = if (w.leads_solid[0] and page.painted.x1 > 0) @min(size[0], page.painted.x1) else size[0];
            const high = if (w.leads_solid[1] and page.painted.y1 > 0) @min(size[1], page.painted.y1) else size[1];
            w.fitted = .of(page.part.?.x, page.part.?.y, wide, high);
            return;
        };
        const f = w.frame orelse {
            w.fitted = null;
            return;
        };
        const all = w.surface.around();
        const cut = f.intersect(all);
        w.fitted = if (cut.empty()) all else cut;
    }

    fn dropPair(w: *Window) void {
        var pair = w.pair orelse return;
        w.pair = null;
        pair.inside.deinit(w.surface.client);
        pair.frame.deinit(w.surface.client);
    }

    // ── commits ──────────────────────────────────────────────────────────────────────────────

    /// False if this commit breaks a rule; the app was told.
    pub fn beforeCommit(w: *Window, picture: bool) bool {
        const conn = &w.surface.client.conn;
        if (w.xwin != null) return true;
        if (w.kind == .lock) return Lock.beforeCommit(w, picture);
        if (w.kind == .layer) {
            const L = p.zwlr_layer_surface_v1.Error;
            if (picture and !w.answered) {
                conn.fail(w.toplevel_id, L.invalid_surface_state, "a picture before the first configure was acked", .{});
            } else if (!w.layer.next.complete()) {
                conn.fail(w.toplevel_id, L.invalid_size, "a size of 0 that hangs on one edge only", .{});
            } else return true;
            return false;
        }
        const E = p.xdg_surface.Error;
        if (w.kind == .none and picture) {
            conn.fail(w.surface.xdg_id, E.not_constructed, "a picture for a window that was never made", .{});
            return false;
        }
        if (picture and !w.answered) {
            conn.fail(w.surface.xdg_id, E.unconfigured_buffer, "a picture before the first configure was acked", .{});
            return false;
        }
        return true;
    }

    /// The app commits: what it said so far belongs to that.
    pub fn commit(w: *Window) ?Commit {
        if (w.kind == .none) return null;
        defer w.next_frame = null;
        return .{ .frame = w.next_frame, .limits = w.next_limits, .agreed = w.agreed, .spot = w.agreed_spot, .layer = w.layer.next };
    }

    /// A commit counts now.
    pub fn afterCommit(w: *Window, c: Commit) void {
        if (w.kind == .none) return;
        if (c.frame) |f| w.frame = f;
        w.limits = c.limits;
        const server = w.surface.client.server;
        if (w.kind == .layer) return server.layerCame(w, c.layer);
        if (w.kind == .lock) return server.lock.came(server, w, c.agreed);
        if (w.kind == .loose) return server.looseCame(w);
        if (w.surface.picture == null) {
            // Its window says when it is hidden.
            if (w.xwin != null) return;
            // A first commit without a picture asks for a size. A later one hides the window.
            if (w.shown) return w.reset();
            if (!w.started) {
                w.started = true;
                w.tell();
            }
            return;
        }
        // What the app named is cut to what there is now, once: it stays like that until it names another.
        if (c.frame != null or w.fitted == null or w.leads != null) w.cutFrame();
        if (w.kind == .popup) {
            w.spot = c.spot;
            if (!w.closed and w.parent != null) w.shown = true;
            return;
        }
        w.fit(c.agreed);
        if (!w.shown) {
            server.show(w);
            if (w.xwin) |x| x.appeared();
        }
    }

    /// Where it lies as a window of its own, or did before it filled a part of the screen.
    pub fn lastPlace(w: *const Window) ?Rect {
        if (!w.placed) return null;
        return if (w.goal.mode == .normal) .of(w.x, w.y, w.size[0], w.size[1] +| w.bar()) else w.before;
    }

    /// Its corner after the screen changed: all of `at` stays in sight, as far as there is room.
    pub fn settle(w: *Window, at: Rect, area: Rect) [2]i32 {
        const now = [2]i32{ at.x0, at.y0 };
        const home = if (w.pushed) |q| if (std.meta.eql(q.to, now)) q.from else now else now;
        const to = [2]i32{ @max(area.x0, @min(home[0], area.x1 -| at.width())), @max(area.y0, @min(home[1], area.y1 -| at.height())) };
        w.pushed = if (std.meta.eql(home, to)) null else .{ .from = home, .to = to };
        return to;
    }

    /// The app drew what it agreed to: the window goes where that belongs.
    fn fit(w: *Window, goal: Goal) void {
        const server = w.surface.client.server;
        const was = w.goal;
        const new = goal.serial != was.serial;
        const from: Rect = .of(w.x, w.y, w.size[0], w.size[1] +| barOf(was, server));
        const had = w.shown and w.placed;
        // To another size on its own. In somebody's hand it still follows the hand.
        defer if (had and new and goal.pulled.none() and (goal.mode != was.mode or goal.mode != .normal) and !server.focus.pulls(w)) {
            // A film or a game is one picture in any size, and grows. A page is rebuilt.
            const page = w.surface.content != .video and w.surface.content != .game;
            if (page and (goal.mode == .fullscreen) != (was.mode == .fullscreen)) server.scene.swap(server, w) else server.scene.glide(server, w, from);
        };
        w.goal = goal;
        const in = w.inner();
        const old = w.size;
        w.size = .{ in.width(), in.height() };
        const outer = [2]i32{ in.width(), in.height() +| w.bar() };
        if (goal.mode != .normal) {
            // Until its page has the size of its place, it stays at the sides that don't move.
            const at = if (w.leads == null) goal.place else at: {
                const out = w.want.tile.outer();
                break :at arrange.stay(goal.place, .{ .left = out.right and !out.left, .top = out.bottom and !out.top }, outer);
            };
            if (new and was.mode == .normal and w.placed and w.before == null) w.before = .of(w.x, w.y, old[0], old[1] +| barOf(was, server));
            w.x = at.x0;
            w.y = at.y0;
            return;
        }
        if (was.mode != .normal) if (w.before) |b| {
            w.x = b.x0;
            w.y = b.y0;
            w.placed = true;
        };
        if (w.want.mode() == .normal) w.before = null;
        if (!w.placed) {
            w.x, w.y = server.placeFor(w, outer);
            w.placed = true;
        }
        if (server.focus.carries(w)) return server.focus.carry(server, if (was.mode != .normal) .{ old[0], outer[0] } else null);
        if (new or w.pulled != null) if (!goal.pulled.none()) {
            const r = arrange.stay(goal.place, goal.pulled, outer);
            w.x = r.x0;
            w.y = r.y0;
            // The app had its last word on this size.
            if (w.sent.items.len == 0 and !w.news and w.leads == null and !server.focus.pulls(w)) w.pulled = null;
        };
    }
};

/// Where a new window goes: in the middle, and a step further down for each one whose corner lies there already.
/// One larger than the screen shows its top left corner, where its title is.
pub fn findPlace(screen: Rect, w: i32, h: i32, others: []const Rect) [2]i32 {
    const step = 28;
    const last: [2]i32 = .{ @max(screen.x0, screen.x1 -| w), @max(screen.y0, screen.y1 -| h) };
    var at: [2]i32 = .{ @max(screen.x0, screen.x0 +| @divFloor(screen.width() -| w, 2)), @max(screen.y0, screen.y0 +| @divFloor(screen.height() -| h, 2)) };
    // Each of them can be in the way once; where the screen ends, they lie over each other.
    for (0..others.len) |_| {
        const taken = for (others) |o| {
            if (@abs(o.x0 -| at[0]) < 6 and @abs(o.y0 -| at[1]) < 6) break true;
        } else false;
        if (!taken) break;
        at = .{ @min(at[0] + step, last[0]), @min(at[1] + step, last[1]) };
    }
    return at;
}

test "a new window is in the middle, and never exactly over another" {
    const screen: Rect = .of(0, 40, 1000, 560);
    const mid: Rect = .of(300, 170, 400, 300);
    try std.testing.expectEqual([2]i32{ 300, 170 }, findPlace(screen, 400, 300, &.{.of(0, 40, 200, 200)}));
    try std.testing.expectEqual([2]i32{ 328, 198 }, findPlace(screen, 400, 300, &.{mid}));
    try std.testing.expectEqual([2]i32{ 356, 226 }, findPlace(screen, 400, 300, &.{ .of(328, 198, 10, 10), mid }));
    // At the edge there is no further step.
    try std.testing.expectEqual([2]i32{ 20, 60 }, findPlace(screen, 980, 540, &.{ .of(10, 50, 980, 540), .of(20, 60, 980, 540) }));
    // Larger than the screen: the top left corner is seen.
    try std.testing.expectEqual([2]i32{ 0, 40 }, findPlace(screen, 2000, 900, &.{mid}));
}
