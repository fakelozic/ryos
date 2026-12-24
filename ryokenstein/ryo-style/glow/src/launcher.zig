//! The app menu. It opens calm, with only the favourites; a line at its foot opens all apps, as small rows, and
//! leads back. A field finds one by its name, and what else there is to do (deeds.zig). In the corner: what turns the
//! PC off.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const look = @import("look.zig");
const hold = @import("hold.zig");
const deeds = @import("deeds.zig");
const app_mod = @import("app.zig");
const apps_mod = @import("apps");

const App = app_mod.App;
const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const Track = zui.motion.Track;
const put = kit.put;
const style = kit.style;

const wide = 720;
const highest = 720;
/// It isn't lower than this with few favourites.
const lowest = 540;
const field_high = 8 + 38 + 6;
const foot = 44;
const label = 33;
/// The line that opens all apps, with the air around it.
const line_high = 4 + 36 + 6;
const empty = "Open All apps and drag one here to have it at hand.";

/// How apps lie in one of its lists.
const Lay = struct {
    cols: usize,
    /// From one row to the next.
    high: f32,
    gap: f32,
    how: enum { cell, row },

    /// The favourites, and what the field finds.
    fn large(app: *const App) Lay {
        return if (app.choices().launcher == .grid) .{ .cols = 6, .high = 100, .gap = 8, .how = .cell } else .{ .cols = 1, .high = 40, .gap = 2, .how = .row };
    }
    /// All apps: small, with their whole names.
    fn all(app: *const App) Lay {
        return if (app.choices().launcher == .grid) .{ .cols = 3, .high = 44, .gap = 2, .how = .row } else large(app);
    }
    /// Where the one at place `k` is, in what begins at `g`.
    fn at(l: Lay, g: Rect, k: usize) Rect {
        const w = (g.w - 2 * @as(f32, @floatFromInt(l.cols - 1))) / @as(f32, @floatFromInt(l.cols));
        return .{ .x = g.x + @as(f32, @floatFromInt(k % l.cols)) * (w + 2), .y = g.y + @as(f32, @floatFromInt(k / l.cols)) * l.high, .w = w, .h = l.high - l.gap };
    }
    fn rows(l: Lay, n: usize) f32 {
        return @as(f32, @floatFromInt(std.math.divCeil(usize, n, l.cols) catch 0)) * l.high;
    }
};

/// A place in one of the grids that apps slide to.
const Spot = struct { id: u64, x: Track = .{}, y: Track = .{}, seen: bool = true };

pub const Launcher = struct {
    field: zui.Field = .{},
    /// What the field finds, the best first: places in `Apps.all`; from `deed_from` on, in `deeds.all`.
    found: std.ArrayList(u16) = .empty,
    /// The one the keys are on, in what is shown. Null: none yet.
    pick: ?usize = null,
    /// How far the list is moved, and on its way to.
    slide: Track = .{},
    to: f32 = 0,
    whole: f32 = 0,
    power: bool = false,
    /// The one the keys are on in the menu that turns it off.
    way: ?usize = null,
    /// All apps are shown, not the favourites.
    every: bool = false,
    /// What comes appears softly, and it gets higher or lower in one movement.
    fade: Track = .{},
    tall: Track = .{},
    fresh: bool = true,
    /// Where it is on its surface, and where the favourites come to while something is in the hand.
    card: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    offer: Track = .{},
    offer_top: bool = false,
    spots: std.ArrayList(Spot) = .empty,
    /// The apps in sight and where they are, for the right mouse button; the uppermost first.
    shown: std.ArrayList(struct { r: Rect, id: app_mod.Name }) = .empty,
    still: bool = true,
    grab: struct { key: u64 = 0, state: enum { none, pressed, lifted } = .none } = .{},
    /// Where things are on the screen: the favourites with their label, only their grid, the whole list.
    shelf: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    shelf_grid: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    area: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },

    pub fn deinit(l: *Launcher, gpa: std.mem.Allocator) void {
        l.field.deinit(gpa);
        l.found.deinit(gpa);
        l.spots.deinit(gpa);
        l.shown.deinit(gpa);
    }

    pub fn opened(l: *Launcher, app: *App) void {
        l.field.set(app.gpa, "", 0);
        l.pick = null;
        l.every = false;
        l.fresh = true;
        l.still = true;
        l.to = 0;
        l.slide.jump(0) catch {};
        l.grab = .{};
        l.search(app);
    }

    pub fn columns(_: *const Launcher, app: *const App) usize {
        return Lay.large(app).cols;
    }
    /// From one row of favourites to the next.
    pub fn rowHigh(_: *const Launcher, app: *const App) f32 {
        return Lay.large(app).high;
    }
    /// How what is shown lies.
    fn lay(l: *const Launcher, app: *const App) Lay {
        return if (l.every and !l.searching()) .all(app) else .large(app);
    }

    /// All apps, or back to the favourites.
    fn turn(l: *Launcher, app: *App) void {
        l.every = !l.every;
        l.pick = null;
        l.to = 0;
        l.slide.jump(0) catch {};
        l.still = true;
        l.fade.jump(0) catch {};
        app.stir();
    }

    /// Something was typed, or the apps are others now.
    pub fn search(l: *Launcher, app: *App) void {
        rank(app.gpa, app.apps.all[0..app.apps.shown], l.field.text(), app.settings_at != null, &l.found);
        l.power = false;
        l.way = null;
        l.pick = if (l.searching() and l.found.items.len > 0) 0 else null;
        l.to = 0;
        l.slide.jump(0) catch {};
        l.still = true;
        app.stir();
    }
    fn searching(l: *const Launcher) bool {
        return std.mem.trim(u8, l.field.text(), " ").len > 0;
    }

    /// How many apps are shown. After them, the keys reach the line at the foot.
    fn count(l: *const Launcher, app: *const App) usize {
        return if (l.searching() or l.every) l.found.items.len else shelfCount(app);
    }
    fn idAt(l: *const Launcher, app: *const App, i: usize) ?[]const u8 {
        if (!l.searching() and !l.every) return favourite(app, i);
        return if (i < l.found.items.len and l.found.items[i] < deed_from) app.apps.all[l.found.items[i]].id else null;
    }
    pub fn deedAt(l: *const Launcher, i: usize) ?deeds.Deed {
        if (i >= l.found.items.len or l.found.items[i] < deed_from) return null;
        return deeds.all[l.found.items[i] - deed_from];
    }

    pub const Key = enum { up, down, left, right, page_up, page_down, enter };

    /// True: it was for the list, not for the field.
    pub fn key(l: *Launcher, app: *App, k: Key) bool {
        if (l.power) return l.keyOff(app, k);
        const apps = l.count(app);
        const n = apps + @intFromBool(!l.searching());
        const cols = l.lay(app).cols;
        if (k == .enter) {
            const at = l.pick orelse if (l.searching()) 0 else return true;
            if (at == apps and !l.searching()) l.turn(app) else if (l.idAt(app, at)) |id| app.goTo(id) else if (l.searching()) if (l.deedAt(at)) |d| d.act(app);
            return true;
        }
        if ((k == .left or k == .right) and (cols == 1 or l.pick == null)) return false;
        if (n == 0) return true;
        const at = l.pick orelse {
            l.pick = 0;
            l.reveal(app);
            app.stir();
            return true;
        };
        const page = cols * 5;
        const line = at == apps;
        l.pick = switch (k) {
            .left => at -| 1,
            .right => @min(n - 1, at + 1),
            .page_up => at -| page,
            .page_down => if (at + 1 >= apps) n - 1 else @min(apps - 1, at + page),
            .up => if (line) apps -| 1 else if (at >= cols) at - cols else at,
            // Past the last row is the line.
            .down => if (line) at else if (at + cols < apps) at + cols else if (at / cols < (apps - 1) / cols) apps - 1 else n - 1,
            .enter => unreachable,
        };
        l.reveal(app);
        app.stir();
        return true;
    }
    /// The same in the menu that turns it off.
    fn keyOff(l: *Launcher, app: *App, k: Key) bool {
        switch (k) {
            .enter => app.power(ways[l.way orelse return true].way),
            .up => l.way = if (l.way) |w| (w + ways.len - 1) % ways.len else ways.len - 1,
            .down => l.way = if (l.way) |w| (w + 1) % ways.len else 0,
            else => {},
        }
        app.stir();
        return true;
    }

    /// The picked one comes into sight.
    fn reveal(l: *Launcher, app: *const App) void {
        const at = l.pick orelse return;
        if (at >= l.count(app)) return;
        const how = l.lay(app);
        const above: f32 = if (l.searching()) 0 else label;
        const y = above + @as(f32, @floatFromInt(at / how.cols)) * how.high;
        // With its label.
        const from = if (at < how.cols) 0 else y;
        l.scrollTo(if (from < l.to) from else if (y + how.high > l.to + l.area.h) y + how.high - l.area.h else l.to);
    }

    pub fn scrollTo(l: *Launcher, to: f32) void {
        l.to = std.math.clamp(to, 0, @max(0, l.whole - l.area.h));
    }
    pub fn wheel(l: *Launcher, app: *App, by: f32) void {
        l.scrollTo(l.to + by);
        app.stir();
    }

    /// The app at a place of its surface.
    pub fn under(l: *const Launcher, app: *const App, x: f32, y: f32) ?[]const u8 {
        for (l.shown.items) |*q| if (q.r.contains(x, y)) {
            const at = app.toScreen(x, y);
            if (l.area.contains(at[0], at[1])) return q.id.slice();
        };
        return null;
    }

    fn spot(l: *Launcher, gpa: std.mem.Allocator, id: u64) ?*Spot {
        for (l.spots.items) |*s| if (s.id == id) return s;
        l.spots.append(gpa, .{ .id = id }) catch return null;
        const s = &l.spots.items[l.spots.items.len - 1];
        s.x.target = std.math.nan(f64);
        return s;
    }
};

/// The favourites that are installed.
fn favourite(app: *const App, i: usize) ?[]const u8 {
    var n: usize = 0;
    for (app.favourites()) |id| if (app.apps.find(id) != null) {
        if (n == i) return id;
        n += 1;
    };
    return null;
}
fn shelfCount(app: *const App) usize {
    var n: usize = 0;
    for (app.favourites()) |id| n += @intFromBool(app.apps.find(id) != null);
    return n;
}
fn shelfHigh(app: *const App) f32 {
    const n = shelfCount(app);
    if (n == 0) return label + 58;
    return label + Lay.large(app).rows(n);
}

const deed_from = 0xf000;

/// Which apps fit what was typed, the best first; all of them, by name, when nothing was. Typing mistakes count
/// only when nothing fits without them. Deeds from two letters on, after apps that are as good. `pages`: those of
/// Settings too.
fn rank(gpa: std.mem.Allocator, apps: []const apps_mod.App, typed: []const u8, pages: bool, out: *std.ArrayList(u16)) void {
    const Hit = struct { score: u32, at: u16 };
    const q: zui.find.Question = .init(typed);
    // Only signs: no name has them, and nothing was left out by saying so.
    if (q.empty() and std.mem.trim(u8, typed, " ").len > 0) return out.clearRetainingCapacity();
    var hits: std.ArrayList(Hit) = .empty;
    defer hits.deinit(gpa);
    for ([_]bool{ false, true }) |slips| {
        for (apps, 0..) |*a, i| {
            const score = q.score(&.{ a.name, a.also }, .{ .slips = slips, .shorter = false });
            if (score > 0) hits.append(gpa, .{ .score = score, .at = @intCast(i) }) catch {};
        }
        if (std.mem.trim(u8, typed, " ").len >= 2) for (deeds.all, 0..) |d, i| {
            if (d == .page and !pages) continue;
            const score = d.score(&q, slips);
            if (score > 0) hits.append(gpa, .{ .score = score, .at = @intCast(deed_from + i) }) catch {};
        };
        if (hits.items.len > 0) break;
    }
    // Those as good as each other stay in the order of their names.
    std.mem.sort(Hit, hits.items, {}, struct {
        fn less(_: void, x: Hit, y: Hit) bool {
            return x.score > y.score;
        }
    }.less);
    out.clearRetainingCapacity();
    for (hits.items) |h| out.append(gpa, h.at) catch {};
}

pub fn sizeOf(app: *const App) [2]f32 {
    return .{ wide, @min(highest, app.screen[1] - @max(64, app.high() + app.foot() + 3 * look.gap)) };
}

/// Where it is now in the room it has, `r`: as high as the favourites need, or all of it for all apps. While
/// something is typed it keeps its height.
pub fn cardOf(ui: *Ui, app: *App, r: Rect) Rect {
    const l = &app.launcher;
    if (l.fresh or !l.searching()) {
        const need = if (l.every) r.h else @min(r.h, @max(lowest, field_high + shelfHigh(app) + line_high + foot));
        if (l.fresh or !ui.motion) l.tall.jump(need) catch {} else _ = app.slideIn(ui, &l.tall, need, 1.6);
    }
    l.fresh = false;
    const h = @min(r.h, kit.onPixel(ui, ui.follow(&l.tall).value));
    l.card = .{ .x = r.x, .y = if (app.low() or app.docked()) r.bottom() - h else r.y, .w = r.w, .h = h };
    return l.card;
}

pub fn view(ui: *Ui, app: *App, r: Rect) void {
    const l = &app.launcher;
    const p = &app.pal;
    _ = typing(ui, app, .{ .x = r.x + 8, .y = r.y + 8, .w = r.w - 16, .h = 38 }, "Search apps and settings", &l.field, .{});

    const finds = l.searching();
    const below: f32 = foot + if (finds) @as(f32, 0) else line_high;
    const list: Rect = .{ .x = r.x, .y = r.y + field_high, .w = r.w, .h = @max(1, r.h - field_high - below) };
    l.area = list.offset(app.pop[0], app.pop[1]);
    const inner: Rect = .{ .x = r.x + 4, .y = list.y, .w = r.w - 8, .h = list.h };
    // What is in the hand stays there wherever its place in the lists goes.
    if (l.grab.state == .lifted) {
        pulled(ui, app, kit.handleN(ui, "it", l.grab.key, hold.nowhere));
        if (l.grab.state == .none) return ui.refresh();
    }
    kit.element(ui, "list");
    if (!ui.motion) l.slide.jump(l.to) catch {};
    const moved = kit.onPixel(ui, app.slide(ui, &l.slide, l.to));
    if (l.still and l.fade.target != 0) l.fade.jump(1) catch {};
    const fade = app.slideIn(ui, &l.fade, 1, 1.6);
    for (l.spots.items) |*s| s.seen = false;
    l.shown.clearRetainingCapacity();
    l.shelf = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    kit.clip(ui, list);
    const top = inner.y - moved;
    var changed = false;
    if (finds or l.every) {
        const how = l.lay(app);
        const above: f32 = if (finds) 0 else label;
        const n = l.found.items.len;
        l.whole = above + how.rows(n) + 4;
        if (finds) {
            if (n == 0) _ = put(ui, style(.text, 14), "Nothing has that name.", r.x + r.w / 2, list.y + 44, .middle, null, p.sub);
        } else _ = put(ui, style(.medium, 13), "All apps", inner.x + 12, top + 10 + 9, .left, null, p.sub.withAlpha(fade));
        const g: Rect = .{ .x = inner.x, .y = top + above, .w = inner.w, .h = 0 };
        for (l.found.items, 0..) |i, k| if (if (l.deedAt(k)) |d| deed(ui, app, d, k, how, g, list, fade) else one(ui, app, .all, app.apps.all[i].id, k, how, g, list, fade)) {
            changed = true;
            break;
        };
        // While something is in the hand, the favourites come: at the end that is further from it.
        const held = app.held != null and !finds;
        if (app.held) |*h| l.offer_top = h.low;
        const offer = app.slideIn(ui, &l.offer, if (held) 1 else 0, 1);
        if (!changed and (held or offer > 0)) {
            const high = @min(shelfHigh(app) + 4, list.h);
            const from_top = l.offer_top;
            const away = kit.onPixel(ui, (high + 12) * (1 - offer));
            const box: Rect = .{ .x = r.x + 4, .y = if (from_top) list.y - away else list.bottom() - high + away, .w = r.w - 8, .h = high };
            ui.list.box(box, .{ .radius = look.inner, .exponent = look.exponent, .fill = p.pop, .border = .{ .width = 1, .color = p.edge } }, .{ .dy = look.near.down, .blur = look.near.blur, .color = p.shade }) catch |e| ui.fail(e);
            changed = shelf(ui, app, .{ .x = inner.x, .y = box.y, .w = inner.w, .h = high }, list, 1);
        }
    } else {
        l.offer.jump(0) catch {};
        l.whole = shelfHigh(app);
        changed = shelf(ui, app, .{ .x = inner.x, .y = top, .w = inner.w, .h = l.whole }, list, fade);
    }
    kit.unclip(ui);
    if (changed) return ui.refresh();
    var i = l.spots.items.len;
    while (i > 0) {
        i -= 1;
        if (!l.spots.items[i].seen) _ = l.spots.swapRemove(i);
    }
    l.still = false;
    kit.scrollBar(ui, app, list, moved, l.whole);
    // The wheel may have gone further than there is now.
    if (l.to > @max(0, l.whole - list.h)) l.scrollTo(l.to);
    if (!finds) {
        const q: Rect = .{ .x = r.x + 8, .y = r.bottom() - foot - 6 - 36, .w = r.w - 16, .h = 36 };
        const h = kit.press(ui, "every", q);
        kit.element(ui, "every");
        if (l.pick == l.count(app)) {
            kit.plate(ui, q, p.on);
            kit.chosen(ui, app, q);
        } else if (h.over) kit.plate(ui, q, p.over);
        const mid = q.y + 18;
        kit.sign(ui, app, if (l.every) .before else .after, q.x + 8 + 8, mid, p.sub);
        const w = put(ui, style(.medium, 14), if (l.every) "Favourites" else "All apps", q.x + 8 + 16 + 8, mid, .left, null, p.txt);
        var buf: [16]u8 = undefined;
        if (!l.every) _ = put(ui, style(.text, 14), std.fmt.bufPrint(&buf, "{d}", .{app.apps.shown}) catch "", q.x + 8 + 16 + 8 + w + 8, mid, .left, null, p.sub);
        if (h.hit) {
            l.turn(app);
            return ui.refresh();
        }
    }
    footer(ui, app, r);
}

/// The favourites, in `g`. True: a click changed everything.
fn shelf(ui: *Ui, app: *App, g: Rect, seen: Rect, fade: f32) bool {
    const l = &app.launcher;
    const p = &app.pal;
    const n = shelfCount(app);
    kit.element(ui, "shelf");
    _ = put(ui, style(.medium, 13), "Favourites", g.x + 12, g.y + 10 + 9, .left, null, p.sub.withAlpha(fade));
    if (n == 0) _ = put(ui, style(.text, 14), empty, g.x + g.w / 2, g.y + label + 26, .middle, null, p.sub.withAlpha(fade));
    l.shelf = g.offset(app.pop[0], app.pop[1]);
    l.shelf_grid = (Rect{ .x = g.x, .y = g.y + label, .w = g.w, .h = g.h - label }).offset(app.pop[0], app.pop[1]);
    for (0..n) |k| if (one(ui, app, .favourites, favourite(app, k) orelse break, k, .large(app), .{ .x = g.x, .y = g.y + label, .w = g.w, .h = 0 }, seen, fade)) return true;
    return false;
}

/// What the mouse does with the one in the hand.
fn pulled(ui: *Ui, app: *App, h: zui.ui.drag.Handle) void {
    while (ui.dragged(h)) |d| switch (d.phase) {
        .grab => {},
        .move => hold.move(app, app.toScreen(d.x, d.y)),
        .release, .cancel => {
            app.launcher.grab.state = .none;
            app.letGo(d.phase == .release);
        },
    };
}

/// One app, at place `k` of the list that begins at `g`. True: a click changed everything.
fn one(ui: *Ui, app: *App, from: app_mod.Held.From, id: []const u8, k: usize, how: Lay, g: Rect, seen: Rect, soft: f32) bool {
    const l = &app.launcher;
    const p = &app.pal;
    const cols = how.cols;
    const high = how.high;
    var r = how.at(g, k);
    const x = r.x;
    const y = r.y - g.y;
    if (r.bottom() < seen.y - high * 2 or r.y > seen.bottom() + high * 2) return false;
    const key = kit.hash(id) +% @backingInt(from);
    if (from == .favourites) if (l.spot(app.gpa, key)) |s| {
        s.seen = true;
        // They slide to a new place; the first time, they are simply there.
        if (l.still or std.math.isNan(s.x.target)) {
            s.x.jump(x) catch {};
            s.y.jump(y) catch {};
        }
        r.x = app.slideIn(ui, &s.x, x, 1.3);
        r.y = g.y + app.slideIn(ui, &s.y, y, 1.3);
    };
    l.shown.insert(app.gpa, 0, .{ .r = r, .id = .of(id) }) catch {};
    var over = false;
    if (l.grab.state != .lifted or l.grab.key != key) {
        const h = kit.handleN(ui, "it", key, r);
        over = h.hovered or h.held;
        while (ui.dragged(h)) |d| switch (d.phase) {
            .grab => l.grab = .{ .key = key, .state = .pressed },
            .move => if (l.grab.state == .pressed and std.math.hypot(d.dx, d.dy) >= hold.enough) {
                const on = app.toScreen(d.x, d.y);
                app.lift(id, from, on[0], on[1]);
                l.grab.state = .lifted;
                hold.move(app, on);
                pulled(ui, app, h);
                return true;
            },
            .release => {
                l.grab.state = .none;
                if (!r.contains(d.x, d.y)) continue;
                const name: app_mod.Name = .of(id);
                app.goTo(name.slice());
                return true;
            },
            .cancel => l.grab.state = .none,
        };
    }
    kit.elementN(ui, "it", key);
    const known = app.apps.find(id) orelse return false;
    const mine = if (app.held) |*q| std.mem.eql(u8, q.id.slice(), id) else false;
    if (mine and from == .favourites) {
        kit.plate(ui, r, p.on);
        return false;
    }
    // The keys walk through what is shown, not through what comes while something is in the hand.
    const mine_now = l.pick == k and (from == .all) == (l.every or l.searching());
    if (mine_now) kit.plate(ui, r, p.on) else if (over and app.held == null) kit.plate(ui, r, p.over);
    const fade: f32 = soft * if (mine) @as(f32, 0.35) else 1;
    switch (how.how) {
        .cell => {
            kit.icon(ui, app, known.icon, known.name, r.x + r.w / 2, r.y + 15 + 18, 36, fade);
            _ = put(ui, style(.text, 13), known.name, r.x + r.w / 2, r.y + 15 + 36 + 10 + 9, .middle, r.w - 10, p.txt.withAlpha(fade));
        },
        .row => {
            const mid = r.y + r.h / 2;
            if (mine_now) kit.chosen(ui, app, r);
            kit.icon(ui, app, known.icon, known.name, r.x + 12 + 12, mid, 24, fade);
            _ = put(ui, style(.text, 14), known.name, r.x + 49, mid, .left, r.w - 58, (if (cols > 1) p.txt else p.ink).withAlpha(fade));
        },
    }
    return false;
}

/// Something to do, among the apps that were found. True: a click changed everything.
fn deed(ui: *Ui, app: *App, d: deeds.Deed, k: usize, how: Lay, g: Rect, seen: Rect, fade: f32) bool {
    const p = &app.pal;
    const r = how.at(g, k);
    if (r.bottom() < seen.y or r.y > seen.bottom()) return false;
    const key = kit.hash(d.name());
    const h = kit.pressN(ui, "deed", key, r);
    kit.elementN(ui, "deed", key);
    const mine = app.launcher.pick == k;
    if (mine) kit.plate(ui, r, p.on) else if (h.over) kit.plate(ui, r, p.over);
    const ink = p.ink.withAlpha(fade);
    const blue = p.cool.withAlpha(fade);
    switch (how.how) {
        .cell => {
            kit.signAt(ui, app, d.sign(), r.x + r.w / 2, r.y + 15 + 18, 28, ink, blue);
            _ = put(ui, style(.text, 13), d.name(), r.x + r.w / 2, r.y + 15 + 36 + 10 + 9, .middle, r.w - 10, p.txt.withAlpha(fade));
        },
        .row => {
            const mid = r.y + r.h / 2;
            if (mine) kit.chosen(ui, app, r);
            kit.signWith(ui, app, d.sign(), r.x + 12 + 12, mid, ink, blue);
            const kind = put(ui, style(.text, 13.5), d.kind(), r.right() - 12, mid, .right, null, p.sub.withAlpha(fade));
            _ = put(ui, style(.text, 14), d.name(), r.x + 49, mid, .left, r.w - 58 - kind - 8, ink);
        },
    }
    if (h.hit) d.act(app);
    return h.hit;
}

/// What turns it off, as on the lock screen. `line`: above it.
const ways = [_]struct { way: app_mod.Way, sign: kit.Sign, words: []const u8, line: bool = false }{
    .{ .way = .sleep, .sign = .moon, .words = "Sleep" },
    .{ .way = .restart, .sign = .again, .words = "Restart", .line = true },
    .{ .way = .off, .sign = .power, .words = "Shut down" },
    .{ .way = .leave, .sign = .leave, .words = "Log out", .line = true },
};

fn footer(ui: *Ui, app: *App, whole: Rect) void {
    const r: Rect = .{ .x = whole.x, .y = whole.bottom() - foot, .w = whole.w, .h = foot };
    const l = &app.launcher;
    const p = &app.pal;
    kit.element(ui, "foot");
    kit.level(ui, r.x, r.y, r.w, p.hair);
    if (l.power) kit.plate(ui, .{ .x = r.right() - 8 - 28, .y = r.y + 8, .w = 28, .h = 28 }, p.on);
    if (kit.small(ui, app, "power", .power, r.right() - 8 - 28, r.y + 22, if (l.power) p.ink else null)) {
        l.power = !l.power;
        l.way = null;
    }
    if (kit.gear(ui, app, r.right() - 8 - 28 - 2 - 28, r.y + 22, "look")) return;
    if (!l.power) return;
    comptime var high = 8 - 2;
    comptime for (ways) |w| {
        high += 36 + 2 + if (w.line) 9 + 2 else 0;
    };
    const m: Rect = .{ .x = r.right() - 8 - 190, .y = r.bottom() - 50 - high, .w = 190, .h = high };
    // A press beside it only closes it.
    const all = kit.press(ui, "beside", .{ .x = r.x, .y = whole.y, .w = r.w, .h = whole.h - foot });
    _ = kit.press(ui, "power menu", m);
    kit.element(ui, "ways");
    ui.list.box(m, .{ .radius = look.round, .exponent = look.exponent, .fill = p.pop }, .{ .dy = look.near.down, .blur = look.near.blur, .color = p.shade }) catch |e| ui.fail(e);
    kit.box(ui, m, .{ .radius = look.round, .exponent = look.exponent, .border = .{ .width = 1, .color = p.edge } });
    var y = m.y + 4;
    for (ways, 0..) |w, i| {
        if (w.line) {
            kit.level(ui, m.x + 12, y + 4, m.w - 24, p.hair);
            y += 9 + 2;
        }
        const q: Rect = .{ .x = m.x + 4, .y = y, .w = m.w - 8, .h = 36 };
        y += 36 + 2;
        const h = kit.pressN(ui, "way", i, q);
        kit.elementN(ui, "way", i);
        if (l.way == i) {
            kit.plate(ui, q, p.on);
            kit.chosen(ui, app, q);
        } else if (h.over) kit.plate(ui, q, p.over);
        kit.sign(ui, app, w.sign, q.x + 12 + 10, q.y + 18, p.ink);
        _ = put(ui, style(.text, 15), w.words, q.x + 12 + 20 + 11, q.y + 18, .left, null, p.ink);
        if (h.hit) return app.power(w.way);
    }
    if (all.hit) {
        l.power = false;
        app.stir();
    }
}

/// `lens`: with a sign in front. `on`: it has the keys.
const How = struct { lens: bool = true, on: bool = true };

/// A field to type in. Words, caret and what is selected; the keys come from main.zig. True: the mouse went
/// down in it.
pub fn typing(ui: *Ui, app: *App, r: Rect, hint: []const u8, f: *zui.Field, how: How) bool {
    const p = &app.pal;
    const face = style(.text, 14);
    const text = f.text();
    const at = kit.wide(ui, face, text[0..f.caret]);
    const in: f32 = if (how.lens) 40 else 9;
    const room: Rect = .{ .x = r.x + in, .y = r.y, .w = r.w - in - if (how.lens) @as(f32, 10) else 9, .h = r.h };
    const x = room.x - @max(0, at - room.w + 3);
    const h = ui.handle("field", r);
    var pressed = false;
    while (ui.dragged(h)) |d| if (d.phase == .grab or d.phase == .move) {
        pressed = pressed or d.phase == .grab;
        place(ui, face, f, d.x - x, d.phase == .move);
        ui.refresh();
    };
    kit.element(ui, "field");
    // The one that searches lies a little deeper than what it is in.
    if (how.lens) kit.box(ui, r, .{ .radius = look.inner, .exponent = look.exponent, .fill = if (p.light) p.flat else zui.draw.Color.black.withAlpha(0.2), .border = .{ .width = 1, .color = p.hair.withAlpha(p.hair.a * 0.85) } }) else kit.plate(ui, r, p.flat);
    if (how.lens) kit.sign(ui, app, .lens, r.x + 20, r.y + r.h / 2, p.sub);
    kit.clip(ui, room);
    defer kit.unclip(ui);
    const mid = r.y + r.h / 2;
    const s = f.range();
    if (s[0] != s[1]) {
        const a = kit.wide(ui, face, text[0..s[0]]);
        kit.box(ui, .{ .x = x + a, .y = mid - 10, .w = kit.wide(ui, face, text[0..s[1]]) - a, .h = 20 }, .{ .radius = 3, .fill = p.cool.withAlpha(0.35) });
    }
    _ = if (text.len == 0) put(ui, face, hint, x + if (how.on) @as(f32, 3) else 0, mid, .left, null, if (how.lens) p.sub else p.dim) else put(ui, face, text, x, mid, .left, null, p.ink);
    if (how.on and s[0] == s[1]) kit.box(ui, .{ .x = kit.onPixel(ui, x + kit.wide(ui, face, text[0..f.caret])), .y = mid - 9, .w = 2 * kit.thin(ui), .h = 18 }, .{ .fill = p.hot });
    return pressed;
}

/// Puts the caret where `x` means: between two letters, never inside one.
fn place(ui: *Ui, face: zui.text.Style, f: *zui.Field, x: f32, select: bool) void {
    const text = f.text();
    var before: f32 = 0;
    f.place(0, select);
    while (f.caret < text.len) {
        const at = f.caret;
        f.move(.on, .letter, select);
        const after = kit.wide(ui, face, text[0..f.caret]);
        if (x < (before + after) / 2) return f.place(at, select);
        before = after;
    }
}

test "apps are found by their name, by other words in any order, and with a typing mistake" {
    const t = std.testing;
    var apps: [3]apps_mod.App = undefined;
    for (&apps, [_][2][]const u8{ .{ "Firefox", "firefox Web Browser web;internet;" }, .{ "Freed Editor", "freed" }, .{ "Text Editor", "folio write;clean code" } }) |*a, x|
        a.* = .{ .id = "", .name = x[0], .also = x[1], .icon = "", .file = "", .exec = "", .in = "", .class = "", .terminal = false, .flatpak = false };
    var out: std.ArrayList(u16) = .empty;
    defer out.deinit(t.allocator);
    for ([_]struct { []const u8, []const u16 }{ .{ "", &.{ 0, 1, 2 } }, .{ "te", &.{2} }, .{ "ed", &.{ 1, 2 } }, .{ "WRI", &.{2} }, .{ "editor text", &.{2} }, .{ "frefox", &.{0} }, .{ "zzqq", &.{} }, .{ "!!", &.{} }, .{ "  ", &.{ 0, 1, 2 } } }) |c| {
        rank(t.allocator, &apps, c[0], false, &out);
        try t.expectEqualSlices(u16, c[1], out.items);
    }
}
