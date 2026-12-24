//! What is on the screen, from the bottom to the top: the desktop, the windows with the title bars
//! and shadows we draw, the place a dragged window will snap to, and the windows to choose from. And
//! how it moves: opening, closing, going to a new place.
//!
//! Motion is only something for the eye. A window is where `Window.place` says from the first
//! moment, and the mouse finds it there. While it moves, the card draws all of it into a picture of
//! its own (a `Shot`), and that is stretched and faded. Without the card, or with motion off,
//! everything is at its place at once.
//!
//! All motion is worked out for `now`: the moment this picture will be seen.

const std = @import("std");
const zui = @import("zui");
const Allocator = std.mem.Allocator;
const Track = zui.motion.Track;
const Rect = @import("region.zig").Rect;
const paint = @import("paint.zig");
const toPixels = paint.toPixels;
const objects = @import("objects.zig");
const Plate = objects.Plate;
const card_mod = @import("card.zig");
const Card = card_mod.Card;
const Shot = card_mod.Shot;
const Server = @import("server.zig").Server;
const Window = @import("window.zig").Window;
const Style = @import("style.zig").Style;
const arrange = @import("arrange.zig");
const Edges = arrange.Edges;
const trim = @import("trim.zig");
const layer_mod = @import("layer.zig");
const wallpaper = @import("wallpaper.zig");
const Wallpaper = wallpaper.Wallpaper;
const frost = @import("frost.zig");
const Surface = @import("surface.zig").Surface;
const Region = @import("region.zig").Region;

pub const Error = card_mod.Error;

const ms = std.time.ns_per_ms;
/// So much smaller a window is when it opens, and when it closes.
const small = 0.955;

/// Four numbers that move together: a place, in units.
const Glide = struct {
    parts: [4]Track = @splat(.{ .tolerance = .pixels }),

    fn jump(g: *Glide, to: [4]f32) void {
        for (&g.parts, to) |*t, v| t.jump(v) catch {};
    }

    fn go(g: *Glide, to: [4]f32, spring: zui.motion.Spring, now: u64) void {
        for (&g.parts, to) |*t, v| {
            t.spring = spring;
            t.to(v, now) catch {};
        }
    }

    pub fn at(g: *const Glide, now: u64) [4]f32 {
        var out: [4]f32 = undefined;
        for (&out, g.parts) |*v, t| v.* = t.value(now);
        return out;
    }

    /// What it goes to moved by this much, and it moves along.
    fn shift(g: *Glide, by: [2]f64) void {
        for (g.parts[0..2], by) |*t, d| {
            t.from += d;
            t.target += d;
        }
    }

    fn resting(g: *const Glide, now: u64) bool {
        for (g.parts) |t| if (!done(t, now)) return false;
        return true;
    }
};

fn done(t: Track, now: u64) bool {
    return t.sample(now).next == .rest;
}

fn floats(r: Rect) [4]f32 {
    return .{ @floatFromInt(r.x0), @floatFromInt(r.y0), @floatFromInt(r.width()), @floatFromInt(r.height()) };
}

/// The same middle, but so much of its size.
fn about(r: [4]f32, much: f32) [4]f32 {
    return .{ r[0] + r[2] * (1 - much) / 2, r[1] + r[3] * (1 - much) / 2, r[2] * much, r[3] * much };
}

/// A soft picture of what lies below, for glass.
const Under = struct {
    shot: ?Shot = null,
    /// What was below when it was made.
    seen: paint.Memory = .{},
    glass: frost.Glass = .{},
    /// What is new in it since the last picture of the screen.
    fresh: Region = .{},
    /// Of those that windows share: one needs it now.
    used: bool = false,

    fn deinit(u: *Under, gpa: Allocator) void {
        if (u.shot) |*shot| shot.deinit();
        u.seen.deinit(gpa);
        u.fresh.deinit(gpa);
        u.* = .{};
    }
};

/// The windows out of focus around a pop-up.
const Haze = struct {
    /// The glass it is around, in units.
    place: Glide = .{},
    seen: Track = .{},
    on: bool = false,
    how: frost.Frost.Haze = .{ .blur = 0, .reach = 0, .color = 0 },
    level: layer_mod.Level = .top,
    shot: ?Shot = null,
    below: paint.Memory = .{},
    fresh: Region = .{},
    /// What `shot` was made with.
    made: ?frost.Kit.Fog = null,
    /// Kept while it moves: then only the last step is done again.
    ground: ?frost.Ground = null,

    fn giveBack(h: *Haze, card: *Card) void {
        if (h.ground) |g| card.kit.giveBack(card, g.pot);
        h.forget();
    }

    /// The pots are gone already.
    fn forget(h: *Haze) void {
        h.ground = null;
    }

    fn drop(h: *Haze, gpa: Allocator, card: ?*Card) void {
        if (card) |c| h.giveBack(c);
        if (h.shot) |*shot| shot.deinit();
        h.below.deinit(gpa);
        h.fresh.deinit(gpa);
        h.* = .{};
    }
};

/// What a window wears and how it moves. Belongs to the window.
pub const Dress = struct {
    /// The first of its numbers for `paint.List`; 0 for none yet.
    keys: u64 = 0,
    bar: ?Plate = null,
    /// What `bar` shows.
    bar_is: trim.Bar = .{},
    lit: [3]Track = @splat(.{}),
    /// Whether it is the one in use.
    use: Track = .{},

    moving: bool = false,
    place: Glide = .{},
    /// How much of it is there, 0 to 1.
    seen: Track = .{ .target = 1, .from = 1 },
    /// It as it was before it changed its size, and how much of the new one is there already.
    old: ?Shot = null,
    old_at: u64 = 0,
    old_place: Rect = .{},
    /// `old` is only there in case the window closes now.
    kept: bool = false,
    /// It closed: its ghost is on its way already.
    gone: bool = false,
    mix: Track = .{ .target = 1, .from = 1 },
    /// It fills the screen from now on, or doesn't any more.
    swap: ?Swap = null,
    /// All of it now.
    live: ?Shot = null,
    /// What its glass shows. Null too if that is one of `Scene.panes`: then its number is in `pane`.
    under: ?Under = null,
    pane: ?u8 = null,
    /// Eight for each of the two shadows and for the lines: another picture is another thing to the painter.
    const Key = enum(u8) { shade, edge = 16, bar = 24, live, old, glass, count = 27 + Surface.most_blurs };

    fn key(d: *Dress, v: *Server, which: Key) u64 {
        if (d.keys == 0) {
            d.keys = v.keys + 1;
            v.keys += @backingInt(Key.count);
        }
        return d.keys + @backingInt(which);
    }

    /// It isn't moving any more.
    fn rest(d: *Dress) void {
        d.moving = false;
        d.swap = null;
        d.seen.jump(1) catch {};
        d.mix.jump(1) catch {};
        inline for (.{ &d.old, &d.live }) |at| {
            if (at.*) |*shot| shot.deinit();
            at.* = null;
        }
    }

    fn dropGlass(d: *Dress, gpa: Allocator) void {
        if (d.under) |*u| u.deinit(gpa);
        d.under = null;
        d.pane = null;
    }

    pub fn deinit(d: *Dress, gpa: Allocator) void {
        d.rest();
        d.dropGlass(gpa);
        if (d.bar) |*b| b.deinit(gpa);
        d.* = .{};
    }
};

/// A window that begins or ends to fill the screen. A site rebuilds itself for that in several steps, and a
/// film jumps with each of them. So what was there stays where it is until the page is quiet, and then the new one is
/// faded in over it. Nothing is stretched and nothing moves. It begins to fade right away, but slowly: otherwise a
/// film stands still for a moment, and the key seems to have done nothing.
pub const Swap = struct {
    /// Since when, and since when the page is quiet.
    since: u64,
    quiet: u64,
    /// The part of the page that was new last: a film goes on drawing the same one, and that is quiet.
    new: Rect = .{},
    /// It is seen now.
    open: bool = false,

    /// Quiet for so long, it is done. A site that never is gets that much.
    const enough = 70 * ms;
    const most = 300 * ms;
    /// Until then it goes towards so much of the new one, in so many thousandths of a second.
    const early = 0.5;
    const slow = 500;

    fn due(x: *const Swap, now: u64) bool {
        return now -| x.quiet >= enough or now -| x.since >= most;
    }

    /// Something in the window was drawn: `r` in it, of a window as large as `size`.
    pub fn drew(x: *Swap, r: Rect, size: [2]i32, now: u64) void {
        // A small thing that moves is no part of a page: a word about the Escape key, a button that lights up.
        if (x.open or r.area() * 6 < Rect.of(0, 0, size[0], size[1]).area()) return;
        const same = for ([_]i32{ r.x0, r.y0, r.x1, r.y1 }, [_]i32{ x.new.x0, x.new.y0, x.new.x1, x.new.y1 }) |is, was| {
            if (@abs(is -| was) > 8) break false;
        } else true;
        if (!same) x.quiet = now;
        x.new = r;
    }
};

/// A window that is gone, or put away: its last picture, fading.
const Ghost = struct {
    shot: Shot,
    key: u64,
    from: [4]f32,
    /// From 1 to 0.
    left: Track,
    /// It lies under the window with this number.
    level: usize,
    desk: u8,
    /// So far it sinks, in units.
    down: f32,
    /// It was a layer of this level, and goes there.
    layer: ?layer_mod.Level = null,
    to: [4]f32 = undefined,
};

/// Whether a layer opens and closes like a pop-up. A panel and a desktop picture are just there.
fn opens(w: *const Window) bool {
    const s = &w.layer.state;
    return s.zone == 0 and (s.level == .top or s.level == .overlay);
}

/// A pop-up comes so far from the edge it hangs on, in units, and goes back there.
const pop_by = 6;

fn aside(w: *const Window, r: [4]f32, by: f32) [4]f32 {
    const on = w.layer.state.on;
    var to = r;
    if (on.bottom and !on.top) to[1] += by else if (on.top) to[1] -= by;
    return to;
}

pub const Scene = struct {
    gpa: Allocator,
    style: Style = .{},
    /// Counts the designs, so everything drawn in an old one is drawn again.
    version: u32 = 1,
    pen: trim.Pen,
    /// When the picture will be seen that is drawn now, on the clock of `Track`.
    now: u64 = 0,
    /// When to call `spare`, on the same clock.
    spare_at: ?u64 = null,
    /// Something isn't at its place yet: another picture is needed.
    moving: bool = false,
    /// Off while a window is drawn without its shadow.
    with_shade: bool = true,
    /// Without it the screen's own colour is behind the windows. The tests like that.
    with_wall: bool = true,

    wall: Wallpaper,
    wants: wallpaper.Wish = .{},
    /// Around a window, and around the one in use.
    shades: [2]?Plate = @splat(null),
    shades_are: [2]u32 = @splat(0),
    cool: ?Plate = null,
    idle: ?Plate = null,
    dots_are: u32 = 0,
    keys: u64 = 0,
    ghosts: std.ArrayList(Ghost) = .empty,
    /// One window's elements, on their way into a shot.
    part: paint.List,

    /// Where the dragged window will snap to.
    zone: Glide = .{},
    zone_seen: Track = .{},
    zone_on: bool = false,

    chooser: ?Plate = null,
    chooser_is: u64 = 0,
    cards: trim.Cards = .{},
    /// Pictures of the windows to choose from.
    faces: std.ArrayList(Face) = .empty,
    mark: Glide = .{},
    mark_on: bool = false,

    /// The desktop picture through glass, for all windows that want the same.
    panes: [4]Under = @splat(.{}),
    haze: Haze = .{},
    /// So many things at the bottom of the list are the desktop picture.
    desktop: usize = 0,

    const Face = struct { window: *Window, shot: Shot, key: u64 };
    const Key = enum(u8) { wall = 1, wall_too, zone, zone_edge, chooser, mark, mark_edge, haze, count };

    /// An app gets so long to draw its new size before its old picture is given up.
    const patience = std.time.ns_per_s;
    /// More windows than this don't all fade at once.
    const most_ghosts = 12;

    pub fn init(gpa: Allocator, scale: u32) Allocator.Error!Scene {
        return .{ .gpa = gpa, .wall = .{ .gpa = gpa }, .pen = try .init(gpa), .part = .{ .gpa = gpa, .scale = scale } };
    }

    pub fn deinit(s: *Scene) void {
        s.still();
        s.ghosts.deinit(s.gpa);
        s.faces.deinit(s.gpa);
        s.part.items.deinit(s.gpa);
        s.wall.deinit();
        for ([_]*?Plate{ &s.cool, &s.idle, &s.chooser, &s.shades[0], &s.shades[1] }) |at| {
            if (at.*) |*plate| plate.deinit(s.gpa);
        }
        s.pen.deinit();
        s.* = undefined;
    }

    /// Lets go of every shot that isn't a window's own.
    fn still(s: *Scene) void {
        for (&s.panes) |*u| u.deinit(s.gpa);
        s.haze.drop(s.gpa, null);
        for (s.ghosts.items) |*g| g.shot.deinit();
        s.ghosts.clearRetainingCapacity();
        s.dropFaces();
    }

    fn dropFaces(s: *Scene) void {
        for (s.faces.items) |*f| f.shot.deinit();
        s.faces.clearRetainingCapacity();
        s.mark_on = false;
    }

    /// The card started again: all its pictures are gone.
    pub fn crashed(s: *Scene, v: *Server) void {
        s.haze.forget();
        s.still();
        for ([_][]const *Window{ v.windows.items, v.layers.items }) |list| for (list) |w| dropDress(s.gpa, w);
    }

    /// The screen has another size or scale: all that was drawn for the old one goes.
    pub fn resized(s: *Scene, v: *Server) void {
        s.haze.drop(s.gpa, v.screen.card);
        s.crashed(v);
        if (v.screen.card) |card| card.kit.sweep(card, true);
        s.part.scale = v.screen.scale;
        s.version += 1;
        s.wall.drop();
        s.zone_on = false;
        s.moving = false;
    }

    fn dropDress(gpa: Allocator, w: *Window) void {
        w.dress.rest();
        w.dress.dropGlass(gpa);
        for (w.menus.items) |menu| dropDress(gpa, menu);
    }

    /// Another design.
    pub fn wear(s: *Scene, v: *Server, style: *const Style) void {
        s.style = style.*;
        s.version += 1;
        v.changed();
    }

    /// The words on it are in this font and size from now on.
    pub fn write(s: *Scene, v: *Server, text: *const @import("choices.zig").Choices.Text) void {
        const larger = text.factor();
        const other = s.pen.faces.wish(text.font);
        if (!other and larger == s.pen.larger) return;
        s.pen.larger = larger;
        s.anew(v);
    }

    /// The bell of `pen.faces` rang.
    pub fn otherFace(s: *Scene, v: *Server) void {
        if (s.pen.faces.heard()) s.anew(v);
    }

    fn anew(s: *Scene, v: *Server) void {
        s.pen.cache.clear();
        s.version += 1;
        v.changed();
    }

    fn key(s: *Scene, v: *Server, which: Key) u64 {
        if (s.keys == 0) {
            s.keys = v.keys + 1;
            v.keys += @backingInt(Key.count);
        }
        return s.keys + @backingInt(which);
    }

    /// Whether anything may move: the card is there, and it is wanted.
    fn lively(s: *const Scene, v: *const Server) ?*Card {
        return if (s.style.motion.on) v.screen.card else null;
    }

    fn spring(millis: u16) zui.motion.Spring {
        return .{ .duration = @as(u64, millis) * ms };
    }

    // ── what happens to windows ──────────────────────────────────────────────────────────────

    /// The window came into sight.
    pub fn appear(s: *Scene, v: *Server, w: *Window) void {
        const d = &w.dress;
        d.gone = false;
        if (s.lively(v) == null or !v.visible(w)) return;
        const r = floats(w.place());
        if (w.kind == .layer) {
            if (!opens(w)) return;
            d.moving = true;
            d.place.jump(aside(w, r, pop_by));
            d.place.go(r, spring(s.style.motion.pop), s.now);
            d.seen = .{ .spring = spring(s.style.motion.pop) };
            d.seen.to(1, s.now) catch {};
            return v.changed();
        }
        if (!s.style.motion.appear) return;
        d.moving = true;
        d.place.jump(about(r, small));
        d.place.go(r, spring(s.style.motion.open), s.now);
        d.seen = .{ .spring = spring(s.style.motion.open) };
        d.seen.to(1, s.now) catch {};
        d.mix.jump(1) catch {};
        v.changed();
    }

    /// The window is about to go: while its picture is still there.
    pub fn vanish(s: *Scene, v: *Server, w: *Window, how: enum { closed, away }) void {
        const card = s.lively(v) orelse return;
        if (!v.visible(w) or w.size[0] == 0 or s.ghosts.items.len >= most_ghosts) return;
        const d = &w.dress;
        if (d.gone or (w.kind != .layer and !s.style.motion.appear)) return;
        const whole = d.kept and d.old != null and s.now -| d.old_at < 100 * ms;
        if (!whole and w.surface.picture == null) return;
        if (w.kind == .layer and !opens(w)) return;
        const shot = if (whole) d.old.? else s.take(v, w, card, null, false, true) catch return;
        if (whole) d.old = null;
        var g: Ghost = .{
            .shot = shot,
            .key = v.nextKey(),
            .from = if (d.moving) d.place.at(s.now) else floats(if (whole) d.old_place else w.place()),
            .left = .{ .spring = spring(s.style.motion.open * 4 / 5), .from = 1, .target = 1 },
            .level = std.mem.findScalar(*Window, v.windows.items, w) orelse v.windows.items.len,
            .desk = w.desk,
            .down = if (how == .away) 60 else 0,
        };
        if (w.kind == .layer) {
            g.layer = w.layer.state.level;
            g.left.spring = spring(s.style.motion.pop);
            g.to = aside(w, floats(w.place()), pop_by);
        }
        g.left.jump(w.dress.seen.value(s.now)) catch {};
        g.left.to(0, s.now) catch {};
        s.ghosts.append(s.gpa, g) catch return g.shot.deinit();
        w.dress.rest();
        d.gone = how == .closed;
        v.changed();
    }

    /// It will be drawn in another size soon: keep what it looks like now.
    pub fn before(s: *Scene, v: *Server, w: *Window) void {
        const card = s.lively(v) orelse return;
        if (!v.visible(w) or w.size[0] == 0) return;
        // What is seen is still what was there before.
        if (w.dress.swap) |x| if (!x.open) return;
        const shot = s.take(v, w, card, null, false, true) catch return;
        if (w.dress.old) |*old| old.deinit();
        w.dress.old = shot;
        w.dress.old_place = w.place();
        w.dress.old_at = s.now;
        s.spare_at = @min(s.spare_at orelse s.now + patience, s.now + patience);
        w.dress.kept = false;
    }

    /// A part of it goes. It may be the first of all, as when Firefox closes: then this is the last
    /// whole picture of it.
    pub fn keep(s: *Scene, v: *Server, w: *Window) void {
        const d = &w.dress;
        if (d.moving or (d.old != null and s.now - d.old_at < 100 * ms)) return;
        s.before(v, w);
        d.kept = d.old != null;
    }

    /// It was at `from`, title bar and all, and has a new place now.
    pub fn glide(s: *Scene, v: *Server, w: *Window, from: Rect) void {
        const d = &w.dress;
        if (s.lively(v) == null or !v.visible(w) or from.empty()) return d.rest();
        const to = w.place();
        // Also at the same place it may look quite different: a film fills the window.
        if (std.meta.eql(from, to) and !d.moving and (d.old == null or d.kept)) return;
        if (!d.moving) d.place.jump(floats(from));
        d.moving = true;
        d.kept = false;
        v.changed();
        d.place.go(floats(to), spring(s.style.motion.move), s.now);
        if (d.old == null) return;
        // The new page is seen from the start, so a film in it goes on. What it was melts away until the
        // window is there: that hides the steps in which a big site finds its new size.
        // But large letters that shrink to small ones are worse: the more it is stretched, the sooner it
        // is gone.
        const was = d.place.at(s.now);
        const much = @max(floats(to)[2] / @max(was[2], 1), floats(to)[3] / @max(was[3], 1));
        const move: f32 = @floatFromInt(s.style.motion.move);
        d.mix = .{ .spring = spring(@intFromFloat(move / std.math.clamp(much - 0.5, 1, 3))) };
        d.mix.to(1, s.now) catch {};
    }

    /// The same for one that begins or ends to fill the screen.
    pub fn swap(s: *Scene, v: *Server, w: *Window) void {
        const d = &w.dress;
        if (s.lively(v) == null or !v.visible(w) or d.old == null) return d.rest();
        if (d.swap) |*x| if (!x.open) {
            x.* = .{ .since = x.since, .quiet = s.now };
            return;
        };
        d.moving = true;
        d.kept = false;
        d.place.jump(floats(w.place()));
        d.seen.jump(1) catch {};
        d.mix.jump(0) catch {};
        d.swap = .{ .since = s.now, .quiet = s.now };
        d.mix.spring = spring(Swap.slow);
        d.mix.to(Swap.early, s.now) catch {};
        v.changed();
    }

    /// Lets go of old pictures whose apps never drew another size. Between frames: they may be all
    /// that is left to do.
    pub fn spare(s: *Scene, v: *Server) void {
        const due = s.spare_at orelse return;
        if (s.now < due) return;
        s.spare_at = null;
        if (v.screen.card) |card| card.kit.sweep(card, true);
        for (v.windows.items) |w| {
            const d = &w.dress;
            const old = if (d.old) |*old| old else continue;
            if (d.moving) {
                // Its motion ends that itself.
            } else if (s.now -| d.old_at >= patience) {
                old.deinit();
                d.old = null;
            } else s.spare_at = @min(s.spare_at orelse d.old_at + patience, d.old_at + patience);
        }
    }

    /// Draws a window, with its shadow and title bar but not its menus, into a picture. `into` is used
    /// again if it fits.
    fn take(s: *Scene, v: *Server, w: *Window, card: *Card, into: ?*Shot, is_small: bool, alone: bool) Error!Shot {
        s.part.items.clearRetainingCapacity();
        try s.addStill(v, w, &s.part);
        var area: Rect = .{};
        for (s.part.items.items) |e| area = if (area.empty()) e.look.rect else area.around(e.look.rect);
        const frame = pixels(w.place(), s.part.scale);
        // For a small picture the shadow is only in the way.
        if (is_small) area = frame;
        if (area.empty() or frame.empty()) return error.Refused;
        const size = [2]u32{ @intCast(area.width()), @intCast(area.height()) };
        const fits = if (into) |old| old.usable() and old.width == size[0] and old.height == size[1] else false;
        var shot = if (fits) into.?.* else try card.makeShot(size[0], size[1], is_small);
        errdefer if (!fits) shot.deinit();
        try card.shoot(&shot, &s.part, area, alone);
        shot.frame = frame;
        return shot;
    }

    // ── a picture ────────────────────────────────────────────────────────────────────────────

    /// Lists everything on the screen.
    pub fn collect(s: *Scene, v: *Server, list: *paint.List) Error!void {
        s.moving = false;
        list.clip = null;
        if (v.capture.on) {
            try v.capture.collect(v, list);
            return v.rest.collect(v, list);
        }
        try s.addWall(v, list);
        s.tidy();
        const drag = v.focus.drag;
        const carried: ?*Window = if (drag != null and drag.?.how == .move) drag.?.window else null;
        const drop = if (carried != null) drag.?.how.move.drop else null;
        try s.aimZone(v, drop);
        const windows = v.windows.items;
        // Under the window that is held, or that was let go just now.
        const top = carried orelse v.in_use;
        const zone_at = if (top) |w| std.mem.findScalar(*Window, windows, w) orelse windows.len else windows.len;
        const top_at = v.topAt();
        for (&s.panes) |*u| u.used = false;
        // They are the desktop themselves: glass of theirs shows what lies below it.
        s.desktop = 0;
        try s.addLayers(v, .background, list);
        s.desktop = list.items.items.len;
        try s.addLayers(v, .bottom, list);
        for (0..windows.len + 1) |i| {
            for (s.ghosts.items) |*g| if (g.layer == null and (g.level == i or (i == windows.len and g.level > i))) try s.addGhost(v, g, list);
            if (i == zone_at) try s.addZone(v, list);
            if (i == top_at) {
                try s.addHaze(v, .top, list);
                try s.addLayers(v, .top, list);
            }
            if (i == windows.len) break;
            const w = windows[i];
            if (!v.visible(w)) {
                // Nobody sees where it would be on its way, or how it follows a hand.
                if (w.dress.moving or w.dress.live != null) w.dress.rest();
                if (w.dress.under != null) w.dress.dropGlass(s.gpa);
                continue;
            }
            try s.addWindow(v, w, list);
            try s.addMenus(v, w, list);
        }
        for (v.loose.items) |w| if (w.shown) try w.collectOwn(list);
        try s.addHaze(v, .overlay, list);
        try s.addLayers(v, .overlay, list);
        for (&s.panes) |*u| if (!u.used) u.deinit(s.gpa);
        try s.addChooser(v, list);
        if (v.capture.going != null or v.capture.flash != null) try v.capture.collectRest(v, list);
        try v.rest.collect(v, list);
    }

    // ── for a picture of the screen (capture.zig) ────────────────────────────────────────────

    pub const Portrait = struct { place: Rect, shot: ?Shot, round: bool };

    /// The window alone as it is now, with its title bar and round corners but without a shadow. Null: there is
    /// nothing of it. Without a card there is no picture of it, only its place.
    pub fn portrait(s: *Scene, v: *Server, w: *Window) Error!?Portrait {
        const r = pixels(w.place(), v.screen.scale);
        if (r.empty()) return null;
        const plain = if (w.xwin) |x| x.plain() else false;
        const round = w.goal.mode == .normal and !plain;
        const card = v.screen.card orelse return .{ .place = r, .shot = null, .round = round };
        s.with_shade = false;
        defer s.with_shade = true;
        s.part.items.clearRetainingCapacity();
        try s.addStill(v, w, &s.part);
        var shot = card.makeShot(@intCast(r.width()), @intCast(r.height()), false) catch |err| return if (err == error.Refused) null else err;
        errdefer shot.deinit();
        try card.shoot(&shot, &s.part, r, true);
        return .{ .place = r, .shot = shot, .round = round };
    }

    /// One of the desktop's own parts, with its glass.
    pub fn addPart(s: *Scene, v: *Server, w: *Window, list: *paint.List) Error!void {
        s.desktop = list.items.items.len;
        try s.addWindow(v, w, list);
        try s.addMenus(v, w, list);
    }

    /// The same as one picture.
    pub fn picture(s: *Scene, v: *Server, w: *Window) Error!Shot {
        return s.take(v, w, v.screen.card.?, null, false, false);
    }

    /// The desktop's own parts of one level, and those that just closed.
    fn addLayers(s: *Scene, v: *Server, level: layer_mod.Level, list: *paint.List) Error!void {
        for (v.layers.items) |w| if (w.shown and w.layer.state.level == level) {
            try s.addWindow(v, w, list);
            try s.addMenus(v, w, list);
        };
        for (s.ghosts.items) |*g| if (g.layer == level) try s.addGhost(v, g, list);
    }

    fn addMenus(s: *Scene, v: *Server, w: *Window, list: *paint.List) Error!void {
        for (w.menus.items) |menu| if (menu.shown) {
            try s.lookBelow(v, menu, list);
            try s.addGlass(v, menu, list);
            try menu.collectOwn(list);
            try s.addMenus(v, menu, list);
        };
    }

    // ── glass and haze ───────────────────────────────────────────────────────────────────────

    /// Where a window's glass is, in pixels.
    fn glassAt(w: *const Window, r: Rect, scale: u32) Rect {
        const at = w.origin();
        return pixels(r.moved(at[0], at[1]), scale);
    }

    /// The glass of a window: as one of our programs wants it, or as every app gets it that asks for a blur.
    fn frostOf(s: *const Scene, w: *const Window) frost.Frost {
        const own = &w.surface.frost;
        if (!own.shape.empty() or w.surface.blur.empty()) return own.*;
        const size = w.surface.size() orelse return own.*;
        return .{
            .shape = w.surface.blur.bounds().intersect(.of(0, 0, size[0], size[1])),
            .glass = .{ .blur = s.style.glass.blur, .saturation = s.style.glass.saturation, .from = if (w.kind == .window) .desktop else .below },
        };
    }

    /// Makes what the glass of a window shows, if that changed. `list` has all that lies below it.
    fn lookBelow(s: *Scene, v: *Server, w: *Window, list: *paint.List) Error!void {
        const d = &w.dress;
        const f = &s.frostOf(w);
        const card = v.screen.card orelse return;
        const bounds = v.screen.painter.bounds();
        const area = glassAt(w, f.shape, list.scale).intersect(bounds);
        if (f.shape.empty() or area.empty()) return d.dropGlass(s.gpa);
        if (f.glass.from == .desktop and s.desktop > 0) {
            // Of a list only the beginning.
            var base = list.*;
            base.items.items.len = s.desktop;
            const free = for (&s.panes, 0..) |*u, i| {
                if (u.shot != null and std.meta.eql(u.glass, f.glass)) break i;
            } else for (&s.panes, 0..) |*u, i| {
                if (!u.used) break i;
            } else null;
            if (free) |i| {
                const u = &s.panes[i];
                u.used = true;
                if (!try s.soften(v, card, u, &base, bounds, &f.glass)) return d.dropGlass(s.gpa);
                if (d.under != null) d.dropGlass(s.gpa);
                d.pane = @intCast(i);
                return;
            }
        }
        d.pane = null;
        if (d.under == null) d.under = .{};
        if (!try s.soften(v, card, &d.under.?, list, area, &f.glass)) d.dropGlass(s.gpa);
    }

    /// Brings a soft picture of `area` up to date. False: the card can't.
    fn soften(s: *Scene, v: *Server, card: *Card, u: *Under, list: *const paint.List, area: Rect, glass: *const frost.Glass) Error!bool {
        const bounds = v.screen.painter.bounds();
        const blur = glass.blur * @as(f32, @floatFromInt(list.scale)) / 120;
        const all = frost.reach(area, blur, bounds);
        const have = if (u.shot) |*shot| shot.usable() and std.meta.eql(shot.area, area) else false;
        if (have and std.meta.eql(u.glass, glass.*) and u.seen.holds(list, all)) return true;
        const size = [2]u32{ @intCast(area.width()), @intCast(area.height()) };
        if (u.shot) |*shot| if (!shot.usable() or shot.width != size[0] or shot.height != size[1]) {
            shot.deinit();
            u.shot = null;
        };
        s.pour(v, card, u, list, area, all, blur, glass) catch |err| return if (err == error.Refused) false else err;
        try u.seen.note(s.gpa, list, all);
        u.glass = glass.*;
        try u.fresh.add(s.gpa, .of(0, 0, area.width(), area.height()));
        return true;
    }

    fn pour(_: *Scene, v: *Server, card: *Card, u: *Under, list: *const paint.List, area: Rect, all: Rect, blur: f32, glass: *const frost.Glass) Error!void {
        const kit = &card.kit;
        // Not right any more, whatever happens.
        u.seen.area = .{};
        if (u.shot == null) u.shot = try card.makeShot(@intCast(area.width()), @intCast(area.height()), false);
        const ground = try kit.ground(card, list, all, v.screen.painter.bounds(), v.screen.painter.background, frost.Kit.halvesFor(blur));
        defer kit.giveBack(card, ground.pot);
        const soft = try kit.soften(card, ground, blur);
        defer kit.giveBack(card, soft.pot);
        kit.pour(card, soft, &u.shot.?, area, glass);
    }

    fn addGlass(s: *Scene, v: *Server, w: *Window, list: *paint.List) Error!void {
        const d = &w.dress;
        const u = if (d.pane) |i| &s.panes[i] else if (d.under) |*u| u else return;
        const shot = if (u.shot) |*shot| shot else return;
        if (!shot.usable()) return;
        const f = s.frostOf(w);
        const own = w.surface.frost.shape;
        const first = d.key(v, .glass);
        const pieces: []const Rect = if (own.empty()) w.surface.blur.rects() else &.{own};
        for (pieces, 0..) |piece, i| {
            const r = glassAt(w, piece.intersect(f.shape), list.scale);
            const area = r.intersect(v.screen.painter.bounds()).intersect(shot.area);
            if (area.empty()) continue;
            try list.addShot(shot, .{
                .key = first + i,
                .rect = area,
                .source = .{ @floatFromInt(area.x0 - shot.area.x0), @floatFromInt(area.y0 - shot.area.y0), @floatFromInt(area.width()), @floatFromInt(area.height()) },
                .clip = if (own.empty()) list.clip else .of(r, f.radius * @as(f32, @floatFromInt(list.scale)) / 120, f.exponent),
                .solid = true,
                .fresh = &u.fresh,
            });
        }
    }

    /// The layer that wants haze: the highest, and of those the newest.
    fn hazing(v: *const Server) ?*Window {
        var i = v.layers.items.len;
        while (i > 0) {
            i -= 1;
            const w = v.layers.items[i];
            if (w.shown and w.surface.frost.haze != null and !w.surface.frost.shape.empty()) return w;
        }
        return null;
    }

    /// Everything so far out of focus, if a pop-up of this level wants that.
    fn addHaze(s: *Scene, v: *Server, level: layer_mod.Level, list: *paint.List) Error!void {
        const card = v.screen.card orelse return;
        const h = &s.haze;
        const per = @as(f32, @floatFromInt(list.scale)) / 120;
        if (hazing(v)) |w| {
            h.level = w.layer.state.level;
            if (h.level != level) return;
            h.how = w.surface.frost.haze.?;
            const at = w.origin();
            const to = floats(w.surface.frost.shape.moved(at[0], at[1]));
            // From one pop-up to the next it goes over.
            if (!h.on and done(h.seen, s.now) and h.seen.value(s.now) == 0) h.place.jump(to) else h.place.go(to, spring(170), s.now);
            h.on = true;
        } else {
            if (h.level != level) return;
            h.on = false;
        }
        h.seen.spring = spring(210);
        h.seen.to(if (h.on) 1 else 0, s.now) catch {};
        if (!s.style.motion.on) {
            h.seen.finish();
            for (&h.place.parts) |*t| t.finish();
        }
        const seen = std.math.clamp(h.seen.value(s.now), 0, 1);
        if (!done(h.seen, s.now) or !h.place.resting(s.now)) s.moving = true;
        if (seen == 0 and !h.on) return h.drop(s.gpa, card);
        s.drawHaze(v, card, list, per) catch |err| {
            if (err != error.Refused) return err;
            // It does without.
            return h.drop(s.gpa, card);
        };
        try list.addShot(&h.shot.?, .{ .key = s.key(v, .haze), .rect = v.screen.painter.bounds(), .opacity = seen, .solid = true, .fresh = &h.fresh });
    }

    fn drawHaze(s: *Scene, v: *Server, card: *Card, list: *const paint.List, per: f32) Error!void {
        const h = &s.haze;
        const kit = &card.kit;
        const bounds = v.screen.painter.bounds();
        const r = h.place.at(s.now);
        const how: frost.Kit.Fog = .{ .place = .{ r[0] * per, r[1] * per, r[2] * per, r[3] * per }, .reach = h.how.reach * per, .blur = h.how.blur * per, .color = h.how.color };
        const same = h.shot != null and h.shot.?.usable() and h.below.holds(list, bounds);
        if (same and std.meta.eql(h.made, how)) return;
        if (!same) h.giveBack(card);
        errdefer h.giveBack(card);
        if (h.shot) |*shot| if (!shot.usable()) {
            shot.deinit();
            h.shot = null;
        };
        if (h.shot == null) h.shot = try card.makeShot(@intCast(bounds.width()), @intCast(bounds.height()), false);
        if (h.ground == null) {
            h.below.area = .{};
            h.ground = try kit.ground(card, list, bounds, bounds, v.screen.painter.background, 0);
            try h.below.note(s.gpa, list, bounds);
        }
        h.made = null;
        try kit.fog(card, h.ground.?, &h.shot.?, &how);
        h.made = how;
        try h.fresh.add(s.gpa, bounds);
        // At its place it needs only the result.
        if (h.place.resting(s.now)) h.giveBack(card);
    }

    /// Shots whose windows never drew another picture, and ghosts that are gone.
    fn tidy(s: *Scene) void {
        var i: usize = 0;
        while (i < s.ghosts.items.len) {
            const g = &s.ghosts.items[i];
            if (g.shot.usable() and !done(g.left, s.now)) {
                i += 1;
                continue;
            }
            g.shot.deinit();
            _ = s.ghosts.orderedRemove(i);
        }
    }

    /// The picture was drawn, so nothing in it is new any more.
    pub fn drawn(s: *Scene, v: *Server) void {
        if (s.moving) v.changed();
        v.capture.drawn();
        for ([_]*?Plate{ &s.wall.plate, &s.wall.old, &s.cool, &s.idle, &s.chooser, &s.shades[0], &s.shades[1] }) |at| {
            if (at.*) |*plate| plate.fresh.clear();
        }
        for (v.windows.items) |w| if (w.dress.bar) |*plate| plate.fresh.clear();
        for ([_][]const *Window{ v.windows.items, v.layers.items }) |list| for (list) |w| glassDrawn(w);
        for (&s.panes) |*u| u.fresh.clear();
        s.haze.fresh.clear();
        if (v.screen.card) |card| if (card.kit.idle()) {
            s.spare_at = @min(s.spare_at orelse s.now + patience, s.now + patience);
        };
        // The card has the desktop now. It is as large as the screen, and needed again only if the
        // card crashes.
        const w = if (s.wall.plate) |*at| &at.picture else return;
        const card = v.screen.card orelse return;
        if (w.pixels.len > 0) if (w.copy) |c| if (c.texture.generation == card.generation and c.texture.id != 0) {
            w.total.* -= w.pixels.len;
            s.gpa.free(w.pixels);
            w.pixels = &.{};
        };
    }

    fn glassDrawn(w: *Window) void {
        if (w.dress.under) |*u| u.fresh.clear();
        for (w.menus.items) |menu| glassDrawn(menu);
    }

    fn addWall(s: *Scene, v: *Server, list: *paint.List) Error!void {
        if (!s.with_wall) return;
        const w = v.screen.width;
        const h = v.screen.height;
        const wall = &s.wall;
        try wall.settle(&s.wants, &s.pen.total, w, h, v.screen.card, s.lively(v) != null, s.now);
        const keys = [2]u64{ s.key(v, .wall), s.key(v, .wall_too) };
        const all: Rect = .of(0, 0, @intCast(w), @intCast(h));
        var seen: f32 = 1;
        if (wall.old) |*old| {
            try list.addPlate(old, .{ .key = keys[1 - wall.turn], .rect = all });
            seen = std.math.clamp(wall.seen.value(s.now), 0, 1);
            s.moving = true;
        }
        try list.addPlate(&wall.plate.?, .{ .key = keys[wall.turn], .rect = all, .opacity = seen });
    }

    /// A window as it is, wherever it moves: its shadow, its title bar, itself.
    fn addStill(s: *Scene, v: *Server, w: *Window, list: *paint.List) Error!void {
        defer list.clip = null;
        const d = &w.dress;
        const high = w.bar();
        if (high == 0) {
            // All windows have the same shadow and the same corners, whatever the app draws around itself. And what
            // it draws there may be for another size than its page has, while it is pulled.
            const r = pixels(w.place(), list.scale);
            const plain = if (w.xwin) |x| x.plain() else false;
            if (w.kind != .window or plain or w.goal.mode == .fullscreen or r.empty() or @max(r.width(), r.height()) > 1 << 14) {
                try s.addGlass(v, w, list);
                return w.collectOwn(list);
            }
            const free = w.goal.mode == .normal;
            if (free) try s.addShade(v, w, r, list);
            // At the edge of the screen an app may still draw a line or a shadow around itself.
            if (free or !s.meets(v, w).all()) list.clip = .of(r, if (free) s.style.corner.radius * @as(f32, @floatFromInt(list.scale)) / 120 else 0, s.style.corner.exponent);
            try s.addGlass(v, w, list);
            try w.collectOwn(list);
            return if (!free) s.addEdges(v, w, r, list);
        }
        const r = pixels(w.place(), list.scale);
        if (r.width() < 1 or r.width() > 1 << 14 or r.height() < 1) return w.collectOwn(list);
        const round = w.goal.mode == .normal;
        const radius = if (round) s.style.corner.radius * @as(f32, @floatFromInt(list.scale)) / 120 else 0;
        const clip: ?paint.Clip = if (round) .of(r, radius, s.style.corner.exponent) else null;
        if (round) try s.addShade(v, w, r, list);

        const u = w.place();
        const top = pixels(.of(u.x0, u.y0, u.width(), high), list.scale);
        try s.drawBar(v, w, top, list.scale);
        try list.addPlate(&d.bar.?, .{ .key = d.key(v, .bar), .rect = top, .clip = clip });
        list.clip = clip;
        try s.addGlass(v, w, list);
        try w.collectOwn(list);
        if (!round) try s.addEdges(v, w, r, list);
    }

    /// The sides where a window lies at the edge of what the panel leaves free.
    fn meets(_: *const Scene, v: *const Server, w: *const Window) Edges {
        const r = w.place();
        const all = v.work();
        return .{ .left = r.x0 <= all.x0, .top = r.y0 <= all.y0, .right = r.x1 >= all.x1, .bottom = r.y1 >= all.y1 };
    }

    /// Whether it is the one in use, from 0 to 1: from one window to the next it goes over.
    fn use(s: *Scene, w: *Window) f32 {
        const t = &w.dress.use;
        t.spring = spring(s.style.motion.open);
        t.to(if (w.active) 1 else 0, s.now) catch {};
        if (!s.style.motion.on) t.finish();
        if (!done(t.*, s.now)) s.moving = true;
        return std.math.clamp(t.value(s.now), 0, 1);
    }

    /// The line of a window that lies at an edge of the screen: only at its other sides, and in the window, because
    /// the next one begins right there.
    fn addEdges(s: *Scene, v: *Server, w: *Window, r: Rect, list: *paint.List) Error!void {
        if (!s.with_shade or !s.style.shadow.line) return;
        const at = s.meets(v, w);
        if (at.all() or r.empty()) return;
        try s.mixDots();
        const thin = @max(1, @divFloor(list.scale, 120));
        const px: i32 = @intCast(thin);
        const top = if (at.top) r.y0 else r.y0 + px;
        const bottom = if (at.bottom) r.y1 else r.y1 - px;
        const lines = [4]?Rect{
            if (at.left) null else .{ .x0 = r.x0, .y0 = top, .x1 = r.x0 + px, .y1 = bottom },
            if (at.right) null else .{ .x0 = r.x1 - px, .y0 = top, .x1 = r.x1, .y1 = bottom },
            if (at.top) null else .{ .x0 = r.x0, .y0 = r.y0, .x1 = r.x1, .y1 = r.y0 + px },
            if (at.bottom) null else .{ .x0 = r.x0, .y0 = r.y1 - px, .x1 = r.x1, .y1 = r.y1 },
        };
        const k = s.use(w);
        const first = w.dress.key(v, .edge);
        for (lines, 0..) |line, i| for ([_]*Plate{ &s.idle.?, &s.cool.? }, [_]bool{ false, true }, [_]f32{ 1 - k, k }, 0..) |dot, active, much, j| {
            try list.addPlate(dot, .{ .key = first + 2 * i + j, .rect = (line orelse continue).intersect(r), .opacity = much * trim.Pen.edge(&s.style, active).a });
        };
    }

    fn drawBar(s: *Scene, v: *Server, w: *Window, at: Rect, scale: u32) Error!void {
        const d = &w.dress;
        var is: trim.Bar = .{
            .size = .{ @intCast(at.width()), @intCast(@max(1, at.height())) },
            .width = w.place().width(),
            .title = std.hash.Wyhash.hash(0, w.title),
            .active = w.active,
            .can_grow = w.resizable(),
            .full = w.want.maximized,
            .style = s.version,
        };
        const hot: ?trim.Button = if (v.focus.ours) |o| if (o.window == w and o.part == .button) o.part.button else null else null;
        if (v.focus.pressing) |q| if (q.window == w and q.button == hot) {
            is.pressed = hot;
        };
        for (&d.lit, &is.lit, 0..) |*t, *lit, i| {
            t.spring = spring(120);
            t.to(if (hot != null and @backingInt(hot.?) == i) 1 else 0, s.now) catch {};
            if (!s.style.motion.on) t.finish();
            if (!done(t.*, s.now)) s.moving = true;
            lit.* = std.math.clamp(t.value(s.now), 0, 1);
        }
        if (d.bar != null and std.meta.eql(d.bar_is, is)) return;
        try s.pen.bar(&d.bar, &is, w.title, &s.style, scale);
        d.bar_is = is;
    }

    /// The shadow and the line around a window, as one that is in use has them or as one that isn't, or both of them
    /// for the moment it changes.
    fn addShade(s: *Scene, v: *Server, w: *Window, r: Rect, list: *paint.List) Error!void {
        if (!s.with_shade or (s.style.shadow.strength == 0 and !s.style.shadow.line)) return;
        const k = s.use(w);
        if (k < 1) try s.addShadeOf(v, &w.dress, r, false, 1 - k, list);
        if (k > 0) try s.addShadeOf(v, &w.dress, r, true, k, list);
    }

    /// Its picture's four corners as they are, and the edges between them stretched.
    fn addShadeOf(s: *Scene, v: *Server, d: *Dress, r: Rect, active: bool, much: f32, list: *paint.List) Error!void {
        const which: usize = @intFromBool(active);
        if (s.shades[which] == null or s.shades_are[which] != s.version) {
            try s.pen.shade(&s.shades[which], active, &s.style, list.scale);
            s.shades_are[which] = s.version;
        }
        const plate = &s.shades[which].?;
        const m: trim.Shade = .of(&s.style, list.scale);
        const side = m.side();
        // A small window has no room for whole corners.
        const left = @min(m.in, @divFloor(r.width(), 2));
        const right = @min(m.in, r.width() - left);
        const upper = @min(m.in, @divFloor(r.height(), 2));
        const lower = @min(m.in, r.height() - upper);
        const Span = struct { at: i32, len: i32, from: i32, of: i32 };
        const across = [3]Span{
            .{ .at = r.x0 - m.out, .len = m.out + left, .from = 0, .of = m.out + left },
            .{ .at = r.x0 + left, .len = r.width() - left - right, .from = m.out + m.in, .of = 1 },
            .{ .at = r.x1 - right, .len = m.out + right, .from = side - m.out - right, .of = m.out + right },
        };
        const down = [3]Span{
            .{ .at = r.y0 - m.out, .len = m.out + upper, .from = 0, .of = m.out + upper },
            .{ .at = r.y0 + upper, .len = r.height() - upper - lower, .from = m.out + m.in, .of = 1 },
            .{ .at = r.y1 - lower, .len = m.out + lower, .from = side - m.out - lower, .of = m.out + lower },
        };
        const first = d.key(v, .shade) + 8 * which;
        for (down, 0..) |y, j| for (across, 0..) |x, i| {
            if (x.len <= 0 or y.len <= 0 or (i == 1 and j == 1)) continue;
            var a = x;
            var b = y;
            // Beside the window only: under it there is nothing.
            if (i == 1) if (j == 0) {
                b.len = m.out;
                b.of = m.out;
            } else {
                b.at += lower;
                b.from += lower;
                b.len = m.out;
                b.of = m.out;
            };
            if (j == 1) if (i == 0) {
                a.len = m.out;
                a.of = m.out;
            } else {
                a.at += right;
                a.from += right;
                a.len = m.out;
                a.of = m.out;
            };
            const n = j * 3 + i;
            try list.addPlate(plate, .{
                // Eight of them; the middle one is left out.
                .key = first + (if (n > 4) n - 1 else n),
                .rect = .of(a.at, b.at, a.len, b.len),
                .source = .{ @floatFromInt(a.from), @floatFromInt(b.from), @floatFromInt(a.of), @floatFromInt(b.of) },
                .opacity = much,
            });
        };
    }

    fn addWindow(s: *Scene, v: *Server, w: *Window, list: *paint.List) Error!void {
        const d = &w.dress;
        const card = s.lively(v);
        try s.lookBelow(v, w, list);
        if (d.swap != null) if (card) |c| {
            if (try s.addSwap(v, w, c, list)) return;
        } else d.rest();
        if (d.moving) {
            // Pulled at, it is where the hand is.
            if (card == null or v.focus.pulls(w)) d.rest() else {
                const to = floats(w.place());
                // Carried, it stays under the hand while its size changes.
                if (v.focus.carries(w)) d.place.shift(.{ to[0] - d.place.parts[0].target, to[1] - d.place.parts[1].target });
                d.place.go(to, d.place.parts[0].spring, s.now);
                if (d.place.resting(s.now) and done(d.seen, s.now) and done(d.mix, s.now)) d.rest() else if (try s.addMoving(v, w, card.?, list)) return;
            }
        } else if (d.old != null and !d.kept and w.surface.news()) if (card) |c| {
            // It still draws in its old size: a film would jump back otherwise.
            if (s.take(v, w, c, &d.old.?, false, false)) |shot| {
                if (d.old.?.texture.id != shot.texture.id) d.old.?.deinit();
                d.old = shot;
            } else |err| if (err == error.Lost) return err;
        };
        if (!d.moving) if (d.live) |*live| {
            live.deinit();
            d.live = null;
        };
        return s.addStill(v, w, list);
    }

    /// False: it is done.
    fn addSwap(s: *Scene, v: *Server, w: *Window, card: *Card, list: *paint.List) Error!bool {
        const d = &w.dress;
        const x = &d.swap.?;
        const old = if (d.old) |*it| it else {
            d.rest();
            return false;
        };
        if (!x.open and x.due(s.now)) {
            x.open = true;
            d.mix.spring = spring(s.style.motion.move);
            d.mix.to(1, s.now) catch {};
        }
        if (x.open and done(d.mix, s.now)) {
            d.rest();
            return false;
        }
        s.moving = true;
        const was: paint.List.Own = .{ .key = d.key(v, .old), .pose = pose(old, floats(d.old_place), list.scale) };
        const shot = s.take(v, w, card, if (d.live) |*at| at else null, false, false) catch |err| {
            if (err == error.Lost) return err;
            d.rest();
            return false;
        };
        if (d.live) |*at| if (at.texture.id != shot.texture.id) at.deinit();
        d.live = shot;
        const mix = std.math.clamp(d.mix.value(s.now), 0, 1);
        var now: paint.List.Own = .{ .key = d.key(v, .live), .pose = pose(&d.live.?, floats(w.place()), list.scale) };
        // The larger one of the two is above, and only that one fades: so nothing shines through both.
        if (w.goal.mode == .fullscreen) {
            now.opacity = mix;
            try list.addShot(old, was);
            try list.addShot(&d.live.?, now);
        } else {
            try list.addShot(&d.live.?, now);
            var over = was;
            over.opacity = 1 - mix;
            try list.addShot(old, over);
        }
        return true;
    }

    /// False: the card can't, so it is drawn at its place.
    fn addMoving(s: *Scene, v: *Server, w: *Window, card: *Card, list: *paint.List) Error!bool {
        const d = &w.dress;
        const old: ?*Shot = if (d.live) |*at| at else null;
        const shot = s.take(v, w, card, old, false, false) catch |err| switch (err) {
            error.Lost => return err,
            else => {
                d.rest();
                return false;
            },
        };
        if (d.live) |*at| if (at.texture.id != shot.texture.id) at.deinit();
        d.live = shot;
        s.moving = true;
        const at = d.place.at(s.now);
        const seen = std.math.clamp(d.seen.value(s.now), 0, 1);
        const mix = std.math.clamp(d.mix.value(s.now), 0, 1);
        try list.addShot(&d.live.?, .{ .key = d.key(v, .live), .pose = pose(&d.live.?, at, list.scale), .opacity = seen });
        if (d.old) |*before_| if (mix < 1) try list.addShot(before_, .{ .key = d.key(v, .old), .pose = pose(before_, at, list.scale), .opacity = seen * (1 - mix) });
        return true;
    }

    /// Where a shot goes so that the window in it is at `at`, given in units.
    fn pose(shot: *const Shot, at: [4]f32, scale: u32) [4]f32 {
        const per = @as(f32, @floatFromInt(scale)) / 120;
        const f = floats(shot.frame);
        const a = floats(shot.area);
        const x = at[2] * per / f[2];
        const y = at[3] * per / f[3];
        return .{ at[0] * per - (f[0] - a[0]) * x, at[1] * per - (f[1] - a[1]) * y, a[2] * x, a[3] * y };
    }

    fn addGhost(s: *Scene, v: *Server, g: *Ghost, list: *paint.List) Error!void {
        s.moving = true;
        if (g.desk != v.desk and g.layer == null) return;
        const left = std.math.clamp(g.left.value(s.now), 0, 1);
        if (g.layer != null) {
            var spot = g.from;
            for (&spot, g.to) |*a, b| a.* = b + (a.* - b) * left;
            return list.addShot(&g.shot, .{ .key = g.key, .pose = pose(&g.shot, spot, list.scale), .opacity = left });
        }
        var at = about(g.from, small + (1 - small) * left);
        at[1] += g.down * (1 - left);
        try list.addShot(&g.shot, .{ .key = g.key, .pose = pose(&g.shot, at, list.scale), .opacity = left });
    }

    // ── where the window in the hand will go ─────────────────────────────────────────────────

    /// The colours that lines and panes are made of.
    fn mixDots(s: *Scene) Error!void {
        if (s.dots_are == s.version) return;
        try s.pen.dot(&s.cool, s.style.colors().cool);
        try s.pen.dot(&s.idle, if (s.style.look == .night) s.style.colors().hair else 0);
        s.dots_are = s.version;
    }

    fn aimZone(s: *Scene, v: *Server, drop: ?arrange.Drop) Error!void {
        try s.mixDots();
        const moves = s.style.motion.on;
        s.zone_seen.spring = spring(s.style.motion.open);
        if (drop) |to| {
            const area = v.work();
            const r = switch (to) {
                .maximize => area,
                .tile => |tile| arrange.zone(tile, area, v.splits[v.desk]),
            };
            // A little inside, so that all of its edge is seen.
            const place = floats(.{ .x0 = r.x0 + 6, .y0 = r.y0 + 6, .x1 = r.x1 - 6, .y1 = r.y1 - 6 });
            if (!s.zone_on and done(s.zone_seen, s.now)) s.zone.jump(about(place, 0.92));
            s.zone.go(place, spring(s.style.motion.move), s.now);
        }
        s.zone_on = drop != null;
        s.zone_seen.to(if (s.zone_on) 1 else 0, s.now) catch {};
        if (!moves) {
            s.zone_seen.finish();
            for (&s.zone.parts) |*t| t.finish();
        }
    }

    fn addZone(s: *Scene, v: *Server, list: *paint.List) Error!void {
        if (!done(s.zone_seen, s.now)) s.moving = true;
        const seen = std.math.clamp(s.zone_seen.value(s.now), 0, 1);
        if (seen == 0) return;
        if (!s.zone.resting(s.now)) s.moving = true;
        try s.addPane(list, s.zone.at(s.now), s.style.corner.radius, 1.5, .{ s.key(v, .zone), s.key(v, .zone_edge) }, .{ 0.16 * seen, 0.85 * seen });
    }

    /// A see-through pane with an edge, in the cool colour.
    fn addPane(s: *Scene, list: *paint.List, at: [4]f32, radius: f32, edge: f32, keys: [2]u64, much: [2]f32) Error!void {
        const per = @as(f32, @floatFromInt(list.scale)) / 120;
        const p = [4]f32{ at[0] * per, at[1] * per, at[2] * per, at[3] * per };
        for (keys, much, [_]f32{ 0, @max(1, edge * per) }) |k, opacity, ring| try list.addPlate(&s.cool.?, .{
            .key = k,
            .pose = p,
            .clip = .{ .x0 = p[0], .y0 = p[1], .x1 = p[0] + p[2], .y1 = p[1] + p[3], .radius = radius * per, .exponent = s.style.corner.exponent, .ring = ring },
            .opacity = opacity,
        });
    }

    // ── the windows to choose from ───────────────────────────────────────────────────────────

    fn addChooser(s: *Scene, v: *Server, list: *paint.List) Error!void {
        const walk = v.focus.choosing() orelse return s.dropFaces();
        const windows = walk.windows[0..walk.count];
        var sizes: [trim.Cards.most][2]i32 = undefined;
        var titles: [trim.Cards.most][]const u8 = undefined;
        var hash: std.hash.Wyhash = .init(s.version);
        for (windows, sizes[0..windows.len], titles[0..windows.len]) |w, *size, *title| {
            const r = w.place();
            size.* = .{ r.width(), r.height() };
            title.* = if (w.title.len > 0) w.title else if (w.app_id.len > 0) w.app_id else "Window";
            hash.update(std.mem.asBytes(size));
            hash.update(std.mem.asBytes(&title.len));
            hash.update(title.*);
        }
        const is = hash.final() | 1;
        if (s.chooser == null or s.chooser_is != is) {
            s.cards = .of(sizes[0..windows.len], v.work());
            try s.pen.chooser(&s.chooser, &s.cards, titles[0..windows.len], &s.style, list.scale);
            s.chooser_is = is;
        }
        const panel = s.cards.panel;
        const room = trim.Cards.room;
        const corner = pixels(.of(panel.x0 - room, panel.y0 - room, 0, 0), list.scale);
        const plate = &s.chooser.?;
        try list.addPlate(plate, .{ .key = s.key(v, .chooser), .rect = .of(corner.x0, corner.y0, @intCast(plate.picture.width), @intCast(plate.picture.height)) });

        // Under the picture of the one it would be now.
        const card = floats(s.cards.at[walk.at].moved(panel.x0, panel.y0));
        if (!s.mark_on) s.mark.jump(card);
        s.mark.go(card, spring(160), s.now);
        s.mark_on = true;
        if (!s.style.motion.on) for (&s.mark.parts) |*t| t.finish();
        if (!s.mark.resting(s.now)) s.moving = true;
        const radius = s.style.corner.radius;
        try s.addPane(list, s.mark.at(s.now), radius, 1, .{ s.key(v, .mark), s.key(v, .mark_edge) }, .{ 0.18, 0.55 });
        try s.addFaces(v, windows, list);
    }

    fn addFaces(s: *Scene, v: *Server, windows: []const *Window, list: *paint.List) Error!void {
        const gpu = v.screen.card orelse return;
        for (windows) |w| {
            const have: ?*Face = for (s.faces.items) |*f| {
                if (f.window == w) break f;
            } else null;
            // Again when it drew something, for a film in it goes on.
            if (have == null or !have.?.shot.usable() or w.surface.news()) {
                const shot = s.take(v, w, gpu, if (have) |f| &f.shot else null, true, false) catch |err| {
                    if (err == error.Lost) return err;
                    continue;
                };
                if (have) |f| {
                    if (f.shot.texture.id != shot.texture.id) f.shot.deinit();
                    f.shot = shot;
                } else s.faces.append(s.gpa, .{ .window = w, .shot = shot, .key = v.nextKey() }) catch |err| {
                    var lost = shot;
                    lost.deinit();
                    return err;
                };
            }
        }
        const per = @as(f32, @floatFromInt(list.scale)) / 120;
        for (windows, 0..) |w, i| for (s.faces.items) |*f| if (f.window == w) {
            const box = floats(s.cards.picture(i).moved(s.cards.panel.x0, s.cards.panel.y0));
            const size = floats(f.shot.frame);
            const fit = @min(box[2] * per / size[2], box[3] * per / size[3]);
            const wide = size[2] * fit;
            const high = size[3] * fit;
            const x = @round(box[0] * per + (box[2] * per - wide) / 2);
            const y = @round(box[1] * per + (box[3] * per - high) / 2);
            try list.addShot(&f.shot, .{
                .key = f.key,
                .pose = .{ x, y, wide, high },
                .clip = .{ .x0 = x, .y0 = y, .x1 = x + wide, .y1 = y + high, .radius = @max(2, s.style.corner.radius - trim.Cards.edge) * per, .exponent = s.style.corner.exponent },
            });
        };
    }

    /// The window ends, or its picture does.
    pub fn forget(s: *Scene, w: *Window) void {
        for (s.faces.items, 0..) |*f, i| if (f.window == w) {
            f.shot.deinit();
            _ = s.faces.orderedRemove(i);
            return;
        };
    }
};

/// A rectangle of units in pixels, each edge on its nearest one.
fn pixels(r: Rect, scale: u32) Rect {
    return .{ .x0 = toPixels(r.x0, scale), .y0 = toPixels(r.y0, scale), .x1 = toPixels(r.x1, scale), .y1 = toPixels(r.y1, scale) };
}
