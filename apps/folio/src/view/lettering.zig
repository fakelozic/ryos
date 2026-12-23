//! Where a line of text goes in a box, as Chromium puts it.

const zui = @import("zui");
const metrics = @import("metrics.zig");
const layout = @import("layout.zig");
const Theme = @import("theme.zig").Theme;

const text = zui.text;
const draw = zui.draw;

/// Where text of face `face` at `size` starts (the top of its ascent) to sit in a CSS line box
/// `h` high at `y`, placed as Chromium places it (review A15): the font's ascent and descent each
/// rounded to whole pixels, the half-leading floored to a whole pixel, and the baseline drawn on
/// the nearest pixel row (Skia snaps text vertically). `h` is in Blink's layout units, as
/// `metrics.lineHeight` gives it. The reference's rows, measured at 920 px, all agree with this
/// model, and Folio's were 1 px low (2 px on some lines) with the unrounded metrics.
pub fn top(fonts: *const text.Fonts, face: text.FaceId, size: f32, y: f32, h: f32) f32 {
    const f = fonts.get(face);
    const ascent = f.ascent(size);
    const a = @round(ascent);
    const d = @round(f.lineHeight(size) - ascent);
    const half = @floor((h - (a + d)) / 2);
    return @floor(y + half + a + 0.5) - ascent;
}

/// Where text goes in one of the reference's buttons (`#app button`: inline-flex, its items
/// centred, `line-height: 1.3`) whose box is `h` high at `y`: the line box, 1.3 of the font size,
/// is centred in the box, then the text is put in it as `top` puts it (review A15). The
/// tab's name sat 1 px low when centred on the whole box: at 12 px the line box (15.59) is
/// shorter than the font (16), so Blink's floored half-leading is -1.
pub fn inButton(fonts: *const text.Fonts, face: text.FaceId, size: f32, y: f32, h: f32) f32 {
    const line = metrics.lineHeight(size, 1.3);
    return top(fonts, face, size, y + metrics.layoutUnit((metrics.layoutUnit(h) - line) / 2), line);
}

/// The lines under a link (the reference's `text-underline-offset: 3px`) and through what is struck out,
/// for text standing on `base`.
fn rules(list: *draw.List, x: f32, base: f32, w: f32, size: f32, color: draw.Color, under: bool, through: bool) !void {
    const h = @max(@round(size / 14), 1);
    if (under) try list.box(.{ .x = x, .y = @round(base + 3), .w = w, .h = h }, .{ .fill = color }, null);
    if (through) try list.box(.{ .x = x, .y = @round(base - size * 0.3), .w = w, .h = h }, .{ .fill = color }, null);
}

/// Draws row `row` of `l` (a line whose bytes are `bytes`) with its left edge at `x` and its letters standing on
/// `base`: as runs between tabs and changes of look. Every face of a family stands on the same line.
pub fn addRow(list: *draw.List, fonts: *const text.Fonts, theme: *const Theme, l: *const layout.LineLayout, bytes: []const u8, row: layout.Row, x: f32, base: f32) !void {
    const p = l.pieceOf(row);
    const own = bytes[p.start..][0..p.len];
    const x0 = x - l.rowX(row);
    const stops = p.stops.items;
    var i = row.first;
    while (i < row.end) {
        if (stops[i].kind == .tab) {
            i += 1;
            continue;
        }
        const run = l.lookAt(stops[i].at);
        var j = i;
        while (j < row.end and stops[j].kind != .tab and stops[j].at < run.end) j += 1;
        const from = stops[i].at;
        const to = if (j < stops.len) stops[j].at else @as(u32, @intCast(own.len));
        const left = x0 + stops[i].x;
        const w = p.xAt(j) - stops[i].x;
        const style = layout.faceOf(l.style, run.look);
        const color = theme.tone(run.look.tone);
        _ = try text.render.addMeasured(list, fonts, style, left, base - fonts.get(style.face).ascent(style.size), color, own[from..to], w, null);
        if (run.look.underline or run.look.strike) try rules(list, left, base, w, style.size, color, run.look.underline, run.look.strike);
        i = j;
    }
}

/// Where letters in `style` stand in a line box `h` high at `y`.
pub fn baseline(fonts: *const text.Fonts, style: text.Style, y: f32, h: f32) f32 {
    return top(fonts, style.face, style.size, y, h) + fonts.get(style.face).ascent(style.size);
}
