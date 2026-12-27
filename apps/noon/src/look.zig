//! The colours, and the small things every page is drawn with: words, boxes, symbols, buttons.

const std = @import("std");
const zui = @import("zui");
const symbols = @import("symbols.zig");
pub const Face = @import("fonts.zig").Face;
pub const Symbol = symbols.Name;

const draw = zui.draw;
const text = zui.text;
const Ui = zui.Ui;
const Rect = draw.Rect;
const Color = draw.Color;

/// What a person can choose away from RyOS: only the soft blue RyOS begins with, or a warm colour beside a strong one.
pub const Warm = enum { blue, orange, pink };

/// What the window is coloured with: blue and one of the two, or what RyOS itself is coloured with.
pub const Tint = union(enum) {
    orange,
    pink,
    own: draw.glow.Accent,

    /// `own`: the desktop's colours, where it has some.
    pub fn of(warm: Warm, own: ?draw.glow.Accent, is_dark: bool) Tint {
        if (own) |a| return .{ .own = a };
        return switch (warm) {
            .blue => .{ .own = draw.glow.softBlue(is_dark) },
            .orange => .orange,
            .pink => .pink,
        };
    }
    /// Another one for each, for what is kept of a picture.
    pub fn key(t: Tint) u32 {
        return switch (t) {
            .orange => 0,
            .pink => 1,
            .own => |a| @truncate(std.hash.Wyhash.hash(3, std.mem.asBytes(&[_]u32{ a.hot, a.cool, a.blue, a.deep, a.warm })) | 2),
        };
    }
};

pub const Pal = struct {
    light: bool,
    tint: Tint,
    bg: Color,
    ink: Color,
    txt: Color,
    sub: Color,
    dim: Color,
    hair: Color,
    flat: Color,
    elev: Color,
    pop: Color,
    fade: Color,
    sel: Color,
    hot: Color,
    cool: Color,
    bad: Color,
    good: Color,
    track: Color,

    /// The dot of a city where the sun is down. Where all is one colour it is grey, or it would say what the others say.
    pub fn night(p: *const Pal) Color {
        return if (std.meta.eql(p.hot, p.cool)) p.dim else p.cool;
    }

    pub fn of(light: bool, tint: Tint) Pal {
        var p: Pal = if (light) .{
            .light = true,
            .tint = tint,
            .bg = .hex(0xf2f4f5),
            .ink = .hex(0x1a1e20),
            .txt = .hex(0x353b3f),
            .sub = .hex(0x5b6369),
            .dim = .hex(0x656d73),
            .hair = .hex(0xd9dde0),
            .flat = .hex(0xe6e9eb),
            .elev = .hex(0xffffff),
            .pop = .hex(0xfbfcfd),
            .fade = .hexAlpha(0x14181a, 0.04),
            .sel = .hexAlpha(0xef358d, 0.08),
            .hot = .hex(0xdb146d),
            .cool = .hex(0x364ddc),
            .bad = .hex(0xb82236),
            .good = .hex(0x007859),
            .track = .hex(0xcdd3d7),
        } else .{
            .light = false,
            .tint = tint,
            .bg = .hex(0x181b1d),
            .ink = .hex(0xf3f5f6),
            .txt = .hex(0xcdd2d5),
            .sub = .hex(0xaab1b6),
            .dim = .hex(0x929aa0),
            .hair = .hex(0x2b3033),
            .flat = .hex(0x202427),
            .elev = .hex(0x272b2e),
            .pop = .hex(0x202427),
            .fade = .hexAlpha(0xffffff, 0.043),
            .sel = .hexAlpha(0xff62ae, 0.10),
            .hot = .hex(0xff55a3),
            .cool = .hex(0x8f9fff),
            .bad = .hex(0xff8888),
            .good = .hex(0x62d5ac),
            .track = .hex(0x3a4044),
        };
        switch (tint) {
            .orange => {
                p.hot = if (light) .hex(0xd0440f) else .hex(0xff8045);
                p.sel = .hexAlpha(0xff6b25, 0.10);
            },
            .pink => {},
            .own => |a| {
                p.hot = .hex(a.hot);
                p.cool = .hex(a.cool);
                p.sel = Color.hex(a.hot).withAlpha(p.sel.a);
            },
        }
        return p;
    }
};

/// Between an app's own tools in the title bar and the window's three buttons.
pub const tools_gap = 8;

pub const Side = enum { left, middle, right };

/// Letters a little closer than the font has them, as in the design.
const tight = -0.012;

pub fn style(face: Face, size: f32) text.Style {
    return .{ .face = face.id(), .size = size, .spacing = tight * size, .tabular = true };
}

/// One line, its middle at `mid`: from `x`, round it, or up to it. Cut with "…" past `room`.
/// Gives back its width.
pub fn put(ui: *Ui, s: text.Style, w: []const u8, x: f32, mid: f32, side: Side, room: ?f32, color: Color) f32 {
    if (w.len == 0 or (room != null and room.? <= 0)) return 0;
    const full = text.measure(ui.fonts, s, w);
    const width = @min(full, room orelse full);
    const at = onPixel(ui.info.scale, switch (side) {
        .left => x,
        .middle => x - width / 2,
        .right => x - width,
    });
    const top = mid - ui.fonts.get(s.face).lineHeight(s.size) / 2;
    _ = text.render.addMeasured(&ui.list, ui.fonts, s, at, top, color, w, full, room) catch |e| ui.fail(e);
    return width;
}

/// One line, its letters standing on `base`. Gives back its width.
pub fn stand(ui: *Ui, s: text.Style, w: []const u8, x: f32, base: f32, side: Side, color: Color) f32 {
    const f = ui.fonts.get(s.face);
    return put(ui, s, w, x, onPixel(ui.info.scale, base) - f.ascent(s.size) + f.lineHeight(s.size) / 2, side, null, color);
}

pub fn wide(ui: *Ui, s: text.Style, w: []const u8) f32 {
    return text.measure(ui.fonts, s, w);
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
pub fn circle(ui: *Ui, cx: f32, cy: f32, r: f32, c: Color) void {
    box(ui, .{ .x = cx - r, .y = cy - r, .w = 2 * r, .h = 2 * r }, .{ .radius = r, .exponent = draw.circle_exponent, .fill = c });
}
/// A line one device pixel thick, two on a sharper screen.
pub fn hair(ui: *Ui, x: f32, y: f32, w: f32, c: Color) void {
    box(ui, .{ .x = x, .y = onPixel(ui.info.scale, y), .w = w, .h = thin(ui) }, .{ .fill = c });
}
pub fn thin(ui: *Ui) f32 {
    const f = ui.info.scale.factor();
    return @max(1, @floor(f)) / f;
}

pub fn symbol(ui: *Ui, n: Symbol, x: f32, mid: f32, size: f32, c: Color) void {
    symbols.add(&ui.list, ui.info.scale, n, .{ .x = x, .y = mid - size / 2, .w = size, .h = size }, c, false) catch |e| ui.fail(e);
}
pub fn clicked(ui: *Ui, h: zui.ui.drag.Handle, r: Rect) bool {
    var hit = false;
    while (ui.dragged(h)) |d| switch (d.phase) {
        .release => hit = hit or r.contains(d.x, d.y),
        else => {},
    };
    return hit;
}

pub fn handleN(ui: *Ui, name: []const u8, n: u64, r: Rect) zui.ui.drag.Handle {
    var b: [40]u8 = undefined;
    return ui.handle(std.fmt.bufPrint(&b, "{s}{x}", .{ name, n }) catch name, r);
}

/// The edge of what lies over the window: one pixel at every scale, lit from above.
pub fn raised(pal: *const Pal) draw.Border {
    // On a light one the shadow already hides half of what is faint.
    return .lit(pal.pop, if (pal.light) 0.6 else 0.4);
}

/// What a menu or a dialog lies on.
pub fn sheet(ui: *Ui, pal: *const Pal, r: Rect, radius: f32) void {
    ui.list.box(r, .{ .radius = radius, .fill = pal.pop, .border = raised(pal) }, .{ .dy = 14, .blur = 34, .color = Color.black.withAlpha(if (pal.light) 0.14 else 0.34) }) catch |e| ui.fail(e);
}

/// The nearest place a device pixel starts, in logical pixels.
pub fn onPixel(s: draw.Scale, at: f32) f32 {
    return s.snap(at) / s.factor();
}

test "a city where it is night has another dot than one where it is day, in every colour" {
    for ([_]bool{ true, false }) |light| for (std.enums.values(Warm)) |w| {
        const pal: Pal = .of(light, .of(w, null, !light));
        try std.testing.expect(!std.meta.eql(pal.hot, pal.night()));
    };
}
