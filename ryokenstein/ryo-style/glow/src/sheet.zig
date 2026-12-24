//! One surface: the panel, or something that opens from it. It has a layer of its own on the screen, and
//! glass under it where the design wants that.

const std = @import("std");
const zui = @import("zui");
const look = @import("look.zig");
const view_mod = @import("view.zig");
const App = @import("app.zig").App;
const wire = @import("desk");

const surface = zui.surface;
const sys = zui.os.sys;
const Fixed = zui.wl.Fixed;
pub const Kind = view_mod.Kind;

/// What the window program is told about the glass.
const Glass = struct {
    on: bool = false,
    size: [2]u32 = .{ 0, 0 },
    light: bool = false,
    scheme: u8 = 0,
    shape: [4]i32 = @splat(0),
};

pub const Place = view_mod.Place;

pub const Sheet = struct {
    kind: Kind,
    layer: surface.LayerSurface,
    ui: zui.Ui,
    /// What it shows, for a pop-up: another one gets another surface.
    what: u8,
    frost: u32 = 0,
    glass: Glass = .{},
    place: Place,
    /// The part of it that the mouse is on, if it says so itself.
    seen: ?[4]i32 = null,
    built: [3]u32 = .{ 0, 0, 0 },
    version: u64 = 0,
    /// The same for what only the dock shows.
    moved: u64 = 0,

    /// In place: it can't move afterwards.
    pub fn init(s: *Sheet, gpa: std.mem.Allocator, display: *surface.Display, fonts: *const zui.text.Fonts, frosts: u32, kind: Kind, what: u8, place: Place, app: *const App, covered: bool, screen: [2]f32) !void {
        s.* = .{ .kind = kind, .what = what, .layer = undefined, .ui = .init(gpa, .{ .fonts = fonts, .theme = &zui.ui.Theme.dark }), .place = place };
        errdefer s.ui.deinit();
        const m = look.margin;
        // As wide as the screen, and just there.
        const band = kind == .bar or kind == .dock;
        const low = kind == .dock or app.low();
        const inside = [4]i32{ m, m, @as(i32, @intCast(place.size[0])) - 2 * m, @as(i32, @intCast(place.size[1])) - 2 * m };
        try s.layer.init(display, .{
            // Beside the panel, so that the haze around it leaves the panel sharp. Over a film it has to be higher.
            .layer = if (band or !covered and kind != .capture) .top else .overlay,
            .namespace = switch (kind) {
                .bar => "panel",
                .dock => "dock",
                .held => "drag",
                .deck_a, .deck_b, .deck_c => "message",
                .quick => "quick",
                // The window program looks for it by this name.
                .capture => "capture",
                else => "popup",
            },
            .size = place.size,
            .anchor = if (band) .{ .left = true, .right = true, .top = !low, .bottom = low } else hangs(place),
            .margin = if (band) .{} else margin(place, screen),
            .exclusive_zone = switch (kind) {
                .bar => @intCast(place.size[1]),
                .dock => app.dock.zone(app),
                else => -1,
            },
            .keyboard = if (band or kind == .held or kind == .quick or kind == .capture or kind == .ask and app.waits() or view_mod.deckOf(kind) != null) .none else .exclusive,
            .input = switch (kind) {
                .bar => null,
                // Nothing of them is there before they are drawn.
                .held, .quick, .dock, .deck_a, .deck_b, .deck_c => &.{},
                else => &.{inside},
            },
            .surface = .{ .format = .argb8888 },
        });
        errdefer s.layer.deinit();
        if (frosts != 0 and kind != .held and kind != .capture) s.frost = try wire.ryo_frost_manager_v1.get_frost(&display.conn, frosts, s.layer.surface.id);
    }

    pub fn deinit(s: *Sheet, display: *surface.Display) void {
        if (s.frost != 0) wire.ryo_frost_v1.destroy(&display.conn, s.frost) catch {};
        s.layer.deinit();
        s.ui.deinit();
    }

    pub fn id(s: *const Sheet) u32 {
        return s.layer.surface.id;
    }

    fn hangs(place: Place) surface.layer.Anchor {
        return .{ .left = true, .top = place.edge != .bottom, .bottom = place.edge == .bottom };
    }
    fn margin(place: Place, screen: [2]f32) surface.layer.Margin {
        const below = @as(i32, @intFromFloat(screen[1])) - place.at[1] - @as(i32, @intCast(place.size[1]));
        return .{ .left = place.at[0], .top = if (place.edge == .bottom) 0 else place.at[1], .bottom = if (place.edge == .bottom) below else 0 };
    }

    /// Another place or size.
    pub fn moveTo(s: *Sheet, place: Place, screen: [2]f32) !void {
        if (std.meta.eql(place, s.place)) return;
        if (place.edge != s.place.edge) try s.layer.setAnchor(hangs(place));
        try s.layer.setMargin(margin(place, screen));
        if (!std.meta.eql(place.size, s.place.size)) {
            try s.layer.setSize(place.size);
            const m = look.margin;
            if (s.kind != .held and s.kind != .quick and s.seen == null and view_mod.deckOf(s.kind) == null) try s.layer.surface.setInputRegion(&.{.{ m, m, @as(i32, @intCast(place.size[0])) - 2 * m, @as(i32, @intCast(place.size[1])) - 2 * m }});
        }
        s.place = place;
        try s.layer.apply();
    }

    /// The dock is as high as its icons get, and may keep its place for itself.
    pub fn settle(s: *Sheet, app: *const App, place: Place) !void {
        const zone = app.dock.zone(app);
        if (std.meta.eql(place, s.place) and zone == s.layer.exclusive_zone) return;
        if (zone != s.layer.exclusive_zone) try s.layer.setExclusiveZone(zone);
        if (!std.meta.eql(place, s.place)) try s.layer.setSize(place.size);
        s.place = place;
        try s.layer.apply();
    }

    /// The keys, while its field has them.
    pub fn keys(s: *Sheet, on: bool) !void {
        const want: surface.layer.Keyboard = if (on) .exclusive else .none;
        if (s.layer.keyboard == want) return;
        try s.layer.setKeyboard(want);
        try s.layer.apply();
    }

    /// The part of it that is really there. It counts with the next picture.
    fn shown(s: *Sheet, app: *const App) !void {
        const parts = view_mod.seen(app, s.kind) orelse return;
        const now = whole(parts[0]);
        if (s.seen != null and std.meta.eql(s.seen.?, now)) return;
        s.seen = now;
        try s.layer.surface.setInputRegion(&.{now});
    }

    /// The glass, as the design is now. It counts with the next picture.
    fn pour(s: *Sheet, app: *const App, conn: *zui.wl.Conn) !void {
        if (s.frost == 0) return;
        const F = wire.ryo_frost_v1;
        const size = s.layer.size();
        const want: Glass = .{
            .on = switch (s.kind) {
                .bar => app.barGlass() or app.bar.solid.value(sys.monoNs()) < 1,
                .dock => app.barGlass() or app.dock.solid.value(sys.monoNs()) < 1,
                else => app.glass(),
            },
            .size = size,
            .light = app.pal.light,
            .scheme = @backingInt(app.choices().color),
            .shape = if (view_mod.seen(app, s.kind)) |parts| whole(parts[1]) else shape: {
                const m: i32 = if (s.kind == .bar) 0 else look.margin;
                break :shape .{ m, m, @as(i32, @intCast(size[0])) - 2 * m, @as(i32, @intCast(size[1])) - 2 * m };
            },
        };
        if (std.meta.eql(want, s.glass)) return;
        s.glass = want;
        const q = want.shape;
        if (!want.on) {
            try F.set_shape(conn, s.frost, 0, 0, 0, 0, .fromFloat(0), .fromFloat(2));
            return F.set_haze(conn, s.frost, .fromFloat(0), .fromFloat(0), 0);
        }
        const film = if (s.kind == .bar or s.kind == .dock) look.barFilm(app.pal.light) else app.pal.film;
        try F.set_shape(conn, s.frost, q[0], q[1], q[2], q[3], .fromFloat(switch (s.kind) {
            .bar => 0,
            .dock => @import("dock.zig").round,
            else => look.round,
        }), .fromFloat(look.exponent));
        try F.set_glass(conn, s.frost, .fromFloat(film.blur), .fromFloat(film.saturation), .fromFloat(film.brightness), 0);
        try F.set_bounds(conn, s.frost, .fromFloat(film.least), .fromFloat(film.most));
        // What must be answered has the whole screen step back; what is only waited for has nothing do so.
        const asks = s.kind == .ask and !app.waits() and (app.ask == null or app.ask.?.what != .wifi);
        if (s.kind == .pop or s.kind == .ask and !app.waits()) try F.set_haze(conn, s.frost, .fromFloat(look.haze_blur), .fromFloat(if (asks) look.haze_far else look.haze_reach), straight(app.pal.haze));
    }

    /// Builds and draws it, if anything in it is different and the screen has time for it.
    pub fn step(s: *Sheet, app: *App, conn: *zui.wl.Conn, renderer: *zui.text.Renderer, loop: *surface.Loop, now: u64) !void {
        const f = &s.layer.surface;
        _ = f.check(now);
        const size = s.layer.size();
        const scale = f.wanted();
        if (s.version != app.version or s.kind == .dock and s.moved != app.dock.version) s.ui.refresh();
        s.ui.setMotion(app.choices().motion > 0);
        const fresh = size[0] != s.built[0] or size[1] != s.built[1] or scale.per120 != s.built[2];
        if (f.configured and size[0] > 0 and size[1] > 0 and !f.waiting() and (fresh or s.ui.needsFrameAt(now))) {
            for (0..s.ui.buildLimit()) |_| {
                s.version = app.version;
                s.moved = app.dock.version;
                s.ui.beginFrame(.{ .size = size, .scale = scale, .now = now });
                view_mod.view(&s.ui, app, s.kind);
                const out = try s.ui.endFrame();
                f.damageChange(&out.change, .{});
                if (!s.ui.needs) break;
            }
            s.built = .{ size[0], size[1], scale.per120 };
            const before = s.glass;
            try s.shown(app);
            try s.pour(app, conn);
            if (!std.meta.eql(before, s.glass)) f.damageAll();
        }
        f.animate(s.ui.animating);
        if (s.layer.wantsFrame()) if (try s.layer.begin()) |frame| {
            var canvas = frame.canvas();
            zui.draw.replay(&canvas, &s.ui.list, frame.redraw.items(), .{ .background = .transparent, .text = renderer.textRenderer() });
            try s.layer.present(&frame);
        };
        loop.wakeAt(f.deadline());
        if (s.ui.deadline()) |t| if (t > now) loop.wakeAt(t);
    }
};

fn whole(r: zui.draw.Rect) [4]i32 {
    const x: i32 = @intFromFloat(@round(r.x));
    const y: i32 = @intFromFloat(@round(r.y));
    return .{ x, y, @as(i32, @intFromFloat(@round(r.right()))) - x, @as(i32, @intFromFloat(@round(r.bottom()))) - y };
}

/// 0xAARRGGBB, the colour not multiplied.
fn straight(c: zui.draw.Color) u32 {
    var out: u32 = 0;
    for ([_]f32{ c.a, c.r, c.g, c.b }) |v| out = out << 8 | @as(u32, @intFromFloat(@round(v * 255)));
    return out;
}
