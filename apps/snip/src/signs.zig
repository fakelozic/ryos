//! The signs on the tools, in RyOS's own way of drawing them (ryokenstein's `glow/src/signs.zig`, whose code this is). They
//! are drawn for the size they are shown at, 20 or 18 and 16 for the small ones, and painted once per size and colour.

const std = @import("std");
const zui = @import("zui");
const draw = zui.draw;
const Color = draw.Color;
const Image = draw.canvas.Image;

/// One step in making a sign. Later ones lie over earlier ones.
const Step = struct {
    /// `cut` takes away what is there, so that what is behind the sign shows.
    how: enum { ink, line, blue, blue_line, tint, faint, cut, cut_line },
    d: []const u8,
    w: f32 = 1.75,
};

fn rect(comptime x: f32, comptime y: f32, comptime w: f32, comptime h: f32, comptime r: f32) []const u8 {
    @setEvalBranchQuota(1_000_000);
    return std.fmt.comptimePrint("M{d} {d}H{d}A{d} {d} 0 0 1 {d} {d}V{d}A{d} {d} 0 0 1 {d} {d}H{d}A{d} {d} 0 0 1 {d} {d}V{d}A{d} {d} 0 0 1 {d} {d}Z", .{ x + r, y, x + w - r, r, r, x + w, y + r, y + h - r, r, r, x + w - r, y + h, x + r, r, r, x, y + h - r, y + r, r, r, x + r, y });
}
fn circle(comptime x: f32, comptime y: f32, comptime r: f32) []const u8 {
    @setEvalBranchQuota(1_000_000);
    return std.fmt.comptimePrint("M{d} {d}A{d} {d} 0 1 1 {d} {d}A{d} {d} 0 1 1 {d} {d}Z", .{ x - r, y, r, r, x + r, y, r, r, x - r, y });
}

const small = 16;
const usual = 20;

const steps = .{
    .close = .{ small, .{Step{ .how = .line, .d = "m4 4 8 8M12 4l-8 8" }} },
    // Drawing on a picture: the tools, in one colour, since the colours beside them are what counts there.
    .ink_arrow = .{ usual, .{Step{ .how = .line, .d = "M4 16 16 4M9 4h7v7" }} },
    .ink_box = .{ usual, .{Step{ .how = .line, .d = rect(3.5, 5, 13, 10, 1.5) }} },
    .ink_pen = .{ usual, .{Step{ .how = .line, .d = "M3 14c2-9 4-9 5-3c1 6 3 4 9-7" }} },
    .ink_marker = .{ usual, .{ Step{ .how = .line, .d = "M4 17h12" }, Step{ .how = .line, .d = "M7 13l6-8 3 2.2L10 14H7Z" } } },
    .ink_words = .{ usual, .{Step{ .how = .line, .d = "M4.5 6.5V4.5h11V6.5M10 4.5v11M8 15.5h4" }} },
    .ink_number = .{ usual, .{ Step{ .how = .line, .d = circle(10, 10, 7) }, Step{ .how = .line, .d = "M8.6 8.2l1.700-1.400v6.400" } } },
    .ink_cover = .{ usual, .{ Step{ .how = .line, .d = rect(3, 4, 14, 12, 1.5) }, Step{ .how = .ink, .d = "M5 6h3.300v2.700H5ZM11.600 6H15v2.700h-3.400ZM8.300 8.700h3.300v2.700H8.300ZM5 11.400h3.300V14H5ZM11.600 11.400H15V14h-3.400Z" } } },
    .ink_pipette = .{ usual, .{ Step{ .how = .blue, .d = "M4 16 5 12.500 7.500 10h5L7.500 15Z" }, Step{ .how = .line, .d = "M4 16 5 12.500 11 6.500 13.500 9 7.500 15ZM9.700 5.200l5.100 5.100M12.700 7.300l2-2.300a1.500 1.500 0 0 1 2.100 2.100L14.500 9.100" } } },
    .ink_undo = .{ usual, .{Step{ .how = .line, .d = "M7 5 3.500 8.500 7 12M4 8.500h8a4 4 0 0 1 0 8H9" }} },
    .ink_redo = .{ usual, .{Step{ .how = .line, .d = "M13 5 16.500 8.500 13 12M16 8.500H8a4 4 0 0 0 0 8h3" }} },
    // And what each can be.
    .way_one = .{ 18, .{Step{ .how = .line, .d = "M3.500 14 14.500 4.500M9.500 4.500h5v5" }} },
    .way_both = .{ 18, .{Step{ .how = .line, .d = "M4 14 14 4M9.500 4h4.500v4.500M8.500 14H4V9.500" }} },
    .way_line = .{ 18, .{Step{ .how = .line, .d = "M4 14 14 4" }} },
    .way_frame = .{ 18, .{Step{ .how = .line, .d = rect(3, 4.5, 12, 9, 1.5) }} },
    .way_oval = .{ 18, .{Step{ .how = .line, .d = "M2.500 9a6.500 4.700 0 1 1 13 0a6.500 4.700 0 1 1 -13 0Z" }} },
    .way_full = .{ 18, .{Step{ .how = .ink, .d = rect(2.5, 4, 13, 10, 1.5) }} },
    .way_smooth = .{ 18, .{Step{ .how = .line, .d = "M3 12c3-8 5-5 6-2c1 3 3 3 6-4" }} },
    .way_smooth_arrow = .{ 18, .{Step{ .how = .line, .d = "M3 13c2-8 5-5 6-3c1 2 2 2 5-5M10.500 5H14v3.500" }} },
    .way_free = .{ 18, .{Step{ .how = .line, .d = "M4.500 11c4-4 5 2 9-3", .w = 5 }} },
    .way_straight = .{ 18, .{Step{ .how = .line, .d = "M4.500 9h9", .w = 5 }} },
    .way_plain = .{ 18, .{Step{ .how = .line, .d = "M5 4.500h8M9 4.500v9" }} },
    .way_label = .{ 18, .{ Step{ .how = .ink, .d = rect(2, 3, 14, 12, 2) }, Step{ .how = .cut_line, .d = "M6 6.500h6M9 6.500v5.500" } } },
    .way_number = .{ 18, .{Step{ .how = .ink, .d = circle(9, 9, 6.5) }} },
    .way_ring = .{ 18, .{Step{ .how = .line, .d = circle(9, 9, 6) }} },
    .way_tiles = .{ 18, .{Step{ .how = .ink, .d = "M3 3h4v4H3ZM11 3h4v4h-4ZM7 7h4v4H7ZM3 11h4v4H3ZM11 11h4v4h-4Z" }} },
    .way_cover = .{ 18, .{Step{ .how = .ink, .d = rect(3, 4, 12, 10, 1) }} },
};

pub const Name = std.meta.FieldEnum(@TypeOf(steps));

/// How wide it is meant to be shown.
pub fn sizeOf(name: Name) f32 {
    return switch (name) {
        inline else => |n| @field(steps, @tagName(n))[0],
    };
}

const Shape = struct { how: @FieldType(Step, "how"), w: f32, points: []const [2]f32, ends: []const u32 };

fn shapesOf(comptime name: Name) []const Shape {
    const all = comptime made: {
        @setEvalBranchQuota(1_000_000);
        const list = @field(steps, @tagName(name))[1];
        var out: [list.len]Shape = undefined;
        for (list, &out) |s, *o| {
            const t = trace(s.d);
            const points = t.points[0..t.count].*;
            const ends = t.ends[0..t.strokes].*;
            o.* = .{ .how = s.how, .w = s.w, .points = &points, .ends = &ends };
        }
        const done = out;
        break :made done;
    };
    return &all;
}

const most_px = 96;

/// Paints one, `px` pixels wide, premultiplied, into `out`.
pub fn paint(name: Name, px: u32, ink: Color, blue: Color, out: []u32) void {
    const side: f32 = @floatFromInt(px);
    const k = side / sizeOf(name);
    var sum: [most_px * most_px][4]f32 = undefined;
    @memset(sum[0 .. px * px], @splat(0));
    var cover: [most_px * most_px]f32 = undefined;
    const shapes = switch (name) {
        inline else => |n| shapesOf(n),
    };
    for (shapes) |*s| {
        switch (s.how) {
            .ink, .blue, .tint, .cut => covered(s, px, k, false, cover[0 .. px * px]),
            .line, .blue_line, .faint, .cut_line => covered(s, px, k, true, cover[0 .. px * px]),
        }
        if (s.how == .cut or s.how == .cut_line) {
            for (sum[0 .. px * px], cover[0 .. px * px]) |*p, c| for (p) |*v| {
                v.* *= 1 - c;
            };
            continue;
        }
        const color = switch (s.how) {
            .ink, .line => ink,
            .blue, .blue_line => blue,
            .tint => blue.fade(0.3),
            .faint => blue.fade(0.45),
            else => unreachable,
        };
        for (sum[0 .. px * px], cover[0 .. px * px]) |*p, c| {
            const a = c * color.a;
            for (p, [4]f32{ color.r, color.g, color.b, 1 }) |*v, w| v.* = v.* * (1 - a) + w * a;
        }
    }
    for (out[0 .. px * px], sum[0 .. px * px]) |*o, p| {
        var v: [4]u32 = undefined;
        for (&v, p) |*b, f| b.* = @round(std.math.clamp(f, 0, 1) * 255);
        o.* = v[3] << 24 | @min(v[0], v[3]) << 16 | @min(v[1], v[3]) << 8 | @min(v[2], v[3]);
    }
}

/// How much of each pixel one step covers. zui's canvas draws it, whose crossing lines cover what they cover together,
/// and moves upright and level lines onto the pixels, as thick as they are, so a sign is as clear at 125% as at 100%.
fn covered(s: *const Shape, px: u32, k: f32, line: bool, cover: []f32) void {
    var buffer: [most_px * most_px]u32 = undefined;
    @memset(buffer[0..cover.len], 0);
    var c: draw.Canvas = .init(buffer[0..cover.len], px, px, .argb8888, .one);
    c.tone = .plain;
    c.scratch = scratch;
    const side: f32 = @floatFromInt(px);
    c.symbol(.{ .x = 0, .y = 0, .w = side, .h = side }, .{ side / k, side / k }, s.points, s.ends, .{
        .fill = if (line) .transparent else .white,
        .stroke = if (line) .white else .transparent,
        .stroke_width = if (line) s.w * k else 0,
        .sharp = 0.5,
    });
    for (cover, buffer[0..cover.len]) |*v, p| v.* = @as(f32, @floatFromInt(p >> 24)) / 255;
}

/// Where it is worked out. Two threads can't share it: the programs paint in one, but the tests play scenes in several.
pub threadlocal var scratch: *draw.canvas.Scratch = &draw.canvas.shared_scratch;

/// The ones that are painted.
pub const Kept = struct {
    gpa: std.mem.Allocator,
    have: std.AutoHashMapUnmanaged(Key, Image) = .empty,

    const Key = struct { name: Name, px: u32, ink: u32, blue: u32 };

    pub fn deinit(k: *Kept) void {
        var it = k.have.valueIterator();
        while (it.next()) |i| k.gpa.free(i.pixels);
        k.have.deinit(k.gpa);
    }

    /// There are few of them, and what was given out is good for as long as this is.
    pub fn get(k: *Kept, name: Name, px_in: u32, ink: Color, blue: Color) error{OutOfMemory}!Image {
        const px = std.math.clamp(px_in, 1, most_px);
        const key: Key = .{ .name = name, .px = px, .ink = ink.pixel(), .blue = blue.pixel() };
        const got = try k.have.getOrPut(k.gpa, key);
        if (got.found_existing) return got.value_ptr.*;
        errdefer k.have.removeByPtr(got.key_ptr);
        const pixels = try k.gpa.alloc(u32, px * px);
        paint(name, px, ink, blue, pixels);
        got.value_ptr.* = .{ .pixels = pixels, .width = px, .height = px, .id = std.hash.Wyhash.hash(7, std.mem.asBytes(&key)) | 1 };
        return got.value_ptr.*;
    }
};

const Outline = struct {
    points: [160][2]f32 = undefined,
    count: u32 = 0,
    ends: [8]u32 = undefined,
    strokes: u32 = 0,

    fn add(o: *Outline, p: [2]f32) void {
        o.points[o.count] = p;
        o.count += 1;
    }
    fn lift(o: *Outline) void {
        if (o.count == (if (o.strokes == 0) 0 else o.ends[o.strokes - 1])) return;
        o.ends[o.strokes] = o.count;
        o.strokes += 1;
    }
};

const Reader = struct {
    s: []const u8,
    i: usize = 0,

    /// The next number, or null where a letter comes next.
    fn number(r: *Reader) ?f32 {
        while (r.i < r.s.len and (r.s[r.i] == ' ' or r.s[r.i] == ',')) r.i += 1;
        const from = r.i;
        var dot = false;
        while (r.i < r.s.len) : (r.i += 1) switch (r.s[r.i]) {
            '0'...'9' => {},
            '-' => if (r.i != from) break,
            '.' => if (dot) break else {
                dot = true;
            },
            else => break,
        };
        return if (r.i == from) null else std.fmt.parseFloat(f32, r.s[from..r.i]) catch unreachable;
    }
};

/// The points of SVG path data; the commands M L H V A C Z, in both cases.
fn trace(d: []const u8) Outline {
    var o: Outline = .{};
    var r: Reader = .{ .s = d };
    var at: [2]f32 = .{ 0, 0 };
    var start = at;
    while (r.i < d.len) {
        var c = d[r.i];
        r.i += 1;
        if (c == 'z' or c == 'Z') {
            at = start;
            o.add(at);
            o.lift();
            continue;
        }
        while (r.number()) |first| {
            const by: [2]f32 = if (std.ascii.isLower(c)) at else .{ 0, 0 };
            switch (std.ascii.toLower(c)) {
                'm' => {
                    o.lift();
                    at = .{ by[0] + first, by[1] + r.number().? };
                    start = at;
                    o.add(at);
                    c -= 1; // more numbers are lines
                },
                'l' => {
                    at = .{ by[0] + first, by[1] + r.number().? };
                    o.add(at);
                },
                'h' => {
                    at[0] = by[0] + first;
                    o.add(at);
                },
                'v' => {
                    at[1] = by[1] + first;
                    o.add(at);
                },
                'a' => {
                    const radii: [2]f32 = .{ first, r.number().? };
                    _ = r.number(); // none here is turned
                    const large = r.number().? != 0;
                    const sweep = r.number().? != 0;
                    const to: [2]f32 = .{ by[0] + r.number().?, by[1] + r.number().? };
                    arc(&o, at, to, radii, large, sweep);
                    at = to;
                },
                'c' => {
                    const q: [6]f32 = .{ first, r.number().?, r.number().?, r.number().?, r.number().?, r.number().? };
                    const a = at;
                    at = .{ by[0] + q[4], by[1] + q[5] };
                    for (1..9) |i| {
                        const u = @as(f32, @floatFromInt(i)) / 8;
                        const v = 1 - u;
                        var p: [2]f32 = undefined;
                        for (&p, a, by, at, 0..) |*n, from, base, to, k| n.* = v * v * v * from + 3 * v * v * u * (base + q[k]) + 3 * v * u * u * (base + q[2 + k]) + u * u * u * to;
                        o.add(p);
                    }
                },
                else => unreachable,
            }
        }
    }
    o.lift();
    return o;
}

/// An SVG arc from `a` to `b` (its appendix on implementing them, without the turn).
fn arc(o: *Outline, a: [2]f32, b: [2]f32, radii: [2]f32, large: bool, sweep: bool) void {
    const hx = (a[0] - b[0]) / 2 / radii[0];
    const hy = (a[1] - b[1]) / 2 / radii[1];
    // Radii too small to reach grow until they do.
    const grow = @sqrt(@max(1, hx * hx + hy * hy));
    const rx = radii[0] * grow;
    const ry = radii[1] * grow;
    const x = hx / grow;
    const y = hy / grow;
    const k = @sqrt(@max(0, 1 / (x * x + y * y) - 1)) * @as(f32, if (large == sweep) -1 else 1);
    const from = std.math.atan2(y + k * x, x - k * y);
    const to = std.math.atan2(-y + k * x, -x - k * y);
    var turn = to - from;
    if (sweep and turn < 0) turn += std.math.tau;
    if (!sweep and turn > 0) turn -= std.math.tau;
    const cx = k * y * rx + (a[0] + b[0]) / 2;
    const cy = -k * x * ry + (a[1] + b[1]) / 2;
    const n: u32 = @trunc(@max(4, @ceil(@abs(turn) / std.math.tau * (12 + 2 * rx))));
    for (1..n) |i| {
        const t = from + turn * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
        o.add(.{ cx + rx * @cos(t), cy + ry * @sin(t) });
    }
    o.add(b);
}

test "every sign has something to see" {
    const t = std.testing;
    var out: [20 * 20]u32 = undefined;
    const ink: Color = .hex(0xffffff);
    const blue: Color = .hex(0x0000ff);
    for (std.enums.values(Name)) |n| {
        const px: u32 = @round(sizeOf(n));
        paint(n, px, ink, blue, out[0 .. px * px]);
        var seen: usize = 0;
        for (out[0 .. px * px]) |p| seen += @intFromBool(p != 0);
        try t.expect(seen > 10);
    }
}

test "a sign is painted once" {
    const t = std.testing;
    var k: Kept = .{ .gpa = t.allocator };
    defer k.deinit();
    const a = try k.get(.ink_pen, 25, .hex(0xffffff), .hex(0xff));
    const b = try k.get(.ink_pen, 25, .hex(0xffffff), .hex(0xff));
    const c = try k.get(.ink_pen, 25, .hex(0), .hex(0xff));
    try t.expectEqual(a.pixels.ptr, b.pixels.ptr);
    try t.expect(a.id == b.id and a.id != c.id and a.pixels.ptr != c.pixels.ptr);
}

test "crossing lines cover what they cover together" {
    const t = std.testing;
    // Each is one and a half pixels thick between two pixels: three quarters of each of the four in the middle, together
    // fifteen sixteenths. The nearer one alone would leave them at three quarters.
    const s: Shape = .{ .how = .line, .w = 1.5, .points = &.{ .{ 4, 8 }, .{ 12, 8 }, .{ 8, 4 }, .{ 8, 12 } }, .ends = &.{ 2, 4 } };
    var cover: [16 * 16]f32 = undefined;
    covered(&s, 16, 1, true, &cover);
    for ([_]usize{ 7 * 16 + 7, 7 * 16 + 8, 8 * 16 + 7, 8 * 16 + 8 }) |i| try t.expectApproxEqAbs(15.0 / 16.0, cover[i], 0.02);
    try t.expectApproxEqAbs(0.75, cover[7 * 16 + 5], 0.02);
}
