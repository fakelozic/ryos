//! GIF, every frame laid over the ones before it, ready to show.

const std = @import("std");
const decode_mod = @import("decode.zig");

const Error = decode_mod.Error;
const pages = decode_mod.pages;

const Reader = struct {
    data: []const u8,
    at: usize = 0,

    fn byte(r: *Reader) Error!u8 {
        if (r.at >= r.data.len) return error.Broken;
        defer r.at += 1;
        return r.data[r.at];
    }
    fn word(r: *Reader) Error!u16 {
        const lo = try r.byte();
        return @as(u16, try r.byte()) << 8 | lo;
    }
    fn take(r: *Reader, n: usize) Error![]const u8 {
        if (r.data.len - r.at < n) return error.Broken;
        defer r.at += n;
        return r.data[r.at..][0..n];
    }
    fn skipBlocks(r: *Reader) Error!void {
        while (true) {
            const n = try r.byte();
            if (n == 0) return;
            _ = try r.take(n);
        }
    }
};

pub fn decode(data: []const u8) Error!decode_mod.Picture {
    var r: Reader = .{ .data = data, .at = 6 };
    const width = try r.word();
    const height = try r.word();
    const packed_ = try r.byte();
    _ = try r.take(2);
    const global: []const u8 = if (packed_ & 0x80 != 0) try r.take(@as(usize, 3) << @intCast((packed_ & 7) + 1)) else &.{};

    const canvas = try decode_mod.blank(width, height);
    defer pages.free(canvas);
    @memset(canvas, 0);
    var film: decode_mod.Film = .init(width, height);
    errdefer film.deinit();

    var delay: u32 = 0;
    var clear: ?u8 = null;
    var dispose: u8 = 0;
    while (film.hasRoom()) {
        // A file cut off after some frames still shows those.
        const kind = r.byte() catch break;
        switch (kind) {
            0x21 => {
                const label = r.byte() catch break;
                if (label == 0xf9) {
                    const block = r.take(6) catch break;
                    dispose = (block[1] >> 2) & 7;
                    delay = (@as(u32, block[3]) << 8 | block[2]) * 10;
                    clear = if (block[1] & 1 != 0) block[4] else null;
                } else r.skipBlocks() catch break;
            },
            0x2c => {
                const before: ?[]u32 = if (dispose == 3) try pages.dupe(u32, canvas) else null;
                defer if (before) |b| pages.free(b);
                const box = drawFrame(&r, canvas, width, height, global, clear) catch |err| {
                    if (film.list.items.len == 0) return err;
                    break;
                };
                try film.add(try pages.dupe(u32, canvas), delay);
                switch (dispose) {
                    2 => for (box[1]..box[3]) |y| @memset(canvas[y * width ..][box[0]..box[2]], 0),
                    3 => @memcpy(canvas, before.?),
                    else => {},
                }
                delay = 0;
                clear = null;
                dispose = 0;
            },
            else => break,
        }
    }
    return film.finish();
}

/// Draws one frame; returns the part of the canvas it covers (x0, y0, x1, y1).
fn drawFrame(r: *Reader, canvas: []u32, cw: usize, ch: usize, global: []const u8, clear: ?u8) Error![4]usize {
    const x0 = try r.word();
    const y0 = try r.word();
    const w: usize = try r.word();
    const h: usize = try r.word();
    const bits = try r.byte();
    const table = if (bits & 0x80 != 0) try r.take(@as(usize, 3) << @intCast((bits & 7) + 1)) else global;
    const box = [4]usize{ @min(x0, cw), @min(y0, ch), @min(x0 + w, cw), @min(y0 + h, ch) };
    var lines: Lines = .{ .h = h, .interlaced = bits & 0x40 != 0 };

    const root = try r.byte();
    if (root < 2 or root > 11) return error.Broken;
    var lzw: Lzw = .init(@intCast(root));
    var x: usize = 0;
    var y = lines.next();
    var out: [4096]u8 = undefined;
    while (true) {
        const n = try r.byte();
        if (n == 0) break;
        for (try r.take(n)) |b| {
            lzw.feed(b);
            while (try lzw.next(&out)) |run| for (run) |index| {
                const row = y orelse break;
                const cx = x0 + x;
                const cy = y0 + row;
                if (cx < cw and cy < ch and (clear == null or index != clear.?)) {
                    const at = @as(usize, index) * 3;
                    if (at + 3 <= table.len) canvas[cy * cw + cx] = 0xff000000 | @as(u32, table[at]) << 16 | @as(u32, table[at + 1]) << 8 | table[at + 2];
                }
                x += 1;
                if (x >= w) {
                    x = 0;
                    y = lines.next();
                }
            };
        }
    }
    return box;
}

/// The order rows come in: top to bottom, or interlaced in four passes.
const Lines = struct {
    h: usize,
    interlaced: bool,
    pass: usize = 0,
    at: usize = 0,

    fn next(l: *Lines) ?usize {
        const first = [_]usize{ 0, 4, 2, 1 };
        const step = [_]usize{ 8, 8, 4, 2 };
        if (!l.interlaced) {
            defer l.at += 1;
            return if (l.at < l.h) l.at else null;
        }
        while (l.pass < 4) {
            const y = first[l.pass] + l.at * step[l.pass];
            if (y < l.h) {
                l.at += 1;
                return y;
            }
            l.pass += 1;
            l.at = 0;
        }
        return null;
    }
};

const Lzw = struct {
    root: u4,
    size: u5,
    hold: u32 = 0,
    held: u5 = 0,
    count: u16,
    last: ?u16 = null,
    done: bool = false,
    prefix: [4096]u16 = undefined,
    suffix: [4096]u8 = undefined,
    length: [4096]u16 = undefined,

    fn init(root: u4) Lzw {
        var z: Lzw = .{ .root = root, .size = @as(u5, root) + 1, .count = (@as(u16, 1) << root) + 2 };
        for (0..@as(usize, 1) << root) |i| {
            z.suffix[i] = @truncate(i);
            z.length[i] = 1;
        }
        return z;
    }

    fn feed(z: *Lzw, b: u8) void {
        // Bytes past the end marker mean nothing, and nobody takes them out again.
        if (z.done) return;
        z.hold |= @as(u32, b) << z.held;
        z.held += 8;
    }

    /// The next run of colour indexes, or null when it needs more bytes.
    fn next(z: *Lzw, out: *[4096]u8) Error!?[]const u8 {
        while (!z.done and z.held >= z.size) {
            const code: u16 = @intCast(z.hold & ((@as(u32, 1) << z.size) - 1));
            z.hold >>= z.size;
            z.held -= z.size;
            const reset = @as(u16, 1) << z.root;
            if (code == reset) {
                z.size = @as(u5, z.root) + 1;
                z.count = reset + 2;
                z.last = null;
                continue;
            }
            if (code == reset + 1) {
                z.done = true;
                return null;
            }
            const last = z.last orelse {
                if (code >= reset) return error.Broken;
                z.last = code;
                out[0] = z.suffix[code];
                return out[0..1];
            };
            if (code > z.count or (code == z.count and z.count == 4096)) return error.Broken;
            // A code not in the table yet is the last run plus its own first colour.
            const from = if (code < z.count) code else last;
            var len: usize = z.length[from];
            var at = from;
            var i = len;
            while (i > 0) {
                i -= 1;
                out[i] = z.suffix[at];
                at = z.prefix[at];
            }
            if (code == z.count) {
                out[len] = out[0];
                len += 1;
            }
            if (z.count < 4096) {
                z.prefix[z.count] = last;
                z.suffix[z.count] = out[0];
                z.length[z.count] = z.length[last] + 1;
                z.count += 1;
                if (z.count == @as(u16, 1) << @intCast(@min(z.size, 12)) and z.size < 12) z.size += 1;
            }
            z.last = code;
            return out[0..len];
        }
        return null;
    }
};

test "a 3 x 3 GIF, and the same bytes cut short anywhere" {
    // The 10 x 10 sample from the GIF format's usual walkthrough: red, blue and white boxes.
    const sample = [_]u8{
        0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x0a, 0x00, 0x0a, 0x00, 0x91, 0x00, 0x00, 0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0x00, 0xff, 0x00, 0x00, 0x00,
        0x21, 0xf9, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x2c, 0x00, 0x00, 0x00, 0x00, 0x0a, 0x00, 0x0a, 0x00, 0x00, 0x02, 0x16, 0x8c, 0x2d, 0x99, 0x87, 0x2a,
        0x1c, 0xdc, 0x33, 0xa0, 0x02, 0x75, 0xec, 0x95, 0xfa, 0xa8, 0xde, 0x60, 0x8c, 0x04, 0x91, 0x4c, 0x01, 0x00, 0x3b,
    };
    var p = try decode(&sample);
    defer p.deinit();
    try std.testing.expectEqual(10, p.width);
    const px = p.frames[0].pixels;
    try std.testing.expectEqual(0xffff0000, px[0]);
    try std.testing.expectEqual(0xff0000ff, px[9]);
    try std.testing.expectEqual(0xffffffff, px[4 * 10 + 4]);
    try std.testing.expectEqual(0xffff0000, px[99]);
    try std.testing.expect(p.solid and p.frames.len == 1 and p.frames[0].delay == 0);
    for (6..sample.len) |n| if (decode(sample[0..n])) |q| {
        var cut = q;
        cut.deinit();
    } else |_| {};
}

test "fuzz: damaged GIFs never crash" {
    var seed = std.Random.DefaultPrng.init(7);
    const rnd = seed.random();
    var buf: [200]u8 = undefined;
    for (0..20_000) |_| {
        rnd.bytes(&buf);
        @memcpy(buf[0..6], "GIF89a");
        buf[6] &= 31;
        buf[7] = 0;
        buf[8] &= 31;
        buf[9] = 0;
        buf[10] &= 0x81;
        const n = 13 + (if (buf[10] & 0x80 != 0) @as(usize, 3) << @intCast((buf[10] & 7) + 1) else 0);
        buf[n] = 0x2c;
        for ([_]usize{ 2, 4, 6, 8 }) |o| buf[n + o] = 0;
        buf[n + 9] &= 0x40;
        buf[n + 10] = 2 + buf[n + 10] % 7;
        if (decode(&buf)) |q| {
            var p = q;
            p.deinit();
        } else |_| {}
    }
}
