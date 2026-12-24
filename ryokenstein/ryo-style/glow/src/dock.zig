//! The dock: the ring that opens all apps, and the apps, at the lower edge of the screen. It stays there,
//! slides away while a window needs its place, or hides; the mouse at the edge brings it back. Icons grow
//! under the mouse, and the point under the mouse never moves: everything else gives way to both sides of
//! it, so what somebody aims at stays what they hit.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const look = @import("look.zig");
const hold = @import("hold.zig");
const bar_mod = @import("bar.zig");
const app_mod = @import("app.zig");
const Icons = @import("pictures").icons.Icons;

const App = app_mod.App;
const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const Track = zui.motion.Track;
const Image = zui.draw.canvas.Image;
const ms = std.time.ns_per_ms;

/// Between its edge and the cells, and how round it is.
const pad = 6;
pub const round = 14;
/// Above and below the icons.
const air = 12;
const cell_least = 28;
/// So long it waits when the mouse is gone, and so long it is shown when somebody changes its size.
const linger = 260 * ms;
const parade = 1400 * ms;
/// The wave reaches so many cells to each side.
const wave = 2.6;
/// Sliding away takes so much longer than other things.
const slide = 1.46;
/// Its shadow, above it.
const shadow = 24;

/// What the design makes of the choices, the number of apps and the screen.
pub const Shape = struct {
    icon: f32,
    cell: f32,
    high: f32,
    x: f32,
    w: f32,
    /// So many apps have room.
    fit: usize,

    pub fn of(app: *const App, count: usize) Shape {
        const size: f32 = @floatFromInt(app.choices().panel.dock.size);
        const wide = app.screen[0] - 32;
        const n: f32 = @floatFromInt(count + 1);
        const cell = @floor(std.math.clamp(@floor(wide / n), cell_least, size + 12) / 2) * 2;
        const icon = @min(size, cell - 8);
        const room = @min(count, @as(usize, @intFromFloat(@max(0, @floor(wide / cell) - 1))));
        const w = @as(f32, @floatFromInt(room + 1)) * cell + 2 * pad;
        return .{ .icon = icon, .cell = cell, .high = icon + 2 * air, .x = @round((app.screen[0] - w) / 2), .w = w, .fit = room };
    }

    /// From here up nothing of it is, once it is there.
    pub fn top(s: *const Shape) f32 {
        return s.high + look.gap;
    }
    /// How strong the wave can get: the dock never gets wider than the screen.
    fn strongest(s: *const Shape, app: *const App) f32 {
        const wish = @as(f32, @floatFromInt(app.choices().panel.dock.grow)) / 100;
        return @max(0, @min(wish, (app.screen[0] - s.w - 12) / (wave * s.cell)));
    }
    /// The surface is so high: with what icons grow.
    fn surface(s: *const Shape, app: *const App) f32 {
        return @ceil(s.top() + @max(shadow, s.icon * s.strongest(app) + 2));
    }
};

pub const Dock = struct {
    shape: Shape = .{ .icon = 40, .cell = 52, .high = 64, .x = 0, .w = 64, .fit = 0 },
    /// 0: it is there. 1: under the edge of the screen, where it begins.
    away: Track = .{ .target = 1 },
    /// It should be there.
    here: bool = false,
    /// The mouse called it, and then went away.
    called: bool = false,
    late: ?u64 = null,
    parade: u64 = 0,
    size: ?[2]u8 = null,
    x: Track = .{},
    w: Track = .{},
    drawn: bool = false,
    solid: Track = .{},
    /// Where the mouse is on the screen, while it is on the dock.
    mouse: ?[2]f32 = null,
    /// How strong the wave is, and where its middle is.
    k: Track = .{},
    at: f32 = 0,
    /// Goes up when only the dock looks different.
    version: u64 = 0,
    pots: std.AutoHashMapUnmanaged(u64, Pot) = .empty,

    pub fn deinit(d: *Dock, gpa: std.mem.Allocator) void {
        var it = d.pots.valueIterator();
        while (it.next()) |p| gpa.free(p.pixels);
        d.pots.deinit(gpa);
    }

    fn rest(d: *Dock, gpa: std.mem.Allocator) void {
        if (d.pots.count() < 2) return;
        var it = d.pots.iterator();
        while (it.next()) |p| if (p.key_ptr.* != ring_key) gpa.free(p.value_ptr.pixels);
        const ring_pot = d.pots.get(ring_key);
        d.pots.clearRetainingCapacity();
        if (ring_pot) |p| d.pots.putAssumeCapacity(ring_key, p);
    }

    /// One turn: whether it should be there now. Gives back when to look again.
    pub fn step(d: *Dock, app: *App) ?u64 {
        if (!app.docked()) {
            const none: Dock = .{};
            d.here = false;
            d.away = none.away;
            d.drawn = false;
            d.mouse = null;
            d.called = false;
            d.late = null;
            app.desk.tellDock(.{});
            return null;
        }
        const c = &app.choices().panel.dock;
        const now = app.time;
        const s = &d.shape;
        s.* = .of(app, app.bar.count(app));
        if (d.size == null or !std.meta.eql(d.size.?, .{ c.size, c.grow })) {
            // Not when the panel starts.
            if (d.size != null) d.parade = now + parade;
            d.size = .{ c.size, c.grow };
        }
        app.desk.tellDock(.{
            .x = @intFromFloat(s.x - 4),
            .width = @intFromFloat(s.w + 8),
            .height = @intFromFloat(s.top()),
            .reach = @intFromFloat(@ceil(s.top() + look.gap + s.icon * s.strongest(app))),
            .keep = if (c.show == .hidden) 0 else @intFromFloat(s.top() + look.gap),
        });
        // Only the edge calls it; once it is there, being on it is enough.
        if (app.desk.near() or d.here and d.mouse != null) {
            d.called = true;
            d.late = null;
        } else if (d.called) {
            if (d.late == null) d.late = now + linger;
            if (now >= d.late.?) {
                d.called = false;
                d.late = null;
            }
        }
        const wanted = d.called or now < d.parade or app.held != null or app.open == .launcher or d.menu(app);
        const free = switch (c.show) {
            .always => true,
            .adaptive => app.desk.dockFree(),
            .hidden => app.desk.dockAlone(),
        };
        if (d.here != (free or wanted)) {
            d.here = !d.here;
            d.version += 1;
        }
        if (now < d.parade) return if (d.late) |l| @min(l, d.parade) else d.parade;
        return d.late;
    }

    /// So far a menu stands above the screen's edge, without the gap: above icons that have grown.
    pub fn head(d: *const Dock) f32 {
        return @round(d.shape.top() + d.shape.icon * @as(f32, @floatCast(d.k.target)));
    }

    /// Its menu is open.
    pub fn menu(_: *const Dock, app: *const App) bool {
        return if (app.menu) |*m| m.dock else false;
    }

    /// Something of it can be seen.
    pub fn seen(d: *const Dock, app: *const App) bool {
        return app.docked() and (d.here or d.away.value(app.time) < 1);
    }

    pub fn high(d: *const Dock, app: *const App) f32 {
        return d.shape.surface(app);
    }
    /// It keeps its place from windows that fill the screen too.
    pub fn zone(d: *const Dock, app: *const App) i32 {
        return if (app.choices().panel.dock.show == .always) @intFromFloat(d.shape.top() + look.gap) else -1;
    }

    /// The mouse is there now, on the screen; null: not on the dock.
    pub fn point(d: *Dock, at: ?[2]f32) void {
        if (std.meta.eql(d.mouse, at)) return;
        d.mouse = at;
        d.version += 1;
    }

    /// How strong the wave should be.
    fn strength(d: *Dock, app: *const App) f32 {
        if (!d.here or app.held != null or app.open == .launcher) return 0;
        // Under a menu it stays as it is, wherever the mouse goes: the menu belongs to an icon.
        if (d.menu(app)) return @floatCast(d.k.target);
        const m = d.mouse orelse return 0;
        if (m[0] < d.x.target or m[0] >= d.x.target + d.w.target or m[1] < d.top(app)) return 0;
        d.at = m[0];
        return d.shape.strongest(app);
    }
    /// The highest place that belongs to it, on the screen.
    fn top(d: *const Dock, app: *const App) f32 {
        const more = if (d.k.target > 0) d.shape.icon * @as(f32, @floatCast(d.k.target)) else 0;
        return app.screen[1] - d.shape.top() - more;
    }

    /// Where something at `x` goes: the wave moves it away from the mouse.
    fn push(d: *const Dock, x: f32, k: f32) f32 {
        const reach = wave * d.shape.cell;
        const u = @min(1, @abs(x - d.at) / reach);
        return std.math.sign(x - d.at) * k * reach * (u / 2 + @sin(std.math.pi * u) / (2 * std.math.pi));
    }
    /// How much larger it gets there.
    fn scale(d: *const Dock, x: f32, k: f32) f32 {
        const u = @min(1, @abs(x - d.at) / (wave * d.shape.cell));
        const c = @cos(std.math.pi / 2.0 * u);
        return 1 + k * c * c;
    }

    /// The part the mouse is on, and the ground, on its surface.
    pub fn parts(d: *const Dock, app: *const App) [2]Rect {
        const k = d.k.value(app.time);
        const whole = d.high(app);
        const ground = d.groundAt(whole, k, app.time);
        const y = @max(0, d.top(app) - (app.screen[1] - whole));
        return .{ if (d.here) .{ .x = ground.x, .y = y, .w = ground.w, .h = whole - y } else .{ .x = 0, .y = 0, .w = 0, .h = 0 }, ground };
    }
    fn groundAt(d: *const Dock, whole: f32, k: f32, now: u64) Rect {
        const x = d.x.value(now);
        const far = x + d.w.value(now);
        const from = @round(x + if (k > 0) d.push(x, k) else 0);
        const to = @round(far + if (k > 0) d.push(far, k) else 0);
        const down = @round((d.shape.top() + look.gap) * d.away.value(now));
        return .{ .x = from, .y = whole - d.shape.top() + down, .w = to - from, .h = d.shape.high };
    }

    /// The app at `x`.
    pub fn over(d: *const Dock, app: *const App, x: f32) ?[]const u8 {
        // The wave doesn't move what is under the mouse.
        _ = d;
        return app.bar.at(x);
    }

    /// An app in the hand is over it.
    pub fn under(d: *const Dock, app: *const App, at: [2]f32) bool {
        const c = d.shape.cell;
        return at[1] >= app.screen[1] - d.shape.top() - look.gap and at[0] >= d.shape.x - c and at[0] < d.shape.x + d.shape.w + c;
    }
};

pub fn view(ui: *Ui, app: *App) void {
    const d = &app.dock;
    const b = &app.bar;
    const p = &app.pal;
    const all: [2]f32 = .{ @floatFromInt(ui.info.size[0]), @floatFromInt(ui.info.size[1]) };
    ui.column(.{});
    defer ui.end();
    _ = ui.place(all[0], all[1]);

    if (b.grab.state == .lifted) {
        bar_mod.pulled(ui, app, kit.handleN(ui, "app", b.grab.id, hold.nowhere));
        if (b.grab.state == .none) return ui.refresh();
    }
    b.arrange(app) catch |e| ui.fail(e);
    d.shape = .of(app, b.count(app));
    const s = &d.shape;
    if (!d.drawn) {
        d.x.jump(s.x) catch {};
        d.w.jump(s.w) catch {};
        d.k.jump(0) catch {};
        b.drawn = false;
        d.solid.jump(if (app.barGlass()) 0 else 1) catch {};
    }
    _ = app.slideIn(ui, &d.away, if (d.here) 0 else 1, slide);
    _ = app.slideIn(ui, &d.x, s.x, 1.3);
    _ = app.slideIn(ui, &d.w, s.w, 1.3);
    const most = s.strongest(app);
    const k = app.slide(ui, &d.k, d.strength(app));
    // Its parts, and what is drawn, are of the same moment.
    const now = ui.info.now;
    const ground = d.groundAt(all[1], k, now);

    kit.element(ui, "ground");
    const solid = app.slideIn(ui, &d.solid, if (app.barGlass()) 0 else 1, 1.3);
    ui.list.box(ground, .{ .radius = round, .exponent = look.exponent, .fill = p.bar.withAlpha(p.bar_tint + (1 - p.bar_tint) * solid) }, .{ .dy = look.near.down, .blur = look.near.blur, .color = p.shade }) catch |e| ui.fail(e);
    const line = kit.thin(ui);
    kit.box(ui, .{ .x = ground.x - line, .y = ground.y - line, .w = ground.w + 2 * line, .h = ground.h + 2 * line }, .{ .radius = round + line, .exponent = look.exponent, .border = .{ .width = line, .color = p.hair } });

    // What can be pressed reaches up to where icons grow, and down to the very edge.
    const y = @max(0, d.top(app) - (app.screen[1] - all[1]));
    if (kit.press(ui, "bare", .{ .x = ground.x, .y = y, .w = ground.w, .h = all[1] - y }).hit) app.close();

    b.cell = s.cell;
    b.fit = s.fit;
    b.first = s.x + pad + s.cell;
    const calm = if (most > 0) 1 - @min(1, k / most) else 1;
    ring(ui, app, ground, y, k, calm);
    apps(ui, app, ground, y, k, calm);
    // At rest only the ring has pixels of its own.
    if (k == 0) d.rest(app.gpa);
    // Ready before somebody comes near.
    if (most > 0) if (app.icons) |icons| for (b.cells.items) |*c| if (app.apps.find(c.id)) |a| {
        _ = icons.get(a.icon, large(ui, s));
    };
    b.drawn = true;
    d.drawn = true;
}

/// The lower edge of the screen, on its surface.
fn end(ui: *const Ui) f32 {
    return @floatFromInt(ui.info.size[1]);
}

/// Grown icons are made from one three times as large.
fn large(ui: *Ui, s: *const Shape) u32 {
    return @min(512, @as(u32, @intFromFloat(@ceil(s.icon * ui.info.scale.factor()))) * 3);
}

/// The ring opens all apps. It moves with them when one comes or goes.
fn ring(ui: *Ui, app: *App, ground: Rect, y: f32, k: f32, calm: f32) void {
    const b = &app.bar;
    const d = &app.dock;
    const p = &app.pal;
    const s = &d.shape;
    const x = d.x.value(ui.info.now) + pad;
    b.start = s.x + pad + s.cell / 2;
    const h = kit.press(ui, "start", .{ .x = x, .y = y, .w = s.cell, .h = end(ui) - y });
    if (h.hit) app.toggle(.launcher, b.start);
    kit.element(ui, "start");
    const open = app.open == .launcher;
    if (open or h.over) {
        const c = if (open) p.on else p.over;
        // Round as the ring itself.
        const wide = @min(s.cell - 4, s.high - 12);
        kit.box(ui, .{ .x = x + (s.cell - wide) / 2, .y = ground.y + (s.high - wide) / 2, .w = wide, .h = wide }, .{ .radius = wide / 2, .exponent = zui.draw.circle_exponent, .fill = c.withAlpha(c.a * calm) });
    }
    const mid = x + s.cell / 2;
    const size = s.icon * d.scale(mid, k);
    grown(ui, app, ring_key, .{ .ring = if (open) p.hot else p.ink }, mid + d.push(mid, k), ground.y + air + s.icon, size, 1);
}
const ring_key = 1;

fn apps(ui: *Ui, app: *App, ground: Rect, y: f32, k: f32, calm: f32) void {
    const b = &app.bar;
    const d = &app.dock;
    const p = &app.pal;
    const s = &d.shape;
    const active: []const u8 = if (app.desk.active()) |w| app.ownerOf(w) else "";
    var walk: bar_mod.Walk = .{ .x = b.first };
    while (walk.next(ui, app)) |q| {
        const c = q.cell;
        const key = kit.hash(c.id);
        const whole: Rect = .{ .x = q.at, .y = y, .w = b.cell, .h = end(ui) - y };
        var over = false;
        if (b.grab.state != .lifted or b.grab.id != key) {
            const h = kit.handleN(ui, "app", key, whole);
            if (bar_mod.touched(ui, app, h, key, c.id, whole)) return ui.refresh();
            over = h.hovered and app.held == null and !c.going;
        }
        const mine = bar_mod.inHand(app, c.id);
        const open = app.has(c.id);
        const now = open and std.mem.eql(u8, c.id, active);
        const lit: f32 = if (mine or now) 1 else if (over) p.over.a / p.on.a else 0;
        const under = app.slide(ui, &c.ground, lit) * calm;
        const line = app.slide(ui, &c.line, if (mine or !open) 0 else if (now) 2 else 1);

        kit.elementN(ui, "app", key);
        const base = q.at + b.cell / 2;
        const mid = base + if (k > 0) d.push(base, k) else 0;
        if (under > 0) {
            const w = (b.cell - 4) * q.size;
            kit.box(ui, .{ .x = base - w / 2, .y = ground.y + 6, .w = w, .h = s.high - 12 }, .{ .radius = look.round, .exponent = look.exponent, .fill = p.on.withAlpha(p.on.a * under * q.size) });
        }
        const grows = if (k > 0) d.scale(base, k) else 1;
        if (!mine) {
            const known = app.apps.find(c.id);
            const picture: What = .{ .app = .{ .icon = if (known) |a| a.icon else c.id, .name = if (known) |a| a.name else c.id } };
            grown(ui, app, key, picture, mid, ground.y + air + s.icon, s.icon * grows, q.size);
        }
        const unread = if (mine) 0 else app.notes.unreadOf(c.id);
        if (unread > 0 and q.size == 1) {
            const more = s.icon * (grows - 1);
            bar_mod.badge(ui, app, unread, mid + b.cell / 2 - 2 + more / 2, ground.y + 5 - more, 18, 12);
        }
        if (line > 0) bar_mod.mark(ui, app, mid, ground.bottom() - 4, line, q.size);
    }
}

// ── icons of any size ────────────────────────────────────────────────────────────────────────

const What = union(enum) { app: struct { icon: []const u8, name: []const u8 }, ring: zui.draw.Color };

/// The pixels of one icon as it is now. `is` says of what: the same again isn't made twice.
const Pot = struct { pixels: []u32, is: u64 = 0, used: u64 = 0 };

/// An icon that stands on `foot`, its middle at `x`. While it grows it isn't tied to whole pixels, or it
/// would shake.
fn grown(ui: *Ui, app: *App, key: u64, what: What, x: f32, foot: f32, size: f32, opacity: f32) void {
    const d = &app.dock;
    const rest = d.shape.icon;
    const per = ui.info.scale.factor();
    var source: ?Image = null;
    switch (what) {
        .app => |a| {
            if (size == rest or app.icons == null) return kit.icon(ui, app, a.icon, a.name, x, foot - size / 2, size, opacity);
            for ([_]u32{ large(ui, &d.shape), @intFromFloat(@round(rest * per)) }) |px| switch (app.icons.?.get(a.icon, px)) {
                .image => |image| {
                    source = image;
                    break;
                },
                .coming => {},
                .none => return kit.icon(ui, app, a.icon, a.name, x, foot - size / 2, size, opacity),
            };
            if (source == null) return;
        },
        .ring => {},
    }
    // Its place in pixels. The foot is on a whole one.
    const base = @round(foot * per);
    const wide = size * per;
    const from = x * per - wide / 2;
    const left = @floor(from);
    const top = @floor(base - wide);
    const w: u32 = @intFromFloat(@ceil(from + wide) - left);
    const h: u32 = @intFromFloat(base - top);
    if (w == 0 or h == 0 or w > 1024) return;
    const slot = d.pots.getOrPut(app.gpa, key) catch return;
    if (!slot.found_existing) slot.value_ptr.* = .{ .pixels = &.{} };
    const pot = slot.value_ptr;
    const need = @as(usize, w) * h;
    if (pot.pixels.len < need) {
        const more = app.gpa.alloc(u32, need + need / 2) catch return;
        app.gpa.free(pot.pixels);
        pot.pixels = more;
        pot.is = 0;
    }
    const place: Spot = .{ .x = from - left, .y = base - wide - top, .size = wide, .w = w, .h = h };
    var sum: std.hash.Wyhash = .init(key);
    sum.update(std.mem.asBytes(&[_]f32{ place.x, place.y, wide }));
    switch (what) {
        .app => sum.update(std.mem.asBytes(&[_]u64{ source.?.id, @intFromPtr(source.?.pixels.ptr), source.?.width })),
        .ring => |c| sum.update(std.mem.asBytes(&c.pixel())),
    }
    const is = sum.final() | 1;
    if (pot.is != is) {
        pot.is = is;
        const out = pot.pixels[0..need];
        switch (what) {
            .app => fit(source.?, place, out),
            .ring => |c| circle(place, c.pixel(), out),
        }
    }
    ui.list.image(.{
        .rect = .{ .x = left / per, .y = top / per, .w = @as(f32, @floatFromInt(w)) / per, .h = @as(f32, @floatFromInt(h)) / per },
        .image = .{ .pixels = pot.pixels[0..need], .width = w, .height = h, .id = is },
        .opacity = opacity,
    }) catch |e| ui.fail(e);
}

/// Where a square picture lies in `w` × `h` pixels.
const Spot = struct { x: f32, y: f32, size: f32, w: u32, h: u32 };

const V = @Vector(4, f32);
fn unpack(p: u32) V {
    return @floatFromInt(@as(@Vector(4, u8), @bitCast(p)));
}
fn pack(v: V) u32 {
    return @bitCast(@as(@Vector(4, u8), @intFromFloat(@min(@as(V, @splat(255)), @max(@as(V, @splat(0)), v + @as(V, @splat(0.5)))))));
}

/// Each pixel is the mean of what it covers, so an icon may lie between two of them.
fn fit(image: Image, at: Spot, out: []u32) void {
    @memset(out, 0);
    const n = image.width;
    if (n == 0 or image.height != n or n > 512) return;
    const stride = if (image.stride == 0) n else image.stride;
    const step = @as(f32, @floatFromInt(n)) / at.size;
    // The columns first, for each row of the picture that is needed; then the rows.
    var rows: [512]V = undefined;
    for (0..at.w) |x| {
        const from, const to = cover(x, at.x, step, n);
        if (to <= from) continue;
        for (rows[0..n], 0..) |*o, r| o.* = mean(image.pixels[r * stride ..][0..n], from, to, step);
        for (0..at.h) |y| {
            const above, const below = cover(y, at.y, step, n);
            if (below <= above) continue;
            var sum: V = @splat(0);
            var i: usize = @intFromFloat(above);
            while (i < n and @as(f32, @floatFromInt(i)) < below) : (i += 1) sum += rows[i] * share(i, above, below);
            out[y * at.w + x] = pack(sum / @as(V, @splat(step)));
        }
    }
}
fn cover(i: usize, from: f32, step: f32, n: u32) struct { f32, f32 } {
    const a = (@as(f32, @floatFromInt(i)) - from) * step;
    const whole: f32 = @floatFromInt(n);
    return .{ std.math.clamp(a, 0, whole), std.math.clamp(a + step, 0, whole) };
}
fn share(i: usize, from: f32, to: f32) V {
    const at: f32 = @floatFromInt(i);
    return @splat(@min(to, at + 1) - @max(from, at));
}
fn mean(row: []const u32, from: f32, to: f32, step: f32) V {
    var sum: V = @splat(0);
    var i: usize = @intFromFloat(from);
    while (i < row.len and @as(f32, @floatFromInt(i)) < to) : (i += 1) sum += unpack(row[i]) * share(i, from, to);
    return sum / @as(V, @splat(step));
}

/// The ring: as wide as 72 of an icon's 100, its line 11.5.
fn circle(at: Spot, color: u32, out: []u32) void {
    const mid = at.size / 2;
    const line = at.size * 0.115;
    const radius = at.size * 0.36 - line / 2;
    const c = unpack(color);
    for (0..at.h) |y| for (0..at.w) |x| {
        const far = std.math.hypot(@as(f32, @floatFromInt(x)) + 0.5 - at.x - mid, @as(f32, @floatFromInt(y)) + 0.5 - at.y - mid);
        const part = std.math.clamp(line / 2 - @abs(far - radius) + 0.5, 0, 1);
        out[y * at.w + x] = if (part > 0) pack(c * @as(V, @splat(part))) else 0;
    };
}

test "the shape: as chosen, or as the screen lets it" {
    const t = std.testing;
    var q: App = undefined;
    q.store.now = .{};
    q.screen = .{ 1920, 1080 };
    var s: Shape = .of(&q, 9);
    try t.expectEqual(Shape{ .icon = 40, .cell = 52, .high = 64, .x = 694, .w = 532, .fit = 9 }, s);
    try t.expectEqual(0.5, s.strongest(&q));
    q.store.now.panel.dock.size = 64;
    q.store.now.panel.dock.grow = 100;
    for (0..200) |n| {
        s = .of(&q, n);
        // Whole, on the screen, and icons with room between them; also while they grow.
        try t.expect(s.x >= 8 and s.x + s.w <= 1912 and s.cell >= cell_least and s.icon <= s.cell - 8);
        try t.expect(s.fit == n or s.cell == cell_least);
        try t.expect(s.w + s.strongest(&q) * wave * s.cell <= 1920);
    }
    try t.expect(s.fit > 60 and s.fit < 200);
}

test "the wave: what is under the mouse stays, and nothing overtakes anything" {
    const t = std.testing;
    var d: Dock = .{};
    for ([_]f32{ 300, 317.3, 700 }) |at| {
        d.at = at;
        try t.expectEqual(0, d.push(at, 1));
        try t.expectEqual(2, d.scale(at, 1));
        var before: f32 = -1000;
        var x: f32 = 0;
        while (x < 1000) : (x += 1) {
            const to = x + d.push(x, 1);
            try t.expect(to > before);
            before = to;
        }
        // Past the wave all moves alike, and nothing is larger.
        try t.expectApproxEqAbs(d.push(at + 200, 0.5), d.push(at + 900, 0.5), 0.001);
        try t.expectApproxEqAbs(1, d.scale(at + 200, 1), 0.0001);
        // Two icons beside each other never touch: what they grow, they also move apart.
        x = 0;
        while (x < 900) : (x += 7) {
            const a = x + d.push(x, 1) + 20 * d.scale(x, 1);
            const b = x + 52 + d.push(x + 52, 1) - 20 * d.scale(x + 52, 1);
            try t.expect(b - a > 6);
        }
    }
}

test "an icon at any size and place keeps its light and its middle" {
    const t = std.testing;
    var pixels: [48 * 48]u32 = undefined;
    for (&pixels, 0..) |*p, i| p.* = if (i % 48 < 8 or i / 48 < 8 or i % 48 >= 40 or i / 48 >= 40) 0 else 0xff804020;
    const image: Image = .{ .pixels = &pixels, .width = 48, .height = 48 };
    var out: [70 * 70]u32 = undefined;
    // As it is: a copy.
    fit(image, .{ .x = 0, .y = 0, .size = 48, .w = 48, .h = 48 }, out[0 .. 48 * 48]);
    try t.expectEqualSlices(u32, &pixels, out[0 .. 48 * 48]);
    for ([_]Spot{ .{ .x = 0.5, .y = 0.25, .size = 40, .w = 41, .h = 41 }, .{ .x = 0.9, .y = 0, .size = 57.3, .w = 59, .h = 58 }, .{ .x = 0.01, .y = 0.7, .size = 16.2, .w = 17, .h = 17 } }) |at| {
        const o = out[0 .. at.w * at.h];
        fit(image, at, o);
        var light: f64 = 0;
        var mid: [2]f64 = .{ 0, 0 };
        for (o, 0..) |p, i| {
            const a: f64 = @floatFromInt(p >> 24);
            light += a / 255;
            mid[0] += a / 255 * (@as(f64, @floatFromInt(i % at.w)) + 0.5);
            mid[1] += a / 255 * (@as(f64, @floatFromInt(i / at.w)) + 0.5);
            try t.expect((p >> 16 & 255) <= (p >> 24) and (p & 255) <= (p >> 24));
        }
        const full = @as(f64, at.size) * at.size * 4 / 9;
        try t.expectApproxEqAbs(full, light, full * 0.01);
        try t.expectApproxEqAbs(at.x + at.size / 2, mid[0] / light, 0.03);
        try t.expectApproxEqAbs(at.y + at.size / 2, mid[1] / light, 0.03);
    }
    // Nothing breaks on what isn't square, or isn't there.
    fit(.{ .pixels = &pixels, .width = 48, .height = 20 }, .{ .x = 0, .y = 0, .size = 10, .w = 10, .h = 10 }, out[0..100]);
    fit(.{ .pixels = &.{}, .width = 0, .height = 0 }, .{ .x = 0, .y = 0, .size = 10, .w = 10, .h = 10 }, out[0..100]);
    try t.expectEqual(0, out[55]);
}
