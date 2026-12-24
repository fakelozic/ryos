//! The menu of the right mouse button.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const look = @import("look.zig");
const app_mod = @import("app.zig");
const App = app_mod.App;
const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const put = kit.put;
const style = kit.style;

const row = 32;

/// So wide at most, when an app names its rows.
const widest = 420;

/// One row, of our own menus or of an app's.
const Row = struct {
    words: []const u8,
    off: bool = false,
    line: bool = false,
    on: bool = false,
    more: bool = false,
    back: bool = false,
    picture: ?zui.draw.canvas.Image = null,
    icon: []const u8 = "",
    id: i32 = 0,
    deed: app_mod.Deed = .open,
};

fn rowOf(app: *const App, m: *const app_mod.Menu, i: usize) ?Row {
    if (m.tray == 0) {
        if (i >= m.len) return null;
        const q = &m.items[i];
        return .{ .words = q.words, .off = q.off, .line = q.line, .deed = q.deed };
    }
    const o = if (app.tray.menu) |*o| o else return null;
    if (o.item != m.tray) return null;
    const under = o.under();
    var k = i;
    if (o.deep > 0) {
        if (i == 0) return .{ .words = o.rows.find(under).?.words, .back = true };
        k -= 1;
    }
    const q = o.rows.at(under, k) orelse return null;
    return .{ .words = q.words, .off = q.off, .line = q.line or (o.deep > 0 and k == 0), .on = q.mark == .on, .more = q.sub, .picture = app.tray.image(q.points), .icon = q.icon, .id = q.id };
}

/// Words begin further in where a row has a picture, or a way back.
fn indent(app: *const App, m: *const app_mod.Menu) f32 {
    if (m.tray == 0) return 0;
    var i: usize = 0;
    while (rowOf(app, m, i)) |q| : (i += 1) if (q.picture != null or q.icon.len > 0 or q.back) return 26;
    return 0;
}

/// 4 around, 2 between, and 9 for a line. A long one of an app is cut at the screen's height, and moves.
pub fn sizeOf(app: *const App, fonts: *const zui.text.Fonts, m: *const app_mod.Menu) [2]f32 {
    var w: f32 = 160;
    const in = indent(app, m);
    var i: usize = 0;
    while (rowOf(app, m, i)) |q| : (i += 1) {
        w = @max(w, @min(widest, @ceil(kit.measure(fonts, style(if (q.back) .medium else .text, 14), q.words)) + 24 + 8 + in + if (q.more) @as(f32, 24) else 0));
    }
    return .{ w, @min(app.screen[1] - app.high() - 16, high(app, m)) };
}
fn high(app: *const App, m: *const app_mod.Menu) f32 {
    var h: f32 = 8 - 2;
    var i: usize = 0;
    while (rowOf(app, m, i)) |q| : (i += 1) h += row + 2 + if (q.line) @as(f32, 9) else 0;
    return h;
}

/// Where it opens, on the screen: whole, and 8 from every edge.
pub fn placeOf(app: *const App, size: [2]f32) [2]f32 {
    const m = &app.menu.?;
    const bottom = app.low() or m.dock;
    const top: f32 = if (app.low()) 0 else app.high();
    const end = app.screen[1] - if (m.dock) app.dock.head() else if (app.low()) app.high() else 0;
    if (m.y) |y| return .{
        @max(8, @min(m.x + 2, app.screen[0] - size[0] - 8)),
        @max(top + 8, @min(y + 2, end - size[1] - 8)),
    };
    return .{
        @max(8, @min(@round(m.x - size[0] / 2), app.screen[0] - size[0] - 8)),
        if (bottom) end - 8 - size[1] else top + 8,
    };
}

pub fn view(ui: *Ui, app: *App, r: Rect) void {
    const m = &(app.menu orelse return);
    const p = &app.pal;
    const in = indent(app, m);
    const s = &app.tray.menu_scroll;
    const all = high(app, m);
    var y = r.y + 4 - if (m.tray != 0) s.begin(ui, app, r, all) else 0;
    var hit: ?Row = null;
    var n: usize = 0;
    while (rowOf(app, m, n)) |i| : (n += 1) {
        if (i.line) {
            kit.level(ui, r.x + 16, y + 3, r.w - 32, p.hair);
            y += 9;
        }
        const q: Rect = .{ .x = r.x + 4, .y = y, .w = r.w - 8, .h = row };
        y += row + 2;
        if (q.bottom() < r.y or q.y > r.bottom()) continue;
        const h = kit.pressN(ui, "item", n, kit.seen(app, q));
        kit.elementN(ui, "item", n);
        if (h.over and !i.off) kit.plate(ui, q, p.over);
        const mid = q.y + row / 2;
        const ink = if (i.off) p.dim.withAlpha(0.6) else p.ink;
        if (i.on) kit.chosen(ui, app, q);
        if (i.back) kit.sign(ui, app, .before, q.x + 12 + 7, mid, p.sub);
        if (i.picture) |image| kit.shown(ui, image, q.x + 12 + 8, mid, 16, 0) else if (i.icon.len > 0) drawNamed(ui, app, i.icon, q.x + 12 + 8, mid);
        if (i.more) kit.sign(ui, app, .after, q.right() - 14, mid, p.sub);
        _ = put(ui, style(if (i.back) .medium else .text, 14), i.words, q.x + 12 + in, mid, .left, if (m.tray == 0) null else q.w - 24 - in - if (i.more) @as(f32, 16) else 0, ink);
        if (h.hit and !i.off) hit = i;
    }
    if (m.tray != 0) s.end(ui, app);
    const i = hit orelse return;
    if (m.tray == 0) return app.do(i.deed);
    s.* = .{};
    const o = &app.tray.menu.?;
    if (i.back) o.deep -= 1 else if (i.more) {
        if (o.deep == o.way.len) return;
        o.way[o.deep] = i.id;
        o.deep += 1;
        app.tray.ask(.{ .under = .{ .item = o.item, .row = i.id } });
    } else {
        app.tray.press(.{ .item = o.item, .what = .{ .row = i.id } });
        app.note("menu", i.words);
        app.close();
    }
    app.stir();
}
/// A picture an app calls by its name.
fn drawNamed(ui: *Ui, app: *App, name: []const u8, x: f32, y: f32) void {
    const shape = std.mem.endsWith(u8, name, "-symbolic");
    switch (app.pictures.get("", name, app.pixels(16), if (shape) app.pal.txt.pixel() | 0xff000000 else 0)) {
        .image => |image| kit.shown(ui, image, x, y, 16, 0),
        .coming, .none => {},
    }
}
