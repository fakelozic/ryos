//! What a camera wrote into a photo: when, with what, and where. JPEG, PNG, WebP and TIFF keep it
//! alike, as a small TIFF of its own. The bytes come from anywhere, so nothing in them is believed.

const std = @import("std");

pub const Found = struct {
    /// "2020:02:03 04:05:06"
    taken: []const u8 = "",
    make: []const u8 = "",
    model: []const u8 = "",
    software: []const u8 = "",
    /// Seconds, as a fraction.
    exposure: ?[2]u32 = null,
    aperture: ?f64 = null,
    iso: ?u32 = null,
    /// Degrees north and east.
    place: ?[2]f64 = null,

    pub fn any(f: *const Found) bool {
        return !std.meta.eql(f.*, Found{});
    }
};

/// What the file that begins with `bytes` says. The words point into it.
pub fn read(bytes: []const u8) Found {
    const tiff = block(bytes) orelse return .{};
    var t: Tiff = .{ .b = tiff, .order = if (std.mem.startsWith(u8, tiff, "II*\x00")) .little else if (std.mem.startsWith(u8, tiff, "MM\x00*")) .big else return .{} };
    var f: Found = .{};
    t.folder(t.int(u32, 4) orelse return f, &f, .main);
    return f;
}

/// The TIFF in it.
fn block(b: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, b, "II*\x00") or std.mem.startsWith(u8, b, "MM\x00*")) return b;
    if (std.mem.startsWith(u8, b, "\xff\xd8")) {
        var at: usize = 2;
        while (at + 4 <= b.len and b[at] == 0xff) {
            const len = std.mem.readInt(u16, b[at + 2 ..][0..2], .big);
            // The picture itself begins, and nothing is said after that.
            if (b[at + 1] == 0xda or len < 2 or at + 2 + len > b.len) return null;
            const body = b[at + 4 .. at + 2 + len];
            if (b[at + 1] == 0xe1) if (std.mem.cutPrefix(u8, body, "Exif\x00\x00")) |t| return t;
            at += 2 + @as(usize, len);
        }
        return null;
    }
    if (std.mem.startsWith(u8, b, "\x89PNG\r\n\x1a\n")) return chunk(b, 8, "eXIf", .big);
    if (std.mem.startsWith(u8, b, "RIFF") and b.len > 12 and std.mem.eql(u8, b[8..12], "WEBP")) {
        const t = chunk(b, 12, "EXIF", .little) orelse return null;
        return std.mem.cutPrefix(u8, t, "Exif\x00\x00") orelse t;
    }
    return null;
}

/// PNG has a chunk's length, name, bytes and a checksum; WebP the name first, and even lengths.
fn chunk(b: []const u8, from: usize, name: *const [4]u8, order: std.builtin.Endian) ?[]const u8 {
    var at = from;
    while (at + 8 <= b.len) {
        const png = order == .big;
        const len: usize = std.mem.readInt(u32, b[at + @as(usize, if (png) 0 else 4) ..][0..4], order);
        if (std.mem.eql(u8, b[at + @as(usize, if (png) 4 else 0) ..][0..4], name)) return if (len <= b.len - at - 8) b[at + 8 ..][0..len] else null;
        at += 8 + len + if (png) 4 else len & 1;
    }
    return null;
}

const Tiff = struct {
    b: []const u8,
    order: std.builtin.Endian,
    /// Folders lead to others: a file could make that a circle.
    deep: u8 = 0,

    fn int(t: *const Tiff, comptime T: type, at: usize) ?T {
        const n = @sizeOf(T);
        return if (at > t.b.len or t.b.len - at < n) null else std.mem.readInt(T, t.b[at..][0..n], t.order);
    }
    fn fraction(t: *const Tiff, at: usize) ?[2]u32 {
        return .{ t.int(u32, at) orelse return null, t.int(u32, at + 4) orelse return null };
    }
    fn number(t: *const Tiff, at: usize) ?f64 {
        const f = t.fraction(at) orelse return null;
        return if (f[1] == 0) null else @as(f64, @floatFromInt(f[0])) / @as(f64, @floatFromInt(f[1]));
    }

    fn folder(t: *Tiff, at: usize, f: *Found, which: enum { main, photo, place }) void {
        if (t.deep == 3) return;
        t.deep += 1;
        defer t.deep -= 1;
        const n = t.int(u16, at) orelse return;
        var side: [2]f64 = .{ 1, 1 };
        var degrees: [2]?f64 = .{ null, null };
        for (0..@min(n, 200)) |i| {
            const e = at + 2 + 12 * i;
            const tag = t.int(u16, e) orelse return;
            const kind = t.int(u16, e + 2) orelse return;
            const count = t.int(u32, e + 4) orelse return;
            const value = t.int(u32, e + 8) orelse return;
            switch (which) {
                .main => switch (tag) {
                    0x010f => f.make = t.words(e, kind, count),
                    0x0110 => f.model = t.words(e, kind, count),
                    0x0131 => f.software = t.words(e, kind, count),
                    0x8769 => t.folder(value, f, .photo),
                    0x8825 => t.folder(value, f, .place),
                    else => {},
                },
                .photo => switch (tag) {
                    0x9003 => f.taken = t.words(e, kind, count),
                    0x829a => f.exposure = t.fraction(value),
                    0x829d => f.aperture = t.number(value),
                    0x8827 => f.iso = if (kind == 3) (t.int(u16, e + 8) orelse continue) else value,
                    else => {},
                },
                .place => switch (tag) {
                    1, 3 => if (e + 8 < t.b.len and (t.b[e + 8] == 'S' or t.b[e + 8] == 'W')) {
                        side[tag / 2] = -1;
                    },
                    2, 4 => {
                        const d = t.number(value) orelse continue;
                        const m = t.number(@as(usize, value) + 8) orelse continue;
                        const s = t.number(@as(usize, value) + 16) orelse 0;
                        degrees[tag / 2 - 1] = d + m / 60 + s / 3600;
                    },
                    else => {},
                },
            }
        }
        if (degrees[0]) |north| if (degrees[1]) |east| if (north <= 90 and east <= 180 and (north != 0 or east != 0)) {
            f.place = .{ north * side[0], east * side[1] };
        };
    }

    fn words(t: *const Tiff, e: usize, kind: u16, count: u32) []const u8 {
        if (kind != 2 or count == 0 or count > 200) return "";
        const at: usize = if (count <= 4) e + 8 else t.int(u32, e + 8) orelse return "";
        if (at > t.b.len or t.b.len - at < count) return "";
        const s = std.mem.trim(u8, std.mem.sliceTo(t.b[at..][0..count], 0), " \t\r\n");
        for (s) |c| if (c < 0x20) return "";
        return if (std.unicode.utf8ValidateSlice(s)) s else "";
    }
};

const testing = std.testing;

/// A TIFF with everything in it, for the tests here and in facts.zig.
pub fn sample(buf: *[512]u8, comptime order: std.builtin.Endian) []const u8 {
    @memset(buf, 0);
    const Put = struct {
        b: *[512]u8,
        end: usize = 200,
        fn int(p: *@This(), comptime T: type, at: usize, v: T) void {
            std.mem.writeInt(T, p.b[at..][0..@sizeOf(T)], v, order);
        }
        fn entry(p: *@This(), at: usize, tag: u16, kind: u16, count: u32, v: u32) void {
            p.int(u16, at, tag);
            p.int(u16, at + 2, kind);
            p.int(u32, at + 4, count);
            if (kind == 3) p.int(u16, at + 8, @intCast(v)) else p.int(u32, at + 8, v);
        }
        fn string(p: *@This(), at: usize, tag: u16, s: []const u8) void {
            p.entry(at, tag, 2, @intCast(s.len + 1), @intCast(p.end));
            @memcpy(p.b[p.end..][0..s.len], s);
            p.end += s.len + 1;
        }
        fn parts(p: *@This(), v: []const [2]u32) u32 {
            const at = p.end;
            for (v) |x| {
                p.int(u32, p.end, x[0]);
                p.int(u32, p.end + 4, x[1]);
                p.end += 8;
            }
            return @intCast(at);
        }
    };
    var p: Put = .{ .b = buf };
    @memcpy(buf[0..4], if (order == .little) "II*\x00" else "MM\x00*");
    p.int(u32, 4, 8);
    p.int(u16, 8, 5);
    p.string(10, 0x010f, "SONY");
    p.string(22, 0x0110, "ILCE-7");
    p.string(34, 0x0131, "GIMP 3.0.10");
    p.entry(46, 0x8769, 4, 1, 80);
    p.entry(58, 0x8825, 4, 1, 134);
    p.int(u16, 80, 4);
    p.string(82, 0x9003, "2020:02:03 04:05:06");
    p.entry(94, 0x829a, 5, 1, p.parts(&.{.{ 10, 6400 }}));
    p.entry(106, 0x829d, 5, 1, p.parts(&.{.{ 80, 10 }}));
    p.entry(118, 0x8827, 3, 1, 400);
    p.int(u16, 134, 4);
    p.entry(136, 1, 2, 2, 0);
    buf[144] = 'N';
    p.entry(148, 2, 5, 3, p.parts(&.{ .{ 10, 1 }, .{ 30, 1 }, .{ 360, 10 } }));
    p.entry(160, 3, 2, 2, 0);
    buf[168] = 'W';
    p.entry(172, 4, 5, 3, p.parts(&.{ .{ 20, 1 }, .{ 15, 1 }, .{ 3600, 100 } }));
    return buf[0..p.end];
}

test "exif: both ways round, in every kind of file" {
    var buf: [512]u8 = undefined;
    inline for (.{ .little, .big }) |order| {
        const t = sample(&buf, order);
        const jpeg = "\xff\xd8\xff\xe0\x00\x04ab\xff\xe1" ++ "\x02\x00Exif\x00\x00";
        var whole: [900]u8 = undefined;
        var w: std.Io.Writer = .fixed(&whole);
        for ([_][]const u8{ t, blk: {
            try w.writeAll(jpeg);
            std.mem.writeInt(u16, whole[10..12], @intCast(t.len + 8), .big);
            try w.writeAll(t);
            break :blk w.buffered();
        } }) |file| {
            const f = read(file);
            try testing.expectEqualStrings("2020:02:03 04:05:06", f.taken);
            try testing.expectEqualStrings("SONY", f.make);
            try testing.expectEqualStrings("ILCE-7", f.model);
            try testing.expectEqualStrings("GIMP 3.0.10", f.software);
            try testing.expectEqual([2]u32{ 10, 6400 }, f.exposure.?);
            try testing.expectEqual(8, f.aperture.?);
            try testing.expectEqual(400, f.iso.?);
            try testing.expectApproxEqAbs(10.51, f.place.?[0], 0.0001);
            try testing.expectApproxEqAbs(-20.26, f.place.?[1], 0.0001);
        }
        var png: std.Io.Writer = .fixed(&whole);
        try png.writeAll("\x89PNG\r\n\x1a\n\x00\x00\x00\x02IHDRab1234");
        try png.writeInt(u32, @intCast(t.len), .big);
        try png.writeAll("eXIf");
        try png.writeAll(t);
        try testing.expectEqualStrings("ILCE-7", read(png.buffered()).model);
        var webp: std.Io.Writer = .fixed(&whole);
        try webp.writeAll("RIFF\x00\x00\x00\x00WEBPVP8 \x03\x00\x00\x00abc\x00EXIF");
        try webp.writeInt(u32, @intCast(t.len), .little);
        try webp.writeAll(t);
        try testing.expectEqualStrings("ILCE-7", read(webp.buffered()).model);
    }
}

test "exif: nothing in it is believed" {
    try testing.expect(!read("").any() and !read("\xff\xd8\xff\xe1").any() and !read("II*\x00\x08\x00\x00\x00").any());
    var buf: [512]u8 = undefined;
    var random: std.Random.DefaultPrng = .init(1);
    const r = random.random();
    for (0..20_000) |n| {
        const t = @constCast(if (n & 1 == 0) sample(&buf, .little) else sample(&buf, .big));
        for (0..r.uintLessThan(usize, 6) + 1) |_| t[r.uintLessThan(usize, t.len)] = r.int(u8);
        const f = read(t[0..r.uintAtMost(usize, t.len)]);
        for ([_][]const u8{ f.taken, f.make, f.model, f.software }) |s| try testing.expect(std.unicode.utf8ValidateSlice(s));
    }
}
