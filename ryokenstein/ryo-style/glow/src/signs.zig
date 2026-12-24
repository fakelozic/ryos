//! RyOS's own signs. One rule: the thing itself is ink, and the one part that does something, or that it
//! is about, is blue. Orange is never in a sign: it is kept for what wants to be seen. What is off loses
//! its blue and is struck through, so nobody needs to see colours to know it.
//!
//! They are drawn for the size they are shown at: 20, and 16 for the small ones. Straight lines lie on
//! whole numbers. Each is painted once per size and colour, and kept.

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

const cone: Step = .{ .how = .ink, .d = "M3 7h3l4.5-4v14L6 13H3a1 1 0 0 1-1-1V8a1 1 0 0 1 1-1Z" };
const near = "M13 7.5a3.5 3.5 0 0 1 0 5";
const far = "M15.5 5a7 7 0 0 1 0 10";
const mic_body = rect(7, 2, 6, 10, 3);
const mic_foot = "M4 10a6 6 0 0 0 12 0M10 16v2";
const bell = "M4.5 8.5a5.5 5.5 0 0 1 11 0c0 2 .7 3.2 1.8 4.3 .7 .7 .3 2.2 -.8 2.2h-13c-1.1 0 -1.5 -1.5 -.8 -2.2C3.8 11.7 4.5 10.5 4.5 8.5Z";
const strike = [_]Step{ .{ .how = .cut_line, .d = "m5 1 15 15", .w = 2.5 }, .{ .how = .line, .d = "m3 3 14 14" } };

const open_eye = "M2 10c2-3.6 4.7-5.5 8-5.5c3.3 0 6 1.9 8 5.5c-2 3.6-4.7 5.5-8 5.5C6.7 15.5 4 13.6 2 10Z";

const small = 16;
const usual = 20;

const steps = .{
    // The small ones: plain.
    .up = .{ small, .{Step{ .how = .line, .d = "m4 10 4-4 4 4" }} },
    .down = .{ small, .{Step{ .how = .line, .d = "m4 6 4 4 4-4" }} },
    .before = .{ small, .{Step{ .how = .line, .d = "m10 4-4 4 4 4" }} },
    .after = .{ small, .{Step{ .how = .line, .d = "m6 4 4 4-4 4" }} },
    .close = .{ small, .{Step{ .how = .line, .d = "m4 4 8 8M12 4l-8 8" }} },
    // The panel's.
    .mic = .{ usual, .{ Step{ .how = .ink, .d = mic_body }, Step{ .how = .blue_line, .d = mic_foot } } },
    .mic_off = .{ usual, .{ Step{ .how = .ink, .d = mic_body }, Step{ .how = .line, .d = mic_foot }, strike[0], strike[1] } },
    .sound = .{ usual, .{ cone, Step{ .how = .blue_line, .d = near }, Step{ .how = .blue_line, .d = far } } },
    .sound_low = .{ usual, .{ cone, Step{ .how = .blue_line, .d = near }, Step{ .how = .faint, .d = far } } },
    .sound_off = .{ usual, .{ cone, Step{ .how = .line, .d = "m13.5 7.5 5 5M18.5 7.5l-5 5" } } },
    .net = .{ usual, .{
        Step{ .how = .blue_line, .d = "M10 7v3M5 13v-3h10v3" },
        Step{ .how = .ink, .d = rect(7, 2, 6, 5, 1.5) },
        Step{ .how = .ink, .d = rect(2, 13, 6, 5, 1.5) },
        Step{ .how = .ink, .d = rect(12, 13, 6, 5, 1.5) },
    } },
    .net_off = .{ usual, .{
        Step{ .how = .line, .d = "M10 7v3M5 13v-3h10v3" },
        Step{ .how = .ink, .d = rect(7, 2, 6, 5, 1.5) },
        Step{ .how = .ink, .d = rect(2, 13, 6, 5, 1.5) },
        Step{ .how = .ink, .d = rect(12, 13, 6, 5, 1.5) },
        strike[0],
        strike[1],
    } },
    .wifi = .{ usual, .{
        Step{ .how = .blue_line, .d = "M2 8a11.3 11.3 0 0 1 16 0" },
        Step{ .how = .blue_line, .d = "M5 11.5a7 7 0 0 1 10 0" },
        Step{ .how = .ink, .d = circle(10, 15.5, 2) },
    } },
    .lens = .{ usual, .{
        Step{ .how = .tint, .d = circle(8.5, 8.5, 5.5) },
        Step{ .how = .line, .d = circle(8.5, 8.5, 5.5) },
        Step{ .how = .line, .d = "m13.5 13.5 3.5 3.5", .w = 2.5 },
    } },
    .power = .{ usual, .{ Step{ .how = .blue_line, .d = "M10 2v7", .w = 2.25 }, Step{ .how = .line, .d = "M6 5a7 7 0 1 0 8 0" } } },
    .gear = .{ usual, .{
        Step{ .how = .line, .d = "M2 6h6.5M17.5 6h.5M2 14h.5M11.5 14H18" },
        Step{ .how = .blue, .d = circle(13, 6, 3) },
        Step{ .how = .blue, .d = circle(7, 14, 3) },
    } },
    .bell = .{ usual, .{ Step{ .how = .ink, .d = bell }, Step{ .how = .blue_line, .d = "M8.5 18h3" } } },
    .bell_off = .{ usual, .{ Step{ .how = .ink, .d = bell }, Step{ .how = .line, .d = "M8.5 18h3" }, strike[0], strike[1] } },
    .memory = .{ usual, .{
        Step{ .how = .blue_line, .d = "M5 16v1M10 16v1M15 16v1" },
        Step{ .how = .ink, .d = rect(2, 4, 16, 10, 2) },
        Step{ .how = .cut, .d = "M5 7h2v4H5Z" },
        Step{ .how = .cut, .d = "M9 7h2v4H9Z" },
        Step{ .how = .cut, .d = "M13 7h2v4h-2Z" },
    } },
    // Settings'.
    .minimize = .{ small, .{Step{ .how = .line, .d = "M4 8h8" }} },
    .maximize = .{ small, .{Step{ .how = .line, .d = rect(4, 4, 8, 8, 1) }} },
    .restore = .{ small, .{ Step{ .how = .line, .d = rect(3, 6, 7, 7, 1) }, Step{ .how = .line, .d = "M6 3h5a2 2 0 0 1 2 2v5" } } },
    .plus = .{ small, .{Step{ .how = .line, .d = "M8 3v10M3 8h10" }} },
    .expand = .{ small, .{Step{ .how = .line, .d = "M3 6V3h3M10 3h3v3M13 10v3h-3M6 13H3v-3" }} },
    .look = .{ usual, .{
        Step{ .how = .tint, .d = circle(10, 10, 7) },
        Step{ .how = .blue_line, .d = circle(10, 10, 7) },
        Step{ .how = .ink, .d = "M10 2a8 8 0 0 1 0 16Z" },
    } },
    .panel = .{ usual, .{
        Step{ .how = .line, .d = "M3 12V5.5A2.5 2.5 0 0 1 5.5 3h9A2.5 2.5 0 0 1 17 5.5V11" },
        Step{ .how = .blue, .d = "M2 13h16v2a2.5 2.5 0 0 1-2.5 2.5h-11A2.5 2.5 0 0 1 2 15Z" },
    } },
    .windows = .{ usual, .{
        Step{ .how = .blue, .d = "M4 2h8a2 2 0 0 1 2 2v3H8a2 2 0 0 0-2 2v4H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2Z" },
        Step{ .how = .ink, .d = rect(7, 8, 11, 10, 2) },
    } },
    .apps = .{ usual, .{
        Step{ .how = .ink, .d = rect(2, 2, 7, 7, 2) },
        Step{ .how = .ink, .d = rect(2, 11, 7, 7, 2) },
        Step{ .how = .ink, .d = rect(11, 11, 7, 7, 2) },
        Step{ .how = .blue_line, .d = circle(14.5, 5.5, 2.6) },
    } },
    .bluetooth = .{ usual, .{ Step{ .how = .line, .d = "m5.5 6.5 9 7L10 18V2l4.5 4.5-9 7" }, Step{ .how = .blue_line, .d = "M3 10h0M17 10h0", .w = 2.5 } } },
    .screen = .{ usual, .{ Step{ .how = .ink, .d = rect(2, 3, 16, 11, 2.5) }, Step{ .how = .blue_line, .d = "M6 17h8" } } },
    .battery = .{ usual, .{
        Step{ .how = .line, .d = rect(2, 5, 14, 10, 2.5) },
        Step{ .how = .line, .d = "M19 9v2" },
        Step{ .how = .blue, .d = rect(4.5, 7.5, 6, 5, 1) },
    } },
    .clipboard = .{ usual, .{
        Step{ .how = .ink, .d = rect(4, 3, 12, 15, 2.5) },
        Step{ .how = .cut, .d = "M6 0h8v6H6Z" },
        Step{ .how = .cut_line, .d = "M7 10h6M7 14h3" },
        Step{ .how = .blue, .d = rect(7, 2, 6, 3, 1) },
    } },
    // The corners of what is chosen, and the eye of a camera.
    .shot = .{ usual, .{
        Step{ .how = .line, .d = "M3 7V5.5A2.5 2.5 0 0 1 5.5 3H7M13 3h1.5A2.5 2.5 0 0 1 17 5.5V7M17 13v1.5a2.5 2.5 0 0 1-2.5 2.5H13M7 17H5.5A2.5 2.5 0 0 1 3 14.5V13" },
        Step{ .how = .blue, .d = circle(10, 10, 3) },
    } },
    .keyboard = .{ usual, .{ Step{ .how = .ink, .d = rect(2, 5, 16, 11, 2.5) }, Step{ .how = .cut_line, .d = "M6 8.5h0M10 8.5h0M14 8.5h0M7 12.5h6" } } },
    .mouse = .{ usual, .{
        Step{ .how = .ink, .d = rect(4, 2, 12, 16, 6) },
        Step{ .how = .cut_line, .d = "M10 6v2.5", .w = 4 },
        Step{ .how = .blue_line, .d = "M10 6v2.5" },
    } },
    .time = .{ usual, .{
        Step{ .how = .ink, .d = circle(10, 10, 8) },
        Step{ .how = .cut_line, .d = "M10 5.5V10l3 2", .w = 4 },
        Step{ .how = .blue_line, .d = "M10 5.5V10l3 2" },
    } },
    .info = .{ usual, .{ Step{ .how = .ink, .d = circle(10, 10, 8) }, Step{ .how = .cut_line, .d = "M10 9.5V14" }, Step{ .how = .cut_line, .d = circle(10, 6, 0.4) } } },
    .words = .{ usual, .{ Step{ .how = .line, .d = "M3 5h14M3 10h14" }, Step{ .how = .blue_line, .d = "M3 15h8" } } },
    .picture = .{ usual, .{
        Step{ .how = .tint, .d = "M4.5 3h11A2.5 2.5 0 0 1 18 5.5v5.3l-2.3-2.3a2 2 0 0 0-2.8 0L10 11.4l-.9-.9a2 2 0 0 0-2.8 0L2 14.8V5.5A2.5 2.5 0 0 1 4.5 3Z" },
        Step{ .how = .ink, .d = "m2 16 5-4.8a1 1 0 0 1 1.4 0l1.6 1.6 3.6-3.6a1 1 0 0 1 1.4 0l3 3v2.3a2.5 2.5 0 0 1-2.5 2.5h-11A2.5 2.5 0 0 1 2 16Z" },
        Step{ .how = .blue, .d = circle(6.5, 6.5, 1.5) },
    } },
    .sun = .{ usual, .{
        Step{ .how = .ink, .d = circle(10, 10, 4) },
        Step{ .how = .blue_line, .d = "M10 2v1M10 17v1M2 10h1M17 10h1M4.5 4.5l.7 .7M14.8 14.8l.7 .7M15.5 4.5l-.7 .7M5.2 14.8l-.7 .7" },
    } },
    .again = .{ usual, .{ Step{ .how = .blue_line, .d = "M3 3v5h5", .w = 2 }, Step{ .how = .line, .d = "M3.5 8A7 7 0 1 1 3 11" } } },
    .leave = .{ usual, .{ Step{ .how = .line, .d = "M8 3H5a2 2 0 0 0-2 2v10a2 2 0 0 0 2 2h3" }, Step{ .how = .blue_line, .d = "M8 10h9M13.5 6.5 17 10l-3.5 3.5", .w = 2 } } },
    .padlock = .{ usual, .{ Step{ .how = .line, .d = "M6.5 9V6.5a3.5 3.5 0 0 1 7 0V9", .w = 2 }, Step{ .how = .blue, .d = rect(4, 9, 12, 8.5, 1.8) } } },
    // A bin: its lid is the part that moves.
    .trash = .{ usual, .{
        Step{ .how = .ink, .d = "M4 7.5h12l-.9 8.7A2 2 0 0 1 13.1 18H6.9a2 2 0 0 1-2-1.8Z" },
        Step{ .how = .cut_line, .d = "m8 10.5.25 4.5M12 10.5l-.25 4.5", .w = 1.5 },
        Step{ .how = .blue_line, .d = "M7.5 4V3.4a1.4 1.4 0 0 1 1.4-1.4h2.2a1.4 1.4 0 0 1 1.4 1.4V4", .w = 1.5 },
        Step{ .how = .blue, .d = rect(2.5, 3.75, 15, 2.25, 1.1) },
    } },
    .eye = .{ usual, .{ Step{ .how = .line, .d = open_eye }, Step{ .how = .blue, .d = circle(10, 10, 2.6) } } },
    .eye_off = .{ usual, .{ Step{ .how = .line, .d = open_eye }, Step{ .how = .ink, .d = circle(10, 10, 2.6) }, strike[0], strike[1] } },
    .moon = .{ usual, .{
        Step{ .how = .ink, .d = "M17.5 12.4A8 8 0 1 1 7.6 2.5a6.5 6.5 0 0 0 9.9 9.9Z" },
        Step{ .how = .blue, .d = circle(14.5, 5.5, 1.5) },
    } },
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
    const side: f32 = @floatFromInt(px);
    c.symbol(.{ .x = 0, .y = 0, .w = side, .h = side }, .{ side / k, side / k }, s.points, s.ends, .{
        .fill = if (line) .transparent else .white,
        .stroke = if (line) .white else .transparent,
        .stroke_width = if (line) s.w * k else 0,
        .sharp = 0.5,
    });
    for (cover, buffer[0..cover.len]) |*v, p| v.* = @as(f32, @floatFromInt(p >> 24)) / 255;
}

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

test "every sign fits its field, and a cut is a hole" {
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
    paint(.memory, 20, ink, blue, &out);
    // The chip is white, its windows clear, its feet blue.
    try t.expectEqual(@as(u32, 0xffffffff), out[5 * 20 + 8]);
    try t.expectEqual(@as(u32, 0), out[8 * 20 + 5]);
    try t.expect(out[16 * 20 + 5] & 0xffff00 == 0 and out[16 * 20 + 5] != 0);
    // What is off has no blue.
    for ([_]Name{ .mic_off, .sound_off, .net_off }) |n| {
        paint(n, 20, ink, blue, &out);
        for (out) |p| try t.expect(p >> 16 & 255 == p & 255);
    }
}

test "a sign is painted once" {
    const t = std.testing;
    var k: Kept = .{ .gpa = t.allocator };
    defer k.deinit();
    const a = try k.get(.lens, 25, .hex(0xffffff), .hex(0xff));
    const b = try k.get(.lens, 25, .hex(0xffffff), .hex(0xff));
    const c = try k.get(.lens, 25, .hex(0), .hex(0xff));
    try t.expectEqual(a.pixels.ptr, b.pixels.ptr);
    try t.expect(a.id == b.id and a.id != c.id and a.pixels.ptr != c.pixels.ptr);
}

test "level lines lie on whole pixels at every size, as thick as they are" {
    const t = std.testing;
    var out: [40 * 40]u32 = undefined;
    for (20..41) |px| {
        paint(.words, @intCast(px), .hex(0xffffff), .hex(0xffffff), out[0 .. px * px]);
        // Down through its three lines, near their beginning.
        var sum: f32 = 0;
        var soft: usize = 0;
        for (0..px) |y| {
            const a: f32 = @floatFromInt(out[y * px + px / 4] >> 24);
            sum += a / 255;
            soft += @intFromBool(a > 8 and a < 247);
        }
        try t.expectApproxEqAbs(3 * 1.75 * @as(f32, @floatFromInt(px)) / 20, sum, 0.08);
        // At most the two edges of a line are soft, and never more than the same on all three.
        try t.expect(soft <= 6);
    }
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
