//! From a list of pictures and places to the pixels of a screen.
//!
//! Each frame has a list of what is shown, from the bottom to the top. Compared with the list of
//! the frame before, it tells what must be drawn again; the rest of the screen stays as it is. Then
//! the parts are shared out from the top down, so what is hidden under something solid is never
//! drawn, and drawn from the bottom up.
//!
//! A pixel never depends on which part was drawn: drawing a bit of the screen gives exactly what
//! drawing all of it would give. The tests hold it to that.
//!
//! The planning is the same whoever draws: the processor (here) or the graphics card (card.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Rect = @import("region.zig").Rect;
const Region = @import("region.zig").Region;
const Surface = @import("surface.zig").Surface;
const objects = @import("objects.zig");
const Picture = objects.Picture;
const Plate = objects.Plate;
const Shot = @import("card.zig").Shot;
const Shape = @import("zui").draw.canvas.Shape;

/// A length in device pixels: units times scale / 120, the half away from zero, as
/// `wp_fractional_scale` wants it.
pub fn toPixels(units: i32, scale: u32) i32 {
    const n = @divFloor(@as(i64, units) * scale + 60, 120);
    return @intCast(std.math.clamp(n, std.math.minInt(i32) / 2, std.math.maxInt(i32) / 2));
}

/// A shape with round corners that a picture is cut to, in device pixels.
pub const Clip = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    radius: f32 = 0,
    /// Of the corners: 2 is a circle's, more is squarer.
    exponent: f32 = 2,
    /// Only the edge, so thick. 0: all of it.
    ring: f32 = 0,

    pub fn of(r: Rect, radius: f32, exponent: f32) Clip {
        return .{ .x0 = @floatFromInt(r.x0), .y0 = @floatFromInt(r.y0), .x1 = @floatFromInt(r.x1), .y1 = @floatFromInt(r.y1), .radius = radius, .exponent = exponent };
    }

    fn shape(c: *const Clip, in: f32) Shape {
        const hw = @max(0, (c.x1 - c.x0) / 2 - in);
        const hh = @max(0, (c.y1 - c.y0) / 2 - in);
        return .{ .cx = (c.x0 + c.x1) / 2, .cy = (c.y0 + c.y1) / 2, .hw = hw, .hh = hh, .r = @min(@max(0, c.radius - in), @min(hw, hh)), .e = c.exponent };
    }

    /// How much of the pixel whose middle is at (x, y) belongs to it, from 0 to 1. The card's
    /// program says the same (card.zig).
    pub fn cover(c: *const Clip, x: f32, y: f32) f32 {
        const outer = std.math.clamp(0.5 - c.shape(0).distance(x, y), 0, 1);
        if (c.ring == 0) return outer;
        return outer * (1 - std.math.clamp(0.5 - c.shape(c.ring).distance(x, y), 0, 1));
    }

    /// How far its corners reach in, in whole pixels.
    fn corner(c: *const Clip) i32 {
        return @as(i32, @intFromFloat(@ceil(@min(c.radius, @min(c.x1 - c.x0, c.y1 - c.y0) / 2)))) + 1;
    }
};

/// Everything about a shown picture that changes how it looks, but the pixels themselves.
const Look = struct {
    /// The pixels of the screen it may change.
    rect: Rect,
    /// Where it really is, if that isn't on whole pixels: x, y, width, height.
    pose: ?[4]f32 = null,
    clip: ?Clip = null,
    opacity: f32 = 1,
    picture: [2]u32,
    scale: i32,
    transform: u32,
    source: ?[4]f64,
    solid: bool,
};

pub const Element = struct {
    key: u64,
    /// What it shows: an app's picture or one of ours, or all of a window as the card drew it.
    from: union(enum) { picture: *Picture, shot: *Shot },
    /// What changed since the last frame, in the picture's pixels. Null: always all of it.
    fresh: ?*const Region = null,
    look: Look,
    units: [2]i32,
    /// Its pixels are the screen's pixels: nothing to stretch or turn.
    exact: bool,
    /// Made larger, each of its pixels is a square and not a blur. Only the card does that.
    crisp: bool = false,
    /// Where the picture's first pixel would be, if exact.
    at: [2]i32,

    /// Finds out whether it is exact.
    fn fit(e: *Element) void {
        const l = &e.look;
        if (l.transform != 0 or l.pose != null) return;
        const scale: f64 = @floatFromInt(l.scale);
        const src: [4]f64 = if (l.source) |v|
            .{ v[0] * scale, v[1] * scale, v[2] * scale, v[3] * scale }
        else
            .{ 0, 0, @floatFromInt(l.picture[0]), @floatFromInt(l.picture[1]) };
        if (src[2] != @as(f64, @floatFromInt(l.rect.width())) or src[3] != @as(f64, @floatFromInt(l.rect.height())) or
            @floor(src[0]) != src[0] or @floor(src[1]) != src[1]) return;
        e.exact = true;
        e.at = .{ l.rect.x0 - @as(i32, @intFromFloat(src[0])), l.rect.y0 - @as(i32, @intFromFloat(src[1])) };
    }

    /// The same for a part of it that its clip cuts, or doesn't.
    pub fn bare(e: *const Element, cut: bool) bool {
        return !cut and e.look.opacity == 1;
    }

    /// Whether nothing cuts it or lets what is below shine through.
    pub fn plain(e: *const Element) bool {
        return e.look.clip == null and e.look.opacity == 1;
    }
};

/// What a screen shows, from the bottom to the top.
pub const List = struct {
    gpa: Allocator,
    scale: u32,
    items: std.ArrayList(Element) = .empty,
    /// What surfaces are cut to from now on.
    clip: ?Clip = null,

    /// One of our own pictures.
    pub const Own = struct {
        key: u64,
        /// In pixels.
        rect: Rect = .{},
        pose: ?[4]f32 = null,
        /// The part of the picture to show, in its pixels: x, y, width, height.
        source: ?[4]f64 = null,
        clip: ?Clip = null,
        opacity: f32 = 1,
        /// Of a shot: nothing below shines through it.
        solid: bool = false,
        /// Of a shot: what is new in it. Null: always all of it.
        fresh: ?*const Region = null,
        crisp: bool = false,
    };

    /// Adds a picture of ours.
    pub fn addPlate(list: *List, plate: *Plate, o: Own) Allocator.Error!void {
        const pic = &plate.picture;
        return list.addOwn(.{ .picture = pic }, .{ pic.width, pic.height }, pic.solid, &plate.fresh, o);
    }

    /// Adds a whole window as the card drew it.
    pub fn addShot(list: *List, shot: *Shot, o: Own) Allocator.Error!void {
        return list.addOwn(.{ .shot = shot }, .{ shot.width, shot.height }, o.solid, o.fresh, o);
    }

    fn addOwn(list: *List, from: @FieldType(Element, "from"), picture: [2]u32, solid: bool, fresh: ?*const Region, o: Own) Allocator.Error!void {
        var clip = o.clip;
        const rect = if (o.pose) |at| at: {
            // Its edges lie between pixels, so they are cut softly.
            if (clip == null) clip = .{ .x0 = at[0], .y0 = at[1], .x1 = at[0] + at[2], .y1 = at[1] + at[3] };
            const far = 1 << 24;
            for (at) |v| if (!(@abs(v) < far)) return;
            break :at Rect{
                .x0 = @intFromFloat(@floor(at[0])),
                .y0 = @intFromFloat(@floor(at[1])),
                .x1 = @intFromFloat(@ceil(at[0] + at[2])),
                .y1 = @intFromFloat(@ceil(at[1] + at[3])),
            };
        } else o.rect;
        if (rect.empty() or !(o.opacity > 0)) return;
        if (o.pose) |at| if (!(at[2] > 0 and at[3] > 0)) return;
        var e: Element = .{
            .key = o.key,
            .from = from,
            .fresh = fresh,
            .look = .{ .rect = rect, .pose = o.pose, .clip = clip, .opacity = o.opacity, .picture = picture, .scale = 1, .transform = 0, .source = o.source, .solid = solid },
            .units = .{ rect.width(), rect.height() },
            .exact = false,
            .crisp = o.crisp,
            .at = .{ rect.x0, rect.y0 },
        };
        e.fit();
        try list.items.append(list.gpa, e);
    }

    /// Adds `e` once more, `fit` times as large: what is at `from` lies at `to`. Cut to `clip`.
    pub fn addSmall(list: *List, e: *const Element, from: [2]f32, to: [2]f32, fit: f32, clip: Clip) Allocator.Error!void {
        const r = [4]f32{ @floatFromInt(e.look.rect.x0), @floatFromInt(e.look.rect.y0), @floatFromInt(e.look.rect.width()), @floatFromInt(e.look.rect.height()) };
        const at = [4]f32{ to[0] + (r[0] - from[0]) * fit, to[1] + (r[1] - from[1]) * fit, r[2] * fit, r[3] * fit };
        const far = 1 << 24;
        for (at) |v| if (!(@abs(v) < far)) return;
        var new = e.*;
        new.key = e.key | 1 << 63;
        new.exact = false;
        new.look.pose = at;
        new.look.clip = clip;
        new.look.rect = (Rect{
            .x0 = @intFromFloat(@floor(@max(at[0], clip.x0))),
            .y0 = @intFromFloat(@floor(@max(at[1], clip.y0))),
            .x1 = @intFromFloat(@ceil(@min(at[0] + at[2], clip.x1))),
            .y1 = @intFromFloat(@ceil(@min(at[1] + at[3], clip.y1))),
        });
        if (new.look.rect.empty()) return;
        try list.items.append(list.gpa, new);
    }

    pub fn add(list: *List, s: *Surface, x: i32, y: i32, units: [2]i32) Allocator.Error!void {
        const pic = &s.picture.?;
        const rect: Rect = .of(toPixels(x, list.scale), toPixels(y, list.scale), toPixels(units[0], list.scale), toPixels(units[1], list.scale));
        if (rect.empty() or !(s.opacity > 0)) return;
        var element: Element = .{
            .key = s.key,
            .from = .{ .picture = pic },
            .fresh = &s.fresh,
            .units = units,
            .look = .{
                .rect = rect,
                .clip = list.clip,
                .picture = .{ pic.width, pic.height },
                .scale = s.scale,
                .transform = s.transform,
                .source = s.view.source,
                .opacity = s.opacity,
                .solid = pic.solid,
            },
            .exact = false,
            .at = .{ rect.x0, rect.y0 },
        };
        element.fit();
        try list.items.append(list.gpa, element);
    }
};

const Old = struct { key: u64, look: Look };

/// What lay in a part of the screen, to find out whether it is still the same.
pub const Memory = struct {
    area: Rect = .{},
    items: std.ArrayList(Old) = .empty,

    pub fn deinit(m: *Memory, gpa: Allocator) void {
        m.items.deinit(gpa);
        m.* = .{};
    }

    /// Whether `list` shows the same there as when it was noted, and nothing in it is new.
    pub fn holds(m: *const Memory, list: *const List, area: Rect) bool {
        if (!std.meta.eql(m.area, area)) return false;
        var n: usize = 0;
        for (list.items.items) |*e| {
            if (e.look.rect.intersect(area).empty()) continue;
            if (n == m.items.items.len) return false;
            const old = &m.items.items[n];
            if (old.key != e.key or !std.meta.eql(old.look, e.look)) return false;
            for ((e.fresh orelse return false).rects()) |r| if (!onScreen(e, r).intersect(area).empty()) return false;
            n += 1;
        }
        return n == m.items.items.len;
    }

    pub fn note(m: *Memory, gpa: Allocator, list: *const List, area: Rect) Allocator.Error!void {
        // Nothing is the same as what was noted halfway.
        m.area = .{};
        m.items.clearRetainingCapacity();
        for (list.items.items) |*e| if (!e.look.rect.intersect(area).empty()) try m.items.append(gpa, .{ .key = e.key, .look = e.look });
        m.area = area;
    }
};

/// One screen's pixels and what it showed last.
pub const Painter = struct {
    gpa: Allocator,
    width: u32,
    height: u32,
    background: u32,
    /// BGRA, all solid. Empty while the card draws.
    pixels: []u32,
    list: List,
    old: std.ArrayList(Old) = .empty,
    /// Where each key was in `old`.
    index: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    /// The next frame draws everything: the last one failed halfway, or a test asks for it.
    stale: bool = false,
    /// What the last frame drew again.
    damage: Region = .{},

    /// The plan: where only the background is seen, and the rest, from the top to the bottom.
    left: Region = .{},
    pieces: std.ArrayList(Piece) = .empty,
    part: Region = .{},

    /// More damage than this is drawn as one rectangle around it.
    const max_damage = 64;

    /// `cut`: the clip of its element may touch it.
    pub const Piece = struct { element: u32, rect: Rect, solid: bool, cut: bool };

    /// Without `pixels` the card draws, and `paint` must not be called.
    pub fn init(gpa: Allocator, width: u32, height: u32, scale: u32, background: u32, with_pixels: bool) Allocator.Error!Painter {
        const pixels = try gpa.alloc(u32, if (with_pixels) @as(usize, width) * height else 0);
        errdefer gpa.free(pixels);
        @memset(pixels, background);
        return .{ .gpa = gpa, .width = width, .height = height, .background = background, .pixels = pixels, .list = .{ .gpa = gpa, .scale = scale } };
    }

    pub fn deinit(t: *Painter) void {
        t.gpa.free(t.pixels);
        t.list.items.deinit(t.gpa);
        t.old.deinit(t.gpa);
        t.index.deinit(t.gpa);
        t.damage.deinit(t.gpa);
        t.left.deinit(t.gpa);
        t.part.deinit(t.gpa);
        t.pieces.deinit(t.gpa);
        t.* = undefined;
    }

    pub fn bounds(t: *const Painter) Rect {
        return .of(0, 0, @intCast(t.width), @intCast(t.height));
    }

    /// Starts a new frame: fill the list that comes back, then `paint`, or `look` and `plan`.
    pub fn begin(t: *Painter) *List {
        t.list.items.clearRetainingCapacity();
        return &t.list;
    }

    /// Draws what changed since the last frame.
    pub fn paint(t: *Painter) Allocator.Error!void {
        try t.look();
        t.stale = true;
        try t.plan(&t.damage);
        for (t.left.rects()) |r| t.fill(r);
        while (t.pieces.pop()) |piece| {
            const e = &t.list.items.items[piece.element];
            if (e.exact and (piece.solid or e.bare(piece.cut))) t.copy(e, piece.rect) else t.stretch(e, piece.rect, piece.solid);
        }
        t.stale = false;
    }

    /// Finds what changed since the last frame: `damage`.
    pub fn look(t: *Painter) Allocator.Error!void {
        t.damage.clear();
        if (t.stale) try t.damage.add(t.gpa, t.bounds()) else try t.compare();
        t.stale = true;
        try t.remember();
        t.stale = false;
    }

    fn spoil(t: *Painter, r: Rect) Allocator.Error!void {
        try t.damage.add(t.gpa, r.intersect(t.bounds()));
        t.damage.roughen(max_damage);
    }

    fn compare(t: *Painter) Allocator.Error!void {
        t.index.clearRetainingCapacity();
        for (t.old.items, 0..) |old, i| try t.index.put(t.gpa, old.key, @intCast(i));
        // What is in both lists, in the new order, must have the old order too. Where it hasn't,
        // the one that sits elsewhere is drawn again.
        var highest: ?u32 = null;
        for (t.list.items.items) |*e| {
            const was = (t.index.fetchRemove(e.key) orelse {
                try t.spoil(e.look.rect);
                continue;
            }).value;
            const old = &t.old.items[was];
            if (highest != null and was < highest.?) {
                // It was below something it is above now.
                try t.spoil(e.look.rect);
                try t.spoil(old.look.rect);
                continue;
            }
            highest = was;
            if (!std.meta.eql(old.look, e.look)) {
                try t.spoil(old.look.rect);
                try t.spoil(e.look.rect);
                continue;
            }
            if (e.fresh) |fresh| {
                for (fresh.rects()) |r| try t.spoil(onScreen(e, r));
            } else try t.spoil(e.look.rect);
        }
        // Who is left isn't shown any more.
        var gone = t.index.valueIterator();
        while (gone.next()) |i| try t.spoil(t.old.items[i.*].look.rect);
    }

    fn remember(t: *Painter) Allocator.Error!void {
        t.old.clearRetainingCapacity();
        for (t.list.items.items) |e| try t.old.append(t.gpa, .{ .key = e.key, .look = e.look });
    }

    /// Shares `area` out: who draws which part of it (`left` and `pieces`).
    pub fn plan(t: *Painter, area: *const Region) Allocator.Error!void {
        const gpa = t.gpa;
        t.pieces.clearRetainingCapacity();
        try t.left.copyFrom(gpa, area);
        var i = t.list.items.items.len;
        while (i > 0 and !t.left.empty()) {
            i -= 1;
            const e = &t.list.items.items[i];
            t.part.clear();
            for (t.left.rects()) |r| {
                const hit = r.intersect(e.look.rect);
                // `left` has no overlaps, so neither do its cuts.
                if (!hit.empty()) try t.part.list.append(gpa, hit);
            }
            if (t.part.empty()) continue;
            var buf: [2]Rect = undefined;
            const solids = solidParts(e, &buf);
            for (solids) |solid| {
                for (t.part.rects()) |r| {
                    const hit = r.intersect(solid);
                    if (!hit.empty()) try t.pieces.append(gpa, .{ .element = @intCast(i), .rect = hit, .solid = true, .cut = false });
                }
                try t.part.subtract(gpa, solid);
                try t.left.subtract(gpa, solid);
            }
            const cut = e.look.clip != null;
            for (t.part.rects()) |r| try t.pieces.append(gpa, .{ .element = @intCast(i), .rect = r, .solid = false, .cut = cut });
        }
    }

    fn row(t: *Painter, r: Rect, y: i32) []u32 {
        const start = @as(usize, @intCast(y)) * t.width;
        return t.pixels[start + @as(usize, @intCast(r.x0)) .. start + @as(usize, @intCast(r.x1))];
    }

    fn fill(t: *Painter, r: Rect) void {
        var y = r.y0;
        while (y < r.y1) : (y += 1) @memset(t.row(r, y), t.background);
    }

    fn copy(t: *Painter, e: *const Element, r: Rect) void {
        const pic = e.from.picture;
        var y = r.y0;
        while (y < r.y1) : (y += 1) {
            const into = t.row(r, y);
            const from = pic.pixels[@as(usize, @intCast(y - e.at[1])) * pic.width + @as(usize, @intCast(r.x0 - e.at[0])) ..][0..into.len];
            if (pic.solid) {
                @memcpy(into, from);
            } else for (into, from) |*d, s| {
                d.* = over(s, d.*);
            }
        }
    }

    /// Draws a picture that is stretched, cut or turned. Each pixel is looked up from its own
    /// place, so it doesn't matter where a part begins.
    fn stretch(t: *Painter, e: *const Element, r: Rect, solid: bool) void {
        const map: Map = .init(e);
        // Only the card makes shots.
        const pic = e.from.picture;
        const clip = e.look.clip;
        // Much smaller, one look per pixel would leave out lines and most of every letter.
        const fine: u32 = if (e.look.pose == null) 1 else @intFromFloat(std.math.clamp(@round(@max(@abs(map.xx) + @abs(map.xy), @abs(map.yx) + @abs(map.yy))), 1, 8));
        var y = r.y0;
        while (y < r.y1) : (y += 1) {
            for (t.row(r, y), 0..) |*d, i| {
                const px = @as(f64, @floatFromInt(r.x0 + @as(i32, @intCast(i)))) + 0.5;
                const py = @as(f64, @floatFromInt(y)) + 0.5;
                var s = if (fine > 1) map.average(pic.pixels, pic.width, px, py, fine) else sample(pic.pixels, pic.width, map.toPicture(px, py), map.low, map.high);
                if (pic.solid) s |= 0xff000000;
                var much = if (clip) |*c| c.cover(@floatCast(px), @floatCast(py)) else 1;
                much *= e.look.opacity;
                if (much < 1) s = dim(s, much);
                d.* = if (solid) s | 0xff000000 else over(s, d.*);
            }
        }
    }
};

/// The parts of the screen it surely covers. Only the picture itself says so: it has no room for see-through
/// pixels, or it does. What an app claims beside that (`set_opaque_region`) is only meant to save work, and it
/// may be wrong: browsers call a new size solid while a part of it is still empty.
fn solidParts(e: *const Element, buf: *[2]Rect) []const Rect {
    if (!e.look.solid or e.look.opacity < 1 or e.look.pose != null) return buf[0..0];
    const clip = &(e.look.clip orelse {
        buf[0] = e.look.rect;
        return buf[0..1];
    });
    if (clip.ring > 0) return buf[0..0];
    // Everything but its corners, in two overlapping parts.
    const in = clip.corner();
    const edge = 1 << 24;
    const c: Rect = .{
        .x0 = @intFromFloat(@ceil(std.math.clamp(clip.x0, -edge, edge))),
        .y0 = @intFromFloat(@ceil(std.math.clamp(clip.y0, -edge, edge))),
        .x1 = @intFromFloat(@floor(std.math.clamp(clip.x1, -edge, edge))),
        .y1 = @intFromFloat(@floor(std.math.clamp(clip.y1, -edge, edge))),
    };
    const across: Rect = .{ .x0 = c.x0, .y0 = c.y0 + in, .x1 = c.x1, .y1 = c.y1 - in };
    const down: Rect = .{ .x0 = c.x0 + in, .y0 = c.y0, .x1 = c.x1 - in, .y1 = c.y1 };
    var n: usize = 0;
    for ([_]Rect{ across, down }) |part| {
        const hit = e.look.rect.intersect(part);
        if (hit.empty()) continue;
        buf[n] = hit;
        n += 1;
    }
    return buf[0..n];
}

/// The part of the screen that a part of the picture (in its pixels) can change.
fn onScreen(e: *const Element, r: Rect) Rect {
    if (e.exact) return r.moved(e.at[0], e.at[1]).intersect(e.look.rect);
    const map: Map = .init(e);
    // One pixel more on each side: stretching mixes neighbours.
    const a = map.toScreen(@as(f64, @floatFromInt(r.x0)) - 1, @as(f64, @floatFromInt(r.y0)) - 1);
    const b = map.toScreen(@as(f64, @floatFromInt(r.x1)) + 1, @as(f64, @floatFromInt(r.y1)) + 1);
    const far = 1 << 30;
    const out: Rect = .{
        .x0 = @intFromFloat(std.math.clamp(@floor(@min(a[0], b[0])) - 1, -far, far)),
        .y0 = @intFromFloat(std.math.clamp(@floor(@min(a[1], b[1])) - 1, -far, far)),
        .x1 = @intFromFloat(std.math.clamp(@ceil(@max(a[0], b[0])) + 1, -far, far)),
        .y1 = @intFromFloat(std.math.clamp(@ceil(@max(a[1], b[1])) + 1, -far, far)),
    };
    return out.intersect(e.look.rect);
}

/// Between the screen and a picture: x' = xx·x + xy·y + x0, and the same for y.
pub const Map = struct {
    xx: f64,
    xy: f64,
    x0: f64,
    yx: f64,
    yy: f64,
    y0: f64,
    /// The first and last pixel of the picture that may be used.
    low: [2]f64,
    high: [2]f64,

    pub fn init(e: *const Element) Map {
        const look = &e.look;
        const rect: [4]f64 = if (look.pose) |at| .{ at[0], at[1], at[2], at[3] } else .{
            @floatFromInt(look.rect.x0), @floatFromInt(look.rect.y0), @floatFromInt(look.rect.width()), @floatFromInt(look.rect.height()),
        };
        const scale: f64 = @floatFromInt(look.scale);
        const size = [2]f64{ @floatFromInt(look.picture[0]), @floatFromInt(look.picture[1]) };
        const full = if (look.transform & 1 == 1) [2]f64{ size[1] / scale, size[0] / scale } else [2]f64{ size[0] / scale, size[1] / scale };
        const src = look.source orelse [4]f64{ 0, 0, full[0], full[1] };
        // Screen to surface units: u = ux·x + u0, v = vy·y + v0.
        const ux = src[2] / rect[2];
        const vy = src[3] / rect[3];
        const u_0 = src[0] - rect[0] * ux;
        const v_0 = src[1] - rect[1] * vy;
        // Surface units to the picture, for each way it can be turned. A picture turned 90 degrees
        // counter-clockwise has the surface's right side at its top.
        const w = full[0];
        const h = full[1];
        const T = struct { swap: bool, fx: f64, x: f64, fy: f64, y: f64 };
        const t: T = switch (look.transform) {
            0 => .{ .swap = false, .fx = 1, .x = 0, .fy = 1, .y = 0 },
            1 => .{ .swap = true, .fx = 1, .x = 0, .fy = -1, .y = w },
            2 => .{ .swap = false, .fx = -1, .x = w, .fy = -1, .y = h },
            3 => .{ .swap = true, .fx = -1, .x = h, .fy = 1, .y = 0 },
            4 => .{ .swap = false, .fx = -1, .x = w, .fy = 1, .y = 0 },
            5 => .{ .swap = true, .fx = 1, .x = 0, .fy = 1, .y = 0 },
            6 => .{ .swap = false, .fx = 1, .x = 0, .fy = -1, .y = h },
            else => .{ .swap = true, .fx = -1, .x = h, .fy = -1, .y = w },
        };
        var map: Map = if (t.swap) .{
            .xx = 0,
            .xy = t.fx * vy * scale,
            .x0 = (t.x + t.fx * v_0) * scale,
            .yx = t.fy * ux * scale,
            .yy = 0,
            .y0 = (t.y + t.fy * u_0) * scale,
            .low = undefined,
            .high = undefined,
        } else .{
            .xx = t.fx * ux * scale,
            .xy = 0,
            .x0 = (t.x + t.fx * u_0) * scale,
            .yx = 0,
            .yy = t.fy * vy * scale,
            .y0 = (t.y + t.fy * v_0) * scale,
            .low = undefined,
            .high = undefined,
        };
        // Nothing outside the chosen part may bleed in.
        const a = map.toPicture(rect[0], rect[1]);
        const b = map.toPicture(rect[0] + rect[2], rect[1] + rect[3]);
        for (0..2) |i| {
            const last = size[i] - 1;
            // A rounding error of a millionth mustn't add a pixel.
            map.low[i] = std.math.clamp(@floor(@min(a[i], b[i]) + 1e-6), 0, last);
            map.high[i] = std.math.clamp(@ceil(@max(a[i], b[i]) - 1e-6) - 1, map.low[i], last);
        }
        return map;
    }

    pub fn toPicture(m: *const Map, x: f64, y: f64) [2]f64 {
        return .{ m.xx * x + m.xy * y + m.x0, m.yx * x + m.yy * y + m.y0 };
    }

    /// The mean colour of the pixel of the screen whose middle is at (x, y), out of `n` × `n` looks.
    fn average(m: *const Map, pixels: []const u32, width: usize, x: f64, y: f64, n: u32) u32 {
        const many: f64 = @floatFromInt(n);
        var sum: [4]u32 = @splat(0);
        for (0..n) |j| for (0..n) |i| {
            const c = sample(pixels, width, m.toPicture(x - 0.5 + (@as(f64, @floatFromInt(i)) + 0.5) / many, y - 0.5 + (@as(f64, @floatFromInt(j)) + 0.5) / many), m.low, m.high);
            for (&sum, [_]u5{ 0, 8, 16, 24 }) |*to, shift| to.* += c >> shift & 0xff;
        };
        var out: u32 = 0;
        for (sum, [_]u5{ 0, 8, 16, 24 }) |v, shift| out |= (v + n * n / 2) / (n * n) << shift;
        return out;
    }

    fn toScreen(m: *const Map, x: f64, y: f64) [2]f64 {
        return if (m.xx != 0)
            .{ (x - m.x0) / m.xx, (y - m.y0) / m.yy }
        else
            .{ (y - m.y0) / m.yx, (x - m.x0) / m.xy };
    }
};

/// The colour at a place between pixels: the four around it, mixed.
fn sample(pixels: []const u32, width: usize, at: [2]f64, low: [2]f64, high: [2]f64) u32 {
    const x = std.math.clamp(at[0] - 0.5, low[0], high[0]);
    const y = std.math.clamp(at[1] - 0.5, low[1], high[1]);
    const left = @floor(x);
    const top = @floor(y);
    const fx: u32 = @intFromFloat((x - left) * 256);
    const fy: u32 = @intFromFloat((y - top) * 256);
    const x0: usize = @intFromFloat(left);
    const y0: usize = @intFromFloat(top);
    const x1: usize = @intFromFloat(@min(left + 1, high[0]));
    const y1: usize = @intFromFloat(@min(top + 1, high[1]));
    const a = mix(pixels[y0 * width + x0], pixels[y0 * width + x1], fx);
    const b = mix(pixels[y1 * width + x0], pixels[y1 * width + x1], fx);
    return mix(a, b, fy);
}

/// A picture's colour with only so much of it left, 0 to 1.
fn dim(s: u32, much: f32) u32 {
    const f: u32 = @intFromFloat(@round(much * 256));
    return mix(0, s, f);
}

/// `a` to `b` as `f` goes from 0 to 256, two channels at a time.
fn mix(a: u32, b: u32, f: u32) u32 {
    const mask = 0x00ff00ff;
    const g = 256 - f;
    const rb = ((a & mask) * g + (b & mask) * f + 0x00800080) >> 8 & mask;
    const ag = ((a >> 8 & mask) * g + (b >> 8 & mask) * f + 0x00800080) & ~@as(u32, mask);
    return rb | ag;
}

/// `s` over a solid `d`. The colours of `s` are multiplied by its alpha already; an app that gets
/// that wrong gets clipped colours, not colours that run into each other.
pub fn over(s: u32, d: u32) u32 {
    const alpha = s >> 24;
    if (alpha == 255) return s;
    if (s == 0) return d;
    const keep = 255 - alpha;
    const mask = 0x00ff00ff;
    var rb = (d & mask) * keep + 0x00800080;
    rb = (rb + (rb >> 8 & mask)) >> 8 & mask;
    var g = (d >> 8 & 0xff) * keep + 0x80;
    g = (g + (g >> 8)) >> 8;
    rb += s & mask;
    g += s >> 8 & 0xff;
    // A channel past 255 has its ninth bit set: make it 255.
    const high = rb & 0x01000100;
    rb = (rb | (high - (high >> 8))) & mask;
    return 0xff000000 | rb | @as(u32, @min(g, 255)) << 8;
}

test "mixing colours is exact at the ends and never leaves the range" {
    try std.testing.expectEqual(@as(u32, 0xff112233), over(0xff112233, 0xffabcdef));
    try std.testing.expectEqual(@as(u32, 0xffabcdef), over(0, 0xffabcdef));
    try std.testing.expectEqual(@as(u32, 0xff80bfff), over(0x80808080, 0xff007fff));
    // Colours larger than their alpha.
    try std.testing.expectEqual(@as(u32, 0xffffffff), over(0x01ffffff, 0xffffffff));
    try std.testing.expectEqual(@as(u32, 0xff00ff00), over(0x0100ff00, 0xff00ff00) & 0xff00ff00);
    var random = std.Random.DefaultPrng.init(3);
    for (0..2000) |_| {
        const a = random.random().int(u32);
        const b = random.random().int(u32);
        try std.testing.expectEqual(a, mix(a, b, 0));
        try std.testing.expectEqual(b, mix(a, b, 256));
        try std.testing.expectEqual(a, mix(a, a, 77));
        // Channel by channel, the slow way.
        const d = b | 0xff000000;
        const alpha = a >> 24;
        var want: u32 = 0xff000000;
        for ([_]u5{ 0, 8, 16 }) |shift| {
            const under: u32 = @intFromFloat(@round(@as(f64, @floatFromInt((d >> shift & 0xff) * (255 - alpha))) / 255));
            want |= @as(u32, @min((a >> shift & 0xff) + under, 255)) << shift;
        }
        try std.testing.expectEqual(want, over(a, d));
    }
}
