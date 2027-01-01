//! What the bars are drawn with: words, grounds, signs, and the few controls. In the way of RyOS's panel.

const std = @import("std");
const zui = @import("zui");
const look = @import("look.zig");
const signs = @import("signs.zig");
const App = @import("app.zig").App;
pub const Face = @import("fonts.zig").Face;
pub const Sign = signs.Name;

const draw = zui.draw;
const text = zui.text;
const Ui = zui.Ui;
const Rect = draw.Rect;
const Color = draw.Color;
const Track = zui.motion.Track;

pub const Side = enum { left, middle, right };

pub fn style(face: Face, size: f32) text.Style {
    return .{ .face = face.id(), .size = size, .spacing = -0.07, .tabular = true };
}
pub fn wide(fonts: *const text.Fonts, s: text.Style, w: []const u8) f32 {
    return text.measure(fonts, s, w);
}

/// One line, its middle at `mid`: from `x`, round it, or up to it. Cut with "…" past `room`. Gives back its width.
pub fn put(ui: *Ui, s: text.Style, w: []const u8, x: f32, mid: f32, side: Side, room: ?f32, color: Color) f32 {
    if (w.len == 0 or (room != null and room.? <= 0)) return 0;
    const full = text.measure(ui.fonts, s, w);
    const width = @min(full, room orelse full);
    const at = onPixel(ui, switch (side) {
        .left => x,
        .middle => x - width / 2,
        .right => x - width,
    });
    _ = text.render.addMeasured(&ui.list, ui.fonts, s, at, mid - ui.fonts.get(s.face).lineHeight(s.size) / 2, color, w, full, room) catch |e| ui.fail(e);
    return width;
}

/// The nearest place a device pixel starts, in units.
pub fn onPixel(ui: *Ui, at: f32) f32 {
    return ui.info.scale.snap(at) / ui.info.scale.factor();
}
/// A line one device pixel thick, two on a sharper screen.
pub fn thin(ui: *Ui) f32 {
    const f = ui.info.scale.factor();
    return @max(1, @floor(f)) / f;
}

pub fn element(ui: *Ui, name: []const u8) void {
    ui.list.element(zui.ui.id.of(ui.scopeId(), name)) catch |e| ui.fail(e);
}
pub fn elementN(ui: *Ui, name: []const u8, n: u64) void {
    ui.list.element(zui.ui.id.ofValue(zui.ui.id.of(ui.scopeId(), name), n)) catch |e| ui.fail(e);
}

pub fn box(ui: *Ui, r: Rect, s: draw.BoxStyle) void {
    ui.list.box(r, s, null) catch |e| ui.fail(e);
}
/// A ground with the small corners.
pub fn plate(ui: *Ui, r: Rect, c: Color) void {
    box(ui, r, .{ .radius = look.inner, .exponent = look.exponent, .fill = c });
}
pub fn circle(ui: *Ui, x: f32, y: f32, radius: f32, c: Color) void {
    box(ui, .{ .x = x - radius, .y = y - radius, .w = 2 * radius, .h = 2 * radius }, .{ .radius = radius, .exponent = draw.circle_exponent, .fill = c });
}
pub fn clip(ui: *Ui, r: Rect) void {
    ui.list.pushClip(r) catch |e| ui.fail(e);
}
pub fn unclip(ui: *Ui) void {
    ui.list.popClip() catch |e| ui.fail(e);
}
pub fn image(ui: *Ui, r: Rect, of: draw.canvas.Image, radius: f32) void {
    ui.list.image(.{ .rect = r, .image = of, .radius = radius, .exponent = look.exponent }) catch |e| ui.fail(e);
}

/// What was drawn from the command `from` on is seen so much less.
pub fn dim(ui: *Ui, from: usize, much: f32) void {
    if (much >= 1) return;
    for (ui.list.commands.items[from..]) |*c| switch (c.*) {
        .box => |*b| {
            b.style.fill = b.style.fill.fade(much);
            b.style.border.color = b.style.border.color.fade(much);
            if (b.shadow) |*q| q.color = q.color.fade(much);
        },
        .text => |*q| q.color = q.color.fade(much),
        .image => |*q| q.opacity *= much,
        else => {},
    };
}

/// A sign, its middle at `x`, `y`. The coloured part is `blue`.
pub fn signWith(ui: *Ui, app: *App, name: Sign, x: f32, y: f32, ink: Color, blue: Color) void {
    const f = ui.info.scale.factor();
    const of = app.signs.get(name, @intFromFloat(@round(signs.sizeOf(name) * f)), ink.withAlpha(1), blue.withAlpha(1)) catch |e| return ui.fail(e);
    const side = @as(f32, @floatFromInt(of.width)) / f;
    ui.list.image(.{ .rect = .{ .x = onPixel(ui, x - side / 2), .y = onPixel(ui, y - side / 2), .w = side, .h = side }, .image = of, .opacity = ink.a }) catch |e| ui.fail(e);
}
pub fn sign(ui: *Ui, app: *App, name: Sign, x: f32, y: f32, ink: Color) void {
    signWith(ui, app, name, x, y, ink, app.pal.cool);
}

// ── what can be pressed ──────────────────────────────────────────────────────────────────────

pub const Press = struct { over: bool, down: bool, hit: bool };

pub fn press(ui: *Ui, name: []const u8, r: Rect) Press {
    const h = ui.handle(name, r);
    var hit = false;
    while (ui.dragged(h)) |d| if (d.phase == .release and r.contains(d.x, d.y)) {
        hit = true;
    };
    return .{ .over = h.hovered, .down = h.held, .hit = hit };
}
pub fn pressN(ui: *Ui, name: []const u8, n: u64, r: Rect) Press {
    var b: [64]u8 = undefined;
    return press(ui, std.fmt.bufPrint(&b, "{s}{x}", .{ name, n }) catch name, r);
}

/// A name or a few words on a dark plate, from `x` on. Dark by day too: it can lie over anything.
pub fn tip(ui: *Ui, words: []const u8, x: f32, mid: f32) void {
    const w = tipWide(ui, words);
    const r: Rect = .{ .x = onPixel(ui, x), .y = onPixel(ui, mid - tip_high / 2.0), .w = w, .h = tip_high };
    plate(ui, r, .hex(0x1b2433));
    _ = put(ui, tip_style, words, r.x + 7, r.y + tip_high / 2.0, .left, null, .white);
}
pub fn tipWide(ui: *Ui, words: []const u8) f32 {
    return @ceil(wide(ui.fonts, tip_style, words)) + 14;
}
const tip_style = style(.text, 12);
pub const tip_high = 20;

/// A small button with a sign, 28 × 28.
pub fn small(ui: *Ui, app: *App, name: []const u8, which: Sign, x: f32, mid: f32) bool {
    const r: Rect = .{ .x = x, .y = mid - 14, .w = 28, .h = 28 };
    const p = press(ui, name, r);
    element(ui, name);
    if (p.over or p.down) plate(ui, r, app.pal.on);
    sign(ui, app, which, x + 14, mid, if (p.over) app.pal.ink else app.pal.sub);
    return p.hit;
}

pub fn toggle(ui: *Ui, app: *App, name: []const u8, x: f32, mid: f32, track: *Track, on: bool) bool {
    const r: Rect = .{ .x = x, .y = mid - 10, .w = 36, .h = 20 };
    const p = press(ui, name, r);
    const t = app.slide(ui, track, if (on) 1 else 0);
    element(ui, name);
    box(ui, r, .{ .radius = 10, .exponent = draw.circle_exponent, .fill = app.pal.off.mix(app.pal.hot, t) });
    circle(ui, x + 10 + 16 * t, mid, 7, Color.white.mix(app.pal.hot_ink, t));
    return p.hit;
}

/// Choices beside each other. One plate marks the choice, and slides to a new one.
pub const Slide = struct { x: Track = .{}, w: Track = .{}, ready: bool = false };
const word_style = style(.medium, 13);
const word_air = 12;

pub fn choicesWide(fonts: *const text.Fonts, names: []const []const u8) f32 {
    var w: f32 = 4 + 2 * @as(f32, @floatFromInt(names.len - 1));
    for (names) |n| w += wide(fonts, word_style, n) + 2 * word_air;
    return @ceil(w);
}
/// Gives back a new choice.
pub fn choices(ui: *Ui, app: *App, name: []const u8, left: f32, mid: f32, names: []const []const u8, now: usize, s: *Slide) ?usize {
    const r: Rect = .{ .x = left, .y = mid - 15, .w = choicesWide(ui.fonts, names), .h = 30 };
    element(ui, name);
    box(ui, r, .{ .radius = look.inner + 2, .exponent = look.exponent, .fill = app.pal.flat });
    var place: [8][2]f32 = undefined;
    var x = r.x + 2;
    var new: ?usize = null;
    for (names, 0..) |n, i| {
        place[i] = .{ x, wide(ui.fonts, word_style, n) + 2 * word_air };
        if (pressN(ui, name, i, .{ .x = x, .y = r.y, .w = place[i][1], .h = r.h }).hit) new = i;
        x += place[i][1] + 2;
    }
    if (!s.ready) {
        s.x.jump(place[now][0]) catch {};
        s.w.jump(place[now][1]) catch {};
        s.ready = true;
    }
    plate(ui, .{ .x = app.slide(ui, &s.x, place[now][0]), .y = r.y + 2, .w = app.slide(ui, &s.w, place[now][1]), .h = 26 }, app.pal.on);
    for (names, 0..) |n, i| _ = put(ui, word_style, n, place[i][0] + place[i][1] / 2, mid, .middle, null, if (i == now) app.pal.ink else app.pal.sub);
    return if (new != null and new.? != now) new else null;
}

/// What lies under a bar: its ground, edge and shadow.
pub fn ground(ui: *Ui, app: *App, r: Rect) void {
    const p = &app.pal;
    element(ui, "ground");
    ui.list.box(r, .{ .radius = look.round, .exponent = look.exponent, .fill = p.pop }, .{ .dy = look.shadow.down, .blur = look.shadow.blur, .color = p.shade }) catch |e| ui.fail(e);
    const t = thin(ui);
    box(ui, .{ .x = r.x - t, .y = r.y - t, .w = r.w + 2 * t, .h = r.h + 2 * t }, .{ .radius = look.round + t, .exponent = look.exponent, .border = .{ .width = t, .color = p.edge } });
}
/// The line between two parts of a bar.
pub fn line(ui: *Ui, app: *App, x: f32, mid: f32) void {
    box(ui, .{ .x = onPixel(ui, x), .y = mid - 10, .w = thin(ui), .h = 20 }, .{ .fill = app.pal.hair });
}
