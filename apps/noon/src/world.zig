//! The first page: your day as a picture, with each city where its clocks stand in it, and the
//! cities under it. The slider looks at another time.

const std = @import("std");
const zui = @import("zui");
const look = @import("look.zig");
const words = @import("words.zig");
const glow = @import("glow.zig");
const sun = @import("sun.zig");
const civil = @import("shared").civil;
const view_mod = @import("view.zig");
const App = @import("app.zig").App;

const Body = view_mod.Body;
const Rect = zui.draw.Rect;
const put = look.put;
const style = look.style;

pub const steps = 72;

/// How high the light stands for the sun's height, and how much of it is warm.
pub fn light(s: f32) [2]f32 {
    return .{ 0.2 + 0.66 * std.math.clamp((s + 0.32) / 1.15, 0, 1), std.math.pow(f32, std.math.clamp((s + 0.2) / 1.2, 0, 1), 1.5) * 0.7 };
}

pub fn view(b: *Body) void {
    const ui = b.ui;
    const app = b.app;
    const pal = b.pal;
    const now = app.now() + @as(i64, app.shift) * 60;
    const here = app.home.local(now);
    const day = civil.dayOf(here);
    const minute = civil.secondOf(here) / 60;
    // The next minute, and a little: not a moment before it.
    ui.request(.{ .at = ui.time() + @as(u64, @intCast(60_000 - @mod(app.wall, 60_000) + 5)) * std.time.ns_per_ms });

    var b1: [8]u8 = undefined;
    var b2: [96]u8 = undefined;
    var b3: [48]u8 = undefined;
    var b4: [48]u8 = undefined;
    const add = b.button("add", "Add a city", b.right, b.y + 15, .{});
    if (add.hit) {
        app.openCity();
        app.menu_at = .{ b.right, b.y + 36 };
    }
    const small = if (app.shift == 0) words.date(day, &b2) else blk: {
        const today = civil.dayOf(app.home.local(app.now()));
        const t = words.span(@abs(app.shift), &b3);
        const way = if (app.shift > 0) "from now" else "ago";
        if (day == today) break :blk std.fmt.bufPrint(&b2, "{s} {s}", .{ t, way }) catch "";
        break :blk std.fmt.bufPrint(&b2, "{s} {s}, {s}", .{ t, way, words.date(day, &b4) }) catch "";
    };
    b.digits(words.hm(minute / 60, minute % 60, app.twelve(), &b1), words.half(minute / 60, app.twelve()), small, false);

    // The day the way the sun makes it here.
    b.y += 6;
    var pic: glow.Picture = .{ .width = 0, .height = 0, .scale = 1, .light = false, .steps = steps, .top = 64 };
    const today = civil.dayOf(app.home.local(app.now()));
    for (0..steps) |i| {
        const at = app.home.instant(@as(i64, today) * civil.day_s + @as(i64, @intCast(i * 1200 + 600))).t;
        pic.all[i], pic.one[i] = light(sun.height(app.home_at[0], app.home_at[1], at));
    }
    const high = 236;
    const r = b.picture(&pic, high);
    look.element(ui, "hours");
    var bt: [16]u8 = undefined;
    for ([_]u32{ 0, 6, 12, 18, 24 }) |h| _ = put(ui, style(.text, 11.5), words.hour(h, app.twelve(), &bt), b.acrossOf(@as(f32, @floatFromInt(h)) / 24), r.y + high - 10, if (h == 0) .left else if (h == 24) .right else .middle, null, pal.dim);
    markers(b, &pic, r, now);

    // Another time.
    b.y += 6;
    const back = b.button("back", "Back to now", b.right, b.y + 15, .{ .off = app.shift == 0 });
    if (back.hit) app.shift = 0;
    slider(b, .{ .x = b.x, .y = b.y + 5, .w = back.left - 16 - b.x, .h = 20 });
    b.y += 30 + 10;

    if (app.places.items.len == 0) {
        look.element(ui, "none");
        _ = put(ui, style(.text, 13), "Add a city to see what time it is there.", b.x, b.y + 27, .left, b.right - b.x, pal.sub);
        b.y += 54;
    }
    var gone: ?u32 = null;
    for (app.places.items, 0..) |*p, i| {
        if (b.shows(54)) {
            const there = p.zone.local(now);
            const id = p.city.id;
            const mid = b.y + 27;
            b.rule("city", id, i == 0);
            look.circle(ui, b.x + 4.5, mid, 4.5, if (sun.up(p.city.lat, p.city.lon, now)) pal.hot else pal.night());
            const m = civil.secondOf(there) / 60;
            const w = view_mod.time(ui, app, m / 60, m % 60, 21, b.right - 24 - 12, mid, .right, pal.ink, pal.sub);
            const room = b.right - 36 - w - 16 - (b.x + 23);
            _ = put(ui, style(.medium, 13.5), p.city.name, b.x + 23, mid - 9, .left, room, pal.ink);
            const apart = words.apart(@intCast(@divFloor(p.zone.offsetAt(now) - app.home.offsetAt(now), 60)), &b3);
            const its = civil.dayOf(there);
            const line = if (its == day) apart else std.fmt.bufPrint(&b2, "{s} · {s}", .{ if (its > day) "Tomorrow" else "Yesterday", apart }) catch "";
            _ = put(ui, style(.text, 12), line, b.x + 23, mid + 9.5, .left, room, pal.sub);
            const x: Rect = .{ .x = b.right - 24, .y = mid - 12, .w = 24, .h = 24 };
            const t = b.touch("remove", id, x);
            if (t.hit) gone = id;
            look.elementN(ui, "remove", id);
            if (t.over) look.box(ui, x, .{ .radius = 6, .fill = if (t.held) pal.track.withAlpha(0.55) else pal.fade });
            look.symbol(ui, .close, x.x + 5, mid, 14, if (t.over) pal.ink else pal.dim);
        }
        b.y += 54;
    }
    if (gone) |id| app.removeCity(id);
}

const Mark = struct { x: f32, left: f32, right: f32, row: usize };

/// Where everyone is in the day: a line down to the light, and a name on it where there is room.
fn markers(b: *Body, pic: *const glow.Picture, r: Rect, now: i64) void {
    const app = b.app;
    var done: [41]Mark = undefined;
    var n: usize = 0;
    // You first, and in the first row; the others in the order they were added.
    mark(b, pic, r, app.home.local(now), "You", true, &done, &n, 0);
    for (app.places.items) |*p| mark(b, pic, r, p.zone.local(now), p.city.name, false, &done, &n, p.city.id);
}

fn mark(b: *Body, pic: *const glow.Picture, r: Rect, local: i64, name: []const u8, me: bool, done: *[41]Mark, n: *usize, id: u64) void {
    const ui = b.ui;
    const pal = b.pal;
    const t = @as(f32, @floatFromInt(civil.secondOf(local) / 60)) / 1440;
    const i: usize = @min(steps - 1, @as(usize, @trunc(t * steps)));
    const x = b.acrossOf(t);
    const y = r.y + glow.lineY(pic, r.h, pic.all[i]);
    const s = style(if (me) .strong else .medium, 12);
    const half = look.wide(ui, s, name) / 2;
    const mid = std.math.clamp(x, @min(b.x + half, b.W / 2), @max(b.right - half, b.W / 2));
    var m: Mark = .{ .x = x, .left = mid - half, .right = mid + half, .row = 0 };
    const free = while (m.row < 3) : (m.row += 1) {
        const ok = for (done[0..n.*]) |*o| {
            if (o.row == m.row and m.left < o.right + 10 and m.right > o.left - 10) break false;
            // No line goes through a name.
            if (o.row < m.row and o.x > m.left - 4 and o.x < m.right + 4) break false;
            if (o.row > m.row and x > o.left - 4 and x < o.right + 4) break false;
        } else true;
        if (ok) break true;
    } else false;
    look.elementN(ui, "mark", id);
    if (free) {
        const text = r.y + 12 + 17 * @as(f32, @floatFromInt(m.row));
        const top = text + 9;
        const line = look.onPixel(ui.info.scale, x);
        look.box(ui, .{ .x = line, .y = top, .w = look.thin(ui), .h = @max(0, y - 5 - top) }, .{ .fill = if (me) pal.hot.withAlpha(0.9) else pal.sub.withAlpha(0.4) });
        _ = put(ui, s, name, mid, text, .middle, null, if (me) pal.hot else pal.ink);
        done[n.*] = m;
        n.* += 1;
    }
    look.circle(ui, x, y, if (me) 6 else 5, pal.bg);
    look.circle(ui, x, y, if (me) 5 else 4, if (me) pal.hot else .white);
}

fn slider(b: *Body, r: Rect) void {
    const ui = b.ui;
    const app = b.app;
    const pal = b.pal;
    const knob = 7.5;
    const h = ui.handle("other time", r);
    while (ui.dragged(h)) |d| switch (d.phase) {
        .grab, .move => {
            const part = std.math.clamp((d.x - r.x - knob) / @max(1, r.w - 2 * knob), 0, 1);
            app.slide(@round((part - 0.5) * 1440));
            ui.refresh();
        },
        else => {},
    };
    const at = r.x + knob + (r.w - 2 * knob) * (@as(f32, @floatFromInt(app.shift)) / 1440 + 0.5);
    const mid = r.y + r.h / 2;
    look.element(ui, "slider");
    look.box(ui, .{ .x = r.x, .y = mid - 2, .w = r.w, .h = 4 }, .{ .radius = 2, .fill = pal.track });
    look.box(ui, .{ .x = r.x, .y = mid - 2, .w = at - r.x, .h = 4 }, .{ .radius = 2, .fill = pal.hot });
    ui.list.box(.{ .x = at - knob, .y = mid - knob, .w = 2 * knob, .h = 2 * knob }, .{ .radius = knob, .exponent = zui.draw.circle_exponent, .fill = .white }, .{ .dy = 1, .blur = 3, .color = zui.draw.Color.black.withAlpha(if (h.held or h.hovered) 0.45 else 0.3) }) catch |e| ui.fail(e);
}
