//! Pictures made of dots: how much of something is taken, a gauge, every thread of the processor, the
//! chip. Each is painted into see-through pixels of its own, and only when what it shows has changed;
//! `Easel` keeps them, and the small glows beside them, for as long as they are in sight.

const std = @import("std");
const zui = @import("zui");
const glow = @import("shared").light;

const draw = zui.draw;
const Rect = draw.Rect;
const Color = draw.Color;
const Premul = draw.Premul;

/// What a picture is painted on. Places and sizes are in device pixels, from its top left.
pub const Sheet = struct {
    pixels: []u32,
    width: usize,
    height: usize,

    /// A round dot with soft edges round (`x`, `y`).
    pub fn dot(s: *const Sheet, x: f32, y: f32, r: f32, c: Color) void {
        const p = c.premultiplied();
        const x0, const x1 = span(x, r, s.width);
        const y0, const y1 = span(y, r, s.height);
        for (y0..y1) |py| {
            const dy = @as(f32, @floatFromInt(py)) + 0.5 - y;
            for (s.pixels[py * s.width ..][x0..x1], x0..) |*to, px| {
                const dx = @as(f32, @floatFromInt(px)) + 0.5 - x;
                over(to, p, r + 0.5 - @sqrt(dx * dx + dy * dy));
            }
        }
    }

    /// A box with round corners.
    pub fn box(s: *const Sheet, r: Rect, radius: f32, c: Color) void {
        // In a window far too small nothing is left of it.
        if (!(r.w > 0 and r.h > 0)) return;
        const p = c.premultiplied();
        const half: [2]f32 = .{ r.w / 2, r.h / 2 };
        const mid: [2]f32 = .{ r.x + half[0], r.y + half[1] };
        const x0, const x1 = span(mid[0], half[0], s.width);
        const y0, const y1 = span(mid[1], half[1], s.height);
        for (y0..y1) |py| {
            const dy = @abs(@as(f32, @floatFromInt(py)) + 0.5 - mid[1]) - half[1] + radius;
            for (s.pixels[py * s.width ..][x0..x1], x0..) |*to, px| {
                const dx = @abs(@as(f32, @floatFromInt(px)) + 0.5 - mid[0]) - half[0] + radius;
                const out = @sqrt(sq(@max(dx, 0)) + sq(@max(dy, 0))) + @min(@max(dx, dy), 0) - radius;
                over(to, p, 0.5 - out);
            }
        }
    }

    /// The pixels that something `r` to each side of `at` may touch.
    fn span(at: f32, r: f32, most: usize) [2]usize {
        const m: f32 = @floatFromInt(most);
        const from: usize = @intFromFloat(std.math.clamp(@floor(at - r - 1), 0, m));
        const to: usize = @intFromFloat(std.math.clamp(@ceil(at + r + 1), 0, m));
        return .{ from, to };
    }
    fn over(to: *u32, p: Premul, cover: f32) void {
        if (cover <= 0) return;
        const top = if (cover >= 1) p else p.scale(@intFromFloat(cover * 255 + 0.5));
        to.* = top.plus(Premul.fromPixel(to.*).scale(255 - top.a)).pixel();
    }
    fn sq(v: f32) f32 {
        return v * v;
    }
};

/// So much of the whole, in its own colour.
pub const Part = struct { much: f32, color: Color };

/// Dots side by side for an amount of something: its parts one after the other, filled from the
/// bottom up and from the left to the right, and small ones for what is left.
pub const Field = struct {
    parts: []const Part,
    all: f32,
    rows: u32,
    /// From dot to dot, logical pixels.
    pitch: f32,
    empty: Color,

    /// So many parts at most.
    pub const most = 48;

    const Grid = struct { pitch: f32, columns: usize, dots: usize };
    fn grid(f: *const Field, width: f32, scale: f32) Grid {
        // A whole number of pixels: every dot looks the same.
        const pitch = @max(2, @round(f.pitch * scale));
        const columns: usize = @intFromFloat(@max(1, @floor(width * scale / pitch)));
        return .{ .pitch = pitch, .columns = columns, .dots = columns * f.rows };
    }
    pub fn height(f: *const Field, scale: f32) f32 {
        return f.grid(1, scale).pitch * @as(f32, @floatFromInt(f.rows)) / scale;
    }

    /// Where each part ends, in dots.
    fn ends(f: *const Field, dots: usize, out: *[most]usize) []usize {
        var sum: f32 = 0;
        const n = @min(f.parts.len, most);
        for (f.parts[0..n], out[0..n]) |p, *to| {
            sum += if (p.much > 0) p.much else 0;
            const part = if (f.all > 0) @min(1, sum / f.all) else 0;
            to.* = @intFromFloat(@round(part * @as(f32, @floatFromInt(dots))));
        }
        return out[0..n];
    }

    /// The part under a place in it, logical pixels from its top left; null for what is left, or none.
    pub fn at(f: *const Field, x: f32, y: f32, width: f32, scale: f32) ?usize {
        const g = f.grid(width, scale);
        const column = @floor(x * scale / g.pitch);
        const row = @floor(y * scale / g.pitch);
        const rows: f32 = @floatFromInt(f.rows);
        if (!(column >= 0 and row >= 0 and row < rows and column < @as(f32, @floatFromInt(g.columns)))) return null;
        const i: usize = @intFromFloat(column * rows + rows - 1 - row);
        var buf: [most]usize = undefined;
        for (f.ends(g.dots, &buf), 0..) |end, k| if (i < end) return k;
        return null;
    }

    fn mark(f: *const Field, h: *std.hash.Wyhash, width: f32, scale: f32) void {
        const g = f.grid(width, scale);
        var buf: [most]usize = undefined;
        for (f.ends(g.dots, &buf), f.parts[0..@min(f.parts.len, most)]) |end, p| {
            h.update(std.mem.asBytes(&end));
            h.update(std.mem.asBytes(&p.color.pixel()));
        }
        h.update(std.mem.asBytes(&[_]u32{ f.rows, @bitCast(g.pitch), f.empty.pixel() }));
    }
    fn paint(f: *const Field, s: *const Sheet, width: f32, scale: f32) void {
        const g = f.grid(width, scale);
        var buf: [most]usize = undefined;
        const all = f.ends(g.dots, &buf);
        var k: usize = 0;
        for (0..g.dots) |i| {
            while (k < all.len and i >= all[k]) k += 1;
            const on = k < all.len;
            const x = (@as(f32, @floatFromInt(i / f.rows)) + 0.5) * g.pitch;
            const y = (@as(f32, @floatFromInt(f.rows - 1 - i % f.rows)) + 0.5) * g.pitch;
            s.dot(x, y, g.pitch * @as(f32, if (on) 0.34 else 0.2), if (on) f.parts[k].color else f.empty);
        }
    }
};

/// How full something is, as a dotted arc open at the bottom, 90 high.
pub const Arc = struct {
    part: f32,
    full: Color,
    empty: Color,

    pub const height = 90;
    const steps = 33;

    fn lit(a: *const Arc) usize {
        if (!(a.part > 0)) return 0;
        // Whatever there is shows.
        return @max(1, @as(usize, @intFromFloat(@round(@min(1, a.part) * steps))));
    }
    fn mark(a: *const Arc, h: *std.hash.Wyhash, _: f32, _: f32) void {
        h.update(std.mem.asBytes(&[_]u32{ @intCast(a.lit()), a.full.pixel(), a.empty.pixel() }));
    }
    fn paint(a: *const Arc, s: *const Sheet, width: f32, scale: f32) void {
        const n = a.lit();
        for (0..steps) |i| {
            const turn = std.math.pi * (0.8 + 1.4 * @as(f32, @floatFromInt(i)) / (steps - 1));
            for (0..3) |ring| {
                const r = 43 - 4.3 * @as(f32, @floatFromInt(ring));
                s.dot((width / 2 + @cos(turn) * r) * scale, (48 + @sin(turn) * r) * scale, 1.35 * scale, if (i < n) a.full else a.empty);
            }
        }
    }
};

/// Percent of each processor thread now, a column of dots for each, 34 high. Threads share a column
/// when there are too many.
pub const Bars = struct {
    /// `unknown` in the model's way.
    percent: []const u8,
    full: Color,
    hot: Color,
    empty: Color,

    pub const height = 34;
    const rows = 6;
    const most = 32;

    fn columns(b: *const Bars) usize {
        return @min(most, b.percent.len);
    }
    /// The mean of those in column `i`, in dots.
    fn level(b: *const Bars, i: usize) struct { dots: u8, hot: bool } {
        const n = b.columns();
        const from = i * b.percent.len / n;
        const to = (i + 1) * b.percent.len / n;
        var all: u32 = 0;
        for (b.percent[from..to]) |v| all += if (v <= 100) v else 0;
        const mean = all / @as(u32, @intCast(to - from));
        return .{ .dots = @intCast((mean * rows + 99) / 100), .hot = mean > 85 };
    }
    fn mark(b: *const Bars, h: *std.hash.Wyhash, _: f32, _: f32) void {
        for (0..b.columns()) |i| {
            const l = b.level(i);
            h.update(&.{ l.dots, @intFromBool(l.hot) });
        }
        h.update(std.mem.asBytes(&[_]u32{ b.full.pixel(), b.hot.pixel(), b.empty.pixel() }));
    }
    fn paint(b: *const Bars, s: *const Sheet, width: f32, scale: f32) void {
        const n = b.columns();
        if (n == 0) return;
        const pitch = @floor(width * scale / @as(f32, @floatFromInt(n)));
        const left = width * scale - pitch * @as(f32, @floatFromInt(n));
        const step = @round(5.4 * scale);
        const apart = @round(4.6 * scale);
        const two = pitch >= 2.6 * apart;
        for (0..n) |i| {
            const l = b.level(i);
            for (0..rows) |k| for (0..@as(usize, if (two) 2 else 1)) |side| {
                const x = left + pitch * (@as(f32, @floatFromInt(i)) + 0.5) + if (two) apart * (@as(f32, @floatFromInt(side)) - 0.5) else 0;
                const y = @as(f32, @floatFromInt(s.height)) - 2 * scale - step * @as(f32, @floatFromInt(k));
                s.dot(x, y, 1.5 * scale, if (k >= l.dots) b.empty else if (l.hot) b.hot else b.full);
            };
        }
    }
};

/// Some threads, a row for each, and their last seconds side by side: the bigger a dot, the busier.
pub const Matrix = struct {
    /// `rows` times `seconds`, the oldest second of a row first.
    percent: []const u8,
    rows: u32,
    seconds: u32,
    row_height: f32,
    color: Color,

    fn mark(m: *const Matrix, h: *std.hash.Wyhash, _: f32, _: f32) void {
        h.update(m.percent);
        h.update(std.mem.asBytes(&[_]u32{ m.rows, m.seconds, @bitCast(m.row_height), m.color.pixel() }));
    }
    fn paint(m: *const Matrix, s: *const Sheet, width: f32, scale: f32) void {
        const step = width * scale / @as(f32, @floatFromInt(m.seconds));
        const high = m.row_height * scale;
        const most = @min(step, high) / 2;
        for (0..m.rows) |i| for (m.percent[i * m.seconds ..][0..m.seconds], 0..) |v, k| {
            if (v > 100) continue;
            const part = @as(f32, @floatFromInt(v)) / 100;
            const r = 0.7 * scale + (most * 0.92 - 0.7 * scale) * @sqrt(part);
            s.dot((@as(f32, @floatFromInt(k)) + 0.5) * step, (@as(f32, @floatFromInt(i)) + 0.5) * high, @max(0.6, r), m.color.fade(0.22 + 0.78 * part));
        };
    }
};

/// The processor as a chip: a square for each core, and in it its threads, filled with grain as high as
/// they are busy.
pub const Chip = struct {
    percent: []const u8,
    /// For each thread the first of its core, as `facts.Machine.siblings`.
    siblings: []const u16,
    light: bool,
    line: Color,
    under: Color,
    /// A desktop's own colours for the grain: low in it, and at its top.
    own: ?[2]Color = null,

    pub const height = 212;
    /// Cores drawn at most.
    const most = 128;
    const most_threads = 8;

    const Core = struct { first: u16, threads: [most_threads]u16 = undefined, count: usize = 0 };
    fn cores(c: *const Chip, buf: *[most]Core) []Core {
        var list: std.ArrayList(Core) = .initBuffer(buf);
        for (c.percent, 0..) |_, i| {
            const first: u16 = if (i < c.siblings.len) c.siblings[i] else @intCast(i);
            const core = for (list.items) |*x| {
                if (x.first == first) break x;
            } else blk: {
                list.appendBounded(.{ .first = first }) catch break;
                break :blk &list.items[list.items.len - 1];
            };
            if (core.count == most_threads) continue;
            core.threads[core.count] = @intCast(i);
            core.count += 1;
        }
        return list.items;
    }

    /// As near to the shape of the chip as they go without a gap, if they do.
    fn across(n: usize) usize {
        const wish = @sqrt(@as(f32, @floatFromInt(n)) / 1.5);
        var best: usize = @max(1, @as(usize, @intFromFloat(@round(wish))));
        var far: f32 = 1.6;
        for (1..n + 1) |k| if (n % k == 0) {
            const off = @abs(@as(f32, @floatFromInt(k)) - wish);
            if (off < far) {
                far = off;
                best = k;
            }
        };
        return best;
    }

    fn mark(c: *const Chip, h: *std.hash.Wyhash, _: f32, _: f32) void {
        h.update(c.percent);
        h.update(std.mem.sliceAsBytes(c.siblings));
        h.update(std.mem.asBytes(&[_]u32{ @intFromBool(c.light), c.line.pixel(), c.under.pixel() }));
        if (c.own) |o| h.update(std.mem.asBytes(&[_]u32{ o[0].pixel(), o[1].pixel() }));
    }
    fn paint(c: *const Chip, s: *const Sheet, width: f32, scale: f32) void {
        const size = @min(width - 20, height - 16);
        const x = (width - size) / 2;
        const y: f32 = (height - size) / 2;
        const thick = 1.5;
        // Its feet, and its edge.
        for (0..10) |i| {
            const at = 16 + @as(f32, @floatFromInt(i)) * (size - 32) / 9;
            for ([_]Rect{ .{ .x = x + at, .y = y - 7, .w = thick, .h = 7 }, .{ .x = x + at, .y = y + size, .w = thick, .h = 7 }, .{ .x = x - 7, .y = y + at, .w = 7, .h = thick }, .{ .x = x + size, .y = y + at, .w = 7, .h = thick } }) |r| s.box(times(r, scale), 0, c.line);
        }
        s.box(times(.{ .x = x, .y = y, .w = size, .h = size }, scale), 12 * scale, c.line);
        s.box(times(.{ .x = x + thick, .y = y + thick, .w = size - 2 * thick, .h = size - 2 * thick }, scale), (12 - thick) * scale, c.under);

        var buf: [most]Core = undefined;
        const all = c.cores(&buf);
        if (all.len == 0) return;
        const wide = across(all.len);
        const high = (all.len + wide - 1) / wide;
        const gap: f32 = if (all.len <= 8) 8 else if (all.len <= 24) 5 else 3;
        const w = (size - 28 - gap * @as(f32, @floatFromInt(wide - 1))) / @as(f32, @floatFromInt(wide));
        const h = (size - 28 - gap * @as(f32, @floatFromInt(high - 1))) / @as(f32, @floatFromInt(high));
        for (all, 0..) |*core, i| {
            const r: Rect = .{ .x = x + 14 + @as(f32, @floatFromInt(i % wide)) * (w + gap), .y = y + 14 + @as(f32, @floatFromInt(i / wide)) * (h + gap), .w = w, .h = h };
            s.box(times(r, scale), @min(6, @min(w, h) / 3) * scale, c.line.fade(0.42));
            const n: f32 = @floatFromInt(core.count);
            const inside = (w - 6 - 3 * (n - 1)) / n;
            if (inside <= 0) continue;
            for (core.threads[0..core.count], 0..) |t, k| {
                const v = c.percent[t];
                c.fill(s, times(.{ .x = r.x + 3 + @as(f32, @floatFromInt(k)) * (inside + 3), .y = r.y + 3, .w = inside, .h = h - 6 }, scale), if (v <= 100) @as(f32, @floatFromInt(v)) / 100 else 0);
            }
        }
    }

    /// Grain up to `part` of its height, thicker towards the top of it, and a little over that.
    fn fill(c: *const Chip, s: *const Sheet, r: Rect, part: f32) void {
        const x0: usize = @intFromFloat(@max(0, @round(r.x)));
        const x1: usize = @min(s.width, @as(usize, @intFromFloat(@max(0, @round(r.right())))));
        const y0: usize = @intFromFloat(@max(0, @round(r.y)));
        const y1: usize = @min(s.height, @as(usize, @intFromFloat(@max(0, @round(r.bottom())))));
        const deep = (if (c.own) |o| o[0] else Color.hex(if (c.light) 0x4258e8 else 0x5a6eff)).premultiplied();
        const lit = (if (c.own) |o| o[1] else Color.hex(if (c.light) 0x2c41cf else 0xaab6ff)).premultiplied();
        for (y0..y1) |y| {
            const up = 1 - (@as(f32, @floatFromInt(y)) + 0.5 - r.y) / r.h;
            const over = up - part;
            const much = if (over > 0) @exp(-over * 16) * 0.4 * @min(1, part * 12) else 0.55 + 0.4 * @exp(over * 6);
            if (much < 0.01) continue;
            const ink = if (over > -0.12) lit else deep;
            var x = x0;
            while (x < x1) : (x += glow.n) {
                const grain: [glow.n]f32 = glow.noise(@intCast(x), @intCast(y));
                for (grain[0..@min(glow.n, x1 - x)], s.pixels[y * s.width + x ..][0..@min(glow.n, x1 - x)]) |g, *to| if (g < much) {
                    to.* = ink.pixel();
                };
            }
        }
    }
    fn times(r: Rect, k: f32) Rect {
        return .{ .x = r.x * k, .y = r.y * k, .w = r.w * k, .h = r.h * k };
    }
};

/// Keeps what is painted while it shows. A picture is known by its name and number.
pub const Easel = struct {
    gpa: std.mem.Allocator,
    all: std.AutoHashMapUnmanaged(u64, Painted) = .empty,
    turn: u64 = 0,
    /// Pictures painted so far.
    paints: u64 = 0,

    const Painted = struct {
        /// What it shows.
        shows: u64 = 0,
        /// The last window it was in.
        used: u64,
        pixels: []u32 = &.{},
        /// For a glow, which has pixels of its own.
        painter: ?glow.Painter = null,
    };

    pub fn deinit(e: *Easel) void {
        var it = e.all.valueIterator();
        while (it.next()) |p| e.drop(p);
        e.all.deinit(e.gpa);
    }
    fn drop(e: *Easel, p: *Painted) void {
        e.gpa.free(p.pixels);
        if (p.painter) |*g| g.deinit();
    }

    /// A new window is drawn. What wasn't in the last one is forgotten: that one still lends its pixels.
    pub fn next(e: *Easel) void {
        e.turn += 1;
        while (true) {
            var it = e.all.iterator();
            const old = while (it.next()) |x| {
                if (x.value_ptr.used + 1 < e.turn) break x;
            } else break;
            e.drop(old.value_ptr);
            e.all.removeByPtr(old.key_ptr);
        }
    }

    fn get(e: *Easel, name: []const u8, n: u64) error{OutOfMemory}!*Painted {
        const got = try e.all.getOrPut(e.gpa, std.hash.Wyhash.hash(n, name));
        if (!got.found_existing) got.value_ptr.* = .{ .used = 0 };
        got.value_ptr.used = e.turn;
        return got.value_ptr;
    }

    /// Puts one of the pictures above into `r`. Without memory it is left out.
    pub fn put(e: *Easel, ui: *zui.Ui, name: []const u8, n: u64, r: Rect, picture: anytype) void {
        const scale = ui.info.scale.factor();
        const d = r.snap(ui.info.scale);
        if (d.isEmpty()) return;
        const w: u32 = @intCast(d.width());
        const h: u32 = @intCast(d.height());
        const p = e.get(name, n) catch |err| return ui.fail(err);
        var hash: std.hash.Wyhash = .init(3);
        hash.update(std.mem.asBytes(&[_]u32{ w, h, ui.info.scale.per120 }));
        picture.mark(&hash, r.w, scale);
        const shows = hash.final() | 1;
        if (p.shows != shows) {
            p.shows = 0;
            if (p.pixels.len != w * h) {
                e.gpa.free(p.pixels);
                p.pixels = &.{};
                p.pixels = e.gpa.alloc(u32, w * h) catch |err| return ui.fail(err);
            }
            @memset(p.pixels, 0);
            picture.paint(&Sheet{ .pixels = p.pixels, .width = w, .height = h }, r.w, scale);
            p.shows = shows;
            e.paints += 1;
        }
        ui.list.image(.{ .rect = r, .image = .{ .pixels = p.pixels, .width = w, .height = h, .id = shows } }) catch |err| ui.fail(err);
    }

    /// Puts a small glow into `r`: `pic` without its size. `radius` rounds its corners.
    pub fn glows(e: *Easel, ui: *zui.Ui, name: []const u8, n: u64, r: Rect, radius: f32, pic: glow.Picture) void {
        const d = r.snap(ui.info.scale);
        if (d.isEmpty()) return;
        const p = e.get(name, n) catch |err| return ui.fail(err);
        var full = pic;
        full.width = @intCast(d.width());
        full.height = @intCast(d.height());
        full.scale = ui.info.scale.factor();
        var hash: std.hash.Wyhash = .init(4);
        hash.update(std.mem.sliceAsBytes(full.all[0..full.steps]));
        hash.update(std.mem.sliceAsBytes(full.one[0..full.steps]));
        hash.update(std.mem.asBytes(&[_]u32{ full.width, full.height, full.steps, full.blank, ui.info.scale.per120, @intFromBool(full.light), @intFromBool(full.hangs), full.tint.key(), @bitCast(full.side), @bitCast(full.base), @bitCast(full.top), @bitCast(full.fine), if (full.paper) |c| c.pixel() else 0 }));
        const shows = hash.final() | 1;
        if (p.painter == null) p.painter = .{ .gpa = e.gpa };
        const painter = &p.painter.?;
        if (p.shows != shows) {
            p.shows = 0;
            painter.paint(&full) catch |err| return ui.fail(err);
            p.shows = shows;
            e.paints += 1;
        }
        ui.list.image(.{ .rect = r, .radius = radius, .image = .{ .pixels = painter.pixels, .width = full.width, .height = full.height, .id = shows } }) catch |err| ui.fail(err);
    }
};

const testing = std.testing;

test "a field: the parts fill it in order, never past its end, and are found again under the pointer" {
    const red: Color = .hex(0xff0000);
    const blue: Color = .hex(0x0000ff);
    // Ten columns of two.
    var f: Field = .{ .parts = &.{ .{ .much = 5, .color = red }, .{ .much = 2.5, .color = blue } }, .all = 10, .rows = 2, .pitch = 10, .empty = .hex(0x808080) };
    var buf: [Field.most]usize = undefined;
    try testing.expectEqualSlices(usize, &.{ 10, 15 }, f.ends(20, &buf));
    try testing.expectEqual(@as(?usize, 0), f.at(1, 1, 105, 1));
    try testing.expectEqual(@as(?usize, 0), f.at(49, 1, 105, 1));
    try testing.expectEqual(@as(?usize, 1), f.at(51, 1, 105, 1));
    // The eighth column has one dot: the lower one.
    try testing.expectEqual(@as(?usize, 1), f.at(75, 15, 105, 1));
    try testing.expectEqual(@as(?usize, null), f.at(75, 5, 105, 1));
    for ([_][2]f32{ .{ -1, 5 }, .{ 5, -1 }, .{ 5, 21 }, .{ 103, 5 }, .{ std.math.nan(f32), 5 } }) |p| try testing.expectEqual(@as(?usize, null), f.at(p[0], p[1], 105, 1));
    // More than there is room for, less than nothing, and nothing to be a part of.
    f.parts = &.{ .{ .much = 9, .color = red }, .{ .much = std.math.nan(f32), .color = red }, .{ .much = -4, .color = red }, .{ .much = 9, .color = blue } };
    try testing.expectEqualSlices(usize, &.{ 18, 18, 18, 20 }, f.ends(20, &buf));
    f.all = 0;
    try testing.expectEqualSlices(usize, &.{ 0, 0, 0, 0 }, f.ends(20, &buf));
    try testing.expectEqual(@as(f32, 20), f.height(1));
    try testing.expectEqual(@as(f32, 26.0 / 1.25), f.height(1.25));
}

test "bars: many threads share a column, one that is off counts as idle" {
    var percent: [130]u8 = @splat(50);
    var b: Bars = .{ .percent = &percent, .full = .white, .hot = .white, .empty = .white };
    try testing.expectEqual(32, b.columns());
    var all: usize = 0;
    for (0..32) |i| {
        try testing.expectEqual(3, b.level(i).dots);
        all += (i + 1) * 130 / 32 - i * 130 / 32;
    }
    try testing.expectEqual(130, all);
    b.percent = &.{ 0, 1, 100, 255 };
    for ([_]u8{ 0, 1, 6, 0 }, 0..) |dots_, i| {
        try testing.expectEqual(dots_, b.level(i).dots);
        try testing.expectEqual(i == 2, b.level(i).hot);
    }
}

test "the chip: threads go to their core, and the cores lie without a gap where they can" {
    const percent: [12]u8 = @splat(50);
    var c: Chip = .{ .percent = &percent, .siblings = &.{ 0, 0, 2, 2, 4, 4, 6, 6, 8, 9, 10, 11 }, .light = false, .line = .white, .under = .black };
    var buf: [Chip.most]Chip.Core = undefined;
    const cores = c.cores(&buf);
    try testing.expectEqual(8, cores.len);
    try testing.expectEqual(2, cores[0].count);
    try testing.expectEqual(1, cores[7].count);
    try testing.expectEqual(11, cores[7].threads[0]);
    // Nobody says whose a thread is: each is a core.
    c.siblings = &.{};
    try testing.expectEqual(12, c.cores(&buf).len);
    for ([_][2]usize{ .{ 1, 1 }, .{ 2, 1 }, .{ 4, 2 }, .{ 6, 2 }, .{ 8, 2 }, .{ 12, 3 }, .{ 16, 4 }, .{ 7, 1 } }) |n| try testing.expectEqual(n[1], Chip.across(n[0]));
}

test "a picture is painted again only when it shows something else, and forgotten when it is gone" {
    var h: zui.ui.testing.Harness = undefined;
    var fonts: zui.text.Fonts = @import("fonts.zig").forTests();
    try h.init(testing.allocator, .{ .size = .{ 300, 200 }, .fonts = &fonts, .format = .argb8888 });
    defer h.deinit();
    const One = struct {
        easel: Easel = .{ .gpa = testing.allocator },
        part: f32 = 0.5,
        width: f32 = 200,
        shows: bool = true,

        fn view(ui: *zui.Ui, o: *@This()) void {
            o.easel.next();
            if (!o.shows) return;
            o.easel.put(ui, "arc", 0, .{ .x = 0, .y = 0, .w = o.width, .h = Arc.height }, &Arc{ .part = o.part, .full = .white, .empty = .black });
            var pic: glow.Picture = .{ .width = 0, .height = 0, .scale = 1, .light = false, .side = 4 };
            pic.all = @splat(o.part);
            o.easel.glows(ui, "glow", 0, .{ .x = 0, .y = 100, .w = o.width, .h = 80 }, 0, pic);
        }
        fn frame(o: *@This(), to: *zui.ui.testing.Harness) !void {
            to.ui.refresh();
            _ = try to.frame(view, o);
        }
    };
    var o: One = .{};
    defer o.easel.deinit();
    for (0..3) |_| try o.frame(&h);
    try testing.expectEqual(2, o.easel.paints);
    o.part = 0.9;
    try o.frame(&h);
    try testing.expectEqual(4, o.easel.paints);
    o.width = 220;
    try o.frame(&h);
    try testing.expectEqual(6, o.easel.paints);
    // One window later they may still be lent.
    o.shows = false;
    try o.frame(&h);
    try testing.expectEqual(2, o.easel.all.count());
    try o.frame(&h);
    try testing.expectEqual(0, o.easel.all.count());
}
