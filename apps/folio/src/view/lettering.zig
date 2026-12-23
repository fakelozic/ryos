//! Where a line of text goes in a box, as Chromium puts it.

const zui = @import("zui");
const metrics = @import("metrics.zig");

const text = zui.text;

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
