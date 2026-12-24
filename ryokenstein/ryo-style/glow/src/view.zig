//! The surfaces: which there are, where, and what each shows.

const zui = @import("zui");
const hold = @import("hold.zig");
const menu = @import("menu.zig");
const question = @import("question.zig");
const kit = @import("kit.zig");
const look = @import("look.zig");
const sound = @import("sound.zig");
const notify_view = @import("notify_view.zig");
const shot_view = @import("shot_view.zig");
const App = @import("app.zig").App;
const Rect = zui.draw.Rect;

pub const Kind = enum { bar, dock, pop, menu, ask, held, quick, deck_a, deck_b, deck_c, capture };

/// Which deck of messages a surface shows.
pub fn deckOf(kind: Kind) ?u8 {
    return switch (kind) {
        .deck_a => 0,
        .deck_b => 1,
        .deck_c => 2,
        else => null,
    };
}

pub const Place = struct {
    /// Of the whole surface, and where it begins on the screen.
    size: [2]u32,
    at: [2]i32,
    /// Where it hangs. At an edge it can grow away from it, and what was drawn stays where it is.
    edge: enum { none, top, bottom } = .none,

    /// With room for the shadow around it.
    pub fn around(r: Rect) Place {
        const m = look.margin;
        return .{
            .size = .{ @intFromFloat(r.w + 2 * m), @intFromFloat(r.h + 2 * m) },
            .at = .{ @intFromFloat(@round(r.x - m)), @intFromFloat(@round(r.y - m)) },
        };
    }
};

/// Another `what` gets another surface, so that the window program lets it come and go.
pub const Wanted = struct { what: u8, place: Place };

/// The surface as it should be now, or null: there is none.
pub fn wanted(app: *App, fonts: *const zui.text.Fonts, kind: Kind) ?Wanted {
    app.fonts = fonts;
    switch (kind) {
        .deck_a, .deck_b, .deck_c => return notify_view.wanted(app, deckOf(kind).?),
        .bar => return .{ .what = @backingInt(app.choices().panel.side), .place = .{ .size = .{ 0, @intFromFloat(app.high()) }, .at = .{ 0, 0 } } },
        .dock => return if (app.dock.seen(app)) .{ .what = 0, .place = .{ .size = .{ 0, @intFromFloat(app.dock.high(app)) }, .at = .{ 0, 0 } } } else null,
        .pop => {
            if (app.open == .more and app.tray.count(app, false) == 0) app.close();
            if (app.open == .none) return null;
            const r = app.popRect();
            app.pop = .{ r.x - look.margin, r.y - look.margin };
            var place: Place = .around(r);
            if (app.open == .bell) place.edge = if (app.low()) .bottom else .top;
            return .{ .what = @backingInt(app.open), .place = place };
        },
        .menu => {
            const m = &(app.menu orelse return null);
            const size = menu.sizeOf(app, fonts, m);
            const at = menu.placeOf(app, size);
            return .{ .what = m.number, .place = .around(.{ .x = at[0], .y = at[1], .w = size[0], .h = size[1] }) };
        },
        .ask => {
            const r = question.place(app, fonts) orelse return null;
            return .{ .what = if (app.ask != null) 0 else if (app.waits()) 1 else 2, .place = .around(r) };
        },
        .quick => {
            if (app.time >= app.quick.until) return null;
            const s = sound.quick_size;
            const at = app.bar.sound;
            const y = if (app.low()) app.screen[1] - look.high - look.gap - s[1] else app.high() + look.gap;
            return .{ .what = 0, .place = .around(.{ .x = @round(@min(app.screen[0] - s[0] - look.gap, at - s[0] / 2)), .y = y, .w = s[0], .h = s[1] }) };
        },
        .capture => {
            if (app.shots.now.way == .none) return null;
            return .{ .what = 0, .place = .around(shot_view.rectOf(app)) };
        },
        .held => {
            const h = &(app.held orelse return null);
            return .{ .what = 0, .place = .{ .size = .{ hold.room, hold.room }, .at = .{ @intFromFloat(@round(h.x - hold.room / 2)), @intFromFloat(@round(h.y - hold.room / 2)) } } };
        },
    }
}

/// Draws it. What opens lies in the middle of its surface, with room for its shadow.
pub fn view(ui: *zui.Ui, app: *App, kind: Kind) void {
    switch (kind) {
        .bar => return @import("bar.zig").view(ui, app),
        .dock => return @import("dock.zig").view(ui, app),
        .held => return hold.view(ui, app),
        .capture => return shot_view.view(ui, app),
        else => {},
    }
    const all: [2]f32 = .{ @floatFromInt(ui.info.size[0]), @floatFromInt(ui.info.size[1]) };
    ui.column(.{});
    defer ui.end();
    _ = ui.place(all[0], all[1]);
    if (deckOf(kind)) |i| return notify_view.deck(ui, app, i);
    var r: Rect = .{ .x = look.margin, .y = look.margin, .w = all[0] - 2 * look.margin, .h = all[1] - 2 * look.margin };
    if (kind == .pop and app.open == .bell) r = notify_view.listRect(ui, app, r);
    if (kind == .pop and app.open == .launcher) r = @import("launcher.zig").cardOf(ui, app, r);
    kit.ground(ui, app, r, if (kind == .menu or kind == .quick) 30 else 44, if (kind == .menu or kind == .quick) 10 else 14);
    switch (kind) {
        .menu => menu.view(ui, app, r),
        .ask => question.panel(ui, app, r),
        .quick => sound.quick(ui, app, r),
        .pop => switch (app.open) {
            .launcher => @import("launcher.zig").view(ui, app, r),
            .memory => @import("memory.zig").view(ui, app, r),
            .calendar => @import("calendar.zig").view(ui, app, r),
            // Their gears are drawn here, in the room their heads leave.
            .sound => {
                sound.view(ui, app, r);
                _ = kit.gear(ui, app, r.right() - 8 - 28, r.y + 22, "sound");
            },
            .internet => {
                @import("internet.zig").view(ui, app, r);
                _ = kit.gear(ui, app, r.right() - 8 - 28, r.y + 31, "net");
            },
            .bell => notify_view.list(ui, app, r),
            .more => @import("tray.zig").view(ui, app, r),
            .clipboard => @import("clip_view.zig").view(ui, app, r),
            .none => {},
        },
        .bar, .dock, .held, .deck_a, .deck_b, .deck_c, .capture => unreachable,
    }
}

/// What of a surface is really there, if that isn't all but its margin: the part the mouse is on, and the
/// part with glass.
pub fn seen(app: *const App, kind: Kind) ?[2]Rect {
    if (deckOf(kind)) |i| {
        const d = &app.notes.decks[i];
        return .{ d.seen, d.front };
    }
    if (kind == .dock) return app.dock.parts(app);
    if (kind == .pop and app.open == .bell) return .{ app.notes.card, app.notes.card };
    if (kind == .pop and app.open == .launcher) return .{ app.launcher.card, app.launcher.card };
    return null;
}
