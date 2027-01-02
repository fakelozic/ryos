//! What a display says about itself: 128 bytes, and as many again for each thing it learnt later.

const std = @import("std");

pub const Display = struct {
    /// Three letters for its maker: "GSM" is LG.
    maker: [3]u8 = "???".*,
    name: []const u8 = "",
    serial: []const u8 = "",
    /// Centimetres; 0 when it is a projector.
    size: [2]u8 = .{ 0, 0 },
    /// Millimetres, where it says so.
    exact: [2]u32 = .{ 0, 0 },
    year: u16 = 0,
    week: u8 = 0,
    bits: u8 = 0,
    wide: u16 = 0,
    high: u16 = 0,
    hdr: bool = false,
    /// It can wait for the picture: the least and the most pictures a second.
    between: [2]u16 = .{ 0, 0 },

    pub fn inches(d: *const Display) f32 {
        const w: f32 = if (d.exact[0] > 0) @floatFromInt(d.exact[0]) else @floatFromInt(@as(u32, d.size[0]) * 10);
        const h: f32 = if (d.exact[1] > 0) @floatFromInt(d.exact[1]) else @floatFromInt(@as(u32, d.size[1]) * 10);
        return @sqrt(w * w + h * h) / 25.4;
    }
};

/// Its words lie in `b`.
pub fn read(b: []const u8) ?Display {
    if (b.len < 128 or !std.mem.eql(u8, b[0..8], "\x00\xff\xff\xff\xff\xff\xff\x00")) return null;
    var d: Display = .{};
    const id = std.mem.readInt(u16, b[8..10], .big);
    for (&d.maker, [_]u4{ 10, 5, 0 }) |*c, at| c.* = @as(u8, @intCast(id >> at & 31)) + '@';
    d.size = b[21..23].*;
    d.week = if (b[16] <= 54) b[16] else 0;
    d.year = @as(u16, b[17]) + 1990;
    // Its word for how many levels a colour has, when it is a digital one.
    if (b[20] & 0x80 != 0) d.bits = switch (b[20] >> 4 & 7) {
        1...6 => |n| 4 + 2 * @as(u8, n),
        else => 0,
    };
    var at: usize = 54;
    while (at < 126) : (at += 18) {
        const x = b[at..][0..18];
        if (x[0] != 0 or x[1] != 0) {
            // The first is how it likes its pictures.
            if (d.wide > 0) continue;
            d.wide = @as(u16, x[4] >> 4) << 8 | x[2];
            d.high = @as(u16, x[7] >> 4) << 8 | x[5];
            d.exact = .{ @as(u32, x[14] >> 4) << 8 | x[12], @as(u32, x[14] & 15) << 8 | x[13] };
            continue;
        }
        switch (x[3]) {
            0xfc => d.name = words(x[5..]),
            0xff => d.serial = words(x[5..]),
            0xfd => d.between = .{ x[5] + @as(u16, if (x[4] & 3 == 3) 255 else 0), x[6] + @as(u16, if (x[4] & 2 != 0) 255 else 0) },
            else => {},
        }
    }
    var block: usize = 128;
    while (block + 128 <= b.len) : (block += 128) {
        const x = b[block..][0..128];
        if (x[0] != 2) continue;
        const end = @min(x[2], 127);
        var i: usize = 4;
        while (i < end) {
            const len = x[i] & 31;
            if (i + 1 + len > 127) break;
            // Its words for light: bright and dark as film makers write them (PQ), or as television does (HLG).
            if (x[i] >> 5 == 7 and len >= 2 and x[i + 1] == 6 and x[i + 2] & 0b1100 != 0) d.hdr = true;
            i += 1 + @as(usize, len);
        }
    }
    return d;
}
fn words(x: []const u8) []const u8 {
    return std.mem.trim(u8, x[0 .. std.mem.findScalar(u8, x, '\n') orelse x.len], " \x00");
}

test "one that was made up for this, and rubbish" {
    var b: [256]u8 = @splat(0);
    @memcpy(b[0..8], "\x00\xff\xff\xff\xff\xff\xff\x00");
    std.mem.writeInt(u16, b[8..10], 7 << 10 | 19 << 5 | 13, .big);
    b[16] = 12;
    b[17] = 33;
    b[20] = 0xb5;
    b[21] = 60;
    b[22] = 34;
    // 2560 × 1440, 597 × 336 mm.
    @memcpy(b[54..][0..18], &[18]u8{ 1, 1, 0x00, 0, 0xa0, 0xa0, 0, 0x50, 0, 0, 0, 0, 0x55, 0x50, 0x21, 0, 0, 0 });
    @memcpy(b[72..][0..18], "\x00\x00\x00\xfc\x00LG 27 inch\n  ");
    @memcpy(b[90..][0..18], "\x00\x00\x00\xfd\x0030\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00");
    b[128] = 2;
    b[130] = 9;
    b[132] = 7 << 5 | 3;
    b[133] = 6;
    b[134] = 0b0101;
    const d = read(&b).?;
    try std.testing.expectEqualStrings("GSM", &d.maker);
    try std.testing.expectEqualStrings("LG 27 inch", d.name);
    try std.testing.expectEqual(2560, d.wide);
    try std.testing.expectEqual(1440, d.high);
    try std.testing.expectEqual(10, d.bits);
    try std.testing.expectEqual(27, @round(d.inches()));
    try std.testing.expectEqual(2023, d.year);
    try std.testing.expect(d.hdr);
    try std.testing.expectEqual(null, read(b[0..100]));
    b[1] = 0;
    try std.testing.expectEqual(null, read(&b));
    var any: std.Random.DefaultPrng = .init(7);
    for (0..2000) |_| {
        any.random().bytes(&b);
        @memcpy(b[0..8], "\x00\xff\xff\xff\xff\xff\xff\x00");
        _ = read(&b);
    }
}
