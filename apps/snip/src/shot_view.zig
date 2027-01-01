//! What is seen while something is chosen: the frozen screen, dark where it isn't chosen, the line around what is, and the
//! bar at the bottom with the ways to take a picture. Nothing in the bar moves when the way is another one.

const std = @import("std");
const zui = @import("zui");
const choose = @import("choose.zig");
const kit = @import("kit.zig");
const look = @import("look.zig");
const App = @import("app.zig").App;
const Area = choose.Area;
const Color = zui.draw.Color;
const Image = zui.draw.canvas.Image;
const Rect = zui.draw.Rect;
const Ui = zui.Ui;
const put = kit.put;
const style = kit.style;

/// The dark over the screen is a list of tiles. When an edge is pulled, only those it goes through are painted again: all of a
/// large screen for each step of the mouse would be too slow. Smaller ones cost less to paint, but no more than so many may lie
/// along a side: zui keeps 64 changed parts apart (`Region.capacity`), and with more it paints nearly everything (`zig build
/// bench` shows it).
const along = 27;
fn tileOf(wide: [2]i32) i32 {
    return @max(64, @divFloor(@max(wide[0], wide[1]) + along * 32 - 1, along * 32) * 32);
}

pub fn view(ui: *Ui, app: *App) void {
    const m = app.moment orelse return;
    const c = &app.choose;
    const all = c.whole();
    // How dark it is around what is chosen.
    const dark: f32 = switch (c.way) {
        .screen, .colour => 0,
        .area => if (c.area == null) 0.28 else 0.5,
        .window => if (c.window == null) 0.28 else 0.5,
    };
    const much = app.slide(ui, &app.shade, dark);
    ground(ui, app, m.image(), if (c.way == .area) c.area orelse .{} else .{}, much);
    if (app.pointer and c.way != .colour) if (m.pointer) |*p| {
        kit.element(ui, "pointer");
        ui.list.image(.{ .rect = app.toUnits(p.place), .image = p.image() }) catch |e| ui.fail(e);
    };
    switch (c.way) {
        .area => if (c.area) |r| area(ui, app, r),
        .window => if (c.window) |i| window(ui, app, i),
        .screen => {
            kit.element(ui, "edge");
            const w = px(app, 3);
            kit.box(ui, app.toUnits(.{ .x0 = c.px(3), .y0 = c.px(3), .x1 = all.x1 - c.px(3), .y1 = all.y1 - c.px(3) }), .{ .border = .{ .width = w, .color = app.pal.cool } });
        },
        .colour => {},
    }
}
fn px(app: *const App, units: f32) f32 {
    return @as(f32, @floatFromInt(app.choose.px(units))) / app.scale;
}

fn ground(ui: *Ui, app: *App, image: Image, hole: Area, much: f32) void {
    const wide = app.choose.size;
    kit.element(ui, "screen");
    ui.list.image(.{ .rect = app.toUnits(app.choose.whole()), .image = image }) catch |e| return ui.fail(e);
    if (much == 0) return;
    const shade: Color = Color.black.withAlpha(much);
    const side = tileOf(wide);
    var y: i32 = 0;
    while (y < wide[1]) : (y += side) {
        var x: i32 = 0;
        while (x < wide[0]) : (x += side) {
            const r: Area = .{ .x0 = x, .y0 = y, .x1 = @min(wide[0], x + side), .y1 = @min(wide[1], y + side) };
            kit.elementN(ui, "dark", @as(u64, @intCast(y)) << 32 | @as(u32, @intCast(x)));
            const h = hole.meet(r);
            if (h.empty()) {
                kit.box(ui, app.toUnits(r), .{ .fill = shade });
            } else for ([_]Area{
                .{ .x0 = r.x0, .y0 = r.y0, .x1 = r.x1, .y1 = h.y0 },
                .{ .x0 = r.x0, .y0 = h.y1, .x1 = r.x1, .y1 = r.y1 },
                .{ .x0 = r.x0, .y0 = h.y0, .x1 = h.x0, .y1 = h.y1 },
                .{ .x0 = h.x1, .y0 = h.y0, .x1 = r.x1, .y1 = h.y1 },
            }) |q| if (!q.empty()) kit.box(ui, app.toUnits(q), .{ .fill = shade });
        }
    }
}
/// That part of it, without copying it.
fn part(of: Image, r: Area) Image {
    const stride = if (of.stride == 0) of.width else of.stride;
    const x: usize = @intCast(r.x0);
    const y: usize = @intCast(r.y0);
    const w: u32 = @intCast(r.width());
    const h: u32 = @intCast(r.height());
    return .{ .pixels = of.pixels[y * stride + x ..][0 .. (h - 1) * stride + w], .width = w, .height = h, .stride = @intCast(stride), .id = of.id *% 1_000_003 +% (y << 16 | x) };
}

fn area(ui: *Ui, app: *App, a: Area) void {
    const r = app.toUnits(a);
    const t = px(app, 1);
    kit.element(ui, "edge");
    // Four lines: one frame would have all that lies in it painted again.
    for ([_]Rect{
        .{ .x = r.x - t, .y = r.y - t, .w = r.w + 2 * t, .h = t },
        .{ .x = r.x - t, .y = r.bottom(), .w = r.w + 2 * t, .h = t },
        .{ .x = r.x - t, .y = r.y, .w = t, .h = r.h },
        .{ .x = r.right(), .y = r.y, .w = t, .h = r.h },
    }, 0..) |q, i| {
        kit.elementN(ui, "edge", i);
        kit.box(ui, q, .{ .fill = app.pal.cool });
    }
    // Not while a new one is drawn: they would only be in the way.
    const new = if (app.choose.drag) |d| d.sides == choose.Sides.none else false;
    if (!new) for ([_]f32{ r.y, r.y + r.h / 2, r.bottom() }, 0..) |y, j| for ([_]f32{ r.x, r.x + r.w / 2, r.right() }, 0..) |x, i| {
        if (i == 1 and j == 1) continue;
        // Those between two corners only where there is room.
        if (i == 1 and r.w < 90 or j == 1 and r.h < 90) continue;
        kit.elementN(ui, "dot", 3 * j + i);
        kit.circle(ui, x, y, 5.5, app.pal.cool);
        kit.circle(ui, x, y, 3.5, .white);
    };
    var b: [48]u8 = undefined;
    const words = std.fmt.bufPrint(&b, "{d} \u{d7} {d}", .{ a.width(), a.height() }) catch unreachable;
    const w = kit.tipWide(ui, words);
    const gap = 9;
    const h = kit.tip_high;
    const x = std.math.clamp(r.x, gap, @max(gap, app.screen[0] - gap - w));
    kit.element(ui, "size");
    // Above it, or below, or in it.
    if (r.y - gap - h >= gap) return kit.tip(ui, words, x, r.y - gap - h / 2);
    if (r.bottom() + gap + h <= app.screen[1] - gap) return kit.tip(ui, words, x, r.bottom() + gap + h / 2);
    kit.tip(ui, words, @max(x, r.x + gap), r.y + gap + h / 2);
}

/// All of the window, in front of everything else.
fn window(ui: *Ui, app: *App, i: usize) void {
    const m = app.moment.?;
    const w = app.choose.windows[i];
    const r = app.toUnits(w.place);
    const t = px(app, 2);
    kit.elementN(ui, "window", w.number);
    const round: f32 = if (w.round) m.round() else 0;
    if (m.pictureOf(i)) |image| {
        ui.list.image(.{ .rect = r, .image = image }) catch |e| ui.fail(e);
    } else {
        // Until it comes: what was seen of it.
        const q = w.place.meet(app.choose.whole());
        if (!q.empty()) kit.image(ui, app.toUnits(q), part(m.image(), q), round);
    }
    kit.element(ui, "edge");
    kit.box(ui, .{ .x = r.x - t, .y = r.y - t, .w = r.w + 2 * t, .h = r.h + 2 * t }, .{ .radius = if (round > 0) round + t else 0, .exponent = look.exponent, .border = .{ .width = t, .color = app.pal.cool } });
}

// ── what is under the mouse, closely ─────────────────────────────────────────────────────────

/// So many pixels are seen closely, each so much larger. An odd number: one is in the middle.
const count = 21;
const larger = 6;
/// On a screen with four pixels to a unit it is a little smaller than elsewhere.
const most_side = count * larger * 3;
pub const Near = struct {
    pixels: [most_side * most_side]u32 = undefined,
    of: ?[2]i32 = null,
    by: usize = 0,
    id: u64 = 1 << 32,
    tint: u24 = 0,
};

pub fn near(ui: *Ui, app: *App) void {
    const c = &app.choose;
    if (app.moment == null or app.mouse == null or !(c.way == .colour or c.close and c.way == .area and app.sketch.hand == .nothing)) return;
    if (app.onBar()) return;
    const g = app.ground orelse return;
    const n = &app.near;
    const p = c.spot;
    const by_px: usize = @intCast(@min(c.px(larger), most_side / count));
    const side_px = count * by_px;
    if (n.of == null or !std.meta.eql(n.of.?, p) or n.by != by_px) {
        n.of = p;
        n.by = by_px;
        n.id +%= 1;
        for (0..count) |j| {
            const row = n.pixels[j * by_px * side_px ..][0..side_px];
            for (0..count) |i| {
                const at = [2]i32{ p[0] + @as(i32, @intCast(i)) - count / 2, p[1] + @as(i32, @intCast(j)) - count / 2 };
                const v = if (c.whole().holds(at)) 0xff000000 | g.pixels[@as(usize, @intCast(at[1])) * g.width + @as(usize, @intCast(at[0]))] else 0xff000000;
                if (i == count / 2 and j == count / 2) n.tint = @truncate(v);
                @memset(row[i * by_px ..][0..by_px], v);
            }
            for (1..by_px) |k| @memcpy(n.pixels[(j * by_px + k) * side_px ..][0..side_px], row);
        }
    }
    const by = @as(f32, @floatFromInt(by_px)) / app.scale;
    const side = count * by;
    const gap = 22;
    const words_high: f32 = if (c.way == .colour) 8 + kit.tip_high + 4 else 0;
    const at = [2]f32{ @as(f32, @floatFromInt(p[0])) / app.scale, @as(f32, @floatFromInt(p[1])) / app.scale };
    const x = kit.onPixel(ui, if (at[0] + gap + side <= app.screen[0]) at[0] + gap else at[0] - gap - side);
    const y = kit.onPixel(ui, if (at[1] + gap + side + words_high <= app.screen[1]) at[1] + gap else at[1] - gap - side - words_high);
    kit.element(ui, "close");
    kit.image(ui, .{ .x = x, .y = y, .w = side, .h = side }, .{ .pixels = n.pixels[0 .. side_px * side_px], .width = @intCast(side_px), .height = @intCast(side_px), .id = n.id }, look.window_round);
    const t = px(app, 1.5);
    kit.box(ui, .{ .x = x - t, .y = y - t, .w = side + 2 * t, .h = side + 2 * t }, .{ .radius = look.window_round + t, .exponent = look.exponent, .border = .{ .width = t, .color = app.pal.cool } });
    const thin = px(app, 1);
    const mid = count / 2 * by;
    kit.box(ui, .{ .x = x + mid - thin, .y = y + mid - thin, .w = by + 2 * thin, .h = by + 2 * thin }, .{ .border = .{ .width = thin, .color = app.pal.cool } });
    if (c.way != .colour) return;
    const tint = n.tint;
    var b: [7]u8 = undefined;
    const words = std.fmt.bufPrint(&b, "#{X:0>6}", .{tint}) catch unreachable;
    const w = kit.tipWide(ui, words) + 20;
    const left = @round(x + (side - w) / 2);
    const line = y + side + 8 + kit.tip_high / 2;
    kit.plate(ui, .{ .x = left, .y = line - 12, .w = 24, .h = 24 }, .hex(0x1b2433));
    kit.tip(ui, words, left + 20, line);
    kit.circle(ui, left + 12, line, 7, .white);
    kit.circle(ui, left + 12, line, 6, .hex(tint));
}

// ── the bar ──────────────────────────────────────────────────────────────────────────────────

const high = 48;
const pad = 9;
/// Beside the lines between its parts.
const air = 12;
const names = [_][]const u8{ "Area", "Window", "Screen", "Colour" };
const hints = [_][]const u8{ "Drag to choose an area", "Click a window", "Click anywhere", "Click a colour" };
const pointer_words = "Show pointer";

const Sizes = struct { ways: f32, pointer: f32, slot: f32, all: f32 };
fn sizes(fonts: *const zui.text.Fonts) Sizes {
    var s: Sizes = .{ .ways = kit.choicesWide(fonts, &names), .pointer = @ceil(kit.wide(fonts, style(.text, 14), pointer_words)) + 10 + 36, .slot = 0, .all = 0 };
    for (hints) |h| s.slot = @max(s.slot, @ceil(kit.wide(fonts, style(.text, 14), h)));
    s.all = pad + s.ways + 2 * air + s.pointer + 2 * air + s.slot + air + 28 + pad;
    return s;
}

/// Where it is on the screen: above the panel or the dock, if one is at the bottom.
pub fn rectOf(app: *const App) Rect {
    const w = sizes(app.fonts).all;
    const below: f32 = if (app.moment) |m| @max(0, app.screen[1] - @as(f32, @floatFromInt(m.room.y1)) / app.scale) else 0;
    return .{ .x = @round((app.screen[0] - w) / 2), .y = @round(app.screen[1] - (if (below > 0) below + 16 else 24) - high), .w = w, .h = high };
}

pub fn bar(ui: *Ui, app: *App) void {
    const seen = app.slide(ui, &app.bar, if (app.bare()) 0 else 1);
    if (seen == 0) return;
    const from = ui.list.commands.items.len;
    defer kit.dim(ui, from, seen);
    const r = rectOf(app);
    const p = &app.pal;
    const c = &app.choose;
    kit.ground(ui, app, r);
    const q = sizes(ui.fonts);
    const mid = r.y + r.h / 2;
    var x = r.x + pad;
    const now: usize = @backingInt(c.way);
    if (kit.choices(ui, app, "way", x, mid, &names, now, &app.slide_ways)) |i| app.go(@fromBackingInt(@intCast(i)));
    x += q.ways + air;
    kit.element(ui, "parts");
    kit.line(ui, app, x, mid);
    x += air;
    // The words belong to the switch.
    const said = kit.press(ui, "words", .{ .x = x, .y = mid - 15, .w = q.pointer - 36, .h = 30 }).hit;
    kit.element(ui, "words");
    _ = put(ui, style(.text, 14), pointer_words, x, mid, .left, null, p.txt);
    if (kit.toggle(ui, app, "pointer", x + q.pointer - 36, mid, &app.knob, app.pointer) or said) app.setPointer(!app.pointer);
    x += q.pointer + air;
    kit.element(ui, "parts 2");
    kit.line(ui, app, x, mid);
    x += air;
    const slot: Rect = .{ .x = x, .y = mid - 15, .w = q.slot, .h = 30 };
    if (c.way == .area and c.area != null) {
        const h = kit.press(ui, "take", slot);
        kit.element(ui, "now");
        kit.plate(ui, slot, p.hot);
        _ = put(ui, style(.medium, 13), "Capture", slot.x + slot.w / 2, mid, .middle, null, p.hot_ink);
        if (h.hit) app.take();
    } else {
        kit.element(ui, "now");
        _ = put(ui, style(.text, 14), hints[now], slot.x + slot.w / 2, mid, .middle, null, p.sub);
    }
    if (kit.small(ui, app, "close", .close, r.right() - pad - 28, mid)) app.leave();
}
