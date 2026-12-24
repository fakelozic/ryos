//! Settings, drawn: the title bar, the list at the left, the page, and what opens over it.

const std = @import("std");
const zui = @import("zui");
const look = @import("../look.zig");
const prefs = @import("../prefs.zig");
const kit = @import("../kit.zig");
const question = @import("../question.zig");
const pal = @import("pal.zig");
const pages = @import("pages.zig");
const parts = @import("parts.zig");
const state = @import("state.zig");
const walls = @import("walls.zig");
const pictures = @import("pictures.zig");
const screens = @import("screens.zig");
const book = @import("book.zig");
const Settings = state.Settings;
const Id = state.Id;
const View = parts.View;
const Row = pages.Row;
const Group = pages.Group;
const faces = parts.faces;

const draw = zui.draw;
const Ui = zui.Ui;
const Rect = draw.Rect;
const Color = draw.Color;
const second = std.time.ns_per_s;

/// The window as it opens, and how small it can be made. It never gets wider than it opens.
pub const start_size = [2]u32{ 1080, 820 };
pub const min_size = [2]u32{ 600, 480 };
/// Narrower than this only the signs of the list are left.
const narrow = 760;
/// How wide the list is then.
const strip_wide = 56;
/// How far the page goes down while the search box lies over it.
const search_room = 43;

pub const head = pal.head;
const nav_step = 38;

pub fn build(ui: *Ui, s: *Settings) void {
    s.stops.clearRetainingCapacity();
    s.pictures.turn();
    s.over_words = false;
    const w: f32 = @floatFromInt(ui.info.size[0]);
    const h: f32 = @floatFromInt(ui.info.size[1]);
    s.size = .{ w, h };
    s.app.scale = ui.info.scale.factor();
    const small = w <= narrow and s.window == .settings;
    if (!s.rail.ready) {
        s.rail.ready = true;
        s.rail.wide.jump(if (small) strip_wide else pal.rail) catch {};
        s.rail.words.jump(if (small) 0 else 1) catch {};
    }
    // It closes in one movement, and its signs stay where they are.
    const rail = s.app.slideIn(ui, &s.rail.wide, if (small) strip_wide else pal.rail, 2);
    const words = s.app.slideIn(ui, &s.rail.words, if (small) 0 else 1, 1.25);
    const over = small and s.dialog == null and (s.focused(.{ .what = .search }) or s.field.text().len > 0);
    const search = s.app.slideIn(ui, &s.rail.search, if (over) 1 else 0, 1.5);
    // Where a window program makes it wider all the same, the page stays as wide as is best, in the middle.
    const more = @floor(@max(0, w - start_size[0]) / 2);
    var v: View = .{
        .ui = ui,
        .s = s,
        .app = &s.app,
        .p = &s.app.pal,
        .t = &s.tint,
        .w = w,
        .h = h,
        .rail = rail,
        .left = more + rail + @round(std.math.clamp(w * 0.05 - 12, 18, 38)),
        // The bar of a long page has 5 of its own.
        .right = w - more - 5 - @round(std.math.clamp(w * 0.05 - 16, 16, 34)),
        .words = words,
        .search = search,
    };
    if (s.viewing()) |name| {
        viewer(&v, name.slice());
    } else if (s.window == .walls) {
        book.build(&v);
    } else {
        ground(&v);
        header(&v);
        list(&v);
        page(&v);
        if (s.menu != null) menu(&v);
        snack(&v);
    }
    if (s.dialog != null) dialog(&v);
    edge(&v);
    // What a key was meant for isn't there any more.
    s.act = null;
    if (v.todo) |t| {
        finish(s, t);
        ui.refresh();
    }
}

/// Does what was done while the picture was made.
fn finish(s: *Settings, t: parts.Todo) void {
    switch (t) {
        .set => |q| {
            if (s.menu) |*m| if (m.id.eql(q.id)) {
                s.menu = null;
            };
            s.set(q.id, q.v);
            s.stir();
        },
        .slid => |q| s.slid(q.id, q.v, q.let),
        .nudged => |q| s.nudged(q.id, q.v),
        .go => |p| {
            // With the keys one goes on through the list.
            const on = s.focus;
            s.go(p);
            if (on) |id| if (id.what == .nav) {
                s.focus = id;
            };
        },
        .travel => |by| s.travel(by),
        .hit => |i| s.hit(i),
        .menu => |id| if (id) |i| s.openMenu(i) else {
            s.menu = null;
            s.stir();
        },
        .answer => |yes| s.answer(yes),
        .enter => |id| {
            if (id.what == .search) {
                s.leaveField();
                s.take(id);
                s.stir();
            } else {
                s.take(id);
                s.enterField(id);
            }
        },
        .look => |by| s.lookOn(by),
        .shelf => |to| s.shelve(to),
    }
}

// ── the window ───────────────────────────────────────────────────────────────────────────────

fn ground(v: *View) void {
    kit.element(v.ui, "ground");
    const t = v.t;
    const all: Rect = .{ .x = 0, .y = 0, .w = v.w, .h = v.h };
    if (v.app.glass()) {
        v.ui.list.gradient(shade(all, t.thin, t.thick, 102 / v.w, @min(1, 382 / v.w))) catch |e| v.ui.fail(e);
        return;
    }
    kit.box(v.ui, all, .{ .fill = t.page });
    kit.box(v.ui, .{ .x = 0, .y = 0, .w = v.rail, .h = v.h }, .{ .fill = t.sidebar });
    // Where the one ends and the other begins, softly.
    const r: Rect = if (v.p.light) .{ .x = v.rail - 16, .y = 0, .w = 16, .h = v.h } else .{ .x = v.rail, .y = 0, .w = 18, .h = v.h };
    const none = t.shade.withAlpha(0);
    v.ui.list.gradient(if (v.p.light) shade(r, none, t.shade, 0, 1) else shade(r, t.shade, none, 0, 1)) catch |e| v.ui.fail(e);
}
fn shade(r: Rect, a: Color, b: Color, from: f32, to: f32) draw.Gradient {
    var g: draw.Gradient = .{ .rect = r, .angle = 90, .stop_count = 2 };
    g.stops[0] = .{ .at = from, .color = a };
    g.stops[1] = .{ .at = to, .color = b };
    return g;
}

/// The window's own edge, over everything in it.
fn edge(v: *View) void {
    kit.element(v.ui, "edge");
    if (v.s.square or v.s.viewing() != null) return;
    const t = kit.thin(v.ui);
    const k: f32 = if (v.s.active) 1 else 0.55;
    const all: Rect = .{ .x = 0, .y = 0, .w = v.w, .h = v.h };
    kit.box(v.ui, all, .{ .radius = 10, .exponent = look.exponent, .border = .{ .width = t, .color = v.t.rim.fade(k) } });
    kit.box(v.ui, .{ .x = 9, .y = 0, .w = v.w - 18, .h = t }, .{ .fill = v.t.lip.fade(k) });
}

/// The title bar was taken by hand: the window goes along, and with two presses it becomes large.
pub fn taken(v: *View, bar: zui.ui.drag.Handle) void {
    const s = v.s;
    while (v.ui.dragged(bar)) |d| switch (d.phase) {
        .grab => {
            const now = v.ui.eventTime();
            if (s.title_at != 0 and now - s.title_at < 400 * std.time.ns_per_ms) {
                s.asks.maximize = true;
                s.title_at = 0;
            } else s.title_at = now;
        },
        .move => if (@abs(d.dx) + @abs(d.dy) >= 4) {
            s.asks.move = true;
            s.title_at = 0;
        },
        else => {},
    };
}

fn header(v: *View) void {
    const s = v.s;
    taken(v, v.ui.handle("title bar", .{ .x = 0, .y = 0, .w = v.w, .h = head }));
    kit.element(v.ui, "title bar");
    const mid = head / 2;
    v.sign(.gear, 30, mid, v.p.txt);
    if (v.words > 0) _ = v.put(faces.window, "Settings", 50, mid, .left, null, v.p.ink.fade(v.words));
    for ([_]kit.Sign{ .before, .after }, [_]pages.What{ .back, .forward }, [_]i2{ -1, 1 }, 0..) |g, what, by, i| {
        const r: Rect = .{ .x = v.left - 21 + 30 * @as(f32, @floatFromInt(i)), .y = mid - 13, .w = 28, .h = 26 };
        const can = s.canTravel(by);
        v.dim = if (can) 1 else 0.38;
        if (tool(v, what, g, r, can)) v.does(.{ .travel = by });
        v.dim = 1;
    }
    if (tool(v, .minimize, .minimize, .{ .x = v.w - 96, .y = mid - 13, .w = 28, .h = 26 }, true)) s.asks.minimize = true;
    if (tool(v, .maximize, if (s.maximized) .restore else .maximize, .{ .x = v.w - 66, .y = mid - 13, .w = 28, .h = 26 }, true)) s.asks.maximize = true;
    if (tool(v, .close, .close, .{ .x = v.w - 36, .y = mid - 13, .w = 28, .h = 26 }, true)) s.asks.close = true;
}
/// One of the title bar's buttons. They have keys of their own, and aren't on the way of Tab.
pub fn tool(v: *View, what: pages.What, sign: kit.Sign, r: Rect, can: bool) bool {
    const k = if (can) kit.press(v.ui, @tagName(what), r) else kit.Press{ .over = false, .down = false, .hit = false };
    kit.element(v.ui, @tagName(what));
    if (k.over or k.down) v.box(r, pal.button, v.p.on, null);
    v.sign(sign, r.x + 14, r.y + 13, if (k.over) v.p.ink else v.p.sub);
    return k.hit;
}

// ── the list at the left ─────────────────────────────────────────────────────────────────────

fn list(v: *View) void {
    const s = v.s;
    // In a narrow window it opens where it is, over the page.
    const shut = v.rail - 18;
    const field: Rect = .{ .x = 9, .y = head + 8, .w = @round(shut + (v.w - 18 - shut) * v.search), .h = 36 };
    const seen = @max(v.words, v.search);
    const id: Id = .{ .what = .search };
    _ = s.stop(id, field);
    const on = s.focused(id) and s.dialog == null;
    const some = s.field.text().len > 0;
    kit.element(v.ui, "search ground");
    if (on) v.box(.{ .x = field.x - 1, .y = field.y - 1, .w = field.w + 2, .h = field.h + 2 }, 6, .transparent, v.p.cool);
    v.box(field, 5, if (v.app.glass()) v.t.well else v.t.content.fade(0.72), if (on) v.p.cool else v.t.rule);
    v.sign(.lens, 29, field.y + 18, v.p.sub);
    v.dim = seen;
    v.typing("search", field, @min(42, field.w - 1), if (some and seen > 0.9) 36 else if (seen > 0) 9 else 0, faces.search, &s.field, "Search settings", on and seen > 0.5);
    v.dim = 1;
    if (some and seen > 0.9 and tool(v, .clear, .close, .{ .x = field.right() - 32, .y = field.y + 5, .w = 28, .h = 26 }, true)) {
        s.clearSearch();
        v.ui.refresh();
    }

    var high: f32 = 4;
    var first = true;
    for (pages.list) |q| {
        const shown = pages.there(s, q.page);
        if (q.line and !first) high += 13;
        if (shown) {
            high += nav_step;
            first = false;
        }
    }
    const area: Rect = .{ .x = 0, .y = head + 52, .w = v.rail, .h = v.h - head - 52 - 6 };
    const off = s.nav.begin(v.ui, v.app, area, high + 4);
    defer s.nav.end(v.ui, v.app);
    const now = pages.parent(s.page) orelse s.page;
    var y = area.y + 4 - off;
    var act = if (s.stop(.{ .what = .nav }, .{ .x = 9, .y = area.y, .w = v.rail - 18, .h = 36 })) |a| a else null;
    if (act == .press) act = null;
    var before: ?pages.Page = null;
    var take_next = false;
    var last: pages.Page = .look;
    var line = false;
    for (pages.list) |q| {
        line = line or q.line;
        if (!pages.there(s, q.page)) continue;
        if (line and before != null) {
            kit.level(v.ui, 19, y + 5, v.rail - 38, v.t.rule);
            y += 13;
        }
        line = false;
        const r: Rect = .{ .x = 9, .y = y, .w = v.rail - 18, .h = 36 };
        const k = kit.pressN(v.ui, "page", @backingInt(q.page), kit.seen(v.app, r));
        kit.elementN(v.ui, "page", @backingInt(q.page));
        const picked = q.page == now and !some;
        if (picked) {
            v.box(r, pal.button, v.t.press, null);
            kit.box(v.ui, .{ .x = r.x, .y = r.y + 10, .w = 3, .h = 16 }, .{ .radius = 1.5, .fill = v.p.hot });
        } else if (k.over or k.down) v.box(r, pal.button, v.p.over, null);
        const ink = if (picked) v.p.ink else v.p.txt;
        v.sign(pages.sign(q.page), 29, r.y + 18, ink);
        if (v.words > 0) {
            kit.clip(v.ui, r);
            _ = v.put(faces.nav, pages.title(q.page), 51, r.y + 17.9, .left, pal.rail - 70, ink.fade(v.words));
            kit.unclip(v.ui);
        }
        if (picked) v.ring(.{ .what = .nav }, r, pal.button);
        if (k.hit) {
            s.take(.{ .what = .nav });
            v.does(.{ .go = q.page });
        }
        if (take_next or (act == .first and before == null)) {
            v.does(.{ .go = q.page });
            take_next = false;
            act = null;
        }
        if (act != null and q.page == now) switch (act.?) {
            .up, .less => if (before) |b| v.does(.{ .go = b }),
            .down, .more => take_next = true,
            else => {},
        };
        before = q.page;
        last = q.page;
        y += nav_step;
    }
    if (act == .last) v.does(.{ .go = last });
}
// ── the page ─────────────────────────────────────────────────────────────────────────────────

fn page(v: *View) void {
    const s = v.s;
    const searching = s.field.text().len > 0;
    const groups: []const Group = if (searching) &.{} else s.rowsNow();
    const down = @round(search_room * v.search);
    const area: Rect = .{ .x = v.rail, .y = head + down, .w = v.w - v.rail, .h = v.h - head - down };
    // Whoever presses beside everything is done with searching.
    if (kit.press(v.ui, "page ground", area).down and !searching and s.focused(.{ .what = .search })) {
        s.focus = null;
        v.ui.refresh();
    }
    // How high it is, is known when it is drawn: another height is right with the next picture.
    const at = s.scroll.begin(v.ui, v.app, area, s.page_high);
    const moves = s.scroll.most > 0;
    if (!moves) kit.clip(v.ui, area);
    const top = area.y - at;
    var y = title(v, top + 31);
    if (searching) y = results(v, top + 62) else for (groups, 0..) |*g, i| {
        // The first page has more air than the others.
        y += if (i > 0) g.gap else if (s.page == .look) 3 else 0;
        y = group(v, g, y);
    }
    const high = @ceil(y - top) + 28;
    v.app.seen = null;
    kit.unclip(v.ui);
    if (high != s.page_high) {
        s.page_high = high;
        v.ui.refresh();
    }
    pageBar(v, area, at);
    reveal(v, area);
}

/// Brings into sight what the keys are on, or what was found.
pub fn reveal(v: *View, area: Rect) void {
    const s = v.s;
    if (s.found) |*f| if (!f.seen) if (v.found) |r| {
        f.seen = true;
        const to = std.math.clamp(s.scroll.to + r.y + r.h / 2 - (area.y + area.h / 2), 0, s.scroll.most);
        s.scroll.to = to;
        s.scroll.at.jump(to) catch {};
        v.ui.refresh();
    };
    if (!s.reveal) return;
    s.reveal = false;
    for (s.stops.items) |q| if (s.focused(q.id) and q.r.x >= area.x) {
        const over = area.y + 16 - q.r.y;
        const under = q.r.bottom() + 16 - area.bottom();
        if (over > 0) s.scroll.wheel(v.app, -over) else if (under > 0) s.scroll.wheel(v.app, under);
        v.ui.refresh();
    };
}

/// How far down the page is. It can be taken.
pub fn pageBar(v: *View, area: Rect, at: f32) void {
    const s = v.s;
    kit.element(v.ui, "page bar");
    if (s.scroll.most == 0) return;
    const whole = area.h + s.scroll.most;
    const high = @max(28, area.h * area.h / whole);
    const free = area.h - high;
    const r: Rect = .{ .x = area.right() - 5, .y = area.y + free * std.math.clamp(at / s.scroll.most, 0, 1), .w = 5, .h = high };
    const h = v.ui.handle("page bar", .{ .x = r.x - 9, .y = area.y, .w = 14, .h = area.h });
    while (v.ui.dragged(h)) |d| {
        if (d.phase == .grab) s.bar_from = if (d.y >= r.y and d.y < r.bottom()) d.y - r.y else high / 2;
        if (d.phase == .grab or d.phase == .move) {
            s.scroll.to = std.math.clamp((d.y - s.bar_from - area.y) / free, 0, 1) * s.scroll.most;
            s.scroll.at.jump(s.scroll.to) catch {};
            v.ui.refresh();
        }
    }
    kit.box(v.ui, r, .{ .radius = 2.5, .fill = if (h.held or h.hovered) v.p.dim else v.p.track });
}

/// The page's name, and before it where it belongs. Gives back where the page begins.
fn title(v: *View, mid: f32) f32 {
    const s = v.s;
    var x = v.left;
    if (s.field.text().len > 0) {
        kit.element(v.ui, "title");
        _ = v.put(faces.title, "Search results", x, mid, .left, null, v.p.ink);
        return mid;
    }
    if (pages.parent(s.page)) |p| {
        const id: Id = .{ .what = .crumb };
        const w = v.wide(faces.crumb, pages.title(p));
        const k = v.press(id, .{ .x = x, .y = mid - 12.5, .w = w + 4, .h = 25 });
        if (k.hit) v.does(.{ .go = p });
        _ = v.put(faces.crumb, pages.title(p), x, mid + 0.4, .left, null, if (k.over) v.p.ink else v.p.dim);
        v.ring(id, .{ .x = x - 3, .y = mid - 12.5, .w = w + 6, .h = 25 }, look.inner);
        v.sign(.after, x + w + 16.2, mid + 0.5, v.p.dim);
        x += w + 29;
    }
    kit.element(v.ui, "title");
    _ = v.put(faces.title, pages.title(s.page), x, mid, .left, v.right - x, v.p.ink);
    return mid + 31;
}

fn group(v: *View, g: *const Group, top: f32) f32 {
    var y = top;
    if (g.name.len > 0) {
        kit.elementN(v.ui, "group", kit.hash(g.name));
        _ = v.put(faces.head, g.name, v.left, y + 10, .left, null, v.p.ink);
        y += 26.78;
    }
    for (g.rows, 0..) |*r, i| {
        const next_sub = i + 1 < g.rows.len and g.rows[i + 1].sub;
        y += row(v, g, r, y, i == 0, next_sub, i > 0 and g.rows[i - 1].help.len > 0);
    }
    return y;
}

/// How wide what is at the right of a row is.
fn controlWidth(v: *View, r: *const Row) f32 {
    return switch (r.kind) {
        .toggle => 36,
        .range => sliderWidth(v) + slider_number,
        .volume => sliderWidth(v) + slider_number + 40,
        .button => |b| v.buttonWidth(b.words, false),
        .network => |n| v.buttonWidth(n.words, false) + 34,
        .select => parts.select_wide,
        .choice => |c| blk: {
            var w: f32 = 6;
            for (c.names) |n| w += v.wide(faces.choice, n) + 28;
            break :blk w;
        },
        else => 80,
    };
}
/// The room of the number beside a slider: the same for all, so all begin and end at the same place.
const slider_number = 70;

fn sliderWidth(v: *View) f32 {
    return @round(std.math.clamp(v.w * 0.25, 126, 240));
}

fn row(v: *View, g: *const Group, r: *const Row, y: f32, first: bool, next_sub: bool, after_help: bool) f32 {
    const s = v.s;
    switch (r.kind) {
        .walls => return wallpapers(v, r, y),
        .minis => return minis(v, r, y),
        .monitors => return monitors(v, y),
        .brand => return brand(v, y),
        .sample => return sample(v, y),
        .note => |words| {
            kit.elementN(v.ui, "note", kit.hash(words));
            return 14 + 21 * @as(f32, @floatFromInt(v.lines(faces.plain, words, v.left, y + 4, v.right - v.left, 21, v.p.sub)));
        },
        else => {},
    }
    const jump = r.kind == .jump;
    const lined = !r.sub and !first;
    const t: f32 = if (lined) 1 else 0;
    var high: f32 = if (r.sub) (if (next_sub) 46 else 52) else if (g.low) (if (first) 52 else 53) else 54;
    const in: f32 = if (r.sub) 26 else if (r.app != null) 34 else if (jump and r.sign != null) 32 else 0;
    var mid = y + if (r.sub) 23 else (high + t) / 2;
    // Words stand a little higher than what is beside them, as in the design.
    var name = mid - 0.3;
    const room = v.right - controlWidth(v, r) - 20 - v.left - in;
    var n: usize = 0;
    var out: [6][]const u8 = undefined;
    if (r.help.len > 0) {
        n = @min(out.len, kit.wrap(v.ui.fonts, faces.help, r.help, room, &out));
        high = 59.2 + t + 19 * @as(f32, @floatFromInt(n -| 1));
        mid = y + t + 29.6 + 9.5 * @as(f32, @floatFromInt(n -| 1));
        name = y + t + 18.5;
    }
    const whole: Rect = .{ .x = v.left - 10, .y = y, .w = v.right - v.left + 20, .h = high };

    if (s.found) |*f| if (f.id.eql(r.id)) {
        v.found = whole;
        flash(v, f.at, .{ .x = v.left - 5, .y = y, .w = v.right - v.left + 10, .h = high });
    };
    const was = v.dim;
    defer v.dim = was;
    const pressed: parts.Press = if (jump and !r.off) v.press(r.id, whole) else .{};
    if (!(jump and !r.off)) kit.elementN(v.ui, "row", rowKey(r));
    if (pressed.over or pressed.down) v.box(whole, look.inner, v.p.over, null);
    if (jump and !r.off) v.ring(r.id, whole, look.inner);
    if (pressed.hit) v.does(.{ .go = r.kind.jump.page });
    if (lined) if (jump and !first) v.line(v.left - 10, y, whole.w) else v.line(v.left, y, v.right - v.left);
    if (r.sub) branch(v, y, next_sub, after_help);

    if (r.off) v.dim *= 0.4;
    const x = v.left + in;
    const seen = v.app.seen == null or (y < v.app.seen.?.bottom() and y + high > v.app.seen.?.y);
    if (r.app) |a| if (seen) kit.icon(v.ui, v.app, a.icon, a.name, v.left + 11, mid, 22, v.dim);
    if (jump and !r.sub) if (r.sign) |g_| v.sign(g_, v.left + 10, mid, v.p.sub);
    const wide = v.put(faces.label, r.label, x, name, .left, if (r.kind == .value or jump) null else room, v.t.key);
    for (out[0..n], 0..) |l, i| _ = v.put(faces.help, l, x, y + t + 40.6 + 19 * @as(f32, @floatFromInt(i)), .left, null, v.p.sub);
    const rest = v.right - x - wide - 24;

    switch (r.kind) {
        .toggle => |on| v.toggle(r.id, v.right, mid, on, r.off),
        .choice => |q| switch (q.style) {
            .plain => v.segmented(r.id, v.right, mid, q.names, null, q.now, r.off),
            .colors => v.colors(r.id, v.right, mid, q.names, q.now),
        },
        .select => |q| v.select(r.id, v.right, mid, q.names, q.now, r.off, @max(90, @min(parts.select_wide, rest))),
        .range => |q| {
            const now = if (s.held) |k| (if (k.id.eql(r.id)) k.value else q.now) else q.now;
            var b: [40]u8 = undefined;
            const words = if (now == 0 and q.zero != null) q.zero.? else std.fmt.bufPrint(&b, "{d}{s}", .{ @round(now), q.unit }) catch "";
            _ = v.put(faces.number, words, v.right, mid - 0.3, .right, null, v.p.txt);
            v.slider(r.id, v.right - slider_number - sliderWidth(v), mid, sliderWidth(v), q.low, q.high, q.step, now, false, r.off, null);
        },
        .volume => |q| {
            const quiet: Id = .{ .what = .hush, .n = kit.hash(@tagName(r.id.what)) ^ r.id.n };
            const x0 = v.right - slider_number - sliderWidth(v);
            const b: Rect = .{ .x = x0 - 40, .y = mid - 14, .w = 28, .h = 28 };
            const k = v.press(quiet, b);
            if (k.hit) v.does(.{ .set = .{ .id = r.id, .v = .press } });
            if (k.over or k.down) v.box(b, look.inner, v.p.on, null);
            v.sign(if (q.mic) (if (q.muted) .mic_off else .mic) else if (q.muted) .sound_off else .sound, b.x + 14, mid, if (k.over) v.p.ink else v.p.sub);
            v.ring(quiet, b, look.inner);
            var words: [16]u8 = undefined;
            _ = v.put(faces.number, std.fmt.bufPrint(&words, "{d}%", .{q.now}) catch "", v.right, mid - 0.3, .right, null, v.p.txt);
            v.slider(r.id, x0, mid, sliderWidth(v), 0, @floatFromInt(@max(q.most, 1)), 1, @floatFromInt(@min(q.now, q.most)), q.muted, false, if (q.most > 100) 100 / @as(f32, @floatFromInt(q.most)) else null);
        },
        .button => |q| if (v.button(r.id, v.right - v.buttonWidth(q.words, false), mid, 32, q.words, null, q.ready and !r.off)) v.does(.{ .set = .{ .id = r.id, .v = .press } }),
        .value => |q| _ = v.put(faces.number, q, v.right, mid - 0.3, .right, rest, v.p.sub),
        .jump => |q| {
            v.sign(.after, v.right - 8, mid, v.p.sub);
            _ = v.put(faces.number, q.value, v.right - 28, mid - 0.3, .right, rest - 28, if (q.good) v.p.good else v.p.sub);
        },
        .field => |q| v.field(r.id, v.right, mid, q.words, q.hint),
        .count => |q| v.count(r.id, v.right, mid, q.now, r.off),
        .keys => |q| v.keys(r.id, v.right, mid, q),
        .network => |q| {
            const w = v.buttonWidth(q.words, false);
            bars(v, v.right - w - 32, mid, q.bars);
            if (v.button(r.id, v.right - w, mid, 32, q.words, null, true)) v.does(.{ .set = .{ .id = r.id, .v = .press } });
        },
        .head => {},
        .walls, .minis, .monitors, .brand, .sample, .note => unreachable,
    }
    return high;
}
fn rowKey(r: *const Row) u64 {
    return kit.hash(r.label) ^ @as(u64, @backingInt(r.id.what)) << 40 ^ r.id.n;
}

/// The line that joins a row to the switch above it.
fn branch(v: *View, y: f32, more: bool, after_help: bool) void {
    const top: f32 = if (after_help) y - 4 else y - 12;
    const x = v.left + 5;
    const thin = kit.thin(v.ui);
    const end = y + 23;
    // The turn: a corner of a box, the rest of which is cut off.
    kit.clip(v.ui, .{ .x = x, .y = top, .w = 12, .h = end - top });
    kit.box(v.ui, .{ .x = x, .y = top - 20, .w = 40, .h = end - top + 20 }, .{ .radius = 4, .exponent = draw.circle_exponent, .border = .{ .width = thin, .color = v.p.track } });
    kit.unclip(v.ui);
    if (more) kit.box(v.ui, .{ .x = x, .y = y, .w = thin, .h = 46 }, .{ .fill = v.p.track });
}

/// What was found shines for a moment.
fn flash(v: *View, since: u64, r: Rect) void {
    kit.element(v.ui, "found");
    const long: f32 = 1.8;
    const at = @as(f32, @floatFromInt(v.ui.time() -| since)) / second / long;
    if (at >= 1) return;
    var a: f32 = if (at < 0.3) 1 else 1 - (at - 0.3) / 0.7;
    if (v.ui.motion and v.s.choices().motion > 0) {
        if (at < 0.3) v.ui.request(.{ .at = since + @as(u64, @intFromFloat(0.3 * long * second)) }) else v.ui.request(.frame);
        a *= a;
    } else {
        a = 1;
        v.ui.request(.{ .at = since + @as(u64, @intFromFloat(long * second)) });
    }
    v.box(r, 9, v.t.press.fade(a), null);
}

/// How well a network is heard.
fn bars(v: *View, x: f32, mid: f32, n: u8) void {
    for (0..4) |i| {
        const h = 4 + 3.5 * @as(f32, @floatFromInt(i));
        kit.box(v.ui, .{ .x = x + 5 * @as(f32, @floatFromInt(i)), .y = mid + 7.5 - h, .w = 3, .h = h }, .{ .radius = 1, .fill = v.c(if (i < n) v.p.sub else v.p.track) });
    }
}

// ── wallpapers ───────────────────────────────────────────────────────────────────────────────

/// One wallpaper, filling `r`.
pub fn painted(v: *View, wall: []const u8, r: Rect, radius: f32, opacity: f32) void {
    if (v.app.seen) |all| if (r.bottom() <= all.y or r.y >= all.bottom()) return;
    const k = v.ui.info.scale.factor();
    const image = v.s.pictures.get(wall, &v.s.wall(), @intFromFloat(@ceil(r.w * k)), @intFromFloat(@ceil(r.h * k))) orelse
        // It was taken away while it was shown.
        return v.box(r, radius, v.p.flat, null);
    v.ui.list.image(.{ .rect = r, .radius = radius, .exponent = look.exponent, .image = image, .opacity = opacity }) catch |e| v.ui.fail(e);
}

/// The three used last. All of them have a window of their own.
fn wallpapers(v: *View, r: *const Row, top: f32) f32 {
    const s = v.s;
    const every = s.wallsNow();
    const now = s.choices().wall.name;
    if (s.found) |*f| if (f.id.eql(r.id)) {
        v.found = .{ .x = v.left, .y = top, .w = v.right - v.left, .h = 120 };
    };
    kit.element(v.ui, "wallpapers");
    _ = v.put(faces.head, "Wallpaper", v.left, top + 15, .left, null, v.p.ink);
    viewAll(v, top + 15, every.len);
    const y = top + 42;
    const w = (v.right - v.left - 28) / 3;
    const h = w / 2.04;
    for (s.threeNow(), 0..) |i, column| {
        const q: Rect = .{ .x = v.left + @as(f32, @floatFromInt(column)) * (w + 14), .y = y, .w = w, .h = h };
        card(v, &every[i], i, q, std.mem.eql(u8, every[i].slice(), now));
    }
    if (!std.mem.eql(u8, now, "plain")) return 42 + h;
    plains(v, v.left, y + h + 14 + 16);
    return 42 + h + 14 + 32;
}
/// "View all 19 ›"
fn viewAll(v: *View, mid: f32, n: usize) void {
    const id: Id = .{ .what = .all };
    var b: [8]u8 = undefined;
    const many = std.fmt.bufPrint(&b, "{d}", .{n}) catch "";
    const words = v.wide(faces.choice, "View all");
    const number = v.wide(faces.choice, many);
    const w = 13 + words + 8 + number + 8 + 25;
    const r: Rect = .{ .x = v.right - w, .y = mid - 15, .w = w, .h = 30 };
    const k = v.press(id, r);
    v.box(r, pal.button, if (k.over or k.down) v.p.on else v.p.flat, v.t.rule);
    _ = v.put(faces.choice, "View all", r.x + 13, mid - 0.4, .left, null, v.p.ink);
    _ = v.put(faces.choice, many, r.x + 21 + words, mid - 0.4, .left, null, v.p.sub);
    v.sign(.after, r.right() - 18, mid, v.p.sub);
    v.ring(id, r, pal.button);
    if (k.hit) v.does(.{ .set = .{ .id = id, .v = .press } });
}

/// One wallpaper to choose. The mouse on it, or the keys, bring up what else can be done with it.
pub fn card(v: *View, wall: *const pictures.Wall, i: usize, r: Rect, on: bool) void {
    const name = wall.slice();
    const all = v.s.window == .walls;
    const id: Id = .{ .what = .wall, .n = kit.hash(name) };
    const large: Id = .{ .what = .large, .n = id.n };
    const remove: Id = .{ .what = .remove, .n = id.n };
    const keyed = v.s.ringed and (v.s.focused(id) or v.s.focused(large) or v.s.focused(remove));
    const k = v.press(id, r);
    if (k.hit and !on) v.does(.{ .set = .{ .id = id, .v = .{ .pick = i } } });
    if (v.app.seen) |area| if (r.bottom() < area.y - 6 or r.y > area.bottom() + 6) return;
    painted(v, name, r, pal.card, 1);
    // The small buttons lie over it, and the mouse on those is still on the picture.
    const side: f32 = if (all) 28 else 26;
    const n: usize = if (all and wall.kind == .own) 2 else 1;
    var b: [2]Rect = undefined;
    var over = k.over;
    var told: [2]kit.Press = undefined;
    for (b[0..n], told[0..n], 0..) |*q, *o, j| {
        q.* = .{ .x = r.right() - 7 - side - (side + 4) * @as(f32, @floatFromInt(n - 1 - j)), .y = r.y + 7, .w = side, .h = side };
        o.* = kit.pressN(v.ui, if (j == 0) "large" else "remove", id.n, kit.seen(v.app, q.*));
        over = over or o.over or o.down;
    }
    if (over) v.box(r, pal.card, Color.white.withAlpha(0.05), null);
    v.box(r, pal.card, .transparent, Color.white.withAlpha(0.125));
    const words = pictures.titleOf(name);
    const wide = @min(v.wide(faces.wall, words), r.w - 30);
    v.box(.{ .x = r.x + 7, .y = r.bottom() - 30, .w = wide + 16, .h = 23 }, look.inner, .hexAlpha(0x0b0c11, 0.77), null);
    _ = v.put(faces.wall, words, r.x + 15, r.bottom() - 18.7, .left, wide + 0.5, .white);
    for (b[0..n], told[0..n], 0..) |q, o, j| {
        const what = if (j == 0) large else remove;
        // Among many pictures only those of the one the keys are on: they would be hundreds.
        const act = if (keyed or !all) v.s.stop(what, q) else null;
        if (!over and !keyed) continue;
        v.box(q, pal.button, .hexAlpha(0x101116, if (o.over) 1 else 0.8), null);
        v.sign(if (j == 0) .expand else .trash, q.x + side / 2, q.y + side / 2, .white);
        if (keyed) v.ring(what, q, pal.button);
        if (o.hit or act == .press) v.does(.{ .set = .{ .id = what, .v = .press } });
    }
    if (on) v.outline(r, pal.card, 2, v.p.hot);
    if (v.s.ringed and v.s.focused(id)) v.outline(r, pal.card, if (on) 5 else 2, v.p.cool);
}

/// The colours of the wallpaper without a picture.
fn plains(v: *View, x: f32, mid: f32) void {
    const now = v.s.choices().wall.plain;
    for (Settings.plains, 0..) |color, i| {
        const id: Id = .{ .what = .plain, .n = i };
        const r: Rect = .{ .x = x + 32 * @as(f32, @floatFromInt(i)), .y = mid - 11, .w = 22, .h = 22 };
        if (v.press(id, r).hit) v.does(.{ .set = .{ .id = id, .v = .{ .pick = i } } });
        v.box(r, look.inner, .hex(color), v.t.rule);
        if (now == color) v.outline(r, look.inner, 1, v.p.hot);
        if (v.s.ringed and v.s.focused(id)) v.outline(r, look.inner, 3, v.p.cool);
    }
}

/// Small desktops: where the panel is, where windows open, or where messages come.
fn minis(v: *View, r: *const Row, start: f32) f32 {
    const s = v.s;
    const q = r.kind.minis;
    var top = start;
    if (q.of == .corner) {
        // The place and trying it are one thing.
        _ = v.put(faces.head, r.label, v.left, top + 16, .left, null, v.p.ink);
        if (v.button(.{ .what = .note }, v.right - v.buttonWidth("Send test", false), top + 16, 32, "Send test", null, true)) v.does(.{ .set = .{ .id = .{ .what = .note }, .v = .press } });
        top += 37;
    }
    const n = q.names.len;
    const w = (v.right - v.left - 14 * @as(f32, @floatFromInt(n - 1))) / @as(f32, @floatFromInt(n));
    const h = w / @as(f32, if (q.of == .mode) 2.3 else if (n > 2) 1.78 else 2.55);
    const y = top + @as(f32, if (q.of == .mode) 3 else 7);
    if (s.found) |*f| if (f.id.eql(r.id)) {
        v.found = .{ .x = v.left, .y = y, .w = v.right - v.left, .h = h };
    };
    const whole: Rect = .{ .x = v.left, .y = y, .w = v.right - v.left, .h = h };
    if (s.stop(r.id, whole)) |a| {
        const next: usize = switch (a) {
            .first => 0,
            .last => n - 1,
            .less => q.now -| 1,
            .more => @min(n - 1, q.now + 1),
            else => q.now,
        };
        if (next != q.now) v.does(.{ .set = .{ .id = r.id, .v = .{ .pick = next } } });
    }
    for (0..n) |i| {
        const c: Rect = .{ .x = v.left + (w + 14) * @as(f32, @floatFromInt(i)), .y = y, .w = w, .h = h };
        const k = kit.pressN(v.ui, "mini", i, kit.seen(v.app, .{ .x = c.x, .y = c.y, .w = w, .h = h + 26 }));
        kit.elementN(v.ui, "mini", i);
        if (k.hit) {
            s.take(r.id);
            if (i != q.now) v.does(.{ .set = .{ .id = r.id, .v = .{ .pick = i } } });
        }
        const side = if (q.of == .side) std.enums.values(prefs.Side)[i] else s.choices().panel.side;
        switch (q.of) {
            .mode => modePicture(v, c, i),
            .corner => banner(v, c, i == 1, side),
            else => desktop(v, c, q.of == .place and i == 0, side),
        }
        if (k.over) v.box(c, pal.card, Color.white.withAlpha(0.05), null);
        v.box(c, pal.card, .transparent, Color.white.withAlpha(0.125));
        if (i == q.now) v.outline(c, pal.card, 2, v.p.hot);
        if (i == q.now and s.ringed and s.focused(r.id)) v.outline(c, pal.card, 5, v.p.cool);
        _ = v.put(faces.body, q.names[i], c.x, c.bottom() + 15.5, .left, null, if (i == q.now or k.over) v.p.ink else v.p.txt);
    }
    return y - start + h + 26;
}
/// Two windows, by day, by night, or one of each.
fn modePicture(v: *View, c: Rect, which: usize) void {
    var g: draw.Gradient = .{ .rect = c, .radius = pal.card, .exponent = look.exponent, .angle = if (which == 2) 105 else 160, .stop_count = if (which == 2) 4 else 2 };
    if (which == 2) {
        // The two halves meet along a slanted line. It is as wide as a dot and a half, so it has no steps.
        const a = std.math.degreesToRadians(105.0);
        const long = @abs(c.w * @sin(a)) + @abs(c.h * @cos(a));
        const soft = 0.75 / v.ui.info.scale.factor() / long;
        g.stops[0..4].* = .{ .{ .at = 0, .color = .hex(0xfbfaff) }, .{ .at = 0.5 - soft, .color = .hex(0xc8d7ff) }, .{ .at = 0.5 + soft, .color = .hex(0x0b0d18) }, .{ .at = 1, .color = .hex(0x1a1b52) } };
    } else g.stops[0..2].* = if (which == 0) .{ .{ .at = 0.2, .color = .hex(0xfbfaff) }, .{ .at = 1, .color = .hex(0xbcd0ff) } } else .{ .{ .at = 0.3, .color = .hex(0x0b0d18) }, .{ .at = 1, .color = .hex(0x1a1b52) } };
    v.ui.list.gradient(g) catch |e| v.ui.fail(e);
    // Where each window is, in hundredths, and its colour.
    const Pane = struct { [4]f32, u24 };
    const panes: [2]Pane = switch (which) {
        0 => .{ .{ .{ 16, 22, 46, 58 }, 0xffffff }, .{ .{ 40, 36, 44, 50 }, 0xeef1fb } },
        1 => .{ .{ .{ 16, 22, 46, 58 }, 0x1d2030 }, .{ .{ 40, 36, 44, 50 }, 0x2a2e42 } },
        else => .{ .{ .{ 9, 22, 36, 58 }, 0xffffff }, .{ .{ 55, 22, 36, 58 }, 0x2a2e42 } },
    };
    for (panes) |q| {
        const r: Rect = .{ .x = c.x + c.w * q[0][0] / 100, .y = c.y + c.h * q[0][1] / 100, .w = c.w * q[0][2] / 100, .h = c.h * q[0][3] / 100 };
        v.ui.list.box(r, .{ .radius = 6, .exponent = look.exponent, .fill = .hex(q[1]) }, .{ .dy = 4, .blur = 14, .color = Color.black.withAlpha(0.2) }) catch |e| v.ui.fail(e);
    }
}
/// A small desktop with a message in one of its corners.
fn banner(v: *View, c: Rect, high: bool, side: prefs.Side) void {
    painted(v, v.s.choices().wall.name, c, pal.card, 1);
    strip(v, c, side);
    // Beside the dock, as on the screen.
    const w = @round(@min(c.w * 0.36, if (side == .dock) c.w / 2 - 46 - 9 - 8 else c.w));
    const b: Rect = .{ .x = c.right() - w - 9, .y = if (high) c.y + 9 + @as(f32, if (side != .bottom) 13 else 0) else c.bottom() - 9 - 27 - @as(f32, if (side != .bottom) 0 else 13), .w = w, .h = 27 };
    v.ui.list.box(b, .{ .radius = look.inner, .exponent = look.exponent, .fill = v.p.pop, .border = .{ .width = 1, .color = Color.white.withAlpha(0.17) } }, .{ .dy = 3, .blur = 8, .color = Color.black.withAlpha(0.267) }) catch |e| v.ui.fail(e);
    kit.box(v.ui, .{ .x = b.x + 8, .y = b.y + 8, .w = 11, .h = 11 }, .{ .radius = 3, .fill = v.p.cool });
    for ([_]f32{ 0.5, 0.36 }, 0..) |part, i| kit.box(v.ui, .{ .x = b.x + 27, .y = b.y + 8.5 + 6.5 * @as(f32, @floatFromInt(i)), .w = b.w * part, .h = 3 }, .{ .radius = 1.5, .fill = if (i == 0) v.p.txt else v.p.track });
}
fn desktop(v: *View, c: Rect, aside: bool, side: prefs.Side) void {
    painted(v, v.s.choices().wall.name, c, pal.card, 1);
    const p: Rect = .{ .x = c.x + c.w * @as(f32, if (aside) 0.09 else 0.27), .y = c.y + c.h * @as(f32, if (aside) 0.11 else 0.19), .w = c.w * 0.46, .h = c.h * 0.58 };
    v.ui.list.box(p, .{ .radius = look.inner, .exponent = look.exponent, .fill = v.t.content }, .{ .dy = 6, .blur = 15, .color = Color.black.withAlpha(0.267) }) catch |e| v.ui.fail(e);
    kit.clip(v.ui, .{ .x = p.x, .y = p.y, .w = p.w, .h = p.h * 0.18 });
    kit.box(v.ui, p, .{ .radius = look.inner, .exponent = look.exponent, .fill = v.p.pop });
    kit.unclip(v.ui);
    v.line(p.x, p.y + p.h * 0.18 - 1, p.w);
    v.box(.{ .x = p.x - 1, .y = p.y - 1, .w = p.w + 2, .h = p.h + 2 }, 5, .transparent, Color.white.withAlpha(0.2));
    for ([_]f32{ 0.65, 0.65, 0.38 }, 0..) |part, i| {
        const y = p.y + p.h * 0.18 + p.w * 0.06 + (p.w * 0.06 + p.h * 0.05) * @as(f32, @floatFromInt(i));
        kit.box(v.ui, .{ .x = p.x + p.w * 0.1, .y = y, .w = p.w * part, .h = p.h * 0.05 }, .{ .radius = 2, .fill = v.p.track });
    }
    strip(v, c, side);
}
/// The panel with its apps; or the thin bar, and the dock. Solid enough to be seen on any wallpaper.
fn strip(v: *View, c: Rect, side: prefs.Side) void {
    const p = v.p;
    const fill = if (p.light) Color.white else p.bar.mix(p.ink, 0.2);
    const tall: f32 = 11;
    const r: Rect = .{ .x = c.x, .y = if (side == .bottom) c.bottom() - tall else c.y, .w = c.w, .h = tall };
    kit.clip(v.ui, r);
    v.box(c, pal.card, fill, null);
    kit.unclip(v.ui);
    if (side != .dock) {
        for (0..7) |i| kit.box(v.ui, .{ .x = kit.onPixel(v.ui, c.x + c.w / 2 - 26) + 8 * @as(f32, @floatFromInt(i)), .y = r.y + 4, .w = 4, .h = 3 }, .{ .radius = 1, .fill = p.txt });
        return;
    }
    for (0..3) |i| kit.box(v.ui, .{ .x = c.x + 6 + 8 * @as(f32, @floatFromInt(i)), .y = r.y + 4, .w = 4, .h = 3 }, .{ .radius = 1, .fill = p.txt });
    for ([_][2]f32{ .{ 36, 4 }, .{ 28, 4 }, .{ 20, 14 } }) |q| kit.box(v.ui, .{ .x = c.right() - q[0], .y = r.y + 4, .w = q[1], .h = 3 }, .{ .radius = 1.5, .fill = p.txt });
    const d: Rect = .{ .x = kit.onPixel(v.ui, c.x + c.w / 2 - 46), .y = kit.onPixel(v.ui, c.bottom() - 6 - 17), .w = 92, .h = 17 };
    kit.box(v.ui, d, .{ .radius = 5, .exponent = look.exponent, .fill = fill });
    for (0..7) |i| kit.box(v.ui, .{ .x = d.x + 6 + 12.17 * @as(f32, @floatFromInt(i)), .y = d.y + 5, .w = 7, .h = 7 }, .{ .radius = 1.5, .fill = p.txt });
}

// ── displays ─────────────────────────────────────────────────────────────────────────────────

/// Every display as it is: its shape, and the wallpaper on it.
fn monitors(v: *View, top: f32) f32 {
    const s = v.s;
    const all = s.screens.items;
    const high: f32 = 204;
    kit.element(v.ui, "displays");
    v.box(.{ .x = v.left, .y = top, .w = v.right - v.left, .h = high }, look.round, v.p.flat, null);
    if (all.len == 0) return high;
    const gap: f32 = 40;
    const n: f32 = @floatFromInt(all.len);
    const most = @min(192, (v.right - v.left - 48 - gap * (n - 1)) / n);
    var size: [8][2]f32 = undefined;
    var whole: f32 = -gap;
    for (all[0..@min(8, all.len)], 0..) |*o, i| {
        const m = o.mode(null);
        const wide: f32 = @floatFromInt(@max(1, m.width));
        const tall: f32 = @floatFromInt(@max(1, m.height));
        const k = @min(most / wide, 108 / tall);
        size[i] = .{ @round(wide * k), @round(tall * k) };
        whole += @max(size[i][0], most * 0.8) + gap;
    }
    var x = (v.left + v.right - whole) / 2;
    var arena: std.heap.ArenaAllocator = .init(v.app.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for (all[0..@min(8, all.len)], 0..) |*o, i| {
        const cell = @max(size[i][0], most * 0.8);
        const r: Rect = .{ .x = @round(x + (cell - size[i][0]) / 2), .y = top + 24 + (108 - size[i][1]) / 2, .w = size[i][0], .h = size[i][1] };
        const id: Id = .{ .what = .monitor, .n = i };
        if (all.len > 1) {
            if (v.press(id, r).hit) v.does(.{ .set = .{ .id = id, .v = .{ .pick = i } } });
        } else kit.elementN(v.ui, "monitor", i);
        painted(v, s.choices().wall.name, r, 6, 1);
        v.box(.{ .x = r.x - 1, .y = r.y - 1, .w = r.w + 2, .h = r.h + 2 }, 7, .transparent, v.p.dim);
        var b: [24]u8 = undefined;
        const name = if (all.len > 1) std.fmt.bufPrint(&b, "Display {d}", .{i + 1}) catch "" else "Display";
        if (all.len > 1) {
            const on = i == @min(s.screen, all.len - 1);
            if (on) v.outline(r, 6, 3, v.p.hot);
            if (s.ringed and s.focused(id)) v.outline(r, 6, if (on) 6 else 3, v.p.cool);
            _ = v.put(faces.big, name[8..], r.x + r.w / 2, r.y + r.h / 2 + 1, .middle, null, Color.black.withAlpha(0.45));
            _ = v.put(faces.big, name[8..], r.x + r.w / 2, r.y + r.h / 2, .middle, null, .white);
        }
        _ = v.put(faces.strong, name, x + cell / 2, top + 153.5, .middle, null, v.p.ink);
        const m = o.now orelse o.mode(null);
        const words = a.print("{s} · {s}", .{ screens.dots(a, .{ m.width, m.height }), screens.hertz(a, m.rate, o.rates(a, .{ m.width, m.height })) }) catch "";
        _ = v.put(faces.body, words, x + cell / 2, top + 176.5, .middle, cell + gap - 8, v.p.sub);
        x += cell + gap;
    }
    return high;
}

fn brand(v: *View, top: f32) f32 {
    const high: f32 = 108.89;
    kit.element(v.ui, "brand");
    v.box(.{ .x = v.left, .y = top, .w = v.right - v.left, .h = high }, look.round, v.p.flat, null);
    const x = v.left + 51;
    const y = top + high / 2;
    // The ring: what is above is warm, what is at the left cool.
    arc(v, x, y, 315, 495, v.p.ink);
    arc(v, x, y, 135, 225, v.p.cool);
    arc(v, x, y, 225, 315, v.p.hot);
    _ = v.put(faces.brand, "RyOS", v.left + 93, top + 43, .left, null, v.p.ink);
    _ = v.put(faces.small, "Experimental desktop", v.left + 93, top + 73.3, .left, null, v.p.sub);
    return high;
}
/// A piece of a ring 50 wide and 4 thick. Degrees go round as a clock does, from the right.
fn arc(v: *View, x: f32, y: f32, from: f32, to: f32, color: Color) void {
    const steps = 48;
    var points: [2 * (steps + 1)][2]f32 = undefined;
    for (0..steps + 1) |i| {
        const a = std.math.degreesToRadians(from + (to - from) * @as(f32, @floatFromInt(i)) / steps);
        points[i] = .{ 25 + 25 * @cos(a), 25 + 25 * @sin(a) };
        points[2 * steps + 1 - i] = .{ 25 + 21 * @cos(a), 25 + 21 * @sin(a) };
    }
    v.ui.list.path(.{ .x = x - 25, .y = y - 25, .w = 50, .h = 50 }, .{ 50, 50 }, &.{&points}, .{ .fill = color }) catch |e| v.ui.fail(e);
}

// ── what was found ───────────────────────────────────────────────────────────────────────────

fn results(v: *View, top: f32) f32 {
    const s = v.s;
    var y = top + 4;
    if (s.hits.len == 0) {
        kit.element(v.ui, "nothing");
        var b: [1200]u8 = undefined;
        const typed = std.mem.trim(u8, s.field.text(), " ");
        const words = std.fmt.bufPrint(&b, "No results for “{s}”. Try “wallpaper”, “sound” or “mouse”.", .{typed}) catch "";
        return y + 20 + 21 * @as(f32, @floatFromInt(v.lines(faces.plain, words, v.left, y + 14, v.right - v.left, 21, v.p.sub)));
    }
    for (s.hits, 0..) |*h, i| {
        const r: Rect = .{ .x = v.left - 10, .y = y, .w = v.right - v.left + 20, .h = 56 };
        const k = kit.pressN(v.ui, "result", i, kit.seen(v.app, r));
        kit.elementN(v.ui, "result", i);
        const picked = i == s.cursor;
        if (picked or k.over or k.down) v.box(r, look.inner, if (picked) v.p.flat else v.p.over, null);
        if (picked) kit.box(v.ui, .{ .x = r.x, .y = r.y + 20, .w = 3, .h = 16 }, .{ .radius = 1.5, .fill = v.p.hot });
        v.sign(pages.sign(h.page), r.x + 26, r.y + 28, v.p.sub);
        _ = v.put(faces.label, h.row.alone(), r.x + 48, r.y + 17.5, .left, r.w - 90, v.t.key);
        _ = v.put(faces.help, pages.title(h.page), r.x + 48, r.y + 38.5, .left, r.w - 90, v.p.sub);
        v.sign(.after, r.right() - 18, r.y + 28, v.p.sub);
        if (k.hit) v.does(.{ .hit = i });
        if (picked and s.reveal) {
            s.reveal = false;
            const area = s.scroll.area;
            if (r.y < area.y + 8) s.scroll.wheel(v.app, r.y - area.y - 8) else if (r.bottom() > area.bottom() - 8) s.scroll.wheel(v.app, r.bottom() - area.bottom() + 8);
            v.ui.refresh();
        }
        y += 58;
    }
    return y;
}

/// The chosen fonts, seen before they are read about.
fn sample(v: *View, top: f32) f32 {
    kit.element(v.ui, "sample");
    const r: Rect = .{ .x = v.left, .y = top, .w = v.right - v.left, .h = 124 };
    v.box(r, pal.card, v.p.flat, null);
    const lines = [_][]const u8{ "$ sudo pacman -Syu", "0O 1lI {} => 12 345" };
    const w = @min(@ceil(@max(v.wide(faces.code, lines[0]), v.wide(faces.code, lines[1]))) + 32, r.w - 52);
    const q: Rect = .{ .x = r.right() - 26 - w, .y = r.y + 26, .w = w, .h = 72 };
    const room = q.x - 28 - r.x - 26;
    _ = v.put(faces.brand, "Morning light", r.x + 26, r.y + 50.8, .left, room, v.p.ink);
    _ = v.put(faces.help, "The quick brown fox jumps over the lazy dog.", r.x + 26, r.y + 81.5, .left, room, v.p.sub);
    v.box(q, 6, v.p.flat, null);
    for (lines, 0..) |l, i| _ = v.put(faces.code, l, q.x + 16, q.y + 24 + 24 * @as(f32, @floatFromInt(i)), .left, w - 31, v.p.ink);
    return r.h;
}

// ── what opens over the page ─────────────────────────────────────────────────────────────────

/// The names of the choice whose list is open, and which one it is now.
pub fn choicesOf(s: *Settings, id: Id) ?struct { names: []const []const u8, now: ?usize } {
    for (s.rowsNow()) |g| for (g.rows) |r| if (r.id.eql(id) and r.kind == .select) return .{ .names = r.kind.select.names, .now = r.kind.select.now };
    return null;
}

const menu_row = 32;
fn menu(v: *View) void {
    const s = v.s;
    const m = &s.menu.?;
    const all = choicesOf(s, m.id) orelse {
        s.menu = null;
        return;
    };
    // Whatever else is pressed only closes it.
    const veil = kit.press(v.ui, "veil", .{ .x = 0, .y = 0, .w = v.w, .h = v.h });
    if (veil.hit) v.does(.{ .menu = null });
    const whole: f32 = menu_row * @as(f32, @floatFromInt(all.names.len)) + 8;
    const under = v.h - 10 - (m.r.bottom() + 4);
    const over = m.r.y - 4 - (head + 4);
    const down = under >= @min(whole, 232) or under >= over;
    const high = @min(whole, @min(if (down) under else over, 392));
    const wide = @max(m.r.w, @min(360, v.s.widget(m.id).wide + 44));
    const r: Rect = .{ .x = m.r.right() - wide, .y = if (down) m.r.bottom() + 4 else m.r.y - 4 - high, .w = wide, .h = high };
    // Nothing under it can be pressed through its edges.
    _ = v.ui.handle("menu", r);
    kit.element(v.ui, "menu");
    v.ui.list.box(r, .{ .radius = look.round, .exponent = look.exponent, .fill = v.p.pop }, .{ .dy = 8, .blur = 28, .color = v.p.shade }) catch |e| v.ui.fail(e);
    v.box(r, look.round, .transparent, v.p.hair);
    if (m.fresh) {
        // What is chosen is in sight at once.
        m.scroll.to = std.math.clamp(menu_row * (@as(f32, @floatFromInt(m.at)) + 0.5) - high / 2 + 4, 0, @max(0, whole - high));
        m.scroll.at.jump(m.scroll.to) catch {};
        m.fresh = false;
    }
    if (m.follow) {
        m.follow = false;
        const top = menu_row * @as(f32, @floatFromInt(m.at));
        m.scroll.to = std.math.clamp(m.scroll.to, @max(0, top + menu_row + 8 - high), top);
    }
    const area: Rect = .{ .x = r.x, .y = r.y + 1, .w = r.w, .h = r.h - 2 };
    const at = m.scroll.begin(v.ui, v.app, area, whole - 2);
    defer m.scroll.end(v.ui, v.app);
    for (all.names, 0..) |n, i| {
        const q: Rect = .{ .x = r.x + 4, .y = r.y + 4 + menu_row * @as(f32, @floatFromInt(i)) - at, .w = r.w - 8, .h = menu_row };
        if (q.bottom() < r.y or q.y > r.bottom()) continue;
        const ground_: Rect = .{ .x = q.x, .y = q.y + 1, .w = q.w, .h = q.h - 2 };
        const k = kit.pressN(v.ui, "choice", i, kit.seen(v.app, q));
        kit.elementN(v.ui, "choice", i);
        if (k.over and s.pointed) m.at = i;
        if (m.at == i) v.box(ground_, look.inner, if (k.down) v.p.on else v.p.over, null);
        if (all.now == i) kit.box(v.ui, .{ .x = q.x, .y = q.y + 9, .w = 2, .h = 14 }, .{ .radius = 1, .fill = v.p.hot });
        _ = v.put(faces.choice, n, q.x + 10, q.y + menu_row / 2, .left, q.w - 20, if (all.now == i) v.p.ink else v.p.txt);
        if (k.hit) v.does(.{ .set = .{ .id = m.id, .v = .{ .pick = i } } });
    }
}

fn snack(v: *View) void {
    const s = v.s;
    if (s.snack.until <= s.app.time) return;
    kit.element(v.ui, "snack");
    const words = s.snack.words.slice();
    const w = @min(v.wide(faces.body, words), (v.w - v.rail) * 0.9 - 32);
    const r: Rect = .{ .x = v.rail + (v.w - v.rail - w - 32) / 2, .y = v.h - 16 - 37, .w = w + 32, .h = 37 };
    v.ui.list.box(r, .{ .radius = 6, .exponent = look.exponent, .fill = v.t.key }, .{ .dy = 5, .blur = 25, .color = Color.black.withAlpha(0.2) }) catch |e| v.ui.fail(e);
    _ = v.put(faces.body, words, r.x + 16, r.y + 18.5, .left, w + 1, v.t.content);
}

fn dialog(v: *View) void {
    const s = v.s;
    const d = &s.dialog.?;
    // Only what is in it can be reached.
    s.stops.clearRetainingCapacity();
    _ = v.ui.handle("dialog veil", .{ .x = 0, .y = 0, .w = v.w, .h = v.h });
    kit.element(v.ui, "dialog");
    kit.box(v.ui, .{ .x = 0, .y = 0, .w = v.w, .h = v.h }, .{ .fill = if (v.p.light) .hexAlpha(0x1a2144, 0.2) else .hexAlpha(0x05060c, 0.4) });
    const no: Id = .{ .what = .no };
    const yes: Id = .{ .what = .yes };
    var q: question.Question = .{
        .art = switch (d.what) {
            .display => .{ .count = .{
                .left = @intCast((d.until -| s.app.time + second - 1) / second),
                .part = @as(f32, @floatFromInt((d.until -| s.app.time + second - 1) / second)) / 15,
            } },
            .forget => .{ .sign = .windows },
            .keys => .{ .sign = .keyboard },
            .reset_keys => .{ .sign = .again },
            .wifi => .{ .sign = .wifi },
            .admin => .{ .sign = .padlock },
            .clear => .{ .sign = .trash },
        },
        .title = d.title.slice(),
        .words = d.words.slice(),
        .keys = if (d.what != .keys) .no else if (d.ready) .pressed else .said,
        .yes = d.yes,
        .no = d.no,
        .ready = d.ready,
        .on = if (!s.ringed) .nothing else if (s.focused(no)) .no else if (s.focused(yes)) .yes else .nothing,
    };
    var b: [200]u8 = undefined;
    if (d.secret) question.withPassword(&q, &d.ask, s.app.time, &b);
    const high = question.height(v.ui.fonts, &q);
    const r: Rect = .{ .x = @round((v.w - question.wide) / 2), .y = @round((v.h - high) / 2 - v.h * 0.04), .w = question.wide, .h = high };
    kit.groundOf(v.ui, v.app, r, 50, 18, v.p.pop);
    const said = question.view(v.ui, v.app, r, &q, &d.ask.moves);
    const by_no = s.stop(no, said.no) == .press;
    const by_yes = s.stop(yes, said.yes) == .press;
    if (said.hit == .no or by_no) v.does(.{ .answer = false }) else if (said.hit == .yes or by_yes and q.ready) v.does(.{ .answer = true });
    if (said.hit == .eye) {
        d.ask.shown = !d.ask.shown;
        s.stir();
    }
}

/// One wallpaper as large as the screen.
fn viewer(v: *View, name: []const u8) void {
    const s = v.s;
    s.stops.clearRetainingCapacity();
    kit.element(v.ui, "viewer");
    painted(v, name, .{ .x = 0, .y = 0, .w = v.w, .h = v.h }, 0, 1);
    const close: Rect = .{ .x = v.w - 54, .y = 20, .w = 34, .h = 34 };
    const id: Id = .{ .what = .done };
    const k = v.press(id, close);
    kit.circle(v.ui, close.x + 17, close.y + 17, 17, .hexAlpha(0x101116, if (k.over) 1 else 0.8));
    v.sign(.close, close.x + 17, close.y + 17, .white);
    v.ring(id, close, 17);
    if (k.hit) v.does(.{ .look = null });

    const now = std.mem.eql(u8, name, s.choices().wall.name);
    const words = pictures.titleOf(name);
    const use = if (now) "Done" else "Use wallpaper";
    const named = std.math.clamp(v.wide(faces.body, words), 95, @max(95, v.w * 0.25));
    const last = v.buttonWidth(use, false);
    const w = 8 + 28 + 6 + named + 6 + 28 + 6 + last + 8;
    const r: Rect = .{ .x = @round((v.w - w) / 2), .y = v.h - 32 - 48, .w = w, .h = 48 };
    kit.element(v.ui, "viewer bar");
    _ = v.ui.handle("viewer bar", r);
    v.ui.list.box(r, .{ .radius = look.round, .exponent = look.exponent, .fill = v.p.pop }, .{ .dy = 4, .blur = 18, .color = Color.black.withAlpha(0.27) }) catch |e| v.ui.fail(e);
    const mid = r.y + 24;
    var x = r.x + 8;
    if (step(v, .before, .before, x, mid)) v.does(.{ .look = -1 });
    x += 34;
    _ = v.put(faces.body, words, x + named / 2, mid, .middle, named + 0.5, v.p.ink);
    x += named + 6;
    if (step(v, .after, .after, x, mid)) v.does(.{ .look = 1 });
    x += 34;
    if (v.solid(.{ .what = .yes }, x, mid, 32, use, true)) v.does(.{ .look = 0 });
}
fn step(v: *View, what: pages.What, sign: kit.Sign, x: f32, mid: f32) bool {
    const r: Rect = .{ .x = x, .y = mid - 14, .w = 28, .h = 28 };
    const k = v.press(.{ .what = what }, r);
    if (k.over or k.down) v.box(r, look.inner, v.p.on, null);
    v.sign(sign, x + 14, mid, if (k.over) v.p.ink else v.p.sub);
    v.ring(.{ .what = what }, r, look.inner);
    return k.hit;
}
