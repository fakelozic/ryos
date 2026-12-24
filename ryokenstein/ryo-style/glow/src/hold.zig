//! Taking an app in the hand: into the favourites, onto the panel, or to another place there. What shows
//! while it is held is what stays when it is let go; the place it would take is a dent in the surface.

const std = @import("std");
const zui = @import("zui");
const look = @import("look.zig");
const kit = @import("kit.zig");
const app_mod = @import("app.zig");
const App = app_mod.App;
const Rect = zui.draw.Rect;

/// So far it has to move first.
pub const enough = 6;
/// The held icon's surface is so large, for its shadow.
pub const room = 88;
/// Where the handle of what is in the hand is: the mouse is held, so any place does.
pub const nowhere: Rect = .{ .x = -100, .y = -100, .w = 1, .h = 1 };

/// The mouse is at `at` on the screen, with an app in the hand.
pub fn move(app: *App, at: [2]f32) void {
    const h = &(app.held orelse return);
    h.x = at[0];
    h.y = at[1];
    const over, const k = under(app, at);
    app.carry(over, k);
}

fn under(app: *const App, at: [2]f32) struct { app_mod.Held.Over, usize } {
    const h = &app.held.?;
    const c = app.choices();
    const id = h.id.slice();
    const bar: Rect = .{ .x = 0, .y = if (app.low()) app.screen[1] - look.high else 0, .w = app.screen[0], .h = look.high };
    if (if (app.docked()) app.dock.under(app, at) else bar.contains(at[0], at[1])) {
        // With one more they begin half a place further left.
        const b = &app.bar;
        const have = for (b.cells.items) |*q| {
            if (!q.going and std.mem.eql(u8, q.id, id)) break true;
        } else false;
        const first = b.first - if (have) 0 else b.cell / 2;
        const most = without(c.pins, id);
        const place = @floor((at[0] - first) / b.cell);
        return .{ .panel, @min(most, @as(usize, @intFromFloat(@max(0, place)))) };
    }
    if (app.open != .launcher) return .{ .nothing, 0 };
    const l = &app.launcher;
    if (l.shelf.contains(at[0], at[1])) {
        const cols: f32 = @floatFromInt(l.columns(app));
        const g = l.shelf_grid;
        const row = @floor(@max(0, at[1] - g.y) / l.rowHigh(app));
        const col = std.math.clamp(@floor((at[0] - g.x) / (g.w / cols)), 0, cols - 1);
        const base = c.favourites orelse c.pins[0..@min(12, c.pins.len)];
        return .{ .favourites, @min(without(base, id), @as(usize, @intFromFloat(row * cols + col))) };
    }
    return .{ if (l.area.contains(at[0], at[1])) .list else .nothing, 0 };
}

fn without(list: []const []const u8, id: []const u8) usize {
    return list.len - @intFromBool(app_mod.holds(list, id));
}

/// The icon in the hand, in the middle of its own small surface.
pub fn view(ui: *zui.Ui, app: *App) void {
    ui.column(.{});
    defer ui.end();
    _ = ui.place(room, room);
    const h = &(app.held orelse return);
    const known = app.apps.find(h.id.slice()) orelse return;
    kit.element(ui, "held");
    const px: f32 = if (h.over != .panel) 50 else if (app.docked()) app.dock.shape.icon else 36;
    kit.icon(ui, app, known.icon, known.name, room / 2, room / 2, px, 1);
}
