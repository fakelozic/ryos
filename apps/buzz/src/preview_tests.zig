//! The preview with real pictures, made by the real helper: it stands still, whatever sizes of them
//! come and go.

const std = @import("std");
const zui = @import("zui");
const data_tests = @import("data_tests.zig");
const layout = @import("layout.zig");
const Counts = @import("counts.zig").Counts;
const Room = @import("app_tests.zig").Room;
const Starred = @import("starred.zig").Starred;
const Thumbs = @import("thumbs.zig").Thumbs;

const sys = zui.os.sys;
const testing = std.testing;
const gpa = testing.allocator;
const ms = std.time.ns_per_ms;

/// A room with everything beside the files as in a real window.
const Gallery = struct {
    r: Room,
    home: data_tests.Home,
    thumbs: Thumbs,
    counts: Counts,
    stars: Starred,
    scale: zui.draw.Scale = .one,
    /// The last frame.
    px: []u32 = &.{},
    width: usize = 0,

    fn init(g: *Gallery) !void {
        try g.r.init();
        g.home = try .init();
        g.thumbs = undefined;
        try g.open();
        g.counts = try .init(gpa, g.home.env);
        g.stars = .init(gpa, g.home.env);
        g.r.b.app.extras = .{ .gpa = gpa, .env = g.home.env, .thumbs = &g.thumbs, .counts = &g.counts, .stars = &g.stars };
        g.px = &.{};
        g.scale = .one;
    }
    fn open(g: *Gallery) !void {
        g.thumbs = try .open(gpa, try sys.appFolder(g.home.env, "XDG_CACHE_HOME", ".cache", "thumbnails"), @import("test_paths").reader ++ "");
    }
    fn deinit(g: *Gallery) void {
        gpa.free(g.px);
        g.r.deinit();
        g.stars.deinit();
        g.counts.deinit();
        g.thumbs.deinit();
        g.home.deinit();
    }

    fn draw(g: *Gallery) !void {
        const app = &g.r.b.app;
        const w, const h = g.scale.bufferSize(@trunc(app.size[0]), @trunc(app.size[1]));
        if (g.px.len != w * h) g.px = try gpa.realloc(g.px, w * h);
        g.width = w;
        var canvas: zui.draw.Canvas = .init(g.px, w, h, .argb8888, g.scale);
        app.paint(&canvas, app.now);
    }
    /// Takes in the pictures that come next; false when there are none to wait for.
    fn more(g: *Gallery) !bool {
        if (!g.thumbs.waiting) return false;
        if (!try data_tests.ready(g.thumbs.fd, 20_000)) return error.TooSlow;
        _ = g.thumbs.take();
        return true;
    }
    fn settle(g: *Gallery) !void {
        try g.draw();
        while (try g.more()) try g.draw();
    }

    /// The most sizes any one file has pictures of.
    fn sizes(g: *Gallery) usize {
        var n: usize = 0;
        var files = g.thumbs.files.valueIterator();
        while (files.next()) |f| n = @max(n, f.made.items.len);
        return n;
    }

    /// The preview's pixels, row by row.
    fn preview(g: *const Gallery, a: std.mem.Allocator) ![]const []const u32 {
        const r = g.r.b.app.layout().info.snap(g.scale);
        const rows = try a.alloc([]const u32, r.height());
        for (rows, @intCast(r.y0)..) |*row, y| row.* = try a.dupe(u32, g.px[y * g.width ..][@intCast(r.x0)..@intCast(r.x1)]);
        return rows;
    }
};

/// The first and the last row of the picture: from the first thing under the title to the first
/// empty row after it.
fn pictureIn(rows: []const []const u32, scale: zui.draw.Scale) [2]usize {
    const ground = rows[2][5];
    var y: usize = @trunc(34 * scale.factor());
    var out: [2]usize = undefined;
    for (&out, [_]bool{ true, false }) |*to, empty| {
        while (y < rows.len and std.mem.allEqual(u32, rows[y][5..], ground) == empty) y += 1;
        to.* = y;
    }
    return out;
}

/// A PNG of black and white checks, one bit a pixel: large ones are made and read quickly.
fn checks(a: std.mem.Allocator, w: u32, h: u32) ![]u8 {
    const flate = std.compress.flate;
    var z: std.Io.Writer.Allocating = try .initCapacity(a, 64 << 10);
    var c: flate.Compress = try .init(&z.writer, try a.alloc(u8, flate.max_window_len), .zlib, .level_1);
    const row = try a.alloc(u8, 1 + (w + 7) / 8);
    for (0..h) |y| {
        row[0] = 0;
        for (row[1..], 0..) |*b, x| b.* = if ((x / 12 + y / 90) % 2 == 0) 0xff else 0;
        try c.writer.writeAll(row);
    }
    try c.finish();
    var out: std.Io.Writer.Allocating = try .initCapacity(a, z.written().len + 100);
    const head: [2]u32 = .{ std.mem.nativeToBig(u32, w), std.mem.nativeToBig(u32, h) };
    try out.writer.writeAll("\x89PNG\r\n\x1a\n");
    for ([_][]const u8{ "IHDR", "IDAT", "IEND" }, [_][]const u8{ std.mem.asBytes(&head) ++ [_]u8{ 1, 0, 0, 0, 0 }, z.written(), "" }) |kind, body| {
        var crc: std.hash.Crc32 = .init();
        crc.update(kind);
        crc.update(body);
        try out.writer.writeInt(u32, @intCast(body.len), .big);
        try out.writer.writeAll(kind);
        try out.writer.writeAll(body);
        try out.writer.writeInt(u32, crc.final(), .big);
    }
    return out.toOwnedSlice();
}

test "the preview stands still while the slider moves, and while its picture is made" {
    var g: Gallery = undefined;
    try g.init();
    defer g.deinit();
    const b = &g.r.b;
    const app = &b.app;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // The first is wider than high by so much that its small pictures disagree the most.
    const sizes = [_][2]u32{ .{ 5640, 2160 }, .{ 611, 1801 }, .{ 1009, 997 }, .{ 40, 31 } };
    for (sizes, 0..) |s, i| try g.r.file(try a.print("z{d}.png", .{i}), try checks(a, s[0], s[1]));
    app.reload();
    // Where the width is what there is least of, and where the height is.
    const cases = [_]struct { zui.draw.Scale, f32, usize }{
        .{ .one, 1900, 0 },              .{ .{ .per120 = 150 }, 1900, 0 }, .{ .{ .per120 = 180 }, 1900, 0 }, .{ .whole(2), 1900, 0 },
        .{ .one, 958, 0 },               .{ .{ .per120 = 180 }, 958, 0 },  .{ .one, 958, 1 },                .{ .{ .per120 = 150 }, 958, 2 },
        .{ .{ .per120 = 180 }, 958, 1 }, .{ .whole(2), 958, 3 },
    };
    for (cases) |case| {
        const scale, const w, const i = case;
        g.scale = scale;
        app.size = .{ w, 400 };
        // As a new window finds them, with only the folder's own small pictures there.
        g.thumbs.deinit();
        try g.open();
        app.here.view = .grid;
        app.art = layout.stops[0];
        app.here.looking = false;
        app.here.listing.items[0].picked = false;
        app.here.cursor = null;
        try g.settle();
        _ = b.clickRow(0x110, app.rowNamed(try a.print("z{d}.png", .{i})).?);
        app.pointer = null;
        app.now += 1000 * ms;
        try g.draw();
        const first = try g.preview(a);
        const box = pictureIn(first, scale);
        try testing.expect(box[1] > box[0]);
        while (try g.more()) {
            try g.draw();
            const now = try g.preview(a);
            // It gets sharper where it is, and all round it nothing changes.
            for (first, now, 0..) |was, is, y| if (y < box[0] or y >= box[1]) try testing.expectEqualSlices(u32, was, is);
        }
        const last = try g.preview(a);
        try testing.expectEqual(box, pictureIn(last, scale));
        // A small one is no larger than it is.
        if (i == 3) try testing.expectEqual(@as(usize, @trunc(31 * scale.factor())), box[1] - box[0]);
        for ([_]layout.View{ .grid, .list }) |view| for (0..layout.stopsOf(view).len + 1) |n| {
            const stops = layout.stopsOf(view);
            app.here.view = view;
            (if (view == .grid) &app.art else &app.row_art).* = stops[n % stops.len];
            var going = true;
            while (going) : (going = try g.more()) {
                try g.draw();
                for (last, try g.preview(a)) |was, is| try testing.expectEqualSlices(u32, was, is);
            }
        };
        // Neither does the large preview move.
        app.peek = true;
        try g.draw();
        const card = app.card;
        while (try g.more()) {
            try g.draw();
            try testing.expectEqual(card, app.card);
        }
        app.peek = false;
        _ = arena.reset(.retain_capacity);
    }
}

test "a preview whose edge is dragged always shows its picture, made in a few sizes only" {
    var g: Gallery = undefined;
    try g.init();
    defer g.deinit();
    const b = &g.r.b;
    const app = &b.app;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    try g.r.file("z.png", try checks(a, 1500, 1000));
    app.reload();
    app.size = .{ 1100, 600 };
    _ = b.clickRow(0x110, app.rowNamed("z.png").?);
    app.now += 1000 * ms;
    try g.settle();
    const before = g.sizes();
    const from = app.layout().info.x + 3;
    _ = b.button(0x110, true, from, 300);
    var x = from;
    while (x > from - 300) : (x -= 3) {
        b.move(x, 300);
        // As it is drawn at once, before anything new has come.
        try g.draw();
        const rows = try g.preview(a);
        const box = pictureIn(rows, g.scale);
        const l = app.layout();
        // Wider, it is higher too, as long as the words under it have room.
        const high = @min((l.info.w - 31) / 1.5, 298);
        try testing.expectApproxEqAbs(high, @as(f32, @floatFromInt(box[1] - box[0])), 1.5);
        // Black and white, not the ground that stands there while there is none.
        const row = rows[(box[0] + box[1]) / 2];
        for ([_]u32{ 0xff000000, 0xffffffff }) |c| try testing.expect(std.mem.findScalar(u32, row, c) != null);
        // Some come in the middle of it.
        if (@mod(x - from, 30) == 0) _ = try g.more();
        _ = arena.reset(.retain_capacity);
    }
    while (try g.more()) try g.draw();
    try testing.expect(g.sizes() <= before + 3);
    // Let go, it is made once more, as large as it is now.
    _ = b.button(0x110, false, x, 300);
    try g.settle();
    try testing.expect(g.sizes() <= before + 4);
    const rows = try g.preview(a);
    const box = pictureIn(rows, g.scale);
    const row = rows[(box[0] + box[1]) / 2];
    // Each check is a third of a pixel to either side: sharp, not stretched.
    var grey: usize = 0;
    for (row[17 .. row.len - 17]) |c| grey += @intFromBool(c != 0xff000000 and c != 0xffffffff);
    try testing.expect(grey * 3 < row.len);
}
