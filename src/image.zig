//! Images from files (JPEG, PNG) through src/c/image.c, and painting them into a canvas.

const std = @import("std");
const sys = @import("sys.zig");
const draw = @import("draw.zig");
const linux = sys.linux;

extern fn ryos_jpeg_decode(data: [*]const u8, len: usize, min_w: u32, min_h: u32, out: *?[*]u8, w: *u32, h: *u32) c_int;
extern fn ryos_png_decode(data: [*]const u8, len: usize, max_side: u32, out: *?[*]u8, w: *u32, h: *u32) c_int;
extern fn ryos_image_free(pixels: ?[*]u8) void;

/// Decoded RGBA, straight alpha, rows packed. Free with `deinit`.
pub const Image = struct {
    rgba: [*]u8,
    width: u32,
    height: u32,

    pub fn deinit(img: *Image) void {
        ryos_image_free(img.rgba);
    }

    fn pixel(img: *const Image, x: u32, y: u32) [4]f32 {
        const at = (@as(usize, y) * img.width + x) * 4;
        return .{
            @floatFromInt(img.rgba[at]),     @floatFromInt(img.rgba[at + 1]),
            @floatFromInt(img.rgba[at + 2]), @floatFromInt(img.rgba[at + 3]),
        };
    }
};

pub const Error = error{ Unreadable, Unsupported, BadImage, TooBig };

const max_file = 64 * 1024 * 1024;

/// Reads and decodes `path`. JPEGs are decoded at a smaller size when that still covers
/// `want_w` x `want_h` (0 = full size).
pub fn load(path: [*:0]const u8, want_w: u32, want_h: u32) Error!Image {
    const fd = sys.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0) catch return error.Unreadable;
    defer sys.close(fd);
    const st = sys.fstat(fd) catch return error.Unreadable;
    if (st.kind != .file) return error.Unreadable;
    if (st.size > max_file) return error.TooBig;
    const size: usize = @intCast(st.size);
    const data = std.heap.page_allocator.alloc(u8, size) catch return error.TooBig;
    defer std.heap.page_allocator.free(data);
    var got: usize = 0;
    while (got < size) {
        const n = sys.read(fd, data[got..]) catch return error.Unreadable;
        if (n == 0) break;
        got += n;
    }
    return decode(data[0..got], want_w, want_h);
}

pub fn decode(data: []const u8, want_w: u32, want_h: u32) Error!Image {
    var out: ?[*]u8 = null;
    var w: u32 = 0;
    var h: u32 = 0;
    const ok = if (std.mem.startsWith(u8, data, "\xff\xd8\xff"))
        ryos_jpeg_decode(data.ptr, data.len, want_w, want_h, &out, &w, &h)
    else if (std.mem.startsWith(u8, data, "\x89PNG\r\n\x1a\n"))
        ryos_png_decode(data.ptr, data.len, 16384, &out, &w, &h)
    else
        return error.Unsupported;
    if (ok == 0 or out == null) return error.BadImage;
    return .{ .rgba = out.?, .width = w, .height = h };
}

/// Decodes a PNG, refusing one wider or taller than `max_side` before decoding it.
pub fn decodePng(data: []const u8, max_side: u32) Error!Image {
    if (!std.mem.startsWith(u8, data, "\x89PNG\r\n\x1a\n")) return error.Unsupported;
    var out: ?[*]u8 = null;
    var w: u32 = 0;
    var h: u32 = 0;
    if (ryos_png_decode(data.ptr, data.len, max_side, &out, &w, &h) == 0 or out == null) return error.BadImage;
    return .{ .rgba = out.?, .width = w, .height = h };
}

/// Paints `img` over the whole canvas the way CSS `background-size: cover` does: scaled to
/// fill, centred, the overflow cut off. Bilinear, so a smaller decode still looks smooth.
pub fn cover(canvas: *draw.Canvas, img: *const Image) void {
    const cw: f32 = @floatFromInt(canvas.width);
    const ch: f32 = @floatFromInt(canvas.height);
    const iw: f32 = @floatFromInt(img.width);
    const ih: f32 = @floatFromInt(img.height);
    const scale = @max(cw / iw, ch / ih);
    const off_x = (iw - cw / scale) / 2;
    const off_y = (ih - ch / scale) / 2;
    for (0..canvas.height) |y| {
        const sy = std.math.clamp(off_y + (@as(f32, @floatFromInt(y)) + 0.5) / scale - 0.5, 0, ih - 1);
        const y0: u32 = @intFromFloat(@floor(sy));
        const y1 = @min(y0 + 1, img.height - 1);
        const fy = sy - @floor(sy);
        for (0..canvas.width) |x| {
            const sx = std.math.clamp(off_x + (@as(f32, @floatFromInt(x)) + 0.5) / scale - 0.5, 0, iw - 1);
            const x0: u32 = @intFromFloat(@floor(sx));
            const x1 = @min(x0 + 1, img.width - 1);
            const fx = sx - @floor(sx);
            const a = img.pixel(x0, y0);
            const b = img.pixel(x1, y0);
            const c = img.pixel(x0, y1);
            const d = img.pixel(x1, y1);
            var px: [4]f32 = undefined;
            for (0..4) |i| {
                const top = a[i] + (b[i] - a[i]) * fx;
                const bottom = c[i] + (d[i] - c[i]) * fx;
                px[i] = top + (bottom - top) * fy;
            }
            const alpha = px[3] / 255;
            canvas.pixels[y * canvas.width + x] = (byte(px[3]) << 24) | (byte(px[0] * alpha) << 16) | (byte(px[1] * alpha) << 8) | byte(px[2] * alpha);
        }
    }
}

fn byte(v: f32) u32 {
    return @intFromFloat(std.math.clamp(@round(v), 0, 255));
}

test "a broken JPEG is an error, not an exit" {
    // The JPEG start-of-image marker and then garbage: libjpeg calls error_exit.
    try std.testing.expectError(error.BadImage, decode("\xff\xd8\xff\xe0garbage that is not a jpeg at all", 0, 0));
    try std.testing.expectError(error.BadImage, decode("\x89PNG\r\n\x1a\nnope", 0, 0));
    try std.testing.expectError(error.Unsupported, decode("GIF89a", 0, 0));
}

test "a tiny PNG decodes and covers a canvas" {
    // 2x1 RGBA PNG: one opaque red pixel, one opaque blue pixel.
    const png = [_]u8{
        0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0xf4, 0x22, 0x7f,
        0x8a, 0x00, 0x00, 0x00, 0x0e, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9c, 0x63, 0xf8, 0xcf, 0xc0, 0x00,
        0x42, 0xff, 0x01, 0x0f, 0xf9, 0x03, 0xfd, 0x85, 0x11, 0x99, 0x76, 0x00, 0x00, 0x00, 0x00, 0x49,
        0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
    };
    var img = try decode(&png, 0, 0);
    defer img.deinit();
    try std.testing.expectEqual(@as(u32, 2), img.width);
    try std.testing.expectEqual(@as(u32, 1), img.height);
    var px: [4]u32 = undefined;
    var c: draw.Canvas = .{ .pixels = &px, .width = 4, .height = 1, .mask = &.{}, .acc = &.{} };
    cover(&c, &img);
    try std.testing.expectEqual(@as(u32, 0xffff0000), px[0]);
    try std.testing.expectEqual(@as(u32, 0xff0000ff), px[3]);
}
