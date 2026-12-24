//! Apps that go on in the background, each with an icon. Those somebody wants to see are on the panel, the
//! rest is behind a small arrow. tray_bus.zig talks to them.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const look = @import("look.zig");
const tray_menu = @import("tray_menu.zig");
const who = @import("notify_who.zig");
const app_mod = @import("app.zig");
const App = app_mod.App;
const Name = app_mod.Name;
const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const Image = zui.draw.canvas.Image;
const Allocator = std.mem.Allocator;

pub const most = 32;
pub const icon = 22;
const wide = 264;
const head = 44;

pub const Status = enum { passive, active, attention };

/// A picture an app gives: by a name, or as pixels.
pub const Picture = struct { name: []const u8 = "", image: ?Image = null };

/// What an app says of itself. All of it is replaced at once.
pub const Facts = struct {
    arena: std.heap.ArenaAllocator,
    id: []const u8 = "",
    title: []const u8 = "",
    tip: []const u8 = "",
    status: Status = .active,
    /// Where it keeps its pictures.
    folder: []const u8 = "",
    usual: Picture = .{},
    attention: Picture = .{},
    overlay: Picture = .{},
    menu: []const u8 = "",
    /// A click only opens its menu.
    only_menu: bool = false,

    fn pictures(f: *Facts) [3]*Picture {
        return .{ &f.usual, &f.attention, &f.overlay };
    }
    /// One that was never drawn, or at the end.
    pub fn free(f: *Facts, gpa: Allocator) void {
        for (f.pictures()) |p| if (p.image) |q| gpa.free(q.pixels);
        f.arena.deinit();
    }
    /// Whether it looks and works the same.
    pub fn same(f: *Facts, g: *Facts) bool {
        inline for (.{ "id", "title", "tip", "folder", "menu" }) |n| if (!std.mem.eql(u8, @field(f, n), @field(g, n))) return false;
        if (f.status != g.status or f.only_menu != g.only_menu) return false;
        for (f.pictures(), g.pictures()) |a, b| {
            if (!std.mem.eql(u8, a.name, b.name) or (a.image == null) != (b.image == null)) return false;
            if (a.image) |q| if (!std.mem.eql(u32, q.pixels, b.image.?.pixels)) return false;
        }
        return true;
    }
};

pub const Item = struct {
    number: u32,
    /// Its place on the bus.
    owner: Name,
    path: Name,
    /// The app: the name of its .desktop file, or what it calls itself.
    app: Name = .{},
    known: bool = false,
    facts: ?Facts = null,
    /// The name it gave for itself on the bus, if that is another one.
    service: Name = .{},
    /// What tray_bus.zig knows of it: who it is, what it was asked, and whether it says something else now.
    process: ?who.Process = null,
    met: bool = false,
    asked: bool = false,
    stale: bool = false,
    at: u64 = 0,
    older: bool = false,
    tries: u8 = 0,

    pub fn seen(i: *const Item) bool {
        return i.facts != null and i.app.len > 0;
    }
};

/// For the bus to do.
pub const Ask = struct {
    item: u32,
    what: union(enum) { activate, secondary, menu, scroll: i32, row: i32, under: i32, closed },
    x: f32 = 0,
    /// Null: at the panel.
    y: ?f32 = null,
};

/// The menu that is open: whose, and under which row we are.
pub const Open = struct {
    item: u32,
    rows: tray_menu.Rows,
    /// The rows somebody went into, the last one is where we are.
    way: [8]i32 = undefined,
    deep: usize = 0,

    pub fn under(o: *const Open) i32 {
        return if (o.deep == 0) 0 else o.way[o.deep - 1];
    }
};

pub const Tray = struct {
    gpa: Allocator,
    items: std.ArrayList(*Item) = .empty,
    asks: std.ArrayList(Ask) = .empty,
    menu: ?Open = null,
    /// Words that were replaced, but may still be in the last picture.
    old: std.ArrayList(std.heap.ArenaAllocator) = .empty,
    heard: std.ArrayList([]const u8) = .empty,
    heard_new: bool = false,
    /// One came or went, which isn't in the file yet; and when that may be written again.
    moved: bool = false,
    moved_at: u64 = 0,
    scroll: kit.Scroll = .{},
    menu_scroll: kit.Scroll = .{},

    pub fn deinit(s: *Tray) void {
        for (s.items.items) |i| {
            if (i.facts) |*f| f.free(s.gpa);
            s.gpa.destroy(i);
        }
        s.items.deinit(s.gpa);
        s.asks.deinit(s.gpa);
        s.close();
        s.bury();
        s.old.deinit(s.gpa);
        for (s.heard.items) |h| s.gpa.free(h);
        s.heard.deinit(s.gpa);
    }

    pub fn bury(s: *Tray) void {
        for (s.old.items) |*a| a.deinit();
        s.old.clearRetainingCapacity();
    }

    fn let(s: *Tray, arena: std.heap.ArenaAllocator) void {
        s.old.append(s.gpa, arena) catch {};
    }

    /// It says something else of itself now.
    pub fn tell(s: *Tray, app: *App, i: *Item, facts: Facts) void {
        if (i.facts) |*f| s.lose(app, f);
        i.facts = facts;
        app.stir();
    }
    fn lose(s: *Tray, app: *App, f: *Facts) void {
        for (f.pictures()) |p| if (p.image) |q| app.pictures.drop(q.pixels);
        s.let(f.arena);
    }
    /// It is gone.
    pub fn remove(s: *Tray, app: *App, i: *Item) void {
        const k = std.mem.findScalar(*Item, s.items.items, i) orelse return;
        _ = s.items.orderedRemove(k);
        s.moved = true;
        if (s.menu) |*o| if (o.item == i.number) {
            s.close();
            if (app.menu) |*m| if (m.tray == i.number) {
                app.menu = null;
            };
        };
        if (i.facts) |*f| s.lose(app, f);
        s.gpa.destroy(i);
        if (app.open == .more and s.count(app, false) == 0) app.close();
        app.stir();
    }

    pub fn find(s: *const Tray, number: u32) ?*Item {
        for (s.items.items) |i| if (i.number == number) return i;
        return null;
    }

    /// Whether it is on the panel itself.
    pub fn kept(app: *const App, i: *const Item) bool {
        return i.seen() and i.facts.?.status != .passive and app_mod.holds(app.choices().tray.keep, i.app.slice());
    }
    pub fn count(s: *const Tray, app: *const App, on_panel: bool) usize {
        var n: usize = 0;
        for (s.items.items) |i| n += @intFromBool(i.seen() and kept(app, i) == on_panel);
        return n;
    }

    pub fn learn(s: *Tray, id: []const u8) void {
        if (id.len == 0 or id.len > 200 or s.heard.items.len >= @import("notify_file.zig").most_heard or app_mod.holds(s.heard.items, id)) return;
        const mine = s.gpa.dupe(u8, id) catch return;
        s.heard.append(s.gpa, mine) catch return s.gpa.free(mine);
        s.heard_new = true;
    }

    pub fn ask(s: *Tray, a: Ask) void {
        // Nobody can press faster than that; a wheel can.
        if (s.asks.items.len < 32) s.asks.append(s.gpa, a) catch {};
    }

    /// Its menu has come, or came anew.
    pub fn show(s: *Tray, app: *App, item: u32, rows: tray_menu.Rows) void {
        if (s.menu) |*o| if (o.item == item) {
            s.let(o.rows.arena);
            o.rows = rows;
            // A row we are under may be gone.
            for (o.way[0..o.deep], 0..) |id, k| if (o.rows.find(id) == null) {
                o.deep = k;
                break;
            };
            return app.stir();
        };
        s.close();
        s.menu = .{ .item = item, .rows = rows };
        s.menu_scroll = .{};
        app.stir();
    }
    /// Its menu isn't drawn any more: it is closed.
    pub fn tidy(s: *Tray, app: *const App) void {
        if (s.menu) |*o| if (app.menu == null or app.menu.?.tray != o.item) s.close();
    }
    pub fn close(s: *Tray) void {
        const o = s.menu orelse return;
        s.let(o.rows.arena);
        s.menu = null;
        s.ask(.{ .item = o.item, .what = .closed });
    }
};

/// What it is called: the app's own name, or what it says.
pub fn nameOf(app: *const App, i: *const Item) []const u8 {
    if (i.known) if (app.apps.find(i.app.slice())) |a| return a.name;
    const f = &(i.facts orelse return i.app.slice());
    for ([_][]const u8{ f.title, f.tip, f.id }) |n| if (n.len > 0) return n;
    return i.app.slice();
}

/// Draws its icon, the middle at `x`, `y`.
pub fn draw(ui: *Ui, app: *App, i: *const Item, x: f32, y: f32, size: f32) void {
    const f = &(i.facts orelse return);
    const main: *const Picture = if (f.status == .attention and (f.attention.name.len > 0 or f.attention.image != null)) &f.attention else &f.usual;
    if (!one(ui, app, f, main, x, y, size)) {
        const known = if (i.known) app.apps.find(i.app.slice()) else null;
        if (known) |a| kit.icon(ui, app, a.icon, a.name, x, y, size, 1) else letter(ui, app, nameOf(app, i), x, y, size);
    }
    if (f.overlay.name.len > 0 or f.overlay.image != null) _ = one(ui, app, f, &f.overlay, x + size / 4, y + size / 4, size / 2);
}
fn letter(ui: *Ui, app: *App, name: []const u8, x: f32, y: f32, size: f32) void {
    kit.icon(ui, app, "", name, x, y, size, 1);
}

/// False: there is no such picture.
fn one(ui: *Ui, app: *App, f: *const Facts, p: *const Picture, x: f32, y: f32, size: f32) bool {
    if (p.name.len > 0) {
        const shape = std.mem.endsWith(u8, p.name, "-symbolic");
        switch (app.pictures.get(f.folder, p.name, app.pixels(size), if (shape) app.pal.txt.pixel() | 0xff000000 else 0)) {
            .coming => return true,
            .image => |image| {
                kit.shown(ui, image, x, y, size, 0);
                return true;
            },
            .none => {},
        }
    }
    kit.shown(ui, p.image orelse return false, x, y, size, 0);
    return true;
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
        if (!i.seen() or Tray.kept(app, i)) continue;
        const q: Rect = .{ .x = r.x + 4, .y = y, .w = r.w - 8, .h = 36 };
        const h = kit.row(ui, app, "background", i.number, q);
        draw(ui, app, i, q.x + 12 + 11, y + 18, icon);
        const wants = i.facts.?.status == .attention;
        _ = kit.put(ui, kit.style(.text, 14), nameOf(app, i), q.x + 12 + 22 + 11, y + 18, .left, q.w - 12 - 22 - 11 - 12 - if (wants) @as(f32, 16) else 0, p.txt);
        if (wants) kit.circle(ui, q.right() - 12 - 4, y + 18, 3.5, p.hot);
        y += 38;
        if (h.hit) {
            const on = app.toScreen(q.x + q.w / 2, q.y + 18);
            return press(app, i, on[0], on[1]);
        }
    }
}

/// The left button on one.
pub fn press(app: *App, i: *const Item, x: f32, y: ?f32) void {
    const f = &(i.facts orelse return);
    if (f.only_menu and f.menu.len > 0) return menuOf(app, i, x, y);
    app.note("tray", i.app.slice());
    app.tray.ask(.{ .item = i.number, .what = .activate, .x = x, .y = y });
    app.close();
}
/// Its menu, once it has come. `y`: on the screen, or it opens at the panel.
pub fn menuOf(app: *App, i: *const Item, x: f32, y: ?f32) void {
    app.tray.ask(.{ .item = i.number, .what = .menu, .x = x, .y = y });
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
    for (app.tray.items.items) |i| if (i.seen() and !Tray.kept(app, i)) {
        if (k == 0) return i;
        k -= 1;
    };
    return null;
}
