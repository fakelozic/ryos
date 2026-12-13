//! Which way up a photo is: the orientation a camera writes into a JPEG's Exif block.

const std = @import("std");

/// 1 (as it is) to 8, as Exif numbers them; 1 when the file doesn't say.
pub fn orientation(jpeg: []const u8) u8 {
    return find(jpeg) orelse 1;
}

fn find(jpeg: []const u8) ?u8 {
    var at: usize = 2;
    while (at + 4 <= jpeg.len and jpeg[at] == 0xff) {
        const marker = jpeg[at + 1];
        if (marker == 0xda or marker == 0xd9) return null; // the picture itself starts
        const len = std.mem.readInt(u16, jpeg[at + 2 ..][0..2], .big);
        const end = @min(at + 2 + len, jpeg.len);
        if (len < 2) return null;
        const body = jpeg[at + 4 .. @max(end, at + 4)];
        if (marker == 0xe1 and std.mem.startsWith(u8, body, "Exif\x00\x00")) return fromTiff(body[6..]);
        at = end;
    }
    return null;
}

fn fromTiff(t: []const u8) ?u8 {
    if (t.len < 8) return null;
    const order: std.lang.Endian = if (std.mem.startsWith(u8, t, "II")) .little else if (std.mem.startsWith(u8, t, "MM")) .big else return null;
    const dir = std.mem.readInt(u32, t[4..8], order);
    if (dir > t.len - 2) return null;
    const count = std.mem.readInt(u16, t[dir..][0..2], order);
    for (0..count) |i| {
        const e = @as(usize, dir) + 2 + i * 12;
        if (e + 12 > t.len) return null;
        if (std.mem.readInt(u16, t[e..][0..2], order) != 0x0112) continue;
        const v = std.mem.readInt(u16, t[e + 8 ..][0..2], order);
        return if (v >= 1 and v <= 8) @intCast(v) else null;
    }
    return null;
}

test "orientation, both byte orders, and cut-off files" {
    const le = "\xff\xd8\xff\xe1\x00\x22Exif\x00\x00II*\x00\x08\x00\x00\x00\x01\x00\x12\x01\x03\x00\x01\x00\x00\x00\x06\x00\x00\x00\xff\xda";
    const be = "\xff\xd8\xff\xe1\x00\x22Exif\x00\x00MM\x00*\x00\x00\x00\x08\x00\x01\x01\x12\x00\x03\x00\x00\x00\x01\x00\x08\x00\x00\xff\xda";
    try std.testing.expectEqual(6, orientation(le));
    try std.testing.expectEqual(8, orientation(be));
    for (0..le.len - 5) |n| _ = orientation(le[0..n]);
    try std.testing.expectEqual(1, orientation("\xff\xd8\xff\xda"));
}
