//! Draws the file manager without a screen: `zig build shots -- DIR [WORD]` writes every picture
//! below whose name has WORD in it to DIR/NAME.png (default `zig-out/shots`). The window floats on
//! a page as large as the design's pictures, so the two can be laid over each other. The files are
//! made up, in `.zig-cache/shots`.

const std = @import("std");
const zui = @import("zui");
const about_tests = @import("about_tests.zig");
const app_mod = @import("app.zig");
const look = @import("look.zig");
const bench = @import("bench.zig");
const fs = @import("shared").fs;
const list = @import("list.zig");
const places = @import("places.zig");
const draw_mod = @import("draw.zig");
const symbols = @import("shared").signs;
const draw = zui.draw;
const sys = zui.os.sys;
const linux = std.os.linux;

const State = enum { home, downloads, grid, menu, columns, folder, notes, picked, rename, rename_grid, hover, question, note, progress, search, nothing, path, bare, sorting, more, places, deep, trash, trash_ask, trash_ask_one, recent, disk, empty, failed, peek, peek_text, box, many, preview, preview_grid, small_icons, large_icons, small_rows, large_rows, large_columns, narrow_preview, wide_preview, wide_columns, drag_list, drag_grid, drag_place, drag_pin, lift, drag_copy, drag_path, drag_beside, drag_none, drag_in, drag_in_grid, tabs, split, split_grid, split_drag, split_many, find_below, find_kinds, new_names, new_replace, new_bad, drives, drive_menu, drive_unlock, drive_ejects, archive, archive_grid, archive_menu, compress_menu, archive_unlock, tip_copy, tip_folder, tip_back, tip_size, symbols, open_with, open, open_many, open_folder, open_folders, save };

/// The Details window: what it shows, at which tab, and what is open in it.
const About = enum { photo, photo_metadata, folder, link, broken, broken_permissions, video, script, script_permissions, script_menu, folder_permissions, folder_changed, system, system_permissions, system_linux, many, many_permissions, link_permissions, script_linux, script_sum, hover };

/// The state, its picture's name, whether it is dark, the scale in 120ths and the window's size.
const Shot = struct { state: State, dark: bool = true, scale: u32 = 180, size: [2]u32 = .{ 958, 600 }, tag: []const u8 = "" };

/// Name, size in kB (0: a folder), and minutes since it was written: the design's.
const files = [_]struct { []const u8, u64, i64 }{
    .{ "Downloads/Fonts", 0, 46 },
    .{ "Downloads/Ryos assets", 0, 1810 },
    .{ "Downloads/Wallpapers", 0, 5580 },
    .{ "Downloads/Afterglow.jpg", 3200, 17 },
    .{ "Downloads/Boarding pass.pdf", 248, 1578 },
    .{ "Downloads/Field notes.md", 5, 155 },
    .{ "Downloads/Inter-4.1.zip", 31200, 4970 },
    .{ "Downloads/Night Drive.flac", 26700, 1765 },
    .{ "Downloads/Orbit.svg", 18, 8000 },
    .{ "Downloads/Screen recording.webm", 86400, 332 },
    .{ "Downloads/Soft light.png", 1800, 3020 },
    .{ "Downloads/zig-0.17.1.tar.xz", 53200, 15737 },
    .{ "Downloads/Wallpapers/Dark", 0, 1822 },
    .{ "Downloads/Wallpapers/Light", 0, 1911 },
    .{ "Downloads/Wallpapers/Flight.png", 2700, 5580 },
    .{ "Downloads/Wallpapers/Glass.jpg", 1360, 5581 },
    .{ "Downloads/Wallpapers/Petals.jpg", 4200, 5582 },
    .{ "Downloads/Wallpapers/Dark/A rather long name for a folder/and another/one", 0, 9 },
    .{ "Desktop", 0, 300 },
    .{ "Documents", 0, 400 },
    .{ "Music", 0, 500 },
    .{ "Pictures", 0, 600 },
    .{ "Videos", 0, 700 },
    .{ "Developer", 0, 800 },
};
const pictures = [_][]const u8{ "Afterglow.jpg", "Screen recording.webm", "Soft light.png", "Flight.png", "Glass.jpg", "Petals.jpg" };
const counts = .{ .{ "Fonts", 3 }, .{ "Ryos assets", 2 }, .{ "Wallpapers", 5 }, .{ "Downloads", 12 }, .{ "Dark", 3 }, .{ "Light", 2 }, .{ "Desktop", 3 }, .{ "Documents", 4 }, .{ "Music", 1 }, .{ "Pictures", 3 }, .{ "Videos", 1 }, .{ "Developer", 2 } };

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    const dir = if (args.len > 1) args[1] else "zig-out/shots";
    const only = if (args.len > 2) args[2] else "";
    try sys.makePath(dir, 0o755);
    var here: [4096]u8 = undefined;
    const home = try a.print("{s}/.zig-cache/shots/home", .{try sys.currentFolder(&here)});
    try furnish(a, home);
    try furnishMore(a, home);

    var all: std.ArrayList(Shot) = .empty;
    for ([_]bool{ true, false }) |dark| for ([_]State{ .home, .downloads, .grid, .menu, .columns }) |s| {
        for ([_]u32{ 120, 150, 180, 240 }) |scale| try all.append(a, .{ .state = s, .dark = dark, .scale = scale });
    };
    for ([_][2]u32{ .{ 800, 560 }, .{ 655, 520 }, .{ 520, 480 }, .{ 360, 400 } }) |size| for ([_]State{ .downloads, .grid, .columns, .menu, .deep, .save }) |s| {
        try all.append(a, .{ .state = s, .size = size, .tag = try a.print("-w{d}", .{size[0]}) });
    };
    for (std.enums.values(State)) |s| if (@backingInt(s) > @backingInt(State.columns)) for ([_]bool{ true, false }) |dark| {
        const chooser = @backingInt(s) >= @backingInt(State.open);
        try all.append(a, .{ .state = s, .dark = dark, .size = if (chooser) .{ 800, 560 } else .{ 958, 600 } });
    };
    for ([_]State{ .downloads, .columns }) |s| try all.append(a, .{ .state = s, .scale = 140 });
    // The places are larger in a large window.
    for ([_]bool{ true, false }) |dark| try all.append(a, .{ .state = .downloads, .dark = dark, .size = .{ 1400, 860 }, .scale = 120, .tag = "-w1400" });
    // Tall enough for what is at the foot of the side to stand apart.
    for ([_]bool{ true, false }) |dark| try all.append(a, .{ .state = .drives, .dark = dark, .size = .{ 958, 800 }, .tag = "-tall" });
    // What was made larger, wider or said, where there is less room, and at other scales.
    for ([_]State{ .small_rows, .large_rows, .large_columns, .narrow_preview, .wide_preview, .wide_columns, .tip_copy, .tip_folder, .tip_back }) |s| {
        for ([_][2]u32{ .{ 800, 560 }, .{ 655, 520 }, .{ 520, 480 }, .{ 360, 400 } }) |size| try all.append(a, .{ .state = s, .size = size, .tag = try a.print("-w{d}", .{size[0]}) });
        for ([_]u32{ 120, 240 }) |scale| try all.append(a, .{ .state = s, .scale = scale });
    }
    for ([_]State{ .drag_list, .drag_grid, .drag_place, .drag_copy, .drag_in }) |s| {
        try all.append(a, .{ .state = s, .size = .{ 360, 400 }, .tag = "-w360" });
        for ([_]bool{ true, false }) |dark| for ([_]u32{ 120, 150, 240 }) |scale| try all.append(a, .{ .state = s, .dark = dark, .scale = scale });
    }
    for ([_]bool{ true, false }) |dark| for ([_]u32{ 120, 150, 240 }) |scale| try all.append(a, .{ .state = .symbols, .dark = dark, .scale = scale });
    for (std.enums.values(About)) |s| for ([_]bool{ true, false }) |dark| for ([_]u32{ 120, 180 }) |scale| {
        const name = try a.print("details-{t}-{s}@{d}", .{ s, if (dark) "dark" else "light", scale });
        if (std.mem.find(u8, name, only) == null) continue;
        tell(init, home, s, dark, scale, try a.print("{s}/{s}.png", .{ dir, name })) catch |err| std.debug.print("{s}: {t}\n", .{ name, err });
    };
    for (all.items) |s| {
        const name = try a.print("{t}{s}-{s}@{d}", .{ s.state, s.tag, if (s.dark) "dark" else "light", s.scale });
        if (std.mem.find(u8, name, only) == null) continue;
        shoot(init, home, s, try a.print("{s}/{s}.png", .{ dir, name })) catch |err| std.debug.print("{s}: {t}\n", .{ name, err });
    }
}

fn furnish(a: std.mem.Allocator, home: []const u8) !void {
    const now: i64 = @intCast(sys.wallNs() / std.time.ns_per_s);
    try sys.makePath(home, 0o755);
    for ([_]bool{ false, true }) |folders| for (files) |f| {
        const path = try a.printSentinel("{s}/{s}", .{ home, f[0] }, 0);
        if (f[1] == 0) try sys.makePath(path, 0o755) else if (!folders) {
            try sys.makePath(std.fs.path.dirnamePosix(path).?, 0o755);
            const fd: linux.fd_t = @intCast(try fs.ok(linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o644)));
            defer fs.close(fd);
            // As large as it says, without taking the room.
            _ = try fs.ok(linux.ftruncate(fd, @intCast(f[1] * 1000)));
        }
        const at = now - f[2] * 60;
        _ = linux.utimensat(linux.AT.FDCWD, path, &.{ .{ .sec = at, .nsec = 0 }, .{ .sec = at, .nsec = 0 } }, 0);
    };
}

/// The files whose details are shown.
fn furnishMore(a: std.mem.Allocator, home: []const u8) !void {
    const exif = @import("exif.zig");
    var buf: [512]u8 = undefined;
    const Made = struct { []const u8, []const u8, u16 };
    var script: std.Io.Writer.Allocating = .init(a);
    try script.writer.writeAll("#!/bin/sh\n");
    for (0..94) |i| try script.writer.print("echo line {d}\n", .{i});
    for ([_]Made{
        .{ "Pictures/2560x1600.jpg", exif.sample(&buf, .big), 0o644 },
        .{ "Developer/check.sh", script.written(), 0o755 },
        .{ "Developer/real/tool", "\x7fELF\x02\x01\x01", 0o755 },
        .{ "Videos/A film with quite a long name, so that it takes up two lines (part one).mkv", "film", 0o644 },
    }) |f| {
        const path = try a.printSentinel("{s}/{s}", .{ home, f[0] }, 0);
        try sys.makePath(std.fs.path.dirnamePosix(path).?, 0o755);
        const fd: linux.fd_t = @intCast(try fs.ok(linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644)));
        defer fs.close(fd);
        try sys.writeAll(fd, f[1]);
        _ = try fs.ok(linux.fchmod(fd, f[2]));
    }
    _ = linux.symlinkat("real/tool", linux.AT.FDCWD, try a.printSentinel("{s}/Developer/tool", .{home}, 0));
    _ = linux.symlinkat("/home/someone/.local/share/some-agent/versions/2026.01.02-abcdef0/some-agent", linux.AT.FDCWD, try a.printSentinel("{s}/Developer/agent", .{home}, 0));
}

/// A picture of soft colours, `n` of the made-up ones.
fn paintPicture(gpa: std.mem.Allocator, n: usize, long: u32) !draw.canvas.Image {
    const w = if (n % 3 == 2) long * 2 / 3 else long;
    const h = if (n % 3 == 0) long * 2 / 3 else long;
    const px = try gpa.alloc(u32, w * h);
    const from = [_][3]f32{ .{ 0.42, 0.30, 0.62 }, .{ 0.05, 0.10, 0.08 }, .{ 0.75, 0.66, 0.55 }, .{ 0.18, 0.40, 0.55 }, .{ 0.30, 0.30, 0.38 }, .{ 0.30, 0.55, 0.90 } };
    for (0..h) |y| for (0..w) |x| {
        const u = @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(w));
        const v = @as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(h));
        const wave = 0.5 + 0.5 * @sin(9 * u + 5 * @cos(7 * v + 3 * u));
        var c: u32 = 0xff;
        for (from[n % from.len]) |k| c = c << 8 | @as(u32, @trunc(255 * std.math.clamp(k * (0.55 + 0.6 * wave) + 0.12 * v, 0, 1)));
        px[y * w + x] = c;
    };
    return .{ .pixels = px, .width = w, .height = h };
}

fn shoot(init: std.process.Init, home: []const u8, s: Shot, path: []const u8) !void {
    const gpa = init.gpa;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var b: bench.Bench = undefined;
    try b.init(gpa, home, &.{"/usr/share/icons"}, home);
    defer b.deinit();
    // The ones made up for a picture never end.
    defer b.worker.held.clearRetainingCapacity();
    // Sizes and paths in the desktop's own monospace font; without one, in Inter.
    b.fonts.count -= 1;
    if (zui.text.desktop.load(&b.fonts, .of(init.minimal.environ), &.{.{ .kind = .mono }}, std.time.ns_per_s)) |_| {} else |_| {}
    const app = &b.app;
    app.now = 1 << 40;
    app.look.dark = s.dark;
    app.size = .{ @floatFromInt(s.size[0]), @floatFromInt(s.size[1]) };
    for (pictures, 0..) |name, i| try b.fake.pictures.put(gpa, name, try paintPicture(a, i, 440));
    inline for (counts) |c| try b.fake.counts.put(gpa, c[0], c[1]);
    try b.fake.openings.put(gpa, "Field notes.md", "Field notes\n\nFriday, 18 December\n\nTake the early train to the coast. Bring a wide lens, spare batteries and the small tripod.");
    try b.fake.kinds.put(gpa, "Flight.png", "PNG image");
    b.fake.space = .{ .free = 184_000_000_000, .total = 512_000_000_000 };
    try pose(&b, a, home, s.state);
    app.now += std.time.ns_per_s; // whatever moved has come to rest

    // The window floats on the design's page.
    const scale: draw.Scale = .{ .per120 = s.scale };
    const dev = scale.bufferSize(s.size[0], s.size[1]);
    const px = try a.alloc(u32, dev[0] * dev[1]);
    var canvas: draw.Canvas = .init(px, dev[0], dev[1], .argb8888, scale);
    // Twice: the large preview takes its size from the first.
    for (0..2) |_| app.paint(&canvas, app.now);
    if (s.state == .symbols) sheet(&canvas, &look.colors(app.look));
    const chrome: zui.surface.Chrome = .{ .outline = null };
    var cut = chrome;
    cut.cutCorners(px, dev[0], dev[1], scale, s.size, &.{draw.DeviceRect.whole(dev[0], dev[1])});
    const page = scale.bufferSize(s.size[0] + 102, s.size[1] + 80);
    const ox: usize = scale.bufferSize(52, 18)[0];
    const oy: usize = scale.bufferSize(52, 18)[1];
    const back: u32 = if (s.dark) 0xff26272b else 0xffe5e6e8;
    const rgba = try a.alloc(u8, page[0] * page[1] * 4);
    for (0..page[1]) |y| for (0..page[0]) |x| {
        const c = if (x >= ox and y >= oy and x - ox < dev[0] and y - oy < dev[1]) px[(y - oy) * dev[0] + x - ox] else 0;
        for ([_]u5{ 16, 8, 0 }, 0..) |shift, i| rgba[(y * page[0] + x) * 4 + i] = @intCast(@min(255, ((c >> shift) & 255) + ((back >> shift) & 255) * (255 - (c >> 24)) / 255));
        rgba[(y * page[0] + x) * 4 + 3] = 255;
    };
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = try draw.png.encode(a, page[0], page[1], rgba) });
}

fn tell(init: std.process.Init, home: []const u8, what: About, dark: bool, per120: u32, path: []const u8) !void {
    const gpa = init.gpa;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var r: about_tests.Room = undefined;
    try r.init(gpa, home, .of(init.minimal.environ), &.{"/usr/share/icons"});
    defer r.deinit();
    r.fonts.count -= 1;
    if (zui.text.desktop.load(&r.fonts, .of(init.minimal.environ), &.{.{ .kind = .mono }}, std.time.ns_per_s)) |_| {} else |_| {}
    const v = &r.v;
    v.look.dark = dark;
    const at = struct {
        fn at(b: std.mem.Allocator, h: []const u8, rel: []const u8) ![:0]const u8 {
            return b.printSentinel("{s}/{s}", .{ h, rel }, 0);
        }
    }.at;
    const script = try at(a, home, "Developer/check.sh");
    const paths: []const [:0]const u8 = switch (what) {
        .photo, .photo_metadata => &.{try at(a, home, "Pictures/2560x1600.jpg")},
        .folder, .folder_permissions, .folder_changed => &.{try at(a, home, "Downloads")},
        .link, .link_permissions => &.{try at(a, home, "Developer/tool")},
        .broken, .broken_permissions => &.{try at(a, home, "Developer/agent")},
        .video => &.{try at(a, home, "Videos/A film with quite a long name, so that it takes up two lines (part one).mkv")},
        .script, .script_permissions, .script_menu, .script_linux, .script_sum, .hover => &.{script},
        .system, .system_permissions, .system_linux => &.{"/usr/bin/ls"},
        .many, .many_permissions => &.{ try at(a, home, "Downloads/Afterglow.jpg"), try at(a, home, "Downloads/Soft light.png"), script },
    };
    if (what == .photo or what == .photo_metadata) v.picture = try paintPicture(a, 0, 1200);
    try v.show(paths);
    r.settle();
    r.paint();
    switch (what) {
        .photo_metadata => r.press(.meta),
        .broken_permissions, .script_permissions, .system_permissions, .many_permissions, .link_permissions => r.press(.{ .tab = 1 }),
        .script_menu, .hover => {
            r.press(.{ .tab = 1 });
            r.paint();
            if (what == .script_menu) r.press(.{ .choice = 1 }) else r.over(.{ .who = 1 });
        },
        .folder_permissions, .folder_changed => {
            r.press(.{ .tab = 1 });
            if (what == .folder_changed) {
                r.paint();
                r.press(.{ .choice = 2 });
                r.paint();
                r.press(.{ .set = 0 });
                r.paint();
                _ = try fs.ok(linux.fchmodat(linux.AT.FDCWD, paths[0], 0o755));
            }
        },
        .system_linux, .script_linux, .script_sum => {
            r.press(.{ .tab = 2 });
            r.paint();
            if (what == .script_sum) r.press(.sum);
            r.settle();
            r.paint();
            r.over(.{ .line = if (what == .script_linux) 8 else 1 });
        },
        else => {},
    }
    r.paint();
    v.now += std.time.ns_per_s;
    const size = v.size();
    const scale: draw.Scale = .{ .per120 = per120 };
    const dev = scale.bufferSize(size[0], size[1]);
    const px = try a.alloc(u32, dev[0] * dev[1]);
    var canvas: draw.Canvas = .init(px, dev[0], dev[1], .argb8888, scale);
    for (0..2) |_| v.paint(&canvas, v.now + std.time.ns_per_s);
    const rgba = try a.alloc(u8, dev[0] * dev[1] * 4);
    for (px, 0..) |c, i| {
        for ([_]u5{ 16, 8, 0 }, 0..) |shift, j| rgba[i * 4 + j] = @truncate(c >> shift);
        rgba[i * 4 + 3] = 255;
    }
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = try draw.png.encode(a, dev[0], dev[1], rgba) });
}

/// Every symbol as it is used: 14, 16 and 20 pixels wide, and once large.
fn sheet(canvas: *draw.Canvas, c: *const look.Palette) void {
    canvas.clear(canvas.whole(), c.canvas);
    for (std.enums.values(symbols.Name), 0..) |name, i| {
        const x: f32 = @floatFromInt(20 + i % 6 * 156);
        const y: f32 = @floatFromInt(14 + i / 6 * 72);
        var at = x;
        for ([_]f32{ 14, 16, 20, 48 }) |size| {
            symbols.stroke(canvas, name, .{ .x = at, .y = y + @round((56 - size) / 2), .w = size, .h = size }, c.label);
            at += size + 10;
        }
    }
}

/// Brings the window into the state.
fn pose(b: *bench.Bench, a: std.mem.Allocator, home: []const u8, state: State) !void {
    const app = &b.app;
    const downloads = try a.print("{s}/Downloads", .{home});
    const wallpapers = try a.print("{s}/Wallpapers", .{downloads});
    if (state != .home) app.go(switch (state) {
        .grid, .rename_grid, .small_icons => home,
        .columns, .folder, .large_columns, .wide_columns, .drag_beside => wallpapers,
        .notes => try a.print("{s}/Fonts", .{downloads}),
        .deep => try a.print("{s}/Dark/A rather long name for a folder/and another/one", .{wallpapers}),
        .trash, .trash_ask, .trash_ask_one => list.trash_path,
        .recent => list.recent_path,
        .disk => "/",
        .empty => try a.print("{s}/Fonts", .{downloads}),
        else => downloads,
    }, .new);
    app.now += std.time.ns_per_s;
    switch (state) {
        .home, .downloads, .folder, .deep, .empty, .trash => {},
        .trash_ask, .trash_ask_one => {
            // Three things that were thrown away.
            for ([_][]const u8{ "/.local", "/.local/share" }) |n| _ = linux.mkdir(try a.printSentinel("{s}{s}", .{ home, n }, 0), 0o755);
            for ([_][]const u8{ "", "/files", "/info", "/files/Old wallpapers" }) |n| _ = linux.mkdir(try a.printSentinel("{s}{s}", .{ b.trash_home, n }, 0), 0o755);
            for ([_][]const u8{ "/files/Boarding pass.pdf", "/files/holiday.jpg" }) |n| _ = linux.close(@intCast(linux.open(try a.printSentinel("{s}{s}", .{ b.trash_home, n }, 0), .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o644)));
            app.go(downloads, .new);
            app.go(list.trash_path, .new);
            if (state == .trash_ask) {
                _ = app.act(.empty);
            } else {
                app.pickName("Boarding pass.pdf");
                _ = app.act(.erase);
            }
        },
        .grid => {
            app.here.view = .grid;
            app.pickName("Downloads");
        },
        .tabs, .split, .split_grid, .split_drag, .split_many => {
            if (state == .tabs or state == .split_many) {
                app.openTab(try a.print("{s}/Pictures", .{home}), true);
                app.openTab(wallpapers, true);
            }
            if (state == .tabs) {
                const r = draw_mod.find(app, .{ .tab = 0 }).?;
                b.move(r.x + 30, r.y + 18);
                return;
            }
            _ = app.act(.split);
            app.go(if (state == .split_many) downloads else wallpapers, .new);
            app.turn();
            if (state == .split_grid) for (app.tabs.items[app.tab].sides) |p| {
                p.?.view = .grid;
            };
            app.pickName(if (state == .split_many) "Glass.jpg" else "Soft light.png");
            if (state == .split_drag) {
                const l = app.layoutOf(app.other().?);
                const from = b.row(app.rowNamed("Soft light.png").?);
                _ = b.button(0x110, true, from[0] - 100, from[1]);
                app.now += 150 * std.time.ns_per_ms;
                b.move(from[0] - 80, from[1]);
                const to = l.item(0);
                b.move(to.x + to.w / 2, to.y + to.h / 2);
                app.now += 300 * std.time.ns_per_ms;
            }
        },
        .find_below, .find_kinds => {
            b.write(if (state == .find_below) ".jpg" else "g");
            for (0..200) |_| {
                app.hear();
                if (app.looking() != .on) break;
                sys.sleepNs(5 * std.time.ns_per_ms);
            }
            app.hear();
            if (state == .find_kinds) _ = b.clickOn(.kinds);
        },
        .menu => {
            app.pickName("Ryos assets");
            app.fileMenu(&.{ "Text Editor", "Image Viewer" }, .{ @min(app.size[0] * 0.5, 368), 242 });
        },
        .columns => app.pickName("Flight.png"),
        .preview, .preview_grid => {
            if (state == .preview_grid) app.here.view = .grid;
            _ = b.clickRow(0x110, app.rowNamed("Afterglow.jpg").?);
            app.pointer = null;
        },
        .small_icons, .large_icons => {
            app.here.view = .grid;
            const s = draw_mod.find(app, .art).?;
            b.press(0x110, s.x + s.w * @as(f32, if (state == .small_icons) 0 else 0.8), s.y + s.h / 2);
        },
        .small_rows, .large_rows, .large_columns => {
            app.row_art = if (state == .small_rows) 16 else 64;
            app.pickName(if (state == .large_columns) "Glass.jpg" else "Soft light.png");
        },
        .narrow_preview, .wide_preview, .wide_columns => {
            app.wide = if (state == .narrow_preview) 160 else 460;
            app.pickName(if (state == .wide_columns) "Glass.jpg" else "Afterglow.jpg");
            app.here.looking = true;
        },
        .tip_copy, .tip_folder, .tip_back, .tip_size => {
            app.pickName("Orbit.svg");
            // In a narrow window some of the buttons are only in the menu.
            const r = draw_mod.find(app, switch (state) {
                .tip_copy => .copy,
                .tip_folder => .folder,
                .tip_size => .art,
                else => .back,
            }) orelse draw_mod.find(app, .more).?;
            b.move(r.x + r.w / 2, r.y + r.h / 2);
        },
        .symbols => {},
        // From another window.
        .drag_in, .drag_in_grid => {
            if (state == .drag_in_grid) app.here.view = .grid;
            app.pickName("Soft light.png");
            std.debug.assert(app.welcome(&.{try a.printSentinel("{s}/Glass.jpg", .{wallpapers}, 0)}, app.now));
            app.drag.?.sure = true;
            const l = app.layout();
            app.carriedTo(.{ l.items.x + l.items.w / 2, l.items.bottom() - 40 }, app.now);
        },
        .drag_pin, .lift => {
            for ([_][]const u8{ "Fonts", "Wallpapers" }) |n| app.extras.pin(try a.print("{s}/{s}", .{ downloads, n }), true);
            app.places = try @import("places.zig").all(b.arena.allocator(), home, home, &.{}, &.{}, app.extras.pinned(b.arena.allocator()), .empty);
            app.go(downloads, .new);
            const l = app.layout();
            const to: [2]f32 = .{ 90, app.pinEdge(&l, if (state == .lift) 0 else 1).y + 1 };
            const p: [2]f32 = if (state == .lift) .{ 90, app.pinEdge(&l, 2).y - 15 } else b.row(app.rowNamed("Ryos assets").?);
            app.now += std.time.ns_per_s;
            _ = b.button(0x110, true, p[0], p[1]);
            app.now += 200 * std.time.ns_per_ms;
            b.move(p[0] + 9, p[1]);
            b.move(to[0], to[1]);
        },
        .drag_list, .drag_grid, .drag_place, .drag_copy, .drag_path, .drag_beside, .drag_none => {
            if (state == .drag_grid) {
                app.here.view = .grid;
                app.go(downloads, .new);
            }
            if (state == .drag_copy) for ([_][]const u8{ "Boarding pass.pdf", "Field notes.md", "Soft light.png" }) |n| {
                app.item(app.rowNamed(n).?).picked = true;
            };
            const from = app.rowNamed(if (state == .drag_beside) "Glass.jpg" else if (state == .drag_none) "Orbit.svg" else if (app.size[0] < 400) "Afterglow.jpg" else "Soft light.png").?;
            app.here.cursor = from;
            const p = b.row(from);
            const f: [2]f32 = .{ p[0] - @as(f32, if (app.here.view == .grid or app.size[0] < 400) 0 else 120), p[1] };
            _ = b.button(0x110, true, f[0], f[1]);
            const r = switch (state) {
                .drag_place => draw_mod.find(app, .{ .go = try a.print("{s}/Pictures", .{home}) }) orelse draw_mod.find(app, .{ .go = home }).?,
                .drag_path => draw_mod.find(app, .{ .go = home }).?,
                .drag_beside => draw_mod.find(app, .{ .beside = 1 }).?,
                .drag_none => app.layout().item(5),
                else => app.layout().item(app.rowNamed(if (state == .drag_grid) "Ryos assets" else "Wallpapers").?),
            };
            const at: [2]f32 = .{ r.x + r.w * @as(f32, if (state == .drag_grid) 0.55 else if (state == .drag_place or state == .drag_beside) 0.45 else 0.3), r.y + r.h * 0.55 };
            app.now += std.time.ns_per_s;
            b.move((f[0] + at[0]) / 2, (f[1] + at[1]) / 2);
            b.move(at[0], at[1]);
            app.mods = .{ .ctrl = state == .drag_copy };
        },
        .open_with => {
            app.pickName("Afterglow.jpg");
            app.fileMenu(&.{ "Glance", "Gwenview", "Krita", "Firefox" }, .{ 330, 200 });
            for ([_]zui.input.Key{ .down, .down, .right, .down }) |k| b.key(k, false);
        },
        .notes => {
            app.go(downloads, .new);
            app.here.place = null; // as if it were no place, to have its preview
            const above = try list.folders(a, home, false);
            app.here.beside = .{ .arena = .init(b.gpa), .names = above };
            app.pickName("Field notes.md");
        },
        .picked => {
            for ([_]usize{ 3, 4, 5, 7 }) |r| app.item(r).picked = true;
            app.here.cursor = 7;
        },
        .rename, .rename_grid => {
            if (state == .rename_grid) app.here.view = .grid;
            app.pickName(if (state == .rename) "Boarding pass.pdf" else "Documents");
            b.key(.f2, false);
        },
        .new_names, .new_replace, .new_bad => {
            for (0..app.here.order.items.len) |r| if (!app.item(r).folder) {
                app.item(r).picked = true;
            };
            b.key(.f2, false);
            const m = app.many.?;
            if (state == .new_replace) {
                m.swap();
                m.find.put(b.gpa, "o");
                m.with.put(b.gpa, "0");
                m.second = true;
            } else {
                m.line.put(b.gpa, "Coast ");
                m.add(.number);
                if (state == .new_bad) {
                    m.line.set(b.gpa, "a/b", 0);
                }
            }
            m.work();
        },
        .hover => b.move(300, 150),
        .question => app.ask = question("Boarding pass.pdf is already here", &.{ "Keep both", "Replace", "Cancel" }),
        .note => {
            app.can_paste = true;
            app.pickName("Orbit.svg");
            app.say("holiday.jpg is in the trash", .{}, true);
        },
        .progress => {
            // As if they went on: nothing is copied for a picture.
            const Made = struct { []const u8, u64, u64, ?u64 };
            for ([_]Made{ .{ "Photos 2026", 12_400_000_000, 19_300_000_000, 1 }, .{ "ryos-live.iso", 700_000_000, 1_800_000_000, 1 }, .{ "release-1.4.zip", 0, 96_500_000, null } }, 1..) |m, id| {
                const h = try a.create(@import("jobs.zig").Worker.Held);
                const paths = try a.dupe([]const u8, &.{ m[0], try a.print("/run/media/backup/{s}", .{m[0]}) });
                h.* = .{ .id = @intCast(id), .arena = .init(a), .job = .{ .copy = .{ .from = &.{}, .to = "/run/media/Backup" } }, .paths = paths, .reads = 1, .disks = &.{@intCast(@min(id, 2))}, .since = m[3] };
                h.progress.done.raw = m[1];
                h.progress.total.raw = m[2];
                try b.worker.held.append(b.gpa, h);
            }
            app.transfers.open = true;
            for (0..40) |i| {
                app.now += 500 * std.time.ns_per_ms;
                const wave: u64 = @trunc(1000 + 300 * @sin(@as(f32, @floatFromInt(i)) / 4));
                for (b.worker.held.items[0..2], [_]u64{ 90_000, 17_000 }) |h, pace| h.progress.done.raw += pace * (wave + @as(u64, if (i > 22 and i < 28) 0 else 400));
                app.transfers.look(app.worker, app.now);
            }
            b.worker.held.items[0].progress.done.raw = 12_400_000_000;
            b.worker.held.items[1].progress.done.raw = 700_000_000;
        },
        .archive, .archive_grid, .archive_menu => {
            app.view = if (state == .archive_grid) .grid else .list;
            app.here.view = app.view;
            const things = [_]@import("archive.zig").Index.Entry{
                .{ .name = "assets/fonts/Inter.ttf", .folder = false, .link = false, .size = 804_000, .mtime = 1_790_000_000 },
                .{ .name = "assets/images/coast.jpg", .folder = false, .link = false, .size = 2_400_000, .mtime = 1_790_000_000 },
                .{ .name = "assets/images/hills.jpg", .folder = false, .link = false, .size = 1_900_000, .mtime = 1_790_000_000 },
                .{ .name = "assets/index.html", .folder = false, .link = false, .size = 3_100, .mtime = 1_790_000_000 },
                .{ .name = "assets/Inter.ttf", .folder = false, .link = false, .size = 804_000, .mtime = 1_790_000_000 },
                .{ .name = "assets/cover.png", .folder = false, .link = false, .size = 1_200_000, .mtime = 1_790_000_000 },
            };
            const x = try std.heap.smp_allocator.create(@import("archive.zig").Index);
            x.* = .{ .arena = .init(std.heap.smp_allocator), .path = try a.printSentinel("{s}/release-1.4.zip", .{downloads}, 0), .entries = try a.dupe(@import("archive.zig").Index.Entry, &things) };
            try zui.os.private_file.replace(x.path, "");
            const info = try @import("shared").fs.infoAt(std.os.linux.AT.FDCWD, x.path, 0);
            x.mtime = info.mtime.sec;
            x.ino = info.ino;
            app.here.index = x;
            app.go(try a.print("{s}/assets", .{x.path}), .new);
            app.pickName("cover.png");
            if (state == .archive_menu) {
                const p = b.row(app.here.cursor.?);
                _ = b.click(0x111, p[0], p[1]);
                app.fileMenu(&.{}, p);
            }
        },
        .compress_menu => {
            app.go(downloads, .new);
            for (app.here.listing.items) |*i| i.picked = i.folder;
            app.fileMenu(&.{}, .{ 420, 120 });
        },
        .archive_unlock => {
            app.go(downloads, .new);
            app.unlock = try @import("unlock.zig").Unlock.create(b.gpa, "/x", "taxes 2025.zip");
            b.write("quiet river");
        },
        .drives, .drive_menu, .drive_unlock, .drive_ejects => {
            const Drive = @import("drives.zig").Drive;
            const list_ = try a.dupe(Drive, &.{
                .{ .block = "/a", .name = "Backup", .kind = .usb, .path = "/run/media/anna/Backup", .leaves = true },
                .{ .block = "/b", .name = "64 GB drive", .kind = .usb, .leaves = true, .locked = true },
                .{ .block = "/c", .name = "32 GB card", .kind = .card, .leaves = true },
                .{ .block = "/d", .name = "Summer 2019", .kind = .disc, .leaves = true, .path = "/run/media/anna/Summer 2019" },
            });
            app.places = try @import("places.zig").all(a, home, home, &.{}, list_, &.{}, .empty);
            app.go(downloads, .new);
            const l = app.layout();
            var groups: [@import("places.zig").most]@import("layout.zig").Group = undefined;
            const row = l.placeAt(app.groups(&groups), app.places.len - 5);
            switch (state) {
                .drives => b.move(row.right() - 18, row.y + row.h / 2),
                .drive_menu => _ = b.click(0x111, row.x + 60, row.y + row.h / 2),
                .drive_unlock => {
                    _ = b.click(0x110, row.x + 60, row.bottom() + row.h / 2);
                    b.write("quiet river");
                },
                else => {
                    const h = try a.create(@import("jobs.zig").Worker.Held);
                    h.* = .{ .id = 1, .arena = .init(a), .job = .{ .eject = .{ .block = "/a", .name = "Backup", .path = "/run/media/anna/Backup" } }, .paths = &.{"/run/media/anna/Backup"}, .disks = &.{}, .since = 1 };
                    h.progress.done.raw = 1_460_000_000;
                    h.progress.total.raw = 1_800_000_000;
                    try b.worker.held.append(b.gpa, h);
                    app.transfers.open = true;
                    app.transfers.look(app.worker, app.now);
                },
            }
        },
        .search => b.write("in"),
        .nothing => b.write("winter"),
        .path => b.key(.l, true),
        .bare => {
            _ = b.clickOn(.panes);
            app.pointer = null;
        },
        .sorting, .more => _ = b.clickOn(if (state == .more) .more else .sorting),
        .places => {
            _ = b.clickOn(.panes);
            _ = b.clickOn(.more);
            b.key(.down, false);
            b.key(.down, false);
            b.key(.enter, false);
        },
        .recent => {
            b.fake.recents = try a.dupe(list.Entry, &.{ .{ .path = try a.printSentinel("{s}/Afterglow.jpg", .{downloads}, 0), .when = @intCast(sys.wallNs() / std.time.ns_per_s - 600) }, .{ .path = try a.printSentinel("{s}/Glass.jpg", .{wallpapers}, 0), .when = @intCast(sys.wallNs() / std.time.ns_per_s - 90000) } });
            app.reload();
        },
        .disk => {},
        .failed => {
            app.go("/", .new);
            app.go("/root", .new);
        },
        .peek, .peek_text => {
            app.pickName(if (state == .peek) "Afterglow.jpg" else "Field notes.md");
            app.peek = true;
        },
        .box => {
            app.size[1] = 900;
            app.sweep = .{ 700, 560 };
            b.move(240, 200);
            _ = b.app.mouse(&.{ .surface = 1, .x = 250, .y = 330, .moved = true }, app.now);
            app.size[1] = 600;
        },
        .many => app.go("/usr/bin", .new),
        .open, .open_many, .open_folder, .open_folders, .save => {
            var c: app_mod.Choose = .{ .kind = switch (state) {
                .open => .open,
                .open_many => .many,
                .open_folder => .folder,
                .open_folders => .folders,
                else => .save,
            }, .accept = if (state == .save) "Save" else "Open", .typing = state == .save, .filters = &.{ .{ .name = "All pictures", .kinds = &.{"image/*"} }, .{ .name = "Everything", .globs = &.{"*"} } } };
            c.name.set(b.gpa, "Beach at dusk.jpg", 13);
            app.choosing = c;
            app.go(app.here.listing.path, .same);
            if (state == .open_many) for ([_]usize{ 3, 4 }) |r| {
                app.item(r).picked = true;
            };
        },
    }
}

fn question(words: []const u8, answers: []const []const u8) app_mod.Ask {
    var ask: app_mod.Ask = .{ .answers = answers, .about = .clash, .len = words.len };
    @memcpy(ask.words[0..words.len], words);
    return ask;
}
