//! The list of what was copied, and the field that finds something in it.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const look = @import("look.zig");
const words_mod = @import("notify_words.zig");
const launcher = @import("launcher.zig");
const picture = @import("clip_picture.zig");
const Item = @import("clip.zig").Item;
const App = @import("app.zig").App;

const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const put = kit.put;
const style = kit.style;

const wide = 412;
const field_high = 8 + 38 + 6;
/// Beside the rows: nothing on the left, the scroll bar on the right.
const side = 4;
const row_wide = wide - 2 * side;
const in = 12;
const gap = 12;
const time_wide = 46;
/// A colour, in front of its words.
const swatch = 16;
const size = 14;
const line: f32 = 19.6;
/// Between two rows.
const between = 2;

pub fn sizeOf(app: *const App) [2]f32 {
    return .{ wide, @min(580, app.screen[1] - 64) };
}

fn roomOf(i: *const Item) f32 {
    return row_wide - 2 * in - gap - time_wide - if (i.color != null) @as(f32, swatch + gap) else 0;
}
/// Whether the preview is shown; a picture too large for one is only named.
fn shot(i: *const Item) bool {
    return i.facts.what == .picture and i.facts.form(.preview) != null and i.preview.state != .broken;
}
fn highOf(app: *App, i: *Item) f32 {
    if (shot(i)) return picture.high + 16;
    if (i.facts.what == .picture) return 38;
    const lay = i.lay.of(app.fonts.?, &i.seen, size, roomOf(i), 2);
    return @max(38, @ceil(@as(f32, @floatFromInt(lay.count)) * line + 16));
}

/// Where a row begins and ends in the list.
pub fn placeOf(app: *App, k: usize) [2]f32 {
    var y: f32 = 0;
    for (app.clip.found.items, 0..) |i, n| {
        const h = highOf(app, i);
        if (n == k) return .{ y, y + h + between };
        y += h + between;
    }
    return .{ 0, 0 };
}

pub fn view(ui: *Ui, app: *App, r: Rect) void {
    const c = &app.clip;
    const p = &app.pal;
    _ = launcher.typing(ui, app, .{ .x = r.x + 8, .y = r.y + 8, .w = r.w - 16, .h = 38 }, "Search what you copied", &c.field, .{});
    const area: Rect = .{ .x = r.x, .y = r.y + field_high, .w = r.w, .h = r.h - field_high };
    if (c.found.items.len == 0) {
        kit.element(ui, "none");
        const says = if (!app.choices().clip.on) "Clipboard history is off." else if (c.searching()) "No matching items." else "Nothing copied yet.";
        _ = put(ui, style(.text, size), says, r.x + r.w / 2, area.y + 34 + line / 2, .middle, null, p.sub);
        return;
    }
    var whole: f32 = side;
    for (c.found.items) |i| whole += highOf(app, i) + between;
    // The scroll bar stands at the very edge, beside the rows.
    var y = area.y - c.scroll.begin(ui, app, .{ .x = area.x, .y = area.y, .w = area.w + 2, .h = area.h }, whole);
    for (c.found.items, 0..) |i, k| {
        const h = highOf(app, i);
        defer y += h + between;
        if (y + h < area.y) continue;
        if (y > area.bottom()) break;
        if (row(ui, app, i, k, .{ .x = r.x + side, .y = y, .w = row_wide, .h = h })) {
            // The list is another one now.
            c.scroll.end(ui, app);
            return ui.refresh();
        }
    }
    c.scroll.end(ui, app);
}

/// Digits as wide as they are: a copied text is no table.
fn face(points: f32) zui.text.Style {
    var s = style(.text, points);
    s.tabular = false;
    return s;
}

/// True: something was done with it.
fn row(ui: *Ui, app: *App, i: *Item, k: usize, r: Rect) bool {
    const c = &app.clip;
    const p = &app.pal;
    const h = kit.pressN(ui, "copied", i.number, kit.seen(app, r));
    const cross: Rect = .{ .x = r.right() - 5 - 28, .y = @round(r.y + r.h / 2 - 14), .w = 28, .h = 28 };
    const bye = kit.pressN(ui, "remove", i.number, kit.seen(app, cross));
    const over = h.over or bye.over or bye.down;
    kit.elementN(ui, "copied", i.number);
    if (c.pick == k) {
        kit.plate(ui, r, p.on);
        kit.chosen(ui, app, r);
    } else if (over) kit.plate(ui, r, p.over);
    const mid = r.y + r.h / 2;
    var x = r.x + in;
    if (shot(i)) {
        const scale = ui.info.scale.factor();
        const w: u32 = @intFromFloat(@round(picture.wide * scale));
        const tall: u32 = @intFromFloat(@round(picture.high * scale));
        const q: Rect = .{ .x = kit.onPixel(ui, x), .y = kit.onPixel(ui, r.y + 8), .w = @as(f32, @floatFromInt(w)) / scale, .h = @as(f32, @floatFromInt(tall)) / scale };
        kit.box(ui, q, .{ .radius = 3, .exponent = look.exponent, .fill = p.flat });
        if (c.previewOf(i, w, tall)) |image| ui.list.image(.{ .rect = q, .image = image, .radius = 3, .exponent = look.exponent }) catch |e| ui.fail(e);
        kit.box(ui, q, .{ .radius = 3, .exponent = look.exponent, .border = .{ .width = kit.thin(ui), .color = p.hair } });
    } else if (i.facts.what == .picture) {
        var b: [48]u8 = undefined;
        _ = put(ui, style(.text, size), std.fmt.bufPrint(&b, "Picture, {d} × {d}", .{ i.facts.px[0], i.facts.px[1] }) catch "Picture", x, mid, .left, roomOf(i), p.ink);
    } else {
        if (i.color) |v| {
            const q: Rect = .{ .x = x, .y = kit.onPixel(ui, mid - swatch / 2), .w = swatch, .h = swatch };
            kit.box(ui, q, .{ .radius = 3, .exponent = look.exponent, .fill = .hex(v) });
            kit.box(ui, q, .{ .radius = 3, .exponent = look.exponent, .border = .{ .width = kit.thin(ui), .color = p.hair } });
            x += swatch + gap;
        }
        const room = roomOf(i);
        const lay = i.lay.of(app.fonts.?, &i.seen, size, room, 2);
        const n: f32 = @floatFromInt(lay.count);
        for (lay.lines[0..lay.count], 0..) |l, at| {
            _ = put(ui, face(size), i.seen.text[l[0]..l[1]], x, mid + (@as(f32, @floatFromInt(at)) - (n - 1) / 2) * line, .left, room, p.ink);
        }
    }
    if (over) {
        if (bye.over or bye.down) kit.plate(ui, cross, if (c.pick == k) p.track else p.on);
        kit.sign(ui, app, .close, cross.x + 14, cross.y + 14, if (bye.over) p.ink else p.sub);
    } else {
        var b: [16]u8 = undefined;
        _ = put(ui, style(.text, 13), short(app.wall, i.at, &b), r.right() - in, mid, .right, null, p.sub);
    }
    if (bye.hit) {
        c.remove(app, i);
        return true;
    }
    if (!h.hit) return false;
    c.choose(app, i);
    return true;
}

/// How long ago that is, in one word or two.
fn short(now: i64, at: i64, b: *[16]u8) []const u8 {
    const minutes = @divFloor(@max(0, now -| at) + 30, 60);
    if (minutes < 1) return "Now";
    if (minutes < 60) return std.fmt.bufPrint(b, "{d} min", .{minutes}) catch "";
    if (minutes < 1440) return std.fmt.bufPrint(b, "{d} h", .{@divFloor(minutes + 30, 60)}) catch "";
    return std.fmt.bufPrint(b, "{d} d", .{@divFloor(minutes + 720, 1440)}) catch "";
}

test "how long ago something was copied" {
    var b: [16]u8 = undefined;
    for ([_]struct { i64, []const u8 }{ .{ -50, "Now" }, .{ 0, "Now" }, .{ 29, "Now" }, .{ 30, "1 min" }, .{ 59 * 60, "59 min" }, .{ 3600, "1 h" }, .{ 89 * 60, "1 h" }, .{ 90 * 60, "2 h" }, .{ 1439 * 60, "24 h" }, .{ 86400, "1 d" }, .{ 400 * 86400, "400 d" } }) |c|
        try std.testing.expectEqualStrings(c[1], short(1000000000, 1000000000 - c[0], &b));
}
