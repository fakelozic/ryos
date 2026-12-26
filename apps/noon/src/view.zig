//! The window: the bar at the top, the page under it, and the menus over both. Drawn with zui.Ui
//! from an `App`, after the clickable design the user picked.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const look = @import("look.zig");
const glow = @import("glow.zig");
const words = @import("words.zig");
const world = @import("world.zig");
const alarms = @import("alarms.zig");
const timer = @import("timer.zig");
const stopwatch = @import("stopwatch.zig");
const over = @import("over.zig");

const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const Color = zui.draw.Color;
const App = app_mod.App;
const Pal = look.Pal;
const put = look.put;
const style = look.style;

pub const start_size: [2]u32 = .{ 700, 694 };
pub const min_size: [2]u32 = .{ 480, 420 };
/// The same in every app.
pub const bar_height = 36;

pub fn edgeOf(W: f32) f32 {
    return if (W < 600) 20 else 30;
}

pub fn view(ui: *Ui, app: *App) void {
    const pal: Pal = .of(!app.isDark(), app.state().warm);
    app.bg = pal.bg;
    const W: f32 = @floatFromInt(ui.info.size[0]);
    const H: f32 = @floatFromInt(ui.info.size[1]);
    ui.column(.{});
    defer ui.end();
    _ = ui.place(W, H);

    look.element(ui, "paper");
    look.box(ui, .{ .x = 0, .y = 0, .w = W, .h = H }, .{ .fill = pal.bg });
    const paper = ui.handle("paper", .{ .x = 0, .y = 0, .w = W, .h = H });
    while (ui.dragged(paper)) |d| switch (d.phase) {
        .grab => {
            app.move_asked = true;
            app.menu = null;
        },
        else => {},
    };
    bar(ui, app, &pal, W);

    // What went wrong stays in sight until it is right again.
    const wrong: []const u8 = if (app.store.failed) "Couldn’t save changes. New alarms may not ring." else if (app.store.aside) "Unreadable clock data kept in Noon’s data folder." else "";
    const strip: f32 = if (wrong.len > 0) 40 else 0;
    if (strip > 0) {
        look.element(ui, "wrong");
        look.hair(ui, 0, H - strip, W, pal.hair);
        _ = put(ui, style(.medium, 12.5), wrong, edgeOf(W), H - strip / 2, .left, W - 2 * edgeOf(W), pal.hot);
    }
    var b: Body = .begin(ui, app, &pal, W, H - strip);
    switch (app.page) {
        .world => world.view(&b),
        .alarms => alarms.view(&b),
        .timer => timer.view(&b),
        .stopwatch => stopwatch.view(&b),
    }
    b.end();
    if (app.menu != null) over.view(ui, app, &pal, W);
}

fn bar(ui: *Ui, app: *App, pal: *const Pal, W: f32) void {
    const mid: f32 = bar_height / 2;
    look.element(ui, "bar");
    look.hair(ui, 0, bar_height - 1, W, pal.hair);
    const pad: f32 = 11;
    var x = edgeOf(W) - pad;
    for (std.enums.values(app_mod.Page)) |p| {
        const s = style(.medium, 13);
        const w = @ceil(look.wide(ui, s, p.title())) + 2 * pad;
        const r: Rect = .{ .x = x, .y = mid - 14, .w = w, .h = 28 };
        const h = ui.handle(p.title(), r);
        if (look.clicked(ui, h, r) and app.page != p) {
            app.goTo(p);
            ui.refresh();
        }
        look.element(ui, p.title());
        const over_ = h.hovered or h.held;
        if (over_) look.box(ui, r, .{ .radius = 6, .fill = if (h.held) pal.track.withAlpha(0.55) else pal.fade });
        const on = app.page == p;
        _ = put(ui, s, p.title(), x + w / 2, mid, .middle, null, if (on or over_) pal.ink else pal.sub);
        if (on) look.box(ui, .{ .x = x + pad, .y = bar_height - 2, .w = w - 2 * pad, .h = 2 }, .{ .radius = 1, .fill = pal.hot });
        x += w + 3;
    }
    const where: zui.ui.WindowButtons = .{ .width = W };
    if (ui.windowButtons(where, .{ .ink = pal.sub, .lit = pal.ink, .plate = pal.fade, .active = app.window.active, .maximized = app.window.maximized })) |which| app.button_asked = which;
    const r: Rect = .{ .x = W - where.room() - look.tools_gap - 31, .y = mid - 14, .w = 31, .h = 28 };
    const h = ui.handle("Options", r);
    if (look.clicked(ui, h, r)) {
        app.menu = if (app.menu == .options) null else .options;
        app.closeEdit();
        app.menu_at = .{ r.right(), bar_height - 2 };
        ui.refresh();
    }
    look.element(ui, "Options");
    const lit = h.hovered or h.held or app.menu == .options;
    if (lit) look.box(ui, r, .{ .radius = 6, .fill = if (h.held) pal.track.withAlpha(0.55) else pal.fade });
    look.symbol(ui, .more, r.x + 6, mid, 19, if (lit) pal.ink else pal.sub);
}

pub const Touch = struct { hit: bool = false, over: bool = false, held: bool = false };

/// The part under the bar, which scrolls. `y` is where the next thing goes.
pub const Body = struct {
    ui: *Ui,
    app: *App,
    pal: *const Pal,
    W: f32,
    x: f32,
    right: f32,
    y: f32,
    clip: Rect,
    /// The new row at the end is in this frame, so where the end is can be told.
    to_end: bool,

    fn begin(ui: *Ui, app: *App, pal: *const Pal, W: f32, H: f32) Body {
        const edge = edgeOf(W);
        const s = app.scrolls.getPtr(app.page);
        const clip: Rect = .{ .x = 0, .y = bar_height, .w = W, .h = @max(0, H - bar_height) };
        s.at = look.onPixel(ui.info.scale, std.math.clamp(s.at, 0, s.most));
        ui.list.pushClip(clip) catch |e| ui.fail(e);
        return .{ .ui = ui, .app = app, .pal = pal, .W = W, .x = edge, .right = W - edge, .y = bar_height + 26 - s.at, .clip = clip, .to_end = app.to_end };
    }
    fn end(b: *Body) void {
        const ui = b.ui;
        ui.list.popClip() catch |e| ui.fail(e);
        const s = b.app.scrolls.getPtr(b.app.page);
        const tall = b.y + s.at - b.clip.y + 24;
        const most = @max(0, tall - b.clip.h);
        if (most != s.most or b.to_end) {
            s.most = most;
            if (b.to_end) {
                s.at = most;
                b.app.to_end = false;
            }
            ui.refresh();
        }
        if (most <= 0) return;
        const track: Rect = .{ .x = b.clip.right() - 9, .y = b.clip.y + 6, .w = 5, .h = b.clip.h - 16 };
        const size = @max(28, track.h * b.clip.h / tall);
        const grip = ui.handle("scroll", .{ .x = b.clip.right() - 13, .y = track.y, .w = 13, .h = track.h });
        while (ui.dragged(grip)) |d| switch (d.phase) {
            .grab, .move => {
                s.at = std.math.clamp((d.y - size / 2 - track.y) / @max(1, track.h - size), 0, 1) * most;
                ui.refresh();
            },
            else => {},
        };
        look.element(ui, "scroll");
        const y = track.y + (track.h - size) * @min(1, s.at / most);
        look.box(ui, .{ .x = track.x, .y = y, .w = 5, .h = size }, .{ .radius = 2.5, .exponent = zui.draw.circle_exponent, .fill = if (grip.hovered or grip.held) b.pal.dim else b.pal.track });
    }

    /// Whether any of the next `h` is in sight.
    pub fn shows(b: *const Body, h: f32) bool {
        return b.y < b.clip.bottom() and b.y + h > b.clip.y;
    }
    /// Something to press, as far as it is in sight.
    pub fn touch(b: *Body, name: []const u8, n: u64, r: Rect) Touch {
        const top = @max(r.y, b.clip.y);
        const low = @min(r.bottom(), b.clip.bottom());
        if (low <= top) return .{};
        const part: Rect = .{ .x = r.x, .y = top, .w = r.w, .h = low - top };
        const h = look.handleN(b.ui, name, n, part);
        const hit = look.clicked(b.ui, h, part);
        if (hit) b.ui.refresh();
        return .{ .hit = hit, .over = h.hovered or h.held, .held = h.held };
    }

    pub const How = struct {
        /// The one to press first.
        solid: bool = false,
        /// At least so wide, so it doesn't move when its words change.
        wide: f32 = 0,
        off: bool = false,
        n: u64 = 0,
    };
    /// A button, its right edge at `right`. Gives back whether it was pressed and its left edge.
    pub fn button(b: *Body, id: []const u8, name: []const u8, right: f32, mid: f32, how: How) struct { hit: bool, left: f32 } {
        const s = style(.medium, 12.5);
        const w = @max(how.wide, @ceil(look.wide(b.ui, s, name)) + 26);
        const r: Rect = .{ .x = right - w, .y = mid - 14, .w = w, .h = 28 };
        const t: Touch = if (how.off) .{} else b.touch(id, how.n, r);
        look.elementN(b.ui, id, how.n);
        const p = b.pal;
        const ink = if (how.solid) p.bg else if (how.off) p.dim.withAlpha(0.6) else if (t.over) p.ink else p.txt;
        look.box(b.ui, r, .{
            .radius = 7,
            .fill = if (how.solid) (if (t.held) p.ink.withAlpha(0.8) else if (t.over) p.ink.withAlpha(0.88) else p.ink) else if (how.off) p.flat.withAlpha(0.5) else if (t.held) p.track else if (t.over) p.elev else p.flat,
            .border = .{ .width = if (how.solid) 0 else 1, .color = if (t.over) p.track else p.hair },
        });
        _ = put(b.ui, s, name, r.x + w / 2, mid, .middle, null, ink);
        return .{ .hit = t.hit, .left = r.x };
    }

    /// The big words at the top and the small ones under them. `end`: where the buttons begin.
    pub fn head(b: *Body, big: []const u8, small: []const u8, end_: f32) void {
        look.element(b.ui, "head");
        const s: zui.text.Style = .{ .face = look.Face.display.id(), .size = 26, .spacing = -1.0, .tabular = true };
        _ = put(b.ui, s, big, b.x, b.y + 15.5, .left, end_ - 16 - b.x, b.pal.ink);
        _ = put(b.ui, style(.text, 13.5), small, b.x, b.y + 46, .left, b.right - b.x, b.pal.sub);
        b.y += 56;
    }
    /// The same with digits as big as they get: "7:05", and small ones after it.
    pub fn digits(b: *Body, big: []const u8, tail: []const u8, small: []const u8, close: bool) void {
        const base = b.y + 41;
        look.element(b.ui, "digits");
        const s: zui.text.Style = .{ .face = look.Face.display.id(), .size = 46, .spacing = -2.3, .tabular = true };
        const w = look.stand(b.ui, s, big, b.x - 2, base, .left, b.pal.ink);
        const size: f32 = if (close) 28 else 23;
        _ = look.stand(b.ui, .{ .face = look.Face.medium.id(), .size = size, .spacing = if (close) -1.1 else -0.3, .tabular = true }, tail, b.x - 2 + w + @as(f32, if (close) 0 else 8), base, .left, b.pal.sub);
        look.element(b.ui, "under digits");
        _ = put(b.ui, style(.text, 13.5), small, b.x, b.y + 63, .left, b.right - b.x, b.pal.sub);
        b.y += 73;
    }

    /// The picture, as wide as the window and `high`. Gives back where it is, or null when it is
    /// out of sight.
    pub fn picture(b: *Body, pic: *glow.Picture, high: f32) Rect {
        const app = b.app;
        const s = b.ui.info.scale;
        const r: Rect = .{ .x = 0, .y = look.onPixel(s, b.y), .w = b.W, .h = high };
        b.y += high;
        const d = r.snap(s);
        pic.width = d.width();
        pic.height = d.height();
        pic.scale = s.factor();
        pic.light = b.pal.light;
        pic.warm = b.pal.warm;
        pic.side = b.x;
        if (r.bottom() <= b.clip.y or r.y >= b.clip.bottom()) return r;
        var hash: std.hash.Wyhash = .init(1);
        hash.update(std.mem.sliceAsBytes(pic.all[0..pic.steps]));
        hash.update(std.mem.sliceAsBytes(pic.one[0..pic.steps]));
        hash.update(std.mem.asBytes(&[_]u32{ pic.width, pic.height, pic.steps, s.per120, @bitCast(pic.side), @bitCast(pic.base), @bitCast(pic.top), @bitCast(pic.until orelse -1), @intFromBool(pic.light), @backingInt(pic.warm), @intFromBool(pic.line) }));
        const now = hash.final() | 1;
        if (now != app.painted) {
            app.painted = 0;
            app.painter.paint(pic) catch return r;
            app.painted = now;
            app.paints += 1;
        }
        look.element(b.ui, "picture");
        b.ui.list.image(.{ .rect = r, .image = .{ .pixels = app.painter.pixels, .width = pic.width, .height = pic.height, .id = now } }) catch |e| b.ui.fail(e);
        return r;
    }
    pub fn acrossOf(b: *const Body, t: f32) f32 {
        return b.x + t * (b.right - b.x);
    }

    /// A row begins: the line over it, unless it is the first.
    pub fn rule(b: *Body, name: []const u8, n: u64, first: bool) void {
        look.elementN(b.ui, name, n);
        if (!first) look.hair(b.ui, b.x, b.y, b.right - b.x, b.pal.hair);
    }

    /// A switch, its right edge at the page's. Whether it was pressed.
    pub fn switch_(b: *Body, name: []const u8, id: u32, mid: f32, on: bool) bool {
        const r: Rect = .{ .x = b.right - 36, .y = look.onPixel(b.ui.info.scale, mid - 10.5), .w = 36, .h = 21 };
        const t = b.touch(name, id, .{ .x = r.x - 6, .y = r.y - 6, .w = r.w + 12, .h = r.h + 12 });
        const k = b.app.knob(b.ui, id, on);
        look.elementN(b.ui, name, id);
        const off = if (t.over) b.pal.track.mix(b.pal.dim, 0.3) else b.pal.track;
        look.box(b.ui, r, .{ .radius = 10.5, .exponent = zui.draw.circle_exponent, .fill = off.mix(b.pal.hot, k) });
        look.circle(b.ui, r.x + 10.5 + 15 * k, r.y + 10.5, 7.5, .white);
        return t.hit;
    }
};

/// A time as big as its row lets it, "AM" smaller after it, its right edge or its left at `x`.
pub fn time(ui: *Ui, app: *const App, h: u32, m: u32, size: f32, x: f32, mid: f32, side: enum { left, right }, ink: Color, small: Color) f32 {
    var b: [8]u8 = undefined;
    const t = words.hm(h, m, app.twelve(), &b);
    const half = words.half(h, app.twelve());
    const s: zui.text.Style = .{ .face = look.Face.medium.id(), .size = size, .spacing = -0.035 * size, .tabular = true };
    const s2 = style(.medium, @round(size * 0.52));
    const gap = if (half.len > 0) size * 0.2 else 0;
    const w = look.wide(ui, s, t);
    const all = w + gap + if (half.len > 0) look.wide(ui, s2, "PM") else 0;
    const left = if (side == .left) x else x - all;
    const base = mid + size * 0.36;
    _ = look.stand(ui, s, t, left, base, .left, ink);
    if (half.len > 0) _ = look.stand(ui, s2, half, left + w + gap, base, .left, small);
    return all;
}

/// A field one line high with what is typed in it, `hint` while there is nothing.
pub fn field(ui: *Ui, pal: *const Pal, f: *const zui.Field, r: Rect, from: f32, hint: []const u8, active: bool) void {
    const s = style(.text, 13);
    const text = f.text();
    const mid = r.y + r.h / 2;
    const room: Rect = .{ .x = r.x + from, .y = r.y, .w = r.w - from - 9, .h = r.h };
    ui.list.pushClip(room) catch |e| ui.fail(e);
    defer ui.list.popClip() catch |e| ui.fail(e);
    const at = look.wide(ui, s, text[0..f.caret]);
    // The caret stays in sight.
    const x = room.x - @max(0, at - room.w + 3);
    if (active) {
        const p = f.range();
        if (p[0] != p[1]) {
            const a = look.wide(ui, s, text[0..p[0]]);
            look.box(ui, .{ .x = x + a, .y = mid - 9, .w = look.wide(ui, s, text[0..p[1]]) - a, .h = 18 }, .{ .radius = 3, .fill = pal.cool.withAlpha(0.35) });
        }
    }
    _ = if (text.len == 0) put(ui, s, hint, x, mid, .left, room.w, pal.dim) else put(ui, s, text, x, mid, .left, null, pal.ink);
    if (active and f.caret == f.mark) look.box(ui, .{ .x = look.onPixel(ui.info.scale, x + at), .y = mid - 8, .w = look.thin(ui), .h = 16 }, .{ .fill = pal.ink });
}

/// Puts the caret where a press at `x` in the field means: between two letters, never inside one.
pub fn place(ui: *Ui, f: *zui.Field, from: f32, x: f32) void {
    const s = style(.text, 13);
    const text = f.text();
    f.place(0, false);
    while (f.caret < text.len) {
        const left = f.caret;
        f.move(.on, .letter, false);
        const middle = (look.wide(ui, s, text[0..left]) + look.wide(ui, s, text[0..f.caret])) / 2;
        if (x - from < middle) return f.place(left, false);
    }
}
