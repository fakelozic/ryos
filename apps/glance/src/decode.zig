//! Files into pixels: PNG, JPEG and WebP through the system's own libraries (loaded only when a
//! file needs one), GIF through gif.zig. Every picture ends up as premultiplied 0xAARRGGBB.

const std = @import("std");
const zui = @import("zui");
const gif = @import("gif.zig");
const exif = @import("exif.zig");

const sys = zui.os.sys;
const load = zui.os.load;

/// Pixels come straight from the kernel and go straight back: no heap that keeps them.
pub const pages = std.heap.page_allocator;

pub const Error = error{ Unreadable, Unsupported, Broken, TooBig, NoDecoder, OutOfMemory };

/// The most pixels one picture may have (a 200-megapixel photo fits).
pub const max_pixels: u64 = 220_000_000;
/// What this thread's current picture may have.
threadlocal var room: u64 = max_pixels;
/// The longest side it is wanted at, for `small`; 0 for all there is.
threadlocal var wanted: u32 = 0;
/// The most all frames of an animation may hold, in pixels; past it only the first ones play.
pub const max_animation: u64 = 100_000_000;

pub const Frame = struct {
    pixels: []u32,
    /// How long it stays, in ms. 0 for a still picture.
    delay: u32 = 0,
};

pub const Picture = struct {
    width: u32,
    height: u32,
    frames: []Frame,
    /// No pixel is see-through: rows can be copied instead of blended.
    solid: bool,

    pub fn deinit(p: *Picture) void {
        for (p.frames) |f| pages.free(f.pixels);
        pages.free(p.frames);
        p.* = undefined;
    }

    /// One still picture that owns `pixels`.
    fn still(pixels: []u32, width: u32, height: u32) Error!Picture {
        const frames = try pages.alloc(Frame, 1);
        frames[0] = .{ .pixels = pixels };
        return .{ .width = width, .height = height, .frames = frames, .solid = allSolid(pixels) };
    }

    /// Turns the picture a quarter clockwise.
    pub fn turn(p: *Picture) Error!void {
        for (p.frames) |*f| {
            const to = try pages.alloc(u32, f.pixels.len);
            quarter(to, f.pixels, p.width, p.height);
            pages.free(f.pixels);
            f.pixels = to;
        }
        std.mem.swap(u32, &p.width, &p.height);
    }
};

/// The endings the viewer looks for in a folder.
pub const endings = [_][]const u8{ ".png", ".jpg", ".jpeg", ".jpe", ".webp", ".gif" };

pub fn known(name: []const u8) bool {
    for (endings) |e| if (name.len > e.len and std.ascii.endsWithIgnoreCase(name, e)) return true;
    return false;
}

/// What other programs call this kind of picture.
pub fn kindOf(name: []const u8) []const u8 {
    for (endings, [_][]const u8{ "image/png", "image/jpeg", "image/jpeg", "image/jpeg", "image/webp", "image/gif" }) |e, k| if (std.ascii.endsWithIgnoreCase(name, e)) return k;
    return "application/octet-stream";
}

/// Reads and decodes the file. What it is comes from its first bytes, not its name.
pub fn open(path: [*:0]const u8, limit: u64) Error!Picture {
    const fd = sys.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true, .NONBLOCK = true }, 0) catch return error.Unreadable;
    defer sys.close(fd);
    const data = try slurp(fd);
    defer pages.free(data);
    room = limit;
    return decode(data);
}

pub fn decode(data: []const u8) Error!Picture {
    return switch (Format.of(data) orelse return error.Unsupported) {
        .png => png(data),
        .jpeg => jpeg(data),
        .gif => gif.decode(data),
        .webp => webp(data),
    };
}

/// Decodes a picture that will be shown at most `side` pixels long, with less work: a JPEG is read
/// at a half, a quarter or an eighth where that is still enough, and an animation is its first
/// frame. What comes back may be bigger than `side`.
pub fn small(data: []const u8, side: u32, limit: u64) Error!Picture {
    room = limit;
    wanted = side;
    defer {
        room = max_pixels;
        wanted = 0;
    }
    return decode(data);
}

pub const Format = enum {
    png,
    jpeg,
    gif,
    webp,

    /// What the first bytes of a file say it is.
    pub fn of(data: []const u8) ?Format {
        const starts = std.mem.startsWith;
        if (starts(u8, data, "\x89PNG\r\n\x1a\n")) return .png;
        if (starts(u8, data, "\xff\xd8\xff")) return .jpeg;
        if (starts(u8, data, "GIF8")) return .gif;
        if (data.len > 12 and starts(u8, data, "RIFF") and std.mem.eql(u8, data[8..12], "WEBP")) return .webp;
        return null;
    }
};

/// All of an open file, in memory of its own.
pub fn slurp(fd: sys.fd_t) Error![]u8 {
    const st = sys.fstat(fd) catch return error.Unreadable;
    if (st.kind != .file or st.size == 0) return error.Unreadable;
    if (st.size > 1 << 30) return error.TooBig;
    const data = try pages.alloc(u8, @intCast(st.size));
    errdefer pages.free(data);
    var got: usize = 0;
    while (got < data.len) {
        const n = sys.read(fd, data[got..]) catch return error.Unreadable;
        if (n == 0) break;
        got += n;
    }
    // Shorter than it said: the rest stays zero, which every decoder reads as a cut-off file.
    return data;
}

pub fn blank(width: u64, height: u64) Error![]u32 {
    if (width == 0 or height == 0) return error.Broken;
    if (width > 1 << 17 or height > 1 << 17 or width * height > room) return error.TooBig;
    return pages.alloc(u32, @intCast(width * height));
}

pub fn allSolid(pixels: []const u32) bool {
    var i: usize = 0;
    while (i < pixels.len) {
        const end = @min(i + 4096, pixels.len);
        var all: u32 = 0xff000000;
        for (pixels[i..end]) |p| all &= p;
        if (all != 0xff000000) return false;
        i = end;
    }
    return true;
}

/// Straight alpha to premultiplied, rounded.
pub fn premultiply(pixels: []u32) void {
    for (pixels) |*p| {
        const a = p.* >> 24;
        if (a == 255) continue;
        var rb = (p.* & 0x00ff00ff) * a + 0x00800080;
        rb = ((rb + ((rb >> 8) & 0x00ff00ff)) >> 8) & 0x00ff00ff;
        var g = ((p.* >> 8) & 0xff) * a + 0x80;
        g = ((g + (g >> 8)) >> 8) & 0xff;
        p.* = (a << 24) | rb | (g << 8);
    }
}

/// A quarter turn clockwise, in blocks so a big photo stays inside the cache.
fn quarter(to: []u32, from: []const u32, w: usize, h: usize) void {
    const block = 32;
    var by: usize = 0;
    while (by < h) : (by += block) {
        var bx: usize = 0;
        while (bx < w) : (bx += block) {
            for (by..@min(by + block, h)) |y| for (bx..@min(bx + block, w)) |x| {
                to[x * h + (h - 1 - y)] = from[y * w + x];
            };
        }
    }
}

fn mirror(pixels: []u32, w: usize) void {
    var rows = std.mem.window(u32, pixels, w, w);
    var y: usize = 0;
    while (rows.next()) |_| : (y += 1) std.mem.reverse(u32, pixels[y * w ..][0..w]);
}

// ── PNG: libpng's simplified API ──

const PngImage = extern struct {
    @"opaque": ?*anyopaque = null,
    version: u32 = 1,
    width: u32 = 0,
    height: u32 = 0,
    format: u32 = 0,
    flags: u32 = 0,
    colormap_entries: u32 = 0,
    warning_or_error: u32 = 0,
    message: [64]u8 = @splat(0),
};

const png_lib = load.Library(struct {
    png_image_begin_read_from_memory: *const fn (*PngImage, [*]const u8, usize) callconv(.c) c_int,
    png_image_finish_read: *const fn (*PngImage, ?*const anyopaque, [*]u32, i32, ?*anyopaque) callconv(.c) c_int,
    png_image_free: *const fn (*PngImage) callconv(.c) void,
}, "libpng16.so.16");

fn png(data: []const u8) Error!Picture {
    const lib = png_lib.get() catch return error.NoDecoder;
    var img: PngImage = .{};
    defer lib.png_image_free(&img);
    if (lib.png_image_begin_read_from_memory(&img, data.ptr, data.len) == 0) return error.Broken;
    // PNG_FORMAT_BGRA: alpha, colour, blue first. Little-endian, that is 0xAARRGGBB.
    img.format = 0x01 | 0x02 | 0x10;
    const pixels = try blank(img.width, img.height);
    errdefer pages.free(pixels);
    const w = img.width;
    const h = img.height;
    if (lib.png_image_finish_read(&img, null, pixels.ptr, 0, null) == 0) return error.Broken;
    const picture = try Picture.still(pixels, w, h);
    if (!picture.solid) premultiply(picture.frames[0].pixels);
    return picture;
}

// ── JPEG: libjpeg-turbo's TurboJPEG API ──

const jpeg_lib = load.Library(struct {
    tjInitDecompress: *const fn () callconv(.c) ?*anyopaque,
    tjDecompressHeader3: *const fn (*anyopaque, [*]const u8, c_ulong, *c_int, *c_int, *c_int, *c_int) callconv(.c) c_int,
    tjDecompress2: *const fn (*anyopaque, [*]const u8, c_ulong, [*]u32, c_int, c_int, c_int, c_int, c_int) callconv(.c) c_int,
    tjGetErrorCode: *const fn (*anyopaque) callconv(.c) c_int,
    tjDestroy: *const fn (*anyopaque) callconv(.c) c_int,
}, "libturbojpeg.so.0");

fn jpeg(data: []const u8) Error!Picture {
    const lib = jpeg_lib.get() catch return error.NoDecoder;
    const tj = lib.tjInitDecompress() orelse return error.OutOfMemory;
    defer _ = lib.tjDestroy(tj);
    var w: c_int = 0;
    var h: c_int = 0;
    var sub: c_int = 0;
    var space: c_int = 0;
    if (lib.tjDecompressHeader3(tj, data.ptr, data.len, &w, &h, &sub, &space) != 0 or w <= 0 or h <= 0) return error.Broken;
    // The library can leave detail out as it reads, which is several times faster.
    var by: c_int = 1;
    while (wanted > 0 and by < 8 and @divFloor(@max(w, h), by * 2) >= wanted) by *= 2;
    w = @divCeil(w, by);
    h = @divCeil(h, by);
    const pixels = try blank(@intCast(w), @intCast(h));
    errdefer pages.free(pixels);
    const bgra = 8;
    const cmyk = 11;
    // Made for printing: the library hands those over as they are.
    const print = space == 3 or space == 4;
    // A warning (a cut-off photo) still gives the part that is there; only a fatal error doesn't.
    if (lib.tjDecompress2(tj, data.ptr, data.len, pixels.ptr, w, 0, h, if (print) cmyk else bgra, 0) != 0 and lib.tjGetErrorCode(tj) != 0) return error.Broken;
    if (print) for (pixels) |*p| {
        // Stored inverted, as Adobe started it and everyone does: 255 is no ink.
        const c: [4]u8 = @bitCast(p.*);
        const r = zui.draw.color.mul255(c[0], c[3]);
        const g = zui.draw.color.mul255(c[1], c[3]);
        const b = zui.draw.color.mul255(c[2], c[3]);
        p.* = 0xff000000 | @as(u32, r) << 16 | @as(u32, g) << 8 | b;
    };
    const way = exif.orientation(data);
    if (way == 2 or way == 4 or way == 5 or way == 7) mirror(pixels, @intCast(w));
    var picture = try Picture.still(pixels, @intCast(w), @intCast(h));
    const turns: u32 = switch (way) {
        3, 4 => 2,
        6, 7 => 1,
        5, 8 => 3,
        else => 0,
    };
    for (0..turns) |_| try picture.turn();
    return picture;
}

// ── WebP: libwebpdemux, which plays animations and reads stills the same way ──

const WebpData = extern struct { bytes: [*]const u8, size: usize };
const WebpOptions = extern struct { color_mode: c_int, use_threads: c_int, padding: [7]u32 = @splat(0) };
const WebpInfo = extern struct { width: u32 = 0, height: u32 = 0, loops: u32 = 0, background: u32 = 0, frames: u32 = 0, pad: [4]u32 = @splat(0) };

const webp_lib = load.Library(struct {
    WebPAnimDecoderNewInternal: *const fn (*const WebpData, *const WebpOptions, c_int) callconv(.c) ?*anyopaque,
    WebPAnimDecoderGetInfo: *const fn (*const anyopaque, *WebpInfo) callconv(.c) c_int,
    WebPAnimDecoderGetNext: *const fn (*anyopaque, *[*]const u32, *c_int) callconv(.c) c_int,
    WebPAnimDecoderDelete: *const fn (*anyopaque) callconv(.c) void,
}, "libwebpdemux.so.2");

fn webp(data: []const u8) Error!Picture {
    const lib = webp_lib.get() catch return error.NoDecoder;
    const premultiplied_bgra = 8; // MODE_bgrA
    const abi = 0x0107; // WEBP_DEMUX_ABI_VERSION; only its major byte has to match
    const dec = lib.WebPAnimDecoderNewInternal(&.{ .bytes = data.ptr, .size = data.len }, &.{ .color_mode = premultiplied_bgra, .use_threads = 1 }, abi) orelse return error.Broken;
    defer lib.WebPAnimDecoderDelete(dec);
    var info: WebpInfo = .{};
    if (lib.WebPAnimDecoderGetInfo(dec, &info) == 0) return error.Broken;
    var film: Film = .init(info.width, info.height);
    errdefer film.deinit();
    var before: c_int = 0;
    var buf: [*]const u32 = undefined;
    var at: c_int = 0;
    while (film.hasRoom() and lib.WebPAnimDecoderGetNext(dec, &buf, &at) != 0) {
        const pixels = try blank(info.width, info.height);
        @memcpy(pixels, buf[0..pixels.len]);
        try film.add(pixels, @intCast(@max(at - before, 0)));
        before = at;
        if (info.frames <= 1) break;
    }
    return film.finish();
}

/// Frames as they are decoded, for animations.
pub const Film = struct {
    width: u32,
    height: u32,
    list: std.ArrayList(Frame) = .empty,
    solid: bool = true,

    pub fn init(width: u32, height: u32) Film {
        return .{ .width = width, .height = height };
    }

    pub fn deinit(f: *Film) void {
        for (f.list.items) |frame| pages.free(frame.pixels);
        f.list.deinit(pages);
    }

    pub fn hasRoom(f: *const Film) bool {
        const each = @as(u64, f.width) * f.height;
        return f.list.items.len == 0 or (wanted == 0 and (f.list.items.len + 1) * each <= max_animation);
    }

    /// Takes `pixels`, also when it fails.
    pub fn add(f: *Film, pixels: []u32, delay: u32) Error!void {
        // As browsers do: a delay too short to be meant is 100 ms.
        const ms = if (delay <= 10) 100 else delay;
        f.list.append(pages, .{ .pixels = pixels, .delay = ms }) catch {
            pages.free(pixels);
            return error.OutOfMemory;
        };
        f.solid = f.solid and allSolid(pixels);
    }

    pub fn finish(f: *Film) Error!Picture {
        if (f.list.items.len == 0) return error.Broken;
        if (f.list.items.len == 1) f.list.items[0].delay = 0;
        return .{ .width = f.width, .height = f.height, .frames = try f.list.toOwnedSlice(pages), .solid = f.solid };
    }
};

test "a quarter turn, four times, is where it started" {
    const from = [_]u32{ 1, 2, 3, 4, 5, 6 };
    var a: [6]u32 = undefined;
    quarter(&a, &from, 3, 2);
    try std.testing.expectEqualSlices(u32, &.{ 4, 1, 5, 2, 6, 3 }, &a);
    var b: [6]u32 = undefined;
    quarter(&b, &a, 2, 3);
    quarter(&a, &b, 3, 2);
    quarter(&b, &a, 2, 3);
    try std.testing.expectEqualSlices(u32, &from, &b);
}

test "premultiply matches the rounded division for every colour and alpha" {
    for (0..256) |a| for (0..256) |c| {
        var p = [_]u32{@intCast((a << 24) | (c << 16) | (c << 8) | c)};
        premultiply(&p);
        const want: u32 = @intCast((c * a * 2 + 255) / 510);
        const got = [3]u32{ (p[0] >> 16) & 255, (p[0] >> 8) & 255, p[0] & 255 };
        for (got) |g| try std.testing.expectEqual(want, g);
    };
}

test "rubbish is an error, never a crash" {
    for ([_][]const u8{ "", "hello", "\x89PNG\r\n\x1a\nnope", "\xff\xd8\xff\xe0nope", "GIF89a", "GIF89a\xff\xff\xff\xff\xf7", "RIFF\x00\x00\x00\x00WEBPVP8 nope" }) |data| {
        if (decode(data)) |p| {
            var q = p;
            q.deinit();
            return error.TestUnexpectedResult;
        } else |_| {}
    }
}

test "a real PNG, JPEG and WebP decode through the system's libraries" {
    // 8×6, red at the top fading to blue. Skipped, not passed, when a library is missing.
    const files = [_][]const u8{ @embedFile("testdata/small.png"), @embedFile("testdata/small.jpg"), @embedFile("testdata/small.webp") };
    var missing = false;
    for (files) |data| {
        var p = decode(data) catch |err| switch (err) {
            error.NoDecoder => {
                missing = true;
                continue;
            },
            else => return err,
        };
        defer p.deinit();
        try std.testing.expect(p.width == 8 and p.height == 6 and p.frames.len == 1 and p.solid);
        const top = p.frames[0].pixels[0];
        const bottom = p.frames[0].pixels[8 * 5];
        try std.testing.expect(top >> 16 & 0xff > 200 and top & 0xff < 60);
        try std.testing.expect(bottom & 0xff > 200 and bottom >> 16 & 0xff < 60);
    }
    if (missing) return error.SkipZigTest;
}

test "a JPEG is read smaller when little of it is wanted, and an animation is one frame" {
    // 640×400, saved with Exif orientation 6: it stands on its side.
    const photo = @embedFile("testdata/turned.jpg");
    const cases = [_][3]u32{ .{ 1000, 400, 640 }, .{ 321, 400, 640 }, .{ 320, 200, 320 }, .{ 100, 100, 160 }, .{ 10, 50, 80 } };
    for (cases) |c| {
        var p = small(photo, c[0], max_pixels) catch |err| return if (err == error.NoDecoder) error.SkipZigTest else err;
        defer p.deinit();
        try std.testing.expectEqual(c[1], p.width);
        try std.testing.expectEqual(c[2], p.height);
        // Its left half was red as it lay: standing, that is the top.
        const top = p.frames[0].pixels[p.width / 2];
        const bottom = p.frames[0].pixels[p.frames[0].pixels.len - p.width / 2];
        try std.testing.expect(top >> 16 & 0xff > 200 and top & 0xff < 60);
        try std.testing.expect(bottom & 0xff > 200 and bottom >> 16 & 0xff < 60);
    }
    try std.testing.expectError(error.TooBig, small(photo, 1000, 640 * 400 - 1));
    // Afterwards everything is read whole again.
    var all = try decode(photo);
    defer all.deinit();
    try std.testing.expectEqual(640, all.height);

    const film = @embedFile("testdata/two.gif");
    var one = try small(film, 100, max_pixels);
    defer one.deinit();
    var two = try decode(film);
    defer two.deinit();
    try std.testing.expect(one.frames.len == 1 and one.frames[0].delay == 0 and two.frames.len == 2);
}

test "names" {
    try std.testing.expect(known("a.PNG") and known("b.jpeg") and !known(".png") and !known("c.txt") and !known("png"));
}
