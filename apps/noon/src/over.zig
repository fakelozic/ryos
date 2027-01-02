//! What lies over a page: the cities to add, and the options.

const std = @import("std");
const zui = @import("zui");
const look = @import("look.zig");
const words = @import("words.zig");
const civil = @import("shared").civil;
const view_mod = @import("view.zig");
const app_mod = @import("app.zig");
const Zone = @import("shared").zone.Zone;

const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const App = app_mod.App;
const Pal = look.Pal;
const put = look.put;
const style = look.style;

pub fn view(ui: *Ui, app: *App, pal: *const Pal, W: f32) void {
    // A press beside it closes it, and does nothing else.
    const away = ui.handle("away", .{ .x = 0, .y = 0, .w = W, .h = @floatFromInt(ui.info.size[1]) });
    while (ui.dragged(away)) |d| if (d.phase == .grab) {
        app.menu = null;
        ui.refresh();
        return;
    };
    switch (app.menu.?) {
        .options => options(ui, app, pal, W),
        .city => city(ui, app, pal, W),
    }
}

/// What a menu lies on.
fn sheet(ui: *Ui, pal: *const Pal, name: []const u8, r: Rect) void {
    const h = ui.handle(name, r);
    while (ui.dragged(h)) |_| {}
    look.element(ui, name);
    look.sheet(ui, pal, r, 10);
}

const Choice = struct {
    head: []const u8 = "",
    words: []const u8 = "",
    on: bool = false,
    set: enum { none, look_pc, dark, light, blue, orange, pink, time_pc, twelve, twenty_four } = .none,
};

fn options(ui: *Ui, app: *App, pal: *const Pal, W: f32) void {
    const s = app.state();
    const all = [_]Choice{
        .{ .head = "Look" },
        .{ .words = "Same as the PC", .on = s.dark == null, .set = .look_pc },
        .{ .words = "Dark", .on = s.dark == true, .set = .dark },
        .{ .words = "Light", .on = s.dark == false, .set = .light },
        .{ .head = "Colours" },
        .{ .words = "Blue", .on = s.warm == .blue, .set = .blue },
        .{ .words = "Blue and orange", .on = s.warm == .orange, .set = .orange },
        .{ .words = "Blue and pink", .on = s.warm == .pink, .set = .pink },
        .{ .head = "Times" },
        .{ .words = "Same as the PC", .on = s.twelve == null, .set = .time_pc },
        .{ .words = "3:05 PM", .on = s.twelve == true, .set = .twelve },
        .{ .words = "15:05", .on = s.twelve == false, .set = .twenty_four },
    };
    // In RyOS its Settings say how all looks. What is left keeps its number.
    const first: usize = if (app.ours) 8 else 0;
    const list = all[first..];
    const row = 30;
    const step = 32;
    const mark = 16;
    const head = 27;
    var tall: f32 = 11;
    for (list) |c| tall += if (c.head.len > 0) head else step;
    const r: Rect = .{ .x = @min(app.menu_at[0], W - 8) - 200, .y = app.menu_at[1], .w = 200, .h = tall };
    sheet(ui, pal, "options sheet", r);
    var y = r.y + 6;
    for (list, first..) |c, i| {
        if (c.head.len > 0) {
            look.elementN(ui, "option", i);
            _ = put(ui, style(.medium, 11.5), c.head, r.x + 14, y + head / 2 + 2, .left, null, pal.dim);
            y += head;
            continue;
        }
        const line: Rect = .{ .x = r.x + 5, .y = y, .w = r.w - 10, .h = row };
        const h = look.handleN(ui, "option", i, line);
        if (look.clicked(ui, h, line)) {
            const to = app.begin();
            switch (c.set) {
                .none => {},
                .look_pc => to.dark = null,
                .dark => to.dark = true,
                .light => to.dark = false,
                .blue => to.warm = .blue,
                .orange => to.warm = .orange,
                .pink => to.warm = .pink,
                .time_pc => to.twelve = null,
                .twelve => to.twelve = true,
                .twenty_four => to.twelve = false,
            }
            app.end(false);
            ui.refresh();
        }
        look.elementN(ui, "option", i);
        const lit = h.hovered or h.held;
        if (c.on) look.box(ui, line, .{ .radius = 6, .fill = pal.sel });
        if (lit) look.box(ui, line, .{ .radius = 6, .fill = if (h.held) pal.track.withAlpha(0.55) else pal.fade });
        // The line in front says which one it is. The words stay where they are.
        if (c.on) look.box(ui, .{ .x = line.x, .y = y + (row - mark) / 2, .w = 2, .h = mark }, .{ .radius = 1, .fill = pal.hot });
        _ = put(ui, style(.text, 13), c.words, line.x + 9, y + row / 2, .left, null, if (lit or c.on) pal.ink else pal.txt);
        y += step;
    }
}

fn city(ui: *Ui, app: *App, pal: *const Pal, W: f32) void {
    const row = 44;
    const step = 47;
    const n: f32 = @floatFromInt(app.found_n);
    const w = @min(300, W - 24);
    const r: Rect = .{ .x = app.menu_at[0] - w, .y = app.menu_at[1], .w = w, .h = 48 + if (app.found_n > 0) n * step + 3 else 42 };
    sheet(ui, pal, "city sheet", r);
    const top: Rect = .{ .x = r.x + 6, .y = r.y + 6, .w = r.w - 12, .h = 34 };
    const h = ui.handle("city field", top);
    while (ui.dragged(h)) |d| if (d.phase == .grab) {
        view_mod.place(ui, &app.query, top.x + 31, d.x);
        ui.refresh();
    };
    look.element(ui, "city field");
    look.box(ui, top, .{ .radius = 6, .fill = pal.flat, .border = .{ .width = 1, .color = pal.track } });
    look.symbol(ui, .search, top.x + 9, top.y + 17, 14, pal.sub);
    view_mod.field(ui, pal, &app.query, top, 31, "City or country", true);
    if (app.found_n == 0) {
        look.element(ui, "no city");
        _ = put(ui, style(.text, 12.5), "No city found. Try a bigger one near it.", r.x + 15, r.y + 48 + 16, .left, r.w - 30, pal.sub);
        return;
    }
    const now = app.now() + @as(i64, app.shift) * 60;
    for (app.found[0..app.found_n], 0..) |*c, i| {
        const line: Rect = .{ .x = r.x + 6, .y = r.y + 46 + step * @as(f32, @floatFromInt(i)), .w = r.w - 12, .h = row };
        const o = look.handleN(ui, "found", i, line);
        const hit = look.clicked(ui, o, line);
        look.elementN(ui, "found", c.id);
        const lit = o.hovered or o.held;
        if (lit or app.pick == i) look.box(ui, line, .{ .radius = 6, .fill = if (o.held) pal.track.withAlpha(0.55) else if (app.pick == i) pal.sel else pal.fade });
        const mid = line.y + row / 2;
        var end = line.right() - 10;
        // Small enough to be read for each one shown.
        if (Zone.named(app.gpa, c.zone)) |z| {
            var zone = z;
            defer zone.deinit(app.gpa);
            const m = civil.secondOf(zone.local(now)) / 60;
            var b: [16]u8 = undefined;
            end -= put(ui, style(.medium, 12.5), words.clock(m / 60, m % 60, app.twelve(), &b), end, mid, .right, null, pal.sub) + 10;
        } else |_| {}
        _ = put(ui, style(.medium, 13), c.name, line.x + 10, mid - 8.5, .left, end - line.x - 10, pal.ink);
        _ = put(ui, style(.text, 11.5), c.country, line.x + 10, mid + 9, .left, end - line.x - 10, pal.sub);
        if (hit) {
            app.addCity(i);
            ui.refresh();
            return;
        }
    }
}
