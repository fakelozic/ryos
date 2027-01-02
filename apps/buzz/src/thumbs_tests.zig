//! thumbs.zig and its helper with real files, good ones and bad ones.

const std = @import("std");
const zui = @import("zui");
const thumbs = @import("thumbs.zig");
const data_tests = @import("data_tests.zig");
const fs = @import("shared").fs;

const sys = zui.os.sys;
const linux = std.os.linux;
const testing = std.testing;
const gpa = testing.allocator;
const cwd = linux.AT.FDCWD;
const Home = data_tests.Home;
const Image = zui.draw.canvas.Image;
const reader = @import("test_paths").reader;
/// Long ago, so that pictures are kept.
const then = 1_600_000_000;

const Bench = struct {
    home: Home,
    t: thumbs.Thumbs = undefined,

    fn init(b: *Bench) !void {
        b.home = try .init();
        const cache = try sys.appFolder(b.home.env, "XDG_CACHE_HOME", ".cache", "thumbnails");
        b.t = try .open(gpa, cache, reader ++ "");
    }
    fn deinit(b: *Bench) void {
        b.t.deinit();
        b.home.deinit();
    }

    fn ask(b: *Bench, path: [:0]const u8, px: u32) !?Image {
        const i = try fs.infoAt(cwd, path, 0);
        return b.t.get(path, i.mtime.sec, i.size, px);
    }

    fn shape(b: *Bench, path: [:0]const u8) !?[2]u32 {
        const i = try fs.infoAt(cwd, path, 0);
        return b.t.shape(path, i.mtime.sec, i.size);
    }

    /// Draws frames until nothing more comes, and gives what the last one got.
    fn show(b: *Bench, path: [:0]const u8, px: u32) !?Image {
        while (true) {
            b.t.begin();
            const got = try b.ask(path, px);
            const waits = b.t.asked.items.len > 0;
            b.t.end();
            if (!waits) return got;
            if (!try data_tests.ready(b.t.fd, 10_000)) return error.TooSlow;
            _ = b.t.take();
        }
    }

    /// The path of `path`'s picture in the cache.
    fn kept(b: *Bench, folder: []const u8, path: []const u8) ![:0]const u8 {
        const uri: thumbs.Uri = .of(path);
        return b.home.at(try b.home.arena.allocator().print(".cache/thumbnails/{s}/{s}", .{ folder, uri.name }));
    }

    /// Waits for a file to be there: pictures are kept after they are shown.
    fn there(path: [:0]const u8) !bool {
        for (0..200) |_| {
            if (fs.exists(cwd, path)) return true;
            sys.sleepNs(5 * std.time.ns_per_ms);
        }
        return false;
    }
};

/// A PNG of one colour, `w`×`h`.
fn plain(a: std.mem.Allocator, w: u32, h: u32, colour: [4]u8) ![]u8 {
    const rgba = try a.alloc([4]u8, w * h);
    @memset(rgba, colour);
    return zui.draw.png.encode(a, w, h, std.mem.sliceAsBytes(rgba));
}

fn text(png: []const u8, key: []const u8) ?[]const u8 {
    const at = std.mem.find(u8, png, key) orelse return null;
    const len = std.mem.readInt(u32, png[at - 8 ..][0..4], .big);
    return png[at + key.len + 1 .. at + len];
}

test "thumbs: names in the cache are the standard's" {
    const cases = [_][2][]const u8{
        .{ "/home/jens/photos/me.png", "file:///home/jens/photos/me.png" },
        .{ "/a b/100% #1?.png", "file:///a%20b/100%25%20%231%3F.png" },
        .{ "/line\nbreak/\xff\xfe\xc3\xbc", "file:///line%0Abreak/%FF%FE%C3%BC" },
        .{ "/!$&'()*+,;=:@~-_.", "file:///!$&'()*+,;=:@~-_." },
        .{ "/[x]{y}|\\^`\"<>", "file:///%5Bx%5D%7By%7D%7C%5C%5E%60%22%3C%3E" },
    };
    for (cases) |c| {
        const u: thumbs.Uri = .of(c[0]);
        try testing.expectEqualStrings(c[1], u.text());
    }
    // The example in the standard.
    const u: thumbs.Uri = .of(cases[0][0]);
    try testing.expectEqualStrings("c6ee772d9e49320e97ec29a7eb5b1697.png", &u.name);
    // The longest there can be.
    const long: thumbs.Uri = .of(&@as([4096]u8, @splat(' ')));
    try testing.expectEqual(3 * 4096 + 7, long.text().len);
}

test "thumbs: made once, kept for everyone, and found again" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    const a = b.home.arena.allocator();
    const photo = try b.home.file("a b/100% #1\n\xff.png", try plain(a, 600, 300, .{ 200, 100, 50, 255 }), then);
    b.t.begin();
    try testing.expectEqual(null, try b.ask(photo, 96));
    b.t.end();
    try testing.expect(try data_tests.ready(b.t.fd, 10_000));
    try testing.expect(b.t.take());
    const i = (try b.show(photo, 96)).?;
    try testing.expect(i.width == 96 and i.height == 48 and i.id != 0);
    for (i.pixels) |p| try testing.expectEqual(0xffc86432, p);

    const kept = try b.kept("large", photo);
    try testing.expect(try Bench.there(kept));
    try testing.expectEqual(0o100600, (try fs.info(cwd, kept)).mode);
    try testing.expectEqual(0o40700, (try fs.info(cwd, try b.home.at(".cache/thumbnails/large"))).mode);
    try testing.expectEqual(0o40700, (try fs.info(cwd, try b.home.at(".cache/thumbnails"))).mode);
    const png = try zui.os.private_file.readAlloc(a, kept, 1 << 20, null);
    const uri: thumbs.Uri = .of(photo);
    try testing.expectEqualStrings(uri.text(), text(png, "Thumb::URI").?);
    try testing.expectEqualStrings("1600000000", text(png, "Thumb::MTime").?);
    try testing.expectEqualStrings("Buzz", text(png, "Software").?);
    var whole = try zui.draw.png.decode(a, png);
    try testing.expect(whole.width == 256 and whole.height == 128);
    whole.deinit(a);
    // Nothing else was left there.
    const fd = try fs.openDir(cwd, try b.home.at(".cache/thumbnails/large"), true);
    defer fs.close(fd);
    var names: fs.Names = .{ .fd = fd };
    _ = (try names.next()).?;
    try testing.expectEqual(null, try names.next());

    // The original is rubbish of the same size and age now: every size up to 256 comes from the
    // cache, and one that is bigger can't.
    const size = (try fs.info(cwd, photo)).size;
    const rubbish = try a.alloc(u8, @intCast(size));
    @memset(rubbish, 'x');
    _ = try b.home.file("a b/100% #1\n\xff.png", rubbish, then);
    try testing.expectEqual(24, (try b.show(photo, 24)).?.width);
    try testing.expectEqual(256, (try b.show(photo, 256)).?.width);
    // So the biggest there is stands in for it.
    try testing.expectEqual(256, (try b.show(photo, 300)).?.width);
    // Changed since: that is another picture.
    _ = try b.home.file("a b/100% #1\n\xff.png", rubbish, then + 1);
    try testing.expectEqual(null, try b.show(photo, 24));
}

test "thumbs: a small picture stays small and is made once for all sizes" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    const a = b.home.arena.allocator();
    const tiny = try b.home.file("tiny.png", try plain(a, 20, 10, .{ 255, 255, 255, 128 }), then);
    const i = (try b.show(tiny, 96)).?;
    try testing.expect(i.width == 20 and i.height == 10);
    try testing.expectEqual(0x80808080, i.pixels[0]);
    b.t.begin();
    // At once: no other size of it is any different.
    try testing.expectEqual(i.pixels.ptr, (try b.ask(tiny, 700)).?.pixels.ptr);
    try testing.expectEqual(i.pixels.ptr, (try b.ask(tiny, 20)).?.pixels.ptr);
    // Smaller, it is made; until that is there the larger one stands in for it.
    try testing.expectEqual(i.pixels.ptr, (try b.ask(tiny, 19)).?.pixels.ptr);
    b.t.end();
    try testing.expectEqual(19, (try b.show(tiny, 19)).?.width);
}

test "thumbs: until the right size is there, the next larger one, or else the nearest" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    const big = try b.home.file("big.png", try plain(b.home.arena.allocator(), 900, 600, .{ 9, 99, 199, 255 }), then);
    for ([_]u32{ 300, 96, 600, 130 }) |px| try testing.expectEqual(px, (try b.show(big, px)).?.width);
    b.t.begin();
    for ([_][2]u32{ .{ 110, 130 }, .{ 200, 300 }, .{ 500, 600 }, .{ 800, 600 }, .{ 50, 96 }, .{ 40, 96 } }) |c|
        try testing.expectEqual(c[1], (try b.ask(big, c[0])).?.width);
    b.t.end();
}

test "thumbs: pictures of every kind" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    const a = b.home.arena.allocator();
    const samples = "../glance/src/testdata/";
    for ([_][]const u8{ "small.png", "small.jpg", "small.webp", "two.gif", "turned.jpg" }) |name| {
        // Only what is in it counts, not what it is called.
        const bytes = try zui.os.private_file.readAlloc(a, try a.printSentinel("{s}{s}", .{ samples, name }, 0), 1 << 20, null);
        const i = (try b.show(try b.home.file(name[0..5], bytes, then), 160)).?;
        if (std.mem.eql(u8, name, "turned.jpg")) try testing.expect(i.width == 100 and i.height == 160) else try testing.expect(i.width == 8 and i.height == 6);
        try testing.expect(i.pixels[0] >> 16 & 0xff > 200 and i.pixels[0] & 0xff < 60);
    }
    const drawings = [_]struct { []const u8, u32, u32 }{
        .{ "<svg xmlns='http://www.w3.org/2000/svg' width='24' height='12'><rect width='24' height='12' fill='red'/></svg>", 160, 80 },
        .{ "<?xml version='1.0'?><svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 5 10'><rect width='5' height='10' fill='red'/></svg>", 80, 160 },
        .{ "<svg xmlns='http://www.w3.org/2000/svg'><rect width='5000' height='5000' fill='red'/><text x='5' y='20'>words</text></svg>", 160, 160 },
        .{ "<svg xmlns='http://www.w3.org/2000/svg' width='1e9' height='1'><rect width='2e9' height='9' fill='red'/></svg>", 160, 1 },
    };
    for (drawings, 0..) |d, n| {
        const i = (try b.show(try b.home.file(try a.print("{d}.svg", .{n}), d[0], then), 160)).?;
        try testing.expect(i.width == d[1] and i.height == d[2]);
        if (n < 3) try testing.expectEqual(0xffff0000, i.pixels[i.pixels.len - 1]);
    }
}

test "thumbs: a file's shape is its own, not that of a small picture of it" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    const a = b.home.arena.allocator();
    const again = struct {
        /// As a new window would, which knows nothing yet.
        fn again(x: *Bench) !void {
            x.t.deinit();
            x.t = try .open(gpa, try sys.Path.join(&.{ x.home.path, ".cache/thumbnails" }), reader ++ "");
        }
    }.again;
    const Shape = [2]u32;
    const wide = try b.home.file("wide.png", try plain(a, 1410, 540, .{ 9, 9, 9, 255 }), then);
    try testing.expectEqual(null, try b.shape(wide));
    for ([_]u32{ 128, 192, 40, 500 }) |px| {
        const i = (try b.show(wide, px)).?;
        // Its own size, made smaller once, whatever it was made from.
        try testing.expectEqual(@import("shrink.zig").scaled(1410, 540, px), Shape{ i.width, i.height });
        try testing.expectEqual(Shape{ 1410, 540 }, (try b.shape(wide)).?);
    }
    try testing.expect(try Bench.there(try b.kept("large", wide)));
    try again(&b);
    try testing.expectEqual(49, (try b.show(wide, 128)).?.height);
    try testing.expectEqual(Shape{ 1410, 540 }, (try b.shape(wide)).?);

    // Every kind says it, also a photo that is turned.
    const samples = "../glance/src/testdata/";
    for ([_][]const u8{ "small.png", "small.jpg", "small.webp", "two.gif", "turned.jpg" }) |name| {
        const bytes = try zui.os.private_file.readAlloc(a, try a.printSentinel("{s}{s}", .{ samples, name }, 0), 1 << 20, null);
        const path = try b.home.file(name, bytes, then);
        for (0..2) |_| {
            _ = (try b.show(path, 5)).?;
            try testing.expectEqual(if (std.mem.eql(u8, name, "turned.jpg")) Shape{ 400, 640 } else Shape{ 8, 6 }, (try b.shape(path)).?);
            _ = try Bench.there(try b.kept("large", path));
            try again(&b);
        }
    }
    // A drawing can be as large as there is room.
    const drawing = try b.home.file("a.svg", "<svg xmlns='http://www.w3.org/2000/svg' width='24' height='12'></svg>", then);
    _ = try b.show(drawing, 40);
    try testing.expectEqual(Shape{ 2048, 1024 }, (try b.shape(drawing)).?);
    // What Buzz can't read is as large as the largest picture others made of it. The shape a window
    // has it keeps, also when a larger one comes: the preview would move.
    const film = try b.home.file("film.mkv", "not a picture", then);
    for ([_]struct { []const u8, u32, u32 }{ .{ "normal", 128, 53 }, .{ "large", 256, 107 } }) |s| {
        const px = try a.alloc(u32, s[1] * s[2]);
        @memset(px, 0xff102030);
        _ = try b.home.file(try a.print(".cache/thumbnails/{s}/{s}", .{ s[0], &thumbs.Uri.of(film).name }), try thumbs.png(a, .{ .pixels = px, .width = s[1], .height = s[2] }, "file:///x", then, 13), then);
        _ = (try b.show(film, s[1])).?;
        try testing.expectEqual(Shape{ 128, 53 }, (try b.shape(film)).?);
    }
    try again(&b);
    try testing.expectEqual(128, (try b.show(film, 128)).?.width);
    try testing.expectEqual(Shape{ 256, 107 }, (try b.shape(film)).?);
    // One that lies about itself gets the shape of what came out of it.
    const lies = try a.dupe(u8, try plain(a, 300, 100, .{ 9, 9, 9, 255 }));
    const honest = try thumbs.png(a, .{ .pixels = &@as([128 * 43]u32, @splat(0xff102030)), .width = 128, .height = 43 }, "file:///x", then, lies.len);
    std.mem.writeInt(u32, lies[16..20], 3, .big);
    const liar = try b.home.file("liar.png", lies, then);
    _ = try b.home.file(try a.print(".cache/thumbnails/normal/{s}", .{&thumbs.Uri.of(liar).name}), honest, then);
    _ = (try b.show(liar, 100)).?;
    try testing.expectEqual(Shape{ 2048, 688 }, (try b.shape(liar)).?);
}

test "thumbs: others' pictures count only when they fit the file" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    const a = b.home.arena.allocator();
    // A video: Buzz can't make its picture, but another program did.
    const video = try b.home.file("film;1.mkv", "not a picture", then);
    try testing.expectEqual(null, try b.show(video, 96));
    const thumb = try thumbs.png(a, .{ .pixels = &@as([64 * 128]u32, @splat(0xff102030)), .width = 128, .height = 64 }, "file:///x", then, 13);
    _ = try b.home.file(try a.print(".cache/thumbnails/normal/{s}", .{&thumbs.Uri.of(video).name}), thumb, then);
    // It said there was none, and asks again only when the file changes, or for a new window.
    try testing.expectEqual(null, try b.show(video, 96));
    b.t.deinit();
    b.t = try .open(gpa, try sys.Path.join(&.{ b.home.path, ".cache/thumbnails" }), reader ++ "");
    const i = (try b.show(video, 96)).?;
    try testing.expect(i.width == 96 and i.height == 48);
    try testing.expectEqual(0xff102030, i.pixels[7]);
    // Smaller than asked for, but the best there is.
    try testing.expectEqual(128, (try b.show(video, 500)).?.width);
    // Of another age or size: not of this file.
    for ([_]struct { []const u8, i64 }{ .{ "not a picture", then + 9 }, .{ "not a picture!", then } }) |c| {
        try testing.expectEqual(null, try b.show(try b.home.file("film;1.mkv", c[0], c[1]), 96));
    }

    // A link: the cache knows it by what it leads to.
    const photo = try b.home.file("photo.png", try plain(a, 30, 30, .{ 1, 2, 3, 255 }), then);
    const link = try b.home.at("link.png");
    _ = try sys.check(linux.symlinkat("photo.png", cwd, link));
    try testing.expectEqual(30, (try b.show(link, 96)).?.width);
    try testing.expect(try Bench.there(try b.kept("large", photo)));
    try testing.expect(!fs.exists(cwd, try b.kept("large", link)));

    // The cache's own pictures get none.
    const own = try b.home.file(".cache/thumbnails/normal/mine.png", try plain(a, 30, 30, .{ 1, 2, 3, 255 }), then);
    try testing.expectEqual(null, try b.show(own, 96));

    // One that was changed just now may not be whole yet: shown, not kept.
    const fresh = try b.home.file("fresh.png", try plain(a, 30, 30, .{ 1, 2, 3, 255 }), @intCast(sys.wallNs() / std.time.ns_per_s));
    try testing.expectEqual(30, (try b.show(fresh, 96)).?.width);
    sys.sleepNs(50 * std.time.ns_per_ms);
    try testing.expect(!fs.exists(cwd, try b.kept("large", fresh)));
}

test "thumbs: broken files, gone files, and things that aren't files" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    const a = b.home.arena.allocator();
    const good = try plain(a, 300, 300, .{ 9, 9, 9, 255 });
    // It says it is a hundred thousand pixels wide and high.
    const huge = try a.dupe(u8, good);
    std.mem.writeInt(u32, huge[16..20], 100_000, .big);
    std.mem.writeInt(u32, huge[20..24], 100_000, .big);
    std.mem.writeInt(u32, huge[29..33], std.hash.Crc32.hash(huge[12..29]), .big);
    // Big enough to be let in, with nothing in it.
    const hollow = try a.dupe(u8, huge);
    std.mem.writeInt(u32, hollow[16..20], 10_000, .big);
    std.mem.writeInt(u32, hollow[20..24], 10_000, .big);
    std.mem.writeInt(u32, hollow[29..33], std.hash.Crc32.hash(hollow[12..29]), .big);
    const bad = [_][]const u8{ "", "\x89PNG\r\n\x1a\n", good[0 .. good.len / 2], huge, hollow, "\xff\xd8\xff\xe0", "GIF89a\xff\xff\xff\xff\x00\x00\x00", "RIFF\x00\x00\x00\x00WEBPVP8X", "<svg", "plain words" };
    for (bad, 0..) |bytes, n| if (try b.show(try b.home.file(try a.print("{d}.svg", .{n}), bytes, then), 96) != null) {
        std.debug.print("bad file {d} gave a picture\n", .{n});
        return error.TestUnexpectedResult;
    };

    // Gone, or something else by now.
    b.t.begin();
    try testing.expectEqual(null, b.t.get(try b.home.at("never.png"), 1, 1, 96));
    const pipe = try b.home.at("pipe");
    _ = try sys.check(linux.mknodat(cwd, pipe, linux.S.IFIFO | 0o600, 0));
    try testing.expectEqual(null, b.t.get(pipe, 1, 1, 96));
    try testing.expectEqual(null, b.t.get(b.home.path, 1, 1, 96));
    try testing.expectEqual(null, b.t.get(try b.home.at(&@as([5000]u8, @splat('n'))), 1, 1, 96));
    const photo = try b.home.file("photo.png", good, then);
    // The window saw another version of it.
    try testing.expectEqual(null, b.t.get(photo, then - 5, good.len, 96));
    b.t.end();
    // And something good still comes through.
    try testing.expectEqual(96, (try b.show(photo, 96)).?.width);
    try testing.expectEqual(null, try b.show(pipe, 96));
}

test "thumbs: a file written to while it is read has no picture" {
    var home: Home = try .init();
    defer home.deinit();
    const path = try home.file("a.png", "first", then);
    var f: thumbs.File = .open(.{ .key = 0, .path = path, .file = 0, .mtime = then, .size = 5, .px = 96 });
    defer f.close();
    try testing.expect(f.fd >= 0 and f.same() and f.settled());
    _ = try home.file("a.png", "other", then + 1);
    try testing.expect(!f.same());

    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    const slow = try b.home.file("slow", "<svg test:slow", then);
    b.t.begin();
    _ = try b.ask(slow, 96);
    b.t.end();
    sys.sleepNs(150 * std.time.ns_per_ms);
    _ = try b.home.file("slow", "<svg test:slow", then + 1);
    try testing.expect(try data_tests.ready(b.t.fd, 5000));
    try testing.expect(!b.t.take());
    // As it is now, it has one.
    try testing.expectEqual(8, (try b.show(slow, 96)).?.width);
}

test "thumbs: whatever happens to the helper costs one picture" {
    // Programs other tests started may still be ending. They aren't this one's to count.
    const patience = sys.monoNs() + 5 * std.time.ns_per_s;
    while (children()) {
        if (sys.monoNs() > patience) return error.AnotherTestLeftAProcess;
        sys.sleepNs(5 * std.time.ns_per_ms);
    }
    const before = try data_tests.openFiles();
    var b: Bench = undefined;
    try b.init();
    const a = b.home.arena.allocator();
    const good = try b.home.file("good.png", try plain(a, 40, 40, .{ 9, 9, 9, 255 }), then);
    for ([_][]const u8{ "crash", "panic", "leave", "wide", "tall", "flat", "short", "long", "empty", "old" }, 0..) |what, n| {
        const file = try b.home.file(what, try a.print("<svg test:{s}", .{what}), then);
        if (try b.show(file, 96) != null) {
            std.debug.print("{s} gave a picture\n", .{what});
            return error.TestUnexpectedResult;
        }
        // A new size of it each time, so that it has to be read again.
        try testing.expect((try b.show(good, @intCast(39 - n))) != null);
    }
    // Pixels no picture could have are shown as they are, and don't upset the PNG.
    try testing.expectEqual(8, (try b.show(try b.home.file("bright", "<svg test:bright", then), 96)).?.width);

    // 5 s and it is over; meanwhile the others get theirs.
    const hang = try b.home.file("hang", "<svg test:hang", then);
    const spin = try b.home.file("spin", "<svg test:spin", then);
    b.t.begin();
    _ = try b.ask(hang, 96);
    _ = try b.ask(spin, 96);
    _ = try b.ask(good, 20);
    b.t.end();
    const start = sys.monoNs();
    try testing.expect(try data_tests.ready(b.t.fd, 2000));
    try testing.expect(b.t.take());
    try testing.expectEqual(null, try b.show(hang, 96));
    try testing.expectEqual(null, try b.show(spin, 96));
    const took = (sys.monoNs() - start) / std.time.ns_per_ms;
    try testing.expect(took > 4500 and took < 7000);
    // It isn't tried again, at any size.
    b.t.begin();
    try testing.expectEqual(null, try b.ask(hang, 96));
    try testing.expectEqual(null, try b.ask(hang, 700));
    try testing.expectEqual(0, b.t.asked.items.len);
    b.t.end();

    // Closing the window doesn't wait for one that hangs.
    const again = try b.home.file("again", "<svg test:hang", then);
    b.t.begin();
    _ = try b.ask(again, 96);
    b.t.end();
    sys.sleepNs(100 * std.time.ns_per_ms);
    const closing = sys.monoNs();
    b.deinit();
    try testing.expect(sys.monoNs() - closing < 400 * std.time.ns_per_ms);
    // No process left, dead or alive, and no descriptor.
    try testing.expect(!children());
    try testing.expectEqual(before, try data_tests.openFiles());
}
/// Whether any process of ours is left. Those that ended are put away.
fn children() bool {
    var status: i32 = 0;
    while (true) {
        const rc = linux.wait4(-1, &status, linux.W.NOHANG, null);
        if (linux.errno(rc) == .CHILD) return false;
        if (rc == 0) return true;
    }
}

test "thumbs: the helper can't reach anything" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    const i = (try b.show(try b.home.file("try", "<svg test:try", then), 256)).?;
    if (i.width != 1) std.debug.print("{d} things worked\n", .{i.width - 1});
    try testing.expectEqual(1, i.width);
    // And no more than 1 GB is its own.
    const room = (try b.show(try b.home.file("memory", "<svg test:memory", then), 256)).?;
    try testing.expect(room.width > 40 and room.width < 64);
}

test "thumbs: without a helper, a cache or room on the disk" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    const a = b.home.arena.allocator();
    const photo = try b.home.file("photo.png", try plain(a, 300, 300, .{ 9, 90, 200, 255 }), then);
    for ([_][:0]const u8{ "", "/nonexistent/buzz", "/usr/bin/true", "/usr/bin/cat" }) |program| {
        var t: thumbs.Thumbs = try .open(gpa, null, program);
        std.mem.swap(thumbs.Thumbs, &t, &b.t);
        defer {
            std.mem.swap(thumbs.Thumbs, &t, &b.t);
            t.deinit();
        }
        if (!std.mem.eql(u8, program, "/usr/bin/cat")) try testing.expectEqual(null, try b.show(photo, 96));
    }
    // Nowhere to keep pictures: they are shown all the same.
    var t: thumbs.Thumbs = try .open(gpa, null, reader ++ "");
    defer t.deinit();
    std.mem.swap(thumbs.Thumbs, &t, &b.t);
    try testing.expectEqual(96, (try b.show(photo, 96)).?.width);
    std.mem.swap(thumbs.Thumbs, &t, &b.t);

    // No file may grow past 100 bytes, as on a full disk: nothing half written is left.
    const ignore: linux.Sigaction = .{ .handler = .{ .handler = linux.SIG.IGN }, .mask = linux.sigemptyset(), .flags = 0 };
    var old: linux.Sigaction = undefined;
    _ = linux.sigaction(.XFSZ, &ignore, &old);
    defer _ = linux.sigaction(.XFSZ, &old, null);
    var was: linux.rlimit = undefined;
    _ = linux.getrlimit(.FSIZE, &was);
    var hand: thumbs.Hand = .{ .cache = try .join(&.{ b.home.path, ".cache/thumbnails" }), .helper = .{ .program = "" } };
    const uri: thumbs.Uri = .of(photo);
    const job: thumbs.Hand.Job = .{ .key = 0, .path = photo, .file = 0, .mtime = then, .size = 0, .px = 96 };
    const picture: @import("helper.zig").Picture = .{ .pixels = &@as([64]u32, @splat(0xff102030)), .width = 8, .height = 8 };
    _ = linux.setrlimit(.FSIZE, &.{ .cur = 100, .max = was.max });
    const full = hand.store(&uri, 1, job, picture);
    _ = linux.setrlimit(.FSIZE, &was);
    try testing.expectError(error.Failed, full);
    const large = try b.home.at(".cache/thumbnails/large");
    const fd = try fs.openDir(cwd, large, true);
    defer fs.close(fd);
    var names: fs.Names = .{ .fd = fd };
    try testing.expectEqual(null, try names.next());
    // Nor does a cache nothing can be written to keep a picture from being shown.
    _ = try sys.check(linux.fchmodat(cwd, large, 0o500));
    try testing.expectEqual(94, (try b.show(photo, 94)).?.width);
    sys.sleepNs(50 * std.time.ns_per_ms);
    _ = try sys.check(linux.fchmodat(cwd, large, 0o700));
    try testing.expect(!fs.exists(cwd, try b.kept("large", photo)));
}

test "thumbs: at most 32 MB, the longest unseen goes first, and never what is on the screen" {
    var t: thumbs.Thumbs = try .open(gpa, null, "");
    defer t.deinit();
    const path = "/nowhere";
    const bring = struct {
        /// As if the picture of file `n`, 1 MB of it, had just been made.
        fn bring(x: *thumbs.Thumbs, n: u32) !bool {
            const pixels = try std.heap.page_allocator.alloc(u32, 512 * 512);
            x.away.give(n, .{ .file = thumbs.fileKey(path, n, 1), .px = 512, .image = .{ .pixels = pixels, .width = 512, .height = 512 } });
            return x.take();
        }
    }.bring;
    for (0..40) |n| {
        t.begin();
        // The first one is always on the screen.
        try testing.expectEqual(n > 0, t.get(path, 0, 1, 512) != null);
        t.end();
        // The first was asked for: that there is no such file must not come after its picture.
        if (n == 0) {
            try testing.expect(try data_tests.ready(t.fd, 10_000));
            _ = t.take();
        }
        try testing.expect(try bring(&t, @intCast(n)));
        try testing.expect(t.held <= 32 << 20);
    }
    t.begin();
    try testing.expect(t.get(path, 0, 1, 512) != null);
    try testing.expectEqual(null, t.get(path, 1, 1, 512));
    try testing.expectEqual(null, t.get(path, 8, 1, 512));
    for (9..40) |n| try testing.expect(t.get(path, @intCast(n), 1, 512) != null);
    t.end();
    // All 32 are on the screen: there is no room, and asking again would never end.
    try testing.expect(!try bring(&t, 50));
    t.begin();
    for (0..40) |n| if (n == 0 or n > 8) try testing.expect(t.get(path, @intCast(n), 1, 512) != null);
    const asked = t.asked.items.len;
    try testing.expectEqual(null, t.get(path, 50, 1, 512));
    try testing.expectEqual(asked, t.asked.items.len);
    t.end();
    // With fewer on the screen there is.
    t.begin();
    t.end();
    t.begin();
    try testing.expectEqual(null, t.get(path, 50, 1, 512));
    try testing.expectEqual(1, t.asked.items.len);
    t.end();
    // Remembering files without a picture doesn't grow for ever either.
    for (100..12_000) |n| {
        t.away.give(n, .{ .file = n, .px = 96, .image = null });
        if (n % 100 == 0) {
            t.begin();
            t.end();
            _ = t.take();
        }
    }
    try testing.expect(t.files.count() <= 5001);
}

test "thumbs: which files can have one" {
    const can = thumbs.Thumbs.can;
    try testing.expect(can("a", "image/x-xcf") and can("a", "video/mp4") and can("a.pdf", "application/pdf") and can("a.PNG", null) and can("a.svg", null));
    try testing.expect(can("a", "application/vnd.oasis.opendocument.text"));
    try testing.expect(!can("a.txt", "text/plain") and !can("a.zip", "application/zip") and !can("a", null) and !can("a", "inode/directory"));
}
