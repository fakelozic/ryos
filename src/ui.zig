//! Pieces every ryos surface draws the same way: the frosted glass box (prototype `.frost`),
//! app icons (the real icon from the icon theme, else a round letter), and text helpers.

const std = @import("std");
const draw = @import("draw.zig");
const font = @import("font.zig");
const theme = @import("theme.zig");
const appicon = @import("appicon.zig");

pub const Fonts = struct {
    ui: font.Font,
    bold: font.Font,
    mono: font.Font,

    pub fn init() !Fonts {
        return .{
            .ui = try font.Font.init(@embedFile("inter.ttf")),
            .bold = try font.Font.init(@embedFile("inter-bold.ttf")),
            .mono = try font.Font.init(@embedFile("mono.ttf")),
        };
    }
};

/// The prototype's glass: the theme's glass colour, a hairline border, the sheen and the top
/// highlight. `alpha` is the darkness (prototype --glass, .62).
pub fn glass(canvas: *draw.Canvas, frame: draw.Box, radius: f32, s: f32, t: *const theme.Theme, alpha: f32) void {
    canvas.box(frame, radius, theme.Theme.c(t.glass, alpha), theme.Theme.c(t.hl, 0.10), s);
    frost(canvas, frame, radius, t);
}

/// The prototype's frost: a light sheen from the top left (CSS `linear-gradient(160deg,
/// hl .06, hl .015 40%, transparent 65%)`) and a 1-pixel inner highlight along the top.
pub fn frost(canvas: *draw.Canvas, frame: draw.Box, radius: f32, t: *const theme.Theme) void {
    const angle = 160.0 * std.math.pi / 180.0;
    const dx: f32 = @sin(angle);
    const dy: f32 = -@cos(angle);
    const len = @abs(frame.w * dx) + @abs(frame.h * dy);
    const cx = frame.x + frame.w / 2;
    const cy = frame.y + frame.h / 2;
    const area = canvas.clip(frame);
    const x0 = area.x0;
    const x1 = area.x1;
    for (area.y0..area.y1) |y| for (x0..x1) |x| {
        const fx: f32 = @as(f32, @floatFromInt(x)) + 0.5;
        const fy: f32 = @as(f32, @floatFromInt(y)) + 0.5;
        const k = ((fx - cx) * dx + (fy - cy) * dy) / len + 0.5;
        const a: f32 = if (k < 0.4) 0.06 + (0.015 - 0.06) * k / 0.4 else if (k < 0.65) 0.015 * (1 - (k - 0.4) / 0.25) else 0;
        if (a <= 0) continue;
        const cover = draw.coverage(frame, radius, x, y);
        if (cover > 0) canvas.blend(x, y, theme.Theme.c(t.hl, a), cover);
    };
    // Inset top highlight: rgba(255,255,255,.06), one pixel under the border.
    const line: usize = @intFromFloat(@max(@ceil(frame.y + 1), 0));
    if (line >= area.y0 and line < area.y1) for (x0..x1) |x| {
        const inner: draw.Box = .{ .x = frame.x + 1, .y = frame.y + 1, .w = frame.w - 2, .h = frame.h - 2 };
        const cover = draw.coverage(inner, radius - 1, x, line);
        if (cover > 0) canvas.blend(x, line, .{ .r = 1, .g = 1, .b = 1, .a = 0.06 }, cover);
    };
}

/// An app's icon in `box`: the icon called `icon` (a theme name or a path) from `icons`,
/// drawn at the box's size in buffer pixels. Without one, a round icon in the app's colour
/// with its first letter in the theme's base colour (`letter_px`: the letter's size).
pub fn appIcon(canvas: *draw.Canvas, fonts: *const Fonts, t: *const theme.Theme, icons: ?*appicon.Set, box: draw.Box, key: []const u8, name: []const u8, icon: []const u8, letter_px: f32) void {
    if (icons) |set| if (icon.len > 0) {
        const px: u32 = @intFromFloat(@max(@round(box.w), 1));
        if (set.get(icon, px)) |img| {
            appicon.blit(canvas, img, box.x, box.y);
            return;
        }
    };
    letterIcon(canvas, fonts, t, box, key, name, letter_px);
}

/// The round letter icon (what apps without an icon get).
pub fn letterIcon(canvas: *draw.Canvas, fonts: *const Fonts, t: *const theme.Theme, box: draw.Box, key: []const u8, name: []const u8, letter_px: f32) void {
    canvas.circle(box, theme.Theme.c(theme.appColor(key), 1));
    var letter: [4]u8 = undefined;
    const l = initial(name, &letter);
    const lw = font.textWidth(&fonts.bold, l, letter_px / fonts.bold.units_per_em);
    _ = canvas.text(&fonts.bold, l, box.x + (box.w - lw) / 2, box.y + box.h / 2 + letter_px * 0.36, letter_px, theme.Theme.c(t.base, 1));
}

/// Text cut to fit `max` buffer pixels, ending in "…" when cut. Returns the part to draw and
/// whether the ellipsis should follow.
pub fn fit(f: *const font.Font, text: []const u8, px: f32, max: f32) struct { text: []const u8, cut: bool } {
    const scale = px / f.units_per_em;
    if (font.textWidth(f, text, scale) <= max) return .{ .text = text, .cut = false };
    const dots = font.textWidth(f, "…", scale);
    var end = text.len;
    while (end > 0) {
        end -= 1;
        while (end > 0 and text[end] & 0xc0 == 0x80) end -= 1;
        if (font.textWidth(f, text[0..end], scale) + dots <= max) break;
    }
    return .{ .text = text[0..end], .cut = true };
}

/// Draws `text` cut to `max` pixels wide. Returns the x after it.
pub fn label(canvas: *draw.Canvas, f: *const font.Font, text: []const u8, x: f32, baseline: f32, px: f32, max: f32, color: draw.Color) f32 {
    const part = fit(f, text, px, max);
    var end = canvas.text(f, part.text, x, baseline, px, color);
    if (part.cut) end = canvas.text(f, "…", end, baseline, px, color);
    return end;
}

/// Breaks `text` into at most `lines.len` lines of at most `max` pixels, at spaces (a word too
/// long for a line is cut). The last line holds whatever is left; draw it with `label` so it
/// ends in "…". Returns the number of lines.
pub fn wrap(f: *const font.Font, text: []const u8, px: f32, max: f32, lines: [][]const u8) usize {
    const scale = px / f.units_per_em;
    var n: usize = 0;
    var rest = std.mem.trim(u8, text, " ");
    while (rest.len > 0 and n < lines.len) {
        if (n == lines.len - 1 or font.textWidth(f, rest, scale) <= max) {
            lines[n] = rest;
            n += 1;
            break;
        }
        // The longest run of whole words that fits.
        var end: usize = 0;
        var i: usize = 0;
        while (i <= rest.len) : (i += 1) {
            if (i == rest.len or rest[i] == ' ') {
                if (font.textWidth(f, rest[0..i], scale) > max) break;
                end = i;
            }
        }
        if (end == 0) {
            // One long word: as many characters as fit.
            end = fit(f, rest, px, max).text.len;
            if (end == 0) end = @min(rest.len, std.unicode.utf8ByteSequenceLength(rest[0]) catch 1);
        }
        lines[n] = std.mem.trimEnd(u8, rest[0..end], " ");
        n += 1;
        rest = std.mem.trimStart(u8, rest[end..], " ");
    }
    return n;
}

/// "Brave Web Browser" -> "B"; the first letter, upper-cased.
pub fn initial(name: []const u8, out: *[4]u8) []const u8 {
    var view = std.unicode.Utf8View.init(name) catch return "?";
    var it = view.iterator();
    while (it.nextCodepointSlice()) |cp| {
        if (cp.len == 1 and !std.ascii.isAlphanumeric(cp[0])) continue;
        if (cp.len == 1) {
            out[0] = std.ascii.toUpper(cp[0]);
            return out[0..1];
        }
        @memcpy(out[0..cp.len], cp);
        return out[0..cp.len];
    }
    return "?";
}

pub fn lastPart(id: []const u8) []const u8 {
    return if (std.mem.lastIndexOfScalar(u8, id, '.')) |dot| id[dot + 1 ..] else id;
}

test "an app's letter is its first letter or digit, upper-cased" {
    var b: [4]u8 = undefined;
    try std.testing.expectEqualStrings("B", initial("brave", &b));
    try std.testing.expectEqualStrings("T", initial("  t3 Code", &b));
    try std.testing.expectEqualStrings("?", initial("", &b));
}
