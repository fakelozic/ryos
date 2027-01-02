//! The window: the bar at the top, the page under it, and what may lie over both. Drawn with zui.Ui
//! from an `App`, after the design in `watchtower-1.1.html`.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const look = @import("look.zig");
const overview = @import("overview.zig");
const activity = @import("activity.zig");
const hardware = @import("hardware.zig");
const services = @import("services.zig");
const startup = @import("startup.zig");
const over = @import("over.zig");

const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const App = app_mod.App;
const Pal = look.Pal;
const put = look.put;
const style = look.style;

pub const start_size: [2]u32 = .{ 900, 700 };
/// Low enough for a small laptop, and for 1080 lines at 200 %: a window can't be lower than this, so what is over would
/// lie below the screen.
pub const min_size: [2]u32 = .{ 620, 440 };

/// The same in every app.
pub const bar_height = 36;

/// The room at the sides.
pub fn edgeOf(W: f32) f32 {
    return std.math.clamp(W * 0.0385, 18, 38);
}

/// The paper is held: the window goes along once the pointer moves. Two quick presses on the top bar
/// make it as big as the screen, or as it was. Moving it at the first press would hide the second from us.
fn hold(app: *App, d: zui.ui.Drag, now: u64) void {
    const far = 4;
    switch (d.phase) {
        .grab => {
            app.typing = false;
            const at = if (d.timed) d.at else now;
            const again = if (app.bar_press) |b| at -| b.at < 400 * std.time.ns_per_ms and @abs(d.x - b.x) <= far and @abs(d.y - b.y) <= far else false;
            if (again) app.button_asked = .maximize;
            app.bar_press = if (!again and d.y < bar_height) .{ .at = at, .x = d.x, .y = d.y } else null;
            app.paper_held = !again;
        },
        .move => if (app.paper_held and (@abs(d.dx) > far or @abs(d.dy) > far)) {
            app.paper_held = false;
            app.bar_press = null;
            app.move_asked = true;
        },
        else => app.paper_held = false,
    }
}

pub fn view(ui: *Ui, app: *App) void {
    const pal: Pal = .of(!app.isDark(), app.tint());
    app.bg = pal.bg;
    app.said_len = 0;
    if (app.icons) |i| i.frame();
    app.easel.next();
    app.seen.clearRetainingCapacity();
    const W: f32 = @floatFromInt(ui.info.size[0]);
    const H: f32 = @floatFromInt(ui.info.size[1]);
    ui.column(.{});
    defer ui.end();
    _ = ui.place(W, H);

    look.element(ui, "paper");
    look.box(ui, .{ .x = 0, .y = 0, .w = W, .h = H }, .{ .fill = pal.bg });
    const paper = ui.handle("paper", .{ .x = 0, .y = 0, .w = W, .h = H });
    while (ui.dragged(paper)) |d| hold(app, d, ui.time());
    bar(ui, app, &pal, W);
    switch (app.page) {
        .overview => overview.view(ui, app, &pal, W, H),
        .activity => activity.view(ui, app, &pal, W, H),
        .hardware => hardware.view(ui, app, &pal, W, H),
        .services => services.view(ui, app, &pal, W, H),
        .startup => startup.view(ui, app, &pal, W, H),
    }
    over.view(ui, app, &pal, W, H);
}

/// Where the app's own tools in the bar end: the window's three buttons are after them.
pub fn toolsEnd(W: f32) f32 {
    return W - (zui.ui.WindowButtons{ .width = W }).room() - 8;
}

fn bar(ui: *Ui, app: *App, pal: *const Pal, W: f32) void {
    const edge = edgeOf(W) - 5;
    const mid: f32 = bar_height / 2;
    look.element(ui, "bar");
    look.hair(ui, 0, bar_height - 1, W, pal.hair);
    brand(ui, app, .{ .x = edge, .y = 7, .w = 22, .h = 22 });
    var x = edge + 22 + 14;
    for (std.enums.values(app_mod.Page)) |p| {
        const s = style(.medium, 13);
        const pad: f32 = if (W < 785) 7 else if (W < 890) 9 else 11;
        const w = @ceil(look.wide(ui, s, p.title())) + 2 * pad;
        const r: Rect = .{ .x = x, .y = mid - 14, .w = w, .h = 28 };
        const h = look.press(ui, pal, p.title(), r, 6);
        if (h.hit) {
            app.goTo(p);
            ui.refresh();
        }
        const on = app.page == p;
        _ = put(ui, s, p.title(), x + w / 2, mid, .middle, null, if (on or h.over) pal.ink else pal.sub);
        if (on) look.box(ui, .{ .x = x + pad, .y = bar_height - 2, .w = w - 2 * pad, .h = 2 }, .{ .radius = 1, .fill = pal.hot });
        x += w + 4;
    }
    const where: zui.ui.WindowButtons = .{ .width = W };
    if (ui.windowButtons(where, .{ .ink = pal.sub, .lit = pal.ink, .plate = pal.fade, .active = app.window.active, .maximized = app.window.maximized })) |which| app.button_asked = which;
    const at = toolsEnd(W) - 31;
    const more: Rect = .{ .x = at, .y = mid - 14, .w = 31, .h = 28 };
    const m = look.press(ui, pal, "Options", more, 6);
    if (m.hit) app.menu = if (app.menu != null and app.menu.? == .more) null else .more;
    look.symbol(ui, .more, at + 6, mid, 19, if (m.over) pal.ink else pal.sub);

    if (m.hit) ui.refresh();
    // In RyOS its Settings say how all looks.
    if (app.ours) return;

    const theme: Rect = .{ .x = at - 35, .y = mid - 14, .w = 31, .h = 28 };
    const t = look.press(ui, pal, "Light or dark", theme, 6);
    if (t.hit) app.turnLook();
    look.symbol(ui, if (pal.light) .moon else .sun, theme.x + 6.5, mid, 18, if (t.over) pal.ink else pal.sub);

    const colours: Rect = .{ .x = at - 70, .y = mid - 14, .w = 31, .h = 28 };
    const c = look.press(ui, pal, "Colours", colours, 6);
    if (c.hit) app.menu = if (app.menu != null and app.menu.? == .style) null else .style;
    look.swatch(ui, colours.x + 15.5, mid, 9, app.settings.warm);
    if (t.hit or c.hit) ui.refresh();
}

fn brand(ui: *Ui, app: *App, r: Rect) void {
    if (app.icons) |icons| if (icons.own(@intCast(@max(1, r.snap(ui.info.scale).width())))) |img| {
        ui.list.image(.{ .rect = r, .image = img }) catch |e| ui.fail(e);
        return;
    };
    look.box(ui, r, .{ .radius = 8, .fill = .hex(0x444ada) });
}
