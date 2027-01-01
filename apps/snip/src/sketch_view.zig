//! What is seen while somebody draws on a picture: what was drawn, the row of tools beside the area, the colours round
//! the mouse. What all of it does is in sketch.zig.
//!
//! The row's parts never change their places: another tool only changes what is in the part for its kinds.

const std = @import("std");
const zui = @import("zui");
const ink = @import("ink.zig");
const kit = @import("kit.zig");
const look = @import("look.zig");
const sketch = @import("sketch.zig");
const App = @import("app.zig").App;
const Sketch = sketch.Sketch;
const Color = zui.draw.Color;
const Rect = zui.draw.Rect;
const Tool = ink.Tool;
const Ui = zui.Ui;
const style = kit.style;

const Word = struct { []const u8, kit.Sign };
fn wordOf(t: Tool) Word {
    return switch (t) {
        .arrow => .{ "Arrow", .ink_arrow },
        .box => .{ "Box", .ink_box },
        .pen => .{ "Pen", .ink_pen },
        .marker => .{ "Marker", .ink_marker },
        .words => .{ "Text", .ink_words },
        .number => .{ "Number", .ink_number },
        .cover => .{ "Hide", .ink_cover },
    };
}
/// In the order of `ink.ways`.
fn waysOf(t: Tool) []const Word {
    return switch (t) {
        .arrow => &.{ .{ "Arrow", .way_one }, .{ "Arrow at both ends", .way_both }, .{ "Line", .way_line } },
        .box => &.{ .{ "Frame", .way_frame }, .{ "Oval", .way_oval }, .{ "Filled", .way_full } },
        .pen => &.{ .{ "Smooth", .way_smooth }, .{ "With an arrow", .way_smooth_arrow } },
        .marker => &.{ .{ "Free", .way_free }, .{ "Straight", .way_straight } },
        .words => &.{ .{ "Plain", .way_plain }, .{ "On a label", .way_label } },
        .number => &.{ .{ "Filled", .way_number }, .{ "Ring", .way_ring } },
        .cover => &.{ .{ "Tiles", .way_tiles }, .{ "One colour", .way_cover } },
    };
}

pub fn view(ui: *Ui, app: *App, s: *Sketch) void {
    if (s.area == null) return;
    const place = s.place();
    drawn(ui, app, s, place);
    if (s.busy) return;
    held(ui, app, s);
    row(ui, app, s);
    if (app.page != null) foot(ui, app, s);
    atMouse(ui, app, s);
    if (s.warned) {
        const r = s.row(app);
        const words = if (app.page == null) "Press Escape again to stop. What you drew is lost." else "Press Escape again to close. What you drew is lost.";
        named(ui, words, r.x + r.w / 2, if (r.y > 40) r.y - 20 else r.bottom() + 20, app.screen[0]);
    }
}

fn drawn(ui: *Ui, app: *App, s: *Sketch, place: Rect) void {
    kit.clip(ui, place);
    defer kit.unclip(ui);
    for (s.things.items, 0..) |t, i| {
        kit.elementN(ui, "drawn", t.key);
        var now = t;
        const typed = s.typing != null and s.picked == i;
        if (typed) now.words = s.field.text();
        ink.paint(&ui.list, ui.fonts, &now, s.view, if (app.ground) |*g| g else null) catch |e| return ui.fail(e);
        if (typed) caret(ui, app, s, &now);
    }
}
fn caret(ui: *Ui, app: *App, s: *Sketch, t: *const ink.Thing) void {
    const words = s.field.text();
    const r = s.view.rectTo(t.bounds(s.view.per));
    const at = s.view.to(t.a)[0];
    const along = struct {
        fn of(u: *Ui, k: *Sketch, q: *const ink.Thing, upto: []const u8) f32 {
            return ink.measure(u.fonts, q, upto, k.view.per) * k.view.by;
        }
    }.of;
    const sel = s.field.range();
    const in = r.h * 0.14;
    if (sel[0] != sel[1]) {
        const a = along(ui, s, t, words[0..sel[0]]);
        kit.box(ui, .{ .x = at + a, .y = r.y + in, .w = along(ui, s, t, words[0..sel[1]]) - a, .h = r.h - 2 * in }, .{ .radius = 3, .fill = app.pal.cool.withAlpha(0.35) });
        return;
    }
    // White beside dark: it is seen on any picture.
    const x = kit.onPixel(ui, at + along(ui, s, t, words[0..s.field.caret]));
    const w = 2 * kit.thin(ui);
    kit.box(ui, .{ .x = x + w, .y = r.y + in, .w = kit.thin(ui), .h = r.h - 2 * in }, .{ .fill = Color.black.withAlpha(0.6) });
    kit.box(ui, .{ .x = x, .y = r.y + in, .w = w, .h = r.h - 2 * in }, .{ .fill = .white });
}

/// A line round what is picked, and where it can be taken.
fn held(ui: *Ui, app: *App, s: *Sketch) void {
    const t = &s.things.items[s.picked orelse return];
    kit.element(ui, "held");
    if (t.tool != .arrow) {
        const r = ink.grown(s.view.rectTo(t.bounds(s.view.per)), 5);
        const thin = kit.thin(ui);
        kit.box(ui, ink.grown(r, thin), .{ .radius = look.inner + thin, .border = .{ .width = thin, .color = Color.black.withAlpha(0.35) } });
        kit.box(ui, r, .{ .radius = look.inner, .border = .{ .width = thin, .color = app.pal.cool } });
    }
    if (s.typing != null) return;
    var buf: [4]ink.Grip = undefined;
    for (t.grips(&buf)) |g| {
        const p = s.view.to(g.at);
        kit.circle(ui, p[0], p[1], 6.5, app.pal.cool);
        kit.circle(ui, p[0], p[1], 5, .white);
    }
}

/// How wide each part of the row is, and the air on both sides of the line between two.
const step = 30;
const gap = 11;
const kinds = 96;
const dot = 22;
comptime {
    const buttons = 7 * step - 2;
    std.debug.assert(sketch.row_wide == 2 * 8 + buttons + kinds + 5 * dot + 4 + 28 + 3 * dot + 2 * step - 2 + 4 * (2 * gap));
}

fn row(ui: *Ui, app: *App, s: *Sketch) void {
    const p = &app.pal;
    const r = s.row(app);
    const mid = r.y + r.h / 2;
    const now = s.shown();
    kit.ground(ui, app, r);
    var tip: ?struct { []const u8, f32 } = null;
    var b: [40]u8 = undefined;
    var x = r.x + 8;
    for (std.enums.values(Tool)) |t| {
        const word = wordOf(t);
        const q: Rect = .{ .x = x, .y = mid - 14, .w = 28, .h = 28 };
        const h = kit.press(ui, word[0], q);
        kit.element(ui, word[0]);
        const on = now.held and now.tool == t;
        if (on or h.down) kit.plate(ui, q, p.on) else if (h.over) kit.plate(ui, q, p.over);
        kit.sign(ui, app, word[1], x + 14, mid, if (on or h.over) p.ink else p.sub);
        if (h.over) tip = .{ std.fmt.bufPrint(&b, "{s} ({c})", .{ word[0], Sketch.letterOf(t) }) catch word[0], x + 14 };
        if (h.hit) s.take(app, t);
        x += step;
    }
    x += gap - 2;
    kit.element(ui, "lines");
    kit.line(ui, app, x, mid);
    x += gap;

    // What the tool can be.
    const ways = waysOf(now.tool);
    const box: Rect = .{ .x = x, .y = mid - 14, .w = kinds, .h = 28 };
    kit.element(ui, "kinds");
    kit.box(ui, box, .{ .radius = look.inner + 2, .exponent = look.exponent, .fill = p.flat });
    const n: f32 = @floatFromInt(ways.len);
    const wide = (kinds - 4 - 2 * (n - 1)) / n;
    if (s.kinds_of != now.tool) {
        s.kinds_of = now.tool;
        s.kind.jump(@floatFromInt(now.way)) catch {};
    }
    const at = app.slide(ui, &s.kind, @floatFromInt(now.way));
    kit.plate(ui, .{ .x = x + 2 + at * (wide + 2), .y = box.y + 2, .w = wide, .h = 24 }, p.on);
    for (ways, 0..) |word, i| {
        const q: Rect = .{ .x = x + 2 + @as(f32, @floatFromInt(i)) * (wide + 2), .y = box.y, .w = wide, .h = box.h };
        const h = kit.pressN(ui, "kind", i, q);
        kit.sign(ui, app, word[1], q.x + wide / 2, mid, if (i == now.way or h.over) p.ink else p.sub);
        if (h.over) tip = .{ word[0], q.x + wide / 2 };
        if (h.hit) s.setWay(app, @intCast(i));
    }
    x += kinds + gap;
    kit.element(ui, "lines");
    kit.line(ui, app, x, mid);
    x += gap;

    var known = false;
    for (sketch.colours, 0..) |c, i| {
        const h = kit.pressN(ui, "colour", i, .{ .x = x, .y = mid - 15, .w = dot, .h = 30 });
        kit.elementN(ui, "colour", i);
        const on = c == now.colour;
        known = known or on;
        if (on) {
            kit.circle(ui, x + dot / 2, mid, 9.5, p.ink);
            kit.circle(ui, x + dot / 2, mid, 8, p.pop);
        }
        kit.circle(ui, x + dot / 2, mid, if (on) 6.5 else if (h.over) 8 else 7, .hex(c));
        if (h.hit) s.setColour(app, c);
        x += dot;
    }
    x += 4;
    {
        // One that was taken from the picture is shown in it.
        const q: Rect = .{ .x = x, .y = mid - 14, .w = 28, .h = 28 };
        const h = kit.press(ui, "pipette", q);
        kit.element(ui, "pipette");
        const on = s.pipette or !known;
        if (on or h.down) kit.plate(ui, q, p.on) else if (h.over) kit.plate(ui, q, p.over);
        kit.signWith(ui, app, .ink_pipette, x + 14, mid, if (on or h.over) p.ink else p.sub, if (known) p.cool else .hex(now.colour));
        if (h.over) tip = .{ "Take a colour from the picture", x + 14 };
        if (h.hit) s.pick(app);
        x += 28 + gap;
    }
    kit.element(ui, "lines");
    kit.line(ui, app, x, mid);
    x += gap;

    for (sketch.thicks, [_][]const u8{ "Thin", "Medium", "Thick" }, 0..) |t, word, i| {
        const h = kit.pressN(ui, "thick", i, .{ .x = x, .y = mid - 15, .w = dot, .h = 30 });
        kit.elementN(ui, "thick", i);
        const on = nearest(now.thick) == i;
        kit.circle(ui, x + dot / 2, mid, 2.5 + 1.5 * @as(f32, @floatFromInt(i)), if (on) p.ink else if (h.over) p.sub else p.dim);
        if (h.over) tip = .{ std.fmt.bufPrint(&b, "{s} (wheel)", .{word}) catch word, x + dot / 2 };
        if (h.hit) s.setThick(app, t);
        x += dot;
    }
    x += gap;
    kit.element(ui, "lines");
    kit.line(ui, app, x, mid);
    x += gap;

    for ([_][]const u8{ "Undo", "Redo" }, [_]kit.Sign{ .ink_undo, .ink_redo }, [_][]const u8{ "Undo (Ctrl+Z)", "Redo (Ctrl+Shift+Z)" }, [_]bool{ s.steps.items.len > 0, s.undone.items.len > 0 }, 0..) |name, sign, word, can, i| {
        const q: Rect = .{ .x = x, .y = mid - 14, .w = 28, .h = 28 };
        const h = kit.press(ui, name, q);
        kit.element(ui, name);
        if (can and h.over) kit.plate(ui, q, if (h.down) p.on else p.over);
        kit.sign(ui, app, sign, x + 14, mid, if (!can) p.dim else if (h.over) p.ink else p.sub);
        if (h.over) tip = .{ word, x + 14 };
        if (h.hit) if (i == 0) s.undo(app) else s.redo(app);
        x += step;
    }
    // Away from the area, so that it covers nothing that is drawn on.
    if (tip) |w| if (s.hand == .nothing) named(ui, w[0], w[1], if (r.y < s.place().y and r.y > 30 or r.bottom() + 30 > app.screen[1]) r.y - 16 else r.bottom() + 16, app.screen[0]);
}
fn nearest(thick: f32) usize {
    return if (thick <= 2.5) 0 else if (thick <= 5.5) 1 else 2;
}
/// Words on a dark plate, their middle at `x`.
fn named(ui: *Ui, words: []const u8, x: f32, mid: f32, screen: f32) void {
    const w = kit.tipWide(ui, words);
    kit.element(ui, "name");
    kit.tip(ui, words, std.math.clamp(@round(x - w / 2), 4, @max(4, screen - w - 4)), mid);
}

/// Below a picture that was saved.
fn foot(ui: *Ui, app: *App, s: *Sketch) void {
    const p = &app.pal;
    const r = app.foot();
    const mid = r.y + r.h / 2;
    kit.ground(ui, app, r);
    _ = kit.put(ui, style(.text, 14), "The first picture stays as it is.", r.x + 16, mid, .left, r.w - 16 - 140, p.sub);
    const save: Rect = .{ .x = r.right() - 9 - 28 - 10 - 84, .y = mid - 15, .w = 84, .h = 30 };
    const h = kit.press(ui, "save", save);
    kit.element(ui, "save");
    kit.plate(ui, save, if (s.any()) p.hot else p.on);
    _ = kit.put(ui, style(.medium, 13), "Save", save.x + save.w / 2, mid, .middle, null, if (s.any()) p.hot_ink else p.dim);
    if (kit.small(ui, app, "close", .close, r.right() - 9 - 28, mid)) return app.leave();
    if (h.hit) app.take();
}

/// What goes with the mouse.
fn atMouse(ui: *Ui, app: *App, s: *Sketch) void {
    if (s.ring) |c| {
        kit.element(ui, "ring");
        const on = s.mouse orelse .{ -1000, -1000 };
        const now = s.shown().colour;
        for (sketch.ring_colours, 0..) |colour, i| {
            const p = Sketch.ringPlace(c, i);
            const over = ink.length(ink.minus(p, on)) <= sketch.ring_round + 3;
            const r: f32 = if (over) sketch.ring_round + 2 else sketch.ring_round;
            kit.circle(ui, p[0], p[1] + 1, r + 2, Color.black.withAlpha(0.35));
            kit.circle(ui, p[0], p[1], r + 1, .hex(0x1b2022));
            kit.circle(ui, p[0], p[1], r - 1, .hex(colour));
            if (colour == now) kit.circle(ui, p[0], p[1], 3.5, ink.inkOn(colour));
        }
        return;
    }
    const m = s.mouse orelse return;
    if (s.pipette and s.place().contains(m[0], m[1]) and !s.row(app).contains(m[0], m[1])) {
        const g = app.ground orelse return;
        const p = s.view.back(m);
        const c = g.at(p[0], p[1]);
        const x = if (m[0] + 130 < app.screen[0]) m[0] + 24 else m[0] - 110;
        const y = if (m[1] + 40 < app.screen[1]) m[1] + 24 else m[1] - 24;
        kit.element(ui, "dab");
        kit.circle(ui, x, y, 11, .hex(0x1b2022));
        kit.circle(ui, x, y, 10, .white);
        kit.circle(ui, x, y, 8.5, .hex(c));
        var b: [7]u8 = undefined;
        kit.tip(ui, std.fmt.bufPrint(&b, "#{X:0>6}", .{c}) catch unreachable, x + 16, y);
        return;
    }
    if (s.thick_until > app.time) {
        const now = s.shown();
        const r = (if (now.tool == .marker) 10 + 2 * now.thick else now.thick) / 2;
        kit.element(ui, "thick at the mouse");
        kit.circle(ui, m[0], m[1], r + 2.5, Color.black.withAlpha(0.5));
        kit.circle(ui, m[0], m[1], r + 1.5, .white);
        kit.circle(ui, m[0], m[1], r, .hex(now.colour));
    }
}
