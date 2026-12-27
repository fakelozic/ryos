//! The Details window without a screen.

const std = @import("std");
const zui = @import("zui");
const about = @import("about.zig");
const facts = @import("facts.zig");
const fs = @import("shared").fs;
const places = @import("places.zig");
const Icons = @import("icons.zig").Icons;
const Types = @import("types.zig").Types;

const About = about.About;
const Hit = about.Hit;
const input = zui.input;
const linux = std.os.linux;
const sys = zui.os.sys;
const text = zui.text;
const testing = std.testing;
const Home = @import("data_tests.zig").Home;

/// The window, and a pointer and keys to use it with. Make it in place.
pub const Room = struct {
    gpa: std.mem.Allocator,
    fonts: text.Fonts = .{},
    cache: text.GlyphCache,
    renderer: text.Renderer,
    types: Types,
    icons: Icons,
    arena: std.heap.ArenaAllocator,
    v: About,
    px: []u32 = &.{},
    scale: zui.draw.Scale = .{ .per120 = 180 },
    shown: bool = false,

    pub fn init(r: *Room, gpa: std.mem.Allocator, home: []const u8, env: sys.Environ, icons: []const []const u8) !void {
        r.* = .{ .gpa = gpa, .cache = try .init(gpa, .{}), .renderer = undefined, .types = .load(gpa, &.{"/usr/share"}), .icons = .init(gpa, .{ .dirs = icons }, "Papirus-Dark", null), .arena = .init(gpa), .v = undefined };
        for ([_]f32{ 430, 450, 550, 570, 430 }) |w| _ = try r.fonts.addVariable(zui.ui.fonts.inter_variable, &.{.wght(w)});
        r.renderer = .{ .fonts = &r.fonts, .cache = &r.cache };
        @import("details.zig").data = &.{"/usr/share"};
        r.v = .{
            .gpa = gpa,
            .env = env,
            .fonts = &r.fonts,
            .renderer = &r.renderer,
            .icons = &r.icons,
            .types = &r.types,
            .home = home,
            .data = &.{"/usr/share"},
            .config = &.{"/etc/xdg"},
            .places = try places.all(r.arena.allocator(), home, home, &.{}, &.{}, &.{}, .empty),
            .bell = try .open(),
            .scaled = .{ .gpa = gpa },
            .frame = .init(gpa),
        };
    }
    pub fn deinit(r: *Room) void {
        r.settle();
        r.v.deinit();
        r.v.bell.close();
        r.gpa.free(r.px);
        r.icons.deinit();
        r.types.deinit();
        r.cache.deinit();
        r.arena.deinit();
    }
    /// Waits until the threads have found everything out, and lets the window hear it.
    pub fn settle(r: *Room) void {
        const s = r.v.subject;
        for (0..40_000) |_| {
            if (s.holders.load(.acquire) == 1 and s.busy() == null) break;
            sys.sleepNs(std.time.ns_per_ms / 4);
        }
        if (r.v.bell.take()) r.v.hear();
    }
    pub fn paint(r: *Room) void {
        const s = r.v.size();
        const dev = r.scale.bufferSize(s[0], s[1]);
        if (r.px.len != dev[0] * dev[1]) {
            r.gpa.free(r.px);
            r.px = r.gpa.alloc(u32, dev[0] * dev[1]) catch @panic("no memory");
        }
        var canvas: zui.draw.Canvas = .init(r.px, dev[0], dev[1], .argb8888, r.scale);
        r.v.paint(&canvas, r.v.now);
    }
    /// Lets everything that moves come to rest.
    pub fn rest(r: *Room) void {
        r.v.now += std.time.ns_per_s;
        r.paint();
    }
    pub fn rectOf(r: *Room, h: Hit) ?zui.draw.Rect {
        for (r.v.spots.items) |s| if (std.meta.eql(s.hit, h)) return s.r;
        return null;
    }
    pub fn over(r: *Room, h: Hit) void {
        const b = r.rectOf(h) orelse std.debug.panic("nothing to point at: {any}", .{h});
        // The left end: a row of the permissions has a button at the other.
        _ = r.v.mouse(&.{ .surface = 1, .x = b.x + 6, .y = b.y + b.h / 2, .moved = true }, r.v.now);
    }
    pub fn click(r: *Room, h: Hit) about.Want {
        const b = r.rectOf(h) orelse std.debug.panic("nothing to click: {any}", .{h});
        return r.clickAt(b.x + b.w / 2, b.y + b.h / 2);
    }
    pub fn clickAt(r: *Room, x: f32, y: f32) about.Want {
        var f: input.Frame = .{ .surface = 1, .x = x, .y = y, .moved = true, .button_count = 1 };
        f.buttons_buf[0] = .{ .code = 0x110, .pressed = true, .serial = 1 };
        return r.v.mouse(&f, r.v.now);
    }
    pub fn press(r: *Room, h: Hit) void {
        _ = r.click(h);
    }
    pub fn key(r: *Room, k: input.Key, mods: input.Mods) about.Want {
        return r.v.key(&.{ .key = k, .state = .pressed, .mods = mods }, r.v.now);
    }
};

// ── Tests ──

/// A room and a home for it to look at.
const Place = struct {
    home: Home,
    r: Room,

    fn init(p: *Place) !void {
        p.home = try .init();
        try p.r.init(testing.allocator, p.home.path, p.home.env, &.{});
    }
    fn deinit(p: *Place) void {
        p.r.deinit();
        p.home.deinit();
    }
    fn show(p: *Place, paths: []const [:0]const u8) !void {
        try p.r.v.show(paths);
        p.r.settle();
        p.r.paint();
    }
    fn mode(p: *Place, rel: []const u8) !u16 {
        return (try fs.info(linux.AT.FDCWD, try p.home.at(rel))).mode & 0o7777;
    }
    fn setMode(p: *Place, rel: []const u8, m: u16) !void {
        _ = try fs.ok(linux.fchmodat(linux.AT.FDCWD, try p.home.at(rel), m));
    }
    /// Chooses `bits` for `who` in the drop-downs.
    fn choose(p: *Place, who: u2, bits: u3) void {
        p.r.press(.{ .choice = who });
        p.r.rest();
        p.r.press(.{ .set = bits });
        p.r.rest();
    }
};

test "details: permissions are changed from the drop-downs, and undone one by one" {
    var p: Place = undefined;
    try p.init();
    defer p.deinit();
    const path = try p.home.file("a.txt", "x", 1);
    try p.setMode("a.txt", 0o644);
    try p.show(&.{path});
    const v = &p.r.v;
    p.r.press(.{ .tab = 1 });
    p.r.rest();
    try testing.expect(p.r.rectOf(.undo) == null);
    p.choose(2, 0);
    try testing.expectEqual(0o640, try p.mode("a.txt"));
    p.choose(1, 6);
    try testing.expectEqual(0o660, try p.mode("a.txt"));
    p.r.press(.run);
    p.r.rest();
    try testing.expectEqual(0o770, try p.mode("a.txt"));
    // What it has already changes nothing, and there is nothing to undo of it.
    p.choose(0, 7);
    try testing.expectEqual(3, v.subject.done.items.len);
    try testing.expect(p.r.rectOf(.inside) == null);
    p.r.press(.undo);
    try testing.expectEqual(0o660, try p.mode("a.txt"));
    _ = p.r.key(.z, .{ .ctrl = true });
    try testing.expectEqual(0o640, try p.mode("a.txt"));
    p.r.rest();
    p.r.press(.undo);
    p.r.rest();
    try testing.expectEqual(0o644, try p.mode("a.txt"));
    try testing.expect(p.r.rectOf(.undo) == null);
    _ = p.r.key(.z, .{ .ctrl = true });
    try testing.expectEqual(0o644, try p.mode("a.txt"));
    // The bits nobody sees here stay.
    try p.setMode("a.txt", 0o4755);
    v.refresh();
    p.r.rest();
    p.choose(2, 0);
    try testing.expectEqual(0o4750, try p.mode("a.txt"));
}

test "details: what was replaced or is gone isn't changed" {
    var p: Place = undefined;
    try p.init();
    defer p.deinit();
    const path = try p.home.file("a.txt", "x", 1);
    const other = try p.home.file("other", "x", 1);
    try p.show(&.{path});
    p.r.press(.{ .tab = 1 });
    p.r.rest();
    _ = try fs.ok(linux.unlink(path));
    p.choose(2, 0);
    try testing.expectEqualStrings("Item no longer exists", p.r.v.note);
    _ = try fs.ok(linux.symlinkat("other", linux.AT.FDCWD, path));
    p.choose(2, 0);
    try testing.expectEqualStrings("Item replaced. Reopen Details.", p.r.v.note);
    try testing.expectEqual(0o644, (try fs.info(linux.AT.FDCWD, other)).mode & 0o777);
    // Another file of the same name, as many programs save.
    _ = try fs.ok(linux.rename(other, path));
    p.r.v.note = "";
    p.choose(2, 0);
    try testing.expectEqualStrings("Item replaced. Reopen Details.", p.r.v.note);
    try testing.expectEqual(0o644, try p.mode("a.txt"));
    try testing.expectEqual(0, p.r.v.subject.done.items.len);
    _ = p.r.v.press(.{ .tab = 0 });
    try testing.expectEqualStrings("", p.r.v.note);
}

test "details: a folder's permissions for everything inside, and back" {
    var p: Place = undefined;
    try p.init();
    defer p.deinit();
    _ = try p.home.file("d/in/deep.txt", "x", 1);
    _ = try p.home.file("d/tool", "x", 1);
    try p.setMode("d/tool", 0o755);
    try p.setMode("d/in/deep.txt", 0o644);
    try p.show(&.{try p.home.at("d")});
    p.r.press(.{ .tab = 1 });
    p.r.rest();
    // Nothing to run in a folder.
    try testing.expect(p.r.rectOf(.run) == null and p.r.rectOf(.inside) == null);
    p.choose(2, 0);
    try testing.expectEqual(0o755, try p.mode("d/in"));
    p.r.press(.inside);
    p.r.settle();
    p.r.rest();
    for ([_]struct { []const u8, u16 }{ .{ "d", 0o750 }, .{ "d/in", 0o750 }, .{ "d/tool", 0o750 }, .{ "d/in/deep.txt", 0o640 } }) |x| try testing.expectEqual(x[1], try p.mode(x[0]));
    p.r.press(.undo);
    p.r.settle();
    p.r.rest();
    for ([_]struct { []const u8, u16 }{ .{ "d", 0o750 }, .{ "d/in", 0o755 }, .{ "d/tool", 0o755 }, .{ "d/in/deep.txt", 0o644 } }) |x| try testing.expectEqual(x[1], try p.mode(x[0]));
    p.r.press(.undo);
    try testing.expectEqual(0o755, try p.mode("d"));
}

test "details: several files at once, each keeping whether it can be run" {
    var p: Place = undefined;
    try p.init();
    defer p.deinit();
    const a = try p.home.file("a.txt", "x", 1);
    const b = try p.home.file("tool", "x", 1);
    try p.setMode("a.txt", 0o600);
    try p.setMode("tool", 0o755);
    try p.show(&.{ a, b });
    p.r.press(.{ .tab = 1 });
    p.r.rest();
    try testing.expectEqual(null, p.r.v.subject.facts.mode());
    p.r.press(.{ .choice = 2 });
    p.r.rest();
    // They differ: none of the choices is the one it has.
    try testing.expectEqual(null, p.r.v.menu_at);
    p.r.press(.{ .set = 4 });
    p.r.rest();
    try testing.expectEqual(0o604, try p.mode("a.txt"));
    try testing.expectEqual(0o755, try p.mode("tool"));
    p.r.press(.run);
    p.r.rest();
    try testing.expectEqual(0o705, try p.mode("a.txt"));
    p.r.press(.run);
    p.r.rest();
    try testing.expectEqual(0o644, try p.mode("tool"));
    for (0..3) |_| {
        p.r.press(.undo);
        p.r.rest();
    }
    try testing.expectEqual(0o600, try p.mode("a.txt"));
    try testing.expectEqual(0o755, try p.mode("tool"));
}

test "details: a file of the system can only be looked at" {
    var p: Place = undefined;
    try p.init();
    defer p.deinit();
    if (linux.geteuid() == 0) return error.SkipZigTest;
    try p.show(&.{"/bin/sh"});
    if (p.r.v.subject.facts.kind == .link) {
        p.r.press(.original);
        p.r.settle();
        p.r.paint();
    }
    p.r.press(.{ .tab = 1 });
    p.r.rest();
    for ([_]Hit{ .{ .choice = 0 }, .{ .choice = 2 }, .run, .undo }) |h| try testing.expect(p.r.rectOf(h) == null);
    try testing.expect(p.r.rectOf(.{ .who = 1 }) != null);
}

test "details: a symlink leads to its original, and a broken one says so" {
    var p: Place = undefined;
    try p.init();
    defer p.deinit();
    const real = try p.home.file("in/a rather long name that takes up two lines at the top of the window.txt", "one\ntwo", 1);
    const link = try p.home.at("link");
    _ = try fs.ok(linux.symlinkat(real, linux.AT.FDCWD, link));
    try p.show(&.{link});
    const before = p.r.v.size();
    p.r.press(.{ .tab = 1 });
    p.r.rest();
    try testing.expect(p.r.rectOf(.{ .choice = 0 }) == null);
    p.r.press(.original);
    p.r.settle();
    p.r.rest();
    try testing.expectEqualStrings(real, p.r.v.subject.facts.first().path);
    // It stays at the tab, and the longer name has the room it needs.
    try testing.expectEqual(1, p.r.v.tab);
    try testing.expect(p.r.v.size()[1] > before[1] and p.r.v.size()[0] == before[0]);
    try testing.expect(p.r.rectOf(.{ .choice = 0 }) != null);

    const broken = try p.home.at("broken");
    _ = try fs.ok(linux.symlinkat("gone", linux.AT.FDCWD, broken));
    p.r.v.subject.leave();
    try p.show(&.{broken});
    for ([_]u2{ 0, 1, 2 }) |t| {
        _ = p.r.v.press(.{ .tab = t });
        p.r.rest();
        try testing.expect(p.r.rectOf(.original) == null and p.r.rectOf(.sum) == null);
    }
}

test "details: metadata stays shut until it is clicked, for each file anew" {
    var p: Place = undefined;
    try p.init();
    defer p.deinit();
    var buf: [512]u8 = undefined;
    const photo = try p.home.file("photo.jpg", @import("exif.zig").sample(&buf, .little), 1);
    const plain = try p.home.file("plain.png", "x", 1);
    try p.show(&.{photo});
    try testing.expect(!p.r.v.meta);
    p.r.press(.meta);
    p.r.rest();
    try testing.expect(p.r.v.meta);
    p.r.v.subject.leave();
    try p.show(&.{photo});
    try testing.expect(!p.r.v.meta);
    p.r.v.subject.leave();
    try p.show(&.{plain});
    try testing.expect(p.r.rectOf(.meta) == null);
}

test "details: nothing but the line under the tabs moves on a switch, and rows never touch" {
    var p: Place = undefined;
    try p.init();
    defer p.deinit();
    try p.show(&.{try p.home.file("a.txt", "x", 1)});
    const r = &p.r;
    r.rest();
    const wide = r.scale.bufferSize(r.v.size()[0], 1)[0];
    // Down to the tabs, not a pixel changes, not even halfway.
    const tabs: usize = @trunc(r.rectOf(.{ .tab = 0 }).?.y * 1.5);
    const top = try testing.allocator.dupe(u32, r.px[0 .. wide * tabs]);
    defer testing.allocator.free(top);
    const at = r.rectOf(.{ .tab = 1 }).?;
    r.press(.{ .tab = 1 });
    for (0..10) |_| {
        r.v.now += 20 * std.time.ns_per_ms;
        r.paint();
        try testing.expectEqualSlices(u32, top, r.px[0 .. wide * tabs]);
        try testing.expectEqual(at, r.rectOf(.{ .tab = 1 }).?);
    }
    r.rest();
    try testing.expect(!r.v.moving(r.v.now));
    r.press(.{ .choice = 1 });
    r.rest();
    const c = r.v.subject.common(1).?;
    try testing.expectEqual(4, c);
    try testing.expectEqual(4, r.rectOf(.{ .set = 4 }).?.y - r.rectOf(.{ .set = 6 }).?.bottom());
    // Desktops that ask for no motion get none.
    r.v.look.still = true;
    _ = r.key(.escape, .{});
    r.press(.{ .tab = 0 });
    try testing.expect(!r.v.moving(r.v.now));
}

test "details: the pointer lights up one row's letters, and the open menu keeps its own" {
    var p: Place = undefined;
    try p.init();
    defer p.deinit();
    try p.show(&.{try p.home.file("a.txt", "x", 1)});
    const r = &p.r;
    r.press(.{ .tab = 1 });
    r.rest();
    r.over(.{ .who = 1 });
    r.rest();
    const Seen = struct {
        fn dim(v: *const About) [4]bool {
            var out: [4]bool = undefined;
            for (&out, v.dim) |*o, d| o.* = d.value(v.now) < 0.5;
            return out;
        }
    };
    try testing.expectEqual([4]bool{ true, true, false, true }, Seen.dim(&r.v));
    r.press(.{ .choice = 0 });
    r.rest();
    r.over(.{ .set = 4 });
    r.rest();
    try testing.expectEqual([4]bool{ true, false, true, true }, Seen.dim(&r.v));
    // A click beside the menu shuts it and does nothing else.
    const run = r.rectOf(.{ .tab = 0 }).?;
    _ = r.clickAt(run.x + 9, run.y + 9);
    try testing.expect(r.v.menu == null and r.v.tab == 1);
    _ = r.v.mouse(&.{ .left = 1 }, r.v.now);
    r.rest();
    try testing.expectEqual([4]bool{ false, false, false, false }, Seen.dim(&r.v));
}

test "details: everything by the keys" {
    var p: Place = undefined;
    try p.init();
    defer p.deinit();
    try p.show(&.{try p.home.file("a.txt", "x", 1)});
    try p.setMode("a.txt", 0o644);
    const r = &p.r;
    _ = r.key(.right, .{});
    r.rest();
    try testing.expectEqual(1, r.v.tab);
    // Close, three tabs, then the first drop-down.
    for (0..5) |_| _ = r.key(.tab, .{});
    try testing.expectEqual(Hit{ .choice = 0 }, r.v.focus.?);
    _ = r.key(.tab, .{ .shift = true });
    try testing.expectEqual(Hit{ .tab = 2 }, r.v.focus.?);
    for (0..2) |_| _ = r.key(.tab, .{});
    r.rest();
    _ = r.key(.enter, .{});
    r.rest();
    try testing.expectEqual(1, r.v.menu_at.?);
    _ = r.key(.down, .{});
    _ = r.key(.enter, .{});
    try testing.expectEqual(0o644 & ~@as(u16, 0o070), try p.mode("a.txt"));
    r.rest();
    try testing.expectEqual(Hit{ .choice = 1 }, r.v.focus.?);
    _ = r.key(.space, .{});
    r.rest();
    try testing.expectEqual(about.Want.nothing, r.key(.escape, .{}));
    try testing.expect(r.v.menu == null);
    try testing.expectEqual(about.Want.close, r.key(.escape, .{}));
    try testing.expectEqual(about.Want.close, r.key(.w, .{ .ctrl = true }));
    r.rest();
    try testing.expectEqual(about.Want.close, r.click(.close));
    try testing.expectEqual(about.Want.drag, r.clickAt(100, 10));
    try testing.expectEqual(about.Want.drag, r.clickAt(200, 60));
    try testing.expectEqual(about.Want.nothing, r.clickAt(200, 500));
}

test "details: the fingerprint is made when asked for, and copied" {
    var p: Place = undefined;
    try p.init();
    defer p.deinit();
    try p.show(&.{try p.home.file("a.txt", "abc", 1)});
    const r = &p.r;
    r.press(.{ .tab = 2 });
    r.rest();
    try testing.expect(r.v.subject.work.sum == null and r.rectOf(.copy) == null);
    r.press(.sum);
    r.settle();
    r.rest();
    try testing.expectEqualStrings("ba7816bf", r.v.subject.work.sum.?[0..8]);
    try testing.expectEqual(about.Want.copy, r.click(.copy));
    // Every line explains itself, and none says nothing.
    for (0..11) |i| try testing.expect(r.rectOf(.{ .line = @intCast(i) }) != null);
}

test "details: any file, in any state and scale, stays inside the window" {
    var p: Place = undefined;
    try p.init();
    defer p.deinit();
    const r = &p.r;
    const names = [_][]const u8{ "a", "an extremely long name " ++ "that goes on and on and on and on and on and on and on and on and on and on and on and on.tar.gz", "Übergrößenträger 日本語 \xff\xfe.txt", "new\nline.mkv", "x.jpg" };
    var all: [names.len + 3][:0]const u8 = undefined;
    for (names, all[0..names.len]) |n, *o| o.* = try p.home.file(try p.home.arena.allocator().print("d/{s}", .{n}), n, 1);
    const far = try p.home.at("d/far");
    _ = try fs.ok(linux.symlinkat("/a-name-without-any-slashes-that-is-far-too-long-to-fit-on-one-line-of-the-window-or-even-on-two-of-them-or-three/x" ++ "/and/then/some/more/and/then/some/more/and/then/some/more/and/then/some/more/and/then/some/more/and/then/some/more/and/then/some/more", linux.AT.FDCWD, far));
    all[names.len] = far;
    all[names.len + 1] = try p.home.at("d");
    all[names.len + 2] = "/";
    try p.show(&.{all[0]});
    for (0..all.len + 1) |n| for ([_]u32{ 120, 150, 210 }) |scale| {
        r.settle();
        r.v.subject.leave();
        r.scale = .{ .per120 = scale };
        // The whole disk isn't added up here: it stops when the window shows something else.
        try r.v.show(if (n == all.len) all[0 .. all.len - 1] else all[n..][0..1]);
        r.paint();
        for ([_]u2{ 0, 1, 2 }) |t| {
            _ = r.v.press(.{ .tab = t });
            r.rest();
            const size = r.v.size();
            for (r.v.spots.items, 0..) |s, i| {
                try testing.expect(s.r.x >= 0 and s.r.y >= 0 and s.r.right() <= @as(f32, @floatFromInt(size[0])) and s.r.bottom() <= @as(f32, @floatFromInt(size[1])));
                if (s.hit == .who or s.hit == .line) continue;
                for (r.v.spots.items[0..i]) |o| if (o.hit != .who and o.hit != .line) try testing.expect(s.r.x >= o.r.right() or o.r.x >= s.r.right() or s.r.y >= o.r.bottom() or o.r.y >= s.r.bottom());
            }
        }
        if (n == all.len - 1) r.v.subject.work.end();
    };
}

test "details: the window has the size of what it shows, and rests" {
    var p: Place = undefined;
    try p.init();
    defer p.deinit();
    const real = try p.home.file("a rather long name that takes up two lines at the top of the window.txt", "x", 1);
    const link = try p.home.at("link");
    _ = try fs.ok(linux.symlinkat(real, linux.AT.FDCWD, link));
    try p.r.v.show(&.{link});
    var comp: zui.surface.testing.Compositor = .{};
    var display: zui.surface.Display = undefined;
    try display.initConn(try comp.start());
    defer comp.join() catch {};
    defer display.deinit();
    var seat: input.Seat = undefined;
    try seat.init(&display.conn, &display.globals, .{ .xkb = false });
    defer seat.deinit();
    var clip: input.Clipboard = try .init(testing.allocator, &display.conn, &display.globals, seat.id);
    defer clip.deinit();
    var w: about.Window = .{ .v = &p.r.v, .display = &display, .seat = &seat, .clip = &clip, .zoom = 1.25 };
    try w.open();
    defer w.top.deinit();
    var loop: zui.surface.Loop = .init(&display.conn);
    w.news = try loop.add(p.r.v.bell.fd, linux.POLL.IN);
    const Run = struct {
        fn passes(c: *zui.surface.testing.Compositor, d: *zui.surface.Display, l: *zui.surface.Loop, win: *about.Window, n: usize) !void {
            for (0..n) |_| {
                try c.sync(&d.conn);
                try l.dispatch(win);
                l.deadline = null;
                try win.update(l);
            }
        }
    };
    const s = &comp.surfaces[0];
    for ([_]bool{ false, true }) |original| {
        if (original) {
            const o = p.r.rectOf(.original).?;
            var f: input.Frame = .{ .surface = w.top.surface.id, .x = (o.x + 20) * 1.25, .y = (o.y + 9) * 1.25, .moved = true, .button_count = 1 };
            f.buttons_buf[0] = .{ .code = 0x110, .pressed = true, .serial = 1 };
            try w.take(.{ .pointer = f });
            try testing.expectEqualStrings(real, p.r.v.subject.facts.first().path);
        }
        try Run.passes(&comp, &display, &loop, &w, 4);
        p.r.settle();
        sys.sleepNs(300 * std.time.ns_per_ms);
        try Run.passes(&comp, &display, &loop, &w, 8);
        const size = p.r.v.size();
        try testing.expectEqual([2]i32{ 440, @intCast((size[1] * 5 + 3) / 4) }, s.min_size);
        try testing.expectEqual(s.min_size, s.max_size);
        try testing.expectEqual(s.min_size, [2]i32{ @intCast(w.top.size()[0]), @intCast(w.top.size()[1]) });
        // Nothing more to draw, and nothing to wake for.
        try testing.expect(loop.deadline == null and !w.top.wantsFrame());
    }
    try w.take(.{ .key = .{ .key = .escape, .state = .pressed } });
    try testing.expect(w.closing);
}
