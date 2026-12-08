//! App icons as pixels: found by icon_theme.zig, decoded at exactly the size they are drawn
//! (SVG rendered by the system's librsvg, src/c/svg.c; PNG decoded by libpng and resampled)
//! and kept per name and size, so each one is read and drawn once. Only icons something
//! actually draws are ever loaded.
//!
//! A file that is missing, too big or broken gives no icon (the caller draws its letter
//! circle instead) and is remembered as missing, so it isn't tried again on every frame.

const std = @import("std");
const sys = @import("sys.zig");
const draw = @import("draw.zig");
const image = @import("image.zig");
const icon_theme = @import("icon_theme.zig");

extern fn ryos_svg_render(data: [*]const u8, len: usize, size: u32, out: [*]u32) c_int;

/// The biggest icon drawn, in buffer pixels.
pub const max_px = 512;
/// Files bigger than this are not read: no real icon comes near it.
const max_png_file = 4 * 1024 * 1024;
const max_svg_file = 2 * 1024 * 1024;
/// PNGs wider or taller than this are refused before decoding.
const max_png_side = 2048;
/// Entries kept; past that the cache starts over.
const max_entries = 512;

pub const Error = error{ Unreadable, TooBig, BadImage, Unsupported, OutOfMemory };

/// Pixels as the canvas has them: premultiplied ARGB, `px` x `px`, rows packed.
pub const Icon = struct {
    px: u32,
    pixels: []u32,
};

/// Decodes an icon file's bytes at `px` x `px`. The picture keeps its shape and is centred.
pub fn decode(gpa: std.mem.Allocator, data: []const u8, px: u32) Error!Icon {
    if (px == 0 or px > max_px) return error.TooBig;
    const out = try gpa.alloc(u32, @as(usize, px) * px);
    errdefer gpa.free(out);
    @memset(out, 0);
    if (std.mem.startsWith(u8, data, "\x89PNG\r\n\x1a\n")) {
        if (data.len > max_png_file) return error.TooBig;
        var img = image.decodePng(data, max_png_side) catch return error.BadImage;
        defer img.deinit();
        fit(img.rgba[0 .. @as(usize, img.width) * img.height * 4], img.width, img.height, out, px);
        return .{ .px = px, .pixels = out };
    }
    if (looksLikeSvg(data)) {
        if (data.len > max_svg_file) return error.TooBig;
        if (ryos_svg_render(data.ptr, data.len, px, out.ptr) == 0) return error.BadImage;
        return .{ .px = px, .pixels = out };
    }
    return error.Unsupported;
}

/// SVG text (it may start with a byte order mark, an XML declaration or a comment) or gzip
/// (an .svgz). Anything else, XPM included, is not drawn.
fn looksLikeSvg(data: []const u8) bool {
    if (std.mem.startsWith(u8, data, "\x1f\x8b")) return true;
    var rest = data;
    if (std.mem.startsWith(u8, rest, "\xef\xbb\xbf")) rest = rest[3..];
    rest = std.mem.trimStart(u8, rest, " \t\r\n");
    if (!std.mem.startsWith(u8, rest, "<")) return false;
    const head = rest[0..@min(rest.len, 4096)];
    return std.mem.indexOf(u8, head, "<svg") != null;
}

/// Reads the file at `path` (capped) and decodes it.
pub fn load(gpa: std.mem.Allocator, path: [*:0]const u8, px: u32) Error!Icon {
    const fd = sys.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0) catch return error.Unreadable;
    defer sys.close(fd);
    const st = sys.fstat(fd) catch return error.Unreadable;
    if (st.kind != .file) return error.Unreadable;
    if (st.size > max_png_file) return error.TooBig;
    const data = try gpa.alloc(u8, @intCast(st.size));
    defer gpa.free(data);
    var got: usize = 0;
    while (got < data.len) {
        const n = sys.read(fd, data[got..]) catch return error.Unreadable;
        if (n == 0) break;
        got += n;
    }
    return decode(gpa, data[0..got], px);
}

/// Resamples straight-alpha RGBA (`w` x `h`) into `out` (`px` x `px`, premultiplied ARGB),
/// fitted and centred. Shrinking averages the source pixels each output pixel covers (a box
/// filter); growing is bilinear. Done in premultiplied light so edges don't get dark fringes.
fn fit(rgba: []const u8, w: u32, h: u32, out: []u32, px: u32) void {
    if (w == 0 or h == 0) return;
    const big = @max(w, h);
    const dw: u32 = @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(w)) * @as(f32, @floatFromInt(px)) / @as(f32, @floatFromInt(big))))));
    const dh: u32 = @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(h)) * @as(f32, @floatFromInt(px)) / @as(f32, @floatFromInt(big))))));
    const ox = (px - @min(dw, px)) / 2;
    const oy = (px - @min(dh, px)) / 2;
    // Rows first, into a dw x h buffer of premultiplied floats; then columns.
    const gpa = std.heap.page_allocator;
    const mid = gpa.alloc([4]f32, @as(usize, dw) * h) catch return;
    defer gpa.free(mid);
    var xw: Weights = .{};
    for (0..dw) |dx| {
        xw.make(@intCast(dx), w, dw);
        for (0..h) |y| {
            var acc: [4]f32 = @splat(0);
            for (xw.taps[0..xw.n]) |tap| {
                const at = (y * w + tap.i) * 4;
                const a = @as(f32, @floatFromInt(rgba[at + 3])) / 255;
                acc[0] += tap.w * @as(f32, @floatFromInt(rgba[at])) * a;
                acc[1] += tap.w * @as(f32, @floatFromInt(rgba[at + 1])) * a;
                acc[2] += tap.w * @as(f32, @floatFromInt(rgba[at + 2])) * a;
                acc[3] += tap.w * a * 255;
            }
            mid[y * dw + dx] = acc;
        }
    }
    var yw: Weights = .{};
    for (0..dh) |dy| {
        yw.make(@intCast(dy), h, dh);
        for (0..dw) |dx| {
            var acc: [4]f32 = @splat(0);
            for (yw.taps[0..yw.n]) |tap| {
                const v = mid[tap.i * dw + dx];
                inline for (0..4) |c| acc[c] += tap.w * v[c];
            }
            const x = ox + dx;
            const y = oy + dy;
            if (x >= px or y >= px) continue;
            const alpha = byte(acc[3]);
            // Premultiplied colour can't exceed alpha.
            const r = @min(byte(acc[0]), alpha);
            const g = @min(byte(acc[1]), alpha);
            const b = @min(byte(acc[2]), alpha);
            out[y * px + x] = (alpha << 24) | (r << 16) | (g << 8) | b;
        }
    }
}

/// The source pixels behind one output pixel and how much each counts.
const Weights = struct {
    const Tap = struct { i: usize, w: f32 };
    /// Up to 2048 source pixels per output pixel (a 2048-wide PNG shrunk to 1 pixel).
    taps: [max_png_side + 2]Tap = undefined,
    n: usize = 0,

    fn make(ws: *Weights, d: u32, src: u32, dst: u32) void {
        ws.n = 0;
        const ratio = @as(f32, @floatFromInt(src)) / @as(f32, @floatFromInt(dst));
        if (ratio >= 1) {
            // Box: output pixel d covers source [d*ratio, (d+1)*ratio).
            const lo = @as(f32, @floatFromInt(d)) * ratio;
            const hi = lo + ratio;
            var i: usize = @intFromFloat(@floor(lo));
            while (@as(f32, @floatFromInt(i)) < hi and i < src and ws.n < ws.taps.len) : (i += 1) {
                const fi: f32 = @floatFromInt(i);
                const cover = @min(hi, fi + 1) - @max(lo, fi);
                if (cover > 0) {
                    ws.taps[ws.n] = .{ .i = i, .w = cover / ratio };
                    ws.n += 1;
                }
            }
        } else {
            // Bilinear between the two nearest source pixel centres.
            const c = std.math.clamp((@as(f32, @floatFromInt(d)) + 0.5) * ratio - 0.5, 0, @as(f32, @floatFromInt(src - 1)));
            const first: usize = @intFromFloat(@floor(c));
            const second = @min(first + 1, src - 1);
            const f = c - @floor(c);
            ws.taps[0] = .{ .i = first, .w = 1 - f };
            ws.taps[1] = .{ .i = second, .w = f };
            ws.n = 2;
        }
    }
};

fn byte(v: f32) u32 {
    return @intFromFloat(std.math.clamp(@round(v), 0, 255));
}

/// Draws `icon` with its top-left corner at (x, y) buffer pixels (rounded), source-over.
pub fn blit(canvas: *draw.Canvas, icon: Icon, x: f32, y: f32) void {
    const x0: i64 = @intFromFloat(@round(x));
    const y0: i64 = @intFromFloat(@round(y));
    const px: i64 = icon.px;
    const cw: i64 = @intCast(canvas.width);
    const ch: i64 = @intCast(canvas.height);
    var sy: i64 = @max(0, -y0);
    while (sy < px and y0 + sy < ch) : (sy += 1) {
        var sx: i64 = @max(0, -x0);
        while (sx < px and x0 + sx < cw) : (sx += 1) {
            const s = icon.pixels[@intCast(sy * px + sx)];
            const sa = s >> 24;
            if (sa == 0) continue;
            const dst = &canvas.pixels[@intCast((y0 + sy) * cw + x0 + sx)];
            if (sa == 255) {
                dst.* = s;
                continue;
            }
            const keep = 255 - sa;
            const d = dst.*;
            var out: u32 = 0;
            inline for (.{ 24, 16, 8, 0 }) |shift| {
                const sc = (s >> shift) & 0xff;
                const dc = (d >> shift) & 0xff;
                // @min with 255 would narrow to u8: shifting that by 24 doesn't compile.
                out |= @as(u32, @min(sc + (dc * keep + 127) / 255, 255)) << shift;
            }
            dst.* = out;
        }
    }
}

/// A theme's lookups and the icons drawn from it, per name and size.
pub const Set = struct {
    gpa: std.mem.Allocator,
    bases: icon_theme.Bases,
    lookup: icon_theme.Lookup,
    theme_buf: [64]u8 = undefined,
    theme_len: usize = 0,
    entries: std.ArrayList(Entry) = .empty,

    const Entry = struct {
        name: []u8,
        px: u32,
        /// Null: looked for and not found, or it wouldn't decode.
        icon: ?Icon,
    };

    /// `bases` must outlive the set. `theme` empty means the default (icon_theme.defaultTheme).
    pub fn init(gpa: std.mem.Allocator, bases: icon_theme.Bases, theme: []const u8) Set {
        var s: Set = .{ .gpa = gpa, .bases = bases, .lookup = undefined };
        const id = if (theme.len == 0 or !icon_theme.validName(theme)) icon_theme.defaultTheme(bases) else theme;
        s.setName(id);
        s.lookup = .init(gpa, bases, id);
        return s;
    }

    pub fn deinit(s: *Set) void {
        s.clear();
        s.entries.deinit(s.gpa);
        s.lookup.deinit();
    }

    fn setName(s: *Set, id: []const u8) void {
        const n = @min(id.len, s.theme_buf.len);
        @memcpy(s.theme_buf[0..n], id[0..n]);
        s.theme_len = n;
    }

    /// The theme in use (the default resolved).
    pub fn themeName(s: *const Set) []const u8 {
        return s.theme_buf[0..s.theme_len];
    }

    /// Switches theme: every icon is looked up and drawn again. `theme` empty: the default.
    pub fn setTheme(s: *Set, wanted: []const u8) void {
        const id = if (wanted.len == 0 or !icon_theme.validName(wanted)) icon_theme.defaultTheme(s.bases) else wanted;
        s.clear();
        s.lookup.deinit();
        s.setName(id);
        s.lookup = .init(s.gpa, s.bases, id);
    }

    fn clear(s: *Set) void {
        for (s.entries.items) |e| {
            s.gpa.free(e.name);
            if (e.icon) |ic| s.gpa.free(ic.pixels);
        }
        s.entries.clearRetainingCapacity();
    }

    /// The icon called `name` (a theme name or an absolute path) at `px` buffer pixels, or
    /// null when there is none.
    pub fn get(s: *Set, name: []const u8, px: u32) ?Icon {
        if (name.len == 0 or px == 0 or px > max_px) return null;
        if (s.peek(name, px)) |cached| return cached;
        const icon: ?Icon = if (s.lookup.find(name, px)) |found| switch (found.format) {
            .png, .svg => load(s.gpa, found.path.z(), px) catch null,
            .other => null,
        } else null;
        s.remember(name, px, icon);
        // What was kept (remember frees the pixels when it can't keep them).
        return if (s.peek(name, px)) |kept| kept else null;
    }

    /// What the cache holds for `name` at `px`: null when it was never asked, else the icon
    /// or null for "none".
    pub fn peek(s: *const Set, name: []const u8, px: u32) ??Icon {
        for (s.entries.items) |e| if (e.px == px and std.mem.eql(u8, e.name, name)) return e.icon;
        return null;
    }

    /// Keeps `icon` (or "none") for `name` at `px`: a looked-up icon, or one under a made-up
    /// name such as a notification's image. Takes the pixels (allocated with the set's
    /// allocator), replacing what was there. Icons handed out earlier stay valid only until
    /// the next `get` or `remember`: draw them at once.
    pub fn remember(s: *Set, name: []const u8, px: u32, icon: ?Icon) void {
        for (s.entries.items) |*e| if (e.px == px and std.mem.eql(u8, e.name, name)) {
            if (e.icon) |old| s.gpa.free(old.pixels);
            e.icon = icon;
            return;
        };
        if (s.entries.items.len >= max_entries) s.clear();
        const copy = s.gpa.dupe(u8, name) catch {
            if (icon) |ic| s.gpa.free(ic.pixels);
            return;
        };
        s.entries.append(s.gpa, .{ .name = copy, .px = px, .icon = icon }) catch {
            s.gpa.free(copy);
            if (icon) |ic| s.gpa.free(ic.pixels);
        };
    }

    /// Bytes of pixels held (for the log and tests).
    pub fn bytes(s: *const Set) usize {
        var n: usize = 0;
        for (s.entries.items) |e| if (e.icon) |ic| {
            n += ic.pixels.len * 4;
        };
        return n;
    }
};

/// Resamples a notification's image-data (RGB or RGBA rows with a stride) to `px`, fitted and
/// centred. The caller has checked the sizes against `data`.
pub fn fromRaw(gpa: std.mem.Allocator, data: []const u8, w: u32, h: u32, stride: u32, alpha: bool, px: u32) Error!Icon {
    if (px == 0 or px > max_px) return error.TooBig;
    if (w == 0 or h == 0 or w > max_png_side or h > max_png_side) return error.BadImage;
    const channels: u32 = if (alpha) 4 else 3;
    if (stride < w * channels or @as(u64, stride) * (h - 1) + w * channels > data.len) return error.BadImage;
    const rgba = try gpa.alloc(u8, @as(usize, w) * h * 4);
    defer gpa.free(rgba);
    for (0..h) |y| for (0..w) |x| {
        const src = y * stride + x * channels;
        const dst = (y * w + x) * 4;
        rgba[dst] = data[src];
        rgba[dst + 1] = data[src + 1];
        rgba[dst + 2] = data[src + 2];
        rgba[dst + 3] = if (alpha) data[src + 3] else 255;
    };
    const out = try gpa.alloc(u32, @as(usize, px) * px);
    @memset(out, 0);
    fit(rgba, w, h, out, px);
    return .{ .px = px, .pixels = out };
}

// ---- tests ----

/// 2x1 RGBA PNG: an opaque red pixel and an opaque blue one (also in image.zig's test).
const red_blue_png = [_]u8{
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0xf4, 0x22, 0x7f,
    0x8a, 0x00, 0x00, 0x00, 0x0e, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9c, 0x63, 0xf8, 0xcf, 0xc0, 0x00,
    0x42, 0xff, 0x01, 0x0f, 0xf9, 0x03, 0xfd, 0x85, 0x11, 0x99, 0x76, 0x00, 0x00, 0x00, 0x00, 0x49,
    0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
};

test "a PNG decodes at the size asked for, fitted and centred" {
    const gpa = std.testing.allocator;
    const icon = try decode(gpa, &red_blue_png, 8);
    defer gpa.free(icon.pixels);
    try std.testing.expectEqual(@as(usize, 64), icon.pixels.len);
    // 2x1 fitted into 8x8 is 8x4, rows 2-5. Left half red, right half blue (bilinear blends
    // the two middle columns).
    try std.testing.expectEqual(@as(u32, 0), icon.pixels[0]);
    try std.testing.expectEqual(@as(u32, 0), icon.pixels[1 * 8 + 0]);
    try std.testing.expectEqual(@as(u32, 0xffff0000), icon.pixels[2 * 8 + 0]);
    try std.testing.expectEqual(@as(u32, 0xff0000ff), icon.pixels[5 * 8 + 7]);
    try std.testing.expectEqual(@as(u32, 0), icon.pixels[6 * 8 + 7]);
    const mid = icon.pixels[3 * 8 + 3];
    try std.testing.expect(mid >> 24 == 0xff and (mid >> 16) & 0xff > 0x80 and mid & 0xff > 0);
}

test "shrinking averages, keeps opaque pixels opaque and transparent ones clear" {
    // 4x4: left two columns opaque white, right two fully transparent (but "red" underneath).
    var rgba: [4 * 4 * 4]u8 = undefined;
    for (0..4) |y| for (0..4) |x| {
        const at = (y * 4 + x) * 4;
        if (x < 2) {
            @memcpy(rgba[at..][0..4], &[_]u8{ 255, 255, 255, 255 });
        } else @memcpy(rgba[at..][0..4], &[_]u8{ 255, 0, 0, 0 });
    };
    var out: [2 * 2]u32 = undefined;
    @memset(&out, 0);
    fit(&rgba, 4, 4, &out, 2);
    try std.testing.expectEqual(@as(u32, 0xffffffff), out[0]);
    // The transparent red doesn't bleed in: premultiplied it is nothing.
    try std.testing.expectEqual(@as(u32, 0), out[1]);
    @memset(&out, 0);
    var one: [1]u32 = .{0};
    fit(&rgba, 4, 4, &one, 1);
    // Half covered by white: alpha 128, colour 128 premultiplied (pure white straight).
    try std.testing.expectEqual(@as(u32, 0x80808080), one[0]);
}

test "an SVG renders at the exact size asked for" {
    const gpa = std.testing.allocator;
    const svg =
        \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">
        \\<rect width="10" height="5" fill="#ff0000"/><rect y="5" width="10" height="5" fill="#0000ff"/>
        \\</svg>
    ;
    for ([_]u32{ 20, 26, 52 }) |px| {
        const icon = try decode(gpa, svg, px);
        defer gpa.free(icon.pixels);
        try std.testing.expectEqual(@as(usize, px * px), icon.pixels.len);
        try std.testing.expectEqual(@as(u32, 0xffff0000), icon.pixels[0]);
        try std.testing.expectEqual(@as(u32, 0xffff0000), icon.pixels[(px / 2 - 1) * px + px - 1]);
        try std.testing.expectEqual(@as(u32, 0xff0000ff), icon.pixels[(px / 2) * px + 1]);
        try std.testing.expectEqual(@as(u32, 0xff0000ff), icon.pixels[px * px - 1]);
    }
    // No viewBox, only a size: a 20x10 shape is fitted and centred, with clear bands.
    const wide = "<svg xmlns='http://www.w3.org/2000/svg' width='20' height='10'><rect width='20' height='10' fill='#00ff00'/></svg>";
    const icon = try decode(gpa, wide, 20);
    defer gpa.free(icon.pixels);
    try std.testing.expectEqual(@as(u32, 0), icon.pixels[0]);
    try std.testing.expectEqual(@as(u32, 0xff00ff00), icon.pixels[10 * 20 + 10]);
    try std.testing.expectEqual(@as(u32, 0), icon.pixels[19 * 20 + 10]);
}

test "a gzip-compressed SVG (.svgz) renders too" {
    const gpa = std.testing.allocator;
    const svg = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 4 4'><rect width='4' height='4' fill='#ffffff'/></svg>";
    var out: std.Io.Writer.Allocating = try .initCapacity(gpa, 256);
    defer out.deinit();
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var c = try std.compress.flate.Compress.init(&out.writer, &window, .gzip, .default);
    try c.writer.writeAll(svg);
    try c.finish();
    const icon = try decode(gpa, out.written(), 16);
    defer gpa.free(icon.pixels);
    try std.testing.expectEqual(@as(u32, 0xffffffff), icon.pixels[8 * 16 + 8]);
}

test "broken, unknown and oversized files are errors, never a crash" {
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.BadImage, decode(gpa, "<svg this is not xml", 24));
    try std.testing.expectError(error.BadImage, decode(gpa, "\x89PNG\r\n\x1a\nnope", 24));
    try std.testing.expectError(error.Unsupported, decode(gpa, "/* XPM */\nstatic char *x[] = {};", 24));
    try std.testing.expectError(error.Unsupported, decode(gpa, "", 24));
    try std.testing.expectError(error.TooBig, decode(gpa, &red_blue_png, max_px + 1));
    // A valid PNG header claiming 100000 x 100000 pixels: refused before any allocation.
    var png: [33]u8 = undefined;
    @memcpy(png[0..8], "\x89PNG\r\n\x1a\n");
    std.mem.writeInt(u32, png[8..12], 13, .big);
    @memcpy(png[12..16], "IHDR");
    std.mem.writeInt(u32, png[16..20], 100000, .big);
    std.mem.writeInt(u32, png[20..24], 100000, .big);
    @memcpy(png[24..29], &[_]u8{ 8, 6, 0, 0, 0 });
    std.mem.writeInt(u32, png[29..33], std.hash.Crc32.hash(png[12..29]), .big);
    try std.testing.expectError(error.BadImage, decode(gpa, &png, 24));
}

test "blitting is premultiplied source-over and clips at the edges" {
    var px: [4 * 4]u32 = @splat(0xff000000);
    var c: draw.Canvas = .{ .pixels = &px, .width = 4, .height = 4, .mask = &.{}, .acc = &.{} };
    var pixels = [_]u32{ 0xffffffff, 0x80808080, 0, 0xff00ff00 };
    blit(&c, .{ .px = 2, .pixels = &pixels }, 3, -1);
    // Only the bottom-left source pixel (0) lands, at (3, 0): nothing drawn there.
    try std.testing.expectEqual(@as(u32, 0xff000000), px[3]);
    blit(&c, .{ .px = 2, .pixels = &pixels }, 0, 0);
    try std.testing.expectEqual(@as(u32, 0xffffffff), px[0]);
    // Half white over black: mid grey, opaque.
    try std.testing.expectEqual(@as(u32, 0xff808080), px[1]);
    try std.testing.expectEqual(@as(u32, 0xff00ff00), px[5]);
}

test "a notification's raw RGB image is fitted like a PNG" {
    const gpa = std.testing.allocator;
    // 2x1 RGB with a padded stride of 8.
    const data = [_]u8{ 255, 0, 0, 0, 0, 255, 9, 9 };
    const icon = try fromRaw(gpa, &data, 2, 1, 8, false, 4);
    defer gpa.free(icon.pixels);
    try std.testing.expectEqual(@as(u32, 0xffff0000), icon.pixels[1 * 4 + 0]);
    try std.testing.expectEqual(@as(u32, 0xff0000ff), icon.pixels[2 * 4 + 3]);
    try std.testing.expectError(error.BadImage, fromRaw(gpa, &data, 3, 1, 8, false, 4));
}

test "the cache finds, remembers misses and starts over with a new theme" {
    const gpa = std.testing.allocator;
    var s: Set = .init(gpa, .{ .dirs = &.{} }, "hicolor");
    defer s.deinit();
    try std.testing.expect(s.get("no-such-icon", 24) == null);
    try std.testing.expectEqual(@as(usize, 1), s.entries.items.len);
    try std.testing.expect(s.get("no-such-icon", 24) == null);
    try std.testing.expectEqual(@as(usize, 1), s.entries.items.len);
    const pixels = try gpa.alloc(u32, 4);
    @memset(pixels, 0xffffffff);
    try std.testing.expect(s.peek("note:1", 2) == null);
    s.remember("note:1", 2, .{ .px = 2, .pixels = pixels });
    try std.testing.expectEqual(@as(u32, 0xffffffff), s.get("note:1", 2).?.pixels[0]);
    try std.testing.expect(s.peek("note:1", 2).? != null);
    s.remember("note:2", 2, null);
    try std.testing.expect(s.peek("note:2", 2).? == null);
    try std.testing.expectEqual(@as(usize, 16), s.bytes());
    s.setTheme("Other");
    try std.testing.expectEqualStrings("Other", s.themeName());
    try std.testing.expectEqual(@as(usize, 0), s.entries.items.len);
    s.setTheme("");
    try std.testing.expectEqualStrings("hicolor", s.themeName());
}
