//! What we draw ourselves around windows: title bars, shadows, and the windows to choose from with
//! Alt+Tab. Drawn once by the processor into a picture (`Plate`), and again only when it changes.
//! Where the parts of it are is worked out here too, for the mouse.

const std = @import("std");
const zui = @import("zui");
const Canvas = zui.draw.Canvas;
const Color = zui.draw.Color;
const Allocator = std.mem.Allocator;
const Rect = @import("region.zig").Rect;
const Plate = @import("objects.zig").Plate;
const Style = @import("style.zig").Style;
const Faces = @import("face.zig").Faces;

const Area = zui.draw.Rect;

pub const Button = enum { minimize, maximize, close };

/// The buttons of a title bar keep this far from its edge and from each other, so two that light up
/// never touch.
const gap = 4;

/// Where a button is, from the bar's corner, in units. Null: this window hasn't got it.
pub fn buttonAt(b: Button, width: i32, height: i32, can_grow: bool) ?Rect {
    const tall = height - 2 * gap;
    const wide = tall + 6;
    // A very narrow window keeps the most important ones.
    const room = @divFloor(width - gap, wide + gap);
    const place: i32 = switch (b) {
        .close => 0,
        .maximize => if (can_grow) 1 else return null,
        .minimize => if (can_grow) 2 else 1,
    };
    if (place >= room) return null;
    return .of(width - (place + 1) * (wide + gap), gap, wide, tall);
}

/// Which button is at a place, or null for the rest of the bar.
pub fn pickButton(x: f64, y: f64, width: i32, height: i32, can_grow: bool) ?Button {
    for (std.enums.values(Button)) |b| {
        const r = buttonAt(b, width, height, can_grow) orelse continue;
        if (holds(r, x, y)) return b;
    }
    return null;
}

pub fn holds(r: Rect, x: f64, y: f64) bool {
    return x >= @as(f64, @floatFromInt(r.x0)) and y >= @as(f64, @floatFromInt(r.y0)) and
        x < @as(f64, @floatFromInt(r.x1)) and y < @as(f64, @floatFromInt(r.y1));
}

/// Everything a title bar's picture depends on.
pub const Bar = struct {
    /// In pixels.
    size: [2]u32 = .{ 0, 0 },
    /// In units.
    width: i32 = 0,
    title: u64 = 0,
    active: bool = false,
    can_grow: bool = false,
    /// It fills the screen, so the button makes it smaller.
    full: bool = false,
    pressed: ?Button = null,
    /// How much each button is lit, 0 to 1.
    lit: [3]f32 = @splat(0),
    style: u32 = 0,
};

/// The shadow picture: a small window's shadow, whose corners and edges fit every window.
pub const Shade = struct {
    /// How far it reaches out of the window, and in along its edges until it is the same all along.
    out: i32,
    in: i32,

    pub fn of(s: *const Style, scale: u32) Shade {
        const per = @as(f32, @floatFromInt(scale)) / 120;
        const reach = s.shadow.size + s.shadow.down + 2;
        return .{ .out = @intFromFloat(@ceil(reach * per)), .in = @intFromFloat(@ceil(@max(reach, s.corner.radius + 2) * per)) };
    }

    pub fn side(m: Shade) i32 {
        return 2 * (m.out + m.in) + 1;
    }
};

pub const Pen = struct {
    gpa: Allocator,
    faces: Faces,
    cache: zui.text.GlyphCache,
    /// How much larger all words are, as the person wants it.
    larger: f32 = 1,
    /// How many of our pixels there are.
    total: usize = 0,

    pub fn init(gpa: Allocator) Allocator.Error!Pen {
        return .{ .gpa = gpa, .faces = .init(), .cache = try .init(gpa, .{ .slots = 256 }) };
    }

    pub fn deinit(q: *Pen) void {
        q.cache.deinit();
        q.faces.deinit();
    }

    fn plate(q: *Pen, old: ?*Plate, w: u32, h: u32, solid: bool) Allocator.Error!?Plate {
        if (old) |at| if (at.picture.width == w and at.picture.height == h) {
            try at.changed(q.gpa);
            @memset(at.picture.pixels, if (solid) 0xff000000 else 0);
            return null;
        };
        return try .init(q.gpa, &q.total, w, h, solid);
    }

    fn renew(q: *Pen, at: *?Plate, w: u32, h: u32, solid: bool) Allocator.Error!*Plate {
        if (try q.plate(if (at.*) |*old| old else null, w, h, solid)) |new| {
            if (at.*) |*old| old.deinit(q.gpa);
            at.* = new;
        }
        return &at.*.?;
    }

    fn canvas(at: *Plate, scale: u32) Canvas {
        const pic = &at.picture;
        return .init(pic.pixels, pic.width, pic.height, if (pic.solid) .xrgb8888 else .argb8888, .{ .per120 = scale });
    }

    /// One pixel of one colour, to be stretched over anything.
    pub fn dot(q: *Pen, at: *?Plate, color: u24) Allocator.Error!void {
        const to = try q.renew(at, 1, 1, true);
        to.picture.pixels[0] = 0xff000000 | @as(u32, color);
    }

    pub fn bar(q: *Pen, at: *?Plate, b: *const Bar, title: []const u8, s: *const Style, scale: u32) Allocator.Error!void {
        const to = try q.renew(at, b.size[0], b.size[1], true);
        var c = canvas(to, scale);
        const colors = s.colors();
        const back: Color = .hex(if (b.active) colors.bar else colors.bar_idle);
        const ink: Color = .hex(if (b.active) colors.ink else colors.ink_idle);
        const h: f32 = @floatFromInt(s.bar.height);
        c.clear(c.whole(), back);
        // A fine line towards the app's own part.
        const line: f32 = c.scale.fromDevice(1);
        c.fillRect(.{ .x0 = 0, .y0 = @intCast(b.size[1] - 1), .x1 = @intCast(b.size[0]), .y1 = @intCast(b.size[1]) }, Color.hex(colors.hair).withAlpha(0.05));

        var limit = b.width - 12;
        for (std.enums.values(Button)) |button| {
            const r = buttonAt(button, b.width, s.bar.height, b.can_grow) orelse continue;
            limit = @min(limit, r.x0 - 8);
            const lit = b.lit[@backingInt(button)];
            const down = b.pressed == button;
            const warm = button == .close;
            const area: Area = .{ .x = @floatFromInt(r.x0), .y = @floatFromInt(r.y0), .w = @floatFromInt(r.width()), .h = @floatFromInt(r.height()) };
            if (lit > 0) c.box(area, .{
                .radius = @max(3, s.corner.radius - gap),
                .exponent = s.corner.exponent,
                .fill = Color.hex(if (warm) colors.hot else colors.hair).withAlpha((if (warm) @as(f32, 0.20) else 0.09) * lit * (if (down) @as(f32, 1.7) else 1)),
            });
            const plain = ink.withAlpha(if (b.active) 0.82 else 1);
            const color = plain.mix(if (warm) .hex(colors.hot) else ink, lit);
            // On whole pixels, so that straight lines are sharp.
            const x = c.scale.fromDevice(@intFromFloat(@round(c.scale.device(area.x + (area.w - 10) / 2))));
            const y = c.scale.fromDevice(@intFromFloat(@round(c.scale.device(area.y + (area.h - 10) / 2))));
            icon(&c, button, b.full, .{ .x = x, .y = y, .w = 10, .h = 10 }, color, line);
        }

        const style: zui.text.Style = q.sized(s.bar.text);
        const width = zui.text.measure(&q.faces.fonts, style, title);
        const right: f32 = @floatFromInt(@max(12, limit));
        const all: f32 = @floatFromInt(b.width);
        // In the middle of the window, or as near to it as the buttons let it.
        const from = @max(12, @min((all - width) / 2, right - width));
        if (right - from < 16) return;
        q.words(&c, style, from, (h - lineHeight(q, style)) / 2, ink, title, right - from);
    }

    /// A few words on a small plate of their own.
    pub fn tag(q: *Pen, at: *?Plate, text: []const u8, s: *const Style, scale: u32) Allocator.Error!void {
        const style: zui.text.Style = q.sized(13);
        const px: zui.draw.Scale = .{ .per120 = scale };
        const wide = zui.text.measure(&q.faces.fonts, style, text) + 2 * 10;
        const to = try q.renew(at, @intFromFloat(@ceil(px.device(wide))), @intFromFloat(@round(px.device(26))), false);
        var c = canvas(to, scale);
        const colors = s.colors();
        const box: Area = .{ .x = 0, .y = 0, .w = c.scale.fromDevice(@intCast(to.picture.width)), .h = c.scale.fromDevice(@intCast(to.picture.height)) };
        c.box(box, .{ .radius = @min(6, s.corner.radius), .exponent = s.corner.exponent, .fill = .hex(colors.panel), .border = .{ .width = c.scale.fromDevice(1), .color = Color.hex(colors.panel).mix(.hex(colors.hair), 0.13) } });
        q.words(&c, style, 10, (box.h - lineHeight(q, style)) / 2, .hex(colors.ink), text, box.w);
    }

    fn sized(q: *const Pen, size: f32) zui.text.Style {
        return .{ .face = Faces.id, .size = size * q.larger };
    }

    fn lineHeight(q: *const Pen, style: zui.text.Style) f32 {
        return q.faces.fonts.get(style.face).lineHeight(style.size);
    }

    fn words(q: *Pen, c: *Canvas, style: zui.text.Style, x: f32, top: f32, color: Color, text: []const u8, most: f32) void {
        var pen: zui.text.Renderer = .{ .fonts = &q.faces.fonts, .cache = &q.cache };
        _ = pen.drawText(c, style, x, top, color, text, most);
    }

    fn icon(c: *Canvas, b: Button, full: bool, at: Area, color: Color, line: f32) void {
        const thick = @max(1.15, line);
        const view = [2]f32{ 10, 10 };
        switch (b) {
            .minimize => c.stroke(at, view, &.{ .{ 0.5, 5 }, .{ 9.5, 5 } }, &.{2}, false, thick, color),
            .close => c.stroke(at, view, &.{ .{ 1, 1 }, .{ 9, 9 }, .{ 9, 1 }, .{ 1, 9 } }, &.{ 2, 4 }, false, thick, color),
            .maximize => if (full) {
                c.stroke(at, view, &.{ .{ 0.6, 3 }, .{ 7, 3 }, .{ 7, 9.4 }, .{ 0.6, 9.4 } }, &.{4}, true, thick, color);
                c.stroke(at, view, &.{ .{ 3, 0.6 }, .{ 9.4, 0.6 }, .{ 9.4, 7 } }, &.{3}, false, thick, color);
            } else c.stroke(at, view, &.{ .{ 0.8, 0.8 }, .{ 9.2, 0.8 }, .{ 9.2, 9.2 }, .{ 0.8, 9.2 } }, &.{4}, true, thick, color),
        }
    }

    /// The line around a window: the one in use has the cool colour.
    pub fn edge(s: *const Style, active: bool) Color {
        const night = s.look == .night;
        if (active) return Color.hex(s.colors().cool).withAlpha(if (night) 0.46 else 0.5);
        return if (night) Color.hex(s.colors().hair).withAlpha(0.09) else Color.black.withAlpha(0.12);
    }

    /// The shadow of a window and the line around it. It lies outside, so nothing of the app is under it.
    pub fn shade(q: *Pen, at: *?Plate, active: bool, s: *const Style, scale: u32) Allocator.Error!void {
        const m: Shade = .of(s, scale);
        const side = m.side();
        const to = try q.renew(at, @intCast(side), @intCast(side), false);
        var c = canvas(to, scale);
        const px = c.scale.fromDevice(1);
        const box: Area = .{ .x = c.scale.fromDevice(m.out), .y = c.scale.fromDevice(m.out), .w = c.scale.fromDevice(2 * m.in + 1), .h = c.scale.fromDevice(2 * m.in + 1) };
        const radius = s.corner.radius;
        const e = s.corner.exponent;
        const night = s.look == .night;
        const much = s.shadow.strength * (if (active) @as(f32, 1) else 0.6) * (if (night) @as(f32, 1.25) else 0.7);
        c.shadow(box, radius, e, .{ .dy = s.shadow.down, .blur = s.shadow.size, .color = Color.black.withAlpha(@min(1, much)) });
        // Close by a second one, tighter, so the edge reads.
        c.shadow(box, radius, e, .{ .dy = 1, .blur = 4, .color = Color.black.withAlpha(@min(1, much * 0.5)) });
        if (s.shadow.line) c.box(.{ .x = box.x - px, .y = box.y - px, .w = box.w + 2 * px, .h = box.h + 2 * px }, .{
            .radius = if (radius > 0) radius + px else 0,
            .exponent = e,
            .fill = edge(s, active),
        });
        // The window itself lies there. Nothing of the shadow may shine through a see-through one.
        const hole = c.shapeOf(box, radius, e);
        for (0..@intCast(side)) |y| for (to.picture.pixels[y * to.picture.width ..][0..@intCast(side)], 0..) |*pixel, x| {
            const inside = std.math.clamp(0.5 - hole.distance(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5), 0, 1);
            if (inside > 0) pixel.* = faded(pixel.*, 1 - inside);
        };
    }

    fn faded(pixel: u32, much: f32) u32 {
        var out: u32 = 0;
        for ([_]u5{ 24, 16, 8, 0 }) |shift| out = out << 8 | @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(pixel >> shift & 0xff)) * much)));
        return out;
    }

    /// The panel with the names of the windows. Their pictures go on top of it. The picture is
    /// larger than the panel by `Cards.room` on each side, for its shadow.
    pub fn chooser(q: *Pen, at: *?Plate, cards: *const Cards, titles: []const []const u8, s: *const Style, scale: u32) Allocator.Error!void {
        const all = cards.panel;
        const room = Cards.room;
        const px = zui.draw.Scale{ .per120 = scale };
        const w: u32 = @intFromFloat(@round(px.device(@floatFromInt(all.width() + 2 * room))));
        const h: u32 = @intFromFloat(@round(px.device(@floatFromInt(all.height() + 2 * room))));
        const to = try q.renew(at, w, h, false);
        var c = canvas(to, scale);
        const colors = s.colors();
        const box: Area = .{ .x = room, .y = room, .w = @floatFromInt(all.width()), .h = @floatFromInt(all.height()) };
        // Concentric with the cards in it.
        const radius = s.corner.radius + Cards.pad - 2;
        c.shadow(box, radius, s.corner.exponent, .{ .dy = 10, .blur = room - 12, .color = Color.black.withAlpha(0.5) });
        c.box(box, .{ .radius = radius, .exponent = s.corner.exponent, .fill = .hex(colors.panel), .border = .{ .width = 1, .color = Color.hex(colors.panel).mix(.hex(colors.hair), 0.09) } });
        const style: zui.text.Style = q.sized(12);
        const high = lineHeight(q, style);
        for (cards.at[0..cards.count], titles) |card, title| {
            const width = zui.text.measure(&q.faces.fonts, style, title);
            const most: f32 = @floatFromInt(card.width() - 2 * Cards.edge);
            const x = @as(f32, @floatFromInt(card.x0 + room)) + Cards.edge + @max(0, (most - width) / 2);
            const y = @as(f32, @floatFromInt(card.y1 + room - Cards.edge - Cards.name)) + (Cards.name - high) / 2 + 2;
            q.words(&c, style, x, y, .hex(colors.ink), title, most);
        }
    }
};

/// Where the windows to choose from lie on the panel.
pub const Cards = struct {
    /// On the screen, in units.
    panel: Rect = .{},
    /// From the panel's corner.
    at: [most]Rect = undefined,
    count: usize = 0,

    pub const most = 64;
    /// Around the panel, for its shadow.
    pub const room = 48;
    /// From the panel's edge to the cards, from a card's edge to what is on it, and between cards.
    pub const pad = 12;
    pub const edge = 8;
    const between = 6;
    pub const name = 18;

    /// The place for a window's picture on its card, from the panel's corner.
    pub fn picture(c: *const Cards, i: usize) Rect {
        const r = c.at[i];
        return .{ .x0 = r.x0 + edge, .y0 = r.y0 + edge, .x1 = r.x1 - edge, .y1 = r.y1 - edge - name };
    }

    pub fn pick(c: *const Cards, x: f64, y: f64) ?usize {
        for (c.at[0..c.count], 0..) |r, i| if (holds(r.moved(c.panel.x0, c.panel.y0), x, y)) return i;
        return null;
    }

    /// `sizes` of the windows. The largest pictures that fit into most of `area`, in rows.
    pub fn of(sizes: []const [2]i32, area: Rect) Cards {
        const wide = @max(200, @divFloor(area.width() * 9, 10)) - 2 * pad;
        const tall = @max(120, @divFloor(area.height() * 9, 10)) - 2 * pad;
        var c: Cards = .{ .count = @min(sizes.len, most) };
        for ([_]i32{ 150, 120, 96, 72, 52, 36, 24, 12 }) |high| if (c.lay(sizes[0..c.count], high, wide) <= tall) break;
        const size = [2]i32{ c.panel.width(), c.panel.height() };
        c.panel = .of(area.x0 + @divFloor(area.width() - size[0], 2), area.y0 + @divFloor(area.height() - size[1], 2), size[0], size[1]);
        return c;
    }

    /// Lays them in rows with pictures so high. Says how high it all is.
    fn lay(c: *Cards, sizes: []const [2]i32, high: i32, wide: i32) i32 {
        const full = high + 2 * edge + name;
        var widest: i32 = 0;
        var y: i32 = pad;
        var i: usize = 0;
        while (i < sizes.len) {
            const first = i;
            var x: i32 = 0;
            while (i < sizes.len) : (i += 1) {
                const s = sizes[i];
                const own: i32 = @intCast(@divFloor(@as(i64, high) * @max(1, s[0]), @max(1, s[1])));
                const w = @min(wide, @max(@divFloor(high * 3, 4), @min(own, high * 2)) + 2 * edge);
                if (i > first and x + w > wide) break;
                c.at[i] = .of(x, y, w, full);
                x += w + between;
            }
            const row = x - between;
            widest = @max(widest, row);
            // Its width for now; the row is moved to the middle below.
            for (c.at[first..i]) |*r| r.* = r.moved(-@divFloor(row, 2), 0);
            y += full + between;
        }
        const w = widest + 2 * pad;
        for (c.at[0..sizes.len]) |*r| r.* = r.moved(@divFloor(w, 2), 0);
        c.panel = .of(0, 0, w, y - between + pad);
        return y - between - pad;
    }
};

test "a shadow reaches into the round corners, and nothing of it is under the window" {
    const gpa = std.testing.allocator;
    var q: Pen = try .init(gpa);
    defer q.deinit();
    const s: Style = .{};
    var at: ?Plate = null;
    defer if (at) |*plate| plate.deinit(gpa);
    for ([_]bool{ true, false }) |active| {
        try q.shade(&at, active, &s, 120);
        const m: Shade = .of(&s, 120);
        const wide = at.?.picture.width;
        const pixels = at.?.picture.pixels;
        const corner: usize = @intCast(m.out);
        const inside: usize = @intCast(m.out + m.in);
        try std.testing.expect(pixels[corner * wide + corner] >> 24 > 0);
        try std.testing.expectEqual(@as(u32, 0), pixels[inside * wide + inside]);
        try std.testing.expectEqual(@as(u32, 0), pixels[inside * wide + corner]);
        try std.testing.expect(pixels[inside * wide + corner - 1] >> 24 > 0);
    }
}

test "the buttons lie in the bar and never touch" {
    for ([_]bool{ true, false }) |grow| {
        var last: ?Rect = null;
        for (std.enums.values(Button)) |b| {
            const r = buttonAt(b, 300, 34, grow) orelse {
                try std.testing.expect(b == .maximize and !grow);
                continue;
            };
            try std.testing.expect(r.x0 >= 0 and r.y0 == gap and r.y1 == 34 - gap and r.x1 <= 300 - gap);
            if (last) |l| try std.testing.expect(r.x0 >= l.x1 + gap);
            last = r;
            try std.testing.expectEqual(b, pickButton(@floatFromInt(r.x0), @floatFromInt(r.y1 - 1), 300, 34, grow).?);
        }
    }
    try std.testing.expectEqual(null, pickButton(100, 10, 300, 34, true));
    // Hardly any room: only the one that closes is left.
    try std.testing.expect(buttonAt(.close, 45, 34, true) != null and buttonAt(.maximize, 45, 34, true) == null);
}

test "the windows to choose from stay on the screen and apart" {
    var random = std.Random.DefaultPrng.init(3);
    const rnd = random.random();
    for (0..400) |_| {
        var sizes: [Cards.most][2]i32 = undefined;
        const n = rnd.intRangeAtMost(usize, 1, Cards.most);
        for (sizes[0..n]) |*s| s.* = .{ rnd.intRangeAtMost(i32, 0, 5000), rnd.intRangeAtMost(i32, 0, 3000) };
        const area: Rect = .of(0, 0, rnd.intRangeAtMost(i32, 900, 3840), rnd.intRangeAtMost(i32, 600, 2160));
        const c: Cards = .of(sizes[0..n], area);
        try std.testing.expect(c.panel.x0 >= area.x0 and c.panel.y0 >= area.y0 and c.panel.x1 <= area.x1 and c.panel.y1 <= area.y1);
        for (c.at[0..n], 0..) |r, i| {
            try std.testing.expect(r.x0 >= Cards.pad and r.y0 >= Cards.pad and r.x1 <= c.panel.width() - Cards.pad and r.y1 <= c.panel.height() - Cards.pad);
            try std.testing.expect(!c.picture(i).empty());
            for (c.at[0..i]) |o| try std.testing.expect(r.x0 >= o.x1 + Cards.between or o.x0 >= r.x1 + Cards.between or r.y0 >= o.y1 + Cards.between or o.y0 >= r.y1 + Cards.between);
        }
    }
}
