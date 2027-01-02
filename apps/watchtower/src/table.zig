//! The list of apps and processes: how it is made up, the search, the columns, the rows, and the
//! line under it all.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const model_mod = @import("model.zig");
const columns = @import("columns.zig");
const look = @import("look.zig");
const words = @import("words.zig");

const draw = zui.draw;
const Ui = zui.Ui;
const Rect = draw.Rect;
const App = app_mod.App;
const Item = model_mod.Item;
const Column = columns.Column;
const Pal = look.Pal;
const put = look.put;
const style = look.style;

pub const foot_height = 48;
const head_height = 36;

/// The columns there is room for, or the ones picked.
pub fn shown(app: *const App, W: f32) columns.Set {
    if (app.chosen) |c| return c;
    var s: columns.Set = .empty;
    for ([_]Column{ .name, .pid, .cpu, .mem }) |c| s.insert(c);
    if (W >= 680) for ([_]Column{ .gpu, .disk }) |c| s.insert(c);
    if (W >= 786) s.insert(.net);
    if (W >= 866) s.insert(.started);
    if (W >= 990) s.insert(.user);
    const m: Column = .of(app.metric);
    if (!s.contains(m)) {
        s.remove(if (W < 680) .mem else .disk);
        s.insert(m);
    }
    return s;
}

const Place = struct { c: Column, w: f32 };
/// The order they stand in.
const order = [_]Column{ .name, .pid, .ppid, .user, .state, .started, .threads, .nice, .cpu, .mem, .gpu, .disk, .net, .read, .write, .down, .up, .rss, .swap, .fds, .wait, .group, .cmd };

pub fn view(ui: *Ui, app: *App, pal: *const Pal, W: f32, H: f32, edge: f32, tools_mid: f32) void {
    tools(ui, app, pal, W, edge, tools_mid);

    // How wide each column is; the name has what is left.
    var places: [order.len]Place = undefined;
    var n: usize = 0;
    const set = shown(app, W);
    const metric: Column = .of(app.metric);
    var need: f32 = 0;
    for (order) |c| if (set.contains(c)) {
        const w = if (c == .name) 184 + edge else if (c == metric) @max(116, c.width() + @as(f32, if (c == .cpu) 40 else 52)) else c.width();
        places[n] = .{ .c = c, .w = w };
        need += w;
        n += 1;
    };
    // The last one ends where the page does, not where its room does.
    places[n - 1].w += edge - 9;
    need += edge - 9;
    if (need < W) places[0].w += W - need;
    const long = @max(W, need);
    app.across_most = long - W;
    app.across = look.onPixel(ui.info.scale, std.math.clamp(app.across, 0, app.across_most));

    const top = tools_mid + 26;
    const start = top + head_height + 1;
    const area: Rect = .{ .x = 0, .y = start, .w = W, .h = @max(0, H - foot_height - start) };
    header(ui, app, pal, places[0..n], .{ .x = 0, .y = top, .w = W, .h = head_height }, edge);
    rows(ui, app, pal, places[0..n], area, edge, long);
    foot(ui, app, pal, W, H, edge);
}

fn tools(ui: *Ui, app: *App, pal: *const Pal, W: f32, edge: f32, mid: f32) void {
    const st = style(.medium, 13);
    const names = [_][]const u8{ "Apps", "Processes", "Tree" };
    var wide: [3]f32 = undefined;
    var all: f32 = 6 + 4;
    for (names, &wide) |s, *w| {
        w.* = @ceil(look.wide(ui, st, s)) + @as(f32, if (W < 650) 18 else 24);
        all += w.*;
    }
    look.element(ui, "modes");
    look.box(ui, .{ .x = edge, .y = mid - 16.5, .w = all, .h = 33 }, .{ .radius = 8, .fill = pal.fade });
    var x = edge + 3;
    for (names, wide, std.enums.values(app_mod.Mode)) |s, w, m| {
        const r: Rect = .{ .x = x, .y = mid - 13.5, .w = w, .h = 27 };
        const h = ui.handle(s, r);
        if (look.clicked(ui, h, r)) {
            app.setMode(m);
            ui.refresh();
        }
        const on = app.mode == m;
        if (on) look.box(ui, r, .{ .radius = 6, .fill = pal.elev.mix(pal.ink, 0.06) });
        _ = put(ui, st, s, x + w / 2, mid, .middle, null, if (on or h.hovered) pal.ink else pal.sub);
        x += w + 2;
    }
    var taken = edge + all + 10;

    // The columns, then the search, from the right.
    const cr: Rect = .{ .x = W - edge - 31, .y = mid - 15.5, .w = 31, .h = 31 };
    const c = look.press(ui, pal, "Columns", cr, 6);
    if (c.hit) {
        app.menu = if (app.menu != null and app.menu.? == .columns) null else .columns;
        app.menu_scroll = 0;
        ui.refresh();
    }
    look.symbol(ui, .sliders, cr.x + 6.5, mid, 18, if (c.over) pal.ink else pal.sub);
    var right = cr.x - 10;
    right = search(ui, app, pal, W, "Search or filter", @max(taken, right - std.math.clamp(W * 0.26, 165, 260)), right, mid) - 10;
    if (ui.info.size[1] >= @import("activity.zig").graph_from) taken = graphButton(ui, app, pal, taken, right - if (app.sort_by != null) @as(f32, 112) else 0, mid);

    if (app.sort_by) |by| {
        const say = "Reset sort";
        const w = @ceil(look.wide(ui, style(.text, 13), say)) + 15 + 5 + 16;
        if (right - w > taken) {
            const r: Rect = .{ .x = right - w, .y = mid - 15, .w = w, .h = 30 };
            const h = look.press(ui, pal, say, r, 6);
            if (h.hit) {
                app.resetSort();
                ui.refresh();
            }
            look.symbol(ui, .reset, r.x + 8, mid, 15, pal.hot);
            _ = put(ui, style(.text, 13), say, r.x + 28, mid, .left, null, if (h.over) pal.ink else pal.txt);
            right = r.x - 10;
        }
        // Sorted by something that doesn't show.
        if (!shown(app, W).contains(by)) {
            const t = by.title();
            const tw = look.wide(ui, style(.text, 13), t) + 19;
            if (right - tw > taken) {
                look.element(ui, "sorted by");
                _ = put(ui, style(.text, 13), t, right - tw, mid, .left, null, pal.sub);
                look.symbol(ui, if (app.rising) .up else .arrow, right - 14, mid, 14, pal.sub);
            }
        }
    }
}

/// Hides the graph or shows it, from `left` on; in words where they fit before `right`. Gives back
/// where the next one may start.
fn graphButton(ui: *Ui, app: *App, pal: *const Pal, left: f32, right: f32, mid: f32) f32 {
    const st = style(.medium, 13);
    const shows = app.settings.graph;
    const say = if (shows) "Hide graph" else "Show graph";
    const full = 7 + 16 + 6 + @ceil(@max(look.wide(ui, st, "Hide graph"), look.wide(ui, st, "Show graph"))) + 9;
    const w: f32 = if (left + full <= right) full else 31;
    const r: Rect = .{ .x = left, .y = mid - 15.5, .w = w, .h = 31 };
    const p = look.press(ui, pal, "graph", r, 6);
    if (p.hit) {
        app.turnGraph();
        ui.refresh();
    }
    const ink = if (p.over) pal.ink else pal.sub;
    look.symbol(ui, if (shows) .above else .below, r.x + 7, mid, 16, ink);
    if (w > 31) _ = put(ui, st, say, r.x + 29, mid, .left, null, ink);
    return r.right() + 8;
}

/// The search field of the page, `hint` in it while it is empty. Gives back its left edge.
pub fn search(ui: *Ui, app: *App, pal: *const Pal, W: f32, hint: []const u8, left: f32, right: f32, mid: f32) f32 {
    const r: Rect = .{ .x = left, .y = mid - 16, .w = right - left, .h = 32 };
    const st = style(.text, 13);
    const f = app.field();
    const from = r.x + 9 + 16 + 7;
    const key = W > 650 and !app.typing and f.text().len == 0;
    const clear = f.text().len > 0;
    const room = r.right() - from - if (key) @as(f32, 30) else if (clear) @as(f32, 28) else 10;
    // Long words move along so the caret shows.
    const caret_x = look.wide(ui, st, f.text()[0..f.caret]);
    const slid = @max(0, caret_x - room + 2);
    const h = ui.handle("search", r);
    while (ui.dragged(h)) |d| switch (d.phase) {
        .grab, .move => {
            app.typing = true;
            app.menu = null;
            place(ui, st, f, d.x - from + slid, d.phase == .move);
        },
        else => {},
    };
    look.element(ui, "search");
    look.box(ui, r, .{ .radius = 7, .border = .{ .width = 1, .color = if (app.typing) pal.cool else if (h.hovered) pal.dim else pal.track } });
    look.symbol(ui, .search, r.x + 9, mid, 16, pal.sub);
    if (f.text().len == 0) {
        _ = put(ui, st, hint, from, mid, .left, room, pal.dim);
    } else {
        ui.list.pushClip(.{ .x = from - 1, .y = r.y, .w = room + 2, .h = r.h }) catch |e| ui.fail(e);
        const sel = f.range();
        if (app.typing and sel[0] != sel[1]) {
            const a = look.wide(ui, st, f.text()[0..sel[0]]);
            const b = look.wide(ui, st, f.text()[0..sel[1]]);
            look.box(ui, .{ .x = from + a - slid, .y = mid - 9, .w = b - a, .h = 18 }, .{ .radius = 2, .fill = pal.cool.withAlpha(0.3) });
        }
        _ = put(ui, st, app.hold(f.text()), from - slid, mid, .left, null, pal.ink);
        ui.list.popClip() catch |e| ui.fail(e);
    }
    if (app.typing) look.box(ui, .{ .x = look.onPixel(ui.info.scale, from + caret_x - slid), .y = mid - 8, .w = @max(1, look.thin(ui)), .h = 16 }, .{ .fill = pal.cool });
    if (key) {
        look.box(ui, .{ .x = r.right() - 9 - 15, .y = mid - 9, .w = 15, .h = 18 }, .{ .radius = 4, .border = .{ .width = 1, .color = pal.track } });
        _ = put(ui, style(.text, 12.5), "/", r.right() - 9 - 7.5, mid, .middle, null, pal.dim);
    } else if (clear) {
        const x: Rect = .{ .x = r.right() - 27, .y = mid - 11, .w = 22, .h = 22 };
        const p = look.press(ui, pal, "Clear search", x, 5);
        if (p.hit) {
            app.clearQuery();
            ui.refresh();
        }
        look.symbol(ui, .close, x.x + 4, mid, 14, if (p.over) pal.ink else pal.sub);
    }
    return r.x;
}

/// Puts the caret where `x` means: between two letters, never inside one.
fn place(ui: *Ui, st: zui.text.Style, f: *zui.Field, x: f32, select: bool) void {
    const w = f.text();
    var before: f32 = 0;
    f.place(0, select);
    while (f.caret < w.len) {
        const left = f.caret;
        f.move(.on, .letter, select);
        const here = look.wide(ui, st, w[0..f.caret]);
        if (x < (before + here) / 2) return f.place(left, select);
        before = here;
    }
}

/// The metrics over the list have the plain names.
fn headName(c: Column) []const u8 {
    return switch (c) {
        inline else => |x| "column " ++ @tagName(x),
    };
}

fn titleOf(app: *const App, c: Column) []const u8 {
    if (c != .name) return c.title();
    return switch (app.mode) {
        .apps => "Application",
        .processes => "Process",
        .tree => "Process tree",
    };
}

fn header(ui: *Ui, app: *App, pal: *const Pal, places: []const Place, r: Rect, edge: f32) void {
    look.element(ui, "columns");
    look.hair(ui, 0, r.bottom(), r.w, pal.hair);
    ui.list.pushClip(.{ .x = r.x, .y = r.y, .w = r.w, .h = r.h + 1 }) catch |e| ui.fail(e);
    defer ui.list.popClip() catch |e| ui.fail(e);
    const st = style(.medium, 13);
    const mid = r.y + r.h / 2;
    var x = -app.across;
    for (places, 0..) |p, i| {
        const t = titleOf(app, p.c);
        const on = app.sort_by == p.c;
        const tw = look.wide(ui, st, t) + @as(f32, if (on) 18 else 0);
        const right = x + p.w - if (i + 1 == places.len) edge else 9;
        const at = if (p.c == .name) edge + x else right - tw;
        const hr: Rect = .{ .x = at - 8, .y = mid - 14, .w = tw + 16, .h = 28 };
        const h = look.press(ui, pal, headName(p.c), hr, 6);
        if (h.hit) {
            app.sortBy(p.c);
            ui.refresh();
        }
        _ = put(ui, st, t, at, mid, .left, null, if (on or h.over) pal.ink else pal.sub);
        if (on) {
            look.heavySymbol(ui, if (app.rising) .up else .arrow, at + tw - 14, mid, 14, pal.hot);
            look.box(ui, .{ .x = at, .y = r.bottom() - 1, .w = tw, .h = 2 }, .{ .radius = 1, .fill = pal.hot });
        }
        x += p.w;
    }
}

const Act = union(enum) { pick, fold, open };

/// How far to the right a name in the tree starts, in a column with `wide` for them: 18 for each
/// level, and less and less far down, so that every name has some room left.
fn inward(depth: u16, wide: f32) f32 {
    const x = @as(f32, @floatFromInt(depth)) * 18;
    const most = @max(0, wide - 95);
    const even = most * 0.6;
    if (x <= even) return x;
    const rest = most - even;
    if (rest <= 0) return 0;
    return @round(even + rest * (x - even) / (x - even + rest));
}

test "the tree: every level is further to the right, and leaves room for a name" {
    for ([_]f32{ 0, 95, 175, 260, 420, 900 }) |wide| {
        var before: f32 = 0;
        for (0..3000) |d| {
            const x = inward(@intCast(d), wide);
            try std.testing.expect(x >= before and x - before <= 18 and x <= @max(0, wide - 95));
            before = x;
        }
    }
    // Few levels are as they always were.
    for (0..9) |d| try std.testing.expectEqual(@as(f32, @floatFromInt(d)) * 18, inward(@intCast(d), 420));
}

/// One of the rows above, held at the top: `y` from there down.
const Stuck = struct { row: usize, y: f32 };

/// Whom the rows at the top are under, though the list is scrolled past them: an open app, or in the
/// tree up to `out.len` of a process's own line, the outermost first. The last row of what is under
/// one pushes it out.
fn stuckOnes(all: []const app_mod.Row, scroll: f32, each: f32, out: []Stuck) []Stuck {
    for (out, 0..) |*o, n| {
        const level = @as(f32, @floatFromInt(n)) * each;
        // The one that would stand there.
        const here: usize = @intFromFloat((scroll + level) / each);
        if (here >= all.len) return out[0..n];
        var i = here;
        while (all[i].depth > n and i > 0) i -= 1;
        // It is in its own place, or has nothing under it.
        if (all[i].depth != n or !all[i].open or all[i].under == 0) return out[0..n];
        if (@as(f32, @floatFromInt(i)) * each - scroll >= level) return out[0..n];
        var end = @max(here, i + 1);
        while (end < all.len and all[end].depth > n) end += 1;
        o.* = .{ .row = i, .y = @min(level, @as(f32, @floatFromInt(end)) * each - scroll - each) };
    }
    return out;
}

test "an open app stays at the top while what is in it goes by, and is pushed out by the next" {
    const it: Item = .{ .id = 1, .name = "" };
    const R = app_mod.Row;
    const i = @constCast(&it);
    // An app with three, one with one process, and one that is folded.
    const all = [_]R{ .{ .item = i, .under = 3, .open = true }, .{ .item = i, .depth = 1 }, .{ .item = i, .depth = 1 }, .{ .item = i, .depth = 1 }, .{ .item = i }, .{ .item = i, .under = 2 } };
    var b: [3]Stuck = undefined;
    const eq = std.testing.expectEqualSlices;
    try eq(Stuck, &.{}, stuckOnes(&all, 0, 10, &b));
    try eq(Stuck, &.{.{ .row = 0, .y = 0 }}, stuckOnes(&all, 1, 10, &b));
    try eq(Stuck, &.{.{ .row = 0, .y = 0 }}, stuckOnes(&all, 30, 10, &b));
    try eq(Stuck, &.{.{ .row = 0, .y = -4 }}, stuckOnes(&all, 34, 10, &b));
    try eq(Stuck, &.{}, stuckOnes(&all, 40, 10, &b));
    try eq(Stuck, &.{}, stuckOnes(&all, 55, 10, &b));
    try eq(Stuck, &.{}, stuckOnes(&.{}, 0, 10, &b));
    // The tree: as deep as there is room for.
    const tree = [_]R{ .{ .item = i, .under = 1, .open = true }, .{ .item = i, .depth = 1, .under = 1, .open = true }, .{ .item = i, .depth = 2, .under = 9, .open = true }, .{ .item = i, .depth = 3 }, .{ .item = i, .depth = 3 }, .{ .item = i, .depth = 3 }, .{ .item = i, .depth = 3 }, .{ .item = i } };
    try eq(Stuck, &.{ .{ .row = 0, .y = 0 }, .{ .row = 1, .y = 10 }, .{ .row = 2, .y = 20 } }, stuckOnes(&tree, 15, 10, &b));
    try eq(Stuck, &.{ .{ .row = 0, .y = 0 }, .{ .row = 1, .y = 10 } }, stuckOnes(&tree, 15, 10, b[0..2]));
    // Whatever the list and wherever it is: never two for one place, and always one that is above it.
    var random: std.Random.DefaultPrng = .init(7);
    const r = random.random();
    var many: [60]R = undefined;
    for (0..300) |_| {
        var depth: u16 = 0;
        for (&many, 0..) |*m, k| {
            m.* = .{ .item = i, .depth = depth };
            if (k > 0 and depth > many[k - 1].depth) {
                many[k - 1].under = 1;
                many[k - 1].open = true;
            }
            depth = r.uintAtMost(u16, depth + 1);
        }
        const scroll = r.float(f32) * 590;
        for (stuckOnes(&many, scroll, 10, &b), 0..) |x, n| {
            try std.testing.expectEqual(n, many[x.row].depth);
            try std.testing.expect(many[x.row].open and @as(f32, @floatFromInt(x.row)) * 10 - scroll < x.y + 0.01 and x.y > -10 and x.y <= @as(f32, @floatFromInt(n)) * 10);
            if (n > 0) try std.testing.expect(x.row > b[n - 1].row);
        }
    }
}

/// What every row of a frame is drawn with, and what was done to one of them.
const Rows = struct {
    ui: *Ui,
    app: *App,
    pal: *const Pal,
    places: []const Place,
    area: Rect,
    edge: f32,
    each: f32,
    eyes: columns.Look,
    metric: Column,
    peak: f32,
    who: ?*Item,
    now: i64,
    act: ?struct { row: app_mod.Row, what: Act, stuck: ?Stuck } = null,

    /// Row `row` with its top at `y`; `stuck` when it is held there, over others.
    fn one(t: *Rows, row: app_mod.Row, y: f32, stuck: ?Stuck) void {
        const ui = t.ui;
        const app = t.app;
        const pal = t.pal;
        const it = row.item;
        const r: Rect = .{ .x = 0, .y = y, .w = t.area.w, .h = t.each };
        const mid = r.y + t.each / 2;
        const names_end = t.places[0].w - app.across;
        const names_wide = t.places[0].w - t.edge - @max(t.edge, 9);
        const h = look.handleN(ui, "row", it.id, r);
        while (ui.dragged(h)) |d| switch (d.phase) {
            .grab => app.typing = false,
            .release => if (r.contains(d.x, d.y)) {
                const now = ui.time();
                const double = app.click_id == it.id and now -| app.click_at < 380 * std.time.ns_per_ms;
                app.click_id = it.id;
                app.click_at = now;
                t.act = .{ .row = row, .what = if (double) .open else .pick, .stuck = stuck };
            },
            else => {},
        };
        const deep = if (app.mode == .tree) inward(row.depth, names_wide) else @as(f32, @floatFromInt(row.depth)) * 29;
        const fx = t.edge - app.across + deep - 6;
        const fr: Rect = .{ .x = fx, .y = mid - 12.5, .w = 21, .h = 25 };
        // Far down the tree it would stand in the next column.
        const fh: ?zui.ui.drag.Handle = if (row.under > 0 and fr.right() <= names_end) look.handleN(ui, "fold", it.id, fr) else null;
        if (fh) |f| if (look.clicked(ui, f, fr)) {
            t.act = .{ .row = row, .what = .fold, .stuck = stuck };
        };
        look.elementN(ui, "row", it.id);
        if (stuck != null) look.box(ui, r, .{ .fill = pal.bg });
        const picked = app.picked == it.id;
        // A little air between the picked row and the one pointed at.
        const plate: Rect = .{ .x = 0, .y = r.y + 1, .w = r.w, .h = r.h - 2 };
        if (picked) {
            look.box(ui, plate, .{ .fill = pal.sel });
            look.box(ui, .{ .x = 0, .y = plate.y, .w = 2, .h = plate.h }, .{ .fill = pal.hot });
        } else if ((h.hovered or h.held or (fh != null and fh.?.hovered)) and app.menu == null) look.box(ui, plate, .{ .fill = pal.fade });

        var x = -app.across;
        for (t.places, 0..) |p, k| {
            defer x += p.w;
            if (x > r.w or x + p.w < 0) continue;
            const right = x + p.w - if (k + 1 == t.places.len) t.edge else 9;
            if (p.c == .name) {
                name(ui, app, pal, row, t.edge + x + deep, mid, right, if (fh) |f| f.hovered else false);
                continue;
            }
            var b: [48]u8 = undefined;
            const v = t.eyes.cell(it, p.c, t.now, app.twelve, &b);
            const meta = p.c.metric() == null and app.sort_by != p.c;
            const st = style(.text, 13);
            const room = p.w - 14;
            const vw = put(ui, st, app.hold(v), right, mid, .right, room, if (app.sort_by == p.c) pal.ink else if (meta) pal.sub else pal.txt);
            if (p.c == t.metric) {
                const value = t.eyes.number(it, p.c);
                if (!std.math.isNan(value)) meter(ui, pal, right - @max(@as(f32, switch (p.c) {
                    .disk, .net => 60,
                    .mem => 52,
                    else => 46,
                }), vw) - 5 - 41, mid, value / t.peak, it == t.who);
            }
        }
    }
};

fn rows(ui: *Ui, app: *App, pal: *const Pal, places: []const Place, area: Rect, edge: f32, long: f32) void {
    const each: f32 = if (app.settings.compact) 31 else 39;
    app.row_height = each;
    app.list = area;
    app.in_list = if (ui.pointer) |p| area.contains(p.x, p.y) else false;
    const all = app.rows.items;
    const tall = @as(f32, @floatFromInt(all.len)) * each;
    // The strip that moves it sideways doesn't cover the last one.
    const more: f32 = if (app.across_most > 0) 12 else 0;
    app.scroll_most = @max(0, tall + more - area.h);
    // Most of the list is for the list.
    const held_most: usize = @min(app_mod.most_stuck, @as(usize, @intFromFloat(area.h / each / 3)));
    if (app.reveal) {
        app.reveal = false;
        for (all, 0..) |r, i| if (r.item.id == app.picked) {
            const y = @as(f32, @floatFromInt(i)) * each;
            const least = y + each - area.h;
            // Under those that are held above it.
            app.scroll = std.math.clamp(app.scroll, least, @max(least, y - @as(f32, @floatFromInt(@min(r.depth, held_most))) * each));
        };
    }
    app.scroll = look.onPixel(ui.info.scale, std.math.clamp(app.scroll, 0, app.scroll_most));

    ui.list.pushClip(area) catch |e| ui.fail(e);
    defer ui.list.popClip() catch |e| ui.fail(e);
    var t: Rows = .{ .ui = ui, .app = app, .pal = pal, .places = places, .area = area, .edge = edge, .each = each, .eyes = app.eyes(), .metric = .of(app.metric), .peak = 0, .who = app.who(), .now = app.wall() };
    // A bar's length is against the most any row uses, so small numbers still show.
    t.peak = if (t.metric == .cpu or t.metric == .gpu) 25 else 0.1;
    for (all) |r| {
        const v = t.eyes.number(r.item, t.metric);
        if (!std.math.isNan(v)) t.peak = @max(t.peak, v);
    }
    const from: usize = @intFromFloat(app.scroll / each);
    const to = @min(all.len, from + @as(usize, @intFromFloat(@ceil(area.h / each))) + 1);
    if (app.right) |p| if (app.dialog == null) for (all) |row| if (row.item.id == p.id) {
        app.right = null;
        app.pick(row.item.id);
        app.menu = .{ .row = p.at };
        ui.refresh();
        break;
    };
    var held_buf: [app_mod.most_stuck]Stuck = undefined;
    const held = stuckOnes(all, app.scroll, each, held_buf[0..held_most]);
    app.stuck_count = held.len;
    app.seen_top = area.y + @as(f32, @floatFromInt(@min(from, to))) * each - app.scroll;
    for (@min(from, to)..to) |i| {
        app.seen.append(app.gpa, all[i].item.id) catch |e| ui.fail(e);
        for (held) |s| {
            if (s.row == i) break;
        } else t.one(all[i], area.y + @as(f32, @floatFromInt(i)) * each - app.scroll, null);
    }
    // The outermost last: it lies over one that is pushed out under it.
    var n = held.len;
    while (n > 0) {
        n -= 1;
        const s = held[n];
        app.stuck[n] = .{ .id = all[s.row].item.id, .y = area.y + s.y };
        if (n + 1 == held.len) {
            look.element(ui, "stuck");
            look.hair(ui, 0, area.y + s.y + each, area.w, pal.hair);
        }
        t.one(all[s.row], area.y + s.y, s);
    }
    if (all.len == 0 and app.model.now > 0) {
        look.element(ui, "nothing");
        const say = if (app.mode != .apps and app.recorded()) "Only whole apps were recorded then, not their processes" else if (app.query.text().len > 0) "No matches" else if (app.pin != null and app.model.origin(app.pin.?) == .none) "Nothing was recorded then" else "Nothing here";
        _ = put(ui, style(.text, 13), say, area.w / 2, area.y + 50, .middle, null, pal.sub);
    }
    bars(ui, app, pal, area, tall, long);
    if (t.act) |a| {
        switch (a.what) {
            .fold => {
                app.fold(a.row, null);
                // It stays where it is, under the pointer, and what comes after it moves up.
                if (a.stuck) |s| app.scroll = @max(0, @as(f32, @floatFromInt(s.row)) * each - s.y);
            },
            .pick => app.pick(if (app.picked == a.row.item.id) null else a.row.item.id),
            .open => {
                app.pick(a.row.item.id);
                app.inspectIt(a.row.item.id, .overview);
            },
        }
        ui.refresh();
    }
}

/// The strips that move the list.
fn bars(ui: *Ui, app: *App, pal: *const Pal, area: Rect, tall: f32, long: f32) void {
    if (app.scroll_most > 0 and area.h > 40) {
        const track: Rect = .{ .x = area.w - 9, .y = area.y + 3, .w = 5, .h = area.h - 6 };
        const size = @max(28, track.h * area.h / tall);
        const grip = ui.handle("scrollbar", .{ .x = area.w - 14, .y = track.y, .w = 14, .h = track.h });
        while (ui.dragged(grip)) |d| switch (d.phase) {
            .grab, .move => {
                app.scroll = std.math.clamp((d.y - size / 2 - track.y) / @max(1, track.h - size), 0, 1) * app.scroll_most;
                ui.refresh();
            },
            else => {},
        };
        look.element(ui, "scrollbar");
        const y = track.y + (track.h - size) * app.scroll / app.scroll_most;
        look.box(ui, .{ .x = track.x, .y = y, .w = 5, .h = size }, .{ .radius = 2.5, .exponent = draw.circle_exponent, .fill = if (grip.hovered or grip.held) pal.dim else pal.track });
    }
    if (app.across_most > 0 and area.h > 40) {
        const track: Rect = .{ .x = 4, .y = area.bottom() - 9, .w = area.w - 20, .h = 5 };
        const size = @max(40, track.w * area.w / long);
        const grip = ui.handle("scrollbar across", .{ .x = track.x, .y = track.y - 4, .w = track.w, .h = 13 });
        while (ui.dragged(grip)) |d| switch (d.phase) {
            .grab, .move => {
                app.across = std.math.clamp((d.x - size / 2 - track.x) / @max(1, track.w - size), 0, 1) * app.across_most;
                ui.refresh();
            },
            else => {},
        };
        look.element(ui, "scrollbar across");
        const x = track.x + (track.w - size) * app.across / app.across_most;
        look.box(ui, .{ .x = x, .y = track.y, .w = size, .h = 5 }, .{ .radius = 2.5, .exponent = draw.circle_exponent, .fill = if (grip.hovered or grip.held) pal.dim else pal.track });
    }
}

fn name(ui: *Ui, app: *App, pal: *const Pal, row: app_mod.Row, x0: f32, mid: f32, right: f32, lit: bool) void {
    const it = row.item;
    if (row.under > 0 and x0 + 11.5 <= right) look.symbol(ui, if (row.open) .down else .right, x0 - 2.5, mid, 14, if (lit) pal.ink else pal.sub);
    var x = x0 + if (app.mode == .processes) @as(f32, 0) else 20;
    const child = row.depth > 0;
    if (!child) {
        icon(ui, app, pal, it, x, mid, 21);
        x += 30;
    }
    var b: [16]u8 = undefined;
    const count = if (row.under > 0) std.fmt.bufPrint(&b, "{d}", .{row.under}) catch "" else "";
    const small = style(.text, 12.5);
    const paused = it.state == .stopped and app.pin == null;
    const after = (if (count.len > 0) look.wide(ui, small, count) + 9 else 0) + @as(f32, if (paused) 20 else 0);
    x += put(ui, style(if (child) .text else .medium, 13), it.name, x, mid, .left, right - x - after, if (child) pal.txt else pal.ink) + 9;
    // The name leaves room for these, but where it is far down the tree there is none.
    const there = x + after <= right + 10;
    if (count.len > 0 and there) x += put(ui, small, app.hold(count), x, mid, .left, null, pal.dim) + 9;
    if (paused and there) look.symbol(ui, .pause, x, mid, 12, pal.sub);
    // What it does, where there is room to say.
    if ((it.app != null or it.kind.bare()) and it.words.len > 0 and x + look.wide(ui, style(.text, 13), it.words) < right) _ = put(ui, style(.text, 13), it.words, x + if (paused) @as(f32, 20) else 0, mid, .left, null, pal.dim);
}

/// A bar of dots, 41 wide.
fn meter(ui: *Ui, pal: *const Pal, x: f32, mid: f32, part: f32, hot: bool) void {
    const s = ui.info.scale;
    const left = look.onPixel(s, x);
    const top = look.onPixel(s, mid - 5);
    const full = 41 * std.math.clamp(part, 0, 1);
    // Three rows of ten dots, and one more: drawn as a dotted line each, in two colours.
    for (0..3) |row| for (0..10) |i| {
        const dx = @as(f32, @floatFromInt(i)) * 4;
        const on = dx + 1.5 <= full;
        look.box(ui, .{ .x = left + dx, .y = top + @as(f32, @floatFromInt(row)) * 4, .w = 2, .h = 2 }, .{ .radius = 1, .exponent = draw.circle_exponent, .fill = if (!on) pal.track else if (hot) pal.hot else pal.dim });
    };
}

/// The picture of its app, `size` wide.
pub fn icon(ui: *Ui, app: *App, pal: *const Pal, it: *const Item, x: f32, mid: f32, size: f32) void {
    const r: Rect = .{ .x = x, .y = mid - size / 2, .w = size, .h = size };
    const of = it.app orelse it;
    if (app.icons) |icons| {
        const px: u32 = @intCast(@max(1, r.snap(ui.info.scale).width()));
        const names: []const []const u8 = if (of.kind == .desktop) &.{ "user-desktop", "desktop", "preferences-desktop" } else if (of.kind != .app) &.{ "applications-system", "preferences-system", "system-run" } else &.{of.icon};
        const img = for (names) |n| {
            if (icons.get(n, px)) |i| break i;
        } else null;
        if (icons.more) ui.request(.{ .at = ui.time() + 5 * std.time.ns_per_ms });
        if (img) |i| {
            ui.list.image(.{ .rect = r, .image = i }) catch |e| ui.fail(e);
            return;
        }
    }
    look.box(ui, r, .{ .radius = size / 3, .fill = pal.track });
    var letter: [4]u8 = undefined;
    const n = std.unicode.utf8ByteSequenceLength(if (of.name.len > 0) of.name[0] else '?') catch 1;
    const first = if (of.name.len >= n) of.name[0..n] else "?";
    @memcpy(letter[0..first.len], first);
    if (first.len == 1) letter[0] = std.ascii.toUpper(letter[0]);
    _ = put(ui, style(.strong, @round(size * 0.52)), app.hold(letter[0..first.len]), x + size / 2, mid, .middle, null, pal.txt);
}

/// The way to what only shows with a password. Gives back its left edge.
fn lock(ui: *Ui, app: *App, pal: *const Pal, right: f32, mid: f32) f32 {
    const st = style(.text, 13);
    const say = switch (app.rights) {
        .on, .missing => return right,
        .asking => {
            look.element(ui, "lock");
            return right - put(ui, st, "Waiting for your password …", right, mid, .right, null, pal.sub);
        },
        .off, .refused => "Some numbers are locked",
    };
    const w = @ceil(look.wide(ui, st, say)) + 15 + 6 + 16;
    const r: Rect = .{ .x = right - w + 8, .y = mid - 15, .w = w, .h = 30 };
    const h = look.press(ui, pal, "lock", r, 6);
    if (h.hit) {
        app.show(.unlock);
        ui.refresh();
    }
    look.symbol(ui, .lock, r.x + 8, mid, 15, if (h.over) pal.ink else pal.sub);
    _ = put(ui, st, say, r.x + 29, mid, .left, null, if (h.over) pal.ink else pal.sub);
    return r.x;
}

fn foot(ui: *Ui, app: *App, pal: *const Pal, W: f32, H: f32, edge: f32) void {
    const m = &app.model;
    const y = H - foot_height;
    const mid = y + foot_height / 2 + 0.5;
    look.element(ui, "foot");
    look.hair(ui, 0, y, W, pal.hair);
    const st = style(.text, 13);
    const i = app.item() orelse {
        const room = lock(ui, app, pal, W - edge, mid) - 16 - edge;
        look.element(ui, "foot words");
        var b: [3][32]u8 = undefined;
        if (app.query.text().len > 0) {
            _ = put(ui, st, app.hold(words.many(app.rows.items.len, "match", &b[0])), edge, mid, .left, room, pal.sub);
            return;
        }
        var apps: usize = 0;
        var procs: usize = 0;
        var threads: f32 = 0;
        const l = app.eyes();
        for (m.apps.items) |a| apps += @intFromBool(app.there(a) and a.kind == .app);
        for (m.procs.items) |p| if (app.there(p)) {
            procs += 1;
            threads += l.part(p, .threads);
        };
        if (procs > 0) _ = put(ui, st, app.fmt("{s}  ·  {s}  ·  {s}", .{ words.many(apps, "app", &b[0]), words.many(procs, "process", &b[1]), words.many(@intFromFloat(threads), "thread", &b[2]) }), edge, mid, .left, room, pal.sub) else if (app.recorded()) _ = put(ui, st, app.hold(words.many(apps, "app", &b[0])), edge, mid, .left, room, pal.sub);
        return;
    };
    const c: Rect = .{ .x = W - edge - 31 + 6, .y = mid - 15.5, .w = 31, .h = 31 };
    const close = look.press(ui, pal, "Clear selection", c, 6);
    look.symbol(ui, .close, c.x + 7.5, mid, 16, if (close.over) pal.ink else pal.sub);
    if (i.kind.bare()) {
        look.element(ui, "picked");
        const nw = put(ui, style(.strong, 13), i.name, edge, mid, .left, null, pal.ink);
        _ = put(ui, st, app.fmt("  ·  {s}", .{i.words}), edge + nw, mid, .left, c.x - 16 - edge - nw, pal.sub);
        if (close.hit) {
            app.pick(null);
            ui.refresh();
        }
        return;
    }
    var x = c.x - 7;
    var hit = false;
    if (app.closable(i)) {
        x = look.button(ui, pal, "foot end", "End task", x, mid, 29, pal.bad, &hit) - 8;
        if (hit) app.askTo(false);
    }
    var all = false;
    x = look.button(ui, pal, "foot inspect", "Inspect", x, mid, 29, pal.txt, &all) - 16;
    if (all) app.inspectIt(i.id, .overview);
    hit = hit or all;
    if (close.hit) app.pick(null);
    if (hit or close.hit) ui.refresh();
    look.element(ui, "picked");
    const nw = put(ui, style(.strong, 13), i.name, edge, mid, .left, (x - edge) * 0.6, pal.ink);
    const more = if (app.recorded()) "  ·  Only processor and memory were recorded" else if (i.app == null and i.parts > 1) app.fmt("  ·  {d} processes  ·  {s}", .{ i.parts, i.state.words() }) else app.fmt("  ·  PID {d}  ·  {s}", .{ i.pid, i.state.words() });
    _ = put(ui, st, more, edge + nw, mid, .left, x - edge - nw, pal.sub);
}
