//! What keys, the wheel and the right mouse button do. The left one is each view's own.

const std = @import("std");
const zui = @import("zui");
const App = @import("app.zig").App;
const Name = @import("app.zig").Name;
const Launcher = @import("launcher.zig").Launcher;
const Kind = @import("view.zig").Kind;
const tray = @import("tray.zig");
const deckOf = @import("view.zig").deckOf;

/// So far a notch of the wheel moves a list.
const notch = 90;

/// The left button goes down. True: it only closed the menu that was open, and counts for nothing else.
pub fn primary(app: *App, kind: Kind) bool {
    // Beside the field of an answer: it has no keys any more.
    if (app.notes.typing != null and deckOf(kind) != app.notes.typing) app.notes.type_(app, null);
    if (app.menu == null or kind != .bar and kind != .pop and kind != .dock) return false;
    app.menu = null;
    app.stir();
    return true;
}

/// The right button, at a place of a surface.
pub fn secondary(app: *App, kind: Kind, x: f32, y: f32) void {
    if (app.held != null or app.ask != null) return;
    switch (kind) {
        .bar => {
            if (app.bar.trayAt(app, x)) |i| {
                app.close();
                return tray.menuOf(app, i, app.bar.middleOfTray(app, i.number), null);
            }
            menuOf(app, x, false);
        },
        .dock => menuOf(app, x, true),
        .pop => {
            app.menu = null;
            app.stir();
            if (app.open == .more) if (tray.at(app, false, x, y)) |i| {
                const on = app.toScreen(x, y);
                return tray.menuOf(app, i, on[0], on[1]);
            };
            if (app.open != .launcher or app.launcher.power) return;
            const name: Name = .of(app.launcher.under(app, x, y) orelse return);
            const at = app.toScreen(x, y);
            app.menuInLauncher(name.slice(), at[0], at[1]);
        },
        else => {},
    }
}

fn menuOf(app: *App, x: f32, dock: bool) void {
    const id = (if (dock == app.docked()) app.bar.at(x) else null) orelse return app.menuOnPanel(null, x, dock);
    const name: Name = .of(id);
    app.menuOnPanel(name.slice(), app.bar.middleOf(name.slice()) orelse x, dock);
}

/// The mouse is at a place of a surface now, or on none of ours.
pub fn point(app: *App, kind: ?Kind, x: f32, y: f32) void {
    app.notes.point(app, if (kind) |k| deckOf(k) else null);
    app.dock.point(if (kind == .dock) .{ x, y + app.screen[1] - app.dock.high(app) } else null);
}

/// The button in the middle: apps in the background have a use for it.
pub fn middle(app: *App, kind: Kind, x: f32, y: f32) void {
    if (kind != .bar and (kind != .pop or app.open != .more)) return;
    const i = tray.at(app, kind == .bar, x, y) orelse return;
    const on = if (kind == .bar) .{ x, null } else .{ app.toScreen(x, y)[0], @as(?f32, app.toScreen(x, y)[1]) };
    app.tray.ask(.{ .item = i.number, .what = .secondary, .x = on[0], .y = on[1] });
    app.close();
}

/// `steps`: 120 for each notch; or `far`, from a touchpad.
pub fn wheel(app: *App, kind: Kind, x: f32, steps: i32, far: f32) void {
    const by = if (steps != 0) @as(f32, @floatFromInt(steps)) / 120 * notch else far;
    switch (kind) {
        .bar => if (@abs(x - app.bar.sound) < 17) {
            // Two for a notch, and one for each 8 of a finger's way. What is left counts the next time.
            app.bar.turned += -(if (steps != 0) @as(f32, @floatFromInt(steps)) / 60 else far / 8);
            const whole = @trunc(app.bar.turned);
            app.bar.turned -= whole;
            if (whole != 0) app.louder(@intFromFloat(std.math.clamp(whole, -100, 100)));
        } else if (tray.at(app, true, x, 0)) |i| {
            app.tray.ask(.{ .item = i.number, .what = .{ .scroll = if (steps != 0) -steps else @intFromFloat(std.math.clamp(-far * 4, -1200, 1200)) }, .x = x });
        },
        .pop => switch (app.open) {
            .launcher => {
                app.menu = null;
                app.launcher.wheel(app, by);
            },
            .sound => app.sound.scroll.wheel(app, by),
            .internet => app.internet.scroll.wheel(app, by),
            .bell => app.notes.scroll.wheel(app, by),
            .more => app.tray.scroll.wheel(app, by),
            .clipboard => app.clip.scroll.wheel(app, by),
            else => {},
        },
        .menu => if (app.menu) |*m| if (m.tray != 0) app.tray.menu_scroll.wheel(app, by),
        else => {},
    }
}

/// What only the clipboard can do.
pub const Wants = enum { nothing, paste, copy, cut };

pub fn key(app: *App, k: *const zui.input.KeyEvent) Wants {
    if (!k.down()) return .nothing;
    defer app.stir();
    const again = k.state == .repeated;
    if (k.key == .escape) {
        if (!again) back(app);
        return .nothing;
    }
    if (app.held != null or k.mods.super or k.mods.alt) return .nothing;
    const enter = k.key == .enter or k.key == .kp_enter;
    if (app.ask == null and !app.waits()) {
        if (enter and !again) app.end.stop();
        return .nothing;
    }
    if (app.ask) |a| {
        if (a.state == .trying) return .nothing;
        if (enter) {
            if (!again) app.answer(a.on != .no);
            return .nothing;
        }
        const asks = a.way() == null;
        if (k.key == .tab or !asks and (k.key == .left or k.key == .right)) {
            // The one that is meant has them anyway, so the other one is next.
            const back_ = k.key == .left or k.key == .tab and k.mods.shift;
            a.on = switch (a.on) {
                .nothing => if (back_ and asks) .yes else .no,
                .no => if (asks and back_) .nothing else .yes,
                .yes => if (asks and !back_) .nothing else .no,
            };
        } else if (k.key == .backspace) a.back(k.mods.ctrl) else if (k.mods.ctrl) {
            if (asks and !again and k.isKey(.v)) return .paste;
            if (k.isKey(.a)) a.all = a.secret.len > 0;
        } else {
            a.add(k.text());
            if (asks and k.text().len > 0) a.on = .nothing;
        }
        return .nothing;
    }
    if (app.open == .none and app.menu == null) if (app.notes.typing) |i| {
        if (enter) {
            if (!again) app.notes.send(app, i);
            return .nothing;
        }
        return edit(app, k, &app.notes.deck(i).?.field);
    };
    if (app.open == .clipboard and app.menu == null) {
        const c = &app.clip;
        const words = k.mods.shift or k.mods.ctrl;
        const move: ?@import("clip.zig").Clip.Key = switch (k.key) {
            .up => .up,
            .down => .down,
            .page_up => .page_up,
            .page_down => .page_down,
            .delete => if (words) null else .delete,
            .enter, .kp_enter => if (again) return .nothing else .enter,
            else => null,
        };
        if (move) |m| if (c.key(app, m)) return .nothing;
        return edit(app, k, &c.field);
    }
    if (app.open != .launcher or app.menu != null) return .nothing;
    const l = &app.launcher;
    const words = k.mods.shift or k.mods.ctrl;
    const move: ?Launcher.Key = switch (k.key) {
        .up => .up,
        .down => .down,
        .left => if (words) null else .left,
        .right => if (words) null else .right,
        .page_up => .page_up,
        .page_down => .page_down,
        .enter, .kp_enter => if (again) return .nothing else .enter,
        else => null,
    };
    if (move) |m| if (l.key(app, m)) return .nothing;
    return edit(app, k, &l.field);
}

/// A key for a field.
fn edit(app: *App, k: *const zui.input.KeyEvent, f: *zui.Field) Wants {
    const again = k.state == .repeated;
    if (k.mods.ctrl and !again) {
        if (k.isKey(.v)) return .paste;
        if (k.isKey(.c) or k.isKey(.x)) return if (f.picked().len == 0) .nothing else if (k.isKey(.x)) .cut else .copy;
    }
    const before = f.changes;
    _ = zui.runner.fieldKey(f, app.gpa, k);
    if (f.changes != before) app.typed();
    return .nothing;
}

/// Escape: one thing at a time, the newest first.
fn back(app: *App) void {
    if (app.held != null) return app.letGo(false);
    if (app.ask != null) return app.answer(false);
    if (!app.waits()) return app.end.stop();
    if (app.menu) |*m| {
        // Out of the rows under a row first.
        if (app.tray.menu) |*o| if (m.tray == o.item and o.deep > 0) {
            o.deep -= 1;
            app.tray.menu_scroll = .{};
            return;
        };
        app.menu = null;
    } else if (app.launcher.power) {
        app.launcher.power = false;
    } else app.close();
}
