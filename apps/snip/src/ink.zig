//! What can be drawn on a picture: arrows, boxes, strokes of a pen or a marker, words, numbers, and a cover over what
//! nobody is to see. Here is how each looks, where it is touched, and how it moves. Who draws, and when, is in sketch.zig.
//!
//! All places are in pixels of the picture. The same code draws on the screen and into the picture that is saved, so the
//! one looks like the other.
//!
//! A cover is made only from the colours around it. Blurred or coarse words can be worked out again from what is left of
//! them (Flameshot does it this way for the same reason); here nothing of them is left.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");

const draw = zui.draw;
const text = zui.text;
const Color = draw.Color;
const Rect = draw.Rect;
const P = [2]f32;

pub const Tool = enum { arrow, box, pen, marker, words, number, cover };

/// What each can be besides: the first one is the usual.
pub const ways = struct {
    pub const arrow = enum(u8) { one, both, line };
    pub const box = enum(u8) { frame, oval, full };
    pub const pen = enum(u8) { smooth, arrow };
    pub const marker = enum(u8) { free, straight };
    pub const words = enum(u8) { plain, label };
    pub const number = enum(u8) { full, ring };
    pub const cover = enum(u8) { tiles, plain };
};

pub const thinnest = 1;
pub const thickest = 12;

pub const Thing = struct {
    tool: Tool,
    /// One of `ways`.
    way: u8 = 0,
    colour: u24,
    /// How thick, in units of the screen: 1 to 12. Words and numbers are larger with it.
    thick: f32,
    /// From here to there. Of words the middle of their left end, of a number its middle.
    a: P,
    b: P = .{ 0, 0 },
    /// An arrow goes through here. Null: it is straight.
    bend: ?P = null,
    /// A stroke, and how far all of it was moved since.
    points: []const P = &.{},
    by: P = .{ 0, 0 },
    words: []const u8 = "",
    /// How wide they are, in pixels.
    wide: f32 = 0,
    number: u32 = 0,
    /// Tells it from the others for as long as the picture is drawn on.
    key: u32 = 0,

    fn is(t: *const Thing, comptime way: anytype) bool {
        return t.way == @backingInt(way);
    }
    pub fn middle(t: *const Thing) P {
        return t.bend orelse .{ (t.a[0] + t.b[0]) / 2, (t.a[1] + t.b[1]) / 2 };
    }
    /// Where a curve through `middle` is pulled to.
    fn pull(t: *const Thing) P {
        const m = t.middle();
        return .{ 2 * m[0] - (t.a[0] + t.b[0]) / 2, 2 * m[1] - (t.a[1] + t.b[1]) / 2 };
    }
    pub fn rect(t: *const Thing) Rect {
        return .{ .x = @min(t.a[0], t.b[0]), .y = @min(t.a[1], t.b[1]), .w = @abs(t.a[0] - t.b[0]), .h = @abs(t.a[1] - t.b[1]) };
    }
    fn letters(t: *const Thing) f32 {
        return 12 + 2.4 * t.thick;
    }
    fn radius(t: *const Thing) f32 {
        return 8 + 1.5 * t.thick;
    }
    fn brush(t: *const Thing) f32 {
        return 10 + 2 * t.thick;
    }

    pub fn move(t: *Thing, d: P) void {
        for ([_]*P{ &t.a, &t.b, &t.by }) |p| p.* = plus(p.*, d);
        if (t.bend) |*p| p.* = plus(p.*, d);
    }

    /// The places where a hand can take it to give it another shape.
    pub fn grips(t: *const Thing, out: *[4]Grip) []const Grip {
        switch (t.tool) {
            .arrow => {
                out[0..3].* = .{ .{ .what = .a, .at = t.a }, .{ .what = .b, .at = t.b }, .{ .what = .bend, .at = t.middle() } };
                return out[0..3];
            },
            .box, .cover => {
                out.* = .{ .{ .what = .a, .at = t.a }, .{ .what = .b, .at = t.b }, .{ .what = .ab, .at = .{ t.a[0], t.b[1] } }, .{ .what = .ba, .at = .{ t.b[0], t.a[1] } } };
                return out;
            },
            else => return &.{},
        }
    }
    pub fn take(t: *Thing, what: Grip.What, to: P) void {
        switch (what) {
            .a, .b => {
                const end = if (what == .a) &t.a else &t.b;
                // The bend keeps its place between the two.
                if (t.bend) |*m| m.* = .{ m[0] + (to[0] - end[0]) / 2, m[1] + (to[1] - end[1]) / 2 };
                end.* = to;
            },
            .bend => t.bend = to,
            .ab => {
                t.a[0] = to[0];
                t.b[1] = to[1];
            },
            .ba => {
                t.b[0] = to[0];
                t.a[1] = to[1];
            },
        }
    }

    /// Whether a press there is on it. `per`: pixels to a unit.
    pub fn touches(t: *const Thing, p: P, per: f32) bool {
        const near = (4 + @max(4, t.thick / 2)) * per;
        switch (t.tool) {
            .arrow => {
                const q = t.pull();
                var from = t.a;
                for (1..25) |i| {
                    const to = curve(t.a, q, t.b, @as(f32, @floatFromInt(i)) / 24);
                    if (away(p, from, to) <= near) return true;
                    from = to;
                }
                return false;
            },
            .box => {
                const r = t.rect();
                if (t.is(ways.box.full)) return r.contains(p[0], p[1]);
                if (t.is(ways.box.oval)) {
                    const rx = @max(r.w / 2, 1);
                    const ry = @max(r.h / 2, 1);
                    const x = (p[0] - r.x - rx) / rx;
                    const y = (p[1] - r.y - ry) / ry;
                    return @abs(@sqrt(x * x + y * y) - 1) * @min(rx, ry) <= near;
                }
                return grown(r, near).contains(p[0], p[1]) and !(r.w > 2 * near and r.h > 2 * near and grown(r, -near).contains(p[0], p[1]));
            },
            .pen, .marker => {
                const reach = if (t.tool == .marker) @max(near, t.brush() / 2 * per) else near;
                const q = minus(p, t.by);
                if (t.points.len == 1) return away(q, t.points[0], t.points[0]) <= reach;
                for (t.points[0..t.points.len -| 1], 1..) |from, i| if (away(q, from, t.points[i]) <= reach) return true;
                return false;
            },
            .words, .number, .cover => return grown(t.bounds(per), 2 * per).contains(p[0], p[1]),
        }
    }

    /// All that it covers, its shadow aside.
    pub fn bounds(t: *const Thing, per: f32) Rect {
        const half = t.thick / 2 * per;
        switch (t.tool) {
            .arrow => {
                var r = around(t.a, t.b);
                for (1..8) |i| r = with(r, curve(t.a, t.pull(), t.b, @as(f32, @floatFromInt(i)) / 8));
                return grown(r, half + headOf(t, per) * 0.55);
            },
            .box => return grown(t.rect(), if (t.is(ways.box.full)) 0 else half),
            .cover => return t.rect(),
            .pen, .marker => {
                if (t.points.len == 0) return .{ .x = t.a[0], .y = t.a[1], .w = 0, .h = 0 };
                var r = around(t.points[0], t.points[0]);
                for (t.points[1..]) |p| r = with(r, p);
                r.x += t.by[0];
                r.y += t.by[1];
                return grown(r, if (t.tool == .marker) t.brush() / 2 * per else half + if (t.is(ways.pen.arrow)) headOf(t, per) * 0.55 else 0);
            },
            .words => {
                const high = t.letters() * 1.42 * per;
                return .{ .x = t.a[0] - 7 * per, .y = t.a[1] - high / 2, .w = t.wide + 14 * per, .h = high };
            },
            .number => {
                const r = t.radius() * per;
                return .{ .x = t.a[0] - r, .y = t.a[1] - r, .w = 2 * r, .h = 2 * r };
            },
        }
    }

    /// Too small to be meant.
    pub fn nothing(t: *const Thing, per: f32) bool {
        return switch (t.tool) {
            .words => t.words.len == 0,
            .number => false,
            .pen, .marker => t.points.len < 2,
            .arrow => length(minus(t.a, t.b)) < 4 * per,
            .box, .cover => t.rect().w < 3 * per or t.rect().h < 3 * per,
        };
    }
};

pub const Grip = struct {
    what: What,
    at: P,
    pub const What = enum { a, b, bend, ab, ba };
};

/// The pixels below: blue, green, red, alpha.
pub const Ground = struct {
    pixels: []const u32,
    width: u32,
    height: u32,

    pub fn at(g: *const Ground, x: f32, y: f32) u24 {
        const i: usize = @intFromFloat(std.math.clamp(x, 0, @as(f32, @floatFromInt(g.width - 1))));
        const j: usize = @intFromFloat(std.math.clamp(y, 0, @as(f32, @floatFromInt(g.height - 1))));
        return @truncate(g.pixels[j * g.width + i]);
    }
};

/// Where the picture lies in what is drawn into.
pub const View = struct {
    /// The pixel in its corner.
    from: P = .{ 0, 0 },
    /// So large is a pixel there.
    by: f32 = 1,
    /// Pixels to a unit of the screen: all that is thick or round is so much larger.
    per: f32 = 1,

    pub fn to(v: View, p: P) P {
        return .{ (p[0] - v.from[0]) * v.by, (p[1] - v.from[1]) * v.by };
    }
    pub fn back(v: View, p: P) P {
        return .{ p[0] / v.by + v.from[0], p[1] / v.by + v.from[1] };
    }
    pub fn rectTo(v: View, r: Rect) Rect {
        const p = v.to(.{ r.x, r.y });
        return .{ .x = p[0], .y = p[1], .w = r.w * v.by, .h = r.h * v.by };
    }
    /// A size in units.
    fn size(v: View, units: f32) f32 {
        return units * v.per * v.by;
    }
};

fn wordStyle(size: f32) text.Style {
    return .{ .face = kit.Face.bold.id(), .size = size };
}
/// How wide the words of `t` are, in pixels.
pub fn measure(fonts: *const text.Fonts, t: *const Thing, words: []const u8, per: f32) f32 {
    return text.measure(fonts, wordStyle(t.letters() * per), words);
}

/// Adds it to the list. `ground`: what is below, for a cover; without it a cover is plain grey until it is there.
pub fn paint(l: *draw.List, fonts: *const text.Fonts, t: *const Thing, v: View, ground: ?*const Ground) error{OutOfMemory}!void {
    const colour: Color = .hex(t.colour);
    const w = v.size(t.thick);
    switch (t.tool) {
        .arrow => {
            const a = v.to(t.a);
            const b = v.to(t.b);
            const q = v.to(t.pull());
            const head = headOf(t, v.per) * v.by;
            // The line ends inside the heads, or its round end looks out at the tip.
            const in = head * 0.5;
            const line = t.is(ways.arrow.line);
            const from = if (t.is(ways.arrow.both)) towards(a, q, in) else a;
            const end = if (line) b else towards(b, q, in);
            for (shadows(v)) |s| {
                try strokeOf(l, &.{ from, q, end }, w + s.more, s.colour, s.down);
                if (!line) try headAt(l, b, q, head, s.more, s.colour, s.down);
                if (t.is(ways.arrow.both)) try headAt(l, a, q, head, s.more, s.colour, s.down);
            }
            try strokeOf(l, &.{ from, q, end }, w, colour, 0);
            if (!line) try headAt(l, b, q, head, v.size(1), colour, 0);
            if (t.is(ways.arrow.both)) try headAt(l, a, q, head, v.size(1), colour, 0);
        },
        .box => {
            const r = v.rectTo(t.rect());
            if (t.is(ways.box.oval)) {
                for (shadows(v)) |s| try ovalOf(l, r, w + s.more, s.colour, s.down);
                return ovalOf(l, r, w, colour, 0);
            }
            const round = @min(v.size(7), @min(r.w, r.h) / 3);
            const full = t.is(ways.box.full);
            for (shadows(v)) |s| {
                const o = grown(r, if (full) s.more / 2 else (w + s.more) / 2);
                const at: Rect = .{ .x = o.x, .y = o.y + s.down, .w = o.w, .h = o.h };
                if (full) try l.box(at, .{ .radius = round, .fill = s.colour }, null) else try l.box(at, .{ .radius = round + (w + s.more) / 2, .border = .{ .width = w + s.more, .color = s.colour } }, null);
            }
            if (full) return l.box(r, .{ .radius = round, .fill = colour }, null);
            try l.box(grown(r, w / 2), .{ .radius = round + w / 2, .border = .{ .width = w, .color = colour } }, null);
        },
        .pen => {
            for (shadows(v)) |s| try strokePoints(l, t, v, w + s.more, s.colour, s.down);
            try strokePoints(l, t, v, w, colour, 0);
            if (t.is(ways.pen.arrow) and t.points.len > 3) {
                const n = t.points.len;
                const tip = v.to(plus(t.points[n - 1], t.by));
                // From a little way back: the last two points may lie anywhere beside each other.
                var i = n - 1;
                const far = headOf(t, v.per) * 0.8;
                while (i > 0 and length(minus(t.points[i], t.points[n - 1])) < far) i -= 1;
                try headAt(l, tip, v.to(plus(t.points[i], t.by)), headOf(t, v.per) * v.by, v.size(1), colour, 0);
            }
        },
        .marker => try strokePoints(l, t, v, v.size(t.brush()), colour.withAlpha(0.42), 0),
        .words => {
            const style = wordStyle(v.size(t.letters()));
            const at = v.to(t.a);
            const top = at[1] - fonts.get(style.face).lineHeight(style.size) / 2;
            if (t.is(ways.words.label)) {
                try l.box(v.rectTo(t.bounds(v.per)), .{ .radius = v.size(5), .fill = colour }, null);
                _ = try text.render.addText(l, fonts, style, at[0], top, inkOn(t.colour), t.words, null);
                return;
            }
            const one = v.size(1);
            for ([_]P{ .{ 0, one }, .{ one, 0 }, .{ -one, 0 }, .{ 0, 2 * one } }) |o| _ = try text.render.addText(l, fonts, style, at[0] + o[0], top + o[1], Color.black.withAlpha(0.14), t.words, null);
            _ = try text.render.addText(l, fonts, style, at[0], top, colour, t.words, null);
        },
        .number => {
            const r = v.rectTo(t.bounds(v.per));
            const ring = t.is(ways.number.ring);
            for (shadows(v)) |s| {
                const o = grown(r, s.more / 2);
                try l.box(.{ .x = o.x, .y = o.y + s.down, .w = o.w, .h = o.h }, .{ .radius = o.w / 2, .exponent = draw.circle_exponent, .fill = s.colour }, null);
            }
            try l.box(r, .{ .radius = r.w / 2, .exponent = draw.circle_exponent, .fill = if (ring) Color.hex(0x14181a).withAlpha(0.72) else colour, .border = .{ .width = if (ring) v.size(2) else 0, .color = colour } }, null);
            var b: [12]u8 = undefined;
            const words = std.fmt.bufPrint(&b, "{d}", .{t.number}) catch unreachable;
            const style: text.Style = .{ .face = kit.Face.bold.id(), .size = v.size(t.radius()) * ([_]f32{ 1.1, 1.1, 0.95, 0.72 })[@min(words.len, 3)] };
            // In the middle by what is seen of it, not by the room a line takes.
            const ink = text.ink(fonts, style, words) orelse return;
            const c = v.to(t.a);
            _ = try text.render.addText(l, fonts, style, c[0] - (ink.left + ink.right) / 2, c[1] - (ink.top + ink.bottom) / 2 - fonts.get(style.face).ascent(style.size), if (ring) colour else inkOn(t.colour), words, null);
        },
        .cover => try coverUp(l, t, v, ground),
    }
}

/// Dark or white on that colour, whichever is read better.
pub fn inkOn(colour: u24) Color {
    const dark: Color = .hex(0x1b2022);
    return if (draw.color.contrast(.white, .hex(colour)) >= 2.4) .white else dark;
}

/// What makes it readable on any picture: the same once more below it, a little thicker, hardly seen.
const Shadow = struct { more: f32, colour: Color, down: f32 };
fn shadows(v: View) [2]Shadow {
    return .{
        .{ .more = v.size(3.5), .colour = Color.black.withAlpha(0.12), .down = v.size(1) },
        .{ .more = v.size(1.5), .colour = Color.black.withAlpha(0.2), .down = v.size(1) },
    };
}

fn headOf(t: *const Thing, per: f32) f32 {
    const all = (6 + 2.8 * t.thick) * per;
    // A short arrow isn't all head.
    return if (t.tool == .arrow) @min(all, @max(length(minus(t.a, t.b)) * 0.6, 4 * per)) else all;
}
/// Its tip at `p`, away from `from`.
fn headAt(l: *draw.List, p: P, from: P, size: f32, edge: f32, colour: Color, down: f32) error{OutOfMemory}!void {
    const d = minus(p, from);
    const n = @max(length(d), 0.001);
    const x: P = .{ d[0] / n, d[1] / n };
    const tip: P = .{ p[0], p[1] + down };
    const side = size * 0.5;
    const corner = struct {
        fn at(o: P, along: P, back_: f32, out: f32) P {
            return .{ o[0] - along[0] * back_ - along[1] * out, o[1] - along[1] * back_ + along[0] * out };
        }
    }.at;
    const shape = [_]P{ tip, corner(tip, x, size, side), corner(tip, x, size * 0.72, 0), corner(tip, x, size, -side) };
    try outline(l, &shape, .{ .fill = colour, .stroke = if (colour.a == 1) colour else .transparent, .stroke_width = edge, .closed = true });
}

/// Straight lines from point to point.
fn outline(l: *draw.List, points: []const P, style: draw.canvas.PathStyle) error{OutOfMemory}!void {
    const r = roomOf(points);
    var p = l.pen(r, .{ r.w, r.h });
    for (points, 0..) |q, i| if (i == 0) p.moveTo(.{ q[0] - r.x, q[1] - r.y }) else p.lineTo(.{ q[0] - r.x, q[1] - r.y });
    if (style.closed) p.close();
    try p.finish(style);
}
/// A curve from the first point to the third, pulled towards the second.
fn strokeOf(l: *draw.List, points: *const [3]P, w: f32, colour: Color, down: f32) error{OutOfMemory}!void {
    const r = roomOf(points);
    var p = l.pen(.{ .x = r.x, .y = r.y + down, .w = r.w, .h = r.h }, .{ r.w, r.h });
    p.moveTo(.{ points[0][0] - r.x, points[0][1] - r.y });
    p.quadTo(.{ points[1][0] - r.x, points[1][1] - r.y }, .{ points[2][0] - r.x, points[2][1] - r.y });
    try p.finish(.{ .stroke = colour, .stroke_width = w });
}
fn ovalOf(l: *draw.List, r: Rect, w: f32, colour: Color, down: f32) error{OutOfMemory}!void {
    const wide = @max(r.w, 0.5);
    const high = @max(r.h, 0.5);
    var p = l.pen(.{ .x = r.x, .y = r.y + down, .w = wide, .h = high }, .{ wide, high });
    p.circle(.{ wide / 2, high / 2 }, .{ wide / 2, high / 2 });
    try p.finish(.{ .stroke = colour, .stroke_width = w });
}
/// A stroke of the hand: curves from middle to middle, so that it has no corners where the mouse was seen.
fn strokePoints(l: *draw.List, t: *const Thing, v: View, w: f32, colour: Color, down: f32) error{OutOfMemory}!void {
    const all = t.points;
    if (all.len == 0) return;
    var box = around(all[0], all[0]);
    for (all[1..]) |p| box = with(box, p);
    box.x += t.by[0];
    box.y += t.by[1];
    const r = v.rectTo(grown(box, 1));
    var p = l.pen(.{ .x = r.x, .y = r.y + down, .w = r.w, .h = r.h }, .{ r.w, r.h });
    const in = struct {
        fn at(q: P, of: *const Thing, view: View, room: Rect) P {
            const o = view.to(plus(q, of.by));
            return .{ o[0] - room.x, o[1] - room.y };
        }
    }.at;
    p.moveTo(in(all[0], t, v, r));
    if (all.len > 2) for (all[1 .. all.len - 1], 2..) |q, i| {
        const a = in(q, t, v, r);
        const b = in(all[i], t, v, r);
        p.quadTo(a, .{ (a[0] + b[0]) / 2, (a[1] + b[1]) / 2 });
    };
    p.lineTo(in(all[all.len - 1], t, v, r));
    try p.finish(.{ .stroke = colour, .stroke_width = w });
}

/// At most so many tiles along a side: a large cover has larger ones.
const most_tiles = 26;

fn coverUp(l: *draw.List, t: *const Thing, v: View, ground: ?*const Ground) error{OutOfMemory}!void {
    const r = t.rect();
    // Whole pixels: between two of them something of what is below would shine through.
    const x0 = @floor(r.x);
    const y0 = @floor(r.y);
    const x1 = @ceil(r.x + r.w);
    const y1 = @ceil(r.y + r.h);
    const g = ground orelse return l.box(v.rectTo(.{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 }), .{ .fill = .hex(0x3a4044) }, null);
    if (t.is(ways.cover.plain)) {
        const c: Color = .hex(g.at(x0 - 2, y0 - 2));
        return l.box(v.rectTo(.{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 }), .{ .fill = c.mix(.hex(0x808080), 0.18) }, null);
    }
    const side = @max((5 + 1.3 * t.thick) * v.per, @max(x1 - x0, y1 - y0) / most_tiles);
    const nx: u32 = @intFromFloat(@max(1, @round((x1 - x0) / side)));
    const ny: u32 = @intFromFloat(@max(1, @round((y1 - y0) / side)));
    // All of it once, so that no line of what is below is seen between two tiles.
    try l.box(v.rectTo(.{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 }), .{ .fill = .hex(g.at(x0 - 2, y0 - 2)) }, null);
    // The same shades each time it is drawn.
    var random: std.Random.DefaultPrng = .init(7);
    for (0..ny) |j| for (0..nx) |i| {
        const u = (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(nx));
        const s = (@as(f32, @floatFromInt(j)) + 0.5) / @as(f32, @floatFromInt(ny));
        const x = x0 + u * (x1 - x0);
        const y = y0 + s * (y1 - y0);
        const level = Color.hex(g.at(x0 - 2, y)).mix(.hex(g.at(x1 + 1, y)), u);
        const upright = Color.hex(g.at(x, y0 - 2)).mix(.hex(g.at(x, y1 + 1)), s);
        const shade = random.random().float(f32) - 0.4;
        const c = level.mix(upright, 0.5).mix(if (shade > 0) .white else .black, @abs(shade) * 0.3);
        const left = @round(x0 + (x1 - x0) * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(nx)));
        const right = @round(x0 + (x1 - x0) * @as(f32, @floatFromInt(i + 1)) / @as(f32, @floatFromInt(nx)));
        const top = @round(y0 + (y1 - y0) * @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(ny)));
        const low = @round(y0 + (y1 - y0) * @as(f32, @floatFromInt(j + 1)) / @as(f32, @floatFromInt(ny)));
        try l.box(v.rectTo(.{ .x = left, .y = top, .w = right - left, .h = low - top }), .{ .fill = c }, null);
    };
}

// ── into a picture ───────────────────────────────────────────────────────────────────────────

/// So many rows at a time: the room it takes doesn't grow with the picture.
const strip = 256;

/// Draws all of it into `pixels`, which begin at the pixel `from` of the picture they were drawn on.
pub fn into(gpa: std.mem.Allocator, renderer: *text.Renderer, pixels: []u32, width: u32, height: u32, from: P, per: f32, things: []const Thing, ground: ?*const Ground) error{OutOfMemory}!void {
    var l: draw.List = .init(gpa);
    defer l.deinit();
    const room = try gpa.alloc(u32, @as(usize, width) * @min(height, strip));
    defer gpa.free(room);
    var y: u32 = 0;
    while (y < height) : (y += strip) {
        const rows = @min(strip, height - y);
        const top = from[1] + @as(f32, @floatFromInt(y));
        const here: Rect = .{ .x = from[0], .y = top, .w = @floatFromInt(width), .h = @floatFromInt(rows) };
        l.reset();
        for (things) |*t| {
            const r = grown(t.bounds(per), 8 * per);
            if (r.y > here.y + here.h or r.y + r.h < here.y) continue;
            try paint(&l, renderer.fonts, t, .{ .from = .{ here.x, here.y }, .per = per }, ground);
        }
        if (l.commands.items.len == 0) continue;
        var c: draw.Canvas = .init(room[0 .. @as(usize, width) * rows], width, rows, .argb8888, .one);
        draw.replayAll(&c, &l, .{ .background = .transparent, .text = renderer.textRenderer() });
        const at = @as(usize, y) * width;
        draw.canvas.overRow(.argb8888, pixels[at..][0 .. @as(usize, width) * rows], room[0 .. @as(usize, width) * rows]);
    }
}

// ── places ───────────────────────────────────────────────────────────────────────────────────

pub fn plus(a: P, b: P) P {
    return .{ a[0] + b[0], a[1] + b[1] };
}
pub fn minus(a: P, b: P) P {
    return .{ a[0] - b[0], a[1] - b[1] };
}
pub fn length(a: P) f32 {
    return @sqrt(a[0] * a[0] + a[1] * a[1]);
}
pub fn grown(r: Rect, by: f32) Rect {
    return .{ .x = r.x - by, .y = r.y - by, .w = @max(0, r.w + 2 * by), .h = @max(0, r.h + 2 * by) };
}
fn around(a: P, b: P) Rect {
    return .{ .x = @min(a[0], b[0]), .y = @min(a[1], b[1]), .w = @abs(a[0] - b[0]), .h = @abs(a[1] - b[1]) };
}
fn with(r: Rect, p: P) Rect {
    const x = @min(r.x, p[0]);
    const y = @min(r.y, p[1]);
    return .{ .x = x, .y = y, .w = @max(r.x + r.w, p[0]) - x, .h = @max(r.y + r.h, p[1]) - y };
}
/// Never flat: a shape is stretched into it.
fn roomOf(points: []const P) Rect {
    var r = around(points[0], points[0]);
    for (points[1..]) |p| r = with(r, p);
    return grown(r, 1);
}
fn towards(p: P, to: P, far: f32) P {
    const d = minus(to, p);
    const n = @max(length(d), 0.001);
    const k = @min(far, n) / n;
    return .{ p[0] + d[0] * k, p[1] + d[1] * k };
}
fn curve(a: P, q: P, b: P, t: f32) P {
    const s = 1 - t;
    return .{ s * s * a[0] + 2 * s * t * q[0] + t * t * b[0], s * s * a[1] + 2 * s * t * q[1] + t * t * b[1] };
}
/// How far `p` is from the line between two points.
fn away(p: P, a: P, b: P) f32 {
    const d = minus(b, a);
    const n = d[0] * d[0] + d[1] * d[1];
    const t = if (n == 0) 0 else std.math.clamp(((p[0] - a[0]) * d[0] + (p[1] - a[1]) * d[1]) / n, 0, 1);
    return length(minus(p, .{ a[0] + d[0] * t, a[1] + d[1] * t }));
}
/// Held with Shift: an arrow goes straight, or at half a right angle; a box is as wide as high.
pub fn tidy(tool: Tool, a: P, b: P) P {
    const d = minus(b, a);
    switch (tool) {
        .arrow => {
            const step = std.math.pi / 4.0;
            const turn = @round(std.math.atan2(d[1], d[0]) / step) * step;
            const n = length(d);
            return .{ a[0] + n * @cos(turn), a[1] + n * @sin(turn) };
        },
        .box, .cover => {
            const n = @max(@abs(d[0]), @abs(d[1]));
            return .{ a[0] + std.math.copysign(n, d[0]), a[1] + std.math.copysign(n, d[1]) };
        },
        // A straight stroke.
        else => return if (@abs(d[0]) > @abs(d[1])) .{ b[0], a[1] } else .{ a[0], b[1] },
    }
}
