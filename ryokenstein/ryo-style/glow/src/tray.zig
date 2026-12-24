//! Apps that go on in the background, each with an icon. Those somebody wants to see are on the panel, the
//! rest is behind a small arrow. The part `tray` of ryo-cage talks to them; here is what it said last, and what a
//! person makes of it.

const std = @import("std");
const zui = @import("zui");
const part = @import("tray");
const kit = @import("kit.zig");
const look = @import("look.zig");
const app_mod = @import("app.zig");
const Tickets = @import("notify_ticket.zig").Tickets;
const App = app_mod.App;
const Name = app_mod.Name;
const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const Image = zui.draw.canvas.Image;
const Allocator = std.mem.Allocator;
const ms = std.time.ns_per_ms;

pub const Client = part.Client;
pub const Status = part.Status;
pub const Row = part.Row;

pub const icon = 22;
/// Of a picture in a menu.
pub const small = 16;
const wide = 264;
const head = 44;
/// A menu that comes later than this isn't wanted any more.
const patience = 2000 * ms;
/// So long the icons stay when the part breaks: the next one tells the same ones at once.
const without = 3000 * ms;

pub const Item = struct {
    arena: std.heap.ArenaAllocator,
    is: part.Item,

    fn make(gpa: Allocator, said: part.Item) !*Item {
        const i = try gpa.create(Item);
        errdefer gpa.destroy(i);
        i.* = .{ .arena = .init(gpa), .is = said };
        errdefer i.arena.deinit();
        try copyWords(i.arena.allocator(), &i.is);
        return i;
    }
};
/// What was said is only there until the next thing is.
fn copyWords(a: Allocator, it: anytype) !void {
    inline for (@typeInfo(@TypeOf(it.*)).@"struct".field_names) |name| {
        if (@TypeOf(@field(it, name)) == []const u8) @field(it, name) = try a.dupe(u8, @field(it, name));
    }
}

/// The menu of one, as it was told: rows, some with rows of their own under them.
pub const Rows = struct {
    arena: std.heap.ArenaAllocator,
    list: std.ArrayList(Row) = .empty,

    pub fn add(r: *Rows, row: Row) !void {
        var own = row;
        try copyWords(r.arena.allocator(), &own);
        try r.list.append(r.arena.allocator(), own);
    }
    /// Row `i` of those under `parent`.
    pub fn at(r: *const Rows, parent: i32, i: usize) ?*const Row {
        var n: usize = 0;
        for (r.list.items) |*q| if (q.parent == parent) {
            if (n == i) return q;
            n += 1;
        };
        return null;
    }
    pub fn find(r: *const Rows, id: i32) ?*const Row {
        for (r.list.items) |*q| if (q.id == id) return q;
        return null;
    }
};

/// The menu that is open: whose, and under which row we are.
pub const Open = struct {
    item: u32,
    rows: Rows,
    /// The rows somebody went into, the last one is where we are.
    way: [8]i32 = undefined,
    deep: usize = 0,

    pub fn under(o: *const Open) i32 {
        return if (o.deep == 0) 0 else o.way[o.deep - 1];
    }
};

/// Something to press, until there is a ticket for it: with that the app may bring its window to the front.
const Press = struct {
    item: u32,
    what: union(enum) { activate, secondary, row: i32 },
    x: i32 = 0,
    y: i32 = 0,
    /// Null: not asked for yet.
    ticket: ?u32 = null,
    until: u64 = 0,
    /// The menu it was in is closed. The app hears that after what was chosen.
    closes: bool = false,
};
/// Points an app gave. Null: asked for, or there are none (`none`).
const Points = struct { id: u64, image: ?Image = null, none: bool = false };

pub const Tray = struct {
    gpa: Allocator,
    /// Null in scenes: what is asked for goes nowhere.
    line: ?*Client = null,
    tickets: ?*Tickets = null,
    items: std.ArrayList(*Item) = .empty,
    points: std.ArrayList(Points) = .empty,
    menu: ?Open = null,
    /// What the part is just saying, until it is done.
    coming: std.ArrayList(*Item) = .empty,
    coming_rows: ?Rows = null,
    /// The menu that was asked for, and where it opens.
    wanted: ?struct { item: u32, x: f32, y: ?f32, until: u64 } = null,
    presses: [4]?Press = @splat(null),
    /// The sizes the part knows of.
    px: [2]u16 = .{ 0, 0 },
    /// There is no part now: when to give up.
    until: ?u64 = null,
    /// Words that were replaced, but may still be in the last picture.
    old: std.ArrayList(std.heap.ArenaAllocator) = .empty,
    scroll: kit.Scroll = .{},
    menu_scroll: kit.Scroll = .{},

    pub fn deinit(s: *Tray) void {
        for ([_]*std.ArrayList(*Item){ &s.items, &s.coming }) |list| {
            for (list.items) |i| s.free(i);
            list.deinit(s.gpa);
        }
        for (s.points.items) |p| if (p.image) |q| s.gpa.free(q.pixels);
        s.points.deinit(s.gpa);
        if (s.coming_rows) |*r| r.arena.deinit();
        if (s.menu) |*o| o.rows.arena.deinit();
        s.bury();
        s.old.deinit(s.gpa);
    }
    fn free(s: *Tray, i: *Item) void {
        i.arena.deinit();
        s.gpa.destroy(i);
    }

    pub fn bury(s: *Tray) void {
        for (s.old.items) |*a| a.deinit();
        s.old.clearRetainingCapacity();
    }
    fn let(s: *Tray, arena: std.heap.ArenaAllocator) void {
        s.old.append(s.gpa, arena) catch {};
    }

    pub fn find(s: *const Tray, number: u32) ?*Item {
        for (s.items.items) |i| if (i.is.number == number) return i;
        return null;
    }

    // ── what the part says ───────────────────────────────────────────────────────────────────

    /// Takes what the part said.
    pub fn take(s: *Tray, app: *App) void {
        const l = s.line orelse return;
        while (l.next(app.time)) |event| switch (event) {
            .began => s.px = .{ 0, 0 },
            .ended => {
                s.forget();
                s.until = app.time + without;
                // Nobody would hear what is chosen in it.
                if (s.menu) |o| s.shut(app, o.item);
                s.wanted = null;
            },
            .said => |said| s.hear(app, &said) catch {},
        };
        const px = [2]u16{ @intCast(@min(part.most_px, app.pixels(icon))), @intCast(@min(part.most_px, app.pixels(small))) };
        if (l.wire != null and !std.meta.eql(px, s.px)) {
            s.px = px;
            s.ask(.{ .size = .{ .item = px[0], .row = px[1] } });
        }
        if (s.until) |end| if (app.time >= end) {
            s.until = null;
            s.settle(app);
        };
    }
    /// When to come again though nothing was said.
    pub fn deadline(s: *const Tray) ?u64 {
        const next = (s.line orelse return null).deadline() orelse return s.until;
        return @min(next, s.until orelse next);
    }

    pub fn hear(s: *Tray, app: *App, said: *const part.Said) !void {
        switch (said.*) {
            .item => |i| {
                if (s.coming.items.len == part.most) return;
                const own = try Item.make(s.gpa, i);
                s.coming.append(s.gpa, own) catch s.free(own);
            },
            .done => {
                s.until = null;
                s.settle(app);
            },
            .row => |r| {
                if (s.coming_rows == null) s.coming_rows = .{ .arena = .init(s.gpa) };
                if (s.coming_rows.?.list.items.len < part.most_rows) try s.coming_rows.?.add(r);
            },
            .menu => |m| {
                const rows: Rows = s.coming_rows orelse .{ .arena = .init(s.gpa) };
                s.coming_rows = null;
                s.rowsCame(app, m.item, rows);
            },
            // Some know only their menu.
            .only_menu => |m| if (s.wanted == null) if (s.find(m.item)) |i| menuOf(app, i, app.bar.middleOfTray(app, i.is.number), null),
            .picture => |q| for (s.points.items) |*p| if (p.id == q.id and p.image == null) {
                if (part.pointsOf(s.gpa, q.px, q.points)) |got| p.image = .{ .pixels = got, .width = q.px, .height = q.px, .id = @import("pictures").named.newId() } else p.none = true;
                app.stir();
            },
        }
    }
    fn forget(s: *Tray) void {
        for (s.coming.items) |i| s.free(i);
        s.coming.clearRetainingCapacity();
        if (s.coming_rows) |*r| r.arena.deinit();
        s.coming_rows = null;
        // The next part is asked for them again.
        var k = s.points.items.len;
        while (k > 0) {
            k -= 1;
            if (s.points.items[k].image == null) _ = s.points.swapRemove(k);
        }
    }

    /// Those that were told are the ones there are.
    fn settle(s: *Tray, app: *App) void {
        for (s.items.items) |i| {
            s.let(i.arena);
            s.gpa.destroy(i);
        }
        std.mem.swap(std.ArrayList(*Item), &s.items, &s.coming);
        s.coming.clearRetainingCapacity();
        if (s.menu) |o| if (s.find(o.item) == null) s.shut(app, o.item);
        s.collect(app);
        if (app.open == .more and s.count(app, false) == 0) app.close();
        app.stir();
    }
    /// Asks for the pictures that are needed now, and lets go of the others.
    fn collect(s: *Tray, app: *App) void {
        var k = s.points.items.len;
        while (k > 0) {
            k -= 1;
            const p = s.points.items[k];
            if (s.uses(p.id)) continue;
            if (p.image) |q| app.pictures.drop(q.pixels);
            _ = s.points.swapRemove(k);
        }
        for (s.items.items) |i| for ([_]u64{ i.is.icon_points, i.is.alert_points, i.is.over_points }) |id| s.need(id);
        if (s.menu) |*o| for (o.rows.list.items) |*r| s.need(r.points);
    }
    fn uses(s: *const Tray, id: u64) bool {
        for (s.items.items) |i| if (i.is.icon_points == id or i.is.alert_points == id or i.is.over_points == id) return true;
        if (s.menu) |*o| for (o.rows.list.items) |*r| if (r.points == id) return true;
        return false;
    }
    fn need(s: *Tray, id: u64) void {
        if (id == 0) return;
        for (s.points.items) |p| if (p.id == id) return;
        s.points.append(s.gpa, .{ .id = id }) catch return;
        s.ask(.{ .picture = .{ .id = id } });
    }
    pub fn image(s: *const Tray, id: u64) ?Image {
        for (s.points.items) |p| if (p.id == id) return p.image;
        return null;
    }

    fn rowsCame(s: *Tray, app: *App, item: u32, rows: Rows) void {
        var own = rows;
        const opens = if (s.wanted) |w| w.item == item else false;
        const there = if (s.menu) |*o| o.item == item else false;
        if (!opens and !there) return own.arena.deinit();
        if (!opens) {
            if (own.at(0, 0) != null) return s.show(app, item, own);
            // The app took it away.
            own.arena.deinit();
            return s.shut(app, item);
        }
        const w = s.wanted.?;
        s.wanted = null;
        const i = s.find(item);
        if (i == null or app.time > w.until or app.ask != null or app.held != null or own.at(0, 0) == null) {
            own.arena.deinit();
            if (!there) s.ask(.{ .closed = .{ .item = item } });
            return;
        }
        s.show(app, item, own);
        app.menuOfTray(i.?, w.x, w.y);
    }
    /// Its menu has come, or came anew.
    pub fn show(s: *Tray, app: *App, item: u32, rows: Rows) void {
        if (s.menu) |*o| if (o.item == item) {
            s.let(o.rows.arena);
            o.rows = rows;
            // A row we are under may be gone.
            for (o.way[0..o.deep], 0..) |id, k| if (o.rows.find(id) == null) {
                o.deep = k;
                break;
            };
            s.collect(app);
            return app.stir();
        };
        s.close();
        s.menu = .{ .item = item, .rows = rows };
        s.menu_scroll = .{};
        s.collect(app);
        app.stir();
    }
    /// It is gone, and with it what is drawn of its menu.
    fn shut(s: *Tray, app: *App, item: u32) void {
        s.close();
        if (app.menu) |*m| if (m.tray == item) {
            app.menu = null;
        };
        app.stir();
    }
    /// Its menu isn't drawn any more: it is closed.
    pub fn tidy(s: *Tray, app: *const App) void {
        if (s.menu) |*o| if (app.menu == null or app.menu.?.tray != o.item) s.close();
    }
    fn close(s: *Tray) void {
        const o = s.menu orelse return;
        s.let(o.rows.arena);
        s.menu = null;
        for (&s.presses) |*q| if (q.*) |*p| if (p.item == o.item and p.what == .row) {
            p.closes = true;
            return;
        };
        s.ask(.{ .closed = .{ .item = o.item } });
    }

    // ── what is asked of it ──────────────────────────────────────────────────────────────────

    pub fn ask(s: *Tray, asked: part.Asked) void {
        if (s.line) |l| _ = l.ask(asked);
    }
    pub fn press(s: *Tray, p: Press) void {
        // Nobody can press faster than that.
        for (&s.presses) |*q| if (q.* == null) {
            q.* = p;
            return;
        };
    }
    /// What was pressed goes out as soon as there is a ticket. When to come again.
    pub fn due(s: *Tray, app: *const App) ?u64 {
        s.tidy(app);
        var next: ?u64 = null;
        for (&s.presses) |*q| if (q.*) |*p| {
            const i = s.find(p.item);
            if (p.ticket == null) {
                p.ticket = if (s.tickets) |t| t.ask(if (i) |it| it.is.app else "") else 0;
                p.until = app.time + 300 * ms;
            }
            const token: ?[]const u8 = if (s.tickets) |t| t.get(p.ticket.?) else null;
            if (token == null and p.ticket.? != 0 and app.time < p.until) {
                next = @min(next orelse p.until, p.until);
                continue;
            }
            s.ask(switch (p.what) {
                .activate => .{ .activate = .{ .item = p.item, .x = p.x, .y = p.y, .token = token } },
                .secondary => .{ .secondary = .{ .item = p.item, .x = p.x, .y = p.y, .token = token } },
                .row => |id| .{ .choose = .{ .item = p.item, .row = id, .token = token } },
            });
            if (p.closes) s.ask(.{ .closed = .{ .item = p.item } });
            if (s.tickets) |t| t.drop(p.ticket.?);
            q.* = null;
        };
        return next;
    }

    /// Whether it is on the panel itself.
    pub fn kept(app: *const App, i: *const Item) bool {
        return i.is.status != .passive and app_mod.holds(app.choices().tray.keep, i.is.app);
    }
    pub fn count(s: *const Tray, app: *const App, on_panel: bool) usize {
        var n: usize = 0;
        for (s.items.items) |i| n += @intFromBool(kept(app, i) == on_panel);
        return n;
    }
};

/// What it is called: the app's own name, or what it says.
pub fn nameOf(app: *const App, i: *const Item) []const u8 {
    if (i.is.known) if (app.apps.find(i.is.app)) |a| return a.name;
    return if (i.is.title.len > 0) i.is.title else i.is.app;
}

/// Draws its icon, the middle at `x`, `y`.
pub fn draw(ui: *Ui, app: *App, i: *const Item, x: f32, y: f32, size: f32) void {
    const is = &i.is;
    const alert = is.status == .attention and (is.alert.len > 0 or is.alert_points != 0);
    if (!one(ui, app, is.folder, if (alert) is.alert else is.icon, if (alert) is.alert_points else is.icon_points, x, y, size)) {
        const known = if (is.known) app.apps.find(is.app) else null;
        if (known) |a| kit.icon(ui, app, a.icon, a.name, x, y, size, 1) else kit.icon(ui, app, "", nameOf(app, i), x, y, size, 1);
    }
    if (is.over.len > 0 or is.over_points != 0) _ = one(ui, app, is.folder, is.over, is.over_points, x + size / 4, y + size / 4, size / 2);
}

/// False: there is no such picture.
fn one(ui: *Ui, app: *App, folder: []const u8, name: []const u8, points: u64, x: f32, y: f32, size: f32) bool {
    if (name.len > 0) {
        const shape = std.mem.endsWith(u8, name, "-symbolic");
        switch (app.pictures.get(folder, name, app.pixels(size), if (shape) app.pal.txt.pixel() | 0xff000000 else 0)) {
            .coming => return true,
            .image => |image| {
                kit.shown(ui, image, x, y, size, 0);
                return true;
            },
            .none => {},
        }
    }
    for (app.tray.points.items) |p| if (p.id == points) {
        if (p.image) |image| kit.shown(ui, image, x, y, size, 0);
        return !p.none;
    };
    return false;
}

// ── what the arrow opens ─────────────────────────────────────────────────────────────────────

fn high(app: *const App) f32 {
    return head + 4 + 38 * @as(f32, @floatFromInt(app.tray.count(app, false)));
}
pub fn sizeOf(app: *const App) [2]f32 {
    return .{ wide, @min(high(app), app.screen[1] - 64) };
}

pub fn view(ui: *Ui, app: *App, r: Rect) void {
    const s = &app.tray;
    const p = &app.pal;
    kit.element(ui, "head");
    _ = kit.put(ui, kit.style(.bold, 15), "In the background", r.x + 16, r.y + head / 2, .left, null, p.ink);
    _ = kit.gear(ui, app, r.right() - 8 - 28, r.y + head / 2, "panel");
    const area: Rect = .{ .x = r.x, .y = r.y + head, .w = r.w, .h = r.h - head };
    var y = area.y - s.scroll.begin(ui, app, area, high(app) - head);
    defer s.scroll.end(ui, app);
    for (s.items.items) |i| {
        if (Tray.kept(app, i)) continue;
        const q: Rect = .{ .x = r.x + 4, .y = y, .w = r.w - 8, .h = 36 };
        const h = kit.row(ui, app, "background", i.is.number, q);
        draw(ui, app, i, q.x + 12 + 11, y + 18, icon);
        const wants = i.is.status == .attention;
        _ = kit.put(ui, kit.style(.text, 14), nameOf(app, i), q.x + 12 + 22 + 11, y + 18, .left, q.w - 12 - 22 - 11 - 12 - if (wants) @as(f32, 16) else 0, p.txt);
        if (wants) kit.circle(ui, q.right() - 12 - 4, y + 18, 3.5, p.hot);
        y += 38;
        if (h.hit) {
            const on = app.toScreen(q.x + q.w / 2, q.y + 18);
            return press(app, i, on[0], on[1]);
        }
    }
}

/// The left button on one. `y`: on the screen, or null at the panel.
pub fn press(app: *App, i: *const Item, x: f32, y: ?f32) void {
    if (i.is.only_menu and i.is.menu) return menuOf(app, i, x, y);
    app.note("tray", i.is.app);
    const place = toC(app, x, y);
    app.tray.press(.{ .item = i.is.number, .what = .activate, .x = place[0], .y = place[1] });
    app.close();
}
/// The middle button.
pub fn middle(app: *App, i: *const Item, x: f32, y: ?f32) void {
    const place = toC(app, x, y);
    app.tray.press(.{ .item = i.is.number, .what = .secondary, .x = place[0], .y = place[1] });
}
/// Its menu, once it has come.
pub fn menuOf(app: *App, i: *const Item, x: f32, y: ?f32) void {
    // The one before is closed first.
    app.tray.tidy(app);
    if (i.is.menu) app.tray.wanted = .{ .item = i.is.number, .x = x, .y = y, .until = app.time + patience };
    const place = toC(app, x, y);
    app.tray.ask(.{ .menu = .{ .item = i.is.number, .x = place[0], .y = place[1] } });
}
fn toC(app: *const App, x: f32, y: ?f32) [2]i32 {
    const panel: f32 = if (app.low()) app.screen[1] else 0;
    return .{ std.math.lossyCast(i32, @round(x)), std.math.lossyCast(i32, @round(y orelse panel)) };
}

/// The surface of the panel or of the arrow's window: which one is at a place of it.
pub fn at(app: *const App, on_panel: bool, x: f32, y: f32) ?*Item {
    return if (on_panel) app.bar.trayAt(app, x) else under(app, y);
}

/// The one behind the arrow at a place of its surface.
fn under(app: *const App, y_in: f32) ?*Item {
    const y = y_in - look.margin - head + app.tray.scroll.to;
    if (y < 0) return null;
    var k: usize = @intFromFloat(y / 38);
    for (app.tray.items.items) |i| if (!Tray.kept(app, i)) {
        if (k == 0) return i;
        k -= 1;
    };
    return null;
}
