//! Writes a picture of the screen as a PNG, quickly: in strips, each by a thread of its own. Together they
//! are one picture like any other. A picture that isn't see-through anywhere is kept without that.
//!
//! A copy of ryokenstein's `ryo-cage/parts/pictures/write.zig`. AFTER ZUI 0.5.0: it belongs into zui, for both.

const std = @import("std");
const flate = std.compress.flate;
const Allocator = std.mem.Allocator;
const Adler = std.hash.Adler32;

/// More threads make it hardly faster, and each needs memory.
const most_strips = 6;
/// A strip isn't smaller than this, in bytes of the picture.
const least = 512 << 10;

pub const signature = "\x89PNG\r\n\x1a\n";

const Strip = struct {
    rgba: []const u8,
    /// The row above it. Empty: it is the first one.
    above: []const u8,
    /// Bytes of a row, as they come and as they are written.
    row: usize,
    solid: bool,
    first: bool,
    last: bool,
    room: Allocator,
    out: std.Io.Writer.Allocating,
    adler: u32 = 1,
    len: usize = 0,
    crc: u32 = 0,
    failed: bool = false,

    fn run(s: *Strip) void {
        s.pack() catch {
            s.failed = true;
        };
    }
    fn pack(s: *Strip) !void {
        const w = &s.out.writer;
        // The head of the whole stream.
        if (s.first) try w.writeAll("\x78\x01");
        const window = try s.room.alloc(u8, flate.max_window_len);
        defer s.room.free(window);
        const many = if (s.solid) s.row / 4 * 3 else s.row;
        const bytes: usize = if (s.solid) 3 else 4;
        // The row and the one above it as they are written, and two more ways to say it.
        const rows = try s.room.alloc(u8, (many + 1) * 4);
        defer s.room.free(rows);
        var now = rows[0 .. many + 1];
        var before = rows[many + 1 ..][0 .. many + 1];
        const across = rows[(many + 1) * 2 ..][0 .. many + 1];
        const down = rows[(many + 1) * 3 ..][0 .. many + 1];
        across[0] = 1;
        down[0] = 2;
        s.take(s.above, before[1..]);
        var c: flate.Compress = try .init(w, window, .raw, .level_1);
        var i: usize = 0;
        while (i < s.rgba.len) : (i += s.row) {
            s.take(s.rgba[i..][0..s.row], now[1..]);
            now[0] = 0;
            left(now[1..], across[1..], bytes);
            up(now[1..], before[1..], down[1..]);
            const line = best(&.{ down, across, now });
            s.adler = Adler.permute(s.adler, line);
            s.len += line.len;
            try c.writer.writeAll(line);
            std.mem.swap([]u8, &now, &before);
        }
        if (s.last) try c.finish() else try c.writer.flush();
        s.crc = chunk("IDAT", s.out.written());
    }
    fn take(s: *const Strip, from: []const u8, to: []u8) void {
        if (from.len == 0) return @memset(to, 0);
        if (!s.solid) return @memcpy(to, from);
        for (0..from.len / 4) |i| to[i * 3 ..][0..3].* = from[i * 4 ..][0..3].*;
    }
};

/// So many bytes at a time. Zig 0.17 doesn't do that to a plain loop by itself.
const many_at_once = std.simd.suggestVectorLength(u8) orelse 16;
const Bytes = @Vector(many_at_once, u8);

/// Each byte without the one before it.
fn left(row: []const u8, out: []u8, by: usize) void {
    @memcpy(out[0..by], row[0..by]);
    up(row[by..], row[0 .. row.len - by], out[by..]);
}
/// Each byte without the one above it.
fn up(row: []const u8, above: []const u8, out: []u8) void {
    var i: usize = 0;
    while (i + many_at_once <= row.len) : (i += many_at_once) out[i..][0..many_at_once].* = @as(Bytes, row[i..][0..many_at_once].*) -% @as(Bytes, above[i..][0..many_at_once].*);
    for (out[i..], row[i..], above[i..]) |*o, x, b| o.* = x -% b;
}
/// The one with the smallest numbers, the first of several.
fn best(lines: []const []const u8) []const u8 {
    var least_sum: u64 = std.math.maxInt(u64);
    var at: usize = 0;
    for (lines, 0..) |line, i| {
        const row = line[1..];
        var sum: u64 = 0;
        var k: usize = 0;
        while (k + many_at_once <= row.len) : (k += many_at_once) {
            const v: @Vector(many_at_once, i8) = @bitCast(row[k..][0..many_at_once].*);
            sum += @reduce(.Add, @as(@Vector(many_at_once, u16), @abs(v)));
        }
        for (row[k..]) |b| sum += @abs(@as(i8, @bitCast(b)));
        if (sum < least_sum) {
            least_sum = sum;
            at = i;
        }
    }
    return lines[at];
}

fn chunk(kind: *const [4]u8, bytes: []const u8) u32 {
    var c: std.hash.Crc32 = .init();
    c.update(kind);
    c.update(bytes);
    return c.final();
}

/// The sum of two pieces, one behind the other, from the sums of both.
fn join(a: u32, b: u32, len: usize) u32 {
    const base = 65521;
    const rest: u64 = len % base;
    const a1: u64 = a & 0xffff;
    const one = (a1 + (b & 0xffff) + base - 1) % base;
    const two = (rest * a1 + (a >> 16) + (b >> 16) + base - rest) % base;
    return @intCast(two << 16 | one);
}

/// `rgba`: straight, the first row at the top. `solid`: nothing in it is see-through. The bytes are from
/// `gpa`; what is needed for a moment is from `room`, which more than one thread uses.
pub fn encode(gpa: Allocator, room: Allocator, w: u32, h: u32, rgba: []const u8, solid: bool) error{OutOfMemory}![]u8 {
    const row = @as(usize, w) * 4;
    std.debug.assert(w > 0 and h > 0 and rgba.len == row * h);
    const cpus = std.Thread.getCpuCount() catch 1;
    const count = std.math.clamp(rgba.len / least, 1, @min(most_strips, @min(h, cpus)));
    var strips: [most_strips]Strip = undefined;
    var made: usize = 0;
    defer for (strips[0..made]) |*s| s.out.deinit();
    for (strips[0..count], 0..) |*s, i| {
        const from = h * i / count;
        const to = h * (i + 1) / count;
        s.* = .{
            .rgba = rgba[from * row .. to * row],
            .above = if (from == 0) &.{} else rgba[(from - 1) * row .. from * row],
            .row = row,
            .solid = solid,
            .first = i == 0,
            .last = i + 1 == count,
            .room = room,
            .out = try .initCapacity(room, @max(4096, (to - from) * row / 8)),
        };
        made += 1;
    }
    var threads: [most_strips]?std.Thread = @splat(null);
    for (strips[1..count], threads[1..count]) |*s, *q| q.* = std.Thread.spawn(.{ .stack_size = 2 << 20 }, Strip.run, .{s}) catch null;
    strips[0].run();
    // One that couldn't begin is done here.
    for (strips[1..count], threads[1..count]) |*s, q| if (q) |thread| thread.join() else s.run();
    var size: usize = signature.len + 25 + 13 + 16 + 12;
    var adler: u32 = 1;
    for (strips[0..count]) |*s| {
        if (s.failed) return error.OutOfMemory;
        size += 12 + s.out.written().len;
        adler = join(adler, s.adler, s.len);
    }
    const out = try gpa.alloc(u8, size);
    var to: std.Io.Writer = .fixed(out);
    const o = &to;
    o.writeAll(signature) catch unreachable;
    var head: [13]u8 = .{ 0, 0, 0, 0, 0, 0, 0, 0, 8, if (solid) 2 else 6, 0, 0, 0 };
    std.mem.writeInt(u32, head[0..4], w, .big);
    std.mem.writeInt(u32, head[4..8], h, .big);
    put(o, "IHDR", &head, chunk("IHDR", &head));
    // Which colours the numbers mean: those of every usual screen. So it looks the same on another one.
    put(o, "sRGB", "\x00", chunk("sRGB", "\x00"));
    for (strips[0..count]) |*s| put(o, "IDAT", s.out.written(), s.crc);
    var sum: [4]u8 = undefined;
    std.mem.writeInt(u32, &sum, adler, .big);
    put(o, "IDAT", &sum, chunk("IDAT", &sum));
    put(o, "IEND", "", chunk("IEND", ""));
    std.debug.assert(o.end == size);
    return out;
}
fn put(o: *std.Io.Writer, kind: *const [4]u8, bytes: []const u8, crc: u32) void {
    o.writeInt(u32, @intCast(bytes.len), .big) catch unreachable;
    o.writeAll(kind) catch unreachable;
    o.writeAll(bytes) catch unreachable;
    o.writeInt(u32, crc, .big) catch unreachable;
}

const t = std.testing;

test "what is written is read again, in any size, and by a strict reader too" {
    const gpa = t.allocator;
    const png = @import("zui").draw.png;
    var random: std.Random.DefaultPrng = .init(7);
    const r = random.random();
    // The last ones are large enough for more than one strip.
    for ([_][2]u32{ .{ 1, 1 }, .{ 3, 2 }, .{ 1, 700 }, .{ 700, 1 }, .{ 640, 480 }, .{ 1001, 997 } }) |size| for ([_]bool{ true, false }) |solid| {
        const w = size[0];
        const h = size[1];
        const rgba = try gpa.alloc(u8, @as(usize, w) * h * 4);
        defer gpa.free(rgba);
        // Plain grounds, slopes, noise, and rows that are like the one above, as on a screen.
        for (0..h) |y| for (0..w) |x| {
            const p = rgba[(y * w + x) * 4 ..][0..4];
            p.* = switch (x / 64 % 3) {
                0 => .{ 30, 31, 32, 255 },
                1 => .{ @truncate(x), @truncate(y), @truncate(x + y), 255 },
                else => if (y / 16 % 2 == 1) rgba[((y - 1) * w + x) * 4 ..][0..4].* else .{ r.int(u8), r.int(u8), r.int(u8), 255 },
            };
            if (!solid) p[3] = @truncate(y);
        };
        const bytes = try encode(gpa, gpa, w, h, rgba, solid);
        defer gpa.free(bytes);
        var got = try png.decode(gpa, bytes);
        defer got.deinit(gpa);
        try t.expectEqual([2]u32{ w, h }, .{ got.width, got.height });
        try t.expectEqualSlices(u8, rgba, got.rgba);
        // Ours doesn't look at the sums, so they are checked here.
        var data: std.ArrayList(u8) = .empty;
        defer data.deinit(gpa);
        var at: usize = signature.len;
        while (at < bytes.len) {
            const len = std.mem.readInt(u32, bytes[at..][0..4], .big);
            const kind = bytes[at + 4 ..][0..4];
            const body = bytes[at + 8 ..][0..len];
            try t.expectEqual(chunk(kind, body), std.mem.readInt(u32, bytes[at + 8 + len ..][0..4], .big));
            if (std.mem.eql(u8, kind, "IDAT")) try data.appendSlice(gpa, body);
            at += 12 + len;
        }
        try t.expectEqual(bytes.len, at);
        // It says once which colours it means, before the picture.
        try t.expectEqual(signature.len + 25 + 4, std.mem.find(u8, bytes, "sRGB\x00").?);
        var in: std.Io.Reader = .fixed(data.items);
        const window = try gpa.alloc(u8, flate.max_window_len);
        defer gpa.free(window);
        var d: flate.Decompress = .init(&in, .zlib, window);
        const plain = try d.reader.allocRemaining(gpa, .unlimited);
        defer gpa.free(plain);
        try t.expectEqual(@as(usize, h) * (@as(usize, w) * @as(usize, if (solid) 3 else 4) + 1), plain.len);
        try t.expectEqual(Adler.permute(1, plain), std.mem.readInt(u32, data.items[data.items.len - 4 ..][0..4], .big));
    };
}

test "a strip begins with the row above it, which is another one's" {
    const gpa = t.allocator;
    const w = 1000;
    const h = 1000;
    const rgba = try gpa.alloc(u8, w * h * 4);
    defer gpa.free(rgba);
    // The smallest numbers are those of the row as it is.
    for (std.mem.bytesAsSlice([4]u8, rgba), 0..) |*p, i| p.* = if ((i % w + i / w) % 2 == 0) .{ 3, 3, 3, 255 } else .{ 0, 0, 0, 255 };
    const bytes = try encode(gpa, gpa, w, h, rgba, true);
    defer gpa.free(bytes);
    var got = try @import("zui").draw.png.decode(gpa, bytes);
    defer got.deinit(gpa);
    try t.expectEqualSlices(u8, rgba, got.rgba);
}

test "no memory for it is said, and nothing is lost" {
    const S = struct {
        fn f(gpa: Allocator) !void {
            const rgba: [40 * 30 * 4]u8 = @splat(9);
            const b = try encode(gpa, gpa, 40, 30, &rgba, true);
            gpa.free(b);
        }
    };
    try t.checkAllAllocationFailures(t.allocator, S.f, .{});
    // Also when only the strips have none left.
    const rgba: [40 * 30 * 4]u8 = @splat(9);
    for (1..3) |n| {
        var few: t.FailingAllocator = .init(t.allocator, .{ .fail_index = n });
        try t.expectError(error.OutOfMemory, encode(t.allocator, few.allocator(), 40, 30, &rgba, true));
    }
}
