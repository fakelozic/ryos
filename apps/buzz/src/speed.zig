//! `zig build speed -Doptimize=ReleaseSafe`: what a scroll, a move of the pointer and a click cost at full
//! HD and 4K, how long a whole redraw takes at 958×600, how long a folder
//! of 10,000 files takes to open, and how much memory a folder of 200 photos needs.

const std = @import("std");
const zui = @import("zui");
const bench = @import("bench.zig");
const fs = @import("shared").fs;
const layout = @import("layout.zig");
const View = layout.View;
const Screen = bench.Screen;
const draw = zui.draw;
const sys = zui.os.sys;
const linux = std.os.linux;

const width = 958;
const height = 600;

/// The middle and the worst of `times`, in milliseconds.
fn say(what: []const u8, times: []u64) void {
    std.mem.sort(u64, times, {}, std.sort.asc(u64));
    const ms: f64 = std.time.ns_per_ms;
    std.debug.print("  {s:<44}{d:>7.2} ms, at most {d:>6.2}\n", .{ what, @as(f64, @floatFromInt(times[times.len / 2])) / ms, @as(f64, @floatFromInt(times[times.len - 1])) / ms });
}

/// Every photo in the folder has a picture of its own, its longest side `long`, as the real ones
/// come: no two rows read the same memory.
fn photos(a: std.mem.Allocator, b: *bench.Bench, long: u32) !void {
    for (b.app.here.listing.items, 0..) |i, n| if (std.mem.endsWith(u8, i.name, ".jpg")) {
        const px = try a.alloc(u32, long * (long * 2 / 3));
        for (px, 0..) |*p, at| p.* = 0xff000000 | @as(u32, @truncate((at + n) *% 0x01030507)) >> 8;
        try b.fake.pictures.put(b.gpa, i.name, .{ .pixels = px, .width = long, .height = long * 2 / 3 });
    };
}

/// Draws it at both scales, a little further down each time, as when scrolling, or with the preview
/// a little wider, as when its edge is dragged.
fn redraws(gpa: std.mem.Allocator, b: *bench.Bench, what: []const u8, moves: enum { files, edge, drag }) !void {
    for ([_]u32{ 1, 2 }) |n| {
        const px = try gpa.alloc(u32, width * n * height * n);
        defer gpa.free(px);
        var canvas: draw.Canvas = .init(px, width * n, height * n, .argb8888, .whole(n));
        var pictures: std.heap.ArenaAllocator = .init(gpa);
        defer pictures.deinit();
        b.fake.pictures.clearAndFree(gpa);
        try photos(pictures.allocator(), b, 8);
        b.app.paint(&canvas, b.app.now);
        // As large as the app asks for them.
        b.fake.pictures.clearAndFree(gpa);
        if (b.fake.largest > 0) try photos(pictures.allocator(), b, b.fake.largest);
        // The first fill the caches.
        for (0..10) |_| b.app.paint(&canvas, b.app.now);
        var times: [60]u64 = undefined;
        var started: u64 = 0;
        for (&times, 0..) |*t, i| {
            if (moves == .edge) b.app.wide = @floatFromInt(200 + i * 5) else if (moves == .drag) {
                // From one row to the next, each of them another folder to ask the disk about.
                const l = b.app.layout();
                const at = b.row(i % 10);
                b.app.now += 16 * std.time.ns_per_ms;
                started = sys.monoNs();
                b.move(@min(at[0], l.items.right() - 80), at[1]);
            } else {
                b.app.here.target = @floatFromInt(i * 7);
                b.app.here.scroll.jump(b.app.here.target);
            }
            const at = if (moves == .drag) started else sys.monoNs();
            b.app.paint(&canvas, b.app.now);
            t.* = sys.monoNs() - at;
        }
        var buf: [64]u8 = undefined;
        say(try std.fmt.bufPrint(&buf, "{s}, {d}x, {d} pictures", .{ what, n, b.fake.asked }), &times);
    }
    b.fake.pictures.clearAndFree(gpa);
}

fn fill(a: std.mem.Allocator, folder: []const u8, files: usize, endings: []const []const u8) !void {
    try sys.makePath(folder, 0o755);
    for (0..files) |i| {
        const path = try a.printSentinel("{s}/file number {d}.{s}", .{ folder, i, endings[i % endings.len] }, 0);
        if (fs.ok(linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o644))) |fd| fs.close(@intCast(fd)) else |_| {}
    }
}

/// How much of this program is in memory now, in megabytes.
fn resident(a: std.mem.Allocator) !f64 {
    const fd: i32 = @intCast(try fs.ok(linux.open("/proc/self/statm", .{}, 0)));
    defer fs.close(fd);
    const buf = try a.alloc(u8, 256);
    var words = std.mem.tokenizeAny(u8, buf[0..try fs.ok(linux.read(fd, buf.ptr, buf.len))], " \n");
    _ = words.next();
    return @as(f64, @floatFromInt(try std.fmt.parseInt(u64, words.next().?, 10) * std.heap.pageSize())) / 1e6;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const a = init.arena.allocator();
    var here: [4096]u8 = undefined;
    const home = try a.print("{s}/.zig-cache/speed", .{try sys.currentFolder(&here)});
    const views = [_]struct { folder: []const u8, name: []const u8, view: View, rows: f32 = layout.usual_row }{
        .{ .folder = "Downloads", .name = "list", .view = .list },
        .{ .folder = "Downloads", .name = "grid", .view = .grid },
        .{ .folder = "Videos", .name = "photos, list", .view = .list },
        .{ .folder = "Videos", .name = "photos, grid", .view = .grid },
        .{ .folder = "many", .name = "columns", .view = .list },
        .{ .folder = "Videos", .name = "photos, small rows", .view = .list, .rows = 16 },
        .{ .folder = "Videos", .name = "photos, large rows", .view = .list, .rows = 64 },
    };
    const pictures = try a.print("{s}/Pictures", .{home});
    try fill(a, pictures, 200, &.{"jpg"});
    try fill(a, try a.print("{s}/Videos", .{home}), 1000, &.{"jpg"});
    for ([_][]const u8{ "Downloads", "many" }) |f| try fill(a, try a.print("{s}/{s}", .{ home, f }), 10_000, &.{ "jpg", "txt", "pdf", "zig", "tar.gz", "jpg", "flac", "mkv" });

    var b: bench.Bench = undefined;
    try b.init(gpa, pictures, &.{"/usr/share/icons"}, home);
    defer b.deinit();
    b.app.size = .{ width, height };
    b.app.now = 1 << 40;
    b.app.here.view = .grid;
    {
        // The window's two buffers, and what it draws.
        const px = try gpa.alloc(u32, 2 * width * height);
        defer gpa.free(px);
        var held: std.heap.ArenaAllocator = .init(gpa);
        defer held.deinit();
        try photos(held.allocator(), &b, 256);
        for (0..2) |n| {
            var canvas: draw.Canvas = .init(px[n * width * height ..][0 .. width * height], width, height, .argb8888, .whole(1));
            b.app.paint(&canvas, b.app.now);
        }
        std.debug.print("  200 photos in a grid, 256 pixels each: {d:.1} MB in memory\n", .{try resident(a)});
        b.fake.pictures.clearAndFree(gpa);
    }
    for ([_]struct { []const u8, View }{ .{ "Downloads", .list }, .{ "Videos", .list }, .{ "Videos", .grid } }) |x|
        try small(gpa, &b, try a.print("{s}/{s}", .{ home, x[0] }), if (x[1] == .grid) "photos, grid" else if (x[0][0] == 'V') "photos, list" else "list", x[1]);
    for (views) |v| {
        const folder = try a.print("{s}/{s}", .{ home, v.folder });
        var times: [15]u64 = undefined;
        for (&times) |*t| {
            const at = sys.monoNs();
            b.app.go(folder, .new);
            t.* = sys.monoNs() - at;
        }
        b.app.here.view = v.view;
        b.app.row_art = v.rows;
        b.app.now += std.time.ns_per_s;
        var buf: [64]u8 = undefined;
        say(try std.fmt.bufPrint(&buf, "{s}: open {d} files", .{ v.name, b.app.here.listing.items.len }), &times);
        // A photo, so that the preview beside the columns has one to show.
        _ = b.clickRow(0x110, 0);
        try redraws(gpa, &b, v.name, .files);
    }
    b.app.edging = .{ .off = 0, .was = null };
    try redraws(gpa, &b, "photos, preview's edge dragged", .edge);
    b.app.edging = null;
    // 500 files of 10,000 taken along, over one folder after another.
    b.app.wide = null;
    b.app.row_art = layout.usual_row;
    const downloads = try a.print("{s}/Downloads", .{home});
    for (0..30) |n| try sys.makePath(try a.print("{s}/folder {d}", .{ downloads, n }), 0o755);
    // Taken away again, or the next run would measure another folder.
    defer for (0..30) |n| {
        const path = a.printSentinel("{s}/folder {d}", .{ downloads, n }, 0) catch break;
        _ = std.os.linux.rmdir(path);
    };
    for ([_]View{ .list, .grid }) |view| {
        b.app.here.view = view;
        b.app.go(downloads, .new);
        for (100..600) |n| b.app.item(n).picked = true;
        b.app.here.target = b.app.layout().item(100).y - 200;
        b.app.here.scroll.jump(b.app.here.target);
        b.app.now += std.time.ns_per_s;
        const p = b.row(100);
        _ = b.button(0x110, true, p[0], p[1]);
        b.app.now += std.time.ns_per_s;
        const at = sys.monoNs();
        b.move(p[0] + 9, p[1]);
        std.debug.print("  {d} files taken hold of in {d:.2} ms\n", .{ b.app.drag.?.things.len, @as(f64, @floatFromInt(sys.monoNs() - at)) / std.time.ns_per_ms });
        b.app.here.target = 0;
        b.app.here.scroll.jump(0);
        try redraws(gpa, &b, if (view == .list) "list, 500 files dragged" else "grid, 500 files dragged", .drag);
        b.app.letGo();
    }
}

/// What one step of the wheel, the pointer going to the next row and a click cost the window.
fn small(gpa: std.mem.Allocator, b: *bench.Bench, folder: []const u8, name: []const u8, view: View) !void {
    b.app.size = .{ 1920, 1080 };
    defer b.app.size = .{ width, height };
    b.app.go(folder, .new);
    b.app.here.view = view;
    b.app.row_art = layout.usual_row;
    for ([_]u32{ 120, 240 }) |per120| {
        const scale: draw.Scale = .{ .per120 = per120 };
        var held: std.heap.ArenaAllocator = .init(gpa);
        defer held.deinit();
        b.fake.pictures.clearAndFree(gpa);
        try photos(held.allocator(), b, 8);
        var screen: Screen = .init(gpa);
        defer screen.deinit();
        b.app.here.target = 0;
        b.app.here.scroll.jump(0);
        b.app.now += std.time.ns_per_s;
        _ = try screen.show(&b.app, scale);
        b.fake.pictures.clearAndFree(gpa);
        if (b.fake.largest > 0) try photos(held.allocator(), b, b.fake.largest);
        for (0..10) |_| _ = try screen.show(&b.app, scale);
        for ([_][]const u8{ "scroll", "pointer", "click" }) |what| {
            var times: [120]u64 = undefined;
            var drawn: u64 = 0;
            for (&times, 0..) |*t, i| {
                b.app.now += 16 * std.time.ns_per_ms;
                const at = sys.monoNs();
                if (what[0] == 's') {
                    b.app.here.target += 12;
                    b.app.here.scroll.jump(b.app.here.target);
                } else {
                    const p = b.row(b.app.layout().across * 8 + i % 10);
                    if (what[0] == 'p') b.move(p[0], p[1]) else _ = b.click(0x110, p[0], p[1]);
                }
                drawn += try screen.show(&b.app, scale);
                t.* = sys.monoNs() - at;
            }
            var buf: [96]u8 = undefined;
            say(try std.fmt.bufPrint(&buf, "{s}, {s}, {s}: {d} % new", .{ if (per120 == 120) "full HD" else "4K", name, what, drawn * 100 / times.len / screen.px.len }), &times);
        }
    }
    b.fake.pictures.clearAndFree(gpa);
}
