//! What "Overview" and "Hardware" are put together from: tiles with a name, a big number, small facts,
//! pictures of dots and small glows. `b` is a `page.Body`.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const dots = @import("dots.zig");
const flow = @import("flow.zig");
const glow = @import("glow.zig");
const look = @import("look.zig");
const model_mod = @import("model.zig");
const page = @import("page.zig");
const words = @import("words.zig");

const Speech = @import("speech.zig").Speech;
const Rect = zui.draw.Rect;
const Color = zui.draw.Color;
const Item = model_mod.Item;
const Metric = model_mod.Metric;
const Fact = model_mod.Fact;
const Body = page.Body;
const put = look.put;
const style = look.style;
const nan = std.math.nan(f32);

pub const gap = 10;
pub const no_card = "There is no graphics card here that Watchtower can read.";
pub const no_disk = "There is no disk here that Watchtower can read.";
const radius = 10;
const seconds = app_mod.minute;

/// A name with its value.
pub const Say = struct { []const u8, []const u8 };

pub const Tile = struct {
    b: *Body,
    r: Rect,
    /// Where things go: the sides, and the next one.
    x: f32,
    right: f32,
    y: f32,
    /// Some of it is in sight.
    shows: bool,

    /// Room inside, above and below.
    pub const over = 14;
    pub const under = 15;

    pub fn width(t: *const Tile) f32 {
        return t.right - t.x;
    }
    /// The longer words, or the shorter ones where there is little room.
    pub fn either(t: *const Tile, long: []const u8, short: []const u8, least: f32) []const u8 {
        return if (t.width() < least) short else long;
    }

    /// Its name, and small words at the right.
    pub fn name(t: *Tile, w: []const u8, aside: []const u8) void {
        if (t.shows) {
            const nw = put(t.b.ui, style(.strong, 13), w, t.x, t.y + 9, .left, t.width(), t.b.pal.ink);
            _ = put(t.b.ui, style(.text, 13), aside, t.right, t.y + 9, .right, t.width() - nw - 12, t.b.pal.sub);
        }
        t.y += 20;
    }
    /// The same with the one app that is warm in the picture under it, and what it uses.
    pub fn nameWith(t: *Tile, w: []const u8, app: ?*const Item, value: []const u8) void {
        const i = app orelse return t.name(w, "");
        const both = t.b.app.fmt("{s}  {s}", .{ i.name, value });
        if (t.shows) {
            const left = t.width() * 0.6;
            const at = t.right - @min(left, look.wide(t.b.ui, style(.text, 13), both)) - 11;
            look.circle(t.b.ui, at, t.y + 9, 3.5, t.b.pal.hot);
            _ = put(t.b.ui, style(.text, 13), both, t.right, t.y + 9, .right, left, t.b.pal.sub);
        }
        t.name(w, "");
    }
    /// Small words of its own.
    pub fn say(t: *Tile, w: []const u8) void {
        if (t.shows) _ = put(t.b.ui, style(.text, 13), w, t.x, t.y + 9, .left, t.width(), t.b.pal.sub);
        t.y += 20;
    }

    /// A number in big letters, and small words after it. 40 high.
    pub fn big(t: *Tile, w: []const u8, after: []const u8) void {
        if (t.shows) {
            const n: look.Big = .of(t.b.ui, w, if (t.width() < 300) 27 else 30);
            n.draw(t.b.ui, t.x, t.y + 17, t.b.pal.ink);
            _ = put(t.b.ui, style(.text, 13), after, t.x + n.width + 7, t.y + 21, .left, t.width() - n.width - 7, t.b.pal.sub);
        }
        t.y += 40;
    }

    /// Small names with their values under them, `across` in a row. `wrong`: something is, with that one.
    pub fn facts(t: *Tile, across: usize, list: []const Say, wrong: ?usize) void {
        const apart = 10;
        const each = (t.width() + apart) / @as(f32, @floatFromInt(across));
        for (list, 0..) |f, i| {
            if (t.shows) {
                const x = t.x + each * @as(f32, @floatFromInt(i % across));
                _ = put(t.b.ui, style(.text, 13), f[0], x, t.y + 9, .left, each - apart, t.b.pal.sub);
                _ = put(t.b.ui, style(.medium, 13), f[1], x, t.y + 27, .left, each - apart, if (wrong == i) t.b.pal.hot else t.b.pal.ink);
            }
            if (i % across == across - 1 or i + 1 == list.len) t.y += if (i + 1 == list.len) 36 else 44;
        }
    }
    pub fn factsHeight(across: usize, n: usize) f32 {
        return 44 * @as(f32, @floatFromInt((n + across - 1) / across)) - 8;
    }

    /// Colours and what they stand for, two in a row.
    pub fn legend(t: *Tile, list: []const Say, colors: []const Color) void {
        const each = (t.width() + 20) / 2;
        for (list, colors, 0..) |f, c, i| {
            if (t.shows) {
                const x = t.x + each * @as(f32, @floatFromInt(i % 2));
                const mid = t.y + 10;
                look.circle(t.b.ui, x + 4.5, mid, 4.5, c);
                const vw = put(t.b.ui, style(.medium, 13), f[1], x + each - 20, mid, .right, null, t.b.pal.ink);
                _ = put(t.b.ui, style(.text, 13), f[0], x + 17, mid, .left, each - 20 - 17 - vw - 8, t.b.pal.sub);
            }
            if (i % 2 == 1 or i + 1 == list.len) t.y += 22;
        }
    }
    pub fn legendHeight(n: usize) f32 {
        return 22 * @as(f32, @floatFromInt((n + 1) / 2));
    }

    /// Dots for an amount.
    pub fn field(t: *Tile, id: []const u8, n: u64, f: dots.Field) void {
        const h = f.height(t.b.ui.info.scale.factor());
        if (t.shows) t.b.app.easel.put(t.b.ui, id, n, .{ .x = t.x, .y = t.y, .w = t.width(), .h = h }, &f);
        t.y += h;
    }
    /// The same for one that is so full, `rows` high.
    pub fn room(t: *Tile, id: []const u8, n: u64, rows: u32, pitch: f32, full: f32, hot: bool) void {
        const pal = t.b.pal;
        t.field(id, n, .{ .parts = &.{.{ .much = full, .color = if (hot) pal.hot else pal.cool }}, .all = 1, .rows = rows, .pitch = pitch, .empty = pal.track });
    }
};

/// A tile there. When `id` isn't null it can be pressed: `hit` says so.
pub fn tile(b: *Body, id: ?[]const u8, n: u64, r: Rect, hit: ?*bool) Tile {
    const shows = r.y < b.clip.bottom() and r.bottom() > b.clip.y;
    const t = if (id) |i| b.touch(i, n, r) else flow.Touch{};
    if (hit) |h| h.* = t.hit;
    if (shows) {
        b.element();
        // The edge only: what is painted in it needn't be painted again.
        look.box(b.ui, r, .{ .radius = radius, .fill = b.pal.flat, .border = if (t.over) .{ .width = 1, .color = if (t.held) b.pal.dim else b.pal.track } else .{} });
        // What is in it is a thing of its own: it changes each second, the tile doesn't.
        b.element();
    }
    const side: f32 = if (r.w < 300) 14 else 16;
    return .{ .b = b, .r = r, .x = r.x + side, .right = r.right() - side, .y = r.y + Tile.over, .shows = shows };
}

/// Room for two tiles side by side, `h` high, the first `n` of 12 parts wide.
pub fn pair(b: *Body, h: f32, n: f32) [2]Rect {
    const x = @round(b.x + (b.right - b.x + gap) * n / 12);
    defer b.y += h + gap;
    return .{ .{ .x = b.x, .y = b.y, .w = x - gap - b.x, .h = h }, .{ .x = x, .y = b.y, .w = b.right - x, .h = h } };
}
/// Room for one that is as wide as the page.
pub fn whole(b: *Body, h: f32) Rect {
    defer b.y += h + gap;
    return .{ .x = b.x, .y = b.y, .w = b.right - b.x, .h = h };
}

/// The minute that ends with the second shown.
pub const Minute = struct {
    v: [seconds]f32 = @splat(nan),
    /// So many of the first ones aren't known.
    blank: u32 = 0,

    pub fn of(app: *const app_mod.App, f: Fact) Minute {
        var m: Minute = .{};
        for (&m.v, 0..) |*v, i| if (secondOf(app, i)) |t| {
            v.* = app.model.fact(f, t);
        };
        m.count();
        return m;
    }
    /// What disk `name` read, or wrote.
    pub fn ofDisk(app: *const app_mod.App, name: []const u8, wrote: bool) Minute {
        var m: Minute = .{};
        for (&m.v, 0..) |*v, i| if (secondOf(app, i)) |t| {
            v.* = app.model.moved(name, t)[@intFromBool(wrote)];
        };
        m.count();
        return m;
    }
    fn secondOf(app: *const app_mod.App, i: usize) ?u64 {
        const t = app.at() + 1 + i;
        return if (t > seconds) t - seconds else null;
    }
    fn count(m: *Minute) void {
        for (m.v) |v| {
            if (!std.math.isNan(v)) break;
            m.blank += 1;
        }
    }
    pub fn most(m: *const Minute) f32 {
        var out: f32 = 0;
        for (m.v) |v| out = @max(out, v);
        return out;
    }
    fn less(m: *const Minute, other: *const Minute) Minute {
        var out = m.*;
        for (&out.v, other.v) |*v, o| v.* = @max(0, v.* - o) + 0 * v.* + 0 * o;
        return out;
    }
};

/// What came in and what went out in the last minute.
pub fn netMinute(app: *const app_mod.App) [2]Minute {
    const down: Minute = .of(app, .down);
    return .{ down, Minute.of(app, .net).less(&down) };
}

/// The last minute as a small glow. `all` and `one` are of `most`; `above` stays free over it.
pub fn graph(b: *Body, id: []const u8, r: Rect, all: *const Minute, one: ?*const [seconds]f32, most: f32, how: struct { fine: f32 = 0.5, above: f32 = 6, round: bool = false }) void {
    if (r.bottom() <= b.clip.y or r.y >= b.clip.bottom() or all.blank == seconds) return;
    var pic: glow.Picture = .{ .width = 0, .height = 0, .scale = 1, .light = b.pal.light, .warm = b.pal.warm, .side = 4, .steps = seconds, .blank = all.blank, .base = 16 * how.fine, .top = how.above, .fine = how.fine, .paper = b.pal.flat };
    for (all.v, 0..) |v, i| {
        pic.all[i] = if (i < all.blank) 0 else part(v, most);
        // Without it only all together shows.
        if (one) |o| pic.one[i] = if (std.math.isNan(o[i])) 0 else @min(pic.all[i], part(o[i], most));
    }
    b.app.easel.glows(b.ui, id, 0, r, if (how.round) radius else 0, pic);
    // The newest one, as a light.
    const newest = pic.all[seconds - 1];
    if (std.math.isNan(newest)) return;
    const floor = r.bottom() - pic.base;
    look.circle(b.ui, r.right() - 4, floor - newest * (r.h - pic.base - pic.top), 2.6, if (b.pal.light) b.pal.cool else .white);
}
/// NaN stays it.
fn part(v: f32, most: f32) f32 {
    return if (std.math.isNan(v)) v else std.math.clamp(v / most, 0, 1);
}

/// Two that go opposite ways, one up and one down from the same middle.
pub fn mirror(b: *Body, id: []const u8, r: Rect, up: *const Minute, down: *const Minute) void {
    if (r.bottom() <= b.clip.y or r.y >= b.clip.bottom()) return;
    const mid = look.onPixel(b.ui.info.scale, r.y + r.h / 2);
    // A little isn't made to look like much.
    const most = @max(0.05, @max(up.most(), down.most()));
    for ([_]*const Minute{ up, down }, 0..) |m, i| {
        if (m.blank == seconds) continue;
        const hangs = i == 1;
        const fine = 0.3;
        var pic: glow.Picture = .{ .width = 0, .height = 0, .scale = 1, .light = b.pal.light, .warm = b.pal.warm, .side = 4, .steps = seconds, .blank = m.blank, .base = 0, .top = 6, .fine = fine, .paper = b.pal.flat, .hangs = hangs };
        // The root: next to a lot, a little can still be seen.
        for (m.v[m.blank..], pic.all[m.blank..seconds]) |v, *to| to.* = @sqrt(part(v, most));
        b.app.easel.glows(b.ui, id, i, if (hangs) .{ .x = r.x, .y = mid, .w = r.w, .h = r.bottom() - mid } else .{ .x = r.x, .y = r.y, .w = r.w, .h = mid - r.y }, 0, pic);
    }
    look.box(b.ui, .{ .x = r.x, .y = mid, .w = r.w, .h = look.thin(b.ui) }, .{ .fill = b.pal.track });
}

pub const Gauge = struct {
    name: []const u8,
    /// Small words under it, or "".
    under: []const u8 = "",
    value: []const u8,
    /// Of the most there can be; NaN for not known.
    part: f32 = nan,
    hot: bool = false,
    /// It can be pressed.
    id: ?[]const u8 = null,
};
pub const gauge_height = 146;

/// Four of them side by side. Which one was pressed.
pub fn gauges(b: *Body, id: []const u8, list: *const [4]Gauge) ?usize {
    const w = (b.right - b.x + gap) / list.len - gap;
    var pressed: ?usize = null;
    for (list, 0..) |g, i| {
        const r: Rect = .{ .x = b.x + @as(f32, @floatFromInt(i)) * (w + gap), .y = b.y, .w = w, .h = gauge_height };
        var hit = false;
        const t = tile(b, g.id, 0, r, &hit);
        if (hit) pressed = i;
        if (t.shows) {
            const mid = r.x + w / 2;
            b.app.easel.put(b.ui, id, i, .{ .x = r.x, .y = r.y + 13, .w = w, .h = dots.Arc.height }, &dots.Arc{ .part = g.part, .full = if (g.hot) b.pal.hot else b.pal.cool, .empty = b.pal.track });
            _ = put(b.ui, .{ .face = look.Face.display.id(), .size = 17, .spacing = -0.4, .tabular = true }, g.value, mid, r.y + 61, .middle, 62, if (g.hot) b.pal.hot else b.pal.ink);
            _ = put(b.ui, style(.medium, 13), g.name, mid, r.y + 106, .middle, w - 12, b.pal.ink);
            _ = put(b.ui, style(.text, 13), g.under, mid, r.y + 125, .middle, w - 12, b.pal.sub);
        }
    }
    b.y += gauge_height + gap;
    return pressed;
}

/// A line for each app that uses most of `m`, as many as there are up to `most`. `per`: what a full row
/// of dots stands for. Pressing one shows it in the list.
pub fn users(t: *Tile, id: []const u8, m: Metric, per: f32, comptime most: usize) void {
    const b = t.b;
    const app = b.app;
    const say: Speech = .{ .app = app };
    var buf: [most]*Item = undefined;
    var n: u64 = 0;
    for (app.heaviest(m, &buf)) |i| {
        const v = app.eyes().part(i, @fromBackingInt(@backingInt(m)));
        // Next to nothing is nothing.
        if (app.steady(i, m) < if (m == .cpu or m == .gpu) @as(f32, 0.05) else 0.001) break;
        user(t, id, n, i, "", v / per, n == 0, say.amount(m, v), m);
        n += 1;
    }
    if (n > 0) return;
    const unknown = switch (m) {
        .gpu => !app.model.gpu_shares,
        .net => !app.model.net_shares,
        else => false,
    };
    t.y += 6;
    t.say(if (!unknown and app.recorded()) "This wasn’t recorded then." else if (!unknown) "Nobody right now." else if (m == .gpu) "This graphics card doesn’t say." else "Linux doesn’t say.");
}
pub const user_height = 31;

/// One such line: its name, what it does, dots and a number.
pub fn user(t: *Tile, id: []const u8, n: u64, i: *const Item, what: []const u8, much: f32, first: bool, value: []const u8, m: Metric) void {
    const b = t.b;
    const r: Rect = .{ .x = t.x - 8, .y = t.y + 1, .w = t.width() + 16, .h = user_height - 2 };
    const p: flow.Touch = if (i.kind.bare()) .{} else b.touch(id, n, r);
    if (p.hit) {
        b.app.openApp(if (i.app) |a| a.id else i.id, m);
        b.ui.refresh();
    }
    if (t.shows) {
        b.plate(p, r);
        const mid = t.y + @as(f32, user_height) / 2;
        const vw = @max(62, look.wide(b.ui, style(.medium, 13), value));
        _ = put(b.ui, style(.medium, 13), value, t.right, mid, .right, null, b.pal.ink);
        var end = t.right - vw - 14;
        if (t.width() > 250) {
            meter(b, id, n, end - meter_width, mid, much, first);
            end -= meter_width + 14;
        }
        const nw = put(b.ui, style(.text, 13), i.name, t.x, mid, .left, end - t.x, b.pal.ink);
        // All of it, or nothing.
        if (look.wide(b.ui, style(.text, 13), what) <= end - t.x - nw - 8) _ = put(b.ui, style(.text, 13), what, t.x + nw + 8, mid, .left, null, b.pal.dim);
    }
    t.y += user_height;
}

pub const meter_width = 80;
/// How much, as three rows of dots.
pub fn meter(b: *Body, id: []const u8, n: u64, x: f32, mid: f32, much: f32, hot: bool) void {
    const f: dots.Field = .{ .parts = &.{.{ .much = much, .color = if (hot) b.pal.hot else b.pal.cool }}, .all = 1, .rows = 3, .pitch = 4, .empty = b.pal.track };
    const h = f.height(b.ui.info.scale.factor());
    b.app.easel.put(b.ui, id, n, .{ .x = x, .y = mid - h / 2, .w = meter_width, .h = h }, &f);
}

/// Names with their values, in two columns read downwards, or in one on a narrow page.
pub fn lines(b: *Body, list: []const Say) void {
    const across: usize = if (b.right - b.x < 680) 1 else 2;
    const w = (b.right - b.x + 34) / @as(f32, @floatFromInt(across)) - 34;
    const rows = (list.len + across - 1) / across;
    const top = b.y;
    for (list, 0..) |l, i| {
        b.y = top + 29 * @as(f32, @floatFromInt(i % rows));
        if (!b.shows(29)) continue;
        const x = b.x + @as(f32, @floatFromInt(i / rows)) * (w + 34);
        b.element();
        const nw = put(b.ui, style(.text, 13), l[0], x, b.y + 14.5, .left, w, b.pal.sub);
        _ = put(b.ui, style(.medium, 13), if (l[1].len > 0) l[1] else "—", x + w, b.y + 14.5, .right, w - nw - 16, b.pal.ink);
    }
    b.y = top + 29 * @as(f32, @floatFromInt(rows));
}

/// The second that is looked back at, with the way to now, its right end at the page's. How much
/// room it takes: none while everything is live.
pub fn goLive(b: *Body, mid: f32) f32 {
    const app = b.app;
    const t = app.pin orelse return 0;
    var buf: [32]u8 = undefined;
    const st = style(.medium, 13);
    const say = app.fmt("{s}  ·  Go live", .{words.second(app.model.wall(t), app.twelve, &buf)});
    const w = @ceil(look.wide(b.ui, st, say)) + 8 + 13 + 7 + 10;
    const r: Rect = .{ .x = b.right - w, .y = mid - 14, .w = w, .h = 28 };
    const p = b.touch("live", 0, r);
    if (p.hit) {
        app.key(.space);
        b.ui.refresh();
    }
    if (r.y < b.clip.bottom() and r.bottom() > b.clip.y) {
        b.element();
        look.box(b.ui, r, .{ .radius = 6, .fill = b.pal.sel });
        b.plate(p, r);
        look.symbol(b.ui, .play, r.x + 8, mid, 13, b.pal.hot);
        _ = put(b.ui, st, say, r.x + 28, mid, .left, null, b.pal.hot);
    }
    return w + 14;
}
