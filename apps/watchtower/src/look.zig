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

/// The warm colour a person can choose beside the blue, away from RyOS.
pub const Warm = enum { orange, pink };

/// What the window is coloured with: blue and one of the two, or what RyOS itself is coloured with.
pub const Tint = union(enum) {
    orange,
    pink,
    own: draw.glow.Accent,

    pub fn of(warm: Warm, own: ?draw.glow.Accent) Tint {
        if (own) |a| return .{ .own = a };
        return switch (warm) {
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
    /// In a picture and beside its words: everything together, and the one app you look at.
    all: Color = undefined,
    one: Color = undefined,
    /// Nearly too much. `hot`, unless everything has the one colour.
    much: Color = undefined,
    /// The accent is the desktop's.
    own: bool = false,
    bad: Color,
    good: Color,
    track: Color,

    pub fn of(light: bool, tint: Tint) Pal {
        var p: Pal = if (light) .{
            .light = true,
            .tint = tint,
            .bg = .hex(0xf2f4f5),
            .ink = .hex(0x1a1e20),
            .txt = .hex(0x232631),
            .sub = .hex(0x474d5e),
            .dim = .hex(0x575e70),
            .hair = .hex(0xcbd0dc),
            .flat = .hex(0xe6e9eb),
            .elev = .hex(0xffffff),
            .pop = .hex(0xfbfcfd),
            .fade = .hexAlpha(0x14181a, 0.04),
            .sel = .hexAlpha(0xef358d, 0.08),
            .hot = .hex(0xdb146d),
            .cool = .hex(0x364ddc),
            .bad = .hex(0xb82236),
            .good = .hex(0x007859),
            .track = .hex(0xbfc6d5),
        } else .{
            .light = false,
            .tint = tint,
            .bg = .hex(0x181b1d),
            .ink = .hex(0xf3f5f6),
            .txt = .hex(0xe3e5ee),
            .sub = .hex(0xbcc0cf),
            .dim = .hex(0xa3a8ba),
            .hair = .hex(0x343743),
            .flat = .hex(0x202427),
            .elev = .hex(0x272b2e),
            .pop = .hex(0x202427),
            .fade = .hexAlpha(0xffffff, 0.043),
            .sel = .hexAlpha(0xff62ae, 0.07),
            .hot = .hex(0xff55a3),
            .cool = .hex(0x8f9fff),
            .bad = .hex(0xff8888),
            .good = .hex(0x62d5ac),
            .track = .hex(0x434757),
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
        p.all = p.cool;
        p.one = p.hot;
        p.much = p.hot;
        if (tint == .own) {
            p.own = true;
            p.all = .hex(tint.own.blue);
            p.one = .hex(tint.own.warm);
            if (tint.own.hot == tint.own.cool) p.much = if (light) .hex(0xa35200) else .hex(0xffa95a);
        }
        return p;
    }

    /// Colours for the parts of a whole, side by side: the first one warm, four for what the apps and
    /// Linux have, four quiet ones.
    pub fn part(p: *const Pal, i: usize) Color {
        const cool_ = if (p.light) [_]u24{ 0x2c41cf, 0x5468e6, 0x8391f0, 0x5b6480, 0x7c859c, 0x9aa2b6, 0xb5bccb } else [_]u24{ 0xa3b0ff, 0x7488ff, 0x4e61d8, 0xc3c7d6, 0x9297ab, 0x6f7489, 0x53586b };
        if (i == 0) return p.hot;
        const at = (i - 1) % cool_.len;
        // Where the desktop has its own colour, the first three are steps of that. The warm one may be the same: then
        // they begin a step further.
        if (p.own and at < 3) return p.cool.mix(p.bg, if (p.hot.pixel() == p.cool.pixel()) ([_]f32{ 0.24, 0.44, 0.62 })[at] else ([_]f32{ 0, 0.34, 0.6 })[at]);
        return .hex(cool_[at]);
    }
};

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

pub fn wide(ui: *Ui, s: text.Style, w: []const u8) f32 {
    return text.measure(ui.fonts, s, w);
}

/// A number in big letters with its unit smaller beside it: "3.4 GB".
pub const Big = struct {
    number: []const u8,
    unit: []const u8,
    size: f32,
    number_width: f32,
    width: f32,

    const gap = 4;

    pub fn of(ui: *Ui, w: []const u8, size: f32) Big {
        const n, const u = std.mem.cutScalar(u8, w, ' ') orelse .{ w, "" };
        var b: Big = .{ .number = n, .unit = u, .size = size, .number_width = undefined, .width = undefined };
        b.number_width = wide(ui, b.numbers(), n);
        b.width = b.number_width + if (u.len > 0) wide(ui, b.units(), u) + gap else 0;
        return b;
    }
    pub fn draw(b: *const Big, ui: *Ui, x: f32, mid: f32, ink: Color) void {
        _ = put(ui, b.numbers(), b.number, x, mid, .left, null, ink);
        if (b.unit.len > 0) _ = put(ui, b.units(), b.unit, x + b.number_width + gap, mid + b.size * 0.06, .left, null, ink);
    }
    fn numbers(b: *const Big) text.Style {
        return .{ .face = Face.display.id(), .size = b.size, .spacing = -0.03 * b.size, .tabular = true };
    }
    fn units(b: *const Big) text.Style {
        return style(.medium, b.size * 0.65);
    }
};

/// Words over as many lines as they need, up to `most`; `mid` is the first line's middle. Gives
/// back how many lines.
pub fn wrapped(ui: *Ui, s: text.Style, w: []const u8, x: f32, mid: f32, room: f32, step: f32, comptime most: usize, color: Color) f32 {
    var lines: [most][]const u8 = undefined;
    const n = @min(text.wrap(ui.fonts, s, w, room, &lines), most);
    for (lines[0..n], 0..) |l, i| _ = put(ui, s, std.mem.trim(u8, l, " "), x, mid + @as(f32, @floatFromInt(i)) * step, .left, room, color);
    return @floatFromInt(n);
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
pub fn heavySymbol(ui: *Ui, n: Symbol, x: f32, mid: f32, size: f32, c: Color) void {
    symbols.add(&ui.list, ui.info.scale, n, .{ .x = x, .y = mid - size / 2, .w = size, .h = size }, c, true) catch |e| ui.fail(e);
}

/// The two colours of the picture, as a round button.
pub fn swatch(ui: *Ui, cx: f32, cy: f32, r: f32, warm: Warm) void {
    var g: draw.Gradient = .{ .rect = .{ .x = cx - r, .y = cy - r, .w = 2 * r, .h = 2 * r }, .radius = r, .exponent = draw.circle_exponent, .angle = 135, .stop_count = 3 };
    g.stops[0] = .{ .at = 0.42, .color = if (warm == .orange) .hex(0x637bff) else .hex(0x7087ff) };
    g.stops[1] = .{ .at = 0.51, .color = .hex(0x403bbd) };
    g.stops[2] = .{ .at = 0.58, .color = if (warm == .orange) .hex(0xff6c2e) else .hex(0xff4e9b) };
    ui.list.gradient(g) catch |e| ui.fail(e);
}

pub fn clicked(ui: *Ui, h: zui.ui.drag.Handle, r: Rect) bool {
    var hit = false;
    while (ui.dragged(h)) |d| switch (d.phase) {
        .release => hit = hit or r.contains(d.x, d.y),
        else => {},
    };
    return hit;
}

/// `name` is short and one of ours: it is cut off otherwise, and two things of one name end the picture.
pub fn handleN(ui: *Ui, name: []const u8, n: u64, r: Rect) zui.ui.drag.Handle {
    var b: [40]u8 = undefined;
    return ui.handle(std.fmt.bufPrint(&b, "{s}{x}", .{ name, n }) catch name, r);
}

/// Something to press that shows it when the pointer is there: hit, and lit.
pub const Press = struct { hit: bool, over: bool };
pub fn press(ui: *Ui, pal: *const Pal, name: []const u8, r: Rect, radius: f32) Press {
    const h = ui.handle(name, r);
    const hit = clicked(ui, h, r);
    element(ui, name);
    const over = h.hovered or h.held;
    if (over) box(ui, r, .{ .radius = radius, .fill = if (h.held) pal.track.withAlpha(0.55) else pal.fade });
    return .{ .hit = hit, .over = over };
}

/// A framed button as wide as its words, its right edge at `x`. Gives back its left edge.
pub fn button(ui: *Ui, pal: *const Pal, id: []const u8, name: []const u8, x: f32, mid: f32, high: f32, ink: Color, hit: *bool) f32 {
    const s = style(.medium, 13);
    const w = @ceil(wide(ui, s, name)) + 24;
    const r: Rect = .{ .x = x - w, .y = mid - high / 2, .w = w, .h = high };
    const h = ui.handle(id, r);
    hit.* = clicked(ui, h, r);
    element(ui, id);
    buttonFace(ui, pal, r, name, ink, if (h.held) .held else if (h.hovered) .over else .calm);
    return r.x;
}

/// How a button looks; `off`: it can't be pressed now.
pub fn buttonFace(ui: *Ui, pal: *const Pal, r: Rect, name: []const u8, ink: Color, how: enum { calm, over, held, off }) void {
    const over = how == .over or how == .held;
    box(ui, r, .{ .radius = 7, .fill = switch (how) {
        .calm => pal.flat,
        .over => pal.elev,
        .held => pal.track,
        .off => pal.flat.withAlpha(0),
    }, .border = .{ .width = 1, .color = if (over) pal.track else pal.hair } });
    _ = put(ui, style(.medium, 13), name, r.x + r.w / 2, r.y + r.h / 2, .middle, null, if (how == .off) pal.dim.withAlpha(0.6) else if (over and ink.eql(pal.txt)) pal.ink else ink);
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

test "the parts of a whole can be told apart, whatever colours the desktop has" {
    for ([_]bool{ true, false }) |light| {
        const pond = draw.glow.Accent.from(zui.dbus.look.sample(!light).colors.?);
        var two = pond;
        two.hot = if (light) 0xbb3d0e else 0xff9560;
        for ([_]?draw.glow.Accent{ null, pond, two }) |a| {
            const p: Pal = .of(light, .of(.orange, a));
            for (0..8) |i| for (0..i) |k| {
                const x = p.part(i);
                const y = p.part(k);
                try std.testing.expect(@abs(x.r - y.r) + @abs(x.g - y.g) + @abs(x.b - y.b) > 0.04);
            };
        }
    }
}
